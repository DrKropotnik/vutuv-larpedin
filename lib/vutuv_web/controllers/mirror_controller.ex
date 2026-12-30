defmodule VutuvWeb.MirrorController do
  @moduledoc """
  The member's mirror management page (phase 3): track a remote vutuv profile,
  check it for changes, tick what should happen and apply it (batch 6 — the
  ORCID/LinkedIn-import shape, never a silent bulk write), resolve diverged
  records, stop/resume/delete a mirror.

  Nothing on this page — and nothing on any public surface — says that content
  was mirrored (the user's hard rule); the page is the member's own control
  room, and the provenance lives only in `Vutuv.Mirror.Record`.
  """

  use VutuvWeb, :controller

  alias Vutuv.Mirror
  alias Vutuv.Mirror.Config
  alias Vutuv.Mirror.Record
  alias Vutuv.Mirror.Sync
  alias Vutuv.Repo
  alias VutuvWeb.ControllerHelpers

  plug(VutuvWeb.Plug.AuthUser)

  def index(conn, _params) do
    user = conn.assigns[:user]

    render(conn, "index.html",
      user: user,
      configs: Mirror.list_configs(user.id),
      enabled?: Mirror.enabled?(),
      page_title: gettext("Mirrors")
    )
  end

  def create(conn, %{"mirror" => params}) do
    user = conn.assigns[:user]

    case Mirror.track(user, params) do
      {:ok, _config} ->
        conn
        |> put_flash(:info, gettext("Mirror added."))
        |> redirect(to: ~p"/settings/mirrors")

      {:error, reason} ->
        conn
        |> put_flash(:error, error_text(reason))
        |> redirect(to: ~p"/settings/mirrors")
    end
  end

  # "Check for changes" (batch 6): fetch the remote profile and classify every
  # difference — **nothing is written**. The ORCID/LinkedIn-import shape the
  # member already knows: tick what should happen, apply what was ticked. The
  # old bulk "Sync now" wrote everything it could see, which duplicated every
  # local row the record table did not know, and hid per-section failures
  # (an upstream remote serves no educations at all) inside a totals-only flash.
  def preview(conn, %{"id" => id}) do
    with_owned_config(conn, id, fn config ->
      case Sync.preview(config) do
        {:ok, plan} ->
          render(conn, "preview.html",
            user: conn.assigns[:user],
            config: config,
            plan: plan,
            actionable: actionable_candidates(plan),
            payload: Jason.encode!(Sync.payload_map(plan)),
            page_title: gettext("Mirror changes")
          )

        {:error, reason} ->
          conn
          |> put_flash(:error, error_text(reason))
          |> redirect(to: ~p"/settings/mirrors")
      end
    end)
  end

  # "Apply selected": the ticked candidates, in one transaction. The payload
  # is client-controlled — `Sync.apply/4` re-checks ownership on every write,
  # so a tampered payload can at most touch the member's own rows. The update
  # rows' radios ride as `update_action[id]`: "diverged" marks the record
  # diverged and keeps the local row, "apply" (the default) writes the remote
  # change.
  def apply(conn, %{"id" => id} = params) do
    with_owned_config(conn, id, fn config ->
      with {:ok, payload} <- Jason.decode(params["payload"] || ""),
           {:ok, tally} <-
             Sync.apply(config, payload, Map.get(params, "selected", []), diverged_ids(params)) do
        conn
        |> put_flash(:info, apply_text(tally))
        |> redirect(to: ~p"/settings/mirrors")
      else
        _ ->
          conn
          |> put_flash(:error, gettext("The selected changes could not be applied."))
          |> redirect(to: ~p"/settings/mirrors")
      end
    end)
  end

  # The ids whose update row chose "keep local / mark diverged". A tampered
  # value that is not the string "diverged" simply does not diverge.
  defp diverged_ids(%{"update_action" => actions}) when is_map(actions) do
    for {id, "diverged"} <- actions, do: id
  end

  defp diverged_ids(_params), do: []

  defp actionable_candidates(plan) do
    Enum.flat_map(plan.sections, fn {_section, candidates} ->
      Enum.filter(candidates, &Sync.checkbox?/1)
    end)
  end

  defp apply_text(%{skipped: skipped} = tally) do
    summary = summary_parts(tally)

    cond do
      summary == "" and skipped == 0 ->
        gettext("Nothing was applied.")

      summary == "" ->
        gettext("%{count} selected changes were skipped — none could be applied.", count: skipped)

      skipped == 0 ->
        gettext("Applied: %{summary}.", summary: summary)

      true ->
        gettext("Applied: %{summary}. %{count} selected changes were skipped.",
          summary: summary,
          count: skipped
        )
    end
  end

  # One phrase per applied kind, joined — the flash stays a sentence, not a
  # table.
  defp summary_parts(tally) do
    [
      if(tally.created > 0, do: gettext("%{count} added", count: tally.created)),
      if(tally.linked > 0, do: gettext("%{count} linked", count: tally.linked)),
      if(tally.updated > 0, do: gettext("%{count} updated", count: tally.updated)),
      if(tally.diverged > 0,
        do: gettext("%{count} kept local / marked diverged", count: tally.diverged)
      ),
      if(tally.removed > 0, do: gettext("%{count} removed", count: tally.removed)),
      if(tally.headline, do: gettext("headline updated"))
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(", ")
  end

  def force_link(conn, %{"id" => id} = params) do
    with_owned_config(conn, id, fn config ->
      with {:ok, candidate} <- Jason.decode(params["candidate"] || ""),
           {:ok, _record} <-
             Sync.force_link(
               config,
               Map.put(candidate, "subject_id", params["subject_id"])
             ) do
        conn
        |> put_flash(:info, gettext("Linked to your existing entry and marked it diverged."))
        |> redirect(to: ~p"/settings/mirrors")
      else
        _ ->
          conn
          |> put_flash(:error, gettext("That entry could not be linked."))
          |> redirect(to: ~p"/settings/mirrors")
      end
    end)
  end

  def mark_diverged(conn, %{"record_id" => record_id}) do
    with_owned_record(conn, record_id, fn record ->
      {:ok, _record} = Mirror.mark_diverged(record)

      conn
      |> put_flash(:info, gettext("Marked as diverged."))
      |> redirect(to: ~p"/settings/mirrors")
    end)
  end

  def update_token(conn, %{"id" => id, "mirror" => %{"token" => token}}) do
    user = conn.assigns[:user]

    case owned_config(user, id) do
      nil ->
        ControllerHelpers.render_error(conn, 404)

      config ->
        {:ok, _config} = Mirror.update_token(config, token)

        conn
        |> put_flash(:info, gettext("Token updated."))
        |> redirect(to: ~p"/settings/mirrors")
    end
  end

  def stop(conn, %{"id" => id}) do
    with_owned_config(conn, id, fn config ->
      {:ok, _config} = Mirror.stop(config)

      conn
      |> put_flash(:info, gettext("Mirror stopped."))
      |> redirect(to: ~p"/settings/mirrors")
    end)
  end

  def resume(conn, %{"id" => id}) do
    with_owned_config(conn, id, fn config ->
      {:ok, _config} = Mirror.resume(config)

      conn
      |> put_flash(:info, gettext("Mirror resumed."))
      |> redirect(to: ~p"/settings/mirrors")
    end)
  end

  def delete(conn, %{"id" => id}) do
    with_owned_config(conn, id, fn config ->
      {:ok, _config} = Mirror.delete(config)

      conn
      |> put_flash(:info, gettext("Mirror removed."))
      |> redirect(to: ~p"/settings/mirrors")
    end)
  end

  def keep_local(conn, %{"record_id" => record_id}) do
    with_owned_record(conn, record_id, fn record ->
      {:ok, _record} = Mirror.keep_local(record)

      conn
      |> put_flash(:info, gettext("Keeping your local version."))
      |> redirect(to: ~p"/settings/mirrors")
    end)
  end

  def take_remote(conn, %{"record_id" => record_id}) do
    with_owned_record(conn, record_id, fn record ->
      case Mirror.take_remote(record) do
        {:ok, _record} ->
          conn
          |> put_flash(:info, gettext("Took the remote version."))
          |> redirect(to: ~p"/settings/mirrors")

        {:error, _} ->
          conn
          |> put_flash(:error, gettext("That record no longer exists."))
          |> redirect(to: ~p"/settings/mirrors")
      end
    end)
  end

  defp with_owned_config(conn, id, fun) do
    case owned_config(conn.assigns[:user], id) do
      nil -> ControllerHelpers.render_error(conn, 404)
      config -> fun.(config)
    end
  end

  defp with_owned_record(conn, record_id, fun) do
    case owned_record(conn.assigns[:user], record_id) do
      nil -> ControllerHelpers.render_error(conn, 404)
      record -> fun.(record)
    end
  end

  defp owned_config(user, id) do
    case Vutuv.UUIDv7.with_cast(id, &Repo.get(Config, &1)) do
      %Config{user_id: uid} = config when uid == user.id -> config
      _ -> nil
    end
  end

  defp owned_record(user, record_id) do
    case Vutuv.UUIDv7.with_cast(record_id, &Repo.get(Record, &1)) do
      %Record{user_id: uid} = record when uid == user.id -> record
      _ -> nil
    end
  end

  defp error_text(:disabled), do: gettext("Mirroring is disabled on this installation.")
  defp error_text(:https_only), do: gettext("That address must be an https:// profile URL.")
  defp error_text(:not_a_profile_url), do: gettext("That does not look like a profile address.")
  defp error_text(:not_vutuv), do: gettext("That installation does not run vutuv.")
  defp error_text(:missing_token), do: gettext("Add an API token to sync this mirror.")

  defp error_text(:unauthorized),
    do: gettext("The API token was refused. Check it and try again.")

  defp error_text(:gone), do: gettext("That remote profile no longer exists.")
  defp error_text(_reason), do: gettext("The mirror could not be updated.")
end
