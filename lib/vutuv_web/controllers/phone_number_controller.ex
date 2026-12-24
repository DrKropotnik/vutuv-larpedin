defmodule VutuvWeb.PhoneNumberController do
  use VutuvWeb, :controller
  alias Vutuv.Profiles.PhoneNumber
  alias VutuvWeb.AgentDocs
  alias VutuvWeb.AgentDocs.SectionDocs
  alias VutuvWeb.ControllerHelpers

  plug(VutuvWeb.Plug.AuthUser when action not in [:index, :show])
  plug(:scrub_params, "phone_number" when action in [:create, :update])

  # Index and show are also served as Markdown / text / JSON via
  # VutuvWeb.AgentDocs.SectionDocs (see agent_docs_drift_test.exs). The agent
  # formats and the public showcase pages render strictly the anonymous view:
  # public numbers only, whoever asks.
  def index(conn, _params) do
    AgentDocs.respond(conn,
      html: fn conn ->
        # The public showcase view for everyone, the owner included: public
        # numbers only. Private numbers show solely on /settings/phone_numbers.
        phone_numbers =
          VutuvWeb.UserHelpers.phones_for_display(conn.assigns[:user], nil)

        render(conn, "index.html",
          as_owner?: false,
          phone_numbers: phone_numbers,
          page_title:
            VutuvWeb.UserHelpers.member_page_title(conn.assigns[:user], gettext("Phone numbers"))
        )
      end,
      doc: fn ->
        phone_numbers =
          VutuvWeb.UserHelpers.phones_for_display(conn.assigns[:user], nil)

        SectionDocs.build_index(conn.assigns[:user], :phone_numbers, phone_numbers)
      end
    )
  end

  # The owner's editor (GET /settings/phone_numbers): every number, private
  # ones included, with the add tile, reorder tool and per-row actions.
  def manage(conn, _params) do
    phone_numbers = VutuvWeb.UserHelpers.phones_for_permission(conn.assigns[:user], true)

    render(conn, "manage.html",
      phone_numbers: phone_numbers,
      as_owner?: true,
      page_title: gettext("Phone numbers")
    )
  end

  def new(conn, _params) do
    changeset =
      conn.assigns[:user]
      |> build_assoc(:phone_numbers)
      |> PhoneNumber.changeset()

    render(conn, "new.html", changeset: changeset)
  end

  def create(conn, %{"phone_number" => phone_number_params}) do
    user = conn.assigns[:user]

    changeset =
      user
      # New entries append to the owner's chosen order. `position` is set on the
      # struct (not cast) so a forged param can't move it; reordering lives in
      # VutuvWeb.SectionReorderLive via Vutuv.Ordering.
      |> build_assoc(:phone_numbers, position: Vutuv.Ordering.next_position(PhoneNumber, user.id))
      |> PhoneNumber.changeset(phone_number_params)

    ControllerHelpers.save(conn, Repo.insert(changeset),
      flash: gettext("Phone number created successfully."),
      redirect_to: ~p"/settings/phone_numbers",
      render: "new.html"
    )
  end

  def show(conn, %{"id" => id}) do
    case AgentDocs.negotiate(conn) do
      :html -> show_html(conn, id)
      format -> show_doc(conn, format, id)
    end
  end

  defp show_html(conn, id) do
    phone_number =
      if VutuvWeb.UserHelpers.user_has_permissions?(
           conn.assigns[:user],
           conn.assigns[:current_user]
         ) do
        ControllerHelpers.get_owned(conn.assigns[:user], :phone_numbers, id)
      else
        public_phone(conn, id)
      end

    case phone_number do
      nil ->
        ControllerHelpers.render_error(conn, 404)

      phone_number ->
        conn
        |> maybe_put_alternates(phone_number)
        |> render("show.html",
          phone_number: phone_number,
          page_title:
            VutuvWeb.UserHelpers.member_page_title(
              conn.assigns[:user],
              phone_number_label(phone_number)
            )
        )
    end
  end

  # Advertise the agent-format siblings only for a public number — show_doc
  # serves the anonymous view, so a private number's .md/.txt/.json would 404.
  defp maybe_put_alternates(conn, %{public?: true}), do: AgentDocs.put_html_alternates(conn)
  defp maybe_put_alternates(conn, _phone_number), do: conn

  # The anonymous view: a private number has no agent documents, even for a
  # permitted viewer's session — only the public-scoped query runs here, no
  # permission check.
  defp show_doc(conn, format, id) do
    case public_phone(conn, id) do
      nil ->
        ControllerHelpers.render_error(conn, 404)

      phone_number ->
        doc = SectionDocs.build_show(conn.assigns[:user], :phone_numbers, phone_number)
        AgentDocs.send_doc(conn, format, doc)
    end
  end

  defp public_phone(conn, id) do
    Vutuv.UUIDv7.with_cast(id, fn uuid ->
      Repo.one(
        from(p in assoc(conn.assigns[:user], :phone_numbers),
          where: p.public? and p.id == ^uuid
        )
      )
    end)
  end

  defp phone_number_label(phone_number) do
    case phone_number.number_type do
      type when type in [nil, ""] -> gettext("Phone numbers")
      type -> "#{gettext("Phone numbers")} · #{type}"
    end
  end

  def edit(conn, %{"id" => id}) do
    phone_number = ControllerHelpers.get_owned!(conn, :phone_numbers, id)
    changeset = PhoneNumber.changeset(phone_number)
    render(conn, "edit.html", phone_number: phone_number, changeset: changeset)
  end

  def update(conn, %{"id" => id, "phone_number" => phone_number_params}) do
    phone_number = ControllerHelpers.get_owned!(conn, :phone_numbers, id)
    changeset = PhoneNumber.changeset(phone_number, phone_number_params)

    ControllerHelpers.save(conn, Repo.update(changeset),
      flash: gettext("Phone number updated successfully."),
      redirect_to: ~p"/settings/phone_numbers",
      render: "edit.html",
      assigns: [phone_number: phone_number]
    )
  end

  def delete(conn, %{"id" => id}) do
    phone_number = ControllerHelpers.get_owned!(conn, :phone_numbers, id)

    ControllerHelpers.delete(conn, phone_number,
      flash: gettext("Phone number deleted successfully."),
      redirect_to: ~p"/settings/phone_numbers"
    )
  end
end
