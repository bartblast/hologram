defmodule Hologram.Compiler.Bytecode.Instructions.ReceivesTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Instructions.Calls
  alias Hologram.Compiler.Bytecode.Instructions.Exceptions
  alias Hologram.Compiler.Bytecode.Instructions.Moves
  alias Hologram.Compiler.Bytecode.Instructions.Receives

  @families [Moves, Calls, Exceptions, Receives]

  @bad_timeouts [-1, 4_294_967_296, 2 ** 64, :abc, 0.0]

  @marker_keys [
    :recv_marker_bind,
    :recv_marker_clear,
    :recv_marker_reserve,
    :recv_marker_use
  ]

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

  # Without a location the function is compiled with client stacktraces off, which leaves only the
  # instructions' own JS.
  defp compile(body, location \\ nil) do
    body
    |> beam_file(location)
    |> Bytecode.compile(@families, stacktraces?: location != nil)
  end

  defp compile_pausable(body, location \\ nil) do
    body
    |> beam_file(location)
    |> Bytecode.compile(@families,
      pausable_mfas: MapSet.new([{:m, :f, 1}]),
      stacktraces?: location != nil
    )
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
      js = compile([{:recv_marker_bind, {:y, 0}, {:x, 0}}])

      assert js =~ "\nInterpreter.receiveMarkerBind(y0, x0);\n"
    end

    test "recv_marker_clear" do
      js = compile([{:recv_marker_clear, {:x, 1}}])

      assert js =~ "\nInterpreter.receiveMarkerClear(x1);\n"
    end

    test "recv_marker_reserve" do
      js = compile([{:recv_marker_reserve, {:y, 0}}])

      assert js =~ "\nlet y0;\n"
      assert js =~ "\ny0 = Interpreter.receiveMarkerReserve();\n"
    end

    test "recv_marker_use" do
      js = compile([{:recv_marker_use, {:x, 1}}])

      assert js =~ "\nInterpreter.receiveMarkerUse(x1);\n"
    end

    test "remove_message" do
      assert compile([:remove_message]) =~ "\nInterpreter.receiveRemove();\n"
    end

    test "send" do
      js = compile([:send])

      assert js =~ "\nlet x1;\n"
      assert js =~ ~s/\nx0 = Erlang["send\/2"](x0, x1);\n/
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
    end

    test "wait_timeout with a constant" do
      js = compile([{:wait_timeout, {:f, 3}, {:integer, 5}}])

      assert js =~ "\nconst c0 = 5;\n"
      assert js =~ "\nInterpreter.receiveWaitTimeout(c0);\n"
    end

    test "wait_timeout writes the location first when it is set" do
      assert compile([{:wait_timeout, {:f, 3}, {:x, 0}}], {~c"m.erl", 4}) =~
               ~s/\nInterpreter.setFrameLocation("m.erl", 4);\n/ <>
                 "Interpreter.receiveWaitTimeout(x0);\n"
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
               const f0 = Interpreter.definePausableFunction(m, "f", 1, function p(S, label = 2) {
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

    test "wait writes the location first when it is set" do
      js = compile_pausable([{:allocate, 0, 0}, {:wait, {:f, 3}}], {~c"m.erl", 4})

      assert js =~
               ~s/\nInterpreter.setFrameLocation("m.erl", 4, 1);\n/ <>
                 "S.push(p); return $.waitForMessage(4);\n"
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

    test "wait_timeout saves the y registers for the message and for the timeout" do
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
          {:wait_timeout, {:f, 4}, {:y, 1}},
          :timeout,
          {:deallocate, 2}
        ])

      assert js =~
               normalize_newlines("""
               case 5:
               {const timeout = Interpreter.receiveTimeout(y1);
               S.push(y0, y1, p); return $.waitForMessage(6, timeout, 7);}
               case 6:
               y1 = S.pop();
               y0 = S.pop();
               {label = 4; continue body;}
               case 7:
               y1 = S.pop();
               y0 = S.pop();
               Interpreter.receiveReset();
               case 3:
               """)
    end

    test "wait_timeout with a constant and no y registers pushes only the function" do
      js =
        compile_pausable([
          {:allocate, 0, 0},
          {:label, 4},
          {:wait_timeout, {:f, 4}, {:integer, 5}},
          :timeout
        ])

      assert js =~ "\nconst c0 = 5;\n"

      assert js =~
               normalize_newlines("""
               case 4:
               {const timeout = Interpreter.receiveTimeout(c0);
               S.push(p); return $.waitForMessage(5, timeout, 6);}
               case 5:
               {label = 4; continue body;}
               case 6:
               Interpreter.receiveReset();
               """)
    end

    test "wait_timeout saves an x register that holds the timeout" do
      for src <- [{:x, 0}, {:tr, {:x, 0}, {:t_integer, {0, 5}}}] do
        js =
          compile_pausable([
            {:allocate, 1, 1},
            {:move, {:x, 0}, {:y, 0}},
            {:label, 4},
            {:wait_timeout, {:f, 4}, src},
            :timeout
          ])

        assert js =~
                 normalize_newlines("""
                 {const timeout = Interpreter.receiveTimeout(x0);
                 S.push(y0, x0, p); return $.waitForMessage(5, timeout, 6);}
                 case 5:
                 x0 = S.pop();
                 y0 = S.pop();
                 {label = 4; continue body;}
                 case 6:
                 x0 = S.pop();
                 y0 = S.pop();
                 Interpreter.receiveReset();
                 """)
      end
    end

    test "wait_timeout in a function with a try saves the handler too" do
      js =
        compile_pausable([
          {:allocate, 1, 0},
          {:try, {:y, 0}, {:f, 4}},
          {:label, 5},
          {:wait_timeout, {:f, 5}, {:integer, 5}},
          :timeout,
          {:label, 4},
          {:try_case, {:y, 0}},
          {:deallocate, 1}
        ])

      assert js =~
               "S.push(handler, y0, p); return $.waitForMessage(6, timeout, 7);}\ncase 6:\n" <>
                 "y0 = S.pop();\nhandler = S.pop();\n{label = 5; continue body;}\ncase 7:\n" <>
                 "y0 = S.pop();\nhandler = S.pop();\n"

      refute js =~ "thrown"
    end

    test "wait_timeout writes the location first when it is set" do
      js =
        compile_pausable(
          [{:allocate, 0, 0}, {:wait_timeout, {:f, 3}, {:integer, 5}}],
          {~c"m.erl", 4}
        )

      assert js =~
               ~s/\nInterpreter.setFrameLocation("m.erl", 4, 1);\n/ <>
                 "{const timeout = Interpreter.receiveTimeout(c0);\n"
    end

    test "wait_timeout reached with different frame sizes raises" do
      body = [
        {:test, :is_atom, {:f, 4}, [{:x, 0}]},
        {:allocate, 1, 1},
        {:label, 4},
        {:wait_timeout, {:f, 3}, {:integer, 5}}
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

    test "a receive that matches a new reference waits for its message", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_pausable_marker).
      -export([f/1]).
      f(X) ->
        Parent = self(),
        self() ! old,
        Ref = make_ref(),
        spawn(fun() ->
          Parent ! skipped,
          receive after 5 -> Parent ! {Ref, X} end
        end),
        Y = receive {Ref, Z} -> Z end,
        {Y, receive M1 -> M1 end, receive M2 -> M2 end}.
      """

      assert_keys(compile_erlang(source), @marker_keys)
      assert_waits_like_beam(source, [{:f, [1]}], tmp_dir)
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

    test "a receive times out, with the y registers and the messages kept", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_pausable_timeout).
      -export([const/2, var/3]).
      const(A, B) ->
        self() ! {skipped, B},
        X = receive b -> b after 5 -> {none, A} end,
        {X, A, B, receive M -> M end}.
      var(T, A, B) ->
        self() ! {skipped, B},
        X = receive b -> b after T -> {none, T, A} end,
        {X, A, B, receive M -> M end}.
      """

      calls = [{:const, [1, [:b]]}, {:var, [1, 2, "b"]}, {:var, [10, 2, "b"]}]
      assert_waits_like_beam(source, calls, tmp_dir)
    end

    test "a message comes before the timeout", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_pausable_before_timeout).
      -export([f/3]).
      f(T, A, B) ->
        Parent = self(),
        spawn(fun() -> receive after 5 -> Parent ! {msg, A} end end),
        X = receive {msg, M} -> {got, M, B} after T -> none end,
        {X, T, A, B, receive Other -> Other after 5 -> empty end}.
      """

      calls = [{:f, [20_000, 1, [:b]]}, {:f, [:infinity, {:a, 1}, "b"]}]
      assert_waits_like_beam(source, calls, tmp_dir)
    end

    # The messages take at least 200 ms, so the wanted one comes only if they extend the timeout.
    test "messages that don't match don't extend the timeout", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_pausable_not_extended).
      -export([f/1]).
      f(T) ->
        Parent = self(),
        spawn(fun() -> send_all(Parent, 20) end),
        receive wanted -> extended after T -> timed_out end.
      send_all(To, 0) -> To ! wanted;
      send_all(To, N) ->
        To ! {skipped, N},
        receive after 10 -> send_all(To, N - 1) end.
      """

      assert_waits_like_beam(source, [{:f, [50]}], tmp_dir)
    end

    # erlc leaves the timeout of such a receive in an x register, which a message that wakes the
    # process mustn't lose.
    test "a receive without clauses waits on after a message", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_pausable_no_clauses).
      -export([f/1]).
      f(T) ->
        Parent = self(),
        spawn(fun() -> Parent ! a, receive after 5 -> Parent ! b end end),
        sleep(T),
        {receive M1 -> M1 after 0 -> none end, receive M2 -> M2 after 0 -> none end}.
      sleep(T) -> receive after T -> ok end.
      """

      binary = compile_erlang(source)

      assert {:wait_timeout, {:f, _label}, {:x, 0}} =
               binary
               |> BeamFile.read()
               |> Map.fetch!(:functions)
               |> Enum.find(&(&1.name == :sleep))
               |> Map.fetch!(:body)
               |> Enum.find(&match?({:wait_timeout, _label, _src}, &1))

      assert run_beam(binary, [{:f, [100]}]) == [{:ok, {:a, :b}}]
      assert_waits_like_beam(source, [{:f, [100]}], tmp_dir)
    end

    test "a bad timeout caught in the same function keeps the y registers", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_pausable_bad_timeout).
      -export([f/3]).
      f(T, A, B) ->
        self() ! {skipped, A},
        X = try receive b -> b after T -> none end catch C:E -> {C, E, B} end,
        Y = receive after 1 -> {A, B} end,
        {X, Y, T, A, B, receive M -> M end}.
      """

      binary = compile_erlang(source)
      calls = Enum.map(@bad_timeouts ++ [0, 1], &{:f, [&1, {:a, 1}, "b"]})

      assert run_js(binary, calls, tmp_dir, pausable: :all) == run_beam(binary, calls)
    end

    test "the call stack is right after a timeout", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_pausable_timeout_frames).
      -export([f/0]).
      f() ->
          X = wait(),
          [X, frames()].
      wait() ->
          Frames =
              receive
              after 1 ->
                  frames()
              end,
          [Frames].
      frames() ->
          [bytecode_runner_js:frames()].
      """

      assert run_js(compile_erlang(source), [{:f, []}], tmp_dir,
               stacktraces: true,
               setup_js: frames_js(:receives_test_pausable_timeout_frames),
               pausable: :all
             ) == [{:ok, [[[[frames: 14, wait: 10, f: 4]]], [[frames: 14, f: 5]]]}]
    end

    test "a function JS code calls takes a message that came, but can't wait for one",
         %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_pausable_js_caller).
      -export([f/1, g/0]).
      f(Messages) -> send(Messages), [receives_test_js:call()].
      g() -> receive {a, X} -> X end.
      send([]) -> ok;
      send([M | Ms]) -> self() ! M, send(Ms).
      """

      setup_js = """
      Interpreter.defineErlangFunction("receives_test_js", "call", 0, () =>
        Erlang_Receives_Test_Pausable_Js_Caller["g/0"](),
      );
      """

      assert run_js(compile_erlang(source), [{:f, [[:b, {:a, 1}]]}, {:f, [[]]}], tmp_dir,
               setup_js: setup_js,
               pausable: :all
             ) == [
               {:ok, [1]},
               {:error, :error,
                %Hologram.MisuseError{
                  message:
                    "can't wait for a message here, because it was called from code that can't wait. " <>
                      "Do it in an action instead, outside any callback passed to JavaScript " <>
                      "or to a function that can't wait, like DB.transaction/2."
                }}
             ]
    end
  end

  describe "erlang:garbage_collect/1,2" do
    @describetag :tmp_dir

    test "answers for a live process, one that has ended and the caller", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_garbage_collect).
      -export([f/1]).
      f(Options) ->
        self() ! before,
        Live = spawn(fun() -> receive stop -> ok end end),
        Dead = spawn(fun() -> receive stop -> ok end end),
        Monitor = erlang:monitor(process, Dead),
        Dead ! stop,
        receive {'DOWN', Monitor, process, Dead, normal} -> ok end,
        Results = [{erlang:garbage_collect(Pid), collect(Pid, Options)}
                   || Pid <- [Live, Dead, self()]],
        IsAlive = is_process_alive(Live),
        Live ! stop,
        {Results, IsAlive, receive M -> M end, receive M2 -> M2 after 0 -> none end}.
      collect(Pid, Options) ->
        case erlang:garbage_collect(Pid, Options) of
          async -> receive {garbage_collect, Id, Result} -> {async, Id, Result} end;
          Result -> Result
        end.
      """

      calls =
        for options <- [
              [],
              [type: :major],
              [type: :minor],
              [async: {:id, 1}],
              [async: 1, type: :minor]
            ],
            do: {:f, [options]}

      {:erlang, binary, _file} = :code.get_object_code(:erlang)
      beam_file = BeamFile.read(binary)

      # Only the functions the calls run, so they don't replace the hand ports of the others.
      functions =
        Enum.filter(
          beam_file.functions,
          &({&1.name, &1.arity} in [garbage_collect: 1, garbage_collect: 2, get_gc_opts: 2])
        )

      assert run_js(compile_erlang(source), calls, tmp_dir,
               other_modules: [%{beam_file | functions: functions}],
               pausable: :all
             ) == run_beam(compile_erlang(source), calls)
    end

    # The BEAM runs the same calls with all processes on its one node.
    test "answers for processes of another thread", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_garbage_collect_other_thread).
      -export([close/0, f/1]).
      close() -> bytecode_runner_js:close_other_thread().
      f(Runtime) ->
        {Live, _} = spawn_waiting(Runtime),
        {Dead, Monitor} = spawn_waiting(Runtime),
        Dead ! stop,
        receive {'DOWN', Monitor, process, Dead, normal} -> ok end,
        Results = [collect(Pid) || Pid <- [Live, Dead]],
        IsAlive = is_process_alive(Live),
        {Results, IsAlive, receive M -> M after 0 -> none end}.
      collect(Pid) ->
        Async = erlang:garbage_collect(Pid, [{async, {id, 1}}]),
        Result = receive {garbage_collect, {id, 1}, Answer} -> Answer end,
        {erlang:garbage_collect(Pid), erlang:garbage_collect(Pid, [{type, minor}]), Async, Result}.
      spawn_waiting(Runtime) ->
        case Runtime of
          beam -> ok;
          js -> bytecode_runner_js:pick_other_thread()
        end,
        spawn_monitor(fun() -> receive stop -> ok end end).
      """

      binary = compile_erlang(source)

      expected =
        {:ok, {[{true, true, :async, true}, {false, false, :async, false}], true, :none}}

      assert run_beam(binary, f: [:beam]) == [expected]

      opts = [pausable: :all, setup_js: other_thread_js()] ++ otp_module_opts([:erlang])

      assert run_js(binary, [f: [:js], close: []], tmp_dir, opts) == [expected, {:ok, :ok}]
    end

    # A call from JS can't wait for the other thread. Nothing keeps the BEAM from waiting, so it has no such
    # case.
    test "answers for processes of another thread in code that can't wait", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_garbage_collect_cant_wait).
      -export([close/0, collect/2, f/0]).
      close() -> bytecode_runner_js:close_other_thread().
      f() ->
        {Live, _} = spawn_waiting(),
        {Dead, Monitor} = spawn_waiting(),
        Dead ! stop,
        receive {'DOWN', Monitor, process, Dead, normal} -> ok end,
        Results = [receives_test_js:collect(Pid, Id) || Pid <- [Live, Dead], Id <- [{id, 1}, fun() -> ok end]],
        {Results, receive M -> M after 0 -> none end}.
      collect(Pid, Id) ->
        Async = erlang:garbage_collect(Pid, [{async, Id}]),
        Result = receive {garbage_collect, Id, Answer} -> Answer after 0 -> none end,
        {erlang:garbage_collect(Pid), erlang:garbage_collect(Pid, [{type, minor}]), Async, Result}.
      spawn_waiting() ->
        bytecode_runner_js:pick_other_thread(),
        spawn_monitor(fun() -> receive stop -> ok end end).
      """

      collect_js = """
      Interpreter.defineErlangFunction("receives_test_js", "collect", 2, (pid, id) =>
        Erlang_Receives_Test_Garbage_Collect_Cant_Wait["collect/2"](pid, id),
      );
      """

      live = {true, true, :async, true}
      dead = {false, false, :async, false}
      expected = {:ok, {[live, live, dead, dead], :none}}

      opts =
        [pausable: :all, setup_js: other_thread_js() <> collect_js] ++ otp_module_opts([:erlang])

      assert run_js(compile_erlang(source), [f: [], close: []], tmp_dir, opts) ==
               [expected, {:ok, :ok}]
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
          pausable_mfas: MapSet.new([{:erlang, :hibernate, 0}]),
          stacktraces?: false
        )

      assert js ==
               normalize_newlines("""
               (() => {
               const m = "erlang";
               const $ = Interpreter.scheduler(), X = $.state.x;
               const c0 = Type.atom("ok");
               const f0 = Interpreter.definePausableFunction(m, "hibernate", 0, function p(S, label = 2) {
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

  # A process that hibernated never gives a result, so each call spawns one and returns what it sends.
  describe "erlang:hibernate/3" do
    @describetag :tmp_dir

    # The module with only the given functions.
    defp cut_beam_file(module, names) do
      {^module, binary, _file} = :code.get_object_code(module)
      beam_file = BeamFile.read(binary)

      %{beam_file | functions: Enum.filter(beam_file.functions, &(&1.name in names))}
    end

    test "sleeps until a message arrives, or runs the function at once when one waits", %{
      tmp_dir: tmp_dir
    } do
      source = """
      -module(receives_test_hibernate3_wake).
      -export([sleeps/1, waiting/1, skipped/1, woken/2]).
      sleeps(X) ->
        Parent = self(),
        Pid = spawn(fun() ->
          Parent ! ready,
          erlang:hibernate(receives_test_hibernate3_wake, woken, [Parent, X])
        end),
        receive ready -> ok end,
        Early = receive M1 -> M1 after 5 -> none end,
        Pid ! {msg, X},
        {Early, receive M2 -> M2 end}.
      waiting(X) ->
        Parent = self(),
        spawn(fun() ->
          self() ! {a, X},
          self() ! {b, X},
          erlang:hibernate(receives_test_hibernate3_wake, woken, [Parent, X])
        end),
        receive M -> M end.
      skipped(X) ->
        Parent = self(),
        spawn(fun() ->
          self() ! {a, X},
          Y = receive other -> other after 0 -> none end,
          erlang:hibernate(receives_test_hibernate3_wake, woken, [Parent, {X, Y}])
        end),
        receive M -> M end.
      woken(Parent, X) -> Parent ! {woken, X, messages()}.
      messages() -> receive M -> [M | messages()] after 0 -> [] end.
      """

      assert_waits_like_beam(source, [sleeps: [1], waiting: [1], skipped: [1]], tmp_dir)
    end

    # The errors are exits with the reason normal, which the BEAM doesn't log.
    test "drops the calls and the try around it", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_hibernate3_drops).
      -export([f/3, woken/2]).
      f(Depth, Sleeps, Ends) ->
        Parent = self(),
        Pid = spawn(fun() ->
          Parent ! ready,
          X = try deep(Depth, Parent, Ends)
              catch _:E -> Parent ! {caught, E}
              after Parent ! cleaned_up
              end,
          Parent ! {returned, X}
        end),
        receive ready -> ok end,
        receive after Sleeps -> ok end,
        Pid ! go,
        receive woken -> [woken | all()] end.
      deep(0, Parent, Ends) ->
        X = erlang:hibernate(receives_test_hibernate3_drops, woken, [Parent, Ends]),
        Parent ! {returned, X};
      deep(N, Parent, Ends) ->
        X = try deep(N - 1, Parent, Ends) catch _:E -> Parent ! {caught, E} end,
        Parent ! {returned, X}.
      woken(Parent, Ends) ->
        Parent ! woken,
        case Ends of
          returns -> ok;
          exits -> exit(normal)
        end.
      all() -> receive M -> [M | all()] after 20 -> [] end.
      """

      calls =
        for depth <- [0, 2], sleeps <- [0, 5], ends <- [:returns, :exits] do
          {:f, [depth, sleeps, ends]}
        end

      assert_waits_like_beam(source, calls, tmp_dir)
    end

    test "raises badarg in the caller, which goes on when it catches it", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_hibernate3_badarg).
      -export([caught/4, caught_deep/4, body/3, tail/3, inst_tail/4]).
      caught(Kept, M, F, A) ->
        K = {Kept},
        X = try erlang:hibernate(M, F, A) catch C:E -> {C, E} end,
        {X, K, Kept}.
      caught_deep(Kept, M, F, A) ->
        K = {Kept},
        X = try tail(M, F, A) catch C:E -> {C, E} end,
        Y = try body(M, F, A) catch C2:E2 -> {C2, E2} end,
        {X, Y, K, Kept}.
      body(M, F, A) -> [erlang:hibernate(M, F, A)].
      tail(M, F, A) -> erlang:hibernate(M, F, A).
      inst_tail(Module, M, F, A) -> Module:hibernate(M, F, A).
      """

      bad_args = [[1, :f, []], [:m, "f", []], [:m, :f, :a], [:m, :f, [1 | 2]]]

      calls =
        Enum.flat_map(bad_args, fn args ->
          [
            caught: [1 | args],
            caught_deep: [1 | args],
            body: args,
            tail: args,
            inst_tail: [:erlang | args]
          ]
        end)

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    # The function doesn't exist with 256 args, so the process that sleeps is ended before it wakes.
    test "raises system_limit in the caller for more than 256 args", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_hibernate3_system_limit).
      -export([f/1]).
      f(Args) ->
        Parent = self(),
        Pid = spawn(fun() ->
          X = try erlang:hibernate(receives_test_hibernate3_system_limit, woken, Args)
              catch C:E -> {C, E}
              end,
          Parent ! {returned, X}
        end),
        Result = receive M -> M after 500 -> sleeps end,
        exit(Pid, kill),
        Result.
      """

      calls =
        for {count, tail} <- [{256, []}, {257, []}, {255, :b}, {256, :b}] do
          {:f, [List.duplicate(:a, count) ++ tail]}
        end

      assert_waits_like_beam(source, calls, tmp_dir)
    end

    test "stacktraces hold the caller's frames for a badarg", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_hibernate3_badarg_frames).
      -export([f/2]).
      f(Kind, M) ->
          try
              [call(Kind, M)]
          catch
              error:badarg:St ->
                  [{Mod, F, A, line(L)} || {Mod, F, A, L} <- St,
                   Mod =:= erlang orelse Mod =:= receives_test_hibernate3_badarg_frames]
          end.
      call(body, _M) ->
          X = erlang:hibernate(1, f, []),
          [X];
      call(tail, _M) ->
          X = tail(),
          [X];
      call(inst_tail, M) ->
          X = inst_tail(M),
          [X].
      tail() ->
          erlang:hibernate(1, f, []).
      inst_tail(M) ->
          M:hibernate(1, f, []).
      line([{line, L} | _]) -> L;
      line([_ | T]) -> line(T);
      line([]) -> none.
      """

      calls = for kind <- [:body, :tail, :inst_tail], do: {:f, [kind, :erlang]}

      assert_runs_like_beam(source, calls, tmp_dir,
        stacktraces: true,
        setup_js:
          ~s/Interpreter.defineErlangFunction("erlang", "hibernate", 3, Erlang["hibernate\/3"]);/
      )
    end

    test "stacktraces hold none of the old frames for an error in the function", %{
      tmp_dir: tmp_dir
    } do
      source = """
      -module(receives_test_hibernate3_frames).
      -export([f/1, woken/1]).
      f(Sleeps) ->
          Parent = self(),
          Pid = spawn(fun() ->
              Parent ! ready,
              receive after 5 - Sleeps -> ok end,
              [old(Parent)]
          end),
          receive ready -> ok end,
          receive after Sleeps -> ok end,
          Pid ! go,
          receive {frames, Frames} -> Frames end.
      old(Parent) ->
          [erlang:hibernate(receives_test_hibernate3_frames, woken, [Parent])].
      woken(Parent) ->
          Frames =
              try
                  [fails(Parent)]
              catch
                  error:{badmatch, _}:St ->
                      [{M, F, A, L} || {M, F, A, [_, {line, L}]} <- St]
              end,
          Parent ! {frames, Frames}.
      fails(X) ->
          {ok, Y} = X,
          Y.
      """

      assert_waits_like_beam(source, [f: [0], f: [5]], tmp_dir, stacktraces: true)
    end

    test "keeps the process dictionary", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_hibernate3_dictionary).
      -export([f/1, woken/1]).
      f(X) ->
        Parent = self(),
        Pid = spawn(fun() ->
          put(key, X),
          erlang:hibernate(receives_test_hibernate3_dictionary, woken, [Parent])
        end),
        Pid ! go,
        receive M -> M end.
      woken(Parent) -> Parent ! {got, get(key)}.
      """

      assert_waits_like_beam(source, [f: [1]], tmp_dir)
    end

    test "a server that hibernates between messages keeps its state", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_hibernate3_server).
      -export([f/1, wake_up/1]).
      f(Xs) ->
        Pid = spawn(fun() -> loop([]) end),
        [call(Pid, X) || X <- Xs].
      call(Pid, X) ->
        Pid ! {call, self(), X},
        receive {reply, Y} -> Y end.
      loop(State) -> erlang:hibernate(receives_test_hibernate3_server, wake_up, [State]).
      wake_up(State) ->
        receive {call, From, X} ->
          From ! {reply, [X | State]},
          loop([X | State])
        end.
      """

      assert_waits_like_beam(source, [f: [[1]], f: [[1, 2, 3, 4]]], tmp_dir)
    end

    test "the function can be one the BEAM implements in C", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_hibernate3_c_function).
      -export([f/2, woken/2]).
      f(Kind, X) ->
        Parent = self(),
        Pid = spawn(fun() -> sleep(Kind, Parent, X) end),
        Pid ! go,
        receive M -> M end.
      sleep(send, Parent, X) -> erlang:hibernate(erlang, send, [Parent, {sent, X}]);
      sleep(apply_fun, Parent, X) ->
        erlang:hibernate(erlang, apply, [fun woken/2, [Parent, X]]);
      sleep(apply_mfa, Parent, X) ->
        erlang:hibernate(erlang, apply, [receives_test_hibernate3_c_function, woken, [Parent, X]]);
      sleep(hibernate, Parent, X) ->
        Args = [receives_test_hibernate3_c_function, woken, [Parent, X]],
        erlang:hibernate(erlang, hibernate, Args).
      woken(Parent, X) -> Parent ! {woken, X, receive M -> M after 0 -> none end}.
      """

      calls = for kind <- [:send, :apply_fun, :apply_mfa, :hibernate], do: {:f, [kind, 1]}
      assert_waits_like_beam(source, calls, tmp_dir)
    end

    # The call's own process hibernates, since its error is what's tested. The BEAM reports the error
    # as the reason of an exit signal.
    @tag :capture_log
    test "an error of the function, also undef for a missing one, ends the process", %{
      tmp_dir: tmp_dir
    } do
      binary =
        compile_erlang("""
        -module(receives_test_hibernate3_fails).
        -export([f/1, woken/0]).
        f(Name) ->
          self() ! go,
          try erlang:hibernate(receives_test_hibernate3_fails, Name, []) catch _:_ -> caught end.
        woken() -> error(my_error).
        """)

      calls = [f: [:woken], f: [:missing]]

      assert [
               {:error, :exit, {:my_error, _woken_stacktrace}},
               {:error, :exit, {:undef, _missing_stacktrace}}
             ] = run_beam(binary, calls)

      assert run_js(binary, calls, tmp_dir, pausable: :all) == [
               {:error, :error, :my_error},
               {:error, :error, :undef}
             ]
    end

    test "sleeps when it's called through apply/3 or a fun", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_hibernate3_dynamic).
      -export([f/2, woken/1]).
      f(Kind, Module) ->
        Parent = self(),
        Args = [receives_test_hibernate3_dynamic, woken, [Parent]],
        Pid = spawn(fun() ->
          X = try [sleep(Kind, Module, Args)] catch _:E -> E end,
          Parent ! {returned, X}
        end),
        Pid ! go,
        receive M -> M end.
      sleep(inst, Module, [M, F, A]) -> [Module:hibernate(M, F, A)];
      sleep(inst_tail, Module, [M, F, A]) -> Module:hibernate(M, F, A);
      sleep(applied, Module, Args) -> [apply(Module, hibernate, Args)];
      sleep(applied_tail, Module, Args) -> apply(Module, hibernate, Args);
      sleep(made_fun, _Module, Args) -> [call(fun erlang:hibernate/3, Args)];
      sleep(applied_fun, _Module, Args) -> [apply(fun erlang:hibernate/3, Args)].
      call(Fun, [M, F, A]) -> Fun(M, F, A).
      woken(Parent) -> Parent ! {woken, receive M -> M after 0 -> none end}.
      """

      kinds = [:inst, :inst_tail, :applied, :applied_tail, :made_fun, :applied_fun]
      assert_waits_like_beam(source, Enum.map(kinds, &{:f, [&1, :erlang]}), tmp_dir)
    end

    test "sleeps when it's called by Process.hibernate/3 or proc_lib:hibernate/3", %{
      tmp_dir: tmp_dir
    } do
      source = """
      -module(receives_test_hibernate3_callers).
      -export([process/1, proc_lib/1, woken/2]).
      process(X) ->
        Parent = self(),
        Pid = spawn(fun() ->
          'Elixir.Process':hibernate(receives_test_hibernate3_callers, woken, [Parent, X])
        end),
        Pid ! go,
        receive M -> M end.
      proc_lib(X) ->
        Parent = self(),
        Pid = spawn(fun() ->
          proc_lib:hibernate(receives_test_hibernate3_callers, woken, [Parent, X])
        end),
        Pid ! go,
        receive M -> M end.
      woken(Parent, X) -> Parent ! {woken, X, receive M -> M after 0 -> none end}.
      """

      assert_waits_like_beam(source, [process: [1], proc_lib: [1]], tmp_dir,
        other_modules: [
          cut_beam_file(Process, [:hibernate]),
          cut_beam_file(:proc_lib, [:hibernate, :wake_up])
        ]
      )
    end

    test "sleeps on when no message ever comes", %{tmp_dir: tmp_dir} do
      binary =
        compile_erlang("""
        -module(receives_test_hibernate3_stuck).
        -export([f/0]).
        f() -> [erlang:hibernate(receives_test_hibernate3_stuck, f, [])].
        """)

      assert run_js(binary, [{:f, []}], tmp_dir, pausable: :all) == [
               {:crash, "Error: the call's process is waiting, with nothing left to run"}
             ]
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

      assert_keys(compile_erlang(source), @marker_keys)

      assert_runs_like_beam(source, [{:f, [1]}], tmp_dir)
    end

    # The older messages are taken by pattern, since the BEAM doesn't always put a priority message a
    # process sends itself before the ordinary ones.
    test "a receive that matches a new reference leaves the older messages", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_marker_older).
      -export([f/1]).
      f(X) ->
        Alias = alias([priority]),
        self() ! {ordinary, 1},
        erlang:send(Alias, {priority, 1}, [priority]),
        self() ! {ordinary, 2},
        erlang:send(Alias, {priority, 2}, [priority]),
        Ref = make_ref(),
        self() ! {ordinary, 3},
        self() ! {Ref, X},
        Y = receive {Ref, Z} -> Z end,
        unalias(Alias),
        {Y, all(priority), all(ordinary), receive M -> M after 0 -> none end}.
      all(Kind) -> receive {Kind, N} -> [N | all(Kind)] after 0 -> [] end.
      """

      assert_keys(compile_erlang(source), @marker_keys)
      assert_runs_like_beam(source, [{:f, [1]}], tmp_dir)
    end

    test "a receive that matches a new reference doesn't look at the older messages", %{
      tmp_dir: tmp_dir
    } do
      source = """
      -module(receives_test_marker_skips).
      -export([f/1]).
      f(X) ->
        Alias = alias([priority]),
        self() ! old,
        erlang:send(Alias, old, [priority]),
        Ref = make_ref(),
        self() ! new,
        self() ! {Ref, X},
        receive {Ref, Y} -> Y end.
      """

      # Interpreter.receivePeek() can't be wrapped, since the module's JS takes it before this runs.
      setup_js = """
      const peekMessage = Scheduler.peekMessage;
      Scheduler.peekMessage = () => {
        const message = peekMessage();
        if (message !== undefined && Interpreter.isStrictlyEqual(message, Type.atom("old"))) {
          throw new Error("looked at an older message");
        }
        return message;
      };
      """

      assert_runs_like_beam(source, [{:f, [1]}], tmp_dir, setup_js: setup_js)
    end

    test "nested receives that match new references", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_marker_nested).
      -export([inner_first/1, outer_first/1]).
      inner_first(X) ->
        self() ! old,
        Ref1 = make_ref(),
        self() ! between,
        Ref2 = make_ref(),
        self() ! {Ref2, X},
        self() ! {Ref1, [X]},
        Y = receive {Ref1, A} -> receive {Ref2, B} -> {A, B} end end,
        {Y, all()}.
      outer_first(X) ->
        self() ! old,
        Ref1 = make_ref(),
        self() ! {Ref1, X},
        Y = receive
              {Ref1, A} ->
                self() ! between,
                Ref2 = make_ref(),
                self() ! {Ref2, [X]},
                receive {Ref2, B} -> {A, B} end
            end,
        {Y, all()}.
      all() -> receive M -> [M | all()] after 0 -> [] end.
      """

      assert_keys(compile_erlang(source), @marker_keys)
      assert_runs_like_beam(source, [{:inner_first, [1]}, {:outer_first, [1]}], tmp_dir)
    end

    test "a local function that receives on a new reference it's given", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_marker_local).
      -export([f/1]).
      f(X) ->
        self() ! old,
        Ref = make_ref(),
        self() ! {Ref, X},
        Y = [wait(Ref)],
        {Y, receive M -> M end}.
      wait(Ref) -> receive {Ref, X} -> X end.
      """

      assert_keys(compile_erlang(source), @marker_keys)
      assert_runs_like_beam(source, [{:f, [1]}], tmp_dir)
    end

    # More calls fail than a mailbox keeps markers.
    test "a receive after errors left markers behind", %{tmp_dir: tmp_dir} do
      source = """
      -module(receives_test_marker_error).
      -export([f/2]).
      f(Failing, X) ->
        self() ! old,
        Errors = [catch call(fail, Y) || Y <- Failing],
        Z = call(ok, X),
        {length(Errors), Z, all()}.
      call(Kind, X) ->
        Ref = make_ref(),
        self() ! {Ref, X},
        check(Kind),
        receive {Ref, Y} -> Y end.
      check(ok) -> ok;
      check(fail) -> throw(failed).
      all() -> receive {_, X} -> [X | all()]; X -> [X | all()] after 0 -> [] end.
      """

      assert_keys(compile_erlang(source), @marker_keys)
      assert_runs_like_beam(source, [{:f, [[1], :a]}, {:f, [Enum.to_list(1..20), :a]}], tmp_dir)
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
