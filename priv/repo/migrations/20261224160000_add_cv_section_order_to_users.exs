defmodule Vutuv.Repo.Migrations.AddCvSectionOrderToUsers do
  use Ecto.Migration

  # The member's chosen order of whole CV sections. Nullable: nil keeps the
  # shipped order (work categories, then education categories, then custom
  # sections). Keys are the CV section keys already used by the builder's
  # hide selection (category slugs and `custom:<id>`); unknown or stale keys
  # are ignored when the order is applied.
  def change do
    alter table(:users) do
      add(:cv_section_order, {:array, :string})
    end
  end
end
