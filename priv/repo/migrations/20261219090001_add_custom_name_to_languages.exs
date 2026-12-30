defmodule Vutuv.Repo.Migrations.AddCustomNameToLanguages do
  use Ecto.Migration

  # Phase 4d: a member may list a language outside the curated ISO 639-1 set
  # (a regional language, a conlang). The curated code still lives in
  # `language_code` (synthesized as `custom:<slug>-<hash>` for custom rows so
  # the existing per-member unique index keeps working); `custom_name` holds
  # the member's free text. The unique index on (user_id, custom_name) makes a
  # custom name listable once per member; Postgres allows many NULLs, so every
  # curated entry is unaffected.
  def change do
    alter table(:languages) do
      add(:custom_name, :string)
    end

    create(unique_index(:languages, [:user_id, :custom_name]))
  end
end
