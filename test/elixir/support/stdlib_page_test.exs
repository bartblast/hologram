defmodule Hologram.Test.StdlibPageTest do
  use Hologram.Test.BasicCase, async: false

  import Hologram.Test.StdlibPage

  alias Hologram.Test.BytecodeRunner
  alias Hologram.Test.Fixtures.Stdlib.Helper
  alias Hologram.Test.Fixtures.Stdlib.Required
  alias Hologram.Test.StdlibSuite

  @moduletag :skip_on_windows
  @moduletag :tmp_dir

  describe "build!/2" do
    test "defines an OTP suite's cases and what they call", %{tmp_dir: tmp_dir} do
      suite =
        @fixtures_dir
        |> Path.join("stdlib/fixture_SUITE.erl")
        |> StdlibSuite.compile_otp!(beam_dir(tmp_dir))

      on_exit(fn -> StdlibSuite.unload(suite) end)

      {functions_js, _runner_js} = build_and_read_scripts(suite, tmp_dir)

      for {module, name, arity} <- [{:fixture_SUITE, :helper, 0} | case_mfas(suite)] do
        assert functions_js =~ bytecode_definition(module, name, arity)
      end
    end

    test "defines an ExUnit file's cases and what they call", %{tmp_dir: tmp_dir} do
      suite =
        @fixtures_dir
        |> Path.join("stdlib/ex_unit_cases.exs")
        |> StdlibSuite.compile_elixir!(beam_dir(tmp_dir))

      on_exit(fn -> StdlibSuite.unload(suite) end)

      {functions_js, runner_js} = build_and_read_scripts(suite, tmp_dir)

      for {module, name, arity} <- [{Helper, :value, 0}, {Required, :value, 0} | case_mfas(suite)] do
        assert runner_js =~ bytecode_definition(module, name, arity)
      end

      # The suite's own modules come from bytecode only, the others from the page script.
      refute functions_js =~ ~s'Function("Hologram.Test.Fixtures.Stdlib.'
      assert runner_js =~ ~s'defineFunctionClauseHeads("Code","ensure_compiled",1'
      assert functions_js =~ ~s'defineElixirFunction("ExUnit.Assertions","assert",2'
    end
  end

  test "runCase() starts each case with an empty process dictionary", %{tmp_dir: tmp_dir} do
    source = """
    -module(stdlib_page_test_identity).
    -export([id/1]).
    id(X) -> X.
    """

    page_js_path = Path.expand("../../javascript/support/stdlib_page.mjs", __DIR__)

    # The case returns whether the dictionary was empty, and leaves a key in it.
    setup_js = """
    const {runCase} = await import(#{Jason.encode!("file://" <> page_js_path)});

    Interpreter.defineErlangFunction("stdlib_page_test_suite", "my_case", 1, (_config) => {
      const isEmpty = ERTS.processDictionary.entries().length === 0;
      ERTS.processDictionary.put(Type.atom("my_key"), Type.integer(1));

      return Type.boolean(isEmpty);
    });

    const results = [];

    for (let i = 0; i < 2; ++i) {
      results.push(await runCase("stdlib_page_test_suite", "my_case", Type.list()));
    }
    """

    results_js = "Type.list(results.map((result) => Type.bitstring(result)))"

    assert [{:ok, [result, result]}] =
             source
             |> BytecodeRunner.compile_erlang()
             |> BytecodeRunner.run_js([{:id, [{:js, results_js}]}], tmp_dir, setup_js: setup_js)

    assert BytecodeRunner.decode_js_result(result) == {:ok, true}
  end

  defp beam_dir(tmp_dir), do: Path.join(tmp_dir, "beams")

  # Checks that the page sets up the list the scripts announce themselves in before it loads them.
  defp build_and_read_scripts(suite, tmp_dir) do
    static_dir = Path.join(tmp_dir, "static")
    page = build!(suite, static_dir)

    html =
      static_dir
      |> Path.join(page)
      |> File.read!()

    assert [_html, functions_script, runner_script] =
             Regex.run(
               ~r'<script>globalThis.Hologram = {pendingScripts: \[\]};</script>\s*<script src="/(functions-\w+\.js)"></script>\s*<script src="/(runner-\w+\.js)"></script>',
               html
             )

    [functions_js, runner_js] =
      for script <- [functions_script, runner_script] do
        static_dir
        |> Path.join(script)
        |> File.read!()
      end

    {functions_js, runner_js}
  end

  # How a function compiled from bytecode is defined in a minified script.
  defp bytecode_definition(module, name, arity) do
    ~s'defineErlangFunction("#{module}","#{name}",#{arity},'
  end

  defp case_mfas(suite), do: for({module, name} <- suite.cases, do: {module, name, 1})
end
