defmodule Hologram.DB.SchemaReconcilerContentionTest do
  # Two VMs reconciling one database at the same moment - a dev server beside an iex -S mix
  # session, or two mix test runs, say. The advisory lock reconcile/1 takes first makes them take
  # turns, and the second reads the marker only once it holds the lock, so it finds the first one's
  # upgrade done. That needs commits other sessions see, which the sandboxed suite can't give.
  #
  # The test of that holds the lock itself until both wait on it, so they always race: two that ran
  # one after the other would pass without the lock.
  #
  # And one VM reconciling while another writes under the same new model: both record the model, and
  # whichever comes second waits for the first one's transaction.
  #
  # And a run beside a session whose writes aren't committed yet: the run waits for them before it
  # checks the rows, so what its checks and fills read is what stands when it commits.
  #
  # async: false - every test of the tier opens raw sessions beside its scratch connection,
  # several in the contention suites, so the tier's modules run one at a time to keep the
  # server's connection count bounded.
  use Hologram.Test.ScratchDatabaseCase, async: false

  alias Hologram.Auth.RoleGrant
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.DB.ModelHistory
  alias Hologram.DB.SchemaReconciler
  alias Hologram.Entity.Model
  alias Hologram.Test.Fixtures.Entity.Module1
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module26
  alias Hologram.Test.Fixtures.Entity.Module27
  alias Hologram.Test.Fixtures.Entity.Module3
  alias Hologram.Test.Fixtures.Entity.Module4

  @context %{
    otp_app: "hologram",
    env: "test",
    hologram_version: "0.5.0",
    timestamp: ~U[2026-07-20 12:30:00.000000Z]
  }

  # An upgrade step standing in for a later release's, creating a table that fails if it runs
  # again.
  @probe_step {2, [~s{CREATE TABLE "hologram_system"."upgrade_probe" ("id" integer)}]}

  # The reconciler's advisory lock key, frozen forever (see @advisory_lock_key in
  # Hologram.DB.SchemaReconciler), so repeating it here can't go stale.
  @reconciliation_lock_key 4_787_000_136_577_093_832

  defp insert_statement(entity_type, values) do
    columns = Enum.map_join(values, fn {name, _literal} -> ~s("#{name}", ) end)
    literals = Enum.map_join(values, fn {_name, literal} -> "#{literal}, " end)

    ~s|INSERT INTO #{table(entity_type)} (#{columns}"id", "created_at", "server_created_at", | <>
      ~s|"server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", | <>
      ~s|"$revisions") VALUES (#{literals}gen_random_uuid(), now(), now(), 0, now(), 0, | <>
      ~s|now(), '{}')|
  end

  defp probe_exists? do
    statement = ~s{SELECT to_regclass('"hologram_system"."upgrade_probe"') IS NOT NULL}
    {:ok, %{rows: [[exists?]]}} = Connection.query(statement)

    exists?
  end

  # Runs the reconciliation while another session holds what the given statements take. Once the run
  # waits for it, the session runs the late statements and commits. A refusal is kept as a value,
  # since a raise would take the linked test down with it.
  defp reconcile_beside(context, scratch_opts, statements, late_statements \\ []) do
    session = start_supervised!({Postgrex, scratch_opts}, id: :session)

    Postgrex.query!(session, "BEGIN", [])
    Enum.each(statements, &Postgrex.query!(session, &1, []))

    reconciler = start_reconciler(context, scratch_opts)
    wait_for_blocked_sessions(scratch_opts, 1)

    Enum.each(late_statements, &Postgrex.query!(session, &1, []))
    Postgrex.query!(session, "COMMIT", [])

    Task.await(reconciler, 30_000)
  end

  # The grant store is dropped so the run converges the given types alone, as the reconciler's own
  # tests do.
  defp reconcile_context(system_upgrades, entity_types \\ [Module1]) do
    mapping =
      entity_types
      |> Mapper.derive!([])
      |> Map.drop([RoleGrant])

    Map.merge(@context, %{mapping: mapping, system_upgrades: system_upgrades})
  end

  # A reconciliation on a session of its own, like another VM's.
  defp start_reconciler(context, scratch_opts) do
    Task.async(fn ->
      {:ok, session} = Postgrex.start_link(scratch_opts)

      route(session, fn ->
        try do
          SchemaReconciler.reconcile(context).status
        rescue
          error -> {:error, error}
        end
      end)
    end)
  end

  defp table(entity_type) do
    mapping = Mapper.derive!([entity_type], [])

    ~s("hologram_data"."#{mapping[entity_type].table}")
  end

  defp update_column(context, entity_type, name, changes) do
    update_in(context, [:mapping, entity_type, :columns], fn columns ->
      Enum.map(columns, fn
        %{name: ^name} = column -> Map.merge(column, changes)
        column -> column
      end)
    end)
  end

  defp values(scratch, statement) do
    %{rows: rows} = Postgrex.query!(scratch, statement, [])

    rows
  end

  describe "reconcile/1" do
    test "holds no table lock while it waits for a writer that is recording its model", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      model = Model.from_modules([Module1])
      model_hash = Model.hash(model)

      claim_context = reconcile_context([])
      context = Map.put(claim_context, :model, model)

      table = ~s|"hologram_data"."#{context.mapping[Module1].table}"|

      route(scratch, fn ->
        SchemaReconciler.reconcile(claim_context)

        {:ok, _result} =
          Connection.query(~s|ALTER TABLE #{table} ALTER COLUMN "updated_at" DROP NOT NULL|)

        {:ok, reconciler} =
          Connection.transaction(fn ->
            ModelHistory.record_model(model, "0.5.0")

            # The run alters the table, and then waits for this transaction's model row.
            reconciler = start_reconciler(context, scratch_opts)
            wait_for_blocked_sessions(scratch_opts, 1)

            # Needs the lock the run's DDL took, so it deadlocks if the run still holds it.
            {:ok, _result} =
              Connection.query("LOCK TABLE #{table} IN ROW EXCLUSIVE MODE")

            reconciler
          end)

        assert Task.await(reconciler, 30_000) == :managed
        assert {:ok, _fetched} = ModelHistory.fetch_model(model_hash)
      end)
    end

    test "upgrades once across two reconciliations racing for it", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      # Claimed at layout 1, whatever steps the running Hologram has.
      claim_context = reconcile_context([])
      route(scratch, fn -> SchemaReconciler.reconcile(claim_context) end)

      {:ok, holder} = Postgrex.start_link(scratch_opts)
      Postgrex.query!(holder, "SELECT pg_advisory_lock($1)", [@reconciliation_lock_key])

      context = reconcile_context([@probe_step])

      reconcilers = Enum.map(1..2, fn _index -> start_reconciler(context, scratch_opts) end)

      wait_for_blocked_sessions(scratch_opts, 2)
      Postgrex.query!(holder, "SELECT pg_advisory_unlock($1)", [@reconciliation_lock_key])

      # The second through the lock finds the step done, rather than failing on a table that
      # already exists.
      assert Task.await_many(reconcilers, 30_000) == [:managed, :managed]

      route(scratch, fn ->
        assert probe_exists?()
        assert SchemaReconciler.read_marker().system_schema_version == 2
      end)
    end
  end

  describe "reconcile/1, beside a session writing what it checks" do
    # A run that only changes "c" of Module2 from optional to required.
    defp tighten_c(changes) do
      []
      |> reconcile_context([Module2])
      |> update_column(Module2, "c", Map.put(changes, :null, false))
    end

    defp reconcile_optional_c(scratch) do
      context =
        []
        |> reconcile_context([Module2])
        |> update_column(Module2, "c", %{null: true})

      route(scratch, fn -> SchemaReconciler.reconcile(context) end)
    end

    test "fills the row of a tightening with the declared default, and its companions",
         %{scratch: scratch, scratch_opts: scratch_opts} do
      reconcile_optional_c(scratch)

      insert = insert_statement(Module2, a: "TRUE")

      assert reconcile_beside(tighten_c(%{default: "Abc"}), scratch_opts, [insert]) == :managed

      assert values(scratch, ~s|SELECT "c", "c_$sort" FROM #{table(Module2)}|) == [["Abc", "abc"]]
    end

    test "refuses an unfilled tightening over the row's NULL",
         %{scratch: scratch, scratch_opts: scratch_opts} do
      reconcile_optional_c(scratch)

      insert = insert_statement(Module2, a: "TRUE")

      expected_msg =
        ~s(cannot make column "c" on table "test_fixtures_entity_module2" required - ) <>
          "found 1 row with NULL - " <>
          "declare default: <value>, keep the attribute optional: true, or fix the data"

      assert {:error, %RuntimeError{message: ^expected_msg}} =
               reconcile_beside(tighten_c(%{}), scratch_opts, [insert])
    end

    test "refuses a type change the row's value can't take",
         %{scratch: scratch, scratch_opts: scratch_opts} do
      base_context = reconcile_context([], [Module4])
      route(scratch, fn -> SchemaReconciler.reconcile(base_context) end)

      context = update_column(base_context, Module4, "d", %{sql_type: "int8", type: :integer})
      insert = insert_statement(Module4, a: "now()", b: "now()", c: "'x'", d: "1.5")

      expected_msg =
        ~s(1 row in "test_fixtures_entity_module4"."d" cannot convert from float8 to int8 - ) <>
          "fix the data or remove the attribute and re-add it with the new type"

      assert {:error, %RuntimeError{message: ^expected_msg}} =
               reconcile_beside(context, scratch_opts, [insert])

      assert values(scratch, ~s|SELECT "d" FROM #{table(Module4)}|) == [[1.5]]
    end

    test "reads what it waited for in a database that is repeatable read by default",
         %{scratch: scratch, scratch_opts: scratch_opts} do
      reconcile_optional_c(scratch)

      # The run's session is started later, so it gets it from the database.
      [[database]] = values(scratch, "SELECT quote_ident(current_database())")

      Postgrex.query!(
        scratch,
        "ALTER DATABASE #{database} SET default_transaction_isolation = 'repeatable read'",
        []
      )

      insert = insert_statement(Module2, a: "TRUE")

      assert reconcile_beside(tighten_c(%{default: "Abc"}), scratch_opts, [insert]) == :managed
      assert values(scratch, ~s|SELECT "c" FROM #{table(Module2)}|) == [["Abc"]]
    end
  end

  describe "reconcile/1, the locks it takes" do
    # The modes the calling session holds on the given type's table.
    defp held_modes(entity_type) do
      {:ok, %{rows: rows}} =
        Connection.query("""
        SELECT "mode" FROM pg_catalog.pg_locks
        WHERE "pid" = pg_backend_pid() AND "relation" = '#{table(entity_type)}'::regclass
        """)

      List.flatten(rows)
    end

    # Module27's mapping with two integers as given, which have no companions, and Module26, which its
    # channel points at.
    defp integers_context(changes) do
      []
      |> reconcile_context([Module26, Module27])
      |> update_in([:mapping, Module27, :columns], fn columns ->
        integers =
          for name <- [:first, :second] do
            Map.merge(
              %{
                name: Atom.to_string(name),
                type: :integer,
                sql_type: "int8",
                collation: nil,
                enum_values: nil,
                default: nil,
                null: true,
                references: nil,
                fk_constraint: nil,
                source: {:attribute, name}
              },
              changes
            )
          end

        integers ++ columns
      end)
    end

    # A run that renames a join table and tightens a column of Module2.
    defp renamed_join_table_context(scratch) do
      base_context =
        []
        |> reconcile_context([Module1, Module2, Module3])
        |> update_column(Module2, "c", %{null: true})

      [%{name: join_table}] = base_context.mapping[Module3].join_tables

      route(scratch, fn -> SchemaReconciler.reconcile(base_context) end)

      # The join table as an earlier name of its relationship left it.
      Postgrex.query!(
        scratch,
        ~s|ALTER TABLE "hologram_data"."#{join_table}" RENAME TO "old_links"|,
        []
      )

      for column <- ["name", "parent"] do
        Postgrex.query!(
          scratch,
          ~s|UPDATE "hologram_system"."schema_object" SET "#{column}" = 'old_links' | <>
            ~s|WHERE "#{column}" = '#{join_table}'|,
          []
        )
      end

      update_column(base_context, Module2, "c", %{default: "Abc", null: false})
    end

    # Module27's mapping with its summary as given, and Module26, which its channel points at.
    defp summary_context(changes) do
      []
      |> reconcile_context([Module26, Module27])
      |> update_column(Module27, "summary", changes)
    end

    defp summary_columns?(column), do: String.starts_with?(column.name, "summary")

    # The run's locks on Module26, with it left open at the end.
    defp target_locks(context) do
      {:ok, held} =
        Connection.transaction(fn ->
          SchemaReconciler.reconcile(context)

          held_modes(Module26)
        end)

      held
    end

    # Each tightening fills a column of the same rows, and the second write of a row checks its
    # reference to the channel.
    test "include the table the rows point at when two columns are tightened", %{scratch: scratch} do
      route(scratch, fn ->
        before_context = integers_context(%{})
        context = integers_context(%{default: 1, null: false})

        SchemaReconciler.reconcile(before_context)

        assert "ExclusiveLock" in target_locks(context)
      end)
    end

    # The one fill writes the rows once: the companions of the other columns aren't written.
    test "leave out the table the rows point at when a column without companions is tightened",
         %{scratch: scratch} do
      route(scratch, fn ->
        before_context = integers_context(%{})
        context = update_column(before_context, Module27, "first", %{default: 1, null: false})

        SchemaReconciler.reconcile(before_context)

        refute "ExclusiveLock" in target_locks(context)
      end)
    end

    # The companions are written after the column, so the rows are written twice by one tightening.
    test "include the table a tightened column's rows point at when it has companions",
         %{scratch: scratch} do
      route(scratch, fn ->
        before_context = summary_context(%{null: true})
        context = summary_context(%{default: "Abc"})

        SchemaReconciler.reconcile(before_context)

        assert "ExclusiveLock" in target_locks(context)
      end)
    end

    test "include the table an added column's rows point at when it has companions",
         %{scratch: scratch} do
      without_summary =
        %{}
        |> summary_context()
        |> update_in([:mapping, Module27, :columns], fn columns ->
          Enum.reject(columns, &summary_columns?/1)
        end)

      context = summary_context(%{default: "Abc"})

      route(scratch, fn ->
        SchemaReconciler.reconcile(without_summary)

        assert "ExclusiveLock" in target_locks(context)
      end)
    end

    # It would wait for the session, which stays open.
    test "leave out the tables of a run the alien check refuses",
         %{scratch: scratch, scratch_opts: scratch_opts} do
      reconciled = reconcile_context([], [Module2])

      route(scratch, fn -> SchemaReconciler.reconcile(reconciled) end)
      Postgrex.query!(scratch, ~s{CREATE TABLE "hologram_data"."alien" ("x" int8)}, [])

      session = start_supervised!({Postgrex, scratch_opts}, id: :session)
      Postgrex.query!(session, "BEGIN", [])
      Postgrex.query!(session, ~s{LOCK TABLE "hologram_data"."alien" IN SHARE MODE}, [])

      reconciler = start_reconciler(reconciled, scratch_opts)

      assert {:error, %RuntimeError{message: ~s(unknown table "alien" in ) <> _rest}} =
               Task.await(reconciler, 10_000)
    end

    # A lock taken by the rename itself would be waited for under the other table's, which the
    # session asks for next.
    test "include a renamed table before any other is changed",
         %{scratch: scratch, scratch_opts: scratch_opts} do
      context = renamed_join_table_context(scratch)

      assert reconcile_beside(
               context,
               scratch_opts,
               [~s|SELECT FROM "hologram_data"."old_links"|],
               [insert_statement(Module2, a: "TRUE")]
             ) == :managed

      assert values(scratch, ~s|SELECT "c" FROM #{table(Module2)}|) == [["Abc"]]
    end

    # The rename runs first, so its lock would be held while the other table's is waited for, and the
    # session asks for the renamed one next.
    test "include the other tables before one is renamed",
         %{scratch: scratch, scratch_opts: scratch_opts} do
      context = renamed_join_table_context(scratch)

      assert reconcile_beside(
               context,
               scratch_opts,
               [insert_statement(Module2, a: "TRUE")],
               [~s|SELECT FROM "hologram_data"."old_links"|]
             ) == :managed

      assert values(scratch, ~s|SELECT "c" FROM #{table(Module2)}|) == [["Abc"]]
    end
  end
end
