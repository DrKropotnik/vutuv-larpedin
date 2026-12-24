defmodule VutuvWeb.Admin.CvTemplateHTML do
  @moduledoc false
  use VutuvWeb, :html

  embed_templates("../../templates/admin/cv_template/*")

  def format_label("latex"), do: gettext("LaTeX")
  def format_label("html"), do: gettext("HTML")
  def format_label("jsonresume_theme"), do: gettext("JSON Resume theme")
  def format_label(_other), do: gettext("Template")

  def placeholder_help, do: VutuvWeb.CvTemplateHTML.placeholder_help()
end
