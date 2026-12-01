defmodule Hologram.Sync.BoundedReadTest do
  # async: false - starts sync's own pool under its registered name.
  use Hologram.Test.BasicCase, async: false

  import ExUnit.CaptureLog
  import Hologram.Sync.BoundedRead

  alias Hologram.DB.Config
  alias Hologram.DB.Connection
  alias Hologram.Sync.Pool
  alias Hologram.Test.TCPProxy

  @max_memory 10 * 1024 * 1024

  defp backend_pid do
    {:ok, %Postgrex.Result{rows: [[pid]]}} = Connection.query("SELECT pg_backend_pid()")

    pid
  end

  defp run_on_pool(fun, opts \\ []) do
    Pool.run(fn -> run(& &1.(fun), opts) end)
  end

  defp start_pool do
    put_app_env(:sync, pool_size: 1)
    start_supervised!(Pool.child_spec())
  end

  # A connection a read was killed on is closed, and the driver logs it.
  defp run_killed(fun, opts) do
    {result, _log} =
      with_log(fn ->
        result = run_on_pool(fun, opts)

        # Answers once the pool has its connection again.
        run_on_pool(&backend_pid/0)

        result
      end)

    result
  end

  # A pool of one connection, through the given proxy. The driver logs what the proxy does to it.
  defp with_proxied_pool(proxy, opts, fun) do
    {:ok, connection} =
      [pool_size: 1]
      |> Config.connection_opts()
      |> Keyword.merge(hostname: "localhost", port: TCPProxy.port(proxy))
      |> Keyword.merge(opts)
      |> Postgrex.start_link()

    {result, _log} =
      with_log(fn ->
        result = Connection.with_connection(connection, fun)
        GenServer.stop(connection)

        result
      end)

    result
  end

  describe "run/2 in a process of its own" do
    setup do
      # No connection is needed by what is run here, so none is checked out.
      Connection.enter_sandbox()
    end

    test "returns what the function returns" do
      assert run(fn _on_connection -> {:rows, [1, 2]} end) == {:ok, {:rows, [1, 2]}}
    end

    test "leaves no message behind" do
      run(fn _on_connection -> :done end)
      run(fn _on_connection -> Process.sleep(:infinity) end, max_time_ms: 10)

      assert Process.info(self(), :messages) == {:messages, []}
    end

    test "names the caller among the process's callers" do
      caller = self()

      assert {:ok, [^caller | _callers]} = run(fn _on_connection -> Process.get(:"$callers") end)
    end

    test "raises what the function raises" do
      assert_raise ArgumentError, "my_message", fn ->
        run(fn _on_connection -> raise ArgumentError, "my_message" end)
      end
    end

    test "throws what the function throws" do
      assert catch_throw(run(fn _on_connection -> throw(:my_value) end)) == :my_value
    end

    test "exits with what the function exits with" do
      assert catch_exit(run(fn _on_connection -> exit(:my_reason) end)) == :my_reason
    end

    test "logs nothing of what the function raises" do
      log =
        capture_log(fn ->
          assert_raise RuntimeError, fn -> run(fn _on_connection -> raise "my_secret" end) end
        end)

      assert log == ""
    end

    test "stops a function whose heap is over the limit" do
      fun = fn _on_connection -> Enum.to_list(1..10_000_000) end

      log = capture_log(fn -> assert run(fun, max_memory: @max_memory) == {:error, :memory} end)

      assert log == ""
    end

    test "stops a function that holds binaries over the limit" do
      fun = fn _on_connection ->
        1..1_000
        |> Enum.map(fn _index -> :binary.copy(<<0>>, 1024 * 1024) end)
        |> length()
      end

      assert run(fun, max_memory: @max_memory) == {:error, :memory}
    end

    test "counts none of the memory the caller has" do
      held = Enum.to_list(1..2_000_000)

      assert run(fn _on_connection -> :done end, max_memory: @max_memory) == {:ok, :done}
      assert length(held) == 2_000_000
    end

    test "stops a function that runs over the time limit" do
      test_pid = self()

      fun = fn _on_connection ->
        send(test_pid, {:reader, self()})
        Process.sleep(:infinity)
      end

      assert run(fun, max_time_ms: 50) == {:error, :time}

      assert_received {:reader, reader}
      refute Process.alive?(reader)
    end

    test "answers when the function's process is ended by one linked to it" do
      fun = fn _on_connection ->
        spawn_link(fn -> exit(:my_reason) end)
        Process.sleep(:infinity)
      end

      assert run(fun) == {:error, :exit}
    end

    test "stops with the caller" do
      test_pid = self()

      caller =
        spawn(fn ->
          Connection.enter_sandbox()

          run(fn _on_connection ->
            send(test_pid, {:reader, self()})
            Process.sleep(:infinity)
          end)
        end)

      assert_receive {:reader, reader}
      monitor = Process.monitor(reader)
      Process.exit(caller, :kill)

      assert_receive {:DOWN, ^monitor, :process, ^reader, _reason}, 1_000
    end
  end

  describe "run/2 on a database connection" do
    @describetag :database

    test "runs the function on one connection of what the caller's queries go through" do
      start_pool()

      fun = fn ->
        {:ok, %Postgrex.Result{rows: [[name]]}} =
          Connection.query("SELECT current_setting('application_name')")

        {name, backend_pid(), backend_pid()}
      end

      assert {:ok, {"hologram_sync", pid, pid}} = run_on_pool(fun)
    end

    test "gives the connection back" do
      start_pool()

      assert {:ok, pid} = run_on_pool(&backend_pid/0)
      assert {:ok, ^pid} = run_on_pool(&backend_pid/0)
    end

    test "gives the connection back after the function raised" do
      start_pool()
      assert {:ok, pid} = run_on_pool(&backend_pid/0)

      assert_raise RuntimeError, fn -> run_on_pool(fn -> raise "my_message" end) end

      assert {:ok, ^pid} = run_on_pool(&backend_pid/0)
    end

    test "opens a snapshot in the function" do
      start_pool()

      fun = fn -> Connection.snapshot(&backend_pid/0) end

      assert {:ok, {:ok, _pid}} = run_on_pool(fun)
    end

    test "stops a read that is over the memory limit, and the pool has its connection again" do
      start_pool()

      fun = fn ->
        Connection.query("SELECT repeat('a', 1000) FROM generate_series(1, 1000000)")
      end

      assert run_killed(fun, max_memory: @max_memory) == {:error, :memory}
      assert {:ok, _pid} = run_on_pool(&backend_pid/0)
    end

    test "stops a statement that runs over the time limit, and the pool has its connection again" do
      start_pool()

      fun = fn -> Connection.query("SELECT pg_sleep(60)") end

      assert run_killed(fun, max_time_ms: 100) == {:error, :time}
      assert {:ok, _pid} = run_on_pool(&backend_pid/0)
    end

    test "counts no wait for a connection as the function's time" do
      start_pool()
      test_pid = self()

      holder =
        Task.async(fn ->
          run_on_pool(fn ->
            send(test_pid, :held)
            Process.sleep(1_000)
          end)
        end)

      assert_receive :held, 5_000

      assert run_on_pool(fn -> :done end, max_time_ms: 500) == {:ok, :done}
      assert Task.await(holder) == {:ok, :ok}
    end

    test "counts no wait for another connection when the one at hand was closed" do
      proxy = start_supervised!(TCPProxy)
      :ok = TCPProxy.open(proxy)

      # A connection takes longer to open than the read may take.
      opts = [after_connect: fn _connection -> Process.sleep(1_500) end, queue_target: 10_000]

      fun = fn ->
        # Answers once the connection is open.
        pid = backend_pid()
        :ok = TCPProxy.close_all_at_next_statement(proxy)

        {pid, run(fn on_connection -> on_connection.(&backend_pid/0) end, max_time_ms: 1_000)}
      end

      assert {closed_pid, {:ok, pid}} = with_proxied_pool(proxy, opts, fun)
      assert pid != closed_pid
    end

    test "stops a read whose connection went silent" do
      proxy = start_supervised!(TCPProxy)
      :ok = TCPProxy.open(proxy)

      fun = fn ->
        # Answers once the connection is open.
        backend_pid()
        :ok = TCPProxy.freeze(proxy)

        run(& &1.(fn -> :done end), max_time_ms: 100)
      end

      assert with_proxied_pool(proxy, [], fun) == {:error, :time}
    end

    test "counts the time the function goes on for after it got no connection" do
      # Refuses connections.
      proxy = start_supervised!(TCPProxy)
      test_pid = self()

      read = fn on_connection ->
        assert_raise DBConnection.ConnectionError, fn -> on_connection.(fn -> :done end) end

        send(test_pid, :got_none)
        Process.sleep(:infinity)
      end

      outcome =
        with_proxied_pool(proxy, [queue_interval: 10, queue_target: 10], fn ->
          run(read, max_time_ms: 200)
        end)

      assert outcome == {:error, :time}
      assert_received :got_none
    end

    test "counts the time the function ran before and after the wait for a connection" do
      start_pool()

      fun = fn on_connection ->
        Process.sleep(150)
        on_connection.(fn -> Process.sleep(150) end)
      end

      assert Pool.run(fn -> run(fun, max_time_ms: 250) end) == {:error, :time}
    end

    test "holds no connection before the function asks for one" do
      start_pool()

      fun = fn _on_connection ->
        # On the pool's one connection.
        {:ok, pid} = Pool.run(fn -> run(& &1.(fn -> backend_pid() end)) end)

        pid
      end

      assert {:ok, pid} = Pool.run(fn -> run(fun) end)
      assert is_integer(pid)
    end

    test "gives the driver longer than the read when the caller has set no timeout" do
      timeout = fn -> Process.get({Connection, :timeout}) end

      assert run(& &1.(timeout)) == {:ok, :timer.seconds(30)}

      assert Connection.with_timeout(1_000, fn -> run(& &1.(timeout)) end) == {:ok, 1_000}
    end
  end
end
