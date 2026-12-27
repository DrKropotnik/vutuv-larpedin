defmodule Vutuv.Repo.Migrations.AddCvWorkplaceBelowTitleToUsers do
  use Ecto.Migration

  # The member's CV layout choice: show a work entry's organization on the
  # line below its title instead of joining it with a comma. The same per-entry
  # pattern already carries an education entry's faculty/school below its
  # degree. Defaults to the historical comma-separated line.
  def change do
    alter table(:users) do
      add(:cv_workplace_below_title?, :boolean, default: false, null: false)
    end
  end
end
