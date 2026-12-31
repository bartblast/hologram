defmodule Hologram.ExJsConsistency.InterpreterTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related unit JavaScript or Elixir feature test.
  Always update both together.
  """
  use Hologram.Test.BasicCase, async: true, group: :default_inspect_fun
  import ExUnit.CaptureIO

  alias Hologram.Query
  alias Hologram.Test.Fixtures.Entity.Module5, as: EntityModule5
  alias Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module1
  alias Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module2
  alias Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module3
  alias Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module4
  alias Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module5
  alias Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module6

  @moduletag :consistency

  @env %Macro.Env{
    aliases: [{:"Elixir.Module1", Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module1}]
  }

  # These versions print a charlist in another way: they raise when the list has other items than code
  # points, also past the printable limit, or when :as_charlists gets a negative or float printable
  # limit, and they count an interpolation opener as one character.
  @skip_with_older_charlists System.version() in ~w(1.19.0 1.19.1 1.19.2 1.19.3 1.19.4 1.19.5 1.20.0 1.20.1 1.20.2 1.20.3)

  @as_char_lists_warning "the :char_lists inspect option and its :as_char_lists value are deprecated, use the :charlists option and its :as_charlists value instead"

  @char_lists_warning "the :char_lists inspect option is deprecated, use :charlists instead"

  # The order of a map's atom keys on the server depends on the VM.
  @sorted_maps [custom_options: [sort_maps: true]]

  # A query with a filter on a list of integers and a take.
  @filtered_query %Query{entity: MyApp.Task, filter: [{:priority, :in, [255]}], take: 20}

  # Gives the text of the term and the text of each char_lists warning. Other tests can write to the
  # same device in the meantime.
  defp inspect_with_char_lists(term, char_lists, opts \\ []) do
    {text, output} =
      with_io(:stderr, fn -> Kernel.inspect(term, [char_lists: wrap_term(char_lists)] ++ opts) end)

    warnings =
      ~r/the :char_lists inspect option .*/
      |> Regex.scan(output)
      |> List.flatten()

    {text, warnings}
  end

  # The client gives an Inspect.Error no stacktrace unless client stacktraces are on, and the short form
  # that is printed without one has another indentation.
  defp inspect_without_stacktrace(term, opts) do
    text = Kernel.inspect(term, opts)

    Regex.replace(
      ~r/(#Inspect\.Error<\n)(.*?)\n\n  Stacktrace:\n\n.*?\n>/s,
      text,
      "\\1  \\2\n>"
    )
  end

  defp inspect_marking_atoms(term, _opts) when is_atom(term), do: "<#{term}>"

  defp inspect_marking_atoms(term, opts), do: Inspect.inspect(term, opts)

  defp inspect_marking_integers(term, _opts) when is_integer(term), do: "<#{term}>"

  defp inspect_marking_integers(term, opts), do: Inspect.inspect(term, opts)

  # The call is put in a list, so that it isn't a tail call.
  @char_lists_line __ENV__.line + 2
  defp inspect_with_char_lists_from_caller do
    [Kernel.inspect(~c"abc", char_lists: wrap_term(:as_lists))]
  end

  @spec my_local_fun(integer, integer) :: integer
  def my_local_fun(x, y) do
    x + y * x
  end

  # IMPORTANT!
  # Keep consistent with feature tests in test/features/test/function_calls/anonymous_function_test.exs
  # TODO: reimplement to be consistent with feature tests in test/features/test/function_calls/anonymous_function_test.exs
  describe "call anonymous function" do
    test "arity is invalid, called with no args" do
      fun =
        wrap_term(fn
          1 -> :expr_1
          2 -> :expr_2
        end)

      expected_msg = build_bad_arity_error_msg(fun, [])

      assert_error BadArityError, expected_msg, fn -> fun.() end
    end

    test "arity is invalid, called with a single arg" do
      fun =
        wrap_term(fn
          1, 2 -> :expr_1
          3, 4 -> :expr_2
        end)

      expected_msg = build_bad_arity_error_msg(fun, [9])

      assert_error BadArityError, expected_msg, fn -> fun.(9) end
    end

    test "arity is invalid, called with multiple args" do
      fun =
        wrap_term(fn
          1 -> :expr_1
          2 -> :expr_2
        end)

      expected_msg = build_bad_arity_error_msg(fun, [9, 8])

      assert_error BadArityError, expected_msg, fn -> fun.(9, 8) end
    end

    # credo:disable-for-lines:15 Credo.Check.Readability.MaxLineLength
    # TODO: fix the failing test (except the error message inconsistency):
    # TODO: client error message for this case is inconsistent with server error message
    # test "no matching clause" do
    #   fun = fn
    #     1 -> :expr_1
    #     2 -> :expr_2
    #   end

    #   assert_error FunctionClauseError,
    #                build_function_clause_error_msg(
    #                  ~s(anonymous fn/1 in Hologram.ExJsConsistency.InterpreterTest."test call anonymous function arity is valid, but args don't match the pattern in any of the clauses"/1),
    #                  [9]
    #                ),
    #                fn -> fun.(9) end
    # end
  end

  # IMPORTANT!
  # Keep consistent with feature tests in test/features/test/function_calls/function_capture_test.exs
  # TODO: implement
  # describe "call function capture"

  # IMPORTANT!
  # Keep consistent with feature tests in:
  # * test/features/test/function_calls/local_function_test.exs
  # * test/features/test/function_calls/remote_function_test.exs
  # TODO: split into "call local function" and "call remote function"
  # TODO: reimplement to be consistent with aforementioned feature tests
  describe "call named function" do
    test "remote private function call" do
      expected_msg =
        build_undefined_function_error_msg({Module1, :my_private_fun, 2}, [
          {:my_public_fun, 1},
          {:my_public_fun, 2}
        ])

      assert_error UndefinedFunctionError,
                   expected_msg,
                   fn ->
                     # Code.eval_string/3 used here, because this code wouldn't compile.
                     Code.eval_string("Module1.my_private_fun(1, 2)", [], @env)
                   end
    end

    test "module is available, but function is undefined" do
      expected_msg = build_undefined_function_error_msg({Module1, :undefined_function, 2})

      assert_error UndefinedFunctionError,
                   expected_msg,
                   fn ->
                     # Code.eval_string/3 used here, because this code wouldn't compile.
                     Code.eval_string("Module1.undefined_function(1, 2)", [], @env)
                   end
    end

    test "module is not available" do
      expected_msg = build_undefined_function_error_msg({MyModule, :my_fun, 2}, [], false)

      assert_error UndefinedFunctionError,
                   expected_msg,
                   fn ->
                     # Code.eval_string/3 used here, because this code wouldn't compile.
                     Code.eval_string("MyModule.my_fun(1, 2)", [], @env)
                   end
    end

    test "function with the same name and different arity is defined" do
      expected_msg =
        build_undefined_function_error_msg({Module1, :my_public_fun, 3}, [
          {:my_public_fun, 1},
          {:my_public_fun, 2}
        ])

      assert_error UndefinedFunctionError,
                   expected_msg,
                   fn ->
                     # Code.eval_string/3 used here, because this code wouldn't compile.
                     Code.eval_string("Module1.my_public_fun(1, 2, 3)", [], @env)
                   end
    end

    test "function arity is correct, but args don't match the pattern" do
      expected_msg =
        build_function_clause_error_msg(
          "Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module1.my_public_fun/2",
          [1, 3],
          ["def my_public_fun(x, -2-)"]
        )

      assert_error FunctionClauseError, expected_msg, fn ->
        Code.eval_string("Module1.my_public_fun(1, 3)", [], @env)
      end
    end
  end

  describe "case" do
    test "bitstring pattern with a repeated variable that gets different values" do
      value = wrap_term(<<1, 2>>)

      result =
        case value do
          <<y, y>> -> {:matched, y}
          _fallback -> :no_match
        end

      assert result == :no_match
    end

    test "bitstring pattern with a repeated variable that gets the same value" do
      value = wrap_term(<<1, 1>>)

      result =
        case value do
          <<y, y>> -> {:matched, y}
          _fallback -> :no_match
        end

      assert result == {:matched, 1}
    end

    test "bitstring pattern with a repeated float variable that gets different values" do
      value = wrap_term(<<1.0::float-size(32), 2.0::float-size(32)>>)

      result =
        case value do
          <<y::float-size(32), y::float-size(32)>> -> {:matched, y}
          _fallback -> :no_match
        end

      assert result == :no_match
    end
  end

  # IMPORTANT!
  # Keep consistent with feature tests in test/features/test/guards_test.exs
  # Failing guards of with, try and comprehensions are covered in with_test.exs, try_test.exs
  # and comprehension_test.exs in test/features/test/control_flow.
  describe "guards" do
    test "function moves on to the next clause when a guard raises" do
      arg = wrap_term([])

      assert Module2.raising_guard(arg) == :second
    end

    test "function moves on to the next guard of a clause when a guard raises" do
      arg = wrap_term([])

      assert Module2.raising_guard_with_next_guard(arg) == :first
    end

    test "raises FunctionClauseError if a guard raises and no other clause matches" do
      expected_msg =
        build_function_clause_error_msg(
          "Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module2.raising_guard_without_next_clause/1",
          [[]],
          ["def raising_guard_without_next_clause(x) when -hd(x) === 1-"]
        )

      arg = wrap_term([])

      assert_error FunctionClauseError, expected_msg, fn ->
        Module2.raising_guard_without_next_clause(arg)
      end
    end

    test "function moves on to the next clause when the left side of or in a guard is not a boolean" do
      arg = wrap_term(nil)

      assert Module2.non_boolean_left_side_of_or(arg) == :second
    end

    test "function moves on to the next clause when the left side of and in a guard is not a boolean" do
      arg = wrap_term(nil)

      assert Module2.non_boolean_left_side_of_and(arg) == :second
    end

    test "a raise on the left side of or fails the whole guard" do
      arg = wrap_term([])

      assert Module2.raising_left_side_of_or(arg) == :second
    end

    test "function moves on to the next clause when a guard reads a field of nil" do
      arg = wrap_term(nil)

      assert Module2.field_in_guard(arg) == :second
    end

    test "function moves on to the next clause when a guard reads a field of a module that has such a function" do
      arg = wrap_term(Module2)

      assert Module2.field_in_guard(arg) == :second
    end

    test "function moves on to the next clause when a guard reads a field the map doesn't have" do
      arg = wrap_term(%{})

      assert Module2.field_in_guard(arg) == :second
    end

    test "anonymous function moves on to the next clause when a guard raises" do
      fun = fn
        x when hd(x) === 1 -> :first
        _x -> :second
      end

      arg = wrap_term([])

      assert fun.(arg) == :second
    end

    test "case moves on to the next clause when a guard raises" do
      result =
        case wrap_term([]) do
          x when hd(x) === 1 -> :first
          _x -> :second
        end

      assert result == :second
    end
  end

  describe "inspect" do
    test "anonymous function, non-capture" do
      anon_fun = fn x, y -> x + y * x end
      info = Function.info(anon_fun)

      expected =
        "#Function<#{info[:new_index]}.#{info[:uniq]}/2 in " <>
          ~s(Hologram.ExJsConsistency.InterpreterTest."test inspect anonymous function, non-capture"/1>)

      assert Kernel.inspect(anon_fun, []) == expected
    end

    # Case not possible on the server - every fun there is defined inside a function definition.
    # test "anonymous function, non-capture, defined outside of a function definition"

    test "anonymous function, local function capture" do
      info = Function.info(&my_local_fun/2)

      expected =
        "#Function<#{info[:new_index]}.#{info[:uniq]}/2 in " <>
          "Hologram.ExJsConsistency.InterpreterTest.my_local_fun>"

      assert Kernel.inspect(&my_local_fun/2, []) == expected
    end

    test "anonymous function, remote function capture" do
      assert Kernel.inspect(&DateTime.now/2) == "&DateTime.now/2"
    end

    test "anonymous function, remote function capture, Erlang module" do
      assert Kernel.inspect(&:lists.map/2, []) == "&:lists.map/2"
    end

    test "anonymous function, remote function capture, Erlang module whose name needs quoting" do
      capture = Function.capture(:"a-b", :c, 1)

      assert Kernel.inspect(capture, []) == ~s(&:"a-b".c/1)
    end

    test "anonymous function, remote function capture, Elixir module that isn't an alias" do
      capture = Function.capture(:"Elixir.a-b", :c, 1)

      assert Kernel.inspect(capture, []) == ~s(&:"Elixir.a-b".c/1)
    end

    test "anonymous function, remote function capture, function whose name needs quoting" do
      capture = Function.capture(MyModule, :"foo bar", 1)

      assert Kernel.inspect(capture, []) == ~s(&MyModule."foo bar"/1)
    end

    test "anonymous function, remote function capture, operator" do
      assert Kernel.inspect(&Kernel.+/2, []) == "&:erlang.+/2"
    end

    test "atom, true" do
      assert Kernel.inspect(true, []) == "true"
    end

    test "atom, false" do
      assert Kernel.inspect(false, []) == "false"
    end

    test "atom, nil" do
      assert Kernel.inspect(nil, []) == "nil"
    end

    test "atom, module alias" do
      assert Kernel.inspect(Aaa.Bbb, []) == "Aaa.Bbb"
    end

    test "atom, module alias naming Elixir itself" do
      assert Kernel.inspect(Elixir.Elixir.Aaa, []) == "Elixir.Elixir.Aaa"
    end

    test "atom, non-boolean and non-nil" do
      assert Kernel.inspect(:abc, []) == ":abc"
    end

    test "atom, name that isn't a valid identifier" do
      assert Kernel.inspect(:"aaa bbb", []) == ~s':"aaa bbb"'
    end

    test "atom, operator" do
      assert Kernel.inspect(:<>, []) == ":<>"
    end

    test "bitstring, text, empty" do
      assert Kernel.inspect("", []) == ~s'""'
    end

    test "bitstring, text, ASCII" do
      assert Kernel.inspect("abc", []) == ~s'"abc"'
    end

    test "bitstring, text, Unicode" do
      assert Kernel.inspect("全息图", []) == ~s'"全息图"'
    end

    test "bitstring, text, characters shown as escape sequences" do
      assert Kernel.inspect("\a\b\t\n\v\f\r\e\d", []) == ~S'"\a\b\t\n\v\f\r\e\d"'
    end

    test "bitstring, text, quote and backslash" do
      assert Kernel.inspect("\"\\", []) == ~S'"\"\\"'
    end

    test "bitstring, text, invisible characters shown as unicode escapes" do
      assert Kernel.inspect("\u00A0\u200B\uFEFF", []) == ~S'"\u00A0\u200B\uFEFF"'
    end

    test "bitstring, text, an interpolation opener is escaped" do
      assert Kernel.inspect("\#{", []) == ~S'"\#{"'
    end

    test "bitstring, text, a hash that doesn't open an interpolation is not escaped" do
      assert Kernel.inspect("a#b", []) == ~s'"a#b"'
    end

    test "bitstring, text, non-printable" do
      assert Kernel.inspect("a\x01b") == "<<97, 1, 98>>"
    end

    # TODO: bitstring / bytes (see client-side Interpreter.inspect() tests)

    test "float, integer-representable" do
      assert Kernel.inspect(123.0, []) == "123.0"
    end

    test "float, not integer-representable" do
      assert Kernel.inspect(123.45, []) == "123.45"
    end

    test "float, whole float below 1.0e16" do
      assert Kernel.inspect(1.0e15, []) == "1000000000000000.0"
    end

    test "float, large float" do
      assert Kernel.inspect(1.0e16, []) == "1.0e16"
    end

    test "float, very large float" do
      assert Kernel.inspect(1.5e300, []) == "1.5e300"
    end

    test "float, small float" do
      assert Kernel.inspect(1.0e-7, []) == "1.0e-7"
    end

    test "float, negative zero" do
      assert Kernel.inspect(-0.0, []) == "-0.0"
    end

    test "integer" do
      assert Kernel.inspect(123, []) == "123"
    end

    test "list, empty" do
      assert Kernel.inspect([], []) == "[]"
    end

    test "list, proper" do
      assert Kernel.inspect([1, 2, 3], []) == "[1, 2, 3]"
    end

    test "list, improper" do
      assert Kernel.inspect([1, 2 | 3], []) == "[1, 2 | 3]"
    end

    test "list, charlist, printable characters" do
      assert Kernel.inspect([97, 98, 99], []) == ~s'~c"abc"'
    end

    test "list, charlist, characters shown as escape sequences" do
      assert Kernel.inspect([7, 8, 9, 10, 11, 12, 13, 27], []) == ~S'~c"\a\b\t\n\v\f\r\e"'
    end

    test "list, charlist, quote and backslash" do
      assert Kernel.inspect([34, 92], []) == ~S'~c"\"\\"'
    end

    test "list, charlist, an interpolation opener is escaped" do
      assert Kernel.inspect([35, 123], []) == ~S'~c"\#{"'
    end

    test "list, charlist, a hash that doesn't open an interpolation is not escaped" do
      assert Kernel.inspect([97, 35, 98], []) == ~S'~c"a#b"'
    end

    test "list, charlist, a non-printable character keeps the list form" do
      assert Kernel.inspect([104, 105, 0], []) == "[104, 105, 0]"
    end

    test "list, charlist, a codepoint above ASCII keeps the list form" do
      assert Kernel.inspect([104, 105, 233], []) == "[104, 105, 233]"
    end

    test "list, charlist, an improper list keeps the list form" do
      assert Kernel.inspect([104 | 105], []) == "[104 | 105]"
    end

    test "list, keyword list, single item" do
      assert Kernel.inspect([a: 1], []) == "[a: 1]"
    end

    test "list, keyword list, multiple items" do
      assert Kernel.inspect([a: 1, b: 2], []) == "[a: 1, b: 2]"
    end

    test "list, keyword list, nil key" do
      assert Kernel.inspect([nil: 1], []) == "[nil: 1]"
    end

    test "list, keyword list, true key" do
      assert Kernel.inspect([true: 1], []) == "[true: 1]"
    end

    test "list, keyword list, false key" do
      assert Kernel.inspect([false: 1], []) == "[false: 1]"
    end

    test "list, keyword list, alias key" do
      assert Kernel.inspect([{:a, 1}, {Aaa.Bbb, 2}], []) == "[{:a, 1}, {Aaa.Bbb, 2}]"
    end

    test "list, keyword list, capitalized key that isn't an alias" do
      assert Kernel.inspect([Aaa: 1], []) == "[Aaa: 1]"
    end

    test "list, keyword list, key that isn't a valid identifier" do
      assert Kernel.inspect(["aaa bbb": 1], []) == ~s'["aaa bbb": 1]'
    end

    test "map, empty" do
      assert Kernel.inspect(%{}, []) == "%{}"
    end

    test "map, with atom keys" do
      assert Kernel.inspect(%{a: 1, b: "xyz"}, []) in [
               ~s'%{a: 1, b: "xyz"}',
               ~s'%{b: "xyz", a: 1}'
             ]
    end

    test "map, with an alias key" do
      assert Kernel.inspect(%{Aaa.Bbb => 1}, []) == "%{Aaa.Bbb => 1}"
    end

    test "map, with a key that isn't a valid identifier" do
      assert Kernel.inspect(%{"aaa bbb": 1}, []) == ~s'%{"aaa bbb": 1}'
    end

    test "map, with non-atom keys" do
      assert Kernel.inspect(%{9 => "xyz", "abc" => 2.3}, []) == ~s'%{9 => "xyz", "abc" => 2.3}'
    end

    # TODO: maps / sort_maps opt (see client-side Interpreter.inspect() tests)

    test "map, range, step == 1" do
      assert Kernel.inspect(123..234, []) == "123..234"
    end

    test "map, range, step == 1, first == last" do
      assert Kernel.inspect(1..1, []) == "1..1"
    end

    test "map, range, step == 1, first > last" do
      assert Kernel.inspect(10..1//1, []) == "10..1//1"
    end

    test "map, range, step > 1" do
      assert Kernel.inspect(123..234//345, []) == "123..234//345"
    end

    test "map, range, step == -1, first > last" do
      assert Kernel.inspect(10..1//-1, []) == "10..1//-1"
    end

    test "map, range, step == -1, first < last" do
      assert Kernel.inspect(1..10//-1, []) == "1..10//-1"
    end

    test "map, range, step < -1" do
      assert Kernel.inspect(10..1//-2, []) == "10..1//-2"
    end

    test "map, range, missing key" do
      term = Map.delete(1..10, :step)

      assert Kernel.inspect(term, custom_options: [sort_maps: true]) ==
               "%{__struct__: Range, first: 1, last: 10}"
    end

    test "map, range, extra key" do
      term = Map.put(1..10, :extra, 2)

      assert Kernel.inspect(term, custom_options: [sort_maps: true]) ==
               "%{__struct__: Range, extra: 2, first: 1, last: 10, step: 1}"
    end

    test "map, query, only the entity" do
      assert Kernel.inspect(%Query{entity: MyApp.Task}, []) ==
               "%Hologram.Query{entity: MyApp.Task}"
    end

    test "map, query, every field set" do
      term = %Query{
        cardinality: :count,
        entity: MyApp.Task,
        filter: [{:priority, :in, [255]}],
        include: %{comments: nil},
        skip: 10,
        sort: [title: :asc],
        source: :my_source,
        take: 20,
        trust: true
      }

      assert Kernel.inspect(term, []) ==
               "%Hologram.Query{cardinality: :count, entity: MyApp.Task, filter: [{:priority, :in, [255]}], include: %{comments: nil}, skip: 10, sort: [title: :asc], source: :my_source, take: 20, trust: true}"
    end

    test "map, query, skip 0" do
      assert Kernel.inspect(%Query{entity: MyApp.Task, skip: 0}, []) ==
               "%Hologram.Query{entity: MyApp.Task, skip: 0}"
    end

    test "map, query, nested query in include" do
      term = %Query{
        entity: MyApp.Task,
        include: %{comments: %Query{entity: MyApp.Comment, take: 3}}
      }

      assert Kernel.inspect(term, []) ==
               "%Hologram.Query{entity: MyApp.Task, include: %{comments: %Hologram.Query{entity: MyApp.Comment, take: 3}}}"
    end

    test "map, query, nil in include" do
      assert Kernel.inspect(%Query{entity: MyApp.Task, include: %{project: nil}}, []) ==
               "%Hologram.Query{entity: MyApp.Task, include: %{project: nil}}"
    end

    test "map, query, missing key" do
      term = Map.delete(%Query{entity: MyApp.Task}, :trust)

      assert Kernel.inspect(term, custom_options: [sort_maps: true]) ==
               "%{__struct__: Hologram.Query, cardinality: :set, entity: MyApp.Task, filter: [], include: %{}, skip: nil, sort: [], source: nil, take: nil}"
    end

    test "map, query, extra key" do
      term = Map.put(%Query{entity: MyApp.Task}, :extra, 1)

      assert Kernel.inspect(term, custom_options: [sort_maps: true]) ==
               "%{__struct__: Hologram.Query, cardinality: :set, entity: MyApp.Task, extra: 1, filter: [], include: %{}, skip: nil, sort: [], source: nil, take: nil, trust: false}"
    end

    test "map, struct with an implementation" do
      assert Kernel.inspect(%Module4{value: {1, "a"}}, []) == ~s'#Module4<{1, "a"}>'
    end

    test "map, struct without an implementation, prints the fields in the order of defstruct" do
      assert Kernel.inspect(%Module3{b: 1}, []) ==
               "%Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module3{b: 1, a: 2}"
    end

    test "map, exception" do
      assert Kernel.inspect(%RuntimeError{message: "abc"}, []) ==
               ~s'%RuntimeError{message: "abc"}'
    end

    test "map, struct, missing key" do
      term = Map.delete(%Module3{}, :b)

      assert Kernel.inspect(term, @sorted_maps) ==
               "%{__struct__: Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module3, a: 2}"
    end

    test "map, struct, extra key" do
      term = Map.put(%Module3{b: 1}, :c, 3)

      assert Kernel.inspect(term, @sorted_maps) ==
               "%{__struct__: Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module3, a: 2, b: 1, c: 3}"
    end

    test "map, struct of an unknown type" do
      assert Kernel.inspect(%{__struct__: MyApp.Unknown, a: 1}, @sorted_maps) ==
               "%{__struct__: MyApp.Unknown, a: 1}"
    end

    test "map, structs in other terms" do
      struct = %Module4{value: 1}
      term = [struct, {struct}, %{a: struct}, %{struct => struct}, [b: struct], [2 | struct]]

      assert Kernel.inspect(term, []) ==
               "[#Module4<1>, {#Module4<1>}, %{a: #Module4<1>}, %{#Module4<1> => #Module4<1>}, [b: #Module4<1>], [2 | #Module4<1>]]"
    end

    test "map, structs in structs" do
      term = %Module3{b: %Module4{value: %Module3{b: 1..2}}, a: [%Module4{}]}

      assert Kernel.inspect(term, []) ==
               "%Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module3{b: #Module4<%Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module3{b: 1..2, a: 2}>, a: [#Module4<nil>]}"
    end

    test "map, struct in a query" do
      term = %Query{entity: MyApp.Task, filter: [{:due_on, :>, ~D[2026-01-02]}]}

      assert Kernel.inspect(term, []) ==
               "%Hologram.Query{entity: MyApp.Task, filter: [{:due_on, :>, ~D[2026-01-02]}]}"
    end

    test "map, entity" do
      term = %EntityModule5{a_id: "a1", id: "e1", server_created_seq: 1, server_updated_seq: 2}

      assert Kernel.inspect(term, []) ==
               ~s'%Hologram.Test.Fixtures.Entity.Module5{__meta__: #Hologram.Entity.Metadata<>, a: %Hologram.Entity.NotIncluded{__meta__: %{field: :a}}, a_id: "a1", b: %Hologram.Entity.NotIncluded{__meta__: %{field: :b}}, b_id: nil, created_at: nil, id: "e1", server_created_at: nil, server_created_seq: 1, server_updated_at: nil, server_updated_seq: 2, updated_at: nil}'
    end

    test "map, struct whose implementation gives changed options, which what comes next follows" do
      changing = %Module5{result: :hex}

      for {term, expected} <- [
            {[10, changing, 10], "[10, hex, 0xA]"},
            {{changing, [1000]}, "{hex, [0x3E8]}"},
            {[a: changing, b: 10], "[a: hex, b: 0xA]"},
            {%{changing => 10}, "%{hex => 0xA}"},
            {[[changing], 10], "[[hex], 0xA]"},
            {[%Module4{value: changing}, 10], "[#Module4<hex>, 0xA]"},
            {[%Query{entity: changing, take: 10}, 10],
             "[%Hologram.Query{entity: hex, take: 10}, 10]"}
          ] do
        assert Kernel.inspect(term, []) == expected
      end
    end

    test "map, struct whose implementation gives the empty document" do
      empty = %Module5{result: []}

      for {term, expected} <- [
            {empty, ""},
            {[empty], "[]"},
            {[1, empty, 2], "[1, 2]"},
            {[empty, 1], "[1]"},
            {[1, empty], "[1]"},
            {[empty, empty], "[]"},
            {[1 | empty], "[1]"},
            {[empty | 1], "[1]"},
            {{empty, %{}, 1}, "{%{}, 1}"},
            {[a: empty, b: 1], "[a: , b: 1]"}
          ] do
        assert Kernel.inspect(term, []) == expected
      end

      assert Kernel.inspect([empty, 1, 2, 3], limit: 2) == "[1, ...]"
    end

    # The client's messages have the arguments
    test "map, struct whose implementation gives something else than a document" do
      wrong = %Module5{result: :foo}

      for {term, expected_mfa} <- [
            {wrong, "group/2"},
            {[wrong], "concat/2"},
            {{wrong}, "nest/3"},
            {[1, wrong], ~s'"-inlined-concat/2-"/2'},
            {[wrong, 1], ~s'"-inlined-concat/2-"/2'},
            {{1, wrong}, ~s'"-inlined-concat/2-"/2'},
            {[1 | wrong], ~s'"-inlined-concat/2-"/2'},
            {[wrong | 1], ~s'"-inlined-concat/2-"/2'},
            {[a: wrong], "concat/2"},
            {%{1 => wrong}, "concat/2"},
            {%{wrong => 1}, "concat/2"},
            {%Query{entity: wrong}, "concat/2"}
          ] do
        expected_msg = "no function clause matching in Inspect.Algebra." <> expected_mfa

        assert_raise FunctionClauseError, expected_msg, fn -> Kernel.inspect(term, []) end
      end
    end

    test "PID" do
      result =
        "0.11.222"
        |> pid()
        |> Kernel.inspect()

      assert result == "#PID<0.11.222>"
    end

    test "port" do
      result =
        "0.11"
        |> port()
        |> Kernel.inspect()

      assert result == "#Port<0.11>"
    end

    test "reference" do
      result =
        "0.1.2.3"
        |> ref()
        |> Kernel.inspect()

      assert result == "#Reference<0.1.2.3>"
    end

    test "tuple, empty" do
      assert Kernel.inspect({}, []) == "{}"
    end

    test "tuple, non-empty" do
      assert Kernel.inspect({1, 2, 3}, []) == "{1, 2, 3}"
    end

    test "limit option, counts the items of a list" do
      assert Kernel.inspect([1, 2, 3], limit: 2) == "[1, 2, ...]"
      assert Kernel.inspect([1, 2, 3], limit: 3) == "[1, 2, 3]"
    end

    test "limit option, counts the items of a tuple" do
      assert Kernel.inspect({1, 2, 3}, limit: 2) == "{1, 2, ...}"
      assert Kernel.inspect({1, 2, 3}, limit: 3) == "{1, 2, 3}"
    end

    test "limit option, counts the pairs of a keyword list and what their values hold" do
      assert Kernel.inspect([a: [1, 2], b: 3, c: 4], limit: 4) == "[a: [1, 2], b: 3, ...]"
    end

    test "limit option, counts the pairs of a map with atom keys" do
      assert Kernel.inspect(%{a: 1}, limit: 0) == "%{...}"
      assert Kernel.inspect(%{a: 1}, limit: 1) == "%{a: 1}"
    end

    test "limit option, counts the pairs of a map with other keys and what the keys and values hold" do
      term = %{{1, 2} => {3, 4}}

      assert Kernel.inspect(term, limit: 1) == "%{{...} => {...}}"
      assert Kernel.inspect(term, limit: 3) == "%{{1, 2} => {...}}"
      assert Kernel.inspect(term, limit: 4) == "%{{1, 2} => {3, ...}}"
    end

    test "limit option, is shared by nested containers" do
      term = [[1, 2], [3, 4], [5]]

      assert Kernel.inspect(term, limit: 3) == "[[1, 2], ...]"
      assert Kernel.inspect(term, limit: 4) == "[[1, 2], [...], ...]"
      assert Kernel.inspect(term, limit: 5) == "[[1, 2], [3, ...], ...]"
    end

    test "limit option, counts the tail of an improper list only inside the tail" do
      assert Kernel.inspect([1 | 2], limit: 1) == "[1 | 2]"
      assert Kernel.inspect([1 | {2}], limit: 1) == "[1 | {...}]"
      assert Kernel.inspect([1, 2 | 3], limit: 1) == "[1, ...]"

      assert Kernel.inspect([[1, 2 | {3, 4}], 5, 6, 7], limit: 5) ==
               "[[1, 2 | {3, ...}], 5, 6, ...]"
    end

    test "limit option, counts a range as one item" do
      assert Kernel.inspect({1..2, 3..4, 5..6}, limit: 2) == "{1..2, 3..4, ...}"
    end

    test "limit option, counts each field of a query as one item" do
      term = @filtered_query

      assert Kernel.inspect(term, limit: 0) == "%Hologram.Query{...}"
      assert Kernel.inspect(term, limit: 1) == "%Hologram.Query{entity: MyApp.Task, ...}"

      assert Kernel.inspect(term, limit: 2) ==
               "%Hologram.Query{entity: MyApp.Task, filter: [...], ...}"

      assert Kernel.inspect(term, limit: 3) ==
               "%Hologram.Query{entity: MyApp.Task, filter: [{...}], take: 20}"

      assert Kernel.inspect(term, limit: 4) ==
               "%Hologram.Query{entity: MyApp.Task, filter: [{:priority, ...}], take: 20}"
    end

    test "limit option, counts a query as one item" do
      term = [@filtered_query, 1, 2]

      assert Kernel.inspect(term, limit: 2) ==
               "[%Hologram.Query{entity: MyApp.Task, ...}, 1, ...]"

      assert Kernel.inspect(term, limit: 3) ==
               "[%Hologram.Query{entity: MyApp.Task, filter: [...], ...}, 1, 2]"
    end

    test "limit option, counts the fields of a struct without an implementation" do
      term = [%Module3{b: 1}, 3]

      for {limit, expected} <- [
            {0, "[...]"},
            {1, "[%Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module3{...}, ...]"},
            {2, "[%Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module3{b: 1, ...}, ...]"},
            {3, "[%Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module3{b: 1, a: 2}, ...]"},
            {4, "[%Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module3{b: 1, a: 2}, 3]"}
          ] do
        assert Kernel.inspect(term, limit: limit) == expected
      end
    end

    test "limit option, counts what an implementation took of it" do
      term = [%Module4{value: [1, 2]}, 3]

      assert Kernel.inspect(term, limit: 3) == "[#Module4<[1, 2]>, ...]"
      assert Kernel.inspect(term, limit: 4) == "[#Module4<[1, 2]>, 3]"
    end

    test "limit option, counts the bytes of a non-printable bitstring" do
      term = <<200, 1, 2>>

      assert Kernel.inspect(term, limit: 0) == "<<...>>"
      assert Kernel.inspect(term, limit: 2) == "<<200, 1, ...>>"
      assert Kernel.inspect(term, limit: 3) == "<<200, 1, 2>>"
      assert Kernel.inspect(term, limit: 4) == "<<200, 1, 2>>"
    end

    test "limit option, counts the last bits of a bitstring that don't make a whole byte as a byte" do
      term = <<200, 1, 3::size(2)>>

      assert Kernel.inspect(term, limit: 2) == "<<200, 1, ...>>"
      assert Kernel.inspect(term, limit: 3) == "<<200, 1, 3::size(2)>>"
      assert Kernel.inspect([term, 1, 2], limit: 5) == "[<<200, 1, 3::size(2)>>, 1, ...]"
    end

    test "limit option, counts the bytes of a bitstring nested in a list" do
      term = [<<200, 1, 2>>, 5, 6, 7]

      assert Kernel.inspect(term, limit: 1) == "[<<...>>, ...]"
      assert Kernel.inspect(term, limit: 3) == "[<<200, 1, ...>>, ...]"
      assert Kernel.inspect(term, limit: 6) == "[<<200, 1, 2>>, 5, 6, ...]"
    end

    test "limit option, doesn't cut a bitstring if negative or a float" do
      term = <<200, 1, 2>>

      for limit <- [-1, 0.0, 2.0, 2.5] do
        assert Kernel.inspect(term, limit: wrap_term(limit)) == "<<200, 1, 2>>"
      end

      assert Kernel.inspect([term, 5, 6, 7], limit: wrap_term(6.0)) ==
               "[<<200, 1, 2>>, 5, 6, ...]"
    end

    test "limit option, doesn't count or cut a printable string" do
      assert Kernel.inspect("abc", limit: 0) == ~s'"abc"'
      assert Kernel.inspect(["abc", 1, 2], limit: 2) == ~s'["abc", 1, ...]'
    end

    test "limit option, prints empty containers whatever the limit" do
      for limit <- [0, -1] do
        assert Kernel.inspect([], limit: limit) == "[]"
        assert Kernel.inspect({}, limit: limit) == "{}"
        assert Kernel.inspect(%{}, limit: limit) == "%{}"
      end
    end

    test "limit option, zero and negative" do
      assert Kernel.inspect([1, 2, 3], limit: 0) == "[...]"
      assert Kernel.inspect([1, 2, 3], limit: -1) == "[...]"
    end

    test "limit option, float" do
      assert Kernel.inspect([1, 2, 3, 4], limit: wrap_term(1.5)) == "[1, 2, ...]"
    end

    test "limit option, :infinity" do
      term = Enum.to_list(0..999)

      assert Kernel.inspect(term, limit: :infinity) ==
               "[#{Enum.join(0..999, ", ")}]"
    end

    test "limit option, :infinity, bitstring" do
      term = :binary.copy(<<255>>, 1_000)

      assert Kernel.inspect(term, limit: :infinity) ==
               "<<#{String.duplicate("255, ", 999)}255>>"
    end

    test "limit option, defaults to the limit in the client config" do
      limit = %Inspect.Opts{}.limit
      term = Enum.to_list(0..200)

      assert Kernel.inspect(term, []) ==
               "[#{Enum.join(0..(limit - 1), ", ")}, ...]"
    end

    test "limit option, defaults to the limit in the client config, bitstring" do
      limit = %Inspect.Opts{}.limit
      term = :binary.copy(<<255>>, limit + 1)

      assert Kernel.inspect(term, []) == "<<#{String.duplicate("255, ", limit)}...>>"
    end

    test "limit option, the last of repeated options counts" do
      assert Kernel.inspect([1, 2, 3], limit: 1, limit: 2) == "[1, 2, ...]"
    end

    test "pretty and width options, list of texts, which fills the lines" do
      term = [1, 2, 3, 4, 5]

      assert Kernel.inspect(term, pretty: true, width: 15) == "[1, 2, 3, 4, 5]"
      assert Kernel.inspect(term, pretty: true, width: 14) == "[1, 2, 3, 4,\n 5]"
      assert Kernel.inspect(term, pretty: true, width: 9) == "[1, 2, 3,\n 4, 5]"
      assert Kernel.inspect(term, pretty: true, width: 0) == "[1,\n 2,\n 3,\n 4,\n 5]"
    end

    test "pretty and width options, list of ranges, which count as texts" do
      assert Kernel.inspect([1..2, 3..4, 5..6//2], pretty: true, width: 12) ==
               "[1..2, 3..4,\n 5..6//2]"
    end

    test "pretty and width options, query with a nested container, which prints a field per line" do
      term = @filtered_query

      assert Kernel.inspect(term, pretty: true, width: 80) ==
               "%Hologram.Query{entity: MyApp.Task, filter: [{:priority, :in, [255]}], take: 20}"

      assert Kernel.inspect(term, pretty: true, width: 60) ==
               "%Hologram.Query{\n  entity: MyApp.Task,\n  filter: [{:priority, :in, [255]}],\n  take: 20\n}"
    end

    test "pretty and width options, query with texts only, which fills the lines" do
      term = %Query{entity: MyApp.Task, skip: 0, take: 20}

      assert Kernel.inspect(term, pretty: true, width: 30) ==
               "%Hologram.Query{entity: MyApp.Task,\n skip: 0, take: 20}"
    end

    test "pretty and width options, structs in structs" do
      term = %Module3{b: %Module4{value: %Module3{b: 1}}, a: [1, 2]}

      assert Kernel.inspect(term, pretty: true, width: 20) ==
               "%Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module3{\n  b: #Module4<%Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module3{\n    b: 1,\n    a: 2\n  }>,\n  a: [1, 2]\n}"
    end

    test "pretty and width options, list with a nested container, which prints an item per line" do
      assert Kernel.inspect([:a, {1, 2}, :b], pretty: true, width: 9) ==
               "[\n  :a,\n  {1, 2},\n  :b\n]"
    end

    test "pretty and width options, improper list" do
      assert Kernel.inspect([1, 2 | 3], pretty: true, width: 6) == "[1,\n 2 |\n 3]"

      assert Kernel.inspect([:a, :b | {1, 2}], pretty: true, width: 6) ==
               "[\n  :a,\n  :b |\n  {1,\n   2}\n]"

      assert Kernel.inspect([{1}, 2 | 3], pretty: true, width: 6) ==
               "[\n  {1},\n  2 |\n  3\n]"
    end

    test "pretty and width options, keyword list" do
      assert Kernel.inspect([a: 1, b: 2], pretty: true, width: 12) == "[a: 1, b: 2]"
      assert Kernel.inspect([a: 1, b: 2], pretty: true, width: 11) == "[\n  a: 1,\n  b: 2\n]"
    end

    test "pretty and width options, tuple" do
      assert Kernel.inspect({1, 2, {3, 4}, 5}, pretty: true, width: 9) ==
               "{1, 2,\n {3, 4},\n 5}"
    end

    test "pretty and width options, map with atom keys" do
      assert Kernel.inspect(%{a: %{b: [1, 2, 3]}}, pretty: true, width: 10) ==
               "%{\n  a: %{\n    b: [1,\n     2, 3]\n  }\n}"
    end

    test "pretty and width options, map with other keys" do
      assert Kernel.inspect(%{"a" => 1}, pretty: true, width: 11) == ~s'%{"a" => 1}'
      assert Kernel.inspect(%{"a" => 1}, pretty: true, width: 10) == ~s'%{\n  "a" => 1\n}'
    end

    test "pretty and width options, bitstring" do
      assert Kernel.inspect(<<1, 2, 3, 4, 200>>, pretty: true, width: 10) ==
               "<<1, 2, 3,\n  4, 200>>"

      assert Kernel.inspect(<<1, 2, 3::3>>, pretty: true, width: 10) ==
               "<<1, 2,\n  3::size(3)>>"
    end

    test "pretty and width options, empty containers, which never break" do
      assert Kernel.inspect([], pretty: true, width: 0) == "[]"
      assert Kernel.inspect({}, pretty: true, width: 0) == "{}"
      assert Kernel.inspect(%{}, pretty: true, width: 0) == "%{}"
    end

    test "pretty and width options, text wider than the width, which never breaks" do
      assert Kernel.inspect("a b", pretty: true, width: 0) == ~s'"a b"'
    end

    test "pretty and width options, counts the width in bytes" do
      term = ["ééééé", "ééééé"]

      assert Kernel.inspect(term, pretty: true, width: 28) == ~s'["ééééé", "ééééé"]'
      assert Kernel.inspect(term, pretty: true, width: 27) == ~s'["ééééé",\n "ééééé"]'
    end

    test "pretty and width options, width of :infinity" do
      term = Enum.to_list(0..99)

      assert Kernel.inspect(term, pretty: true, width: :infinity) ==
               "[#{Enum.join(0..99, ", ")}]"
    end

    test "pretty and width options, width defaults to 80" do
      text_36 = String.duplicate("a", 36)
      text_37 = String.duplicate("a", 37)

      assert Kernel.inspect([text_36, text_36], pretty: true) == ~s'["#{text_36}", "#{text_36}"]'

      assert Kernel.inspect([text_37, text_36], pretty: true) ==
               ~s'["#{text_37}",\n "#{text_36}"]'
    end

    test "pretty and width options, width without pretty is ignored" do
      assert Kernel.inspect([1, 2, 3], width: 0) == "[1, 2, 3]"
      assert Kernel.inspect([1, 2, 3], width: wrap_term(:abc)) == "[1, 2, 3]"
    end

    test "pretty and width options, with limit" do
      assert Kernel.inspect([1, 2, 3], limit: 2, pretty: true, width: 6) == "[1, 2,\n ...]"
    end

    test "base option, prints integers in the base" do
      for {base, positive, zero, negative} <- [
            {:binary, "0b11111111", "0b0", "-0b11111111"},
            {:decimal, "255", "0", "-255"},
            {:hex, "0xFF", "0x0", "-0xFF"},
            {:octal, "0o377", "0o0", "-0o377"}
          ] do
        assert Kernel.inspect(255, base: base) == positive
        assert Kernel.inspect(0, base: base) == zero
        assert Kernel.inspect(-255, base: base) == negative
      end
    end

    test "base option, prints an integer past 2^53" do
      assert Kernel.inspect(0x123456789ABCDEF01, base: :hex) == "0x123456789ABCDEF01"
      assert Kernel.inspect(-0x123456789ABCDEF01, base: :hex) == "-0x123456789ABCDEF01"
    end

    test "base option, prints the bounds and the step of a range" do
      assert Kernel.inspect(1..255, base: :hex) == "0x1..0xFF"
      assert Kernel.inspect(255..-1//-16, base: :hex) == "0xFF..-0x1//-0x10"
    end

    test "base option, prints the integers of a struct" do
      assert Kernel.inspect(%Module4{value: 10}, base: :hex) == "#Module4<0xA>"
    end

    test "base option, prints the integers of a query" do
      assert Kernel.inspect(@filtered_query, base: :hex) ==
               "%Hologram.Query{entity: MyApp.Task, filter: [{:priority, :in, [0xFF]}], take: 0x14}"
    end

    test "base option, prints nested integers" do
      assert Kernel.inspect([10, %{a: 11}, {12, <<200>>}], base: :hex) ==
               "[0xA, %{a: 0xB}, {0xC, <<0xC8>>}]"
    end

    test "base option, prints the bytes of a binary" do
      assert Kernel.inspect(<<200, 1>>, base: :binary) == "<<0b11001000, 0b1>>"
      assert Kernel.inspect(<<200, 1>>, base: :decimal) == "<<200, 1>>"
      assert Kernel.inspect(<<200, 1>>, base: :hex) == "<<0xC8, 0x1>>"
      assert Kernel.inspect(<<200, 1>>, base: :octal) == "<<0o310, 0o1>>"
    end

    test "base option, prints the leftover bits of a bitstring, and their size in decimal" do
      assert Kernel.inspect(<<200, 85::size(7)>>, base: :hex) == "<<0xC8, 0x55::size(7)>>"
      assert Kernel.inspect(<<3::size(2)>>, base: :binary) == "<<0b11::size(2)>>"
    end

    test "base option, prints a string as bytes, unless :decimal" do
      assert Kernel.inspect("aé", base: :hex) == "<<0x61, 0xC3, 0xA9>>"
      assert Kernel.inspect("", base: :hex) == "<<>>"
      assert Kernel.inspect("aé", base: :decimal) == ~s'"aé"'
      assert Kernel.inspect("", base: :decimal) == ~s'""'
    end

    test "base option, doesn't change floats and charlists" do
      assert Kernel.inspect(10.0, base: :hex) == "10.0"
      assert Kernel.inspect(~c"abc", base: :hex) == ~s'~c"abc"'
    end

    test "base option, with limit" do
      assert Kernel.inspect([14, 15, 16], base: :hex, limit: 2) == "[0xE, 0xF, ...]"
      assert Kernel.inspect("abc", base: :hex, limit: 2) == "<<0x61, 0x62, ...>>"

      # The bytes of a string count against the limit, but an empty one takes nothing of it
      assert Kernel.inspect(["abc", 1, 2], base: :hex, limit: 5) ==
               "[<<0x61, 0x62, 0x63>>, 0x1, ...]"

      assert Kernel.inspect(["", 1, 2], base: :hex, limit: 2) == "[<<>>, 0x1, ...]"
    end

    test "base option, with pretty and width" do
      assert Kernel.inspect(["abc", <<200>>], base: :hex, pretty: true, width: 16) ==
               "[\n  <<0x61, 0x62,\n    0x63>>,\n  <<0xC8>>\n]"
    end

    test "binaries option, :as_binaries, prints a string as bytes" do
      assert Kernel.inspect("aé", binaries: :as_binaries) == "<<97, 195, 169>>"
      assert Kernel.inspect("aé", binaries: :as_binaries, base: :hex) == "<<0x61, 0xC3, 0xA9>>"
    end

    test "binaries option, :as_binaries, with limit" do
      assert Kernel.inspect("abc", binaries: :as_binaries, limit: 2) == "<<97, 98, ...>>"

      # The bytes of a string count against the limit
      assert Kernel.inspect(["a", 1, 2], binaries: :as_binaries, limit: 3) == "[<<97>>, 1, ...]"
    end

    test "binaries option, :as_strings, characters shown as themselves" do
      assert Kernel.inspect("a#b 全\u{1F600}", binaries: :as_strings) == ~s'"a#b 全\u{1F600}"'
    end

    test "binaries option, :as_strings, characters with a short escape sequence" do
      assert Kernel.inspect("\0\a\b\t\n\v\f\r\e\d\"\\\#{", binaries: :as_strings) ==
               ~S'"\0\a\b\t\n\v\f\r\e\d\"\\\#{"'
    end

    test "binaries option, :as_strings, non-printable characters" do
      term = "\x01\x06\x0E\x1A\x1C\x1F\u0080\u009F\uFFFE\uFFFF"

      assert Kernel.inspect(term, binaries: :as_strings) ==
               ~S'"\x01\x06\x0E\x1A\x1C\x1F\x80\x9F\x{FFFE}\x{FFFF}"'
    end

    test "binaries option, :as_strings, invisible characters" do
      assert Kernel.inspect("\u00A0\u034F\u200B\uFEFF\uFFFC", binaries: :as_strings) ==
               ~S'"\u00A0\u034F\u200B\uFEFF\uFFFC"'
    end

    test "binaries option, :as_strings, invalid UTF-8" do
      # An invalid byte, "a", a truncated "全", "\n", "é", a surrogate
      term = <<255, 97, 0xE5, 0x85, 10, 0xC3, 0xA9, 0xED, 0xA0, 0x80>>

      assert Kernel.inspect(term, binaries: :as_strings) == ~S'"\xFFa\xE5\x85\né\xED\xA0\x80"'
    end

    test "binaries option, :as_strings, doesn't read the base and the limit" do
      assert Kernel.inspect(<<97, 255>>, binaries: :as_strings, base: :hex, limit: 0) ==
               ~S'"a\xFF"'
    end

    test "binaries option, :infer, prints only a printable binary as a string" do
      assert Kernel.inspect("abc", binaries: :infer) == ~s'"abc"'
      assert Kernel.inspect("a\x01", binaries: :infer) == "<<97, 1>>"
      assert Kernel.inspect(<<97, 255>>, binaries: :infer) == "<<97, 255>>"
    end

    test "binaries option, an unknown value, prints a string as bytes" do
      assert Kernel.inspect("abc", binaries: wrap_term(:abc)) == "<<97, 98, 99>>"
      assert Kernel.inspect("abc", binaries: wrap_term(1)) == "<<97, 98, 99>>"
    end

    test "binaries option, prints a bitstring with leftover bits as bytes" do
      for binaries <- [:as_binaries, :as_strings, :infer] do
        assert Kernel.inspect(<<97, 3::size(2)>>, binaries: binaries) == "<<97, 3::size(2)>>"
      end
    end

    test "binaries option, empty binary" do
      assert Kernel.inspect("", binaries: :as_binaries) == "<<>>"
      assert Kernel.inspect("", binaries: :as_strings) == ~s'""'
      assert Kernel.inspect("", binaries: :infer) == ~s'""'
      assert Kernel.inspect("", binaries: wrap_term(:abc)) == "<<>>"
    end

    test "binaries option, prints nested binaries" do
      term = ["a", %{b: <<255>>}, {"c"}]

      assert Kernel.inspect(term, binaries: :as_binaries) == "[<<97>>, %{b: <<255>>}, {<<99>>}]"
      assert Kernel.inspect(term, binaries: :as_strings) == ~S'["a", %{b: "\xFF"}, {"c"}]'
    end

    test "char_lists option, :as_char_lists, acts as :as_charlists of the charlists option" do
      assert inspect_with_char_lists([1, 233], :as_char_lists) ==
               {~S'~c"\x01é"', [@as_char_lists_warning]}
    end

    test "char_lists option, :as_lists" do
      assert inspect_with_char_lists(~c"abc", :as_lists) ==
               {"[97, 98, 99]", [@char_lists_warning]}
    end

    test "char_lists option, :as_charlists" do
      assert inspect_with_char_lists([1, 233], :as_charlists) ==
               {~S'~c"\x01é"', [@char_lists_warning]}
    end

    test "char_lists option, an unknown value, prints a charlist as a list" do
      for char_lists <- [:abc, 1] do
        assert inspect_with_char_lists(~c"abc", char_lists) ==
                 {"[97, 98, 99]", [@char_lists_warning]}
      end
    end

    test "char_lists option, :infer, doesn't warn" do
      assert inspect_with_char_lists(~c"abc", :infer) == {~s'~c"abc"', []}
    end

    test "char_lists option, is ignored without a warning when the charlists option is given" do
      assert inspect_with_char_lists(~c"abc", :as_char_lists, charlists: :as_lists) ==
               {"[97, 98, 99]", []}
    end

    test "char_lists option, counts when the charlists option is :infer" do
      assert inspect_with_char_lists(~c"abc", :as_lists, charlists: :infer) ==
               {"[97, 98, 99]", [@char_lists_warning]}
    end

    test "char_lists option, doesn't warn when no nonempty list is printed" do
      assert inspect_with_char_lists({[], 1}, :as_char_lists) == {"{[], 1}", []}
    end

    test "char_lists option, warns for each nonempty list of a nested term" do
      term = [[97], %{a: [1]}, {[98], []}]

      assert inspect_with_char_lists(term, :as_lists) ==
               {"[[97], %{a: [1]}, {[98], []}]", List.duplicate(@char_lists_warning, 4)}
    end

    # On the server the frames inside Inspect come before the one of the caller
    test "char_lists option, warns with a stacktrace that starts at the caller" do
      output = capture_io(:stderr, &inspect_with_char_lists_from_caller/0)

      assert output =~
               "#{Path.relative_to_cwd(__ENV__.file)}:#{@char_lists_line}: #{inspect(__MODULE__)}.inspect_with_char_lists_from_caller/0"
    end

    test "charlists option, :as_lists, prints a charlist as a list" do
      assert Kernel.inspect(~c"abc", charlists: :as_lists) == "[97, 98, 99]"
      assert Kernel.inspect(~c"abc", charlists: :as_lists, base: :hex) == "[0x61, 0x62, 0x63]"
      assert Kernel.inspect(~c"abc", charlists: :as_lists, limit: 2) == "[97, 98, ...]"
    end

    test "charlists option, :as_charlists, characters shown as themselves" do
      assert Kernel.inspect(~c"a#b é全\u{1F600}", charlists: :as_charlists) ==
               ~s'~c"a#b é全\u{1F600}"'
    end

    test "charlists option, :as_charlists, characters shown as escape sequences" do
      term_1 = [0, 7, 8, 9, 10, 11, 12, 13, 27, 127, 34, 92, 35, 123]

      assert Kernel.inspect(term_1, charlists: :as_charlists) ==
               ~S'~c"\0\a\b\t\n\v\f\r\e\d\"\\\#{"'

      term_2 = [1, 0x1F, 0x80, 0x9F, 0xFFFE, 0xFFFF, 0xA0, 0x200B, 0xFEFF]

      assert Kernel.inspect(term_2, charlists: :as_charlists) ==
               ~S'~c"\x01\x1F\x80\x9F\x{FFFE}\x{FFFF}\u00A0\u200B\uFEFF"'
    end

    @tag skip: @skip_with_older_charlists
    test "charlists option, :as_charlists, the first and last code points around the surrogates" do
      assert Kernel.inspect([0xD7FF, 0xE000, 0x10FFFF], charlists: :as_charlists) ==
               ~s'~c"\uD7FF\uE000\u{10FFFF}"'

      for value <- [0xD800, 0xDFFF, 0x110000, -1] do
        assert Kernel.inspect([97, value], charlists: :as_charlists) == "[97, #{value}]"
      end
    end

    @tag skip: @skip_with_older_charlists
    test "charlists option, :as_charlists, a list with an item that isn't a code point keeps the list form" do
      assert Kernel.inspect([97, 98.0], charlists: :as_charlists) == "[97, 98.0]"

      assert Kernel.inspect([97, 18_446_744_073_709_551_616], charlists: :as_charlists) ==
               "[97, 18446744073709551616]"

      assert Kernel.inspect([97 | 98], charlists: :as_charlists) == "[97 | 98]"
      assert Kernel.inspect([a: 1], charlists: :as_charlists) == "[a: 1]"
    end

    test "charlists option, :as_charlists, doesn't read the base and the limit" do
      assert Kernel.inspect([1, 97], charlists: :as_charlists, base: :hex, limit: 0) ==
               ~S'~c"\x01a"'
    end

    @tag skip: @skip_with_older_charlists
    test "charlists option, prints nested lists" do
      term = [[97], %{a: [1]}, {[98], []}]

      assert Kernel.inspect(term, charlists: :as_lists) == "[[97], %{a: [1]}, {[98], []}]"

      assert Kernel.inspect(term, charlists: :as_charlists) ==
               ~S'[~c"a", %{a: ~c"\x01"}, {~c"b", []}]'
    end

    test "charlists option, :infer, prints only a list of printable ASCII characters as a charlist" do
      assert Kernel.inspect([32, 126], charlists: :infer) == ~s'~c" ~"'

      for value <- [6, 14, 26, 28, 31, 127, 233] do
        assert Kernel.inspect([97, value], charlists: :infer) == "[97, #{value}]"
      end
    end

    test "charlists option, an unknown value, prints a charlist as a list" do
      assert Kernel.inspect(~c"abc", charlists: wrap_term(:abc)) == "[97, 98, 99]"
      assert Kernel.inspect(~c"abc", charlists: wrap_term(1)) == "[97, 98, 99]"
    end

    test "charlists option, empty list" do
      for charlists <- [:as_lists, :as_charlists, :abc] do
        assert Kernel.inspect([], charlists: wrap_term(charlists)) == "[]"
      end
    end

    test "custom_options option, any truthy sort_maps sorts" do
      term = %{__struct__: 2, __exception__: 1}

      assert Kernel.inspect(term, custom_options: [sort_maps: 1]) ==
               "%{__exception__: 1, __struct__: 2}"
    end

    test "printable_limit option, cuts a string longer than the limit" do
      assert Kernel.inspect("abc", printable_limit: 2) == ~s'"ab" <> ...'
      assert Kernel.inspect("abc", printable_limit: 3) == ~s'"abc"'
      assert Kernel.inspect("abc", printable_limit: 4) == ~s'"abc"'
    end

    test "printable_limit option, zero" do
      assert Kernel.inspect("abc", printable_limit: 0) == ~s'"" <> ...'
      assert Kernel.inspect("", printable_limit: 0) == ~s'""'

      # No character is checked for being printable
      assert Kernel.inspect(<<255>>, printable_limit: 0) == ~s'"" <> ...'
    end

    test "printable_limit option, :infinity" do
      text = String.duplicate("a", 5000)

      assert Kernel.inspect(text, printable_limit: :infinity) == ~s'"#{text}"'

      assert Kernel.inspect(<<97, 255>>, printable_limit: :infinity, binaries: :as_strings) ==
               ~S'"a\xFF"'
    end

    test "printable_limit option, defaults to 4096" do
      text = String.duplicate("a", 4096)

      assert Kernel.inspect(text) == ~s'"#{text}"'
      assert Kernel.inspect(text <> "a") == ~s'"#{text}" <> ...'
    end

    test "printable_limit option, counts code points" do
      assert Kernel.inspect("é全😀b", printable_limit: 2) == ~s'"é全" <> ...'
      assert Kernel.inspect("é全😀b", printable_limit: 3) == ~s'"é全😀" <> ...'
      assert Kernel.inspect("é全😀b", printable_limit: 4) == ~s'"é全😀b"'
    end

    test "printable_limit option, counts an escaped character as one" do
      assert Kernel.inspect("\n\"\u200Bab", printable_limit: 3) == ~S'"\n\"\u200B" <> ...'
    end

    test "printable_limit option, counts an interpolation opener as one" do
      assert Kernel.inspect("\#{\#{a", printable_limit: 1) == ~S'"\#{" <> ...'
      assert Kernel.inspect("\#{\#{a", printable_limit: 2) == ~S'"\#{\#{" <> ...'
      assert Kernel.inspect("\#{\#{a", printable_limit: 3) == ~S'"\#{\#{a"'
      assert Kernel.inspect("#a", printable_limit: 1) == ~S'"#" <> ...'
    end

    test "printable_limit option, shows an invalid byte that an interpolation opener brings within the limit" do
      assert Kernel.inspect("\#{" <> <<255>>, printable_limit: 2) == ~S'"\#{\xFF"'
    end

    test "printable_limit option, checks only the characters within the limit for being printable" do
      assert Kernel.inspect(<<97, 98, 255>>, printable_limit: 2) == ~s'"ab" <> ...'
      assert Kernel.inspect("ab\x01", printable_limit: 2) == ~s'"ab" <> ...'
      assert Kernel.inspect(<<97, 98, 255>>, printable_limit: 3) == "<<97, 98, 255>>"
      assert Kernel.inspect("ab\x01", printable_limit: 3) == "<<97, 98, 1>>"
    end

    test "printable_limit option, counts each invalid byte with :as_strings" do
      term = <<97, 255, 254, 98>>

      assert Kernel.inspect(term, printable_limit: 2, binaries: :as_strings) ==
               ~S'"a\xFF" <> ...'

      assert Kernel.inspect(term, printable_limit: 3, binaries: :as_strings) ==
               ~S'"a\xFF\xFE" <> ...'

      assert Kernel.inspect(term, printable_limit: 4, binaries: :as_strings) == ~S'"a\xFF\xFEb"'
    end

    test "printable_limit option, isn't shared by nested strings" do
      assert Kernel.inspect(["abc", %{a: "def"}, {"gh"}], printable_limit: 2) ==
               ~s'["ab" <> ..., %{a: "de" <> ...}, {"gh"}]'
    end

    test "printable_limit option, lists, cuts a charlist longer than the limit" do
      for charlists <- [:infer, :as_charlists] do
        opts = [charlists: charlists]

        assert Kernel.inspect(~c"abc", [printable_limit: 2] ++ opts) == ~s'~c"ab" ++ ...'
        assert Kernel.inspect(~c"abc", [printable_limit: 3] ++ opts) == ~s'~c"abc"'
        assert Kernel.inspect(~c"abc", [printable_limit: 4] ++ opts) == ~s'~c"abc"'
      end
    end

    @tag skip: @skip_with_older_charlists
    test "printable_limit option, lists, zero" do
      for charlists <- [:infer, :as_charlists] do
        opts = [printable_limit: 0, charlists: charlists]

        assert Kernel.inspect(~c"abc", opts) == ~s'~c"" ++ ...'

        # No item is checked for being a character
        assert Kernel.inspect([a: 1], opts) == ~s'~c"" ++ ...'

        assert Kernel.inspect([], opts) == "[]"
      end
    end

    test "printable_limit option, lists, :infinity" do
      text = String.duplicate("a", 5000)

      for charlists <- [:infer, :as_charlists] do
        assert text
               |> String.to_charlist()
               |> Kernel.inspect(printable_limit: :infinity, charlists: charlists) ==
                 ~s'~c"#{text}"'
      end
    end

    test "printable_limit option, lists, defaults to 4096" do
      text = String.duplicate("a", 4096)
      charlist = String.to_charlist(text)

      assert Kernel.inspect(charlist) == ~s'~c"#{text}"'
      assert Kernel.inspect([?a | charlist]) == ~s'~c"#{text}" ++ ...'
    end

    @tag skip: @skip_with_older_charlists
    test "printable_limit option, lists, counts an interpolation opener as two" do
      term = [35, 123, 97]

      assert Kernel.inspect(term, printable_limit: 1) == ~S'~c"#" ++ ...'
      assert Kernel.inspect(term, printable_limit: 2) == ~S'~c"\#{" ++ ...'
      assert Kernel.inspect(term, printable_limit: 3) == ~S'~c"\#{a"'
    end

    @tag skip: @skip_with_older_charlists
    test "printable_limit option, lists, checks only the items within the limit" do
      for charlists <- [:infer, :as_charlists] do
        opts = [charlists: charlists]

        assert Kernel.inspect([97, 98, :c], [printable_limit: 2] ++ opts) == ~s'~c"ab" ++ ...'
        assert Kernel.inspect([97, 98, :c], [printable_limit: 3] ++ opts) == "[97, 98, :c]"
      end
    end

    @tag skip: @skip_with_older_charlists
    test "printable_limit option, lists, improper list" do
      for charlists <- [:infer, :as_charlists] do
        opts = [charlists: charlists]

        assert Kernel.inspect([97 | 98], [printable_limit: 1] ++ opts) == ~s'~c"a" ++ ...'
        assert Kernel.inspect([97 | 98], [printable_limit: 2] ++ opts) == "[97 | 98]"
      end
    end

    test "printable_limit option, lists, isn't shared by nested lists" do
      assert Kernel.inspect([~c"abc", %{a: ~c"def"}, {~c"gh"}], printable_limit: 2) ==
               ~s'[~c"ab" ++ ..., %{a: ~c"de" ++ ...}, {~c"gh"}]'
    end

    @tag skip: @skip_with_older_charlists
    test "printable_limit option, lists, negative, with :as_charlists, leaves out items from the end" do
      opts = [charlists: :as_charlists]

      assert Kernel.inspect(~c"abc", [printable_limit: -1] ++ opts) == ~s'~c"ab" ++ ...'
      assert Kernel.inspect(~c"abc", [printable_limit: -3] ++ opts) == ~s'~c"" ++ ...'
      assert Kernel.inspect(~c"abc", [printable_limit: -5] ++ opts) == ~s'~c"" ++ ...'

      # The whole list is checked
      assert Kernel.inspect([97, :b], [printable_limit: -1] ++ opts) == "[97, :b]"
      assert Kernel.inspect([97 | 98], [printable_limit: -1] ++ opts) == "[97 | 98]"
    end

    @tag skip: @skip_with_older_charlists
    test "printable_limit option, lists, float, with :as_charlists, doesn't cut the charlist" do
      for limit <- [0.0, 1.0, -1.5] do
        assert Kernel.inspect(~c"abc",
                 printable_limit: wrap_term(limit),
                 charlists: :as_charlists
               ) == ~s'~c"abc"'
      end
    end

    test "structs option, false, prints a range as a map" do
      assert Kernel.inspect(1..2, [structs: false] ++ @sorted_maps) ==
               "%{__struct__: Range, first: 1, last: 2, step: 1}"
    end

    test "structs option, false, prints nested ranges as maps" do
      term = [1..2, {3..4//5}, %{a: 1..2}, Map.put(1..2, :last, 3..4)]

      assert Kernel.inspect(term, [structs: false] ++ @sorted_maps) ==
               "[%{__struct__: Range, first: 1, last: 2, step: 1}, {%{__struct__: Range, first: 3, last: 4, step: 5}}, %{a: %{__struct__: Range, first: 1, last: 2, step: 1}}, %{__struct__: Range, first: 1, last: %{__struct__: Range, first: 3, last: 4, step: 1}, step: 1}]"
    end

    test "structs option, false, with limit" do
      opts = [structs: false] ++ @sorted_maps
      term = [1..2, 3]

      assert Kernel.inspect(term, [limit: 1] ++ opts) == "[%{...}, ...]"

      assert Kernel.inspect(term, [limit: 3] ++ opts) ==
               "[%{__struct__: Range, first: 1, ...}, ...]"

      assert Kernel.inspect(term, [limit: 5] ++ opts) ==
               "[%{__struct__: Range, first: 1, last: 2, step: 1}, ...]"
    end

    test "structs option, false, with base" do
      assert Kernel.inspect(10..255//5, [structs: false, base: :hex] ++ @sorted_maps) ==
               "%{__struct__: Range, first: 0xA, last: 0xFF, step: 0x5}"
    end

    test "structs option, false, with pretty and width" do
      assert Kernel.inspect(1..2, [structs: false, pretty: true, width: 20] ++ @sorted_maps) ==
               "%{\n  __struct__: Range,\n  first: 1,\n  last: 2,\n  step: 1\n}"
    end

    test "structs option, false, prints a query as a map" do
      assert Kernel.inspect(@filtered_query, [structs: false] ++ @sorted_maps) ==
               "%{__struct__: Hologram.Query, cardinality: :set, entity: MyApp.Task, filter: [{:priority, :in, [255]}], include: %{}, skip: nil, sort: [], source: nil, take: 20, trust: false}"
    end

    test "structs option, false, prints a struct with an implementation as a map" do
      term = %Module4{value: %Module4{value: 1}}

      assert Kernel.inspect(term, [structs: false] ++ @sorted_maps) ==
               "%{__struct__: Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module4, value: %{__struct__: Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module4, value: 1}}"
    end

    test "structs option, true, prints a range as a range" do
      assert Kernel.inspect([1..2], [structs: true] ++ @sorted_maps) == "[1..2]"
    end

    test "safe option, true, prints the error an implementation raises" do
      term = %Module6{kind: :error, reason: %RuntimeError{message: "a\n\nb\n"}}

      for opts <- [[], [safe: true], [safe: 1]] do
        assert inspect_without_stacktrace([term, 1], opts ++ @sorted_maps) ==
                 ~s'[#Inspect.Error<\n    got RuntimeError with message:\n\n      """\n      a\n\n      b\n      """\n\n  while inspecting:\n\n      %{\n        __struct__: Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module6,\n        kind: :error,\n        nested: nil,\n        reason: %RuntimeError{message: "a\\n\\nb\\n"}\n      }\n>, 1]'
      end
    end

    test "safe option, true, prints a reason that isn't an exception as one" do
      term = %Module6{kind: :error, reason: :badarith}

      assert inspect_without_stacktrace(term, [width: 200] ++ @sorted_maps) ==
               ~s'#Inspect.Error<\n    got ArithmeticError with message:\n\n      """\n      bad argument in arithmetic expression\n      """\n\n  while inspecting:\n\n      %{__struct__: Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module6, kind: :error, nested: nil, reason: :badarith}\n>'
    end

    test "safe option, true, prints a struct that raises inside another that raises as a map" do
      reason = %RuntimeError{message: "a"}
      term = %Module6{kind: :error, nested: %Module6{kind: :error, reason: 1}, reason: reason}

      assert inspect_without_stacktrace(term, [width: 500] ++ @sorted_maps) ==
               ~s'#Inspect.Error<\n    got RuntimeError with message:\n\n      """\n      a\n      """\n\n  while inspecting:\n\n      %{__struct__: Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module6, kind: :error, nested: %{__struct__: Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module6, kind: :error, nested: nil, reason: 1}, reason: %RuntimeError{message: "a"}}\n>'
    end

    test "safe option, true, prints the error raised inside a query" do
      term = %Query{entity: MyApp.Task, take: 20}

      # The limit hides the take field in the map
      assert inspect_without_stacktrace(term, [base: :abc, limit: 3] ++ @sorted_maps) ==
               ~s'#Inspect.Error<\n    got CaseClauseError with message:\n\n      """\n      no case clause matching:\n\n          :abc\n      """\n\n  while inspecting:\n\n      %{__struct__: Hologram.Query, cardinality: :set, entity: MyApp.Task, ...}\n>'
    end

    test "safe option, true, raises the error raised when the struct is printed as a map" do
      assert_error CaseClauseError, "no case clause matching:\n\n    :abc\n", fn ->
        Kernel.inspect(1..2, base: wrap_term(:abc))
      end

      assert Process.get(:inspect_trap) == nil
    end

    test "safe option, false, raises the error" do
      term = %Module6{kind: :error, reason: %RuntimeError{message: "a"}}

      for safe <- [false, nil] do
        error =
          assert_raise Inspect.Error, fn ->
            Kernel.inspect([term], [safe: safe, width: 200] ++ @sorted_maps)
          end

        assert error == %Inspect.Error{
                 exception_message: "a",
                 exception_module: RuntimeError,
                 inspected_struct:
                   ~s'%{__struct__: Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module6, kind: :error, nested: nil, reason: %RuntimeError{message: "a"}}',
                 stacktrace: []
               }
      end
    end

    test "safe option, a throw and an exit pass through" do
      for kind <- [:throw, :exit] do
        term = %Module6{kind: kind, reason: :abc}

        assert {^kind, :abc} =
                 (try do
                    Kernel.inspect([term])
                  catch
                    caught_kind, reason -> {caught_kind, reason}
                  end)
      end
    end

    test "safe option, the trap is deleted after a raise" do
      term = %Module6{kind: :error, reason: %RuntimeError{message: "a"}}

      Kernel.inspect(term)
      assert Process.get(:inspect_trap) == nil

      assert_raise Inspect.Error, fn -> Kernel.inspect(term, safe: false) end
      assert Process.get(:inspect_trap) == nil
    end

    test "safe option, the trap is deleted after a throw" do
      nested = %Module6{kind: :throw, reason: :abc}
      term = %Module6{kind: :error, nested: nested, reason: %RuntimeError{message: "a"}}

      assert catch_throw(Kernel.inspect(term)) == :abc
      assert Process.get(:inspect_trap) == nil
    end

    test "safe option, a struct that raises is printed as a map when the trap is set" do
      Process.put(:inspect_trap, true)
      term = %Module6{kind: :error, reason: 1}

      assert Kernel.inspect([term, 2], @sorted_maps) ==
               "[%{__struct__: Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module6, kind: :error, nested: nil, reason: 1}, 2]"

      assert Process.get(:inspect_trap) == true
    end

    test "inspect_fun option, gets every nested term" do
      term = [1, {2, %{3 => 1..2, a: [b: 4]}}, "a", %Module4{value: [5 | 6]}]

      assert Kernel.inspect(term, [inspect_fun: &inspect_marking_integers/2] ++ @sorted_maps) ==
               ~s'[<1>, {<2>, %{<3> => <1>..<2>, :a => [b: <4>]}}, "a", #Module4<[<5> | <6>]>]'
    end

    test "inspect_fun option, gets structs" do
      fun = fn
        %Module4{}, _opts -> "hidden"
        %Query{}, _opts -> "query"
        term, opts -> Inspect.inspect(term, opts)
      end

      term = [%Module4{value: 1}, %Module3{a: %Module4{}, b: 1}, @filtered_query]

      assert Kernel.inspect(term, inspect_fun: fun) ==
               "[hidden, %Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module3{b: 1, a: hidden}, query]"
    end

    test "inspect_fun option, gets the values of a query" do
      assert Kernel.inspect(@filtered_query, inspect_fun: &inspect_marking_integers/2) ==
               "%Hologram.Query{entity: MyApp.Task, filter: [{:priority, :in, [<255>]}], take: <20>}"
    end

    test "inspect_fun option, with limit, pretty and width" do
      term = [1, {2, 3}, %Module4{value: [4, 5]}, 6]
      opts = [inspect_fun: &inspect_marking_integers/2]

      assert Kernel.inspect(term, [limit: 4] ++ opts) == "[<1>, {<2>, <3>}, ...]"

      assert Kernel.inspect(term, [pretty: true, width: 20] ++ opts) ==
               "[\n  <1>,\n  {<2>, <3>},\n  #Module4<[<4>,\n   <5>]>,\n  <6>\n]"
    end

    test "inspect_fun option, gives back options for what comes next" do
      fun = fn
        :hex, opts -> {"hex", %{opts | base: :hex}}
        :default, opts -> {"default", %{opts | inspect_fun: &Inspect.inspect/2}}
        :limit, opts -> {"limit", %{opts | limit: 1}}
        term, opts -> inspect_marking_atoms(term, opts)
      end

      assert Kernel.inspect([255, :hex, {255}, :a, :default, :a, 255], inspect_fun: fun) ==
               "[255, hex, {0xFF}, <a>, default, :a, 0xFF]"

      assert Kernel.inspect([1, :limit, 2, 3], inspect_fun: fun) == "[1, limit, 2, ...]"
    end

    test "inspect_fun option, with structs: false" do
      opts = [inspect_fun: &inspect_marking_integers/2, structs: false] ++ @sorted_maps

      assert Kernel.inspect([%Module4{value: 1}], opts) ==
               "[%{__struct__: Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module4, value: <1>}]"
    end

    test "inspect_fun option, lets through what it raises for a term that isn't a struct" do
      fun = fn _term, _opts -> raise "a" end

      assert_error RuntimeError, "a", fn -> Kernel.inspect([1], inspect_fun: fun) end
    end

    test "inspect_fun option, prints the error it raises for a struct with the default function" do
      fun = fn
        %Module4{}, _opts -> raise "a"
        term, opts -> inspect_marking_integers(term, opts)
      end

      opts = [inspect_fun: fun, width: 200] ++ @sorted_maps

      assert inspect_without_stacktrace([%Module4{value: 1}, 2], opts) ==
               ~s'[#Inspect.Error<\n    got RuntimeError with message:\n\n      """\n      a\n      """\n\n  while inspecting:\n\n      %{__struct__: Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module4, value: 1}\n>, <2>]'

      assert_raise Inspect.Error, fn -> Kernel.inspect(%Module4{}, [safe: false] ++ opts) end
    end

    test "inspect_fun option, raises BadFunctionError if it isn't a function" do
      assert_error BadFunctionError, "expected a function, got: :abc", fn ->
        Kernel.inspect(1, inspect_fun: wrap_term(:abc))
      end
    end

    test "inspect_fun option, calls another function of Inspect with two params" do
      assert_error UndefinedFunctionError,
                   "function Inspect.nope/2 is undefined or private",
                   fn ->
                     Kernel.inspect(1, inspect_fun: Function.capture(Inspect, :nope, 2))
                   end
    end

    test "inspect_fun option, defaults to the function set with Inspect.Opts.default_inspect_fun/1" do
      previous_fun = Inspect.Opts.default_inspect_fun()

      # Tests of other modules run at the same time in the same VM, so only this atom is printed in another way.
      # The modules that set the default are in one group, which runs them one after another.
      default_fun = fn
        :inspect_fun_test, _opts -> "marked"
        term, opts -> previous_fun.(term, opts)
      end

      Inspect.Opts.default_inspect_fun(default_fun)

      try do
        assert Kernel.inspect([1, :inspect_fun_test]) == "[1, marked]"

        assert Kernel.inspect([1, :inspect_fun_test], inspect_fun: &Inspect.inspect/2) ==
                 "[1, :inspect_fun_test]"

        fun = fn
          %Module4{}, _opts -> raise "a"
          term, opts -> Inspect.inspect(term, opts)
        end

        text = Kernel.inspect(%Module4{value: :inspect_fun_test}, inspect_fun: fun)
        assert text =~ "value: marked"
      after
        Inspect.Opts.default_inspect_fun(previous_fun)
      end
    end

    test "inspect_fun option, raises what the default function raises" do
      previous_fun = Inspect.Opts.default_inspect_fun()

      # Raises only for this atom, for the reason given in the test above
      default_fun = fn
        :inspect_fun_test, _opts -> raise "a"
        term, opts -> previous_fun.(term, opts)
      end

      Inspect.Opts.default_inspect_fun(default_fun)

      try do
        assert_error RuntimeError, "a", fn ->
          Kernel.inspect([1, wrap_term(:inspect_fun_test)])
        end
      after
        Inspect.Opts.default_inspect_fun(previous_fun)
      end
    end

    # The client's message has no arguments
    test "refused options, raises FunctionClauseError if an option isn't a pair" do
      expected_msg = ~r"^no function clause matching in anonymous fn/2 in Kernel\.struct/2"

      for option <- [:abc, {:limit, 1, 2}] do
        assert_error FunctionClauseError, expected_msg, fn ->
          Kernel.inspect([1], wrap_term([option]))
        end
      end
    end

    # The client's message has no arguments
    test "refused options, raises FunctionClauseError if the options are an improper list" do
      expected_msg = ~r'^no function clause matching in Enum\."-reduce/3-lists\^foldl/2-0-"/3'

      assert_error FunctionClauseError, expected_msg, fn ->
        Kernel.inspect([1], wrap_term([{:limit, 1} | :abc]))
      end
    end

    test "refused options, ignores unknown options" do
      assert Kernel.inspect([1], wrap_term([{"limit", 0}, {:abc, 0}])) == "[1]"
    end

    test "refused options, raises ArithmeticError if the limit isn't a number" do
      assert_error ArithmeticError, "bad argument in arithmetic expression: :abc - 1", fn ->
        Kernel.inspect([1], limit: wrap_term(:abc))
      end

      assert_error ArithmeticError, "bad argument in arithmetic expression: {} - 1", fn ->
        Kernel.inspect([1], limit: wrap_term({}))
      end
    end

    test "refused options, raises ArithmeticError if the limit isn't a number, bitstring" do
      for term <- [<<255>>, <<255, 254>>, <<3::size(2)>>] do
        assert_error ArithmeticError, "bad argument in arithmetic expression: {} - 1", fn ->
          Kernel.inspect(term, limit: wrap_term({}))
        end
      end
    end

    test "refused options, doesn't read the limit when no container has items" do
      assert Kernel.inspect(1, limit: wrap_term(:abc)) == "1"
      assert Kernel.inspect([], limit: wrap_term(:abc)) == "[]"
      assert Kernel.inspect("abc", limit: wrap_term(:abc)) == ~s'"abc"'
    end

    test "refused options, raises CaseClauseError if the base is unknown and an integer or a byte is printed" do
      for base <- [:abc, 16], term <- [1, [1], 1..2, <<255>>, <<3::size(2)>>, "abc"] do
        assert_error CaseClauseError, build_case_clause_error_msg(base), fn ->
          Kernel.inspect(term, base: wrap_term(base))
        end
      end
    end

    test "refused options, raises the raw case_clause reason for an unknown base" do
      assert catch_error(Kernel.inspect(1, base: wrap_term(:abc))) == {:case_clause, :abc}
    end

    test "refused options, doesn't read the base when no integer or byte is printed" do
      base = wrap_term(:abc)

      assert Kernel.inspect(:abc, base: base) == ":abc"
      assert Kernel.inspect("", base: base) == "<<>>"
      assert Kernel.inspect([1], base: base, limit: 0) == "[...]"
      assert Kernel.inspect("abc", base: base, limit: 0) == "<<...>>"
      assert Kernel.inspect(<<3::size(2)>>, base: base, limit: 0) == "<<...>>"

      # An empty binary doesn't read the limit either
      assert Kernel.inspect("", base: base, limit: wrap_term(:abc)) == "<<>>"
    end

    test "refused options, raises for the base before the limit, bitstring" do
      assert_error CaseClauseError, build_case_clause_error_msg(:abc), fn ->
        Kernel.inspect(<<255, 254>>, base: wrap_term(:abc), limit: wrap_term(:abc))
      end
    end

    test "refused options, raises CaseClauseError if pretty isn't a boolean" do
      # The limit is checked later
      assert_error CaseClauseError, build_case_clause_error_msg(nil), fn ->
        Kernel.inspect([1], limit: wrap_term(:abc), pretty: wrap_term(nil))
      end
    end

    test "refused options, raises the raw case_clause reason if pretty isn't a boolean" do
      assert catch_error(Kernel.inspect(1, pretty: wrap_term(:abc))) == {:case_clause, :abc}
    end

    test "refused options, raises FunctionClauseError if the width isn't :infinity or a non-negative integer" do
      # Inspect.Algebra.group/1 of the document of [1], in a group of its own
      doc =
        {:doc_group, {:doc_group, [["[" | {:doc_nest, "1", 1, :always}] | "]"], :normal}, :normal}

      for width <- [:abc, -1, 1.5] do
        expected_msg =
          "Inspect.Algebra.format/2"
          |> build_function_clause_error_msg([doc, width])
          |> Regex.escape()
          |> then(&Regex.compile!("^" <> &1))

        assert_error FunctionClauseError, expected_msg, fn ->
          Kernel.inspect([1], pretty: true, width: wrap_term(width))
        end
      end
    end

    test "refused options, raises for the limit before the width" do
      assert_error ArithmeticError, "bad argument in arithmetic expression: :abc - 1", fn ->
        Kernel.inspect([1], limit: wrap_term(:abc), pretty: true, width: wrap_term(:abc))
      end
    end

    test "refused options, raises FunctionClauseError if the printable limit isn't :infinity or a non-negative integer and a binary is checked for being printable" do
      for limit <- [-1, :abc, 1.0], term <- ["abc", ""], base <- [:decimal, :hex] do
        expected_msg =
          "String.printable?/2"
          |> build_function_clause_error_msg([term, limit])
          |> Regex.escape()
          |> then(&Regex.compile!("^" <> &1))

        assert_error FunctionClauseError, expected_msg, fn ->
          Kernel.inspect(term, base: base, printable_limit: wrap_term(limit))
        end
      end
    end

    # The client's message has no arguments
    test "refused options, raises FunctionClauseError if the printable limit isn't :infinity or a non-negative integer and a binary is printed with :as_strings" do
      expected_msg = ~r"^no function clause matching in Code\.Identifier\.escape/4"

      for limit <- [-1, :abc, 1.0], term <- ["abc", ""] do
        assert_error FunctionClauseError, expected_msg, fn ->
          Kernel.inspect(term, binaries: :as_strings, printable_limit: wrap_term(limit))
        end
      end
    end

    test "refused options, doesn't read the printable limit when no binary is printed as a string" do
      limit = wrap_term(:abc)

      assert Kernel.inspect(1, printable_limit: limit) == "1"
      assert Kernel.inspect(<<3::size(2)>>, printable_limit: limit) == "<<3::size(2)>>"

      assert Kernel.inspect("abc", binaries: :as_binaries, printable_limit: limit) ==
               "<<97, 98, 99>>"
    end

    test "refused options, raises FunctionClauseError if the printable limit isn't :infinity or a non-negative integer and a list is checked for being printable" do
      for limit <- [-1, :abc, 1.0], term <- [~c"abc", [nil]] do
        expected_msg =
          "List.ascii_printable?/2"
          |> build_function_clause_error_msg([term, limit])
          |> Regex.escape()
          |> then(&Regex.compile!("^" <> &1))

        assert_error FunctionClauseError, expected_msg, fn ->
          Kernel.inspect(term, printable_limit: wrap_term(limit))
        end
      end
    end

    @tag skip: @skip_with_older_charlists
    test "refused options, raises ArithmeticError if the printable limit isn't :infinity or a number and a list with :as_charlists starts with a code point" do
      opts = [charlists: :as_charlists, printable_limit: wrap_term(:abc)]

      for term <- [~c"abc", [97, :b]] do
        assert_error ArithmeticError, "bad argument in arithmetic expression: :abc - 1", fn ->
          Kernel.inspect(term, opts)
        end
      end

      assert Kernel.inspect([:b, 97], opts) == "[:b, 97]"
    end

    test "refused options, doesn't read the printable limit when no list is checked for being a charlist" do
      limit = wrap_term(:abc)

      assert Kernel.inspect([], printable_limit: limit) == "[]"

      assert Kernel.inspect(~c"abc", charlists: :as_lists, printable_limit: limit) ==
               "[97, 98, 99]"
    end

    test "refused options, raises FunctionClauseError if custom_options isn't a list and a map is printed" do
      opts = [custom_options: wrap_term(:abc)]

      assert Kernel.inspect([1], opts) == "[1]"
      assert Kernel.inspect(1..2, opts) == "1..2"

      expected_msg =
        "Keyword.get/3"
        |> build_function_clause_error_msg([:abc, :sort_maps, nil])
        |> Regex.escape()
        |> then(&Regex.compile!("^" <> &1))

      assert_error FunctionClauseError, expected_msg, fn ->
        Kernel.inspect(%{}, opts)
      end
    end

    test "refused options, raises CaseClauseError if the sort_maps custom option isn't a pair and a map is printed" do
      for option <- [{:sort_maps}, {:sort_maps, 1, 2}] do
        opts = [custom_options: wrap_term([option])]

        assert Kernel.inspect([1], opts) == "[1]"

        assert_error CaseClauseError, build_case_clause_error_msg(option), fn ->
          Kernel.inspect(%{}, opts)
        end
      end
    end

    test "refused options, raises the raw case_clause reason if the sort_maps custom option isn't a pair" do
      opts = [custom_options: wrap_term([{:sort_maps, 1, 2}])]

      assert catch_error(Kernel.inspect(%{}, opts)) == {:case_clause, {:sort_maps, 1, 2}}
    end

    test "refused options, raises BadBooleanError if structs isn't a boolean and a struct is printed" do
      for structs <- [nil, 1, :abc],
          term <- [1..2, [1..2], %{__struct__: Abc}, %{__struct__: nil}] do
        expected_msg =
          "expected a boolean on left-side of \"and\", got:\n\n    #{Kernel.inspect(structs)}\n"

        assert_error BadBooleanError, expected_msg, fn ->
          Kernel.inspect(term, structs: wrap_term(structs))
        end
      end
    end

    test "refused options, doesn't read structs when no map has an atom in __struct__" do
      term = {%{}, %{a: 1}, %{__struct__: 2}}

      assert Kernel.inspect(term, structs: wrap_term(nil)) == "{%{}, %{a: 1}, %{__struct__: 2}}"
    end
  end
end
