defmodule Vutuv.ProfileTranslationsTest do
  # Phase 9 first slice: the per-element profile translations behind the
  # French alternate profile — the catalogue, the locale overlay with its
  # English fallback, the editor's element groups and completeness counts,
  # and the guarded write path.
  use Vutuv.DataCase, async: true

  alias Vutuv.ProfileTranslations
  alias Vutuv.Profiles.CustomSections
  alias Vutuv.Profiles.ProfileTranslation
  alias Vutuv.Profiles.WorkExperience
  alias Vutuv.Repo

  defp owner do
    insert(:activated_user, first_name: "Erika", last_name: "Beispiel")
  end

  defp seed_work(user, attrs \\ %{}) do
    insert(
      :work_experience,
      Map.merge(
        %{user: user, title: "Senior Developer", organization: "ACME GmbH"},
        attrs
      )
    )
  end

  defp put_fr!(user, kind, subject_id, field, text) do
    assert {:ok, _rows} =
             ProfileTranslations.put_fields(user, kind, subject_id, "fr", %{field => text})
  end

  describe "the catalogue" do
    test "covers the profile's text elements and their fields" do
      assert ProfileTranslations.kinds() == [
               "user",
               "work_experience",
               "education",
               "qualification",
               "publication",
               "url",
               "social_media_account",
               "custom_section",
               "custom_section_entry",
               "language"
             ]

      assert ProfileTranslations.fields("work_experience") == ~w(title organization description)

      assert ProfileTranslations.fields("education") ==
               ~w(school degree faculty field_of_study description)

      assert ProfileTranslations.translatable?("work_experience", "title")
      refute ProfileTranslations.translatable?("work_experience", "kind")
      refute ProfileTranslations.translatable?("no_such_kind", "title")

      assert ProfileTranslations.original_locale() == "en"
    end
  end

  describe "fetch/2" do
    test "the original and absent locales fetch nothing" do
      user = owner()
      work = seed_work(user)
      put_fr!(user, "work_experience", to_string(work.id), "title", "Entwickler")

      assert ProfileTranslations.fetch(user.id, "en") == %{}
      assert ProfileTranslations.fetch(user.id, nil) == %{}
      assert ProfileTranslations.fetch(user.id, "") == %{}

      assert ProfileTranslations.fetch(user.id, "fr") == %{
               {"work_experience", work.id, "title"} => "Entwickler"
             }
    end
  end

  describe "the overlay" do
    test "translates what exists and falls back to the original" do
      user = owner()
      work = seed_work(user)
      put_fr!(user, "work_experience", to_string(work.id), "title", "Entwickler")
      put_fr!(user, "user", to_string(user.id), "headline", "Ingenieurin")

      overlaid =
        user
        |> Repo.preload(:work_experiences)
        |> ProfileTranslations.overlay("fr")

      [overlaid_work] = overlaid.work_experiences
      assert overlaid_work.title == "Entwickler"
      # No French for the organization: the original stands, never a blank.
      assert overlaid_work.organization == "ACME GmbH"
      assert overlaid.headline == "Ingenieurin"
      assert overlaid.first_name == "Erika"

      # The database keeps the originals — the overlay is display-only.
      assert Repo.get!(WorkExperience, work.id).title == "Senior Developer"
    end

    test "an English or absent locale leaves the user untouched" do
      user = owner()
      seed_work(user)
      user = Repo.preload(user, :work_experiences)

      assert ProfileTranslations.overlay(user, "en") == user
      assert ProfileTranslations.overlay(user, nil) == user
    end

    test "custom sections and their entries overlay together" do
      user = owner()
      {:ok, section} = CustomSections.create_section(user.id, %{"title" => "Interests"})

      {:ok, entry} =
        CustomSections.create_entry(section, %{"title" => "Chess", "organization" => "Club"})

      put_fr!(user, "custom_section", to_string(section.id), "title", "Interessen")
      put_fr!(user, "custom_section_entry", to_string(entry.id), "title", "Schach")

      overlaid =
        user
        |> Repo.preload(custom_sections: :entries)
        |> ProfileTranslations.overlay("fr")

      [overlaid_section] = overlaid.custom_sections
      assert overlaid_section.title == "Interessen"
      [overlaid_entry] = overlaid_section.entries
      assert overlaid_entry.title == "Schach"
      assert overlaid_entry.organization == "Club"
    end

    test "apply_sections_overlay works on a fetched list (the CV seam)" do
      user = owner()
      {:ok, section} = CustomSections.create_section(user.id, %{"title" => "Interests"})
      {:ok, _entry} = CustomSections.create_entry(section, %{"title" => "Chess"})
      put_fr!(user, "custom_section", to_string(section.id), "title", "Interessen")

      translations = ProfileTranslations.fetch(user.id, "fr")

      [overlaid] =
        user.id
        |> CustomSections.list_for_user()
        |> ProfileTranslations.apply_sections_overlay(translations)

      assert overlaid.title == "Interessen"
      # An empty translations map is the identity, so the English path costs
      # nothing.
      assert ProfileTranslations.apply_sections_overlay([], %{}) == []
    end
  end

  describe "put_fields/5" do
    test "writes and updates a translation" do
      user = owner()
      work = seed_work(user)

      assert {:ok, _rows} =
               ProfileTranslations.put_fields(
                 user,
                 "work_experience",
                 to_string(work.id),
                 "fr",
                 %{
                   "title" => "Entwickler"
                 }
               )

      assert {:ok, _rows} =
               ProfileTranslations.put_fields(
                 user,
                 "work_experience",
                 to_string(work.id),
                 "fr",
                 %{
                   "title" => "Senior Entwickler"
                 }
               )

      assert ProfileTranslations.fetch(user.id, "fr") == %{
               {"work_experience", work.id, "title"} => "Senior Entwickler"
             }

      assert Repo.aggregate(ProfileTranslation, :count, :id) == 1
    end

    test "a blank text clears the translation row" do
      user = owner()
      work = seed_work(user)
      put_fr!(user, "work_experience", to_string(work.id), "title", "Entwickler")

      put_fr!(user, "work_experience", to_string(work.id), "title", "   ")

      assert ProfileTranslations.fetch(user.id, "fr") == %{}
      assert Repo.aggregate(ProfileTranslation, :count, :id) == 0
    end

    test "the user kind writes the member's own identity fields" do
      user = owner()

      assert {:ok, _rows} =
               ProfileTranslations.put_fields(user, "user", to_string(user.id), "fr", %{
                 "first_name" => "Erika"
               })

      assert ProfileTranslations.fetch(user.id, "fr") ==
               %{{"user", user.id, "first_name"} => "Erika"}

      assert {:error, :forbidden} =
               ProfileTranslations.put_fields(user, "user", Ecto.UUID.generate(), "fr", %{
                 "first_name" => "X"
               })
    end

    test "the subject must belong to the member" do
      user = owner()
      stranger = owner()
      foreign_work = seed_work(stranger)

      assert {:error, :forbidden} =
               ProfileTranslations.put_fields(
                 user,
                 "work_experience",
                 to_string(foreign_work.id),
                 "fr",
                 %{"title" => "X"}
               )

      assert Repo.aggregate(ProfileTranslation, :count, :id) == 0
    end

    test "a custom section entry is owned through its section" do
      user = owner()
      stranger = owner()
      {:ok, section} = CustomSections.create_section(stranger.id, %{"title" => "X"})
      {:ok, entry} = CustomSections.create_entry(section, %{"title" => "Y"})

      assert {:error, :forbidden} =
               ProfileTranslations.put_fields(
                 user,
                 "custom_section_entry",
                 to_string(entry.id),
                 "fr",
                 %{"title" => "Z"}
               )

      assert Repo.aggregate(ProfileTranslation, :count, :id) == 0
    end

    test "kinds and fields outside the catalogue are refused" do
      user = owner()
      work = seed_work(user)

      assert {:error, :not_translatable} =
               ProfileTranslations.put_fields(
                 user,
                 "work_experience",
                 to_string(work.id),
                 "fr",
                 %{
                   "kind" => "employment"
                 }
               )

      assert {:error, :unknown_kind} =
               ProfileTranslations.put_fields(user, "no_such_kind", to_string(work.id), "fr", %{
                 "title" => "X"
               })

      assert Repo.aggregate(ProfileTranslation, :count, :id) == 0
    end
  end

  describe "the editor" do
    test "editor_groups lists the member's elements with originals and translations" do
      user = owner()
      work = seed_work(user)
      put_fr!(user, "work_experience", to_string(work.id), "title", "Entwickler")

      groups = ProfileTranslations.editor_groups(user, "fr")
      kinds = Enum.map(groups, & &1.kind)
      assert "user" in kinds
      assert "work_experience" in kinds

      work_group = Enum.find(groups, &(&1.kind == "work_experience"))
      [element] = work_group.elements
      assert element.label == "Senior Developer, ACME GmbH"

      title = Enum.find(element.fields, &(&1.field == "title"))
      assert title.original == "Senior Developer"
      assert title.translated == "Entwickler"

      organization = Enum.find(element.fields, &(&1.field == "organization"))
      assert organization.original == "ACME GmbH"
      assert organization.translated == nil
    end

    test "completeness counts translated fields over fields with content" do
      user = owner()
      work = seed_work(user)
      put_fr!(user, "work_experience", to_string(work.id), "title", "Entwickler")

      groups = ProfileTranslations.editor_groups(user, "fr")
      completeness = ProfileTranslations.completeness(groups)

      # The work entry's three fields (title, organization, description) and
      # the identity's two (first, last — the headline is blank) hold content;
      # exactly one has a translation.
      assert {1, 5} == completeness[:all]
      assert {1, 3} == completeness["work_experience"]
      assert {0, 2} == completeness["user"]
    end
  end
end
