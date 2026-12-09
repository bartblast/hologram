defmodule Hologram.Migration.ChangedFileTest do
  # What a boot says of an applied migration whose file changed or is gone, and where it keeps
  # quiet. What counts as changed is HistoryCheck's own suite.
  #
  # Through real boots: the report reads what earlier boots committed, and goes out on the boot that
  # finds nothing to do as well as on the one that takes the migration lock, whose session sees
  # nothing a sandbox transaction holds.
  #
  # async: false - every test of the tier opens raw sessions beside its scratch connection,
  # several in the contention suites, so the tier's modules run one at a time to keep the
  # server's connection count bounded.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import ExUnit.CaptureLog
  import Hologram.Migrator

  alias Hologram.DB.Connection
  alias Hologram.DB.SchemaReconciler
  alias Hologram.Entity.Model

  @context %{
    otp_app: "hologram",
    env: "test",
    hologram_version: "0.5.0"
  }

  @edited_warning "Hologram: migration 20260813091522000 (app/migrations/20260813091522000.ex) no longer " <>
                    "matches what this database ran on 2026-08-13 - restore the file as it was " <>
                    "then, and make the change in a new migration"

  @missing_warning "Hologram: migration 20260813142237000, which this database ran on 2026-08-13, has " <>
                     "no file in this release - if it was deleted, restore it as it was " <>
                     "then, and make the change in a new migration"

  # The file of a pending migration, for a boot that has to take the lock.
  @pending_version "20260815080000000"

  # An upgrade step standing in for a later release's.
  @probe_step {2, [~s{CREATE TABLE "hologram_system"."upgrade_probe" ("id" integer)}]}

  defp add_attribute(name, backfill) do
    %{
      op: :add_attribute,
      entity_type: MyApp.Task,
      name: name,
      type: :integer,
      opts: [backfill: backfill],
      line: 3
    }
  end

  # The backfill the database ran was 7. The model the chain produces stays the same.
  defp edit_first([first | rest]) do
    [create, _rank] = first.ops

    [%{first | ops: [create, add_attribute(:rank, 8)]} | rest]
  end

  defp execute(statement) do
    {:ok, _result} = Connection.query(statement)
  end

  defp fold(chain), do: Enum.reduce(chain, Model.empty(), &Model.fold(&2, &1.ops))

  defp marker(attrs) do
    Map.merge(
      %{
        otp_app: @context.otp_app,
        env: @context.env,
        managed_by: "migrations",
        system_schema_version: SchemaReconciler.system_schema_version(@context)
      },
      attrs
    )
  end

  defp migration(version, ops) do
    %{version: version, path: "app/migrations/#{version}.ex", ops: ops}
  end

  # To the day the warnings name, each file keeping its own time in the order they ran.
  defp move_applied_at do
    execute("""
    UPDATE "hologram_system"."migration"
    SET "applied_at" = '2026-08-13 09:15:22+00'::timestamptz +
      ("applied_at" - (SELECT min("applied_at") FROM "hologram_system"."migration"))
    """)
  end

  defp replace_marker(attrs) do
    execute(~s(DELETE FROM "hologram_system"."database"))

    attrs
    |> marker()
    |> SchemaReconciler.write_marker()
  end

  defp warnings(log) do
    ~r/Hologram: [^\n\e]*/
    |> Regex.scan(log)
    |> List.flatten()
  end

  # A database an earlier boot brought up to date.
  setup %{scratch: scratch} do
    chain = [
      migration("20260813091522000", [
        %{op: :create_entity_type, entity_type: MyApp.Task, line: 2},
        add_attribute(:rank, 7)
      ]),
      # Nothing of it is left in the model, so a chain without its file still produces the model.
      migration("20260813142237000", [
        add_attribute(:scratch, 1),
        %{op: :delete_attribute, entity_type: MyApp.Task, name: :scratch, line: 4}
      ]),
      migration("20260814080000000", [add_attribute(:size, 1)])
    ]

    model = fold(chain)

    route(scratch, fn ->
      :ok = run(chain, model, @context)

      move_applied_at()
    end)

    [chain: chain, edited_chain: edit_first(chain), model: model]
  end

  describe "run/3" do
    test "warns of an edited file on a boot with nothing to do, and goes on", %{
      edited_chain: edited_chain,
      model: model,
      scratch: scratch
    } do
      route(scratch, fn ->
        log = capture_log(fn -> assert run(edited_chain, model, @context) == :ok end)

        assert warnings(log) == [@edited_warning]
      end)
    end

    test "warns of an edited file once on a boot that takes the lock, and applies what is pending",
         %{edited_chain: edited_chain, scratch: scratch} do
      chain =
        Enum.concat(edited_chain, [migration(@pending_version, [add_attribute(:weight, 1)])])

      route(scratch, fn ->
        log = capture_log(fn -> assert run(chain, fold(chain), @context) == :ok end)

        assert warnings(log) == [@edited_warning]
        assert @pending_version in applied_versions()
      end)
    end

    test "warns again at the next boot", %{
      edited_chain: edited_chain,
      model: model,
      scratch: scratch
    } do
      route(scratch, fn ->
        capture_log(fn -> run(edited_chain, model, @context) end)

        log = capture_log(fn -> assert run(edited_chain, model, @context) == :ok end)

        assert warnings(log) == [@edited_warning]
      end)
    end

    # The edit that makes the history miss the model is the one most worth naming.
    test "warns of an edited file before refusing a model the chain doesn't cover", %{
      chain: [first | rest],
      model: model,
      scratch: scratch
    } do
      [create, _rank] = first.ops
      chain = [%{first | ops: [create]} | rest]

      route(scratch, fn ->
        log =
          capture_log(fn ->
            assert_raise RuntimeError,
                         ~r/migration history does not produce this data model/,
                         fn ->
                           run(chain, model, @context)
                         end
          end)

        assert warnings(log) == [@edited_warning]
      end)
    end

    test "warns of each changed file", %{
      edited_chain: [first, _second, third],
      model: model,
      scratch: scratch
    } do
      route(scratch, fn ->
        log = capture_log(fn -> assert run([first, third], model, @context) == :ok end)

        assert warnings(log) == [@edited_warning, @missing_warning]
      end)
    end

    test "names the day the file was applied", %{
      edited_chain: edited_chain,
      model: model,
      scratch: scratch
    } do
      route(scratch, fn ->
        execute(
          ~s(UPDATE "hologram_system"."migration" SET "applied_at" = '2026-09-01 23:59:59+00')
        )

        log = capture_log(fn -> assert run(edited_chain, model, @context) == :ok end)

        assert log =~ "ran on 2026-09-01 - "
      end)
    end

    # Both names give the table my_app_task, so there's nothing pending and no drift.
    test "gives the oplog a type renamed by editing its file, when the table keeps its name", %{
      chain: chain,
      scratch: scratch
    } do
      renamed_chain =
        Enum.map(chain, fn migration ->
          %{migration | ops: Enum.map(migration.ops, &%{&1 | entity_type: My.App.Task})}
        end)

      route(scratch, fn ->
        assert SchemaReconciler.missing_oplog_entity_types([MyApp.Task, My.App.Task]) ==
                 ["My.App.Task"]

        capture_log(fn ->
          assert run(renamed_chain, fold(renamed_chain), @context) == :ok
        end)

        assert SchemaReconciler.missing_oplog_entity_types([MyApp.Task, My.App.Task]) == []
      end)
    end

    test "says nothing of a chain that matches", %{chain: chain, model: model, scratch: scratch} do
      pending_chain =
        Enum.concat(chain, [migration(@pending_version, [add_attribute(:weight, 1)])])

      route(scratch, fn ->
        log =
          capture_log(fn ->
            assert run(chain, model, @context) == :ok
            assert run(pending_chain, fold(pending_chain), @context) == :ok
          end)

        assert warnings(log) == []
      end)
    end

    test "says nothing of a virgin database", %{chain: chain, model: model, scratch: scratch} do
      route(scratch, fn ->
        execute(~s(DROP SCHEMA "hologram_system" CASCADE))
        execute(~s(DROP SCHEMA "hologram_data" CASCADE))

        log = capture_log(fn -> assert run(chain, model, @context) == :ok end)

        assert warnings(log) == []
        assert MapSet.size(applied_versions()) == 3
      end)
    end

    test "says nothing of a database that is not this app's to migrate", %{
      edited_chain: edited_chain,
      model: model,
      scratch: scratch
    } do
      route(scratch, fn ->
        for attrs <- [%{otp_app: "other_app"}, %{env: "prod"}, %{managed_by: "reconciliation"}] do
          replace_marker(attrs)

          log =
            capture_log(fn ->
              assert_raise RuntimeError, ~r/^the configured database/, fn ->
                run(edited_chain, model, @context)
              end
            end)

          assert warnings(log) == []
        end
      end)
    end

    test "says nothing of a database with no marker", %{
      edited_chain: edited_chain,
      model: model,
      scratch: scratch
    } do
      route(scratch, fn ->
        execute(~s(DELETE FROM "hologram_system"."database"))

        log =
          capture_log(fn ->
            assert_raise RuntimeError, ~r/no managed-database marker/, fn ->
              run(edited_chain, model, @context)
            end
          end)

        assert warnings(log) == []
      end)
    end

    # The layout before the upgrade may lack a column the report reads.
    test "leaves the report to the next boot when the system tables have an upgrade pending", %{
      edited_chain: edited_chain,
      model: model,
      scratch: scratch
    } do
      context = Map.put(@context, :system_upgrades, [@probe_step])

      route(scratch, fn ->
        execute(~s(UPDATE "hologram_system"."database" SET "system_schema_version" = 1))

        first_log = capture_log(fn -> assert run(edited_chain, model, context) == :ok end)
        second_log = capture_log(fn -> assert run(edited_chain, model, context) == :ok end)

        assert warnings(first_log) == []
        assert warnings(second_log) == [@edited_warning]
      end)
    end

    test "logs a check that fails, and goes on", %{chain: chain, model: model, scratch: scratch} do
      route(scratch, fn ->
        execute(~s(UPDATE "hologram_system"."migration" SET "ops" = '[99, []]'))

        log = capture_log(fn -> assert run(chain, model, @context) == :ok end)

        assert [warning] = warnings(log)

        assert warning =~
                 "Hologram: could not check the applied migrations against their files: "

        assert warning =~ "99"
      end)
    end
  end
end
