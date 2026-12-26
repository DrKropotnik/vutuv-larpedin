defmodule VutuvWeb.CV.Typst do
  @moduledoc """
  The CV as Typst source — the second first-class server-side PDF engine
  (phase 5b, next to Tectonic/LaTeX). The renderer mirrors the LaTeX layout:
  a centred masthead, real Typst headings (which the compiler turns into tagged
  PDF outline entries), a thin rule under each heading, right-aligned dates,
  Markdown description blocks rendered as paragraphs and lists, and the same
  muted faculty line.

  Typst's default tagged PDF output is one reason the engine is offered as a
  peer of LaTeX: headings become the document outline natively without a
  manual counter or `pdfbookmark` call. Paragraph text is ragged-right
  everywhere except the masthead/contact block, which is justified and
  hyphenated; URLs and entry descriptions never use local justification.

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

    """
    // #{comment_safe(title(cv))}
    #set page(paper: "a4", margin: 22mm)
    #set text(font: "Libertinus Serif", size: 11pt, lang: #{typst_string(locale())})
    #set par(justify: false, leading: 0.65em, spacing: 0.65em)
    #set heading(numbering: none)
    #show heading.where(level: 1): it => block(above: 10pt, below: 6pt, width: 100%)[
      #set text(size: 14.4pt, weight: "bold")
      #it.body
      #v(1pt)
      #line(length: 100%, stroke: 0.4pt)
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

  defp title(%{name: nil}), do: gettext("CV")
  defp title(%{name: name}), do: "#{gettext("CV")}: #{name}"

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
      else: "#text(size: 10pt)[#{Enum.join(parts, @dot)}]"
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
      [] -> nil
      entries -> "#text(size: 10pt)[#{esc(Enum.map_join(entries, @dot, &Enum.join(&1, ", ")))}]"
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
      do: "#text(size: 10pt)[#{esc(gettext("Date of birth"))}: #{esc(cv.birthdate)}]",
      else: nil
  end

  defp section(%{heading: heading, listing_mode: mode} = section)
       when mode in ["bullets", "inline", "comma"] do
    "= #{esc(heading)}\n\n" <> concise_section(mode, section)
  end

  defp section(%{heading: heading, entries: entries}) do
    body = Enum.map_join(entries, "\n\n", &entry/1)
    if body == "", do: "= #{esc(heading)}", else: "= #{esc(heading)}\n\n#{body}"
  end

  defp concise_section("bullets", %{entries: entries}) do
    "#list(#{Enum.map_join(entries, ", ", fn entry -> "[#{esc(listing_label(entry))}]" end)})"
  end

  defp concise_section(mode, %{entries: entries}) do
    separator = if mode == "comma", do: ", ", else: @dot
    Enum.map_join(entries, separator, &esc(listing_label(&1)))
  end

  defp listing_label(entry) do
    [entry.title, entry.organization]
    |> Enum.filter(& &1)
    |> Enum.join(", ")
  end

  defp entry(entry) do
    role = "#text(weight: \"bold\")[#{esc(entry.role)}]"

    dates =
      if entry.period do
        period = entry.period |> String.replace(" - ", " – ") |> esc()
        "#text(size: 10pt)[#{period}]"
      else
        nil
      end

    lead =
      if dates do
        "#grid(columns: (1fr, auto), column-gutter: 16pt, [#{role}], [#{dates}])"
      else
        role
      end

    faculty =
      case Map.get(entry, :faculty) do
        value when is_binary(value) and value != "" ->
          "\n#text(size: 10pt, fill: rgb(\"#64748b\"), style: \"normal\")[#{esc(value)}]"

        _ ->
          ""
      end

    description =
      if entry.description,
        do: "\n\n#{description_blocks(entry.description)}",
        else: ""

    "#{lead}#{faculty}#{description}"
  end

  defp description_blocks(markdown) do
    markdown
    |> MarkdownBlocks.blocks()
    |> Enum.map_join("\n\n", &typst_block/1)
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
