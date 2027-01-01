defmodule Hologram.Compiler.Bytecode.Differential.StringTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.BytecodeRunner,
    only: [
      assert_runs_like_beam: 4,
      compile_erlang: 1,
      load_beam: 1,
      ported_functions_js: 0,
      run_js: 4
    ]

  import Hologram.Test.Differential

  alias Hologram.Commons.PLT
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Reflection

  @erlang_js_dir Path.join(Reflection.root_dir(), "assets/js/erlang")

  @moduletag :tmp_dir

  # What the calls of the ports tests reach. Compiling all of elixir_modules/1 in a test is slow on
  # CI.
  @ports_modules [
    :erlang,
    :lists,
    :unicode,
    :unicode_util,
    Enum,
    Keyword,
    Regex,
    String
  ]

  setup_all do
    [
      call_graph: start_call_graph(elixir_modules(:string_test_waiting_ports)),
      prepared_other_modules: prepare_other_modules(elixir_modules(String))
    ]
  end

  test "String", %{prepared_other_modules: prepared_other_modules, tmp_dir: tmp_dir} do
    # What to_existing_atom/1 returns for a generated name depends on the atoms made before, which in
    # this VM are also those of the other tests. The consistency tests of :erlang cover it.
    only = String.module_info(:exports) -- [to_existing_atom: 1, module_info: 0, module_info: 1]

    assert_module_runs_like_beam(String, tmp_dir,
      args: %{
        {:count, 2} => [["", %Regex{re_pattern: ~c")="}]],
        # IO.warn/2, which is a port, gives it a file name that isn't valid UTF-8.
        {:to_charlist, 1} => [["aé全"], [<<"a", 255>>], [<<"a", 0xC5>>]],
        {:valid?, 1} => [[<<1::4>>]]
      },
      only: only,
      prepared_other_modules: prepared_other_modules
    )
  end

  # The test above runs the compiled versions of these functions. This one runs the hand ports, as in
  # a build, together with the compiled code they call.
  test "ports of String.contains?/2 and String.replace/3", %{tmp_dir: tmp_dir} do
    source = """
    -module(string_test_ports).
    -export([
      contains/2,
      contains_compiled/2,
      replace/3,
      replace_compiled/3,
      replace_fun/2,
      replace_raising_fun/2,
      replace_regex/3
    ]).

    contains(Subject, Pattern) -> 'Elixir.String':'contains?'(Subject, Pattern).

    contains_compiled(Subject, Pattern) ->
      'Elixir.String':'contains?'(Subject, binary:compile_pattern(Pattern)).

    replace(Subject, Pattern, Replacement) ->
      'Elixir.String':replace(Subject, Pattern, Replacement).

    replace_compiled(Subject, Pattern, Replacement) ->
      'Elixir.String':replace(Subject, binary:compile_pattern(Pattern), Replacement).

    replace_fun(Subject, Pattern) ->
      'Elixir.String':replace(Subject, Pattern, fun(Match) -> <<"<", Match/binary, ">">> end).

    replace_raising_fun(Subject, Pattern) ->
      'Elixir.String':replace(Subject, Pattern, fun(Match) -> error({my_error, Match}) end).

    replace_regex(Subject, Source, Replacement) ->
      'Elixir.String':replace(Subject, 'Elixir.Regex':'compile!'(Source), Replacement).
    """

    calls = [
      # Strings only
      replace: ["abcabc", "ab", "xy"],
      replace: [<<255, 1>>, <<255>>, "x"],

      # Patterns
      replace: ["a,b;c", [",", ";"], "-"],
      replace: ["abc", ["bc", "b"], "x"],
      replace: ["abc", ["b", "bc"], "x"],
      replace: ["abc", [], "x"],
      replace: ["abc", "", "-"],
      replace: ["", "", "-"],
      replace: ["aé全", "", "-"],
      replace_compiled: ["abc", "b", "x"],
      replace_compiled: ["abc", ["b", "c"], "x"],
      replace_compiled: ["abc", "z", "x"],
      replace_regex: ["a1b2", "\\d", "#"],
      replace_regex: ["a1b2", "(\\d)", "<\\1>"],
      replace_regex: ["abc", "\\d", "#"],

      # Function replacements
      replace_fun: ["abcb", "b"],
      replace_fun: ["abc", ""],
      replace_fun: ["abc", ["a", "c"]],
      replace_raising_fun: ["abc", "b"],
      replace_raising_fun: ["abc", ["b"]],
      replace_raising_fun: ["abc", ""],
      replace_raising_fun: ["abc", "z"],

      # Wrong patterns
      replace: ["abc", :b, "x"],
      replace: ["abc", nil, "x"],
      replace: ["abc", 1, "x"],
      replace: ["abc", %{}, "x"],
      replace: ["abc", {:bm, 1}, "x"],
      replace: ["abc", [""], "x"],
      replace: ["abc", ["b", :c], "x"],
      replace: ["abc", ["b" | "c"], "x"],
      replace: ["abc", ~c"b", "x"],
      replace: ["abc", <<1::3>>, "x"],

      # Wrong replacements
      replace: ["abc", "b", ["y"]],
      replace: ["abc", "z", ["y"]],
      replace: ["abc", "", ["y"]],
      replace: ["abc", "b", nil],
      replace: ["abc", "b", 1],
      replace: ["abc", "b", <<1::3>>],
      replace_regex: ["a1b2", "\\d", :x],

      # Wrong subjects
      replace: [:abc, "b", "x"],
      replace: [nil, "", "x"],
      replace: [1, ["b"], "x"],
      replace: [<<1::3>>, "b", "x"],

      # String.contains?/2
      contains: ["abc", "b"],
      contains: ["abc", ["z", "b"]],
      contains: ["abc", ["", :a]],
      contains: ["abc", ["abcd", "z"]],
      contains: ["abc", ["z", "y", <<1::3>>]],
      contains: ["abc", ["a" | "b"]],
      contains: ["abc", [:a]],
      contains: ["abc", :b],
      contains: [:abc, "b"],
      contains_compiled: ["abc", "b"],
      contains_compiled: ["abc", ["z", "b"]],
      contains_compiled: ["abc", "z"],
      contains_compiled: [:abc, "b"]
    ]

    assert_runs_like_beam(source, calls, tmp_dir,
      other_modules: object_codes(@ports_modules),
      ported: CallGraph.manually_ported_elixir_mfas(),
      setup_js: ported_functions_js()
    )
  end

  # A fun that waits has no counterpart on the BEAM, where the same calls get a fun that returns the
  # same value at once.
  test "port of String.replace/3 waits for a replacement fun", %{
    call_graph: call_graph,
    tmp_dir: tmp_dir
  } do
    source = """
    -module(string_test_waiting_ports).
    -export([replace/3, replace_regex/3]).

    replace(Subject, Pattern, Replacement) ->
      {'Elixir.String':replace(Subject, Pattern, Replacement), done}.

    replace_regex(Subject, Source, Replacement) ->
      {'Elixir.String':replace(Subject, 'Elixir.Regex':'compile!'(Source), Replacement), done}.
    """

    binary = compile_erlang(source)
    load_beam(binary)

    # Its plain version raises, so a call that doesn't go through the waiting code fails.
    waiting_fun = """
    Type.compiledFunction(Type.atom("m"), "-f/0-fun-0-", 1, 0, 0, [],
      () => { throw new Error("plain version called"); }, null, null,
      async (match) => {
        await new Promise((resolve) => setTimeout(resolve, 1));
        return Type.bitstring("<" + Bitstring.toText(match) + ">");
      })
    """

    calls = [
      replace: ["abcb", "b", :fun],
      replace: ["abc", "", :fun],
      replace: ["abc", ["b", "c"], :fun],
      replace: ["abc", "z", :fun],
      replace: ["abc", "b", "x"],
      replace: ["abc", ["b", "c"], "x"],
      replace_regex: ["a1b2", "\\d", :fun]
    ]

    waiting_names = %{replace: :replace@async, replace_regex: :replace_regex@async}

    js_calls =
      for {function, args} <- calls,
          do: {waiting_names[function], replace_fun_arg(args, {:js, waiting_fun})}

    expected =
      for {function, args} <- calls do
        plain_args = replace_fun_arg(args, &"<#{&1}>")
        {:ok, apply(:string_test_waiting_ports, function, plain_args)}
      end

    assert run_js(binary, js_calls, tmp_dir,
             copy_mfas:
               waiting_copies(call_graph, binary, :string_test_waiting_ports, calls, tmp_dir),
             other_modules: object_codes(@ports_modules),
             ported: CallGraph.manually_ported_elixir_mfas(),
             setup_js: ported_functions_js()
           ) == expected
  end

  defp object_codes(modules) do
    for module <- modules do
      {^module, binary, _file} = :code.get_object_code(module)
      binary
    end
  end

  defp replace_fun_arg(args, fun) do
    Enum.map(args, fn
      :fun -> fun
      arg -> arg
    end)
  end

  # Building the graph is slow on CI, so it's done outside the tests, which have a timeout.
  defp start_call_graph(modules) do
    infos = Map.new(modules, &{&1, CompiledErlang.info(&1, @erlang_js_dir)})
    erlang_infos = Enum.reject(infos, fn {module, _info} -> Reflection.alias?(module) end)

    call_graph =
      CallGraph.start(
        erlang_info_plt: PLT.start(items: erlang_infos),
        erlang_js_dir: @erlang_js_dir
      )

    for {module, info} <- infos, do: CallGraph.build_beam_module(call_graph, module, info, nil)

    call_graph
  end

  # The copies a build makes when waiting code makes the given calls of the module. Adds the module
  # and the calls to the graph.
  defp waiting_copies(call_graph, binary, module, calls, tmp_dir) do
    beam_path = Path.join(tmp_dir, "#{module}.beam")
    File.write!(beam_path, binary)

    info = CompiledErlang.info(module, @erlang_js_dir, %{module => to_charlist(beam_path)})
    PLT.put(call_graph.erlang_info_plt, module, info)
    CallGraph.build_beam_module(call_graph, module, info, nil)

    waiting_mfa = {WaitingModule, :action, 3}

    for {function, args} <- calls,
        do: CallGraph.add_edge(call_graph, waiting_mfa, {module, function, length(args)})

    call_graph
    |> CallGraph.add_non_discoverable_edges()
    |> CallGraph.list_async_copy_mfas(MapSet.new([waiting_mfa]))
  end
end
