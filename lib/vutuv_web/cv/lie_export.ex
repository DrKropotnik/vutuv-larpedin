defmodule VutuvWeb.CV.LieExport do
  @moduledoc """
  Applies the member's CV lie preference (`:lie` in the CV map) to the whole
  document map before a renderer runs (phase 4g iv).

  `:strip` (the default, and what a map built by hand carries) leaves the
  source alone: each renderer already strips the mark through `Lie.strip/1` or
  `Markdown.render(lie: :strip)`, keeping the words. `:hide` rewrites every
  marked span's text out of the descriptions, the headline, custom-section
  entries and publication summaries here, once, so no renderer can leak a
  hidden span.
  """

  alias VutuvWeb.Markdown.Lie

  @doc "The CV map prepared for the member's preference."
  def prepare(cv) when is_map(cv) do
    if Map.get(cv, :lie, :strip) == :hide, do: hide_all(cv), else: cv
  end

  defp hide_all(cv) do
    cv
    |> Map.update(:headline, nil, &Lie.hide/1)
    |> Map.update(:sections, [], &hide_section_entries/1)
    |> Map.update(:work_groups, [], &hide_work_group_entries/1)
    |> Map.update(:educations, [], &hide_descriptions/1)
    |> Map.update(:publications, [], &hide_publication_summaries/1)
  end

  defp hide_section_entries(sections) do
    Enum.map(sections, fn section ->
      Map.update(section, :entries, [], &hide_descriptions/1)
    end)
  end

  defp hide_work_group_entries(groups) do
    Enum.map(groups, fn {kind, entries} -> {kind, hide_descriptions(entries)} end)
  end

  defp hide_descriptions(entries), do: Enum.map(entries, &hide_field(&1, :description))

  defp hide_publication_summaries(publications),
    do: Enum.map(publications, &hide_field(&1, :summary))

  defp hide_field(map, key) do
    if Map.has_key?(map, key), do: Map.update!(map, key, &Lie.hide/1), else: map
  end
end
