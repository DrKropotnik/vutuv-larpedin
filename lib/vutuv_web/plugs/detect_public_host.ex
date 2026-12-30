defmodule VutuvWeb.Plug.DetectPublicHost do
  @moduledoc """
  Selects the current request's public origin when the installation answers
  under more than one hostname (for example the canonical host and an alias
  listed in `config :vutuv, :public_hosts`).

  The choice lives in `VutuvWeb.PublicHost` for the duration of the request,
  and is cleared in a `before_send` callback so processes reused by tests do
  not keep a previous request's host. Unknown `Host` headers fall back to the
  configured canonical origin.
  """

  import Plug.Conn

  alias VutuvWeb.PublicHost

  def init(opts), do: opts

  def call(conn, _opts) do
    PublicHost.put(conn.host)

    conn
    |> assign(:public_host, PublicHost.host())
    |> assign(:public_origin, PublicHost.origin())
    |> put_router_url_for_public_host()
    |> register_before_send(fn conn ->
      PublicHost.clear()
      conn
    end)
  end

  defp put_router_url_for_public_host(conn) do
    origin = PublicHost.origin()

    if origin == VutuvWeb.Endpoint.url() do
      conn
    else
      Phoenix.Controller.put_router_url(conn, origin)
    end
  end
end
