defmodule VutuvWeb.CVLivePdfEngineTest do
  @moduledoc """
  The phase-5b PDF engine selector in the CV builder: both engines are
  first-class peers (neither is "preferred"), the choice stages into every
  PDF download link as `?engine=`, the member's persisted default
  pre-selects the toggle, and a host that lacks the chosen engine falls back
  to the first one it can compile.

  The capability verdicts live in `:persistent_term` and are node-global, so
  this module runs alone (`async: false`), like `Vutuv.CvPdfTest`. The
  verdicts are pinned directly — the builder only probes, it never compiles —
  which keeps the tests deterministic on machines that ship the real binaries.
  """
  use VutuvWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Vutuv.CvPdf
  alias Vutuv.Settings

  setup do
    CvPdf.reset_cache()
    on_exit(fn -> CvPdf.reset_cache() end)
    :ok
  end

  # Pins every engine's cached capability verdict, so `supported_engines/0`
  # answers exactly `engines` regardless of what sits on `$PATH`.
  defp pin_engines(engines) do
    for engine <- CvPdf.engines() do
      :persistent_term.put({CvPdf, :supported, engine}, engine in engines)
    end
  end

  defp owner do
    insert(:activated_user, first_name: "Erika", last_name: "Beispiel")
  end

  test "both engines are offered and LaTeX is the default selection", %{conn: conn} do
    pin_engines([:latex, :typst])
    user = owner()

    {:ok, view, _html} = live(conn, ~p"/#{user}/cv")

    assert has_element?(view, "#cv-pdf-engine-latex")
    assert has_element?(view, "#cv-pdf-engine-typst")
    assert has_element?(view, "#cv-pdf-engine-latex[aria-pressed='true']")
    assert has_element?(view, "#cv-download-pdf[href*='engine=latex']")
  end

  test "clicking Typst stages it into the PDF download link", %{conn: conn} do
    pin_engines([:latex, :typst])
    user = owner()

    {:ok, view, _html} = live(conn, ~p"/#{user}/cv")

    view |> element("#cv-pdf-engine-typst") |> render_click()

    assert has_element?(view, "#cv-pdf-engine-typst[aria-pressed='true']")
    refute has_element?(view, "#cv-pdf-engine-latex[aria-pressed='true']")
    assert has_element?(view, "#cv-download-pdf[href*='engine=typst']")
  end

  test "the member's persisted default pre-selects the engine", %{conn: conn} do
    pin_engines([:latex, :typst])
    user = owner()
    Repo.update!(change(user, cv_pdf_engine: "typst"))

    {:ok, view, _html} = live(conn, ~p"/#{user}/cv")

    assert has_element?(view, "#cv-pdf-engine-typst[aria-pressed='true']")
    assert has_element?(view, "#cv-download-pdf[href*='engine=typst']")
  end

  test "?engine= rides through the controller into the builder", %{conn: conn} do
    pin_engines([:latex, :typst])
    user = owner()

    {:ok, view, _html} = live(conn, ~p"/#{user}/cv?engine=typst")

    assert has_element?(view, "#cv-pdf-engine-typst[aria-pressed='true']")
    assert has_element?(view, "#cv-download-pdf[href*='engine=typst']")
  end

  test "a host that lacks the persisted engine offers the first one it can compile", %{
    conn: conn
  } do
    pin_engines([:typst])
    user = owner()
    Repo.update!(change(user, cv_pdf_engine: "latex"))

    {:ok, view, _html} = live(conn, ~p"/#{user}/cv")

    refute has_element?(view, "#cv-pdf-engine-latex")
    assert has_element?(view, "#cv-pdf-engine-typst[aria-pressed='true']")
    assert has_element?(view, "#cv-download-pdf[href*='engine=typst']")
  end

  test "a host without any engine hides the selector and the PDF download", %{conn: conn} do
    pin_engines([])
    user = owner()

    {:ok, view, _html} = live(conn, ~p"/#{user}/cv")

    refute has_element?(view, "#cv-pdf-engine-latex")
    refute has_element?(view, "#cv-pdf-engine-typst")
    refute has_element?(view, "#cv-download-pdf")
  end

  describe "the owner's PDF signing opt-out" do
    test "the owner toggles signing off for the PDF links only", %{conn: conn} do
      pin_engines([:latex, :typst])
      {conn, user} = create_and_login_user(conn)

      {:ok, view, _html} = live(conn, ~p"/#{user.username}/cv")

      assert has_element?(view, "#cv-sign-pdf[checked]")
      refute has_element?(view, "#cv-download-pdf[href*='sign=0']")

      view |> element("#cv-sign-pdf") |> render_click()

      refute has_element?(view, "#cv-sign-pdf[checked]")
      assert has_element?(view, "#cv-download-pdf[href*='engine=latex']")
      assert has_element?(view, "#cv-download-pdf[href*='sign=0']")
      refute has_element?(view, "#cv-download-docx[href*='sign=']")
      refute has_element?(view, "#cv-download-html[href*='sign=']")

      view |> element("#cv-sign-pdf") |> render_click()

      assert has_element?(view, "#cv-sign-pdf[checked]")
      refute has_element?(view, "#cv-download-pdf[href*='sign=0']")
    end

    test "a ?sign=0 visit starts opted out and the toggle clears it", %{conn: conn} do
      pin_engines([:latex, :typst])
      {conn, user} = create_and_login_user(conn)

      {:ok, view, _html} = live(conn, ~p"/#{user.username}/cv?sign=0")

      refute has_element?(view, "#cv-sign-pdf[checked]")
      assert has_element?(view, "#cv-download-pdf[href*='sign=0']")

      view |> element("#cv-sign-pdf") |> render_click()

      assert has_element?(view, "#cv-sign-pdf[checked]")
      refute has_element?(view, "#cv-download-pdf[href*='sign=0']")
    end

    test "a visitor gets no signing toggle and no sign=0 link", %{conn: conn} do
      pin_engines([:latex])
      user = owner()

      {:ok, view, _html} = live(conn, ~p"/#{user}/cv")

      refute has_element?(view, "#cv-sign-pdf")
      refute has_element?(view, "#cv-download-pdf[href*='sign=0']")

      render_hook(view, "toggle_sign_pdf", %{})
      refute has_element?(view, "#cv-download-pdf[href*='sign=0']")
    end

    test "the installation flag off hides the toggle", %{conn: conn} do
      pin_engines([:latex])
      {:ok, _} = Settings.put("pdf_signing", false)
      {conn, user} = create_and_login_user(conn)

      {:ok, view, _html} = live(conn, ~p"/#{user.username}/cv")

      refute has_element?(view, "#cv-sign-pdf")
      refute has_element?(view, "#cv-download-pdf[href*='sign=0']")
    end
  end
end
