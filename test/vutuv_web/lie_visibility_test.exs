defmodule VutuvWeb.LieVisibilityTest do
  @moduledoc """
  Phase 4g iv: the member's lie-visibility preferences.

    * `lie_profile_visibility` — shown | others (default) | hidden
    * `lie_in_cv` — shown (default) | hidden

  Under the shipped defaults an exaggeration mark is marked for the owner,
  withheld from visitors (including logged-out ones) and kept as plain text
  in CV downloads.
  """
  use VutuvWeb.ConnCase, async: true

  alias Vutuv.Accounts.User
  alias Vutuv.Repo
  alias VutuvWeb.CV
  alias VutuvWeb.CV.Html
  alias VutuvWeb.CV.JsonResume
  alias VutuvWeb.CV.Latex
  alias VutuvWeb.LieVisibility

  @text "revolutionäre Umsätze"
  @marked "Wir haben !!revolutionäre Umsätze!! erzielt."

  defp set_pref(user, key, value) do
    user
    |> Ecto.Changeset.change(%{key => value})
    |> Repo.update!()
  end

  defp cv_for(user), do: CV.build(Repo.get!(User, user.id))

  describe "resolution" do
    test "defaults: hidden from visitors, marked for the owner, stripped in CVs" do
      owner = insert_activated_user()

      assert LieVisibility.profile_mode(owner, nil) == :hide
      assert LieVisibility.profile_mode(owner, owner) == :mark
      assert LieVisibility.cv_mode(owner) == :strip
    end

    test "shown marks for everyone; hidden hides from the owner too" do
      owner = insert_activated_user()
      other = insert_activated_user()

      owner = set_pref(owner, :lie_profile_visibility, "shown")
      assert LieVisibility.profile_mode(owner, nil) == :mark
      assert LieVisibility.profile_mode(owner, other) == :mark

      owner = set_pref(owner, :lie_profile_visibility, "hidden")
      assert LieVisibility.profile_mode(owner, owner) == :hide
      assert LieVisibility.profile_mode(owner, nil) == :hide
    end

    test "cv hidden switches the export mode" do
      owner = insert_activated_user()
      owner = set_pref(owner, :lie_in_cv, "hidden")

      assert LieVisibility.cv_mode(owner) == :hide
    end
  end

  describe "profile prose" do
    test "default: the owner sees the mark, visitors do not see the words", %{conn: conn} do
      {owner_conn, owner} = create_and_login_user(conn)

      work =
        insert(:work_experience,
          user: owner,
          title: "Chef",
          organization: "Beispiel AG",
          description: @marked,
          start_year: 2020
        )

      work_path = ~p"/#{owner}/work_experiences/#{work}"

      owner_html = owner_conn |> get(work_path) |> html_response(200)
      assert owner_html =~ "markdown__lie"
      assert owner_html =~ @text

      visitor_html = build_conn() |> get(work_path) |> html_response(200)
      refute visitor_html =~ "markdown__lie"
      refute visitor_html =~ @text
      assert visitor_html =~ "Wir haben"
      assert visitor_html =~ "erzielt."

      list_path = ~p"/#{owner}/work_experiences"
      refute build_conn() |> get(list_path) |> html_response(200) =~ @text
    end

    test "shown: visitors see the marked span too", %{conn: _conn} do
      owner = insert_activated_user()
      owner = set_pref(owner, :lie_profile_visibility, "shown")

      work =
        insert(:work_experience,
          user: owner,
          title: "Chef",
          organization: "Beispiel AG",
          description: @marked,
          start_year: 2020
        )

      visitor_html =
        build_conn()
        |> get(~p"/#{owner}/work_experiences/#{work}")
        |> html_response(200)

      assert visitor_html =~ "markdown__lie"
      assert visitor_html =~ @text
    end

    test "hidden: even the owner does not see the marked words", %{conn: conn} do
      {owner_conn, owner} = create_and_login_user(conn)

      owner = set_pref(owner, :lie_profile_visibility, "hidden")

      work =
        insert(:work_experience,
          user: owner,
          title: "Chef",
          organization: "Beispiel AG",
          description: @marked,
          start_year: 2020
        )

      owner_html =
        owner_conn
        |> get(~p"/#{owner}/work_experiences/#{work}")
        |> html_response(200)

      refute owner_html =~ "markdown__lie"
      refute owner_html =~ @text
    end

    test "the headline follows the same preference", %{conn: conn} do
      {owner_conn, owner} = create_and_login_user(conn)
      owner = set_pref(owner, :headline, "Mit !!revolutionären Umsätzen!! prahlen")

      owner_html = owner_conn |> get(~p"/#{owner}") |> html_response(200)
      assert owner_html =~ "markdown__lie"
      assert owner_html =~ "revolutionären Umsätzen"

      visitor_html = build_conn() |> get(~p"/#{owner}") |> html_response(200)
      refute visitor_html =~ "markdown__lie"
      refute visitor_html =~ "revolutionären Umsätzen"
    end
  end

  describe "CV downloads" do
    test "default: the text stays in every format, the mark comes off" do
      owner = insert_activated_user()
      insert(:work_experience, user: owner, description: @marked, start_year: 2020)

      cv = cv_for(owner)
      assert cv.lie == :strip

      html = Html.render(cv)
      assert html =~ @text
      refute html =~ "markdown__lie"
      refute html =~ "!!"

      tex = Latex.render(cv)
      assert tex =~ ~S(revolution\"{a}re Ums\"{a}tze)
      refute tex =~ "!!"

      [%{"summary" => summary}] = JsonResume.render(cv) |> Jason.decode!() |> Map.get("work")
      assert summary =~ @text
      refute summary =~ "!!"
    end

    test "hidden: the marked words are left out of every CV format" do
      owner = insert_activated_user()
      insert(:work_experience, user: owner, description: @marked, start_year: 2020)
      set_pref(owner, :lie_in_cv, "hidden")

      cv = cv_for(owner)
      assert cv.lie == :hide

      html = Html.render(cv)
      refute html =~ @text
      assert html =~ "Wir haben"
      assert html =~ "erzielt."

      refute Latex.render(cv) =~ ~S(revolution\"{a}re Ums\"{a}tze)

      [%{"summary" => summary}] = JsonResume.render(cv) |> Jason.decode!() |> Map.get("work")
      refute summary =~ @text
      assert summary =~ "Wir haben"
    end
  end

  describe "the settings form" do
    test "saves both preferences", %{conn: conn} do
      {conn, user} = create_and_login_user(conn)

      conn =
        put(conn, ~p"/settings/privacy", %{
          "user" => %{"lie_profile_visibility" => "shown", "lie_in_cv" => "hidden"}
        })

      assert redirected_to(conn) == ~p"/settings/privacy"

      saved = Repo.get!(User, user.id)
      assert saved.lie_profile_visibility == "shown"
      assert saved.lie_in_cv == "hidden"
    end
  end
end
