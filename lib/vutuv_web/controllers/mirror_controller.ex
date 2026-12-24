defmodule VutuvWeb.MirrorController do
  @moduledoc """
  The member's mirror management page (phase 3): track a remote vutuv profile,
  press "Sync now", resolve diverged records, stop/resume/delete a mirror.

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

  def sync(conn, %{"id" => id}) do
    user = conn.assigns[:user]

    case owned_config(user, id) do
      nil ->
        ControllerHelpers.render_error(conn, 404)

      config ->
        case Sync.run(config, force: true) do
          {:ok, summary} ->
            conn
            |> put_flash(:info, sync_text(summary))
            |> redirect(to: ~p"/settings/mirrors")

          {:error, :cooldown} ->
            conn
            |> put_flash(:error, gettext("Please wait a few minutes between syncs."))
            |> redirect(to: ~p"/settings/mirrors")

          {:error, reason} ->
            Mirror.mark_failed(config, reason)

            conn
            |> put_flash(:error, error_text(reason))
            |> redirect(to: ~p"/settings/mirrors")
        end
    end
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

  defp sync_text(summary) do
    gettext("%{created} created, %{updated} updated, %{removed} removed.",
      created: total(summary, :created),
      updated: total(summary, :updated),
      removed: total(summary, :removed)
    )
  end

  defp total(summary, key) do
    summary
    |> Map.values()
    |> Enum.flat_map(fn
      %{} = map -> [Map.get(map, key, 0)]
      _ -> []
    end)
    |> Enum.sum()
  end
end
