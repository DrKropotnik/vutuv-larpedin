defmodule Vutuv.CvPreferencesTest do
  @moduledoc """
  Phase 4g: the CV builder's remembered selection. One row per member, a bounded
  list of hide keys, and nothing a stranger can write.
  """
  use Vutuv.DataCase, async: true

  import Vutuv.Factory

  alias Vutuv.CvPreferences

  setup do
    %{user: insert(:user)}
  end

  test "a member who never saved has no selection", %{user: user} do
    assert CvPreferences.hide_keys(user) == []
    refute CvPreferences.remembering?(user)
  end

  test "put/2 stores the keys, sorted and deduplicated", %{user: user} do
    assert {:ok, _} = CvPreferences.put(user, ["c", "a", "a", "b"])

    assert CvPreferences.hide_keys(user) == ["a", "b", "c"]
    assert CvPreferences.remembering?(user)
  end

  test "put/2 drops blanks, non-strings and whitespace", %{user: user} do
    assert {:ok, _} = CvPreferences.put(user, [" a ", "", nil, 42, "b"])

    assert CvPreferences.hide_keys(user) == ["a", "b"]
  end

  test "put/2 replaces rather than stacks", %{user: user} do
    {:ok, _} = CvPreferences.put(user, ["a", "b"])
    {:ok, _} = CvPreferences.put(user, ["c"])

    assert CvPreferences.hide_keys(user) == ["c"]
  end

  test "the list is capped at the builder's backstop", %{user: user} do
    keys = for index <- 1..(CvPreferences.max_keys() + 100), do: "key-#{index}"

    assert {:ok, _} = CvPreferences.put(user, keys)

    stored = CvPreferences.hide_keys(user)
    assert length(stored) == CvPreferences.max_keys()
    assert stored == Enum.sort(stored)
  end

  test "clear/2 forgets the selection", %{user: user} do
    {:ok, _} = CvPreferences.put(user, ["a"])
    {count, _} = CvPreferences.clear(user)

    assert count == 1
    assert CvPreferences.hide_keys(user) == []
    refute CvPreferences.remembering?(user)
  end

  test "clear/2 on a member with no row is harmless", %{user: user} do
    assert {0, _} = CvPreferences.clear(user)
  end

  test "a non-user is answered with the empty selection, never a crash" do
    assert CvPreferences.hide_keys(nil) == []
    refute CvPreferences.remembering?(nil)
    assert {0, _} = CvPreferences.clear(nil)
  end

  test "members keep their own row", %{user: user} do
    other = insert(:user)
    {:ok, _} = CvPreferences.put(user, ["mine"])
    {:ok, _} = CvPreferences.put(other, ["theirs"])

    assert CvPreferences.hide_keys(user) == ["mine"]
    assert CvPreferences.hide_keys(other) == ["theirs"]
  end
end
