defmodule VutuvWeb.CvSectionReorderTest do
  @moduledoc """
  Phase 4f: the date-ordered CV sections (experience, education, publications,
  certificates, employment references) accept a manual order. Until the first
  arrow press every `position` is NULL and the familiar date order still
  applies; a move renumbers the section 1..n, and an arrow at the edge is a
  no-op that leaves the stored order alone.
  """
  use VutuvWeb.ConnCase, async: true

  import Ecto.Query
  import Vutuv.Factory

  alias Vutuv.Profiles.Education
  alias Vutuv.Profiles.Publication
  alias Vutuv.Profiles.Qualification
  alias Vutuv.Profiles.WorkExperience
  alias Vutuv.References
  alias Vutuv.References.JobReference

  setup %{conn: conn} do
    {conn, user} = create_and_login_user(conn)
    %{conn: conn, user: user}
  end

  defp move(conn, path, direction), do: post(conn, path <> "?direction=" <> direction)

  # The arrow controls post to the section's move route; the rendered href is
  # the only thing worth asserting here, so build it exactly the way the
  # templates do.
  defp move_href(path, direction), do: path <> "/move?direction=" <> direction

  defp work_order(user, kind \\ "employment") do
    WorkExperience
    |> where([w], w.user_id == ^user.id and w.kind == ^kind)
    |> WorkExperience.order_by_date()
    |> select([w], w.title)
    |> Repo.all()
  end

  defp education_order(user) do
    Education
    |> where([e], e.user_id == ^user.id)
    |> Education.order_by_date()
    |> select([e], e.school)
    |> Repo.all()
  end

  defp publication_order(user) do
    Publication
    |> where([p], p.user_id == ^user.id)
    |> Publication.ordered()
    |> select([p], p.title)
    |> Repo.all()
  end

  defp qualification_order(user) do
    Qualification
    |> where([q], q.user_id == ^user.id)
    |> Qualification.ordered()
    |> select([q], q.name)
    |> Repo.all()
  end

  describe "work experiences" do
    setup %{user: user} do
      older =
        insert(:work_experience,
          user: user,
          title: "Older role",
          start_year: 2010,
          end_year: 2012
        )

      newer =
        insert(:work_experience,
          user: user,
          title: "Newer role",
          start_year: 2020,
          end_year: 2022
        )

      %{older: older, newer: newer}
    end

    test "the manage page renders arrow controls", %{conn: conn, older: older} do
      html = conn |> get(~p"/settings/work_experiences") |> html_response(200)

      assert html =~ move_href(~p"/settings/work_experiences/#{older}", "up")
      assert html =~ move_href(~p"/settings/work_experiences/#{older}", "down")
    end

    test "moving swaps the entries and stores positions", %{
      conn: conn,
      user: user,
      older: older
    } do
      assert work_order(user) == ["Newer role", "Older role"]

      conn = move(conn, ~p"/settings/work_experiences/#{older}/move", "up")
      assert redirected_to(conn) == ~p"/settings/work_experiences"

      assert work_order(user) == ["Older role", "Newer role"]
      assert Repo.get!(WorkExperience, older.id).position == 1
    end

    test "moving past the edge is a no-op", %{conn: conn, user: user, newer: newer} do
      conn = move(conn, ~p"/settings/work_experiences/#{newer}/move", "up")

      assert redirected_to(conn) == ~p"/settings/work_experiences"
      assert work_order(user) == ["Newer role", "Older role"]
      assert Enum.all?(Repo.all(Ecto.assoc(user, :work_experiences)), &is_nil(&1.position))
    end

    test "a move only renumbers the entry's own kind", %{conn: conn, user: user, older: older} do
      internship =
        insert(:work_experience,
          user: user,
          title: "Internship",
          kind: "internship",
          start_year: 2021,
          end_year: 2021
        )

      move(conn, ~p"/settings/work_experiences/#{older}/move", "up")

      assert Repo.get!(WorkExperience, internship.id).position == nil
      assert work_order(user, "internship") == ["Internship"]
    end

    test "a member cannot move another member's entry", %{conn: conn} do
      foreign =
        insert(:work_experience,
          user: insert(:user),
          title: "Foreign role",
          start_year: 2020,
          end_year: 2022
        )

      conn = move(conn, ~p"/settings/work_experiences/#{foreign}/move", "up")
      assert html_response(conn, 404)
      assert Repo.get!(WorkExperience, foreign.id).position == nil
    end
  end

  describe "educations" do
    setup %{user: user} do
      older =
        insert(:education, user: user, school: "Old School", start_year: 2000, end_year: 2004)

      newer =
        insert(:education, user: user, school: "New School", start_year: 2010, end_year: 2014)

      %{older: older, newer: newer}
    end

    test "the manage page renders arrow controls", %{conn: conn, newer: newer} do
      html = conn |> get(~p"/settings/educations") |> html_response(200)

      assert html =~ move_href(~p"/settings/educations/#{newer}", "down")
    end

    test "moving down swaps and persists", %{conn: conn, user: user, newer: newer} do
      # Newest end year first, so the 2014 degree leads.
      assert education_order(user) == ["New School", "Old School"]

      conn = move(conn, ~p"/settings/educations/#{newer}/move", "down")
      assert redirected_to(conn) == ~p"/settings/educations"

      assert education_order(user) == ["Old School", "New School"]
      assert Repo.get!(Education, newer.id).position == 2
    end

    test "an edge move keeps the date order and writes no position", %{
      conn: conn,
      user: user,
      newer: newer
    } do
      move(conn, ~p"/settings/educations/#{newer}/move", "up")

      assert education_order(user) == ["New School", "Old School"]
      assert Repo.get!(Education, newer.id).position == nil
    end
  end

  describe "publications" do
    setup %{user: user} do
      older = insert(:publication, user: user, title: "Old paper", published_year: 2010)
      newer = insert(:publication, user: user, title: "New paper", published_year: 2020)
      %{older: older, newer: newer}
    end

    test "the manage page renders arrow controls", %{conn: conn, older: older} do
      html = conn |> get(~p"/settings/publications") |> html_response(200)

      assert html =~ move_href(~p"/settings/publications/#{older}", "up")
    end

    test "moving persists and the public index honors it", %{conn: conn, user: user, older: older} do
      move(conn, ~p"/settings/publications/#{older}/move", "up")

      assert publication_order(user) == ["Old paper", "New paper"]

      public = build_conn() |> get(~p"/#{user}/publications") |> html_response(200)
      {old_pos, _} = :binary.match(public, "Old paper")
      {new_pos, _} = :binary.match(public, "New paper")
      assert old_pos < new_pos
    end

    test "an out-of-range move is a no-op", %{conn: conn, user: user, older: older} do
      # The 2010 paper is already last; moving it down changes nothing.
      conn = move(conn, ~p"/settings/publications/#{older}/move", "down")
      assert redirected_to(conn) == ~p"/settings/publications"

      assert publication_order(user) == ["New paper", "Old paper"]
      assert Repo.get!(Publication, older.id).position == nil
    end
  end

  describe "qualifications" do
    test "moving swaps within the ordered list", %{conn: conn, user: user} do
      older = insert(:qualification, user: user, name: "Old cert", awarded_year: 2010)
      insert(:qualification, user: user, name: "New cert", awarded_year: 2022)

      html = conn |> get(~p"/settings/qualifications") |> html_response(200)
      assert html =~ move_href(~p"/settings/qualifications/#{older}", "up")

      move(conn, ~p"/settings/qualifications/#{older}/move", "up")

      assert qualification_order(user) == ["Old cert", "New cert"]
      assert Repo.get!(Qualification, older.id).position == 1
    end

    test "an expired credential still orders by position inside its group", %{
      conn: conn,
      user: user
    } do
      valid = insert(:qualification, user: user, name: "Current cert", awarded_year: 2022)

      expired =
        insert(:qualification,
          user: user,
          name: "Lapsed cert",
          awarded_year: 2010,
          expires_year: 2012
        )

      move(conn, ~p"/settings/qualifications/#{expired}/move", "up")

      assert qualification_order(user) == ["Lapsed cert", "Current cert"]

      # The profile splits valid entries first, so the group still wins.
      grouped =
        Qualification
        |> where([q], q.user_id == ^user.id)
        |> Qualification.valid_first()
        |> Qualification.ordered()
        |> select([q], q.name)
        |> Repo.all()

      assert grouped == ["Current cert", "Lapsed cert"]
      # The move renumbered the whole section, so the untouched credential
      # carries the position it now sits at.
      assert Repo.get!(Qualification, valid.id).position == 2
    end
  end

  describe "job references" do
    test "moving swaps entries in the owner list", %{conn: conn, user: user} do
      older =
        insert(:job_reference, user: user, title: "Old reference", issued_on: ~D[2015-01-01])

      insert(:job_reference, user: user, title: "New reference", issued_on: ~D[2022-01-01])

      html = conn |> get(~p"/settings/job_references") |> html_response(200)
      assert html =~ move_href(~p"/settings/job_references/#{older}", "up")

      move(conn, ~p"/settings/job_references/#{older}/move", "up")

      assert References.list_job_references(user) |> Enum.map(& &1.title) == [
               "Old reference",
               "New reference"
             ]

      assert Repo.get!(JobReference, older.id).position == 1
    end
  end
end
