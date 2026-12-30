defmodule VutuvWeb.EducationHTML do
  @moduledoc false
  use VutuvWeb, :html
  import VutuvWeb.UserHelpers
  # The month select options, the date-range formatter and the profile card's
  # "N more entries" line are identical to a work experience's; reuse them
  # rather than duplicate the logic. The pin helpers (pinned_entry/2,
  # pin_star/1, headline_pin_controls/1) come from VutuvWeb.UserHelpers, shared
  # with the work-experience list.
  import VutuvWeb.WorkExperienceHTML,
    only: [month_options: 0, format_duration: 4, format_duration: 5, hidden_note: 1]

  alias Vutuv.EducationDocument, as: EducationDocumentStore
  alias Vutuv.Profiles.Education
  alias Vutuv.Profiles.EducationDocument
  alias Vutuv.Profiles.SectionKinds

  defdelegate group_by_kind(educations), to: Education

  @doc """
  The thumbnail URL of a stored education document (immutable, fingerprinted —
  the URL names the bytes). Owner-only: this lives under `/settings`.
  """
  def document_thumb_url(education, document) do
    file = "thumb-#{document.fingerprint}.avif"
    ~p"/settings/educations/#{education}/documents/#{document.id}/#{file}"
  end

  @doc """
  The document itself (inline view); pass `dl: true` for the attachment
  download. Owner-only, like the thumbnail.
  """
  def document_url(education, document, opts \\ []) do
    file = document.fingerprint <> EducationDocumentStore.public_ext(document.content_type)
    url = ~p"/settings/educations/#{education}/documents/#{document.id}/#{file}"
    if opts[:dl], do: url <> "?dl=1", else: url
  end

  @doc """
  The public thumbnail URL of a document attached to `user`'s education entry
  (the public show page's proxy). Only documents the member made public and the
  scan released are served there.
  """
  def public_document_thumb_url(user, education, document) do
    file = "thumb-#{document.fingerprint}.avif"
    ~p"/#{user}/educations/#{education}/documents/#{document.id}/#{file}"
  end

  @doc """
  The public document URL (inline view); pass `dl: true` for the attachment
  download.
  """
  def public_document_url(user, education, document, opts \\ []) do
    file = document.fingerprint <> EducationDocumentStore.public_ext(document.content_type)
    url = ~p"/#{user}/educations/#{education}/documents/#{document.id}/#{file}"
    if opts[:dl], do: url <> "?dl=1", else: url
  end

  @doc """
  Whether a document is shown on the education show page for this viewer: only
  documents the member opted into public display; the owner additionally sees
  one while moderation is still pending.
  """
  def show_document?(%EducationDocument{} = document, as_owner?) do
    document.public? and (EducationDocument.released?(document) or as_owner?)
  end

  @doc "Whether a virtual consent tick was ticked on a re-rendered changeset."
  def consent_ticked?(%Ecto.Changeset{params: params}, field) when is_map(params),
    do: params[to_string(field)] in [true, "true"]

  def consent_ticked?(_changeset, _field), do: false

  @doc "Whether any document on the education is shown to this viewer."
  def show_documents?(documents, as_owner?),
    do: Enum.any?(documents, &show_document?(&1, as_owner?))

  @doc ~S(The document's short fact label: "PDF · 1.2 MB" / German "1,2 MB".)
  def document_label(document) do
    [document_type_word(document), file_size_label(document.size)]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp document_type_word(%{content_type: "application/pdf"}), do: "PDF"
  defp document_type_word(_document), do: gettext("Image")

  # KB below 1 MB, else MB with one decimal — decimal comma under German, the
  # `delimited_count/1` locale convention (same as the qualification proof).
  defp file_size_label(nil), do: nil

  defp file_size_label(bytes) when bytes < 1_000_000, do: "#{max(div(bytes, 1000), 1)} KB"

  defp file_size_label(bytes) do
    tenths = div(bytes, 100_000)
    separator = decimal_separator()
    "#{div(tenths, 10)}#{separator}#{rem(tenths, 10)} MB"
  end

  @doc "The accepted upload extensions, as one `accept` attribute value."
  def document_accept, do: EducationDocumentStore.extension_whitelist() |> Enum.join(",")

  # Every category previews the same three entries. Three because that is what
  # the whole card used to show, so no profile shows less than before; per
  # category because one shared budget starves whatever sorts last — a member
  # whose three newest rows are all Hochschulbildung lost their Ausbildung from
  # the card outright, heading and all (3 of the 73 members with a CV in the
  # dev copy, 2026-09). Unlike a work history there is no ranking to make
  # between these three: a Lehre is not worth less page than a Studium.
  @preview_cap 3

  @doc """
  The profile Education card's groups, in display order: one entry per non-empty
  CV category with its capped `:entries`, how many that is (`:shown`, what the
  card's footer measures itself against) and, where the cap cut something, the
  `hidden_note/1` naming what it left out. The twin of
  `VutuvWeb.WorkExperienceHTML.profile_groups/1`, which cuts blocks of clustered
  roles where this one cuts plain rows.
  """
  def profile_groups(educations) do
    for {kind, entries} <- group_by_kind(educations) do
      shown = Enum.take(entries, @preview_cap)

      %{
        kind: kind,
        entries: shown,
        shown: length(shown),
        hidden: hidden_note(Enum.drop(entries, @preview_cap))
      }
    end
  end

  @doc """
  A category's label (issue #849) — one wording for the form's picker, the
  entry show page and the group headings alike (unlike the work-experience
  kinds, the same term reads naturally in all three places).
  """
  def kind_label("university"), do: gettext("Higher Education")
  def kind_label("apprenticeship"), do: gettext("Vocational Training")
  def kind_label("school"), do: gettext("School Education")
  def kind_label(kind) when is_binary(kind), do: kind

  # Phase 4c: the member's label for the category when set, else the built-in.
  def kind_heading(kind, %Vutuv.Accounts.User{id: user_id}), do: kind_heading(kind, user_id)

  def kind_heading(kind, entries) when is_list(entries) do
    user_id =
      case entries do
        [%{user_id: id} | _] -> id
        _ -> nil
      end

    kind_heading(kind, user_id)
  end

  def kind_heading(kind, user_id) when is_binary(user_id) or is_nil(user_id) do
    case SectionKinds.stored_label(user_id, "education", kind) do
      label when is_binary(label) and label != "" -> label
      _ -> kind_label(kind)
    end
  end

  @doc "The `{label, value}` options for the form's category select (the member's own)."
  def kind_options(user_id \\ nil)

  def kind_options(user_id) when is_binary(user_id) do
    for kind <- SectionKinds.ordered(user_id, "education") do
      label =
        if is_binary(kind.label) and kind.label != "", do: kind.label, else: kind_label(kind.slug)

      {label, kind.slug}
    end
  end

  def kind_options(_user_id) do
    for kind <- Education.kinds(), do: {kind_label(kind), kind}
  end

  @doc """
  Category headings appear only once a non-university entry exists — the
  common degrees-only member keeps the familiar single unlabeled list.
  """
  def show_kind_headings?(educations) do
    Enum.any?(educations, &(&1.kind != "university"))
  end

  embed_templates("../templates/education/*")
end
