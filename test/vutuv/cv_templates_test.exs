defmodule Vutuv.CvTemplatesTest do
  use Vutuv.DataCase, async: true

  alias Vutuv.CvTemplate
  alias Vutuv.CvTemplates

  defp user, do: insert(:user)

  test "a member creates their own template and lists it" do
    user = user()

    assert {:ok, template} =
             CvTemplates.create(user.id, %{
               name: "My LaTeX",
               format: "latex",
               body: "{{name}}"
             })

    assert template.user_id == user.id
    assert template.position == 0

    assert [%CvTemplate{id: id}] = CvTemplates.list_owned(user.id)
    assert id == template.id
  end

  test "list_available sees the member's own and installation-wide templates" do
    user = user()
    other = user()

    {:ok, own} = CvTemplates.create(user.id, %{name: "Own", format: "html", body: "x"})
    {:ok, global} = CvTemplates.create(nil, %{name: "Global", format: "html", body: "y"})

    ids = CvTemplates.list_available(user.id, "html") |> Enum.map(& &1.id) |> MapSet.new()

    assert MapSet.member?(ids, own.id)
    assert MapSet.member?(ids, global.id)
    refute MapSet.member?(ids, other.id)
  end

  test "get_owned only returns the member's own row" do
    user = user()
    {:ok, template} = CvTemplates.create(user.id, %{name: "Own", format: "latex", body: "x"})
    {:ok, global} = CvTemplates.create(nil, %{name: "Global", format: "latex", body: "y"})

    assert CvTemplates.get_owned(user.id, template.id).id == template.id
    assert CvTemplates.get_owned(user.id, global.id) == nil
  end

  test "get_usable allows own and installation-wide, refuses a foreign member's" do
    user = user()
    other = user()

    {:ok, own} = CvTemplates.create(user.id, %{name: "Own", format: "latex", body: "x"})
    {:ok, global} = CvTemplates.create(nil, %{name: "Global", format: "latex", body: "y"})
    {:ok, foreign} = CvTemplates.create(other.id, %{name: "Foreign", format: "latex", body: "x"})

    assert CvTemplates.get_usable(user.id, own.id).id == own.id
    assert CvTemplates.get_usable(user.id, global.id).id == global.id
    assert CvTemplates.get_usable(user.id, foreign.id) == nil
  end

  test "the changeset validates format, name and body" do
    changeset = CvTemplate.changeset(%CvTemplate{}, %{})
    refute changeset.valid?
    assert errors_on(changeset).format
    assert errors_on(changeset).name
    assert errors_on(changeset).body

    changeset =
      CvTemplate.changeset(%CvTemplate{}, %{name: "x", format: "nope", body: "y"})

    refute changeset.valid?
    assert errors_on(changeset).format
  end
end
