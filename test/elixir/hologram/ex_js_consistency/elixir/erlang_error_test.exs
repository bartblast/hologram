defmodule Hologram.ExJsConsistency.Elixir.ErlangErrorTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/erlang_error_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  @apply_hint "If you are using Kernel.apply/3, make sure the module is an atom. "

  defmodule Formatter do
    @spec format_error(any, list) :: any
    def format_error(:my_exit, _stacktrace), do: exit(:my_exit)

    def format_error(:my_list, _stacktrace), do: [1]

    def format_error(:my_raise, _stacktrace), do: raise(ArgumentError, "my error")

    def format_error(:my_throw, _stacktrace), do: throw(:my_throw)

    def format_error(_reason, [{_module, _function, _args, opts} | _rest]) do
      Map.get(opts[:error_info], :fragments, %{})
    end

    @spec my_format(any, list) :: map
    def my_format(reason, [{module, function, args, opts} | rest]) do
      printer = opts[:error_info][:pretty_printer]

      %{1 => printer.({reason, module, function, args, tl(opts), rest})}
    end
  end

  defp normalize(reason, stacktrace \\ []), do: ErlangError.normalize(reason, stacktrace)

  defp normalize_apply(module, function, args) do
    :badarg
    |> normalize([{:erlang, :apply, [module, function, args], []}])
    |> then(fn %ArgumentError{message: message} -> message end)
  end

  defp normalize_with_fragments(reason, fragments, args \\ [:a, :b, :c, :d]) do
    error_info = %{module: Formatter, fragments: fragments}

    normalize(reason, [{:my_module, :my_fun, args, [error_info: error_info]}])
  end

  describe "normalize/2, atom reasons" do
    test ":badarg, without a frame" do
      assert normalize(:badarg) == %ArgumentError{message: "argument error"}
    end

    test ":badarg, with details of args" do
      fragments = %{1 => "one", 2 => :two, 3 => ["th", ?r, "ee"], 4 => "four", 5 => "five"}

      assert normalize_with_fragments(:badarg, fragments) == %ArgumentError{
               message:
                 "errors were found at the given arguments:\n\n  * 1st argument: one\n  * 2nd argument: two\n  * 3rd argument: three\n  * 4th argument: four\n"
             }
    end

    test ":badarg, with details of args and an arity in the frame" do
      assert normalize_with_fragments(:badarg, %{1 => "one", 2 => "two"}, 1) == %ArgumentError{
               message: "errors were found at the given arguments:\n\n  * 1st argument: one\n"
             }
    end

    test ":badarg, with a detail that is not valid UTF-8" do
      assert normalize_with_fragments(:badarg, %{1 => <<255>>}) == %ArgumentError{
               message:
                 "errors were found at the given arguments:\n\n  * 1st argument: " <>
                   <<255>> <> "\n"
             }
    end

    test ":badarg, with a general detail" do
      assert normalize_with_fragments(:badarg, %{general: ["gen", ?é]}) == %ArgumentError{
               message: "errors were found at the given arguments: gené"
             }
    end

    test ":badarg, with a general detail and details of args" do
      assert normalize_with_fragments(:badarg, %{1 => "one", general: "gen"}) == %ArgumentError{
               message: "errors were found at the given arguments:\n\n  * 1st argument: one\n"
             }
    end

    test ":badarg, with a reason of the formatter" do
      assert normalize_with_fragments(:badarg, %{general: "gen", reason: "my reason"}) ==
               %ArgumentError{message: "my reason: gen"}
    end

    test ":badarg, with a reason of the formatter that is not a binary" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'binary': expected a binary but got: :my_reason",
                   fn ->
                     normalize_with_fragments(:badarg, %{general: "gen", reason: :my_reason})
                   end

      assert_error ArgumentError,
                   "construction of binary failed: segment 1 of type 'binary': the size of the value <<1::size(3)>> is not a multiple of the unit for the segment",
                   fn ->
                     normalize_with_fragments(:badarg, %{general: "gen", reason: <<1::3>>})
                   end
    end

    test ":badarg, with a formatter and args that are not a proper list" do
      for args <- [nil, [1 | 2]] do
        assert_error ArgumentError, build_argument_error_msg(1, "not a list"), fn ->
          normalize_with_fragments(:badarg, %{general: "gen"}, args)
        end
      end
    end

    test ":badarg, with no details" do
      expected = %ArgumentError{message: "argument error"}

      assert normalize_with_fragments(:badarg, %{}) == expected
      assert normalize_with_fragments(:badarg, %{general: nil}) == expected
      assert normalize_with_fragments(:badarg, %{reason: "my reason"}) == expected
      assert normalize(:badarg, [{:my_module, :my_fun, 1, [error_info: 1]}]) == expected

      for opts <- [nil, %{}, %{error_info: 1}] do
        assert normalize(:badarg, [{:my_module, :my_fun, 1, opts}]) == expected
      end
    end

    test ":badarith" do
      assert normalize(:badarith) == %ArithmeticError{
               message: "bad argument in arithmetic expression"
             }
    end

    test ":cond_clause" do
      assert normalize(:cond_clause) == %CondClauseError{}
    end

    test ":function_clause, with args in the frame" do
      assert normalize(:function_clause, [{MyModule, :my_fun, [1, 2], []}]) ==
               %FunctionClauseError{module: MyModule, function: :my_fun, arity: 2}
    end

    test ":function_clause, with an arity in the frame" do
      assert normalize(:function_clause, [{MyModule, :my_fun, 3, []}]) ==
               %FunctionClauseError{module: MyModule, function: :my_fun, arity: 3}
    end

    test ":function_clause, without a frame" do
      assert normalize(:function_clause) == %FunctionClauseError{}
    end

    test ":system_limit, with details" do
      assert normalize_with_fragments(:system_limit, %{1 => "one"}) == %SystemLimitError{
               message:
                 "a system limit has been reached due to errors at the given arguments:\n\n  * 1st argument: one\n"
             }
    end

    test ":system_limit, without details" do
      assert normalize(:system_limit) == %SystemLimitError{
               message: "a system limit has been reached"
             }
    end

    test ":undef, with args in the frame" do
      assert normalize(:undef, [{MyModule, :my_fun, [1, 2], []}]) ==
               %UndefinedFunctionError{module: MyModule, function: :my_fun, arity: 2}
    end

    test ":undef, with an arity in the frame" do
      assert normalize(:undef, [{MyModule, :my_fun, 3, []}]) ==
               %UndefinedFunctionError{module: MyModule, function: :my_fun, arity: 3}
    end

    test ":undef, with args in the frame that are not a proper list" do
      assert_error ArgumentError, build_argument_error_msg(1, "not a list"), fn ->
        normalize(:undef, [{MyModule, :my_fun, [1 | 2], []}])
      end
    end

    test ":undef, without a frame" do
      assert normalize(:undef) == %UndefinedFunctionError{}
    end
  end

  describe "normalize/2, :badarg of apply/3" do
    test "a map with the function's name as a key" do
      assert normalize_apply(%{my_key: 1}, :my_key, []) ==
               "you attempted to apply a function named :my_key on a map/struct. #{@apply_hint}If you are using the dot syntax, ensure there are no parentheses after the field name, such as map.my_key"
    end

    test "a map with nil as a key" do
      assert normalize_apply(%{nil => 1}, nil, []) ==
               "you attempted to apply a function named nil on a map/struct. #{@apply_hint}If you are using the dot syntax, ensure there are no parentheses after the field name, such as map."
    end

    test "a map with a function under the function's name" do
      assert normalize_apply(%{my_key: fn -> 1 end}, :my_key, []) ==
               "you attempted to apply a function named :my_key on a map/struct. #{@apply_hint}If you are trying to invoke an anonymous function in a map/struct, add a dot between the function name and the parenthesis: map.my_key.()"
    end

    test "no args" do
      assert normalize_apply(%{my_key: 1}, :my_fun, []) ==
               "you attempted to apply a function named :my_fun on %{my_key: 1}. #{@apply_hint}If you are using the dot syntax, such as module.function(), make sure the left-hand side of the dot is an atom representing a module"
    end

    test "args" do
      assert normalize_apply("abc", :my_fun, [1]) ==
               ~s'you attempted to apply a function on "abc". Modules (the first argument of apply) must always be an atom'
    end

    test "a function name that is not an atom" do
      assert normalize_apply(1, 2, []) ==
               "you attempted to apply a function on 1. Modules (the first argument of apply) must always be an atom"
    end

    test "a module that is an atom" do
      assert normalize_apply(:my_module, :my_fun, 1) == "argument error"
    end

    test "an arity in the frame" do
      assert normalize(:badarg, [{:erlang, :apply, 3, []}]) == %ArgumentError{
               message: "argument error"
             }
    end

    test "args in the frame that are not a proper list" do
      assert normalize(:badarg, [{:erlang, :apply, [1, :f | :x], []}]) == %ArgumentError{
               message: "argument error"
             }
    end
  end

  describe "normalize/2, tuple reasons" do
    test "{:badarg, term}" do
      assert normalize({:badarg, "abc"}) == %ArgumentError{message: ~s'argument error: "abc"'}
    end

    test "{:badarity, {function, args}}" do
      assert normalize({:badarity, {:my_fun, [1, 2]}}) == %BadArityError{
               function: :my_fun,
               args: [1, 2]
             }
    end

    test "{:badarity, term}, not a pair" do
      assert normalize({:badarity, 1}) == %ErlangError{original: {:badarity, 1}}
    end

    test "{:badbool, operator, term}" do
      assert normalize({:badbool, :and, 1}) == %BadBooleanError{operator: :and, term: 1}
    end

    test "{:badfun, term}" do
      assert normalize({:badfun, 1}) == %BadFunctionError{term: 1}
    end

    test "{:badkey, key}, with the map in the frame" do
      map = %{a: 1}

      frames = [
        {Map, :get_and_update!, [map, :b, :my_fun], []},
        {Map, :update!, [map, :b, :my_fun], []},
        {:erlang, :map_get, [:b, map], []},
        {:maps, :get, [:b, map], []},
        {:maps, :update, [:b, 2, map], []}
      ]

      for frame <- frames do
        assert normalize({:badkey, :b}, [frame]) == %KeyError{key: :b, term: map}
      end
    end

    test "{:badkey, key}, without the map in the frame" do
      expected = %KeyError{key: :b, term: nil}

      assert normalize({:badkey, :b}) == expected
      assert normalize({:badkey, :b}, [{:maps, :get, 2, []}]) == expected
      assert normalize({:badkey, :b}, [{:maps, :get, [:b, %{}, 1], []}]) == expected
      assert normalize({:badkey, :b}, [{:maps, :get, [:b | %{}], []}]) == expected

      # Joined with a dot, the names are the same as those of Map.update!/3.
      frame = {:"Elixir", :"Map.update!", [%{}, :b, :my_fun], []}
      assert normalize({:badkey, :b}, [frame]) == expected
    end

    test "{:badkey, key, map}" do
      assert normalize({:badkey, :b, %{a: 1}}) == %KeyError{key: :b, term: %{a: 1}}
    end

    test "{:badkey, key, term}, not a map" do
      assert normalize({:badkey, :b, [1, 2]}) == %KeyError{
               key: :b,
               message:
                 "key :b not found in: [1, 2]\n\nIf you are using the dot syntax, such as map.field, make sure the left-hand side of the dot is a map",
               term: [1, 2]
             }
    end

    test "{:badkey, key, term}, not a map, with more items than inspect/2 shows" do
      assert normalize({:badkey, :b, Enum.to_list(1..300)}).message =~ " 300]\n\n"
    end

    test "{:badmap, term}" do
      assert normalize({:badmap, 1}) == %BadMapError{term: 1}
    end

    test "{:badmatch, term}" do
      assert normalize({:badmatch, 1}) == %MatchError{term: 1}
    end

    # Elixir 1.20 has neither the exception nor the clause.
    test "{:badstruct, struct, term}" do
      expected =
        if Code.ensure_loaded?(BadStructError) do
          struct!(BadStructError, struct: MyStruct, term: 1)
        else
          %ErlangError{original: {:badstruct, MyStruct, 1}}
        end

      assert normalize({:badstruct, MyStruct, 1}) == expected
    end

    test "{:case_clause, term}" do
      assert normalize({:case_clause, 1}) == %CaseClauseError{term: 1}
    end

    test "{:else_clause, term}" do
      assert normalize({:else_clause, 1}) == %WithClauseError{term: 1}
    end

    test "{:try_clause, term}" do
      assert normalize({:try_clause, 1}) == %TryClauseError{term: 1}
    end
  end

  describe "normalize/2, other reasons" do
    test "without details" do
      for reason <- [:my_reason, nil, 1, "abc", {}, {:badarg}, {:badmap, 1, 2}, {"badmap", 1}] do
        assert normalize(reason) == %ErlangError{original: reason, reason: nil}
      end
    end

    test "with details of args" do
      assert normalize_with_fragments(:my_reason, %{1 => "one", reason: "ignored"}) ==
               %ErlangError{original: :my_reason, reason: ":\n\n  * 1st argument: one\n"}
    end

    test "with a general detail" do
      assert normalize_with_fragments({:x, 1}, %{general: "gen"}) == %ErlangError{
               original: {:x, 1},
               reason: ": gen"
             }
    end
  end

  describe "normalize/2, the formatter" do
    test "the module of the frame, when the error_info has none" do
      stacktrace = [{Formatter, :my_fun, [1], [error_info: %{fragments: %{1 => "one"}}]}]

      assert normalize(:my_reason, stacktrace) == %ErlangError{
               original: :my_reason,
               reason: ":\n\n  * 1st argument: one\n"
             }
    end

    test "a module and a function of the first error_info" do
      error_info = %{module: Formatter, function: :my_format}

      stacktrace = [
        {:my_module, :my_fun, [1],
         [line: 2, error_info: error_info, error_info: 1, error_info: 2]},
        {:x, :y, 3, []}
      ]

      assert normalize(:my_reason, stacktrace) == %ErlangError{
               original: :my_reason,
               reason:
                 ":\n\n  * 1st argument: {:my_reason, :my_module, :my_fun, [1], [line: 2], [{:x, :y, 3, []}]}\n"
             }
    end

    test "with options that are not a list" do
      opts = %{error_info: %{module: Formatter}}

      expected_msg =
        build_function_clause_error_msg(
          "Keyword.put/3",
          [opts, :error_info, %{module: Formatter, pretty_printer: &inspect/1}],
          ["def put(keywords, key, value) when -is_list(keywords)- and is_atom(key)"]
        )

      assert_error FunctionClauseError, expected_msg, fn ->
        normalize(:my_reason, [{:my_module, :my_fun, [1], opts}])
      end
    end

    test "with options that are not all pairs" do
      error_info_opt = {:error_info, %{module: Formatter}}

      for {opts, rest} <- [
            {[{:line, 2}, :x, error_info_opt], [:x, error_info_opt]},
            {[error_info_opt, {:line, 2}, :x, {:a, 1}], [:x, {:a, 1}]},
            {[error_info_opt, {:a, 1, 2}], [{:a, 1, 2}]},
            {[error_info_opt, {:line, 2} | :x], :x}
          ] do
        expected_msg =
          build_function_clause_error_msg("Keyword.delete_key/2", [rest, :error_info], [
            "defp delete_key(-[{key, _} | tail]-, key)",
            "defp delete_key(-[{_, _} = pair | tail]-, key)",
            "defp delete_key(-[]-, _key)"
          ])

        assert_error FunctionClauseError, expected_msg, fn ->
          normalize(:my_reason, [{:my_module, :my_fun, [1], opts}])
        end
      end
    end

    test "not defined" do
      stacktrace = [{:my_module, :my_fun, [1], [error_info: %{}]}]

      assert normalize(:my_reason, stacktrace) == %ErlangError{original: :my_reason}
    end

    test "raises" do
      assert normalize_with_fragments(:my_raise, %{}) == %ErlangError{original: :my_raise}
    end

    test "throws" do
      assert catch_throw(normalize_with_fragments(:my_throw, %{})) == :my_throw
    end

    test "exits" do
      assert catch_exit(normalize_with_fragments(:my_exit, %{})) == :my_exit
    end

    test "returns a term that is not a map" do
      assert_error BadMapError, "expected a map, got:\n\n    [1]\n", fn ->
        normalize_with_fragments(:my_list, %{})
      end
    end

    test "returns a term that is not a map, with args that are not a proper list" do
      for args <- [nil, [1 | 2]] do
        assert_error ArgumentError, build_argument_error_msg(1, "not a list"), fn ->
          normalize_with_fragments(:my_list, %{}, args)
        end
      end
    end
  end
end
