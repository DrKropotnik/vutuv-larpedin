defmodule Vutuv.Repo.Migrations.AddDisplayFieldsToCustomSections do
  use Ecto.Migration

  # Which entry fields each custom section prints in the CV. Existing sections
  # keep every field (all four true); a member can narrow a section to just the
  # organization, title + organization, a time span, a description, or any
  # other combination.
  def change do
    alter table(:custom_sections) do
      add(:show_title, :boolean, null: false, default: true)
      add(:show_organization, :boolean, null: false, default: true)
      add(:show_period, :boolean, null: false, default: true)
      add(:show_description, :boolean, null: false, default: true)
    end
  end
end
