defmodule Vutuv.Outbound.Wkd do
  @moduledoc """
  OpenPGP Web Key Directory lookups for outbound mail encryption (the
  feature behind the `wkd_email_encryption` installation flag).

  For an address `local@domain`, per the Web Key Directory scheme
  (draft-koch-openpgp-webkey-service, the one GnuPG's `--wkd-publish` and
  friends serve) and its RFC 6189 §5.1.6 local-part encoding:

    * the local part is mapped to lowercase ASCII, hashed with SHA-1, and the
      160-bit digest Z-Base-32-encoded to a fixed 32 characters;
    * the **advanced** method is tried first —
      `https://openpgpkey.<domain>/.well-known/openpgpkey/<domain>/hu/<hash>?l=<local>`
      — then the **direct** method,
      `https://<domain>/.well-known/openpgpkey/hu/<hash>?l=<local>`;
    * a 200 answers with the binary OpenPGP key(s) for the address (servers
      may concatenate several); anything else — 404, DNS non-existence, a
      timeout, a 5xx — is "no key", never an error the caller must handle.

  A public keyserver may back the domain lookup (keys.openpgp.org by
  default, whose submissions are ownership-verified): it sends the recipient
  address to a third party, so it is configuration — `:public_keyserver`,
  on by default, `nil`/`false` to disable — and documented alongside the
  flag that gates the whole feature.

  Posture, since a recipient's domain is chosen by whoever registers the
  address: every host is vetted with `Vutuv.Ssrf.resolves_to_internal?/1`
  before connecting, redirects are not followed (an open redirector must not
  steer this fetch inside the network), response bodies are capped, fetches
  are timed out, and a 401 is a miss and never a challenge to answer, which
  the WKD spec requires.

  Results are cached by `Vutuv.Outbound.Wkd.Cache` — positives for 30 days,
  negatives for 24 hours — so each recipient costs at most one lookup a day
  in the common case. The cache is optional; without it every send re-fetches.
  """

  import Bitwise, only: [&&&: 2, >>>: 2]

  require Logger

  alias Vutuv.Outbound.Wkd.Cache
  alias Vutuv.Ssrf

  # Z-Base-32's alphabet (RFC 6189 §5.1.6): 32 characters, no padding — a
  # SHA-1 digest is exactly 32 five-bit groups.
  @zbase32_alphabet "ybndrfg8ejkmcpqxot1uwisza345h769"

  @positive_ttl_ms 30 * 24 * 60 * 60 * 1_000
  @negative_ttl_ms 24 * 60 * 60 * 1_000
  @max_key_bytes 512 * 1024

  @doc """
  The OpenPGP public key(s) published for `address`, as binary key packets.

  `:no_key` covers every non-answer — absent, unreachable, refused, too
  large — so a send never has to distinguish "the recipient publishes no
  key" from "their directory is down". `{:error, :invalid_address}` is the
  only failure shape.
  """
  @spec key_for(String.t(), keyword()) :: {:ok, binary()} | :no_key | {:error, term()}
  def key_for(address, opts \\ []) when is_binary(address) do
    with {:ok, local, domain} <- split_address(address),
         {:ok, hash} <- wkd_hash(local) do
      case Cache.get(address) do
        {:hit, {:key, key}} ->
          {:ok, key}

        {:hit, :no_key} ->
          :no_key

        :miss ->
          result = fetch_key(local, domain, hash, opts)
          Cache.put(address, cache_value(result), ttl_for(result))
          result
      end
    end
  end

  defp cache_value({:ok, _key}), do: :key
  defp cache_value(_), do: :no_key

  defp ttl_for({:ok, _key}), do: @positive_ttl_ms
  defp ttl_for(_), do: @negative_ttl_ms

  @doc """
  The 32-character Z-Base-32 of the SHA-1 digest of the lowercased local
  part — the WKD `hu/` path component. The draft's worked example is the
  test vector: `Joe.Doe` → `iy9q119eutrkn8s1mk4r39qejnbu3n5q`.
  """
  @spec wkd_hash(String.t()) :: {:ok, String.t()}
  def wkd_hash(local) when is_binary(local) do
    lowered = String.downcase(local, :ascii)
    {:ok, zbase32(:crypto.hash(:sha, lowered))}
  end

  @doc "The advanced-method URL for a hashed local part."
  def advanced_url(domain, hash, local) do
    "https://openpgpkey.#{domain}/.well-known/openpgpkey/#{domain}/hu/#{hash}?l=#{URI.encode_www_form(local)}"
  end

  @doc "The direct-method URL for a hashed local part."
  def direct_url(domain, hash, local) do
    "https://#{domain}/.well-known/openpgpkey/hu/#{hash}?l=#{URI.encode_www_form(local)}"
  end

  # ── the lookup chain ──

  # Advanced first (the spec's MUST), then direct — on any failure, not only
  # a missing subdomain, which is the lenient reading GnuPG's own lookup
  # behaves like and costs one more request per new miss (cached afterwards).
  # Last, the optional public keyserver.
  defp fetch_key(local, domain, hash, opts) do
    case try_wkd(advanced_url(domain, hash, local), opts) do
      {:ok, key} ->
        {:ok, key}

      _ ->
        case try_wkd(direct_url(domain, hash, local), opts) do
          {:ok, key} ->
            {:ok, key}

          _ ->
            public_keyserver_key(local, domain, opts)
        end
    end
  end

  defp try_wkd(url, opts) do
    case fetch(url, opts) do
      {:ok, body} -> {:ok, body}
      :miss -> :miss
    end
  end

  # ── the public keyserver fallback ──

  defp public_keyserver_key(local, domain, opts) do
    case Application.get_env(:vutuv, __MODULE__, [])[:public_keyserver] do
      base when is_binary(base) and base != "" ->
        fetch_public_keyserver(base, local, domain, opts)

      _ ->
        :no_key
    end
  end

  # Hagrid's native VKS (Verifying Key Server) interface — keys.openpgp.org
  # does **not** support HKP `op=vindex` (it answers 400 "Invalid request";
  # the API docs state it outright), so the old fallback never worked.
  # VKS answers `GET /vks/v1/by-email/<address>` with the address's
  # ASCII-armored public key(s) (200) or 404 "No key found for email address";
  # WKD's contract is binary, so the armor comes off here and the caller never
  # sees it. Exact match only, owner opt-in required, rate-limited (one lookup
  # per email per minute, burst 50) — the 24 h negative cache above fits that
  # budget; 429/5xx read as :miss (fail open) through req_get/2.
  defp fetch_public_keyserver(base, local, domain, opts) do
    # Both halves are percent-encoded so a stray `/` or `?` in a stored
    # address can never extend the path; Hagrid decodes the path parameter.
    address = URI.encode_www_form(local) <> "%40" <> URI.encode(domain)
    url = "#{base}/vks/v1/by-email/#{address}"

    case fetch(url, opts) do
      {:ok, armored} ->
        case public_keys_from_armor(armored) do
          [] -> :no_key
          [key | _] -> {:ok, key}
        end

      :miss ->
        :no_key
    end
  end

  defp public_keys_from_armor(armored) do
    armored
    |> OpenPGP.Radix64.decode()
    |> Enum.filter(&(&1.name =~ "PUBLIC KEY"))
    |> Enum.map(& &1.data)
  rescue
    _ -> []
  end

  # ── fetching ──

  defp fetch(url, opts) do
    uri = URI.parse(url)

    with {:ok, _host} <- vet_host(uri.host),
         {:ok, body} <- req_get(url, opts),
         true <- byte_size(body) <= @max_key_bytes do
      {:ok, body}
    else
      _ ->
        :miss
    end
  end

  defp vet_host(nil), do: :miss

  defp vet_host(host) do
    if Ssrf.resolves_to_internal?(host) do
      Logger.warning("WKD lookup refused: #{host} resolves internally")
      :miss
    else
      {:ok, host}
    end
  end

  defp req_get(url, opts) do
    case Req.get(url, req_options(opts)) do
      {:ok, %Req.Response{status: 200, body: body}} when is_binary(body) and body != "" ->
        {:ok, body}

      {:ok, %Req.Response{status: status}} ->
        # 401 is a miss and never an authentication challenge (the WKD spec);
        # so is every other non-200 — absence and failure read the same here.
        Logger.debug("WKD #{url} answered #{status}")
        :miss

      {:error, request} ->
        Logger.debug("WKD #{url} failed: #{inspect(request.reason)}")
        :miss
    end
  end

  # The security-critical options are pinned last: no redirects, ever, and a
  # bounded wait — a recipient's directory must not be able to stall a send.
  defp req_options(opts) do
    configured = Application.get_env(:vutuv, __MODULE__, [])[:req_options] || []

    Keyword.merge(configured, opts[:req_options] || [])
    |> Keyword.merge(
      connect_options: [timeout: 3_000],
      receive_timeout: 5_000,
      max_redirects: 0,
      decode_body: false
    )
  end

  # ── addresses ──

  defp split_address(address) do
    case String.split(address, "@") do
      [local, domain] when local != "" and domain != "" ->
        {:ok, local, String.downcase(domain)}

      _ ->
        {:error, :invalid_address}
    end
  end

  # ── Z-Base-32 ──

  # Five bytes at a time become eight alphabet characters, most significant
  # group first — the encoding RFC 6189 §5.1.6 defines for exactly this
  # 160-bit digest (4 groups, 32 characters, no padding).
  defp zbase32(<<>>), do: ""

  defp zbase32(<<group::binary-5, rest::binary>>) do
    <<word::40>> = group

    chunk =
      for shift <- 35..0//-5 do
        binary_part(@zbase32_alphabet, word >>> shift &&& 0b11111, 1)
      end
      |> Enum.join()

    chunk <> zbase32(rest)
  end
end
