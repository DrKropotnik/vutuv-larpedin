defmodule Vutuv.Accounts.RegistrationApprovalTest do
  # The registration-approval decision (`registration_requires_approval` in
  # Vutuv.Settings): the flag is read at the registration door, a pending
  # account stays hidden but may log in, refuses to federate, and the admin's
  # approve/reject at /admin/users lands through Accounts with an email.
  use VutuvWeb.ConnCase, async: true

  import Swoosh.TestAssertions

  alias Vutuv.Accounts
  alias Vutuv.Accounts.User
  alias Vutuv.Fediverse
  alias Vutuv.Moderation
  alias Vutuv.Settings

  describe "the flag is read at the door" do
    test "a registration arrives pending while the installation requires approval", %{
      conn: conn
    } do
      {:ok, _} = Settings.put("registration_requires_approval", true)

      {:ok, user} = Accounts.register_user(conn, registration_attrs("pending"))

      assert user.approval_pending?
    end

    test "a registration arrives approved by default", %{conn: conn} do
      {:ok, user} = Accounts.register_user(conn, registration_attrs("plain"))

      refute user.approval_pending?
    end

    test "toggling the flag later never retroactively holds members" do
      user = insert(:activated_user)

      {:ok, _} = Settings.put("registration_requires_approval", true)

      refute Accounts.get_user(user.id).approval_pending?
    end
  end

  describe "a pending account" do
    setup do
      %{user: insert(:activated_user, approval_pending?: true)}
    end

    test "stays hidden like a frozen account", %{user: user} do
      assert Moderation.account_hidden?(user)
      refute Moderation.profile_visible_to?(user, nil)
      # Reversible hold: the honest status is 403, not 404 or 410.
      assert Moderation.withheld_status(user) == 403
    end

    test "may still log in", %{user: user} do
      assert Moderation.login_block(user) == nil
    end

    test "refuses to federate until approved", %{user: user} do
      federating = %{user | fediverse_followers?: true, email_confirmed?: true}

      refute Fediverse.federated?(federating)
    end
  end

  describe "Accounts.approve_registration/1" do
    test "lifts the flag and emails the member" do
      user = insert(:activated_user, approval_pending?: true)
      insert(:email, user: user)

      assert {:ok, approved} = Accounts.approve_registration(user)

      refute approved.approval_pending?
      refute Accounts.get_user(user.id).approval_pending?

      # The fun's last expression is its return value, so the decisive check
      # goes last (a trailing `refute` would make the fun return false).
      assert_email_sent(fn email ->
        refute email.subject =~ "not approved"
        assert email.subject =~ "approved"
      end)
    end

    test "mints the actor of a federating member at the first yes" do
      user =
        insert(:activated_user,
          approval_pending?: true,
          fediverse_followers?: true
        )

      insert(:email, user: user)

      refute Fediverse.federated?(user)

      assert {:ok, _approved} = Accounts.approve_registration(user)

      approved = Accounts.get_user(user.id)
      assert Fediverse.federated?(approved)
      assert Fediverse.get_actor(approved)
    end
  end

  describe "Accounts.reject_registration/1" do
    test "deactivates for good — restorable — and emails the member" do
      user = insert(:activated_user, approval_pending?: true)
      insert(:email, user: user)

      assert {:ok, rejected} = Accounts.reject_registration(user)

      refute rejected.approval_pending?
      assert rejected.deactivated_at

      stored = Accounts.get_user(user.id)
      assert stored.deactivated_at
      # The permanent-gone status every deactivated account carries.
      assert Moderation.withheld_status(stored) == 410

      assert_email_sent(fn email -> assert email.subject =~ "not approved" end)
    end

    test "an admin can restore a rejected registration" do
      user = insert(:activated_user, approval_pending?: true)
      insert(:email, user: user)

      {:ok, _} = Accounts.reject_registration(user)
      {:ok, restored} = Accounts.admin_restore_user(user)

      refute restored.deactivated_at
      refute Moderation.account_hidden?(Accounts.get_user(user.id))
    end
  end

  # The predicate the whole hidden-account machinery shares; the registration
  # arm must not disturb the others.
  test "account_hidden?/1 still fires for the established states alone" do
    assert Moderation.account_hidden?(%User{frozen_at: NaiveDateTime.utc_now(:second)})
    assert Moderation.account_hidden?(%User{deactivated_at: NaiveDateTime.utc_now(:second)})
    refute Moderation.account_hidden?(%User{})
  end
end
