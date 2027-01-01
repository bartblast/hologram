defmodule Hologram.ExJsConsistency.Elixir.Inspect.IntegerTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/inspect/integer_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  defp assert_function_clause_error(args) do
    assert_call_refused(
      {Inspect.Integer, :inspect, args},
      {FunctionClauseError, build_function_clause_error_msg("Inspect.Integer.inspect/2", args)}
    )
  end

  describe "inspect/2" do
    test "gives the text" do
      assert Inspect.Integer.inspect(255, %Inspect.Opts{base: :hex}) == "0xFF"
    end

    test "colors the text" do
      result =
        255
        |> Inspect.Integer.inspect(%Inspect.Opts{syntax_colors: [number: :red]})
        |> Inspect.Algebra.format(80)
        |> IO.iodata_to_binary()

      assert result == "\e[31m255\e[0m"
    end

    test "raises FunctionClauseError for options that aren't an %Inspect.Opts{}" do
      assert_function_clause_error([255, []])
    end

    test "raises FunctionClauseError for an %Inspect.Opts{} without its fields" do
      assert_function_clause_error([255, %{__struct__: Inspect.Opts}])
    end

    test "raises ArgumentError for a term of another type" do
      for term <- [:a | Map.values(identifier_fixtures())] do
        assert_call_refused(
          {Inspect.Integer, :inspect, [term, %Inspect.Opts{base: :hex}]},
          {ArgumentError, build_argument_error_msg(1, "not an integer")},
          [{:erlang, :integer_to_binary, [term, 16]}, {Inspect.Integer, :inspect, 2}]
        )
      end
    end
  end
end
