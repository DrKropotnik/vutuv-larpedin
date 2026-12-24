defmodule Vutuv.Profiles.Language do
  @moduledoc """
  A language a member speaks, with a proficiency level (issue #865).

  The language itself is stored as an ISO 639-1 code (see `Vutuv.Languages`);
  the proficiency is `"native"` or a CEFR level (`a1`..`c2`). Entries display
  in the member's own order (issue #894): they reorder the section like every
  other profile section, and the **first** entry is the language they prefer to
  be contacted in. Proficiency stays visible as the per-entry badge; it no
  longer drives the sort.
  """

  use VutuvWeb, :model

  alias Vutuv.Languages

  # Proficiency levels in display order, highest first: a mother tongue, then
  # the CEFR scale (Common European Framework of Reference for Languages). The
  # order is the form's select order and the migration's backfill seed; it no
  # longer sorts the section (the member's `position` does — see `ordered/1`).
  @proficiencies ~w(native c2 c1 b2 b1 a2 a1)

  schema "languages" do
    field(:language_code, :string)
    field(:proficiency, :string)
    # Phase 4d: a language outside the curated set, as the member typed it.
    # When set, `language_code` carries a synthesized stable key
    # (`custom:<slug>-<hash>`) so the per-member unique index still applies;
    # display goes through `display_name/1`.
    field(:custom_name, :string)
    # The member's chosen display order; nil sorts last (legacy / mid-deploy
    # rows) until reordered. Set programmatically, never cast. See Vutuv.Ordering.
    field(:position, :integer)
    # CV visibility: the universal "is this in the CV at all" flag the builder
    # writes on an explicit save. See Vutuv.CvVisibility for the contact items'
    # richer display modes.
    field(:auto_hide?, :boolean, default: false)

    belongs_to(:user, Vutuv.Accounts.User)
    timestamps()
  end

  @doc "The proficiency levels, highest first."
  def proficiencies, do: @proficiencies

  @doc "Languages in the member's chosen order (see `Vutuv.Ordering`)."
  def ordered(query \\ __MODULE__), do: Vutuv.Ordering.by_position(query)

  @doc """
  Creates a changeset based on the `model` and `params`.

  If no params are provided, an invalid changeset is returned with no
  validation performed.
  """
  def changeset(model, params \\ %{}) do
    model
    |> cast(params, [:language_code, :proficiency, :custom_name])
    |> Vutuv.ChangesetHelpers.trim_fields([:custom_name])
    |> put_custom_code()
    |> validate_required([:language_code, :proficiency])
    |> validate_code()
    |> validate_inclusion(:proficiency, @proficiencies)
    # Match the varchar(255) column so an oversized value is a changeset error,
    # never a raised Postgres 22001 (the codes are 2-3 chars, so this is purely
    # defensive, in the house style of the other profile schemas).
    |> validate_length(:language_code, max: 255)
    |> validate_length(:custom_name, max: 255)
    # One entry per language per member (the DB unique index backs this up).
    # Report it on :language_code, the field the form shows.
    |> unique_constraint(:language_code,
      name: :languages_user_id_language_code_index,
      message: "is already listed"
    )
    |> unique_constraint(:custom_name,
      name: :languages_user_id_custom_name_index,
      message: "is already listed"
    )
  end

  # A custom language is stored under a synthesized, stable code derived from
  # the member's text: the slug keeps it readable in URLs, the short hash keeps
  # two names that slugify alike ("Español"/"Espanol") from colliding. The
  # existing (user_id, language_code) unique index then still means "listed
  # once", and re-saving the same name reproduces the same code.
  defp put_custom_code(changeset) do
    case get_change(changeset, :custom_name) do
      name when is_binary(name) and name != "" ->
        put_change(changeset, :language_code, custom_code(name))

      _ ->
        changeset
    end
  end

  defp custom_code(name) do
    slug =
      name
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/u, "-")
      |> String.trim("-")

    slug = if slug == "", do: "language", else: slug
    hash = :crypto.hash(:sha256, name) |> Base.encode16(case: :lower) |> binary_part(0, 6)
    "custom:" <> slug <> "-" <> hash
  end

  # A known code, or any code the changeset synthesized for a custom name.
  defp validate_code(changeset) do
    if get_change(changeset, :custom_name) in [nil, ""] do
      validate_inclusion(changeset, :language_code, Languages.codes())
    else
      changeset
    end
  end

  @doc """
  The name a visitor reads: the member's custom text when they named a
  language themselves, else the localized name of the curated code.
  """
  def display_name(%__MODULE__{custom_name: name} = language) when is_binary(name) do
    case String.trim(name) do
      "" -> Languages.name(language.language_code)
      trimmed -> trimmed
    end
  end

  def display_name(language), do: Languages.name(language.language_code)

  # The language code is the stable, readable URL segment (unique per member),
  # so `/:slug/languages/en` addresses an entry rather than an opaque id.
  defimpl Phoenix.Param, for: __MODULE__ do
    def to_param(%{language_code: code}), do: code
  end
end
