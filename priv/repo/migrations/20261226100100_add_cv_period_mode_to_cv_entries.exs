defmodule Vutuv.Repo.Migrations.AddCvPeriodModeToCvEntries do
  use Ecto.Migration

  # Per-entry date display: nil inherits the global CV period choice, while
  # "months" or "seasons" pins that entry.
  def change do
    alter table(:work_experiences) do
      add(:cv_period_mode, :string)
    end

    alter table(:educations) do
      add(:cv_period_mode, :string)
    end

    alter table(:custom_section_entries) do
      add(:cv_period_mode, :string)
    end
  end
end
