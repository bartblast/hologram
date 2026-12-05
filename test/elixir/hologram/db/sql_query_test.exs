defmodule Hologram.DB.SQLQueryTest do
  use Hologram.Test.BasicCase, async: true

  import ExUnit.CaptureLog
  import Hologram.DB.SQLQuery

  alias Hologram.DatabaseError
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.Entity
  alias Hologram.MisuseError

  # Reaches the server outside the sandbox: the path without an enclosing transaction opens a
  # transaction of its own, which the sandbox would turn into a savepoint.
  @moduletag :database

  @count_by_id_sql ~s|SELECT count(*) AS "count" FROM "hologram_data"."test_fixtures_entity_module1" WHERE "id" = $1|

  @delete_by_id_sql ~s|DELETE FROM "hologram_data"."test_fixtures_entity_module1" WHERE "id" = $1|

  @id "0192f3a0-7b1e-7c2d-9a4b-1f2e3d4c5b6a"

  # The entity id spelling of @id, the same number.
  @id_short "02y9GOZb4QYpMlaccFSmK2"

  @insert_given_id_sql ~s|INSERT INTO "hologram_data"."test_fixtures_entity_module1" ("id", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions") VALUES ($1, now(), now(), 0, now(), 0, now(), '{}')|

  @insert_returning_id_sql ~s|INSERT INTO "hologram_data"."test_fixtures_entity_module1" ("id", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions") VALUES (gen_random_uuid(), now(), now(), 0, now(), 0, now(), '{}') RETURNING "id"|

  @lock_by_id_sql ~s|SELECT "id" FROM "hologram_data"."test_fixtures_entity_module1" WHERE "id" = $1 FOR UPDATE|

  @other_id "0192f3a0-7b1e-7c2d-9a4b-1f2e3d4c5b6b"

  # The entity id spelling of @other_id, the same number.
  @other_id_short "02y9GOZb4QYpMlaccFSmK3"

  @remove_by_id_in_cte_sql ~s|WITH removed AS (DELETE FROM "hologram_data"."test_fixtures_entity_module1" WHERE "id" = $1 RETURNING "id") SELECT count(*) AS "count" FROM removed|

  @unlock_msg "DB.sql/3 cannot release an advisory lock - the read's rollback would not undo the " <>
                "release, and the lock belongs to whatever took it on that connection."

  defp count_by_id(id) do
    {:ok, %Postgrex.Result{rows: [[count]]}} = Connection.query(@count_by_id_sql, [id])
    count
  end

  defp delete_by_id(id) do
    {:ok, _result} = Connection.query(@delete_by_id_sql, [id])
    :ok
  end

  defp insert_row do
    {:ok, %Postgrex.Result{rows: [[id]]}} = Connection.query(@insert_returning_id_sql)
    id
  end

  # Asked from another process, so on another connection: a session never waits on its own lock. A
  # lock this takes ends with the statement.
  defp lock_free?(key) do
    fn ->
      {:ok, %Postgrex.Result{rows: [[free?]]}} =
        Connection.query("SELECT pg_try_advisory_xact_lock($1)", [key])

      free?
    end
    |> Task.async()
    |> Task.await()
  end

  defp read_only_message(server_message) do
    "DB.sql/3 can only read data, and this statement writes it (PostgreSQL: #{server_message}). " <>
      "Use DB.create/1, DB.update/3 or DB.delete/2 to write, so that the change reaches the sync " <>
      "and the clients."
  end

  # One side of a crossed pair: takes its own lock, waits for the other side to take its own, then
  # asks for the other side's. Answers what that read returned and whether its own lock was free
  # afterwards.
  defp cross_locks(own_key, other_key, test_pid) do
    Task.async(fn ->
      {:ok, outcome} =
        Connection.transaction(fn ->
          {:ok, _result} = run("SELECT pg_advisory_xact_lock($1)", [own_key], [])
          send(test_pid, {:locked, self()})

          receive do
            :cross -> :ok
          end

          answer = run("SELECT pg_advisory_xact_lock($1)", [other_key], [])

          {answer, lock_free?(own_key)}
        end)

      outcome
    end)
  end

  # Runs the function while another connection holds the lock.
  defp with_lock_held(key, fun) do
    test_pid = self()

    holder =
      Task.async(fn ->
        Connection.transaction(fn ->
          {:ok, _result} = Connection.query("SELECT pg_advisory_xact_lock($1)", [key])
          send(test_pid, :locked)

          receive do
            :finish -> :ok
          end
        end)
      end)

    assert_receive :locked, 5_000

    try do
      fun.()
    after
      send(holder.pid, :finish)
      Task.await(holder)
    end
  end

  describe "run/3" do
    test "returns the columns and rows of a select with params" do
      assert run(~s|SELECT $1::int8 + 1 AS "sum"|, [41], []) ==
               {:ok, %{columns: ["sum"], rows: [[42]]}}
    end

    test "returns empty columns and rows for a statement with no result set" do
      assert run("SET LOCAL statement_timeout = '5s'", [], []) == {:ok, %{columns: [], rows: []}}
    end

    test "sees the enclosing transaction's uncommitted rows" do
      result =
        Connection.transaction(fn ->
          id = insert_row()

          assert run(@count_by_id_sql, [id], []) == {:ok, %{columns: ["count"], rows: [[1]]}}

          Connection.rollback(:done)
        end)

      assert result == {:error, :done}
    end

    test "leaves the enclosing transaction writable" do
      {:ok, id} =
        Connection.transaction(fn ->
          {:ok, _result} = run(~s|SELECT 1 AS "one"|, [], [])
          insert_row()
        end)

      assert count_by_id(id) == 1

      delete_by_id(id)
    end

    test "leaves the enclosing transaction usable after a refused write" do
      {:ok, id} =
        Connection.transaction(fn ->
          assert {:error, %DatabaseError{code: :read_only_sql_transaction}} =
                   run(@insert_returning_id_sql, [], [])

          insert_row()
        end)

      assert count_by_id(id) == 1

      delete_by_id(id)
    end

    test "leaves the enclosing transaction usable after a statement error" do
      {:ok, id} =
        Connection.transaction(fn ->
          assert {:error, %DatabaseError{code: :undefined_table}} =
                   run("SELECT * FROM nonexistent_table", [], [])

          insert_row()
        end)

      assert count_by_id(id) == 1

      delete_by_id(id)
    end

    test "decodes a uuid column to the canonical id string" do
      assert run(~s|SELECT '#{@id}'::uuid AS "id"|, [], []) ==
               {:ok, %{columns: ["id"], rows: [[@id]]}}
    end

    test "decodes the elements of a uuid array column" do
      assert run(~s|SELECT ARRAY['#{@id}'::uuid, NULL, '#{@other_id}'::uuid] AS "ids"|, [], []) ==
               {:ok, %{columns: ["ids"], rows: [[[@id, nil, @other_id]]]}}
    end

    test "decodes the elements of a multidimensional uuid array column" do
      statement = ~s|SELECT ARRAY[['#{@id}'::uuid], ['#{@other_id}'::uuid]] AS "ids"|

      assert run(statement, [], []) == {:ok, %{columns: ["ids"], rows: [[[[@id], [@other_id]]]]}}
    end

    test "decodes a null uuid column as nil" do
      assert run(~s|SELECT NULL::uuid AS "id"|, [], []) ==
               {:ok, %{columns: ["id"], rows: [[nil]]}}
    end

    # The conversion goes by the column's type, so 16 bytes that would decode as a uuid stay bytes.
    test "leaves a 16-byte bytea column as a binary" do
      bytes = Codec.encode(@id, :uuid)

      assert run(~s|SELECT $1::bytea AS "bytes"|, [bytes], []) ==
               {:ok, %{columns: ["bytes"], rows: [[bytes]]}}
    end

    test "leaves a uuid-shaped text param and column as text" do
      assert run(~s|SELECT $1::text AS "id"|, [@id], []) ==
               {:ok, %{columns: ["id"], rows: [[@id]]}}
    end

    test "encodes a canonical id string for a uuid param" do
      assert run(~s|SELECT $1::uuid = '#{@id}'::uuid AS "same"|, [@id], []) ==
               {:ok, %{columns: ["same"], rows: [[true]]}}
    end

    test "encodes an entity id string for a uuid param" do
      assert run(~s|SELECT $1::uuid = '#{@id}'::uuid AS "same"|, [@id_short], []) ==
               {:ok, %{columns: ["same"], rows: [[true]]}}
    end

    test "decodes a uuid column given an entity id param to the 36-character form" do
      assert run(~s|SELECT $1::uuid AS "id"|, [@id_short], []) ==
               {:ok, %{columns: ["id"], rows: [[@id]]}}
    end

    test "matches the same row with a uuid param in either spelling" do
      short_id = Entity.generate_id()
      id = Entity.id_to_uuid(short_id)
      bytes = Codec.encode(id, :uuid)

      {:ok, _result} = Connection.query(@insert_given_id_sql, [bytes])

      statement =
        ~s|SELECT "id" FROM "hologram_data"."test_fixtures_entity_module1" WHERE "id" = $1|

      assert run(statement, [id], []) == {:ok, %{columns: ["id"], rows: [[id]]}}
      assert run(statement, [short_id], []) == {:ok, %{columns: ["id"], rows: [[id]]}}

      delete_by_id(bytes)
    end

    test "encodes the elements of a uuid array param mixing both spellings" do
      assert run(~s|SELECT $1::uuid[] AS "ids"|, [[@id_short, nil, @other_id]], []) ==
               {:ok, %{columns: ["ids"], rows: [[[@id, nil, @other_id]]]}}

      assert run(~s|SELECT $1::uuid[] AS "ids"|, [[[@id], [@other_id_short]]], []) ==
               {:ok, %{columns: ["ids"], rows: [[[[@id], [@other_id]]]]}}
    end

    test "encodes the elements of a uuid array param" do
      assert run(~s|SELECT $1::uuid[] AS "ids"|, [[@id, nil, @other_id]], []) ==
               {:ok, %{columns: ["ids"], rows: [[[@id, nil, @other_id]]]}}
    end

    test "encodes the elements of a multidimensional uuid array param" do
      assert run(~s|SELECT $1::uuid[] AS "ids"|, [[[@id], [@other_id]]], []) ==
               {:ok, %{columns: ["ids"], rows: [[[[@id], [@other_id]]]]}}
    end

    test "passes a 16-byte binary for a uuid param through" do
      assert run(~s|SELECT $1::uuid AS "id"|, [Codec.encode(@id, :uuid)], []) ==
               {:ok, %{columns: ["id"], rows: [[@id]]}}
    end

    test "passes a nil uuid param through" do
      assert run(~s|SELECT $1::uuid AS "id"|, [nil], []) ==
               {:ok, %{columns: ["id"], rows: [[nil]]}}
    end

    test "runs the statement under a fifteen-second timeout by default" do
      assert run(~s|SELECT current_setting('statement_timeout') AS "timeout"|, [], []) ==
               {:ok, %{columns: ["timeout"], rows: [["15s"]]}}
    end

    test "runs the statement under the given timeout" do
      assert run(~s|SELECT current_setting('statement_timeout') AS "timeout"|, [],
               timeout: 60_000
             ) ==
               {:ok, %{columns: ["timeout"], rows: [["1min"]]}}
    end

    test "runs the statement with no timeout for :infinity" do
      assert run(~s|SELECT current_setting('statement_timeout') AS "timeout"|, [],
               timeout: :infinity
             ) ==
               {:ok, %{columns: ["timeout"], rows: [["0"]]}}
    end

    test "runs the statement under the largest timeout PostgreSQL accepts" do
      statement = ~s|SELECT current_setting('statement_timeout') AS "timeout"|

      assert run(statement, [], timeout: 2_147_483_647) ==
               {:ok, %{columns: ["timeout"], rows: [["2147483647ms"]]}}
    end

    # A driver deadline on the transaction the read opens would close the connection when it fires,
    # so the statement timeout is the one bound. The calling process's default driver timeout is
    # shorter than the statement here, and the read still answers.
    test "runs past the calling process's driver timeout" do
      result = Connection.with_timeout(50, fn -> run("SELECT pg_sleep(0.2)", [], []) end)

      assert result == {:ok, %{columns: ["pg_sleep"], rows: [[:void]]}}
    end

    test "leaves the enclosing transaction's statement timeout as it was" do
      result =
        Connection.transaction(fn ->
          statement = "SELECT current_setting('statement_timeout')"

          {:ok, %Postgrex.Result{rows: [[timeout_before]]}} = Connection.query(statement)

          {:error, %DatabaseError{code: :query_canceled}} =
            run("SELECT pg_sleep(1)", [], timeout: 50)

          {:ok, %Postgrex.Result{rows: [[timeout_after]]}} = Connection.query(statement)

          Connection.rollback({timeout_before, timeout_after})
        end)

      assert {:error, {timeout, timeout}} = result
    end

    test "leaves the enclosing transaction usable after a cancelled statement" do
      {:ok, id} =
        Connection.transaction(fn ->
          assert {:error, %DatabaseError{code: :query_canceled}} =
                   run("SELECT pg_sleep(1)", [], timeout: 50)

          insert_row()
        end)

      assert count_by_id(id) == 1

      delete_by_id(id)
    end

    test "leaves the enclosing transaction usable after a param that does not fit" do
      {:ok, id} =
        Connection.transaction(fn ->
          assert_error MisuseError,
                       "DB.sql/3 got 0 params for a statement with 1 placeholder",
                       fn -> run(~s|SELECT $1::uuid AS "id"|, [], []) end

          insert_row()
        end)

      assert count_by_id(id) == 1

      delete_by_id(id)
    end

    test "leaves the enclosing transaction usable after a param of another type" do
      expected_msg =
        "a param of DB.sql/3 does not fit the type of its placeholder in the statement - " <>
          ~s(Postgrex expected an integer in -9223372036854775808..9223372036854775807, got ) <>
          ~s("x". Please make sure the value you are passing matches the definition in your ) <>
          "table or in your query or convert the value accordingly."

      {:ok, id} =
        Connection.transaction(fn ->
          assert_error MisuseError, expected_msg, fn ->
            run(~s|SELECT $1::int8 AS "n"|, ["x"], [])
          end

          insert_row()
        end)

      assert count_by_id(id) == 1

      delete_by_id(id)
    end

    test "holds a transaction-level advisory lock until the enclosing transaction ends" do
      key = 175_001

      {:ok, free_inside?} =
        Connection.transaction(fn ->
          assert run("SELECT pg_advisory_xact_lock($1)", [key], []) ==
                   {:ok, %{columns: ["pg_advisory_xact_lock"], rows: [[:void]]}}

          lock_free?(key)
        end)

      refute free_inside?
      assert lock_free?(key)
    end

    test "holds a shared transaction-level advisory lock" do
      key = 175_002

      {:ok, free_inside?} =
        Connection.transaction(fn ->
          {:ok, _result} = run("SELECT pg_advisory_xact_lock_shared($1)", [key], [])
          lock_free?(key)
        end)

      refute free_inside?
      assert lock_free?(key)
    end

    test "holds a transaction-level advisory lock taken with try" do
      key = 175_003

      {:ok, free_inside?} =
        Connection.transaction(fn ->
          assert run(~s|SELECT pg_try_advisory_xact_lock($1) AS "taken"|, [key], []) ==
                   {:ok, %{columns: ["taken"], rows: [[true]]}}

          lock_free?(key)
        end)

      refute free_inside?
      assert lock_free?(key)
    end

    test "holds a shared transaction-level advisory lock taken with try" do
      key = 175_004

      {:ok, free_inside?} =
        Connection.transaction(fn ->
          {:ok, _result} = run("SELECT pg_try_advisory_xact_lock_shared($1)", [key], [])
          lock_free?(key)
        end)

      refute free_inside?
      assert lock_free?(key)
    end

    test "holds a transaction-level advisory lock named schema-qualified, in any case" do
      key = 175_005

      {:ok, free_inside?} =
        Connection.transaction(fn ->
          {:ok, _result} = run("SELECT PG_CATALOG.PG_ADVISORY_XACT_LOCK($1)", [key], [])
          lock_free?(key)
        end)

      refute free_inside?
      assert lock_free?(key)
    end

    test "keeps the lock and leaves the enclosing transaction writable" do
      key = 175_006

      {:ok, {id, free_inside?}} =
        Connection.transaction(fn ->
          {:ok, _result} = run("SELECT pg_advisory_xact_lock($1)", [key], [])
          id = insert_row()

          {id, lock_free?(key)}
        end)

      refute free_inside?
      assert count_by_id(id) == 1

      delete_by_id(id)
    end

    test "keeps the lock and leaves the enclosing transaction's statement timeout as it was" do
      key = 175_007

      result =
        Connection.transaction(fn ->
          statement = "SELECT current_setting('statement_timeout')"

          {:ok, _result} = Connection.query("SET LOCAL statement_timeout = '7s'")
          {:ok, _result} = run("SELECT pg_advisory_xact_lock($1)", [key], timeout: 60_000)
          {:ok, %Postgrex.Result{rows: [[timeout]]}} = Connection.query(statement)

          Connection.rollback({timeout, lock_free?(key)})
        end)

      assert result == {:error, {"7s", false}}
    end

    test "keeps an earlier lock and gives back the lock of a statement that fails" do
      earlier_key = 175_008
      failed_key = 175_017

      {:ok, {earlier_free?, failed_free?}} =
        Connection.transaction(fn ->
          {:ok, _result} = run("SELECT pg_advisory_xact_lock($1)", [earlier_key], [])

          assert {:error, %DatabaseError{code: :division_by_zero}} =
                   run(
                     "SELECT pg_advisory_xact_lock($1), 1 / (random() * 0)::int",
                     [failed_key],
                     []
                   )

          {lock_free?(earlier_key), lock_free?(failed_key)}
        end)

      refute earlier_free?
      assert failed_free?
    end

    test "keeps an earlier lock when a write beside a later lock is refused" do
      earlier_key = 175_009

      statement =
        "WITH added AS (#{@insert_returning_id_sql}) " <>
          "SELECT pg_advisory_xact_lock($1), (SELECT count(*) FROM added)"

      {:ok, earlier_free?} =
        Connection.transaction(fn ->
          {:ok, _result} = run("SELECT pg_advisory_xact_lock($1)", [earlier_key], [])

          assert {:error, %DatabaseError{code: :read_only_sql_transaction}} =
                   run(statement, [175_018], [])

          lock_free?(earlier_key)
        end)

      refute earlier_free?
    end

    test "gives the lock back when the nested transaction it was taken in rolls back" do
      key = 175_010

      {:ok, free_after_nested?} =
        Connection.transaction(fn ->
          {:error, :undone} =
            Connection.transaction(fn ->
              {:ok, _result} = run("SELECT pg_advisory_xact_lock($1)", [key], [])
              refute lock_free?(key)

              Connection.rollback(:undone)
            end)

          lock_free?(key)
        end)

      assert free_after_nested?
    end

    test "answers a wait past the timeout as a cancelled read and keeps an earlier lock" do
      earlier_key = 175_021
      held_key = 175_011

      {:ok, {id, earlier_free?}} =
        with_lock_held(held_key, fn ->
          Connection.transaction(fn ->
            {:ok, _result} = run("SELECT pg_advisory_xact_lock($1)", [earlier_key], [])

            assert {:error, %DatabaseError{code: :query_canceled}} =
                     run("SELECT pg_advisory_xact_lock($1)", [held_key], timeout: 50)

            id = insert_row()

            {id, lock_free?(earlier_key)}
          end)
        end)

      refute earlier_free?
      assert count_by_id(id) == 1

      delete_by_id(id)
    end

    test "answers false for a try on a taken lock and keeps an earlier lock" do
      earlier_key = 175_022
      held_key = 175_023

      {:ok, earlier_free?} =
        with_lock_held(held_key, fn ->
          Connection.transaction(fn ->
            {:ok, _result} = run("SELECT pg_advisory_xact_lock($1)", [earlier_key], [])

            assert run(~s|SELECT pg_try_advisory_xact_lock($1) AS "taken"|, [held_key], []) ==
                     {:ok, %{columns: ["taken"], rows: [[false]]}}

            lock_free?(earlier_key)
          end)
        end)

      refute earlier_free?
    end

    # PostgreSQL picks the victim by whose deadlock check first sees the whole cycle, which timing
    # decides, so either side may be the one answered with the error.
    test "answers one side of a deadlock over a lock with an error, keeping its earlier lock" do
      first_key = 175_015
      second_key = 175_016

      first = cross_locks(first_key, second_key, self())
      second = cross_locks(second_key, first_key, self())

      assert_receive {:locked, first_pid}, 5_000
      assert_receive {:locked, second_pid}, 5_000

      send(first_pid, :cross)
      send(second_pid, :cross)

      outcomes = Task.await_many([first, second], 10_000)

      assert Enum.count(outcomes, fn {answer, _own_free?} ->
               match?({:error, %DatabaseError{code: :deadlock_detected}}, answer)
             end) == 1

      assert Enum.count(outcomes, fn {answer, _own_free?} -> match?({:ok, _result}, answer) end) ==
               1

      assert Enum.all?(outcomes, fn {_answer, own_free?} -> own_free? == false end)
    end

    test "returns an error with no code when a wait for a lock passes the enclosing transaction's deadline" do
      earlier_key = 175_019
      held_key = 175_020

      with_lock_held(held_key, fn ->
        capture_log(fn ->
          assert_raise DBConnection.ConnectionError, fn ->
            Connection.transaction(
              fn ->
                {:ok, _result} = run("SELECT pg_advisory_xact_lock($1)", [earlier_key], [])
                refute lock_free?(earlier_key)

                send(self(), {:answer, run("SELECT pg_advisory_xact_lock($1)", [held_key], [])})
              end,
              timeout: 2_000
            )
          end
        end)

        assert_received {:answer, {:error, %DatabaseError{code: nil}}}
      end)
    end

    test "raises on a transaction-level advisory lock outside a transaction" do
      expected_msg =
        "DB.sql/3 cannot hold a transaction-level advisory lock outside a transaction - the " <>
          "lock would end with the read. Call it inside DB.transaction/2."

      assert_error MisuseError, expected_msg, fn ->
        run("SELECT pg_advisory_xact_lock(1378)", [], [])
      end
    end

    test "allows a lock function name inside a param" do
      assert run(~s|SELECT $1::text AS "text"|, ["pg_advisory_lock(1378)"], []) ==
               {:ok, %{columns: ["text"], rows: [["pg_advisory_lock(1378)"]]}}
    end

    test "refuses an insert with Hologram's message" do
      id = Codec.encode(Entity.generate_id(), :id)

      assert run(@insert_given_id_sql, [id], []) ==
               {:error,
                %DatabaseError{
                  code: :read_only_sql_transaction,
                  message: read_only_message("cannot execute INSERT in a read-only transaction")
                }}

      assert count_by_id(id) == 0
    end

    # A check on the statement's first word would let this one through: the write sits inside
    # the CTE of a SELECT, and PostgreSQL's message names the SELECT.
    test "refuses a write hidden in a CTE" do
      id = insert_row()

      assert run(@remove_by_id_in_cte_sql, [id], []) ==
               {:error,
                %DatabaseError{
                  code: :read_only_sql_transaction,
                  message: read_only_message("cannot execute SELECT in a read-only transaction")
                }}

      assert count_by_id(id) == 1

      delete_by_id(id)
    end

    test "refuses a row lock" do
      id = insert_row()

      assert run(@lock_by_id_sql, [id], []) ==
               {:error,
                %DatabaseError{
                  code: :read_only_sql_transaction,
                  message:
                    read_only_message(
                      "cannot execute SELECT FOR UPDATE in a read-only transaction"
                    )
                }}

      delete_by_id(id)
    end

    test "returns a statement error with the server's whole text" do
      assert run("SELECT * FROM nonexistent_table", [], []) ==
               {:error,
                %DatabaseError{
                  code: :undefined_table,
                  message:
                    ~s|ERROR 42P01 (undefined_table) relation "nonexistent_table" does not exist| <>
                      "\n\n    query: SELECT * FROM nonexistent_table"
                }}
    end

    test "cancels a statement past its timeout" do
      assert run("SELECT pg_sleep(1)", [], timeout: 50) ==
               {:error,
                %DatabaseError{
                  code: :query_canceled,
                  message:
                    "ERROR 57014 (query_canceled) canceling statement due to statement timeout"
                }}
    end

    test "returns an error with no code when the driver can't handle a type" do
      {result, _log} = with_log(fn -> run("SELECT '$.a'::jsonpath", [], []) end)

      assert {:error, %DatabaseError{code: nil, message: "type `jsonpath` can not" <> _rest}} =
               result
    end

    test "returns an error with no code when the pool turns the checkout away" do
      assert {:error, %DatabaseError{code: nil, message: message}} =
               run_on_refusing_pool(fn -> run("SELECT 1", [], []) end)

      assert message =~ "connection not available"
    end

    test "returns an error when a statement of the enclosing transaction failed before" do
      result =
        Connection.transaction(fn ->
          {:error, _error} = Connection.query("SELECT 1 / 0")
          Connection.rollback(run("SELECT 1", [], []))
        end)

      assert {:error, {:error, %DatabaseError{code: :in_failed_sql_transaction}}} = result
    end

    test "raises on fewer params than placeholders" do
      assert_error MisuseError,
                   "DB.sql/3 got 0 params for a statement with 1 placeholder",
                   fn ->
                     run(~s|SELECT $1::uuid AS "id"|, [], [])
                   end
    end

    test "raises on more params than placeholders" do
      assert_error MisuseError,
                   "DB.sql/3 got 3 params for a statement with 2 placeholders",
                   fn ->
                     run(~s|SELECT $1::uuid AS "a", $2::uuid AS "b"|, [@id, @other_id, @id], [])
                   end
    end

    test "raises on a string that is not a canonical id for a uuid param" do
      expected_msg =
        "a param of DB.sql/3 does not fit the type of its placeholder in the statement - " <>
          ~s(Postgrex expected a binary of 16 bytes, got "not-an-id". Please make sure the ) <>
          "value you are passing matches the definition in your table or in your query or " <>
          "convert the value accordingly."

      assert_error MisuseError, expected_msg, fn ->
        run(~s|SELECT $1::uuid AS "id"|, ["not-an-id"], [])
      end
    end

    test "raises on a param of another type than its placeholder" do
      expected_msg =
        "a param of DB.sql/3 does not fit the type of its placeholder in the statement - " <>
          ~s(Postgrex expected an integer in -9223372036854775808..9223372036854775807, got ) <>
          ~s("x". Please make sure the value you are passing matches the definition in your ) <>
          "table or in your query or convert the value accordingly."

      assert_error MisuseError, expected_msg, fn ->
        run(~s|SELECT $1::int8 AS "n"|, ["x"], [])
      end
    end

    test "raises on an unknown option" do
      assert_error MisuseError,
                   "unknown option :timeot for DB.sql/3 - the one option is :timeout",
                   fn -> run(~s|SELECT 1 AS "one"|, [], timeot: 5_000) end
    end

    # PostgreSQL reads a zero statement timeout as no limit.
    test "raises on a zero timeout" do
      assert_error MisuseError,
                   "invalid timeout 0 for DB.sql/3 - give a positive number of milliseconds up to 2147483647, or :infinity",
                   fn -> run(~s|SELECT 1 AS "one"|, [], timeout: 0) end
    end

    test "raises on a timeout that is not an integer" do
      assert_error MisuseError,
                   ~s(invalid timeout "5s" for DB.sql/3 - give a positive number of milliseconds up to 2147483647, or :infinity),
                   fn -> run(~s|SELECT 1 AS "one"|, [], timeout: "5s") end
    end

    # PostgreSQL stores the statement timeout as a 32-bit integer, so a larger value would fail the
    # statement that sets it rather than the call.
    test "raises on a timeout above the largest PostgreSQL accepts" do
      assert_error MisuseError,
                   "invalid timeout 2147483648 for DB.sql/3 - give a positive number of milliseconds up to 2147483647, or :infinity",
                   fn -> run(~s|SELECT 1 AS "one"|, [], timeout: 2_147_483_648) end
    end

    # A session-level lock outlives the rolled-back read and stays with whichever pooled connection
    # ran it, where the next read cannot release it.
    test "raises on a session-level advisory lock" do
      expected_msg =
        "DB.sql/3 cannot take a session-level advisory lock - it would stay with a pooled " <>
          "connection after the read. Take pg_advisory_xact_lock inside DB.transaction/2 instead."

      assert_error MisuseError, expected_msg, fn ->
        run("SELECT pg_advisory_lock(1378)", [], [])
      end
    end

    test "raises on a shared session-level advisory lock taken with try, in any case" do
      expected_msg =
        "DB.sql/3 cannot take a session-level advisory lock - it would stay with a pooled " <>
          "connection after the read. Take pg_advisory_xact_lock inside DB.transaction/2 instead."

      assert_error MisuseError, expected_msg, fn ->
        run("SELECT PG_TRY_ADVISORY_LOCK_SHARED(1378)", [], [])
      end
    end

    test "raises on an advisory unlock" do
      assert_error MisuseError, @unlock_msg, fn ->
        run("SELECT pg_advisory_unlock(1378)", [], [])
      end
    end

    test "raises on a shared advisory unlock, in any case" do
      assert_error MisuseError, @unlock_msg, fn ->
        run("SELECT PG_ADVISORY_UNLOCK_SHARED(1378)", [], [])
      end
    end

    test "raises on releasing every advisory lock" do
      assert_error MisuseError, @unlock_msg, fn ->
        run("SELECT pg_advisory_unlock_all()", [], [])
      end
    end

    test "leaves a held session-level lock in place when refusing an unlock" do
      key = 175_014

      {:ok, free_after_refusal?} =
        Connection.transaction(fn ->
          {:ok, _result} = Connection.query("SELECT pg_advisory_lock($1)", [key])

          assert_error MisuseError, @unlock_msg, fn ->
            run("SELECT pg_advisory_unlock($1)", [key], [])
          end

          free? = lock_free?(key)
          {:ok, _result} = Connection.query("SELECT pg_advisory_unlock($1)", [key])

          free?
        end)

      refute free_after_refusal?
    end

    test "raises on a named prepared statement behind a comment" do
      expected_msg =
        "DB.sql/3 cannot prepare a named statement - it would stay with a pooled connection " <>
          "after the read. Pass the statement to DB.sql/3 itself, with its params."

      assert_error MisuseError, expected_msg, fn ->
        run("-- the monthly report\nPREPARE report AS SELECT 1", [], [])
      end
    end
  end
end
