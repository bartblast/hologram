defmodule Hologram.ExJsConsistency.Erlang.ElixirErlPassTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/elixir_erl_pass_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  import ExUnit.CaptureIO

  @moduletag :consistency

  # The server warns about the notation on a module or a map, which the client doesn't.
  defp without_warning(fun) do
    {result, _output} = with_io(:stderr, fun)

    result
  end

  describe "no_parens_remote/2" do
    test "calls the function of a module" do
      assert without_warning(fn -> :elixir_erl_pass.no_parens_remote(:math, :pi) end) ==
               {:ok, :math.pi()}
    end

    test "raises UndefinedFunctionError if the module doesn't have the function" do
      assert_error UndefinedFunctionError,
                   "function :math.my_fun/0 is undefined or private",
                   fn ->
                     without_warning(fn ->
                       :elixir_erl_pass.no_parens_remote(:math, :my_fun)
                     end)
                   end
    end

    test "map" do
      assert :elixir_erl_pass.no_parens_remote(%{a: 1}, :my_fun) ==
               {:error, {:badkey, :my_fun, %{a: 1}}}
    end

    test "nil" do
      assert :elixir_erl_pass.no_parens_remote(nil, :my_fun) == {:error, {:badmap, nil}}
    end

    test "true" do
      assert :elixir_erl_pass.no_parens_remote(true, :my_fun) == {:error, {:badmap, true}}
    end

    test "false" do
      assert :elixir_erl_pass.no_parens_remote(false, :my_fun) == {:error, {:badmap, false}}
    end

    test "term that is neither an atom nor a map" do
      assert :elixir_erl_pass.no_parens_remote(1, :my_fun) == {:error, {:badmap, 1}}
    end
  end

  test "parens_map_field/2" do
    assert without_warning(fn -> :elixir_erl_pass.parens_map_field(:a, 1) end) == 1
  end
end
