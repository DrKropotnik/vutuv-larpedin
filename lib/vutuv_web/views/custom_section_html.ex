defmodule VutuvWeb.CustomSectionHTML do
  @moduledoc """
  Renders the member-defined profile sections and their entries (phase 4e/4f,
  `VutuvWeb.CustomSectionController`): the manage list, the section
  new/edit forms and the entry new/edit forms. `entry_fields.html.heex` is a
  partial shared by the two entry forms, included through the `render/2`
  helper `use VutuvWeb, :html` provides.

  This view module is the piece Phoenix's controller→view convention looks
  for (`CustomSectionController` → `CustomSectionHTML` for the html format);
  the pages crashed with "no template defined … (the module does not exist)"
  until it existed.
  """
  use VutuvWeb, :html

  embed_templates("../templates/custom_section/*")

  @doc """
  The error messages for one changeset field.

  The custom-section forms are written with raw `<input>` fields inside a
  `<.form for={@changeset}>`, so there is no `f` form to hand to the usual
  `error_tag/2`. A changeset carries its errors in `changeset.errors` as
  `{field, {message, opts}}` pairs; this pulls out just the messages for
  `field` so a template can list them with
  `:for={msg <- field_errors(@changeset, :title)}`.
  """
  def field_errors(changeset, field) do
    for {^field, {message, _opts}} <- changeset.errors, do: message
  end
end
