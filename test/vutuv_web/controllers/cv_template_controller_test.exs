defmodule VutuvWeb.CvTemplateControllerTest do
  use VutuvWeb.ConnCase, async: true

  test "the template page requires a login", %{conn: conn} do
    # RequireLogin sends an anonymous visitor to the installation root.
    assert redirected_to(get(conn, ~p"/settings/cv_templates")) == ~p"/"
  end

  test "a member creates, lists, edits and deletes their template", %{conn: conn} do
    {conn, user} = create_and_login_user(conn)

    conn =
      post(conn, ~p"/settings/cv_templates", %{
        cv_template: %{name: "My LaTeX", format: "latex", body: "{{name}}"}
      })

    assert redirected_to(conn) == ~p"/settings/cv_templates"

    html = conn |> recycle() |> get(~p"/settings/cv_templates") |> html_response(200)
    assert html =~ "My LaTeX"
    assert html =~ "LaTeX"

    template = Repo.one!(Vutuv.CvTemplate)
    assert template.user_id == user.id

    conn = get(conn, ~p"/settings/cv_templates/#{template.id}/edit")
    assert html_response(conn, 200) =~ "My LaTeX"

    conn = delete(conn, ~p"/settings/cv_templates/#{template.id}")
    assert redirected_to(conn) == ~p"/settings/cv_templates"
    refute Repo.exists?(Vutuv.CvTemplate)
  end

  test "a member cannot edit another member's template", %{conn: conn} do
    {conn, _user} = create_and_login_user(conn)
    other = insert(:user)

    {:ok, template} =
      Vutuv.CvTemplates.create(other.id, %{name: "Foreign", format: "latex", body: "x"})

    conn = get(conn, ~p"/settings/cv_templates/#{template.id}/edit")
    assert conn.status == 404
  end
end
