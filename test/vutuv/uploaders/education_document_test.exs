defmodule Vutuv.EducationDocumentTest do
  @moduledoc """
  The education-document store (phase 6, todo #8): the same on-disk discipline as
  a certificate's proof document — metadata-stripped public copy, private
  original, capability-detected PDF — but keyed by the document row's own id, so
  several documents can hang off one education entry.
  """
  use Vutuv.DataCase, async: true

  alias Vix.Vips.MutableImage
  alias Vutuv.EducationDocument
  alias Vutuv.UUIDv7

  @pdf_fixture Path.expand("../../support/fixtures/certificate.pdf", __DIR__)

  defp jpeg_upload(name \\ "transcript.jpg", color \\ [10, 120, 200]) do
    src = Path.join(System.tmp_dir!(), "edoc_#{System.unique_integer([:positive])}.jpg")
    {:ok, img} = Image.new(600, 400, color: color)

    {:ok, tagged} =
      Image.mutate(img, fn mut ->
        :ok = MutableImage.set(mut, "exif-ifd0-Make", :gchararray, "TestCam")
      end)

    {:ok, _} = Image.write(tagged, src)
    on_exit(fn -> File.rm(src) end)
    %Plug.Upload{filename: name, path: src, content_type: "image/jpeg"}
  end

  defp pdf_upload do
    %Plug.Upload{
      filename: "Notenspiegel.pdf",
      path: @pdf_fixture,
      content_type: "application/pdf"
    }
  end

  defp store!(upload) do
    id = UUIDv7.generate()
    on_exit(fn -> EducationDocument.delete(id) end)
    {:ok, meta} = EducationDocument.store(upload, id)
    {id, meta}
  end

  describe "validate/1" do
    test "accepts a JPEG" do
      assert :ok = EducationDocument.validate(jpeg_upload())
    end

    test "rejects an unknown extension" do
      upload = %Plug.Upload{filename: "note.docx", path: @pdf_fixture}
      assert {:error, :invalid_file} = EducationDocument.validate(upload)
    end

    test "rejects an oversized file" do
      src = Path.join(System.tmp_dir!(), "big_#{System.unique_integer([:positive])}.jpg")
      File.write!(src, :binary.copy(<<0>>, EducationDocument.max_size() + 1))
      on_exit(fn -> File.rm(src) end)

      upload = %Plug.Upload{filename: "big.jpg", path: src}
      assert {:error, :too_large} = EducationDocument.validate(upload)
    end

    test "admins are exempt from the size cap" do
      src = Path.join(System.tmp_dir!(), "big_#{System.unique_integer([:positive])}.jpg")
      File.write!(src, :binary.copy(<<0>>, EducationDocument.max_size() + 1))
      on_exit(fn -> File.rm(src) end)

      upload = %Plug.Upload{filename: "big.jpg", path: src}
      # Without the flag the cap rejects it; with `admin?: true` the size check
      # is skipped, so the file falls through to the decode step and fails there
      # as a non-image instead — proving the cap was bypassed.
      assert {:error, :too_large} = EducationDocument.validate(upload)
      assert {:error, :invalid_file} = EducationDocument.validate(upload, admin?: true)
    end

    test "rejects bytes that are not really an image" do
      src = Path.join(System.tmp_dir!(), "fake_#{System.unique_integer([:positive])}.jpg")
      File.write!(src, "not an image at all")
      on_exit(fn -> File.rm(src) end)

      upload = %Plug.Upload{filename: "fake.jpg", path: src}
      assert {:error, :invalid_file} = EducationDocument.validate(upload)
    end
  end

  describe "storing an image" do
    test "writes the thumb, a metadata-stripped public copy and the private original" do
      {id, meta} = store!(jpeg_upload())

      assert meta.content_type == "image/jpeg"
      assert meta.size > 0
      assert String.length(meta.fingerprint) == 12

      thumb = EducationDocument.thumb_path(id)
      assert thumb && File.exists?(thumb)
      assert Path.extname(thumb) == ".avif"

      file = EducationDocument.file_path(id)
      assert file && File.exists?(file)
      assert Path.extname(file) == ".jpg"

      # The public copy must not leak the original's EXIF.
      {:ok, public} = Image.open(file)

      case Image.exif(public) do
        {:ok, exif} -> refute get_in(exif, [:image, :make]) || exif[:make]
        {:error, _} -> :ok
      end

      # The verbatim original stays in the private tree — the moderation source.
      assert source = EducationDocument.scan_source_path(id)
      assert File.exists?(source)
    end

    test "two documents under different ids are stored independently" do
      first_id = UUIDv7.generate()
      second_id = UUIDv7.generate()
      on_exit(fn -> EducationDocument.delete(first_id) end)
      on_exit(fn -> EducationDocument.delete(second_id) end)

      # Distinct pixels, so the content fingerprints differ.
      {:ok, first} = EducationDocument.store(jpeg_upload("a.jpg", [10, 120, 200]), first_id)
      {:ok, second} = EducationDocument.store(jpeg_upload("b.jpg", [200, 30, 30]), second_id)

      refute first.fingerprint == second.fingerprint
      assert EducationDocument.thumb_path(first_id)
      assert EducationDocument.thumb_path(second_id)
    end
  end

  describe "storing a PDF" do
    @describetag :pdf

    test "renders page 1 into the thumb and keeps the PDF verbatim" do
      if EducationDocument.pdf_supported?() do
        {id, meta} = store!(pdf_upload())

        assert meta.content_type == "application/pdf"

        thumb = EducationDocument.thumb_path(id)
        assert thumb && File.exists?(thumb)

        file = EducationDocument.file_path(id)
        assert Path.extname(file) == ".pdf"
        assert File.read!(file) == File.read!(@pdf_fixture)

        # The moderation source is the rendered first page, not the PDF itself.
        source = EducationDocument.scan_source_path(id)
        assert Path.extname(source) == ".jpg"
      else
        # Without poppler-utils the PDF is rejected up front with its own error.
        assert {:error, :pdf_unsupported} = EducationDocument.validate(pdf_upload())
      end
    end
  end

  test "delete/1 removes every stored file" do
    {id, _meta} = store!(jpeg_upload())
    assert EducationDocument.thumb_path(id)

    :ok = EducationDocument.delete(id)

    refute EducationDocument.thumb_path(id)
    refute EducationDocument.file_path(id)
    refute EducationDocument.scan_source_path(id)
  end

  test "a re-upload replaces the stored files" do
    {id, first} = store!(jpeg_upload())
    {:ok, second} = EducationDocument.store(second_image(), id)

    refute first.fingerprint == second.fingerprint
    # Exactly one public copy remains.
    assert EducationDocument.file_path(id)
  end

  defp second_image do
    if EducationDocument.pdf_supported?() do
      pdf_upload()
    else
      src = Path.join(System.tmp_dir!(), "edoc2_#{System.unique_integer([:positive])}.png")
      {:ok, img} = Image.new(300, 300, color: [200, 30, 30])
      {:ok, _} = Image.write(img, src)
      on_exit(fn -> File.rm(src) end)
      %Plug.Upload{filename: "scan2.png", path: src, content_type: "image/png"}
    end
  end
end
