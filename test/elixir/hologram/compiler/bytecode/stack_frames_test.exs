defmodule Hologram.Compiler.Bytecode.StackFramesTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.Bytecode.BeamFile

  @moduletag :tmp_dir

  # t/2 returns {function, lines} for each frame of the module and of erlang, where the lines are
  # empty for a frame without a line, like the frame of a BIF.
  @trace """
  t(Name, List) ->
    try {ok, run(Name, List)}
    catch _:_:Stacktrace ->
      [{Function, [Line || {line, Line} <- Location]}
       || {Module, Function, _, Location} <- Stacktrace, Module =:= ?MODULE_NAME orelse Module =:= erlang]
    end.
  """

  # Each function is on one line, so its frames differ only in the call they are at. Each can also
  # return, or the BEAM would make its calls tail calls, which leave no frame.
  @source """
  -module(stack_frames_test).
  -export([apply3/1, t/2]).
  #{String.replace(@trace, "?MODULE_NAME", "stack_frames_test")}
  run(two_calls, List) -> {two_calls(List)};
  run(three_calls, List) -> {three_calls(List)};
  run(bif, List) -> {bif(List)};
  run(apply2, List) -> {apply2(List)};
  run(apply3, List) -> {stack_frames_test:apply3(List)};
  run(bad_fun, List) -> {bad_fun(List)};
  run(match, List) -> {match(List)};
  run(raise_result, List) -> {raise_result(List)};
  run(bif_result, List) -> {bif_result(List)};
  run(nested_bifs, List) -> {nested_bifs(List)};
  run(raise_after_label, List) -> {raise_after_label(List)};
  run(raise_or_call, List) -> {raise_or_call(List)};
  run(raise_later, List) -> {raise_later(List)};
  run(one_call, List) -> {one_call(List)}.
  two_calls([]) -> []; two_calls([H | T]) -> [check(H), two_calls(T)].
  three_calls(L) -> case L of [] -> []; [r] -> error(oops); [a | T] -> {three_calls(T)}; [b | T] -> {three_calls(T), 1}; [c | T] -> {three_calls(T), 2} end.
  bif([H]) -> hd(H); bif([H | T]) -> {H, bif(T)}.
  apply2([]) -> []; apply2([H | T]) -> {apply(fun apply2/1, case H of r -> not_args; _ -> [T] end)}.
  apply3([]) -> []; apply3([H | T]) -> {H:apply3(T)}.
  bad_fun([]) -> []; bad_fun([H | T]) -> {(case H of r -> not_fun; _ -> fun bad_fun/1 end)(T)}.
  match([{X}]) -> ok = X; match([H | T]) -> {H, match(T)}.
  raise_result([]) -> a; raise_result([_ | T]) -> error(raise_result(T)).
  bif_result([]) -> a; bif_result([_ | T]) -> {list_to_atom(bif_result(T))}.
  nested_bifs([]) -> a; nested_bifs([_ | T]) -> {list_to_float(atom_to_list(nested_bifs(T)))}.
  raise_after_label([]) -> a; raise_after_label([H | T]) -> X = case H of 1 -> check(H); _ -> raise_after_label(T) end, error(X).
  raise_or_call([]) -> a; raise_or_call([H | T]) -> case H of 1 -> error(raise_or_call(T)); _ -> {raise_or_call(T)} end.
  raise_later([]) -> a; raise_later([_ | T]) -> error({raise_later(T)}).
  one_call([]) -> []; one_call([r]) -> error(oops); one_call([_ | T]) -> {one_call(T)}.
  check(r) -> error(oops); check(X) -> X.
  """

  # A page's bundle defines the ports through the same wrapper, which gives them their frames.
  @setup_js """
  for (const [name, arity] of [["apply", 2], ["apply", 3], ["atom_to_list", 1], ["hd", 1], ["list_to_atom", 1], ["list_to_float", 1]]) {
    Interpreter.defineErlangFunction("erlang", name, arity, Erlang[`${name}/${arity}`]);
  }

  Interpreter.defineAsyncErlangFunction("erlang", "apply", 2, Erlang["apply@async/2"]);
  """

  # Checks that plain, waiting and pausable code give the frames the BEAM gives, and returns their
  # functions.
  defp assert_frames_like_beam(binary, calls, tmp_dir) do
    beam_results = run_beam(binary, calls)

    beam_file = BeamFile.read(binary)
    mfas = MapSet.new(beam_file.functions, &{beam_file.module, &1.name, &1.arity})

    for mode_opts <- [[], [async_mfas: mfas], [pausable: :all]] do
      opts = [setup_js: @setup_js, stacktraces: true] ++ mode_opts
      assert run_js(beam_file, calls, tmp_dir, opts) == beam_results
    end

    Enum.map(beam_results, fn {:ok, frames} -> Enum.map(frames, &elem(&1, 0)) end)
  end

  test "calls on the same line keep an entry each, and repeated frames of one call share one", %{
    tmp_dir: tmp_dir
  } do
    calls = [
      t: [:two_calls, [1, 2, 3, :r]],
      t: [:three_calls, [:a, :b, :b, :c, :a, :r]],
      t: [:bif, [1, 2, 3]],
      t: [:apply2, [1, 2, :r]],
      t: [:apply3, [:stack_frames_test, :stack_frames_test, 1]],
      t: [:bad_fun, [1, 2, :r]],
      t: [:match, [1, 2, {:a}]],
      t: [:one_call, [1, 2, 3, :r]],
      t: [:raise_result, [1, 2, 3]],
      t: [:bif_result, [1, 2, 3]],
      t: [:nested_bifs, [1, 2, 3]],
      t: [:raise_after_label, [2, 2, 2]],
      t: [:raise_or_call, [2, 2, 1, 1]],
      t: [:raise_later, [1, 2, 3]]
    ]

    assert @source
           |> compile_erlang()
           |> assert_frames_like_beam(calls, tmp_dir) == [
             [:check, :two_calls, :two_calls, :run, :t],
             [
               :three_calls,
               :three_calls,
               :three_calls,
               :three_calls,
               :three_calls,
               :run,
               :t
             ],
             [:hd, :bif, :bif, :run, :t],
             [:apply, :apply2, :apply2, :run, :t],
             [:apply, :apply3, :apply3, :run, :t],
             [:bad_fun, :bad_fun, :run, :t],
             [:match, :match, :run, :t],
             [:one_call, :one_call, :run, :t],
             [:raise_result, :run, :t],
             [:list_to_atom, :bif_result, :run, :t],
             [:list_to_float, :nested_bifs, :nested_bifs, :run, :t],
             [:raise_after_label, :run, :t],
             [:raise_or_call, :raise_or_call, :run, :t],
             [:raise_later, :raise_later, :run, :t]
           ]
  end

  test "a call without a line has an entry without a location", %{tmp_dir: tmp_dir} do
    source = """
    -module(stack_frames_test_no_line).
    -export([t/2]).
    #{String.replace(@trace, "?MODULE_NAME", "stack_frames_test_no_line")}
    run(no_line, List) -> {no_line(List)}.
    no_line([H | T]) ->
      Checked = check(H),
      {Checked, no_line(T)};
    no_line([]) -> [].
    check(r) -> error(oops); check(X) -> X.
    """

    calls = [t: [:no_line, [1, 2, :r]]]
    binary = compile_without_line(source, :no_line)

    assert [
             {:ok,
              [
                {:check, _check_line},
                {:no_line, [_no_line_line]},
                {:no_line, []},
                {:run, _run_line},
                {:t, _t_line}
              ]}
           ] =
             run_beam(binary, calls)

    assert assert_frames_like_beam(binary, calls, tmp_dir) == [
             [:check, :no_line, :no_line, :run, :t]
           ]
  end

  # Compiles the source with the line taken off the calls of the function to itself, like in code
  # that a parse transform or a macro generated.
  defp compile_without_line(source, name) do
    forms =
      source
      |> String.to_charlist()
      |> :merl.quote()
      |> Enum.map(fn
        {:function, anno, ^name, arity, clauses} ->
          {:function, anno, name, arity, drop_line(clauses, name)}

        form ->
          form
      end)

    {:ok, _module, binary} = :compile.noenv_forms(forms, [:binary])
    binary
  end

  defp drop_line({:call, _anno, {:atom, _atom_anno, name}, args}, name),
    do: {:call, 0, {:atom, 0, name}, args}

  defp drop_line(form, name) when is_list(form), do: Enum.map(form, &drop_line(&1, name))

  defp drop_line(form, name) when is_tuple(form) do
    form
    |> Tuple.to_list()
    |> drop_line(name)
    |> List.to_tuple()
  end

  defp drop_line(form, _name), do: form
end
