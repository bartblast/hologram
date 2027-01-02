defmodule Hologram.ExJsConsistency.Erlang.InitTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/init_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  describe "get_argument/1" do
    test ":home flag" do
      assert {:ok, [[home_path]]} = :init.get_argument(:home)
      assert is_list(home_path)
    end

    test ":progname flag" do
      assert :init.get_argument(:progname) == {:ok, [[~c"erl"]]}
    end

    test ":root flag" do
      assert {:ok, [[root_path]]} = :init.get_argument(:root)
      assert is_list(root_path)
    end

    @tag server_only:
           "the client answers as a BEAM started with these flags, and the one that runs the tests isn't"
    test ":nocookie and :no_epmd flags, not given at the start" do
      assert :init.get_argument(:nocookie) == :error
      assert :init.get_argument(:no_epmd) == :error
    end

    test "unknown flag" do
      assert :init.get_argument(:my_nonexistent_flag) == :error
    end

    test "argument is nil" do
      assert :init.get_argument(nil) == :error
    end

    test "argument is not an atom" do
      assert :init.get_argument(1) == :error
    end
  end

  describe "get_arguments/0" do
    # The client answers the flags get_argument/1 answers, with its hardcoded values, whereas the
    # server answers every flag it was started with, which leaves out :nocookie and :no_epmd here.
    test "returns the flags get_argument/1 answers" do
      args = :init.get_arguments()

      flags =
        args
        |> Keyword.keys()
        |> Enum.filter(&(&1 in [:root, :progname, :home]))

      assert flags == [:root, :progname, :home]

      assert Keyword.fetch!(args, :progname) == [~c"erl"]
      assert [root_path] = Keyword.fetch!(args, :root)
      assert is_list(root_path)
      assert [home_path] = Keyword.fetch!(args, :home)
      assert is_list(home_path)
    end
  end
end
