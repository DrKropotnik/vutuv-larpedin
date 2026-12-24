defmodule Vutuv.Repo.Migrations.AddCvVisibility do
  use Ecto.Migration

  # CV show/hide "sinks to individual item settings": every item the CV builder
  # can toggle carries its own `auto_hide?`, and the builder writes it on an
  # explicit save instead of a separate remembered hide-key list. The five entry
  # tables already got `auto_hide?` in 20261219090005; this extends it to the
  # remaining items, gives emails/phone numbers a per-audience display mode for
  # anti-scraping, and persists the user-level identity fields.
  #
  # `auto_hide?` stays the single "is this in the CV at all" flag. For emails and
  # phone numbers it is kept in sync with `cv_member_display`: hidden member
  # display ⇔ `auto_hide?` true, any visible mode (normal/encoded/javascript)
  # ⇔ `auto_hide?` false.
  @auto_hide_tables ~w(
                        emails
                        phone_numbers
                        addresses
                        urls
                        user_tags
                        languages
                        social_media_accounts
                      )a
  @display_tables ~w(emails phone_numbers)a

  def up do
    for table <- @auto_hide_tables do
      alter table(table) do
        add(:auto_hide?, :boolean, default: false, null: false)
      end
    end

    for table <- @display_tables do
      alter table(table) do
        add(:cv_member_display, :string, default: "normal", null: false)
        add(:cv_anonymous_display, :string, default: "normal", null: false)
      end
    end

    # Identity fields that live on the user rather than on their own row.
    alter table(:users) do
      add(:auto_hide_name?, :boolean, default: false, null: false)
      add(:auto_hide_photo?, :boolean, default: false, null: false)
      add(:auto_hide_headline?, :boolean, default: false, null: false)
      add(:auto_hide_birthdate?, :boolean, default: false, null: false)
    end
  end

  def down do
    alter table(:users) do
      remove(:auto_hide_name?)
      remove(:auto_hide_photo?)
      remove(:auto_hide_headline?)
      remove(:auto_hide_birthdate?)
    end

    for table <- @display_tables do
      alter table(table) do
        remove(:cv_member_display)
        remove(:cv_anonymous_display)
      end
    end

    for table <- @auto_hide_tables do
      alter table(table) do
        remove(:auto_hide?)
      end
    end
  end
end
