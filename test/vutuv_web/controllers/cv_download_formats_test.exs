defmodule VutuvWeb.CVDownloadFormatsTest do
  @moduledoc """
  The phase-5 download formats: the themed JSON Resume HTML (5c), a member
  template applied to the LaTeX/HTML export (5a), and the server-side PDF
  (5b) — which 404s on a host without the Tectonic binary, the same shape as
  the PDF-document fallback.
  """
  use VutuvWeb.ConnCase

  alias Vutuv.CvTemplates

  defp owner do
    insert(:activated_user)
  end

  test "the themed JSON Resume HTML renders inline", %{conn: conn} do
    user = owner()

    conn = get(conn, ~p"/#{user.username}/cv/download/jsonresume")

    assert conn.status == 200
    assert get_resp_header(conn, "content-type") |> hd() =~ "text/html"
    assert get_resp_header(conn, "content-disposition") |> hd() =~ "inline"
    assert html_response(conn, 200) =~ "jr-professional"
  end

  test "a member's JSON Resume theme template is applied", %{conn: conn} do
    user = owner()

    {:ok, template} =
      CvTemplates.create(user.id, %{
        name: "Custom theme",
        format: "jsonresume_theme",
        body: "<h1>{{name}}</h1>"
      })

    body =
      conn
      |> get(~p"/#{user.username}/cv/download/jsonresume?theme=#{template.id}")
      |> html_response(200)

    assert body =~ "<h1>"
  end

  test "a LaTeX template is applied to the .tex download", %{conn: conn} do
    user = owner()

    {:ok, _template} =
      CvTemplates.create(user.id, %{
        name: "Custom tex",
        format: "latex",
        body: "TEMPLATE {{name}}"
      })

    template = Repo.one!(Vutuv.CvTemplate)

    conn = get(conn, ~p"/#{user.username}/cv/download/tex?template=#{template.id}")

    assert conn.status == 200
    assert conn.resp_body =~ "TEMPLATE"
  end

  test "the PDF download 404s without the Tectonic binary", %{conn: conn} do
    user = owner()

    :persistent_term.put({Vutuv.CvPdf, :supported}, false)

    try do
      conn = get(conn, ~p"/#{user.username}/cv/download/pdf")
      assert conn.status == 404
    after
      Vutuv.CvPdf.reset_cache()
    end
  end
end
