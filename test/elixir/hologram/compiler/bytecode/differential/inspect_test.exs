defmodule Hologram.Compiler.Bytecode.Differential.InspectTest do
  use Hologram.Test.BasicCase, async: true, group: :default_inspect_fun

  import Hologram.Test.Differential

  alias Hologram.Compiler.CallGraph
  alias Hologram.Query
  alias Hologram.Test.BytecodeRunner
  alias Hologram.Test.Fixtures.Compiler.Bytecode.Module6
  alias Hologram.Test.Fixtures.Compiler.Bytecode.Module7
  alias Hologram.Test.Fixtures.Compiler.Bytecode.Module8
  alias Hologram.Test.Fixtures.Compiler.Bytecode.Module9
  alias Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module6, as: RaisingModule

  @moduletag :tmp_dir

  # A color for each key that an implementation of Elixir looks up, each a different one.
  @colors [
    atom: :cyan,
    binary: :light_blue,
    boolean: [:bright, :magenta],
    charlist: "\e[38;5;208m",
    list: :green,
    map: :light_green,
    nil: [:magenta, [:underline]],
    number: :yellow,
    regex: :red,
    string: :light_red,
    tuple: :blue
  ]

  # What printing structs calls apart from the modules of elixir_modules/0. The implementations of the
  # fixtures are derived, and Module8 has none.
  @struct_modules [
    Date.Range,
    Inspect.Date.Range,
    Inspect.DateTime,
    Inspect.Error,
    Inspect.Inspect.Error,
    Inspect.Version,
    Module.concat(Inspect, Module6),
    Module.concat(Inspect, Module7),
    Module.concat(Inspect, Module9),
    Module.concat(Inspect, RaisingModule),
    Module6,
    Module7,
    Module8,
    Module9,
    Query,
    RaisingModule,
    RuntimeError,
    Version
  ]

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
    #
    # The frames of an Inspect.Error are different on the BEAM and in JS, so without_frames/1 cuts them
    # from its text and its struct. The first line of its text has another indentation without frames, so
    # it's cut too. Erlang comments can't be in the source, as :merl.quote/1 keeps them.
    [
      caller:
        BytecodeRunner.compile_erlang(
          """
          -module(hologram_inspect_caller).
          -export([color_doc/3, custom/4, default/2, impl/3, inspect/2, run/2, to_doc/2, to_doc_with_opts/2, twice/3]).
          color_doc(Doc, Key, Opts) -> 'Elixir.Inspect.Algebra':color_doc(Doc, Key, Opts).
          custom(Function, Name, Term, Opts) ->
            Fun = fun(Item, ItemOpts) -> custom_doc(Name, Item, ItemOpts) end,
            case Function of
              inspect -> run(Term, [{inspect_fun, Fun} | Opts]);
              to_doc -> to_doc(Term, Opts\#{inspect_fun := Fun});
              to_doc_with_opts ->
                {Doc, OptsLeft} = to_doc_with_opts(Term, Opts\#{inspect_fun := Fun}),
                {Doc, OptsLeft\#{inspect_fun := nil}}
            end.
          custom_doc(change_colors, 1, Opts) ->
            {<<"colors">>, Opts\#{syntax_colors := [{number, red}, {reset, yellow}]}};
          custom_doc(change_colors, a, Opts) -> {<<"no colors">>, Opts\#{syntax_colors := []}};
          custom_doc(change_opts, 255, Opts) -> {<<"hex">>, Opts\#{base := hex}};
          custom_doc(change_opts, 1, Opts) -> {<<"limit">>, Opts\#{limit := 2}};
          custom_doc(change_opts, a, Opts) ->
            {<<"default">>, Opts\#{inspect_fun := fun 'Elixir.Inspect':inspect/2}};
          custom_doc(mark, Term, Opts) when is_integer(Term); is_atom(Term) ->
            [<<"<">>, 'Elixir.Inspect.Algebra':to_doc(Term, Opts\#{inspect_fun := fun 'Elixir.Inspect':inspect/2}) | <<">">>];
          custom_doc(no_doc, 255, _Opts) -> {no_doc};
          custom_doc(no_doc_for_binaries, Term, _Opts) when is_binary(Term) -> {no_doc};
          custom_doc(no_doc_for_lists, Term, _Opts) when is_list(Term) -> {no_doc};
          custom_doc(raise_for_structs, \#{'__struct__' := _}, _Opts) -> erlang:error(badarith);
          custom_doc(raise, 255, _Opts) -> erlang:error(badarith);
          custom_doc(replace_structs, \#{'__struct__' := Module}, _Opts) when is_atom(Module) ->
            <<"struct">>;
          custom_doc(_Name, Term, Opts) -> 'Elixir.Inspect':inspect(Term, Opts).
          default(Term, Opts) ->
            Fun = fun
              (inspect_fun_test, _ItemOpts) -> <<"marked">>;
              (Item, ItemOpts) -> 'Elixir.Inspect':inspect(Item, ItemOpts)
            end,
            'Elixir.Inspect.Opts':default_inspect_fun(Fun),
            try run(Term, Opts)
            after 'Elixir.Inspect.Opts':default_inspect_fun(fun 'Elixir.Inspect':inspect/2)
            end.
          impl(Impl, Term, Opts) -> without_frames(fun() -> Impl:inspect(Term, Opts) end).
          inspect(Term, Opts) -> without_frames(fun() -> 'Elixir.Inspect':inspect(Term, Opts) end).
          run(Term, Opts) -> without_frames(fun() -> 'Elixir.Kernel':inspect(Term, Opts) end).
          to_doc(Term, Opts) -> without_frames(fun() -> 'Elixir.Inspect.Algebra':to_doc(Term, Opts) end).
          to_doc_with_opts(Term, Opts) ->
            without_frames(fun() -> 'Elixir.Inspect.Algebra':to_doc_with_opts(Term, Opts) end).
          twice(Term1, Term2, Opts) ->
            {Doc1, Opts1} = to_doc_with_opts(Term1, Opts),
            {Doc2, Opts2} = to_doc_with_opts(Term2, Opts1\#{base := hex}),
            {Doc1, Doc2, Opts2}.
          without_frames(Fun) ->
            try cut(Fun())
            catch error:\#{'__struct__' := 'Elixir.Inspect.Error'} = Error ->
              erlang:error(Error\#{stacktrace := []})
            end.
          cut(Text) when is_binary(Text) ->
            Lines = binary:split(Text, <<"\\n">>, [global]),
            iolist_to_binary(lists:join(<<"\\n">>, cut_lines(Lines)));
          cut([Head | Tail]) -> [cut(Head) | cut(Tail)];
          cut(Tuple) when is_tuple(Tuple) -> list_to_tuple(cut(tuple_to_list(Tuple)));
          cut(Term) -> Term.
          cut_lines([<<>>, <<"  Stacktrace:">> | Lines]) -> cut_lines(after_frames(Lines));
          cut_lines([Line, Next | Lines]) ->
            case binary:split(Line, <<"#Inspect.Error<">>, [global]) of
              [_, _ | _] = Parts ->
                case lists:last(Parts) of
                  <<>> -> [Line, unindent(Next) | cut_lines(Lines)];
                  _ -> [Line | cut_lines([Next | Lines])]
                end;
              _ -> [Line | cut_lines([Next | Lines])]
            end;
          cut_lines(Lines) -> Lines.
          after_frames([<<">", _/binary>> | _] = Lines) -> Lines;
          after_frames([_ | Lines]) -> after_frames(Lines).
          unindent(<<" ", Line/binary>>) -> unindent(Line);
          unindent(Line) -> Line.
          """,
          [:debug_info]
        ),
      other_modules:
        prepare_other_modules(
          elixir_modules(Kernel) ++ @struct_modules,
          ported: CallGraph.manually_ported_elixir_mfas()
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

  # The implementations of the built-in types, each with a term of another type.
  defp built_in_impls do
    [
      {Inspect.Atom, 1},
      {Inspect.BitString, :a},
      {Inspect.Float, :a},
      {Inspect.Function, :a},
      {Inspect.Integer, :a},
      {Inspect.List, :a},
      {Inspect.Map, :a},
      {Inspect.PID, :a},
      {Inspect.Port, :a},
      {Inspect.Reference, :a},
      {Inspect.Tuple, :a}
    ]
  end

  defp charlists, do: [~c"abc", ~c"a\"b\n"]

  # The options of every kind of colors, apart from refused ones.
  defp color_opts do
    [
      [syntax_colors: @colors],
      [syntax_colors: [reset: [:reset, :light_black]] ++ @colors],
      [syntax_colors: [atom: :red, number: :blue]],
      [syntax_colors: [binary: :red]],
      [syntax_colors: [number: nil, string: false, boolean: :red]],
      [syntax_colors: [reset: :yellow]]
    ]
  end

  # The terms that are printed as a whole or with nothing but bytes in them, apart from charlists.
  defp flat_terms do
    [true, false, [] | scalars()] ++ bitstrings()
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

  # %Inspect.Opts{} structs that lack one field each, and one that lacks them all.
  defp incomplete_opts(opts \\ []) do
    opts = struct!(Inspect.Opts, opts ++ @sorted_maps)
    fields = Map.keys(opts) -- [:__struct__]

    [%{__struct__: Inspect.Opts} | Enum.map(fields, &Map.delete(opts, &1))]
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

  # The options that change how a regex literal is spelled or have none of their own, and options that
  # aren't a list of known ones.
  defp regex_options do
    [
      [],
      [:caseless],
      [:dotall, {:newline, :anycrlf}],
      [:export],
      [:extended],
      [:firstline],
      [:multiline],
      [:ungreedy],
      [:unicode, :ucp],
      [:caseless, :multiline, :dotall, {:newline, :anycrlf}, :unicode, :ucp],
      [:unicode, :ucp, :ungreedy, :extended, :firstline, :caseless],
      [:caseless, :caseless],
      [:anchored],
      [:caseless, {:newline, :lf}],
      [:dotall],
      [:dotall, :caseless],
      [:unicode],
      [:ucp, :unicode],
      [{:newline, :anycrlf}, :dotall],
      ["caseless"],
      [{:newline, :anycrlf, 1}],
      ["dotall", {:newline, :anycrlf}],
      [:caseless | :multiline]
    ]
  end

  defp regex_sources do
    [
      "",
      "foo",
      "a/b",
      "a\\/b",
      "a\\\\/b",
      "a\\\\\\/b",
      "\\/\\/",
      "a\\",
      "\#{a}",
      "\\\#{a}",
      "\\\\\#{a}",
      "#a",
      "\\#a",
      ~S'"\d+"\w\\',
      "\0\a\b\d\e\f\n\r\t\v",
      "\x01\x1F",
      "é日本😀",
      "\u00AD\u200B\u2028\uFEFF\uFFFE",
      <<0x80::utf8, 0x9F::utf8, 0xA0::utf8, 0x10FFFF::utf8>>,
      <<255>>,
      <<?a, 255, ?/, 200, ?b>>,
      <<0xE2, 0x82, ?\\, ?/>>,
      <<0xED, 0xA0, 0x80>>
    ]
  end

  # The compiled pattern is left out, since it holds a reference, which can't be passed to the client.
  # The implementation doesn't read it.
  defp regexes do
    for {source, opts} <-
          Enum.map(regex_sources(), &{&1, []}) ++
            Enum.map(regex_options(), &{"a/\#{b}\n\"", &1}) do
      struct!(Regex, opts: opts, source: source)
    end
  end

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

  # Maps with a __struct__ key that aren't valid structs.
  defp struct_maps do
    [
      %{__struct__: Foo},
      %{__struct__: Foo, a: 1..2, b: "é"},
      %{__struct__: 1, a: 1..2},
      Map.delete(%Module8{}, :a),
      Map.put(%Module8{}, :d, 1),
      Map.delete(1..2, :step),
      Map.put(~D[2026-01-02], :d, 1)
    ]
  end

  defp structs do
    [
      ~D[2026-01-02],
      ~D[-0001-01-02],
      Date.new!(12_345, 1, 2),
      Date.range(~D[2026-01-02], ~D[2026-02-03]),
      Date.range(~D[2026-02-03], ~D[2026-01-02], -2),
      ~T[01:02:03],
      ~T[01:02:03.000400],
      ~N[2026-01-02 03:04:05.6],
      ~U[2026-01-02 03:04:05Z],
      %{
        ~U[2026-01-02 03:04:05Z]
        | std_offset: 3_600,
          time_zone: "Europe/Warsaw",
          utc_offset: 3_600,
          zone_abbr: "CEST"
      },
      MapSet.new(),
      MapSet.new([255, 1..3, "a"]),
      MapSet.new([MapSet.new([1])]),
      Version.parse!("1.2.3-rc.1+build"),
      %RuntimeError{},
      %ArgumentError{message: "a\nb"},
      %KeyError{key: 1..2, term: %{a: 1}},
      %Module9{b: 255, c: [1, 2]},
      %Module6{b: 1, c: 1..2},
      %Module6{b: 2},
      %Module7{},
      %Module7{b: 255, c: "a"},
      %Module8{a: %Module8{}, b: 255, c: 1..2}
    ]
  end

  # The implementations, each with terms it prints in different ways and terms of another type.
  defp terms_of_each_impl do
    built_in_terms = terms_of_each_type() ++ bitstrings() ++ lists() ++ nested_terms()

    for({impl, _wrong_term} <- built_in_impls(), do: {impl, built_in_terms}) ++
      [{Inspect.Hologram.Query, queries()}, {Inspect.Regex, regexes()}]
  end

  # Without pids, ports and references (see built_in_terms/0).
  defp terms_of_each_type do
    [
      :a,
      255,
      1.5,
      "abc",
      <<3::3>>,
      [],
      [1, 2],
      {1, 2},
      %{a: 1},
      1..2,
      %Query{entity: Foo},
      &String.trim/1
    ]
  end

  defp terms, do: scalars() ++ bitstrings() ++ lists() ++ ranges() ++ nested_terms()

  # Options that aren't an %Inspect.Opts{}, some of them with the fields of one.
  defp wrong_opts do
    [
      nil,
      [],
      :a,
      1,
      %{},
      %{limit: 0},
      %{limit: 1},
      %{custom_options: []},
      %{__struct__: Foo},
      Map.from_struct(%Inspect.Opts{})
    ]
  end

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

    # An error inside a struct, here a range, is printed as an Inspect.Error, unless it's raised again
    # when the range is printed as a map, which the limit of 0 prevents.
    refused_opts_list = [[base: :abc, limit: 0], [base: :abc, limit: :abc]]

    assert_inspects_like_beam(terms(), opts_list ++ refused_opts_list, context)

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
    assert_inspects_like_beam(structs(), false_opts_list, context)
  end

  test "each type of struct", context do
    opts_list = [
      [],
      [base: :hex],
      [limit: 0],
      [limit: 1],
      [limit: 2],
      [limit: 4],
      [limit: :infinity],
      [pretty: true, width: 10],
      [pretty: true, width: 40, limit: 3],
      [structs: false]
    ]

    nested =
      for struct <- structs() do
        [1, struct, {struct, 255}, %{struct => struct}, %{a: struct}, 1, 2, 3]
      end

    assert_inspects_like_beam(structs() ++ struct_maps() ++ nested, opts_list, context)
  end

  test "regexes", context do
    opts_list = [[], [base: :hex, limit: 1], [printable_limit: 1], [pretty: true, width: 10]]

    # The implementation refuses both.
    others = [
      struct!(Regex, opts: [:caseless], source: :a),
      struct!(Regex, opts: :a, source: "a")
    ]

    assert_inspects_like_beam([regexes() | regexes()], opts_list, context)
    assert_inspects_like_beam(others, [[structs: false] | opts_list], context)

    calls =
      for regex <- others ++ regexes(), opts <- impl_opts(), do: [Inspect.Regex, regex, opts]

    assert_calls_run_like_beam(%{{:impl, 3} => calls}, context)
  end

  test "implementations that raise, throw or exit", context do
    raising =
      for {kind, reason} <- [
            error: %RuntimeError{message: "a\n\nb\n"},
            error: %RuntimeError{message: ""},
            error: %ArgumentError{message: "é"},
            error: :badarith,
            error: {:abc, 255},
            throw: :abc,
            exit: :abc
          ],
          do: %RaisingModule{kind: kind, reason: reason}

    nested =
      for struct_1 <- raising, struct_2 <- raising do
        [%{struct_1 | nested: [struct_2, 255]}, 1, 2]
      end

    opts_list = [
      [],
      [base: :hex, limit: 5],
      [limit: 0],
      [pretty: true, width: 10],
      [safe: false],
      [safe: nil],
      [safe: 1],
      [structs: false]
    ]

    assert_inspects_like_beam(raising ++ nested, opts_list, context)

    calls = for struct <- raising, opts <- impl_opts(), do: [struct, opts]

    assert_calls_run_like_beam(
      %{{:inspect, 2} => calls, {:to_doc, 2} => calls, {:to_doc_with_opts, 2} => calls},
      context
    )
  end

  # Elixir 1.19 refuses these terms, and the client prints them on each version.
  @tag skip: Version.match?(System.version(), "< 1.20.0")
  test "the implementation of structs that have none with terms that aren't structs", context do
    calls =
      for term <- terms_of_each_type() ++ bitstrings() ++ lists() ++ [{}, {[a: 1], "b"}, %{}],
          opts <- [nil, [], :a, %{limit: 1}, %Inspect.Opts{}, %Inspect.Opts{limit: 0}],
          do: [Inspect.Any, term, opts]

    assert_calls_run_like_beam(%{{:impl, 3} => calls}, context)
  end

  test "the implementation of structs that have none", context do
    calls =
      for term <- [%Module8{}, 1..2, ~D[2026-01-02], %RuntimeError{} | queries()],
          opts <- [%Query{entity: Foo} | wrong_opts()] ++ impl_opts(),
          do: [Inspect.Any, term, opts]

    assert_calls_run_like_beam(%{{:impl, 3} => calls}, context)
  end

  test "Inspect.inspect/2 and Inspect.Algebra.to_doc_with_opts/2 on structs", context do
    calls = for struct <- structs(), opts <- impl_opts(), do: [struct, opts]

    assert_calls_run_like_beam(
      %{{:inspect, 2} => calls, {:to_doc_with_opts, 2} => calls},
      context
    )
  end

  test "the hand ports aren't among the compiled functions", context do
    impls =
      [Inspect.Any, Inspect.Atom, Inspect.BitString, Inspect.Float, Inspect.Function] ++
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

  test "the built-in implementations with a term of any type", context do
    calls =
      for {impl, _wrong_term} <- built_in_impls(),
          term <- terms_of_each_type(),
          opts <- impl_opts(),
          do: [impl, term, opts]

    assert_calls_run_like_beam(%{{:impl, 3} => calls}, context)
  end

  test "the built-in implementations with a wrong term and options that raise too", context do
    refused_opts =
      for opts <- [
            [base: :abc],
            [syntax_colors: Enum.map(@colors, fn {key, _color} -> {key, :pink} end)],
            [syntax_colors: [reset: :pink] ++ @colors],
            [syntax_colors: nil],
            [syntax_colors: [number: :pink], base: :abc],
            [syntax_colors: [list: :pink], charlists: :as_lists],
            [syntax_colors: [binary: :pink], limit: 0]
          ],
          do: struct!(Inspect.Opts, opts)

    calls =
      for {impl, wrong_term} <- built_in_impls(),
          opts <- [%Inspect.Opts{custom_options: nil} | refused_opts],
          do: [impl, wrong_term, opts]

    assert_calls_run_like_beam(%{{:impl, 3} => calls}, context)
  end

  test "the implementation of lists with a wrong term and char_lists", context do
    calls =
      for term <- terms_of_each_type(), not is_list(term) do
        [Inspect.List, term, %Inspect.Opts{char_lists: :as_lists}]
      end

    assert_calls_run_like_beam(%{{:impl, 3} => calls}, context)
  end

  # Without a printable limit of 0, which the client treats as any other.
  @tag skip: @skip_with_older_charlists
  test "the implementation of lists with a wrong term and :as_charlists", context do
    calls =
      for term <- terms_of_each_type(),
          not is_list(term),
          opts <- [[charlists: :as_charlists], [char_lists: :as_char_lists]],
          limit <- [1, 4_096, :infinity, -1, 1.0, :abc] do
        [Inspect.List, term, struct!(Inspect.Opts, [printable_limit: limit] ++ opts)]
      end

    assert_calls_run_like_beam(%{{:impl, 3} => calls}, context)
  end

  test "the implementation of floats with an integer", context do
    integers = [
      1,
      -1,
      255,
      9_999_999_999_999_999,
      9_007_199_254_740_993,
      # refused
      0,
      10_000_000_000_000_000,
      -10_000_000_000_000_000,
      Integer.pow(2, 70)
    ]

    calls =
      for integer <- integers, colors <- [[], [number: :red]] do
        [Inspect.Float, integer, %Inspect.Opts{syntax_colors: colors}]
      end

    assert_calls_run_like_beam(%{{:impl, 3} => calls}, context)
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
          structs <- [true, false],
          do: [term, struct!(Inspect.Opts, [structs: structs] ++ @sorted_maps)]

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

  test "the implementations with options that aren't an %Inspect.Opts{}", context do
    calls =
      for {impl, terms} <- terms_of_each_impl(),
          term <- terms,
          opts <- wrong_opts(),
          do: [impl, term, opts]

    assert_calls_run_like_beam(%{{:impl, 3} => calls}, context)
  end

  test "the implementations with an %Inspect.Opts{} without a field", context do
    calls =
      for {impl, terms} <- terms_of_each_impl(),
          term <- terms,
          opts <- incomplete_opts(),
          do: [impl, term, opts]

    assert_calls_run_like_beam(%{{:impl, 3} => calls}, context)
  end

  test "Inspect.Algebra.to_doc/2 and to_doc_with_opts/2 with an %Inspect.Opts{} without a field",
       context do
    calls =
      for term <- [
            1,
            "a",
            <<1::3>>,
            :a,
            1.5,
            [1],
            [a: 1],
            {1},
            %{a: 1},
            1..2,
            struct!(Regex, opts: [], source: "a")
          ],
          opts <- incomplete_opts() ++ incomplete_opts(syntax_colors: [number: :pink]),
          opts <- [opts, Map.delete(opts, :safe)],
          do: [term, opts]

    assert_calls_run_like_beam(
      %{{:to_doc, 2} => calls, {:to_doc_with_opts, 2} => calls},
      context
    )
  end

  test "options that aren't an %Inspect.Opts{}", context do
    doc_calls = for term <- [1, "a", [1]], opts <- wrong_opts(), do: [term, opts]
    impl_calls = for opts <- wrong_opts(), do: [1, opts]

    assert_calls_run_like_beam(
      %{
        {:inspect, 2} => [[1, %Inspect.Opts{}] | impl_calls],
        {:to_doc, 2} => [[1, %Inspect.Opts{}] | doc_calls],
        {:to_doc_with_opts, 2} => [[1, %Inspect.Opts{}] | doc_calls]
      },
      context
    )
  end

  test "inspect_fun", context do
    names = [:change_opts, :mark, :no_doc, :pass, :raise, :raise_for_structs, :replace_structs]

    opts_list = [
      [],
      [base: :hex, limit: 3],
      [limit: 0],
      [limit: 1],
      [limit: :infinity],
      [pretty: true, width: 10],
      [safe: false],
      [structs: false]
    ]

    nested =
      for struct <- structs() ++ queries(), do: [1, struct, {struct, 255}, %{a: struct}, 2, 3]

    terms = built_in_terms() ++ ranges() ++ queries() ++ structs() ++ struct_maps() ++ nested

    calls =
      for name <- names, term <- terms, opts <- opts_list do
        [:inspect, name, term, opts ++ @sorted_maps]
      end

    assert_calls_run_like_beam(%{{:custom, 4} => calls}, context)
  end

  test "inspect_fun that gives no document for a part of a regex", context do
    regex = struct!(Regex, opts: [:anchored], source: "a")

    calls =
      for name <- [:no_doc_for_binaries, :no_doc_for_lists],
          opts <- [[], [safe: false]],
          do: [:inspect, name, regex, opts ++ @sorted_maps]

    assert_calls_run_like_beam(%{{:custom, 4} => calls}, context)
  end

  test "inspect_fun, Inspect.Algebra.to_doc/2 and to_doc_with_opts/2", context do
    calls =
      for function <- [:to_doc, :to_doc_with_opts],
          name <- [:change_opts, :mark, :no_doc, :raise],
          term <- built_in_terms() ++ structs(),
          opts <- impl_opts(),
          do: [function, name, term, opts]

    assert_calls_run_like_beam(%{{:custom, 4} => calls}, context)
  end

  # Tests of other modules run at the same time, but only the ones in this module's group print the atom the
  # function changes.
  test "Inspect.Opts.default_inspect_fun/1", context do
    marked = :inspect_fun_test

    calls =
      for term <- [
            marked,
            [1, marked],
            %{marked => 1..2},
            %Module9{b: marked},
            %Module8{a: marked}
          ],
          opts <- [[], [limit: 1], [structs: false]],
          do: [term, opts ++ @sorted_maps]

    assert_calls_run_like_beam(%{{:default, 2} => calls}, context)
  end

  test "Inspect.Algebra.color_doc/3", context do
    docs = ["a", [], ["a" | "b"], :doc_line, {:doc_group, "a", :normal}, nil, 1, {:abc, "a"}]

    syntax_colors = [
      # without a color for the key
      [],
      [number: :red],
      [atom: nil],
      [atom: false],
      # with a color
      [atom: :red],
      [atom: :red, atom: :blue],
      [atom: [:bright, [:red | "\e[4m"]]],
      [atom: "\e[38;5;208m"],
      [atom: "not a code"],
      [atom: []],
      # with a reset
      [reset: :yellow],
      [atom: :red, reset: :yellow],
      [atom: :red, reset: [:reset, :yellow]],
      [atom: :red, reset: nil],
      [atom: :red, reset: false],
      # unknown names and colors that aren't ANSI data
      [atom: :pink],
      [atom: true],
      [atom: :red, reset: :pink],
      [atom: :pink, reset: :brown],
      [atom: 1.5],
      [atom: {:red, "a"}],
      [atom: :red, reset: %{}],
      # not a keyword list
      nil,
      %{atom: :red},
      [:red],
      [{:atom}],
      [{:atom, :red, :blue}],
      [{:atom, :red}, {:reset}],
      [{"atom", :red}],
      [{:number, :red} | :blue],
      [{:atom, :red} | :blue]
    ]

    all_opts = [nil, [] | Enum.map(syntax_colors, &%Inspect.Opts{syntax_colors: &1})]

    calls =
      for(doc <- docs, opts <- all_opts, do: [doc, :atom, opts]) ++
        for key <- [:reset, :number, nil, "atom", 1],
            colors <- [[], [atom: :red, reset: :yellow, nil: :blue]],
            do: ["a", key, %Inspect.Opts{syntax_colors: colors}]

    assert_calls_run_like_beam(%{{:color_doc, 3} => calls}, context)
  end

  test "syntax_colors", context do
    opts_list =
      for color_opts <- color_opts(),
          opts <- [
            [],
            [base: :hex],
            [binaries: :as_binaries],
            [binaries: :as_binaries, base: :hex, limit: 2],
            [binaries: :as_binaries, pretty: true, width: 10],
            [binaries: :as_strings],
            [limit: 0],
            [limit: 1]
          ],
          do: opts ++ color_opts

    assert_inspects_like_beam(flat_terms() ++ charlists(), opts_list, context)

    printable_limits = [printable_limit: 0, printable_limit: 2]
    limit_opts_list = for limit <- printable_limits, opts <- color_opts(), do: [limit | opts]

    assert_inspects_like_beam(bitstrings(), limit_opts_list, context)
  end

  @tag skip: @skip_with_older_charlists
  test "syntax_colors, charlists", context do
    terms = [[], ~c"abc", [0, 7, 34, 0xE9, 0x200B], [35, 123, 97]]

    opts_list =
      for color_opts <- color_opts(), limit <- [0, 2, :infinity] do
        [charlists: :as_charlists, printable_limit: limit] ++ color_opts
      end

    assert_inspects_like_beam(terms, opts_list, context)
  end

  test "syntax_colors, terms in other terms", context do
    opts_list =
      for color_opts <- color_opts(),
          opts <- [
            [],
            [limit: 0],
            [limit: 2],
            [pretty: true, width: 10],
            [pretty: true, width: 40, limit: 3],
            [structs: false]
          ],
          do: opts ++ color_opts

    terms = lists() ++ nested_terms() ++ ranges()

    assert_inspects_like_beam(terms, opts_list, context)
    assert_inspects_like_beam(terms, [[charlists: :as_lists, syntax_colors: @colors]], context)

    assert_inspects_like_beam(
      big_terms(),
      [[syntax_colors: @colors] ++ @more_than_100_items],
      context
    )
  end

  test "syntax_colors, structs", context do
    opts_list =
      for color_opts <- [
            [syntax_colors: @colors],
            [syntax_colors: [reset: :light_black] ++ @colors],
            [syntax_colors: [atom: :red, number: :blue]],
            [syntax_colors: [map: :red]]
          ],
          opts <- [[], [limit: 2], [pretty: true, width: 10], [structs: false]],
          do: opts ++ color_opts

    nested = for struct <- structs(), do: [1, {struct, 255}, %{struct => struct}, %{a: struct}]

    assert_inspects_like_beam(
      structs() ++ struct_maps() ++ queries() ++ nested,
      opts_list,
      context
    )
  end

  test "syntax_colors, regexes", context do
    opts_list = [
      [syntax_colors: @colors],
      [syntax_colors: [reset: :light_black] ++ @colors],
      [syntax_colors: [string: :red]],
      # The text of the error has no colors
      [syntax_colors: [regex: :pink, string: :red]],
      [syntax_colors: [regex: :pink, string: :red], safe: false],
      [syntax_colors: @colors, pretty: true, width: 10]
    ]

    assert_inspects_like_beam(regexes(), opts_list, context)
  end

  test "syntax_colors, refused colors", context do
    unknown_names = for {key, _color} <- @colors, do: [syntax_colors: [{key, :pink}]]

    others = [
      [syntax_colors: [reset: :pink] ++ @colors],
      [syntax_colors: [reset: nil] ++ @colors],
      [syntax_colors: nil],
      [syntax_colors: %{number: :red}],
      [syntax_colors: [{:number}]],
      # which one raises when more are refused
      [syntax_colors: [binary: :pink, number: :brown], binaries: :as_binaries],
      [syntax_colors: [binary: :pink], binaries: :as_binaries, base: :abc],
      [syntax_colors: [binary: :pink], binaries: :as_binaries, limit: :abc],
      [syntax_colors: [number: :pink], binaries: :as_binaries, base: :abc],
      [syntax_colors: [number: :pink], binaries: :as_binaries, limit: :abc],
      [syntax_colors: [string: :pink], printable_limit: :abc]
    ]

    assert_inspects_like_beam(flat_terms(), unknown_names ++ others, context)

    charlist_opts_list = [
      [syntax_colors: [charlist: :pink]],
      [syntax_colors: [charlist: :red, reset: :pink]]
    ]

    assert_inspects_like_beam(charlists(), charlist_opts_list, context)
  end

  test "syntax_colors, refused colors of terms in other terms", context do
    terms =
      charlists() ++
        [
          [1, :a],
          [1 | :a],
          [a: 1],
          [a: []],
          {},
          {1, :a},
          {[1], %{}},
          %{},
          %{a: 1},
          %{1 => :a},
          %{{1} => [a: 1]},
          [1..2],
          %Query{entity: Foo, filter: [{:a, :==, 255}]},
          %Module6{b: 1, c: 1..2},
          %Module8{}
        ]

    unknown_names =
      for key <- [:atom, :list, :map, :number, :tuple],
          opts <- [[], [limit: 0], [safe: false]],
          do: [syntax_colors: [{key, :pink}]] ++ opts

    # Which one raises when more are refused
    others = [
      [syntax_colors: [atom: :pink, number: :brown]],
      [syntax_colors: [charlist: :pink, list: :brown]],
      [syntax_colors: [list: :pink, number: :brown]],
      [syntax_colors: [map: :pink, atom: :brown, number: :gold]],
      [syntax_colors: [tuple: :pink, number: :brown, list: :gold]],
      [syntax_colors: [list: :pink, map: :brown, tuple: :gold], limit: :abc],
      [syntax_colors: [list: :pink], printable_limit: :abc],
      [syntax_colors: [atom: :pink], limit: :abc],
      [syntax_colors: [reset: :pink] ++ @colors],
      [syntax_colors: nil],
      [syntax_colors: [{:list}, {:map}, {:tuple}]]
    ]

    assert_inspects_like_beam(terms, unknown_names ++ others, context)
  end

  test "syntax_colors, char_lists with refused colors", context do
    opts_list =
      for char_lists <- [:as_char_lists, :as_lists],
          colors <- [[list: :pink], [charlist: :pink, list: :brown]],
          do: [char_lists: char_lists, syntax_colors: colors]

    assert_inspects_like_beam([[1, 2] | charlists()], opts_list, context)
  end

  test "syntax_colors, the implementations and Inspect.Algebra.to_doc_with_opts/2", context do
    impls = [
      {Inspect.Atom, [nil, true, false, :a, Foo.Bar]},
      {Inspect.BitString, bitstrings()},
      {Inspect.Float, [1.0, -1.0e-7]},
      {Inspect.Integer, [0, -255]},
      {Inspect.List, lists()},
      {Inspect.Map, Enum.filter(nested_terms(), &is_map/1) ++ ranges()},
      {Inspect.Hologram.Query, queries()},
      {Inspect.Regex, [struct!(Regex, opts: [:caseless], source: "a/b")]},
      {Inspect.Tuple, Enum.filter(nested_terms(), &is_tuple/1)}
    ]

    all_opts =
      for color_opts <- color_opts(), opts <- impl_opts(), do: struct!(opts, color_opts)

    impl_calls =
      for {impl, terms} <- impls, term <- terms, opts <- all_opts, do: [impl, term, opts]

    doc_terms = flat_terms() ++ lists() ++ nested_terms() ++ queries()
    doc_calls = for term <- doc_terms, opts <- all_opts, do: [term, opts]

    assert_calls_run_like_beam(
      %{{:impl, 3} => impl_calls, {:to_doc_with_opts, 2} => doc_calls},
      context
    )
  end

  test "syntax_colors, inspect_fun", context do
    terms = [
      1,
      [2, 1, 2, <<255>>, :b],
      [2, :a, 2, <<255>>, :b],
      {2, [1, 2], 2, :a, 2},
      %{2 => 1, 3 => 4},
      [a: 1, b: 2],
      %{a: 1, b: [2]}
    ]

    calls =
      for name <- [:change_colors, :mark],
          term <- terms,
          opts <- [[], [syntax_colors: [binary: :green, number: :blue]], [syntax_colors: @colors]],
          do: [:inspect, name, term, opts ++ @sorted_maps]

    assert_calls_run_like_beam(%{{:custom, 4} => calls}, context)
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
