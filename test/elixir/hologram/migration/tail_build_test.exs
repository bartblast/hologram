defmodule Hologram.Migration.TailBuildTest do
  # The applier's TAIL: the index builds a migration file cannot carry inside its own
  # transaction, because PostgreSQL forbids a concurrent build in a transaction. They run
  # after the file commits, which puts them outside every guarantee the file itself has.
  #
  # What this pins is where the tail now sits. It used to be the ONLY gated part of the
  # procedure - the files applied under a key of their own and released it at each commit,
  # and the tail then took a second key of its own to build under. That gap between the two
  # was issue #1077: another node took the applier key the moment a file committed and ran
  # the next file's ALTER TABLE straight into the build this one had just started.
  #
  # One key covers the whole procedure now, so the gate is not around the tail but around
  # everything: a node that cannot have the key has not claimed the database, has not applied
  # a file, and has not begun a build. The tail rides inside that, on the session already
  # holding the key, which by then has no open transaction - which is exactly what a
  # concurrent build needs.
  #
  # Entry 47's fix shipped with no test of its own, naming this tier as where it becomes
  # testable: the sandbox cannot run a concurrent build at all, and the cluster suite reaches
  # the race only when two peers happen to arrive together - which it did twice, both times
  # after days of looking like a flake.
  #
  # async: false - every test of the tier opens raw sessions beside its scratch connection,
  # several in the contention suites, so the tier's modules run one at a time to keep the
  # server's connection count bounded.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import Hologram.Migrator

  alias Hologram.DB.Connection
  alias Hologram.DB.ModelHistory
  alias Hologram.Entity.Model

  @context %{
    otp_app: "hologram",
    env: "test",
    hologram_version: "0.5.0"
  }

  # Derived for the unique attribute the second file declares. Its table is created by the FIRST
  # file, which is what sends this build to the tail rather than into the transaction.
  @index "my_app_task_slug_$uidx"

  @insert_task """
  INSERT INTO "hologram_data"."my_app_task" ("id", "slug", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
  VALUES (gen_random_uuid(), $1, now(), now(), 0, now(), 0, now(), '{}')
  """

  @insert_kind_task """
  INSERT INTO "hologram_data"."my_app_task" ("id", "slug", "kind", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
  VALUES (gen_random_uuid(), $1, $2, now(), now(), 0, now(), 0, now(), '{}')
  """

  @insert_coded_task """
  INSERT INTO "hologram_data"."my_app_task" ("id", "slug", "code", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
  VALUES (gen_random_uuid(), $1, $2, now(), now(), 0, now(), 0, now(), '{}')
  """

  @duplicate_code_msg ~s{found 1 duplicate key in "my_app_task" over ("code") - } <>
                        "a unique index cannot be built while rows repeat a key - " <>
                        "update the rows or drop the unique declaration"

  @insert_note """
  INSERT INTO "hologram_data"."my_app_note" ("id", "slug", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
  VALUES (gen_random_uuid(), $1, now(), now(), 0, now(), 0, now(), '{}')
  """

  # The value of Hologram.Migrator's @advisory_lock_key, hardcoded for the same reason as in
  # the contention suite: the key is frozen, so a test that followed a change to it would
  # hide what it exists to catch.
  @migration_lock_key -335_777_576_117_788_795

  # Hologram.Migrator's @migration_lock_poll_interval_ms - the cadence a waiting node retries
  # at.
  @poll_interval_ms 1_000

  defp applied_versions_of(session) do
    statement = ~s{SELECT "version" FROM "hologram_system"."migration" ORDER BY "version"}

    %{rows: rows} = Postgrex.query!(session, statement, [])

    Enum.map(rows, fn [version] -> ModelHistory.decode_version(version) end)
  end

  # Whether the database has been claimed at all. The system tables do not exist until the
  # guard creates them, so this is the earliest observable step of the whole procedure - and
  # therefore what proves a waiting node has not started rather than merely not finished.
  defp hologram_schema_count(session) do
    statement = """
    SELECT COUNT(*)
    FROM pg_catalog.pg_namespace
    WHERE "nspname" IN ('hologram_data', 'hologram_system')
    """

    %{rows: [[count]]} = Postgrex.query!(session, statement, [])

    count
  end

  # Unique beside valid, because a declaration-derived unique index has two things to prove:
  # that PostgreSQL enforces it at all, and that its concurrent build finished.
  defp index_flags(session, index \\ @index) do
    statement = """
    SELECT i."indisunique", i."indisvalid"
    FROM pg_catalog.pg_index i
    JOIN pg_catalog.pg_class ic ON ic.oid = i."indexrelid"
    JOIN pg_catalog.pg_class c ON c.oid = i."indrelid"
    JOIN pg_catalog.pg_namespace n ON n.oid = c."relnamespace"
    WHERE n."nspname" = 'hologram_data' AND ic."relname" = $1
    """

    case Postgrex.query!(session, statement, [index]) do
      %{rows: [[unique?, valid?]]} -> %{unique: unique?, valid: valid?}
      %{rows: []} -> :absent
    end
  end

  defp retired_indexes(session) do
    statement = """
    SELECT "indexname" FROM pg_catalog.pg_indexes
    WHERE "schemaname" = 'hologram_data' AND "indexname" LIKE '%$old_uidx'
    """

    %{rows: rows} = Postgrex.query!(session, statement, [])

    Enum.map(rows, fn [index] -> index end)
  end

  defp index_definition(session, index) do
    statement = """
    SELECT "indexdef" FROM pg_catalog.pg_indexes
    WHERE "schemaname" = 'hologram_data' AND "indexname" = $1
    """

    %{rows: [[indexdef]]} = Postgrex.query!(session, statement, [index])

    indexdef
  end

  defp insert_task(slug) do
    {:ok, _result} = try_insert_task(slug)
  end

  defp insert_task(slug, kind) do
    {:ok, _result} = Connection.query(@insert_kind_task, [slug, kind])
  end

  # A unique code on the task, of its own file.
  defp coded_file do
    migration("20260813143000000", [
      %{
        op: :add_attribute,
        entity_type: MyApp.Task,
        name: :code,
        type: :string,
        opts: [optional: true, unique: true],
        line: 3
      }
    ])
  end

  defp invalidate_index(observer, index) do
    Postgrex.query!(
      observer,
      """
      UPDATE pg_catalog.pg_index SET "indisvalid" = false, "indisready" = false
      WHERE "indexrelid" = '"hologram_data"."#{index}"'::regclass
      """,
      []
    )
  end

  # What a node that stopped leaves of the code's key, retired under the task key's retired name
  # before a column rename gave the code that name, and kept through the pending files: the code's
  # new index left invalid over repeats. A plain index here, so the rows can repeat its column.
  defp leave_code_leftover(observer) do
    Postgrex.query!(
      observer,
      ~s{CREATE INDEX "my_app_task_slug_kind_$old_uidx" ON "hologram_data"."my_app_task" ("code")},
      []
    )

    invalidate_index(observer, "my_app_task_code_$uidx")

    for slug <- ["alpha", "beta"] do
      Postgrex.query!(observer, @insert_coded_task, [slug, "taken"])
    end
  end

  # A task with an optional kind and slug, each of its own file's key tests.
  defp kind_and_slug_file do
    migration("20260813091522000", [
      %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
      %{
        op: :add_attribute,
        entity_type: MyApp.Task,
        name: :kind,
        type: :string,
        opts: [optional: true],
        line: 4
      },
      %{
        op: :add_attribute,
        entity_type: MyApp.Task,
        name: :slug,
        type: :string,
        opts: [optional: true],
        line: 5
      }
    ])
  end

  # The key of slug_kind_key_file/0 gaining a condition on its slug, with every task left without
  # a kind given "plain".
  defp loosened_key_file do
    migration("20260813150000000", [
      %{op: :delete_unique, entity_type: MyApp.Task, fields: [:slug, :kind], line: 3},
      %{
        op: :add_unique,
        entity_type: MyApp.Task,
        fields: [:slug, :kind],
        opts: [when: [slug: {:!=, nil}]],
        line: 4
      },
      %{
        op: :update_attribute,
        entity_type: MyApp.Task,
        name: :kind,
        changes: [optional: false, backfill: "plain"],
        line: 5
      }
    ])
  end

  defp reordered_key_file do
    migration("20260813150000000", [
      %{op: :delete_unique, entity_type: MyApp.Task, fields: [:slug, :kind], line: 3},
      %{op: :add_unique, entity_type: MyApp.Task, fields: [:kind, :slug], opts: [], line: 4}
    ])
  end

  defp slug_kind_key_file do
    migration("20260813142237000", [
      %{op: :add_unique, entity_type: MyApp.Task, fields: [:slug, :kind], opts: [], line: 3}
    ])
  end

  defp try_insert_task(slug) do
    Connection.query(@insert_task, [slug])
  end

  defp migration(version, ops) do
    %{version: version, path: "app/migrations/#{version}.ex", ops: ops}
  end

  setup %{scratch_opts: scratch_opts} do
    create =
      migration("20260813091522000", [
        %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :slug,
          type: :string,
          opts: [optional: true],
          line: 4
        }
      ])

    # my_app_task already stands when this file runs, so its index cannot be built inside
    # the file's transaction - the renderer puts it in the tail and stamps it concurrent.
    unique =
      migration("20260813142237000", [
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :slug,
          changes: [unique: true],
          line: 3
        }
      ])

    first_model = Model.fold(Model.empty(), create.ops)
    full_model = Model.fold(first_model, unique.ops)

    observer = start_supervised!({Postgrex, scratch_opts}, id: :observer)

    [chain: [create, unique], full_model: full_model, observer: observer]
  end

  describe "run/3" do
    # The tail's happy path, over a table that already carries rows - the shape a real deploy
    # meets. An empty table would prove less: a concurrent build over one finishes between two
    # statements, so nothing about the build being concurrent would be exercised.
    test "builds a unique index of a populated table in the tail, valid and enforced", %{
      observer: observer,
      scratch: scratch
    } do
      create =
        migration("20260813091522000", [
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            type: :string,
            opts: [optional: true],
            line: 4
          }
        ])

      unique =
        migration("20260813142237000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            changes: [unique: true],
            line: 3
          }
        ])

      first_model = Model.fold(Model.empty(), create.ops)
      full_model = Model.fold(first_model, unique.ops)

      route(scratch, fn ->
        :ok = run([create], first_model, @context)

        insert_task("alpha")
        insert_task("beta")

        :ok = run([create, unique], full_model, @context)
      end)

      assert applied_versions_of(observer) == ["20260813091522000", "20260813142237000"]

      assert index_flags(observer, "my_app_task_slug_$uidx") == %{unique: true, valid: true}
    end

    # The build runs after the whole file, so it is built under the names the file leaves -
    # under the old ones it would meet a column the rename took away, and the rename of its
    # index would find nothing built yet to rename.
    test "builds a unique index added before a rename over the renamed column", %{
      observer: observer,
      scratch: scratch
    } do
      create =
        migration("20260813091522000", [
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            type: :string,
            opts: [optional: true],
            line: 4
          }
        ])

      unique =
        migration("20260813142237000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            changes: [unique: true],
            line: 3
          },
          %{op: :rename_attribute, entity_type: MyApp.Task, from: :slug, to: :handle, line: 4}
        ])

      first_model = Model.fold(Model.empty(), create.ops)
      full_model = Model.fold(first_model, unique.ops)

      route(scratch, fn ->
        :ok = run([create], first_model, @context)

        insert_task("alpha")
        insert_task("beta")

        :ok = run([create, unique], full_model, @context)
      end)

      assert applied_versions_of(observer) == ["20260813091522000", "20260813142237000"]

      assert index_flags(observer, "my_app_task_handle_$uidx") == %{unique: true, valid: true}

      statement = """
      SELECT "indexdef" FROM pg_catalog.pg_indexes
      WHERE "schemaname" = 'hologram_data' AND "indexname" = 'my_app_task_handle_$uidx'
      """

      assert %{rows: [[indexdef]]} = Postgrex.query!(observer, statement, [])
      assert indexdef =~ ~s{(handle)}
    end

    test "builds a compound key added before a rename over the renamed column", %{
      observer: observer,
      scratch: scratch
    } do
      create =
        migration("20260813091522000", [
          %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :kind,
            type: :string,
            opts: [optional: true],
            line: 4
          },
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :slug,
            type: :string,
            opts: [optional: true],
            line: 5
          }
        ])

      unique =
        migration("20260813142237000", [
          %{op: :add_unique, entity_type: MyApp.Task, fields: [:kind, :slug], opts: [], line: 3},
          %{op: :rename_attribute, entity_type: MyApp.Task, from: :slug, to: :handle, line: 4}
        ])

      first_model = Model.fold(Model.empty(), create.ops)
      full_model = Model.fold(first_model, unique.ops)

      route(scratch, fn ->
        :ok = run([create], first_model, @context)

        insert_task("alpha")
        insert_task("beta")

        :ok = run([create, unique], full_model, @context)
      end)

      index = "my_app_task_kind_handle_$uidx"

      assert index_flags(observer, index) == %{unique: true, valid: true}

      statement = """
      SELECT "indexdef" FROM pg_catalog.pg_indexes
      WHERE "schemaname" = 'hologram_data' AND "indexname" = $1
      """

      assert %{rows: [[indexdef]]} = Postgrex.query!(observer, statement, [index])
      assert indexdef =~ ~s{(kind, handle)}
    end

    test "builds a key with a condition over rows holding nil in its field", %{
      observer: observer,
      scratch: scratch
    } do
      create = kind_and_slug_file()

      keyed =
        migration("20260813142237000", [
          %{
            op: :add_unique,
            entity_type: MyApp.Task,
            fields: [:slug, :kind],
            opts: [when: [kind: {:!=, nil}]],
            line: 3
          }
        ])

      first_model = Model.fold(Model.empty(), create.ops)
      full_model = Model.fold(first_model, keyed.ops)

      route(scratch, fn ->
        :ok = run([create], first_model, @context)

        insert_task("alpha")
        insert_task("alpha")
        insert_task("alpha")

        :ok = run([create, keyed], full_model, @context)
      end)

      index = "my_app_task_slug_kind_$uidx"

      assert index_flags(observer, index) == %{unique: true, valid: true}
      assert index_definition(observer, index) =~ "NULLS NOT DISTINCT WHERE (kind IS NOT NULL)"
    end

    test "replaces the index of a key gaining a condition", %{
      observer: observer,
      scratch: scratch
    } do
      create = kind_and_slug_file()

      keyed =
        migration("20260813142237000", [
          %{op: :add_unique, entity_type: MyApp.Task, fields: [:slug, :kind], opts: [], line: 3}
        ])

      conditioned =
        migration("20260813150000000", [
          %{op: :delete_unique, entity_type: MyApp.Task, fields: [:slug, :kind], line: 3},
          %{
            op: :add_unique,
            entity_type: MyApp.Task,
            fields: [:slug, :kind],
            opts: [when: [kind: {:!=, nil}]],
            line: 4
          }
        ])

      keyed_model = Model.fold(Model.empty(), create.ops ++ keyed.ops)
      full_model = Model.fold(keyed_model, conditioned.ops)

      index = "my_app_task_slug_kind_$uidx"

      route(scratch, fn ->
        :ok = run([create, keyed], keyed_model, @context)

        insert_task("alpha")
        insert_task("beta")

        assert {:error, %Postgrex.Error{postgres: %{code: :unique_violation}}} =
                 try_insert_task("alpha")

        :ok = run([create, keyed, conditioned], full_model, @context)

        insert_task("alpha")
      end)

      assert index_flags(observer, index) == %{unique: true, valid: true}
      assert index_definition(observer, index) =~ "WHERE (kind IS NOT NULL)"
      assert retired_indexes(observer) == []
    end

    test "replaces the index of a key whose field order changed", %{
      observer: observer,
      scratch: scratch
    } do
      create = kind_and_slug_file()
      keyed = slug_kind_key_file()
      reordered = reordered_key_file()

      keyed_model = Model.fold(Model.empty(), create.ops ++ keyed.ops)
      full_model = Model.fold(keyed_model, reordered.ops)

      route(scratch, fn ->
        :ok = run([create, keyed], keyed_model, @context)

        insert_task("alpha")
        insert_task("beta")

        :ok = run([create, keyed, reordered], full_model, @context)

        assert {:error, %Postgrex.Error{postgres: %{code: :unique_violation}}} =
                 try_insert_task("alpha")
      end)

      assert index_flags(observer, "my_app_task_kind_slug_$uidx") == %{unique: true, valid: true}
      assert index_flags(observer, "my_app_task_slug_kind_$uidx") == :absent
      assert retired_indexes(observer) == []
    end

    # A key gaining a condition in a file that then fills its column: the rows the fill gives a
    # kind repeat the old key, which counts a nil slug as a value, and not the new one, which
    # leaves rows without a slug out. The new index builds inside the file's transaction, with
    # the old one dropped, so the old rules never meet the fill.
    test "builds a replaced key's index in the file when the file writes the key's columns", %{
      observer: observer,
      scratch: scratch
    } do
      create = kind_and_slug_file()
      keyed = slug_kind_key_file()
      loosened = loosened_key_file()

      keyed_model = Model.fold(Model.empty(), create.ops ++ keyed.ops)
      full_model = Model.fold(keyed_model, loosened.ops)

      index = "my_app_task_slug_kind_$uidx"

      route(scratch, fn ->
        :ok = run([create, keyed], keyed_model, @context)

        insert_task(nil, nil)
        insert_task(nil, "plain")

        :ok = run([create, keyed, loosened], full_model, @context)
      end)

      assert index_flags(observer, index) == %{unique: true, valid: true}
      assert index_definition(observer, index) =~ "WHERE (slug IS NOT NULL)"
      assert retired_indexes(observer) == []
    end

    test "refuses a file whose writes of a replaced key's columns repeat the new key", %{
      observer: observer,
      scratch: scratch
    } do
      create = kind_and_slug_file()
      keyed = slug_kind_key_file()
      loosened = loosened_key_file()

      keyed_model = Model.fold(Model.empty(), create.ops ++ keyed.ops)
      full_model = Model.fold(keyed_model, loosened.ops)

      index = "my_app_task_slug_kind_$uidx"

      route(scratch, fn ->
        :ok = run([create, keyed], keyed_model, @context)

        insert_task("alpha", nil)
        insert_task("alpha", "plain")

        expected_msg =
          ~s{found 1 duplicate key in "my_app_task" over ("slug", "kind") - } <>
            "a unique index cannot be built while rows repeat a key - " <>
            "update the rows or drop the unique declaration"

        assert_error RuntimeError, expected_msg, fn ->
          run([create, keyed, loosened], full_model, @context)
        end
      end)

      assert index_flags(observer, index) == %{unique: true, valid: true}
      refute index_definition(observer, index) =~ "WHERE"
      assert retired_indexes(observer) == []
    end

    # A leftover of a table renamed since, whose retired name another table's index holds. The boot
    # keeps it through the pending files, since the note's key over its column has an index a build
    # left invalid over repeats, so the name is still taken when the file retires the task's key.
    # Neither index can go, so the file refuses, and the task's key keeps its index. The leftover is
    # a plain index here, so the rows can repeat its column.
    test "refuses to replace a key whose retired name another table's index holds", %{
      observer: observer,
      scratch: scratch
    } do
      create = kind_and_slug_file()
      keyed = slug_kind_key_file()

      note =
        migration("20260813143000000", [
          %{op: :create_entity_type, entity_type: MyApp.Note, line: 3},
          %{
            op: :add_attribute,
            entity_type: MyApp.Note,
            name: :slug,
            type: :string,
            opts: [optional: true, unique: true],
            line: 4
          }
        ])

      reordered = reordered_key_file()

      noted_model = Model.fold(Model.empty(), create.ops ++ keyed.ops ++ note.ops)
      full_model = Model.fold(noted_model, reordered.ops)

      route(scratch, fn ->
        :ok = run([create, keyed, note], noted_model, @context)

        Postgrex.query!(
          observer,
          ~s{CREATE INDEX "my_app_task_slug_kind_$old_uidx" ON "hologram_data"."my_app_note" ("slug")},
          []
        )

        Postgrex.query!(
          observer,
          """
          UPDATE pg_catalog.pg_index SET "indisvalid" = false, "indisready" = false
          WHERE "indexrelid" = '"hologram_data"."my_app_note_slug_$uidx"'::regclass
          """,
          []
        )

        for _note <- 1..2 do
          Postgrex.query!(observer, @insert_note, ["taken"])
        end

        expected_msg =
          ~s{cannot replace the unique index "my_app_task_slug_kind_$uidx" on table "my_app_task" - } <>
            ~s{the name it would keep enforcing under, "my_app_task_slug_kind_$old_uidx", is held } <>
            ~s{by an index on table "my_app_note" over ("slug") that a deploy that stopped } <>
            "partway left enforcing another unique key until its new index is built - " <>
            "fix any rows that repeat that key, then boot again"

        assert_error RuntimeError, expected_msg, fn ->
          run([create, keyed, note, reordered], full_model, @context)
        end
      end)

      assert index_flags(observer, "my_app_task_slug_kind_$uidx") == %{unique: true, valid: true}
      assert index_flags(observer, "my_app_task_kind_slug_$uidx") == :absent

      assert index_flags(observer, "my_app_task_slug_kind_$old_uidx") == %{
               unique: false,
               valid: true
             }

      assert retired_indexes(observer) == ["my_app_task_slug_kind_$old_uidx"]
    end

    # A leftover of a column renamed since, whose retired name an index over another column of the
    # table holds. The boot keeps it through the pending files, since the task's key over that
    # column has an index a build left invalid over repeats. Neither index can go, so the file
    # refuses, and the replaced key keeps its index.
    test "refuses to replace a key whose retired name an index over other columns holds", %{
      observer: observer,
      scratch: scratch
    } do
      create = kind_and_slug_file()
      keyed = slug_kind_key_file()
      coded = coded_file()
      reordered = reordered_key_file()

      coded_model = Model.fold(Model.empty(), create.ops ++ keyed.ops ++ coded.ops)
      full_model = Model.fold(coded_model, reordered.ops)

      route(scratch, fn ->
        :ok = run([create, keyed, coded], coded_model, @context)

        leave_code_leftover(observer)

        expected_msg =
          ~s{cannot replace the unique index "my_app_task_slug_kind_$uidx" on table "my_app_task" - } <>
            ~s{the name it would keep enforcing under, "my_app_task_slug_kind_$old_uidx", is held } <>
            ~s{by an index on table "my_app_task" over ("code") that a deploy that stopped } <>
            "partway left enforcing another unique key until its new index is built - " <>
            "fix any rows that repeat that key, then boot again"

        assert_error RuntimeError, expected_msg, fn ->
          run([create, keyed, coded, reordered], full_model, @context)
        end
      end)

      assert index_flags(observer, "my_app_task_slug_kind_$uidx") == %{unique: true, valid: true}
      assert index_flags(observer, "my_app_task_kind_slug_$uidx") == :absent

      assert index_flags(observer, "my_app_task_slug_kind_$old_uidx") == %{
               unique: false,
               valid: true
             }
    end

    # A leftover of a column renamed since, under the retired name of another key, whose own key
    # has an index a build left invalid over repeats, so the boot keeps it through the pending
    # files. The file replacing the task's key finds that key's index invalid and drops it rather
    # than retiring it, so the name its tail drops is the leftover's, which stays.
    test "keeps another key's leftover under the retired name a replacement's tail drops", %{
      observer: observer,
      scratch: scratch
    } do
      create = kind_and_slug_file()
      keyed = slug_kind_key_file()
      coded = coded_file()
      reordered = reordered_key_file()

      coded_model = Model.fold(Model.empty(), create.ops ++ keyed.ops ++ coded.ops)
      full_model = Model.fold(coded_model, reordered.ops)

      route(scratch, fn ->
        :ok = run([create, keyed, coded], coded_model, @context)

        leave_code_leftover(observer)
        invalidate_index(observer, "my_app_task_slug_kind_$uidx")

        assert_error RuntimeError, @duplicate_code_msg, fn ->
          run([create, keyed, coded, reordered], full_model, @context)
        end
      end)

      assert index_flags(observer, "my_app_task_kind_slug_$uidx") == %{unique: true, valid: true}

      assert index_flags(observer, "my_app_task_slug_kind_$old_uidx") == %{
               unique: false,
               valid: true
             }
    end

    # The same leftover, and a file filling its column before a later file retires the task's key
    # under the leftover's name: that retirement is another key's, so the fill leaves the leftover,
    # and the later file refuses, since the name is held.
    test "keeps another key's leftover through a fill when a later file retires its name", %{
      observer: observer,
      scratch: scratch
    } do
      create = kind_and_slug_file()
      keyed = slug_kind_key_file()
      coded = coded_file()

      filled =
        migration("20260813144000000", [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :code,
            changes: [optional: false, backfill: "fresh"],
            line: 3
          }
        ])

      reordered = reordered_key_file()

      coded_model = Model.fold(Model.empty(), create.ops ++ keyed.ops ++ coded.ops)
      full_model = Enum.reduce([filled, reordered], coded_model, &Model.fold(&2, &1.ops))

      route(scratch, fn ->
        :ok = run([create, keyed, coded], coded_model, @context)

        leave_code_leftover(observer)
        Postgrex.query!(observer, @insert_coded_task, ["gamma", nil])

        expected_msg =
          ~s{cannot replace the unique index "my_app_task_slug_kind_$uidx" on table "my_app_task" - } <>
            ~s{the name it would keep enforcing under, "my_app_task_slug_kind_$old_uidx", is held } <>
            ~s{by an index on table "my_app_task" over ("code") that a deploy that stopped } <>
            "partway left enforcing another unique key until its new index is built - " <>
            "fix any rows that repeat that key, then boot again"

        assert_error RuntimeError, expected_msg, fn ->
          run([create, keyed, coded, filled, reordered], full_model, @context)
        end
      end)

      assert index_flags(observer, "my_app_task_slug_kind_$old_uidx") == %{
               unique: false,
               valid: true
             }
    end

    # The slug's key gains a condition, then column renames give the code's key's index the name
    # the slug's key was retired from in the same file, so the code's key retires under a numbered
    # name, and the file applies.
    test "replaces two keys whose retired names a column rename would make the same", %{
      observer: observer,
      scratch: scratch
    } do
      create = kind_and_slug_file()
      keyed = slug_kind_key_file()

      code_keyed =
        migration("20260813143000000", [
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :code,
            type: :string,
            opts: [optional: true],
            line: 3
          },
          %{op: :add_unique, entity_type: MyApp.Task, fields: [:code, :kind], opts: [], line: 4}
        ])

      swapped =
        migration("20260813150000000", [
          %{op: :delete_unique, entity_type: MyApp.Task, fields: [:slug, :kind], line: 3},
          %{
            op: :add_unique,
            entity_type: MyApp.Task,
            fields: [:slug, :kind],
            opts: [when: [slug: {:!=, nil}]],
            line: 4
          },
          %{op: :rename_attribute, entity_type: MyApp.Task, from: :slug, to: :handle, line: 5},
          %{op: :rename_attribute, entity_type: MyApp.Task, from: :code, to: :slug, line: 6},
          %{op: :delete_unique, entity_type: MyApp.Task, fields: [:slug, :kind], line: 7},
          %{op: :add_unique, entity_type: MyApp.Task, fields: [:kind, :slug], opts: [], line: 8}
        ])

      keyed_model = Model.fold(Model.empty(), create.ops ++ keyed.ops ++ code_keyed.ops)
      full_model = Model.fold(keyed_model, swapped.ops)

      route(scratch, fn ->
        :ok = run([create, keyed, code_keyed], keyed_model, @context)
        :ok = run([create, keyed, code_keyed, swapped], full_model, @context)
      end)

      assert index_flags(observer, "my_app_task_handle_kind_$uidx") == %{
               unique: true,
               valid: true
             }

      assert index_flags(observer, "my_app_task_kind_slug_$uidx") == %{unique: true, valid: true}
      assert index_flags(observer, "my_app_task_slug_kind_$old_uidx") == :absent
      assert index_flags(observer, "my_app_task_slug_kind_$old_uidx_2") == :absent
    end

    # The issue's case: a node on the release before writes while the tail builds. The build is held
    # in its first wait, before the new index refuses anything: a session queued for the table
    # behind the file's transaction is granted once it commits, and the build waits for it.
    test "keeps a replaced key refusing repeats while its new index is built", %{
      observer: observer,
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      create = kind_and_slug_file()
      keyed = slug_kind_key_file()
      reordered = reordered_key_file()

      keyed_model = Model.fold(Model.empty(), create.ops ++ keyed.ops)
      full_model = Model.fold(keyed_model, reordered.ops)

      route(scratch, fn ->
        :ok = run([create, keyed], keyed_model, @context)

        insert_task("alpha")
        insert_task("beta")
      end)

      writer =
        hold_in_transaction(scratch_opts, String.replace(@insert_task, "$1", "'gamma'"))

      assert_receive {:holding, writer_pid} when writer_pid == writer.pid, 5_000

      applier =
        Task.async(fn ->
          {:ok, session} = Postgrex.start_link(scratch_opts)

          route(session, fn -> run([create, keyed, reordered], full_model, @context) end)
        end)

      wait_for_blocked_sessions(scratch_opts, 1)

      locker =
        hold_in_transaction(
          scratch_opts,
          ~s(LOCK TABLE "hologram_data"."my_app_task" IN ROW EXCLUSIVE MODE)
        )

      wait_for_blocked_sessions(scratch_opts, 2)

      send(writer.pid, :release)
      assert {:ok, :ok} = Task.await(writer)

      assert_receive {:holding, locker_pid} when locker_pid == locker.pid, 5_000

      wait_until(fn ->
        index_flags(observer, "my_app_task_kind_slug_$uidx") == %{unique: true, valid: false}
      end)

      wait_for_blocked_sessions(scratch_opts, 1)

      assert {:error,
              %Postgrex.Error{
                postgres: %{
                  code: :unique_violation,
                  constraint: "my_app_task_slug_kind_$old_uidx"
                }
              }} = Postgrex.query(observer, @insert_task, ["alpha"])

      send(locker.pid, :release)
      assert {:ok, :ok} = Task.await(locker)

      assert Task.await(applier, 30_000) == :ok

      assert index_flags(observer, "my_app_task_kind_slug_$uidx") == %{unique: true, valid: true}
      assert retired_indexes(observer) == []
    end

    test "waits for the migration lock before applying anything", %{
      chain: chain,
      full_model: full_model,
      observer: observer,
      scratch_opts: scratch_opts
    } do
      holder = start_supervised!({Postgrex, scratch_opts}, id: :holder)

      # Another node is somewhere inside its own procedure. This one must not start.
      assert %{rows: [[true]]} =
               Postgrex.query!(holder, "SELECT pg_try_advisory_lock($1)", [@migration_lock_key])

      applier =
        Task.async(fn ->
          {:ok, session} = Postgrex.start_link(scratch_opts)

          route(session, fn -> run(chain, full_model, @context) end)
        end)

      Process.sleep(2 * @poll_interval_ms)

      # Not started, rather than merely not finished: the database is still virgin. Before
      # the one key this assertion would have failed on its first line - the files applied
      # immediately under a key of their own, and only the tail's build waited.
      assert hologram_schema_count(observer) == 0
      assert index_flags(observer) == :absent
      assert Task.yield(applier, 0) == nil

      Postgrex.query!(holder, "SELECT pg_advisory_unlock($1)", [@migration_lock_key])

      assert Task.await(applier, 30_000) == :ok

      # The whole procedure ran once it had the key, tail included: both files recorded, and
      # the index the second file could not build inside its transaction is there and VALID.
      # Valid, not merely present - a concurrent build that fails partway leaves its index in
      # the catalog serving no query while every write maintains it.
      assert applied_versions_of(observer) == ["20260813091522000", "20260813142237000"]
      assert index_flags(observer) == %{unique: true, valid: true}

      # And it let the key go, so the next node is not stranded behind a finished deploy.
      assert %{rows: [[true]]} =
               Postgrex.query!(observer, "SELECT pg_try_advisory_lock($1)", [@migration_lock_key])
    end
  end
end
