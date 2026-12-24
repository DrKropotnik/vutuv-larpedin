defmodule VutuvWeb.Admin.SettingsController do
  @moduledoc """
  The installation's own flags (`Vutuv.Settings`): whether new registrations
  wait for an admin's approval, and whether profiles are hidden from visitors
  who are not logged in. Two checkboxes on one form; saving takes effect on
  the next request — there is no cache to warm and no restart.
  """

  use VutuvWeb, :controller

  alias Vutuv.Settings

  def index(conn, _params) do
    render(conn, "index.html",
      settings: Settings.all(),
      page_title: gettext("Instance settings")
    )
  end

  def update(conn, %{"settings" => params}) do
    # An unchecked checkbox does not submit, so a missing key is `false` — the
    # hidden companion input in the form makes every key arrive either way.
    Enum.each(Settings.keys(), fn key ->
      Settings.put(key, params[key] == "true")
    end)

    conn
    |> put_flash(:info, gettext("The instance settings have been saved."))
    |> redirect(to: ~p"/admin/settings")
  end
end
