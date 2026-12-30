defmodule Vutuv.Repo.Migrations.CreateEducationDocuments do
  use Ecto.Migration

  # Phase 6 (todo #8): transcripts / letters of attendance attached to an
  # education entry. Unlike a certificate's single proof document (columns on
  # `qualifications`), an education may carry several, so these are rows (1:N)
  # keyed by their own id. `user_id` is denormalized from the education so the
  # moderation scan and account-deletion cleanup can reach the owner without a
  # join. Owner-only: there is no public consent column and no public route.
  # Additive and N-1 safe.
  def change do
    create table(:education_documents, primary_key: false) do
      add(:id, :binary_id, primary_key: true)

      add(:education_id, references(:educations, on_delete: :delete_all, type: :binary_id),
        null: false
      )

      add(:user_id, references(:users, on_delete: :delete_all, type: :binary_id), null: false)

      # The original client filename, the fingerprint of the stored bytes (the
      # URL names them, so a stale fingerprint 404s), the public copy's content
      # type and size, and the AI image-scan state.
      add(:filename, :string)
      add(:fingerprint, :string)
      add(:content_type, :string)
      add(:size, :bigint)
      add(:moderation, :string)
      add(:position, :integer, null: false, default: 0)

      timestamps()
    end

    create(index(:education_documents, [:education_id, :position]))
    create(index(:education_documents, [:user_id]))
  end
end
