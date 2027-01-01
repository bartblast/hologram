defmodule Hologram.ExJsConsistency.Elixir.Inspect.FloatTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/inspect/float_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  describe "inspect/2" do
    test "gives the text" do
      assert Inspect.Float.inspect(1.0, %Inspect.Opts{}) == "1.0"
    end

    test "colors the text" do
      result =
        1.0
        |> Inspect.Float.inspect(%Inspect.Opts{syntax_colors: [number: :red]})
        |> Inspect.Algebra.format(80)
        |> IO.iodata_to_binary()

      assert result == "\e[31m1.0\e[0m"
    end

    test "raises FunctionClauseError for options that aren't an %Inspect.Opts{}" do
      args = ["1.0", :number, []]

      assert_call_refused(
        {Inspect.Float, :inspect, [1.0, []]},
        {FunctionClauseError,
         build_function_clause_error_msg("Inspect.Algebra.color_doc/3", args)},
        [{Inspect.Algebra, :color_doc, args}, :caller]
      )
    end

    test "raises ArgumentError for a term of another type" do
      for term <- [:a | Map.values(identifier_fixtures())] do
        assert_call_refused(
          {Inspect.Float, :inspect, [term, %Inspect.Opts{}]},
          {ArgumentError, build_argument_error_msg(1, "not a number")},
          [{:erlang, :abs, [term]}, {Inspect.Float, :inspect, 2}]
        )
      end
    end

    test "gives the text of an integer that prints like a whole float" do
      for {value, expected} <- [
            {-1, "-1.0"},
            {9_007_199_254_740_993, "9007199254740993.0"}
          ] do
        result =
          value
          |> wrap_term()
          |> Inspect.Float.inspect(%Inspect.Opts{})

        assert result == expected
      end
    end

    test "raises ArgumentError for any other integer" do
      for term <- [0, 10_000_000_000_000_000] do
        assert_call_refused(
          {Inspect.Float, :inspect, [term, %Inspect.Opts{}]},
          {ArgumentError, build_argument_error_msg(1, "not a float")},
          [{:erlang, :float_to_list, [term, [:short]]}, {Inspect.Float, :inspect, 2}]
        )
      end
    end
  end
end
