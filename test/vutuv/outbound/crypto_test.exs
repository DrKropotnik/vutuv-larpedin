defmodule Vutuv.Outbound.CryptoTest do
  @moduledoc """
  The RFC 4880 encryptor, verified two ways: against open_pgp — the library
  the app uses to parse WKD keys — and, the one that matters for mail,
  against GnuPG, the implementation real recipients run. The GnuPG test
  skips where gpg is absent; both CI workflows install it, so it runs there.

  The fixture keypair is synthetic (generated for the suite): RSA-2048,
  empty passphrase, uid "WKD Test Recipient <wkd-test@example.org>".
  """
  use ExUnit.Case, async: true

  alias Vutuv.Outbound.Crypto

  @fixture_dir Path.expand("../../support/fixtures/wkd", __DIR__)
  @public_armor Path.join(@fixture_dir, "recipient-public.asc")
  @secret_armor Path.join(@fixture_dir, "recipient-secret.asc")
  @ecdh_public_armor Path.join(@fixture_dir, "recipient-ecdh-public.asc")
  @ecdh_secret_armor Path.join(@fixture_dir, "recipient-ecdh-secret.asc")

  defp public_key_binary do
    [entry | _] = File.read!(@public_armor) |> OpenPGP.Radix64.decode()
    entry.data
  end

  defp libgcrypt_1120?(gpg) do
    case System.cmd(gpg, ["--version"], stderr_to_stdout: true) do
      {output, 0} -> output =~ ~r/libgcrypt\s+1\.12\.0\b/
      _ -> false
    end
  end

  defp ecdh_public_key_binary do
    [entry | _] = File.read!(@ecdh_public_armor) |> OpenPGP.Radix64.decode()
    entry.data
  end

  defp rsa_keys do
    {:ok, keys} = Crypto.rsa_material(public_key_binary())
    keys
  end

  defp ecdh_keys do
    {:ok, keys} = Crypto.key_material(ecdh_public_key_binary())
    Enum.filter(keys, &(&1.type == :ecdh))
  end

  # The fixture secret key, decrypted (empty passphrase).
  defp secret_key_packet do
    [entry | _] = File.read!(@secret_armor) |> OpenPGP.Radix64.decode()

    entry.data
    |> OpenPGP.list_packets()
    |> OpenPGP.cast_packets()
    |> Enum.find(&match?(%OpenPGP.SecretKeyPacket{}, &1))
    |> OpenPGP.SecretKeyPacket.decrypt("")
  end

  defp decrypt(armored, body_expected) do
    [entry] = OpenPGP.Radix64.decode(armored)

    packets = entry.data |> OpenPGP.list_packets() |> OpenPGP.cast_packets()

    # With several recipient keys the message carries several PKESKs before
    # the SEIPD — pick each by type, not by position.
    pkesk = Enum.find(packets, &match?(%OpenPGP.PublicKeyEncryptedSessionKeyPacket{}, &1))
    seipd = Enum.find(packets, &match?(%OpenPGP.IntegrityProtectedDataPacket{}, &1))

    pkesk_decrypted =
      OpenPGP.PublicKeyEncryptedSessionKeyPacket.decrypt(pkesk, secret_key_packet())

    # open_pgp's SEIPD decryption consumes the prefix and the MDC and hands
    # back the literal data packet.
    plaintext =
      OpenPGP.IntegrityProtectedDataPacket.decrypt(seipd, pkesk_decrypted, use_mdc: true)
      |> Map.fetch!(:plaintext)

    assert <<0xCB, _len, 0x62, 0::8, _date::32, data::binary>> = plaintext
    assert data == body_expected
  end

  describe "rsa_material/1" do
    test "reads the RSA material of a public key packet" do
      [key] = rsa_keys()

      assert key.key_id == <<0xE1, 0x7D, 0x26, 0x0C, 0x54, 0x43, 0xCF, 0xE3>>
      assert key.exponent == 65_537
      # The modulus as its integer value: 256 big-endian octets, top bit set.
      assert key.modulus |> :binary.encode_unsigned() |> byte_size() == 256
    end

    test "refuses what is not an RSA key" do
      assert Crypto.rsa_material("not a key at all") == {:error, :unsupported_key}
      assert Crypto.rsa_material(<<>>) == {:error, :unsupported_key}
    end
  end

  describe "key_material/1 for ECDH/Curve25519Legacy" do
    test "reads the ECDH subkey material and ignores the EdDSA primary key" do
      [key] = ecdh_keys()

      assert key.type == :ecdh
      assert key.oid == <<0x2B, 0x06, 0x01, 0x04, 0x01, 0x97, 0x55, 0x01, 0x05, 0x01>>
      assert key.oid_len == 10
      assert key.kdf_hash == 8
      assert key.kek_alg == 7
      assert byte_size(key.native_pub) == 32
      assert byte_size(key.fingerprint) == 20
    end
  end

  describe "encrypt_body/2" do
    test "produces an armored message: one PKESK v3 for RSA, one SEIPD" do
      {:ok, armored} = Crypto.encrypt_body("hello", rsa_keys())

      assert armored =~ "-----BEGIN PGP MESSAGE-----"
      assert armored =~ "-----END PGP MESSAGE-----"
      # The §6.1 CRC-24 rides as a four-character base64 line after "=".
      assert armored =~ ~r|\r\n=[A-Za-z0-9+/]{4}\r\n|

      [entry] = OpenPGP.Radix64.decode(armored)

      assert [
               %OpenPGP.PublicKeyEncryptedSessionKeyPacket{
                 version: 3,
                 public_key_algo: {1, _},
                 public_key_id: <<0xE1, 0x7D, 0x26, 0x0C, 0x54, 0x43, 0xCF, 0xE3>>
               },
               %OpenPGP.IntegrityProtectedDataPacket{}
             ] = entry.data |> OpenPGP.list_packets() |> OpenPGP.cast_packets()
    end

    test "round-trips through open_pgp decryption" do
      body = "the quick brown fox — and a longer body than one CFB block"
      {:ok, armored} = Crypto.encrypt_body(body, rsa_keys())

      decrypt(armored, body)
    end

    test "wraps the one session key for every recipient key" do
      # The same key twice stands in for two recipients: two PKESKs (each a
      # fresh PKCS#1 encoding, per §5.1) over one SEIPD.
      keys = rsa_keys() ++ rsa_keys()
      {:ok, armored} = Crypto.encrypt_body("two keys, one session", keys)

      [entry] = OpenPGP.Radix64.decode(armored)
      packets = entry.data |> OpenPGP.list_packets() |> OpenPGP.cast_packets()

      assert length(packets) == 3
      assert Enum.count(packets, &match?(%OpenPGP.PublicKeyEncryptedSessionKeyPacket{}, &1)) == 2

      decrypt(armored, "two keys, one session")
    end

    test "builds a PKESK v3 for ECDH keys: algo 18 point MPI and wrapped key" do
      {:ok, armored} = Crypto.encrypt_body("hello ecdh", ecdh_keys())

      [entry] = OpenPGP.Radix64.decode(armored)

      assert [
               %OpenPGP.PublicKeyEncryptedSessionKeyPacket{
                 version: 3,
                 public_key_algo: {18, _},
                 public_key_id: <<0x03, 0x47, 0x05, 0xB8, 0x1B, 0xB2, 0xF5, 0xD1>>
               },
               %OpenPGP.IntegrityProtectedDataPacket{}
             ] = entry.data |> OpenPGP.list_packets() |> OpenPGP.cast_packets()
    end

    test "gpg decrypts ECDH messages too" do
      gpg = System.find_executable("gpg")

      # Ubuntu 26.04 ships libgcrypt 1.12.0, whose Curve25519 key check has a
      # heap-dependent false rejection (GnuPG T8094). The key and our PKESK
      # are valid; the agent refuses them before decryption. Skip only that
      # broken dependency combination — the open_pgp round-trip above still
      # covers the wire format everywhere.
      if gpg && not libgcrypt_1120?(gpg) do
        body = "wkd ecdh gpg interop #{System.unique_integer([:positive])}"
        {:ok, armored} = Crypto.encrypt_body(body, ecdh_keys())

        home = Path.join(System.tmp_dir!(), "wkd_gpg_ecdh_#{System.unique_integer([:positive])}")
        File.mkdir_p!(home)
        File.chmod!(home, 0o700)

        try do
          {_log, 0} =
            System.cmd(gpg, ["--batch", "--import", @ecdh_secret_armor],
              env: [{"GNUPGHOME", home}],
              stderr_to_stdout: true
            )

          encrypted = Path.join(home, "message.asc")
          File.write!(encrypted, armored)

          {plaintext, 0} =
            System.cmd(
              gpg,
              [
                "--batch",
                "--yes",
                "--pinentry-mode",
                "loopback",
                "--passphrase",
                "",
                "--decrypt",
                encrypted
              ],
              env: [{"GNUPGHOME", home}]
            )

          assert plaintext == body
        after
          File.rm_rf!(home)
        end
      end
    end

    test "gpg decrypts what encrypt_body/2 produces" do
      # The interop test that matters: recipients run GnuPG, so the wire
      # format is verified against it, not only against open_pgp. Skipped
      # where gpg is absent; CI installs it (both workflows).
      gpg = System.find_executable("gpg")

      if gpg do
        body = "wkd gpg interop #{System.unique_integer([:positive])}"
        {:ok, armored} = Crypto.encrypt_body(body, rsa_keys())

        home = Path.join(System.tmp_dir!(), "wkd_gpg_#{System.unique_integer([:positive])}")
        File.mkdir_p!(home)
        File.chmod!(home, 0o700)

        try do
          {import_log, 0} =
            System.cmd(gpg, ["--batch", "--import", @secret_armor],
              env: [{"GNUPGHOME", home}],
              stderr_to_stdout: true
            )

          _ = import_log

          encrypted = Path.join(home, "message.asc")
          File.write!(encrypted, armored)

          {plaintext, 0} =
            System.cmd(
              gpg,
              [
                "--batch",
                "--yes",
                "--pinentry-mode",
                "loopback",
                "--passphrase",
                "",
                "--decrypt",
                encrypted
              ],
              env: [{"GNUPGHOME", home}]
            )

          assert plaintext == body
        after
          File.rm_rf!(home)
        end
      end
    end
  end
end
