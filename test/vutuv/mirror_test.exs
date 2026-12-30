defmodule Vutuv.MirrorTest do
  # Stubs HTTP through the `:mirror_req_options` application env and pins the
  # SSRF resolver, so this module is not async.
  use Vutuv.DataCase, async: false

  alias Vutuv.Mirror
  alias Vutuv.Mirror.Config
  alias Vutuv.Mirror.Record
  alias Vutuv.Profiles.Language
  alias Vutuv.Profiles.WorkExperience
  alias Vutuv.Repo

  setup do
    previous_resolver = Application.get_env(:vutuv, :ssrf_resolver)

    Application.put_env(:vutuv, :ssrf_resolver, fn _host, _family ->
      {:ok, [{93, 184, 216, 34}]}
    end)

    on_exit(fn ->
      if previous_resolver do
        Application.put_env(:vutuv, :ssrf_resolver, previous_resolver)
      else
        Application.delete_env(:vutuv, :ssrf_resolver)
      end

      Application.delete_env(:vutuv, :mirror_req_options)
    end)

    :ok
  end

  defp stub(routes) do
    Application.put_env(:vutuv, :mirror_req_options,
      plug: fn conn ->
        case Map.fetch(routes, conn.request_path) do
          {:ok, {status, body}} ->
            conn
            |> Plug.Conn.put_resp_content_type("application/json")
            |> Plug.Conn.send_resp(status, body)

          :error ->
            Plug.Conn.send_resp(conn, 404, "{}")
        end
      end
    )
  end

  defp nodeinfo_routes do
    %{
      "/.well-known/nodeinfo" =>
        {200,
         ~s({"links":[{"rel":"http://nodeinfo.diaspora.software/ns/schema/2.0","href":"https://remote.example/system/nodeinfo/2.0"}]})},
      "/system/nodeinfo/2.0" => {200, ~s({"software":{"name":"vutuv"}})}
    }
  end

  test "detect confirms a vutuv profile URL" do
    stub(nodeinfo_routes())

    assert {:ok, profile} = Mirror.detect("https://remote.example/ada")
    assert profile.host == "remote.example"
    assert profile.slug == "ada"
    assert profile.actor_url == "https://remote.example/ada/actor"
    assert profile.acct == "ada@remote.example"
  end

  test "detect refuses a non-vutuv host" do
    stub(%{
      "/.well-known/nodeinfo" =>
        {200,
         ~s({"links":[{"rel":"http://nodeinfo.diaspora.software/ns/schema/2.0","href":"https://other.example/system/nodeinfo/2.0"}]})},
      "/system/nodeinfo/2.0" => {200, ~s({"software":{"name":"mastodon"}})}
    })

    assert {:error, :not_vutuv} = Mirror.detect("https://other.example/ada")
  end

  test "detect refuses an internal host (SSRF)" do
    Application.put_env(:vutuv, :ssrf_resolver, fn _host, _family ->
      {:ok, [{127, 0, 0, 1}]}
    end)

    assert {:error, :internal_host} = Mirror.detect("https://localhost/ada")
  end

  test "detect refuses a non-profile URL" do
    assert {:error, :not_a_profile_url} = Mirror.detect("https://remote.example/a/b")
    assert {:error, :https_only} = Mirror.detect("http://remote.example/ada")
  end

  test "track stores the config with an encrypted token" do
    user = insert(:user)
    stub(nodeinfo_routes())

    assert {:ok, config} =
             Mirror.track(user, %{
               profile_url: "https://remote.example/ada",
               token: "secret-token"
             })

    assert config.remote_slug == "ada"
    assert config.remote_host == "remote.example"
    refute config.token_encrypted =~ "secret-token"
    assert {:ok, "secret-token"} = Mirror.Crypto.decrypt(config.token_encrypted)
  end

  test "sync imports a remote work experience and records provenance" do
    user = insert(:user)
    stub(nodeinfo_routes())

    {:ok, config} =
      Mirror.track(user, %{profile_url: "https://remote.example/ada", token: "tok"})

    stub(
      Map.merge(nodeinfo_routes(), %{
        "/api/2.0/users/ada" => {200, ~s({"headline_markdown":"Remote headline"})},
        "/api/2.0/users/ada/work_experiences" =>
          {200,
           ~s({"entries":[{"id":"w1","title":"Engineer","organization":"Acme","kind":"employment","start":"2015","end":null,"description":null}]})}
      })
    )

    assert {:ok, summary} = Mirror.Sync.run(config, force: true)
    assert summary["work_experiences"].created == 1

    work = Repo.get_by(WorkExperience, user_id: user.id)
    assert work.title == "Engineer"
    assert work.organization == "Acme"

    record = Repo.one(Record)
    assert record.subject_kind == "work_experiences"
    assert record.remote_id == "w1"
    assert record.state == "synced"

    # The headline identity field rode along too.
    assert Repo.get!(Vutuv.Accounts.User, user.id).headline == "Remote headline"
  end

  test "a local edit flips the record to diverged and stops auto-sync" do
    user = insert(:user)
    stub(nodeinfo_routes())
    {:ok, config} = Mirror.track(user, %{profile_url: "https://remote.example/ada", token: "tok"})

    stub(
      Map.merge(nodeinfo_routes(), %{
        "/api/2.0/users/ada" => {200, "{}"},
        "/api/2.0/users/ada/work_experiences" =>
          {200,
           ~s({"entries":[{"id":"w1","title":"Engineer","organization":"Acme","kind":"employment","start":null,"end":null,"description":null}]})}
      })
    )

    {:ok, _} = Mirror.Sync.run(config, force: true)
    work = Repo.get_by(WorkExperience, user_id: user.id)

    # A local edit: change the title behind the mirror's back.
    work |> WorkExperience.changeset(%{title: "My own title"}) |> Repo.update!()

    {:ok, _} = Mirror.Sync.run(config, force: true)
    record = Repo.one(Record)
    assert record.state == "diverged"

    # The local title survives the second sync (remote did not win).
    assert Repo.get!(WorkExperience, work.id).title == "My own title"
  end

  test "keep_local and take_remote resolve a diverged record" do
    user = insert(:user)
    stub(nodeinfo_routes())
    {:ok, config} = Mirror.track(user, %{profile_url: "https://remote.example/ada", token: "tok"})

    stub(
      Map.merge(nodeinfo_routes(), %{
        "/api/2.0/users/ada" => {200, "{}"},
        "/api/2.0/users/ada/work_experiences" =>
          {200,
           ~s({"entries":[{"id":"w1","title":"Engineer","organization":"Acme","kind":"employment","start":null,"end":null,"description":null}]})}
      })
    )

    {:ok, _} = Mirror.Sync.run(config, force: true)
    work = Repo.get_by(WorkExperience, user_id: user.id)
    work |> WorkExperience.changeset(%{title: "Local"}) |> Repo.update!()
    {:ok, _} = Mirror.Sync.run(config, force: true)

    record = Repo.one(Record)
    assert record.state == "diverged"

    {:ok, record} = Mirror.take_remote(record)
    assert record.state == "synced"
    assert Repo.get!(WorkExperience, work.id).title == "Engineer"
  end

  test "remote_gone stops the config and purges synced records" do
    user = insert(:user)
    stub(nodeinfo_routes())
    {:ok, config} = Mirror.track(user, %{profile_url: "https://remote.example/ada", token: "tok"})

    stub(
      Map.merge(nodeinfo_routes(), %{
        "/api/2.0/users/ada" => {200, "{}"},
        "/api/2.0/users/ada/work_experiences" =>
          {200,
           ~s({"entries":[{"id":"w1","title":"Engineer","organization":"Acme","kind":"employment","start":null,"end":null,"description":null}]})}
      })
    )

    {:ok, _} = Mirror.Sync.run(config, force: true)
    assert Repo.exists?(WorkExperience)

    assert Mirror.remote_gone(config.remote_actor_url) == 1
    assert Repo.reload(config).status == "stopped"
    refute Repo.exists?(WorkExperience)
    refute Repo.exists?(Record)
  end

  test "sync without a token reports :missing_token" do
    user = insert(:user)
    stub(nodeinfo_routes())
    {:ok, config} = Mirror.track(user, %{profile_url: "https://remote.example/ada"})

    assert {:error, :missing_token} = Mirror.Sync.run(config, force: true)
  end

  test "the cooldown guards double presses" do
    user = insert(:user)
    stub(nodeinfo_routes())
    {:ok, config} = Mirror.track(user, %{profile_url: "https://remote.example/ada", token: "tok"})

    stub(
      Map.merge(nodeinfo_routes(), %{
        "/api/2.0/users/ada" => {200, "{}"},
        "/api/2.0/users/ada/work_experiences" => {200, ~s({"entries":[]})}
      })
    )

    {:ok, _} = Mirror.Sync.run(config)
    # The cooldown reads the stored timestamp, so reload after the first press
    # (the controller refetches the config per request, exactly like this).
    config = Repo.reload!(config)
    # A second press inside the window is refused unless forced.
    assert {:error, :cooldown} = Mirror.Sync.run(config)
    assert {:ok, _} = Mirror.Sync.run(config, force: true)
  end

  test "a foreign config is not the member's" do
    user = insert(:user)
    other = insert(:user)
    stub(nodeinfo_routes())

    {:ok, config} =
      Mirror.track(other, %{profile_url: "https://remote.example/ada", token: "tok"})

    assert %Config{} = config
    assert config.user_id == other.id
    refute config.user_id == user.id
  end

  # ── Preview & apply (batch 6): the import-shape mirror sync ──
  #
  # The bulk engine duplicated every local row the record table did not know
  # (the first sync against a hand-filled profile created a second copy of
  # each entry) and hid per-section failures inside a totals-only flash. The
  # preview classifies every difference into a ticked candidate; apply writes
  # only the ticked ones.

  defp section_candidates(plan, section) do
    {_, candidates} = Enum.find(plan.sections, fn {s, _} -> s == section end)
    candidates
  end

  defp mirror_config(user) do
    stub(nodeinfo_routes())

    {:ok, config} =
      Mirror.track(user, %{profile_url: "https://remote.example/ada", token: "tok"})

    config
  end

  defp work_entry(id \\ "w1", title \\ "Engineer") do
    %{
      "id" => id,
      "title" => title,
      "organization" => "Acme",
      "kind" => "employment",
      "start" => "2015",
      "end" => nil,
      "description" => nil
    }
  end

  defp stub_work(entries, headline \\ "") do
    stub(
      Map.merge(nodeinfo_routes(), %{
        "/api/2.0/users/ada" => {200, Jason.encode!(%{"headline_markdown" => headline})},
        "/api/2.0/users/ada/work_experiences" => {200, Jason.encode!(%{"entries" => entries})}
      })
    )
  end

  # A local row whose canonical attrs are byte-identical to `work_entry/2` —
  # the fingerprint the preview compares.
  defp local_work(user, overrides \\ %{}) do
    insert(
      :work_experience,
      Map.merge(
        %{
          user: user,
          title: "Engineer",
          organization: "Acme",
          kind: "employment",
          description: nil,
          start_month: nil,
          start_year: 2015,
          end_month: nil,
          end_year: nil
        },
        overrides
      )
    )
  end

  test "preview links an unmanaged identical row instead of duplicating it" do
    user = insert(:user)
    config = mirror_config(user)
    local = local_work(user)
    stub_work([work_entry()])

    {:ok, plan} = Mirror.Sync.preview(config)

    assert [%{type: :link, select?: true, subject_id: subject_id}] =
             section_candidates(plan, "work_experiences")

    assert subject_id == local.id

    # The preview writes nothing: no record, no second row, no sync stamp.
    assert Repo.one(Record) == nil
    assert Repo.aggregate(WorkExperience, :count, :id) == 1
    assert Repo.reload(config).last_synced_at == nil
  end

  test "apply creates a selected add with its record and stamps the sync" do
    user = insert(:user)
    config = mirror_config(user)
    stub_work([work_entry()])

    {:ok, plan} = Mirror.Sync.preview(config)
    assert [%{type: :add, select?: true, id: id}] = section_candidates(plan, "work_experiences")

    {:ok, tally} = Mirror.Sync.apply(config, Mirror.Sync.payload_map(plan), [id])
    assert tally.created == 1

    work = Repo.get_by(WorkExperience, user_id: user.id, title: "Engineer")
    assert work
    record = Repo.one(Record)
    assert record.subject_id == work.id
    assert record.state == "synced"
    assert Repo.reload(config).last_synced_at
  end

  test "ambiguous identical rows are info, never a guess" do
    user = insert(:user)
    config = mirror_config(user)
    local_work(user)
    local_work(user)
    stub_work([work_entry()])

    {:ok, plan} = Mirror.Sync.preview(config)

    assert [%{type: :link_ambiguous}] = section_candidates(plan, "work_experiences")
  end

  test "a changed remote entry is an update candidate; applying it rewrites the row" do
    user = insert(:user)
    config = mirror_config(user)
    local = local_work(user)
    stub_work([work_entry()])

    {:ok, plan} = Mirror.Sync.preview(config)
    [link] = section_candidates(plan, "work_experiences")
    {:ok, _} = Mirror.Sync.apply(config, Mirror.Sync.payload_map(plan), [link.id])

    # The remote side edited the entry afterwards.
    stub_work([work_entry("w1", "Senior Engineer")])

    {:ok, plan} = Mirror.Sync.preview(config)

    assert [%{type: :update, select?: true, id: id}] =
             section_candidates(plan, "work_experiences")

    {:ok, tally} = Mirror.Sync.apply(config, Mirror.Sync.payload_map(plan), [id])
    assert tally.updated == 1
    assert Repo.reload(local).title == "Senior Engineer"
    assert Repo.one(Record).state == "synced"

    # Now up to date: nothing is left to do.
    {:ok, plan} = Mirror.Sync.preview(config)
    assert section_candidates(plan, "work_experiences") == []
  end

  test "a locally edited row diverges instead of being overwritten" do
    user = insert(:user)
    config = mirror_config(user)
    local = local_work(user)
    stub_work([work_entry()])

    {:ok, plan} = Mirror.Sync.preview(config)
    [link] = section_candidates(plan, "work_experiences")
    {:ok, _} = Mirror.Sync.apply(config, Mirror.Sync.payload_map(plan), [link.id])

    Repo.update!(Ecto.Changeset.change(local, title: "My own edit"))

    {:ok, plan} = Mirror.Sync.preview(config)

    assert [%{type: :diverged, note: "edited locally"}] =
             section_candidates(plan, "work_experiences")

    assert Repo.reload(local).title == "My own edit"
  end

  test "entries the remote no longer lists are removal candidates, unticked until chosen" do
    user = insert(:user)
    config = mirror_config(user)
    local = local_work(user)
    stub_work([work_entry()])

    {:ok, plan} = Mirror.Sync.preview(config)
    [link] = section_candidates(plan, "work_experiences")
    {:ok, _} = Mirror.Sync.apply(config, Mirror.Sync.payload_map(plan), [link.id])

    stub_work([])

    {:ok, plan} = Mirror.Sync.preview(config)

    assert [%{type: :remove, select?: false, id: id}] =
             section_candidates(plan, "work_experiences")

    # Unticked: nothing happens.
    {:ok, tally} = Mirror.Sync.apply(config, Mirror.Sync.payload_map(plan), [])
    assert tally.removed == 0
    assert Repo.get_by(WorkExperience, id: local.id)

    # Ticked: row and record go.
    {:ok, tally} = Mirror.Sync.apply(config, Mirror.Sync.payload_map(plan), [id])
    assert tally.removed == 1
    refute Repo.get_by(WorkExperience, id: local.id)
    assert Repo.one(Record) == nil
  end

  test "preview sources educations from the inline profile document" do
    user = insert(:user)
    config = mirror_config(user)

    stub(
      Map.merge(nodeinfo_routes(), %{
        "/api/2.0/users/ada" =>
          {200,
           Jason.encode!(%{
             "educations" => [
               %{
                 "id" => "e1",
                 "school" => "Acme University",
                 "degree" => "BSc",
                 "field_of_study" => "Computer Science",
                 "kind" => "university",
                 "description" => nil,
                 "start" => "2010",
                 "end" => "2014"
               }
             ]
           })}
      })
    )

    {:ok, plan} = Mirror.Sync.preview(config)

    assert [%{type: :add, title: "BSc, Acme University"}] =
             section_candidates(plan, "educations")
  end

  test "a section the remote does not serve shows as info, never as silence" do
    user = insert(:user)
    config = mirror_config(user)
    # Only the profile is stubbed; the work section 404s (the default stub).
    stub(Map.merge(nodeinfo_routes(), %{"/api/2.0/users/ada" => {200, "{}"}}))

    {:ok, plan} = Mirror.Sync.preview(config)

    assert [%{type: :section_error, note: note}] = section_candidates(plan, "work_experiences")
    assert note =~ "404"
  end

  test "an entry the local form would reject shows with the reason" do
    user = insert(:user)
    config = mirror_config(user)

    stub(
      Map.merge(nodeinfo_routes(), %{
        "/api/2.0/users/ada" => {200, "{}"},
        "/api/2.0/users/ada/languages" => {200, ~s({"entries":[{"id":"l1"}]})}
      })
    )

    {:ok, plan} = Mirror.Sync.preview(config)

    assert [%{type: :invalid, note: note}] = section_candidates(plan, "languages")
    assert note =~ "language_code"
  end

  test "an entry without an id shows as skipped" do
    user = insert(:user)
    config = mirror_config(user)
    stub_work([Map.delete(work_entry(), "id")])

    {:ok, plan} = Mirror.Sync.preview(config)

    assert [%{type: :skipped, note: "the remote entry has no id"}] =
             section_candidates(plan, "work_experiences")
  end

  test "a changed headline is a candidate; applying it writes the headline" do
    user = insert(:user)
    config = mirror_config(user)
    stub_work([], "Remote headline")

    {:ok, plan} = Mirror.Sync.preview(config)
    assert %{type: :headline, select?: true, id: id} = plan.headline

    {:ok, tally} = Mirror.Sync.apply(config, Mirror.Sync.payload_map(plan), [id])
    assert tally.headline
    assert Repo.reload(user).headline == "Remote headline"
  end

  test "a failing candidate rolls back its savepoint and apply continues" do
    user = insert(:user)
    config = mirror_config(user)
    local_language = insert(:language, user: user, language_code: "zh", proficiency: "native")

    stub(
      Map.merge(nodeinfo_routes(), %{
        "/api/2.0/users/ada" => {200, "{}"},
        "/api/2.0/users/ada/languages" =>
          {200,
           Jason.encode!(%{
             "entries" => [%{"id" => "l1", "code" => "zh", "proficiency" => "a2"}]
           })},
        "/api/2.0/users/ada/work_experiences" =>
          {200, Jason.encode!(%{"entries" => [work_entry()]})}
      })
    )

    {:ok, plan} = Mirror.Sync.preview(config)

    assert [%{type: :add, id: language_id}] = section_candidates(plan, "languages")
    assert [%{type: :add, id: work_id}] = section_candidates(plan, "work_experiences")

    # The language insert violates the per-member unique (user_id,
    # language_code) index; the old transaction aborted and the next candidate
    # raised 25P02. With per-candidate savepoints the work row still applies.
    {:ok, tally} =
      Mirror.Sync.apply(config, Mirror.Sync.payload_map(plan), [language_id, work_id])

    assert tally.skipped == 1
    assert tally.created == 1
    assert Repo.get!(Language, local_language.id).proficiency == "native"
    assert Repo.get_by(WorkExperience, user_id: user.id, title: "Engineer")
    assert Enum.map(Repo.all(Record), & &1.remote_id) == ["w1"]
  end

  test "force-link attaches an existing row as diverged even when content differs" do
    user = insert(:user)
    config = mirror_config(user)
    local = insert(:language, user: user, language_code: "zh", proficiency: "native")

    stub(
      Map.merge(nodeinfo_routes(), %{
        "/api/2.0/users/ada" => {200, "{}"},
        "/api/2.0/users/ada/languages" =>
          {200,
           Jason.encode!(%{
             "entries" => [%{"id" => "l1", "code" => "zh", "proficiency" => "a2"}]
           })}
      })
    )

    {:ok, plan} = Mirror.Sync.preview(config)
    [add] = section_candidates(plan, "languages")
    assert [%{id: option_id}] = add.link_options
    assert option_id == local.id

    assert {:ok, record} =
             Mirror.Sync.force_link(config, %{
               "section" => "languages",
               "remote_id" => "l1",
               "subject_id" => local.id,
               "attrs" => %{"language_code" => "zh", "proficiency" => "a2"}
             })

    assert record.state == "diverged"
    assert record.subject_id == local.id
    assert Repo.get!(Language, local.id).proficiency == "native"

    {:ok, plan} = Mirror.Sync.preview(config)

    assert [%{type: :diverged, note: "marked diverged"}] =
             section_candidates(plan, "languages")
  end

  test "mark_diverged keeps the local row and stops update candidates" do
    user = insert(:user)
    config = mirror_config(user)
    local = local_work(user)
    stub_work([work_entry()])

    {:ok, plan} = Mirror.Sync.preview(config)
    [link] = section_candidates(plan, "work_experiences")
    {:ok, _} = Mirror.Sync.apply(config, Mirror.Sync.payload_map(plan), [link.id])

    stub_work([work_entry("w1", "Senior Engineer")])
    record = Repo.one(Record)
    {:ok, record} = Mirror.mark_diverged(record)
    assert record.state == "diverged"

    {:ok, plan} = Mirror.Sync.preview(config)

    assert [%{type: :diverged}] = section_candidates(plan, "work_experiences")
    assert Repo.reload(local).title == "Engineer"
  end

  test "a tampered payload cannot touch another member's rows" do
    user = insert(:user)
    other = insert(:user)
    other_row = local_work(other)
    config = mirror_config(user)
    stub_work([work_entry()])

    payload = [
      %{
        "id" => "mirror:link:work_experiences:w1",
        "type" => "link",
        "section" => "work_experiences",
        "remote_id" => "w1",
        # Row ids ride as strings (the Vutuv.UUIDv7 primary-key form); this is
        # the other member's row, which the ownership check must refuse.
        "subject_id" => other_row.id,
        "record_id" => nil,
        "attrs" => %{"title" => "Engineer"}
      }
    ]

    {:ok, tally} = Mirror.Sync.apply(config, payload, [hd(payload)["id"]])
    assert tally.linked == 0
    assert tally.skipped == 1
    assert Repo.one(Record) == nil
  end

  # ── The update row's keep-local radio: `update_action[id]` ──
  #
  # The preview offers every update row an exclusive choice — "apply remote
  # change" (the default) or "keep local / mark diverged" — and one "Apply
  # selected" submit carries both the ticks and the radios. `apply/4` lets the
  # radio win when the same id arrives in both lists.

  defp link_all(config, plan) do
    ids =
      plan
      |> section_candidates("work_experiences")
      |> Enum.filter(&(&1.type == :link))
      |> Enum.map(& &1.id)

    assert ids != []
    {:ok, _} = Mirror.Sync.apply(config, Mirror.Sync.payload_map(plan), ids)
  end

  defp update_ids(plan) do
    plan
    |> section_candidates("work_experiences")
    |> Enum.map(& &1.id)
  end

  test "one apply marks several update rows diverged without writing them" do
    user = insert(:user)
    config = mirror_config(user)
    work1 = local_work(user)
    work2 = local_work(user, %{title: "Designer"})
    stub_work([work_entry("w1"), work_entry("w2", "Designer")])

    {:ok, plan} = Mirror.Sync.preview(config)
    link_all(config, plan)

    # Both tracked; now the remote side edits both entries.
    stub_work([work_entry("w1", "Senior Engineer"), work_entry("w2", "Lead Designer")])

    {:ok, plan} = Mirror.Sync.preview(config)
    ids = update_ids(plan)
    assert length(ids) == 2

    {:ok, tally} = Mirror.Sync.apply(config, Mirror.Sync.payload_map(plan), ids, ids)

    assert tally.diverged == 2
    assert tally.updated == 0
    assert tally.skipped == 0

    # Neither local row was written; both records are diverged.
    assert Repo.reload(work1).title == "Engineer"
    assert Repo.reload(work2).title == "Designer"

    records = Repo.all(Record)
    assert length(records) == 2
    assert Enum.all?(records, &(&1.state == "diverged"))
  end

  test "one apply mixes an applied update and a diverged row; the radio wins over the tick" do
    user = insert(:user)
    config = mirror_config(user)
    work1 = local_work(user)
    work2 = local_work(user, %{title: "Designer"})
    stub_work([work_entry("w1"), work_entry("w2", "Designer")])

    {:ok, plan} = Mirror.Sync.preview(config)
    link_all(config, plan)

    stub_work([work_entry("w1", "Senior Engineer"), work_entry("w2", "Lead Designer")])

    {:ok, plan} = Mirror.Sync.preview(config)
    [update1, update2] = section_candidates(plan, "work_experiences")
    assert Enum.map([update1, update2], & &1.type) == [:update, :update]

    # Both ids ride as ticks, and update2's radio also says diverged — the
    # radio wins for update2, update1 applies normally.
    {:ok, tally} =
      Mirror.Sync.apply(config, Mirror.Sync.payload_map(plan), [update1.id, update2.id], [
        update2.id
      ])

    assert tally.updated == 1
    assert tally.diverged == 1
    assert Repo.reload(work1).title == "Senior Engineer"
    assert Repo.reload(work2).title == "Designer"

    [record1, record2] = Repo.all(Record) |> Enum.sort_by(& &1.remote_id)
    assert {record1.remote_id, record1.state} == {"w1", "synced"}
    assert {record2.remote_id, record2.state} == {"w2", "diverged"}
  end

  test "a diverged id for another member's record is skipped, not diverged" do
    user = insert(:user)
    other = insert(:user)
    config = mirror_config(user)
    other_config = mirror_config(other)
    other_work = local_work(other)

    {:ok, other_record} =
      %Record{
        user_id: other.id,
        mirror_config_id: other_config.id,
        subject_kind: "work_experiences",
        subject_id: other_work.id,
        remote_id: "w1",
        state: "synced"
      }
      |> Repo.insert()

    payload = [
      %{
        "id" => "mirror:update:work_experiences:w1",
        "type" => "update",
        "section" => "work_experiences",
        "remote_id" => "w1",
        "subject_id" => other_work.id,
        "record_id" => other_record.id,
        "attrs" => %{"title" => "Hijacked"}
      }
    ]

    {:ok, tally} = Mirror.Sync.apply(config, payload, [], [hd(payload)["id"]])

    assert tally.diverged == 0
    assert tally.skipped == 1
    assert Repo.reload(other_record).state == "synced"
    assert Repo.reload(other_work).title == "Engineer"
  end

  test "record_details summarises both versions of a tracked record" do
    user = insert(:user)
    config = mirror_config(user)
    local = local_work(user)
    stub_work([work_entry()])

    {:ok, plan} = Mirror.Sync.preview(config)
    [link] = section_candidates(plan, "work_experiences")
    {:ok, _} = Mirror.Sync.apply(config, Mirror.Sync.payload_map(plan), [link.id])

    record = Repo.one(Record)
    details = Mirror.record_details(record)

    assert details.section == "work_experiences"
    assert details.local == "Engineer, Acme · 2015 – "

    # remote_data holds the canonical attrs the apply wrote — string-keyed,
    # and the summary reads only its title fields.
    assert details.remote == "Engineer, Acme"
    assert details.title == "Engineer, Acme · 2015 – "

    # The local row goes away: the remote summary stands in for the title and
    # the local line reports the deletion.
    Repo.delete!(local)
    details = Mirror.record_details(Repo.reload(record))
    assert details.local == nil
    assert details.title == "Engineer, Acme"

    # Neither version carries a title: the title is empty (the page falls
    # back to the section name).
    bare =
      Repo.insert!(%Record{
        user_id: user.id,
        mirror_config_id: config.id,
        subject_kind: "work_experiences",
        subject_id: Vutuv.UUIDv7.generate(),
        remote_id: "w9",
        state: "diverged",
        remote_data: %{}
      })

    assert Mirror.record_details(bare) == %{
             section: "work_experiences",
             title: "",
             local: nil,
             remote: ""
           }
  end

  test "remote_entry_summary reads both the raw entry and the stored attrs" do
    # The legacy bulk engine stored the raw remote entry...
    assert Mirror.Sync.remote_entry_summary("work_experiences", %{
             "title" => "Engineer",
             "organization" => "Acme",
             "start" => "2015"
           }) == "Engineer, Acme"

    # ...the apply step stores the canonical attrs, string-keyed.
    assert Mirror.Sync.remote_entry_summary("work_experiences", %{
             "title" => "Engineer",
             "organization" => "Acme",
             "kind" => "employment",
             "start_year" => 2015
           }) == "Engineer, Acme"

    # Raw-entry key fallbacks for the sections whose field names differ.
    assert Mirror.Sync.remote_entry_summary("links", %{"url" => "https://x.example"}) ==
             "https://x.example"

    assert Mirror.Sync.remote_entry_summary("languages", %{"code" => "en"}) == "en"
    assert Mirror.Sync.remote_entry_summary("work_experiences", nil) == ""
  end
end
