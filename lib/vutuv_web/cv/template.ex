defmodule VutuvWeb.CV.Template do
  @moduledoc """
  The safe substitution layer for member-authored export templates (phase 5a).

  A template is an author's own LaTeX/HTML/JSON Resume theme body with a small,
  documented placeholder vocabulary over the **built CV map** — never a raw
  interpolation of untrusted text:

    * variables — `{{name}}`, `{{headline}}`, `{{email}}`, `{{phone}}`,
      `{{profile_url}}`, `{{username}}`, `{{birthdate}}`, `{{address}}`
    * loops — `{{#work}}…{{/work}}`, `{{#educations}}…`, `{{#skills}}…`,
      `{{#qualifications}}…`, `{{#languages}}…`, `{{#publications}}…`,
      `{{#links}}…`, `{{#social_media}}…`, and the section/entry pair
      `{{#sections}}{{heading}}{{#entries}}{{title}}{{/entries}}{{/sections}}`
    * inside a loop, its fields (e.g. `{{title}}`, `{{organization}}`,
      `{{period}}`, `{{description}}`, `{{start}}`, `{{end}}`).

  The template body is the author's own document, so its literal markup passes
  through untouched; only the **values** substituted for `{{…}}` go through the
  format's escaper — LaTeX specials for `:latex`, HTML entities for `:html` —
  so a member cannot smuggle markup into the document through a CV field.
  Markdown descriptions are flattened to plain text first
  (`VutuvWeb.CV.MarkdownBlocks.plain/2`). Unknown variables and loops render as
  nothing; an unclosed loop is an error.
  """

  alias VutuvWeb.CV.Latex
  alias VutuvWeb.CV.LieExport
  alias VutuvWeb.CV.MarkdownBlocks

  @tag ~r/\{\{([#\/]?)([A-Za-z0-9_.]+)\}\}/

  @doc """
  Render `body` for `cv` in `mode` (`:latex` or `:html`). The CV map is first
  passed through `VutuvWeb.CV.LieExport.prepare/1`, so every template obeys the
  member's lie-visibility preference like every other export renderer.
  """
  def render(cv, body, mode \\ :html) do
    cv = LieExport.prepare(cv)
    context = context(cv)

    case parse(body) do
      {:ok, nodes} -> render_nodes(nodes, [context], mode)
      {:error, reason} -> raise ArgumentError, "invalid CV template: #{inspect(reason)}"
    end
  end

  # ── Parser ────────────────────────────────────────────────────────────────

  # Returns `{:ok, nodes}` where a node is `{:text, String.t()}`,
  # `{:var, name}` or `{:loop, name, children}`, or `{:error, reason}`.
  def parse(body) do
    case parse_nodes(body, nil) do
      {:ok, nodes, rest} ->
        if rest == "", do: {:ok, nodes}, else: {:error, {:trailing, String.slice(rest, 0, 32)}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Accumulates nodes (newest first) until it runs out of input (top level) or
  # hits the close tag `stop` names. A variable does NOT end the scan — the
  # rest keeps parsing — which is what a first-pass version got wrong.
  defp parse_nodes(body, stop, acc \\ []) do
    case find_tag(body) do
      nil ->
        finish(body, stop, acc)

      {start, len, kind, name} ->
        step(body, start, len, kind, name, stop, acc)
    end
  end

  # No tag left: at the top level the remainder is trailing text, inside a loop
  # it means the loop was never closed.
  defp finish(body, nil, acc), do: {:ok, Enum.reverse(append_text(acc, body)), ""}
  defp finish(_body, stop, _acc), do: {:error, {:unclosed, stop}}

  # The literal text in front of the tag belongs to the document either way, so
  # every kind folds it into the accumulator first.
  defp step(body, start, len, kind, name, stop, acc) do
    acc = append_text(acc, binary_part(body, 0, start))
    after_tag = binary_part(body, start + len, byte_size(body) - (start + len))
    tag_step(kind, after_tag, name, stop, acc)
  end

  defp tag_step("", after_tag, name, stop, acc) do
    if stop == name do
      {:error, {:unclosed, stop}}
    else
      parse_nodes(after_tag, stop, [{:var, name} | acc])
    end
  end

  defp tag_step("#", after_tag, name, stop, acc) do
    case parse_nodes(after_tag, name, []) do
      {:ok, children, rest} -> parse_nodes(rest, stop, [{:loop, name, children} | acc])
      {:error, reason} -> {:error, reason}
    end
  end

  defp tag_step("/", after_tag, name, stop, acc) do
    if stop == name do
      {:ok, Enum.reverse(acc), after_tag}
    else
      {:error, {:unexpected_close, name}}
    end
  end

  # `return: :index` yields a flat list: the whole match `{offset, length}`,
  # then one `{offset, length}` per capture group (an empty optional group is
  # `{offset, 0}`).
  defp find_tag(body) do
    case Regex.run(@tag, body, return: :index) do
      [{start, len}, {s1, l1}, {s2, l2}] ->
        {start, len, binary_part(body, s1, l1), binary_part(body, s2, l2)}

      _ ->
        nil
    end
  end

  defp append_text(acc, ""), do: acc
  defp append_text(acc, text), do: [{:text, text} | acc]

  # ── Renderer ──────────────────────────────────────────────────────────────

  defp render_nodes([], _ctx, _mode), do: ""

  # The template body IS the author's own document, so its literal markup
  # passes through verbatim; only the values substituted for `{{…}}` are
  # escaped (see the var clause), which is what keeps a CV field from breaking
  # out of the LaTeX/HTML.
  defp render_nodes([{:text, text} | rest], ctx, mode) do
    text <> render_nodes(rest, ctx, mode)
  end

  defp render_nodes([{:var, name} | rest], ctx, mode) do
    case lookup(name, ctx) do
      value when is_binary(value) ->
        escape(value, mode) <> render_nodes(rest, ctx, mode)

      value when is_integer(value) or is_float(value) ->
        to_string(value) <> render_nodes(rest, ctx, mode)

      _ ->
        render_nodes(rest, ctx, mode)
    end
  end

  defp render_nodes([{:loop, name, children} | rest], ctx, mode) do
    inner =
      case lookup(name, ctx) do
        list when is_list(list) ->
          Enum.map_join(list, fn item ->
            render_nodes(children, [item_or_map(item) | ctx], mode)
          end)

        %{} = map ->
          render_nodes(children, [map | ctx], mode)

        _ ->
          ""
      end

    inner <> render_nodes(rest, ctx, mode)
  end

  defp item_or_map(item) when is_map(item), do: item
  defp item_or_map(item), do: %{"value" => item}

  # First context map that actually carries the key (a nil value is a hit, so a
  # hidden field renders empty rather than falling through to the outer scope).
  defp lookup(key, ctx) do
    Enum.find_value(ctx, fn map ->
      if Map.has_key?(map, key), do: Map.get(map, key)
    end)
  end

  defp escape(text, :latex), do: Latex.escape(text)
  defp escape(text, _html), do: html_escape(text)

  defp html_escape(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&#39;")
  end

  # ── The built CV map, as the template sees it ─────────────────────────────

  defp context(cv) do
    lie = Map.get(cv, :lie, :strip)

    %{
      "name" => cv.name,
      "headline" => plain(cv.headline, lie),
      "email" => cv.email,
      "phone" => cv.phone,
      "profile_url" => cv.profile_url,
      "username" => cv.username,
      "birthdate" => cv.birthdate,
      "address" => Enum.join(cv.address_lines, ", "),
      "work" => work(cv.work_groups, lie),
      "educations" => educations(cv.educations, lie),
      "skills" => Enum.map(cv.skills, &%{"name" => &1.name}),
      "qualifications" =>
        Enum.map(cv.qualifications, fn qualification ->
          %{
            "name" => qualification.name,
            "issuer" => qualification.issuer,
            "date" => qualification.date,
            "url" => qualification.url
          }
        end),
      "languages" => Enum.map(cv.languages, &%{"name" => &1.name, "fluency" => &1.fluency}),
      "publications" =>
        Enum.map(cv.publications, fn publication ->
          %{
            "name" => publication.name,
            "publisher" => publication.publisher,
            "date" => publication.date,
            "url" => publication.url,
            "summary" => plain(publication.summary, lie)
          }
        end),
      "links" => Enum.map(cv.links, &%{"label" => &1.label, "url" => &1.url}),
      "social_media" =>
        Enum.map(cv.social_media, fn account ->
          %{
            "network" => account.network,
            "handle" => account.handle,
            "url" => account.url
          }
        end),
      "sections" => sections(cv.sections, lie)
    }
  end

  defp work(work_groups, lie) do
    for {kind, entries} <- work_groups,
        entry <- entries do
      %{
        "kind" => kind,
        "title" => entry.title,
        "organization" => entry.organization,
        "description" => plain(entry.description, lie),
        "start" => entry.start,
        "end" => entry.end,
        "period" => period(entry.start, entry.end)
      }
    end
  end

  defp educations(educations, lie) do
    Enum.map(educations, fn education ->
      %{
        "kind" => education.kind,
        "school" => education.school,
        "degree" => education.degree,
        "faculty" => Map.get(education, :faculty),
        "field_of_study" => education.field_of_study,
        "description" => plain(education.description, lie),
        "start" => education.start,
        "end" => education.end,
        "period" => period(education.start, education.end)
      }
    end)
  end

  defp sections(sections, lie) do
    Enum.map(sections, fn section ->
      %{
        "key" => section.key,
        "heading" => section.heading,
        "entries" =>
          Enum.map(section.entries, fn entry ->
            %{
              "id" => entry.id,
              "title" => entry.title,
              "organization" => entry.organization,
              "role" => entry.role,
              "period" => entry.period,
              "description" => plain(entry.description, lie)
            }
          end)
      }
    end)
  end

  defp plain(nil, _lie), do: nil
  defp plain(text, lie), do: MarkdownBlocks.plain(text, lie: lie)

  defp period(nil, nil), do: nil
  defp period(start, nil), do: start
  defp period(nil, end_), do: end_
  defp period(start, end_), do: "#{start} – #{end_}"
end
