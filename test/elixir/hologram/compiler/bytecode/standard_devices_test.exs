defmodule Hologram.Compiler.Bytecode.StandardDevicesTest do
  # Not async, because capture_io(:stderr, fun) in another test gives the name standard_error to a
  # process of its own for a while, in the whole VM. The tests of IO.warn/1,2 here do so too.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Reflection

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

  @moduletag :tmp_dir

  # Runs the function while a process of its own has the name standard_error, and returns the requests
  # the process got, without the color codes the text has when the tests run in a terminal.
  defp standard_error_requests(fun) do
    device = Process.whereis(:standard_error)
    test_pid = self()

    Process.unregister(:standard_error)

    pid =
      spawn_link(fn ->
        Process.register(self(), :standard_error)
        send(test_pid, :registered)
        collect_requests([])
      end)

    try do
      assert_receive :registered
      fun.()
      send(pid, {:stop, test_pid})
      assert_receive {:requests, requests}

      Enum.map(requests, fn {:put_chars, encoding, text} ->
        {:put_chars, encoding, String.replace(text, ~r/\e\[\d+m/, "")}
      end)
    after
      Process.unregister(:standard_error)
      Process.register(device, :standard_error)
    end
  end

  # Keeps running once it's stopped, so that it has the name until the caller takes it away.
  defp collect_requests(requests) do
    receive do
      {:io_request, from, reply_as, request} ->
        send(from, {:io_reply, reply_as, :ok})
        collect_requests([request | requests])

      {:stop, pid} ->
        send(pid, {:requests, Enum.reverse(requests)})
        collect_requests([])
    end
  end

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

  describe "IO.warn/1,2 and IO.warn_once/3 without the device under the name standard_error" do
    # On the client the port is Elixir code, which can't wait for the reply of an app's process yet, so
    # test/javascript/elixir/io_test.mjs checks what it gives to :io.put_chars/2.
    test "what a process that took the name gets on the BEAM" do
      assert standard_error_requests(fn -> assert IO.warn("my warning", []) == :ok end) == [
               {:put_chars, :unicode, "warning: my warning\n\n"}
             ]

      stacktrace = [
        {MyModule, :my_fun, 1, [file: ~c"lib/my_module.ex", line: 11]},
        {MyModule, :my_fun, [1], []}
      ]

      assert standard_error_requests(fn -> IO.warn("my warning", stacktrace) end) == [
               {:put_chars, :unicode,
                "warning: my warning\n  lib/my_module.ex:11: MyModule.my_fun/1\n  MyModule.my_fun(1)\n\n"}
             ]

      assert standard_error_requests(fn ->
               IO.warn("my warning", file: "lib/my_module.ex", line: 7, module: MyModule)
             end) == [
               {:put_chars, :unicode,
                "warning: my warning\n└─ lib/my_module.ex:7: MyModule (module)\n\n"}
             ]

      # The lines after the message are the ones of the current stacktrace, the caller first.
      assert [{:put_chars, :unicode, "warning: my warning\n  " <> entries}] =
               standard_error_requests(fn -> assert IO.warn("my warning") == :ok end)

      assert entries =~
               ~r/^\S+standard_devices_test\.exs:\d+: anonymous fn\/0 in #{inspect(__MODULE__)}\./

      assert String.ends_with?(entries, "\n\n")

      # The key stays in the VM's table, so a second run in the same VM needs another one.
      key = {__MODULE__, make_ref()}

      warn_once = fn ->
        assert IO.warn_once(key, fn -> "my warning" end, 2) == :ok
      end

      assert [{:put_chars, :unicode, "warning: my warning\n  " <> once_entries}] =
               standard_error_requests(fn -> for _i <- 1..2, do: warn_once.() end)

      assert once_entries =~
               ~r/^\S+standard_devices_test\.exs:\d+: anonymous fn\/1 in #{inspect(__MODULE__)}\./
    end

    test "with nobody or the caller itself under the name", %{tmp_dir: tmp_dir} do
      source = """
      -module(standard_devices_test_warn).
      -export([nobody/1, itself/1]).
      nobody(Message) ->
        Device = whereis(standard_error),
        unregister(standard_error),
        try 'Elixir.IO':warn(Message, [])
        after register(standard_error, Device)
        end.
      itself(Message) ->
        Device = whereis(standard_error),
        unregister(standard_error),
        register(standard_error, self()),
        try 'Elixir.IO':warn(Message, [])
        after
          unregister(standard_error),
          register(standard_error, Device)
        end.
      """

      # The runner has only the Erlang ports.
      setup_js = """
      const {default: ElixirIO} = await import("#{import_url("assets/js/elixir/io.mjs")}");
      globalThis[Interpreter.moduleJsName("Elixir.IO")] = ElixirIO;
      """

      {:io, io_binary, _file} = :code.get_object_code(:io)

      ported =
        for {name, arity} <- CompiledErlang.hand_ported_functions(:io, @erlang_js_dir),
            {name, arity} != {:execute_request, 3},
            do: {:io, name, arity}

      calls = [{:nobody, [~c"my warning"]}, {:itself, [~c"my warning"]}]

      assert [{:error, :error, :badarg}, {:error, :error, :calling_self}] =
               run_beam(compile_erlang(source), calls)

      assert_runs_like_beam(source, calls, tmp_dir,
        other_modules: [io_binary],
        ported: ported,
        setup_js: setup_js
      )
    end
  end
end
