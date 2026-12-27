defmodule HologramFeatureTests.CryptoTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.CryptoPage
  alias HologramFeatureTests.MD5Page

  @crypto_nifs [{:crypto, :hash_nif, 2}, {:crypto, :ng_crypto_one_time_nif, 5}]

  feature ":crypto.hash/2 hashes an iolist", %{session: session} do
    session
    |> visit(CryptoPage)
    |> click(button("Hash at once"))
    |> assert_text(
      css("#result"),
      "713aac70919821131d08b985bbfe63f355141b0a55adc784fac4c1224966dd30"
    )
  end

  feature ":crypto.hash/2 hashes more than 20,000 bytes", %{session: session} do
    session
    |> visit(CryptoPage)
    |> click(button("Hash large data"))
    |> assert_text(
      css("#result"),
      "cca1fda9b8fb3cbaa384981fecbb287b2ab9470b05a9fc58c3f3433cd0d55653"
    )
  end

  feature ":crypto.crypto_one_time/5 encrypts and decrypts", %{session: session} do
    session
    |> visit(CryptoPage)
    |> click(button("Encrypt and decrypt"))
    |> assert_text(css("#result"), "aedb318e2cd90362bf614a65c6d54b, Hello, Hologram")
  end

  feature ":crypto.crypto_update/2 encrypts data in parts", %{session: session} do
    session
    |> visit(CryptoPage)
    |> click(button("Encrypt in parts"))
    |> assert_text(css("#result"), "aedb318e2cd90362bf614a65c6d54b")
  end

  feature "a key of a wrong size raises an error the client code can rescue", %{session: session} do
    session
    |> visit(CryptoPage)
    |> click(button("Wrong key size"))
    |> assert_text(css("#result"), "badarg: Bad key size")
  end

  feature ":crypto.cipher_info/1 finds a cipher by its alias", %{session: session} do
    session
    |> visit(CryptoPage)
    |> click(button("Cipher info by alias"))
    |> assert_text(css("#result"), "ctr_mode, 16, 16")
  end

  test "the NIFs a page's client code reaches are defined for that page" do
    chunk_digests = document_chunk_digests(CryptoPage)
    page_bundle = read_page_bundle(CryptoPage)

    for nif <- @crypto_nifs do
      assert bundle_defines?(page_bundle, nif) or
               Enum.any?(chunk_digests, &chunk_bundle_defines?(&1, nif))
    end
  end

  test "the NIFs aren't defined for a page that doesn't reach them, or in the runtime" do
    chunk_digests = document_chunk_digests(MD5Page)
    page_bundle = read_page_bundle(MD5Page)
    runtime_bundle = read_runtime_bundle()

    for nif <- @crypto_nifs do
      refute bundle_defines?(page_bundle, nif)
      refute Enum.any?(chunk_digests, &chunk_bundle_defines?(&1, nif))
      refute bundle_defines?(runtime_bundle, nif)
    end
  end
end
