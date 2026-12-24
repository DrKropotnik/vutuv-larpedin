defmodule Vutuv.Repo.Migrations.AddPublicToEducationDocuments do
  use Ecto.Migration

  # Transcripts and letters of attendance can now be published on the member's
  # profile. Private by default, like a qualification's proof document and a
  # published Zeugnis: existing documents become owner-only. `public_consented_at`
  # records when the member explicitly opted a document into public display.
  def change do
    alter table(:education_documents) do
      add(:public?, :boolean, null: false, default: false)
      add(:public_consented_at, :utc_datetime)
    end
  end
end
