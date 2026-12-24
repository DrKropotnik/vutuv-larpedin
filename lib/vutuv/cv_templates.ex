defmodule Vutuv.CvTemplates do
  @moduledoc """
  Storage and CRUD for CV export templates (phase 5a). A member owns their
  templates; `user_id` NULL rows are installation-wide and visible to every
  member, managed by an admin.
  """

  import Ecto.Query

  alias Vutuv.CvTemplate
  alias Vutuv.Repo
  alias Vutuv.UUIDv7

  @doc "The supported formats."
  def formats, do: CvTemplate.formats()

  @doc "The templates available to `user_id` (their own plus installation-wide)."
  def list_available(user_id, format \\ nil)

  # A logged-out visitor only ever sees the installation-wide templates — and
  # `user_id == nil` must not become an Ecto `== nil` comparison (forbidden).
  def list_available(nil, format) do
    CvTemplate
    |> where([t], is_nil(t.user_id))
    |> maybe_format(format)
    |> order_by([t], asc: t.position, asc: t.inserted_at)
    |> Repo.all()
  end

  def list_available(user_id, format) do
    CvTemplate
    |> where([t], is_nil(t.user_id) or t.user_id == ^user_id)
    |> maybe_format(format)
    |> order_by([t], asc: t.position, asc: t.inserted_at)
    |> Repo.all()
  end

  @doc "Only the member's own templates (the manage page)."
  def list_owned(user_id, format \\ nil) do
    CvTemplate
    |> where([t], t.user_id == ^user_id)
    |> maybe_format(format)
    |> order_by([t], asc: t.position, asc: t.inserted_at)
    |> Repo.all()
  end

  @doc "Only installation-wide templates (the admin page)."
  def list_global(format \\ nil) do
    CvTemplate
    |> where([t], is_nil(t.user_id))
    |> maybe_format(format)
    |> order_by([t], asc: t.position, asc: t.inserted_at)
    |> Repo.all()
  end

  def get(id), do: UUIDv7.with_cast(id, &Repo.get(CvTemplate, &1))

  @doc "A template owned by `user_id` (not an installation-wide one)."
  def get_owned(user_id, id) do
    case UUIDv7.with_cast(id, &Repo.get(CvTemplate, &1)) do
      %CvTemplate{user_id: ^user_id} = template -> template
      _ -> nil
    end
  end

  @doc """
  A template a member may use for an export: their own, or an
  installation-wide one. A foreign member's template is never returned.
  """
  def get_usable(user_id, id) do
    case get(id) do
      %CvTemplate{user_id: nil} = template -> template
      %CvTemplate{user_id: ^user_id} = template -> template
      _ -> nil
    end
  end

  def create(user_id, params) do
    position = next_position(user_id)

    %CvTemplate{user_id: user_id, position: position}
    |> CvTemplate.changeset(params)
    |> Repo.insert()
  end

  def update(%CvTemplate{} = template, params),
    do: template |> CvTemplate.changeset(params) |> Repo.update()

  def delete(%CvTemplate{} = template), do: Repo.delete(template)

  defp maybe_format(query, nil), do: query
  defp maybe_format(query, format), do: where(query, [t], t.format == ^format)

  defp next_position(nil) do
    max =
      CvTemplate
      |> where([t], is_nil(t.user_id))
      |> select([t], max(t.position))
      |> Repo.one()

    (max || -1) + 1
  end

  defp next_position(user_id) do
    max =
      CvTemplate
      |> where([t], t.user_id == ^user_id)
      |> select([t], max(t.position))
      |> Repo.one()

    (max || -1) + 1
  end
end
