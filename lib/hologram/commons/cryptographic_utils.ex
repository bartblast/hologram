defmodule Hologram.Commons.CryptographicUtils do
  @moduledoc false

  alias Plug.Crypto.KeyGenerator
  alias Plug.Crypto.MessageEncryptor
  alias Plug.Crypto.MessageVerifier

  # In seconds, the default of Phoenix.Token.sign/4 and Plug.Crypto.encrypt/4.
  @token_max_age 86_400

  @doc """
  Calculates the cryptographic digest of the input data using the given algorithm (such as :md5, :sha256, etc.).
  Output format can be either `:hex` (hexadecimal string) or `:binary` (binary data).

  ## Examples

      iex> digest("Hologram", :sha256, :hex)
      "ddff15a2da596882cfd545132004c8e7355e457517a3874f4853cc6ff1110c2e"

      iex> digest("Hologram", :sha256, :binary)
      <<221, 255, 21, 162, 218, 89, 104, 130, 207, 213, 69, 19, 32, 4, 200, 231, 53,
        94, 69, 117, 23, 163, 135, 79, 72, 83, 204, 111, 241, 17, 12, 46>>
  """
  @spec digest(binary, atom, :binary | :hex) :: String.t() | binary
  def digest(data, algo, format)

  def digest(data, algo, :binary) do
    :crypto.hash(algo, data)
  end

  def digest(data, algo, :hex) do
    data
    |> digest(algo, :binary)
    |> Base.encode16(case: :lower)
  end

  @doc """
  Calculates the SHA-256 digest of the input data and returns its first `bytes` bytes as a
  lowercase hex string - two characters per byte kept. This is the framework's one digest for
  every short identity it derives from bytes, so the algorithm is a fact of this function
  rather than a convention its callers follow. `bytes` is 1 to 32, the size of a SHA-256.

  ## Examples

      iex> short_digest("Hologram", 16)
      "ddff15a2da596882cfd545132004c8e7"

      iex> short_digest("Hologram", 4)
      "ddff15a2"
  """
  @spec short_digest(binary, pos_integer) :: String.t()
  def short_digest(data, bytes) when is_integer(bytes) and bytes >= 1 and bytes <= 32 do
    data
    |> digest(:sha256, :binary)
    |> binary_part(0, bytes)
    |> Base.encode16(case: :lower)
  end

  @doc """
  Calculates the HMAC-SHA256 of the input data under the given key and returns its first `bytes`
  bytes as a lowercase hex string - two characters per byte kept. The keyed counterpart of
  `short_digest/2`, for an identity only the holder of the key can compute or check a guess of.
  `bytes` is 1 to 32, the size of a SHA-256.

  ## Examples

      iex> short_hmac("key", "Hologram", 4)
      "411b22ac"
  """
  @spec short_hmac(binary, binary, pos_integer) :: String.t()
  def short_hmac(key, data, bytes) when is_integer(bytes) and bytes >= 1 and bytes <= 32 do
    :hmac
    |> :crypto.mac(:sha256, key, data)
    |> binary_part(0, bytes)
    |> Base.encode16(case: :lower)
  end

  @doc """
  Encrypts the given data into the same token `Plug.Crypto.encrypt/4` gives with its default
  options, so `Plug.Crypto.decrypt/4` reads it, with the format pinned as `sign_token/3` pins it.
  """
  @spec encrypt_token(String.t(), String.t(), term) :: String.t()
  def encrypt_token(key_base, salt, data) do
    secret = KeyGenerator.generate(key_base, salt, cache: Plug.Crypto.Keys)

    # OS time, since Plug.Crypto.decrypt/4 checks the token's age against it.
    {data, System.os_time(:millisecond), @token_max_age}
    |> :erlang.term_to_binary(minor_version: 2)
    |> MessageEncryptor.encrypt(secret, "")
  end

  @doc """
  Signs the given data into the same token `Phoenix.Token.sign/4` gives with its default options,
  so `Phoenix.Token.verify/4` reads it. `Phoenix.Token.sign/4` writes the data in the default
  binary format of the Erlang version it runs on, with no way to pin it. A server on an older
  Erlang version may turn down such a token from a newer one, so this function pins the format.
  """
  @spec sign_token(String.t(), String.t(), term) :: String.t()
  def sign_token(key_base, salt, data) do
    key = KeyGenerator.generate(key_base, salt, cache: Plug.Crypto.Keys)

    # OS time, since Phoenix.Token.verify/4 checks the token's age against it.
    {data, System.os_time(:millisecond), @token_max_age}
    |> :erlang.term_to_binary(minor_version: 2)
    |> MessageVerifier.sign(key)
  end
end
