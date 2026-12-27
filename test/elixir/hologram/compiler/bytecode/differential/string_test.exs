defmodule Hologram.Compiler.Bytecode.Differential.StringTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner, only: [assert_runs_like_beam: 4, import_url: 1]
  import Hologram.Test.Differential

  alias Hologram.Compiler.CallGraph

  @moduletag :tmp_dir

  test "String", %{tmp_dir: tmp_dir} do
    # What to_existing_atom/1 returns for a generated name depends on the atoms made before, which in
    # this VM are also those of the other tests. The consistency tests of :erlang cover it.
    only = String.module_info(:exports) -- [to_existing_atom: 1, module_info: 0, module_info: 1]

    # Regex asks :re for its errors since Elixir 1.20.5.
    known =
      if Version.match?(System.version(), ">= 1.20.5"),
        do: %{{:count, 2} => "#2821"},
        else: %{}

    assert_module_runs_like_beam(String, tmp_dir,
      args: %{
        {:count, 2} => [["", %Regex{re_pattern: ~c")="}]],
        {:valid?, 1} => [[<<1::4>>]]
      },
      known: known,
      only: only,
      other_modules: elixir_modules(String)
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

    # The runner has only the Erlang ports.
    setup_js = """
    const {default: PortedFunctions} = await import("#{import_url("assets/js/ported_functions.mjs")}");
    PortedFunctions.define();
    """

    assert_runs_like_beam(source, calls, tmp_dir,
      other_modules: object_codes(elixir_modules(:string_test_ports)),
      ported: CallGraph.manually_ported_elixir_mfas(),
      setup_js: setup_js
    )
  end

  defp object_codes(modules) do
    for module <- modules do
      {^module, binary, _file} = :code.get_object_code(module)
      binary
    end
  end
end
