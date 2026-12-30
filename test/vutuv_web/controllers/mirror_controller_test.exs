defmodule VutuvWeb.MirrorControllerTest do
  use VutuvWeb.ConnCase, async: true

  alias Vutuv.Mirror.Config
  alias Vutuv.Mirror.Record

  test "the mirror page requires a login", %{conn: conn} do
    conn = get(conn, ~p"/settings/mirrors")
    # RequireLogin sends an anonymous visitor to the installation root.
    assert redirected_to(conn) == ~p"/"
  end

  test "the mirror page renders for a member", %{conn: conn} do
    {conn, _user} = create_and_login_user(conn)

    html = conn |> get(~p"/settings/mirrors") |> html_response(200)

    assert html =~ "Mirrors"
    assert html =~ "Track as mirror"
    assert html =~ "mirror[profile_url]"
  end

  test "tracking a non-https URL flashes an error and stays on the page", %{conn: conn} do
    {conn, _user} = create_and_login_user(conn)

    # http:// fails the scheme check before any probe, so this never touches
    # the network.
    conn =
      conn
      |> post(~p"/settings/mirrors", %{mirror: %{profile_url: "http://example.com/ada"}})

    assert redirected_to(conn) == ~p"/settings/mirrors"

    conn = get(recycle(conn), ~p"/settings/mirrors")
    assert html_response(conn, 200) =~ "must be an https"
  end

  test "the preview route requires a login", %{conn: conn} do
    conn = post(conn, ~p"/settings/mirrors/00000000-0000-0000-0000-000000000000/preview")
    assert redirected_to(conn) == ~p"/"
  end

  test "the page offers Check for changes, not a silent Sync now", %{conn: conn} do
    {conn, _user} = create_and_login_user(conn)

    html = conn |> get(~p"/settings/mirrors") |> html_response(200)

    assert html =~ "Check for changes"
    refute html =~ "Sync now"
  end

  # ── The update row's radios: `update_action[id]` ──
  #
  # One "Apply selected" submit carries the ticks and the radios together;
  # the controller parses `update_action` and hands the diverged ids to
  # `Sync.apply/4`.

  defp mirror_config!(user) do
    Repo.insert!(%Config{
      user_id: user.id,
      remote_actor_url: "https://remote.example/ada/actor"
    })
  end

  defp tracked_work(user, title) do
    insert(:work_experience,
      user: user,
      title: title,
      organization: "Acme Corp",
      kind: "employment"
    )
  end

  defp tracked_record!(config, work, state, remote_data, remote_id \\ "w1") do
    Repo.insert!(%Record{
      user_id: config.user_id,
      mirror_config_id: config.id,
      subject_kind: "work_experiences",
      subject_id: work.id,
      remote_id: remote_id,
      state: state,
      remote_data: remote_data
    })
  end

  defp update_payload(work, record) do
    %{
      "id" => "mirror:update:work_experiences:w1",
      "type" => "update",
      "section" => "work_experiences",
      "remote_id" => "w1",
      "subject_id" => work.id,
      "record_id" => record.id,
      "attrs" => %{
        "title" => "Senior Engineer",
        "organization" => "Acme Corp",
        "kind" => "employment",
        "start_year" => 2020,
        "start_month" => 1,
        "end_year" => nil,
        "end_month" => nil,
        "description" => nil
      }
    }
  end

  test "apply with the keep-local radio marks the record diverged and keeps the row", %{
    conn: conn
  } do
    {conn, user} = create_and_login_user(conn)
    config = mirror_config!(user)
    work = tracked_work(user, "Engineer")

    record =
      tracked_record!(config, work, "synced", %{
        "title" => "Senior Engineer",
        "organization" => "Acme Corp"
      })

    conn =
      post(conn, ~p"/settings/mirrors/#{config.id}/apply", %{
        "payload" => Jason.encode!([update_payload(work, record)]),
        "selected" => ["mirror:update:work_experiences:w1"],
        "update_action" => %{"mirror:update:work_experiences:w1" => "diverged"}
      })

    assert redirected_to(conn) == ~p"/settings/mirrors"

    html = conn |> recycle() |> get(~p"/settings/mirrors") |> html_response(200)
    assert html =~ "1 kept local / marked diverged"

    assert Repo.reload(record).state == "diverged"
    assert Repo.reload(work).title == "Engineer"
  end

  test "apply with the apply radio writes the remote change", %{conn: conn} do
    {conn, user} = create_and_login_user(conn)
    config = mirror_config!(user)
    work = tracked_work(user, "Engineer")

    record =
      tracked_record!(config, work, "synced", %{
        "title" => "Senior Engineer",
        "organization" => "Acme Corp"
      })

    conn =
      post(conn, ~p"/settings/mirrors/#{config.id}/apply", %{
        "payload" => Jason.encode!([update_payload(work, record)]),
        "selected" => ["mirror:update:work_experiences:w1"],
        "update_action" => %{"mirror:update:work_experiences:w1" => "apply"}
      })

    html = conn |> recycle() |> get(~p"/settings/mirrors") |> html_response(200)
    assert html =~ "1 updated"

    assert Repo.reload(work).title == "Senior Engineer"
    assert Repo.reload(record).state == "synced"
  end

  test "the page names tracked records and shows both versions", %{conn: conn} do
    {conn, user} = create_and_login_user(conn)
    config = mirror_config!(user)

    work = tracked_work(user, "Engineer")

    tracked_record!(config, work, "synced", %{
      "title" => "Engineer",
      "organization" => "Acme Corp"
    })

    # A diverged record whose local row is gone.
    gone = tracked_work(user, "Designer")

    tracked_record!(
      config,
      gone,
      "diverged",
      %{"title" => "Senior Designer", "organization" => "Acme Corp"},
      "w2"
    )

    Repo.delete!(gone)

    html = conn |> get(~p"/settings/mirrors") |> html_response(200)

    # Section + entry title, and the two version lines.
    assert html =~ "Work experience"
    assert html =~ "Engineer, Acme Corp"
    assert html =~ "Your version"
    assert html =~ "Remote version"

    # The deleted local row reports itself; the remote summary stands in.
    assert html =~ "deleted locally"
    assert html =~ "Senior Designer"
  end
end

defmodule VutuvWeb.MirrorPreviewTemplateTest do
  # The preview page needs a stubbed remote profile, and the stubs are global
  # application env (`:mirror_req_options`, `:ssrf_resolver`), which the SQL
  # sandbox does not roll back — so this module is not async.
  use VutuvWeb.ConnCase, async: false

  alias Vutuv.Mirror
  alias Vutuv.Mirror.Sync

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

  defp stub_work(entries) do
    stub(%{
      "/.well-known/nodeinfo" =>
        {200,
         ~s({"links":[{"rel":"http://nodeinfo.diaspora.software/ns/schema/2.0","href":"https://remote.example/system/nodeinfo/2.0"}]})},
      "/system/nodeinfo/2.0" => {200, ~s({"software":{"name":"vutuv"}})},
      "/api/2.0/users/ada" => {200, ~s({"headline_markdown":""})},
      "/api/2.0/users/ada/work_experiences" => {200, Jason.encode!(%{"entries" => entries})}
    })
  end

  defp work_entry(id, title) do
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

  test "update rows carry the exclusive radios; the per-row diverge form is gone", %{
    conn: conn
  } do
    {conn, user} = create_and_login_user(conn)

    stub_work([work_entry("w1", "Engineer")])

    {:ok, config} =
      Mirror.track(user, %{profile_url: "https://remote.example/ada", token: "tok"})

    # Link the identical local row so a record exists, then let the remote
    # change the entry: the next preview shows an update candidate.
    insert(
      :work_experience,
      user: user,
      title: "Engineer",
      organization: "Acme",
      kind: "employment",
      description: nil,
      start_month: nil,
      start_year: 2015,
      end_month: nil,
      end_year: nil
    )

    {:ok, plan} = Sync.preview(config)
    {:ok, _} = Sync.apply(config, Sync.payload_map(plan), link_ids(plan))

    stub_work([work_entry("w1", "Senior Engineer")])

    conn = post(conn, ~p"/settings/mirrors/#{config.id}/preview")
    html = html_response(conn, 200)

    # The exclusive radio pair — apply ticked by default...
    assert html =~ ~s(name="update_action[mirror:update:work_experiences:w1]")
    assert html =~ "Apply remote change"
    assert html =~ "Keep local / mark diverged"
    assert radio_checked?(html, "update_action[mirror:update:work_experiences:w1]", "apply")

    # ...and the tick rides along as a hidden selected[] input, so the one
    # "Apply selected" submit carries both.
    assert html =~ "selected[]"
    assert html =~ "mirror:update:work_experiences:w1"

    # The separate per-row mark-diverged forms are gone from the preview.
    refute html =~ "mark_diverged"
  end

  defp link_ids(plan) do
    {_, candidates} = Enum.find(plan.sections, fn {s, _} -> s == "work_experiences" end)

    for %{type: :link, id: id} <- candidates, do: id
  end

  # True when the radio `name=name value=value` is rendered checked, regardless
  # of attribute order (the `checkbox_checked?/2` shape for radios).
  defp radio_checked?(html, name, value) do
    regex =
      ~r/<input(?=[^>]*\btype="radio")(?=[^>]*\bname="#{Regex.escape(name)}")(?=[^>]*\bvalue="#{Regex.escape(value)}")[^>]*>/

    case Regex.run(regex, html) do
      [tag] -> tag =~ "checked"
      _ -> false
    end
  end
end
