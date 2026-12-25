defmodule Hologram.ExJsConsistency.Erlang.CryptoTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/crypto_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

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
