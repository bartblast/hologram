defmodule Hologram.ExJsConsistency.Erlang.EtsTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/ets_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  @table_name :hologram_ets_test

  # The write_concurrency option with a fixed number of locks.
  defp fixed_locks(count) do
    {:write_concurrency, {:debug_hash_fixed_number_of_locks, count}}
  end

  defp new_table(options \\ []) do
    :ets.new(@table_name, options)
  end

  # A PID of another node.
  defp remote_pid do
    :erlang.binary_to_term(<<131, 88, 119, 1, "x", 1::32, 0::32, 1::32>>)
  end

  # Runs the function in a new process, which stays alive until the test ends, and returns
  # {pid, result}.
  defp run_in_process(fun) do
    test_pid = self()

    pid =
      spawn_link(fn ->
        send(test_pid, {:result, self(), fun.()})
        Process.sleep(:infinity)
      end)

    assert_receive {:result, ^pid, result}

    {pid, result}
  end

  # Makes a table with the given options and returns one of its settings.
  defp setting(options, item) do
    options
    |> new_table()
    |> :ets.info(item)
  end

  describe "delete/1" do
    test "unnamed table" do
      table = new_table()

      assert :ets.delete(table) == true
      assert :ets.info(table) == :undefined
    end

    test "named table, whose name is free again" do
      new_table([:named_table])

      assert :ets.delete(@table_name) == true
      assert new_table([:named_table]) == @table_name
    end

    test "public table of another process" do
      {_pid, table} = run_in_process(fn -> new_table([:public]) end)

      assert :ets.delete(table) == true
      assert :ets.info(table) == :undefined
    end

    test "raises ArgumentError if the table of another process isn't public" do
      for protection <- [:protected, :private] do
        {_pid, table} = run_in_process(fn -> new_table([protection]) end)

        assert_error ArgumentError,
                     build_argument_error_msg(
                       1,
                       "the table identifier refers to an ETS table with insufficient access rights"
                     ),
                     {:ets, :delete, [table]}
      end
    end

    test "raises ArgumentError if there's no table with the name" do
      # An unnamed table doesn't take its name.
      new_table()

      assert_error ArgumentError,
                   build_argument_error_msg(
                     1,
                     "the table identifier does not refer to an existing ETS table"
                   ),
                   {:ets, :delete, [@table_name]}
    end

    test "raises ArgumentError if the table was already deleted" do
      table = new_table()
      :ets.delete(table)

      assert_error ArgumentError,
                   build_argument_error_msg(
                     1,
                     "the table identifier does not refer to an existing ETS table"
                   ),
                   {:ets, :delete, [table]}
    end

    test "raises ArgumentError if the reference isn't a table's" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid table identifier"),
                   {:ets, :delete, [make_ref()]}
    end

    test "raises ArgumentError if the argument is neither an atom nor a reference" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom or a table identifier"),
                   {:ets, :delete, [1]}
    end
  end

  describe "new/2" do
    test "returns a new reference for each unnamed table" do
      table_1 = new_table()
      table_2 = new_table()

      assert is_reference(table_1)
      assert is_reference(table_2)
      assert table_1 != table_2
    end

    test "returns the name of a named table" do
      assert new_table([:named_table]) == @table_name
    end

    test "default options" do
      table = new_table()

      assert :ets.info(table, :type) == :set
      assert :ets.info(table, :protection) == :protected
      assert :ets.info(table, :keypos) == 1
      assert :ets.info(table, :heir) == :none
      assert :ets.info(table, :named_table) == false
      assert :ets.info(table, :owner) == self()
    end

    test "table types" do
      for type <- [:bag, :duplicate_bag, :ordered_set, :set] do
        assert setting([type], :type) == type
      end
    end

    test "access modes" do
      for protection <- [:private, :protected, :public] do
        assert setting([protection], :protection) == protection
      end
    end

    test "keypos" do
      for keypos <- [1, 2] do
        assert setting([keypos: keypos], :keypos) == keypos
      end
    end

    # Don't insert into these tables: with a keypos of 0 that crashes the VM.
    test "keypos is cut to a signed 32-bit integer" do
      for {keypos, expected} <- [
            {2_147_483_647, 2_147_483_647},
            {2_147_483_648, -2_147_483_648},
            {4_294_967_295, -1},
            {4_294_967_296, 0},
            {4_294_967_297, 1},
            {4_294_967_298, 2},
            {576_460_752_303_423_487, -1}
          ] do
        assert setting([keypos: keypos], :keypos) == expected
      end
    end

    # :ets.info/2 doesn't give the heir's data. Passing it on is tested in scheduler_test.mjs.
    test "heir with data" do
      {pid, _result} = run_in_process(fn -> nil end)

      assert setting([{:heir, pid, {1}}], :heir) == pid
    end

    test "heir without data" do
      {pid, _result} = run_in_process(fn -> nil end)

      assert setting([{:heir, pid}], :heir) == pid
    end

    test "heir none" do
      assert setting([{:heir, :none}], :heir) == :none
    end

    test "heir that isn't alive is stored as none" do
      {pid, ref} = spawn_monitor(fn -> nil end)
      assert_receive {:DOWN, ^ref, :process, ^pid, _reason}

      for heir <- [{:heir, pid}, {:heir, pid, 1}] do
        assert setting([heir], :heir) == :none
      end
    end

    test "options that only tune speed and memory" do
      for option <- [
            :compressed,
            {:decentralized_counters, false},
            {:decentralized_counters, true},
            {:read_concurrency, false},
            {:read_concurrency, true},
            {:write_concurrency, :auto},
            {:write_concurrency, false},
            {:write_concurrency, true},
            fixed_locks(1),
            fixed_locks(3),
            fixed_locks(32_768)
          ] do
        assert is_reference(new_table([option]))
      end
    end

    test "the last option of each kind wins" do
      table =
        new_table([
          :bag,
          :public,
          {:keypos, 3},
          {:heir, self(), 1},
          :ordered_set,
          :private,
          {:keypos, 2},
          {:heir, :none}
        ])

      assert :ets.info(table, :type) == :ordered_set
      assert :ets.info(table, :protection) == :private
      assert :ets.info(table, :keypos) == 2
      assert :ets.info(table, :heir) == :none
    end

    test "the default type and access mode don't undo an earlier option" do
      for type <- [:bag, :duplicate_bag, :ordered_set] do
        assert setting([type, :set], :type) == type
      end

      for protection <- [:private, :public] do
        assert setting([protection, :protected], :protection) == protection
      end
    end

    test "a fixed number of locks is for tables that aren't an ordered set" do
      locks = fixed_locks(64)

      for type <- [:bag, :duplicate_bag, :set] do
        assert setting([type, locks], :type) == type
      end

      # Only the last option of each kind counts.
      assert setting([:ordered_set, locks, :bag], :type) == :bag

      assert setting([:ordered_set, locks, {:write_concurrency, false}], :type) == :ordered_set
    end

    test "raises ArgumentError if an ordered set has a fixed number of locks" do
      locks = fixed_locks(64)

      for options <- [[:ordered_set, locks], [locks, :ordered_set], [:ordered_set, locks, :set]] do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "invalid options"),
                     {:ets, :new, [@table_name, options]}
      end
    end

    test "raises ArgumentError if the name is taken" do
      new_table([:named_table])

      assert_error ArgumentError,
                   build_argument_error_msg(1, "table name already exists"),
                   {:ets, :new, [@table_name, [:named_table]]}
    end

    test "raises ArgumentError if an option is invalid, also when the name is taken" do
      new_table([:named_table])

      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid options"),
                   {:ets, :new, [@table_name, [:named_table, :abc]]}
    end

    test "raises ArgumentError if the name isn't an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom"),
                   {:ets, :new, ["my_table", []]}
    end

    test "raises ArgumentError if the options aren't a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a list"),
                   {:ets, :new, [@table_name, :set]}
    end

    test "raises ArgumentError if the options are an improper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a proper list"),
                   {:ets, :new, [@table_name, [:set | :bag]]}
    end

    test "raises ArgumentError if both arguments are invalid" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([{1, "not an atom"}, {2, "not a list"}]),
                   {:ets, :new, [1, :set]}
    end

    test "raises ArgumentError if an option is invalid" do
      reference = make_ref()

      for option <- [
            :abc,
            nil,
            1,
            "set",
            [:set],
            {},
            {:keypos},
            {1, 2},
            {:abc, true},
            {:compressed, true},
            {:named_table, true},
            {:set, true},
            {:keypos, -1},
            {:keypos, 0},
            {:keypos, 576_460_752_303_423_488},
            {:keypos, 1.0},
            {:keypos, 1, 2},
            {:heir, :abc},
            {:heir, reference},
            {:heir, remote_pid()},
            {:heir, :none, 1},
            {:heir, reference, 1},
            {:heir, remote_pid(), 1},
            {:heir, self(), 1, 2},
            {:decentralized_counters, :auto},
            {:read_concurrency, :auto},
            {:write_concurrency, :abc},
            {:write_concurrency, 1},
            {:write_concurrency, {}},
            {:write_concurrency, {:debug_hash_fixed_number_of_locks}},
            {:write_concurrency, {:abc, 64}},
            fixed_locks(-1),
            fixed_locks(0),
            fixed_locks(32_769),
            fixed_locks(18_446_744_073_709_551_680),
            fixed_locks(64.0),
            fixed_locks(:abc)
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "invalid options"),
                     {:ets, :new, [@table_name, [option]]}
      end
    end
  end
end
