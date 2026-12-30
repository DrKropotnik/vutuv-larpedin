defmodule VutuvWeb.ApiV2.CustomSectionsApiTest do
  use VutuvWeb.ConnCase

  alias Vutuv.ApiAuth
  alias Vutuv.Profiles.CustomSections

  setup %{conn: conn} do
    Vutuv.RateLimiter.reset()
    user = insert_activated_user()

    {:ok, write_token, _} =
      ApiAuth.create_pat(user, %{"name" => "rw", "scopes" => ["profile:write"]})

    {:ok, read_token, _} =
      ApiAuth.create_pat(user, %{"name" => "ro", "scopes" => ["profile:read"]})

    {:ok, conn: conn, user: user, write_token: write_token, read_token: read_token}
  end

  test "create/update/delete a section and its entries over the API", %{
    conn: conn,
    user: user,
    write_token: token
  } do
    conn =
      json_post(conn, token, "/api/2.0/me/custom_sections", %{
        title: "Interests",
        show_title: false,
        show_description: false
      })

    section = json_response(conn, 201)
    assert section["title"] == "Interests"
    assert section["show_title"] == false
    assert section["show_organization"] == true
    assert section["show_period"] == true
    assert section["show_description"] == false
    id = section["id"]

    conn =
      json_post(build_conn(), token, "/api/2.0/me/custom_sections/#{id}/entries", %{
        title: "Chess club",
        organization: "Local club"
      })

    entry = json_response(conn, 201)
    assert entry["title"] == "Chess club"

    conn =
      json_patch(build_conn(), token, "/api/2.0/me/custom_sections/#{id}", %{
        title: "Hobbies"
      })

    assert json_response(conn, 200)["title"] == "Hobbies"

    conn =
      json_patch(
        build_conn(),
        token,
        "/api/2.0/me/custom_sections/#{id}/entries/#{entry["id"]}",
        %{title: "Chess"}
      )

    assert json_response(conn, 200)["title"] == "Chess"

    conn =
      build_conn()
      |> authed(token)
      |> delete("/api/2.0/me/custom_sections/#{id}/entries/#{entry["id"]}")

    assert conn.status == 204

    conn = build_conn() |> authed(token) |> delete("/api/2.0/me/custom_sections/#{id}")
    assert conn.status == 204
    assert CustomSections.list_for_user(user.id) == []
  end

  test "another member cannot modify or delete my custom sections", %{
    user: user,
    write_token: token
  } do
    {:ok, section} = CustomSections.create_section(user.id, %{"title" => "Interests"})

    other = insert_activated_user()

    {:ok, other_token, _} =
      ApiAuth.create_pat(other, %{"name" => "rw", "scopes" => ["profile:write"]})

    conn =
      json_patch(build_conn(), other_token, "/api/2.0/me/custom_sections/#{section.id}", %{
        title: "Hijacked"
      })

    assert conn.status == 404

    conn =
      build_conn() |> authed(other_token) |> delete("/api/2.0/me/custom_sections/#{section.id}")

    assert conn.status == 404

    read = build_conn() |> authed(token) |> get("/api/2.0/users/#{user.username}/custom_sections")
    assert read.status == 200
  end

  test "the read endpoint lists sections with entries", %{
    conn: conn,
    user: user,
    read_token: token
  } do
    {:ok, section} = CustomSections.create_section(user.id, %{"title" => "Interests"})
    {:ok, _entry} = CustomSections.create_entry(section, %{"title" => "Chess club"})

    conn = get(authed(conn, token), "/api/2.0/users/#{user.username}/custom_sections")
    body = json_response(conn, 200)

    assert [%{"title" => "Interests", "entries" => [%{"title" => "Chess club"}]}] =
             body["sections"]
  end
end
