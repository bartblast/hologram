defmodule Mix.Tasks.Holo.Db.ResetDevBuildTest do
  # The dev database the reset builds from the finalized migrations and the draft before the app
  # starts.
  #
  # The scratch tier, since the build claims a virgin database and takes the migration lock on a
  # session of its own.
  #
  # async: false - every test of the tier opens raw sessions beside its scratch connection, so the
  # tier's modules run one at a time to keep the server's connection count bounded. The build also
  # stores the status and the plan in persistent terms.
  use Hologram.Test.ScratchDatabaseCase, async: false

  alias Hologram.DB.Connection
  alias Hologram.DB.SchemaReconciler
  alias Hologram.Entity.Model
  alias Hologram.Migrator
  alias Hologram.Reflection
  alias Mix.Tasks.Holo.Db.Reset, as: Task

  @context %{
    otp_app: "hologram",
    env: "dev",
    hologram_version: "0.5.0"
  }

  @create %{
    version: "20260813091522000",
    path: "app/migrations/20260813091522000.ex",
    ops: [%{op: :create_entity_type, entity_type: MyApp.Task, line: 3}]
  }

  @add_title %{
    op: :add_attribute,
    entity_type: MyApp.Task,
    name: :title,
    type: :string,
    opts: [optional: true],
    line: 3
  }

  @draft_source "defmodule MyApp.Migrations.Draft do\nend\n"

  setup do
    dir =
      Path.join([
        Reflection.tmp_dir(),
        "tests",
        "mix",
        "tasks",
        "holo",
        "db",
        "reset_dev_build",
        "app",
        "migrations"
      ])

    clean_dir(dir)

    on_exit(fn ->
      :persistent_term.erase({Hologram.Migrator.Dev, :status})
      :persistent_term.erase({Hologram.Migrator.Dev, :plan})
    end)

    [dir: dir]
  end

  defp column_exists?(column) do
    {:ok, %{rows: [[exists?]]}} =
      Connection.query(
        """
        SELECT EXISTS (
          SELECT 1 FROM information_schema.columns
          WHERE table_schema = 'hologram_data' AND table_name = 'my_app_task'
            AND column_name = $1
        )
        """,
        [column]
      )

    exists?
  end

  defp draft(dir, ops) do
    dir
    |> Path.join("draft.ex")
    |> File.write!(@draft_source)

    %{version: :draft, path: "app/migrations/draft.ex", ops: ops, source_code: @draft_source}
  end

  defp model(ops) do
    Model.fold(Model.empty(), @create.ops ++ ops)
  end

  describe "apply_dev_draft/5" do
    test "claims a virgin database and applies the finalized migrations, then the draft", %{
      dir: dir,
      scratch: scratch
    } do
      draft = draft(dir, [@add_title])

      route(scratch, fn ->
        assert Task.apply_dev_draft([@create], draft, model([@add_title]), @context, dir: dir) ==
                 {:done, :in_step}

        assert %{otp_app: "hologram", env: "dev", managed_by: "migrations"} =
                 SchemaReconciler.read_marker()

        assert MapSet.member?(Migrator.applied_versions(), @create.version)
        assert column_exists?("title")
      end)
    end

    test "returns the status the data model leaves when it's ahead of the draft", %{
      dir: dir,
      scratch: scratch
    } do
      route(scratch, fn ->
        assert Task.apply_dev_draft([@create], nil, model([@add_title]), @context, dir: dir) ==
                 {:nothing_to_do, :mismatch}

        refute column_exists?("title")
      end)
    end
  end
end
