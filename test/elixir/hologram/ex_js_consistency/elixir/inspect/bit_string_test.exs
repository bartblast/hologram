defmodule Hologram.ExJsConsistency.Elixir.Inspect.BitStringTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/inspect/bit_string_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  describe "inspect/2" do
    test "gives the document and the options with what is left of the limit" do
      assert {doc, result_opts} =
               Inspect.BitString.inspect(<<1::1, 0::1, 1::1>>, %Inspect.Opts{limit: 10})

      assert format_doc(doc) == "<<5::size(3)>>"
      assert result_opts == %Inspect.Opts{limit: 9}
    end

    test "colors the text" do
      for {term, text} <- [{"abc", ~s'"abc"'}, {"", ~s'""'}] do
        opts = %Inspect.Opts{syntax_colors: [string: :red]}

        result =
          term
          |> Inspect.BitString.inspect(opts)
          |> format_doc()

        assert result == "\e[31m#{text}\e[0m"
      end
    end

    test "colors an empty binary that isn't printed as a string" do
      opts = %Inspect.Opts{binaries: :as_binaries, syntax_colors: [binary: :red]}

      result =
        ""
        |> Inspect.BitString.inspect(opts)
        |> format_doc()

      assert result == "\e[31m<<>>\e[0m"
    end

    test "colors the delimiters and the numbers" do
      opts = %Inspect.Opts{syntax_colors: [binary: :red, number: :blue]}

      {doc, _opts} = Inspect.BitString.inspect(<<255, 5::3>>, opts)

      assert format_doc(doc) ==
               "\e[31m<<\e[0m\e[34m255\e[0m, \e[34m5\e[0m::size(3)\e[31m>>\e[0m"
    end

    test "raises MatchError for a binary and options that aren't an %Inspect.Opts{}" do
      for term <- ["", "a"] do
        assert_call_refused(
          {Inspect.BitString, :inspect, [term, []]},
          {MatchError, build_match_error_msg([])}
        )
      end
    end

    test "raises FunctionClauseError for another bitstring and options that aren't an %Inspect.Opts{}" do
      args = [<<1::1, 0::1, 1::1>>, []]

      assert_call_refused(
        {Inspect.BitString, :inspect, args},
        {FunctionClauseError,
         build_function_clause_error_msg("Inspect.BitString.inspect_bitstring/2", args)},
        [{Inspect.BitString, :inspect_bitstring, args}, :caller]
      )
    end

    test "raises FunctionClauseError for options that are another map with a limit" do
      opts = %{limit: 1}
      args = ["<<", :binary, opts]

      assert_call_refused(
        {Inspect.BitString, :inspect, [<<1::1, 0::1, 1::1>>, opts]},
        {FunctionClauseError,
         build_function_clause_error_msg("Inspect.Algebra.color_doc/3", args)},
        [{Inspect.Algebra, :color_doc, args}, {Inspect.BitString, :inspect_bitstring, 2}]
      )
    end

    test "raises FunctionClauseError with the bits left for an %Inspect.Opts{} without a base" do
      opts = Map.delete(%Inspect.Opts{}, :base)

      assert_call_refused(
        {Inspect.BitString, :inspect, [<<1::1, 0::1, 1::1>>, opts]},
        {FunctionClauseError,
         build_function_clause_error_msg("Inspect.Integer.inspect/2", [5, opts])}
      )
    end

    test "raises ArgumentError for a term of another type" do
      for {limit, function} <- [{0, :byte_size}, {200, :bit_size}],
          term <- [:a | Map.values(identifier_fixtures())] do
        # With a limit of 200 the next frame is Inspect.BitString.each_bit/3, which the client leaves out.
        assert_call_refused(
          {Inspect.BitString, :inspect, [term, %Inspect.Opts{limit: limit}]},
          {ArgumentError, build_argument_error_msg(1, "not a bitstring")},
          [{:erlang, function, [term]}]
        )
      end
    end
  end
end
