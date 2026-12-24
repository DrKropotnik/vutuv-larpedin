defmodule VutuvWeb.SectionKindController do
  use VutuvWeb, :controller

  alias Vutuv.Profiles.SectionKinds
  alias VutuvWeb.ControllerHelpers

  plug(VutuvWeb.Plug.AuthUser)

  # Phase 4c: the member's CV categories — add a custom kind, rename, reorder,
  # hide/show, delete (custom only). Built-ins can be hidden or renamed but
  # never deleted, so an old entry never loses its category outright.
  def index(conn, _params) do
    user = conn.assigns[:user]
    SectionKinds.ensure_defaults(user.id, "work")
    SectionKinds.ensure_defaults(user.id, "education")

    render(conn, "index.html",
      user: user,
      work_kinds: SectionKinds.ordered(user.id, "work"),
      education_kinds: SectionKinds.ordered(user.id, "education"),
      page_title: gettext("CV categories")
    )
  end

  def create(conn, %{"scope" => scope, "label" => label}) do
    user = conn.assigns[:user]

    case SectionKinds.create(user.id, scope, label) do
      {:ok, _kind} ->
        conn
        |> put_flash(:info, gettext("Category added."))
        |> redirect(to: ~p"/settings/section_kinds")

      {:error, _} ->
        conn
        |> put_flash(:error, gettext("That category could not be added."))
        |> redirect(to: ~p"/settings/section_kinds")
    end
  end

  def update(conn, %{"id" => id, "label" => label}) do
    kind = ControllerHelpers.get_owned!(conn, :section_kinds, id)

    case SectionKinds.update(kind, %{label: label}) do
      {:ok, _} ->
        conn
        |> put_flash(:info, gettext("Category renamed."))
        |> redirect(to: ~p"/settings/section_kinds")

      {:error, _} ->
        conn
        |> put_flash(:error, gettext("That category could not be renamed."))
        |> redirect(to: ~p"/settings/section_kinds")
    end
  end

  def toggle(conn, %{"id" => id}) do
    kind = ControllerHelpers.get_owned!(conn, :section_kinds, id)
    {:ok, _} = SectionKinds.toggle_hidden(kind)

    conn
    |> put_flash(:info, gettext("Category updated."))
    |> redirect(to: ~p"/settings/section_kinds")
  end

  def move(conn, %{"id" => id, "direction" => direction}) do
    kind = ControllerHelpers.get_owned!(conn, :section_kinds, id)
    SectionKinds.move(kind, direction_atom(direction))

    conn
    |> redirect(to: ~p"/settings/section_kinds")
  end

  def delete(conn, %{"id" => id}) do
    kind = ControllerHelpers.get_owned!(conn, :section_kinds, id)

    case SectionKinds.delete(kind) do
      {:ok, _} ->
        conn
        |> put_flash(:info, gettext("Category deleted."))
        |> redirect(to: ~p"/settings/section_kinds")

      {:error, :built_in} ->
        conn
        |> put_flash(:error, gettext("Built-in categories can only be hidden."))
        |> redirect(to: ~p"/settings/section_kinds")
    end
  end

  defp direction_atom("up"), do: :up
  defp direction_atom(_), do: :down
end
