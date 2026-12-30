defmodule Vutuv.Repo.Migrations.AddLabelToSocialMediaAccounts do
  use Ecto.Migration

  # Phase 7 (todo #9): an optional display name for a social media account, so
  # a member can call their Mastodon profile "Work" or their GitHub profile
  # "Open source" while the provider keeps driving URL parsing, verification
  # and the feed-capable provider logic. Nullable and additive: existing rows
  # keep rendering exactly as before.
  def change do
    alter table(:social_media_accounts) do
      add(:label, :string)
    end
  end
end
