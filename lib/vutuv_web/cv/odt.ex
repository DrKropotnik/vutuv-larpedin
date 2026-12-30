defmodule VutuvWeb.CV.Odt do
  @moduledoc """
  The CV as an OpenDocument text (`.odt`) — the vendor-neutral editable
  alternative to `.docx` (LibreOffice, OpenOffice; Word opens it too).

  Like the Docx renderer this builds the ZIP package by hand with Erlang's
  `:zip`: per the ODF spec the uncompressed `mimetype` file leads the
  archive (only the `.xml` parts are deflated), which is what lets file
  managers sniff the type from the first bytes.

  The entry description is Markdown (issue #905), rendered through the
  shared `VutuvWeb.CV.MarkdownBlocks` floor like the Docx (issue #920):
  one paragraph per block, list items as "•"/"1."-prefixed paragraphs,
  inline markers stripped to their text.
  """

  use Gettext, backend: VutuvWeb.Gettext

  alias Vutuv.Phone
  alias VutuvWeb.CV.LieExport
  alias VutuvWeb.CV.MarkdownBlocks

  @mimetype "application/vnd.oasis.opendocument.text"

  def render(cv) do
    cv = LieExport.prepare(cv)

    files = [
      {~c"mimetype", @mimetype},
      {~c"META-INF/manifest.xml", manifest()},
      {~c"styles.xml", styles()},
      {~c"content.xml", content(cv)}
    ]

    {:ok, {_name, binary}} =
      :zip.create(~c"cv.odt", files, [:memory, {:compress, [~c".xml"]}])

    binary
  end

  defp manifest do
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0" manifest:version="1.2">
    <manifest:file-entry manifest:full-path="/" manifest:media-type="#{@mimetype}"/>
    <manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/>
    <manifest:file-entry manifest:full-path="styles.xml" manifest:media-type="text/xml"/>
    </manifest:manifest>
    """
  end

  defp styles do
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <office:document-styles xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" office:version="1.2">
    <office:styles/>
    </office:document-styles>
    """
  end

  defp content(cv) do
    body =
      [
        cv.name && p(cv.name, "CVTitle"),
        cv.headline && p(MarkdownBlocks.plain(cv.headline), "CVHeadline"),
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
    <?xml version="1.0" encoding="UTF-8"?>
    <office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0" xmlns:xlink="http://www.w3.org/1999/xlink" office:version="1.2">
    <office:automatic-styles>
    <style:style style:name="CVTitle" style:family="paragraph"><style:text-properties fo:font-size="22pt" fo:font-weight="bold"/></style:style>
    <style:style style:name="CVHeadline" style:family="paragraph"><style:text-properties fo:font-size="12pt" fo:color="#334155"/></style:style>
    <style:style style:name="CVHeading" style:family="paragraph"><style:paragraph-properties fo:margin-top="6mm" fo:margin-bottom="2mm"/><style:text-properties fo:font-size="10pt" fo:font-weight="bold" fo:color="#475569"/></style:style>
    <style:style style:name="CVMuted" style:family="paragraph"><style:text-properties fo:font-size="10pt" fo:color="#64748b"/></style:style>
    <style:style style:name="CVBold" style:family="text"><style:text-properties fo:font-weight="bold"/></style:style>
    </office:automatic-styles>
    <office:body>
    <office:text>
    #{body}
    </office:text>
    </office:body>
    </office:document-content>
    """
  end

  defp contact(cv) do
    parts =
      Enum.flat_map(contact_values(cv, :emails, :email), fn email ->
        [link("mailto:" <> email, email)]
      end) ++
        Enum.flat_map(contact_values(cv, :phones, :phone), fn phone ->
          [link("tel:" <> Phone.tel(phone), phone)]
        end) ++
        if(cv.profile_url, do: [link(cv.profile_url, cv.profile_url)], else: [])

    if parts != [],
      do: ~s(<text:p text:style-name="CVMuted">#{Enum.join(parts, " | ")}</text:p>)
  end

  defp contact_values(cv, list_key, value_key) do
    values =
      case Map.get(cv, list_key) do
        list when is_list(list) -> Enum.map(list, & &1[:value])
        _ -> [Map.get(cv, value_key)]
      end

    values |> Enum.filter(&is_binary/1) |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
  end

  defp link(href, text), do: ~s(<text:a xlink:href="#{esc(href)}">#{esc(text)}</text:a>)

  defp address(cv) do
    case address_entries(cv) do
      [] -> nil
      entries -> p(Enum.map_join(entries, " | ", &Enum.join(&1, ", ")), "CVMuted")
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

    if line != "", do: p(line, "CVMuted")
  end

  defp detail(_label, nil), do: nil
  defp detail(label, value), do: "#{label}: #{value}"

  defp section(%{heading: heading, entries: entries, listing_mode: mode})
       when mode in ["bullets", "inline", "comma"] do
    [heading(heading), concise_section(mode, entries)]
  end

  defp section(%{heading: heading, entries: entries}) do
    [heading(heading) | Enum.map(entries, &entry/1)]
  end

  defp concise_section("bullets", entries) do
    Enum.map(entries, &p("• " <> listing_label(&1, "bullets")))
  end

  defp concise_section(mode, entries) do
    separator = if mode == "comma", do: ", ", else: " | "
    p(Enum.map_join(entries, separator, &listing_label(&1, mode)))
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
    role_p =
      case Map.get(entry, :role) do
        role when is_binary(role) and role != "" ->
          ~s(<text:p><text:span text:style-name="CVBold">#{esc(role)}</text:span></text:p>)

        _ ->
          nil
      end

    # The below-the-title line: the member's workplace choice (organization on
    # its own line under the title) or, for education, the faculty/school —
    # both bold like the role title.
    sub = sub_line(entry)

    [
      role_p,
      sub && bold_p(sub),
      entry.period && p(entry.period, "CVMuted"),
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
      {:p, text} -> p(text)
      {:ul, items} -> Enum.map(items, &p("• " <> &1))
      {:ol, items} -> items |> Enum.with_index(1) |> Enum.map(&numbered_paragraph/1)
    end)
  end

  defp numbered_paragraph({item, index}), do: p("#{index}. #{item}")

  defp skills([]), do: nil
  defp skills(skills), do: [heading(gettext("Tags")), p(Enum.map_join(skills, " | ", & &1.name))]

  defp qualifications([]), do: nil

  defp qualifications(qualifications) do
    [
      heading(gettext("Certificates & Licenses")),
      p(Enum.map_join(qualifications, " | ", & &1.label))
    ]
  end

  defp languages([]), do: nil

  defp languages(languages) do
    [
      heading(gettext("Languages")),
      p(Enum.map_join(languages, " | ", &"#{&1.name} (#{&1.fluency})"))
    ]
  end

  # One paragraph per publication: a citation is too long for a joined line.
  defp publications([]), do: nil

  defp publications(publications) do
    [heading(gettext("Publications")) | Enum.map(publications, &p(&1.label))]
  end

  defp links([]), do: nil

  defp links(links) do
    lines =
      for link <- links do
        p(if(link.label, do: "#{link.label}: #{link.url}", else: link.url))
      end

    [heading(gettext("Links")) | lines]
  end

  defp social_media([]), do: nil

  defp social_media(accounts) do
    lines =
      for account <- accounts,
          do: p("#{account[:network] || account.provider}: #{account.url || account.handle}")

    [heading(gettext("Profiles")) | lines]
  end

  defp heading(text) do
    ~s(<text:h text:style-name="CVHeading" text:outline-level="1">#{esc(text)}</text:h>)
  end

  defp bold_p(text) do
    ~s(<text:p><text:span text:style-name="CVBold">#{esc(text)}</text:span></text:p>)
  end

  defp p(text, style \\ nil) do
    body =
      text
      |> String.split(~r/\r?\n/)
      |> Enum.map_join("<text:line-break/>", &esc/1)

    style_attr = if style, do: ~s( text:style-name="#{style}"), else: ""
    "<text:p#{style_attr}>#{body}</text:p>"
  end

  # The canonical XML text escape (also escapes " and ', harmless in element
  # text) — the one definition shared with the sitemap/feed/docx renderers.
  defp esc(text), do: VutuvWeb.Xml.escape(text)
end
