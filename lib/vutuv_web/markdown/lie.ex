defmodule VutuvWeb.Markdown.Lie do
  @moduledoc """
  The "marked as exaggeration" span (phase 4g), in every syntax a member may
  write:

      Ein Satz mit !!übertriebenen Angaben!!.

      Ein Satz mit <lie>übertriebenen Angaben</lie>.

      Ein Satz mit <larp>„10x Developer“</larp>.

  `!!…!!` and `<lie>…</lie>` are the same mark under two spellings; `<larp>…</larp>`
  is the same span with the playful LarpedIn flavour (it carries an extra class
  whose hover reveals the word "larp", see `assets/css/components.css`).

  All three normalize to **one** internal representation before the Markdown
  pipeline runs, so every renderer downstream sees a single concept:

    * **editor / preview / site** (`VutuvWeb.Markdown.render/1` and everything
      it serves) renders the span visibly marked — a dotted-underline span
      whose title says it is an exaggeration and that downloads are clean.
    * **exports** — the CV renderers (HTML, LaTeX, Word, OpenDocument, JSON
      Resume) — render the plain text with no mark (`lie: :strip`, or `strip/1`
      for the pipelines that never touch HTML).

  A member's preference can change either surface (phase 4g iv):
  `VutuvWeb.LieVisibility` resolves `:mark`, `:strip` or `:hide` per surface.
  `:hide` withholds the span **and its text**; it is a source rewrite
  (`hide/1`), so it cannot leak through a renderer that only ever sees text.

  **Why markers and not Earmark markup.** `HtmlSanitizeEx.markdown_html/1`,
  which every user-written body must pass, allows `class` on `<code>` only and
  `id` on no tag, so any element or attribute Earmark could emit for this would
  be stripped — the same dead end `VutuvWeb.Markdown.Footnotes` documents. So
  this module swaps the syntax for unguessable plain-text markers *before*
  rendering (a per-render nonce makes one unguessable, exactly as the footnotes
  and inline-image markers do) and builds the real markup from known-safe parts
  *after* sanitizing. `strip/1` and `hide/1` are the same rewrite for the
  renderers that emit source or plain text.

  **The rules, all deliberately strict:**

    * One line only. A span that swallowed a paragraph break would mark half a
      description, so no span crosses a newline.
    * The markers are the delimiters: a span's content may not contain `!!`,
      `<lie>` or `</lie>` (nor the `<larp>` pair), so the innermost span always
      converts first and nesting (`!!<lie>text</lie>!!`) marks the whole span
      once.
    * No space just inside a delimiter: `!! text !!` is prose, not a mark.
    * Code is sample text: a span inside a fenced block or an inline code span
      is left alone (`VutuvWeb.Markdown.split_code_regions/1`).
    * Half-typed syntax stays exactly as typed. An unclosed `<lie>` is escaped
      like any other raw HTML and shows as text; nothing a member wrote
      disappears silently.
    * A span longer than 500 characters stays literal — a mark that wide is a
      formatting accident, and the bound keeps the scan linear on a 20,000
      character body.

  There is deliberately **no cap on the number of spans**: unlike footnotes
  they append no apparatus to the body, so the work is one linear scan of text
  the body length already bounds.
  """

  use Gettext, backend: VutuvWeb.Gettext

  alias VutuvWeb.Markdown

  # One line, no delimiter inside, at most 500 characters.
  @inner "(?:(?!!!)(?!</?(?:lie|larp)>)[^\\n]){1,500}"

  @pattern Regex.compile!(
             "!!(?![ \\t])(?<bang>#{@inner})(?<![ \\t])!!|<(?<flavor>lie|larp)>(?![ \\t])(?<inner>#{@inner})(?<![ \\t])</\\k<flavor>>",
             "i"
           )

  # Cheap guard: a body with none of the three openers skips every pass below.
  @sigil Regex.compile!("!!|<(?:lie|larp)", "i")

  # Each pass converts the spans whose content holds no other span, so nesting
  # resolves inward-out. Bounded: a body of nothing but delimiters would
  # otherwise keep the passes going, and whatever is left stays as typed.
  @max_passes 8

  @doc """
  Rewrites every lie syntax into markers, ready for the Markdown pipeline.

  Returns `{prepared_source, state}`; `state` is `nil` when the body carries no
  span, in which case the source comes back unchanged and `expand/3` is a
  no-op. Hand `state` to `expand/3` once the pipeline has rendered and
  sanitized the result.
  """
  def prepare(text) when is_binary(text) do
    if Regex.match?(@sigil, text) do
      nonce = Markdown.marker_nonce()
      prepared = rewrite(text, nonce)

      if prepared == text, do: {text, nil}, else: {prepared, %{nonce: nonce}}
    else
      {text, nil}
    end
  end

  def prepare(text), do: {text, nil}

  @doc """
  Builds the marked span out of the markers `prepare/1` left behind.

  `mode` is `:mark` (the site: a visibly marked span), `:strip` (an export: the
  plain text) or `:hide` (the span and its text are withheld). Runs on
  **sanitized** HTML, so everything it emits is either a literal of ours or
  output the scrubber already cleared. A marker that somehow survived without
  its partner — a preview truncation cutting a span in half, say — degrades to
  plain text rather than leaking the marker (and is dropped in `:hide`).
  """
  def expand(html, nil, _mode), do: html

  def expand(html, %{nonce: nonce}, mode) do
    html
    |> split_markers(nonce)
    |> build([], [], nonce, mode)
    |> Enum.reverse()
    |> Enum.join()
  end

  @doc """
  Removes every syntax's markers and keeps their text — for the renderers that
  emit source or plain text instead of HTML (LaTeX, Word, OpenDocument, JSON
  Resume, the agent documents). Code regions are left alone, like `prepare/1`.
  """
  def strip(text) when is_binary(text) do
    if Regex.match?(@sigil, text) do
      text
      |> Markdown.split_code_regions()
      |> Enum.map_join("", fn
        {:text, chunk} -> strip_spans(chunk)
        {:code, code} -> code
      end)
    else
      text
    end
  end

  def strip(text), do: text

  @doc """
  Removes every syntax's markers **and their text** — the `:hide` preference.
  A source rewrite rather than a rendering mode, so a renderer that only ever
  sees text cannot leak a hidden span. Code regions are left alone, and
  half-typed syntax (which `prepare/1` never marks) stays exactly as typed.
  """
  def hide(text) when is_binary(text) do
    {prepared, state} = prepare(text)
    expand(prepared, state, :hide)
  end

  def hide(text), do: text

  @doc """
  The source-level export rewrite for `mode`: `:hide` drops the span and its
  text, anything else keeps the text without the mark.
  """
  def export(text, :hide), do: hide(text)
  def export(text, _mode), do: strip(text)

  defp strip_spans(chunk), do: strip_passes(chunk, @max_passes)

  defp strip_passes(chunk, 0), do: chunk

  defp strip_passes(chunk, passes_left) do
    stripped =
      Regex.replace(@pattern, chunk, fn whole, bang, _flavor, inner ->
        case bang <> inner do
          "" -> whole
          content -> content
        end
      end)

    if stripped == chunk, do: chunk, else: strip_passes(stripped, passes_left - 1)
  end

  ## Source rewriting

  defp rewrite(text, nonce) do
    text
    |> Markdown.split_code_regions()
    |> Enum.map_join("", fn
      {:text, chunk} -> mark_spans(chunk, nonce, @max_passes)
      {:code, code} -> code
    end)
  end

  defp mark_spans(chunk, _nonce, 0), do: chunk

  defp mark_spans(chunk, nonce, passes_left) do
    marked =
      Regex.replace(@pattern, chunk, fn whole, bang, flavor, inner ->
        mark_replacement(whole, bang, flavor, inner, nonce, passes_left)
      end)

    if marked == chunk, do: chunk, else: mark_spans(marked, nonce, passes_left - 1)
  end

  # One `@pattern` match: either left verbatim (a bare delimiter with no
  # content) or rewritten into a wrapped span.
  defp mark_replacement(whole, bang, flavor, inner, nonce, passes_left) do
    case span_content(bang, flavor, inner) do
      nil -> whole
      {content, kind} -> wrap_span(content, kind, nonce, passes_left)
    end
  end

  defp span_content(bang, flavor, inner) do
    cond do
      bang != "" -> {bang, :lie}
      flavor != "" -> {inner, if(String.downcase(flavor) == "larp", do: :larp, else: :lie)}
      true -> nil
    end
  end

  # The content is rewritten too, so a nested span's own syntax becomes
  # markers of this representation rather than staying as markup — and the
  # inner markers are then dropped so the outer span is the one mark around
  # the whole text, keeping its larp flavour if any inner span carried one.
  defp wrap_span(content, kind, nonce, passes_left) do
    nested = mark_spans(content, nonce, passes_left)

    kind =
      if kind == :lie and String.contains?(nested, open_marker(nonce, :larp)),
        do: :larp,
        else: kind

    open_marker(nonce, kind) <>
      remove_markers(nested, nonce) <>
      close_marker(nonce, kind)
  end

  defp remove_markers(text, nonce) do
    Enum.reduce(
      [
        open_marker(nonce, :lie),
        close_marker(nonce, :lie),
        open_marker(nonce, :larp),
        close_marker(nonce, :larp)
      ],
      text,
      &String.replace(&2, &1, "")
    )
  end

  ## Markers

  # Plain alphanumeric runs: Markdown leaves them alone, the scrubber has no
  # reason to touch them, and the nonce makes one unguessable, so an author
  # cannot type a marker that collides with a real one. The flavour (`LIE` /
  # `LARP`) rides in the marker so a `<larp>` span keeps its own look.
  defp open_marker(nonce, :lie), do: "VUTUVLIEO#{nonce}"
  defp open_marker(nonce, :larp), do: "VUTUVLARPO#{nonce}"
  defp close_marker(nonce, :lie), do: "VUTUVLIEC#{nonce}"
  defp close_marker(nonce, :larp), do: "VUTUVLARPC#{nonce}"

  defp split_markers(html, nonce) do
    pattern =
      Regex.compile!(
        [
          open_marker(nonce, :lie),
          close_marker(nonce, :lie),
          open_marker(nonce, :larp),
          close_marker(nonce, :larp)
        ]
        |> Enum.join("|")
      )

    Regex.split(pattern, html, include_captures: true)
  end

  ## HTML assembly

  # Walks the marker-delimited parts with a stack, so a nested span marks once
  # around the whole. `reversed` is the output built so far (newest first),
  # `stack` the open spans' own `{flavour, buffer}` entries.
  defp build([], reversed, stack, nonce, mode), do: flush(stack, reversed, nonce, mode)

  defp build([part | rest], reversed, stack, nonce, mode) do
    cond do
      part == open_marker(nonce, :lie) ->
        build(rest, reversed, [{:lie, []} | stack], nonce, mode)

      part == open_marker(nonce, :larp) ->
        build(rest, reversed, [{:larp, []} | stack], nonce, mode)

      part == close_marker(nonce, :lie) ->
        close(rest, reversed, stack, :lie, nonce, mode)

      part == close_marker(nonce, :larp) ->
        close(rest, reversed, stack, :larp, nonce, mode)

      true ->
        case stack do
          [] ->
            build(rest, [part | reversed], [], nonce, mode)

          [{flavor, top} | rest_stack] ->
            build(rest, reversed, [{flavor, [part | top]} | rest_stack], nonce, mode)
        end
    end
  end

  # A close with no matching open is garbage: drop the marker, keep the text.
  # A mismatched flavour is treated the same way and leaves the open span alone.
  defp close(rest, reversed, [], _flavor, nonce, mode),
    do: build(rest, reversed, [], nonce, mode)

  defp close(rest, reversed, [{flavor, inner} | rest_stack], flavor, nonce, mode) do
    marked = mark(join(inner, nonce, mode), flavor, mode)
    build(rest, [marked | reversed], rest_stack, nonce, mode)
  end

  defp close(rest, reversed, stack, _flavor, nonce, mode),
    do: build(rest, reversed, stack, nonce, mode)

  # An unclosed span (a truncation cut it in half) keeps its text, unmarked —
  # except under `:hide`, where the preference says the text must not appear.
  defp flush([], reversed, _nonce, _mode), do: reversed

  defp flush([_buffer | rest], reversed, nonce, :hide),
    do: flush(rest, reversed, nonce, :hide)

  defp flush([{_flavor, buffer} | rest], reversed, nonce, mode) do
    flush(rest, [join(buffer, nonce, mode) | reversed], nonce, mode)
  end

  defp join(buffer, nonce, mode),
    do: buffer |> build([], [], nonce, mode) |> Enum.reverse() |> Enum.join()

  # The mark: a span our own stylesheet styles (dotted underline, muted) with a
  # title that says what it is and that downloads are clean. The inner HTML is
  # pipeline output the scrubber already cleared, so this adds no untrusted
  # part of its own. `<larp>` adds the flavour class whose hover reveals the
  # word — the same idea in every theme, advertised by LarpedIn.
  defp mark(content, :lie, :mark) do
    ~s(<span class="markdown__lie" title="#{escape(label())}">#{content}</span>)
  end

  defp mark(content, :larp, :mark) do
    ~s(<span class="markdown__lie markdown__lie--larp" title="#{escape(larp_label())}">#{content}</span>)
  end

  defp mark(content, _flavor, :strip), do: content
  defp mark(_content, _flavor, :hide), do: ""

  defp label, do: gettext("Marked as an exaggeration — clean in downloads")
  defp larp_label, do: gettext("Larp — pretend, not real")

  # The label is ours, but it is translated text and this lands inside an
  # attribute, so it is escaped rather than trusted.
  defp escape(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
  end
end
