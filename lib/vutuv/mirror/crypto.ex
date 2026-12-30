defmodule Vutuv.Mirror.Crypto do
  @moduledoc """
  At-rest encryption for the remote API tokens a mirror stores (phase 3).

  No vault dependency: the key is derived from the installation's
  `secret_key_base` with SHA-256 (the same "derive from the master secret"
  discipline `Vutuv.WebPush` and the note-event tokens follow), and the token
  is sealed with AES-256-GCM. The stored value is `Base.encode64(iv <> cipher <>
  tag)`; decryption splits the tag back off and verifies it, rejecting a tampered
  or foreign payload with `{:error, :decrypt}` rather than raising.
  """

  @iv_bytes 12
  @tag_bytes 16

  @doc "Encrypts `plaintext` into the stored, base64 form."
  def encrypt(plaintext) when is_binary(plaintext) do
    iv = :crypto.strong_rand_bytes(@iv_bytes)
    {cipher, tag} = :crypto.crypto_one_time_aead(:aes_256_gcm, key(), iv, plaintext, <<>>, true)
    Base.encode64(iv <> cipher <> tag)
  end

  @doc """
  The inverse. `{:ok, plaintext}` or `{:error, :decrypt}` for a value that is
  not ours (wrong key, truncated, tampered) — never a raise, so a rotated
  `secret_key_base` surfaces as a clean "re-enter the token" instead of a 500.
  """
  def decrypt(value) when is_binary(value) do
    with {:ok, raw} <- Base.decode64(value),
         <<iv::binary-size(@iv_bytes), rest::binary>> <- raw,
         true <- byte_size(rest) > @tag_bytes,
         size when size >= 0 <- byte_size(rest) - @tag_bytes,
         <<cipher::binary-size(^size), tag::binary-size(@tag_bytes)>> <- rest,
         plaintext when is_binary(plaintext) <-
           :crypto.crypto_one_time_aead(:aes_256_gcm, key(), iv, cipher, <<>>, tag, false) do
      {:ok, plaintext}
    else
      _ -> {:error, :decrypt}
    end
  end

  def decrypt(_), do: {:error, :decrypt}

  defp key do
    secret =
      Application.get_env(:vutuv, VutuvWeb.Endpoint)[:secret_key_base] ||
        raise "Vutuv.Mirror.Crypto needs :secret_key_base configured"

    :crypto.hash(:sha256, "vutuv mirror token" <> secret)
  end
end
