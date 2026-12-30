defmodule VutuvWeb.CV.JsonResumeTheme do
  @moduledoc """
  The JSON Resume document rendered as a themed HTML page (phase 5c) — no npm,
  no browser: a native Elixir port of the *look* of the official
  `jsonresume-theme-professional` theme (MIT, https://github.com/jsonresume/
  jsonresume.org — the React/styled-components bundle itself is not shipped,
  only its layout and typographic choices, as the plan's no-npm decision
  requires): a serif Latin Modern-style stack on a ~660px measure, a centred
  name and contact line, uppercase letter-spaced section headings over rules,
  and entry rows with the dates pushed to the right margin.

  The bundled `"professional"` theme is the member-requested default. Custom
  themes live in `Vutuv.CvTemplates` (format `jsonresume_theme`) and render
  through `VutuvWeb.CV.Template` over the built CV map; this module owns the
  bundled theme and the registry that lists both.
  """

  use Gettext, backend: VutuvWeb.Gettext

  alias Vutuv.Phone
  alias VutuvWeb.CV.JsonResume
  alias VutuvWeb.CV.MarkdownBlocks
  alias VutuvWeb.CV.Template

  @doc """
  The bundled themes, in selector order. `:id` is what the download link's
  `?theme=` carries; `:custom?` marks entries the member can import (5a folds
  theme import into the template table).
  """
  def themes,
    do: [
      %{id: "professional", name: gettext("Professional"), built_in: true}
    ]

  @doc """
  The theme ids available to `user_id`: the bundled ones plus every
  `jsonresume_theme` template they own or that is installation-wide.
  """
  def themes_for(user_id) do
    bundled = themes()

    custom =
      Vutuv.CvTemplates.list_available(user_id, "jsonresume_theme")
      |> Enum.map(fn template ->
        %{id: template.id, name: template.name, built_in: false, template: template}
      end)

    bundled ++ custom
  end

  @doc """
  Render the CV as a themed HTML document. `theme` is a bundled theme id
  (default `"professional"`) or a `Vutuv.CvTemplates` struct (a custom
  `jsonresume_theme`, rendered through `VutuvWeb.CV.Template` over the CV map).
  """
  def render(cv, theme \\ "professional")

  def render(cv, %Vutuv.CvTemplate{body: body}) do
    Template.render(cv, body, :html)
  end

  def render(cv, "professional"), do: professional(cv)
  def render(cv, :professional), do: professional(cv)

  def render(cv, %{"id" => "professional"}), do: professional(cv)

  # The canonical JSON Resume doc (same mapping the `.json` download serves),
  # decoded back into maps for the renderer. The two surfaces that carry
  # per-item CV visibility — contacts and the education category structure —
  # read the built CV map directly, because the JSON Resume schema has neither
  # a display-mode nor a higher-education category field.
  defp professional(cv) do
    doc = cv |> JsonResume.render() |> Jason.decode!()

    """
    <!DOCTYPE html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>#{esc(gettext("%{name} — CV", name: doc |> get_in(["basics", "name"]) || ""))}</title>
    <style>
    #{css()}
    </style>
    </head>
    <body class="jr-professional">
    <main class="page">
    <header class="masthead">
    <h1 class="name">#{esc(get_in(doc, ["basics", "name"]) || "")}</h1>
    #{masthead_line(doc, cv)}
    </header>
    #{section("Summary", summary_block(doc))}
    #{cv_sections(cv, doc)}
    #{section("Certificates", certificates_block(doc))}
    #{section("Publications", publications_block(doc))}
    #{section("Skills", skills_block(doc))}
    #{section("Languages", languages_block(doc))}
    #{section("Profiles", profiles_block(doc))}
    </main>
    #{js_boot(cv)}
    </body>
    </html>
    """
  end

  defp masthead_line(doc, cv) do
    basics = doc["basics"] || %{}

    parts =
      [
        basics["label"] |> split_on_newlines() |> Enum.map(&esc/1),
        contact_line(cv),
        basics |> get_in(["location", "address"]) |> split_on_newlines() |> Enum.map(&esc/1)
      ]
      |> List.flatten()
      |> Enum.reject(&(&1 in [nil, ""]))

    if parts == [],
      do: "",
      else: ~s(<p class="contact">) <> Enum.join(parts, " · ") <> "</p>"
  end

  defp split_on_newlines(nil), do: []
  defp split_on_newlines(text), do: String.split(to_string(text), ~r/\r?\n/, trim: true)

  # Every email and phone the CV map carries, each under its own anti-scrape
  # mode, followed by the profile link. Hand-built maps without the list keys
  # fall back to their single primary values, like the HTML renderer.
  defp contact_line(cv) do
    {emails, phones} = contact_entries(cv)

    [
      Enum.map(emails, &contact_html(&1.value, &1.mode, "mailto:")),
      Enum.map(phones, &contact_html(&1.value, &1.mode, "tel:")),
      contact_link(cv[:profile_url], cv[:profile_url])
    ]
    |> List.flatten()
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp contact_entries(cv) do
    emails = cv[:emails] || [%{value: cv[:email], mode: cv[:email_mode]}]
    phones = cv[:phones] || [%{value: cv[:phone], mode: cv[:phone_mode]}]
    {Enum.filter(emails, & &1.value), Enum.filter(phones, & &1.value)}
  end

  defp contact_link(value, _target) when value in [nil, ""], do: nil

  defp contact_link(value, target) do
    ~s(<a href="#{esc(target)}">#{esc(value)}</a>)
  end

  # The same three contact display modes as `VutuvWeb.CV.Html`: clear, decimal
  # HTML entities, or character codes reassembled by the boot script. The theme
  # is an HTML export too, so a member's anti-scrape choice applies here as
  # well as in the JSON Resume schema's clear-text values.
  defp contact_html(value, mode, prefix) when is_binary(value) do
    target = contact_target(value, prefix)

    case mode do
      "encoded" ->
        href = Vutuv.CvVisibility.encode_html(target)
        with_prefix(Vutuv.CvVisibility.encode_html(value), href, prefix)

      "javascript" ->
        href_codes =
          if target == value,
            do: "",
            else: ~s( data-href-codes="#{Vutuv.CvVisibility.char_codes(target)}")

        ~s(<span class="cv-js-contact" data-codes="#{Vutuv.CvVisibility.char_codes(value)}"#{href_codes} data-prefix="#{esc(prefix)}"></span>)

      _normal ->
        with_prefix(esc(value), esc(target), prefix)
    end
  end

  defp contact_html(nil, _mode, _prefix), do: nil

  defp contact_target(value, "tel:"), do: Phone.tel(value)
  defp contact_target(value, _prefix), do: value

  defp with_prefix(text, _href, ""), do: text

  defp with_prefix(text, href, prefix),
    do: ~s(<a href="#{prefix}#{href}">#{text}</a>)

  defp js_boot(cv) do
    {emails, phones} = contact_entries(cv)

    if Enum.any?(emails ++ phones, &(&1.mode == "javascript")),
      do: Vutuv.CvVisibility.javascript_boot_script(),
      else: ""
  end

  defp section(_title, ""), do: ""

  defp section(title, body) do
    """
    <section class="section">
    <h2 class="section-title">#{esc(title)}</h2>
    #{body}
    </section>
    """
  end

  defp summary_block(doc) do
    case get_in(doc, ["basics", "label"]) do
      nil -> ""
      label -> ~s(<p class="summary">) <> esc(label) <> "</p>"
    end
  end

  # The built CV keeps every category (work, education, custom) as an ordered
  # section with its own heading. Each becomes its own h2, exactly like the
  # other CV renderers — no generic outer Experience/Education wrapper. Flat
  # hand-built maps with no sections fall back to the JSON Resume doc's work
  # (plus volunteer, as before), education, and certificates shape.
  defp cv_sections(cv, doc) do
    below? = Map.get(cv, :workplace_below_title?) == true

    case cv |> Map.get(:sections, []) |> List.wrap() do
      [] ->
        section("Experience", work_block(doc, below?)) <>
          section(gettext("Education"), flat_education_section(doc))

      sections ->
        Enum.map_join(sections, &category_section(&1, below?))
    end
  end

  defp category_section(section, below?) do
    body =
      case Map.get(section, :listing_mode, "detailed") do
        mode when mode in ["bullets", "inline", "comma"] ->
          concise_section(mode, section.entries)

        _ ->
          Enum.map_join(section.entries, &category_entry(section[:source], &1, below?))
      end

    section(section.heading, body)
  end

  defp concise_section("bullets", entries) do
    ~s(<ul class="tags">) <>
      Enum.map_join(entries, "", fn entry ->
        "<li>#{esc(listing_label(entry, "bullets"))}</li>"
      end) <>
      "</ul>"
  end

  defp concise_section(mode, entries) do
    separator = if mode == "comma", do: ", ", else: " · "

    ~s(<p class="entry-summary">) <>
      Enum.map_join(entries, separator, &esc(listing_label(&1, mode))) <> "</p>"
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

  defp category_entry(:educations, entry, _below?), do: education_entry_block(entry)

  defp category_entry(_source, entry, _below?) do
    # The built work entry already carries the chosen layout: `role` is the
    # title alone with `workplace_below_title?` on the entry when the
    # organization belongs on its own line below, or `Title, Organization`
    # when comma-joined.
    below? = Map.get(entry, :workplace_below_title?) == true

    position =
      case Map.get(entry, :role) do
        role when is_binary(role) ->
          role

        _ ->
          if below?,
            do: Map.get(entry, :title),
            else:
              [Map.get(entry, :title), Map.get(entry, :organization)]
              |> Enum.filter(& &1)
              |> Enum.join(", ")
      end

    name = if below?, do: Map.get(entry, :organization), else: nil

    entry_block(
      %{
        "position" => position,
        "name" => name,
        "period" => Map.get(entry, :period)
      },
      Map.get(entry, :description)
    )
  end

  defp work_block(doc, below?) do
    doc
    |> Map.get("work", [])
    |> Kernel.++(Map.get(doc, "volunteer", []))
    |> Enum.map_join(fn entry ->
      entry =
        if below? do
          Map.put(entry, "name", entry["name"] || entry["organization"])
        else
          position =
            [entry["position"], entry["name"] || entry["organization"]]
            |> Enum.filter(& &1)
            |> Enum.join(", ")

          entry |> Map.put("position", position) |> Map.delete("name")
        end

      entry_block(entry, entry["summary"])
    end)
  end

  defp flat_education_section(doc) do
    doc
    |> Map.get("education", [])
    |> Enum.map_join(&flat_education_entry/1)
  end

  defp education_entry_block(entry) do
    entry_block(
      # No "name"/org line: the school now rides inside the faculty value
      # (`education_entry` builds "Faculty, School"), so a separate org line
      # would print it twice. The faculty line is full-width, so a long
      # institution still wraps on the whole page measure (the wrapping fix).
      %{
        "position" => entry.title,
        "startDate" => nil,
        "endDate" => nil,
        "period" => entry.period,
        "faculty" => Map.get(entry, :faculty)
      },
      entry.description
    )
  end

  # A flat JSON Resume education entry: the schema's institution is the
  # combined "faculty, school" value, and `area` is the field of study. It is
  # deliberately rendered as the ordinary (non-italic) faculty line rather
  # than the organization line.
  defp flat_education_entry(entry) do
    entry_block(
      %{
        "position" => entry["studyType"],
        "faculty" => entry["institution"],
        "startDate" => entry["startDate"],
        "endDate" => entry["endDate"],
        "period" => range(entry["startDate"], entry["endDate"])
      },
      entry["area"]
    )
  end

  # The professional theme's entry shape: the title shares its row with the
  # timespan (which stays in its own right-hand grid column, so a long title
  # wraps beneath itself instead of shoving the date around), while the
  # organization, faculty and summary each get their OWN full-width line below
  # — the organization and faculty lines bold like the title, matching every
  # other CV surface (batch-5), on top of the reference theme's
  # SubTitle/Summary stacking. Keeping the organization out of the
  # title/dates grid is what stops a long institution name from wrapping far
  # earlier than the page measure allows.
  defp entry_block(entry, summary) do
    title = entry["position"]
    organization = entry["name"]
    period = entry["period"] || range(entry["startDate"], entry["endDate"])
    faculty = entry["faculty"]

    ~s(<div class="entry"><div class="entry-head">) <>
      span("entry-title", title) <>
      span("entry-dates", period) <>
      ~s(</div>) <>
      org_line(organization) <>
      faculty_line(faculty) <>
      summary_line(summary) <>
      ~s(</div>)
  end

  defp org_line(value) when is_binary(value) and value != "",
    do: ~s(<div class="entry-org">#{esc(value)}</div>)

  defp org_line(_value), do: ""

  defp faculty_line(value) when is_binary(value) and value != "",
    do: ~s(<div class="entry-faculty">#{esc(value)}</div>)

  defp faculty_line(_value), do: ""

  defp span(_class, value) when value in [nil, ""], do: ""

  defp span(class, value), do: ~s(<span class="#{class}">#{esc(value)}</span>)

  defp certificates_block(doc) do
    doc
    |> Map.get("certificates", [])
    |> Enum.map_join(fn entry ->
      plain_line(entry["name"], entry["issuer"], entry["date"], entry["url"])
    end)
  end

  defp publications_block(doc) do
    doc
    |> Map.get("publications", [])
    |> Enum.map_join(fn entry ->
      plain_line(entry["name"], entry["publisher"], entry["releaseDate"], entry["url"])
    end)
  end

  defp skills_block(doc) do
    case Map.get(doc, "skills", []) do
      [] ->
        ""

      skills ->
        ~s(<ul class="tags">) <>
          Enum.map_join(skills, "", fn skill -> "<li>#{esc(skill["name"])}</li>" end) <> "</ul>"
    end
  end

  defp languages_block(doc) do
    case Map.get(doc, "languages", []) do
      [] ->
        ""

      languages ->
        ~s(<ul class="tags">) <>
          Enum.map_join(languages, "", fn language ->
            "<li>#{esc(language["language"])} — #{esc(language["fluency"] || "")}</li>"
          end) <> "</ul>"
    end
  end

  defp profiles_block(doc) do
    case get_in(doc, ["basics", "profiles"]) || [] do
      [] ->
        ""

      profiles ->
        ~s(<ul class="profiles">) <>
          Enum.map_join(profiles, "", &profile_item/1) <> "</ul>"
    end
  end

  defp profile_item(profile) do
    network = esc(profile["network"] || profile["username"] || "")
    "<li>#{network}: #{profile_link(profile)}</li>"
  end

  defp profile_link(profile) do
    case profile["url"] do
      nil -> esc(profile["username"] || "")
      url -> ~s(<a href="#{esc(url)}">#{esc(profile["username"] || url)}</a>)
    end
  end

  defp summary_line(summary) when summary in [nil, ""], do: ""

  defp summary_line(summary) do
    # The summary is the Markdown source; a theme render is text, so it is
    # flattened to plain text like every other compact rendering.
    ~s(<p class="entry-summary">) <>
      esc(MarkdownBlocks.plain(summary, lie: :strip)) <> "</p>"
  end

  defp plain_line(name, org, date, url) do
    org = if org && org != "", do: " — " <> org, else: ""
    date = if date && date != "", do: " (" <> date <> ")", else: ""

    link =
      if url && url != "", do: ~s( <a href="#{esc(url)}">#{esc(gettext("link"))}</a>), else: ""

    """
    <div class="entry">
    <div class="entry-head">
    <span class="entry-title">#{esc(name)}#{org}#{date}</span>
    <span class="entry-dates">#{link}</span>
    </div>
    </div>
    """
  end

  defp range(nil, nil), do: ""
  defp range(start, nil), do: start || ""
  defp range(nil, end_), do: end_ || ""
  defp range(start, end_), do: "#{start} – #{end_}"

  defp esc(nil), do: ""

  defp esc(text) do
    text
    |> to_string()
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&#39;")
  end

  # The official theme's typographic choices, rebuilt from its design: serif
  # Latin Modern-style stack (the LaTeX look the member asked for), a 660px
  # measure, ~16px body, uppercase section headings with a hairline rule, and
  # the dates right-aligned on the entry head.
  defp css do
    """
    :root { color-scheme: light; }
    .jr-professional { margin: 0; background: #fff; color: #1a1a1a;
      font-family: "Latin Modern Roman", "Computer Modern", "STIX Two Text",
        Georgia, "Times New Roman", serif; font-size: 16px; line-height: 1.5; }
    .jr-professional .page { max-width: 660px; margin: 0 auto; padding: 48px 24px 64px; }
    .jr-professional .masthead { text-align: center; margin-bottom: 28px; }
    .jr-professional .name { margin: 0 0 6px; font-size: 30px; font-weight: 600;
      letter-spacing: 0.01em; }
    .jr-professional .contact { margin: 0; font-size: 13.5px; color: #444; }
    .jr-professional .summary { margin: 0 0 8px; }
    .jr-professional .section { margin-top: 22px; }
    .jr-professional .section-title { margin: 0 0 10px; padding-bottom: 4px;
      border-bottom: 1px solid #999; font-size: 13px; font-weight: 700;
      letter-spacing: 0.12em; text-transform: uppercase; }
    .jr-professional .section-subtitle { margin: 10px 0 6px; font-size: 13px;
      font-weight: 700; letter-spacing: 0.06em; text-transform: uppercase;
      color: #444; }
    .jr-professional .entry { margin-bottom: 12px; break-inside: avoid; }
    .jr-professional .entry-head { display: grid;
      grid-template-columns: minmax(0, 1fr) max-content; gap: 2px 12px;
      align-items: baseline; }
    .jr-professional .entry-title { grid-column: 1; font-weight: 700; }
    .jr-professional .entry-org { margin-top: 2px; color: #1a1a1a;
      font-size: 16px; font-style: normal; font-weight: 700; }
    .jr-professional .entry-dates { grid-column: 2; grid-row: 1;
      justify-self: end; font-size: 13.5px; color: #555; white-space: nowrap; }
    .jr-professional .entry-faculty { margin-top: 2px; color: #1a1a1a;
      font-size: 16px; font-style: normal; font-weight: 700; }
    .jr-professional .entry-summary { margin: 2px 0 0; color: #222; }
    .jr-professional ul { margin: 0; padding-left: 18px; }
    .jr-professional .tags li, .jr-professional .profiles li { margin-bottom: 2px; }
    .jr-professional a { color: #1a1a1a; }
    @media print { .jr-professional .page { padding: 0; max-width: none; } }
    """
  end
end
