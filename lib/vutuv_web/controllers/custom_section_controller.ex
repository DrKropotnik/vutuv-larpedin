defmodule VutuvWeb.CustomSectionController do
  use VutuvWeb, :controller

  alias Vutuv.Profiles.CustomSection
  alias Vutuv.Profiles.CustomSectionEntry
  alias Vutuv.Profiles.CustomSections

  plug(VutuvWeb.Plug.AuthUser)

  # Phase 4e/4f: member-defined profile sections and their entries. Everything
  # lives under /settings (the user-agnostic owner scope); the public profile
  # renders the sections inline, and the API mirrors them.
  def manage(conn, _params) do
    user = conn.assigns[:user]

    render(conn, "manage.html",
      user: user,
      sections: CustomSections.list_for_user(user.id),
      page_title: gettext("Custom sections")
    )
  end

  def new(conn, _params) do
    render(conn, "new.html",
      changeset: CustomSection.changeset(%CustomSection{}),
      page_title: gettext("New section")
    )
  end

  def create(conn, %{"custom_section" => params}) do
    user = conn.assigns[:user]

    case CustomSections.create_section(user.id, params) do
      {:ok, _section} ->
        conn
        |> put_flash(:info, gettext("Section created."))
        |> redirect(to: ~p"/settings/custom_sections")

      {:error, changeset} ->
        render(conn, "new.html", changeset: changeset, page_title: gettext("New section"))
    end
  end

  def edit(conn, %{"id" => id}) do
    section = owned_section!(conn, id)

    render(conn, "edit.html",
      section: section,
      changeset: CustomSection.changeset(section),
      entries: section.entries,
      page_title: section.title
    )
  end

  def update(conn, %{"id" => id, "custom_section" => params}) do
    section = owned_section!(conn, id)

    case CustomSections.update_section(section, params) do
      {:ok, _section} ->
        conn
        |> put_flash(:info, gettext("Section updated."))
        |> redirect(to: ~p"/settings/custom_sections")

      {:error, changeset} ->
        render(conn, "edit.html",
          section: section,
          changeset: changeset,
          entries: section.entries,
          page_title: section.title
        )
    end
  end

  def delete(conn, %{"id" => id}) do
    section = owned_section!(conn, id)
    CustomSections.delete_section(section)

    conn
    |> put_flash(:info, gettext("Section deleted."))
    |> redirect(to: ~p"/settings/custom_sections")
  end

  def move(conn, %{"id" => id, "direction" => direction}) do
    section = owned_section!(conn, id)
    CustomSections.move_section(section, if(direction == "up", do: :up, else: :down))

    conn
    |> redirect(to: ~p"/settings/custom_sections")
  end

  def new_entry(conn, %{"section_id" => section_id}) do
    section = owned_section!(conn, section_id)

    render(conn, "entry_new.html",
      section: section,
      changeset: CustomSectionEntry.changeset(%CustomSectionEntry{}),
      page_title: section.title
    )
  end

  def create_entry(conn, %{"section_id" => section_id, "custom_section_entry" => params}) do
    section = owned_section!(conn, section_id)

    case CustomSections.create_entry(section, params) do
      {:ok, _entry} ->
        conn
        |> put_flash(:info, gettext("Entry added."))
        |> redirect(to: ~p"/settings/custom_sections/#{section.id}/edit")

      {:error, changeset} ->
        render(conn, "entry_new.html",
          section: section,
          changeset: changeset,
          page_title: section.title
        )
    end
  end

  def edit_entry(conn, %{"section_id" => section_id, "id" => id}) do
    section = owned_section!(conn, section_id)
    entry = owned_entry!(conn, section, id)

    render(conn, "entry_edit.html",
      section: section,
      entry: entry,
      changeset: CustomSectionEntry.changeset(entry),
      page_title: entry_label(entry)
    )
  end

  def update_entry(conn, %{
        "section_id" => section_id,
        "id" => id,
        "custom_section_entry" => params
      }) do
    section = owned_section!(conn, section_id)
    entry = owned_entry!(conn, section, id)

    case CustomSections.update_entry(entry, params) do
      {:ok, _entry} ->
        conn
        |> put_flash(:info, gettext("Entry updated."))
        |> redirect(to: ~p"/settings/custom_sections/#{section.id}/edit")

      {:error, changeset} ->
        render(conn, "entry_edit.html",
          section: section,
          entry: entry,
          changeset: changeset,
          page_title: entry_label(entry)
        )
    end
  end

  def delete_entry(conn, %{"section_id" => section_id, "id" => id}) do
    section = owned_section!(conn, section_id)
    entry = owned_entry!(conn, section, id)
    CustomSections.delete_entry(entry)

    conn
    |> put_flash(:info, gettext("Entry deleted."))
    |> redirect(to: ~p"/settings/custom_sections/#{section.id}/edit")
  end

  def move_entry(conn, %{"section_id" => section_id, "id" => id, "direction" => direction}) do
    section = owned_section!(conn, section_id)
    entry = owned_entry!(conn, section, id)
    CustomSections.move_entry(entry, if(direction == "up", do: :up, else: :down))

    conn
    |> redirect(to: ~p"/settings/custom_sections/#{section.id}/edit")
  end

  defp entry_label(entry) do
    entry.title || entry.organization || gettext("Entry")
  end

  defp owned_section!(conn, id) do
    case CustomSections.get_owned(conn.assigns.user.id, id) do
      nil -> raise Ecto.NoResultsError, queryable: CustomSection
      section -> section
    end
  end

  defp owned_entry!(conn, %{id: section_id}, id) do
    case CustomSections.get_entry_owned(conn.assigns.user.id, id) do
      %{section_id: ^section_id} = entry -> entry
      _ -> raise Ecto.NoResultsError, queryable: CustomSectionEntry
    end
  end
end
