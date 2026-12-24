defmodule VutuvWeb.CV.Latex do
  @moduledoc """
  The CV as LaTeX source (`.tex`) — for members who typeset their
  applications themselves and want full control over the layout, and the
  source the PDF download compiles (phase 5b, Tectonic).

  The layout follows the bundled JSON Resume *professional* theme: a centred
  masthead (name, headline, contact lines), compact section headings with a
  rule underneath, and entries whose dates sit right-aligned with consistent
  wrapping (the title wraps onto its own lines and the date moves below, flush
  right, when the two cannot share a line).

  Every section heading is also registered as a PDF outline entry through
  `\\pdfbookmark`, so viewers list the CV sections in the document-outline
  property instead of treating the PDF as one flat page.

  Encoding: every special character is turned into an explicit LaTeX command
  (`\\"{a}`, `\\ss{}`, `\\textendash{}`, `\\textperiodcentered{}`, ...), so
  the same source renders identically under XeTeX and pdfLaTeX instead of
  depending on an input-encoding table. Precomposed Latin letters are
  decomposed with NFD and rebuilt from LaTeX accent commands; the remaining
  ASCII TeX specials, typographic punctuation, currency/legal symbols and
  non-decomposing letters have their own entries. Characters outside the map
  (emoji, CJK, Greek, Cyrillic) pass through as UTF-8 for the XeTeX/fontspec
  preamble.

  URLs are percent-encoded where a raw character would break `\\\\url{}`. The
  entry description is Markdown (issue #905), rendered through the shared
  `VutuvWeb.CV.MarkdownBlocks` floor (issue #920): paragraphs with line
  breaks, real itemize/enumerate lists, inline markers stripped to text.
  """

  use Gettext, backend: VutuvWeb.Gettext

  alias Vutuv.Phone
  alias VutuvWeb.CV.LieExport
  alias VutuvWeb.CV.MarkdownBlocks

  # The separator between contact items and inline tag lists — the same
  # middle dot the JSON Resume professional theme uses.
  @dot "\\textperiodcentered{}"

  def render(cv) do
    cv = LieExport.prepare(cv)

    """
    % #{esc(title(cv))}
    \\documentclass[11pt,a4paper]{article}
    \\usepackage{iftex}
    \\ifXeTeX
      \\usepackage{fontspec}
      \\setmainfont{lmroman10-regular.otf}[BoldFont=lmroman10-bold.otf,ItalicFont=lmroman10-italic.otf,BoldItalicFont=lmroman10-bolditalic.otf]
    \\else
      \\usepackage[T1]{fontenc}
      \\usepackage[utf8]{inputenc}
    \\fi
    \\usepackage{textcomp}
    \\usepackage[margin=22mm]{geometry}
    \\usepackage{xcolor}
    \\usepackage[hidelinks]{hyperref}
    \\definecolor{cvmuted}{HTML}{64748B}
    \\pagestyle{empty}
    \\setlength{\\parindent}{0pt}
    \\raggedright
    \\hyphenpenalty=1000
    \\exhyphenpenalty=1000
    \\newcounter{cvsection}
    \\newcounter{cventry}
    \\newcommand{\\cvsection}[2]{%
      \\par\\vspace{10pt}%
      \\stepcounter{cvsection}%
      \\setcounter{cventry}{0}%
      \\pdfbookmark[1]{#2}{cvsection.\\arabic{cvsection}}%
      {\\Large\\bfseries #1}\\par
      \\vspace{1pt}\\hrule height 0.4pt\\vspace{5pt}}
    \\newcommand{\\cventry}[2]{%
      \\stepcounter{cventry}%
      \\pdfbookmark[2]{#2}{cvsection.\\arabic{cvsection}.entry.\\arabic{cventry}}%
      #1}
    \\begin{document}

    #{masthead(cv)}
    #{Enum.map_join(cv.sections, "\n", &section/1)}
    #{skills(cv.skills)}
    #{qualifications(cv.qualifications)}
    #{languages(cv.languages)}
    #{publications(cv.publications)}
    #{links(cv.links)}
    #{social_media(cv.social_media)}
    \\end{document}
    """
  end

  @doc """
  Escapes a value for LaTeX text mode.

  Maps the ten ASCII TeX specials, straight/typographic quotes, dashes,
  ellipsis, common symbols and non-decomposing letters to explicit LaTeX
  commands, and rebuilds accented Latin letters from NFD base letters plus
  LaTeX accent macros. Unknown characters pass through untouched (rendered by
  the fontspec/XeTeX preamble).
  """
  def escape(text) when is_binary(text) do
    text
    |> nfd()
    |> String.graphemes()
    |> Enum.map_join(&escape_grapheme/1)
  end

  defp title(%{name: nil}), do: gettext("CV")
  defp title(%{name: name}), do: "#{gettext("CV")}: #{name}"

  # The centred masthead: the name, the headline (plain text, Markdown
  # flattened), then one line for email/phone/profile link, one for the
  # address and one for the date of birth — each only when it has content.
  defp masthead(cv) do
    lines =
      [
        if(cv.name, do: "{\\LARGE\\bfseries #{esc(cv.name)}}"),
        headline(cv),
        contact_line(cv),
        address(cv),
        birthdate(cv)
      ]
      |> Enum.reject(&(&1 in [nil, ""]))

    if lines == [],
      do: "",
      else: "\\begin{center}\n#{Enum.join(lines, " \\\\[2pt]\n")}\n\\end{center}\n"
  end

  defp headline(%{headline: nil}), do: nil

  defp headline(%{headline: headline}),
    do: "{\\small #{esc(MarkdownBlocks.plain(headline))}}"

  defp contact_line(cv) do
    email_part = if cv.email, do: [href("mailto:#{cv.email}", esc(cv.email))], else: []
    phone_part = if cv.phone, do: [href("tel:#{Phone.tel(cv.phone)}", esc(cv.phone))], else: []
    url_part = if cv.profile_url, do: ["\\url{#{url(cv.profile_url)}}"], else: []

    parts = email_part ++ phone_part ++ url_part

    if parts == [],
      do: nil,
      else: "{\\small #{Enum.join(parts, " #{@dot} ")}}"
  end

  defp href(target, text), do: "\\href{#{url(target)}}{#{text}}"

  defp address(%{address_lines: []}), do: nil

  defp address(cv),
    do: "{\\small #{Enum.map_join(cv.address_lines, ", ", &esc/1)}}"

  defp birthdate(cv) do
    if cv.birthdate,
      do: "{\\small #{esc(gettext("Date of birth"))}: #{esc(cv.birthdate)}}",
      else: nil
  end

  # Each section carries both the formatted display heading (first argument)
  # and a bookmark-safe plain version (second argument) for the PDF outline.
  defp cvsection(title, body) do
    guarded = if body == "", do: "", else: "\n\\nopagebreak\n#{body}"
    "\\cvsection{#{esc(title)}}{#{bookmark(title)}}#{guarded}"
  end

  defp section(%{heading: heading, entries: entries}) do
    body = Enum.map_join(entries, "\n\\medskip\n\n", &entry/1)
    cvsection(heading, body)
  end

  # Date on the right; `\nobreak\hfill\mbox{...}` keeps the date together and
  # lets it drop to the right of the next line when it cannot share one with
  # the title — the professional theme's flex-wrap. Each entry is also a
  # level-2 PDF outline bookmark under its section, and `\nopagebreak` keeps
  # every parent (section, entry, list block) together with its first child.
  defp entry(entry) do
    role = esc(entry.role)

    dates =
      if entry.period do
        period =
          entry.period
          |> esc()
          |> String.replace(" - ", " \\textendash{} ")

        "\\nobreak\\hfill\\mbox{\\small #{period}}"
      else
        ""
      end

    faculty =
      case Map.get(entry, :faculty) do
        value when is_binary(value) and value != "" ->
          "\n\\nopagebreak\n{\\small\\color{cvmuted} #{esc(value)}}\\par"

        _ ->
          ""
      end

    description =
      if entry.description,
        do: "\n\\nopagebreak\n#{description_blocks(entry.description)}",
        else: ""

    lead = "\\textbf{#{role}}#{dates}\\par"
    "\\cventry{#{lead}}{#{bookmark(entry.role)}}#{faculty}#{description}\n"
  end

  # The description Markdown as LaTeX blocks: paragraphs keep their line
  # breaks (`\\`), lists become itemize/enumerate. The extracted plain text
  # goes through the same `esc/1` as every other user value.
  defp description_blocks(markdown) do
    markdown
    |> MarkdownBlocks.blocks()
    |> Enum.map_join("\n\n", &latex_block/1)
  end

  defp latex_block({:p, text}), do: multiline(text)

  defp latex_block({:ul, items}) do
    "\\begin{itemize}\n\\nopagebreak\n#{Enum.map_join(items, "\n", &"\\item #{multiline(&1)}")}\n\\end{itemize}"
  end

  defp latex_block({:ol, items}) do
    "\\begin{enumerate}\n\\nopagebreak\n#{Enum.map_join(items, "\n", &"\\item #{multiline(&1)}")}\n\\end{enumerate}"
  end

  defp multiline(text), do: text |> esc() |> String.replace("\n", " \\\\\n")

  defp skills([]), do: ""

  defp skills(skills) do
    cvsection(gettext("Tags"), inline_tags(Enum.map(skills, & &1.name)))
  end

  defp inline_tags(items), do: Enum.map_join(items, " #{@dot} ", &esc/1)

  defp qualifications([]), do: ""

  defp qualifications(qualifications) do
    cvsection(
      gettext("Certificates & Licenses"),
      inline_tags(Enum.map(qualifications, & &1.label))
    )
  end

  defp languages([]), do: ""

  defp languages(languages) do
    cvsection(
      gettext("Languages"),
      inline_tags(
        Enum.map(languages, fn language -> "#{language.name} (#{language.fluency})" end)
      )
    )
  end

  # One item per publication: a citation is too long for a bullet-joined line.
  defp publications([]), do: ""

  defp publications(publications) do
    body = """
    \\begin{itemize}
    #{Enum.map_join(publications, "\n", fn publication -> "\\item " <> esc(publication.label) end)}
    \\end{itemize}
    """

    cvsection(gettext("Publications"), body)
  end

  defp links([]), do: ""

  defp links(links) do
    items =
      Enum.map_join(links, "\n\n", fn link ->
        label = if link.label, do: "#{esc(link.label)}: ", else: ""
        "#{label}\\url{#{url(link.url)}}"
      end)

    cvsection(gettext("Links"), items)
  end

  defp social_media([]), do: ""

  defp social_media(accounts) do
    items =
      Enum.map_join(accounts, "\n\n", fn account ->
        target = if account.url, do: "\\url{#{url(account.url)}}", else: esc(account.handle)
        "#{esc(account[:network] || account.provider)}: #{target}"
      end)

    cvsection(gettext("Profiles"), items)
  end

  # Explicit replacements for characters a TeX engine would treat specially or
  # an input-encoding table would mangle. Binary keys are UTF-8 graphemes.
  @escapes %{
    # The ten ASCII TeX syntax specials.
    "\\" => "\\textbackslash{}",
    "{" => "\\{",
    "}" => "\\}",
    "$" => "\\$",
    "&" => "\\&",
    "#" => "\\#",
    "^" => "\\textasciicircum{}",
    "_" => "\\_",
    "%" => "\\%",
    "~" => "\\textasciitilde{}",
    # ASCII quotes and comparison/bar characters kept literal.
    "'" => "\\textquotesingle{}",
    "\"" => "\\textquotedbl{}",
    "`" => "\\textasciigrave{}",
    "<" => "\\textless{}",
    ">" => "\\textgreater{}",
    "|" => "\\textbar{}",
    # Dashes, dots and bullets.
    "‐" => "-",
    "‑" => "\\mbox{-}",
    "‒" => "\\textendash{}",
    "–" => "\\textendash{}",
    "—" => "\\textemdash{}",
    "―" => "\\textemdash{}",
    "…" => "\\textellipsis{}",
    "·" => "\\textperiodcentered{}",
    "•" => "\\textbullet{}",
    "‣" => "\\textbullet{}",
    "∙" => "\\textperiodcentered{}",
    "⁃" => "\\textbullet{}",
    # Typographic quote marks.
    "‘" => "\\textquoteleft{}",
    "’" => "\\textquoteright{}",
    "‚" => "\\quotesinglbase{}",
    "‛" => "\\textquoteleft{}",
    "“" => "\\textquotedblleft{}",
    "”" => "\\textquotedblright{}",
    "„" => "\\quotedblbase{}",
    "‟" => "\\textquotedblright{}",
    "«" => "\\guillemotleft{}",
    "»" => "\\guillemotright{}",
    "‹" => "\\guilsinglleft{}",
    "›" => "\\guilsinglright{}",
    # Punctuation, legal and currency symbols.
    "¡" => "\\textexclamdown{}",
    "¿" => "\\textquestiondown{}",
    "§" => "\\textsection{}",
    "¶" => "\\textparagraph{}",
    "†" => "\\textdagger{}",
    "‡" => "\\textdaggerdbl{}",
    "©" => "\\textcopyright{}",
    "®" => "\\textregistered{}",
    "™" => "\\texttrademark{}",
    "°" => "\\textdegree{}",
    "‰" => "\\textperthousand{}",
    "¤" => "\\textcurrency{}",
    "€" => "\\texteuro{}",
    "£" => "\\pounds{}",
    "¢" => "\\textcent{}",
    "¥" => "\\textyen{}",
    "±" => "\\textpm{}",
    "×" => "\\texttimes{}",
    "÷" => "\\textdiv{}",
    "−" => "\\textminus{}",
    "µ" => "\\textmu{}",
    "¬" => "\\textlnot{}",
    "ª" => "\\textordfeminine{}",
    "º" => "\\textordmasculine{}",
    "ƒ" => "\\textflorin{}",
    "½" => "\\textonehalf{}",
    "¼" => "\\textonequarter{}",
    "¾" => "\\textthreequarters{}",
    "¹" => "\\textonesuperior{}",
    "²" => "\\texttwosuperior{}",
    "³" => "\\textthreesuperior{}",
    "′" => "\\ensuremath{\\prime}",
    "″" => "\\ensuremath{\\prime\\prime}",
    # Ligatures.
    "ﬀ" => "ff",
    "ﬁ" => "fi",
    "ﬂ" => "fl",
    "ﬃ" => "ffi",
    "ﬄ" => "ffl",
    "ﬅ" => "st",
    "ﬆ" => "st",
    # Whitespace specials.
    "\u00A0" => "~",
    "\u00AD" => "\\-",
    "\u2002" => "\\enspace{}",
    "\u2003" => "\\quad{}",
    "\u2004" => "\\;",
    "\u2005" => "\\:",
    "\u2006" => "\\,",
    "\u2009" => "\\,",
    "\u200A" => "\\,",
    "\t" => " ",
    # Letters that NFD does not decompose.
    "ß" => "\\ss{}",
    "ẞ" => "SS",
    "æ" => "\\ae{}",
    "Æ" => "\\AE{}",
    "œ" => "\\oe{}",
    "Œ" => "\\OE{}",
    "ø" => "\\o{}",
    "Ø" => "\\O{}",
    "ł" => "\\l{}",
    "Ł" => "\\L{}",
    "đ" => "\\dj{}",
    "Đ" => "\\DJ{}",
    "ð" => "\\dh{}",
    "Ð" => "\\DH{}",
    "þ" => "\\th{}",
    "Þ" => "\\TH{}",
    "ı" => "\\i{}",
    "ȷ" => "\\j{}",
    # Common arrows and math symbols.
    "→" => "\\ensuremath{\\rightarrow}",
    "←" => "\\ensuremath{\\leftarrow}",
    "↔" => "\\ensuremath{\\leftrightarrow}",
    "⇒" => "\\ensuremath{\\Rightarrow}",
    "≤" => "\\ensuremath{\\leq}",
    "≥" => "\\ensuremath{\\geq}",
    "≠" => "\\ensuremath{\\neq}",
    "≈" => "\\ensuremath{\\approx}",
    "∞" => "\\ensuremath{\\infty}",
    "√" => "\\ensuremath{\\surd}",
    "∑" => "\\ensuremath{\\sum}",
    "∏" => "\\ensuremath{\\prod}",
    "∂" => "\\ensuremath{\\partial}",
    "∈" => "\\ensuremath{\\in}"
  }

  # Combining marks (Unicode NFD) and their LaTeX accent commands.
  @accents %{
    0x0300 => "\\`",
    0x0301 => "\\'",
    0x0302 => "\\^",
    0x0303 => "\\~",
    0x0304 => "\\=",
    0x0306 => "\\u",
    0x0307 => "\\.",
    0x0308 => "\\\"",
    0x030A => "\\r",
    0x030B => "\\H",
    0x030C => "\\v",
    0x0323 => "\\d",
    0x0327 => "\\c",
    0x0328 => "\\k",
    0x0331 => "\\b"
  }

  defp nfd(text) do
    case :unicode.characters_to_nfd_binary(text) do
      binary when is_binary(binary) -> binary
      _ -> text
    end
  end

  defp escape_grapheme(grapheme) do
    case String.to_charlist(grapheme) do
      [base | marks] when marks != [] -> accented(base, marks, grapheme)
      _ -> Map.get(@escapes, grapheme, grapheme)
    end
  end

  # A base letter plus one or more combining marks becomes nested LaTeX accent
  # commands (`\'{e}`, `\r{u}`, ...). Anything outside the Latin-accent table
  # stays raw so emoji/other scripts are not mangled.
  defp accented(base, marks, original) do
    case ascii_letter?(base) && map_accents(marks, []) do
      {:ok, accents} -> apply_accents(accents, base_tex(base))
      _ -> original
    end
  end

  defp apply_accents(accents, base) do
    Enum.reduce(accents, base, fn accent, inner -> "#{accent}{#{inner}}" end)
  end

  defp ascii_letter?(base), do: base in ?a..?z or base in ?A..?Z

  # Accents on dotted i/j use the dotless base, the classic LaTeX form.
  defp base_tex(?i), do: "\\i"
  defp base_tex(?j), do: "\\j"
  defp base_tex(base), do: <<base::utf8>>

  defp map_accents([], acc), do: {:ok, acc}

  defp map_accents([mark | rest], acc) do
    case Map.fetch(@accents, mark) do
      {:ok, accent} -> map_accents(rest, [accent | acc])
      :error -> :error
    end
  end

  # The PDF outline string stays human-readable: TeX syntax is escaped, while
  # accented letters and typographic punctuation stay as UTF-8 (hyperref writes
  # them into the PDF as UTF-16).
  @bookmark_escapes %{
    "\\" => "\\textbackslash{}",
    "{" => "\\{",
    "}" => "\\}",
    "$" => "\\$",
    "&" => "\\&",
    "#" => "\\#",
    "^" => "\\textasciicircum{}",
    "_" => "\\_",
    "%" => "\\%",
    "~" => "\\textasciitilde{}"
  }

  defp bookmark(text) do
    text
    |> String.graphemes()
    |> Enum.map_join(&Map.get(@bookmark_escapes, &1, &1))
  end

  defp esc(text), do: escape(text)

  # Inside \\url{} most characters are safe verbatim; the ones that are not
  # (braces end the group, a backslash starts a command, spaces vanish) are
  # percent-encoded, which keeps the URL a valid URL.
  defp url(url) do
    url
    |> String.replace("%", "%25")
    |> String.replace("\\", "%5C")
    |> String.replace("{", "%7B")
    |> String.replace("}", "%7D")
    |> String.replace("#", "%23")
    |> String.replace(" ", "%20")
  end
end
