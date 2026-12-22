defmodule Hologram.Compiler.Bytecode.StandardDevicesTest do
  # Not async, because capture_io(:stderr, fun) in another test gives the name standard_error to a
  # process of its own for a while, in the whole VM.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Test.BytecodeRunner

  @moduletag :tmp_dir

  # On the BEAM the devices are the test VM's own, so the requests print nothing, and the links and
  # monitors are taken away again.
  describe "the devices as processes" do
    test "io_request messages", %{tmp_dir: tmp_dir} do
      source = """
      -module(standard_devices_test_io_request).
      -export([empty/1, request_by_name/2, request_by_node/2, request_by_pid/2, send_by_pid/2]).
      empty(Chars) -> [Chars | Chars].
      request_by_name(Name, Request) ->
        Ref = make_ref(),
        Name ! {io_request, self(), Ref, Request},
        reply(Ref).
      request_by_node(Name, Request) ->
        Ref = make_ref(),
        {Name, node()} ! {io_request, self(), Ref, Request},
        reply(Ref).
      request_by_pid(Name, Request) ->
        Ref = make_ref(),
        whereis(Name) ! {io_request, self(), Ref, Request},
        reply(Ref).
      send_by_pid(Name, Request) ->
        Ref = make_ref(),
        Kept = {Name, Request},
        Message = {io_request, self(), Ref, Request},
        Sent = whereis(Name) ! Message,
        {Sent =:= Message, reply(Ref), Kept}.
      reply(Ref) -> receive {io_reply, Ref, Reply} -> Reply end.
      """

      requests = [
        {:put_chars, :unicode, ""},
        {:put_chars, :unicode, :standard_devices_test_io_request, :empty, [[]]}
      ]

      calls =
        for function <- [:request_by_name, :request_by_node, :request_by_pid, :send_by_pid],
            name <- [:user, :standard_error],
            request <- requests,
            do: {function, [name, request]}

      assert [{:ok, :ok} | _results] = run_beam(compile_erlang(source), calls)

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    # The reply to the second request comes after any reply to the first, so the test needs no timeout.
    # A name nobody has would crash the test VM's user, so that is only in the JS tests.
    test "io_request messages that give their sender by its name", %{tmp_dir: tmp_dir} do
      source = """
      -module(standard_devices_test_sender_name).
      -export([request/2, request_with_node/2]).
      request(Device, Request) -> request(Device, Request, standard_devices_test_sender).
      request_with_node(Device, Request) ->
        request(Device, Request, {standard_devices_test_sender, node()}).
      request(Device, Request, From) ->
        register(standard_devices_test_sender, self()),
        Device ! {io_request, From, by_name, Request},
        Device ! {io_request, self(), by_pid, {put_chars, unicode, <<>>}},
        receive {io_reply, by_pid, ok} -> ok end,
        Result = receive {io_reply, by_name, Reply} -> Reply after 0 -> none end,
        unregister(standard_devices_test_sender),
        Result.
      """

      requests = [
        {:put_chars, :unicode, ""},
        {:get_line, :unicode, "abc"},
        {:get_password, :unicode}
      ]

      calls =
        for function <- [:request, :request_with_node],
            name <- [:user, :standard_error],
            request <- requests,
            do: {function, [name, request]}

      expected = [:ok, {:error, :request}, {:error, :request}, :none, :none, :none]

      assert run_beam(compile_erlang(source), calls) ==
               Enum.map(expected ++ expected, &{:ok, &1})

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "link/1 and monitor/2", %{tmp_dir: tmp_dir} do
      source = """
      -module(standard_devices_test_links).
      -export([link_to/1, monitor_name/1, monitor_pid/1]).
      link_to(Name) ->
        process_flag(trap_exit, true),
        Pid = whereis(Name),
        Linked = link(Pid),
        Message = receive {'EXIT', Pid, Reason} -> Reason after 0 -> none end,
        {Linked, Message, unlink(Pid)}.
      monitor_name(Name) -> monitor_item(Name).
      monitor_pid(Name) -> monitor_item(whereis(Name)).
      monitor_item(Item) ->
        Ref = monitor(process, Item),
        Message = receive {'DOWN', Ref, process, _, Reason} -> Reason after 0 -> none end,
        {Message, demonitor(Ref, [info])}.
      """

      calls =
        for function <- [:link_to, :monitor_name, :monitor_pid],
            name <- [:user, :standard_error],
            do: {function, [name]}

      assert run_beam(compile_erlang(source), calls) ==
               List.duplicate({:ok, {true, :none, true}}, 2) ++
                 List.duplicate({:ok, {:none, true}}, 4)

      assert_runs_like_beam(source, calls, tmp_dir)
    end
  end
end
