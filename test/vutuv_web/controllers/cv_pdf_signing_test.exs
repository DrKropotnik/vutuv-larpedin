defmodule VutuvWeb.CVControllerPdfSigningTest do
  @moduledoc """
  The CV PDF download signs by default, `?sign=0` opts out for one export,
  the `pdf_signing` installation flag turns it off, and missing tooling or
  certificate material fails open with the unsigned PDF (and a warning log)
  rather than a 500.

  The engine binary is faked on a temporary `$PATH` and copies a real minimal
  PDF into `cv.pdf`, so the signing post-processor runs against genuine PDF
  structure without needing Tectonic/Typst on the test host.
  """

  use VutuvWeb.ConnCase, async: false

  import ExUnit.CaptureLog

  alias Vutuv.AttachmentFixtures
  alias Vutuv.CvPdf
  alias Vutuv.PdfSign
  alias Vutuv.Settings

  setup do
    old_path = System.get_env("PATH")
    old_env = Application.get_env(:vutuv, PdfSign)
    CvPdf.reset_cache()
    PdfSign.reset_cache()

    on_exit(fn ->
      restore_env(old_env)
      restore_path(old_path)
      CvPdf.reset_cache()
      PdfSign.reset_cache()
    end)

    dir = tmp_dir()
    source_pdf = AttachmentFixtures.plain_pdf(dir)
    install_fake_typst(dir, source_pdf)
    System.put_env("PATH", dir <> ":" <> old_path)
    CvPdf.reset_cache()

    {:ok, pdf: File.read!(source_pdf), dir: dir}
  end

  defp restore_env(nil), do: Application.delete_env(:vutuv, PdfSign)
  defp restore_env(env), do: Application.put_env(:vutuv, PdfSign, env)

  defp restore_path(nil), do: System.delete_env("PATH")
  defp restore_path(path), do: System.put_env("PATH", path)

  defp tmp_dir do
    dir =
      System.tmp_dir!()
      |> Path.join("cv-pdf-signing-test-#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    dir
  end

  defp install_fake_typst(dir, source_pdf) do
    path = Path.join(dir, "typst")
    File.write!(path, "#!/bin/sh\ncp #{source_pdf} cv.pdf\n")
    File.chmod!(path, 0o755)
  end

  defp download(conn, username, extra_query \\ []) do
    query = [engine: "typst"] ++ extra_query
    get(conn, ~p"/#{username}/cv/download/pdf?#{query}")
  end

  test "signs a PDF export by default", %{conn: conn, pdf: unsigned} do
    user = insert(:activated_user)

    conn = download(conn, user.username)

    assert conn.status == 200
    assert get_resp_header(conn, "content-type") |> hd() =~ "application/pdf"
    assert binary_part(conn.resp_body, 0, byte_size(unsigned)) == unsigned
    assert conn.resp_body =~ "/Type /Sig"
    assert conn.resp_body =~ "/ByteRange"
    assert byte_size(conn.resp_body) > byte_size(unsigned)
  end

  test "?sign=0 returns the unsigned PDF", %{conn: conn, pdf: unsigned} do
    user = insert(:activated_user)

    conn = download(conn, user.username, sign: "0")

    assert conn.status == 200
    assert conn.resp_body == unsigned
  end

  test "the installation flag turns signing off", %{conn: conn, pdf: unsigned} do
    user = insert(:activated_user)
    {:ok, _} = Settings.put("pdf_signing", false)

    conn = download(conn, user.username)

    assert conn.status == 200
    assert conn.resp_body == unsigned
  end

  test "a missing certificate fails open to the unsigned PDF with a warning", %{
    conn: conn,
    pdf: unsigned
  } do
    user = insert(:activated_user)
    env = Application.get_env(:vutuv, PdfSign)
    Application.put_env(:vutuv, PdfSign, Keyword.put(env, :cert_path, "/nonexistent/cert.pem"))
    PdfSign.reset_cache()

    log =
      capture_log(fn ->
        conn = download(conn, user.username)

        assert conn.status == 200
        assert conn.resp_body == unsigned
      end)

    assert log =~ "CV PDF signing failed; serving unsigned PDF"
  end

  test "a missing openssl binary fails open to the unsigned PDF with a warning", %{
    conn: conn,
    pdf: unsigned
  } do
    user = insert(:activated_user)
    env = Application.get_env(:vutuv, PdfSign)
    Application.put_env(:vutuv, PdfSign, Keyword.put(env, :openssl, "vutuv-no-such-openssl"))
    PdfSign.reset_cache()

    log =
      capture_log(fn ->
        conn = download(conn, user.username)

        assert conn.status == 200
        assert conn.resp_body == unsigned
      end)

    assert log =~ "CV PDF signing failed; serving unsigned PDF"
  end
end
