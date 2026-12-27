defmodule Hologram.ExJsConsistency.Erlang.BeamLibTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/beam_lib_test.mjs
  Always update both together.
  """

  # Not async, since the process that keeps the crypto key is shared by the whole VM.
  use Hologram.Test.BasicCase, async: false

  @moduletag :consistency

  setup do
    :beam_lib.clear_crypto_key_fun()
    on_exit(fn -> :beam_lib.clear_crypto_key_fun() end)
  end

  describe "crypto_key_fun_from_file/0" do
    # The function is private. get_crypto_key/1 gives its error as is.
    test "returns error when there's no .erlang.crypt file" do
      assert :beam_lib.get_crypto_key({:debug_info, :des3_cbc, :my_module, ~c"my_file"}) == :error
    end
  end
end
