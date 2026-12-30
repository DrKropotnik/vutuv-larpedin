defmodule VutuvWeb.MirrorHTML do
  @moduledoc false
  use VutuvWeb, :html

  alias Vutuv.Mirror
  alias VutuvWeb.ImportHTML

  embed_templates("../templates/mirror/*")

  @doc "A UTC timestamp for the mirror page, or an empty string."
  def fmt(nil), do: ""
  def fmt(%DateTime{} = at), do: Calendar.strftime(at, "%Y-%m-%d %H:%M")
  def fmt(other), do: to_string(other)

  @doc """
  The identifiable details of one tracked record (section, title, both
  versions' summaries) — delegates to `Vutuv.Mirror.record_details/1` so every
  surface words a record identically.
  """
  def record_details(record), do: Mirror.record_details(record)

  @doc """
  An update candidate's row: the label plus an exclusive radio pair — "apply
  the remote change" (the default) or "keep local / mark diverged". The tick
  itself rides as a hidden `selected[]` input, so one "Apply selected" submit
  carries both the ticks and the radios; `Vutuv.Mirror.Sync.apply/4` lets the
  radio win when the same id arrives in both lists.
  """
  attr(:candidate, :map, required: true)

  def update_candidate_row(assigns) do
    ~H"""
    <li class="py-2" data-mirror-update-row={@candidate.id}>
      <input type="hidden" name="selected[]" value={@candidate.id} />
      <p class="text-sm text-slate-800 dark:text-slate-200">{candidate_label(@candidate)}</p>
      <div class="mt-1 flex flex-col gap-1 text-sm text-slate-600 dark:text-slate-400">
        <label class="flex items-center gap-2">
          <input
            type="radio"
            name={"update_action[#{@candidate.id}]"}
            value="apply"
            checked={true}
            id={"mirror-update-apply-#{@candidate.id}"}
          />
          {gettext("Apply remote change")}
        </label>
        <label class="flex items-center gap-2">
          <input
            type="radio"
            name={"update_action[#{@candidate.id}]"}
            value="diverged"
            id={"mirror-update-diverged-#{@candidate.id}"}
          />
          {gettext("Keep local / mark diverged")}
        </label>
      </div>
    </li>
    """
  end

  @doc """
  The details block of one tracked record: section + entry title, then a
  "your version" and a "remote version" line. A deleted local row reads
  "deleted locally"; remote data without title fields reads "unknown".
  """
  attr(:record, :map, required: true)

  def record_summary(assigns) do
    assigns = assign(assigns, :details, record_details(assigns.record))

    ~H"""
    <div class="min-w-0">
      <p class="font-medium text-slate-800 dark:text-slate-200">
        {section_name(@details.section)}
        <span :if={@details.title != ""}>· {@details.title}</span>
      </p>
      <p class="text-xs text-slate-500 dark:text-slate-400">
        {gettext("Your version")}:
        <span :if={@details.local}>{@details.local}</span>
        <span :if={is_nil(@details.local)}>{gettext("deleted locally")}</span>
      </p>
      <p class="text-xs text-slate-500 dark:text-slate-400">
        {gettext("Remote version")}:
        <span :if={@details.remote != ""}>{@details.remote}</span>
        <span :if={@details.remote == ""}>{gettext("unknown")}</span>
      </p>
    </div>
    """
  end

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
