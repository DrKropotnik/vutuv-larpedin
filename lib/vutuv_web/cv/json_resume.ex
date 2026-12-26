defmodule VutuvWeb.CV.JsonResume do
  @moduledoc """
  The CV in the JSON Resume schema (<https://jsonresume.org>) — the open,
  machine-readable résumé format, so members can feed their vutuv profile
  into the JSON Resume theme/tooling ecosystem.

  Category mapping: employment, self-employment, internships **and** other
  activities become `work` entries (the schema has no separate section for
  them), volunteering becomes `volunteer`, tags become `skills`, spoken
  languages become `languages`, the profile links **and** social media
  accounts become `basics.profiles`, and the address becomes
  `basics.location`. An education faculty has no schema field of its own, so
  it is prefixed to `institution` as `"Faculty, School"`; the bundled HTML
  theme reads the separate value from the built CV map for its muted second
  line. Keys with no value are dropped, as the schema expects. (The schema has
  no birthdate field, so that personal detail rides only on the human-readable
  formats, not here.)
  """

  alias VutuvWeb.CV.LieExport
  alias VutuvWeb.CV.MarkdownBlocks
  alias VutuvWeb.Markdown.Lie

  @schema_url "https://raw.githubusercontent.com/jsonresume/resume-schema/v1.0.0/schema.json"

  def render(cv) do
    cv = LieExport.prepare(cv)

    %{
      "$schema" => @schema_url,
      "basics" =>
        compact(%{
          "name" => cv.name,
          # A title, so plain text; the entries' `summary` below keeps the
          # Markdown source (see `VutuvWeb.CV.MarkdownBlocks`).
          "label" => cv.headline && MarkdownBlocks.plain(cv.headline),
          "email" => contacts(cv, :emails, :email),
          "phone" => contacts(cv, :phones, :phone),
          "url" => cv.profile_url,
          "location" => location(address_entries(cv)),
          "profiles" => profiles(cv.links, cv.social_media)
        }),
      "work" => work(cv.work_groups),
      "volunteer" => volunteer(cv.work_groups),
      "education" => Enum.map(cv.educations, &education/1),
      "skills" => Enum.map(cv.skills, &%{"name" => &1.name}),
      "languages" => Enum.map(cv.languages, &%{"language" => &1.name, "fluency" => &1.fluency}),
      "publications" => Enum.map(cv.publications, &publication/1),
      "certificates" => Enum.map(cv.qualifications, &certificate/1),
      "customSections" =>
        for section <- cv.sections, String.starts_with?(section.key, "custom:") do
          %{
            "title" => section.heading,
            "listingMode" => Map.get(section, :listing_mode, "detailed"),
            "entries" =>
              for entry <- section.entries do
                compact(%{
                  "title" => entry.title,
                  "organization" => entry.organization,
                  "period" => entry.period,
                  "summary" => summary(entry.description)
                })
              end
          }
        end
    }
    |> Enum.reject(fn {_key, value} -> value == [] end)
    |> Map.new()
    |> Jason.encode!(pretty: true)
  end

  defp work(work_groups) do
    for {kind, entries} <- work_groups,
        kind != "volunteer",
        entry <- entries do
      compact(%{
        "name" => entry.organization,
        "position" => entry.title,
        "startDate" => entry.start,
        "endDate" => entry.end,
        "summary" => summary(entry.description)
      })
    end
  end

  defp volunteer(work_groups) do
    for {kind, entries} <- work_groups, kind == "volunteer", entry <- entries do
      compact(%{
        "organization" => entry.organization,
        "position" => entry.title,
        "startDate" => entry.start,
        "endDate" => entry.end,
        "summary" => summary(entry.description)
      })
    end
  end

  # The CV carries the coarse location (city only) as ready-to-print lines,
  # which land in the schema's single `location.address` string.
  defp location([]), do: nil
  defp location(entries), do: %{"address" => Enum.map_join(entries, "; ", &Enum.join(&1, ", "))}

  defp contacts(cv, list_key, value_key) do
    values =
      case Map.get(cv, list_key) do
        list when is_list(list) -> Enum.map(list, & &1[:value])
        _ -> [Map.get(cv, value_key)]
      end

    case values
         |> Enum.filter(&is_binary/1)
         |> Enum.map(&String.trim/1)
         |> Enum.reject(&(&1 == "")) do
      [] -> nil
      present -> Enum.join(present, ", ")
    end
  end

  defp address_entries(cv) do
    case Map.get(cv, :addresses) do
      entries when is_list(entries) ->
        for entry <- entries,
            lines = entry[:lines] || [],
            lines != [] do
          lines
        end

      _ ->
        case Map.get(cv, :address_lines) do
          lines when is_list(lines) and lines != [] -> [lines]
          _ -> []
        end
    end
  end

  # Each profile link and social media account becomes a `profiles` entry (the
  # link's description / the account's network name is the network); a link
  # without a URL is dropped, a social account keeps its handle as `username`
  # even when its provider has no URL scheme. No profiles at all drops the
  # whole key.
  defp profiles(links, social) do
    from_links =
      for %{url: url} = link <- links, is_binary(url) and url != "" do
        compact(%{"network" => link.label, "url" => url})
      end

    from_social =
      for account <- social do
        compact(%{
          "network" => account[:network] || account.provider,
          "username" => account.handle,
          "url" => account.url
        })
      end

    case from_links ++ from_social do
      [] -> nil
      entries -> entries
    end
  end

  defp education(entry) do
    faculty = Map.get(entry, :faculty)

    compact(%{
      "institution" =>
        [faculty, entry.school]
        |> Enum.filter(&present?/1)
        |> Enum.join(", "),
      "studyType" => entry.degree,
      "area" => entry.field_of_study,
      "startDate" => entry.start,
      "endDate" => entry.end,
      "summary" => summary(entry.description)
    })
  end

  defp present?(value) when is_binary(value), do: String.trim(value) != ""
  defp present?(nil), do: false
  defp present?(_value), do: true

  # A JSON Resume `certificates[]` entry (name / date / issuer / url); certs
  # and licences alike map here, the only credential section the schema has.
  # The JSON Resume `publications` entry: name, publisher, releaseDate, url,
  # summary — the schema's own field names.
  defp publication(publication) do
    compact(%{
      "name" => publication.name,
      "publisher" => publication.publisher,
      "releaseDate" => publication.date,
      "url" => publication.url,
      "summary" => summary(publication.summary)
    })
  end

  # A `summary` keeps the Markdown source (the schema's field is CommonMark),
  # but an exaggeration mark is an editing mark, not a fact (phase 4g): the
  # markers come off and the text a theme renders stays.
  defp summary(nil), do: nil
  defp summary(text), do: Lie.strip(text)

  defp certificate(qualification) do
    compact(%{
      "name" => qualification.name,
      "date" => qualification.date,
      "issuer" => qualification.issuer,
      "url" => qualification.url
    })
  end

  defp compact(map) do
    map
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
    |> Map.new()
  end
end
