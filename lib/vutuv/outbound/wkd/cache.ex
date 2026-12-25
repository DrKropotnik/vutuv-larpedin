defmodule Vutuv.Outbound.Wkd.Cache do
  @moduledoc """
  The ETS table behind `Vutuv.Outbound.Wkd`'s lookup cache.

  This GenServer only owns the table — writes go through it (the table is
  `:protected`, so any process may read but only the owner writes), which is
  what makes the entries outlive the process that asked, the same arrangement
  `Vutuv.Prefs.Cache` and `VutuvWeb.Live.MountHandoff` use.

  The whole cache is an optional child (`:wkd_key_cache`, off in the test
  env): `Vutuv.Outbound.Wkd` works without it — it simply re-fetches every
  time, which is the right behaviour for tests that stub different answers
  per case.
  """

  use GenServer

  @table :vutuv_outbound_wkd_cache

  def start_link(_opts) do
    GenServer.start_link(__MODULE__, :ok, name: __MODULE__)
  end

  @doc """
  `{:hit, value}` for an unexpired entry, `:miss` otherwise — including while
  the cache is switched off entirely (the table then does not exist).
  """
  def get(address) do
    case :ets.lookup(@table, address) do
      [{^address, value, expires_at}] ->
        if System.monotonic_time(:millisecond) < expires_at do
          {:hit, value}
        else
          :miss
        end

      [] ->
        :miss
    end
  rescue
    ArgumentError ->
      :miss
  end

  @doc "Stores `value` for `address` for `ttl_ms` milliseconds. No-op without the cache."
  def put(address, value, ttl_ms) do
    expires_at = System.monotonic_time(:millisecond) + ttl_ms
    GenServer.cast(__MODULE__, {:put, {address, value, expires_at}})
  rescue
    # The cache is an optional child; a missing one must never break a send.
    ArgumentError ->
      :ok
  catch
    :exit, _ -> :ok
  end

  @impl true
  def init(:ok) do
    table = :ets.new(@table, [:protected, :named_table, read_concurrency: true])
    {:ok, table}
  end

  @impl true
  def handle_cast({:put, entry}, table) do
    :ets.insert(table, entry)
    {:noreply, table}
  end
end
