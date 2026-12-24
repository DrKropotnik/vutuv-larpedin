defmodule Vutuv.Mirror.Config do
  @moduledoc """
  One tracked remote vutuv profile (phase 3): the member's opt-in to mirror
  another installation's profile of themselves into their own sections here.

  `token_encrypted` holds the remote API token sealed by `Vutuv.Mirror.Crypto`
  (never plaintext). `status` is `"active"` or `"stopped"`; `sync_sections`
  narrows what a sync pulls (empty = every section). The provenance of the
  mirrored records themselves lives in `Vutuv.Mirror.Record`, not here.
  """

  use VutuvWeb, :model

  @statuses ~w(active stopped)

  schema "mirror_configs" do
    field(:remote_actor_url, :string)
    field(:remote_acct, :string)
    field(:remote_profile_url, :string)
    field(:remote_slug, :string)
    field(:remote_host, :string)
    field(:token_encrypted, :string)
    field(:status, :string, default: "active")
    field(:sync_sections, {:array, :string}, default: [])
    field(:last_synced_at, :utc_datetime)
    field(:last_sync_summary, :string)
    field(:last_error, :string)

    belongs_to(:user, Vutuv.Accounts.User)
    has_many(:records, Vutuv.Mirror.Record, foreign_key: :mirror_config_id)

    timestamps()
  end

  def statuses, do: @statuses

  def changeset(config, params \\ %{}) do
    config
    |> cast(params, [
      :remote_actor_url,
      :remote_acct,
      :remote_profile_url,
      :remote_slug,
      :remote_host,
      :token_encrypted,
      :status,
      :sync_sections,
      :last_synced_at,
      :last_sync_summary,
      :last_error
    ])
    |> validate_required([:remote_actor_url])
    |> validate_inclusion(:status, @statuses)
    |> unique_constraint([:user_id, :remote_actor_url])
  end
end
