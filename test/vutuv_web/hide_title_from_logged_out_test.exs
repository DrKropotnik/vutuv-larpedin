defmodule VutuvWeb.HideTitleFromLoggedOutTest do
  @moduledoc """
  The "hide my title from logged-out visitors" switch
  (`users.hide_title_from_logged_out?`) gates the member's name, page title,
  pronunciation, headline and work line for anonymous visitors — the profile
  card, the document `<head>` (`<title>`, meta description, Open Graph, feed
  alternate, JSON-LD), the generated OG card and the md/txt/json/xml/vCard
  siblings — while signed-in members and the owner keep seeing all of it.

  Not async: the owner/member cases log in through the real PIN mailbox.
  """
  use VutuvWeb.ConnCase

  alias Vutuv.Repo

  @base "http://localhost:4001"
  @name "Greta Gradient"

  defp hidden_user do
    insert_activated_user(
      username: "hidden_title",
      first_name: "Greta",
      last_name: "Gradient",
      headline: "**Chief Bridge Wrangler**",
      name_pronunciation: "[GREH-tah]",
      hide_title_from_logged_out?: true
    )
    |> with_bridge_job()
  end

  defp visible_user do
    insert_activated_user(
      username: "visible_title",
      first_name: "Paula",
      last_name: "Public",
      headline: "Public bridge engineer"
    )
    |> with_bridge_job()
  end

  defp with_bridge_job(user) do
    insert(:work_experience, user: user, title: "Bridge Engineer", organization: "Span AG")
    user
  end

  defp formats(user) do
    path = "/" <> user.username

    %{
      html: build_conn() |> get(path) |> html_response(200),
      md: get(build_conn(), path <> ".md").resp_body,
      txt: get(build_conn(), path <> ".txt").resp_body,
      json: Jason.decode!(get(build_conn(), path <> ".json").resp_body),
      xml: get(build_conn(), path <> ".xml").resp_body,
      vcf: get(build_conn(), path <> ".vcf").resp_body
    }
  end

  defp og(html, property) do
    case Regex.run(~r/<meta property="#{Regex.escape(property)}" content="([^"]*)"/, html) do
      [_, content] -> content
      nil -> nil
    end
  end

  defp title(html) do
    [text] = Regex.run(~r|<title[^>]*>\s*(.*?)\s*</title>|s, html, capture: :all_but_first)
    text
  end

  describe "the profile card" do
    test "a logged-out visitor sees the handle, never the name, pronunciation, headline or work line" do
      hidden = hidden_user()
      html = build_conn() |> get(~p"/#{hidden}") |> html_response(200)

      # Covers the header h1, the avatar alt/lightbox caption, the CV card's
      # srcdoc and every head tag that could carry the name: it must not occur
      # anywhere on the page.
      refute html =~ @name
      refute html =~ "Greta"
      # The Experience card's entries stay public (CV facts, own settings) —
      # gate the header work line by its id, not by the job's text.
      refute html =~ ~s(id="profile-headline")
      refute html =~ ~s(id="profile-pronunciation")
      refute html =~ "Chief Bridge Wrangler"
      assert html =~ "hidden_title"
    end

    test "a signed-in member still sees the full profile", %{conn: conn} do
      hidden = hidden_user()
      {conn, _viewer} = create_and_login_user(conn)

      html = conn |> get(~p"/#{hidden}") |> html_response(200)

      assert html =~ @name
      assert html =~ "Chief Bridge Wrangler"
      assert html =~ ~s(id="profile-headline")
    end

    test "the owner still sees their own full profile", %{conn: conn} do
      {conn, owner} = create_and_login_user(conn)

      owner =
        owner
        |> Ecto.Changeset.change(%{
          first_name: "Greta",
          last_name: "Gradient",
          hide_title_from_logged_out?: true
        })
        |> Repo.update!()

      with_bridge_job(owner)
      html = conn |> get(~p"/#{owner}") |> html_response(200)

      assert html =~ @name
    end
  end

  describe "the document head" do
    test "the <title> and og:title fall back to the site name, never the member" do
      hidden = hidden_user()
      html = build_conn() |> get(~p"/#{hidden}") |> html_response(200)

      assert title(html) == "vutuv"
      refute og(html, "og:title") =~ @name
    end

    test "a visible member keeps the name-led title and work-line description" do
      visible = visible_user()
      html = build_conn() |> get(~p"/#{visible}") |> html_response(200)

      assert title(html) =~ "Paula Public"
      assert title(html) =~ "Span AG"
      assert og(html, "og:description") =~ "Span AG"
    end

    test "a hidden member's description is the site pitch, not the work line" do
      hidden = hidden_user()
      html = build_conn() |> get(~p"/#{hidden}") |> html_response(200)

      refute og(html, "og:description") =~ "Span AG"
      assert og(html, "og:description") =~ "business network"
    end

    test "the profile:* tags ride only for a viewer that may see the name" do
      hidden = hidden_user()
      visible = visible_user()

      hidden_html = build_conn() |> get(~p"/#{hidden}") |> html_response(200)
      visible_html = build_conn() |> get(~p"/#{visible}") |> html_response(200)

      refute hidden_html =~ ~s(property="profile:first_name")
      refute hidden_html =~ ~s(property="profile:last_name")
      assert visible_html =~ ~s(property="profile:first_name")
    end

    test "og:image is the brand card for a hidden member, the generated card otherwise" do
      hidden = hidden_user()
      visible = visible_user()

      hidden_html = build_conn() |> get(~p"/#{hidden}") |> html_response(200)
      visible_html = build_conn() |> get(~p"/#{visible}") |> html_response(200)

      assert og(hidden_html, "og:image") == @base <> "/og-card.png"
      assert og(visible_html, "og:image") == @base <> "/visible_title/og.png"
    end

    test "the feed alternate is titled with the handle, not the name" do
      hidden = hidden_user()
      visible = visible_user()

      hidden_html = build_conn() |> get(~p"/#{hidden}") |> html_response(200)
      visible_html = build_conn() |> get(~p"/#{visible}") |> html_response(200)

      assert hidden_html =~ ~s(title="hidden_title · Posts")
      refute hidden_html =~ ~s(title="#{@name} · Posts")
      assert visible_html =~ ~s(title="Paula Public · Posts")
    end

    test "the JSON-LD Person and BreadcrumbList blocks drop out with the title" do
      hidden = hidden_user()
      visible = visible_user()

      hidden_html = build_conn() |> get(~p"/#{hidden}") |> html_response(200)
      visible_html = build_conn() |> get(~p"/#{visible}") |> html_response(200)

      refute hidden_html =~ "ProfilePage"
      refute hidden_html =~ "BreadcrumbList"
      assert visible_html =~ "ProfilePage"
      assert visible_html =~ "BreadcrumbList"
      assert visible_html =~ "Paula Public"
    end
  end

  describe "the agent formats" do
    test "md/txt/json/xml carry the handle, never the name parts or headline" do
      hidden = hidden_user()
      r = formats(hidden)

      assert r.md =~ "# hidden_title"
      assert r.md =~ ~s(title: "hidden_title")
      assert r.md =~ ~s(username: "hidden_title")
      refute r.md =~ @name
      refute r.md =~ "Chief Bridge Wrangler"
      refute r.md =~ "First Name"
      refute r.md =~ "Name pronunciation"

      assert r.txt =~ "hidden_title"
      refute r.txt =~ @name
      refute r.txt =~ "Chief Bridge Wrangler"

      assert r.json["name"] == "hidden_title"
      assert r.json["title"] == "hidden_title"
      assert r.json["username"] == "hidden_title"
      assert r.json["first_name"] == nil
      assert r.json["last_name"] == nil
      assert r.json["headline_markdown"] == nil
      assert r.json["work_info"] == nil
      assert r.json["current_position"] == nil
      assert r.json["name_pronunciation"] == nil

      assert r.xml =~ "<name>hidden_title</name>"
      assert r.xml =~ "<first_name/>"
      refute r.xml =~ @name
    end

    test "the vCard carries the handle as FN and an empty name structure" do
      hidden = hidden_user()
      vcf = formats(hidden).vcf

      assert vcf =~ "FN:hidden_title"
      refute vcf =~ @name
      # current_position is nil, so TITLE: carries no value (the bare empty
      # line still renders — the job's words must not).
      refute vcf =~ "Bridge Engineer"
    end

    test "the vCard download leaks nothing for a hidden member" do
      hidden = hidden_user()
      conn = build_conn() |> get("/#{hidden.username}.vcf")

      assert conn.status == 200
      refute conn.resp_body =~ @name
      assert conn.resp_body =~ "FN:hidden_title"
    end

    test "a visible member keeps every fact in every format" do
      visible = visible_user()
      r = formats(visible)

      assert r.md =~ "# Paula Public"
      assert r.json["name"] == "Paula Public"
      assert r.json["first_name"] == "Paula"
      assert r.vcf =~ "FN:Paula Public"
    end
  end

  describe "the session vCard route (/:slug/vcard)" do
    test "the owner's own download keeps the full name and filename", %{conn: conn} do
      {conn, owner} = create_and_login_user(conn)

      owner =
        owner
        |> Ecto.Changeset.change(%{
          first_name: "Greta",
          last_name: "Gradient",
          hide_title_from_logged_out?: true
        })
        |> Repo.update!()

      vcard = conn |> get("/#{owner.username}/vcard") |> response(200)

      assert vcard =~ "FN:#{@name}"
    end

    test "another signed-in member still gets the name", %{conn: conn} do
      hidden = hidden_user()
      {conn, _viewer} = create_and_login_user(conn)

      vcard = conn |> get("/#{hidden.username}/vcard") |> response(200)

      assert vcard =~ "FN:#{@name}"
    end

    test "the anonymous .vcf sibling keeps the handle" do
      hidden = hidden_user()

      vcard = build_conn() |> get("/#{hidden.username}.vcf") |> response(200)

      assert vcard =~ "FN:hidden_title"
      refute vcard =~ @name
    end
  end

  describe "the generated OG card" do
    test "the direct profile card is withheld like the rest of the hidden title" do
      hidden = hidden_user()

      assert build_conn() |> get("/#{hidden.username}/og.png") |> Map.get(:status) == 404
    end

    test "a visible member's card still renders" do
      visible = visible_user()

      assert build_conn() |> get("/#{visible.username}/og.png") |> Map.get(:status) == 200
    end
  end

  describe "the settings form" do
    test "the privacy page persists the switch", %{conn: conn} do
      {conn, user} = create_and_login_user(conn)

      conn = put(conn, ~p"/settings/privacy", %{user: %{"hide_title_from_logged_out?" => "true"}})

      assert redirected_to(conn) == ~p"/settings/privacy"
      assert Repo.reload(user).hide_title_from_logged_out?
    end
  end
end
