defmodule Mix.Tasks.Holo.Db.MigrateTest do
  # async: false - the env refusal test sets HOLOGRAM_ENV, which every test reads.
  use Hologram.Test.BasicCase, async: false

  import ExUnit.CaptureIO

  alias Hologram.Migrator.Dev
  alias Hologram.Reflection
  alias Mix.Tasks.Holo.Db.Migrate, as: Task

  @finalize_hint "When your changes are ready to merge, run mix holo.db.finalize\n"

  setup do
    dir = Path.join([Reflection.tmp_dir(), "tests", "mix", "tasks", "holo", "db", "migrate"])
    clean_dir(dir)

    [dir: dir, draft_path: Path.join(dir, "draft.ex")]
  end

  defp restore_env(name, nil), do: System.delete_env(name)

  defp restore_env(name, value), do: System.put_env(name, value)

  describe "run/1" do
    setup do
      original_env = System.get_env("HOLOGRAM_ENV")
      on_exit(fn -> restore_env("HOLOGRAM_ENV", original_env) end)
    end

    test "refuses the test env" do
      System.put_env("HOLOGRAM_ENV", "test")

      message =
        "mix holo.db.migrate runs in the dev env only, since it applies the migration draft to the dev database. In the test env, each test run builds a database of its own from the data model."

      assert_raise Mix.Error, message, fn -> Task.run([]) end
    end

    test "refuses an env other than dev and test" do
      System.put_env("HOLOGRAM_ENV", "prod")

      message =
        "mix holo.db.migrate runs in the dev env only, since it applies the migration draft to the dev database. In the prod env, the app applies its migrations when it boots."

      assert_raise Mix.Error, message, fn -> Task.run([]) end
    end

    test "refuses arguments" do
      assert_raise Mix.Error, "mix holo.db.migrate takes no arguments, got: foo", fn ->
        Task.run(["foo"])
      end
    end

    test "refuses the finalize option" do
      assert_raise OptionParser.ParseError, fn -> Task.run(["--finalize"]) end
    end
  end

  describe "report/2" do
    test "finalized names the finalized migration", %{dir: dir} do
      path = Path.join(dir, "20260813091522123.ex")

      output = capture_io(fn -> assert Task.report({:finalized, path}, dir) == :ok end)

      assert output == "Finalized the migration draft as #{Path.relative_to_cwd(path)}\n"
    end

    test "finalized names the starting test file written beside it", %{dir: dir} do
      path = Path.join(dir, "20260813091522123.ex")
      test_dir = Dev.migrations_test_dir(dir)
      test_path = Path.join(test_dir, "20260813091522123_test.exs")

      File.mkdir_p!(test_dir)
      File.write!(test_path, "")

      output = capture_io(fn -> assert Task.report({:finalized, path}, dir) == :ok end)

      assert output ==
               "Finalized the migration draft as #{Path.relative_to_cwd(path)}\n" <>
                 "Wrote its starting test file, #{Path.relative_to_cwd(test_path)}\n"
    after
      dir
      |> Dev.migrations_test_dir()
      |> File.rm_rf!()
    end

    test "no draft says there's nothing to finalize", %{dir: dir} do
      output = capture_io(fn -> assert Task.report(:no_draft, dir) == :ok end)

      assert output ==
               "The migrations cover the data model, and the dev database applied them - there's no migration draft to finalize\n"
    end

    test "done touches the draft and says it applied, with the finalize hint", %{
      dir: dir,
      draft_path: draft_path
    } do
      File.write!(draft_path, "")
      File.touch!(draft_path, {{2020, 1, 1}, {0, 0, 0}})

      output = capture_io(fn -> assert Task.report(:done, dir) == :ok end)

      assert output ==
               "Updated #{Path.relative_to_cwd(draft_path)} and applied it to the dev database\n" <>
                 @finalize_hint

      assert File.stat!(draft_path).mtime > {{2020, 1, 1}, {0, 0, 0}}
    end

    test "nothing to do with a draft gives the finalize hint", %{
      dir: dir,
      draft_path: draft_path
    } do
      File.write!(draft_path, "")
      File.touch!(draft_path, {{2020, 1, 1}, {0, 0, 0}})

      output = capture_io(fn -> assert Task.report(:nothing_to_do, dir) == :ok end)

      assert output ==
               "The migrations and the draft cover the data model, and the dev database applied them - nothing to do\n" <>
                 @finalize_hint

      assert File.stat!(draft_path).mtime == {{2020, 1, 1}, {0, 0, 0}}
    end

    test "nothing to do without a draft gives no finalize hint", %{dir: dir} do
      output = capture_io(fn -> assert Task.report(:nothing_to_do, dir) == :ok end)

      assert output ==
               "The migrations and the draft cover the data model, and the dev database applied them - nothing to do\n"
    end

    test "a question lists every question the draft holds, with its kind", %{
      dir: dir,
      draft_path: draft_path
    } do
      File.write!(draft_path, """
      defmodule MyApp.Migrations.Draft do
        use Hologram.Migration

        update_entity_type MyApp.Task do
          resolve!(:fill, attributes: [:title])
          resolve! :delete, attribute: :body
        end
      end
      """)

      output = capture_io(fn -> assert Task.report({:question, draft_path, 5}, dir) == :ok end)

      shown_path = Path.relative_to_cwd(draft_path)

      assert output ==
               normalize_newlines("""
               The migration draft has questions to answer:
                 #{shown_path}:5 - :fill
                 #{shown_path}:6 - :delete
               Write the ops that express what happened, delete the resolve! lines, then run this task again.
               """)
    end

    test "a question in a draft that can't be read lists the line the run gave", %{
      dir: dir,
      draft_path: draft_path
    } do
      output = capture_io(fn -> assert Task.report({:question, draft_path, 7}, dir) == :ok end)

      assert output =~ "  #{Path.relative_to_cwd(draft_path)}:7\n"
    end

    test "failed raises with the full error", %{dir: dir} do
      assert_raise Mix.Error, "the draft failed\nto compile", fn ->
        Task.report({:failed, "the draft failed\nto compile"}, dir)
      end
    end

    test "out of step raises with the reset hint", %{dir: dir} do
      assert_raise Mix.Error,
                   "The dev database ran a different draft or migrations - run mix holo.db.reset",
                   fn -> Task.report(:out_of_step, dir) end
    end

    test "rebuild needed raises with the reset hint", %{dir: dir} do
      assert_raise Mix.Error,
                   "The dev database was built from the data model - run mix holo.db.reset",
                   fn -> Task.report(:rebuild_needed, dir) end
    end
  end
end
