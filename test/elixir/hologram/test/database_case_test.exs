defmodule Hologram.Test.DatabaseCaseTest do
  # The tests of the case run in test runs of their own, inside this module's tests.
  #
  # async: false - the store is one for the whole VM, and so is the ExUnit configuration.
  use Hologram.Test.BasicCase, async: false

  import ExUnit.CaptureLog
  import Hologram.Test.NestedRun

  alias Hologram.Auth
  alias Hologram.Auth.RoleGrant
  alias Hologram.DB
  alias Hologram.Job
  alias Hologram.MisuseError
  alias Hologram.Sync.FinalSeq
  alias Hologram.Test.DatabaseCase
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Job.Module1, as: JobModule1
  alias Hologram.Test.Fixtures.Role

  @moduletag :database

  @meeting_name __MODULE__.Meeting

  @outer_name __MODULE__.Outer

  @timeout_ms 10_000

  defmodule AsyncModule1 do
    use DatabaseCase, async: true, register: false

    alias Hologram.Test.DatabaseCaseTest

    test "sees its own rows only" do
      DatabaseCaseTest.write_among_others("1")
    end
  end

  defmodule AsyncModule2 do
    use DatabaseCase, async: true, register: false

    alias Hologram.Test.DatabaseCaseTest

    test "sees its own rows only" do
      DatabaseCaseTest.write_among_others("2")
    end
  end

  defmodule AsyncUnownedModule do
    use DatabaseCase, async: true, register: false

    alias Hologram.Test.DatabaseCaseTest

    test "reports what a process of no test gets" do
      DatabaseCaseTest.write("a")
      DatabaseCaseTest.tell_outer({:unowned, DatabaseCaseTest.read_in_unowned()})
    end
  end

  defmodule ClaimModule do
    use DatabaseCase, async: true, register: false

    alias Hologram.Test.DatabaseCaseTest

    test "has a process of no test use its database" do
      DatabaseCaseTest.write("a")

      assert claim_process(DatabaseCaseTest.Unowned) == :ok

      DatabaseCaseTest.tell_outer({:unowned, DatabaseCaseTest.read_in_unowned()})
    end
  end

  defmodule EmptyModule do
    use DatabaseCase, async: true, register: false

    alias Hologram.Test.DatabaseCaseTest

    for n <- 1..2 do
      test "starts with no rows, #{n}" do
        assert DatabaseCaseTest.counts() == [0, 0, 0, 0]

        DatabaseCaseTest.write_all()

        assert DatabaseCaseTest.counts() == [1, 1, 1, 1]
      end
    end
  end

  # An entity and a policy have an allow of their own.
  defmodule EntityModule do
    use DatabaseCase, async: true, register: false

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
    use DatabaseCase, async: true, register: false

    alias Hologram.DB
    alias Hologram.Test.DatabaseCaseTest

    test "fails" do
      DatabaseCaseTest.write_all()
      DatabaseCaseTest.tell_outer({:wrote, "fails"})

      flunk("on purpose")
    end

    test "crashes" do
      DatabaseCaseTest.write_all()
      DatabaseCaseTest.tell_outer({:wrote, "crashes"})

      Process.exit(self(), :kill)
    end

    test "crashes in a transaction" do
      DB.transaction(fn ->
        DatabaseCaseTest.write_all()
        DatabaseCaseTest.tell_outer({:wrote, "crashes in a transaction"})

        Process.exit(self(), :kill)
      end)
    end
  end

  defmodule ImportModule do
    use DatabaseCase, async: true, register: false

    test "imports Hologram.Test" do
      assert as_user("my_user_id", &Hologram.Auth.user_id/0) == "my_user_id"
    end
  end

  defmodule LeftoverModule do
    use DatabaseCase, async: true, register: false

    alias Hologram.Test.DatabaseCaseTest

    test "leaves a process" do
      DatabaseCaseTest.write("a")

      leftover =
        spawn(fn ->
          receive do
            :read -> DatabaseCaseTest.tell_outer({:read, DatabaseCaseTest.try_values()})
          end
        end)

      DatabaseCaseTest.tell_outer({:leftover, leftover})
    end
  end

  defmodule OnExitModule do
    use DatabaseCase, async: true, register: false

    alias Hologram.DB.Instance.Store
    alias Hologram.Test.DatabaseCaseTest

    test "reports what its on_exit block gets" do
      test_pid = self()

      on_exit(fn ->
        DatabaseCaseTest.tell_outer({:on_exit, DatabaseCaseTest.try_values()})

        instance = Store.owned(test_pid)
        ended? = Store.ended?(instance.id)
        DatabaseCaseTest.tell_outer({:ended?, ended?})
      end)
    end
  end

  defmodule ProcessesModule do
    use DatabaseCase, async: true, register: false

    alias Hologram.DB
    alias Hologram.Sync.FinalSeq
    alias Hologram.Test.DatabaseCaseTest
    alias Hologram.Test.Fixtures.Entity.Module2

    setup do
      DatabaseCaseTest.write("a")

      :ok
    end

    test "a task" do
      task = Task.async(&DatabaseCaseTest.values/0)

      assert Task.await(task) == ["a"]
    end

    test "a spawned process, the starter of which has ended" do
      test_pid = self()

      {_starter, ref} =
        spawn_monitor(fn ->
          child =
            spawn(fn ->
              receive do
                :read -> send(test_pid, {:values, DatabaseCaseTest.try_values()})
              end
            end)

          send(test_pid, {:child, child})
        end)

      assert_receive {:DOWN, ^ref, :process, _starter, :normal}, 5_000
      assert_received {:child, child}
      send(child, :read)

      assert_receive {:values, ["a"]}, 5_000
    end

    test "a process of the test supervisor" do
      agent = start_supervised!({Agent, fn -> nil end})

      assert Agent.get(agent, fn _state -> DatabaseCaseTest.values() end) == ["a"]
    end

    test "what a child writes" do
      task = Task.async(fn -> DatabaseCaseTest.write("b") end)
      Task.await(task)

      assert DatabaseCaseTest.values() == ["a", "b"]
    end

    test "a child reads every number as final" do
      read = fn -> {FinalSeq.current(), DB.read(Module2)} end
      task = Task.async(read)

      {final_seq, [_entity]} = in_child = Task.await(task)

      assert final_seq == FinalSeq.all_final()
      assert in_child == read.()
    end
  end

  defmodule RunJobsModule do
    use DatabaseCase, async: true, register: false

    alias Hologram.Job
    alias Hologram.Test.DatabaseCaseTest
    alias Hologram.Test.Fixtures.Job.Module3

    test "runs its jobs" do
      job = Job.create!(Module3, [outcome: :create_row], trust: true)

      assert run_jobs() == [{Module3, job.id, :done}]
      assert DatabaseCaseTest.values() == ["by job"]
    end
  end

  defmodule SetupAllModule do
    use DatabaseCase, async: true, register: false

    alias Hologram.Test.DatabaseCaseTest

    setup_all do
      DatabaseCaseTest.tell_outer({:setup_all, DatabaseCaseTest.try_values()})

      :ok
    end

    test "runs" do
      assert DatabaseCaseTest.values() == []
    end
  end

  defmodule SyncFailingModule do
    use DatabaseCase, async: false, register: false

    alias Hologram.Test.DatabaseCaseTest

    test "fails" do
      DatabaseCaseTest.write("a")
      DatabaseCaseTest.tell_outer({:unowned, DatabaseCaseTest.read_in_unowned()})

      flunk("on purpose")
    end

    test "crashes" do
      DatabaseCaseTest.write("a")
      DatabaseCaseTest.tell_outer({:unowned, DatabaseCaseTest.read_in_unowned()})

      Process.exit(self(), :kill)
    end
  end

  defmodule SyncSetupAllModule do
    use DatabaseCase, async: false, register: false

    alias Hologram.Test.DatabaseCaseTest

    setup_all do
      DatabaseCaseTest.tell_outer({:setup_all, DatabaseCaseTest.try_values()})

      :ok
    end

    test "runs" do
      assert DatabaseCaseTest.values() == []
    end
  end

  defmodule SyncUnownedModule do
    use DatabaseCase, async: false, register: false

    alias Hologram.Test.DatabaseCaseTest

    test "reports what a process of no test gets" do
      DatabaseCaseTest.write("a")
      DatabaseCaseTest.tell_outer({:unowned, DatabaseCaseTest.read_in_unowned()})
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
  @spec counts() :: list(non_neg_integer)
  def counts do
    for module <- [Module14, RoleGrant, Module2, JobModule1] do
      %{rows: [[count]]} =
        DB.sql!("SELECT count(*) FROM #{DB.schema_name()}.#{DB.table_name(module)}")

      count
    end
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

  test "imports Hologram.Test" do
    assert_pass([ImportModule])
  end

  # The modules are compiled from strings, as a nested module would inherit this module's aliases.
  test "brings in what use Hologram.DB does" do
    {{:module, module, _binary, _result}, _bindings} =
      Code.eval_string("""
      defmodule Hologram.Test.Fixtures.Test.DatabaseCase.DataSurface do
        use Hologram.Test.DatabaseCase, async: true, register: false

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
    defmodule Hologram.Test.Fixtures.Test.DatabaseCase.OwnAlias do
      use Hologram.Test.DatabaseCase, async: true, register: false

      alias Hologram.DB

      test "reads" do
        assert DB.read(Hologram.Test.Fixtures.Entity.Module2) == []
      end
    end
    """

    own_use = """
    defmodule Hologram.Test.Fixtures.Test.DatabaseCase.OwnUse do
      use Hologram.Test.DatabaseCase, async: true, register: false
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
    # The sandbox of the test that crashes in a transaction logs that its connection was lost.
    capture_log(fn -> assert %{failures: 3, total: 3} = run_tests([FailingModule]) end)

    assert_received {:wrote, "fails"}
    assert_received {:wrote, "crashes"}
    assert_received {:wrote, "crashes in a transaction"}

    assert_pass([EmptyModule])
  end

  test "has the processes of a test use its database" do
    assert_pass([ProcessesModule])
  end

  test "keeps the rows of tests that run at the same time apart" do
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
  end

  test "refuses a process of no test before, during and after an async test" do
    assert {:raised, "this process belongs to no test" <> _rest} = read_in_unowned()

    assert_pass([AsyncUnownedModule])

    assert_received {:unowned, {:raised, "this process belongs to no test" <> _rest}}
    assert {:raised, "this process belongs to no test" <> _rest} = read_in_unowned()
  end

  test "has a process of no test use the database of a test that isn't async, until it ends" do
    assert_pass([SyncUnownedModule])

    assert_received {:unowned, ["a"]}
    assert {:raised, "this process belongs to no test" <> _rest} = read_in_unowned()
  end

  test "has no process use the database of a test that isn't async once it failed or crashed" do
    # The sandbox of the test that crashes can log that its connection was lost.
    capture_log(fn -> assert %{failures: 2, total: 2} = run_tests([SyncFailingModule]) end)

    assert_received {:unowned, ["a"]}
    assert_received {:unowned, ["a"]}
    assert {:raised, "this process belongs to no test" <> _rest} = read_in_unowned()
  end

  test "has a process of no test use the database of the test that claims it, until it ends" do
    assert_pass([ClaimModule])

    assert_received {:unowned, ["a"]}
    assert {:raised, "this process belongs to no test" <> _rest} = read_in_unowned()
  end

  test "runs the jobs of a test with run_jobs/0" do
    assert_pass([RunJobsModule])
  end

  test "refuses a setup_all block" do
    assert_pass([SetupAllModule])
    assert_received {:setup_all, {:raised, "this process belongs to no test" <> _rest}}

    assert_pass([SyncSetupAllModule])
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
