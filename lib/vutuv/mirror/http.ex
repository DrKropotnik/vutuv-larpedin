defmodule Vutuv.Mirror.Http do
  @moduledoc """
  The outbound HTTP the mirror uses: HTTPS-only, SSRF-guarded, size-capped,
  with an optional Bearer token. Tests stub it through the
  `:mirror_req_options` application env (the `Req` plug-in pattern every other
  fetcher in this codebase uses), so no test ever touches the network.
  """

  alias Vutuv.Http

  @max_body_bytes 2_000_000

  @doc """
  `GET url` with `token` (when given) as a Bearer credential. Returns
  `{:ok, %{status: integer, body: String.t()}}` for a 2xx, `{:ok, %{status:,
  body:}}` for any other status (the caller decides what 401/404/410 mean), or
  `{:error, reason}` for a transport/SSRF/size failure.
  """
  def get(url, token \\ nil)

  def get(url, token) when is_binary(url) do
    with {:parse, %URI{scheme: "https", host: host}} when is_binary(host) <-
           {:parse, URI.parse(url)},
         {:ssrf, false} <- {:ssrf, Vutuv.Ssrf.resolves_to_internal?(host)} do
      headers =
        [{"accept", "application/json"}, {"user-agent", "vutuv-mirror/1.0"}] ++
          if(token, do: [{"authorization", "Bearer " <> token}], else: [])

      options =
        [
          url: url,
          headers: headers,
          receive_timeout: 10_000,
          connect_options: [timeout: 3_000],
          retry: false,
          redirect: false,
          decode_body: false,
          into: Http.capped_collector(@max_body_bytes)
        ]
        |> Keyword.merge(Application.get_env(:vutuv, :mirror_req_options, []))

      case Req.get(options) do
        {:ok, %Req.Response{status: status} = resp} ->
          {:ok, %{status: status, body: resp.body || ""}}

        {:error, reason} ->
          {:error, {:http, reason}}
      end
    else
      {:parse, _} -> {:error, :https_only}
      {:ssrf, true} -> {:error, :internal_host}
    end
  end

  def get(_url, _token), do: {:error, :https_only}

  @doc """
  Decode a JSON body, returning `{:ok, map}` or `{:error, :bad_json}`.
  """
  def decode_json(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, map} when is_map(map) -> {:ok, map}
      _ -> {:error, :bad_json}
    end
  end

  def decode_json(_), do: {:error, :bad_json}
end
