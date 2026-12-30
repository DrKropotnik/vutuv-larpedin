defmodule VutuvWeb.ApiV2.CustomSectionController do
  @moduledoc """
  Member-defined profile sections (phase 4e) over `/api/2.0`: the read mirrors
  the public profile doc's `custom_sections` list, and the writes let the
  authorized member manage sections and their entries through the same
  changesets the HTML editor uses.
  """

  use VutuvWeb, :controller

  alias Vutuv.Profiles.CustomSections
  alias VutuvWeb.AgentDocs
  alias VutuvWeb.AgentDocs.SectionDocs
  alias VutuvWeb.ApiV2
  alias VutuvWeb.ApiV2.Problem

  def index(conn, %{"slug" => slug}) do
    ApiV2.with_visible_user(conn, slug, fn user ->
      doc =
        AgentDocs.doc_meta("custom_sections", "/#{user.username}/custom_sections",
          noindex: true,
          noai: true
        )
        |> Map.merge(%{
          user: AgentDocs.person_ref(user),
          sections:
            user.id
            |> CustomSections.list_for_user()
            |> Enum.map(&SectionDocs.custom_section_entry/1)
        })

      ApiV2.send_json(conn, doc)
    end)
  end

  def create(conn, params) do
    user = conn.assigns.current_user

    case CustomSections.create_section(user.id, section_params(params)) do
      {:ok, section} ->
        section = CustomSections.get_owned(user.id, section.id)
        ApiV2.send_json(conn, SectionDocs.custom_section_entry(section), 201)

      {:error, changeset} ->
        Problem.validation_failed(conn, changeset)
    end
  end

  def update(conn, %{"id" => id} = params) do
    user = conn.assigns.current_user

    with %{} = section <- CustomSections.get_owned(user.id, id),
         {:ok, section} <-
           CustomSections.update_section(section, section_params(params)) do
      ApiV2.send_json(conn, SectionDocs.custom_section_entry(section))
    else
      nil -> Problem.not_found(conn)
      {:error, changeset} -> Problem.validation_failed(conn, changeset)
    end
  end

  def delete(conn, %{"id" => id}) do
    user = conn.assigns.current_user

    case CustomSections.get_owned(user.id, id) do
      nil ->
        Problem.not_found(conn)

      section ->
        CustomSections.delete_section(section)
        send_resp(conn, 204, "")
    end
  end

  def create_entry(conn, %{"section_id" => section_id} = params) do
    user = conn.assigns.current_user

    case CustomSections.get_owned(user.id, section_id) do
      nil ->
        Problem.not_found(conn)

      section ->
        case CustomSections.create_entry(section, entry_params(params)) do
          {:ok, entry} ->
            ApiV2.send_json(conn, SectionDocs.custom_entry(entry), 201)

          {:error, changeset} ->
            Problem.validation_failed(conn, changeset)
        end
    end
  end

  def update_entry(conn, %{"section_id" => section_id, "id" => id} = params) do
    user = conn.assigns.current_user

    with %{} = section <- CustomSections.get_owned(user.id, section_id),
         %{} = entry <- CustomSections.get_entry_owned(user.id, id),
         true <- entry.section_id == section.id,
         {:ok, entry} <- CustomSections.update_entry(entry, entry_params(params)) do
      ApiV2.send_json(conn, SectionDocs.custom_entry(entry))
    else
      nil -> Problem.not_found(conn)
      false -> Problem.not_found(conn)
      {:error, changeset} -> Problem.validation_failed(conn, changeset)
    end
  end

  def delete_entry(conn, %{"section_id" => section_id, "id" => id}) do
    user = conn.assigns.current_user

    with %{} = section <- CustomSections.get_owned(user.id, section_id),
         %{} = entry <- CustomSections.get_entry_owned(user.id, id),
         true <- entry.section_id == section.id do
      CustomSections.delete_entry(entry)
      send_resp(conn, 204, "")
    else
      _ -> Problem.not_found(conn)
    end
  end

  defp section_params(%{"custom_section" => params}) when is_map(params), do: params

  defp section_params(params),
    do:
      Map.take(params, [
        "title",
        "listing_mode",
        "show_title",
        "show_organization",
        "show_period",
        "show_description"
      ])

  defp entry_params(%{"custom_section_entry" => params}) when is_map(params), do: params

  defp entry_params(params),
    do:
      Map.take(
        params,
        ~w(title organization description start_month start_year end_month end_year)
      )
end
