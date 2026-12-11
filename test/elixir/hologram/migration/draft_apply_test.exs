defmodule Hologram.Migration.DraftApplyTest do
  # The dev database applying the migration draft, whole or the rest of it, and keeping the draft it
  # applied in the draft system table.
  #
  # The scratch tier, since a failing op has to leave the database as the last commit left it, which
  # only a real transaction shows (see Hologram.Migration.AtomicityTest).
  #
  # async: false - every test of the tier opens raw sessions beside its scratch connection,
  # several in the contention suites, so the tier's modules run one at a time to keep the
  # server's connection count bounded.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import Hologram.Migrator

  alias Hologram.DB.Connection
  alias Hologram.DB.Introspection
  alias Hologram.DB.ModelHistory
  alias Hologram.Entity.Model

  @context %{
    otp_app: "hologram",
    env: "test",
    hologram_version: "0.5.0"
  }

  defp draft(ops, source_code \\ "defmodule MyApp.Migrations.Draft do\nend\n") do
    %{version: :draft, path: "app/migrations/draft.ex", ops: ops, source_code: source_code}
  end

  defp insert_task(title) do
    statement = """
    INSERT INTO "hologram_data"."my_app_task" ("id", "title", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
    VALUES (gen_random_uuid(), $1, now(), now(), 0, now(), 0, now(), '{}')
    """

    {:ok, _result} = Connection.query(statement, [title])
  end

  defp table_columns(table) do
    statement = """
    SELECT a.attname
    FROM pg_catalog.pg_attribute a
    JOIN pg_catalog.pg_class c ON c.oid = a.attrelid
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'hologram_data' AND c.relname = $1
      AND a.attnum > 0 AND NOT a.attisdropped
    ORDER BY a.attname
    """

    {:ok, %{rows: rows}} = Connection.query(statement, [table])

    Enum.map(rows, fn [name] -> name end)
  end

  # A database the finalized migrations built: MyApp.Task with an optional title.
  setup %{scratch: scratch} do
    create = %{
      version: "20260813091522000",
      path: "app/migrations/20260813091522000.ex",
      ops: [
        %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :title,
          type: :string,
          opts: [optional: true],
          line: 4
        }
      ]
    }

    model = Model.fold(Model.empty(), create.ops)

    route(scratch, fn -> :ok = run([create], model, @context) end)

    [model: model]
  end

  describe "apply_draft_ops!/4" do
    test "applies the draft's ops and records the draft in the same transaction", %{
      model: model,
      scratch: scratch
    } do
      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :priority,
          type: :integer,
          opts: [optional: true],
          line: 3
        }
      ]

      draft = draft(ops)
      post_model = Model.fold(model, ops)
      data_model_digest = Model.digest(post_model)

      route(scratch, fn ->
        time_before = DateTime.utc_now(:microsecond)
        assert apply_draft_ops!(draft, ops, model, @context) == post_model
        time_after = DateTime.utc_now(:microsecond)

        assert "priority" in table_columns("my_app_task")

        assert %{
                 applied_at: applied_at,
                 data_model_digest: ^data_model_digest,
                 hologram_version: "0.5.0",
                 ops: ^ops,
                 source_code: "defmodule MyApp.Migrations.Draft do\nend\n"
               } = draft_row()

        assert DateTime.compare(time_before, applied_at) != :gt
        assert DateTime.compare(applied_at, time_after) != :gt

        assert ModelHistory.fetch_model(data_model_digest) ==
                 {:ok, %{hologram_version: "0.5.0", model: post_model}}

        # A draft has no version, so the migration table keeps the finalized files alone.
        assert applied_versions() == MapSet.new(["20260813091522000"])
      end)
    end

    test "takes back the draft's transactional changes when writing the draft row fails", %{
      model: model,
      scratch: scratch
    } do
      first_ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :priority,
          type: :integer,
          opts: [optional: true],
          line: 3
        }
      ]

      rest_ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :note,
          type: :string,
          opts: [optional: true],
          line: 4
        }
      ]

      first_model = Model.fold(model, first_ops)
      post_model = Model.fold(first_model, rest_ops)

      # PostgreSQL text holds no NUL byte, so the row write fails once the ops applied.
      unwritable_draft =
        draft(first_ops ++ rest_ops, "defmodule MyApp.Migrations.Draft do\0end\n")

      route(scratch, fn ->
        apply_draft_ops!(draft(first_ops), first_ops, model, @context)
        row = draft_row()

        error = catch_error(apply_draft_ops!(unwritable_draft, rest_ops, first_model, @context))

        assert %MatchError{
                 term: {:error, %Postgrex.Error{postgres: %{code: :character_not_in_repertoire}}}
               } = error

        refute "note" in table_columns("my_app_task")
        post_digest = Model.digest(post_model)
        assert ModelHistory.fetch_model(post_digest) == :error
        assert draft_row() == row
      end)
    end

    test "leaves the database's transactional changes and the draft row as they were when an op fails",
         %{
           model: model,
           scratch: scratch
         } do
      first_ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :priority,
          type: :integer,
          opts: [optional: true],
          line: 3
        }
      ]

      rest_ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :note,
          type: :string,
          opts: [optional: true],
          line: 4
        },
        %{
          op: :update_attribute,
          entity_type: MyApp.Task,
          name: :title,
          changes: [optional: false],
          line: 5
        }
      ]

      first_model = Model.fold(model, first_ops)

      route(scratch, fn ->
        apply_draft_ops!(draft(first_ops), first_ops, model, @context)
        row = draft_row()

        insert_task(nil)

        expected_msg =
          ~s(cannot make column "title" on table "my_app_task" required - ) <>
            "found 1 row with NULL - add backfill: <value or expression> to the op, " <>
            "declare default: <value>, " <>
            "keep the attribute optional: true, or fix the data"

        assert_error RuntimeError, expected_msg, fn ->
          apply_draft_ops!(draft(first_ops ++ rest_ops), rest_ops, first_model, @context)
        end

        # The op before the refused one applied and was taken back with the transaction.
        refute "note" in table_columns("my_app_task")
        assert draft_row() == row
      end)
    end

    test "refuses a change of target over an id the new target lacks, naming the draft", %{
      model: model,
      scratch: scratch
    } do
      first_ops = [
        %{op: :create_entity_type, entity_type: MyApp.Stop, line: 3},
        %{op: :create_entity_type, entity_type: MyApp.User, line: 4},
        %{
          op: :add_relationship,
          entity_type: MyApp.Task,
          name: :owner,
          type: MyApp.User,
          opts: [optional: true],
          line: 5
        }
      ]

      rest_ops = [
        %{
          op: :update_relationship,
          entity_type: MyApp.Task,
          name: :owner,
          changes: [type: MyApp.Stop],
          line: 6
        }
      ]

      first_model = Model.fold(model, first_ops)

      route(scratch, fn ->
        apply_draft_ops!(draft(first_ops), first_ops, model, @context)
        row = draft_row()

        insert_task("one")

        {:ok, _result} =
          Connection.query("""
          INSERT INTO "hologram_data"."my_app_user" ("id", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
          VALUES (gen_random_uuid(), now(), now(), 0, now(), 0, now(), '{}')
          """)

        {:ok, _result} =
          Connection.query(
            ~s|UPDATE "hologram_data"."my_app_task" SET "owner_id" = (SELECT "id" FROM "hologram_data"."my_app_user")|
          )

        schema_before = Introspection.schema()

        expected_msg =
          "app/migrations/draft.ex:6 - update_relationship points :owner of MyApp.Task at " <>
            "MyApp.Stop, but 1 row holds an id no MyApp.Stop has - a relationship keeps the ids " <>
            "it holds when it changes its target - to drop the values, write " <>
            "delete_relationship :owner and add_relationship :owner, type: MyApp.Stop, " <>
            "optional: true in its place - to make MyApp.Stop rows from them, add the " <>
            "relationship under another name with backfill: create(...), then delete :owner " <>
            "and rename the new one to :owner"

        assert_error RuntimeError, expected_msg, fn ->
          apply_draft_ops!(draft(first_ops ++ rest_ops), rest_ops, first_model, @context)
        end

        assert Introspection.schema() == schema_before
        assert draft_row() == row
      end)
    end

    test "replaces the draft row when the rest of the draft applies", %{
      model: model,
      scratch: scratch
    } do
      first_ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :priority,
          type: :integer,
          opts: [optional: true],
          line: 3
        }
      ]

      rest_ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :note,
          type: :string,
          opts: [optional: true],
          line: 4
        }
      ]

      all_ops = first_ops ++ rest_ops
      first_model = Model.fold(model, first_ops)
      post_model = Model.fold(first_model, rest_ops)
      data_model_digest = Model.digest(post_model)

      route(scratch, fn ->
        apply_draft_ops!(draft(first_ops), first_ops, model, @context)

        assert apply_draft_ops!(draft(all_ops, "longer source"), rest_ops, first_model, @context) ==
                 post_model

        assert "note" in table_columns("my_app_task")

        assert %{
                 data_model_digest: ^data_model_digest,
                 ops: ^all_ops,
                 source_code: "longer source"
               } =
                 draft_row()

        {:ok, %{rows: [[1]]}} =
          Connection.query(~s|SELECT count(*) FROM "hologram_system"."draft"|)
      end)
    end

    # The rest of the draft, on its own, can't tell MyApp.Project was created by the part of the draft
    # applied before, rather than standing with rows already.
    test "applies the rest of a draft adding a required attribute to an entity type the draft created",
         %{model: model, scratch: scratch} do
      first_ops = [%{op: :create_entity_type, entity_type: MyApp.Project, line: 3}]

      rest_ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Project,
          name: :name,
          type: :string,
          opts: [],
          line: 4
        }
      ]

      all_ops = first_ops ++ rest_ops
      first_model = Model.fold(model, first_ops)

      route(scratch, fn ->
        apply_draft_ops!(draft(first_ops), first_ops, model, @context)
        apply_draft_ops!(draft(all_ops), rest_ops, first_model, @context)

        assert "name" in table_columns("my_app_project")
        assert draft_row().ops == all_ops
      end)
    end

    test "raises when the ops aren't the end of the draft's ops", %{
      model: model,
      scratch: scratch
    } do
      draft_op = %{op: :create_entity_type, entity_type: MyApp.Project, line: 3}
      other_op = %{op: :create_entity_type, entity_type: MyApp.Tag, line: 3}

      route(scratch, fn ->
        assert_error ArgumentError, "the ops to apply aren't the end of the draft's ops", fn ->
          apply_draft_ops!(draft([draft_op]), [other_op], model, @context)
        end

        assert_error ArgumentError, "the ops to apply aren't the end of the draft's ops", fn ->
          apply_draft_ops!(draft([draft_op]), [other_op, draft_op], model, @context)
        end

        assert draft_row() == nil
      end)
    end
  end

  describe "delete_draft_row/0" do
    test "deletes the draft row", %{model: model, scratch: scratch} do
      ops = [%{op: :create_entity_type, entity_type: MyApp.Project, line: 3}]

      route(scratch, fn ->
        apply_draft_ops!(draft(ops), ops, model, @context)

        assert delete_draft_row() == :ok
        assert draft_row() == nil

        assert delete_draft_row() == :ok
      end)
    end
  end
end
