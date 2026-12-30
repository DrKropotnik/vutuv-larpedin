defmodule Vutuv.Repo.Migrations.AddAutoHideAndCvPreferences do
  use Ecto.Migration

  # Phase 4g, part (i): the CV entries a member can flag "leave this out of my
  # downloads" once, instead of re-hiding it in the builder on every export.
  # The flag is the member's own and defaults to false, so nothing changes for
  # an existing profile until they tick it.
  @auto_hide_tables ~w(work_experiences educations qualifications publications custom_section_entries)a

  # Phase 4g, part (ii): the builder's include/exclude selection used to live
  # only in the socket, so a reload forgot it. One row per member holds the
  # hidden keys; the LiveView restores them on mount and the reset button
  # clears them. Keys are entry/section ids and identity-field names, exactly
  # the strings `VutuvWeb.CVLive` already puts in its hide set.
  def up do
    for table <- @auto_hide_tables do
      alter table(table) do
        add(:auto_hide?, :boolean, default: false, null: false)
      end
    end

    create table(:cv_preferences, primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:user_id, references(:users, type: :uuid, on_delete: :delete_all), null: false)
      add(:hide_keys, {:array, :string}, default: [], null: false)

      timestamps()
    end

    create(unique_index(:cv_preferences, [:user_id]))
  end

  def down do
    drop_if_exists(unique_index(:cv_preferences, [:user_id]))
    drop(table(:cv_preferences))

    for table <- @auto_hide_tables do
      alter table(table) do
        remove(:auto_hide?)
      end
    end
  end
end
