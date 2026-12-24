defmodule Vutuv.Repo.Migrations.AddPositionToCvSections do
  use Ecto.Migration

  # Phase 4f: the CV sections that used to sort strictly by date gain the same
  # nullable `:position` column the other reorderable profile lists carry.
  # NULLs stay legal and sort by the old date/name order, so legacy rows and a
  # row created between deploys keep working; the first move renumbers 1..n.
  @tables ~w(work_experiences educations publications qualifications job_references)a

  def up do
    for table <- @tables do
      alter table(table) do
        add(:position, :integer)
      end
    end
  end

  def down do
    for table <- @tables do
      alter table(table) do
        remove(:position)
      end
    end
  end
end
