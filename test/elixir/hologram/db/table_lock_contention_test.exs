defmodule Hologram.DB.TableLockContentionTest do
  # Locks other sessions wait for and hold, which takes several sessions with transactions of their
  # own.
  #
  # async: false - every test of the tier opens raw sessions beside its scratch connection,
  # several in the contention suites, so the tier's modules run one at a time to keep the
  # server's connection count bounded.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import Hologram.DB.TableLock

  alias Hologram.DB.Connection

  # The setup sets deadlock_timeout, which takes a superuser.
  @moduletag :requires_superuser

  # Holds the write lock of the table, and once told to go on runs the given function, then commits.
  defp hold(scratch_opts, test_pid, table, fun) do
    in_own_transaction(scratch_opts, fn ->
      insert!(table)
      send(test_pid, :holding)

      receive do
        :go_on -> fun.()
      end
    end)
  end

  defp hold_b_then_write_a(scratch_opts, test_pid) do
    hold(scratch_opts, test_pid, "b", fn -> insert!("a") end)
  end

  # Runs the given function in a transaction of a session of its own.
  defp in_own_transaction(scratch_opts, fun) do
    Task.async(fn ->
      {:ok, session} = Postgrex.start_link(scratch_opts)

      route(session, fn -> Connection.transaction(fun) end)
    end)
  end

  defp insert!(table) do
    {:ok, _result} = Connection.query(~s[INSERT INTO "hologram_data"."#{table}" VALUES (1)])

    :ok
  end

  defp lock_timeout do
    {:ok, %{rows: [[lock_timeout]]}} = Connection.query("SHOW lock_timeout")

    lock_timeout
  end

  # What the calling session holds on the tables, weaker locks it took on the way included.
  defp locked_modes do
    for table <- ["a", "b", "c", "d"], into: %{} do
      {table, relation_lock_modes(table)}
    end
  end

  # Sessions started later get it from the database, the scratch one is given it here.
  defp set_deadlock_timeout(scratch, timeout) do
    %Postgrex.Result{rows: [[database]]} =
      Postgrex.query!(scratch, "SELECT quote_ident(current_database())", [])

    Postgrex.query!(scratch, "ALTER DATABASE #{database} SET deadlock_timeout = '#{timeout}'", [])
    Postgrex.query!(scratch, "SET deadlock_timeout = '#{timeout}'", [])
  end

  defp start_locker(scratch_opts, plan) do
    in_own_transaction(scratch_opts, fn -> lock!(plan) end)
  end

  # The locks of the given mode on the tables, held or waited for.
  defp table_locks(scratch, mode) do
    statement = """
    SELECT "c"."relname", "l"."granted"
    FROM pg_catalog.pg_locks "l"
    JOIN pg_catalog.pg_class "c" ON "c"."oid" = "l"."relation"
    JOIN pg_catalog.pg_database "d" ON "d"."oid" = "l"."database"
    WHERE "d"."datname" = current_database()
      AND "c"."relnamespace" = '"hologram_data"'::regnamespace
      AND "l"."mode" = $1
    ORDER BY 1
    """

    Postgrex.query!(scratch, statement, [mode]).rows
  end

  # When the wait for the table that is going on started, by the database's clock in milliseconds.
  # PostgreSQL notes it a moment after the wait shows up.
  defp wait_start(scratch, table) do
    statement = """
    SELECT (extract(epoch FROM "waitstart") * 1000)::float8
    FROM pg_catalog.pg_locks
    WHERE "relation" = $1::text::regclass
      AND NOT "granted"
      AND "waitstart" IS NOT NULL
    """

    case Postgrex.query!(scratch, statement, [~s("hologram_data"."#{table}")]).rows do
      [[started_at]] -> started_at
      [] -> nil
    end
  end

  setup %{scratch: scratch} do
    # The waits below are timed against it.
    set_deadlock_timeout(scratch, "1s")

    Postgrex.query!(scratch, ~s(CREATE SCHEMA "hologram_data"), [])

    for table <- ["a", "b", "c", "d"] do
      Postgrex.query!(scratch, ~s[CREATE TABLE "hologram_data"."#{table}" ("id" int8)], [])
    end

    :ok
  end

  describe "lock!/1" do
    test "runs no query for an empty plan" do
      # Nothing is routed, so a query would meet the pool without an owner and raise.
      assert lock!(%{}) == :ok
    end

    test "locks each table in its mode", %{scratch: scratch} do
      plan = %{
        "a" => :share,
        "b" => :share_row_exclusive,
        "c" => :exclusive,
        "d" => :access_exclusive
      }

      modes =
        route(scratch, fn ->
          {:ok, modes} =
            Connection.transaction(fn ->
              assert lock!(plan) == :ok

              locked_modes()
            end)

          modes
        end)

      assert modes == %{
               "a" => ["ShareLock"],
               "b" => ["ShareRowExclusiveLock"],
               "c" => ["ExclusiveLock"],
               "d" => ["AccessExclusiveLock"]
             }
    end

    test "locks nothing beside the plan", %{scratch: scratch} do
      modes =
        route(scratch, fn ->
          {:ok, modes} =
            Connection.transaction(fn ->
              lock!(%{"b" => :exclusive})

              locked_modes()
            end)

          modes
        end)

      assert modes == %{"a" => [], "b" => ["ExclusiveLock"], "c" => [], "d" => []}
    end

    test "waits for a writer on the only table past the time the further ones get", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      Postgrex.query!(scratch, "BEGIN", [])
      Postgrex.query!(scratch, ~s[INSERT INTO "hologram_data"."a" VALUES (1)], [])

      locker = start_locker(scratch_opts, %{"a" => :share})
      wait_for_blocked_sessions(scratch_opts, 1)

      refute Task.yield(locker, 700)

      Postgrex.query!(scratch, "COMMIT", [])

      assert Task.await(locker) == {:ok, :ok}
    end

    test "finishes beside a session taking the same tables in the other order", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      writer = hold_b_then_write_a(scratch_opts, self())
      assert_receive :holding, 2_000

      log =
        capture_info_log(fn ->
          locker = start_locker(scratch_opts, %{"a" => :exclusive, "b" => :exclusive})

          # Once the wait for b is up, the locker has let a go and waits for b holding nothing.
          wait_until(fn -> table_locks(scratch, "ExclusiveLock") == [["b", false]] end)

          send(writer.pid, :go_on)

          assert Task.await(writer) == {:ok, :ok}
          assert Task.await(locker) == {:ok, :ok}
        end)

      assert [_before, _after] =
               String.split(
                 log,
                 ~s(Hologram: table "b" is in use, starting the table locks again with it first)
               )
    end

    test "gives the further tables one wait in all", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      # A two second wait, which leaves time to look at the locks on a slow machine.
      set_deadlock_timeout(scratch, "4s")

      writer = hold(scratch_opts, self(), "c", fn -> :ok end)
      assert_receive :holding, 2_000

      Postgrex.query!(scratch, "BEGIN", [])
      Postgrex.query!(scratch, ~s[INSERT INTO "hologram_data"."b" VALUES (1)], [])

      locker = start_locker(scratch_opts, %{"a" => :share, "b" => :share, "c" => :share})
      wait_until(fn -> table_locks(scratch, "ShareLock") == [["a", true], ["b", false]] end)
      wait_until(fn -> wait_start(scratch, "b") end)
      b_wait_start = wait_start(scratch, "b")

      refute Task.yield(locker, 1_000)

      # Still the first wait for b, not the one it starts again with.
      assert wait_start(scratch, "b") == b_wait_start

      Postgrex.query!(scratch, "COMMIT", [])

      wait_until(fn ->
        table_locks(scratch, "ShareLock") == [["a", true], ["b", true], ["c", false]]
      end)

      # It starts again with c once the rest of the two seconds is up. A wait of c's own would make
      # it three.
      wait_until(fn -> table_locks(scratch, "ShareLock") == [["c", false]] end)
      wait_until(fn -> wait_start(scratch, "c") end)
      assert wait_start(scratch, "c") - b_wait_start < 2_900

      send(writer.pid, :go_on)

      assert Task.await(writer) == {:ok, :ok}
      assert Task.await(locker) == {:ok, :ok}
    end

    test "starts again each time a further table stays busy, and logs the first time only", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      writer = hold_b_then_write_a(scratch_opts, self())
      assert_receive :holding, 2_000

      log =
        capture_info_log(fn ->
          locker = start_locker(scratch_opts, %{"a" => :share, "b" => :share})
          wait_until(fn -> table_locks(scratch, "ShareLock") == [["b", false]] end)

          # The locker holds nothing, so a is free to write.
          Postgrex.query!(scratch, "BEGIN", [])
          Postgrex.query!(scratch, ~s[INSERT INTO "hologram_data"."a" VALUES (1)], [])

          # The writer lets b go, and the locker finds a busy.
          send(writer.pid, :go_on)
          assert Task.await(writer) == {:ok, :ok}
          wait_until(fn -> table_locks(scratch, "ShareLock") == [["a", false]] end)

          # It let b go again, or this would wait for it.
          Postgrex.query!(scratch, ~s[INSERT INTO "hologram_data"."b" VALUES (1)], [])
          Postgrex.query!(scratch, "COMMIT", [])

          assert Task.await(locker) == {:ok, :ok}
        end)

      assert [_before, _after] = String.split(log, "is in use")
      assert log =~ ~s(table "b" is in use)
    end

    test "locks free tables that take longer than the time they get", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      set_deadlock_timeout(scratch, "1ms")

      plan = Map.new(1..500, fn number -> {"t#{number}", :share} end)

      creates =
        Enum.map_join(plan, ";", fn {table, _mode} ->
          ~s[CREATE TABLE "hologram_data"."#{table}" ("id" int8)]
        end)

      Postgrex.query!(scratch, "DO $$ BEGIN #{creates}; END $$", [])

      log =
        capture_info_log(fn ->
          locker = start_locker(scratch_opts, plan)

          assert Task.await(locker, 30_000) == {:ok, :ok}
        end)

      refute log =~ "is in use"
    end

    test "starts again with a busy table when there is no time to wait for it", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      set_deadlock_timeout(scratch, "1ms")

      Postgrex.query!(scratch, "BEGIN", [])
      Postgrex.query!(scratch, ~s[INSERT INTO "hologram_data"."b" VALUES (1)], [])

      locker = start_locker(scratch_opts, %{"a" => :share, "b" => :share})
      wait_until(fn -> table_locks(scratch, "ShareLock") == [["b", false]] end)

      Postgrex.query!(scratch, "COMMIT", [])

      assert Task.await(locker) == {:ok, :ok}
    end

    test "leaves lock_timeout as it was", %{scratch: scratch, scratch_opts: scratch_opts} do
      plan = %{"a" => :share, "b" => :share, "c" => :share}

      writer = hold_b_then_write_a(scratch_opts, self())
      assert_receive :holding, 2_000

      locker =
        in_own_transaction(scratch_opts, fn ->
          {:ok, _result} = Connection.query("SET lock_timeout = '7s'")
          lock!(plan)

          lock_timeout()
        end)

      # It starts again with b.
      wait_until(fn -> table_locks(scratch, "ShareLock") == [["b", false]] end)

      send(writer.pid, :go_on)

      assert Task.await(writer) == {:ok, :ok}
      assert Task.await(locker) == {:ok, "7s"}
    end

    test "raises the timeout of the first table", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      writer = hold_b_then_write_a(scratch_opts, self())
      assert_receive :holding, 2_000

      route(scratch, fn ->
        {:ok, _result} = Connection.query("SET lock_timeout = '50ms'")

        assert_raise MatchError, ~r/lock_not_available/, fn ->
          Connection.transaction(fn -> lock!(%{"b" => :share, "c" => :share}) end)
        end
      end)

      send(writer.pid, :go_on)
      assert Task.await(writer) == {:ok, :ok}
    end

    test "raises any other error, on the first table and on a further one", %{scratch: scratch} do
      route(scratch, fn ->
        for plan <- [%{"0" => :share, "a" => :share}, %{"a" => :share, "z" => :share}] do
          assert_raise MatchError, ~r/undefined_table/, fn ->
            Connection.transaction(fn -> lock!(plan) end)
          end
        end
      end)
    end
  end
end
