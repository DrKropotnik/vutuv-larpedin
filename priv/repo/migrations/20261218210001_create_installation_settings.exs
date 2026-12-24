defmodule Vutuv.Repo.Migrations.CreateInstallationSettings do
  use Ecto.Migration

  # The installation's own flags (Vutuv.Settings), toggled by an admin at
  # /admin/settings: one row per key, booleans only. A missing row means the
  # shipped default (both flags off), so the table starts — and may stay —
  # empty. The unique index is what makes a concurrent double-save an error
  # tuple instead of a duplicate row.
  def change do
    create table(:installation_settings) do
      add(:key, :string, null: false)
      add(:value, :boolean, null: false)

      timestamps()
    end

    create(unique_index(:installation_settings, [:key]))
  end
end
