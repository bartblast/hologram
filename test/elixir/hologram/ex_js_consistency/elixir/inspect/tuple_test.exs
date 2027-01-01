defmodule Hologram.ExJsConsistency.Elixir.Inspect.TupleTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/inspect/tuple_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  describe "inspect/2" do
    test "gives the document and the options with what is left of the limit" do
      assert {doc, result_opts} = Inspect.Tuple.inspect({1, 2}, %Inspect.Opts{limit: 10})

      assert format_doc(doc) == "{1, 2}"
      assert result_opts == %Inspect.Opts{limit: 8}
    end

    test "colors the delimiters and the items" do
      opts = %Inspect.Opts{syntax_colors: [tuple: :red, number: :blue]}

      {doc, _opts} = Inspect.Tuple.inspect({1, 2}, opts)

      assert format_doc(doc) ==
               "\e[31m{\e[0m\e[34m1\e[0m\e[31m,\e[0m \e[34m2\e[0m\e[31m}\e[0m"
    end

    test "raises FunctionClauseError for options that aren't an %Inspect.Opts{}" do
      args = ["{", :tuple, []]

      assert_call_refused(
        {Inspect.Tuple, :inspect, [{1, 2}, []]},
        {FunctionClauseError,
         build_function_clause_error_msg("Inspect.Algebra.color_doc/3", args)},
        [{Inspect.Algebra, :color_doc, args}, {Inspect.Tuple, :inspect, 2}]
      )
    end

    test "raises FunctionClauseError for an %Inspect.Opts{} without a limit" do
      opts = Map.delete(%Inspect.Opts{}, :limit)

      assert_container_fun_call_refused(
        {Inspect.Tuple, :inspect, [{1}, opts]},
        {{Inspect.Algebra, :to_doc_with_opts, 2}, :external, []},
        [1, opts]
      )
    end

    test "raises ArgumentError for a term of another type" do
      for term <- [:a | Map.values(identifier_fixtures())] do
        assert_call_refused(
          {Inspect.Tuple, :inspect, [term, %Inspect.Opts{}]},
          {ArgumentError, build_argument_error_msg(1, "not a tuple")},
          [{:erlang, :tuple_to_list, [term]}, {Inspect.Tuple, :inspect, 2}]
        )
      end
    end
  end
end
