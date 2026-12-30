defmodule Vutuv.Repo.Migrations.AddCvPrimaryContactsToUsers do
  use Ecto.Migration

  # The member's chosen contact row for each CV contact kind. Nullable: no
  # choice keeps the historical behaviour (every visible contact for HTML and
  # the first visible one for the single-line formats). Deleting the chosen
  # row clears the pointer.
  def change do
    alter table(:users) do
      add(
        :cv_primary_email_id,
        references(:emails, on_delete: :nilify_all, type: :binary_id)
      )

      add(
        :cv_primary_phone_id,
        references(:phone_numbers, on_delete: :nilify_all, type: :binary_id)
      )

      add(
        :cv_primary_address_id,
        references(:addresses, on_delete: :nilify_all, type: :binary_id)
      )
    end
  end
end
