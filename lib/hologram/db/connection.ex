defmodule Hologram.DB.Connection do
  @moduledoc false

  # The connection substrate of the database gateway: statement execution, nested
  # transactions as savepoints, and the test sandbox mode. The public surface lives on
  # Hologram.DB - these functions back its delegates, which also carry the docs.

  alias Hologram.DB
  alias Hologram.DB.EctoGuard
  alias Hologram.MisuseError

  # As many times as the driver tries a statement on another connection.
  @checkout_retries 3

  @connection_key {__MODULE__, :connection}

  @ecto_call_key {__MODULE__, :ecto_call}

  @ecto_statement_shown_length 200

  @ecto_transaction_statements ["begin", "commit", "rollback"]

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

    case Process.get(@transaction_key) do
      nil ->
        checkout(fun, on_checkout, on_retry, @checkout_retries)

      _enclosing ->
        on_checkout.()
        fun.()
    end
  end

  @doc """
  Marks the calling process as running inside an externally managed transaction (the test
  sandbox): queries route to the pool as usual, transaction/2 emulates the outermost
  transaction with a savepoint instead of issuing BEGIN/COMMIT, and rollback/1 rolls back
  to that savepoint - so the externally managed transaction itself is never committed or
  aborted. Queries carry no driver timeout in this mode - the test framework's per-test
  timeout is the time bound.
  """
  @spec enter_sandbox() :: :ok
  def enter_sandbox do
    Process.put(@transaction_key, {:sandbox, DB.pool_name()})

    # The driver's fifteen second default is a second, lower bound under the per-test one,
    # and the worse of the two: it fires by killing the connection, which takes the
    # sandbox transaction and every row the test wrote with it, so the test fails later on
    # data that silently vanished. With no driver bound a stalled query gets its full
    # per-test window, and a genuine hang is ended by the test framework naming the test.
    Process.put(@timeout_key, :infinity)

    :ok
  end

  @doc false
  @spec execute(Postgrex.Query.t(), list, keyword) ::
          {:ok, Postgrex.Query.t(), Postgrex.Result.t()} | {:error, Exception.t()}
  def execute(query, params, opts \\ []) do
    refuse_nesting!()

    Postgrex.execute(current_connection(), query, params, with_timeout_opt(opts))
  end

  @doc """
  Returns whether the calling process is inside a transaction it opened. The externally managed
  sandbox transaction doesn't count, so a test outside any transaction of its own gets the answer
  production would.
  """
  @spec in_transaction?() :: boolean
  def in_transaction? do
    case Process.get(@transaction_key) do
      {:transaction, _connection, _depth} -> true
      {:sandbox_transaction, _pool_name, _depth} -> true
      _other -> false
    end
  end

  @doc false
  # Whether the calling process runs in a test's sandbox, whose transaction never commits.
  @spec sandboxed?() :: boolean
  def sandboxed? do
    case Process.get(@transaction_key) do
      {:sandbox, _pool_name} -> true
      {:sandbox_transaction, _pool_name, _depth} -> true
      _other -> false
    end
  end

  # The unnamed statement needs no close: the next parse on the connection replaces it.
  @doc false
  @spec prepare(String.t(), keyword) :: {:ok, Postgrex.Query.t()} | {:error, Exception.t()}
  def prepare(statement, opts \\ []) do
    refuse_nesting!()

    Postgrex.prepare(current_connection(), "", statement, with_timeout_opt(opts))
  end

  @doc false
  @spec query(String.t(), list, keyword) :: {:ok, Postgrex.Result.t()} | {:error, Exception.t()}
  def query(statement, params \\ [], opts \\ []) do
    refuse_nesting!()

    Postgrex.query(current_connection(), statement, params, with_timeout_opt(opts))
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
    case Process.get(@transaction_key) do
      nil -> rerun_own_transaction(fun)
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
        Postgrex.rollback(connection, reason)

      {:transaction, _connection, depth} ->
        throw({@rollback_throw, depth, reason})

      {:sandbox_transaction, _pool_name, depth} ->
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

    case Process.get(@transaction_key) do
      nil ->
        run_transaction(
          fn ->
            Postgrex.query!(
              current_connection(),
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

    opts = with_timeout_opt(opts)

    case Process.get(@transaction_key) do
      nil ->
        run_transaction(fun, opts)

      {:sandbox, pool_name} ->
        run_savepoint(fun, 1, {:sandbox_transaction, pool_name, 1})

      {:transaction, connection, depth} ->
        run_savepoint(fun, depth + 1, {:transaction, connection, depth + 1})

      {:sandbox_transaction, pool_name, depth} ->
        run_savepoint(fun, depth + 1, {:sandbox_transaction, pool_name, depth + 1})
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
  defp checkout(fun, on_checkout, on_retry, retries) do
    outcome =
      DBConnection.run(
        current_connection(),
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
        checkout(fun, on_checkout, on_retry, retries - 1)

      {:error, error} ->
        raise error
    end
  end

  defp current_connection do
    case Process.get(@transaction_key) do
      nil -> Process.get(@connection_key, DB.pool_name())
      {:sandbox, pool_name} -> pool_name
      {:sandbox_transaction, pool_name, _depth} -> pool_name
      {:transaction, connection, _depth} -> connection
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

  defp rerun_own_transaction(fun) do
    transaction(fun)
  rescue
    error in Postgrex.Error ->
      case error do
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
  defp run_savepoint(fun, depth, mode) do
    connection = current_connection()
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
    after
      Process.put(@transaction_key, outer_mode)

      # Depth 1 is the sandbox's stand-in for an outermost transaction. A real transaction's
      # savepoints start at depth 2, and its record goes when run_transaction/2 ends.
      if depth == 1, do: Process.delete(@ecto_call_key)
    end
  end

  defp run_transaction(fun, opts) do
    connection = Process.get(@connection_key, DB.pool_name())

    try do
      result =
        Postgrex.transaction(
          connection,
          fn connection ->
            Process.put(@transaction_key, {:transaction, connection, 1})

            try do
              result = fun.()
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

      result
    after
      Process.delete(@ecto_call_key)
    end
  end

  defp with_timeout_opt(opts) do
    case Process.get(@timeout_key) do
      nil -> opts
      timeout -> Keyword.put_new(opts, :timeout, timeout)
    end
  end
end
