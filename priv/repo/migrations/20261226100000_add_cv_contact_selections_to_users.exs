defmodule Vutuv.Repo.Migrations.AddCvContactSelectionsToUsers do
  use Ecto.Migration

  # The member's selected CV contact rows per kind. nil keeps the historical
  # automatic default; an explicit array (including []) selects exactly those
  # rows for every CV format. The legacy cv_primary_* pointers stay as a
  # fallback for existing data.
  def change do
    alter table(:users) do
      add(:cv_email_ids, {:array, :binary_id})
      add(:cv_phone_ids, {:array, :binary_id})
      add(:cv_address_ids, {:array, :binary_id})
    end
  end
end
