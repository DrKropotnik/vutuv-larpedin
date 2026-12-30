defmodule Vutuv.Repo.Migrations.AddApprovalPendingToUsers do
  use Ecto.Migration

  # Registrations that arrive while the installation requires admin approval
  # (`registration_requires_approval` in Vutuv.Settings) wait here: the account
  # exists and its PIN may be confirmed, but the profile stays hidden from
  # everyone but the owner and admins — `Vutuv.Moderation.account_hidden?/1`
  # reads this flag, the same arm that hides a frozen account — until an admin
  # approves or rejects it at /admin/users. Every existing row defaults to
  # false: turning the setting on never retroactively holds current members.
  def change do
    alter table(:users) do
      add(:approval_pending?, :boolean, null: false, default: false)
    end
  end
end
