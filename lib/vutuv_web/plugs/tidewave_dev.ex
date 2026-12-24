if Code.ensure_loaded?(Tidewave) do
  defmodule VutuvWeb.Plug.TidewaveDev do
    @moduledoc """
    Dev-only wrapper around Tidewave.

    Tidewave can execute arbitrary code in the running application. Local
    requests (the MCP endpoint used by coding agents, curl, and the local
    browser) stay open, but a public reverse-proxied request — e.g. an admin
    using the Tidewave web UI at `/tidewave` on one of the public dev hosts —
    must carry an authenticated admin session. Otherwise the request is
    answered with a 404 before Tidewave sees it. This is what makes
    `allow_remote_access: true` safe.

    The toolbar button is hidden by default (`TIDEWAVE_TOOLBAR=true` opts in)
    and only injected for admins (or loopback requests) when enabled, so it
    never shows up on pages served to visitors of a public dev host.
    """

    @behaviour Plug

    import Plug.Conn

    alias Vutuv.Accounts.User
    alias VutuvWeb.Plug.ConfigureSession

    @impl true
    def init(_opts), do: []

    @impl true
    def call(conn, _opts) do
      if tidewave_endpoint?(conn) do
        {conn, admin?} = authorize(conn)

        if admin? do
          call_tidewave(conn, false)
        else
          conn
          |> send_resp(404, "Not Found")
          |> halt()
        end
      else
        enabled? = toolbar_enabled?()
        {conn, admin?} = if enabled?, do: authorize(conn), else: {conn, false}
        call_tidewave(conn, enabled? and admin?)
      end
    end

    defp tidewave_endpoint?(%{path_info: ["tidewave" | _]}), do: true
    defp tidewave_endpoint?(_conn), do: false

    defp toolbar_enabled?, do: Application.get_env(:vutuv, :tidewave_toolbar, false) == true

    defp authorize(conn) do
      if local_request?(conn.remote_ip) do
        {conn, true}
      else
        conn =
          conn
          |> fetch_session()
          |> ConfigureSession.call(Vutuv.Repo)

        {conn, match?(%User{admin?: true}, conn.assigns[:current_user])}
      end
    end

    defp local_request?({127, 0, 0, _}), do: true
    defp local_request?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
    # IPv4-mapped IPv6 loopback.
    defp local_request?({0, 0, 0, 0, 0, 65_535, 32_512, 1}), do: true
    defp local_request?(_), do: false

    defp call_tidewave(conn, toolbar) do
      config =
        Tidewave.init(
          allow_remote_access: true,
          toolbar: toolbar,
          allowed_origins: Application.get_env(:vutuv, :tidewave_allowed_origins, [])
        )

      Tidewave.call(conn, config)
    end
  end
end
