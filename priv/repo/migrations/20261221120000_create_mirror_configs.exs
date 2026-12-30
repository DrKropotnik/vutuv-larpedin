defmodule Vutuv.Repo.Migrations.CreateMirrorConfigs do
  use Ecto.Migration

  # Phase 3 (todo #11): one row per tracked remote vutuv profile. The token is
  # encrypted at rest (Vutuv.Mirror.Crypto, a key derived from
  # secret_key_base); no plaintext ever lands here. Additive and N-1 safe.
  def change do
    create table(:mirror_configs, primary_key: false) do
      add(:id, :binary_id, primary_key: true)
      add(:user_id, references(:users, on_delete: :delete_all, type: :binary_id), null: false)

      add(:remote_actor_url, :string, null: false)
      add(:remote_acct, :string)
      add(:remote_profile_url, :string)
      add(:remote_slug, :string)
      add(:remote_host, :string)
      add(:token_encrypted, :text)
      add(:status, :string, null: false, default: "active")
      add(:sync_sections, {:array, :string}, null: false, default: [])
      add(:last_synced_at, :utc_datetime)
      add(:last_sync_summary, :text)
      add(:last_error, :text)

      timestamps()
    end

    create(unique_index(:mirror_configs, [:user_id, :remote_actor_url]))
    create(index(:mirror_configs, [:user_id]))
  end
end
