defmodule Vutuv.Repo.Migrations.AddHideTitleFromLoggedOutToUsers do
  use Ecto.Migration

  # Members may hide their name, page title and headline/work line from
  # logged-out visitors while keeping them visible to signed-in members and
  # themselves. Off by default, matching the existing public profile.
  def change do
    alter table(:users) do
      add(:hide_title_from_logged_out?, :boolean, null: false, default: false)
    end
  end
end
