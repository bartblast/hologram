defmodule Hologram.Compiler.Bytecode.Differential.IOANSITest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  @moduletag :tmp_dir

  # The functions with no args that IO.ANSI has no name for in ANSI data, since they return no escape
  # sequence or the default args of another function make them.
  @other_functions [
    :cursor_down,
    :cursor_left,
    :cursor_right,
    :cursor_up,
    :enabled?,
    :syntax_colors
  ]

  # The JS runtime runs the private port of the color codes, and the BEAM what it stands for. The names
  # come from IO.ANSI, so a name that a new Elixir version adds or changes fails here.
  test "IO.ANSI.format_fragment/2 and the port the colors of inspect use", %{tmp_dir: tmp_dir} do
    source = """
    -module(differential_io_ansi).
    -export([format/1]).
    format(Data) -> iolist_to_binary('Elixir.IO.ANSI':format_fragment(Data, true)).
    """

    setup_js = """
    const {default: port} = await import("#{import_url("assets/js/erlang/io.mjs")}");
    Interpreter.defineManuallyPortedFunction("IO.ANSI", "format_fragment/2", "public", (ansidata, _emit) =>
      port["_format_ansi_fragment/1"](ansidata),
    );
    """

    names = for {name, 0} <- IO.ANSI.__info__(:functions), name not in @other_functions, do: name

    # The names give sequences, so none of them passes as an unknown one on both sides.
    for name <- names, do: assert([[] | "\e[" <> _rest] = IO.ANSI.format_fragment(name, true))

    other_data = [
      # lists
      [],
      names,
      [:red, "a", [:bright, [], [?b]], "c", :reset],
      [:red | :bright],
      [:red, "a" | "b"],
      [[:red | "a"], "b"],
      # strings and codes
      "",
      "ół",
      "\e[38;5;208m",
      ["\e[1m", IO.ANSI.color(1, 2, 3)],
      ?a,
      ~c"abc",
      # bad names
      :pink,
      nil,
      true,
      String,
      :"my name",
      :constructor,
      :__proto__,
      [:red, :pink],
      # an unknown name comes before a term that isn't chardata
      [1.5, :pink],
      # bad terms
      256,
      -1,
      1.5,
      %{},
      {:red, "a"},
      <<1::3>>,
      ~c"ół",
      [:red, 1.5],
      ["a" | 1],
      [:red | 1.5]
    ]

    calls = for data <- names ++ @other_functions ++ other_data, do: {:format, [data]}

    assert length(names) > 70
    assert_runs_like_beam(source, calls, tmp_dir, setup_js: setup_js)
  end
end
