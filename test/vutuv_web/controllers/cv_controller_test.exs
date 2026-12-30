defmodule VutuvWeb.CVControllerTest do
  @moduledoc """
  The formatted CV at /:slug/cv (issue #841): the print-ready view and the
  file downloads (HTML / LaTeX / Word / OpenDocument / JSON Resume). Public
  like the profile — every viewer gets the CV built from the data they may
  see, with contacts following the member's per-audience CV visibility
  settings — and every part is excludable via the `?hide=` selection so a
  recruiter can tailor or anonymize it.
  """
  use VutuvWeb.ConnCase

  alias Ecto.Changeset
  alias Vutuv.Accounts.Email
  alias Vutuv.Avatar
  alias Vutuv.ImageHelpers
  alias Vutuv.Profiles.SocialMediaAccount
  alias Vutuv.Profiles.WorkExperience
  alias Vutuv.Repo

  @login %{
    "emails" => %{"0" => %{"value" => "cv-owner@example.com"}},
    "first_name" => "Erika",
    "last_name" => "Beispiel",
    "salutation" => "ms",
    "tag_list" => @registration_tags
  }

  # A profile with every CV section filled: the three work-experience
  # categories from issue #840, two education categories (#849), a link, a
  # spoken language (#865), a certificate (#859), a social media account and
  # personal details. The employment description carries the characters each
  # format must escape plus Markdown (issue #905) each format must render
  # per its own vocabulary (issue #920).
  defp seed_profile(user) do
    qualification =
      insert(:qualification,
        user: user,
        name: "AWS Certified Solutions Architect",
        issuer: "Amazon Web Services",
        awarded_year: 2023
      )

    # Cites the certificate (issue #858), so every CV format carries the
    # "With qualification" line in this entry's description/summary.
    insert(:work_experience,
      user: user,
      title: "Senior Developer",
      organization: "ACME GmbH",
      kind: "employment",
      qualification: qualification,
      description:
        "Shipping <fast> & 100% maintainable code_bases\n\n" <>
          "- **Led** the [platform](https://acme.example/docs) team\n- Cut deploy times",
      start_month: 3,
      start_year: 2020,
      end_month: nil,
      end_year: nil
    )

    insert(:work_experience,
      user: user,
      title: "Werkstudent",
      organization: "Beispiel AG",
      kind: "internship",
      start_year: 2018,
      end_year: 2019
    )

    insert(:work_experience,
      user: user,
      title: "Jugendtrainer",
      organization: "SV Musterstadt",
      kind: "volunteer",
      start_year: 2015,
      end_year: 2017
    )

    insert(:education,
      user: user,
      school: "Universität Bremen",
      degree: "BSc",
      faculty: "Faculty 0",
      field_of_study: "Informatik",
      kind: "university",
      start_year: 2014,
      end_year: 2018
    )

    insert(:url, user: user, value: "https://blog.example.org/", description: "Blog")

    insert(:address,
      user: user,
      line_1: "Musterstraße 1",
      zip_code: "12345",
      city: "Musterstadt",
      country: "Deutschland"
    )

    insert(:language, user: user, language_code: "en", proficiency: "c2")

    insert(:social_media_account, user: user, provider: "GitHub", value: "octocat")

    user
    |> Changeset.change(%{birthdate: ~D[1990-05-15]})
    |> Repo.update!()
  end

  defp login_with_profile(conn) do
    {conn, user} = create_and_login_user(conn, @login)
    {conn, seed_profile(user)}
  end

  describe "OpenGraph" do
    test "names the member's CV in the title and description", %{conn: conn} do
      owner = seed_profile(insert(:activated_user, first_name: "Erika", last_name: "Beispiel"))

      body = conn |> get(~p"/#{owner}/cv") |> html_response(200)

      # The shared-link card reads as this person's CV, not the site pitch.
      assert body =~
               ~r{<meta[^>]+property="og:title"[^>]+content="CV of Erika Beispiel">}

      assert body =~ ~s(property="og:description" content="The CV of Erika Beispiel on vutuv)
      refute body =~ "Your Fast and Free Career Network"
      # The avatar stays the OG image (og:type profile), so the card shows the face.
      assert body =~ ~r{<meta[^>]+property="og:type"[^>]+content="profile">}
    end
  end

  describe "the profile page" do
    test "links the CV builder for every visitor", %{conn: conn} do
      owner = seed_profile(insert(:activated_user))

      body = conn |> get(~p"/#{owner}") |> html_response(200)

      # The card offers only the way into the builder; the download formats
      # live there, not on the profile.
      assert body =~ ~s(href="/#{owner.username}/cv")
      refute body =~ ~s(href="/#{owner.username}/cv/download/docx")
    end

    test "draws the CV's first page as the card's thumbnail", %{conn: conn} do
      owner = seed_profile(insert(:activated_user, first_name: "Erika", last_name: "Beispiel"))

      body = conn |> get(~p"/#{owner}") |> html_response(200)

      # The print document itself rather than a picture of it, so there is
      # nothing to regenerate when the profile changes.
      [frame] = elements(body, "#profile-cv-card iframe")
      page = attribute(frame, "srcdoc")
      assert page =~ "Erika Beispiel"
      assert page =~ "Senior Developer, ACME GmbH"
      refute page =~ "print dialog"
      # Member-written markup that may not run anything.
      assert attribute(frame, "sandbox") == "allow-same-origin"
    end

    test "the thumbnail's magnifier opens the page in the lightbox", %{conn: conn} do
      owner = seed_profile(insert(:activated_user))

      body = conn |> get(~p"/#{owner}") |> html_response(200)

      # The corner every post thumbnail carries, naming the frame to show
      # instead of a picture, since the page is a document and not an image.
      [corner] = elements(body, "#profile-cv-card [data-lightbox-gallery] [data-lightbox-photo]")
      assert attribute(corner, "data-photo-frame") == "profile-cv-card-frame"
      assert [_frame] = elements(body, "iframe#profile-cv-card-frame[srcdoc]")
    end

    test "the card speaks German to a German browser", %{conn: conn} do
      owner = seed_profile(insert(:activated_user))

      body =
        conn
        |> put_req_header("accept-language", "de-DE,de")
        |> get(~p"/#{owner}")
        |> html_response(200)

      assert text_of(body, "#profile-cv-card") =~
               "Dieses Profil als Lebenslauf für Bewerbungen: auswählen, anonymisieren, drucken oder herunterladen."

      [frame] = elements(body, "#profile-cv-card iframe")
      assert attribute(frame, "title") == "Lebenslauf-Vorschau"
      [corner] = elements(body, "#profile-cv-card [data-lightbox-photo]")
      assert attribute(corner, "aria-label") == "Lebenslauf vergrößern"
      # The page is built in a task beside the profile's other loads, and a
      # task does not inherit the request's language.
      assert attribute(frame, "srcdoc") =~ "Berufserfahrung"
    end

    test "the thumbnail shows each viewer the CV they would download", %{conn: conn} do
      {conn, owner} = login_with_profile(conn)

      # The owner's own CV carries the address; a guest gets it too when the
      # member allows it for logged-out visitors…
      assert conn |> get(~p"/#{owner}") |> html_response(200) |> cv_thumbnail() =~
               "cv-owner@example.com"

      assert build_conn() |> get(~p"/#{owner}") |> html_response(200) |> cv_thumbnail() =~
               "cv-owner@example.com"

      # …and not when the anonymous CV display mode hides it.
      Repo.get_by!(Email, user_id: owner.id)
      |> Changeset.change(%{cv_anonymous_display: "hidden"})
      |> Repo.update!()

      refute build_conn() |> get(~p"/#{owner}") |> html_response(200) |> cv_thumbnail() =~
               "cv-owner@example.com"
    end

    test "the thumbnail carries about one page, not the whole history", %{conn: conn} do
      owner = insert(:activated_user)

      for i <- 1..12 do
        insert(:work_experience,
          user: owner,
          kind: "employment",
          title: "Role #{String.pad_leading(Integer.to_string(i), 2, "0")}",
          organization: "Firma",
          description: String.duplicate("word ", 400),
          start_year: 2025 - i,
          end_year: 2026 - i
        )
      end

      # The print lists links after every section, so a full page leaves it out.
      insert(:url, user: owner, value: "https://tail.example.org/")

      page = conn |> get(~p"/#{owner}") |> html_response(200) |> cv_thumbnail()

      assert page =~ "Role 01"
      refute page =~ "Role 12"
      refute page =~ "tail.example.org"
    end

    test "the thumbnail links the served avatar instead of inlining it", %{conn: conn} do
      owner =
        :activated_user
        |> insert(avatar: "me.png", avatar_fingerprint: "abc123def456")
        |> ImageHelpers.with_image_rows()

      page = conn |> get(~p"/#{owner}") |> html_response(200) |> cv_thumbnail()

      assert page =~ ~s(class="photo" src="#{Avatar.url(owner, :thumb)}")
      refute page =~ "data:image"
    end
  end

  # The document the profile card's thumbnail frame draws.
  defp cv_thumbnail(body) do
    [frame] = elements(body, "#profile-cv-card iframe")
    attribute(frame, "srcdoc")
  end

  describe "the print-ready view" do
    test "renders a standalone print document with every section", %{conn: conn} do
      {conn, user} = login_with_profile(conn)

      body = conn |> get(~p"/#{user}/cv/download/html") |> html_response(200)

      # A standalone document with its own print stylesheet — not an app page.
      assert body =~ "@media print"
      refute body =~ "app-shell-lv"

      assert body =~ "Erika Beispiel"
      assert body =~ "Senior Developer"
      assert body =~ "ACME GmbH"
      # The issue #840 + #849 categories become the CV sections.
      assert body =~ "Werkstudent"
      assert body =~ "Jugendtrainer"
      assert body =~ "Universität Bremen"
      assert body =~ ~s(<div class="entry-faculty">Faculty 0, Universität Bremen</div>)
      assert body =~ "blog.example.org"
      assert body =~ "cv-owner@example.com"
      assert body =~ "alpha-tag"

      # The vutuv profile link is a real clickable link, not plain text.
      profile_url = "#{VutuvWeb.Endpoint.url()}/#{user.username}"
      assert body =~ ~s(<a href="#{profile_url}">#{profile_url}</a>)

      # The user-written description is escaped, never raw HTML.
      assert body =~ "Shipping &lt;fast&gt; &amp; 100% maintainable code_bases"
      refute body =~ "<fast>"

      # Its Markdown renders like on the profile (issue #920): bold, a real
      # bullet list, a clickable link — no literal markers.
      assert body =~ "<strong>Led</strong>"
      assert body =~ ~r{<li>.*platform.*</li>}s
      assert body =~ ~s(href="https://acme.example/docs")
      refute body =~ "**Led**"

      # The cited credential (issue #858) closes out the entry's description.
      assert body =~ "With qualification: AWS Certified Solutions Architect"
    end

    test "carries the newer sections and honors hiding them", %{conn: conn} do
      {conn, user} = login_with_profile(conn)

      body = conn |> get(~p"/#{user}/cv/download/html") |> html_response(200)

      # Sections added after the CV shipped are all present: spoken languages
      # (#865), certificates (#859), social media accounts and personal details.
      assert body =~ "English"
      assert body =~ "AWS Certified Solutions Architect"
      assert body =~ "GitHub"
      assert body =~ "octocat"
      # The date of birth (its year is unique — work years differ).
      assert body =~ "1990"

      # Each new part is excludable through ?hide, like every other.
      hidden =
        conn
        |> recycle()
        |> get(~p"/#{user}/cv/download/html?#{[hide: "social_media,languages,birthdate"]}")
        |> html_response(200)

      refute hidden =~ "octocat"
      refute hidden =~ "English"
      refute hidden =~ "1990"
      # An untouched new section stays.
      assert hidden =~ "AWS Certified Solutions Architect"
    end

    test "honors the ?hide selection: sections, entries and identity fields", %{conn: conn} do
      {conn, user} = login_with_profile(conn)
      internship = Repo.get_by(WorkExperience, title: "Werkstudent", user_id: user.id)

      # Hide a whole section (tags), a single entry (the internship) and the
      # name (anonymize).
      hide = "tags,name,#{internship.id}"
      body = conn |> get(~p"/#{user}/cv/download/html?#{[hide: hide]}") |> html_response(200)

      refute body =~ "alpha-tag"
      refute body =~ "Werkstudent"
      refute body =~ "Erika Beispiel"
      # The rest of the CV is still there.
      assert body =~ "Senior Developer"
      assert body =~ "Universität Bremen"
    end

    test "a direct render honors the member's auto_hide? flags without ?hide", %{conn: conn} do
      {conn, user} = login_with_profile(conn)
      werkstudent = Repo.get_by(WorkExperience, title: "Werkstudent", user_id: user.id)
      Repo.update!(Changeset.change(werkstudent, auto_hide?: true))

      # A print with no ?hide= leaves the flagged entry out on its own…
      body = conn |> get(~p"/#{user}/cv/download/html") |> html_response(200)

      refute body =~ "Werkstudent"
      assert body =~ "Senior Developer"
      assert body =~ "Universität Bremen"

      # …and so does a download.
      html = conn |> recycle() |> get(~p"/#{user}/cv/download/html") |> html_response(200)
      refute html =~ "Werkstudent"
    end

    test "ignore_auto_hide brings auto-hidden items back in HTML only, keeping contacts obfuscated",
         %{conn: conn} do
      owner = seed_profile(insert(:activated_user))
      werkstudent = Repo.get_by(WorkExperience, title: "Werkstudent", user_id: owner.id)
      Repo.update!(Changeset.change(werkstudent, auto_hide?: true))

      insert(:email,
        user: owner,
        value: "hidden-contact@example.com",
        public?: false,
        cv_anonymous_display: "hidden"
      )

      insert(:email,
        user: owner,
        value: "encoded-contact@example.com",
        public?: false,
        cv_anonymous_display: "encoded"
      )

      # Print and HTML download bring the auto-hidden entry back…
      print =
        conn
        |> get(~p"/#{owner}/cv/download/html?#{[ignore_auto_hide: "1"]}")
        |> html_response(200)

      assert print =~ "Werkstudent"

      html =
        conn
        |> recycle()
        |> get(~p"/#{owner}/cv/download/html?#{[ignore_auto_hide: "1"]}")
        |> html_response(200)

      assert html =~ "Werkstudent"

      # …while the contacts keep their per-audience display modes: hidden stays
      # out, encoded stays obfuscated.
      for body <- [print, html] do
        refute body =~ "hidden-contact@example.com"
        refute body =~ "encoded-contact@example.com"
        assert body =~ "&#101;"
      end

      # An explicit ?hide= still trims the HTML view.
      trimmed =
        conn
        |> recycle()
        |> get(
          ~p"/#{owner}/cv/download/html?#{[ignore_auto_hide: "1", hide: "#{werkstudent.id}"]}"
        )
        |> html_response(200)

      refute trimmed =~ "Werkstudent"

      # The file formats never take the HTML-only escape hatch.
      docx =
        conn
        |> recycle()
        |> get(~p"/#{owner}/cv/download/docx?#{[ignore_auto_hide: "1"]}")

      assert docx.status == 200
      refute docx.resp_body =~ "Werkstudent"
    end

    test "a custom social network name labels the CV but keeps the handle and provider URL", %{
      conn: conn
    } do
      owner = seed_profile(insert(:activated_user))
      account = Repo.get_by(SocialMediaAccount, user_id: owner.id)

      account
      |> Changeset.change(
        provider: "Mastodon",
        value: "user@example.social",
        label: "Vutuv"
      )
      |> Repo.update!()

      body = conn |> get(~p"/#{owner}/cv/download/html") |> html_response(200)
      assert body =~ "Vutuv"
      assert body =~ "https://example.social/@user"
      refute body =~ "Mastodon"

      resume = conn |> recycle() |> get(~p"/#{owner}/cv/download/json") |> json_response(200)

      assert Enum.any?(
               resume["basics"]["profiles"],
               &(&1["network"] == "Vutuv" and &1["username"] == "@user@example.social" and
                   &1["url"] == "https://example.social/@user")
             )
    end

    test "the Wikipedia style is selectable and combines with ?hide", %{conn: conn} do
      {conn, user} = login_with_profile(conn)

      classic = conn |> get(~p"/#{user}/cv/download/html") |> html_response(200)
      assert classic =~ ~s(<body class="cv-style-classic">)
      refute classic =~ "cv-style-wikipedia"

      wikipedia =
        conn
        |> recycle()
        |> get(~p"/#{user}/cv/download/html?#{[style: "wikipedia", hide: "tags"]}")
        |> html_response(200)

      assert wikipedia =~ ~s(<body class="cv-style-wikipedia">)
      assert wikipedia =~ "#36c"
      refute wikipedia =~ "alpha-tag"
      assert wikipedia =~ "Erika Beispiel"
    end

    test "a saved style is applied to downloads without ?style, and ?style overrides it", %{
      conn: conn
    } do
      {conn, user} = login_with_profile(conn)
      Repo.update!(Changeset.change(user, cv_style: "wikipedia"))

      # No ?style → the persisted wikipedia style.
      body = conn |> get(~p"/#{user}/cv/download/html") |> html_response(200)
      assert body =~ ~s(<body class="cv-style-wikipedia">)

      # An explicit ?style=classic wins for this download.
      classic =
        conn
        |> recycle()
        |> get(~p"/#{user}/cv/download/html?#{[style: "classic"]}")
        |> html_response(200)

      assert classic =~ ~s(<body class="cv-style-classic">)
    end

    test "a saved ignore_auto_hide is applied to HTML downloads, and ?ignore_auto_hide=0 overrides",
         %{conn: conn} do
      {conn, user} = login_with_profile(conn)
      werkstudent = Repo.get_by(WorkExperience, title: "Werkstudent", user_id: user.id)
      Repo.update!(Changeset.change(werkstudent, auto_hide?: true))
      Repo.update!(Changeset.change(user, cv_ignore_auto_hide?: true))

      # No param → the persisted preference brings the auto-hidden entry back.
      body = conn |> get(~p"/#{user}/cv/download/html") |> html_response(200)
      assert body =~ "Werkstudent"

      # An explicit ?ignore_auto_hide=0 wins for this download.
      hidden =
        conn
        |> recycle()
        |> get(~p"/#{user}/cv/download/html?#{[ignore_auto_hide: "0"]}")
        |> html_response(200)

      refute hidden =~ "Werkstudent"
    end
  end

  describe "the downloads" do
    test "HTML opens in the browser instead of downloading", %{conn: conn} do
      {conn, user} = login_with_profile(conn)

      conn = get(conn, ~p"/#{user}/cv/download/html")

      assert response_content_type(conn, :html) =~ "text/html"
      assert [disposition] = get_resp_header(conn, "content-disposition")
      assert disposition =~ "inline"
      assert disposition =~ "cv-#{user.username}"
      assert conn.resp_body =~ "Erika Beispiel"
    end

    test "the HTML download honors the Wikipedia style", %{conn: conn} do
      {conn, user} = login_with_profile(conn)

      conn = get(conn, ~p"/#{user}/cv/download/html?#{[style: "wikipedia"]}")

      assert conn.resp_body =~ ~s(<body class="cv-style-wikipedia">)
      assert conn.resp_body =~ "Linux Libertine"
    end

    test "the print and file downloads honor ?period=seasons", %{conn: conn} do
      {conn, user} = login_with_profile(conn)

      print =
        conn |> get(~p"/#{user}/cv/download/html?#{[period: "seasons"]}") |> html_response(200)

      assert print =~ "Spring 2020 - Present"
      refute print =~ "3/2020"

      tex =
        conn
        |> recycle()
        |> get(~p"/#{user}/cv/download/tex?#{[period: "seasons"]}")
        |> response(200)

      assert tex =~ "Spring 2020 \\textendash{} Present"
    end

    test "a download without ?period inherits the member's persisted default", %{conn: conn} do
      {conn, user} = login_with_profile(conn)

      user
      |> Changeset.change(%{cv_period_mode: "seasons"})
      |> Repo.update!()

      tex = conn |> get(~p"/#{user}/cv/download/tex") |> response(200)

      assert tex =~ "Spring 2020 \\textendash{} Present"
      refute tex =~ "3/2020"
    end

    test "the file formats stay attachments", %{conn: conn} do
      {conn, user} = login_with_profile(conn)

      conn = get(conn, ~p"/#{user}/cv/download/docx")

      assert [disposition] = get_resp_header(conn, "content-disposition")
      assert disposition =~ "attachment"
    end

    test "every selected contact renders in every format", %{conn: conn} do
      {conn, user} = login_with_profile(conn)
      first_email = insert(:email, user: user, value: "first@example.com")
      second_email = insert(:email, user: user, value: "second@example.com")
      second_phone = insert(:phone_number, user: user, value: "+49 30 222222")
      second_address = insert(:address, user: user, city: "Lisbon", country: "Portugal")

      user =
        user
        |> Changeset.change(%{
          cv_email_ids: [first_email.id, second_email.id],
          cv_phone_ids: [second_phone.id],
          cv_address_ids: [second_address.id]
        })
        |> Repo.update!()

      html = conn |> get(~p"/#{user}/cv/download/html") |> html_response(200)
      tex = conn |> recycle() |> get(~p"/#{user}/cv/download/tex") |> response(200)
      typst = conn |> recycle() |> get(~p"/#{user}/cv/download/typst") |> response(200)

      docx =
        conn
        |> recycle()
        |> get(~p"/#{user}/cv/download/docx")
        |> response(200)
        |> unzipped()
        |> Map.fetch!("word/document.xml")

      odt =
        conn
        |> recycle()
        |> get(~p"/#{user}/cv/download/odt")
        |> response(200)
        |> unzipped()
        |> Map.fetch!("content.xml")

      resume = conn |> recycle() |> get(~p"/#{user}/cv/download/json") |> json_response(200)

      for body <- [html, tex, typst, docx, odt] do
        assert body =~ "second@example.com"
        assert body =~ "+49 (30) 222222"
        assert body =~ "Lisbon"
      end

      assert resume["basics"]["email"] =~ "second@example.com"
      assert resume["basics"]["phone"] =~ "+49 (30) 222222"
      assert resume["basics"]["location"]["address"] =~ "Lisbon"
    end

    test "the contact query params override the persisted selection for one export", %{
      conn: conn
    } do
      {conn, user} = login_with_profile(conn)
      first_email = insert(:email, user: user, value: "first@example.com")
      second_email = insert(:email, user: user, value: "second@example.com")

      user =
        user
        |> Changeset.change(%{cv_email_ids: [first_email.id, second_email.id]})
        |> Repo.update!()

      # The persisted selection exports both emails…
      both = conn |> get(~p"/#{user}/cv/download/tex") |> response(200)
      assert both =~ "first@example.com"
      assert both =~ "second@example.com"

      # …while the query override (the builder's unsaved choice riding the
      # download link) narrows this export to just the second.
      only_second =
        conn
        |> recycle()
        |> get(~p"/#{user}/cv/download/tex?emails=#{second_email.id}")
        |> response(200)

      refute only_second =~ "first@example.com"
      assert only_second =~ "second@example.com"

      # An empty value is the explicit "none" choice.
      none =
        conn
        |> recycle()
        |> get(~p"/#{user}/cv/download/tex?emails=")
        |> response(200)

      refute none =~ "first@example.com"
      refute none =~ "second@example.com"
    end

    test "the density query param switches the layout for one export", %{conn: conn} do
      {conn, user} = login_with_profile(conn)

      # Untouched members render the roomier standard density…
      standard = conn |> get(~p"/#{user}/cv/download/tex") |> response(200)
      assert standard =~ ~S(\usepackage[margin=24mm]{geometry})

      # …and `?density=compact` opts into the tighter one-page layout.
      compact =
        conn
        |> recycle()
        |> get(~p"/#{user}/cv/download/tex?density=compact")
        |> response(200)

      assert compact =~ ~S(\usepackage[margin=22mm]{geometry})
    end

    test "Typst is downloadable source", %{conn: conn} do
      {conn, user} = login_with_profile(conn)

      conn = get(conn, ~p"/#{user}/cv/download/typst")

      assert [content_type] = get_resp_header(conn, "content-type")
      assert content_type =~ "application/x-typst"
      assert [disposition] = get_resp_header(conn, "content-disposition")
      assert disposition =~ "attachment"
      assert conn.resp_body =~ "#set page"
    end

    test "shows only the city, never the full street address", %{conn: conn} do
      owner = seed_profile(insert(:activated_user))

      html = conn |> get(~p"/#{owner}/cv/download/html") |> html_response(200)
      tex = conn |> recycle() |> get(~p"/#{owner}/cv/download/tex") |> response(200)

      docx =
        conn
        |> recycle()
        |> get(~p"/#{owner}/cv/download/docx")
        |> response(200)
        |> unzipped()
        |> Map.fetch!("word/document.xml")

      odt =
        conn
        |> recycle()
        |> get(~p"/#{owner}/cv/download/odt")
        |> response(200)
        |> unzipped()
        |> Map.fetch!("content.xml")

      resume = conn |> recycle() |> get(~p"/#{owner}/cv/download/json") |> json_response(200)

      assert resume["basics"]["location"] == %{"address" => "Musterstadt"}

      for body <- [html, tex, docx, odt] do
        assert body =~ "Musterstadt"
        refute body =~ "Musterstraße"
        refute body =~ "12345"
        refute body =~ "Deutschland"
      end
    end

    test "a known province is abbreviated with its ISO subdivision suffix", %{conn: conn} do
      owner = insert(:activated_user)

      insert(:address,
        user: owner,
        line_1: "1 Rue Exemple",
        city: "Montréal",
        state: "Quebec",
        country: "Canada"
      )

      html = conn |> get(~p"/#{owner}/cv/download/html") |> html_response(200)

      assert html =~ "Montréal, QC"
      refute html =~ "1 Rue Exemple"
      refute html =~ "Canada"
    end

    test "an anonymized download drops the username from the filename", %{conn: conn} do
      {conn, user} = login_with_profile(conn)

      conn = get(conn, ~p"/#{user}/cv/download/html?#{[hide: "name"]}")

      assert [disposition] = get_resp_header(conn, "content-disposition")
      refute disposition =~ user.username
      refute conn.resp_body =~ "Erika Beispiel"
    end

    test "LaTeX escapes the specials and carries every section", %{conn: conn} do
      {conn, user} = login_with_profile(conn)

      insert(:phone_number, user: user, value: "+49 (30) 123456")

      body = conn |> get(~p"/#{user}/cv/download/tex") |> response(200)

      assert body =~ "\\documentclass"
      assert body =~ "Erika Beispiel"
      assert body =~ ~S(Universit\"{a}t Bremen)
      assert body =~ "\\& 100\\% maintainable code\\_bases"
      refute body =~ "& 100% maintainable"

      # Clickable contact links and real `\section` headings (hyperref supplies
      # the PDF outline entries).
      assert body =~ ~S(\href{mailto:cv-owner@example.com}{cv-owner@example.com})
      assert body =~ ~S|\href{tel:+4930123456}{+49 (30) 123456}|

      assert body =~
               ~S(\textbf{Senior Developer, ACME GmbH}\nobreak\hfill\mbox{\small 3/2020 \textendash{} Present}\par)

      assert body =~
               ~S(\textbf{BSc, Informatik}\nobreak\hfill\mbox{\small 2014 \textendash{} 2018}\par)

      # Batch-5: the faculty sub-line is bold like the role title; batch-6 made
      # it one of the ragged-right, hyphenation-free exceptions.
      assert body =~
               "\\nopagebreak\n{\\raggedright \\hyphenpenalty=10000 \\exhyphenpenalty=10000 \\textbf{Faculty 0, Universit\\\"{a}t Bremen}\\par}"

      # The description's Markdown list becomes a real itemize; inline
      # markers are stripped, the link's URL survives as text (issue #920).
      assert body =~ "\\begin{itemize}"
      assert body =~ "\\item Led the platform (https://acme.example/docs) team"
      refute body =~ "**Led**"
    end

    test "a saved workplace-below-title setting reflows every format and the query overrides it",
         %{conn: conn} do
      {conn, user} = login_with_profile(conn)

      user =
        user
        |> Changeset.change(%{cv_workplace_below_title?: true})
        |> Repo.update!()

      html = conn |> get(~p"/#{user}/cv/download/html") |> html_response(200)
      assert html =~ ~s(<span class="role"><strong>Senior Developer</strong></span>)
      assert html =~ ~s(<div class="entry-faculty">ACME GmbH</div>)
      refute html =~ "Senior Developer, ACME GmbH"

      tex = conn |> recycle() |> get(~p"/#{user}/cv/download/tex") |> response(200)
      assert tex =~ ~S(\textbf{Senior Developer}\nobreak)
      # Batch-5: the below-title workplace is bold like the role title; batch-6
      # made it ragged-right + hyphenation-free, and the entry's PDF outline
      # bookmark now carries the organization as an explicit comma label.
      assert tex =~
               "\\nopagebreak\n{\\raggedright \\hyphenpenalty=10000 \\exhyphenpenalty=10000 \\textbf{ACME GmbH}\\par}"

      assert tex =~ ~S(\pdfbookmark[2]{Senior Developer, ACME GmbH})
      # The printed role line still shows only the title — the org is never
      # joined into the visible bold role.
      refute tex =~ ~S(\textbf{Senior Developer, ACME GmbH})

      typst = conn |> recycle() |> get(~p"/#{user}/cv/download/typst") |> response(200)
      # Batch-6: the role heading carries the organization as a *hidden* comma
      # label (PDF outline only), so the printed role is still just the title.
      assert typst =~ "#heading(level: 2)[Senior Developer#hide[, ACME GmbH]]"
      assert typst =~ ~s|\n#text(weight: "bold")[ACME GmbH]|
      refute typst =~ "Senior Developer, ACME GmbH"

      for format <- ~w(docx odt) do
        body =
          conn
          |> recycle()
          |> get(~p"/#{user}/cv/download/#{format}")
          |> response(200)

        xml = document_text(format, body)
        assert xml =~ "Senior Developer", format
        assert xml =~ "ACME GmbH", format
        refute xml =~ "Senior Developer, ACME GmbH", format
      end

      theme =
        conn
        |> recycle()
        |> get(~p"/#{user}/cv/download/jsonresume")
        |> html_response(200)

      assert theme =~ ~s(<span class="entry-title">Senior Developer</span>)
      assert theme =~ ~s(<div class="entry-org">ACME GmbH</div>)

      comma =
        conn
        |> recycle()
        |> get(~p"/#{user}/cv/download/html?workplace_below_title=0")
        |> html_response(200)

      assert comma =~ "Senior Developer, ACME GmbH"
      refute comma =~ ~s(<div class="entry-faculty">ACME GmbH</div>)
    end

    test "Word and OpenDocument make the contact details clickable", %{conn: conn} do
      {conn, user} = login_with_profile(conn)
      insert(:phone_number, user: user, value: "+49 (30) 123456")

      docx =
        conn
        |> recycle()
        |> get(~p"/#{user}/cv/download/docx")
        |> response(200)
        |> unzipped()

      assert docx["word/document.xml"] =~ ~s(<w:hyperlink r:id="rId2">)
      assert docx["word/document.xml"] =~ ~s(<w:hyperlink r:id="rId3">)
      assert docx["word/_rels/document.xml.rels"] =~ ~s(Target="mailto:cv-owner@example.com")
      assert docx["word/_rels/document.xml.rels"] =~ ~s(Target="tel:+4930123456")

      odt =
        conn
        |> recycle()
        |> get(~p"/#{user}/cv/download/odt")
        |> response(200)
        |> unzipped()

      assert odt["content.xml"] =~ ~s(<text:a xlink:href="mailto:cv-owner@example.com">)
      assert odt["content.xml"] =~ ~s(<text:a xlink:href="tel:+4930123456">)
    end

    test "the .docx is a valid OOXML package, honoring ?hide", %{conn: conn} do
      {conn, user} = login_with_profile(conn)

      conn = get(conn, ~p"/#{user}/cv/download/docx?#{[hide: "tags"]}")

      assert [content_type] = get_resp_header(conn, "content-type")
      assert content_type =~ "wordprocessingml.document"

      files = unzipped(conn.resp_body)

      assert Map.has_key?(files, "[Content_Types].xml")
      document = Map.fetch!(files, "word/document.xml")
      assert document =~ "Erika Beispiel"
      assert document =~ "Senior Developer"
      assert document =~ "Faculty 0"
      assert document =~ "Shipping &lt;fast&gt; &amp; 100% maintainable"
      refute document =~ "<fast>"
      # The description's Markdown list becomes bulleted paragraphs with the
      # markers stripped and the link URL kept (issue #920).
      assert document =~ "• Led the platform (https://acme.example/docs) team"
      assert document =~ "• Cut deploy times"
      refute document =~ "**Led**"
      # tags were hidden.
      refute document =~ "alpha-tag"
    end

    test "the .odt is a valid ODF package", %{conn: conn} do
      {conn, user} = login_with_profile(conn)

      conn = get(conn, ~p"/#{user}/cv/download/odt")

      assert [content_type] = get_resp_header(conn, "content-type")
      assert content_type =~ "opendocument.text"
      # The ODF magic: an uncompressed "mimetype" first in the archive.
      assert binary_part(conn.resp_body, 30, 8) == "mimetype"

      files = unzipped(conn.resp_body)
      assert files["mimetype"] == "application/vnd.oasis.opendocument.text"
      content = Map.fetch!(files, "content.xml")
      assert content =~ "SV Musterstadt"
      assert content =~ "Faculty 0"
      # The description's Markdown renders as stripped bulleted paragraphs
      # here too (issue #920).
      assert content =~ "• Cut deploy times"
      refute content =~ "**Led**"
    end

    test "the JSON Resume maps the categories onto the schema", %{conn: conn} do
      {conn, user} = login_with_profile(conn)

      resume = conn |> get(~p"/#{user}/cv/download/json") |> json_response(200)

      assert resume["basics"]["name"] == "Erika Beispiel"
      assert resume["basics"]["email"] == "cv-owner@example.com"

      positions = Enum.map(resume["work"], & &1["position"])
      assert "Senior Developer" in positions
      assert "Werkstudent" in positions

      assert [%{"organization" => "SV Musterstadt"}] = resume["volunteer"]
      assert [%{"institution" => "Faculty 0, Universität Bremen"}] = resume["education"]
      [first_tag | _] = Vutuv.Tags.parse_tag_names(@registration_tags)
      assert Enum.any?(resume["skills"], &(&1["name"] == first_tag))

      # The address becomes basics.location, the links become basics.profiles.
      assert resume["basics"]["location"]["address"] =~ "Musterstadt"

      assert Enum.any?(
               resume["basics"]["profiles"],
               &(&1["network"] == "Blog" and &1["url"] == "https://blog.example.org/")
             )

      # Social media accounts join basics.profiles too, with the handle as the
      # username and the derived profile URL.
      assert Enum.any?(
               resume["basics"]["profiles"],
               &(&1["network"] == "GitHub" and &1["username"] == "octocat" and
                   &1["url"] =~ "github.com/octocat")
             )

      # Spoken languages and certificates map onto their own schema sections.
      assert Enum.any?(resume["languages"], &(&1["language"] == "English"))
      assert Enum.any?(resume["certificates"], &(&1["name"] =~ "AWS Certified"))

      # A JSON Resume summary is CommonMark by spec, so the raw Markdown
      # source rides along untouched (issue #920).
      senior = Enum.find(resume["work"], &(&1["position"] == "Senior Developer"))
      assert senior["summary"] =~ "- **Led** the [platform](https://acme.example/docs) team"

      # The cited credential (issue #858): JSON Resume has no job-to-credential
      # field, so the "With qualification" line rides in the work summary.
      assert senior["summary"] =~ "With qualification: AWS Certified Solutions Architect"
    end

    test "an unknown format is a 404", %{conn: conn} do
      {conn, user} = login_with_profile(conn)
      # "pdf" used to be the example of an unknown format; phase 5b made it a
      # real (capability-gated) one, so the unknown-format probe moves to a
      # name that is still not in the inventory.
      assert conn |> get(~p"/#{user}/cv/download/xyz") |> response(404)
    end
  end

  # The headline is Markdown, rendered as such on the profile. Every CV format
  # printed its source instead, brackets and all.
  describe "a Markdown headline" do
    setup %{conn: conn} do
      {conn, user} = login_with_profile(conn)

      user
      |> Changeset.change(headline: "Koordinator der [CoWorkLand eG](https://coworkland.de/)")
      |> Repo.update!()

      %{conn: conn, user: user}
    end

    test "is a link in the HTML download", %{conn: conn, user: user} do
      body = conn |> get(~p"/#{user}/cv/download/html") |> html_response(200)

      assert body =~ ~s(href="https://coworkland.de/")
      refute body =~ "[CoWorkLand eG]"
    end

    test "keeps its link text and URL on paper and in the JSON Resume", %{conn: conn, user: user} do
      plain = "Koordinator der CoWorkLand eG (https://coworkland.de/)"

      for format <- ~w(tex docx odt) do
        text = conn |> recycle() |> get(~p"/#{user}/cv/download/#{format}") |> response(200)
        assert document_text(format, text) =~ plain, format
      end

      resume = conn |> recycle() |> get(~p"/#{user}/cv/download/json") |> json_response(200)
      assert resume["basics"]["label"] == plain
    end
  end

  defp document_text("tex", body), do: body
  defp document_text("docx", body), do: body |> unzipped() |> Map.fetch!("word/document.xml")
  defp document_text("odt", body), do: body |> unzipped() |> Map.fetch!("content.xml")

  # An office package's files by name.
  defp unzipped(body) do
    {:ok, files} = :zip.unzip(body, [:memory])
    Map.new(files, fn {name, data} -> {List.to_string(name), data} end)
  end

  describe "access & privacy" do
    test "a guest downloads the CV with contacts governed by the anonymous CV mode", %{
      conn: conn
    } do
      owner = seed_profile(insert(:activated_user))

      # The profile `public?` flag does not gate the CV: the per-audience
      # `cv_anonymous_display` setting does (normal shows, hidden drops).
      insert(:email, user: owner, value: "visible@example.com", public?: false)

      insert(:email,
        user: owner,
        value: "secret@example.com",
        public?: true,
        cv_anonymous_display: "hidden"
      )

      insert(:phone_number, user: owner, value: "+49 (30) 111111", cv_anonymous_display: "normal")

      insert(:phone_number,
        user: owner,
        value: "+49 (30) 222222",
        cv_anonymous_display: "hidden"
      )

      body = conn |> get(~p"/#{owner}/cv/download/html") |> html_response(200)
      assert body =~ "Senior Developer"
      assert body =~ "visible@example.com"
      assert body =~ "+49 (30) 111111"
      refute body =~ "secret@example.com"
      refute body =~ "+49 (30) 222222"

      docx = conn |> recycle() |> get(~p"/#{owner}/cv/download/docx")
      assert docx.status == 200
      refute docx.resp_body =~ "secret@example.com"
      refute docx.resp_body =~ "+49 (30) 222222"
    end

    test "the owner's own CV carries their private email", %{conn: conn} do
      {conn, user} = login_with_profile(conn)
      refute Enum.any?(Repo.preload(user, :emails).emails, & &1.public?)

      body = conn |> get(~p"/#{user}/cv/download/html") |> html_response(200)
      assert body =~ "cv-owner@example.com"
    end

    test "a machine-opted-out member's JSON downloads for any viewer", %{conn: conn} do
      # The JSON Resume is a member-initiated export of the same public CV as
      # every other download format, so the agent-doc opt-out no longer gates
      # it: a guest gets the same 200 as the human-use formats.
      owner =
        :activated_user
        |> insert(noindex?: true, noai?: true)
        |> seed_profile()

      resume = conn |> get(~p"/#{owner}/cv/download/json") |> json_response(200)
      assert resume["basics"]["name"]

      assert conn |> recycle() |> get(~p"/#{owner}/cv/download/docx") |> response(200)
      assert conn |> recycle() |> get(~p"/#{owner}/cv/download/html") |> response(200)
    end

    # The profile is the page a name search should find; the CV builder and
    # the downloads show the same data as a tool, so they must
    # never compete with the profile in the index. They stay crawlable (no
    # robots.txt block, see VutuvWeb.RobotsTxt) precisely so this header is
    # seen and Google can drop already-known CV URLs.
    test "every CV surface is noindex for a permissive member", %{conn: conn} do
      owner = seed_profile(insert(:activated_user))

      for path <- [
            ~p"/#{owner}/cv",
            ~p"/#{owner}/cv/download/html",
            ~p"/#{owner}/cv/download/html"
          ] do
        result = get(conn, path)

        assert result.status == 200

        assert get_resp_header(result, "x-robots-tag") == ["noindex"],
               "expected X-Robots-Tag: noindex on #{path}"
      end
    end

    test "a member's AI opt-out still rides on the CV's noindex", %{conn: conn} do
      owner = :activated_user |> insert(noai?: true) |> seed_profile()

      result = get(conn, ~p"/#{owner}/cv")

      assert get_resp_header(result, "x-robots-tag") == ["noindex, noai, noimageai"]
    end
  end
end
