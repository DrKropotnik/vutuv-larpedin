defmodule VutuvWeb.CVLive do
  @moduledoc """
  The interactive CV builder at `/:slug/cv` (issue #841), embedded by
  `VutuvWeb.CVController.show` via `live_render/3` the same way the profile
  is (so the controller keeps owning the URL and the app shell renders once).

  Public like the profile: the CV is built through the viewer's eyes
  (`VutuvWeb.CV`), so it only ever carries data the viewer can already see.
  The left column is the CV as a set of include/exclude toggles — every
  identity field (name, photo, contact, profile link), every section, and
  every single entry — so a recruiter can drop parts or hit **Anonymize** to
  forward a bias-free CV. The right column (bottom on mobile) is the download
  panel: the current selection is encoded into every download link as
  `?hide=…`, and the `VutuvWeb.CVController` print/download actions honor it.

  The selection is persisted **per item**: on an explicit save every toggle
  writes the item's own `auto_hide?` flag (`Vutuv.CvSelection`), and the next
  visit (and every direct print/download without `?hide=`) starts from those
  flags. A visitor's clicks stay in their session alone.
  """
  use VutuvWeb, :live_view

  import VutuvWeb.UserHelpers

  alias Vutuv.Accounts
  alias Vutuv.Accounts.User
  alias Vutuv.CvSelection
  alias Vutuv.Moderation
  alias Vutuv.Phone
  alias Vutuv.Repo
  alias Vutuv.Settings
  alias VutuvWeb.CV
  alias VutuvWeb.CV.JsonResumeTheme
  alias VutuvWeb.CV.MarkdownBlocks
  alias VutuvWeb.Live.InitAssigns

  # The public `/:slug/cv` socket must never accumulate arbitrary client strings.
  # A CV offers only a few hundred toggleable keys, so this is generous headroom
  # while a hard backstop against the hide set growing without bound (F12). It
  # also caps the hide set derived from the items' `auto_hide?` flags at mount,
  # so a huge profile cannot blow the socket up.
  @max_hide_keys 500

  @impl true
  def mount(params, session, socket) do
    socket = InitAssigns.assign_embedded(socket, session)
    current_user = socket.assigns.current_user

    # Re-authorized on the socket, not only by `CVController`: the session map
    # carrying this id is signed but not encrypted and lives for days, and a CV
    # is the member's whole work history, name, phone, address and links. See
    # the twin in `VutuvWeb.UserProfileLive.subject!/2`.
    user = visible_subject(session["profile_user_id"], current_user)

    # The contact rows drive the builder's email/phone/address toggles (the CV
    # map only carries what this viewer may see), so they are loaded here too.
    user = Repo.preload(user, [:emails, :phone_numbers, :addresses])

    %{name: name, head_name: head_name} = header_names(user, current_user)
    period_mode = initial_period(params, session, user)
    density = initial_density(params, session, user)
    persisted_density = persisted_density(user)

    {workplace_below_title?, persisted_workplace_below_title?} =
      initial_workplace_below_title(params, session, user)

    pdf_engines = Vutuv.CvPdf.supported_engines()
    pdf_engine = resolve_pdf_engine(params, session, user, pdf_engines)
    pdf_signing_enabled? = Settings.pdf_signing?()
    sign_pdf? = initial_sign(params, session, pdf_signing_enabled?, user)

    cv =
      CV.build(user,
        viewer: current_user,
        photo: true,
        period: period_mode,
        density: density,
        workplace_below_title: workplace_below_title?,
        locale: socket.assigns.locale
      )

    persisted_contact_selections = load_contact_selections(user)

    selected_contacts =
      initial_contact_selections(persisted_contact_selections, params, session, user)

    owner? = subject_owner?(current_user, user)
    allowed_keys = allowed_keys(cv)
    auto_hide = initial_hide(cv, user)
    hide = auto_hide

    socket =
      socket
      |> assign(:user, user)
      |> assign(:display_name, name)
      |> assign(:owner?, owner?)
      |> assign(
        :page_title,
        if(head_name, do: gettext("CV of %{name}", name: head_name), else: gettext("CV"))
      )
      |> assign(
        :meta_description,
        if(head_name,
          do:
            gettext(
              "The CV of %{name} on vutuv: work experience, education and skills to view and download.",
              name: head_name
            ),
          else:
            gettext("A CV on vutuv: work experience, education and skills to view and download.")
        )
      )
      |> assign(:cv, cv)
      |> assign(:allowed_keys, allowed_keys)
      |> assign(:auto_hide, auto_hide)
      |> assign(:touched, MapSet.new())
      |> assign(
        :style,
        # `persisted_style/1` always answers (classic for nobody/untouched),
        # so nothing may follow it in the chain — the type checker flags a
        # dead `|| :classic` tail.
        style_from_params(params) || style_from_session(session) || persisted_style(user)
      )
      |> assign(:period, period_mode)
      |> assign(:density, density)
      |> assign(:persisted_density, persisted_density)
      |> assign(:workplace_below_title?, workplace_below_title?)
      |> assign(:persisted_workplace_below_title?, persisted_workplace_below_title?)
      |> assign(:selected_contacts, selected_contacts)
      |> assign(:persisted_contact_selections, persisted_contact_selections)
      |> assign(:entry_periods, %{})
      |> assign(:per_item_sections, MapSet.new())
      |> assign(:page_fit, nil)
      |> assign(:page_fit_generation, 0)
      |> assign(:section_order, Enum.map(cv.sections, & &1.key))
      |> assign(:original_section_order, Enum.map(cv.sections, & &1.key))
      |> assign(
        :ignore_auto_hide?,
        ignore_auto_hide_from_params(params) || ignore_auto_hide_from_session(session) ||
          persisted_ignore_auto_hide?(user)
      )
      |> assign(:pdf_supported?, pdf_engines != [])
      |> assign(:pdf_engines, pdf_engines)
      |> assign(:pdf_engine, pdf_engine)
      |> assign(:pdf_signing_enabled?, pdf_signing_enabled?)
      |> assign(:sign_pdf?, sign_pdf?)
      |> assign(:persisted_style, persisted_style(user))
      |> assign(:persisted_ignore_auto_hide?, persisted_ignore_auto_hide?(user))
      |> assign(:persisted_sign?, persisted_sign(user))
      |> assign_template_selections(current_user, user)
      |> put_hide(hide)

    {:ok, socket}
  end

  @impl true
  def handle_event("toggle", %{"key" => key}, socket) do
    hide = apply_toggle(socket.assigns.hide, key, socket.assigns.allowed_keys)

    touched =
      if hide == socket.assigns.hide,
        do: socket.assigns.touched,
        else: MapSet.put(socket.assigns.touched, key)

    {:noreply,
     socket
     |> assign(:touched, touched)
     |> put_hide(hide)}
  end

  def handle_event("style", %{"style" => style}, socket) do
    case style_from_string(style) do
      nil -> {:noreply, socket}
      style -> {:noreply, put_style(socket, style)}
    end
  end

  def handle_event("density", %{"density" => density}, socket) do
    case density_from_string(density) do
      nil -> {:noreply, socket}
      density -> {:noreply, put_density(socket, density)}
    end
  end

  # The exact page-fit check compiles the current selection with the selected
  # PDF engine without leaving the builder. The cheap estimate above stays
  # instant; this is the on-demand render check.
  def handle_event("check_page_fit", _params, socket) do
    if socket.assigns.pdf_supported? and socket.assigns.pdf_engine in socket.assigns.pdf_engines do
      assigns =
        Map.take(socket.assigns, [
          :cv,
          :hide,
          :pdf_engine,
          :latex_templates,
          :latex_template,
          :page_fit_generation
        ])

      {:noreply,
       socket
       |> assign(:page_fit, :checking)
       |> start_async(:page_fit, fn ->
         {assigns.page_fit_generation, exact_page_fit(assigns)}
       end)}
    else
      {:noreply, socket}
    end
  end

  # The CV's date-display choice (todo #14): months or seasons. Like the style
  # toggle it rides along in every download link, so a shared print/download
  # URL reproduces the choice.
  def handle_event("period", %{"period" => period}, socket) do
    case period_from_string(period) do
      nil -> {:noreply, socket}
      period -> {:noreply, put_period(socket, period)}
    end
  end

  # The work-entry layout choice: organization on the line below the title
  # instead of comma-joined. Staged like the date mode and persisted on Save;
  # the preview re-lays-out at once.
  def handle_event("toggle_workplace_below_title", _params, socket) do
    {:noreply,
     socket
     |> assign(:workplace_below_title?, not socket.assigns.workplace_below_title?)
     |> rebuild_cv()
     |> put_query()}
  end

  # The owner-only PDF signing opt-out. Staged into the PDF download link as
  # `?sign=0`; everyone else keeps the installation default.
  def handle_event("toggle_sign_pdf", _params, socket) do
    if socket.assigns.owner? and socket.assigns.pdf_signing_enabled? do
      {:noreply,
       socket
       |> assign(:sign_pdf?, not socket.assigns.sign_pdf?)
       |> put_query()}
    else
      {:noreply, socket}
    end
  end

  # Per-entry date display override. Staged like every other builder choice
  # and persisted on Save; the preview rebuilds at once. The control is the
  # compact segmented picker (batch-5 restyle), so the value arrives as
  # `phx-value-period` — "" (the "Default" segment) clears the override.
  def handle_event("entry_period", %{"id" => id, "period" => value}, socket) do
    value = if value in ["months", "seasons"], do: value, else: nil

    keys =
      Enum.flat_map(socket.assigns.cv.sections, fn section ->
        Enum.map(section.entries, & &1.id)
      end)

    if id in keys do
      entry_periods = Map.put(socket.assigns.entry_periods, id, value)

      {:noreply,
       socket
       |> assign(:entry_periods, entry_periods)
       |> rebuild_cv()}
    else
      {:noreply, socket}
    end
  end

  # Phase 5b: the PDF engine choice. Only an engine this host can actually
  # compile is accepted; the member's persisted default lives in settings.
  def handle_event("engine", %{"engine" => engine}, socket) do
    case engine_from_string(engine) do
      nil ->
        {:noreply, socket}

      engine ->
        if engine in socket.assigns.pdf_engines do
          {:noreply, put_pdf_engine(socket, engine)}
        else
          {:noreply, socket}
        end
    end
  end

  # The member's selected CV contacts per kind (todo #15): a multi-select list
  # of the owner's own rows. Only the owner sees the controls; foreign ids are
  # ignored. Staged until **Save**.
  def handle_event("toggle_contact", %{"kind" => kind, "id" => id}, socket)
      when kind in ~w(email phone address) do
    rows = contact_rows_for(socket.assigns.user, kind)
    valid_ids = Enum.map(rows, & &1.id)

    if id in valid_ids do
      current = Map.get(socket.assigns.selected_contacts, kind, valid_ids)
      next = if id in current, do: List.delete(current, id), else: current ++ [id]
      ordered = Enum.filter(valid_ids, &(&1 in next))
      selected = Map.put(socket.assigns.selected_contacts, kind, ordered)

      {:noreply,
       socket
       |> assign(:selected_contacts, selected)
       |> rebuild_cv()
       |> put_query()}
    else
      {:noreply, socket}
    end
  end

  # Per-section date display: Default/Months/Seasons apply to every entry in
  # the section, while Per-item reveals each entry's own dropdown. The staged
  # per-entry values persist through the existing Save path.
  def handle_event("section_period", %{"key" => key, "mode" => mode}, socket)
      when mode in ~w(default months seasons per_item) do
    case Enum.find(socket.assigns.cv.sections, &(&1.key == key)) do
      nil ->
        {:noreply, socket}

      section ->
        {per_item_sections, entry_periods} =
          apply_section_period(
            section,
            mode,
            socket.assigns.per_item_sections,
            socket.assigns.entry_periods
          )

        {:noreply,
         socket
         |> assign(:per_item_sections, per_item_sections)
         |> assign(:entry_periods, entry_periods)
         |> rebuild_cv()}
    end
  end

  # Move one whole CV section up or down (todo #14). The preview re-orders at
  # once; **Save** persists the order. Only the owner sees the controls, and a
  # key the CV does not offer is ignored.
  def handle_event("move_section", %{"key" => key, "dir" => dir}, socket)
      when dir in ~w(up down) do
    order = socket.assigns.section_order

    if key in order do
      direction = if dir == "up", do: :up, else: :down
      new_order = Vutuv.Ordering.swap(order, key, direction)

      if new_order != order do
        cv = CV.apply_section_order(socket.assigns.cv, new_order)

        {:noreply,
         socket
         |> assign(:cv, cv)
         |> assign(:section_order, new_order)
         |> reset_page_fit()}
      else
        {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("ignore_auto_hide", _params, socket) do
    socket = assign(socket, :ignore_auto_hide?, not socket.assigns.ignore_auto_hide?)
    {:noreply, put_query(socket)}
  end

  # The export-template / JSON Resume-theme selectors (phases 5a/5c). The id is
  # remembered for the socket's life only (like the style toggle): a download
  # link carries it as `?template=` / `?theme=`, and the controller resolves it
  # against the member's own or an installation-wide template.
  def handle_event("template", %{"format" => format, "id" => id}, socket)
      when format in ["latex", "html"] do
    key = String.to_atom("#{format}_template")
    # The offer list lives under the plural key; validating against the
    # singular selection (nil or a string) crashed on every real id — a
    # latent bug the form-wrapped selector could never reach before.
    templates_key = String.to_atom("#{format}_templates")
    id = if id == "", do: nil, else: id

    valid? =
      id == nil or Enum.any?(socket.assigns[templates_key], &(&1.id == id))

    if valid? do
      {:noreply, socket |> assign(key, id) |> put_query()}
    else
      {:noreply, socket}
    end
  end

  def handle_event("jsonresume_theme", %{"theme" => theme}, socket) do
    theme = if theme == "", do: nil, else: theme

    valid? =
      theme == nil or
        Enum.any?(socket.assigns.jsonresume_themes, &(&1.id == theme))

    if valid? do
      {:noreply, socket |> assign(:jsonresume_theme, theme) |> put_query()}
    else
      {:noreply, socket}
    end
  end

  def handle_event("anonymize", _params, socket) do
    keys = CV.anonymize_keys()
    hide = MapSet.union(socket.assigns.hide, MapSet.new(keys))

    {:noreply,
     socket
     |> assign(:touched, MapSet.union(socket.assigns.touched, MapSet.new(keys)))
     |> put_hide(hide)}
  end

  def handle_event("reset", _params, socket) do
    {:noreply,
     socket
     |> assign(:touched, MapSet.new())
     |> put_hide(MapSet.new())}
  end

  # The explicit save: the current selection sinks to every item's own
  # `auto_hide?` flag (`Vutuv.CvSelection.persist/3`), so the next visit — and
  # every direct print/download — starts from it. Only the owner can save; a
  # visitor's clicks belong to their session alone.
  def handle_event("save", _params, socket) do
    case CvSelection.persist(socket.assigns.user, socket.assigns.cv, socket.assigns.hide,
           contact_selections: socket.assigns.selected_contacts,
           entry_periods: socket.assigns.entry_periods,
           period_mode: socket.assigns.period,
           workplace_below_title: socket.assigns.workplace_below_title?,
           section_order: socket.assigns.section_order,
           original_section_order: socket.assigns.original_section_order,
           style: socket.assigns.style,
           templates: %{
             latex_template: socket.assigns.latex_template,
             html_template: socket.assigns.html_template,
             jsonresume_theme: socket.assigns.jsonresume_theme
           },
           ignore_auto_hide: socket.assigns.ignore_auto_hide?,
           density: socket.assigns.density,
           # The signing choice is only persisted while the installation can
           # actually sign: `sign_pdf?` resolves to false when the flag is
           # off, and storing that would opt the member out of a feature they
           # never saw switched off.
           sign_pdf:
             if(socket.assigns.pdf_signing_enabled?,
               do: socket.assigns.sign_pdf?,
               else: nil
             )
         ) do
      {:ok, _user} ->
        socket =
          socket
          |> assign(:persisted_workplace_below_title?, socket.assigns.workplace_below_title?)
          # The saved choices are now the persisted baseline, so the download
          # links drop the override params that merely repeated them.
          |> assign(:persisted_style, socket.assigns.style)
          |> assign(
            :persisted_ignore_auto_hide?,
            socket.assigns.ignore_auto_hide?
          )
          |> assign(:persisted_sign?, socket.assigns.sign_pdf?)
          |> assign(:persisted_density, socket.assigns.density)
          |> assign(:persisted_contact_selections, socket.assigns.selected_contacts)
          |> assign(
            :persisted_template_selections,
            %{
              latex_template: socket.assigns.latex_template,
              html_template: socket.assigns.html_template,
              jsonresume_theme: socket.assigns.jsonresume_theme
            }
          )

        # Recompute the download links now that the saved choices are the
        # persisted baseline, so the override params they merely repeated
        # (style, contacts, density, …) drop out immediately instead of
        # lingering until the next toggle.
        {:noreply,
         socket |> put_query() |> put_flash(:info, gettext("Selection saved to your CV items."))}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, gettext("Could not save the selection."))}
    end
  end

  @impl true
  def handle_async(:page_fit, {:ok, {generation, result}}, socket) do
    if generation == socket.assigns.page_fit_generation do
      {:noreply, assign(socket, :page_fit, result)}
    else
      {:noreply, socket}
    end
  end

  def handle_async(:page_fit, {:exit, _reason}, socket) do
    if socket.assigns.page_fit == :checking do
      {:noreply, assign(socket, :page_fit, {:error, :exit})}
    else
      {:noreply, socket}
    end
  end

  defp exact_page_fit(assigns) do
    cv = CV.apply_hide(assigns.cv, assigns.hide)
    source = exact_pdf_source(assigns.pdf_engine, cv, assigns)

    case Vutuv.CvPdf.render(source, assigns.pdf_engine) do
      {:ok, pdf} -> Vutuv.CvPdf.page_count(pdf)
      {:error, reason} -> {:error, reason}
    end
  rescue
    _error -> {:error, :exit}
  catch
    _kind, _reason -> {:error, :exit}
  end

  defp exact_pdf_source(:typst, cv, _assigns), do: CV.Typst.render(cv)

  defp exact_pdf_source(:latex, cv, assigns) do
    case Enum.find(assigns.latex_templates, &(&1.id == assigns.latex_template)) do
      %{body: body} -> CV.Template.render(cv, body, :latex)
      nil -> CV.Latex.render(cv)
    end
  end

  # The template/theme selectors (phases 5a/5c) plus the member's persisted
  # selections (batch 5): the saved choice starts the builder on it, kept only
  # while the id still names a template on offer (it may have been deleted
  # since). `persisted_template_selections` is the baseline the download links
  # diff against — a choice that merely repeats it needs no `?template=` param.
  defp assign_template_selections(socket, current_user, subject) do
    user_id = if current_user, do: current_user.id

    # Bound first, piped after: inside a pipeline `socket` still names the
    # original argument, so reading `socket.assigns.<key>` from a later step
    # would look in the pre-mount assigns.
    latex_templates = Vutuv.CvTemplates.list_available(user_id, "latex")
    html_templates = Vutuv.CvTemplates.list_available(user_id, "html")
    jsonresume_themes = JsonResumeTheme.themes_for(user_id)

    latex_template = persisted_template_id(subject, :cv_latex_template, latex_templates)
    html_template = persisted_template_id(subject, :cv_html_template, html_templates)
    jsonresume_theme = persisted_template_id(subject, :cv_jsonresume_theme, jsonresume_themes)

    socket
    |> assign(:latex_templates, latex_templates)
    |> assign(:html_templates, html_templates)
    |> assign(:jsonresume_themes, jsonresume_themes)
    |> assign(:latex_template, latex_template)
    |> assign(:html_template, html_template)
    |> assign(:jsonresume_theme, jsonresume_theme)
    |> assign(:persisted_template_selections, %{
      latex_template: latex_template,
      html_template: html_template,
      jsonresume_theme: jsonresume_theme
    })
  end

  # The member's persisted template/theme id, kept only when it still names a
  # template on offer.
  defp persisted_template_id(subject, column, available) do
    case subject && Map.get(subject, column) do
      id when is_binary(id) -> if Enum.any?(available, &(&1.id == id)), do: id, else: nil
      _ -> nil
    end
  end

  @doc """
  The include/exclude toggle at the heart of `handle_event("toggle", …)`, kept
  pure so both belt-and-braces guards are unit-testable without a giant CV: a
  `key` the current CV does not offer (`allowed_keys`) is ignored, an offered
  key flips, and the hide set is never grown past `@max_hide_keys` (F12).
  """
  def apply_toggle(hide, key, allowed_keys) do
    cond do
      not MapSet.member?(allowed_keys, key) -> hide
      MapSet.member?(hide, key) -> MapSet.delete(hide, key)
      MapSet.size(hide) >= @max_hide_keys -> hide
      true -> MapSet.put(hide, key)
    end
  end

  # Every key the loaded CV can legitimately toggle, built from the CV itself so
  # it always matches what the template renders: the identity fields, the section
  # and card heading keys, and every single entry/skill/link/qualification/
  # language/social-media id. Any other key is a no-op (F12). The CV is built
  # once at mount and never rebuilt for the socket's life, so this is computed
  # once too.
  # `nil` rather than a raise: this LiveView's own template reads `@user`, and a
  # CV of nobody renders nothing, which is the honest answer for a member the
  # site withholds. The controller that embeds it answers the real 403/410.
  defp visible_subject(nil, _viewer), do: nil

  defp visible_subject(profile_user_id, viewer) do
    case Accounts.get_user(profile_user_id) do
      %User{} = user -> if Moderation.profile_visible_to?(user, viewer), do: user
      nil -> nil
    end
  end

  defp allowed_keys(cv) do
    identity = for {key, _field} <- CV.identity_fields(), do: key
    card_keys = ~w(tags links qualifications languages publications social_media)
    section_keys = for section <- cv.sections, do: section.key

    entry_ids =
      Enum.flat_map(cv.sections, fn section -> Enum.map(section.entries, & &1.id) end) ++
        ids(cv.skills) ++
        ids(cv.links) ++
        ids(cv.qualifications) ++
        ids(cv.languages) ++
        ids(cv.publications) ++
        ids(cv.social_media)

    MapSet.new(identity ++ card_keys ++ section_keys ++ entry_ids)
  end

  defp ids(list), do: Enum.map(list, & &1.id)

  # Recompute the download query whenever the selection changes, so every
  # link in the render reflects the current include/exclude set. Persisting is
  # a separate, explicit step (the **Save** button) — toggling only stages.
  defp put_hide(socket, hide) do
    socket |> assign(:hide, hide) |> put_query()
  end

  defp put_style(socket, style), do: socket |> assign(:style, style) |> put_query()

  defp put_density(socket, density),
    do: socket |> assign(:density, density) |> rebuild_cv() |> put_query()

  defp put_period(socket, period) do
    socket |> assign(:period, period) |> rebuild_cv() |> put_query()
  end

  # Rebuild the preview CV from the member's data plus the staged builder
  # choices (per-entry date display and section order).
  defp rebuild_cv(socket) do
    cv =
      CV.build(socket.assigns.user,
        viewer: socket.assigns.current_user,
        photo: true,
        period: socket.assigns.period,
        entry_periods: socket.assigns.entry_periods,
        contact_selections: socket.assigns.selected_contacts,
        density: socket.assigns.density,
        workplace_below_title: socket.assigns.workplace_below_title?,
        locale: socket.assigns.locale
      )
      |> CV.apply_section_order(socket.assigns.section_order)

    socket
    |> assign(:cv, cv)
    |> reset_page_fit()
  end

  # Any change to the document (selection, density, engine, ordering, …)
  # invalidates the last exact page-fit result; a still-running check is
  # cancelled so a stale count can never land on the new selection.
  defp reset_page_fit(socket) do
    socket
    |> cancel_async(:page_fit)
    |> assign(:page_fit, nil)
    |> assign(:page_fit_generation, socket.assigns.page_fit_generation + 1)
  end

  defp put_pdf_engine(socket, engine),
    do: socket |> assign(:pdf_engine, engine) |> put_query()

  # The signing override rides in the PDF query only when the current choice
  # differs from the member's persisted one (`?sign=0` / `?sign=1`); an
  # unchanged choice keeps the clean URL and the controller falls back to the
  # persisted preference. Nothing rides along while the installation cannot
  # sign at all.
  defp put_sign_query(query, socket) do
    if socket.assigns.pdf_signing_enabled? do
      current = socket.assigns.sign_pdf?
      persisted = socket.assigns.persisted_sign?

      cond do
        not current and persisted -> Map.put(query, "sign", "0")
        current and not persisted -> Map.put(query, "sign", "1")
        true -> query
      end
    else
      query
    end
  end

  # The export query carried by every print/download link: the hide selection
  # and, for the HTML/print document, the chosen Wikipedia-style toggle. The
  # HTML/print links also carry the "ignore auto-hide" toggle: when on, the
  # keys hidden only because of persisted `auto_hide?` flags are left out of
  # the HTML selection (an explicitly toggled key stays hidden), and the
  # controller is told to ignore the flags instead of falling back to them.
  # Non-HTML formats always keep the full persisted selection.
  defp put_query(socket) do
    style = socket.assigns.style
    period = socket.assigns.period

    workplace_param =
      workplace_below_title_param(
        socket.assigns.workplace_below_title?,
        socket.assigns.persisted_workplace_below_title?
      )

    # Style and ignore-auto-hide ride in the query only when they differ from
    # the member's persisted choices (the controller falls back to those), the
    # same discipline as the workplace layout above. The persisted baselines
    # are assigns (not the user struct) so an explicit Save refreshes them.
    style_param =
      if style == socket.assigns.persisted_style, do: nil, else: Atom.to_string(style)

    ignore_param =
      if socket.assigns.ignore_auto_hide? == socket.assigns.persisted_ignore_auto_hide?,
        do: nil,
        else: if(socket.assigns.ignore_auto_hide?, do: "1", else: "0")

    preference_params =
      Map.merge(contact_query(socket), density_query(socket))

    query =
      query_map(socket.assigns.hide, style_param, period, nil, workplace_param)
      |> Map.merge(preference_params)

    html_query =
      query_map(html_hide(socket), style_param, period, ignore_param, workplace_param)
      |> Map.merge(preference_params)

    tex_query = Map.merge(query, template_param(socket, :latex_template))
    html_template_query = Map.merge(html_query, template_param(socket, :html_template))
    jsonresume_query = Map.merge(query, template_param(socket, :jsonresume_theme, "theme"))

    pdf_query =
      tex_query
      |> Map.merge(%{"engine" => Atom.to_string(socket.assigns.pdf_engine)})
      |> put_sign_query(socket)

    socket
    |> assign(:query, query)
    |> assign(:html_query, html_query)
    |> assign(:tex_query, tex_query)
    |> assign(:html_template_query, html_template_query)
    |> assign(:jsonresume_query, jsonresume_query)
    |> reset_page_fit()
    |> assign(
      :download_queries,
      %{
        "docx" => query,
        "odt" => query,
        "html" => html_template_query,
        "tex" => tex_query,
        "typst" => query,
        "pdf" => pdf_query,
        "json" => query,
        "jsonresume" => jsonresume_query
      }
    )
  end

  # The `?template=` / `?theme=` param a selector carries: the selection when
  # it differs from the member's persisted one, an explicit empty value when
  # the built-in renderer is chosen over a persisted template (the controller
  # reads `?template=` with no value as "built-in for this export"), and
  # nothing when the two agree — the controller falls back to the persisted
  # choice, so an unchanged selection keeps the clean URLs.
  defp template_param(socket, key, param \\ "template") do
    persisted = Map.get(socket.assigns.persisted_template_selections, key)
    current = Map.get(socket.assigns, key)

    cond do
      current != nil and current != persisted -> %{param => current}
      current == nil and persisted != nil -> %{param => ""}
      true -> %{}
    end
  end

  defp html_hide(socket) do
    if socket.assigns.ignore_auto_hide? do
      auto_only = MapSet.difference(socket.assigns.auto_hide, socket.assigns.touched)
      MapSet.difference(socket.assigns.hide, auto_only)
    else
      socket.assigns.hide
    end
  end

  # Contacts ride in every download link only when the staged selection differs
  # from the saved baseline, using the same clean-URL discipline as the other
  # preferences. An empty list is an explicit "none" and stays as `emails=`.
  defp contact_query(socket) do
    for {param, kind} <- [
          {"emails", "email"},
          {"phones", "phone"},
          {"addresses", "address"}
        ],
        current = Map.get(socket.assigns.selected_contacts, kind, []),
        persisted = Map.get(socket.assigns.persisted_contact_selections, kind, []),
        current != persisted,
        into: %{} do
      {param, Enum.join(current, ",")}
    end
  end

  defp density_query(socket) do
    if socket.assigns.density == socket.assigns.persisted_density do
      %{}
    else
      %{"density" => Atom.to_string(socket.assigns.density)}
    end
  end

  # `style_param` / `ignore_param` arrive pre-resolved (nil = the choice
  # matches the member's persisted one and needs no override param).
  defp query_map(hide, style_param, period, ignore_param, workplace_param) do
    %{
      "hide" =>
        if(MapSet.size(hide) == 0,
          do: nil,
          else: hide |> Enum.sort() |> Enum.join(",")
        ),
      "style" => style_param,
      "period" => if(period == :seasons, do: "seasons"),
      "workplace_below_title" => workplace_param,
      "ignore_auto_hide" => ignore_param
    }
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
    |> Map.new()
  end

  # Only carry the layout choice in download links when it differs from the
  # member's persisted setting: the controller falls back to that setting, so
  # an unchanged choice keeps the clean queryless URLs.
  defp workplace_below_title_param(current, persisted) when current == persisted, do: nil
  defp workplace_below_title_param(true, false), do: "1"
  defp workplace_below_title_param(false, true), do: "0"

  defp style_from_params(%{"style" => style}), do: style_from_string(style)
  defp style_from_params(_params), do: nil

  defp initial_density(params, session, user) do
    density_from_params(params) || density_from_session(session) || persisted_density(user)
  end

  defp density_from_params(%{"density" => density}), do: density_from_string(density)
  defp density_from_params(_params), do: nil

  defp density_from_session(session), do: density_from_string(session["density"])

  defp density_from_string("standard"), do: :standard
  defp density_from_string("compact"), do: :compact
  defp density_from_string(_density), do: nil

  defp persisted_density(user) do
    if is_map(user) and Map.get(user, :cv_density) == "compact",
      do: :compact,
      else: :standard
  end

  # The controller embeds this LiveView, so the query parameter arrives in the
  # session map rather than the router params.
  defp style_from_session(session), do: style_from_string(session["style"])

  defp ignore_auto_hide_from_params(%{"ignore_auto_hide" => value}),
    do: truthy_flag(value)

  defp ignore_auto_hide_from_params(_params), do: nil

  defp ignore_auto_hide_from_session(session),
    do: truthy_flag(session["ignore_auto_hide"])

  defp truthy_flag(value) when value in ["1", "true", true], do: true
  defp truthy_flag(_value), do: false

  defp workplace_below_title_from_params(%{"workplace_below_title" => value}),
    do: boolean_flag(value)

  defp workplace_below_title_from_params(_params), do: nil

  defp workplace_below_title_from_session(session),
    do: boolean_flag(session["workplace_below_title"])

  # Name-qualify the tab/OpenGraph title and give the CV page its own
  # OpenGraph description, so a shared link reads as "<Name>'s Lebenslauf",
  # not the generic site pitch. A member who hid their title from logged-out
  # visitors keeps the name out of the head too: the title falls back to the
  # bare "CV" and the back-link to their username.
  defp header_names(user, current_user) do
    title_visible? = User.profile_title_visible?(user, current_user)
    name = if title_visible?, do: full_name(user), else: user.username
    head_name = if title_visible?, do: full_name(user), else: nil

    %{name: name, head_name: head_name}
  end

  defp initial_period(params, session, user) do
    period_from_params(params) || period_from_session(session) || persisted_period(user) ||
      :months
  end

  defp initial_workplace_below_title(params, session, user) do
    persisted? = Map.get(user, :cv_workplace_below_title?) == true

    value =
      [
        workplace_below_title_from_params(params),
        workplace_below_title_from_session(session),
        persisted?
      ]
      |> Enum.find(&is_boolean/1)

    {value, persisted?}
  end

  # Request param > session (the controller passes `?sign=`) > the member's
  # persisted preference (batch 5, shipped default "sign") > the installation
  # gate: with the flag off nothing is signed, whatever the choice.
  defp initial_sign(params, session, signing_enabled?, user) do
    explicit_sign =
      case sign_from_params(params) do
        nil -> sign_from_session(session)
        value -> value
      end

    choice = if is_nil(explicit_sign), do: persisted_sign(user), else: explicit_sign
    signing_enabled? and choice
  end

  # The persisted baselines the download-query diff compares against (nil
  # subject reads as the shipped defaults).
  defp persisted_style(%{cv_style: "wikipedia"}), do: :wikipedia
  defp persisted_style(_user), do: :classic

  defp persisted_ignore_auto_hide?(%{cv_ignore_auto_hide?: true}), do: true
  defp persisted_ignore_auto_hide?(_user), do: false

  defp persisted_sign(%{cv_sign_pdf?: false}), do: false
  defp persisted_sign(_user), do: true

  defp subject_owner?(current_user, user) do
    is_struct(current_user, User) and is_struct(user, User) and current_user.id == user.id
  end

  # The selection starts from the per-item `auto_hide?` flags every toggle
  # sinks to (`Vutuv.CvSelection`) — for the member and for a visitor alike,
  # so the builder agrees with a direct print/download. It is filtered
  # against the keys this CV actually offers, so a deleted entry or a forged
  # row hides nothing.
  defp initial_hide(cv, user) do
    cv
    |> CvSelection.hide_keys(user)
    |> MapSet.intersection(allowed_keys(cv))
    |> MapSet.to_list()
    |> Enum.take(@max_hide_keys)
    |> MapSet.new()
  end

  defp boolean_flag(value) when value in ["1", "true", true], do: true
  defp boolean_flag(value) when value in ["0", "false", false], do: false
  defp boolean_flag(_value), do: nil

  defp sign_from_params(%{"sign" => value}), do: boolean_flag(value)
  defp sign_from_params(_params), do: nil

  defp sign_from_session(session), do: boolean_flag(session["sign"])

  defp style_from_string("wikipedia"), do: :wikipedia
  defp style_from_string("classic"), do: :classic
  defp style_from_string(_style), do: nil

  defp period_from_params(%{"period" => period}), do: period_from_string(period)
  defp period_from_params(_params), do: nil

  defp period_from_session(session), do: period_from_string(session["period"])

  defp persisted_period(%{cv_period_mode: mode}), do: period_from_string(mode)
  defp persisted_period(_user), do: nil

  defp period_from_string("seasons"), do: :seasons
  defp period_from_string("months"), do: :months
  defp period_from_string(_period), do: nil

  defp engine_from_params(%{"engine" => engine}), do: engine_from_string(engine)
  defp engine_from_params(_params), do: nil

  defp engine_from_session(session), do: engine_from_string(session["engine"])

  defp engine_from_string("latex"), do: :latex
  defp engine_from_string("typst"), do: :typst
  defp engine_from_string(_engine), do: nil

  # Request param > session (the controller passes `?engine=`) > the member's
  # persisted default > shipped default. A host that lacks the chosen engine
  # falls back to the first one it can compile so the builder never links a
  # guaranteed 404.
  defp resolve_pdf_engine(params, session, user, supported) do
    wanted =
      engine_from_params(params) ||
        engine_from_session(session) ||
        persisted_pdf_engine(user)

    cond do
      supported == [] -> wanted
      wanted in supported -> wanted
      true -> hd(supported)
    end
  end

  defp persisted_pdf_engine(nil),
    do: engine_from_string(Vutuv.Prefs.default(:cv_pdf_engine)) || :latex

  defp persisted_pdf_engine(user),
    do: engine_from_string(Vutuv.Prefs.get(user, :cv_pdf_engine)) || :latex

  defp pdf_engine_label(:latex), do: gettext("LaTeX")
  defp pdf_engine_label(:typst), do: gettext("Typst")

  defp shown?(hide, key), do: not MapSet.member?(hide, key)

  defp style_button_class(true),
    do: "rounded-md bg-brand-600 px-3 py-1 text-xs font-medium text-white"

  defp style_button_class(false),
    do:
      "rounded-md px-3 py-1 text-xs font-medium text-slate-600 hover:text-slate-900 dark:text-slate-300 dark:hover:text-white"

  # The identity fields that have a value, as `{key, label, preview}` rows.
  # The member's own builder reads the contact toggles from their own rows
  # (the CV map only carries what this viewer may see), so an address they hid
  # from the CV still offers the toggle — unticked — to bring it back.
  defp identity_rows(cv, user, owner?) do
    skip = if owner?, do: MapSet.new(~w(email phone address)), else: MapSet.new()

    base =
      for {key, field} <- CV.identity_fields(),
          key not in skip,
          value = Map.fetch!(cv, field),
          present?(value) do
        {key, identity_label(key), identity_preview(key, value, Map.get(cv, :lie, :strip))}
      end

    if owner?, do: base ++ contact_rows(user), else: base
  end

  defp contact_rows(user) do
    [
      contact_row(user.emails, "email"),
      contact_row(user.phone_numbers, "phone"),
      contact_row(user.addresses, "address")
    ]
    |> Enum.reject(&is_nil/1)
  end

  # The builder's starting contact selection per kind. A request/session query
  # override wins when valid for this member, else the saved selection.
  defp initial_contact_selections(persisted, params, session, user) do
    for {param, kind} <- [
          {"emails", "email"},
          {"phones", "phone"},
          {"addresses", "address"}
        ],
        into: persisted do
      case contact_param(params, session, param) do
        nil -> {kind, Map.get(persisted, kind, [])}
        raw -> {kind, selected_contact_ids_from(raw, contact_rows_for(user, kind))}
      end
    end
  end

  # An embedded `live_render` mounts the builder with the `:not_mounted_at_router`
  # atom in place of `params`, and the controller carries the query choices in
  # the `session` map. Both lookups are guarded so a non-map reads as "absent",
  # exactly like the other `*_from_params`/`*_from_session` helpers do with
  # their catch-all pattern clauses.
  defp contact_param(params, session, param) do
    case fetch_contact(params, param) do
      {:ok, value} ->
        value

      :error ->
        case fetch_contact(session, param) do
          {:ok, value} -> value
          :error -> nil
        end
    end
  end

  defp fetch_contact(map, key) when is_map(map), do: Map.fetch(map, key)
  defp fetch_contact(_not_a_map, _key), do: :error

  defp selected_contact_ids_from(raw, rows) do
    wanted = raw |> split_contact_ids() |> MapSet.new()
    rows |> Enum.map(& &1.id) |> Enum.filter(&MapSet.member?(wanted, &1))
  end

  defp split_contact_ids(value) when is_list(value),
    do: Enum.flat_map(value, &split_contact_ids/1)

  defp split_contact_ids(value) when is_binary(value) do
    value
    |> String.split(",", trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp split_contact_ids(_value), do: []

  # Apply a section's date-display choice. Default/Months/Seasons stage the
  # same value across the section's entries; Per-item keeps any staged values
  # and merely reveals each entry's own dropdown.
  defp apply_section_period(section, "per_item", per_item_sections, entry_periods) do
    {MapSet.put(per_item_sections, section.key), entry_periods}
  end

  defp apply_section_period(section, mode, per_item_sections, entry_periods) do
    value = if mode in ["months", "seasons"], do: mode, else: nil

    entry_periods =
      Enum.reduce(section.entries, entry_periods, fn entry, acc ->
        Map.put(acc, entry.id, value)
      end)

    {MapSet.delete(per_item_sections, section.key), entry_periods}
  end

  defp section_period_mode(entry_periods, per_item_sections, section) do
    cond do
      MapSet.member?(per_item_sections, section.key) ->
        "per_item"

      section.entries == [] ->
        "default"

      true ->
        values =
          Enum.map(section.entries, &Map.get(entry_periods, &1.id, &1[:period_choice]))

        case Enum.uniq(values) do
          [nil] -> "default"
          ["months"] -> "months"
          ["seasons"] -> "seasons"
          _ -> "per_item"
        end
    end
  end

  defp entry_period_value(entry_periods, entry),
    do: Map.get(entry_periods, entry.id, entry[:period_choice]) || ""

  # The builder's starting contact selection per kind. An explicit saved
  # array wins; a legacy single pointer starts with that row; otherwise every
  # row is selected (the historical multi-contact HTML default).
  defp load_contact_selections(user) do
    for {kind, array_column, legacy_column} <- [
          {"email", :cv_email_ids, :cv_primary_email_id},
          {"phone", :cv_phone_ids, :cv_primary_phone_id},
          {"address", :cv_address_ids, :cv_primary_address_id}
        ],
        into: %{} do
      ids = user |> contact_rows_for(kind) |> Enum.map(& &1.id)
      {kind, selected_contact_ids(user, ids, array_column, legacy_column)}
    end
  end

  defp selected_contact_ids(user, ids, array_column, legacy_column) do
    case Map.get(user, array_column) do
      list when is_list(list) ->
        Enum.filter(ids, &(&1 in list))

      _ ->
        legacy_contact_ids(ids, Map.get(user, legacy_column))
    end
  end

  defp legacy_contact_ids(ids, legacy) when is_binary(legacy),
    do: Enum.filter(ids, &(&1 == legacy))

  defp legacy_contact_ids(ids, _legacy), do: ids

  defp contact_rows_for(user, "email"), do: user.emails
  defp contact_rows_for(user, "phone"), do: user.phone_numbers
  defp contact_rows_for(user, "address"), do: user.addresses

  # `{key, label, preview}` for one contact kind, or nil when the member has no
  # row of that kind at all. Hidden reads as "every row of the kind flagged".
  defp contact_row([], _key), do: nil

  defp contact_row(rows, key) do
    {key, identity_label(key), contact_preview(key, rows)}
  end

  defp contact_preview("email", rows), do: rows |> hd() |> Map.get(:value)

  defp contact_preview("phone", rows),
    do: rows |> hd() |> Map.get(:value) |> Phone.display()

  # A one-line hint beside the toggle — the label carries the rest of the
  # address, which lives on the entry itself. The fields are named in the order
  # they should read (a `Map.take/2` would iterate them in term order).
  defp contact_preview("address", rows) do
    address = hd(rows)

    [:description, :line_1, :city]
    |> Enum.map(&Map.get(address, &1))
    |> Enum.filter(&present?/1)
    |> Enum.join(", ")
  end

  # One radio row's label in the owner-only contact picker. The address carries
  # the same description/street/city hint the kind toggle previews; the CV
  # document itself still only exports the coarse location.
  defp contact_option_label("email", row), do: row.value

  defp contact_option_label("phone", row), do: Phone.display(row.value)

  defp contact_option_label("address", row) do
    [:description, :line_1, :city]
    |> Enum.map(&Map.get(row, &1))
    |> Enum.filter(&present?/1)
    |> Enum.join(", ")
  end

  defp present?(nil), do: false
  defp present?([]), do: false
  defp present?(_value), do: true

  defp identity_label("name"), do: gettext("Name")
  defp identity_label("photo"), do: gettext("Photo")
  # "Tagline" is what the profile basics form calls the headline field.
  defp identity_label("headline"), do: gettext("Tagline")
  defp identity_label("email"), do: gettext("Email address")
  defp identity_label("phone"), do: gettext("Phone number")
  defp identity_label("address"), do: gettext("Address")
  defp identity_label("url"), do: gettext("Profile link")
  defp identity_label("birthdate"), do: gettext("Date of birth")

  # A short preview of the field's value beside its toggle (the photo has no
  # text, so its label carries the meaning).
  defp identity_preview("photo", _value, _lie), do: nil
  defp identity_preview("address", lines, _lie), do: Enum.join(lines, ", ")
  # The headline is Markdown, shown as text like the entry hints below, and
  # follows the member's CV lie preference so the hint matches the download.
  defp identity_preview("headline", headline, lie),
    do: MarkdownBlocks.plain(headline, lie: lie)

  defp identity_preview(_key, value, _lie), do: value

  # Every viewer is offered every format: they all render the same public CV
  # (the private email resolves per viewer in VutuvWeb.CV), so none is gated.
  # The PDF button appears only where the host can compile it (phase 5b: the
  # Tectonic capability probe), and the themed JSON Resume HTML (phase 5c)
  # joins the canonical `.json` download.
  @formats [
    {"Word (.docx)", "docx"},
    {"OpenDocument (.odt)", "odt"},
    {"HTML", "html"},
    {"LaTeX (.tex)", "tex"},
    {"Typst (.typ)", "typst"},
    {"JSON Resume", "json"},
    {"JSON Resume (HTML)", "jsonresume"}
  ]

  @pdf_format {"PDF (.pdf)", "pdf"}

  # PDF first when the host can compile it (batch-5 instruction): the
  # print-ready format leads the download panel; without an engine the list
  # is unchanged.
  defp download_formats(pdf_supported?) do
    if pdf_supported? do
      [@pdf_format | @formats]
    else
      @formats
    end
  end

  # The linked "jsonresume.org" in the download hint. The sentence around it is
  # developer/translator text and the target is a constant, so the whole line is
  # rendered with raw/1 (no user input) — this is the safe HTML for the link.
  defp jsonresume_link do
    ~s(<a href="https://jsonresume.org" target="_blank" rel="noopener" class="underline hover:text-brand-700 dark:hover:text-brand-300">jsonresume.org</a>)
  end

  # The include/exclude heading toggle shared by every CV card (each section,
  # the Tags card, the Links card): a checkbox that dims its card when unchecked.
  attr(:hide, :any, required: true)
  attr(:key, :string, required: true)
  slot(:inner_block, required: true)

  defp heading_toggle(assigns) do
    ~H"""
    <label class={[
      "flex cursor-pointer items-center gap-3",
      shown?(@hide, @key) || "opacity-50"
    ]}>
      <input
        type="checkbox"
        class={checkbox_class()}
        checked={shown?(@hide, @key)}
        phx-click="toggle"
        phx-value-key={@key}
      />
      <.section_title>{render_slot(@inner_block)}</.section_title>
    </label>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="py-6">
      <div class="mb-4">
        <.link
          navigate={~p"/#{@user}"}
          class="text-sm font-medium text-slate-600 hover:text-brand-700 dark:text-slate-400 dark:hover:text-brand-300"
        >
          ‹ {@display_name}
        </.link>
        <h1 class="mt-1 text-2xl font-bold text-slate-900 dark:text-white">{gettext("CV")}</h1>
      </div>

      <div class="grid gap-6 md:grid-cols-3">
        <div class="min-w-0 space-y-4 md:col-span-2">
          <.card>
            <p class="text-sm text-slate-600 dark:text-slate-400">
              {gettext(
                "Pick what to include. Untick single entries or whole sections, or anonymize the CV by hiding the name, photo and contact details."
              )}
            </p>
            <div class="mt-4 flex flex-wrap gap-2">
              <.button id="cv-anonymize" variant="secondary" phx-click="anonymize">
                {gettext("Anonymize")}
              </.button>
              <.button id="cv-reset" variant="ghost" phx-click="reset">
                {gettext("Reset")}
              </.button>
            </div>

            <%!-- The explicit save: the selection sinks to every item's own
            `auto_hide?` flag, so the next visit — and every direct
            print/download — starts from it. A visitor never sees the button;
            their clicks belong to their session alone. --%>
            <.button :if={@owner?} id="cv-save" variant="secondary" phx-click="save" class="mt-3">
              {gettext("Save selection")}
            </.button>
          </.card>

          <.card>
            <.section_title class="mb-3">{gettext("Header")}</.section_title>
            <div class="space-y-1">
              <label
                :for={{key, label, preview} <- identity_rows(@cv, @user, @owner?)}
                class={[
                  "flex cursor-pointer items-baseline gap-3 rounded-lg px-2 py-1.5",
                  shown?(@hide, key) || "opacity-40"
                ]}
              >
                <input
                  type="checkbox"
                  class={checkbox_class()}
                  checked={shown?(@hide, key)}
                  phx-click="toggle"
                  phx-value-key={key}
                />
                <span class="w-28 shrink-0 text-sm font-medium text-slate-900 dark:text-slate-100">
                  {label}
                </span>
                <img
                  :if={key == "photo"}
                  src={@cv.photo}
                  alt=""
                  class="h-10 w-10 shrink-0 self-center rounded object-cover ring-1 ring-slate-200 dark:ring-slate-700"
                />
                <span :if={preview} class="min-w-0 truncate text-sm text-slate-600 dark:text-slate-400">
                  {preview}
                </span>
              </label>
            </div>
          </.card>

          <%!-- The member's chosen contact per kind (todo #15). The CV's own
          include/exclude toggle above still decides whether the kind appears at
          all; this picks **which** row the single-value formats (and the first
          HTML entry) carry. Staged until **Save**, like every other builder
          choice. --%>
          <.card :if={@owner?} id="cv-contact-details">
            <.section_title class="mb-1">{gettext("CV contact details")}</.section_title>
            <p class="text-sm text-slate-600 dark:text-slate-400">
              {gettext(
                "Choose which email addresses, phone numbers and addresses your CV exports. Tick every contact you want to include."
              )}
            </p>

            <div :for={kind <- ~w(email phone address)} class="mt-4">
              <% rows = contact_rows_for(@user, kind) %>
              <div :if={rows != []}>
                <span class="text-xs font-medium text-slate-700 dark:text-slate-300">
                  {identity_label(kind)}
                </span>

                <label
                  :for={row <- rows}
                  class="mt-1 flex cursor-pointer items-baseline gap-2 text-sm text-slate-700 dark:text-slate-300"
                >
                  <input
                    type="checkbox"
                    name={"cv-contact-#{kind}"}
                    class={checkbox_class()}
                    checked={row.id in Map.get(@selected_contacts, kind, [])}
                    phx-click="toggle_contact"
                    phx-value-kind={kind}
                    phx-value-id={row.id}
                  />
                  <span class="min-w-0 truncate">{contact_option_label(kind, row)}</span>
                </label>
              </div>
            </div>
          </.card>

          <.card :for={{section, index} <- Enum.with_index(@cv.sections)}>
            <div class="flex items-start justify-between gap-3">
              <.heading_toggle hide={@hide} key={section.key}>{section.heading}</.heading_toggle>
              <div :if={@owner?} class="flex shrink-0 items-center gap-2">
                <%!-- Section-wide date display: Default inherits the global
                choice, Months/Seasons apply to every entry, Per-item reveals
                the per-entry dropdowns below. --%>
                <form
                  :if={section.entries != []}
                  id={"cv-section-period-form-#{section.key}"}
                  phx-change="section_period"
                  phx-value-key={section.key}
                >
                  <label class="sr-only" for={"cv-section-period-#{section.key}"}>
                    {gettext("Dates for %{section}", section: section.heading)}
                  </label>
                  <select
                    id={"cv-section-period-#{section.key}"}
                    name="mode"
                    class="rounded-md border border-slate-300 bg-white px-2 py-1 text-xs text-slate-700 dark:border-slate-600 dark:bg-slate-800 dark:text-slate-200"
                    title={gettext("Seasons write e.g. “Winter 2026” instead of a month range.")}
                  >
                    <option
                      value="default"
                      selected={
                        section_period_mode(@entry_periods, @per_item_sections, section) ==
                          "default"
                      }
                    >
                      {gettext("Default")}
                    </option>
                    <option
                      value="months"
                      selected={
                        section_period_mode(@entry_periods, @per_item_sections, section) ==
                          "months"
                      }
                    >
                      {gettext("Months")}
                    </option>
                    <option
                      value="seasons"
                      selected={
                        section_period_mode(@entry_periods, @per_item_sections, section) ==
                          "seasons"
                      }
                    >
                      {gettext("Seasons")}
                    </option>
                    <option
                      value="per_item"
                      selected={
                        section_period_mode(@entry_periods, @per_item_sections, section) ==
                          "per_item"
                      }
                    >
                      {gettext("Per-item")}
                    </option>
                  </select>
                </form>
                <%!-- Move the whole section (todo #14). The owner only; the
                preview re-orders at once and **Save** persists it. --%>
                <div class="flex items-center gap-1">
                  <button
                    type="button"
                    id={"cv-move-section-#{section.key}-up"}
                    phx-click="move_section"
                    phx-value-key={section.key}
                    phx-value-dir="up"
                    disabled={index == 0}
                    aria-label={gettext("Move section up")}
                    class="rounded px-1.5 py-0.5 text-slate-600 hover:bg-slate-100 disabled:opacity-30 dark:text-slate-300 dark:hover:bg-slate-800"
                  >
                    ↑
                  </button>
                  <button
                    type="button"
                    id={"cv-move-section-#{section.key}-down"}
                    phx-click="move_section"
                    phx-value-key={section.key}
                    phx-value-dir="down"
                    disabled={index == length(@cv.sections) - 1}
                    aria-label={gettext("Move section down")}
                    class="rounded px-1.5 py-0.5 text-slate-600 hover:bg-slate-100 disabled:opacity-30 dark:text-slate-300 dark:hover:bg-slate-800"
                  >
                    ↓
                  </button>
                </div>
              </div>
            </div>
            <div class={["mt-3 space-y-2", shown?(@hide, section.key) || "opacity-40"]}>
              <div
                :for={entry <- section.entries}
                class={[
                  "flex items-start gap-2 rounded-lg px-2 py-1.5",
                  shown?(@hide, entry.id) || "line-through opacity-50"
                ]}
              >
                <label class="flex min-w-0 flex-1 cursor-pointer items-baseline gap-3">
                  <input
                    type="checkbox"
                    class={checkbox_class()}
                    checked={shown?(@hide, entry.id)}
                    phx-click="toggle"
                    phx-value-key={entry.id}
                  />
                  <span class="min-w-0">
                    <span class="text-sm font-semibold text-slate-900 dark:text-slate-100">
                      {[entry.title, entry.organization] |> Enum.filter(& &1) |> Enum.join(", ")}
                    </span>
                    <span :if={entry.period} class="ml-2 text-xs text-slate-600 dark:text-slate-400">
                      {entry.period}
                    </span>
                    <span
                      :if={entry.description}
                      class="mt-0.5 block truncate text-xs text-slate-600 dark:text-slate-400"
                    >
                      {MarkdownBlocks.plain(entry.description,
                        lie: Map.get(@cv, :lie, :strip)
                      )}
                    </span>
                  </span>
                </label>

                <%!-- Per-entry date display, revealed only when the section
                is in Per-item mode. The styled dropdown replaces the old
                always-visible segmented trio; Default inherits the section/
                global choice. --%>
                <form
                  :if={
                    @owner? and
                      section_period_mode(@entry_periods, @per_item_sections, section) ==
                        "per_item"
                  }
                  id={"cv-entry-period-form-#{entry.id}"}
                  phx-change="entry_period"
                  phx-value-id={entry.id}
                  class="shrink-0"
                >
                  <label class="sr-only" for={"cv-entry-period-#{entry.id}"}>
                    {gettext("Dates for %{title}", title: entry.title)}
                  </label>
                  <select
                    id={"cv-entry-period-#{entry.id}"}
                    name="period"
                    class="rounded-md border border-slate-300 bg-white px-2 py-1 text-xs text-slate-700 dark:border-slate-600 dark:bg-slate-800 dark:text-slate-200"
                    title={gettext("Seasons write e.g. “Winter 2026” instead of a month range.")}
                  >
                    <option
                      value=""
                      selected={entry_period_value(@entry_periods, entry) == ""}
                    >
                      {gettext("Default")}
                    </option>
                    <option
                      value="months"
                      selected={entry_period_value(@entry_periods, entry) == "months"}
                    >
                      {gettext("Months")}
                    </option>
                    <option
                      value="seasons"
                      selected={entry_period_value(@entry_periods, entry) == "seasons"}
                    >
                      {gettext("Seasons")}
                    </option>
                  </select>
                </form>
              </div>
            </div>
          </.card>

          <.card :if={@cv.skills != []}>
            <.heading_toggle hide={@hide} key="tags">{gettext("Tags")}</.heading_toggle>
            <div class={["mt-3 flex flex-wrap gap-2", shown?(@hide, "tags") || "opacity-40"]}>
              <button
                :for={skill <- @cv.skills}
                type="button"
                phx-click="toggle"
                phx-value-key={skill.id}
                class={[
                  "inline-flex items-center gap-1.5 rounded-lg px-3 py-1.5 text-sm font-medium",
                  if(shown?(@hide, skill.id),
                    do: "bg-brand-50 text-brand-700 dark:bg-brand-800/60 dark:text-brand-100",
                    else: "bg-slate-100 text-slate-500 line-through dark:bg-slate-800 dark:text-slate-400"
                  )
                ]}
              >
                {skill.name}
              </button>
            </div>
          </.card>

          <.card :if={@cv.links != []}>
            <.heading_toggle hide={@hide} key="links">{gettext("Links")}</.heading_toggle>
            <div class={["mt-3 space-y-1", shown?(@hide, "links") || "opacity-40"]}>
              <label
                :for={link <- @cv.links}
                class={[
                  "flex cursor-pointer items-baseline gap-3 rounded-lg px-2 py-1.5",
                  shown?(@hide, link.id) || "line-through opacity-50"
                ]}
              >
                <input
                  type="checkbox"
                  class={checkbox_class()}
                  checked={shown?(@hide, link.id)}
                  phx-click="toggle"
                  phx-value-key={link.id}
                />
                <span class="min-w-0 truncate text-sm text-slate-700 dark:text-slate-300">
                  <span :if={link.label} class="font-medium">{link.label}: </span>{link.url}
                </span>
              </label>
            </div>
          </.card>

          <.card :if={@cv.qualifications != []}>
            <.heading_toggle hide={@hide} key="qualifications">
              {gettext("Certificates & Licenses")}
            </.heading_toggle>
            <div class={["mt-3 space-y-1", shown?(@hide, "qualifications") || "opacity-40"]}>
              <label
                :for={qualification <- @cv.qualifications}
                class={[
                  "flex cursor-pointer items-baseline gap-3 rounded-lg px-2 py-1.5",
                  shown?(@hide, qualification.id) || "line-through opacity-50"
                ]}
              >
                <input
                  type="checkbox"
                  class={checkbox_class()}
                  checked={shown?(@hide, qualification.id)}
                  phx-click="toggle"
                  phx-value-key={qualification.id}
                />
                <span class="text-sm text-slate-700 dark:text-slate-300">
                  {qualification.label}
                </span>
              </label>
            </div>
          </.card>

          <.card :if={@cv.languages != []}>
            <.heading_toggle hide={@hide} key="languages">{gettext("Languages")}</.heading_toggle>
            <div class={["mt-3 space-y-1", shown?(@hide, "languages") || "opacity-40"]}>
              <label
                :for={language <- @cv.languages}
                class={[
                  "flex cursor-pointer items-baseline gap-3 rounded-lg px-2 py-1.5",
                  shown?(@hide, language.id) || "line-through opacity-50"
                ]}
              >
                <input
                  type="checkbox"
                  class={checkbox_class()}
                  checked={shown?(@hide, language.id)}
                  phx-click="toggle"
                  phx-value-key={language.id}
                />
                <span class="text-sm text-slate-700 dark:text-slate-300">
                  <span class="font-medium">{language.name}</span>: {language.fluency}
                </span>
              </label>
            </div>
          </.card>

          <.card :if={@cv.publications != []}>
            <.heading_toggle hide={@hide} key="publications">{gettext("Publications")}</.heading_toggle>
            <div class={["mt-3 space-y-1", shown?(@hide, "publications") || "opacity-40"]}>
              <label
                :for={publication <- @cv.publications}
                class={[
                  "flex cursor-pointer items-baseline gap-3 rounded-lg px-2 py-1.5",
                  shown?(@hide, publication.id) || "line-through opacity-50"
                ]}
              >
                <input
                  type="checkbox"
                  class={checkbox_class()}
                  checked={shown?(@hide, publication.id)}
                  phx-click="toggle"
                  phx-value-key={publication.id}
                />
                <span class="text-sm text-slate-700 dark:text-slate-300">
                  {publication.label}
                </span>
              </label>
            </div>
          </.card>

          <.card :if={@cv.social_media != []}>
            <.heading_toggle hide={@hide} key="social_media">{gettext("Profiles")}</.heading_toggle>
            <div class={["mt-3 space-y-1", shown?(@hide, "social_media") || "opacity-40"]}>
              <label
                :for={account <- @cv.social_media}
                class={[
                  "flex cursor-pointer items-baseline gap-3 rounded-lg px-2 py-1.5",
                  shown?(@hide, account.id) || "line-through opacity-50"
                ]}
              >
                <input
                  type="checkbox"
                  class={checkbox_class()}
                  checked={shown?(@hide, account.id)}
                  phx-click="toggle"
                  phx-value-key={account.id}
                />
                <span class="min-w-0 truncate text-sm text-slate-700 dark:text-slate-300">
                  <span class="font-medium">{account[:network] || account.provider}:</span> {account.handle}
                </span>
              </label>
            </div>
          </.card>
        </div>

        <%!-- On a phone the download panel leads (order-first); at md+ it
        returns to the right column. --%>
        <aside class="order-first space-y-4 md:order-none">
          <.card>
            <.section_title class="mb-1">{gettext("Download")}</.section_title>
            <p class="mb-4 text-xs text-slate-600 dark:text-slate-400">
              {gettext("Every download reflects the parts you selected.")}
            </p>
            <div class="mb-4">
              <span class="text-xs font-medium text-slate-700 dark:text-slate-300">
                {gettext("Print / HTML style")}
              </span>
              <div class="mt-1.5 inline-flex rounded-lg bg-slate-100 p-0.5 dark:bg-slate-800">
                <button
                  type="button"
                  id="cv-style-classic"
                  phx-click="style"
                  phx-value-style="classic"
                  aria-pressed={to_string(@style == :classic)}
                  class={style_button_class(@style == :classic)}
                >
                  {gettext("Classic")}
                </button>
                <button
                  type="button"
                  id="cv-style-wikipedia"
                  phx-click="style"
                  phx-value-style="wikipedia"
                  aria-pressed={to_string(@style == :wikipedia)}
                  class={style_button_class(@style == :wikipedia)}
                >
                  {gettext("Wikipedia")}
                </button>
              </div>
            </div>
            <div class="mb-4">
              <span class="text-xs font-medium text-slate-700 dark:text-slate-300">
                {gettext("Density")}
              </span>
              <div
                class="mt-1.5 inline-flex rounded-lg bg-slate-100 p-0.5 dark:bg-slate-800"
                title={gettext("Standard leaves more breathing room; 1-page CV uses tighter spacing.")}
              >
                <button
                  type="button"
                  id="cv-density-standard"
                  phx-click="density"
                  phx-value-density="standard"
                  aria-pressed={to_string(@density == :standard)}
                  class={style_button_class(@density == :standard)}
                >
                  {gettext("Standard")}
                </button>
                <button
                  type="button"
                  id="cv-density-compact"
                  phx-click="density"
                  phx-value-density="compact"
                  aria-pressed={to_string(@density == :compact)}
                  class={style_button_class(@density == :compact)}
                >
                  {gettext("1-page CV")}
                </button>
              </div>
            </div>
            <div class="mb-4">
              <span class="text-xs font-medium text-slate-700 dark:text-slate-300">
                {gettext("Dates")}
              </span>
              <%!-- The same clean segmented control as the style / PDF-engine
              pickers; the seasons explanation rides as a tooltip instead of a
              paragraph that made this block look cluttered. --%>
              <div
                class="mt-1.5 inline-flex rounded-lg bg-slate-100 p-0.5 dark:bg-slate-800"
                title={gettext("Seasons write e.g. “Winter 2026” instead of a month range.")}
              >
                <button
                  type="button"
                  id="cv-period-months"
                  phx-click="period"
                  phx-value-period="months"
                  aria-pressed={to_string(@period == :months)}
                  class={style_button_class(@period == :months)}
                >
                  {gettext("Months")}
                </button>
                <button
                  type="button"
                  id="cv-period-seasons"
                  phx-click="period"
                  phx-value-period="seasons"
                  aria-pressed={to_string(@period == :seasons)}
                  class={style_button_class(@period == :seasons)}
                >
                  {gettext("Seasons")}
                </button>
              </div>
            </div>
            <div class="mb-4">
              <label class="flex cursor-pointer items-start gap-2 text-xs text-slate-600 dark:text-slate-400">
                <input
                  type="checkbox"
                  id="cv-workplace-below-title"
                  class={checkbox_class()}
                  checked={@workplace_below_title?}
                  phx-click="toggle_workplace_below_title"
                />
                <span>
                  <span class="font-medium text-slate-700 dark:text-slate-300">
                    {gettext("Workplace below title")}
                  </span>
                  <span class="block">
                    {gettext(
                      "Show each job's organization on the line below the title instead of after a comma."
                    )}
                  </span>
                </span>
              </label>
            </div>
            <div :if={@pdf_supported?} class="mb-4">
              <span class="text-xs font-medium text-slate-700 dark:text-slate-300">
                {gettext("PDF engine")}
              </span>
              <div class="mt-1.5 inline-flex rounded-lg bg-slate-100 p-0.5 dark:bg-slate-800">
                <button
                  :for={engine <- @pdf_engines}
                  type="button"
                  id={"cv-pdf-engine-#{engine}"}
                  phx-click="engine"
                  phx-value-engine={Atom.to_string(engine)}
                  aria-pressed={to_string(@pdf_engine == engine)}
                  class={style_button_class(@pdf_engine == engine)}
                >
                  {pdf_engine_label(engine)}
                </button>
              </div>
            </div>
            <div
              :if={@pdf_supported? and @owner? and @pdf_signing_enabled?}
              class="mb-4"
            >
              <label class="flex cursor-pointer items-start gap-2 text-xs text-slate-600 dark:text-slate-400">
                <input
                  type="checkbox"
                  id="cv-sign-pdf"
                  class={checkbox_class()}
                  checked={@sign_pdf?}
                  phx-click="toggle_sign_pdf"
                />
                <span>
                  <span class="font-medium text-slate-700 dark:text-slate-300">
                    {gettext("Sign this PDF")}
                  </span>
                  <span class="block">
                    {gettext(
                      "Adds the installation's self-signed certificate signature to CV PDF downloads."
                    )}
                  </span>
                </span>
              </label>
            </div>
            <div>
              <label class="mt-3 flex cursor-pointer items-start gap-2 text-xs text-slate-600 dark:text-slate-400">
                <input
                  type="checkbox"
                  id="cv-ignore-auto-hide"
                  class={checkbox_class()}
                  checked={@ignore_auto_hide?}
                  phx-click="ignore_auto_hide"
                />
                <span>
                  <span class="font-medium text-slate-700 dark:text-slate-300">
                    {gettext("Ignore auto-hide in HTML view")}
                  </span>
                  <span class="block">
                    {gettext("Shows items marked hidden, while keeping contact obfuscation settings.")}
                  </span>
                </span>
              </label>
            </div>

            <%!-- HTML opens as a page in a new tab — the controller serves it
            inline now, and an inline response would otherwise navigate the
            builder away. The file formats download without leaving the page,
            so they keep navigating in place. --%>
            <%!-- The template / theme selectors (phases 5a/5c). Each only
            offers the member's own templates plus the installation-wide ones;
            the built-in renderer is the empty choice. --%>
            <%!-- Each selector rides in its own form: a `phx-change` input
            outside a form throws in the browser ("form events require the
            input to be inside a form") and could never stage a choice — the
            reason these selectors silently did nothing. The select carries the
            `name` its handler reads; the format rides on the form as a
            `phx-value` (LiveView reads phx-value-* from the form on change). --%>
            <div :if={@latex_templates != []} class="mt-3">
              <form id="cv-latex-template-form" phx-change="template" phx-value-format="latex">
                <label class="block text-xs font-medium text-slate-600 dark:text-slate-400">
                  {gettext("LaTeX template")}
                  <select
                    id="cv-latex-template"
                    name="id"
                    class="mt-1 w-full rounded-md border border-slate-300 bg-white px-2 py-1 text-sm dark:border-slate-600 dark:bg-slate-800"
                  >
                    <option value="">{gettext("Built-in")}</option>
                    <option
                      :for={template <- @latex_templates}
                      value={template.id}
                      selected={template.id == @latex_template}
                    >
                      {template.name}
                    </option>
                  </select>
                </label>
              </form>
            </div>
            <div :if={@html_templates != []} class="mt-3">
              <form id="cv-html-template-form" phx-change="template" phx-value-format="html">
                <label class="block text-xs font-medium text-slate-600 dark:text-slate-400">
                  {gettext("HTML template")}
                  <select
                    id="cv-html-template"
                    name="id"
                    class="mt-1 w-full rounded-md border border-slate-300 bg-white px-2 py-1 text-sm dark:border-slate-600 dark:bg-slate-800"
                  >
                    <option value="">{gettext("Built-in")}</option>
                    <option
                      :for={template <- @html_templates}
                      value={template.id}
                      selected={template.id == @html_template}
                    >
                      {template.name}
                    </option>
                  </select>
                </label>
              </form>
            </div>
            <div class="mt-3">
              <form id="cv-jsonresume-theme-form" phx-change="jsonresume_theme">
                <label class="block text-xs font-medium text-slate-600 dark:text-slate-400">
                  {gettext("JSON Resume theme")}
                  <select
                    id="cv-jsonresume-theme"
                    name="theme"
                    class="mt-1 w-full rounded-md border border-slate-300 bg-white px-2 py-1 text-sm dark:border-slate-600 dark:bg-slate-800"
                  >
                    <option
                      :for={theme <- @jsonresume_themes}
                      value={theme.id}
                      selected={theme.id == (@jsonresume_theme || "professional")}
                    >
                      {theme.name}
                    </option>
                  </select>
                </label>
              </form>
            </div>
            <div class="mt-3 grid gap-2">
              <%= for {label, format} <- download_formats(@pdf_supported?) do %>
                <.button
                  id={"cv-download-#{format}"}
                  href={~p"/#{@user}/cv/download/#{format}?#{@download_queries[format]}"}
                  variant="secondary"
                  target={if format in ["html", "jsonresume"], do: "_blank"}
                  rel={if format in ["html", "jsonresume"], do: "noopener"}
                >
                  {label}
                </.button>
              <% end %>
            </div>
            <%!-- Cheap, compile-free page-fit estimate for the current selection
                  and density (the exact check compiles; this does not). --%>
            <% pages = CV.estimate_pages(CV.apply_hide(@cv, @hide), @density) %>
            <p
              id="cv-page-fit-estimate"
              class="mt-2 text-xs text-slate-600 dark:text-slate-400"
            >
              {ngettext(
                "Estimated about %{pages} page at the current selection and density.",
                "Estimated about %{pages} pages at the current selection and density.",
                pages,
                pages: pages
              )}
            </p>
            <div :if={@pdf_supported?} class="mt-2">
              <.button
                type="button"
                id="cv-check-page-fit"
                variant="ghost"
                phx-click="check_page_fit"
                disabled={@page_fit == :checking}
              >
                {gettext("Check exact page count")}
              </.button>
              <%= case @page_fit do %>
                <% :checking -> %>
                  <p
                    id="cv-page-fit-checking"
                    class="mt-1 text-xs text-slate-600 dark:text-slate-400"
                  >
                    {gettext("Checking the exact page count…")}
                  </p>
                <% {:ok, count} -> %>
                  <p
                    id="cv-page-fit-exact"
                    class="mt-1 text-xs text-slate-600 dark:text-slate-400"
                  >
                    {ngettext(
                      "The PDF is %{count} page at the current selection and density.",
                      "The PDF is %{count} pages at the current selection and density.",
                      count,
                      count: count
                    )}
                  </p>
                <% {:error, _reason} -> %>
                  <p
                    id="cv-page-fit-error"
                    class="mt-1 text-xs text-rose-600 dark:text-rose-400"
                  >
                    {gettext("The exact page count could not be checked.")}
                  </p>
                <% nil -> %>
              <% end %>
            </div>
            <p class="mt-4 text-xs text-slate-600 dark:text-slate-400">
              {raw(
                gettext(
                  "PDF is compiled on the server with the selected engine. Word and OpenDocument are editable; LaTeX and Typst are typesetting sources; JSON Resume is the open %{link} format.",
                  link: jsonresume_link()
                )
              )}
            </p>
          </.card>
        </aside>
      </div>
    </div>
    """
  end
end
