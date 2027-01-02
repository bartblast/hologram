defmodule Hologram.Compiler.BytecodeTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode

  import Hologram.Test.BytecodeRunner,
    only: [
      assert_runs_like_beam: 3,
      compile_erlang: 1,
      instruction_keys: 1,
      run_beam_with_stacktrace: 2,
      run_js: 4,
      run_js_with_stacktrace: 4
    ]

  require Hologram.NativeRecord

  alias Hologram.Compiler.BodyAtoms
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Constant
  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.Bytecode.UnsupportedError
  alias Hologram.NativeRecord
  alias Hologram.Test.Fixtures.Compiler.Bytecode.Module1
  alias Hologram.Test.Fixtures.Compiler.Bytecode.Module11
  alias Hologram.Test.Fixtures.Compiler.Bytecode.Module2
  alias Hologram.Test.Fixtures.Compiler.Bytecode.Module3

  # Test-only families: a few made-up instructions that emit simple JS.
  defmodule Basic do
    @moduledoc false

    @spec instructions() :: [atom | {atom, atom}]
    def instructions, do: [:move, :add, :return, :jump, :call, {:test, :is_lt}]

    @spec encode(BeamFile.instruction(), Context.t()) :: {iodata, Context.t()}
    def encode(instruction, context)

    def encode({:move, src, dst}, context) do
      {[dst, src], new_context} = operands(context, [dst, src])
      {"#{dst} = #{src};", new_context}
    end

    def encode({:add, src, n, dst}, context) do
      {[dst, src, n], new_context} = operands(context, [dst, src, n])
      {"#{dst} = #{src} + #{n};", new_context}
    end

    def encode(:return, context), do: {"return x0;", context}

    def encode({:jump, {:f, label}}, context), do: Context.jump(context, label)

    def encode({:call, _arity, mfa}, context) do
      {x0, new_context} = Context.register(context, {:x, 0})
      {"#{x0} = #{Context.local_function(new_context, mfa)}();", new_context}
    end

    def encode({:test, :is_lt, {:f, label}, [a, b]}, context) do
      {[a, b], operand_context} = operands(context, [a, b])
      {jump, new_context} = Context.jump(operand_context, label)
      {"if (!(#{a} < #{b})) #{jump}", new_context}
    end

    defp operands(context, operands),
      do: Enum.map_reduce(operands, context, &Context.operand(&2, &1))
  end

  defmodule Catching do
    @moduledoc false

    @spec instructions() :: [atom | {atom, atom}]
    def instructions, do: [:catch_to, :raise]

    @spec encode(BeamFile.instruction(), Context.t()) :: {iodata, Context.t()}
    def encode(instruction, context)

    def encode({:catch_to, {:f, label}}, context) do
      {jump, jump_context} = Context.jump(context, label)

      new_context =
        jump_context
        |> Context.set_catch(jump)
        |> Context.local("h")

      {"h = 1;", new_context}
    end

    def encode({:raise, reg}, context) do
      {name, new_context} = Context.operand(context, reg)
      {"throw #{name};", new_context}
    end
  end

  defmodule ConditionalX0 do
    @moduledoc false

    @spec instructions() :: [atom | {atom, atom}]
    def instructions, do: [:conditional_x0]

    @spec encode(BeamFile.instruction(), Context.t()) :: {iodata, Context.t()}
    def encode(_instruction, context), do: {"if (x0 === null)\nx0 = 1;", context}
  end

  defmodule AnyTest do
    @moduledoc false

    @spec instructions() :: [atom | {atom, atom}]
    def instructions, do: [:test]

    @spec encode(BeamFile.instruction(), Context.t()) :: {iodata, Context.t()}
    def encode(_instruction, context), do: {"// any test", context}
  end

  @families [Basic, Catching]

  # count(N): adds 1 until N is 3, jumping back to the entry, then falls through two labels.
  @count %{
    name: :count,
    arity: 1,
    entry: 2,
    fail: 1,
    location: nil,
    body: [
      {:test, :is_lt, {:f, 4}, [{:x, 0}, {:integer, 3}]},
      {:add, {:x, 0}, {:integer, 1}, {:x, 0}},
      {:jump, {:f, 2}},
      {:label, 4},
      {:move, {:x, 0}, {:x, 1}},
      {:label, 5},
      {:add, {:x, 1}, {:integer, 10}, {:x, 0}},
      :return
    ]
  }

  @safe %{
    name: :safe,
    arity: 1,
    entry: 7,
    fail: 6,
    location: nil,
    body: [
      {:catch_to, {:f, 8}},
      {:raise, {:x, 0}},
      {:label, 8},
      {:move, {:atom, :caught}, {:x, 0}},
      :return
    ]
  }

  @f %{
    name: :f,
    arity: 0,
    entry: 10,
    fail: 9,
    location: nil,
    body: [
      {:line, [{:location, ~c"m.erl", 5}]},
      {:executable_line, 1, 1},
      {:debug_line, {:atom, :entry}, 1, 1, 0},
      {:call, 0, {:m, :g, 0}},
      :return
    ]
  }

  @g %{
    name: :g,
    arity: 0,
    entry: 12,
    fail: 11,
    location: nil,
    body: [{:move, {:atom, :caught}, {:x, 0}}, :return]
  }

  @beam_file %BeamFile{
    module: :m,
    exports: MapSet.new([{:count, 1}, {:safe, 1}, {:f, 0}]),
    functions: [@count, @safe, @f, @g]
  }

  defp function(body), do: %{@g | body: body}

  defp label_numbers(js, regex) do
    regex
    |> Regex.scan(js, capture: :all_but_first)
    |> Enum.map(fn [number] -> String.to_integer(number) end)
  end

  test "lays out a module" do
    assert compile(@beam_file, @families) ==
             normalize_newlines("""
             (() => {
             const m = "m";
             const c0 = 3, c1 = 1, c2 = 10, c3 = Type.atom("caught");
             const f0 = Interpreter.defineErlangFunction(m, "count", 1, (x0) => {
             let x1;
             let label = 2;
             body: for (;;) {
             switch (label) {
             case 2:
             if (!(x0 < c0)) {label = 4; continue body;}
             x0 = x0 + c1;
             {label = 2; continue body;}
             case 4:
             x1 = x0;
             case 5:
             return x1 + c2;
             }
             }
             });
             const f1 = Interpreter.defineErlangFunction(m, "safe", 1, (x0) => {
             let h;
             let label = 2;
             const previous = HologramBoxedError.deferring;
             HologramBoxedError.deferring = true;
             try {
             body: for (;;) try {
             switch (label) {
             case 2:
             h = 1;
             throw x0;
             case 3:
             return c3;
             }
             } catch (error) {
             {label = 3; continue body;}
             }
             } catch (error) {
             throw HologramBoxedError.settle(error, previous);
             } finally {
             HologramBoxedError.deferring = previous;
             }
             });
             const f2 = Interpreter.defineErlangFunction(m, "f", 0, () => {
             let x0;
             return f3();
             });
             const f3 = Interpreter.defineErlangFunction(m, "g", 0, () => {
             let x0;
             return c3;
             }, false);
             })();
             """)
  end

  @tag :tmp_dir
  test "the laid out module runs", %{tmp_dir: tmp_dir} do
    path = Path.join(tmp_dir, "module.mjs")

    File.write!(path, """
    const HologramBoxedError = {deferring: false, settle: (error) => error};
    const Type = {atom: (name) => name};
    const Interpreter = {defineErlangFunction: (m, f, a, fn) => (globalThis[`${f}/${a}`] = fn)};
    #{compile(@beam_file, @families)}
    console.log(JSON.stringify([String(globalThis["count/1"](0)), globalThis["safe/1"]("boom"), globalThis["f/0"]()]));
    """)

    assert System.cmd("node", [path]) == {~s'["13","caught","caught"]\n', 0}
  end

  describe "a return after x0 is set" do
    @f_mfas MapSet.new([{:m, :f, 1}])

    # Client stacktraces are off by default, as the location a call writes keeps x0.
    defp compile_f(body, opts \\ []) do
      f = %{name: :f, arity: 1, entry: 2, fail: 1, location: nil, body: body}
      g = %{name: :g, arity: 1, entry: 11, fail: 10, location: nil, body: [:return]}

      compile(
        %BeamFile{module: :m, exports: MapSet.new(f: 1), functions: [f, g]},
        families(),
        Keyword.put_new(opts, :stacktraces?, false)
      )
    end

    test "returns the expression" do
      js = compile_f([{:call, 1, {:m, :g, 1}}, :return])

      assert js =~ "(x0) => {\nreturn f1(x0);\n});\n"
    end

    test "returns the expression past instructions with no JS" do
      body = [
        {:call, 1, {:m, :g, 1}},
        {:line, [{:location, ~c"m.erl", 5}]},
        {:executable_line, 5, 1},
        {:deallocate, 0},
        :return
      ]

      assert compile_f(body) =~ "(x0) => {\nreturn f1(x0);\n});\n"
    end

    test "returns only the last of several expressions" do
      body = [{:call, 1, {:m, :g, 1}}, {:call, 1, {:m, :g, 1}}, :return]

      assert compile_f(body) =~ "(x0) => {\nx0 = f1(x0);\nreturn f1(x0);\n});\n"
    end

    test "keeps x0 when a label stands before the return" do
      body = [{:move, {:atom, :a}, {:x, 0}}, {:label, 3}, :return]

      assert compile_f(body) =~ "\nx0 = c0;\ncase 3:\nreturn x0;\n"
    end

    test "keeps x0 when the last statement sets another register" do
      body = [{:move, {:atom, :a}, {:x, 0}}, {:move, {:atom, :b}, {:x, 1}}, :return]

      assert compile_f(body) =~ "\nx0 = c0;\nx1 = c1;\nreturn x0;\n"
    end

    test "keeps x0 when the instruction has another statement before it" do
      body = [{:line, [{:location, ~c"m.erl", 5}]}, {:call, 1, {:m, :g, 1}}, :return]

      assert compile_f(body, stacktraces?: true) =~
               ~s/\nInterpreter.setFrameLocation("m.erl", 5);\nx0 = f1(x0);\nreturn x0;\n/

      assert compile_f(body) =~ "(x0) => {\nreturn f1(x0);\n});\n"
    end

    test "keeps x0 when the instruction sets it under a condition" do
      # An unbraced if stands on the line before x0 is set.
      body = [{:conditional_x0}, :return]
      f = %{name: :f, arity: 1, entry: 2, fail: 1, location: nil, body: body}
      beam_file = %BeamFile{module: :m, exports: MapSet.new(f: 1), functions: [f]}

      assert compile(beam_file, [ConditionalX0 | families()]) =~
               "\nif (x0 === null)\nx0 = 1;\nreturn x0;\n"
    end

    test "keeps x0 when its expression holds a semicolon" do
      body = [{:call_ext, 1, {:extfunc, :lists, :"a;b", 1}}, :return]

      assert compile_f(body) =~ ~s/["a;b\/1"](x0);\nreturn x0;\n/
    end

    test "keeps x0 in pausable mode" do
      body = [{:call, 1, {:m, :g, 1}}, :return]

      assert compile_f(body, pausable_mfas: @f_mfas) =~
               "\nx0 = f1(x0);\nX[0] = x0; return S.pop();\n"
    end

    @tag :tmp_dir
    test "returned expressions run like on the BEAM", %{tmp_dir: tmp_dir} do
      source = """
      -module(return_test).
      -export([f/1, g/1]).
      f(X) -> try h(X) catch error:R -> {caught, R} end.
      g(X) -> case X of a -> self(), b; b -> 9007199254740992; _ -> -5 end.
      h(X) -> hd(X).
      """

      calls = [{:f, [[1]]}, {:f, [:a]}, {:g, [:a]}, {:g, [:b]}, {:g, [:c]}]

      assert_runs_like_beam(source, calls, tmp_dir)
    end
  end

  describe "the module name constant" do
    test "gives the full atom text of the module, escaped" do
      for {module, text} <- [{Module1, inspect("#{Module1}")}, {:"m\"n", ~S'"m\"n"'}] do
        js = compile(%{@beam_file | functions: [@g], module: module}, @families)

        assert String.starts_with?(js, "(() => {\nconst m = #{text};\n")
      end
    end

    test "is left out of a module with no functions and no records" do
      assert compile(%{@beam_file | functions: []}, @families) == "(() => {\n})();\n"
    end
  end

  test "skips BIF stubs" do
    beam_file = %BeamFile{
      module: :erlang,
      exports: MapSet.new(),
      functions: [%{@count | name: :abs, body: [:return]}, @g]
    }

    js = compile(beam_file, @families)

    refute js =~ ~s'"abs"'
    assert js =~ ~s'const f0 = Interpreter.defineErlangFunction(m, "g", 0,'
  end

  describe "an instruction no family claims" do
    test "raises naming it and the function" do
      forms = :merl.quote(~c"-module(m).\n-export([f/0]).\nf() -> ok.")
      {:ok, :m, binary} = :compile.forms(forms, [:binary])
      beam_file = BeamFile.read(binary)

      assert_raise UnsupportedError,
                   "the bytecode compiler can't compile the move instruction yet, in :m.f/0",
                   fn -> compile(beam_file, []) end
    end

    test "names a test by its name" do
      beam_file = %{@beam_file | functions: [function([{:test, :is_nil, {:f, 11}, [{:x, 0}]}])]}

      assert_raise UnsupportedError,
                   "the bytecode compiler can't compile the test is_nil instruction yet, in :m.g/0",
                   fn -> compile(beam_file, []) end
    end
  end

  @tag :tmp_dir
  test "functions of a module that calls load_nif run like on the BEAM", %{tmp_dir: tmp_dir} do
    source = """
    -module(load_nif_test).
    -export([load/0, sum/1, wrap/1]).
    load() -> erlang:load_nif("path", 0).
    sum([X | T]) -> X + sum(T);
    sum([]) -> 0.
    wrap(X) -> F = fun(Y) -> {X, Y} end, [F(1), F(2)].
    """

    assert_runs_like_beam(source, [sum: [[1, 2, 3]], sum: [:a], wrap: [:b]], tmp_dir)
  end

  test "looks up {opcode, name} before the opcode" do
    body = [{:test, :is_lt, {:f, 11}, [{:x, 0}, {:x, 1}]}, {:test, :is_nil, {:f, 11}, [{:x, 0}]}]
    beam_file = %{@beam_file | functions: [function(body)]}

    assert compile(beam_file, [AnyTest, Basic]) =~
             "if (!(x0 < x1)) return Interpreter.raiseFunctionClause(m, \"g\", []);\n// any test\n"
  end

  describe "compile/3 with :functions, :skip and :external" do
    @source """
    -module(compile_test).
    -export([a/1, b/1, d/1, e/1]).
    a(X) -> [a_constant | c(X)].
    b(X) -> {b_constant, X}.
    c(X) -> {c_constant, d(X)}.
    d([X | T]) -> [c(T) | X];
    d(X) -> X.
    e(X) -> Y = self(), fun(Z) -> {e_constant, X, Y, b(Z)} end.
    """

    test "compiles the given functions and the local functions they reach" do
      js = compile_source(@source, functions: MapSet.new(a: 1))

      assert defined(js) == ["a/1", "c/1", "d/1"]
    end

    test "leaves out the constants of other functions" do
      js = compile_source(@source, functions: MapSet.new(b: 1))

      assert defined(js) == ["b/1"]
      assert js =~ ~s/const c0 = Type.atom("b_constant");/
      refute js =~ "a_constant"
      refute js =~ "c_constant"
      refute js =~ "e_constant"
    end

    test "compiles the function of a lambda and the local functions it reaches" do
      js = compile_source(@source, functions: MapSet.new(e: 1))

      assert defined(js) == ["-e/1-fun-0-/3", "b/1", "e/1"]
    end

    test "registers only the lambdas the compiled functions make a fun of" do
      source = """
      -module(compile_test).
      -export([a/0, b/0]).
      a() -> fun(X) -> {a, X} end.
      b() -> fun(X) -> {b, X} end.
      """

      js = compile_source(source, functions: MapSet.new(b: 0))

      assert Regex.scan(~r/defineCompiledLambda\(m, "([^"]+)"/, js, capture: :all_but_first) == [
               ["-b/0-fun-0-"]
             ]
    end

    test "gives the same output as without options for all functions" do
      beam_file = read_source(@source)
      functions = MapSet.new(beam_file.functions, &{&1.name, &1.arity})

      assert compile(beam_file, families(), functions: functions) == compile(beam_file)
    end

    test "leaves out a skipped function and calls it through the module proxy" do
      js = compile_source(@source, functions: MapSet.new(a: 1), skip: MapSet.new(c: 1))

      assert defined(js) == ["a/1"]
      assert js =~ ~s/Erlang_Compile_Test["c\/1"](x0)/
    end

    test "skips a function given in both options" do
      assert @source
             |> compile_source(functions: MapSet.new(a: 1, b: 1), skip: MapSet.new(a: 1))
             |> defined() == ["b/1"]
    end

    test "skips a function without :functions" do
      js = compile_source(@source, skip: MapSet.new(c: 1))

      refute "c/1" in defined(js)
      assert "a/1" in defined(js)
      assert "d/1" in defined(js)
    end

    test "makes a fun of a skipped function through the module proxy" do
      js =
        compile_source(@source, functions: MapSet.new(e: 1), skip: MapSet.new("-e/1-fun-0-": 3))

      assert defined(js) == ["e/1"]
      assert js =~ ~s/(...args) => Erlang_Compile_Test["-e\/1-fun-0-\/3"](...args)/
    end

    test "leaves out an external function and calls it through the module proxy" do
      js = compile_source(@source, functions: MapSet.new(a: 1), external: MapSet.new(c: 1))

      assert defined(js) == ["a/1"]
      assert js =~ ~s/Erlang_Compile_Test["c\/1"](x0)/
    end

    test "leaves out given functions that are BIFs or don't exist" do
      beam_file = %BeamFile{
        module: :erlang,
        exports: MapSet.new(),
        functions: [%{@count | name: :abs, body: [:return]}, @g]
      }

      functions = MapSet.new(abs: 1, g: 0, missing: 0)

      js = compile(beam_file, @families, functions: functions)

      assert defined(js) == ["g/0"]
    end

    test "raises for an unsupported function only when it compiles it" do
      source = """
      -module(compile_test).
      -export([f/0, g/1, h/1]).
      -nifs([f/0]).
      f() -> ok.
      g(X) -> {f(), X}.
      h(X) -> X.
      """

      js = compile_source(source, functions: MapSet.new(h: 1))

      assert defined(js) == ["h/1"]

      assert source
             |> compile_source(functions: MapSet.new(g: 1), skip: MapSet.new(f: 0))
             |> defined() == ["g/1"]

      assert_raise UnsupportedError, ~r/in :compile_test\.f\/0$/, fn ->
        compile_source(source, functions: MapSet.new(g: 1))
      end
    end

    test "registers records when no function is compiled" do
      beam_file = %{
        @beam_file
        | records: [%{name: :point, exported?: true, fields: [x: {:default, 0}]}]
      }

      assert compile(beam_file, @families, functions: MapSet.new()) ==
               normalize_newlines("""
               (() => {
               const m = "m";
               Interpreter.defineNativeRecord(m, "point", true, [Type.atom("x")], [0]);
               })();
               """)
    end

    @tag :tmp_dir
    test "compiled code runs a skipped local function's JS port", %{tmp_dir: tmp_dir} do
      source = """
      -module(compile_test).
      -export([call/1, tail_call/1, make_fun/1]).
      call(X) -> [local(X)].
      tail_call(X) -> local({X}).
      make_fun(X) -> {apply_fun(fun local/1, X)}.
      apply_fun(F, X) -> [F(X)].
      local(X) -> {compiled, X}.
      """

      setup_js = """
      Interpreter.defineErlangFunction("compile_test", "local", 1, (x0) =>
        Type.tuple([Type.atom("ported"), x0]),
      );
      """

      calls = [call: [1], tail_call: [2], make_fun: [3]]

      opts = [
        functions: MapSet.new(call: 1, tail_call: 1, make_fun: 1),
        skip: MapSet.new(local: 1),
        setup_js: setup_js
      ]

      binary = compile_erlang(source)

      assert :make_fun3 in instruction_keys(binary)

      assert run_js(binary, calls, tmp_dir, opts) == [
               {:ok, [{:ported, 1}]},
               {:ok, {:ported, {2}}},
               {:ok, {[{:ported, 3}]}}
             ]
    end

    defp read_source(source) do
      source
      |> compile_erlang()
      |> BeamFile.read()
    end

    defp compile_source(source, opts) do
      source
      |> read_source()
      |> compile(families(), opts)
    end

    # The functions the JS defines, sorted.
    defp defined(js) do
      ~r/defineErlangFunction\(m, "([^"]+)", (\d+)/
      |> Regex.scan(js, capture: :all_but_first)
      |> Enum.map(&Enum.join(&1, "/"))
      |> Enum.sort()
    end
  end

  describe "a function whose name ends in @async" do
    @tag :tmp_dir
    test "is told apart from the one named without it", %{tmp_dir: tmp_dir} do
      {_module, binary, _path} = :code.get_object_code(Module11)

      both = [{:foo, 1}, {:foo@async, 1}]
      calls = [foo: [1], foo@async: [1], call_local: [1], call_remote: [1], call_captured: [1]]

      for opts <- [[], [pausable: :all]] do
        assert run_js(binary, calls, tmp_dir, opts) == [
                 {:ok, {:foo, 1}},
                 {:ok, {:foo@async, 1}},
                 {:ok, both},
                 {:ok, both},
                 {:ok, both ++ both}
               ]
      end
    end
  end

  describe "compile/3 with :pausable_mfas" do
    @source """
    -module(pausable_test).
    -export([a/1, b/1, t/1, d/1]).
    a(X) -> {a_constant, c(X)}.
    b(X) -> X.
    c(X) -> b(X).
    t(F) -> F().
    d(X) -> {d_constant, b(X)}.
    """

    @functions MapSet.new(a: 1, b: 1)

    test "lays out the pausable functions next to the plain ones" do
      js =
        compile_source(@source,
          functions: @functions,
          pausable_mfas: MapSet.new([{:pausable_test, :a, 1}, {:pausable_test, :c, 1}])
        )

      assert js ==
               normalize_newlines("""
               (() => {
               const m = "pausable_test";
               const $ = ERTS.scheduler, X = $.state.x;
               const c0 = Type.atom("a_constant");
               const f0 = Interpreter.definePausableFunction(m, "a", 1, function p(S, label = 2) {
               let x0 = X[0];
               body: for (;;) {
               switch (label) {
               case 2:
               Interpreter.setFrameLocation("pausable_test.erl", 3, 1);
               X[0] = x0; S.push(p, 3); return f2.entry;
               case 3:
               x0 = Type.tuple([c0, x0]);
               X[0] = x0; return S.pop();
               }
               }
               });
               const f1 = Interpreter.defineErlangFunction(m, "b", 1, (x0) => {
               return x0;
               });
               const f2 = Interpreter.definePausableFunction(m, "c", 1, function p(S) {
               let x0 = X[0];
               Interpreter.markTailCall("pausable_test.erl", 5);
               X[0] = f1(x0); return S.pop();
               }, false);
               })();
               """)
    end

    # Between them the functions have every place that writes a label: a jump, a handler, a resume
    # label, the waits for a message and for a timeout, and the label after a plain fun call.
    test "numbers the labels of a later function like those of the first one" do
      body = """
      (F, X) ->
        Y = try F(id(X)) catch _:_ -> raised end,
        receive
          {Y, Z} when is_atom(Z) -> Z
        after X ->
          receive {last, Z} -> {id(Z), Y} end
        end.
      """

      source = """
      -module(labels_test).
      -export([first/2, second/2]).
      first#{body}
      second#{body}
      id(X) -> X.
      """

      mfas =
        MapSet.new([
          {:labels_test, :first, 2},
          {:labels_test, :second, 2},
          {:labels_test, :id, 1}
        ])

      js =
        source
        |> read_source()
        |> compile(families(),
          pausable_mfas: mfas,
          stacktraces?: false
        )

      [_constants, first, second | _others] = String.split(js, ~r/^const f\d = /m)

      assert second == String.replace(first, ~s/"first"/, ~s/"second"/)

      assert first =~ "function p(S, label = 2, thrown) {"
      assert first =~ "\ncase 2:\n"
      assert first =~ ~r/handler = \d+;/
      assert first =~ ~r/S\.push\(.*p, \d+\);/
      assert first =~ ~r/waitForMessage\(\d+\);/
      assert first =~ ~r/waitForMessage\(\d+, timeout, \d+\);/

      # Every label the code goes to has a case, and every case is at or above the entry label.
      cases = label_numbers(first, ~r/^case (\d+):/m)

      targets =
        label_numbers(first, ~r/(?:label|handler) = (\d+)/) ++
          label_numbers(first, ~r/p, (\d+)\);/) ++
          label_numbers(first, ~r/waitForMessage\((\d+)/) ++
          label_numbers(first, ~r/timeout, (\d+)\)/)

      assert Enum.all?(targets, &(&1 in cases))
      assert Enum.min(cases) == 2
    end

    test "gives the same output for an empty set and for a set of other modules' functions" do
      compile_with = &compile_source(@source, [{:functions, @functions} | &1])
      js = compile_with.([])

      assert compile_with.(pausable_mfas: MapSet.new()) == js
      assert compile_with.(pausable_mfas: MapSet.new([{:other, :a, 1}])) == js
    end

    # Each source is a function named f.
    test "raises for a function that can pause and isn't in the set" do
      sources = [
        "f(F) -> {F(1)}.",
        "f(F) -> F(1).",
        "f(M, F) -> {M:F(1)}.",
        "f(M, F) -> M:F(1).",
        "f(F, Args) -> {apply(F, Args)}.",
        "f(F, Args) -> apply(F, Args).",
        "f(M, F, Args) -> {apply(M, F, Args)}.",
        "f(M, F, Args) -> apply(M, F, Args).",
        "f() -> receive X -> X end.",
        "f() -> receive X -> X after 5 -> ok end.",
        "f() -> receive X -> X after 0 -> ok end.",
        "f() -> receive after infinity -> ok end.",
        "f() -> receive after 5 -> ok end.",
        "f() -> receive after 0 -> ok end.",
        "f() -> {erlang:hibernate()}.",
        "f() -> erlang:hibernate(m, g, []).",
        "f() -> {erlang:yield()}.",
        "f() -> erlang:yield()."
      ]

      for source <- sources do
        [args] = Regex.run(~r/^f\((.*?)\) ->/, source, capture: :all_but_first)
        arity = length(String.split(args, ",", trim: true))

        beam_file =
          "-module(bytecode_test_pausing).\n-export([f/#{arity}]).\n#{source}"
          |> compile_erlang()
          |> BeamFile.read()

        message = ":bytecode_test_pausing.f/#{arity} can pause, so it has to be in :pausable_mfas"

        assert_raise ArgumentError, message, fn -> compile(beam_file) end

        opts = [pausable_mfas: MapSet.new([{:bytecode_test_pausing, :f, arity}])]
        assert compile(beam_file, families(), opts) =~ "definePausableFunction"
      end
    end

    test "raises for each instruction that calls a fun" do
      for instruction <- [{:call_fun, 1}, {:call_fun2, {:atom, :safe}, 1, {:x, 1}}] do
        function = %{
          name: :f,
          arity: 2,
          entry: 2,
          fail: 1,
          location: nil,
          body: [instruction, :return]
        }

        beam_file = %BeamFile{
          module: :m,
          exports: MapSet.new([{:f, 2}]),
          functions: [function]
        }

        assert_raise ArgumentError,
                     ":m.f/2 can pause, so it has to be in :pausable_mfas",
                     fn -> compile(beam_file) end
      end
    end

    test "doesn't raise for a function that can pause and isn't compiled" do
      beam_file =
        """
        -module(bytecode_test_pausing_left_out).
        -export([f/1, g/1, h/1]).
        f(F) -> F(1).
        g(X) -> h(X).
        h(X) -> [X].
        """
        |> compile_erlang()
        |> BeamFile.read()

      assert compile(beam_file, families(), functions: MapSet.new(g: 1)) =~ ~s/"h", 1/
      assert compile(beam_file, families(), skip: MapSet.new(f: 1)) =~ ~s/"h", 1/
    end

    test "raises for a skipped function" do
      assert_raise ArgumentError,
                   ":pausable_test.b/1 is in the pausable set, but it's skipped, so it has no " <>
                     "pausable version",
                   fn ->
                     compile_source(@source,
                       skip: MapSet.new(b: 1),
                       pausable_mfas: MapSet.new([{:pausable_test, :b, 1}])
                     )
                   end
    end

    test "raises for a bad function that's left out of the output too" do
      assert_raise ArgumentError,
                   ":pausable_test.b/1 is in the pausable set, but it's skipped, so it has no " <>
                     "pausable version",
                   fn ->
                     compile_source(@source,
                       functions: MapSet.new(t: 1),
                       skip: MapSet.new(b: 1),
                       pausable_mfas: MapSet.new([{:pausable_test, :b, 1}])
                     )
                   end
    end

    test "enters an external function of the set through the module proxy" do
      js =
        compile_source(@source,
          functions: MapSet.new(c: 1, d: 1),
          external: MapSet.new(b: 1),
          pausable_mfas:
            MapSet.new([
              {:pausable_test, :b, 1},
              {:pausable_test, :c, 1},
              {:pausable_test, :d, 1}
            ])
        )

      refute js =~ ~s/"pausable_test", "b"/

      # The body call of d/1
      assert js =~ ~r/S\.push\(p, \d+\); return Erlang_Pausable_Test\["b\/1"\]\.entry;/

      # The tail call of c/1
      assert js =~ ~s/X[0] = x0; $.dropFrame(); return Erlang_Pausable_Test["b\/1"].entry;/
    end

    test "raises for an external function that's skipped too" do
      external = MapSet.new(b: 1)

      assert_raise ArgumentError,
                   ":pausable_test.b/1 is in the pausable set, but it's skipped, so it has no " <>
                     "pausable version",
                   fn ->
                     compile_source(@source,
                       external: external,
                       skip: external,
                       pausable_mfas: MapSet.new([{:pausable_test, :b, 1}])
                     )
                   end
    end

    test "raises for an external BIF" do
      {:lists, binary, _file} = :code.get_object_code(:lists)

      assert_raise ArgumentError,
                   ":lists.member/2 is in the pausable set, but it's a BIF, so it has no " <>
                     "pausable version",
                   fn ->
                     binary
                     |> BeamFile.read()
                     |> compile(families(),
                       functions: MapSet.new(reverse: 1),
                       external: MapSet.new(member: 2),
                       pausable_mfas: MapSet.new([{:lists, :member, 2}])
                     )
                   end
    end

    test "raises for a BIF, skipped or not" do
      {:lists, binary, _file} = :code.get_object_code(:lists)
      beam_file = BeamFile.read(binary)

      for skip <- [MapSet.new(), MapSet.new(member: 2)] do
        assert_raise ArgumentError,
                     ":lists.member/2 is in the pausable set, but it's a BIF, so it has no " <>
                       "pausable version",
                     fn ->
                       compile(beam_file, families(),
                         functions: MapSet.new(reverse: 1),
                         skip: skip,
                         pausable_mfas: MapSet.new([{:lists, :member, 2}])
                       )
                     end
      end
    end

    test "raises for a table lookup of :unicode_util" do
      {:unicode_util, binary, _file} = :code.get_object_code(:unicode_util)

      assert_raise ArgumentError,
                   ":unicode_util.lookup_category/1 is in the pausable set, but it's a Unicode " <>
                     "table lookup, which can't pause",
                   fn ->
                     binary
                     |> BeamFile.read()
                     |> compile(families(),
                       functions: MapSet.new(lookup_category: 1),
                       pausable_mfas: MapSet.new([{:unicode_util, :lookup_category, 1}])
                     )
                   end
    end
  end

  describe "compile/3 with pausable functions that call each other" do
    @source """
    -module(group_test).
    -export([a/1, b/2, c/1]).
    a([]) -> done;
    a([H | T]) -> b(T, H).
    c(X) -> X.
    b(T, _H) -> a(T).
    """

    # Every function of the module is in the pausable set, unless the options say otherwise.
    # module_info/0,1, which erlc adds, are left out.
    defp compile_groups(source, opts \\ []) do
      beam_file =
        source
        |> read_source()
        |> Map.update!(:functions, fn functions ->
          Enum.reject(functions, &(&1.name == :module_info))
        end)

      pausable_mfas =
        MapSet.new(beam_file.functions, &{beam_file.module, &1.name, &1.arity})

      compile(
        beam_file,
        families(),
        Keyword.merge([pausable_mfas: pausable_mfas, stacktraces?: false], opts)
      )
    end

    # The JS names of the functions the JS defines, in order.
    defp function_names(js) do
      ~r/^const (f\d+g?) = /m
      |> Regex.scan(js, capture: :all_but_first)
      |> List.flatten()
    end

    test "puts the code of the functions in one JS function" do
      assert compile_groups(@source) ==
               normalize_newlines("""
               (() => {
               const m = "group_test";
               const $ = ERTS.scheduler, X = $.state.x;
               const c0 = Type.atom("done");
               const f0g = function p(S, label) {
               let x0 = X[0], x1 = X[1];
               body: for (;;) {
               switch (label) {
               case 2:
               if (!(Type.isNonemptyList(x0))) {label = 3; continue body;}
               {const l = x0; x1 = Type.listHead(l); x0 = Type.listTail(l);}
               {label = 5; continue body;}
               case 3:
               if (!(Type.isEmptyList(x0))) return Interpreter.raiseFunctionClause(m, "a", [x0]);
               x0 = c0;
               X[0] = x0; return S.pop();
               case 5:
               {label = 2; continue body;}
               }
               }
               };
               const f0 = Interpreter.definePausableFunction(m, "a", 1, (S) => f0g(S, 2));
               const f2 = Interpreter.definePausableFunction(m, "b", 2, (S) => f0g(S, 5));
               const f1 = Interpreter.definePausableFunction(m, "c", 1, function p(S) {
               let x0 = X[0];
               X[0] = x0; return S.pop();
               });
               })();
               """)
    end

    test "declares the args of the highest arity and the registers of all functions" do
      js =
        compile_groups("""
        -module(group_test).
        -export([a/1, b/3, id/1]).
        a([]) -> [];
        a([H | T]) -> X = id(H), [X | b(T, H, X)].
        b(X, Y, Z) -> A = id(X), B = id(Y), {A, B, Y, Z, a(X)}.
        id(X) -> X.
        """)

      assert js =~
               ~r/const f0g = function p\(S, label\) {\nlet x0 = X\[0\], x1 = X\[1\], x2 = X\[2\], y0, y1, y2, y3;\n/
    end

    test "makes a non-tail call between the functions a jump and each return go on in place" do
      js =
        compile_groups("""
        -module(group_test).
        -export([a/1, b/2]).
        a([]) -> done;
        a([H | T]) -> [H | b(T, H)].
        b([], H) -> H;
        b(T, _H) -> a(T).
        """)

      assert function_names(js) == ["f0g", "f0", "f1"]
      assert [_match, entry] = Regex.run(~r/"b", 2, \(S\) => f0g\(S, (\d+)\)/, js)

      assert js =~
               ~r/^S\.push\(y0, p, (\d+)\); {label = #{entry}; continue body;}\ncase \1:\ny0 = S\.pop\(\);$/m

      # b/2 makes no non-tail call, but a/1 can be its caller. No return is a plain one.
      in_place =
        "{ const l = S.pop(); if (S[S.length - 1] === p) { S.pop(); label = l; continue body; } " <>
          "X[0] = x0; return l; }"

      assert length(String.split(js, in_place)) - 1 == 3
      refute js =~ "return S.pop();"
      refute js =~ ".entry"
    end

    test "keeps the plain return with only tail calls between the functions" do
      js = compile_groups(@source)

      assert function_names(js) == ["f0g", "f0", "f2", "f1"]
      assert js =~ "return S.pop();"
      refute js =~ "=== p"
    end

    # Labels 1 and 4 are the fail labels, which have no case. In the bytecode, c/1 has the labels
    # between those of a/1 and b/2. The labels of split calls go on from the highest one.
    test "numbers the cases without the labels of the functions between them" do
      js =
        compile_groups("""
        -module(group_test).
        -export([a/1, b/2, c/1]).
        a([]) -> done;
        a([H | T]) -> b(T, c(H)).
        c(1) -> one;
        c(2) -> two;
        c(X) -> X.
        b(T, _H) -> a(T).
        """)

      assert [_before, group_js, _entries] = String.split(js, ~r/^(const f0g = .*|};)$/m)

      cases =
        ~r/^case (\d+):$/m
        |> Regex.scan(group_js, capture: :all_but_first)
        |> List.flatten()

      assert Enum.sort(cases) == ["2", "3", "5", "6"]
    end

    test "lists the functions that go on at a label of a split call, with the first one of each" do
      js =
        compile_groups("""
        -module(group_test).
        -export([a/1, b/1, c/1, id/1]).
        a(X) -> [b(id(X)), id(X)].
        b(X) -> c(X).
        c(X) -> [a(id(X))].
        id(X) -> X.
        """)

      # Each function has the labels from its first one up to the next one's. b/1 has none.
      assert [_match, a_label, c_label] =
               Regex.run(~r/^f0g\.members = \[\[(\d+), f0\], \[(\d+), f2\]\];$/m, js)

      [_before, after_c] = String.split(js, ~r/^case #{c_label}:$/m)
      [_start, rest] = String.split(js, ~r/^case #{a_label}:$/m)

      assert rest =~ "case #{c_label}:"
      refute after_c =~ "case #{a_label}:"
      assert String.to_integer(a_label) < String.to_integer(c_label)
    end

    test "has no list when no function goes on at a label of a split call" do
      refute compile_groups(@source) =~ "members"
    end

    test "leaves them apart with client stacktraces on" do
      js = compile_groups(@source, stacktraces?: true)

      assert function_names(js) == ["f0", "f1", "f2"]
      assert js =~ ~s/"a", 1, function p(S, label = 2) {/
      assert js =~ ~s/"b", 2, function p(S) {/
    end

    test "leaves out a function with a try" do
      source = """
      -module(group_test).
      -export([a/1, b/1, c/1]).
      a(X) -> b(X).
      b([X]) -> a(X);
      b(X) -> c(X).
      c(X) -> try a(X) catch _:_ -> X end.
      """

      js = compile_groups(source)
      assert function_names(js) == ["f0g", "f0", "f1", "f2"]
      assert js =~ ~r/"c", 1, function p\(S, label = \d+, thrown\) {/

      # Without the direct calls between a/1 and b/1 the only cycle goes through c/1.
      no_cycle_js =
        source
        |> String.replace("b([X]) -> a(X);", "")
        |> compile_groups()

      assert function_names(no_cycle_js) == ["f0", "f1", "f2"]
    end

    test "leaves them apart when one isn't in the pausable set" do
      js =
        compile_groups(@source,
          pausable_mfas: MapSet.new([{:group_test, :a, 1}, {:group_test, :c, 1}])
        )

      assert function_names(js) == ["f0", "f1", "f2"]
    end
  end

  describe "compile/3 with :stacktraces?" do
    # The -file attribute gives the functions the path of a source file, as in an Erlang dep.
    @source ~S"""
    -module(location_test).
    -file("/home/me/app/location_test.erl", 1).
    -export([run/2, catch_badmatch/1, catch_error/1, catch_undef/1, catch_tail_error/1,
             catch_function_clause/1]).

    run(F, M) ->
        A = local(M),
        B = lists:last([A]),
        C = F(B),
        self() ! C,
        D = <<C:8, (maps:size(M)):8>>,
        E = map_get(key, M),
        case E of
            D -> erlang:error(same);
            _ -> tail(E)
        end.

    local(#{key := V}) -> V.

    tail(X) -> local(#{key => X}).

    catch_badmatch(X) ->
        try {ok, _} = X, ok catch C:R:St -> {C, R, St} end.

    catch_error(X) ->
        try erlang:error({boom, X}), ok catch C:R:St -> {C, R, St} end.

    catch_undef(X) ->
        try location_test_missing:f(X), ok catch C:R:St -> {C, R, St} end.

    catch_tail_error(X) ->
        try tail_error(X), ok catch C:R:St -> {C, R, St} end.

    tail_error(X) -> raise(X).

    raise(X) -> erlang:error({tail, X}).

    catch_function_clause(X) ->
        try local(X), ok catch C:R:St -> {C, R, St} end.
    """

    @location_marks ["Interpreter.setFrameLocation(", "Interpreter.markTailCall(", ".erl"]

    # run/2 calls a fun, so it's always pausable.
    defp compile_locations(opts) do
      opts = Keyword.put_new(opts, :pausable_mfas, MapSet.new([{:location_test, :run, 2}]))

      @source
      |> compile_erlang()
      |> BeamFile.read()
      |> compile(families(), opts)
    end

    defp location_marks(js), do: Enum.filter(@location_marks, &String.contains?(js, &1))

    defp location_mfas do
      beam_file =
        @source
        |> compile_erlang()
        |> BeamFile.read()

      MapSet.new(beam_file.functions, &{:location_test, &1.name, &1.arity})
    end

    test "off leaves out the locations" do
      js = compile_locations(stacktraces?: false)

      assert js =~
               ~s/Interpreter.raiseFunctionClause(m, "local", [x0]);/

      assert location_marks(js) == []
    end

    # A tail call of a pausable function to another one drops the frame, so it marks nothing.
    test "off leaves out the locations in pausable code" do
      opts = [pausable_mfas: location_mfas()]

      assert [stacktraces?: true]
             |> Enum.concat(opts)
             |> compile_locations()
             |> location_marks() == ["Interpreter.setFrameLocation(", ".erl"]

      js = compile_locations([{:stacktraces?, false} | opts])

      assert js =~ ~s/Interpreter.definePausableFunction(m, "run", 2, /
      assert location_marks(js) == []
    end

    test "on writes the locations" do
      js = compile_locations(stacktraces?: true)

      assert location_marks(js) == @location_marks
      assert js =~ ~s/"local", [x0], "\/home\/me\/app\/location_test.erl", /
    end

    # The numbers in the locations a function's code writes, 0 for a location without one.
    defp sites(js, name) do
      [code] = Regex.run(~r/"#{name}", 1, .*?\n}(?:, false)?\);\n/s, js)

      ~r/Interpreter\.(?:setFrameLocation|markTailCall)\("m\.erl", (\d+)(?:, (\d+))?\);/
      |> Regex.scan(code, capture: :all_but_first)
      |> Enum.map(fn
        [line] -> {String.to_integer(line), 0}
        [line, site] -> {String.to_integer(line), String.to_integer(site)}
      end)
    end

    test "on numbers the instructions of a function on the same line" do
      function = fn name, entry, body ->
        %{
          name: name,
          arity: 1,
          entry: entry,
          fail: entry - 1,
          location: {~c"m.erl", 1},
          body: body
        }
      end

      line = &{:line, [{:location, ~c"m.erl", &1}]}
      call = {:call, 1, {:m, :h, 1}}

      # The second call is after a tail call, which writes a location only when h/1 isn't pausable.
      f_body = [
        line.(2),
        {:test, :is_atom, {:f, 3}, [{:x, 0}]},
        call,
        {:call_only, 1, {:m, :h, 1}},
        {:label, 3},
        {:move, {:x, 0}, {:x, 1}},
        call,
        line.(3),
        call,
        line.(2),
        call,
        :return
      ]

      beam_file = %BeamFile{
        module: :m,
        exports: MapSet.new(f: 1, g: 1),
        functions: [
          function.(:f, 2, [{:allocate, 0, 1} | f_body]),
          function.(:g, 11, [line.(2), call, :return]),
          function.(:h, 21, [:return])
        ]
      }

      plain = compile(beam_file, families(), [])

      pausable =
        compile(beam_file, families(),
          pausable_mfas: MapSet.new([{:m, :f, 1}, {:m, :g, 1}, {:m, :h, 1}])
        )

      assert sites(plain, "f") == [{2, 1}, {2, 2}, {2, 4}, {3, 0}, {2, 5}]
      assert sites(pausable, "f") == [{2, 1}, {2, 4}, {3, 0}, {2, 5}]

      assert sites(plain, "g") == [{2, 0}]
      assert sites(pausable, "g") == [{2, 0}]
    end

    test "is on by default" do
      assert compile_locations([]) == compile_locations(stacktraces?: true)
    end

    @tag :tmp_dir
    test "off raises the same errors, without the file and line of a function_clause", %{
      tmp_dir: tmp_dir
    } do
      binary = compile_erlang(@source)

      calls = [
        catch_badmatch: [1],
        catch_error: [1],
        catch_undef: [1],
        catch_tail_error: [1],
        catch_function_clause: [1]
      ]

      on = run_js(binary, calls, tmp_dir, stacktraces?: true)
      off = run_js(binary, calls, tmp_dir, stacktraces?: false)

      {on_function_clause, on_others} = List.pop_at(on, -1)
      {off_function_clause, off_others} = List.pop_at(off, -1)

      assert [
               ok: {:error, {:badmatch, 1}, _badmatch_stacktrace},
               ok: {:error, {:boom, 1}, _error_stacktrace},
               ok: {:error, :undef, _undef_stacktrace},
               ok: {:error, {:tail, 1}, _tail_stacktrace}
             ] = on_others

      assert off_others == on_others

      assert {:ok, {:error, :function_clause, [{:location_test, :local, [1], location} | rest]}} =
               on_function_clause

      assert [file: ~c"/home/me/app/location_test.erl", line: line] = location
      assert is_integer(line)

      assert off_function_clause ==
               {:ok, {:error, :function_clause, [{:location_test, :local, [1], []} | rest]}}
    end

    @tag :tmp_dir
    test "off names the function that raised with erlang:error/1,2,3", %{tmp_dir: tmp_dir} do
      binary =
        compile_erlang("""
        -module(raiser_test).
        -export([error_1/1, error_2/1, error_2_none/1, error_3/2, error_3_none/2, lambda/1,
                 non_tail/1]).
        error_1(X) -> erlang:error(X).
        error_2(X) -> erlang:error(X, [X]).
        error_2_none(X) -> erlang:error(X, none).
        error_3(X, Y) -> erlang:error(X, [X, Y], [{error_info, \#{cause => Y}}]).
        error_3_none(X, Y) -> erlang:error(X, none, [{error_info, \#{cause => Y}}]).
        lambda(X) -> F = fun(Y) -> erlang:error({X, Y}) end, F(b).
        non_tail(X) -> {erlang:error(X)}.
        """)

      calls = [
        error_1: [:function_clause],
        error_1: [:undef],
        error_2: [:function_clause],
        error_2_none: [:undef],
        error_3: [:badarg, :b],
        error_3_none: [:badarg, :b],
        lambda: [:a],
        non_tail: [:a]
      ]

      raising_frames = fn results ->
        Enum.map(results, fn {:error, :error, reason,
                              [{module, function, arity_or_args, location} | _rest]} ->
          {reason, module, function, arity_or_args, location[:error_info]}
        end)
      end

      js_results =
        run_js_with_stacktrace(binary, calls, tmp_dir, stacktraces: false, stacktraces?: false)

      beam_results = run_beam_with_stacktrace(binary, calls)

      assert raising_frames.(js_results) == raising_frames.(beam_results)
    end

    @tag :tmp_dir
    test "off names the OTP function that raised", %{tmp_dir: tmp_dir} do
      {:maps, binary, _file} = :code.get_object_code(:maps)

      assert [{:error, :error, :badarg, [{:maps, :intersect_with, args, _location}]}] =
               run_js_with_stacktrace(
                 binary,
                 [intersect_with: [:a, %{}, %{}]],
                 tmp_dir,
                 stacktraces: false,
                 stacktraces?: false
               )

      assert args == [:a, %{}, %{}]
    end
  end

  describe "list_calls/2" do
    test "local call" do
      assert calls("""
             -export([f/1]).
             f(X) -> Y = g(X), [Y | g(Y)].
             g([X | T]) -> [X | g(T)];
             g(X) -> X.
             """) == %{{:f, 1} => [{:local, {:g, 1}}], {:g, 1} => [{:local, {:g, 1}}]}
    end

    test "local tail call" do
      assert calls("""
             -export([f/1]).
             f(X) -> g([X]).
             g([X | T]) -> {X, T}.
             """)[{:f, 1}] == [{:local, {:g, 1}}]
    end

    test "self tail call, which is compiled to a jump" do
      assert calls("""
             -export([f/1]).
             f([_ | T]) -> f(T);
             f([]) -> ok.
             """) == %{{:f, 1} => []}
    end

    test "external call of the module itself and of a module named local" do
      assert calls("""
             -export([f/0, g/0]).
             f() -> calls_test:g().
             g() -> local:g().
             """) == %{{:f, 0} => [{:calls_test, :g, 0}], {:g, 0} => [{:local, :g, 0}]}
    end

    test "external call" do
      assert calls("""
             -export([f/1, g/1]).
             f(X) -> [lists:reverse(X)].
             g(X) -> 'Elixir.Enum':reverse(X).
             """) == %{{:f, 1} => [{:lists, :reverse, 1}], {:g, 1} => [{Enum, :reverse, 1}]}
    end

    test "local function the BEAM implements in C" do
      functions = [
        %{@g | name: :abs, arity: 1, body: [:return]},
        function([{:call_only, 1, {:erlang, :abs, 1}}]),
        %{@g | name: :h, body: [{:make_fun3, {:erlang, :abs, 1}, 0, 0, {:x, 0}, {:list, []}}]}
      ]

      beam_file = %BeamFile{module: :erlang, exports: MapSet.new(), functions: functions}
      calls = MapSet.new([{:erlang, :abs, 1}])

      assert list_calls(beam_file) == %{{:g, 0} => calls, {:h, 0} => calls}
    end

    test "BIF in a body and in a guard" do
      assert calls("""
             -export([f/1, g/2, h/0]).
             f(X) -> element(1, X).
             g(M, K) when is_map_key(K, M) -> yes;
             g(_, _) -> no.
             h() -> self().
             """) == %{
               {:f, 1} => [{:erlang, :element, 2}],
               {:g, 2} => [{:erlang, :is_map_key, 2}],
               {:h, 0} => [{:erlang, :self, 0}]
             }
    end

    test "gc_bif in a body and in a guard" do
      assert calls("""
             -export([f/1, g/1, h/1]).
             f(X) -> X + 1.
             g(X) when length(X) > 2 -> yes;
             g(_) -> no.
             h(X) -> byte_size(X).
             """) == %{
               {:f, 1} => [{:erlang, :+, 2}],
               {:g, 1} => [{:erlang, :length, 1}],
               {:h, 1} => [{:erlang, :byte_size, 1}]
             }
    end

    test "apply with a module or function known at run time only" do
      apply_calls = [{:erlang, :apply, 3}]

      assert calls("""
             -export([f/2, g/2]).
             f(M, X) -> [M:run(X)].
             g(F, X) -> lists:F(X).
             """) == %{{:f, 2} => apply_calls, {:g, 2} => apply_calls}
    end

    test "apply with an args list of unknown length" do
      apply_calls = [{:erlang, :apply, 3}]

      assert calls("""
             -export([f/3, g/3, h/2]).
             f(M, F, Args) -> [apply(M, F, Args)].
             g(M, F, Args) -> apply(M, F, Args).
             h(F, Args) -> apply(F, Args).
             """) == %{
               {:f, 3} => apply_calls,
               {:g, 3} => apply_calls,
               {:h, 2} => [{:erlang, :apply, 2}]
             }
    end

    test "spawn/3 with the module, the function and the args list written out" do
      assert calls("""
             -export([body/1, tail/1, own_module/1]).
             body(X) -> [spawn(m, w, [X])].
             tail(X) -> spawn(m, w, [X]).
             own_module(X) -> spawn(calls_test, body, [X]).
             """) == %{
               {:body, 1} => [{:erlang, :spawn, 3}, {:m, :w, 1}],
               {:tail, 1} => [{:erlang, :spawn, 3}, {:m, :w, 1}],
               {:own_module, 1} => [{:calls_test, :body, 1}, {:erlang, :spawn, 3}]
             }
    end

    test "each spawn function with the module, the function and the args list written out" do
      calls =
        calls("""
        -export([spawn_link_3/1, spawn_monitor_3/1, spawn_opt_4/1, spawn_request_3/1]).
        -export([spawn_request_4_options/1, spawn_request_4_node/1, spawn_4/1, spawn_link_4/1]).
        -export([spawn_monitor_4/1, spawn_opt_5/1, spawn_request_5/1]).
        spawn_link_3(X) -> spawn_link(m, w, [X]).
        spawn_monitor_3(X) -> spawn_monitor(m, w, [X]).
        spawn_opt_4(X) -> spawn_opt(m, w, [X], [link]).
        spawn_request_3(X) -> spawn_request(m, w, [X]).
        spawn_request_4_options(X) -> spawn_request(m, w, [X], [link]).
        spawn_request_4_node(X) -> spawn_request(node(), m, w, [X]).
        spawn_4(X) -> spawn(node(), m, w, [X]).
        spawn_link_4(X) -> spawn_link(node(), m, w, [X]).
        spawn_monitor_4(X) -> spawn_monitor(node(), m, w, [X]).
        spawn_opt_5(X) -> spawn_opt(node(), m, w, [X], [link]).
        spawn_request_5(X) -> spawn_request(node(), m, w, [X], [link]).
        """)

      spawned =
        Map.new(calls, fn {{name, _arity}, function_calls} ->
          {name, for({:m, :w, arity} <- function_calls, do: arity)}
        end)

      assert spawned == %{
               spawn_link_3: [1],
               spawn_monitor_3: [1],
               spawn_opt_4: [1],
               spawn_request_3: [1],
               spawn_request_4_options: [1],
               spawn_request_4_node: [1],
               spawn_4: [1],
               spawn_link_4: [1],
               spawn_monitor_4: [1],
               spawn_opt_5: [1],
               spawn_request_5: [1]
             }
    end

    test "timer functions with the module, the function and the args list written out" do
      assert calls("""
             -export([once/2, interval/2, repeatedly/2, variable/2, no_mfa/1]).
             once(T, X) -> timer:apply_after(T, m, w, [X]).
             interval(T, X) -> [timer:apply_interval(T, m, w, [X])].
             repeatedly(T, X) -> timer:apply_repeatedly(T, m, w, [X, a]).
             variable(T, M) -> timer:apply_after(T, M, w, []).
             no_mfa(F) -> timer:apply_after(5, F, [m, w, []]).
             """) == %{
               {:once, 2} => [{:m, :w, 1}, {:timer, :apply_after, 4}],
               {:interval, 2} => [{:m, :w, 1}, {:timer, :apply_interval, 4}],
               {:repeatedly, 2} => [{:m, :w, 2}, {:timer, :apply_repeatedly, 4}],
               {:variable, 2} => [{:timer, :apply_after, 4}],
               {:no_mfa, 1} => [{:timer, :apply_after, 3}]
             }
    end

    test "args lists of a spelled-out spawn/3" do
      calls =
        calls("""
        -export([empty/0, literal/0, variables/3, computed/2, literal_tail/1, tuples/2]).
        empty() -> spawn(m, w, []).
        literal() -> spawn(m, w, [1, a]).
        variables(X, Y, Z) -> spawn(m, w, [Z, X, Y]).
        computed(X, Y) -> spawn(m, w, [X + 1, n:g(Y), X]).
        literal_tail(X) -> spawn(m, w, [X, a, b]).
        tuples(X, Y) -> spawn(m, w, [{a, X}, {b, Y}]).
        """)

      spawned =
        Map.new(calls, fn {{name, _arity}, function_calls} ->
          {name, for({:m, :w, arity} <- function_calls, do: arity)}
        end)

      assert spawned == %{
               empty: [0],
               literal: [2],
               variables: [3],
               computed: [3],
               literal_tail: [3],
               tuples: [2]
             }
    end

    test "spelled-out spawn/3 in a try and in a catch" do
      assert calls("""
             -export([f/1, g/1, h/2]).
             f(X) -> try spawn(m, w, [X]) catch _:_ -> ok end.
             g(X) -> catch spawn(m, w, [X]).
             h(F, X) -> try F(), spawn(m, w, [X]) catch _:_ -> ok end.
             """) == %{
               {:f, 1} => [{:erlang, :spawn, 3}, {:m, :w, 1}],
               {:g, 1} => [{:erlang, :spawn, 3}, {:m, :w, 1}],
               {:h, 2} => [{:erlang, :spawn, 3}, {:m, :w, 1}]
             }
    end

    test "spelled-out spawn/3 with values the function's arguments were matched with" do
      assert calls("""
             -export([module/1, function/2, empty/3, literal/3]).
             module(m) -> spawn(m, w, []).
             function(_, w) -> spawn(m, w, []).
             empty(_, _, []) -> spawn(m, w, []).
             literal(_, _, [a]) -> spawn(m, w, [a]).
             """) == %{
               {:module, 1} => [{:erlang, :spawn, 3}, {:m, :w, 0}],
               {:function, 2} => [{:erlang, :spawn, 3}, {:m, :w, 0}],
               {:empty, 3} => [{:erlang, :spawn, 3}, {:m, :w, 0}],
               {:literal, 3} => [{:erlang, :spawn, 3}, {:m, :w, 1}]
             }
    end

    test "spawn/3 with a module, function or args list known at run time only" do
      spawn_calls = [{:erlang, :spawn, 3}]

      assert calls("""
             -export([module/2, function/2, args/1, tail/2, branches/1]).
             module(M, X) -> spawn(M, w, [X]).
             function(F, X) -> spawn(m, F, [X]).
             args(Args) -> spawn(m, w, Args).
             tail(X, T) -> spawn(m, w, [X | T]).
             branches(X) ->
               case X of
                 a -> M = m;
                 _ -> M = n
               end,
               spawn(M, w, [X]).
             """) == %{
               {:module, 2} => spawn_calls,
               {:function, 2} => spawn_calls,
               {:args, 1} => spawn_calls,
               {:tail, 2} => spawn_calls,
               {:branches, 1} => spawn_calls
             }
    end

    test "several spawn/3 calls in one function" do
      assert calls("""
             -export([f/1, g/2]).
             f(X) -> spawn(m, u, [X]), spawn(m, v, [X, X]), spawn(m, w, []).
             g(F, X) -> spawn(m, w, [X]), spawn(m, F, [X, X]).
             """) == %{
               {:f, 1} => [{:erlang, :spawn, 3}, {:m, :u, 1}, {:m, :v, 2}, {:m, :w, 0}],
               {:g, 2} => [{:erlang, :spawn, 3}, {:m, :w, 1}]
             }
    end

    test "hibernate/3 with the module, the function and the args list written out" do
      assert calls("""
             -export([body/1, tail/1, args/1]).
             body(X) -> [erlang:hibernate(m, w, [X])].
             tail(X) -> erlang:hibernate(m, w, [X]).
             args(Args) -> erlang:hibernate(m, w, Args).
             """) == %{
               {:body, 1} => [{:erlang, :hibernate, 3}, {:m, :w, 1}],
               {:tail, 1} => [{:erlang, :hibernate, 3}, {:m, :w, 1}],
               {:args, 1} => [{:erlang, :hibernate, 3}]
             }
    end

    test "wrappers of spawn/3 and hibernate/3 with the function written out" do
      assert calls("""
             -export([proc_lib_spawn/1, proc_lib/1, process/1]).
             proc_lib_spawn(X) -> proc_lib:spawn(m, w, [X]).
             proc_lib(X) -> proc_lib:hibernate(m, w, [X]).
             process(X) -> 'Elixir.Process':hibernate(m, w, [X]).
             """) == %{
               {:proc_lib_spawn, 1} => [{:m, :w, 1}, {:proc_lib, :spawn, 3}],
               {:proc_lib, 1} => [{:m, :w, 1}, {:proc_lib, :hibernate, 3}],
               {:process, 1} => [{Process, :hibernate, 3}, {:m, :w, 1}]
             }
    end

    test "task, rpc and timer:tc calls with the module, the function and the args list written out" do
      assert calls("""
             -export([task/1, rpc/1, rpc_nodes/2, rpc_timeout/1, erpc/2, tc/1, start/1, args/1]).
             task(X) -> 'Elixir.Task':async(m, w, [X]).
             rpc(X) -> [rpc:call(node(), m, w, [X])].
             rpc_nodes(Nodes, X) -> rpc:multicall(Nodes, m, w, [X]).
             rpc_timeout(X) -> rpc:multicall(m, w, [X], 5000).
             erpc(Node, X) -> erpc:call(Node, m, w, [X, a], 5000).
             tc(X) -> timer:tc(m, w, [X]).
             start(X) -> proc_lib:start_link(m, w, [X], infinity, []).
             args(Args) -> rpc:call(node(), m, w, Args).
             """) == %{
               {:task, 1} => [{Task, :async, 3}, {:m, :w, 1}],
               {:rpc, 1} => [{:erlang, :node, 0}, {:m, :w, 1}, {:rpc, :call, 4}],
               {:rpc_nodes, 2} => [{:m, :w, 1}, {:rpc, :multicall, 4}],
               {:rpc_timeout, 1} => [{:m, :w, 1}, {:rpc, :multicall, 4}],
               {:erpc, 2} => [{:erpc, :call, 5}, {:m, :w, 2}],
               {:tc, 1} => [{:m, :w, 1}, {:timer, :tc, 3}],
               {:start, 1} => [{:m, :w, 1}, {:proc_lib, :start_link, 5}],
               {:args, 1} => [{:erlang, :node, 0}, {:rpc, :call, 4}]
             }
    end

    # erlc reads or computes the other arg after it builds the args list.
    test "calls with the args list written out and another arg from a tuple, a list, a map or a BIF" do
      assert calls("""
             -export([tuple/2, late_tuple/2, late_list/2, late_map/2, late_bif/2, late_gc_bif/2]).
             tuple(X, {_, N}) -> rpc:call(N, m, w, [X]).
             late_tuple(X, T) -> A = [X], {N, _} = T, rpc:call(N, m, w, A).
             late_list(X, L) -> A = [X], [_, N] = L, rpc:call(N, m, w, A).
             late_map(X, M) -> A = [X], \#{n := N} = M, rpc:call(N, m, w, A).
             late_bif(X, L) -> A = [X], rpc:call(hd(L), m, w, A).
             late_gc_bif(X, T) -> A = [X], timer:apply_after(T * 2, m, w, A).
             """) == %{
               {:tuple, 2} => [{:m, :w, 1}, {:rpc, :call, 4}],
               {:late_tuple, 2} => [{:erlang, :error, 1}, {:m, :w, 1}, {:rpc, :call, 4}],
               {:late_list, 2} => [{:erlang, :error, 1}, {:m, :w, 1}, {:rpc, :call, 4}],
               {:late_map, 2} => [{:erlang, :error, 1}, {:m, :w, 1}, {:rpc, :call, 4}],
               {:late_bif, 2} => [{:erlang, :hd, 1}, {:m, :w, 1}, {:rpc, :call, 4}],
               {:late_gc_bif, 2} => [{:erlang, :*, 2}, {:m, :w, 1}, {:timer, :apply_after, 4}]
             }
    end

    test "calls that take the module, the function and the args list in a tuple" do
      assert calls("""
             -export([dispatch/2, dispatch_swapped/3, literal/1, dispatch_fun/2, pmap/2, pmap_args/2, eval/1]).
             dispatch(R, X) -> 'Elixir.Registry':dispatch(R, k, {m, w, [X]}).
             dispatch_swapped(K, R, X) -> 'Elixir.Registry':dispatch(R, K, {m, w, [X]}).
             literal(R) -> 'Elixir.Registry':dispatch(R, k, {m, w, [a]}, []).
             dispatch_fun(R, F) -> 'Elixir.Registry':dispatch(R, k, F).
             pmap(X, L) -> rpc:pmap({m, w}, [X, a], L).
             pmap_args(Args, L) -> rpc:pmap({m, w}, Args, L).
             eval(X) -> rpc:parallel_eval([{m, w, [X]}, {m, v, [X, {X}]}, {m, u, []}]).
             """) == %{
               {:dispatch, 2} => [{Registry, :dispatch, 3}, {:m, :w, 2}],
               {:dispatch_swapped, 3} => [{Registry, :dispatch, 3}, {:m, :w, 2}],
               {:literal, 1} => [{Registry, :dispatch, 4}, {:m, :w, 2}],
               {:dispatch_fun, 2} => [{Registry, :dispatch, 3}],
               {:pmap, 2} => [{:m, :w, 3}, {:rpc, :pmap, 3}],
               {:pmap_args, 2} => [{:rpc, :pmap, 3}],
               {:eval, 1} => [{:m, :u, 0}, {:m, :v, 2}, {:m, :w, 1}, {:rpc, :parallel_eval, 1}]
             }
    end

    test "the functions gen starts OTP's servers in" do
      gen_calls = stdlib_calls(:gen)

      assert {:gen, :init_it, 6} in gen_calls[{:do_spawn, 5}]
      assert {:gen, :init_it, 7} in gen_calls[{:do_spawn, 6}]
    end

    test "the function proc_lib:hibernate/3 wakes up in" do
      assert stdlib_calls(:proc_lib)[{:hibernate, 3}] ==
               MapSet.new([{:erlang, :hibernate, 3}, {:proc_lib, :wake_up, 3}])
    end

    test "functions that can pause" do
      assert calls("""
             -export([applies/3, calls_fun/1, hibernates/0, receives/1, waits/1, yields/0]).
             applies(M, F, Args) -> lists:reverse(apply(M, F, Args)).
             calls_fun(F) -> lists:reverse(F(1)).
             hibernates() -> erlang:hibernate(), lists:reverse([1]).
             receives(X) -> receive {X, Y} -> lists:reverse(Y) after 0 -> lists:max(X) end.
             waits(T) -> receive after T -> lists:max([T]) end.
             yields() -> erlang:yield(), lists:max([1]).
             """) == %{
               {:applies, 3} => [{:erlang, :apply, 3}, {:lists, :reverse, 1}],
               {:calls_fun, 1} => [{:lists, :reverse, 1}],
               {:hibernates, 0} => [{:erlang, :hibernate, 0}, {:lists, :reverse, 1}],
               {:receives, 1} => [{:lists, :max, 1}, {:lists, :reverse, 1}],
               {:waits, 1} => [{:lists, :max, 1}],
               {:yields, 0} => [{:erlang, :yield, 0}, {:lists, :max, 1}]
             }
    end

    test "fun call" do
      assert calls("""
             -export([f/1, g/1]).
             f(F) -> [F(1)].
             g(F) -> F(1).
             """) == %{{:f, 1} => [], {:g, 1} => []}
    end

    test "lambda, recorded with its env values in the arity" do
      assert calls("""
             -export([f/1]).
             f(X) -> fun(Y) -> {X, Y} end.
             """) == %{{:f, 1} => [{:local, {:"-f/1-fun-0-", 2}}], {:"-f/1-fun-0-", 2} => []}
    end

    test "external fun constant shared by two functions" do
      assert calls("""
             -export([f/0, g/0]).
             f() -> fun lists:reverse/1.
             g() -> fun lists:reverse/1.
             """) == %{{:f, 0} => [{:lists, :reverse, 1}], {:g, 0} => [{:lists, :reverse, 1}]}
    end

    test "external funs nested in a constant" do
      assert calls("""
             -export([f/0]).
             f() ->
               [{a, fun lists:reverse/1},
                \#{fun lists:last/1 => [x | fun maps:keys/1]}].
             """) == %{{:f, 0} => [{:lists, :last, 1}, {:lists, :reverse, 1}, {:maps, :keys, 1}]}
    end

    test "errors raised by the compiled code" do
      error_calls = [{:erlang, :error, 1}]

      assert calls("""
             -export([badmatch/1, case_clause/1, if_clause/1, try_clause/1, badkey/1]).
             badmatch(X) -> {ok, Y} = X, Y.
             case_clause(X) -> case X of a -> b end.
             if_clause(X) -> if X =:= a -> b end.
             try_clause(X) -> try X of a -> b catch _:_ -> c end.
             badkey(X) when is_map(X) -> X\#{a := 1}.
             """) == %{
               {:badmatch, 1} => error_calls,
               {:case_clause, 1} => error_calls,
               {:if_clause, 1} => error_calls,
               {:try_clause, 1} => error_calls,
               {:badkey, 1} => error_calls
             }
    end

    test "badarith of float operations" do
      assert calls("""
             -export([f/2]).
             f(X, Y) when is_float(X), is_float(Y) -> X * Y + 1.0.
             """) == %{{:f, 2} => [{:erlang, :error, 1}]}
    end

    test "error_info formatter of a function raising with erlang:error/3" do
      assert calls("""
             -export([named/1, default/1, non_atom/1, runtime_map/1, no_error_call/0]).
             named(X) -> erlang:error(badarg, [X], [{error_info, \#{module => m, function => fmt}}]).
             default(X) -> erlang:error(badarg, [X], [{error_info, \#{}}]).
             non_atom(X) -> erlang:error(badarg, [X], [{error_info, \#{module => "m"}}]).
             runtime_map(X) -> erlang:error(badarg, [X], [{error_info, \#{cause => X}}]).
             no_error_call() -> [{error_info, \#{}}].
             """) == %{
               {:named, 1} => [{:erlang, :error, 3}, {:m, :fmt, 2}],
               {:default, 1} => [{:calls_test, :format_error, 2}, {:erlang, :error, 3}],
               {:non_atom, 1} => [{:erlang, :error, 3}],
               {:runtime_map, 1} => [{:calls_test, :format_error, 2}, {:erlang, :error, 3}],
               {:no_error_call, 0} => []
             }
    end

    test "error_info formatter named by a map built at runtime" do
      assert calls("""
             -export([named/1, runtime_module/2, no_error_call/1]).
             named(X) ->
               ErrorInfo = \#{cause => X, module => m, function => fmt},
               erlang:error(badarg, [X], [{error_info, ErrorInfo}]).
             runtime_module(X, M) -> erlang:error(badarg, [X], [{error_info, \#{module => M}}]).
             no_error_call(X) -> [{error_info, \#{cause => X}}].
             """) == %{
               {:named, 1} => [{:erlang, :error, 3}, {:m, :fmt, 2}],
               {:runtime_module, 2} => [{:erlang, :error, 3}],
               {:no_error_call, 1} => []
             }
    end

    test "error_info formatter named by a literal with a runtime option after it" do
      assert calls("""
             -export([f/2]).
             f(X, Y) ->
               erlang:error(badarg, [X], [{error_info, \#{module => m, cause => fun lists:last/1}}, {other, Y}]).
             """) == %{
               {:f, 2} => [{:erlang, :error, 3}, {:lists, :last, 1}, {:m, :format_error, 2}]
             }
    end

    test "error_info formatter named by an update of an unknown map" do
      calls =
        calls("""
        -export([both/2, module/2]).
        both(X, Info) ->
          erlang:error(badarg, [X], [{error_info, Info\#{module => m, function => fmt}}]).
        module(X, Info) -> erlang:error(badarg, [X], [{error_info, Info\#{module => m}}]).
        """)

      # An update of a term that isn't a map raises with erlang:error/1.
      assert calls == %{
               {:both, 2} => [{:erlang, :error, 1}, {:erlang, :error, 3}, {:m, :fmt, 2}],
               {:module, 2} => [{:erlang, :error, 1}, {:erlang, :error, 3}]
             }
    end

    test "error_info formatter named by a runtime map with a binary or a fun after it" do
      calls =
        calls("""
        -export([binary/2, function/2]).
        binary(X, Y) ->
          erlang:error(badarg, [X], [{error_info, \#{cause => X, module => m}}, {other, <<Y/binary>>}]).
        function(X, Y) ->
          erlang:error(badarg, [X], [{error_info, \#{cause => X, module => m}}, {other, fun() -> Y end}]).
        """)

      assert {:m, :format_error, 2} in calls[{:binary, 2}]
      assert {:m, :format_error, 2} in calls[{:function, 2}]
    end

    test "error_info formatter of an Erlang module, by default the module's own" do
      calls = stdlib_calls(:base64)[{:decode_binary, 6}]

      assert MapSet.member?(calls, {:base64, :format_error, 2})
    end

    test "error_info formatter of an Erlang module, named by the error_info" do
      calls = stdlib_calls(:lists)[{:seq, 3}]

      assert MapSet.member?(calls, {:erl_stdlib_errors, :format_error, 2})
    end

    test "error_info formatter of an Elixir module" do
      {_module, binary, _path} = :code.get_object_code(Module1)
      calls = list_calls(BeamFile.read(binary))

      assert MapSet.member?(calls[{:named_formatter, 1}], {:my_formatter_module, :fmt, 2})
      assert MapSet.member?(calls[{:default_formatter, 1}], {Module1, :format_error, 2})
      assert MapSet.member?(calls[{:runtime_map_formatter, 1}], {:my_formatter_module, :fmt, 2})
    end

    test "Elixir modules an Elixir module names by their alias atoms" do
      {_module, binary, _path} = :code.get_object_code(Module3)
      calls = list_calls(BeamFile.read(binary))

      named_modules =
        Map.new(calls, fn {function, function_calls} ->
          {function, for({:module, module} <- function_calls, do: module)}
        end)

      assert named_modules[{:literal_struct, 0}] == [Module2]
      assert named_modules[{:built_struct, 1}] == [Module2]
      assert named_modules[{:alias_argument, 1}] == [Module2]
      assert Enum.sort(named_modules[{:case_over_aliases, 1}]) == [Module1, Module2]
      assert named_modules[{:tagged_tuple, 1}] == [Module1]
      assert named_modules[{:own_module, 0}] == [Module3]
    end

    # The module's name is no constant of the function, but the fun still names the module.
    test "the module of a fun an Elixir module makes" do
      body = [{:make_fun3, {Module3, :g, 0}, 0, 7, {:x, 0}, {:list, []}}, :return]
      calls = list_calls(%{@beam_file | module: Module3, functions: [%{@f | body: body}, @g]})

      assert calls[{:f, 0}] == MapSet.new([{:local, {:g, 0}}, {:module, Module3}])
    end

    test "no modules an Erlang module names by their alias atoms" do
      calls = stdlib_calls(:elixir_erl_pass)

      refute Enum.any?(calls, fn {_function, function_calls} ->
               Enum.any?(function_calls, &match?({:module, _module}, &1))
             end)
    end

    test "module_info/0,1 of a module whose info a function asks for in another way" do
      assert calls("""
             -export([all/0, item/1, key/0, own_key/0, unknown_key/1, unknown_module/1]).
             all() -> erlang:get_module_info(lists).
             item(X) -> [erlang:get_module_info(lists, X)].
             key() -> 'Elixir.Enum':'__info__'(md5).
             own_key() -> 'Elixir.Enum':'__info__'(functions).
             unknown_key(K) -> 'Elixir.Enum':'__info__'(K).
             unknown_module(M) -> erlang:get_module_info(M).
             """) == %{
               {:all, 0} => [{:erlang, :get_module_info, 1}, {:lists, :module_info, 0}],
               {:item, 1} => [{:erlang, :get_module_info, 2}, {:lists, :module_info, 1}],
               {:key, 0} => [{Enum, :__info__, 1}, {Enum, :module_info, 1}],
               {:own_key, 0} => [{Enum, :__info__, 1}],
               {:unknown_key, 1} => [{Enum, :__info__, 1}, {Enum, :module_info, 1}],
               {:unknown_module, 1} => [{:erlang, :get_module_info, 1}]
             }
    end

    test "module_info/1 of a module whose __info__/1 a function makes a fun of or names" do
      assert calls("""
             -export([fun_of/1, named/0]).
             fun_of(L) -> lists:map(fun 'Elixir.Enum':'__info__'/1, L).
             named() -> timer:tc('Elixir.Enum', '__info__', [md5]).
             """) == %{
               {:fun_of, 1} => [
                 {Enum, :__info__, 1},
                 {Enum, :module_info, 1},
                 {:lists, :map, 2}
               ],
               {:named, 0} => [
                 {Enum, :__info__, 1},
                 {Enum, :module_info, 1},
                 {:timer, :tc, 3}
               ]
             }
    end

    test "no module_info/0,1 for the bodies of module_info/0,1 and __info__/1" do
      {_module, binary, _path} = :code.get_object_code(Module1)
      calls = list_calls(BeamFile.read(binary))

      for {function, info_arity} <- [
            {{:__info__, 1}, 2},
            {{:module_info, 0}, 1},
            {{:module_info, 1}, 2}
          ] do
        assert MapSet.member?(calls[function], {:erlang, :get_module_info, info_arity})
        refute MapSet.member?(calls[function], {Module1, :module_info, info_arity - 1})
      end
    end

    test "the functions a module's attributes hold captures of, for module_info/0,1 only" do
      base_calls = info_calls([])

      attributes = [
        direct: [&String.upcase/1],
        nested: [%{a: [{:b, &Enum.reverse/1}, (&Enum.count/1) | &Enum.sum/1]}],
        info_key: [&Enum.__info__/1]
      ]

      funs = [
        {String, :upcase, 1},
        {Enum, :reverse, 1},
        {Enum, :count, 1},
        {Enum, :sum, 1},
        {Enum, :__info__, 1},
        {Enum, :module_info, 1}
      ]

      calls = info_calls(attributes)

      for function <- [module_info: 0, module_info: 1] do
        assert calls[function] == Enum.into(funs, base_calls[function])
      end

      assert calls[{:f, 0}] == base_calls[{:f, 0}]
    end

    if NativeRecord.supported?() do
      test "the functions a native record in a module's attributes holds captures of" do
        record = NativeRecord.from_parts(:m, :point, true, x: [&String.upcase/1])
        calls = info_calls(custom: [record])

        assert MapSet.member?(calls[{:module_info, 0}], {String, :upcase, 1})
      end
    end

    test "the signs of the captures in a module's attributes and the import of a regex there" do
      calls = info_calls(custom: [&:io_lib.format/2, ~r/ab/E])[{:module_info, 0}]

      for call <- [{:io_lib, :format, 2}, {:option, :pretty_print}, {:re, :import, 1}] do
        assert MapSet.member?(calls, call)
      end
    end

    test "nothing for what isn't a capture in a module's attributes" do
      attributes = [behaviour: [Enum], custom: [{String, :upcase, 1}, {String, :upcase, ["a"]}]]

      assert info_calls(attributes) == info_calls([])
    end

    test "nothing for captures in attributes the client doesn't get" do
      attributes = [
        __hologram_anything__: [&String.upcase/1],
        external_resource: [&String.upcase/1],
        custom: [{&String.upcase/1, self()}]
      ]

      assert info_calls(attributes) == info_calls([])
    end

    test "signs that a function can need option code" do
      assert calls("""
             -export([by_name/2, heavy/1, light/1]).
             by_name(M, X) -> M:format("~p", X).
             heavy(X) -> io_lib:format("~p", X).
             light(X) -> io_lib:format("~s", X).
             """) == %{
               {:by_name, 2} => [
                 {:option_by_name, :pretty_print},
                 {:erlang, :apply, 3}
               ],
               {:heavy, 1} => [{:option, :pretty_print}, {:io_lib, :format, 2}],
               {:light, 1} => [{:io_lib, :format, 2}]
             }
    end

    test "function without calls" do
      assert calls("-export([f/1]).\nf(X) -> {X}.") == %{{:f, 1} => []}
    end

    test "function with an instruction no family claims" do
      assert calls("""
             -export([f/0, g/1]).
             -nifs([f/0]).
             f() -> ok.
             g(X) -> lists:reverse(X).
             """) == %{{:f, 0} => :unsupported, {:g, 1} => [{:lists, :reverse, 1}]}
    end

    test "functions of a module that calls load_nif without a -nifs list" do
      assert calls("""
             -export([f/1, load/0]).
             f(X) -> lists:reverse(X).
             load() -> erlang:load_nif("path", 0).
             """) == %{
               {:f, 1} => [{:lists, :reverse, 1}],
               {:load, 0} => [{:erlang, :load_nif, 2}]
             }
    end

    test "functions of a module with a -nifs list" do
      assert calls("""
             -export([declared/1, f/1, load/0]).
             -nifs([declared/1]).
             declared(X) -> X.
             f(X) -> lists:reverse(X).
             load() -> erlang:load_nif("path", 0).
             """) == %{
               {:declared, 1} => :unsupported,
               {:f, 1} => [{:lists, :reverse, 1}],
               {:load, 0} => [{:erlang, :load_nif, 2}]
             }
    end

    test "function with an instruction shape its family can't compile" do
      body = [{:bs_set_position, {:x, 0}, {:integer, 0}}]
      beam_file = %{@beam_file | functions: [function(body)]}

      assert list_calls(beam_file) == %{{:g, 0} => :unsupported}
    end

    test "function with a literal that can't be encoded" do
      functions = [
        %{
          @f
          | body: [{:move, {:atom, :ok}, {:x, 0}}, {:move, {:literal, self()}, {:x, 0}}, :return]
        },
        function([{:move, {:literal, [&:lists.last/1]}, {:x, 0}}, :return])
      ]

      assert list_calls(%{@beam_file | functions: functions}) == %{
               {:f, 0} => :unsupported,
               {:g, 0} => MapSet.new([{:lists, :last, 1}])
             }
    end

    test "any other error is raised" do
      beam_file = %{@beam_file | functions: [function([{:jump, {:f, 99}}])]}

      assert_raise ArgumentError, "no label 99 in :m.g/0", fn -> list_calls(beam_file) end
    end

    if NativeRecord.supported?() do
      test "records of another module" do
        assert calls("""
               -export([create/0, read/1, update/1, match/1]).
               create() -> #other:point{x = self()}.
               read(R) -> R#other:point.x.
               update(R) -> R#other:point{x = 1}.
               match(R) when is_record(R, other, point) -> yes;
               match(_) -> no.
               """) == %{
                 {:create, 0} => [{:records, :other}, {:erlang, :self, 0}],
                 {:read, 1} => [{:records, :other}],
                 {:update, 1} => [{:records, :other}, {:erlang, :error, 1}],
                 {:match, 1} => [{:records, :other}]
               }
      end

      test "own records" do
        assert calls("""
               -export([create/1, match/1, read/1, read_any/1]).
               -record #point{x}.
               create(X) -> #point{x = X}.
               read(R) -> R#point.x.
               read_any(R) -> R#_.x.
               match(#point{}) -> yes;
               match(_) -> no.
               """) == %{
                 {:create, 1} => [{:records, :calls_test}],
                 {:match, 1} => [{:records, :calls_test}],
                 {:read, 1} => [],
                 {:read_any, 1} => []
               }
      end

      test "native records nested in a constant shared by two functions" do
        inner = NativeRecord.from_parts(:inner, :pt, true, f: &:lists.last/1)
        outer = NativeRecord.from_parts(:outer, :pt, true, r: [inner])
        g = function([{:move, {:literal, {outer}}, {:x, 0}}])
        beam_file = %{@beam_file | functions: [g, %{g | name: :h}]}
        calls = MapSet.new([{:records, :outer}, {:records, :inner}, {:lists, :last, 1}])

        assert list_calls(beam_file) == %{{:g, 0} => calls, {:h, 0} => calls}
      end
    end

    defp stdlib_calls(module) do
      {^module, binary, _path} = :code.get_object_code(module)
      list_calls(BeamFile.read(binary))
    end

    # The calls of the functions of a module with the given attributes.
    defp info_calls(attributes) do
      beam_file =
        "-module(info_calls_test).\n-export([f/0]).\nf() -> ok.\n"
        |> compile_erlang()
        |> BeamFile.read()

      list_calls(%{beam_file | info: %{beam_file.info | attributes: attributes}})
    end

    # The calls of each function of the given module body, sorted, without module_info/0,1.
    defp calls(source) do
      ("-module(calls_test).\n" <> source)
      |> compile_erlang()
      |> BeamFile.read()
      |> list_calls()
      |> Map.drop([{:module_info, 0}, {:module_info, 1}])
      |> Map.new(fn
        {function, :unsupported} -> {function, :unsupported}
        {function, calls} -> {function, Enum.sort(calls)}
      end)
    end
  end

  describe "native records" do
    @point %{name: :point, exported?: true, fields: [x: {:default, 0}, y: :none]}

    test "registers each record after the constants and before the functions" do
      beam_file = %{@beam_file | functions: [@g], records: [@point]}

      assert compile(beam_file, @families) ==
               normalize_newlines("""
               (() => {
               const m = "m";
               const c0 = Type.atom("caught");
               Interpreter.defineNativeRecord(m, "point", true, [Type.atom("x"), Type.atom("y")], [0, undefined]);
               const f0 = Interpreter.defineErlangFunction(m, "g", 0, () => {
               let x0;
               return c0;
               }, false);
               })();
               """)
    end

    test "unexported record" do
      record = %{name: :point, exported?: false, fields: [x: {:default, :none}]}
      beam_file = %{@beam_file | functions: [], records: [record]}

      assert compile(beam_file, @families) ==
               normalize_newlines("""
               (() => {
               const m = "m";
               Interpreter.defineNativeRecord(m, "point", false, [Type.atom("x")], [Type.atom("none")]);
               })();
               """)
    end

    test "record without fields" do
      record = %{name: :empty, exported?: true, fields: []}
      beam_file = %{@beam_file | functions: [], records: [record]}

      assert compile(beam_file, @families) ==
               normalize_newlines("""
               (() => {
               const m = "m";
               Interpreter.defineNativeRecord(m, "empty", true, [], []);
               })();
               """)
    end

    test "registers records in order" do
      record = %{name: :"a b", exported?: true, fields: [{:"the \"f\"", {:default, {1, "s"}}}]}
      beam_file = %{@beam_file | functions: [], records: [@point, record]}

      assert compile(beam_file, @families) ==
               normalize_newlines("""
               (() => {
               const m = "m";
               Interpreter.defineNativeRecord(m, "point", true, [Type.atom("x"), Type.atom("y")], [0, undefined]);
               Interpreter.defineNativeRecord(m, "a b", true, [Type.atom("the \\"f\\"")], [Type.tuple([1, Type.bitstring("s")])]);
               })();
               """)
    end
  end

  describe "lambdas" do
    test "registers each lambda after the functions, sorted by index, named by first use" do
      make_fun = fn index -> {:make_fun3, {:m, :g, 0}, index, 7, {:x, 0}, {:list, []}} end
      f = %{@f | body: [make_fun.(10), make_fun.(2), make_fun.(1), :return]}

      js = compile(%{@beam_file | functions: [f, %{@g | body: [:return]}]})

      assert String.ends_with?(
               js,
               normalize_newlines("""
               const f1 = Interpreter.defineErlangFunction(m, "g", 0, () => {
               let x0;
               return x0;
               }, false);
               const l2 = Interpreter.defineCompiledLambda(m, "g", 0, 1, 7, f1);
               const l1 = Interpreter.defineCompiledLambda(m, "g", 0, 2, 7, f1);
               const l0 = Interpreter.defineCompiledLambda(m, "g", 0, 10, 7, f1);
               })();
               """)
             )
    end

    test "passes the module's MD5 as the new uniq" do
      make_fun = fn index -> {:make_fun3, {:m, :g, 0}, index, 7, {:x, 0}, {:list, []}} end
      f = %{@f | body: [make_fun.(1), make_fun.(0), :return]}

      js =
        compile(%{
          @beam_file
          | functions: [f, %{@g | body: [:return]}],
            md5: Base.decode16!("00112233445566778899AABBCCDDEEFF")
        })

      assert String.ends_with?(
               js,
               normalize_newlines("""
               const l1 = Interpreter.defineCompiledLambda(m, "g", 0, 0, 7, f1, c0);
               const l0 = Interpreter.defineCompiledLambda(m, "g", 0, 1, 7, f1, c0);
               })();
               """)
             )
    end

    test "registers no lambda for a module without funs" do
      refute compile(@beam_file, @families) =~ "defineCompiledLambda"
    end
  end

  describe "module info" do
    @info %{
      attributes: [vsn: [1], custom: ["a"]],
      compile: [version: ~c"9.0", options: [:debug_info], source: ~c"/secret/m.erl"],
      exports: [f: 0, module_info: 0, module_info: 1],
      functions: [f: 0, "g \"x\"": 2, module_info: 0, module_info: 1],
      md5: "0123456789abcdef",
      nifs: ["g \"x\"": 2]
    }

    defp info_beam_file(functions, info) do
      %BeamFile{
        module: :m,
        exports: MapSet.new(functions),
        functions: Enum.map(functions, fn {name, arity} -> %{@g | name: name, arity: arity} end),
        info: info
      }
    end

    defp info_js(beam_file, opts \\ []) do
      beam_file
      |> compile(@families, opts)
      |> String.split("\n")
      |> Enum.filter(&(&1 =~ "defineModuleInfo"))
    end

    # The JS of the attributes, the compile info and the MD5.
    defp info_terms_js(info) do
      [js] = info_js(info_beam_file([module_info: 1], info))
      [_functions_js, terms_js] = String.split(js, "() => ")

      terms_js
    end

    test "is written last, with module_info/0 or module_info/1 among the functions" do
      expected =
        ~S/Interpreter.defineModuleInfo(m, ["f", 0, 1, "g \"x\"", 2, 0, "module_info", 0, 1, "module_info", 1, 1], ["g \"x\"", 2], () => [/ <>
          ~S/Type.list([Type.tuple([Type.atom("vsn"), Type.list([1])]), Type.tuple([Type.atom("custom"), Type.list([Type.bitstring("a")])])]), / <>
          ~S/Type.list([Type.tuple([Type.atom("version"), Type.list([57, 46, 48])])]), Type.bitstring("0123456789abcdef")]);/

      for arity <- [0, 1] do
        beam_file = info_beam_file([f: 0, module_info: arity], @info)

        assert info_js(beam_file) == [expected]

        assert beam_file
               |> compile(@families)
               |> String.ends_with?(expected <> "\n})();\n")
      end
    end

    test "isn't written without module_info/0,1 among the functions" do
      assert info_js(info_beam_file([f: 0], @info)) == []

      beam_file = info_beam_file([f: 0, module_info: 0, module_info: 1], @info)

      assert info_js(beam_file, functions: MapSet.new(f: 0)) == []
      assert info_js(beam_file, external: MapSet.new(module_info: 0, module_info: 1)) == []
    end

    test "isn't written for a BEAM file built by hand" do
      assert info_js(info_beam_file([module_info: 0], nil)) == []
    end

    test "leaves out the attributes that aren't public" do
      attributes = [
        external_resource: ["/secret/a.txt"],
        __hologram_anything__: [1],
        hologram_app: [2]
      ]

      assert info_terms_js(%{@info | attributes: attributes, compile: []}) ==
               ~s/[Type.list([Type.tuple([Type.atom("hologram_app"), Type.list([2])])]), Type.list([]), Type.bitstring("0123456789abcdef")]);/
    end

    test "leaves out an attribute whose value can't be written as JS" do
      attributes = [a: [1], b: [%{c: [make_ref()]}], d: [self()]]

      assert info_terms_js(%{@info | attributes: attributes, compile: []}) ==
               ~s/[Type.list([Type.tuple([Type.atom("a"), Type.list([1])])]), Type.list([]), Type.bitstring("0123456789abcdef")]);/
    end

    test "has the running VM's values for a preloaded module" do
      {:zlib, binary, _path} = :code.get_object_code(:zlib)
      beam_file = BeamFile.read(binary)

      [js] =
        beam_file
        |> compile(families(), functions: MapSet.new(module_info: 0))
        |> String.split("\n")
        |> Enum.filter(&(&1 =~ "defineModuleInfo"))

      vm_info = :zlib.module_info()
      attributes = Keyword.delete(vm_info[:attributes], :external_resource)
      compile_info = Keyword.take(vm_info[:compile], [:version])
      md5 = :zlib.module_info(:md5)

      terms_js = Enum.map_join([attributes, compile_info, md5], ", ", &Constant.encode/1)

      assert String.ends_with?(js, "() => [#{terms_js}]);")
    end
  end

  describe "undefined function handler" do
    @handler {:"$handle_undefined_function", 2}

    # The BEAM file exports the given functions and defines them and the private ones.
    defp handler_beam_file(exports, private \\ []) do
      %{info_beam_file(exports ++ private, nil) | exports: MapSet.new(exports)}
    end

    defp handler_js(beam_file, opts \\ []) do
      beam_file
      |> compile(@families, opts)
      |> String.split("\n")
      |> Enum.filter(&(&1 =~ "defineUndefinedFunctionHandler"))
    end

    test "registers all the exports, sorted, also the ones left out of the output" do
      beam_file = handler_beam_file([{:"g \"x\"", 2}, {:f, 1}, @handler, {:f, 0}], priv: 1)

      expected = [
        ~S|Interpreter.defineUndefinedFunctionHandler(m, ["$handle_undefined_function/2", "f/0", "f/1", "g \"x\"/2"]);|
      ]

      assert handler_js(beam_file) == expected
      assert handler_js(beam_file, functions: MapSet.new([@handler])) == expected
      assert handler_js(beam_file, skip: MapSet.new(f: 0)) == expected
    end

    test "registers nothing when the handler isn't among the functions" do
      beam_file = handler_beam_file([{:f, 0}, @handler])

      assert handler_js(handler_beam_file(f: 0)) == []
      assert handler_js(beam_file, functions: MapSet.new(f: 0)) == []
      assert handler_js(beam_file, external: MapSet.new([@handler])) == []
    end

    test "registers nothing when the handler is private" do
      assert handler_js(handler_beam_file([f: 0], [@handler])) == []
    end

    test "adds no atoms for the functions left out of the output" do
      js =
        compile(handler_beam_file([{:f, 0}, @handler]), @families,
          functions: MapSet.new([@handler])
        )

      assert BodyAtoms.list(js) == []
    end
  end

  describe "families" do
    test "two families claiming one key raise" do
      assert_raise ArgumentError, ~r/both claim :move/, fn ->
        compile(@beam_file, [Basic, Basic])
      end
    end

    test "the default families claim no key twice" do
      assert compile(%{@beam_file | functions: []}) == "(() => {\n})();\n"
    end
  end
end
