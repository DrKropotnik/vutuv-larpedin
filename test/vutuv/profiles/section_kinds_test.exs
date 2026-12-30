defmodule Vutuv.Profiles.SectionKindsTest do
  use Vutuv.DataCase, async: true

  import Ecto.Query
  import Vutuv.Factory

  alias Vutuv.Profiles.Education
  alias Vutuv.Profiles.SectionKind
  alias Vutuv.Profiles.SectionKinds
  alias Vutuv.Profiles.WorkExperience

  describe "defaults and reads" do
    test "a member without rows sees the built-in kinds in shipped order" do
      user = insert(:user)

      assert Enum.map(SectionKinds.ordered(user.id, "work"), & &1.slug) ==
               ~w(employment civil_service self_employed internship volunteer other)

      assert Enum.map(SectionKinds.ordered(user.id, "education"), & &1.slug) ==
               ~w(university apprenticeship school)
    end

    test "ensure_defaults/2 materializes the built-ins once" do
      user = insert(:user)
      assert :ok = SectionKinds.ensure_defaults(user.id, "work")
      assert :ok = SectionKinds.ensure_defaults(user.id, "work")
      assert Repo.aggregate(from(k in SectionKind, where: k.user_id == ^user.id), :count) == 6
    end
  end

  describe "custom kinds" do
    test "create/3 adds a custom kind with a derived slug" do
      user = insert(:user)
      assert {:ok, kind} = SectionKinds.create(user.id, "work", "Hobbies & sport")
      assert kind.slug == "hobbies-sport"
      assert kind.label == "Hobbies & sport"
      refute kind.built_in
      assert kind.slug in SectionKinds.ordered_slugs(user.id, "work")
    end

    test "duplicate labels get a distinct slug" do
      user = insert(:user)
      assert {:ok, first} = SectionKinds.create(user.id, "work", "Hobbies")
      assert {:ok, second} = SectionKinds.create(user.id, "work", "Hobbies")
      assert first.slug == "hobbies"
      assert second.slug == "hobbies-2"
    end

    test "hide removes a kind from the visible ordering but keeps the row" do
      user = insert(:user)
      kind = SectionKinds.ordered(user.id, "work") |> Enum.find(&(&1.slug == "internship"))
      {:ok, _} = SectionKinds.toggle_hidden(kind)

      refute "internship" in SectionKinds.ordered_slugs(user.id, "work")

      assert Enum.any?(
               SectionKinds.ordered(user.id, "work"),
               &(&1.slug == "internship" and &1.hidden)
             )

      # Hidden only removes the category from output ordering; the member can
      # still select and edit an entry as that category.
      assert {"Internship", "internship"} in VutuvWeb.WorkExperienceHTML.kind_options(user.id)
    end

    test "rename sets the label and kind_heading prefers it" do
      user = insert(:user)
      kind = SectionKinds.ordered(user.id, "work") |> Enum.find(&(&1.slug == "volunteer"))
      {:ok, updated} = SectionKinds.update(kind, %{label: "Ehrenamt"})
      assert updated.label == "Ehrenamt"

      assert VutuvWeb.WorkExperienceHTML.kind_heading("volunteer", user.id) == "Ehrenamt"
      # untouched built-in keeps the localized default
      assert VutuvWeb.WorkExperienceHTML.kind_heading("internship", user.id) == "Internships"
    end

    test "move/2 reorders within the scope" do
      user = insert(:user)
      kinds = SectionKinds.ordered(user.id, "work")
      last = List.last(kinds)
      assert :ok = SectionKinds.move(last, :up)
      reordered = SectionKinds.ordered_slugs(user.id, "work")
      assert Enum.at(reordered, 4) == last.slug
    end

    test "delete/1 removes custom kinds but refuses built-ins" do
      user = insert(:user)
      builtin = SectionKinds.ordered(user.id, "work") |> hd()
      assert SectionKinds.delete(builtin) == {:error, :built_in}

      {:ok, custom} = SectionKinds.create(user.id, "education", "Exchange year")
      assert {:ok, _} = SectionKinds.delete(custom)
      refute "exchange-year" in SectionKinds.ordered_slugs(user.id, "education")
    end
  end

  describe "entry validation and grouping" do
    test "a member's custom kind is accepted by the entry changeset" do
      user = insert(:user)
      {:ok, kind} = SectionKinds.create(user.id, "work", "Hobbies")

      cs =
        WorkExperience.changeset(
          %WorkExperience{user_id: user.id},
          %{title: "Chess club", organization: "Local club", kind: kind.slug}
        )

      assert cs.valid?

      foreign_cs =
        WorkExperience.changeset(%WorkExperience{user_id: user.id}, %{
          title: "X",
          organization: "Y",
          kind: "not-a-kind"
        })

      refute foreign_cs.valid?
    end

    test "group_by_kind follows the member's order and keeps rows in hidden/unknown kinds" do
      user = insert(:user)
      {:ok, _hobbies} = SectionKinds.create(user.id, "work", "Hobbies")
      # hide the built-in internship
      SectionKinds.ordered(user.id, "work")
      |> Enum.find(&(&1.slug == "internship"))
      |> SectionKinds.toggle_hidden()

      entries = [
        %WorkExperience{id: Ecto.UUID.generate(), user_id: user.id, kind: "hobbies", title: "A"},
        %WorkExperience{
          id: Ecto.UUID.generate(),
          user_id: user.id,
          kind: "internship",
          title: "B"
        },
        %WorkExperience{
          id: Ecto.UUID.generate(),
          user_id: user.id,
          kind: "employment",
          title: "C"
        }
      ]

      kinds = entries |> WorkExperience.group_by_kind() |> Enum.map(&elem(&1, 0))

      assert "employment" in kinds
      assert "hobbies" in kinds
      # hidden internship still renders (never drops an existing entry)
      assert "internship" in kinds

      assert Enum.find_index(kinds, &(&1 == "employment")) <
               Enum.find_index(kinds, &(&1 == "hobbies"))
    end

    test "education grouping follows member order too" do
      user = insert(:user)
      {:ok, _} = SectionKinds.create(user.id, "education", "Exchange year")

      entries = [
        %Education{id: Ecto.UUID.generate(), user_id: user.id, kind: "exchange-year"},
        %Education{id: Ecto.UUID.generate(), user_id: user.id, kind: "university"}
      ]

      kinds = entries |> Education.group_by_kind() |> Enum.map(&elem(&1, 0))
      assert kinds == ["university", "exchange-year"]
    end
  end
end
