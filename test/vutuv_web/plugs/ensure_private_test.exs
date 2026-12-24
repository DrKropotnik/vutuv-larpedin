defmodule VutuvWeb.Plug.EnsurePrivateTest do
  # The instance-level privacy gate (`profiles_private`): while it is on, the
  # slug-routed member surfaces answer 403 to visitors who are not logged in,
  # with the members-only hint. The decided allowlist stays open: the CV
  # exports, ActivityPub dereferences, and every non-GET request.
  use VutuvWeb.ConnCase, async: true

  alias Vutuv.Accounts.User
  alias Vutuv.Settings
  alias VutuvWeb.Plug.EnsurePrivate

  setup do
    insert(:activated_user, username: "privateprobe")
    :ok
  end

  defp profiles_private_on, do: assert({:ok, _} = Settings.put("profiles_private", true))

  describe "with the flag off (the shipped default)" do
    test "an anonymous visitor sees the profile", %{conn: conn} do
      assert conn |> get("/privateprobe") |> response(200)
    end
  end

  describe "with the flag on" do
    setup do
      profiles_private_on()
      :ok
    end

    test "an anonymous visitor gets the 403 members-only card", %{conn: conn} do
      conn = get(conn, "/privateprobe")

      assert conn.status == 403
      assert conn.resp_body =~ "This profile is currently unavailable."
      assert conn.resp_body =~ "only visible to logged-in members"
      assert conn.resp_body =~ ~s(href="/login")
    end

    # AGENTS.md: the allowlist match is a path shape (`/:slug/cv…`), so test
    # the *other* two-segment shapes stay closed — a shape slip here would
    # silently publish half of a member's profile.
    test "other member sub-pages stay closed to anonymous visitors", %{conn: conn} do
      assert conn |> get("/privateprobe/work_experiences") |> response(403)
      assert conn |> get("/privateprobe/connections") |> response(403)
    end

    test "the agent-format siblings carry the same gate", %{conn: conn} do
      assert conn |> get("/privateprobe.md") |> response(403)
    end

    test "the CV builder, print view and downloads stay open", %{conn: conn} do
      assert conn |> get("/privateprobe/cv") |> response(200)
      assert conn |> get("/privateprobe/cv/print") |> response(200)
      assert conn |> get("/privateprobe/cv/download/html") |> response(200)
    end

    test "a logged-in member sees the profile", %{conn: conn} do
      {conn, _user} = create_and_login_user(conn)

      assert conn |> get("/privateprobe") |> response(200)
    end

    test "ActivityPub dereferences pass through to the actor document", %{conn: conn} do
      insert(:activated_user,
        username: "federatingprobe",
        fediverse_followers?: true
      )

      conn =
        conn
        |> put_req_header("accept", "application/activity+json")
        |> get("/federatingprobe")

      assert conn.status == 200
      assert get_resp_header(conn, "content-type") |> hd() =~ "application/activity+json"
    end

    test "the withheld hint is identical on every profile" do
      insert(:activated_user, username: "anotherprobe")

      first = get(build_conn(), "/privateprobe").resp_body
      second = get(build_conn(), "/anotherprobe").resp_body

      # Same card, so the page reveals nothing about any one account.
      assert first =~ "only visible to logged-in members"
      assert second =~ "only visible to logged-in members"
    end
  end

  # The gate's rule order, exercised directly: only anonymous GET/HEAD reads of
  # slug-routed pages are withheld. Writes keep their own authorization, so
  # the plug must not touch them (POST /:slug/fediverse/follow is anonymous
  # by design — "follow from your own server").
  describe "the plug in isolation" do
    setup do
      profiles_private_on()
      :ok
    end

    test "passes a POST through untouched" do
      conn =
        build_conn(:post, "/privateprobe/fediverse/follow")
        |> assign(:current_user, nil)
        |> EnsurePrivate.call([])

      refute conn.halted
    end

    test "halts an anonymous GET with the withheld card", %{conn: conn} do
      conn =
        conn
        |> assign(:current_user, nil)
        |> EnsurePrivate.call([])

      assert conn.halted
      assert conn.status == 403
    end

    test "passes a logged-in viewer through", %{conn: conn} do
      conn =
        conn
        |> assign(:current_user, %User{id: Ecto.UUID.generate()})
        |> EnsurePrivate.call([])

      refute conn.halted
    end
  end
end
