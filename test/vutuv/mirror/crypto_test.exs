defmodule Vutuv.Mirror.CryptoTest do
  use ExUnit.Case, async: true

  alias Vutuv.Mirror.Crypto

  test "a token survives an encrypt/decrypt round trip" do
    token = "vutuv_pat_abcdef123456"
    encrypted = Crypto.encrypt(token)

    refute encrypted =~ token
    assert {:ok, ^token} = Crypto.decrypt(encrypted)
  end

  test "a tampered payload fails closed" do
    <<first, rest::binary>> = Base.decode64!(Crypto.encrypt("secret"))
    tampered = Base.encode64(<<Bitwise.bxor(first, 0xFF), rest::binary>>)

    assert {:error, :decrypt} = Crypto.decrypt(tampered)
  end

  test "a foreign or malformed value fails closed" do
    assert {:error, :decrypt} = Crypto.decrypt("not-base64!!")
    assert {:error, :decrypt} = Crypto.decrypt(nil)
    assert {:error, :decrypt} = Crypto.decrypt(Base.encode64(<<1, 2, 3>>))
  end
end
