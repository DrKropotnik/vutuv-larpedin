defmodule Vutuv.Repo.Migrations.CreateMirrorRecords do
  use Ecto.Migration

  # Phase 3: the internal provenance mapping for mirrored profile records.
  # Nothing on the eight section tables changes — the public surfaces stay
  # indistinguishable from natively written content (the user's hard rule).
  # `remote_data` keeps the last remote attrs so "take remote" can re-apply
  # them; `fingerprint` is the hash of the last-synced local attrs, so a local
  # edit is detected without touching any controller.
  def change do
    create table(:mirror_records, primary_key: false) do
      add(:id, :binary_id, primary_key: true)
      add(:user_id, references(:users, on_delete: :delete_all, type: :binary_id), null: false)

      add(
        :mirror_config_id,
        references(:mirror_configs,
          on_delete: :delete_all,
          type: :binary_id
        ),
        null: false
      )

      add(:subject_kind, :string, null: false)
      add(:subject_id, :binary_id, null: false)
      add(:remote_id, :string, null: false)
      add(:remote_updated_at, :utc_datetime)
      add(:state, :string, null: false, default: "synced")
      add(:fingerprint, :string)
      add(:remote_data, :map)
      add(:last_synced_at, :utc_datetime)

      timestamps()
    end

    create(unique_index(:mirror_records, [:mirror_config_id, :subject_kind, :remote_id]))
    create(index(:mirror_records, [:user_id, :subject_kind, :subject_id]))
  end
end
