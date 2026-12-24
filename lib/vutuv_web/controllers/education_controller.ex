defmodule VutuvWeb.EducationController do
  use VutuvWeb, :controller

  import Ecto.Query

  alias Vutuv.Accounts
  alias Vutuv.EducationDocument, as: EducationDocumentStore
  alias Vutuv.Profiles.CvUpdates
  alias Vutuv.Profiles.Education
  alias Vutuv.Profiles.EducationDocument
  alias Vutuv.Social
  alias VutuvWeb.AgentDocs
  alias VutuvWeb.AgentDocs.SectionDocs
  alias VutuvWeb.ControllerHelpers

  plug(VutuvWeb.Plug.AuthUser when action not in [:index, :show])
  plug(:scrub_params, "education" when action in [:create, :update])

  plug(VutuvWeb.Plug.ResolveOwnedSlug,
    parent: :user,
    assoc: :educations,
    slug_param: "id",
    field: :slug,
    assign: :education,
    # imported entries can carry a NULL slug; their Phoenix.Param is the id
    id_fallback: true
  )

  # Index and show are also served as Markdown / text / JSON / XML via
  # VutuvWeb.AgentDocs.SectionDocs (keep the templates and the doc builder in
  # sync, see agent_docs_drift_test.exs).
  def index(conn, _params) do
    user = user_with_educations(conn)

    AgentDocs.respond(conn,
      html: fn conn ->
        render(conn, "index.html",
          as_owner?: false,
          user: user,
          education: user.educations,
          # The pinned profile headline (issue #882), so the shared card_list
          # never crashes on a missing assign — the chooser itself stays gated
          # on as_owner? and never renders here.
          profile_education_id: user.profile_education_id,
          page_title: VutuvWeb.UserHelpers.member_page_title(user, gettext("Education"))
        )
      end,
      doc: fn -> SectionDocs.build_index(user, :educations, user.educations) end
    )
  end

  # The owner's editor (GET /settings/educations), including the
  # profile-headline pin chooser (issue #882).
  def manage(conn, _params) do
    user = user_with_educations(conn)

    render(conn, "manage.html",
      user: user,
      education: user.educations,
      profile_education_id: user.profile_education_id,
      as_owner?: true,
      page_title: gettext("Education")
    )
  end

  # Pin one education as the member's profile headline, or clear the pin back to
  # the automatic job resolution (issue #882). Owner-only (AuthUser) and
  # owner-scoped (ResolveOwnedSlug assigns :education from the member's own
  # rows), so a member can only ever pin their own entry. Pinning also clears a
  # pinned work experience — the headline is one slot (Accounts).
  def pin(conn, _params) do
    user = conn.assigns[:user]

    case Accounts.pin_profile_education(user, conn.assigns[:education]) do
      {:ok, _user} ->
        conn
        |> put_flash(:info, gettext("This education now shows at the top of your profile."))
        |> redirect(to: ~p"/settings/educations")

      {:error, _} ->
        conn
        |> put_flash(:error, gettext("That education could not be pinned."))
        |> redirect(to: ~p"/settings/educations")
    end
  end

  def unpin(conn, _params) do
    user = conn.assigns[:user]
    {:ok, _user} = Accounts.unpin_profile_education(user)

    conn
    |> put_flash(:info, gettext("The top of your profile is chosen automatically again."))
    |> redirect(to: ~p"/settings/educations")
  end

  def new(conn, _params) do
    # The "tell my followers" box starts ticked (issue #980) — see
    # WorkExperienceController.new/2 for why. The data default stays false.
    changeset = Education.changeset(%Education{announce_to_followers?: true})

    render(conn, "new.html",
      changeset: changeset,
      current_year: current_year(),
      followers: Social.follower_count(conn.assigns[:user])
    )
  end

  def create(conn, %{"education" => education_params}) do
    user = conn.assigns[:user]

    changeset =
      user
      |> build_assoc(:educations)
      |> Education.changeset(education_params)

    result = Repo.insert(changeset)
    with {:ok, education} <- result, do: CvUpdates.announce(user, education)

    ControllerHelpers.save(conn, result,
      flash: gettext("Education created successfully."),
      redirect_to: ~p"/settings/educations",
      render: "new.html",
      assigns: [current_year: current_year(), followers: Social.follower_count(user)]
    )
  end

  def show(conn, _params) do
    # ResolveOwnedSlug scopes :education to conn.assigns[:user], so no re-check.
    education =
      Repo.preload(conn.assigns[:education], documents: EducationDocument.ordered())

    AgentDocs.respond(conn,
      html:
        &render(&1, "show.html",
          education: education,
          documents: education.documents,
          page_title: entry_page_title(conn.assigns[:user], education)
        ),
      doc: fn ->
        SectionDocs.build_show(conn.assigns[:user], :educations, education)
      end
    )
  end

  defp entry_page_title(user, education) do
    label = if education.school in [nil, ""], do: gettext("Education"), else: education.school
    VutuvWeb.UserHelpers.member_page_title(user, label)
  end

  def edit(conn, _params) do
    education = load_editable(conn.assigns[:education])
    changeset = Education.changeset(education)

    render(conn, "edit.html",
      education: education,
      documents: education.documents,
      changeset: changeset,
      current_year: current_year()
    )
  end

  def update(conn, %{"education" => education_params}) do
    education = load_editable(conn.assigns[:education])
    changeset = Education.changeset(education, education_params)

    ControllerHelpers.save(conn, Repo.update(changeset),
      flash: gettext("Education updated successfully."),
      redirect_to: ~p"/settings/educations",
      render: "edit.html",
      assigns: [
        education: education,
        documents: education.documents,
        current_year: current_year()
      ]
    )
  end

  # The edit page also manages this entry's documents (phase 6), so they ride
  # along preloaded and in upload order.
  defp load_editable(education),
    do: Repo.preload(education, documents: EducationDocument.ordered())

  defp current_year, do: Vutuv.BerlinTime.today().year

  def delete(conn, _params) do
    education = Repo.preload(conn.assigns[:education], :documents)

    # The document rows cascade with the entry, but their on-disk files (keyed
    # by the document row's id) would be orphaned — remove them first (phase 6).
    Enum.each(education.documents, &EducationDocumentStore.delete(&1.id))

    ControllerHelpers.delete(conn, education,
      flash: gettext("Education deleted successfully."),
      redirect_to: ~p"/settings/educations"
    )
  end

  # Phase 4f: reorder within the profile's CV category.
  def move(conn, %{"direction" => direction}) do
    education = conn.assigns[:education]
    user = conn.assigns[:user]

    query =
      from(e in Education,
        where: e.user_id == ^user.id and e.kind == ^education.kind
      )
      |> Education.order_by_date()

    Vutuv.Ordering.move_ordered(query, education.id, direction_atom(direction))

    conn
    |> redirect(to: ~p"/settings/educations")
  end

  defp direction_atom("up"), do: :up
  defp direction_atom(_), do: :down

  defp user_with_educations(conn) do
    Repo.preload(conn.assigns[:user],
      educations:
        {from(e in Education) |> Education.order_by_date(),
         documents: EducationDocument.ordered()}
    )
  end
end
