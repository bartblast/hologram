defmodule Hologram.ExJsConsistency.Elixir.KernelTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/kernel_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  describe "inspect/1" do
    test "delegates to inspect/2" do
      assert Kernel.inspect(true) == "true"
    end
  end

  # Also see the consistency tests in test/elixir/hologram/ex_js_consistency/interpreter/inspect_test.exs
  describe "inspect/2" do
    test "follows the options" do
      assert Kernel.inspect(%{b: 2, a: 1}, custom_options: [sort_maps: true]) == "%{a: 1, b: 2}"
    end

    test "colors the text" do
      assert Kernel.inspect({:a, 1}, syntax_colors: [number: :blue, tuple: :red]) ==
               "\e[31m{\e[0m:a\e[31m,\e[0m \e[34m1\e[0m\e[31m}\e[0m"
    end

    test "prints a struct with its implementation" do
      assert Kernel.inspect(10..20, base: :hex) == "0xA..0x14"
    end

    # The server's message goes on with the function's clause
    test "raises FunctionClauseError if the options aren't a list" do
      expected_msg =
        "Kernel.inspect/2"
        |> build_function_clause_error_msg([1, :abc])
        |> Regex.escape()
        |> then(&Regex.compile!("^" <> &1))

      assert_error FunctionClauseError, expected_msg, {Kernel, :inspect, [1, :abc]}
    end
  end
end
