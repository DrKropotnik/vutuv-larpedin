defmodule Vutuv.Profiles.SectionKinds do
  @moduledoc """
  Per-member CV categories (phase 4c).

  Built-in categories seed from the former fixed enums; a member may add
  their own, rename (label), reorder (position) or hide any of them. Entries
  keep storing the slug in `kind`, so this context is the only seam the
  changesets, the grouping and the renderers ask.
  """

  import Ecto.Query

  alias Vutuv.Profiles.SectionKind
  alias Vutuv.Repo

  @builtins %{
    "work" => ~w(employment civil_service self_employed internship volunteer other),
    "education" => ~w(university apprenticeship school)
  }

  @doc "The built-in slugs for a scope, in their shipped display order."
  def builtin_slugs(scope), do: Map.get(@builtins, scope, [])

  @doc """
  The member's categories for `scope` in display order (including hidden
  ones). A member with no rows yet gets the built-in defaults in memory; the
  migration backfills existing members and `ensure_defaults/2` materializes
  them before any write.
  """
  def ordered(user_id, scope) do
    rows =
      from(k in SectionKind,
        where: k.user_id == ^user_id and k.scope == ^scope,
        order_by: [asc: k.position, asc: k.slug]
      )
      |> Repo.all()

    case rows do
      [] ->
        default_structs(user_id, scope)

      rows ->
        existing = MapSet.new(rows, & &1.slug)

        missing =
          scope
          |> builtin_slugs()
          |> Enum.with_index()
          |> Enum.reject(fn {slug, _} -> MapSet.member?(existing, slug) end)
          |> Enum.map(fn {slug, idx} ->
            %SectionKind{
              user_id: user_id,
              scope: scope,
              slug: slug,
              position: idx,
              built_in: true,
              hidden: false
            }
          end)

        Enum.sort_by(rows ++ missing, &{&1.position, &1.slug})
    end
  end

  @doc "The member's visible categories, in display order."
  def visible(user_id, scope), do: Enum.reject(ordered(user_id, scope), & &1.hidden)

  @doc "Visible slugs in display order — what grouping walks."
  def ordered_slugs(user_id, scope) when is_binary(user_id) do
    visible(user_id, scope) |> Enum.map(& &1.slug)
  end

  def ordered_slugs(_user_id, scope), do: builtin_slugs(scope)

  @doc "Map of slug => stored label (nil for built-ins that keep their default)."
  def label_map(user_id, scope) do
    case Repo.all(
           from(k in SectionKind,
             where: k.user_id == ^user_id and k.scope == ^scope,
             select: {k.slug, k.label}
           )
         ) do
      [] -> %{}
      pairs -> Map.new(pairs)
    end
  end

  @doc "The stored custom label for a slug, or nil when the built-in label applies."
  def stored_label(nil, _scope, _slug), do: nil

  def stored_label(user_id, scope, slug) when is_binary(user_id) and is_binary(slug) do
    Repo.one(
      from(k in SectionKind,
        where: k.user_id == ^user_id and k.scope == ^scope and k.slug == ^slug,
        select: k.label
      )
    )
  end

  def stored_label(_user_id, _scope, _slug), do: nil

  @doc "Whether `slug` is a legal category for this member: a built-in or their own."
  def known?(user_id, scope, slug) when is_binary(slug) do
    slug in builtin_slugs(scope) or
      (is_binary(user_id) and
         Repo.exists?(
           from(k in SectionKind,
             where: k.user_id == ^user_id and k.scope == ^scope and k.slug == ^slug
           )
         ))
  end

  def known?(_user_id, _scope, _slug), do: false

  @doc "Materialize the built-in categories for a member that has none yet."
  def ensure_defaults(user_id, scope) do
    existing =
      from(k in SectionKind, where: k.user_id == ^user_id and k.scope == ^scope, select: k.slug)
      |> Repo.all()
      |> MapSet.new()

    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    rows =
      for {slug, idx} <- Enum.with_index(builtin_slugs(scope)),
          not MapSet.member?(existing, slug) do
        %{
          id: Ecto.UUID.generate(),
          user_id: user_id,
          scope: scope,
          slug: slug,
          label: nil,
          position: idx,
          built_in: true,
          hidden: false,
          inserted_at: now,
          updated_at: now
        }
      end

    if rows != [], do: Repo.insert_all(SectionKind, rows, on_conflict: :nothing)
    :ok
  end

  @doc "Add a member-defined category (slug derived from the label, unique per member/scope)."
  def create(user_id, scope, label) when scope in ~w(work education) do
    ensure_defaults(user_id, scope)
    label = String.trim(to_string(label || ""))

    if label == "" do
      {:error, :blank}
    else
      slug = unique_slug(user_id, scope, slugify(label))

      changeset =
        SectionKind.create_changeset(
          %SectionKind{
            user_id: user_id,
            built_in: false,
            position: next_position(user_id, scope)
          },
          %{scope: scope, slug: slug, label: label}
        )

      Repo.insert(changeset)
    end
  end

  def create(_user_id, _scope, _label), do: {:error, :invalid_scope}

  @doc "Rename or hide/unhide a category. Built-ins may also be renamed/hidden."
  def update(%SectionKind{id: nil} = kind, params) do
    ensure_defaults(kind.user_id, kind.scope)

    row =
      Repo.one!(
        from(k in SectionKind,
          where: k.user_id == ^kind.user_id and k.scope == ^kind.scope and k.slug == ^kind.slug
        )
      )

    __MODULE__.update(row, params)
  end

  def update(%SectionKind{} = kind, params) do
    kind |> SectionKind.changeset(params) |> Repo.update()
  end

  @doc "Show/hide a category."
  def toggle_hidden(%SectionKind{} = kind) do
    __MODULE__.update(kind, %{hidden: not kind.hidden})
  end

  @doc "Move a category one slot up (`:up`) or down (`:down`) among the member's rows."
  def move(%SectionKind{} = kind, direction) when direction in [:up, :down] do
    ensure_defaults(kind.user_id, kind.scope)

    rows = ordered(kind.user_id, kind.scope)

    kind =
      if kind.id, do: kind, else: Enum.find(rows, &(&1.slug == kind.slug))

    index = Enum.find_index(rows, &(&1.id == kind.id))
    target = if direction == :up, do: index - 1, else: index + 1

    if index && target >= 0 && target < length(rows) do
      {a, b} = {Enum.at(rows, index), Enum.at(rows, target)}
      now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

      swap(a, b, index, target, now)

      :ok
    else
      :ok
    end
  end

  def move(_kind, _direction), do: :error

  # The two positions exchanged, in one transaction: a half-applied swap would
  # leave two categories claiming the same slot.
  defp swap(a, b, index, target, now) do
    Repo.transaction(fn ->
      for {row, pos} <- [{a, target}, {b, index}] do
        Repo.update_all(
          from(k in SectionKind, where: k.id == ^row.id),
          set: [position: pos, updated_at: now]
        )
      end
    end)
  end

  @doc "Delete a member-defined category. Built-ins can only be hidden."
  def delete(%SectionKind{built_in: false} = kind), do: Repo.delete(kind)
  def delete(%SectionKind{}), do: {:error, :built_in}

  # --- helpers -------------------------------------------------------------

  defp default_structs(user_id, scope) do
    scope
    |> builtin_slugs()
    |> Enum.with_index()
    |> Enum.map(fn {slug, idx} ->
      %SectionKind{
        user_id: user_id,
        scope: scope,
        slug: slug,
        position: idx,
        built_in: true,
        hidden: false
      }
    end)
  end

  defp next_position(user_id, scope) do
    ordered(user_id, scope)
    |> Enum.map(& &1.position)
    |> Enum.max(fn -> -1 end)
    |> Kernel.+(1)
  end

  defp unique_slug(user_id, scope, base) do
    taken =
      from(k in SectionKind,
        where: k.user_id == ^user_id and k.scope == ^scope,
        select: k.slug
      )
      |> Repo.all()

    taken = MapSet.new(taken)

    candidate =
      Stream.iterate(1, &(&1 + 1))
      |> Stream.map(fn
        1 -> base
        n -> "#{base}-#{n}"
      end)
      |> Enum.find(fn slug -> not MapSet.member?(taken, slug) end)

    candidate
  end

  @doc false
  def slugify(label) do
    slug =
      label
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/u, "-")
      |> String.trim("-")

    if slug == "", do: "category", else: slug
  end
end
