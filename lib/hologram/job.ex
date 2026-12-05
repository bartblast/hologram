defmodule Hologram.Job do
  @moduledoc """
  The behaviour and construct for a job - work that runs after the transaction that enqueued it
  commits, and runs again if it fails, up to a limit.

  A job is data: it declares what it needs the way an entity type does, it has a table, it
  shows up in migrations, and it can be queried like any type - which is what lets an app list
  what is pending, see what failed, and rename a job without losing what was already queued.
  What it adds is `run/1`, which a worker calls with the job once its row has committed:

      defmodule MyApp.Jobs.NotifyMembers do
        use Hologram.Job

        alias MyApp.Project

        attribute :reason, :enum, values: [:created, :archived]

        relationship :project, Project

        allow :create, via: project
        allow :read, when: actor_id == user_id()

        @impl Hologram.Job
        def run(%{project_id: project_id, reason: reason}) do
          ...
          :ok
        end
      end

  The job is enqueued wherever the write it belongs to happens - in an action, a command, a
  seed - and rides in that write's transaction:

      Job.create!(MyApp.Jobs.NotifyMembers, project_id: project.id, reason: :archived)

  Refuse the transaction and the job never existed, so nothing runs. Let it commit and the job
  runs, as the user who enqueued it. A job a signed-out visitor enqueued runs as a signed-out
  visitor, so the rules judge its run/1 and it says `trust` to go past them. A job enqueued outside
  a session, or with `trust: true` and no user to record, runs as the server.

  A job that fails is tried again, up to 10 attempts unless its use line gives another number,
  written out:

      use Hologram.Job, max_attempts: 3

  A run fails by answering `{:error, reason}`, by raising, throwing or exiting, or by being cut
  short before its outcome is recorded - the node stopping, the run crashing or being killed, its
  lock connection to the database being lost, the outcome write failing. A worker sweeping for runs
  cut short counts them as failed attempts, with an error saying so.

  The wait before the next attempt starts at about 30 seconds and grows fourfold each time, up to
  about 6 hours, so the default 10 attempts span about a day. Meanwhile the job is `:queued`, with
  its `attempt` and the last `error` on its row. A job out of attempts ends `:failed`, keeping the
  error, and stays there to be inspected.

  So a job can run more than once, and a run cut short may have done all, part or none of its
  work: run/1 has to be safe to repeat. A job that must never run twice sets `max_attempts: 1`.

  The attempt limit is checked when an attempt fails, so a job already waiting for a retry when
  the limit is lowered still gets that run. To stop the ones past the new limit at once, cancel
  them as part of the deploy. For a new limit of 3 they are `status == :queued and attempt >= 3`.

  A run that doesn't end within its time limit is killed and counts as a failed attempt, so a run
  that never returns can't keep its row running or hold on to its slot. The limit is 1 hour unless
  the use line gives another, in milliseconds, written out:

      use Hologram.Job, timeout: 60_000

  It covers the whole run, including claiming the job and recording its outcome. A run killed
  before its claim committed hasn't started, so it isn't counted and the job is tried again, which
  means a limit shorter than the claim never runs the job. The limit can't be turned off: a job
  that needs longer sets a bigger number.

  A kill can't interrupt native code. A run stuck in a regular NIF keeps its row, slot and lock
  until the call returns. One stuck in a dirty NIF, like file I/O on a dead network mount, is let
  go at once while the call carries on, so it can overlap the job's next attempt, and each such
  call holds a VM thread until it returns. Give file I/O and native calls in run/1 timeouts of
  their own.

  Attributes and relationships are what a job carries, so they are declared and typed rather
  than passed as a payload: a declaration is what a policy can name and what a migration can
  move forward.

  Every job also carries what the framework records about it, readable like any attribute and the
  framework's alone to write:

    * `status` - `:queued`, `:running`, `:done`, `:failed` or `:cancelled`
    * `attempt` - how many runs have started
    * `scheduled_at` - when the job is next due
    * `started_at` - when the latest run started, empty before the first one
    * `ended_at` - when the job ended, empty while it is queued, running or waiting for a retry
    * `node` - the name of the node that ran the latest attempt, empty before the first one
      (server-only)
    * `error` - why the latest failed attempt failed, emptied when the job is done (server-only)
    * `actor_kind` and `actor` - who the job runs as. `actor` is a relationship to the app's user
      entity, whose reference is `actor_id`

  The names are taken, so a job type can't declare its own attribute or relationship under one of
  them. The times are by the clock of the node that wrote them.

  A job that hasn't ended can be cancelled, by its struct or by its type and id:

      Job.cancel(job)
      Job.cancel(MyApp.Jobs.NotifyMembers, id)

  It ends `:cancelled` and is never run again, whether it was waiting for its first run, waiting for
  a retry or running. A job that has already ended is left as it is. In a session the job type's
  rules say who may cancel:

      allow :cancel, when: actor_id == user_id()

  Leave the status out of that rule. With `status == :queued` in it, cancelling a job that has just
  ended is refused instead of changing nothing.

  Cancelling works in server code and in an action, like enqueuing. An action can cancel only a job
  the browser has, and the page shows it as `:cancelled` at once, with `ended_at` empty until the
  server answers. The rules are checked on the server, and a refusal takes back all the action's
  writes. A cancel made offline is sent once the browser is back online, so it can arrive after the
  job has ended. The job is then left as it is, and the page goes back to showing how it ended.

  Cancelling a running job also kills its run, on whichever node it runs. That takes a moment, or up
  to 5 seconds when the database's notifications don't reach the node, as behind some connection
  poolers. A run in native code goes on until the call returns, as with a time limit. The outcome of
  a cancelled job's run isn't recorded and no retry follows.

  So `:cancelled` means the job won't run again, not that its run has stopped. The job may have done
  all, part or none of its work, and its run can still write for a moment after the cancel: cleaning
  up right after a cancel can race with it.

  Deleting a job removes its row and doesn't stop a run in progress, though no retry follows.

  `actor_kind` says who the job runs as: `:user` for the user in `actor`, `:visitor` for a
  signed-out visitor, or `:server` for the server. There is no `actor` for the last two.

  `actor` needs a user entity type to point at. In an app with none, `actor_id` is nil, `actor`
  isn't included, no query or rule can name either, and a session's job runs as a visitor.

  Each node runs up to 10 jobs of a type at once. A job type that should run fewer at once, or
  more, says so in its use line, with the number written out:

      use Hologram.Job, max_concurrency: 2

  The limit is per node and per job type, so a type running at its limit doesn't stop other types
  from starting theirs.
  """

  alias Hologram.Auth.Context
  alias Hologram.DB
  alias Hologram.DB.DriverError
  alias Hologram.DB.Writer
  alias Hologram.Entity
  alias Hologram.Entity.Validator
  alias Hologram.MisuseError
  alias Hologram.Policy
  alias Hologram.Query
  alias Hologram.Reflection
  alias Hologram.WriteError

  # How many jobs of a type a node runs at once unless the type sets its own limit. A fixed number
  # rather than one worked out from the node, so the database connections the runs take can be
  # counted per node.
  @default_max_concurrency 10

  # How many times a job runs before it is left failed unless the type sets its own limit. With the
  # wait between attempts (see Hologram.Job.Runner.retry_delay_ms/1) it spans about a day, so a job
  # outlasts an outage until someone can fix its cause.
  @default_max_attempts 10

  # How long a run may take unless the type sets its own limit. Generous, because killing a run that
  # was still working is worse than a stuck one holding a slot for a while: the run is repeated.
  @default_timeout :timer.hours(1)

  @doc """
  Runs the job.

  Called by a worker with the job as it was read from its row, after the row committed, once per
  attempt, as whoever enqueued it - so reads are filtered and writes are evaluated as that user's
  or, for a signed-out visitor's job, as an anonymous session's. A job whose actor_kind is :server
  runs with no session. Returns :ok when the work is done, or {:error, reason} when it failed.
  Raising fails the attempt with the exception. A failed attempt is tried again until the job is out
  of attempts, so this has to be safe to run more than once.
  """
  @callback run(job :: Entity.t()) :: :ok | {:error, any}

  defmacro __using__(opts) do
    Validator.validate_use_job_opts!(__CALLER__.module, opts)

    max_attempts = Keyword.get(opts, :max_attempts, @default_max_attempts)
    max_concurrency = Keyword.get(opts, :max_concurrency, @default_max_concurrency)
    timeout = Keyword.get(opts, :timeout, @default_timeout)

    quote do
      use Hologram.Entity

      @behaviour Hologram.Job

      @before_compile Hologram.Job

      # The fields every job carries and only the framework sets, declared as ordinary attributes
      # and an ordinary relationship so that storage, the mapping, migrations, revisions, the wire
      # and policies treat them as they treat any other - and guarded from being set by anything
      # else: Entity.new/2 refuses them, the wire refuses them from a client, and the enqueue
      # stamps who the job runs as from the ambient context and the due time from the node's clock.
      #
      # The actor's target is the app's user entity type, which isn't known here: that type may
      # declare an inverse over this one. So the declaration holds a placeholder, which
      # __relationships__/0 fills in at run time (see Entity.resolve_relationships/2), and goes
      # straight into the accumulator, as relationship/3 takes only modules.
      @__relationships__ {:actor, :user_entity, [optional: true]}

      attribute :actor_kind, :enum, values: [:user, :visitor, :server], default: :visitor
      attribute :attempt, :integer, default: 0
      attribute :ended_at, :datetime, optional: true
      attribute :error, :string, optional: true, server_only: true
      attribute :node, :string, optional: true, server_only: true
      attribute :scheduled_at, :datetime, optional: true
      attribute :started_at, :datetime, optional: true

      attribute :status, :enum,
        values: [:queued, :running, :done, :failed, :cancelled],
        default: :queued

      @doc """
      Returns true to indicate that the callee module is a job type module (has "use Hologram.Job" directive).

      ## Examples

          iex> __is_hologram_job__()
          true
      """
      @spec __is_hologram_job__() :: boolean
      def __is_hologram_job__, do: true

      @doc """
      Returns how many times a job of this type runs before it is left failed.

      ## Examples

          iex> __job_max_attempts__()
          10
      """
      @spec __job_max_attempts__() :: pos_integer
      def __job_max_attempts__, do: unquote(max_attempts)

      @doc """
      Returns how many jobs of this type a node runs at once.

      ## Examples

          iex> __job_max_concurrency__()
          10
      """
      @spec __job_max_concurrency__() :: pos_integer
      def __job_max_concurrency__, do: unquote(max_concurrency)

      @doc """
      Returns how long a run of a job of this type may take, in milliseconds.

      ## Examples

          iex> __job_timeout__()
          3600000
      """
      @spec __job_timeout__() :: pos_integer
      def __job_timeout__, do: unquote(timeout)
    end
  end

  # The behaviour's own "not implemented" warning says the same thing, but a warning is not an
  # error outside a build that makes it one - and a job with nothing to run would fail at its
  # first run rather than at the line that forgot it.
  @doc false
  defmacro __before_compile__(env) do
    if not Module.defines?(env.module, {:run, 1}, :def) do
      raise Hologram.CompileError,
        message:
          "#{inspect(env.module)} uses Hologram.Job but defines no run/1 - run/1 is the work a job does, run after its row commits"
    end
  end

  @doc """
  Cancels the given job, so that it is never run again, and returns :ok.

  A job that is queued, for its first run or for a retry, or running becomes cancelled, with the time
  in its ended_at. Its other fields stay as they are, the attempt count and the last error included.
  A job that has already ended is left alone, and so is an id naming no row, both with :ok.

  The run of a running job is killed shortly after the cancel commits, on whichever node it runs. This
  doesn't wait for it.

  In a session, the cancel is evaluated against the session user's policies for :cancel, an anonymous
  session's for a signed-out visitor, against the row as it stands, and raises
  Hologram.AccessDeniedError when no rule grants it, also for a job that has already ended. A job
  claiming the server's own authority through trust/1 is cancelled without evaluation, and code
  outside a session cancels raw without a claim. A job whose id names no row is not evaluated at all:
  there is nothing to authorize against.

  Inside a transaction the cancel takes effect when the transaction commits. Until then the job's row
  is locked, so a worker about to start the job, or to record how its run ended, waits.

  In an action the cancel is sent with the action's other writes, and the server evaluates it. An id
  naming no row the browser has raises Hologram.MisuseError there, and so does a trust/1 claim.

  Raises Hologram.MisuseError for a struct that is not a job.
  """
  @spec cancel(Entity.t()) :: :ok
  def cancel(job) when is_struct(job) do
    validate_job_type!(job.__struct__, "cancel")

    DriverError.convert(fn -> Writer.cancel(job) end)
  end

  @doc """
  Cancels the job of the given job type with the given id. cancel/1 for a type and an id rather than a
  struct in hand.

  Naming the job by type and id carries no claim, so a trusted cancel in a session is
  `job |> trust() |> Job.cancel()`.

  Raises Hologram.MisuseError for a module that is not a job type.
  """
  @spec cancel(module, Entity.id()) :: :ok
  def cancel(job_type, id) do
    validate_job_type!(job_type, "cancel")

    DriverError.convert(fn -> Writer.cancel(job_type, id) end)
  end

  @doc """
  Creates a job of the given job type from the given values (a map or a keyword list), enqueuing it.

  The job is written as a row of its type, in whatever transaction the caller is already in, with
  its status queued and its actor the acting user. It runs after that transaction commits: a worker
  calls the job type's run/1 with the job and records the outcome on it. A run that fails or is cut
  short is tried again, up to the job type's max_attempts/1. A transaction that rolls back leaves
  no job, so nothing runs.

  The create settles who the job runs as, recorded in its actor_kind and actor:

    * a signed-in user's job runs as that user, with or without a trust claim
    * a signed-out visitor's job runs as an anonymous session, judged by the rules, and so does one
      from a user id no user entity can have, like an app's own serial id, and any session's in an
      app with no user entity type
    * a job created outside a session, like in a seed, a Mix task, a console or an app's own plug or
      controller, runs as the server, and so does a trust claim with no user to record

  Returns {:ok, job} with the written job, or {:error, violations} naming each attribute or
  reference that broke its declaration - the same answers, and the same checks, as writing any
  other row. A signed-in user whose own row is gone is a violation of `actor_id`.

  In a session, signed in or not, the write is evaluated for :create. The :trust option claims the
  server's own authority instead, which is what a webhook, a seed or a job enqueuing another job
  does. It is the only option.

  Raises Hologram.MisuseError for a module that is not a job type, for an unknown option, for a
  value of a field the framework sets, and for `%Hologram.Entity.ServerOnly{}` in a declared
  attribute that isn't server-only or in a to-one reference field. Raises
  Hologram.AccessDeniedError in a session when the job type declares no allow lines, since no rule
  can then grant the write, unless the call claims trust: true.
  """
  @spec create(module, %{optional(atom) => any} | keyword, keyword) ::
          {:ok, Entity.t()} | {:error, %{atom => list(atom | {atom, any})}}
  def create(job_type, values \\ %{}, opts \\ []) do
    job = build(job_type, values, opts)
    result = DriverError.convert(fn -> Writer.create(job) end)

    DB.hide_in_render(result)
  end

  @doc """
  Like create/3, returning the written job directly and raising Hologram.WriteError instead of returning {:error, ...}.

  The spelling for a call site where a refused job is a reason to stop rather than something to
  answer.
  """
  @spec create!(module, %{optional(atom) => any} | keyword, keyword) :: Entity.t()
  def create!(job_type, values \\ %{}, opts \\ []) do
    job = build(job_type, values, opts)

    result = DriverError.convert(fn -> Writer.create(job) end)

    case DB.hide_in_render(result) do
      {:ok, written_job} ->
        written_job

      {:error, violations} ->
        # The write stamps its own copy, so the job in hand doesn't hold the actor a refusal can name.
        values =
          job
          |> Writer.stamp_job()
          |> DB.create_values()

        raise WriteError,
          message:
            "cannot create #{inspect(job_type)}:\n" <>
              DB.refusal_lines(job_type, violations, values),
          reason: violations
    end
  end

  @doc """
  Returns how many times a job of the given job type runs before it is left failed: the
  `:max_attempts` its use line gives, 10 by default.
  """
  @spec max_attempts(module) :: pos_integer
  def max_attempts(job_type), do: job_type.__job_max_attempts__()

  @doc """
  Returns how many jobs of the given job type a node runs at once: the `:max_concurrency` its use
  line gives, 10 by default.
  """
  @spec max_concurrency(module) :: pos_integer
  def max_concurrency(job_type), do: job_type.__job_max_concurrency__()

  @doc """
  Returns how long a run of a job of the given job type may take, in milliseconds, before it is
  killed and counted as a failed attempt: the `:timeout` its use line gives, 1 hour by default.
  """
  @spec timeout(module) :: pos_integer
  def timeout(job_type), do: job_type.__job_timeout__()

  @doc false
  @spec framework_attribute_names() :: list(atom)
  # The framework's fields that are attributes, sorted - the ones a job type of any model has,
  # whether or not the model has a user entity type for the actor to point at.
  def framework_attribute_names do
    [:actor_kind, :attempt, :ended_at, :error, :node, :scheduled_at, :started_at, :status]
  end

  @doc """
  Returns the names of the fields every job type carries and only the framework sets, sorted: the acting user at the enqueue and the reference to that user, who the job runs as, how many runs have started, when the job ended, the failure record, the node that ran the latest attempt, when the job is next due, when the latest run started, and the status.
  """
  @spec framework_field_names() :: list(atom)
  def framework_field_names do
    [
      :actor,
      :actor_id,
      :actor_kind,
      :attempt,
      :ended_at,
      :error,
      :node,
      :scheduled_at,
      :started_at,
      :status
    ]
  end

  @doc false
  @spec framework_field_update_message(module, atom) :: String.t()
  # What a change of a job's framework field is refused with, where it is written or at the update.
  def framework_field_update_message(job_type, name) do
    "#{inspect(name)} of #{inspect(job_type)} is set by the framework - an update can't change it"
  end

  defp apply_claim(job, :none), do: job

  defp apply_claim(job, :trust), do: Query.trust(job)

  # The job the enqueue writes: constructed the way any entity is, then carrying whatever authority
  # the call claimed. Built here rather than in each verb so that the bang has the job in hand and
  # can name the values a refusal objected to.
  defp build(job_type, values, opts) do
    validate_job_type!(job_type, "create")

    claim = parse_claim!(opts)

    validate_creatable!(job_type, claim)

    job_type
    |> Entity.new(values)
    |> apply_claim(claim)
  end

  # A literal option this refuses is a COMPILE warning as well as this raise: the clauses cover the
  # valid shapes and anything else raises, which the type checker reads as a call site passing what
  # the function does not take. The raise is what answers options built at run time.
  defp parse_claim!([]), do: :none

  defp parse_claim!(trust: true), do: :trust

  defp parse_claim!(opts) do
    raise MisuseError,
      message: "Job.create takes trust: true as its only option, got: #{inspect(opts)}"
  end

  # A job type declaring nothing is server-side work: no rule grants its create, so a session
  # cannot enqueue it and would otherwise be told they lack a permission, when the state is that
  # no permission exists. Claiming the server's authority is how one is enqueued under an actor,
  # so a trust claim skips the check rather than meeting it.
  defp validate_creatable!(job_type, claim) do
    if claim != :trust and Context.session?() and
         Policy.dead_entity_types([job_type]) != [] do
      raise Hologram.AccessDeniedError,
        message:
          "cannot create #{inspect(job_type)} in a session - it declares no allow lines, so no rule can grant the create. Add \"allow :create, ...\" to enqueue it from an action, or create it from server code with trust: true."
    end

    :ok
  end

  defp validate_job_type!(job_type, verb) do
    if not Reflection.job?(job_type) do
      raise MisuseError,
        message:
          "#{inspect(job_type)} is not a job type - Job.#{verb} takes a module defined with use Hologram.Job"
    end

    :ok
  end
end
