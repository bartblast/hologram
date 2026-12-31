defmodule Hologram.Compiler.Bytecode.Instructions.FunsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.Bytecode.Instructions.Calls
  alias Hologram.Compiler.Bytecode.Instructions.Collections
  alias Hologram.Compiler.Bytecode.Instructions.Exceptions
  alias Hologram.Compiler.Bytecode.Instructions.Funs
  alias Hologram.Compiler.Bytecode.Instructions.Moves

  @families [Moves, Calls, Funs]

  # lists:foldr/3 written by hand, for the tests of a hand-written function that calls a compiled fun.
  @foldr_port_js """
  Interpreter.defineErlangFunction("lists", "foldr", 3, (fun, initialAcc, list) =>
    Type.listToArray(list).reduceRight(
      (acc, elem) => Interpreter.callAnonymousFunctionSync(fun, [elem, acc]),
      initialAcc,
    ),
  );
  """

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

  # f/1 with the given body, and g/3, which returns its first arg. Without a location it's compiled
  # with client stacktraces off, which leaves only the instructions' own JS.
  defp compile(body, location \\ nil) do
    :m
    |> beam_file([function(:f, 1, 2, body, location), function(:g, 3, 4, [:return])])
    |> Bytecode.compile(@families, stacktraces?: location != nil)
  end

  # The same with f/1 compiled in pausable mode.
  defp compile_pausable(body, location \\ nil) do
    :m
    |> beam_file([function(:f, 1, 2, body, location), function(:g, 3, 4, [:return])])
    |> Bytecode.compile([Collections, Exceptions | @families],
      pausable_mfas: MapSet.new([{:m, :f, 1}]),
      stacktraces?: location != nil
    )
  end

  # The lines of the JS that register a lambda.
  defp registrations(js) do
    js
    |> String.split("\n")
    |> Enum.filter(&(&1 =~ ~r/^const l\d+ = Interpreter\.defineCompiledLambda\(/))
  end

  defp assert_keys(binary, keys) do
    used = instruction_keys(binary)
    assert Enum.all?(keys, &(&1 in used)), "#{inspect(keys)} not all in #{inspect(used)}"
  end

  describe "encoding" do
    test "make_fun3 with no env" do
      body = [{:make_fun3, {:m, :g, 3}, 0, 123, {:x, 0}, {:list, []}}, :return]

      assert compile(body, {~c"m.erl", 3}) =~
               ~s/const m = "m";\n/ <>
                 ~s/const f0 = Interpreter.defineErlangFunction(m, "f", 1, (x0) => {\n/ <>
                 ~s/return Type.compiledFunctionOf(l0, []);\n});\n/
    end

    test "make_fun3 with env from x and y registers and a constant" do
      body = [
        {:make_fun3, {:m, :g, 3}, 2, 456, {:y, 0}, {:list, [{:x, 1}, {:y, 2}, {:atom, :a}]}},
        :return
      ]

      assert compile(body) =~
               ~s/(x0) => {\nlet x1, y0, y2;\n/ <>
                 ~s/y0 = Type.compiledFunctionOf(l0, [x1, y2, c0]);\n/
    end

    test "make_fun3 of a lambda whose name needs escaping" do
      js =
        :m
        |> beam_file([
          function(:f, 0, 2, [
            {:make_fun3, {:m, :"-f/0-fun-0-", 1}, 0, 7, {:x, 0}, {:list, []}},
            :return
          ]),
          function(:"-f/0-fun-0-", 1, 4, [:return])
        ])
        |> Bytecode.compile(@families)

      assert js =~ ~s/\nreturn Type.compiledFunctionOf(l0, []);\n/

      assert registrations(js) == [
               ~s/const l0 = Interpreter.defineCompiledLambda(m, "-f\/0-fun-0-", 1, 0, 7, f1);/
             ]
    end

    # erlang:is_builtin/3 holds for erts_debug:copy_shared/2, so it has no JS name.
    test "make_fun3 of a function the BEAM implements in C reads the module proxy at call time" do
      js =
        :erts_debug
        |> beam_file([
          function(:f, 0, 2, [
            {:make_fun3, {:erts_debug, :copy_shared, 2}, 0, 7, {:x, 0}, {:list, []}},
            :return
          ]),
          function(:copy_shared, 2, 4, [:return])
        ])
        |> Bytecode.compile(@families)

      assert js =~
               ~s/\nreturn Type.compiledFunctionOf(l0, []);\n/

      assert registrations(js) == [
               ~s/const l0 = Interpreter.defineCompiledLambda(m, "copy_shared", 2, 0, 7, / <>
                 ~s/(...args) => Erlang_Erts_Debug["copy_shared\/2"](...args));/
             ]
    end

    test "make_fun3 of a hand port that waits for a promise gives the lambda an entry block" do
      body = [{:make_fun3, {:m, :port, 1}, 0, 7, {:x, 0}, {:list, []}}, :return]

      js =
        :m
        |> beam_file([function(:f, 1, 2, body), function(:port, 1, 4, [:return])])
        |> Bytecode.compile(@families,
          skip: MapSet.new([{:port, 1}]),
          waiting_ports: MapSet.new([{:m, :port, 1}])
        )

      assert registrations(js) == [
               ~s/const l0 = Interpreter.defineCompiledLambda(m, "port", 1, 0, 7, / <>
                 ~s/Object.assign((...args) => Erlang_M["port\/1"](...args), / <>
                 ~s/{entry: () => Erlang_M["port\/1"].entry}));/
             ]
    end

    test "make_fun3 registers its lambda, with the env counted in the arity" do
      body = [{:make_fun3, {:m, :g, 3}, 2, 456, {:x, 0}, {:list, [{:x, 0}]}}, :return]
      js = compile(body)

      assert registrations(js) == [
               ~s/const l0 = Interpreter.defineCompiledLambda(m, "g", 3, 2, 456, f1);/
             ]
    end

    test "make_fun3 of one lambda in two functions registers it once" do
      make_fun = {:make_fun3, {:m, :g, 3}, 0, 123, {:x, 0}, {:list, []}}

      js =
        :m
        |> beam_file([
          function(:f, 0, 2, [make_fun, make_fun, :return]),
          function(:h, 0, 4, [make_fun, :return]),
          function(:g, 3, 6, [:return])
        ])
        |> Bytecode.compile(@families)

      assert registrations(js) == [
               ~s/const l0 = Interpreter.defineCompiledLambda(m, "g", 3, 0, 123, f2);/
             ]
    end

    test "make_fun3 passes the module's MD5 as the new uniq, interned once" do
      md5 = Base.decode16!("00112233445566778899AABBCCDDEEFF")

      body = [
        {:make_fun3, {:m, :g, 3}, 0, 123, {:x, 0}, {:list, [{:atom, :a}]}},
        {:make_fun3, {:m, :g, 3}, 0, 123, {:x, 0}, {:list, [{:atom, :a}]}},
        :return
      ]

      beam_file = beam_file(:m, [function(:f, 1, 2, body), function(:g, 3, 4, [:return])])
      js = Bytecode.compile(%{beam_file | md5: md5}, @families)

      assert js =~
               ~s/const c0 = Bitstring.fromHex("00112233445566778899aabbccddeeff", 0), / <>
                 ~s/c1 = Type.atom("a");\n/

      assert js =~
               ~s/\nx0 = Type.compiledFunctionOf(l0, [c1]);\n/ <>
                 ~s/return Type.compiledFunctionOf(l0, [c1]);\n/

      assert registrations(js) == [
               ~s/const l0 = Interpreter.defineCompiledLambda(m, "g", 3, 0, 123, f1, c0);/
             ]
    end

    test "make_fun3 of a lambda with an MD5 of its own passes that one as the new uniq" do
      body = [
        {:make_fun3, {:m, :g, 3}, 0, 123, {:x, 0}, {:list, [{:atom, :a}]}},
        {:make_fun3, {:m, :h, 3}, 0, 456, {:x, 0}, {:list, [{:atom, :a}]}},
        :return
      ]

      functions = [
        function(:f, 1, 2, body),
        function(:g, 3, 4, [:return]),
        function(:h, 3, 6, [:return])
      ]

      js =
        Bytecode.compile(
          %{
            beam_file(:m, functions)
            | md5: Base.decode16!("00112233445566778899AABBCCDDEEFF"),
              lambda_md5s: %{{:h, 3} => Base.decode16!("FFEEDDCCBBAA99887766554433221100")}
          },
          @families
        )

      assert js =~ ~s/c0 = Bitstring.fromHex("00112233445566778899aabbccddeeff", 0)/
      assert js =~ ~s/c2 = Bitstring.fromHex("ffeeddccbbaa99887766554433221100", 0)/

      assert registrations(js) == [
               ~s/const l0 = Interpreter.defineCompiledLambda(m, "g", 3, 0, 123, f1, c0);/,
               ~s/const l1 = Interpreter.defineCompiledLambda(m, "h", 3, 0, 456, f2, c2);/
             ]
    end

    test "call_fun takes the fun from the register after the args" do
      assert compile([{:call_fun, 2}, :return]) =~
               ~s/(x0) => {\nlet x1, x2;\nreturn Interpreter.callFun(x2, [x0, x1]);\n/
    end

    test "call_fun of arity 0 records x0" do
      js =
        :m
        |> beam_file([function(:f, 0, 2, [{:call_fun, 0}, :return])])
        |> Bytecode.compile(@families, stacktraces?: false)

      assert js =~ ~s/"f", 0, () => {\nlet x0;\nreturn Interpreter.callFun(x0, []);\n/
    end

    test "call_fun2 with each tag kind" do
      for tag <- [{:atom, :safe}, {:atom, :unsafe}, {:f, 4}] do
        body = [{:call_fun2, tag, 1, {:tr, {:x, 1}, {:t_fun, 1, :any, :any}}}, :return]

        assert compile(body) =~
                 ~s/(x0) => {\nlet x1;\nreturn Interpreter.callFun(x1, [x0]);\n/
      end
    end

    test "call_fun2 with the fun in a y register" do
      assert compile([{:call_fun2, {:atom, :safe}, 1, {:y, 0}}, :return]) =~
               ~s/\nreturn Interpreter.callFun(y0, [x0]);\n/
    end

    test "a fun call writes the location first when it is set" do
      body = [{:call_fun, 1}, {:call_fun2, {:atom, :safe}, 1, {:x, 1}}, :return]

      assert compile(body, {~c"m.erl", 8}) =~
               ~s/\nInterpreter.setFrameLocation("m.erl", 8);\n/ <>
                 ~s/x0 = Interpreter.callFun(x1, [x0]);\n/ <>
                 ~s/Interpreter.setFrameLocation("m.erl", 8, 1);\n/ <>
                 ~s/x0 = Interpreter.callFun(x1, [x0]);\n/
    end

    test "a tail fun call becomes callFunLast, which the location is written before" do
      body = [{:call_fun, 1}, {:deallocate, 0}, :return]

      assert compile(body, {~c"m.erl", 8}) =~
               ~s/(x0) => {\nlet x1;\nInterpreter.setFrameLocation("m.erl", 8);\n/ <>
                 ~s/return Interpreter.callFunLast(x1, [x0]);\n}/
    end

    test "a tail call_fun2 becomes callFunLast" do
      body = [{:call_fun2, {:atom, :safe}, 1, {:y, 0}}, {:deallocate, 1}, :return]

      assert compile(body) =~ ~s/\nreturn Interpreter.callFunLast(y0, [x0]);\n}/
    end

    test "a fun call with a label before its return stays a call" do
      js = compile([{:call_fun, 1}, {:deallocate, 0}, {:label, 3}, :return])

      assert js =~ ~s/\nx0 = Interpreter.callFun(x1, [x0]);\ncase 3:\nreturn x0;\n/
      refute js =~ "callFunLast"
    end
  end

  describe "waiting mode" do
    test "a fun call awaits the fun's waiting version" do
      for instruction <- [{:call_fun, 1}, {:call_fun2, {:atom, :safe}, 1, {:x, 1}}] do
        js =
          :m
          |> beam_file([function(:f, 1, 2, [instruction, :return], {~c"m.erl", 8})])
          |> Bytecode.compile(@families, async_mfas: MapSet.new([{:m, :f, 1}]))

        assert js =~
                 ~s/async (x0) => {\nlet x1;\nInterpreter.setFrameLocation("m.erl", 8);\n/ <>
                   ~s/x0 = (await Interpreter.asyncCallAnonymousFunction(x1, [x0]));\nreturn x0;\n/
      end
    end

    test "a tail fun call awaits asyncCallFunLast" do
      for body <- [
            [{:call_fun, 1}, {:deallocate, 0}, :return],
            [{:call_fun2, {:atom, :safe}, 1, {:x, 1}}, {:deallocate, 0}, :return]
          ] do
        js =
          :m
          |> beam_file([function(:f, 1, 2, body)])
          |> Bytecode.compile(@families,
            async_mfas: MapSet.new([{:m, :f, 1}]),
            stacktraces?: false
          )

        assert js =~
                 ~s/async (x0) => {\nlet x1;\nreturn (await Interpreter.asyncCallFunLast(x1, [x0]));\n}/
      end
    end

    test "make_fun3 in a copy carries the lambda's copy" do
      body = [{:make_fun3, {:m, :g, 3}, 0, 123, {:x, 0}, {:list, []}}, :return]
      mfas = MapSet.new([{:m, :f, 1}, {:m, :g, 3}])

      js =
        :m
        |> beam_file([function(:f, 1, 2, body), function(:g, 3, 4, [:return])])
        |> Bytecode.compile(@families, copy_mfas: mfas)

      assert js =~
               ~s/const f0 = Interpreter.defineErlangFunction(m, "f", 1, (x0) => {\n/ <>
                 ~s/return Type.compiledFunctionOf(l0, []);\n/

      assert js =~
               ~s/const w0 = Interpreter.defineErlangFunctionCopy(m, "f", 1, async (x0) => {\n/ <>
                 ~s/return Type.compiledFunctionOf(l0, [], w1);\n/

      assert registrations(js) == [
               ~s/const l0 = Interpreter.defineCompiledLambda(m, "g", 3, 0, 123, f1);/
             ]
    end

    test "make_fun3 in a copy with an env passes the lambda's copy after it" do
      body = [
        {:make_fun3, {:m, :g, 3}, 0, 123, {:x, 0}, {:list, [{:x, 0}, {:atom, :a}]}},
        :return
      ]

      js =
        :m
        |> beam_file([function(:f, 1, 2, body), function(:g, 3, 4, [:return])])
        |> Bytecode.compile(@families, copy_mfas: MapSet.new([{:m, :f, 1}, {:m, :g, 3}]))

      assert js =~ ~s/ (x0) => {\nreturn Type.compiledFunctionOf(l0, [x0, c0]);\n/
      assert js =~ ~s/async (x0) => {\nreturn Type.compiledFunctionOf(l0, [x0, c0], w1);\n/
    end

    test "make_fun3 in a function of the async set carries the lambda's copy" do
      body = [{:make_fun3, {:m, :g, 3}, 0, 123, {:x, 0}, {:list, []}}, :return]

      js =
        :m
        |> beam_file([function(:f, 1, 2, body), function(:g, 3, 4, [:return])])
        |> Bytecode.compile(@families,
          async_mfas: MapSet.new([{:m, :f, 1}]),
          copy_mfas: MapSet.new([{:m, :g, 3}])
        )

      assert js =~
               ~s/async (x0) => {\nreturn Type.compiledFunctionOf(l0, [], w1);\n/
    end

    test "make_fun3 in waiting code carries no waiting lambda for a lambda without a copy" do
      body = [{:make_fun3, {:m, :g, 3}, 0, 123, {:x, 0}, {:list, []}}, :return]

      js =
        :m
        |> beam_file([function(:f, 1, 2, body), function(:g, 3, 4, [:return])])
        |> Bytecode.compile(@families, async_mfas: MapSet.new([{:m, :f, 1}]))

      assert js =~ ~s/return Type.compiledFunctionOf(l0, []);\n/
    end

    test "make_fun3 in waiting code looks up the waiting version of a left-out lambda function" do
      body = [{:make_fun3, {:m, :g, 3}, 0, 123, {:x, 0}, {:list, []}}, :return]

      js =
        :m
        |> beam_file([function(:f, 1, 2, body), function(:g, 3, 4, [:return])])
        |> Bytecode.compile(@families,
          skip: MapSet.new(g: 3),
          copy_mfas: MapSet.new([{:m, :f, 1}, {:m, :g, 3}])
        )

      assert js =~
               ~s/(x0) => {\nreturn Type.compiledFunctionOf(l0, []);\n/

      assert js =~
               ~s/async (x0) => {\nreturn Type.compiledFunctionOf(l0, [], / <>
                 ~s/(...args) => Interpreter.waitingFunction(Erlang_M, "g", 3)(...args));\n/
    end

    test "fun calls record the same calls as in plain mode" do
      beam_file = beam_file(:m, [function(:f, 1, 2, [:return])])
      module_context = Context.new(beam_file, MapSet.new([{:m, :f, 1}]))
      [f] = beam_file.functions

      for instruction <- [
            {:call_fun, 1},
            {:call_fun_last, 1},
            {:call_fun2, {:atom, :safe}, 1, {:x, 1}},
            {:call_fun2_last, {:atom, :safe}, 1, {:x, 1}}
          ] do
        {_plain_js, plain} = Funs.encode(instruction, Context.for_function(module_context, f))

        {_waiting_js, waiting} =
          Funs.encode(instruction, Context.for_function(module_context, f, :waiting))

        assert waiting.calls == plain.calls
      end
    end
  end

  describe "pausable mode" do
    test "a fun call ends the block and goes on at the resume label" do
      for instruction <- [{:call_fun, 1}, {:call_fun2, {:atom, :safe}, 1, {:x, 1}}] do
        body = [
          {:allocate, 2, 2},
          {:move, {:x, 0}, {:y, 0}},
          {:move, {:x, 0}, {:y, 1}},
          instruction,
          {:move, {:y, 1}, {:x, 0}},
          {:deallocate, 2},
          :return
        ]

        assert compile_pausable(body, {~c"m.erl", 8}) =~
                 normalize_newlines("""
                 y1 = x0;
                 Interpreter.setFrameLocation("m.erl", 8, 3);
                 S.push(y0, y1, p, 3); return $.callFun(x1, [x0]);
                 case 3:
                 y1 = S.pop();
                 y0 = S.pop();
                 x0 = y1;
                 X[0] = x0; return S.pop();
                 """)
      end
    end

    test "make_fun3 carries no waiting lambda" do
      body = [{:make_fun3, {:m, :g, 3}, 0, 123, {:x, 0}, {:list, [{:x, 0}]}}, :return]
      js = compile_pausable(body)

      assert js =~ ~s/\nx0 = Type.compiledFunctionOf(l0, [x0]);\nX[0] = x0; return S.pop();\n/

      assert registrations(js) == [
               ~s/const l0 = Interpreter.defineCompiledLambda(m, "g", 3, 0, 123, f1);/
             ]
    end

    test "a fun call with nothing to save pushes only the function and the resume label" do
      assert compile_pausable([{:call_fun, 1}, :return]) =~
               normalize_newlines("""
               let x0 = X[0], x1;
               body: for (;;) {
               switch (label) {
               case 2:
               S.push(p, 3); return $.callFun(x1, [x0]);
               case 3:
               X[0] = x0; return S.pop();
               """)
    end

    test "a fun call with the fun in a y register" do
      body = [
        {:allocate, 1, 1},
        {:move, {:x, 0}, {:y, 0}},
        {:call_fun2, {:atom, :safe}, 1, {:y, 0}},
        {:deallocate, 1},
        {:move, {:atom, :a}, {:x, 0}},
        :return
      ]

      assert compile_pausable(body) =~
               normalize_newlines("""
               S.push(y0, p, 3); return $.callFun(y0, [x0]);
               case 3:
               y0 = S.pop();
               """)
    end

    test "a tail fun call pushes nothing and leaves the function in one block" do
      for instruction <- [{:call_fun, 1}, {:call_fun2, {:atom, :safe}, 1, {:x, 1}}] do
        js = compile_pausable([instruction, {:deallocate, 0}, :return], {~c"m.erl", 8})

        assert js =~
                 normalize_newlines("""
                 Interpreter.setFrameLocation("m.erl", 8);
                 return $.callFunLast(x1, [x0]);
                 });
                 """)

        refute js =~ "label"
        refute js =~ "S.push"
      end
    end

    test "a fun call in a function with a try pushes nothing before a plain call" do
      body = [
        {:allocate, 2, 2},
        {:move, {:x, 0}, {:y, 0}},
        {:try, {:y, 1}, {:f, 7}},
        {:call_fun, 1},
        {:try_end, {:y, 1}},
        {:deallocate, 2},
        :return,
        {:label, 7},
        {:try_case, {:y, 1}},
        {:deallocate, 2},
        :return
      ]

      assert compile_pausable(body, {~c"m.erl", 8}) =~
               normalize_newlines("""
               Interpreter.setFrameLocation("m.erl", 8, 3);
               { const next = $.funEntry(x1, [x0]); if (next !== null) { S.push(handler, y0, y1, p, 8); return next; } }
               x0 = Interpreter.callFun(x1, [x0]);
               {label = 9; continue body;}
               case 8:
               y1 = S.pop();
               y0 = S.pop();
               handler = S.pop();
               if (thrown !== undefined) throw thrown;
               case 9:
               """)
    end

    test "a fun call reached with different frame sizes raises" do
      body = [
        {:test, :is_atom, {:f, 7}, [{:x, 0}]},
        {:allocate, 1, 1},
        {:label, 7},
        {:call_fun, 1},
        :return
      ]

      assert_raise ArgumentError,
                   "the fun call in :m.f/1 is reached with different frame sizes",
                   fn -> compile_pausable(body) end
    end

    test "fun calls record the same calls as in plain mode" do
      beam_file = beam_file(:m, [function(:f, 1, 2, [:return])])
      module_context = Context.new(beam_file, MapSet.new())
      [f] = beam_file.functions

      for instruction <- [
            {:call_fun, 1},
            {:call_fun_last, 1},
            {:call_fun2, {:atom, :safe}, 1, {:x, 1}},
            {:call_fun2_last, {:atom, :safe}, 1, {:x, 1}}
          ] do
        {_plain_js, plain} = Funs.encode(instruction, Context.for_function(module_context, f))

        {_pausable_js, pausable} =
          Funs.encode(instruction, Context.for_function(module_context, f, :pausable))

        assert pausable.calls == plain.calls
      end
    end
  end

  describe "running pausable functions" do
    @describetag :tmp_dir

    test "body recursion through a fun 100,000 deep", %{tmp_dir: tmp_dir} do
      source = """
      -module(funs_test_pausable_deep).
      -export([named/1, passed/1]).
      named(N) -> call(sum(), N).
      passed(N) -> sum(fun sum/2, N).
      sum() -> fun Sum(0) -> 0; Sum(M) -> M + Sum(M - 1) end.
      sum(_F, 0) -> 0;
      sum(F, N) -> N + F(F, N - 1).
      call(F, X) -> F(X).
      """

      calls = [{:named, [100_000]}, {:passed, [100_000]}]

      # Plain functions run out of the JS stack here, so only the pausable ones run.
      assert run_js(compile_erlang(source), calls, tmp_dir, pausable: :all) ==
               List.duplicate({:ok, 5_000_050_000}, 2)
    end

    test "tail calls through a fun 100,000 long", %{tmp_dir: tmp_dir} do
      source = """
      -module(funs_test_pausable_tail).
      -export([loop/1]).
      loop(N) -> step(fun step/2, N).
      step(_F, 0) -> done;
      step(F, N) -> id(N), F(F, N - 1).
      id(X) -> X.
      """

      binary = compile_erlang(source)
      step = Enum.find(BeamFile.read(binary).functions, &(&1.name == :step))
      assert [{:call_fun, 2}, {:deallocate, _size}, :return] = Enum.take(step.body, -3)

      assert run_js(binary, [{:loop, [100_000]}], tmp_dir, pausable: :all) == [{:ok, :done}]
    end

    # A plain fun goes on past the code that pops the y registers, a pausable one through it.
    test "closures and captures, pausable and plain, keep the y registers", %{tmp_dir: tmp_dir} do
      source = """
      -module(funs_test_pausable_regs).
      -export([closure/3, capture/3, plain/3, nested/3]).
      closure(X, Y, Z) -> twice(fun(A) -> {id(X), A, Y} end, Z).
      capture(M, F, Z) -> twice(fun M:F/1, Z).
      plain(X, Y, Z) -> twice(plain_fun(X, Y), Z).
      nested(X, Y, Z) -> F = nest(X), G = F(Y), {G(Z), X, Y, Z}.
      nest(X) -> fun(A) -> fun(B) -> {X, A, id(B)} end end.
      plain_fun(X, Y) -> fun(A) -> {plain, X, Y, A} end.
      twice(F, X) -> A = F(X), B = F({A, X}), C = id(B), {A, B, C, X}.
      id(X) -> X.
      """

      binary = compile_erlang(source)
      functions = BeamFile.read(binary).functions

      calls = [
        {:closure, [1, 2, 3]},
        {:capture, [:erlang, :tuple_size, {1}]},
        {:plain, [1, 2, 3]},
        {:nested, [1, 2, 3]}
      ]

      pausable =
        for %{name: name, arity: arity} <- functions,
            not match?("-plain_fun" <> _rest, Atom.to_string(name)),
            do: {:funs_test_pausable_regs, name, arity}

      assert length(pausable) == length(functions) - 1

      assert run_js(binary, calls, tmp_dir, pausable: pausable) == run_beam(binary, calls)
      assert run_js(binary, calls, tmp_dir, pausable: :all) == run_beam(binary, calls)
    end

    test "calls of an erlang:apply fun enter the function it calls", %{tmp_dir: tmp_dir} do
      source = """
      -module(funs_test_pausable_apply).
      -export([body/2, tail/2, body/3, tail/3, id/1]).
      body(M, X) -> F = fun M:apply/2, {F(fun id/1, [X])}.
      tail(M, X) -> F = fun M:apply/2, F(fun id/1, [X]).
      body(M, N, X) -> F = fun M:apply/3, {F(N, id, [X])}.
      tail(M, N, X) -> F = fun M:apply/3, F(N, id, [X]).
      id(X) -> X.
      """

      binary = compile_erlang(source)

      calls = [
        {:body, [:erlang, 1]},
        {:tail, [:erlang, 1]},
        {:body, [:erlang, :funs_test_pausable_apply, 1]},
        {:tail, [:erlang, :funs_test_pausable_apply, 1]}
      ]

      assert run_js(binary, calls, tmp_dir, pausable: :all) ==
               [{:ok, {1}}, {:ok, 1}, {:ok, {1}}, {:ok, 1}]
    end

    test "bad fun calls raise as in plain code", %{tmp_dir: tmp_dir} do
      source = """
      -module(funs_test_pausable_bad).
      -export([body/2, tail/2, body_arity/1, tail_arity/1, body_undef/2, tail_undef/2]).
      body(F, X) -> {F(X)}.
      tail(F, X) -> F(X).
      body_arity(X) -> body(two(), X).
      tail_arity(X) -> tail(two(), X).
      body_undef(M, X) -> body(fun M:nofun/1, X).
      tail_undef(M, X) -> tail(fun M:nofun/1, X).
      two() -> fun(A, B) -> {A, B} end.
      """

      binary = compile_erlang(source)

      calls = [
        {:body, [:foo, 1]},
        {:tail, [:foo, 1]},
        {:body_arity, [1]},
        {:tail_arity, [1]},
        {:body_undef, [:funs_test_pausable_bad, 1]},
        {:tail_undef, [:funs_test_pausable_bad, 1]}
      ]

      assert [
               {:error, :error, {:badfun, :foo}},
               {:error, :error, {:badfun, :foo}},
               {:error, :error, {:badarity, {{:js_term, :anonymous_function, _body}, [1]}}},
               {:error, :error, {:badarity, {{:js_term, :anonymous_function, _tail}, [1]}}},
               {:error, :error, :undef},
               {:error, :error, :undef}
             ] = run_js(binary, calls, tmp_dir, pausable: :all)
    end

    test "stacktraces leave out callers that made a tail call to a fun", %{tmp_dir: tmp_dir} do
      source = """
      -module(funs_test_pausable_frames).
      -export([f/1]).
      f(Via) ->
          R = via(Via, fun g/1),
          {R}.
      via(tail, F) ->
          F(1);
      via(body, F) ->
          R = F(1),
          {R}.
      g(_) ->
          [bytecode_runner_js:frames()].
      """

      binary = compile_erlang(source)
      calls = [{:f, [:tail]}, {:f, [:body]}]
      module = :funs_test_pausable_frames

      # With a plain g/1, the fun calls are plain ones.
      for pausable <- [:all, [{module, :f, 1}, {module, :via, 2}]] do
        assert run_js(binary, calls, tmp_dir,
                 stacktraces: true,
                 setup_js: frames_js(module),
                 pausable: pausable
               ) ==
                 [{:ok, {[[g: 12, f: 4]]}}, {:ok, {{[[g: 12, via: 9, f: 4]]}}}]
      end
    end
  end

  describe "running" do
    @moduletag :tmp_dir

    test "call_fun", %{tmp_dir: tmp_dir} do
      # Funs can't be call args, so run/1 passes call/2 a fun from inc/0. Both are exported, so
      # the compiler knows nothing about the fun call/2 gets.
      source = """
      -module(funs_test_call_fun).
      -export([run/1, call/2, inc/0]).
      run(X) -> call(inc(), X).
      call(F, X) -> F(X).
      inc() -> fun(X) -> X + 1 end.
      """

      assert_keys(compile_erlang(source), [:make_fun3, :call_fun])

      assert_runs_like_beam(source, [{:run, [1]}, {:run, [1.5]}], tmp_dir)
    end

    test "call_fun2 with a safe tag, on a local fun and a literal external fun",
         %{tmp_dir: tmp_dir} do
      source = """
      -module(funs_test_safe).
      -export([s/2]).
      s(X, L) -> F = case X of 1 -> fun(A) -> A end; _ -> fun lists:flatten/1 end, F(L).
      """

      binary = compile_erlang(source)
      bodies = Map.new(BeamFile.read(binary).functions, &{&1.name, &1.body})
      assert Enum.any?(bodies.s, &match?({:call_fun2, {:atom, :safe}, 1, _fun}, &1))
      assert {:move, {:literal, &:lists.flatten/1}, {:x, 0}} in bodies.s

      {:lists, lists_binary, _file} = :code.get_object_code(:lists)

      assert_runs_like_beam(source, [{:s, [1, [1, [2]]]}, {:s, [2, [1, [2]]]}], tmp_dir,
        other_modules: [lists_binary]
      )
    end

    test "call_fun2 with a label tag", %{tmp_dir: tmp_dir} do
      source = """
      -module(funs_test_label).
      -export([t/2]).
      t(L, X) -> F = fun(Y) -> {L, Y} end, G = id(F), {F(X), G(X)}.
      id(X) -> X.
      """

      binary = compile_erlang(source)
      bodies = Map.new(BeamFile.read(binary).functions, &{&1.name, &1.body})
      assert Enum.any?(bodies.t, &match?({:call_fun2, {:f, _label}, 1, _fun}, &1))

      assert_runs_like_beam(source, [{:t, [:l, :x]}], tmp_dir)
    end

    test "closures, a nested closure, a local function and a named recursive fun",
         %{tmp_dir: tmp_dir} do
      source = """
      -module(funs_test_closures).
      -export([one/2, several/4, nested/3, local/1, fact/1]).
      one(X, Y) -> call(fun(A) -> {X, A} end, Y).
      several(X, Y, Z, W) -> call(fun(A) -> {X, Y, Z, A} end, W).
      nested(X, Y, Z) -> call(call(fun(A) -> fun(B) -> {X, A, B} end end, Y), Z).
      local(X) -> call(fun h/1, X).
      fact(N) -> call(fact(), N).
      call(F, X) -> F(X).
      h(X) -> {h, X}.
      fact() -> fun Fact(0) -> 1; Fact(N) -> N * Fact(N - 1) end.
      """

      binary = compile_erlang(source)
      assert_keys(binary, [:make_fun3, :call_fun])

      bodies = Map.new(BeamFile.read(binary).functions, &{&1.name, &1.body})

      assert Enum.any?(
               bodies.local,
               &match?({:make_fun3, {:funs_test_closures, :h, 1}, _, _, _, {:list, []}}, &1)
             )

      calls = [
        {:one, [:x, :y]},
        {:several, [1, 2.5, "z", :w]},
        {:nested, [:x, :y, :z]},
        {:local, [:a]},
        {:fact, [5]},
        {:fact, [30]}
      ]

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "a copy waits for a callback through a local recursive helper and a lambda",
         %{tmp_dir: tmp_dir} do
      source = """
      -module(funs_test_copy).
      -export([each/2, twice/2]).
      each(_F, []) -> [];
      each(F, [H | T]) -> [F(H) | each(F, T)].
      twice(F, X) -> G = fun(Y) -> {F(F(Y))} end, call(G, X).
      call(G, X) -> G(X).
      """

      binary = compile_erlang(source)
      assert_keys(binary, [:make_fun3, :call_fun, :call])

      copy_mfas =
        MapSet.new(BeamFile.read(binary).functions, &{:funs_test_copy, &1.name, &1.arity})

      # A callback whose waiting version waits, so it returns a promise.
      callback_js =
        ~s/Type.compiledFunction(Type.atom("cb"), "cb", 1, 0, 0, [], (x) => x, null, null, / <>
          ~s/async (x) => Type.tuple([x]))/

      calls = [
        {:each@async, [{:js, callback_js}, [1, 2]]},
        {:twice@async, [{:js, callback_js}, 3]},
        {:each, [{:js, callback_js}, [4]]}
      ]

      assert run_js(binary, calls, tmp_dir, copy_mfas: copy_mfas) == [
               {:ok, [{1}, {2}]},
               {:ok, {{{3}}}},
               {:ok, [4]}
             ]
    end

    test "a compiled fun passed to a hand-written function", %{tmp_dir: tmp_dir} do
      source = """
      -module(funs_test_lists).
      -export([fold/2]).
      fold(K, L) -> lists:foldr(fun(X, Acc) -> [{K, X} | Acc] end, [], L).
      """

      assert_keys(compile_erlang(source), [:make_fun3])

      assert_runs_like_beam(source, [{:fold, [:k, [1, 2, 3]]}], tmp_dir, setup_js: @foldr_port_js)
    end

    test "an error of a compiled fun goes through the hand-written function that called it",
         %{tmp_dir: tmp_dir} do
      source = """
      -module(funs_test_lists_raise).
      -export([caught/1, uncaught/1]).
      caught(L) -> K = {k, L}, R = try map(L) catch C:E -> {C, E} end, {K, R, map([1])}.
      uncaught(L) -> [map(L)].
      map(L) -> lists:foldr(fun(X, Acc) -> [check(X) | Acc] end, [], L).
      check(X) when X > 2 -> throw({big, X});
      check(0) -> erlang:error(zero);
      check(X) -> X * 2.
      """

      calls = [
        {:caught, [[1, 2]]},
        {:caught, [[1, 2, 3, 4]]},
        {:caught, [[1, 0]]},
        {:uncaught, [[1, 3]]},
        {:uncaught, [[0]]}
      ]

      assert_runs_like_beam(source, calls, tmp_dir, setup_js: @foldr_port_js)
    end

    test "a hand-written function called in a compiled fun that another one called",
         %{tmp_dir: tmp_dir} do
      source = """
      -module(funs_test_lists_nested).
      -export([f/2]).
      f(K, Ls) ->
          lists:foldr(fun(L, Acc) -> [{K, pairs(L)} | Acc] end, [], Ls).
      pairs(L) -> lists:foldr(fun(X, Acc) -> [{L, pair(X)} | Acc] end, [], L).
      pair(X) -> {X, X}.
      """

      assert_runs_like_beam(source, [{:f, [:k, [[1, 2], [], [3]]]}], tmp_dir,
        setup_js: @foldr_port_js
      )
    end

    test "a compiled fun that a hand-written function calls runs in the caller's process",
         %{tmp_dir: tmp_dir} do
      source = """
      -module(funs_test_lists_process).
      -export([self/1, dictionary/1]).
      self(L) -> Self = self(), lists:foldr(fun(X, Acc) -> [{X, self() =:= Self} | Acc] end, [], L).
      dictionary(L) ->
          put(sum, 10),
          Olds = lists:foldr(fun(X, Acc) -> [put(sum, get(sum) + X) | Acc] end, [], L),
          {Olds, get(sum)}.
      """

      assert_runs_like_beam(source, [{:self, [[1, 2]]}, {:dictionary, [[1, 2, 3]]}], tmp_dir,
        setup_js: @foldr_port_js
      )
    end

    test "a fun of a variable module made with erlang:make_fun/3", %{tmp_dir: tmp_dir} do
      source = """
      -module(funs_test_make_fun).
      -export([mf/2, id/1]).
      mf(M, X) -> F = fun M:id/1, F(X).
      id(X) -> {id, X}.
      """

      binary = compile_erlang(source)
      bodies = Map.new(BeamFile.read(binary).functions, &{&1.name, &1.body})
      assert {:call_ext, 3, {:extfunc, :erlang, :make_fun, 3}} in bodies.mf

      assert_runs_like_beam(source, [{:mf, [:funs_test_make_fun, :a]}], tmp_dir)
    end

    # encode/1 returns the bytes of the encoded fun from its arity through its old uniq, and the tag
    # after them, which is the pid's: Size counts the pid, whose node differs on the client.
    test "new_uniq of a compiled fun is the module's MD5", %{tmp_dir: tmp_dir} do
      source = """
      -module(funs_test_new_uniq).
      -export([new_uniq/0, encode/1]).
      new_uniq() -> {new_uniq, U} = erlang:fun_info(adder(1), new_uniq), U.
      encode(N) ->
          B = term_to_binary(adder(N)),
          Len = 1 + 16 + 4 + 4 + 2 + byte_size(<<"funs_test_new_uniq">>) + 2 + 5,
          {binary_part(B, 6, Len), binary:at(B, 6 + Len)}.
      adder(N) -> fun(X) -> X + N end.
      """

      binary = compile_erlang(source)
      {:ok, {:funs_test_new_uniq, md5}} = :beam_lib.md5(binary)

      [{:ok, new_uniq}, {:ok, {bytes, pid_tag}}] =
        run_beam(binary, [{:new_uniq, []}, {:encode, [1]}])

      assert new_uniq == md5
      assert binary_part(bytes, 1, 16) == md5
      assert pid_tag == 88

      assert_runs_like_beam(source, [{:new_uniq, []}, {:encode, [1]}], tmp_dir)
    end

    # No exported function of a preloaded module returns such a fun, so only the JS is checked.
    test "new_uniq of a preloaded module's fun is the running VM's MD5" do
      {:zlib, binary, _path} = :code.get_object_code(:zlib)

      js =
        binary
        |> BeamFile.read()
        |> Bytecode.compile(Bytecode.families(),
          functions: MapSet.new(deflate_opts: 1),
          skip: MapSet.new(deflate_nif: 4)
        )

      assert [registration] = registrations(js)
      assert [_match, new_uniq_name] = Regex.run(~r/, (c\d+)\);$/, registration)

      md5 = :zlib.module_info(:md5)
      md5_hex = Base.encode16(md5, case: :lower)
      assert js =~ ~s/#{new_uniq_name} = Bitstring.fromHex("#{md5_hex}", 0)/
    end

    # call/2 gets a fun the BEAM made, so the client finds the lambda of a fun it didn't make.
    # The bytes with another old index or old uniq still run the code, which the BEAM finds by the
    # new uniq, and as the module is loaded before the decode, the fun takes the code's old index
    # and old uniq.
    test "a fun decoded by binary_to_term/1 runs its module's lambda", %{tmp_dir: tmp_dir} do
      source = """
      -module(funs_test_decoded).
      -export([roundtrip/2, call/2, index/1, uniq/1, same/1, adder/1]).
      roundtrip(N, X) -> F = erlang:binary_to_term(erlang:term_to_binary(adder(N))), F(X).
      call(Bin, X) -> (erlang:binary_to_term(Bin))(X).
      index(Bin) -> erlang:fun_info(erlang:binary_to_term(Bin), index).
      uniq(Bin) -> erlang:fun_info(erlang:binary_to_term(Bin), uniq).
      same(Bin) -> erlang:binary_to_term(Bin) =:= adder(10).
      adder(N) -> fun(X) -> X + N end.
      """

      binary = compile_erlang(source)
      module = load_beam(binary)
      fun = module.adder(10)
      fun_binary = :erlang.term_to_binary(fun)

      # The bytes up to the old index: version, tag, size, arity, new uniq, index, free var count
      # and the module atom.
      prefix_size = 2 + 4 + 1 + 16 + 4 + 4 + 2 + byte_size("funs_test_decoded")

      <<prefix::binary-size(^prefix_size), 97, 0, 98, old_uniq::32, rest::binary>> = fun_binary
      other_old_index_binary = <<prefix::binary, 97, 9, 98, old_uniq::32, rest::binary>>
      other_old_uniq_binary = <<prefix::binary, 97, 0, 98, old_uniq + 1::32, rest::binary>>

      calls = [
        {:roundtrip, [10, 1]},
        {:call, [fun_binary, 1]},
        {:call, [other_old_index_binary, 1]},
        {:index, [other_old_index_binary]},
        {:call, [other_old_uniq_binary, 1]},
        {:uniq, [other_old_uniq_binary]},
        {:same, [other_old_uniq_binary]},
        {:same, [other_old_index_binary]}
      ]

      # Both sides raising badfun would pass assert_runs_like_beam/3.
      assert run_js(binary, calls, tmp_dir) == [
               {:ok, 11},
               {:ok, 11},
               {:ok, 11},
               {:ok, {:index, 0}},
               {:ok, 11},
               {:ok, {:uniq, old_uniq}},
               {:ok, true},
               {:ok, true}
             ]

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "equality of compiled funs and a compiled fun as a map key", %{tmp_dir: tmp_dir} do
      source = """
      -module(funs_test_equality).
      -export([same/1, eqx/2, eq/2, key/2]).
      same(X) -> F = a(X), F =:= F.
      eqx(X, Y) -> a(X) =:= a(Y).
      eq(X, Y) -> a(X) == a(Y).
      key(X, Y) -> maps:find(a(Y), \#{a(X) => found}).
      a(X) -> fun(Y) -> {X, Y} end.
      """

      calls = [
        {:same, [1]},
        {:eqx, [1, 1]},
        {:eqx, [1, 2]},
        {:eqx, [1, 1.0]},
        {:eq, [1, 1.0]},
        {:eq, [1, 2]},
        {:key, [1, 1]},
        {:key, [1, 2]}
      ]

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "order of compiled funs", %{tmp_dir: tmp_dir} do
      source = """
      -module(funs_test_order).
      -export([lt/2, lt_aa/2, lt_ab/1, lt_ba/1, lt_af/2, lt_fa/2, keys/2, sort/1]).
      lt(F, G) -> F < G.
      lt_aa(X, Y) -> a(X) < a(Y).
      lt_ab(X) -> a(X) < b().
      lt_ba(X) -> b() < a(X).
      lt_af(X, F) -> a(X) < F.
      lt_fa(F, X) -> F < a(X).
      keys(X, Y) -> \#{a(X) => x} < \#{a(Y) => x}.
      sort(F) -> [T || {_, T} <- lists:sort([{F, c}, {b(), b}, {a(2), a2}, {a(1), a1}])].
      a(X) -> fun(Y) -> {X, Y} end.
      b() -> fun() -> ok end.
      """

      reverse = &:lists.reverse/1

      calls = [
        {:lt_aa, [1, 2]},
        {:lt_aa, [2, 1]},
        {:lt_ab, [9]},
        {:lt_ba, [1]},
        {:lt_af, [1, reverse]},
        {:lt_fa, [reverse, 1]},
        {:lt, [reverse, &:lists.sort/1]},
        {:lt, [&Enum.map/2, &:lists.map/2]},
        {:lt_aa, [1, 1.0]},
        {:keys, [1, 1.0]},
        {:sort, [reverse]}
      ]

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "calling a term that isn't a fun", %{tmp_dir: tmp_dir} do
      source = """
      -module(funs_test_badfun).
      -export([call/2]).
      call(F, X) -> F(X).
      """

      binary = compile_erlang(source)
      calls = [{:call, [:foo, 1]}]

      assert run_beam(binary, calls) == [{:error, :error, {:badfun, :foo}}]
      assert run_js(binary, calls, tmp_dir) == [{:error, :error, {:badfun, :foo}}]
    end

    test "calling a fun with the wrong number of args", %{tmp_dir: tmp_dir} do
      source = """
      -module(funs_test_badarity).
      -export([run/1]).
      run(X) -> call(two(), X).
      call(F, X) -> F(X).
      two() -> fun(A, B) -> {A, B} end.
      """

      binary = compile_erlang(source)
      calls = [{:run, [1]}]

      assert [{:error, :error, {:badarity, {fun, [1]}}}] = run_beam(binary, calls)
      assert is_function(fun, 2)

      assert [{:error, :error, {:badarity, {{:js_term, :anonymous_function, _text}, [1]}}}] =
               run_js(binary, calls, tmp_dir)
    end

    # Mirrors "stacktraces leave out the frames of callers that made a tail call" in
    # calls_test.exs. fl tail-calls the fun, fg too through call_fun2, and ev and evt call it
    # through apply/2, evt as a tail call. A fun that raises leaves fl out, while badfun and
    # badarity keep fl, or evt, at the call's line, and the frame that one returns to: w, which
    # wc under w2 returns to as well, as wc tail-called fl. Hologram follows the BEAM's
    # interpreter, which the JITs differ from in a few calls, so on a JIT those calls are checked
    # against the interpreter's results.
    test "stacktraces of tail fun calls", %{tmp_dir: tmp_dir} do
      source = """
      -module(funs_test_tail_frames).
      -export([t/2, fl/2, fg/2, ev/2, evt/2, id/1]).
      t(Via, Kind) ->
          try
              R = w(Via, Kind),
              {ok, R}
          catch
              C:Reason:St ->
                  {C, tag(Reason), [{F, A, L} || {funs_test_tail_frames, F, A, [_, {line, L}]} <- St]}
          end.
      w(fl, Kind) ->
          R = funs_test_tail_frames:fl(mk(Kind), x),
          {R};
      w(ev, Kind) ->
          R = funs_test_tail_frames:ev(mk(Kind), [x]),
          {R};
      w(evt, Kind) ->
          R = funs_test_tail_frames:evt(mk(Kind), [x]),
          {R};
      w(w2, Kind) ->
          R = wc(Kind),
          {R};
      w(fg, Kind) ->
          R = funs_test_tail_frames:fg(mk(Kind), x),
          {R}.
      wc(Kind) ->
          funs_test_tail_frames:fl(mk(Kind), x).
      fl(F, X) ->
          id(X),
          F(X).
      fg(F, X) when is_function(F, 1) ->
          id(X),
          F(X).
      ev(F, A) ->
          R = apply(F, A),
          {R}.
      evt(F, A) ->
          id(F),
          apply(F, A).
      id(X) ->
          X.
      mk(ok) -> fun(X) -> X end;
      mk(raise) -> fun(_) -> erlang:error(boom) end;
      mk(badfun) -> 1;
      mk(badarity) -> fun(A, B) -> {A, B} end.
      tag({T, _}) -> T;
      tag(R) -> R.
      """

      binary = compile_erlang(source)
      bodies = Map.new(BeamFile.read(binary).functions, &{&1.name, &1.body})

      assert [{:call_fun, 1}, {:deallocate, _n}, :return] =
               Enum.drop_while(bodies.fl, &(not match?({:call_fun, _arity}, &1)))

      assert [{:call_fun2, _tag, 1, _fun}, {:deallocate, _n}, :return] =
               Enum.drop_while(bodies.fg, &(not match?({:call_fun2, _tag, _arity, _fun}, &1)))

      assert {:call_ext, 2, {:extfunc, :erlang, :apply, 2}} in bodies.ev
      assert {:call_ext_last, 2, {:extfunc, :erlang, :apply, 2}, 2} in bodies.evt

      calls =
        for via <- [:fl, :ev, :evt, :w2], kind <- [:ok, :raise, :badfun, :badarity] do
          {:t, [via, kind]}
        end ++ [{:t, [:fg, :ok]}, {:t, [:fg, :raise]}]

      setup_js = """
      for (const key of ["apply/2", "error/1"]) {
        const [name, arity] = key.split("/");
        Interpreter.defineErlangFunction("erlang", name, Number(arity), Erlang[key]);
      }
      """

      assert_runs_like_beam(source, calls, tmp_dir,
        stacktraces: true,
        setup_js: setup_js,
        beam_results: interpreter_results()
      )
    end
  end

  # The BEAM interpreter's results for the calls of "stacktraces of tail fun calls" that the
  # running JIT gives other results for: the ARM JIT drops the frame a failed tail call returns
  # to, and the x86 JIT shows ev twice when apply/2 fails. None when the BEAM runs no JIT.
  # Windows reports no chip, so any JIT that isn't ARM's is taken as x86's.
  defp interpreter_results do
    arm? =
      :system_architecture
      |> :erlang.system_info()
      |> to_string()
      |> String.starts_with?("aarch64")

    traces =
      cond do
        :erlang.system_info(:emu_flavor) != :jit ->
          []

        arm? ->
          [
            fl: [{:fl, 2, 30}, {:w, 2, 12}, {:t, 2, 5}],
            evt: [{:evt, 2, 39}, {:w, 2, 18}, {:t, 2, 5}],
            w2: [{:fl, 2, 30}, {:w, 2, 21}, {:t, 2, 5}]
          ]

        true ->
          [ev: [{:ev, 2, 35}, {:w, 2, 15}, {:t, 2, 5}]]
      end

    for {via, trace} <- traces, kind <- [:badfun, :badarity], into: %{} do
      {{:t, [via, kind]}, {:ok, {:error, kind, trace}}}
    end
  end
end
