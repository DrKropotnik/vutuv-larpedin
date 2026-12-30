defmodule Vutuv.Repo.Migrations.AddFacultyToEducations do
  use Ecto.Migration

  def change do
    alter table(:educations) do
      add(:faculty, :string)
    end
  end
end
