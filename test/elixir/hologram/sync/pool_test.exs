defmodule Hologram.Sync.PoolTest do
  use Hologram.Test.BasicCase, async: false

  alias Hologram.DB
  alias Hologram.DB.Config
  alias Hologram.DB.Connection
  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.DB.Protocol
  alias Hologram.MisuseError
  alias Hologram.Sync.Gate
  alias Hologram.Sync.Pool

  defp application_name do
    {:ok, %Postgrex.Result{rows: [[name]]}} =
      Connection.query("SELECT current_setting('application_name')")

    name
  end

  describe "child_spec/1" do
    test "starts a pool of the configured size under the pool's name" do
      put_app_env(:sync, pool_size: 2)

      spec = Pool.child_spec()

      assert spec.id == Pool.name()

      assert %{
               start:
                 {DBConnection.ConnectionPool, :start_link,
                  [{Protocol, %DBConnection.SensitiveData{data: opts}}]}
             } = spec

      assert opts[:name] == Pool.name()
      assert opts[:pool_size] == 2
    end

    test "checks the published final limit on each connection it opens" do
      %{start: {_module, _function, [{Protocol, %DBConnection.SensitiveData{data: opts}}]}} =
        Pool.child_spec()

      assert opts[:after_connect] == {DB, :apply_session_settings, [Instance.default()]}
    end

    test "starts none for any instance but the default one" do
      put_app_env(:sync, pool_size: 2)

      assert Pool.child_spec(instance: Instance.new("my_db")) == nil
    end
  end

  describe "run/1" do
    # Opens connections of its own, so it needs a database server.
    @tag :database
    test "runs the function on the pool when it is started, telling the database who it is" do
      put_app_env(:sync, pool_size: 1)
      start_supervised!(Pool.child_spec())

      assert Pool.run(&application_name/0) == "hologram_sync"
    end

    test "runs the function as it is when no pool is started" do
      assert Pool.run(fn -> :ran end) == :ran
    end
  end

  describe "run/1, under another instance" do
    # Opens connections of its own, so it needs a database server.
    @tag :database
    test "passes over the default instance's pool, and runs on the instance's own pool" do
      put_app_env(:sync, pool_size: 1)
      start_supervised!(Pool.child_spec())
      start_supervised!(Store)
      instance = Instance.new("my_db")

      [name: instance.pool, parameters: [application_name: "my_instance"], pool_size: 1]
      |> Config.connection_opts()
      |> Protocol.child_spec()
      |> Supervisor.child_spec(id: :instance_pool)
      |> start_supervised!()

      Instance.put_current(instance)

      assert Pool.run(&application_name/0) == "my_instance"
    end

    test "raises in a process of no test while such processes are refused" do
      start_supervised!(Store)
      Store.refuse_unowned()

      assert_raise MisuseError, ~r/belongs to no test/, fn -> Pool.name() end
    end
  end

  describe "size/0" do
    test "answers the configured size" do
      put_app_env(:sync, pool_size: 3)

      assert Pool.size() == 3
    end

    # Each catch-up the gate lets in has a connection of its own.
    test "answers how many catch-ups run at once when none is configured" do
      # Registers the restore of the config as it was.
      put_app_env(:sync, [])
      Application.delete_env(:hologram, :sync)

      assert Pool.size() == Gate.catchups_at_once()
      assert Pool.size() == 4
    end

    test "raises for 0" do
      put_app_env(:sync, pool_size: 0)

      assert_error ArgumentError,
                   "config :hologram, :sync, pool_size: expects a positive integer, got: 0",
                   fn -> Pool.size() end
    end

    test "raises for a negative integer" do
      put_app_env(:sync, pool_size: -1)

      assert_error ArgumentError,
                   "config :hologram, :sync, pool_size: expects a positive integer, got: -1",
                   fn -> Pool.size() end
    end

    test "raises for anything but an integer" do
      put_app_env(:sync, pool_size: 1.5)

      assert_error ArgumentError,
                   "config :hologram, :sync, pool_size: expects a positive integer, got: 1.5",
                   fn -> Pool.size() end
    end
  end

  describe "Hologram.Sync.Supervisor" do
    # The sessions read through it, so they go when it is replaced.
    test "starts the pool before the gate and the sessions" do
      put_app_env(:sync, pool_size: 2)

      {:ok, {_flags, children}} = Hologram.Sync.Supervisor.init([])
      ids = Enum.map(children, & &1.id)

      assert Enum.find_index(ids, &(&1 == Pool.name())) < Enum.find_index(ids, &(&1 == Gate))
    end
  end
end
