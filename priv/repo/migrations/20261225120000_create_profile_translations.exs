defmodule Vutuv.Repo.Migrations.CreateProfileTranslations do
  use Ecto.Migration

  # Phase 9 first slice: per-element translations of a member's profile
  # content (the French alternate profile). One row per translated field of
  # one element; the original stays in the element's own column and renders
  # as the fallback whenever a translation is missing. `subject_kind` is the
  # element kind from `Vutuv.ProfileTranslations`' catalogue, `subject_id`
  # the element's id (the member's own for the "user" kind).
  def change do
    create table(:profile_translations) do
      add(:user_id, references(:users, type: :binary_id, on_delete: :delete_all), null: false)
      add(:subject_kind, :string, null: false)
      add(:subject_id, :binary_id, null: false)
      add(:field, :string, null: false)
      add(:locale, :string, null: false)
      add(:text, :text, null: false)

      timestamps()
    end

    create(
      unique_index(:profile_translations, [:subject_kind, :subject_id, :field, :locale],
        name: :profile_translations_subject_field_locale_index
      )
    )

    create(index(:profile_translations, [:user_id]))
  end
end
