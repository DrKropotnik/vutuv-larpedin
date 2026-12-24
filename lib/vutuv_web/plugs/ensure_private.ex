defmodule VutuvWeb.Plug.EnsurePrivate do
  @moduledoc """
  The instance-level privacy gate — `profiles_private` in `Vutuv.Settings`,
  toggled by an admin at `/admin/settings`: while it is on, the slug-routed
  member surfaces answer **403** to a visitor who is not logged in, with the
  withheld-profile page plus a members-only hint and the login link.

  What stays open, by the decision that set this flag up:

    * the CV builder, print view and file downloads (`/:slug/cv…`) — the
      allowlist's "api for e.g. html cv";
    * `/api/2.0` — it never runs through this pipeline (bearer tokens
      authenticate it);
    * ActivityPub dereferences — they carry
      `Accept: application/activity+json` (`FediverseController.ap_request?/1`)
      and pass, or the servers following these profiles would start failing on
      every object fetch. The actor/WebFinger endpoints live in their own
      scope and were never behind this gate;
    * writes keep their own authorization: `POST /:slug/fediverse/follow` is
      anonymous by design ("follow from your own server"), and every other
      member write already requires login in its controller.

  Order: it runs **after** `EnsureActivated`, so an account withheld for its
  own reasons keeps that reason's honest status (404/403/410) instead of being
  masked by the instance-level one. The hint it renders is the same for every
  profile, so it reveals nothing about any particular account.
  """

  alias Vutuv.Settings
  alias VutuvWeb.ControllerHelpers
  alias VutuvWeb.FediverseController

  def init(opts), do: opts

  def call(conn, _opts) do
    cond do
      conn.assigns[:current_user] ->
        conn

      conn.method not in ~w(GET HEAD) ->
        conn

      FediverseController.ap_request?(conn) ->
        conn

      not Settings.profiles_private?() ->
        conn

      cv_export?(conn.path_info) ->
        conn

      true ->
        # `private?:` (not `private:`) — the keyword key must be the atom
        # `:"private?"` the withheld card's `@private?` check reads; a plain
        # `private: true` would arrive as `:private` and silently drop the hint.
        ControllerHelpers.render_withheld_profile(conn, 403, private?: true)
    end
  end

  # The CV routes are the one slug-routed family the allowlist keeps public:
  # `/:slug/cv`, `/:slug/cv/print`, `/:slug/cv/download/:format` — "cv" is
  # always the second segment, and no other member sub-route uses that word.
  # The plug tests pin the boundary both ways.
  defp cv_export?(path_info), do: Enum.at(path_info, 1) == "cv"
end
