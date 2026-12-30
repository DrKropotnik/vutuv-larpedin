defmodule Vutuv.Mirror.Sync do
  @moduledoc """
  The manual "Sync now" engine (phase 3): one force-fetch of the complete
  remote profile over the authenticated `/api/2.0` channel, applied under the
  diverge policy. No polling GenServer, no intervals — the member presses the
  button, this runs once, in a `Vutuv.TaskSupervisor` task (the
  `Emailer.deliver_async/1` shape).

  Per record, the rule is:

    * no mirror record yet → create the local entry, record it `"synced"`;
    * the local entry is gone → mark the record `"local"`, never re-create;
    * the record is `"diverged"` or `"local"` → leave it alone (the member
      resolves it on the mirror page);
    * the record is `"synced"` but the local entry no longer matches the last
      sync's fingerprint → a local edit: flip to `"diverged"`, skip;
    * otherwise → remote wins: write the remote attrs, refresh the fingerprint.

  Entries the remote no longer lists are dropped for `"synced"` records only.
  Identity is limited to the headline (the one field the API profile doc and
  the local user changeset agree on without risk); name/avatar travel over the
  ActivityPub channel when the member follows the remote actor.
  """

  import Ecto.Query

  alias Vutuv.Accounts.User
  alias Vutuv.Mirror
  alias Vutuv.Mirror.Config
  alias Vutuv.Mirror.Http
  alias Vutuv.Mirror.Record
  alias Vutuv.Profiles.Address
  alias Vutuv.Profiles.CustomSection
  alias Vutuv.Profiles.Education
  alias Vutuv.Profiles.Language
  alias Vutuv.Profiles.Messenger
  alias Vutuv.Profiles.PhoneNumber
  alias Vutuv.Profiles.Publication
  alias Vutuv.Profiles.Qualification
  alias Vutuv.Profiles.SocialMediaAccount
  alias Vutuv.Profiles.Url
  alias Vutuv.Profiles.WorkExperience
  alias Vutuv.Repo
  alias Vutuv.Settings

  @cooldown_ms 5 * 60 * 1000

  # section => {schema, remote-entry → attrs function}. A function rather than a
  # module attribute so the `&fun/1` captures resolve against the private mappers
  # defined below (an attribute expands before they exist).
  defp sections_map do
    %{
      "work_experiences" => {WorkExperience, &work_attrs/1},
      "educations" => {Education, &education_attrs/1},
      "qualifications" => {Qualification, &qualification_attrs/1},
      "languages" => {Language, &language_attrs/1},
      "publications" => {Publication, &publication_attrs/1},
      "links" => {Url, &link_attrs/1},
      "social_media_accounts" => {SocialMediaAccount, &social_attrs/1},
      "messengers" => {Messenger, &messenger_attrs/1},
      "addresses" => {Address, &address_attrs/1},
      "phone_numbers" => {PhoneNumber, &phone_attrs/1},
      "custom_sections" => {CustomSection, &custom_section_attrs/1}
    }
  end

  @doc "Every section a sync can pull, in a stable order."
  def sections, do: Map.keys(sections_map())

  @doc """
  Run one full sync for `config`. Returns `{:ok, summary}` (a map of
  created/updated/removed/skipped counts + the headline flag) or
  `{:error, reason}` (`:disabled`, `:cooldown`, `:missing_token`,
  `:unauthorized`, `:gone`, `{:http, _}`, `:bad_json`).
  """
  def run(%Config{} = config, opts \\ []) do
    cond do
      not Settings.mirroring_enabled?() ->
        {:error, :disabled}

      not Keyword.get(opts, :force, false) and cooldown?(config) ->
        {:error, :cooldown}

      true ->
        do_run(config)
    end
  end

  defp do_run(config) do
    with {:ok, token} <- decrypt_token(config),
         {:ok, base} <- api_base(config),
         {:ok, profile} <- fetch_profile(base, config.remote_slug, token),
         {:ok, identity} <- sync_identity(config, profile),
         {:ok, section_summary} <- sync_sections(config, base, token, profile) do
      summary = Map.merge(identity, section_summary)
      Mirror.mark_synced(config, summary)
      {:ok, summary}
    end
  end

  # ── Preview & apply: the ORCID/LinkedIn-import shape the mirror UI uses ──
  #
  # `run/2` above is the legacy bulk engine (programmatic only — nothing in the
  # UI calls it any more): it wrote everything it could see, which duplicated
  # every local row the record table did not know (the first sync against a
  # profile the member had filled by hand created a second copy of each entry)
  # and hid per-section failures inside a totals-only flash. `preview/1`
  # replaces that with the shape the member already knows from the imports:
  # every difference becomes a candidate the member ticks, `apply/4` writes
  # only the ticked ones — plus the update rows whose radio says "keep local
  # / mark diverged" — in one transaction.

  @doc """
  What a sync *would* change — fetched and classified, **written nowhere**
  (not even `last_synced_at`: a preview is not a sync).

  Candidates with a checkbox:

    * `:add` — a remote entry with no record and no local match;
    * `:link` — a remote entry with no record, but exactly one *unmanaged*
      local row (no record points at it) is content-identical: adopt that row
      instead of duplicating it. This is the duplicate detection the bulk
      engine never had;
    * `:update` — a managed, locally unedited row the remote has changed;
    * `:remove` — a managed row the remote no longer lists. Unticked by
      default: deletion is a choice, never a side effect;
    * `:headline` — the remote headline differs from the local one.

  Info rows (no checkbox): `:section_error` (the remote does not serve the
  section — an upstream installation routes no educations at all), `:skipped`
  (the remote sent the entry without an id), `:invalid` (the local changeset
  would reject it, with the reason), `:diverged` (a local edit since the last
  sync — resolved on the mirror page) and `:stale_record` (the local row is
  already gone).
  """
  def preview(%Config{} = config) do
    with {:ok, token} <- decrypt_token(config),
         {:ok, base} <- api_base(config),
         {:ok, profile} <- fetch_profile(base, config.remote_slug, token) do
      headline = headline_candidate(config, profile)

      sections =
        Enum.map(wanted_sections(config), &preview_section(config, base, token, profile, &1))

      {:ok, %{headline: headline, sections: sections}}
    end
  end

  defp preview_section(config, base, token, profile, section) do
    {schema, from_entry} = Map.fetch!(sections_map(), section)

    case fetch_section(base, config.remote_slug, section, token, profile) do
      {:ok, entries} ->
        {section, classify_section(config, section, schema, from_entry, entries)}

      {:error, reason} ->
        {section, [%{type: :section_error, section: section, note: inspect(reason)}]}
    end
  end

  @doc """
  The checkbox candidates as the hidden payload the apply step reads back —
  the ORCID import's `payload_map/1` contract. UUIDs ride as strings; attrs
  are the canonical local attrs the mappers produce (Jason-safe).
  """
  def payload_map(%{headline: headline, sections: sections}) do
    (Enum.flat_map(sections, &elem(&1, 1)) ++ List.wrap(headline))
    |> Enum.filter(&checkbox?/1)
    |> Enum.map(fn c ->
      %{
        id: c.id,
        type: Atom.to_string(c.type),
        section: c.section,
        # Map.get: not every candidate type carries every key (an :add has no
        # subject, a :headline has no remote_id).
        remote_id: Map.get(c, :remote_id),
        subject_id: dump_id(Map.get(c, :subject_id)),
        record_id: dump_id(Map.get(c, :record_id)),
        attrs: Map.get(c, :attrs)
      }
    end)
  end

  # The payload's home is JSON, and ids already ride as strings (every schema
  # takes its primary keys from `Vutuv.UUIDv7`, whose Elixir form is the
  # string). The one exception is `Record.subject_id`, declared `:binary_id`:
  # a 16-byte binary is converted with `Ecto.UUID.load/1` — `dump/1` goes the
  # other way and answers `{:ok, binary}`, which Jason cannot encode.
  defp dump_id(nil), do: nil

  defp dump_id(<<_::binary-16>> = bin) do
    case Ecto.UUID.load(bin) do
      {:ok, string} -> string
      :error -> nil
    end
  end

  defp dump_id(string) when is_binary(string), do: string

  @doc """
  Whether a preview candidate is actionable (the other types are info rows).
  Public because the preview template splits the two lists with it: the
  actionable ones render as a tick — an update row renders its tick plus the
  keep-local radio pair, the rest a plain checkbox.
  """
  def checkbox?(%{type: type}), do: type in [:add, :link, :update, :remove, :headline]

  @doc """
  Write the ticked candidates in **one transaction** and record the sync.

  The payload is client-controlled (the ORCID import's posture): every write
  goes through the owner-scoped changeset or an explicit `user_id` equality
  check against the config, so a tampered payload can at most touch rows that
  already belong to the member — never another member's.
  """
  def apply(%Config{} = config, payload, selected)
      when is_list(payload) and is_list(selected) do
    apply(config, payload, selected, [])
  end

  @doc """
  `apply/3` plus the ids whose update row chose "keep local / mark diverged"
  on the preview (`update_action[id]`). A diverged update id marks its owned
  record `"diverged"` and writes the local row **nowhere**; a ticked update id
  applies normally; when the same id arrives in both lists, diverged wins.
  """
  def apply(%Config{} = config, payload, selected, diverged)
      when is_list(payload) and is_list(selected) and is_list(diverged) do
    # The payload's home is the hidden form input: JSON in, JSON out. The
    # round-trip makes `payload_map/1`'s atom-keyed output directly usable and
    # guarantees the single string-keyed shape every clause below matches.
    payload = Jason.decode!(Jason.encode!(payload))
    set = MapSet.new(selected)
    diverged_set = MapSet.new(diverged)

    chosen =
      for %{"id" => id} = candidate <- payload, chosen?(candidate, id, set, diverged_set) do
        candidate
      end

    Repo.transaction(fn ->
      tally =
        Enum.reduce(chosen, empty_tally(), fn candidate, acc ->
          apply_chosen(config, candidate, acc, diverged_set)
        end)

      Mirror.mark_synced(config, applied_summary(tally))
      tally
    end)
  end

  # An update candidate rides into the transaction when it is ticked **or**
  # when its row carries the diverge radio; every other kind only when ticked.
  defp chosen?(%{"type" => "update"}, id, set, diverged_set) do
    MapSet.member?(set, id) or MapSet.member?(diverged_set, id)
  end

  defp chosen?(%{"id" => id}, _id, set, _diverged_set) do
    MapSet.member?(set, id)
  end

  # The update row's radio: "keep local / mark diverged" wins over the tick —
  # the record is marked, the local row is not written.
  defp apply_chosen(config, %{"type" => "update"} = candidate, tally, diverged_set) do
    if MapSet.member?(diverged_set, candidate["id"]) do
      diverge_chosen(config, candidate, tally)
    else
      apply_candidate(config, candidate, tally)
    end
  end

  defp apply_chosen(config, candidate, tally, _diverged_set) do
    apply_candidate(config, candidate, tally)
  end

  # The diverged half of an update row: mark the owned record `"diverged"` and
  # leave the local row untouched. A record that is not the member's counts as
  # skipped, like every other ownership miss.
  defp diverge_chosen(config, candidate, tally) do
    section = candidate["section"]

    case owned_record(config, candidate["record_id"]) do
      nil ->
        bump(tally, :skipped, section)

      record ->
        case record |> Record.changeset(%{state: "diverged"}) |> Repo.update(mode: :savepoint) do
          {:ok, _record} -> bump(tally, :diverged, section)
          {:error, _} -> bump(tally, :skipped, section)
        end
    end
  end

  defp empty_tally,
    do: %{
      created: 0,
      linked: 0,
      updated: 0,
      removed: 0,
      diverged: 0,
      skipped: 0,
      headline: false,
      by_section: %{}
    }

  defp section_defaults,
    do: %{created: 0, linked: 0, updated: 0, removed: 0, diverged: 0, skipped: 0}

  # The guard keeps the counter key inside the integer-valued set — the tally
  # also carries `headline` (boolean) and `by_section` (map), and the type
  # checker refuses `&1 + 1` over those. The section map is built with plain
  # puts: `put_in` refuses to create the intermediate map for a first-counted
  # section ("could not put/update key on a nil value").
  defp bump(tally, key, section)
       when key in [:created, :linked, :updated, :removed, :diverged, :skipped] do
    section_tally =
      Map.merge(section_defaults(), Map.get(tally.by_section, section, %{}))

    tally
    |> Map.update!(key, &(&1 + 1))
    |> Map.put(
      :by_section,
      Map.put(tally.by_section, section, Map.put(section_tally, key, section_tally[key] + 1))
    )
  end

  defp bump_headline(tally, section) do
    section_tally =
      Map.merge(section_defaults(), Map.get(tally.by_section, section, %{}))

    tally
    |> Map.put(:headline, true)
    |> Map.put(
      :by_section,
      Map.put(tally.by_section, section, Map.put(section_tally, :headline, 1))
    )
  end

  defp applied_summary(%{by_section: by_section, headline: headline}) do
    Map.put(by_section, "headline", headline)
  end

  defp apply_candidate(config, %{"type" => "add", "section" => section} = candidate, tally) do
    schema = section_schema(section)
    attrs = candidate["attrs"] || %{}

    changeset =
      schema
      |> build_struct(config.user_id)
      |> schema.changeset(attrs)

    case Repo.insert(changeset, mode: :savepoint) do
      {:ok, row} ->
        finish_add(config, section, row, candidate["remote_id"], attrs, tally)

      {:error, _} ->
        bump(tally, :skipped, section)
    end
  end

  defp apply_candidate(config, %{"type" => "link", "section" => section} = candidate, tally) do
    schema = section_schema(section)

    case owned_subject(schema, config, candidate["subject_id"]) do
      nil ->
        bump(tally, :skipped, section)

      row ->
        insert_link_record(
          config,
          section,
          row,
          candidate["remote_id"],
          candidate["attrs"] || %{},
          tally
        )
    end
  end

  defp apply_candidate(config, %{"type" => "update", "section" => section} = candidate, tally) do
    schema = section_schema(section)
    attrs = candidate["attrs"] || %{}

    case {owned_subject(schema, config, candidate["subject_id"]),
          owned_record(config, candidate["record_id"])} do
      {%{id: _} = row, %Record{id: _} = record} ->
        update_subject(schema, row, record, attrs, section, tally)

      _ ->
        bump(tally, :skipped, section)
    end
  end

  defp apply_candidate(config, %{"type" => "remove", "section" => section} = candidate, tally) do
    schema = section_schema(section)

    case owned_record(config, candidate["record_id"]) do
      nil ->
        bump(tally, :skipped, section)

      record ->
        remove_subject(schema, config, record, tally, section)
    end
  end

  defp apply_candidate(config, %{"type" => "headline"} = candidate, tally) do
    attrs = candidate["attrs"] || %{}

    case Repo.get(User, config.user_id) do
      nil ->
        bump(tally, :skipped, "profile")

      user ->
        case User.changeset(user, %{"headline" => attrs["headline"]})
             |> Repo.update(mode: :savepoint) do
          {:ok, _} -> bump_headline(tally, "profile")
          {:error, _} -> bump(tally, :skipped, "profile")
        end
    end
  end

  defp apply_candidate(_config, _candidate, tally), do: tally

  # Each candidate kind's write pipeline, kept shallow (one concern per helper)
  # and grouped after the clauses above so Ecto sees them as one function.

  defp finish_add(config, section, row, remote_id, attrs, tally) do
    case insert_record(config, section, row, remote_id, attrs) do
      :ok ->
        bump(tally, :created, section)

      {:error, _} ->
        Repo.delete(row, mode: :savepoint)
        bump(tally, :skipped, section)
    end
  end

  defp insert_link_record(config, section, row, remote_id, attrs, tally) do
    case insert_record(config, section, row, remote_id, attrs) do
      :ok -> bump(tally, :linked, section)
      {:error, _} -> bump(tally, :skipped, section)
    end
  end

  defp update_subject(schema, row, record, attrs, section, tally) do
    case row |> schema.changeset(attrs) |> Repo.update(mode: :savepoint) do
      {:ok, row} ->
        finish_update(record, schema, row, attrs, section, tally)

      {:error, _} ->
        bump(tally, :skipped, section)
    end
  end

  defp finish_update(record, schema, row, attrs, section, tally) do
    case refresh_record(record, schema, row, attrs) do
      :ok -> bump(tally, :updated, section)
      {:error, _} -> bump(tally, :skipped, section)
    end
  end

  defp remove_subject(schema, config, record, tally, section) do
    case owned_subject(schema, config, record.subject_id) do
      nil ->
        delete_record_and_bump(record, tally, section)

      row ->
        delete_subject_and_record(row, record, tally, section)
    end
  end

  defp delete_subject_and_record(row, record, tally, section) do
    case Repo.delete(row, mode: :savepoint) do
      {:ok, _} -> delete_record_and_bump(record, tally, section)
      {:error, _} -> bump(tally, :skipped, section)
    end
  end

  defp delete_record_and_bump(record, tally, section) do
    case Repo.delete(record, mode: :savepoint) do
      {:ok, _} -> bump(tally, :removed, section)
      {:error, _} -> bump(tally, :skipped, section)
    end
  end

  defp section_schema(section) do
    {schema, _} = Map.fetch!(sections_map(), section)
    schema
  end

  # The row a payload id points at, only when it belongs to the config's member.
  defp owned_subject(schema, config, subject_id) do
    with id when is_binary(id) <- subject_id,
         {:ok, uuid} <- Ecto.UUID.cast(id),
         row when not is_nil(row) <- Repo.get(schema, uuid),
         true <- row.user_id == config.user_id do
      row
    else
      _ -> nil
    end
  end

  defp owned_record(config, record_id) do
    with id when is_binary(id) <- record_id,
         {:ok, uuid} <- Ecto.UUID.cast(id),
         %Record{mirror_config_id: cid, user_id: uid} = record
         when cid == config.id and uid == config.user_id <-
           Repo.get(Record, uuid) do
      record
    else
      _ -> nil
    end
  end

  # The record insert shared by `:add` and `:link`. The fingerprint is taken
  # from the stored row (the canonical attrs), so a round-trip through the
  # changeset can never leave a fingerprint the next preview disagrees with.
  defp insert_record(config, section, row, remote_id, attrs) do
    schema = row.__struct__
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    %Record{user_id: config.user_id, mirror_config_id: config.id}
    |> Record.changeset(%{
      subject_kind: section,
      subject_id: row.id,
      remote_id: remote_id,
      state: "synced",
      fingerprint: fingerprint(current_attrs(schema, row)),
      remote_data: attrs,
      last_synced_at: now
    })
    |> Repo.insert(mode: :savepoint)
    |> case do
      {:ok, _record} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp refresh_record(record, schema, row, attrs) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    record
    |> Record.changeset(%{
      state: "synced",
      fingerprint: fingerprint(current_attrs(schema, row)),
      remote_data: attrs,
      last_synced_at: now
    })
    |> Repo.update(mode: :savepoint)
    |> case do
      {:ok, _record} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Force-link a remote entry to a chosen existing local row, even when their
  content differs or the match was ambiguous. The record lands `"diverged"`:
  the local row is kept untouched, and the mirrors page offers Keep local /
  Take remote from there.
  """
  def force_link(%Config{} = config, params) when is_map(params) do
    section = params["section"]
    attrs = params["attrs"] || %{}
    remote_id = params["remote_id"]
    subject_id = params["subject_id"]

    with section when is_binary(section) <- section,
         true <- Map.has_key?(sections_map(), section),
         remote_id when is_binary(remote_id) and remote_id != "" <- remote_id,
         schema = section_schema(section),
         %{id: _} = row <- owned_subject(schema, config, subject_id),
         nil <- existing_record(config, section, remote_id) do
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      %Record{user_id: config.user_id, mirror_config_id: config.id}
      |> Record.changeset(%{
        subject_kind: section,
        subject_id: row.id,
        remote_id: remote_id,
        state: "diverged",
        fingerprint: fingerprint(current_attrs(schema, row)),
        remote_data: attrs,
        last_synced_at: now
      })
      |> Repo.insert()
      |> case do
        {:ok, record} -> {:ok, record}
        {:error, reason} -> {:error, reason}
      end
    else
      %Record{} -> {:error, :already_linked}
      nil -> {:error, :invalid}
      _ -> {:error, :invalid}
    end
  end

  defp existing_record(config, section, remote_id) do
    Repo.one(
      from(r in Record,
        where:
          r.mirror_config_id == ^config.id and r.subject_kind == ^section and
            r.remote_id == ^remote_id
      )
    )
  end

  # ── preview classification ──

  defp wanted_sections(config) do
    case config.sync_sections do
      [] -> sections()
      list -> Enum.filter(list, &Map.has_key?(sections_map(), &1))
    end
  end

  defp classify_section(config, section, schema, from_entry, entries) do
    records =
      Repo.all(
        from(r in Record,
          where: r.mirror_config_id == ^config.id and r.subject_kind == ^section
        )
      )

    by_remote_id = Map.new(records, &{&1.remote_id, &1})
    # `Record.subject_id` is a `:binary_id` (binary), row ids are strings —
    # normalise both through `dump_id/1` so the managed-row exclusion actually
    # matches instead of comparing a binary against a string.
    managed = MapSet.new(records, &dump_id(&1.subject_id))
    unmanaged = unmanaged_rows(section, schema, config.user_id, managed)

    # The ids the remote currently lists — filter before building the set:
    # `MapSet.new/2` transforms, it does not filter (passing a predicate here
    # once made `listed` a set of booleans and every synced record look
    # unlisted).
    listed =
      entries
      |> Enum.map(& &1["id"])
      |> Enum.reject(&is_nil/1)
      |> MapSet.new()

    Enum.flat_map(entries, fn entry ->
      classify_entry(config, section, schema, from_entry, entry, by_remote_id, unmanaged)
    end) ++ removal_candidates(section, schema, records, listed)
  end

  defp classify_entry(config, section, schema, from_entry, entry, by_remote_id, unmanaged) do
    case entry["id"] do
      remote_id when is_binary(remote_id) ->
        attrs = from_entry.(entry)
        fp = fingerprint(attrs)

        case Map.fetch(by_remote_id, remote_id) do
          {:ok, record} ->
            managed_candidate(section, record, schema, attrs, fp, remote_id)

          :error ->
            unmanaged_candidate(section, schema, config.user_id, attrs, fp, remote_id, unmanaged)
        end

      _ ->
        attrs = from_entry.(entry)

        [
          %{
            type: :skipped,
            section: section,
            title: candidate_title(section, attrs),
            note: "the remote entry has no id"
          }
        ]
    end
  end

  defp managed_candidate(section, record, schema, attrs, remote_fp, remote_id) do
    subject = fetch_subject(schema, record.subject_id)

    cond do
      is_nil(subject) ->
        [
          %{
            type: :stale_record,
            section: section,
            note: "the local row is already gone",
            title: nil
          }
        ]

      record.state in ["diverged", "local"] ->
        [diverged_candidate(section, record, subject, local_note(record.state))]

      fingerprint(current_attrs(schema, subject)) != record.fingerprint ->
        [diverged_candidate(section, record, subject, "edited locally")]

      remote_fp == record.fingerprint ->
        # Already up to date: no candidate, nothing for the member to do.
        []

      true ->
        update_or_invalid_candidate(section, record, subject, schema, attrs, remote_id)
    end
  end

  defp local_note("local"), do: "kept local"
  defp local_note("diverged"), do: "marked diverged"
  defp local_note(_state), do: "edited locally"

  defp update_or_invalid_candidate(section, record, subject, schema, attrs, remote_id) do
    case prevalidate(schema, subject, attrs) do
      :ok ->
        [
          %{
            type: :update,
            section: section,
            id: "mirror:update:#{section}:#{remote_id}",
            select?: true,
            attrs: attrs,
            remote_id: remote_id,
            subject_id: subject.id,
            record_id: record.id,
            title: candidate_title(section, attrs),
            facts: candidate_facts(section, attrs)
          }
        ]

      errors ->
        [
          %{
            type: :invalid,
            section: section,
            title: candidate_title(section, attrs),
            note: errors
          }
        ]
    end
  end

  defp diverged_candidate(section, record, subject, note) do
    %{
      type: :diverged,
      section: section,
      record_id: record.id,
      subject_id: subject.id,
      title: candidate_title(section, current_attrs(subject.__struct__, subject)),
      note: note
    }
  end

  defp unmanaged_candidate(section, schema, user_id, attrs, fp, remote_id, unmanaged) do
    title = candidate_title(section, attrs)
    facts = candidate_facts(section, attrs)

    case Enum.filter(unmanaged, &(&1.fp == fp)) do
      [single] ->
        [
          %{
            type: :link,
            section: section,
            id: "mirror:link:#{section}:#{remote_id}",
            select?: true,
            attrs: attrs,
            remote_id: remote_id,
            subject_id: single.id,
            title: title,
            facts: facts
          }
        ]

      [_ | _] = many ->
        [
          %{
            type: :link_ambiguous,
            section: section,
            remote_id: remote_id,
            attrs: attrs,
            title: title,
            note: "#{length(many)} identical local rows — resolve manually",
            link_options: link_options(unmanaged)
          }
        ]

      [] ->
        case prevalidate(schema, build_struct(schema, user_id), attrs) do
          :ok ->
            [
              %{
                type: :add,
                section: section,
                id: "mirror:add:#{section}:#{remote_id}",
                select?: true,
                attrs: attrs,
                remote_id: remote_id,
                title: title,
                facts: facts,
                link_options: link_options(unmanaged)
              }
            ]

          errors ->
            [%{type: :invalid, section: section, title: title, note: errors}]
        end
    end
  end

  defp link_options(unmanaged) do
    Enum.map(unmanaged, &%{id: &1.id, title: &1.title || &1.id})
  end

  # The local rows no record points at — the pool a `:link` candidate can
  # adopt. Fingerprinted with the same machinery the diverge check uses, so
  # "identical" means byte-identical canonical attrs.
  defp unmanaged_rows(section, schema, user_id, managed_ids) do
    from(r in schema, where: r.user_id == ^user_id)
    |> Repo.all()
    |> Enum.reject(&MapSet.member?(managed_ids, &1.id))
    |> Enum.map(fn row ->
      attrs = current_attrs(schema, row)
      %{id: row.id, fp: fingerprint(attrs), title: candidate_title(section, attrs)}
    end)
  end

  defp removal_candidates(section, schema, records, listed) do
    records
    |> Enum.filter(&(&1.state == "synced" and not MapSet.member?(listed, &1.remote_id)))
    |> Enum.flat_map(fn record ->
      case fetch_subject(schema, record.subject_id) do
        nil ->
          []

        subject ->
          attrs = current_attrs(schema, subject)

          [
            %{
              type: :remove,
              section: section,
              id: "mirror:remove:#{section}:#{record.id}",
              select?: false,
              remote_id: record.remote_id,
              subject_id: subject.id,
              record_id: record.id,
              title: candidate_title(section, attrs),
              facts: candidate_facts(section, attrs),
              note: "the remote no longer lists this"
            }
          ]
      end
    end)
  end

  defp headline_candidate(config, profile) do
    case profile do
      %{"headline_markdown" => headline} when is_binary(headline) and headline != "" ->
        user = Repo.get(User, config.user_id)

        if user && user.headline != headline do
          %{
            type: :headline,
            section: "profile",
            id: "mirror:headline",
            select?: true,
            attrs: %{headline: headline},
            title: headline
          }
        end

      _ ->
        nil
    end
  end

  # Run the local changeset without writing: an entry it would reject becomes
  # an `:invalid` info row with the reason instead of a silent `:skipped`
  # count (the old engine's languages/social-media skips were exactly this,
  # invisible after the fact).
  defp prevalidate(schema, struct, attrs) do
    changeset = schema.changeset(struct, attrs)

    if changeset.valid? do
      :ok
    else
      changeset_errors(changeset)
    end
  end

  defp changeset_errors(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(&interpolate_error/1)
    |> Enum.map_join("; ", fn {field, msgs} -> "#{field} #{Enum.join(msgs, ", ")}" end)
  end

  defp interpolate_error({msg, opts}) do
    Regex.replace(~r"{(\w+)}", msg, fn _, key -> to_string(opts[key]) end)
  end

  # The display title/facts per section, from the canonical attrs. Data, not
  # UI copy: the template wraps these in its own gettext strings.
  defp candidate_title("work_experiences", a), do: join_present([a[:title], a[:organization]])
  defp candidate_title("educations", a), do: join_present([a[:degree], a[:school]])
  defp candidate_title("qualifications", a), do: join_present([a[:name], a[:issuer]])
  defp candidate_title("languages", a), do: join_present([a[:custom_name], a[:language_code]])
  defp candidate_title("publications", a), do: join_present([a[:title], a[:publisher]])
  defp candidate_title("links", a), do: join_present([a[:description], a[:value]])
  defp candidate_title("social_media_accounts", a), do: join_present([a[:provider], a[:value]])
  defp candidate_title("messengers", a), do: join_present([a[:provider], a[:value]])

  defp candidate_title("addresses", a),
    do: join_present([a[:line_1], a[:city], a[:country]])

  defp candidate_title("phone_numbers", a), do: join_present([a[:value]])
  defp candidate_title("custom_sections", a), do: join_present([a[:title]])
  defp candidate_title(_section, _attrs), do: ""

  defp candidate_facts("work_experiences", a), do: year_range(a[:start_year], a[:end_year])
  defp candidate_facts("educations", a), do: year_range(a[:start_year], a[:end_year])
  defp candidate_facts("publications", a), do: year_range(a[:published_year], nil)
  defp candidate_facts("qualifications", a), do: year_range(a[:awarded_year], nil)
  defp candidate_facts("languages", a), do: a[:proficiency]
  defp candidate_facts(_section, _attrs), do: nil

  defp join_present(parts),
    do: parts |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(", ")

  # ── Record summaries for the mirrors page ──
  #
  # `Vutuv.Mirror.record_details/1` renders one line per version of a tracked
  # record; both lines are built here, next to the title machinery the preview
  # already uses, so a record and its preview candidate read alike.

  @doc """
  A one-line summary of a local subject row — its title (plus years where the
  section carries them), the same text the preview shows for it.
  """
  def row_summary(row) do
    schema = row.__struct__
    attrs = current_attrs(schema, row)
    section = section_of(schema)

    [candidate_title(section, attrs), candidate_facts(section, attrs)]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(" · ")
  end

  @doc """
  A one-line summary of a stored `remote_data` map. `remote_data` holds two
  shapes — the raw remote entry (the legacy bulk engine) and the canonical
  local attrs the apply step writes, string-keyed — so each section reads its
  title fields from both.
  """
  def remote_entry_summary(section, data) when is_map(data) do
    join_present(remote_title_parts(section, data))
  end

  def remote_entry_summary(_section, _data), do: ""

  defp section_of(schema) do
    Enum.find_value(sections_map(), fn {section, {s, _from_entry}} ->
      if s == schema, do: section
    end)
  end

  defp remote_title_parts("work_experiences", d), do: [d["title"], d["organization"]]
  defp remote_title_parts("educations", d), do: [d["degree"], d["school"]]
  defp remote_title_parts("qualifications", d), do: [d["name"], d["issuer"]]

  defp remote_title_parts("languages", d),
    do: [d["custom_name"], d["language_code"] || d["code"]]

  defp remote_title_parts("publications", d), do: [d["title"], d["publisher"]]
  defp remote_title_parts("links", d), do: [d["description"], d["value"] || d["url"]]

  defp remote_title_parts("social_media_accounts", d),
    do: [d["provider"], d["value"] || d["handle"]]

  defp remote_title_parts("messengers", d), do: [d["provider"], d["value"] || d["contact"]]

  defp remote_title_parts("addresses", d), do: [d["line_1"], d["city"], d["country"]]
  defp remote_title_parts("phone_numbers", d), do: [d["value"]]
  defp remote_title_parts("custom_sections", d), do: [d["title"]]
  defp remote_title_parts(_section, _data), do: []

  defp year_range(nil, _), do: nil
  defp year_range(start, nil), do: "#{start} – "
  defp year_range(start, end_), do: "#{start} – #{end_}"

  defp cooldown?(config) do
    case config.last_synced_at do
      nil ->
        false

      at ->
        DateTime.diff(DateTime.utc_now(), at, :millisecond) < @cooldown_ms
    end
  end

  defp decrypt_token(%Config{token_encrypted: nil}), do: {:error, :missing_token}

  defp decrypt_token(%Config{token_encrypted: encrypted}) do
    case Mirror.Crypto.decrypt(encrypted) do
      {:ok, token} -> {:ok, token}
      {:error, _} -> {:error, :missing_token}
    end
  end

  defp api_base(config) do
    case config.remote_host do
      host when is_binary(host) and host != "" -> {:ok, "https://" <> host}
      _ -> {:error, :https_only}
    end
  end

  defp fetch_profile(base, slug, token) do
    case Http.get("#{base}/api/2.0/users/#{slug}", token) do
      {:ok, %{status: status}} when status in [401, 403] -> {:error, :unauthorized}
      {:ok, %{status: status}} when status in [404, 410] -> {:error, :gone}
      {:ok, %{status: 200, body: body}} -> Http.decode_json(body)
      {:ok, %{status: status}} -> {:error, {:http, status}}
      {:error, reason} -> {:error, reason}
    end
  end

  # The headline is the one identity field the API doc and the local user
  # changeset agree on. A remote headline that is blank clears nothing (the
  # member may prefer their local one); a present one is written.
  defp sync_identity(config, profile) do
    case profile do
      %{"headline_markdown" => headline} when is_binary(headline) and headline != "" ->
        user = Repo.get!(User, config.user_id)

        case User.changeset(user, %{headline: headline}) |> Repo.update() do
          {:ok, _} -> {:ok, %{headline: true}}
          {:error, _} -> {:ok, %{headline: false}}
        end

      _ ->
        {:ok, %{headline: false}}
    end
  end

  defp sync_sections(config, base, token, profile) do
    wanted = wanted_sections(config)

    results =
      Enum.map(wanted, fn section ->
        case fetch_section(base, config.remote_slug, section, token, profile) do
          {:ok, entries} -> {section, apply_section(config, section, entries)}
          # `inspect/1` so a sync summary is always Jason-encodable (an error
          # reason can be a tuple like `{:http, 404}`).
          {:error, reason} -> {section, %{error: inspect(reason)}}
        end
      end)

    {:ok, Map.new(results)}
  end

  # Upstream vutuv.de has no `/users/:slug/educations` route, but its profile
  # document carries the full `educations` list inline with ids and fields.
  defp profile_section_key("educations"), do: "educations"
  defp profile_section_key(_section), do: nil

  defp fetch_section(base, slug, section, token, profile) do
    case inline_section_entries(profile, section) do
      {:ok, entries} -> {:ok, entries}
      {:error, reason} -> {:error, reason}
      :fetch -> fetch_section_route(base, slug, section, token)
    end
  end

  defp inline_section_entries(profile, section) do
    case profile_section_key(section) do
      nil ->
        :fetch

      key ->
        case profile do
          %{^key => entries} when is_list(entries) -> {:ok, entries}
          _ -> {:error, :bad_json}
        end
    end
  end

  defp fetch_section_route(base, slug, section, token) do
    case Http.get("#{base}/api/2.0/users/#{slug}/#{section}", token) do
      {:ok, %{status: 200, body: body}} ->
        with {:ok, doc} <- Http.decode_json(body),
             entries when is_list(entries) <- doc["entries"] do
          {:ok, entries}
        else
          _ -> {:error, :bad_json}
        end

      {:ok, %{status: status}} when status in [401, 403] ->
        {:error, :unauthorized}

      {:ok, %{status: status}} ->
        {:error, {:http, status}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # One section's upsert pass: create what is new, apply what is synced and
  # unchanged, diverge/skip the rest, drop what the remote no longer lists.
  defp apply_section(config, section, entries) do
    {schema, from_entry} = Map.fetch!(sections_map(), section)
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    {created, updated, skipped, remote_ids} =
      Enum.reduce(entries, {0, 0, 0, MapSet.new()}, fn entry, {c, u, s, ids} ->
        {dc, du, ds, ids} =
          apply_remote_entry(config, section, schema, from_entry, entry, ids, now)

        {c + dc, u + du, s + ds, ids}
      end)

    removed = drop_missing(config, section, schema, remote_ids, now)

    %{
      created: created,
      updated: updated,
      skipped: skipped,
      removed: removed
    }
  end

  # The bulk engine's per-entry tally, extracted so the reduce above stays
  # flat (the nesting budget). An entry without an id counts as skipped.
  defp apply_remote_entry(config, section, schema, from_entry, entry, ids, now) do
    case entry["id"] do
      remote_id when is_binary(remote_id) ->
        ids = MapSet.put(ids, remote_id)

        case upsert(config, section, schema, from_entry, entry, now) do
          :created -> {1, 0, 0, ids}
          :updated -> {0, 1, 0, ids}
          :skipped -> {0, 0, 1, ids}
        end

      _ ->
        {0, 0, 1, ids}
    end
  end

  defp upsert(config, section, schema, from_entry, entry, now) do
    attrs = from_entry.(entry)
    remote_id = entry["id"]

    case Repo.one(
           from(r in Record,
             where:
               r.mirror_config_id == ^config.id and r.subject_kind == ^section and
                 r.remote_id == ^remote_id
           )
         ) do
      nil ->
        create_record(config, section, schema, attrs, entry, now)

      record ->
        apply_existing(record, schema, attrs, entry, now)
    end
  end

  defp create_record(config, section, schema, attrs, entry, now) do
    struct = build_struct(schema, config.user_id)

    case struct |> schema.changeset(attrs) |> Repo.insert() do
      {:ok, record} ->
        # user_id / mirror_config_id are server-set, so they ride on the struct
        # (the changeset deliberately does not cast them from user input).
        %Record{user_id: config.user_id, mirror_config_id: config.id}
        |> Record.changeset(%{
          subject_kind: section,
          subject_id: record.id,
          remote_id: entry["id"],
          state: "synced",
          fingerprint: fingerprint(attrs),
          remote_data: entry,
          last_synced_at: now
        })
        |> Repo.insert!()

        :created

      {:error, _} ->
        :skipped
    end
  end

  defp apply_existing(record, schema, attrs, entry, now) do
    subject = fetch_subject(schema, record.subject_id)

    cond do
      is_nil(subject) ->
        set_state(record, "local")
        :skipped

      record.state in ["diverged", "local"] ->
        :skipped

      fingerprint(current_attrs(schema, subject)) != record.fingerprint ->
        set_state(record, "diverged")
        :skipped

      true ->
        case subject |> schema.changeset(attrs) |> Repo.update() do
          {:ok, _} ->
            record
            |> Record.changeset(%{
              state: "synced",
              fingerprint: fingerprint(attrs),
              remote_data: entry,
              last_synced_at: now
            })
            |> Repo.update!()

            :updated

          {:error, _} ->
            :skipped
        end
    end
  end

  # Drop local entries the remote no longer lists — but only for records still
  # `"synced"`; a diverged/local record is the member's to keep or resolve.
  defp drop_missing(config, section, schema, remote_ids, _now) do
    records =
      Repo.all(
        from(r in Record,
          where:
            r.mirror_config_id == ^config.id and r.subject_kind == ^section and
              r.state == "synced"
        )
      )

    Enum.count(records, fn record ->
      not MapSet.member?(remote_ids, record.remote_id) and
        case fetch_subject(schema, record.subject_id) do
          nil ->
            false

          subject ->
            Repo.delete!(subject)
            Repo.delete!(record)
            true
        end
    end)
  end

  defp set_state(record, state) do
    record |> Record.changeset(%{state: state}) |> Repo.update!()
  end

  defp build_struct(WorkExperience, user_id),
    do: %WorkExperience{user_id: user_id}

  defp build_struct(Education, user_id), do: %Education{user_id: user_id}

  defp build_struct(Qualification, user_id),
    do: %Qualification{user_id: user_id}

  defp build_struct(Language, user_id), do: %Language{user_id: user_id}

  defp build_struct(Publication, user_id), do: %Publication{user_id: user_id}
  defp build_struct(Url, user_id), do: %Url{user_id: user_id}

  defp build_struct(SocialMediaAccount, user_id),
    do: %SocialMediaAccount{user_id: user_id}

  defp build_struct(Messenger, user_id), do: %Messenger{user_id: user_id}
  defp build_struct(Address, user_id), do: %Address{user_id: user_id}
  defp build_struct(PhoneNumber, user_id), do: %PhoneNumber{user_id: user_id}
  defp build_struct(CustomSection, user_id), do: %CustomSection{user_id: user_id}

  @doc false
  def fetch_subject(schema, id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> Repo.get(schema, uuid)
      :error -> nil
    end
  end

  @doc false
  def remote_attrs_public(kind, entry) when is_map(entry) do
    case Map.fetch(sections_map(), kind) do
      {:ok, {_schema, from_entry}} -> from_entry.(entry)
      :error -> %{}
    end
  end

  # The canonical local attrs of a stored record, for the fingerprint compare.
  defp current_attrs(WorkExperience, w),
    do: Map.take(w, work_fields())

  defp current_attrs(Education, e), do: Map.take(e, education_fields())
  defp current_attrs(Qualification, q), do: Map.take(q, qualification_fields())
  defp current_attrs(Language, l), do: Map.take(l, language_fields())
  defp current_attrs(Publication, p), do: Map.take(p, publication_fields())
  defp current_attrs(Url, u), do: Map.take(u, link_fields())
  defp current_attrs(SocialMediaAccount, s), do: Map.take(s, social_fields())
  defp current_attrs(Messenger, m), do: Map.take(m, messenger_fields())
  defp current_attrs(Address, a), do: Map.take(a, address_fields())
  defp current_attrs(PhoneNumber, p), do: Map.take(p, phone_fields())
  defp current_attrs(CustomSection, c), do: Map.take(c, custom_section_fields())

  defp fingerprint(attrs) do
    attrs
    |> Jason.encode!()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  # ── Per-section field lists and remote-entry mappers ──────────────────────

  defp work_fields,
    do: [
      :title,
      :organization,
      :description,
      :kind,
      :start_year,
      :start_month,
      :end_year,
      :end_month
    ]

  defp work_attrs(entry) do
    Map.merge(
      %{
        title: entry["title"],
        organization: entry["organization"],
        description: entry["description"],
        kind: entry["kind"] || "employment"
      },
      date_fields(:start, entry["start"]) |> Map.merge(date_fields(:end, entry["end"]))
    )
  end

  defp education_fields,
    do: [
      :school,
      :degree,
      :faculty,
      :field_of_study,
      :description,
      :kind,
      :start_year,
      :start_month,
      :end_year,
      :end_month
    ]

  defp education_attrs(entry) do
    Map.merge(
      %{
        school: entry["school"],
        degree: entry["degree"],
        faculty: entry["faculty"],
        field_of_study: entry["field_of_study"],
        description: entry["description"],
        kind: entry["kind"] || "university"
      },
      date_fields(:start, entry["start"]) |> Map.merge(date_fields(:end, entry["end"]))
    )
  end

  defp qualification_fields,
    do: [
      :name,
      :kind,
      :issuer,
      :credential_id,
      :url,
      :awarded_year,
      :awarded_month,
      :expires_year,
      :expires_month
    ]

  defp qualification_attrs(entry) do
    Map.merge(
      %{
        name: entry["name"],
        kind: entry["kind"] || "certification",
        issuer: entry["issuer"],
        credential_id: entry["credential_id"],
        url: entry["url"]
      },
      date_fields(:awarded, entry["awarded"])
      |> Map.merge(date_fields(:expires, entry["expires"]))
    )
  end

  defp language_fields, do: [:language_code, :custom_name, :proficiency]

  defp language_attrs(entry) do
    %{
      language_code: entry["code"],
      custom_name: entry["custom_name"],
      proficiency: entry["proficiency"]
    }
  end

  defp publication_fields,
    do: [:title, :authors, :publisher, :published_year, :published_month, :url, :description]

  defp publication_attrs(entry) do
    Map.merge(
      %{
        title: entry["title"],
        authors: entry["authors"],
        publisher: entry["publisher"],
        url: entry["url"],
        description: entry["description"]
      },
      date_fields(:published, entry["published"])
    )
  end

  defp link_fields, do: [:value, :description]
  defp link_attrs(entry), do: %{value: entry["url"], description: entry["description"]}

  defp social_fields, do: [:provider, :value, :label]

  defp social_attrs(entry) do
    %{provider: entry["provider"], value: entry["handle"], label: entry["label"]}
  end

  defp messenger_fields, do: [:provider, :value]
  defp messenger_attrs(entry), do: %{provider: entry["provider"], value: entry["contact"]}

  defp address_fields,
    do: [:description, :line_1, :line_2, :line_3, :line_4, :zip_code, :city, :state, :country]

  defp address_attrs(entry) do
    %{
      description: entry["description"],
      line_1: entry["line_1"],
      line_2: entry["line_2"],
      line_3: entry["line_3"],
      line_4: entry["line_4"],
      zip_code: entry["zip_code"],
      city: entry["city"],
      state: entry["state"],
      country: entry["country"]
    }
  end

  defp phone_fields, do: [:value, :number_type]
  defp phone_attrs(entry), do: %{value: entry["value"], number_type: entry["type"]}

  defp custom_section_fields, do: [:title]
  defp custom_section_attrs(entry), do: %{title: entry["title"]}

  # "2020" → {year: 2020, month: nil}; "2020-03" → {year: 2020, month: 3};
  # anything else → both nil. Keys are `<prefix>_year` / `<prefix>_month`.
  defp date_fields(prefix, value) when is_binary(value) do
    case Regex.run(~r/^(\d{4})(?:-(\d{2}))?$/, value) do
      [_, year] ->
        %{:"#{prefix}_year" => String.to_integer(year), :"#{prefix}_month" => nil}

      [_, year, month] ->
        %{
          :"#{prefix}_year" => String.to_integer(year),
          :"#{prefix}_month" => String.to_integer(month)
        }

      _ ->
        %{:"#{prefix}_year" => nil, :"#{prefix}_month" => nil}
    end
  end

  defp date_fields(prefix, _value),
    do: %{:"#{prefix}_year" => nil, :"#{prefix}_month" => nil}
end
