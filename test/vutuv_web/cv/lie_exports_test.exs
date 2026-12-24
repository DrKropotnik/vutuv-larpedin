defmodule VutuvWeb.CV.LieExportsTest do
  @moduledoc """
  Phase 4g end to end: an exaggeration mark (`!!text!!` / `<lie>text</lie>`) is
  visible on the site and gone from every export — the HTML CV, the binary CV
  formats, JSON Resume, the agent documents — while the marked text itself
  always survives.
  """
  use VutuvWeb.ConnCase, async: true

  import Vutuv.Factory

  alias Vutuv.Repo
  alias VutuvWeb.AgentDocs.ProfileDoc
  alias VutuvWeb.CV
  alias VutuvWeb.CV.Docx
  alias VutuvWeb.CV.Html
  alias VutuvWeb.CV.JsonResume
  alias VutuvWeb.CV.Latex
  alias VutuvWeb.CV.Odt

  @marked "Wir haben !!revolutionäre Umsätze!! erzielt."

  setup do
    user = insert_activated_user(first_name: "Erika", last_name: "Beispiel")

    work =
      insert(:work_experience,
        user: user,
        title: "Chief Everything",
        organization: "Beispiel AG",
        description: @marked,
        start_year: 2020
      )

    %{user: user, work: work}
  end

  # The CV is built through the member's own eyes here, so the entry's cited
  # credential preload is what `CV.preload/1` would have loaded anyway.
  defp cv_for(user), do: CV.build(Repo.preload(user, work_experiences: :qualification))

  test "the data map carries the source untouched", %{user: user} do
    [section] = cv_for(user).sections
    [entry] = section.entries

    assert entry.description =~ "!!revolutionäre Umsätze!!"
  end

  test "the HTML CV strips the mark", %{user: user} do
    html = Html.render(cv_for(user))

    assert html =~ "revolutionäre Umsätze"
    refute html =~ "!!"
    refute html =~ "markdown__lie"
  end

  test "LaTeX strips the mark", %{user: user} do
    tex = Latex.render(cv_for(user))

    assert tex =~ ~S(revolution\"{a}re Ums\"{a}tze)
    refute tex =~ "!!"
  end

  test "Word and OpenDocument still render (their floor strips the mark)", %{user: user} do
    # Both are zipped binaries, so the text is not greppable here; the strip
    # itself is `VutuvWeb.CV.MarkdownBlocks`' job and is unit-tested there.
    cv = cv_for(user)

    assert Docx.render(cv) != nil
    assert Odt.render(cv) != nil
  end

  test "JSON Resume strips the mark from its summaries", %{user: user} do
    json = cv_for(user) |> JsonResume.render() |> Jason.decode!()

    [%{"summary" => summary}] = json["work"]

    assert summary =~ "revolutionäre Umsätze"
    refute summary =~ "!!"
  end

  test "the agent-doc data map strips the mark", %{user: user} do
    doc = ProfileDoc.build(Repo.preload(user, work_experiences: :qualification))

    [%{description: description}] = doc.work_experiences

    assert description =~ "revolutionäre Umsätze"
    refute description =~ "!!"
  end

  test "the agent Markdown and text documents strip the mark", %{user: user} do
    md = get(build_conn(), "/#{user.username}.md").resp_body
    txt = get(build_conn(), "/#{user.username}.txt").resp_body

    for body <- [md, txt] do
      assert body =~ ~r/revolutionäre\s+Umsätze/
      refute body =~ "!!"
    end
  end

  test "the site marks the span instead", %{user: user, work: work} do
    # Profile visibility defaults to hidden from visitors, so let this
    # visitor-facing assertion opt into showing the mark.
    user = user |> Ecto.Changeset.change(lie_profile_visibility: "shown") |> Repo.update!()

    html =
      build_conn()
      |> get(~p"/#{user.username}/work_experiences/#{work.slug}")
      |> html_response(200)

    assert html =~ "markdown__lie"
    assert html =~ "revolutionäre Umsätze"
  end
end
