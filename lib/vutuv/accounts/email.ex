defmodule Vutuv.Accounts.Email do
  @moduledoc false

  use VutuvWeb, :model
  import Vutuv.ChangesetHelpers, only: [downcase_value: 1, trim_fields: 2]

  schema "emails" do
    field(:value, :string)
    field(:md5sum, :string)
    # Privacy by default (GDPR Art. 25): an address is only shown to others
    # after the owner explicitly opts in (sign-up checkbox / email settings).
    field(:public?, :boolean, default: false)
    # A Work/Personal/Other label, mirroring PhoneNumber.number_type. Defaults
    # to "Other" (the unspecified bucket the registration/backfill assign).
    field(:email_type, :string, default: "Other")
    # Set by a failure DSN (Vutuv.Notifications.Bounces), cleared by a
    # successful login PIN through the address. Never cast from params.
    field(:undeliverable_at, :naive_datetime)
    # The owner's chosen display order. Set programmatically (on create and via
    # the reorder/move actions), never cast from user params. NULLs sort last so
    # legacy rows fall back to creation order until reordered. See Vutuv.Ordering.
    field(:position, :integer)
    # CV visibility (see Vutuv.CvVisibility): `auto_hide?` is the universal
    # "in the CV at all" flag, kept in sync with `cv_member_display` (hidden
    # member mode <=> auto_hide? true). The two display modes choose what a
    # signed-in member vs a logged-out visitor sees on the CV, including the
    # anti-scrape `encoded`/`javascript` obfuscation. Profile visibility stays
    # the separate `public?` flag above.
    field(:auto_hide?, :boolean, default: false)
    field(:cv_member_display, :string, default: "normal")
    field(:cv_anonymous_display, :string, default: "normal")
    belongs_to(:user, Vutuv.Accounts.User)

    timestamps()
  end

  # Private first: most people sign up with their personal address, and the
  # first radio is the one that is preselected.
  @email_types ~w(Personal Work Other)

  @doc "The allowed `email_type` values, in the order the forms list them."
  def email_types, do: @email_types

  @doc "Email addresses in the owner's chosen order (see `Vutuv.Ordering`)."
  def ordered(query \\ __MODULE__), do: Vutuv.Ordering.by_position(query)

  def changeset(model, params \\ %{}) do
    model
    |> cast(params, [:value, :public?, :email_type])
    # A pasted address often carries a space; refusing it as "not a valid
    # address" is wrong when the address is fine.
    |> trim_fields([:value])
    |> validate_required([:value, :email_type])
    |> validate_inclusion(:email_type, @email_types)
    |> downcase_value
    |> validate_format(:value, ~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/,
      message: "must be a valid email address"
    )
    # varchar(255) column and the RFC 5321 254-char address cap: an oversized
    # address must fail as a changeset error, never as a raised Postgres 22001.
    |> validate_length(:value, max: 254)
    |> unique_constraint(:value)
    |> fill_md5sum
  end

  # The address itself is an identity and may only be set through the
  # PIN-verified create/confirm flow, so editing is limited to the public?
  # flag, the Work/Personal/Other label, and the CV-visibility settings
  # (all pure metadata). `cast_cv_fields` keeps `auto_hide?` in sync with the
  # member display mode.
  def update_changeset(model, params \\ %{}) do
    model
    |> cast(params, [:public?, :email_type])
    |> validate_inclusion(:email_type, @email_types)
    |> Vutuv.CvVisibility.cast_cv_fields(params)
  end

  @doc """
  A changeset for the CV-visibility settings alone (the builder's checkbox and
  the anti-scrape display modes), keeping `auto_hide?` in sync with
  `cv_member_display`. The address itself is not touched here — it is an
  identity set only through the PIN-verified flow.
  """
  def cv_changeset(model, params \\ %{}) do
    model |> Vutuv.CvVisibility.cast_cv_fields(params)
  end

  def fill_md5sum(changeset) do
    if value = get_change(changeset, :value) do
      md5sum =
        :crypto.hash(:md5, value)
        |> Base.encode16()
        |> String.downcase()

      put_change(changeset, :md5sum, md5sum)
    else
      changeset
    end
  end

  def can_delete?(id) do
    Vutuv.Repo.one(
      from(u in Vutuv.Accounts.Email, where: u.user_id == ^id, select: count("value"))
    ) > 1
  end
end
