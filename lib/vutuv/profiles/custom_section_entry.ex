defmodule Vutuv.Profiles.CustomSectionEntry do
  @moduledoc """
  One entry inside a member-defined section (phase 4e): a title and optional
  organization, description (Markdown) and date range — the same shape a CV
  entry has everywhere else.
  """

  use VutuvWeb, :model

  alias Vutuv.ChangesetHelpers
  alias Vutuv.Profiles.CustomSection

  schema "custom_section_entries" do
    field(:title, :string)
    field(:organization, :string)
    field(:description, :string)
    field(:start_month, :integer)
    field(:start_year, :integer)
    field(:end_month, :integer)
    field(:end_year, :integer)
    field(:position, :integer, default: 0)
    # Phase 4g: pre-hide this entry in CV downloads by default (see
    # `Vutuv.Profiles.WorkExperience` for the same flag).
    field(:auto_hide?, :boolean, default: false)
    # Per-entry CV date display override ("months" | "seasons"); nil inherits
    # the CV-wide choice. Set only by Vutuv.CvSelection.
    field(:cv_period_mode, :string)

    belongs_to(:section, CustomSection, foreign_key: :section_id)
    timestamps()
  end

  @cast_fields ~w(title organization description start_month start_year end_month end_year auto_hide?)a

  def changeset(entry, params \\ %{}) do
    entry
    |> cast(params, @cast_fields)
    |> ChangesetHelpers.trim_fields([:title, :organization])
    |> validate_required([:title])
    |> validate_length(:title, max: 255)
    |> validate_length(:organization, max: 255)
    |> validate_length(:description, max: 10_000)
    |> ChangesetHelpers.validate_period()
  end

  defimpl Phoenix.Param do
    def to_param(%{id: id}), do: id
  end
end
