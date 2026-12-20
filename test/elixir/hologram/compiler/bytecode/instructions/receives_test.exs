defmodule Hologram.Compiler.Bytecode.Instructions.ReceivesTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Instructions.Calls
  alias Hologram.Compiler.Bytecode.Instructions.Moves
  alias Hologram.Compiler.Bytecode.Instructions.Receives

  @families [Moves, Calls, Receives]

  @bad_timeouts [-1, 4_294_967_296, 2 ** 64, :abc, 0.0]

  @would_wait_crash "HologramInterpreterError: receive has no matching message and would have " <>
                      "to wait, which compiled code can't do yet"

  # f/1 of module m with entry label 2, fail label 1 and a local label 3 at the end.
  defp beam_file(body, location) do
    %BeamFile{
      module: :m,
      exports: MapSet.new([{:f, 1}]),
      functions: [
        %{
          name: :f,
          arity: 1,
          entry: 2,
          fail: 1,
          location: location,
          body: body ++ [{:label, 3}, :return]
        }
      ]
    }
  end

  defp compile(body, location \\ nil) do
    body
    |> beam_file(location)
    |> Bytecode.compile(@families)
  end

  defp assert_keys(binary, keys) do
    used = instruction_keys(binary)
    assert Enum.all?(keys, &(&1 in used)), "#{inspect(keys)} not all in #{inspect(used)}"
  end

  describe "encoding" do
    test "loop_rec" do
      assert compile([{:loop_rec, {:f, 3}, {:x, 0}}]) =~
               "\nx0 = Interpreter.receivePeek(); " <>
                 "if (x0 === undefined) {label = 3; continue body;}\n"
    end

    test "loop_rec_end" do
      assert compile([{:loop_rec_end, {:f, 3}}]) =~
               "\nInterpreter.receiveNext(); {label = 3; continue body;}\n"
    end

    test "recv_marker_bind" do
      assert compile([{:recv_marker_bind, {:x, 1}, {:x, 0}}]) == compile([])
    end

    test "recv_marker_clear" do
      assert compile([{:recv_marker_clear, {:x, 1}}]) == compile([])
    end

    test "recv_marker_reserve" do
      js = compile([{:recv_marker_reserve, {:y, 0}}])

      assert js =~ "\nconst c0 = Type.integer(0n);\n"
      assert js =~ "\nlet y0;\n"
      assert js =~ "\ny0 = c0;\n"
    end

    test "recv_marker_use" do
      assert compile([{:recv_marker_use, {:x, 1}}]) == compile([])
    end

    test "remove_message" do
      assert compile([:remove_message]) =~ "\nInterpreter.receiveRemove();\n"
    end

    test "send" do
      js = compile([:send])

      assert js =~ "\nlet x1;\n"
      assert js =~ ~s/\nx0 = Erlang["send\/2"](x0, x1);\n/
      refute js =~ "setFrameLocation"
    end

    test "send writes the location first when it is set" do
      assert compile([:send], {~c"m.erl", 4}) =~
               ~s/\nInterpreter.setFrameLocation("m.erl", 4);\n/ <>
                 ~s/x0 = Erlang["send\/2"](x0, x1);\n/
    end

    test "send is listed as a call of erlang:send/2" do
      calls =
        [:send]
        |> beam_file(nil)
        |> Bytecode.list_calls(@families)

      assert calls == %{{:f, 1} => MapSet.new([{:erlang, :send, 2}])}
    end

    test "timeout" do
      assert compile([:timeout]) =~ "\nInterpreter.receiveReset();\n"
    end

    test "wait" do
      assert compile([{:wait, {:f, 3}}]) =~ "\nInterpreter.raiseReceiveWouldWait();\n"
    end

    test "wait_timeout" do
      js = compile([{:wait_timeout, {:f, 3}, {:x, 0}}])

      assert js =~ "\nInterpreter.receiveWaitTimeout(x0);\n"
      refute js =~ "setFrameLocation"
    end

    test "wait_timeout with a constant" do
      js = compile([{:wait_timeout, {:f, 3}, {:integer, 5}}])

      assert js =~ "\nconst c0 = Type.integer(5n);\n"
      assert js =~ "\nInterpreter.receiveWaitTimeout(c0);\n"
    end

    test "wait_timeout writes the location first when it is set" do
      assert compile([{:wait_timeout, {:f, 3}, {:x, 0}}], {~c"m.erl", 4}) =~
               ~s/\nInterpreter.setFrameLocation("m.erl", 4);\n/ <>
                 "Interpreter.receiveWaitTimeout(x0);\n"
    end
  end

  describe "running" do
    @moduletag :tmp_dir

    test "send returns the message", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_send).
      -export([s/1]).
      s(M) -> self() ! M.
      """

      assert_keys(compile_erlang(source), [:send])
      assert_runs_like_beam(source, [{:s, [:a]}, {:s, [{1, "b"}]}], tmp_dir)
    end

    test "send to something that can't get messages raises badarg", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_send_badarg).
      -export([s/2]).
      s(P, M) -> P ! M.
      """

      calls = [{:s, [:receives_test_not_registered, :a]}, {:s, [1, :a]}]

      assert [{:error, :error, :badarg}, {:error, :error, :badarg}] =
               run_beam(compile_erlang(source), calls)

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "messages are received in the order they were sent", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_order).
      -export([f/0]).
      f() ->
        self() ! a, self() ! b, self() ! c,
        X = receive M1 -> M1 end,
        Y = receive M2 -> M2 end,
        Z = receive M3 -> M3 end,
        {X, Y, Z}.
      """

      assert_keys(compile_erlang(source), [:loop_rec, :remove_message, :wait])
      assert_runs_like_beam(source, [{:f, []}], tmp_dir)
    end

    test "a pattern takes a later message, and the earlier one stays", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_selective).
      -export([f/0]).
      f() ->
        self() ! {a, 1}, self() ! {b, 2},
        X = receive {b, B} -> B end,
        Y = receive {a, A} -> A end,
        {X, Y}.
      """

      assert_keys(compile_erlang(source), [:loop_rec, :loop_rec_end, :remove_message])
      assert_runs_like_beam(source, [{:f, []}], tmp_dir)
    end

    test "messages a guard skips stay in order", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_guard).
      -export([f/1]).
      f(Min) ->
        self() ! 1, self() ! 2, self() ! 5, self() ! 3,
        X = receive N when N > Min -> N end,
        {X, next(), next(), next()}.
      next() -> receive M -> M end.
      """

      assert_runs_like_beam(source, [{:f, [2]}, {:f, [1]}, {:f, [0]}], tmp_dir)
    end

    test "each clause binds and returns its part of the message", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_clauses).
      -export([f/1]).
      f(Msg) ->
        self() ! Msg,
        receive
          {pair, X, Y} -> [Y, X];
          [H | _] -> {head, H};
          <<B, Rest/binary>> -> {B, Rest};
          \#{key := V} -> {value, V}
        end.
      """

      calls = [
        {:f, [{:pair, 1, 2}]},
        {:f, [[:a, :b]]},
        {:f, ["abc"]},
        {:f, [%{key: 1, other: 2}]}
      ]

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "after 0 with an empty mailbox", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_after_empty).
      -export([f/0]).
      f() -> receive M -> {got, M} after 0 -> none end.
      """

      assert_keys(compile_erlang(source), [:loop_rec, :timeout])
      assert_runs_like_beam(source, [{:f, []}], tmp_dir)
    end

    test "after 0 with no match leaves the messages for the next receive", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_after_no_match).
      -export([f/0]).
      f() ->
        self() ! a, self() ! b,
        X = receive c -> c after 0 -> none end,
        Y = receive M1 -> M1 end,
        Z = receive M2 -> M2 end,
        {X, Y, Z}.
      """

      assert_keys(compile_erlang(source), [:loop_rec_end, :timeout])
      assert_runs_like_beam(source, [{:f, []}], tmp_dir)
    end

    test "after a variable with an empty mailbox", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_after_var_empty).
      -export([f/1]).
      f(T) -> receive M -> {got, M} after T -> none end.
      """

      assert_keys(compile_erlang(source), [:loop_rec, :timeout, :wait_timeout])
      assert_runs_like_beam(source, [{:f, [0]}], tmp_dir)
    end

    test "after a variable with no match leaves the messages for the next receive", %{
      tmp_dir: tmp_dir
    } do
      source = """
      -module(receives_test_after_var_no_match).
      -export([f/1]).
      f(T) ->
        self() ! a, self() ! b,
        X = receive c -> c after T -> none end,
        Y = receive M1 -> M1 end,
        Z = receive M2 -> M2 end,
        {X, Y, Z}.
      """

      assert_keys(compile_erlang(source), [:loop_rec_end, :timeout, :wait_timeout])
      assert_runs_like_beam(source, [{:f, [0]}], tmp_dir)
    end

    test "a matching message is taken whatever the timeout is", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_after_var_match).
      -export([f/1]).
      f(T) ->
        self() ! a, self() ! b,
        X = receive b -> b after T -> none end,
        Y = receive M -> M end,
        {X, Y}.
      """

      calls = [{:f, [0]}, {:f, [1_000]}, {:f, [:infinity]}, {:f, [-1]}, {:f, [:bad]}]

      assert_keys(compile_erlang(source), [:remove_message, :wait_timeout])
      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "a bad timeout raises timeout_value", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_bad_timeout).
      -export([f/1]).
      f(T) -> receive M -> M after T -> none end.
      """

      calls = Enum.map(@bad_timeouts, &{:f, [&1]})

      assert run_beam(compile_erlang(source), calls) ==
               Enum.map(@bad_timeouts, fn _timeout -> {:error, :error, :timeout_value} end)

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "a caught bad timeout leaves the messages for the next receive", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_bad_timeout_caught).
      -export([f/1]).
      f(T) ->
        self() ! a, self() ! b,
        X = try receive c -> c after T -> none end catch C:E -> {C, E} end,
        Y = receive M1 -> M1 end,
        Z = receive M2 -> M2 end,
        {X, Y, Z}.
      """

      calls = Enum.map(@bad_timeouts, &{:f, [&1]})

      assert_keys(compile_erlang(source), [:try, :wait_timeout])
      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "a receive inside a clause of another receive", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_nested).
      -export([f/0]).
      f() ->
        self() ! skipped, self() ! {inner, 1}, self() ! outer,
        X = receive outer -> receive {inner, N} -> {both, N} end end,
        Y = receive M -> M end,
        {X, Y}.
      """

      assert_runs_like_beam(source, [{:f, []}], tmp_dir)
    end

    test "a receive in a recursive loop drains the mailbox", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_drain).
      -export([f/1]).
      f(N) -> fill(N), {drain([]), drain([])}.
      fill(0) -> ok;
      fill(N) -> self() ! N, fill(N - 1).
      drain(Acc) -> receive M -> drain([M | Acc]) after 0 -> Acc end.
      """

      assert_runs_like_beam(source, [{:f, [0]}, {:f, [1]}, {:f, [50]}], tmp_dir)
    end

    test "a receive inside a try whose body raises after it", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_try).
      -export([f/0]).
      f() ->
        self() ! a, self() ! {raise, oops}, self() ! b,
        X = try receive {raise, R} -> error(R) end catch C:E -> {C, E} end,
        Y = receive M1 -> M1 end,
        Z = receive M2 -> M2 end,
        {X, Y, Z}.
      """

      assert_keys(compile_erlang(source), [:try, :try_case, :loop_rec])
      assert_runs_like_beam(source, [{:f, []}], tmp_dir)
    end

    test "a receive that matches a new reference", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_marker).
      -export([f/1]).
      f(X) ->
        self() ! old,
        Ref = make_ref(),
        self() ! {Ref, X},
        Y = receive {Ref, Z} -> Z end,
        {Y, receive M -> M end}.
      """

      assert_keys(compile_erlang(source), [
        :recv_marker_bind,
        :recv_marker_clear,
        :recv_marker_reserve,
        :recv_marker_use
      ])

      assert_runs_like_beam(source, [{:f, [1]}], tmp_dir)
    end

    test "a message left by one call isn't seen by the next", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_mailbox).
      -export([leave/0, take/0]).
      leave() -> self() ! left.
      take() -> receive M -> M after 0 -> empty end.
      """

      binary = compile_erlang(source)
      calls = [{:leave, []}, {:take, []}]
      expected = [{:ok, :left}, {:ok, :empty}]

      assert run_beam(binary, calls) == expected
      assert run_js(binary, calls, tmp_dir) == expected
    end

    test "a receive with no match, which would have to wait", %{tmp_dir: tmp_dir} do
      binary =
        compile_erlang("""
        -module(receives_test_would_wait).
        -export([f/0, caught/0]).
        f() -> self() ! a, receive b -> b end.
        caught() -> try receive b -> b end catch _:_ -> caught end.
        """)

      assert run_js(binary, [{:f, []}, {:caught, []}], tmp_dir) ==
               [{:crash, @would_wait_crash}, {:crash, @would_wait_crash}]

      assert_raise RuntimeError, ~r/receives_test_would_wait\.f\(\) didn't finish/, fn ->
        run_beam(binary, [{:f, []}], timeout: 50)
      end
    end

    test "a receive with a timeout that would have to wait", %{tmp_dir: tmp_dir} do
      binary =
        compile_erlang("""
        -module(receives_test_timeout_would_wait).
        -export([const/0, var/1]).
        const() -> receive b -> b after 1 -> none end.
        var(T) -> receive b -> b after T -> none end.
        """)

      calls = [{:const, []}, {:var, [1]}, {:var, [4_294_967_295]}, {:var, [:infinity]}]

      assert run_js(binary, calls, tmp_dir) ==
               Enum.map(calls, fn _call -> {:crash, @would_wait_crash} end)
    end
  end
end
