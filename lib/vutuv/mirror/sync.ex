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
         {:ok, section_summary} <- sync_sections(config, base, token) do
      summary = Map.merge(identity, section_summary)
      Mirror.mark_synced(config, summary)
      {:ok, summary}
    end
  end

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

  defp sync_sections(config, base, token) do
    wanted =
      case config.sync_sections do
        [] -> sections()
        list -> Enum.filter(list, &Map.has_key?(sections_map(), &1))
      end

    results =
      Enum.map(wanted, fn section ->
        case fetch_section(base, config.remote_slug, section, token) do
          {:ok, entries} -> {section, apply_section(config, section, entries)}
          # `inspect/1` so a sync summary is always Jason-encodable (an error
          # reason can be a tuple like `{:http, 404}`).
          {:error, reason} -> {section, %{error: inspect(reason)}}
        end
      end)

    {:ok, Map.new(results)}
  end

  defp fetch_section(base, slug, section, token) do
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
        remote_id = entry["id"]

        if is_binary(remote_id) do
          ids = MapSet.put(ids, remote_id)

          case upsert(config, section, schema, from_entry, entry, now) do
            :created -> {c + 1, u, s, ids}
            :updated -> {c, u + 1, s, ids}
            :skipped -> {c, u, s + 1, ids}
          end
        else
          {c, u, s + 1, ids}
        end
      end)

    removed = drop_missing(config, section, schema, remote_ids, now)

    %{
      created: created,
      updated: updated,
      skipped: skipped,
      removed: removed
    }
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
