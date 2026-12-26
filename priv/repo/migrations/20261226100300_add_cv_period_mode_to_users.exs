defmodule Vutuv.Repo.Migrations.AddCvPeriodModeToUsers do
  use Ecto.Migration

  # The member's persisted CV-wide date-display default. nil keeps months;
  # per-entry `cv_period_mode` values still win over this choice.
  def change do
    alter table(:users) do
      add(:cv_period_mode, :string)
    end
  end
end
