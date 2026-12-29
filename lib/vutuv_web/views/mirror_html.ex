defmodule VutuvWeb.MirrorHTML do
  @moduledoc false
  use VutuvWeb, :html

  alias VutuvWeb.ImportHTML

  embed_templates("../templates/mirror/*")

  @doc "A UTC timestamp for the mirror page, or an empty string."
  def fmt(nil), do: ""
  def fmt(%DateTime{} = at), do: Calendar.strftime(at, "%Y-%m-%d %H:%M")
  def fmt(other), do: to_string(other)

  # ── The preview page (batch 6) ──

  @doc """
  A candidate row's text: what the entry is, and what ticking it means —
  "already on your profile" for a link, "the remote changed" for an update,
  "the remote no longer lists it" for a removal. The ORCID/LinkedIn import
  rows read the same way on purpose, so the three previews feel like one.
  """
  def candidate_label(%{type: :headline} = candidate) do
    gettext("Headline: %{text}", text: candidate.title)
  end

  def candidate_label(candidate) do
    base =
      [candidate[:title], candidate[:facts]]
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.join(" · ")

    case candidate[:type] do
      :link ->
        "#{base} (#{gettext("already on your profile — tick to link it")})"

      :update ->
        "#{base} (#{gettext("the remote changed")})"

      :remove ->
        "#{base} (#{gettext("the remote no longer lists it")})"

      _ ->
        base
    end
  end

  @doc """
  An info row's text: what the remote could not offer, what the local form
  would reject, what diverged and waits on the mirrors page.
  """
  def info_label(%{type: :section_error} = info) do
    gettext("The remote installation does not serve this section (%{reason}).", reason: info.note)
  end

  def info_label(%{type: :diverged} = info) do
    gettext("%{title}: %{note} — resolve it on the mirrors page.",
      title: info.title,
      note: info.note
    )
  end

  def info_label(%{type: :invalid} = info) do
    gettext("%{title}: your profile form would reject it — %{note}",
      title: info.title,
      note: info.note
    )
  end

  def info_label(%{type: :stale_record} = info) do
    gettext("A tracked row is already gone — %{note}.", note: info.note)
  end

  def info_label(info) do
    gettext("%{title}: %{note}", title: info.title, note: info.note)
  end

  @doc """
  The section's human name — the import summary's labels where the sections
  overlap, so a mirror and an import never name the same section differently.
  """
  def section_name("work_experiences"), do: ImportHTML.section_label(:positions)
  def section_name("educations"), do: ImportHTML.section_label(:educations)
  def section_name("qualifications"), do: ImportHTML.section_label(:certifications)
  def section_name("languages"), do: ImportHTML.section_label(:languages)
  def section_name("publications"), do: ImportHTML.section_label(:publications)
  def section_name("links"), do: ImportHTML.section_label(:urls)
  def section_name("social_media_accounts"), do: ImportHTML.section_label(:social)
  def section_name("phone_numbers"), do: ImportHTML.section_label(:phones)
  def section_name("profile"), do: ImportHTML.section_label(:profile)
  def section_name("messengers"), do: gettext("Messengers")
  def section_name("addresses"), do: gettext("Addresses")
  def section_name("custom_sections"), do: gettext("Custom sections")
  def section_name(_other), do: ""
end
