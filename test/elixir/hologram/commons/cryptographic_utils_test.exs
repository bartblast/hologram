defmodule Hologram.Commons.CryptographicUtilsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Commons.CryptographicUtils

  alias Plug.Crypto.KeyGenerator
  alias Plug.Crypto.MessageEncryptor

  describe "digest/3" do
    test "SHA256 algorithm with hex output format" do
      assert digest("Hologram", :sha256, :hex) ==
               "ddff15a2da596882cfd545132004c8e7355e457517a3874f4853cc6ff1110c2e"
    end

    test "MD5 algorithm with binary output format" do
      assert digest("Hologram", :md5, :binary) ==
               <<8, 132, 19, 120, 33, 216, 230, 154, 210, 235, 180, 219, 210, 116, 125, 36>>
    end
  end

  describe "short_digest/2" do
    test "keeps the given number of bytes of the SHA-256, spelled as lowercase hex" do
      assert short_digest("Hologram", 16) == "ddff15a2da596882cfd545132004c8e7"
    end

    test "spells each kept byte as two characters" do
      assert short_digest("Hologram", 4) == "ddff15a2"
    end

    test "keeps the whole digest at 32 bytes" do
      assert short_digest("Hologram", 32) == digest("Hologram", :sha256, :hex)
    end

    test "raises for a width beyond the 32 bytes a SHA-256 holds" do
      assert_raise FunctionClauseError, fn -> short_digest("Hologram", 33) end
    end
  end

  describe "short_hmac/3" do
    test "keeps the given number of bytes of the HMAC-SHA256, spelled as lowercase hex" do
      assert short_hmac("key", "Hologram", 4) == "411b22ac"
    end

    test "keeps the whole HMAC at 32 bytes" do
      assert short_hmac("key", "Hologram", 32) ==
               "411b22acaccd07fa009970ac8553b064af5166983d4d81b20272a95c10ab0013"
    end

    test "moves with the key" do
      assert short_hmac("other key", "Hologram", 16) != short_hmac("key", "Hologram", 16)
    end

    test "raises for a width beyond the 32 bytes a SHA-256 holds" do
      assert_raise FunctionClauseError, fn -> short_hmac("key", "Hologram", 33) end
    end
  end

  describe "encrypt_token/3" do
    setup do
      [
        data: {"my_id", {:user, 123}, :my_channel},
        key_base: String.duplicate("k", 64),
        salt: "my salt"
      ]
    end

    test "gives a token Plug.Crypto.decrypt/4 reads", %{
      data: data,
      key_base: key_base,
      salt: salt
    } do
      token = encrypt_token(key_base, salt, data)

      assert Plug.Crypto.decrypt(key_base, salt, token) == {:ok, data}
    end

    test "encrypts the data in the pinned format", %{data: data, key_base: key_base, salt: salt} do
      token = encrypt_token(key_base, salt, data)
      secret = KeyGenerator.generate(key_base, salt, cache: Plug.Crypto.Keys)

      {:ok, message} = MessageEncryptor.decrypt(token, secret, "")
      {^data, signed_at_ms, max_age} = :erlang.binary_to_term(message, [:safe])

      assert message ==
               :erlang.term_to_binary({data, signed_at_ms, max_age}, minor_version: 2)
    end

    test "gives a different token every time", %{data: data, key_base: key_base, salt: salt} do
      refute encrypt_token(key_base, salt, data) == encrypt_token(key_base, salt, data)
    end
  end

  describe "sign_token/3" do
    setup do
      [
        data: {"my_id", {:user, 123}, :my_channel},
        key_base: String.duplicate("k", 64),
        salt: "my salt"
      ]
    end

    test "gives a token Phoenix.Token.verify/4 reads", %{
      data: data,
      key_base: key_base,
      salt: salt
    } do
      token = sign_token(key_base, salt, data)

      assert Phoenix.Token.verify(key_base, salt, token) == {:ok, data}
    end

    # sign_token/3 copies the form of the tokens plug_crypto writes, so this fails when that changes.
    test "gives the same token as Phoenix.Token.sign/4", %{
      data: data,
      key_base: key_base,
      salt: salt
    } do
      token = sign_token(key_base, salt, data)

      [_protected, message, _signature] = String.split(token, ".")

      {^data, signed_at_ms, _max_age} =
        message
        |> Base.url_decode64!(padding: false)
        |> :erlang.binary_to_term([:safe])

      assert Phoenix.Token.sign(key_base, salt, data, signed_at: signed_at_ms / 1000) == token
    end
  end
end
