defmodule VutuvWeb.CVControllerPdfEngineTest do
  @moduledoc """
  The phase-5b server-side CV PDF dispatch through the download route:
  `?engine=` picks the engine for that export, else the member's persisted
  default (`Vutuv.Prefs`'s `:cv_pdf_engine`) applies; an engine this host
  cannot compile answers a clean 404, a failing compile a 422.

  The engine binaries are faked on a temporary `$PATH` (each writes an
  identifiable PDF), so the dispatch is tested without Tectonic or Typst
  installed. `$PATH` and the capability cache (`:persistent_term`) are
  node-global, so this module runs alone — `async: false`, like
  `Vutuv.CvPdfTest`.
  """
  use VutuvWeb.ConnCase, async: false

  alias Vutuv.CvPdf

  setup do
    old_path = System.get_env("PATH")
    CvPdf.reset_cache()

    on_exit(fn ->
      System.put_env("PATH", old_path)
      CvPdf.reset_cache()
    end)

    %{old_path: old_path}
  end

  # The fake engine binaries lead `$PATH`, and the cached capability verdicts
  # are forgotten so the probes see them.
  defp with_engines(old_path, dir) do
    System.put_env("PATH", dir <> ":" <> old_path)
    CvPdf.reset_cache()
  end

  defp tmp_engines_dir do
    dir =
      Path.join(System.tmp_dir!(), "cv-pdf-engine-test-#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    dir
  end

  # A fake engine binary that "compiles" the CV to an identifiable PDF.
  defp fake_engine(dir, engine, marker) do
    path = Path.join(dir, binary_name(engine))
    File.write!(path, "#!/bin/sh\nprintf '%s' '#{marker}' > cv.pdf\n")
    File.chmod!(path, 0o755)
  end

  # A fake engine binary whose compile fails (non-zero exit).
  defp fake_engine_failing(dir, engine) do
    path = Path.join(dir, binary_name(engine))
    File.write!(path, "#!/bin/sh\nexit 3\n")
    File.chmod!(path, 0o755)
  end

  defp binary_name(:latex), do: "tectonic"
  defp binary_name(:typst), do: "typst"

  test "?engine=typst compiles with the Typst binary", %{conn: conn, old_path: old_path} do
    user = insert(:activated_user)
    dir = tmp_engines_dir()
    fake_engine(dir, :typst, "%PDF-1.4 typst-fake")
    with_engines(old_path, dir)

    conn = get(conn, ~p"/#{user.username}/cv/download/pdf?engine=typst")

    assert conn.status == 200
    assert get_resp_header(conn, "content-type") |> hd() =~ "application/pdf"

    assert get_resp_header(conn, "content-disposition") |> hd() =~ "attachment"
    assert conn.resp_body == "%PDF-1.4 typst-fake"
  end

  test "?engine=latex compiles with Tectonic", %{conn: conn, old_path: old_path} do
    user = insert(:activated_user)
    dir = tmp_engines_dir()
    fake_engine(dir, :latex, "%PDF-1.4 tectonic-fake")
    with_engines(old_path, dir)

    conn = get(conn, ~p"/#{user.username}/cv/download/pdf?engine=latex")

    assert conn.status == 200
    assert conn.resp_body == "%PDF-1.4 tectonic-fake"
  end

  test "without ?engine the member's persisted default engine applies", %{
    conn: conn,
    old_path: old_path
  } do
    user = insert(:activated_user)
    Repo.update!(change(user, cv_pdf_engine: "typst"))

    dir = tmp_engines_dir()
    fake_engine(dir, :latex, "%PDF-1.4 tectonic-fake")
    fake_engine(dir, :typst, "%PDF-1.4 typst-fake")
    with_engines(old_path, dir)

    conn = get(conn, ~p"/#{user.username}/cv/download/pdf")

    assert conn.status == 200
    assert conn.resp_body == "%PDF-1.4 typst-fake"
  end

  test "without ?engine or a persisted choice the shipped LaTeX default applies", %{
    conn: conn,
    old_path: old_path
  } do
    user = insert(:activated_user)

    dir = tmp_engines_dir()
    fake_engine(dir, :latex, "%PDF-1.4 tectonic-fake")
    fake_engine(dir, :typst, "%PDF-1.4 typst-fake")
    with_engines(old_path, dir)

    conn = get(conn, ~p"/#{user.username}/cv/download/pdf")

    assert conn.status == 200
    assert conn.resp_body == "%PDF-1.4 tectonic-fake"
  end

  test "an unknown ?engine value is ignored and the default applies", %{
    conn: conn,
    old_path: old_path
  } do
    user = insert(:activated_user)

    dir = tmp_engines_dir()
    fake_engine(dir, :latex, "%PDF-1.4 tectonic-fake")
    fake_engine(dir, :typst, "%PDF-1.4 typst-fake")
    with_engines(old_path, dir)

    conn = get(conn, ~p"/#{user.username}/cv/download/pdf?engine=pandoc")

    assert conn.status == 200
    assert conn.resp_body == "%PDF-1.4 tectonic-fake"
  end

  test "an engine this host lacks answers 404", %{conn: conn} do
    user = insert(:activated_user)

    # The sanctioned global off switch: every engine reads as unsupported
    # whatever binaries happen to sit on `$PATH` (the nix dev shell ships both).
    :persistent_term.put({Vutuv.CvPdf, :supported}, false)

    try do
      conn = get(conn, ~p"/#{user.username}/cv/download/pdf?engine=typst")
      assert conn.status == 404
    after
      CvPdf.reset_cache()
    end
  end

  test "a failing compile answers 422, not 500", %{conn: conn, old_path: old_path} do
    user = insert(:activated_user)
    dir = tmp_engines_dir()
    fake_engine_failing(dir, :typst)
    with_engines(old_path, dir)

    conn = get(conn, ~p"/#{user.username}/cv/download/pdf?engine=typst")

    assert conn.status == 422
  end
end
