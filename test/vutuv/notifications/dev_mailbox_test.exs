defmodule Vutuv.Notifications.DevMailboxTest do
  @moduledoc """
  The persistent dev mailbox archive (batch 5): capture writes one rehydratable
  JSON file per delivery attempt, the list reads newest-first, `fetch/1`
  refuses anything that is not an archive id, and the archive is capped.
  """
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Vutuv.Notifications.DevMailbox

  setup do
    prev_dir = Application.get_env(:vutuv, :dev_mailbox_dir)
    dir = Path.join(System.tmp_dir!(), "dev_mailbox_unit_#{System.unique_integer([:positive])}")

    on_exit(fn ->
      if prev_dir,
        do: Application.put_env(:vutuv, :dev_mailbox_dir, prev_dir),
        else: Application.delete_env(:vutuv, :dev_mailbox_dir)

      File.rm_rf!(dir)
    end)

    Application.put_env(:vutuv, :dev_mailbox_dir, dir)
    :ok
  end

  defp email(subject) do
    Swoosh.Email.new()
    |> Swoosh.Email.from({"vutuv", "no-reply@vutuv.de"})
    |> Swoosh.Email.to({"Erika", "erika@example.com"})
    |> Swoosh.Email.subject(subject)
    |> Swoosh.Email.text_body("body of #{subject}")
    |> Swoosh.Email.html_body("<p>body of #{subject}</p>")
    |> Swoosh.Email.header("Auto-Submitted", "auto-generated")
  end

  test "capture writes a rehydratable file; list reads it newest-first" do
    assert :ok = DevMailbox.capture(email("first"))
    Process.sleep(1_100)
    assert :ok = DevMailbox.capture(email("second"))

    assert [%{"subject" => "second"}, %{"subject" => "first"}] = DevMailbox.list()

    %{"id" => id} = Enum.find(DevMailbox.list(), &(&1["subject"] == "second"))
    message = DevMailbox.fetch(id)

    assert message["subject"] == "second"
    assert message["text_body"] == "body of second"
    assert message["html_body"] == "<p>body of second</p>"
    assert message["headers"]["Auto-Submitted"] == "auto-generated"
    assert message["from"] == ["vutuv", "no-reply@vutuv.de"]
    assert message["to"] == [["Erika", "erika@example.com"]]

    rehydrated = DevMailbox.rehydrate(message)
    assert %Swoosh.Email{subject: "second", from: {"vutuv", "no-reply@vutuv.de"}} = rehydrated
    assert rehydrated.to == [{"Erika", "erika@example.com"}]
    assert rehydrated.text_body == "body of second"
  end

  test "fetch refuses ids that are not archive names" do
    assert :ok = DevMailbox.capture(email("safe"))

    assert DevMailbox.fetch("../../etc/passwd") == nil
    assert DevMailbox.fetch("not an id") == nil
    assert DevMailbox.fetch(nil) == nil
  end

  test "a missing directory reads as an empty archive" do
    assert DevMailbox.list() == []
    assert DevMailbox.fetch("123-abc") == nil
  end

  test "the archive is capped, pruning the oldest first" do
    # The cap is 200; write five over it. Each capture does real file I/O, so
    # no two share a microsecond timestamp in practice — but the assertions
    # only lean on that for *which* old messages are gone, never on the cap
    # itself: the newest five can never be pruned, and whatever five are gone
    # must be among the oldest.
    for i <- 1..205 do
      assert :ok = DevMailbox.capture(email("msg #{i}"))
    end

    subjects = DevMailbox.list() |> Enum.map(& &1["subject"]) |> MapSet.new()

    assert MapSet.size(subjects) == 200

    for i <- 201..205 do
      assert "msg #{i}" in subjects
    end

    pruned =
      MapSet.difference(MapSet.new(Enum.map(1..205, &"msg #{&1}")), subjects)

    assert MapSet.size(pruned) == 5

    assert Enum.all?(MapSet.to_list(pruned), fn "msg " <> n ->
             String.to_integer(n) <= 10
           end)
  end

  test "a capture failure never raises into the caller" do
    # Point the archive at a path that cannot be created (a file where the
    # directory should be): capture must log and return :error, not crash.
    blocker =
      Path.join(System.tmp_dir!(), "dev_mailbox_blocker_#{System.unique_integer([:positive])}")

    File.write!(blocker, "not a directory")

    try do
      Application.put_env(:vutuv, :dev_mailbox_dir, Path.join(blocker, "nested"))

      assert capture_log(fn ->
               assert :error = DevMailbox.capture(email("doomed"))
             end) =~ "Dev mailbox capture failed"
    after
      File.rm_rf!(blocker)
    end
  end
end
