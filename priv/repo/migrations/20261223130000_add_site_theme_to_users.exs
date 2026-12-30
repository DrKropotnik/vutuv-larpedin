defmodule Vutuv.Repo.Migrations.AddSiteThemeToUsers do
  use Ecto.Migration

  def change do
    alter table(:users) do
      add(:site_theme, :string)
    end
  end
end
