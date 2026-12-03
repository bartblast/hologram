defmodule Hologram.Sync.SessionsTest do
  # async: false - each test starts the session registry under its fixed name, shared by the whole
  # node.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Sync.Sessions

  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.MisuseError

  @user_id "02y1zRviSAYGVwSyzxs4q7"

  setup do
    wait_for_process_cleanup(registry())
    start_supervised!(Hologram.Sync.Sessions)

    :ok
  end

  # Registers a process of its own, which stays until the test ends.
  defp start_session(user_id) do
    test_pid = self()

    pid =
      spawn_link(fn ->
        register(user_id)
        send(test_pid, :registered)

        receive do
          :stop -> :ok
        end
      end)

    assert_receive :registered

    pid
  end

  describe "cut_all/1" do
    test "cuts every session on the node with the reason given" do
      first = start_session(@user_id)
      second = start_session(nil)

      assert cut_all(:why) == :ok

      assert {:messages, [{:cut, :why}]} = Process.info(first, :messages)
      assert {:messages, [{:cut, :why}]} = Process.info(second, :messages)
    end

    test "cuts nothing on a node with no sessions" do
      assert cut_all(:why) == :ok
    end
  end

  describe "list/0" do
    test "lists nothing on a node with no sessions" do
      assert list() == []
    end

    test "lists every session with the user it serves, several of one user included" do
      first = start_session(@user_id)
      second = start_session(@user_id)
      anonymous = start_session(nil)

      assert Enum.sort(list()) ==
               Enum.sort([
                 {first, @user_id, nil},
                 {second, @user_id, nil},
                 {anonymous, nil, nil}
               ])
    end

    test "lists a user id in another spelling as an anonymous user" do
      session = start_session(Hologram.Entity.id_to_uuid(@user_id))

      assert list() == [{session, nil, nil}]
    end

    test "leaves out a session that stopped" do
      session = start_session(@user_id)
      ref = Process.monitor(session)

      send(session, :stop)
      assert_receive {:DOWN, ^ref, :process, ^session, _reason}

      wait_until(fn -> list() == [] end)
    end
  end

  describe "another instance" do
    setup do
      start_supervised!(Store)
      instance = Instance.new("my_db")
      start_supervised!({Hologram.Sync.Sessions, name: instance.sessions})

      %{instance: instance}
    end

    defp start_session_of(instance) do
      test_pid = self()

      pid =
        spawn_link(fn ->
          Instance.put_current(instance)
          register(@user_id)
          send(test_pid, :registered)

          receive do
            :stop -> :ok
          end
        end)

      assert_receive :registered

      pid
    end

    test "lists its own sessions only, and is in no other's list", %{instance: instance} do
      of_default = start_session(nil)
      of_instance = start_session_of(instance)

      assert list() == [{of_default, nil, nil}]

      Instance.put_current(instance)

      assert list() == [{of_instance, @user_id, nil}]
    end

    test "cuts its own sessions only", %{instance: instance} do
      of_default = start_session(nil)
      of_instance = start_session_of(instance)
      Instance.put_current(instance)

      assert cut_all(:why) == :ok

      assert {:messages, [{:cut, :why}]} = Process.info(of_instance, :messages)
      assert {:messages, []} = Process.info(of_default, :messages)
    end

    test "raises in a process of no test while such processes are refused" do
      Store.refuse_unowned()

      assert_raise MisuseError, ~r/belongs to no test/, fn -> list() end
    end
  end

  describe "register/2" do
    test "adds the calling process" do
      assert register(@user_id) == :ok
      assert list() == [{self(), @user_id, nil}]
    end

    test "adds the calling process with what its tab's values are read from" do
      reads = {"abc123", %{MyTrip => [{[:place], MyPlace, [:city]}]}}

      assert register(@user_id, reads) == :ok
      assert list() == [{self(), @user_id, reads}]
    end

    test "refuses a second registration of the same process" do
      register(@user_id)

      assert_raise MatchError, fn -> register(@user_id) end
    end
  end
end
