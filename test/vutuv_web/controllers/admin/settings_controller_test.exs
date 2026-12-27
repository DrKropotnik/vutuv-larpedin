defmodule VutuvWeb.Admin.SettingsControllerTest do
  # The installation's own flags (/admin/settings): one checkbox per flag on a
  # single form, admins only, saving takes effect on the next request.
  use VutuvWeb.ConnCase, async: true

  alias Vutuv.Settings

  describe "access control" do
    test "a logged-in non-admin gets a 403", %{conn: conn} do
      {conn, _user} = create_and_login_user(conn)

      assert conn |> get(~p"/admin/settings") |> response(403)
    end

    test "an anonymous visitor is redirected away", %{conn: conn} do
      assert redirected_to(get(conn, ~p"/admin/settings"))
    end
  end

  describe "index" do
    setup :login_admin

    test "shows the privacy flags with their current values", %{conn: conn} do
      body = conn |> get(~p"/admin/settings") |> html_response(200)

      assert body =~ "Instance settings"
      assert body =~ "Require admin approval for new registrations"
      assert body =~ "Hide profiles from visitors who are not logged in"
      assert body =~ "Hide the member directory from visitors who are not logged in"
      assert body =~ "Encrypt outbound mail to Web Key Directory keys"
      assert body =~ "Sign exported CV PDFs"
      # Shipped defaults: the privacy boxes unchecked; mirroring, the WKD
      # mail-encryption box and PDF signing checked.
      refute checkbox_checked?(body, "settings[registration_requires_approval]")
      refute checkbox_checked?(body, "settings[profiles_private]")
      refute checkbox_checked?(body, "settings[directory_private]")
      assert checkbox_checked?(body, "settings[wkd_email_encryption]")
      assert checkbox_checked?(body, "settings[pdf_signing]")
    end

    test "reflects a flag an operator already turned on", %{conn: conn} do
      {:ok, _} = Settings.put("registration_requires_approval", true)

      body = conn |> get(~p"/admin/settings") |> html_response(200)

      assert checkbox_checked?(body, "settings[registration_requires_approval]")
      refute checkbox_checked?(body, "settings[profiles_private]")
    end
  end

  describe "update" do
    setup :login_admin

    test "saves both flags and redirects back with a flash", %{conn: conn} do
      conn =
        put(conn, ~p"/admin/settings", %{
          "settings" => %{
            "registration_requires_approval" => "true",
            "profiles_private" => "true"
          }
        })

      assert redirected_to(conn) == ~p"/admin/settings"
      assert html_response(get(recycle(conn), ~p"/admin/settings"), 200) =~ "have been saved"

      assert Settings.registration_requires_approval?() == true
      assert Settings.profiles_private?() == true
    end

    test "an unchecked box (missing key) saves as false", %{conn: conn} do
      {:ok, _} = Settings.put("profiles_private", true)

      conn =
        put(conn, ~p"/admin/settings", %{
          "settings" => %{"registration_requires_approval" => "false"}
        })

      assert redirected_to(conn) == ~p"/admin/settings"

      assert Settings.registration_requires_approval?() == false
      # The hidden companion input in the form makes every key arrive; a key
      # that is still absent reads as false.
      assert Settings.profiles_private?() == false
    end
  end

  defp login_admin(%{conn: conn}) do
    {conn, admin} = create_and_login_admin(conn)
    {:ok, conn: conn, admin: admin}
  end
end
