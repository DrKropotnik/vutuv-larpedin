defmodule Vutuv.Notifications.DevMailbox do
  @moduledoc """
  The development mailbox behind `/sent_emails` (batch 5).

  Every mail the `Vutuv.Notifications.Emailer` chokepoint attempts while
  `VutuvWeb.UI.dev_mailbox?()` is on is persisted here as one JSON file under
  `shared/dev_mailbox/` — the archive **survives server restarts**, which the
  in-memory `Plug.Swoosh.MailboxPreview` it replaces did not. The copy is
  written *before* delivery, so a send the relay refuses is still visible, and
  it is written for **every** adapter (the preview UI is the only reader now,
  so there is no store to double into).

  Dev-only by construction: the flag is off in test/prod, the directory is
  gitignored, and the copies are raw wire-level messages (unencrypted) —
  exactly what a development mailbox should show. `capture/1` never raises: a
  dev mailbox must not take a send down with it. The archive is capped
  (`@max_messages`), pruning the oldest files first.
  """

  require Logger

  # How many messages the archive keeps; the oldest files are pruned first.
  @max_messages 200

  # A message id is the file stem: a microsecond timestamp plus a UUIDv7, so
  # lexicographic order is chronological and ids are unguessable enough for a
  # dev box. Only these characters ever reach a path.
  @id_regex ~r/^[0-9]+-[0-9a-f\-]+$/

  @doc """
  The directory the JSON archive lives in. Overridable per environment
  (`config :vutuv, :dev_mailbox_dir`); the default is the gitignored
  `shared/dev_mailbox/` under the release root.
  """
  def dir do
    Application.get_env(:vutuv, :dev_mailbox_dir, Path.join("shared", "dev_mailbox"))
  end

  @doc """
  Persist one delivery attempt. Never raises — a failure is logged and the
  mail flows on regardless. Prunes the archive back to `@max_messages`.
  """
  def capture(%Swoosh.Email{} = email) do
    dir = dir()
    id = "#{System.system_time(:microsecond)}-#{Vutuv.UUIDv7.generate()}"
    path = Path.join(dir, "#{id}.json")
    now = DateTime.utc_now()

    try do
      File.mkdir_p!(dir)
      File.write!(path, Jason.encode!(encode(email, id, now)))
      prune(dir)
      :ok
    rescue
      error ->
        Logger.warning("Dev mailbox capture failed: #{Exception.message(error)}")
        :error
    end
  end

  @doc """
  Every archived message, newest first, as display maps
  (`%{"id", "inserted_at", "subject", "from", "to"}`). Reads are best-effort:
  a file that cannot be decoded is skipped, never fatal.
  """
  def list do
    dir()
    |> message_files()
    |> Enum.map(&read/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.sort_by(& &1["inserted_at"], :desc)
  end

  @doc """
  One archived message by id (the file stem), or nil. The id is validated
  against `@id_regex` so no stored value can ever escape the directory.
  """
  def fetch(id) when is_binary(id) do
    if Regex.match?(@id_regex, id) do
      path = Path.join(dir(), "#{id}.json")

      with {:ok, body} <- File.read(path),
           {:ok, message} <- Jason.decode(body) do
        message
      else
        _ -> nil
      end
    end
  end

  def fetch(_id), do: nil

  # The archive's files, newest first by name (the timestamp prefix makes the
  # name order the chronological order).
  defp message_files(dir) do
    case File.ls(dir) do
      {:ok, files} ->
        files
        |> Enum.filter(&String.ends_with?(&1, ".json"))
        |> Enum.sort(:desc)
        |> Enum.map(&Path.join(dir, &1))

      _ ->
        []
    end
  end

  defp read(path) do
    with {:ok, body} <- File.read(path),
         {:ok, message} <- Jason.decode(body) do
      message
    else
      _ -> nil
    end
  end

  # Drop the oldest files beyond the cap. Runs after every capture; the sort
  # is by name, which is the chronological order.
  defp prune(dir) do
    case File.ls(dir) do
      {:ok, files} ->
        files
        |> Enum.filter(&String.ends_with?(&1, ".json"))
        |> Enum.sort()
        |> Enum.drop(-@max_messages)
        |> Enum.each(fn name -> File.rm(Path.join(dir, name)) end)

      _ ->
        :ok
    end
  end

  # ── encoding ──

  # The wire-level message as a JSON-safe map. Mailboxes are {name, address}
  # tuples, which Jason writes as two-element arrays; `rehydrate/1` turns them
  # back. Atoms outside true/false/nil (the mail class, header names) become
  # strings — this is a display archive, not a serialization contract.
  defp encode(email, id, now) do
    %{
      "id" => id,
      "inserted_at" => now |> DateTime.truncate(:microsecond) |> DateTime.to_iso8601(),
      "from" => mailbox(email.from),
      "to" => Enum.map(email.to, &mailbox/1),
      "cc" => Enum.map(email.cc, &mailbox/1),
      "bcc" => Enum.map(email.bcc, &mailbox/1),
      "reply_to" => Enum.map(List.wrap(email.reply_to || []), &mailbox/1),
      "subject" => email.subject,
      "text_body" => email.text_body,
      "html_body" => email.html_body,
      "headers" =>
        Map.new(email.headers, fn {name, value} -> {to_string(name), stringify(value)} end),
      "private" =>
        Map.new(email.private, fn {name, value} -> {to_string(name), stringify(value)} end)
    }
  end

  defp mailbox({name, address}), do: [name, address]
  defp mailbox(nil), do: nil

  defp stringify(value) when is_atom(value), do: Atom.to_string(value)
  defp stringify(value), do: value

  @doc """
  Rebuild a `%Swoosh.Email{}` from an archived map (the reverse of the
  private `encode/3`): mailbox arrays become `{name, address}` tuples again,
  so the message can be inspected or re-sent like any other.
  """
  def rehydrate(%{"from" => from} = message) do
    %Swoosh.Email{
      subject: message["subject"] || "",
      from: unmailbox(from),
      to: Enum.map(message["to"] || [], &unmailbox/1),
      cc: Enum.map(message["cc"] || [], &unmailbox/1),
      bcc: Enum.map(message["bcc"] || [], &unmailbox/1),
      reply_to: reply_to(message["reply_to"]),
      text_body: message["text_body"],
      html_body: message["html_body"],
      headers: message["headers"] || %{}
    }
  end

  defp unmailbox([name, address]), do: {name, address}
  defp unmailbox(other), do: other

  defp reply_to(nil), do: nil
  defp reply_to([]), do: nil
  defp reply_to([single]), do: unmailbox(single)
  defp reply_to(list), do: Enum.map(list, &unmailbox/1)
end
