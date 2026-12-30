defmodule VutuvWeb.CV.Html do
  @moduledoc """
  The CV as one self-contained HTML document: inline styles, no external
  assets, and an `@media print` A4 setup for browsers' own printing when a
  reader wants it. The real server-side PDF is compiled by the Tectonic or
  Typst engine. Served as a page download and the basis for the CV's
  classic/Wikipedia document styles.

  Two document shapes share this module, selected with `:style`:

    * `:classic` — the light print sheet the format started as.
    * `:wikipedia` — a full article-page reproduction (phase 4b): brand
      header with the installation logo and a search bar, a left navigation /
      contents sidebar, the CV as article body with a right infobox, and a
      footer. The design values come from the official Vector 2022 / Codex
      styles and the ISC-licensed `eadanie1/Wikipedia-website-clone`
      measurements; see `css_wikipedia/0` for the credit comment.

  Deliberately a light **document**, not an app page: no shell, no dark
  mode (paper is white), every user value escaped through `esc/1`. The one
  exception is the entry description, which is Markdown (issue #905) and
  renders through the same sanitizing `VutuvWeb.Markdown` pipeline the
  profile uses (issue #920) — its relative `@handle`/`#hashtag` links are
  made absolute so they still work in a downloaded standalone file.
  """

  use Gettext, backend: VutuvWeb.Gettext

  alias Vutuv.Phone
  alias Vutuv.SiteThemes
  alias VutuvWeb.CV.LieExport
  alias VutuvWeb.CV.MarkdownBlocks
  alias VutuvWeb.Markdown

  @styles [:classic, :wikipedia]

  # The site theme this CV belongs to (todo #13). The CV builder puts the
  # profile owner's theme id in the map; hand-built maps and older callers fall
  # back to the vutuv default.
  defp site_theme(cv), do: cv |> Map.get(:site_theme) |> SiteThemes.fetch()

  # The origin this themed CV advertises: its pinned theme domain when the
  # theme has one, else the installation's current public origin.
  defp theme_root(cv) do
    case cv |> site_theme() |> SiteThemes.origin() do
      nil -> VutuvWeb.PublicHost.url()
      origin -> origin
    end
  end

  # The Wikipedia-style header's brand block, inlined so the document stays
  # self-contained. The vutuv mark mirrors `priv/static/images/brand/
  # vutuv-icon.svg`; LarpedIn imitates the LinkedIn logo as SVG (private-
  # instance imitation; the LinkedIn mark is trademarked).
  defp brand_logo(cv), do: cv |> site_theme() |> SiteThemes.logo_svg()

  # The themed lockups carry the wordmark themselves; the standalone vutuv mark
  # is only the icon, so it keeps its visible wordmark beside it. The themed
  # name stays in the document for assistive tech.
  defp wiki_wordmark_class(%{id: "vutuv"}), do: "wiki-wordmark"
  defp wiki_wordmark_class(_theme), do: "wiki-wordmark sr-only"

  defp website_tagline(cv) do
    theme = site_theme(cv)
    gettext("From %{name}, %{tagline}", name: SiteThemes.name(theme), tagline: theme.tagline)
  end

  @doc """
  Options:

    * `:style` — `:classic` (default) or `:wikipedia` (phase 4b), also
      accepted as `"classic"`/`"wikipedia"`; anything else falls back to
      classic. Only the stylesheet and `<body>` class differ.

  """
  def render(cv, opts \\ []) do
    cv = LieExport.prepare(cv)

    case normalize_style(Keyword.get(opts, :style, :classic)) do
      :wikipedia -> render_wikipedia(cv, opts)
      :classic -> render_classic(cv, opts)
    end
  end

  # The classic document: the light print sheet the format started as.
  defp render_classic(cv, _opts) do
    """
    <!DOCTYPE html>
    <html lang="#{Gettext.get_locale(VutuvWeb.Gettext)}">
    <head>
    <meta charset="utf-8"/>
    <meta name="viewport" content="width=device-width, initial-scale=1"/>
    <meta name="robots" content="noindex"/>
    <title>#{esc(title(cv))}</title>
    <style>#{css_classic()}</style>
    </head>
    <body class="cv-style-classic">
    <div class="sheet">
    #{header(cv)}
    #{Enum.map_join(cv.sections, &section/1)}
    #{skills(cv.skills)}
    #{qualifications(cv.qualifications)}
    #{languages(cv.languages)}
    #{publications(cv.publications)}
    #{links(cv.links)}
    #{social_media(cv.social_media)}
    </div>
    #{js_boot(cv)}
    </body>
    </html>
    """
  end

  # The Wikipedia style: a full article-page reproduction — brand header with
  # search, navigation/contents sidebar, the CV as article body with a right
  # infobox, and a footer. Same data, same escaping, same A4 print path as the
  # classic sheet; only the document shape and the stylesheet differ.
  defp render_wikipedia(cv, _opts) do
    """
    <!DOCTYPE html>
    <html lang="#{Gettext.get_locale(VutuvWeb.Gettext)}">
    <head>
    <meta charset="utf-8"/>
    <meta name="viewport" content="width=device-width, initial-scale=1"/>
    <meta name="robots" content="noindex"/>
    <title>#{esc(title(cv))}</title>
    <style>#{css_wikipedia()}</style>
    </head>
    <body class="cv-style-wikipedia">
    <input type="checkbox" id="wiki-sidebar-toggle" class="wiki-sidebar-toggle" aria-hidden="true"/>
    <div class="wiki-page">
    #{wiki_header(cv)}
    <div class="wiki-columns">
    #{wiki_sidebar(cv)}
    <main class="wiki-main">
    #{wiki_titlebar(cv)}
    <div class="wiki-sub">#{esc(website_tagline(cv))}</div>
    <div class="wiki-content">
    #{wiki_article(cv)}
    #{wiki_infobox(cv)}
    </div>
    #{wiki_footer(cv)}
    </main>
    </div>
    </div>
    #{js_boot(cv)}
    </body>
    </html>
    """
  end

  defp normalize_style(style) when style in @styles, do: style
  defp normalize_style("wikipedia"), do: :wikipedia
  defp normalize_style("classic"), do: :classic
  defp normalize_style(_style), do: :classic

  # The document title carries the name unless it has been hidden
  # (anonymized), then just "CV".
  defp title(%{name: nil}), do: gettext("CV")
  defp title(%{name: name}), do: "#{gettext("CV")}: #{name}"

  defp header(cv) do
    photo = if cv.photo, do: ~s(<img class="photo" src="#{esc(cv.photo)}" alt=""/>), else: ""
    name = if cv.name, do: ~s(<h1>#{esc(cv.name)}</h1>), else: ""

    headline =
      if cv.headline, do: ~s(<div class="headline">#{markdown_html(cv.headline)}</div>), else: ""

    # The profile link is a real clickable link (opens the vutuv profile); every
    # address/number renders through the anti-scrape display mode (plain by
    # default, entity- or JS-obfuscated when the member chose that), with the
    # `mailto:`/`tel:` scheme so a visible contact is clickable.
    {emails, phones} = contact_entries(cv)

    contact =
      contact_paragraph(
        Enum.map(emails, &contact_html(&1.value, &1.mode, "mailto:")) ++
          Enum.map(phones, &contact_html(&1.value, &1.mode, "tel:")) ++
          [cv.profile_url && ~s(<a href="#{esc(cv.profile_url)}">#{esc(cv.profile_url)}</a>)]
      )

    address = contact_paragraph(Enum.map(address_entries(cv), &esc(Enum.join(&1, ", "))))

    details =
      contact_paragraph([detail(gettext("Date of birth"), cv.birthdate)])

    """
    <header class="head">
    <div>
    #{name}
    #{headline}
    #{contact}
    #{address}
    #{details}
    </div>
    #{photo}
    </header>
    """
  end

  # A `.contact` paragraph joining the present items (already-escaped HTML
  # fragments, or nil/false to drop) with `sep`, or "" when none are present.
  defp contact_paragraph(items, sep \\ " &middot; ") do
    case Enum.filter(items, & &1) do
      [] -> ""
      present -> ~s(<p class="contact">#{Enum.join(present, sep)}</p>)
    end
  end

  defp detail(_label, nil), do: nil
  defp detail(label, value), do: esc("#{label}: #{value}")

  defp section(%{heading: heading} = section) do
    """
    <section>
    <h2 id="#{section_slug(heading)}">#{esc(heading)}</h2>
    #{section_body(section)}
    </section>
    """
  end

  defp section_body(%{entries: []}), do: ""

  defp section_body(%{listing_mode: mode, entries: entries}) when mode in ["bullets"] do
    items =
      Enum.map_join(entries, "", fn entry ->
        ~s(<li>#{esc(listing_label(entry, "bullets"))}</li>)
      end)

    ~s(<ul class="items">#{items}</ul>)
  end

  defp section_body(%{listing_mode: mode, entries: entries})
       when mode in ["inline", "comma"] do
    separator = if mode == "comma", do: ", ", else: " &middot; "
    labels = Enum.map(entries, &esc(listing_label(&1, mode)))
    ~s(<p class="items">#{Enum.join(labels, separator)}</p>)
  end

  defp section_body(%{entries: entries}) do
    Enum.map_join(entries, &entry/1)
  end

  # The concise label: the visible title, organization and time span, plus
  # the description so a non-detailed section still carries the substance —
  # comma mode follows it with a comma, inline/bullets set it off in
  # parentheses.
  defp listing_label(entry, mode) do
    base =
      [Map.get(entry, :title), Map.get(entry, :organization), Map.get(entry, :period)]
      |> Enum.filter(& &1)
      |> Enum.join(", ")

    case plain_description(entry) do
      nil ->
        base

      "" ->
        base

      description ->
        cond do
          base == "" -> description
          mode == "comma" -> base <> ", " <> description
          true -> base <> " (#{description})"
        end
    end
  end

  defp plain_description(entry) do
    case Map.get(entry, :description) do
      nil -> nil
      description -> MarkdownBlocks.plain(description)
    end
  end

  defp entry(entry) do
    head = entry_head(entry)

    # The below-the-title line: the member's workplace choice (organization on
    # its own line under the title) or, for education, the faculty/school —
    # both bold like the role.
    sub =
      case sub_line(entry) do
        nil -> ""
        value -> ~s(<div class="entry-faculty">#{esc(value)}</div>)
      end

    description =
      if entry.description,
        do: ~s(<div class="desc">#{markdown_html(entry.description)}</div>),
        else: ""

    """
    <article class="entry">
    #{head}#{sub}
    #{description}
    </article>
    """
  end

  defp entry_head(entry) do
    role =
      case Map.get(entry, :role) do
        role when is_binary(role) and role != "" ->
          ~s(<span class="role"><strong>#{esc(role)}</strong></span>)

        _ ->
          ""
      end

    period = if entry.period, do: ~s(<span class="period">#{esc(entry.period)}</span>), else: ""

    if role == "" and period == "",
      do: "",
      else: ~s(<div class="entry-head">#{role}#{period}</div>\n)
  end

  # The bold sub-line below the role: the below-title workplace when that layout
  # is chosen, else the education faculty/school.
  defp sub_line(entry) do
    value =
      if Map.get(entry, :workplace_below_title?),
        do: Map.get(entry, :organization),
        else: Map.get(entry, :faculty)

    if is_binary(value) and value != "", do: value, else: nil
  end

  # A description's or the headline's Markdown through the profile's
  # sanitizing pipeline (escaped raw HTML, stripped images, safe links). Its
  # @handle/#hashtag links come out relative; a downloaded file has no host to
  # resolve them against, so they are absolutized against this installation's URL.
  #
  # `lie: :strip` (phase 4g): a download carries the member's facts, not their
  # editing marks, so an exaggeration span renders as its plain text here even
  # though the profile page marks it.
  defp markdown_html(markdown) do
    markdown
    |> Markdown.render(lie: :strip)
    |> Phoenix.HTML.safe_to_string()
    # Only root-relative `/path` hrefs are absolutized; the shared helper's
    # negative lookahead leaves a protocol-relative `//host` link alone.
    |> Markdown.absolutize_html(VutuvWeb.PublicHost.url(), ["href"])
  end

  defp skills([]), do: ""

  defp skills(skills) do
    """
    <section>
    <h2 id="#{section_slug(gettext("Tags"))}">#{esc(gettext("Tags"))}</h2>
    <p class="items">#{Enum.map_join(skills, " &middot; ", fn skill -> esc(skill.name) end)}</p>
    </section>
    """
  end

  defp qualifications([]), do: ""

  defp qualifications(qualifications) do
    items = Enum.map_join(qualifications, " &middot; ", &esc(&1.label))

    """
    <section>
    <h2 id="#{section_slug(gettext("Certificates & Licenses"))}">#{esc(gettext("Certificates & Licenses"))}</h2>
    <p class="items">#{items}</p>
    </section>
    """
  end

  defp languages([]), do: ""

  defp languages(languages) do
    items =
      Enum.map_join(languages, " &middot; ", fn language ->
        esc("#{language.name} (#{language.fluency})")
      end)

    """
    <section>
    <h2 id="#{section_slug(gettext("Languages"))}">#{esc(gettext("Languages"))}</h2>
    <p class="items">#{items}</p>
    </section>
    """
  end

  # Publications, one per line: a paper's full citation is too long for the
  # middot-joined inline list the credentials and languages use.
  defp publications([]), do: ""

  defp publications(publications) do
    items =
      Enum.map_join(publications, fn publication -> "<li>#{esc(publication.label)}</li>" end)

    """
    <section>
    <h2 id="#{section_slug(gettext("Publications"))}">#{esc(gettext("Publications"))}</h2>
    <ul>#{items}</ul>
    </section>
    """
  end

  defp links([]), do: ""

  defp links(links) do
    items =
      Enum.map_join(links, fn link ->
        label = if link.label, do: "#{esc(link.label)}: ", else: ""
        ~s(<li>#{label}<a href="#{esc(link.url)}">#{esc(link.url)}</a></li>)
      end)

    """
    <section>
    <h2 id="#{section_slug(gettext("Links"))}">#{esc(gettext("Links"))}</h2>
    <ul class="links">#{items}</ul>
    </section>
    """
  end

  defp social_media([]), do: ""

  defp social_media(accounts) do
    items =
      Enum.map_join(accounts, fn account ->
        target =
          if account.url,
            do: ~s(<a href="#{esc(account.url)}">#{esc(account.url)}</a>),
            else: esc(account.handle)

        ~s(<li>#{esc(account[:network] || account.provider)}: #{target}</li>)
      end)

    """
    <section>
    <h2 id="#{section_slug(gettext("Profiles"))}">#{esc(gettext("Profiles"))}</h2>
    <ul class="links">#{items}</ul>
    </section>
    """
  end

  ## Wikipedia-style page pieces

  # The base URL of this CV on the installation (used by the sidebar's
  # print/export and tools links). Falls back to the installation root when
  # the CV map carries no username (hand-built maps and older callers).
  defp wiki_cv_base(cv, root) do
    case cv[:username] do
      username when is_binary(username) and username != "" ->
        root <> "/" <> username <> "/cv"

      _ ->
        root
    end
  end

  defp wiki_download_base(cv, root) do
    case cv[:username] do
      username when is_binary(username) and username != "" ->
        root <> "/" <> username <> "/cv/download"

      _ ->
        nil
    end
  end

  # The Vector 2022 header: hamburger main-menu button, the installation's
  # mark + wordmark + tagline (the swap point todo #13 theme branding uses),
  # the search bar with its magnifying-glass icon, and the right-side personal
  # links / appearance control. Every link is absolute against this
  # installation, so the downloaded file navigates.
  defp wiki_header(cv) do
    theme = site_theme(cv)
    root = theme_root(cv)
    profile = cv.profile_url || root
    cv_base = wiki_cv_base(cv, root)
    search_label = gettext("Search %{name}", name: SiteThemes.name(theme))

    """
    <header class="wiki-header">
    <label for="wiki-sidebar-toggle" class="wiki-menu-button" title="#{esc(gettext("Main menu"))}" aria-label="#{esc(gettext("Main menu"))}">
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 20 20" aria-hidden="true"><path d="M2.5 5h15M2.5 10h15M2.5 15h15" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round"/></svg>
    </label>
    <a class="wiki-logo" href="#{esc(root)}">
    #{brand_logo(cv)}
    <span class="wiki-logo-text">
    <span class="#{wiki_wordmark_class(theme)}">#{esc(SiteThemes.name(theme))}</span>
    <span class="wiki-tagline">#{esc(theme.tagline)}</span>
    </span>
    </a>
    <form class="wiki-search" action="#{esc(root <> "/search")}" method="get" role="search">
    <input type="search" name="q" placeholder="#{esc(search_label)}" aria-label="#{esc(search_label)}"/>
    <button type="submit" aria-label="#{esc(gettext("Search"))}">
    <svg class="wiki-search-icon" xmlns="http://www.w3.org/2000/svg" viewBox="0 0 20 20" aria-hidden="true"><circle cx="8.5" cy="8.5" r="5.25" fill="none" stroke="currentColor" stroke-width="1.6"/><path d="M12.5 12.5 17 17" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/></svg>
    <span>#{esc(gettext("Search"))}</span>
    </button>
    </form>
    <div class="wiki-personal">
    <a class="wiki-personal-link" href="#{esc(profile)}">#{esc(gettext("Profile"))}</a>
    <a class="wiki-personal-link" href="#{esc(cv_base)}">#{esc(gettext("CV builder"))}</a>
    <a class="wiki-personal-link" href="#{esc(root <> "/login")}">#{esc(gettext("Log in"))}</a>
    <details class="wiki-appearance">
    <summary class="wiki-appearance-toggle">
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 20 20" aria-hidden="true"><circle cx="10" cy="10" r="3.4" fill="none" stroke="currentColor" stroke-width="1.5"/><path d="M10 1.8v2.1M10 16.1v2.1M1.8 10h2.1M16.1 10h2.1M4.2 4.2l1.5 1.5M14.3 14.3l1.5 1.5M15.8 4.2l-1.5 1.5M5.7 14.3l-1.5 1.5" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round"/></svg>
    <span>#{esc(gettext("Appearance"))}</span>
    </summary>
    <div class="wiki-appearance-menu">
    <div><span>#{esc(gettext("Color"))}</span> #{esc(gettext("Automatic"))}</div>
    <div><span>#{esc(gettext("Text size"))}</span> #{esc(gettext("Standard"))}</div>
    <div><span>#{esc(gettext("Width"))}</span> #{esc(gettext("Standard"))}</div>
    </div>
    </details>
    </div>
    </header>
    """
  end

  # The titlebar: the Vector 2022 Article/Talk and Read/View source/View
  # history/Save tab rows above the title, plus the titlebar Contents button
  # (the list icon linking to the sidebar's Contents group).
  defp wiki_titlebar(cv) do
    root = theme_root(cv)
    profile = cv.profile_url || root
    cv_base = wiki_cv_base(cv, root)

    """
    <div class="wiki-titlebar">
    <div class="wiki-tabs" role="navigation" aria-label="#{esc(gettext("Page tabs"))}">
    <div class="wiki-tabs-left">
    <a class="wiki-tab wiki-tab-active" href="#{esc(profile)}">#{esc(gettext("Article"))}</a>
    <a class="wiki-tab" href="#{esc(profile)}">#{esc(gettext("Talk"))}</a>
    </div>
    <div class="wiki-tabs-right">
    <a class="wiki-tab wiki-tab-active" href="#{esc(profile)}">#{esc(gettext("Read"))}</a>
    <a class="wiki-tab" href="#{esc(cv_base)}">#{esc(gettext("View source"))}</a>
    <a class="wiki-tab" href="#{esc(profile)}">#{esc(gettext("View history"))}</a>
    <a class="wiki-tab" href="#{esc(cv_base)}">#{esc(gettext("Save"))}</a>
    </div>
    </div>
    <div class="wiki-title-row">
    <h1 class="wiki-first-heading">#{esc(cv.name || gettext("CV"))}</h1>
    <a class="wiki-toc-toggle" href="#wiki-contents" title="#{esc(gettext("Contents"))}">
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 20 20" aria-hidden="true"><path d="M3 4.5h14M3 10h14M3 15.5h14" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/></svg>
    <span>#{esc(gettext("Contents"))}</span>
    </a>
    </div>
    </div>
    """
  end

  # The left sidebar: Vector 2022's collapsible pinned groups — Navigation,
  # Contribute, Contents (the CV's own anchors), Tools, Export and
  # Languages — filled with this document's real links.
  defp wiki_sidebar(cv) do
    root = theme_root(cv)
    profile = cv.profile_url || root
    cv_base = wiki_cv_base(cv, root)
    download_base = wiki_download_base(cv, root)

    nav_items =
      [
        {root, gettext("Main page")},
        cv.profile_url && {cv.profile_url, gettext("Profile")},
        {cv_base, gettext("CV builder")}
      ]
      |> Enum.reject(&is_nil/1)

    contribute_items = [
      {root <> "/settings/profile", gettext("Edit profile")},
      {root <> "/settings/emails", gettext("Manage emails")},
      {root <> "/settings/work_experiences", gettext("Add work experience")},
      {root <> "/settings/educations", gettext("Add education")}
    ]

    tools_items = [
      {profile, gettext("Permanent link")},
      {profile, gettext("What links here")},
      {profile, gettext("Page information")}
    ]

    export_items =
      if download_base do
        [
          {download_base <> "/html?style=wikipedia", gettext("Download as HTML")},
          {download_base <> "/latex", gettext("Download as LaTeX")},
          {download_base <> "/typst", gettext("Download as Typst")},
          {download_base <> "/docx", gettext("Download as Word")},
          {download_base <> "/odt", gettext("Download as OpenDocument")},
          {download_base <> "/json", gettext("Download as JSON Resume")}
        ]
      else
        []
      end

    locale_labels = %{
      "de" => "Deutsch",
      "en" => "English",
      "fr" => "Français",
      "it" => "Italiano"
    }

    language_items =
      for locale <- Vutuv.Languages.site_locales() do
        {root, Map.get(locale_labels, locale, String.upcase(locale))}
      end

    contents =
      case wiki_toc(cv) do
        [] ->
          ""

        toc ->
          items =
            Enum.map_join(toc, fn {slug, heading} ->
              ~s(<li><a href="##{slug}">#{esc(heading)}</a></li>)
            end)

          wiki_sidebar_group(gettext("Contents"), items, id: "wiki-contents")
      end

    """
    <nav class="wiki-sidebar" aria-label="#{esc(gettext("Sidebar"))}">
    #{wiki_sidebar_group(gettext("Navigation"), wiki_sidebar_links(nav_items))}
    #{wiki_sidebar_group(gettext("Contribute"), wiki_sidebar_links(contribute_items))}
    #{contents}
    #{wiki_sidebar_group(gettext("Tools"), wiki_sidebar_links(tools_items))}
    #{wiki_sidebar_group(gettext("Export"), wiki_sidebar_links(export_items))}
    #{wiki_sidebar_group(gettext("Languages"), wiki_sidebar_links(language_items))}
    </nav>
    """
  end

  defp wiki_sidebar_group(heading, items_html, opts \\ [])

  defp wiki_sidebar_group(_heading, "", _opts), do: ""

  defp wiki_sidebar_group(heading, items_html, opts) do
    id = if opts[:id], do: ~s( id="#{esc(opts[:id])}"), else: ""

    """
    <details class="wiki-sidebar-group"#{id} open>
    <summary class="wiki-sidebar-heading">#{esc(heading)}</summary>
    <ul>#{items_html}</ul>
    </details>
    """
  end

  defp wiki_sidebar_links(items) do
    Enum.map_join(items, fn {url, label} ->
      ~s(<li><a href="#{esc(url)}">#{esc(label)}</a></li>)
    end)
  end

  # The Contents entries, in document order: the CV sections, then the card
  # sections the article body renders after them (same guards, same labels).
  defp wiki_toc(cv) do
    cards =
      [
        {cv.skills != [], gettext("Tags")},
        {cv.qualifications != [], gettext("Certificates & Licenses")},
        {cv.languages != [], gettext("Languages")},
        {cv.publications != [], gettext("Publications")},
        {cv.links != [], gettext("Links")},
        {cv.social_media != [], gettext("Profiles")}
      ]
      |> Enum.filter(fn {present?, _label} -> present? end)
      |> Enum.map(fn {_present?, label} -> label end)

    (Enum.map(cv.sections, & &1.heading) ++ cards)
    |> Enum.map(&{section_slug(&1), &1})
    |> Enum.reject(fn {slug, _heading} -> slug == "" end)
  end

  # Anchor ids for the headings: lowercase, letter/number runs kept, everything
  # else a single "-". Unicode letters survive so translated headings anchor.
  defp section_slug(heading) do
    heading
    |> String.replace(~r/[^\p{L}\p{N}]+/u, "-")
    |> String.downcase()
    |> String.trim("-")
  end

  # The article body: the headline as a lead paragraph, then the shared
  # section/entry/card renderers (their h2 ids are the sidebar's anchors).
  defp wiki_article(cv) do
    """
    <article class="wiki-article">
    #{wiki_lead(cv)}
    #{Enum.map_join(cv.sections, &section/1)}
    #{skills(cv.skills)}
    #{qualifications(cv.qualifications)}
    #{languages(cv.languages)}
    #{publications(cv.publications)}
    #{links(cv.links)}
    #{social_media(cv.social_media)}
    </article>
    """
  end

  defp wiki_lead(%{headline: nil}), do: ""
  defp wiki_lead(cv), do: ~s(<div class="wiki-lead">#{markdown_html(cv.headline)}</div>)

  # The right infobox: photo, name, then label/value rows for the personal
  # details and links — the person-infobox shape, filled from the CV map.
  # Renders nothing when there is neither a photo, a name, nor any row.
  defp wiki_infobox(cv) do
    photo = wiki_infobox_photo(cv.photo)
    head = wiki_infobox_head(cv.name)
    rows = wiki_infobox_rows(cv)

    case {photo, head, rows} do
      {"", "", ""} ->
        ""

      _ ->
        """
        <aside class="wiki-infobox">
        <div class="wiki-infobox-box">
        #{photo}
        #{head}
        #{rows}
        </div>
        </aside>
        """
    end
  end

  defp wiki_infobox_photo(nil), do: ""

  defp wiki_infobox_photo(src), do: ~s(<img class="wiki-infobox-photo" src="#{esc(src)}" alt=""/>)

  defp wiki_infobox_head(nil), do: ""

  defp wiki_infobox_head(name), do: ~s(<div class="wiki-infobox-title">#{esc(name)}</div>)

  defp wiki_infobox_rows(cv) do
    [
      wiki_row(gettext("Date of birth"), cv.birthdate && esc(cv.birthdate)),
      wiki_row(gettext("Address"), address_value(address_entries(cv))),
      wiki_row(gettext("Email"), contact_cell(cv, :emails, :email, :email_mode, "mailto:")),
      wiki_row(gettext("Phone"), contact_cell(cv, :phones, :phone, :phone_mode, "tel:")),
      wiki_row(gettext("Profile"), profile_link(cv)),
      Enum.map(cv.links, &link_row/1),
      Enum.map(cv.social_media, &social_row/1)
    ]
    |> List.flatten()
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n")
  end

  defp address_value([]), do: nil
  defp address_value(entries), do: esc(Enum.map_join(entries, ", ", &Enum.join(&1, ", ")))

  # Every selected address, as its ready-to-print line list. Hand-built maps
  # and older callers without `:addresses` fall back to the single legacy
  # `address_lines` value.
  defp address_entries(cv) do
    case Map.get(cv, :addresses) do
      entries when is_list(entries) ->
        for entry <- entries,
            lines = entry[:lines] || [],
            lines != [] do
          lines
        end

      _ ->
        case Map.get(cv, :address_lines) do
          lines when is_list(lines) and lines != [] -> [lines]
          _ -> []
        end
    end
  end

  defp wiki_row(_label, value) when value in [nil, false], do: nil

  defp wiki_row(label, value) do
    ~s(<div class="wiki-infobox-row"><span class="wiki-infobox-label">#{esc(label)}</span>) <>
      ~s(<span class="wiki-infobox-value">#{value}</span></div>)
  end

  # Every email/phone entry for the document — the `emails`/`phones` lists when
  # the CV carries them (multiple addresses), else the single `email`/`phone`
  # (hand-built maps and older callers). Each is `%{value, mode}`; blank values
  # drop.
  defp contact_entries(cv) do
    emails = cv[:emails] || [%{value: cv[:email], mode: cv[:email_mode]}]
    phones = cv[:phones] || [%{value: cv[:phone], mode: cv[:phone_mode]}]
    {Enum.filter(emails, & &1.value), Enum.filter(phones, & &1.value)}
  end

  # One infobox cell joining every contact of a kind (all emails, or all phones)
  # under its display mode, or nil when there are none. Falls back to the single
  # `email`/`phone` value when the CV carries no list.
  defp contact_cell(cv, list_key, value_key, mode_key, prefix) do
    list = cv[list_key] || [%{value: cv[value_key], mode: cv[mode_key]}]

    case list |> Enum.filter(& &1.value) |> Enum.map(&contact_html(&1.value, &1.mode, prefix)) do
      [] -> nil
      parts -> Enum.map_join(parts, "", &~s(<span class="wiki-infobox-contact">#{&1}</span>))
    end
  end

  # Render a contact value under its anti-scrape display mode. `prefix` is the
  # link scheme ("mailto:"/"tel:") or "" for plain text. The default mode renders
  # exactly as it always has (plain text, or a link when a prefix is given);
  # "encoded" entity-obfuscates the value in both the text and the href so the
  # source holds no plaintext a naive harvester can regex, while the page still
  # reads, selects and clicks normally; "javascript" stores it as character codes
  # for `js_boot/1` to reassemble on load, so the plaintext never appears at all.
  defp contact_html(value, mode, prefix) when is_binary(value) do
    target = contact_target(value, prefix)

    case mode do
      "encoded" ->
        enc = Vutuv.CvVisibility.encode_html(value)
        href = Vutuv.CvVisibility.encode_html(target)
        with_prefix(enc, href, prefix)

      "javascript" ->
        codes = Vutuv.CvVisibility.char_codes(value)

        href_codes =
          if target == value,
            do: "",
            else: ~s( data-href-codes="#{Vutuv.CvVisibility.char_codes(target)}")

        ~s(<span class="cv-js-contact" data-codes="#{codes}"#{href_codes} data-prefix="#{esc(prefix)}"></span>)

      _normal ->
        with_prefix(esc(value), esc(target), prefix)
    end
  end

  defp contact_html(nil, _mode, _prefix), do: nil

  defp contact_target(value, "tel:"), do: Phone.tel(value)
  defp contact_target(value, _prefix), do: value

  # Wrap `text` in a link to `prefix <> href` when a link scheme is given, else
  # return the plain text.
  defp with_prefix(text, _href, ""), do: text
  defp with_prefix(text, href, prefix), do: ~s(<a href="#{prefix}#{href}">#{text}</a>)

  # The JS-reassembly boot script, only when a contact actually uses the
  # "javascript" mode (so no document carries an inert <script> otherwise).
  # Checks every contact in both lists, not just the primary email/phone.
  defp js_boot(cv) do
    {emails, phones} = contact_entries(cv)

    if Enum.any?(emails ++ phones, &(&1.mode == "javascript")),
      do: Vutuv.CvVisibility.javascript_boot_script(),
      else: ""
  end

  defp profile_link(%{profile_url: nil}), do: nil

  defp profile_link(cv),
    do: ~s(<a href="#{esc(cv.profile_url)}">#{esc(cv.profile_url)}</a>)

  defp link_row(link) do
    wiki_row(link.label || gettext("Link"), ~s(<a href="#{esc(link.url)}">#{esc(link.url)}</a>))
  end

  defp social_row(account) do
    target =
      if account.url,
        do: ~s(<a href="#{esc(account.url)}">#{esc(account.handle)}</a>),
        else: esc(account.handle)

    wiki_row(account[:network] || account.provider, target)
  end

  # The footer: installation links plus an honest provenance line (the export
  # date) and the legal/terms note, in the Wikipedia footer structure.
  defp wiki_footer(cv) do
    theme = site_theme(cv)
    root = theme_root(cv)

    # The public legal pages — `/legal` itself is the admin-only index and
    # must not leak into a public export's footer.
    links =
      [
        {root, gettext("Main page")},
        {root <> "/impressum", gettext("Imprint")},
        {root <> "/datenschutzerklaerung", gettext("Privacy")},
        {root <> "/nutzungsbedingungen", gettext("Terms")},
        {root <> "/search", gettext("Search")}
      ]
      |> Enum.map_join(fn {url, label} ->
        ~s(<a href="#{esc(url)}">#{esc(label)}</a>)
      end)

    today = Date.utc_today()

    """
    <footer class="wiki-footer">
    <div class="wiki-footer-note">#{esc(gettext("Last edited on %{date}.", date: today))} #{esc(gettext("This page was exported from %{name} on %{date}.", name: SiteThemes.name(theme), date: today))}</div>
    <div class="wiki-footer-legal">#{esc(gettext("Text is available under the terms of this installation; additional terms may apply."))} <a href="#{esc(root <> "/nutzungsbedingungen")}">#{esc(gettext("Terms"))}</a> · <a href="#{esc(root <> "/datenschutzerklaerung")}">#{esc(gettext("Privacy"))}</a> · <a href="#{esc(root <> "/impressum")}">#{esc(gettext("Imprint"))}</a></div>
    <div class="wiki-footer-links">#{links}</div>
    </footer>
    """
  end

  # Paper stays light on purpose (this is a document, not an app surface).
  defp css_classic do
    """
    :root { color-scheme: light; }
    * { box-sizing: border-box; }
    body { margin: 0; background: #f1f5f9; color: #0f172a;
           font: 14px/1.5 -apple-system, "Segoe UI", Helvetica, Arial, sans-serif; }
    .sheet { max-width: 760px; margin: 0 auto; padding: 48px 40px; background: #fff; min-height: 100vh; }
    .head { display: flex; justify-content: space-between; gap: 24px; align-items: flex-start; }
    .photo { width: 104px; height: 104px; object-fit: cover; border-radius: 8px; flex: none; }
    h1 { font-size: 28px; margin: 0; line-height: 1.2; }
    .headline { margin: 4px 0 0; font-size: 15px; color: #334155; }
    .headline p { margin: 0; }
    .headline a { color: #1d4ed8; }
    .contact { margin: 8px 0 0; font-size: 13px; color: #334155; overflow-wrap: anywhere; }
    .contact a { color: #1d4ed8; }
    h2 { font-size: 12px; letter-spacing: .08em; text-transform: uppercase; color: #64748b;
         border-bottom: 1px solid #e2e8f0; padding-bottom: 4px; margin: 28px 0 12px; }
    .entry { margin: 0 0 14px; break-inside: avoid; }
    .entry-head { display: flex; justify-content: space-between; gap: 16px; }
    .role { font-size: 14px; }
    .entry-faculty { color: inherit; font-size: 14px; margin-top: 2px; font-style: normal;
                     font-weight: 700; }
    .period { color: #64748b; font-size: 13px; white-space: nowrap; }
    .desc { margin: 4px 0 0; color: #334155; overflow-wrap: anywhere; }
    .desc p, .desc ul, .desc ol, .desc blockquote, .desc pre { margin: 6px 0 0; }
    .desc > :first-child { margin-top: 0; }
    .desc ul, .desc ol { padding-left: 20px; }
    .desc li { margin: 0 0 2px; }
    .desc a { color: #1d4ed8; }
    .desc h1, .desc h2, .desc h3, .desc h4, .desc h5, .desc h6 {
      font-size: inherit; color: inherit; letter-spacing: normal; text-transform: none;
      border: 0; padding: 0; margin: 6px 0 0; font-weight: 600; }
    .desc code { font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
                 font-size: 12px; background: #f1f5f9; padding: 1px 4px; border-radius: 4px; }
    .desc pre { background: #f1f5f9; padding: 8px 10px; border-radius: 6px; overflow-x: auto; }
    .desc pre code { background: none; padding: 0; }
    .desc blockquote { border-left: 3px solid #e2e8f0; padding: 0 0 0 10px; color: #475569; }
    .items { margin: 0; }
    .links { margin: 0; padding-left: 18px; }
    .links li { margin: 0 0 4px; overflow-wrap: anywhere; }
    .links a { color: #1d4ed8; }
    @media print {
      @page { size: A4; margin: 18mm; }
      body { background: #fff; }
      .sheet { max-width: none; padding: 0; min-height: 0; }
      .links a, .desc a, .headline a { color: inherit; text-decoration: none; }
    }
    """
  end

  # Wikipedia-style (Phase 4b): a full article-page reproduction. Design
  # values were reconciled against the official Vector 2022 LESS sources
  # (`skins.vector.styles`: `variables.less`, `typography.less`, `links.less`,
  # `layouts/screen.less`, `layouts/grid.less`, and the Header, SearchBox,
  # UserLinks, MenuTabs, PageTitlebar, Logo and Footer components): 99.75rem
  # page container with 24/44/52px horizontal padding, 3.125rem header,
  # 20px header-start gap, 12.25rem navigation column, 31.25rem search field,
  # 59.25rem content measure, 14px/1.5714 article body, 1.8em/1.5em serif
  # headings, 2px selected-tab underline and the official footer spacing.
  # The clone measurements remain only for the infobox, which Vector itself
  # does not style. The CSS is vutuv's own implementation; the A4 print rules
  # stay.
  defp css_wikipedia do
    """
    /* Credit: the Wikipedia / MediaWiki Vector 2022 design is
       GPL-2.0-or-later. This stylesheet independently implements its published
       measurements and palette; it contains no copied Vector CSS. */
    :root { color-scheme: light dark; }
    * { box-sizing: border-box; }
    html, body { margin: 0; font-family: sans-serif; }
    body { background: #f8f9fa; color: #202122; }
    .wiki-page { max-width: 99.75rem; margin: 0 auto; padding: 0 1.5rem;
                 background: #fff; min-height: 100vh; }
    @media (min-width: 1000px) {
      .wiki-page { padding-left: 2.75rem; padding-right: 2.75rem; }
    }
    @media (min-width: 1200px) {
      .wiki-page { padding-left: 3.25rem; padding-right: 3.25rem; }
    }

    /* Links: official progressive-link colors, scoped to the surfaces that
       carry them; sidebar and logo links set their own color below. */
    .wiki-article a, .wiki-infobox a, .wiki-footer-links a {
      color: #36c; text-decoration: none; border-radius: 2px; }
    .wiki-article a:visited, .wiki-infobox a:visited, .wiki-footer-links a:visited { color: #6a60b0; }
    .wiki-article a:hover, .wiki-infobox a:hover, .wiki-footer-links a:hover {
      color: #3056a9; text-decoration: underline; }
    .wiki-article a:active, .wiki-infobox a:active, .wiki-footer-links a:active {
      color: #233566; text-decoration: underline; }
    .wiki-article a:focus-visible, .wiki-infobox a:focus-visible,
    .wiki-footer-links a:focus-visible { outline: solid 2px #36c; }

    /* Header: hamburger main-menu button, brand mark + wordmark + tagline,
       search bar with its magnifier icon, right-side personal links and the
       appearance control. */
    .wiki-sidebar-toggle { position: absolute; opacity: 0; pointer-events: none; }
    .wiki-header { display: flex; flex-wrap: wrap; align-items: center; gap: 1.25rem;
                   min-height: 3.125rem; padding: 0.5rem 0; background: #fff; }
    .wiki-menu-button { display: inline-flex; align-items: center; justify-content: center;
                        width: 32px; height: 32px; border-radius: 2px; color: #202122;
                        cursor: pointer; }
    .wiki-menu-button svg { width: 20px; height: 20px; }
    .wiki-menu-button:hover { background: #eaecf0; }
    .wiki-logo { display: flex; align-items: center; gap: 10px; color: #202122; }
    .wiki-logo:hover { text-decoration: none; }
    .wiki-logo svg { display: block; width: auto; height: 40px; }
    .sr-only { position: absolute; width: 1px; height: 1px; padding: 0; margin: -1px;
      overflow: hidden; clip: rect(0 0 0 0); white-space: nowrap; border: 0; }
    .wiki-logo-text { display: flex; flex-direction: column; line-height: 1.15; }
    .wiki-wordmark { font-size: 21px; font-weight: 700; }
    .wiki-tagline { font-size: 10.5px; color: #54595d; }

    .wiki-search { display: flex; flex: 1; max-width: 31.25rem; margin-left: auto;
                   margin-right: 0.75rem; }
    .wiki-search input { flex: 1; min-width: 0; height: 32px; padding: 7px; font-size: 0.8125em;
                         color: #202122; background: #fff; border: 1px solid #a2a9b1;
                         border-radius: 2px 0 0 2px; }
    .wiki-search input:hover { border-color: #72777d; }
    .wiki-search input:focus { border-color: #36c; box-shadow: inset 0 0 0 1px #36c; outline: none; }
    .wiki-search button { display: inline-flex; align-items: center; gap: 5px; height: 32px;
                          padding: 6px 11px; font-size: 14px; font-weight: 700;
                          color: #202122; background: #f8f9fa; border: 1px solid #a2a9b1;
                          border-left: 0; border-radius: 0 2px 2px 0; cursor: pointer; }
    .wiki-search-icon { width: 16px; height: 16px; }
    .wiki-search button:hover { background: #fff; }
    .wiki-search button:active { background: #eaecf0; }

    .wiki-personal { display: flex; align-items: center; gap: 0.75rem; margin-left: 0.25rem;
                     font-size: 0.875em; white-space: nowrap; }
    .wiki-personal a, .wiki-personal summary { color: #202122; text-decoration: none; cursor: pointer; }
    .wiki-personal a:hover, .wiki-personal summary:hover { text-decoration: underline; }
    .wiki-appearance { position: relative; }
    .wiki-appearance-toggle { display: inline-flex; align-items: center; gap: 4px;
                              list-style: none; }
    .wiki-appearance-toggle::-webkit-details-marker { display: none; }
    .wiki-appearance-toggle svg { width: 16px; height: 16px; }
    .wiki-appearance-menu { position: absolute; right: 0; top: calc(100% + 6px); z-index: 5;
                            min-width: 12rem; padding: 8px 10px; background: #fff;
                            border: 1px solid #a2a9b1; box-shadow: 0 2px 6px rgba(0,0,0,0.12);
                            font-size: 12.4px; line-height: 1.7; white-space: nowrap; }
    .wiki-appearance-menu span { font-weight: 700; margin-right: 4px; }

    /* Columns: sidebar + main. The page container owns the horizontal padding. */
    .wiki-columns { display: flex; padding: 0; }

    .wiki-sidebar { flex: 0 0 12.25rem; margin-right: 1.5rem; padding-top: 16px;
                    font-size: 13px; line-height: 1.6; }
    .wiki-sidebar a { color: #202122; text-decoration: none; }
    .wiki-sidebar a:hover { text-decoration: underline; }
    .wiki-sidebar-group { margin-bottom: 16px; }
    .wiki-sidebar-heading { color: #54595d; border-bottom: 1px solid #eaeaea; padding-bottom: 7px;
                            cursor: pointer; list-style: none; }
    .wiki-sidebar-heading::-webkit-details-marker { display: none; }
    .wiki-sidebar-heading::after { content: " ▾"; font-size: 10px; }
    .wiki-sidebar-group:not([open]) > .wiki-sidebar-heading::after { content: " ▸"; }
    .wiki-sidebar ul { list-style: none; margin: 0; padding: 0; }
    .wiki-sidebar li { padding-top: 6px; }

    .wiki-main { flex: 1; min-width: 0; padding: 16px 0 24px; }
    .wiki-titlebar { border-bottom: 1px solid #a2a9b1; }
    .wiki-tabs { display: flex; justify-content: space-between; align-items: center;
                 gap: 1rem; border-bottom: 1px solid #eaecf0; font-size: 13px; }
    .wiki-tabs-left, .wiki-tabs-right { display: flex; align-items: center; gap: 1rem; }
    .wiki-tab { position: relative; display: inline-flex; align-items: center;
                min-height: 2rem; color: #36c; text-decoration: none; padding: 0 0.5rem; }
    .wiki-tab::after { position: absolute; bottom: 0; left: 0; width: 100%; height: 2px;
                       background-color: transparent; content: ""; }
    .wiki-tab:hover { color: #3056a9; text-decoration: none; }
    .wiki-tab:hover::after { background-color: #3056a9; }
    .wiki-tab-active { color: #202122; font-weight: 700; }
    .wiki-tab-active::after { background-color: #202122; }
    .wiki-title-row { display: flex; align-items: center; justify-content: space-between;
                      gap: 1rem; }
    .wiki-first-heading { margin: 0; padding: 8px 0 4px; color: #101418;
                          font-family: "Linux Libertine", Georgia, "Times", "Source Serif 4", serif;
                          font-size: 1.8em; font-weight: normal; line-height: 1.375; }
    .wiki-toc-toggle { display: inline-flex; align-items: center; gap: 5px; padding: 4px 8px;
                       border: 1px solid #a2a9b1; border-radius: 2px; color: #202122;
                       font-size: 12.4px; text-decoration: none; white-space: nowrap; }
    .wiki-toc-toggle svg { width: 16px; height: 16px; }
    .wiki-toc-toggle:hover { background: #f8f9fa; }
    .wiki-sub { margin: 4px 0 0; font-size: 0.875rem; color: #54595d; }
    .wiki-content { display: flex; margin-top: 16px; }

    /* Article body: official Vector 2022 metrics — 14px sans, 1.5714 line
       height, serif section headings over a fine rule. */
    .wiki-article { flex: 1; min-width: 0; max-width: 59.25rem; padding-right: 12.32px;
                    font-size: 14px; line-height: 1.5714285; }
    .wiki-article a { word-wrap: break-word; }
    .wiki-article > :first-child { margin-top: 0; }
    .wiki-article p { margin: 0.5em 0 1em 0; }
    .wiki-article ul, .wiki-article ol { margin: 0.3em 0 0 1.6em; padding: 0; }
    .wiki-article ul { list-style-type: disc; }
    .wiki-article h2 { margin: 1em 0 0.25em; padding: 0.5em 0 0.17em;
                       border-bottom: 1px solid #a2a9b1; color: #101418;
                       font-family: "Linux Libertine", Georgia, "Times", "Source Serif 4", serif;
                       font-size: 1.5em; font-weight: normal; line-height: 1.375; }
    .wiki-lead p { margin-top: 0; }

    /* Entries and Markdown bodies (shared markup with the classic style). */
    .entry { margin: 0 0 1em; break-inside: avoid; }
    .entry-head { display: flex; justify-content: space-between; gap: 1em; }
    .entry-faculty { color: inherit; font-size: 1em; margin-top: 2px; font-style: normal;
                     font-weight: 700; }
    .role { font-size: 14px; }
    .period { color: #54595d; font-size: 13px; white-space: nowrap; }
    .desc { margin: 0.35em 0 0; overflow-wrap: anywhere; }
    .desc p, .desc ul, .desc ol, .desc blockquote, .desc pre { margin: 0.5em 0 0; }
    .desc > :first-child { margin-top: 0; }
    .desc ul, .desc ol { padding-left: 1.6em; }
    .desc li { margin: 0 0 0.1em; }
    .desc h1, .desc h2, .desc h3, .desc h4, .desc h5, .desc h6 {
      font-family: inherit; font-size: inherit; color: inherit; line-height: inherit;
      border: 0; padding: 0; margin: 0.5em 0 0; font-weight: 600; }
    .desc code { font-family: monospace, monospace; font-size: 12px; background: #f8f9fa;
                 border: 1px solid #dadde3; border-radius: 2px; padding: 1px 4px; }
    .desc pre { background: #f8f9fa; border: 1px solid #dadde3; padding: 1em; overflow-x: auto; }
    .desc pre code { background: none; border: 0; padding: 0; }
    .desc blockquote { border-left: 4px solid #dadde3; padding: 8px 32px; }
    .items { margin: 0.4em 0 0.5em; }
    .links { margin: 0.3em 0 0; }
    .links li { margin: 0 0 0.25em; overflow-wrap: anywhere; }

    /* Infobox: the clone's 271px column, Vector fills and borders. */
    .wiki-infobox { flex: 0 0 271px; align-self: flex-start; margin: 0 0 12px;
                    font-size: 12.4px; line-height: 1.45; }
    .wiki-infobox-box { border: 1px solid #a2a9b1; background: #f8f9fa; }
    .wiki-infobox-photo { display: block; width: 100%; height: auto; max-height: 280px;
                          object-fit: cover; }
    .wiki-infobox-title { padding: 8px; font-size: 15.4px; font-weight: 700;
                          text-align: center; background: #eaecf0;
                          border-bottom: 1px solid #a2a9b1; }
    .wiki-infobox-row { display: flex; gap: 8px; padding: 6.2px 8px;
                        border-bottom: 1px solid #a2a9b1; overflow-wrap: anywhere; }
    .wiki-infobox-row:last-child { border-bottom: 0; }
    .wiki-infobox-label { flex: 0 0 40%; }
    .wiki-infobox-contact { display: block; }

    /* Footer: official container spacing (50px above, 82px below) and 12px
       provenance/legal lines. */
    .wiki-footer { margin-top: 50px; padding: 0.75em 0 82px; border-top: 1px solid #a2a9b1;
                   font-size: 12px; line-height: 16.8px; }
    .wiki-footer-links { margin-top: 6px; }
    .wiki-footer-links a { margin-right: 8.7px; }
    .wiki-footer-note { color: #54595d; }
    .wiki-footer-legal { margin-top: 4px; color: #54595d; }

    /* Narrow screens: sidebar away, infobox above the article (the clone
       hides its chrome below 720px the same way). */
    @media (max-width: 880px) {
      .wiki-page { padding-left: 1rem; padding-right: 1rem; }
      .wiki-sidebar { display: none; }
      .wiki-sidebar-toggle:checked ~ .wiki-page .wiki-columns { flex-direction: column; }
      .wiki-sidebar-toggle:checked ~ .wiki-page .wiki-sidebar { display: block; flex: none;
        width: 100%; margin: 0 0 8px; }
      .wiki-content { flex-direction: column; }
      .wiki-infobox { order: -1; flex: none; width: 100%; max-width: 320px; margin: 0 0 16px; }
      .wiki-article { padding-right: 0; }
      .wiki-personal-link { display: none; }
    }
    @media (max-width: 720px) {
      .wiki-tagline, .wiki-search { display: none; }
      .wiki-tabs { font-size: 12px; }
      .wiki-toc-toggle span { display: none; }
    }

    /* Dark mode: the official Vector 2022 dark palette — the Codex tokens
       under prefers-color-scheme: dark (page #101418 on #202122, text
       #eaecf0, emphasized headings #f8f9fa, links #88a3e8 with hover
       #a6bbf5 / active #b6d4fb and visited #a799cd, borders #72777d /
       #54595d / #404244, fills #27292d / #202122). Placed before the print
       block so paper always stays light. */
    @media (prefers-color-scheme: dark) {
      body { background: #202122; color: #eaecf0; }
      .wiki-page { background: #101418; }
      .wiki-article a, .wiki-infobox a, .wiki-footer-links a { color: #88a3e8; }
      .wiki-article a:visited, .wiki-infobox a:visited, .wiki-footer-links a:visited { color: #a799cd; }
      .wiki-article a:hover, .wiki-infobox a:hover, .wiki-footer-links a:hover { color: #a6bbf5; }
      .wiki-article a:active, .wiki-infobox a:active, .wiki-footer-links a:active { color: #b6d4fb; }
      .wiki-article a:focus-visible, .wiki-infobox a:focus-visible,
      .wiki-footer-links a:focus-visible { outline-color: #6485d1; }
      .wiki-header { background: #101418; }
      .wiki-logo { color: #eaecf0; }
      .wiki-menu-button { color: #eaecf0; }
      .wiki-menu-button:hover { background: #27292d; }
      .wiki-personal a, .wiki-personal summary { color: #eaecf0; }
      .wiki-appearance-menu { background: #202122; border-color: #72777d; color: #eaecf0; }
      .wiki-tabs { border-color: #27292d; }
      .wiki-tab { color: #88a3e8; }
      .wiki-tab:hover { color: #a6bbf5; }
      .wiki-tab:hover::after { background-color: #a6bbf5; }
      .wiki-tab-active { color: #eaecf0; }
      .wiki-tab-active::after { background-color: #eaecf0; }
      .wiki-toc-toggle { color: #eaecf0; border-color: #72777d; }
      .wiki-toc-toggle:hover { background: #27292d; }
      .wiki-tagline { color: #a2a9b1; }
      .wiki-search input { color: #eaecf0; background: #202122; border-color: #72777d; }
      .wiki-search input:hover { border-color: #a2a9b1; }
      .wiki-search input:focus { border-color: #6485d1; box-shadow: inset 0 0 0 1px #6485d1; }
      .wiki-search button { color: #eaecf0; background: #27292d; border-color: #72777d; }
      .wiki-search button:hover { background: #404244; }
      .wiki-search button:active { background: #54595d; }
      .wiki-sidebar a { color: #eaecf0; }
      .wiki-sidebar-heading { color: #a2a9b1; border-color: #27292d; }
      .wiki-titlebar { border-color: #72777d; }
      .wiki-first-heading { color: #f8f9fa; }
      .wiki-sub { color: #a2a9b1; }
      .wiki-article h2 { border-color: #72777d; color: #f8f9fa; }
      .period { color: #a2a9b1; }
      .desc code { background: #202122; border-color: #404244; }
      .desc pre { background: #202122; border-color: #404244; }
      .desc blockquote { border-color: #404244; }
      .wiki-infobox-box { border-color: #72777d; background: #202122; }
      .wiki-infobox-title { background: #27292d; border-color: #72777d; }
      .wiki-infobox-row { border-color: #72777d; }
      .wiki-footer { border-color: #72777d; }
      .wiki-footer-note, .wiki-footer-legal { color: #a2a9b1; }
    }

    /* Paper: chrome away, letterhead and article stay. */
    @media print {
      @page { size: A4; margin: 18mm; }
      body { background: #fff; }
      .wiki-page { max-width: none; min-height: 0; padding-left: 0; padding-right: 0; }
      .wiki-header { min-height: 0; padding: 0 0 8px; }
      .wiki-footer { margin-top: 12px; padding: 8px 0 0; }
      .wiki-search, .wiki-sidebar, .wiki-footer-links, .wiki-tabs,
      .wiki-personal, .wiki-menu-button, .wiki-toc-toggle { display: none; }
      .wiki-columns { padding: 0; }
      .wiki-main { padding-top: 8px; }
      .wiki-article, .wiki-infobox, .wiki-footer-links a, .wiki-article a {
        color: inherit; text-decoration: none; }
      .wiki-article { padding-right: 0; }
      h1, h2 { page-break-after: avoid; }
      .entry, .wiki-infobox, img { break-inside: avoid; page-break-inside: avoid; }
    }
    """
  end

  defp esc(text) do
    text
    |> Phoenix.HTML.html_escape()
    |> Phoenix.HTML.safe_to_string()
  end
end
