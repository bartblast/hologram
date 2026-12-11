defmodule Hologram.Migrator.DevBootTest do
  # The dev database built from the finalized migrations at boot and on live reload, and the index
  # plan's indexes converged when it's in step.
  #
  # The scratch tier, since the boot claims a virgin database and takes the migration lock on a
  # session of its own, as index builds that can't run inside a transaction do.
  #
  # async: false - every test of the tier opens raw sessions beside its scratch connection,
  # several in the contention suites, so the tier's modules run one at a time to keep the
  # server's connection count bounded. It also stores the status and the plan in persistent terms.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import ExUnit.CaptureLog
  import Hologram.Migrator.Dev

  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.IndexPlan
  alias Hologram.DB.Mapper
  alias Hologram.DB.ModelHistory
  alias Hologram.DB.SchemaReconciler
  alias Hologram.Entity.Model
  alias Hologram.Migration.Value
  alias Hologram.Migrator
  alias Hologram.Test.Fixtures.Entity.Module1

  @context %{
    otp_app: "hologram",
    env: "dev",
    hologram_version: "0.5.0"
  }

  @create %{
    version: "20260813091522000",
    path: "app/migrations/20260813091522000.ex",
    ops: [
      %{op: :create_entity_type, entity_type: MyApp.User, line: 3},
      %{op: :create_entity_type, entity_type: MyApp.Task, line: 4},
      %{
        op: :add_relationship,
        entity_type: MyApp.Task,
        name: :author,
        type: MyApp.User,
        opts: [optional: true],
        line: 5
      }
    ]
  }

  # The index plan's for the author reference.
  @index "my_app_task_author_id_$idx"

  # The unique index of unique_slug/1's attribute.
  @slug_index "my_app_task_slug_$uidx"

  # The key of the migration lock (see Hologram.Migrator.with_migration_lock/1).
  @migration_lock_key -335_777_576_117_788_795

  defp add_title(version) do
    migration(version, [
      %{
        op: :add_attribute,
        entity_type: MyApp.Task,
        name: :title,
        type: :string,
        opts: [optional: true],
        line: 3
      }
    ])
  end

  # A backfill function that ends the session it runs on, as PostgreSQL restarting would.
  @spec terminate_session_on_fill(String.t() | nil) :: String.t() | nil
  def terminate_session_on_fill(title) do
    Connection.query("SELECT pg_terminate_backend(pg_backend_pid())")
    title
  end

  # A migration whose ops a migration file can't express: one that makes title required, filling the
  # rows without one with the given function of this module, which the file's checks would refuse.
  defp tighten_title(version, fill_function) do
    migration(version, [
      %{
        op: :update_attribute,
        entity_type: MyApp.Task,
        name: :title,
        changes: [
          optional: false,
          backfill: %Value{term: {:function, __MODULE__, fill_function, [:title]}, args: [:title]}
        ],
        line: 3
      }
    ])
  end

  defp applied_versions do
    Enum.sort(Migrator.applied_versions())
  end

  defp draft(ops) do
    %{
      version: :draft,
      path: "app/migrations/draft.ex",
      ops: ops,
      source_code: "defmodule MyApp.Migrations.Draft do\nend\n"
    }
  end

  defp fold(migrations) do
    Enum.reduce(migrations, Model.empty(), &Model.fold(&2, &1.ops))
  end

  defp index_exists?(index) do
    {:ok, %{rows: [[exists?]]}} =
      Connection.query(
        """
        SELECT EXISTS (
          SELECT 1 FROM pg_catalog.pg_class c
          JOIN pg_catalog.pg_namespace n ON n.oid = c."relnamespace"
          WHERE n."nspname" = 'hologram_data' AND c."relname" = $1
        )
        """,
        [index]
      )

    exists?
  end

  # A task with no title, for a backfill to fill.
  defp insert_task do
    {:ok, _result} =
      Connection.query(
        ~s|INSERT INTO "hologram_data"."my_app_task" ("id", "created_at", "server_created_at", | <>
          ~s|"server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", | <>
          ~s|"$revisions") VALUES (gen_random_uuid(), now(), now(), 0, now(), 0, now(), '{}')|
      )

    :ok
  end

  # A task with the given slug.
  defp insert_slug_task(slug) do
    {:ok, _result} =
      Connection.query(
        ~s|INSERT INTO "hologram_data"."my_app_task" ("id", "slug", "created_at", | <>
          ~s|"server_created_at", "server_created_seq", "server_updated_at", | <>
          ~s|"server_updated_seq", "updated_at", "$revisions") | <>
          ~s|VALUES (gen_random_uuid(), $1, now(), now(), 0, now(), 0, now(), '{}')|,
        [slug]
      )

    :ok
  end

  # What an index build failing after its migration committed leaves: the index absent.
  defp drop_index(index) do
    {:ok, _result} = Connection.query(~s(DROP INDEX "hologram_data"."#{index}"))

    :ok
  end

  defp unique_slug(version) do
    migration(version, [
      %{
        op: :add_attribute,
        entity_type: MyApp.Task,
        name: :slug,
        type: :string,
        opts: [optional: true, unique: true],
        line: 3
      }
    ])
  end

  # A migration compiled from the given body, with the text it compiled from, as the files give.
  defp compiled_migration(version, body) do
    module = compile_migration(version, body)

    source_code = """
    defmodule #{inspect(module)} do
      use Hologram.Migration

    #{body}
    end
    """

    Map.put(module.__hologram_migration__(), :source_code, source_code)
  end

  defp migration(version, ops) do
    %{version: version, path: "app/migrations/#{version}.ex", ops: ops}
  end

  defp plan(model) do
    model
    |> Mapper.derive_from_model!()
    |> IndexPlan.framework_plan()
  end

  defp recorded_model(model) do
    model
    |> Model.digest()
    |> ModelHistory.fetch_model()
  end

  defp task_columns do
    {:ok, %{rows: rows}} =
      Connection.query("""
      SELECT a."attname"
      FROM pg_catalog.pg_attribute a
      JOIN pg_catalog.pg_class c ON c.oid = a."attrelid"
      JOIN pg_catalog.pg_namespace n ON n.oid = c."relnamespace"
      WHERE n."nspname" = 'hologram_data' AND c."relname" = 'my_app_task'
        AND a."attnum" > 0 AND NOT a."attisdropped"
      """)

    List.flatten(rows)
  end

  setup do
    on_exit(fn ->
      :persistent_term.erase({Hologram.Migrator.Dev, :status})
      :persistent_term.erase({Hologram.Migrator.Dev, :plan})
    end)
  end

  describe "boot/4" do
    test "claims a virgin database for migrations and applies the finalized migrations", %{
      scratch: scratch
    } do
      model = fold([@create])

      route(scratch, fn ->
        assert boot([@create], nil, model, @context) == :in_step

        assert %{otp_app: "hologram", env: "dev", managed_by: "migrations"} =
                 SchemaReconciler.read_marker()

        assert applied_versions() == [@create.version]
        assert {:ok, %{model: ^model}} = recorded_model(model)
      end)

      assert stored_status() == :in_step
    end

    test "applies the finalized migrations the database hasn't applied", %{scratch: scratch} do
      add_title = add_title("20260814091522000")

      route(scratch, fn ->
        boot([@create], nil, fold([@create]), @context)

        assert boot([@create, add_title], nil, fold([@create, add_title]), @context) == :in_step

        assert applied_versions() == [@create.version, add_title.version]
        assert "title" in task_columns()
      end)
    end

    test "records the draft finalized as applied without running it, and deletes the draft row",
         %{
           scratch: scratch
         } do
      add_title = add_title("20260814091522000")
      model = fold([@create])

      route(scratch, fn ->
        boot([@create], nil, model, @context)

        add_title.ops
        |> draft()
        |> Migrator.apply_draft_ops!(add_title.ops, model, @context)

        # Running it would add the column the draft added already, which fails.
        assert boot([@create, add_title], nil, fold([@create, add_title]), @context) == :in_step

        assert applied_versions() == [@create.version, add_title.version]
        assert Migrator.draft_row() == nil
      end)
    end

    # As a branch switch brings: recorded after the migrations it sorts before, it would leave a
    # database their replay in version order doesn't build.
    test "applies and records nothing when the one pending migration holding the applied draft's ops sorts before an applied one",
         %{scratch: scratch} do
      older = add_title("20260814091522000")
      model = fold([@create])

      route(scratch, fn ->
        boot([@create], nil, model, @context)

        add_priority =
          migration("20260816091522000", [
            %{
              op: :add_attribute,
              entity_type: MyApp.Task,
              name: :priority,
              type: :integer,
              opts: [optional: true],
              line: 3
            }
          ])

        boot([@create, add_priority], nil, fold([@create, add_priority]), @context)

        older.ops
        |> draft()
        |> Migrator.apply_draft_ops!(older.ops, fold([@create, add_priority]), @context)

        migrations = [@create, older, add_priority]

        assert boot(migrations, nil, fold(migrations), @context) == :out_of_step

        assert applied_versions() == [@create.version, add_priority.version]
        assert Migrator.draft_row() != nil
      end)
    end

    test "applies and records nothing when the one pending migration holds the applied draft's ops with an Elixir fn written otherwise",
         %{scratch: scratch} do
      add_title = add_title("20260814091522000")

      body = """
      update_entity_type MyApp.Task do
        add_attribute :code, :string, optional: true, backfill: fn title -> String.upcase(title) end
      end
      """

      applied = compiled_migration("draft", body)

      # As another branch's, finalized from a draft of the same ops.
      other = compiled_migration("20260815091522000", String.replace(body, "upcase", "downcase"))

      model = fold([@create, add_title])
      migrations = [@create, add_title, other]

      route(scratch, fn ->
        boot([@create, add_title], nil, model, @context)
        Migrator.apply_draft_ops!(applied, applied.ops, model, @context)

        assert boot(migrations, nil, fold(migrations), Map.put(@context, :format, & &1)) ==
                 :out_of_step

        assert applied_versions() == [@create.version, add_title.version]
        assert Migrator.draft_row() != nil
      end)
    end

    test "applies nothing beside an applied draft when another finalized migration is pending", %{
      scratch: scratch
    } do
      add_title = add_title("20260814091522000")

      add_priority =
        migration("20260815091522000", [
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :priority,
            type: :integer,
            opts: [optional: true],
            line: 3
          }
        ])

      model = fold([@create])

      route(scratch, fn ->
        boot([@create], nil, model, @context)

        add_title.ops
        |> draft()
        |> Migrator.apply_draft_ops!(add_title.ops, model, @context)

        migrations = [@create, add_priority]

        assert boot(migrations, draft(add_title.ops), fold(migrations), @context) ==
                 :out_of_step

        assert applied_versions() == [@create.version]
        refute "priority" in task_columns()
      end)
    end

    test "logs a finalized migration that fails to render, applies none and returns a mismatch",
         %{
           scratch: scratch
         } do
      add_title = add_title("20260814091522000")

      # A type no migration created.
      broken =
        migration("20260815091522000", [
          %{
            op: :add_attribute,
            entity_type: MyApp.Missing,
            name: :title,
            type: :string,
            opts: [optional: true],
            line: 3
          }
        ])

      route(scratch, fn ->
        boot([@create], nil, fold([@create]), @context)

        log =
          capture_log(fn ->
            assert boot([@create, add_title, broken], nil, fold([@create, add_title]), @context) ==
                     :mismatch
          end)

        assert log =~ "Hologram: applying the migrations to the dev database failed"
        assert applied_versions() == [@create.version]
      end)
    end

    test "logs a finalized migration that fails to apply, keeps the ones before it and returns a mismatch",
         %{
           scratch: scratch
         } do
      add_title = add_title("20260814091522000")

      create_note =
        migration("20260815091522000", [
          %{op: :create_entity_type, entity_type: MyApp.Note, line: 3}
        ])

      route(scratch, fn ->
        boot([@create], nil, fold([@create]), @context)

        # A table in the way of the one the migration creates.
        {:ok, _result} =
          Connection.query(~s{CREATE TABLE "hologram_data"."my_app_note" ("id" integer)})

        migrations = [@create, add_title, create_note]

        log =
          capture_log(fn ->
            assert boot(migrations, nil, fold(migrations), @context) == :mismatch
          end)

        assert log =~ "Hologram: applying the migrations to the dev database failed"
        assert applied_versions() == [@create.version, add_title.version]
      end)
    end

    test "leaves a database schema reconciliation manages as it is", %{scratch: scratch} do
      route(scratch, fn ->
        SchemaReconciler.ensure_managed!(%{otp_app: "hologram", env: "dev"})

        assert boot([@create], nil, fold([@create]), @context) == :rebuild_needed

        assert applied_versions() == []
        assert SchemaReconciler.read_marker().managed_by == "reconciliation"
      end)

      assert stored_status() == :rebuild_needed
    end

    test "raises for another env's database", %{scratch: scratch} do
      model = fold([@create])

      route(scratch, fn ->
        :ok = Migrator.run([@create], model, %{@context | env: "prod"})

        expected_msg =
          "the configured database belongs to the \"prod\" env - " <>
            "the current env is \"dev\" - the config points at another env's database"

        assert_raise RuntimeError, expected_msg, fn ->
          boot([@create], nil, model, @context)
        end
      end)
    end
  end

  describe "claim!/1" do
    test "claims a virgin database for migrations and applies nothing", %{scratch: scratch} do
      route(scratch, fn ->
        assert claim!(@context) == :ok

        assert %{otp_app: "hologram", env: "dev", managed_by: "migrations"} =
                 SchemaReconciler.read_marker()

        assert applied_versions() == []
        assert Migrator.draft_row() == nil
      end)
    end

    test "upgrades the system tables of a database at an older layout", %{scratch: scratch} do
      route(scratch, fn ->
        :ok = claim!(Map.put(@context, :system_upgrades, []))

        probe_step = {2, [~s{CREATE TABLE "hologram_system"."upgrade_probe" ("id" integer)}]}
        context = Map.put(@context, :system_upgrades, [probe_step])

        log = capture_info_log(fn -> assert claim!(context) == :ok end)

        statement = ~s{SELECT to_regclass('"hologram_system"."upgrade_probe"') IS NOT NULL}

        assert {:ok, %{rows: [[true]]}} = Connection.query(statement)
        assert SchemaReconciler.read_marker().system_schema_version == 2
        assert log =~ "Hologram: upgraded the system tables to layout version 2"
      end)
    end

    test "builds an index step's index", %{scratch: scratch} do
      route(scratch, fn ->
        :ok = claim!(Map.put(@context, :system_upgrades, []))

        probe_step = {2, [~s{CREATE TABLE "hologram_system"."upgrade_probe" ("id" integer)}]}

        index_step =
          {3, {:index, %{table: "upgrade_probe", name: "upgrade_probe_id_$idx", columns: ["id"]}}}

        context = Map.put(@context, :system_upgrades, [probe_step, index_step])

        assert claim!(context) == :ok

        statement = """
        SELECT pg_catalog.pg_get_indexdef(i."indexrelid"), i."indisvalid"
        FROM pg_catalog.pg_index i
        WHERE i."indexrelid" = '"hologram_system"."upgrade_probe_id_$idx"'::pg_catalog.regclass
        """

        assert {:ok, %{rows: [[indexdef, true]]}} = Connection.query(statement)

        assert indexdef ==
                 ~s[CREATE INDEX "upgrade_probe_id_$idx" ON hologram_system.upgrade_probe USING btree (id)]

        assert SchemaReconciler.read_marker().system_schema_version == 3
      end)
    end

    test "leaves a database schema reconciliation manages as it is", %{scratch: scratch} do
      route(scratch, fn ->
        SchemaReconciler.ensure_managed!(%{otp_app: "hologram", env: "dev"})

        assert claim!(@context) == :ok

        assert SchemaReconciler.read_marker().managed_by == "reconciliation"
      end)
    end

    test "raises for another env's database", %{scratch: scratch} do
      route(scratch, fn ->
        :ok = Migrator.run([@create], fold([@create]), %{@context | env: "prod"})

        assert_raise RuntimeError, ~r/belongs to the "prod" env/, fn -> claim!(@context) end
      end)
    end
  end

  describe "refresh!/3" do
    test "applies the finalized migrations the database hasn't applied", %{scratch: scratch} do
      add_title = add_title("20260814091522000")
      model = fold([@create, add_title])

      route(scratch, fn ->
        boot([@create], nil, fold([@create]), @context)

        assert refresh!([@create, add_title], model, @context) == :ok

        assert applied_versions() == [@create.version, add_title.version]
        assert {:ok, %{model: ^model}} = recorded_model(model)
      end)
    end

    # A cast of "01" and "1" makes them one key, which only the unique index tells: the index an
    # earlier apply left unbuilt is built first, so the cast meets it and refuses.
    test "builds the indexes the applied migrations derive before it applies the pending ones", %{
      scratch: scratch
    } do
      migrations = [@create, unique_slug("20260814091522000")]

      update =
        migration("20260815091522000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            changes: [type: :integer],
            line: 3
          }
        ])

      # credo:disable-for-next-line Credo.Check.Refactor.AppendSingleItem
      pending_migrations = migrations ++ [update]

      route(scratch, fn ->
        :in_step = boot(migrations, nil, fold(migrations), @context)
        drop_index(@slug_index)
        insert_slug_task("01")
        insert_slug_task("1")

        log =
          capture_log(fn ->
            assert refresh!(pending_migrations, fold(pending_migrations), @context) == :ok
          end)

        assert log =~ "Hologram: applying the migrations to the dev database failed"
        assert log =~ ~s{1 key over ("slug") would repeat once converted}

        refute update.version in applied_versions()
        assert index_exists?(@slug_index)
      end)
    end

    # On live reload the caller is the reload task, which a session exiting with it would take
    # down before it reports anything. Hologram.LiveReload.reload_database/2 raises the exit as a
    # compile error.
    test "exits in a caller that doesn't trap exits when its session exits midway, instead of taking it down",
         %{scratch: scratch} do
      add_title = add_title("20260814091522000")

      terminating = tighten_title("20260815091522000", :terminate_session_on_fill)

      migrations = [@create, add_title, terminating]
      test_pid = self()

      route(scratch, fn ->
        boot([@create, add_title], nil, fold([@create, add_title]), @context)

        insert_task()

        {pid, monitor_ref} =
          spawn_monitor(fn ->
            route(scratch, fn ->
              outcome =
                try do
                  refresh!(migrations, fold(migrations), @context)
                catch
                  kind, _reason -> kind
                end

              send(test_pid, {:outcome, outcome, Process.info(self(), :trap_exit)})
            end)
          end)

        capture_log(fn ->
          assert_receive {:DOWN, ^monitor_ref, :process, ^pid, reason}, 30_000
          assert reason == :normal
        end)

        assert_received {:outcome, :exit, {:trap_exit, false}}
      end)
    end

    test "acts on an exit signal of a process its caller was linked to before it, sent while it ran, once that process is gone",
         %{scratch: scratch} do
      add_title = add_title("20260814091522000")

      body = """
      update_entity_type MyApp.Task do
        add_attribute :code, :string, optional: true, backfill: fn title -> String.upcase(title) end
      end
      """

      # As a formatter plugin can rewrite it when finalize formats the file.
      rewrite = &String.replace(&1, "String.upcase(title)", "title |> String.upcase()")

      applied = compiled_migration("draft", body)
      finalized = compiled_migration("20260815091522000", rewrite.(body))
      model = fold([@create, add_title])
      migrations = [@create, add_title, finalized]
      test_pid = self()

      route(scratch, fn ->
        boot([@create, add_title], nil, model, @context)
        Migrator.apply_draft_ops!(applied, applied.ops, model, @context)

        {pid, monitor_ref} =
          spawn_monitor(fn ->
            parent =
              spawn_link(fn ->
                receive do
                  :stop -> exit(:shutdown)
                end
              end)

            # The parent stops while the refresh compares the fns, and is gone before it returns.
            format = fn text ->
              if Process.alive?(parent) do
                parent_ref = Process.monitor(parent)
                send(parent, :stop)

                receive do
                  {:DOWN, ^parent_ref, :process, _pid, _reason} -> :ok
                end
              end

              rewrite.(text)
            end

            route(scratch, fn ->
              refresh!(migrations, fold(migrations), Map.put(@context, :format, format))
            end)

            send(test_pid, :went_on)
          end)

        assert_receive {:DOWN, ^monitor_ref, :process, ^pid, :shutdown}, 30_000
        refute_received :went_on

        # The refresh ran to its end before the exit took the caller down.
        assert applied_versions() == [@create.version, add_title.version, finalized.version]
        assert Migrator.draft_row() == nil
      end)
    end

    test "applies nothing to a database schema reconciliation manages", %{scratch: scratch} do
      route(scratch, fn ->
        SchemaReconciler.ensure_managed!(%{otp_app: "hologram", env: "dev"})

        assert refresh!([@create], fold([@create]), @context) == :ok

        assert applied_versions() == []
      end)
    end
  end

  describe "converge_plan/2" do
    test "builds the plan's indexes when the database is in step", %{scratch: scratch} do
      model = fold([@create])

      route(scratch, fn ->
        :in_step = boot([@create], nil, model, @context)

        refute index_exists?(@index)

        assert converge_plan(plan(model), [@create]) == :ok

        assert index_exists?(@index)
      end)
    end

    test "skips a database that isn't in step", %{scratch: scratch} do
      model = fold([@create])

      route(scratch, fn ->
        :mismatch = boot([@create], draft(add_title("20260814091522000").ops), model, @context)

        assert converge_plan(plan(model), [@create]) == :ok

        refute index_exists?(@index)
      end)
    end

    test "logs a step that fails and leaves the plan unstored", %{scratch: scratch} do
      model = fold([@create])

      route(scratch, fn ->
        :in_step = boot([@create], nil, model, @context)

        # A table in the way of the index the plan builds.
        {:ok, _result} =
          Connection.query(~s{CREATE TABLE "hologram_data"."#{@index}" ("id" integer)})

        log = capture_log(fn -> assert converge_plan(plan(model), [@create]) == :ok end)

        assert log =~ "Hologram: building the indexes the queries need in the dev database failed"
        assert :persistent_term.get({Hologram.Migrator.Dev, :plan}, nil) == nil
      end)
    end

    # Ops applying while it converges, as a refresh's, forget the plan the way this test does.
    test "leaves the plan unstored when ops applied while it converged", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      model = fold([@create])
      test_pid = self()

      route(scratch, fn ->
        :in_step = boot([@create], nil, model, @context)

        # An open transaction holding the task table pauses the index build.
        {:ok, blocker} = Postgrex.start_link(scratch_opts)
        Postgrex.query!(blocker, "BEGIN", [])

        Postgrex.query!(
          blocker,
          ~s{LOCK TABLE "hologram_data"."my_app_task" IN ROW EXCLUSIVE MODE},
          []
        )

        converging =
          Task.async(fn ->
            route(scratch, fn ->
              send(test_pid, :converging)
              converge_plan(plan(model), [@create])
            end)
          end)

        assert_receive :converging
        wait_for_blocked_sessions(scratch_opts, 1)

        :persistent_term.put({Hologram.Migrator.Dev, :plan_generation}, make_ref())
        Postgrex.query!(blocker, "ROLLBACK", [])

        assert Task.await(converging, 30_000) == :ok
        assert index_exists?(@index)
        assert :persistent_term.get({Hologram.Migrator.Dev, :plan}, nil) == nil
      end)
    end

    test "converges the stored plan again after a converge to another plan failed", %{
      scratch: scratch
    } do
      model = fold([@create])
      stored = plan(model)
      blocked = "my_app_task_blocked_$idx"

      # The stored plan with one more index, which a table is in the way of.
      other =
        Map.update!(stored, "my_app_task", &Map.put(&1, blocked, Map.fetch!(&1, @index)))

      route(scratch, fn ->
        :in_step = boot([@create], nil, model, @context)
        converge_plan(stored, [@create])

        {:ok, _result} =
          Connection.query(~s{CREATE TABLE "hologram_data"."#{blocked}" ("id" integer)})

        capture_log(fn -> converge_plan(other, [@create]) end)

        # What the failed converge's steps could have dropped.
        {:ok, _result} = Connection.query(~s(DROP INDEX "hologram_data"."#{@index}"))

        assert converge_plan(stored, [@create]) == :ok

        assert index_exists?(@index)
      end)
    end

    test "skips a plan it converged to already", %{scratch: scratch} do
      model = fold([@create])

      route(scratch, fn ->
        :in_step = boot([@create], nil, model, @context)
        converge_plan(plan(model), [@create])
        {:ok, _result} = Connection.query(~s(DROP INDEX "hologram_data"."#{@index}"))

        assert converge_plan(plan(model), [@create]) == :ok

        refute index_exists?(@index)
      end)
    end

    # A converge that checked the generation, then stored its plan once ops forgot it, stores it
    # with the generation it began in, the way this test does.
    test "converges a plan stored after ops forgot its generation", %{scratch: scratch} do
      model = fold([@create])

      route(scratch, fn ->
        :in_step = boot([@create], nil, model, @context)
        converge_plan(plan(model), [@create])
        {:ok, _result} = Connection.query(~s(DROP INDEX "hologram_data"."#{@index}"))

        {_generation, stored} = :persistent_term.get({Hologram.Migrator.Dev, :plan})
        :persistent_term.put({Hologram.Migrator.Dev, :plan}, {make_ref(), stored})

        assert converge_plan(plan(model), [@create]) == :ok

        assert index_exists?(@index)
      end)
    end
  end

  describe "reload/4" do
    test "builds an index the model derives that's absent", %{
      scratch: scratch
    } do
      migrations = [@create, unique_slug("20260814091522000")]
      model = fold(migrations)

      route(scratch, fn ->
        :in_step = boot(migrations, nil, model, @context)
        drop_index(@slug_index)

        assert reload(migrations, nil, model, @context) == :in_step

        assert index_exists?(@slug_index)
        assert stored_status() == :in_step
      end)
    end

    # What a migration replacing the key leaves when it stops before its tail drops the old index.
    test "drops a retired unique index whose replacement is built", %{scratch: scratch} do
      migrations = [@create, unique_slug("20260814091522000")]
      model = fold(migrations)
      retired_index = Mapper.retired_index_name(@slug_index)

      route(scratch, fn ->
        :in_step = boot(migrations, nil, model, @context)

        {:ok, _result} =
          Connection.query(
            ~s|CREATE UNIQUE INDEX "#{retired_index}" ON "hologram_data"."my_app_task" ("slug")|
          )

        capture_log(fn ->
          assert reload(migrations, nil, model, @context) == :in_step
        end)

        refute index_exists?(retired_index)
        assert index_exists?(@slug_index)
      end)
    end

    test "logs a repair that raises", %{scratch: scratch} do
      migrations = [@create, unique_slug("20260814091522000")]
      model = fold(migrations)

      route(scratch, fn ->
        :in_step = boot(migrations, nil, model, @context)
        drop_index(@slug_index)
        insert_slug_task("taken")
        insert_slug_task("taken")

        log = capture_log(fn -> assert reload(migrations, nil, model, @context) == :mismatch end)

        assert log =~
                 "Hologram: repairing the indexes of the dev database failed: found 1 duplicate key"

        refute index_exists?(@slug_index)
        assert stored_status() == :mismatch

        {:ok, _result} = Connection.query(~s{DELETE FROM "hologram_data"."my_app_task"})

        assert reload(migrations, nil, model, @context) == :in_step
        assert index_exists?(@slug_index)
        assert stored_status() == :in_step
      end)
    end

    # The status endpoint and the request guard read the stored status while the repair runs.
    test "stores a mismatch until the repair succeeds", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      migrations = [@create, unique_slug("20260814091522000")]
      model = fold(migrations)
      test_pid = self()

      route(scratch, fn ->
        :in_step = boot(migrations, nil, model, @context)
        drop_index(@slug_index)

        # An open transaction holding the task table pauses the index build.
        {:ok, blocker} = Postgrex.start_link(scratch_opts)
        Postgrex.query!(blocker, "BEGIN", [])

        Postgrex.query!(
          blocker,
          ~s{LOCK TABLE "hologram_data"."my_app_task" IN ROW EXCLUSIVE MODE},
          []
        )

        reloading =
          Task.async(fn ->
            route(scratch, fn ->
              send(test_pid, :reloading)
              reload(migrations, nil, model, @context)
            end)
          end)

        assert_receive :reloading
        wait_for_blocked_sessions(scratch_opts, 1)

        assert stored_status() == :mismatch

        Postgrex.query!(blocker, "ROLLBACK", [])

        assert Task.await(reloading, 30_000) == :in_step
        assert index_exists?(@slug_index)
        assert stored_status() == :in_step
      end)
    end

    test "stores a mismatch while a finalized migration it applies is held up", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      migrations = [@create, unique_slug("20260814091522000")]
      model = fold(migrations)
      test_pid = self()

      route(scratch, fn ->
        :in_step = boot([@create], nil, fold([@create]), @context)

        # An open transaction holding the task table pauses the migration's apply.
        {:ok, blocker} = Postgrex.start_link(scratch_opts)
        Postgrex.query!(blocker, "BEGIN", [])

        Postgrex.query!(
          blocker,
          ~s{LOCK TABLE "hologram_data"."my_app_task" IN ROW EXCLUSIVE MODE},
          []
        )

        reloading =
          Task.async(fn ->
            route(scratch, fn ->
              send(test_pid, :reloading)
              reload(migrations, nil, model, @context)
            end)
          end)

        assert_receive :reloading
        wait_for_blocked_sessions(scratch_opts, 1)

        assert stored_status() == :mismatch

        Postgrex.query!(blocker, "ROLLBACK", [])

        assert Task.await(reloading, 30_000) == :in_step
        assert index_exists?(@slug_index)
        assert stored_status() == :in_step
      end)
    end

    # Another process, as a generator run, takes the migration lock between the reload's refresh and
    # its repair, and applies a migration the reload's files don't have, one removing the index. The
    # test holds the status lock until it took the migration lock, as the reload holds it to store
    # its status once the refresh released the migration lock.
    test "repairs nothing once the database moved past the model while the repair waited for the migration lock",
         %{scratch: scratch, scratch_opts: scratch_opts} do
      migrations = [@create, unique_slug("20260814091522000")]
      model = fold(migrations)
      test_pid = self()

      route(scratch, fn ->
        :in_step = boot([@create], nil, fold([@create]), @context)

        # An open transaction holding the task table pauses the refresh under the migration lock.
        {:ok, blocker} = Postgrex.start_link(scratch_opts)
        Postgrex.query!(blocker, "BEGIN", [])

        Postgrex.query!(
          blocker,
          ~s{LOCK TABLE "hologram_data"."my_app_task" IN ROW EXCLUSIVE MODE},
          []
        )

        reloading =
          Task.async(fn ->
            route(scratch, fn ->
              send(test_pid, :reloading)
              reload(migrations, nil, model, @context)
            end)
          end)

        assert_receive :reloading
        wait_for_blocked_sessions(scratch_opts, 1)

        status_lock =
          Task.async(fn ->
            :global.trans({{Hologram.Migrator.Dev, :status}, self()}, fn ->
              send(test_pid, :status_locked)

              receive do
                :release -> :ok
              end
            end)
          end)

        assert_receive :status_locked
        stamp_before = :persistent_term.get({Hologram.Migrator.Dev, :status_stamp})

        Postgrex.query!(blocker, "ROLLBACK", [])

        {:ok, holder} = Postgrex.start_link(scratch_opts)

        wait_until(
          fn ->
            %Postgrex.Result{rows: [[taken?]]} =
              Postgrex.query!(holder, "SELECT pg_try_advisory_lock($1)", [@migration_lock_key])

            taken?
          end,
          30_000
        )

        send(status_lock.pid, :release)
        Task.await(status_lock)

        # The reload stored its held status, and its repair waits for the migration lock.
        wait_until(
          fn ->
            :persistent_term.get({Hologram.Migrator.Dev, :status_stamp}) != stamp_before
          end,
          30_000
        )

        drop_index(@slug_index)

        "20260815091522000"
        |> migration([])
        |> Migrator.record_applied(
          DateTime.utc_now(:microsecond),
          @context.hologram_version,
          model
        )

        Postgrex.query!(holder, "SELECT pg_advisory_unlock($1)", [@migration_lock_key])

        assert Task.await(reloading, 30_000) == :out_of_step
        refute index_exists?(@slug_index)
        assert stored_status() == :out_of_step
      end)
    end

    test "boot/4 returns and stores a mismatch when the repair raises", %{scratch: scratch} do
      migrations = [@create, unique_slug("20260814091522000")]
      model = fold(migrations)

      route(scratch, fn ->
        :in_step = boot(migrations, nil, model, @context)
        drop_index(@slug_index)
        insert_slug_task("taken")
        insert_slug_task("taken")

        log = capture_log(fn -> assert boot(migrations, nil, model, @context) == :mismatch end)

        assert log =~
                 "Hologram: repairing the indexes of the dev database failed: found 1 duplicate key"

        assert stored_status() == :mismatch
      end)
    end
  end

  describe "Hologram.Migrator.run/3" do
    test "refuses a dev database schema reconciliation manages", %{scratch: scratch} do
      route(scratch, fn ->
        SchemaReconciler.ensure_managed!(%{otp_app: "hologram", env: "dev"})

        expected_msg =
          "the configured database is managed by schema reconciliation, which builds test " <>
            "databases from the data model - migrations never apply to one - " <>
            "point the config at a database of this environment"

        assert_raise RuntimeError, expected_msg, fn ->
          Migrator.run([@create], fold([@create]), @context)
        end

        assert applied_versions() == []
      end)
    end
  end

  describe "Hologram.DB.reload/2" do
    test "in dev, records the data model of the given modules and computes the status against it",
         %{scratch: scratch} do
      mapping = DB.mapping()
      System.put_env("HOLOGRAM_ENV", "dev")

      on_exit(fn ->
        System.delete_env("HOLOGRAM_ENV")
        :persistent_term.put(DB.mapping_key(), mapping)
      end)

      # Fewer modules than the build's, whose model Model.current/0 gives.
      entity_types = [Module1]
      role_modules = []
      model = Model.from_modules(entity_types, role_modules)

      route(scratch, fn ->
        :in_step = boot([], nil, Model.empty(), @context)

        assert DB.reload(entity_types, role_modules) == :ok

        assert {:ok, %{model: ^model}} = recorded_model(model)
      end)

      # No migration produces the modules' model.
      assert stored_status() == :mismatch

      # The empty model, which no migrations produce and the build's model doesn't match.
      route(scratch, fn ->
        assert DB.reload([], []) == :ok
      end)

      assert stored_status() == :in_step
    end

    test "in dev, stores a mismatch when the app has two migration drafts", %{scratch: scratch} do
      mapping = DB.mapping()
      System.put_env("HOLOGRAM_ENV", "dev")

      on_exit(fn ->
        System.delete_env("HOLOGRAM_ENV")
        :persistent_term.put(DB.mapping_key(), mapping)
      end)

      drafts = [compile_migration("draft", ""), compile_migration("draft", "")]

      spec =
        {:application, :hologram_dev_boot_two_drafts_fixture_app,
         applications: [:hologram],
         description: ~c"fixture",
         modules: drafts,
         registered: [],
         vsn: ~c"0.0.0"}

      :ok = :application.load(spec)
      on_exit(fn -> :application.unload(:hologram_dev_boot_two_drafts_fixture_app) end)

      route(scratch, fn ->
        :in_step = boot([], nil, Model.empty(), @context)

        assert_raise Hologram.CompileError, fn -> DB.reload([], []) end
      end)

      assert stored_status() == :mismatch
    end
  end
end
