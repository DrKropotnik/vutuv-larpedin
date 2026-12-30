defmodule VutuvWeb.CvTemplateController do
  @moduledoc """
  The member's export templates (phase 5a): a LaTeX/HTML/JSON Resume theme
  body they author or import (paste or file upload), edited in the browser and
  applied through the CV download links (`?template=`). Installation-wide
  templates are managed at `/admin/cv_templates`; a member only ever sees and
  edits their own.
  """

  use VutuvWeb, :controller

  alias Vutuv.CvTemplate
  alias Vutuv.CvTemplates
  alias VutuvWeb.ControllerHelpers

  plug(VutuvWeb.Plug.AuthUser)

  @max_body_bytes 200_000

  def index(conn, _params) do
    user = conn.assigns[:user]

    render(conn, "index.html",
      user: user,
      templates: CvTemplates.list_owned(user.id),
      formats: CvTemplate.formats(),
      page_title: gettext("Export templates")
    )
  end

  def new(conn, _params) do
    changeset = CvTemplate.changeset(%CvTemplate{})

    render(conn, "new.html",
      user: conn.assigns[:user],
      changeset: changeset,
      formats: CvTemplate.formats(),
      page_title: gettext("New export template")
    )
  end

  def create(conn, params) do
    user = conn.assigns[:user]
    template_params = template_params(params)

    case CvTemplates.create(user.id, template_params) do
      {:ok, _template} ->
        conn
        |> put_flash(:info, gettext("Template created."))
        |> redirect(to: ~p"/settings/cv_templates")

      {:error, changeset} ->
        conn
        |> put_status(:unprocessable_entity)
        |> render("new.html",
          user: user,
          changeset: changeset,
          formats: CvTemplate.formats(),
          page_title: gettext("New export template")
        )
    end
  end

  def edit(conn, %{"id" => id}) do
    case owned(conn, id) do
      nil ->
        ControllerHelpers.render_error(conn, 404)

      template ->
        render(conn, "edit.html",
          user: conn.assigns[:user],
          template: template,
          changeset: CvTemplate.changeset(template),
          formats: CvTemplate.formats(),
          page_title: template.name
        )
    end
  end

  def update(conn, %{"id" => id} = params) do
    case owned(conn, id) do
      nil ->
        ControllerHelpers.render_error(conn, 404)

      template ->
        case CvTemplates.update(template, template_params(params)) do
          {:ok, _template} ->
            conn
            |> put_flash(:info, gettext("Template saved."))
            |> redirect(to: ~p"/settings/cv_templates")

          {:error, changeset} ->
            conn
            |> put_status(:unprocessable_entity)
            |> render("edit.html",
              user: conn.assigns[:user],
              template: template,
              changeset: changeset,
              formats: CvTemplate.formats(),
              page_title: template.name
            )
        end
    end
  end

  def delete(conn, %{"id" => id}) do
    case owned(conn, id) do
      nil ->
        ControllerHelpers.render_error(conn, 404)

      template ->
        {:ok, _template} = CvTemplates.delete(template)

        conn
        |> put_flash(:info, gettext("Template deleted."))
        |> redirect(to: ~p"/settings/cv_templates")
    end
  end

  defp owned(conn, id) do
    CvTemplates.get_owned(conn.assigns[:user].id, id)
  end

  # The form params, with an uploaded file folded into `body` (and its name
  # used when the member left the name field blank). The body cap lives in the
  # changeset; the read is capped here so a huge upload never lands in memory.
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
