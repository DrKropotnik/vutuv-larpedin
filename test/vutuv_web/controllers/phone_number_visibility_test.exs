defmodule VutuvWeb.PhoneNumberVisibilityTest do
  # Not async: the owner cases log in through the real PIN mailbox.
  use VutuvWeb.ConnCase

  setup do
    owner =
      insert_activated_user(
        username: "phone_visibility_owner",
        first_name: "Greta",
        last_name: "Gradient"
      )

    public_phone =
      insert(:phone_number, user: owner, value: "+49 30 5550101", public?: true)

    private_phone =
      insert(:phone_number, user: owner, value: "+49 30 5550102", public?: false)

    %{owner: owner, public_phone: public_phone, private_phone: private_phone}
  end

  test "the public profile shows public numbers only to a visitor", %{
    conn: conn,
    owner: owner,
    private_phone: private_phone
  } do
    html = get(conn, ~p"/#{owner}") |> html_response(200)

    assert html =~ "5550101"
    refute html =~ "5550102"
    refute html =~ private_phone.value
  end

  test "the owner sees private numbers and their visibility marker on the profile", %{
    conn: conn
  } do
    {conn, owner} = create_and_login_user(conn)
    insert(:phone_number, user: owner, value: "+49 30 5550101", public?: true)
    insert(:phone_number, user: owner, value: "+49 30 5550102", public?: false)

    html = get(conn, ~p"/#{owner}") |> html_response(200)

    assert html =~ "5550101"
    assert html =~ "5550102"
    assert html =~ ~s(data-phone-visibility="private")
  end

  test "the public section page lists public numbers only", %{
    conn: conn,
    owner: owner,
    private_phone: private_phone
  } do
    html = get(conn, ~p"/#{owner}/phone_numbers") |> html_response(200)

    assert html =~ "5550101"
    refute html =~ "5550102"
    refute html =~ private_phone.value
  end

  test "a private number's public page and agent documents 404 for a visitor", %{
    conn: conn,
    owner: owner,
    private_phone: private_phone
  } do
    assert get(conn, ~p"/#{owner}/phone_numbers/#{private_phone}").status == 404

    assert get(build_conn(), "/#{owner.username}/phone_numbers/#{private_phone}.md").status ==
             404

    assert get(build_conn(), "/#{owner.username}/phone_numbers/#{private_phone}.json").status ==
             404
  end

  test "a public number's page and agent documents are available to visitors", %{
    conn: conn,
    owner: owner,
    public_phone: public_phone
  } do
    assert get(conn, ~p"/#{owner}/phone_numbers/#{public_phone}").status == 200

    md =
      build_conn()
      |> get("/#{owner.username}/phone_numbers/#{public_phone}.md")
      |> response(200)

    assert md =~ "5550101"
  end

  test "the owner can open a private number's page and sees its visibility row", %{
    conn: conn
  } do
    {conn, owner} = create_and_login_user(conn)
    private_phone = insert(:phone_number, user: owner, value: "+49 30 5550102", public?: false)

    html = get(conn, ~p"/#{owner}/phone_numbers/#{private_phone}") |> html_response(200)

    assert html =~ "5550102"
    assert html =~ "Visibility"
    assert html =~ "Private"
  end

  test "the owner's manage page lists private numbers with their visibility", %{conn: conn} do
    {conn, owner} = create_and_login_user(conn)
    insert(:phone_number, user: owner, value: "+49 30 5550101", public?: true)
    insert(:phone_number, user: owner, value: "+49 30 5550102", public?: false)

    html = get(conn, ~p"/settings/phone_numbers") |> html_response(200)

    assert html =~ "5550101"
    assert html =~ "5550102"
    assert html =~ "Public"
    assert html =~ "Private"
  end

  test "the edit form carries the Who can see it choice and updates it", %{conn: conn} do
    {conn, owner} = create_and_login_user(conn)
    private_phone = insert(:phone_number, user: owner, value: "+49 30 5550102", public?: false)

    form = get(conn, ~p"/settings/phone_numbers/#{private_phone}/edit") |> html_response(200)
    assert form =~ "Who can see it"
    assert form =~ "Everyone"
    assert form =~ "Only you"

    conn =
      put(conn, ~p"/settings/phone_numbers/#{private_phone}",
        phone_number: %{value: private_phone.value, number_type: "Cell", public?: "true"}
      )

    assert redirected_to(conn) == ~p"/settings/phone_numbers"
    assert Repo.get!(Vutuv.Profiles.PhoneNumber, private_phone.id).public?
  end

  test "the agent docs omit private numbers from an anonymous profile", %{
    owner: owner,
    private_phone: private_phone
  } do
    for format <- ["md", "txt", "json", "xml"] do
      body = build_conn() |> get("/#{owner.username}.#{format}") |> response(200)

      assert body =~ "5550101"
      refute body =~ "5550102"
      refute body =~ private_phone.value
    end
  end

  test "the owner's session vCard carries private numbers, other viewers do not", %{
    conn: conn
  } do
    {owner_conn, owner} = create_and_login_user(conn)
    insert(:phone_number, user: owner, value: "+49 30 5550102", public?: false)

    body = owner_conn |> get("/#{owner.username}/vcard") |> response(200)
    assert body =~ "5550102"

    other_body = build_conn() |> get("/#{owner.username}/vcard") |> response(200)
    refute other_body =~ "5550102"
  end

  test "the canonical vCard includes public numbers only", %{
    owner: owner,
    private_phone: private_phone
  } do
    body = build_conn() |> get("/#{owner.username}.vcf") |> response(200)

    assert body =~ "5550101"
    refute body =~ "5550102"
    refute body =~ private_phone.value
  end
end
