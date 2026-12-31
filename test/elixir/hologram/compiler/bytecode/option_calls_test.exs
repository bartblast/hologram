defmodule Hologram.Compiler.Bytecode.OptionCallsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.OptionCalls
  import Hologram.Test.BytecodeRunner, only: [compile_erlang: 1]

  require Hologram.NativeRecord

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.FixedOptions
  alias Hologram.NativeRecord

  @caller {:my_module, :my_fun, 1}

  @format {:extfunc, :io, :format, 2}

  @heavy [option: :pretty_print]

  # The signs of all functions together in the module with the given Erlang functions.
  defp erlang_signs(code) do
    source = """
    -module(option_calls_fixture).
    -compile([export_all, nowarn_export_all]).
    #{code}
    """

    source
    |> compile_erlang()
    |> beam_signs()
    |> Map.values()
    |> Enum.concat()
    |> Enum.uniq()
  end

  defp beam_signs(binary) do
    beam_file = BeamFile.read(binary)
    list(beam_file.functions, beam_file.module)
  end

  # The signs of each function of the module, the ones without any included.
  defp module_signs(module) do
    {^module, binary, _path} = :code.get_object_code(module)
    signs = beam_signs(binary)

    for %{name: name, arity: arity} <- BeamFile.read(binary).functions, into: %{} do
      {{name, arity}, Map.get(signs, {name, arity}, [])}
    end
  end

  # The signs of a function with the given instructions.
  defp instruction_signs(instructions, {module, name, arity} \\ @caller) do
    [%{name: name, arity: arity, entry: 2, fail: 1, location: nil, body: instructions}]
    |> list(module)
    |> Map.get({name, arity}, [])
  end

  defp move(value, index), do: {:move, value, {:x, index}}

  test "list_fun_signs/2" do
    assert list_fun_signs([{:lists, :reverse, 1}, {:io, :format, 2}], @caller) == @heavy
    assert list_fun_signs([{:lists, :reverse, 1}], @caller) == []
  end

  describe "list/2, calls" do
    test "literal in a register" do
      for {format, signs} <- [{"~s", []}, {~c"~s", []}, {"~p", @heavy}, {~c"~p", @heavy}] do
        setup = move({:literal, format}, 0)

        assert instruction_signs([setup, {:call_ext, 2, @format}]) == signs
        assert instruction_signs([setup, {:call_ext_last, 2, @format, 0}]) == signs
        assert instruction_signs([setup, {:call_ext_only, 2, @format}]) == signs
      end
    end

    test "atom, integer and empty list in a register" do
      assert instruction_signs([move({:atom, :"~s"}, 0), {:call_ext, 2, @format}]) == []
      assert instruction_signs([move(nil, 0), {:call_ext, 2, @format}]) == []

      write = {:call_ext, 2, {:extfunc, :io_lib, :write, 2}}
      assert instruction_signs([move({:integer, 5}, 1), write]) == []
      assert instruction_signs([move({:atom, :x}, 1), write]) == @heavy
    end

    test "value moved between registers" do
      instructions = [
        move({:literal, "~s"}, 3),
        {:move, {:x, 3}, {:y, 0}},
        {:move, {:tr, {:y, 0}, :any}, {:x, 0}},
        {:call_ext, 2, @format}
      ]

      assert instruction_signs(instructions) == []
    end

    test "unknown register" do
      assert instruction_signs([{:call_ext, 2, @format}]) == @heavy
    end

    test "value set before a label" do
      instructions = [move({:literal, "~s"}, 0), {:label, 5}, {:call_ext, 2, @format}]
      assert instruction_signs(instructions) == @heavy
    end

    test "value set before a call" do
      instructions = [
        move({:literal, "~s"}, 0),
        {:call, 1, {:my_module, :other, 1}},
        {:call_ext, 2, @format}
      ]

      assert instruction_signs(instructions) == @heavy
    end

    test "value overwritten by an instruction" do
      for instruction <- [
            {:move, {:x, 5}, {:x, 0}},
            {:put_list, {:x, 1}, nil, {:x, 0}},
            {:put_tuple2, {:x, 0}, {:list, [{:x, 1}]}},
            {:get_tuple_element, {:x, 1}, 0, {:x, 0}},
            {:get_list, {:x, 1}, {:x, 0}, {:x, 2}},
            {:swap, {:x, 0}, {:x, 1}},
            {:bif, :hd, {:f, 0}, [{:x, 1}], {:x, 0}},
            {:gc_bif, :length, {:f, 0}, 2, [{:x, 1}], {:x, 0}},
            {:put_map_assoc, {:f, 0}, {:x, 1}, {:x, 0}, 2, {:list, []}},
            {:put_map_exact, {:f, 0}, {:x, 1}, {:x, 0}, 2, {:list, []}},
            {:bs_create_bin, {:f, 0}, 0, 2, 8, {:x, 0}, {:list, []}},
            {:test, :bs_get_utf8, {:f, 1}, [{:x, 1}, 2, {:field_flags, 0}, {:x, 0}]},
            {:make_fun3, {:my_module, :g, 0}, 0, 0, {:x, 0}, {:list, []}}
          ] do
        instructions = [move({:literal, "~s"}, 0), instruction, {:call_ext, 2, @format}]
        assert {instruction, instruction_signs(instructions)} == {instruction, @heavy}
      end
    end

    test "value kept through an instruction that doesn't write its register" do
      for instruction <- [
            {:line, 3},
            {:put_list, {:x, 1}, nil, {:x, 1}},
            {:bif, :hd, {:f, 0}, [{:x, 1}], {:x, 1}},
            {:test, :is_atom, {:f, 1}, [{:x, 1}]},
            {:try, {:y, 0}, {:f, 1}},
            {:init_yregs, {:list, [{:y, 0}]}},
            {:trim, 1, 0}
          ] do
        instructions = [move({:literal, "~s"}, 0), instruction, {:call_ext, 2, @format}]
        assert {instruction, instruction_signs(instructions)} == {instruction, []}
      end
    end

    test "y registers cleared, renumbered or used for a try block" do
      for instruction <- [
            {:init_yregs, {:list, [{:y, 0}]}},
            {:trim, 1, 0},
            {:try, {:y, 0}, {:f, 1}},
            {:catch, {:y, 0}, {:f, 1}}
          ] do
        instructions = [
          {:move, {:literal, "~s"}, {:y, 0}},
          instruction,
          {:move, {:y, 0}, {:x, 0}},
          {:call_ext, 2, @format}
        ]

        assert {instruction, instruction_signs(instructions)} == {instruction, @heavy}
      end
    end

    test "local call in the guarded function's own module" do
      for call <- [
            {:call, 2, {:io_lib, :format, 2}},
            {:call_last, 2, {:io_lib, :format, 2}, 0},
            {:call_only, 2, {:io_lib, :format, 2}}
          ] do
        from = {:io_lib, :my_fun, 1}

        assert instruction_signs([move({:literal, "~s"}, 0), call], from) == []
        assert instruction_signs([move({:literal, "~p"}, 0), call], from) == @heavy
      end
    end

    test "compiled" do
      assert erlang_signs(~S|f(X) -> io:format("~s", [X]).|) == []
      assert erlang_signs(~S|f(X) -> io:format("~p", [X]).|) == @heavy
      assert erlang_signs(~S|f(X) -> io:format(X, []).|) == @heavy
      assert erlang_signs(~S|f(X) -> io_lib:format("~s", [X], []).|) == @heavy
    end

    test "compiled, with the format picked by a case" do
      code = ~S"""
      f(X) ->
        F = case X of a -> "~s"; _ -> "~p" end,
        io:format(F, [X]).
      """

      assert erlang_signs(code) == @heavy
    end
  end

  describe "list/2, calls of a function named by its args" do
    test "apply/3 and spawn/3 with everything written out" do
      assert erlang_signs(~S|f(X) -> apply(io, format, ["~s", X]).|) == []
      assert erlang_signs(~S|f(X) -> apply(io, format, ["~p", X]).|) == @heavy
      # The module is an operand of the call that takes it as an arg.
      assert erlang_signs(~S|f(X) -> spawn(io, format, X).|) ==
               [option_by_name: :pretty_print, option: :pretty_print]
    end

    test "other functions that run a named function" do
      heavy = [option_by_name: :pretty_print, option: :pretty_print]

      assert erlang_signs(~S|f() -> timer:tc(io, format, ["~s", []]).|) ==
               [option_by_name: :pretty_print]

      assert erlang_signs(~S|f() -> timer:tc(io, format, ["~p", []]).|) == heavy
      assert erlang_signs(~S|f() -> rpc:parallel_eval([{io, format, ["~p", []]}]).|) == heavy
    end

    test "function run by another one that runs a named function" do
      heavy = [option_by_name: :pretty_print, option: :pretty_print]

      assert erlang_signs(~S|f() -> spawn(timer, tc, [io, format, ["~s", []]]).|) ==
               [option_by_name: :pretty_print]

      assert erlang_signs(~S|f() -> spawn(timer, tc, [io, format, ["~p", []]]).|) == heavy
      assert erlang_signs(~S|f() -> spawn(erlang, apply, [io, format, ["~p", []]]).|) == heavy

      # The module is in a variable, since the atom io is a sign by itself.
      by_name = [option_by_name: :pretty_print]

      assert erlang_signs(~S|f(M, X) -> spawn(timer, tc, [M, format, ["~s", X]]).|) == []
      assert erlang_signs(~S|f(M, X) -> spawn(timer, tc, [M, format, ["~p", X]]).|) == by_name
      assert erlang_signs(~S|f(M, X) -> spawn(timer, tc, [M, format, [X, []]]).|) == by_name
      assert erlang_signs(~S|f(M, X) -> spawn(timer, tc, [M, format, X]).|) == by_name
    end

    test "function named in a tuple" do
      by_name = [option_by_name: :pretty_print]

      assert erlang_signs(~S|f(M, X) -> rpc:parallel_eval([{M, format, ["~s", X]}]).|) == []
      assert erlang_signs(~S|f(M, X) -> rpc:parallel_eval([{M, format, ["~p", X]}]).|) == by_name
      assert erlang_signs(~S|f(M, X) -> rpc:parallel_eval([{M, format, [X]}]).|) == by_name

      # The code doesn't show the tuple, or the end of the list.
      assert erlang_signs(~S|f(X) -> rpc:parallel_eval([X]), format.|) == by_name
      assert erlang_signs(~S"f(M, X) -> rpc:parallel_eval([{M, format, []} | X]).") == by_name
    end

    test "module that isn't written out" do
      by_name = [option_by_name: :pretty_print]

      assert erlang_signs(~S|f(M, X) -> M:format("~s", X).|) == []
      assert erlang_signs(~S|f(M, X) -> M:format("~p", X).|) == by_name
      assert erlang_signs(~S|f(M, X) -> M:format(X, []), ok.|) == by_name
      assert erlang_signs(~S|f(M, X) -> M:format(X, X, X, X).|) == []
      assert erlang_signs(~S|f(M, X) -> apply(M, format, X).|) == by_name
      assert erlang_signs(~S|f(M, X) -> spawn(M, format, X).|) == by_name
      assert erlang_signs(~S|f(M) -> fun M:format/2.|) == by_name
      assert erlang_signs(~S|f(M, F, X) -> apply(M, F, X).|) == []
    end

    test "function name a register was matched with" do
      code = ~S|f(M, format, Args) -> apply(M, format, Args).|
      assert erlang_signs(code) == [option_by_name: :pretty_print]
    end

    test "function name that isn't known at the call" do
      instructions = [
        move({:atom, :format}, 1),
        {:label, 5},
        {:call_ext, 3, {:extfunc, :erlang, :apply, 3}}
      ]

      assert instruction_signs(instructions) == [option_by_name: :pretty_print]

      apply_instructions = [move({:literal, {:format, 1}}, 5), {:label, 5}, {:apply, 2}]
      assert instruction_signs(apply_instructions) == [option_by_name: :pretty_print]
    end
  end

  describe "list/2, lists and tuples built at run time" do
    @apply {:call_ext, 3, {:extfunc, :erlang, :apply, 3}}

    @replace [option: :replace_args]

    # The signs of apply(String, :replace, args), with args built by the given instructions in the
    # given register.
    defp replace_signs(instructions, args \\ {:x, 5}) do
      call = [
        move({:atom, String}, 0),
        move({:atom, :replace}, 1),
        {:move, args, {:x, 2}},
        @apply
      ]

      instruction_signs(instructions ++ call)
    end

    defp put_list(head, tail, dst \\ {:x, 5}), do: {:put_list, head, tail, dst}

    test "list with a computed value" do
      assert replace_signs([put_list({:x, 7}, {:literal, ["a", "b"]})]) == []
      assert replace_signs([put_list({:x, 7}, {:literal, ["", "b"]})]) == @replace

      # The computed value is the pattern.
      instructions = [put_list({:x, 7}, {:literal, ["b"]}), put_list({:x, 8}, {:x, 5})]
      assert replace_signs(instructions) == @replace
    end

    test "list built from its end" do
      build = fn pattern ->
        [
          put_list({:literal, "b"}, nil),
          put_list(pattern, {:tr, {:x, 5}, :any}),
          put_list({:x, 7}, {:x, 5})
        ]
      end

      assert replace_signs(build.({:literal, "a"})) == []
      assert replace_signs(build.({:literal, ""})) == @replace
      assert replace_signs(build.({:x, 8})) == @replace
    end

    test "list with only fixed values" do
      build = fn char ->
        [
          put_list({:integer, char}, nil, {:x, 0}),
          put_list({:integer, ?~}, {:x, 0}, {:x, 0}),
          {:call_ext, 2, @format}
        ]
      end

      assert instruction_signs(build.(?s)) == []
      assert instruction_signs(build.(?p)) == @heavy
    end

    test "list with a computed value as the arg that decides" do
      instructions = [put_list({:x, 7}, {:literal, ~c"~s"}, {:x, 0}), {:call_ext, 2, @format}]
      assert instruction_signs(instructions) == @heavy
    end

    test "list with a tail that isn't known to be a proper list" do
      for tail <- [{:x, 8}, {:literal, ["a" | "b"]}, {:literal, "a"}, {:atom, :a}] do
        instructions = [put_list({:x, 7}, tail)]
        assert {tail, replace_signs(instructions)} == {tail, @replace}

        # The register doesn't keep what it held before.
        light_args = {:move, {:literal, ["x", "a", "b"]}, {:x, 5}}
        assert {tail, replace_signs([light_args | instructions])} == {tail, @replace}
      end
    end

    test "list whose register is also its head" do
      instructions = [
        {:move, {:literal, "a"}, {:x, 5}},
        put_list({:x, 5}, {:literal, ["b"]}),
        put_list({:x, 7}, {:x, 5})
      ]

      assert replace_signs(instructions) == []
    end

    test "list kept in a y register" do
      assert replace_signs([put_list({:x, 7}, {:literal, ["a", "b"]}, {:y, 0})], {:y, 0}) == []
    end

    test "list built before a label" do
      assert replace_signs([put_list({:x, 7}, {:literal, ["a", "b"]}), {:label, 5}]) == @replace
    end

    # The signs of rpc:parallel_eval([tuple]) with the tuple built by the given instructions in x5.
    defp parallel_eval_signs(instructions) do
      call = {:call_ext, 1, {:extfunc, :rpc, :parallel_eval, 1}}
      instruction_signs(instructions ++ [put_list({:x, 5}, nil, {:x, 0}), call])
    end

    # Builds {module, replace, args} in x5.
    defp put_tuple(args, module \\ {:atom, String}),
      do: {:put_tuple2, {:x, 5}, {:list, [module, {:atom, :replace}, args]}}

    test "tuple with a computed value" do
      args = put_list({:x, 7}, {:literal, ["a", "b"]}, {:x, 6})

      assert parallel_eval_signs([args, put_tuple({:x, 6})]) == []
      assert parallel_eval_signs([args, put_tuple({:x, 8})]) == @replace

      # The module isn't known.
      assert parallel_eval_signs([args, put_tuple({:x, 6}, {:x, 8})]) == []

      assert parallel_eval_signs([args, put_tuple({:x, 9}, {:x, 8})]) ==
               [option_by_name: :replace_args]
    end

    test "tuple with only fixed values" do
      build = &put_tuple({:literal, ["x", &1, "b"]})

      assert parallel_eval_signs([build.("a")]) == []
      assert parallel_eval_signs([build.("")]) == @replace
    end

    test "tuple whose register is also one of its elements" do
      args = put_list({:x, 7}, {:literal, ["a", "b"]})
      tuple = put_tuple({:x, 5})

      assert parallel_eval_signs([args, tuple]) == []
    end

    test "tuple built before a label" do
      tuple = put_tuple({:literal, ["x", "a", "b"]})
      assert parallel_eval_signs([tuple, {:label, 5}]) == [option_by_name: :replace_args]
    end

    test "tuple changed in place" do
      tuple = put_tuple({:literal, ["x", "a", "b"]})
      change = {:set_tuple_element, {:x, 7}, {:x, 5}, 2}

      assert parallel_eval_signs([tuple, change]) == [option_by_name: :replace_args]
    end

    test "compiled" do
      code = &"f(X, Y) -> spawn('Elixir.String', replace, [X, #{&1}, <<\"b\">>]), Y."

      assert erlang_signs(code.(~S|<<"a">>|)) == []
      assert erlang_signs(code.(~S|<<>>|)) == @replace
      assert erlang_signs(code.("Y")) == @replace
    end
  end

  describe "list/2, option names" do
    test "atom in any place of the code" do
      for code <- [
            "f(\#{syntax_colors := Colors}) -> Colors.",
            "f() -> \#{limit => 5, syntax_colors => []}.",
            "f(Colors) -> \#{syntax_colors => Colors}.",
            "f(Opts, Colors) -> Opts\#{syntax_colors := Colors}.",
            "f(Opts, Colors) -> maps:put(syntax_colors, Colors, Opts).",
            "f(Colors) -> [{syntax_colors, Colors}].",
            "f(Opts) -> fun(Colors) -> Opts\#{syntax_colors := Colors} end."
          ] do
        assert {code, erlang_signs(code)} == {code, [option: :syntax_colors]}
      end
    end

    test "other terms" do
      code = ~S"""
      f() -> {"syntax_colors", <<"syntax_colors">>, syntax_color}.
      syntax_colors() -> ok.
      """

      assert erlang_signs(code) == []
    end
  end

  describe "list/2, protocols" do
    # The code erlc makes of a protocol, with the given body of format/2.
    defp protocol_signs(body, other_code \\ "'__protocol__'(module) -> ok.") do
      erlang_signs("""
      #{other_code}
      'impl_for!'(X) -> element(1, X).
      format(X, Y) -> #{body}.
      """)
    end

    test "call of a protocol's function on the implementation" do
      assert protocol_signs("('impl_for!'(X)):format(X, Y)") == []
      assert protocol_signs("M = 'impl_for!'(X), M:format(X, Y)") == []
    end

    test "other calls by name in a protocol" do
      by_name = [option_by_name: :pretty_print]

      assert protocol_signs("('impl_for!'(X)):fwrite(X, Y)") == by_name
      assert protocol_signs("X:format(X, Y)") == by_name
      assert protocol_signs("('impl_for!'(X)):format(X)") == by_name
      assert protocol_signs("Z = 'impl_for!'(X), hd(Z), Y:format(Z, X)") == by_name
    end

    test "the same call in a module that isn't a protocol" do
      assert protocol_signs("('impl_for!'(X)):format(X, Y)", "") ==
               [option_by_name: :pretty_print]
    end

    test "compiled by Elixir" do
      [{_module, binary}] =
        Code.compile_string("""
        defprotocol Hologram.Compiler.Bytecode.OptionCallsTest.Protocol do
          def format(value, other)
          def write(value)
        end
        """)

      assert beam_signs(binary) == %{}
    end
  end

  describe "list/2, values" do
    test "external fun in a literal" do
      assert erlang_signs(~S|f() -> fun io:format/2.|) == @heavy
      assert erlang_signs(~S|f() -> {a, [#{b => fun io_lib:format/2}]}.|) == @heavy
      assert erlang_signs(~S|f() -> fun io:nl/0.|) == []
    end

    if NativeRecord.supported?() do
      test "native record in a literal" do
        record = NativeRecord.from_parts(:my_records, :point, true, x: [&:io.format/2], y: 1)
        assert instruction_signs([move({:literal, record}, 0)]) == @heavy

        other_record = NativeRecord.from_parts(:my_records, :point, true, x: &:io.nl/0, y: 1)
        assert instruction_signs([move({:literal, other_record}, 0)]) == []
      end
    end

    test "local fun of a guarded function" do
      instruction = {:make_fun3, {:io_lib, :format, 2}, 0, 0, {:x, 0}, {:list, []}}

      assert instruction_signs([instruction], {:io_lib, :my_fun, 1}) == @heavy
      assert instruction_signs([instruction], {:io_lib, :fwrite, 2}) == []
    end

    test "module of a rule" do
      by_name = [option_by_name: :pretty_print]

      assert erlang_signs(~S|f() -> io.|) == by_name
      assert erlang_signs(~S|f(X) -> {X, io_lib}.|) == by_name
      assert erlang_signs(~S"f() -> {a, [#{io => 1} | b]}.") == by_name
      assert erlang_signs(~S|f(X) -> X == erl_eval.|) == [option_by_name: :qlc_query]
      assert erlang_signs(~S|f(X) -> X == erl_features.|) == [option_by_name: :unknown_feature]
      assert erlang_signs(~S|f() -> io_lib_pretty.|) == []
    end

    test "module that's only called" do
      assert erlang_signs(~S|f() -> io:nl().|) == []
    end
  end

  describe "list/2, functions made out of another one's code" do
    test "function name passed into a fun" do
      code = ~S"""
      f(M, X) -> g(fun(N) -> apply(M, N, X) end, format).
      g(F, X) -> F(X).
      """

      assert erlang_signs(code) == [option_by_name: :pretty_print]
    end

    test "function name in another function" do
      code = ~S"""
      f(M, N, X) -> apply(M, N, X).
      g() -> format.
      """

      assert erlang_signs(code) == []
    end
  end

  describe "list/2, library functions" do
    test "io_lib" do
      signs = module_signs(:io_lib)

      for function <- [
            {:format, 2},
            {:format, 3},
            {:fwrite, 2},
            {:write, 1},
            {:write, 2},
            {:write1, 4},
            {:test_modules_loaded, 3}
          ] do
        assert {function, signs[function]} == {function, []}
      end

      assert signs[{:do_format_prompt, 2}] == @heavy
    end

    test "io_lib_format" do
      signs = module_signs(:io_lib_format)

      assert Map.has_key?(signs, {:fwrite, 2})
      assert Enum.reject(signs, &match?({_function, []}, &1)) == []
    end

    # The functions Elixir evaluates code with. A new Elixir version can move their call of erl_eval to
    # another function, which would bring qlc back.
    test "erl_eval and the modules that evaluate Elixir code with it" do
      for module <- [:elixir, :elixir_erl, :erl_eval, Exception] do
        signs =
          for {function, function_signs} <- module_signs(module),
              {_kind, :qlc_query} = sign <- function_signs,
              do: {function, sign}

        assert {module, signs} == {module, []}
      end
    end

    # Code that prints errors reaches them, so one that isn't known as safe would bring qlc.
    test "the modules that format errors, which only compare names with erl_eval" do
      for module <- [:erl_error, :proc_lib] do
        signs =
          for {function, function_signs} <- module_signs(module),
              {_kind, :qlc_query} = sign <- function_signs,
              do: {function, sign}

        assert {module, signs} == {module, []}
      end
    end

    # Evaluated code reaches it, so if its check of format calls moved to a function that isn't known as
    # safe, every page that formats text would get the pretty printer.
    test "erl_lint, which names io and io_lib only to compare them or call them directly" do
      signs =
        for {function, function_signs} <- module_signs(:erl_lint),
            {:option_by_name, :pretty_print} = sign <- function_signs,
            do: {function, sign}

      assert signs == []
    end

    test "erl_features" do
      signs = module_signs(:erl_features)

      # Writing any atom loads the features, which gets the info of the ones OTP lists, in the
      # comprehension of approved/0, or of collect_features/1 in OTP 28.
      loading_signs =
        for {{name, arity}, function_signs} <- signs,
            FixedOptions.source_function(name, arity) in [
              "approved/0",
              "collect_features/1",
              "configurable/0",
              "init_features/0",
              "keywords/0"
            ],
            do: {name, function_signs}

      assert Enum.any?(loading_signs, fn {name, _signs} ->
               String.starts_with?(Atom.to_string(name), ["-approved/0-", "-collect_features/1-"])
             end)

      assert Enum.reject(loading_signs, &match?({_name, []}, &1)) == []
      assert {:option, :unknown_feature} in signs[{:short, 1}]
    end

    test "file_io_server" do
      {:file_io_server, binary, _path} = :code.get_object_code(:file_io_server)
      beam_file = BeamFile.read(binary)

      assert list(beam_file.functions, :file_io_server) == %{}

      # The same code in another module, whose calls by name count, shows which functions make them. A
      # function a new OTP version adds here has to be checked before the rule leaves it out.
      assert list(beam_file.functions, :other_module) ==
               Map.new(
                 [
                   get_chars_apply: 7,
                   get_chars_empty: 6,
                   get_chars_notempty: 6,
                   invalid_unicode_error: 4,
                   io_request: 2,
                   put_chars: 3
                 ],
                 &{&1, [option_by_name: :pretty_print]}
               )
    end

    test "file:write/2" do
      # The sign comes from its call of io:request/2.
      assert module_signs(:file)[{:write, 2}] == [option: :pretty_print]
    end
  end
end
