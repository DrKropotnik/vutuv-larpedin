defmodule VutuvWeb.VCardController do
  @moduledoc """
  The session-aware vCard download (`/:slug/vcard`). The profile's
  canonical, cache-safe vCard lives at `/:slug.vcf` (see
  `VutuvWeb.AgentDocs`); this route keeps the one historical extra the
  profile's download link relies on: the member themselves gets **all** their
  email addresses and phone numbers (private ones included), not just the
  public ones. A private address or number is owner-only, so any other viewer
  gets none here (the public ones are on `/:slug.vcf`). Ported from the deleted
  `/api/1.0` namespace.
  """

  use VutuvWeb, :controller

  alias VutuvWeb.AgentDocs.ProfileDoc
  alias VutuvWeb.AgentDocs.VCard

  def get(conn, _params) do
    user = conn.assigns[:user]

    doc =
      ProfileDoc.build(user,
        # The session route is viewer-scoped: the owner (and any signed-in
        # member, who may see the title per `profile_title_visible?/2`) gets
        # the same name the profile shows them. Only the canonical, cache-safe
        # `/:slug.vcf` stays the anonymous view.
        viewer: conn.assigns[:current_user],
        include_photo: true,
        emails: visible_emails(user, conn.assigns[:current_user]),
        phones: visible_phones(user, conn.assigns[:current_user])
      )

    # Plain text/vcard, sent directly: Phoenix format/view resolution only
    # knows :html and :json and cannot resolve a "vcf" view.
    conn
    |> put_resp_content_type("text/vcard")
    |> put_resp_header(
      "content-disposition",
      "attachment; filename=\"#{VCard.filename(doc)}\""
    )
    |> send_resp(200, VCard.render(doc))
  end

  # The permission rule of this route: all addresses for the owner, none for
  # anyone else (a private address is owner-only; public ones are on /:slug.vcf).
  defp visible_emails(user, requester) do
    if VutuvWeb.UserHelpers.user_has_permissions?(user, requester) do
      user |> Ecto.assoc(:emails) |> Repo.all()
    else
      []
    end
  end

  # Same owner-only rule for phone numbers: all for the owner, none for anyone
  # else (public ones are on /:slug.vcf).
  defp visible_phones(user, requester) do
    if VutuvWeb.UserHelpers.user_has_permissions?(user, requester) do
      user |> Ecto.assoc(:phone_numbers) |> Repo.all()
    else
      []
    end
  end
end
