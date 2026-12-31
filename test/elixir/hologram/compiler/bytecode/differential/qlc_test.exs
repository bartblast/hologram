defmodule Hologram.Compiler.Bytecode.Differential.QlcTest do
  # Not async, because qlc_pt changes the depth of stacktraces for the whole node.
  use Hologram.Test.BasicCase, async: false
  import Hologram.Test.BytecodeRunner

  @moduletag :tmp_dir

  # Gives the lists of the queries, since a handle holds funs. The BEAM checks a query with the Erlang
  # compiler, and the client with erl_lint.
  test ":qlc.string_to_handle/1,2,3", %{tmp_dir: tmp_dir} do
    source = """
    -module(qlc_string_to_handle).
    -export([append/2, run/1, run/2, run/3]).

    append(Query1, Query2) ->
      qlc:e(qlc:append(qlc:string_to_handle(Query1), qlc:string_to_handle(Query2))).

    run(Query) -> evaluate(qlc:string_to_handle(Query)).
    run(Query, Options) -> evaluate(qlc:string_to_handle(Query, Options)).
    run(Query, Options, Bindings) -> evaluate(qlc:string_to_handle(Query, Options, Bindings)).

    evaluate({error, _Module, _Reason} = Error) -> Error;
    evaluate(Handle) -> qlc:e(Handle).
    """

    # erl_eval can't make a fun with more than 20 args, so qlc_pt handles a larger tuple another way.
    large_tuple = Enum.map_join(1..23, ",", &"X#{&1}")
    large_value = Enum.map_join(1..23, ",", &to_string/1)

    calls = [
      run: [~c"[X || X <- [1,2,3], X > 1]."],
      run: [~c"[{X,Y} || X <- [1,2], Y <- [a,b]]."],
      run: [~c"[{#{large_tuple}} || {#{large_tuple}} <- [{#{large_value}}]]."],
      run: [~c"[X || X <- [2,1,2,1]].", [:unique, :cache]],
      run: [~c"[X + Y || X <- L].", [], [L: [1, 2, 3], Y: 10]],
      append: [~c"[X || X <- [1,2]].", ~c"[Y || Y <- [3,4]]."],
      # A scan error, a parse error, a used generator variable and an unbound variable.
      run: [~c"[X || X <- [\"a]]."],
      run: [~c"[X || X <- ]."],
      run: [~c"[X || X <- [1], Y <- [X || X <- [2]], Z <- X]."],
      run: [~c"[X || X <- L]."]
    ]

    opts =
      otp_module_opts([
        :digraph,
        :digraph_utils,
        :epp,
        :erl_anno,
        :erl_bits,
        :erl_eval,
        :erl_expand_records,
        :erl_features,
        :erl_internal,
        :erl_lint,
        :erl_parse,
        :erl_scan,
        :erlang,
        :erts_internal,
        :ets,
        :eval_bits,
        :filename,
        :gb_sets,
        :io_lib,
        :lists,
        :maps,
        :ms_transform,
        :orddict,
        :ordsets,
        :os,
        :otp_internal,
        :proplists,
        :qlc,
        :qlc_pt,
        :sets,
        :sofs,
        :string,
        :unicode_util
      ])

    # qlc_pt doesn't put the depth of stacktraces back.
    depth = :erlang.system_flag(:backtrace_depth, 20)
    :erlang.system_flag(:backtrace_depth, depth)
    on_exit(fn -> :erlang.system_flag(:backtrace_depth, depth) end)

    assert_runs_like_beam(source, calls, tmp_dir, opts)
  end
end
