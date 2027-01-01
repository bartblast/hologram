defmodule Hologram.ExJsConsistency.Elixir.Inspect.MapTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/inspect/map_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  describe "inspect/2" do
    test "gives the document and the options with what is left of the limit" do
      assert {doc, result_opts} = Inspect.Map.inspect(%{a: 1}, %Inspect.Opts{limit: 10})

      assert format_doc(doc) == "%{a: 1}"
      assert result_opts == %Inspect.Opts{limit: 9}
    end

    test "colors the delimiters, the keys and the values" do
      opts = %Inspect.Opts{syntax_colors: [map: :red, atom: :green, number: :blue]}

      {doc, _opts} = Inspect.Map.inspect(%{a: 1}, opts)

      assert format_doc(doc) ==
               "\e[31m%{\e[0m\e[32ma:\e[0m \e[34m1\e[0m\e[31m}\e[0m"
    end

    test "colors the arrow" do
      opts = %Inspect.Opts{syntax_colors: [map: :red]}

      {doc, _opts} = Inspect.Map.inspect(%{1 => 2}, opts)

      assert format_doc(doc) == "\e[31m%{\e[0m1\e[31m => \e[0m2\e[31m}\e[0m"
    end

    test "raises BadMapError for options that aren't a map" do
      for term <- [%{}, :a], opts <- [nil, []] do
        assert_call_refused(
          {Inspect.Map, :inspect, [term, opts]},
          {BadMapError, build_bad_map_error_msg(opts)},
          [{Inspect.Map, :inspect_as_map, 2}, :caller]
        )
      end
    end

    test "raises KeyError for a map without the custom options" do
      assert_call_refused(
        {Inspect.Map, :inspect, [%{}, %{}]},
        {KeyError, build_key_error_msg(:custom_options, %{})},
        [{Inspect.Map, :inspect_as_map, 2}, :caller]
      )
    end

    test "raises FunctionClauseError for options that are another map with the custom options" do
      opts = %{custom_options: []}

      for {key, text, caller} <- [
            {:a, "%{", {Inspect.Map, :map_container_doc, 4}},
            {1, " => ", {Inspect.Map, :inspect_as_map, 2}}
          ] do
        args = [text, :map, opts]

        assert_call_refused(
          {Inspect.Map, :inspect, [%{key => 1}, opts]},
          {FunctionClauseError,
           build_function_clause_error_msg("Inspect.Algebra.color_doc/3", args)},
          [{Inspect.Algebra, :color_doc, args}, caller]
        )
      end
    end

    test "raises FunctionClauseError for an %Inspect.Opts{} without a limit" do
      opts = Map.delete(%Inspect.Opts{}, :limit)

      for {key, item_fun} <- [
            {:a, {{Inspect.List, :keyword, 2}, :external, []}},
            {2, {{Inspect.Map, :"-inspect_as_map/2-fun-0-", 2}, :local, [" => "]}}
          ] do
        assert_container_fun_call_refused(
          {Inspect.Map, :inspect, [%{key => 1}, opts]},
          item_fun,
          [{key, 1}, opts]
        )
      end
    end

    test "raises BadMapError for a term of another type" do
      for term <- [:a | Map.values(identifier_fixtures())] do
        assert_call_refused(
          {Inspect.Map, :inspect, [term, %Inspect.Opts{}]},
          {BadMapError, build_bad_map_error_msg(term)},
          [{:maps, :to_list, [term]}, {Inspect.Map, :inspect_as_map, 2}]
        )
      end
    end
  end
end
