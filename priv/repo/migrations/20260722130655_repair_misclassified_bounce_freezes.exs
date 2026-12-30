defmodule Vutuv.Repo.Migrations.RepairMisclassifiedBounceFreezes do
  use Ecto.Migration

  # One-off repair for the accounts frozen over misclassified bounces. The
  # July 2026 newsletters surfaced ~340 hard bounces at once; the log watcher
  # treated every generic dsn=5.0.0 as a dead recipient, but that bucket (a
  # bare 550/552 reply without an enhanced code) also carries full mailboxes
  # ("552 Quota exceeded") and recipient-side spam/IP blocks - live mailboxes
  # whose owners were then frozen (hidden site-wide) by the grace-period sweep.
  #
  # The classifier now vets 5.0.x by reply text (same release). This re-runs
  # that verdict over the stored evidence: every undeliverable address none of
  # whose ledger rows survives as a confirmed recipient failure is cleared,
  # and its owner re-assessed, which lifts a freeze resting only on
  # misclassified rows. Audit events are written ("misclassified_bounce").
  #
  # Data-only, idempotent, N-1 safe (no schema change). It deliberately calls
  # the repair function shipped in this same release so the migration and the
  # classifier can never disagree; on a fresh database it is skipped before
  # it can fail — see `emails_match_current_schema?/0`.
  def up do
    if emails_match_current_schema?() do
      %{cleared: cleared, thawed: thawed} = Vutuv.Deliverability.repair_misclassified_bounces()

      IO.puts(
        "repair_misclassified_bounces: cleared #{cleared} addresses, thawed #{thawed} accounts"
      )
    else
      IO.puts(
        "repair_misclassified_bounces: skipped, the emails table does not carry the schema this release reads yet; a freshly migrated database holds no undeliverable addresses to repair"
      )
    end
  end

  # Not reversible: we deliberately do not re-freeze anyone.
  def down, do: :ok

  # The repair function queries the *current* Email schema, and this
  # migration's timestamp runs before schema changes that later migrations
  # add. A database migrated in order (production) ran this back in July,
  # against the schema of that release, and never runs it again. A freshly
  # created database runs the whole history in one pass, though, and at this
  # timestamp the later columns do not exist yet — the repair's SELECT would
  # reference a missing column (SQLSTATE 42703), and a statement that fails
  # inside the migration's transaction aborts it for every statement that
  # follows (25P02), which catching the error in Elixir cannot undo. So the
  # check comes first, as a read that cannot fail: when the table does not
  # yet carry every field the repair selects, this is such a fresh database
  # — it holds no undeliverable addresses anyway — and the repair is skipped
  # before it can poison the transaction.
  defp emails_match_current_schema? do
    required = Enum.map(Vutuv.Accounts.Email.__schema__(:fields), &to_string/1)

    present =
      Vutuv.Repo.query!(
        "SELECT column_name FROM information_schema.columns WHERE table_name = 'emails'"
      )
      |> Map.fetch!(:rows)
      |> Enum.map(fn [column] -> to_string(column) end)

    Enum.all?(required, &(&1 in present))
  end
end
