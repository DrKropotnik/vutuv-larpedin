defmodule Vutuv.Repo.Migrations.CreateCustomSections do
  use Ecto.Migration

  # Phase 4e (todo #4 + #5): one generic mechanism for Interests,
  # Extracurriculars and any other member-defined profile section. A section
  # carries a title + order; its entries carry the standard CV entry shape.
  def change do
    create table(:custom_sections, primary_key: false) do
      add(:id, :binary_id, primary_key: true)
      add(:user_id, references(:users, on_delete: :delete_all, type: :binary_id), null: false)
      add(:title, :string, null: false)
      add(:position, :integer, null: false, default: 0)
      add(:built_in, :boolean, null: false, default: false)

      timestamps()
    end

    create(index(:custom_sections, [:user_id, :position]))

    create table(:custom_section_entries, primary_key: false) do
      add(:id, :binary_id, primary_key: true)

      add(:section_id, references(:custom_sections, on_delete: :delete_all, type: :binary_id),
        null: false
      )

      add(:title, :string, null: false)
      add(:organization, :string)
      add(:description, :text)
      add(:start_month, :integer)
      add(:start_year, :integer)
      add(:end_month, :integer)
      add(:end_year, :integer)
      add(:position, :integer, null: false, default: 0)

      timestamps()
    end

    create(index(:custom_section_entries, [:section_id, :position]))
  end
end
