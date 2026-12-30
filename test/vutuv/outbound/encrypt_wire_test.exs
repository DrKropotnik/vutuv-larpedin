defmodule Vutuv.Outbound.EncryptWireTest do
  @moduledoc """
  The seam's place on the wire: deliver through `Vutuv.Mailer.SMTP` to the
  throwaway SMTP sink (`Vutuv.SMTPSink`) and read what actually goes out —
  PGP/MIME ciphertext when every recipient publishes a WKD key, the rendered
  original otherwise. The admin-only `/sent_emails` copy is taken by the
  Emailer before delivery, so it always sees the original; that is the point
  of hooking at the wire level, and these transcripts are the evidence.

  Not async: the directory stub and the resolver stub are application
  environment.
  """
  use Vutuv.DataCase, async: false

  alias Swoosh.Adapters.SMTP.Helpers, as: SMTPHelpers
  alias Vutuv.Mailer.SMTP
  alias Vutuv.Newsletters
  alias Vutuv.Notifications.Emailer
  alias Vutuv.Outbound.Wkd
  alias Vutuv.Settings
  alias Vutuv.SMTPSink

  @inner_body "the body that must not travel in the clear"

  setup do
    prev_resolver = Application.get_env(:vutuv, :ssrf_resolver)
    prev_wkd = Application.get_env(:vutuv, Wkd)

    # The lookup vetting resolves every directory host; pin them to a public
    # address so no test depends on real DNS.
    Application.put_env(:vutuv, :ssrf_resolver, fn _host, _family ->
      {:ok, [{93, 184, 216, 34}]}
    end)

    on_exit(fn ->
      if prev_resolver,
        do: Application.put_env(:vutuv, :ssrf_resolver, prev_resolver),
        else: Application.delete_env(:vutuv, :ssrf_resolver)

      if prev_wkd,
        do: Application.put_env(:vutuv, Wkd, prev_wkd),
        else: Application.delete_env(:vutuv, Wkd)
    end)

    :ok
  end

  defp public_key_binary do
    [entry | _] =
      File.read!(Path.expand("../../support/fixtures/wkd/recipient-public.asc", __DIR__))
      |> OpenPGP.Radix64.decode()

    entry.data
  end

  defp ecdh_public_key_binary do
    [entry | _] =
      File.read!(Path.expand("../../support/fixtures/wkd/recipient-ecdh-public.asc", __DIR__))
      |> OpenPGP.Radix64.decode()

    entry.data
  end

  defp stub_directory(responder) do
    Application.put_env(:vutuv, Wkd,
      public_keyserver: "https://keys.openpgp.org",
      req_options: [plug: responder]
    )
  end

  defp deliver(email) do
    {:ok, _sink, port} = SMTPSink.start_link(self())

    config = [
      relay: "127.0.0.1",
      port: port,
      tls: :never,
      auth: :never,
      no_mx_lookups: true,
      retries: 0
    ]

    assert {:ok, _receipt} = SMTP.deliver(email, config)
    assert_receive {:smtp_session, session}, 5_000

    {session, config, email}
  end

  defp encrypted_email do
    Emailer.base_email()
    |> Swoosh.Email.to({"Recipient", "wkd-test@example.org"})
    |> Swoosh.Email.subject("On the wire, encrypted")
    |> Swoosh.Email.text_body(@inner_body)
  end

  # The armored message out of a rendered message, decrypted back to its
  # literal-data payload.
  defp decrypted_inner_body(wire_body, secret_armor \\ nil) do
    secret_armor =
      secret_armor || Path.expand("../../support/fixtures/wkd/recipient-secret.asc", __DIR__)

    # The split consumes the marker: the first piece is everything before it.
    [_before, rest] = String.split(wire_body, "-----BEGIN PGP MESSAGE-----", parts: 2)

    [armored, _tail] = String.split(rest, "-----END PGP MESSAGE-----", parts: 2)
    armored = "-----BEGIN PGP MESSAGE-----" <> armored <> "-----END PGP MESSAGE-----"

    [entry] = OpenPGP.Radix64.decode(armored)
    [pkesk, seipd | _] = entry.data |> OpenPGP.list_packets() |> OpenPGP.cast_packets()

    [secret_entry | _] =
      File.read!(secret_armor)
      |> OpenPGP.Radix64.decode()

    sk =
      secret_entry.data
      |> OpenPGP.list_packets()
      |> OpenPGP.cast_packets()
      |> Enum.find(&match?(%OpenPGP.SecretKeyPacket{}, &1))
      |> OpenPGP.SecretKeyPacket.decrypt("")

    pkesk_decrypted = OpenPGP.PublicKeyEncryptedSessionKeyPacket.decrypt(pkesk, sk)

    plaintext =
      OpenPGP.IntegrityProtectedDataPacket.decrypt(seipd, pkesk_decrypted, use_mdc: true)
      |> Map.fetch!(:plaintext)

    assert <<0xCB, _len, 0x62, 0::8, _date::32, data::binary>> = plaintext
    data
  end

  # The MIME content headers and body Swoosh rendered for the message — the
  # entity that must travel inside the ciphertext.
  defp rendered_inner_entity(email, config) do
    [headers, body] =
      email |> SMTPHelpers.body(config) |> String.split("\r\n\r\n", parts: 2)

    content_headers =
      headers
      |> String.split("\r\n")
      |> Enum.filter(&(&1 =~ ~r/^content-/i or &1 =~ ~r/^[ \t]/))
      |> Enum.join("\r\n")

    content_headers <> "\r\n\r\n" <> body
  end

  test "the wire carries PGP/MIME ciphertext when every recipient publishes a key" do
    Settings.put("wkd_email_encryption", true)
    stub_directory(fn conn -> Plug.Conn.send_resp(conn, 200, public_key_binary()) end)

    {session, config, email} = deliver(encrypted_email())

    # The envelope is untouched — encryption changes the message, not the
    # SMTP conversation.
    assert session.mail_from == "<bounces@vutuv.de>"
    assert session.rcpt_to == ["<wkd-test@example.org>"]

    # The addressing headers survive the wrapper…
    assert session.body =~ ~r/^From: .*no-reply@vutuv\.de/mi
    assert session.body =~ ~r/^To: .*wkd-test@example\.org/mi
    assert session.body =~ ~r/^Subject: On the wire, encrypted/mi

    # …the message is RFC 3156 multipart/encrypted…
    assert session.body =~
             ~s(Content-Type: multipart/encrypted; protocol="application/pgp-encrypted"; boundary="_vutuv-encrypted-)

    assert session.body =~ "This is an OpenPGP/MIME encrypted message (RFC 2440 and 3156)."
    assert session.body =~ "\r\n--_vutuv-encrypted-"
    assert session.body =~ "Content-Type: application/pgp-encrypted\r\n\r\nVersion: 1\r\n"

    assert session.body =~
             ~s(Content-Type: application/octet-stream; name="encrypted.asc"\r\n) <>
               ~s(Content-Disposition: inline; filename="encrypted.asc"\r\n)

    assert session.body =~ "-----BEGIN PGP MESSAGE-----"

    # …and the clear-text body is gone from the wire.
    refute session.body =~ @inner_body

    # The ciphertext wraps exactly the MIME entity Swoosh rendered — headers
    # and body, as RFC 3156 §4 requires — and is decryptable.
    assert decrypted_inner_body(session.body) == rendered_inner_entity(email, config)
  end

  test "the wire carries the rendered original when a recipient publishes no key" do
    Settings.put("wkd_email_encryption", true)
    stub_directory(fn conn -> Plug.Conn.send_resp(conn, 404, "") end)

    {session, _config, _email} = deliver(encrypted_email())

    refute session.body =~ "multipart/encrypted"
    assert session.body =~ @inner_body
    assert session.body =~ ~r/^Content-Type: text\/plain/mi
  end

  test "the flag off: no lookup at all, the rendered original on the wire" do
    Settings.put("wkd_email_encryption", false)
    test_pid = self()

    Application.put_env(:vutuv, Wkd,
      public_keyserver: nil,
      req_options: [
        plug: fn conn ->
          send(test_pid, :directory_was_called)
          Plug.Conn.send_resp(conn, 404, "")
        end
      ]
    )

    {session, _config, _email} = deliver(encrypted_email())

    assert session.body =~ @inner_body
    refute session.body =~ "multipart/encrypted"
    refute_receive :directory_was_called, 200
  end

  test "a newsletter test send to an ECDH (ProtonMail-shaped) recipient is encrypted on the wire" do
    Settings.put("wkd_email_encryption", true)

    stub_directory(fn conn ->
      Plug.Conn.send_resp(conn, 200, ecdh_public_key_binary())
    end)

    admin = insert(:activated_user, first_name: "Erika", admin?: true)

    {:ok, newsletter} =
      Newsletters.create_newsletter(
        %{"subject" => "Newsletter encryption", "body" => @inner_body},
        admin
      )

    {:ok, _sink, port} = SMTPSink.start_link(self())

    prev_mailer = Application.get_env(:vutuv, Vutuv.Mailer)

    Application.put_env(:vutuv, Vutuv.Mailer,
      adapter: SMTP,
      relay: "127.0.0.1",
      port: port,
      tls: :never,
      auth: :never,
      no_mx_lookups: true,
      retries: 0
    )

    on_exit(fn ->
      if prev_mailer,
        do: Application.put_env(:vutuv, Vutuv.Mailer, prev_mailer),
        else: Application.delete_env(:vutuv, Vutuv.Mailer)
    end)

    assert {:ok, delivery} =
             Newsletters.deliver_test(newsletter, "wkd-ecdh@example.org", admin)

    assert delivery.status == "sent"
    assert_receive {:smtp_session, session}, 5_000

    assert session.rcpt_to == ["<wkd-ecdh@example.org>"]
    assert session.body =~ "multipart/encrypted"
    assert session.body =~ "Content-Type: application/pgp-encrypted"
    assert session.body =~ "-----BEGIN PGP MESSAGE-----"
    refute session.body =~ @inner_body
  end
end
