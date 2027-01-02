defmodule Hologram.ExJsConsistency.Elixir.Inspect.ListTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/inspect/list_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  describe "inspect/2" do
    test "gives the document and the options with what is left of the limit" do
      assert {doc, result_opts} = Inspect.List.inspect([1, 2], %Inspect.Opts{limit: 10})

      assert format_doc(doc) == "[1, 2]"
      assert result_opts == %Inspect.Opts{limit: 8}
    end

    test "colors the text" do
      for {term, key, text} <- [{[], :list, "[]"}, {~c"abc", :charlist, ~s'~c"abc"'}] do
        opts = %Inspect.Opts{syntax_colors: [{key, :red}]}

        result =
          term
          |> Inspect.List.inspect(opts)
          |> format_doc()

        assert result == "\e[31m#{text}\e[0m"
      end
    end

    test "colors the delimiters and the items" do
      opts = %Inspect.Opts{syntax_colors: [list: :red, number: :blue]}

      {doc, _opts} = Inspect.List.inspect([1, 2], opts)

      assert format_doc(doc) ==
               "\e[31m[\e[0m\e[34m1\e[0m\e[31m,\e[0m \e[34m2\e[0m\e[31m]\e[0m"
    end

    test "colors the keys of a keyword list" do
      opts = %Inspect.Opts{syntax_colors: [atom: :green]}

      {doc, _opts} = Inspect.List.inspect([a: 1], opts)

      assert format_doc(doc) == "[\e[32ma:\e[0m 1]"
    end

    test "raises for the color of a key before the one of its value" do
      opts = %Inspect.Opts{syntax_colors: [atom: :pink, number: :brown]}

      assert_call_refused(
        {Inspect.List, :inspect, [[a: 1], opts]},
        {ArgumentError, "invalid ANSI sequence specification: :pink"}
      )
    end

    test "warns about char_lists before it raises for the color of the delimiters" do
      opts = %Inspect.Opts{char_lists: :as_lists, syntax_colors: [list: :pink]}

      {_result, diagnostics} =
        Code.with_diagnostics(fn ->
          assert_call_refused(
            {Inspect.List, :inspect, [~c"abc", opts]},
            {ArgumentError, "invalid ANSI sequence specification: :pink"}
          )
        end)

      assert [%{severity: :warning}] = diagnostics
    end

    test "raises MatchError for options that aren't an %Inspect.Opts{}" do
      for term <- [[1], :a] do
        assert_call_refused(
          {Inspect.List, :inspect, [term, []]},
          {MatchError, build_match_error_msg([])}
        )
      end
    end

    test "raises FunctionClauseError for an empty list and options that aren't an %Inspect.Opts{}" do
      args = ["[]", :list, []]

      assert_call_refused(
        {Inspect.List, :inspect, [[], []]},
        {FunctionClauseError,
         build_function_clause_error_msg("Inspect.Algebra.color_doc/3", args)},
        [{Inspect.Algebra, :color_doc, args}, :caller]
      )
    end

    test "raises FunctionClauseError for an %Inspect.Opts{} without a limit" do
      opts = Map.delete(%Inspect.Opts{}, :limit)

      assert_container_fun_call_refused(
        {Inspect.List, :inspect, [[a: 1], opts]},
        {{Inspect.List, :keyword, 2}, :local, []},
        [{:a, 1}, opts]
      )
    end

    test "raises for the color of a key from the function that prints the item" do
      opts_without_colors = fn limit ->
        Map.delete(%Inspect.Opts{limit: limit}, :syntax_colors)
      end

      # The options it gives back apply from the second key on
      inspect_fun = fn _term, _opts -> {"x", opts_without_colors.(10)} end

      args = ["b:", :atom, opts_without_colors.(9)]

      assert_call_refused(
        {Inspect.List, :inspect, [[a: 1, b: 2], %Inspect.Opts{inspect_fun: inspect_fun}]},
        {FunctionClauseError,
         build_function_clause_error_msg("Inspect.Algebra.color_doc/3", args)},
        [{Inspect.Algebra, :color_doc, args}, {Inspect.List, :keyword, 2}]
      )
    end

    test "raises FunctionClauseError for a term of another type" do
      for term <- [:a | Map.values(identifier_fixtures())] do
        args = [term, 4096]

        assert_call_refused(
          {Inspect.List, :inspect, [term, %Inspect.Opts{}]},
          {FunctionClauseError, build_function_clause_error_msg("List.ascii_printable?/2", args)},
          [{List, :ascii_printable?, args}, {Inspect.List, :inspect, 2}]
        )
      end
    end

    test "raises FunctionClauseError for a term of another type when charlists aren't inferred" do
      opts = %Inspect.Opts{charlists: :as_lists}

      for term <- [:a | Map.values(identifier_fixtures())] do
        args = ["[", term, "]", opts, &Inspect.Algebra.to_doc_with_opts/2, [separator: ","]]

        assert_call_refused(
          {Inspect.List, :inspect, [term, opts]},
          {FunctionClauseError,
           build_function_clause_error_msg("Inspect.Algebra.container_doc_with_opts/6", args)},
          [{Inspect.Algebra, :container_doc_with_opts, args}, :caller]
        )
      end
    end
  end
end
