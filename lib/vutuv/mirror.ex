defmodule Vutuv.Mirror do
  @moduledoc """
  The vutuv.de mirror (phase 3, todo #11): a member opts to track a profile on
  another vutuv installation and mirror its updates into their own profile
  sections here. Two channels, one trigger:

    * **trigger & tracking** — a saved profile URL is detected (NodeInfo probe
      confirms the host runs vutuv) and stored as a `Vutuv.Mirror.Config` with
      the remote API token encrypted at rest;
    * **channel A — ActivityPub** — following the remote actor makes its posts
      arrive as pushes through the existing inbox machinery;
    * **channel B — the authenticated `/api/2.0`** — everything AP does not
      cover (profile sections, identity beyond name/avatar) is mirrored by the
      manual "Sync now" engine (`Vutuv.Mirror.Sync`), because the source profile
      is hidden from LLMs and the API is the honest channel.

  **Hard rule (user):** no notice anywhere that content was mirrored — no
  attribution labels, no "mirrored from" badges, no notifications on profiles,
  CVs, exports or agent docs. Provenance lives only in the internal
  `Vutuv.Mirror.Record` table. Operational emails to the owner about
  takedown/sync failures are still allowed; they are not content notices.

  The installation kill-switch is `Vutuv.Settings` key `mirroring_enabled`.
  """

  import Ecto.Query

  alias Vutuv.Accounts.User
  alias Vutuv.Fediverse
  alias Vutuv.Mirror.Config
  alias Vutuv.Mirror.Crypto
  alias Vutuv.Mirror.Http
  alias Vutuv.Mirror.Record
  alias Vutuv.Mirror.Sync
  alias Vutuv.Repo
  alias Vutuv.Settings

  @nodeinfo_rel "http://nodeinfo.diaspora.software/ns/schema/"

  @doc "Whether mirroring is enabled on this installation (the kill-switch)."
  defdelegate enabled?(), to: Settings, as: :mirroring_enabled?

  @doc "Whether a sync of `config` is inside the 5-minute cooldown."
  def cooldown?(%Config{} = config) do
    case config.last_synced_at do
      nil -> false
      at -> DateTime.diff(DateTime.utc_now(), at, :millisecond) < 5 * 60 * 1000
    end
  end

  # ── Detection ─────────────────────────────────────────────────────────────

  @doc """
  The profile a URL names, as `%{host, slug, actor_url, acct, profile_url}`, or
  `{:error, reason}` when it is not a `https://host/slug` shape or the host does
  not answer a vutuv NodeInfo document. SSRF-guarded (through `Vutuv.Mirror.Http`).
  """
  def detect(url) when is_binary(url) do
    with {:parse, %URI{scheme: "https", host: host, path: path}}
         when is_binary(host) <- {:parse, URI.parse(url)},
         {:shape, [slug]} <- {:shape, path |> String.split("/", trim: true)},
         {:ok, _nodeinfo} <- probe_nodeinfo(host) do
      {:ok,
       %{
         host: host,
         slug: slug,
         actor_url: "https://#{host}/#{slug}/actor",
         acct: "#{slug}@#{host}",
         profile_url: "https://#{host}/#{slug}"
       }}
    else
      {:parse, _} -> {:error, :https_only}
      {:shape, _} -> {:error, :not_a_profile_url}
      {:error, reason} -> {:error, reason}
    end
  end

  def detect(_url), do: {:error, :https_only}

  # Follow /.well-known/nodeinfo to the highest-version document and confirm
  # software.name == "vutuv". Returns the document or an error.
  defp probe_nodeinfo(host) do
    with {:ok, %{status: 200, body: body}} <- Http.get("https://#{host}/.well-known/nodeinfo"),
         {:ok, %{"links" => links}} when is_list(links) <- Http.decode_json(body),
         {:ok, href} <- pick_nodeinfo_link(links),
         {:ok, %{status: 200, body: doc_body}} <- Http.get(href),
         {:ok, doc} <- Http.decode_json(doc_body),
         true <- get_in(doc, ["software", "name"]) == "vutuv" do
      {:ok, doc}
    else
      {:ok, %{status: status}} -> {:error, {:http, status}}
      false -> {:error, :not_vutuv}
      {:error, reason} -> {:error, reason}
      _ -> {:error, :not_vutuv}
    end
  end

  defp pick_nodeinfo_link(links) do
    href =
      Enum.find_value(links, fn link ->
        rel = link["rel"]
        if is_binary(rel) and String.starts_with?(rel, @nodeinfo_rel), do: link["href"]
      end)

    if is_binary(href), do: {:ok, href}, else: {:error, :not_vutuv}
  end

  # ── Tracking ──────────────────────────────────────────────────────────────

  @doc """
  Track a remote profile for `user`: detect the URL, store the config with the
  token encrypted, and (when the member federates) follow the remote actor so
  its posts arrive over ActivityPub. Returns `{:ok, config}` or
  `{:error, reason}`.
  """
  def track(%User{} = user, params) do
    with true <- enabled?(),
         {:ok, profile} <- detect(params[:profile_url] || params["profile_url"]),
         token = params[:token] || params["token"],
         {:ok, config} <-
           %Config{user_id: user.id}
           |> Config.changeset(%{
             remote_actor_url: profile.actor_url,
             remote_acct: profile.acct,
             remote_profile_url: profile.profile_url,
             remote_slug: profile.slug,
             remote_host: profile.host,
             token_encrypted: if(token && token != "", do: Crypto.encrypt(token)),
             status: "active"
           })
           |> Repo.insert() do
      maybe_follow(user, config)
      {:ok, config}
    end
  end

  def track(_user, _params), do: {:error, :disabled}

  # Follow the remote actor only when the member actually federates; a failure
  # here never blocks the mirror (the API channel still works), it is recorded.
  defp maybe_follow(user, config) do
    if Fediverse.federated?(user) do
      case Fediverse.follow_remote(user, config.remote_acct) do
        {:ok, _} -> :ok
        {:error, reason} -> mark_error(config, "ap_follow: #{inspect(reason)}")
      end
    end
  end

  defp mark_error(config, message) do
    config |> Config.changeset(%{last_error: message}) |> Repo.update!()
  end

  @doc "Replace the stored (encrypted) token of a config."
  def update_token(%Config{} = config, token) when is_binary(token) do
    config
    |> Config.changeset(%{token_encrypted: Crypto.encrypt(token), last_error: nil})
    |> Repo.update()
  end

  @doc "Stop mirroring (the config and its records stay; status = stopped)."
  def stop(%Config{} = config) do
    Config.changeset(config, %{status: "stopped"}) |> Repo.update()
  end

  @doc "Resume a stopped config."
  def resume(%Config{} = config) do
    Config.changeset(config, %{status: "active", last_error: nil}) |> Repo.update()
  end

  @doc "Delete a config (its mirror records cascade)."
  def delete(%Config{} = config), do: Repo.delete(config)

  @doc "The member's mirror configs."
  def list_configs(user_id) do
    Config |> where([c], c.user_id == ^user_id) |> Repo.all() |> Repo.preload(:records)
  end

  @doc "The diverged records of one config, newest first."
  def diverged_records(%Config{id: id}) do
    Record
    |> where([r], r.mirror_config_id == ^id and r.state == "diverged")
    |> order_by([r], desc: r.inserted_at)
    |> Repo.all()
  end

  @doc """
  What the mirror page shows for one tracked record: the section key, an entry
  title (the local row's summary when there is one, the remote's as fallback,
  `""` when neither carries a title), and one summary line each for the local
  and the remote version. `local: nil` means the local row is gone; `remote: ""`
  means the stored remote data carries no title fields.
  """
  def record_details(%Record{} = record) do
    local = local_summary(record)
    remote = Sync.remote_entry_summary(record.subject_kind, record.remote_data)

    %{
      section: record.subject_kind,
      title: blank_to_nil(local) || blank_to_nil(remote) || "",
      local: local,
      remote: remote
    }
  end

  defp local_summary(%Record{subject_kind: kind, subject_id: subject_id}) do
    with schema when not is_nil(schema) <- subject_schema(kind),
         subject when not is_nil(subject) <- Sync.fetch_subject(schema, subject_id) do
      Sync.row_summary(subject)
    else
      _ -> nil
    end
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(text), do: text

  @doc """
  "Keep local": mark a diverged record `"local"` so auto-sync never touches it
  and the remote entry is never re-created.
  """
  def keep_local(%Record{} = record) do
    Record.changeset(record, %{state: "local"}) |> Repo.update()
  end

  @doc """
  Mark a record `"diverged"`: the local row is kept as-is and the remote
  stops offering updates until the member chooses Keep local / Take remote.
  """
  def mark_diverged(%Record{} = record) do
    Record.changeset(record, %{state: "diverged"}) |> Repo.update()
  end

  @doc """
  "Take remote": re-apply the stored remote attrs to the local record and mark
  it `"synced"` again. A no-op (error) when the local record is gone.
  """
  def take_remote(%Record{} = record) do
    with %{} = subject <- fetch_subject(record.subject_kind, record.subject_id),
         {:ok, _} <- apply_remote_attrs(record.subject_kind, subject, record.remote_data) do
      Record.changeset(record, %{state: "synced", last_synced_at: DateTime.utc_now()})
      |> Repo.update()
    else
      _ -> {:error, :not_found}
    end
  end

  defp fetch_subject(kind, id) do
    case subject_schema(kind) do
      nil -> nil
      schema -> Sync.fetch_subject(schema, id)
    end
  end

  defp apply_remote_attrs(_kind, _subject, nil), do: {:error, :no_remote_data}

  defp apply_remote_attrs(kind, subject, remote_data) do
    case subject_schema(kind) do
      nil ->
        {:error, :unknown_section}

      schema ->
        attrs = Sync.remote_attrs_public(kind, remote_data)
        schema.changeset(subject, attrs) |> Repo.update()
    end
  end

  @doc """
  The remote actor is gone (a `Delete`/410): stop every config tracking it and
  purge the mirrored records it owned. Returns the number of configs stopped.
  """
  def remote_gone(actor_url) when is_binary(actor_url) do
    configs = Repo.all(from(c in Config, where: c.remote_actor_url == ^actor_url))

    Enum.each(configs, fn config ->
      purge_synced_records(config)

      Config.changeset(config, %{status: "stopped", last_error: "remote_deleted"})
      |> Repo.update!()
    end)

    length(configs)
  end

  def remote_gone(_), do: 0

  defp purge_synced_records(config) do
    records =
      Repo.all(from(r in Record, where: r.mirror_config_id == ^config.id and r.state == "synced"))

    Enum.each(records, fn record ->
      case fetch_subject(record.subject_kind, record.subject_id) do
        nil -> :ok
        subject -> Repo.delete!(subject)
      end

      Repo.delete!(record)
    end)
  end

  @doc false
  def subject_schema("work_experiences"), do: Vutuv.Profiles.WorkExperience
  def subject_schema("educations"), do: Vutuv.Profiles.Education
  def subject_schema("qualifications"), do: Vutuv.Profiles.Qualification
  def subject_schema("languages"), do: Vutuv.Profiles.Language
  def subject_schema("publications"), do: Vutuv.Profiles.Publication
  def subject_schema("links"), do: Vutuv.Profiles.Url
  def subject_schema("social_media_accounts"), do: Vutuv.Profiles.SocialMediaAccount
  def subject_schema("messengers"), do: Vutuv.Profiles.Messenger
  def subject_schema("addresses"), do: Vutuv.Profiles.Address
  def subject_schema("phone_numbers"), do: Vutuv.Profiles.PhoneNumber
  def subject_schema("custom_sections"), do: Vutuv.Profiles.CustomSection
  def subject_schema(_), do: nil

  @doc "Stamp a successful sync onto the config."
  def mark_synced(%Config{} = config, summary) do
    Config.changeset(config, %{
      last_synced_at: DateTime.utc_now() |> DateTime.truncate(:second),
      last_sync_summary: Jason.encode!(summary),
      last_error: nil
    })
    |> Repo.update()
  end

  @doc "Record a sync failure on the config."
  def mark_failed(%Config{} = config, reason) do
    Config.changeset(config, %{last_error: inspect(reason)}) |> Repo.update()
  end

  @doc """
  Enqueue `Vutuv.Mirror.Sync.run/1` for `config` under the TaskSupervisor (the
  `Emailer.deliver_async/1` shape), so the "Sync now" button never blocks the
  request on the network.
  """
  def enqueue_sync(%Config{} = config) do
    Task.Supervisor.start_child(Vutuv.TaskSupervisor, fn ->
      case Sync.run(config) do
        {:ok, _summary} -> :ok
        {:error, reason} -> mark_failed(config, reason)
      end
    end)
  end
end
