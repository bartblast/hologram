defmodule Hologram.ExJsConsistency.Erlang.CryptoTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/crypto_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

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
