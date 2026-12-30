defmodule VutuvWeb.CV do
  @moduledoc """
  The member's profile as one CV (Lebenslauf) data map — the single source
  the download renderers share (`VutuvWeb.CV.Html`, `.Latex`, `.Docx`,
  `.Odt`, `.JsonResume`) and the interactive builder `VutuvWeb.CVLive`
  (issue #841).

  Built through a viewer's eyes: anyone may download the CV of data they can
  already see — work, education, tags, links, phone numbers and addresses
  are public profile sections. Contacts (emails and phone numbers) follow the
  member's per-audience CV visibility settings (`cv_member_display` /
  `cv_anonymous_display`, see `Vutuv.CvVisibility`), independent of the
  profile's `public?` email flag: a contact hidden for this viewer is dropped,
  and the chosen `encoded`/`javascript` mode rides along for the renderer.
  Pass the `:viewer` option; nil is the anonymous public view.

  **Every part carries a stable key** so the builder can offer per-item
  include/exclude and encode the choice in the download URLs — a recruiter
  can drop sections, single entries, or the identifying fields (name, photo,
  contact) to forward an anonymized CV. `apply_hide/2` takes a `MapSet` of
  those keys and returns the trimmed map the renderers consume:

    * identity fields — `"name"`, `"photo"`, `"headline"`, `"email"`,
      `"phone"`, `"address"`, `"url"` (the profile link) and `"birthdate"`
    * whole sections — a work/education category key (`"employment"`,
      `"civil_service"`, `"self_employed"`, `"internship"`, `"volunteer"`, `"other"`,
      `"university"`, `"apprenticeship"`, `"school"`, or `"education"` when
      the categories are collapsed), plus `"tags"`, `"qualifications"`,
      `"languages"`, `"links"` and `"social_media"`
    * single entries — the record's UUID

  The body is a list of uniform `sections` (`%{key, heading, entries}`, each
  entry `%{id, period, title, organization, role, description}`): the issue #840
  work categories in fixed order, then education in its issue #849 categories
  (collapsed to one "Education" section for the common degrees-only member,
  like the profile). `work_groups`/`educations` additionally carry the raw
  fields for the JSON Resume renderer.
  """

  use Gettext, backend: VutuvWeb.Gettext

  alias Vutuv.Accounts.Email
  alias Vutuv.Accounts.User
  alias Vutuv.Avatar
  alias Vutuv.Cldr.Territory
  alias Vutuv.Countries
  alias Vutuv.Phone
  alias Vutuv.Profiles.Address
  alias Vutuv.Profiles.CustomSections
  alias Vutuv.Profiles.Education
  alias Vutuv.Profiles.Language
  alias Vutuv.Profiles.PhoneNumber
  alias Vutuv.Profiles.Publication
  alias Vutuv.Profiles.Qualification
  alias Vutuv.Profiles.SocialMediaAccount
  alias Vutuv.Profiles.Url
  alias Vutuv.Profiles.WorkExperience
  alias Vutuv.Repo
  alias Vutuv.Tags.UserTag
  alias VutuvWeb.AgentDocs.Markdown
  alias VutuvWeb.CV.Html
  alias VutuvWeb.EducationHTML
  alias VutuvWeb.LanguageHTML
  alias VutuvWeb.UserHelpers
  alias VutuvWeb.WorkExperienceHTML

  # The identity fields, in header order, as `{hide-key, cv-map field}`. The
  # builder renders a toggle per field that has a value; the "Anonymize"
  # preset hides all but the headline (a job title, not a name). The date of
  # birth is a personal detail that rides here too, so a member can drop it
  # (and the Anonymize preset does, since it is bias-prone).
  #
  # There is no gender row, and the account carrying a `gender` field again does
  # not bring one back. The CV printed that row while the field was a
  # Personenstand-style classification asked of everyone at sign-up; what exists
  # now is a voluntary answer kept for the membership statistic and shown on no
  # public surface at all (`Vutuv.Accounts.User.gender`), so putting it on a
  # document members send to employers would be the one place it leaks — and on
  # a German application it invites exactly the bias the Anonymize preset exists
  # to remove. The salutation has no row here either: a Lebenslauf does not
  # state how to open a letter to its author.
  @identity_fields [
    {"name", :name},
    {"photo", :photo},
    {"headline", :headline},
    {"email", :email},
    {"phone", :phone},
    {"address", :address_lines},
    {"url", :profile_url},
    {"birthdate", :birthdate}
  ]

  @anonymize ~w(name photo email phone address url birthdate social_media)

  @doc "The identity fields as `{key, cv-field}`, in header order."
  def identity_fields, do: @identity_fields

  @doc "The keys the Anonymize preset hides (name, photo, contact, profile link)."
  def anonymize_keys, do: @anonymize

  @doc """
  Options:

    * `:viewer` — the user whose eyes the CV is built through (default nil,
      the anonymous public view). Only the email is viewer-sensitive.
    * `:photo` — `true` also derives the avatar as a JPEG data URI (used by
      the HTML/print rendering only, so the text formats skip the image
      work); `:url` takes the served avatar's URL instead.
    * `:period` — `:months` keeps the `3/2018 - 2/2020` date ranges;
      `:seasons` writes meteorological seasons instead (`Winter 2026`,
      `Summer 2026`), the CV's coarser date display (todo #14). nil (or
      omitted) inherits the member's persisted `cv_period_mode`, defaulting to
      months. Machine formats keep their ISO `year_month` values either way.
    * `:density` — `:standard` (the roomier default) or `:compact` (the
      tighter one-page layout). nil/omitted inherits the member's persisted
      `cv_density`, defaulting to standard.
    * `:contact_selections` — optional per-export contact override, a map
      like `%{"email" => [id], "phone" => [id], "address" => [id]}`. A
      present list (including `[]`) wins over the persisted `cv_*_ids`
      columns, so unsaved builder choices ride in the download URL.
    * `:locale` — the reader's language (phase 9): the member's
      `Vutuv.ProfileTranslations` for it overlay the built map's element
      texts, every missing translation falling back to the original. nil
      and the original locale build the untouched map.
  """
  def build(user, opts \\ []) do
    user = preload(user)
    viewer = Keyword.get(opts, :viewer)
    vk = Vutuv.CvVisibility.viewer_kind(viewer)
    period_mode = Keyword.get(opts, :period) || persisted_period_mode(user) || :months
    entry_periods = Keyword.get(opts, :entry_periods, %{})
    contact_selections = Keyword.get(opts, :contact_selections)
    density = resolve_density(Keyword.get(opts, :density), user)

    # The builder stages this choice before **Save**, so an explicit boolean
    # opt wins over the persisted column; direct downloads pass nil or no opt
    # and read the user.
    workplace_below_title? =
      case Keyword.get(opts, :workplace_below_title) do
        value when is_boolean(value) -> value
        _ -> Map.get(user, :cv_workplace_below_title?) == true
      end

    # Phase 9: resolve the reader's translations once and overlay them onto
    # the preloaded sources *before* the map is composed, so every renderer
    # and the JSON Resume keep reading the same fields they always have.
    translations = Vutuv.ProfileTranslations.fetch(user.id, Keyword.get(opts, :locale))
    user = Vutuv.ProfileTranslations.apply_user_overlay(user, translations)

    custom_sections =
      user.id
      |> CustomSections.list_for_user()
      |> Vutuv.ProfileTranslations.apply_sections_overlay(translations)
      |> custom_section_maps(period_mode, entry_periods)

    # Every address/number this viewer may see, each carrying the anti-scrape
    # display mode the renderer applies to it. The CV's own per-audience
    # visibility decides what appears — not the profile's `public?` email flag,
    # so an address the member enabled for logged-out CV visitors actually
    # reaches them. A contact whose mode is `hidden` for this viewer is dropped
    # entirely, so one the member hides from this audience never reaches the
    # document. An explicit multi-contact selection (todo #15) keeps exactly the
    # selected rows; without one, every visible row is kept and the legacy
    # primary pointer only chooses the single-value compatibility fields.
    visible_emails = visible_contacts(user.emails, vk, &presence(&1.value))
    visible_phones = visible_contacts(user.phone_numbers, vk, &phone_display(&1.value))
    email_selection = contact_selection(contact_selections, "email", user.cv_email_ids)
    phone_selection = contact_selection(contact_selections, "phone", user.cv_phone_ids)
    address_selection = contact_selection(contact_selections, "address", user.cv_address_ids)
    emails = selected_contacts(visible_emails, email_selection)
    phones = selected_contacts(visible_phones, phone_selection)
    addresses = selected_addresses(user.addresses, address_selection)
    primary_email = chosen_contact(emails, email_selection, user.cv_primary_email_id)
    primary_phone = chosen_contact(phones, phone_selection, user.cv_primary_phone_id)
    primary_address = chosen_address(addresses, address_selection, user.cv_primary_address_id)
    theme = Vutuv.SiteThemes.for_user(user)

    %{
      name: UserHelpers.full_name(user),
      headline: presence(user.headline),
      username: user.username,
      # The profile owner's site theme (todo #13): the Wikipedia-style CV
      # header/footer brand themselves with it, and its pinned domain (when the
      # theme has one) is the address the document advertises.
      site_theme: theme.id,
      # The member's work-entry layout choice: the organization on its own line
      # below the title instead of joined to it with a comma.
      workplace_below_title?: workplace_below_title?,
      density: density,
      profile_url: theme_origin(theme) <> "/" <> user.username,
      email: primary_email && primary_email.value,
      email_mode: primary_email && primary_email.mode,
      emails: emails,
      phone: primary_phone && primary_phone.value,
      phone_mode: primary_phone && primary_phone.mode,
      phones: phones,
      addresses: address_entries(addresses),
      address_lines: address_lines(primary_address),
      birthdate: birthdate(user),
      links:
        Enum.map(
          user.urls,
          &%{id: &1.id, label: presence(&1.description), url: &1.value, auto_hide?: &1.auto_hide?}
        ),
      social_media: Enum.map(user.social_media_accounts, &social_media_entry/1),
      sections:
        order_sections(
          sections(user, period_mode, entry_periods, workplace_below_title?) ++ custom_sections,
          user.cv_section_order
        ),
      skills:
        Enum.map(user.user_tags, &%{id: &1.id, name: UserTag.name(&1), auto_hide?: &1.auto_hide?}),
      qualifications: Enum.map(user.qualifications, &qualification_entry/1),
      languages: Enum.map(user.languages, &language_entry/1),
      publications: Enum.map(user.publications, &publication_entry/1),
      photo: photo(user, opts),
      work_groups: work_groups(user),
      educations: Enum.map(user.educations, &education_raw/1),
      # Phase 4g iv: `:strip` keeps an exaggeration span's words in exports
      # (the mark itself always comes off); `:hide` drops the span's words too.
      lie: VutuvWeb.LieVisibility.cv_mode(user)
    }
  end

  # Roughly the description text the CV document's first A4 page holds: a
  # 680 px measure at 14px is about 95 characters a line, and the page about
  # 45 lines. An estimate, deliberately generous: an overshoot is cut by the
  # thumbnail's frame, a shortfall would leave page 1 emptier than the print.
  @first_page_chars 4_000
  # A role line with its spacing, in the same currency.
  @entry_chars 150

  @doc """
  The print document (`VutuvWeb.CV.Html`) of the CV's first page as `viewer`
  sees it: the profile card's thumbnail (`VutuvWeb.UI.cv_card/1`), rendered on
  every profile view rather than stored as a picture. It carries only what
  fits on that page, and links the served avatar instead of inlining it.
  """
  def first_page_document(user, viewer, locale \\ nil) do
    cv = build(user, viewer: viewer, photo: :url, locale: locale)

    # The card sits on the profile page, so it obeys profile prose visibility
    # as well as the CV preference: a visitor who may not read an exaggeration
    # span on the page must not read it in the thumbnail either.
    lie =
      if cv.lie == :hide or VutuvWeb.LieVisibility.profile_mode(user, viewer) == :hide,
        do: :hide,
        else: :strip

    %{cv | lie: lie}
    |> first_page()
    |> Html.render()
  end

  defp first_page(cv) do
    {sections, left} =
      Enum.map_reduce(cv.sections, @first_page_chars, fn section, left ->
        {entries, left} = take_entries(section.entries, left, [])
        {%{section | entries: entries}, left}
      end)

    cv = %{cv | sections: Enum.reject(sections, &(&1.entries == []))}

    # The lists the print puts after the sections are below a full page too.
    if left > 0,
      do: cv,
      else: %{
        cv
        | skills: [],
          qualifications: [],
          languages: [],
          publications: [],
          links: [],
          social_media: []
      }
  end

  defp take_entries([entry | rest], left, kept) when left > 0 do
    description = entry.description && String.slice(entry.description, 0, left)
    cost = @entry_chars + String.length(entry.description || "")
    take_entries(rest, left - cost, [%{entry | description: description} | kept])
  end

  defp take_entries(_entries, left, kept), do: {Enum.reverse(kept), left}

  # A4 page budgets for the PDF engines in the same character currency as the
  # thumbnail estimate above. 11pt on A4 holds a little more than the 14px HTML
  # measure, and the compact density fits more lines per page than the roomier
  # standard. Deliberately rough — `Vutuv.CvPdf.page_count/1` is the exact one.
  @pdf_page_chars %{compact: 5_200, standard: 4_200}
  # A section heading with its rule and spacing, in the same currency.
  @section_chars 120
  # The masthead plus the trailing lists (tags, certificates, languages,
  # publications, links, profiles) even when they are sparse.
  @fixed_chars 250

  @doc """
  A cheap, compile-free estimate of how many A4 pages the CV fills — the
  page-fit hint the builder shows for the current selection and density,
  before anyone commits to the exact check (`Vutuv.CvPdf.page_count/1`, which
  compiles). It budgets the content into the same character currency as the
  first-page thumbnail estimate and divides by what a page holds. Rough on
  purpose (treat it as ±1 page); the builder offers the exact render check for
  certainty.
  """
  def estimate_pages(cv, density \\ :standard) do
    density = if density in [:compact, "compact"], do: :compact, else: :standard
    per_page = Map.fetch!(@pdf_page_chars, density)
    chars = estimate_chars(cv)
    max(1, div(chars + per_page - 1, per_page))
  end

  defp estimate_chars(cv) do
    masthead_chars(cv) + section_chars(cv) + tail_chars(cv) + @fixed_chars
  end

  # The masthead's own text plus one weighted row per contact line.
  defp masthead_chars(cv) do
    String.length(cv[:name] || "") + String.length(cv[:headline] || "") +
      row_weight(cv, :emails, 40) + row_weight(cv, :phones, 40) + row_weight(cv, :addresses, 60)
  end

  # The trailing lists that follow the sections.
  defp tail_chars(cv) do
    row_weight(cv, :qualifications, 30) + row_weight(cv, :languages, 30) +
      row_weight(cv, :publications, 60) + row_weight(cv, :links, 60) +
      row_weight(cv, :social_media, 40) + row_weight(cv, :skills, 20)
  end

  defp section_chars(cv) do
    Enum.reduce(cv[:sections], 0, fn section, acc ->
      acc + @section_chars +
        Enum.reduce(section[:entries], 0, fn entry, acc ->
          acc + @entry_chars + String.length(entry[:description] || "")
        end)
    end)
  end

  # One weighted row count for a contact/list field, tolerating a missing key.
  defp row_weight(cv, key, weight), do: length(cv[key] || []) * weight

  @doc """
  Re-order a built CV's whole sections by `order` (a list of section keys),
  the same rule `build/2` applies to a member's saved `cv_section_order`.
  Used by the builder while a move is still staged, so the preview agrees with
  what **Save** will persist.
  """
  def apply_section_order(cv, order) when is_list(order) do
    %{cv | sections: order_sections(cv.sections, order)}
  end

  @doc """
  Trim a built CV to the viewer's selection: drop every identity field,
  section and entry whose key is in `hide` (a `MapSet` of strings), and any
  section left empty. `MapSet.new()` is a no-op that returns the full CV.
  """
  def apply_hide(cv, %MapSet{} = hide) do
    %{
      cv
      | name: hidden(cv.name, "name", hide),
        photo: hidden(cv.photo, "photo", hide),
        headline: hidden(cv.headline, "headline", hide),
        email: hidden(cv.email, "email", hide),
        email_mode: hidden(cv[:email_mode], "email", hide),
        emails: if(MapSet.member?(hide, "email"), do: [], else: cv[:emails]),
        phone: hidden(cv.phone, "phone", hide),
        phone_mode: hidden(cv[:phone_mode], "phone", hide),
        phones: if(MapSet.member?(hide, "phone"), do: [], else: cv[:phones]),
        profile_url: hidden(cv.profile_url, "url", hide),
        birthdate: hidden(cv.birthdate, "birthdate", hide),
        addresses: if(MapSet.member?(hide, "address"), do: [], else: Map.get(cv, :addresses, [])),
        address_lines: if(MapSet.member?(hide, "address"), do: [], else: cv.address_lines),
        sections: filter_sections(cv.sections, hide),
        skills: filter_by_id(cv.skills, "tags", hide),
        qualifications: filter_by_id(cv.qualifications, "qualifications", hide),
        languages: filter_by_id(cv.languages, "languages", hide),
        publications: filter_by_id(cv.publications, "publications", hide),
        links: filter_by_id(cv.links, "links", hide),
        social_media: filter_by_id(cv.social_media, "social_media", hide),
        work_groups: filter_work_groups(cv.work_groups, hide),
        educations: filter_educations(cv.educations, hide)
    }
  end

  @doc """
  A `YYYY` / `YYYY-MM` date for the machine-readable formats (the shape
  JSON Resume expects), nil when the year is unknown.
  """
  def year_month(nil, _month), do: nil
  def year_month(year, nil), do: Integer.to_string(year)

  def year_month(year, month),
    do: "#{year}-#{String.pad_leading(Integer.to_string(month), 2, "0")}"

  defp hidden(value, key, hide), do: if(MapSet.member?(hide, key), do: nil, else: value)

  defp filter_sections(sections, hide) do
    sections
    |> Enum.reject(&MapSet.member?(hide, &1.key))
    |> Enum.map(fn section ->
      %{section | entries: Enum.reject(section.entries, &MapSet.member?(hide, &1.id))}
    end)
    |> Enum.reject(&(&1.entries == []))
  end

  defp filter_by_id(list, section_key, hide) do
    if MapSet.member?(hide, section_key),
      do: [],
      else: Enum.reject(list, &MapSet.member?(hide, &1.id))
  end

  defp filter_work_groups(groups, hide) do
    groups
    |> Enum.reject(fn {kind, _entries} -> MapSet.member?(hide, kind) end)
    |> Enum.map(fn {kind, entries} ->
      {kind, Enum.reject(entries, &MapSet.member?(hide, &1.id))}
    end)
    |> Enum.reject(fn {_kind, entries} -> entries == [] end)
  end

  defp filter_educations(educations, hide) do
    if MapSet.member?(hide, "education") do
      []
    else
      Enum.reject(educations, fn edu ->
        MapSet.member?(hide, edu.kind) or MapSet.member?(hide, edu.id)
      end)
    end
  end

  # The same ordered associations the profile page shows, so the CV can
  # never disagree with the profile about order.
  defp preload(user) do
    Repo.preload(user,
      user_tags: UserTag.ordered_by_endorsements(),
      # :qualification so a work entry can cite the credential it was earned
      # with (issue #858).
      work_experiences: {WorkExperience.order_by_date(WorkExperience), [:qualification]},
      educations: Education.order_by_date(Education),
      # Valid credentials first, then the expired ones.
      qualifications: Qualification.valid_first() |> Qualification.ordered(),
      languages: Language.ordered(),
      publications: Publication.ordered(),
      social_media_accounts: SocialMediaAccount.ordered(),
      emails: Email.ordered(),
      phone_numbers: PhoneNumber.ordered(),
      urls: Url.ordered(),
      addresses: Address.ordered()
    )
  end

  defp sections(user, period_mode, entry_periods, workplace_below_title?) do
    work =
      for {kind, entries} <- WorkExperience.group_by_kind(user.work_experiences) do
        %{
          key: kind,
          heading: WorkExperienceHTML.kind_heading(kind, entries),
          entries:
            Enum.map(entries, &work_entry(&1, period_mode, entry_periods, workplace_below_title?)),
          # Which table the entries live in, so the builder's per-item sink
          # (Vutuv.CvSelection) can write each entry's `auto_hide?` back to the
          # right schema. Renderers ignore it.
          source: :work_experiences
        }
      end

    work ++ education_sections(user.educations, period_mode, entry_periods)
  end

  # Phase 4e: member-defined sections join the same `sections` list every
  # renderer already walks, keyed `custom:<id>` so the builder's hide keys
  # and per-entry hiding work without a special case. Empty sections drop.
  # Each section's display flags hide entry fields before every renderer sees
  # the map, so detailed, concise and machine formats stay in step.
  defp custom_section_maps(sections, period_mode, entry_periods) do
    for section <- sections,
        section.entries != [],
        display = custom_section_display(section),
        entries =
          section.entries
          |> Enum.map(&custom_entry(&1, period_mode, entry_periods, display))
          |> Enum.reject(&blank_custom_entry?/1),
        entries != [] do
      %{
        key: "custom:" <> section.id,
        heading: section.title,
        listing_mode: Map.get(section, :listing_mode) || "detailed",
        entries: entries,
        source: :custom_section_entries
      }
    end
  end

  defp custom_section_display(section) do
    %{
      title: Map.get(section, :show_title) != false,
      organization: Map.get(section, :show_organization) != false,
      period: Map.get(section, :show_period) != false,
      description: Map.get(section, :show_description) != false
    }
  end

  defp custom_entry(entry, period_mode, entry_periods, display) do
    title = if display.title, do: presence(entry.title), else: nil
    organization = if display.organization, do: presence(entry.organization), else: nil
    period = if display.period, do: period(entry, period_mode, entry_periods), else: nil
    description = if display.description, do: presence(entry.description), else: nil

    %{
      id: entry.id,
      period: period,
      period_choice: entry_period_setting(entry, entry_periods),
      title: title,
      organization: organization,
      role: role_line(title, organization),
      description: description,
      # Phase 4g: the builder pre-hides a flagged entry (and the member can put
      # it back for this export). Renderers ignore the flag.
      auto_hide?: entry.auto_hide?
    }
  end

  defp blank_custom_entry?(entry) do
    Enum.all?([entry.role, entry.period, entry.description], &(&1 in [nil, ""]))
  end

  defp work_entry(work, period_mode, entry_periods, workplace_below_title?) do
    organization = presence(work.organization)

    below? = workplace_below_title? and organization != nil

    %{
      id: work.id,
      period: period(work, period_mode, entry_periods),
      period_choice: entry_period_setting(work, entry_periods),
      title: work.title,
      organization: organization,
      role: if(below?, do: presence(work.title), else: role_line(work.title, organization)),
      workplace_below_title?: below?,
      description: description_with_qualification(work),
      auto_hide?: work.auto_hide?
    }
  end

  # The cited credential (issue #858) rides as a trailing description
  # paragraph: every document renderer prints the description, and JSON Resume
  # has no job-to-credential field (the issue puts it in the work summary), so
  # this one seam covers all CV formats without touching any renderer. The
  # note wording is shared with the md/txt agent docs
  # (`Markdown.work_qualification_note/1` matches the struct directly).
  defp description_with_qualification(work) do
    case Enum.filter([presence(work.description), Markdown.work_qualification_note(work)], & &1) do
      [] -> nil
      parts -> Enum.join(parts, "\n\n")
    end
  end

  # The "role" line the document renderers print: the entry's title and
  # organization joined by ", " (dropping a nil half). Built here once so the
  # HTML/Word/ODT/LaTeX/print renderers can't each drift their own copy. A
  # custom section may hide both, leaving only its period or description.
  defp role_line(title, organization) do
    [title, organization]
    |> Enum.filter(&presence/1)
    |> Enum.join(", ")
    |> presence()
  end

  defp education_sections([], _period_mode, _entry_periods), do: []

  # The issue #849 education categories, mirroring the profile's rule: the
  # common degrees-only member keeps one plain "Education" section (key
  # "education"), and the Studium / Berufsausbildung / Schulbildung headings
  # (keyed by kind) appear only once a non-university entry exists.
  defp education_sections(educations, period_mode, entry_periods) do
    if EducationHTML.show_kind_headings?(educations) do
      for {kind, entries} <- Education.group_by_kind(educations) do
        %{
          key: kind,
          heading: EducationHTML.kind_heading(kind, entries),
          entries: Enum.map(entries, &education_entry(&1, period_mode, entry_periods)),
          source: :educations
        }
      end
    else
      [
        %{
          key: "education",
          heading: gettext("Education"),
          entries: Enum.map(educations, &education_entry(&1, period_mode, entry_periods)),
          source: :educations
        }
      ]
    end
  end

  # A degree line ("BSc, Informatik") reads as the role, the school as the
  # organization; a school-only entry promotes the school to the role line.
  defp education_entry(edu, period_mode, entry_periods) do
    degree_line =
      [edu.degree, edu.field_of_study]
      |> Enum.filter(&presence/1)
      |> Enum.join(", ")

    {title, organization} =
      if degree_line == "", do: {edu.school, nil}, else: {degree_line, edu.school}

    # The CV's two-line education format (todo #14): the degree line leads and
    # the faculty + school close the entry on their own full-width line. The
    # school joins the faculty line only when it is not already the lead — a
    # school-only entry has no degree line, so `organization` is nil there.
    faculty_line =
      [edu.faculty, organization]
      |> Enum.filter(&presence/1)
      |> Enum.join(", ")

    %{
      id: edu.id,
      period: period(edu, period_mode, entry_periods),
      period_choice: entry_period_setting(edu, entry_periods),
      title: title,
      organization: organization,
      role: title,
      faculty: faculty_line,
      description: presence(edu.description),
      auto_hide?: edu.auto_hide?
    }
  end

  defp persisted_period_mode(%{cv_period_mode: "seasons"}), do: :seasons
  defp persisted_period_mode(%{cv_period_mode: "months"}), do: :months
  defp persisted_period_mode(_user), do: nil

  # An entirely undated entry shows no period (format_duration/4 would call
  # the missing end date "Present", which is only right when a start exists).
  defp period(%{start_year: nil, end_year: nil}, _period_mode, _entry_periods), do: nil

  defp period(entry, default_mode, entry_periods) do
    case entry_period_setting(entry, entry_periods) do
      "months" -> month_period(entry)
      "seasons" -> season_period(entry)
      _ -> if(default_mode == :seasons, do: season_period(entry), else: month_period(entry))
    end
  end

  defp entry_period_setting(entry, entry_periods) when is_map(entry_periods) do
    case Map.fetch(entry_periods, entry.id) do
      {:ok, value} -> value
      :error -> Map.get(entry, :cv_period_mode)
    end
  end

  defp entry_period_setting(entry, _entry_periods), do: Map.get(entry, :cv_period_mode)

  defp season_period(entry) do
    start = season_endpoint(entry.start_month, entry.start_year)
    finish = season_endpoint(entry.end_month, entry.end_year)

    if start == finish, do: start, else: "#{start} - #{finish}"
  end

  defp month_period(entry) do
    IO.iodata_to_binary(
      WorkExperienceHTML.format_duration(
        entry.start_month,
        entry.start_year,
        entry.end_month,
        entry.end_year
      )
    )
  end

  # One end of a season-style range. A month becomes its meteorological season
  # ("Winter 2026"); a year-only endpoint stays the bare year; a missing end
  # reads "Present", exactly as the month-range formatter does.
  defp season_endpoint(month, year) when is_integer(month) and is_integer(year),
    do: "#{season_name(month)} #{year}"

  defp season_endpoint(_month, year) when is_integer(year), do: Integer.to_string(year)
  defp season_endpoint(_month, _year), do: gettext("Present")

  defp season_name(month) when month in [12, 1, 2], do: gettext("Winter")
  defp season_name(month) when month in [3, 4, 5], do: gettext("Spring")
  defp season_name(month) when month in [6, 7, 8], do: gettext("Summer")
  defp season_name(_month), do: gettext("Autumn")

  defp resolve_density(value, _user) when value in [:compact, "compact"], do: :compact
  defp resolve_density(value, _user) when value in [:standard, "standard"], do: :standard

  defp resolve_density(_value, user) do
    if Map.get(user, :cv_density) == "compact", do: :compact, else: :standard
  end

  # A per-export contact override wins only when it actually carries the kind;
  # absent kinds keep the member's persisted selection columns.
  defp contact_selection(selections, kind, persisted) when is_map(selections) do
    case Map.fetch(selections, kind) do
      {:ok, ids} when is_list(ids) -> ids
      _ -> persisted
    end
  end

  defp contact_selection(_selections, _kind, persisted), do: persisted

  # An explicit multi-contact selection array keeps exactly the selected rows
  # (in the source order the viewer sees); nil keeps the historical automatic
  # list of every visible row. An empty array deliberately selects nothing.
  defp selected_contacts(contacts, selected) when is_list(selected) do
    ids = MapSet.new(selected)
    Enum.filter(contacts, &MapSet.member?(ids, &1.id))
  end

  defp selected_contacts(contacts, _selected), do: contacts

  defp selected_addresses(addresses, selected) when is_list(selected) do
    ids = MapSet.new(selected)
    Enum.filter(addresses, &MapSet.member?(ids, &1.id))
  end

  defp selected_addresses(addresses, _selected), do: addresses

  # The member's saved primary contact when it is still one this viewer may
  # see; otherwise the first selected/visible row (todo #15). The pointer is
  # an id on the contact row, so a deleted row (the DB nilifies it) or a row
  # hidden for this audience falls through rather than leaking or crashing.
  defp chosen_contact(contacts, selected, _legacy_id) when is_list(selected),
    do: List.first(contacts)

  defp chosen_contact(contacts, _selected, id) when is_binary(id) do
    Enum.find(contacts, &(&1.id == id)) || List.first(contacts)
  end

  defp chosen_contact(contacts, _selected, _id), do: List.first(contacts)

  defp chosen_address(addresses, selected, _legacy_id) when is_list(selected),
    do: List.first(addresses)

  defp chosen_address(addresses, _selected, id) when is_binary(id) do
    Enum.find(addresses, &(&1.id == id)) || List.first(addresses)
  end

  defp chosen_address(addresses, _selected, _id), do: List.first(addresses)

  # The member's chosen whole-section order (todo #14). Keys the CV does not
  # offer (a deleted custom section, a stale category) are ignored; sections
  # the order does not mention keep their shipped relative order after the
  # listed ones. nil / [] is the shipped order.
  defp order_sections(sections, order) when is_list(order) and order != [] do
    ranks = Map.new(Enum.with_index(order))
    {listed, rest} = Enum.split_with(sections, &Map.has_key?(ranks, &1.key))

    listed
    |> Enum.map(&{Map.fetch!(ranks, &1.key), &1})
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(&elem(&1, 1))
    |> Kernel.++(rest)
  end

  defp order_sections(sections, _order), do: sections

  defp work_groups(user) do
    for {kind, entries} <- WorkExperience.group_by_kind(user.work_experiences) do
      {kind, Enum.map(entries, &work_raw/1)}
    end
  end

  defp work_raw(work) do
    %{
      id: work.id,
      title: work.title,
      organization: work.organization,
      description: description_with_qualification(work),
      start: year_month(work.start_year, work.start_month),
      end: year_month(work.end_year, work.end_month)
    }
  end

  defp education_raw(edu) do
    %{
      id: edu.id,
      kind: edu.kind,
      school: edu.school,
      degree: presence(edu.degree),
      faculty: presence(edu.faculty),
      field_of_study: presence(edu.field_of_study),
      description: presence(edu.description),
      start: year_month(edu.start_year, edu.start_month),
      end: year_month(edu.end_year, edu.end_month)
    }
  end

  # A language line ("German — Native speaker"): the localized name plus the
  # descriptive proficiency label, so a Lebenslauf reads the level in words.
  defp language_entry(language) do
    %{
      id: language.id,
      name: Language.display_name(language),
      fluency: LanguageHTML.proficiency_label(language.proficiency),
      auto_hide?: language.auto_hide?
    }
  end

  # A publication line for the CV (issue #2350): the structured facts for the
  # JSON Resume `publications` shape plus a ready-made `label` ("On Bridges
  # (Span Review, 2019)") the text formats print, so the joining logic lives
  # here once, not in each renderer.
  defp publication_entry(publication) do
    publisher = presence(publication.publisher)
    date = year_month(publication.published_year, publication.published_month)

    %{
      id: publication.id,
      name: publication.title,
      publisher: publisher,
      date: date,
      url: presence(publication.url),
      summary: presence(publication.description),
      label: qualification_label(publication.title, [publisher, date]),
      auto_hide?: publication.auto_hide?
    }
  end

  # A credential line for the CV (issue #859): the structured facts for the
  # JSON Resume shape (`name` / `issuer` / `date` / `url`) plus a ready-made
  # `label` ("AWS Solutions Architect (Amazon Web Services, 2023)") the text
  # formats print, so the joining logic lives here once, not in each renderer.
  defp qualification_entry(qualification) do
    issuer = presence(qualification.issuer)
    date = year_month(qualification.awarded_year, qualification.awarded_month)

    %{
      id: qualification.id,
      name: qualification.name,
      issuer: issuer,
      date: date,
      url: presence(qualification.url),
      label: qualification_label(qualification.name, [issuer, date, expired_note(qualification)]),
      auto_hide?: qualification.auto_hide?
    }
  end

  # An expired credential stays on the CV, marked so no reader takes it for
  # one held today: "CCNA (Cisco, 2014, expired 2017)".
  defp expired_note(qualification) do
    if Qualification.expired?(qualification) do
      expires = year_month(qualification.expires_year, qualification.expires_month)
      gettext("expired %{date}", date: expires)
    end
  end

  defp qualification_label(name, details) do
    case Enum.reject(details, &is_nil/1) do
      [] -> name
      present -> "#{name} (#{Enum.join(present, ", ")})"
    end
  end

  # A social media account for the CV: the display network name (the member's
  # custom label else the provider), the visitor-facing handle and the public
  # profile URL (nil for a provider with no canonical URL scheme, e.g. Snapchat
  # — then the renderers fall back to the handle).
  defp social_media_entry(account) do
    url = SocialMediaAccount.url(account)

    %{
      id: account.id,
      provider: account.provider,
      network: SocialMediaAccount.network_name(account),
      handle: social_handle(account),
      url: if(String.starts_with?(url, "http"), do: url, else: nil),
      auto_hide?: account.auto_hide?
    }
  end

  # The visitor-facing handle, from the schema that owns the leading "@" (the
  # same source VutuvWeb.UserHTML reads) rather than a third copy of the list.
  # A custom network label never replaces the handle.
  defp social_handle(account), do: SocialMediaAccount.display(account)

  # The member's date of birth line, obeying the same birthday-visibility gate
  # the public profile does (birthdate_mode/1) — the CV builder is a PUBLIC page
  # (/:slug/cv), so it must not reveal more than the profile: :full → the
  # locale-aware full date; :day_month → day and month without the year; :age
  # and :none → no date-of-birth line at all (a labelled "date of birth" field
  # is the wrong home for a bare age). nil (any of the latter, or no birthday)
  # simply drops the DOB toggle from the builder and the line from every export.
  defp birthdate(user) do
    case User.birthdate_mode(user) do
      :full -> presence(UserHelpers.format_birthdate(user))
      :day_month -> presence(UserHelpers.format_birthdate_day_month(user))
      _age_or_none -> nil
    end
  end

  # The origin a themed profile belongs to: its pinned theme domain when the
  # theme has one, else the installation's current public origin.
  defp theme_origin(theme) do
    Vutuv.SiteThemes.origin(theme) || VutuvWeb.PublicHost.url()
  end

  # Readable international grouping for the CV's contact line (Vutuv.Phone.display/1),
  # matching the profile and spacing a legacy run-together value.
  defp phone_display(nil), do: nil
  defp phone_display(value), do: Phone.display(value)

  # Every contact in `contacts` whose CV display mode for viewer kind `vk` is
  # not "hidden", as `%{id, value, mode}` in source order. `value_fun` turns the
  # contact struct into the string the CV shows (the raw address, or the readable
  # phone grouping); a contact whose rendered value is blank is dropped.
  defp visible_contacts(contacts, vk, value_fun) do
    for contact <- contacts,
        mode = Vutuv.CvVisibility.display_for(contact, vk),
        mode != "hidden",
        value = value_fun.(contact),
        value do
      %{id: contact.id, value: value, mode: mode}
    end
  end

  # The CV shows the coarse location only: `City` or `City, ST` where the
  # stored state/province matches a CLDR subdivision for the address country
  # (abbreviated to its ISO 3166-2 suffix, e.g. Quebec -> QC). Street, postal
  # code and country never enter the CV.
  defp address_lines(nil), do: []

  defp address_lines(address) do
    case presence(address.city) do
      nil -> []
      city -> [address_line(city, address)]
    end
  end

  # The CV's address list: one entry per address that actually has a printable
  # line, each carrying its display lines for the renderers.
  defp address_entries(addresses) do
    for address <- addresses, lines = address_lines(address), lines != [] do
      %{id: address.id, lines: lines}
    end
  end

  defp address_line(city, address) do
    case presence(address.state) do
      nil -> city
      state -> "#{city}, #{state_abbreviation(address.country, state) || state}"
    end
  end

  defp state_abbreviation(country, state) do
    case known_subdivisions(country) do
      nil -> nil
      subdivisions -> Enum.find_value(subdivisions, &subdivision_abbreviation(&1, state))
    end
  end

  defp known_subdivisions(country) do
    with code when is_binary(code) <- country_code(country),
         {:ok, subdivisions} when is_list(subdivisions) <-
           Territory.known_territory_subdivisions(code) do
      subdivisions
    else
      _ -> nil
    end
  end

  defp subdivision_abbreviation(subdivision, state) do
    abbreviation = subdivision |> String.slice(2..-1//1) |> String.upcase()

    if String.upcase(state) == abbreviation or
         subdivision_name_match?(subdivision, fold(state)),
       do: abbreviation
  end

  defp country_code(country) when is_binary(country) do
    code = Countries.code_for_english_name(country)

    cond do
      code -> code
      Countries.valid?(country) -> country
      true -> nil
    end
  end

  defp country_code(_country), do: nil

  defp subdivision_name_match?(subdivision, state_folded) do
    Enum.any?(["en", "de", "fr", "it"], fn locale ->
      case Territory.from_subdivision_code(subdivision, locale: locale) do
        {:ok, name} -> fold(name) == state_folded
        _ -> false
      end
    end)
  end

  defp fold(value), do: Countries.fold(value)

  # Only a real picture makes it into the CV — the silhouette placeholder
  # Avatar.binary/2 falls back to has no place on a Lebenslauf, and
  # Avatar.url/2 answers nil where there is none.
  defp photo(user, opts) do
    case Keyword.get(opts, :photo, false) do
      :url ->
        Avatar.url(user, :thumb)

      true ->
        case Avatar.binary(user, :medium) do
          "data:image/jpeg" <> _rest = data_uri -> data_uri
          _placeholder -> nil
        end

      false ->
        nil
    end
  end

  defp presence(nil), do: nil

  defp presence(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      _trimmed -> value
    end
  end
end
