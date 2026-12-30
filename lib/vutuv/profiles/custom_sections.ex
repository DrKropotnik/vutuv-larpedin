defmodule Vutuv.Profiles.CustomSections do
  @moduledoc """
  Member-defined profile sections (phase 4e) and their entries.
  """

  import Ecto.Query

  alias Vutuv.Profiles.CustomSection
  alias Vutuv.Profiles.CustomSectionEntry
  alias Vutuv.Repo

  @doc "The member's sections with their entries in order."
  def list_for_user(user_id) do
    from(s in CustomSection,
      where: s.user_id == ^user_id,
      order_by: [asc: s.position, asc: s.inserted_at],
      preload: [
        entries: ^from(e in CustomSectionEntry, order_by: [asc: e.position, asc: e.inserted_at])
      ]
    )
    |> Repo.all()
  end

  @doc "The preload tuple `ProfileDoc` / the profile page use, in the member's order."
  def preload do
    {
      from(s in CustomSection, order_by: [asc: s.position, asc: s.inserted_at]),
      entries: from(e in CustomSectionEntry, order_by: [asc: e.position, asc: e.inserted_at])
    }
  end

  @doc "One owned section (or nil), with its entries."
  def get_owned(user_id, id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} ->
        from(s in CustomSection,
          where: s.id == ^uuid and s.user_id == ^user_id,
          preload: [
            entries:
              ^from(e in CustomSectionEntry, order_by: [asc: e.position, asc: e.inserted_at])
          ]
        )
        |> Repo.one()

      :error ->
        nil
    end
  end

  def get_entry_owned(user_id, entry_id) do
    case Ecto.UUID.cast(entry_id) do
      {:ok, uuid} ->
        from(e in CustomSectionEntry,
          join: s in assoc(e, :section),
          where: e.id == ^uuid and s.user_id == ^user_id,
          preload: [section: s]
        )
        |> Repo.one()

      :error ->
        nil
    end
  end

  def create_section(user_id, params) do
    position = next_position(CustomSection, user_id)

    %CustomSection{user_id: user_id, position: position}
    |> CustomSection.changeset(params)
    |> Repo.insert()
  end

  def update_section(%CustomSection{} = section, params),
    do: section |> CustomSection.changeset(params) |> Repo.update()

  def delete_section(%CustomSection{} = section), do: Repo.delete(section)

  def create_entry(%CustomSection{} = section, params) do
    position = next_position(CustomSectionEntry, section.id, :section_id)

    %CustomSectionEntry{section_id: section.id, position: position}
    |> CustomSectionEntry.changeset(params)
    |> Repo.insert()
  end

  def update_entry(%CustomSectionEntry{} = entry, params),
    do: entry |> CustomSectionEntry.changeset(params) |> Repo.update()

  def delete_entry(%CustomSectionEntry{} = entry), do: Repo.delete(entry)

  def move_section(%CustomSection{} = section, direction) when direction in [:up, :down] do
    move_row(CustomSection, section.user_id, section.id, direction, :user_id)
  end

  def move_entry(%CustomSectionEntry{} = entry, direction) when direction in [:up, :down] do
    move_row(CustomSectionEntry, entry.section_id, entry.id, direction, :section_id)
  end

  defp move_row(schema, owner_id, row_id, direction, owner_field) do
    rows =
      from(r in schema,
        where: field(r, ^owner_field) == ^owner_id,
        order_by: [asc: r.position, asc: r.inserted_at]
      )
      |> Repo.all()

    index = Enum.find_index(rows, &(&1.id == row_id))
    target = if direction == :up, do: index - 1, else: index + 1

    if index && target >= 0 && target < length(rows) do
      {a, b} = {Enum.at(rows, index), Enum.at(rows, target)}
      now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

      swap(schema, a, b, index, target, now)

      :ok
    else
      :ok
    end
  end

  # The two positions exchanged, in one transaction: a half-applied swap would
  # leave two rows claiming the same slot.
  defp swap(schema, a, b, index, target, now) do
    Repo.transaction(fn ->
      for {row, pos} <- [{a, target}, {b, index}] do
        Repo.update_all(from(r in schema, where: r.id == ^row.id),
          set: [position: pos, updated_at: now]
        )
      end
    end)
  end

  defp next_position(schema, owner_id, owner_field \\ :user_id) do
    max =
      Repo.one(
        from(r in schema,
          where: field(r, ^owner_field) == ^owner_id,
          select: max(r.position)
        )
      )

    (max || -1) + 1
  end
end
