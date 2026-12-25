defmodule Vutuv.Profiles.ProfileTranslation do
  @moduledoc """
  One translated field of one profile element (phase 9 first slice — see
  `Vutuv.ProfileTranslations`). The original stays in the element's own
  column; this row carries the translation for one locale. The unique index
  on `(subject_kind, subject_id, field, locale)` is the backstop the
  context's find-or-write relies on.
  """

  use VutuvWeb, :model

  schema "profile_translations" do
    field(:subject_kind, :string)
    field(:subject_id, Ecto.UUID)
    field(:field, :string)
    field(:locale, :string)
    field(:text, :string)

    belongs_to(:user, Vutuv.Accounts.User, type: Ecto.UUID)

    timestamps()
  end

  @doc false
  def changeset(translation, attrs) do
    translation
    |> cast(attrs, [:user_id, :subject_kind, :subject_id, :field, :locale, :text])
    |> validate_required([:user_id, :subject_kind, :subject_id, :field, :locale, :text])
    |> validate_inclusion(:subject_kind, Vutuv.ProfileTranslations.kinds())
    |> unique_constraint([:subject_kind, :subject_id, :field, :locale],
      name: :profile_translations_subject_field_locale_index
    )
  end
end
