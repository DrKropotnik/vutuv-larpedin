defmodule Vutuv.CvSelectionTest do
  @moduledoc """
  The builder's per-item selection sink: `hide_keys/2` derives the starting
  hide set from the persisted `auto_hide?` flags, `persist/3` writes the
  current selection back onto every item (and the user's identity columns) on
  an explicit save.
  """
  use Vutuv.DataCase

  import Ecto.Query

  alias Vutuv.Accounts.Email
  alias Vutuv.Accounts.User
  alias Vutuv.CvSelection
  alias Vutuv.Profiles.Language
  alias Vutuv.Profiles.WorkExperience
  alias Vutuv.Repo
  alias VutuvWeb.CV

  # A minimal CV map for the pure `hide_keys/2` derivations: only the keys the
  # derivation reads need to be present.
  defp cv(overrides \\ %{}) do
    Map.merge(
      %{
        sections: [],
        skills: [],
        links: [],
        qualifications: [],
        languages: [],
        publications: [],
        social_media: []
      },
      overrides
    )
  end

  describe "hide_keys/2" do
    test "the identity columns on the user become their keys" do
      user = insert(:user, auto_hide_name?: true, auto_hide_birthdate?: true)

      keys = CvSelection.hide_keys(cv(), user)

      assert MapSet.member?(keys, "name")
      assert MapSet.member?(keys, "birthdate")
      refute MapSet.member?(keys, "photo")
      refute MapSet.member?(keys, "headline")
    end

    test "a contact kind is hidden only when every row of that kind is flagged" do
      user = insert(:user)
      insert(:email, user: user, auto_hide?: true)

      # One of two flagged: the kind still shows (the visible row renders).
      insert(:email, user: user)
      user = Repo.preload(user, :emails)
      refute MapSet.member?(CvSelection.hide_keys(cv(), user), "email")

      # Flag the rest too: the whole kind is hidden.
      Repo.update_all(
        from(e in Email, where: e.auto_hide? == false),
        set: [auto_hide?: true]
      )

      user = Repo.preload(user, :emails, force: true)
      assert MapSet.member?(CvSelection.hide_keys(cv(), user), "email")
    end

    test "a card key is hidden only when every item of that card is flagged" do
      user = insert(:user)

      refute MapSet.member?(
               CvSelection.hide_keys(cv(%{skills: [%{auto_hide?: false}]}), user),
               "tags"
             )

      assert MapSet.member?(
               CvSelection.hide_keys(
                 cv(%{skills: [%{auto_hide?: true}, %{auto_hide?: true}]}),
                 user
               ),
               "tags"
             )
    end

    test "a section key is hidden only when every entry is flagged" do
      user = insert(:user)
      section = %{key: "employment", entries: [%{id: "a", auto_hide?: false}]}

      refute MapSet.member?(CvSelection.hide_keys(cv(%{sections: [section]}), user), "employment")

      section = %{key: "employment", entries: [%{id: "a", auto_hide?: true}]}
      assert MapSet.member?(CvSelection.hide_keys(cv(%{sections: [section]}), user), "employment")
    end

    test "every individually flagged entry contributes its id" do
      user = insert(:user)

      cv =
        cv(%{
          sections: [
            %{
              key: "employment",
              entries: [
                %{id: "keep", auto_hide?: false},
                %{id: "drop", auto_hide?: true}
              ]
            }
          ]
        })

      keys = CvSelection.hide_keys(cv, user)

      assert MapSet.member?(keys, "drop")
      refute MapSet.member?(keys, "keep")
    end
  end

  describe "persist/3" do
    test "writes the hide set onto the entries, the card rows and the contacts" do
      user = insert(:user, email_confirmed?: true)

      work =
        insert(:work_experience, user: user, title: "Dev", kind: "employment", start_year: 2020)

      language = insert(:language, user: user, language_code: "en", proficiency: "c2")
      email = insert(:email, user: user, value: "sink@example.com")

      cv = CV.build(user)

      assert {:ok, _user} =
               CvSelection.persist(user, cv, MapSet.new([work.id, "languages", "email"]))

      assert Repo.get!(WorkExperience, work.id).auto_hide?
      # The card key hides every language row.
      assert Repo.get!(Language, language.id).auto_hide?

      # The contact goes through its cv_changeset, so auto_hide? stays in
      # lockstep with the member display mode.
      reloaded = Repo.get!(Email, email.id)
      assert reloaded.auto_hide?
      assert reloaded.cv_member_display == "hidden"
    end

    test "unticking writes auto_hide? false back onto the items" do
      user = insert(:user, email_confirmed?: true)

      work =
        insert(:work_experience,
          user: user,
          title: "Dev",
          kind: "employment",
          start_year: 2020,
          auto_hide?: true
        )

      cv = CV.build(user)

      assert {:ok, _user} = CvSelection.persist(user, cv, MapSet.new())

      refute Repo.get!(WorkExperience, work.id).auto_hide?
    end

    test "a section key hides every entry in it" do
      user = insert(:user, email_confirmed?: true)

      work =
        insert(:work_experience,
          user: user,
          title: "Dev",
          kind: "employment",
          start_year: 2020
        )

      cv = CV.build(user)

      assert {:ok, _user} = CvSelection.persist(user, cv, MapSet.new(["employment"]))

      assert Repo.get!(WorkExperience, work.id).auto_hide?
    end

    test "the identity columns follow their keys" do
      user = insert(:user)
      cv = CV.build(user)

      assert {:ok, _user} = CvSelection.persist(user, cv, MapSet.new(["name", "photo"]))

      reloaded = Repo.get!(User, user.id)
      assert reloaded.auto_hide_name?
      assert reloaded.auto_hide_photo?
      refute reloaded.auto_hide_headline?
      refute reloaded.auto_hide_birthdate?
    end

    test "a row deleted since the builder loaded is skipped, not raised" do
      user = insert(:user, email_confirmed?: true)

      work =
        insert(:work_experience, user: user, title: "Dev", kind: "employment", start_year: 2020)

      cv = CV.build(user)
      Repo.delete!(work)

      assert {:ok, _user} = CvSelection.persist(user, cv, MapSet.new([work.id]))
    end
  end
end
