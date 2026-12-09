defmodule Hologram.DB.Instance.RequestTest do
  # async: false - the store is one for the whole VM.
  use Hologram.Test.BasicCase, async: false

  import Hologram.DB.Instance.Request

  alias ExUnit.CaptureIO
  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.MisuseError

  setup do
    start_supervised!(Store)

    :ok
  end

  # As Bandit does between two requests on one connection.
  defp clear_dictionary(server) do
    Agent.get(server, fn _state ->
      for key <- Process.get_keys(), key not in [:"$ancestors", :"$initial_call"] do
        Process.delete(key)
      end

      :ok
    end)
  end

  # What the process of a request is, once a request of the given token, or of none, is bound.
  defp bind_in(server, token \\ nil) do
    Agent.get(server, fn _state ->
      {status(conn(token)), Instance.current(), Process.group_leader()}
    end)
  end

  defp conn(nil), do: Plug.Test.conn(:get, "/")

  defp conn(token) do
    nil
    |> conn()
    |> Plug.Conn.put_req_header("user-agent", "Chrome HologramTest (#{token})")
  end

  # The connection header of the response to a request of the given conn.
  defp connection_header(conn) do
    {_status, conn} = bind(conn)

    conn
    |> Plug.Conn.send_resp(200, "")
    |> Plug.Conn.get_resp_header("connection")
  end

  defp http_2(conn) do
    update_in(conn.adapter, fn {adapter, state} ->
      {adapter, %{state | http_protocol: :"HTTP/2"}}
    end)
  end

  # Leases a new instance to a process other than the test's, and starts its relay.
  defp lease! do
    instance = Instance.new("my_db")
    owner = spawn(fn -> :ok end)
    Store.put_owner(owner, instance)

    {instance, Store.start_relay(instance)}
  end

  # Starts what answers requests as a web server's process does: it belongs to no test, as what
  # started it has ended and it prints through the node's own group leader.
  defp start_server! do
    test_pid = self()

    {starter, ref} =
      spawn_monitor(fn ->
        Process.group_leader(self(), Process.whereis(:user))
        {:ok, server} = Agent.start(fn -> nil end)
        send(test_pid, {:server, server})
      end)

    assert_receive {:DOWN, ^ref, :process, ^starter, :normal}
    assert_receive {:server, server}
    on_exit(fn -> Process.exit(server, :kill) end)

    server
  end

  # What binding the request of the given conn returns, without its conn.
  defp status(conn) do
    {status, _conn} = bind(conn)

    status
  end

  defp user, do: Process.whereis(:user)

  describe "bind/1, with a token" do
    test "binds the process to the instance" do
      {instance, relay} = lease!()

      assert bind_in(start_server!(), instance.id) == {:ok, instance, relay}
    end

    test "has the process use data while those of no test are refused" do
      Store.refuse_unowned()
      {instance, _relay} = lease!()
      server = start_server!()
      bind_in(server, instance.id)

      assert Agent.get(server, fn _state -> Instance.current!() end) == instance
    end

    test "takes it over the shared instance" do
      {instance, relay} = lease!()
      {shared, _relay} = lease!()
      Store.put_shared(shared)

      assert bind_in(start_server!(), instance.id) == {:ok, instance, relay}
    end

    test "takes it over the instance that has claimed the process" do
      {instance, relay} = lease!()
      {other, _relay} = lease!()
      server = start_server!()
      Store.claim(server, other)

      assert bind_in(server, instance.id) == {:ok, instance, relay}
    end

    test "binds the process of an earlier request to the instance of this one" do
      {instance_1, _relay} = lease!()
      {instance_2, relay_2} = lease!()
      server = start_server!()
      bind_in(server, instance_1.id)

      assert bind_in(server, instance_2.id) == {:ok, instance_2, relay_2}
      assert bind_in(server) == {:ok, Instance.default(), user()}
    end

    test "finds the instance in a process the request spawned whose starter has ended" do
      {instance, _relay} = lease!()
      server = start_server!()
      test_pid = self()

      starter =
        Agent.get(server, fn _state ->
          bind(conn(instance.id))

          spawn(fn ->
            orphan =
              spawn(fn ->
                receive do
                  :go -> send(test_pid, {:found, Instance.current()})
                end
              end)

            send(test_pid, {:orphan, orphan})
          end)
        end)

      ref = Process.monitor(starter)
      assert_receive {:DOWN, ^ref, :process, ^starter, _reason}
      assert_receive {:orphan, orphan}

      # The next request clears what the process had.
      bind_in(server)
      send(orphan, :go)

      assert_receive {:found, ^instance}
    end

    test "judges a process an earlier request left running by that one" do
      {instance_1, _relay} = lease!()
      {instance_2, _relay} = lease!()
      server = start_server!()
      test_pid = self()

      child =
        Agent.get(server, fn _state ->
          bind(conn(instance_1.id))

          spawn(fn ->
            receive do
              :go -> send(test_pid, {:found, Instance.current()})
            end
          end)
        end)

      bind_in(server, instance_2.id)
      send(child, :go)

      assert_receive {:found, ^instance_1}
    end

    test "judges a process an earlier request left running by that one after a request of none" do
      {instance, _relay} = lease!()
      server = start_server!()
      test_pid = self()

      child =
        Agent.get(server, fn _state ->
          bind(conn(instance.id))

          spawn(fn ->
            receive do
              :go -> send(test_pid, {:found, Instance.current()})
            end
          end)
        end)

      bind_in(server)
      send(child, :go)

      assert_receive {:found, ^instance}
    end

    test "binds anew after the server cleared the process's dictionary" do
      {instance_1, _relay} = lease!()
      {instance_2, relay_2} = lease!()
      {ended, _relay} = lease!()
      Store.end_lease(ended)
      server = start_server!()

      bind_in(server, instance_1.id)
      clear_dictionary(server)
      assert bind_in(server, instance_2.id) == {:ok, instance_2, relay_2}

      clear_dictionary(server)
      assert bind_in(server, ended.id) == {:ended, Instance.default(), user()}

      bind_in(server, instance_1.id)
      clear_dictionary(server)
      assert bind_in(server) == {:ok, Instance.default(), user()}
    end

    test "refuses a token whose lease has ended" do
      {instance, _relay} = lease!()
      Store.end_lease(instance)

      assert bind_in(start_server!(), instance.id) ==
               {:ended, Instance.default(), user()}
    end

    test "refuses a token of no lease" do
      assert bind_in(start_server!(), "0a1b2c") == {:ended, Instance.default(), user()}
    end

    test "clears what an earlier request was bound to when it refuses the token" do
      {instance, _relay} = lease!()
      server = start_server!()
      bind_in(server, instance.id)
      Store.end_lease(instance)

      assert bind_in(server, instance.id) == {:ended, Instance.default(), user()}
    end
  end

  describe "bind/1, with no token" do
    test "leaves a process of no test as it is" do
      assert bind_in(start_server!()) == {:ok, Instance.default(), user()}
    end

    test "leaves a process of no test refused" do
      Store.refuse_unowned()
      server = start_server!()
      bind_in(server)

      assert Agent.get(server, fn _state -> Instance.refused?() end)
    end

    test "keeps a process of no test so when an instance is shared meanwhile" do
      {shared, relay} = lease!()
      server = start_server!()
      bind_in(server)
      Store.put_shared(shared)

      assert Agent.get(server, fn _state -> Instance.current() end) == Instance.default()
      assert bind_in(server) == {:ok, shared, relay}
    end

    test "leaves a process of no test to the instance that claims it meanwhile" do
      {instance, _relay} = lease!()
      server = start_server!()
      bind_in(server)
      Store.claim(server, instance)

      assert Agent.get(server, fn _state -> Instance.current() end) == instance
    end

    test "keeps a process that a request of no test started so" do
      {shared, _relay} = lease!()
      server = start_server!()
      test_pid = self()

      child =
        Agent.get(server, fn _state ->
          bind(conn(nil))

          spawn(fn ->
            receive do
              :go -> send(test_pid, {:found, status(conn(nil)), Instance.current()})
            end
          end)
        end)

      Store.put_shared(shared)
      send(child, :go)

      default = Instance.default()
      assert_receive {:found, :ok, ^default}
    end

    test "clears the instance and the group leader of an earlier request" do
      {instance, _relay} = lease!()
      server = start_server!()
      bind_in(server, instance.id)

      assert bind_in(server) == {:ok, Instance.default(), user()}
    end

    test "clears the instance of an earlier request whose lease has ended" do
      {instance, _relay} = lease!()
      server = start_server!()
      bind_in(server, instance.id)
      Store.end_lease(instance)

      assert bind_in(server) == {:ok, Instance.default(), user()}
    end

    test "binds the process to the shared instance, for good" do
      {shared, relay} = lease!()
      Store.put_shared(shared)
      server = start_server!()

      assert bind_in(server) == {:ok, shared, relay}

      Store.unshare(shared)

      assert Agent.get(server, fn _state -> Instance.current() end) == shared
    end

    test "has the process of the shared instance told once its lease has ended" do
      {shared, _relay} = lease!()
      Store.put_shared(shared)
      server = start_server!()
      bind_in(server)
      Store.end_lease(shared)

      message =
        Agent.get(server, fn _state ->
          try do
            Instance.current()
          rescue
            error in MisuseError -> error.message
          end
        end)

      assert message =~ "has ended"
      assert bind_in(server) == {:ok, Instance.default(), user()}
    end

    test "binds the process to the instance that has claimed it over the shared one" do
      {instance, relay} = lease!()
      {shared, _relay} = lease!()
      server = start_server!()
      Store.claim(server, instance)
      Store.put_shared(shared)

      assert bind_in(server) == {:ok, instance, relay}
    end

    test "leaves a process of the default instance as it is" do
      {shared, _relay} = lease!()
      Store.put_shared(shared)
      server = start_server!()
      Agent.get(server, fn _state -> Instance.put_current(Instance.default()) end)

      assert bind_in(server) == {:ok, Instance.default(), user()}
      assert bind_in(server) == {:ok, Instance.default(), user()}
    end
  end

  describe "bind/1, in a process of a test" do
    setup do
      instance = Instance.new("my_db")
      Store.put_owner(self(), instance)

      [group_leader: Process.group_leader(), instance: instance]
    end

    test "keeps the instance leased to it", %{group_leader: group_leader, instance: instance} do
      assert status(conn(nil)) == :ok
      assert Instance.current() == instance

      # Put in the process by now.
      assert status(conn(nil)) == :ok
      assert Instance.current() == instance
      assert Process.group_leader() == group_leader
    end

    test "keeps it over a token", %{group_leader: group_leader, instance: instance} do
      {other, _relay} = lease!()

      assert status(conn(other.id)) == :ok
      assert Instance.current() == instance
      assert Process.group_leader() == group_leader
    end

    test "keeps a sandbox" do
      sandbox = Instance.new_sandbox("my_db", :my_pool, self())
      Store.put_owner(self(), sandbox)

      assert status(conn(nil)) == :ok
      assert Instance.current() == sandbox
    end

    test "keeps it in a task", %{instance: instance} do
      {other, _relay} = lease!()

      task =
        Task.async(fn ->
          bind(conn(other.id))
          Instance.current()
        end)

      assert Task.await(task) == instance
    end
  end

  describe "bind/1, the connection" do
    # A process that belongs to no test.
    defp header_in(server, conn) do
      Agent.get(server, fn _state -> connection_header(conn) end)
    end

    test "is closed after a request bound to an instance" do
      {instance, _relay} = lease!()

      assert header_in(start_server!(), conn(instance.id)) == ["close"]
    end

    test "is closed after a request bound to the shared instance" do
      {shared, _relay} = lease!()
      Store.put_shared(shared)

      assert header_in(start_server!(), conn(nil)) == ["close"]
    end

    test "is closed after a request bound to the instance that has claimed its process" do
      {instance, _relay} = lease!()
      server = start_server!()
      Store.claim(server, instance)

      assert header_in(server, conn(nil)) == ["close"]
    end

    test "is closed after a request bound to none" do
      assert header_in(start_server!(), conn(nil)) == ["close"]
    end

    test "is closed after a request that is refused" do
      assert header_in(start_server!(), conn("0a1b2c")) == ["close"]
    end

    test "is closed whatever the app answers" do
      request = conn(nil)

      header =
        Agent.get(start_server!(), fn _state ->
          {:ok, conn} = bind(request)

          conn
          |> Plug.Conn.put_resp_header("connection", "keep-alive")
          |> Plug.Conn.send_resp(200, "")
          |> Plug.Conn.get_resp_header("connection")
        end)

      assert header == ["close"]
    end

    test "isn't closed over HTTP/2" do
      {instance, _relay} = lease!()

      request =
        instance.id
        |> conn()
        |> http_2()

      assert header_in(start_server!(), request) == []
    end

    test "is left alone after a response that was sent before" do
      unsent = conn(nil)
      request = Plug.Conn.send_resp(unsent, 200, "")

      assert Agent.get(start_server!(), fn _state -> status(request) end) == :ok
    end

    test "isn't closed in a process of a test" do
      Store.put_owner(self(), Instance.new("my_db"))

      assert connection_header(conn(nil)) == []
    end

    test "isn't closed by the default instance put in a process" do
      server = start_server!()
      Agent.get(server, fn _state -> Instance.put_current(Instance.default()) end)

      assert header_in(server, conn(nil)) == []
    end
  end

  describe "bind/1, the group leader" do
    test "is left to a capture that started after an earlier request" do
      output =
        Agent.get(start_server!(), fn _state ->
          bind(conn(nil))

          CaptureIO.capture_io(fn ->
            bind(conn(nil))
            IO.write("captured")
          end)
        end)

      assert output == "captured"
    end

    test "isn't put back to a capture that has ended" do
      server = start_server!()

      Agent.get(server, fn _state ->
        CaptureIO.capture_io(fn -> bind(conn(nil)) end)
      end)

      assert bind_in(server) == {:ok, Instance.default(), user()}
    end

    test "isn't put back to a capture that has ended after a request with a token" do
      {instance, relay} = lease!()
      server = start_server!()

      Agent.get(server, fn _state ->
        CaptureIO.capture_io(fn -> bind(conn(nil)) end)
      end)

      assert bind_in(server, instance.id) == {:ok, instance, relay}
      assert bind_in(server) == {:ok, Instance.default(), user()}
    end

    test "is put back after a capture between two requests with a token" do
      {instance, _relay} = lease!()
      server = start_server!()

      Agent.get(server, fn _state ->
        bind(conn(instance.id))

        CaptureIO.capture_io(fn -> bind(conn(instance.id)) end)
      end)

      assert bind_in(server) == {:ok, Instance.default(), user()}
    end

    test "isn't put back to a capture that has ended and that two requests of no test were made in" do
      {instance, _relay} = lease!()
      server = start_server!()

      Agent.get(server, fn _state ->
        bind(conn(instance.id))

        CaptureIO.capture_io(fn ->
          bind(conn(nil))
          bind(conn(nil))
        end)
      end)

      assert bind_in(server) == {:ok, Instance.default(), user()}
    end
  end

  describe "bind/1, a task left under a supervisor" do
    # Starts a task as a request's process does under a supervisor of the app, and ends that process.
    # Returns the task, which looks its instance up once told to.
    defp leave_task!(token) do
      test_pid = self()
      server = start_server!()
      tasks = start_supervised!({Task.Supervisor, []})

      {:ok, task} =
        Agent.get(server, fn _state ->
          bind(conn(token))

          Task.Supervisor.start_child(tasks, fn ->
            receive do
              :go -> send(test_pid, {:found, result(&Instance.current!/0)})
            end
          end)
        end)

      GenServer.stop(server)

      task
    end

    defp result(fun) do
      fun.()
    rescue
      error in MisuseError -> error.message
    end

    setup do
      Store.refuse_unowned()

      :ok
    end

    test "has the instance of its request" do
      {instance, _relay} = lease!()
      {later, _relay} = lease!()
      task = leave_task!(instance.id)
      Store.put_shared(later)
      send(task, :go)

      assert_receive {:found, ^instance}
    end

    test "is refused once the lease has ended" do
      {instance, _relay} = lease!()
      {later, _relay} = lease!()
      task = leave_task!(instance.id)
      Store.end_lease(instance)
      Store.put_shared(later)
      send(task, :go)

      assert_receive {:found, message}
      assert message =~ "has ended"
    end

    test "is refused when its request was bound to none" do
      {later, _relay} = lease!()
      task = leave_task!(nil)
      Store.put_shared(later)
      send(task, :go)

      assert_receive {:found, message}
      assert message =~ "this request belongs to no test"
    end
  end
end
