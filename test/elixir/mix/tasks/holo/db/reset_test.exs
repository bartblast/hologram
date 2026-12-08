defmodule Mix.Tasks.Holo.Db.ResetTest do
  use Hologram.Test.BasicCase, async: false

  import ExUnit.CaptureIO

  alias Hologram.Reflection
  alias Mix.Tasks.Holo.Db.Reset, as: Task

  setup do
    test_dir =
      Path.join([Reflection.tmp_dir(), "tests", "mix", "tasks", "holo", "db", "reset"])

    clean_dir(test_dir)

    [seeds_path: Path.join(test_dir, "seeds.exs")]
  end

  defp restore_env(name, nil), do: System.delete_env(name)

  defp restore_env(name, value), do: System.put_env(name, value)

  describe "run/1" do
    setup do
      original_env = System.get_env("HOLOGRAM_ENV")
      original_start_flag = System.get_env("HOLOGRAM_START")
      System.delete_env("HOLOGRAM_START")

      on_exit(fn ->
        restore_env("HOLOGRAM_ENV", original_env)
        restore_env("HOLOGRAM_START", original_start_flag)
      end)
    end

    # In prod, where every other refusal comes after the env's.
    test "refuses any argument before anything else, leaving the start flag unset" do
      System.put_env("HOLOGRAM_ENV", "prod")

      message =
        ~s(mix holo.db.reset takes no arguments - it got ["--help"] - mix help holo.db.reset shows what it does)

      assert_raise Mix.Error, message, fn -> Task.run(["--help"]) end

      assert System.get_env("HOLOGRAM_START") == nil
    end

    test "refuses every env but dev and test, leaving the start flag unset" do
      System.put_env("HOLOGRAM_ENV", "prod")

      assert_raise Mix.Error,
                   "mix holo.db.reset runs in the dev and test envs only - the current env is :prod",
                   fn -> Task.run([]) end

      assert System.get_env("HOLOGRAM_START") == nil
    end

    # The test run started the app, as an earlier task of an alias would. The refusal of an
    # earlier compile without the start flag can't be staged here, since the started app refuses
    # first.
    test "refuses once an earlier task started the app, leaving the start flag unset" do
      System.put_env("HOLOGRAM_ENV", "dev")

      message =
        "mix holo.db.reset runs in a mix command of its own - an earlier task in this one started the app already, and the reset has to run before the app starts"

      assert_raise Mix.Error, message, fn -> Task.run([]) end

      assert System.get_env("HOLOGRAM_START") == nil
    end
  end

  describe "report_dev_build/3" do
    test "says the database was built from the migrations and the draft when the draft applied" do
      output =
        capture_io(fn -> assert Task.report_dev_build(:done, :in_step, "my_app_dev") == :ok end)

      assert output ==
               ~s(Built the Hologram schema of database "my_app_dev" from the migrations and the draft\n)
    end

    test "says the database was built from the migrations when there was no draft to apply" do
      output =
        capture_io(fn ->
          assert Task.report_dev_build(:nothing_to_do, :in_step, "my_app_dev") == :ok
        end)

      assert output ==
               ~s(Built the Hologram schema of database "my_app_dev" from the migrations\n)
    end

    test "says where the draft's question is when the draft didn't apply" do
      path = Path.join(File.cwd!(), "app/migrations/draft.ex")

      output =
        capture_io(fn ->
          assert Task.report_dev_build({:question, path, 7}, :mismatch, "my_app_dev") == :ok
        end)

      assert output ==
               normalize_newlines("""
               Built the Hologram schema of database "my_app_dev" from the migrations
               The draft has a question at app/migrations/draft.ex:7, so it didn't apply
               """)
    end

    test "says to run mix holo.gen.migration when the data model is ahead of what applied" do
      output =
        capture_io(fn -> assert Task.report_dev_build(:done, :mismatch, "my_app_dev") == :ok end)

      assert output ==
               normalize_newlines("""
               Built the Hologram schema of database "my_app_dev" from the migrations and the draft
               The data model has changes the migrations and the draft don't cover - run mix holo.gen.migration
               """)
    end

    test "says to run mix holo.gen.migration when the data model is ahead of the migrations" do
      output =
        capture_io(fn ->
          assert Task.report_dev_build(:nothing_to_do, :mismatch, "my_app_dev") == :ok
        end)

      assert output ==
               normalize_newlines("""
               Built the Hologram schema of database "my_app_dev" from the migrations
               The data model has changes the migrations and the draft don't cover - run mix holo.gen.migration
               """)
    end

    test "raises a task error when the build failed" do
      message =
        ~s(building the Hologram schema of database "my_app_dev" from the migrations and the draft failed: bad op)

      assert_raise Mix.Error, message, fn ->
        Task.report_dev_build({:failed, "bad op"}, :mismatch, "my_app_dev")
      end
    end

    test "raises a task error when the database isn't in step after the build" do
      message =
        ~s(building the Hologram schema of database "my_app_dev" from the migrations and the draft failed: its status is :out_of_step)

      assert_raise Mix.Error, message, fn ->
        Task.report_dev_build(:out_of_step, :out_of_step, "my_app_dev")
      end
    end
  end

  describe "refuse_draft_files!/2" do
    setup %{seeds_path: seeds_path} do
      [dir: Path.dirname(seeds_path)]
    end

    test "passes a draft file the draft compiled from", %{dir: dir} do
      source_code = "defmodule MyApp.Migrations.Draft do\nend\n"
      path = Path.join(dir, "draft.ex")
      File.write!(path, source_code)
      draft = %{source_code: source_code}

      assert Task.refuse_draft_files!(draft, dir) == :ok
    end

    test "refuses a draft a finalize moved aside and didn't put back", %{dir: dir} do
      path = Path.join(dir, "draft.ex.finalizing")
      File.write!(path, "defmodule MyApp.Migrations.Draft do\nend\n")

      message =
        "#{Path.relative_to_cwd(path)} is a draft a finalize moved aside and didn't put back - " <>
          "rename it to draft.ex and run again, or delete it if #{Path.relative_to_cwd(dir)} " <>
          "holds the finalized migration it became"

      assert_raise Mix.Error, message, fn -> Task.refuse_draft_files!(nil, dir) end
    end

    test "refuses a draft file that compiled to no draft module", %{dir: dir} do
      path = Path.join(dir, "draft.ex")
      File.write!(path, "")

      message =
        "#{Path.relative_to_cwd(path)} changed since it last compiled - wait for the reload, " <>
          "or fix what keeps it from compiling, then run again"

      assert_raise Mix.Error, message, fn -> Task.refuse_draft_files!(nil, dir) end
    end
  end

  describe "run_seeds/1" do
    test "runs the seeds file", %{seeds_path: seeds_path} do
      Process.register(self(), :holo_db_reset_test)
      File.write!(seeds_path, "send(:holo_db_reset_test, :seeded)")

      output = capture_io(fn -> assert Task.run_seeds(seeds_path) == :ok end)

      assert_received :seeded
      assert output == "Ran the seeds in #{Path.relative_to_cwd(seeds_path)}\n"
    end

    test "says no seeds ran when there's no seeds file", %{seeds_path: seeds_path} do
      output = capture_io(fn -> assert Task.run_seeds(seeds_path) == :ok end)

      assert output == "No seeds ran - there's no #{Path.relative_to_cwd(seeds_path)}\n"
    end

    test "raises what a seed raises", %{seeds_path: seeds_path} do
      File.write!(seeds_path, ~s[raise ArgumentError, "bad seed"])

      assert_raise ArgumentError, "bad seed", fn -> Task.run_seeds(seeds_path) end
    end
  end
end
