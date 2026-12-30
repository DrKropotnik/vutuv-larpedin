defmodule VutuvWeb.Plug.SiteTheme do
  @moduledoc """
  Resolves the site theme for this request and assigns it as `:site_theme`.

  A pinned theme domain (LarpedIn / LockedIn) wins over the signed-in member's
  personal choice; every other host uses that choice, falling back to the
  installation default. The root layout, the embedded shell and the CV's
  Wikipedia-style branding all read this one assign.
  """

  import Plug.Conn

  alias Vutuv.SiteThemes
  alias VutuvWeb.PublicHost

  def init(opts), do: opts

  def call(conn, _opts) do
    theme = SiteThemes.for_request(conn.assigns[:current_user], PublicHost.host())

    conn
    |> assign(:site_theme, theme)
    |> assign(:site_theme_id, theme.id)
  end
end
