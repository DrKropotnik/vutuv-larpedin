defmodule VutuvWeb.EducationDocumentControllerTest do
  @moduledoc """
  End-to-end coverage of the education documents (phase 6, todo #8): the
  owner-only upload, the moderation limbo, the authorizing proxy and removal.

  async: false — several tests flip the global `:moderate_images` app env,
  which every uploader in the VM reads.
  """
  use VutuvWeb.ConnCase, async: false

  import Ecto.Query

  alias Vutuv.EducationDocument, as: EducationDocumentStore
  alias Vutuv.Moderation.ImageScan
  alias Vutuv.Moderation.ImageSubjects
  alias Vutuv.Profiles.Education
  alias Vutuv.Profiles.EducationDocument

  @pdf_fixture Path.expand("../../support/fixtures/certificate.pdf", __DIR__)

  defp jpeg_upload(name \\ "transcript.jpg") do
    src = Path.join(System.tmp_dir!(), "edc_#{System.unique_integer([:positive])}.jpg")
    {:ok, img} = Image.new(600, 400, color: [10, 120, 200])
    {:ok, _} = Image.write(img, src)
    on_exit(fn -> File.rm(src) end)
    %Plug.Upload{filename: name, path: src, content_type: "image/jpeg"}
  end

  defp owner_education(user) do
    insert(:education, user: user, school: "Test Uni", kind: "university", start_year: 2015)
  end

  defp upload_document(conn, education, upload) do
    post(conn, ~p"/settings/educations/#{education}/documents", %{
      "education_document" => %{"file" => upload}
    })
  end

  defp documents(education_id) do
    Repo.all(
      from(d in EducationDocument, where: d.education_id == ^education_id, order_by: d.position)
    )
  end

  # Upload one document and return its row (the newest by position), registering
  # the on-disk cleanup by the id captured now (the sandbox rolls the rows back,
  # the files do not).
  defp add_document(conn, education, upload) do
    upload_document(conn, education, upload)
    document = documents(education.id) |> List.last()
    on_exit(fn -> EducationDocumentStore.delete(document.id) end)
    document
  end

  # The education's URL key is its `Phoenix.Param` (the slug), NOT
  # `String.Chars` (which renders "degree school") — plain interpolation would
  # build a wrong path, so go through the protocol the router uses.
  defp base_path(education, document),
    do: "/settings/educations/#{Phoenix.Param.to_param(education)}/documents/#{document.id}"

  defp public_base_path(user, education, document) do
    "/#{user.username}/educations/#{Phoenix.Param.to_param(education)}/documents/#{document.id}"
  end

  defp make_public!(document) do
    document
    |> EducationDocument.visibility_changeset(%{"public?" => true})
    |> Repo.update!()
  end

  test "uploading stores the document and the owner can serve it", %{conn: conn} do
    {conn, user} = create_and_login_user(conn)
    education = owner_education(user)
    document = add_document(conn, education, jpeg_upload())

    assert document.filename == "transcript.jpg"
    assert document.content_type == "image/jpeg"
    # Moderation is off here, so the document starts released.
    assert document.moderation == "approved"
    assert EducationDocumentStore.thumb_path(document.id)

    base = base_path(education, document)

    # Inline by default, attachment via ?dl=1, save-as name is the filename.
    doc_conn = get(conn, "#{base}/#{document.fingerprint}.jpg")
    assert doc_conn.status == 200
    assert get_resp_header(doc_conn, "content-type") |> hd() =~ "image/jpeg"
    assert get_resp_header(doc_conn, "content-disposition") |> hd() =~ "inline"
    assert get_resp_header(doc_conn, "content-disposition") |> hd() =~ "transcript.jpg"

    dl_conn = get(conn, "#{base}/#{document.fingerprint}.jpg?dl=1")
    assert get_resp_header(dl_conn, "content-disposition") |> hd() =~ "attachment"

    thumb_conn = get(conn, "#{base}/thumb-#{document.fingerprint}.avif")
    assert thumb_conn.status == 200
    assert get_resp_header(thumb_conn, "content-type") |> hd() =~ "image/avif"

    # A stale fingerprint must 404 (immutable-cache safety).
    assert get(conn, "#{base}/aaaaaaaaaaaa.jpg") |> Map.get(:status) == 404
  end

  test "the owner can add several documents to one entry", %{conn: conn} do
    {conn, user} = create_and_login_user(conn)
    education = owner_education(user)

    add_document(conn, education, jpeg_upload("a.jpg"))
    add_document(conn, education, jpeg_upload("b.jpg"))

    docs = documents(education.id)
    assert length(docs) == 2
    assert Enum.map(docs, & &1.filename) == ["a.jpg", "b.jpg"]
    assert Enum.map(docs, & &1.position) == [0, 1]

    # Both are served to the owner.
    for document <- docs do
      base = base_path(education, document)
      assert get(conn, "#{base}/thumb-#{document.fingerprint}.avif").status == 200
    end
  end

  test "a pending document is owner-only until the scan releases it", %{conn: conn} do
    Application.put_env(:vutuv, :moderate_images, true)
    on_exit(fn -> Application.put_env(:vutuv, :moderate_images, false) end)

    {conn, user} = create_and_login_user(conn)
    education = owner_education(user)
    document = add_document(conn, education, jpeg_upload())

    assert document.moderation == "pending"
    # The scan was enqueued, bound to these bytes and this owner.
    scan = Repo.get_by!(ImageScan, kind: "education_document", subject_id: document.id)
    assert scan.fingerprint == document.fingerprint
    assert scan.owner_user_id == user.id

    base = base_path(education, document)

    # The owner previews it even while pending.
    assert get(conn, "#{base}/#{document.fingerprint}.jpg").status == 200

    # A foreign member gets the same 404 as a wrong fingerprint — the proxy
    # never leaks whether the document exists.
    {other_conn, _other} =
      create_and_login_user(Plug.Test.init_test_session(build_conn(), %{}))

    assert get(other_conn, "#{base}/#{document.fingerprint}.jpg") |> Map.get(:status) == 404

    # The verdict releases it.
    assert :ok = ImageSubjects.apply_approved(scan)
    assert Repo.get!(EducationDocument, document.id).moderation == "approved"
  end

  test "a rejection deletes the files and the row", %{conn: conn} do
    Application.put_env(:vutuv, :moderate_images, true)
    on_exit(fn -> Application.put_env(:vutuv, :moderate_images, false) end)

    {conn, user} = create_and_login_user(conn)
    education = owner_education(user)
    document = add_document(conn, education, jpeg_upload())
    scan = Repo.get_by!(ImageScan, kind: "education_document", subject_id: document.id)

    assert :ok = ImageSubjects.apply_rejected(scan)

    refute Repo.get(EducationDocument, document.id)
    refute EducationDocumentStore.thumb_path(document.id)
  end

  test "the owner can remove a document without deleting the entry", %{conn: conn} do
    {conn, user} = create_and_login_user(conn)
    education = owner_education(user)
    document = add_document(conn, education, jpeg_upload())

    conn2 = delete(conn, ~p"/settings/educations/#{education}/documents/#{document.id}")
    assert redirected_to(conn2) == ~p"/settings/educations/#{education}/edit"

    refute Repo.get(EducationDocument, document.id)
    refute EducationDocumentStore.thumb_path(document.id)
    # The entry survives.
    assert Repo.get!(Education, education.id)
  end

  test "a foreign member cannot remove someone else's document", %{conn: conn} do
    {owner_conn, owner} = create_and_login_user(conn)
    education = owner_education(owner)
    document = add_document(owner_conn, education, jpeg_upload())

    {other_conn, _other} =
      create_and_login_user(Plug.Test.init_test_session(build_conn(), %{}))

    assert other_conn
           |> delete(~p"/settings/educations/#{education}/documents/#{document.id}")
           |> Map.get(:status) == 404

    assert Repo.get!(EducationDocument, document.id)
  end

  test "deleting the education removes the stored document files", %{conn: conn} do
    {conn, user} = create_and_login_user(conn)
    education = owner_education(user)
    document = add_document(conn, education, jpeg_upload())
    assert EducationDocumentStore.thumb_path(document.id)

    delete(conn, ~p"/settings/educations/#{education}")

    refute Repo.get(Education, education.id)
    refute EducationDocumentStore.thumb_path(document.id)
  end

  test "the edit page lists the documents with their labels", %{conn: conn} do
    {conn, user} = create_and_login_user(conn)
    education = owner_education(user)
    add_document(conn, education, jpeg_upload())

    html = conn |> get(~p"/settings/educations/#{education}/edit") |> html_response(200)

    assert html =~ "data-document-thumb"
    assert html =~ "Download"
    assert html =~ "I agree that this document is shown publicly on my profile"
    refute html =~ "public_consent"
  end

  test "a PDF becomes a page-1 thumbnail and downloads verbatim", %{conn: conn} do
    if EducationDocumentStore.pdf_supported?() do
      {conn, user} = create_and_login_user(conn)
      education = owner_education(user)

      upload = %Plug.Upload{
        filename: "Notenspiegel.pdf",
        path: @pdf_fixture,
        content_type: "application/pdf"
      }

      document = add_document(conn, education, upload)

      assert document.content_type == "application/pdf"

      base = base_path(education, document)

      thumb_conn = get(conn, "#{base}/thumb-#{document.fingerprint}.avif")
      assert thumb_conn.status == 200

      doc_conn = get(conn, "#{base}/#{document.fingerprint}.pdf")
      assert doc_conn.status == 200
      assert get_resp_header(doc_conn, "content-type") |> hd() =~ "application/pdf"
      assert doc_conn.resp_body == File.read!(@pdf_fixture)
    else
      :ok
    end
  end

  test "the single visibility tick publishes with consent and going private clears the stamp",
       %{conn: conn} do
    {conn, user} = create_and_login_user(conn)
    education = owner_education(user)
    document = add_document(conn, education, jpeg_upload())
    visibility_path = ~p"/settings/educations/#{education}/documents/#{document.id}/visibility"

    # Saving the form unticked keeps the document private.
    kept_private =
      put(conn, visibility_path, %{
        "education_document" => %{"public?" => "false"}
      })

    assert redirected_to(kept_private) == ~p"/settings/educations/#{education}/edit"

    unchanged = Repo.get!(EducationDocument, document.id)
    refute unchanged.public?
    assert is_nil(unchanged.public_consented_at)

    # Ticking the single merged consent checkbox publishes and stamps the
    # consent time.
    accepted =
      put(conn, visibility_path, %{
        "education_document" => %{"public?" => "true"}
      })

    assert redirected_to(accepted) == ~p"/settings/educations/#{education}/edit"

    published = Repo.get!(EducationDocument, document.id)
    assert published.public?
    assert %DateTime{} = published.public_consented_at

    # Saving it public again preserves the original consent stamp.
    kept_public =
      put(conn, visibility_path, %{
        "education_document" => %{"public?" => "true"}
      })

    assert redirected_to(kept_public) == ~p"/settings/educations/#{education}/edit"

    assert Repo.get!(EducationDocument, document.id).public_consented_at ==
             published.public_consented_at

    # Making it private again clears the consent stamp.
    private_conn =
      put(conn, visibility_path, %{
        "education_document" => %{"public?" => "false"}
      })

    assert redirected_to(private_conn) == ~p"/settings/educations/#{education}/edit"

    hidden = Repo.get!(EducationDocument, document.id)
    refute hidden.public?
    assert is_nil(hidden.public_consented_at)
  end

  test "the public proxy serves only documents made public", %{conn: conn} do
    {conn, user} = create_and_login_user(conn)
    education = owner_education(user)
    document = add_document(conn, education, jpeg_upload())
    base = public_base_path(user, education, document)

    assert get(build_conn(), "#{base}/#{document.fingerprint}.jpg").status == 404
    assert get(build_conn(), "#{base}/thumb-#{document.fingerprint}.avif").status == 404

    make_public!(document)

    file_conn = get(build_conn(), "#{base}/#{document.fingerprint}.jpg")
    assert file_conn.status == 200
    assert get_resp_header(file_conn, "content-type") |> hd() =~ "image/jpeg"

    thumb_conn = get(build_conn(), "#{base}/thumb-#{document.fingerprint}.avif")
    assert thumb_conn.status == 200
    assert get_resp_header(thumb_conn, "content-type") |> hd() =~ "image/avif"
  end

  test "a public pending document is owner-previewable but hidden from visitors until released",
       %{conn: conn} do
    Application.put_env(:vutuv, :moderate_images, true)
    on_exit(fn -> Application.put_env(:vutuv, :moderate_images, false) end)

    {conn, user} = create_and_login_user(conn)
    education = owner_education(user)
    document = add_document(conn, education, jpeg_upload())
    make_public!(document)

    scan = Repo.get_by!(ImageScan, kind: "education_document", subject_id: document.id)
    base = public_base_path(user, education, document)

    # The owner previews their own pending public document on the public proxy.
    assert get(conn, "#{base}/#{document.fingerprint}.jpg").status == 200
    # A visitor gets the same 404 as an unknown document.
    assert get(build_conn(), "#{base}/#{document.fingerprint}.jpg").status == 404

    assert :ok = ImageSubjects.apply_approved(scan)

    assert get(build_conn(), "#{base}/#{document.fingerprint}.jpg").status == 200
  end

  test "the education show page lists public released documents, with owner preview for pending",
       %{conn: conn} do
    {conn, user} = create_and_login_user(conn)
    education = owner_education(user)
    public_document = add_document(conn, education, jpeg_upload("public.jpg"))
    private_document = add_document(conn, education, jpeg_upload("private.jpg"))
    make_public!(public_document)

    visitor_html = build_conn() |> get(~p"/#{user}/educations/#{education}") |> html_response(200)

    assert visitor_html =~ public_document.id
    refute visitor_html =~ private_document.id

    # A public document still waiting on moderation is hidden from visitors but
    # previewed for the owner with the pending marker.
    Application.put_env(:vutuv, :moderate_images, true)
    on_exit(fn -> Application.put_env(:vutuv, :moderate_images, false) end)

    pending_document = add_document(conn, education, jpeg_upload("pending.jpg"))
    make_public!(pending_document)

    visitor_html = build_conn() |> get(~p"/#{user}/educations/#{education}") |> html_response(200)
    refute visitor_html =~ pending_document.id

    owner_html = get(conn, ~p"/#{user}/educations/#{education}") |> html_response(200)
    assert owner_html =~ pending_document.id
    assert owner_html =~ "data-document-pending"
  end

  test "agent documents list public released documents only", %{conn: conn} do
    {conn, user} = create_and_login_user(conn)
    education = owner_education(user)
    public_document = add_document(conn, education, jpeg_upload("public.jpg"))
    private_document = add_document(conn, education, jpeg_upload("private.jpg"))
    make_public!(public_document)

    assert body = get(build_conn(), "/#{user.username}/educations.md").resp_body
    assert body =~ public_document.id
    refute body =~ private_document.id

    profile_body = get(build_conn(), "/#{user.username}.md").resp_body
    assert profile_body =~ public_document.id
    refute profile_body =~ private_document.id
  end
end
