defmodule Hologram.ExJsConsistency.Erlang.EtsTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/ets_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  @new_name :hologram_ets_test_renamed

  # Objects that aren't in key order.
  @objects [{:b, 2}, {:c, 3}, {:a, 1}]

  # With one scheduler the BEAM turns write concurrency off, which the client doesn't mirror.
  @skip_write_concurrency System.schedulers() == 1 && "needs 2 or more schedulers"

  # The functions that step from a key, with the ones that start their walks.
  @step_functions [
    next: :first,
    next_lookup: :first_lookup,
    prev: :last,
    prev_lookup: :last_lookup
  ]

  @table_name :hologram_ets_test
  @table_types [:bag, :duplicate_bag, :ordered_set, :set]

  # Checks that :ets.setopts/2 refuses the options.
  defp assert_invalid_options(table, options) do
    assert_error ArgumentError,
                 build_argument_error_msg(2, "invalid options"),
                 {:ets, :setopts, [table, options]}
  end

  # Checks that a walk can't go on from the key :a.
  defp assert_no_place(table) do
    assert_error ArgumentError,
                 build_argument_error_msg(2, "not a key that exists in the table"),
                 {:ets, :next, [table, :a]}
  end

  # Checks that :ets.give_away/3 raises with the messages, given as {argument number, message}.
  defp assert_not_given_away(table, pid, messages) do
    assert_error ArgumentError,
                 build_multi_argument_error_msg(messages),
                 {:ets, :give_away, [table, pid, {1}]}
  end

  # The lists of objects in all the slots, from 0 to the end of the table.
  defp all_slots(table) do
    0
    |> Stream.iterate(&(&1 + 1))
    |> Stream.map(&:ets.slot(table, &1))
    |> Enum.take_while(&(&1 != :"$end_of_table"))
  end

  # The batches of a call with a limit, given its function's name and its result.
  defp batches_with(_fun, :"$end_of_table"), do: []

  defp batches_with(fun, {batch, continuation}) do
    [batch | batches_with(fun, apply(:ets, fun, [continuation]))]
  end

  # The PID of a process that has ended.
  defp dead_pid do
    {pid, _result} = run_in_process(fn -> nil end)
    end_process(pid)

    pid
  end

  # Ends a process of run_in_process/1.
  defp end_process(pid) do
    Process.unlink(pid)
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid, :killed}
  end

  # The write_concurrency option with a fixed number of locks.
  defp fixed_locks(count) do
    {:write_concurrency, {:debug_hash_fixed_number_of_locks, count}}
  end

  # A public table with the object {:a}.
  defp new_filled_table(type) do
    table = new_table([type, :public])
    :ets.insert(table, {:a})

    table
  end

  defp new_table(options \\ []) do
    :ets.new(@table_name, options)
  end

  # A table of the given type with the objects.
  defp new_table_with(type, objects, options \\ []) do
    table = new_table([type | options])
    :ets.insert(table, objects)

    table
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

  # The keys of a walk from the given one that deletes each key before it goes on.
  defp walk_and_delete(_table, :"$end_of_table"), do: []

  defp walk_and_delete(table, key) do
    :ets.delete(table, key)

    assert :ets.lookup(table, key) == []
    assert :ets.first(table) == :ets.next(table, key)

    [key | walk_and_delete(table, :ets.next(table, key))]
  end

  # What a step function returns for a step to the given key.
  defp step_result(fun, key, objects) when fun in [:next_lookup, :prev_lookup], do: {key, objects}
  defp step_result(_fun, key, _objects), do: key

  # The results of a whole walk, the one of the starting function included.
  defp walk(table, fun, start_fun) do
    first_result = apply(:ets, start_fun, [table])

    first_result
    |> Stream.iterate(fn
      {key, _objects} -> apply(:ets, fun, [table, key])
      key -> apply(:ets, fun, [table, key])
    end)
    |> Enum.take_while(&(&1 != :"$end_of_table"))
  end

  # The JavaScript tests compare the whole list, here the VM has other tables too.
  describe "all/0" do
    test "has the name of a named table and the reference of an unnamed one" do
      unnamed_table = new_table()
      new_table([:named_table])
      result = :ets.all()

      assert unnamed_table in result
      assert @table_name in result
      refute :ets.whereis(@table_name) in result
    end

    test "has the private tables of other processes" do
      {_pid, table} = run_in_process(fn -> new_table([:private]) end)

      assert table in :ets.all()
    end

    test "doesn't have a deleted table" do
      table_1 = new_table()
      table_2 = new_table()
      :ets.delete(table_1)
      result = :ets.all()

      refute table_1 in result
      assert table_2 in result
    end

    test "has the new name of a renamed table" do
      new_table([:named_table])
      :ets.rename(@table_name, @new_name)
      result = :ets.all()

      assert @new_name in result
      refute @table_name in result
    end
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

  describe "delete/2" do
    test "deletes all objects with the key and no others" do
      for type <- @table_types do
        table = new_table([type])
        :ets.insert(table, [{:a, 1}, {:a, 2}, {:b, 1}])

        assert :ets.delete(table, :a) == true
        assert :ets.lookup(table, :a) == []
        assert :ets.lookup(table, :b) == [{:b, 1}]
      end
    end

    test "missing key" do
      for type <- @table_types do
        table = new_table([type])
        assert :ets.delete(table, :a) == true

        :ets.insert(table, {:b})
        assert :ets.delete(table, :a) == true
        assert :ets.lookup(table, :b) == [{:b}]
      end
    end

    test "keys that are equal but not strictly equal" do
      for type <- [:bag, :duplicate_bag, :set] do
        table = new_table([type])
        :ets.insert(table, [{1, :a}, {1.0, :b}])

        assert :ets.delete(table, 1) == true
        assert :ets.lookup(table, 1) === []
        assert :ets.lookup(table, 1.0) === [{1.0, :b}]
      end

      table = new_table([:ordered_set])
      :ets.insert(table, {1.0, :a})

      assert :ets.delete(table, 1) == true
      assert :ets.lookup(table, 1.0) == []
    end

    test "an object inserted again after its key was deleted" do
      for type <- @table_types do
        table = new_table([type])
        :ets.insert(table, {:a, 1})
        :ets.delete(table, :a)

        assert :ets.insert(table, {:a, 2}) == true
        assert :ets.lookup(table, :a) == [{:a, 2}]
      end
    end

    test "doesn't change a list returned earlier" do
      table = new_table([:duplicate_bag])
      :ets.insert(table, [{:a, 1}, {:a, 2}])

      result = :ets.lookup(table, :a)
      :ets.delete(table, :a)

      assert result == [{:a, 1}, {:a, 2}]
    end

    test "named table" do
      new_table([:named_table])
      :ets.insert(@table_name, {:a})

      assert :ets.delete(@table_name, :a) == true
      assert :ets.lookup(@table_name, :a) == []
    end

    test "keypos other than 1" do
      table = new_table(keypos: 2)
      :ets.insert(table, {:a, :b})

      assert :ets.delete(table, :a) == true
      assert :ets.lookup(table, :b) == [{:a, :b}]

      assert :ets.delete(table, :b) == true
      assert :ets.lookup(table, :b) == []
    end

    test "keypos cut to a number below 1" do
      for type <- @table_types, keypos <- [4_294_967_295, 4_294_967_296, 2_147_483_648] do
        table = new_table([type, {:keypos, keypos}])

        assert :ets.delete(table, :a) == true
      end
    end

    test "public table of another process" do
      {_pid, table} =
        run_in_process(fn ->
          new_table_id = new_table([:public])
          :ets.insert(new_table_id, {:a})

          new_table_id
        end)

      assert :ets.delete(table, :a) == true
      assert :ets.lookup(table, :a) == []
    end

    test "raises ArgumentError if the table of another process isn't public" do
      for protection <- [:protected, :private] do
        {_pid, table} = run_in_process(fn -> new_table([protection]) end)

        assert_error ArgumentError,
                     build_argument_error_msg(
                       1,
                       "the table identifier refers to an ETS table with insufficient access rights"
                     ),
                     {:ets, :delete, [table, :a]}
      end
    end

    test "raises ArgumentError if there's no table with the name" do
      assert_error ArgumentError,
                   build_argument_error_msg(
                     1,
                     "the table identifier does not refer to an existing ETS table"
                   ),
                   {:ets, :delete, [@table_name, :a]}
    end

    test "raises ArgumentError if the table was deleted" do
      table = new_table()
      :ets.delete(table)

      assert_error ArgumentError,
                   build_argument_error_msg(
                     1,
                     "the table identifier does not refer to an existing ETS table"
                   ),
                   {:ets, :delete, [table, :a]}
    end

    test "raises ArgumentError if the reference isn't a table's" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid table identifier"),
                   {:ets, :delete, [make_ref(), :a]}
    end

    test "raises ArgumentError if the first argument is neither an atom nor a reference" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom or a table identifier"),
                   {:ets, :delete, [1, :a]}
    end
  end

  describe "delete_object/2" do
    test "deletes the object and no others" do
      for {type, expected} <- [
            {:bag, [{:a, 1}, {:a, 3}]},
            {:duplicate_bag, [{:a, 1}, {:a, 3}]},
            {:ordered_set, []},
            {:set, []}
          ] do
        table = new_table([type])
        :ets.insert(table, [{:b, 1}, {:a, 2}, {:a, 1}, {:a, 2}, {:a, 3}, {:a, 2}])

        # The bag keeps the first copy's place, so {:a, 1} comes first once {:a, 2} is gone.
        assert :ets.delete_object(table, {:a, 2}) == true
        assert :ets.lookup(table, :a) == expected
        assert :ets.lookup(table, :b) == [{:b, 1}]
      end
    end

    test "an object that isn't strictly equal to a stored one deletes nothing" do
      for type <- @table_types do
        table = new_table([type])
        assert :ets.delete_object(table, {1, 2}) == true

        :ets.insert(table, {1, 2})

        for other <- [{1, :a}, {1, 2.0}, {1.0, 2}, {1}, {:a, 2}] do
          assert :ets.delete_object(table, other) == true
          assert :ets.lookup(table, 1) === [{1, 2}]
        end
      end
    end

    test "an object inserted again comes last" do
      for type <- [:bag, :duplicate_bag], fixed? <- [false, true] do
        table = new_table([type])
        :ets.safe_fixtable(table, fixed?)
        :ets.insert(table, [{:a, 1}, {:a, 2}])
        :ets.delete_object(table, {:a, 1})
        :ets.insert(table, {:a, 1})

        assert :ets.lookup(table, :a) == [{:a, 2}, {:a, 1}]
      end
    end

    test "a walk of a fixed table goes on from a key whose last object was deleted" do
      for type <- @table_types do
        table = new_table([type])
        :ets.insert(table, [{:a}, {:b}])
        :ets.safe_fixtable(table, true)

        key_1 = :ets.first(table)
        key_2 = :ets.next(table, key_1)

        assert :ets.delete_object(table, {key_1}) == true
        assert :ets.member(table, key_1) == false
        assert :ets.next(table, key_1) == key_2
      end
    end

    test "keypos other than 1" do
      table = new_table(keypos: 2)
      :ets.insert(table, {:a, :b})

      assert :ets.delete_object(table, {:b, :b}) == true
      assert :ets.member(table, :b) == true

      assert :ets.delete_object(table, {:a, :b}) == true
      assert :ets.member(table, :b) == false
    end

    test "public table of another process" do
      {_pid, table} = run_in_process(fn -> new_table([:public]) end)
      :ets.insert(table, {:a})

      assert :ets.delete_object(table, {:a}) == true
      assert :ets.member(table, :a) == false
    end

    test "raises ArgumentError if the second argument can't be an object of the table" do
      for type <- @table_types do
        table = new_table([type, {:keypos, 2}])

        for {object, message} <- [
              {{:a}, "argument error"},
              {{}, build_argument_error_msg(2, "is an empty tuple")},
              {:a, build_argument_error_msg(2, "not a tuple")},
              {[{:a, :b}], build_argument_error_msg(2, "not a tuple")}
            ] do
          assert_error ArgumentError, message, {:ets, :delete_object, [table, object]}
        end
      end
    end

    test "raises ArgumentError if the table can't be written" do
      deleted_table = new_table()
      :ets.delete(deleted_table)

      inaccessible_cases =
        for protection <- [:private, :protected] do
          {_pid, table} = run_in_process(fn -> new_table([protection]) end)

          {table, "the table identifier refers to an ETS table with insufficient access rights"}
        end

      other_cases = [
        {@table_name, "the table identifier does not refer to an existing ETS table"},
        {deleted_table, "the table identifier does not refer to an existing ETS table"},
        {make_ref(), "not a valid table identifier"},
        {1, "not an atom or a table identifier"}
      ]

      for {table, message} <- inaccessible_cases ++ other_cases do
        assert_error ArgumentError,
                     build_argument_error_msg(1, message),
                     {:ets, :delete_object, [table, {:a}]}

        assert_error ArgumentError,
                     build_multi_argument_error_msg([{1, message}, {2, "not a tuple"}]),
                     {:ets, :delete_object, [table, :a]}
      end
    end
  end

  describe "first/1" do
    test "empty table" do
      for type <- @table_types do
        table = new_table([type])
        assert :ets.first(table) == :"$end_of_table"

        :ets.insert(table, {:a})
        :ets.delete(table, :a)
        assert :ets.first(table) == :"$end_of_table"
      end
    end

    test "one key" do
      for type <- @table_types do
        table = new_table([type, {:keypos, 2}])
        :ets.insert(table, {:a, :b})

        assert :ets.first(table) == :b
      end
    end

    test "several objects with the key" do
      objects = [{:a, 3}, {:a, 1}, {:a, 2}]

      for type <- [:bag, :duplicate_bag] do
        table = new_table([type])
        :ets.insert(table, objects)

        assert :ets.first(table) == :a
      end
    end

    test "several keys in an ordered set" do
      table = new_table([:ordered_set])
      :ets.insert(table, [{:b}, {2}, {"c"}, {1.0}, {:a}])

      assert :ets.first(table) === 1.0
    end

    test "several keys in a table that isn't an ordered set" do
      for type <- [:bag, :duplicate_bag, :set] do
        table = new_table([type])
        :ets.insert(table, [{:a}, {:b}, {1}])

        assert :ets.first(table) in [:a, :b, 1]
      end
    end

    test "table of another process that isn't private" do
      for protection <- [:protected, :public] do
        {_pid, table} =
          run_in_process(fn ->
            new_table_id = new_table([protection])
            :ets.insert(new_table_id, {:a})

            new_table_id
          end)

        assert :ets.first(table) == :a
      end
    end

    test "raises ArgumentError if the table of another process is private" do
      {_pid, table} = run_in_process(fn -> new_table([:private]) end)

      assert_error ArgumentError,
                   build_argument_error_msg(
                     1,
                     "the table identifier refers to an ETS table with insufficient access rights"
                   ),
                   {:ets, :first, [table]}
    end

    test "raises ArgumentError if there's no such table" do
      deleted_table = new_table()
      :ets.delete(deleted_table)

      for {table, message} <- [
            {@table_name, "the table identifier does not refer to an existing ETS table"},
            {deleted_table, "the table identifier does not refer to an existing ETS table"},
            {make_ref(), "not a valid table identifier"},
            {1, "not an atom or a table identifier"}
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, message),
                     {:ets, :first, [table]}
      end
    end
  end

  describe "first_lookup/1" do
    test "empty table" do
      for type <- @table_types do
        table = new_table([type])
        assert :ets.first_lookup(table) == :"$end_of_table"

        :ets.insert(table, {:a})
        :ets.delete(table, :a)
        assert :ets.first_lookup(table) == :"$end_of_table"
      end
    end

    test "one key" do
      for type <- @table_types do
        table = new_table([type, {:keypos, 2}])
        :ets.insert(table, {:a, :b})

        assert :ets.first_lookup(table) == {:b, [{:a, :b}]}
      end
    end

    test "several objects with the key" do
      objects = [{:a, 3}, {:a, 1}, {:a, 2}]

      for type <- [:bag, :duplicate_bag] do
        table = new_table([type])
        :ets.insert(table, objects)

        assert :ets.first_lookup(table) == {:a, objects}
      end
    end

    test "several keys in an ordered set" do
      table = new_table([:ordered_set])
      :ets.insert(table, [{:b}, {2}, {"c"}, {1.0}, {:a}])

      assert :ets.first_lookup(table) === {1.0, [{1.0}]}
    end

    test "several keys in a table that isn't an ordered set" do
      for type <- [:bag, :duplicate_bag, :set] do
        table = new_table([type])
        :ets.insert(table, [{:a}, {:b}, {1}])

        assert :ets.first_lookup(table) in [{:a, [{:a}]}, {:b, [{:b}]}, {1, [{1}]}]
      end
    end

    test "table of another process that isn't private" do
      for protection <- [:protected, :public] do
        {_pid, table} =
          run_in_process(fn ->
            new_table_id = new_table([protection])
            :ets.insert(new_table_id, {:a})

            new_table_id
          end)

        assert :ets.first_lookup(table) == {:a, [{:a}]}
      end
    end

    test "raises ArgumentError if the table of another process is private" do
      {_pid, table} = run_in_process(fn -> new_table([:private]) end)

      assert_error ArgumentError,
                   build_argument_error_msg(
                     1,
                     "the table identifier refers to an ETS table with insufficient access rights"
                   ),
                   {:ets, :first_lookup, [table]}
    end

    test "raises ArgumentError if there's no such table" do
      deleted_table = new_table()
      :ets.delete(deleted_table)

      for {table, message} <- [
            {@table_name, "the table identifier does not refer to an existing ETS table"},
            {deleted_table, "the table identifier does not refer to an existing ETS table"},
            {make_ref(), "not a valid table identifier"},
            {1, "not an atom or a table identifier"}
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, message),
                     {:ets, :first_lookup, [table]}
      end
    end
  end

  describe "give_away/3" do
    # The client-only test has no counterpart here:
    # "a standard output device as the new owner or the heir"

    # Gives the table to a new process, which returns the message it gets and what the function
    # returns, and stays alive. Returns {pid, message, result}.
    defp give_to_process(table, fun \\ fn -> nil end) do
      test_pid = self()

      pid =
        spawn_link(fn ->
          receive do
            message -> send(test_pid, {:received, self(), message, fun.()})
          end

          Process.sleep(:infinity)
        end)

      assert :ets.give_away(table, pid, {1}) == true
      assert_receive {:received, ^pid, message, result}

      {pid, message, result}
    end

    test "unnamed table" do
      table = new_table()
      {pid, message, _result} = give_to_process(table)

      assert :ets.info(table, :owner) == pid
      assert message == {:"ETS-TRANSFER", table, self(), {1}}
    end

    test "named table, also when it's given by its reference" do
      for get_id <- [fn -> @table_name end, fn -> :ets.whereis(@table_name) end] do
        new_table([:named_table])
        {pid, message, _result} = give_to_process(get_id.())

        assert :ets.info(@table_name, :owner) == pid
        assert message == {:"ETS-TRANSFER", @table_name, self(), {1}}

        end_process(pid)
      end
    end

    test "the new owner gets the access, and the old one keeps what the protection gives" do
      table = new_table()
      :ets.insert(table, {:a})

      {_pid, _message, result} = give_to_process(table, fn -> :ets.insert(table, {:b}) end)

      assert result == true
      assert :ets.lookup(table, :a) == [{:a}]
      assert :ets.info(table, :size) == 2

      assert_error ArgumentError,
                   build_argument_error_msg(
                     1,
                     "the table identifier refers to an ETS table with insufficient access rights"
                   ),
                   {:ets, :insert, [table, {:a}]}
    end

    test "the table goes when its new owner ends" do
      table = new_table()
      {pid, _message, _result} = give_to_process(table)
      end_process(pid)

      assert :ets.info(table, :owner) == :undefined
    end

    test "the table stays when its old owner ends" do
      test_pid = self()

      {pid, table} =
        run_in_process(fn ->
          table = new_table()
          :ets.give_away(table, test_pid, {1})

          table
        end)

      end_process(pid)

      assert :ets.info(table, :owner) == test_pid
      assert :ets.insert(table, {:a}) == true
      assert_received {:"ETS-TRANSFER", ^table, ^pid, {1}}
    end

    test "keeps the heir and the fixations" do
      table = new_table([{:heir, self(), :a}])
      :ets.safe_fixtable(table, true)
      give_to_process(table)

      assert :ets.info(table, :heir) == self()
      assert {_time, [{pid, 1}]} = :ets.info(table, :safe_fixed)
      assert pid == self()
    end

    test "the heir gets the table from the new owner when that one ends" do
      table = new_table([{:heir, self(), {1}}])
      {pid, _message, _result} = give_to_process(table)
      end_process(pid)

      assert :ets.info(table, :owner) == self()
      assert_received {:"ETS-TRANSFER", ^table, ^pid, {1}}
    end

    # The JavaScript test makes a new PID object.
    test "a copy of the new owner's PID" do
      {pid, _result} = run_in_process(fn -> nil end)
      table = new_table()

      pid_copy =
        pid
        |> :erlang.term_to_binary()
        |> :erlang.binary_to_term()

      :ets.give_away(table, pid_copy, {1})
      assert :ets.info(table, :owner) == pid

      end_process(pid)
      assert :ets.info(table, :owner) == :undefined
    end

    test "raises ArgumentError if the process isn't alive" do
      table = new_table()

      for pid <- [dead_pid(), remote_pid()] do
        assert_not_given_away(table, pid, [{2, "the pid refers to a terminated process"}])
      end

      assert :ets.info(table, :owner) == self()
    end

    test "raises ArgumentError if the 2nd argument isn't a PID" do
      table = new_table()

      for term <- [:a, 1, make_ref()] do
        assert_not_given_away(table, term, [{2, "not a pid"}])
      end
    end

    test "raises ArgumentError if the current process already owns the table" do
      assert_not_given_away(new_table(), self(), [
        {2, "the process is already the owner of the table"}
      ])
    end

    test "raises ArgumentError if the public table is another process's" do
      {owner, table} = run_in_process(fn -> new_table([:public]) end)

      # To itself and to the owner
      for pid <- [self(), owner] do
        assert_not_given_away(table, pid, [{2, "the current process is not the owner"}])
      end

      # The 2nd argument is checked first.
      assert_not_given_away(table, dead_pid(), [{2, "the pid refers to a terminated process"}])
      assert_not_given_away(table, :a, [{2, "not a pid"}])

      assert :ets.info(table, :owner) == owner
    end

    test "raises ArgumentError if the table can't be written to" do
      deleted_table = new_table()
      :ets.delete(deleted_table)

      {_pid, private_table} = run_in_process(fn -> new_table([:private]) end)
      {_pid, protected_table} = run_in_process(fn -> new_table() end)

      access_message =
        "the table identifier refers to an ETS table with insufficient access rights"

      id_message = "the table identifier does not refer to an existing ETS table"

      for {table, message} <- [
            {private_table, access_message},
            {protected_table, access_message},
            {@table_name, id_message},
            {deleted_table, id_message},
            {make_ref(), "not a valid table identifier"},
            {1, "not an atom or a table identifier"}
          ] do
        # A process that isn't alive is left out, a term that isn't a PID is reported too.
        assert_not_given_away(table, self(), [{1, message}])
        assert_not_given_away(table, dead_pid(), [{1, message}])
        assert_not_given_away(table, :a, [{1, message}, {2, "not a pid"}])
      end
    end
  end

  describe "info/1" do
    @tag skip: @skip_write_concurrency
    test "has the items in the BEAM's order" do
      {pid, _result} = run_in_process(fn -> nil end)

      table =
        new_table([
          :bag,
          :public,
          :compressed,
          {:keypos, 2},
          {:heir, pid, 1},
          {:read_concurrency, true},
          {:write_concurrency, :auto}
        ])

      :ets.insert(table, {:a, :b})

      assert :ets.info(table) == [
               id: table,
               decentralized_counters: true,
               read_concurrency: true,
               write_concurrency: :auto,
               compressed: true,
               memory: :ets.info(table, :memory),
               owner: self(),
               heir: pid,
               name: @table_name,
               size: 1,
               node: node(),
               named_table: false,
               type: :bag,
               keypos: 2,
               protection: :public
             ]
    end

    test "has the values info/2 gives, for each table type" do
      for type <- @table_types do
        table = new_table([type])
        :ets.insert(table, [{:a}, {:b}])

        items = :ets.info(table)
        assert length(items) == 15

        for {item, value} <- items do
          assert value == :ets.info(table, item)
        end
      end
    end

    test "a named table, by its name and by its reference" do
      new_table([:named_table])
      reference = :ets.whereis(@table_name)
      result = :ets.info(@table_name)

      assert :ets.info(reference) == result
      assert hd(result) == {:id, reference}
    end

    test "a private table of another process" do
      {pid, table} = run_in_process(fn -> new_table([:private]) end)
      items = :ets.info(table)

      assert Enum.at(items, 6) == {:owner, pid}
      assert Enum.at(items, 14) == {:protection, :private}
    end

    test "returns :undefined if there's no such table" do
      deleted_table = new_table()
      :ets.delete(deleted_table)

      for table <- [@table_name, deleted_table] do
        assert :ets.info(table) == :undefined
      end
    end

    test "raises ArgumentError if the argument can't be a table" do
      for {table, message} <- [
            {make_ref(), "not a valid table identifier"},
            {1, "not an atom or a table identifier"}
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, message),
                     {:ets, :info, [table]}
      end
    end
  end

  describe "info/2" do
    test "id, name and named_table" do
      table = new_table()

      assert :ets.info(table, :id) == table
      assert :ets.info(table, :name) == @table_name
      assert :ets.info(table, :named_table) == false

      new_table([:named_table])

      assert :ets.info(@table_name, :id) == :ets.whereis(@table_name)
      assert :ets.info(@table_name, :name) == @table_name
      assert :ets.info(@table_name, :named_table) == true
    end

    test "name of a renamed table" do
      table = new_table()
      :ets.rename(table, @new_name)

      assert :ets.info(table, :name) == @new_name
    end

    test "type, keypos and protection" do
      for type <- @table_types do
        assert setting([type], :type) == type
      end

      assert setting([keypos: 3], :keypos) == 3

      for protection <- [:private, :protected, :public] do
        assert setting([protection], :protection) == protection
      end
    end

    test "owner and node" do
      table = new_table()

      assert :ets.info(table, :owner) == self()
      assert :ets.info(table, :node) == node()
    end

    test "heir" do
      {pid, _result} = run_in_process(fn -> nil end)

      table_1 = new_table()
      table_2 = new_table([{:heir, pid}])
      table_3 = new_table([{:heir, pid, 1}])

      assert :ets.info(table_1, :heir) == :none
      assert :ets.info(table_2, :heir) == pid
      assert :ets.info(table_3, :heir) == pid

      # It stays after the process ends.
      end_process(pid)
      assert :ets.info(table_2, :heir) == pid
    end

    test "size" do
      for {type, expected} <- [bag: 3, duplicate_bag: 4, ordered_set: 2, set: 2] do
        table = new_table([type])
        assert :ets.info(table, :size) == 0

        :ets.insert(table, [{:a}, {:a}, {:a, :b}, {:b}])
        assert :ets.info(table, :size) == expected
      end
    end

    test "memory" do
      for type <- @table_types do
        table = new_table([type])
        empty_memory = :ets.info(table, :memory)

        :ets.insert(table, {:a, String.duplicate("x", 1_000)})
        memory = :ets.info(table, :memory)

        assert is_integer(memory)
        assert memory > empty_memory
      end
    end

    @tag skip: @skip_write_concurrency
    test "tuning settings" do
      auto = {:write_concurrency, :auto}
      locks = fixed_locks(200)
      on = {:write_concurrency, true}
      read_on = {:read_concurrency, true}

      locks_info = {:debug_hash_fixed_number_of_locks, 128}

      # The rules for more combinations are tested in new/2.
      for {options, expected} <- [
            {[], [false, false, false, false]},
            {[:compressed], [true, false, false, false]},
            {[read_on], [false, true, false, false]},
            {[on], [false, false, true, false]},
            {[auto], [false, false, :auto, true]},
            {[locks], [false, false, locks_info, true]},
            {[:ordered_set, on], [false, false, true, true]},
            {[:private, read_on, on], [false, false, false, false]}
          ] do
        table = new_table(options)

        result =
          Enum.map(
            [:compressed, :read_concurrency, :write_concurrency, :decentralized_counters],
            &:ets.info(table, &1)
          )

        assert result == expected
      end
    end

    test "fixed, safe_fixed and safe_fixed_monotonic_time" do
      fixation_items = [:fixed, :safe_fixed, :safe_fixed_monotonic_time]

      for type <- @table_types do
        table = new_table([type])

        for item <- fixation_items do
          assert :ets.info(table, item) == false
        end

        :ets.safe_fixtable(table, true)
        :ets.safe_fixtable(table, true)

        {pid, _result} = run_in_process(fn -> :ets.safe_fixtable(table, true) end)

        assert :ets.info(table, :fixed) == true

        {timestamp, processes_1} = :ets.info(table, :safe_fixed)
        {monotonic_time, processes_2} = :ets.info(table, :safe_fixed_monotonic_time)

        assert {mega_secs, secs, micro_secs} = timestamp
        assert Enum.all?([mega_secs, secs, micro_secs], &is_integer/1)
        assert is_integer(monotonic_time)

        expected = Enum.sort([{self(), 2}, {pid, 1}])

        assert Enum.sort(processes_1) == expected
        assert Enum.sort(processes_2) == expected

        end_process(pid)
        :ets.safe_fixtable(table, false)
        :ets.safe_fixtable(table, false)

        for item <- fixation_items do
          assert :ets.info(table, item) == false
        end
      end
    end

    @tag skip: @skip_write_concurrency
    test "stats of an empty table" do
      on = {:write_concurrency, true}

      for {options, expected} <- [
            {[], {256, 0.0, 0.0, 0.0, 0, 0, 0, 1}},
            {[:bag], {256, 0.0, 0.0, 0.0, 0, 0, 0, 1}},
            {[:duplicate_bag], {256, 0.0, 0.0, 0.0, 0, 0, 0, 1}},
            {[on], {256, 0.0, 0.0, 0.0, 0, 0, 0, 64}},
            {[{:write_concurrency, :auto}], {256, 0.0, 0.0, 0.0, 0, 0, 0, 64}},
            {[fixed_locks(128)], {256, 0.0, 0.0, 0.0, 0, 0, 0, 128}},
            {[:ordered_set], false},
            {[:ordered_set, on], {0, 1, 0}}
          ] do
        assert setting(options, :stats) == expected
      end
    end

    test "stats of a table with one key" do
      set = new_table()
      :ets.insert(set, {:a})

      assert :ets.info(set, :stats) ==
               {256, 0.00390625, 0.06237781047821045, 0.06237781047821045, 0, 1, 0, 1}

      bag = new_table([:bag])
      :ets.insert(bag, [{:a, 1}, {:a, 2}, {:a, 3}])

      assert :ets.info(bag, :stats) ==
               {256, 0.01171875, 0.18713343143463135, 0.10804153978824615, 0, 3, 0, 1}
    end

    # The BEAM adds slots as the table grows, so only the shape is the same on the client.
    test "stats of a table with many keys" do
      table = new_table()
      :ets.insert(table, Enum.map(0..999, &{&1}))

      assert {slot_count, average, deviation, expected_deviation, min, max, 0, 1} =
               :ets.info(table, :stats)

      assert is_integer(slot_count)
      assert average == 1_000 / slot_count
      assert is_float(deviation)
      assert is_float(expected_deviation)
      assert min <= average
      assert max >= average
    end

    # The BEAM counts the deleted objects in the slots too, unlike the client.
    test "stats of a fixed table with a deleted key" do
      table = new_filled_table(:set)
      :ets.safe_fixtable(table, true)
      :ets.delete(table, :a)

      stats = :ets.info(table, :stats)
      assert tuple_size(stats) == 8
      assert elem(stats, 6) == 1

      :ets.safe_fixtable(table, false)

      assert table
             |> :ets.info(:stats)
             |> elem(6) == 0
    end

    # The BEAM starts such a table with more slots, unlike the client.
    @tag skip: @skip_write_concurrency
    test "stats of a table with more than 256 locks" do
      stats = setting([fixed_locks(512)], :stats)

      assert tuple_size(stats) == 8
      assert elem(stats, 7) == 512
    end

    test "binary" do
      {_pid, private_table} = run_in_process(fn -> new_table([:private]) end)

      for table <- [new_table(), private_table] do
        assert :ets.info(table, :binary) == []
      end
    end

    test "a private table of another process" do
      {pid, table} = run_in_process(fn -> new_table([:private]) end)

      assert :ets.info(table, :owner) == pid
      assert :ets.info(table, :size) == 0
    end

    # The item isn't looked at.
    test "returns :undefined if there's no such table" do
      deleted_table = new_table()
      :ets.delete(deleted_table)

      for table <- [@table_name, deleted_table], item <- [:size, :abc, 1] do
        assert :ets.info(table, item) == :undefined
      end
    end

    test "raises ArgumentError if the item isn't valid" do
      for item <- [:abc, nil, 1, "size", [:size]] do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "not a valid info item"),
                     {:ets, :info, [new_table(), item]}
      end
    end

    # Only the first argument is reported, also when the item is wrong too.
    test "raises ArgumentError if the first argument can't be a table" do
      for {table, message} <- [
            {make_ref(), "not a valid table identifier"},
            {1, "not an atom or a table identifier"}
          ],
          item <- [:size, :abc, :binary] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, message),
                     {:ets, :info, [table, item]}
      end
    end

    test "the binary item's error comes from safe_fixtable/2" do
      [frame_1, frame_2 | _rest] =
        try do
          :ets.info(@table_name, :binary)
        rescue
          _error -> wrap_term(__STACKTRACE__)
        end

      assert {:ets, :safe_fixtable, [@table_name, false], _location} = frame_1
      assert {:erts_internal, :ets_info_binary, 1, _location} = frame_2
    end

    test "raises ArgumentError if the item is binary and there's no such table" do
      deleted_table = new_table()
      :ets.delete(deleted_table)

      for table <- [@table_name, deleted_table] do
        assert_error ArgumentError,
                     build_argument_error_msg(
                       1,
                       "the table identifier does not refer to an existing ETS table"
                     ),
                     {:ets, :info, [table, :binary]}
      end
    end
  end

  describe "insert/2" do
    test "one object" do
      for type <- @table_types do
        table = new_table([type])

        assert :ets.insert(table, {:a, 1}) == true
        assert :ets.lookup(table, :a) == [{:a, 1}]
      end
    end

    test "list of objects" do
      for type <- @table_types do
        table = new_table([type])

        assert :ets.insert(table, [{:a, 1}, {:b}]) == true
        assert :ets.lookup(table, :a) == [{:a, 1}]
        assert :ets.lookup(table, :b) == [{:b}]
      end
    end

    test "empty list" do
      assert :ets.insert(new_table(), []) == true
    end

    test "named table" do
      new_table([:named_table])

      assert :ets.insert(@table_name, {:a}) == true
      assert :ets.lookup(@table_name, :a) == [{:a}]
    end

    test "objects with the same key" do
      for {type, expected} <- [
            {:bag, [{:a, 1}, {:a, 2}]},
            {:duplicate_bag, [{:a, 1}, {:a, 2}, {:a, 1}]},
            {:ordered_set, [{:a, 1}]},
            {:set, [{:a, 1}]}
          ] do
        objects = [{:a, 1}, {:a, 2}, {:a, 1}]

        # In one list
        table_1 = new_table([type])
        :ets.insert(table_1, objects)
        assert :ets.lookup(table_1, :a) == expected

        # One by one
        table_2 = new_table([type])
        Enum.each(objects, &:ets.insert(table_2, &1))
        assert :ets.lookup(table_2, :a) == expected
      end
    end

    test "objects whose keys are references that differ only by trailing zero ID words" do
      # NEWER_REFERENCE_EXT (90) of node a@host, Creation=1, ID words [5] and [5, 0]
      key_1 = :erlang.binary_to_term(<<131, 90, 1::16, 119, 6, "a@host", 1::32, 5::32>>)
      key_2 = :erlang.binary_to_term(<<131, 90, 2::16, 119, 6, "a@host", 1::32, 5::32, 0::32>>)

      table_1 = new_table([:set])
      :ets.insert(table_1, [{key_1, 1}, {key_2, 2}])
      assert :ets.info(table_1, :size) == 2
      assert :ets.lookup(table_1, key_1) == [{key_1, 1}]
      assert :ets.lookup(table_1, key_2) == [{key_2, 2}]

      table_2 = new_table([:ordered_set])
      :ets.insert(table_2, [{key_1, 1}, {key_2, 2}])
      assert :ets.info(table_2, :size) == 1
      assert :ets.lookup(table_2, key_1) == [{key_2, 2}]
      assert :ets.lookup(table_2, key_2) == [{key_2, 2}]
    end

    test "keypos other than 1" do
      table = new_table(keypos: 2)

      assert :ets.insert(table, {:a, :b}) == true
      assert :ets.lookup(table, :a) == []
      assert :ets.lookup(table, :b) == [{:a, :b}]
    end

    test "public table of another process" do
      {_pid, table} = run_in_process(fn -> new_table([:public]) end)

      assert :ets.insert(table, {:a}) == true
      assert :ets.lookup(table, :a) == [{:a}]
    end

    test "raises ArgumentError if the table of another process isn't public" do
      for protection <- [:protected, :private] do
        {_pid, table} = run_in_process(fn -> new_table([protection]) end)

        assert_error ArgumentError,
                     build_argument_error_msg(
                       1,
                       "the table identifier refers to an ETS table with insufficient access rights"
                     ),
                     {:ets, :insert, [table, {:a}]}
      end
    end

    test "raises ArgumentError if there's no table with the name" do
      assert_error ArgumentError,
                   build_argument_error_msg(
                     1,
                     "the table identifier does not refer to an existing ETS table"
                   ),
                   {:ets, :insert, [@table_name, {:a}]}
    end

    test "raises ArgumentError if the table was deleted" do
      table = new_table()
      :ets.delete(table)

      assert_error ArgumentError,
                   build_argument_error_msg(
                     1,
                     "the table identifier does not refer to an existing ETS table"
                   ),
                   {:ets, :insert, [table, {:a}]}
    end

    test "raises ArgumentError if the reference isn't a table's" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid table identifier"),
                   {:ets, :insert, [make_ref(), {:a}]}
    end

    test "raises ArgumentError if the first argument is neither an atom nor a reference" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom or a table identifier"),
                   {:ets, :insert, [1, {:a}]}
    end

    test "raises ArgumentError if the table is invalid, also with an empty list" do
      assert_error ArgumentError,
                   build_argument_error_msg(
                     1,
                     "the table identifier does not refer to an existing ETS table"
                   ),
                   {:ets, :insert, [@table_name, []]}
    end

    test "raises ArgumentError if both arguments are invalid" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {1, "the table identifier does not refer to an existing ETS table"},
                     {2, "not a tuple"}
                   ]),
                   {:ets, :insert, [@table_name, :a]}
    end

    test "raises ArgumentError if the object is an empty tuple" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "is an empty tuple"),
                   {:ets, :insert, [new_table(), {}]}
    end

    test "raises ArgumentError if the second argument is neither a tuple nor a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a tuple"),
                   {:ets, :insert, [new_table(), :a]}
    end

    test "raises ArgumentError if the list is improper or has an item that isn't a non-empty tuple, and inserts nothing" do
      table = new_table()

      for objects <- [[{:a}, {}], [{:a}, :b], [{:a} | :b], [{:a} | {:b}]] do
        assert_error ArgumentError,
                     build_argument_error_msg(
                       2,
                       "not a non-empty tuple or a list of non-empty tuples"
                     ),
                     {:ets, :insert, [table, objects]}

        assert :ets.lookup(table, :a) == []
      end
    end

    test "raises ArgumentError if a tuple is smaller than keypos, and inserts nothing" do
      for type <- @table_types do
        table = new_table([type, {:keypos, 2}])

        for objects <- [{:a}, [{:a, :b}, {:a}]] do
          assert_error ArgumentError, "argument error", {:ets, :insert, [table, objects]}

          assert :ets.lookup(table, :b) == []
        end
      end
    end

    # Don't add 4_294_967_296 here: it's cut to 0, and such an insert crashes the VM.
    test "raises ArgumentError for any tuple if keypos is cut to a number below 1" do
      for type <- @table_types, keypos <- [4_294_967_295, 2_147_483_648] do
        table = new_table([type, {:keypos, keypos}])

        for objects <- [{:a, :b}, [{:a}, {:b}]] do
          assert_error ArgumentError, "argument error", {:ets, :insert, [table, objects]}
        end

        assert :ets.insert(table, []) == true
        assert :ets.lookup(table, :a) == []
      end
    end
  end

  describe "insert_new/2" do
    test "one object" do
      for type <- @table_types do
        table = new_table([type])

        assert :ets.insert_new(table, {:a, 1}) == true
        assert :ets.insert_new(table, {:a, 1}) == false
        assert :ets.insert_new(table, {:a, 2}) == false
        assert :ets.lookup(table, :a) == [{:a, 1}]
      end
    end

    test "list of objects" do
      for type <- @table_types do
        table = new_table([type])

        assert :ets.insert_new(table, [{:a, 1}, {:b}]) == true
        assert :ets.lookup(table, :a) == [{:a, 1}]
        assert :ets.lookup(table, :b) == [{:b}]
      end
    end

    test "list with a taken key inserts nothing" do
      for type <- @table_types do
        table = new_table([type])
        :ets.insert(table, {:a, 1})

        for objects <- [[{:a, 2}], [{:a, 2}, {:b}], [{:b}, {:a, 2}]] do
          assert :ets.insert_new(table, objects) == false
          assert :ets.lookup(table, :a) == [{:a, 1}]
          assert :ets.lookup(table, :b) == []
        end
      end
    end

    test "list with a repeated key" do
      for {type, expected} <- [
            {:bag, [{:a, 1}, {:a, 2}]},
            {:duplicate_bag, [{:a, 1}, {:a, 2}, {:a, 1}]},
            {:ordered_set, [{:a, 1}]},
            {:set, [{:a, 1}]}
          ] do
        table = new_table([type])

        assert :ets.insert_new(table, [{:a, 1}, {:a, 2}, {:a, 1}]) == true
        assert :ets.lookup(table, :a) == expected
      end
    end

    test "empty list" do
      for type <- @table_types do
        table = new_table([type])
        assert :ets.insert_new(table, []) == true
      end
    end

    test "keys that are equal but not strictly equal" do
      for type <- @table_types do
        table = new_table([type])
        :ets.insert(table, {1})

        assert :ets.insert_new(table, {1.0}) == (type != :ordered_set)
        assert :ets.lookup(table, 1) === [{1}]
      end
    end

    test "key deleted from a fixed table" do
      for type <- @table_types do
        table = new_table([type])
        :ets.insert(table, {:a, 1})
        :ets.safe_fixtable(table, true)
        :ets.delete(table, :a)

        assert :ets.insert_new(table, {:a, 2}) == true
        assert :ets.lookup(table, :a) == [{:a, 2}]
      end
    end

    test "keypos other than 1" do
      table = new_table(keypos: 2)

      assert :ets.insert_new(table, {:a, :b}) == true
      assert :ets.insert_new(table, {:a, :a}) == true
      assert :ets.insert_new(table, {:b, :b}) == false
    end

    test "public table of another process" do
      {_pid, table} = run_in_process(fn -> new_table([:public]) end)

      assert :ets.insert_new(table, {:a}) == true
      assert :ets.lookup(table, :a) == [{:a}]
    end

    test "raises ArgumentError if the second argument is invalid, also with a taken key, and inserts nothing" do
      not_tuples = "not a non-empty tuple or a list of non-empty tuples"

      for type <- @table_types do
        table = new_table([type])
        :ets.insert(table, {:a})

        for {objects, message} <- [
              {{}, "is an empty tuple"},
              {:a, "not a tuple"},
              {[{:b}, {}], not_tuples},
              {[{:a}, :a], not_tuples},
              {[{:b} | :a], not_tuples},
              {[{:a} | {:b}], not_tuples}
            ] do
          assert_error ArgumentError,
                       build_argument_error_msg(2, message),
                       {:ets, :insert_new, [table, objects]}

          assert :ets.lookup(table, :b) == []
        end
      end
    end

    test "raises ArgumentError if a tuple is smaller than keypos, and inserts nothing" do
      for type <- @table_types do
        table = new_table([type, {:keypos, 2}])

        for objects <- [{:a}, [{:a, :b}, {:a}]] do
          assert_error ArgumentError, "argument error", {:ets, :insert_new, [table, objects]}

          assert :ets.lookup(table, :b) == []
        end
      end
    end

    test "raises ArgumentError if the table can't be written, also with an empty list" do
      deleted_table = new_table()
      :ets.delete(deleted_table)

      inaccessible_cases =
        for protection <- [:private, :protected] do
          {_pid, table} = run_in_process(fn -> new_table([protection]) end)

          {table, "the table identifier refers to an ETS table with insufficient access rights"}
        end

      other_cases = [
        {@table_name, "the table identifier does not refer to an existing ETS table"},
        {deleted_table, "the table identifier does not refer to an existing ETS table"},
        {make_ref(), "not a valid table identifier"},
        {1, "not an atom or a table identifier"}
      ]

      for {table, message} <- inaccessible_cases ++ other_cases do
        for objects <- [{:a}, []] do
          assert_error ArgumentError,
                       build_argument_error_msg(1, message),
                       {:ets, :insert_new, [table, objects]}
        end

        assert_error ArgumentError,
                     build_multi_argument_error_msg([{1, message}, {2, "not a tuple"}]),
                     {:ets, :insert_new, [table, :a]}
      end
    end
  end

  describe "internal_delete_all/2" do
    test "deletes all objects and returns their number" do
      for {type, count} <- [bag: 3, duplicate_bag: 4, ordered_set: 2, set: 2] do
        table = new_table([type])
        :ets.insert(table, [{:a, 1}, {:a, 2}, {:a, 1}, {:b, 1}])

        assert :ets.internal_delete_all(table, :undefined) == count
        assert :ets.first(table) == :"$end_of_table"
        assert :ets.info(table, :size) == 0
        assert :ets.lookup(table, :a) == []
      end
    end

    test "empty table" do
      for type <- @table_types do
        table = new_table([type])

        assert :ets.internal_delete_all(table, :undefined) == 0
      end
    end

    test "an object inserted again" do
      for type <- @table_types do
        table = new_table([type])
        :ets.insert(table, {:a, 1})
        :ets.internal_delete_all(table, :undefined)
        :ets.insert(table, {:a, 2})

        assert :ets.lookup(table, :a) == [{:a, 2}]
      end
    end

    test "a walk of a fixed table goes on from a deleted key" do
      for type <- @table_types do
        table = new_table([type])
        :ets.insert(table, [{:a}, {:b}])
        :ets.safe_fixtable(table, true)
        key = :ets.first(table)

        assert :ets.internal_delete_all(table, :undefined) == 2
        assert :ets.info(table, :size) == 0
        assert :ets.next(table, key) == :"$end_of_table"
      end
    end

    test "named table" do
      new_table([:named_table])
      :ets.insert(@table_name, {:a})

      assert :ets.internal_delete_all(@table_name, :undefined) == 1
      assert :ets.member(@table_name, :a) == false
    end

    test "public table of another process" do
      {_pid, table} = run_in_process(fn -> new_table([:public]) end)
      :ets.insert(table, {:a})

      assert :ets.internal_delete_all(table, :undefined) == 1
      assert :ets.member(table, :a) == false
    end

    test "raises ArgumentError if the table can't be written" do
      deleted_table = new_table()
      :ets.delete(deleted_table)

      inaccessible_cases =
        for protection <- [:private, :protected] do
          {_pid, table} = run_in_process(fn -> new_table([protection]) end)

          {table, "the table identifier refers to an ETS table with insufficient access rights"}
        end

      other_cases = [
        {@table_name, "the table identifier does not refer to an existing ETS table"},
        {deleted_table, "the table identifier does not refer to an existing ETS table"},
        {make_ref(), "not a valid table identifier"},
        {1, "not an atom or a table identifier"}
      ]

      for {table, message} <- inaccessible_cases ++ other_cases do
        assert_error ArgumentError,
                     build_argument_error_msg(1, message),
                     {:ets, :internal_delete_all, [table, :undefined]}
      end
    end
  end

  describe "internal_select_delete/2" do
    # Checks the number of deleted objects and the ones left in each type of table.
    defp assert_deleted(objects, spec, count, left, options \\ []) do
      for type <- @table_types do
        table = new_table_with(type, objects, options)

        assert :ets.internal_select_delete(table, spec) === count
        assert_left(table, left)
      end
    end

    # Checks what's in the table, in any order.
    defp assert_left(table, expected) do
      left = :ets.select(table, [{:_, [], [:"$_"]}])

      assert Enum.sort(left) === Enum.sort(expected)
      assert :ets.info(table, :size) == length(expected)
    end

    test "deletes nothing" do
      assert_deleted([], [{:_, [], [true]}], 0, [])
      assert_deleted(@objects, [], 0, @objects)
      assert_deleted(@objects, [{{:_, 4}, [], [true]}], 0, @objects)
      assert_deleted(@objects, [{{:a, 4}, [], [true]}], 0, @objects)
      assert_deleted(@objects, [{{}, [], [true]}], 0, @objects)
    end

    test "deletes all objects" do
      assert_deleted(@objects, [{:_, [], [true]}], 3, [])
      assert_deleted(@objects, [{{:_, :_}, [], [true]}], 3, [])
    end

    test "deletes only the objects whose body gives true" do
      for body <- [1, false, :"$2", {:hd, :"$2"}] do
        assert_deleted(@objects, [{{:_, :"$2"}, [], [body]}], 0, @objects)
      end

      assert_deleted(@objects, [{{:_, :"$2"}, [], [{:>, :"$2", 1}]}], 2, [{:a, 1}])
    end

    test "the first clause that matches decides" do
      spec = [{{:b, :_}, [], [false]}, {:_, [], [true]}]

      assert_deleted(@objects, spec, 2, [{:b, 2}])
    end

    test "a guard" do
      spec = [{{:"$1", :"$2"}, [{:<, :"$2", 3}], [true]}]

      assert_deleted(@objects, spec, 2, [{:c, 3}])
    end

    test "bound keys" do
      assert_deleted(@objects, [{{:b, :_}, [], [true]}], 1, [{:a, 1}, {:c, 3}])

      spec = [{{:c, :_}, [], [true]}, {{:a, :_}, [], [true]}]
      assert_deleted(@objects, spec, 2, [{:b, 2}])
    end

    test "keypos other than 1" do
      assert_deleted(@objects, [{{:_, 3}, [], [true]}], 1, [{:a, 1}, {:b, 2}], keypos: 2)
    end

    test "keeps the other objects of a key in their order" do
      for {type, count} <- [bag: 1, duplicate_bag: 2], key <- [:a, :_] do
        table = new_table_with(type, [{:a, 3}, {:a, 1}, {:a, 2}, {:a, 1}])

        assert :ets.internal_select_delete(table, [{{key, 1}, [], [true]}]) == count
        assert :ets.lookup(table, :a) == [{:a, 3}, {:a, 2}]
        assert_left(table, [{:a, 3}, {:a, 2}])
      end
    end

    test "a walk of a fixed table goes on from a deleted key" do
      for type <- @table_types do
        table = new_table_with(type, @objects)
        :ets.safe_fixtable(table, true)
        key = :ets.first(table)
        next_key = :ets.next(table, key)

        assert :ets.internal_select_delete(table, [{{key, :_}, [], [true]}]) == 1
        assert :ets.info(table, :size) == 2
        assert :ets.member(table, key) == false
        assert :ets.next(table, key) == next_key
      end
    end

    test "public table of another process" do
      {_pid, table} = run_in_process(fn -> new_table([:public]) end)
      :ets.insert(table, {:a, 1})

      assert :ets.internal_select_delete(table, [{:_, [], [true]}]) == 1
      assert :ets.member(table, :a) == false
    end

    test "raises for a bad match spec and deletes nothing, also when the table is empty" do
      deep = Enum.reduce(1..20_000, [], fn _index, list -> [list] end)
      message = build_argument_error_msg(2, "not a valid match specification")

      limit_message =
        "a system limit has been reached due to " <> String.replace(message, "were found ", "")

      for type <- @table_types, objects <- [[], @objects] do
        table = new_table_with(type, objects)

        for spec <- [
              :a,
              [{:_, [], [true]} | :a],
              [{:_, [], [true]}, {:_, [], [{1}]}]
            ] do
          assert_error ArgumentError, message, {:ets, :internal_select_delete, [table, spec]}
        end

        assert_error SystemLimitError,
                     limit_message,
                     {:ets, :internal_select_delete,
                      [table, [{:_, [], [true]}, {:_, [], [deep]}]]}

        assert_left(table, objects)
      end
    end

    # The match spec is wrong too, but only the table is reported.
    test "raises ArgumentError if the table can't be written" do
      deleted_table = new_table()
      :ets.delete(deleted_table)

      inaccessible_cases =
        for protection <- [:private, :protected] do
          {_pid, table} = run_in_process(fn -> new_table([protection]) end)

          {table, "the table identifier refers to an ETS table with insufficient access rights"}
        end

      other_cases = [
        {@table_name, "the table identifier does not refer to an existing ETS table"},
        {deleted_table, "the table identifier does not refer to an existing ETS table"},
        {make_ref(), "not a valid table identifier"},
        {1, "not an atom or a table identifier"}
      ]

      for {table, message} <- inaccessible_cases ++ other_cases do
        assert_error ArgumentError,
                     build_argument_error_msg(1, message),
                     {:ets, :internal_select_delete, [table, :a]}
      end
    end
  end

  describe "is_compiled_ms/1" do
    test "is true for a compiled match spec" do
      compiled = :ets.match_spec_compile([{:"$1", [], [:"$1"]}])

      assert :ets.is_compiled_ms(compiled) === true
    end

    test "is true for a copy of a compiled match spec" do
      compiled = :ets.match_spec_compile([{:"$1", [], [:"$1"]}])

      copy =
        compiled
        |> :erlang.term_to_binary()
        |> :erlang.binary_to_term()

      assert :ets.is_compiled_ms(copy) === true
      assert :ets.is_compiled_ms(compiled) === true
    end

    test "is false for any other term" do
      {:bm, pattern_ref} = :binary.compile_pattern("a")

      for term <- [
            make_ref(),
            pattern_ref,
            new_table(),
            [{:"$1", [], [:"$1"]}],
            [],
            :a
          ] do
        assert :ets.is_compiled_ms(term) === false
      end
    end
  end

  describe "last/1" do
    test "empty table" do
      for type <- @table_types do
        table = new_table([type])
        assert :ets.last(table) == :"$end_of_table"

        :ets.insert(table, {:a})
        :ets.delete(table, :a)
        assert :ets.last(table) == :"$end_of_table"
      end
    end

    test "one key" do
      for type <- @table_types do
        table = new_table([type, {:keypos, 2}])
        :ets.insert(table, {:a, :b})

        assert :ets.last(table) == :b
      end
    end

    test "several objects with the key" do
      objects = [{:a, 3}, {:a, 1}, {:a, 2}]

      for type <- [:bag, :duplicate_bag] do
        table = new_table([type])
        :ets.insert(table, objects)

        assert :ets.last(table) == :a
      end
    end

    test "several keys in an ordered set" do
      table = new_table([:ordered_set])
      :ets.insert(table, [{:b}, {2}, {"c"}, {1.0}, {:a}])

      assert :ets.last(table) === "c"
    end

    test "several keys in a table that isn't an ordered set" do
      for type <- [:bag, :duplicate_bag, :set] do
        table = new_table([type])
        :ets.insert(table, [{:a}, {:b}, {1}])

        # Only an ordered set has a last key of its own.
        assert :ets.last(table) == :ets.first(table)
      end
    end

    test "table of another process that isn't private" do
      for protection <- [:protected, :public] do
        {_pid, table} =
          run_in_process(fn ->
            new_table_id = new_table([protection])
            :ets.insert(new_table_id, {:a})

            new_table_id
          end)

        assert :ets.last(table) == :a
      end
    end

    test "raises ArgumentError if the table of another process is private" do
      {_pid, table} = run_in_process(fn -> new_table([:private]) end)

      assert_error ArgumentError,
                   build_argument_error_msg(
                     1,
                     "the table identifier refers to an ETS table with insufficient access rights"
                   ),
                   {:ets, :last, [table]}
    end

    test "raises ArgumentError if there's no such table" do
      deleted_table = new_table()
      :ets.delete(deleted_table)

      for {table, message} <- [
            {@table_name, "the table identifier does not refer to an existing ETS table"},
            {deleted_table, "the table identifier does not refer to an existing ETS table"},
            {make_ref(), "not a valid table identifier"},
            {1, "not an atom or a table identifier"}
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, message),
                     {:ets, :last, [table]}
      end
    end
  end

  describe "last_lookup/1" do
    test "empty table" do
      for type <- @table_types do
        table = new_table([type])
        assert :ets.last_lookup(table) == :"$end_of_table"

        :ets.insert(table, {:a})
        :ets.delete(table, :a)
        assert :ets.last_lookup(table) == :"$end_of_table"
      end
    end

    test "one key" do
      for type <- @table_types do
        table = new_table([type, {:keypos, 2}])
        :ets.insert(table, {:a, :b})

        assert :ets.last_lookup(table) == {:b, [{:a, :b}]}
      end
    end

    test "several objects with the key" do
      objects = [{:a, 3}, {:a, 1}, {:a, 2}]

      for type <- [:bag, :duplicate_bag] do
        table = new_table([type])
        :ets.insert(table, objects)

        assert :ets.last_lookup(table) == {:a, objects}
      end
    end

    test "several keys in an ordered set" do
      table = new_table([:ordered_set])
      :ets.insert(table, [{:b}, {2}, {"c"}, {1.0}, {:a}])

      assert :ets.last_lookup(table) === {"c", [{"c"}]}
    end

    test "several keys in a table that isn't an ordered set" do
      for type <- [:bag, :duplicate_bag, :set] do
        table = new_table([type])
        :ets.insert(table, [{:a}, {:b}, {1}])

        # Only an ordered set has a last key of its own.
        assert :ets.last_lookup(table) == :ets.first_lookup(table)
      end
    end

    test "table of another process that isn't private" do
      for protection <- [:protected, :public] do
        {_pid, table} =
          run_in_process(fn ->
            new_table_id = new_table([protection])
            :ets.insert(new_table_id, {:a})

            new_table_id
          end)

        assert :ets.last_lookup(table) == {:a, [{:a}]}
      end
    end

    test "raises ArgumentError if the table of another process is private" do
      {_pid, table} = run_in_process(fn -> new_table([:private]) end)

      assert_error ArgumentError,
                   build_argument_error_msg(
                     1,
                     "the table identifier refers to an ETS table with insufficient access rights"
                   ),
                   {:ets, :last_lookup, [table]}
    end

    test "raises ArgumentError if there's no such table" do
      deleted_table = new_table()
      :ets.delete(deleted_table)

      for {table, message} <- [
            {@table_name, "the table identifier does not refer to an existing ETS table"},
            {deleted_table, "the table identifier does not refer to an existing ETS table"},
            {make_ref(), "not a valid table identifier"},
            {1, "not an atom or a table identifier"}
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, message),
                     {:ets, :last_lookup, [table]}
      end
    end
  end

  describe "lookup/2" do
    test "missing key" do
      for type <- @table_types do
        table = new_table([type])
        assert :ets.lookup(table, :a) == []

        :ets.insert(table, {:b})
        assert :ets.lookup(table, :a) == []
      end
    end

    test "keys that are equal but not strictly equal" do
      for type <- [:bag, :duplicate_bag, :set] do
        table = new_table([type])
        :ets.insert(table, [{1, :a}, {1.0, :b}])

        assert :ets.lookup(table, 1) === [{1, :a}]
        assert :ets.lookup(table, 1.0) === [{1.0, :b}]
      end

      table = new_table([:ordered_set])
      :ets.insert(table, [{1, :a}, {1.0, :b}])

      assert :ets.lookup(table, 1) === [{1.0, :b}]
      assert :ets.lookup(table, 1.0) === [{1.0, :b}]
    end

    test "a later insert doesn't change the returned list" do
      table = new_table([:duplicate_bag])
      :ets.insert(table, {:a})

      result = :ets.lookup(table, :a)
      :ets.insert(table, {:a})

      assert result == [{:a}]
    end

    test "table of another process that isn't private" do
      for protection <- [:protected, :public] do
        {_pid, table} =
          run_in_process(fn ->
            new_table_id = new_table([protection])
            :ets.insert(new_table_id, {:a})

            new_table_id
          end)

        assert :ets.lookup(table, :a) == [{:a}]
      end
    end

    test "raises ArgumentError if the table of another process is private" do
      {_pid, table} = run_in_process(fn -> new_table([:private]) end)

      assert_error ArgumentError,
                   build_argument_error_msg(
                     1,
                     "the table identifier refers to an ETS table with insufficient access rights"
                   ),
                   {:ets, :lookup, [table, :a]}
    end

    test "raises ArgumentError if there's no table with the name" do
      assert_error ArgumentError,
                   build_argument_error_msg(
                     1,
                     "the table identifier does not refer to an existing ETS table"
                   ),
                   {:ets, :lookup, [@table_name, :a]}
    end

    test "raises ArgumentError if the table was deleted" do
      table = new_table()
      :ets.delete(table)

      assert_error ArgumentError,
                   build_argument_error_msg(
                     1,
                     "the table identifier does not refer to an existing ETS table"
                   ),
                   {:ets, :lookup, [table, :a]}
    end

    test "raises ArgumentError if the reference isn't a table's" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid table identifier"),
                   {:ets, :lookup, [make_ref(), :a]}
    end

    test "raises ArgumentError if the first argument is neither an atom nor a reference" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom or a table identifier"),
                   {:ets, :lookup, [1, :a]}
    end
  end

  # Each case runs with 3 and with 4 args, since the functions differ only for a missing key.
  describe "lookup_element/3 and lookup_element/4" do
    # The client-only tests have no counterpart here:
    # "is in the trace once, above its caller"

    test "gives the element, or a list of them in a bag" do
      for {type, objects, expected} <- [
            {:bag, [{:a, 2}, {:a, 1, 3}, {:a, 2}], [2, 1]},
            {:duplicate_bag, [{:a, 2}, {:a, 1, 3}, {:a, 2}], [2, 1, 2]},
            {:ordered_set, [{:a, 2}], 2},
            {:set, [{:a, 2}], 2}
          ],
          rest <- [[], [:my_default]] do
        table = new_table([type])
        :ets.insert(table, [{:b, 4} | objects])

        assert apply(:ets, :lookup_element, [table, :a, 2 | rest]) == expected

        # The BEAM cuts the position to 32 bits.
        assert apply(:ets, :lookup_element, [table, :a, 2 ** 32 + 2 | rest]) == expected
      end
    end

    test "the key's own position" do
      for {type, expected} <- [bag: [1], duplicate_bag: [1], ordered_set: 1, set: 1] do
        table = new_table([type, {:keypos, 2}])
        :ets.insert(table, {:a, 1})

        assert :ets.lookup_element(table, 1, 2) === expected
        assert :ets.lookup_element(table, 1, 2, :my_default) === expected
      end
    end

    test "missing key" do
      for type <- @table_types do
        table = new_table([type])
        :ets.insert(table, {:b, 1})

        # The default comes back even when no object could have the position.
        for position <- [1, 3, 2 ** 31, 2 ** 59 - 1] do
          assert :ets.lookup_element(table, :a, position, :my_default) == :my_default

          assert_error ArgumentError,
                       build_argument_error_msg(2, "not a key that exists in the table"),
                       {:ets, :lookup_element, [table, :a, position]}
        end
      end
    end

    test "raises ArgumentError if the position is bad, whether the key is there or not" do
      for type <- @table_types,
          {position, message} <- [
            {0, "out of range"},
            {-1, "out of range"},
            {-(2 ** 70), "out of range"},
            {2.0, "not an integer"},
            {:b, "not an integer"},
            {2 ** 59, "position is greater than the size of the object"},
            {2 ** 70, "position is greater than the size of the object"}
          ],
          key <- [:a, :b],
          rest <- [[], [:my_default]] do
        table = new_table([type])
        :ets.insert(table, {:a, 1})

        assert_error ArgumentError,
                     build_argument_error_msg(3, message),
                     {:ets, :lookup_element, [table, key, position | rest]}
      end
    end

    # A position of 2 ** 32 is cut to 0, which crashes the VM, so only the JavaScript test has it.
    test "raises ArgumentError if an object with the key doesn't have the position" do
      for {type, objects} <- [
            {:bag, [{:a, 1, 2}, {:a, 1}]},
            {:duplicate_bag, [{:a, 1, 2}, {:a, 1}]},
            {:ordered_set, [{:a, 1}]},
            {:set, [{:a, 1}]}
          ],
          position <- [3, 2 ** 31, 2 ** 32 + 3, 2 ** 59 - 1],
          rest <- [[], [:my_default]] do
        table = new_table([type])
        :ets.insert(table, objects)

        assert_error ArgumentError,
                     build_argument_error_msg(
                       3,
                       "position is greater than the size of the object"
                     ),
                     {:ets, :lookup_element, [table, :a, position | rest]}
      end
    end

    test "raises ArgumentError if the table can't be read" do
      {_pid, private_table} = run_in_process(fn -> new_table([:private]) end)

      deleted_table = new_table()
      :ets.delete(deleted_table)

      for {table, message} <- [
            {private_table,
             "the table identifier refers to an ETS table with insufficient access rights"},
            {@table_name, "the table identifier does not refer to an existing ETS table"},
            {deleted_table, "the table identifier does not refer to an existing ETS table"},
            {make_ref(), "not a valid table identifier"},
            {1, "not an atom or a table identifier"}
          ],
          rest <- [[], [:my_default]] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, message),
                     {:ets, :lookup_element, [table, :a, 1 | rest]}

        assert_error ArgumentError,
                     build_multi_argument_error_msg([{1, message}, {3, "out of range"}]),
                     {:ets, :lookup_element, [table, :a, 0 | rest]}
      end
    end
  end

  describe "match/1, match/3, match_object/1 and match_object/3" do
    # The client-only test has no counterpart here:
    # "is in the trace once, above its caller"

    test "goes through the whole table" do
      for type <- @table_types,
          {limit, sizes} <- [{1, [1, 1, 1]}, {2, [2, 1]}, {3, [3]}, {4, [3]}],
          {fun, expected} <- [
            match: [[:b, 3], [1, :a], [2, :b]],
            match_object: [{3, :b}, {:a, 1}, {:b, 2}]
          ] do
        table = new_table_with(type, [{:b, 2}, {3, :b}, {:a, 1}])
        result = batches_with(fun, apply(:ets, fun, [table, {:"$2", :"$1"}, limit]))

        assert Enum.map(result, &length/1) === sizes

        if type == :ordered_set do
          assert Enum.concat(result) === expected
        else
          assert result
                 |> Enum.concat()
                 |> Enum.sort() === Enum.sort(expected)
        end
      end
    end

    test "the continuations of an ordered set" do
      table = new_table_with(:ordered_set, [{:b, 2}, {3, :b}, {:a, 1}])

      for {fun, batch1, batch2} <- [
            {:match, [[:b]], [[1]]},
            {:match_object, [{3, :b}], [{:a, 1}]}
          ] do
        {_batch, continuation1} = result1 = apply(:ets, fun, [table, {:_, :"$1"}, 1])
        result2 = apply(:ets, fun, [continuation1])

        assert_batch(result1, batch1, {table, 3, [], 1, :spec, [], 0, 0})
        assert_batch(result2, batch2, {table, :a, [], 1, :spec, [], 0, 0})
      end
    end

    test "the continuations of several objects with the bound key" do
      objects = for number <- 1..5, do: {:k, number}

      for type <- [:bag, :duplicate_bag],
          {fun, [m1, m2, m3, m4, m5]} <- [match: Enum.map(1..5, &[&1]), match_object: objects] do
        table = new_table_with(type, [{:a, 1} | objects])

        {_batch, continuation1} = result1 = apply(:ets, fun, [table, {:k, :"$1"}, 2])
        {_batch, continuation2} = result2 = apply(:ets, fun, [continuation1])

        assert_batch(result1, [m4, m5], {table, -1, 2, :spec, [m1, m2, m3], 3})
        assert_batch(result2, [m2, m3], {table, -1, 2, :spec, [m1], 1})
        assert apply(:ets, fun, [continuation2]) === {[m1], :"$end_of_table"}
      end
    end

    test "nothing matches" do
      for type <- @table_types,
          pattern <- [{:_, 4}, {:a, 2}, {}, []],
          fun <- [:match, :match_object] do
        table = new_table_with(type, @objects)

        assert apply(:ets, fun, [table, pattern, 1]) === :"$end_of_table"
      end
    end

    test "the end of the table" do
      assert :ets.match(:"$end_of_table") === :"$end_of_table"
      assert :ets.match_object(:"$end_of_table") === :"$end_of_table"
    end

    test "raises ArgumentError if a map key in the pattern is a variable" do
      for type <- @table_types, fun <- [:match, :match_object] do
        assert_error ArgumentError,
                     "argument error",
                     {:ets, fun, [new_table_with(type, @objects), {:_, %{:"$1" => 1}}, 1]}
      end
    end

    test "raises ArgumentError if the table can't be read" do
      message =
        build_argument_error_msg(
          1,
          "the table identifier does not refer to an existing ETS table"
        )

      for fun <- [:match, :match_object] do
        assert_error ArgumentError, message, {:ets, fun, [@table_name, :_, 1]}
      end
    end

    test "raises ArgumentError for a bad limit" do
      for type <- @table_types, fun <- [:match, :match_object] do
        assert_error ArgumentError,
                     build_argument_error_msg(3, "out of range"),
                     {:ets, fun, [new_table_with(type, @objects), :_, 0]}
      end
    end

    test "raises ArgumentError for a term that isn't a continuation" do
      for fun <- [:match, :match_object], term <- [:a, {new_table()}] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid continuation"),
                     {:ets, fun, [term]}
      end
    end
  end

  describe "match/2 and match_object/2" do
    # The client-only test has no counterpart here:
    # "is in the trace once, above its caller"

    # Checks the variables match/2 gives and the objects match_object/2 gives in each type of table.
    # They're in key order only in an ordered set.
    defp assert_matched(objects, pattern, expected_vars, expected_objects) do
      for type <- @table_types,
          {fun, expected} <- [match: expected_vars, match_object: expected_objects] do
        table = new_table_with(type, objects)
        result = apply(:ets, fun, [table, pattern])

        if type == :ordered_set do
          assert result === expected
        else
          assert Enum.sort(result) === Enum.sort(expected)
        end
      end
    end

    test "variables out of order and a wildcard" do
      assert_matched(
        [{:c, 3, 4, :b}, {:b, 2}, {:a, 1, 2, :b}],
        {:"$3", :_, :"$1", :"$2"},
        [[2, :b, :a], [4, :b, :c]],
        [{:a, 1, 2, :b}, {:c, 3, 4, :b}]
      )
    end

    test "a wildcard alone" do
      assert_matched(@objects, :_, [[], [], []], [{:a, 1}, {:b, 2}, {:c, 3}])
    end

    test "a repeated variable" do
      assert_matched(
        [{:a, :a}, {:b, 2}, {1, 1}],
        {:"$1", :"$1"},
        [[1], [:a]],
        [{1, 1}, {:a, :a}]
      )
    end

    test "a bound key" do
      assert_matched(@objects, {:b, :"$1"}, [[2]], [{:b, 2}])
    end

    test "several objects with the bound key" do
      for {type, numbers} <- [bag: [3, 1], duplicate_bag: [3, 1, 3]] do
        table = new_table_with(type, [{:b, 2}, {:a, 3}, {:a, 1}, {:a, 3}])

        assert :ets.match(table, {:a, :"$1"}) === Enum.map(numbers, &[&1])
        assert :ets.match_object(table, {:a, :_}) === Enum.map(numbers, &{:a, &1})
      end
    end

    test "nothing matches" do
      for pattern <- [{:_, 4}, {:a, 2}, {:_}, {}, [], :a, :"$$", :"$_"] do
        assert_matched(@objects, pattern, [], [])
      end
    end

    test "empty table" do
      assert_matched([], :_, [], [])
      assert_matched([], {:a, :"$1"}, [], [])
    end

    test "table of another process that isn't private" do
      for protection <- [:protected, :public] do
        {_pid, table} = run_in_process(fn -> new_table_with(:set, [{:a, 1}], [protection]) end)

        assert :ets.match(table, {:"$1", :"$2"}) == [[:a, 1]]
        assert :ets.match_object(table, :_) == [{:a, 1}]
      end
    end

    test "raises ArgumentError if a map key in the pattern is a variable" do
      for type <- @table_types, objects <- [[], @objects], fun <- [:match, :match_object] do
        table = new_table_with(type, objects)

        assert_error ArgumentError,
                     "argument error",
                     {:ets, fun, [table, {:_, %{:"$1" => 1}}]}
      end
    end

    # The pattern is wrong too, but only the table is reported.
    test "raises ArgumentError if the table can't be read" do
      deleted_table = new_table()
      :ets.delete(deleted_table)

      {_pid, private_table} = run_in_process(fn -> new_table([:private]) end)

      for {table, message} <- [
            {private_table,
             "the table identifier refers to an ETS table with insufficient access rights"},
            {@table_name, "the table identifier does not refer to an existing ETS table"},
            {deleted_table, "the table identifier does not refer to an existing ETS table"},
            {make_ref(), "not a valid table identifier"},
            {1, "not an atom or a table identifier"}
          ],
          fun <- [:match, :match_object] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, message),
                     {:ets, fun, [table, {:_, %{:"$1" => 1}}]}
      end
    end
  end

  describe "match_spec_compile/1" do
    # The client-only test has no counterpart here:
    # "releases the compiled match specs that are no longer in memory"

    test "gives a new reference each time" do
      ref_1 = :ets.match_spec_compile([{:_, [], [1]}])
      ref_2 = :ets.match_spec_compile([{:_, [], [1]}])

      assert is_reference(ref_1)
      assert is_reference(ref_2)
      assert ref_1 !== ref_2
    end

    test "raises ArgumentError if the match spec is not valid" do
      for spec <- [
            [],
            :a,
            [{:_, [], [1]} | :a],
            [{:_, []}],
            [{:_, [], [{1}]}],
            :ets.match_spec_compile([{:_, [], [1]}])
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not a valid match specification"),
                     {:ets, :match_spec_compile, [spec]}
      end
    end

    test "raises SystemLimitError if the match spec is nested too deep" do
      deep = Enum.reduce(1..20_000, [], fn _index, list -> [list] end)
      message = build_argument_error_msg(1, "not a valid match specification")

      assert_error SystemLimitError,
                   "a system limit has been reached due to " <>
                     String.replace(message, "were found ", ""),
                   {:ets, :match_spec_compile, [[{:_, [], [deep]}]]}
    end
  end

  describe "match_spec_run_r/3" do
    setup do
      # Gives the second element of the pairs whose first element is above 1.
      compiled = :ets.match_spec_compile([{{:"$1", :"$2"}, [{:>, :"$1", 1}], [:"$2"]}])

      [compiled: compiled, pairs: [{2, :a}, {1, :b}, {3, :c}]]
    end

    test "puts the results in front of the accumulator in reverse order, without the elements that don't match",
         %{compiled: compiled, pairs: pairs} do
      assert :ets.match_spec_run_r(pairs, compiled, [:d]) === [:c, :a, :d]
    end

    test "gives the accumulator if no element matches", %{compiled: compiled} do
      assert :ets.match_spec_run_r([{1, :b}, {2}, :x], compiled, [:d]) === [:d]
    end

    test "gives the accumulator for an empty list", %{compiled: compiled} do
      for acc <- [[], [:d], :d] do
        assert :ets.match_spec_run_r([], compiled, acc) === acc
      end
    end

    test "runs on elements that aren't tuples" do
      terms = [:a, 1, [:b], "c", %{d: 1}]
      compiled = :ets.match_spec_compile([{:"$1", [], [:"$1"]}])

      assert :ets.match_spec_run_r(terms, compiled, []) === Enum.reverse(terms)
    end

    test "keeps a result that is false" do
      compiled = :ets.match_spec_compile([{:"$1", [], [{:is_atom, :"$1"}]}])

      assert :ets.match_spec_run_r([:a, 1], compiled, []) === [false, true]
    end

    test "gives an improper list if the accumulator isn't a list", %{
      compiled: compiled,
      pairs: pairs
    } do
      assert :ets.match_spec_run_r(pairs, compiled, :d) === [:c, :a | :d]
    end

    test "runs the same compiled match spec more than once", %{compiled: compiled, pairs: pairs} do
      for _index <- 1..2 do
        assert :ets.match_spec_run_r(pairs, compiled, []) === [:c, :a]
      end
    end

    test "runs a copy of a compiled match spec", %{compiled: compiled, pairs: pairs} do
      copy =
        compiled
        |> :erlang.term_to_binary()
        |> :erlang.binary_to_term()

      assert :ets.match_spec_run_r(pairs, copy, []) === [:c, :a]
    end

    test "raises ArgumentError if the first argument is not a proper list", %{compiled: compiled} do
      for list <- [:x, {2, :a}, [{2, :a} | :x]] do
        assert_error ArgumentError,
                     "argument error",
                     {:ets, :match_spec_run_r, [list, compiled, []]}
      end
    end

    test "raises ArgumentError if the second argument is not a compiled match spec", %{
      pairs: pairs
    } do
      for not_compiled <- [make_ref(), [{:"$1", [], [:"$1"]}], [], :x],
          list <- [pairs, []] do
        assert_error ArgumentError,
                     "argument error",
                     {:ets, :match_spec_run_r, [list, not_compiled, []]}
      end
    end
  end

  describe "member/2" do
    test "tells whether the table has an object with the key" do
      for type <- @table_types do
        table = new_table([type])
        assert :ets.member(table, :a) == false

        :ets.insert(table, [{:a, 1}, {:a, 2}])
        assert :ets.member(table, :a) == true
        assert :ets.member(table, :b) == false

        :ets.delete(table, :a)
        assert :ets.member(table, :a) == false
      end
    end

    test "keys that are equal but not strictly equal" do
      for type <- @table_types do
        table = new_table([type])
        :ets.insert(table, {1})

        assert :ets.member(table, 1) == true
        assert :ets.member(table, 1.0) == (type == :ordered_set)
      end
    end

    test "key deleted from a fixed table" do
      for type <- @table_types do
        table = new_table([type])
        :ets.insert(table, {:a})
        :ets.safe_fixtable(table, true)
        :ets.delete(table, :a)

        assert :ets.member(table, :a) == false
      end
    end

    test "table of another process that isn't private" do
      for protection <- [:protected, :public] do
        {_pid, table} =
          run_in_process(fn ->
            new_table_id = new_table([protection])
            :ets.insert(new_table_id, {:a})

            new_table_id
          end)

        assert :ets.member(table, :a) == true
      end
    end

    test "raises ArgumentError if the table can't be read" do
      deleted_table = new_table()
      :ets.delete(deleted_table)

      inaccessible_cases =
        for protection <- [:private] do
          {_pid, table} = run_in_process(fn -> new_table([protection]) end)

          {table, "the table identifier refers to an ETS table with insufficient access rights"}
        end

      other_cases = [
        {@table_name, "the table identifier does not refer to an existing ETS table"},
        {deleted_table, "the table identifier does not refer to an existing ETS table"},
        {make_ref(), "not a valid table identifier"},
        {1, "not an atom or a table identifier"}
      ]

      for {table, message} <- inaccessible_cases ++ other_cases do
        assert_error ArgumentError,
                     build_argument_error_msg(1, message),
                     {:ets, :member, [table, :a]}
      end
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
      assert :ets.info(table, :compressed) == false
      assert :ets.info(table, :read_concurrency) == false
      assert :ets.info(table, :write_concurrency) == false
      assert :ets.info(table, :decentralized_counters) == false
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

    test "compressed" do
      for protection <- [:private, :protected, :public] do
        assert setting([:compressed, protection], :compressed) == true
      end
    end

    test "read_concurrency" do
      off = {:read_concurrency, false}
      on = {:read_concurrency, true}

      for {options, expected} <- [
            {[off], false},
            {[on], true},
            {[on, off], false},
            {[off, on], true},
            {[:ordered_set, on], true},
            {[:public, on], true},
            {[:private, on], false},
            {[on, :private], false}
          ] do
        assert setting(options, :read_concurrency) == expected
      end
    end

    @tag skip: @skip_write_concurrency
    test "write_concurrency" do
      auto = {:write_concurrency, :auto}
      locks = fixed_locks(128)
      off = {:write_concurrency, false}
      on = {:write_concurrency, true}

      for {options, expected} <- [
            {[off], false},
            {[on], true},
            {[auto], :auto},
            {[locks], {:debug_hash_fixed_number_of_locks, 128}},
            {[on, off], false},
            {[auto, off], false},
            {[locks, off], false},
            {[auto, on], true},
            {[locks, on], true},
            {[on, auto], :auto},
            {[locks, auto], :auto},
            {[on, locks], {:debug_hash_fixed_number_of_locks, 128}},
            {[:ordered_set, on], true},
            {[:ordered_set, auto], :auto},
            {[:public, on], true},
            {[:private, on], false},
            {[:private, auto], false},
            {[:private, locks], false},
            {[on, :private], false},
            {[:ordered_set, :private, on], false}
          ] do
        assert setting(options, :write_concurrency) == expected
      end
    end

    @tag skip: @skip_write_concurrency
    test "a fixed number of locks is rounded down to a power of two, at least 64" do
      for {count, expected} <- [
            {1, 64},
            {63, 64},
            {64, 64},
            {127, 64},
            {128, 128},
            {1000, 512},
            {32_767, 16_384},
            {32_768, 32_768}
          ] do
        assert setting([fixed_locks(count)], :write_concurrency) ==
                 {:debug_hash_fixed_number_of_locks, expected}
      end
    end

    @tag skip: @skip_write_concurrency
    test "decentralized_counters" do
      auto = {:write_concurrency, :auto}
      counters_off = {:decentralized_counters, false}
      counters_on = {:decentralized_counters, true}
      locks = fixed_locks(64)
      off = {:write_concurrency, false}
      on = {:write_concurrency, true}

      for {options, expected} <- [
            # Without the option, the type and write_concurrency decide.
            {[on], false},
            {[auto], true},
            {[locks], true},
            {[auto, on], false},
            {[locks, on], false},
            {[on, auto], true},
            {[auto, off], false},
            {[auto, off, on], false},
            {[:ordered_set], false},
            {[:ordered_set, on], true},
            {[on, :ordered_set], true},
            {[:ordered_set, auto], true},

            # The type at the point of the write_concurrency option counts.
            {[:ordered_set, on, :bag], true},
            {[:ordered_set, :bag, on], false},

            # The option wins, wherever it is.
            {[counters_on, on], true},
            {[on, counters_on], true},
            {[counters_off, auto], false},
            {[auto, counters_off], false},
            {[counters_off, :ordered_set, on], false},
            {[on, counters_off, counters_on], true},
            {[on, counters_on, counters_off], false},

            # They are off without write concurrency.
            {[counters_on], false},
            {[counters_on, off], false},
            {[:ordered_set, counters_on], false},
            {[:private, auto], false},
            {[:private, on, counters_on], false},
            {[:ordered_set, on, :private], false}
          ] do
        assert setting(options, :decentralized_counters) == expected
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

      for options <- [
            [:ordered_set, locks],
            [locks, :ordered_set],
            [:ordered_set, locks, :set],
            [:ordered_set, locks, :private]
          ] do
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

  describe "next/2, next_lookup/2, prev/2 and prev_lookup/2" do
    test "a whole walk gives every key once" do
      for type <- @table_types, {fun, start_fun} <- @step_functions do
        table = new_table([type, {:keypos, 2}])
        :ets.insert(table, Enum.map(0..99, &{:a, &1}))

        results = walk(table, fun, start_fun)
        expected = Enum.map(0..99, &step_result(fun, &1, [{:a, &1}]))

        cond do
          type != :ordered_set -> assert Enum.sort(results) == expected
          start_fun in [:last, :last_lookup] -> assert results == Enum.reverse(expected)
          true -> assert results == expected
        end
      end
    end

    test "several objects with a key" do
      objects = [{:a, 3}, {:a, 1}, {:a, 2}]

      for type <- [:bag, :duplicate_bag], {fun, start_fun} <- @step_functions do
        table = new_table([type])
        :ets.insert(table, [{:b} | objects])

        results = walk(table, fun, start_fun)

        assert Enum.sort(results) == [
                 step_result(fun, :a, objects),
                 step_result(fun, :b, [{:b}])
               ]
      end
    end

    test "missing key in an ordered set" do
      table = new_table([:ordered_set])
      empty_table = new_table([:ordered_set])
      :ets.insert(table, [{1}, {3}])

      for {fun, _start_fun} <- @step_functions do
        next? = fun in [:next, :next_lookup]
        one = step_result(fun, 1, [{1}])
        three = step_result(fun, 3, [{3}])

        for {key, expected} <- [
              {0, if(next?, do: one, else: :"$end_of_table")},
              {2, if(next?, do: three, else: one)},
              {:a, if(next?, do: :"$end_of_table", else: three)}
            ] do
          assert apply(:ets, fun, [table, key]) == expected
          assert apply(:ets, fun, [empty_table, key]) == :"$end_of_table"
        end
      end
    end

    test "1.0 as the key in an ordered set with 1" do
      table = new_table([:ordered_set])
      :ets.insert(table, [{0}, {1}, {2}])

      for {fun, _start_fun} <- @step_functions do
        key = if fun in [:next, :next_lookup], do: 2, else: 0

        assert apply(:ets, fun, [table, 1.0]) === step_result(fun, key, [{key}])
      end
    end

    test ":$end_of_table as a stored key in a table that isn't an ordered set" do
      for type <- [:bag, :duplicate_bag, :set], {fun, _start_fun} <- @step_functions do
        table = new_table([type])
        :ets.insert(table, {:"$end_of_table"})

        assert apply(:ets, fun, [table, :"$end_of_table"]) == :"$end_of_table"
      end
    end

    test "table of another process that isn't private" do
      for protection <- [:protected, :public] do
        {_pid, table} =
          run_in_process(fn ->
            new_table_id = new_table([protection])
            :ets.insert(new_table_id, {:a})

            new_table_id
          end)

        for {fun, _start_fun} <- @step_functions do
          assert apply(:ets, fun, [table, :a]) == :"$end_of_table"
        end
      end
    end

    test "raises ArgumentError if the table doesn't take the key" do
      hash_cases =
        for type <- [:bag, :duplicate_bag, :set], key <- [:a, 1.0, :"$end_of_table"] do
          {type, key}
        end

      for {type, key} <- [{:ordered_set, :"$end_of_table"} | hash_cases],
          {fun, _start_fun} <- @step_functions do
        table = new_table([type])
        :ets.insert(table, {1})

        assert_error ArgumentError,
                     build_argument_error_msg(2, "not a key that exists in the table"),
                     {:ets, fun, [table, key]}
      end
    end

    # The key is missing too, but only the table is reported.
    test "raises ArgumentError if the table can't be read" do
      deleted_table = new_table()
      :ets.delete(deleted_table)

      {_pid, private_table} = run_in_process(fn -> new_table([:private]) end)

      for {table, message} <- [
            {private_table,
             "the table identifier refers to an ETS table with insufficient access rights"},
            {@table_name, "the table identifier does not refer to an existing ETS table"},
            {deleted_table, "the table identifier does not refer to an existing ETS table"},
            {make_ref(), "not a valid table identifier"},
            {1, "not an atom or a table identifier"}
          ],
          {fun, _start_fun} <- @step_functions do
        assert_error ArgumentError,
                     build_argument_error_msg(1, message),
                     {:ets, fun, [table, :a]}
      end
    end
  end

  describe "rename/2" do
    test "named table" do
      new_table([:named_table])
      :ets.insert(@table_name, {:a, 1})
      reference = :ets.whereis(@table_name)

      assert :ets.rename(@table_name, @new_name) == @new_name

      assert :ets.lookup(@new_name, :a) == [{:a, 1}]
      assert :ets.whereis(@new_name) == reference

      # The old name is free again.
      assert :ets.whereis(@table_name) == :undefined
      assert new_table([:named_table]) == @table_name
    end

    test "named table by its reference" do
      new_table([:named_table])
      reference = :ets.whereis(@table_name)

      assert :ets.rename(reference, @new_name) == @new_name
      assert :ets.whereis(@new_name) == reference
    end

    test "named table back to its old name" do
      new_table([:named_table])
      :ets.rename(@table_name, @new_name)

      assert :ets.rename(@new_name, @table_name) == @table_name
      assert :ets.whereis(@new_name) == :undefined
    end

    test "the new name is free after the table is deleted" do
      new_table([:named_table])
      :ets.rename(@table_name, @new_name)
      :ets.delete(@new_name)

      assert :ets.whereis(@new_name) == :undefined
    end

    test "unnamed table, also to its own name and to a taken one" do
      table = new_table()
      :ets.insert(table, {:a, 1})

      assert :ets.rename(table, @new_name) == table
      assert :ets.whereis(@new_name) == :undefined
      assert :ets.rename(table, @new_name) == table

      new_table([:named_table])
      reference = :ets.whereis(@table_name)

      assert :ets.rename(table, @table_name) == table
      assert :ets.whereis(@table_name) == reference
      assert :ets.lookup(table, :a) == [{:a, 1}]
    end

    test "public table of another process" do
      {pid, _table} = run_in_process(fn -> new_table([:named_table, :public]) end)

      assert :ets.rename(@table_name, @new_name) == @new_name

      end_process(pid)
    end

    test "raises ArgumentError if the name is taken, also by the table itself" do
      new_table([:named_table])
      :ets.new(@new_name, [:named_table])

      for name <- [@new_name, @table_name] do
        reference = :ets.whereis(name)

        assert_error ArgumentError,
                     build_argument_error_msg(2, "table name already exists"),
                     {:ets, :rename, [@table_name, name]}

        assert :ets.whereis(name) == reference
      end
    end

    test "raises ArgumentError if the name isn't an atom" do
      for table <- [new_table(), new_table([:named_table])] do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "invalid table name (must be an atom)"),
                     {:ets, :rename, [table, 1]}
      end
    end

    test "raises ArgumentError if both arguments are invalid" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {1, "the table identifier does not refer to an existing ETS table"},
                     {2, "invalid table name (must be an atom)"}
                   ]),
                   {:ets, :rename, [@table_name, 1]}
    end

    test "raises ArgumentError if the table of another process isn't public" do
      for protection <- [:protected, :private] do
        {_pid, table} = run_in_process(fn -> new_table([protection]) end)

        assert_error ArgumentError,
                     build_argument_error_msg(
                       1,
                       "the table identifier refers to an ETS table with insufficient access rights"
                     ),
                     {:ets, :rename, [table, @new_name]}
      end
    end

    test "raises ArgumentError if there's no such table" do
      deleted_table = new_table()
      :ets.delete(deleted_table)

      for {table, message} <- [
            {@table_name, "the table identifier does not refer to an existing ETS table"},
            {deleted_table, "the table identifier does not refer to an existing ETS table"},
            {make_ref(), "not a valid table identifier"},
            {1, "not an atom or a table identifier"}
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, message),
                     {:ets, :rename, [table, @new_name]}
      end
    end
  end

  describe "safe_fixtable/2" do
    test "a walk goes on from each key it deletes" do
      for type <- @table_types do
        table = new_table([type])
        :ets.insert(table, Enum.flat_map(0..99, &[{&1, :a}, {&1, :b}]))

        assert :ets.safe_fixtable(table, true) == true

        keys = walk_and_delete(table, :ets.first(table))

        assert Enum.sort(keys) == Enum.to_list(0..99)
        assert :ets.safe_fixtable(table, false) == true
      end
    end

    test "a deleted key put back" do
      for type <- @table_types do
        table = new_filled_table(type)
        :ets.safe_fixtable(table, true)
        :ets.delete(table, :a)
        :ets.insert(table, {:a, :b})

        assert :ets.first(table) == :a
        assert :ets.next(table, :a) == :"$end_of_table"
        assert :ets.lookup(table, :a) == [{:a, :b}]
      end
    end

    test "only a key deleted while the table is fixed keeps its place" do
      for type <- [:bag, :duplicate_bag, :set] do
        table = new_filled_table(type)
        :ets.delete(table, :a)
        :ets.safe_fixtable(table, true)
        :ets.safe_fixtable(table, true)
        :ets.delete(table, :a)
        assert_no_place(table)

        :ets.insert(table, {:a})
        :ets.delete(table, :a)

        :ets.safe_fixtable(table, false)

        for {fun, _start_fun} <- @step_functions do
          assert apply(:ets, fun, [table, :a]) == :"$end_of_table"
        end

        :ets.safe_fixtable(table, false)
        assert_no_place(table)
      end
    end

    test "unfixing by a process that has no fixation does nothing" do
      table = new_filled_table(:set)
      assert :ets.safe_fixtable(table, false) == true

      :ets.safe_fixtable(table, true)
      :ets.delete(table, :a)

      {_pid, result} = run_in_process(fn -> :ets.safe_fixtable(table, false) end)

      assert result == true
      assert :ets.next(table, :a) == :"$end_of_table"
    end

    test "a process that ends lets go of the table" do
      table = new_filled_table(:set)

      {pid, _result} =
        run_in_process(fn ->
          :ets.safe_fixtable(table, true)
          :ets.safe_fixtable(table, true)
        end)

      :ets.delete(table, :a)
      assert :ets.next(table, :a) == :"$end_of_table"

      end_process(pid)

      assert_no_place(table)
    end

    test "the table keeps the times it was first fixed" do
      table = new_filled_table(:set)

      monotonic_before = :erlang.monotonic_time()
      timestamp_before = :erlang.timestamp()
      :ets.safe_fixtable(table, true)
      timestamp_after = :erlang.timestamp()
      monotonic_after = :erlang.monotonic_time()

      {monotonic, _processes} = :ets.info(table, :safe_fixed_monotonic_time)
      {timestamp, _processes} = :ets.info(table, :safe_fixed)

      assert monotonic in monotonic_before..monotonic_after

      assert timestamp >= timestamp_before
      assert timestamp <= timestamp_after

      run_in_process(fn -> :ets.safe_fixtable(table, true) end)
      :ets.safe_fixtable(table, false)

      assert {^monotonic, [_process]} = :ets.info(table, :safe_fixed_monotonic_time)
      assert {^timestamp, [_process]} = :ets.info(table, :safe_fixed)
    end

    test "raises ArgumentError if the second argument isn't a boolean" do
      for arg <- [:a, 1, nil] do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "not a boolean value"),
                     {:ets, :safe_fixtable, [new_table(), arg]}
      end
    end

    # The second argument is wrong too, but only the table is reported.
    test "raises ArgumentError if the table can't be read" do
      deleted_table = new_table()
      :ets.delete(deleted_table)

      {_pid, private_table} = run_in_process(fn -> new_table([:private]) end)

      for {table, message} <- [
            {private_table,
             "the table identifier refers to an ETS table with insufficient access rights"},
            {@table_name, "the table identifier does not refer to an existing ETS table"},
            {deleted_table, "the table identifier does not refer to an existing ETS table"},
            {make_ref(), "not a valid table identifier"},
            {1, "not an atom or a table identifier"}
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, message),
                     {:ets, :safe_fixtable, [table, 1]}
      end
    end
  end

  describe "select/1" do
    # The batches of a select with a limit, given the result of its first call.
    defp batches(:"$end_of_table"), do: []
    defp batches({batch, continuation}), do: [batch | batches(:ets.select(continuation))]

    test "goes through the whole table" do
      objects = for number <- 1..7, do: {number, :a}

      for type <- @table_types, limit <- 1..3 do
        result =
          type
          |> new_table_with(objects)
          |> :ets.select(spec_for([:_]), limit)
          |> batches()

        expected = Enum.chunk_every(objects, limit)
        assert Enum.map(result, &length/1) === Enum.map(expected, &length/1)

        assert result
               |> Enum.concat()
               |> Enum.sort() === objects

        if type == :ordered_set, do: assert(result === expected)
      end
    end

    test "goes through a large table" do
      objects = for number <- 1..3000, do: {number, rem(number, 3)}

      for type <- @table_types, limit <- [1, 700] do
        result =
          type
          |> new_table_with(objects)
          |> :ets.select(spec_for([{:_, 0}]), limit)
          |> batches()

        {full_batches, [last_batch]} = Enum.split(result, -1)

        assert Enum.all?(full_batches, &(length(&1) === limit))
        assert length(last_batch) in 1..limit

        assert result
               |> Enum.concat()
               |> Enum.sort() === Enum.filter(objects, &(elem(&1, 1) == 0))
      end
    end

    test "goes through several keys with several objects each" do
      objects = for key <- 1..3, number <- 1..4, do: {key, number}

      for type <- [:bag, :duplicate_bag],
          heads <- [[:_], [{1, :_}, {2, :_}, {3, :_}]],
          limit <- 1..5 do
        result =
          type
          |> new_table_with(objects)
          |> :ets.select(spec_for(heads), limit)
          |> batches()

        expected = Enum.chunk_every(objects, limit)
        assert Enum.map(result, &length/1) === Enum.map(expected, &length/1)

        assert result
               |> Enum.concat()
               |> Enum.sort() === objects
      end
    end

    test "the order of several objects with one key" do
      objects = for number <- 1..7, do: {:k, number}

      for type <- [:bag, :duplicate_bag],
          head <- [{:_, :"$1"}, {:k, :"$1"}],
          {limit, expected} <- [
            {1, [[7], [6], [1], [5], [2], [4], [3]]},
            {2, [[6, 7], [4, 5], [2, 1], [3]]},
            {3, [[5, 6, 7], [2, 3, 4], [1]]},
            {7, [[1, 2, 3, 4, 5, 6, 7]]}
          ] do
        table = new_table_with(type, objects)

        assert batches(:ets.select(table, [{head, [], [:"$1"]}], limit)) === expected
      end
    end

    test "the next continuation of an ordered set" do
      name = :hologram_ets_test_select_1
      :ets.new(name, [:ordered_set, :named_table])
      :ets.insert(name, @objects)
      spec = spec_for([{:a, :_}, {:b, :_}, {:c, :_}])

      # The table stays as it was given.
      for table <- [name, :ets.whereis(name)] do
        {_batch, continuation1} = :ets.select(table, spec, 1)
        {_batch, continuation2} = result2 = :ets.select(continuation1)
        {_batch, continuation3} = result3 = :ets.select(continuation2)

        assert_batch(result2, [{:b, 2}], {table, :b, :c, 1, :spec, [], 0, 0})
        # A full batch has a continuation also at the end of the table.
        assert_batch(result3, [{:c, 3}], {table, :c, :c, 1, :spec, [], 0, 0})

        assert elem(continuation2, 4) === elem(continuation1, 4)
        assert :ets.select(continuation3) === :"$end_of_table"
      end
    end

    test "the next continuation of the other types" do
      for type <- [:bag, :duplicate_bag] do
        table = new_table_with(type, for(number <- 1..5, do: {:k, number}))

        {_batch, continuation1} = :ets.select(table, spec_for([{:k, :_}]), 2)
        {_batch, continuation2} = result2 = :ets.select(continuation1)

        assert_batch(result2, [{:k, 2}, {:k, 3}], {table, -1, 2, :spec, [{:k, 1}], 1})
        assert elem(continuation2, 3) === elem(continuation1, 3)
        assert :ets.select(continuation2) === {[{:k, 1}], :"$end_of_table"}
      end
    end

    test "a continuation can be used again" do
      for type <- @table_types do
        table = new_table_with(type, @objects)
        {_batch, continuation} = :ets.select(table, spec_for([:_]), 1)

        assert :ets.select(continuation) === :ets.select(continuation)
      end
    end

    test "an ordered set that changes between the calls" do
      table = new_table_with(:ordered_set, for(number <- 2..12//2, do: {number}))
      spec = [{{:"$1"}, [], [:"$1"]}]

      assert {[2, 4], continuation1} = :ets.select(table, spec, 2)

      # The last key and the next one go, and there are new keys on both sides of the last one.
      :ets.delete(table, 4)
      :ets.delete(table, 6)
      :ets.insert(table, [{1}, {3}, {5}])

      assert {[5, 8], continuation2} = :ets.select(continuation1)

      # A key that is == to the last one isn't after it.
      :ets.delete(table, 8)
      :ets.insert(table, [{8.0}, {13}])

      assert {[10, 12], continuation3} = :ets.select(continuation2)
      assert :ets.select(continuation3) === {[13], :"$end_of_table"}

      :ets.delete_all_objects(table)
      assert :ets.select(continuation3) === :"$end_of_table"
    end

    test "keys given in part in an ordered set" do
      keys = [{:item, 1}, {:user, 1}, {:user, 2}, {:user, 3}, {:user, 4}, {:user, 5}, {:zone, 1}]
      table = new_table_with(:ordered_set, for(key <- keys, do: {key, :a}))
      spec = [{{{:user, :"$1"}, :_}, [], [:"$1"]}]

      assert batches(:ets.select(table, spec, 1)) === [[1], [2], [3], [4], [5]]
      assert batches(:ets.select(table, spec, 2)) === [[1, 2], [3, 4], [5]]
      assert batches(:ets.select(table, spec, 5)) === [[1, 2, 3, 4, 5]]

      two_heads = [
        {{{:zone, :_}, :_}, [], [:zone]},
        {{{:item, :_}, :_}, [], [:item]}
      ]

      assert batches(:ets.select(table, two_heads, 1)) === [[:item], [:zone]]
    end

    test "the end of the table" do
      assert :ets.select(:"$end_of_table") === :"$end_of_table"
    end

    test "raises ArgumentError if the table can't be read" do
      message = build_argument_error_msg(1, "invalid continuation")

      for type <- @table_types do
        table = new_table_with(type, @objects)
        {_batch, continuation} = :ets.select(table, spec_for([:_]), 1)

        {_pid, private_table} = run_in_process(fn -> new_table([type, :private]) end)

        for table_id <- [private_table, @table_name, make_ref(), 1] do
          assert_error ArgumentError,
                       message,
                       {:ets, :select, [put_elem(continuation, 0, table_id)]}
        end

        :ets.delete(table)
        assert_error ArgumentError, message, {:ets, :select, [continuation]}
      end
    end

    test "raises ArgumentError for a term that isn't a continuation" do
      message = build_argument_error_msg(1, "invalid continuation")

      for term <- [:a, 1, [], "abc", make_ref(), {}, {:a}, {new_table()}] do
        assert_error ArgumentError, message, {:ets, :select, [term]}
      end
    end

    test "raises ArgumentError if the match spec isn't a live compiled one" do
      message = build_argument_error_msg(1, "invalid continuation")

      for type <- @table_types do
        table = new_table_with(type, @objects)
        spec_index = if type == :ordered_set, do: 4, else: 3

        {_batch, continuation} = :ets.select(table, spec_for([:_]), 1)

        for spec <- [make_ref(), spec_for([:_]), :a] do
          assert_error ArgumentError,
                       message,
                       {:ets, :select, [put_elem(continuation, spec_index, spec)]}
        end
      end
    end
  end

  describe "select/1 with a hand-made continuation of an ordered set" do
    # The smallest and the largest small integer.
    @max_small 2 ** 59 - 1
    @min_small -(2 ** 59)

    # A continuation that goes on after the key, or before it for a reverse one, with the given
    # elements changed.
    defp ordered_continuation(table, last_key, limit, changes \\ []) do
      elements =
        Keyword.merge(
          [end: [], spec: number_spec(), accum: [], reverse: 0, got: 0],
          changes
        )

      {table, last_key, elements[:end], limit, elements[:spec], elements[:accum],
       elements[:reverse], elements[:got]}
    end

    # A compiled match spec that gives the first element of the objects.
    defp number_spec, do: :ets.match_spec_compile([{{:"$1"}, [], [:"$1"]}])

    # An ordered set with the keys from 1 to the count.
    defp numbered_table(count) do
      new_table_with(:ordered_set, for(number <- 1..count, do: {number}))
    end

    # The batch after a continuation of ordered_continuation/4.
    defp select_ordered(table, last_key, limit, changes \\ []) do
      table
      |> ordered_continuation(last_key, limit, changes)
      |> :ets.select()
    end

    test "goes on after the last key" do
      table = numbered_table(6)
      spec = number_spec()

      for {last_key, batch, next_key} <- [
            {2, [3, 4], 4},
            {2.5, [3, 4], 4},
            {2.0, [3, 4], 4},
            {-1, [1, 2], 2}
          ] do
        # The end isn't looked at in a walk this short, and it's carried over.
        for range_end <- [[], 3, 1, :a, {1, :_}] do
          continuation = ordered_continuation(table, last_key, 2, end: range_end, spec: spec)
          expected = {batch, put_elem(continuation, 1, next_key)}

          assert :ets.select(continuation) === expected
        end
      end

      assert select_ordered(table, 5, 2) === {[6], :"$end_of_table"}
      assert select_ordered(table, 6, 2) === :"$end_of_table"
      assert select_ordered(table, :a, 2) === :"$end_of_table"
    end

    test "goes on before the last key in reverse" do
      table = numbered_table(6)
      spec = number_spec()

      # Any integer but 0 is for the reverse, and it's carried over.
      for reverse <- [1, 2, -1, @max_small, @min_small],
          {last_key, batch, next_key} <- [
            {4, [3, 2], 2},
            {3.5, [3, 2], 2},
            {4.0, [3, 2], 2},
            {:a, [6, 5], 5}
          ],
          range_end <- [[], 3, 5] do
        continuation =
          ordered_continuation(table, last_key, 2, end: range_end, spec: spec, reverse: reverse)

        expected = {batch, put_elem(continuation, 1, next_key)}

        assert :ets.select(continuation) === expected
      end

      assert select_ordered(table, 2, 2, reverse: 1) ===
               {[1], :"$end_of_table"}

      assert select_ordered(table, 1, 2, reverse: 1) === :"$end_of_table"
    end

    test "goes the other way to the end of the table with the limit 0" do
      table = numbered_table(6)

      for {last_key, changes, expected} <- [
            {2, [], [1]},
            {4, [], [1, 2, 3]},
            {1, [], []},
            {2, [reverse: 1], [6, 5, 4, 3]},
            {2, [reverse: -1], [6, 5, 4, 3]},
            {6, [reverse: 1], []},
            {4, [end: 2], [1, 2, 3]},
            {4, [accum: [:x, :y], got: 2], [1, 2, 3, :x, :y]},
            {4, [got: -3], [1, 2, 3]},
            {1, [accum: [:x], got: 1], [:x]},
            {1, [accum: [:x | :y], got: 1], [:x | :y]},
            {4, [accum: [:x | :y], got: 1], [1, 2, 3, :x | :y]}
          ] do
        assert select_ordered(table, last_key, 0, changes) === expected
      end
    end

    test "goes on with the results and the count it's given" do
      table = numbered_table(6)

      for {limit, changes, batch, last_key} <- [
            {2, [accum: [:x], got: 1], [:x, 3], 3},
            {3, [accum: [:x], got: 0], [:x, 3, 4, 5], 5},
            {3, [accum: [], got: 1], [3, 4], 4},
            {2, [got: -1], [3, 4, 5], 5},
            # The count never equals the limit, so nothing stops the walk.
            {2, [accum: [:x, :y], got: 2], [:y, :x, 3, 4, 5, 6], 6},
            {2, [got: @max_small - 10], [3, 4, 5, 6], 6},
            {-1, [], [3, 4, 5, 6], 6},
            {@min_small, [], [3, 4, 5, 6], 6},
            # A count under a negative limit can still reach it.
            {-1, [got: -3], [3, 4], 4}
          ] do
        continuation = ordered_continuation(table, 2, limit, changes)

        expected_continuation =
          continuation
          |> put_elem(1, last_key)
          |> put_elem(5, [])
          |> put_elem(7, 0)

        assert :ets.select(continuation) === {batch, expected_continuation}
      end
    end

    test "counts exactly when both the limit and the count are big" do
      table = numbered_table(5)

      for {limit, got, last_key} <- [
            {@max_small, @max_small - 3, 3},
            {2 ** 53 + 2, 2 ** 53, 2},
            {@min_small + 3, @min_small, 3},
            # The count is at the limit already, so nothing stops the walk.
            {@max_small, @max_small, 5}
          ] do
        continuation = ordered_continuation(table, 0, limit, got: got)

        expected_continuation =
          continuation
          |> put_elem(1, last_key)
          |> put_elem(7, 0)

        assert :ets.select(continuation) ===
                 {Enum.to_list(1..last_key), expected_continuation}
      end
    end

    test "nothing is left with the results and the count it's given" do
      table = numbered_table(6)

      for {limit, changes, expected} <- [
            {2, [accum: [:x], got: 1], {[:x], :"$end_of_table"}},
            {2, [accum: [:x, :y], got: 2], {[:y, :x], :"$end_of_table"}},
            {2, [got: 1], {[], :"$end_of_table"}},
            {2, [got: -1], {[], :"$end_of_table"}},
            {-1, [], :"$end_of_table"},
            # The results are lost when the count is 0.
            {2, [accum: [:x]], :"$end_of_table"},
            {2, [accum: [:x | :y]], :"$end_of_table"}
          ] do
        assert select_ordered(table, 6, limit, changes) === expected
      end
    end

    test "looks at the end only after each 1,000 objects" do
      table = numbered_table(3000)

      for {last_key, limit, changes, numbers} <- [
            {500, 5000, [end: 1000], 501..1500},
            {500, 5000, [end: 1499], 501..1500},
            {500, 5000, [end: 1500], 501..2500},
            {500, 5000, [end: 1501], 501..2500},
            {500, 5000, [end: 2499], 501..2500},
            {500, 5000, [end: 2500], 501..3000},
            {500, 5000, [], 501..3000},
            {500, -1, [end: 1000], 501..1500},
            {2500, 5000, [end: 2000, reverse: 1], 2499..1500//-1},
            {2500, 5000, [end: 1501, reverse: 1], 2499..1500//-1},
            {2500, 5000, [end: 1500, reverse: 1], 2499..500//-1},
            {2500, 5000, [end: 501, reverse: 1], 2499..500//-1},
            {2500, 5000, [end: 500, reverse: 1], 2499..1//-1}
          ] do
        assert select_ordered(table, last_key, limit, changes) ===
                 {Enum.to_list(numbers), :"$end_of_table"}
      end
    end

    test "looks at the end after each 1,000 objects with the limit 0" do
      table = numbered_table(3000)

      for {last_key, changes, numbers} <- [
            {2500, [end: 2000], 1500..2499},
            {2500, [end: 1501], 1500..2499},
            {2500, [end: 1500], 500..2499},
            {2500, [end: 500], 1..2499},
            {2500, [], 1..2499},
            {500, [end: 1000, reverse: 1], 1500..501//-1},
            {500, [end: 1499, reverse: 1], 1500..501//-1},
            {500, [end: 1500, reverse: 1], 2500..501//-1},
            {500, [end: 2500, reverse: 1], 3000..501//-1}
          ] do
        assert select_ordered(table, last_key, 0, changes) ===
                 Enum.to_list(numbers)
      end
    end

    test "counts the objects that don't match toward the 1,000" do
      table = numbered_table(3000)
      spec = :ets.match_spec_compile([{{1500}, [], [1500]}, {{1501}, [], [1501]}])

      # The one at the pause is still in the batch, the next one isn't.
      assert select_ordered(table, 500, 5, end: 1000, spec: spec) ===
               {[1500], :"$end_of_table"}

      assert select_ordered(table, 499, 5, end: 1000, spec: spec) ===
               :"$end_of_table"

      assert select_ordered(table, 499, 5, spec: spec) ===
               {[1500, 1501], :"$end_of_table"}
    end

    test "doesn't look at the end when the limit is reached at the 1,000th object" do
      table = numbered_table(3000)
      continuation = ordered_continuation(table, 500, 1000, end: 1000)

      assert :ets.select(continuation) ===
               {Enum.to_list(501..1500), put_elem(continuation, 1, 1500)}
    end

    test "has no continuation when the table ends at a 1,000th object" do
      for {count, has_continuation?} <- [
            {999, true},
            {1000, false},
            {1001, true},
            {2000, false}
          ],
          # Nothing stops the walk in both cases.
          {limit, got} <- [{-1, 0}, {3, 5}] do
        table = numbered_table(count + 2)

        for {last_key, reverse, numbers, final_key} <- [
              {2, 0, 3..(count + 2), count + 2},
              {count + 1, 1, count..1//-1, 1}
            ] do
          # Going back from count + 1 there are count keys left.
          continuation = ordered_continuation(table, last_key, limit, reverse: reverse, got: got)

          expected_continuation =
            if has_continuation? do
              continuation
              |> put_elem(1, final_key)
              |> put_elem(7, 0)
            else
              :"$end_of_table"
            end

          assert :ets.select(continuation) === {Enum.to_list(numbers), expected_continuation}
        end
      end
    end

    test "raises ArgumentError if an element is wrong" do
      message = build_argument_error_msg(1, "invalid continuation")
      table = numbered_table(6)
      continuation = ordered_continuation(table, 2, 2)

      not_small = [:a, 1.0, [], @max_small + 1, @min_small - 1]

      wrong_elements =
        for(index <- [3, 6, 7], term <- not_small, do: {index, term}) ++
          for term <- [:a, 0, {}, "abc"], do: {5, term}

      for {index, term} <- wrong_elements do
        assert_error ArgumentError,
                     message,
                     {:ets, :select, [put_elem(continuation, index, term)]}
      end
    end

    test "raises ArgumentError if the size is wrong or it's for a table of another type" do
      message = build_argument_error_msg(1, "invalid continuation")
      spec = number_spec()
      table = numbered_table(6)

      for continuation <- [
            {table, 2, [], 2, spec, [], 0},
            {table, 2, [], 2, spec, [], 0, 0, 0},
            {table, 0, 2, spec, [], 0},
            {table, 0, 2, spec, [], 0, 0}
          ] do
        assert_error ArgumentError, message, {:ets, :select, [continuation]}
      end
    end
  end

  describe "select/1 with a hand-made continuation of the other types" do
    @hashed_types [:bag, :duplicate_bag, :set]

    # A compiled match spec that gives the whole objects.
    defp object_spec, do: :ets.match_spec_compile([{:_, [], [:"$_"]}])

    test "splits the results it's given without reading the table" do
      spec = object_spec()

      for type <- @hashed_types do
        table = new_table_with(type, @objects)

        for {slot_index, limit, rest, rest_size, batch, next_rest} <- [
              {-1, 2, [:x, :y, :z], 3, [:y, :z], [:x]},
              {-1, 1, [:x, :y, :z], 3, [:z], [:y, :x]},
              {-5, 1, [:x, :y], 2, [:y], [:x]},
              {@min_small, 1, [:x, :y], 2, [:y], [:x]},
              # There's enough without reading, so the slot isn't checked.
              {0, 1, [:x, :y], 2, [:y], [:x]},
              {0, 1, [:x], 1, [:x], []},
              {@max_small, 2, [:x, :y], 2, [:x, :y], []},
              # The size is wrong.
              {-1, 1, [:x], 2, [], [:x]},
              {0, 1, [], 1, [], []},
              {-1, 1, [:x, :y, :z], 2, [:y, :z], [:x]},
              {-1, 1, [:x | :y], 2, :y, [:x]},
              {-1, 1, [:x, :y | :z], 2, [:y | :z], [:x]}
            ] do
          continuation = {table, slot_index, limit, spec, rest, rest_size}

          expected_continuation =
            {table, slot_index, limit, spec, next_rest, length(next_rest)}

          assert :ets.select(continuation) === {batch, expected_continuation}
        end
      end
    end

    test "counts exactly when both the limit and the size of the rest are big" do
      spec = object_spec()
      limit = @max_small - 1

      # The size of the rest is only 1 above the limit here, since the BEAM allocates memory for the
      # difference.
      for type <- @hashed_types do
        table = new_table_with(type, @objects)

        assert :ets.select({table, -1, limit, spec, [:x, :y], @max_small}) ===
                 {[:y], {table, -1, limit, spec, [:x], 1}}
      end
    end

    test "gives the last batch without reading the table" do
      spec = object_spec()

      for type <- @hashed_types do
        table = new_table_with(type, @objects)

        for {limit, rest, rest_size, expected} <- [
              {2, [:x, :y], 2, {[:x, :y], :"$end_of_table"}},
              {3, [:x, :y], 2, {[:x, :y], :"$end_of_table"}},
              {1, [], 0, :"$end_of_table"},
              # The size is wrong.
              {1, [:x, :y], 0, {[:x, :y], :"$end_of_table"}},
              {1, [], 1, :"$end_of_table"},
              {@max_small, [:x], @max_small, {[:x], :"$end_of_table"}},
              {2, [:x | :y], 1, {[:x | :y], :"$end_of_table"}}
            ] do
          assert :ets.select({table, -1, limit, spec, rest, rest_size}) === expected
        end
      end
    end

    test "puts what it reads in front of the results it's given" do
      spec = object_spec()

      for type <- [:bag, :duplicate_bag] do
        table = new_table_with(type, [{:k, 1}, {:k, 2}])

        for {rest, rest_size, expected} <- [
              {[], 0, [{:k, 1}, {:k, 2}]},
              {[:x], 1, [{:k, 1}, {:k, 2}, :x]},
              {[:x], 0, [{:k, 1}, {:k, 2}, :x]},
              {[:x | :y], 1, [{:k, 1}, {:k, 2}, :x | :y]}
            ] do
          assert :ets.select({table, 0, 9, spec, rest, rest_size}) ===
                   {expected, :"$end_of_table"}
        end

        assert {[{:k, 2}, :x], {^table, _slot_index, 2, ^spec, [{:k, 1}], 1}} =
                 :ets.select({table, 0, 2, spec, [:x], 1})

        :ets.insert(table, {:k, 3})

        assert {[{:k, 3}, :x], {^table, _slot_index, 2, ^spec, [{:k, 2}, {:k, 1}], 2}} =
                 :ets.select({table, 0, 2, spec, [:x], 1})
      end
    end

    test "gives all that's left with the limit 0" do
      spec = object_spec()

      for type <- @hashed_types do
        table = new_table_with(type, @objects)

        for rest_size <- [0, 1, 5] do
          result = :ets.select({table, 0, 0, spec, [:x, :y], rest_size})

          assert {read, [:x, :y]} = Enum.split(result, 3)
          assert Enum.sort(read) === Enum.sort(@objects)

          assert [_object1, _object2, _object3, :x | :y] =
                   :ets.select({table, 0, 0, spec, [:x | :y], rest_size})
        end

        for rest <- [[], [:x, :y], [:x | :y]] do
          assert :ets.select({table, -1, 0, spec, rest, 5}) === rest
        end

        assert :ets.select({new_table([type]), 0, 0, spec, [], 0}) === []
      end
    end

    test "carries over the table as it was given" do
      name = :hologram_ets_test_hand_made
      :ets.new(name, [:named_table])
      spec = object_spec()

      for table <- [name, :ets.whereis(name)] do
        assert :ets.select({table, -1, 1, spec, [:x, :y], 2}) ===
                 {[:y], {table, -1, 1, spec, [:x], 1}}
      end
    end

    # A walk of over 1,000 objects with an odd seventh element isn't tested, because the BEAM could
    # release a table fixation it never took.
    test "takes a seventh element that is a small integer" do
      spec = object_spec()

      for type <- @hashed_types, term <- [0, 1, 2, -1, @max_small, @min_small] do
        table = new_table_with(type, [{:k, 1}])

        assert :ets.select({table, -1, 1, spec, [:x, :y], 2, term}) ===
                 {[:y], {table, -1, 1, spec, [:x], 1}}

        assert :ets.select({table, 0, 2, spec, [], 0, term}) === {[{:k, 1}], :"$end_of_table"}
        assert :ets.select({table, 0, 0, spec, [], 0, term}) === [{:k, 1}]
      end
    end

    test "raises ArgumentError if an element is wrong" do
      message = build_argument_error_msg(1, "invalid continuation")
      spec = object_spec()

      not_small = [:a, 1.0, [], @max_small + 1, @min_small - 1]

      wrong_elements =
        for(index <- [1, 2, 5, 6], term <- not_small, do: {index, term}) ++
          for(index <- [2, 5], term <- [-1, @min_small], do: {index, term}) ++
          for term <- [:a, 0, {}, "abc"], do: {4, term}

      for type <- @hashed_types do
        continuation = {new_table_with(type, @objects), 0, 1, spec, [], 0, 0}

        for {index, term} <- wrong_elements do
          assert_error ArgumentError,
                       message,
                       {:ets, :select, [put_elem(continuation, index, term)]}
        end
      end
    end

    test "raises ArgumentError if the slot to read is past the last one" do
      message = build_argument_error_msg(1, "invalid continuation")
      spec = object_spec()

      for type <- @hashed_types,
          slot_index <- [1_000_000_000, @max_small],
          {limit, rest, rest_size} <- [{1, [], 0}, {2, [:x], 1}, {0, [], 0}, {0, [:x], 1}] do
        table = new_table_with(type, @objects)

        assert_error ArgumentError,
                     message,
                     {:ets, :select, [{table, slot_index, limit, spec, rest, rest_size}]}
      end
    end

    # A huge size isn't tested, because the BEAM allocates memory for that many results before it
    # looks at them, and that stops the whole VM.
    test "raises ArgumentError if the results it's given end before the split" do
      message = build_argument_error_msg(1, "invalid continuation")
      spec = object_spec()

      for type <- @hashed_types,
          {limit, rest, rest_size} <- [
            {1, [], 2},
            {1, [:x], 3},
            {1, [:x | :y], 3}
          ] do
        table = new_table_with(type, @objects)

        assert_error ArgumentError,
                     message,
                     {:ets, :select, [{table, -1, limit, spec, rest, rest_size}]}
      end
    end

    test "raises ArgumentError if the size is wrong or it's for an ordered set" do
      message = build_argument_error_msg(1, "invalid continuation")
      spec = object_spec()

      for type <- @hashed_types do
        table = new_table_with(type, @objects)

        for continuation <- [
              {table, 0, 1, spec, []},
              {table, 0, 1, spec, [], 0, 0, 0},
              {table, :a, [], 1, spec, [], 0, 0}
            ] do
          assert_error ArgumentError, message, {:ets, :select, [continuation]}
        end
      end
    end
  end

  describe "select/2, select_count/2 and select_reverse/2" do
    # Checks select_count/2 and select_reverse/2 against the result of select/2.
    defp assert_count_and_reverse(type, table, spec, result) do
      reversed = if type == :ordered_set, do: Enum.reverse(result), else: result

      assert :ets.select_count(table, spec) === Enum.count(result, &(&1 == true))
      assert :ets.select_reverse(table, spec) === reversed
    end

    # Checks the count in each type of table.
    defp assert_counted(objects, spec, expected) do
      for type <- @table_types do
        table = new_table_with(type, objects)

        assert :ets.select_count(table, spec) === expected
      end
    end

    # Checks the results in each type of table. They're in key order only in an ordered set.
    defp assert_selected(objects, spec, expected, options \\ []) do
      for type <- @table_types do
        table = new_table_with(type, objects, options)
        result = :ets.select(table, spec)

        if type == :ordered_set do
          assert result === expected
        else
          assert Enum.sort(result) === Enum.sort(expected)
        end

        assert_count_and_reverse(type, table, spec, result)
      end
    end

    test "no results" do
      assert_selected(@objects, [], [])
      assert_selected([], [{:_, [], [:"$_"]}], [])
      assert_selected([], [{{:a, :_}, [], [:"$_"]}], [])
      assert_selected(@objects, [{{:_, 4}, [], [:"$_"]}], [])
      assert_selected(@objects, [{{:a, 4}, [], [:"$_"]}], [])
    end

    test "a head that matches any object" do
      all = [{:a, 1}, {:b, 2}, {:c, 3}]

      assert_selected(@objects, [{:_, [], [:"$_"]}], all)
      assert_selected(@objects, [{:"$1", [], [:"$1"]}], all)
    end

    test "the first clause that matches gives the result" do
      spec = [{{:b, :_}, [], [1]}, {{:_, :"$2"}, [], [:"$2"]}, {:_, [], [:"$_"]}]

      assert_selected(@objects, spec, [1, 1, 3])
    end

    test "a failing guard skips the clause" do
      clause = {{:_, :"$2"}, [{:hd, :"$2"}], [1]}

      assert_selected(@objects, [clause], [])
      assert_selected(@objects, [clause, {{:"$1", :_}, [], [:"$1"]}], [:a, :b, :c])
    end

    test "a failing body gives EXIT" do
      assert_selected(@objects, [{{:_, :"$2"}, [], [{:hd, :"$2"}]}], [:EXIT, :EXIT, :EXIT])
    end

    test "bound keys" do
      assert_selected(@objects, [{{:b, :_}, [], [:"$_"]}], [{:b, 2}])

      spec = [{{:c, :_}, [], [:"$_"]}, {{:a, :_}, [], [:"$_"]}]
      assert_selected(@objects, spec, [{:a, 1}, {:c, 3}])
    end

    test "keypos other than 1" do
      spec = [{{:_, 3}, [], [:"$_"]}, {{:"$1", 1}, [], [:"$_"]}]
      assert_selected(@objects, spec, [{:a, 1}, {:c, 3}], keypos: 2)

      # The head is too small to have a key.
      assert_selected(@objects, [{{:a}, [], [:"$_"]}], [], keypos: 2)
    end

    test "heads that can't match" do
      spec = [{{}, [], [:"$_"]}, {:foo, [], [:"$_"]}]

      assert_selected(@objects, spec, [])
      assert_selected(@objects, [{{:b, :_}, [], [:"$_"]} | spec], [{:b, 2}])
    end

    test "a bound key next to a head with no bound key" do
      spec = [{{:b, :_}, [], [:"$_"]}, {{:_, 1}, [], [:"$_"]}]

      assert_selected(@objects, spec, [{:a, 1}, {:b, 2}])
    end

    test "keys that are containers" do
      map = %{a: 1, b: 1}
      objects = [{[{map}], 1}, {[:a, 1], 1}, {[], 1}, {map, 1}, {{:a, 1}, 1}]

      for {key, expected} <- [
            {{:a, 1}, {{:a, 1}, 1}},
            {{:a, :"$1"}, {{:a, 1}, 1}},
            {{:_, 1}, {{:a, 1}, 1}},
            {%{a: 1}, {map, 1}},
            {[], {[], 1}},
            {[:a, 1], {[:a, 1], 1}},
            {[:a, :"$1"], {[:a, 1], 1}},
            {[:a | :_], {[:a, 1], 1}},
            {[{%{a: 1}}], {[{map}], 1}}
          ] do
        assert_selected(objects, [{{key, :_}, [], [:"$_"]}], [expected])
      end
    end

    test "keys given in part" do
      stored_keys = [
        [:user, 2, 1],
        {{:zone, 1}, 1},
        {:user, 2},
        {:user, 1, 1},
        {:zone, 1},
        [:item, 1],
        {:item, 1},
        {{:user, 1}, 1},
        {:user},
        [:zone, 1],
        {:user, 1},
        {{:item, 1}, 1},
        [:user, 1],
        {:item, 2},
        {{:user, 2}, 2}
      ]

      objects = for key <- stored_keys, do: {key, :a}

      for {keys, expected} <- [
            {[{:user, :_}], [{:user, 1}, {:user, 2}]},
            {[{{:user, :_}, :_}], [{{:user, 1}, 1}, {{:user, 2}, 2}]},
            {[[:user | :_]], [[:user, 1], [:user, 2, 1]]},
            {[[:user, 1 | :_]], [[:user, 1]]},
            {[{:_, 1}],
             [
               {:item, 1},
               {:user, 1},
               {:zone, 1},
               {{:item, 1}, 1},
               {{:user, 1}, 1},
               {{:zone, 1}, 1}
             ]},
            # The keys with :user are between the two groups.
            {[{:zone, :_}, {:item, :_}], [{:item, 1}, {:item, 2}, {:zone, 1}]},
            {[{:user, :_}, {:item, 1}], [{:item, 1}, {:user, 1}, {:user, 2}]},
            {[{:team, :_}], []}
          ] do
        spec = for key <- keys, do: {{key, :_}, [], [:"$_"]}

        assert_selected(objects, spec, for(key <- expected, do: {key, :a}))
      end
    end

    test "a key that is equal but not strictly equal" do
      object = {1.0, :a}
      integer_clause = {{1, :_}, [], [:"$_"]}
      float_clause = {{1.0, :_}, [], [:"$_"]}

      assert_selected([object], [integer_clause], [])
      assert_selected([object], [float_clause, integer_clause], [object])
      assert_selected([object], [integer_clause, float_clause], [object])
    end

    # The BEAM picks the wrong range of keys in an ordered set, and the client does the same.
    test "keys whose range misses objects in an ordered set" do
      pair = {{1, 2}, 2}
      triple = {{1, 2, 3}, 1}

      for {key1, key2, stored_keys, expected, expected_reversed} <- [
            {{1, 2}, {1.0, 1}, [{1.0, 1}], [], [{1.0, 1}]},
            {pair, triple, [pair, triple], [triple], [pair]},
            {{1, 2, :_}, {1.0, 1, :_}, [{1.0, 1, 5}], [], [{1.0, 1, 5}]},
            {{[1 | :_], 3}, {[1 | :"$1"], 2}, [{[1 | :_], 2}], [], [{[1 | :_], 2}]}
          ],
          type <- @table_types do
        table = new_table_with(type, for(key <- stored_keys, do: {key, :a}))
        spec = for key <- [key1, key2], do: {{key, :_}, [], [:"$_"]}
        count_spec = for key <- [key1, key2], do: {{key, :_}, [], [true]}

        for {clauses, count_clauses, ordered_keys} <- [
              {spec, count_spec, expected},
              {Enum.reverse(spec), Enum.reverse(count_spec), expected_reversed}
            ] do
          found_keys = if type == :ordered_set, do: ordered_keys, else: stored_keys
          expected_objects = for key <- found_keys, do: {key, :a}
          result = :ets.select(table, clauses)

          assert Enum.sort(result) === Enum.sort(expected_objects)
          assert_count_and_reverse(type, table, clauses, result)
          assert :ets.select_count(table, count_clauses) === length(found_keys)
        end
      end
    end

    # The key is out of the range, but only past the wildcard that is the tail of a list in one end.
    test "a range with a wildcard as a list tail in one end in an ordered set" do
      lowest = {[0], 1}
      highest = {[2], 1}

      # The last key is the stored one.
      for keys <- [
            [{[1.0 | :_], 3}, highest, {[1 | :_], 1}],
            [{[1.0 | :_], 1}, lowest, {[1 | :_], 3}]
          ] do
        table = new_table_with(:ordered_set, [{List.last(keys), :a}])
        spec = for key <- keys, do: {{key, :_}, [], [:"$_"]}

        assert :ets.select(table, spec) === []
      end
    end

    # Its number wraps to a negative one, so it isn't a variable, but the BEAM scans the table for it.
    test "an atom like a variable as a head turns the range off" do
      object = {{1.0, 1}, :a}

      clauses =
        for head <- [{{1, 2}, :_}, {{1.0, 1}, :_}, :"$2147483648"], do: {head, [], [:"$_"]}

      assert_selected([object], clauses, [object])
    end

    # OTP 28 has no native records.
    if String.to_integer(System.otp_release()) >= 29 do
      # The BEAM renumbers $30 to $0 in the head, but looks for the key with $30.
      test "a native record key whose variables are renumbered" do
        record = &Hologram.NativeRecord.from_parts(:nr, :point, true, x: &1)
        record_clause = {{record.(:"$30"), :"$30"}, [], [true]}
        other_clause = {{1, :_}, [], [true]}

        for type <- @table_types do
          table = new_table_with(type, [{record.(:"$0"), 1}])
          in_range = if type == :ordered_set, do: [true], else: []

          for {spec, expected} <- [
                {[record_clause], []},
                {[record_clause, other_clause], in_range}
              ] do
            result = :ets.select(table, spec)

            assert result == expected
            assert_count_and_reverse(type, table, spec, result)
          end
        end
      end
    end

    test "select_count/2 counts only the objects whose body gives true" do
      assert_counted(@objects, [], 0)
      assert_counted(@objects, [{:_, [], [true]}], 3)
      assert_counted(@objects, [{:_, [], [1]}], 0)
      assert_counted(@objects, [{{:_, :"$2"}, [], [{:>, :"$2", 1}]}], 2)
      assert_counted(@objects, [{{:_, :"$2"}, [], [{:hd, :"$2"}]}], 0)
    end

    test "select_count/2 with bound keys" do
      assert_counted(@objects, [{{:c, :_}, [], [true]}, {{:a, :_}, [], [true]}], 2)
    end

    test "select_count/2 with a repeated object" do
      for {type, expected} <- [bag: 2, duplicate_bag: 3] do
        table = new_table_with(type, [{:a, 1}, {:b, 2}, {:a, 1}])

        assert :ets.select_count(table, [{:_, [], [true]}]) === expected
      end
    end

    test "select_reverse/2 gives reverse key order in an ordered set" do
      table = new_table_with(:ordered_set, @objects)
      bound_spec = for key <- [:c, :a, :b], do: {{key, :_}, [], [:"$_"]}

      for spec <- [[{:_, [], [:"$_"]}], bound_spec] do
        assert :ets.select_reverse(table, spec) === [{:c, 3}, {:b, 2}, {:a, 1}]
      end
    end

    test "raises for a bad match spec, also when the table is empty" do
      deep = Enum.reduce(1..20_000, [], fn _index, list -> [list] end)

      message = build_argument_error_msg(2, "not a valid match specification")

      limit_message =
        "a system limit has been reached due to " <> String.replace(message, "were found ", "")

      for type <- @table_types, objects <- [[], @objects] do
        table = new_table_with(type, objects)

        for spec <- [
              :a,
              :ets.match_spec_compile([{:_, [], [:"$_"]}]),
              [{:_, [], [:"$_"]} | :a],
              [{:_, []}],
              [{:_, [{1}], [1]}],
              [{:_, [], [{1}, deep]}]
            ] do
          assert_error ArgumentError, message, {:ets, :select, [table, spec]}
        end

        for spec <- [
              [{:_, [], [deep]}],
              [{:_, [], [deep, {1}]}],
              [{:_, [deep], [1]}]
            ] do
          assert_error SystemLimitError, limit_message, {:ets, :select, [table, spec]}
        end
      end
    end

    # The match spec is wrong too, but only the table is reported.
    test "raises ArgumentError if the table can't be read" do
      deleted_table = new_table()
      :ets.delete(deleted_table)

      {_pid, private_table} = run_in_process(fn -> new_table([:private]) end)

      for {table, message} <- [
            {private_table,
             "the table identifier refers to an ETS table with insufficient access rights"},
            {@table_name, "the table identifier does not refer to an existing ETS table"},
            {deleted_table, "the table identifier does not refer to an existing ETS table"},
            {make_ref(), "not a valid table identifier"},
            {1, "not an atom or a table identifier"}
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, message),
                     {:ets, :select, [table, :a]}
      end
    end

    test "select_count/2 and select_reverse/2 raise the errors of select/2" do
      deep = Enum.reduce(1..20_000, [], fn _index, list -> [list] end)
      table = new_table_with(:set, @objects)
      spec_message = build_argument_error_msg(2, "not a valid match specification")

      limit_message =
        "a system limit has been reached due to " <>
          String.replace(spec_message, "were found ", "")

      table_message =
        build_argument_error_msg(
          1,
          "the table identifier does not refer to an existing ETS table"
        )

      for fun <- [:select_count, :select_reverse] do
        assert_error ArgumentError, spec_message, {:ets, fun, [table, :a]}

        assert_error SystemLimitError,
                     limit_message,
                     {:ets, fun, [table, [{:_, [], [deep]}]]}

        assert_error ArgumentError, table_message, {:ets, fun, [@table_name, :a]}
      end
    end
  end

  describe "select/3" do
    # Checks a batch and the continuation after it, whose compiled match spec is given as :spec.
    defp assert_batch(result, batch, continuation) do
      assert {^batch, given_continuation} = result

      spec_index = if tuple_size(given_continuation) == 8, do: 4, else: 3

      compiled_spec = elem(given_continuation, spec_index)

      assert :ets.is_compiled_ms(compiled_spec)
      assert put_elem(given_continuation, spec_index, :spec) === continuation
    end

    # A spec that gives the whole object for each of the heads.
    defp spec_for(heads), do: for(head <- heads, do: {head, [], [:"$_"]})

    test "a limit under, equal to and over the number of matches" do
      for type <- @table_types, {head, count} <- [{:_, 3}, {{:_, :"$1"}, 3}] do
        table = new_table_with(type, @objects)
        spec = spec_for([head])

        for limit <- 1..count do
          assert {batch, _continuation} = :ets.select(table, spec, limit)

          assert length(batch) === limit
          assert batch -- @objects === []
        end

        for limit <- [count + 1, 2 ** 59 - 1] do
          assert {batch, :"$end_of_table"} = :ets.select(table, spec, limit)
          assert Enum.sort(batch) === Enum.sort(@objects)
        end
      end
    end

    test "gives the results of the match spec" do
      spec = [{{:b, :_}, [], [:"$_"]}, {{:"$1", :"$2"}, [{:>, :"$2", 1}], [:"$1"]}]

      for type <- @table_types do
        table = new_table_with(type, @objects)

        assert {batch, :"$end_of_table"} = :ets.select(table, spec, 3)
        assert Enum.sort(batch) === [:c, {:b, 2}]
      end
    end

    test "no results" do
      for type <- @table_types do
        table = new_table_with(type, @objects)

        for spec <- [
              [],
              spec_for([{:_, 4}]),
              spec_for([{:a, 4}]),
              spec_for([{:d, :_}]),
              spec_for([{}, :foo])
            ] do
          assert :ets.select(table, spec, 1) === :"$end_of_table"
        end

        empty_table = new_table([type])

        for spec <- [[], spec_for([:_]), spec_for([{:a, :_}])] do
          assert :ets.select(empty_table, spec, 1) === :"$end_of_table"
        end
      end
    end

    test "a bound key" do
      for type <- @table_types, limit <- [1, 2] do
        table = new_table_with(type, @objects)
        result = :ets.select(table, spec_for([{:b, :_}, {}]), limit)

        assert result === {[{:b, 2}], :"$end_of_table"}
      end
    end

    test "an ordered set gives the objects in key order, and where to go on from" do
      table = new_table_with(:ordered_set, @objects)

      for {heads, limit, batch, last_key, last_bound} <- [
            {[:_], 1, [{:a, 1}], :a, []},
            {[:_], 2, [{:a, 1}, {:b, 2}], :b, []},
            # A full batch has a continuation also at the end of the table.
            {[:_], 3, [{:a, 1}, {:b, 2}, {:c, 3}], :c, []},
            {[{:_, 2}], 1, [{:b, 2}], :b, []},
            {[{:b, :_}, {:_, 1}], 1, [{:a, 1}], :a, []},
            {[{:c, :_}, {:a, :_}], 1, [{:a, 1}], :a, :c},
            {[{:c, :_}, {:a, :_}], 2, [{:a, 1}, {:c, 3}], :c, :c},
            # The range ends with a key the BEAM takes for no end.
            {[{:b, :_}, {[], :_}], 1, [{:b, 2}], :b, []}
          ] do
        result = :ets.select(table, spec_for(heads), limit)

        assert_batch(result, batch, {table, last_key, last_bound, limit, :spec, [], 0, 0})
      end
    end

    test "a key given in part in an ordered set" do
      keys = [{:item, 1}, {:user, 1}, {:user, 2}, {:user, 3}, {:zone, 1}]
      table = new_table_with(:ordered_set, for(key <- keys, do: {key, :a}))
      spec = spec_for([{{:user, :_}, :_}])

      assert_batch(
        :ets.select(table, spec, 2),
        [{{:user, 1}, :a}, {{:user, 2}, :a}],
        {table, {:user, 2}, {:user, :_}, 2, :spec, [], 0, 0}
      )

      assert_batch(
        :ets.select(table, spec, 3),
        [{{:user, 1}, :a}, {{:user, 2}, :a}, {{:user, 3}, :a}],
        {table, {:user, 3}, {:user, :_}, 3, :spec, [], 0, 0}
      )

      assert :ets.select(table, spec, 4) ===
               {[{{:user, 1}, :a}, {{:user, 2}, :a}, {{:user, 3}, :a}], :"$end_of_table"}

      assert :ets.select(table, spec_for([{{:team, :_}, :_}]), 1) === :"$end_of_table"
    end

    test "equal integer and float keys in an ordered set" do
      table = new_table_with(:ordered_set, [{1.0, :a}, {2, :b}])

      for {heads, expected} <- [
            {[{1, :_}], :"$end_of_table"},
            {[{1.0, :_}], {[{1.0, :a}], :"$end_of_table"}},
            {[{1, :_}, {1.0, :_}], {[{1.0, :a}], :"$end_of_table"}},
            {[{1.0, :_}, {1, :_}], {[{1.0, :a}], :"$end_of_table"}}
          ] do
        assert :ets.select(table, spec_for(heads), 1) === expected
      end
    end

    # The BEAM picks the wrong range of keys, and the client does the same.
    test "keys whose range is a single key in an ordered set" do
      table = new_table_with(:ordered_set, [{{1, 2}, :a}, {{1.0, 1}, :b}])

      assert :ets.select(table, spec_for([{{1, 2}, :_}, {{1.0, 1}, :_}]), 1) ===
               {[{{1, 2}, :a}], :"$end_of_table"}
    end

    # The key is below the lower end of the range, but only past the wildcard that is their tail.
    test "a stored key with a wildcard as a list tail in an ordered set" do
      key = {[1 | :_], 1}
      table = new_table_with(:ordered_set, [{key, :a}])
      spec = spec_for([{{[1.0 | :_], 3}, :_}, {key, :_}])

      assert :ets.select(table, spec, 1) === :"$end_of_table"
    end

    # OTP 28 has no native records.
    if String.to_integer(System.otp_release()) >= 29 do
      # The BEAM renumbers $30 to $0 in the head, but looks for the key with $30.
      test "a native record key whose variables are renumbered" do
        record = &Hologram.NativeRecord.from_parts(:nr, :point, true, x: &1)
        object = {record.(:"$0"), 1}
        record_head = {record.(:"$30"), :"$30"}

        for type <- @table_types do
          table = new_table_with(type, [object])

          assert :ets.select(table, spec_for([record_head]), 1) === :"$end_of_table"

          result = :ets.select(table, spec_for([record_head, {1, :_}]), 1)

          if type == :ordered_set do
            continuation = {table, record.(:"$0"), record.(:"$30"), 1, :spec, [], 0, 0}
            assert_batch(result, [object], continuation)
          else
            assert result === :"$end_of_table"
          end
        end

        # The range is a single key.
        table = new_table_with(:ordered_set, [{{1, 2}, :a}])
        spec = spec_for([{{1, 2}, :_}, {{1.0, record.(:"$30")}, :"$30"}])

        assert :ets.select(table, spec, 1) === {[{{1, 2}, :a}], :"$end_of_table"}
      end
    end

    test "several objects with one key" do
      objects = for number <- 1..7, do: {:k, number}

      for type <- [:bag, :duplicate_bag], head <- [:_, {:k, :_}] do
        table = new_table_with(type, objects)
        spec = [{head, [], [:"$_"]}]

        for limit <- 1..6 do
          assert {batch, {^table, _slot_index, ^limit, compiled_spec, rest, rest_size}} =
                   :ets.select(table, spec, limit)

          assert {rest, batch} === Enum.split(objects, 7 - limit)
          assert rest_size === 7 - limit
          assert :ets.is_compiled_ms(compiled_spec)
        end

        assert {^objects, _continuation} = :ets.select(table, spec, 7)
        assert :ets.select(table, spec, 8) === {objects, :"$end_of_table"}
      end
    end

    test "the continuation for a bound key with several objects" do
      for type <- [:bag, :duplicate_bag] do
        table = new_table_with(type, [{:k, 1}, {:j, 1}, {:k, 2}, {:k, 3}])
        spec = spec_for([{:k, :_}])

        assert_batch(
          :ets.select(table, spec, 2),
          [{:k, 2}, {:k, 3}],
          {table, -1, 2, :spec, [{:k, 1}], 1}
        )

        assert :ets.select(table, spec, 3) ===
                 {[{:k, 1}, {:k, 2}, {:k, 3}], :"$end_of_table"}
      end
    end

    # Only an ordered set keeps the table as it was given.
    test "a named table in the continuation" do
      name = :hologram_ets_test_select_3
      spec = spec_for([{:_, :_}])

      for type <- @table_types do
        :ets.new(name, [type, :named_table])
        reference = :ets.whereis(name)
        :ets.insert(name, for(number <- 1..2000, do: {number, :a}))

        for table <- [name, reference] do
          assert {[_object], continuation} = :ets.select(table, spec, 1)

          expected = if type == :ordered_set, do: table, else: reference
          assert elem(continuation, 0) === expected
        end

        :ets.delete(name)
      end
    end

    test "raises ArgumentError for a bad limit" do
      spec = spec_for([:_])

      for type <- @table_types,
          {limit, message} <- [
            {0, build_argument_error_msg(3, "out of range")},
            {-1, build_argument_error_msg(3, "out of range")},
            {1.0, build_argument_error_msg(3, "not an integer")},
            {:a, build_argument_error_msg(3, "not an integer")},
            {2 ** 59, "argument error"},
            {2 ** 64, "argument error"}
          ] do
        table = new_table_with(type, @objects)

        assert_error ArgumentError, message, {:ets, :select, [table, spec, limit]}
        assert_error ArgumentError, message, {:ets, :select, [new_table([type]), spec, limit]}
      end
    end

    test "raises for a bad match spec, also when the table is empty" do
      deep = Enum.reduce(1..20_000, [], fn _index, list -> [list] end)
      message = build_argument_error_msg(2, "not a valid match specification")

      for type <- @table_types, objects <- [[], @objects] do
        table = new_table_with(type, objects)

        for spec <- [:a, [{:_, [], [:"$_"]} | :a], [{:_, []}], [{:_, [{1}], [1]}], make_ref()] do
          assert_error ArgumentError, message, {:ets, :select, [table, spec, 1]}
        end

        # The error's message takes a compiled match spec for a valid one.
        compiled_spec =
          [:_]
          |> spec_for()
          |> :ets.match_spec_compile()

        assert_error ArgumentError, "argument error", {:ets, :select, [table, compiled_spec, 1]}

        assert_error SystemLimitError,
                     "a system limit has been reached",
                     {:ets, :select, [table, [{:_, [], [deep]}], 1]}
      end
    end

    test "raises ArgumentError if the table can't be read" do
      deleted_table = new_table()
      :ets.delete(deleted_table)

      {_pid, private_table} = run_in_process(fn -> new_table([:private]) end)

      for {table, message} <- [
            {private_table,
             "the table identifier refers to an ETS table with insufficient access rights"},
            {@table_name, "the table identifier does not refer to an existing ETS table"},
            {deleted_table, "the table identifier does not refer to an existing ETS table"},
            {make_ref(), "not a valid table identifier"},
            {1, "not an atom or a table identifier"}
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, message),
                     {:ets, :select, [table, spec_for([:_]), 1]}
      end
    end

    test "checks the table first, then the limit, then the match spec" do
      deep = Enum.reduce(1..20_000, [], fn _index, list -> [list] end)
      limit_spec = [{:_, [], [deep]}]
      table = new_table()
      table_message = {1, "the table identifier does not refer to an existing ETS table"}
      spec_message = {2, "not a valid match specification"}
      limit_message = {3, "out of range"}

      # The message has all of the bad arguments, but only a table that was checked is in it.
      for {args, messages} <- [
            {[@table_name, :a, 0], [table_message, spec_message, limit_message]},
            {[table, :a, 0], [spec_message, limit_message]},
            # The error's message takes an empty match spec for a bad one.
            {[table, [], 0], [spec_message, limit_message]}
          ] do
        assert_error ArgumentError,
                     build_multi_argument_error_msg(messages),
                     {:ets, :select, args}
      end

      # The match spec alone would raise a SystemLimitError.
      for args <- [[@table_name, limit_spec, 1], [table, limit_spec, 0]] do
        assert_error ArgumentError, "argument error", {:ets, :select, args}
      end
    end
  end

  describe "select_replace/2" do
    @replace_table_types @table_types -- [:bag]

    # Checks the number of replaced objects and what's in each type of table after it.
    defp assert_replaced(objects, spec, count, expected, options \\ []) do
      for type <- @replace_table_types do
        table = new_table_with(type, objects, options)

        assert :ets.select_replace(table, spec) === count
        assert_left(table, expected)
      end
    end

    test "replaces nothing" do
      key_kept = [{{:"$1", 4}, [], [{{:"$1", 5}}]}]

      assert_replaced([], key_kept, 0, [])
      assert_replaced(@objects, [], 0, @objects)
      assert_replaced(@objects, key_kept, 0, @objects)
      assert_replaced(@objects, [{{:a, 4}, [], [{{:a, 5}}]}], 0, @objects)
      assert_replaced(@objects, [{{}, [], [:"$_"]}], 0, @objects)
    end

    test "replaces all objects" do
      spec = [{{:"$1", :"$2"}, [], [{{:"$1", {:+, :"$2", 10}}}]}]

      assert_replaced(@objects, spec, 3, [{:a, 11}, {:b, 12}, {:c, 13}])
    end

    test "counts an object replaced with an equal one" do
      assert_replaced(@objects, [{:_, [], [:"$_"]}], 3, @objects)
    end

    test "a guard" do
      spec = [{{:"$1", :"$2"}, [{:<, :"$2", 3}], [{{:"$1", 5}}]}]

      assert_replaced(@objects, spec, 2, [{:a, 5}, {:b, 5}, {:c, 3}])
    end

    test "the first clause that matches decides" do
      spec = [{{:b, :_}, [], [{{:b, 5}}]}, {{:"$1", :_}, [], [{{:"$1", 6}}]}]

      assert_replaced(@objects, spec, 3, [{:a, 6}, {:b, 5}, {:c, 6}])
    end

    test "bound keys" do
      spec = [{{:c, :_}, [], [{{:c, 5}}]}, {{:a, :_}, [], [{{:a, 6}}]}]

      assert_replaced(@objects, spec, 2, [{:a, 6}, {:b, 2}, {:c, 5}])
    end

    test "a failing call in the body gives EXIT" do
      spec = [{{:"$1", :"$2"}, [], [{{:"$1", {:hd, :"$2"}}}]}]

      assert_replaced(@objects, spec, 3, [{:a, :EXIT}, {:b, :EXIT}, {:c, :EXIT}])
    end

    test "an object of another size" do
      assert_replaced(@objects, [{{:"$1", :_}, [], [{{:"$1"}}]}], 3, [{:a}, {:b}, {:c}])

      spec = [{{:"$1", :"$2"}, [], [{{:"$1", :"$2", :"$2"}}]}]
      assert_replaced(@objects, spec, 3, [{:a, 1, 1}, {:b, 2, 2}, {:c, 3, 3}])
    end

    test "replaced objects of a duplicate bag stay in their places" do
      table = new_table_with(:duplicate_bag, [{1, :a}, {2, :a}, {1, :b}, {1, :a}])

      assert :ets.select_replace(table, [{{:"$1", :a}, [], [{{:"$1", :z}}]}]) == 3
      assert :ets.lookup(table, 1) == [{1, :z}, {1, :b}, {1, :z}]
      assert :ets.lookup(table, 2) == [{2, :z}]
      assert :ets.info(table, :size) == 4
    end

    test "objects of a duplicate bag can become equal" do
      table = new_table_with(:duplicate_bag, [{1, :a}, {1, :b}])

      assert :ets.select_replace(table, [{{:"$1", :_}, [], [{{:"$1", :z}}]}]) == 2
      assert :ets.lookup(table, 1) == [{1, :z}, {1, :z}]
    end

    test "integer and float keys keep their types" do
      spec = [{{:"$1", :_}, [], [{{:"$1", :z}}]}]

      ordered_table = new_table_with(:ordered_set, [{1, :a}, {2.0, :b}])
      assert :ets.select_replace(ordered_table, spec) == 2
      assert :ets.select(ordered_table, [{:_, [], [:"$_"]}]) === [{1, :z}, {2.0, :z}]

      # The head's key is only == to the stored one.
      assert :ets.select_replace(ordered_table, [{{2, :_}, [], [{{2, :y}}]}]) == 0
      assert :ets.lookup(ordered_table, 2) === [{2.0, :z}]

      table = new_table_with(:set, [{1, :a}, {1.0, :b}])
      assert :ets.select_replace(table, [{{1.0, :_}, [], [{{1.0, :z}}]}]) == 1
      assert :ets.lookup(table, 1) === [{1, :a}]
      assert :ets.lookup(table, 1.0) === [{1.0, :z}]
    end

    test "a walk of a fixed table goes on from a replaced key" do
      for type <- @replace_table_types do
        table = new_table_with(type, @objects)
        :ets.safe_fixtable(table, true)
        key = :ets.first(table)
        next_key = :ets.next(table, key)

        assert :ets.select_replace(table, [{{key, :_}, [], [{{key, 5}}]}]) == 1
        assert :ets.info(table, :size) == 3
        assert :ets.lookup(table, key) == [{key, 5}]
        assert :ets.next(table, key) == next_key
      end
    end

    test "public table of another process" do
      {_pid, table} = run_in_process(fn -> new_table([:public]) end)
      :ets.insert(table, {:a, 1})

      assert :ets.select_replace(table, [{{:a, :_}, [], [{{:a, 5}}]}]) == 1
      assert :ets.lookup(table, :a) == [{:a, 5}]
    end

    test "accepts a body that surely keeps the key" do
      for {keypos, object, head, body, expected} <- [
            # The object as it is
            {1, {:a, 1}, :_, :"$_", {:a, 1}},
            {1, {:a, 1}, :"$1", :"$_", {:a, 1}},
            {1, {:a, 1}, {:_, 1}, :"$_", {:a, 1}},
            # Plain keys
            {1, {:a, 1}, {:"$1", :_}, {{:"$1", 5}}, {:a, 5}},
            {1, {:a, 1}, {:a, :_}, {{:a, 5}}, {:a, 5}},
            {1, {1.0, 1}, {1.0, :_}, {{1.0, 5}}, {1.0, 5}},
            {1, {"a", 1}, {"a", :_}, {{"a", 5}}, {"a", 5}},
            {1, {[], 1}, {[], :_}, {{[], 5}}, {[], 5}},
            {1, {:"$01", 1}, {:"$01", :_}, {:const, {:"$01", 5}}, {:"$01", 5}},
            {2, {1, :a}, {:_, :"$2"}, {{5, :"$2"}}, {5, :a}},
            # Tuple keys
            {1, {{:a, :b}, 1}, {{:"$1", :b}, :_}, {{{{:"$1", :b}}, 5}}, {{:a, :b}, 5}},
            {1, {{}, 1}, {{}, :_}, {{{{}}, 5}}, {{}, 5}},
            # List keys
            {1, {[1, 2], 1}, {[1, :"$1"], :_}, {{[1, :"$1"], 5}}, {[1, 2], 5}},
            {1, {[1, 2], 1}, {[1 | :"$1"], :_}, {{[1 | :"$1"], 5}}, {[1, 2], 5}},
            {1, {[1, 2], 1}, {[1, 2], :_}, {{[1 | {:const, [2]}], 5}}, {[1, 2], 5}},
            # Constants
            {1, {:a, 1}, {:a, :_}, {:const, {:a, {5}}}, {:a, {5}}},
            {1, {{:a, [{1}]}, 1}, {{:a, [{1}]}, :_}, {:const, {{:a, [{1}]}, 5}},
             {{:a, [{1}]}, 5}},
            {1, {{:a, 1}, 1}, {{:a, 1}, :_}, {{{:const, {:a, 1}}, 5}}, {{:a, 1}, 5}},
            # Only a part of the key is a constant
            {1, {{:a, {1}, :b}, 1}, {{:"$1", {1}, :"$2"}, :_},
             {{{{:"$1", {:const, {1}}, :"$2"}}, 5}}, {{:a, {1}, :b}, 5}},
            # The key read from the object
            {1, {:a, 1}, {:_, :_}, {{{:element, 1, :"$_"}, 5}}, {:a, 5}},
            {2, {1, :a}, {:_, :_}, {{5, {:element, 2, :"$_"}}}, {5, :a}}
          ] do
        assert_replaced([object], [{head, [], [body]}], 1, [expected], keypos: keypos)
      end
    end

    test "raises ArgumentError for a body that may change the key and replaces nothing" do
      message = build_argument_error_msg(2, "not a valid match specification")
      good_clause = {:_, [], [:"$_"]}

      clauses = [
        # The head has no key
        {:_, [], [{{:a, 5}}]},
        {:"$1", [], [{{:a, 5}}]},
        {{}, [], [{{:a, 5}}]},
        # Other keys
        {{1, :_}, [], [{{1.0, 5}}]},
        {{1.0, :_}, [], [{{1, 5}}]},
        {{:a, :_}, [], [{{:b, 5}}]},
        {{:"$1", :"$2"}, [], [{{:"$2", 5}}]},
        {{:"$1", :_}, [], [{{:a, 5}}]},
        # Atoms that aren't the matched term in a body
        {{:_, :_}, [], [{{:_, 5}}]},
        {{:"$_", :_}, [], [{{:"$_", 5}}]},
        {{:"$$", :_}, [], [{{:"$$", 5}}]},
        {{:"$1", :_}, [], [{:const, {:"$1", 5}}]},
        {{:"$1", :_}, [], [{{{:const, :"$1"}, 5}}]},
        {{[1 | :"$1"], :_}, [], [{:const, {[1 | :"$1"], 5}}]},
        # A map can match one with more pairs
        {{%{}, :_}, [], [{{%{}, 5}}]},
        {{%{a: 1}, :_}, [], [{{%{a: 1}, 5}}]},
        {{%{a: 1}, :_}, [], [{:const, {%{a: 1}, 5}}]},
        # Tuple keys
        {{{:a, 1}, :_}, [], [{{{:a, 1}, 5}}]},
        {{{:a, 1}, :_}, [], [{{{{:a}}, 5}}]},
        {{{:a, 1}, :_}, [], [{{{{1, :a}}, 5}}]},
        {{{}, :_}, [], [{{{}, 5}}]},
        {{{:a}, :_}, [], [{{{:a}, 5}}]},
        {{:a, :_}, [], [{{{{:a}}, 5}}]},
        {{{:"$1", :"$2"}, :_}, [], [{{{{{:const, 1}, :"$2"}}, 5}}]},
        # List keys
        {{[1, 2], :_}, [], [{{[1], 5}}]},
        {{[1], :_}, [], [{{[1, 2], 5}}]},
        {{[1, 2], :_}, [], [{{[1, 3], 5}}]},
        {{[1 | :"$1"], :_}, [], [{{[1, :"$1"], 5}}]},
        {{[], :_}, [], [{{[1], 5}}]},
        {{:"$1", :_}, [], [{{[:"$1"], 5}}]},
        # Calls
        {{:a, :_}, [], [{{{:hd, [:a]}, 5}}]},
        {{:"$1", :_}, [], [{{{:element, 2, :"$_"}, 5}}]},
        {{:"$1", :_}, [], [{{{:element, 1, :"$1"}, 5}}]},
        {{:"$1", :_}, [], [{{{:element, 1.0, :"$_"}, 5}}]},
        {{:"$1", :_}, [], [{:const, {{:element, 1, :"$_"}, 5}}]},
        # No tuple with a key
        {{:"$1", :_}, [], [true]},
        {{:"$1", :_}, [], [:"$1"]},
        {{:"$1", :_}, [], [[:"$1", 5]]},
        {{:"$1", :_}, [], [{}]},
        {{:"$1", :_}, [], [{:"$1"}]},
        {{:"$1", :_}, [], [{{}}]},
        {{:"$1", :_}, [], [{:const, {}}]},
        {{:"$1", :_}, [], [{:const, :a}]},
        {{:"$1", :_}, [], [{:"$1", 5}]},
        # Wrong bodies and clauses
        {{:"$1", :_}, [], []},
        {{:"$1", :_}, [], :"$_"},
        {{:"$1", :_}, [], [:"$_", :"$_"]},
        {{:"$1", :_}, [], [:"$_" | :a]},
        {:_, [:"$_"]},
        :a
      ]

      specs = Enum.flat_map(clauses, &[[&1], [good_clause, &1]])

      for type <- @replace_table_types,
          spec <- [:a, [good_clause | :a], {:_, [], [:"$_"]} | specs] do
        table = new_table_with(type, @objects)

        assert_error ArgumentError, message, {:ets, :select_replace, [table, spec]}
        assert_left(table, @objects)
      end

      # The key is at keypos in both tuples.
      table = new_table_with(:set, @objects, keypos: 2)

      for body <- [{{:"$1", 5}}, {{:"$2"}}, {{5, {:element, 1, :"$_"}}}] do
        assert_error ArgumentError,
                     message,
                     {:ets, :select_replace, [table, [{{:"$1", :"$2"}, [], [body]}]]}
      end

      assert_left(table, @objects)
    end

    test "checks the key before the rest of the match spec" do
      deep = Enum.reduce(1..100_000, [], fn _index, list -> [list] end)
      message = build_argument_error_msg(2, "not a valid match specification")

      limit_message =
        "a system limit has been reached due to " <> String.replace(message, "were found ", "")

      for type <- @replace_table_types do
        table = new_table_with(type, @objects)

        # A bad guard
        assert_error ArgumentError,
                     message,
                     {:ets, :select_replace, [table, [{:_, [{1}], [:"$_"]}]]}

        assert_error ArgumentError,
                     message,
                     {:ets, :select_replace, [table, [{{:"$1", :_}, [], [{{:a, deep}}]}]]}

        for clause <- [
              {{:"$1", :_}, [], [{{:"$1", deep}}]},
              {{deep, :_}, [], [{{deep, 5}}]}
            ] do
          assert_error SystemLimitError, limit_message, {:ets, :select_replace, [table, [clause]]}
        end

        assert_left(table, @objects)
      end
    end

    test "raises ArgumentError for a bag, whatever the match spec is" do
      message =
        build_argument_error_msg(
          1,
          "the table identifier refers to an ETS table of a type not supported by this operation"
        )

      table = new_table_with(:bag, @objects)

      for spec <- [[], :a, [{:_, [], [:"$_"]}]] do
        assert_error ArgumentError, message, {:ets, :select_replace, [table, spec]}
      end

      assert_left(table, @objects)
    end

    # The match spec is wrong too, but only the table is reported.
    test "raises ArgumentError if the table can't be written" do
      deleted_table = new_table()
      :ets.delete(deleted_table)

      inaccessible_cases =
        for protection <- [:private, :protected] do
          {_pid, table} = run_in_process(fn -> new_table([protection]) end)

          {table, "the table identifier refers to an ETS table with insufficient access rights"}
        end

      other_cases = [
        {@table_name, "the table identifier does not refer to an existing ETS table"},
        {deleted_table, "the table identifier does not refer to an existing ETS table"},
        {make_ref(), "not a valid table identifier"},
        {1, "not an atom or a table identifier"}
      ]

      for {table, message} <- inaccessible_cases ++ other_cases do
        assert_error ArgumentError,
                     build_argument_error_msg(1, message),
                     {:ets, :select_replace, [table, :a]}
      end
    end
  end

  describe "select_reverse/1 and select_reverse/3" do
    # The client-only tests have no counterpart here:
    # "reads an ordered set only as far as it needs to"
    # "is in the trace once, above its caller"

    test "goes through an ordered set from the last key to the first" do
      table = new_table_with(:ordered_set, [{3}, {1}, {7}, {5}, {2}, {6}, {4}])

      for {limit, expected} <- [
            {1, [[7], [6], [5], [4], [3], [2], [1]]},
            {2, [[7, 6], [5, 4], [3, 2], [1]]},
            {3, [[7, 6, 5], [4, 3, 2], [1]]},
            {7, [[7, 6, 5, 4, 3, 2, 1]]},
            {8, [[7, 6, 5, 4, 3, 2, 1]]}
          ] do
        result = :ets.select_reverse(table, [{{:"$1"}, [], [:"$1"]}], limit)

        assert batches_with(:select_reverse, result) === expected
      end
    end

    test "goes through a large ordered set" do
      table = new_table_with(:ordered_set, for(number <- 1..3000, do: {number, rem(number, 3)}))
      first_result = :ets.select_reverse(table, [{{:"$1", 0}, [], [:"$1"]}], 700)
      result = batches_with(:select_reverse, first_result)

      assert Enum.map(result, &length/1) === [700, 300]
      assert Enum.concat(result) === Enum.to_list(3000..3//-3)
    end

    test "the continuations of an ordered set" do
      table = new_table_with(:ordered_set, @objects)

      for {heads, batch1, last_key1, batch2, last_key2, last_bound} <- [
            {[:_], [{:c, 3}], :c, [{:b, 2}], :b, []},
            {[{:c, :_}, {:a, :_}], [{:c, 3}], :c, [{:a, 1}], :a, :a}
          ] do
        {_batch, continuation1} = result1 = :ets.select_reverse(table, spec_for(heads), 1)
        result2 = :ets.select_reverse(continuation1)

        assert_batch(result1, batch1, {table, last_key1, last_bound, 1, :spec, [], 1, 0})
        assert_batch(result2, batch2, {table, last_key2, last_bound, 1, :spec, [], 1, 0})
      end
    end

    test "a key given in part in an ordered set" do
      keys = [{:item, 1}, {:user, 1}, {:user, 2}, {:user, 3}, {:user, 4}, {:user, 5}, {:zone, 1}]
      table = new_table_with(:ordered_set, for(key <- keys, do: {key, :a}))

      for {limit, expected} <- [
            {1, [[5], [4], [3], [2], [1]]},
            {2, [[5, 4], [3, 2], [1]]},
            {5, [[5, 4, 3, 2, 1]]}
          ] do
        result = :ets.select_reverse(table, [{{{:user, :"$1"}, :_}, [], [:"$1"]}], limit)

        assert batches_with(:select_reverse, result) === expected
      end

      assert_batch(
        :ets.select_reverse(table, spec_for([{{:user, :_}, :_}]), 2),
        [{{:user, 5}, :a}, {{:user, 4}, :a}],
        {table, {:user, 4}, {:user, :_}, 2, :spec, [], 1, 0}
      )
    end

    # The key is above the upper end of the range, but only past the wildcard that is their tail.
    test "a stored key with a wildcard as a list tail in an ordered set" do
      key = {[1 | :_], 3}
      table = new_table_with(:ordered_set, [{key, :a}])
      spec = spec_for([{{[1.0 | :_], 1}, :_}, {key, :_}])

      assert :ets.select_reverse(table, spec, 1) === :"$end_of_table"
    end

    test "a bound key" do
      for type <- @table_types do
        table = new_table_with(type, @objects)

        assert :ets.select_reverse(table, spec_for([{:b, :_}]), 1) ===
                 {[{:b, 2}], :"$end_of_table"}
      end
    end

    test "no results" do
      for type <- @table_types do
        table = new_table_with(type, @objects)

        for spec <- [[], spec_for([{:_, 4}]), spec_for([{}])] do
          assert :ets.select_reverse(table, spec, 1) === :"$end_of_table"
        end

        empty_table = new_table([type])
        assert :ets.select_reverse(empty_table, spec_for([:_]), 1) === :"$end_of_table"
      end
    end

    test "an ordered set that changes between the calls" do
      table = new_table_with(:ordered_set, [{2}, {4}, {6}, {8}, {10}])

      assert {[10, 8], continuation1} =
               :ets.select_reverse(table, [{{:"$1"}, [], [:"$1"]}], 2)

      # The last key and the next one go, and there are new keys on both sides of the last one.
      :ets.delete(table, 8)
      :ets.delete(table, 6)
      :ets.insert(table, [{5}, {7}, {9}])

      assert {[7, 5], continuation2} = :ets.select_reverse(continuation1)
      assert {[4, 2], _continuation} = :ets.select_reverse(continuation2)
    end

    test "the direction comes from the continuation" do
      table = new_table_with(:ordered_set, [{1}, {2}, {3}, {4}])
      spec = [{{:"$1"}, [], [:"$1"]}]

      {_batch, forward} = :ets.select(table, spec, 2)
      {_batch, backward} = :ets.select_reverse(table, spec, 2)

      for fun <- [:match, :match_object, :select, :select_reverse] do
        assert {[3, 4], _continuation} = apply(:ets, fun, [forward])
        assert {[2, 1], _continuation} = apply(:ets, fun, [backward])
      end
    end

    test "gives the same as select/3 in the other types" do
      objects = for number <- 1..5, object <- [{:k, number}, {number, :a}], do: object

      for type <- [:bag, :duplicate_bag, :set], head <- [:_, {:k, :_}], limit <- [1, 2, 3, 20] do
        table = new_table_with(type, objects)
        spec = spec_for([head])

        assert_same_batches(
          :ets.select_reverse(table, spec, limit),
          :ets.select(table, spec, limit)
        )
      end
    end

    # Checks that the results are the same but for the compiled match spec, and so are the ones after
    # them.
    defp assert_same_batches({_batch, continuation1} = result, {batch, continuation2})
         when is_tuple(continuation2) do
      assert_batch(result, batch, put_elem(continuation2, 3, :spec))
      assert_same_batches(:ets.select_reverse(continuation1), :ets.select(continuation2))
    end

    defp assert_same_batches(result, expected), do: assert(result === expected)

    test "the end of the table" do
      assert :ets.select_reverse(:"$end_of_table") === :"$end_of_table"
    end

    test "raises ArgumentError if the table can't be read" do
      assert_error ArgumentError,
                   build_argument_error_msg(
                     1,
                     "the table identifier does not refer to an existing ETS table"
                   ),
                   {:ets, :select_reverse, [@table_name, spec_for([:_]), 1]}
    end

    test "raises ArgumentError for a bad limit" do
      for type <- @table_types do
        assert_error ArgumentError,
                     build_argument_error_msg(3, "out of range"),
                     {:ets, :select_reverse, [new_table_with(type, @objects), spec_for([:_]), 0]}
      end
    end

    test "raises ArgumentError for a bad match spec" do
      for type <- @table_types do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "not a valid match specification"),
                     {:ets, :select_reverse, [new_table_with(type, @objects), :a, 1]}
      end
    end

    test "raises ArgumentError for a term that isn't a continuation" do
      for term <- [:a, {new_table()}] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid continuation"),
                     {:ets, :select_reverse, [term]}
      end
    end
  end

  describe "setopts/2" do
    # :ets.info/2 doesn't give the heir's data, so the messages below show it.
    test "heir with data, without data and none" do
      {pid, _result} = run_in_process(fn -> nil end)
      table = new_table()

      assert :ets.setopts(table, {:heir, pid, {1}}) == true
      assert :ets.info(table, :heir) == pid

      assert :ets.setopts(table, {:heir, pid}) == true
      assert :ets.info(table, :heir) == pid

      assert :ets.setopts(table, {:heir, :none}) == true
      assert :ets.info(table, :heir) == :none
    end

    test "heir that isn't alive replaces the old one with none" do
      {pid, _result} = run_in_process(fn -> nil end)
      end_process(pid)

      for option <- [{:heir, pid}, {:heir, pid, 1}] do
        table = new_table([{:heir, self()}])

        assert :ets.setopts(table, option) == true
        assert :ets.info(table, :heir) == :none
      end
    end

    test "the heir gets the table when the owner ends, and a message when there's data" do
      test_pid = self()

      for {options, message_sent?} <- [
            {[{:heir, test_pid, :a}], true},
            {[{:heir, test_pid}], false},
            # The old data goes too.
            {[{:heir, test_pid, :a}, {:heir, test_pid}], false}
          ] do
        {pid, table} =
          run_in_process(fn ->
            table = new_table()
            Enum.each(options, &:ets.setopts(table, &1))

            table
          end)

        end_process(pid)

        if message_sent? do
          assert_receive {:"ETS-TRANSFER", ^table, ^pid, :a}
        else
          refute_received {:"ETS-TRANSFER", _table, _pid, _data}
        end

        assert :ets.info(table, :owner) == test_pid
        assert :ets.insert(table, {:a}) == true
      end
    end

    test "protection" do
      table = new_table()

      for protection <- [:private, :public, :protected] do
        assert :ets.setopts(table, {:protection, protection}) == true
        assert :ets.info(table, :protection) == protection
      end
    end

    test "protection changes what another process may do" do
      table = new_table([:private])

      access_message =
        build_argument_error_msg(
          1,
          "the table identifier refers to an ETS table with insufficient access rights"
        )

      :ets.setopts(table, {:protection, :public})
      assert {_pid, true} = run_in_process(fn -> :ets.insert(table, {:a}) end)

      :ets.setopts(table, {:protection, :protected})
      assert {_pid, [{:a}]} = run_in_process(fn -> :ets.lookup(table, :a) end)

      run_in_process(fn ->
        assert_error ArgumentError, access_message, {:ets, :insert, [table, {:a}]}
      end)

      :ets.setopts(table, {:protection, :private})

      run_in_process(fn ->
        assert_error ArgumentError, access_message, {:ets, :lookup, [table, :a]}
      end)
    end

    test "protection doesn't change the tuning settings" do
      table_1 = new_table([{:read_concurrency, true}])
      table_2 = new_table([{:read_concurrency, true}, :private])

      :ets.setopts(table_1, {:protection, :private})
      :ets.setopts(table_2, {:protection, :public})

      assert :ets.info(table_1, :read_concurrency) == true
      assert :ets.info(table_2, :read_concurrency) == false
    end

    test "list of options" do
      for options <- [
            [{:heir, self()}, {:protection, :private}],
            [{:protection, :private}, {:heir, self(), 1}]
          ] do
        table = new_table()

        assert :ets.setopts(table, options) == true
        assert :ets.info(table, :heir) == self()
        assert :ets.info(table, :protection) == :private
      end
    end

    test "an option that isn't given stays as it was" do
      table = new_table([{:heir, self()}, :public])

      assert :ets.setopts(table, []) == true
      assert :ets.info(table, :heir) == self()
      assert :ets.info(table, :protection) == :public

      :ets.setopts(table, {:protection, :private})
      assert :ets.info(table, :heir) == self()

      :ets.setopts(table, {:heir, :none})
      assert :ets.info(table, :protection) == :private
    end

    test "named table" do
      new_table([:named_table])

      assert :ets.setopts(@table_name, {:protection, :public}) == true
      assert :ets.info(@table_name, :protection) == :public
    end

    test "raises ArgumentError if an option is invalid" do
      reference = make_ref()
      table = new_table()

      for option <- [
            {},
            {:heir},
            {:protection},
            {1, 2},
            {:abc, true},
            {:keypos, 1},
            {:heir, :abc},
            {:heir, reference},
            {:heir, remote_pid()},
            {:heir, :none, 1},
            {:heir, reference, 1},
            {:heir, remote_pid(), 1},
            {:heir, self(), 1, 2},
            {:protection, :abc},
            {:protection, "public"},
            {:protection, :public, 1}
          ] do
        assert_invalid_options(table, option)
        assert_invalid_options(table, [option])
      end

      for option <- [:public, 1, []] do
        assert_invalid_options(table, [option])
      end
    end

    test "raises ArgumentError if the options aren't a tuple or a proper list" do
      table = new_table()

      for options <- [:public, 1, [{:heir, :none} | {:protection, :public}]] do
        assert_invalid_options(table, options)
      end
    end

    test "raises ArgumentError if an option is repeated" do
      table = new_table()

      for options <- [
            [{:heir, :none}, {:heir, :none}],
            [{:heir, :none}, {:heir, self()}],
            [{:heir, self()}, {:heir, :none}],
            [{:protection, :public}, {:protection, :public}],
            [{:protection, :public}, {:protection, :private}]
          ] do
        assert_invalid_options(table, options)
      end
    end

    test "changes nothing when an option is invalid" do
      table = new_table()
      assert_invalid_options(table, [{:heir, self()}, {:protection, :public}, :abc])

      assert :ets.info(table, :heir) == :none
      assert :ets.info(table, :protection) == :protected
    end

    test "raises ArgumentError if the public table is another process's" do
      {_pid, table} = run_in_process(fn -> new_table([:public]) end)

      for options <- [{:heir, self()}, {:protection, :private}, []] do
        assert_invalid_options(table, options)
      end

      assert :ets.info(table, :heir) == :none
      assert :ets.info(table, :protection) == :public
    end

    # The options are invalid too, but only the table is reported.
    test "raises ArgumentError if the table can't be written to" do
      deleted_table = new_table()
      :ets.delete(deleted_table)

      {_pid, private_table} = run_in_process(fn -> new_table([:private]) end)
      {_pid, protected_table} = run_in_process(fn -> new_table() end)

      access_message =
        "the table identifier refers to an ETS table with insufficient access rights"

      id_message = "the table identifier does not refer to an existing ETS table"

      for {table, message} <- [
            {private_table, access_message},
            {protected_table, access_message},
            {@table_name, id_message},
            {deleted_table, id_message},
            {make_ref(), "not a valid table identifier"},
            {1, "not an atom or a table identifier"}
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, message),
                     {:ets, :setopts, [table, :abc]}
      end
    end
  end

  describe "slot/2" do
    test "the slots until the end of the table have every object once" do
      for type <- @table_types, count <- [1, 100, 1_000] do
        table = new_table([type])
        objects = Enum.map(0..(count - 1), &{&1, :a})
        :ets.insert(table, objects)

        slots = all_slots(table)

        if type == :ordered_set do
          assert slots == Enum.map(objects, &[&1])
        else
          sorted_objects =
            slots
            |> Enum.concat()
            |> Enum.sort()

          assert sorted_objects == objects
        end
      end
    end

    test "several objects with a key" do
      objects = [{:a, 3}, {:a, 1}, {:a, 2}]

      for type <- [:bag, :duplicate_bag] do
        table = new_table([type])
        :ets.insert(table, objects)

        slots = all_slots(table)

        assert Enum.concat(slots) == objects
      end
    end

    test "empty table" do
      for type <- @table_types do
        slots =
          [type]
          |> new_table()
          |> all_slots()

        assert slots == List.duplicate([], if(type == :ordered_set, do: 0, else: 256))
      end
    end

    test "table of another process that isn't private" do
      for protection <- [:protected, :public] do
        {_pid, table} = run_in_process(fn -> new_table([:ordered_set, protection]) end)

        assert :ets.slot(table, 0) == :"$end_of_table"
      end
    end

    test "raises ArgumentError if there's no such slot" do
      for type <- @table_types do
        table = new_table([type])
        :ets.insert(table, {:a})

        slot_count =
          table
          |> all_slots()
          |> length()

        for index <- [slot_count + 1, -1, 2 ** 70, 0.0, :a] do
          assert_error ArgumentError,
                       build_argument_error_msg(2, "out of range"),
                       {:ets, :slot, [table, index]}
        end
      end
    end

    # The slot is out of range too, but only the table is reported.
    test "raises ArgumentError if the table can't be read" do
      deleted_table = new_table()
      :ets.delete(deleted_table)

      {_pid, private_table} = run_in_process(fn -> new_table([:private]) end)

      for {table, message} <- [
            {private_table,
             "the table identifier refers to an ETS table with insufficient access rights"},
            {@table_name, "the table identifier does not refer to an existing ETS table"},
            {deleted_table, "the table identifier does not refer to an existing ETS table"},
            {make_ref(), "not a valid table identifier"},
            {1, "not an atom or a table identifier"}
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, message),
                     {:ets, :slot, [table, -1]}
      end
    end
  end

  describe "take/2" do
    test "returns the objects with the key and deletes them and no others" do
      for type <- @table_types do
        table = new_table([type])
        objects = [{:a, 3}, {:a, 1}, {:a, 2}]
        :ets.insert(table, [{:b, 1} | objects])

        expected = if type in [:bag, :duplicate_bag], do: objects, else: [{:a, 2}]

        assert :ets.take(table, :a) == expected
        assert :ets.lookup(table, :a) == []
        assert :ets.lookup(table, :b) == [{:b, 1}]
      end
    end

    test "missing key" do
      for type <- @table_types do
        table = new_table([type])
        assert :ets.take(table, :a) == []

        :ets.insert(table, {:b})
        assert :ets.take(table, :a) == []
        assert :ets.lookup(table, :b) == [{:b}]
      end
    end

    test "keys that are equal but not strictly equal" do
      for type <- @table_types do
        table = new_table([type])
        :ets.insert(table, {1, :a})

        {taken, left} = if type == :ordered_set, do: {[{1, :a}], []}, else: {[], [{1, :a}]}

        assert :ets.take(table, 1.0) === taken
        assert :ets.lookup(table, 1) === left
      end
    end

    test "a walk of a fixed table goes on from a taken key" do
      for type <- @table_types do
        table = new_table([type])
        :ets.insert(table, [{:a}, {:b}])
        :ets.safe_fixtable(table, true)

        key_1 = :ets.first(table)
        key_2 = :ets.next(table, key_1)

        assert :ets.take(table, key_1) == [{key_1}]
        assert :ets.next(table, key_1) == key_2
      end
    end

    test "public table of another process" do
      {_pid, table} =
        run_in_process(fn ->
          new_table_id = new_table([:public])
          :ets.insert(new_table_id, {:a})

          new_table_id
        end)

      assert :ets.take(table, :a) == [{:a}]
      assert :ets.lookup(table, :a) == []
    end

    test "raises ArgumentError if the table can't be written" do
      deleted_table = new_table()
      :ets.delete(deleted_table)

      inaccessible_cases =
        for protection <- [:private, :protected] do
          {_pid, table} = run_in_process(fn -> new_table([protection]) end)

          {table, "the table identifier refers to an ETS table with insufficient access rights"}
        end

      other_cases = [
        {@table_name, "the table identifier does not refer to an existing ETS table"},
        {deleted_table, "the table identifier does not refer to an existing ETS table"},
        {make_ref(), "not a valid table identifier"},
        {1, "not an atom or a table identifier"}
      ]

      for {table, message} <- inaccessible_cases ++ other_cases do
        assert_error ArgumentError,
                     build_argument_error_msg(1, message),
                     {:ets, :take, [table, :a]}
      end
    end
  end

  # Most cases run with 3 and with 4 args, since the functions differ only for a missing key and for
  # the default.
  describe "update_counter/3 and update_counter/4" do
    # The client-only tests have no counterpart here:
    # "is in the trace once, above its caller"

    @counter_message "the value in the given position, in the object, is not an integer"
    @invalid_op_message "not a valid update operation"

    test "updates the object with the key and no others" do
      for type <- [:ordered_set, :set],
          {update_op, result, second, third} <- [
            {3, 13, 13, 5},
            {-30, -20, -20, 5},
            {{3, 2}, 7, 10, 7},
            {{2, 0}, 10, 10, 5},
            {{2, 10, 5, 0}, 0, 0, 5},
            {{2, 10, 20, 0}, 20, 20, 5},
            {{2, 11, 20, 0}, 0, 0, 5},
            {{2, -10, 0, 7}, 0, 0, 5},
            {{3, -10, 0, 7}, 7, 10, 7},
            {{2, 0, -1, 7}, 7, 7, 5},
            {{2, 0, 10, 7}, 10, 10, 5},
            {{2, 0, 11, 7}, 10, 10, 5},
            {{2, 1, 0, 2 ** 70}, 2 ** 70, 2 ** 70, 5},
            {{2, 1, 2 ** 70, 0}, 11, 11, 5},
            {{2, 2 ** 53}, 2 ** 53 + 10, 2 ** 53 + 10, 5},
            {{2, -(2 ** 64)}, 10 - 2 ** 64, 10 - 2 ** 64, 5},
            {[], [], 10, 5},
            {[{3, 1}], [6], 10, 6},
            {[{3, 1}, {2, 1, 5, 0}], [6, 0], 0, 6},
            {[{2, 2 ** 64}, {2, 1}, {2, -(2 ** 64)}], [2 ** 64 + 10, 2 ** 64 + 11, 11], 11, 5}
          ],
          rest <- [[], [{:c, 0}]] do
        table = new_table([type])
        :ets.insert(table, [{:a, 10, 5, :x}, {:b, 10, 5, :x}])

        assert apply(:ets, :update_counter, [table, :a, update_op | rest]) == result
        assert :ets.lookup(table, :a) == [{:a, second, third, :x}]
        assert :ets.lookup(table, :b) == [{:b, 10, 5, :x}]
      end
    end

    test "missing key with a default, and a keypos other than 1" do
      for type <- [:ordered_set, :set],
          {update_op, result, expected} <- [
            {1, 4, {1, :a, 4}},
            {{1, 1}, 2, {2, :a, 3}},
            {[{1, 1}, {3, 1}, {1, 1}], [2, 4, 3], {3, :a, 4}},
            {[], [], {1, :a, 3}}
          ] do
        table = new_table([type, {:keypos, 2}])

        assert :ets.update_counter(table, :a, update_op, {1, :x, 3}) == result
        assert :ets.tab2list(table) == [expected]
      end
    end

    test "keys that are equal but not strictly equal" do
      for {type, result, expected} <- [{:ordered_set, 6, {1, 6}}, {:set, 1, {1.0, 1}}] do
        table = new_table([type])
        :ets.insert(table, {1, 5})

        assert :ets.update_counter(table, 1.0, 1, {:c, 0}) == result
        assert :ets.lookup(table, 1.0) === [expected]
      end
    end

    test "raises ArgumentError if the key is missing and there's no default" do
      for type <- [:ordered_set, :set],
          {update_op, other_errors} <- [
            {1, []},
            {{1, 1}, []},
            {:x, [{3, @invalid_op_message}]}
          ] do
        errors = [{2, "not a key that exists in the table"} | other_errors]

        assert_error ArgumentError,
                     build_multi_argument_error_msg(errors),
                     {:ets, :update_counter, [new_table([type]), :a, update_op]}
      end
    end

    test "raises ArgumentError and changes nothing if the update operation is bad" do
      keypos_message = "the position is the same as the key position"
      position_message = "the position in the update operation is out of range"

      for type <- [:ordered_set, :set],
          {update_op, message} <- [
            {:x, @invalid_op_message},
            {1.0, @invalid_op_message},
            {{}, @invalid_op_message},
            {{2}, @invalid_op_message},
            {{2, 1, 1}, @invalid_op_message},
            {{2, :x}, @invalid_op_message},
            {{2.0, 1}, @invalid_op_message},
            {{1, :x}, @invalid_op_message},
            {{1, 1, :x, 1}, @invalid_op_message},
            {{1, 1, 1, :x}, @invalid_op_message},
            {{1, 1}, keypos_message},
            {{0, 1}, position_message},
            {{-(2 ** 59), 1}, position_message},
            {{4, 1}, position_message},
            {{2 ** 32 + 2, 1}, position_message},
            {{2 ** 59 - 1, 1}, position_message},
            {{2 ** 59, 1}, @counter_message},
            {{-(2 ** 59) - 1, 1}, @counter_message},
            {{3, 1}, @counter_message},
            {[1], @counter_message},
            {[{2, 1}, :x], @invalid_op_message},
            {[{2, 1}, {3, 1}, {1, 1}], @counter_message},
            {[{2, 1}, {1, 1}, {4, 1}], keypos_message},
            {[{2, 1}, {4, 1}, {1, 1}], position_message},
            {[{1, 1} | 0], keypos_message}
          ],
          [key | rest] <- [[:a], [:a, {:c, 1, :x}], [:b, {:c, 1, :x}]] do
        table = new_table([type])
        :ets.insert(table, {:a, 1, :x})

        assert_error ArgumentError,
                     build_argument_error_msg(3, message),
                     {:ets, :update_counter, [table, key, update_op | rest]}

        assert :ets.tab2list(table) == [{:a, 1, :x}]
      end
    end

    test "raises ArgumentError without details if the update operation is an improper list of valid ones" do
      table = new_table()
      :ets.insert(table, {:a, 1})

      for args <- [
            [table, :a, [{2, 1} | 0]],
            [table, :b, [{2, 1} | 0]],
            [table, :a, [{2, 1} | {2, 1}], {:c, 1}],
            [table, :b, [{2, 1} | 0], {:c, 1}],
            [table, :a, [{2, 1} | 0], :c],
            [@table_name, :a, [{2, 1} | 0]]
          ] do
        assert_error ArgumentError, "argument error", {:ets, :update_counter, args}
        assert :ets.tab2list(table) == [{:a, 1}]
      end
    end

    test "raises ArgumentError if the default is bad, whether the key is there or not" do
      for type <- @table_types,
          {default, message} <- [
            {:c, "not a tuple"},
            {{}, "default tuple too small"},
            {{:c}, "default tuple too small"}
          ],
          key <- [:a, :b],
          {update_op, other_errors} <- [
            {{1, 1}, []},
            {{2, 1}, []},
            {:x, [{3, @invalid_op_message}]}
          ] do
        table = new_table([type, {:keypos, 2}])
        :ets.insert(table, {1, :a})
        errors = Enum.concat(other_errors, [{4, message}])

        assert_error ArgumentError,
                     build_multi_argument_error_msg(errors),
                     {:ets, :update_counter, [table, key, update_op, default]}
      end
    end

    # Compares with assert on a boolean, so a failure doesn't print a million-digit integer.
    test "raises SystemLimitError if the result is past the integer size limit" do
      half = :erlang.bsl(1, wrap_term(4_194_239))
      max = half - 1 + half

      details =
        3
        |> build_argument_error_msg(@counter_message)
        |> String.replace("were found ", "")

      list = [{2, 1}, {3, 1}, {2, 1}]

      # The operations before the failed one stay, but only in an object that was there.
      for type <- [:ordered_set, :set],
          {second, args} <- [
            {1, [:a, {3, 1}]},
            {1, [:a, {3, 1, 5, 0}]},
            {2, [:a, list]},
            {2, [:a, list, {:c, 1, 1}]},
            {1, [:b, list, {:c, 1, max}]}
          ] do
        table = new_table([type])
        :ets.insert(table, {:a, 1, max})

        assert_error SystemLimitError,
                     "a system limit has been reached due to " <> details,
                     {:ets, :update_counter, [table | args]}

        is_third_kept = :ets.lookup_element(table, :a, 3) == max

        assert :ets.lookup_element(table, :a, 2) == second
        assert is_third_kept
        refute :ets.member(table, :b)
      end
    end

    test "raises ArgumentError if the table is a bag or can't be written" do
      {_pid, protected_table} = run_in_process(fn -> new_table([:protected]) end)

      deleted_table = new_table()
      :ets.delete(deleted_table)

      type_message =
        "the table identifier refers to an ETS table of a type not supported by this operation"

      for {table, message} <- [
            {new_table([:bag]), type_message},
            {new_table([:duplicate_bag]), type_message},
            {protected_table,
             "the table identifier refers to an ETS table with insufficient access rights"},
            {@table_name, "the table identifier does not refer to an existing ETS table"},
            {deleted_table, "the table identifier does not refer to an existing ETS table"},
            {make_ref(), "not a valid table identifier"},
            {1, "not an atom or a table identifier"}
          ],
          {args, other_errors} <- [
            {[{2, 1}], []},
            {[:x], [{3, @invalid_op_message}]},
            {[{2, 1}, {:c, 1}], []},
            {[:x, {:c, 1}], []}
          ] do
        assert_error ArgumentError,
                     build_multi_argument_error_msg([{1, message} | other_errors]),
                     {:ets, :update_counter, [table, :a | args]}
      end
    end
  end

  # Most cases run with 3 and with 4 args, since the functions differ only for a missing key and for
  # the default.
  describe "update_element/3 and update_element/4" do
    # The client-only tests have no counterpart here:
    # "is in the trace once, above its caller"

    test "updates the object with the key and no others" do
      for type <- [:ordered_set, :set],
          {element_spec, expected} <- [
            {{2, :x}, {:a, :x, 2}},
            {[{3, :x}, {2, :y}], {:a, :y, :x}},
            {[{2, :x}, {3, :y}, {2, :z}], {:a, :z, :y}},
            {[], {:a, 1, 2}}
          ],
          rest <- [[], [{:c}]] do
        table = new_table([type])
        :ets.insert(table, [{:a, 1, 2}, {:b, 1, 2}])

        assert apply(:ets, :update_element, [table, :a, element_spec | rest]) == true
        assert :ets.lookup(table, :a) == [expected]
        assert :ets.lookup(table, :b) == [{:b, 1, 2}]
      end
    end

    test "missing key" do
      for type <- [:ordered_set, :set] do
        table = new_table([type, {:keypos, 2}])

        # Without a default the element spec isn't checked.
        for element_spec <- [{1, :x}, {2, :x}, {4, :x}, :x, [{1, :x} | 0]] do
          assert :ets.update_element(table, :a, element_spec) == false
          assert :ets.first(table) == :"$end_of_table"
        end

        for {element_spec, expected} <- [
              {{1, :x}, {:x, :a, 3}},
              {[{1, :x}, {3, :y}, {1, :z}], {:z, :a, :y}},
              {[], {1, :a, 3}}
            ] do
          assert :ets.update_element(table, :a, element_spec, {1, 2, 3}) == true
          assert :ets.take(table, :a) == [expected]
        end
      end
    end

    test "keys that are equal but not strictly equal" do
      for {type, is_updated, expected_3, expected_4} <- [
            {:ordered_set, true, [{1, :x}], [{1, :y}]},
            {:set, false, [], [{1.0, :y}]}
          ] do
        table = new_table([type])
        :ets.insert(table, {1, :a})

        assert :ets.update_element(table, 1.0, {2, :x}) == is_updated
        assert :ets.lookup(table, 1.0) === expected_3

        assert :ets.update_element(table, 1.0, {2, :y}, {:c, :d}) == true
        assert :ets.lookup(table, 1.0) === expected_4
      end
    end

    test "raises ArgumentError and changes nothing if the element spec is bad" do
      invalid_message = "is not a valid element specification"
      keypos_message = "the position is the same as the key position"
      position_message = "the position in the update operation is out of range"

      for type <- [:ordered_set, :set],
          {element_spec, message} <- [
            {:x, invalid_message},
            {{}, invalid_message},
            {{2}, invalid_message},
            {{2, :x, :y}, invalid_message},
            {{2.0, :x}, invalid_message},
            {{-(2 ** 59) - 1, :x}, invalid_message},
            {[[{2, :x}]], invalid_message},
            {{2 ** 59, :x}, "out of range"},
            {{2 ** 70, :x}, "out of range"},
            {{1, :a}, keypos_message},
            {{0, :x}, position_message},
            {{-(2 ** 59), :x}, position_message},
            {{3, :x}, position_message},
            {{2 ** 32 + 2, :x}, position_message},
            {{2 ** 59 - 1, :x}, position_message},
            {[{2, :x}, :x], invalid_message},
            {[{2, :x}, {1, :x}, {3, :x}], keypos_message},
            {[{2, :x}, {3, :x}, {1, :x}], position_message},
            {[{1, :x} | 0], keypos_message}
          ],
          [key | rest] <- [[:a], [:a, {:c, 2}], [:b, {:c, 2}]] do
        table = new_table([type])
        :ets.insert(table, {:a, 1})

        assert_error ArgumentError,
                     build_argument_error_msg(3, message),
                     {:ets, :update_element, [table, key, element_spec | rest]}

        assert :ets.tab2list(table) == [{:a, 1}]
      end
    end

    test "raises ArgumentError without details if the element spec is an improper list of valid pairs" do
      table = new_table()
      :ets.insert(table, {:a, 1})

      for args <- [
            [table, :a, [{2, :x} | 0]],
            [table, :a, [{2, :x} | {2, :y}], {:c, 2}],
            [table, :b, [{2, :x} | 0], {:c, 2}],
            [table, :a, [{2, :x} | 0], :c],
            [@table_name, :a, [{2, :x} | 0]]
          ] do
        assert_error ArgumentError, "argument error", {:ets, :update_element, args}
        assert :ets.tab2list(table) == [{:a, 1}]
      end
    end

    test "raises ArgumentError if the default is bad, whether the key is there or not" do
      for type <- @table_types,
          {default, message} <- [
            {:c, "not a tuple"},
            {{}, "default tuple too small"},
            {{:c}, "default tuple too small"}
          ],
          key <- [:a, :b],
          element_spec <- [{1, :x}, {2, :x}, :x] do
        table = new_table([type, {:keypos, 2}])
        :ets.insert(table, {1, :a})

        assert_error ArgumentError,
                     build_argument_error_msg(4, message),
                     {:ets, :update_element, [table, key, element_spec, default]}
      end
    end

    test "raises ArgumentError if the table is a bag" do
      for type <- [:bag, :duplicate_bag],
          key <- [:a, :b],
          {element_spec, message} <- [
            {{1, :x}, "out of range"},
            {{2, :x}, "out of range"},
            {:x, "is not a valid element specification"}
          ],
          rest <- [[], [{:c, 2}]] do
        table = new_table([type])
        :ets.insert(table, {:a, 1})

        assert_error ArgumentError,
                     build_argument_error_msg(3, message),
                     {:ets, :update_element, [table, key, element_spec | rest]}
      end
    end

    test "raises ArgumentError if the table can't be written" do
      {_pid, protected_table} = run_in_process(fn -> new_table([:protected]) end)

      deleted_table = new_table()
      :ets.delete(deleted_table)

      spec_message = "is not a valid element specification"

      for {table, message} <- [
            {protected_table,
             "the table identifier refers to an ETS table with insufficient access rights"},
            {@table_name, "the table identifier does not refer to an existing ETS table"},
            {deleted_table, "the table identifier does not refer to an existing ETS table"},
            {make_ref(), "not a valid table identifier"},
            {1, "not an atom or a table identifier"}
          ],
          {args, other_errors} <- [
            {[{2, :x}], []},
            {[:x], [{3, spec_message}]},
            {[{2, :x}, {:c, 2}], [{3, "out of range"}]},
            {[:x, {:c, 2}], [{3, spec_message}]},
            {[:x, :c], [{4, "not a tuple"}]}
          ] do
        assert_error ArgumentError,
                     build_multi_argument_error_msg([{1, message} | other_errors]),
                     {:ets, :update_element, [table, :a | args]}
      end
    end
  end

  describe "whereis/1" do
    test "returns the same reference of a named table each time" do
      new_table([:named_table])
      result = :ets.whereis(@table_name)

      assert is_reference(result)
      assert :ets.whereis(@table_name) == result
    end

    test "private table of another process" do
      {pid, _table} = run_in_process(fn -> new_table([:named_table, :private]) end)

      assert is_reference(:ets.whereis(@table_name))

      end_process(pid)
    end

    test "name with no table" do
      # An unnamed table doesn't take its name.
      new_table()

      assert :ets.whereis(@table_name) == :undefined
    end

    test "name of a deleted table" do
      new_table([:named_table])
      :ets.delete(@table_name)

      assert :ets.whereis(@table_name) == :undefined
    end

    test "a new table with the same name has another reference" do
      new_table([:named_table])
      old_reference = :ets.whereis(@table_name)
      :ets.delete(@table_name)
      new_table([:named_table])

      assert :ets.whereis(@table_name) != old_reference
    end

    test "the reference works as the table's id" do
      new_table([:named_table])
      reference = :ets.whereis(@table_name)

      assert :ets.insert(reference, {:a, 1}) == true
      assert :ets.lookup(reference, :a) == [{:a, 1}]
      assert :ets.lookup(@table_name, :a) == [{:a, 1}]

      assert :ets.delete(reference) == true
      assert :ets.whereis(@table_name) == :undefined
    end

    test "the reference of a deleted table is known as one" do
      new_table([:named_table])
      reference = :ets.whereis(@table_name)
      :ets.delete(@table_name)

      assert_error ArgumentError,
                   build_argument_error_msg(
                     1,
                     "the table identifier does not refer to an existing ETS table"
                   ),
                   {:ets, :lookup, [reference, :a]}
    end

    test "raises ArgumentError if the argument isn't an atom" do
      for name <- [1, "hologram_ets_test", make_ref(), new_table()] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid table name (must be an atom)"),
                     {:ets, :whereis, [name]}
      end
    end
  end
end
