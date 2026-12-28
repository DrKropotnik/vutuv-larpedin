defmodule VutuvWeb.DevMailboxHTML do
  @moduledoc false
  use VutuvWeb, :html

  embed_templates("../templates/dev_mailbox/*")

  # One mailbox row's recipient list: "Name <addr>, …" with the name omitted
  # when the builder left it empty.
  def recipient_list(nil), do: ""

  def recipient_list(mailboxes) when is_list(mailboxes) do
    Enum.map_join(mailboxes, ", ", fn
      [name, address] when is_binary(name) and name != "" -> "#{name} <#{address}>"
      [_name, address] -> address
      other -> inspect(other)
    end)
  end

  # The archive timestamp for the row: "28.12.2026 14:03" in the server's
  # local time — a dev inbox reads like a log, not an ISO table.
  def format_time(%{"inserted_at" => iso}) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, dt, _offset} ->
        dt |> DateTime.truncate(:second) |> Calendar.strftime("%d.%m.%Y %H:%M:%S")

      _ ->
        iso
    end
  end

  def format_time(_), do: ""
end
