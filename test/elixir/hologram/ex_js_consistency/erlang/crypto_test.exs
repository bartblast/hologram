defmodule Hologram.ExJsConsistency.Erlang.CryptoTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/crypto_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  @abc_digest "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
  @abcd_digest "88d4266fd4e6338d13b845fcf289579d209c897823b9217da3e161936f031589"
  @empty_digest "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

  # The bytes 0 to 250, over and over.
  defp build_data(size) do
    0..250
    |> Stream.cycle()
    |> Enum.take(size)
    |> :erlang.list_to_binary()
  end

  defp hash(type, data) do
    type
    |> :crypto.hash(data)
    |> Base.encode16(case: :lower)
  end

  defp build_non_states, do: [:abc, "abc", make_ref()]

  defp hash_final(state) do
    state
    |> :crypto.hash_final()
    |> Base.encode16(case: :lower)
  end

  # A private port behind the :crypto functions. Here it's run through :crypto.crypto_one_time/4 in ECB
  # mode, which encrypts each block on its own.
  describe "_aes_cipher/1" do
    # The cipher, the key, a block, and the block encrypted, from FIPS-197, appendices B and C.
    @aes_vectors [
      {:aes_128_ecb, "2b7e151628aed2a6abf7158809cf4f3c", "3243f6a8885a308d313198a2e0370734",
       "3925841d02dc09fbdc118597196a0b32"},
      {:aes_128_ecb, "000102030405060708090a0b0c0d0e0f", "00112233445566778899aabbccddeeff",
       "69c4e0d86a7b0430d8cdb78070b4c55a"},
      {:aes_192_ecb, "000102030405060708090a0b0c0d0e0f1011121314151617",
       "00112233445566778899aabbccddeeff", "dda97ca4864cdfe06eaf70a0ec0d7191"},
      {:aes_256_ecb, "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f",
       "00112233445566778899aabbccddeeff", "8ea2b7ca516745bfeafc49904b496089"}
    ]

    defp run_aes(cipher, key, blocks, encrypt?) do
      cipher
      |> :crypto.crypto_one_time(
        Base.decode16!(key, case: :lower),
        Base.decode16!(blocks, case: :lower),
        encrypt?
      )
      |> Base.encode16(case: :lower)
    end

    test "encrypts the FIPS-197 test vectors" do
      for {cipher, key, plain, encrypted} <- @aes_vectors do
        assert run_aes(cipher, key, plain <> plain, true) == encrypted <> encrypted
      end
    end

    test "decrypts the FIPS-197 test vectors" do
      for {cipher, key, plain, encrypted} <- @aes_vectors do
        assert run_aes(cipher, key, encrypted <> encrypted, false) == plain <> plain
      end
    end

    test "two different blocks" do
      plain = "00112233445566778899aabbccddeeff" <> "3243f6a8885a308d313198a2e0370734"

      expected = [
        {:aes_128_ecb, "000102030405060708090a0b0c0d0e0f",
         "69c4e0d86a7b0430d8cdb78070b4c55a" <> "89ed5e6a05ca76338135085fe21c40bd"},
        {:aes_192_ecb, "000102030405060708090a0b0c0d0e0f1011121314151617",
         "dda97ca4864cdfe06eaf70a0ec0d7191" <> "bc3aaab5d97baa7b325d7b8f69cd7ca8"},
        {:aes_256_ecb, "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f",
         "8ea2b7ca516745bfeafc49904b496089" <> "9a198830ff9a4e39ec1501547d4a6b1b"}
      ]

      for {cipher, key, encrypted} <- expected do
        assert run_aes(cipher, key, plain, true) == encrypted
        assert run_aes(cipher, key, encrypted, false) == plain
      end
    end
  end

  # The NIF isn't exported, so it's called through :crypto.cipher_info/1.
  describe "cipher_info_nif/1" do
    test "ciphers in CTR mode" do
      for {cipher, key_length} <- [aes_128_ctr: 16, aes_192_ctr: 24, aes_256_ctr: 32] do
        assert :crypto.cipher_info(cipher) == %{
                 type: :undefined,
                 mode: :ctr_mode,
                 prop_aead: false,
                 key_length: key_length,
                 iv_length: 16,
                 block_size: 1
               }
      end
    end

    test "ciphers in ECB mode" do
      for {cipher, key_length, type} <- [
            {:aes_128_ecb, 16, 418},
            {:aes_192_ecb, 24, 422},
            {:aes_256_ecb, 32, 426}
          ] do
        assert :crypto.cipher_info(cipher) == %{
                 type: type,
                 mode: :ecb_mode,
                 prop_aead: false,
                 key_length: key_length,
                 iv_length: 0,
                 block_size: 16
               }
      end
    end

    # The NIF doesn't know the aliases. :crypto.cipher_info/1 calls it again with a full name.
    test "aliases" do
      assert :crypto.cipher_info(:aes_ctr) == :crypto.cipher_info(:aes_128_ctr)
      assert :crypto.cipher_info(:aes_ecb) == :crypto.cipher_info(:aes_128_ecb)
    end

    test "raises ArgumentError if the cipher is unknown or not an atom" do
      for type <- [:aes_512_ctr, :toString, "aes_128_ctr", 128] do
        arg = wrap_term(type)

        assert_error ArgumentError, "argument error", fn -> :crypto.cipher_info(arg) end
      end
    end
  end

  # The NIF isn't exported, so it's called through :crypto.hash_final/1.
  describe "hash_final_nif/1" do
    test "state that has taken in no data" do
      state = :crypto.hash_init(:sha256)

      assert hash_final(state) == @empty_digest
    end

    test "leaves the state as it is" do
      state1 =
        :sha256
        |> :crypto.hash_init()
        |> :crypto.hash_update("abc")

      assert hash_final(state1) == @abc_digest
      assert hash_final(state1) == @abc_digest

      state2 = :crypto.hash_update(state1, "d")

      assert hash_final(state2) == @abcd_digest
    end

    test "raises if the argument is not a state" do
      for term <- build_non_states() do
        arg = wrap_term(term)
        error = catch_error(:crypto.hash_final(arg))

        assert {:badarg, {~c"hash.c", _line}, ~c"Bad state"} = error
      end
    end
  end

  # The NIF isn't exported, so it's called through :crypto.hash_init/1.
  describe "hash_init_nif/1" do
    test "returns a different reference on each call" do
      state1 = :crypto.hash_init(:sha256)
      state2 = :crypto.hash_init(:sha256)

      assert is_reference(state1)
      assert is_reference(state2)
      assert state1 != state2
    end

    test "raises if the type is unknown or not an atom" do
      for type <- [:sha257, :toString, "sha256", 256] do
        arg = wrap_term(type)
        error = catch_error(:crypto.hash_init(arg))

        assert {:badarg, {~c"hash.c", _line}, ~c"Bad digest type"} = error
      end
    end
  end

  # The NIF isn't exported, so it's called through :crypto.hash/2, which turns the NIF's error into
  # the final one. The line in hash.c differs between OTP versions.
  describe "hash_nif/2" do
    test "SHA-256 of the NIST test vectors" do
      expected = [
        {"", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"},
        {"abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"},
        {"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
         "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"}
      ]

      for {text, digest} <- expected do
        assert hash(:sha256, text) == digest
      end
    end

    test "SHA-256 of data around the block size and of 20,000 bytes" do
      expected = [
        {55, "463eb28e72f82e0a96c0a4cc53690c571281131f672aa229e0d45ae59b598b59"},
        {56, "da2ae4d6b36748f2a318f23e7ab1dfdf45acdc9d049bd80e59de82a60895f562"},
        {63, "29af2686fd53374a36b0846694cc342177e428d1647515f078784d69cdb9e488"},
        {64, "fdeab9acf3710362bd2658cdc9a29e8f9c757fcf9811603a8c447cd1d9151108"},
        {65, "4bfd2c8b6f1eec7a2afeb48b934ee4b2694182027e6d0fc075074f2fabb31781"},
        {20_000, "93a6015a3874a774dd59fdd5db19414b301525381eb5ddcc265cdcc68bb9d350"}
      ]

      for {size, digest} <- expected do
        assert hash(:sha256, build_data(size)) == digest
      end
    end

    test "SHA-224 of the NIST test vectors" do
      expected = [
        {"", "d14a028c2a3a2bc9476102bb288234c415a2b01f828ea62ac5b3e42f"},
        {"abc", "23097d223405d8228642a477bda255b32aadbce4bda0b3f7e36c9da7"},
        {"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
         "75388b16512776cc5dba5da1fd890150b0c6455cb4f58b1952522525"}
      ]

      for {text, digest} <- expected do
        assert hash(:sha224, text) == digest
      end
    end

    test "SHA-224 of data around the block size and of 20,000 bytes" do
      expected = [
        {55, "8991dfba74284e04dc7581c7c3e4068ff6cb7a63733361429834bb56"},
        {56, "2b2cd637c16ad7290bb067ad7d8fd04e204fa43a84366afc7130f4ef"},
        {63, "049e8dd7eab3378ce9f823bfb569e5b270235d4b7f9623606971998f"},
        {64, "c37b88a3522dbf7ac30d1c68ea397ac11d4773571aed01ddab73531e"},
        {65, "114b5fd665736a96585c5d5837d35250aed73c725252cbf7f8b121f6"},
        {20_000, "564ca6079b1186aa7e0ec9ba3e981c0cf9672823602a776af8257a8e"}
      ]

      for {size, digest} <- expected do
        assert hash(:sha224, build_data(size)) == digest
      end
    end

    test "SHA-512 of the NIST test vectors" do
      expected = [
        {"",
         "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e"},
        {"abc",
         "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"},
        {"abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu",
         "8e959b75dae313da8cf4f72814fc143f8f7779c6eb9f7fa17299aeadb6889018501d289e4900f7e4331b99dec4b5433ac7d329eeb6dd26545e96e55b874be909"}
      ]

      for {text, digest} <- expected do
        assert hash(:sha512, text) == digest
      end
    end

    test "SHA-512 of data around the block size and of 20,000 bytes" do
      expected = [
        {111,
         "a1a111449b198d9b1f538bad7f3fc1022b3a5b1a5e90a0bc860de8512746cbc31599e6c834de3a3235327af0b51ff57bf7acf1974a73014d9c3953812edc7c8d"},
        {112,
         "c5fbd731d19d2ae1180f001be72c2c1aaba1d7b094b3748880e24593b8e117a750e11c1bd867cc2f96dace8c8b74abd2d5c4f236be444e77d30d1916174070b9"},
        {119,
         "43e497279c2ce805903a33b54b746ea92d607f7c4807986c849823b81097a9099b5896ac7cc66df3a93edc8a91b6f3971d6c7f5688daf635737760bd080e27b3"},
        {120,
         "9636708964c5ff6600510319e07bf3fcfcb1f4058fec278efb677964ba1e140c1632505452f802e99bcf09da3d456dc3868d149a0788a730e49d239ce7415145"},
        {127,
         "eab89674feaa34e27aebeeff3c0a4d70070bb872d5e9f186cf1dbbdee517b6e35724d629ff025a5b07185e911ada7e3c8acf830aa0e4f71777bd2d44f504f7f0"},
        {128,
         "1dffd5e3adb71d45d2245939665521ae001a317a03720a45732ba1900ca3b8351fc5c9b4ca513eba6f80bc7b1d1fdad4abd13491cb824d61b08d8c0e1561b3f7"},
        {129,
         "1d9da57fbbdab09afb3506ab2d223d06109d65c1c8ad197f50138f714bc4c3f2fe5787922639c680acad1c651f955990425954ce2cba0c5cc83f2667d878eb0f"},
        {20_000,
         "654c1b4f6ba606d0af75799531862053ef3a506733bf758fe5508c00b92eb6a4c4fe61a993c1b60a8a836cbf19669a0ea02a602af3d63da9fbaaa2fc2d81b2f0"}
      ]

      for {size, digest} <- expected do
        assert hash(:sha512, build_data(size)) == digest
      end
    end

    test "SHA-384 of the NIST test vectors" do
      expected = [
        {"",
         "38b060a751ac96384cd9327eb1b1e36a21fdb71114be07434c0cc7bf63f6e1da274edebfe76f65fbd51ad2f14898b95b"},
        {"abc",
         "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7"},
        {"abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu",
         "09330c33f71147e83d192fc782cd1b4753111b173b3b05d22fa08086e3b0f712fcc7c71a557e2db966c3e9fa91746039"}
      ]

      for {text, digest} <- expected do
        assert hash(:sha384, text) == digest
      end
    end

    test "SHA-384 of data around the block size and of 20,000 bytes" do
      expected = [
        {111,
         "f5f9fe110d809d34029de262a01b208356caec6e054c7f926b2591f6c9780579d4b59f5578c6f531a84f158a33660cef"},
        {112,
         "33ba080ec0ccb378e4e95fed3b26c23aa1a280476e007519ee47f60cd9c5c8a65d627259a9aa2fd33ca06d3c14ee5548"},
        {119,
         "0c8d3031d85cefa23a09e13ce03623f0e648a030e43700c82aa1c8aa7e3ea9cecef3029a23815ad940cc39adb7747d2f"},
        {120,
         "0577ad6090b2a39ffa1c4a25436f9e958890c55a5b23cf8cee8195a5984316d81d6cf0b5916c0ad8b1f512fb39826c6d"},
        {127,
         "d5fcfe2fcf6b3ef375ede37c8123d9b78065fecc1d55197e2f7721e6e9a93d0ba4d7fd15f9b96dea2744df24141ba2ef"},
        {128,
         "ca2385773319124534111a36d0581fc3f00815e907034b90cff9c3a861e126a741d5dfcff65a417b6d7296863ac0ec17"},
        {129,
         "ef49ae5b9ad51433d00323528d81ea8d2e4d2b507dbd9f1cb84f952b66249a788b1c89fcdb77a0db9f1feb901d47fc73"},
        {20_000,
         "caadb600645ada82d1d9da7773f29bcf6dbd13da5731c5451b1e4eeb37a52e5438a5ffd9f31786cb5710ab30fa0f3256"}
      ]

      for {size, digest} <- expected do
        assert hash(:sha384, build_data(size)) == digest
      end
    end

    # Server-only: the compiled :crypto.hash/2 turns the data into a binary before it calls the NIF.
    test "iolists" do
      assert :crypto.hash(:sha256, [?a, ["b" | "c"]]) == :crypto.hash(:sha256, "abc")
      assert :crypto.hash(:sha224, []) == :crypto.hash(:sha224, "")
    end

    test "leaves the data as it is" do
      data = build_data(65)
      hash(:sha256, data)

      assert data == build_data(65)
    end

    test "raises if the type is unknown or not an atom" do
      for type <- [:sha257, :toString, "sha256", 256] do
        arg = wrap_term(type)
        error = catch_error(:crypto.hash(arg, "abc"))

        assert {:badarg, {~c"hash.c", _line}, ~c"Bad digest type"} = error
      end
    end
  end

  # The NIF isn't exported, so it's called through :crypto.hash_update/2 and :crypto.hash/2.
  describe "hash_update_nif/2" do
    defp hash_parts(type, data, part_sizes) do
      {state, ""} =
        Enum.reduce(part_sizes, {:crypto.hash_init(type), data}, fn size, {state, rest} ->
          <<part::binary-size(^size), new_rest::binary>> = rest
          {:crypto.hash_update(state, part), new_rest}
        end)

      :crypto.hash_final(state)
    end

    test "parts of uneven size" do
      data = build_data(1_000)

      for type <- [:sha224, :sha256, :sha384, :sha512] do
        assert hash_parts(type, data, [0, 1, 62, 1, 65, 127, 0, 128, 300, 316]) ==
                 :crypto.hash(type, data)
      end
    end

    # :crypto.hash/2 gives data of more than 20,000 bytes to the NIF in such parts.
    test "20,001 and 1,000,000 bytes in parts of 20,000 bytes" do
      expected = [
        {:sha224, 20_001, "0b9dbce9aef8439166103034741b603450e455df72fe4a6d0da402c0"},
        {:sha224, 1_000_000, "644a4c0306841f1c47d7e9d43740667b95f68242f6d7fd22e36624a9"},
        {:sha256, 20_001, "3eee5646666c9906dba5acca426f9924e1b999588be04b96cfe4c1012a507508"},
        {:sha256, 1_000_000, "2c030d49ec131bfbbb446ad21e7a2f12cdb4f2f4f3fda3ac709dd2e68a4646c7"},
        {:sha384, 20_001,
         "18f0a66e74b0f8bb0a276bbe3fd1d15e473a94aac779e5ed35b4b8ca400950790ca639c75ccc25f3bcade18f36231623"},
        {:sha384, 1_000_000,
         "6617ea3f5ceba4043c9543ff4210a9440a2f1f3a61d2f0d37bcc9beb5f65ba17ac25a71738d8d900899785c4859ad52e"},
        {:sha512, 20_001,
         "a9098036d6306b4f62b4d2d300c059a03c3d00deb45e9b1702b4e9ca4050359512b9d59b08ae61ffdb3e9879a7259fcfd08edffa0da58a8cf1bda4170f4ba3f4"},
        {:sha512, 1_000_000,
         "c64684a6d351bdb7e7e050d30d61ca838044c888d7a488142cc0001e56e86e8faec7ab8588dfa82243fecd146da30cce2625c494b1d0c2633fb044c3a2f9a0af"}
      ]

      for {type, size, digest} <- expected do
        assert hash(type, build_data(size)) == digest
      end
    end

    test "leaves the given state as it is" do
      state1 = :crypto.hash_init(:sha256)
      state2 = :crypto.hash_update(state1, "abc")
      state3 = :crypto.hash_update(state2, "d")

      # Fills a block, so the hash words change too.
      :crypto.hash_update(state2, build_data(100))

      assert hash_final(state1) == @empty_digest
      assert hash_final(state2) == @abc_digest
      assert hash_final(state3) == @abcd_digest
    end

    test "raises if the first argument is not a state" do
      for term <- build_non_states() do
        arg = wrap_term(term)
        error = catch_error(:crypto.hash_update(arg, "abc"))

        assert {:badarg, {~c"hash.c", _line}, ~c"Bad state"} = error
      end
    end
  end

  # The NIF isn't exported, so it's called through :crypto.strong_rand_bytes/1.
  describe "strong_rand_bytes_nif/1" do
    test "returns a binary of the given size" do
      result = :crypto.strong_rand_bytes(16)

      assert is_binary(result)
      assert byte_size(result) == 16
    end

    test "returns different bytes on each call" do
      assert :crypto.strong_rand_bytes(16) != :crypto.strong_rand_bytes(16)
    end

    test "returns an empty binary for size 0" do
      assert :crypto.strong_rand_bytes(0) == ""
    end

    test "size above 65,536 bytes" do
      result = :crypto.strong_rand_bytes(200_000)

      assert is_binary(result)
      assert byte_size(result) == 200_000
    end

    test "raises ArgumentError if the size is negative" do
      assert_error ArgumentError, "argument error", {:crypto, :strong_rand_bytes, [-1]}
    end

    test "raises ArgumentError if the size is above 2,147,483,647" do
      for arg <- [2_147_483_648, Integer.pow(2, 64)] do
        assert_error ArgumentError, "argument error", {:crypto, :strong_rand_bytes, [arg]}
      end
    end

    test "raises ArgumentError if the size is not an integer" do
      for arg <- [1.0, :abc, "abc"] do
        assert_error ArgumentError, "argument error", {:crypto, :strong_rand_bytes, [arg]}
      end
    end

    test "error frame carries args and no error_info" do
      arg = wrap_term(-1)

      frame =
        try do
          :crypto.strong_rand_bytes(arg)
        rescue
          _error ->
            __STACKTRACE__
            |> wrap_term()
            |> hd()
        end

      assert frame == {:crypto, :strong_rand_bytes_nif, [-1], []}
    end
  end
end
