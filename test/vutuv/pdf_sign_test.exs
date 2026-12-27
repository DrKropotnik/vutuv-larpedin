defmodule Vutuv.PdfSignTest do
  @moduledoc """
  Site-level CV PDF signing (`Vutuv.PdfSign`): a detached CMS signature is
  appended as an incremental PDF update, sized from a dummy OpenSSL signing
  so the `/Contents` placeholder is exact before the real byte range is signed.

  The OpenSSL round-trip test mirrors the WKD GnuPG interop: sign with the
  committed test-only keypair, then verify the DER signature with
  `openssl cms -verify` over the bytes the PDF's own `/ByteRange` covers.
  Structural tests read the result with poppler (`pdfsig`, `pdfinfo`,
  `pdftotext`) where installed. Nothing here depends on the member's data.
  """

  use Vutuv.DataCase, async: false

  import ExUnit.CaptureLog

  alias Vutuv.AttachmentFixtures
  alias Vutuv.PdfSign
  alias Vutuv.Settings

  @fixture_dir Path.expand("../support/fixtures/pdf_signing", __DIR__)
  @key_path Path.join(@fixture_dir, "test-key.pem")
  @cert_path Path.join(@fixture_dir, "test-cert.pem")

  setup do
    old_path = System.get_env("PATH")
    old_env = Application.get_env(:vutuv, PdfSign)

    PdfSign.reset_cache()

    on_exit(fn ->
      restore_env(old_env)
      restore_path(old_path)
      PdfSign.reset_cache()
    end)

    {:ok, old_path: old_path, openssl: find_openssl()}
  end

  defp restore_env(nil), do: Application.delete_env(:vutuv, PdfSign)
  defp restore_env(env), do: Application.put_env(:vutuv, PdfSign, env)

  defp restore_path(nil), do: System.delete_env("PATH")
  defp restore_path(path), do: System.put_env("PATH", path)

  defp find_openssl do
    configured =
      :vutuv
      |> Application.get_env(PdfSign, [])
      |> Keyword.get(:openssl, "openssl")

    System.find_executable(configured)
  end

  defp signing_opts(openssl) do
    [key_path: @key_path, cert_path: @cert_path, openssl: openssl]
  end

  defp tmp_dir do
    dir =
      System.tmp_dir!()
      |> Path.join("vutuv-pdf-sign-test-#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    dir
  end

  defp plain_pdf do
    dir = tmp_dir()
    dir |> AttachmentFixtures.plain_pdf() |> File.read!()
  end

  defp parse_signature(pdf) do
    [_, raw_range] = Regex.run(~r|/ByteRange \[([^\]]+)\]|, pdf)

    [0, b, c, d] =
      raw_range
      |> String.trim()
      |> String.split(~r/\s+/)
      |> Enum.map(&String.to_integer/1)

    [_, raw_hex] = Regex.run(~r|/Contents <([0-9A-Fa-f\s]+)>|, pdf)
    hex = String.replace(raw_hex, ~r/\s+/, "")

    %{
      b: b,
      c: c,
      d: d,
      hex: hex,
      der: Base.decode16!(String.upcase(hex)),
      signed_bytes: binary_part(pdf, 0, b) <> binary_part(pdf, c, d)
    }
  end

  defp verify_cms(openssl, pdf, dir) do
    signature = parse_signature(pdf)
    sig_path = Path.join(dir, "signature.der")
    content_path = Path.join(dir, "signed-content.bin")
    File.write!(sig_path, signature.der)
    File.write!(content_path, signature.signed_bytes)

    args = [
      "cms",
      "-verify",
      "-binary",
      "-inform",
      "DER",
      "-in",
      sig_path,
      "-content",
      content_path,
      "-CAfile",
      @cert_path,
      "-out",
      "/dev/null"
    ]

    {output, status} = System.cmd(openssl, args, stderr_to_stdout: true)
    assert status == 0, output
    :ok
  end

  test "signs a PDF with a detached CMS signature and verifies it with OpenSSL", %{
    openssl: openssl
  } do
    if openssl do
      pdf = plain_pdf()
      assert {:ok, signed} = PdfSign.sign(pdf, signing_opts(openssl))

      assert binary_part(signed, 0, byte_size(pdf)) == pdf
      assert signed =~ "/AcroForm << /Fields"
      assert signed =~ "/Type /Sig"
      assert signed =~ "/Filter /adbe.pkcs7.detached"
      assert signed =~ "/SubFilter /adbe.pkcs7.detached"

      signature = parse_signature(signed)
      assert signature.b > byte_size(pdf)
      assert signature.c == signature.b + byte_size(signature.hex)
      assert signature.c + signature.d == byte_size(signed)
      assert binary_part(signed, signature.b, 1) =~ ~r/[0-9A-F]/
      assert binary_part(signed, signature.c, 1) == ">"

      dir = tmp_dir()
      verify_cms(openssl, signed, dir)

      signed_path = Path.join(dir, "signed.pdf")
      File.write!(signed_path, signed)

      if pdfsig = System.find_executable("pdfsig") do
        {output, _status} = System.cmd(pdfsig, [signed_path], stderr_to_stdout: true)
        assert output =~ "Signature is Valid."
        assert output =~ "Total document signed"
      end

      if pdfinfo = System.find_executable("pdfinfo") do
        {output, status} = System.cmd(pdfinfo, [signed_path], stderr_to_stdout: true)
        assert status == 0, output
        assert output =~ ~r/Form:\s+AcroForm/
      end

      if pdftotext = System.find_executable("pdftotext") do
        {output, status} = System.cmd(pdftotext, [signed_path, "-"], stderr_to_stdout: true)
        assert status == 0, output
        assert output =~ "hello"
      end
    end
  end

  test "sizes the placeholder deterministically across signings", %{openssl: openssl} do
    if openssl do
      pdf = plain_pdf()
      opts = signing_opts(openssl)

      assert {:ok, first} = PdfSign.sign(pdf, opts)
      assert {:ok, second} = PdfSign.sign(pdf, opts)

      assert byte_size(first) == byte_size(second)

      first_signature = parse_signature(first)
      second_signature = parse_signature(second)
      assert byte_size(first_signature.der) == byte_size(second_signature.der)
      assert byte_size(first_signature.hex) == byte_size(second_signature.hex)
    end
  end

  test "signs a PDF whose catalog lives in an object stream behind an xref stream", %{
    openssl: openssl
  } do
    if openssl do
      pdf = xref_stream_pdf()
      assert {:ok, signed} = PdfSign.sign(pdf, signing_opts(openssl))
      assert binary_part(signed, 0, byte_size(pdf)) == pdf
      assert signed =~ "/AcroForm"

      dir = tmp_dir()
      verify_cms(openssl, signed, dir)

      if pdfsig = System.find_executable("pdfsig") do
        signed_path = Path.join(dir, "xref-stream-signed.pdf")
        File.write!(signed_path, signed)
        {output, _status} = System.cmd(pdfsig, [signed_path], stderr_to_stdout: true)
        assert output =~ "Signature is Valid."
        assert output =~ "Total document signed"
      end
    end
  end

  test "fail-open: ?sign=0 opt-out, flag off, missing tools/certificate and bad input" do
    pdf = plain_pdf()

    assert PdfSign.maybe_sign(pdf, sign: false) == pdf

    {:ok, _} = Settings.put("pdf_signing", false)
    assert PdfSign.maybe_sign(pdf) == pdf

    {:ok, _} = Settings.put("pdf_signing", true)

    log =
      capture_log(fn ->
        assert PdfSign.maybe_sign(pdf, key_path: @key_path, cert_path: "/nonexistent/cert.pem") ==
                 pdf
      end)

    assert log =~ "CV PDF signing failed; serving unsigned PDF"

    log =
      capture_log(fn ->
        assert PdfSign.maybe_sign(pdf, openssl: "vutuv-no-such-openssl") == pdf
      end)

    assert log =~ "CV PDF signing failed; serving unsigned PDF"

    log =
      capture_log(fn ->
        assert PdfSign.maybe_sign("%PDF-1.4 not-a-real-pdf") == "%PDF-1.4 not-a-real-pdf"
      end)

    assert log =~ "CV PDF signing failed; serving unsigned PDF"
  end

  test "does not sign an already-signed PDF a second time", %{openssl: openssl} do
    if openssl do
      pdf = plain_pdf()
      opts = signing_opts(openssl)
      assert {:ok, signed} = PdfSign.sign(pdf, opts)

      log = capture_log(fn -> assert PdfSign.maybe_sign(signed, opts) == signed end)
      assert log =~ "existing_acroform"
    end
  end

  test "available?/0 requires the flag, the certificate/key pair and openssl", %{
    openssl: openssl
  } do
    if openssl do
      Application.put_env(:vutuv, PdfSign,
        key_path: @key_path,
        cert_path: @cert_path,
        openssl: openssl
      )

      PdfSign.reset_cache()
      assert PdfSign.available?()

      {:ok, _} = Settings.put("pdf_signing", false)
      refute PdfSign.available?()
      {:ok, _} = Settings.put("pdf_signing", true)

      Application.put_env(:vutuv, PdfSign,
        key_path: @key_path,
        cert_path: "/nonexistent/cert.pem",
        openssl: openssl
      )

      refute PdfSign.available?()
    end
  end

  # A minimal PDF 1.5 with the catalog inside a Flate-compressed object stream
  # and a Flate-compressed xref stream using the PNG Up predictor — the shape
  # Tectonic/xdvipdfmx emits, where the classic xref fixture would not exercise
  # either parser branch.
  defp xref_stream_pdf do
    header = "%PDF-1.5\n%\xE2\xE3\xCF\xD3\n"
    catalog = "<< /Type /Catalog /Pages 2 0 R >>"
    objstm_header = "1 0 "
    objstm_data = :zlib.compress(objstm_header <> catalog)

    obj2 = "2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n"

    obj3 =
      "3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] >>\nendobj\n"

    obj5 =
      "5 0 obj\n<< /Type /ObjStm /N 1 /First #{byte_size(objstm_header)} " <>
        "/Filter /FlateDecode /Length #{byte_size(objstm_data)} >>\nstream\n" <>
        objstm_data <> "\nendstream\nendobj\n"

    off2 = byte_size(header)
    off3 = off2 + byte_size(obj2)
    off5 = off3 + byte_size(obj3)
    body = header <> obj2 <> obj3 <> obj5
    off4 = byte_size(body)

    rows = [
      <<0, 0::size(16), 65_535::size(16)>>,
      <<2, 5::size(16), 0::size(16)>>,
      <<1, off2::size(16), 0::size(16)>>,
      <<1, off3::size(16), 0::size(16)>>,
      <<1, off4::size(16), 0::size(16)>>,
      <<1, off5::size(16), 0::size(16)>>
    ]

    xref_data = rows |> png_up_predicted() |> :zlib.compress()

    obj4 =
      "4 0 obj\n<< /Type /XRef /Size 6 /Root 1 0 R /W [1 2 2] " <>
        "/Filter /FlateDecode /DecodeParms << /Predictor 12 /Columns 5 >> " <>
        "/Length #{byte_size(xref_data)} >>\nstream\n" <>
        xref_data <> "\nendstream\nendobj\n"

    body <> obj4 <> "startxref\n#{off4}\n%%EOF\n"
  end

  defp png_up_predicted(rows) do
    {chunks, _prev} =
      Enum.map_reduce(rows, :binary.copy(<<0>>, 5), fn row, prev ->
        delta =
          row
          |> :binary.bin_to_list()
          |> Enum.zip(:binary.bin_to_list(prev))
          |> Enum.map(fn {byte, up} -> rem(byte - up + 256, 256) end)
          |> :binary.list_to_bin()

        {<<2>> <> delta, row}
      end)

    IO.iodata_to_binary(chunks)
  end
end
