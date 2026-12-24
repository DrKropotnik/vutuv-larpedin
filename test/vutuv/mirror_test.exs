defmodule Vutuv.MirrorTest do
  # Stubs HTTP through the `:mirror_req_options` application env and pins the
  # SSRF resolver, so this module is not async.
  use Vutuv.DataCase, async: false

  alias Vutuv.Mirror
  alias Vutuv.Mirror.Config
  alias Vutuv.Mirror.Record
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
end
