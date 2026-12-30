defmodule VutuvWeb.PublicHost do
  @moduledoc """
  The public origin for the current request when an installation is served
  under more than one hostname.

  The endpoint's configured URL (`PHX_HOST` / `url:` in config) stays the
  canonical origin — emails, background jobs and federation identities use it.
  For a page request whose `Host` header names a configured alias
  (`:public_hosts`), this module holds that alias's origin in the request
  process so the rendered page, its canonical/OpenGraph URLs and the
  addresses it displays match the hostname the reader actually visited.

  Reading the process dictionary is request-scoped by design: work spawned
  outside the request does not inherit it and therefore falls back to the
  canonical origin.
  """

  @process_key :vutuv_public_origin

  @doc """
  Remember `host` for this request when it is one of the configured public
  hosts; otherwise fall back to the canonical origin.
  """
  def put(host) when is_binary(host) do
    host = normalize(host)

    if allowed_host?(host) do
      Process.put(@process_key, origin_for(host))
    else
      Process.delete(@process_key)
    end

    :ok
  end

  def put(_host) do
    Process.delete(@process_key)
    :ok
  end

  def clear do
    Process.delete(@process_key)
    :ok
  end

  @doc "The request's public origin (no trailing slash), or the canonical one."
  def origin do
    Process.get(@process_key) || canonical_origin()
  end

  @doc "The request's public URL base (no trailing slash)."
  def url, do: origin()

  @doc "The request's public URL base with the trailing slash (like `:public_url`)."
  def public_url do
    case Process.get(@process_key) do
      nil -> canonical_public_url()
      origin -> origin <> "/"
    end
  end

  @doc "The request's public hostname, or the canonical one."
  def host do
    case Process.get(@process_key) do
      nil -> canonical_host()
      origin -> URI.parse(origin).host
    end
  end

  def allowed_host?(host) when is_binary(host), do: normalize(host) in allowed_hosts()
  def allowed_host?(_host), do: false

  @doc """
  The canonical host, its configured public aliases and the site themes' pinned
  domains, including `www.` variants. Kept in config / the closed theme
  registry rather than taken from the request, so an arbitrary `Host` header
  can never be reflected into links.
  """
  def allowed_hosts do
    aliases = Application.get_env(:vutuv, :public_hosts, []) ++ Vutuv.SiteThemes.hosts()

    (host_variants(canonical_host()) ++ Enum.flat_map(aliases, &host_variants/1))
    |> Enum.map(&normalize/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp host_variants(host) when is_binary(host) do
    host = normalize(host)

    cond do
      String.starts_with?(host, "www.") -> [host, String.replace_prefix(host, "www.", "")]
      String.contains?(host, ".") -> [host, "www." <> host]
      true -> [host]
    end
  end

  defp host_variants(_host), do: []

  defp normalize(host) do
    host = host |> to_string() |> String.trim()

    host =
      if String.contains?(host, "://") do
        case URI.parse(host) do
          %URI{host: parsed} when is_binary(parsed) -> parsed
          _ -> host
        end
      else
        host |> String.split(":", parts: 2) |> hd()
      end

    host
    |> String.downcase()
    |> String.trim_trailing(".")
  end

  defp origin_for(host) do
    build_origin(canonical_scheme(), host, canonical_port())
  end

  defp canonical_origin do
    build_origin(canonical_scheme(), canonical_host(), canonical_port())
  end

  defp canonical_public_url do
    case Keyword.get(endpoint_config(), :public_url) do
      url when is_binary(url) -> url
      _ -> canonical_origin() <> "/"
    end
  end

  defp canonical_host do
    case Keyword.get(url_config(), :host) do
      host when is_binary(host) and host != "" -> host
      _ -> "localhost"
    end
  end

  defp canonical_scheme do
    case Keyword.get(url_config(), :scheme) do
      scheme when scheme in ["http", "https"] -> scheme
      _ -> "http"
    end
  end

  defp canonical_port, do: Keyword.get(url_config(), :port)

  defp build_origin(scheme, host, port) do
    default_port = URI.default_port(scheme)

    authority =
      if is_nil(port) or port == "" or to_string(port) == to_string(default_port),
        do: host,
        else: "#{host}:#{port}"

    "#{scheme}://#{authority}"
  end

  defp endpoint_config, do: Application.get_env(:vutuv, VutuvWeb.Endpoint, [])
  defp url_config, do: Keyword.get(endpoint_config(), :url, [])
end
