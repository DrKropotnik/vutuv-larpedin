defmodule Vutuv.Repo.Migrations.AddPublicToPhoneNumbers do
  use Ecto.Migration

  def change do
    alter table(:phone_numbers) do
      # Privacy by default, mirroring `emails.public?`: existing rows become
      # owner-only until the member explicitly opts a number in.
      add(:public?, :boolean, null: false, default: false)
    end
  end
end
