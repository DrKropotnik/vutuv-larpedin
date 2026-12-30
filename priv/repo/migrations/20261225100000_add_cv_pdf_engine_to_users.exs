defmodule Vutuv.Repo.Migrations.AddCvPdfEngineToUsers do
  use Ecto.Migration

  # Phase 5b: the member's persisted default CV PDF engine (`latex` or
  # `typst`). Nullable with no DB default so "never chosen" inherits the
  # installation default through Vutuv.Prefs, like every other pref column.
  def change do
    alter table(:users) do
      add(:cv_pdf_engine, :string)
    end
  end
end
