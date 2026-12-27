defmodule Vutuv.SettingsTest do
  # The installation's own flags (phase: private instance). One row per flag;
  # a missing row is the shipped default, so the table may stay empty.
  use Vutuv.DataCase, async: true

  alias Vutuv.Settings
  alias Vutuv.Settings.InstallationSetting

  test "missing rows are the shipped defaults, with no row in the table" do
    assert Repo.aggregate(InstallationSetting, :count, :id) == 0

    assert Settings.registration_requires_approval?() == false
    assert Settings.profiles_private?() == false
    assert Settings.directory_private?() == false
    assert Settings.online_profile_translation?() == false
    # WKD mail encryption ships on (user decision 2026-12-25), like mirroring.
    assert Settings.wkd_email_encryption?() == true
    assert Settings.pdf_signing?() == true

    assert Settings.all() == %{
             "registration_requires_approval" => false,
             "profiles_private" => false,
             "directory_private" => false,
             "mirroring_enabled" => true,
             "online_profile_translation" => false,
             "wkd_email_encryption" => true,
             "pdf_signing" => true
           }
  end

  test "the keys and their defaults are the documented set" do
    assert Settings.keys() == [
             "registration_requires_approval",
             "profiles_private",
             "directory_private",
             "mirroring_enabled",
             "online_profile_translation",
             "wkd_email_encryption",
             "pdf_signing"
           ]

    assert Settings.default("registration_requires_approval") == false
    assert Settings.default("profiles_private") == false
    assert Settings.default("directory_private") == false
    assert Settings.default("mirroring_enabled") == true
    assert Settings.default("online_profile_translation") == false
    assert Settings.default("wkd_email_encryption") == true
    assert Settings.default("pdf_signing") == true
  end

  # A private installation pins its defaults through application env so the
  # privacy survives a wiped table or a DB reset; the pin is per-installation
  # config (dev.secret.exs / runtime), never shipped.
  test "an installation-level pin overrides the shipped default" do
    Application.put_env(:vutuv, :installation_setting_defaults, %{"profiles_private" => true})
    on_exit(fn -> Application.delete_env(:vutuv, :installation_setting_defaults) end)

    assert Settings.default("profiles_private") == true
    # No row exists: the pinned default is the answer.
    assert Settings.profiles_private?() == true
    # The untouched flag keeps its shipped default.
    assert Settings.registration_requires_approval?() == false
    assert Settings.default("registration_requires_approval") == false
  end

  test "an explicit row still wins over the installation pin" do
    Application.put_env(:vutuv, :installation_setting_defaults, %{"profiles_private" => true})
    on_exit(fn -> Application.delete_env(:vutuv, :installation_setting_defaults) end)

    {:ok, _} = Settings.put("profiles_private", false)

    assert Settings.profiles_private?() == false
  end

  test "put inserts the row and get reads it back" do
    assert {:ok, %InstallationSetting{}} = Settings.put("profiles_private", true)

    assert Settings.profiles_private?() == true
    # The other flag is untouched by the write.
    assert Settings.registration_requires_approval?() == false
    assert Settings.all()["profiles_private"] == true
  end

  test "put updates the existing row instead of stacking duplicates" do
    {:ok, _} = Settings.put("registration_requires_approval", true)
    {:ok, _} = Settings.put("registration_requires_approval", false)
    {:ok, _} = Settings.put("registration_requires_approval", true)

    assert Repo.aggregate(InstallationSetting, :count, :id) == 1
    assert Settings.registration_requires_approval?() == true
  end

  test "put refuses unknown keys and non-boolean values" do
    assert_raise FunctionClauseError, fn -> Settings.put("no_such_flag", true) end

    # The wrong-typed value travels through application env so its type stays
    # `term()`: a literal "yes" would read as a static type error against the
    # boolean guard, and `apply/3` (the usual escape) is a credo refactoring.
    Application.put_env(:vutuv, :__settings_test_non_boolean__, "yes")
    on_exit(fn -> Application.delete_env(:vutuv, :__settings_test_non_boolean__) end)

    assert_raise FunctionClauseError, fn ->
      Settings.put(
        "profiles_private",
        Application.get_env(:vutuv, :__settings_test_non_boolean__)
      )
    end
  end
end
