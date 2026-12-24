defmodule Vutuv.CvPreferences do
  @moduledoc """
  The CV builder's remembered selection (phase 4g).

  `VutuvWeb.CVLive` used to keep its include/exclude set only in the socket,
  so a reload — or a second tab — forgot it, and every download link a member
  copied carried whatever they had just clicked. One row per member now holds
  the hidden keys (`Vutuv.CvPreferences`), restored on mount, and the
  builder's reset button clears both.

  The keys are exactly the strings the builder already toggles: identity-field
  names (`"name"`, `"photo"`, …), section keys and entry ids. They are stored
  as given and **validated on read** against the CV the member is looking at
  (`CVLive.allowed_keys/1`), so a stale id from a deleted entry, or a forged
  row, can never hide something the current CV does not offer.

  The size cap mirrors `CVLive`'s `@max_hide_keys` backstop: a CV offers a few
  hundred toggles, so 500 keys is generous headroom and a hard stop against an
  unbounded list.
  """

  use VutuvWeb, :model

  import Ecto.Query

  alias Vutuv.Repo

  @max_keys 500

  schema "cv_preferences" do
    field(:hide_keys, {:array, :string}, default: [])

    belongs_to(:user, Vutuv.Accounts.User)

    timestamps()
  end

  @doc "The number of keys one member may remember."
  def max_keys, do: @max_keys

  @doc """
  The member's remembered hidden keys, `[]` when they have never saved a
  selection. Ordered, so a restored set produces the same download links.
  """
  def hide_keys(%{id: user_id}) do
    case Repo.one(from(p in __MODULE__, where: p.user_id == ^user_id, select: p.hide_keys)) do
      nil -> []
      keys -> sanitize(keys)
    end
  end

  def hide_keys(_), do: []

  @doc """
  Remember `keys` as the member's selection, replacing whatever was stored.

  Ids that are not strings, blank strings and duplicates are dropped, and the
  list is capped at `@max_keys` — the same discipline the socket applies to a
  hand-crafted event.
  """
  def put(%{id: user_id} = _user, keys) when is_list(keys) do
    keys = keys |> sanitize() |> Enum.take(@max_keys)

    %__MODULE__{user_id: user_id}
    |> changeset(%{hide_keys: keys})
    |> Repo.insert(
      on_conflict: [set: [hide_keys: keys, updated_at: now()]],
      conflict_target: :user_id,
      returning: false
    )
  end

  @doc """
  Whether the member has a stored selection at all — the row's existence is
  what the builder's "remember my selection" tick shows, as opposed to a
  selection that happens to be empty.
  """
  def remembering?(%{id: user_id}) do
    Repo.exists?(from(p in __MODULE__, where: p.user_id == ^user_id))
  end

  def remembering?(_), do: false

  @doc "Forget the member's selection (the builder's reset button)."
  def clear(%{id: user_id}) do
    from(p in __MODULE__, where: p.user_id == ^user_id)
    |> Repo.delete_all()
  end

  def clear(_), do: {0, nil}

  defp changeset(pref, attrs) do
    pref
    |> cast(attrs, [:hide_keys])
    |> validate_required([:hide_keys])
    |> validate_length(:hide_keys, max: @max_keys)
  end

  # Strings only, trimmed, no blanks, no duplicates, in a stable order.
  defp sanitize(keys) do
    keys
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp now, do: NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
end
