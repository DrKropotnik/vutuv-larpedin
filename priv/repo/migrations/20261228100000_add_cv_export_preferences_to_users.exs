defmodule Vutuv.Repo.Migrations.AddCvExportPreferencesToUsers do
  use Ecto.Migration

  # Batch 5: the CV builder's export choices that previously lived only for
  # the socket's life (style, template/theme selections, ignore-auto-hide and
  # the signing opt-out) become persisted member preferences, written only
  # through Vutuv.CvSelection's explicit builder save. Every per-export query
  # parameter still overrides these. All nullable/no-default-false, so an
  # untouched member keeps the historical behaviour exactly.
  def change do
    alter table(:users) do
      add(:cv_style, :string)
      add(:cv_latex_template, :string)
      add(:cv_html_template, :string)
      add(:cv_jsonresume_theme, :string)
      add(:cv_ignore_auto_hide?, :boolean, default: false, null: false)
      add(:cv_sign_pdf?, :boolean, default: true, null: false)
    end
  end
end
