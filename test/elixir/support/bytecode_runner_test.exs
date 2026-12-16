defmodule Hologram.Test.BytecodeRunnerTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.Bytecode.Instructions

  @moduletag :tmp_dir

  # Test-only family: one made-up instruction per way a function can end.
  defmodule Ending do
    @moduledoc false

    @spec instructions() :: [atom | {atom, atom}]
    def instructions, do: [:clause_fail, :js_throw]

    @spec encode(BeamFile.instruction(), Context.t()) :: {iodata, Context.t()}
    def encode(instruction, context)

    def encode(:clause_fail, context), do: Context.jump(context, context.fail)

    def encode(:js_throw, context), do: {~s/throw new Error("compiled code broke");/, context}
  end

  @identity_source """
  -module(bytecode_runner_test_identity).
  -export([id/1]).
  id(X) -> X.
  """

  defp ending_beam_file(instruction) do
    %BeamFile{
      module: :bytecode_runner_test_ending,
      exports: MapSet.new([{:f, 1}]),
      functions: [%{name: :f, arity: 1, entry: 2, fail: 1, location: nil, body: [instruction]}]
    }
  end

  test "terms round-trip through a compiled identity function", %{tmp_dir: tmp_dir} do
    values = [
      0,
      -5,
      123_456_789_012_345_678_901_234_567_890,
      -123_456_789_012_345_678_901_234_567_890,
      1.5,
      0.0,
      -0.0,
      -1.0e300,
      :abc,
      :"it's \"quoted\"",
      "",
      "abc",
      "zażółć",
      <<255, 0, 128>>,
      <<1, 2, 3::5>>,
      <<1::1>>,
      [],
      [1, [2, :a], "b"],
      [1, 2 | 3],
      [1 | :tail],
      {},
      {1, {2, {3.0}}},
      %{},
      %{:a => 1, "b" => [2, %{c: {3}}], {4} => -0.0}
    ]

    assert_runs_like_beam(@identity_source, Enum.map(values, &{:id, [&1]}), tmp_dir)
  end

  test "a JS-built arg comes back as its inspect text", %{tmp_dir: tmp_dir} do
    binary = compile_erlang(@identity_source)
    pid_js = ~s/Type.pid("my_node@my_host", [0, 11, 222], "client")/

    assert run_js(binary, [{:id, [{:js, pid_js}]}], tmp_dir) == [
             {:ok, {:js_term, :pid, "#PID<0.11.222>"}}
           ]
  end

  test "a JS-built fun comes back as its inspect text", %{tmp_dir: tmp_dir} do
    binary = compile_erlang(@identity_source)
    context_js = ~s/Interpreter.buildContext({module: Type.alias("MyModule")})/
    fun_js = "Type.anonymousFunction(1, [], #{context_js})"

    assert [{:ok, {:js_term, :anonymous_function, text}}] =
             run_js(binary, [{:id, [{:js, fun_js}]}], tmp_dir)

    assert is_binary(text)
  end

  # Node resolves the script's real path, so imports relative to the symlinked path would break.
  # Skipped where no symlink can be made (Windows without the privilege).
  test "runs in a tmp dir reached through a symlink", %{tmp_dir: tmp_dir} do
    real_dir = Path.join(tmp_dir, "a/b/c")
    link_dir = Path.join(tmp_dir, "link")
    File.mkdir_p!(real_dir)

    if File.ln_s(real_dir, link_dir) == :ok do
      assert run_js(compile_erlang(@identity_source), [{:id, [:a]}], link_dir) == [{:ok, :a}]
    end
  end

  test "setup JS runs after the module's JS and before the calls", %{tmp_dir: tmp_dir} do
    setup_js = """
    Interpreter.defineErlangFunction("bytecode_runner_test_identity", "id", 1, (x0) => Type.atom("replaced"));
    """

    assert run_js(compile_erlang(@identity_source), [{:id, [:a]}], tmp_dir, setup_js: setup_js) ==
             [{:ok, :replaced}]
  end

  test "run_beam/3 gives values and caught errors" do
    binary = compile_erlang(@identity_source)

    assert run_beam(binary, [{:id, [:a]}, {:id, []}]) == [
             {:ok, :a},
             {:error, :error, :undef}
           ]
  end

  test "other modules are loaded on both sides", %{tmp_dir: tmp_dir} do
    other_binary =
      compile_erlang("""
      -module(bytecode_runner_test_other).
      -export([f/1]).
      f(X) -> {other, X}.
      """)

    source = """
    -module(bytecode_runner_test_calls_other).
    -export([g/1]).
    g(X) -> bytecode_runner_test_other:f(X).
    """

    assert_runs_like_beam(source, [{:g, [:a]}, {:g, [[1, 2]]}], tmp_dir,
      other_modules: [other_binary]
    )
  end

  test "instruction_keys/1 lists the instructions without module_info/0,1" do
    keys = instruction_keys(compile_erlang(@identity_source))

    assert :return in keys
    refute :call_ext_only in keys
  end

  test "a raised error comes back as its kind and value", %{tmp_dir: tmp_dir} do
    families = [Ending, Instructions.Calls]

    assert run_js(ending_beam_file(:clause_fail), [{:f, [7]}], tmp_dir, families: families) == [
             {:error, :error, :function_clause}
           ]
  end

  test "assert_runs_like_beam/4 matches errors by kind and reason", %{tmp_dir: tmp_dir} do
    source = """
    -module(bytecode_runner_test_raise).
    -export([e/1, t/1]).
    e(X) -> erlang:error({wrapped, X}).
    t(X) -> throw(X).
    """

    assert_runs_like_beam(source, [{:e, [1]}, {:t, [[2]]}], tmp_dir)
  end

  test "assert_runs_like_beam/4 fails on errors of another reason", %{tmp_dir: tmp_dir} do
    source = """
    -module(bytecode_runner_test_reason).
    -export([e/1]).
    e(X) -> erlang:error(X).
    """

    # Swaps the reason on JS only.
    setup_js = """
    Interpreter.defineErlangFunction("bytecode_runner_test_reason", "e", 1, (x0) => Erlang["error/1"](Type.atom("other")));
    """

    assert_raise ExUnit.AssertionError, ~r/gave \{\{:error, :error, :other\}, nil\} on JS/, fn ->
      assert_runs_like_beam(source, [{:e, [:mine]}], tmp_dir, setup_js: setup_js)
    end
  end

  describe "assert_runs_like_beam/4 with a BEAM error" do
    @errors_source """
    -module(bytecode_runner_test_errors).
    -export([fail/1, fail_with_cause/1]).
    fail(Reason) -> erlang:error(Reason).
    fail_with_cause(Cause) -> erlang:error(badarg, [Cause], [{error_info, \#{cause => Cause}}]).
    """

    test "passes for the same badarg", %{tmp_dir: tmp_dir} do
      assert_runs_like_beam(@errors_source, [{:fail, [:badarg]}], tmp_dir)
    end

    test "passes for the same custom reason", %{tmp_dir: tmp_dir} do
      assert_runs_like_beam(@errors_source, [{:fail, [{:my_reason, [1, 2.0]}]}], tmp_dir)
    end

    test "passes for the same error_info", %{tmp_dir: tmp_dir} do
      assert_runs_like_beam(@errors_source, [{:fail_with_cause, [:my_cause]}], tmp_dir)
    end

    test "fails for a different reason on JS", %{tmp_dir: tmp_dir} do
      setup_js = """
      Interpreter.defineErlangFunction("bytecode_runner_test_errors", "fail", 1, (x0) => {
        throw new HologramBoxedError(Type.atom("other_reason"));
      });
      """

      assert_raise ExUnit.AssertionError, ~r/other_reason/, fn ->
        assert_runs_like_beam(@errors_source, [{:fail, [:badarg]}], tmp_dir, setup_js: setup_js)
      end
    end

    test "decodes a native record in the error_info on JS", %{tmp_dir: tmp_dir} do
      definition_js =
        ~s/Type.nativeRecordDefinition(Type.atom("m"), Type.atom("r"), false, [Type.atom("a")])/

      setup_js = """
      Interpreter.defineErlangFunction("bytecode_runner_test_errors", "fail", 1, (x0) =>
        Interpreter.raiseBitstringConstructionError(
          1,
          "integer",
          "type",
          Type.nativeRecord(#{definition_js}, [Type.integer(1)]),
        ),
      );
      """

      assert_raise ExUnit.AssertionError,
                   ~r/cause: \{1, :integer, :type, (\{:js_term, :native_record, ")?#m:r\{a = 1\}/,
                   fn ->
                     assert_runs_like_beam(@errors_source, [{:fail, [:badarg]}], tmp_dir,
                       setup_js: setup_js
                     )
                   end
    end

    test "fails for a different error_info on JS", %{tmp_dir: tmp_dir} do
      setup_js = """
      Interpreter.defineErlangFunction("bytecode_runner_test_errors", "fail", 1, (x0) =>
        Interpreter.raiseBitstringConstructionError(1, "integer", "type", x0),
      );
      """

      assert_raise ExUnit.AssertionError, ~r/format_bs_fail/, fn ->
        assert_runs_like_beam(@errors_source, [{:fail, [:badarg]}], tmp_dir, setup_js: setup_js)
      end
    end
  end

  if String.to_integer(System.otp_release()) >= 29 do
    describe "native records" do
      test "round-trip through a compiled identity function", %{tmp_dir: tmp_dir} do
        module = :bytecode_runner_test_records
        point = :records.create(module, :point, [x: 1, y: -2.5], %{is_exported: true})
        hidden = :records.create(module, :hidden, [a: "abc"], %{is_exported: false})
        empty = :records.create(module, :empty, [], %{is_exported: true})
        outer = :records.create(module, :outer, [inner: point, tag: :t], %{is_exported: false})

        values = [point, hidden, empty, [point, 1, hidden], %{key: point, other: [empty]}, outer]

        assert_runs_like_beam(@identity_source, Enum.map(values, &{:id, [&1]}), tmp_dir)
      end

      # erlc and Elixir never make a record a BEAM literal, Core Erlang does.
      test "a record literal gives the same record on the BEAM and on JS", %{tmp_dir: tmp_dir} do
        module = :bytecode_runner_test_record_literal
        point = :records.create(module, :point, [x: 1, y: {2, :a}], %{is_exported: true})

        fun_name = :cerl.c_fname(:f, 0)
        body = :cerl.abstract(point)
        fun = :cerl.c_fun([], body)
        module_name = :cerl.c_atom(module)
        core_module = :cerl.c_module(module_name, [fun_name], [], [{fun_name, fun}])

        {:ok, ^module, binary} = :compile.forms(core_module, [:from_core, :binary])

        assert run_beam(binary, [{:f, []}]) == [{:ok, point}]
        assert run_js(binary, [{:f, []}], tmp_dir) == [{:ok, point}]
      end

      test "a record built from the registered definition and defaults", %{tmp_dir: tmp_dir} do
        module = :bytecode_runner_test_record_entry

        source = """
        -module(bytecode_runner_test_record_entry).
        -export([id/1]).
        -export_record([point]).
        -record #point{x = 0, y}.
        id(X) -> X.
        """

        record_js = """
        (() => {
          const entry = Interpreter.nativeRecordEntry("bytecode_runner_test_record_entry", "point");
          return Type.nativeRecord(entry.definition, [entry.defaults[0], Type.integer(5n)]);
        })()\
        """

        assert run_js(compile_erlang(source), [{:id, [{:js, record_js}]}], tmp_dir) == [
                 {:ok, :records.create(module, :point, [x: 0, y: 5], %{is_exported: true})}
               ]
      end

      test "records of other modules are registered on the client", %{tmp_dir: tmp_dir} do
        module = :bytecode_runner_test_other_records

        other_binary =
          compile_erlang("""
          -module(bytecode_runner_test_other_records).
          -export([]).
          -record #point{x = 0, y}.
          """)

        record_js = """
        (() => {
          const entry = Interpreter.nativeRecordEntry("bytecode_runner_test_other_records", "point");
          return Type.nativeRecord(entry.definition, [entry.defaults[0], Type.integer(5n)]);
        })()\
        """

        assert run_js(compile_erlang(@identity_source), [{:id, [{:js, record_js}]}], tmp_dir,
                 other_modules: [other_binary]
               ) == [
                 {:ok, :records.create(module, :point, [x: 0, y: 5], %{is_exported: false})}
               ]
      end
    end
  end

  test "a JS exception that isn't a raised error fails the run", %{tmp_dir: tmp_dir} do
    assert_raise RuntimeError, ~r/compiled code broke/, fn ->
      run_js(ending_beam_file(:js_throw), [{:f, [7]}], tmp_dir, families: [Ending])
    end
  end
end
