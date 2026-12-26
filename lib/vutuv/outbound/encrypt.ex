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

  # Headers that described the inner body; the encrypted wrapper brings its
  # own MIME-Version and Content-Type.
  @dropped_headers ~w(content-type content-transfer-encoding mime-version)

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
         {:ok, armored} <- Crypto.encrypt_body(body_of(rendered_mime), rsa_keys) do
      {:encrypted, wrap_multipart_encrypted(headers_of(rendered_mime), armored)}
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
    addresses = recipient_addresses(email)

    if addresses == [] do
      {:error, :no_recipients}
    else
      results = Enum.map(addresses, fn address -> wkd.(address) end)

      if Enum.all?(results, &match?({:ok, _}, &1)) do
        merge_key_materials(Enum.map(results, fn {:ok, key} -> key end))
      else
        {:error, :no_wkd_key}
      end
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

  defp body_of(rendered), do: rendered |> split_mime() |> elem(1)

  defp headers_of(rendered), do: rendered |> split_mime() |> elem(0)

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

  defp wrap_multipart_encrypted(header_block, armored) do
    boundary = encryption_boundary()

    headers =
      header_block
      |> clean_headers()
      |> Kernel.<>("\r\nMIME-Version: 1.0\r\n" <> content_type(boundary))

    headers <> "\r\n\r\n" <> multipart_body(boundary, armored)
  end

  defp encryption_boundary do
    "--_vutuv-encrypted-#{Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)}"
  end

  defp content_type(boundary) do
    ~s(Content-Type: multipart/encrypted; protocol="application/pgp-encrypted"; boundary="#{boundary}")
  end

  # The RFC 3156 shape: the control part naming the protocol, then the
  # armored message as an octet-stream part.
  defp multipart_body(boundary, armored) do
    [
      boundary,
      "\r\n",
      "Content-Type: application/pgp-encrypted\r\n",
      "\r\n",
      "Version: 1\r\n",
      "\r\n",
      boundary,
      "\r\n",
      "Content-Type: application/octet-stream\r\n",
      "Content-Transfer-Encoding: 7bit\r\n",
      "\r\n",
      armored,
      "\r\n",
      boundary,
      "--\r\n"
    ]
    |> Enum.join()
  end

  # Keeps every header the original carried — From, To, Subject, Date, the
  # message id, the robot headers — and drops only the ones that described
  # the body being encrypted. Folded continuation lines follow their header.
  defp clean_headers(header_block) do
    header_block
    |> String.split(["\r\n", "\n"])
    |> Enum.reduce({[], nil}, fn line, {kept, dropping?} ->
      continuation? = String.starts_with?(line, " ") or String.starts_with?(line, "\t")

      dropping? =
        cond do
          continuation? ->
            dropping?

          true ->
            name = line |> String.split(":", parts: 2) |> List.first() |> String.downcase()
            name in @dropped_headers
        end

      if dropping?, do: {kept, dropping?}, else: {[line | kept], dropping?}
    end)
    |> elem(0)
    |> Enum.reverse()
    |> Enum.join("\r\n")
  end
end
