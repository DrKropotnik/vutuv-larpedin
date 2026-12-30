defmodule VutuvWeb.Admin.CvTemplateController do
  @moduledoc """
  The installation's export templates (phase 5a): `user_id` NULL rows every
  member may apply on their CV downloads. Members manage their own at
  `/settings/cv_templates`; this is the operator's side of the same table.
  """

  use VutuvWeb, :controller

  alias Vutuv.CvTemplate
  alias Vutuv.CvTemplates
  alias VutuvWeb.ControllerHelpers

  @max_body_bytes 200_000

  def index(conn, _params) do
    render(conn, "index.html",
      templates: CvTemplates.list_global(),
      formats: CvTemplate.formats(),
      page_title: gettext("Installation templates")
    )
  end

  def new(conn, _params) do
    render(conn, "new.html",
      changeset: CvTemplate.changeset(%CvTemplate{}),
      formats: CvTemplate.formats(),
      page_title: gettext("New installation template")
    )
  end

  def create(conn, params) do
    case CvTemplates.create(nil, template_params(params)) do
      {:ok, _template} ->
        conn
        |> put_flash(:info, gettext("Template created."))
        |> redirect(to: ~p"/admin/cv_templates")

      {:error, changeset} ->
        conn
        |> put_status(:unprocessable_entity)
        |> render("new.html",
          changeset: changeset,
          formats: CvTemplate.formats(),
          page_title: gettext("New installation template")
        )
    end
  end

  def edit(conn, %{"id" => id}) do
    case owned(id) do
      nil ->
        ControllerHelpers.render_error(conn, 404)

      template ->
        render(conn, "edit.html",
          template: template,
          changeset: CvTemplate.changeset(template),
          formats: CvTemplate.formats(),
          page_title: template.name
        )
    end
  end

  def update(conn, %{"id" => id} = params) do
    case owned(id) do
      nil ->
        ControllerHelpers.render_error(conn, 404)

      template ->
        case CvTemplates.update(template, template_params(params)) do
          {:ok, _template} ->
            conn
            |> put_flash(:info, gettext("Template saved."))
            |> redirect(to: ~p"/admin/cv_templates")

          {:error, changeset} ->
            conn
            |> put_status(:unprocessable_entity)
            |> render("edit.html",
              template: template,
              changeset: changeset,
              formats: CvTemplate.formats(),
              page_title: template.name
            )
        end
    end
  end

  def delete(conn, %{"id" => id}) do
    case owned(id) do
      nil ->
        ControllerHelpers.render_error(conn, 404)

      template ->
        {:ok, _template} = CvTemplates.delete(template)

        conn
        |> put_flash(:info, gettext("Template deleted."))
        |> redirect(to: ~p"/admin/cv_templates")
    end
  end

  # An installation template is one whose user_id is NULL; a member-owned id
  # answered here would be a foreign row, so it 404s like an unknown one.
  defp owned(id) do
    case CvTemplates.get(id) do
      %CvTemplate{user_id: nil} = template -> template
      _ -> nil
    end
  end

  defp template_params(params) do
    template_params = Map.get(params, "cv_template", %{})
    file = Map.get(params, "file")

    if match?(%Plug.Upload{}, file) do
      body =
        file.path
        |> File.read()
        |> case do
          {:ok, body} -> String.slice(body, 0, @max_body_bytes + 1)
          _ -> ""
        end

      name =
        case template_params["name"] do
          name when is_binary(name) and name != "" ->
            name

          _ ->
            file.filename |> to_string() |> Path.basename(".tex")
        end

      Map.merge(template_params, %{"body" => body, "name" => name})
    else
      template_params
    end
  end
end
