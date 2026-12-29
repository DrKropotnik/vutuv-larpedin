defmodule Vutuv.Repo.Migrations.AllowBlankCustomSectionEntryTitle do
  use Ecto.Migration

  # Custom section entries may omit the title (e.g. a list of organizations
  # under "Professional Affiliations"). The changeset still requires at least
  # one identifying field.
  def change do
    alter table(:custom_section_entries) do
      modify(:title, :string, null: true)
    end
  end
end
