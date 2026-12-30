defmodule VutuvWeb.CV.HtmlTest do
  @moduledoc """
  The self-contained print/download CV document. An entry description is
  Markdown rendered through the profile's sanitizing pipeline; its relative
  `/handle` links are absolutized so a downloaded standalone file still
  resolves them against this installation's URL.
  """
  use ExUnit.Case, async: true

  alias VutuvWeb.CV.Html
  alias VutuvWeb.Endpoint

  # A minimal CV data map with a single work-experience entry carrying `body`
  # as its Markdown description; everything else is empty.
  defp cv(body) do
    %{
      name: "Erika Mustermann",
      headline: nil,
      photo: nil,
      email: nil,
      phone: nil,
      profile_url: nil,
      address_lines: [],
      birthdate: nil,
      sections: [
        %{
          heading: "Experience",
          entries: [
            %{
              id: "entry-1",
              period: nil,
              title: "Developer",
              organization: nil,
              role: "Developer",
              description: body
            }
          ]
        }
      ],
      skills: [],
      qualifications: [],
      languages: [],
      publications: [],
      links: [],
      social_media: []
    }
  end

  test "an exaggeration mark is stripped from the download (phase 4g)" do
    html = Html.render(cv("Ein Satz mit !!übertriebenen Angaben!! und <lie>noch einem</lie>."))

    # The text stays, the mark does not: a Lebenslauf carries no editing marks.
    assert html =~ "übertriebenen Angaben"
    assert html =~ "noch einem"
    refute html =~ "markdown__lie"
    refute html =~ "!!"
    refute html =~ "<lie>"
  end

  test "a root-relative /handle link in a description is absolutized" do
    html = Html.render(cv("See [my profile](/erika)"))

    assert html =~ ~s(href="#{Endpoint.url()}/erika")
    refute html =~ ~s(href="/erika")
  end

  test "the combined faculty/institution line is bold like the role" do
    cv =
      update_in(cv("Text"), [:sections, Access.at(0), :entries, Access.at(0)], & &1)
      |> put_in([:sections, Access.at(0), :entries, Access.at(0), :faculty], "Faculty, School")

    for style <- [:classic, :wikipedia] do
      html = Html.render(cv, style: style)
      assert html =~ ~s(<div class="entry-faculty">Faculty, School</div>)
      assert html =~ "font-style: normal"
      # Batch-5: bold like the entry title, in both styles.
      assert html =~ ".entry-faculty"
      assert html =~ ~r/\.entry-faculty \{[^}]*font-weight: 700/
    end
  end

  test "puts the organization below the title when workplace-below-title is set" do
    entry = %{
      id: "entry-1",
      period: nil,
      title: "Developer",
      organization: "Acme",
      role: "Developer",
      workplace_below_title?: true,
      description: "Text"
    }

    cv = Map.put(cv("Text"), :sections, [%{heading: "Experience", entries: [entry]}])
    html = Html.render(cv)

    assert html =~ ~s(<span class="role"><strong>Developer</strong></span>)
    assert html =~ ~s(<div class="entry-faculty">Acme</div>)
    refute html =~ "Developer, Acme"
  end

  test "concise listing modes keep the plain item description" do
    entry = %{
      id: "entry-1",
      period: nil,
      title: "Developer",
      organization: "Acme",
      role: "Developer, Acme",
      description: "Led **team** ships"
    }

    for {mode, label} <- [
          {"comma", "Developer, Acme, Led team ships"},
          {"inline", "Developer, Acme (Led team ships)"},
          {"bullets", "Developer, Acme (Led team ships)"}
        ] do
      section = %{heading: "Experience", listing_mode: mode, entries: [entry]}
      html = Html.render(Map.put(cv(""), :sections, [section]))
      assert html =~ label, mode
    end
  end

  test "a protocol-relative //host link is left alone, not prefixed with base" do
    html = Html.render(cv("See [this](//evil.com)"))

    # The negative lookahead must skip `//`: prefixing it would corrupt the
    # link into `#{Endpoint.url()}//evil.com`.
    assert html =~ ~s(href="//evil.com")
    refute html =~ ~s(href="#{Endpoint.url()}//evil.com")
  end

  test "the classic style is the default and keeps its own stylesheet" do
    html = Html.render(cv("Text"))

    assert html =~ ~s(<body class="cv-style-classic">)
    refute html =~ "cv-style-wikipedia"
    refute html =~ "wiki-sidebar"
    refute html =~ "#36c"
  end

  test "the Wikipedia style is the full article page (phase 4b)" do
    html = Html.render(cv("Text"), style: :wikipedia)

    assert html =~ ~s(<body class="cv-style-wikipedia">)

    # Header chrome: the brand logo, wordmark and the search bar.
    assert html =~ ~s(class="wiki-logo")
    assert html =~ ~s(<svg )
    assert html =~ ">vutuv</span>"
    assert html =~ ~s(class="wiki-search")
    assert html =~ ~s(name="q")
    assert html =~ ~s(method="get")

    # The left sidebar: navigation plus Contents anchors that match the
    # section heading ids in the article body.
    assert html =~ ~s(class="wiki-sidebar")
    assert html =~ ~s(<h2 id="experience">)
    assert html =~ ~s(href="#experience")

    # The right infobox column (the clone's 271px measurement).
    assert html =~ ~s(class="wiki-infobox")
    assert html =~ "flex: 0 0 271px"

    # The footer.
    assert html =~ ~s(class="wiki-footer")

    # The design credit names Wikipedia's actual licence without implying that
    # any Vector CSS was copied into this document.
    assert html =~ "GPL-2.0-or-later"
    assert html =~ "contains no copied Vector CSS"

    # Official Vector 2022 typography and palette: sans body, serif headings,
    # progressive links, and the A4 print rules.
    assert html =~ "font-family: sans-serif"
    assert html =~ "Linux Libertine"
    assert html =~ "#36c"
    assert html =~ "#202122"
    assert html =~ "max-width: 59.25rem"
    assert html =~ "height: 2px"
    assert html =~ "padding: 0.75em 0 82px"
    assert html =~ "@media print"
  end

  test "the Wikipedia infobox carries the personal details and links" do
    cv =
      cv("Text")
      |> Map.merge(%{
        email: "erika@example.com",
        phone: "+49 123 456789",
        profile_url: "https://example.org/erika",
        address_lines: ["Main Street 1", "Koblenz"],
        links: [%{id: "l1", label: "Blog", url: "https://blog.example.org"}],
        social_media: [%{id: "s1", provider: "GitHub", handle: "octocat", url: nil}]
      })

    html = Html.render(cv, style: :wikipedia)

    assert html =~ ~s(<div class="wiki-infobox-title">Erika Mustermann</div>)
    assert html =~ ~s(href="mailto:erika@example.com")
    assert html =~ ~s(href="tel:+49123456789")
    assert html =~ "+49 123 456789"
    assert html =~ "Main Street 1, Koblenz"
    assert html =~ ~s(href="https://example.org/erika")
    assert html =~ ~s(<span class="wiki-infobox-label">Blog</span>)
    assert html =~ ~s(<span class="wiki-infobox-label">GitHub</span>)
    assert html =~ "octocat"
  end

  test "the Wikipedia style drops the infobox when there is nothing to show" do
    cv = cv("Text") |> Map.merge(%{name: nil})

    html = Html.render(cv, style: :wikipedia)

    # No name, photo, contact or links in the fixture: no infobox at all
    # (the class name still occurs in the stylesheet rules, so check the
    # markup, not the string).
    refute html =~ ~s(<aside class="wiki-infobox">)
    # The title falls back to the plain document title.
    assert html =~ ~s(<h1 class="wiki-first-heading">CV</h1>)
  end

  test "the Wikipedia style brands itself with the CV owner's site theme" do
    html =
      Html.render(Map.put(cv("Text"), :site_theme, "larpedin"), style: :wikipedia)

    assert html =~ ~s(aria-label="LarpedIn")
    # The themed lockup carries its own wordmark inside the logo SVG, so the
    # text wordmark stays in the document for assistive tech only (the
    # standalone vutuv mark is icon-only and keeps its visible wordmark).
    assert html =~ ~s(<span class="wiki-wordmark sr-only">LarpedIn</span>)
    assert html =~ "The LinkedIn for Larpers"
    assert html =~ ~s(href="https://larp.edin.eepy.page")
    assert html =~ "This page was exported from LarpedIn"
    refute html =~ ">vutuv</span>"
  end

  test "a style passed as a string or unknown value normalises safely" do
    assert Html.render(cv("Text"), style: "wikipedia") =~ ~s(<body class="cv-style-wikipedia">)
    assert Html.render(cv("Text"), style: "classic") =~ ~s(<body class="cv-style-classic">)
    assert Html.render(cv("Text"), style: "bogus") =~ ~s(<body class="cv-style-classic">)
  end

  test "contact anti-scrape modes obfuscate the address in the HTML source" do
    base = cv("Text")

    # Default (no mode): the address renders in the clear.
    normal = Html.render(Map.put(base, :email, "erika@example.com"))
    assert normal =~ "erika@example.com"
    refute normal =~ "cv-js-contact"

    # Encoded: no plaintext anywhere in the source, entity-obfuscated instead.
    encoded =
      Html.render(Map.merge(base, %{email: "erika@example.com", email_mode: "encoded"}))

    refute encoded =~ "erika@example.com"
    assert encoded =~ "&#101;"
    refute encoded =~ "cv-js-contact"

    # JavaScript: stored as character codes and reassembled by the boot script.
    js =
      Html.render(Map.merge(base, %{email: "erika@example.com", email_mode: "javascript"}))

    refute js =~ "erika@example.com"
    assert js =~ ~s(class="cv-js-contact")
    assert js =~ "data-codes="
    assert js =~ "<script>"
  end

  test "the Wikipedia infobox links and obfuscates the email the same way" do
    base = cv("Text")

    # Normal: a mailto link carrying the clear address.
    normal = Html.render(Map.put(base, :email, "erika@example.com"), style: :wikipedia)
    assert normal =~ ~s(href="mailto:erika@example.com")

    # Encoded: the mailto href is entity-obfuscated too, so no plaintext src.
    encoded =
      Html.render(
        Map.merge(base, %{email: "erika@example.com", email_mode: "encoded"}),
        style: :wikipedia
      )

    refute encoded =~ "erika@example.com"
    assert encoded =~ ~s(href="mailto:&#101;)
  end

  test "the CV renders every visible contact address, each under its own mode" do
    base =
      Map.merge(cv("Text"), %{
        emails: [
          %{id: "1", value: "erika@example.com", mode: "normal"},
          %{id: "2", value: "work@example.com", mode: "encoded"}
        ],
        phones: [%{id: "3", value: "+49 (30) 123456", mode: "normal"}]
      })

    html = Html.render(base)

    # The normal address and phone render in the clear, as clickable links…
    assert html =~ ~s(href="mailto:erika@example.com")
    assert html =~ ~s(href="tel:+4930123456")
    assert html =~ "+49 (30) 123456"

    # …the encoded one is obfuscated, so its plaintext never appears.
    refute html =~ "work@example.com"
    assert html =~ "&#119;"

    # The Wikipedia infobox joins every address of a kind into its cell and
    # links both the email and the phone.
    wiki = Html.render(base, style: :wikipedia)
    assert wiki =~ "erika@example.com"
    assert wiki =~ ~s(href="tel:+4930123456")
    assert wiki =~ "+49 (30) 123456"
    refute wiki =~ "work@example.com"
  end

  test "a member's custom network name labels the account without replacing the handle" do
    base =
      Map.merge(cv("Text"), %{
        social_media: [
          %{
            id: "s1",
            provider: "Mastodon",
            network: "Vutuv",
            handle: "@user@example.social",
            url: "https://example.social/@user"
          }
        ]
      })

    classic = Html.render(base)
    assert classic =~ "Vutuv"
    assert classic =~ "https://example.social/@user"
    refute classic =~ "Mastodon"

    wiki = Html.render(base, style: :wikipedia)
    assert wiki =~ "Vutuv"
    assert wiki =~ "@user@example.social"
    refute wiki =~ "Mastodon"
  end

  test "a secondary contact in javascript mode still gets the boot script" do
    base =
      Map.merge(cv("Text"), %{
        emails: [
          %{id: "1", value: "erika@example.com", mode: "normal"},
          %{id: "2", value: "work@example.com", mode: "javascript"}
        ],
        phones: []
      })

    for style <- [:classic, :wikipedia] do
      html = Html.render(base, style: style)
      refute html =~ "work@example.com"
      assert html =~ ~s(class="cv-js-contact")
      assert html =~ "<script>"
    end
  end
end
