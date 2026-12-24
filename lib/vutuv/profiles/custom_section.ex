defmodule Vutuv.Profiles.CustomSection do
  @moduledoc """
  A member-defined profile section — Interests, Extracurriculars or any other
  heading (phase 4e). Entries are `CustomSectionEntry` rows; the CV and the
  agent docs print every section uniformly through the shared section shape.
  """

  use VutuvWeb, :model

  alias Vutuv.Profiles.CustomSectionEntry

  schema "custom_sections" do
    field(:title, :string)
    field(:position, :integer, default: 0)
    field(:built_in, :boolean, default: false)

    belongs_to(:user, Vutuv.Accounts.User)

    has_many(:entries, CustomSectionEntry,
      foreign_key: :section_id,
      preload_order: [asc: :position]
    )

    timestamps()
  end

  @doc "Sections in the member's chosen order (see `Vutuv.Ordering`)."
  def ordered(query \\ __MODULE__), do: Vutuv.Ordering.by_position(query)

  @doc "Changeset for the section's title."
  def changeset(section, params \\ %{}) do
    section
    |> cast(params, [:title])
    |> Vutuv.ChangesetHelpers.trim_fields([:title])
    |> validate_required([:title])
    |> validate_length(:title, max: 255)
  end
end
