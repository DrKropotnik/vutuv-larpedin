defmodule Vutuv.CvTemplate do
  @moduledoc """
  One export template for the CV (phase 5a): a member-owned or
  installation-scoped document body in one of the supported formats.

    * `"latex"` — a LaTeX document body rendered with
      `VutuvWeb.CV.Template.render/3`.
    * `"html"` — an HTML body rendered with the same placeholder engine.
    * `"jsonresume_theme"` — an HTML theme body rendered over the CV map for
      the JSON Resume HTML download.

  `user_id` nil means an installation-wide template every member may use.
  """

  use VutuvWeb, :model

  @formats ~w(latex html jsonresume_theme)

  schema "cv_templates" do
    field(:format, :string)
    field(:name, :string)
    field(:body, :string)
    field(:position, :integer, default: 0)
    field(:built_in, :boolean, default: false)

    belongs_to(:user, Vutuv.Accounts.User)
    timestamps()
  end

  @doc "The supported template formats."
  def formats, do: @formats

  def changeset(template, params \\ %{}) do
    template
    |> cast(params, [:format, :name, :body, :position])
    |> Vutuv.ChangesetHelpers.trim_fields([:name])
    |> validate_required([:format, :name, :body])
    |> validate_inclusion(:format, @formats)
    |> validate_length(:name, max: 255)
    |> validate_length(:body, max: 200_000)
  end
end
