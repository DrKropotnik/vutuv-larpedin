defmodule Vutuv.Repo.Migrations.AddDisplayNameToMessengers do
  use Ecto.Migration

  # An optional human-friendly name for a messenger contact (todo #14, Signal).
  # A Signal contact link (`https://signal.me/#…`) names neither the phone number
  # nor the username, so on its own it can only read as an action ("Open chat").
  # `display_name` lets the member show a username/handle instead while the link
  # still opens the messenger. Nullable and unused by the other providers'
  # address shapes, so it ships backward compatible in one deploy.
  def change do
    alter table(:messengers) do
      add(:display_name, :string)
    end
  end
end
