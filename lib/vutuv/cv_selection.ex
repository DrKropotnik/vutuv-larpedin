defmodule Vutuv.CvSelection do
  @moduledoc """
  The CV builder's include/exclude selection, persisted **per item**.

  Every toggle in `VutuvWeb.CVLive` maps to `auto_hide?` on the item it
  governs — the universal "is this in the CV at all" flag
  (`Vutuv.CvVisibility`):

    * entries (work, education, custom-section), tags, links, qualifications,
      languages, publications and social media accounts each carry their own
      `auto_hide?` column;
    * the contact rows (emails, phone numbers, addresses) do too — for the two
      contact tables the flag stays in lockstep with `cv_member_display`
      through their `cv_changeset/2`;
    * the identity fields that live on the user row (name, photo, headline,
      date of birth, profile link) are the `auto_hide_*?` columns on `users`.

  Section-level and card-level toggles ("hide the whole Tags card") sink to
  *every* item in that section or card — per-item storage, no separate
  remembered key list (`Vutuv.CvPreferences` is retired for this).

  `hide_keys/2` derives the builder's starting hide set from the persisted
  flags; `persist/3` writes the current selection back on the builder's
  explicit **Save**.
  """

  import Ecto.Changeset, only: [change: 2]

  alias Vutuv.Accounts.Email
  alias Vutuv.Accounts.User
  alias Vutuv.Profiles.Address
  alias Vutuv.Profiles.CustomSectionEntry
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

  # The identity fields that live on the user row rather than on an item of
  # their own, as `{builder key, users column}`.
  @identity_columns [
    {"name", :auto_hide_name?},
    {"photo", :auto_hide_photo?},
    {"headline", :auto_hide_headline?},
    {"birthdate", :auto_hide_birthdate?},
    {"url", :auto_hide_url?}
  ]

  # The card-level toggles and the CV list each one sinks into.
  @card_lists %{
    "tags" => :skills,
    "links" => :links,
    "qualifications" => :qualifications,
    "languages" => :languages,
    "publications" => :publications,
    "social_media" => :social_media
  }

  # A card list and the schema its rows live in.
  @card_schemas %{
    skills: UserTag,
    links: Url,
    qualifications: Qualification,
    languages: Language,
    publications: Publication,
    social_media: SocialMediaAccount
  }

  # The contact rows behind the email/phone/address identity toggles, as
  # `{builder key, user association, schema, cv_changeset?}`. The two contact
  # tables keep `auto_hide?` in lockstep with `cv_member_display`
  # (`Vutuv.CvVisibility.cast_cv_fields/2`), so they go through their
  # `cv_changeset/2`; addresses have no display mode and take a plain change.
  @contact_keys [
    {"email", :emails, Email, true},
    {"phone", :phone_numbers, PhoneNumber, true},
    {"address", :addresses, Address, false}
  ]

  @doc """
  The builder's starting hide set: every key whose persisted state says "leave
  this out of my CV" — the identity columns that are on, the contact rows
  where every row of a kind is flagged, the section/card keys whose every item
  is flagged, and every individually flagged entry. A key for something the
  member no longer has simply never appears.
  """
  def hide_keys(_cv, nil), do: MapSet.new()

  def hide_keys(cv, user) do
    (identity_keys(user) ++
       contact_keys(user) ++ card_keys(cv) ++ section_keys(cv) ++ entry_keys(cv))
    |> MapSet.new()
  end

  defp identity_keys(user) do
    for {key, column} <- @identity_columns, Map.get(user, column) == true, do: key
  end

  # An email/phone/address toggle is hidden only when every row of that kind is
  # flagged: the builder offers one toggle per kind, so a mixed state reads as
  # "shown" (the visible rows still render). The associations may be unloaded
  # (the controller does not preload them); an unloaded kind simply contributes
  # no key — `CV.build` already drops contact rows hidden for the viewer, so a
  # direct render never shows them either way.
  defp contact_keys(user) do
    for {key, assoc, _schema, _cv?} <- @contact_keys,
        rows = assoc_rows(user, assoc),
        rows != [],
        Enum.all?(rows, & &1.auto_hide?),
        do: key
  end

  # The association's rows, or `[]` when it is not loaded. An unloaded
  # association reads as `%Ecto.Association.NotLoaded{}` (the key exists on the
  # struct), so `Map.get/3`'s default never applies and it must be filtered.
  defp assoc_rows(user, assoc) do
    case Map.get(user, assoc, []) do
      rows when is_list(rows) -> rows
      _not_loaded -> []
    end
  end

  defp card_keys(cv) do
    for {key, list_key} <- @card_lists,
        entries = Map.fetch!(cv, list_key),
        entries != [],
        Enum.all?(entries, & &1.auto_hide?),
        do: key
  end

  defp section_keys(cv) do
    for section <- cv.sections,
        section.entries != [],
        Enum.all?(section.entries, & &1.auto_hide?),
        do: section.key
  end

  defp entry_keys(cv) do
    for section <- cv.sections, entry <- section.entries, entry[:auto_hide?], do: entry.id
  end

  @doc """
  Write the builder's current selection back to the items: every entry, card
  row and contact row gets `auto_hide?` set from the hide set (a section or
  card key hides all of its items), and the identity columns on the user
  follow their keys. Runs in one transaction; a failing changeset rolls the
  whole save back. Rows the member deleted since the builder loaded are
  skipped.
  """
  def persist(user, cv, hide, opts \\ []) do
    Repo.transaction(fn ->
      user = Repo.preload(user, Enum.map(@contact_keys, fn {_key, assoc, _s, _cv?} -> assoc end))

      with :ok <- persist_identity(user, hide),
           :ok <- persist_contacts(user, hide),
           :ok <- persist_primary_contacts(user, Keyword.get(opts, :primary_contacts)),
           :ok <- persist_contact_selections(user, Keyword.get(opts, :contact_selections)),
           :ok <- persist_period_mode(user, Keyword.get(opts, :period_mode)),
           :ok <-
             persist_workplace_below_title(user, Keyword.get(opts, :workplace_below_title)),
           :ok <-
             persist_section_order(
               user,
               cv,
               Keyword.get(opts, :section_order),
               Keyword.get(opts, :original_section_order)
             ),
           :ok <- persist_entry_periods(cv, Keyword.get(opts, :entry_periods)),
           :ok <- persist_style(user, Keyword.get(opts, :style)),
           :ok <- persist_templates(user, Keyword.get(opts, :templates)),
           :ok <- persist_ignore_auto_hide(user, Keyword.get(opts, :ignore_auto_hide)),
           :ok <- persist_sign_pdf(user, Keyword.get(opts, :sign_pdf)),
           :ok <- persist_density(user, Keyword.get(opts, :density)),
           :ok <- persist_entries(cv, hide) do
        user
      else
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  defp persist_identity(user, hide) do
    attrs =
      for {key, column} <- @identity_columns,
          value = MapSet.member?(hide, key),
          value != Map.get(user, column),
          into: %{},
          do: {column, value}

    if attrs == %{} do
      :ok
    else
      case Repo.update(change(user, attrs)) do
        {:ok, _user} -> :ok
        {:error, changeset} -> {:error, changeset}
      end
    end
  end

  # The member's chosen CV contact per kind (todo #15). Only ids that belong to
  # one of the member's own rows of that kind are written; a stale or foreign id
  # is ignored rather than failing the whole save (the row may have been deleted
  # between loading the builder and saving). nil clears the choice.
  defp persist_primary_contacts(user, primary) when is_map(primary) do
    attrs =
      for {key, column, assoc} <- [
            {"email", :cv_primary_email_id, :emails},
            {"phone", :cv_primary_phone_id, :phone_numbers},
            {"address", :cv_primary_address_id, :addresses}
          ],
          id = Map.get(primary, key),
          rows = assoc_rows(user, assoc),
          is_nil(id) or Enum.any?(rows, &(&1.id == id)),
          Map.get(user, column) != id,
          into: %{},
          do: {column, id}

    update_user(user, attrs)
  end

  defp persist_primary_contacts(_user, _primary), do: :ok

  # The multi-contact selections: each kind maps to a list of contact ids.
  # Only ids belonging to the member are stored; a list (including []) is an
  # explicit choice, and the legacy primary pointer follows the first choice.
  defp persist_contact_selections(user, selections) when is_map(selections) do
    attrs =
      Enum.reduce(
        [
          {"email", :cv_email_ids, :cv_primary_email_id, :emails},
          {"phone", :cv_phone_ids, :cv_primary_phone_id, :phone_numbers},
          {"address", :cv_address_ids, :cv_primary_address_id, :addresses}
        ],
        %{},
        fn {kind, array_column, pointer_column, assoc}, acc ->
          case Map.fetch(selections, kind) do
            {:ok, ids} when is_list(ids) ->
              rows = assoc_rows(user, assoc)
              allowed = MapSet.new(rows, & &1.id)
              kept = ids |> Enum.filter(&MapSet.member?(allowed, &1)) |> Enum.uniq()
              pointer = List.first(kept)

              acc
              |> Map.put(array_column, kept)
              |> maybe_put(pointer_column, pointer, Map.get(user, pointer_column) != pointer)

            _ ->
              acc
          end
        end
      )

    update_user(user, attrs)
  end

  defp persist_contact_selections(_user, _selections), do: :ok

  # The CV-wide date-display default. Only the two supported modes are stored;
  # anything else (including nil from a stale builder) leaves the current value
  # alone rather than silently resetting the member's choice.
  defp persist_period_mode(user, mode) do
    case normalize_period_mode(mode) do
      nil -> :ok
      value when value == user.cv_period_mode -> :ok
      value -> update_user(user, %{cv_period_mode: value})
    end
  end

  # The work-entry layout choice. Only an explicit boolean is written, so a
  # stale builder page cannot flip it back by omission.
  defp persist_workplace_below_title(user, value) when is_boolean(value) do
    case Repo.get!(User, user.id) do
      %{cv_workplace_below_title?: ^value} -> :ok
      fresh -> update_user(fresh, %{cv_workplace_below_title?: value})
    end
  end

  defp persist_workplace_below_title(_user, _value), do: :ok

  defp persist_entry_periods(cv, periods) when is_map(periods) do
    if map_size(periods) == 0 do
      :ok
    else
      results =
        for section <- cv.sections,
            entry <- section.entries,
            Map.has_key?(periods, entry.id) do
          value = normalize_period_mode(Map.get(periods, entry.id))
          update_entry_period(section_module(section), entry.id, value)
        end

      collect(results)
    end
  end

  defp persist_entry_periods(_cv, _periods), do: :ok

  # Batch 5: the builder's export choices that used to live for the socket's
  # life only. Each is written on an explicit save and only when the value is
  # one this surface offers — a stale builder page can never reset a choice by
  # omission (the same discipline as the period/workplace options above).
  defp persist_style(user, style) when style in [:classic, :wikipedia, "classic", "wikipedia"] do
    value = to_string(style)
    if user.cv_style == value, do: :ok, else: update_user(user, %{cv_style: value})
  end

  defp persist_style(_user, _style), do: :ok

  # The three template/theme selections, as `{opt key, users column}`. A key
  # that is absent leaves the stored choice alone; a nil value is the explicit
  # "built-in renderer" choice and is stored as nil.
  @template_columns [
    {:latex_template, :cv_latex_template},
    {:html_template, :cv_html_template},
    {:jsonresume_theme, :cv_jsonresume_theme}
  ]

  defp persist_templates(user, templates) when is_map(templates) do
    attrs =
      for {opt_key, column} <- @template_columns,
          Map.has_key?(templates, opt_key),
          value = Map.fetch!(templates, opt_key),
          is_nil(value) or is_binary(value),
          Map.get(user, column) != value,
          into: %{},
          do: {column, value}

    update_user(user, attrs)
  end

  defp persist_templates(_user, _templates), do: :ok

  defp persist_ignore_auto_hide(user, value) when is_boolean(value) do
    if user.cv_ignore_auto_hide? == value,
      do: :ok,
      else: update_user(user, %{cv_ignore_auto_hide?: value})
  end

  defp persist_ignore_auto_hide(_user, _value), do: :ok

  defp persist_sign_pdf(user, value) when is_boolean(value) do
    if user.cv_sign_pdf? == value, do: :ok, else: update_user(user, %{cv_sign_pdf?: value})
  end

  defp persist_sign_pdf(_user, _value), do: :ok

  defp persist_density(user, density)
       when density in [:standard, :compact, "standard", "compact"] do
    value = to_string(density)

    if Map.get(user, :cv_density) == value,
      do: :ok,
      else: update_user(user, %{cv_density: value})
  end

  defp persist_density(_user, _density), do: :ok

  defp normalize_period_mode(value) when value in ["months", "seasons", :months, :seasons],
    do: to_string(value)

  defp normalize_period_mode(_value), do: nil

  defp update_entry_period(module, id, value) do
    case Repo.get_by(module, id: id) do
      nil ->
        :ok

      %{cv_period_mode: ^value} ->
        :ok

      row ->
        case Repo.update(change(row, %{cv_period_mode: value})) do
          {:ok, _row} -> :ok
          {:error, changeset} -> {:error, changeset}
        end
    end
  end

  defp maybe_put(attrs, key, value, true), do: Map.put(attrs, key, value)
  defp maybe_put(attrs, _key, _value, false), do: attrs

  # The member's chosen whole-section order (todo #14). Unknown keys are
  # dropped and unlisted sections keep their current relative order after the
  # listed ones, so a stale builder page can never empty the CV. An order that
  # matches the current one writes nothing.
  defp persist_section_order(user, cv, order, original) when is_list(order) do
    # `cv` may already be the builder's re-ordered preview, so the fallback
    # order is the one the CV was built with (the caller passes it), not the
    # preview's current order — otherwise a move would look like no change.
    current = original || Enum.map(cv.sections, & &1.key)
    known = MapSet.new(current)
    listed = order |> Enum.filter(&MapSet.member?(known, &1)) |> Enum.uniq()
    full = listed ++ Enum.reject(current, &(&1 in listed))
    stored = user.cv_section_order || current

    if full == stored do
      :ok
    else
      update_user(user, %{cv_section_order: full})
    end
  end

  defp persist_section_order(_user, _cv, _order, _original), do: :ok

  defp update_user(_user, attrs) when attrs == %{}, do: :ok

  defp update_user(user, attrs) do
    case Repo.update(change(user, attrs)) do
      {:ok, _user} -> :ok
      {:error, changeset} -> {:error, changeset}
    end
  end

  defp persist_contacts(user, hide) do
    results =
      for {key, assoc, schema, cv?} <- @contact_keys do
        hidden? = MapSet.member?(hide, key)

        Enum.map(assoc_rows(user, assoc), &update_contact(&1, hidden?, schema, cv?))
      end

    collect(results)
  end

  # One contact row's flag. The two contact tables keep `auto_hide?` in
  # lockstep with `cv_member_display`, so they go through their `cv_changeset/2`;
  # a plain table takes a bare change.
  defp update_contact(row, hidden?, schema, cv?) do
    changeset =
      if cv?,
        do: schema.cv_changeset(row, %{auto_hide?: hidden?}),
        else: change(row, %{auto_hide?: hidden?})

    Repo.update(changeset)
  end

  defp persist_entries(cv, hide) do
    section_results =
      for section <- cv.sections do
        module = section_module(section)
        section_hidden? = MapSet.member?(hide, section.key)

        Enum.map(section.entries, fn entry ->
          update_row(module, entry.id, MapSet.member?(hide, entry.id) or section_hidden?)
        end)
      end

    card_results =
      for {key, list_key} <- @card_lists do
        card_hidden? = MapSet.member?(hide, key)
        schema = Map.fetch!(@card_schemas, list_key)

        Enum.map(Map.fetch!(cv, list_key), fn entry ->
          update_row(schema, entry.id, MapSet.member?(hide, entry.id) or card_hidden?)
        end)
      end

    collect(section_results ++ card_results)
  end

  defp section_module(%{source: :work_experiences}), do: WorkExperience
  defp section_module(%{source: :educations}), do: Education
  defp section_module(%{source: :custom_section_entries}), do: CustomSectionEntry

  # A row the member deleted between loading the builder and saving has
  # nothing to sink; every other row takes the flag (a plain change — these
  # schemas' own changesets do not all cast `auto_hide?`, and the builder only
  # ever writes this one boolean).
  defp update_row(module, id, hidden?) do
    case Repo.get_by(module, id: id) do
      nil ->
        :ok

      row ->
        case Repo.update(change(row, %{auto_hide?: hidden?})) do
          {:ok, _row} -> :ok
          {:error, changeset} -> {:error, changeset}
        end
    end
  end

  # `results` is a nested list of `:ok` / `{:error, changeset}`; the first
  # error wins (the transaction rolls the whole save back anyway).
  defp collect(results) do
    case results |> List.flatten() |> Enum.find(&match?({:error, _}, &1)) do
      nil -> :ok
      {:error, changeset} -> {:error, changeset}
    end
  end
end
