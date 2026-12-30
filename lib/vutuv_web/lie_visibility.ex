defmodule VutuvWeb.LieVisibility do
  @moduledoc """
  Resolves the member's `Vutuv.Prefs` preferences for the exaggeration mark
  (`VutuvWeb.Markdown.Lie`) per surface:

    * **profile prose** — `lie_profile_visibility` (default `"others"`):
      `"shown"` marks the span for everybody, `"others"` marks it for the
      owner and hides it from every visitor (logged-out included), `"hidden"`
      hides it from everybody. Returns `:mark` or `:hide`.
    * **CV downloads** — `lie_in_cv` (default `"shown"`): `"shown"` keeps the
      text in every export with the mark stripped (`:strip`), `"hidden"` drops
      the span and its text (`:hide`).

  Both resolve through `Vutuv.Prefs.get/2`, so an untouched member follows the
  installation default.
  """

  alias Vutuv.Accounts.User
  alias Vutuv.Prefs

  @doc """
  The lie mode for profile prose: `:mark` or `:hide`.

  `owner` is the profile's member, `viewer` the signed-in reader (or `nil` for
  a logged-out visitor).
  """
  @spec profile_mode(User.t() | nil, User.t() | nil) :: :mark | :hide
  def profile_mode(owner, viewer) do
    case Prefs.get(owner, :lie_profile_visibility) do
      "shown" -> :mark
      "hidden" -> :hide
      _others -> if owner?(owner, viewer), do: :mark, else: :hide
    end
  end

  @doc "The lie mode for CV exports: `:strip` or `:hide`."
  @spec cv_mode(User.t() | nil) :: :strip | :hide
  def cv_mode(owner) do
    case Prefs.get(owner, :lie_in_cv) do
      "hidden" -> :hide
      _shown -> :strip
    end
  end

  defp owner?(%User{id: id}, %User{id: id}) when not is_nil(id), do: true
  defp owner?(_owner, _viewer), do: false
end
