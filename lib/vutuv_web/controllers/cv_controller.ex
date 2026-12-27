defmodule VutuvWeb.CVController do
  @moduledoc """
  The formatted CV (Lebenslauf) at `/:slug/cv`, issue #841. `show` embeds the
  interactive builder `VutuvWeb.CVLive` (via `live_render/3`, the profile's
  pattern); `download` sends one of the file formats as an attachment — except
  HTML, which opens in the browser (inline disposition) so the CV reads as a
  page, not a file.

  Public like the profile: every viewer gets the CV built from the data they
  may already see (`VutuvWeb.CV` resolves contacts through the member's
  per-audience CV visibility settings). The builder and download actions honor
  the builder's `?hide=<keys>` selection — a comma-separated set of identity
  fields, section keys and entry ids to leave out — so a shared/anonymized
  link carries its trimming. The HTML download also accepts
  `?ignore_auto_hide=1`, which ignores persisted per-item `auto_hide?` flags
  while still applying contact obfuscation/hidden modes. Every download format,
  JSON Resume included, is offered to every viewer: they all render the same
  public CV a member chose to export, so none is gated (the profile's
  agent-doc opt-out governs crawler access to the profile, not a
  member-initiated CV download).

  The owner-only GDPR data dump keeps its own home at `/:slug/export`
  (`ExportController`).
  """

  use VutuvWeb, :controller

  alias VutuvWeb.ContentPolicy
  alias VutuvWeb.ControllerHelpers
  alias VutuvWeb.CV

  plug(:noindex)

  @content_types %{
    "html" => "text/html",
    "tex" => "application/x-tex",
    "typst" => "application/x-typst",
    "docx" => "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
    "odt" => "application/vnd.oasis.opendocument.text",
    "json" => "application/json",
    "jsonresume" => "text/html",
    "pdf" => "application/pdf"
  }

  def show(conn, params) do
    user = conn.assigns[:user]
    session = show_session(params, user)

    conn
    |> ControllerHelpers.render_live(VutuvWeb.CVLive, session)
  end

  # The builder reads its staged choices from the LiveView session; every
  # query parameter that changes a download choice is carried into it here.
  defp show_session(params, user) do
    %{"profile_user_id" => user.id}
    |> put_style_session(params)
    |> put_period_session(params)
    |> put_workplace_session(params)
    |> put_ignore_auto_hide_session(params)
    |> put_sign_session(params)
    |> put_engine_session(params)
  end

  defp put_style_session(session, params) do
    if params["style"] == "wikipedia", do: Map.put(session, "style", "wikipedia"), else: session
  end

  defp put_period_session(session, params) do
    if params["period"] == "seasons", do: Map.put(session, "period", "seasons"), else: session
  end

  defp put_workplace_session(session, params) do
    case parse_workplace_below_title(params) do
      nil -> session
      value -> Map.put(session, "workplace_below_title", if(value, do: "1", else: "0"))
    end
  end

  defp put_ignore_auto_hide_session(session, params) do
    if ignore_auto_hide?(params), do: Map.put(session, "ignore_auto_hide", "1"), else: session
  end

  defp put_sign_session(session, params) do
    case parse_sign_param(params) do
      nil -> session
      value -> Map.put(session, "sign", value)
    end
  end

  defp put_engine_session(session, params) do
    case parse_engine(params) do
      nil -> session
      engine -> Map.put(session, "engine", Atom.to_string(engine))
    end
  end

  def download(conn, %{"format" => format} = params) when is_map_key(@content_types, format) do
    user = conn.assigns[:user]
    viewer = conn.assigns[:current_user]

    cv =
      CV.build(user,
        viewer: viewer,
        photo: format == "html",
        period: parse_period(params),
        workplace_below_title: parse_workplace_below_title(params),
        locale: conn.assigns[:locale]
      )

    # The ignore-auto-hide toggle belongs to the HTML view only: the file
    # formats keep honoring every item's persisted `auto_hide?` flag.
    hide = effective_hide(cv, user, params, format == "html" and ignore_auto_hide?(params))
    style = parse_style(params)
    cv = CV.apply_hide(cv, hide)

    cond do
      format in ["html", "jsonresume"] ->
        # HTML (classic, Wikipedia, or a member template) and the themed JSON
        # Resume both open in the browser rather than downloading: the same
        # document as an attachment download, with an inline disposition so a
        # click displays it (the browser's own save still works). The file
        # formats keep their attachment.
        conn
        |> put_resp_content_type("text/html")
        |> put_resp_header(
          "content-disposition",
          ~s|inline; filename="#{filename(user, hide, format)}"|
        )
        |> send_resp(200, render_format(format, cv, style, params, user))

      format == "pdf" ->
        # Phase 5b: server-side PDF through the requested engine (`?engine=`),
        # else the member's persisted default (Vutuv.Prefs). Typst and LaTeX
        # (Tectonic) are peers; installs without the chosen binary answer 404,
        # exactly like the PDF-document fallback — the option is hidden in the
        # builder, but a direct request must not 500.
        engine = parse_engine(params) || persisted_engine(user)
        source = pdf_source(engine, cv, style, params, user)

        case Vutuv.CvPdf.render(source, engine) do
          {:ok, pdf} ->
            pdf = Vutuv.PdfSign.maybe_sign(pdf, sign: parse_sign(params))

            send_download(conn, {:binary, pdf},
              filename: filename(user, hide, "pdf"),
              content_type: "application/pdf"
            )

          {:error, :unsupported} ->
            ControllerHelpers.render_error(conn, 404)

          # The binary is there but the compile failed (bad template, Tectonic
          # error, timeout): a 422, not the 403/404-only `render_error/2`.
          {:error, _reason} ->
            conn |> send_resp(422, "The CV could not be compiled to PDF.")
        end

      true ->
        send_download(conn, {:binary, render_format(format, cv, style, params, user)},
          filename: filename(user, hide, format),
          content_type: Map.fetch!(@content_types, format)
        )
    end
  end

  def download(conn, _params), do: ControllerHelpers.render_error(conn, 404)

  # A comma-separated list of hide-keys (identity fields / section keys /
  # entry ids); only ever removes data, so no validation beyond splitting.
  # The profile is the page a name search should find. Every CV surface —
  # builder and downloads — shows the same data as a tool, so all actions
  # are served `X-Robots-Tag: noindex` (forced; the member's own AI axis
  # rides along) and stay crawlable precisely so the header is
  # seen — the same noindex-not-Disallow doctrine as the profile detail
  # sub-pages and the RSS feeds (see VutuvWeb.RobotsTxt).
  defp noindex(conn, _opts) do
    ContentPolicy.put_robots_header(conn, true, conn.assigns[:user].noai?)
  end

  defp parse_hide(params) do
    (params["hide"] || "")
    |> String.split(",", trim: true)
    |> MapSet.new()
  end

  # The hide selection for a render: the builder's `?hide=` when it carries
  # one, else the member's persisted per-item state — every `auto_hide?` flag
  # (`Vutuv.CvSelection.hide_keys/2`), so a direct print/download agrees with
  # what the builder would have pre-ticked. An explicit `?hide=` is the
  # member's own per-export choice and wins outright.
  #
  # `ignore_auto_hide?` is the HTML view's explicit opt-out: it skips the
  # persisted `auto_hide?` fallback (so only an explicit `?hide=` trims the
  # document), while contacts still obey their `cv_*_display` obfuscation and
  # hidden modes from `CV.build` — only the inclusion flag is ignored.
  defp effective_hide(cv, user, params, ignore_auto_hide?) do
    hide = parse_hide(params)

    cond do
      ignore_auto_hide? -> hide
      MapSet.size(hide) == 0 -> Vutuv.CvSelection.hide_keys(cv, user)
      true -> hide
    end
  end

  defp ignore_auto_hide?(%{"ignore_auto_hide" => value}) when value in ["1", "true", true],
    do: true

  defp ignore_auto_hide?(_params), do: false

  defp parse_style(%{"style" => "wikipedia"}), do: :wikipedia
  defp parse_style(_params), do: :classic

  # The PDF engine request (`?engine=latex|typst`). Unknown values are ignored
  # so the persisted default applies.
  defp parse_engine(%{"engine" => "latex"}), do: :latex
  defp parse_engine(%{"engine" => "typst"}), do: :typst
  defp parse_engine(_params), do: nil

  defp persisted_engine(user) do
    case Vutuv.Prefs.get(user, :cv_pdf_engine) do
      "typst" -> :typst
      _ -> :latex
    end
  end

  # Typst renders the built-in layout only (the member-template seam is the
  # LaTeX format); LaTeX keeps honoring `?template=` for `.tex` and PDF.
  defp pdf_source(:typst, cv, _style, _params, _user), do: CV.Typst.render(cv)

  defp pdf_source(:latex, cv, style, params, user),
    do: render_format("tex", cv, style, params, user)

  # The CV's date-display choice (todo #14): `?period=seasons` writes seasons
  # instead of month ranges. nil inherits the member's persisted default (and
  # ultimately months); the machine formats' ISO dates are unaffected either way.
  defp parse_period(%{"period" => "seasons"}), do: :seasons
  defp parse_period(_params), do: nil

  # The optional `?workplace_below_title=1|0` layout override from the builder;
  # nil keeps the member's persisted setting.
  defp parse_workplace_below_title(%{"workplace_below_title" => value})
       when value in ["1", "true", true],
       do: true

  defp parse_workplace_below_title(%{"workplace_below_title" => value})
       when value in ["0", "false", false],
       do: false

  defp parse_workplace_below_title(_params), do: nil

  # Export-time signing opt-out (`?sign=0`) for a single CV PDF download.
  defp parse_sign(%{"sign" => value}) when value in ["0", "false", false], do: false
  defp parse_sign(_params), do: true

  defp parse_sign_param(%{"sign" => value}) when value in ["0", "false", false], do: "0"
  defp parse_sign_param(%{"sign" => value}) when value in ["1", "true", true], do: "1"
  defp parse_sign_param(_params), do: nil

  # A member template selected for the export (`?template=<id>`), resolved to
  # the body of the matching format among the member's own or an
  # installation-wide template. No selection (or a foreign/unknown id) falls
  # back to the built-in renderer.
  defp template_body(user, params, format) do
    with id when is_binary(id) <- params["template"],
         %Vutuv.CvTemplate{format: ^format, body: body} <-
           Vutuv.CvTemplates.get_usable(user.id, id) do
      body
    else
      _ -> nil
    end
  end

  # An anonymized CV (name hidden) drops the username from the filename too.
  defp filename(user, hide, format) do
    if MapSet.member?(hide, "name"),
      do: "cv-#{Date.utc_today()}.#{format}",
      else: "cv-#{user.username}-#{Date.utc_today()}.#{format}"
  end

  defp render_format("html", cv, style, params, user) do
    case template_body(user, params, "html") do
      nil -> CV.Html.render(cv, style: style)
      body -> CV.Template.render(cv, body, :html)
    end
  end

  defp render_format("tex", cv, _style, params, user) do
    case template_body(user, params, "latex") do
      nil -> CV.Latex.render(cv)
      body -> CV.Template.render(cv, body, :latex)
    end
  end

  defp render_format("typst", cv, _style, _params, _user), do: CV.Typst.render(cv)
  defp render_format("docx", cv, _style, _params, _user), do: CV.Docx.render(cv)
  defp render_format("odt", cv, _style, _params, _user), do: CV.Odt.render(cv)
  defp render_format("json", cv, _style, _params, _user), do: CV.JsonResume.render(cv)

  # The themed JSON Resume HTML (phase 5c): `?theme=<id>` picks a bundled
  # theme or one of the member's own `jsonresume_theme` templates; the
  # member-requested "professional" is the default.
  defp render_format("jsonresume", cv, _style, params, user) do
    case params["theme"] do
      nil ->
        CV.JsonResumeTheme.render(cv)

      theme_id ->
        case Vutuv.CvTemplates.get_usable(user.id, theme_id) do
          %Vutuv.CvTemplate{format: "jsonresume_theme"} = template ->
            CV.JsonResumeTheme.render(cv, template)

          _ ->
            CV.JsonResumeTheme.render(cv)
        end
    end
  end
end
