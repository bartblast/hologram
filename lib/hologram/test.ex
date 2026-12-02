defmodule Hologram.Test do
  alias Hologram.Auth
  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.DB.SchemaReconciler
  alias Hologram.Job.Runner
  alias Hologram.MisuseError
  alias Hologram.Sync.Dispatcher
  alias Hologram.Test.DatabaseBootstrap
  alias Hologram.Test.Databases
  alias Hologram.Test.RequestToken

  # How many jobs of a type one look reads.
  @job_batch_size 1_000

  @doc """
  Runs the rest of the calling process as the given user and returns that user unchanged,
  which makes it usable directly in a setup block:

      setup do
        {:ok, user: as_user(create_user())}
      end

  Takes the user entity, a bare user id, or nil to run as a signed-out visitor from this
  point on, whom the rules judge as an anonymous session. A test that sets no actor at all runs as
  trusted server code, past every rule.

  The session lives in the test process, so a controller test of an app's own route runs under it,
  while in production that route has no session and reads and writes past the rules. Don't rely on
  such a test to show that a rule protects the route.

  Like the processes a request starts, the processes the test process starts from then on, the tasks
  a `Task.Supervisor` starts for it and the processes it starts on another node are refused at their
  first judged call unless they carry the user with `Hologram.Auth.as_current_user/1` or claim
  trust. A process `start_supervised` starts is refused when this call came before the test's first
  `start_supervised`, which starts the supervisor the test's processes run under. Called in
  `setup_all`, it reaches only that block's own process: the tests run with no user, as trusted
  server code, and only what the block starts is refused.

  Raises Hologram.MisuseError when given a user struct whose id is nil - the test would run as a
  signed-out visitor instead of the user it names, and could pass without exercising what it was
  written for.
  """
  @spec as_user(struct | Hologram.Server.identity_id() | nil) ::
          struct | Hologram.Server.identity_id() | nil
  def as_user(user_or_id) do
    user_or_id
    |> actor_user_id()
    |> Auth.Context.put_actor()

    user_or_id
  end

  @doc """
  Runs the given function as the given user and returns its result, restoring the previous
  actor afterwards - the form for scenes with several actors:

      as_user(author, fn -> DB.create(post) end)

  That write is evaluated as the user's :create - every write under an acting user is
  evaluated against the verb's own rules, an update's by the fields it changes. A read inside
  the block is filtered by the user's :read policies the same way.

  Takes the user entity, a bare user id, or nil to run the function as a signed-out visitor,
  whom the rules judge as an anonymous session.

  Raises Hologram.MisuseError when given a user struct whose id is nil, as its single-argument
  counterpart does.
  """
  @spec as_user(struct | Hologram.Server.identity_id() | nil, (-> any)) :: any
  def as_user(user_or_id, fun) do
    user_id = actor_user_id(user_or_id)

    Auth.Context.with_actor(user_id, fun)
  end

  @doc """
  Claims a process the test didn't start. Until the test ends, the process uses the test's data, and no
  other test can claim it.

      setup do
        claim_process(MyApp.Cache)
      end

  It's like `allow` of Ecto's sandbox. Takes the process's pid or the name it's registered by. The
  processes it starts use the test's data as well. In a test that isn't async a process that belongs to
  no test uses its data without being claimed.

  Raises Hologram.MisuseError when the process is claimed by another running test or belongs to it, when
  the process has another database for good, as those of Hologram's own that read data, when no process
  of this node runs by the pid or the name, and anywhere but in a test of `Hologram.Test.DatabaseCase` or
  `Hologram.Test.E2ECase` and its processes.
  """
  @spec claim_process(pid | GenServer.name()) :: :ok
  def claim_process(pid_or_name) do
    instance = test_instance!("claim_process/1")
    pid = local_pid!(pid_or_name)

    if taken?(pid, instance), do: raise_taken(pid_or_name)

    case Store.claim(pid, instance) do
      :ok -> verify_claimed!(pid, pid_or_name, instance)
      {:error, :taken} -> raise_taken(pid_or_name)
      # The test ended meanwhile, so now the calling process is told.
      {:error, :ended} -> claim_process(pid_or_name)
    end
  end

  @doc """
  Runs the queued jobs that are due, in a test that uses `Hologram.Test.DatabaseCase`, where no worker
  runs them:

      test "notifies the members" do
        Job.create!(NotifyMembers, project_id: project.id)

        assert [{NotifyMembers, _id, :done}] = run_jobs()

        # ...
      end

  The jobs run one after another in the calling process, the longest due first, each as whoever
  enqueued it. The jobs they enqueue run as well, until none is due. Time limits don't apply, and a
  job that always enqueues another one makes the call run forever.

  Returns the runs in order, each as `{job_type, id, :done}` or `{job_type, id, :failed}`. A job that
  failed keeps the error on its row and, while it has attempts left, stays queued for its retry time,
  as in production. The same call doesn't run it again. Cancelling a job while it runs here doesn't
  stop it: its row ends cancelled, and the answer is still what its run did.

  Raises Hologram.MisuseError anywhere but in a test of `Hologram.Test.DatabaseCase` and its processes,
  and inside a transaction.
  """
  @spec run_jobs() :: list({module, Hologram.Entity.id(), :done | :failed})
  def run_jobs do
    instance = Instance.current!()

    if instance.mode != :sandbox do
      raise MisuseError,
        message:
          "run_jobs/0 works only in a test that uses Hologram.Test.DatabaseCase. Elsewhere the worker runs the jobs by itself once they are committed."
    end

    if Connection.in_transaction?() do
      raise MisuseError,
        message:
          "run_jobs/0 can't be called inside a transaction, since jobs run once the transaction that enqueued them has committed. Call it after the transaction."
    end

    # As a worker, which has no session: what the run itself writes is then recorded as nobody's.
    Auth.Context.without_session(fn -> run_due_jobs(instance, []) end)
  end

  @doc """
  Starts Hologram for tests that use the data layer or Hologram pages.

  Runs the Hologram compiler, restarts the application with the full supervisor
  tree, and converges the database schema to the app's model. Call this in your
  `test_helper.exs`, after `ExUnit.start()`.

      # test_helper.exs
      ExUnit.start()
      Hologram.Test.setup()

  When the app declares entities, every test run gets a fresh database of its own, named after
  the configured test database with a suffix of the run's own, so two runs against one server
  never touch each other's tables, and the configured database itself is never created or
  written to. The configured role must be allowed to create databases. Each run drops the
  databases earlier runs left behind that nothing is connected to anymore.

  A test that uses the data layer then needs `Hologram.Test.DatabaseCase`, or
  `Hologram.Test.E2ECase` when it drives the app from its UI. From this call on, a process that belongs
  to no test gets Hologram.MisuseError when it uses the data layer, unless a test of these cases that
  isn't async runs, whose database it uses then, or a test has claimed it with `claim_process/1`.
  """
  @spec setup() :: :ok
  def setup do
    System.put_env("HOLOGRAM_START", "1")

    # credo:disable-for-next-line Credo.Check.Design.AliasUsage
    Mix.Tasks.Compile.Hologram.run(force?: true)

    Application.stop(:hologram)

    # While the app is stopped, so no pool is connected when the config is pointed at the run's
    # database, and the start connects there.
    DatabaseBootstrap.run_once!()

    {:ok, _started} = Application.ensure_all_started(:hologram)

    converge_schema()

    Databases.start_under!(Hologram.Supervisor)
  end

  @doc """
  Returns the given user agent with a marker of the test at its end. Requests with that user agent use
  the test's database:

      user_agent("Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36")

  For a browser the test starts itself, or any other client of the app. A browser needs the whole user
  agent it would send otherwise, as the one given replaces it. Once the test has ended, requests with
  the marker get a 503 response.

  Raises Hologram.MisuseError anywhere but in a test of `Hologram.Test.DatabaseCase` or
  `Hologram.Test.E2ECase` and its processes.
  """
  @spec user_agent(String.t()) :: String.t()
  def user_agent(base) do
    instance = test_instance!("user_agent/1")

    RequestToken.put(base, instance.id)
  end

  # A bare nil asks for a signed-out visitor deliberately, but a user struct carrying a nil id asks
  # for one by accident, and the outcome is silent: the test would exercise neither the policy nor
  # the gate it was written for.
  defp actor_user_id(%{__struct__: module, id: nil}) do
    raise MisuseError,
      message:
        "cannot act as #{inspect(module)} with a nil id - it would run as a signed-out visitor instead of that user, so an authorization test would pass for the wrong reason"
  end

  defp actor_user_id(%{id: id}), do: id

  defp actor_user_id(id), do: id

  # The app started before the schema was built, so the dispatcher's first round found no log to
  # read, and the round after would wait for the poll. A session starts only once a round has read
  # the log, so the first clients of a run would wait as long.
  defp wake_dispatcher do
    for {Dispatcher, pid, _type, _modules} <- Supervisor.which_children(Hologram.Sync.Supervisor),
        is_pid(pid) do
      Dispatcher.wake(pid)
    end

    :ok
  end

  # The queued jobs that are due and not among the given runs, the longest due first. Each type's are
  # its longest due ones, so the batch is the longest due of all.
  defp due_jobs(runs) do
    Runner.job_types()
    |> Enum.flat_map(fn job_type ->
      skip_ids = for {^job_type, id, _status} <- runs, into: MapSet.new(), do: id

      Runner.queued(job_type, skip_ids, @job_batch_size)
    end)
    |> Enum.sort_by(& &1.scheduled_at, DateTime)
    |> Enum.take(@job_batch_size)
  end

  defp local_pid!(pid_or_name) do
    pid = GenServer.whereis(pid_or_name)

    if is_pid(pid) and node(pid) == node() and Process.alive?(pid) do
      pid
    else
      raise MisuseError,
        message: "no process of this node runs by #{inspect(pid_or_name)}, so it can't be claimed"
    end
  end

  defp raise_taken(pid_or_name) do
    raise MisuseError,
      message:
        "the process #{inspect(pid_or_name)} is claimed by another running test or belongs to it. Tests that claim one process can't run at the same time, so they need async: false."
  end

  # In rounds, each running what is due as it starts, since a job a run enqueues is due after all of
  # them. Takes the runs so far, the last one first. A job runs once, so one whose retry comes due
  # while the others run isn't run again.
  defp run_due_jobs(instance, runs) do
    case due_jobs(runs) do
      [] -> Enum.reverse(runs)
      jobs -> run_due_jobs(instance, Enum.reduce(jobs, runs, &run_job(&1, instance, &2)))
    end
  end

  # A job that is taken was run, rescheduled, cancelled or deleted since the look, by a job before it
  # or by another process of the test, so no look lists it until it's due again.
  defp run_job(%job_type{id: id}, instance, runs) do
    case Runner.process(job_type, id, instance.run_lock) do
      :taken -> runs
      status when status in [:done, :failed] -> [{job_type, id, status} | runs]
    end
  end

  # Whether another running test has the process. Of the claims, the store knows itself.
  defp taken?(pid, %Instance{id: id}) do
    case Instance.lookup(pid) do
      {_by, %Instance{id: other_id}} when other_id not in [nil, id] -> not Store.ended?(other_id)
      _other -> false
    end
  end

  # The instance of the test the calling process is of, or that is shared with it.
  defp test_instance!(function) do
    case Instance.current!() do
      %Instance{id: nil} ->
        raise MisuseError,
          message:
            "#{function} works only in a test that uses Hologram.Test.DatabaseCase or Hologram.Test.E2ECase."

      instance ->
        instance
    end
  end

  # An instance put in the process goes before the one that claimed it.
  defp verify_claimed!(pid, pid_or_name, %Instance{id: id} = instance) do
    cond do
      match?({_by, %Instance{id: ^id}}, Instance.lookup(pid)) ->
        :ok

      # The test ended meanwhile, so now the calling process is told.
      Store.ended?(id) ->
        claim_process(pid_or_name)

      # Another test has had the process since it was looked at first.
      taken?(pid, instance) ->
        Store.unclaim(pid, instance)
        raise_taken(pid_or_name)

      true ->
        Store.unclaim(pid, instance)

        raise MisuseError,
          message:
            "the process #{inspect(pid_or_name)} can't be claimed: it's one of Hologram's own or was started for a test that has ended"
    end
  end

  # The test env starts the pool and nothing else - dev converges at boot and every other env
  # applies the migration history, while a test app's schema is its helper's to manage. The run's
  # database is fresh, so a run converges from scratch, and this is the only thing that builds the
  # layout. A no-op when the app declares no entities, which leaves the database unstarted.
  defp converge_schema do
    if Process.whereis(DB) do
      SchemaReconciler.reconcile(DB.reconciliation_context())
      wake_dispatcher()
    end

    :ok
  end
end
