defmodule VutuvWeb.MirrorControllerTest do
  use VutuvWeb.ConnCase, async: true

  test "the mirror page requires a login", %{conn: conn} do
    conn = get(conn, ~p"/settings/mirrors")
    # RequireLogin sends an anonymous visitor to the installation root.
    assert redirected_to(conn) == ~p"/"
  end

  test "the mirror page renders for a member", %{conn: conn} do
    {conn, _user} = create_and_login_user(conn)

    html = conn |> get(~p"/settings/mirrors") |> html_response(200)

    assert html =~ "Mirrors"
    assert html =~ "Track as mirror"
    assert html =~ "mirror[profile_url]"
  end

  test "tracking a non-https URL flashes an error and stays on the page", %{conn: conn} do
    {conn, _user} = create_and_login_user(conn)

    # http:// fails the scheme check before any probe, so this never touches
    # the network.
    conn =
      conn
      |> post(~p"/settings/mirrors", %{mirror: %{profile_url: "http://example.com/ada"}})

    assert redirected_to(conn) == ~p"/settings/mirrors"

    conn = get(recycle(conn), ~p"/settings/mirrors")
    assert html_response(conn, 200) =~ "must be an https"
  end

  test "the preview route requires a login", %{conn: conn} do
    conn = post(conn, ~p"/settings/mirrors/00000000-0000-0000-0000-000000000000/preview")
    assert redirected_to(conn) == ~p"/"
  end

  test "the page offers Check for changes, not a silent Sync now", %{conn: conn} do
    {conn, _user} = create_and_login_user(conn)

    html = conn |> get(~p"/settings/mirrors") |> html_response(200)

    assert html =~ "Check for changes"
    refute html =~ "Sync now"
  end
end
