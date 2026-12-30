defmodule Vutuv.CvVisibilityTest do
  @moduledoc """
  Unit coverage for the contact CV-visibility rules: the anti-scrape encoders,
  the per-audience display-mode resolution, and the `auto_hide?` <->
  `cv_member_display` sync (hidden member display <=> auto_hide? true).
  """
  use ExUnit.Case, async: true

  alias Vutuv.Accounts.Email
  alias Vutuv.CvVisibility

  describe "encode_html/1" do
    test "turns every character into a decimal entity, hiding the plaintext" do
      encoded = CvVisibility.encode_html("a@b.co")
      refute encoded =~ "a@b.co"
      assert encoded == "&#97;&#64;&#98;&#46;&#99;&#111;"
    end
  end

  describe "char_codes/1" do
    test "joins the codepoints with commas" do
      assert CvVisibility.char_codes("ab") == "97,98"
    end
  end

  describe "display_for/2" do
    test "picks the member setting for a member viewer" do
      item = %{cv_member_display: "encoded", cv_anonymous_display: "hidden"}
      assert CvVisibility.display_for(item, :member) == "encoded"
    end

    test "picks the anonymous setting for a logged-out viewer" do
      item = %{cv_member_display: "encoded", cv_anonymous_display: "hidden"}
      assert CvVisibility.display_for(item, :anonymous) == "hidden"
    end
  end

  describe "viewer_kind/1" do
    test "nil is anonymous, a struct is a member" do
      assert CvVisibility.viewer_kind(nil) == :anonymous
      assert CvVisibility.viewer_kind(%Email{}) == :member
    end
  end

  describe "auto_hide? <-> cv_member_display sync" do
    # Assert the *effective* value (get_field: the change if one was recorded,
    # else the stored data) rather than get_change/1: Ecto records no change
    # when a synced value already equals the stored one, which is correct — the
    # effective value is the same either way.
    test "a hidden member display turns auto_hide? on" do
      cs = Email.cv_changeset(%Email{}, %{cv_member_display: "hidden"})
      assert Ecto.Changeset.get_field(cs, :auto_hide?) == true
    end

    test "a visible member display keeps auto_hide? off" do
      cs = Email.cv_changeset(%Email{}, %{cv_member_display: "encoded"})
      assert Ecto.Changeset.get_field(cs, :auto_hide?) == false
    end

    test "toggling auto_hide? on drives the member display to hidden" do
      cs = Email.cv_changeset(%Email{cv_member_display: "encoded"}, %{auto_hide?: true})
      assert Ecto.Changeset.get_field(cs, :cv_member_display) == "hidden"
    end

    test "toggling auto_hide? off keeps an already-visible mode" do
      # auto_hide? must actually change (true -> false) for the sync to fire.
      cs =
        Email.cv_changeset(%Email{cv_member_display: "encoded", auto_hide?: true}, %{
          auto_hide?: false
        })

      assert Ecto.Changeset.get_field(cs, :cv_member_display) == "encoded"
    end

    test "toggling auto_hide? off from hidden defaults the mode to normal" do
      cs =
        Email.cv_changeset(%Email{cv_member_display: "hidden", auto_hide?: true}, %{
          auto_hide?: false
        })

      assert Ecto.Changeset.get_field(cs, :cv_member_display) == "normal"
    end
  end
end
