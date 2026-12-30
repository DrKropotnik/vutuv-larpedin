defmodule Vutuv.ProfileTranslations do
  @moduledoc """
  Per-element translations of a member's profile content (phase 9 first
  slice — the French alternate profile).

  A member writes their profile in the original language (English) and may
  add a translation per field and locale here. Rendering overlays the
  translation whenever one exists and falls back to the original otherwise,
  so a profile never shows a blank because a translation is missing —
  `apply_user_overlay/2` and `apply_sections_overlay/2` are the two seams
  the CV build and the profile page take their locale through. The
  originals stay in the elements' own columns and every manage page keeps
  reading them, so editing never sees a translated value.

  The element catalogue is closed: `@catalog/0` maps each kind to its
  translatable fields. Member-defined sections (phase 4e) ride the same
  machinery through the `custom_section` / `custom_section_entry` kinds, so
  a new custom section is translatable with no schema change.

  Autosuggested translations (a later slice) will land here as drafts the
  member reviews and accepts — never auto-published — and the whole online
  path stays behind the installation's `online_profile_translation` flag
  plus the member's `:profile_translation_online?` consent pref, both off
  by default (`Vutuv.Settings`, `Vutuv.Prefs`).
  """

  import Ecto.Query

  alias Vutuv.Profiles.CustomSection
  alias Vutuv.Profiles.CustomSectionEntry
  alias Vutuv.Profiles.CustomSections
  alias Vutuv.Profiles.Education
  alias Vutuv.Profiles.Language
  alias Vutuv.Profiles.ProfileTranslation
  alias Vutuv.Profiles.Publication
  alias Vutuv.Profiles.Qualification
  alias Vutuv.Profiles.SocialMediaAccount
  alias Vutuv.Profiles.Url
  alias Vutuv.Profiles.WorkExperience
  alias Vutuv.Repo

  # The element kinds and their translatable fields, in display order. The
  # field names are the schema fields the overlay writes
  # (`String.to_existing_atom/1` below); a kind outside this catalogue is not
  # translatable at all, and neither is a field outside its kind's list. The
  # ordered list is the source of truth — `kinds/0` reads its order, the map
  # only answers lookups (a plain map's key order is an implementation
  # detail, never the catalogue's).
  @catalog_entries [
    {"user", ~w(first_name last_name headline)},
    {"work_experience", ~w(title organization description)},
    {"education", ~w(school degree faculty field_of_study description)},
    {"qualification", ~w(name issuer)},
    {"publication", ~w(title authors publisher description)},
    {"url", ~w(description)},
    {"social_media_account", ~w(label)},
    {"custom_section", ~w(title)},
    {"custom_section_entry", ~w(title organization description)},
    {"language", ~w(custom_name)}
  ]

  @catalog Map.new(@catalog_entries)

  # The kind → schema for the ownership check on write. `custom_section_entry`
  # has no user_id of its own — it is owned through its section — and the
  # "user" kind is the member themself, so neither lives here.
  @schemas %{
    "work_experience" => WorkExperience,
    "education" => Education,
    "qualification" => Qualification,
    "publication" => Publication,
    "url" => Url,
    "social_media_account" => SocialMediaAccount,
    "custom_section" => CustomSection,
    "language" => Language
  }

  # The kind → preloaded association the overlay walks on the user struct.
  # An association that is not loaded is skipped, so the overlay is safe on
  # any partially-preloaded user.
  @assocs %{
    "work_experience" => :work_experiences,
    "education" => :educations,
    "qualification" => :qualifications,
    "publication" => :publications,
    "language" => :languages,
    "social_media_account" => :social_media_accounts,
    "url" => :urls,
    "custom_section" => :custom_sections
  }

  # The language the profile originals are written in. A translation never
  # applies to it — the original *is* that locale's rendering — and
  # `fetch/2` answers an empty map for it without a query.
  @original_locale "en"

  @doc "The catalogue: element kind => translatable fields, in display order."
  def catalog, do: @catalog

  @doc "The element kinds, in catalogue order."
  def kinds, do: Enum.map(@catalog_entries, &elem(&1, 0))

  @doc "The translatable fields of one kind; raises on an unknown kind."
  def fields(kind), do: Map.fetch!(@catalog, kind)

  @doc "Whether `field` is translatable for `kind`."
  def translatable?(kind, field), do: field in Map.get(@catalog, kind, [])

  @doc "The locale the profile originals are written in."
  def original_locale, do: @original_locale

  @doc """
  The member's translations for `locale`, keyed `{kind, subject_id, field}`.

  `nil`, `""` and the original locale answer an empty map without a query,
  so every untouched profile renders exactly as before.
  """
  def fetch(user_id, locale)

  def fetch(_user_id, locale) when locale in [nil, ""] or locale == @original_locale, do: %{}

  def fetch(user_id, locale) do
    from(t in ProfileTranslation,
      where: t.user_id == ^user_id and t.locale == ^locale
    )
    |> Repo.all()
    |> Map.new(fn t -> {{t.subject_kind, t.subject_id, t.field}, t.text} end)
  end

  @doc """
  Convenience of `fetch/2` + `apply_user_overlay/2`: the member's user struct
  with `locale`'s translations overlaid onto their identity fields and every
  loaded profile relation.
  """
  def overlay(user, locale), do: apply_user_overlay(user, fetch(user.id, locale))

  @doc """
  Overlay `translations` (as `fetch/2` returns) onto `user` and its loaded
  profile relations, in memory: every catalogue field with a translation
  takes the translated text, every missing one keeps the original. An empty
  map returns the user untouched, so the common English path costs no work.
  """
  def apply_user_overlay(user, translations) when map_size(translations) == 0, do: user

  def apply_user_overlay(user, translations) do
    user
    |> overlay_fields("user", user.id, translations)
    |> overlay_assocs(translations)
    |> overlay_custom_sections(translations)
  end

  @doc """
  Overlay a custom-sections list (with their entries, as
  `CustomSections.list_for_user/1` returns) from `fetch/2`'s map.
  """
  def apply_sections_overlay(sections, translations) when map_size(translations) == 0,
    do: sections

  def apply_sections_overlay(sections, translations) do
    Enum.map(sections, fn section ->
      section = overlay_fields(section, "custom_section", section.id, translations)

      # An un-preloaded association reads as `%Ecto.Association.NotLoaded{}`
      # (the codebase's standing idiom), so the value's shape — never a key
      # check — decides whether there is anything to overlay.
      case Map.get(section, :entries) do
        entries when is_list(entries) ->
          Map.put(section, :entries, overlay_rows(entries, "custom_section_entry", translations))

        _not_loaded ->
          section
      end
    end)
  end

  defp overlay_assocs(user, translations) do
    Enum.reduce(@assocs, user, fn {kind, assoc}, acc ->
      case Map.get(acc, assoc) do
        rows when is_list(rows) ->
          Map.put(acc, assoc, overlay_rows(rows, kind, translations))

        _not_loaded ->
          acc
      end
    end)
  end

  defp overlay_custom_sections(user, translations) do
    case Map.get(user, :custom_sections) do
      sections when is_list(sections) ->
        Map.put(user, :custom_sections, apply_sections_overlay(sections, translations))

      _not_loaded ->
        user
    end
  end

  defp overlay_rows(rows, kind, translations) do
    Enum.map(rows, fn row -> overlay_fields(row, kind, row.id, translations) end)
  end

  # One struct's catalogue fields from the translations map. The map keys
  # come from the database, but only catalogue fields are ever looked up,
  # so `String.to_existing_atom/1` below only ever meets the schema fields.
  defp overlay_fields(struct, kind, subject_id, translations) do
    Enum.reduce(fields(kind), struct, fn field, acc ->
      overlay_field(acc, kind, subject_id, field, translations)
    end)
  end

  defp overlay_field(acc, kind, subject_id, field, translations) do
    case Map.fetch(translations, {kind, subject_id, field}) do
      {:ok, text} -> overlay_value(acc, field, text)
      :error -> acc
    end
  end

  defp overlay_value(acc, field, text) do
    case String.trim(text || "") do
      "" -> acc
      trimmed -> Map.put(acc, String.to_existing_atom(field), trimmed)
    end
  end

  # ── The editor (the /settings/translations page) ──

  @doc """
  The member's profile elements as editor groups, one per catalogue kind
  that has elements (the `user` kind always): each element carries its id,
  a display label and its catalogue fields with the original and the
  `locale` translation side by side. Custom-section entries join a flat
  group, labelled with their section's title so entries of different
  sections stay tellable apart.
  """
  def editor_groups(user, locale) do
    user =
      Repo.preload(user,
        work_experiences: WorkExperience.order_by_date(WorkExperience),
        educations: Education.order_by_date(Education),
        qualifications: Qualification.valid_first() |> Qualification.ordered(),
        publications: Publication.ordered(),
        languages: Language.ordered(),
        urls: Url.ordered(),
        social_media_accounts: SocialMediaAccount.ordered()
      )

    translations = fetch(user.id, locale)
    custom_sections = CustomSections.list_for_user(user.id)

    [user_group(user, translations)] ++
      row_groups(user, translations) ++ custom_groups(custom_sections, translations)
  end

  @doc """
  Per-kind completeness over editor groups: `{done, total}` — the fields
  with a translation over the fields whose original has content (an empty
  original has nothing to translate). Plus the `:all` bucket.
  """
  def completeness(groups) do
    per_kind =
      Map.new(groups, fn group ->
        {done, total} = count_group(group)
        {group.kind, {done, total}}
      end)

    all =
      Enum.reduce(per_kind, {0, 0}, fn {_kind, {done, total}}, {acc_done, acc_total} ->
        {acc_done + done, acc_total + total}
      end)

    Map.put(per_kind, :all, all)
  end

  defp count_group(group) do
    Enum.reduce(group.elements, {0, 0}, fn element, acc ->
      Enum.reduce(element.fields, acc, &count_field/2)
    end)
  end

  defp count_field(field, {done, total}) do
    if present?(field.original) do
      {if(present?(field.translated), do: done + 1, else: done), total + 1}
    else
      {done, total}
    end
  end

  defp user_group(user, translations) do
    %{
      kind: "user",
      elements: [
        %{
          id: user.id,
          label: element_label("user", user),
          fields: Enum.map(fields("user"), &field_row(user, &1, translations))
        }
      ]
    }
  end

  defp row_groups(user, translations) do
    [
      {"work_experience", :work_experiences},
      {"education", :educations},
      {"qualification", :qualifications},
      {"publication", :publications},
      {"url", :urls},
      {"social_media_account", :social_media_accounts},
      {"language", :languages}
    ]
    |> Enum.flat_map(fn {kind, assoc} ->
      case Map.fetch!(user, assoc) do
        [] ->
          []

        rows ->
          [
            %{
              kind: kind,
              elements:
                Enum.map(rows, fn row ->
                  %{
                    id: row.id,
                    label: element_label(kind, row),
                    fields: Enum.map(fields(kind), &field_row(row, &1, translations))
                  }
                end)
            }
          ]
      end
    end)
  end

  defp custom_groups(sections, translations) do
    section_elements =
      Enum.map(sections, fn section ->
        %{
          id: section.id,
          label: element_label("custom_section", section),
          fields: Enum.map(fields("custom_section"), &field_row(section, &1, translations))
        }
      end)

    entry_elements =
      for section <- sections, entry <- section.entries do
        %{
          id: entry.id,
          label: join([element_label("custom_section_entry", entry), section.title], " — "),
          fields: Enum.map(fields("custom_section_entry"), &field_row(entry, &1, translations))
        }
      end

    Enum.reject(
      [
        %{kind: "custom_section", elements: section_elements},
        %{kind: "custom_section_entry", elements: entry_elements}
      ],
      &(&1.elements == [])
    )
  end

  defp field_row(struct, field, translations) do
    atom = String.to_existing_atom(field)

    %{
      field: field,
      original: Map.get(struct, atom),
      translated: Map.get(translations, {struct_kind(struct), struct.id, field})
    }
  end

  # The kind a field_row's struct belongs to — the editor only ever builds
  # rows for the kind its group carries, so this reads the struct's own
  # schema rather than threading the kind through every call.
  defp struct_kind(%Vutuv.Accounts.User{}), do: "user"
  defp struct_kind(%WorkExperience{}), do: "work_experience"
  defp struct_kind(%Education{}), do: "education"
  defp struct_kind(%Qualification{}), do: "qualification"
  defp struct_kind(%Publication{}), do: "publication"
  defp struct_kind(%Url{}), do: "url"
  defp struct_kind(%SocialMediaAccount{}), do: "social_media_account"
  defp struct_kind(%CustomSection{}), do: "custom_section"
  defp struct_kind(%CustomSectionEntry{}), do: "custom_section_entry"
  defp struct_kind(%Language{}), do: "language"

  defp element_label("user", user), do: Vutuv.Identity.display_name(user)
  defp element_label("work_experience", row), do: join([row.title, row.organization], ", ")
  defp element_label("education", row), do: join([row.school, row.degree], ", ")
  defp element_label("qualification", row), do: row.name
  defp element_label("publication", row), do: row.title
  defp element_label("url", row), do: row.description || row.value
  defp element_label("social_media_account", row), do: row.label || row.provider || row.value

  defp element_label("custom_section", row), do: row.title

  # An entry with no title or organization labels itself by its section
  # alone (the group label joins the two with an em dash).
  defp element_label("custom_section_entry", row), do: row.title || row.organization

  defp element_label("language", row), do: Language.display_name(row)

  defp join(parts, sep), do: parts |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(sep)

  defp present?(nil), do: false
  defp present?(value), do: String.trim(value) != ""

  # ── Writing ──

  @doc """
  Write (or clear) one element's field translations for `locale`.

  `texts` is the submitted `%{field => text}` map: a blank text clears the
  field's translation row (the element falls back to its original), a
  non-blank one upserts it. Every kind and field must be in the catalogue
  and the subject must belong to `user` — a forged subject id is refused,
  never written under this member's user_id.
  """
  def put_fields(user, subject_kind, subject_id, locale, texts) do
    with :ok <- validate_write(user, subject_kind, subject_id, texts) do
      persist_fields(user, subject_kind, subject_id, locale, texts)
    end
  end

  defp validate_write(user, kind, subject_id, texts) do
    cond do
      not Map.has_key?(@catalog, kind) ->
        {:error, :unknown_kind}

      not Enum.all?(Map.keys(texts), &translatable?(kind, &1)) ->
        {:error, :not_translatable}

      not subject_owned?(user, kind, subject_id) ->
        {:error, :forbidden}

      true ->
        :ok
    end
  end

  defp persist_fields(user, kind, subject_id, locale, texts) do
    Repo.transaction(fn ->
      Enum.map(texts, fn {field, text} ->
        persist_field(user, kind, subject_id, locale, field, text)
      end)
    end)
  end

  defp persist_field(user, kind, subject_id, locale, field, text) do
    case put_or_clear(user, kind, subject_id, locale, field, text) do
      {:ok, row} -> row
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  defp put_or_clear(user, kind, subject_id, locale, field, text) do
    case String.trim(text || "") do
      "" -> clear_field(user, kind, subject_id, locale, field)
      trimmed -> upsert_field(user, kind, subject_id, locale, field, trimmed)
    end
  end

  defp clear_field(user, kind, subject_id, locale, field) do
    case Repo.get_by(ProfileTranslation, row_keys(user, kind, subject_id, locale, field)) do
      nil -> {:ok, nil}
      row -> Repo.delete(row)
    end
  end

  defp upsert_field(user, kind, subject_id, locale, field, text) do
    keys = row_keys(user, kind, subject_id, locale, field)

    case Repo.get_by(ProfileTranslation, keys) do
      nil ->
        %ProfileTranslation{}
        |> ProfileTranslation.changeset(Map.merge(keys, %{text: text}))
        |> Repo.insert()

      row ->
        row |> ProfileTranslation.changeset(%{text: text}) |> Repo.update()
    end
  end

  defp row_keys(user, kind, subject_id, locale, field) do
    %{
      user_id: user.id,
      subject_kind: kind,
      subject_id: subject_id,
      field: field,
      locale: locale
    }
  end

  # The subject must be the member's own row (or the member themself): a
  # translations row always carries the writer's user_id, so a forged
  # subject_id from another member would otherwise plant text under this
  # member's overlay.
  defp subject_owned?(user, "user", subject_id) do
    match?({:ok, id} when id == user.id, Ecto.UUID.cast(subject_id))
  end

  defp subject_owned?(user, "custom_section_entry", subject_id) do
    case Ecto.UUID.cast(subject_id) do
      {:ok, uuid} ->
        Repo.exists?(
          from(e in CustomSectionEntry,
            join: s in CustomSection,
            on: s.id == e.section_id,
            where: e.id == ^uuid and s.user_id == ^user.id
          )
        )

      _ ->
        false
    end
  end

  defp subject_owned?(user, kind, subject_id) do
    schema = Map.fetch!(@schemas, kind)

    case Ecto.UUID.cast(subject_id) do
      {:ok, uuid} ->
        Repo.exists?(from(s in schema, where: s.id == ^uuid and s.user_id == ^user.id))

      _ ->
        false
    end
  end
end
