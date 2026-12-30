defmodule VutuvWeb.ProfileTranslationsTest do
  @moduledoc """
  The French alternate profile (phase 9 first slice) on its public surfaces:
  `?locale=fr` on the profile renders the member's French translations with
  the English original as the per-field fallback, and the CV surfaces follow
  the reader's language through the same overlay. The manage pages keep
  reading the originals — the overlay is a display seam only.
  """
  use VutuvWeb.ConnCase

  alias Vutuv.ProfileTranslations

  defp owner_with_french do
    user =
      insert(:activated_user, first_name: "Erika", last_name: "Beispiel")
      |> change(%{headline: "Software engineer at ACME"})
      |> Repo.update!()

    work =
      insert(:work_experience,
        user: user,
        title: "Senior Developer",
        organization: "ACME GmbH",
        kind: "employment",
        start_year: 2020
      )

    assert {:ok, _rows} =
             ProfileTranslations.put_fields(user, "work_experience", to_string(work.id), "fr", %{
               "title" => "Développeuse senior"
             })

    assert {:ok, _rows} =
             ProfileTranslations.put_fields(user, "user", to_string(user.id), "fr", %{
               "headline" => "Ingénieure logiciel"
             })

    user
  end

  describe "the profile page" do
    test "?locale=fr renders the translations with the English fallback", %{conn: conn} do
      user = owner_with_french()

      body = conn |> get(~p"/#{user}?locale=fr") |> html_response(200)

      # The translated fields …
      assert body =~ "Développeuse senior"
      assert body =~ "Ingénieure logiciel"
      # … while the fields without a translation fall back to the original,
      # and the translated ones never leak their original beside them.
      assert body =~ "ACME GmbH"
      refute body =~ "Senior Developer"
    end

    test "the profile without ?locale keeps the originals", %{conn: conn} do
      user = owner_with_french()

      body = conn |> get(~p"/#{user}") |> html_response(200)

      assert body =~ "Senior Developer"
      assert body =~ "Software engineer at ACME"
      refute body =~ "Développeuse senior"
      refute body =~ "Ingénieure logiciel"
    end

    test "an unsupported ?locale is ignored", %{conn: conn} do
      user = owner_with_french()

      body = conn |> get(~p"/#{user}?locale=nl") |> html_response(200)

      assert body =~ "Senior Developer"
      refute body =~ "Développeuse senior"
    end
  end

  describe "the CV surfaces" do
    test "the HTML download follows the reader's language", %{conn: conn} do
      user = owner_with_french()

      body =
        conn
        |> put_req_header("accept-language", "fr-FR,fr")
        |> get(~p"/#{user}/cv/download/html")
        |> html_response(200)

      assert body =~ "Développeuse senior"
      assert body =~ "ACME GmbH"
      refute body =~ "Senior Developer"
    end

    test "the .tex download follows the reader's language too", %{conn: conn} do
      user = owner_with_french()

      body =
        conn
        |> put_req_header("accept-language", "fr")
        |> get(~p"/#{user}/cv/download/tex")
        |> response(200)

      # LaTeX escapes the accent (`\'{e}`), so the assertion rides the
      # unambiguous part of the word.
      assert body =~ "veloppeuse senior"
      refute body =~ "Senior Developer"
    end

    test "an English reader keeps the original CV", %{conn: conn} do
      user = owner_with_french()

      body = conn |> get(~p"/#{user}/cv/download/html") |> html_response(200)

      assert body =~ "Senior Developer"
      refute body =~ "Développeuse senior"
    end
  end
end
