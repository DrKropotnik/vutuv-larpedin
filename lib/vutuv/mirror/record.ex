defmodule Vutuv.Mirror.Record do
  @moduledoc """
  The internal provenance row for one mirrored profile record (phase 3). It
  maps a local section entry to the remote entry it came from and carries the
  diverge state:

    * `"synced"` — remote wins on the next sync;
    * `"diverged"` — the member edited the local record after the last sync, so
      auto-sync stops touching it until they resolve it on the mirror page;
    * `"local"` — the member deleted the local record (or chose "keep local"),
      so the remote entry is never re-created.

  `fingerprint` is the hash of the local attrs as last synced, which is how a
  local edit is noticed without any controller having to report it. `remote_data`
  keeps the last remote attrs so "take remote" can re-apply them. Nothing here
  is rendered on a public surface — the hard rule is that no notice anywhere
  says content was mirrored.
  """

  use VutuvWeb, :model

  @states ~w(synced diverged local)

  schema "mirror_records" do
    field(:subject_kind, :string)
    field(:subject_id, :binary_id)
    field(:remote_id, :string)
    field(:remote_updated_at, :utc_datetime)
    field(:state, :string, default: "synced")
    field(:fingerprint, :string)
    field(:remote_data, :map)
    field(:last_synced_at, :utc_datetime)

    belongs_to(:user, Vutuv.Accounts.User)
    belongs_to(:mirror_config, Vutuv.Mirror.Config, foreign_key: :mirror_config_id)

    timestamps()
  end

  def states, do: @states

  def changeset(record, params \\ %{}) do
    record
    |> cast(params, [
      :subject_kind,
      :subject_id,
      :remote_id,
      :remote_updated_at,
      :state,
      :fingerprint,
      :remote_data,
      :last_synced_at
    ])
    |> validate_required([:subject_kind, :subject_id, :remote_id])
    |> validate_inclusion(:state, @states)
    |> unique_constraint([:mirror_config_id, :subject_kind, :remote_id])
  end
end
