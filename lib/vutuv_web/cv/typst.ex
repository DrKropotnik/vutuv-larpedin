defmodule VutuvWeb.CV.Typst do
  @moduledoc """
  The CV as Typst source — the second first-class server-side PDF engine
  (phase 5b, next to Tectonic/LaTeX). The renderer mirrors the LaTeX layout:
  a centred masthead, real Typst headings, a thin rule under each section
  heading, right-aligned dates, Markdown description blocks rendered as
  paragraphs and lists, and a bold faculty/workplace line matching the entry
  title. The typeface is *New Computer Modern*
  (the OpenType derivative of Computer Modern the Typst docs recommend for the
  LaTeX look), at the LaTeX 11pt measure.

  Typst's tagged PDF output (compiled with `--pdf-standard ua-1` by
  `Vutuv.CvPdf`) is one reason the engine is offered as a peer of LaTeX: each
  section heading is a level-1 heading and each entry title a level-2 heading
  (restyled to read as the bold role line), so both become PDF outline entries
  — section → entry — natively, without a manual counter or `pdfbookmark`
  call. Each entry is wrapped in `#block(breakable: false)` so it
  never splits across a page. Paragraph text is ragged-right everywhere except
  the masthead/contact block, which is centred, justified and hyphenated; URLs
  and entry descriptions never use local justification.

  Every user value is escaped for Typst markup (`\\\#{...}`, `\\*`, ...), while
  links pass their target as a Typst string literal so characters such as
  quotes cannot end the link expression.
  """

  use Gettext, backend: VutuvWeb.Gettext

  alias Vutuv.Phone
  alias VutuvWeb.CV.LieExport
  alias VutuvWeb.CV.MarkdownBlocks

  @dot " · "

  def render(cv) do
    cv = LieExport.prepare(cv)
    d = density(cv)
    margin = margin(d)
    leading = leading(d)
    spacing = spacing(d)
    {heading_above, heading_below, heading_rule_gap} = heading_spacing(d)

    """
    // #{comment_safe(title(cv))}
    #set document(
      title: #{typst_string(title(cv))},
      author: #{typst_string(pdf_author(cv))}
    )
    #set page(paper: "a4", margin: #{margin})
    #set text(font: "New Computer Modern", size: 11pt, lang: #{typst_string(locale())})
    #show raw: set text(font: "DejaVu Sans Mono")
    #set par(justify: false, leading: #{leading}, spacing: #{spacing})
    #set heading(numbering: none)
    // The rule under a section heading is a plain line; without this the
    // heading's own block spacing stacks above *and* below it and the gap
    // under the rule reads as a stray blank line (batch-5 measurement:
    // heading → first entry was ~10pt wider than the LaTeX engine's).
    #show line: set block(above: 0pt, below: 0pt)
    #show heading.where(level: 1): it => block(above: #{heading_above}pt, below: #{heading_below}pt, width: 100%)[
      #set text(size: 14.4pt, weight: "bold")
      #it.body
      #v(#{heading_rule_gap}pt)
      #line(length: 100%, stroke: 0.4pt)
    ]

    // Every entry title is a level-2 heading restyled to look exactly like the
    // bold role line at body size; Typst's tagged-PDF outline turns these into
    // the per-entry sub-bookmarks under each section (the LaTeX
    // `\\pdfbookmark[2]`).
    #show heading.where(level: 2): it => block(above: 0pt, below: 0pt)[
      #set text(size: 11pt, weight: "bold")
      #it.body
    ]

    #{masthead(cv)}
    #{Enum.map_join(cv.sections, "\n\n", &section/1)}
    #{skills(cv.skills)}
    #{qualifications(cv.qualifications)}
    #{languages(cv.languages)}
    #{publications(cv.publications)}
    #{links(cv.links)}
    #{social_media(cv.social_media)}
    """
  end

  defp locale, do: Gettext.get_locale(VutuvWeb.Gettext)

  # Density (batch 6): `:compact` preserves the former tight one-page-CV
  # spacing; `:standard` — the default for new and untouched members — is
  # roomier. `VutuvWeb.CV.build/2` always sets `:density`; hand-built maps
  # without it render standard.
  defp density(cv),
    do: if(Map.get(cv, :density) in [:compact, "compact"], do: :compact, else: :standard)

  # Standard density uses upstream vutuv's 25mm margin (which also matches
  # Typst's own A4 default); compact may tighten to 22mm for its one-page fit.
  defp margin(:compact), do: "22mm"
  defp margin(:standard), do: "25mm"

  defp leading(:compact), do: "0.55em"
  defp leading(:standard), do: "0.7em"

  defp spacing(:compact), do: "0.55em"
  defp spacing(:standard), do: "0.7em"

  # {above, below, rule-gap} spacing around a section heading's rule.
  defp heading_spacing(:compact), do: {10, 6, 6}
  defp heading_spacing(:standard), do: {16, 10, 10}

  defp title(%{name: nil}), do: gettext("CV")
  defp title(%{name: name}), do: "#{gettext("CV")}: #{name}"

  defp pdf_author(%{name: name}) when is_binary(name), do: name
  defp pdf_author(_cv), do: ""

  defp masthead(cv) do
    lines =
      [
        if(cv.name, do: centered("17.28pt", "bold", cv.name)),
        headline(cv),
        contact_line(cv),
        address(cv),
        birthdate(cv)
      ]
      |> Enum.reject(&(&1 in [nil, ""]))

    if lines == [],
      do: "",
      else: """
      #block(width: 100%)[
        #set par(justify: true)
        #set text(hyphenate: true)
        #{Enum.join(lines, "\n  ")}
      ]
      """
  end

  defp centered(size, weight, text) do
    "#align(center)[#text(size: #{size}, weight: \"#{weight}\")[#{esc(text)}]]"
  end

  defp headline(%{headline: nil}), do: nil

  defp headline(%{headline: headline}),
    do: centered("10pt", "regular", MarkdownBlocks.plain(headline))

  defp contact_line(cv) do
    parts =
      Enum.flat_map(contact_values(cv, :emails, :email), fn email ->
        [link("mailto:#{email}", esc(email))]
      end) ++
        Enum.flat_map(contact_values(cv, :phones, :phone), fn phone ->
          [link("tel:#{Phone.tel(phone)}", esc(phone))]
        end) ++
        if(cv.profile_url, do: [link(cv.profile_url, esc(cv.profile_url))], else: [])

    if parts == [],
      do: nil,
      else: "#align(center)[#{Enum.join(parts, @dot)}]"
  end

  defp contact_values(cv, list_key, value_key) do
    values =
      case Map.get(cv, list_key) do
        list when is_list(list) -> Enum.map(list, & &1[:value])
        _ -> [Map.get(cv, value_key)]
      end

    values |> Enum.filter(&is_binary/1) |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
  end

  defp link(target, label), do: "#link(#{typst_string(target)})[#{label}]"

  defp address(cv) do
    case address_entries(cv) do
      [] ->
        nil

      entries ->
        "#align(center)[#{esc(Enum.map_join(entries, @dot, &Enum.join(&1, ", ")))}]"
    end
  end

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

  defp birthdate(cv) do
    if cv.birthdate,
      do:
        "#align(center)[#text(size: 10pt)[#{esc(gettext("Date of birth"))}: #{esc(cv.birthdate)}]]",
      else: nil
  end

  defp section(%{heading: heading, listing_mode: mode} = section)
       when mode in ["bullets", "inline", "comma"] do
    "= #{esc(heading)}\n\n" <> concise_section(mode, section)
  end

  defp section(%{heading: heading, entries: entries} = section) do
    source = Map.get(section, :source)
    body = Enum.map_join(entries, "\n\n", &entry(&1, source))
    if body == "", do: "= #{esc(heading)}", else: "= #{esc(heading)}\n\n#{body}"
  end

  defp concise_section("bullets", %{entries: entries}) do
    "#list(#{Enum.map_join(entries, ", ", fn entry -> "[#{esc(listing_label(entry, "bullets"))}]" end)})"
  end

  defp concise_section(mode, %{entries: entries}) do
    separator = if mode == "comma", do: ", ", else: @dot
    Enum.map_join(entries, separator, &esc(listing_label(&1, mode)))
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

  # The work-experience and education (organization/school) entry title is a
  # level-2 heading (restyled by the show rule above to read as the bold role
  # line), so Typst's PDF outline lists it as a sub-bookmark under the section.
  # The organization/school is folded into the heading as a hidden comma label
  # (`Role#hide[, Org]`), so the outline reads "Role, Org" even when the
  # organization is printed on its own line below the title. Custom-section
  # entries are not outline bookmarks: their role is a plain bold line. The
  # whole entry is wrapped in `#block(breakable: false)` so it never splits
  # across a page break.
  defp entry(entry, source) do
    role = entry_role(entry, source)

    dates =
      if entry.period do
        period = entry.period |> String.replace(" - ", " – ") |> esc()
        "#text(size: 10pt)[#{period}]"
      else
        nil
      end

    lead =
      case {role, dates} do
        {nil, nil} -> ""
        {nil, dates} -> dates
        {role, nil} -> role
        {role, dates} -> "#grid(columns: (1fr, auto), column-gutter: 16pt, [#{role}], [#{dates}])"
      end

    sub = sub_line(entry)

    description =
      if entry.description,
        do: "\n\n#{description_blocks(entry.description)}",
        else: ""

    "#block(breakable: false)[#{lead}#{sub}#{description}]"
  end

  defp entry_role(entry, source) when source in [:work_experiences, :educations] do
    case Map.get(entry, :role) do
      role when is_binary(role) and role != "" -> "#heading(level: 2)[#{role_heading(entry)}]"
      _ -> nil
    end
  end

  defp entry_role(entry, _source) do
    case Map.get(entry, :role) do
      role when is_binary(role) and role != "" -> "#text(weight: \"bold\")[#{esc(role)}]"
      _ -> nil
    end
  end

  # The heading content: the role, plus the organization/school as a hidden
  # comma label when the role does not already carry it (the below-title
  # layouts and the education degree line). The hidden text reaches the PDF
  # outline but never the printed page, so the organization is not duplicated
  # beside the bold sub-line.
  defp role_heading(entry) do
    raw_role = entry.role
    role = esc(raw_role)

    case Map.get(entry, :organization) do
      org when is_binary(org) and org != "" ->
        if String.contains?(raw_role, org),
          do: role,
          else: "#{role}#hide[, #{esc(org)}]"

      _org ->
        role
    end
  end

  # The bold full-width line below the role: the member's below-title
  # workplace when that layout is chosen, else the education faculty/school —
  # matching the bold entry title.
  defp sub_line(entry) do
    value =
      if Map.get(entry, :workplace_below_title?),
        do: Map.get(entry, :organization),
        else: Map.get(entry, :faculty)

    case value do
      value when is_binary(value) and value != "" ->
        "\n#text(weight: \"bold\")[#{esc(value)}]"

      _ ->
        ""
    end
  end

  # Entry descriptions are justified and hyphenated (batch 6); the rest of the
  # document keeps the global ragged-right paragraph setting. The block scopes
  # the override to the description so headings, sub-lines and URLs are
  # unaffected.
  defp description_blocks(markdown) do
    blocks =
      markdown
      |> MarkdownBlocks.blocks()
      |> Enum.map_join("\n\n", &typst_block/1)

    "#block(width: 100%)[\n#set par(justify: true)\n#set text(hyphenate: true)\n#{blocks}\n]"
  end

  defp typst_block({:p, text}), do: multiline(text)

  defp typst_block({:ul, items}) do
    "#list(#{Enum.map_join(items, ", ", &"[#{multiline(&1)}]")})"
  end

  defp typst_block({:ol, items}) do
    "#enum(#{Enum.map_join(items, ", ", &"[#{multiline(&1)}]")})"
  end

  defp multiline(text), do: text |> esc() |> String.replace("\n", " #linebreak() ")

  defp skills([]), do: ""

  defp skills(skills) do
    section(%{heading: gettext("Tags"), entries: []}) <>
      "\n\n" <> inline_tags(Enum.map(skills, & &1.name))
  end

  defp inline_tags(items), do: Enum.map_join(items, @dot, &esc/1)

  defp qualifications([]), do: ""

  defp qualifications(qualifications) do
    section(%{heading: gettext("Certificates & Licenses"), entries: []}) <>
      "\n\n" <> inline_tags(Enum.map(qualifications, & &1.label))
  end

  defp languages([]), do: ""

  defp languages(languages) do
    items =
      Enum.map(languages, fn language -> "#{language.name} (#{language.fluency})" end)

    section(%{heading: gettext("Languages"), entries: []}) <>
      "\n\n" <> inline_tags(items)
  end

  defp publications([]), do: ""

  defp publications(publications) do
    items = Enum.map_join(publications, ", ", fn publication -> "[#{esc(publication.label)}]" end)
    section(%{heading: gettext("Publications"), entries: []}) <> "\n\n#list(#{items})"
  end

  defp links([]), do: ""

  defp links(links) do
    items =
      Enum.map_join(links, "\n\n", fn link ->
        label = if link.label, do: "#{esc(link.label)}: ", else: ""
        "#{label}#link(#{typst_string(link.url)})[#{esc(link.url)}]"
      end)

    section(%{heading: gettext("Links"), entries: []}) <> "\n\n#{items}"
  end

  defp social_media([]), do: ""

  defp social_media(accounts) do
    items =
      Enum.map_join(accounts, "\n\n", fn account ->
        label = esc(account[:network] || account.provider)

        target =
          if account.url,
            do: "#link(#{typst_string(account.url)})[#{esc(account.url)}]",
            else: esc(account.handle)

        "#{label}: #{target}"
      end)

    section(%{heading: gettext("Profiles"), entries: []}) <> "\n\n#{items}"
  end

  @doc """
  Escapes a value for Typst markup. Ordinary backslash escapes cover every
  markup sigil, so user text always renders literally and can never start an
  expression, heading, list, reference or comment.
  """
  def escape(text) when is_binary(text) do
    text
    |> String.replace("\\", "\\\\")
    |> String.replace(~r/[#$*_`<>@=+\-\/~^\[\]"']/, fn char -> "\\" <> char end)
  end

  defp esc(text), do: escape(text)

  # A `//` comment ends at the first newline; collapse line breaks so a
  # multi-line name can never turn the rest of the line into markup.
  defp comment_safe(text), do: text |> esc() |> String.replace(~r/\s+/, " ")

  defp typst_string(text) do
    escaped =
      text
      |> to_string()
      |> String.replace("\\", "\\\\")
      |> String.replace("\"", "\\\"")
      |> String.replace("\n", "\\n")

    ~s("#{escaped}")
  end
end
