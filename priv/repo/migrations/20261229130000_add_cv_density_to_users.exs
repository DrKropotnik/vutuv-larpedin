defmodule Vutuv.Repo.Migrations.AddCvDensityToUsers do
  use Ecto.Migration

  # Batch 6: the CV density mode. nil/standard is the new roomier default for
  # untouched members; "compact" preserves the previous tight spacing as the
  # opt-in one-page layout. Additive and nullable so existing members simply
  # receive the standard default.
  def change do
    alter table(:users) do
      add(:cv_density, :string)
    end
  end
end
