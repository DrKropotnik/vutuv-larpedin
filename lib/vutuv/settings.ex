defmodule Vutuv.Settings do
  @moduledoc """
  The installation's own flags — what an operator toggles at `/admin/settings`,
  not what a member personalises (that is `Vutuv.Prefs`). One row per flag in
  `installation_settings`; a missing row falls back to the installation's
  default — the shipped value, or one pinned through
  `config :vutuv, :installation_setting_defaults` — so a private installation
  can keep its privacy even with an empty table.

  The flags:

    * `registration_requires_approval` — new registrations wait for an admin
      to approve them at `/admin/users` before their profile is visible to
      anybody but the owner and admins;
    * `profiles_private` — profiles and every other slug-routed member surface
      are hidden from visitors who are not logged in. The decided allowlist
      stays open to everyone: the API (`/api/2.0`, which never runs through
      the web gate anyway) and the CV exports (`/:slug/cv…`);
    * `directory_private` — the member directory (`/system/members`, its letter
      pages and the live search) is hidden from visitors who are not logged in,
      the directory-wide sibling of `profiles_private`;
    * `mirroring_enabled` — members may mirror another installation's profile
      here (phase 3); off stops detection, tracking and every sync;
    * `online_profile_translation` — online translation services (DeepL,
      Google, …) may be used to suggest translations of members' profile
      content (phase 9). Off by default: the service would read profile text
      and send it to a third party. Members' own consent pref
      (`:profile_translation_online?`) must agree on top of this flag, and
      suggestions stay drafts the member accepts;
    * `wkd_email_encryption` — outbound mail is encrypted to the OpenPGP
      keys recipients publish in their domain's Web Key Directory (see
      `Vutuv.Outbound.Encrypt`). Ships on (user decision 2026-12-25): every
      send looks its recipients' domains up over HTTPS (and, when the public
      keyserver fallback is configured, asks a third party before falling
      back), and the wire carries PGP/MIME ciphertext for recipients that
      publish RSA keys — everyone else, and every lookup failure, keeps the
      message plaintext;
    * `pdf_signing` — CV PDF exports carry a detached CMS signature made with
      the installation's self-signed X.509 certificate (see `Vutuv.PdfSign`).
      Ships on; a host without the configured certificate/key or without the
      `openssl` binary fails open and serves the unsigned PDF. Downloads can
      opt out per export with `?sign=0`.

  Reads go straight to the table: the gate runs once per request, not per
  rendered card, and one indexed lookup is cheaper than a second cache to keep
  coherent — unlike `Vutuv.Prefs`, whose resolution runs per post card and
  therefore earns its `Vutuv.Prefs.Cache`.
  """

  alias Vutuv.Repo
  alias Vutuv.Settings.InstallationSetting

  @keys ~w(registration_requires_approval profiles_private directory_private mirroring_enabled online_profile_translation wkd_email_encryption pdf_signing)
  @defaults %{
    "registration_requires_approval" => false,
    "profiles_private" => false,
    "directory_private" => false,
    "mirroring_enabled" => true,
    "online_profile_translation" => false,
    "wkd_email_encryption" => true,
    "pdf_signing" => true
  }

  @doc "Every flag key, in the order the admin page shows them."
  def keys, do: @keys

  @doc """
  The default for `key` — also the answer while no row exists: the shipped
  value, unless the installation pins its own through
  `config :vutuv, :installation_setting_defaults` (a map of key => boolean).
  The pin lives in config, not in the table, so a private installation stays
  private across `ecto.reset`, table wipes, and "restore the shipped state"
  slips; an explicit admin toggle (a row) still wins over both.
  """
  def default(key) when key in @keys do
    case Application.get_env(:vutuv, :installation_setting_defaults) do
      overrides when is_map(overrides) -> Map.get(overrides, key, Map.fetch!(@defaults, key))
      _ -> Map.fetch!(@defaults, key)
    end
  end

  @doc "Whether new registrations must be approved by an admin first."
  def registration_requires_approval?, do: get("registration_requires_approval")

  @doc "Whether profiles are hidden from visitors who are not logged in."
  def profiles_private?, do: get("profiles_private")

  @doc "Whether the member directory is hidden from visitors who are not logged in."
  def directory_private?, do: get("directory_private")

  @doc """
  Whether members may mirror another installation's profile here (phase 3).
  The installation kill-switch for `Vutuv.Mirror`: off stops detection,
  tracking and every sync. Default on — mirroring stores a member's own data
  from another installation of the same software, at their own opt-in.
  """
  def mirroring_enabled?, do: get("mirroring_enabled")

  @doc """
  Whether online translation services may suggest translations of members'
  profile content (phase 9). Off by default: an online service reads profile
  text and sends it to a third party. A member's own consent pref
  (`:profile_translation_online?`) must agree on top of this flag before any
  text leaves the installation, and suggestions stay drafts the member
  accepts — never auto-published.
  """
  def online_profile_translation?, do: get("online_profile_translation")

  @doc """
  Whether outbound mail is encrypted to recipients' Web Key Directory keys
  (see `Vutuv.Outbound.Encrypt`). Ships on: every send looks the recipients'
  domains up over HTTPS — and asks the configured public keyserver about
  addresses its own directory cannot answer — and the wire carries PGP/MIME
  ciphertext for recipients publishing RSA keys; everyone else keeps the
  plaintext message.
  """
  def wkd_email_encryption?, do: get("wkd_email_encryption")

  @doc """
  Whether CV PDF exports are signed with the installation's self-signed
  X.509 certificate (see `Vutuv.PdfSign`). Ships on; missing tooling or a
  missing certificate fails open and serves the unsigned PDF.
  """
  def pdf_signing?, do: get("pdf_signing")

  @doc "The current value of `key` as a boolean."
  def get(key) when key in @keys do
    case Repo.get_by(InstallationSetting, key: key) do
      %InstallationSetting{value: value} -> value == true
      nil -> default(key)
    end
  end

  @doc "Every flag with its current value, for the admin page."
  def all, do: Map.new(@keys, &{&1, get(&1)})

  @doc """
  Sets `key` to `value`. Only known keys and booleans are accepted. The unique
  index on the key makes the insert-or-update race harmless: the loser of a
  simultaneous double-save gets an error tuple, never a duplicate row.
  """
  def put(key, value) when key in @keys and is_boolean(value) do
    case Repo.get_by(InstallationSetting, key: key) do
      nil ->
        %InstallationSetting{}
        |> InstallationSetting.changeset(%{key: key, value: value})
        |> Repo.insert()

      row ->
        row
        |> InstallationSetting.changeset(%{value: value})
        |> Repo.update()
    end
  end
end
