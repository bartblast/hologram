defmodule Hologram.Compiler.Bytecode.Instructions.CallsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  alias Hologram.Commons.SystemUtils
  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.Bytecode.Instructions
  alias Hologram.Compiler.Bytecode.Instructions.Calls
  alias Hologram.Compiler.Bytecode.Instructions.Moves
  alias Hologram.DB

  @families [Moves, Calls]

  defp beam_file(module, functions) do
    %BeamFile{
      module: module,
      exports: MapSet.new(functions, &{&1.name, &1.arity}),
      functions: functions
    }
  end

  defp function(name, arity, entry, body, location \\ nil) do
    %{name: name, arity: arity, entry: entry, fail: entry - 1, location: location, body: body}
  end

  # f/1 with the given body, and g/1, which returns its arg. Without a location it's compiled with
  # client stacktraces off, which leaves only the instructions' own JS.
  defp compile(body, location \\ nil) do
    :m
    |> beam_file([function(:f, 1, 2, body, location), function(:g, 1, 4, [:return])])
    |> Bytecode.compile(@families, stacktraces?: location != nil)
  end

  # f/1 with the given body, compiled in waiting mode, and g/1, which returns its arg. Client
  # stacktraces are off unless opts turn them on.
  defp compile_waiting(body, async_mfas \\ [], opts \\ []) do
    :m
    |> beam_file([function(:f, 1, 2, body), function(:g, 1, 4, [:return])])
    |> Bytecode.compile(
      @families,
      Keyword.merge(
        [async_mfas: MapSet.new([{:m, :f, 1} | async_mfas]), stacktraces?: false],
        opts
      )
    )
  end

  # f/1 with the given body, compiled in pausable mode, and g/1, which returns its arg. Client
  # stacktraces are on only with a location, like in compile/2.
  defp compile_pausable(body, pausable_mfas \\ [], location \\ nil) do
    :m
    |> beam_file([function(:f, 1, 2, body, location), function(:g, 1, 4, [:return])])
    |> Bytecode.compile(@families,
      pausable_mfas: MapSet.new([{:m, :f, 1} | pausable_mfas]),
      stacktraces?: location != nil
    )
  end

  # f/1 with the given body, compiled in pausable mode, unless opts say otherwise, with :aaa.bbb/1
  # and the module's own :m.port/1, which the output leaves out, as the hand ports that wait for a
  # promise. Client stacktraces are off.
  defp compile_waiting_port_call(body, opts \\ []) do
    :m
    |> beam_file([function(:f, 1, 2, body), function(:port, 1, 4, [:return])])
    |> Bytecode.compile(
      @families,
      Keyword.merge(
        [
          pausable_mfas: MapSet.new([{:m, :f, 1}]),
          skip: MapSet.new([{:port, 1}]),
          stacktraces?: false,
          waiting_ports: MapSet.new([{:aaa, :bbb, 1}, {:m, :port, 1}])
        ],
        opts
      )
    )
  end

  # f/1 with the given body, located in m.erl, and g/1, which returns its arg, with :aaa.bbb/1 as the
  # only server-only function unless opts give other ones.
  defp compile_server_only(body, opts \\ []) do
    :m
    |> beam_file([function(:f, 1, 2, body, {~c"m.erl", 9}), function(:g, 1, 4, [:return])])
    |> Bytecode.compile(
      @families,
      Keyword.merge([server_only_mfas: MapSet.new([{:aaa, :bbb, 1}])], opts)
    )
  end

  defp guard_bif?({:bif, name, {:f, label}, _args, _dst}, name), do: label > 0

  defp guard_bif?({:gc_bif, name, {:f, label}, _live, _args, _dst}, name), do: label > 0

  defp guard_bif?(_instruction, _name), do: false

  defp assert_keys(binary, keys) do
    used = instruction_keys(binary)
    assert Enum.all?(keys, &(&1 in used)), "#{inspect(keys)} not all in #{inspect(used)}"
  end

  # Asserts which functions get JS code they share with the ones they call in a cycle, when every
  # function is pausable and client stacktraces are off.
  defp assert_grouped(binary, functions) do
    beam_file = BeamFile.read(binary)
    pausable_mfas = MapSet.new(beam_file.functions, &{beam_file.module, &1.name, &1.arity})

    js =
      Bytecode.compile(beam_file, families(), pausable_mfas: pausable_mfas, stacktraces?: false)

    grouped =
      ~r/definePausableFunction\(m, "([^"]+)", (\d+), \(S\) => f\d+g\(/
      |> Regex.scan(js, capture: :all_but_first)
      |> Enum.map(&Enum.join(&1, "/"))

    assert grouped == functions
  end

  # Each 2-arity function with every pair of the terms, and each 1-arity function with every one
  # of them. The sums and differences are at, just past and far past both safe limits, and back in
  # the safe range from integers past it. The atom and the tuple are bad arguments. The terms also
  # have the given integers.
  defp arithmetic_calls(binary_names, unary_names, more_integers \\ []) do
    max = 9_007_199_254_740_991
    integers = [0, 1, -1, 5, max - 1, max, max + 1, max + 2, Integer.pow(2, 70)] ++ more_integers
    terms = Enum.uniq(integers ++ Enum.map(integers, &-/1)) ++ [0.0, -0.0, 2.5, :a, {1}]

    for(name <- binary_names, left <- terms, right <- terms, do: {name, [left, right]}) ++
      for name <- unary_names, term <- terms, do: {name, [term]}
  end

  describe "encoding" do
    test "return" do
      assert compile([:return]) ==
               normalize_newlines("""
               (() => {
               const m = "m";
               const f0 = Interpreter.defineErlangFunction(m, "f", 1, (x0) => {
               return x0;
               });
               const f1 = Interpreter.defineErlangFunction(m, "g", 1, (x0) => {
               return x0;
               });
               })();
               """)
    end

    test "call to another local function" do
      assert compile([{:call, 1, {:m, :g, 1}}, :return]) =~
               "(x0) => {\nreturn f1(x0);\n});\n"
    end

    test "call_last and call_only to another local function mark the frame" do
      for instruction <- [{:call_last, 1, {:m, :g, 1}, 2}, {:call_only, 1, {:m, :g, 1}}] do
        assert compile([instruction], {~c"m.erl", 5}) =~
                 "(x0) => {\nInterpreter.markTailCall(\"m.erl\", 5);\nreturn f1(x0);\n});\n"
      end
    end

    test "a call of arity 0 passes no args and records x0" do
      js =
        :m
        |> beam_file([
          function(:f, 0, 2, [{:call, 0, {:m, :g, 0}}, :return]),
          function(:g, 0, 4, [{:move, {:atom, :a}, {:x, 0}}, :return])
        ])
        |> Bytecode.compile(@families, stacktraces?: false)

      assert js =~ "\"f\", 0, () => {\nlet x0;\nreturn f1();\n});\n"
    end

    test "a call with several args records them" do
      js =
        :m
        |> beam_file([
          function(:f, 0, 2, [{:call, 3, {:m, :g, 3}}, :return]),
          function(:g, 3, 4, [:return])
        ])
        |> Bytecode.compile(@families, stacktraces?: false)

      assert js =~ "\"f\", 0, () => {\nlet x0, x1, x2;\nreturn f1(x0, x1, x2);\n"
    end

    test "a self tail call jumps to the entry label" do
      for instruction <- [{:call_only, 1, {:m, :f, 1}}, {:call_last, 1, {:m, :f, 1}, 1}] do
        assert compile([instruction], {~c"m.erl", 5}) =~
                 normalize_newlines("""
                 (x0) => {
                 let label = 2;
                 body: for (;;) {
                 switch (label) {
                 case 2:
                 {label = 2; continue body;}
                 }
                 }
                 });
                 """)
      end
    end

    test "a tail call to a same-named function of another arity is a plain call" do
      js =
        :m
        |> beam_file([
          function(:f, 1, 2, [{:call_only, 2, {:m, :f, 2}}]),
          function(:f, 2, 4, [:return])
        ])
        |> Bytecode.compile(@families)

      assert js =~
               "(x0) => {\nlet x1;\nInterpreter.markTailCall(null, null);\nreturn f1(x0, x1);\n});\n"
    end

    # erlang:is_builtin/3 holds for erts_debug:copy_shared/2, so it has no JS name.
    test "a local call to a function the BEAM implements in C goes through the module proxy" do
      js =
        :erts_debug
        |> beam_file([
          function(:f, 2, 2, [{:call, 2, {:erts_debug, :copy_shared, 2}}, :return]),
          function(:copy_shared, 2, 4, [:return])
        ])
        |> Bytecode.compile(@families, stacktraces?: false)

      assert js =~ ~s/\nreturn Erlang_Erts_Debug["copy_shared\/2"](x0, x1);\n/
    end

    test "a local tail call to a function the BEAM implements in C keeps the frame" do
      js =
        :erts_debug
        |> beam_file([
          function(:f, 2, 2, [
            {:line, [{:location, ~c"erts_debug.erl", 5}]},
            {:call_only, 2, {:erts_debug, :copy_shared, 2}}
          ]),
          function(:copy_shared, 2, 4, [:return])
        ])
        |> Bytecode.compile(@families)

      assert js =~
               ~s/\nInterpreter.setFrameLocation("erts_debug.erl", 5);\n/ <>
                 ~s/return Erlang_Erts_Debug["copy_shared\/2"](x0, x1);\n/
    end

    test "a call writes the location first and a tail call marks the frame with it" do
      js = compile([{:call, 1, {:m, :g, 1}}, {:call_only, 1, {:m, :g, 1}}], {~c"dir/m.erl", 7})

      assert js =~
               ~s/(x0) => {\nInterpreter.setFrameLocation("dir\/m.erl", 7);\nx0 = f1(x0);\n/ <>
                 ~s/Interpreter.markTailCall("dir\/m.erl", 7, 1);\nreturn f1(x0);\n});\n/
    end

    test "a line instruction sets the location of the calls after it" do
      body = [
        {:line, [{:location, ~c"m.erl", 3}]},
        {:call, 1, {:m, :g, 1}},
        {:line, []},
        {:call, 1, {:m, :g, 1}},
        :return
      ]

      assert compile(body, {~c"m.erl", 1}) =~
               ~s/(x0) => {\nInterpreter.setFrameLocation("m.erl", 3);\nx0 = f1(x0);\n/ <>
                 "Interpreter.setFrameLocation(null, null);\nx0 = f1(x0);\nreturn x0;\n});\n"
    end

    test "call_ext" do
      assert compile([{:call_ext, 1, {:extfunc, :lists, :reverse, 1}}, :return]) =~
               ~s/(x0) => {\nreturn (globalThis.Erlang_Lists ?? Interpreter.missingModule("lists"))["reverse\/1"](x0);\n});\n/
    end

    test "call_ext_last and call_ext_only" do
      for instruction <- [
            {:call_ext_last, 1, {:extfunc, :lists, :reverse, 1}, 2},
            {:call_ext_only, 1, {:extfunc, :lists, :reverse, 1}}
          ] do
        assert compile([instruction], {~c"m.erl", 5}) =~
                 ~s/(x0) => {\nInterpreter.markTailCall("m.erl", 5);\n/ <>
                   ~s/return (globalThis.Erlang_Lists ?? Interpreter.missingModule("lists"))["reverse\/1"](x0);\n});\n/
      end
    end

    test "an external call to an Elixir module" do
      assert compile([{:call_ext_only, 1, {:extfunc, :"Elixir.Enum", :reverse, 1}}]) =~
               ~s/\nreturn (globalThis.Elixir_Enum ?? Interpreter.missingModule("Elixir.Enum"))["reverse\/1"](x0);\n/
    end

    test "an external call to a function whose name needs escaping, with several args" do
      assert compile([{:call_ext, 2, {:extfunc, :erlang, :"=:=", 2}}, :return]) =~
               ~s/(x0) => {\nlet x1;\nreturn Erlang["=:=\/2"](x0, x1);\n/
    end

    test "an external call of arity 0 passes no args and records x0" do
      js =
        :m
        |> beam_file([
          function(:f, 0, 2, [{:call_ext, 0, {:extfunc, :erlang, :self, 0}}, :return])
        ])
        |> Bytecode.compile(@families, stacktraces?: false)

      assert js =~ ~s/"f", 0, () => {\nlet x0;\nreturn Erlang["self\/0"]();\n});\n/
    end

    test "an external call writes the location first when it is set" do
      body = [
        {:call_ext, 1, {:extfunc, :lists, :reverse, 1}},
        {:call_ext_only, 1, {:extfunc, :lists, :reverse, 1}}
      ]

      assert compile(body, {~c"m.erl", 9}) =~
               ~s/(x0) => {\nInterpreter.setFrameLocation("m.erl", 9);\n/ <>
                 ~s/x0 = (globalThis.Erlang_Lists ?? Interpreter.missingModule("lists"))["reverse\/1"](x0);\n/ <>
                 ~s/Interpreter.markTailCall("m.erl", 9, 1);\n/ <>
                 ~s/return (globalThis.Erlang_Lists ?? Interpreter.missingModule("lists"))["reverse\/1"](x0);\n});\n/
    end

    test "an external tail call to a BIF writes the location and keeps the frame" do
      assert compile([{:call_ext_only, 1, {:extfunc, :erlang, :atom_to_list, 1}}], {~c"m.erl", 9}) =~
               ~s/(x0) => {\nInterpreter.setFrameLocation("m.erl", 9);\n/ <>
                 ~s/return Erlang["atom_to_list\/1"](x0);\n});\n/
    end

    test "an external tail call to a BIF with client stacktraces off writes no location" do
      assert compile([{:call_ext_only, 1, {:extfunc, :erlang, :atom_to_list, 1}}]) =~
               ~s/(x0) => {\nreturn Erlang["atom_to_list\/1"](x0);\n});\n/
    end

    test "calls to erlang:yield/0 call the port" do
      assert compile([{:call_ext, 0, {:extfunc, :erlang, :yield, 0}}, :return]) =~
               ~s/\nreturn Erlang["yield\/0"]();\n/

      assert compile([{:call_ext_only, 0, {:extfunc, :erlang, :yield, 0}}]) =~
               ~s/(x0) => {\nreturn Erlang["yield\/0"]();\n});\n/
    end

    test "an external tail call to erlang:apply/2,3 marks the frame" do
      assert compile([{:call_ext_only, 2, {:extfunc, :erlang, :apply, 2}}], {~c"m.erl", 9}) =~
               ~s/\nInterpreter.markTailCall("m.erl", 9);\nreturn Erlang["apply\/2"](/

      assert compile([{:call_ext_only, 3, {:extfunc, :erlang, :apply, 3}}], {~c"m.erl", 9}) =~
               ~s/\nInterpreter.markTailCall("m.erl", 9);\nreturn Interpreter.applySync(/
    end

    test "a call to erlang:error/1,2,3 passes the function that raises" do
      for {arity, args} <- [{1, "x0"}, {2, "x0, x1"}, {3, "x0, x1, x2"}] do
        mfa = {:extfunc, :erlang, :error, arity}

        assert compile([{:call_ext, arity, mfa}, :return]) =~
                 ~s/\nreturn Erlang["error\/#{arity}"](#{args}, [m, "f", 1]);\n/

        for instruction <- [{:call_ext_last, arity, mfa, 2}, {:call_ext_only, arity, mfa}] do
          assert compile([instruction]) =~
                   ~s/\nreturn Erlang["error\/#{arity}"](#{args}, [m, "f", 1]);\n/
        end
      end
    end

    test "a call to erlang:error/1 in a lambda passes the lambda's own function" do
      js =
        """
        -module(calls_test_lambda_raiser).
        -export([f/1]).
        f(X) -> fun(Y, Z) -> erlang:error({X, Y, Z}) end.
        """
        |> compile_erlang()
        |> BeamFile.read()
        |> Bytecode.compile(Bytecode.families(), [])

      assert js =~ ~s/[m, "-f\/1-fun-0-", 3]);/
    end

    test "a call to erlang:error/1 passes names that need escaping" do
      js =
        :"Elixir.My\"Module"
        |> beam_file([
          function(:"f\"g", 1, 2, [{:call_ext_only, 1, {:extfunc, :erlang, :error, 1}}])
        ])
        |> Bytecode.compile(@families)

      assert js =~ ~S/(x0, [m, "f\"g", 1]);/
    end

    test "a call to a server-only function raises an error naming the caller" do
      js =
        compile(
          [{:call_ext, 2, {:extfunc, DB, :sql, 2}}, {:call, 1, {:m, :g, 1}}, :return],
          {~c"m.erl", 9}
        )

      assert js =~ ~s/const c0 = Type.atom("Elixir.Hologram.DB");\n/

      assert js =~
               ~s/(x0) => {\nlet x1;\nInterpreter.setFrameLocation("m.erl", 9);\n/ <>
                 ~s/x0 = Interpreter.raiseServerOnlyCallError(c0, "sql", [x0, x1], ":m.f\/1");\n/
    end

    test "a tail call to a server-only function keeps the frame, since the caller raises" do
      for instruction <- [
            {:call_ext_last, 1, {:extfunc, DB, :sql!, 1}, 2},
            {:call_ext_only, 1, {:extfunc, DB, :sql!, 1}}
          ] do
        assert compile([instruction], {~c"m.erl", 9}) =~
                 ~s/(x0) => {\nInterpreter.setFrameLocation("m.erl", 9);\n/ <>
                   ~s/return Interpreter.raiseServerOnlyCallError(c0, "sql!", [x0], ":m.f\/1");\n});\n/
      end
    end

    test "a call to a server-only function of arity 0 passes no args" do
      assert compile([{:call_ext, 0, {:extfunc, DB, :schema_name, 0}}, :return]) =~
               ~s/\nreturn Interpreter.raiseServerOnlyCallError(c0, "schema_name", [], ":m.f\/1");\n/
    end

    test "a server-only call in an anonymous function or a comprehension names the function around it" do
      js =
        """
        -module('Elixir.Aaa.Bbb').
        -export([action/3, list/1]).
        action(X, _, _) -> fun(Y) -> 'Elixir.Hologram.DB':sql(X, Y) end.
        list(Xs) -> [{'Elixir.Hologram.DB':sql(X)} || X <- Xs].
        """
        |> compile_erlang()
        |> BeamFile.read()
        |> Bytecode.compile(Bytecode.families(), [])

      assert js =~ ~s/"-action\/3-fun-0-"/
      assert js =~ ~r/raiseServerOnlyCallError\(c\d+, "sql", \[[^\]]+\], "Aaa.Bbb.action\/3"\)/

      assert js =~ ~s/"-list\/1-lc$^0\/1-0-"/
      assert js =~ ~r/raiseServerOnlyCallError\(c\d+, "sql", \[[^\]]+\], "Aaa.Bbb.list\/1"\)/
    end

    test "a server-only call records only the call, not its module as one the code names" do
      beam_file = beam_file(Aaa.Bbb, [function(:f, 1, 2, [:return])])
      module_context = Context.new(beam_file, MapSet.new(), MapSet.new())
      [f] = beam_file.functions

      for mode <- [:plain, :waiting, :pausable],
          instruction <- [
            {:call_ext, 1, {:extfunc, DB, :sql, 1}},
            {:call_ext_only, 1, {:extfunc, DB, :sql, 1}}
          ] do
        {_js, context} =
          Calls.encode(instruction, Context.for_function(module_context, f, mode))

        assert context.calls == MapSet.new([{DB, :sql, 1}])
      end
    end

    test "a call to a function of the given server-only set raises an error naming the caller" do
      for {instruction, result_js} <- [
            {{:call_ext, 1, {:extfunc, :aaa, :bbb, 1}}, "x0 ="},
            {{:call_ext_last, 1, {:extfunc, :aaa, :bbb, 1}, 2}, "return"},
            {{:call_ext_only, 1, {:extfunc, :aaa, :bbb, 1}}, "return"}
          ] do
        assert compile_server_only([instruction, :return]) =~
                 ~s/(x0) => {\nInterpreter.setFrameLocation("m.erl", 9);\n/ <>
                   ~s/#{result_js} Interpreter.raiseServerOnlyCallError(c0, "bbb", [x0], ":m.f\/1");\n/
      end
    end

    test "a call to a function of the module that is skipped and in the given server-only set raises" do
      for {instruction, result_js} <- [
            {{:call, 1, {:m, :g, 1}}, "x0 ="},
            {{:call_last, 1, {:m, :g, 1}, 2}, "return"},
            {{:call_only, 1, {:m, :g, 1}}, "return"}
          ] do
        js =
          compile_server_only([instruction, :return],
            server_only_mfas: MapSet.new([{:m, :g, 1}]),
            skip: MapSet.new([{:g, 1}])
          )

        assert js =~
                 ~s/(x0) => {\nInterpreter.setFrameLocation("m.erl", 9);\n/ <>
                   ~s/#{result_js} Interpreter.raiseServerOnlyCallError(c0, "g", [x0], ":m.f\/1");\n/
      end
    end

    test "the given server-only set replaces the default one" do
      js = compile_server_only([{:call_ext, 1, {:extfunc, DB, :sql, 1}}, :return])

      refute js =~ "raiseServerOnlyCallError"
      assert js =~ ~s/["sql\/1"](x0)/
    end

    test "an external call to erlang:apply/3 raises for a promise" do
      assert compile([{:call_ext, 3, {:extfunc, :erlang, :apply, 3}}, :return]) =~
               ~s/\nreturn Interpreter.applySync(x0, x1, x2);\n/
    end

    test "apply" do
      assert compile([{:apply, 1}, :return], {~c"m.erl", 4}) =~
               ~s/(x0) => {\nlet x1, x2;\nInterpreter.setFrameLocation("m.erl", 4);\n/ <>
                 ~s/x0 = Interpreter.applySync(x1, x2, Type.list([x0]));\nreturn x0;\n});\n/
    end

    test "apply_last marks the frame" do
      assert compile([{:apply_last, 1, 2}], {~c"m.erl", 4}) =~
               ~s/(x0) => {\nlet x1, x2;\nInterpreter.markTailCall("m.erl", 4);\n/ <>
                 ~s/return Interpreter.applySync(x1, x2, Type.list([x0]));\n});\n/
    end

    test "apply with no args" do
      assert compile([{:apply, 0}, :return]) =~
               ~s/\nreturn Interpreter.applySync(x0, x1, Type.list([]));\n/
    end

    test "frame instructions leave no output and no blank line" do
      body = [
        {:allocate, 1, 1},
        {:allocate_zero, 1, 1},
        {:allocate_heap, 1, 2, 1},
        {:allocate_heap_zero, 1, 2, 1},
        {:test_heap, 2, 1},
        {:test_heap, {:alloc, [words: 2, floats: 1]}, 1},
        {:init_yregs, {:list, [{:y, 0}]}},
        {:deallocate, 1},
        :return
      ]

      assert compile(body) =~ "(x0) => {\nreturn x0;\n});\n"
    end

    test "trim moves the remaining y registers down" do
      assert compile([{:trim, 2, 2}, :return]) =~
               "(x0) => {\nlet y0, y1, y2, y3;\ny0 = y2; y1 = y3;\nreturn x0;\n});\n"
    end

    test "trim with nothing remaining leaves no output" do
      assert compile([{:trim, 1, 0}, :return]) =~ "(x0) => {\nreturn x0;\n});\n"
    end

    test "bif0 writes no location" do
      assert compile([{:bif, :node, :nofail, [], {:x, 0}}, :return], {~c"m.erl", 5}) =~
               ~s/(x0) => {\nreturn Erlang["node\/0"]();\n});\n/
    end

    test "bif in a body writes the location first" do
      body = [{:bif, :element, {:f, 0}, [{:integer, 1}, {:x, 0}], {:x, 1}}, :return]

      assert compile(body, {~c"m.erl", 6}) =~
               ~s/(x0) => {\nlet x1;\nInterpreter.setFrameLocation("m.erl", 6);\n/ <>
                 ~s/x1 = Erlang["element\/2"](c0, x0);\nreturn x0;\n});\n/
    end

    test "bif in a body with client stacktraces off" do
      assert compile([{:bif, :length, {:f, 0}, [{:x, 0}], {:x, 0}}, :return]) =~
               ~s/(x0) => {\nreturn Erlang["length\/1"](x0);\n});\n/
    end

    test "bif with a fail label jumps there when its arguments fail the check" do
      body = [
        {:bif, :length, {:f, 3}, [{:x, 0}], {:x, 1}},
        :return,
        {:label, 3},
        {:move, {:atom, :short}, {:x, 0}},
        :return
      ]

      assert compile(body, {~c"m.erl", 7}) =~
               ~s/case 2:\nif (!(Type.isProperList(x0))) {label = 3; continue body;}\n/ <>
                 ~s/x1 = Erlang["length\/1"](x0);\nreturn x0;\ncase 3:\n/
    end

    test "bif with a fail label and a literal index checks the tuple's size" do
      body = [
        {:bif, :element, {:f, 3}, [{:integer, 2}, {:tr, {:x, 0}, :any}], {:x, 1}},
        :return,
        {:label, 3},
        :return
      ]

      js = compile(body)

      assert js =~
               ~s/case 2:\nif (!(Type.isTuple(x0) && Type.tupleSize(x0) >= 2)) / <>
                 ~s/{label = 3; continue body;}\nx1 = Erlang["element\/2"](c0, x0);\n/

      refute js =~ "try {"
    end

    test "bif with a fail label and a register index checks the index and the tuple" do
      body = [
        {:bif, :element, {:f, 3}, [{:y, 0}, {:x, 0}], {:x, 1}},
        :return,
        {:label, 3},
        :return
      ]

      assert compile(body) =~
               "\nif (!(Type.isInteger(y0) && Type.isTuple(x0) && " <>
                 "y0 >= 1 && y0 <= Type.tupleSize(x0))) {label = 3; continue body;}\n" <>
                 ~s/x1 = Erlang["element\/2"](y0, x0);\n/
    end

    test "bif with a fail label and a literal that fails the check only jumps" do
      body = [
        {:bif, :hd, {:f, 3}, [{:atom, :a}], {:x, 1}},
        :return,
        {:label, 3},
        :return
      ]

      js = compile(body)

      assert js =~ "case 2:\n{label = 3; continue body;}\nreturn x0;\n"
      refute js =~ "hd"
      refute js =~ "const c0"
    end

    test "bif with a fail label and literals that pass the check has no check" do
      body = [
        {:bif, :element, {:f, 3}, [{:integer, 1}, {:literal, {:a}}], {:x, 1}},
        :return,
        {:label, 3},
        :return
      ]

      js = compile(body)

      assert js =~ ~s/case 2:\nx1 = Erlang["element\/2"](c0, c1);\nreturn x0;\n/
      refute js =~ "if (!("
      refute js =~ "try {"
    end

    test "bif with a fail label and a check of the types only keeps the try after it" do
      body = [
        {:gc_bif, :float, {:f, 3}, 1, [{:x, 0}], {:x, 1}},
        :return,
        {:label, 3},
        :return
      ]

      assert compile(body) =~
               "case 2:\nif (!(Type.isNumber(x0))) {label = 3; continue body;}\n" <>
                 ~s/try { x1 = Erlang["float\/1"](x0); } catch (error) { / <>
                 "if (!(error instanceof HologramBoxedError)) throw error; " <>
                 "{label = 3; continue body;} }\n"
    end

    test "bif with a fail label and literals that pass a check of the types only keeps the try" do
      body = [
        {:gc_bif, :float, {:f, 3}, 1, [{:integer, 1}], {:x, 1}},
        :return,
        {:label, 3},
        :return
      ]

      js = compile(body)

      assert js =~
               ~s/case 2:\ntry { x1 = Erlang["float\/1"](c0); } catch (error) { / <>
                 "if (!(error instanceof HologramBoxedError)) throw error; " <>
                 "{label = 3; continue body;} }\n"

      refute js =~ "Type.is"
    end

    test "bif with a fail label and binary_part/3 checks the range and has no try" do
      body = [
        {:bif, :binary_part, {:f, 3}, [{:x, 0}, {:integer, 1}, {:x, 2}], {:x, 1}},
        :return,
        {:label, 3},
        :return
      ]

      js = compile(body)

      assert js =~
               "case 2:\nif (!(Type.isBinary(x0) && Type.isInteger(x2) && " <>
                 "1 <= Bitstring.byteCount(x0) && x2 >= -1 && " <>
                 "x2 <= Bitstring.byteCount(x0) - 1)) {label = 3; continue body;}\n" <>
                 ~s/x1 = Erlang["binary_part\/3"](x0, c0, x2);\nreturn x0;\n/

      refute js =~ "try {"
    end

    test "bif with a fail label and binary_part/3 out of a literal binary only jumps" do
      body = [
        {:bif, :binary_part, {:f, 3}, [{:literal, "abc"}, {:integer, 2}, {:integer, 2}], {:x, 1}},
        :return,
        {:label, 3},
        :return
      ]

      js = compile(body)

      assert js =~ "case 2:\n{label = 3; continue body;}\nreturn x0;\n"
      refute js =~ "binary_part"
      refute js =~ "const c0"
    end

    test "gc_bif in a body writes the location first" do
      body = [{:gc_bif, :+, {:f, 0}, 2, [{:x, 0}, {:integer, 1}], {:x, 0}}, :return]

      assert compile(body, {~c"m.erl", 8}) =~
               ~s/(x0) => {\nInterpreter.setFrameLocation("m.erl", 8);\n/ <>
                 ~s/x0 = typeof x0 === "number" && Number.isSafeInteger(x0 + 1) ? x0 + 1 : / <>
                 ~s/Erlang["+\/2"](x0, 1);\nreturn x0;\n});\n/
    end

    test "gc_bif with a fail label" do
      body = [
        {:gc_bif, :length, {:f, 3}, 1, [{:x, 0}], {:x, 0}},
        :return,
        {:label, 3},
        :return
      ]

      assert compile(body) =~
               ~s/case 2:\nif (!(Type.isProperList(x0))) {label = 3; continue body;}\n/ <>
                 ~s/x0 = Erlang["length\/1"](x0);\n/
    end

    test "bif with a fail label at the func_info label raises function_clause" do
      body = [{:bif, :length, {:f, 1}, [{:x, 0}], {:x, 0}}, :return]

      assert compile(body) =~
               "\nif (!(Type.isProperList(x0))) " <>
                 ~s/return Interpreter.raiseFunctionClause(m, "f", [x0]);\n/ <>
                 ~s/x0 = Erlang["length\/1"](x0);\n/
    end

    test "bif whose name needs escaping" do
      body = [{:bif, :"=:=", {:f, 0}, [{:x, 0}, {:literal, "a"}], {:x, 0}}, :return]
      assert compile(body) =~ ~s/\nreturn Erlang["=:=\/2"](x0, c0);\n/
    end

    test "exact comparison bifs with an integer literal compare in place" do
      for {name, op} <- ["=:=": "===", "=/=": "!=="],
          {args, left, right} <- [
            {[{:x, 0}, {:integer, 0}], "x0", "0"},
            {[{:tr, {:y, 1}, :any}, {:integer, -5}], "y1", "-5"},
            {[{:integer, 5}, {:x, 0}], "x0", "5"},
            {[{:x, 0}, {:integer, 9_007_199_254_740_992}], "x0", "9007199254740992n"}
          ] do
        js = compile([{:bif, name, {:f, 0}, args, {:x, 0}}, :return])

        assert js =~ "\nreturn Type.boolean(#{left} #{op} #{right});\n"
        refute js =~ "const c0"
      end
    end

    test "exact comparison bifs with an atom compare in place" do
      for {name, op} <- ["=:=": "===", "=/=": "!=="] do
        assert compile([{:bif, name, {:f, 0}, [{:x, 0}, {:atom, :a}], {:x, 0}}, :return]) =~
                 "\nreturn Type.boolean(x0 #{op} c0);\n"
      end
    end

    test "exact comparison bifs with nonode@nohost match the client's node name too" do
      for {name, condition} <- [
            "=:=": "(x0 === c0 || x0 === c1)",
            "=/=": "(x0 !== c0 && x0 !== c1)"
          ] do
        body = [{:bif, name, {:f, 0}, [{:x, 0}, {:atom, :nonode@nohost}], {:x, 0}}, :return]
        assert compile(body) =~ "\nreturn Type.boolean(#{condition});\n"
      end
    end

    test "exact comparison bifs with an empty list or a small tuple compare in place" do
      tuple_check =
        "Type.isTupleOfSize(x0, 2) && " <>
          "Type.tupleGet(x0, 0) === c0 && Type.tupleGet(x0, 1) === 0"

      for {name, constant, condition} <- [
            {:"=:=", nil, "Type.isEmptyList(x0)"},
            {:"=/=", nil, "!Type.isEmptyList(x0)"},
            {:"=:=", {:literal, {:num, 0}}, tuple_check},
            {:"=/=", {:literal, {:num, 0}}, "!(#{tuple_check})"}
          ] do
        assert compile([{:bif, name, {:f, 0}, [{:x, 0}, constant], {:x, 0}}, :return]) =~
                 "\nreturn Type.boolean(#{condition});\n"
      end
    end

    test "ordering bifs call the comparison helpers" do
      for {name, helper} <- [<: "isLess", >=: "isAtLeast"],
          {args, args_js} <- [
            {[{:x, 0}, {:y, 1}], "x0, y1"},
            {[{:tr, {:x, 0}, :any}, {:integer, 5}], "x0, 5"},
            {[{:integer, 5}, {:x, 0}], "5, x0"},
            {[{:x, 0}, {:integer, -5}], "x0, -5"}
          ] do
        js = compile([{:bif, name, {:f, 0}, args, {:x, 0}}, :return], {~c"m.erl", 9})

        assert js =~
                 ~s/\nInterpreter.setFrameLocation("m.erl", 9);\n/ <>
                   "x0 = Type.boolean(Interpreter.#{helper}(#{args_js}));\nreturn x0;\n"

        refute js =~ "const c0"
      end
    end

    test "ordering bifs still count as calls of their functions" do
      for name <- [:<, :>=], operand <- [{:x, 0}, {:integer, 5}, {:float, 1.5}] do
        body = [{:bif, name, {:f, 0}, [{:x, 0}, operand], {:x, 0}}, :return]

        calls =
          :m
          |> beam_file([function(:f, 1, 2, body)])
          |> Bytecode.list_calls(@families)

        assert calls == %{{:f, 1} => MapSet.new([{:erlang, name, 2}])}
      end
    end

    test "an ordering bif with a fail label keeps the try" do
      body = [
        {:bif, :<, {:f, 3}, [{:x, 0}, {:integer, 5}], {:x, 1}},
        :return,
        {:label, 3},
        :return
      ]

      assert compile(body) =~
               "\ntry { x1 = Type.boolean(Interpreter.isLess(x0, 5)); } catch (error) { " <>
                 "if (!(error instanceof HologramBoxedError)) throw error; " <>
                 "{label = 3; continue body;} }\n"
    end

    test "ordering bifs with a literal that isn't a small integer take a constant" do
      for {name, helper} <- [<: "isLess", >=: "isAtLeast"],
          literal <- [{:integer, 9_007_199_254_740_992}, {:float, 1.5}] do
        assert compile([{:bif, name, {:f, 0}, [{:x, 0}, literal], {:x, 0}}, :return]) =~
                 "\nreturn Type.boolean(Interpreter.#{helper}(x0, c0));\n"
      end
    end

    test "gc_bif + and - compute small integers in place" do
      for name <- [:+, :-],
          {args, check, left, right} <- [
            {[{:x, 0}, {:y, 1}], ~s/typeof x0 === "number" && typeof y1 === "number"/, "x0",
             "y1"},
            {[{:tr, {:x, 0}, :any}, {:integer, 5}], ~s/typeof x0 === "number"/, "x0", "5"},
            {[{:integer, 5}, {:x, 0}], ~s/typeof x0 === "number"/, "5", "x0"},
            {[{:x, 0}, {:integer, -5}], ~s/typeof x0 === "number"/, "x0", "-5"}
          ] do
        js = compile([{:gc_bif, name, {:f, 0}, 2, args, {:x, 0}}, :return])
        result = "#{left} #{name} #{right}"

        assert js =~
                 "\nreturn #{check} && Number.isSafeInteger(#{result}) ? #{result} : " <>
                   ~s/Erlang["#{name}\/2"](#{left}, #{right});\n/

        refute js =~ "const c0"
      end
    end

    test "gc_bif + and - with a fail label check the types and keep the try" do
      for name <- [:+, :-] do
        body = [
          {:gc_bif, name, {:f, 3}, 1, [{:x, 0}, {:integer, 5}], {:x, 1}},
          :return,
          {:label, 3},
          :return
        ]

        assert compile(body) =~
                 "\nif (!(Type.isNumber(x0))) {label = 3; continue body;}\n" <>
                   ~s/try { x1 = typeof x0 === "number" && / <>
                   "Number.isSafeInteger(x0 #{name} 5) ? x0 #{name} 5 : " <>
                   ~s/Erlang["#{name}\/2"](x0, 5); } catch (error) { / <>
                   "if (!(error instanceof HologramBoxedError)) throw error; " <>
                   "{label = 3; continue body;} }\n"
      end
    end

    test "gc_bif + and - with a literal that isn't a small integer keep the call" do
      for name <- [:+, :-], literal <- [{:integer, 9_007_199_254_740_992}, {:float, 1.5}] do
        body = [{:gc_bif, name, {:f, 0}, 1, [{:x, 0}, literal], {:x, 0}}, :return]
        assert compile(body) =~ ~s/\nreturn Erlang["#{name}\/2"](x0, c0);\n/
      end
    end

    test "gc_bif unary - keeps the call" do
      body = [{:gc_bif, :-, {:f, 0}, 1, [{:x, 0}], {:x, 0}}, :return]
      assert compile(body) =~ ~s/\nreturn Erlang["-\/1"](x0);\n/
    end

    test "gc_bif * computes small integers in place" do
      for {args, check, left, right} <- [
            {[{:x, 0}, {:y, 1}], ~s/typeof x0 === "number" && typeof y1 === "number"/, "x0",
             "y1"},
            {[{:tr, {:x, 0}, :any}, {:integer, 5}], ~s/typeof x0 === "number"/, "x0", "5"},
            {[{:integer, 5}, {:x, 0}], ~s/typeof x0 === "number"/, "5", "x0"},
            {[{:x, 0}, {:integer, -5}], ~s/typeof x0 === "number"/, "x0", "-5"}
          ] do
        js = compile([{:gc_bif, :*, {:f, 0}, 2, args, {:x, 0}}, :return])
        result = "#{left} * #{right}"

        assert js =~
                 "\nreturn #{check} && Number.isSafeInteger(#{result}) ? #{result} + 0 : " <>
                   ~s/Erlang["*\/2"](#{left}, #{right});\n/

        refute js =~ "const c0"
      end
    end

    test "gc_bif div and rem by a small integer literal compute small integers in place" do
      for {dividend, reg} <- [{{:x, 0}, "x0"}, {{:tr, {:y, 1}, :any}, "y1"}],
          divisor <- [7, -7],
          {name, result} <- [
            div: "(#{reg} - (#{reg} % #{divisor})) / #{divisor} + 0",
            rem: "(#{reg} % #{divisor}) + 0"
          ] do
        body = [{:gc_bif, name, {:f, 0}, 1, [dividend, {:integer, divisor}], {:x, 0}}, :return]
        js = compile(body)

        assert js =~
                 ~s/\nreturn typeof #{reg} === "number" ? #{result} : / <>
                   ~s/Erlang["#{name}\/2"](#{reg}, #{divisor});\n/

        refute js =~ "const c0"
      end
    end

    test "gc_bif * with a fail label checks the types and keeps the try" do
      body = [
        {:gc_bif, :*, {:f, 3}, 1, [{:x, 0}, {:integer, 5}], {:x, 1}},
        :return,
        {:label, 3},
        :return
      ]

      assert compile(body) =~
               "\nif (!(Type.isNumber(x0))) {label = 3; continue body;}\n" <>
                 ~s/try { x1 = typeof x0 === "number" && Number.isSafeInteger(x0 * 5) ? / <>
                 ~s/x0 * 5 + 0 : Erlang["*\/2"](x0, 5); } catch (error) { / <>
                 "if (!(error instanceof HologramBoxedError)) throw error; " <>
                 "{label = 3; continue body;} }\n"
    end

    test "gc_bif / with a fail label checks the divisor too and keeps the try" do
      body = [
        {:gc_bif, :/, {:f, 3}, 2, [{:x, 0}, {:x, 1}], {:x, 1}},
        :return,
        {:label, 3},
        :return
      ]

      assert compile(body) =~
               "\nif (!(Type.isNumber(x0) && Type.isNumber(x1) && " <>
                 "(Type.isFloat(x1) ? Type.floatToNumber(x1) !== 0 : x1 !== 0))) " <>
                 "{label = 3; continue body;}\n" <>
                 ~s/try { x1 = Erlang["\/\/2"](x0, x1); } catch (error) { / <>
                 "if (!(error instanceof HologramBoxedError)) throw error; " <>
                 "{label = 3; continue body;} }\n"
    end

    test "gc_bif / by a literal zero with a fail label only jumps" do
      for divisor <- [{:integer, 0}, {:float, 0.0}, {:float, -0.0}] do
        body = [
          {:gc_bif, :/, {:f, 3}, 1, [{:x, 0}, divisor], {:x, 1}},
          :return,
          {:label, 3},
          :return
        ]

        js = compile(body)

        assert js =~ "case 2:\n{label = 3; continue body;}\nreturn x0;\n"
        refute js =~ "Erlang["
        refute js =~ "const c0"
      end
    end

    test "gc_bif div and rem by a nonzero literal with a fail label check the dividend only" do
      for {name, in_place} <- [div: "(x0 - (x0 % 5)) / 5 + 0", rem: "(x0 % 5) + 0"] do
        body = [
          {:gc_bif, name, {:f, 3}, 1, [{:x, 0}, {:integer, 5}], {:x, 1}},
          :return,
          {:label, 3},
          :return
        ]

        js = compile(body)

        assert js =~
                 "\nif (!(Type.isInteger(x0))) {label = 3; continue body;}\n" <>
                   ~s/x1 = typeof x0 === "number" ? #{in_place} : / <>
                   ~s/Erlang["#{name}\/2"](x0, 5);\nreturn x0;\n/

        refute js =~ "try {"
      end
    end

    test "gc_bif div and rem by a literal 0 with a fail label only jump" do
      for name <- [:div, :rem] do
        body = [
          {:gc_bif, name, {:f, 3}, 1, [{:x, 0}, {:integer, 0}], {:x, 1}},
          :return,
          {:label, 3},
          :return
        ]

        js = compile(body)

        assert js =~ "case 2:\n{label = 3; continue body;}\nreturn x0;\n"
        refute js =~ "Erlang["
        refute js =~ "const c0"
      end
    end

    test "gc_bif *, div and rem with a literal that isn't a small integer keep the call" do
      for name <- [:*, :div, :rem],
          literal <- [{:integer, 9_007_199_254_740_992}, {:float, 1.5}] do
        body = [{:gc_bif, name, {:f, 0}, 1, [{:x, 0}, literal], {:x, 0}}, :return]
        assert compile(body) =~ ~s/\nreturn Erlang["#{name}\/2"](x0, c0);\n/
      end
    end

    test "gc_bif div and rem by a register or 0 keep the call" do
      for name <- [:div, :rem],
          {args, args_js} <- [
            {[{:x, 0}, {:x, 1}], "x0, x1"},
            {[{:integer, 5}, {:x, 0}], "c0, x0"},
            {[{:x, 0}, {:integer, 0}], "x0, c0"}
          ] do
        body = [{:gc_bif, name, {:f, 0}, 2, args, {:x, 0}}, :return]
        assert compile(body) =~ ~s/\nreturn Erlang["#{name}\/2"](#{args_js});\n/
      end
    end

    test "fmove from an fr register to an x register boxes the number" do
      body = [{:fmove, {:fr, 0}, {:x, 0}}, :return]
      assert compile(body) =~ ~s/(x0) => {\nlet fr0;\nreturn Type.float(fr0);\n/
    end

    test "fmove from an fr register to a y register" do
      assert compile([{:fmove, {:fr, 1}, {:y, 0}}, :return]) =~
               ~s/\nlet y0, fr1;\ny0 = Type.float(fr1);\n/
    end

    test "fmove from an fr register to an fr register" do
      assert compile([{:fmove, {:fr, 0}, {:fr, 1}}, :return]) =~
               ~s/\nlet fr0, fr1;\nfr1 = fr0;\n/
    end

    test "fmove of a float literal" do
      assert compile([{:fmove, {:float, 1.5}, {:fr, 0}}, :return]) =~ ~s/\nfr0 = 1.5;\n/
    end

    test "fmove of a -0.0 literal keeps the sign" do
      assert compile([{:fmove, {:float, -0.0}, {:fr, 0}}, :return]) =~ ~s/\nfr0 = -0.0;\n/
    end

    test "fmove from a register to an fr register unboxes the float" do
      assert compile([{:fmove, {:x, 0}, {:fr, 0}}, :return]) =~
               ~s/\nfr0 = Type.floatToNumber(x0);\n/
    end

    test "fconv converts a float or an integer and raises badarith otherwise" do
      body = [{:fconv, {:x, 0}, {:fr, 0}}, :return]

      assert compile(body, {~c"m.erl", 9}) =~
               ~s/const c0 = Type.atom("badarith");\n/ <>
                 ~s/const f0 = Interpreter.defineErlangFunction(m, "f", 1, (x0) => {\n/ <>
                 ~s/let fr0;\n/ <>
                 ~s/fr0 = Type.isFloat(x0) ? Type.floatToNumber(x0) : / <>
                 ~s/Type.isInteger(x0) ? Type.integerToNumber(x0) / <>
                 ~s/: NaN;\n/ <>
                 ~s/if (!Number.isFinite(fr0)) {\n/ <>
                 ~s/Interpreter.setFrameLocation("m.erl", 9);\n/ <>
                 ~s/Erlang["error\/1"](c0);\n}\nreturn x0;\n/
    end

    test "fconv of a constant" do
      assert compile([{:fconv, {:integer, 3}, {:fr, 0}}, :return]) =~
               ~s/\nfr0 = Type.isFloat(c0) ? Type.floatToNumber(c0) : / <>
                 ~s/Type.isInteger(c0) ? Type.integerToNumber(c0) / <>
                 ~s/: NaN;\nif (!Number.isFinite(fr0)) {\nErlang["error\/1"](c1);\n}\n/
    end

    test "fadd, fsub, fmul and fdiv raise badarith on a non-finite result" do
      for {name, op} <- [fadd: "+", fsub: "-", fmul: "*", fdiv: "/"] do
        body = [{:bif, name, {:f, 0}, [{:fr, 0}, {:fr, 1}], {:fr, 2}}, :return]

        assert compile(body, {~c"m.erl", 10}) =~
                 ~s/\nlet fr0, fr1, fr2;\nfr2 = fr0 #{op} fr1;\n/ <>
                   ~s/if (!Number.isFinite(fr2)) {\n/ <>
                   ~s/Interpreter.setFrameLocation("m.erl", 10);\n/ <>
                   ~s/Erlang["error\/1"](c0);\n}\nreturn x0;\n/
      end
    end

    test "fnegate needs no badarith check" do
      body = [{:bif, :fnegate, {:f, 0}, [{:fr, 0}], {:fr, 1}}, :return]

      assert compile(body, {~c"m.erl", 11}) =~
               ~s/(x0) => {\nlet fr0, fr1;\nfr1 = -fr0;\nreturn x0;\n/
    end
  end

  describe "waiting mode" do
    test "a function in the async set is an async function, the others stay plain" do
      js = compile_waiting([:return])

      assert js =~ ~s/Interpreter.defineErlangFunction(m, "f", 1, async (x0) => {\n/
      assert js =~ ~s/Interpreter.defineErlangFunction(m, "g", 1, (x0) => {\n/
    end

    test "awaits a local function in the async set" do
      assert compile_waiting([{:call, 1, {:m, :g, 1}}, :return], [{:m, :g, 1}]) =~
               "async (x0) => {\nreturn (await f1(x0));\n});\n"
    end

    test "a local tail call to a function in the async set marks the frame and awaits it" do
      for instruction <- [{:call_last, 1, {:m, :g, 1}, 2}, {:call_only, 1, {:m, :g, 1}}] do
        assert compile_waiting([instruction], [{:m, :g, 1}], stacktraces?: true) =~
                 "async (x0) => {\nInterpreter.markTailCall(null, null);\nreturn (await f1(x0));\n});\n"
      end
    end

    test "doesn't await a plain local function" do
      assert compile_waiting([{:call, 1, {:m, :g, 1}}, {:call_only, 1, {:m, :g, 1}}], [],
               stacktraces?: true
             ) =~
               "async (x0) => {\nInterpreter.setFrameLocation(null, null);\nx0 = f1(x0);\nInterpreter.markTailCall(null, null, 1);\nreturn f1(x0);\n});\n"
    end

    test "a self tail call jumps to the entry label" do
      assert compile_waiting([{:call_only, 1, {:m, :f, 1}}]) =~
               "async (x0) => {\nlet label = 2;\nbody: for (;;) {\nswitch (label) {\ncase 2:\n" <>
                 "{label = 2; continue body;}\n"
    end

    test "a local function left out of the output is called through the module proxy" do
      assert compile_waiting([{:call, 1, {:m, :g, 1}}, :return], [], skip: MapSet.new(g: 1)) =~
               ~s/\nreturn (await Interpreter.waitingFunction(Erlang_M, "g", 1)(x0));\n/
    end

    test "awaits a remote function in the async set" do
      assert compile_waiting([{:call_ext, 1, {:extfunc, :aaa, :bbb, 1}}, :return], [
               {:aaa, :bbb, 1}
             ]) =~
               ~s/\nreturn (await (globalThis.Erlang_Aaa ?? Interpreter.missingModule("aaa"))["bbb\/1"](x0));\n/
    end

    test "awaits the waiting version of a remote Elixir function" do
      assert compile_waiting([{:call_ext, 1, {:extfunc, :"Elixir.Aaa.Bbb", :ccc, 1}}, :return]) =~
               ~s/\nreturn (await (globalThis.Elixir_Aaa_Bbb ?? Interpreter.missingModule("Elixir.Aaa.Bbb"))["ccc@async\/1"](x0));\n/
    end

    test "awaits the async port of an Erlang function" do
      assert compile_waiting([
               {:call_ext, 2, {:extfunc, :elixir_erl_pass, :no_parens_remote, 2}},
               :return
             ]) =~
               ~s/\nreturn (await (globalThis.Erlang_Elixir_Erl_Pass ?? Interpreter.missingModule("elixir_erl_pass"))["no_parens_remote@async\/2"](x0, x1));\n/
    end

    test "awaits an Erlang function's waiting version, looked up at run time" do
      assert compile_waiting([{:call_ext, 1, {:extfunc, :lists, :reverse, 1}}, :return]) =~
               ~s/\nreturn (await Interpreter.waitingFunction((globalThis.Erlang_Lists ?? Interpreter.missingModule("lists")), "reverse", 1)(x0));\n/
    end

    test "a call to a server-only function raises in place, with nothing to await" do
      assert compile_waiting([{:call_ext, 1, {:extfunc, DB, :sql, 1}}, :return]) =~
               ~s/\nreturn Interpreter.raiseServerOnlyCallError(c0, "sql", [x0], ":m.f\/1");\n/
    end

    test "a call to a function of the given server-only set raises in place" do
      raise_js = ~s/return Interpreter.raiseServerOnlyCallError(c0, "bbb", [x0], ":m.f\/1");\n/
      opts = [server_only_mfas: MapSet.new([{:aaa, :bbb, 1}])]

      for instruction <- [
            {:call_ext, 1, {:extfunc, :aaa, :bbb, 1}},
            {:call_ext_only, 1, {:extfunc, :aaa, :bbb, 1}}
          ],
          async_mfas <- [[], [{:aaa, :bbb, 1}]] do
        assert compile_waiting([instruction, :return], async_mfas, opts) =~
                 "async (x0) => {\n" <> raise_js
      end
    end

    test "calls an :erlang function the plain way" do
      assert compile_waiting([{:call_ext, 1, {:extfunc, :erlang, :atom_to_list, 1}}, :return]) =~
               ~s/\nreturn Erlang["atom_to_list\/1"](x0);\n/
    end

    test "a call to erlang:error/1,2,3 passes the function that raises" do
      for {arity, args} <- [{1, "x0"}, {2, "x0, x1"}, {3, "x0, x1, x2"}] do
        mfa = {:extfunc, :erlang, :error, arity}

        assert compile_waiting([{:call_ext, arity, mfa}, :return]) =~
                 ~s/\nreturn Erlang["error\/#{arity}"](#{args}, [m, "f", 1]);\n/

        assert compile_waiting([{:call_ext_only, arity, mfa}]) =~
                 ~s/\nreturn Erlang["error\/#{arity}"](#{args}, [m, "f", 1]);\n/
      end
    end

    test "an external tail call marks the frame and awaits the call" do
      for instruction <- [
            {:call_ext_last, 1, {:extfunc, :lists, :reverse, 1}, 2},
            {:call_ext_only, 1, {:extfunc, :lists, :reverse, 1}}
          ] do
        assert compile_waiting([instruction], [], stacktraces?: true) =~
                 ~s/async (x0) => {\nInterpreter.markTailCall(null, null);\n/ <>
                   ~s/return (await Interpreter.waitingFunction((globalThis.Erlang_Lists ?? Interpreter.missingModule("lists")), "reverse", 1)(x0));\n});\n/
      end
    end

    test "apply and apply_last await asyncApply" do
      assert compile_waiting([{:apply, 1}, :return]) =~
               ~s/\nreturn (await Interpreter.asyncApply(x1, x2, Type.list([x0])));\n/

      assert compile_waiting([{:apply_last, 1, 2}], [], stacktraces?: true) =~
               ~s/\nInterpreter.markTailCall(null, null);\n/ <>
                 ~s/return (await Interpreter.asyncApply(x1, x2, Type.list([x0])));\n/
    end

    test "an external call to erlang:apply/3 awaits asyncApply" do
      assert compile_waiting([{:call_ext, 3, {:extfunc, :erlang, :apply, 3}}, :return]) =~
               ~s/\nreturn (await Interpreter.asyncApply(x0, x1, x2));\n/

      for instruction <- [
            {:call_ext_last, 3, {:extfunc, :erlang, :apply, 3}, 1},
            {:call_ext_only, 3, {:extfunc, :erlang, :apply, 3}}
          ] do
        assert compile_waiting([instruction], [], stacktraces?: true) =~
                 ~s/\nInterpreter.markTailCall(null, null);\nreturn (await Interpreter.asyncApply(x0, x1, x2));\n/
      end
    end

    test "an external call to erlang:apply/2 awaits its async port" do
      assert compile_waiting([{:call_ext, 2, {:extfunc, :erlang, :apply, 2}}, :return]) =~
               ~s/\nreturn (await Erlang["apply@async\/2"](x0, x1));\n/
    end

    test "awaits a local function's waiting copy" do
      js =
        compile_waiting([{:call, 1, {:m, :g, 1}}, {:call_only, 1, {:m, :g, 1}}], [],
          copy_mfas: MapSet.new([{:m, :g, 1}]),
          stacktraces?: true
        )

      assert js =~
               "async (x0) => {\nInterpreter.setFrameLocation(null, null);\nx0 = (await w1(x0));\n" <>
                 "Interpreter.markTailCall(null, null, 1);\nreturn (await w1(x0));\n});\n"

      assert js =~
               ~s/const w1 = Interpreter.defineErlangFunctionCopy(m, "g", 1, async (x0) => {\n/ <>
                 ~s/return x0;\n});\n/
    end

    test "plain code calls a local function's plain version, not its copy" do
      js =
        :m
        |> beam_file([
          function(:f, 1, 2, [{:call, 1, {:m, :g, 1}}, :return]),
          function(:g, 1, 4, [:return])
        ])
        |> Bytecode.compile(@families, copy_mfas: MapSet.new([{:m, :g, 1}]), stacktraces?: false)

      assert js =~ ~s/Interpreter.defineErlangFunction(m, "f", 1, (x0) => {\nreturn f1(x0);\n/
    end

    test "a copy calls a local copy, a local async function and a plain local the right way" do
      body = [
        {:call, 1, {:m, :g, 1}},
        {:call, 1, {:m, :h, 1}},
        {:call, 1, {:m, :k, 1}},
        {:call_only, 1, {:m, :f, 1}}
      ]

      js =
        :m
        |> beam_file([
          function(:f, 1, 2, body),
          function(:g, 1, 4, [:return]),
          function(:h, 1, 6, [:return]),
          function(:k, 1, 8, [:return])
        ])
        |> Bytecode.compile(@families,
          async_mfas: MapSet.new([{:m, :h, 1}]),
          copy_mfas: MapSet.new([{:m, :f, 1}, {:m, :g, 1}]),
          stacktraces?: false
        )

      assert js =~
               ~s/const f0 = Interpreter.defineErlangFunction(m, "f", 1, (x0) => {\n/ <>
                 ~s/let label = 2;\nbody: for (;;) {\nswitch (label) {\ncase 2:\n/ <>
                 ~s/x0 = f1(x0);\nx0 = f2(x0);\nx0 = f3(x0);\n{label = 2; continue body;}\n/

      assert js =~
               ~s/const w0 = Interpreter.defineErlangFunctionCopy(m, "f", 1, async (x0) => {\n/ <>
                 ~s/let label = 2;\nbody: for (;;) {\nswitch (label) {\ncase 2:\n/ <>
                 ~s/x0 = (await w1(x0));\nx0 = (await f2(x0));\nx0 = f3(x0);\n/ <>
                 ~s/{label = 2; continue body;}\n/
    end

    test "every call instruction records the same calls as in plain mode" do
      beam_file =
        beam_file(:m, [
          function(:f, 1, 2, [:return]),
          function(:g, 1, 4, [:return]),
          function(:h, 1, 6, [:return])
        ])

      module_context =
        Context.new(
          beam_file,
          MapSet.new([{:m, :g, 1}, {:aaa, :bbb, 1}]),
          MapSet.new([{:m, :h, 1}])
        )

      [f, _g, _h] = beam_file.functions

      for instruction <- [
            {:call, 1, {:m, :g, 1}},
            {:call_only, 1, {:m, :g, 1}},
            {:call, 1, {:m, :h, 1}},
            {:call_only, 1, {:m, :h, 1}},
            {:call_ext, 1, {:extfunc, :aaa, :bbb, 1}},
            {:call_ext, 1, {:extfunc, :lists, :reverse, 1}},
            {:call_ext_only, 1, {:extfunc, :"Elixir.Aaa.Bbb", :ccc, 1}},
            {:call_ext, 3, {:extfunc, :erlang, :apply, 3}},
            {:call_ext_last, 3, {:extfunc, :erlang, :apply, 3}, 1},
            {:apply, 1},
            {:apply_last, 1, 2}
          ] do
        {_plain_js, plain} = Calls.encode(instruction, Context.for_function(module_context, f))

        {_waiting_js, waiting} =
          Calls.encode(instruction, Context.for_function(module_context, f, :waiting))

        assert waiting.calls == plain.calls
      end
    end
  end

  describe "encoding in pausable mode" do
    @aaa ~s/(globalThis.Erlang_Aaa ?? Interpreter.missingModule("aaa"))/

    test "return" do
      assert compile_pausable([:return]) =~
               "\"f\", 1, function p(S) {\nlet x0 = X[0];\nX[0] = x0; return S.pop();\n});\n"
    end

    test "a call to a function of the set ends the block" do
      body = [
        {:allocate, 2, 1},
        {:move, {:x, 0}, {:y, 0}},
        {:move, {:x, 0}, {:y, 1}},
        {:call, 1, {:m, :g, 1}},
        {:deallocate, 2},
        :return
      ]

      js = compile_pausable(body, [{:m, :g, 1}], {~c"m.erl", 5})

      assert js =~
               normalize_newlines("""
               const f0 = Interpreter.definePausableFunction(m, "f", 1, function p(S, label = 2) {
               let x0 = X[0], y0, y1;
               body: for (;;) {
               switch (label) {
               case 2:
               y0 = x0;
               y1 = x0;
               Interpreter.setFrameLocation("m.erl", 5, 3);
               X[0] = x0; S.push(y0, y1, p, 3); return f1.entry;
               case 3:
               y1 = S.pop();
               y0 = S.pop();
               X[0] = x0; return S.pop();
               }
               }
               });
               """)
    end

    test "each split call gets a label of its own above the function's labels" do
      body = [
        {:call, 1, {:m, :g, 1}},
        {:jump, {:f, 7}},
        {:label, 7},
        {:call, 1, {:m, :g, 1}},
        :return
      ]

      js = compile_pausable(body, [{:m, :g, 1}])

      assert js =~
               "X[0] = x0; S.push(p, 8); return f1.entry;\ncase 8:\n{label = 7; continue body;}"

      assert js =~ "case 7:\nX[0] = x0; S.push(p, 9); return f1.entry;\ncase 9:\nX[0] = x0;"
    end

    test "a trim before a call leaves fewer registers to save" do
      body = [
        {:allocate, 2, 1},
        {:move, {:x, 0}, {:y, 0}},
        {:move, {:x, 0}, {:y, 1}},
        {:trim, 1, 1},
        {:call, 1, {:m, :g, 1}},
        {:deallocate, 1},
        :return
      ]

      assert compile_pausable(body, [{:m, :g, 1}]) =~
               "y0 = y1;\nX[0] = x0; S.push(y0, p, 3); return f1.entry;\ncase 3:\ny0 = S.pop();\nX[0]"
    end

    test "a split call that's never reached saves no registers" do
      body = [:return, {:call, 1, {:m, :g, 1}}, :return]

      assert compile_pausable(body, [{:m, :g, 1}]) =~
               "S.push(p, 3); return f1.entry;\ncase 3:\nX[0]"
    end

    test "a split call reached with different frame sizes raises" do
      body = [
        {:test, :is_atom, {:f, 7}, [{:x, 0}]},
        {:allocate, 1, 1},
        {:label, 7},
        {:call, 1, {:m, :g, 1}},
        :return
      ]

      families = [Instructions.Collections | @families]

      beam_file =
        beam_file(:m, [function(:f, 1, 2, body), function(:g, 1, 4, [:return])])

      assert_raise ArgumentError,
                   "the call of :m.g/1 in :m.f/1 is reached with different frame sizes",
                   fn ->
                     Bytecode.compile(beam_file, families,
                       pausable_mfas: MapSet.new([{:m, :f, 1}, {:m, :g, 1}])
                     )
                   end

      # Only a split call needs the size.
      assert Bytecode.compile(beam_file, families, pausable_mfas: MapSet.new([{:m, :f, 1}])) =~
               "x0 = f1(x0);"
    end

    test "a call to any other function is a direct call, and leaves the function in one block" do
      body = [
        {:call, 1, {:m, :g, 1}},
        {:call_ext, 1, {:extfunc, :aaa, :bbb, 1}},
        :return
      ]

      js = compile_pausable(body)

      assert js =~
               "let x0 = X[0];\nx0 = f1(x0);\nx0 = #{@aaa}[\"bbb/1\"](x0);\n" <>
                 "X[0] = x0; return S.pop();\n});\n"

      refute js =~ "label"
    end

    test "an external call to a function of the set enters it through the module proxy" do
      assert compile_pausable(
               [{:call_ext, 2, {:extfunc, :aaa, :bbb, 2}}, :return],
               [{:aaa, :bbb, 2}]
             ) =~
               ~s/let x0 = X[0], x1;\nbody: for (;;) {\nswitch (label) {\ncase 2:\n/ <>
                 ~s/X[0] = x0; X[1] = x1; S.push(p, 3); return #{@aaa}["bbb\/2"].entry;\ncase 3:\n/
    end

    test "a call to a hand port that waits for a promise enters it through the module proxy" do
      for {instruction, entry} <- [
            {{:call_ext, 1, {:extfunc, :aaa, :bbb, 1}}, ~s/#{@aaa}["bbb\/1"].entry/},
            {{:call_ext, 1, {:extfunc, :m, :port, 1}}, ~s/Erlang_M["port\/1"].entry/},
            {{:call, 1, {:m, :port, 1}}, ~s/Erlang_M["port\/1"].entry/}
          ] do
        assert compile_waiting_port_call([instruction, :return]) =~
                 "X[0] = x0; S.push(p, 3); return #{entry};\ncase 3:\n"
      end
    end

    test "a tail call to a hand port that waits for a promise drops the frame" do
      for {instruction, entry} <- [
            {{:call_ext_only, 1, {:extfunc, :aaa, :bbb, 1}}, ~s/#{@aaa}["bbb\/1"].entry/},
            {{:call_ext_last, 1, {:extfunc, :aaa, :bbb, 1}, 0}, ~s/#{@aaa}["bbb\/1"].entry/},
            {{:call_only, 1, {:m, :port, 1}}, ~s/Erlang_M["port\/1"].entry/},
            {{:call_last, 1, {:m, :port, 1}, 0}, ~s/Erlang_M["port\/1"].entry/}
          ] do
        assert compile_waiting_port_call([instruction]) =~
                 "X[0] = x0; $.dropFrame(); return #{entry};\n"
      end
    end

    test "a tail call to a hand port of a C function that waits for a promise keeps the frame" do
      js =
        compile_waiting_port_call(
          [{:call_ext_only, 1, {:extfunc, :erlang, :iolist_to_binary, 1}}],
          waiting_ports: MapSet.new([{:erlang, :iolist_to_binary, 1}])
        )

      assert js =~ ~s/X[0] = x0; return Erlang["iolist_to_binary\/1"].entry;\n/
      refute js =~ "dropFrame"
    end

    # erlang:is_builtin/3 holds for erts_debug:copy_shared/2.
    test "a local tail call to a hand port of a C function that waits for a promise keeps the frame" do
      js =
        :erts_debug
        |> beam_file([
          function(:f, 2, 2, [
            {:line, [{:location, ~c"erts_debug.erl", 5}]},
            {:call_only, 2, {:erts_debug, :copy_shared, 2}}
          ]),
          function(:copy_shared, 2, 4, [:return])
        ])
        |> Bytecode.compile(@families,
          pausable_mfas: MapSet.new([{:erts_debug, :f, 2}]),
          skip: MapSet.new([{:copy_shared, 2}]),
          waiting_ports: MapSet.new([{:erts_debug, :copy_shared, 2}])
        )

      assert js =~
               ~s/\nInterpreter.setFrameLocation("erts_debug.erl", 5);\n/ <>
                 ~s/X[0] = x0; X[1] = x1; return Erlang_Erts_Debug["copy_shared\/2"].entry;\n/

      refute js =~ "dropFrame"
    end

    test "a call to a hand port that waits for a promise is a direct call in a plain function" do
      js =
        compile_waiting_port_call([{:call_ext, 1, {:extfunc, :aaa, :bbb, 1}}, :return],
          pausable_mfas: MapSet.new()
        )

      assert js =~ ~s/return #{@aaa}["bbb\/1"](x0);/
      refute js =~ ".entry"
    end

    test "a call to a server-only function raises in place, even when it's in the set" do
      raise_js = ~s/Interpreter.raiseServerOnlyCallError(c0, "sql", [x0], ":m.f\/1")/

      for pausable_mfas <- [[], [{DB, :sql, 1}]] do
        assert compile_pausable(
                 [{:call_ext, 1, {:extfunc, DB, :sql, 1}}, {:call, 1, {:m, :g, 1}}, :return],
                 pausable_mfas
               ) =~ "\nx0 = #{raise_js};\n"

        assert compile_pausable([{:call_ext_only, 1, {:extfunc, DB, :sql, 1}}], pausable_mfas) =~
                 "\nX[0] = #{raise_js}; return S.pop();\n"
      end
    end

    test "a call to a function of the given server-only set raises in place, even when it's in both sets" do
      raise_js = ~s/Interpreter.raiseServerOnlyCallError(c0, "bbb", [x0], ":m.f\/1")/

      for pausable_mfas <- [[], [{:aaa, :bbb, 1}]] do
        opts = [pausable_mfas: MapSet.new([{:m, :f, 1} | pausable_mfas])]

        call_js =
          compile_server_only(
            [{:call_ext, 1, {:extfunc, :aaa, :bbb, 1}}, {:call, 1, {:m, :g, 1}}, :return],
            opts
          )

        assert call_js =~ ~s/Interpreter.setFrameLocation("m.erl", 9);\nx0 = #{raise_js};\n/

        tail_call_js =
          compile_server_only([{:call_ext_only, 1, {:extfunc, :aaa, :bbb, 1}}], opts)

        assert tail_call_js =~
                 ~s/Interpreter.setFrameLocation("m.erl", 9);\nX[0] = #{raise_js}; return S.pop();\n/
      end
    end

    test "tail calls to a function of the set drop the frame and push nothing" do
      for instruction <- [{:call_last, 1, {:m, :g, 1}, 2}, {:call_only, 1, {:m, :g, 1}}] do
        assert compile_pausable([instruction], [{:m, :g, 1}], {~c"m.erl", 5}) =~
                 "let x0 = X[0];\nX[0] = x0; $.dropFrame(); return f1.entry;\n});\n"
      end

      for instruction <- [
            {:call_ext_last, 1, {:extfunc, :aaa, :bbb, 1}, 2},
            {:call_ext_only, 1, {:extfunc, :aaa, :bbb, 1}}
          ] do
        assert compile_pausable([instruction], [{:aaa, :bbb, 1}]) =~
                 ~s/X[0] = x0; $.dropFrame(); return #{@aaa}["bbb\/1"].entry;\n});\n/
      end
    end

    test "tail calls to any other function run it and return its result" do
      assert compile_pausable([{:call_only, 1, {:m, :g, 1}}], [], {~c"m.erl", 5}) =~
               ~s/Interpreter.markTailCall("m.erl", 5);\nX[0] = f1(x0); return S.pop();\n/

      assert compile_pausable(
               [{:call_ext_only, 1, {:extfunc, :aaa, :bbb, 1}}],
               [],
               {~c"m.erl", 5}
             ) =~
               ~s/Interpreter.markTailCall("m.erl", 5);\nX[0] = #{@aaa}["bbb\/1"](x0); return S.pop();\n/
    end

    test "tail calls to any other function drop the frame first with the :drops_frames? option" do
      compile = fn body, opts ->
        :m
        |> beam_file([function(:f, 1, 2, body, {~c"m.erl", 5}), function(:g, 1, 4, [:return])])
        |> Bytecode.compile(@families, [{:drops_frames?, true} | opts])
      end

      pausable_opts = [pausable_mfas: MapSet.new([{:m, :f, 1}])]

      for stacktraces? <- [true, false] do
        opts = [{:stacktraces?, stacktraces?} | pausable_opts]

        assert compile.([{:call_only, 1, {:m, :g, 1}}], opts) =~
                 "$.dropFrame();\nX[0] = f1(x0); return S.pop();\n"

        assert compile.([{:call_ext_only, 1, {:extfunc, :aaa, :bbb, 1}}], opts) =~
                 ~s/$.dropFrame();\nX[0] = #{@aaa}["bbb\/1"](x0); return S.pop();\n/
      end

      # A C function runs in the frame of its caller, and a plain function has no frame.
      refute compile.([{:call_ext_only, 1, {:extfunc, :erlang, :hd, 1}}], pausable_opts) =~
               "dropFrame"

      refute compile.([{:call_only, 1, {:m, :g, 1}}], []) =~ "dropFrame"
    end

    test "a self tail call jumps to the entry label" do
      js = compile_pausable([{:call_only, 1, {:m, :f, 1}}])

      assert js =~
               "function p(S, label = 2) {\nlet x0 = X[0];\nbody: for (;;) {\nswitch (label) {\ncase 2:\n{label = 2;"

      refute js =~ "dropFrame"
    end

    test "a call to itself pushes the frame and jumps to the entry, and its returns go on in place" do
      body = [
        {:allocate, 1, 1},
        {:move, {:x, 0}, {:y, 0}},
        {:call, 1, {:m, :f, 1}},
        {:deallocate, 1},
        :return
      ]

      beam_file =
        beam_file(:m, [function(:f, 1, 2, body, {~c"m.erl", 5}), function(:g, 1, 4, [:return])])

      compile = fn stacktraces? ->
        Bytecode.compile(beam_file, @families,
          pausable_mfas: MapSet.new([{:m, :f, 1}]),
          stacktraces?: stacktraces?
        )
      end

      return_js =
        "{ const l = S.pop(); if (S[S.length - 1] === p) { S.pop(); label = l; continue body; } " <>
          "X[0] = x0; return l; }"

      assert compile.(false) =~
               normalize_newlines("""
               case 2:
               y0 = x0;
               S.push(y0, p, 3); {label = 2; continue body;}
               case 3:
               y0 = S.pop();
               #{return_js}
               }
               """)

      assert compile.(true) =~
               normalize_newlines("""
               case 2:
               y0 = x0;
               Interpreter.setFrameLocation("m.erl", 5, 2);
               S.push(y0, p, 3); if (f0.entry === p) {label = 2; continue body;} X[0] = x0; return f0.entry;
               case 3:
               y0 = S.pop();
               #{return_js}
               }
               """)
    end

    test "a return of a tail call's result in a function that calls itself goes on in place" do
      body = [{:call, 1, {:m, :f, 1}}, {:call_only, 1, {:m, :g, 1}}]

      assert compile_pausable(body) =~
               "x0 = f1(x0); { const l = S.pop(); if (S[S.length - 1] === p) { S.pop(); " <>
                 "label = l; continue body; } X[0] = x0; return l; }"
    end

    test "a function that doesn't call itself, or does with a try, returns through the loop" do
      try_body = [
        {:allocate, 1, 1},
        {:try, {:y, 0}, {:f, 2}},
        {:call, 1, {:m, :f, 1}},
        {:try_end, {:y, 0}},
        {:deallocate, 1},
        :return
      ]

      families = [Instructions.Exceptions | @families]

      for {body, pausable_mfas} <- [
            {[{:call, 1, {:m, :g, 1}}, :return], [{:m, :g, 1}]},
            {[{:call_ext, 1, {:extfunc, :m, :f, 1}}, :return], []},
            {try_body, []}
          ] do
        js =
          :m
          |> beam_file([function(:f, 1, 2, body), function(:g, 1, 4, [:return])])
          |> Bytecode.compile(families,
            pausable_mfas: MapSet.new([{:m, :f, 1} | pausable_mfas])
          )

        assert js =~ "X[0] = x0; return S.pop();"
        refute js =~ "const l"
        refute js =~ "f0.entry === p"
      end
    end

    test "apply ends the block and goes on at the resume label" do
      body = [
        {:allocate, 2, 3},
        {:move, {:x, 0}, {:y, 0}},
        {:move, {:x, 0}, {:y, 1}},
        {:apply, 1},
        {:deallocate, 2},
        :return
      ]

      js = compile_pausable(body, [], {~c"m.erl", 5})

      assert js =~
               normalize_newlines("""
               y1 = x0;
               Interpreter.setFrameLocation("m.erl", 5, 3);
               S.push(y0, y1, p, 3); return $.apply(x1, x2, Type.list([x0]));
               case 3:
               y1 = S.pop();
               y0 = S.pop();
               X[0] = x0; return S.pop();
               """)
    end

    test "apply with nothing to save pushes only the function and the resume label" do
      assert compile_pausable([{:apply, 0}, :return]) =~
               normalize_newlines("""
               let x0 = X[0], x1;
               body: for (;;) {
               switch (label) {
               case 2:
               S.push(p, 3); return $.apply(x0, x1, Type.list([]));
               case 3:
               X[0] = x0; return S.pop();
               """)
    end

    test "labels of apply calls don't clash with the labels of other split calls" do
      body = [
        {:allocate, 1, 1},
        {:move, {:x, 0}, {:y, 0}},
        {:apply, 0},
        {:call, 1, {:m, :g, 1}},
        {:apply, 0},
        {:deallocate, 1},
        :return
      ]

      js = compile_pausable(body, [{:m, :g, 1}])

      labels = for [_match, label] <- Regex.scan(~r/^case (\d+):$/m, js), do: label
      assert labels == ["2", "3", "4", "5"]
    end

    test "an apply reached with different frame sizes raises" do
      body = [
        {:test, :is_atom, {:f, 7}, [{:x, 0}]},
        {:allocate, 1, 1},
        {:label, 7},
        {:apply, 0},
        :return
      ]

      beam_file = beam_file(:m, [function(:f, 1, 2, body)])

      assert_raise ArgumentError,
                   "the apply in :m.f/1 is reached with different frame sizes",
                   fn ->
                     Bytecode.compile(beam_file, [Instructions.Collections | @families],
                       pausable_mfas: MapSet.new([{:m, :f, 1}])
                     )
                   end
    end

    test "an external call to erlang:apply/2,3 is compiled like apply" do
      assert compile_pausable([{:call_ext, 2, {:extfunc, :erlang, :apply, 2}}, :return]) =~
               "case 2:\nS.push(p, 3); return $.applyFun(x0, x1);\ncase 3:\n"

      assert compile_pausable([{:call_ext, 3, {:extfunc, :erlang, :apply, 3}}, :return]) =~
               "case 2:\nS.push(p, 3); return $.apply(x0, x1, x2);\ncase 3:\n"
    end

    test "a tail apply pushes nothing and leaves the function in one block" do
      for {instruction, call_js} <- [
            {{:apply_last, 1, 0}, "$.applyLast(x1, x2, Type.list([x0]))"},
            {{:call_ext_only, 2, {:extfunc, :erlang, :apply, 2}}, "$.applyFunLast(x0, x1)"},
            {{:call_ext_last, 3, {:extfunc, :erlang, :apply, 3}, 0}, "$.applyLast(x0, x1, x2)"}
          ] do
        js = compile_pausable([instruction], [], {~c"m.erl", 5})

        assert js =~
                 "Interpreter.markTailCall(\"m.erl\", 5);\nreturn #{call_js};\n});\n"

        refute js =~ "label"
        refute js =~ "S.push"
      end
    end

    test "a call to erlang:yield/0 ends the block and enters the scheduler's block" do
      body = [
        {:allocate, 1, 1},
        {:move, {:x, 0}, {:y, 0}},
        {:call_ext, 0, {:extfunc, :erlang, :yield, 0}},
        {:deallocate, 1},
        :return
      ]

      assert compile_pausable(body, [], {~c"m.erl", 5}) =~
               normalize_newlines("""
               y0 = x0;
               Interpreter.setFrameLocation("m.erl", 5, 2);
               S.push(y0, p, 3); return $.yield;
               case 3:
               y0 = S.pop();
               X[0] = x0; return S.pop();
               """)
    end

    test "a call to erlang:yield/0 in a function with a try saves the handler too" do
      body = [
        {:allocate, 1, 0},
        {:try, {:y, 0}, {:f, 4}},
        {:call_ext, 0, {:extfunc, :erlang, :yield, 0}},
        {:try_end, {:y, 0}},
        {:deallocate, 1},
        :return,
        {:label, 4},
        {:try_case, {:y, 0}},
        {:deallocate, 1},
        :return
      ]

      js =
        :m
        |> beam_file([function(:f, 1, 2, body)])
        |> Bytecode.compile([Instructions.Exceptions | @families],
          pausable_mfas: MapSet.new([{:m, :f, 1}])
        )

      assert js =~
               normalize_newlines("""
               S.push(handler, y0, p, 5); return $.yield;
               case 5:
               y0 = S.pop();
               handler = S.pop();
               if (thrown !== undefined) throw thrown;
               """)
    end

    test "a tail call to erlang:yield/0 enters the scheduler's block and keeps the frame" do
      for instruction <- [
            {:call_ext_only, 0, {:extfunc, :erlang, :yield, 0}},
            {:call_ext_last, 0, {:extfunc, :erlang, :yield, 0}, 1}
          ] do
        js = compile_pausable([instruction], [], {~c"m.erl", 5})

        assert js =~
                 ~s/let x0 = X[0];\nInterpreter.setFrameLocation("m.erl", 5);\nreturn $.yield;\n});\n/

        refute js =~ "dropFrame"
        refute js =~ "S.push"
      end
    end

    test "a call to erlang:hibernate/3 ends the block and enters the scheduler's block" do
      body = [
        {:allocate, 1, 3},
        {:move, {:x, 0}, {:y, 0}},
        {:call_ext, 3, {:extfunc, :erlang, :hibernate, 3}},
        {:deallocate, 1},
        :return
      ]

      assert compile_pausable(body, [], {~c"m.erl", 5}) =~
               normalize_newlines("""
               y0 = x0;
               Interpreter.setFrameLocation("m.erl", 5, 2);
               X[0] = x0; X[1] = x1; X[2] = x2; S.push(y0, p, 3); return $.hibernate;
               case 3:
               y0 = S.pop();
               X[0] = x0; return S.pop();
               """)
    end

    test "a tail call to erlang:hibernate/3 enters the scheduler's block and keeps the frame" do
      for instruction <- [
            {:call_ext_only, 3, {:extfunc, :erlang, :hibernate, 3}},
            {:call_ext_last, 3, {:extfunc, :erlang, :hibernate, 3}, 1}
          ] do
        js = compile_pausable([instruction], [], {~c"m.erl", 5})

        assert js =~
                 normalize_newlines("""
                 Interpreter.setFrameLocation("m.erl", 5);
                 X[0] = x0; X[1] = x1; X[2] = x2; return $.hibernate;
                 });
                 """)

        refute js =~ "dropFrame"
        refute js =~ "S.push"
      end
    end

    test "a call to a hand port with a scheduler's block ends the block and enters the scheduler's" do
      for {mfa, block} <- [
            {{:elixir_erl_pass, :no_parens_remote, 2}, "noParensRemote"},
            {{IO, :inspect, 1}, "inspect1"},
            {{IO, :inspect, 2}, "inspect2"},
            {{IO, :inspect, 3}, "inspect3"},
            {{IO, :warn, 1}, "warn1"},
            {{IO, :warn, 2}, "warn2"},
            {{IO, :warn_once, 3}, "warnOnce"},
            {{Task, :await, 1}, "awaitTask"}
          ] do
        {module, name, arity} = mfa
        args_js = Enum.map_join(0..(arity - 1), &"X[#{&1}] = x#{&1}; ")

        body = [
          {:allocate, 1, arity},
          {:move, {:x, 0}, {:y, 0}},
          {:call_ext, arity, {:extfunc, module, name, arity}},
          {:deallocate, 1},
          :return
        ]

        assert compile_pausable(body, [], {~c"m.erl", 5}) =~
                 normalize_newlines("""
                 y0 = x0;
                 Interpreter.setFrameLocation("m.erl", 5, 2);
                 #{args_js}S.push(y0, p, 3); return $.#{block};
                 case 3:
                 y0 = S.pop();
                 X[0] = x0; return S.pop();
                 """)
      end
    end

    test "a tail call to a hand port with a scheduler's block drops the frame" do
      for {mfa, block} <- [
            {{:elixir_erl_pass, :no_parens_remote, 2}, "noParensRemote"},
            {{:file, :format_error, 1}, "formatFileError"},
            {{IO, :inspect, 1}, "inspect1"},
            {{IO, :inspect, 2}, "inspect2"},
            {{IO, :inspect, 3}, "inspect3"},
            {{IO, :warn, 1}, "warn1"},
            {{IO, :warn, 2}, "warn2"},
            {{IO, :warn_once, 3}, "warnOnce"},
            {{String, :replace, 3}, "replaceString"},
            {{Task, :await, 1}, "awaitTask"}
          ],
          {module, name, arity} = mfa,
          args_js = Enum.map_join(0..(arity - 1), &"X[#{&1}] = x#{&1}; "),
          instruction <- [
            {:call_ext_only, arity, {:extfunc, module, name, arity}},
            {:call_ext_last, arity, {:extfunc, module, name, arity}, 1}
          ] do
        js = compile_pausable([instruction], [], {~c"m.erl", 5})

        assert js =~ "#{args_js}$.dropFrame(); return $.#{block};\n"
        refute js =~ "setFrameLocation"
        refute js =~ "S.push"
      end
    end

    test "plain functions of the module stay plain" do
      assert compile_pausable([:return]) =~
               ~s/const f1 = Interpreter.defineErlangFunction(m, "g", 1, (x0) => {\nreturn x0;\n/
    end

    test "every call instruction records the same calls as in plain mode" do
      beam_file = beam_file(:m, [function(:f, 1, 2, [:return]), function(:g, 1, 4, [:return])])
      pausable_mfas = MapSet.new([{:m, :f, 1}, {:m, :g, 1}, {:aaa, :bbb, 1}])
      no_mfas = MapSet.new()
      waiting_ports = MapSet.new([{:aaa, :port, 1}])

      module_context =
        Context.new(beam_file, no_mfas, no_mfas, pausable_mfas, no_mfas, waiting_ports)

      [f, _g] = beam_file.functions

      for instruction <- [
            {:call, 1, {:m, :g, 1}},
            {:call_only, 1, {:m, :g, 1}},
            {:call, 1, {:m, :left_out, 1}},
            {:call_ext, 1, {:extfunc, :m, :g, 1}},
            {:call_ext_only, 1, {:extfunc, :m, :g, 1}},
            {:call_ext, 1, {:extfunc, :aaa, :bbb, 1}},
            {:call_ext_only, 1, {:extfunc, :aaa, :bbb, 1}},
            {:call_ext, 1, {:extfunc, :aaa, :port, 1}},
            {:call_ext_only, 1, {:extfunc, :aaa, :port, 1}},
            {:call_ext, 1, {:extfunc, :lists, :reverse, 1}},
            {:call_ext, 0, {:extfunc, :erlang, :yield, 0}},
            {:call_ext_only, 0, {:extfunc, :erlang, :yield, 0}},
            {:call_ext, 3, {:extfunc, :erlang, :hibernate, 3}},
            {:call_ext_only, 3, {:extfunc, :erlang, :hibernate, 3}},
            {:call_ext, 3, {:extfunc, IO, :inspect, 3}},
            {:call_ext_only, 3, {:extfunc, IO, :inspect, 3}},
            {:call_ext, 2, {:extfunc, IO, :warn, 2}},
            {:call_ext_only, 2, {:extfunc, IO, :warn, 2}},
            {:call_ext, 3, {:extfunc, String, :replace, 3}},
            {:call_ext_only, 3, {:extfunc, String, :replace, 3}},
            {:call_ext, 1, {:extfunc, :file, :format_error, 1}},
            {:call_ext_only, 1, {:extfunc, :file, :format_error, 1}},
            {:apply, 1},
            {:apply_last, 1, 0},
            {:call_ext, 2, {:extfunc, :erlang, :apply, 2}},
            {:call_ext_last, 2, {:extfunc, :erlang, :apply, 2}, 0},
            {:call_ext, 3, {:extfunc, :erlang, :apply, 3}},
            {:call_ext_only, 3, {:extfunc, :erlang, :apply, 3}}
          ] do
        {_plain_js, plain} = Calls.encode(instruction, Context.for_function(module_context, f))

        {_pausable_js, pausable} =
          Calls.encode(instruction, Context.for_function(module_context, f, :pausable))

        assert pausable.calls == plain.calls
      end
    end
  end

  describe "running pausable functions" do
    @describetag :tmp_dir

    test "body recursion 100,000 deep", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_pausable_deep).
      -export([sum/1]).
      sum(0) -> 0;
      sum(N) -> N + sum(N - 1).
      """

      binary = compile_erlang(source)
      calls = [{:sum, [100_000]}]

      # Plain functions run out of the JS stack here, so only the pausable ones run. Both forms of
      # the call to itself, the jump and the one that checks the entry first, run on the stack.
      for stacktraces? <- [false, true] do
        assert run_js(binary, calls, tmp_dir, pausable: :all, stacktraces?: stacktraces?) ==
                 [{:ok, 5_000_050_000}]
      end
    end

    test "body recursion with two calls to itself", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_pausable_fib).
      -export([fib/1]).
      fib(N) when N < 2 -> N;
      fib(N) -> fib(N - 1) + fib(N - 2).
      """

      binary = compile_erlang(source)
      calls = [{:fib, [0]}, {:fib, [1]}, {:fib, [15]}]

      for stacktraces? <- [false, true] do
        assert run_js(binary, calls, tmp_dir, pausable: :all, stacktraces?: stacktraces?) ==
                 run_beam(binary, calls)
      end
    end

    test "a function that calls itself pauses deep down and goes on", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_pausable_self_wait).
      -export([message/1, timeout/1]).
      message(N) ->
          Parent = self(),
          spawn(fun() -> Parent ! {go, N} end),
          down(N).
      timeout(N) -> wait(N).
      down(0) -> receive {go, N} -> [N] end;
      down(N) -> [N | down(N - 1)].
      wait(0) -> receive never -> never after 5 -> [done] end;
      wait(N) -> [N | wait(N - 1)].
      """

      binary = compile_erlang(source)
      calls = [{:message, [3]}, {:timeout, [3]}]

      for stacktraces? <- [false, true] do
        assert run_js(binary, calls, tmp_dir, pausable: :all, stacktraces?: stacktraces?) ==
                 run_beam(binary, calls)
      end
    end

    test "calls to itself mixed with calls between functions", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_pausable_self_mutual).
      -export([f/1, remote/1, remote/2]).
      f(0) -> [];
      f(N) when N rem 3 =:= 0 -> [N | g(N - 1)];
      f(N) -> [N | f(N - 1)].
      g(N) -> {g, f(N)}.
      remote(N) -> remote(N, fun remote/2).
      remote(0, _F) -> [];
      remote(N, F) when N rem 3 =:= 0 -> [N | calls_test_pausable_self_mutual:remote(N - 1, F)];
      remote(N, F) when N rem 3 =:= 1 -> [N | F(N - 1, F)];
      remote(N, F) -> [N | remote(N - 1, F)].
      """

      # The fun comes in as an arg of an exported function, so erlc can't make its call a local one.
      binary = compile_erlang(source)
      assert_keys(binary, [:call_fun])
      calls = [{:f, [10]}, {:remote, [10]}, {:remote, [300]}]

      for stacktraces? <- [false, true] do
        assert_runs_like_beam(source, calls, tmp_dir, stacktraces?: stacktraces?)
      end
    end

    test "errors under a function that calls itself", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_pausable_self_errors).
      -export([caught/1, through/2]).
      caught(0) -> error(deep);
      caught(N) -> try [N | caught(N - 1)] catch error:deep -> {caught, N} end.
      through(N, X) -> try down(N, X) catch error:Reason -> {caught, Reason} end.
      down(0, X) -> check(X);
      down(N, X) -> [N | down(N - 1, X)].
      check(ok) -> [];
      check(X) -> error(X).
      """

      # down/2 can return, so erlc keeps its call to itself a call. through(0, bad) checks the
      # return order: the label a pop before the result would lose is the one right above the
      # catching function.
      calls = [{:caught, [3]}, {:through, [0, :bad]}, {:through, [3, :bad]}, {:through, [3, :ok]}]

      pausable =
        for f <- [caught: 1, through: 2, down: 2],
            do: Tuple.insert_at(f, 0, :calls_test_pausable_self_errors)

      for stacktraces? <- [false, true] do
        assert_runs_like_beam(source, calls, tmp_dir,
          pausable: pausable,
          stacktraces?: stacktraces?
        )
      end
    end

    test "mutual tail calls 100,000 long", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_pausable_mutual).
      -export([even/1]).
      even(0) -> true;
      even(N) -> odd(N - 1).
      odd(0) -> false;
      odd(N) -> even(N - 1).
      """

      binary = compile_erlang(source)
      calls = [{:even, [100_000]}, {:even, [100_001]}]

      for stacktraces? <- [false, true] do
        assert run_js(binary, calls, tmp_dir, pausable: :all, stacktraces?: stacktraces?) ==
                 [{:ok, true}, {:ok, false}]
      end
    end

    test "a function that waits after tail calls between functions goes on", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_group_wait).
      -export([message/1, timeout/1]).
      message(N) ->
          Parent = self(),
          spawn(fun() -> Parent ! {go, N}, Parent ! {go, N + 1} end),
          a(N, [], 2).
      timeout(N) -> a(N, [], 0).
      a(0, Acc, Left) -> wait(Acc, Left);
      a(N, Acc, Left) -> b(N - 1, Left, x, [{a, N} | Acc]).
      b(0, Left, _X, Acc) -> wait(Acc, Left);
      b(N, Left, X, Acc) -> a(N - 1, [{b, N, X} | Acc], Left).
      wait(Acc, 0) -> receive never -> never after 5 -> Acc end;
      wait(Acc, Left) -> receive {go, N} -> a(N, [go | Acc], Left - 1) end.
      """

      binary = compile_erlang(source)
      assert_grouped(binary, ["a/3", "b/4", "wait/2"])
      calls = [{:message, [3]}, {:message, [4]}, {:timeout, [3]}, {:timeout, [4]}]

      assert run_js(binary, calls, tmp_dir, pausable: :all, stacktraces?: false) ==
               run_beam(binary, calls)
    end

    test "functions that call each other, with different arities and calls to another function",
         %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_group_regs).
      -export([a/1, b/3, id/1]).
      a([]) -> done;
      a([H | T]) -> X = id(H), Y = id({X, T}), b(T, X, Y).
      b(T, X, Y) -> A = id(X), B = id([Y, A]), C = id(A), {A, B, C, X, Y, a(T)}.
      id(X) -> X.
      """

      assert_grouped(compile_erlang(source), ["a/1", "b/3"])
      calls = [{:a, [[1, 2, 3]]}, {:b, [[4], 5, 6]}, {:a, [[]]}]

      assert_runs_like_beam(source, calls, tmp_dir, stacktraces?: false)
    end

    test "a function_clause names the one of the functions that call each other that raised", %{
      tmp_dir: tmp_dir
    } do
      source = """
      -module(calls_test_group_clause).
      -export([caught/1, a/1, b/2]).
      caught(X) ->
          try a(X) catch C:R:St -> [{M, F, Args, _} | _] = St, {C, R, {M, F, Args}} end.
      a([H | T]) -> b(H, T).
      b(x, T) -> a(T).
      """

      assert_grouped(compile_erlang(source), ["a/1", "b/2"])
      calls = [{:caught, [[]]}, {:caught, [[:x, :x]]}, {:caught, [[:x, :y, :z]]}]

      assert_runs_like_beam(source, calls, tmp_dir, stacktraces?: false)
    end

    test "y registers come back after a return from another function called in a cycle", %{
      tmp_dir: tmp_dir
    } do
      source = """
      -module(calls_test_group_returns).
      -export([a/1, b/2]).
      a(0) -> [];
      a(N) when N rem 2 =:= 0 -> X = {N}, L = a(N - 1), {a, N, X, L};
      a(N) -> X = [N], L = b(N - 1, X), M = a(N - 1), {a, N, X, L, M}.
      b(0, X) -> X;
      b(N, X) -> L = a(N - 1), M = b(N - 1, N), {b, N, X, L, M}.
      """

      assert_grouped(compile_erlang(source), ["a/1", "b/2"])
      calls = [{:a, [7]}, {:a, [8]}, {:b, [6, :x]}]

      assert_runs_like_beam(source, calls, tmp_dir, stacktraces?: false)
    end

    test "functions that call each other are called from outside", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_group_outside).
      -export([a/1, apply_it/3, call_it/2, local/1, local_tail/1, plain/1,
               through_fun/1]).
      a([]) -> [];
      a([H | T]) -> [H | b(T)].
      b([]) -> {};
      b([H | T]) -> {H, a(T)}.
      apply_it(M, F, X) -> {apply(M, F, [X]), X}.
      call_it(F, X) -> {F(X), X}.
      local(X) -> {a(X), b(X), X}.
      local_tail(X) -> b(X).
      plain(X) -> {a(X), X}.
      through_fun(X) -> {call_it(fun a/1, X), call_it(fun b/1, X)}.
      """

      other_binary =
        compile_erlang("""
        -module(calls_test_group_other).
        -export([f/1]).
        f(X) -> {calls_test_group_outside:a(X), X}.
        """)

      assert_grouped(compile_erlang(source), ["a/1", "b/1"])
      list = [1, 2, 3]

      calls = [
        {:a, [list]},
        {:apply_it, [:calls_test_group_outside, :a, list]},
        {:apply_it, [:calls_test_group_other, :f, list]},
        {:call_it, [Function.capture(:calls_test_group_outside, :a, 1), list]},
        {:local, [list]},
        {:local_tail, [list]},
        {:plain, [list]},
        {:through_fun, [list]}
      ]

      # plain/1 isn't pausable, so it calls a/1 the way JS code does.
      pausable =
        [{:calls_test_group_other, :f, 1}] ++
          for {name, arity} <- [
                a: 1,
                apply_it: 3,
                b: 1,
                call_it: 2,
                local: 1,
                local_tail: 1,
                through_fun: 1
              ],
              do: {:calls_test_group_outside, name, arity}

      assert_runs_like_beam(source, calls, tmp_dir,
        other_modules: [other_binary],
        pausable: pausable,
        stacktraces?: false
      )
    end

    test "mutual body recursion 100,000 deep", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_group_deep).
      -export([a/1]).
      a(0) -> [];
      a(N) -> [N | b(N - 1)].
      b(0) -> [];
      b(N) -> [N * 2 | a(N - 1)].
      """

      binary = compile_erlang(source)
      assert_grouped(binary, ["a/1", "b/1"])
      calls = [{:a, [100_000]}, {:a, [99_999]}]

      assert run_js(binary, calls, tmp_dir, pausable: :all, stacktraces?: false) ==
               run_beam(binary, calls)
    end

    test "functions reached both by a jump and through the loop return to the right caller", %{
      tmp_dir: tmp_dir
    } do
      source = """
      -module(calls_test_group_both_ways).
      -export([start/2, outside/3]).
      start(N, F) -> {outside(N, F, first), a(N, F), F(N, F, last), N}.
      outside(N, F, X) -> {out, X, a(N, F), b(N, F), X}.
      a(0, _F) -> [];
      a(N, F) when N rem 3 =:= 0 -> X = F(N - 1, F, N), [N, X | b(N - 1, F)];
      a(N, F) -> [N | b(N - 1, F)].
      b(0, _F) -> {};
      b(N, F) -> X = a(N - 1, F), {b, N, X, a(N - 1, F)}.
      """

      # The fun comes in as an arg of an exported function, so erlc can't make its call a local one.
      # It keeps outside/3 out of the group, as a call of a fun is no edge.
      binary = compile_erlang(source)
      assert_keys(binary, [:call_fun])
      assert_grouped(binary, ["a/2", "b/2"])
      outside = Function.capture(:calls_test_group_both_ways, :outside, 3)

      assert_runs_like_beam(source, [{:start, [7, outside]}], tmp_dir, stacktraces?: false)
    end

    test "errors under functions that call each other", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_group_errors).
      -export([twice/2]).
      twice(N, X) -> {through(N, X), through(N, ok), N}.
      through(N, X) -> try a(N, X) catch error:Reason -> {caught, Reason, N} end.
      a(0, X) -> check(X);
      a(N, X) -> [N | b(N - 1, X)].
      b(0, X) -> check(X);
      b(N, X) -> {N, a(N - 1, X)}.
      check(ok) -> [];
      check(X) -> error(X).
      """

      assert_grouped(compile_erlang(source), ["a/2", "b/2"])
      calls = [{:twice, [0, :bad]}, {:twice, [5, :bad]}, {:twice, [6, :bad]}]

      assert_runs_like_beam(source, calls, tmp_dir, stacktraces?: false)
    end

    test "a function that waits deep in mutual body recursion goes on", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_group_deep_wait).
      -export([message/1, timeout/1]).
      message(N) ->
          Parent = self(),
          spawn(fun() -> Parent ! {go, N} end),
          a(N, message).
      timeout(N) -> a(N, timeout).
      a(0, Kind) -> wait(Kind);
      a(N, Kind) -> [N | b(N - 1, Kind)].
      b(0, Kind) -> wait(Kind);
      b(N, Kind) -> {N, a(N - 1, Kind)}.
      wait(message) -> receive {go, N} -> [N] end;
      wait(timeout) -> receive never -> a(1, message) after 5 -> done end.
      """

      binary = compile_erlang(source)
      assert_grouped(binary, ["a/2", "b/2", "wait/1"])
      calls = [{:message, [3]}, {:message, [4]}, {:timeout, [3]}, {:timeout, [4]}]

      assert run_js(binary, calls, tmp_dir, pausable: :all, stacktraces?: false) ==
               run_beam(binary, calls)
    end

    test "waiting copies of functions that call each other", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_group_copies).
      -export([a/1, b/1]).
      a([]) -> [];
      a([H | T]) -> [H | b(T)].
      b([]) -> {};
      b([H | T]) -> {H, a(T)}.
      """

      binary = compile_erlang(source)
      assert_grouped(binary, ["a/1", "b/1"])
      [result] = run_beam(binary, [{:a, [[1, 2, 3]]}])

      for copied <- [[:a], [:a, :b]] do
        copy_mfas = MapSet.new(copied, &{:calls_test_group_copies, &1, 1})

        assert run_js(binary, [{:a@async, [[1, 2, 3]]}, {:a, [[1, 2, 3]]}], tmp_dir,
                 copy_mfas: copy_mfas,
                 pausable: :all,
                 stacktraces?: false
               ) == [result, result]
      end
    end

    test "y registers come back after each call, also after a trim", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_pausable_regs).
      -export([f/3]).
      f(X, Y, Z) -> A = id(X), B = id({A, Y}), C = id(Z), D = id([C | Z]), {B, D, id(Y)}.
      id(X) -> X.
      """

      binary = compile_erlang(source)
      assert_keys(binary, [:trim])
      calls = [{:f, [1, 2, 3]}]

      assert run_js(binary, calls, tmp_dir, pausable: :all) == run_beam(binary, calls)
    end

    test "calls across modules, from pausable code to plain code and back", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_pausable_main).
      -export([f/1, tail/1, plain_tail/1, back/1]).
      f(X) -> {calls_test_pausable_other:g(X), calls_test_pausable_other:plain(X), X}.
      tail(X) -> calls_test_pausable_other:g(X).
      plain_tail(X) -> calls_test_pausable_other:plain(X).
      back(X) -> {back, X}.
      """

      other_binary =
        compile_erlang("""
        -module(calls_test_pausable_other).
        -export([g/1, plain/1]).
        g(X) -> [calls_test_pausable_main:back(X), plain(X)].
        plain(X) -> {plain, X}.
        """)

      binary = compile_erlang(source)
      calls = [{:f, [1]}, {:tail, [2]}, {:plain_tail, [3]}, {:back, [4]}]

      pausable =
        [{:calls_test_pausable_other, :g, 1}] ++
          for {name, _args} <- calls, do: {:calls_test_pausable_main, name, 1}

      assert_runs_like_beam(source, calls, tmp_dir,
        other_modules: [other_binary],
        pausable: pausable
      )

      assert run_js(binary, calls, tmp_dir, other_modules: [other_binary], pausable: pausable) ==
               run_beam(binary, calls, other_modules: [other_binary])
    end

    test "a missing function of the set raises undef", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_pausable_missing).
      -export([f/1, tail/1]).
      f(X) -> {calls_test_pausable_missing:nofun(X)}.
      tail(X) -> calls_test_pausable_missing:nofun(X).
      """

      binary = compile_erlang(source)

      pausable =
        for {name, arity} <- [f: 1, tail: 1, nofun: 1],
            do: {:calls_test_pausable_missing, name, arity}

      assert_runs_like_beam(source, [{:f, [1]}, {:tail, [1]}], tmp_dir, pausable: pausable)

      assert run_js(binary, [{:f, [1]}, {:tail, [1]}], tmp_dir, pausable: pausable) ==
               List.duplicate({:error, :error, :undef}, 2)
    end

    test "a remote call of the module's own unexported function raises undef", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_pausable_own).
      -export([exported/1, f/1, local/1, tail/1]).
      f(X) -> {calls_test_pausable_own:g(X)}.
      tail(X) -> calls_test_pausable_own:g(X).
      local(X) -> {g(X), calls_test_pausable_own:exported(X)}.
      exported(X) -> X.
      g(X) -> {local, X}.
      """

      binary = compile_erlang(source)
      calls = [{:f, [1]}, {:tail, [1]}, {:local, [1]}]

      assert run_js(binary, calls, tmp_dir, pausable: :all) == [
               {:error, :error, :undef},
               {:error, :error, :undef},
               {:ok, {{:local, 1}, 1}}
             ]

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "tail calls through apply 100,000 long", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_pausable_apply_tail).
      -export([inst/2, ext/2, funs/2]).
      inst(_M, 0) -> done;
      inst(M, N) -> M:inst(M, N - 1).
      ext(_M, [0]) -> done;
      ext(M, [N]) -> apply(M, ext, [M, [N - 1]]).
      funs(_F, 0) -> done;
      funs(M, N) -> apply(fun M:funs/2, [M, N - 1]).
      """

      binary = compile_erlang(source)
      module = :calls_test_pausable_apply_tail

      calls = [
        {:inst, [module, 100_000]},
        {:ext, [module, [100_000]]},
        {:funs, [module, 100_000]}
      ]

      assert run_js(binary, calls, tmp_dir, pausable: :all) ==
               List.duplicate({:ok, :done}, 3)
    end

    test "body recursion through apply 100,000 deep", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_pausable_apply_deep).
      -export([inst/2, ext/2]).
      inst(_M, 0) -> 0;
      inst(M, N) -> N + M:inst(M, N - 1).
      ext(_M, 0) -> 0;
      ext(M, N) -> N + apply(fun M:ext/2, [M, N - 1]).
      """

      binary = compile_erlang(source)
      module = :calls_test_pausable_apply_deep
      calls = [{:inst, [module, 100_000]}, {:ext, [module, 100_000]}]

      assert run_js(binary, calls, tmp_dir, pausable: :all) ==
               List.duplicate({:ok, 5_000_050_000}, 2)
    end

    # Plain targets go on past the code that pops the y registers, pausable ones through it.
    test "apply keeps the y registers with pausable and plain targets", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_pausable_apply_regs).
      -export([inst/4, ext/4, funs/3, tail/3, id/1, plain/1]).
      inst(M, F, X, Y) -> A = M:F(X), B = M:F({A, Y}), {A, B, X, Y}.
      ext(M, F, X, Y) -> A = apply(M, F, X), B = id(Y), C = apply(M, F, [Y]), {A, B, C, X, Y}.
      funs(F, X, Y) -> A = apply(F, X), B = apply(F, [Y]), {A, B, X, Y}.
      tail(M, F, X) -> id(X), M:F(X).
      id(X) -> X.
      plain(X) -> {plain, X}.
      """

      binary = compile_erlang(source)
      assert_keys(binary, [:apply, :apply_last, :call_ext])
      module = :calls_test_pausable_apply_regs

      own_calls =
        for name <- [:id, :plain],
            call <- [
              {:inst, [module, name, 1, 2]},
              {:ext, [module, name, [1], 2]},
              {:funs, [Function.capture(module, name, 1), [1], 2]},
              {:tail, [module, name, 1]}
            ],
            do: call

      calls = [
        {:inst, [:erlang, :tuple_size, {1}, 2]},
        {:tail, [:erlang, :abs, -1]} | own_calls
      ]

      pausable =
        for {name, arity} <- [inst: 4, ext: 4, funs: 3, tail: 3, id: 1],
            do: {module, name, arity}

      assert run_js(binary, calls, tmp_dir, pausable: pausable) == run_beam(binary, calls)
    end

    test "bad apply calls raise as in plain code", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_pausable_apply_bad).
      -export([inst/2, inst_tail/2, ext/3, ext_tail/3, funs/2, funs_tail/2, one/1]).
      inst(M, F) -> {M:F(1)}.
      inst_tail(M, F) -> M:F(1).
      ext(M, F, A) -> {apply(M, F, A)}.
      ext_tail(M, F, A) -> apply(M, F, A).
      funs(F, A) -> {apply(F, A)}.
      funs_tail(F, A) -> apply(F, A).
      one(X) -> local(X).
      local(X) -> X.
      """

      binary = compile_erlang(source)
      module = :calls_test_pausable_apply_bad
      one = Function.capture(module, :one, 1)

      mf_calls =
        for name <- [:inst, :inst_tail],
            args <- [[1, :one], [module, 1], [module, :nofun], [module, :local]],
            do: {name, args}

      mfa_calls =
        for name <- [:ext, :ext_tail],
            args <- [[module, :one, :a], [module, :one, [1 | 2]], [module, :one, [1, 2]]],
            do: {name, args}

      fun_calls =
        for name <- [:funs, :funs_tail],
            args <- [[:a, [1]], [one, :a], [one, [1 | 2]]],
            do: {name, args}

      calls = mf_calls ++ mfa_calls ++ fun_calls
      results = run_js(binary, calls, tmp_dir, pausable: :all)

      assert results == run_beam(binary, calls)
      assert Enum.all?(results, &match?({:error, :error, _reason}, &1))
    end

    test "apply of erlang:apply enters the function it calls", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_pausable_apply_apply).
      -export([inst/3, inst_tail/3, inst/4, inst_tail/4, ext/2, ext_tail/2, id/1]).
      inst(M, F, A) -> {M:apply(F, A)}.
      inst_tail(M, F, A) -> M:apply(F, A).
      inst(M, N, F, A) -> {M:apply(N, F, A)}.
      inst_tail(M, N, F, A) -> M:apply(N, F, A).
      ext(M, A) -> {apply(M, apply, A)}.
      ext_tail(M, A) -> apply(M, apply, A).
      id(X) -> X.
      """

      binary = compile_erlang(source)
      assert_keys(binary, [:apply, :apply_last, :call_ext, :call_ext_only])
      module = :calls_test_pausable_apply_apply
      id = Function.capture(module, :id, 1)

      calls =
        for {name, tail_name} <- [inst: :inst_tail, ext: :ext_tail],
            args <- [[id, [1]], [module, :id, [1]], [:erlang, :apply, [id, [1]]]],
            fun <- [name, tail_name] do
          if name == :inst, do: {fun, [:erlang | args]}, else: {fun, [:erlang, args]}
        end

      results = run_js(binary, calls, tmp_dir, pausable: :all)

      assert results == run_beam(binary, calls)
      assert Enum.uniq(results) == [{:ok, {1}}, {:ok, 1}]
    end

    test "apply calls with too many args raise system_limit", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_pausable_apply_limit).
      -export([ext/3, ext_tail/3, funs/2, funs_tail/2, one/1]).
      ext(M, F, A) -> {apply(M, F, A)}.
      ext_tail(M, F, A) -> apply(M, F, A).
      funs(F, A) -> {apply(F, A)}.
      funs_tail(F, A) -> apply(F, A).
      one(X) -> X.
      """

      binary = compile_erlang(source)
      module = :calls_test_pausable_apply_limit

      mfa_calls =
        for name <- [:ext, :ext_tail],
            fun <- [:one, :missing],
            {count, tail} <- [{1_023, []}, {1_024, []}, {1_023, :b}, {1_024, :b}],
            do: {name, [module, fun, List.duplicate(:a, count) ++ tail]}

      fun_calls =
        for name <- [:funs, :funs_tail],
            {count, tail} <- [{1_022, []}, {1_023, []}, {1_022, :b}, {1_023, :b}],
            do: {name, [:not_a_fun, List.duplicate(:a, count) ++ tail]}

      calls = mfa_calls ++ fun_calls
      expected = run_beam(binary, calls)

      assert run_js(binary, calls, tmp_dir) == expected
      assert run_js(binary, calls, tmp_dir, pausable: :all) == expected
      assert Enum.count(expected, &(&1 == {:error, :error, :system_limit})) == 12
    end

    # trace/2 returns the reason and the stacktrace of the error a call raises.
    test "bad apply calls, also behind erlang:apply, have the frames of plain code", %{
      tmp_dir: tmp_dir
    } do
      source = """
      -module(calls_test_pausable_apply_apply_bad).
      -export([f/2, one/1]).
      f(Via, A) ->
          R = via(Via, erlang, A),
          {R}.
      via(inst, M, [F, A]) ->
          {M:apply(F, A)};
      via(inst_tail, M, [F, A]) ->
          M:apply(F, A);
      via(ext, M, A) ->
          {apply(M, apply, A)};
      via(ext_tail, M, A) ->
          apply(M, apply, A);
      via(direct, _M, [F, A]) ->
          {apply(F, A)};
      via(direct_tail, _M, [F, A]) ->
          apply(F, A);
      via(direct, _M, [M, F, A]) ->
          {apply(M, F, A)};
      via(direct_tail, _M, [M, F, A]) ->
          apply(M, F, A).
      one(X) -> local(X).
      local(X) -> X.
      """

      binary = compile_erlang(source)
      module = :calls_test_pausable_apply_apply_bad
      one = Function.capture(module, :one, 1)

      setup_js = """
      for (const key of ["apply/2", "apply/3", "error/1", "error/3"]) {
        const [name, arity] = key.split("/");
        Interpreter.defineErlangFunction("erlang", name, Number(arity), Erlang[key]);
      }

      const testedModule = globalThis[Interpreter.moduleJsName("#{module}")];

      testedModule["trace/2"] = (...args) => {
        const f = testedModule["f/2"];
        let error;

        if (f.entry === undefined) {
          try {
            f(...args);
          } catch (thrown) {
            error = thrown;
          }
        } else {
          const process = Scheduler.spawn(f.entry, args);
          Scheduler.run();
          error = process.error;
        }

        return Type.tuple([error.value, Interpreter.boxStacktrace(error)]);
      };
      """

      too_many_args = List.duplicate(1, 1_024)
      two_args = [[:a, [1]], [one, :a], [one, [1 | 2]], [one, [1, 2]], [one, too_many_args]]

      three_args = [
        [1, :one, [1]],
        [module, 1, [1]],
        [module, :one, :a],
        [module, :one, [1, 2]],
        [module, :nofun, [1]],
        [module, :local, [1]],
        [module, :one, too_many_args]
      ]

      three_args_vias = [:ext, :ext_tail, :direct, :direct_tail]

      calls =
        for(via <- [:inst, :inst_tail | three_args_vias], args <- two_args, do: [via, args]) ++
          for via <- three_args_vias, args <- three_args, do: [via, args]

      trace_calls = Enum.map(calls, &{:trace, &1})
      plain_results = run_js(binary, trace_calls, tmp_dir, stacktraces: true, setup_js: setup_js)

      assert run_js(binary, trace_calls, tmp_dir,
               stacktraces: true,
               setup_js: setup_js,
               pausable: :all
             ) == plain_results

      frames =
        for {:ok, {_reason, stacktrace}} <- plain_results,
            do: for({^module, name, _arity, _location} <- stacktrace, do: name)

      assert length(frames) == length(calls)
      assert Enum.all?(frames, &(List.last(&1) == :f))
      assert Enum.any?(frames, &(&1 == [:via, :f]))

      f_calls = Enum.map(calls, &{:f, &1})

      # A fun comes back from JS as its inspect text.
      without_fun = fn
        {:error, :error, {:badarity, {_fun, args}}} -> {:error, :error, {:badarity, args}}
        result -> result
      end

      js_results = run_js(binary, f_calls, tmp_dir, pausable: :all)
      beam_results = run_beam(binary, f_calls)

      assert Enum.map(js_results, without_fun) == Enum.map(beam_results, without_fun)
    end

    test "erlang:yield/0 returns true and keeps the caller's values", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_yield).
      -export([body/2, tail/1, last/2, inst/3, inst_tail/2, ext/3, ext_tail/2, funs/3,
               funs_tail/2, call/2, in_try/2]).
      body(X, Y) -> A = erlang:yield(), B = erlang:yield(), {A, B, X, Y}.
      tail(_X) -> erlang:yield().
      last(X, Y) -> erlang:put(X, Y), id(X), erlang:yield().
      inst(M, X, Y) -> A = M:yield(), {A, X, Y}.
      inst_tail(M, _X) -> M:yield().
      ext(M, A, X) -> R = apply(M, yield, A), {R, X}.
      ext_tail(M, A) -> apply(M, yield, A).
      funs(F, A, X) -> R = apply(F, A), {R, X}.
      funs_tail(F, A) -> apply(F, A).
      call(F, X) -> R = F(), {R, X, tail(X)}.
      in_try(X, Y) ->
        try
          true = erlang:yield(),
          error({X, erlang:yield()})
        catch
          error:E -> {E, erlang:yield(), Y}
        end.
      id(X) -> X.
      """

      binary = compile_erlang(source)
      bodies = Map.new(BeamFile.read(binary).functions, &{&1.name, &1.body})
      yield = {:extfunc, :erlang, :yield, 0}

      assert {:call_ext, 0, yield} in bodies.body
      assert {:call_ext_only, 0, yield} in bodies.tail
      assert Enum.any?(bodies.last, &match?({:call_ext_last, 0, ^yield, _dealloc}, &1))
      assert_keys(binary, [:apply, :apply_last, :call_fun])

      fun = &:erlang.yield/0

      calls = [
        body: [1, 2],
        tail: [1],
        last: [1, 2],
        inst: [:erlang, 1, 2],
        inst_tail: [:erlang, 1],
        ext: [:erlang, [], 1],
        ext_tail: [:erlang, []],
        funs: [fun, [], 1],
        funs_tail: [fun, []],
        call: [fun, 1],
        in_try: [1, 2]
      ]

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    # The order isn't fixed on the BEAM, so the result isn't compared with it.
    test "processes that yield take turns", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_yield_turns).
      -export([f/1]).
      f(N) ->
        Parent = self(),
        spawn(fun() -> steps(Parent, a, N) end),
        spawn(fun() -> steps(Parent, b, N) end),
        collect(2 * N).
      steps(_Parent, _Name, 0) -> ok;
      steps(Parent, Name, N) -> Parent ! {Name, N}, erlang:yield(), steps(Parent, Name, N - 1).
      collect(0) -> [];
      collect(N) -> receive Step -> [Step | collect(N - 1)] end.
      """

      assert run_js(compile_erlang(source), [{:f, [3]}], tmp_dir, pausable: :all) ==
               [{:ok, [a: 3, b: 3, a: 2, b: 2, a: 1, b: 1]}]
    end

    test "stacktraces hold the right frames after a yield", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_yield_frames).
      -export([f/2]).
      f(Kind, M) ->
          try
              R = yields(Kind, M),
              {R}
          catch
              error:Reason:St ->
                  {Reason, [{F, A, L} || {calls_test_yield_frames, F, A, [_, {line, L}]} <- St]}
          end.
      yields(body, _M) ->
          true = erlang:yield(),
          b(a);
      yields(tail, _M) ->
          true = tail(),
          R = b(a),
          {R};
      yields(apply_tail, M) ->
          true = apply_tail(M),
          R = b(a),
          {R}.
      tail() ->
          erlang:yield().
      apply_tail(M) ->
          M:yield().
      b(X) ->
          erlang:yield(),
          {ok, Y} = X,
          Y.
      """

      calls = for kind <- [:body, :tail, :apply_tail], do: {:f, [kind, :erlang]}

      assert_runs_like_beam(source, calls, tmp_dir,
        stacktraces: true,
        setup_js: ~s/Interpreter.defineErlangFunction("erlang", "error", 1, Erlang["error\/1"]);/
      )
    end

    # The process's error keeps the frames on the call stack when it was thrown, which the calls
    # below read through a function the module calls directly.
    test "stacktraces hold the frames of the callers and leave out tail callers", %{
      tmp_dir: tmp_dir
    } do
      source = """
      -module(calls_test_pausable_frames).
      -export([f/1]).
      f(X) ->
          R = tail(X),
          {R}.
      tail(X) ->
          g(X).
      g(X) ->
          {id(X), bytecode_runner_js:frames()}.
      id(X) ->
          X.
      """

      setup_js = frames_js(:calls_test_pausable_frames)

      assert run_js(compile_erlang(source), [{:f, [1]}, {:f, [2]}], tmp_dir,
               stacktraces: true,
               setup_js: setup_js,
               pausable: :all
             ) == [{:ok, {{1, [g: 9, f: 4]}}}, {:ok, {{2, [g: 9, f: 4]}}}]
    end

    test "stacktraces hold a frame for each call of a function to itself", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_pausable_self_frames).
      -export([f/1]).
      f(0) ->
          bytecode_runner_js:frames();
      f(N) ->
          [N | f(N - 1)].
      """

      # The base case calls frames/0 as a tail call, which drops its own frame.
      setup_js = frames_js(:calls_test_pausable_self_frames)

      assert run_js(compile_erlang(source), [{:f, [3]}], tmp_dir,
               stacktraces: true,
               stacktraces?: true,
               setup_js: setup_js,
               pausable: :all
             ) == [{:ok, [3, 2, 1, f: 6, f: 6, f: 6]}]
    end

    # via/2 leaves the stack when it enters or calls the function, and no other frame does.
    test "stacktraces leave out callers that made a tail call through apply", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_pausable_apply_frames).
      -export([f/2, inst/2, ext/2, funs/2, g/1]).
      f(Via, M) ->
          R = via(Via, M),
          {R}.
      via(inst, M) -> inst(M, 1);
      via(ext, M) -> ext(M, [1]);
      via(funs, M) -> funs(fun M:g/1, [1]);
      via(body, M) ->
          R = M:g(1),
          {R}.
      inst(M, X) -> M:g(X).
      ext(M, A) -> apply(M, g, A).
      funs(F, A) -> apply(F, A).
      g(_) ->
          [bytecode_runner_js:frames()].
      """

      binary = compile_erlang(source)
      assert_keys(binary, [:apply, :apply_last, :call_ext_only])
      module = :calls_test_pausable_apply_frames
      calls = for via <- [:inst, :ext, :funs, :body], do: {:f, [via, module]}

      tail_result = {:ok, {[[g: 16, f: 4]]}}
      body_result = {:ok, {{[[g: 16, via: 10, f: 4]]}}}
      expected = [tail_result, tail_result, tail_result, body_result]

      assert run_js(binary, calls, tmp_dir,
               stacktraces: true,
               setup_js: frames_js(module),
               pausable: :all
             ) ==
               expected

      # With a plain g/1, the calls are plain ones.
      pausable =
        for {name, arity} <- [f: 2, via: 2, inst: 2, ext: 2, funs: 2], do: {module, name, arity}

      assert run_js(binary, calls, tmp_dir,
               stacktraces: true,
               setup_js: frames_js(module),
               pausable: pausable
             ) ==
               expected
    end
  end

  describe "running" do
    @moduletag :tmp_dir

    test "a function in the async set waits for a callback, an external function and apply", %{
      tmp_dir: tmp_dir
    } do
      source = """
      -module(calls_test_waiting).
      -export([fun_call/2, fun_tail_call/2, ext/1, ext_tail/1, ap/3, ap_tail/3]).
      fun_call(F, X) -> Y = F(X), wrap(Y).
      fun_tail_call(F, X) -> F(X).
      ext(X) -> Y = calls_test_waiting_cb:get(X), wrap(Y).
      ext_tail(X) -> calls_test_waiting_cb:get(X).
      ap(M, F, X) -> Y = M:F(X), wrap(Y).
      ap_tail(M, F, X) -> M:F(X).
      wrap(Y) -> {ok, Y}.
      """

      binary = compile_erlang(source)

      assert_keys(binary, [:call_fun, :call_ext, :call_ext_only, :apply, :apply_last])

      async_mfas =
        MapSet.new(
          [fun_call: 2, fun_tail_call: 2, ext: 1, ext_tail: 1, ap: 3, ap_tail: 3],
          fn {name, arity} -> {:calls_test_waiting, name, arity} end
        )

      # A callback and an Erlang function that wait, so they return a promise.
      callback_js =
        ~s/Type.compiledFunction(Type.atom("cb"), "cb", 1, 0, 0, [], async (x) => x)/

      setup_js = """
      Interpreter.defineErlangFunction("calls_test_waiting_cb", "get", 1, async (x) => x);
      """

      calls = [
        {:fun_call, [{:js, callback_js}, 1]},
        {:fun_tail_call, [{:js, callback_js}, 2]},
        {:ext, [3]},
        {:ext_tail, [4]},
        {:ap, [:calls_test_waiting_cb, :get, 5]},
        {:ap_tail, [:calls_test_waiting_cb, :get, 6]}
      ]

      assert run_js(binary, calls, tmp_dir, async_mfas: async_mfas, setup_js: setup_js) == [
               {:ok, {:ok, 1}},
               {:ok, 2},
               {:ok, {:ok, 3}},
               {:ok, 4},
               {:ok, {:ok, 5}},
               {:ok, 6}
             ]
    end

    test "non-tail and tail local calls with y registers", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_local).
      -export([a/1, z/0]).
      a(X) -> b(X), c(X).
      b(X) -> X.
      c(X) -> X.
      z() -> w().
      w() -> y.
      """

      assert_keys(compile_erlang(source), [:allocate, :call, :call_last, :call_only])

      assert_runs_like_beam(source, [{:a, [:p]}, {:a, [5]}, {:z, []}], tmp_dir)
    end

    test "trim", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_trim).
      -export([tr/3, t0/2]).
      tr(X, Y, Z) -> s(X), s(Z), s(Y), s(Z), Y.
      t0(X, Y) -> s(X), s(Y), ok.
      s(X) -> X.
      """

      binary = compile_erlang(source)
      bodies = Map.new(BeamFile.read(binary).functions, &{&1.name, &1.body})

      # tr keeps Y in y1 and Z in y0, then drops Z, so the return value is Y only when trim
      # moves y1 down to y0.
      assert {:trim, 1, 1} in bodies.tr
      assert {:trim, 1, 0} in bodies.t0

      assert_runs_like_beam(source, [{:tr, [:x, :y, :z]}, {:t0, [:x, :y]}], tmp_dir)
    end

    test "a self tail loop", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_loop).
      -export([s/1]).
      s(a) -> s(b); s(b) -> s(c); s(c) -> done.
      """

      assert_keys(compile_erlang(source), [:select_val, :call_only])

      assert_runs_like_beam(source, [{:s, [:a]}, {:s, [:b]}, {:s, [:c]}, {:s, [:d]}], tmp_dir)
    end

    test "external calls to hand-written functions", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_ext).
      -export([r/1, m/2, a/1, x/2, own/1, id/1]).
      r(L) -> lists:reverse(L, []).
      m(X, L) -> R = lists:member(X, L), s(R), R.
      a(X) -> atom_to_list(X).
      x(X, L) -> s(X), lists:reverse(L, []).
      own(X) -> calls_test_ext:id(X).
      id(X) -> X.
      s(X) -> X.
      """

      assert_keys(compile_erlang(source), [:call_ext, :call_ext_last, :call_ext_only])

      calls = [
        {:r, [[1, 2, 3]]},
        {:m, [2, [1, 2]]},
        {:m, [3, [1, 2]]},
        {:a, [:abc]},
        {:x, [:p, [:a, :b]]},
        {:own, [:q]}
      ]

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "apply", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_apply).
      -export([ap3/3, ap1/3, ap2/2, id/1, b/1]).
      ap3(M, F, A) -> apply(M, F, A).
      ap1(M, F, X) -> M:F(X).
      ap2(F, X) -> b(calls_test_apply:F(X)).
      id(X) -> X.
      b(X) -> X.
      """

      binary = compile_erlang(source)
      assert_keys(binary, [:apply, :apply_last, :swap, :call_ext_only])

      calls = [
        {:ap3, [:calls_test_apply, :id, [:a]]},
        {:ap3, [:lists, :reverse, [[1, 2], [3]]]},
        {:ap1, [:calls_test_apply, :id, 5]},
        {:ap1, [:erlang, :atom_to_list, :abc]},
        {:ap2, [:id, :c]}
      ]

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "apply with a module or function that isn't an atom", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_apply_badarg).
      -export([ap1/3, id/1]).
      ap1(M, F, X) -> M:F(X).
      id(X) -> X.
      """

      binary = compile_erlang(source)
      calls = [{:ap1, [1, :id, :a]}, {:ap1, [:calls_test_apply_badarg, "id", :a]}]

      assert run_js(binary, calls, tmp_dir) == run_beam(binary, calls)
    end

    test "apply of a local or missing function", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_apply_undef).
      -export([ap1/3, b/0]).
      ap1(M, F, X) -> M:F(X).
      b() -> l(a).
      l(X) -> X.
      """

      binary = compile_erlang(source)

      calls = [
        {:ap1, [:calls_test_apply_undef, :l, :a]},
        {:ap1, [:calls_test_apply_undef, :m, :a]}
      ]

      assert run_beam(binary, calls) == [{:error, :error, :undef}, {:error, :error, :undef}]
      assert run_js(binary, calls, tmp_dir) == run_beam(binary, calls)
    end

    test "a remote call to an unexported function", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_hidden).
      -export([own/1, other/1, b/0]).
      own(X) -> calls_test_hidden:h(X).
      other(X) -> calls_test_other:h(X).
      b() -> h(a).
      h(X) -> X.
      """

      # The runner loads one module, so the other module's local function is defined here.
      setup_js =
        ~s/Interpreter.defineErlangFunction("calls_test_other", "h", 1, (x0) => x0, false);/

      binary = compile_erlang(source)
      calls = [{:own, [:a]}, {:other, [:a]}, {:b, []}]

      assert run_beam(binary, calls) == [
               {:error, :error, :undef},
               {:error, :error, :undef},
               {:ok, :a}
             ]

      assert run_js(binary, calls, tmp_dir, setup_js: setup_js) == run_beam(binary, calls)
    end

    test "arithmetic and comparisons in bodies", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_bif).
      -export([add/2, dec/1, neg/1, mul/2, dv/2, rm/2, eqx/2, el/1, ts/1, len/1]).
      add(X, Y) -> X + Y.
      dec(X) -> X - 1.
      neg(X) -> -X.
      mul(X, Y) -> X * Y.
      dv(X, Y) -> X div Y.
      rm(X, Y) -> X rem Y.
      eqx(X, Y) -> X =:= Y.
      el(T) -> element(1, T).
      ts(T) -> tuple_size(T).
      len(L) -> length(L).
      """

      assert_keys(compile_erlang(source), [
        {:gc_bif, :+},
        {:gc_bif, :-},
        {:gc_bif, :*},
        {:gc_bif, :div},
        {:gc_bif, :rem},
        {:bif, :"=:="},
        {:bif, :element},
        {:bif, :tuple_size},
        {:gc_bif, :length}
      ])

      calls = [
        {:add, [1, 2]},
        {:add, [1, 2.5]},
        {:add, [Integer.pow(2, 70), 1]},
        {:dec, [0]},
        {:neg, [3]},
        {:mul, [6, 7]},
        {:dv, [7, 2]},
        {:dv, [-7, 2]},
        {:rm, [-7, 2]},
        {:eqx, [1, 1]},
        {:eqx, [1, 1.0]},
        {:el, [{:a, :b}]},
        {:ts, [{:a, :b, :c}]},
        {:len, [[1, 2, 3]]}
      ]

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "integer addition and subtraction in bodies", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_add_sub).
      -export([add/2, sub/2, same/1, inc/1, dec/1, add_neg/1, sub_neg/1, from_five/1]).
      -export([add_max/1, sub_max/1, add_big/1, sub_big/1]).
      add(X, Y) -> X + Y.
      sub(X, Y) -> X - Y.
      same(X) -> X - X.
      inc(X) -> X + 1.
      dec(X) -> X - 1.
      add_neg(X) -> X + -5.
      sub_neg(X) -> X - -5.
      from_five(X) -> 5 - X.
      add_max(X) -> X + 9007199254740991.
      sub_max(X) -> X - 9007199254740991.
      add_big(X) -> X + 9007199254740992.
      sub_big(X) -> X - 9007199254740992.
      """

      assert_keys(compile_erlang(source), [{:gc_bif, :+}, {:gc_bif, :-}])

      assert_runs_like_beam(
        source,
        arithmetic_calls(
          [:add, :sub],
          [:same, :inc, :dec, :add_neg, :sub_neg, :from_five] ++
            [:add_max, :sub_max, :add_big, :sub_big]
        ),
        tmp_dir,
        stacktraces: true
      )
    end

    test "integer addition and subtraction in guards", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_guard_add_sub).
      -export([add/2, sub/2, inc/1, from_five/1]).
      add(X, Y) when X + Y >= 9007199254740991 -> yes; add(_, _) -> no.
      sub(X, Y) when X - Y >= 9007199254740991 -> yes; sub(_, _) -> no.
      inc(X) when X + 1 =:= 9007199254740992 -> yes; inc(_) -> no.
      from_five(X) when 5 - X =:= 0 -> yes; from_five(_) -> no.
      """

      binary = compile_erlang(source)

      for %{name: name, body: body} <- BeamFile.read(binary).functions,
          op = %{add: :+, sub: :-, inc: :+, from_five: :-}[name] do
        assert Enum.any?(
                 body,
                 &match?({:gc_bif, ^op, {:f, label}, _, [_, _], _} when label > 0, &1)
               )
      end

      calls = arithmetic_calls([:add, :sub], [:inc, :from_five])
      assert_runs_like_beam(source, calls, tmp_dir, stacktraces: true)
    end

    # 6361 divides the largest safe integer, so times_6361 gives both safe limits exactly, and the
    # next multiples past them.
    test "integer multiplication and division in bodies", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_mul_div).
      -export([mul/2, dv/2, rm/2, square/1, times_6361/1, times_neg/1, times_zero/1]).
      -export([times_max/1, times_big/1, div_one/1, div_neg_one/1, div_two/1, div_neg/1]).
      -export([div_max/1, div_big/1, rem_one/1, rem_two/1, rem_neg/1, rem_max/1, rem_big/1]).
      mul(X, Y) -> X * Y.
      dv(X, Y) -> X div Y.
      rm(X, Y) -> X rem Y.
      square(X) -> X * X.
      times_6361(X) -> X * 6361.
      times_neg(X) -> X * -5.
      times_zero(X) -> X * 0.
      times_max(X) -> X * 9007199254740991.
      times_big(X) -> X * 9007199254740992.
      div_one(X) -> X div 1.
      div_neg_one(X) -> X div -1.
      div_two(X) -> X div 2.
      div_neg(X) -> X div -7.
      div_max(X) -> X div 9007199254740991.
      div_big(X) -> X div 9007199254740992.
      rem_one(X) -> X rem 1.
      rem_two(X) -> X rem 2.
      rem_neg(X) -> X rem -7.
      rem_max(X) -> X rem 9007199254740991.
      rem_big(X) -> X rem 9007199254740992.
      """

      assert_keys(compile_erlang(source), [{:gc_bif, :*}, {:gc_bif, :div}, {:gc_bif, :rem}])

      calls =
        arithmetic_calls(
          [:mul, :dv, :rm],
          [:square, :times_6361, :times_neg, :times_zero, :times_max, :times_big] ++
            [:div_one, :div_neg_one, :div_two, :div_neg, :div_max, :div_big] ++
            [:rem_one, :rem_two, :rem_neg, :rem_max, :rem_big],
          [2, 4, 7, 15, 94_906_267, 1_416_003_655_830, 1_416_003_655_831, 1_416_003_655_832]
        )

      assert_runs_like_beam(source, calls, tmp_dir, stacktraces: true)
    end

    test "integer multiplication and division in guards", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_guard_mul_div).
      -export([mul/2, dv/2, rm/2, times_neg/1, half/1, even/1]).
      mul(X, Y) when X * Y >= 9007199254740991 -> yes; mul(_, _) -> no.
      dv(X, Y) when X div Y >= 1 -> yes; dv(_, _) -> no.
      rm(X, Y) when X rem Y >= 1 -> yes; rm(_, _) -> no.
      times_neg(X) when X * -5 >= 0 -> yes; times_neg(_) -> no.
      half(X) when X div 2 =:= 0 -> yes; half(_) -> no.
      even(X) when X rem 2 =:= 0 -> yes; even(_) -> no.
      """

      binary = compile_erlang(source)
      ops = %{mul: :*, dv: :div, rm: :rem, times_neg: :*, half: :div, even: :rem}

      for %{name: name, body: body} <- BeamFile.read(binary).functions, op = ops[name] do
        assert Enum.any?(
                 body,
                 &match?({:gc_bif, ^op, {:f, label}, _, [_, _], _} when label > 0, &1)
               )
      end

      calls = arithmetic_calls([:mul, :dv, :rm], [:times_neg, :half, :even], [2, 4])
      assert_runs_like_beam(source, calls, tmp_dir, stacktraces: true)
    end

    # A -0 is equal to 0 in JS, so only what's made of it shows it, like a float.
    test "zero results of multiplication and division from negative operands", %{
      tmp_dir: tmp_dir
    } do
      source = """
      -module(calls_test_zero).
      -export([mul/2, times_neg/1, half/1, div_neg/1, even/1]).
      mul(X, Y) -> check(X * Y, 0).
      times_neg(X) -> check(X * -5, 0).
      half(X) -> check(X div 2, 0).
      div_neg(X) -> check(X div -2, 0).
      even(X) -> check(X rem 2, 0).
      check(R, Zero) ->
        {R, R =:= Zero, is_map_key(R, \#{0 => a}), \#{R => a} =:= \#{Zero => a}, float(R) =:= 0.0}.
      """

      assert_keys(compile_erlang(source), [{:gc_bif, :*}, {:gc_bif, :div}, {:gc_bif, :rem}])

      calls =
        [{:mul, [0, -5]}, {:mul, [-5, 0]}, {:mul, [0, 0]}, {:mul, [1, -5]}] ++
          for(
            name <- [:times_neg, :half, :div_neg, :even],
            x <- [-4, -2, -1, 0, 1, 2],
            do: {name, [x]}
          )

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "exact comparisons with an integer literal in bodies", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_exact).
      -export([zero/1, one/1, neg/1, max/1, big/1, neg_big/1, ne_one/1, ne_big/1]).
      -export([next_zero/1, next_big/1, prev_max/1]).
      zero(X) -> X =:= 0.
      one(X) -> 1 =:= X.
      neg(X) -> X =:= -5.
      max(X) -> X =:= 9007199254740991.
      big(X) -> X =:= 9007199254740992.
      neg_big(X) -> X =:= -9007199254740992.
      ne_one(X) -> X =/= 1.
      ne_big(X) -> X =/= 9007199254740992.
      next_zero(X) -> X + 1 =:= 0.
      next_big(X) -> X + 1 =:= 9007199254740992.
      prev_max(X) -> X - 1 =:= 9007199254740991.
      """

      assert_keys(compile_erlang(source), [{:bif, :"=:="}, {:bif, :"=/="}])

      names =
        [:zero, :one, :neg, :max, :big, :neg_big, :ne_one, :ne_big] ++
          [:next_zero, :next_big, :prev_max]

      assert_runs_like_beam(source, ordering_calls([], names), tmp_dir)
    end

    test "exact comparisons with an atom, [] or a small tuple in bodies", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_exact_constants).
      -export([eq_atom/1, eq_nil/1, eq_zero/1, eq_big/1, eq_nil_atom/1, eq_empty_list/1, eq_empty/1, eq_ip/1]).
      -export([ne_atom/1, ne_nil/1, ne_zero/1, ne_big/1, ne_nil_atom/1, ne_empty_list/1, ne_empty/1, ne_ip/1]).
      eq_atom(X) -> a =:= X.
      eq_nil(X) -> X =:= [].
      eq_zero(X) -> X =:= {num, 0}.
      eq_big(X) -> X =:= {num, 9007199254740992}.
      eq_nil_atom(X) -> X =:= {ok, nil}.
      eq_empty_list(X) -> X =:= {ok, []}.
      eq_empty(X) -> X =:= {}.
      eq_ip(X) -> X =:= {127, 0, 0, 1}.
      ne_atom(X) -> X =/= a.
      ne_nil(X) -> X =/= [].
      ne_zero(X) -> X =/= {num, 0}.
      ne_big(X) -> X =/= {num, 9007199254740992}.
      ne_nil_atom(X) -> X =/= {ok, nil}.
      ne_empty_list(X) -> X =/= {ok, []}.
      ne_empty(X) -> X =/= {}.
      ne_ip(X) -> X =/= {127, 0, 0, 1}.
      """

      assert_keys(compile_erlang(source), [{:bif, :"=:="}, {:bif, :"=/="}])

      names =
        [:eq_atom, :eq_nil, :eq_zero, :eq_big, :eq_nil_atom, :eq_empty_list, :eq_empty, :eq_ip] ++
          [:ne_atom, :ne_nil, :ne_zero, :ne_big, :ne_nil_atom, :ne_empty_list, :ne_empty, :ne_ip]

      assert_runs_like_beam(source, exact_constant_calls(names), tmp_dir)
    end

    test "ordering comparisons in bodies", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_order).
      -export([lt/2, gt/2, le/2, ge/2, lt_five/1, gt_five/1, le_neg/1, ge_neg/1]).
      -export([lt_max/1, gt_max/1, le_big/1, ge_big/1]).
      lt(X, Y) -> X < Y.
      gt(X, Y) -> X > Y.
      le(X, Y) -> X =< Y.
      ge(X, Y) -> X >= Y.
      lt_five(X) -> X < 5.
      gt_five(X) -> X > 5.
      le_neg(X) -> X =< -5.
      ge_neg(X) -> X >= -5.
      lt_max(X) -> X < 9007199254740991.
      gt_max(X) -> X > 9007199254740991.
      le_big(X) -> X =< 9007199254740992.
      ge_big(X) -> X >= 9007199254740992.
      """

      assert_keys(compile_erlang(source), [{:bif, :<}, {:bif, :>=}])

      assert_runs_like_beam(
        source,
        ordering_calls(
          [:lt, :gt, :le, :ge],
          [:lt_five, :gt_five, :le_neg, :ge_neg, :lt_max, :gt_max, :le_big, :ge_big]
        ),
        tmp_dir
      )
    end

    # The BEAM gives nonode@nohost here.
    test "bif0", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_bif0).
      -export([n/0]).
      n() -> node().
      """

      binary = compile_erlang(source)
      assert_keys(binary, [{:bif, :node}])

      assert run_js(binary, [{:n, []}], tmp_dir) == [{:ok, :hologram_client}]
    end

    @guard_bif_source """
    -module(calls_test_guard_bif).
    -export([a/3, bs/1, bt/1, e/1, f/2, fa/1, g/1, h/1, i/2, mg/2, mk/2, ms/1, n/1, np/0, nr/0,
             nt/2, o/3, s/1, t/1, x/3]).
    -export([ab/1, ba/2, bn/1, bo/2, bx/2, ce/1, d7/1, dv/2, dz/1, fl/1, ng/1, ps/1, r7/1, rm/2,
             ro/1, rz/1, tr/1]).
    -export([ad/2, bp/3, fd/2, ft/1, ml/2, sb/2, sl/2, sr/2]).
    -export([hc/1, hf/0, hg/1, hn/1, ho/1]).
    a(X, Y, Z) when (X and Y) == Z -> yes; a(_, _, _) -> no.
    ab(X) when abs(X) > 1 -> big; ab(_) -> small.
    ad(X, Y) when X + Y > 1 -> big; ad(_, _) -> small.
    ba(X, Y) when X band Y > 0 -> pos; ba(_, _) -> other.
    bn(X) when bnot X > 0 -> pos; bn(_) -> other.
    bo(X, Y) when X bor Y > 0 -> pos; bo(_, _) -> other.
    bp(B, S, L) when binary_part(B, S, L) =:= <<"b">> -> yes; bp(_, _, _) -> no.
    bs(X) when byte_size(X) > 1 -> long; bs(_) -> short.
    bt(X) when bit_size(X) > 8 -> long; bt(_) -> short.
    bx(X, Y) when X bxor Y > 0 -> pos; bx(_, _) -> other.
    ce(X) when ceil(X) > 1 -> big; ce(_) -> small.
    d7(X) when X div 7 > 0 -> pos; d7(_) -> other.
    dv(X, Y) when X div Y > 0 -> pos; dv(_, _) -> other.
    dz(X) when X div 0 > 0 -> pos; dz(_) -> other.
    e(X) when element(1, X) =:= a -> yes; e(_) -> no.
    f(F, A) when is_function(F, A) -> yes; f(_, _) -> no.
    fa(A) -> f(fun(X) -> X end, A).
    fd(X, Y) when X / Y > 1 -> big; fd(_, _) -> small.
    ft(X) when float(X) > 1 -> big; ft(_) -> small.
    fl(X) when floor(X) > 1 -> big; fl(_) -> small.
    g(X) when length(X) > 2 -> long; g(_) -> short.
    h(X) when hd(X) =:= 1 -> one; h(_) -> other.
    hc(X) -> case X of _ when hd(X) =:= 1 -> one; _ -> other end.
    hf() -> fun(X) when hd(X) =:= 1 -> one; (_) -> other end.
    hg(X) -> (hf())(X).
    hn(X) when hd(X) =:= 1; is_list(X) -> yes; hn(_) -> no.
    ho(X) when hd(X) =:= 1 orelse is_list(X) -> yes; ho(_) -> no.
    i(I, T) when element(I, T) =:= a -> yes; i(_, _) -> no.
    mg(K, M) when map_get(K, M) =:= 1 -> one; mg(_, _) -> other.
    mk(K, M) when is_map_key(K, M) =:= true -> has; mk(_, _) -> other.
    ml(X, Y) when X * Y > 1 -> big; ml(_, _) -> small.
    ms(X) when map_size(X) > 0 -> nonempty; ms(_) -> empty.
    n(X) when node(X) =:= 'a@host' -> yes; n(_) -> no.
    ng(X) when -X > 1 -> big; ng(_) -> small.
    np() -> n(self()).
    nr() -> n(make_ref()).
    nt(X, Y) when (not X) == Y -> yes; nt(_, _) -> no.
    o(X, Y, Z) when (X or Y) == Z -> yes; o(_, _, _) -> no.
    ps(X) when +X > 1 -> big; ps(_) -> small.
    r7(X) when X rem 7 > 0 -> pos; r7(_) -> other.
    rm(X, Y) when X rem Y > 0 -> pos; rm(_, _) -> other.
    ro(X) when round(X) > 1 -> big; ro(_) -> small.
    rz(X) when X rem 0 > 0 -> pos; rz(_) -> other.
    s(X) when tuple_size(X) > 2 -> big; s(_) -> small.
    sb(X, Y) when X - Y > 1 -> big; sb(_, _) -> small.
    sl(X, Y) when X bsl Y > 1 -> big; sl(_, _) -> small.
    sr(X, Y) when X bsr Y > 1 -> big; sr(_, _) -> small.
    t(X) when tl(X) =:= [] -> single; t(_) -> other.
    tr(X) when trunc(X) > 1 -> big; tr(_) -> small.
    x(X, Y, Z) when (X xor Y) == Z -> yes; x(_, _, _) -> no.
    """

    # The calls of @guard_bif_source whose guard BIF gets arguments it raises for.
    @failing_guard_bif_calls [
      {:a, [true, :b, true]},
      {:a, [:b, true, false]},
      {:bs, [%{}]},
      {:bt, [%{}]},
      {:e, [{}]},
      {:e, [:a]},
      {:g, [[1, 2, 3 | :t]]},
      {:g, [:a]},
      {:h, [[]]},
      {:h, [:a]},
      {:i, [0, {:a}]},
      {:i, [2, {:a}]},
      {:i, [3, {:b, :a}]},
      {:i, [Integer.pow(2, 60), {:a}]},
      {:i, [1.0, {:a}]},
      {:i, [1, :a]},
      {:f, [:a, -1]},
      {:f, [:a, :b]},
      {:mg, [:k, %{}]},
      {:mg, [:k, :a]},
      {:mg, [:k, nil]},
      # The module has a function with the name of the key.
      {:mg, [:np, :calls_test_guard_bif]},
      {:mk, [:k, :a]},
      {:ms, [:a]},
      {:n, [:a]},
      {:nt, [:a, true]},
      {:o, [false, :b, false]},
      {:o, [:b, false, false]},
      {:s, [:a]},
      {:t, [[]]},
      {:t, [:a]},
      {:x, [true, :b, true]},
      {:x, [:b, true, false]}
    ]

    # More calls of @guard_bif_source whose guard BIF raises, each name with each argument list.
    @failing_guard_bif_call_groups [
      {[:hc, :hg, :hn, :ho], [[[]], [:a]]},
      {[:ab, :bn, :ce, :fl, :ft, :ng, :ps, :ro, :tr], [[:a], [{}]]},
      {[:ad, :fd, :ml, :sb, :sl, :sr], [[:a, 1], [1, :a], [{}, 1.0]]},
      {[:sl, :sr], [[1.0, 1], [1, 1.0]]},
      {[:bp], [[:a, 0, 1], [<<1::3>>, 0, 0], ["abc", 0.0, 1], ["abc", 0, :a], ["abc", 0, 1.0]]},
      {[:bp],
       [
         ["abc", -1, 0],
         ["abc", -1, 1],
         ["abc", 4, 0],
         ["abc", 0, 4],
         ["abc", 1, 3],
         ["abc", 3, -4],
         ["abc", 1, -2],
         ["abc", Integer.pow(2, 60), 1],
         ["abc", -Integer.pow(2, 60), 1],
         ["abc", 1, Integer.pow(2, 60)],
         ["abc", 1, -Integer.pow(2, 60)]
       ]},
      {[:fd], [[1, 0], [1, 0.0], [1, -0.0], [1.0, 0], [Integer.pow(2, 60), 0], [:a, 0]]},
      {[:ba, :bo, :bx, :dv, :rm], [[:a, 1], [1, :a], [1.0, 1], [1, 1.0]]},
      {[:dv, :rm], [[1, 0], [Integer.pow(2, 60), 0]]},
      {[:bn, :d7, :dz, :r7, :rz], [[1.0], [:a]]},
      {[:dz, :rz], [[7], [Integer.pow(2, 60)]]}
    ]

    @failing_guard_bif_calls @failing_guard_bif_calls ++
                               for(
                                 {names, args_list} <- @failing_guard_bif_call_groups,
                                 name <- names,
                                 args <- args_list,
                                 do: {name, args}
                               )

    test "guard bifs with fail labels", %{tmp_dir: tmp_dir} do
      bodies =
        @guard_bif_source
        |> compile_erlang()
        |> BeamFile.read()
        |> Map.get(:functions)
        |> Map.new(&{&1.name, &1.body})

      for {name, bif} <- [
            a: :and,
            ab: :abs,
            ad: :+,
            bp: :binary_part,
            fd: :/,
            ft: :float,
            ml: :*,
            sb: :-,
            sl: :bsl,
            sr: :bsr,
            ba: :band,
            bn: :bnot,
            bo: :bor,
            bx: :bxor,
            ce: :ceil,
            d7: :div,
            dv: :div,
            dz: :div,
            fl: :floor,
            ng: :-,
            ps: :+,
            r7: :rem,
            rm: :rem,
            ro: :round,
            rz: :rem,
            tr: :trunc,
            bs: :byte_size,
            bt: :bit_size,
            e: :element,
            f: :is_function,
            g: :length,
            h: :hd,
            hc: :hd,
            "-hf/0-fun-0-": :hd,
            hn: :hd,
            ho: :hd,
            i: :element,
            mg: :map_get,
            mk: :is_map_key,
            ms: :map_size,
            n: :node,
            nt: :not,
            o: :or,
            s: :tuple_size,
            t: :tl,
            x: :xor
          ] do
        assert Enum.any?(bodies[name], &guard_bif?(&1, bif)), "no guard #{bif} in #{name}"
      end

      calls = [
        {:a, [true, true, true]},
        {:a, [true, false, true]},
        {:bs, ["ab"]},
        {:bs, [<<1::9>>]},
        {:bs, ["a"]},
        {:bt, ["ab"]},
        {:bt, [<<1::3>>]},
        {:e, [{:a, 1}]},
        {:e, [{:b, 1}]},
        {:f, [:a, 0]},
        {:fa, [0]},
        {:fa, [1]},
        {:fa, [Integer.pow(2, 60)]},
        {:g, [[1, 2, 3]]},
        {:g, [[1]]},
        {:h, [[1]]},
        {:h, [[1 | :t]]},
        {:h, [[2]]},
        {:i, [1, {:a}]},
        {:i, [2, {:b, :a}]},
        {:mg, [:a, %{a: 1}]},
        {:mg, [:a, %{a: 2}]},
        {:mk, [:a, %{a: 1}]},
        {:mk, [:b, %{a: 1}]},
        {:ms, [%{a: 1}]},
        {:ms, [%{}]},
        {:np, []},
        {:nr, []},
        {:nt, [true, false]},
        {:nt, [false, false]},
        {:o, [false, false, false]},
        {:o, [true, false, false]},
        {:s, [{1, 2, 3}]},
        {:s, [{1}]},
        {:t, [[1]]},
        {:t, [[1, 2]]},
        {:t, [[1 | :t]]},
        {:x, [true, true, false]},
        {:x, [true, false, false]}
      ]

      hd_calls = for name <- [:hc, :hg, :hn, :ho], arg <- [[1], [2]], do: {name, [arg]}

      big = Integer.pow(2, 60)

      number_calls =
        for name <- [:ab, :ce, :fl, :ng, :ps, :ro, :tr],
            arg <- [-3, 0, 2, big, -big, -2.5, 0.5, 1.5, 2.5, 1.0e20],
            do: {name, [arg]}

      integer_calls =
        for(arg <- [-3, -1, 0, 2, big, -big], do: {:bn, [arg]}) ++
          for(
            name <- [:ba, :bo, :bx, :dv, :rm],
            args <- [[6, 3], [6, -3], [-7, 2], [big, 3], [3, big], [big, -big], [0, 5]],
            do: {name, args}
          ) ++
          for(name <- [:d7, :r7], arg <- [-15, 0, 15, big, -big], do: {name, [arg]})

      # Calls whose BIF can still raise after its arguments pass the check, on a float overflow or
      # an integer too big for a double, and calls of binary_part/3 that hold.
      huge = Integer.pow(2, 1100)

      partial_calls =
        for(
          name <- [:ad, :sb, :ml, :fd],
          args <- [
            [1, 2],
            [3, 1],
            [big, 3],
            [-big, big],
            [1.5, 2],
            [2, 1.5],
            [1.0e308, 1.0e308],
            [-1.0e308, 1.0e308],
            [1.0e308, 10.0],
            [huge, 1.0],
            [1.0, huge]
          ],
          do: {name, args}
        ) ++
          for(args <- [[1.0e308, 0.1], [huge, 2], [1, -0.5], [0, 2]], do: {:fd, args}) ++
          for(arg <- [-3, 0, 2, 2.5, big, huge, -huge], do: {:ft, [arg]}) ++
          for(
            name <- [:sl, :sr],
            args <- [[1, 2], [5, 1], [big, 3], [-5, 1], [3, -1], [1, 70], [-big, -2]],
            do: {name, args}
          ) ++
          for(
            args <- [
              ["abc", 1, 1],
              ["abc", 0, 0],
              ["abc", 0, 3],
              ["abc", 3, 0],
              ["abc", 3, -3],
              ["abc", 1, 2],
              ["abc", 1, -1],
              ["abc", 2, -1],
              ["abc", 2, -2],
              ["", 0, 0]
            ],
            do: {:bp, args}
          )

      assert_runs_like_beam(
        @guard_bif_source,
        calls ++
          hd_calls ++ number_calls ++ integer_calls ++ partial_calls ++ @failing_guard_bif_calls,
        tmp_dir
      )
    end

    # A left side that isn't a boolean fails the whole guard.
    test "andalso and orelse in guards", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_guard_andalso_orelse).
      -export([a/1, a/2, o/1, o/2]).
      a(X) when X andalso is_atom(X) -> yes; a(_) -> no.
      a(X, Y) when X andalso Y -> yes; a(_, _) -> no.
      o(X) when X orelse is_atom(X) -> yes; o(_) -> no.
      o(X, Y) when X orelse Y -> yes; o(_, _) -> no.
      """

      args = [true, false, nil, 1]

      calls =
        for(name <- [:a, :o], x <- args, do: {name, [x]}) ++
          for name <- [:a, :o], x <- args, y <- args, do: {name, [x, y]}

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    # Any error built in a guard would escape it, so the calls only return when none is built.
    test "a guard whose check fails builds no error", %{tmp_dir: tmp_dir} do
      setup_js = ~s/Interpreter.raiseBifError = () => { throw new Error("built an error"); };/

      assert_runs_like_beam(@guard_bif_source, @failing_guard_bif_calls, tmp_dir,
        setup_js: setup_js
      )
    end

    # The functions take the shift as an argument, since the compiler would build the integers itself
    # otherwise. No call returns an integer near the limit, which would be slow to pass around.
    test "shifts near and past the integer size limit", %{tmp_dir: tmp_dir} do
      source = """
      -module(bytecode_calls_integer_limit).
      -export([b/1, c/1, g/1, l/2, r/2]).
      b(S) -> (1 bsl S) bsr S.
      c(S) -> try 1 bsl S of _ -> ok catch error:R -> R end.
      g(S) when 1 bsl S > 0 -> yes; g(_) -> no.
      l(X, S) -> X bsl S.
      r(X, S) -> X bsr S.
      """

      huge = Integer.pow(2, 64)

      calls =
        for(name <- [:c, :g], shift <- [4_194_239, 4_194_240, huge, -huge], do: {name, [shift]}) ++
          [
            {:b, [4_194_239]},
            {:b, [4_194_240]},
            {:l, [1, 4_194_240]},
            {:l, [1, huge]},
            {:l, [1, -huge]},
            {:l, [-1, huge]},
            {:l, [-1, -huge]},
            {:l, [0, huge]},
            {:r, [1, -4_194_240]},
            {:r, [1, huge]},
            {:r, [1, -huge]},
            {:r, [-1, huge]},
            {:r, [-1, -huge]},
            {:r, [0, -huge]}
          ]

      assert_runs_like_beam(source, calls, tmp_dir, stacktraces: true)
    end

    # The functions build the big integers from a shift and return something small, like the ones for
    # the shifts above. They catch the errors, whose args would be slow to pass around too.
    test "arithmetic near and past the integer size limit", %{tmp_dir: tmp_dir} do
      source = """
      -module(bytecode_calls_arithmetic_limit).
      -export([a/2, ag/2, m/2, mg/2, p/2, s/2, sg/2]).
      a(S, Y) -> M = max(S), try M + Y of R -> R - M catch error:E -> E end.
      ag(S, Y) -> add_guard(max(S), Y).
      m(S, Y) -> X = max(S), try X * Y of R -> R div X catch error:E -> E end.
      mg(S, Y) -> multiply_guard(max(S), Y).
      p(X, N) -> try pow(X, N) of _ -> ok catch error:E -> E end.
      s(S, Y) -> M = -max(S), try M - Y of R -> R - M catch error:E -> E end.
      sg(S, Y) -> subtract_guard(-max(S), Y).
      add_guard(X, Y) when X + Y > 0 -> yes; add_guard(_, _) -> no.
      max(S) -> P = 1 bsl (S - 1), P - 1 + P.
      multiply_guard(X, Y) when X * Y > 0 -> yes; multiply_guard(_, _) -> no.
      pow(X, 1) -> X;
      pow(X, N) when N rem 2 =:= 0 -> pow(X * X, N div 2);
      pow(X, N) -> X * pow(X * X, N div 2).
      subtract_guard(X, Y) when X - Y < 0 -> yes; subtract_guard(_, _) -> no.
      """

      # max(S) is 2^S - 1, so with this factor the product fits for 4_194_175 bits, not for one more
      factor = Integer.pow(2, 64) + 1

      calls =
        for(name <- [:a, :ag, :s, :sg], other <- [-1, 0, 1], do: {name, [4_194_240, other]}) ++
          for(
            name <- [:m, :mg],
            args <- [[4_194_175, factor], [4_194_176, factor], [4_194_240, 1], [4_194_240, 2]],
            do: {name, args}
          ) ++ [{:p, [3, 1000]}, {:p, [3, 3_000_000]}]

      assert_runs_like_beam(source, calls, tmp_dir, stacktraces: true)
    end

    # The functions with a guard are exported, so the Erlang compiler can't tell that they only get
    # integers, and the guard BIFs keep their fail labels. xk/1 checks the type itself, which drops the
    # label, so there the error escapes the guard on the BEAM too.
    @bitwise_limit_source """
    -module(bytecode_calls_bitwise_limit).
    -export([a/2, ag/2, and_guard/2, n/2, ng/2, not_guard/1, x/3, xg/3, xk/2, xl/2,
             xor_guard/2, xor_literal_guard/1]).
    a(S, Y) -> M = -max(S), try M band Y of R -> R - M catch error:E -> E end.
    ag(S, T) -> and_guard(-max(S), -(1 bsl T)).
    n(S, Sign) -> M = Sign * max(S), try bnot M of R -> R + M catch error:E -> E end.
    ng(S, Sign) -> not_guard(Sign * max(S)).
    x(S, Sign, Y) -> M = Sign * max(S), try M bxor Y of R -> (R bxor Y) - M catch error:E -> E end.
    xg(S, Sign, Y) -> xor_guard(Sign * max(S), Y).
    xk(S, Sign) -> try xor_known_guard(Sign * max(S)) catch error:E -> E end.
    xl(S, Sign) -> xor_literal_guard(Sign * max(S)).
    and_guard(X, Y) when X band Y < 0 -> yes; and_guard(_, _) -> no.
    max(S) -> P = 1 bsl (S - 1), P - 1 + P.
    not_guard(X) when bnot X =/= 0 -> yes; not_guard(_) -> no.
    xor_guard(X, Y) when X bxor Y =/= 0 -> yes; xor_guard(_, _) -> no.
    xor_known_guard(X) when is_integer(X), X bxor -1 =/= 0 -> yes; xor_known_guard(_) -> no.
    xor_literal_guard(X) when X bxor -1 =/= 0 -> yes; xor_literal_guard(_) -> no.
    """

    # The functions build the big integers from a shift and return something small, like the ones for
    # the shifts above.
    test "bitwise operators near and past the integer size limit", %{tmp_dir: tmp_dir} do
      bodies =
        @bitwise_limit_source
        |> compile_erlang()
        |> BeamFile.read()
        |> Map.get(:functions)
        |> Map.new(&{&1.name, &1.body})

      for {name, bif} <- [
            and_guard: :band,
            not_guard: :bnot,
            xor_guard: :bxor,
            xor_literal_guard: :bxor
          ] do
        assert Enum.any?(bodies[name], &guard_bif?(&1, bif)), "no guard #{bif} in #{name}"
      end

      refute Enum.any?(bodies.xor_known_guard, &guard_bif?(&1, :bxor))

      sizes = [4_194_239, 4_194_240]

      calls =
        for(
          name <- [:n, :ng, :xk, :xl],
          size <- sizes,
          sign <- [1, -1],
          do: {name, [size, sign]}
        ) ++
          for(
            name <- [:x, :xg],
            size <- sizes,
            sign <- [1, -1],
            other <- [-1, 0, 1],
            do: {name, [size, sign, other]}
          ) ++
          [{:a, [4_194_240, -1]}, {:ag, [4_194_240, 0]}, {:ag, [4_194_239, 4_194_238]}]

      assert_runs_like_beam(@bitwise_limit_source, calls, tmp_dir, stacktraces: true)
    end

    # Not compared with the BEAM, where band/2 gives a broken term here instead of raising. The guard
    # fails there too.
    test "band/2 past the integer size limit in a guard", %{tmp_dir: tmp_dir} do
      binary = compile_erlang(@bitwise_limit_source)

      assert run_js(binary, [{:ag, [4_194_240, 4_194_239]}], tmp_dir) == [{:ok, :no}]
    end

    # The parsing functions are compiled from the BEAM's own erlang module, cut down to them, except
    # big_binary_to_int/2, which has a hand port. The calls build the texts themselves and return
    # something small, like the ones for the shifts above.
    @tag timeout: 180_000
    test "parsing integers near and past the integer size limit", %{tmp_dir: tmp_dir} do
      source = """
      -module(bytecode_calls_parse_limit).
      -export([decimal/2, repeated/6]).
      decimal(Kind, Last) ->
        P = 1 bsl (4194240 - id(1)),
        Max = P - 1 + P,
        Text = integer_to_binary(Max),
        Start = binary:part(Text, 0, byte_size(Text) - 1),
        try parse(Kind, <<Start/binary, Last>>, 10) of
          R -> R =:= Max
        catch
          error:E:Stack -> caught(E, Stack)
        end.
      repeated(Kind, Prefix, Char, Count, Suffix, Base) ->
        Text = <<Prefix/binary, (binary:copy(Char, Count))/binary, Suffix/binary>>,
        try parse(Kind, Text, Base) of
          R -> R rem 1000003
        catch
          error:E:Stack -> caught(E, Stack)
        end.
      caught(Reason, [{Module, Name, Args, Info} | _]) -> {Reason, Module, Name, length(Args), Info}.
      id(X) -> X.
      parse(binary, Text, 10) -> binary_to_integer(Text);
      parse(binary, Text, Base) -> binary_to_integer(Text, Base);
      parse(list, Text, 10) -> list_to_integer(binary_to_list(Text));
      parse(list, Text, Base) -> list_to_integer(binary_to_list(Text), Base).
      """

      # The decimal digits of the biggest integer end with 5
      calls =
        for kind <- [:binary, :list],
            call <- [
              {:decimal, [kind, ?5]},
              {:decimal, [kind, ?6]},
              {:repeated, [kind, "-1", "0", 1_048_560, "", 16]},
              {:repeated, [kind, "1", "0", 1_048_560, "x", 16]},
              {:repeated, [kind, "", "1", 1_262_610, "x", 10]},
              {:repeated, [kind, "", "1", 1_262_611, "x", 10]}
            ],
            do: call

      {:erlang, erlang_binary, _file} = :code.get_object_code(:erlang)
      erlang_beam_file = BeamFile.read(erlang_binary)

      names = [:badarg_with_info, :binary_to_integer, :error_with_info, :list_to_integer]
      functions = Enum.filter(erlang_beam_file.functions, &(&1.name in names))

      binary = compile_erlang(source)

      js_results =
        run_js(binary, calls, tmp_dir,
          other_modules: [%{erlang_beam_file | functions: functions}],
          stacktraces: true,
          timeout: 120_000
        )

      # The BEAM runs its own erlang module, which it can't load again
      assert js_results == run_beam(binary, calls)
    end

    test "node/1 in a guard", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_guard_node).
      -export([decoded/1, g/1, local/0]).
      g(X) when node(X) =:= 'a@host' -> yes; g(_) -> no.
      decoded(Binary) -> g(binary_to_term(Binary)).
      local() -> g(list_to_pid("<0.11.222>")).
      """

      binary = compile_erlang(source)
      bodies = Map.new(BeamFile.read(binary).functions, &{&1.name, &1.body})
      assert Enum.any?(bodies.g, &match?({:bif, :node, {:f, label}, [_], _} when label > 0, &1))

      # NEW_PID_EXT of a@host
      pid_binary = <<131, 88, 119, 6, "a@host", 11::32, 222::32, 0::32>>

      assert run_beam(binary, [{:decoded, [pid_binary]}]) == [{:ok, :yes}]

      assert_runs_like_beam(
        source,
        [{:decoded, [pid_binary]}, {:local, []}, {:g, [:a]}],
        tmp_dir
      )
    end

    # run_beam/3 runs each call in a new process, so both sides start with an empty dictionary.
    test "the process dictionary", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_process_dictionary).
      -export([erase_key/2, get_key/2, put_twice/3]).
      erase_key(K, V) -> put(K, V), {erase(K), erase(K), get(K)}.
      get_key(K, V) -> Before = get(K), put(K, V), {Before, get(K)}.
      put_twice(K, V1, V2) -> {put(K, V1), put(K, V2), get(K)}.
      """

      binary = compile_erlang(source)
      assert_keys(binary, [{:bif, :get}])

      calls = [
        {:erase_key, [:a, 1]},
        {:erase_key, [{:a, [1]}, nil]},
        {:get_key, [:a, 1]},
        {:get_key, [1.0, :undefined]},
        {:put_twice, [:a, 1, 2]},
        {:put_twice, ["a", nil, :b]}
      ]

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "a long self tail loop keeps the JS stack flat", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_count).
      -export([count/1]).
      count(0) -> done; count(N) -> count(N - 1).
      """

      assert_runs_like_beam(source, [{:count, [1_000_000]}], tmp_dir)
    end

    test "a bif in a body that raises", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_bif_error).
      -export([add/2, len/1]).
      add(X, Y) -> X + Y.
      len(L) -> length(L).
      """

      binary = compile_erlang(source)
      calls = [{:add, [1, :a]}, {:len, [:a]}]

      assert run_beam(binary, calls) == [{:error, :error, :badarith}, {:error, :error, :badarg}]
      assert run_js(binary, calls, tmp_dir) == run_beam(binary, calls)
    end

    test "an error that isn't boxed escapes a guard bif", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_guard_escape).
      -export([p/1]).
      p(X) when float(X) > 1 -> big; p(_) -> small.
      """

      binary = compile_erlang(source)
      bodies = Map.new(BeamFile.read(binary).functions, &{&1.name, &1.body})

      assert Enum.any?(
               bodies.p,
               &match?({:gc_bif, :float, {:f, label}, _, [_], _} when label > 0, &1)
             )

      setup_js = ~s/Interpreter.defineNotImplementedErlangFunction("erlang", "float", 1);/

      assert [{:crash, message}] = run_js(binary, [{:p, [2]}], tmp_dir, setup_js: setup_js)
      assert message =~ "is not yet ported"
    end

    test "a call to a function that isn't ported yet crashes", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_not_ported).
      -export([h/1]).
      h(X) -> erlang:process_info(X, status).
      """

      setup_js = ~s/Interpreter.defineNotImplementedErlangFunction("erlang", "process_info", 2);/

      assert [{:crash, message}] =
               run_js(compile_erlang(source), [{:h, ["a"]}], tmp_dir, setup_js: setup_js)

      assert message =~ "is not yet ported"
    end

    @fdiv_source """
    -module(calls_test_fdiv).
    -export([d/2]).
    d(X, Y) -> X / Y.
    """

    @fdiv_calls [
      {:d, [7, 2]},
      {:d, [7.5, 2.5]},
      {:d, [7, 2.0]},
      {:d, [7.0, 2]},
      {:d, [-1, 3]},
      {:d, [Integer.pow(2, 1000), 3]}
    ]

    @fdiv_big_integer_calls [
      {:d, [Integer.pow(2, 120) + Integer.pow(2, 67) + 1, 1]},
      {:d, [Integer.pow(2, 200) + Integer.pow(2, 147) + 1, 1]},
      {:d, [-(Integer.pow(2, 120) + Integer.pow(2, 67) + 1), 1]}
    ]

    if SystemUtils.otp_version() >= 29 do
      test "fconv and fdiv", %{tmp_dir: tmp_dir} do
        assert_keys(compile_erlang(@fdiv_source), [:fconv, {:bif, :fdiv}])

        assert_runs_like_beam(@fdiv_source, @fdiv_calls ++ @fdiv_big_integer_calls, tmp_dir)
      end
    else
      # The client converts integers of 2^64 or more to floats the way Erlang/OTP 29 does, while
      # Erlang/OTP 28 rounds at each 64-bit digit, so those calls are checked against 29's results.
      test "fconv and fdiv", %{tmp_dir: tmp_dir} do
        binary = compile_erlang(@fdiv_source)
        assert_keys(binary, [:fconv, {:bif, :fdiv}])

        assert_runs_like_beam(@fdiv_source, @fdiv_calls, tmp_dir)

        assert run_js(binary, @fdiv_big_integer_calls, tmp_dir) == [
                 {:ok, 1.329_227_995_784_916_2e36},
                 {:ok, 1.606_938_044_258_990_6e60},
                 {:ok, -1.329_227_995_784_916_2e36}
               ]
      end
    end

    test "float ops that raise badarith", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_float_error).
      -export([d/2, h/1]).
      d(X, Y) -> X / Y.
      h(X) -> 1.5 * X + 2.0.
      """

      binary = compile_erlang(source)

      calls = [
        {:d, [:a, 1]},
        {:d, [1, :a]},
        {:d, [1, 0]},
        {:d, [1.0, 0.0]},
        {:d, [Integer.pow(2, 1100), 1]},
        {:d, [1.0e300, 1.0e-300]},
        {:h, [1.5e308]}
      ]

      assert run_beam(binary, calls) == List.duplicate({:error, :error, :badarith}, 7)
      assert run_js(binary, calls, tmp_dir) == run_beam(binary, calls)
    end

    test "fmove between registers and fr registers", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_fmove).
      -export([dfl/2, fl3/1]).
      dfl(X, Y) when is_float(X), is_float(Y) -> X / Y.
      fl3(X) when is_float(X) -> Y = X * 2.0, b(Y), Y - 1.0.
      b(Y) -> Y.
      """

      binary = compile_erlang(source)
      bodies = Map.new(BeamFile.read(binary).functions, &{&1.name, &1.body})

      assert {:fmove, {:x, 0}, {:fr, 0}} in bodies.dfl
      assert {:fmove, {:fr, 0}, {:y, 0}} in bodies.fl3
      assert {:fmove, {:y, 0}, {:fr, 0}} in bodies.fl3

      calls = [{:dfl, [7.0, 2.0]}, {:dfl, [1, 2.0]}, {:fl3, [1.5]}, {:fl3, [2]}]

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "float literals, fmul and fadd", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_fmul).
      -export([h/1]).
      h(X) -> 1.5 * X + 2.0.
      """

      binary = compile_erlang(source)
      assert_keys(binary, [{:bif, :fmul}, {:bif, :fadd}])

      bodies = Map.new(BeamFile.read(binary).functions, &{&1.name, &1.body})
      assert {:fmove, {:float, 1.5}, {:fr, 1}} in bodies.h

      assert_runs_like_beam(source, [{:h, [2]}, {:h, [-0.5]}, {:h, [1.0e300]}], tmp_dir)
    end

    test "fsub and fnegate keep the sign of zero", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_fsub).
      -export([n/2]).
      n(X, Y) -> -(X - Y * 1.0).
      """

      assert_keys(compile_erlang(source), [{:bif, :fsub}, {:bif, :fnegate}])

      calls = [{:n, [5, 3]}, {:n, [0.0, 0.0]}, {:n, [-0.0, 0.0]}, {:n, [1, 1.0]}]

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    # The ports run with frame wrappers, as bundles register them, so their own frames are on the
    # stack as in the browser.
    test "stacktraces leave out the frames of callers that made a tail call", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_tail_frames).
      -export([t/2, b/1]).
      t(Kind, X) ->
          try
              R =
                  case Kind of
                      local -> local(X);
                      external -> external(X);
                      non_tail -> non_tail(X);
                      bif -> bif(X);
                      exit -> exit_direct(X);
                      throw -> throw_direct(X);
                      {apply_last, M, F} -> apl(M, F, X);
                      {erlang_apply, M, F} -> eapl(M, F, [X])
                  end,
              {ok, R}
          catch
              C:Reason:St ->
                  {C, Reason, [{F1, A, L} || {calls_test_tail_frames, F1, A, [_, {line, L}]} <- St]}
          end.
      local(X) ->
          b(X).
      external(X) ->
          calls_test_tail_frames:b(X).
      non_tail(X) ->
          Y = b(X),
          {Y}.
      bif(X) ->
          atom_to_list(X).
      exit_direct(X) ->
          exit(X).
      throw_direct(X) ->
          throw(X).
      apl(M, F, X) ->
          M:F(X).
      eapl(M, F, A) ->
          erlang:apply(M, F, A).
      b(X) ->
          {ok, Y} = X,
          Y.
      """

      binary = compile_erlang(source)
      bodies = Map.new(BeamFile.read(binary).functions, &{&1.name, &1.body})

      assert_keys(binary, [:call_only, :call_ext_only, :apply_last])
      assert {:call_ext_only, 3, {:extfunc, :erlang, :apply, 3}} in bodies.eapl
      assert {:call_ext_only, 1, {:extfunc, :erlang, :atom_to_list, 1}} in bodies.bif

      calls =
        [local: :a, external: :a, non_tail: :a, bif: 1, exit: :a, throw: :a] ++
          for(
            name <- [:apply_last, :erlang_apply],
            {m, f, arg} <- [
              {:calls_test_tail_frames, :b, :a},
              {:erlang, :exit, :a},
              {:erlang, :throw, :a},
              {:erlang, :error, :a},
              {:erlang, :atom_to_list, 1},
              {1, :b, :a}
            ],
            do: {{name, m, f}, arg}
          )

      setup_js = """
      for (const key of ["apply/3", "atom_to_list/1", "error/1", "error/3", "exit/1", "throw/1"]) {
        const [name, arity] = key.split("/");
        Interpreter.defineErlangFunction("erlang", name, Number(arity), Erlang[key]);
      }
      """

      assert_runs_like_beam(source, Enum.map(calls, &{:t, Tuple.to_list(&1)}), tmp_dir,
        stacktraces: true,
        setup_js: setup_js
      )
    end

    test "stacktraces leave out a caller whose tail call through apply raised undef", %{
      tmp_dir: tmp_dir
    } do
      source = """
      -module(calls_test_tail_undef).
      -export([t/3]).
      t(Kind, M, F) ->
          try
              R =
                  case Kind of
                      apply_last -> apl(M, F, a);
                      erlang_apply -> eapl(M, F, [a])
                  end,
              {ok, R}
          catch
              error:undef:St ->
                  [{M1, F1, A, line(Loc)} || {M1, F1, A, Loc} <- St, lists:member(M1, [M, calls_test_tail_undef])]
          end.
      apl(M, F, X) ->
          id(X),
          M:F(X).
      eapl(M, F, A) ->
          id(A),
          erlang:apply(M, F, A).
      id(X) ->
          X.
      line([{line, L} | _]) -> L;
      line([_ | T]) -> line(T);
      line([]) -> none.
      """

      assert_keys(compile_erlang(source), [:apply_last, :call_ext_only])

      setup_js = """
      for (const key of ["apply/3", "error/1", "error/3"]) {
        const [name, arity] = key.split("/");
        Interpreter.defineErlangFunction("erlang", name, Number(arity), Erlang[key]);
      }
      """

      calls = for kind <- [:apply_last, :erlang_apply], do: {:t, [kind, :lists, :nofun]}

      assert_runs_like_beam(source, calls, tmp_dir, stacktraces: true, setup_js: setup_js)
    end

    test "stacktraces leave out a caller whose tail call raised undef", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_direct_undef).
      -export([t/2]).
      t(Kind, M) ->
          try
              R =
                  case Kind of
                      direct -> wm();
                      apply -> wma(M)
                  end,
              {ok, R}
          catch
              error:undef:St ->
                  [{M1, F1, A, line(Loc)} || {M1, F1, A, Loc} <- St, lists:member(M1, [nomod, calls_test_direct_undef])]
          end.
      wm() ->
          R = mid(),
          {R}.
      wma(M) ->
          R = mida(M),
          {R}.
      mid() ->
          nomod:g(a).
      mida(M) ->
          apply(M, g, [a]).
      line([{line, L} | _]) -> L;
      line([_ | T]) -> line(T);
      line([]) -> none.
      """

      binary = compile_erlang(source)
      bodies = Map.new(BeamFile.read(binary).functions, &{&1.name, &1.body})

      assert {:call_ext_only, 1, {:extfunc, :nomod, :g, 1}} in bodies.mid
      assert {:apply_last, 1, 0} in bodies.mida

      setup_js = """
      for (const key of ["apply/3", "error/1", "error/3"]) {
        const [name, arity] = key.split("/");
        Interpreter.defineErlangFunction("erlang", name, Number(arity), Erlang[key]);
      }
      """

      calls = for kind <- [:direct, :apply], do: {:t, [kind, :nomod]}

      assert_runs_like_beam(source, calls, tmp_dir, stacktraces: true, setup_js: setup_js)
    end

    test "a call to a server-only function raises an error naming the caller", %{tmp_dir: tmp_dir} do
      source = """
      -module('Elixir.CallsTest.ServerOnly').
      -export([in_fun/1, in_list/1, middle/1, tail/1]).
      middle(X) -> {'Elixir.Hologram.DB':sql(X)}.
      tail(X) -> 'Elixir.Hologram.DB':'sql!'(X, [1]).
      in_fun(X) -> F = fun(Y) -> 'Elixir.Hologram.DB':sql(X, Y) end, {F([])}.
      in_list(Xs) -> ['Elixir.Hologram.DB':sql(X) || X <- Xs].
      """

      binary = compile_erlang(source)

      calls = [
        {:middle, ["select 1"]},
        {:tail, ["select $1"]},
        {:in_fun, ["select 1"]},
        {:in_list, [["select 1"]]}
      ]

      expected =
        for {caller, function, arity} <- [
              {"middle/1", :sql, 1},
              {"tail/1", :sql!, 2},
              {"in_fun/1", :sql, 2},
              {"in_list/1", :sql, 1}
            ] do
          {:error, :error,
           %UndefinedFunctionError{
             arity: arity,
             function: function,
             message:
               "CallsTest.ServerOnly.#{caller} calls Hologram.DB.#{function}/#{arity}, which runs only on the server, so the browser can't run it. Call it from a command or a job instead, and send the client what it needs through an action.",
             module: DB,
             reason: :"function not exported"
           }}
        end

      assert run_js(binary, calls, tmp_dir) == expected
      assert run_js(binary, calls, tmp_dir, pausable: :all) == expected
    end

    test "a call to a module the client doesn't have raises undef", %{tmp_dir: tmp_dir} do
      source = """
      -module(calls_test_missing_module).
      -export([t/1]).
      t(Kind) ->
          try
              R =
                  case Kind of
                      call_ext -> ext(a, b);
                      call_ext_only -> ext_only(a, b)
                  end,
              {ok, R}
          catch
              error:undef:St ->
                  [{M, F, A, _Loc} | _] = St,
                  {M, F, A, erlang:function_exported(nomod, module_info, 0)}
          end.
      ext(X, Y) ->
          R = nomod:g(X, Y),
          {R}.
      ext_only(X, Y) ->
          nomod:g(X, Y).
      """

      binary = compile_erlang(source)
      bodies = Map.new(BeamFile.read(binary).functions, &{&1.name, &1.body})

      assert {:call_ext, 2, {:extfunc, :nomod, :g, 2}} in bodies.ext
      assert {:call_ext_only, 2, {:extfunc, :nomod, :g, 2}} in bodies.ext_only

      setup_js = """
      for (const key of ["error/1", "error/3", "function_exported/3"]) {
        const [name, arity] = key.split("/");
        Interpreter.defineErlangFunction("erlang", name, Number(arity), Erlang[key]);
      }
      """

      calls = for kind <- [:call_ext, :call_ext_only], do: {:t, [kind]}

      assert_runs_like_beam(source, calls, tmp_dir, setup_js: setup_js)
    end
  end
end
