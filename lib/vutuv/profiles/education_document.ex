defmodule Vutuv.Profiles.EducationDocument do
  @moduledoc """
  One document (transcript, letter of attendance, …) attached to an education
  entry (phase 6, todo #8) — the 1:N counterpart of a certificate's single
  proof document. The bytes live on disk under `Vutuv.EducationDocument`
  (keyed by this row's id); the row carries the metadata the authorizing proxy
  and the AI image scan need.

  **Private by default.** The serving proxy
  (`VutuvWeb.EducationDocumentController`) always hands the bytes to the entry's
  owner; a document is shown to others only after the owner explicitly opts it
  in (stamping `public_consented_at`) and the moderation scan releases it. The
  moderation scan still runs on upload (a rejected document is removed from disk
  and this row with it).
  """

  use VutuvWeb, :model

  alias Vutuv.Moderation.ImageScans
  alias Vutuv.Profiles.Education

  schema "education_documents" do
    field(:filename, :string)
    field(:fingerprint, :string)
    field(:content_type, :string)
    field(:size, :integer)
    field(:moderation, :string)
    field(:position, :integer, default: 0)

    # Public-display choice and consent evidence, mirroring a published
    # Zeugnis: the single visibility tick carries the consent language and the
    # timestamp is stamped here, never cast from params.
    field(:public?, :boolean, default: false)
    field(:public_consented_at, :utc_datetime)

    belongs_to(:education, Education)
    belongs_to(:user, Vutuv.Accounts.User)

    timestamps()
  end

  @doc "Documents in the member's chosen order (upload order)."
  def ordered(query \\ __MODULE__), do: Vutuv.Ordering.by_position(query)

  @doc """
  Whether the AI image scan has released this document. With moderation off
  every upload starts released; with it on, a document is `"pending"` until the
  scan approves it. The owner is served their own document regardless (the
  review-cover pattern), so this only gates any future public surface.
  """
  def released?(%__MODULE__{moderation: moderation}), do: ImageScans.released?(moderation)

  @doc "Whether this document may be served on the public surface."
  def publicly_visible?(%__MODULE__{} = document),
    do: document.public? and released?(document)

  @doc """
  Builds a changeset based on the `model` and `params`.

  The metadata is written by the upload flow (controller), never from raw JSON,
  so the changeset only trims and length-checks the filename — a malformed value
  is a changeset error, never a raised Postgres 22001.
  """
  def changeset(document, params \\ %{}) do
    document
    |> cast(params, [:filename, :fingerprint, :content_type, :size, :moderation, :position])
    |> validate_length(:filename, max: 255)
    |> validate_length(:fingerprint, max: 64)
  end

  @doc """
  The visibility-only changeset for a document's public-display toggle.

  The single visibility checkbox carries the explicit consent language, so
  going from private to public stamps the consent time; staying public across
  an edit preserves the original stamp. Going back to private clears it.
  """
  def visibility_changeset(document, params \\ %{}) do
    document
    |> cast(params, [:public?])
    |> cast_visibility()
  end

  defp cast_visibility(changeset) do
    case {get_field(changeset, :public?), changeset.data.public?} do
      {true, true} ->
        changeset

      {true, _was} ->
        put_change(changeset, :public_consented_at, DateTime.utc_now(:second))

      {_now, _was} ->
        put_change(changeset, :public_consented_at, nil)
    end
  end
end
