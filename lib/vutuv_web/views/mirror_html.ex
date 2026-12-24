defmodule VutuvWeb.MirrorHTML do
  @moduledoc false
  use VutuvWeb, :html

  embed_templates("../templates/mirror/*")

  @doc "A UTC timestamp for the mirror page, or an empty string."
  def fmt(nil), do: ""
  def fmt(%DateTime{} = at), do: Calendar.strftime(at, "%Y-%m-%d %H:%M")
  def fmt(other), do: to_string(other)
end
