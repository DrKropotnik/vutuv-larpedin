defmodule VutuvWeb.CustomSectionControllerTest do
  @moduledoc """
  Regression cover for the member-defined profile sections pages (phase 4e/4f).

  Like the section-kinds page, these crashed with "no template defined for
  VutuvWeb.CustomSectionHTML (the module does not exist)" until the view module
  existed. Compiling it then surfaced two template bugs that had never run
  before: a `nngettext` typo (no such function — it is `ngettext`) and
  `Ecto.Changeset.get_errors/2` (no such function — a changeset carries its
  errors in `changeset.errors`). These GETs are the regression for all three.
  """
  use VutuvWeb.ConnCase, async: true

  alias Vutuv.Profiles.CustomSections

  test "the manage list renders its empty state", %{conn: conn} do
    {conn, _user} = create_and_login_user(conn)

    html = conn |> get(~p"/settings/custom_sections") |> html_response(200)

    assert html =~ "Custom sections"
    assert html =~ "Add your own sections"
  end

  test "the new-section form renders", %{conn: conn} do
    {conn, _user} = create_and_login_user(conn)

    html = conn |> get(~p"/settings/custom_sections/new") |> html_response(200)

    assert html =~ "New section"
    assert html =~ "Create section"
    # The raw title input and its (empty) error list both render.
    assert html =~ ~s(name="custom_section[title]")
    assert html =~ "Fields to show in the CV"
    assert html =~ ~s(name="custom_section[show_title]")
    assert html =~ ~s(name="custom_section[show_organization]")
    assert html =~ ~s(name="custom_section[show_period]")
    assert html =~ ~s(name="custom_section[show_description]")
  end

  test "display-field checkboxes persist on create and reject hiding every field", %{
    conn: conn
  } do
    {conn, user} = create_and_login_user(conn)

    conn =
      post(conn, ~p"/settings/custom_sections", %{
        "custom_section" => %{
          "title" => "Memberships",
          "show_title" => "false",
          "show_organization" => "true",
          "show_period" => "false",
          "show_description" => "true"
        }
      })

    assert redirected_to(conn) == ~p"/settings/custom_sections"
    [section] = CustomSections.list_for_user(user.id)
    refute section.show_title
    assert section.show_organization
    refute section.show_period
    assert section.show_description

    html =
      conn
      |> recycle()
      |> post(~p"/settings/custom_sections", %{
        "custom_section" => %{
          "title" => "Empty",
          "show_title" => "false",
          "show_organization" => "false",
          "show_period" => "false",
          "show_description" => "false"
        }
      })
      |> html_response(200)

    assert html =~ "Select at least one field to show"
  end

  test "the entry form renders its shared fields", %{conn: conn} do
    {conn, user} = create_and_login_user(conn)
    {:ok, section} = CustomSections.create_section(user.id, %{title: "Interests"})

    html =
      conn
      |> get(~p"/settings/custom_sections/#{section.id}/entries/new")
      |> html_response(200)

    # The shared `entry_fields` partial: title, the auto-hide flag, and the
    # section name in the heading.
    assert html =~ "Add entry to Interests"
    assert html =~ ~s(name="custom_section_entry[title]")
    assert html =~ ~s(name="custom_section_entry[auto_hide?]")
  end

  test "an invalid submit re-renders the form with the field error", %{conn: conn} do
    {conn, _user} = create_and_login_user(conn)

    # A title over the 255 cap is invalid, so `create` re-renders the form
    # (200) instead of redirecting. That render calls `field_errors/2` — the
    # old `Ecto.Changeset.get_errors/2` never existed and would have raised
    # here (a 500), so the 200 plus the message prove the fix.
    html =
      conn
      |> post(~p"/settings/custom_sections", %{
        "custom_section" => %{"title" => String.duplicate("x", 300)}
      })
      |> html_response(200)

    assert html =~ "New section"
    assert html =~ ~s(name="custom_section[title]")
    # The length error is listed through the helper.
    assert html =~ "255"
  end
end
