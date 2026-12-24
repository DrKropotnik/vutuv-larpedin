defmodule Vutuv.Repo.Migrations.CreateCvTemplates do
  use Ecto.Migration

  # Phase 5a: member-authored (or installation-scoped, user_id NULL) CV export
  # templates. `format` picks the renderer: "latex", "html" or
  # "jsonresume_theme". Additive and N-1 safe.
  def change do
    create table(:cv_templates, primary_key: false) do
      add(:id, :binary_id, primary_key: true)
      add(:user_id, references(:users, on_delete: :delete_all, type: :binary_id))
      add(:format, :string, null: false)
      add(:name, :string, null: false)
      add(:body, :text, null: false)
      add(:position, :integer, null: false, default: 0)
      add(:built_in, :boolean, null: false, default: false)

      timestamps()
    end

    create(index(:cv_templates, [:user_id, :format, :position]))
    create(index(:cv_templates, [:format, :position]))
  end
end
