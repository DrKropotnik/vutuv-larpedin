defmodule VutuvWeb.SiteThemeTest do
  use VutuvWeb.ConnCase, async: false

  alias Vutuv.Accounts.User
  alias Vutuv.Prefs
  alias Vutuv.Prefs.Cache

  test "an anonymous visitor gets the installation default theme", %{conn: conn} do
    html = conn |> get(~p"/") |> html_response(200)

    assert html =~ ~s(<html lang="en" data-site-theme="vutuv">)
    assert html =~ ~s(<title data-default="vutuv">)
  end

  test "a member's own choice brands the shell and title", %{conn: conn} do
    {conn, user} = create_and_login_user(conn)

    user
    |> Ecto.Changeset.change(%{site_theme: "larpedin"})
    |> Repo.update!()

    html = conn |> get(~p"/settings/preferences") |> html_response(200)

    assert html =~ ~s(data-site-theme="larpedin")
    assert html =~ "LarpedIn"
    assert html =~ "The LinkedIn for Larpers"
    assert html =~ "Mark it as a larp"
    assert html =~ ~s(data-lie-hint)
    assert html =~ ~s(href="https://larp.edin.eepy.page")
  end

  test "the installation default reaches a member who has not chosen", %{conn: conn} do
    Cache.store(Map.put(Prefs.shipped_defaults(), :site_theme, "lockedin"))
    on_exit(fn -> Cache.clear() end)

    html = conn |> get(~p"/") |> html_response(200)

    assert html =~ ~s(data-site-theme="lockedin")
    assert html =~ "LockedIn"
  end

  test "a pinned theme domain wins over the member's choice", %{conn: conn} do
    {conn, user} = create_and_login_user(conn)

    user
    |> Ecto.Changeset.change(%{site_theme: "vutuv"})
    |> Repo.update!()

    html =
      conn
      |> recycle()
      |> then(&%{&1 | host: "larp.edin.eepy.page"})
      |> get(~p"/settings/preferences")
      |> html_response(200)

    assert html =~ ~s(data-site-theme="larpedin")
  end

  test "the CV advertises the profile owner's pinned theme domain" do
    user = insert(:activated_user, site_theme: "larpedin")

    assert VutuvWeb.CV.build(user).profile_url ==
             "https://larp.edin.eepy.page/#{user.username}"
  end

  test "a member saves and resets their site theme", %{conn: conn} do
    {conn, user} = create_and_login_user(conn)

    conn =
      put(conn, ~p"/settings/site_theme", %{"user" => %{"site_theme" => "larpedin"}})

    assert redirected_to(conn) == ~p"/settings/preferences"
    assert Repo.get!(User, user.id).site_theme == "larpedin"

    conn = post(conn, ~p"/settings/site_theme/reset")

    assert redirected_to(conn) == ~p"/settings/preferences"
    assert Repo.get!(User, user.id).site_theme == nil
  end
end
