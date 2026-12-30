defmodule VutuvWeb.SectionKindHTML do
  @moduledoc """
  Renders the member's CV-categories manage page (phase 4c,
  `VutuvWeb.SectionKindController`). The templates live in
  `templates/section_kind/`; `group.html.heex` is a partial rendered from the
  index through the `render/2` helper `use VutuvWeb, :html` provides.

  This view module is the piece Phoenix's controller→view convention looks
  for (`SectionKindController` → `SectionKindHTML` for the html format); the
  page crashed with "no index template defined … (the module does not exist)"
  until it existed.
  """
  use VutuvWeb, :html

  embed_templates("../templates/section_kind/*")
end
