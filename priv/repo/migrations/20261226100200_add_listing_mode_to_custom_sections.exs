defmodule Vutuv.Repo.Migrations.AddListingModeToCustomSections do
  use Ecto.Migration

  def change do
    alter table(:custom_sections) do
      add(:listing_mode, :string, null: false, default: "detailed")
    end
  end
end
