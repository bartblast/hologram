defmodule HologramFeatureTests.CryptoPage do
  use Hologram.Page

  import Hologram.Commons.TestUtils, only: [wrap_term: 1]

  @iv "iviviviviviviviv"

  @key "keykeykeykeykeyk"

  route "/crypto"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="hash_at_once"> Hash at once </button>
      <button $click="hash_large_data"> Hash large data </button>
      <button $click="encrypt_and_decrypt"> Encrypt and decrypt </button>
      <button $click="encrypt_in_parts"> Encrypt in parts </button>
      <button $click="wrong_key_size"> Wrong key size </button>
      <button $click="cipher_info_by_alias"> Cipher info by alias </button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    """
  end

  def action(:cipher_info_by_alias, _params, component) do
    info =
      :aes_ctr
      |> wrap_term()
      |> :crypto.cipher_info()

    put_state(component, :result, "#{info.mode}, #{info.key_length}, #{info.iv_length}")
  end

  def action(:encrypt_and_decrypt, _params, component) do
    encrypted =
      :crypto.crypto_one_time(
        :aes_128_ctr,
        wrap_term(@key),
        wrap_term(@iv),
        wrap_term("Hello, Hologram"),
        true
      )

    decrypted =
      :crypto.crypto_one_time(:aes_128_ctr, wrap_term(@key), wrap_term(@iv), encrypted, false)

    put_state(component, :result, "#{Base.encode16(encrypted, case: :lower)}, #{decrypted}")
  end

  def action(:encrypt_in_parts, _params, component) do
    state = :crypto.crypto_init(:aes_128_ctr, wrap_term(@key), wrap_term(@iv), true)

    part_1 = :crypto.crypto_update(state, wrap_term("Hello, "))
    part_2 = :crypto.crypto_update(state, wrap_term("Hologram"))
    rest = :crypto.crypto_final(state)

    result = Base.encode16(part_1 <> part_2 <> rest, case: :lower)

    put_state(component, :result, result)
  end

  def action(:hash_at_once, _params, component) do
    data = wrap_term(["Hello", [?,, " "], "Hologram"])

    result =
      :sha256
      |> :crypto.hash(data)
      |> Base.encode16(case: :lower)

    put_state(component, :result, result)
  end

  # :crypto.hash/2 hashes more than 20,000 bytes in parts.
  def action(:hash_large_data, _params, component) do
    data =
      "Hologram"
      |> wrap_term()
      |> String.duplicate(3_000)

    result =
      :sha256
      |> :crypto.hash(data)
      |> Base.encode16(case: :lower)

    put_state(component, :result, result)
  end

  def action(:wrong_key_size, _params, component) do
    result =
      try do
        :crypto.crypto_one_time(
          :aes_128_ctr,
          wrap_term("short"),
          wrap_term(@iv),
          wrap_term("Hello, Hologram"),
          true
        )
      rescue
        error in ErlangError ->
          {kind, _location, message} = error.original
          "#{kind}: #{message}"
      end

    put_state(component, :result, result)
  end
end
