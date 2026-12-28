defmodule VutuvWeb.DevMailboxController do
  @moduledoc """
  The development mailbox at `/sent_emails` (batch 5), replacing Swoosh's
  `Plug.Swoosh.MailboxPreview`: it reads the persistent archive
  (`Vutuv.Notifications.DevMailbox`) instead of an in-memory store, so the
  messages survive server restarts and include delivery attempts through any
  adapter. Dev-only — the route exists only under `Mix.env() == :dev` and
  behind the admin pipeline, exactly where the preview sat before.
  """

  use VutuvWeb, :controller

  alias Vutuv.Notifications.DevMailbox

  def index(conn, _params) do
    render(conn, "index.html", messages: DevMailbox.list())
  end

  def show(conn, %{"id" => id}) do
    case DevMailbox.fetch(id) do
      nil ->
        conn |> put_status(404) |> render("missing.html")

      message ->
        render(conn, "show.html", message: message, email: DevMailbox.rehydrate(message))
    end
  end
end
