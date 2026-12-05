defmodule Hologram.DB.Connection do
  @moduledoc false

  # The connection substrate of the database gateway: statement execution, nested
  # transactions as savepoints, and the test sandbox mode. The public surface lives on
  # Hologram.DB - these functions back its delegates, which also carry the docs.
  #
  # A process is sandboxed when it marked itself so with enter_sandbox/0 (Hologram's own database
  # tests), or when its instance is a sandbox (see Hologram.DB.Instance), unless with_connection/2
  # routed it to a connection. Both are read in one place, mode/0, as an instance's sandbox leaves
  # nothing in the process before its first transaction.
  #
  # The sandbox's connection is one its owner checked out of an ownership pool, and it's shared by
  # every process of the test: each call to the pool names the owner as its caller. A statement
  # outside any transaction runs in a savepoint of the driver's own, so that one that fails doesn't
  # abort the sandbox's transaction. An outermost transaction holds the connection until it ends, so
  # the savepoints of two processes never interleave. The other processes wait meanwhile.

  alias DBConnection.Holder
  alias DBConnection.OwnershipError
  alias Hologram.DatabaseError
  alias Hologram.DB
  alias Hologram.DB.EctoGuard
  alias Hologram.DB.Instance
  alias Hologram.MisuseError

  # As many times as the driver tries a statement on another connection.
  @checkout_retries 3

  @connection_key {__MODULE__, :connection}

  @ecto_call_key {__MODULE__, :ecto_call}

  @ecto_statement_shown_length 200

  @ecto_transaction_statements ["begin", "commit", "rollback"]

  @failed_block_throw {__MODULE__, :failed_block}

  @rollback_throw {__MODULE__, :rollback}

  @timeout_key {__MODULE__, :timeout}

  @transaction_key {__MODULE__, :transaction}

  @doc """
  Returns a function that runs the given one with its queries and transactions going through what the
  calling process's do - the connection, the timeout and the test sandbox - whichever process calls
  it. A transaction stays with the process that opened it, so inside one this raises
  Hologram.MisuseError.
  """
  @spec capture((-> result)) :: (-> result) when result: any
  def capture(fun) do
    if in_transaction?() do
      raise MisuseError, "cannot hand a transaction to another process"
    end

    keys = [@connection_key, @timeout_key, @transaction_key]
    captured = Enum.map(keys, &{&1, Process.get(&1)})

    fn ->
      outer = Enum.map(keys, &{&1, Process.get(&1)})
      Enum.each(captured, fn {key, value} -> restore_key(key, value) end)

      try do
        fun.()
      after
        Enum.each(outer, fn {key, value} -> restore_key(key, value) end)
      end
    end
  end

  @doc """
  Runs the given function with the calling process's queries and transactions on one connection,
  checked out for as long as it runs. Inside a transaction, the test sandbox included, they are on
  one already. A connection found closed is passed over for another, as it is for a statement that
  goes to the pool.

  Options:

    * `:on_checkout` - a function called when a connection is at hand, before anything is sent on it.

    * `:on_retry` - a function called before another connection is waited for, when the one at hand
      was found closed.
  """
  @spec checkout((-> result), keyword) :: result when result: any
  def checkout(fun, opts \\ []) do
    on_checkout = Keyword.get(opts, :on_checkout, fn -> :ok end)
    on_retry = Keyword.get(opts, :on_retry, fn -> :ok end)

    case mode() do
      {:pool, connection} ->
        checkout(fun, connection, on_checkout, on_retry, @checkout_retries)

      _sandbox_or_transaction ->
        on_checkout.()
        fun.()
    end
  end

  @doc """
  Marks the calling process as running inside an externally managed transaction (the test
  sandbox), on the connection it owns or is allowed on: queries route to the pool as usual,
  transaction/2 emulates the outermost transaction with a savepoint instead of issuing
  BEGIN/COMMIT, and rollback/1 rolls back to that savepoint - so the externally managed
  transaction itself is never committed or aborted. Queries carry no driver timeout in this
  mode, unless one outside a transaction names one or with_timeout/2 does - the test framework's
  per-test timeout is the time bound.
  """
  @spec enter_sandbox() :: :ok
  def enter_sandbox do
    Process.put(@transaction_key, {:sandbox, DB.pool_name(), self()})

    # The sandbox's own calls carry no timeout as it is (see sandbox_opts/2). This has the calls the
    # process makes on a connection it's routed to carry none either.
    Process.put(@timeout_key, :infinity)

    :ok
  end

  @doc false
  @spec execute(Postgrex.Query.t(), list, keyword) ::
          {:ok, Postgrex.Query.t(), Postgrex.Result.t()} | {:error, Exception.t()}
  def execute(query, params, opts \\ []) do
    refuse_nesting!()

    run_statement(opts, &Postgrex.execute(&1, query, params, &2))
  end

  @doc """
  Returns whether the calling process is inside a transaction it opened. The externally managed
  sandbox transaction doesn't count, so a test outside any transaction of its own gets the answer
  production would.
  """
  @spec in_transaction?() :: boolean
  def in_transaction? do
    # Not mode/0, which can raise: an instance's sandbox is no transaction of the process's own
    # either, and record_ecto_call/2 never raises.
    case Process.get(@transaction_key) do
      {:transaction, _connection, _depth} -> true
      {:sandbox_transaction, _connection, _depth} -> true
      _other -> false
    end
  end

  @doc false
  # Whether the calling process runs in a test's sandbox, whose transaction never commits. Asked by
  # pages that use no data too, so a process that belongs to no test gets an answer.
  @spec sandboxed?() :: boolean
  def sandboxed? do
    case mode(&Instance.current/0) do
      {:sandbox, _pool, _owner} -> true
      {:sandbox_transaction, _connection, _depth} -> true
      _other -> false
    end
  end

  # The unnamed statement needs no close: the next parse on the connection replaces it.
  @doc false
  @spec prepare(String.t(), keyword) :: {:ok, Postgrex.Query.t()} | {:error, Exception.t()}
  def prepare(statement, opts \\ []) do
    refuse_nesting!()

    run_statement(opts, &Postgrex.prepare(&1, "", statement, &2))
  end

  @doc false
  @spec query(String.t(), list, keyword) :: {:ok, Postgrex.Result.t()} | {:error, Exception.t()}
  def query(statement, params \\ [], opts \\ []) do
    refuse_nesting!()

    run_statement(opts, &Postgrex.query(&1, statement, params, &2))
  end

  # A connection error answers the statement too, the pool turning its checkout away included, so
  # a caller with nothing to do about an error gets the one it carries, not a failed match.
  @doc false
  @spec query!(String.t(), list, keyword) :: Postgrex.Result.t()
  def query!(statement, params \\ [], opts \\ []) do
    case query(statement, params, opts) do
      {:ok, result} -> result
      {:error, exception} -> raise exception
    end
  end

  @doc """
  Records that the given Ecto repo ran the given statement in the calling process, when the process
  is inside a transaction it opened. Ecto can't be stopped at the call, and its statement may have
  committed already, so the record is what fails the transaction: at its next statement, at the
  end of any block around the call, or at a rollback. The first call is the one named, except
  that a statement takes over from a recorded begin, commit or rollback, since Ecto reports those
  the same way and they don't tell the developer which call to move.

  Called from a telemetry handler, which telemetry detaches if it raises, so this never raises.
  """
  @spec record_ecto_call(module, String.t() | nil) :: :ok
  def record_ecto_call(repo, statement) do
    if in_transaction?() and replaces_recorded_ecto_call?(statement) do
      Process.put(@ecto_call_key, {repo, statement})
    end

    :ok
  end

  # A transaction PostgreSQL aborted as the victim of a deadlock is one to run again: the other
  # transaction in the cycle holds everything it waited for once this one lets go, so it commits,
  # and the rerun answers the way it would have a moment later. Only a transaction this call
  # opens is rerun. Inside an enclosing transaction the rollback reaches the savepoint alone, the
  # enclosing transaction keeps every lock it took before, and a cycle through one of those would
  # be found again on every rerun - so there the error propagates, and the enclosing transaction
  # is what gets retried, by whoever opened it. The test sandbox's transaction is an enclosing one
  # too: it holds whatever the test locked before the call.
  @doc false
  @spec retry_on_deadlock((-> any)) :: {:ok, any} | {:error, any}
  def retry_on_deadlock(fun) do
    refuse_nesting!()

    case mode() do
      {:pool, _connection} -> rerun_own_transaction(fun)
      _enclosing -> transaction(fun)
    end
  end

  @doc false
  @spec rollback(any) :: no_return
  def rollback(reason) do
    # A rollback is a normal return to the caller, so without this a block that always rolls back
    # would leave the Ecto write in place with nothing reporting it. Only with a call recorded, so
    # that a rollback that isn't refused never pays for the look at the running repos.
    if Process.get(@ecto_call_key), do: refuse_nesting!()

    case Process.get(@transaction_key) do
      {:transaction, connection, 1} ->
        # Marked as the caller's, since the driver answers a lost transaction with a reason of its own
        # (see run_transaction/3).
        Postgrex.rollback(connection, {@rollback_throw, reason})

      {:transaction, _connection, depth} ->
        throw({@rollback_throw, depth, reason})

      {:sandbox_transaction, _connection, depth} ->
        throw({@rollback_throw, depth, reason})

      _other ->
        raise MisuseError, "cannot rollback - not inside a transaction"
    end
  end

  # A read of several statements that have to agree with each other - rows and a number read beside
  # them - each statement of an ordinary transaction reading the database as it stands when the
  # statement starts, so a commit landing between two of them is in one and not the other. A
  # REPEATABLE READ transaction reads every statement from the snapshot its first one took, and a
  # READ ONLY one takes no lock a writer could wait on. Inside an enclosing transaction (the test
  # sandbox included) the function runs as a savepoint instead: the isolation of a transaction is
  # set before its first statement, and the enclosing one decided it already.
  @doc false
  @spec snapshot((-> any)) :: {:ok, any} | {:error, any}
  def snapshot(fun) do
    refuse_nesting!()

    case mode() do
      {:pool, connection} ->
        run_transaction(
          connection,
          fn transaction_connection ->
            Postgrex.query!(
              transaction_connection,
              "SET TRANSACTION ISOLATION LEVEL REPEATABLE READ, READ ONLY",
              []
            )

            fun.()
          end,
          with_timeout_opt([])
        )

      _enclosing ->
        transaction(fun)
    end
  end

  @doc false
  @spec transaction((-> any), keyword) :: {:ok, any} | {:error, any}
  def transaction(fun, opts \\ []) do
    refuse_nesting!()

    case mode() do
      {:pool, connection} ->
        run_transaction(connection, fn _connection -> fun.() end, with_timeout_opt(opts))

      {:sandbox, pool, owner} ->
        run_sandbox_transaction(fun, pool, owner)

      {:transaction, connection, depth} ->
        run_savepoint(fun, {:transaction, connection, depth + 1})

      {:sandbox_transaction, connection, depth} ->
        run_savepoint(fun, {:sandbox_transaction, connection, depth + 1})
    end
  end

  @doc """
  Runs the given function with the calling process's queries and transactions routed to
  the given started connection instead of the pool, restoring the previous routing
  afterwards - a suspended sandbox mode included, so a sandboxed process can operate on
  another database and return to its sandbox transaction untouched. Nesting restores the
  enclosing routing rather than clearing it, so an inner connection cannot strand the
  outer one.
  """
  @spec with_connection(GenServer.server() | DBConnection.t(), (-> any)) :: any
  def with_connection(connection, fun) do
    outer_mode = Process.get(@transaction_key)
    outer_connection = Process.get(@connection_key)
    outer_ecto_call = Process.get(@ecto_call_key)

    Process.delete(@transaction_key)
    Process.delete(@ecto_call_key)
    Process.put(@connection_key, connection)

    try do
      fun.()
    after
      restore_key(@connection_key, outer_connection)
      restore_key(@ecto_call_key, outer_ecto_call)
      restore_key(@transaction_key, outer_mode)
    end
  end

  @doc """
  Runs the given function as with_timeout/2 does, unless the calling process has a default timeout
  already, which stays.
  """
  @spec with_default_timeout(timeout, (-> result)) :: result when result: any
  def with_default_timeout(timeout, fun) do
    if Process.get(@timeout_key), do: fun.(), else: with_timeout(timeout, fun)
  end

  @doc """
  Runs the given function with the calling process's queries and transactions carrying
  the given timeout unless they name one of their own, restoring the previous default
  afterwards.

  For work whose duration is the database's to decide rather than the caller's - an index
  built over a large table, or a wait on a lock another node holds. The driver's default
  is fifteen seconds and it cancels the statement when that passes, which is a sane bound
  for a query serving a request and the wrong one for a deploy. Bounding these stays a
  server-side matter, through statement_timeout or lock_timeout.
  """
  @spec with_timeout(timeout, (-> any)) :: any
  def with_timeout(timeout, fun) do
    outer_timeout = Process.get(@timeout_key)
    Process.put(@timeout_key, timeout)

    try do
      fun.()
    after
      restore_key(@timeout_key, outer_timeout)
    end
  end

  # The driver sends nothing to check a connection out, and tries no statement of a checked out one on
  # another, so a statement is sent before the function is run. A text query takes one trip, where a
  # prepared one takes two.
  defp checkout(fun, connection, on_checkout, on_retry, retries) do
    outcome =
      DBConnection.run(
        connection,
        fn connection ->
          on_checkout.()

          case Postgrex.query(connection, "SELECT 1", [], with_timeout_opt(query_type: :text)) do
            {:ok, _result} -> {:ok, with_connection(connection, fun)}
            {:error, error} -> {:error, error}
          end
        end,
        with_timeout_opt([])
      )

    case outcome do
      {:ok, result} ->
        result

      {:error, %DBConnection.ConnectionError{reason: :closed}} when retries > 0 ->
        on_retry.()
        checkout(fun, connection, on_checkout, on_retry, retries - 1)

      {:error, error} ->
        raise error
    end
  end

  # A sandbox's connection goes for good when a process is killed or timed out while it uses it, and
  # the sandbox's transaction with it. What the pool answers then names the sandbox's owner, which the
  # test never started, or exits while it's still going.
  #
  # Not for a process in enter_sandbox/0's mode, which owns its connection itself or is allowed on it.
  defp on_sandbox_connection(owner, fun) do
    fun.()
  rescue
    error in OwnershipError -> refuse_lost_sandbox!(owner, :error, error, __STACKTRACE__)
  catch
    # The one process asked is what stood for the connection. The pool is asked by its name.
    :exit, {_reason, {Holder, :checkout, [proxy, _opts]}} = reason when is_pid(proxy) ->
      refuse_lost_sandbox!(owner, :exit, reason, __STACKTRACE__)
  end

  # Where the calling process's next statement runs, and in what:
  #
  # - {:pool, connection} - outside any transaction, on the connection the process is routed to, else
  #   on its instance's pool
  # - {:sandbox, pool, owner} - outside any transaction of its own, in a test's sandbox
  # - {:sandbox_transaction, connection, depth} - in a transaction a savepoint stands for
  # - {:transaction, connection, depth} - in a transaction
  defp mode(current_instance \\ &Instance.current!/0) do
    Process.get(@transaction_key) || pool_level_mode(current_instance)
  end

  defp pool_level_mode(current_instance) do
    case Process.get(@connection_key, :none) do
      :none ->
        case current_instance.() do
          %Instance{mode: :sandbox, owner: owner, pool: pool} -> {:sandbox, pool, owner}
          %Instance{pool: pool} -> {:pool, pool}
        end

      connection ->
        {:pool, connection}
    end
  end

  defp refuse_ecto_call! do
    case Process.get(@ecto_call_key) do
      nil ->
        :ok

      {repo, statement} ->
        call =
          if statement do
            inspect(String.slice(statement, 0, @ecto_statement_shown_length))
          else
            "a query"
          end

        raise MisuseError,
              "#{inspect(repo)} ran #{call} inside a data layer transaction - Ecto commits on " <>
                "a connection of its own, so anything it wrote may already be committed while " <>
                "this transaction rolls back. Run Ecto calls before or after the transaction."
    end
  end

  # A lease that has ended meanwhile is refused as such. A process it only let use it, as one it has
  # claimed, can have another instance by then.
  defp refuse_lost_sandbox!(owner, kind, reason, stacktrace) do
    if Process.get(@transaction_key), do: :erlang.raise(kind, reason, stacktrace)

    case Instance.current!() do
      %Instance{owner: ^owner} ->
        raise MisuseError,
              "the test's database connection was lost, and everything the test wrote with it. A " <>
                "process was probably killed or ran into a timeout while it used the connection. " <>
                "Have the test wait for such a process to finish, or give its query more time."

      _other ->
        raise MisuseError, "the test this process worked for has ended, and its database with it."
    end
  end

  # Ecto runs on a connection pool of its own, so a statement here would commit whatever becomes
  # of the Ecto transaction around it. The SQL that undoes a savepoint or a transaction doesn't
  # come through here, so cleaning up after a refusal can't be refused too. An Ecto transaction
  # still open is checked first: its work can still roll back, so moving this call out of it is
  # the advice that applies.
  defp refuse_nesting! do
    case EctoGuard.open_transaction_repo() do
      nil ->
        refuse_ecto_call!()

      repo ->
        raise MisuseError,
              "cannot run a data layer statement inside a #{inspect(repo)} transaction - the " <>
                "two commit separately, so a rollback on one side would keep the other side's " <>
                "writes. Move the call outside the Ecto transaction. An Ecto migration runs " <>
                "in one unless it sets @disable_ddl_transaction true."
    end
  end

  defp replaces_recorded_ecto_call?(statement) do
    case Process.get(@ecto_call_key) do
      nil ->
        true

      {_repo, recorded} ->
        recorded in @ecto_transaction_statements and is_binary(statement) and
          statement not in @ecto_transaction_statements
    end
  end

  # The deadlock comes as a DatabaseError when the function called a public function of the data layer.
  defp rerun_own_transaction(fun) do
    transaction(fun)
  rescue
    error in [DatabaseError, Postgrex.Error] ->
      case error do
        %DatabaseError{code: :deadlock_detected} -> rerun_own_transaction(fun)
        %Postgrex.Error{postgres: %{code: :deadlock_detected}} -> rerun_own_transaction(fun)
        _other -> reraise error, __STACKTRACE__
      end
  end

  defp restore_key(key, nil), do: Process.delete(key)

  defp restore_key(key, value), do: Process.put(key, value)

  defp rollback_savepoint(connection, savepoint) do
    Postgrex.query!(connection, "ROLLBACK TO SAVEPOINT #{savepoint}", [])
    Postgrex.query!(connection, "RELEASE SAVEPOINT #{savepoint}", [])
  end

  # The connection is the process's until the outermost block ends, so that no other process of the
  # test runs a statement between its savepoint and the end of it. What goes wrong inside the block
  # passes by what looks for a lost connection, since it can be another pool's checkout.
  defp run_sandbox_transaction(fun, pool, owner) do
    on_sandbox_connection(owner, fn ->
      DBConnection.run(
        pool,
        fn connection ->
          try do
            run_savepoint(fun, {:sandbox_transaction, connection, 1})
          catch
            kind, reason -> throw({@failed_block_throw, kind, reason, __STACKTRACE__})
          end
        end,
        sandbox_opts([], owner)
      )
    end)
  catch
    :throw, {@failed_block_throw, kind, reason, stacktrace} ->
      :erlang.raise(kind, reason, stacktrace)
  end

  # A nested transaction is a savepoint named by its depth, the externally managed sandbox
  # transaction being depth 0. Each level rolls back its own savepoint and no other, which
  # is what lets a write verb's refusal return from the verb instead of unwinding the
  # caller's transaction with it.
  #
  # A rollback releases the savepoint as well: ROLLBACK TO leaves it defined, and a name
  # reused at the same depth hides the earlier savepoint rather than replacing it - so a
  # loop of refused writes inside one transaction would pile up a subtransaction per
  # refusal, against the 64 PostgreSQL caches per session, for as long as the transaction
  # ran.
  defp run_savepoint(fun, {_kind, connection, depth} = mode) do
    outer_mode = Process.get(@transaction_key)
    savepoint = "hologram_#{depth}"

    Postgrex.query!(connection, "SAVEPOINT #{savepoint}", [])
    Process.put(@transaction_key, mode)

    try do
      result = fun.()
      refuse_ecto_call!()
      Postgrex.query!(connection, "RELEASE SAVEPOINT #{savepoint}", [])
      {:ok, result}
    rescue
      exception ->
        rollback_savepoint(connection, savepoint)
        reraise exception, __STACKTRACE__
    catch
      :throw, {@rollback_throw, thrown_depth, reason} when thrown_depth == depth ->
        rollback_savepoint(connection, savepoint)

        # An `after` in the block can make an Ecto call while the rollback unwinds it.
        refuse_ecto_call!()

        {:error, reason}

      # A real transaction rolls back on an exit and on any other throw too. A nested one isn't undone
      # on its own then, in the sandbox or out of it.
      kind, reason when depth == 1 ->
        rollback_savepoint(connection, savepoint)
        :erlang.raise(kind, reason, __STACKTRACE__)
    after
      restore_key(@transaction_key, outer_mode)

      # Depth 1 is the sandbox's stand-in for an outermost transaction. A real transaction's
      # savepoints start at depth 2, and its record goes when run_transaction/3 ends.
      if depth == 1, do: Process.delete(@ecto_call_key)
    end
  end

  defp run_statement(opts, fun) do
    opts = with_timeout_opt(opts)

    case mode() do
      {:sandbox, pool, owner} ->
        statement_opts =
          opts
          |> sandbox_opts(owner)
          |> Keyword.put(:mode, :savepoint)

        result = on_sandbox_connection(owner, fn -> fun.(pool, statement_opts) end)

        with {:error, %OwnershipError{} = error} <- result,
             nil <- Process.get(@transaction_key) do
          refuse_lost_sandbox!(owner, :error, error, [])
        else
          _other -> result
        end

      {:pool, connection} ->
        fun.(connection, opts)

      {_transaction_kind, connection, _depth} ->
        fun.(connection, opts)
    end
  end

  # A transaction whose connection was closed between two statements, or whose function went on after
  # a statement in it failed, isn't committed, and the driver answers {:error, :rollback} rather than
  # raising. A caller's own reason comes back marked by rollback/1, so a bare one is always the
  # driver's.
  defp run_transaction(connection, fun, opts) do
    result =
      Postgrex.transaction(
        connection,
        fn connection ->
          Process.put(@transaction_key, {:transaction, connection, 1})

          try do
            result = fun.(connection)
            refuse_ecto_call!()
            result
          after
            Process.delete(@transaction_key)
          end
        end,
        opts
      )

    # An `after` in the block can make an Ecto call while a rollback unwinds it. The check at
    # the end of the block never runs then, and the transaction has already rolled back.
    refuse_ecto_call!()

    case result do
      {:ok, _value} ->
        result

      {:error, {@rollback_throw, reason}} ->
        {:error, reason}

      {:error, :rollback} ->
        raise DBConnection.ConnectionError,
              "the transaction was rolled back instead of committed - its connection was closed " <>
                "or a statement in it failed"
    end
  after
    Process.delete(@ecto_call_key)
  end

  # The driver's fifteen second default is a second, lower bound under the per-test one, and the
  # worse of the two: it fires by killing the connection, which takes the sandbox transaction and
  # every row the test wrote with it, so the test fails later on data that silently vanished. With
  # no driver bound a stalled query gets its full per-test window, and a genuine hang is ended by
  # the test framework naming the test.
  defp sandbox_opts(opts, owner) do
    opts
    |> Keyword.put(:caller, owner)
    |> Keyword.put_new(:timeout, :infinity)
  end

  defp with_timeout_opt(opts) do
    case Process.get(@timeout_key) do
      nil -> opts
      timeout -> Keyword.put_new(opts, :timeout, timeout)
    end
  end
end
