defmodule Hologram.Test.E2ECaseTest do
  # The tests of the case run in test runs of their own, inside this module's tests.
  #
  # async: false - the store is one for the whole VM, and so is the ExUnit configuration.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Test.NestedRun

  alias Hologram.Auth
  alias Hologram.Auth.RoleGrant
  alias Hologram.DB
  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Request
  alias Hologram.Job
  alias Hologram.MisuseError
  alias Hologram.Test.Databases
  alias Hologram.Test.E2ECase
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Job.Module1, as: JobModule1
  alias Hologram.Test.Fixtures.Role
  alias Hologram.Test.RequestToken

  @moduletag :database

  @meeting_name __MODULE__.Meeting

  @outer_name __MODULE__.Outer

  @timeout_ms 10_000

  @unbound_msg "this request belongs to no test, so it has no database to use. In an async test only the Chrome browsers that `use Wallaby.Feature` starts use the test's database, with `use Hologram.Test.E2ECase` before it. A test that uses any other browser or client needs async: false. A test that calls the app's endpoint itself, like a controller test, needs Hologram.Test.DatabaseCase."

  defmodule AsyncModule1 do
    use E2ECase, async: true, register: false

    alias Hologram.Test.E2ECaseTest

    test "sees its own rows only" do
      E2ECaseTest.write_among_others("1")
    end
  end

  defmodule AsyncModule2 do
    use E2ECase, async: true, register: false

    alias Hologram.Test.E2ECaseTest

    test "sees its own rows only" do
      E2ECaseTest.write_among_others("2")
    end
  end

  defmodule AsyncUnownedModule do
    use E2ECase, async: true, register: false

    alias Hologram.Test.E2ECaseTest

    test "reports what a process of no test gets" do
      E2ECaseTest.write("a")
      E2ECaseTest.tell_outer({:unowned, E2ECaseTest.read_in_unowned()})
    end
  end

  defmodule AsyncUnmarkedModule do
    use E2ECase, async: true, register: false

    alias Hologram.Test.E2ECaseTest

    test "reports what a request without the test's marker gets" do
      E2ECaseTest.write("a")
      E2ECaseTest.tell_outer({:unmarked, E2ECaseTest.read_in_request("Mozilla/5.0")})
    end
  end

  defmodule ClaimModule do
    use E2ECase, async: true, register: false

    alias Hologram.Test.E2ECaseTest

    test "has a process of no test use its database" do
      E2ECaseTest.write("a")

      assert claim_process(E2ECaseTest.Unowned) == :ok

      E2ECaseTest.tell_outer({:unowned, E2ECaseTest.read_in_unowned()})
    end
  end

  # A module's tests run one after another, so the second one can have the database of the first.
  defmodule EmptyModule do
    use E2ECase, async: true, register: false

    alias Hologram.DB.Instance
    alias Hologram.Test.E2ECaseTest

    for n <- 1..2 do
      test "starts with no rows, #{n}" do
        E2ECaseTest.tell_outer({:empty, Instance.current!().database})

        assert E2ECaseTest.counts() == [0, 0, 0, 0]

        E2ECaseTest.write_all()

        assert E2ECaseTest.counts() == [1, 1, 1, 1]
      end
    end
  end

  # An entity and a policy have an allow of their own.
  defmodule EntityModule do
    use E2ECase, async: true, register: false

    defmodule Policy do
      use Hologram.Policy

      allow :read
    end

    defmodule Entity do
      use Hologram.Entity

      attribute :title, :string

      policy Policy

      allow :create
    end

    test "defines an entity and a policy" do
      ops = Enum.map(Entity.__policies__(), &elem(&1, 0))

      assert Enum.sort(ops) == [:create, :read]
    end
  end

  defmodule FailingModule do
    use E2ECase, async: true, register: false

    alias Hologram.DB.Instance
    alias Hologram.Test.E2ECaseTest

    test "fails" do
      E2ECaseTest.write_all()
      E2ECaseTest.tell_outer({:wrote, "fails", Instance.current!().database})

      flunk("on purpose")
    end

    test "crashes" do
      E2ECaseTest.write_all()
      E2ECaseTest.tell_outer({:wrote, "crashes", Instance.current!().database})

      Process.exit(self(), :kill)
    end
  end

  defmodule JobModule do
    use E2ECase, async: true, register: false

    alias Hologram.Job
    alias Hologram.Test.E2ECaseTest
    alias Hologram.Test.Fixtures.Job.Module3

    test "has its jobs run by a worker" do
      Job.create!(Module3, [outcome: :create_row], trust: true)

      E2ECaseTest.await_values(["by job"])
    end
  end

  defmodule OnExitModule do
    use E2ECase, async: true, register: false

    alias Hologram.DB.Instance.Store
    alias Hologram.Test.E2ECaseTest

    test "reports what its on_exit block gets" do
      test_pid = self()

      on_exit(fn ->
        E2ECaseTest.tell_outer({:on_exit, E2ECaseTest.try_values()})

        instance = Store.owned(test_pid)
        ended? = Store.ended?(instance.id)
        E2ECaseTest.tell_outer({:ended?, ended?})
      end)
    end
  end

  defmodule LeftoverModule do
    use E2ECase, async: true, register: false

    alias Hologram.Test.E2ECaseTest

    test "leaves a process" do
      E2ECaseTest.write("a")

      leftover =
        spawn(fn ->
          receive do
            :read -> E2ECaseTest.tell_outer({:read, E2ECaseTest.try_values()})
          end
        end)

      E2ECaseTest.tell_outer({:leftover, leftover})
    end
  end

  defmodule ProcessesModule do
    use E2ECase, async: true, register: false

    alias Hologram.Test.E2ECaseTest

    setup do
      E2ECaseTest.write("a")

      :ok
    end

    test "a task" do
      task = Task.async(&E2ECaseTest.values/0)

      assert Task.await(task) == ["a"]
    end

    test "a process of the test supervisor" do
      agent = start_supervised!({Agent, fn -> nil end})

      assert Agent.get(agent, fn _state -> E2ECaseTest.values() end) == ["a"]
    end

    test "a request with the test's user agent, in a process of no test" do
      user_agent = E2ECaseTest.marked("Mozilla/5.0")

      assert E2ECaseTest.read_in_request(user_agent) == ["a"]
    end
  end

  defmodule SetupAllModule do
    use E2ECase, async: true, register: false

    alias Hologram.Test.E2ECaseTest

    setup_all do
      E2ECaseTest.tell_outer({:setup_all, E2ECaseTest.try_values()})

      :ok
    end

    test "runs" do
      assert E2ECaseTest.values() == []
    end
  end

  defmodule SyncFailingModule do
    use E2ECase, async: false, register: false

    alias Hologram.Test.E2ECaseTest

    test "fails" do
      E2ECaseTest.write("a")
      E2ECaseTest.tell_outer({:unowned, E2ECaseTest.read_in_unowned()})

      flunk("on purpose")
    end

    test "crashes" do
      E2ECaseTest.write("a")
      E2ECaseTest.tell_outer({:unowned, E2ECaseTest.read_in_unowned()})

      Process.exit(self(), :kill)
    end
  end

  defmodule SyncUnmarkedModule do
    use E2ECase, async: false, register: false

    alias Hologram.Test.E2ECaseTest

    test "reports what a request without the test's marker gets" do
      E2ECaseTest.write("a")
      E2ECaseTest.tell_outer({:unmarked, E2ECaseTest.read_in_request("Mozilla/5.0")})
    end
  end

  defmodule SyncUnownedModule do
    use E2ECase, async: false, register: false

    alias Hologram.Test.E2ECaseTest

    test "reports what a process of no test gets" do
      E2ECaseTest.write("a")
      E2ECaseTest.tell_outer({:unowned, E2ECaseTest.read_in_unowned()})
    end
  end

  # What stands for `use Wallaby.Feature` here: a setup of its own after the case's, which creates the
  # sessions with the context's function.
  defmodule BrowserModule do
    use E2ECase, async: true, register: false

    alias Hologram.Test.E2ECaseTest

    setup context do
      capabilities = %{chromeOptions: %{args: ["--user-agent=Mozilla/5.0/BeamMetadata (abc==)"]}}

      {:ok, %{chromeOptions: %{args: ["--user-agent=" <> user_agent]}}} =
        context.create_session_fn.("http://localhost:9515/", capabilities)

      [user_agent: user_agent]
    end

    @tag create_session_fn: &E2ECaseTest.answer_capabilities/2
    test "has its browser use its database", %{user_agent: user_agent} do
      E2ECaseTest.write("a")

      assert user_agent == E2ECaseTest.marked("Mozilla/5.0/BeamMetadata (abc==)")
      assert E2ECaseTest.read_in_request(user_agent) == ["a"]
    end
  end

  # What the function calls can't be told by calling it, as no ChromeDriver runs here.
  defmodule BrowserDefaultModule do
    use E2ECase, async: true, register: false

    test "has Wallaby's own function create its sessions", %{create_session_fn: create_session_fn} do
      {:env, env} = Function.info(create_session_fn, :env)

      assert (&Wallaby.WebdriverClient.create_session/2) in env
    end
  end

  setup_all do
    start_databases!()
  end

  setup do
    Process.register(self(), @outer_name)

    start_supervised!(%{
      id: :unowned,
      start: {Agent, :start_link, [fn -> nil end, [name: unowned()]]}
    })

    :ok
  end

  @doc false
  @spec answer_capabilities(String.t(), map) :: {:ok, map}
  def answer_capabilities(_base_url, capabilities), do: {:ok, capabilities}

  @doc false
  @spec await_values(list(String.t()), integer) :: :ok
  def await_values(expected, deadline \\ System.monotonic_time(:millisecond) + @timeout_ms) do
    cond do
      values() == expected ->
        :ok

      System.monotonic_time(:millisecond) > deadline ->
        flunk("expected #{inspect(expected)}, got #{inspect(values())}")

      true ->
        Process.sleep(10)
        await_values(expected, deadline)
    end
  end

  @doc false
  @spec counts() :: list(non_neg_integer)
  def counts do
    for module <- [Module14, RoleGrant, Module2, JobModule1] do
      %{rows: [[count]]} =
        DB.sql!("SELECT count(*) FROM #{DB.schema_name()}.#{DB.table_name(module)}")

      count
    end
  end

  # The given user agent with the marker of the calling test.
  @doc false
  @spec marked(String.t()) :: String.t()
  def marked(user_agent), do: RequestToken.put(user_agent, Instance.current!().id)

  # As a process that answers a request with the given user agent.
  @doc false
  @spec read_in_request(String.t()) :: list(String.t()) | {:raised, String.t()}
  def read_in_request(user_agent) do
    conn =
      :get
      |> Plug.Test.conn("/")
      |> Plug.Conn.put_req_header("user-agent", user_agent)

    Agent.get(unowned(), fn _state ->
      {:ok, _conn} = Request.bind(conn)

      try_values()
    end)
  end

  @doc false
  @spec read_in_unowned() :: list(String.t()) | {:raised, String.t()}
  def read_in_unowned, do: Agent.get(unowned(), fn _state -> try_values() end)

  @doc false
  @spec tell_outer(any) :: any
  def tell_outer(message), do: send(@outer_name, message)

  @doc false
  @spec try_values() :: list(String.t()) | {:raised, String.t()}
  def try_values do
    values()
  rescue
    error in MisuseError -> {:raised, error.message}
  end

  @doc false
  @spec values() :: list(String.t())
  def values do
    Module2
    |> DB.read()
    |> Enum.map(& &1.c)
    |> Enum.sort()
  end

  @doc false
  @spec write(String.t()) :: struct
  def write(value) do
    %{c: value}
    |> Module2.new()
    |> DB.create!()
  end

  # A user, a grant, an entity and a job.
  @doc false
  @spec write_all() :: any
  def write_all do
    user =
      [email: "user@example.com"]
      |> Module14.new()
      |> DB.create!()

    Auth.grant_role(user, Role.Module1)
    write("a")
    Job.create!(JobModule1, [], trust: true)
  end

  # Writes a row, and reads once the other module's test has written too.
  @doc false
  @spec write_among_others(String.t()) :: any
  def write_among_others(value) do
    write(value)
    tell_outer({:instance, Instance.current!()})
    send(@meeting_name, {:written, self()})

    receive do
      :go -> :ok
    after
      @timeout_ms -> flunk("the other test hasn't written")
    end

    assert values() == [value]
  end

  # The name of a process that belongs to no test.
  defp unowned, do: __MODULE__.Unowned

  # The modules are compiled from strings, as a nested module would inherit this module's aliases.
  test "brings in what use Hologram.DB does" do
    {{:module, module, _binary, _result}, _bindings} =
      Code.eval_string("""
      defmodule Hologram.Test.Fixtures.Test.E2ECase.DataSurface do
        use Hologram.Test.E2ECase, async: true, register: false

        test "uses the data layer" do
          for value <- ["b", "a", "c"] do
            Hologram.Test.Fixtures.Entity.Module2.new()
            |> put_attribute(:c, value)
            |> trust()
            |> DB.create!()
          end

          entities =
            Hologram.Test.Fixtures.Entity.Module2
            |> filter(c in ["a", "b"])
            |> sort(c)
            |> DB.read()

          assert Enum.map(entities, & &1.c) == ["a", "b"]
        end

        test "names the aliased modules" do
          assert {DB, Entity, Job} == {Hologram.DB, Hologram.Entity, Hologram.Job}
        end
      end
      """)

    assert_pass([module])
  end

  test "compiles without warnings next to a module's own alias or use of Hologram.DB" do
    own_alias = """
    defmodule Hologram.Test.Fixtures.Test.E2ECase.OwnAlias do
      use Hologram.Test.E2ECase, async: true, register: false

      alias Hologram.DB

      test "reads" do
        assert DB.read(Hologram.Test.Fixtures.Entity.Module2) == []
      end
    end
    """

    own_use = """
    defmodule Hologram.Test.Fixtures.Test.E2ECase.OwnUse do
      use Hologram.Test.E2ECase, async: true, register: false
      use Hologram.DB

      test "reads" do
        assert DB.read(Hologram.Test.Fixtures.Entity.Module2) == []
      end
    end
    """

    for code <- [own_alias, own_use] do
      assert {_result, []} = Code.with_diagnostics(fn -> Code.eval_string(code) end)
    end
  end

  test "leaves allow to the entities and policies a test module defines" do
    assert_pass([EntityModule])
  end

  test "gives each test an empty database" do
    assert_pass([EmptyModule])
  end

  test "leaves nothing of a test that fails or crashes" do
    assert %{failures: 2, total: 2} = run_tests([FailingModule])

    assert_received {:wrote, "fails", failed_database}
    assert_received {:wrote, "crashes", crashed_database}

    # The database made ready last is the next one leased.
    wait_until(fn -> :sys.get_state(Databases).leases == %{} end, @timeout_ms)

    assert_pass([EmptyModule])

    assert_received {:empty, database}
    assert database in [failed_database, crashed_database]
  end

  test "has the processes and the requests of a test use its database" do
    assert_pass([ProcessesModule])
  end

  test "has the browsers of a test use its database" do
    assert_pass([BrowserModule])
  end

  test "has Wallaby's own function create the browser sessions of a test that names none" do
    assert_pass([BrowserDefaultModule])
  end

  test "has the jobs of a test run by a worker" do
    assert_pass([JobModule])
  end

  test "gives tests that run at the same time a database each" do
    meeting =
      spawn_link(fn ->
        pids =
          for _n <- 1..2 do
            receive do
              {:written, pid} -> pid
            end
          end

        Enum.each(pids, &send(&1, :go))
      end)

    Process.register(meeting, @meeting_name)

    assert_pass([AsyncModule1, AsyncModule2])

    assert_received {:instance, %Instance{mode: :own, database: database_1}}
    assert_received {:instance, %Instance{mode: :own, database: database_2}}
    assert database_1 != database_2
  end

  test "has a process of no test use the database of the test that claims it, until it ends" do
    assert_pass([ClaimModule])

    assert_received {:unowned, ["a"]}
    assert {:raised, "this process belongs to no test" <> _rest} = read_in_unowned()
  end

  test "refuses a process of no test before, during and after an async test" do
    assert {:raised, "this process belongs to no test" <> _rest} = read_in_unowned()

    assert_pass([AsyncUnownedModule])

    assert_received {:unowned, {:raised, "this process belongs to no test" <> _rest}}
    assert {:raised, "this process belongs to no test" <> _rest} = read_in_unowned()
  end

  test "refuses a request without the test's marker in an async test" do
    assert_pass([AsyncUnmarkedModule])

    assert_received {:unmarked, {:raised, @unbound_msg}}
  end

  test "has a request without the test's marker use the database of a test that isn't async" do
    assert_pass([SyncUnmarkedModule])

    assert_received {:unmarked, ["a"]}
  end

  test "has a process of no test use the database of a test that isn't async, until it ends" do
    assert_pass([SyncUnownedModule])

    assert_received {:unowned, ["a"]}
    assert {:raised, "this process belongs to no test" <> _rest} = read_in_unowned()
  end

  test "has no process use the database of a test that isn't async once it failed or crashed" do
    assert %{failures: 2, total: 2} = run_tests([SyncFailingModule])

    assert_received {:unowned, ["a"]}
    assert_received {:unowned, ["a"]}
    assert {:raised, "this process belongs to no test" <> _rest} = read_in_unowned()
  end

  test "refuses a setup_all block" do
    assert_pass([SetupAllModule])

    assert_received {:setup_all, {:raised, "this process belongs to no test" <> _rest}}
  end

  test "refuses an on_exit block of an async test, whose lease hasn't ended yet" do
    assert_pass([OnExitModule])

    assert_received {:on_exit, {:raised, "this process belongs to no test" <> _rest}}
    assert_received {:ended?, false}
  end

  test "refuses a process left from a test" do
    assert_pass([LeftoverModule])

    assert_received {:leftover, leftover}
    send(leftover, :read)

    assert_receive {:read, {:raised, "the test this process was started for" <> _rest}},
                   @timeout_ms
  end
end
