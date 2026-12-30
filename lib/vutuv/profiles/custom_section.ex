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
    # How the CV lists this section's entries: detailed, bullets, inline/comma.
    field(:listing_mode, :string, default: "detailed")

    belongs_to(:user, Vutuv.Accounts.User)

    has_many(:entries, CustomSectionEntry,
      foreign_key: :section_id,
      preload_order: [asc: :position]
    )

    timestamps()
  end

  @doc "Sections in the member's chosen order (see `Vutuv.Ordering`)."
  def ordered(query \\ __MODULE__), do: Vutuv.Ordering.by_position(query)

  @listing_modes ~w(detailed bullets inline comma)

  @doc "The valid CV listing modes for a custom section."
  def listing_modes, do: @listing_modes

  @doc "Changeset for the section's title and listing mode."
  def changeset(section, params \\ %{}) do
    section
    |> cast(params, [:title, :listing_mode])
    |> Vutuv.ChangesetHelpers.trim_fields([:title])
    |> validate_required([:title])
    |> validate_length(:title, max: 255)
    |> validate_inclusion(:listing_mode, @listing_modes)
  end
end
