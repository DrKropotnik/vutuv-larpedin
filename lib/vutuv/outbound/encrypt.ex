defmodule Vutuv.Outbound.Encrypt do
  @moduledoc """
  The seam `Vutuv.Mailer.SMTP` calls before a message goes on the wire: turn
  the rendered MIME message into a PGP/MIME encrypted one (RFC 3156) when —
  and only when — that can be done for **every** recipient.

  The decision, in order:

    1. the installation flag (`wkd_email_encryption`) is on;
    2. every recipient (to, cc, bcc) has a key in the Web Key Directory
       (`Vutuv.Outbound.Wkd`) — all-or-nothing, because a message whose body
       is encrypted is unreadable for a recipient without a key, and half-
       encrypting a message helps nobody;
    3. every key parses to supported key material (`Vutuv.Outbound.Crypto`:
       RSA or ECDH/Curve25519Legacy) — ElGamal and OpenPGP v6/PQ keys are
       outside the scope;
    4. the encryption itself succeeds.

  Anything else sends the message as it was rendered — **fail-open**, with a
  log line for the not-normal reasons. The wire-level placement also means
  the admin-only `/sent_emails` dev mailbox keeps seeing the unencrypted
  original: the Emailer captures its copy before delivery.
  """

  require Logger

  alias Vutuv.Outbound.Crypto
  alias Vutuv.Outbound.Wkd
  alias Vutuv.Settings

  # MIME headers describe the encrypted entity itself; they move inside the
  # ciphertext (RFC 3156 §4 encrypts "body and headers") and the wrapper brings
  # its own MIME-Version and multipart/encrypted Content-Type.

  @doc """
  `{:encrypted, mime}` when the flag is on, every recipient has a supported
  WKD key and the encryption succeeded; `:plaintext` otherwise.

  `opts` carries `:wkd` — the lookup function, injectable for tests; it
  defaults to `Vutuv.Outbound.Wkd.key_for/1`.
  """
  @spec maybe_encrypt(Swoosh.Email.t(), binary(), keyword()) ::
          {:encrypted, binary()} | :plaintext
  def maybe_encrypt(%Swoosh.Email{} = email, rendered_mime, opts \\ []) do
    if Settings.wkd_email_encryption?() do
      do_encrypt(email, rendered_mime, opts)
    else
      :plaintext
    end
  end

  defp do_encrypt(email, rendered_mime, opts) do
    wkd = opts[:wkd] || (&Wkd.key_for/1)

    with {:ok, rsa_keys} <- recipient_keys(email, wkd),
         {:ok, armored} <-
           Crypto.encrypt_body(inner_entity(rendered_mime), rsa_keys) do
      {:encrypted, wrap_multipart_encrypted(outer_headers(rendered_mime), armored)}
    else
      {:error, :no_wkd_key} ->
        # The common case — a recipient who simply publishes no key — is not
        # a malfunction, so it stays quiet.
        Logger.debug("WKD mail encryption skipped: a recipient publishes no key")
        :plaintext

      {:error, reason} ->
        Logger.warning("WKD mail encryption fell back to plaintext: #{inspect(reason)}")
        :plaintext
    end
  end

  # ── the recipients' keys ──

  defp recipient_keys(email, wkd) do
    case recipient_addresses(email) do
      [] ->
        {:error, :no_recipients}

      addresses ->
        results = Enum.map(addresses, &wkd.(&1))
        collect_recipient_keys(results)
    end
  end

  defp collect_recipient_keys(results) do
    if Enum.all?(results, &match?({:ok, _}, &1)) do
      merge_key_materials(Enum.map(results, &elem(&1, 1)))
    else
      {:error, :no_wkd_key}
    end
  end

  defp merge_key_materials(key_binaries) do
    results = Enum.map(key_binaries, &Crypto.key_material/1)

    if Enum.all?(results, &match?({:ok, _}, &1)) do
      {:ok, Enum.flat_map(results, fn {:ok, keys} -> keys end)}
    else
      {:error, :unsupported_key}
    end
  end

  defp recipient_addresses(%Swoosh.Email{} = email) do
    [email.to, email.cc, email.bcc]
    |> Enum.concat()
    |> Enum.map(fn {_name, address} -> address end)
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.uniq()
  end

  # ── the MIME surgery ──

  # RFC 3156 §4: before encryption the data is written in MIME canonical
  # format — the MIME entity's own content headers plus its body — while the
  # RFC 5322 addressing headers stay on the multipart/encrypted wrapper.
  defp inner_entity(rendered) do
    {header_block, body} = split_mime(rendered)
    entries = header_entries(header_block)

    content_headers =
      for {name, text} <- entries, content_header?(name), do: text

    content_headers =
      if Enum.any?(entries, fn {name, _} -> name == "content-type" end) do
        content_headers
      else
        [~s(Content-Type: text/plain; charset="utf-8") | content_headers]
      end

    Enum.join(content_headers, "\r\n") <> "\r\n\r\n" <> body
  end

  defp outer_headers(rendered) do
    rendered
    |> split_mime()
    |> elem(0)
    |> header_entries()
    |> Enum.reject(fn {name, _} -> name == "mime-version" or content_header?(name) end)
    |> Enum.map_join("\r\n", &elem(&1, 1))
  end

  defp content_header?(name), do: String.starts_with?(name, "content-")

  # Swoosh renders RFC 5322 with CRLF; a lone LF is accepted for robustness.
  defp split_mime(rendered) do
    case String.split(rendered, "\r\n\r\n", parts: 2) do
      [headers, body] when headers != "" ->
        {headers, body}

      _ ->
        case String.split(rendered, "\n\n", parts: 2) do
          [headers, body] -> {headers, body}
          _ -> {rendered, ""}
        end
    end
  end

  # A folded header stays one logical entry: continuation lines belong to the
  # header above them and travel with it (either into the wrapper or inside
  # the encrypted entity).
  defp header_entries(header_block) do
    header_block
    |> String.split(["\r\n", "\n"])
    |> Enum.reduce([], fn line, acc ->
      if continuation?(line) and acc != [] do
        [last | rest] = acc
        [last <> "\r\n" <> line | rest]
      else
        [line | acc]
      end
    end)
    |> Enum.reverse()
    |> Enum.map(fn entry ->
      name = entry |> String.split(":", parts: 2) |> List.first() |> String.downcase()
      {name, entry}
    end)
  end

  defp continuation?(line) do
    String.starts_with?(line, " ") or String.starts_with?(line, "\t")
  end

  defp wrap_multipart_encrypted(header_block, armored) do
    boundary = encryption_boundary()

    headers =
      header_block
      |> Kernel.<>("\r\nMIME-Version: 1.0\r\n" <> content_type(boundary))

    headers <> "\r\n\r\n" <> multipart_body(boundary, armored)
  end

  # The Content-Type boundary parameter is the bare token; the delimiter lines
  # in the body are that token prefixed with "--" (RFC 2046 §5.1.1).
  defp encryption_boundary do
    "_vutuv-encrypted-#{Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)}"
  end

  defp content_type(boundary) do
    ~s(Content-Type: multipart/encrypted; protocol="application/pgp-encrypted"; boundary="#{boundary}")
  end

  # The RFC 3156 shape: a human-readable preamble, the control part naming the
  # protocol, then the armored message as a named octet-stream part. The
  # preamble and the octet-stream's name/disposition help mail clients
  # recognise the encrypted part instead of reporting "no valid message body".
  defp multipart_body(boundary, armored) do
    delimiter = "--" <> boundary

    [
      "This is an OpenPGP/MIME encrypted message (RFC 2440 and 3156).\r\n",
      delimiter,
      "\r\n",
      "Content-Type: application/pgp-encrypted\r\n",
      "\r\n",
      "Version: 1\r\n",
      "\r\n",
      delimiter,
      "\r\n",
      ~s(Content-Type: application/octet-stream; name="encrypted.asc"\r\n),
      ~s(Content-Disposition: inline; filename="encrypted.asc"\r\n),
      "Content-Transfer-Encoding: 7bit\r\n",
      "\r\n",
      String.trim_trailing(armored, "\r\n"),
      "\r\n",
      delimiter,
      "--\r\n"
    ]
    |> Enum.join()
  end
end
