defmodule Vutuv.Outbound.WkdTest do
  @moduledoc """
  The Web Key Directory lookup: the Z-Base-32 hash (the draft's worked
  example), the advanced → direct → public-keyserver chain, the miss
  semantics (404, 401, refusals all read "no key", never an error the
  caller must handle), and the optional cache.

  HTTP is stubbed per call through `req_options`; DNS through the
  `:ssrf_resolver` seam — no test touches the network. Not async: both
  seams are application environment.
  """
  use ExUnit.Case, async: false

  alias Vutuv.Outbound.Wkd
  alias Vutuv.Outbound.Wkd.Cache

  @public_armor Path.expand("../../support/fixtures/wkd/recipient-public.asc", __DIR__)

  setup do
    prev_resolver = Application.get_env(:vutuv, :ssrf_resolver)
    prev_wkd = Application.get_env(:vutuv, Wkd)

    # The lookup vetting resolves every directory host; pin them to a public
    # address so no test depends on real DNS.
    Application.put_env(:vutuv, :ssrf_resolver, fn _host, _family ->
      {:ok, [{93, 184, 216, 34}]}
    end)

    on_exit(fn ->
      if prev_resolver,
        do: Application.put_env(:vutuv, :ssrf_resolver, prev_resolver),
        else: Application.delete_env(:vutuv, :ssrf_resolver)

      if prev_wkd,
        do: Application.put_env(:vutuv, Wkd, prev_wkd),
        else: Application.delete_env(:vutuv, Wkd)
    end)

    :ok
  end

  defp public_key_binary do
    [entry | _] = File.read!(@public_armor) |> OpenPGP.Radix64.decode()
    entry.data
  end

  # A req stub that answers every request through `responder`, recording the
  # host and path each lookup actually contacted.
  defp stub_directory(test_pid, responder) do
    [
      req_options: [
        plug: fn conn ->
          send(test_pid, {:requested, conn.host, conn.request_path, conn.query_string})
          responder.(conn)
        end
      ]
    ]
  end

  defp ok(conn, body), do: Plug.Conn.send_resp(conn, 200, body)
  defp not_found(conn), do: Plug.Conn.send_resp(conn, 404, "")

  describe "the hash and the URLs" do
    test "the hash is the draft's worked example" do
      assert Wkd.wkd_hash("Joe.Doe") == {:ok, "iy9q119eutrkn8s1mk4r39qejnbu3n5q"}
      # The local part maps to lowercase ASCII before hashing.
      assert Wkd.wkd_hash("joe.doe") == {:ok, "iy9q119eutrkn8s1mk4r39qejnbu3n5q"}
    end

    test "the URLs follow the advanced and direct methods" do
      {:ok, hash} = Wkd.wkd_hash("Joe.Doe")

      assert Wkd.advanced_url("example.org", hash, "Joe.Doe") ==
               "https://openpgpkey.example.org/.well-known/openpgpkey/example.org/hu/#{hash}?l=Joe.Doe"

      assert Wkd.direct_url("example.org", hash, "Joe.Doe") ==
               "https://example.org/.well-known/openpgpkey/hu/#{hash}?l=Joe.Doe"
    end
  end

  describe "the lookup chain" do
    test "the advanced method's answer is the key" do
      test_pid = self()
      key = public_key_binary()

      opts = stub_directory(test_pid, &ok(&1, key))

      assert Wkd.key_for("joe@example.org", opts) == {:ok, key}

      assert_receive {:requested, "openpgpkey.example.org",
                      "/.well-known/openpgpkey/example.org/hu/" <> hash, "l=joe"},
                     2_000

      assert hash == elem(Wkd.wkd_hash("joe"), 1)
    end

    test "a missing advanced answer falls through to the direct method" do
      test_pid = self()
      key = public_key_binary()

      opts =
        stub_directory(test_pid, fn conn ->
          case conn.host do
            "openpgpkey.example.org" -> not_found(conn)
            "example.org" -> ok(conn, key)
          end
        end)

      assert Wkd.key_for("joe@example.org", opts) == {:ok, key}

      assert_receive {:requested, "openpgpkey.example.org", _, _}, 2_000
      assert_receive {:requested, "example.org", "/.well-known/openpgpkey/hu/" <> _, _}, 2_000
    end

    test "every method missing reads :no_key, never an error" do
      test_pid = self()
      # Explicit, so the test does not lean on whatever the base config sets.
      Application.put_env(:vutuv, Wkd, public_keyserver: "https://keys.openpgp.org")
      opts = stub_directory(test_pid, &not_found/1)

      assert Wkd.key_for("joe@example.org", opts) == :no_key

      # Advanced, direct — and the keyserver fallback (configured in the base
      # config; the stub answers it too, so nothing leaves the test).
      assert_receive {:requested, "openpgpkey.example.org", _, _}, 2_000
      assert_receive {:requested, "example.org", _, _}, 2_000
      assert_receive {:requested, "keys.openpgp.org", _, _}, 2_000
    end

    test "a 401 is a miss, never a challenge to answer" do
      test_pid = self()

      opts =
        stub_directory(test_pid, fn conn ->
          send(test_pid, :challenged)
          Plug.Conn.send_resp(conn, 401, "")
        end)

      assert Wkd.key_for("joe@example.org", opts) == :no_key
      # The WKD spec: a 401 means "no key here" — the lookup must not retry
      # with credentials or treat it as anything else.
      assert_receive :challenged, 2_000
    end

    test "the public keyserver fallback answers with the address's key" do
      test_pid = self()
      key = public_key_binary()
      armor = File.read!(@public_armor)

      Application.put_env(:vutuv, Wkd, public_keyserver: "https://keys.openpgp.org")

      opts =
        stub_directory(test_pid, fn conn ->
          case conn.request_path do
            "/vks/v1/by-email/joe%40example.org" -> ok(conn, armor)
            _ -> not_found(conn)
          end
        end)

      # WKD's contract is binary key packets; the keyserver's armor comes
      # off before the caller sees it.
      assert Wkd.key_for("joe@example.org", opts) == {:ok, key}

      # Hagrid's native VKS by-email endpoint (batch-5 finding H: the old
      # HKP `op=vindex` fallback is not supported by keys.openpgp.org and
      # answered 400 "Invalid request"). No query string at all.
      assert_receive {:requested, "keys.openpgp.org", "/vks/v1/by-email/joe%40example.org", ""},
                     2_000
    end

    test "the keyserver's refusals read as :no_key, never an error" do
      # 400 is what keys.openpgp.org answers the unsupported HKP vindex with;
      # 429 is the VKS rate limit (one email lookup per minute). Both — and
      # any 5xx — must fail open to "no key" (the cache is off in tests, so
      # every iteration re-fetches).
      for {status, body} <- [{400, "Invalid request"}, {429, "Too Many Requests"}, {503, ""}] do
        Application.put_env(:vutuv, Wkd, public_keyserver: "https://keys.openpgp.org")

        # `retry: false` keeps the test on the miss semantics: Req's default
        # backoff for 429/5xx would otherwise add ~7s per refusal without
        # changing the :no_key outcome this asserts.
        opts =
          stub_directory(self(), fn conn ->
            case conn.request_path do
              "/vks/v1/by-email/" <> _ -> Plug.Conn.send_resp(conn, status, body)
              _ -> not_found(conn)
            end
          end)
          |> Keyword.update!(:req_options, &Keyword.put(&1, :retry, false))

        assert Wkd.key_for("refusals@example.org", opts) == :no_key, "status #{status}"
      end
    end

    test "with the keyserver disabled, a directory miss stays a miss" do
      test_pid = self()
      Application.put_env(:vutuv, Wkd, public_keyserver: nil)

      opts = stub_directory(test_pid, &not_found/1)

      assert Wkd.key_for("joe@example.org", opts) == :no_key

      assert_receive {:requested, "openpgpkey.example.org", _, _}, 2_000
      assert_receive {:requested, "example.org", _, _}, 2_000
      refute_receive {:requested, "keys.openpgp.org", _, _}, 200
    end
  end

  describe "posture" do
    test "an address without two halves is an error" do
      assert Wkd.key_for("no-at-sign") == {:error, :invalid_address}
      assert Wkd.key_for("@example.org") == {:error, :invalid_address}
      assert Wkd.key_for("joe@") == {:error, :invalid_address}
    end

    test "a host that resolves internally is refused before connecting" do
      test_pid = self()

      # The advanced host passes the vetting; the recipient's own domain
      # resolves to a private address and must be refused before any
      # connection — the direct method and the keyserver (whose host the same
      # stub resolves internally) never reach the wire.
      Application.put_env(:vutuv, :ssrf_resolver, fn host, _family ->
        case to_string(host) do
          "openpgpkey.internal.example" -> {:ok, [{93, 184, 216, 34}]}
          _ -> {:ok, [{10, 0, 0, 5}]}
        end
      end)

      opts = stub_directory(test_pid, &not_found/1)

      assert Wkd.key_for("joe@internal.example", opts) == :no_key

      assert_receive {:requested, "openpgpkey.internal.example", _, _}, 2_000
      refute_receive {:requested, "internal.example", _, _}, 200
      refute_receive {:requested, "keys.openpgp.org", _, _}, 200
    end
  end

  describe "the cache" do
    # The cache child is off in the test env; these start an isolated
    # instance — the table is owned by this test's process and dies with it.
    test "entries are served until they are put away, and the table dies with its owner" do
      address = "cache-test@example.org"

      assert Cache.get(address) == :miss

      {:ok, pid} = Cache.start_link([])

      assert Cache.get(address) == :miss

      Cache.put(address, :key, 60_000)

      # The put is a cast; wait for the owner to land it.
      assert wait_for_hit(address) == {:hit, :key}

      GenServer.stop(pid)

      # The table went down with its owner: reads miss again.
      assert Cache.get(address) == :miss
    end
  end

  # The cache's put is a cast; poll briefly for the owner to land it.
  defp wait_for_hit(address, attempts \\ 40)
  defp wait_for_hit(_address, 0), do: :miss

  defp wait_for_hit(address, attempts) do
    case Cache.get(address) do
      {:hit, value} ->
        {:hit, value}

      :miss ->
        Process.sleep(5)
        wait_for_hit(address, attempts - 1)
    end
  end
end
