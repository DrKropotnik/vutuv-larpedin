defmodule VutuvWeb.SettingsTranslationsTest do
  @moduledoc """
  The /settings/translations editor (phase 9 first slice): every
  translatable element of the member's own profile with its original and its
  French translation side by side, per-element save forms, and the
  completeness counts. The write path is guarded: a subject that is not the
  member's own, or a field outside the catalogue, changes nothing.
  """
  use VutuvWeb.ConnCase

  alias Vutuv.ProfileTranslations
  alias Vutuv.Profiles.ProfileTranslation
  alias Vutuv.Repo

  defp login_with_work(conn) do
    {conn, user} = create_and_login_user(conn)

    # The registration carries no last name; the fixture sets one so the
    # identity group's translatable-field count (and the completeness total)
    # is the same on every run.
    user =
      user
      |> change(%{last_name: "Test"})
      |> Repo.update!()

    work =
      insert(:work_experience,
        user: user,
        title: "Senior Developer",
        organization: "ACME GmbH",
        kind: "employment"
      )

    {conn, user, work}
  end

  test "the page lists the member's elements with originals and translations", %{conn: conn} do
    {conn, user, work} = login_with_work(conn)

    assert {:ok, _rows} =
             ProfileTranslations.put_fields(user, "work_experience", to_string(work.id), "fr", %{
               "title" => "Développeuse senior"
             })

    body = conn |> get(~p"/settings/translations") |> html_response(200)

    # The element groups and the element's own label …
    assert body =~ "Name &amp; tagline"
    assert body =~ "Work experience"
    assert body =~ "Senior Developer, ACME GmbH"
    # … the original text beside each field …
    assert body =~ "Senior Developer"
    # … and the French inputs, prefilled with the stored translation.
    assert body =~ ~s(name="translation[texts][title]")
    assert body =~ "Développeuse senior"
    # The completeness counts: one of the work entry's three fields, and the
    # member's two identity fields, hold content.
    assert body =~ "1/3 translated"
    assert body =~ "1 of 5 fields translated"
  end

  test "saving writes the translation and clears blank fields", %{conn: conn} do
    {conn, user, work} = login_with_work(conn)

    conn =
      put(conn, ~p"/settings/translations", %{
        "translation" => %{
          "subject_kind" => "work_experience",
          "subject_id" => to_string(work.id),
          "texts" => %{"title" => "Développeuse senior", "organization" => "ACME"}
        }
      })

    assert redirected_to(conn) == ~p"/settings/translations"

    translations = ProfileTranslations.fetch(user.id, "fr")
    assert translations[{"work_experience", work.id, "title"}] == "Développeuse senior"
    assert translations[{"work_experience", work.id, "organization"}] == "ACME"

    # A blank field clears its row again — the element falls back to English.
    conn
    |> recycle()
    |> put(~p"/settings/translations", %{
      "translation" => %{
        "subject_kind" => "work_experience",
        "subject_id" => to_string(work.id),
        "texts" => %{"title" => "", "organization" => "ACME"}
      }
    })

    translations = ProfileTranslations.fetch(user.id, "fr")
    refute Map.has_key?(translations, {"work_experience", work.id, "title"})
    assert translations[{"work_experience", work.id, "organization"}] == "ACME"
  end

  test "a subject that is not the member's own changes nothing", %{conn: conn} do
    {conn, user, _work} = login_with_work(conn)
    stranger = insert(:activated_user)

    foreign =
      insert(:work_experience, user: stranger, title: "Foreign", organization: "Corp")

    conn =
      put(conn, ~p"/settings/translations", %{
        "translation" => %{
          "subject_kind" => "work_experience",
          "subject_id" => to_string(foreign.id),
          "texts" => %{"title" => "X"}
        }
      })

    assert redirected_to(conn) == ~p"/settings/translations"
    assert Repo.aggregate(ProfileTranslation, :count, :id) == 0
    assert ProfileTranslations.fetch(user.id, "fr") == %{}
  end

  test "a field outside the catalogue changes nothing", %{conn: conn} do
    {conn, _user, work} = login_with_work(conn)

    conn =
      put(conn, ~p"/settings/translations", %{
        "translation" => %{
          "subject_kind" => "work_experience",
          "subject_id" => to_string(work.id),
          "texts" => %{"kind" => "employment"}
        }
      })

    assert redirected_to(conn) == ~p"/settings/translations"
    assert Repo.aggregate(ProfileTranslation, :count, :id) == 0
  end
end
