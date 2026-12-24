defmodule Vutuv.Settings.InstallationSetting do
  @moduledoc """
  One installation flag row (`Vutuv.Settings`): a key from that module's
  registry and the boolean an admin set at `/admin/settings`. The unique index
  on `key` is the backstop `Vutuv.Settings.put/2` relies on.
  """

  use VutuvWeb, :model

  schema "installation_settings" do
    field(:key, :string)
    field(:value, :boolean)

    timestamps()
  end

  @doc false
  def changeset(setting, attrs) do
    setting
    |> cast(attrs, [:key, :value])
    |> validate_required([:key, :value])
    |> unique_constraint(:key)
  end
end
