defmodule Vutuv.Outbound.Crypto do
  @moduledoc """
  RFC 4880 public-key encryption for outbound mail — the encrypting side of
  `Vutuv.Outbound.Wkd`'s key lookup, used by `Vutuv.Outbound.Encrypt` behind
  the `wkd_email_encryption` installation flag.

  What comes out is a classic OpenPGP encrypted message, ASCII-armored:

    * one PKESK v3 packet per recipient key (algo 1, RSA): the RFC 4880
      §5.1 "m" — the AES-256 session key prefixed with its algorithm octet
      and suffixed with the two-octet sum-checksum — EME-PKCS1-v1_5 encoded
      and raised to e mod n;
    * one SEIPD v1 packet (§5.13): the MIME body as a literal data packet,
      an MDC packet appended (§5.14), behind the §5.13 random prefix (16
      random octets plus two copies of the 15th and 16th), all of it
      AES-256-CFB with the all-zero IV;
    * radix-64 armor (§6) carrying the §6.1 CRC-24.

  Why hand-rolled: `open_pgp` parses the keys and decodes armor, but its
  encryption covers ElGamal (algo 16) only, while the keys real mail
  addresses carry are RSA. So the RSA path is built here on `:crypto`, with
  open_pgp's (RFC-correct) packet encoders for the literal-data framing and
  the packet headers, and every layer is verified against GnuPG — locally
  and on CI, which ships gnupg — plus an open_pgp decryption round-trip in
  the tests.

  Scope (v1): RSA keys only. ECDH (algo 18/19), ElGamal (16) and OpenPGP v6
  / post-quantum keys (RFC 9580/9980 — see the plan's watch items) are not
  supported: `rsa_material/1` reports `:unsupported_key`, and the caller
  sends plaintext (fail-open).
  """

  import Bitwise

  alias OpenPGP.IntegrityProtectedDataPacket, as: SEIPD
  alias OpenPGP.LiteralDataPacket
  alias OpenPGP.ModificationDetectionCodePacket, as: MDC
  alias OpenPGP.PublicKeyEncryptedSessionKeyPacket, as: PKESK
  alias OpenPGP.PublicKeyPacket
  alias OpenPGP.Util

  # AES-256 (RFC 4880 §9.2, algo 9) — the SEIPD's cipher here, named in the
  # PKESK's session-key packet. AES-256 wants a 32-octet session key.
  @sym_algo 9
  @session_key_bytes 32

  @doc """
  Parses binary WKD key(s) — the concatenated public-key packets a Web Key
  Directory answers with — into the RSA material the encryptor needs: one
  `%{key_id, modulus, exponent}` per RSA public (or subkey) packet.

  `{:error, :unsupported_key}` when nothing RSA-shaped could be parsed:
  ECDH keys (algo 18/19), ElGamal (16) and OpenPGP v6 packets are outside
  the v1 scope, and the caller fail-opens to plaintext on it.
  """
  @spec rsa_material(binary()) :: {:ok, [map()]} | {:error, :unsupported_key}
  def rsa_material(keys_binary) when is_binary(keys_binary) do
    keys =
      keys_binary
      |> OpenPGP.list_packets()
      |> OpenPGP.cast_packets()
      |> Enum.filter(&match?(%PublicKeyPacket{algo: {algo, _}} when algo in [1, 2, 3], &1))
      |> Enum.map(fn %PublicKeyPacket{id: key_id, material: {modulus, exponent}} ->
        # open_pgp hands the MPI payloads over as their big-endian octets;
        # the exponentiation below works on integers.
        %{
          key_id: key_id,
          modulus: :binary.decode_unsigned(modulus),
          exponent: :binary.decode_unsigned(exponent)
        }
      end)

    if keys == [] do
      {:error, :unsupported_key}
    else
      {:ok, keys}
    end
  rescue
    _ -> {:error, :unsupported_key}
  end

  @doc """
  Encrypts `body` (the MIME content the message carries) to the RSA material
  of every recipient key, returning the ASCII-armored OpenPGP message.

  One session key (AES-256) encrypts the body once; every key gets its own
  PKESK wrapping it, so a message to several recipients decrypts with any
  one of their keys.
  """
  @spec encrypt_body(binary(), [map()]) :: {:ok, binary()} | {:error, term()}
  def encrypt_body(body, rsa_keys)
      when is_binary(body) and is_list(rsa_keys) and rsa_keys != [] do
    session_key = :crypto.strong_rand_bytes(@session_key_bytes)

    message =
      rsa_keys
      |> Enum.map_join(fn key -> key |> pkesk(session_key) |> OpenPGP.encode_packet() end)
      |> Kernel.<>(seipd(body, session_key) |> OpenPGP.encode_packet())

    {:ok, armor(message)}
  rescue
    error -> {:error, error}
  end

  # ── PKESK v3 (RFC 4880 §5.1) ──

  # The RSA "m": the symmetric algorithm octet, the session key, then the
  # two-octet checksum (the sum of the key octets mod 65536). EME-PKCS1-v1_5
  # pads it to the modulus size; the RSA public operation is a square-and-
  # multiply modular exponentiation — OTP exposes no raw RSAES, and the
  # padding math is the whole protocol here.
  defp pkesk(%{key_id: key_id, modulus: modulus, exponent: exponent}, session_key) do
    m = <<@sym_algo::8, session_key::binary, Util.checksum(session_key)::binary>>
    encoded = Util.PKCS1.encode(:eme_pkcs1_v1_5, m, modulus_bytes(modulus))
    encrypted = modexp(:binary.decode_unsigned(encoded), exponent, modulus)

    %PKESK{
      # encode_mpi takes the big-endian octets and trims the leading zero
      # bits itself (§3.2: the MPI length counts from the most significant
      # non-zero bit).
      ciphertext: Util.encode_mpi(big_endian_bytes(encrypted)),
      public_key_id: key_id,
      public_key_algo: {1, "RSA (Encrypt or Sign) [RSA] [HAC]"}
    }
  end

  defp modexp(_base, 0, _modulus), do: 1

  defp modexp(base, exponent, modulus) do
    squared = rem(base * base, modulus)
    half = modexp(squared, exponent >>> 1, modulus)

    if (exponent &&& 1) == 1 do
      rem(base * half, modulus)
    else
      half
    end
  end

  # The modulus as its PKCS#1 octet length — the minimal big-endian
  # representation, which for a real RSA modulus is exactly that length.
  defp modulus_bytes(modulus), do: big_endian_bytes(modulus)

  defp big_endian_bytes(0), do: <<>>
  defp big_endian_bytes(n) when n < 256, do: <<n>>
  defp big_endian_bytes(n), do: big_endian_bytes(n >>> 8) <> <<n &&& 0xFF>>

  # ── SEIPD v1 (RFC 4880 §5.13) + MDC (§5.14) ──

  defp seipd(body, session_key) do
    literal = literal_data_packet(body) |> OpenPGP.encode_packet()
    plaintext = seipd_prefix() <> literal

    # The MDC packet (tag + length octets 0xD3 0x14 plus the SHA-1 over all
    # preceding plaintext) is appended to the plaintext and encrypted with
    # it, in the same CFB context.
    stream = MDC.append_to(plaintext)

    ciphertext = :crypto.crypto_one_time(:aes_256_cfb128, session_key, <<0::128>>, stream, true)

    %SEIPD{ciphertext: ciphertext}
  end

  # §5.13: sixteen random octets, then two octets copying the 15th and 16th
  # — the repetition lets the receiver spot a wrong session key at once.
  defp seipd_prefix do
    <<random::binary-16>> = :crypto.strong_rand_bytes(16)
    <<_::binary-size(14), a::8, b::8>> = random
    random <> <<a, b>>
  end

  # §5.9 body: the format octet ('b', binary), the ONE-octet filename length
  # (empty name), the four-octet creation date, then the data — open_pgp's
  # encoder writes exactly this (a two-octet length there would shift GnuPG's
  # parse of the date and swallow its last octet into the data).
  defp literal_data_packet(body) do
    %LiteralDataPacket{format: :binary, file_name: nil, created_at: nil, data: body}
  end

  # ── ASCII armor (RFC 4880 §6) ──

  defp armor(binary) do
    checksum = crc24(binary)
    data = wrapped_base64(binary)

    "-----BEGIN PGP MESSAGE-----\r\n\r\n" <>
      data <>
      "\r\n=" <> Base.encode64(<<checksum::24>>) <> "\r\n-----END PGP MESSAGE-----\r\n"
  end

  # Sixty-four characters per line — within the §6.3 maximum of 76, and the
  # shape GnuPG writes.
  defp wrapped_base64(binary) do
    binary
    |> Base.encode64()
    |> chunk_lines()
    |> Enum.join("\r\n")
  end

  defp chunk_lines(<<chunk::binary-size(64), rest::binary>>), do: [chunk | chunk_lines(rest)]
  defp chunk_lines(rest), do: [rest]

  # The §6.1 reference implementation, octet by octet.
  defp crc24(binary) do
    binary
    |> :binary.bin_to_list()
    |> Enum.reduce(0xB704CE, fn byte, crc ->
      crc = bxor(crc, bsl(byte, 16))

      Enum.reduce(1..8, crc, fn _, c ->
        c = bsl(c, 1)
        if (c &&& 0x1000000) != 0, do: bxor(c, 0x1864CFB), else: c
      end)
    end)
    |> band(0xFFFFFF)
  end
end
