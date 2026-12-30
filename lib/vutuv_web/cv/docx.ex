defmodule VutuvWeb.CV.Docx do
  @moduledoc """
  The CV as a Word document (`.docx`) — the editable format recruiters and
  application portals still expect, so a member can tweak the CV for one
  specific application before sending it.

  A `.docx` is just a ZIP of WordprocessingML parts, so this builds a
  minimal, valid OOXML package with Erlang's `:zip` — no external binary,
  no library, nothing for an air-gapped install to configure. Word,
  LibreOffice and Pages all open it.

  The entry description is Markdown (issue #905), rendered through the
  shared `VutuvWeb.CV.MarkdownBlocks` floor (issue #920): one `<w:p>` per
  paragraph (line breaks as `<w:br/>`), list items as "•"/"1."-prefixed
  paragraphs (real Word lists would need a numbering part — not worth it
  for a description), inline markers stripped to their text.
  """

  use Gettext, backend: VutuvWeb.Gettext

  alias Vutuv.Phone
  alias VutuvWeb.CV.LieExport
  alias VutuvWeb.CV.MarkdownBlocks

  @word_ns "http://schemas.openxmlformats.org/wordprocessingml/2006/main"

  def render(cv) do
    cv = LieExport.prepare(cv)

    files = [
      {~c"[Content_Types].xml", content_types()},
      {~c"_rels/.rels", package_rels()},
      {~c"word/_rels/document.xml.rels", document_rels(cv)},
      {~c"word/styles.xml", styles()},
      {~c"word/document.xml", document(cv)}
    ]

    {:ok, {_name, binary}} = :zip.create(~c"cv.docx", files, [:memory])
    binary
  end

  defp content_types do
    """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
    <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
    <Default Extension="xml" ContentType="application/xml"/>
    <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
    <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
    </Types>
    """
  end

  defp package_rels do
    """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
    <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
    </Relationships>
    """
  end

  defp document_rels(cv) do
    links =
      cv
      |> contact_links()
      |> Enum.with_index(2)
      |> Enum.map_join("\n", fn {{target, _text}, index} ->
        hyperlink_rel("rId#{index}", target)
      end)

    """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
    <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
    #{links}
    </Relationships>
    """
  end

  defp hyperlink_rel(id, target) do
    ~s(<Relationship Id="#{id}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="#{esc(target)}" TargetMode="External"/>)
  end

  # Calibri 11pt base, a big bold Title, small-caps-ish slate Heading1 —
  # enough structure that restyling in Word means editing two styles.
  defp styles do
    """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <w:styles xmlns:w="#{@word_ns}">
    <w:docDefaults>
    <w:rPrDefault><w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri"/><w:sz w:val="22"/></w:rPr></w:rPrDefault>
    <w:pPrDefault><w:pPr><w:spacing w:after="120"/></w:pPr></w:pPrDefault>
    </w:docDefaults>
    <w:style w:type="paragraph" w:styleId="Title">
    <w:name w:val="Title"/>
    <w:pPr><w:spacing w:after="40"/></w:pPr>
    <w:rPr><w:b/><w:sz w:val="48"/></w:rPr>
    </w:style>
    <w:style w:type="paragraph" w:styleId="Heading1">
    <w:name w:val="heading 1"/>
    <w:pPr><w:spacing w:before="280" w:after="80"/></w:pPr>
    <w:rPr><w:b/><w:caps/><w:sz w:val="20"/><w:color w:val="475569"/></w:rPr>
    </w:style>
    </w:styles>
    """
  end

  defp document(cv) do
    body =
      [
        cv.name && paragraph(cv.name, style: "Title"),
        cv.headline && paragraph(MarkdownBlocks.plain(cv.headline)),
        contact(cv),
        address(cv),
        details(cv),
        Enum.map(cv.sections, &section/1),
        skills(cv.skills),
        qualifications(cv.qualifications),
        languages(cv.languages),
        publications(cv.publications),
        links(cv.links),
        social_media(cv.social_media)
      ]
      |> List.flatten()
      |> Enum.filter(& &1)
      |> Enum.join()

    """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <w:document xmlns:w="#{@word_ns}" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
    <w:body>
    #{body}
    <w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1417" w:right="1417" w:bottom="1417" w:left="1417"/></w:sectPr>
    </w:body>
    </w:document>
    """
  end

  defp contact(cv) do
    links = cv |> contact_links() |> Enum.with_index(2)

    if links != [] do
      separator = ~s(<w:r>#{muted_rpr()}<w:t xml:space="preserve"> | </w:t></w:r>)

      parts =
        Enum.map_join(links, separator, fn {{target, text}, index} ->
          hyperlink("rId#{index}", target, text)
        end)

      ~s(<w:p>#{parts}</w:p>)
    end
  end

  defp contact_links(cv) do
    emails = contact_values(cv, :emails, :email)
    phones = contact_values(cv, :phones, :phone)

    Enum.map(emails, &{"mailto:" <> &1, &1}) ++
      Enum.map(phones, &{"tel:" <> Phone.tel(&1), &1}) ++
      if(cv.profile_url, do: [{cv.profile_url, cv.profile_url}], else: [])
  end

  defp contact_values(cv, list_key, value_key) do
    values =
      case Map.get(cv, list_key) do
        list when is_list(list) -> Enum.map(list, & &1[:value])
        _ -> [Map.get(cv, value_key)]
      end

    values |> Enum.filter(&is_binary/1) |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
  end

  defp hyperlink(id, _target, text) do
    ~s(<w:hyperlink r:id="#{id}"><w:r>#{muted_rpr()}<w:t xml:space="preserve">#{esc(text)}</w:t></w:r></w:hyperlink>)
  end

  defp muted_rpr do
    ~s(<w:rPr><w:color w:val="64748B"/><w:sz w:val="20"/></w:rPr>)
  end

  defp address(cv) do
    case address_entries(cv) do
      [] -> nil
      entries -> paragraph(Enum.map_join(entries, " | ", &Enum.join(&1, ", ")), muted: true)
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

  defp details(cv) do
    line =
      [detail(gettext("Date of birth"), cv.birthdate)]
      |> Enum.filter(& &1)
      |> Enum.join(" | ")

    if line != "", do: paragraph(line, muted: true)
  end

  defp detail(_label, nil), do: nil
  defp detail(label, value), do: "#{label}: #{value}"

  defp section(%{heading: heading, entries: entries, listing_mode: mode})
       when mode in ["bullets", "inline", "comma"] do
    [paragraph(heading, style: "Heading1"), concise_section(mode, entries)]
  end

  defp section(%{heading: heading, entries: entries}) do
    [paragraph(heading, style: "Heading1") | Enum.map(entries, &entry/1)]
  end

  defp concise_section("bullets", entries) do
    Enum.map(entries, &paragraph("• " <> listing_label(&1, "bullets"), after: 40))
  end

  defp concise_section(mode, entries) do
    separator = if mode == "comma", do: ", ", else: " | "
    paragraph(Enum.map_join(entries, separator, &listing_label(&1, mode)))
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
    # The below-the-title line: the member's workplace choice (organization on
    # its own line under the title) or, for education, the faculty/school —
    # both bold like the role title.
    sub = sub_line(entry)

    role =
      case Map.get(entry, :role) do
        value when is_binary(value) and value != "" ->
          paragraph(value, bold: true, after: 20)

        _ ->
          nil
      end

    [
      role,
      sub && paragraph(sub, bold: true),
      entry.period && paragraph(entry.period, muted: true),
      entry.description && description_paragraphs(entry.description)
    ]
  end

  defp sub_line(entry) do
    value =
      if Map.get(entry, :workplace_below_title?),
        do: Map.get(entry, :organization),
        else: Map.get(entry, :faculty)

    if is_binary(value) and value != "", do: value, else: nil
  end

  defp description_paragraphs(markdown) do
    markdown
    |> MarkdownBlocks.blocks()
    |> Enum.map(fn
      {:p, text} -> paragraph(text)
      {:ul, items} -> Enum.map(items, &paragraph("• " <> &1, after: 40))
      {:ol, items} -> items |> Enum.with_index(1) |> Enum.map(&numbered_paragraph/1)
    end)
  end

  defp numbered_paragraph({item, index}), do: paragraph("#{index}. #{item}", after: 40)

  defp skills([]), do: nil

  defp skills(skills) do
    [
      paragraph(gettext("Tags"), style: "Heading1"),
      paragraph(Enum.map_join(skills, " | ", & &1.name))
    ]
  end

  defp qualifications([]), do: nil

  defp qualifications(qualifications) do
    [
      paragraph(gettext("Certificates & Licenses"), style: "Heading1"),
      paragraph(Enum.map_join(qualifications, " | ", & &1.label))
    ]
  end

  defp languages([]), do: nil

  defp languages(languages) do
    [
      paragraph(gettext("Languages"), style: "Heading1"),
      paragraph(Enum.map_join(languages, " | ", &"#{&1.name} (#{&1.fluency})"))
    ]
  end

  # One paragraph per publication: a citation is too long for a joined line.
  defp publications([]), do: nil

  defp publications(publications) do
    [
      paragraph(gettext("Publications"), style: "Heading1")
      | Enum.map(publications, &paragraph(&1.label))
    ]
  end

  defp links([]), do: nil

  defp links(links) do
    lines =
      for link <- links do
        text = if link.label, do: "#{link.label}: #{link.url}", else: link.url
        paragraph(text)
      end

    [paragraph(gettext("Links"), style: "Heading1") | lines]
  end

  defp social_media([]), do: nil

  defp social_media(accounts) do
    lines =
      for account <- accounts do
        paragraph("#{account[:network] || account.provider}: #{account.url || account.handle}")
      end

    [paragraph(gettext("Profiles"), style: "Heading1") | lines]
  end

  # One paragraph; newlines in the text become soft line breaks.
  defp paragraph(text, opts \\ []) do
    props =
      [
        opts[:style] && ~s(<w:pStyle w:val="#{opts[:style]}"/>),
        opts[:after] && ~s(<w:spacing w:after="#{opts[:after]}"/>)
      ]
      |> Enum.filter(& &1)
      |> Enum.join()

    p_props = if props == "", do: "", else: "<w:pPr>#{props}</w:pPr>"

    r_props =
      cond do
        opts[:muted] -> muted_rpr()
        opts[:bold] -> "<w:rPr><w:b/></w:rPr>"
        true -> ""
      end

    runs =
      text
      |> String.split(~r/\r?\n/)
      |> Enum.map_join("<w:br/>", fn line ->
        ~s(<w:t xml:space="preserve">#{esc(line)}</w:t>)
      end)

    "<w:p>#{p_props}<w:r>#{r_props}#{runs}</w:r></w:p>"
  end

  # The canonical XML text escape (also escapes " and ', harmless in element
  # text) — the one definition shared with the sitemap/feed/odt renderers.
  defp esc(text), do: VutuvWeb.Xml.escape(text)
end
