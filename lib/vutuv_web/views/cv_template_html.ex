defmodule VutuvWeb.CvTemplateHTML do
  @moduledoc false
  use VutuvWeb, :html

  embed_templates("../templates/cv_template/*")

  @doc "The human name of a template format."
  def format_label("latex"), do: gettext("LaTeX")
  def format_label("html"), do: gettext("HTML")
  def format_label("jsonresume_theme"), do: gettext("JSON Resume theme")
  def format_label(_other), do: gettext("Template")

  @doc """
  The documented placeholder vocabulary shown under the body editor, so a
  member authoring a template knows what they may write (phase 5a).
  """
  def placeholder_help,
    do: """
    {{name}} · {{headline}} · {{email}} · {{phone}} · {{profile_url}} · \
    {{username}} · {{birthdate}} · {{address}}
    {{#work}}{{title}}{{organization}}{{description}}{{start}}{{end}}{{period}}{{/work}}
    {{#educations}}{{school}}{{degree}}{{faculty}}{{field_of_study}}{{description}}{{start}}{{end}}{{period}}{{/educations}}
    {{#skills}}{{name}}{{/skills}} · {{#qualifications}}{{name}}{{issuer}}{{date}}{{url}}{{/qualifications}}
    {{#languages}}{{name}}{{fluency}}{{/languages}} · {{#publications}}{{name}}{{publisher}}{{date}}{{url}}{{summary}}{{/publications}}
    {{#links}}{{label}}{{url}}{{/links}} · {{#social_media}}{{network}}{{handle}}{{url}}{{/social_media}}
    {{#sections}}{{heading}}{{#entries}}{{title}}{{organization}}{{role}}{{period}}{{description}}{{/entries}}{{/sections}}
    """
end
