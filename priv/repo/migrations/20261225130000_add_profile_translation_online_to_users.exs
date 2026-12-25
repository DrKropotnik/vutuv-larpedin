defmodule Vutuv.Repo.Migrations.AddProfileTranslationOnlineToUsers do
  use Ecto.Migration

  # Phase 9 first slice: the member's consent for online translation services
  # to read their profile text when suggesting translations (`Vutuv.Prefs`,
  # group :privacy).
  #
  # Nullable with **no** DB default, like every other pref column: NULL means
  # "inherit the installation default" (/admin/preferences), and the shipped
  # default (off) lives only in the registry — so "never touched" stays
  # distinguishable from "chose the shipped value". A plain nullable column is
  # an additive, N-1-compatible change: the release currently serving traffic
  # never reads it.
  def change do
    alter table(:users) do
      add(:profile_translation_online?, :boolean)
    end
  end
end
