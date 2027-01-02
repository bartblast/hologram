defmodule Hologram.ExJsConsistency.Elixir.Inspect.Hologram.QueryTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/inspect/hologram/query_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  alias Hologram.Query

  @moduletag :consistency

  @query %Query{entity: MyApp.Task, take: 255}

  describe "inspect/2" do
    test "gives only the document" do
      result =
        @query
        |> Inspect.Hologram.Query.inspect(%Inspect.Opts{base: :hex})
        |> format_doc()

      assert result == "%Hologram.Query{entity: MyApp.Task, take: 0xFF}"
    end

    test "colors only the values" do
      opts = %Inspect.Opts{syntax_colors: [map: :red, atom: :green, number: :blue]}

      result =
        @query
        |> Inspect.Hologram.Query.inspect(opts)
        |> format_doc()

      assert result ==
               "%Hologram.Query{entity: \e[32mMyApp.Task\e[0m, take: \e[34m255\e[0m}"
    end

    test "raises FunctionClauseError for options without a limit" do
      for opts <- [[], Map.delete(%Inspect.Opts{}, :limit)] do
        assert_container_fun_call_refused(
          {Inspect.Hologram.Query, :inspect, [@query, opts]},
          {{Inspect.Hologram.Query, :field_doc, 2}, :local, []},
          [{:entity, MyApp.Task}, opts]
        )
      end
    end

    test "raises FunctionClauseError for options that are another map with a limit" do
      args = [MyApp.Task, %{limit: 0}]

      assert_call_refused(
        {Inspect.Hologram.Query, :inspect, [@query, %{limit: 1}]},
        {FunctionClauseError,
         build_function_clause_error_msg("Inspect.Algebra.to_doc_with_opts/2", args)}
      )
    end

    test "raises KeyError for a query without one of its fields" do
      partial_query = wrap_term(Map.delete(@query, :trust))

      error =
        assert_raise KeyError, fn ->
          Inspect.Hologram.Query.inspect(partial_query, %Inspect.Opts{})
        end

      # The message is made of these, with the map's keys in an order that isn't specified.
      assert error.key == :trust
      assert error.term == partial_query
    end
  end
end
