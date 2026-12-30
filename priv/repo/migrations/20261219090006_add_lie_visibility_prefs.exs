defmodule Vutuv.Repo.Migrations.AddLieVisibilityPrefs do
  use Ecto.Migration

  # Phase 4g, part (iv): two member preferences decide what the exaggeration
  # mark (`!!text!!`, `<lie>text</lie>`, `<larp>text</larp>`) does per surface.
  # `lie_profile_visibility` selects shown | others | hidden and
  # `lie_in_cv` selects shown | hidden. Nullable with no default, like every
  # other Vutuv.Prefs column, so an untouched member follows the installation
  # default from the registry.
  def up do
    alter table(:users) do
      add(:lie_profile_visibility, :string)
      add(:lie_in_cv, :string)
    end
  end

  def down do
    alter table(:users) do
      remove(:lie_profile_visibility)
      remove(:lie_in_cv)
    end
  end
end
