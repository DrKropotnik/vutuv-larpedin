defmodule Vutuv.Profiles.CustomSectionsTest do
  use Vutuv.DataCase, async: true

  import Vutuv.Factory

  alias Vutuv.Profiles.CustomSectionEntry
  alias Vutuv.Profiles.CustomSections
  alias VutuvWeb.AgentDocs.ProfileDoc
  alias VutuvWeb.CV
  alias VutuvWeb.CV.Docx
  alias VutuvWeb.CV.Html
  alias VutuvWeb.CV.JsonResume
  alias VutuvWeb.CV.JsonResumeTheme
  alias VutuvWeb.CV.Latex
  alias VutuvWeb.CV.Odt
  alias VutuvWeb.CV.Typst

  defp insert_entry(section, attrs \\ %{}) do
    {:ok, entry} =
      CustomSections.create_entry(
        section,
        Map.merge(
          %{
            "title" => "Chess club",
            "organization" => "Local club",
            "description" => "Plays **well**"
          },
          attrs
        )
      )

    entry
  end

  describe "sections and entries" do
    test "create, update, order, move and delete" do
      user = insert(:user)
      {:ok, first} = CustomSections.create_section(user.id, %{"title" => "Interests"})
      {:ok, second} = CustomSections.create_section(user.id, %{"title" => "Extracurriculars"})

      assert [first_row, second_row] = CustomSections.list_for_user(user.id)
      assert first_row.title == "Interests"
      assert second_row.title == "Extracurriculars"

      :ok = CustomSections.move_section(second, :up)

      assert Enum.map(CustomSections.list_for_user(user.id), & &1.title) ==
               ["Extracurriculars", "Interests"]

      {:ok, renamed} =
        CustomSections.update_section(first, %{"title" => "Hobbies"})

      assert renamed.title == "Hobbies"

      entry = insert_entry(first)
      assert entry.position == 0

      {:ok, updated} =
        CustomSections.update_entry(entry, %{"title" => "Chess"})

      assert updated.title == "Chess"

      [loaded] = CustomSections.list_for_user(user.id) |> Enum.filter(&(&1.id == first.id))
      assert [%{title: "Chess"}] = loaded.entries

      {:ok, _} = CustomSections.delete_entry(entry)

      assert CustomSections.list_for_user(user.id)
             |> Enum.find(&(&1.id == first.id))
             |> Map.fetch!(:entries) == []

      {:ok, _} = CustomSections.delete_section(second)
      assert Enum.map(CustomSections.list_for_user(user.id), & &1.title) == ["Hobbies"]
    end

    test "entry move reorders within a section" do
      user = insert(:user)
      {:ok, section} = CustomSections.create_section(user.id, %{"title" => "Interests"})
      _one = insert_entry(section, %{"title" => "One"})
      two = insert_entry(section, %{"title" => "Two"})

      :ok = CustomSections.move_entry(two, :up)
      loaded = CustomSections.get_owned(user.id, section.id)
      assert Enum.map(loaded.entries, & &1.title) == ["Two", "One"]
    end

    test "entries allow a blank title when an organization is present" do
      user = insert(:user)
      {:ok, section} = CustomSections.create_section(user.id, %{"title" => "Affiliations"})

      assert {:ok, entry} =
               CustomSections.create_entry(section, %{"organization" => "Professional Body"})

      assert entry.title == nil
      assert entry.organization == "Professional Body"

      changeset =
        CustomSectionEntry.changeset(%CustomSectionEntry{section_id: section.id}, %{
          "title" => " ",
          "organization" => nil
        })

      refute changeset.valid?
      assert {"Enter a title or an organization", _} = changeset.errors[:title]
    end

    test "entries get unique ids and validate dates" do
      user = insert(:user)
      {:ok, section} = CustomSections.create_section(user.id, %{"title" => "Interests"})

      changeset =
        CustomSectionEntry.changeset(%CustomSectionEntry{section_id: section.id}, %{
          "title" => "Bad dates",
          "start_year" => 2020,
          "end_year" => 2010
        })

      refute changeset.valid?
    end

    test "display fields persist and at least one must stay selected" do
      user = insert(:user)
      {:ok, section} = CustomSections.create_section(user.id, %{"title" => "Interests"})

      assert section.show_title
      assert section.show_organization
      assert section.show_period
      assert section.show_description

      {:ok, updated} =
        CustomSections.update_section(section, %{
          "show_title" => false,
          "show_organization" => true,
          "show_period" => false,
          "show_description" => true
        })

      refute updated.show_title
      assert updated.show_organization
      refute updated.show_period
      assert updated.show_description

      assert {:error, changeset} =
               CustomSections.update_section(updated, %{
                 "show_title" => false,
                 "show_organization" => false,
                 "show_period" => false,
                 "show_description" => false
               })

      assert {"Select at least one field to show", _} = changeset.errors[:base]
    end
  end

  describe "CV and agent docs" do
    test "every renderer prints a custom section" do
      user = insert_activated_user(first_name: "Erika", last_name: "Beispiel")
      {:ok, section} = CustomSections.create_section(user.id, %{"title" => "Interests"})
      _entry = insert_entry(section)

      cv = CV.build(user)

      assert Enum.any?(cv.sections, fn s ->
               s.heading == "Interests" and
                 Enum.any?(s.entries, &(&1.title == "Chess club"))
             end)

      assert Html.render(cv) =~ "Interests"
      assert Html.render(cv) =~ "Chess club"
      assert Latex.render(cv) =~ "Interests"
      assert Docx.render(cv) != nil
      assert Odt.render(cv) != nil
      json = JsonResume.render(cv) |> Jason.decode!()

      assert [
               %{
                 "title" => "Interests",
                 "listingMode" => "detailed",
                 "entries" => [%{"title" => "Chess club"}]
               }
             ] = json["customSections"]

      doc = ProfileDoc.build(user)
      assert [%{title: "Interests", entries: [%{title: "Chess club"}]}] = doc.custom_sections
    end

    test "concise listing modes keep each entry's plain-text description" do
      user = insert_activated_user(first_name: "Erika", last_name: "Beispiel")
      {:ok, section} = CustomSections.create_section(user.id, %{"title" => "Interests"})

      insert_entry(section, %{
        "title" => "Chess",
        "organization" => "Club",
        "description" => "Meets **weekly**"
      })

      for {mode, label} <- [
            {"comma", "Chess, Club, Meets weekly"},
            {"inline", "Chess, Club (Meets weekly)"},
            {"bullets", "Chess, Club (Meets weekly)"}
          ] do
        {:ok, _section} = CustomSections.update_section(section, %{"listing_mode" => mode})
        cv = CV.build(user)
        assert Html.render(cv) =~ label, "html #{mode}"
        assert Latex.render(cv) =~ label, "latex #{mode}"
        assert Typst.render(cv) =~ label, "typst #{mode}"

        docx = Docx.render(cv) |> unzipped()
        assert docx["word/document.xml"] =~ label, "docx #{mode}"

        odt = Odt.render(cv) |> unzipped()
        assert odt["content.xml"] =~ label, "odt #{mode}"

        assert JsonResumeTheme.render(cv) =~ label, "jsonresume theme #{mode}"
      end
    end

    test "the listing mode is persisted and honoured by the renderers" do
      user = insert_activated_user(first_name: "Erika", last_name: "Beispiel")
      {:ok, section} = CustomSections.create_section(user.id, %{"title" => "Interests"})
      {:ok, section} = CustomSections.update_section(section, %{"listing_mode" => "bullets"})
      _one = insert_entry(section, %{"title" => "Chess club", "organization" => "Local club"})
      _two = insert_entry(section, %{"title" => "Choir"})

      cv = CV.build(user)
      [%{listing_mode: "bullets"}] = cv.sections

      html = Html.render(cv)
      assert html =~ ~s(<ul class="items">)
      assert html =~ "Chess club, Local club"
      assert html =~ "Choir"

      assert Latex.render(cv) =~ "\\begin{itemize}"
      assert Latex.render(cv) =~ "\\item Chess club, Local club"
      assert Typst.render(cv) =~ "#list("

      docx = Docx.render(cv) |> unzipped()
      assert docx["word/document.xml"] =~ "• Chess club, Local club"
      assert Odt.render(cv) |> unzipped() |> Map.fetch!("content.xml") =~ "• Choir"

      json = JsonResume.render(cv) |> Jason.decode!()
      assert [%{"listingMode" => "bullets"}] = json["customSections"]

      assert {:error, _changeset} =
               CustomSections.update_section(section, %{"listing_mode" => "compact"})
    end

    test "display fields narrow custom entries across every CV format" do
      user = insert_activated_user(first_name: "Erika", last_name: "Beispiel")
      {:ok, section} = CustomSections.create_section(user.id, %{"title" => "Memberships"})

      insert_entry(section, %{
        "title" => "Chess club",
        "organization" => "Local club",
        "start_year" => 2020,
        "end_year" => 2021,
        "description" => "Plays well"
      })

      {:ok, section} =
        CustomSections.update_section(section, %{
          "show_title" => false,
          "show_organization" => true,
          "show_period" => true,
          "show_description" => true
        })

      cv = CV.build(user)
      [%{entries: [entry]}] = Enum.filter(cv.sections, &(&1.key == "custom:#{section.id}"))
      assert entry.title == nil
      assert entry.organization == "Local club"
      assert entry.role == "Local club"
      assert entry.period == "2020 - 2021"
      assert entry.description == "Plays well"

      outputs = [
        {"html", Html.render(cv)},
        {"latex", Latex.render(cv)},
        {"typst", Typst.render(cv)},
        {"docx", Docx.render(cv) |> unzipped() |> Map.fetch!("word/document.xml")},
        {"odt", Odt.render(cv) |> unzipped() |> Map.fetch!("content.xml")},
        {"theme", JsonResumeTheme.render(cv)}
      ]

      for {name, output} <- outputs do
        assert output =~ "Local club", name
        assert output =~ "Plays well", name
        refute output =~ "Chess club", name
      end

      json = JsonResume.render(cv) |> Jason.decode!()
      assert [%{"entries" => [entry_json]}] = json["customSections"]
      refute Map.has_key?(entry_json, "title")
      assert entry_json["organization"] == "Local club"
      assert entry_json["period"] == "2020 - 2021"
      assert entry_json["summary"] == "Plays well"
    end

    test "a custom section can show only a title and organization, or only a description" do
      user = insert_activated_user(first_name: "Erika", last_name: "Beispiel")
      {:ok, section} = CustomSections.create_section(user.id, %{"title" => "Interests"})

      insert_entry(section, %{
        "title" => "Chess club",
        "organization" => "Local club",
        "start_year" => 2020,
        "description" => "Plays well"
      })

      {:ok, section} =
        CustomSections.update_section(section, %{
          "show_title" => true,
          "show_organization" => true,
          "show_period" => false,
          "show_description" => false
        })

      cv = CV.build(user)
      [%{entries: [entry]}] = Enum.filter(cv.sections, &(&1.key == "custom:#{section.id}"))
      assert entry.role == "Chess club, Local club"
      assert entry.period == nil
      assert entry.description == nil

      for output <- [
            Html.render(cv),
            Latex.render(cv),
            Typst.render(cv),
            JsonResumeTheme.render(cv)
          ] do
        assert output =~ "Chess club, Local club"
        refute output =~ "Plays well"
        refute output =~ "2020"
      end

      {:ok, section} =
        CustomSections.update_section(section, %{
          "show_title" => false,
          "show_organization" => false,
          "show_period" => false,
          "show_description" => true
        })

      cv = CV.build(user)
      [%{entries: [entry]}] = Enum.filter(cv.sections, &(&1.key == "custom:#{section.id}"))
      assert entry.role == nil
      assert entry.description == "Plays well"

      for output <- [
            Html.render(cv),
            Latex.render(cv),
            Typst.render(cv),
            Docx.render(cv) |> unzipped() |> Map.fetch!("word/document.xml"),
            Odt.render(cv) |> unzipped() |> Map.fetch!("content.xml"),
            JsonResumeTheme.render(cv)
          ] do
        assert output =~ "Plays well"
        refute output =~ "Chess club"
        refute output =~ "Local club"
      end
    end

    test "concise custom-section labels respect display fields and include a time span" do
      user = insert_activated_user(first_name: "Erika", last_name: "Beispiel")
      {:ok, section} = CustomSections.create_section(user.id, %{"title" => "Interests"})

      insert_entry(section, %{
        "title" => "Chess club",
        "organization" => "Local club",
        "start_year" => 2020,
        "end_year" => 2021,
        "description" => "Plays **well**"
      })

      {:ok, section} =
        CustomSections.update_section(section, %{
          "listing_mode" => "inline",
          "show_title" => false,
          "show_organization" => true,
          "show_period" => true,
          "show_description" => true
        })

      cv = CV.build(user)

      for {name, output, expected} <- [
            {"html", Html.render(cv), "Local club, 2020 - 2021 (Plays well)"},
            {"latex", Latex.render(cv), "Local club, 2020 - 2021 (Plays well)"},
            {"typst", Typst.render(cv), "Local club, 2020 \\- 2021 (Plays well)"},
            {"docx", Docx.render(cv) |> unzipped() |> Map.fetch!("word/document.xml"),
             "Local club, 2020 - 2021 (Plays well)"},
            {"odt", Odt.render(cv) |> unzipped() |> Map.fetch!("content.xml"),
             "Local club, 2020 - 2021 (Plays well)"},
            {"theme", JsonResumeTheme.render(cv), "Local club, 2020 - 2021 (Plays well)"}
          ] do
        assert output =~ expected, name
        refute output =~ "Chess club", name
      end

      assert {:ok, _section} =
               CustomSections.update_section(section, %{
                 "show_title" => false,
                 "show_organization" => false,
                 "show_period" => false,
                 "show_description" => true
               })

      cv = CV.build(user)
      assert Html.render(cv) =~ ~s(<p class="items">Plays well</p>)
      refute Html.render(cv) =~ ", Plays well"
    end
  end

  defp unzipped(binary) do
    {:ok, files} = :zip.unzip(binary, [:memory])
    Map.new(files, fn {name, body} -> {to_string(name), body} end)
  end
end
