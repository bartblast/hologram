defmodule Mix.Tasks.Holo.Db.FinalizeTest do
  # async: false - the env refusal test sets HOLOGRAM_ENV, which every test reads.
  use Hologram.Test.BasicCase, async: false

  alias Mix.Tasks.Holo.Db.Finalize, as: Task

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
        "mix holo.db.finalize runs in the dev env only, since it applies the migration draft to the dev database. In the test env, each test run builds a database of its own from the data model."

      assert_raise Mix.Error, message, fn -> Task.run([]) end
    end

    test "refuses arguments" do
      assert_raise Mix.Error, "mix holo.db.finalize takes no arguments, got: foo", fn ->
        Task.run(["foo"])
      end
    end

    test "refuses an option" do
      assert_raise OptionParser.ParseError, fn -> Task.run(["--finalize"]) end
    end
  end
end
