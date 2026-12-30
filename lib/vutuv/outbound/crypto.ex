defmodule Vutuv.Outbound.Crypto do
  @moduledoc """
  RFC 4880 public-key encryption for outbound mail — the encrypting side of
  `Vutuv.Outbound.Wkd`'s key lookup, used by `Vutuv.Outbound.Encrypt` behind
  the `wkd_email_encryption` installation flag.

  What comes out is a classic OpenPGP encrypted message, ASCII-armored:

    * one PKESK v3 packet per recipient key — RSA (algo 1): the RFC 4880
      §5.1 "m" — the AES-256 session key prefixed with its algorithm octet
      and suffixed with the two-octet sum-checksum — EME-PKCS1-v1_5 encoded
      and raised to e mod n; ECDH/Curve25519Legacy (algo 18): an ephemeral
      X25519 point, a Concatenation-KDF-derived AES-KW key wrapping the
      padded session key (RFC 9580 §5.1.5/§11.5);
    * one SEIPD v1 packet (§5.13): the MIME body as a literal data packet,
      an MDC packet appended (§5.14), behind the §5.13 random prefix (16
      random octets plus two copies of the 15th and 16th), all of it
      AES-256-CFB with the all-zero IV;
    * radix-64 armor (§6) carrying the §6.1 CRC-24.

  Why hand-rolled: `open_pgp` parses the keys and decodes armor, but its
  encryption covers ElGamal (algo 16) only, while the keys real mail
  addresses carry are RSA and ECDH. So both paths are built here on `:crypto`, with
  open_pgp's (RFC-correct) packet encoders for the literal-data framing and
  the packet headers, and every layer is verified against GnuPG — locally
  and on CI, which ships gnupg — plus an open_pgp decryption round-trip in
  the tests.

  Scope: RSA (algo 1/2/3) and ECDH over Curve25519Legacy (algo 18, the
  OpenPGP.js / ProtonMail default). ElGamal (16), ECDSA (19) and OpenPGP v6
  / post-quantum keys (RFC 9580/9980 — see the plan's watch items) are not
  supported: `key_material/1` reports `:unsupported_key`, and the caller
  sends plaintext (fail-open).
  """

  import Bitwise

  alias OpenPGP.IntegrityProtectedDataPacket, as: SEIPD
  alias OpenPGP.LiteralDataPacket
  alias OpenPGP.ModificationDetectionCodePacket, as: MDC
  alias OpenPGP.PublicKeyEncryptedSessionKeyPacket, as: PKESK

  alias OpenPGP.Util

  # AES-256 (RFC 4880 §9.2, algo 9) — the SEIPD's cipher here, named in the
  # PKESK's session-key packet. AES-256 wants a 32-octet session key.
  @sym_algo 9
  @session_key_bytes 32

  @doc """
  Parses binary WKD key(s) — the concatenated public-key packets a Web Key
  Directory answers with — into the key material the encryptor needs.

  Returns `{:ok, [%{type: :rsa, key_id, modulus, exponent}]}` for RSA keys
  or `{:ok, [%{type: :ecdh, key_id, native_pub, oid, oid_len, kdf_hash,
  kek_alg, fingerprint}]}` for ECDH/Curve25519Legacy keys.

  `{:error, :unsupported_key}` when nothing supported could be parsed:
  ElGamal (16), ECDSA (19) and OpenPGP v6 packets are outside the current
  scope, and the caller fail-opens to plaintext on it.
  """
  @spec key_material(binary()) :: {:ok, [map()]} | {:error, :unsupported_key}
  def key_material(keys_binary) when is_binary(keys_binary) do
    packets = OpenPGP.list_packets(keys_binary)

    keys =
      Enum.flat_map(packets, fn pkt ->
        {tag_num, _} = pkt.tag.tag

        if tag_num in [6, 14] do
          body = Enum.map_join(pkt.body, "", fn c -> c.data end)
          parse_key_packet(body)
        else
          []
        end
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
  Legacy alias for `key_material/1` — RSA-only callers.
  """
  @spec rsa_material(binary()) :: {:ok, [map()]} | {:error, :unsupported_key}
  def rsa_material(keys_binary) when is_binary(keys_binary) do
    case key_material(keys_binary) do
      {:ok, keys} ->
        rsa = Enum.filter(keys, &(&1.type == :rsa))
        if rsa == [], do: {:error, :unsupported_key}, else: {:ok, rsa}

      other ->
        other
    end
  end

  # ── key packet parsing ──

  # v4 key fingerprint = SHA-1(0x99 || body_len::16 || body); key_id = last 8 octets.
  defp fingerprint(body) do
    :crypto.hash(:sha, <<0x99::8, byte_size(body)::16, body::binary>>)
  end

  defp parse_key_packet(body) do
    <<_version::8, _created::32, algo::8, mat::binary>> = body
    fp = fingerprint(body)
    key_id = binary_part(fp, 12, 8)

    cond do
      algo in [1, 2, 3] -> parse_rsa(key_id, mat)
      algo == 18 -> parse_ecdh(key_id, fp, mat)
      true -> []
    end
  rescue
    _ -> []
  end

  defp parse_rsa(key_id, mat) do
    {mod_n, rest} = OpenPGP.Util.decode_mpi(mat)
    {exp_e, _rest} = OpenPGP.Util.decode_mpi(rest)

    [
      %{
        type: :rsa,
        key_id: key_id,
        modulus: :binary.decode_unsigned(mod_n),
        exponent: :binary.decode_unsigned(exp_e)
      }
    ]
  end

  defp parse_ecdh(key_id, fp, mat) do
    <<oid_len::8, oid::binary-size(oid_len), rest::binary>> = mat
    {point_data, after_point} = OpenPGP.Util.decode_mpi(rest)
    <<kdf_size::8, kdf_params::binary-size(kdf_size)>> = after_point
    <<_reserved::8, kdf_hash::8, kek_alg::8>> = kdf_params

    # Curve25519Legacy "prefixed native": 0x40 prefix + 32 bytes native X25519 pub
    <<0x40::8, native_pub::binary-32>> = point_data

    [
      %{
        type: :ecdh,
        key_id: key_id,
        native_pub: native_pub,
        oid: oid,
        oid_len: oid_len,
        kdf_hash: kdf_hash,
        kek_alg: kek_alg,
        kdf_params: kdf_params,
        fingerprint: fp
      }
    ]
  end

  @doc """
  Encrypts `body` (the MIME content the message carries) to every recipient
  key, returning the ASCII-armored OpenPGP message.

  One session key (AES-256) encrypts the body once; every key gets its own
  PKESK wrapping it, so a message to several recipients decrypts with any
  one of their keys. Supports both RSA (algo 1) and ECDH/Curve25519Legacy
  (algo 18) keys.
  """
  @spec encrypt_body(binary(), [map()]) :: {:ok, binary()} | {:error, term()}
  def encrypt_body(body, keys)
      when is_binary(body) and is_list(keys) and keys != [] do
    session_key = :crypto.strong_rand_bytes(@session_key_bytes)

    message =
      keys
      |> Enum.map_join(fn key -> key |> pkesk_for(session_key) |> OpenPGP.encode_packet() end)
      |> Kernel.<>(seipd(body, session_key) |> OpenPGP.encode_packet())

    {:ok, armor(message)}
  rescue
    error -> {:error, error}
  end

  defp pkesk_for(%{type: :rsa} = key, session_key), do: pkesk_rsa(key, session_key)
  defp pkesk_for(%{type: :ecdh} = key, session_key), do: pkesk_ecdh(key, session_key)

  # ── PKESK v3 RSA (RFC 4880 §5.1) ──

  # The RSA "m": the symmetric algorithm octet, the session key, then the
  # two-octet checksum (the sum of the key octets mod 65536). EME-PKCS1-v1_5
  # pads it to the modulus size; the RSA public operation is a square-and-
  # multiply modular exponentiation — OTP exposes no raw RSAES, and the
  # padding math is the whole protocol here.
  defp pkesk_rsa(%{key_id: key_id, modulus: modulus, exponent: exponent}, session_key) do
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

  # ── PKESK v3 ECDH (RFC 9580 §5.1.5 + §11.5) ──

  # ECDH over Curve25519Legacy: generate an ephemeral X25519 keypair, compute
  # the shared secret, derive the KEK via the Concatenation KDF (§11.4), then
  # AES-KW (RFC 3394) wrap the session key. The PKESK carries the ephemeral
  # public point (MPI, "prefixed native" format: 0x40 || 32 bytes) and the
  # wrapped key.
  defp pkesk_ecdh(
         %{
           key_id: key_id,
           native_pub: native_pub,
           oid: oid,
           oid_len: oid_len,
           kdf_hash: kdf_hash,
           kek_alg: kek_alg,
           fingerprint: fp
         },
         session_key
       ) do
    # 1. Ephemeral X25519 keypair + shared secret
    {eph_pub, eph_priv} = :crypto.generate_key(:ecdh, :x25519)
    shared = :crypto.compute_key(:ecdh, native_pub, eph_priv, :x25519)

    # 2. Concatenation KDF (RFC 9580 §11.4):
    #    Param = curveOID_len || curveOID || pub_key_alg(18) || kdf_params_field || "Anonymous Sender  " || fingerprint
    #    MB = Hash(00 00 00 01 || ZB || Param); KEK = leftmost kek_bytes of MB
    anon_sender = "Anonymous Sender    "

    param =
      <<oid_len::8, oid::binary, 18::8, 3::8, 1::8, kdf_hash::8, kek_alg::8, anon_sender::binary,
        fp::binary>>

    kek_bytes = kek_size(kek_alg)
    hash_algo = kdf_hash_algo(kdf_hash)
    mb = :crypto.hash(hash_algo, <<1::32, shared::binary, param::binary>>)
    kek = binary_part(mb, 0, kek_bytes)

    # 3. Build m = sym_alg || session_key || checksum, PKCS7-pad to 8-octet boundary
    m_raw = <<@sym_algo::8, session_key::binary, Util.checksum(session_key)::binary>>
    pad_len = 8 - rem(byte_size(m_raw), 8)
    m = m_raw <> :binary.copy(<<pad_len>>, pad_len)

    # 4. AES-KW (RFC 3394)
    kw_output = aes_kw(kek, m)

    # 5. Ephemeral point MPI: "prefixed native" = 0x40 || 32-byte X25519 pub
    eph_point = <<0x40, eph_pub::binary-32>>
    eph_mpi = Util.encode_mpi(eph_point)

    # PKESK ciphertext = MPI(point) || size(1 octet) || kw_output
    ciphertext = <<eph_mpi::binary, byte_size(kw_output)::8, kw_output::binary>>

    %PKESK{
      ciphertext: ciphertext,
      public_key_id: key_id,
      public_key_algo: {18, "ECDH"}
    }
  end

  # ── AES Key Wrap (RFC 3394) ──

  # IV = A6A6A6A6A6A6A6A6; for s = 0..6n-1: i = s mod n,
  # enc = AES-ECB(kek, [A || R[i]]), A = MSB(enc) ^ (s+1), R[i] = LSB(enc).
  # Output: A || R[0] || ... || R[n-1].
  defp aes_kw(kek, plaintext) do
    n = div(byte_size(plaintext), 8)
    r = for <<b::binary-8 <- plaintext>>, do: b
    a0 = <<0xA6, 0xA6, 0xA6, 0xA6, 0xA6, 0xA6, 0xA6, 0xA6>>
    {a_final, r_final} = aes_kw_loop(kek, a0, r, 0, 6 * n, n)
    a_final <> Enum.join(r_final)
  end

  defp aes_kw_loop(_kek, a, r, s, total, _n) when s >= total, do: {a, r}

  defp aes_kw_loop(kek, a, r, s, total, n) do
    i = rem(s, n)
    rv = Enum.at(r, i)
    block = <<a::binary-8, rv::binary-8>>
    enc = :crypto.crypto_one_time(aes_kw_cipher(kek), kek, block, true)
    msb = binary_part(enc, 0, 8)
    lsb = binary_part(enc, 8, 8)
    t = s + 1
    a_new = :crypto.exor(msb, <<t::64>>)
    aes_kw_loop(kek, a_new, List.replace_at(r, i, lsb), s + 1, total, n)
  end

  defp aes_kw_cipher(kek) when byte_size(kek) == 16, do: :aes_128_ecb
  defp aes_kw_cipher(kek) when byte_size(kek) == 24, do: :aes_192_ecb
  defp aes_kw_cipher(kek) when byte_size(kek) == 32, do: :aes_256_ecb

  # ── ECDH parameter helpers ──

  defp kek_size(7), do: 16
  defp kek_size(8), do: 24
  defp kek_size(9), do: 32

  defp kdf_hash_algo(8), do: :sha256
  defp kdf_hash_algo(9), do: :sha384
  defp kdf_hash_algo(10), do: :sha512
  defp kdf_hash_algo(11), do: :sha224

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
      Enum.reduce(1..8, crc, &crc_step/2)
    end)
    |> band(0xFFFFFF)
  end

  defp crc_step(_, c) do
    c = bsl(c, 1)
    if (c &&& 0x1000000) != 0, do: bxor(c, 0x1864CFB), else: c
  end
end
