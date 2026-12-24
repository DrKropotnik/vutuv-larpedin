defmodule Vutuv.Repo.Migrations.AddAutoHideUrlToUsers do
  use Ecto.Migration

  # The CV builder's per-item sink (Vutuv.CvSelection): every toggle writes
  # `auto_hide?` on the item it governs. The identity fields name/photo/
  # headline/birthdate already got their own columns on `users` in
  # 20261219090007; the profile link is the last identity toggle without an
  # item row of its own (it is derived from the username, not a record), so it
  # gets its column here too — otherwise "remember my selection" would silently
  # forget it.
  def up do
    alter table(:users) do
      add(:auto_hide_url?, :boolean, default: false, null: false)
    end
  end

  def down do
    alter table(:users) do
      remove(:auto_hide_url?)
    end
  end
end
