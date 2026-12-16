defmodule Hologram.Compiler.BytecodeTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Context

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

  test "lays out a module" do
    assert compile(@beam_file, @families) ==
             normalize_newlines("""
             (() => {
             const c0 = Type.integer(3n), c1 = Type.integer(1n), c2 = Type.integer(10n), c3 = Type.atom("caught");
             const f0 = Interpreter.defineErlangFunction("m", "count", 1, (x0) => {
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
             x0 = x1 + c2;
             return x0;
             }
             }
             });
             const f1 = Interpreter.defineErlangFunction("m", "safe", 1, (x0) => {
             let h;
             let label = 7;
             body: for (;;) try {
             switch (label) {
             case 7:
             h = 1;
             throw x0;
             case 8:
             x0 = c3;
             return x0;
             }
             } catch (error) {
             {label = 8; continue body;}
             }
             });
             const f2 = Interpreter.defineErlangFunction("m", "f", 0, () => {
             let x0;
             x0 = f3();
             return x0;
             });
             const f3 = Interpreter.defineErlangFunction("m", "g", 0, () => {
             let x0;
             x0 = c3;
             return x0;
             }, false);
             })();
             """)
  end

  @tag :tmp_dir
  test "the laid out module runs", %{tmp_dir: tmp_dir} do
    path = Path.join(tmp_dir, "module.mjs")

    File.write!(path, """
    const Type = {atom: (name) => name, integer: (n) => n};
    const Interpreter = {defineErlangFunction: (m, f, a, fn) => (globalThis[`${f}/${a}`] = fn)};
    #{compile(@beam_file, @families)}
    console.log(JSON.stringify([String(globalThis["count/1"](0n)), globalThis["safe/1"]("boom"), globalThis["f/0"]()]));
    """)

    assert System.cmd("node", [path]) == {~s'["13","caught","caught"]\n', 0}
  end

  test "skips BIF stubs" do
    beam_file = %BeamFile{
      module: :erlang,
      exports: MapSet.new(),
      functions: [%{@count | name: :abs, body: [:return]}, @g]
    }

    js = compile(beam_file, @families)

    refute js =~ ~s'"abs"'
    assert js =~ ~s'const f0 = Interpreter.defineErlangFunction("erlang", "g", 0,'
  end

  describe "an instruction no family claims" do
    test "raises naming it and the function" do
      forms = :merl.quote(~c"-module(m).\n-export([f/0]).\nf() -> ok.")
      {:ok, :m, binary} = :compile.forms(forms, [:binary])
      beam_file = BeamFile.read(binary)

      assert_raise Hologram.CompileError,
                   "the bytecode compiler can't compile the move instruction yet, in :m.f/0",
                   fn -> compile(beam_file, []) end
    end

    test "names a test by its name" do
      beam_file = %{@beam_file | functions: [function([{:test, :is_nil, {:f, 11}, [{:x, 0}]}])]}

      assert_raise Hologram.CompileError,
                   "the bytecode compiler can't compile the test is_nil instruction yet, in :m.g/0",
                   fn -> compile(beam_file, []) end
    end
  end

  test "looks up {opcode, name} before the opcode" do
    body = [{:test, :is_lt, {:f, 11}, [{:x, 0}, {:x, 1}]}, {:test, :is_nil, {:f, 11}, [{:x, 0}]}]
    beam_file = %{@beam_file | functions: [function(body)]}

    assert compile(beam_file, [AnyTest, Basic]) =~
             "if (!(x0 < x1)) return Interpreter.raiseFunctionClause(\"m\", \"g\", [], null, null);\n// any test\n"
  end

  describe "native records" do
    @point %{name: :point, exported?: true, fields: [x: {:default, 0}, y: :none]}

    test "registers each record after the constants and before the functions" do
      beam_file = %{@beam_file | functions: [@g], records: [@point]}

      assert compile(beam_file, @families) ==
               normalize_newlines("""
               (() => {
               const c0 = Type.atom("caught");
               Interpreter.defineNativeRecord("m", "point", true, [Type.atom("x"), Type.atom("y")], [Type.integer(0n), undefined]);
               const f0 = Interpreter.defineErlangFunction("m", "g", 0, () => {
               let x0;
               x0 = c0;
               return x0;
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
               Interpreter.defineNativeRecord("m", "point", false, [Type.atom("x")], [Type.atom("none")]);
               })();
               """)
    end

    test "record without fields" do
      record = %{name: :empty, exported?: true, fields: []}
      beam_file = %{@beam_file | functions: [], records: [record]}

      assert compile(beam_file, @families) ==
               normalize_newlines("""
               (() => {
               Interpreter.defineNativeRecord("m", "empty", true, [], []);
               })();
               """)
    end

    test "registers records in order" do
      record = %{name: :"a b", exported?: true, fields: [{:"the \"f\"", {:default, {1, "s"}}}]}
      beam_file = %{@beam_file | functions: [], records: [@point, record]}

      assert compile(beam_file, @families) ==
               normalize_newlines("""
               (() => {
               Interpreter.defineNativeRecord("m", "point", true, [Type.atom("x"), Type.atom("y")], [Type.integer(0n), undefined]);
               Interpreter.defineNativeRecord("m", "a b", true, [Type.atom("the \\"f\\"")], [Type.tuple([Type.integer(1n), Type.bitstring("s")])]);
               })();
               """)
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
