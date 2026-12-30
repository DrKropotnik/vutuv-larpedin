defmodule VutuvWeb.CVLiveTest do
  @moduledoc """
  The interactive CV builder (issue #841): toggling a section, entry or
  identity field updates the download links so every export reflects the
  current selection; "Anonymize" hides the name/photo/contact in one click.
  """
  use VutuvWeb.ConnCase

  import Phoenix.LiveViewTest

  import Ecto.Query

  alias Vutuv.Accounts.Email
  alias Vutuv.Profiles.Language
  alias Vutuv.Profiles.WorkExperience
  alias Vutuv.Repo
  alias VutuvWeb.CVLive

  defp seed(user) do
    insert(:work_experience,
      user: user,
      title: "Senior Developer",
      organization: "ACME GmbH",
      kind: "employment",
      description: "**Led** the team\n\n- shipped things",
      start_year: 2020
    )

    insert(:work_experience,
      user: user,
      title: "Werkstudent",
      organization: "Beispiel AG",
      kind: "internship",
      start_year: 2018,
      end_year: 2019
    )

    insert(:education, user: user, school: "Universität Bremen", degree: "BSc", start_year: 2014)
    insert(:language, user: user, language_code: "en", proficiency: "c2")
    insert(:qualification, user: user, name: "AWS Certified Solutions Architect")
    insert(:social_media_account, user: user, provider: "GitHub", value: "octocat")
    user
  end

  defp owner(_context) do
    user =
      seed(
        insert(:user,
          first_name: "Erika",
          last_name: "Beispiel",
          email_confirmed?: true,
          birthdate: ~D[1990-05-15],
          gender: "female"
        )
      )

    %{owner: user}
  end

  describe "the builder page" do
    setup :owner

    test "renders the controls and the download panel", %{conn: conn, owner: owner} do
      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")

      assert has_element?(view, "#cv-anonymize")
      assert has_element?(view, "#cv-reset")
      refute has_element?(view, "#cv-print")
      assert has_element?(view, "#cv-download-docx")
      assert has_element?(view, "#cv-download-typst")
      assert has_element?(view, "#cv-download-json")
      # The full CV downloads carry no ?hide= until something is unticked.
      assert has_element?(view, "#cv-download-docx[href='/#{owner.username}/cv/download/docx']")

      # The bundled professional theme appears exactly once, selected by default.
      options =
        Regex.scan(~r(<option value="professional"[^>]*>), render(view))

      assert length(options) == 1
    end

    test "the PDF download leads the panel when an engine is available", %{
      conn: conn,
      owner: owner
    } do
      # Force the capability probe on (the test box need not have tectonic):
      # the per-engine verdict is the documented test seam.
      :persistent_term.put({Vutuv.CvPdf, :supported, :latex}, true)

      try do
        {:ok, _view, html} = live(conn, ~p"/#{owner}/cv")

        # PDF is rendered, and it is the FIRST download button — ahead of
        # Word, the historical first entry.
        assert html =~ ~s(id="cv-download-pdf")
        pdf_at = html |> String.split(~s(id="cv-download-pdf")) |> hd() |> String.length()
        docx_at = html |> String.split(~s(id="cv-download-docx")) |> hd() |> String.length()
        assert pdf_at < docx_at
      after
        :persistent_term.erase({Vutuv.CvPdf, :supported, :latex})
      end
    end

    test "the entry hint shows the description without Markdown markers", %{
      conn: conn,
      owner: owner
    } do
      {:ok, _view, html} = live(conn, ~p"/#{owner}/cv")

      # The checklist hint is one truncated line of plain text (issue #920).
      assert html =~ "Led the team"
      refute html =~ "**Led**"
    end

    test "the tagline preview shows the headline without Markdown markers", %{
      conn: conn,
      owner: owner
    } do
      owner
      |> Ecto.Changeset.change(headline: "Bei der [CoWorkLand eG](https://coworkland.de/)")
      |> Repo.update!()

      {:ok, _view, html} = live(conn, ~p"/#{owner}/cv")

      assert html =~ "Bei der CoWorkLand eG (https://coworkland.de/)"
      refute html =~ "[CoWorkLand eG]"
    end

    test "unticking a section encodes it into every download link", %{conn: conn, owner: owner} do
      internship = Repo.get_by(WorkExperience, title: "Werkstudent", user_id: owner.id)
      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")

      # A single entry (the internship) has its own toggle.
      assert has_element?(view, "input[phx-value-key='#{internship.id}']")

      # Hide the whole internship section (key "internship").
      view |> element("input[phx-value-key='internship']") |> render_click()

      assert has_element?(view, "#cv-download-docx[href*='hide=internship']")
      assert has_element?(view, "#cv-download-html[href*='hide=internship']")
    end

    test "offers toggles for the newer sections and personal details", %{conn: conn, owner: owner} do
      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")

      # Sections added after the CV shipped each get their own toggle card.
      assert has_element?(view, "input[phx-value-key='languages']")
      assert has_element?(view, "input[phx-value-key='qualifications']")
      assert has_element?(view, "input[phx-value-key='social_media']")
      # The date of birth rides in the header identity toggles.
      assert has_element?(view, "input[phx-value-key='birthdate']")
      # There is no gender toggle, and the account carrying that field again
      # does not bring one back: it is a voluntary answer kept for the
      # membership statistic, and a document members send to employers is the
      # one place it would leak.
      refute has_element?(view, "input[phx-value-key='gender']")

      # Unticking one encodes it into every download link.
      view |> element("input[phx-value-key='social_media']") |> render_click()
      assert has_element?(view, "#cv-download-docx[href*='hide=social_media']")
    end

    test "the JSON Resume explainer links to jsonresume.org (#862)", %{conn: conn, owner: owner} do
      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")

      # The download hint names "jsonresume.org" — it must be a real link so a
      # reader can reach the format's home, not bare text to retype.
      assert has_element?(view, "a[href='https://jsonresume.org']", "jsonresume.org")
    end

    test "the HTML style toggle updates the HTML download link", %{
      conn: conn,
      owner: owner
    } do
      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")

      assert has_element?(view, "#cv-style-classic[aria-pressed='true']")
      refute has_element?(view, "#cv-download-html[href*='style=wikipedia']")

      view |> element("#cv-style-wikipedia") |> render_click()

      assert has_element?(view, "#cv-style-wikipedia[aria-pressed='true']")
      assert has_element?(view, "#cv-download-html[href*='style=wikipedia']")
      assert has_element?(view, "#cv-download-html[href*='style=wikipedia']")
      # Non-HTML formats ignore the style but stay available.
      assert has_element?(view, "#cv-download-docx")

      # The selection and the style compose in the same query.
      view |> element("input[phx-value-key='languages']") |> render_click()
      assert has_element?(view, "#cv-download-html[href*='hide=languages']")
      assert has_element?(view, "#cv-download-html[href*='style=wikipedia']")

      view |> element("#cv-style-classic") |> render_click()
      refute has_element?(view, "#cv-download-html[href*='style=wikipedia']")
      assert has_element?(view, "#cv-download-html[href*='hide=languages']")
    end

    test "a ?style=wikipedia visit starts on the Wikipedia style", %{conn: conn, owner: owner} do
      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv?style=wikipedia")

      assert has_element?(view, "#cv-style-wikipedia[aria-pressed='true']")
      assert has_element?(view, "#cv-download-html[href*='style=wikipedia']")
    end

    test "Anonymize hides the identity fields in the download links", %{conn: conn, owner: owner} do
      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")

      view |> element("#cv-anonymize") |> render_click()

      assert has_element?(view, "#cv-download-docx[href*='hide=']")
      assert has_element?(view, "#cv-download-docx[href*='name']")
      assert has_element?(view, "#cv-download-docx[href*='photo']")

      # Reset clears the selection: the links go back to the full CV.
      view |> element("#cv-reset") |> render_click()
      assert has_element?(view, "#cv-download-docx[href='/#{owner.username}/cv/download/docx']")
    end
  end

  # The builder the member themself opens: it is the only render that reads the
  # contact rows straight off the member (a visitor sees only what the CV map
  # carries), so it is the only place a crash in the contact previews could hide
  # from the tests above — every other case here drives an anonymous conn.
  describe "the member's own builder" do
    defp owner_conn(context) do
      {conn, user} = create_and_login_user(context.conn)
      %{conn: conn, owner: seed(user)}
    end

    setup :owner_conn

    # The address preview piped a `Map.take/2` result straight into `Enum.join/2`,
    # which iterates `{key, value}` tuples: the whole builder died with
    # `Protocol.UndefinedError` for `String.Chars` the moment the member had an
    # address on file — a 500 on the page they open most.
    test "the contact toggles preview the member's email, phone and address rows", %{
      conn: conn,
      owner: owner
    } do
      insert(:phone_number, user: owner)

      insert(:address,
        user: owner,
        description: "Home",
        line_1: "Beispielstraße 1",
        city: "Berlin"
      )

      {:ok, view, html} = live(conn, ~p"/#{owner}/cv")

      # The owner-only save button proves this really is the owner render.
      assert has_element?(view, "#cv-save")

      assert has_element?(view, "input[phx-value-key='email']")
      assert has_element?(view, "input[phx-value-key='phone']")
      assert has_element?(view, "input[phx-value-key='address']")

      # The preview is the member's first row of the kind — the registration
      # email they registered with, which the CV map hides from visitors.
      first_email = owner |> Repo.preload(:emails) |> Map.fetch!(:emails) |> hd()
      assert html =~ first_email.value

      # Label first, then the street and the city — in that reading order, and
      # without the zip/country the CV document itself would append.
      assert html =~ "Home, Beispielstraße 1, Berlin"
    end
  end

  describe "the JSON Resume download" do
    test "is offered for a machine-opted-out member too", %{conn: conn} do
      # The JSON Resume is a member-initiated CV export of the same public CV
      # as every other format, so the agent-doc opt-out no longer hides it.
      owner = seed(insert(:user, email_confirmed?: true, noindex?: true, noai?: true))

      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")

      assert has_element?(view, "#cv-download-docx")
      assert has_element?(view, "#cv-download-json")
    end
  end

  # The CV page is public (no login), so a raw phx "toggle" event — bypassing
  # the rendered checkboxes — must not let a client store arbitrary strings in
  # the socket's :hide set and re-sort/re-join them into six download hrefs on
  # every event (F12: an unbounded-accumulation DoS).
  describe "the toggle event is hardened against arbitrary client keys (F12)" do
    setup :owner

    test "a toggle for a key the CV does not offer is ignored", %{conn: conn, owner: owner} do
      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")

      # Baseline: the full CV downloads carry no ?hide=.
      assert has_element?(view, "#cv-download-docx[href='/#{owner.username}/cv/download/docx']")

      # A raw phx event carrying an arbitrary multi-KB key is a no-op: nothing is
      # stored, the query is unchanged, so no download link gains a ?hide=.
      render_hook(view, "toggle", %{"key" => String.duplicate("x", 5_000)})

      assert has_element?(view, "#cv-download-docx[href='/#{owner.username}/cv/download/docx']")
      refute has_element?(view, "#cv-download-docx[href*='hide=']")
    end

    test "a toggle for a real CV key still toggles it", %{conn: conn, owner: owner} do
      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")

      render_hook(view, "toggle", %{"key" => "name"})
      assert has_element?(view, "#cv-download-docx[href*='hide=name']")
    end
  end

  # The builder's selection sinks to each item's own `auto_hide?` flag on an
  # explicit save (`Vutuv.CvSelection`); the next visit — and every direct
  # print/download — starts from those flags. The old member-level
  # "remember my selection" list is retired.
  describe "the per-item selection sink" do
    defp owner_conn(context) do
      {conn, user} = create_and_login_user(context.conn)
      user = seed(user)
      %{conn: conn, owner: user}
    end

    setup :owner_conn

    test "an entry the member flagged starts unticked in their own builder", %{
      conn: conn,
      owner: owner
    } do
      flagged =
        insert(:work_experience,
          user: owner,
          title: "Zu übertrieben",
          organization: "Beispiel AG",
          kind: "employment",
          start_year: 2021,
          auto_hide?: true
        )

      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")

      assert has_element?(view, "#cv-download-docx[href*='hide=#{flagged.id}']")
      # The toggle exists and is the one thing unticked.
      refute has_element?(view, "input[phx-value-key='#{flagged.id}'][checked]")
    end

    test "the member can tick a flagged entry back in for this export", %{
      conn: conn,
      owner: owner
    } do
      flagged =
        insert(:work_experience,
          user: owner,
          title: "Zurückholbar",
          organization: "Beispiel AG",
          kind: "employment",
          start_year: 2021,
          auto_hide?: true
        )

      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")
      view |> element("input[phx-value-key='#{flagged.id}']") |> render_click()

      refute has_element?(view, "#cv-download-docx[href*='hide=#{flagged.id}']")
    end

    test "saving sinks the selection onto the items and the next visit restores it", %{
      conn: conn,
      owner: owner
    } do
      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")

      # Hide the whole Languages card, then save explicitly.
      view |> element("input[phx-value-key='languages']") |> render_click()
      view |> element("#cv-save") |> render_click()

      # The flag landed on the item itself...
      language = Repo.get_by(Language, user_id: owner.id)
      assert language.auto_hide?

      # ...so a fresh visit starts from it again.
      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")
      assert has_element?(view, "#cv-download-docx[href*='hide=languages']")
    end

    test "unticking and saving brings a flagged entry back", %{conn: conn, owner: owner} do
      flagged =
        insert(:work_experience,
          user: owner,
          title: "Zurückholbar",
          organization: "Beispiel AG",
          kind: "employment",
          start_year: 2021,
          auto_hide?: true
        )

      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")
      # Tick it back in, then save: the flag is cleared on the item.
      view |> element("input[phx-value-key='#{flagged.id}']") |> render_click()
      view |> element("#cv-save") |> render_click()

      refute Repo.get!(WorkExperience, flagged.id).auto_hide?
    end

    test "a visitor sees the member's pre-hidden entries but gets no save button", %{
      owner: owner
    } do
      insert(:work_experience,
        user: owner,
        title: "Privater Job",
        organization: "Beispiel AG",
        kind: "employment",
        start_year: 2021,
        auto_hide?: true
      )

      # An anonymous visitor's own conn: the member's auto-hide flag still
      # pre-hides the entry, but only the member may save.
      {:ok, view, _html} = live(build_conn(), ~p"/#{owner}/cv")

      refute has_element?(view, "#cv-save")
      assert has_element?(view, "#cv-download-docx[href*='hide=']")
    end

    test "the HTML-view toggle ignores auto-hide in the HTML download only", %{
      conn: conn,
      owner: owner
    } do
      flagged =
        insert(:work_experience,
          user: owner,
          title: "Automatisch versteckt",
          organization: "Beispiel AG",
          kind: "employment",
          start_year: 2021,
          auto_hide?: true
        )

      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")

      # Baseline: every export honors the flagged item's auto-hide.
      assert has_element?(view, "#cv-download-docx[href*='hide=#{flagged.id}']")
      assert has_element?(view, "#cv-download-html[href*='hide=#{flagged.id}']")

      view |> element("#cv-ignore-auto-hide") |> render_click()

      assert has_element?(view, "#cv-ignore-auto-hide[checked]")

      # HTML and print omit the auto-hide key and tell the controller to
      # ignore the flags…
      refute has_element?(view, "#cv-download-html[href*='hide=#{flagged.id}']")
      refute has_element?(view, "#cv-download-html[href*='hide=#{flagged.id}']")
      assert has_element?(view, "#cv-download-html[href*='ignore_auto_hide=1']")
      assert has_element?(view, "#cv-download-html[href*='ignore_auto_hide=1']")

      # …while the file formats keep honoring it.
      assert has_element?(view, "#cv-download-docx[href*='hide=#{flagged.id}']")
      refute has_element?(view, "#cv-download-docx[href*='ignore_auto_hide=1']")

      # An explicit hide made while the toggle is on still reaches HTML.
      view |> element("input[phx-value-key='languages']") |> render_click()
      assert has_element?(view, "#cv-download-html[href*='hide=languages']")
      assert has_element?(view, "#cv-download-html[href*='ignore_auto_hide=1']")
      assert has_element?(view, "#cv-download-html[href*='hide=languages']")
    end

    test "a ?ignore_auto_hide=1 visit starts with the toggle on", %{conn: conn, owner: owner} do
      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv?ignore_auto_hide=1")

      assert has_element?(view, "#cv-ignore-auto-hide[checked]")
      assert has_element?(view, "#cv-download-html[href*='ignore_auto_hide=1']")
      assert has_element?(view, "#cv-download-html[href*='ignore_auto_hide=1']")
    end
  end

  describe "the owner's saved CV choices" do
    setup :owner_conn

    test "the season toggle rides along in every download link and Save persists it", %{
      conn: conn,
      owner: owner
    } do
      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")

      assert has_element?(view, "#cv-period-months[aria-pressed='true']")
      refute has_element?(view, "#cv-download-docx[href*='period=seasons']")

      view |> element("#cv-period-seasons") |> render_click()

      assert has_element?(view, "#cv-period-seasons[aria-pressed='true']")
      assert has_element?(view, "#cv-download-docx[href*='period=seasons']")
      assert has_element?(view, "#cv-download-html[href*='period=seasons']")

      view |> element("#cv-save") |> render_click()
      assert Repo.reload(owner).cv_period_mode == "seasons"

      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")
      assert has_element?(view, "#cv-period-seasons[aria-pressed='true']")
      assert has_element?(view, "#cv-download-docx[href*='period=seasons']")

      view |> element("#cv-period-months") |> render_click()
      refute has_element?(view, "#cv-download-docx[href*='period=seasons']")
    end

    test "a ?period=seasons visit starts on the seasons choice", %{conn: conn, owner: owner} do
      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv?period=seasons")

      assert has_element?(view, "#cv-period-seasons[aria-pressed='true']")
      assert has_element?(view, "#cv-download-docx[href*='period=seasons']")
    end

    test "the workplace-below-title toggle rides along in download links and Save persists it",
         %{conn: conn, owner: owner} do
      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")

      refute has_element?(view, "#cv-workplace-below-title[checked]")
      refute has_element?(view, "#cv-download-docx[href*='workplace_below_title']")

      view |> element("#cv-workplace-below-title") |> render_click()

      assert has_element?(view, "#cv-workplace-below-title[checked]")
      assert has_element?(view, "#cv-download-docx[href*='workplace_below_title=1']")
      assert has_element?(view, "#cv-download-html[href*='workplace_below_title=1']")

      view |> element("#cv-save") |> render_click()
      assert Repo.reload(owner).cv_workplace_below_title?

      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")
      assert has_element?(view, "#cv-workplace-below-title[checked]")
      refute has_element?(view, "#cv-download-docx[href*='workplace_below_title']")

      view |> element("#cv-workplace-below-title") |> render_click()
      refute has_element?(view, "#cv-workplace-below-title[checked]")
      assert has_element?(view, "#cv-download-docx[href*='workplace_below_title=0']")
    end

    test "a ?workplace_below_title=1 visit starts with the option on", %{
      conn: conn,
      owner: owner
    } do
      {:ok, view, _html} =
        live(conn, ~p"/#{owner}/cv?workplace_below_title=1")

      assert has_element?(view, "#cv-workplace-below-title[checked]")
      assert has_element?(view, "#cv-download-docx[href*='workplace_below_title=1']")
    end

    test "the density toggle rides along in download links and Save persists it", %{
      conn: conn,
      owner: owner
    } do
      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")

      # Standard is the untouched default, so no override param rides along.
      assert has_element?(view, "#cv-density-standard[aria-pressed='true']")
      refute has_element?(view, "#cv-download-docx[href*='density=']")

      view |> element("#cv-density-compact") |> render_click()

      assert has_element?(view, "#cv-density-compact[aria-pressed='true']")
      assert has_element?(view, "#cv-download-docx[href*='density=compact']")
      assert has_element?(view, "#cv-download-html[href*='density=compact']")

      view |> element("#cv-save") |> render_click()
      assert Repo.reload(owner).cv_density == "compact"

      # The saved choice is the baseline now: the links drop the param and a
      # reload starts on compact.
      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")
      assert has_element?(view, "#cv-density-compact[aria-pressed='true']")
      refute has_element?(view, "#cv-download-docx[href*='density=']")
    end

    test "a ?density=compact visit starts on the compact layout", %{conn: conn, owner: owner} do
      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv?density=compact")

      assert has_element?(view, "#cv-density-compact[aria-pressed='true']")
      assert has_element?(view, "#cv-download-docx[href*='density=compact']")
    end

    test "the download panel shows a compile-free page-fit estimate", %{conn: conn, owner: owner} do
      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")

      assert has_element?(view, "#cv-page-fit-estimate")
      assert render(view) =~ "Estimated about"
    end

    test "the exact page-fit button reports the rendered PDF's page count", %{
      conn: conn,
      owner: owner
    } do
      old_path = System.get_env("PATH")
      tmp = Path.join(System.tmp_dir!(), "cv-live-pagefit-#{System.unique_integer([:positive])}")
      File.mkdir_p!(tmp)

      typst = Path.join(tmp, "typst")

      File.write!(
        typst,
        "#!/bin/sh\ncat > cv.pdf <<'PDF'\n%PDF-1.4\n" <>
          "1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n" <>
          "2 0 obj\n<< /Type /Pages /Count 2 >>\nendobj\n" <>
          "trailer\n<< /Size 3 /Root 1 0 R >>\nstartxref\n0\n%%EOF\nPDF\n"
      )

      File.chmod!(typst, 0o755)
      System.put_env("PATH", tmp <> ":" <> (old_path || ""))
      Vutuv.CvPdf.reset_cache()

      on_exit(fn ->
        if old_path, do: System.put_env("PATH", old_path), else: System.delete_env("PATH")
        Vutuv.CvPdf.reset_cache()
        File.rm_rf(tmp)
      end)

      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv?engine=typst")

      assert has_element?(view, "#cv-check-page-fit")
      refute has_element?(view, "#cv-page-fit-exact")

      view |> element("#cv-check-page-fit") |> render_click()
      html = render_async(view, 5_000)

      assert html =~ ~s(id="cv-page-fit-exact")
      assert html =~ "The PDF is 2 pages at the current selection and density."

      # Changing the document invalidates the exact result until re-checked.
      view |> element("#cv-density-compact") |> render_click()
      refute has_element?(view, "#cv-page-fit-exact")
      assert has_element?(view, "#cv-check-page-fit")
    end

    test "the exact page-fit check reports a failed compile inline", %{
      conn: conn,
      owner: owner
    } do
      old_path = System.get_env("PATH")

      tmp =
        Path.join(System.tmp_dir!(), "cv-live-pagefit-fail-#{System.unique_integer([:positive])}")

      File.mkdir_p!(tmp)

      typst = Path.join(tmp, "typst")
      File.write!(typst, "#!/bin/sh\necho boom >&2\nexit 1\n")
      File.chmod!(typst, 0o755)
      System.put_env("PATH", tmp <> ":" <> (old_path || ""))
      Vutuv.CvPdf.reset_cache()

      on_exit(fn ->
        if old_path, do: System.put_env("PATH", old_path), else: System.delete_env("PATH")
        Vutuv.CvPdf.reset_cache()
        File.rm_rf(tmp)
      end)

      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv?engine=typst")

      view |> element("#cv-check-page-fit") |> render_click()
      html = render_async(view, 5_000)

      assert html =~ ~s(id="cv-page-fit-error")
      assert html =~ "The exact page count could not be checked."
    end

    test "the owner picks a date display per entry, and Save persists it", %{
      conn: conn,
      owner: owner
    } do
      entry =
        insert(:work_experience,
          user: owner,
          title: "Season picker",
          organization: "Example Ltd",
          kind: "employment",
          start_month: 3,
          start_year: 2018,
          end_month: 8,
          end_year: 2020
        )

      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")

      # Section dropdown: Default initially, per-entry dropdown hidden until
      # the section switches to Per-item.
      assert has_element?(view, "#cv-section-period-employment option[selected][value='default']")
      refute has_element?(view, "#cv-entry-period-#{entry.id}")

      view
      |> element("#cv-section-period-form-employment")
      |> render_change(%{"key" => "employment", "mode" => "per_item"})

      assert has_element?(
               view,
               "#cv-section-period-employment option[selected][value='per_item']"
             )

      assert has_element?(view, "#cv-entry-period-#{entry.id}")
      assert has_element?(view, "#cv-entry-period-#{entry.id} option[selected][value='']")

      view
      |> element("#cv-entry-period-form-#{entry.id}")
      |> render_change(%{"id" => entry.id, "period" => "seasons"})

      assert has_element?(view, "#cv-entry-period-#{entry.id} option[selected][value='seasons']")
      assert render(view) =~ "Spring 2018 - Summer 2020"

      view |> element("#cv-save") |> render_click()

      assert Repo.reload(entry).cv_period_mode == "seasons"

      # After a reload the mixed/overridden section reopens in Per-item mode and
      # the stored choice is selected.
      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")
      assert Repo.reload(entry).cv_period_mode == "seasons"
      assert has_element?(view, "#cv-entry-period-#{entry.id} option[selected][value='seasons']")

      # Clearing it to Default falls back to numeric month ranges.
      view
      |> element("#cv-entry-period-form-#{entry.id}")
      |> render_change(%{"id" => entry.id, "period" => ""})

      assert render(view) =~ "3/2018 - 8/2020"

      view |> element("#cv-save") |> render_click()
      assert Repo.reload(entry).cv_period_mode == nil
    end

    test "the section date dropdown applies a mode to every entry and persists on Save", %{
      conn: conn,
      owner: owner
    } do
      entry =
        insert(:work_experience,
          user: owner,
          title: "Section dates",
          organization: "Example Ltd",
          kind: "employment",
          start_month: 3,
          start_year: 2018,
          end_month: 8,
          end_year: 2020
        )

      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")

      view
      |> element("#cv-section-period-form-employment")
      |> render_change(%{"key" => "employment", "mode" => "seasons"})

      assert has_element?(view, "#cv-section-period-employment option[selected][value='seasons']")
      refute has_element?(view, "#cv-entry-period-#{entry.id}")
      assert render(view) =~ "Spring 2018 - Summer 2020"

      view |> element("#cv-save") |> render_click()
      assert Repo.reload(entry).cv_period_mode == "seasons"
    end

    test "the print style is persisted on Save and reused on the next visit", %{
      conn: conn,
      owner: owner
    } do
      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")

      # While the choice differs from the persisted one it rides in the link…
      view |> element("#cv-style-wikipedia") |> render_click()
      assert has_element?(view, "#cv-download-html[href*='style=wikipedia']")

      view |> element("#cv-save") |> render_click()
      assert Repo.reload(owner).cv_style == "wikipedia"

      # …once saved it is the baseline, so the link drops the override param
      # and the next visit starts on the saved style.
      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")
      assert has_element?(view, "#cv-style-wikipedia[aria-pressed='true']")
      refute has_element?(view, "#cv-download-html[href*='style=wikipedia']")

      # Switching back to classic is again a difference, so it rides along.
      view |> element("#cv-style-classic") |> render_click()
      assert has_element?(view, "#cv-download-html[href*='style=classic']")
    end

    test "the ignore-auto-hide choice is persisted on Save", %{conn: conn, owner: owner} do
      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")

      view |> element("#cv-ignore-auto-hide") |> render_click()
      assert has_element?(view, "#cv-download-html[href*='ignore_auto_hide=1']")

      view |> element("#cv-save") |> render_click()
      assert Repo.reload(owner).cv_ignore_auto_hide?

      # Saved: the toggle stays on and the link no longer needs the param.
      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")
      assert has_element?(view, "#cv-ignore-auto-hide[checked]")
      refute has_element?(view, "#cv-download-html[href*='ignore_auto_hide=1']")
    end

    test "the signing choice is persisted on Save while the installation signs", %{
      conn: conn,
      owner: owner
    } do
      :persistent_term.put({Vutuv.CvPdf, :supported, :latex}, true)
      {:ok, _} = Vutuv.Settings.put("pdf_signing", true)

      try do
        {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")

        # Default is "sign"; opting out differs from the persisted default,
        # so it rides in the PDF link as ?sign=0.
        assert has_element?(view, "#cv-sign-pdf[checked]")
        refute has_element?(view, "#cv-download-pdf[href*='sign=']")

        view |> element("#cv-sign-pdf") |> render_click()
        refute has_element?(view, "#cv-sign-pdf[checked]")
        assert has_element?(view, "#cv-download-pdf[href*='sign=0']")

        view |> element("#cv-save") |> render_click()
        refute Repo.reload(owner).cv_sign_pdf?

        # Saved: the toggle stays off and the link needs no param.
        {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")
        refute has_element?(view, "#cv-sign-pdf[checked]")
        refute has_element?(view, "#cv-download-pdf[href*='sign=']")
      after
        :persistent_term.erase({Vutuv.CvPdf, :supported, :latex})
        {:ok, _} = Vutuv.Settings.put("pdf_signing", false)
      end
    end

    test "the LaTeX template selection is persisted on Save and reused", %{
      conn: conn,
      owner: owner
    } do
      {:ok, template} =
        Vutuv.CvTemplates.create(owner.id, %{name: "Mine", format: "latex", body: "x"})

      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")

      # The select rides in a form now (a phx-change input outside a form
      # throws in the browser); the handler reads `id` (the select's name)
      # and `format` (the form's phx-value).
      view
      |> element("#cv-latex-template-form")
      |> render_change(%{"id" => template.id, "format" => "latex"})

      assert has_element?(view, "#cv-download-tex[href*='template=#{template.id}']")

      view |> element("#cv-save") |> render_click()
      assert Repo.reload(owner).cv_latex_template == template.id

      # Saved: the selector starts on it and the link needs no param.
      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")
      assert has_element?(view, ~s|#cv-latex-template option[selected][value="#{template.id}"]|)
      refute has_element?(view, "#cv-download-tex[href*='template=']")
    end

    test "the owner picks which contacts each CV kind exports, and Save persists them", %{
      conn: conn,
      owner: owner
    } do
      # Start from a known set: the factory user carries a registration email.
      Repo.delete_all(from(e in Email, where: e.user_id == ^owner.id))
      first_email = insert(:email, user: owner, value: "first@example.com")
      second_email = insert(:email, user: owner, value: "second@example.com")
      insert(:phone_number, user: owner, value: "+49 30 111111")
      insert(:address, user: owner, city: "Berlin")

      {:ok, view, html} = live(conn, ~p"/#{owner}/cv")

      assert html =~ "cv-contact-details"
      assert has_element?(view, "input[name='cv-contact-email'][checked]")

      assert has_element?(
               view,
               "input[name='cv-contact-email'][phx-value-id='#{first_email.id}'][checked]"
             )

      view
      |> element("input[name='cv-contact-email'][phx-value-id='#{first_email.id}']")
      |> render_click()

      # The unsaved choice rides in every download link.
      assert has_element?(
               view,
               "#cv-download-docx[href*='emails=#{second_email.id}']"
             )

      view |> element("#cv-save") |> render_click()

      reloaded = Repo.reload(owner)
      assert reloaded.cv_email_ids == [second_email.id]
      assert reloaded.cv_primary_email_id == second_email.id
      refute has_element?(view, "#cv-download-docx[href*='emails=']")

      # The next visit starts from the saved multi-contact selection.
      {:ok, view, html} = live(conn, ~p"/#{owner}/cv")
      assert html =~ "second@example.com"

      assert has_element?(
               view,
               "input[name='cv-contact-email'][phx-value-id='#{second_email.id}'][checked]"
             )

      refute has_element?(
               view,
               "input[name='cv-contact-email'][phx-value-id='#{first_email.id}'][checked]"
             )
    end

    test "a visitor sees no contact picker", %{owner: owner} do
      {:ok, view, _html} = live(build_conn(), ~p"/#{owner}/cv")

      refute has_element?(view, "#cv-contact-details")
      refute has_element?(view, "input[name='cv-contact-email']")
    end

    test "the owner moves whole sections and Save persists the order", %{conn: conn, owner: owner} do
      {:ok, view, _html} = live(conn, ~p"/#{owner}/cv")

      # The seed carries employment and internship sections; move the
      # internship above the professional experience.
      assert has_element?(view, "#cv-move-section-internship-up")
      view |> element("#cv-move-section-internship-up") |> render_click()

      html = render(view)
      assert html =~ "Internships"
      # The preview re-orders: the internship heading now precedes the
      # professional-experience heading.
      internship_at = html |> String.split("Internships") |> hd() |> String.length()
      employment_at = html |> String.split("Professional Experience") |> hd() |> String.length()

      assert internship_at < employment_at

      view |> element("#cv-save") |> render_click()

      assert Repo.reload(owner).cv_section_order == ["internship", "employment", "education"]

      {:ok, _view, html} = live(conn, ~p"/#{owner}/cv")
      internship_at = html |> String.split("Internships") |> hd() |> String.length()
      employment_at = html |> String.split("Professional Experience") |> hd() |> String.length()
      assert internship_at < employment_at
    end

    test "a visitor sees no section move controls", %{owner: owner} do
      {:ok, view, _html} = live(build_conn(), ~p"/#{owner}/cv")

      refute has_element?(view, "#cv-move-section-internship-up")
    end
  end

  describe "apply_toggle/3 (the pure toggle core)" do
    test "ignores a key the CV does not offer" do
      allowed = MapSet.new(["name", "photo"])
      assert CVLive.apply_toggle(MapSet.new(), "bogus", allowed) == MapSet.new()
    end

    test "flips an offered key on and back off" do
      allowed = MapSet.new(["name"])

      on = CVLive.apply_toggle(MapSet.new(), "name", allowed)
      assert MapSet.member?(on, "name")

      off = CVLive.apply_toggle(on, "name", allowed)
      refute MapSet.member?(off, "name")
    end

    test "refuses to grow the hide set past the cap" do
      # 600 legitimate keys on offer, but the set can never hold more than 500.
      allowed = MapSet.new(for i <- 0..599, do: "k#{i}")

      full =
        Enum.reduce(0..599, MapSet.new(), fn i, acc ->
          CVLive.apply_toggle(acc, "k#{i}", allowed)
        end)

      assert MapSet.size(full) == 500

      # A further offered, not-yet-hidden key is refused once the cap is hit...
      next = Enum.find(0..599, fn i -> not MapSet.member?(full, "k#{i}") end)
      assert CVLive.apply_toggle(full, "k#{next}", allowed) == full

      # ...but removing an already-hidden key still works at the cap.
      [some | _] = MapSet.to_list(full)
      refute MapSet.member?(CVLive.apply_toggle(full, some, allowed), some)
    end
  end
end
