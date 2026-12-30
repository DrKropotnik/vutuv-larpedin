defmodule Vutuv.Outbound.EncryptTest do
  @moduledoc """
  The encryption seam's decision and its MIME surgery, with the WKD lookup
  injected (`:wkd`) — no network, no application environment. The wire
  placement (what actually goes out through `Vutuv.Mailer.SMTP`) is covered
  by `Vutuv.Outbound.EncryptWireTest`.
  """
  use Vutuv.DataCase, async: true

  alias Vutuv.Outbound.Encrypt
  alias Vutuv.Settings

  @public_armor Path.expand("../../support/fixtures/wkd/recipient-public.asc", __DIR__)
  @secret_armor Path.expand("../../support/fixtures/wkd/recipient-secret.asc", __DIR__)
  @ecdh_public_armor Path.expand("../../support/fixtures/wkd/recipient-ecdh-public.asc", __DIR__)

  @inner_body "the body that must not travel in the clear"

  defp public_key_binary do
    [entry | _] = File.read!(@public_armor) |> OpenPGP.Radix64.decode()
    entry.data
  end

  # A rendered RFC 5322 message the way Swoosh hands it to the adapter.
  defp rendered do
    "From: vutuv <no-reply@vutuv.de>\r\n" <>
      "To: Recipient <wkd-test@example.org>\r\n" <>
      "Subject: A subject\r\n" <>
      "Date: Wed, 25 Dec 2026 12:00:00 +0000\r\n" <>
      "Message-ID: <rendered@example.org>\r\n" <>
      "Content-Type: text/plain; charset=utf-8\r\n" <>
      "Content-Transfer-Encoding: 7bit\r\n" <>
      "\r\n" <>
      @inner_body
  end

  defp email do
    Swoosh.Email.new() |> Swoosh.Email.to({"Recipient", "wkd-test@example.org"})
  end

  defp keyed_wkd do
    fn _address -> {:ok, public_key_binary()} end
  end

  defp ecdh_key_binary do
    [entry | _] = File.read!(@ecdh_public_armor) |> OpenPGP.Radix64.decode()
    entry.data
  end

  # The armored message out of an encrypted MIME, decrypted back to its
  # literal-data payload (the encrypted inner body).
  defp decrypted_inner_body({:encrypted, mime}) do
    [_headers, body] = String.split(mime, "\r\n\r\n", parts: 2)

    # The split consumes the marker: the first piece is everything before it.
    [_before, rest] = String.split(body, "-----BEGIN PGP MESSAGE-----", parts: 2)

    [armored, _tail] = String.split(rest, "-----END PGP MESSAGE-----", parts: 2)

    armored = "-----BEGIN PGP MESSAGE-----" <> armored <> "-----END PGP MESSAGE-----"

    [entry] = OpenPGP.Radix64.decode(armored)
    [pkesk, seipd | _] = entry.data |> OpenPGP.list_packets() |> OpenPGP.cast_packets()

    [secret_entry | _] = File.read!(@secret_armor) |> OpenPGP.Radix64.decode()

    sk =
      secret_entry.data
      |> OpenPGP.list_packets()
      |> OpenPGP.cast_packets()
      |> Enum.find(&match?(%OpenPGP.SecretKeyPacket{}, &1))
      |> OpenPGP.SecretKeyPacket.decrypt("")

    pkesk_decrypted =
      OpenPGP.PublicKeyEncryptedSessionKeyPacket.decrypt(pkesk, sk)

    plaintext =
      OpenPGP.IntegrityProtectedDataPacket.decrypt(seipd, pkesk_decrypted, use_mdc: true)
      |> Map.fetch!(:plaintext)

    # The literal packet: header, format 'b', one-octet (empty) filename
    # length, four-octet date, then the data.
    assert <<0xCB, _len, 0x62, 0::8, _date::32, data::binary>> = plaintext
    data
  end

  describe "the flag" do
    test "off: the message goes as rendered, without any lookup" do
      Settings.put("wkd_email_encryption", false)
      test_pid = self()

      wkd = fn address ->
        send(test_pid, {:wkd, address})
        {:ok, public_key_binary()}
      end

      assert Encrypt.maybe_encrypt(email(), rendered(), wkd: wkd) == :plaintext
      refute_receive {:wkd, _}, 100
    end

    test "on (the shipped default): keyed recipients get ciphertext" do
      # No row in the table — the flag ships on.
      assert Settings.wkd_email_encryption?() == true

      assert {:encrypted, _mime} = Encrypt.maybe_encrypt(email(), rendered(), wkd: keyed_wkd())
    end
  end

  describe "the encrypted shape (RFC 3156)" do
    setup do
      Settings.put("wkd_email_encryption", true)
      :ok
    end

    test "keeps the addressing headers, drops the body-describing ones" do
      assert {:encrypted, mime} = Encrypt.maybe_encrypt(email(), rendered(), wkd: keyed_wkd())

      [headers, body] = String.split(mime, "\r\n\r\n", parts: 2)

      assert headers =~ "From: vutuv <no-reply@vutuv.de>"
      assert headers =~ "To: Recipient <wkd-test@example.org>"
      assert headers =~ "Subject: A subject"
      assert headers =~ "Message-ID: <rendered@example.org>"

      # The original body's MIME headers are gone; the wrapper brings its own
      # MIME-Version and multipart/encrypted Content-Type (asserted below),
      # and the top level carries no Content-Transfer-Encoding.
      refute headers =~ "text/plain"
      refute headers =~ ~r/^Content-Transfer-Encoding:/m
      assert headers =~ "MIME-Version: 1.0"

      assert headers =~
               ~s(Content-Type: multipart/encrypted; protocol="application/pgp-encrypted"; boundary="_vutuv-encrypted-)
    end

    test "the body is the control part plus the armored message" do
      assert {:encrypted, mime} = Encrypt.maybe_encrypt(email(), rendered(), wkd: keyed_wkd())

      [_headers, body] = String.split(mime, "\r\n\r\n", parts: 2)

      assert body =~ "This is an OpenPGP/MIME encrypted message (RFC 2440 and 3156).\r\n"
      assert body =~ "\r\n--_vutuv-encrypted-"
      assert body =~ "--_vutuv-encrypted-"
      assert body =~ "Content-Type: application/pgp-encrypted\r\n\r\nVersion: 1\r\n"

      assert body =~
               ~s(Content-Type: application/octet-stream; name="encrypted.asc"\r\n) <>
                 ~s(Content-Disposition: inline; filename="encrypted.asc"\r\n) <>
                 "Content-Transfer-Encoding: 7bit"

      assert body =~ "-----BEGIN PGP MESSAGE-----"
      assert body =~ "-----END PGP MESSAGE-----"

      # The clear-text body is gone from the message…
      refute body =~ @inner_body
    end

    test "the boundary parameter matches the delimiter lines and parses as two MIME parts" do
      assert {:encrypted, mime} = Encrypt.maybe_encrypt(email(), rendered(), wkd: keyed_wkd())

      assert [
               "Content-Type: multipart/encrypted; protocol=\"application/pgp-encrypted\"; boundary=\"" <>
                 boundary
             ] =
               mime
               |> String.split("\r\n")
               |> Enum.filter(&String.starts_with?(&1, "Content-Type: multipart/"))

      [boundary, _] = String.split(boundary, "\"", parts: 2)
      refute String.starts_with?(boundary, "--")

      # A MIME parser must see the multipart/encrypted container and exactly
      # its two parts: protocol control + application/octet-stream ciphertext.
      assert {"multipart", "encrypted", _headers, _params,
              [
                {"application", "pgp-encrypted", _control_headers, _control_params,
                 "Version: 1\r\n"},
                {"application", "octet-stream", _ciphertext_headers, _ciphertext_params,
                 ciphertext}
              ]} = :mimemail.decode(mime)

      assert ciphertext =~ "-----BEGIN PGP MESSAGE-----"
      assert ciphertext =~ "-----END PGP MESSAGE-----"
    end

    test "the ciphertext decrypts back to the original MIME entity (content headers and body)" do
      encrypted = Encrypt.maybe_encrypt(email(), rendered(), wkd: keyed_wkd())

      assert decrypted_inner_body(encrypted) ==
               "Content-Type: text/plain; charset=utf-8\r\n" <>
                 "Content-Transfer-Encoding: 7bit\r\n\r\n" <> @inner_body
    end

    test "a multipart/alternative entity travels intact inside the ciphertext" do
      alternative =
        "From: vutuv <no-reply@vutuv.de>\r\n" <>
          "To: Recipient <wkd-test@example.org>\r\n" <>
          "Subject: A subject\r\n" <>
          "MIME-Version: 1.0\r\n" <>
          "Content-Type: multipart/alternative;\r\n" <>
          "\tboundary=\"abc\"\r\n" <>
          "\r\n" <>
          "--abc\r\n" <>
          "Content-Type: text/plain; charset=utf-8\r\n" <>
          "\r\n" <>
          "plain text\r\n" <>
          "--abc--\r\n"

      assert {:encrypted, mime} = Encrypt.maybe_encrypt(email(), alternative, wkd: keyed_wkd())

      [headers, _body] = String.split(mime, "\r\n\r\n", parts: 2)
      refute headers =~ "multipart/alternative"
      assert headers =~ ~s(Content-Type: multipart/encrypted;)

      inner = decrypted_inner_body({:encrypted, mime})

      assert inner ==
               "Content-Type: multipart/alternative;\r\n" <>
                 "\tboundary=\"abc\"\r\n" <>
                 "\r\n" <>
                 "--abc\r\n" <>
                 "Content-Type: text/plain; charset=utf-8\r\n" <>
                 "\r\n" <>
                 "plain text\r\n" <>
                 "--abc--\r\n"
    end

    test "ECDH/Curve25519Legacy recipient keys encrypt too" do
      wkd = fn _ -> {:ok, ecdh_key_binary()} end

      assert {:encrypted, mime} = Encrypt.maybe_encrypt(email(), rendered(), wkd: wkd)
      refute mime =~ @inner_body
      assert mime =~ "-----BEGIN PGP MESSAGE-----"
    end

    test "folded header lines survive the wrapper" do
      folded =
        String.replace(rendered(), "Subject: A subject\r\n", "Subject: A folded\r\n  subject\r\n")

      assert {:encrypted, mime} = Encrypt.maybe_encrypt(email(), folded, wkd: keyed_wkd())

      [headers, _body] = String.split(mime, "\r\n\r\n", parts: 2)
      assert headers =~ "Subject: A folded\r\n  subject"
    end
  end

  describe "fail-open" do
    setup do
      Settings.put("wkd_email_encryption", true)
      :ok
    end

    test "a recipient without a key keeps the whole message plaintext" do
      # All-or-nothing: a half-encrypted message helps nobody.
      wkd = fn
        "wkd-test@example.org" -> {:ok, public_key_binary()}
        _ -> :no_key
      end

      email = email() |> Swoosh.Email.cc({"Other", "other@example.org"})

      assert Encrypt.maybe_encrypt(email, rendered(), wkd: wkd) == :plaintext
    end

    test "cc and bcc recipients are looked up too" do
      test_pid = self()

      wkd = fn address ->
        send(test_pid, {:wkd, address})
        {:ok, public_key_binary()}
      end

      email =
        email()
        |> Swoosh.Email.cc({"Other", "other@example.org"})
        |> Swoosh.Email.bcc({"Third", "third@example.org"})

      assert {:encrypted, _mime} = Encrypt.maybe_encrypt(email, rendered(), wkd: wkd)

      assert_receive {:wkd, "wkd-test@example.org"}, 500
      assert_receive {:wkd, "other@example.org"}, 500
      assert_receive {:wkd, "third@example.org"}, 500
    end

    test "a key with no supported material keeps the message plaintext" do
      wkd = fn _ -> {:ok, "not a supported key"} end

      assert Encrypt.maybe_encrypt(email(), rendered(), wkd: wkd) == :plaintext
    end

    test "a message with no recipients stays plaintext" do
      assert Encrypt.maybe_encrypt(Swoosh.Email.new(), rendered(), wkd: keyed_wkd()) ==
               :plaintext
    end
  end
end
