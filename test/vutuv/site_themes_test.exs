defmodule Vutuv.SiteThemesTest do
  use ExUnit.Case, async: true

  alias Vutuv.SiteThemes

  test "the registry is the closed vutuv / LarpedIn / LockedIn set" do
    assert SiteThemes.ids() == ["vutuv", "larpedin", "lockedin"]
    assert SiteThemes.default().id == "vutuv"
  end

  test "an unknown or missing id falls back to vutuv" do
    assert SiteThemes.fetch("nope").id == "vutuv"
    assert SiteThemes.fetch(nil).id == "vutuv"
  end

  test "a member's preference chooses the theme" do
    assert SiteThemes.for_user(%{site_theme: "larpedin"}).id == "larpedin"
    assert SiteThemes.dark?(SiteThemes.for_user(%{site_theme: "lockedin"}))
  end

  test "a logged-out visitor follows the installation default" do
    assert SiteThemes.for_user(nil).id == "vutuv"
  end

  test "a pinned theme domain wins over the member's choice" do
    user = %{site_theme: "vutuv"}

    assert SiteThemes.for_request(user, "larp.edin.eepy.page").id == "larpedin"
    assert SiteThemes.for_request(user, "LARPED.INOA.CL").id == "larpedin"
    assert SiteThemes.for_request(user, "lock.edin.eepy.page").id == "lockedin"
    assert SiteThemes.for_request(user, "vutuv.example").id == "vutuv"
  end

  test "only the two alternate themes pin domains" do
    assert SiteThemes.hosts() |> Enum.sort() ==
             Enum.sort([
               "larp.edin.eepy.page",
               "larped.inoa.cl",
               "lock.edin.eepy.page",
               "locked.inoa.cl"
             ])

    assert SiteThemes.domain(SiteThemes.default()) == nil
    assert SiteThemes.origin(SiteThemes.fetch("larpedin")) == "https://larp.edin.eepy.page"
  end

  test "every theme has a name, tagline and safe static logo" do
    for theme <- SiteThemes.all() do
      assert theme.name != ""
      assert theme.tagline != ""
      assert SiteThemes.logo_svg(theme) =~ "<svg"
      assert SiteThemes.logo_svg(theme) =~ theme.name
    end
  end

  test "only LarpedIn carries the larp easter eggs" do
    assert SiteThemes.lie_easter_eggs?(SiteThemes.fetch("larpedin"))
    refute SiteThemes.lie_easter_eggs?(SiteThemes.fetch("vutuv"))
    refute SiteThemes.lie_easter_eggs?(SiteThemes.fetch("lockedin"))
  end
end
