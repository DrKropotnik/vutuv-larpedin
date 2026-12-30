defmodule Vutuv.Profiles.Education do
  @moduledoc false

  use VutuvWeb, :model
  alias Vutuv.ChangesetHelpers
  alias Vutuv.Mentions
  alias Vutuv.Profiles.CvSection
  alias Vutuv.Profiles.EducationDocument
  alias Vutuv.Profiles.SectionKinds

  # The CV categories (issue #849, mirroring WorkExperience's #840 kinds):
  # a degree, a Berufsausbildung, general schooling. Display order everywhere
  # is this list's order — the way a CV reads, highest attained first.
  @kinds ~w(university apprenticeship school)

  schema "educations" do
    field(:school, :string)
    field(:degree, :string)
    field(:faculty, :string)
    field(:field_of_study, :string)
    field(:description, :string)
    field(:kind, :string, default: "university")
    field(:start_month, :integer)
    field(:start_year, :integer)
    field(:end_month, :integer)
    field(:end_year, :integer)
    field(:slug, :string)
    # Phase 4f: the member's manual order; NULL keeps the date ordering.
    field(:position, :integer)
    # Phase 4g: pre-hide this entry in CV downloads by default (see
    # `Vutuv.Profiles.WorkExperience` for the same flag).
    field(:auto_hide?, :boolean, default: false)
    # Per-entry CV date display override ("months" | "seasons"); nil inherits
    # the CV-wide choice. Set only by Vutuv.CvSelection.
    field(:cv_period_mode, :string)
    # The author's "tell my followers about this" choice (issue #980), taken
    # once when the entry is created — `CvSection.cast_announcement/2` ignores
    # the param on an update. Deliberately NOT in @cast_fields.
    field(:announce_to_followers?, :boolean, default: false)

    belongs_to(:user, Vutuv.Accounts.User)

    # Phase 6 (todo #8): transcripts / letters of attendance attached to this
    # entry. Owner-only; the bytes live under Vutuv.EducationDocument.
    has_many(:documents, EducationDocument,
      foreign_key: :education_id,
      preload_order: [asc: :position]
    )

    timestamps()
  end

  @cast_fields ~w(school degree faculty field_of_study description kind start_month start_year end_month end_year slug auto_hide?)a

  @doc "The known categories, in display order."
  def kinds, do: @kinds

  @doc """
  Splits an already-ordered list into its CV categories: `{kind, entries}`
  pairs in `kinds/0` order, empty categories dropped, the given (date) order
  kept within each — the same contract as `WorkExperience.group_by_kind/1`,
  so all list renderings of this section group identically.
  """
  def group_by_kind(educations, kinds \\ nil) do
    kinds = kinds || kinds_for(educations)
    CvSection.group_by_kind(educations, kinds)
  end

  # Phase 4c: the member's ordered visible categories when the entries carry a
  # member id, else the shipped built-ins.
  defp kinds_for([%{user_id: user_id} | _]) when is_binary(user_id) do
    case SectionKinds.ordered_slugs(user_id, "education") do
      [] -> @kinds
      slugs -> slugs
    end
  end

  defp kinds_for(_educations), do: @kinds

  @doc """
  Creates a changeset based on the `model` and `params`.

  If no params are provided, an invalid changeset is returned
  with no validation performed.

  Unlike a work experience (which needs an organization *and* a title), an
  education entry only guarantees the school name — a LinkedIn export often
  carries a school with no degree — so `:school` is the sole required field.
  """
  def changeset(model, params \\ %{}) do
    model
    |> cast(params, @cast_fields)
    |> ChangesetHelpers.trim_fields([:school, :degree, :faculty, :field_of_study])
    |> CvSection.cast_announcement(params)
    |> validate_required([:school, :kind])
    |> validate_kind()
    # Match the varchar(255) columns (and cap the text description sanely) so
    # an oversized value is a changeset error, never a raised Postgres 22001 —
    # inside the import transaction that raise 500ed the whole import.
    |> validate_length(:school, max: 255)
    |> validate_length(:degree, max: 255)
    |> validate_length(:faculty, max: 255)
    |> validate_length(:field_of_study, max: 255)
    |> validate_length(:description, max: 10_000)
    |> Mentions.validate_mentions_exist(:description)
    |> ChangesetHelpers.validate_period()
    |> CvSection.put_slug(__MODULE__, [:school, :degree])
    # The slug derives from the school name, so a near-cap value can still
    # overrun its own varchar(255) column.
    |> validate_length(:slug, max: 255)
    |> unique_constraint(:slug)
  end

  # A built-in kind or one the member defined (phase 4c).
  defp validate_kind(changeset) do
    kind = get_field(changeset, :kind)
    user_id = get_field(changeset, :user_id)

    if SectionKinds.known?(user_id, "education", kind),
      do: changeset,
      else: add_error(changeset, :kind, "is invalid")
  end

  @doc """
  Newest first, the way a CV reads: ongoing studies (no end date) lead, then by
  end date, then by start date. Delegates to the shared `CvSection.order_by_date/1`,
  matching `WorkExperience.order_by_date/1`.
  """
  def order_by_date(query), do: CvSection.order_by_date(query)

  # Imported entries can carry a NULL slug; falling back to the id keeps their
  # URLs (and the whole profile page) working instead of raising.
  defimpl Phoenix.Param, for: __MODULE__ do
    def to_param(%{slug: slug}) when is_binary(slug) and slug != "", do: slug
    def to_param(%{id: id}), do: id
  end

  defimpl String.Chars, for: __MODULE__ do
    def to_string(edu), do: "#{edu.degree} #{edu.school}"
  end

  defimpl List.Chars, for: __MODULE__ do
    def to_charlist(edu), do: ~c"#{edu.degree} #{edu.school}"
  end
end
