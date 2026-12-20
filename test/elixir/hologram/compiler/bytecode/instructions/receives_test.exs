defmodule Hologram.Compiler.Bytecode.Instructions.ReceivesTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Instructions.Calls
  alias Hologram.Compiler.Bytecode.Instructions.Exceptions
  alias Hologram.Compiler.Bytecode.Instructions.Moves
  alias Hologram.Compiler.Bytecode.Instructions.Receives
  alias Hologram.Compiler.Bytecode.UnsupportedError

  @families [Moves, Calls, Exceptions, Receives]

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

  defp compile_pausable(body) do
    body
    |> beam_file(nil)
    |> Bytecode.compile(@families, pausable_mfas: MapSet.new([{:m, :f, 1}]))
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

    test "wait_timeout can't be compiled yet" do
      assert_raise UnsupportedError, ~r/can't compile the wait_timeout instruction yet/, fn ->
        compile([{:wait_timeout, {:f, 3}, {:integer, 1}}])
      end
    end
  end

  describe "encoding in pausable mode" do
    test "wait saves the y registers and goes back to the receive" do
      js =
        compile_pausable([
          {:allocate, 2, 1},
          {:move, {:x, 0}, {:y, 0}},
          {:move, {:x, 0}, {:y, 1}},
          {:label, 4},
          {:loop_rec, {:f, 5}, {:x, 0}},
          :remove_message,
          {:deallocate, 2},
          :return,
          {:label, 5},
          {:wait, {:f, 4}}
        ])

      assert js =~
               normalize_newlines("""
               const f0 = Interpreter.definePausableFunction("m", "f", 1, function p(S, label = 2) {
               let x0 = X[0], y0, y1;
               body: for (;;) {
               switch (label) {
               case 2:
               y0 = x0;
               y1 = x0;
               case 4:
               x0 = Interpreter.receivePeek(); if (x0 === undefined) {label = 5; continue body;}
               Interpreter.receiveRemove();
               X[0] = x0; return S.pop();
               case 5:
               S.push(y0, y1, p); return $.waitForMessage(6);
               case 6:
               y1 = S.pop();
               y0 = S.pop();
               {label = 4; continue body;}
               case 3:
               X[0] = x0; return S.pop();
               }
               }
               });
               """)
    end

    test "wait without y registers pushes only the function" do
      js = compile_pausable([{:allocate, 0, 0}, {:wait, {:f, 3}}])

      assert js =~
               "case 2:\nS.push(p); return $.waitForMessage(4);\ncase 4:\n{label = 3; continue body;}\n"
    end

    test "wait in a function with a try saves the handler too" do
      js =
        compile_pausable([
          {:allocate, 1, 0},
          {:try, {:y, 0}, {:f, 4}},
          {:label, 5},
          {:wait, {:f, 5}},
          {:label, 4},
          {:try_case, {:y, 0}},
          {:deallocate, 1}
        ])

      assert js =~
               "S.push(handler, y0, p); return $.waitForMessage(6);\ncase 6:\n" <>
                 "y0 = S.pop();\nhandler = S.pop();\n{label = 5; continue body;}\n"
    end

    test "wait as the only pause of a function with a try takes no thrown error" do
      js =
        compile_pausable([
          {:allocate, 1, 0},
          {:try, {:y, 0}, {:f, 4}},
          {:label, 5},
          {:wait, {:f, 5}},
          {:label, 4},
          {:try_case, {:y, 0}},
          {:deallocate, 1}
        ])

      assert js =~ "function p(S, label = 2) {"
      refute js =~ "thrown"
      refute js =~ ", true);"
    end

    test "wait reached with different frame sizes raises" do
      body = [
        {:test, :is_atom, {:f, 4}, [{:x, 0}]},
        {:allocate, 1, 1},
        {:label, 4},
        {:wait, {:f, 3}}
      ]

      assert_raise ArgumentError,
                   "the receive in :m.f/1 is reached with different frame sizes",
                   fn -> compile_pausable(body) end
    end
  end

  describe "running pausable functions" do
    @describetag :tmp_dir

    # The plain run shows that the call's process has to wait, and the pausable one that it does.
    # The options are for the JS runs only.
    defp assert_waits_like_beam(source, calls, tmp_dir, opts \\ []) do
      binary = compile_erlang(source)

      assert run_js(binary, calls, tmp_dir, opts) ==
               Enum.map(calls, fn _call -> {:crash, @would_wait_crash} end)

      assert run_js(binary, calls, tmp_dir, [{:pausable, :all} | opts]) == run_beam(binary, calls)
    end

    test "a process waits and gets its message", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_pausable_wait).
      -export([f/1]).
      f(X) ->
        Parent = self(),
        Pid = spawn(fun() ->
          Parent ! ready,
          receive M -> Parent ! {got, M} end
        end),
        receive ready -> Pid ! X end,
        receive {got, Y} -> [Y] end.
      """

      assert_waits_like_beam(source, [{:f, [1]}, {:f, [{:a, "b"}]}], tmp_dir)
    end

    # The sender waits for an echo after each message, so the receiver looks at them one by one.
    test "a selective receive waits again after a message it skips", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_pausable_selective).
      -export([f/1]).
      f(N) ->
        Parent = self(),
        Echo = spawn(fun echo/0),
        spawn(fun() -> send_all(Parent, Echo, N) end),
        self() ! first,
        X = receive {wanted, W} -> W end,
        {X, rest([])}.
      send_all(To, _, 0) -> To ! {wanted, done};
      send_all(To, Echo, N) ->
        To ! {skipped, N},
        Echo ! {self(), N},
        receive {echo, N} -> send_all(To, Echo, N - 1) end.
      echo() -> receive {From, N} -> From ! {echo, N}, echo() end.
      rest(Acc) -> receive M -> rest([M | Acc]) after 0 -> Acc end.
      """

      assert_waits_like_beam(source, [{:f, [0]}, {:f, [3]}], tmp_dir)
    end

    test "y registers and the try handler are kept across the wait", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_pausable_kept).
      -export([own/2, callee/2, matched/2]).
      own(A, B) ->
        C = {A, B},
        send_later(self(), A),
        X = try receive {msg, R} -> error({R, B}) end catch K:E -> {K, E, A} end,
        {X, A, B, C}.
      callee(A, B) ->
        C = {A, B},
        send_later(self(), A),
        X = try [wait(B)] catch K:E -> {K, E, A} end,
        {X, A, B, C}.
      matched(A, B) ->
        send_later(self(), A),
        X = try receive {msg, A} -> B end catch _:_ -> caught end,
        {X, catch throw(A), B}.
      wait(B) -> receive {msg, R} -> throw({R, B}) end.
      send_later(To, A) -> spawn(fun() -> To ! {msg, A} end).
      """

      calls = for name <- [:own, :callee, :matched], do: {name, [1, [:b]]}
      assert_waits_like_beam(source, calls, tmp_dir)
    end

    test "two processes answer each other", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_pausable_ping_pong).
      -export([f/1, pong/1]).
      f(N) ->
        Pid = spawn(receives_test_pausable_ping_pong, pong, [0]),
        ping(Pid, N, []).
      ping(Pid, 0, Acc) ->
        Pid ! {stop, self()},
        receive {stopped, Count} -> {Count, Acc} end;
      ping(Pid, N, Acc) ->
        Pid ! {ping, self(), N},
        receive {pong, N, X} -> ping(Pid, N - 1, [X | Acc]) end.
      pong(Count) ->
        receive
          {ping, From, N} -> From ! {pong, N, N * 2}, pong(Count + 1);
          {stop, From} -> From ! {stopped, Count}
        end.
      """

      assert_waits_like_beam(source, [{:f, [0]}, {:f, [1_000]}], tmp_dir)
    end

    test "the call stack is right after a wait", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_pausable_frames).
      -export([f/0]).
      f() ->
          Parent = self(),
          spawn(fun() -> other(Parent) end),
          X = wait(),
          [X, frames()].
      wait() ->
          Frames =
              receive
                  go ->
                      frames()
              end,
          [Frames].
      other(Parent) ->
          Parent ! go,
          [frames()].
      frames() ->
          [bytecode_runner_js:frames()].
      """

      assert run_js(compile_erlang(source), [{:f, []}], tmp_dir,
               stacktraces: true,
               setup_js: frames_js(:receives_test_pausable_frames),
               pausable: :all
             ) == [{:ok, [[[[frames: 19, wait: 12, f: 6]]], [[frames: 19, f: 7]]]}]
    end

    test "a receive that never gets its message leaves the process waiting", %{tmp_dir: tmp_dir} do
      binary =
        compile_erlang("""
        -module(receives_test_pausable_stuck).
        -export([f/0]).
        f() -> self() ! a, receive b -> b end.
        """)

      assert run_js(binary, [{:f, []}], tmp_dir, pausable: :all) == [
               {:crash, "Error: the call's process is waiting, with nothing left to run"}
             ]
    end

    test "JS code can't call a function with a receive", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_pausable_js_caller).
      -export([f/0, g/0]).
      f() -> [receives_test_js:call()].
      g() -> receive M -> M end.
      """

      setup_js = """
      Interpreter.defineErlangFunction("receives_test_js", "call", 0, () =>
        Erlang_Receives_Test_Pausable_Js_Caller["g/0"](),
      );
      """

      assert run_js(compile_erlang(source), [{:f, []}], tmp_dir,
               setup_js: setup_js,
               pausable: :all
             ) == [
               {:crash,
                "HologramInterpreterError: JS code can't call " <>
                  ":receives_test_pausable_js_caller.g/0, because it can't start pausable code yet"}
             ]
    end
  end

  describe "erlang:hibernate/0" do
    @describetag :tmp_dir

    # The erlang module with only hibernate/0, so it doesn't replace the hand ports of the others.
    defp hibernate_beam_file do
      {:erlang, binary, _file} = :code.get_object_code(:erlang)
      beam_file = BeamFile.read(binary)
      functions = Enum.filter(beam_file.functions, &(&1.name == :hibernate and &1.arity == 0))

      %{beam_file | functions: functions}
    end

    test "is compiled as a wait for a message" do
      beam_file = %BeamFile{
        module: :erlang,
        exports: MapSet.new([{:hibernate, 0}]),
        functions: [
          %{
            name: :hibernate,
            arity: 0,
            entry: 2,
            fail: 1,
            location: nil,
            body: [{:call_ext_only, 0, {:extfunc, :erlang, :hibernate, 0}}]
          }
        ]
      }

      js =
        Bytecode.compile(beam_file, @families,
          pausable_mfas: MapSet.new([{:erlang, :hibernate, 0}])
        )

      assert js ==
               normalize_newlines("""
               (() => {
               const $ = Interpreter.scheduler(), X = $.state.x;
               const c0 = Type.atom("ok");
               const f0 = Interpreter.definePausableFunction("erlang", "hibernate", 0, function p(S, label = 2) {
               let x0 = X[0];
               body: for (;;) {
               switch (label) {
               case 2:
               x0 = Interpreter.receivePeek(); if (x0 === undefined) {label = 3; continue body;}
               x0 = c0;
               X[0] = x0; return S.pop();
               case 3:
               S.push(p); return $.waitForMessage(4);
               case 4:
               {label = 2; continue body;}
               }
               }
               });
               })();
               """)
    end

    test "returns at once when a message waits, and leaves the messages", %{tmp_dir: tmp_dir} do
      binary =
        compile_erlang("""
        -module(receives_test_hibernate_message).
        -export([f/0]).
        f() ->
          self() ! a, self() ! b,
          X = erlang:hibernate(),
          Y = receive M1 -> M1 end,
          Z = erlang:hibernate(),
          {X, Y, Z, receive M2 -> M2 end}.
        """)

      calls = [{:f, []}]
      opts = [other_modules: [hibernate_beam_file()]]
      expected = run_beam(binary, calls)

      assert expected == [{:ok, {:ok, :a, :ok, :b}}]
      assert run_js(binary, calls, tmp_dir, opts) == expected
      assert run_js(binary, calls, tmp_dir, [{:pausable, :all} | opts]) == expected
    end

    test "sleeps until a message arrives", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_hibernate_sleep).
      -export([f/1]).
      f(X) ->
        Parent = self(),
        spawn(fun() -> Parent ! {msg, X} end),
        Y = erlang:hibernate(),
        {Y, X, receive M -> M after 0 -> none end}.
      """

      assert_waits_like_beam(source, [{:f, [1]}], tmp_dir, other_modules: [hibernate_beam_file()])
    end

    test "sleeps when it's called through apply/3 or a fun", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_hibernate_dynamic).
      -export([applied/1, made_fun/0, call/1]).
      applied(Module) ->
        send_later(self()),
        X = apply(Module, hibernate, []),
        {X, receive M -> M after 0 -> none end}.
      made_fun() ->
        send_later(self()),
        X = call(fun erlang:hibernate/0),
        {X, receive M -> M after 0 -> none end}.
      call(Fun) -> [Fun()].
      send_later(To) -> spawn(fun() -> To ! msg end).
      """

      assert_waits_like_beam(source, [{:applied, [:erlang]}, {:made_fun, []}], tmp_dir,
        other_modules: [hibernate_beam_file()]
      )
    end

    # The loop has the shape of the one of gen_server, which can't be compiled before #2306.
    test "a server that hibernates between messages keeps its state", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_hibernate_server).
      -export([f/1]).
      f(Xs) ->
        Pid = spawn(fun() -> loop([]) end),
        [call(Pid, X) || X <- Xs].
      call(Pid, X) ->
        Pid ! {call, self(), X},
        receive {reply, Y} -> Y end.
      loop(State) ->
        receive Msg -> handle(Msg, State)
        after 0 -> erlang:hibernate(), wake_up(State)
        end.
      wake_up(State) -> receive Msg -> handle(Msg, State) end.
      handle({call, From, X}, State) ->
        From ! {reply, [X | State]},
        loop([X | State]).
      """

      assert_waits_like_beam(source, [{:f, [[1]]}, {:f, [[1, 2, 3, 4]]}], tmp_dir,
        other_modules: [hibernate_beam_file()]
      )
    end

    test "sleeps on when no message ever comes", %{tmp_dir: tmp_dir} do
      binary =
        compile_erlang("""
        -module(receives_test_hibernate_stuck).
        -export([f/0]).
        f() -> [erlang:hibernate()].
        """)

      assert run_js(binary, [{:f, []}], tmp_dir,
               other_modules: [hibernate_beam_file()],
               pausable: :all
             ) == [{:crash, "Error: the call's process is waiting, with nothing left to run"}]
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
  end
end
