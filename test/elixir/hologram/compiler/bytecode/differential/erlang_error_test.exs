defmodule Hologram.Compiler.Bytecode.Differential.ErlangErrorTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.Differential

  alias Hologram.Compiler.CallGraph
  alias Hologram.Test.BytecodeRunner

  @moduletag :tmp_dir

  @formatter_module __MODULE__.Formatter

  # Compiled from a string, since a BEAM file of a module defined in a test isn't kept.
  @formatter_source """
  defmodule #{inspect(@formatter_module)} do
    def format_error(:badarg, [{_module, _function, _args, opts} | _rest]) do
      %{1 => "one", 3 => :three, reason: "why", x: opts[:error_info][:pretty_printer].("a")}
    end

    def format_error(:exit, _stacktrace), do: exit(:x)
    def format_error(:general, _stacktrace), do: %{general: ["gen", ?x, "é"]}

    def format_error(:general_with_reason, _stacktrace) do
      %{general: "gen", reason: "because"}
    end

    def format_error(:invalid_utf8, _stacktrace), do: %{1 => <<255>>}
    def format_error(:nil_general, _stacktrace), do: %{general: nil}
    def format_error(:none, _stacktrace), do: %{}
    def format_error(:not_a_map, _stacktrace), do: [1]
    def format_error(:raise, _stacktrace), do: raise("x")
    def format_error(:system_limit, _stacktrace), do: %{general: "gen", reason: :not_a_binary}
    def format_error(:throw, _stacktrace), do: throw(:x)

    def other(_reason, _stacktrace), do: %{2 => "two"}
  end
  """

  # What the port and the formatters call, and the BadStructError that Elixir 1.20 doesn't have.
  @other_modules Enum.filter(
                   [
                     :erl_erts_errors,
                     :erl_kernel_errors,
                     :erl_stdlib_errors,
                     :io_lib,
                     :proplists,
                     BadStructError,
                     RuntimeError
                   ],
                   &Code.ensure_loaded?/1
                 )

  setup_all do
    [{@formatter_module, formatter_binary}] = Code.compile_string(@formatter_source)

    other_modules = [formatter_binary | @other_modules] ++ elixir_modules(ErlangError)

    ported =
      CallGraph.manually_ported_elixir_mfas() ++
        BytecodeRunner.otp_module_opts([:erlang])[:ported]

    prepared_other_modules =
      prepare_other_modules(other_modules, main: ErlangError, ported: ported)

    [prepared_other_modules: prepared_other_modules]
  end

  defp apply_calls do
    modules = [%{a: 1}, %{nil: 1}, "x", 1, :mod, nil, {1}, [1], %{"a b": 2}]

    calls =
      for module <- modules, function <- [:a, nil, :"a b", :f, 1], args <- [[], [1], :x] do
        opts = [error_info: %{module: :erl_erts_errors}]

        [:badarg, [{:erlang, :apply, [module, function, args], opts}]]
      end

    other_calls = [
      [:badarg, [{:erlang, :apply, 3, []}]],
      [:badarg, [{:erlang, :apply, [1, 2], []}]]
    ]

    calls ++ other_calls
  end

  defp formatter_calls do
    reasons = [
      :badarg,
      :exit,
      :general,
      :general_with_reason,
      :invalid_utf8,
      :nil_general,
      :none,
      :not_a_map,
      :raise,
      :system_limit,
      :throw,
      {:badarg, 1},
      {:badkey, 1, 2, 3},
      {:x, 1}
    ]

    opts_list = [
      [error_info: %{}],
      [error_info: %{module: @formatter_module}],
      [error_info: %{function: :other}],
      [error_info: %{module: @formatter_module, function: :other}],
      [line: 1],
      [file: ~c"a", error_info: %{module: @formatter_module, a: 1}, line: 2]
    ]

    for reason <- reasons, args <- [[1, 2, 3], [], 3, 1, 0], opts <- opts_list do
      [reason, [{@formatter_module, :f, args, opts}, {:x, :y, 1, []}]]
    end
  end

  # The reason and the two top frames of errors that real calls raise.
  defp raised_calls do
    mfas = [
      {:binary, :part, ["a", {3, 4}]},
      {:binary, :split, ["a", ""]},
      {:erlang, :+, [1, :a]},
      {:erlang, :binary_part, ["abc", 5, 1]},
      {:erlang, :binary_to_atom, ["é" <> <<255>>, :foo]},
      {:erlang, :binary_to_atom, [1]},
      {:erlang, :binary_to_atom, [String.duplicate("a", 300)]},
      {:erlang, :element, [5, {1}]},
      {:erlang, :hd, [[]]},
      {:erlang, :list_to_atom, [List.duplicate(?a, 300)]},
      {:erlang, :list_to_integer, [~c"x"]},
      {:erlang, :map_get, [:a, %{}]},
      {:foo, :bar, []},
      {:foo, :bar, [1]},
      {:lists, :keyfind, [1, 0, []]},
      {:lists, :nth, [0, []]},
      {:lists, :reverse, [:a, []]},
      {:maps, :get, [:a, %{b: 1}]},
      {:maps, :get, [:a, 1]},
      {:maps, :update, [:a, 1, %{b: 1}]},
      {:math, :sqrt, [-1]},
      {:unicode, :characters_to_binary, [:a]},
      {List, :first, [1, 2]}
    ]

    for {module, function, args} <- mfas do
      try do
        apply(module, function, args)
        flunk("#{inspect(module)}.#{function} didn't raise")
      catch
        :error, reason -> [reason, Enum.take(__STACKTRACE__, 2)]
      end
    end
  end

  defp tagged_calls do
    tags = [
      :badarg,
      :badarity,
      :badfun,
      :badkey,
      :badmap,
      :badmatch,
      :badstruct,
      :bogus,
      :case_clause,
      :else_clause,
      :try_clause
    ]

    stacktraces = [
      [],
      [{:erlang, :map_get, [:a, %{b: 2}], []}],
      [{:maps, :get, [:a, %{b: 2}], []}],
      [{:maps, :update, [1, 2, 3], []}],
      [{Map, :get_and_update!, [%{q: 1}, 2, 3], []}],
      [{Map, :update!, [%{q: 1}, 2, 3], []}],
      [{Map, :update!, 3, []}]
    ]

    pairs =
      for tag <- tags, term <- terms(), stacktrace <- stacktraces, do: [{tag, term}, stacktrace]

    triples =
      for tag <- [:badarg, :badbool, :badkey, :badmap, :badstruct],
          term_1 <- [:and, :a, "s"],
          term_2 <- terms() do
        [{tag, term_1, term_2}, []]
      end

    pairs ++ triples
  end

  # Without the terms whose text the client gives differently: maps with several atom keys or more than
  # 32 keys, and lists of more items than the server's inspect/2 shows.
  defp terms do
    [
      1,
      "a",
      :a,
      nil,
      %{a: 1},
      [a: 1],
      {1, 2},
      [1, 2],
      String.duplicate("a", 200),
      Enum.to_list(1..20),
      1..2,
      ~D[2026-01-02],
      %RuntimeError{message: "a"},
      %{a: MapSet.new([1])}
    ]
  end

  defp untagged_calls do
    reasons = [
      1,
      1.5,
      "s",
      :badarg,
      :badarith,
      :badkey,
      :badmatch,
      :cond_clause,
      :function_clause,
      :system_limit,
      :undef,
      :x,
      nil,
      [],
      [1],
      %{a: 1},
      {},
      {"badarg", 1},
      {:badarg},
      {:badarith, 1},
      {:badarity, {1, []}},
      {:badarity, {1}},
      {:badfun},
      {:badkey},
      {:badmap, 1, 2},
      {:nocatch, 1},
      {:undef, 1},
      {{:badarg}, 1}
    ]

    stacktraces = [
      [],
      [1],
      [{1, 2}],
      [{:m, [], []}],
      [{:m, :f, 1, []} | :z],
      [{:m, :f, 2, []}],
      [{:m, :f, [1, 2], []}],
      [{:m, :f, [1, 2], [error_info: 1]}],
      :x,
      nil
    ]

    for reason <- reasons, stacktrace <- stacktraces, do: [reason, stacktrace]
  end

  test "ErlangError.normalize/2", %{
    prepared_other_modules: prepared_other_modules,
    tmp_dir: tmp_dir
  } do
    calls =
      apply_calls() ++
        formatter_calls() ++ raised_calls() ++ tagged_calls() ++ untagged_calls()

    run =
      assert_module_runs_like_beam(ErlangError, tmp_dir,
        only: [normalize: 2],
        args: %{{:normalize, 2} => calls},
        on_beam_limit: :flunk,
        prepared_other_modules: prepared_other_modules,
        setup_js: BytecodeRunner.ported_functions_js()
      )

    # A call that reached a function the client lacks wasn't compared.
    assert run.skipped_calls == %{}
  end
end
