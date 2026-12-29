defmodule VutuvWeb.EducationDocumentController do
  @moduledoc """
  Management and authorizing proxy for the documents attached to an education
  entry (phase 6, todo #8): add (`create`), remove (`delete`), change visibility
  (`update_visibility`) and serve (`show` — the owner's proxy; `public_show` —
  the public proxy).

  The settings actions are owner-only. The education resolves through
  `ResolveOwnedSlug` (the member's rows), the document by its id *within* that
  education, and the serving URL's fingerprint must match the stored one (the
  URL names the bytes, so a stale fingerprint 404s rather than serves the wrong
  file). Everything else — unknown ids, wrong fingerprints, another member's
  document — is the same 404, so the proxy never leaks whether a document
  exists.

  The public proxy serves a document only when the member opted it in
  (`public?`) *and* the AI image scan released it; private or still-pending
  documents are owner-only through the settings proxy. The scan still runs on
  upload (a rejected document is removed from disk and its row,
  `Vutuv.Moderation.ImageSubjects`).
  """

  use VutuvWeb, :controller

  import Ecto.Query

  alias Vutuv.EducationDocument, as: EducationDocumentStore
  alias Vutuv.Moderation.ImageScans
  alias Vutuv.Profiles.EducationDocument
  alias Vutuv.Uploads
  alias VutuvWeb.ImageProxy

  plug(VutuvWeb.Plug.AuthUser when action not in [:public_show])

  plug(VutuvWeb.Plug.ResolveOwnedSlug,
    parent: :user,
    assoc: :educations,
    slug_param: "education_id",
    field: :slug,
    assign: :education,
    # imported entries can carry a NULL slug; their Phoenix.Param is the id
    id_fallback: true
  )

  # POST /settings/educations/:education_id/documents — add one document.
  def create(conn, %{"education_document" => %{"file" => %Plug.Upload{} = upload}}) do
    education = conn.assigns[:education]

    case EducationDocumentStore.validate(upload, admin?: uploader_admin?(conn.assigns[:user])) do
      :ok -> store_upload(conn, education, conn.assigns[:user], upload)
      {:error, reason} -> redirect_back(conn, education, document_error(reason))
    end
  end

  def create(conn, _params),
    do: redirect_back(conn, conn.assigns[:education], missing_file_error())

  # DELETE /settings/educations/:education_id/documents/:id — remove one.
  def delete(conn, %{"id" => id}) do
    education = conn.assigns[:education]

    case fetch_document(education, id) do
      nil ->
        conn
        |> put_flash(:error, gettext("That document could not be found."))
        |> redirect(to: edit_path(education))

      document ->
        EducationDocumentStore.delete(document.id)
        Repo.delete!(document)

        conn
        |> put_flash(:info, gettext("Document removed."))
        |> redirect(to: edit_path(education))
    end
  end

  # GET /settings/educations/:education_id/documents/:id/:file — the authorizing
  # proxy: the thumbnail (`thumb-<fp>.avif`) or the public copy (`<fp><ext>`).
  def show(conn, %{"id" => id, "file" => file}) do
    education = conn.assigns[:education]

    with %EducationDocument{} = document <- fetch_document(education, id),
         {:ok, kind} <- parse_file(file, document) do
      serve(conn, document, kind)
    else
      _ -> ImageProxy.not_found(conn)
    end
  end

  def show(conn, _params), do: ImageProxy.not_found(conn)

  # PUT /settings/educations/:education_id/documents/:id/visibility — toggle
  # whether this document may appear on the public profile. Private by default;
  # opting in requires the explicit consent tick in the same submit.
  def update_visibility(conn, %{"id" => id} = params) do
    education = conn.assigns[:education]
    visibility_params = params["education_document"] || %{}

    case fetch_document(education, id) do
      nil ->
        conn
        |> put_flash(:error, gettext("That document could not be found."))
        |> redirect(to: edit_path(education))

      document ->
        changeset = EducationDocument.visibility_changeset(document, visibility_params)

        case Repo.update(changeset) do
          {:ok, _document} ->
            conn
            |> put_flash(:info, gettext("Document visibility saved."))
            |> redirect(to: edit_path(education))

          {:error, changeset} ->
            redirect_back(conn, education, visibility_error(changeset))
        end
    end
  end

  # GET /:slug/educations/:education_id/documents/:id/:file — the public proxy.
  # Serves only documents the member made public AND the AI scan released; the
  # owner additionally sees their own pending upload so the show page's preview
  # works while moderation runs (mirroring the qualification proxy).
  def public_show(conn, %{"id" => id, "file" => file}) do
    education = conn.assigns[:education]

    with %EducationDocument{} = document <- fetch_document(education, id),
         true <- public_visible_to?(document, conn.assigns[:current_user]),
         {:ok, kind} <- parse_file(file, document) do
      serve(conn, document, kind)
    else
      _ -> ImageProxy.not_found(conn)
    end
  end

  def public_show(conn, _params), do: ImageProxy.not_found(conn)

  defp public_visible_to?(document, viewer) do
    EducationDocument.publicly_visible?(document) or
      (document.public? and viewer != nil and viewer.id == document.user_id)
  end

  defp visibility_error(%{errors: errors}) do
    case errors[:public_consent] do
      {message, _meta} ->
        message

      _none ->
        gettext("The document visibility could not be saved.")
    end
  end

  # Validate pre-commit happened in `create/2`; here the row is written first
  # (so the storage tree has its id) and the bytes stored post-commit. A store
  # failure removes the row again, so no row is ever left pointing at nothing.
  defp store_upload(conn, education, user, upload) do
    attrs = %{
      filename: Path.basename(filename(upload)),
      fingerprint: Uploads.content_hash(upload.path),
      content_type: content_type(upload),
      size: File.stat!(upload.path).size,
      moderation: ImageScans.initial_state(),
      position: next_position(education.id)
    }

    changeset =
      EducationDocument.changeset(
        %EducationDocument{education_id: education.id, user_id: user.id},
        attrs
      )

    case Repo.insert(changeset) do
      {:ok, document} ->
        case EducationDocumentStore.store(upload, document.id, admin?: uploader_admin?(user)) do
          {:ok, _meta} ->
            ImageScans.enqueue("education_document", document.id, user.id, document.fingerprint)

            conn
            |> put_flash(:info, gettext("Document added."))
            |> redirect(to: edit_path(education))

          {:error, _reason} ->
            EducationDocumentStore.delete(document.id)
            Repo.delete(document)
            redirect_back(conn, education, gettext("That file could not be stored."))
        end

      {:error, _changeset} ->
        redirect_back(conn, education, gettext("That file could not be added."))
    end
  end

  defp fetch_document(education, id) do
    Vutuv.UUIDv7.with_cast(id, fn uuid ->
      Repo.get_by(EducationDocument, id: uuid, education_id: education.id)
    end)
  end

  # Only the two expected names resolve, each carrying the current fingerprint.
  defp parse_file(file, document) do
    fingerprint = document.fingerprint

    cond do
      is_nil(fingerprint) -> :error
      file == "thumb-#{fingerprint}.avif" -> {:ok, :thumb}
      file == "#{fingerprint}#{public_ext(document)}" -> {:ok, :file}
      true -> :error
    end
  end

  defp serve(conn, document, :thumb) do
    send_document(conn, EducationDocumentStore.thumb_path(document.id), fn conn -> conn end)
  end

  defp serve(conn, document, :file) do
    disposition = if conn.params["dl"] == "1", do: "attachment", else: "inline"

    send_document(conn, EducationDocumentStore.file_path(document.id), fn conn ->
      put_resp_header(
        conn,
        "content-disposition",
        "#{disposition}; #{disposition_filename(document)}"
      )
    end)
  end

  defp send_document(conn, nil, _decorate), do: ImageProxy.not_found(conn)

  defp send_document(conn, path, decorate) do
    ImageProxy.send_version(conn, path, decorate: fn conn, _ext -> decorate.(conn) end)
  end

  # The save-as name is the member's original filename, its extension normalized
  # to the public copy's (a HEIC upload downloads as JPEG); the RFC 5987 pair
  # that carries it lives in `VutuvWeb.ControllerHelpers`.
  defp disposition_filename(document) do
    base = document.filename |> to_string() |> Path.basename() |> Path.rootname()
    (base <> public_ext(document)) |> VutuvWeb.ControllerHelpers.disposition_filename()
  end

  defp public_ext(document), do: EducationDocumentStore.public_ext(document.content_type)

  # The public copy's content type: a HEIC is served as JPEG (browsers cannot
  # display HEIC anyway), everything else keeps its own family.
  defp content_type(upload) do
    name = filename(upload)

    case name |> Path.extname() |> String.downcase() do
      ext when ext in [".heic", ".heif"] -> "image/jpeg"
      _ -> MIME.from_path(name)
    end
  end

  # `Plug.Upload`'s filename can arrive as iodata; everything here (the extname
  # check, MIME, the stored name) wants a plain binary.
  defp filename(%Plug.Upload{filename: name}), do: to_string(name)

  defp next_position(education_id) do
    case Repo.one(
           from(d in EducationDocument,
             where: d.education_id == ^education_id,
             select: max(d.position)
           )
         ) do
      nil -> 0
      max -> max + 1
    end
  end

  defp redirect_back(conn, education, message) do
    conn
    |> put_flash(:error, message)
    |> redirect(to: edit_path(education))
  end

  defp edit_path(education), do: ~p"/settings/educations/#{education}/edit"

  defp missing_file_error, do: gettext("Choose a file to upload.")

  # Site admins are exempt from the document size cap; the flag is computed
  # server-side from the session user, never from the request.
  defp uploader_admin?(user), do: user && user.admin? == true

  defp document_error(:too_large),
    do:
      gettext("That file is too large (max %{size}).",
        size: format_size(EducationDocumentStore.max_size())
      )

  defp document_error(:pdf_unsupported),
    do: gettext("This installation cannot process PDF documents.")

  defp document_error(_invalid), do: gettext("That file is not a supported image or PDF.")

  defp format_size(bytes), do: "#{div(bytes, 1_000_000)} MB"
end
