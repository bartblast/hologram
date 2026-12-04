defmodule Hologram.DB.SQLQuery do
  @moduledoc false

  # The execution of an SQL read: one statement, prepared and run inside a read-only
  # subtransaction, answering Hologram's own result and error shapes. The public surface is on
  # Hologram.DB, which carries the docs.

  alias Hologram.DatabaseError
  alias Hologram.DB
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.DriverError
  alias Hologram.Entity.Validator
  alias Hologram.MisuseError

  # The bound a statement runs under unless the caller gives one - the driver's own default, which
  # every other read of the layer runs under.
  @default_timeout 15_000

  # Both limits are local to the subtransaction, so its rollback takes them with it, and a release
  # takes the read-only one (see run/3). One statement sets both, one round trip.
  @limits_statement "SELECT set_config('transaction_read_only', 'on', true), " <>
                      "set_config('statement_timeout', $1, true)"

  # The largest statement timeout PostgreSQL accepts, in milliseconds - the setting is a 32-bit
  # integer, and a larger value fails the statement that sets it.
  @max_timeout 2_147_483_647

  # The two kinds of session state that outlive the read, found by this pattern and
  # @session_lock_pattern: a named prepared statement and a session-level advisory lock. The
  # read-only setting refuses neither, and either would stay with whichever pooled connection ran
  # the read, where the next read, likely on another connection, cannot reach it. Refused by the
  # statement's text before anything is sent - a transaction-level lock has other names and is not
  # refused here, params are never scanned, and a function of the app's own that takes a lock
  # inside is not seen.
  @prepare_statement_pattern ~r/\A(?:\s|--[^\n]*(?:\n|\z)|\/\*.*?\*\/)*prepare\b/is

  # These two run around a read that keeps a lock, whose savepoint is released (see run/3).
  @read_timeout_statement "SELECT current_setting('statement_timeout')"

  @restore_timeout_statement "SELECT set_config('statement_timeout', $1, true)"

  @session_lock_pattern ~r/\bpg_(?:try_)?advisory_lock(?:_shared)?\b/i

  # A read can't name a session-level lock, so an unlock could only release one something else took
  # on that connection, and the read's rollback would not restore it. Like the patterns above, this
  # sees only a name the text spells out.
  @unlock_pattern ~r/\bpg_advisory_unlock(?:_shared|_all)?\b/i

  # The type numbers PostgreSQL describes a uuid and a uuid array with - fixed in its catalog for
  # every version and every database, unlike the numbers of the types an app creates. The
  # conversion goes by these alone, never by a value's shape, so a text column holding something
  # uuid-shaped stays text and a 16-byte bytea stays bytes.
  @uuid_array_oid 2951

  @uuid_oid 2950

  # A statement naming one of these keeps its lock (see run/3). Found by the text, like the patterns
  # above: a name in a literal or a comment counts, so such a read skips its rollback inside a
  # transaction and raises outside one, and a function of the app's own that takes the lock inside
  # is not seen and gives it back.
  @xact_lock_pattern ~r/\bpg_(?:try_)?advisory_xact_lock(?:_shared)?\b/i

  @doc """
  Runs the given statement with the given params inside a read-only subtransaction and returns
  {:ok, result} with the columns and rows, or {:error, error} for a statement the server refused,
  cancelled or failed, or when there was no connection to run it on or it was lost. A
  transaction-level advisory lock the statement names stays held until the enclosing transaction
  ends.

  The one option is :timeout, the milliseconds the statement may run as a positive integer up to
  2_147_483_647, the largest PostgreSQL accepts, or :infinity - 15 seconds by default. The server
  enforces it.

  Raises Hologram.MisuseError for a statement that takes a session-level advisory lock, releases an
  advisory lock or prepares a named statement, one that takes a transaction-level advisory lock
  outside a transaction, an unknown option, an invalid timeout, a param count that differs from
  the statement's placeholders, and a param the driver cannot send as its placeholder's type.
  """
  @spec run(String.t(), list, keyword) :: {:ok, DB.sql_result()} | {:error, DatabaseError.t()}
  def run(statement, params, opts) do
    validate_no_session_state!(statement)
    statement_timeout = statement_timeout!(opts)
    keeps_lock? = keeps_lock?(statement)

    # The savepoint is rolled back whether the read succeeded or failed, so a read leaves nothing
    # behind: its statement timeout goes, and so does whatever else read-only allows, like a
    # setting changed with set_config or a pg_notify. A statement that failed leaves the
    # transaction in the failed state, where a commit raises an error of its own and loses the
    # statement's, so the outcome travels as the rollback's reason.
    #
    # The exception is a statement that took a transaction-level advisory lock and succeeded. A
    # rollback gives back every lock taken in the savepoint, so this one is released instead, with
    # the enclosing transaction's statement timeout put back first. PostgreSQL restores the
    # enclosing transaction's read-only state on a release as well, so it stays writable.
    #
    # A transaction this opens carries no driver deadline: the driver's fires by closing the
    # connection, and the statement timeout set inside is the bound, one that cancels the
    # statement alone. Inside a caller's transaction that transaction's own deadline applies.
    #
    # The statements around the read, the ones that open and end the transaction or the savepoint,
    # raise their failures, which the rescue answers like the read's own. Past the deadline of a
    # caller's transaction the savepoint's rollback fails on the closed connection, and its error is
    # answered rather than the statement's. The statement's can be :query_canceled, which is what the
    # read's own timeout gives, where the caller's transaction goes on.
    {_status, {:sql_query, outcome}} =
      Connection.transaction(
        fn ->
          with {:ok, outer_timeout} <- read_outer_timeout(keeps_lock?),
               {:ok, _result} <- Connection.query(@limits_statement, [statement_timeout]) do
            statement
            |> prepare_and_execute(params)
            |> finish_read(outer_timeout)
          else
            {:error, exception} ->
              Connection.rollback({:sql_query, {:error, to_error(exception)}})
          end
        end,
        timeout: :infinity
      )

    outcome
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error] ->
      {:error, DriverError.to_database_error(error)}
  end

  defp decode_rows(rows, oids) do
    Enum.map(rows, fn row ->
      Enum.zip_with(row, oids, &decode_value/2)
    end)
  end

  defp decode_value(nil, _oid), do: nil

  defp decode_value(value, @uuid_oid), do: Codec.decode(value, :uuid)

  # A multidimensional array has the same type as a flat one and arrives as nested lists.
  defp decode_value(values, @uuid_array_oid) do
    Enum.map(values, fn
      nested_values when is_list(nested_values) -> decode_value(nested_values, @uuid_array_oid)
      value -> decode_value(value, @uuid_oid)
    end)
  end

  defp decode_value(value, _oid), do: value

  defp encode_params(params, oids) do
    Enum.zip_with(params, oids, &encode_value/2)
  end

  # An entity id and the 36-character UUID spelling of a number both encode to its 16 bytes - the
  # widths differ, so no string is both. Any other string goes to the driver untouched, which
  # refuses it the way it refuses a binary of the wrong size.
  defp encode_value(value, @uuid_oid) when is_binary(value) do
    cond do
      Validator.attribute_value_valid?(value, :id) -> Codec.encode(value, :id)
      Validator.attribute_value_valid?(value, :uuid) -> Codec.encode(value, :uuid)
      true -> value
    end
  end

  defp encode_value(values, @uuid_array_oid) when is_list(values) do
    Enum.map(values, fn
      nested_values when is_list(nested_values) -> encode_value(nested_values, @uuid_array_oid)
      value -> encode_value(value, @uuid_oid)
    end)
  end

  defp encode_value(value, _oid), do: value

  # A param the driver cannot encode never reaches the server - a mistake in the calling code,
  # raised as the layer raises its other misuses. The driver's sentence stays, since it is the one
  # that names the value and the type it expected.
  defp execute(query, params) do
    Connection.execute(query, params)
  rescue
    error in DBConnection.EncodeError ->
      reraise MisuseError,
              [
                message:
                  "a param of DB.sql/3 does not fit the type of its placeholder in the statement " <>
                    "- #{Exception.message(error)}"
              ],
              __STACKTRACE__
  end

  # The read's own timeout still applies to the statement putting the outer one back and can cancel
  # it. The savepoint is then rolled back, so the lock is gone and the read answers the error.
  defp finish_read({:ok, _result} = outcome, outer_timeout) when is_binary(outer_timeout) do
    case Connection.query(@restore_timeout_statement, [outer_timeout]) do
      {:ok, _result} -> {:sql_query, outcome}
      {:error, exception} -> Connection.rollback({:sql_query, {:error, to_error(exception)}})
    end
  end

  defp finish_read(outcome, _outer_timeout) do
    Connection.rollback({:sql_query, outcome})
  end

  # Outside a transaction the lock would end with the read, which serializes nothing.
  defp keeps_lock?(statement) do
    takes_lock? = Regex.match?(@xact_lock_pattern, statement)

    if takes_lock? and not Connection.in_transaction?() do
      raise MisuseError,
        message:
          "DB.sql/3 cannot hold a transaction-level advisory lock outside a transaction - the " <>
            "lock would end with the read. Call it inside DB.transaction/2."
    end

    takes_lock?
  end

  defp prepare_and_execute(statement, params) do
    with {:ok, query} <- Connection.prepare(statement),
         :ok <- validate_param_count!(params, query.param_oids),
         encoded_params = encode_params(params, query.param_oids),
         {:ok, _query, result} <- execute(query, encoded_params) do
      {:ok, result(result, query.result_oids)}
    else
      {:error, exception} -> {:error, to_error(exception)}
    end
  end

  defp quantity(1, noun), do: "1 #{noun}"

  defp quantity(count, noun), do: "#{count} #{noun}s"

  defp read_only_message(server_message) do
    "DB.sql/3 can only read data, and this statement writes it (PostgreSQL: #{server_message}). " <>
      "Use DB.create/1, DB.update/3 or DB.delete/2 to write, so that the change reaches the sync " <>
      "and the clients."
  end

  # Only a read that keeps a lock has a timeout to put back, so only it pays the round trip.
  defp read_outer_timeout(false), do: {:ok, nil}

  defp read_outer_timeout(true) do
    with {:ok, %Postgrex.Result{rows: [[timeout]]}} <- Connection.query(@read_timeout_statement) do
      {:ok, timeout}
    end
  end

  # A statement with no result set, a SET LOCAL say, describes no columns and answers no rows.
  defp result(%Postgrex.Result{columns: nil}, _oids), do: %{columns: [], rows: []}

  defp result(%Postgrex.Result{columns: columns, rows: rows}, oids) do
    %{columns: columns, rows: decode_rows(rows, oids)}
  end

  # PostgreSQL reads 0 as no limit at all, so a timeout of 0 is refused rather than passed on: it
  # would mean the opposite of what it says.
  defp statement_timeout!(opts) do
    opts
    |> Keyword.keys()
    |> Enum.each(fn key ->
      if key != :timeout do
        raise MisuseError,
          message: "unknown option #{inspect(key)} for DB.sql/3 - the one option is :timeout"
      end
    end)

    case Keyword.get(opts, :timeout, @default_timeout) do
      :infinity ->
        "0"

      timeout when is_integer(timeout) and timeout > 0 and timeout <= @max_timeout ->
        Integer.to_string(timeout)

      timeout ->
        raise MisuseError,
          message:
            "invalid timeout #{inspect(timeout)} for DB.sql/3 - give a positive number of " <>
              "milliseconds up to #{@max_timeout}, or :infinity"
    end
  end

  defp to_error(%Postgrex.Error{postgres: %{code: :read_only_sql_transaction, message: message}}) do
    %DatabaseError{code: :read_only_sql_transaction, message: read_only_message(message)}
  end

  defp to_error(exception), do: DriverError.to_database_error(exception)

  defp validate_no_session_state!(statement) do
    cond do
      Regex.match?(@session_lock_pattern, statement) ->
        raise MisuseError,
          message:
            "DB.sql/3 cannot take a session-level advisory lock - it would stay with a pooled " <>
              "connection after the read. Take pg_advisory_xact_lock inside DB.transaction/2 " <>
              "instead."

      Regex.match?(@unlock_pattern, statement) ->
        raise MisuseError,
          message:
            "DB.sql/3 cannot release an advisory lock - the read's rollback would not undo the " <>
              "release, and the lock belongs to whatever took it on that connection."

      Regex.match?(@prepare_statement_pattern, statement) ->
        raise MisuseError,
          message:
            "DB.sql/3 cannot prepare a named statement - it would stay with a pooled connection " <>
              "after the read. Pass the statement to DB.sql/3 itself, with its params."

      true ->
        :ok
    end
  end

  defp validate_param_count!(params, oids) do
    param_count = length(params)
    placeholder_count = length(oids)

    if param_count != placeholder_count do
      raise MisuseError,
        message:
          "DB.sql/3 got #{quantity(param_count, "param")} for a statement with " <>
            quantity(placeholder_count, "placeholder")
    end

    :ok
  end
end
