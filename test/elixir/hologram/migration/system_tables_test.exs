defmodule Hologram.Migration.SystemTablesTest do
  # A deploy meeting a database whose hologram_system tables are at another layout than the one
  # its Hologram runs. Through real boots, since a boot reads the marker before it takes the
  # migration lock and treats whatever it can't read there as something to do (see
  # Hologram.Migrator.up_to_date?/3) - only a committed marker shows what the boot makes of it.
  #
  # async: false - every test of the tier opens raw sessions beside its scratch connection,
  # several in the contention suites, so the tier's modules run one at a time to keep the
  # server's connection count bounded.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import Hologram.Migrator

  alias Hologram.DB.Connection
  alias Hologram.DB.Oplog
  alias Hologram.DB.SchemaReconciler
  alias Hologram.Entity.Model
  alias Hologram.Test.Fixtures.DB.SystemLayout1

  @context %{
    otp_app: "hologram",
    env: "test",
    hologram_version: "0.5.0"
  }

  # An upgrade step standing in for a later release's, creating a table that fails if it runs
  # again.
  @probe_step {2, [~s{CREATE TABLE "hologram_system"."upgrade_probe" ("id" integer)}]}

  # An index step standing in for a later release's, on the probe step's table.
  @index_step {3,
               {:index, %{table: "upgrade_probe", name: "upgrade_probe_id_$idx", columns: ["id"]}}}

  # The definition PostgreSQL gives the index step's index: a plain btree, not unique.
  @index_def ~s[CREATE INDEX "upgrade_probe_id_$idx" ON hologram_system.upgrade_probe USING btree (id)]

  # The index step's index: its OID, definition and validity, or nil when there's none.
  defp index_info do
    statement = """
    SELECT i."indexrelid"::int8, pg_catalog.pg_get_indexdef(i."indexrelid"), i."indisvalid"
    FROM pg_catalog.pg_index i
    WHERE i."indexrelid" = pg_catalog.to_regclass('"hologram_system"."upgrade_probe_id_$idx"')
    """

    case Connection.query(statement) do
      {:ok, %{rows: []}} ->
        nil

      {:ok, %{rows: [[oid, definition, valid?]]}} ->
        %{oid: oid, definition: definition, valid?: valid?}
    end
  end

  # A database claimed for migrations by v0.13.0, at layout 1.
  defp claim_at_layout_1 do
    {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_system"))
    {:ok, _result} = Connection.query(~s(CREATE SCHEMA "hologram_data"))

    Enum.each(SystemLayout1.statements(), fn statement ->
      {:ok, _result} = Connection.query(statement)
    end)

    SchemaReconciler.write_marker(%{
      otp_app: "hologram",
      env: "test",
      managed_by: "migrations",
      system_schema_version: 1
    })
  end

  defp migration(version, ops) do
    %{version: version, path: "app/migrations/#{version}.ex", ops: ops}
  end

  defp probe_exists? do
    statement = ~s{SELECT to_regclass('"hologram_system"."upgrade_probe"') IS NOT NULL}
    {:ok, %{rows: [[exists?]]}} = Connection.query(statement)

    exists?
  end

  defp set_system_schema_version(version) do
    statement = ~s(UPDATE "hologram_system"."database" SET "system_schema_version" = $1)
    {:ok, _result} = Connection.query(statement, [version])
  end

  # A boot on a session of its own, held at the gate until every one of them is connected - so the
  # race is between two nodes that really do arrive together.
  defp start_booter(chain, model, context, scratch_opts, test_pid) do
    Task.async(fn ->
      {:ok, session} = Postgrex.start_link(scratch_opts)

      send(test_pid, {:ready, self()})

      receive do
        :go -> :ok
      end

      route(session, fn -> run(chain, model, context) end)
    end)
  end

  # A database an earlier boot claimed and brought up to date, at layout 1 whatever steps the
  # running Hologram has.
  setup %{scratch: scratch} do
    create =
      migration("20260813091522000", [
        %{op: :create_entity_type, entity_type: MyApp.Task, line: 3}
      ])

    model = Model.fold(Model.empty(), create.ops)

    route(scratch, fn -> :ok = run([create], model, Map.put(@context, :system_upgrades, [])) end)

    [chain: [create], model: model]
  end

  describe "run/3" do
    test "upgrades the system tables of a database at an older layout", %{
      chain: chain,
      model: model,
      scratch: scratch
    } do
      route(scratch, fn ->
        context = Map.put(@context, :system_upgrades, [@probe_step])

        log = capture_info_log(fn -> assert run(chain, model, context) == :ok end)

        assert probe_exists?()
        assert SchemaReconciler.read_marker().system_schema_version == 2
        assert log =~ "Hologram: upgraded the system tables to layout version 2"

        # The next boot finds the layout current, so the step's CREATE TABLE doesn't run again.
        assert run(chain, model, context) == :ok
      end)
    end

    test "upgrades once across two boots racing for it", %{
      chain: chain,
      model: model,
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      test_pid = self()
      context = Map.put(@context, :system_upgrades, [@probe_step])

      booters =
        Enum.map(1..2, fn _index ->
          start_booter(chain, model, context, scratch_opts, test_pid)
        end)

      Enum.each(booters, fn _booter -> assert_receive {:ready, _pid}, 5_000 end)
      Enum.each(booters, fn booter -> send(booter.pid, :go) end)

      # The one that takes the lock second finds the step done inside it, rather than failing on a
      # table that already exists. Both reach the lock in practice: a boot that looked only after
      # the other committed would skip it, which passes too, so the race is only as sharp as the
      # gate makes it.
      assert Task.await_many(booters, 30_000) == [:ok, :ok]

      route(scratch, fn ->
        assert probe_exists?()
        assert SchemaReconciler.read_marker().system_schema_version == 2
      end)
    end

    test "keeps the steps before one the database refuses, naming its version", %{
      chain: chain,
      model: model,
      scratch: scratch
    } do
      route(scratch, fn ->
        # Each step commits on its own, so step 2 stays recorded and logged when step 3 is refused.
        context = Map.put(@context, :system_upgrades, [@probe_step, {3, ["SELECT 1 / 0"]}])

        log =
          capture_info_log(fn ->
            assert_error RuntimeError,
                         "upgrading the system tables to layout version 3 failed - " <>
                           "ERROR 22012 (division_by_zero) division by zero",
                         fn -> run(chain, model, context) end
          end)

        assert probe_exists?()
        assert SchemaReconciler.read_marker().system_schema_version == 2
        assert log =~ "Hologram: upgraded the system tables to layout version 2"
        refute log =~ "layout version 3"
      end)
    end

    test "refuses to boot a database a newer Hologram claimed or upgraded", %{
      chain: chain,
      model: model,
      scratch: scratch
    } do
      route(scratch, fn ->
        set_system_schema_version(3)

        expected_msg =
          "the configured database's system tables are at layout version 3, from a newer " <>
            "Hologram - this Hologram knows layout versions up to 2 - upgrade Hologram or " <>
            "point the config at another database"

        assert_error RuntimeError, expected_msg, fn ->
          run(chain, model, Map.put(@context, :system_upgrades, [{2, []}]))
        end
      end)
    end
  end

  describe "run/3 with an index step" do
    # The probe step's table exists and the marker is at 2, so the index step is the one pending.
    setup %{chain: chain, model: model, scratch: scratch} do
      route(scratch, fn ->
        :ok = run(chain, model, Map.put(@context, :system_upgrades, [@probe_step]))
      end)

      [context: Map.put(@context, :system_upgrades, [@probe_step, @index_step])]
    end

    test "builds the index and records its layout", %{
      chain: chain,
      context: context,
      model: model,
      scratch: scratch
    } do
      route(scratch, fn ->
        log = capture_info_log(fn -> assert run(chain, model, context) == :ok end)

        assert %{definition: @index_def, valid?: true} = index_info()
        assert SchemaReconciler.read_marker().system_schema_version == 3

        assert log =~
                 ~s(Hologram: building index "upgrade_probe_id_$idx" on the system tables for ) <>
                   "layout version 3, which can take a while"

        assert log =~ "Hologram: upgraded the system tables to layout version 3"

        # The next boot finds the layout current, so it builds nothing.
        log = capture_info_log(fn -> assert run(chain, model, context) == :ok end)

        refute log =~ "layout version"
      end)
    end

    test "doesn't block writes to the table while it builds", %{
      chain: chain,
      context: context,
      model: model,
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      # An open transaction that wrote to the table, which a CONCURRENTLY build waits for.
      writer =
        hold_in_transaction(
          scratch_opts,
          ~s{INSERT INTO "hologram_system"."upgrade_probe" VALUES (1)}
        )

      assert_receive {:holding, writer_pid}, 5_000

      booter =
        Task.async(fn ->
          {:ok, session} = Postgrex.start_link(scratch_opts)
          route(session, fn -> run(chain, model, context) end)
        end)

      wait_for_blocked_sessions(scratch_opts, 1)

      # A plain CREATE INDEX would hold a lock that queues this insert behind the build, which
      # waits on the writer, so it would time out.
      {:ok, session} = Postgrex.start_link(scratch_opts)

      Postgrex.transaction(session, fn connection ->
        Postgrex.query!(connection, "SET LOCAL lock_timeout = '2s'", [])

        Postgrex.query!(
          connection,
          ~s{INSERT INTO "hologram_system"."upgrade_probe" VALUES (2)},
          []
        )
      end)

      send(writer_pid, :release)

      assert Task.await(writer) == {:ok, :ok}
      assert Task.await(booter, 30_000) == :ok

      route(scratch, fn ->
        assert %{definition: @index_def, valid?: true} = index_info()
        assert SchemaReconciler.read_marker().system_schema_version == 3
      end)
    end

    test "finishes a build a crashed one left", %{
      chain: chain,
      context: context,
      model: model,
      scratch: scratch
    } do
      route(scratch, fn ->
        # A unique build over repeated rows fails and leaves an invalid index under the step's name.
        {:ok, _result} =
          Connection.query(~s{INSERT INTO "hologram_system"."upgrade_probe" VALUES (1), (1)})

        {:error, %Postgrex.Error{postgres: %{code: :unique_violation}}} =
          Connection.query(
            ~s{CREATE UNIQUE INDEX CONCURRENTLY "upgrade_probe_id_$idx" ON "hologram_system"."upgrade_probe" ("id")}
          )

        assert %{valid?: false} = index_info()

        assert run(chain, model, context) == :ok

        assert %{definition: @index_def, valid?: true} = index_info()
        assert SchemaReconciler.read_marker().system_schema_version == 3
      end)
    end

    test "records an index a node built before it died", %{
      chain: chain,
      context: context,
      model: model,
      scratch: scratch
    } do
      route(scratch, fn ->
        {:ok, _result} =
          Connection.query(
            ~s{CREATE INDEX "upgrade_probe_id_$idx" ON "hologram_system"."upgrade_probe" ("id")}
          )

        %{oid: oid} = index_info()

        log = capture_info_log(fn -> assert run(chain, model, context) == :ok end)

        assert %{oid: ^oid, definition: @index_def, valid?: true} = index_info()
        assert SchemaReconciler.read_marker().system_schema_version == 3
        refute log =~ "building index"
        assert log =~ "Hologram: upgraded the system tables to layout version 3"
      end)
    end

    test "raises naming the layout version of an index the database refuses to build", %{
      chain: chain,
      model: model,
      scratch: scratch
    } do
      route(scratch, fn ->
        index_step =
          {3, {:index, %{table: "upgrade_probe", name: "upgrade_probe_id_$idx", columns: ["x"]}}}

        context = Map.put(@context, :system_upgrades, [@probe_step, index_step])

        capture_info_log(fn ->
          assert_error RuntimeError,
                       "upgrading the system tables to layout version 3 failed - " <>
                         ~s[ERROR 42703 (undefined_column) column "x" does not exist],
                       fn -> run(chain, model, context) end
        end)

        assert SchemaReconciler.read_marker().system_schema_version == 2
      end)
    end

    test "keeps a recorded index when a later step fails", %{
      chain: chain,
      model: model,
      scratch: scratch
    } do
      route(scratch, fn ->
        context =
          Map.put(@context, :system_upgrades, [@probe_step, @index_step, {4, ["SELECT 1 / 0"]}])

        capture_info_log(fn ->
          assert_error RuntimeError,
                       "upgrading the system tables to layout version 4 failed - " <>
                         "ERROR 22012 (division_by_zero) division by zero",
                       fn -> run(chain, model, context) end
        end)

        assert %{definition: @index_def, valid?: true} = index_info()
        assert SchemaReconciler.read_marker().system_schema_version == 3
      end)
    end
  end

  describe "run/3 on a database claimed by v0.13.0" do
    test "gives a save's first serial the lowest-serial lock" do
      %{scratch: scratch, scratch_opts: scratch_opts} = start_scratch_database!()

      route(scratch, fn ->
        claim_at_layout_1()

        assert run([], Model.empty(), @context) == :ok
      end)

      save = hold_in_transaction(scratch_opts, ~s{SELECT "hologram_system"."next_oplog_seq"()})
      assert_receive {:holding, _pid}, 5_000

      # Without the lock the save holds the serial lock alone, which reads as :unknown.
      route(scratch, fn ->
        assert {1, 1, _run} = Oplog.lowest_serial_in_flight()
      end)

      send(save.pid, :release)
      assert Task.await(save) == {:ok, :ok}
    end
  end
end
