defmodule VutuvWeb.SectionKindControllerTest do
  @moduledoc """
  Regression cover for the CV-categories manage page (phase 4c).

  The page crashed with "no index template defined for VutuvWeb.SectionKindHTML
  (the module does not exist)" until the view module existed — Phoenix derives
  `SectionKindController` → `SectionKindHTML` for the html format, and nothing
  else supplies the template. No test hit this route before, which is why the
  gap survived; these GETs are the regression.
  """
  use VutuvWeb.ConnCase, async: true

  test "the CV categories manage page renders", %{conn: conn} do
    {conn, _user} = create_and_login_user(conn)

    html = conn |> get(~p"/settings/section_kinds") |> html_response(200)

    # The settings shell title, both scope groups, and the seeded built-in
    # kinds (rename button + "Built-in" badge) all render.
    assert html =~ "CV categories"
    assert html =~ "Experience"
    assert html =~ "Education"
    assert html =~ "Rename"
    assert html =~ "Built-in"
  end
end
