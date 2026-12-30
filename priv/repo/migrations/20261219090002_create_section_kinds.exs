defmodule Vutuv.Repo.Migrations.CreateSectionKinds do
  use Ecto.Migration

  # Phase 4c (todo #5): the CV categories stop being a fixed enum per schema
  # and become per-member rows. `scope` is "work" or "education"; the built-in
  # kinds the member already has are seeded (label NULL = use the localized
  # built-in label), and the member may add their own ("Hobbies"), rename,
  # reorder or hide any of them. Entries keep storing the slug in `kind`, so
  # no existing row is rewritten.
  def change do
    create table(:section_kinds, primary_key: false) do
      add(:id, :binary_id, primary_key: true)
      add(:user_id, references(:users, on_delete: :delete_all, type: :binary_id), null: false)
      add(:scope, :string, null: false)
      add(:slug, :string, null: false)
      add(:label, :string)
      add(:position, :integer, null: false, default: 0)
      add(:built_in, :boolean, null: false, default: false)
      add(:hidden, :boolean, null: false, default: false)

      timestamps()
    end

    create(index(:section_kinds, [:user_id, :scope]))
    create(unique_index(:section_kinds, [:user_id, :scope, :slug]))

    execute("""
    INSERT INTO section_kinds (id, user_id, scope, slug, position, built_in, hidden, inserted_at, updated_at)
    SELECT gen_random_uuid(), u.id, v.scope, v.slug, v.position, true, false, now(), now()
    FROM users u
    CROSS JOIN (VALUES
      ('work', 'employment', 0),
      ('work', 'civil_service', 1),
      ('work', 'self_employed', 2),
      ('work', 'internship', 3),
      ('work', 'volunteer', 4),
      ('work', 'other', 5),
      ('education', 'university', 0),
      ('education', 'apprenticeship', 1),
      ('education', 'school', 2)
    ) AS v(scope, slug, position)
    ON CONFLICT DO NOTHING
    """)
  end
end
