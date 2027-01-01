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

  @key_128 "2b7e151628aed2a6abf7158809cf4f3c"

  @ctr_iv "f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff"

  @plain "6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e51" <>
           "30c81c46a35ce411e5fbc1191a0a52eff69f2445df4f9b17ad2b417be66c3710"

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

  defp from_hex(hex), do: Base.decode16!(hex, case: :lower)

  # The state of an AES-128 cipher that encrypts.
  defp init_cipher(cipher) do
    :crypto.crypto_init(cipher, from_hex(@key_128), from_hex(@ctr_iv), true)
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

    defp run_aes(cipher, key, data, options) do
      cipher
      |> :crypto.crypto_one_time(
        Base.decode16!(key, case: :lower),
        Base.decode16!(data, case: :lower),
        options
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

    @tag server_only:
           "the compiled :crypto.hash/2 turns the data into a binary before it calls the NIF"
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

    test "raises if the first argument is the state of a cipher" do
      state = init_cipher(:aes_128_ctr)
      error = catch_error(:crypto.hash_update(state, "abc"))

      assert {:badarg, {~c"hash.c", _line}, ~c"Bad state"} = error
    end
  end

  # The NIF isn't exported, so it's called through :crypto.crypto_final/1.
  describe "ng_crypto_final_nif/1" do
    # Takes in the plain text in two parts, the first one of the given size, with two finals after the
    # first part and one after the second. Asserts the results of the finals, and that the outputs of the
    # updates are those of a cipher that was never finished.
    defp assert_finals(cipher, options, part_size, output_sizes, expected_finals) do
      key = from_hex(@key_128)
      iv = from_hex(@ctr_iv)
      data = from_hex(@plain)
      <<part1::binary-size(^part_size), part2::binary>> = data
      state = :crypto.crypto_init(cipher, key, iv, options)

      output1 = :crypto.crypto_update(state, part1)
      final1 = try_final(state)
      final2 = try_final(state)
      output2 = :crypto.crypto_update(state, part2)
      final3 = try_final(state)

      assert [final1, final2, final3] == expected_finals
      assert [byte_size(output1), byte_size(output2)] == output_sizes

      # Without the padding, since all the data is in whole blocks.
      one_time_options = Keyword.delete(options, :padding)

      assert output1 <> output2 ==
               :crypto.crypto_one_time(cipher, key, iv, data, one_time_options)
    end

    defp assert_final_raises(term) do
      error = catch_error(:crypto.crypto_final(term))

      assert {:badarg, {~c"api_ng.c", _line}, ~c"Bad State"} = error
    end

    # Returns the final output, or the id and the message of the error.
    defp try_final(state) do
      :crypto.crypto_final(state)
    rescue
      error in ErlangError ->
        {id, {~c"api_ng.c", _line}, message} = error.original
        {id, message}
    end

    test "ECB mode keeps a partial block" do
      for encrypt <- [true, false, :undefined] do
        assert_finals(:aes_128_ecb, [encrypt: encrypt], 20, [16, 48], ["", "", ""])
      end
    end

    test "ECB mode with padding :none and whole blocks" do
      for encrypt <- [true, false, :undefined] do
        assert_finals(
          :aes_128_ecb,
          [encrypt: encrypt, padding: :none],
          16,
          [16, 48],
          ["", "", ""]
        )
      end
    end

    test "ECB mode with padding :none raises for a partial block and keeps it" do
      for {encrypt, message} <- [
            {true, ~c"Padding 'none' but unfilled last block"},
            {false, ~c"Can't finalize"},
            {:undefined, ~c"Padding 'none' but unfilled last block"}
          ] do
        error = {:error, message}

        assert_finals(
          :aes_128_ecb,
          [encrypt: encrypt, padding: :none],
          20,
          [16, 48],
          [error, error, ""]
        )
      end
    end

    test "CTR mode goes on where it was, with every padding" do
      for encrypt <- [true, false, :undefined],
          padding <- [:none, :pkcs_padding, :random, :undefined, :zero] do
        assert_finals(
          :aes_128_ctr,
          [encrypt: encrypt, padding: padding],
          20,
          [20, 44],
          ["", "", ""]
        )
      end
    end

    test "state that has taken in no data" do
      for cipher <- [:aes_128_ctr, :aes_128_ecb] do
        state = init_cipher(cipher)

        assert :crypto.crypto_final(state) == ""
      end
    end

    test "raises if the argument is not a state" do
      for term <- build_non_states() do
        assert_final_raises(term)
      end
    end

    test "raises if the argument is the state of a hash" do
      assert_final_raises(:crypto.hash_init(:sha256))
    end
  end

  # The NIF isn't exported, so it's called through :crypto.crypto_get_data/1.
  describe "ng_crypto_get_data_nif/1" do
    # Asserts the data of the state after each step: init, an update with 20 bytes, two finals, an update
    # with 12 bytes and a final. The finals raise for a partial block with padding :none.
    defp assert_data(cipher, encrypt, padding, expected_padding_sizes) do
      state =
        :crypto.crypto_init(cipher, from_hex(@key_128), from_hex(@ctr_iv),
          encrypt: encrypt,
          padding: padding
        )

      steps = [
        fn -> :ok end,
        fn -> :crypto.crypto_update(state, build_data(20)) end,
        fn -> try_final(state) end,
        fn -> try_final(state) end,
        fn -> :crypto.crypto_update(state, build_data(12)) end,
        fn -> try_final(state) end
      ]

      data =
        Enum.map(steps, fn step ->
          step.()
          :crypto.crypto_get_data(state)
        end)

      expected =
        [0, 20, 20, 20, 32, 32]
        |> Enum.zip(expected_padding_sizes)
        |> Enum.map(fn {size, padding_size} ->
          %{
            size: size,
            padding_size: padding_size,
            padding_type: padding,
            encrypt: encrypt != false
          }
        end)

      assert data == expected
    end

    defp assert_get_data_raises(term) do
      error = catch_error(:crypto.crypto_get_data(term))

      assert {:badarg, {~c"api_ng.c", _line}, ~c"Bad State"} = error
    end

    test "ECB mode when encrypting" do
      for encrypt <- [true, :undefined], padding <- [:none, :undefined] do
        assert_data(:aes_128_ecb, encrypt, padding, [-1, -1, 12, 12, 12, 0])
      end
    end

    test "ECB mode when decrypting" do
      for padding <- [:none, :undefined] do
        assert_data(:aes_128_ecb, false, padding, [-1, -1, -1, -1, -1, -1])
      end
    end

    test "CTR mode when encrypting" do
      for encrypt <- [true, :undefined] do
        for padding <- [:none, :random, :undefined, :zero] do
          assert_data(:aes_128_ctr, encrypt, padding, [-1, -1, 0, 0, 0, 0])
        end

        assert_data(:aes_128_ctr, encrypt, :pkcs_padding, [-1, -1, 1, 1, 1, 1])
      end
    end

    test "CTR mode when decrypting" do
      for padding <- [:none, :pkcs_padding, :random, :undefined, :zero] do
        assert_data(:aes_128_ctr, false, padding, [-1, -1, -1, -1, -1, -1])
      end
    end

    test "raises if the argument is not a state" do
      for term <- build_non_states() do
        assert_get_data_raises(term)
      end
    end

    test "raises if the argument is the state of a hash" do
      assert_get_data_raises(:crypto.hash_init(:sha256))
    end
  end

  # The NIF isn't exported, so it's called through :crypto.crypto_init/4. The checks are those of
  # ng_crypto_one_time_nif/5, whose tests cover them in full.
  describe "ng_crypto_init_nif/4" do
    defp assert_init_raises(changes, message, id \\ :badarg) do
      defaults = [
        cipher: :aes_128_ctr,
        key: from_hex(@key_128),
        iv: from_hex(@ctr_iv),
        options: true
      ]

      args = Enum.map(defaults, fn {name, default} -> Keyword.get(changes, name, default) end)
      error = catch_error(apply(:crypto, :crypto_init, args))

      assert {^id, {~c"api_ng.c", _line}, ^message} = error
    end

    test "returns a different reference on each call" do
      state1 = init_cipher(:aes_128_ctr)
      state2 = init_cipher(:aes_128_ctr)

      assert is_reference(state1)
      assert is_reference(state2)
      assert state1 != state2
    end

    test "raises if the cipher is not an atom" do
      for cipher <- ["aes_128_ctr", make_ref(), :crypto.hash_init(:sha256)] do
        assert_init_raises([cipher: cipher], ~c"Expected cipher name atom")

        assert_init_raises(
          [cipher: cipher, key: :abc, iv: :abc, options: :abc],
          ~c"Expected cipher name atom"
        )
      end
    end

    test "raises if the options are wrong" do
      for {options, message} <- [
            {nil, ~c"Options are not a boolean or a proper list"},
            {[:encrypt], ~c"Options must be a property list!"},
            {[encrypt: true, encrypt: true], ~c"'encrypt' option is present more than once!"},
            {[encrypt: :abc], ~c"The 'encrypt' option must be a boolean!"},
            {[padding: :none, padding: :none],
             ~c"The 'padding' option is present more than once!"},
            {[padding: :abc], ~c"Bad 'padding' option value"},
            {[abc: true], ~c"Bad tag in option: abc"}
          ] do
        assert_init_raises([options: options], message)
      end
    end

    test "raises if the key is not iodata" do
      assert_init_raises([key: :abc], ~c"Bad key")
    end

    # :crypto.crypto_init/4 leaves an alias as it is when the key has a wrong size.
    test "raises if the cipher is unknown" do
      for cipher <- [:abc, :aes_ctr] do
        assert_init_raises([cipher: cipher, key: "abc"], ~c"Unknown cipher")
      end
    end

    test "raises if the key has a wrong size" do
      assert_init_raises([key: build_data(24)], ~c"Bad key size")
    end

    test "raises if the IV is :undefined" do
      assert_init_raises(
        [iv: :undefined],
        ~c"Dynamic IV is not supported since OTP 27.0",
        :notsup
      )
    end

    test "raises if the IV of a CTR cipher is not iodata" do
      assert_init_raises([iv: :abc], ~c"Bad iv type")
    end

    test "raises if the IV of a CTR cipher has a wrong size" do
      assert_init_raises([iv: build_data(15)], ~c"Bad iv size")
    end
  end

  # The NIF isn't exported, so it's called through :crypto.crypto_one_time/4 and
  # :crypto.crypto_one_time/5.
  describe "ng_crypto_one_time_nif/5" do
    @encrypted_128 "3ad77bb40d7a3660a89ecaf32466ef97f5d3d58503b9699de785895a96fdbaaf" <>
                     "43b1cd7f598ece23881b00e3ed0306887b0c785e27e8ad3f8223207104725dd4"

    # The cipher, the key, and the plain text encrypted, from NIST SP 800-38A, appendix F.1.
    @ecb_vectors [
      {:aes_128_ecb, @key_128, @encrypted_128},
      {:aes_192_ecb, "8e73b0f7da0e6452c810f32b809079e562f8ead2522c6b7b",
       "bd334f1d6e45f25ff712a214571fa5cc974104846d0ad3ad7734ecb3ecee4eef" <>
         "ef7afd2270e2e60adce0ba2face6444e9a4b41ba738d6c72fb16691603c18e0e"},
      {:aes_256_ecb, "603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4",
       "f3eed1bdb5d2a03c064b5a7e3db181f8591ccb10d410ed26dc5ba74a31362870" <>
         "b6ed21b99ca6f4f9f153e7b1beafed1d23304b7a39f9f3ff067d8d8f9e24ecc7"}
    ]

    # The same from appendix F.5, with the first counter block above.
    @ctr_vectors [
      {:aes_128_ctr, @key_128,
       "874d6191b620e3261bef6864990db6ce9806f66b7970fdff8617187bb9fffdff" <>
         "5ae4df3edbd5d35e5b4f09020db03eab1e031dda2fbe03d1792170a0f3009cee"},
      {:aes_192_ctr, "8e73b0f7da0e6452c810f32b809079e562f8ead2522c6b7b",
       "1abc932417521ca24f2b0459fe7e6e0b090339ec0aa6faefd5ccc2c6f4ce8e94" <>
         "1e36b26bd1ebc670d1bd1d665620abf74f78a7f6d29809585a97daec58c6b050"},
      {:aes_256_ctr, "603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4",
       "601ec313775789a5b7a7f504bbf3d228f443e3ca4d62b59aca84e990cacaf5c5" <>
         "2b0930daa23de94ce87017ba2d84988ddfc9c58db67aada613c2dd08457941a6"}
    ]

    # The hex digits of the first bytes.
    defp take_bytes(hex, size), do: binary_part(hex, 0, 2 * size)

    # Runs the first bytes of the data through AES-128 in ECB mode.
    defp run_128(data, size, options) do
      run_aes(:aes_128_ecb, @key_128, take_bytes(data, size), options)
    end

    defp run_ctr(cipher, key, iv, data, options) do
      cipher
      |> :crypto.crypto_one_time(from_hex(key), from_hex(iv), from_hex(data), options)
      |> Base.encode16(case: :lower)
    end

    # Valid arguments with the given ones in place of some of them.
    defp run_with(changes) do
      defaults = [
        cipher: :aes_128_ecb,
        key: from_hex(@key_128),
        iv: "",
        data: from_hex(@plain),
        options: true
      ]

      args = Enum.map(defaults, fn {name, default} -> Keyword.get(changes, name, default) end)

      apply(:crypto, :crypto_one_time, args)
    end

    defp assert_raises(changes, message, id \\ :badarg) do
      error = catch_error(run_with(changes))

      assert {^id, {~c"api_ng.c", _line}, ^message} = error
    end

    test "ECB mode with the NIST test vectors" do
      for {cipher, key, encrypted} <- @ecb_vectors do
        assert run_aes(cipher, key, @plain, true) == encrypted
        assert run_aes(cipher, key, encrypted, false) == @plain
      end
    end

    test "ECB mode drops a partial last block" do
      for size <- 0..33 do
        whole_size = 16 * div(size, 16)

        assert run_128(@plain, size, true) == take_bytes(@encrypted_128, whole_size)
        assert run_128(@encrypted_128, size, false) == take_bytes(@plain, whole_size)
      end
    end

    test "ECB mode ignores the IV" do
      for iv <- ["abc", :abc] do
        assert run_with(iv: iv) == from_hex(@encrypted_128)
      end
    end

    test "CTR mode with the NIST test vectors" do
      for {cipher, key, encrypted} <- @ctr_vectors do
        assert run_ctr(cipher, key, @ctr_iv, @plain, true) == encrypted
        assert run_ctr(cipher, key, @ctr_iv, encrypted, false) == @plain
      end
    end

    test "CTR mode with data of any size" do
      {_cipher, _key, encrypted} = hd(@ctr_vectors)

      for size <- 0..33 do
        assert run_ctr(:aes_128_ctr, @key_128, @ctr_iv, take_bytes(@plain, size), true) ==
                 take_bytes(encrypted, size)
      end
    end

    test "CTR mode with a lot of data" do
      encrypted =
        run_with(cipher: :aes_128_ctr, iv: from_hex(@ctr_iv), data: build_data(100_000))

      assert hash(:sha256, encrypted) ==
               "5fe40deb99a7d73c0d003fb3d61958ea60469acaf4256643bc11d4d53e098b3b"
    end

    test "CTR mode carries the counter over and wraps it around" do
      for {iv, next} <- [
            {"000000000000000000000000ffffffff", "00000000000000000000000100000000"},
            {"0000000000000000ffffffffffffffff", "00000000000000010000000000000000"},
            {"00000000ffffffffffffffffffffffff", "00000001000000000000000000000000"},
            {"ffffffffffffffffffffffffffffffff", "00000000000000000000000000000000"}
          ] do
        zeros = String.duplicate("00", 32)

        # Zeros give the encrypted counter blocks.
        assert run_ctr(:aes_128_ctr, @key_128, iv, zeros, true) ==
                 run_128(iv <> next, 32, true)
      end
    end

    test "CTR mode gives the same output with every padding" do
      {_cipher, _key, encrypted} = hd(@ctr_vectors)

      for padding <- [:none, :pkcs_padding, :random, :undefined, :zero], size <- [0, 16, 20] do
        plain_part = take_bytes(@plain, size)
        encrypted_part = take_bytes(encrypted, size)

        assert run_ctr(:aes_128_ctr, @key_128, @ctr_iv, plain_part, padding: padding) ==
                 encrypted_part

        assert run_ctr(:aes_128_ctr, @key_128, @ctr_iv, encrypted_part,
                 encrypt: false,
                 padding: padding
               ) == plain_part
      end
    end

    test "CTR mode with an IV cut from a larger binary" do
      {_cipher, _key, encrypted} = hd(@ctr_vectors)
      <<_first, iv::binary-size(16), _last>> = from_hex("ab" <> @ctr_iv <> "cd")

      assert run_with(cipher: :aes_128_ctr, iv: iv) == from_hex(encrypted)
    end

    test "CTR mode with encrypt :undefined" do
      {_cipher, _key, encrypted} = hd(@ctr_vectors)

      assert run_ctr(:aes_128_ctr, @key_128, @ctr_iv, @plain, :undefined) == encrypted
    end

    test "iolists" do
      to_iolist = fn hex ->
        <<byte, part::binary-size(4), rest::binary>> = from_hex(hex)
        [byte, [part | rest]]
      end

      assert run_with(key: to_iolist.(@key_128), data: to_iolist.(@plain)) ==
               from_hex(@encrypted_128)

      {_cipher, _key, encrypted} = hd(@ctr_vectors)

      assert run_with(cipher: :aes_128_ctr, iv: to_iolist.(@ctr_iv)) == from_hex(encrypted)
    end

    test "leaves the key, the IV and the data as they are" do
      key = from_hex(@key_128)
      iv = from_hex(@ctr_iv)
      data = from_hex(@plain)

      for cipher <- [:aes_128_ecb, :aes_128_ctr] do
        :crypto.crypto_one_time(cipher, key, iv, data, true)

        assert key == from_hex(@key_128)
        assert iv == from_hex(@ctr_iv)
        assert data == from_hex(@plain)
      end
    end

    @tag server_only: "the NIF doesn't know the aliases"
    test "aliases" do
      for {cipher, key, encrypted} <- @ecb_vectors do
        assert run_aes(:aes_ecb, key, @plain, true) == encrypted
        assert run_aes(:aes_ecb, key, @plain, true) == run_aes(cipher, key, @plain, true)
      end

      for {_cipher, key, encrypted} <- @ctr_vectors do
        assert run_ctr(:aes_ctr, key, @ctr_iv, @plain, true) == encrypted
      end
    end

    @tag server_only: "the error comes from :crypto.crypto_one_time/5, before it calls the NIF"
    test "raises ArgumentError if the key is not iodata and the cipher is an alias" do
      for key <- [:abc, <<1::1, 0::1, 1::1>>] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not an iodata term"),
                     fn -> run_with(cipher: :aes_ecb, key: key) end
      end
    end

    test "options as a list" do
      for options <- [
            [],
            [encrypt: true],
            [padding: :undefined],
            [padding: :undefined, encrypt: true]
          ] do
        assert run_128(@plain, 20, options) == take_bytes(@encrypted_128, 16)
      end

      assert run_128(@encrypted_128, 20, encrypt: false) == take_bytes(@plain, 16)
    end

    test "padding :none with whole blocks" do
      for size <- [0, 16] do
        assert run_128(@plain, size, padding: :none) == take_bytes(@encrypted_128, size)

        assert run_128(@encrypted_128, size, encrypt: false, padding: :none) ==
                 take_bytes(@plain, size)
      end
    end

    test "raises if a block is partial with padding :none" do
      data = from_hex(take_bytes(@plain, 20))

      assert_raises(
        [data: data, options: [padding: :none]],
        ~c"Padding 'none' but unfilled last block",
        :error
      )

      assert_raises(
        [data: data, options: [encrypt: false, padding: :none]],
        ~c"Can't finalize",
        :error
      )
    end

    # It decrypts, but raises the error of encrypting.
    test "encrypt :undefined" do
      for options <- [:undefined, [encrypt: :undefined]] do
        assert run_128(@encrypted_128, 20, options) == take_bytes(@plain, 16)
      end

      assert_raises(
        [
          data: from_hex(take_bytes(@encrypted_128, 20)),
          options: [encrypt: :undefined, padding: :none]
        ],
        ~c"Padding 'none' but unfilled last block",
        :error
      )
    end

    test "raises if the data is not iodata" do
      for data <- [:abc, <<1::1, 0::1, 1::1>>, [256]] do
        assert_raises([data: data], ~c"expected binary as data")
      end
    end

    test "raises if the options are not a boolean or a proper list" do
      for options <- [nil, 1, [{:encrypt, true} | :abc]] do
        assert_raises([options: options], ~c"Options are not a boolean or a proper list")
      end
    end

    test "raises if an option is wrong" do
      for {options, message} <- [
            {[:encrypt], ~c"Options must be a property list!"},
            {[{:encrypt, :encrypt, :encrypt}], ~c"Options must be a property list!"},
            {[encrypt: true, encrypt: true], ~c"'encrypt' option is present more than once!"},
            {[encrypt: 1], ~c"The 'encrypt' option must be a boolean!"},
            {[padding: :none, padding: :abc],
             ~c"The 'padding' option is present more than once!"},
            {[padding: :abc], ~c"Bad 'padding' option value"},
            {[abc: 1], ~c"Bad tag in option: abc"},
            {[{String.duplicate("ab", 50), 1}],
             ~c"Bad tag in option: <<\"ababababababababababababababababababababa"}
          ] do
        assert_raises([options: options], message)
      end
    end

    test "raises if the key is not iodata" do
      for key <- [:abc, <<1::1, 0::1, 1::1>>] do
        assert_raises([key: key], ~c"Bad key")
      end
    end

    test "raises if the cipher is not an atom" do
      assert_raises([cipher: "aes_128_ecb"], ~c"Cipher id is not an atom")
    end

    # :crypto.crypto_one_time/5 leaves an alias as it is when the key has a wrong size.
    test "raises if the cipher is unknown" do
      for cipher <- [:abc, :toString, :aes_ecb, :aes_cbc] do
        assert_raises([cipher: cipher, key: "abc"], ~c"Unknown cipher")
      end
    end

    test "raises if the key has a wrong size" do
      for {cipher, size} <- [
            aes_128_ecb: 0,
            aes_128_ecb: 24,
            aes_192_ecb: 16,
            aes_256_ecb: 33,
            aes_128_ctr: 15
          ] do
        assert_raises([cipher: cipher, key: build_data(size)], ~c"Bad key size")
      end
    end

    test "raises if the IV is :undefined" do
      assert_raises([iv: :undefined], ~c"Dynamic IV is not supported since OTP 27.0", :notsup)
    end

    test "raises if the IV of a CTR cipher is not iodata" do
      for iv <- [:abc, <<1::1, 0::1, 1::1>>, [256]] do
        assert_raises([cipher: :aes_128_ctr, iv: iv], ~c"Bad iv type")
      end
    end

    test "raises if the IV of a CTR cipher has a wrong size" do
      for size <- [0, 15, 17] do
        assert_raises([cipher: :aes_128_ctr, iv: build_data(size)], ~c"Bad iv size")
      end
    end

    test "raises the first error if two arguments are wrong" do
      assert_raises([data: :abc, options: :abc], ~c"expected binary as data")
      assert_raises([options: :abc, key: :abc], ~c"Options are not a boolean or a proper list")
      assert_raises([key: :abc, cipher: 1], ~c"Bad key")
      assert_raises([cipher: :abc, iv: :undefined], ~c"Unknown cipher")
      assert_raises([key: "abc", iv: :undefined], ~c"Bad key size")
      assert_raises([cipher: :aes_128_ctr, key: "abc", iv: :abc], ~c"Bad key size")

      assert_raises(
        [iv: :undefined, options: [padding: :zero]],
        ~c"Dynamic IV is not supported since OTP 27.0",
        :notsup
      )

      assert_raises(
        [cipher: :aes_128_ctr, iv: :undefined],
        ~c"Dynamic IV is not supported since OTP 27.0",
        :notsup
      )
    end
  end

  # The NIF isn't exported, so it's called through :crypto.crypto_update/2.
  describe "ng_crypto_update_nif/2" do
    # Updates the state with parts of the data of the given sizes, and returns the outputs in hex.
    defp update_parts(state, data, part_sizes) do
      {outputs, ""} =
        Enum.map_reduce(part_sizes, data, fn size, rest ->
          <<part::binary-size(^size), new_rest::binary>> = rest

          output =
            state
            |> :crypto.crypto_update(part)
            |> Base.encode16(case: :lower)

          {output, new_rest}
        end)

      outputs
    end

    defp update_with_part(state, data, offset, size) do
      :crypto.crypto_update(state, binary_part(data, offset, size))
    end

    defp assert_update_raises(state, data, message) do
      error = catch_error(:crypto.crypto_update(state, data))

      assert {:badarg, {~c"api_ng.c", _line}, ^message} = error
    end

    test "parts of uneven size" do
      data = build_data(1_000)
      iv = from_hex(@ctr_iv)

      for {cipher, key_size} <- [
            aes_128_ctr: 16,
            aes_192_ctr: 24,
            aes_256_ctr: 32,
            aes_128_ecb: 16,
            aes_192_ecb: 24,
            aes_256_ecb: 32
          ],
          encrypts <- [true, false] do
        key = build_data(key_size)

        outputs =
          cipher
          |> :crypto.crypto_init(key, iv, encrypts)
          |> update_parts(data, [0, 1, 14, 1, 16, 17, 0, 31, 32, 33, 64, 100, 300, 391])

        expected =
          cipher
          |> :crypto.crypto_one_time(key, iv, data, encrypts)
          |> Base.encode16(case: :lower)

        assert Enum.join(outputs) == expected
      end
    end

    test "ECB mode gives the output of a block once it's full" do
      outputs =
        :aes_128_ecb
        |> init_cipher()
        |> update_parts(from_hex(@plain), [10, 5, 1, 20, 28])

      assert outputs == [
               "",
               "",
               "3ad77bb40d7a3660a89ecaf32466ef97",
               "f5d3d58503b9699de785895a96fdbaaf",
               "43b1cd7f598ece23881b00e3ed0306887b0c785e27e8ad3f8223207104725dd4"
             ]
    end

    test "CTR mode gives the output of each byte" do
      outputs =
        :aes_128_ctr
        |> init_cipher()
        |> update_parts(from_hex(@plain), [10, 5, 1, 20, 28])

      assert outputs == [
               "874d6191b620e3261bef",
               "6864990db6",
               "ce",
               "9806f66b7970fdff8617187bb9fffdff5ae4df3e",
               "dbd5d35e5b4f09020db03eab1e031dda2fbe03d1792170a0f3009cee"
             ]
    end

    test "no data" do
      for cipher <- [:aes_128_ctr, :aes_128_ecb] do
        state = init_cipher(cipher)

        assert :crypto.crypto_update(state, "") == ""
        assert :crypto.crypto_update(state, []) == ""
      end
    end

    test "two states at once" do
      for cipher <- [:aes_128_ctr, :aes_128_ecb] do
        data1 = build_data(60)

        data2 =
          @plain
          |> from_hex()
          |> binary_part(0, 60)

        state1 = init_cipher(cipher)
        state2 = init_cipher(cipher)

        {outputs1, outputs2} =
          [0, 20, 40]
          |> Enum.map(fn offset ->
            {
              update_with_part(state1, data1, offset, 20),
              update_with_part(state2, data2, offset, 20)
            }
          end)
          |> Enum.unzip()

        assert Enum.join(outputs1) == update_with_part(init_cipher(cipher), data1, 0, 60)
        assert Enum.join(outputs2) == update_with_part(init_cipher(cipher), data2, 0, 60)
      end
    end

    test "iolist" do
      <<byte, part::binary-size(4), rest::binary-size(11), _rest::binary>> = from_hex(@plain)
      state = init_cipher(:aes_128_ecb)
      output = :crypto.crypto_update(state, [byte, [part | rest]])

      assert output == from_hex("3ad77bb40d7a3660a89ecaf32466ef97")
    end

    test "leaves the data as it is" do
      for cipher <- [:aes_128_ctr, :aes_128_ecb] do
        state = init_cipher(cipher)
        data = from_hex(@plain)
        :crypto.crypto_update(state, data)

        assert data == from_hex(@plain)
      end
    end

    test "raises if the data is not iodata" do
      for data <- [:abc, <<1::1, 0::1, 1::1>>, [256]] do
        assert_update_raises(init_cipher(:aes_128_ctr), data, ~c"expected binary")
      end
    end

    test "raises if the first argument is not a state" do
      for term <- build_non_states() do
        assert_update_raises(term, "abc", ~c"Bad State")
      end
    end

    test "raises if the first argument is the state of a hash" do
      assert_update_raises(:crypto.hash_init(:sha256), "abc", ~c"Bad State")
    end

    test "raises the error about the data if both arguments are wrong" do
      assert_update_raises(:abc, :abc, ~c"expected binary")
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
