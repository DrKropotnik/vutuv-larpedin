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
  # classifier can never disagree; on a fresh database it is a no-op — see
  # `safe_repair/0` for the one way a fresh database can still trip over it.
  def up do
    case safe_repair() do
      {:ok, %{cleared: cleared, thawed: thawed}} ->
        IO.puts(
          "repair_misclassified_bounces: cleared #{cleared} addresses, thawed #{thawed} accounts"
        )

      :skipped ->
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
  # timestamp the later columns do not exist yet — the query would reference
  # a missing column (SQLSTATE 42703). Such a database holds no undeliverable
  # addresses anyway (the application has written none), so skip the repair
  # instead of crashing the migration.
  #
  # The SQLSTATE rides on `:pg_code`: Postgrex overwrites `:code` with the
  # error's name atom (`:undefined_column`) and keeps the raw code here.
  defp safe_repair do
    {:ok, Vutuv.Deliverability.repair_misclassified_bounces()}
  rescue
    error in Postgrex.Error ->
      if error.postgres[:pg_code] == "42703" do
        :skipped
      else
        reraise(error, __STACKTRACE__)
      end
  end
end
