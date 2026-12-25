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
    assert typst_args =~ "compile\ncv.typ\ncv.pdf"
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
end
