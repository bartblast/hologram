defmodule Hologram.Compiler.Bytecode.Differential.InspectTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.Differential

  alias Hologram.Compiler.CallGraph
  alias Hologram.Query
  alias Hologram.Test.BytecodeRunner

  @moduletag :tmp_dir

  # These versions print a charlist in another way: they raise when the list has other items than code
  # points, also past the printable limit, or when :as_charlists gets a negative or float printable
  # limit, and they count an interpolation opener as one character.
  @skip_with_older_charlists System.version() in ~w(1.19.0 1.19.1 1.19.2 1.19.3 1.19.4 1.19.5 1.20.0 1.20.1 1.20.2 1.20.3)

  # The order of a map's atom keys on the BEAM depends on the VM.
  @sorted_maps [custom_options: [sort_maps: true]]

  # The default limit is 100 in Elixir 1.19 and 200 in Elixir 1.20.
  @more_than_100_items [limit: 200]

  setup_all do
    # Kernel has to stay out of the other modules: compiled, it would replace the hand port of
    # inspect/2, and the tests would pass without checking it.
    [
      caller:
        BytecodeRunner.compile_erlang(
          """
          -module(hologram_inspect_caller).
          -export([color_doc/3, impl/3, inspect/2, run/2, to_doc/2, to_doc_with_opts/2, twice/3]).
          color_doc(Doc, Key, Opts) -> 'Elixir.Inspect.Algebra':color_doc(Doc, Key, Opts).
          impl(Impl, Term, Opts) -> Impl:inspect(Term, Opts).
          inspect(Term, Opts) -> 'Elixir.Inspect':inspect(Term, Opts).
          run(Term, Opts) -> 'Elixir.Kernel':inspect(Term, Opts).
          to_doc(Term, Opts) -> 'Elixir.Inspect.Algebra':to_doc(Term, Opts).
          to_doc_with_opts(Term, Opts) -> 'Elixir.Inspect.Algebra':to_doc_with_opts(Term, Opts).
          twice(Term1, Term2, Opts) ->
            {Doc1, Opts1} = to_doc_with_opts(Term1, Opts),
            {Doc2, Opts2} = to_doc_with_opts(Term2, Opts1\#{base := hex}),
            {Doc1, Doc2, Opts2}.
          """,
          [:debug_info]
        ),
      other_modules:
        prepare_other_modules(
          elixir_modules(Kernel),
          BytecodeRunner.families(),
          CallGraph.manually_ported_elixir_mfas()
        )
    ]
  end

  # Checks the given calls of the caller's functions, by {name, arity}.
  defp assert_calls_run_like_beam(calls, context) do
    run =
      assert_module_runs_like_beam(context.caller, context.tmp_dir,
        args: calls,
        calls: 0,
        only: Map.keys(calls),
        prepared_other_modules: context.other_modules,
        setup_js: BytecodeRunner.ported_functions_js()
      )

    # A call that reached a function the client lacks wasn't compared.
    assert run.skipped_calls == %{}
  end

  # Checks each term with each list of options.
  defp assert_inspects_like_beam(terms, opts_list, context) do
    calls = for term <- terms, opts <- opts_list, do: [term, opts ++ @sorted_maps]

    assert_calls_run_like_beam(%{{:run, 2} => calls}, context)
  end

  defp big_terms do
    big_list = Enum.to_list(1..120)

    [
      big_list,
      Map.new(big_list, &{&1, &1}),
      %{big: big_list, other: Enum.map(1..60, &to_string/1)}
    ]
  end

  defp bitstrings do
    [
      "",
      "abc",
      "abcdefghij",
      "é",
      "日本語",
      "😀b",
      "a\nb",
      "é\n\"\\\0\a\b\d\e\f\r\t\v\u200B",
      <<1, 0x1F, 0x80::utf8, 0xFFFE::utf8, 0xFFFF::utf8, 0xFEFF::utf8, 0x10FFFF::utf8>>,
      "\#{a}#b",
      "\#{" <> <<255>>,
      "ab" <> <<255>>,
      <<1, 2, 255>>,
      <<0xE2, 0x82>>,
      <<3::3>>,
      <<97, 255, 3::3>>
    ]
  end

  # Every built-in type apart from pids, ports and references, which can't be passed to the client,
  # so test/javascript/elixir/inspect checks them.
  defp built_in_terms do
    scalars() ++ bitstrings() ++ lists() ++ nested_terms()
  end

  # The options an implementation can be given or pass on, one of each kind the documents depend on,
  # apart from printable_limit, which has a test of its own.
  defp impl_opts do
    for opts <- [
          [],
          [base: :hex],
          [binaries: :as_binaries],
          [charlists: :as_lists],
          [limit: 0],
          [limit: 1],
          [limit: 3],
          [limit: :infinity],
          [limit: 2.0],
          [limit: 4_503_599_627_370_498.0],
          [limit: -1],
          [limit: :abc],
          [structs: false],
          [pretty: true, safe: false, width: 10]
        ],
        do: struct!(Inspect.Opts, opts ++ @sorted_maps)
  end

  defp lists do
    [
      [],
      ~c"abc",
      [1, 2],
      [97 | 98],
      [97, 98, :c],
      [97, 98.0],
      [0, 7, 10, 34, 92, 127, 0x80, 0xE9, 0x200B, 0xFFFE],
      [35, 123, 97],
      [0xD7FF, 0xE000, 0x10FFFF],
      [97, 0xD800],
      [97, 0x110000],
      [97, -1],
      [a: 1, "b c": 2],
      [{:a, 1} | :b],
      [{Foo, 1}],
      [~c"abc", %{a: ~c"def"}, {~c"gh", [1]}]
    ]
  end

  defp nested_terms do
    [
      {},
      {:ok, "x"},
      %{},
      %{nil => 1},
      %{b: 1, a: 2},
      %{"b" => 1, 2 => 3},
      %{a: {255, "é", <<255>>}, b: ["abc", 1..20//3]},
      %{a: %{b: %{c: String.duplicate("x", 60)}}, d: 1}
    ]
  end

  defp queries do
    [
      %Query{entity: Foo},
      %Query{entity: Foo, filter: [{:a, :==, 255}], take: 10},
      %Query{entity: Foo, sort: [a: :asc, b: :desc], skip: 1, take: 2, trust: true}
    ]
  end

  defp ranges, do: [1..5, 1..5//2, 5..1//-1, 1..0//1, -255..255//16]

  defp scalars do
    [
      0,
      255,
      -255,
      1_000_000,
      18_446_744_073_709_551_616,
      -18_446_744_073_709_551_616,
      1.0e20,
      -0.0,
      1.0e-7,
      123_456_789.123,
      nil,
      :"a b",
      :foo?,
      :+,
      Foo.Bar,
      :"Elixir.foo",
      &String.trim/1
    ]
  end

  # Maps with a __struct__ key other than ranges, which print the same on both sides only when the
  # structs option is false, or when the key's value isn't an atom.
  defp struct_maps do
    [%{__struct__: Foo}, %{__struct__: Foo, a: 1..2, b: "é"}, %{__struct__: 1, a: 1..2}]
  end

  defp terms, do: scalars() ++ bitstrings() ++ lists() ++ ranges() ++ nested_terms()

  test "no options", context do
    long_texts = [String.duplicate("a", 4_096), String.duplicate("a", 5_000)]

    assert_inspects_like_beam(terms() ++ long_texts, [[]], context)
  end

  test "base", context do
    opts_list = [
      [base: :binary],
      [base: :decimal],
      [base: :hex],
      [base: :octal],
      [base: :abc],
      [base: :hex, limit: 0],
      [base: :hex, limit: 2],
      [base: :hex, pretty: true, width: 10],
      [base: :hex, binaries: :as_strings],
      [base: :hex, charlists: :as_lists]
    ]

    assert_inspects_like_beam(terms(), opts_list, context)

    # On the BEAM an error inside a struct, here a range, is caught and printed as an Inspect.Error,
    # which doesn't raise again when the limit hides the integers. The client doesn't do that yet.
    refused_opts_list = [[base: :abc, limit: 0], [base: :abc, limit: :abc]]
    assert_inspects_like_beam(terms() -- ranges(), refused_opts_list, context)

    assert_inspects_like_beam(big_terms(), [[base: :hex] ++ @more_than_100_items], context)
  end

  test "binaries", context do
    opts_list = [
      [binaries: :as_binaries],
      [binaries: :as_strings],
      [binaries: :infer],
      [binaries: :abc],
      [binaries: :as_binaries, limit: 0],
      [binaries: :as_binaries, limit: 2],
      [binaries: :as_binaries, limit: :abc],
      [binaries: :as_binaries, pretty: true, width: 10]
    ]

    assert_inspects_like_beam(terms(), opts_list, context)
  end

  test "charlists", context do
    opts_list = [
      [charlists: :as_lists],
      [charlists: :infer],
      [charlists: :abc],
      [charlists: :as_lists, limit: 2],
      [charlists: :as_lists, pretty: true, width: 10]
    ]

    assert_inspects_like_beam(terms(), opts_list, context)
  end

  @tag skip: @skip_with_older_charlists
  test "charlists, :as_charlists", context do
    opts_list = [
      [charlists: :as_charlists],
      [charlists: :as_charlists, base: :hex],
      [charlists: :as_charlists, limit: 0],
      [charlists: :as_charlists, pretty: true, width: 10]
    ]

    assert_inspects_like_beam(terms(), opts_list, context)
  end

  test "printable_limit, bitstrings", context do
    limits = [0, 1, 2, 3, 10, 4_096, :infinity, -1, 1.0, :abc]

    opts_list =
      for limit <- limits,
          opts <- [
            [],
            [binaries: :as_strings],
            [binaries: :as_binaries],
            [base: :hex],
            [pretty: true, width: 10]
          ],
          do: [printable_limit: limit] ++ opts

    assert_inspects_like_beam(bitstrings(), opts_list, context)

    # The other terms that don't hold a list
    assert_inspects_like_beam(scalars() ++ ranges(), [[printable_limit: 0]], context)
  end

  @tag skip: @skip_with_older_charlists
  test "printable_limit, lists and nested terms", context do
    limits = [0, 1, 2, 3, 10, :infinity, -1, -5, 1.0, :abc]

    opts_list =
      for limit <- limits, charlists <- [:infer, :as_charlists, :as_lists] do
        [printable_limit: limit, charlists: charlists]
      end

    combined = [[printable_limit: 2, limit: 1], [printable_limit: 2, pretty: true, width: 10]]

    assert_inspects_like_beam(lists() ++ nested_terms(), opts_list ++ combined, context)
  end

  test "structs", context do
    false_opts_list = [
      [structs: false],
      [structs: false, limit: 2],
      [structs: false, base: :hex],
      [structs: false, pretty: true, width: 10]
    ]

    other_opts_list = [[structs: true], [structs: nil], [structs: :abc], [structs: 1]]

    assert_inspects_like_beam(terms() ++ struct_maps(), false_opts_list, context)
    assert_inspects_like_beam([%{__struct__: 1, a: 1} | terms()], other_opts_list, context)
  end

  test "the hand ports aren't among the compiled functions", context do
    impls =
      [Inspect.Atom, Inspect.BitString, Inspect.Float, Inspect.Function] ++
        [Inspect.Integer, Inspect.List, Inspect.Map, Inspect.Tuple]

    for module <- [Inspect.Algebra | impls] do
      module_js = Enum.find(context.other_modules.js, &(&1 =~ ~s'const m = "#{module}";'))
      assert module_js =~ ~s'(m, "__info__", 1,'

      for {^module, function, arity} <- CallGraph.manually_ported_elixir_mfas() do
        refute module_js =~ ~s'(m, "#{function}", #{arity},'
      end
    end
  end

  test "Inspect.inspect/2 on the built-in types", context do
    calls = for term <- built_in_terms(), opts <- impl_opts(), do: [term, opts]

    assert_calls_run_like_beam(%{{:inspect, 2} => calls}, context)
  end

  test "the implementation of maps on a struct", context do
    calls =
      for term <- ranges() ++ struct_maps(), opts <- impl_opts(), do: [Inspect.Map, term, opts]

    assert_calls_run_like_beam(%{{:impl, 3} => calls}, context)
  end

  test "the implementation of queries", context do
    calls = for query <- queries(), opts <- impl_opts(), do: [Inspect.Hologram.Query, query, opts]

    assert_calls_run_like_beam(%{{:impl, 3} => calls}, context)
  end

  test "Inspect.Algebra.to_doc/2 and to_doc_with_opts/2", context do
    calls =
      for term <- built_in_terms() ++ ranges() ++ queries(), opts <- impl_opts(), do: [term, opts]

    struct_calls =
      for term <- struct_maps(),
          do: [term, struct!(Inspect.Opts, [structs: false] ++ @sorted_maps)]

    all_calls = calls ++ struct_calls

    assert_calls_run_like_beam(
      %{{:to_doc, 2} => all_calls, {:to_doc_with_opts, 2} => all_calls},
      context
    )
  end

  @tag skip: @skip_with_older_charlists
  test "Inspect.inspect/2 and Inspect.Algebra.to_doc_with_opts/2 with printable_limit", context do
    calls =
      for term <- built_in_terms(), limit <- [0, 2, :infinity] do
        [term, struct!(Inspect.Opts, [printable_limit: limit] ++ @sorted_maps)]
      end

    assert_calls_run_like_beam(
      %{{:inspect, 2} => calls, {:to_doc_with_opts, 2} => calls},
      context
    )
  end

  test "Inspect.Algebra.to_doc_with_opts/2 with the options another call gave", context do
    terms = [255, <<1, 2, 255>>, [255, 1], {255, [1, 2]}, %{a: 255}]
    calls = for term_1 <- terms, term_2 <- terms, opts <- impl_opts(), do: [term_1, term_2, opts]

    assert_calls_run_like_beam(%{{:twice, 3} => calls}, context)
  end

  test "options that aren't an %Inspect.Opts{}", context do
    wrong_opts = [nil, [], %{limit: 1}, %{__struct__: Foo}]

    doc_calls = for term <- [1, "a", [1]], opts <- wrong_opts, do: [term, opts]
    impl_calls = for opts <- wrong_opts, do: [1, opts]

    assert_calls_run_like_beam(
      %{
        {:inspect, 2} => [[1, %Inspect.Opts{}] | impl_calls],
        {:to_doc, 2} => [[1, %Inspect.Opts{}] | doc_calls],
        {:to_doc_with_opts, 2} => [[1, %Inspect.Opts{}] | doc_calls]
      },
      context
    )
  end

  test "Inspect.Algebra.color_doc/3 without colors", context do
    docs = ["a", [], ["a" | "b"], :doc_line, {:doc_group, "a", :normal}, nil, 1, {:abc, "a"}]
    calls = for doc <- docs, opts <- [%Inspect.Opts{}, nil, []], do: [doc, :atom, opts]

    assert_calls_run_like_beam(%{{:color_doc, 3} => calls}, context)
  end

  test "limit, pretty and width", context do
    opts_list = [
      [limit: 0],
      [limit: 3],
      [limit: :infinity],
      [pretty: true],
      [pretty: true, width: 10],
      [pretty: true, width: 40],
      [pretty: true, width: 40, limit: 3]
    ]

    assert_inspects_like_beam(terms(), opts_list, context)

    assert_inspects_like_beam(
      big_terms(),
      [@more_than_100_items, [pretty: true] ++ @more_than_100_items, [limit: 3]],
      context
    )
  end
end
