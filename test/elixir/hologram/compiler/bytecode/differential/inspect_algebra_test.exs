defmodule Hologram.Compiler.Bytecode.Differential.InspectAlgebraTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.BytecodeRunner, only: [assert_runs_like_beam: 4, ported_functions_js: 0]
  import Inspect.Algebra

  alias Hologram.Compiler.CallGraph

  @moduletag :tmp_dir

  @widths [0, 10, 80, :infinity]

  # Runs the hand port of format/2, as in a build, with the module's other functions compiled.
  defp assert_formats_like_beam(calls, tmp_dir) do
    source = """
    -module(inspect_algebra_test_port).
    -export([format/2, format_built/4]).

    format(Doc, Width) -> 'Elixir.Inspect.Algebra':format(Doc, Width).

    format_built(Left, Right, Mode, Width) ->
      Glued = 'Elixir.Inspect.Algebra':glue(Left, <<", ">>, Right),
      Nested = 'Elixir.Inspect.Algebra':nest(Glued, 2),
      Lines = 'Elixir.Inspect.Algebra':line('Elixir.Inspect.Algebra':collapse_lines(1), Nested),
      'Elixir.Inspect.Algebra':format('Elixir.Inspect.Algebra':group(Lines, Mode), Width).
    """

    {Inspect.Algebra, binary, _file} = :code.get_object_code(Inspect.Algebra)

    assert_runs_like_beam(source, calls, tmp_dir,
      other_modules: [binary],
      ported: CallGraph.manually_ported_elixir_mfas(),
      setup_js: ported_functions_js()
    )
  end

  defp at_all_widths(docs), do: for(doc <- docs, width <- @widths, do: {:format, [doc, width]})

  defp collapse_docs do
    [
      collapse_lines(1),
      concat(["a", collapse_lines(2), "b"]),
      concat(["a", collapse_lines(2), line(), line(), line(), "b", line(), "c"]),
      nest(concat(["a", collapse_lines(1), line(), line(), "b"]), 4),
      concat(["a", collapse_lines(3), line(), collapse_lines(1), line(), line(), "b"]),
      concat(["a", collapse_lines(1), "", line(), "\n\n  b"]),
      group(concat(["abcdef", collapse_lines(1), break(" "), "ghijkl", break(" "), "mnopqr"]))
    ]
  end

  defp docs do
    words = ~w(alpha beta gamma delta epsilon)

    [
      empty(),
      "abc",
      "é全😀",
      string("é全😀"),
      concat(["a", "b", "c"]),
      line("a", "b"),
      glue("hello", "world"),
      group(glue("hello", "world")),
      group(glue("é全😀", "é")),
      group(fold(words, &glue/2)),
      group(fold(words, &flex_glue/2)),
      group(nest(fold(words, &glue/2), 2)),
      group(nest(fold(words, &glue/2), 2, :break)),
      concat("abc", nest(group(fold(words, &glue/2)), :cursor)),
      nest(concat("abc", nest(group(fold(words, &glue/2)), :reset)), 3),
      group(concat("a", group(fold(words, &glue/2), :optimistic))),
      group(concat("a", group(fold(words, &glue/2), :pessimistic))),
      group(glue("hello", group(fold(words, &glue/2), :inherit))),
      group(glue("a", force_unfit("b"))),
      group(glue("a", next_break_fits(group(glue("bcdef", "ghijk")), :enabled))),
      group(glue("a", next_break_fits(group(glue("bcdef", "ghijk")), :disabled))),
      group(glue(no_limit(group(fold(words, &glue/2))), "zeta")),
      color_doc(group(fold(words, &glue/2)), :atom, %Inspect.Opts{syntax_colors: [atom: :red]}),
      container_doc("[", Enum.to_list(1..30), "]", %Inspect.Opts{limit: 20}, fn item, _opts ->
        to_string(item)
      end)
    ]
  end

  test "documents without a collapse", %{tmp_dir: tmp_dir} do
    docs()
    |> at_all_widths()
    |> assert_formats_like_beam(tmp_dir)
  end

  # Elixir gives a list for these, in place of one binary.
  test "documents with a collapse", %{tmp_dir: tmp_dir} do
    assert is_list(format(hd(collapse_docs()), 80))

    collapse_docs()
    |> at_all_widths()
    |> assert_formats_like_beam(tmp_dir)
  end

  test "documents built on the client", %{tmp_dir: tmp_dir} do
    calls =
      for mode <- [:normal, :optimistic, :pessimistic, :inherit], width <- @widths do
        {:format_built, ["hello", "world", mode, width]}
      end

    assert_formats_like_beam(calls, tmp_dir)
  end

  test "texts that aren't valid UTF-8", %{tmp_dir: tmp_dir} do
    docs = [
      <<255>>,
      <<97, 255, 0x80, 98>>,
      concat(<<0xC3>>, <<0xA9>>),
      concat(["😀", <<0xF0>>, "😀"]),
      group(glue(<<255, 254, 253, 252>>, "bcdef")),
      group(glue(<<255, 254, 253, 252, 251>>, "bcdef")),
      group(glue("abcd", <<255>>, "bcdef")),
      {:doc_string, <<255>>, 1},
      {:doc_color, "a", <<255>>},
      concat([<<255>>, collapse_lines(1), line(), <<254>>])
    ]

    docs
    |> at_all_widths()
    |> assert_formats_like_beam(tmp_dir)
  end

  test "what isn't a document or a width", %{tmp_dir: tmp_dir} do
    non_documents = [
      # Refused by format/2
      nil,
      1,
      %{},
      {},
      {:abc, "a"},
      <<1::3>>,

      # Refused while the document is laid out
      [1 | "a"],
      {:doc_break},
      {:doc_break, "a", :weird},
      concat("a", {:doc_group, "a"}),
      group(concat("a", {:doc_break, "a"})),
      concat(["a", collapse_lines(1), [:abc]])
    ]

    wrong_widths = for width <- [-1, 1.0, nil, "80"], do: {:format, ["a", width]}

    assert_formats_like_beam(at_all_widths(non_documents) ++ wrong_widths, tmp_dir)
  end
end
