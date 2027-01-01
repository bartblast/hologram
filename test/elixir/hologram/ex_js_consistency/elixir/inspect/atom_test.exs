defmodule Hologram.ExJsConsistency.Elixir.Inspect.AtomTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/inspect/atom_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  describe "inspect/2" do
    test "gives the text" do
      assert Inspect.Atom.inspect(:"a b", %Inspect.Opts{}) == ~s':"a b"'
    end

    test "colors the text" do
      for {term, key, text} <- [
            {:"a b", :atom, ~s':"a b"'},
            {true, :boolean, "true"},
            {false, :boolean, "false"},
            {nil, nil, "nil"}
          ] do
        opts = %Inspect.Opts{syntax_colors: [{key, :red}]}

        result =
          term
          |> Inspect.Atom.inspect(opts)
          |> Inspect.Algebra.format(80)
          |> IO.iodata_to_binary()

        assert result == "\e[31m#{text}\e[0m"
      end
    end

    test "raises FunctionClauseError for options that aren't an %Inspect.Opts{}" do
      args = [~s':"a b"', :atom, []]

      assert_call_refused(
        {Inspect.Atom, :inspect, [:"a b", []]},
        {FunctionClauseError,
         build_function_clause_error_msg("Inspect.Algebra.color_doc/3", args)},
        [{Inspect.Algebra, :color_doc, args}, :caller]
      )
    end

    test "raises FunctionClauseError for a term of another type" do
      for term <- [1 | Map.values(identifier_fixtures())] do
        args = [:literal, term, []]

        assert_call_refused(
          {Inspect.Atom, :inspect, [term, %Inspect.Opts{}]},
          {FunctionClauseError, build_function_clause_error_msg("Macro.inspect_atom/3", args)},
          [{Macro, :inspect_atom, args}, {Inspect.Atom, :inspect, 2}]
        )
      end
    end
  end
end
