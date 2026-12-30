defmodule Vutuv.CvPdfTest do
  # PATH and the capability cache are process-global, so this file runs alone.
  use ExUnit.Case, async: false

  alias Vutuv.CvPdf

  setup do
    old_path = System.get_env("PATH")
    CvPdf.reset_cache()
    on_exit(fn -> restore_path(old_path) end)
    {:ok, old_path: old_path}
  end

  defp restore_path(nil), do: System.delete_env("PATH")
  defp restore_path(path), do: System.put_env("PATH", path)

  defp fake_binaries(dir) do
    File.mkdir_p!(dir)

    for name <- ~w(tectonic typst) do
      path = Path.join(dir, name)

      # The engine runs with the throwaway output directory as its cwd, so
      # the evidence files ride the absolute path baked in here; `cv.pdf`
      # stays relative — the renderer reads it back from that same cwd.
      # `printf '%%…'` emits the single `%` of the PDF magic.
      File.write!(
        path,
        "#!/bin/sh\nprintf '%s\\n' \"$@\" > #{dir}/args.txt\ncp cv.tex #{dir}/source.tex 2>/dev/null || cp cv.typ #{dir}/source.typ\nprintf '%%PDF-1.4 fake' > cv.pdf\n"
      )

      File.chmod!(path, 0o755)
    end
  end

  test "engines are both first-class and in display order" do
    assert CvPdf.engines() == [:latex, :typst]
  end

  test "the global supported switch disables every engine" do
    :persistent_term.put({CvPdf, :supported}, false)

    refute CvPdf.supported?()
    refute CvPdf.supported?(:latex)
    refute CvPdf.supported?(:typst)
    assert CvPdf.supported_engines() == []
    assert CvPdf.render("source", :latex) == {:error, :unsupported}
    assert CvPdf.render("source", :typst) == {:error, :unsupported}
  end

  test "unknown engine names are unsupported" do
    refute CvPdf.supported?(:pandoc)
    assert CvPdf.render("source", :pandoc) == {:error, :unsupported}
  end

  test "dispatches to Typst and LaTeX with their own binaries and arguments", %{
    old_path: old_path
  } do
    tmp = Path.join(System.tmp_dir!(), "cv-pdf-test-#{System.unique_integer([:positive])}")
    fake_binaries(tmp)
    System.put_env("PATH", tmp <> ":" <> old_path)
    CvPdf.reset_cache()
    on_exit(fn -> File.rm_rf(tmp) end)

    assert CvPdf.supported?()
    assert CvPdf.supported?(:latex)
    assert CvPdf.supported?(:typst)
    assert CvPdf.supported_engines() == [:latex, :typst]

    assert {:ok, "%PDF-1.4 fake"} = CvPdf.render("= Heading", :typst)
    typst_args = File.read!(Path.join(tmp, "args.txt"))
    assert typst_args =~ "compile\n--pdf-standard\nua-1\ncv.typ\ncv.pdf"
    assert File.read!(Path.join(tmp, "source.typ")) == "= Heading"

    assert {:ok, _pdf} = CvPdf.render("\\section{Heading}", :latex)
    latex_args = File.read!(Path.join(tmp, "args.txt"))
    assert latex_args =~ "--untrusted\n--outdir\n"
    assert latex_args =~ "\ncv.tex"
    assert File.read!(Path.join(tmp, "source.tex")) == "\\section{Heading}"
  end

  test "name strings normalize to engines" do
    :persistent_term.put({CvPdf, :supported}, false)
    refute CvPdf.supported?("typst")
    assert CvPdf.supported?("latex") == false
  end

  describe "page_count/1" do
    test "reads the root /Pages node's /Count" do
      pdf = """
      %PDF-1.4
      1 0 obj
      << /Type /Catalog /Pages 2 0 R >>
      endobj
      2 0 obj
      << /Type /Pages /Count 3 /Kids [3 0 R 4 0 R 5 0 R] >>
      endobj
      trailer
      << /Size 6 /Root 1 0 R >>
      startxref
      0
      %%EOF
      """

      assert CvPdf.page_count(pdf) == {:ok, 3}
    end

    test "reads the Typst no-space dictionary shape" do
      # Typst writes `/Type/Pages/Count 2` without spaces around the slashes.
      pdf = """
      %PDF-1.4
      1 0 obj
      <</Type/Catalog/Pages 2 0 R>>
      endobj
      2 0 obj
      <</Type/Pages/Count 2/Kids[3 0 R 4 0 R]>>
      endobj
      trailer
      << /Size 3 /Root 1 0 R >>
      startxref
      0
      %%EOF
      """

      assert CvPdf.page_count(pdf) == {:ok, 2}
    end

    test "reports no page tree when there is none" do
      assert CvPdf.page_count("%PDF-1.4 fake") == {:error, :no_page_tree}
    end
  end

  test "the Typst render patches the catalog to open the PDF outline", %{old_path: old_path} do
    tmp = Path.join(System.tmp_dir!(), "cv-pdf-pagemode-#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)

    # A minimal but structurally complete PDF: a catalog object and a trailer
    # with /Root, the two things the incremental-update patch needs.
    mini =
      "%PDF-1.4\n" <>
        "1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n" <>
        "2 0 obj\n<< /Type /Pages /Count 1 >>\nendobj\n" <>
        "trailer\n<< /Size 3 /Root 1 0 R >>\nstartxref\n10\n%%EOF\n"

    File.write!(Path.join(tmp, "mini.pdf"), mini)

    typst_path = Path.join(tmp, "typst")
    File.write!(typst_path, "#!/bin/sh\ncp #{tmp}/mini.pdf cv.pdf\n")
    File.chmod!(typst_path, 0o755)

    System.put_env("PATH", tmp <> ":" <> old_path)
    CvPdf.reset_cache()
    on_exit(fn -> File.rm_rf(tmp) end)

    assert {:ok, pdf} = CvPdf.render("= Heading", :typst)
    # The catalog is rewritten with /PageMode /UseOutlines so viewers open the
    # outline (Typst has no language-level equivalent; LaTeX sets it via
    # hyperref's pdfpagemode).
    assert pdf =~ "/PageMode /UseOutlines"
    # The incremental update chains to the previous revision.
    assert pdf =~ "/Prev 10"
  end

  test "the LaTeX render leaves the catalog untouched (hyperref sets PageMode)", %{
    old_path: old_path
  } do
    tmp = Path.join(System.tmp_dir!(), "cv-pdf-latex-#{System.unique_integer([:positive])}")
    fake_binaries(tmp)
    System.put_env("PATH", tmp <> ":" <> old_path)
    CvPdf.reset_cache()
    on_exit(fn -> File.rm_rf(tmp) end)

    # The fake engine emits "%PDF-1.4 fake"; the LaTeX path must not attempt
    # the Typst catalog patch and so returns the bytes unchanged.
    assert {:ok, "%PDF-1.4 fake"} = CvPdf.render("\\section{Heading}", :latex)
  end
end
