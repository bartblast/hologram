defmodule Hologram.ExJsConsistency.Erlang.ErlangTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/erlang_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner, only: [compile_erlang: 1]

  alias Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module1
  alias Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module2
  alias Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module3
  alias Hologram.Test.Helpers

  @moduletag :consistency

  # A term that takes 71 bytes without the version byte, and fewer when it's compressed.
  @compressible List.duplicate("hologram", 5)

  # The depth the tests of deeply nested terms use, the same as in the JavaScript tests.
  @deep_nesting 50_000

  # The process flags with another value and the default for each. The default of a monitor_nodes flag
  # is its count, which false gives and sets to 0.
  @process_flags [
    {:async_dist, true, false},
    {:error_handler, :my_handler, :error_handler},
    {:fullsweep_after, 3, 65_535},
    {:max_heap_size, 9_000_000,
     %{size: 0, kill: true, error_logger: true, include_shared_binaries: false}},
    {:message_queue_data, :off_heap, :on_heap},
    {:min_bin_vheap_size, 100_000, 46_422},
    {:min_heap_size, 5_000, 233},
    {:monitor_nodes, true, 0},
    {{:monitor_nodes, %{node_type: :all}}, true, 0},
    {:priority, :high, :normal},
    {:save_calls, 10, 0},
    {:scheduler, 1, 0},
    {:sensitive, true, false},
    {:trap_exit, true, false}
  ]

  @erts_info [error_info: %{module: :erl_erts_errors}]

  @fun_info_items [
    :pid,
    :module,
    :new_index,
    :new_uniq,
    :index,
    :uniq,
    :name,
    :arity,
    :env,
    :refc,
    :type
  ]

  # What fun_info/2 gives for each of its items.
  defp fun_info_items(fun) do
    for item <- @fun_info_items do
      {^item, value} = :erlang.fun_info(fun, item)

      {item, value}
    end
  end

  defp external_fun_items(module, name, arity) do
    [
      pid: :undefined,
      module: module,
      new_index: :undefined,
      new_uniq: :undefined,
      index: :undefined,
      uniq: :undefined,
      name: name,
      arity: arity,
      env: [],
      refc: :undefined,
      type: :external
    ]
  end

  # Loads a version of the module with the given name.
  defp load_module(name) do
    {:ok, ^name, binary} =
      :compile.forms([{:attribute, 1, :module, name}, {:eof, 1}], [:deterministic])

    load_module(name, binary)
  end

  # Loads the module from its BEAM binary. The module is deleted and purged when the test exits.
  defp load_module(name, binary) do
    on_exit(fn ->
      :code.purge(name)
      :code.delete(name)
      :code.purge(name)
    end)

    {:module, ^name} = :erlang.load_module(name, binary)
  end

  # Gives each flag of the caller a value other than its default, then checks that a process the
  # spawner makes to run the function it gets has the default of each.
  defp assert_default_process_flags(spawner) do
    parent = self()
    ref = make_ref()

    read = fn ->
      flags =
        for {flag, _other, default} <- @process_flags do
          {flag,
           :erlang.process_flag(flag, if(default == 0, do: reset_value(flag), else: default))}
        end

      send(parent, {ref, flags})
    end

    for {flag, other, _default} <- @process_flags, do: :erlang.process_flag(flag, other)
    spawner.(read)

    assert_receive {^ref, flags}

    # The test process may still have to load a module.
    :erlang.process_flag(:error_handler, :error_handler)

    assert flags == for({flag, _other, default} <- @process_flags, do: {flag, default})
  end

  # Gives the start_time or end_time of the BEAM's clock in milliseconds.
  defp clock_limit(item) do
    item
    |> :erlang.system_info()
    |> System.convert_time_unit(:native, :millisecond)
  end

  defp closed_port, do: port("0.99999")

  # The error of a match spec for a bad const, with the term as the BEAM prints it.
  defp const_error(printed_term) do
    "Special form 'const' called with more than one argument in #{printed_term}."
  end

  # A port of this node from another creation, which the BEAM treats as a port that is closed.
  defp other_creation_port do
    name = Atom.to_string(node())
    :erlang.binary_to_term(<<131, 120, 119, byte_size(name), name::binary, 5::64, 7::32>>)
  end

  # Counts the repeated errors for the key of a map nested too deep, #{k => ...}, as one. The BEAM
  # compiles a map's keys one C call deeper than its values, so when the stack limit falls between
  # the two, the map just above the limit gives this error for its key as well. Whether it does
  # depends on the platform and the stack size (+sss). All the other errors are kept as they are.
  defp dedup_key_nesting_errors({:error, errors}) do
    key_error = {:error, to_charlist(nesting_error("k"))}

    {:error, Enum.dedup_by(errors, &if(&1 == key_error, do: :key_error, else: make_ref()))}
  end

  # Gives a byte 1 for each level, the leaf's bytes, then a byte 2 for each level.
  defp deep_iolist(leaf) do
    nest_deeply(leaf, &[1, [1, &1, 2] | <<2>>], div(@deep_nesting, 2))
  end

  # Ends a linked process and waits until it's gone, so its registered name is free for other tests.
  defp end_process(pid) do
    monitor = Process.monitor(pid)
    Process.unlink(pid)
    Process.exit(pid, :kill)

    assert_receive {:DOWN, ^monitor, :process, ^pid, :killed}
  end

  # Gives the reason the process that the spawner starts ends with. The process is traced from its
  # start, since it can end before a monitor is set, which then gives only :noproc.
  defp exit_reason_of_spawned(spawner) do
    test_pid = self()

    caller =
      spawn_link(fn ->
        receive do
          :spawn -> send(test_pid, {:spawned, spawner.()})
        end
      end)

    :erlang.trace(caller, true, [:procs, :set_on_spawn])
    send(caller, :spawn)

    assert_receive {:spawned, pid}
    assert_receive {:trace, ^pid, :exit, reason}

    # The BEAM queues the crash log on the logger proxy before the process exits. The call returns once
    # the log is handled, so it can't come after the test stops capturing.
    :sys.get_state(:logger_proxy)

    reason
  end

  # The full map the BEAM keeps for the max_heap_size process flag.
  defp max_heap_size(size) do
    %{error_logger: true, include_shared_binaries: false, kill: true, size: size}
  end

  # The largest integer below the BEAM's integer size limit. The shift is wrapped, since the compiler
  # would build the integer itself otherwise.
  defp max_integer do
    power = :erlang.bsl(1, wrap_term(4_194_239))

    power - 1 + power
  end

  defp nest_deeply(leaf, wrapper, depth \\ @deep_nesting) do
    Enum.reduce(1..depth, leaf, fn _index, term -> wrapper.(term) end)
  end

  # The error of a match spec for a malformed tuple, with the term as the BEAM prints it.
  defp neither_error(printed_term) do
    "#{printed_term} is neither a function call, nor a tuple (tuples are written {{ ... }})."
  end

  # The error of a match spec for a term nested too deep, with the term as the BEAM prints it.
  defp nesting_error(printed_term) do
    "Excessive nesting; system limit reached near: #{printed_term}"
  end

  # An external PID, in the external term format: there is no other way to make one without a second
  # node.
  defp remote_pid(node \\ :my_node@my_host, creation \\ 1) do
    name = Atom.to_string(node)

    :erlang.binary_to_term(
      <<131, 88, 119, byte_size(name), name::binary, 1::32, 0::32, creation::32>>
    )
  end

  # Waits until the DOWN message of the monitor is in the mailbox, and leaves it there.
  defp wait_for_down(ref) do
    {:messages, messages} = Process.info(self(), :messages)

    unless Enum.any?(messages, &match?({:DOWN, ^ref, _type, _item, _reason}, &1)) do
      Process.sleep(1)
      wait_for_down(ref)
    end
  end

  # A reference of the given node, by default another one, in the external term format.
  defp remote_ref(node \\ :a@host, creation \\ 1) do
    name = Atom.to_string(node)

    :erlang.binary_to_term(
      <<131, 90, 3::16, 119, byte_size(name), name::binary, creation::32, 3::32, 2::32, 1::32>>
    )
  end

  # Registers a new process under the name, then ends it with the reason and waits until it's gone.
  defp register_ended_process(name, reason) do
    {pid, monitor} =
      spawn_monitor(fn ->
        receive do
          :stop -> exit(reason)
        end
      end)

    :erlang.register(name, pid)
    send(pid, :stop)

    assert_receive {:DOWN, ^monitor, :process, ^pid, ^reason}
  end

  # A port of another node
  defp remote_port do
    :erlang.binary_to_term(<<131, 120, 119, 6, "a@host", 5::64, 7::32>>)
  end

  # The value that gives the old value of a flag whose default reads as 0.
  defp reset_value(:monitor_nodes), do: false
  defp reset_value({:monitor_nodes, _options}), do: false
  defp reset_value(_flag), do: 0

  # Gives the fun's result. The new process starts with an empty process dictionary.
  defp run_in_new_process(fun) do
    {pid, monitor} = spawn_monitor(fn -> exit({:result, fun.()}) end)

    receive do
      {:DOWN, ^monitor, :process, ^pid, reason} ->
        assert {:result, result} = reason
        result
    end
  end

  # Evaluates the quoted code on a fresh node, where it can use two functions as the variables
  # spawn_setter and end_process. The first one spawns a process that sets the given flag and waits, and
  # returns {pid, result}, with what the flag's call gave. The second one ends such a process.
  defp eval_on_flag_setters_peer(quoted) do
    eval_on_peer(
      quote do
        parent = self()

        spawn_setter = fn flag, value ->
          pid =
            spawn(fn ->
              send(parent, {self(), :erlang.system_flag(flag, value)})

              receive do
                :end -> :ok
              end
            end)

          receive do
            {^pid, result} -> {pid, result}
          end
        end

        end_process = fn pid ->
          ref = Process.monitor(pid)
          send(pid, :end)

          receive do
            {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
          end
        end

        unquote(quoted)
      end
    )
  end

  # Evaluates the quoted code on a fresh node, where it can use a function as the variable process_entry.
  # The function takes a pid and returns the lines of its entry in a new report on all processes. The
  # report covers every process of the node, and the VM stands still while it's built, so on this node a
  # process of another test with a deep stack of big terms could make it take minutes.
  defp eval_on_process_report_peer(quoted) do
    eval_on_peer(
      quote do
        process_entry = fn pid ->
          report = :erlang.system_info(:procs)
          [_before, rest] = String.split(report, "=proc:#{:erlang.pid_to_list(pid)}\n")

          rest
          |> String.split("\n=")
          |> hd()
          |> String.split("\n")
        end

        unquote(quoted)
      end
    )
  end

  # Sets the given backtrace depths one after another on a fresh node, and returns what each call
  # gave. The depth holds for the whole node, so on this one it would cut the stacktraces of the tests
  # that run at the same time.
  defp set_backtrace_depths_on_peer(depths) do
    with_peer([], fn call ->
      for depth <- depths do
        call.(:erlang, :system_flag, [:backtrace_depth, depth])
      end
    end)
  end

  # Sets the flags of the {flag, value, ...} tuples one after another, and returns what each call gives.
  defp set_flags_on_peer(cases) do
    calls = Enum.map(cases, &{elem(&1, 0), elem(&1, 1)})

    eval_on_peer(
      quote do
        for {flag, value} <- unquote(Macro.escape(calls)) do
          :erlang.system_flag(flag, value)
        end
      end
    )
  end

  # The texts are UTF-8 bytes, cut at 99 even in the middle of a character.
  defp term_error_result(texts) do
    errors =
      Enum.map(texts, fn text ->
        bytes =
          text
          |> :binary.bin_to_list()
          |> Enum.take(99)

        {:error, bytes}
      end)

    {:error, errors}
  end

  defp timer_error_frame(function, args) do
    apply(:erlang, function, args)
  rescue
    _error -> hd(wrap_term(__STACKTRACE__))
  end

  describe "*/2" do
    test "float * float" do
      assert :erlang.*(2.0, 3.0) === 6.0
    end

    test "float * integer" do
      assert :erlang.*(3.0, 2) === 6.0
    end

    test "integer * float" do
      assert :erlang.*(2, 3.0) === 6.0
    end

    test "integer * integer" do
      assert :erlang.*(2, 3) === 6
    end

    test "integer * integer crossing 2^53" do
      assert :erlang.*(94_906_267, 94_906_267) === 9_007_199_515_875_289
    end

    test "converts an integer of 2^64 or more the way the BEAM does" do
      n = Integer.pow(2, 120) + Integer.pow(2, 67) + 1

      assert :erlang.*(n, 1.0) === 1.329_227_995_784_916_2e36
    end

    # Divided back, so a failure doesn't print a million-digit integer.
    test "result just below the integer size limit" do
      left = :erlang.bsl(1, wrap_term(4_194_175)) - 1
      right = Integer.pow(2, 64) + 1

      result = :erlang.*(left, right)

      assert div(result, left) == right
    end

    test "raises SystemLimitError if the result is at the integer size limit" do
      half = :erlang.bsl(1, wrap_term(2_097_120))

      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :*, [half, half]}
    end

    test "raises SystemLimitError if repeated squaring gets past the integer size limit" do
      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {Integer, :pow, [3, 3_000_000]}
    end

    test "raises ArithmeticError if the first argument is not a number" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: :a * 1",
                   {:erlang, :*, [:a, 1]}
    end

    test "raises ArithmeticError if the second argument is not a number" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: 1 * :a",
                   {:erlang, :*, [1, :a]}
    end

    test "raises ArithmeticError if the float result overflows" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: 1.0e308 * 10.0",
                   {:erlang, :*, [1.0e308, 10.0]}
    end

    test "raises ArithmeticError if the integer operand is too big for a float" do
      big = Integer.pow(2, 1100)

      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: #{big} * 1.0",
                   {:erlang, :*, [big, 1.0]}
    end

    test "raises ArithmeticError if the integer operand is too big for a float and the other is 0.0" do
      big = Integer.pow(2, 1100)

      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: #{big} * 0.0",
                   {:erlang, :*, [big, 0.0]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:a)

      top_frame =
        try do
          :erlang.*(arg, 1)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :*, [:a, 1], @erts_info}
    end

    # Compared outside the assert, so a failure doesn't print a million-digit integer.
    test "error frame carries args and error_info if the result is too large" do
      half = :erlang.bsl(1, wrap_term(2_097_120))

      {module, function, args, info} =
        try do
          :erlang.*(half, half)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert {module, function, info} == {:erlang, :*, @erts_info}

      same_args? = args == [half, half]
      assert same_args?
    end
  end

  describe "+/1" do
    test "positive float" do
      assert :erlang.+(1.23) == 1.23
    end

    test "positive integer" do
      assert :erlang.+(123) == 123
    end

    test "negative float" do
      assert :erlang.+(-1.23) == -1.23
    end

    test "negative integer" do
      assert :erlang.+(-123) == -123
    end

    test "0.0 (float)" do
      assert :erlang.+(0.0) == 0.0
    end

    test "0 (integer)" do
      assert :erlang.+(0) == 0
    end

    test "non-number" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: +(:abc)",
                   {:erlang, :+, [:abc]}
    end

    test "error frame carries args and error_info" do
      # The Elixir compiler can rewrite a direct unary call into its binary
      # counterpart, which reports a different arity, so the BIF is applied
      # here instead. The client always calls the ported function.
      top_frame =
        try do
          apply(:erlang, :+, wrap_term([:abc]))
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :+, [:abc], @erts_info}
    end
  end

  describe "+/2" do
    test "float + float" do
      assert :erlang.+(1.0, 2.0) === 3.0
    end

    test "float + integer" do
      assert :erlang.+(1.0, 2) === 3.0
    end

    test "integer + float" do
      assert :erlang.+(1, 2.0) === 3.0
    end

    test "integer + integer" do
      assert :erlang.+(1, 2) === 3
    end

    test "integer + integer crossing 2^53" do
      assert :erlang.+(9_007_199_254_740_991, 1) === 9_007_199_254_740_992
    end

    test "converts an integer of 2^64 or more the way the BEAM does (integer on the left)" do
      n = Integer.pow(2, 120) + Integer.pow(2, 67) + 1

      assert :erlang.+(n, 0.0) === 1.329_227_995_784_916_2e36
    end

    test "converts an integer of 2^64 or more the way the BEAM does (integer on the right)" do
      n = Integer.pow(2, 120) + Integer.pow(2, 67) + 1

      assert :erlang.+(0.0, n) === 1.329_227_995_784_916_2e36
    end

    # Subtracted back, so a failure doesn't print a million-digit integer.
    test "result just below the integer size limit" do
      integer = max_integer() - 1

      result = :erlang.+(integer, 1)

      assert result - integer == 1
    end

    test "raises SystemLimitError if the result is at the integer size limit" do
      max = max_integer()

      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :+, [max, 1]}
    end

    test "raises ArithmeticError if the first argument is not a number" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: :a + 1",
                   {:erlang, :+, [:a, 1]}
    end

    test "raises ArithmeticError if the second argument is not a number" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: 1 + :a",
                   {:erlang, :+, [1, :a]}
    end

    test "raises ArithmeticError if the float result overflows" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: 1.0e308 + 1.0e308",
                   {:erlang, :+, [1.0e308, 1.0e308]}
    end

    test "raises ArithmeticError if the integer operand is too big for a float" do
      big = Integer.pow(2, 1100)

      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: #{big} + 0.0",
                   {:erlang, :+, [big, 0.0]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:a)

      top_frame =
        try do
          :erlang.+(arg, 1)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :+, [:a, 1], @erts_info}
    end

    # Compared outside the assert, so a failure doesn't print a million-digit integer.
    test "error frame carries args and error_info if the result is too large" do
      max = max_integer()

      {module, function, args, info} =
        try do
          :erlang.+(max, 1)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert {module, function, info} == {:erlang, :+, @erts_info}

      same_args? = args == [max, 1]
      assert same_args?
    end
  end

  describe "++/2" do
    test "concatenates a proper non-empty list and another proper non-empty list" do
      assert :erlang.++([1, 2], [3, 4]) == [1, 2, 3, 4]
    end

    test "concatenates a proper non-empty list and an improper list" do
      assert :erlang.++([1, 2], [3 | 4]) == [1, 2, 3 | 4]
    end

    test "concatenates a proper non-empty list and a term that is not a list" do
      assert :erlang.++([1, 2], 3) == [1, 2 | 3]
    end

    test "first list is empty" do
      assert :erlang.++([], [1, 2]) == [1, 2]
    end

    test "first list is empty and the second argument is an improper list" do
      assert :erlang.++([], [2 | 3]) == [2 | 3]
    end

    test "first list is empty and the second argument is not a list" do
      assert :erlang.++([], 3) == 3
    end

    test "second list is empty" do
      assert :erlang.++([1, 2], []) == [1, 2]
    end

    test "shares a proper right list as the tail of the result" do
      right = wrap_term([3, 4])
      left = wrap_term([1, 2])
      [1, 2 | tail] = :erlang.++(left, right)

      assert :erts_debug.same(tail, right)
    end

    test "shares an improper right list as the tail of the result" do
      right = wrap_term([3 | 4])
      left = wrap_term([1, 2])
      [1, 2 | tail] = :erlang.++(left, right)

      assert :erts_debug.same(tail, right)
    end

    test "returns the left list itself when the right list is empty" do
      left = wrap_term([1, 2])
      result = :erlang.++(left, wrap_term([]))

      assert :erts_debug.same(result, left)
    end

    test "raises ArgumentError if the first argument is not a list" do
      assert_error ArgumentError, "argument error", {:erlang, :++, [:abc, []]}
    end

    test "raises ArgumentError if the first argument is an improper list" do
      assert_error ArgumentError, "argument error", {:erlang, :++, [[1 | 2], []]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.++(arg, [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :++, [:abc, []], @erts_info}
    end
  end

  describe "-/1" do
    test "positive float" do
      assert :erlang.-(1.23) == -1.23
    end

    test "positive integer" do
      assert :erlang.-(123) == -123
    end

    test "negative float" do
      assert :erlang.-(-1.23) == 1.23
    end

    test "negative integer" do
      assert :erlang.-(-123) == 123
    end

    test "integer at -2^53" do
      assert :erlang.-(-9_007_199_254_740_992) === 9_007_199_254_740_992
    end

    test "0.0 (float)" do
      number = wrap_term(0.0)
      assert :erlang.-(number) === -0.0
    end

    test "-0.0 (float)" do
      number = wrap_term(-0.0)
      assert :erlang.-(number) === 0.0
    end

    test "0 (integer)" do
      assert :erlang.-(0) == 0
    end

    test "non-number" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: -(:abc)",
                   {:erlang, :-, [:abc]}
    end

    test "error frame carries args and error_info" do
      # The Elixir compiler can rewrite a direct unary call into its binary
      # counterpart, which reports a different arity, so the BIF is applied
      # here instead. The client always calls the ported function.
      top_frame =
        try do
          apply(:erlang, :-, wrap_term([:abc]))
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :-, [:abc], @erts_info}
    end
  end

  describe "-/2" do
    test "float - float" do
      assert :erlang.-(3.0, 2.0) === 1.0
    end

    test "float - integer" do
      assert :erlang.-(3.0, 2) === 1.0
    end

    test "integer - float" do
      assert :erlang.-(3, 2.0) === 1.0
    end

    test "integer - integer" do
      assert :erlang.-(3, 2) === 1
    end

    test "integer - integer crossing -2^53" do
      assert :erlang.-(-9_007_199_254_740_991, 1) === -9_007_199_254_740_992
    end

    test "converts an integer of 2^64 or more the way the BEAM does" do
      n = Integer.pow(2, 120) + Integer.pow(2, 67) + 1

      assert :erlang.-(n, 0.0) === 1.329_227_995_784_916_2e36
    end

    # Subtracted from the operand, so a failure doesn't print a million-digit integer.
    test "result just below the integer size limit" do
      integer = 1 - max_integer()

      result = :erlang.-(integer, 1)

      assert integer - result == 1
    end

    test "raises SystemLimitError if the result is at the integer size limit" do
      min = -max_integer()

      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :-, [min, 1]}
    end

    test "raises ArithmeticError if the first argument is not a number" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: :a - 1",
                   {:erlang, :-, [:a, 1]}
    end

    test "raises ArithmeticError if the second argument is not a number" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: 1 - :a",
                   {:erlang, :-, [1, :a]}
    end

    test "raises ArithmeticError if the float result overflows" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: -1.0e308 - 1.0e308",
                   {:erlang, :-, [-1.0e308, 1.0e308]}
    end

    test "raises ArithmeticError if the integer operand is too big for a float" do
      big = Integer.pow(2, 1100)

      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: 1.0 - #{big}",
                   {:erlang, :-, [1.0, big]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:a)

      top_frame =
        try do
          :erlang.-(arg, 1)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :-, [:a, 1], @erts_info}
    end

    # Compared outside the assert, so a failure doesn't print a million-digit integer.
    test "error frame carries args and error_info if the result is too large" do
      min = -max_integer()

      {module, function, args, info} =
        try do
          :erlang.-(min, 1)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert {module, function, info} == {:erlang, :-, @erts_info}

      same_args? = args == [min, 1]
      assert same_args?
    end
  end

  describe "--/2" do
    test "there are no matching elems" do
      assert :erlang.--([1, 2], [3, 4]) == [1, 2]
    end

    test "removes the first occurrence of an element in the left list for each element in the right list" do
      assert :erlang.--([1, 2, 3, 1, 2, 3, 1], [1, 3, 3, 4]) == [2, 1, 2, 1]
    end

    test "first list is empty" do
      assert :erlang.--([], [1, 2]) == []
    end

    test "shares the rest of the left list after the last removal when only the right list is short" do
      left = Enum.to_list(1..20)
      result = :erlang.--(left, wrap_term([3, 1]))

      assert result == [2 | Enum.to_list(4..20)]

      [2 | result_rest] = result
      left_rest = Enum.drop(left, 3)

      assert :erts_debug.same(result_rest, left_rest)
    end

    test "shares the rest of the left list after the last removal when both lists are long" do
      left = Enum.to_list(1..20)
      result = :erlang.--(left, wrap_term([3, 1, 5, 6, 7, 8, 9, 10, 11]))

      assert result == [2, 4 | Enum.to_list(12..20)]

      [2, 4 | result_rest] = result
      left_rest = Enum.drop(left, 11)

      assert :erts_debug.same(result_rest, left_rest)
    end

    test "long left list, short right list" do
      assert :erlang.--([1, 1.0, 2, 1, 3, 1, 2, 4, 5], [1, 2, 1, 6]) == [1.0, 3, 1, 2, 4, 5]
    end

    test "short left list, long right list" do
      assert :erlang.--([1, 2.0, 1, 3], [3, 2, 1, 4, 5, 6, 7, 8, 9, 10]) == [2.0, 1]
    end

    test "short left list, long right list removing every left item" do
      assert :erlang.--([1, 2], [2, 1, 3, 4, 5, 6, 7, 8, 9]) == []
    end

    test "long lists, removes the first occurrence of an element in the left list for each element in the right list" do
      assert :erlang.--([1, 2, 3, 1, 2, 3, 1, 2, 3, 4, 5, 6], [1, 1, 1, 2, 3, 3, 4, 7, 8, 9]) ==
               [2, 2, 3, 5, 6]
    end

    test "long lists, keeps integers and floats apart" do
      assert :erlang.--([1, 1.0, 2, 2.0, :a, :b, :c, :d, :e], [1.0, 2, 3, 4, 5, 6, 7, 8, 9]) ==
               [1, 2.0, :a, :b, :c, :d, :e]
    end

    test "long lists, compound items" do
      fun_1 = fn -> 1 end
      fun_2 = fn -> 2 end
      pid = pid("0.11.111")

      left = [%{a: 1}, {1, 2}, [1, 2], pid, fun_1, fun_2, %{a: 2}, {1, 2.0}, [[1]], "abc", "abd"]
      right = [{1, 2}, %{a: 1}, [1, 2], pid, fun_1, [[1]], <<97, 98, 99>>, :c, :d]

      assert :erlang.--(left, right) == [fun_2, %{a: 2}, {1, 2.0}, "abd"]
    end

    test "long lists, references that differ only by trailing zero ID words" do
      left = [build_ref(:a@host, 1, [5]), build_ref(:a@host, 1, [0, 5]) | Enum.to_list(1..9)]
      right = [build_ref(:a@host, 1, [5, 0]) | Enum.to_list(1..9)]

      assert :erlang.--(left, right) == [build_ref(:a@host, 1, [0, 5])]
    end

    test "second list is empty" do
      assert :erlang.--([1, 2], []) == [1, 2]
    end

    test "first arg is not a list" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :--, [:abc, [1, 2]]}
    end

    test "second arg is not a list" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :--, [[1, 2], :abc]}
    end

    # Removing from a list means walking it to the end, and an improper one has
    # no end to reach.
    test "first arg is an improper list" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :--, [[1 | 2], [1]]}
    end

    test "second arg is an improper list" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :--, [[1], [1 | 2]]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.--(arg, [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :--, [:abc, []], @erts_info}
    end
  end

  describe "//2" do
    test "divides float by float" do
      assert :erlang./(3.0, 2.0) == 1.5
    end

    test "divides integer by integer" do
      assert :erlang./(3, 2) == 1.5
    end

    test "converts an integer of 2^64 or more the way the BEAM does (dividend)" do
      n = Integer.pow(2, 120) + Integer.pow(2, 67) + 1

      assert :erlang./(n, 1) === 1.329_227_995_784_916_2e36
    end

    test "converts an integer of 2^64 or more the way the BEAM does (divisor)" do
      n = Integer.pow(2, 120) + Integer.pow(2, 67) + 1

      assert :erlang./(1.0e36, n) === 0.7523163845262638
    end

    test "first arg is not a number" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: :abc / 3",
                   {:erlang, :/, [:abc, 3]}
    end

    test "second arg is not a number" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: 3 / :abc",
                   {:erlang, :/, [3, :abc]}
    end

    test "second arg is equal to (float) 0.0" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: 1 / 0.0",
                   {:erlang, :/, [1, 0.0]}
    end

    test "second arg is equal to (integer) 0" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: 1 / 0",
                   {:erlang, :/, [1, 0]}
    end

    test "raises ArithmeticError if the float result overflows" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: 1.0e308 / 1.0e-10",
                   {:erlang, :/, [1.0e308, 1.0e-10]}
    end

    test "raises ArithmeticError if the dividend is too big for a float" do
      big = Integer.pow(2, 1100)

      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: #{big} / 1",
                   {:erlang, :/, [big, 1]}
    end

    test "raises ArithmeticError if the divisor is too big for a float" do
      big = Integer.pow(2, 1100)

      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: 1 / #{big}",
                   {:erlang, :/, [1, big]}
    end

    test "error frame carries args and error_info" do
      # The Elixir compiler inlines a direct :erlang./ call into the division
      # operator, which raises without a frame of its own, so the BIF is
      # applied here instead. The client always calls the ported function.
      top_frame =
        try do
          apply(:erlang, :/, wrap_term([:abc, 3]))
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :/, [:abc, 3], @erts_info}
    end
  end

  describe "/=/2" do
    test "atom == atom" do
      assert :erlang."/="(:a, :a) == false
    end

    test "float == float" do
      assert :erlang."/="(1.0, 1.0) == false
    end

    test "float == integer" do
      assert :erlang."/="(1.0, 1) == false
    end

    test "integer == float" do
      assert :erlang."/="(1, 1.0) == false
    end

    test "integer == integer" do
      assert :erlang."/="(1, 1) == false
    end

    test "pid == pid" do
      left_pid = pid("0.11.222")
      right_pid = pid("0.11.222")

      assert :erlang."/="(left_pid, right_pid) == false
    end

    test "tuple == tuple" do
      assert :erlang."/="({1, 2, 3}, {1, 2, 3}) == false
    end

    test "atom < atom" do
      assert :erlang."/="(:a, :b) == true
    end

    test "float < atom (always)" do
      assert :erlang."/="(1.0, :a) == true
    end

    test "float < float" do
      assert :erlang."/="(1.0, 2.0) == true
    end

    test "float < integer" do
      assert :erlang."/="(1.0, 2) == true
    end

    test "integer < atom (always)" do
      assert :erlang."/="(1, :a) == true
    end

    test "integer < float" do
      assert :erlang."/="(1, 2.0) == true
    end

    test "integer < integer" do
      assert :erlang."/="(1, 2) == true
    end

    test "pid < pid" do
      left_pid = pid("0.11.111")
      right_pid = pid("0.11.112")

      assert :erlang."/="(left_pid, right_pid) == true
    end

    test "pid < tuple (always)" do
      pid = pid("0.11.111")
      assert :erlang."/="(pid, {1, 2}) == true
    end

    test "tuple < tuple" do
      assert :erlang."/="({1, 2}, {1, 2, 3}) == true
    end

    test "atom > atom" do
      assert :erlang."/="(:b, :a) == true
    end

    test "float > float" do
      assert :erlang."/="(2.0, 1.0) == true
    end

    test "float > integer" do
      assert :erlang."/="(2.0, 1) == true
    end

    test "integer > float" do
      assert :erlang."/="(2, 1.0) == true
    end

    test "integer > integer" do
      assert :erlang."/="(2, 1) == true
    end

    test "pid > pid" do
      left_pid = pid("0.11.112")
      right_pid = pid("0.11.111")

      assert :erlang."/="(left_pid, right_pid) == true
    end

    test "tuple > tuple" do
      assert :erlang."/="({1, 2, 3}, {1, 2}) == true
    end

    test "map == map" do
      assert :erlang."/="(%{a: 1, b: 2}, %{a: 1, b: 2}) == false
    end

    test "map is a subset of the other map" do
      assert :erlang."/="(%{a: 1}, %{a: 1, b: 2}) == true
    end

    test "map is a superset of the other map" do
      assert :erlang."/="(%{a: 1, b: 2}, %{a: 1}) == true
    end

    test "maps of the same size with different keys" do
      assert :erlang."/="(%{a: 1}, %{b: 1}) == true
    end

    test "empty map == non-empty map" do
      assert :erlang."/="(%{}, %{a: 1}) == true
    end

    test "list holding an integer == list holding a float of the same value" do
      assert :erlang."/="([1], [1.0]) == false
    end

    test "list holding an integer == list holding a float of a different value" do
      assert :erlang."/="([1], [2.0]) == true
    end

    test "nested lists holding an integer and a float of the same value" do
      assert :erlang."/="([[1]], [[1.0]]) == false
    end

    test "tuple holding an integer == tuple holding a float of the same value" do
      assert :erlang."/="({1}, {1.0}) == false
    end

    test "map value that is an integer == map value that is a float of the same value" do
      assert :erlang."/="(%{a: 1}, %{a: 1.0}) == false
    end

    test "map keys that are an integer and a float of the same value" do
      assert :erlang."/="(%{1 => :x}, %{1.0 => :x}) == true
    end

    # TODO: reference, function, port, bitstring
  end

  describe "</2" do
    test "atom == atom" do
      assert :erlang.<(:a, :a) == false
    end

    test "float == float" do
      assert :erlang.<(1.0, 1.0) == false
    end

    test "float == integer" do
      assert :erlang.<(1.0, 1) == false
    end

    test "integer == float" do
      assert :erlang.<(1, 1.0) == false
    end

    test "integer == integer" do
      assert :erlang.<(1, 1) == false
    end

    test "list == list" do
      left = wrap_term([1, 2])
      right = wrap_term([1, 2])

      assert :erlang.<(left, right) == false
    end

    test "pid == pid" do
      left_pid = pid("0.11.222")
      right_pid = pid("0.11.222")

      assert :erlang.<(left_pid, right_pid) == false
    end

    test "tuple == tuple" do
      assert :erlang.<({1, 2, 3}, {1, 2, 3}) == false
    end

    test "atom < atom" do
      left = wrap_term(:a)
      right = wrap_term(:b)

      assert :erlang.<(left, right) == true
    end

    test "atom < atom, character above U+FFFF" do
      left = wrap_term(:"\uFFFD")
      right = wrap_term(:"😀")

      assert :erlang.<(left, right) == true
    end

    test "float < atom (always)" do
      left = wrap_term(1.0)
      right = wrap_term(:a)

      assert :erlang.<(left, right) == true
    end

    test "float < float" do
      assert :erlang.<(1.0, 2.0) == true
    end

    test "float < integer" do
      left = wrap_term(1.0)
      right = wrap_term(2)

      assert :erlang.<(left, right) == true
    end

    test "integer < atom (always)" do
      left = wrap_term(1)
      right = wrap_term(:a)

      assert :erlang.<(left, right) == true
    end

    test "integer < float" do
      assert :erlang.<(1, 2.0) == true
    end

    test "integer < integer" do
      assert :erlang.<(1, 2) == true
    end

    test "list < list" do
      left = wrap_term([1, 2])
      right = wrap_term([1, 3])

      assert :erlang.<(left, right) == true
    end

    test "pid < pid" do
      left_pid = pid("0.11.111")
      right_pid = pid("0.11.112")

      assert :erlang.<(left_pid, right_pid) == true
    end

    test "pid < tuple (always)" do
      pid = pid("0.11.111")
      assert :erlang.<(pid, {1, 2}) == true
    end

    test "tuple < tuple" do
      left = wrap_term({1, 2})
      right = wrap_term({1, 2, 3})

      assert :erlang.<(left, right) == true
    end

    test "atom > atom" do
      left = wrap_term(:b)
      right = wrap_term(:a)

      assert :erlang.<(left, right) == false
    end

    test "float > float" do
      assert :erlang.<(2.0, 1.0) == false
    end

    test "float > integer" do
      assert :erlang.<(2.0, 1) == false
    end

    test "integer > float" do
      assert :erlang.<(2, 1.0) == false
    end

    test "integer > integer" do
      assert :erlang.<(2, 1) == false
    end

    test "list > list" do
      left = wrap_term([1, 3])
      right = wrap_term([1, 2])

      assert :erlang.<(left, right) == false
    end

    test "pid > pid" do
      left_pid = pid("0.11.112")
      right_pid = pid("0.11.111")

      assert :erlang.<(left_pid, right_pid) == false
    end

    test "pid < pid, only the serial differs" do
      left = build_pid(:a@host, 11, 1, 1)
      right = build_pid(:a@host, 11, 2, 1)

      assert :erlang.<(left, right) == true
      assert :erlang.<(right, left) == false
    end

    test "pid < pid, only the id differs" do
      left = build_pid(:a@host, 1, 5, 1)
      right = build_pid(:a@host, 2, 5, 1)

      assert :erlang.<(left, right) == true
      assert :erlang.<(right, left) == false
    end

    test "pid < pid, only the node differs" do
      left = build_pid(:a@host, 11, 5, 1)
      right = build_pid(:b@host, 11, 5, 1)

      assert :erlang.<(left, right) == true
      assert :erlang.<(right, left) == false
    end

    test "pid < pid, only the creation differs" do
      left = build_pid(:a@host, 11, 5, 1)
      right = build_pid(:a@host, 11, 5, 2)

      assert :erlang.<(left, right) == true
      assert :erlang.<(right, left) == false
    end

    test "pid < pid, the serial decides before the id" do
      left = build_pid(:a@host, 2, 1, 1)
      right = build_pid(:a@host, 1, 2, 1)

      assert :erlang.<(left, right) == true
      assert :erlang.<(right, left) == false
    end

    test "pid < pid, the id decides before the node" do
      left = build_pid(:b@host, 1, 5, 1)
      right = build_pid(:a@host, 2, 5, 1)

      assert :erlang.<(left, right) == true
      assert :erlang.<(right, left) == false
    end

    test "pid < pid, the id decides before the creation" do
      left = build_pid(:a@host, 0, 5, 9)
      right = build_pid(:a@host, 1, 5, 1)

      assert :erlang.<(left, right) == true
      assert :erlang.<(right, left) == false
    end

    test "pid < pid, the node decides before the creation" do
      left = build_pid(:a@host, 11, 5, 2)
      right = build_pid(:b@host, 11, 5, 1)

      assert :erlang.<(left, right) == true
      assert :erlang.<(right, left) == false
    end

    test "port < port, only the node differs" do
      left = build_port(:a@host, 5, 1)
      right = build_port(:b@host, 5, 1)

      assert :erlang.<(left, right) == true
      assert :erlang.<(right, left) == false
    end

    test "port < port, only the creation differs" do
      left = build_port(:a@host, 5, 1)
      right = build_port(:a@host, 5, 2)

      assert :erlang.<(left, right) == true
      assert :erlang.<(right, left) == false
    end

    test "port < port, only the id differs" do
      left = build_port(:a@host, 1, 1)
      right = build_port(:a@host, 2, 1)

      assert :erlang.<(left, right) == true
      assert :erlang.<(right, left) == false
    end

    test "port < port, the node decides before the creation" do
      left = build_port(:a@host, 5, 2)
      right = build_port(:b@host, 5, 1)

      assert :erlang.<(left, right) == true
      assert :erlang.<(right, left) == false
    end

    test "port < port, the creation decides before the id" do
      left = build_port(:a@host, 1, 1)
      right = build_port(:a@host, 0, 9)

      assert :erlang.<(left, right) == true
      assert :erlang.<(right, left) == false
    end

    test "tuple > tuple" do
      arg_1 = prevent_term_typing_violation({1, 2, 3})
      arg_2 = prevent_term_typing_violation({1, 2})

      assert :erlang.<(arg_1, arg_2) == false
    end

    test "map == map" do
      left = wrap_term(%{a: 1, b: 2})
      right = wrap_term(%{a: 1, b: 2})

      assert :erlang.<(left, right) == false
    end

    test "map < map" do
      left = wrap_term(%{a: 1})
      right = wrap_term(%{b: 1})

      assert :erlang.<(left, right) == true
    end

    test "map > map" do
      left = wrap_term(%{b: 1})
      right = wrap_term(%{a: 1})

      assert :erlang.<(left, right) == false
    end

    test "integer < map (always)" do
      left = wrap_term(1)
      right = wrap_term(%{a: 1})

      assert :erlang.<(left, right) == true
    end

    test "atom < function (always)" do
      left = wrap_term(:a)
      right = wrap_term(fn -> 1 end)

      assert :erlang.<(left, right) == true
    end

    test "reference < function (always)" do
      left = wrap_term(make_ref())
      right = wrap_term(fn -> 1 end)

      assert :erlang.<(left, right) == true
    end

    test "local function < capture (always)" do
      left = wrap_term(fn -> 1 end)
      right = wrap_term(&:lists.reverse/1)

      assert :erlang.<(left, right) == true
    end

    test "capture < capture" do
      left = wrap_term(&:lists.reverse/1)
      right = wrap_term(&:lists.sort/1)

      assert :erlang.<(left, right) == true
    end

    # TODO: port, list, bitstring
  end

  describe "</2, integers on both sides of 2^53" do
    test "2^53 - 1 vs 2^53" do
      left = wrap_term(9_007_199_254_740_991)
      right = wrap_term(9_007_199_254_740_992)

      assert :erlang.<(left, right) == true
    end

    test "2^53 vs 2^53 - 1" do
      left = wrap_term(9_007_199_254_740_992)
      right = wrap_term(9_007_199_254_740_991)

      assert :erlang.<(left, right) == false
    end

    test "-(2^53) vs -(2^53) + 1" do
      left = wrap_term(-9_007_199_254_740_992)
      right = wrap_term(-9_007_199_254_740_991)

      assert :erlang.<(left, right) == true
    end

    test "equal integers above 2^53" do
      left = wrap_term(1_152_921_504_606_846_976)
      right = wrap_term(1_152_921_504_606_846_976)

      assert :erlang.<(left, right) == false
    end
  end

  describe "=/=/2" do
    test "atom == atom" do
      assert :erlang."=/="(:a, :a) == false
    end

    test "float == float" do
      assert :erlang."=/="(1.0, 1.0) == false
    end

    test "negative zero float == positive zero float" do
      left = wrap_term(-0.0)
      right = wrap_term(+0.0)

      assert :erlang."=/="(left, right) == true
    end

    test "float == integer" do
      assert :erlang."=/="(1.0, 1) == true
    end

    test "integer == float" do
      assert :erlang."=/="(1, 1.0) == true
    end

    test "integer == integer" do
      assert :erlang."=/="(1, 1) == false
    end

    test "pid == pid" do
      left_pid = pid("0.11.222")
      right_pid = pid("0.11.222")

      assert :erlang."=/="(left_pid, right_pid) == false
    end

    test "tuple == tuple" do
      assert :erlang."=/="({1, 2, 3}, {1, 2, 3}) == false
    end

    test "atom < atom" do
      assert :erlang."=/="(:a, :b) == true
    end

    test "float < atom (always)" do
      assert :erlang."=/="(1.0, :a) == true
    end

    test "float < float" do
      assert :erlang."=/="(1.0, 2.0) == true
    end

    test "float < integer" do
      assert :erlang."=/="(1.0, 2) == true
    end

    test "integer < atom (always)" do
      assert :erlang."=/="(1, :a) == true
    end

    test "integer < float" do
      assert :erlang."=/="(1, 2.0) == true
    end

    test "integer < integer" do
      assert :erlang."=/="(1, 2) == true
    end

    test "pid < pid" do
      left_pid = pid("0.11.111")
      right_pid = pid("0.11.112")

      assert :erlang."=/="(left_pid, right_pid) == true
    end

    test "pid < tuple (always)" do
      pid = pid("0.11.111")
      assert :erlang."=/="(pid, {1, 2}) == true
    end

    test "tuple < tuple" do
      assert :erlang."=/="({1, 2}, {1, 2, 3}) == true
    end

    test "atom > atom" do
      assert :erlang."=/="(:b, :a) == true
    end

    test "float > float" do
      assert :erlang."=/="(2.0, 1.0) == true
    end

    test "float > integer" do
      assert :erlang."=/="(2.0, 1) == true
    end

    test "integer > float" do
      assert :erlang."=/="(2, 1.0) == true
    end

    test "integer > integer" do
      assert :erlang."=/="(2, 1) == true
    end

    test "pid > pid" do
      left_pid = pid("0.11.112")
      right_pid = pid("0.11.111")

      assert :erlang."=/="(left_pid, right_pid) == true
    end

    test "tuple > tuple" do
      assert :erlang."=/="({1, 2, 3}, {1, 2}) == true
    end

    test "map == map" do
      assert :erlang."=/="(%{a: 1, b: 2}, %{a: 1, b: 2}) == false
    end

    test "map is a subset of the other map" do
      assert :erlang."=/="(%{a: 1}, %{a: 1, b: 2}) == true
    end

    test "map is a superset of the other map" do
      assert :erlang."=/="(%{a: 1, b: 2}, %{a: 1}) == true
    end

    test "maps of the same size with different keys" do
      assert :erlang."=/="(%{a: 1}, %{b: 1}) == true
    end

    test "empty map == non-empty map" do
      assert :erlang."=/="(%{}, %{a: 1}) == true
    end

    # TODO: reference, function, port, list, bitstring
  end

  describe "=:=/2" do
    test "atom == atom" do
      assert :erlang."=:="(:a, :a) == true
    end

    test "float == float" do
      assert :erlang."=:="(1.0, 1.0) == true
    end

    test "negative zero float == positive zero float" do
      left = wrap_term(-0.0)
      right = wrap_term(+0.0)

      assert :erlang."=:="(left, right) == false
    end

    test "float == integer" do
      assert :erlang."=:="(1.0, 1) == false
    end

    test "integer == float" do
      assert :erlang."=:="(1, 1.0) == false
    end

    test "integer == integer" do
      assert :erlang."=:="(1, 1) == true
    end

    test "pid == pid" do
      left_pid = pid("0.11.222")
      right_pid = pid("0.11.222")

      assert :erlang."=:="(left_pid, right_pid) == true
    end

    test "tuple == tuple" do
      assert :erlang."=:="({1, 2, 3}, {1, 2, 3}) == true
    end

    test "atom < atom" do
      assert :erlang."=:="(:a, :b) == false
    end

    test "float < atom (always)" do
      assert :erlang."=:="(1.0, :a) == false
    end

    test "float < float" do
      assert :erlang."=:="(1.0, 2.0) == false
    end

    test "float < integer" do
      assert :erlang."=:="(1.0, 2) == false
    end

    test "integer < atom (always)" do
      assert :erlang."=:="(1, :a) == false
    end

    test "integer < float" do
      assert :erlang."=:="(1, 2.0) == false
    end

    test "integer < integer" do
      assert :erlang."=:="(1, 2) == false
    end

    test "pid < pid" do
      left_pid = pid("0.11.111")
      right_pid = pid("0.11.112")

      assert :erlang."=:="(left_pid, right_pid) == false
    end

    test "pid < tuple (always)" do
      pid = pid("0.11.111")
      assert :erlang."=:="(pid, {1, 2}) == false
    end

    test "tuple < tuple" do
      assert :erlang."=:="({1, 2}, {1, 2, 3}) == false
    end

    test "atom > atom" do
      assert :erlang."=:="(:b, :a) == false
    end

    test "float > float" do
      assert :erlang."=:="(2.0, 1.0) == false
    end

    test "float > integer" do
      assert :erlang."=:="(2.0, 1) == false
    end

    test "integer > float" do
      assert :erlang."=:="(2, 1.0) == false
    end

    test "integer > integer" do
      assert :erlang."=:="(2, 1) == false
    end

    test "pid > pid" do
      left_pid = pid("0.11.112")
      right_pid = pid("0.11.111")

      assert :erlang."=:="(left_pid, right_pid) == false
    end

    test "tuple > tuple" do
      assert :erlang."=:="({1, 2, 3}, {1, 2}) == false
    end

    test "map == map" do
      assert :erlang."=:="(%{a: 1, b: 2}, %{a: 1, b: 2}) == true
    end

    test "map is a subset of the other map" do
      assert :erlang."=:="(%{a: 1}, %{a: 1, b: 2}) == false
    end

    test "map is a superset of the other map" do
      assert :erlang."=:="(%{a: 1, b: 2}, %{a: 1}) == false
    end

    test "maps of the same size with different keys" do
      assert :erlang."=:="(%{a: 1}, %{b: 1}) == false
    end

    test "empty map == non-empty map" do
      assert :erlang."=:="(%{}, %{a: 1}) == false
    end

    test "references that differ only by trailing zero ID words" do
      ref_1 = build_ref(:a@host, 1, [5])
      ref_2 = build_ref(:a@host, 1, [5, 0])
      ref_3 = build_ref(:a@host, 1, [5, 0, 0, 0, 0])

      assert :erlang."=:="(ref_1, ref_2) == true
      assert :erlang."=:="(ref_3, ref_1) == true
    end

    test "references that differ by a non-zero ID word" do
      ref_1 = build_ref(:a@host, 1, [5])
      ref_2 = build_ref(:a@host, 1, [0, 5])
      ref_3 = build_ref(:a@host, 1, [5, 1])

      assert :erlang."=:="(ref_1, ref_2) == false
      assert :erlang."=:="(ref_3, ref_1) == false
    end

    # TODO: reference, function, port, list, bitstring
  end

  describe "=</2" do
    test "atom == atom" do
      assert :erlang."=<"(:a, :a) == true
    end

    test "float == float" do
      assert :erlang."=<"(1.0, 1.0) == true
    end

    test "float == integer" do
      assert :erlang."=<"(1.0, 1) == true
    end

    test "integer == float" do
      assert :erlang."=<"(1, 1.0) == true
    end

    test "integer == integer" do
      assert :erlang."=<"(1, 1) == true
    end

    test "list == list" do
      left = wrap_term([1, 2])
      right = wrap_term([1, 2])

      assert :erlang."=<"(left, right) == true
    end

    test "pid == pid" do
      left_pid = pid("0.11.222")
      right_pid = pid("0.11.222")

      assert :erlang."=<"(left_pid, right_pid) == true
    end

    test "tuple == tuple" do
      assert :erlang."=<"({1, 2, 3}, {1, 2, 3}) == true
    end

    test "atom < atom" do
      left = wrap_term(:a)
      right = wrap_term(:b)

      assert :erlang."=<"(left, right) == true
    end

    test "float < atom (always)" do
      left = wrap_term(1.0)
      right = wrap_term(:a)

      assert :erlang."=<"(left, right) == true
    end

    test "float < float" do
      assert :erlang."=<"(1.0, 2.0) == true
    end

    test "float < integer" do
      assert :erlang."=<"(1.0, 2) == true
    end

    test "integer < atom (always)" do
      left = wrap_term(1)
      right = wrap_term(:a)

      assert :erlang."=<"(left, right) == true
    end

    test "integer < float" do
      assert :erlang."=<"(1, 2.0) == true
    end

    test "integer < integer" do
      assert :erlang."=<"(1, 2) == true
    end

    test "list < list" do
      left = wrap_term([1, 2])
      right = wrap_term([1, 3])

      assert :erlang."=<"(left, right) == true
    end

    test "pid < pid" do
      left_pid = pid("0.11.111")
      right_pid = pid("0.11.112")

      assert :erlang."=<"(left_pid, right_pid) == true
    end

    test "pid < tuple (always)" do
      pid = pid("0.11.111")
      assert :erlang."=<"(pid, {1, 2}) == true
    end

    test "tuple < tuple" do
      arg_1 = prevent_term_typing_violation({1, 2})
      arg_2 = prevent_term_typing_violation({1, 2, 3})

      assert :erlang."=<"(arg_1, arg_2) == true
    end

    test "atom > atom" do
      left = wrap_term(:b)
      right = wrap_term(:a)

      assert :erlang."=<"(left, right) == false
    end

    test "float > float" do
      assert :erlang."=<"(2.0, 1.0) == false
    end

    test "float > integer" do
      assert :erlang."=<"(2.0, 1) == false
    end

    test "integer > float" do
      assert :erlang."=<"(2, 1.0) == false
    end

    test "integer > integer" do
      assert :erlang."=<"(2, 1) == false
    end

    test "list > list" do
      left = wrap_term([1, 3])
      right = wrap_term([1, 2])

      assert :erlang."=<"(left, right) == false
    end

    test "pid > pid" do
      left_pid = pid("0.11.112")
      right_pid = pid("0.11.111")

      assert :erlang."=<"(left_pid, right_pid) == false
    end

    test "tuple > tuple" do
      arg_1 = prevent_term_typing_violation({1, 2, 3})
      arg_2 = prevent_term_typing_violation({1, 2})

      assert :erlang."=<"(arg_1, arg_2) == false
    end

    test "list holding an integer =< list holding a float of the same value" do
      left = wrap_term([1])
      right = wrap_term([1.0])

      assert :erlang."=<"(left, right) == true
    end

    test "map == map" do
      left = wrap_term(%{a: 1, b: 2})
      right = wrap_term(%{a: 1, b: 2})

      assert :erlang."=<"(left, right) == true
    end

    test "map < map" do
      left = wrap_term(%{a: 1})
      right = wrap_term(%{b: 1})

      assert :erlang."=<"(left, right) == true
    end

    test "map > map" do
      left = wrap_term(%{b: 1})
      right = wrap_term(%{a: 1})

      assert :erlang."=<"(left, right) == false
    end

    test "integer < map (always)" do
      left = wrap_term(1)
      right = wrap_term(%{a: 1})

      assert :erlang."=<"(left, right) == true
    end

    test "map with a -0.0 key =< map with a 0.0 key" do
      left = wrap_term(%{-0.0 => 1})
      right = wrap_term(%{0.0 => 1})

      assert :erlang."=<"(left, right) == true
    end

    test "equal tuples holding a map with function keys" do
      map = %{fn -> 1 end => 1, fn -> 2 end => 2}

      assert :erlang."=<"({map}, {map}) == true
    end

    test "atom =< function (always)" do
      left = wrap_term(:a)
      right = wrap_term(fn -> 1 end)

      assert :erlang."=<"(left, right) == true
    end

    test "reference =< function (always)" do
      left = wrap_term(make_ref())
      right = wrap_term(fn -> 1 end)

      assert :erlang."=<"(left, right) == true
    end

    test "local function =< capture (always)" do
      left = wrap_term(fn -> 1 end)
      right = wrap_term(&:lists.reverse/1)

      assert :erlang."=<"(left, right) == true
    end

    test "capture =< capture" do
      left = wrap_term(&:lists.reverse/1)
      right = wrap_term(&:lists.sort/1)

      assert :erlang."=<"(left, right) == true
    end

    # TODO: port, bitstring
  end

  describe "=</2, integers on both sides of 2^53" do
    test "2^53 - 1 vs 2^53" do
      left = wrap_term(9_007_199_254_740_991)
      right = wrap_term(9_007_199_254_740_992)

      assert :erlang."=<"(left, right) == true
    end

    test "2^53 vs 2^53 - 1" do
      left = wrap_term(9_007_199_254_740_992)
      right = wrap_term(9_007_199_254_740_991)

      assert :erlang."=<"(left, right) == false
    end

    test "-(2^53) vs -(2^53) + 1" do
      left = wrap_term(-9_007_199_254_740_992)
      right = wrap_term(-9_007_199_254_740_991)

      assert :erlang."=<"(left, right) == true
    end

    test "equal integers above 2^53" do
      left = wrap_term(1_152_921_504_606_846_976)
      right = wrap_term(1_152_921_504_606_846_976)

      assert :erlang."=<"(left, right) == true
    end
  end

  describe "==/2" do
    test "atom == atom" do
      assert :erlang.==(:a, :a) == true
    end

    test "float == float" do
      assert :erlang.==(1.0, 1.0) == true
    end

    test "negative zero float == positive zero float" do
      left = wrap_term(-0.0)
      right = wrap_term(+0.0)

      assert :erlang.==(left, right) == true
    end

    test "float == integer" do
      assert :erlang.==(1.0, 1) == true
    end

    test "integer == float" do
      assert :erlang.==(1, 1.0) == true
    end

    test "integer == integer" do
      assert :erlang.==(1, 1) == true
    end

    test "pid == pid" do
      left_pid = pid("0.11.222")
      right_pid = pid("0.11.222")

      assert :erlang.==(left_pid, right_pid) == true
    end

    test "tuple == tuple" do
      assert :erlang.==({1, 2, 3}, {1, 2, 3}) == true
    end

    test "atom < atom" do
      assert :erlang.==(:a, :b) == false
    end

    test "float < atom (always)" do
      assert :erlang.==(1.0, :a) == false
    end

    test "float < float" do
      assert :erlang.==(1.0, 2.0) == false
    end

    test "float < integer" do
      assert :erlang.==(1.0, 2) == false
    end

    test "integer < atom (always)" do
      assert :erlang.==(1, :a) == false
    end

    test "integer < float" do
      assert :erlang.==(1, 2.0) == false
    end

    test "integer < integer" do
      assert :erlang.==(1, 2) == false
    end

    test "pid < pid" do
      left_pid = pid("0.11.111")
      right_pid = pid("0.11.112")

      assert :erlang.==(left_pid, right_pid) == false
    end

    test "pid < tuple (always)" do
      pid = pid("0.11.111")
      assert :erlang.==(pid, {1, 2}) == false
    end

    test "tuple < tuple" do
      assert :erlang.==({1, 2}, {1, 2, 3}) == false
    end

    test "atom > atom" do
      assert :erlang.==(:b, :a) == false
    end

    test "float > float" do
      assert :erlang.==(2.0, 1.0) == false
    end

    test "float > integer" do
      assert :erlang.==(2.0, 1) == false
    end

    test "integer > float" do
      assert :erlang.==(2, 1.0) == false
    end

    test "integer > integer" do
      assert :erlang.==(2, 1) == false
    end

    test "pid > pid" do
      left_pid = pid("0.11.112")
      right_pid = pid("0.11.111")

      assert :erlang.==(left_pid, right_pid) == false
    end

    test "tuple > tuple" do
      assert :erlang.==({1, 2, 3}, {1, 2}) == false
    end

    test "map == map" do
      assert :erlang.==(%{a: 1, b: 2}, %{a: 1, b: 2}) == true
    end

    test "map is a subset of the other map" do
      assert :erlang.==(%{a: 1}, %{a: 1, b: 2}) == false
    end

    test "map is a superset of the other map" do
      assert :erlang.==(%{a: 1, b: 2}, %{a: 1}) == false
    end

    test "maps of the same size with different keys" do
      assert :erlang.==(%{a: 1}, %{b: 1}) == false
    end

    test "empty map == non-empty map" do
      assert :erlang.==(%{}, %{a: 1}) == false
    end

    test "list holding an integer == list holding a float of the same value" do
      assert :erlang.==([1], [1.0]) == true
    end

    test "list holding an integer == list holding a float of a different value" do
      assert :erlang.==([1], [2.0]) == false
    end

    test "nested lists holding an integer and a float of the same value" do
      assert :erlang.==([[1]], [[1.0]]) == true
    end

    test "tuple holding an integer == tuple holding a float of the same value" do
      assert :erlang.==({1}, {1.0}) == true
    end

    test "map value that is an integer == map value that is a float of the same value" do
      assert :erlang.==(%{a: 1}, %{a: 1.0}) == true
    end

    test "map keys that are an integer and a float of the same value" do
      assert :erlang.==(%{1 => :x}, %{1.0 => :x}) == false
    end

    test "references that differ only by trailing zero ID words" do
      ref_1 = build_ref(:a@host, 1, [5])
      ref_2 = build_ref(:a@host, 1, [5, 0])
      ref_3 = build_ref(:a@host, 1, [5, 0, 0, 0, 0])

      assert :erlang.==(ref_1, ref_2) == true
      assert :erlang.==(ref_3, ref_1) == true
    end

    test "references that differ by a non-zero ID word" do
      ref_1 = build_ref(:a@host, 1, [5])
      ref_2 = build_ref(:a@host, 1, [0, 5])
      ref_3 = build_ref(:a@host, 1, [5, 1])

      assert :erlang.==(ref_1, ref_2) == false
      assert :erlang.==(ref_3, ref_1) == false
    end

    # TODO: reference, function, port, bitstring
  end

  describe ">/2" do
    test "atom == atom" do
      assert :erlang.>(:a, :a) == false
    end

    test "float == float" do
      assert :erlang.>(1.0, 1.0) == false
    end

    test "float == integer" do
      assert :erlang.>(1.0, 1) == false
    end

    test "integer == float" do
      assert :erlang.>(1, 1.0) == false
    end

    test "integer == integer" do
      assert :erlang.>(1, 1) == false
    end

    test "list == list" do
      left = wrap_term([1, 2])
      right = wrap_term([1, 2])

      assert :erlang.>(left, right) == false
    end

    test "pid == pid" do
      left_pid = pid("0.11.222")
      right_pid = pid("0.11.222")

      assert :erlang.>(left_pid, right_pid) == false
    end

    test "tuple == tuple" do
      assert :erlang.>({1, 2, 3}, {1, 2, 3}) == false
    end

    test "atom < atom" do
      left = wrap_term(:a)
      right = wrap_term(:b)

      assert :erlang.>(left, right) == false
    end

    test "float < atom (always)" do
      left = wrap_term(1.0)
      right = wrap_term(:a)

      assert :erlang.>(left, right) == false
    end

    test "float < float" do
      assert :erlang.>(1.0, 2.0) == false
    end

    test "float < integer" do
      assert :erlang.>(1.0, 2) == false
    end

    test "integer < atom (always)" do
      left = wrap_term(1)
      right = wrap_term(:a)

      assert :erlang.>(left, right) == false
    end

    test "integer < float" do
      assert :erlang.>(1, 2.0) == false
    end

    test "integer < integer" do
      assert :erlang.>(1, 2) == false
    end

    test "list < list" do
      left = wrap_term([1, 2])
      right = wrap_term([1, 3])

      assert :erlang.>(left, right) == false
    end

    test "pid < pid" do
      left_pid = pid("0.11.111")
      right_pid = pid("0.11.112")

      assert :erlang.>(left_pid, right_pid) == false
    end

    test "pid < tuple (always)" do
      pid = pid("0.11.111")
      assert :erlang.>(pid, {1, 2}) == false
    end

    test "tuple < tuple" do
      arg_1 = prevent_term_typing_violation({1, 2})
      arg_2 = prevent_term_typing_violation({1, 2, 3})

      assert :erlang.>(arg_1, arg_2) == false
    end

    test "atom > atom" do
      left = wrap_term(:b)
      right = wrap_term(:a)

      assert :erlang.>(left, right) == true
    end

    test "float > float" do
      assert :erlang.>(2.0, 1.0) == true
    end

    test "float > integer" do
      assert :erlang.>(2.0, 1) == true
    end

    test "integer > float" do
      assert :erlang.>(2, 1.0) == true
    end

    test "integer > integer" do
      assert :erlang.>(2, 1) == true
    end

    test "list > list" do
      left = wrap_term([1, 3])
      right = wrap_term([1, 2])

      assert :erlang.>(left, right) == true
    end

    test "pid > pid" do
      left_pid = pid("0.11.112")
      right_pid = pid("0.11.111")

      assert :erlang.>(left_pid, right_pid) == true
    end

    test "tuple > tuple" do
      arg_1 = prevent_term_typing_violation({1, 2, 3})
      arg_2 = prevent_term_typing_violation({1, 2})

      assert :erlang.>(arg_1, arg_2) == true
    end

    test "map == map" do
      left = wrap_term(%{a: 1, b: 2})
      right = wrap_term(%{a: 1, b: 2})

      assert :erlang.>(left, right) == false
    end

    test "map < map" do
      left = wrap_term(%{a: 1})
      right = wrap_term(%{b: 1})

      assert :erlang.>(left, right) == false
    end

    test "map > map" do
      left = wrap_term(%{b: 1})
      right = wrap_term(%{a: 1})

      assert :erlang.>(left, right) == true
    end

    test "integer < map (always)" do
      left = wrap_term(1)
      right = wrap_term(%{a: 1})

      assert :erlang.>(left, right) == false
    end

    test "function > atom (always)" do
      left = wrap_term(fn -> 1 end)
      right = wrap_term(:a)

      assert :erlang.>(left, right) == true
    end

    test "function > reference (always)" do
      left = wrap_term(fn -> 1 end)
      right = wrap_term(make_ref())

      assert :erlang.>(left, right) == true
    end

    test "capture > local function (always)" do
      left = wrap_term(&:lists.reverse/1)
      right = wrap_term(fn -> 1 end)

      assert :erlang.>(left, right) == true
    end

    test "capture > capture" do
      left = wrap_term(&:lists.sort/1)
      right = wrap_term(&:lists.reverse/1)

      assert :erlang.>(left, right) == true
    end

    # TODO: port, list, bitstring
  end

  describe ">/2, integers on both sides of 2^53" do
    test "2^53 - 1 vs 2^53" do
      left = wrap_term(9_007_199_254_740_991)
      right = wrap_term(9_007_199_254_740_992)

      assert :erlang.>(left, right) == false
    end

    test "2^53 vs 2^53 - 1" do
      left = wrap_term(9_007_199_254_740_992)
      right = wrap_term(9_007_199_254_740_991)

      assert :erlang.>(left, right) == true
    end

    test "-(2^53) vs -(2^53) + 1" do
      left = wrap_term(-9_007_199_254_740_992)
      right = wrap_term(-9_007_199_254_740_991)

      assert :erlang.>(left, right) == false
    end

    test "equal integers above 2^53" do
      left = wrap_term(1_152_921_504_606_846_976)
      right = wrap_term(1_152_921_504_606_846_976)

      assert :erlang.>(left, right) == false
    end
  end

  describe ">=/2" do
    test "atom == atom" do
      assert :erlang.>=(:a, :a) == true
    end

    test "float == float" do
      assert :erlang.>=(1.0, 1.0) == true
    end

    test "float == integer" do
      assert :erlang.>=(1.0, 1) == true
    end

    test "integer == float" do
      assert :erlang.>=(1, 1.0) == true
    end

    test "integer == integer" do
      assert :erlang.>=(1, 1) == true
    end

    test "list == list" do
      left = wrap_term([1, 2])
      right = wrap_term([1, 2])

      assert :erlang.>=(left, right) == true
    end

    test "pid == pid" do
      left_pid = pid("0.11.222")
      right_pid = pid("0.11.222")

      assert :erlang.>=(left_pid, right_pid) == true
    end

    test "tuple == tuple" do
      assert :erlang.>=({1, 2, 3}, {1, 2, 3}) == true
    end

    test "atom < atom" do
      left = wrap_term(:a)
      right = wrap_term(:b)

      assert :erlang.>=(left, right) == false
    end

    test "float < atom (always)" do
      left = wrap_term(1.0)
      right = wrap_term(:a)

      assert :erlang.>=(left, right) == false
    end

    test "float < float" do
      assert :erlang.>=(1.0, 2.0) == false
    end

    test "float < integer" do
      assert :erlang.>=(1.0, 2) == false
    end

    test "integer < atom (always)" do
      left = wrap_term(1)
      right = wrap_term(:a)

      assert :erlang.>=(left, right) == false
    end

    test "integer < float" do
      assert :erlang.>=(1, 2.0) == false
    end

    test "integer < integer" do
      assert :erlang.>=(1, 2) == false
    end

    test "list < list" do
      left = wrap_term([1, 2])
      right = wrap_term([1, 3])

      assert :erlang.>=(left, right) == false
    end

    test "pid < pid" do
      left_pid = pid("0.11.111")
      right_pid = pid("0.11.112")

      assert :erlang.>=(left_pid, right_pid) == false
    end

    test "pid < tuple (always)" do
      pid = pid("0.11.111")
      assert :erlang.>=(pid, {1, 2}) == false
    end

    test "tuple < tuple" do
      arg_1 = prevent_term_typing_violation({1, 2})
      arg_2 = prevent_term_typing_violation({1, 2, 3})

      assert :erlang.>=(arg_1, arg_2) == false
    end

    test "atom > atom" do
      left = wrap_term(:b)
      right = wrap_term(:a)

      assert :erlang.>=(left, right) == true
    end

    test "float > float" do
      assert :erlang.>=(2.0, 1.0) == true
    end

    test "float > integer" do
      assert :erlang.>=(2.0, 1) == true
    end

    test "integer > float" do
      assert :erlang.>=(2, 1.0) == true
    end

    test "integer > integer" do
      assert :erlang.>=(2, 1) == true
    end

    test "list > list" do
      left = wrap_term([1, 3])
      right = wrap_term([1, 2])

      assert :erlang.>=(left, right) == true
    end

    test "pid > pid" do
      left_pid = pid("0.11.112")
      right_pid = pid("0.11.111")

      assert :erlang.>=(left_pid, right_pid) == true
    end

    test "tuple > tuple" do
      arg_1 = prevent_term_typing_violation({1, 2, 3})
      arg_2 = prevent_term_typing_violation({1, 2})

      assert :erlang.>=(arg_1, arg_2) == true
    end

    test "list holding an integer >= list holding a float of the same value" do
      left = wrap_term([1])
      right = wrap_term([1.0])

      assert :erlang.>=(left, right) == true
    end

    test "map == map" do
      left = wrap_term(%{a: 1, b: 2})
      right = wrap_term(%{a: 1, b: 2})

      assert :erlang.>=(left, right) == true
    end

    test "map < map" do
      left = wrap_term(%{a: 1})
      right = wrap_term(%{b: 1})

      assert :erlang.>=(left, right) == false
    end

    test "map > map" do
      left = wrap_term(%{b: 1})
      right = wrap_term(%{a: 1})

      assert :erlang.>=(left, right) == true
    end

    test "integer < map (always)" do
      left = wrap_term(1)
      right = wrap_term(%{a: 1})

      assert :erlang.>=(left, right) == false
    end

    test "map with a -0.0 key >= map with a 0.0 key" do
      left = wrap_term(%{-0.0 => 1})
      right = wrap_term(%{0.0 => 1})

      assert :erlang.>=(left, right) == false
    end

    test "equal tuples holding a map with function keys" do
      map = %{fn -> 1 end => 1, fn -> 2 end => 2}

      assert :erlang.>=({map}, {map}) == true
    end

    test "function >= atom (always)" do
      left = wrap_term(fn -> 1 end)
      right = wrap_term(:a)

      assert :erlang.>=(left, right) == true
    end

    test "function >= reference (always)" do
      left = wrap_term(fn -> 1 end)
      right = wrap_term(make_ref())

      assert :erlang.>=(left, right) == true
    end

    test "capture >= local function (always)" do
      left = wrap_term(&:lists.reverse/1)
      right = wrap_term(fn -> 1 end)

      assert :erlang.>=(left, right) == true
    end

    test "capture >= capture" do
      left = wrap_term(&:lists.sort/1)
      right = wrap_term(&:lists.reverse/1)

      assert :erlang.>=(left, right) == true
    end

    # TODO: port, bitstring
  end

  describe ">=/2, integers on both sides of 2^53" do
    test "2^53 - 1 vs 2^53" do
      left = wrap_term(9_007_199_254_740_991)
      right = wrap_term(9_007_199_254_740_992)

      assert :erlang.>=(left, right) == false
    end

    test "2^53 vs 2^53 - 1" do
      left = wrap_term(9_007_199_254_740_992)
      right = wrap_term(9_007_199_254_740_991)

      assert :erlang.>=(left, right) == true
    end

    test "-(2^53) vs -(2^53) + 1" do
      left = wrap_term(-9_007_199_254_740_992)
      right = wrap_term(-9_007_199_254_740_991)

      assert :erlang.>=(left, right) == false
    end

    test "equal integers above 2^53" do
      left = wrap_term(1_152_921_504_606_846_976)
      right = wrap_term(1_152_921_504_606_846_976)

      assert :erlang.>=(left, right) == true
    end
  end

  describe "abs/1" do
    test "positive float" do
      assert :erlang.abs(1.23) == 1.23
    end

    test "negative float" do
      assert :erlang.abs(-1.23) == 1.23
    end

    test "zero float" do
      assert :erlang.abs(0.0) == 0.0
    end

    test "positive integer" do
      assert :erlang.abs(123) == 123
    end

    test "negative integer" do
      assert :erlang.abs(-123) == 123
    end

    test "zero integer" do
      assert :erlang.abs(0) == 0
    end

    test "integer at -2^53" do
      assert :erlang.abs(-9_007_199_254_740_992) === 9_007_199_254_740_992
    end

    test "large positive integer" do
      assert :erlang.abs(123_456_789_012_345_678_901_234_567_890) ==
               123_456_789_012_345_678_901_234_567_890
    end

    test "large negative integer" do
      assert :erlang.abs(-123_456_789_012_345_678_901_234_567_890) ==
               123_456_789_012_345_678_901_234_567_890
    end

    test "raises ArgumentError if the argument is not a number" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:erlang, :abs, [:abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.abs(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :abs, [:abc], @erts_info}
    end
  end

  describe "adler32/1" do
    test "sums iodata" do
      cases = [
        {"Wikipedia", 300_286_872},
        {"", 1},
        {[], 1},
        {["he", [?l, ["lo"]], ?\s | "world"], 436_929_629},
        {for(i <- 0..9_999, into: <<>>, do: <<rem(i, 251)>>), 3_514_368_882},
        {String.duplicate(<<255>>, 10_000), 3_055_807_275}
      ]

      for {data, checksum} <- cases do
        assert :erlang.adler32(data) == checksum
      end
    end

    test "raises ArgumentError if the argument is not iodata" do
      for data <- [:abc, <<5::3>>, [<<5::3>>], [256], ["a" | 1]] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not an iodata term"),
                     {:erlang, :adler32, [data]}
      end
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.adler32(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :adler32, [:abc], @erts_info}
    end
  end

  describe "adler32/2" do
    test "goes on from the start sum" do
      start = :erlang.adler32("Wiki")

      cases = [
        {start, "pedia", 300_286_872},
        {start, ["pe", "dia"], 300_286_872},
        {5, "abc", 39_387_435},
        {5, "", 5},
        {0, [], 0}
      ]

      for {start_sum, data, checksum} <- cases do
        assert :erlang.adler32(start_sum, data) == checksum
      end
    end

    # Data made of nothing but 1-byte pieces isn't tested here, as its result depends on the zlib the
    # BEAM is linked against when the high half of the start sum is over 65520.
    test "reduces a start sum with halves over 65520, unless the data is a list with nothing in it" do
      cases = [
        {4_294_967_295, "abc", 42_074_420},
        {4_294_967_295, String.duplicate(<<255>>, 10_000), 2_988_436_280},
        {4_294_967_280, [], 4_294_967_280},
        {4_294_967_280, [[]], 4_294_967_280},
        {4_294_967_280, "", 983_024},
        {4_294_967_280, [""], 983_024},
        {4_294_967_280, [[""]], 983_024},
        {4_294_967_280, [[] | ""], 983_024}
      ]

      for {start, data, checksum} <- cases do
        assert :erlang.adler32(start, data) == checksum
      end
    end

    test "raises ArgumentError if an argument is invalid" do
      cases = [
        {-1, "a", [{1, "out of range"}]},
        {4_294_967_296, "a", [{1, "out of range"}]},
        {1.0, "a", [{1, "not an integer"}]},
        {1, :abc, [{2, "not an iodata term"}]},
        {-1, :abc, [{1, "out of range"}, {2, "not an iodata term"}]}
      ]

      for {start, data, errors} <- cases do
        assert_error ArgumentError,
                     build_multi_argument_error_msg(errors),
                     {:erlang, :adler32, [start, data]}
      end
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.adler32(1, arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :adler32, [1, :abc], @erts_info}
    end
  end

  describe "adler32_combine/3" do
    test "gives the sum of the joined data" do
      first = String.duplicate("abc", 5_000)
      second = String.duplicate("xyz", 30_000)

      first_sum = :erlang.adler32(first)
      second_sum = :erlang.adler32(second)

      assert :erlang.adler32_combine(first_sum, second_sum, 90_000) ==
               :erlang.adler32(first <> second)
    end

    test "combines any 32-bit integers" do
      cases = [
        {5, 7, 0, 5},
        {4_294_967_295, 4_294_967_295, 0, 4_294_967_295},
        {4_294_967_295, 4_294_967_295, 1, 2_686_988},
        {4_294_967_280, 4_294_967_260, 1, 786_394},
        {4_294_967_295, 4_294_967_295, 4_294_967_295, 192_741_388},
        {1, 4_294_967_295, 1, 917_518}
      ]

      for {first, second, size, checksum} <- cases do
        assert :erlang.adler32_combine(first, second, size) == checksum
      end
    end

    test "raises ArgumentError if an argument is invalid" do
      invalid = [
        {-1, "out of range"},
        {4_294_967_296, "out of range"},
        {1.0, "not an integer"}
      ]

      for {term, message} <- invalid do
        assert_error ArgumentError,
                     build_argument_error_msg(1, message),
                     {:erlang, :adler32_combine, [term, 1, 1]}

        assert_error ArgumentError,
                     build_argument_error_msg(2, message),
                     {:erlang, :adler32_combine, [1, term, 1]}
      end

      assert_error ArgumentError,
                   build_argument_error_msg(3, "out of range"),
                   {:erlang, :adler32_combine, [1, 1, -1]}

      assert_error ArgumentError,
                   build_argument_error_msg(3, "not an integer"),
                   {:erlang, :adler32_combine, [1, 1, 1.0]}

      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :adler32_combine, [1, 1, 4_294_967_296]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.adler32_combine(1, 2, arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :adler32_combine, [1, 2, :abc], @erts_info}
    end
  end

  describe "alias/1" do
    # Sends two messages to an alias made with the options, and returns how many of them came.
    defp count_delivered(opts) do
      ref = :erlang.alias(opts)
      send(ref, {ref, 1})
      send(ref, {ref, 2})

      # A process's signals to itself keep their order, so the ones to the alias are handled by now.
      send(self(), {ref, :done})

      count_until_done(ref, 0)
    end

    defp count_until_done(ref, count) do
      receive do
        {^ref, :done} -> count
        {^ref, _number} -> count_until_done(ref, count + 1)
      end
    end

    test "returns a new reference each time" do
      ref_1 = :erlang.alias([])
      ref_2 = :erlang.alias([])

      assert is_reference(ref_1)
      refute ref_1 == ref_2
    end

    test "makes an alias that takes any number of messages by default" do
      assert count_delivered([]) == 2
    end

    test "explicit_unalias" do
      assert count_delivered([:explicit_unalias]) == 2
    end

    test "reply makes an alias that takes one message" do
      assert count_delivered([:reply]) == 1
    end

    test "the last one of explicit_unalias and reply wins" do
      assert count_delivered([:reply, :explicit_unalias]) == 2
      assert count_delivered([:explicit_unalias, :reply]) == 1
    end

    test "priority goes with either mode" do
      assert count_delivered([:priority]) == 2
      assert count_delivered([:reply, :priority]) == 1
    end

    test "raises ArgumentError if an option is invalid" do
      for option <- [:a, :demonitor, {:alias, :reply}, 1] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid option in list"),
                     {:erlang, :alias, [[:reply, option]]}
      end
    end

    test "raises ArgumentError if the argument is not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list"),
                   {:erlang, :alias, [:a]}
    end

    test "raises ArgumentError if the argument is an improper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a proper list"),
                   {:erlang, :alias, [[:reply | :a]]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:a)

      top_frame =
        try do
          :erlang.alias(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :alias, [:a], @erts_info}
    end
  end

  describe "and/2" do
    test "true and true" do
      assert apply(:erlang, :and, wrap_term([true, true])) == true
    end

    test "true and false" do
      assert apply(:erlang, :and, wrap_term([true, false])) == false
    end

    test "false and true" do
      assert apply(:erlang, :and, wrap_term([false, true])) == false
    end

    test "false and false" do
      assert apply(:erlang, :and, wrap_term([false, false])) == false
    end

    test "raises ArgumentError if the first argument is not a boolean" do
      assert_error ArgumentError, "argument error", {:erlang, :and, [:abc, true]}
    end

    test "raises ArgumentError if the second argument is not a boolean" do
      assert_error ArgumentError, "argument error", {:erlang, :and, [true, :abc]}
    end

    test "raises ArgumentError if the first argument decides the result but the second is not a boolean" do
      assert_error ArgumentError, "argument error", {:erlang, :and, [false, 1]}
    end

    test "error frame carries args and error_info" do
      module = wrap_term(:erlang)

      top_frame =
        try do
          module.and(1, true)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :and, [1, true], @erts_info}
    end
  end

  describe "append_element/2" do
    test "appends an element to an empty tuple" do
      assert :erlang.append_element({}, 1) == {1}
    end

    test "appends an element to a single-element tuple" do
      assert :erlang.append_element({1}, 2) == {1, 2}
    end

    test "appends an element to a tuple with multiple elements" do
      assert :erlang.append_element({:one, :two}, :three) == {:one, :two, :three}
    end

    test "raises ArgumentError if the first argument is not a tuple" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a tuple"),
                   {:erlang, :append_element, [:abc, 1]}
    end

    test "appends an element when the result has the max tuple size" do
      tuple = :erlang.make_tuple(16_777_214, :a)

      assert tuple_size(:erlang.append_element(tuple, :b)) == 16_777_215
    end

    test "raises ArgumentError if the result would be past the max tuple size" do
      tuple = :erlang.make_tuple(16_777_215, :a)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a tuple"),
                   {:erlang, :append_element, [tuple, :b]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.append_element(arg, :x)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :append_element, [:abc, :x], @erts_info}
    end
  end

  describe "apply/2" do
    setup do
      [
        fun_no_args: fn -> 42 end,
        fun_single_arg: fn x -> x + 10 end,
        fun_multiple_args: fn a, b -> a + b end
      ]
    end

    test "calls anonymous function with no arguments", %{fun_no_args: fun} do
      assert :erlang.apply(fun, []) == 42
    end

    test "calls anonymous function with a single argument", %{fun_single_arg: fun} do
      assert :erlang.apply(fun, [5]) == 15
    end

    test "calls anonymous function with multiple arguments", %{fun_multiple_args: fun} do
      assert :erlang.apply(fun, [1, 2]) == 3
    end

    test "raises BadFunctionError if the first argument is not a function" do
      fun = prevent_term_typing_violation(:not_a_function)

      assert_error BadFunctionError,
                   build_bad_function_error_msg(:not_a_function),
                   fn -> :erlang.apply(fun, []) end
    end

    test "raises ArgumentError if the second argument is not a list", %{fun_no_args: fun} do
      args = prevent_term_typing_violation(:not_a_list)

      assert_error ArgumentError,
                   "argument error",
                   fn -> :erlang.apply(fun, args) end
    end

    test "raises ArgumentError if the second argument is not a proper list", %{
      fun_multiple_args: fun
    } do
      args = prevent_term_typing_violation([1 | 2])

      assert_error ArgumentError,
                   "argument error",
                   fn -> :erlang.apply(fun, args) end
    end

    test "raises ArgumentError if both arguments are invalid" do
      fun = prevent_term_typing_violation(:not_a_function)

      for args <- [:bad, [1 | 2]] do
        args = prevent_term_typing_violation(args)

        assert_error ArgumentError,
                     "argument error",
                     fn -> :erlang.apply(fun, args) end
      end
    end

    test "raises BadArityError if arity doesn't match", %{fun_multiple_args: fun} do
      expected_msg = build_bad_arity_error_msg(fun, [1])

      assert_error BadArityError, expected_msg, fn -> :erlang.apply(fun, [1]) end
    end

    test "raises BadArityError if there are 1022 arguments", %{fun_no_args: fun} do
      args = List.duplicate(1, 1_022)
      expected_msg = build_bad_arity_error_msg(fun, args)

      assert_error BadArityError, expected_msg, fn -> :erlang.apply(fun, args) end
    end

    test "raises SystemLimitError if there are 1023 arguments", %{fun_no_args: fun} do
      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :apply, [fun, List.duplicate(1, 1_023)]}
    end

    test "raises ArgumentError if an improper list has 1022 elements before the tail", %{
      fun_no_args: fun
    } do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :apply, [fun, List.duplicate(1, 1_022) ++ 1]}
    end

    test "raises SystemLimitError if an improper list has 1023 elements before the tail", %{
      fun_no_args: fun
    } do
      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :apply, [fun, List.duplicate(1, 1_023) ++ 1]}
    end

    test "raises SystemLimitError if the first argument is not a function and there are 1023 arguments" do
      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :apply, [:a, List.duplicate(1, 1_023)]}
    end

    test "error frame carries args and error_info for too many arguments" do
      fun = wrap_term(:a)
      args = List.duplicate(1, 1_023)

      top_frame =
        try do
          :erlang.apply(fun, args)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :apply, [:a, args], @erts_info}
    end
  end

  describe "apply/3" do
    test "invokes a function with no params" do
      assert :erlang.apply(Module1, :fun_0, []) == 123
    end

    test "invokes a function with a single param" do
      assert :erlang.apply(Module1, :fun_1, [9]) == 109
    end

    test "invokes a function with multiple params" do
      assert :erlang.apply(Module1, :fun_2, [3, 4]) == 7
    end

    test "raises ArgumentError if the first argument is not an atom" do
      expected_msg =
        "you attempted to apply a function named :fun_0 on 123. If you are using Kernel.apply/3, make sure the module is an atom. If you are using the dot syntax, such as module.function(), make sure the left-hand side of the dot is an atom representing a module"

      assert_error ArgumentError, expected_msg, fn ->
        123
        |> wrap_term()
        |> :erlang.apply(:fun_0, [])
      end
    end

    test "raises ArgumentError if the first argument is not an atom and the args list is not empty" do
      expected_msg =
        "you attempted to apply a function on 123. Modules (the first argument of apply) must always be an atom"

      assert_error ArgumentError, expected_msg, fn ->
        123
        |> wrap_term()
        |> :erlang.apply(:fun_0, [1, 2])
      end
    end

    test "raises ArgumentError if the first argument is a map with an anonymous function under the function name" do
      expected_msg =
        "you attempted to apply a function named :my_fun on a map/struct. If you are using Kernel.apply/3, make sure the module is an atom. If you are trying to invoke an anonymous function in a map/struct, add a dot between the function name and the parenthesis: map.my_fun.()"

      assert_error ArgumentError, expected_msg, fn ->
        %{my_fun: fn -> 123 end}
        |> wrap_term()
        |> :erlang.apply(:my_fun, [])
      end
    end

    test "raises ArgumentError if the first argument is a map with a non-function value under the function name" do
      expected_msg =
        "you attempted to apply a function named :my_fun on a map/struct. If you are using Kernel.apply/3, make sure the module is an atom. If you are using the dot syntax, ensure there are no parentheses after the field name, such as map.my_fun"

      assert_error ArgumentError, expected_msg, fn ->
        %{my_fun: 123}
        |> wrap_term()
        |> :erlang.apply(:my_fun, [])
      end
    end

    test "raises ArgumentError if the second argument is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an atom"),
                   {:erlang, :apply, [Module1, 123, []]}
    end

    test "raises ArgumentError if the third argument is not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a list"),
                   {:erlang, :apply, [Module1, :fun_0, 123]}
    end

    test "raises ArgumentError if the third argument is not a proper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a proper list"),
                   {:erlang, :apply, [Module1, :fun_2, [1 | 2]]}
    end

    test "raises UndefinedFunctionError if the module doesn't exist" do
      expected_msg =
        build_undefined_function_error_msg({NonexistentModule, :fun_2, 2}, [], false)

      assert_error UndefinedFunctionError, expected_msg, fn ->
        :erlang.apply(NonexistentModule, :fun_2, [1, 2])
      end
    end

    test "raises UndefinedFunctionError if the function doesn't exist" do
      expected_msg = build_undefined_function_error_msg({Module1, :nonexistent_fun, 2})

      assert_error UndefinedFunctionError, expected_msg, fn ->
        :erlang.apply(Module1, :nonexistent_fun, [1, 2])
      end
    end

    test "raises UndefinedFunctionError if there are 1023 arguments" do
      expected_msg =
        build_undefined_function_error_msg({NonexistentModule, :fun_0, 1_023}, [], false)

      assert_error UndefinedFunctionError, expected_msg, fn ->
        :erlang.apply(NonexistentModule, :fun_0, List.duplicate(1, 1_023))
      end
    end

    test "raises SystemLimitError if there are 1024 arguments" do
      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :apply, [Module1, :fun_0, List.duplicate(1, 1_024)]}
    end

    test "raises ArgumentError if an improper list has 1023 elements before the tail" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a proper list"),
                   {:erlang, :apply, [Module1, :fun_0, List.duplicate(1, 1_023) ++ 1]}
    end

    test "raises SystemLimitError if an improper list has 1024 elements before the tail" do
      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :apply, [Module1, :fun_0, List.duplicate(1, 1_024) ++ 1]}
    end

    test "raises ArgumentError if the first argument is not an atom and there are 1024 arguments" do
      expected_msg =
        "you attempted to apply a function on 123. Modules (the first argument of apply) must always be an atom"

      assert_error ArgumentError,
                   expected_msg,
                   {:erlang, :apply, [123, :fun_0, List.duplicate(1, 1_024)]}
    end

    test "raises ArgumentError if the second argument is not an atom and there are 1024 arguments" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an atom"),
                   {:erlang, :apply, [Module1, 123, List.duplicate(1, 1_024)]}
    end

    test "error frame carries args and error_info for too many arguments" do
      args = List.duplicate(1, 1_024)

      top_frame =
        try do
          :erlang.apply(Module1, :fun_0, args)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :apply, [Module1, :fun_0, args], @erts_info}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:bad)

      top_frame =
        try do
          :erlang.apply(:m, :f, arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :apply, [:m, :f, :bad], @erts_info}
    end
  end

  describe "atom_to_binary/2" do
    test "utf8 encoding" do
      assert :erlang.atom_to_binary(:全息图, :utf8) == "全息图"
    end

    test "unicode encoding" do
      assert :erlang.atom_to_binary(:é, :unicode) == "é"
      assert :erlang.atom_to_binary(:ł, :unicode) == "ł"
    end

    test "latin1 encoding" do
      assert :erlang.atom_to_binary(:"", :latin1) == ""
      assert :erlang.atom_to_binary(:abc, :latin1) == "abc"
      assert :erlang.atom_to_binary(:é, :latin1) == <<233>>
      assert :erlang.atom_to_binary(:"\u0080ÿ", :latin1) == <<128, 255>>
    end

    test "raises ArgumentError if the first arg is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom"),
                   {:erlang, :atom_to_binary, [123, :utf8]}
    end

    test "raises ArgumentError if the first arg is not an atom and the encoding is latin1" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom"),
                   {:erlang, :atom_to_binary, [123, :latin1]}
    end

    test "raises ArgumentError if the atom has a character above 255 and the encoding is latin1" do
      for atom <- [:ł, :ał, :"😀"] do
        assert_error ArgumentError,
                     build_argument_error_msg(
                       1,
                       "contains a character not expressible in latin1"
                     ),
                     {:erlang, :atom_to_binary, [atom, :latin1]}
      end
    end

    test "raises ArgumentError if the encoding is invalid" do
      for encoding <- [:abc, "utf8", 1] do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "is an invalid encoding option"),
                     {:erlang, :atom_to_binary, [:ł, encoding]}
      end
    end

    test "raises ArgumentError if both args are invalid" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {1, "not an atom"},
                     {2, "is an invalid encoding option"}
                   ]),
                   {:erlang, :atom_to_binary, [123, :abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.atom_to_binary(arg, :utf8)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :atom_to_binary, [1, :utf8], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "atom_to_list/1" do
    test "empty atom" do
      assert :erlang.atom_to_list(:"") == []
    end

    test "ASCII atom" do
      assert :erlang.atom_to_list(:abc) == [97, 98, 99]
    end

    test "Unicode atom" do
      assert :erlang.atom_to_list(:全息图) == [20_840, 24_687, 22_270]
    end

    test "not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom"),
                   {:erlang, :atom_to_list, [123]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.atom_to_list(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :atom_to_list, [1], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "band/2" do
    test "valid arguments" do
      # 5 = 0b00000101, 3 = 0b00000011, 1 = 0b00000001
      assert :erlang.band(5, 3) == 1
    end

    test "both arguments are zero" do
      # 0 = 0b00000000
      assert :erlang.band(0, 0) == 0
    end

    test "left argument is zero" do
      # 0 = 0b00000000, 5 = 0b00000101
      assert :erlang.band(0, 5) == 0
    end

    test "right argument is zero" do
      # 5 = 0b00000101, 0 = 0b00000000
      assert :erlang.band(5, 0) == 0
    end

    test "left argument is negative" do
      # -5 = 0b11111011, 15 = 0b00001111, 11 = 0b00001011
      assert :erlang.band(-5, 15) == 11
    end

    test "right argument is negative" do
      # 15 = 0b00001111, -5 = 0b11111011, 11 = 0b00001011
      assert :erlang.band(15, -5) == 11
    end

    test "arguments above JS Number.MAX_SAFE_INTEGER" do
      # Number.MAX_SAFE_INTEGER == 9_007_199_254_740_991
      # 805_215_019_090_496_300 = 0b101100101100101100101100101100101100101100101100101100101100
      # 457_508_533_574_145_625 = 0b011001011001011001011001011001011001011001011001011001011001
      # 146_402_730_743_726_600 = 0b001000001000001000001000001000001000001000001000001000001000
      assert :erlang.band(805_215_019_090_496_300, 457_508_533_574_145_625) ==
               146_402_730_743_726_600
    end

    test "arguments below JS Number.MIN_SAFE_INTEGER" do
      # Number.MIN_SAFE_INTEGER == -9_007_199_254_740_991
      #   -347_706_485_516_350_676 = 0b1111101100101100101100101100101100101100101100101100101100101100
      #   -695_412_971_032_701_351 = 0b1111011001011001011001011001011001011001011001011001011001011001
      # -1_006_518_773_863_120_376 = 0b1111001000001000001000001000001000001000001000001000001000001000
      assert :erlang.band(-347_706_485_516_350_676, -695_412_971_032_701_351) ==
               -1_006_518_773_863_120_376
    end

    test "result crossing JS Number.MAX_SAFE_INTEGER" do
      # (2 ** 60 + 5) band (2 ** 61 + 3) == 1
      assert :erlang.band(1_152_921_504_606_846_981, 2_305_843_009_213_693_955) == 1
    end

    # Subtracted from the operand, so a failure doesn't print a million-digit integer. A result at
    # the limit has only a JS test, since the BEAM gives a broken term for it instead of raising.
    test "result just below the integer size limit" do
      integer = 2 - max_integer()

      result = :erlang.band(integer, -2)

      assert integer - result == 1
    end

    test "raises ArithmeticError if the first argument is not an integer" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: Bitwise.band(5.0, 3)",
                   {:erlang, :band, [5.0, 3]}
    end

    test "raises ArithmeticError if the second argument is not an integer" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: Bitwise.band(5, 3.0)",
                   {:erlang, :band, [5, 3.0]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(5.0)

      top_frame =
        try do
          :erlang.band(arg, 3)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :band, [5.0, 3], @erts_info}
    end
  end

  describe "binary_part/2" do
    test "length is positive" do
      assert :erlang.binary_part("goldfish", {4, 4}) == "fish"
    end

    test "length is negative" do
      assert :erlang.binary_part("goldfish", {8, -4}) == "fish"
    end

    test "length is zero" do
      assert :erlang.binary_part("goldfish", {8, 0}) == ""
    end

    test "takes whole binary" do
      assert :erlang.binary_part("goldfish", {0, 8}) == "goldfish"
    end

    test "raises ArgumentError if the first argument is not a binary" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:erlang, :binary_part, [:abc, {1, 2}]}
    end

    test "raises ArgumentError if the first argument is a non-binary bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:erlang, :binary_part, [<<1::1, 0::1, 1::1>>, {0, 0}]}
    end

    test "raises ArgumentError if the second argument is not a tuple" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid {Pos,Length} tuple"),
                   {:erlang, :binary_part, ["goldfish", :abc]}
    end

    test "raises ArgumentError if the second argument is a tuple of another size" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid {Pos,Length} tuple"),
                   {:erlang, :binary_part, ["goldfish", {1, 2, 3}]}
    end

    test "raises ArgumentError if the start is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid {Pos,Length} tuple"),
                   {:erlang, :binary_part, ["goldfish", {1.0, 2}]}
    end

    test "raises ArgumentError if the length is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a valid {Pos,Length} tuple"),
                   {:erlang, :binary_part, ["goldfish", {1, 2.0}]}
    end

    test "raises ArgumentError if the start is negative" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   {:erlang, :binary_part, ["goldfish", {-1, 2}]}
    end

    test "raises ArgumentError if the part ends after the end of the binary" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   {:erlang, :binary_part, ["goldfish", {1, 8}]}
    end

    test "raises ArgumentError if the part starts before the start of the binary" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   {:erlang, :binary_part, ["goldfish", {4, -5}]}
    end

    # OTP's error formatter fails for these arguments
    test "raises ArgumentError without details if the start is larger than the size of the binary" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :binary_part, ["goldfish", {9, 0}]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:a)

      top_frame =
        try do
          :erlang.binary_part("abc", arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :binary_part, ["abc", :a], @erts_info}
    end
  end

  describe "binary_part/3" do
    test "subject is a text binary" do
      assert :erlang.binary_part("mygoldfish", 6, 4) == "fish"
    end

    test "subject is a byte binary" do
      assert :erlang.binary_part(<<1, 2, 3, 4, 5, 6, 7, 8, 9, 10>>, 4, 2) == <<5, 6>>
    end

    test "subject is empty" do
      assert :erlang.binary_part("", 0, 0) == ""
    end

    test "subject contains multi-byte unicode characters" do
      # The character "á" is represented in UTF-8 as two bytes: <<195, 161>>
      assert :erlang.binary_part("á", 0, 1) == <<195>>
    end

    test "start is zero" do
      assert :erlang.binary_part("goldfish", 0, 4) == "gold"
    end

    test "start is at the end of the binary" do
      assert :erlang.binary_part("goldfish", 8, -4) == "fish"
    end

    test "length is negative" do
      assert :erlang.binary_part("golden retriever", 16, -9) == "retriever"
    end

    test "length is zero" do
      assert :erlang.binary_part("goldfish", 2, 0) == ""
    end

    test "from the middle of the binary" do
      assert :erlang.binary_part("golden retriever", 7, 9) == "retriever"
    end

    test "takes whole binary" do
      assert :erlang.binary_part("goldfish", 0, 8) == "goldfish"
    end

    test "takes whole binary reversed" do
      assert :erlang.binary_part("goldfish", 8, -8) == "goldfish"
    end

    test "raises ArgumentError if the first argument is not a bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:erlang, :binary_part, [:abc, 1, 2]}
    end

    test "raises ArgumentError if the first argument is a non-binary bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:erlang, :binary_part, [<<1::1, 0::1, 1::1>>, 1, 2]}
    end

    test "raises ArgumentError if the second argument is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an integer"),
                   {:erlang, :binary_part, ["goldfish", 1.0, 2]}
    end

    test "raises ArgumentError if the second argument is negative" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   {:erlang, :binary_part, ["goldfish", -1, 2]}
    end

    test "raises ArgumentError if the second argument is larger than the size of the first argument" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   {:erlang, :binary_part, ["goldfish", 9, 2]}
    end

    test "raises ArgumentError if the second argument is zero and third argument is larger than the size of the first argument" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "out of range"),
                   {:erlang, :binary_part, ["goldfish", 0, 9]}
    end

    test "raises ArgumentError if the third argument is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not an integer"),
                   {:erlang, :binary_part, ["goldfish", 1, 2.0]}
    end

    test "raises ArgumentError if the third argument is positive and the second and third arguments summed is larger than the size of the first argument" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "out of range"),
                   {:erlang, :binary_part, ["goldfish", 1, 8]}
    end

    test "raises ArgumentError if the third argument is negative and the second and third arguments summed is smaller than zero" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "out of range"),
                   {:erlang, :binary_part, ["goldfish", 4, -5]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:a)

      top_frame =
        try do
          :erlang.binary_part("abc", arg, 1)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :binary_part, ["abc", :a, 1], @erts_info}
    end
  end

  describe "binary_to_atom/2" do
    test "converts a binary bitstring to an already existing atom" do
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      assert :erlang.binary_to_atom("Elixir.Kernel", :utf8) == Kernel
    end

    test "converts a binary bitstring to a not existing yet atom" do
      random_str = inspect(make_ref())

      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      result = :erlang.binary_to_atom(random_str, :utf8)

      assert to_string(result) == random_str
    end

    test "keeps a leading byte order mark" do
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      result = :erlang.binary_to_atom(<<0xEF, 0xBB, 0xBF, "a">>, :utf8)

      assert Atom.to_charlist(result) == [65_279, ?a]
    end

    test "unicode encoding" do
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      assert :erlang.binary_to_atom("é", :unicode) == :é

      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      assert :erlang.binary_to_atom("ł", :unicode) == :ł
    end

    test "latin1 encoding" do
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      assert :erlang.binary_to_atom("", :latin1) == :""

      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      assert :erlang.binary_to_atom("ł", :latin1) == :"\u00C5\u0082"

      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      assert :erlang.binary_to_atom(<<233>>, :latin1) == :é

      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      assert :erlang.binary_to_atom(<<128, 255>>, :latin1) == :"\u0080ÿ"
    end

    test "raises ArgumentError if the first argument is a non-binary bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:erlang, :binary_to_atom, [<<1::1, 0::1, 1::1>>, :utf8]}
    end

    test "raises ArgumentErorr if the first argument is not a bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:erlang, :binary_to_atom, [:abc, :utf8]}
    end

    test "raises ArgumentError if the first argument is not valid UTF-8" do
      for binary <- [<<255>>, <<233>>, <<0xC0, 0x80>>, <<0xED, 0xA0, 0x80>>, <<"a", 0xC3>>] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid UTF8 encoding"),
                     {:erlang, :binary_to_atom, [binary, :utf8]}
      end
    end

    test "converts a binary with 255 ASCII characters" do
      binary = String.duplicate("a", 255)

      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      result = :erlang.binary_to_atom(binary, :utf8)

      assert Atom.to_string(result) == binary
    end

    test "converts a binary with 255 emoji" do
      binary = String.duplicate("😀", 255)

      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      result = :erlang.binary_to_atom(binary, :utf8)

      assert Atom.to_string(result) == binary
    end

    test "raises SystemLimitError if the binary has 256 ASCII characters" do
      binary = String.duplicate("a", 256)

      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :binary_to_atom, [binary, :utf8]}
    end

    test "raises SystemLimitError if the binary has 256 emoji" do
      binary = String.duplicate("😀", 256)

      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :binary_to_atom, [binary, :utf8]}
    end

    test "raises ArgumentError if an invalid byte follows 254 characters" do
      binary = String.duplicate("a", 254) <> <<0xFF>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid UTF8 encoding"),
                   {:erlang, :binary_to_atom, [binary, :utf8]}
    end

    test "raises SystemLimitError if an invalid byte follows 255 characters" do
      binary = String.duplicate("a", 255) <> <<0xFF>>

      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :binary_to_atom, [binary, :utf8]}
    end

    test "counts emoji before an invalid byte as single characters" do
      emoji = String.duplicate("😀", 253)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid UTF8 encoding"),
                   {:erlang, :binary_to_atom, [emoji <> <<"a", 0xFF>>, :utf8]}

      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :binary_to_atom, [emoji <> <<"aa", 0xFF>>, :utf8]}
    end

    test "raises ArgumentError if the binary has 1020 invalid bytes" do
      binary = :binary.copy(<<0xFF>>, 1_020)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid UTF8 encoding"),
                   {:erlang, :binary_to_atom, [binary, :utf8]}
    end

    test "raises SystemLimitError if the binary has 1021 invalid bytes" do
      binary = :binary.copy(<<0xFF>>, 1_021)

      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :binary_to_atom, [binary, :utf8]}
    end

    test "converts a binary with 255 latin1 characters" do
      binary = :binary.copy(<<233>>, 255)

      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      result = :erlang.binary_to_atom(binary, :latin1)

      assert Atom.to_string(result) == String.duplicate("é", 255)
    end

    test "raises SystemLimitError if the binary has 256 latin1 characters" do
      binary = :binary.copy(<<233>>, 256)

      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :binary_to_atom, [binary, :latin1]}
    end

    test "raises ArgumentError if the first argument is not a binary and the encoding is latin1" do
      for term <- [1, <<1::1, 0::1, 1::1>>] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not a binary"),
                     {:erlang, :binary_to_atom, [term, :latin1]}
      end
    end

    test "raises ArgumentError if the first argument is not valid UTF-8 and the encoding is unicode" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid UTF8 encoding"),
                   {:erlang, :binary_to_atom, [<<233>>, :unicode]}
    end

    test "raises ArgumentError if the encoding is invalid" do
      for encoding <- [:abc, "utf8", 1] do
        assert_error ArgumentError,
                     build_argument_error_msg(
                       2,
                       "not one of the atoms: latin1, utf8, or unicode"
                     ),
                     {:erlang, :binary_to_atom, [<<233>>, encoding]}
      end
    end

    test "raises ArgumentError if both arguments are invalid" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {1, "not a binary"},
                     {2, "not one of the atoms: latin1, utf8, or unicode"}
                   ]),
                   {:erlang, :binary_to_atom, [1, :abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
          :erlang.binary_to_atom(arg, :utf8)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :binary_to_atom, [1, :utf8], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "binary_to_existing_atom/2" do
    test "returns an atom that exists" do
      assert :erlang.binary_to_existing_atom("abc", :utf8) == :abc
    end

    test "raises ArgumentError if the atom doesn't exist, and doesn't make it" do
      # No atom has the name of a new reference.
      name = inspect(make_ref())

      for encoding <- [:latin1, :unicode, :utf8, :utf8] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not an already existing atom"),
                     {:erlang, :binary_to_existing_atom, [name, encoding]}
      end
    end

    test "unicode encoding" do
      assert :erlang.binary_to_existing_atom("é", :unicode) == :é
      assert :erlang.binary_to_existing_atom("ł", :unicode) == :ł
    end

    test "latin1 encoding" do
      assert :erlang.binary_to_existing_atom("", :latin1) == :""
      assert :erlang.binary_to_existing_atom("ł", :latin1) == :"\u00C5\u0082"
      assert :erlang.binary_to_existing_atom(<<233>>, :latin1) == :é
      assert :erlang.binary_to_existing_atom(<<128, 255>>, :latin1) == :"\u0080ÿ"
    end

    test "raises ArgumentError if the first argument is not valid UTF-8" do
      for binary <- [<<255>>, <<233>>, <<0xC0, 0x80>>, <<0xED, 0xA0, 0x80>>, <<"a", 0xC3>>] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid UTF8 encoding"),
                     {:erlang, :binary_to_existing_atom, [binary, :utf8]}
      end
    end

    test "raises ArgumentError if the first argument has 256 characters" do
      binary = String.duplicate("a", 256)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an already existing atom"),
                   {:erlang, :binary_to_existing_atom, [binary, :utf8]}
    end

    test "raises ArgumentError if the first argument has 256 latin1 characters" do
      binary = :binary.copy(<<233>>, 256)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an already existing atom"),
                   {:erlang, :binary_to_existing_atom, [binary, :latin1]}
    end

    test "raises ArgumentError if the first argument is not a binary and the encoding is latin1" do
      for term <- [1, <<1::1, 0::1, 1::1>>] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not a binary"),
                     {:erlang, :binary_to_existing_atom, [term, :latin1]}
      end
    end

    test "raises ArgumentError if the first argument is not valid UTF-8 and the encoding is unicode" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid UTF8 encoding"),
                   {:erlang, :binary_to_existing_atom, [<<233>>, :unicode]}
    end

    test "raises ArgumentError if the encoding is invalid" do
      for encoding <- [:abc, "utf8", 1] do
        assert_error ArgumentError,
                     build_argument_error_msg(
                       2,
                       "not one of the atoms: latin1, utf8, or unicode"
                     ),
                     {:erlang, :binary_to_existing_atom, [<<233>>, encoding]}
      end
    end

    test "raises ArgumentError if both arguments are invalid" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {1, "not a binary"},
                     {2, "not one of the atoms: latin1, utf8, or unicode"}
                   ]),
                   {:erlang, :binary_to_existing_atom, [1, :abc]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :erlang.binary_to_existing_atom(<<255>>, :utf8)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :binary_to_existing_atom, [<<255>>, :utf8],
                [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "binary_to_float/1" do
    test "positive float without sign in decimal notation" do
      assert :erlang.binary_to_float("1.23") == 1.23
    end

    test "positive float with sign in decimal notation" do
      assert :erlang.binary_to_float("+1.23") == 1.23
    end

    test "negative float in decimal notation" do
      assert :erlang.binary_to_float("-1.23") == -1.23
    end

    test "unsigned zero float in decimal notation" do
      assert :erlang.binary_to_float("0.0") === 0.0
    end

    test "signed positive zero float in decimal notation" do
      assert :erlang.binary_to_float("+0.0") === +0.0
    end

    test "signed negative zero float in decimal notation" do
      assert :erlang.binary_to_float("-0.0") === -0.0
    end

    test "positive float in scientific notation" do
      assert :erlang.binary_to_float("1.23456e+3") == 1234.56
    end

    test "negative float in scientific notation" do
      assert :erlang.binary_to_float("-1.23456e+3") == -1234.56
    end

    test "unsigned zero float in scientific notation" do
      assert :erlang.binary_to_float("0.0e+1") === 0.0
    end

    test "signed positive zero float in scientific notation" do
      assert :erlang.binary_to_float("+0.0e+1") === +0.0
    end

    test "signed negative zero float in scientific notation" do
      assert :erlang.binary_to_float("-0.0e+1") === -0.0
    end

    test "positive integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :binary_to_float, ["123"]}
    end

    test "negative integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :binary_to_float, ["-123"]}
    end

    test "zero integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :binary_to_float, ["0"]}
    end

    test "with leading zeros" do
      assert :erlang.binary_to_float("00012.34") == 12.34
    end

    test "uppercase scientific notation" do
      assert :erlang.binary_to_float("1.23456E3") == 1234.56
    end

    test "negative exponent" do
      assert :erlang.binary_to_float("1.23e-3") == 0.00123
    end

    test "non-binary bitstring input" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:erlang, :binary_to_float, [<<1::1, 0::1, 1::1>>]}
    end

    test "non-bitstring input" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:erlang, :binary_to_float, [:abc]}
    end

    test "with underscore" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :binary_to_float, ["1_000.5"]}
    end

    test "invalid float format" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :binary_to_float, ["12.3.4"]}
    end

    test "non-numeric text" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :binary_to_float, ["abc"]}
    end

    test "empty input" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :binary_to_float, [""]}
    end

    test "decimal point only" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :binary_to_float, ["."]}
    end

    test "with leading dot" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :binary_to_float, [".5"]}
    end

    test "with trailing dot" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :binary_to_float, ["5."]}
    end

    test "scientific notation without the fractional part" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :binary_to_float, ["3e10"]}
    end

    test "with trailing exponent marker" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :binary_to_float, ["2e"]}
    end

    test "with leading whitespace" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :binary_to_float, [" 12.3"]}
    end

    test "with trailing whitespace" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :binary_to_float, ["12.3 "]}
    end

    test "with multiple exponent markers" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :binary_to_float, ["1e2e3"]}
    end

    test "Infinity text" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :binary_to_float, ["Infinity"]}
    end

    test "hex-style JS float" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :binary_to_float, ["0x1.fp2"]}
    end

    test "positive text above the max float" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :binary_to_float, ["1.0e400"]}
    end

    test "negative text above the max float" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :binary_to_float, ["-1.0e400"]}
    end

    test "float that rounds past the max float" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :binary_to_float, ["1.7976931348623159e308"]}
    end

    # Boundary check, passes without the overflow fix: the text just below overflow gives the max float.
    test "float that rounds to the max float" do
      assert :erlang.binary_to_float("1.7976931348623158e308") == 1.797_693_134_862_315_7e308
    end

    test "with trailing NUL" do
      assert :erlang.binary_to_float("1.5e3\0") == 1500.0
    end

    test "with text after a NUL" do
      assert :erlang.binary_to_float("1.5\0x") == 1.5
    end

    test "with invalid UTF-8 after a NUL" do
      assert :erlang.binary_to_float(<<"1.5", 0, 255>>) == 1.5
    end

    # Boundary check, passes without the NUL fix: a leading NUL leaves no text to read.
    test "with leading NUL" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :binary_to_float, [<<0, "1.5">>]}
    end

    # Boundary check, passes without the NUL fix: the text after the NUL isn't joined to the text before it.
    test "with a NUL inside the float" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :binary_to_float, [<<"1", 0, ".5">>]}
    end

    test "with comma as the decimal point" do
      assert :erlang.binary_to_float("1,5") == 1.5
    end

    test "with comma as the decimal point and an exponent" do
      assert :erlang.binary_to_float("1,5e3") == 1500.0
    end

    test "with comma as the decimal point in a negative float" do
      assert :erlang.binary_to_float("-1,5") == -1.5
    end

    # Boundary check, passes without the comma fix: only one decimal point is taken.
    test "with a dot after a comma" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :binary_to_float, ["1,5.2"]}
    end

    # Boundary check, passes without the comma fix: only one decimal point is taken.
    test "with a comma after a dot" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :binary_to_float, ["1.5,2"]}
    end

    # Boundary check, passes without the comma fix: the decimal part can't be empty.
    test "with no digits after a comma" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :binary_to_float, ["1,"]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.binary_to_float(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :binary_to_float, [:abc], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "binary_to_list/1" do
    test "converts a bytes-based binary to a list of integers" do
      assert :erlang.binary_to_list(<<1, 2, 3>>) == [1, 2, 3]
    end

    test "converts a text-based binary to a list of integers" do
      assert :erlang.binary_to_list("abc") == [97, 98, 99]
    end

    test "converts an empty bytes-based binary to an empty list" do
      assert :erlang.binary_to_list(<<>>) == []
    end

    test "converts an empty text-based binary to an empty list" do
      assert :erlang.binary_to_list("") == []
    end

    test "raises ArgumentError if the argument is not a bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:erlang, :binary_to_list, [123]}
    end

    test "raises ArgumentError if the argument is a non-binary bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:erlang, :binary_to_list, [<<5::size(3)>>]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.binary_to_list(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :binary_to_list, [:abc], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "binary_to_list/3" do
    test "converts a whole binary" do
      assert :erlang.binary_to_list("abc", 1, 3) == [97, 98, 99]
    end

    test "converts a single byte in the middle" do
      assert :erlang.binary_to_list("abc", 2, 2) == [98]
    end

    test "converts the bytes up to the end of the binary" do
      assert :erlang.binary_to_list("abc", 2, 3) == [98, 99]
    end

    test "converts a bytes-based binary" do
      assert :erlang.binary_to_list(<<1, 2, 255, 4>>, 2, 3) == [2, 255]
    end

    test "splits a multi-byte character" do
      assert :erlang.binary_to_list("ał", 2, 2) == [197]
    end

    test "raises ArgumentError if the first argument is not a bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:erlang, :binary_to_list, [:abc, 1, 1]}
    end

    test "raises ArgumentError if the first argument is a non-binary bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:erlang, :binary_to_list, [<<5::size(3)>>, 1, 1]}
    end

    test "raises ArgumentError if the start is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an integer"),
                   {:erlang, :binary_to_list, ["abc", :a, 2]}
    end

    test "raises ArgumentError if the start is zero" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   {:erlang, :binary_to_list, ["abc", 0, 2]}
    end

    test "raises ArgumentError if the start is a negative big integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   {:erlang, :binary_to_list, ["abc", -Integer.pow(2, 70), 2]}
    end

    test "raises ArgumentError if the start is greater than the stop" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "start position greater than stop position"),
                   {:erlang, :binary_to_list, ["abc", 3, 2]}
    end

    test "raises ArgumentError if the start is a big integer greater than the stop" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "start position greater than stop position"),
                   {:erlang, :binary_to_list, ["abc", Integer.pow(2, 70), 2]}
    end

    test "raises ArgumentError if the start is past the end of the binary and the stop is at the end" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "start position greater than stop position"),
                   {:erlang, :binary_to_list, ["abc", 4, 3]}
    end

    test "raises ArgumentError if the start and the stop are past the end of the binary" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([{2, "out of range"}, {3, "out of range"}]),
                   {:erlang, :binary_to_list, ["abc", 4, 5]}
    end

    test "raises ArgumentError if the stop is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not an integer"),
                   {:erlang, :binary_to_list, ["abc", 1, 2.0]}
    end

    test "raises ArgumentError if the stop is zero" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "out of range"),
                   {:erlang, :binary_to_list, ["abc", 1, 0]}
    end

    test "raises ArgumentError if the stop is past the end of the binary" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "out of range"),
                   {:erlang, :binary_to_list, ["abc", 2, 4]}
    end

    test "raises ArgumentError if the stop is a big integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "out of range"),
                   {:erlang, :binary_to_list, ["abc", 1, Integer.pow(2, 70)]}
    end

    test "raises ArgumentError if the binary is empty and the stop is zero" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "out of range"),
                   {:erlang, :binary_to_list, ["", 1, 0]}
    end

    test "raises ArgumentError if the binary is empty and the stop is one" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([{2, "out of range"}, {3, "out of range"}]),
                   {:erlang, :binary_to_list, ["", 1, 1]}
    end

    test "raises ArgumentError if all the arguments are invalid" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {1, "not a binary"},
                     {2, "out of range"},
                     {3, "not an integer"}
                   ]),
                   {:erlang, :binary_to_list, [:abc, 0, :b]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:a)

      top_frame =
        try do
          :erlang.binary_to_list("abc", arg, 2)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :binary_to_list, ["abc", :a, 2], @erts_info}
    end
  end

  describe "binary_to_term/1, integers" do
    test "decodes small positive integer (SMALL_INTEGER_EXT)" do
      binary = :erlang.term_to_binary(42)

      assert :erlang.binary_to_term(binary) == 42
    end

    test "decodes small positive integer (max value 255)" do
      binary = :erlang.term_to_binary(255)

      assert :erlang.binary_to_term(binary) == 255
    end

    test "decodes positive integer (INTEGER_EXT)" do
      binary = :erlang.term_to_binary(1000)

      assert :erlang.binary_to_term(binary) == 1000
    end

    test "decodes negative integer (INTEGER_EXT)" do
      binary = :erlang.term_to_binary(-100)

      assert :erlang.binary_to_term(binary) == -100
    end

    test "decodes INTEGER_EXT at int32 max boundary (2^31 - 1)" do
      binary = <<131, 98, 127, 255, 255, 255>>

      assert :erlang.binary_to_term(binary) == 2_147_483_647
    end

    test "decodes INTEGER_EXT at int32 min boundary (-2^31)" do
      binary = <<131, 98, 128, 0, 0, 0>>

      assert :erlang.binary_to_term(binary) == -2_147_483_648
    end

    test "decodes large positive integer (SMALL_BIG_EXT)" do
      binary = :erlang.term_to_binary(1_000_000_000_000)

      assert :erlang.binary_to_term(binary) == 1_000_000_000_000
    end

    test "decodes large negative integer (SMALL_BIG_EXT)" do
      binary = :erlang.term_to_binary(-1_000_000_000_000)

      assert :erlang.binary_to_term(binary) == -1_000_000_000_000
    end

    test "decodes large positive integer (LARGE_BIG_EXT)" do
      # LARGE_BIG_EXT requires integers with >255 bytes +
      # 2^2048 requires 257 bytes, triggering LARGE_BIG_EXT encoding
      large_int = trunc(Integer.pow(2, 2048))
      binary = :erlang.term_to_binary(large_int)

      assert :erlang.binary_to_term(binary) == large_int
    end

    test "decodes LARGE_BIG_EXT with the most digit bytes the BEAM takes" do
      digits = :binary.copy(<<255>>, 524_280)
      integer = :erlang.binary_to_term(<<131, 111, 524_280::32, 1, digits::binary>>)

      # Shifted back, so a failure doesn't print a huge integer.
      assert :erlang.bsr(integer, wrap_term(4_194_239)) == -2
    end

    test "raises ArgumentError for LARGE_BIG_EXT with more digit bytes than the BEAM takes" do
      digits = :binary.copy(<<0>>, 524_281)
      binary = <<131, 111, 524_281::32, 0, digits::binary>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for INTEGER_EXT boundary - value truncated" do
      # INTEGER_EXT (98) but only 2 bytes instead of 4
      binary = <<131, 98, 0, 0>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for malformed SMALL_BIG_EXT with n exceeding data" do
      # SMALL_BIG_EXT (110) with n=100 but insufficient bytes
      binary = <<131, 110, 100, 0, 1, 2, 3>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for malformed LARGE_BIG_EXT with n exceeding data" do
      # LARGE_BIG_EXT (111) with large n but insufficient bytes
      binary = <<131, 111, 0, 0, 1, 0, 0, 1, 2, 3>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "decodes SMALL_BIG_EXT with non-{0,1} sign byte as negative" do
      # OTP treats any non-zero Sign byte as negative, not only 1.
      binary = <<131, 110, 1, 2, 42>>

      assert :erlang.binary_to_term(binary) == -42
    end

    test "decodes LARGE_BIG_EXT with non-{0,1} sign byte as negative" do
      # OTP treats any non-zero Sign byte as negative.
      binary = <<131, 111, 0, 0, 0, 1, 255, 42>>

      assert :erlang.binary_to_term(binary) == -42
    end
  end

  describe "binary_to_term/1, atoms" do
    test "decodes UTF-8 atom (ATOM_UTF8_EXT)" do
      name = "élixir"
      binary = <<131, 118, byte_size(name)::16, name::binary>>

      assert :erlang.binary_to_term(binary) == :élixir
    end

    test "decodes UTF-8 atom (SMALL_ATOM_UTF8_EXT)" do
      binary = :erlang.term_to_binary(:test)

      assert :erlang.binary_to_term(binary) == :test
    end

    test "keeps a leading byte order mark in a UTF-8 atom" do
      # SMALL_ATOM_UTF8_EXT (tag 119) with the name <<0xEF, 0xBB, 0xBF, "a">>
      binary = <<131, 119, 4, 0xEF, 0xBB, 0xBF, ?a>>

      result = :erlang.binary_to_term(binary)

      assert Atom.to_charlist(result) == [65_279, ?a]
    end

    test "decodes atom (ATOM_EXT)" do
      name = "elixir"
      binary = <<131, 100, byte_size(name)::16, name::binary>>

      assert :erlang.binary_to_term(binary) == :elixir
    end

    test "decodes small atom (SMALL_ATOM_EXT)" do
      name = "elixir"
      binary = <<131, 115, byte_size(name)::8, name::binary>>

      assert :erlang.binary_to_term(binary) == :elixir
    end

    test "decodes longer atom" do
      binary = :erlang.term_to_binary(:test_atom)

      assert :erlang.binary_to_term(binary) == :test_atom
    end

    test "decodes true atom" do
      binary = :erlang.term_to_binary(true)

      assert :erlang.binary_to_term(binary) == true
    end

    test "decodes false atom" do
      binary = :erlang.term_to_binary(false)

      assert :erlang.binary_to_term(binary) == false
    end

    test "ATOM_EXT format with Latin-1 atoms" do
      # Test ATOM_EXT (tag 100) with various atom names
      test_atoms = [
        :test,
        :hello_world,
        :a,
        # empty atom
        :"",
        :"special-atom!@#",
        :atom_with_underscores_123
      ]

      for atom <- test_atoms do
        # Manually construct ATOM_EXT binary
        name = Atom.to_string(atom)
        binary = <<131, 100, byte_size(name)::16, name::binary>>

        assert :erlang.binary_to_term(binary) == atom
      end
    end

    test "SMALL_ATOM_UTF8_EXT format with UTF-8 atoms" do
      # SMALL_ATOM_UTF8_EXT (tag 119) with multi-byte UTF-8 characters.
      test_atoms = [
        # 2-byte UTF-8 chars
        :élixir,
        :café,
        # 3-byte UTF-8 chars
        :测试,
        # 4-byte UTF-8 char
        :"🚀",
        :ñoño
      ]

      for atom <- test_atoms do
        binary = :erlang.term_to_binary(atom)

        assert :erlang.binary_to_term(binary) == atom
      end
    end

    test "raises ArgumentError for malformed ATOM_EXT with length exceeding data" do
      # ATOM_EXT (100) with length 100 but only 2 bytes
      binary = <<131, 100, 0, 100, 65, 66>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for malformed SMALL_ATOM_UTF8_EXT with length exceeding data" do
      # SMALL_ATOM_UTF8_EXT (119) with length 50 but only 2 bytes
      binary = <<131, 119, 50, 65, 66>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for ATOM_UTF8_EXT with invalid UTF-8 bytes" do
      # ATOM_UTF8_EXT (118) with length 2 and invalid UTF-8 sequence (0xC3 0x28)
      binary = <<131, 118, 0, 2, 0xC3, 0x28>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for SMALL_ATOM_UTF8_EXT with invalid UTF-8 bytes" do
      # SMALL_ATOM_UTF8_EXT (119) with length 2 and invalid UTF-8 sequence (0xC3 0x28)
      binary = <<131, 119, 2, 0xC3, 0x28>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for ATOM_EXT with byte length exceeding 255" do
      # ATOM_EXT (100) with 256 Latin-1 bytes. OTP caps atom names at 255 chars.
      name = String.duplicate("a", 256)
      binary = <<131, 100, byte_size(name)::16, name::binary>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for ATOM_UTF8_EXT with codepoint count exceeding 255" do
      # ATOM_UTF8_EXT (118) with 256 ASCII bytes (256 codepoints). OTP caps
      # UTF-8 atom names at 255 codepoints, not at byte length.
      name = String.duplicate("a", 256)
      binary = <<131, 118, byte_size(name)::16, name::binary>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "decodes ATOM_UTF8_EXT with 255 multibyte codepoints (>255 bytes)" do
      # 255 rocket emoji (4 bytes each = 1020 bytes). Codepoint count <= 255
      # is allowed even when byte length > 255.
      name = String.duplicate("🚀", 255)
      binary = <<131, 118, byte_size(name)::16, name::binary>>

      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      assert :erlang.binary_to_term(binary) == String.to_atom(name)
    end
  end

  describe "binary_to_term/1, binaries" do
    test "decodes binary string (BINARY_EXT)" do
      binary = :erlang.term_to_binary("hello")

      assert :erlang.binary_to_term(binary) == "hello"
    end

    test "decodes empty binary" do
      binary = :erlang.term_to_binary("")

      assert :erlang.binary_to_term(binary) == ""
    end

    test "BINARY_EXT format with various binary data" do
      # Test BINARY_EXT (tag 109) with different binary content
      test_binaries = [
        "",
        "hello",
        "world with spaces",
        "binary\0with\0nulls",
        "UTF-8: élixir café 测试 🚀",
        <<0, 1, 2, 255, 254, 253>>,
        # larger binary
        String.duplicate("x", 1000)
      ]

      for bin <- test_binaries do
        binary = :erlang.term_to_binary(bin)

        assert :erlang.binary_to_term(binary) == bin
      end
    end

    test "raises ArgumentError for malformed BINARY_EXT with length exceeding data" do
      # BINARY_EXT (109) with length 10 but only 2 bytes of data
      binary = <<131, 109, 0, 0, 0, 10, 65, 66>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end
  end

  describe "binary_to_term/1, tuples" do
    test "decodes small tuple (SMALL_TUPLE_EXT)" do
      binary = :erlang.term_to_binary({1, 2, 3})

      assert :erlang.binary_to_term(binary) == {1, 2, 3}
    end

    test "decodes large tuple (LARGE_TUPLE_EXT)" do
      arity = 300

      tuple =
        1..arity
        |> Enum.to_list()
        |> List.to_tuple()

      binary = :erlang.term_to_binary(tuple)
      result = :erlang.binary_to_term(binary)

      assert is_tuple(result)
      assert tuple_size(result) == arity
      assert elem(result, 0) == 1
    end

    test "decodes empty tuple" do
      binary = :erlang.term_to_binary({})

      assert :erlang.binary_to_term(binary) == {}
    end

    test "decodes nested tuple" do
      binary = :erlang.term_to_binary({1, {2, 3}})

      assert :erlang.binary_to_term(binary) == {1, {2, 3}}
    end

    test "raises ArgumentError for malformed SMALL_TUPLE_EXT with arity exceeding available data" do
      # SMALL_TUPLE_EXT (104) with arity 5 but only 1 element
      binary = <<131, 104, 5, 97, 1>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for nested term truncation" do
      # SMALL_TUPLE_EXT with 2 elements, but second element is truncated
      # [131, 104, 2, 97, 1, 97] - missing last byte
      binary = <<131, 104, 2, 97, 1, 97>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for LARGE_TUPLE_EXT with zero arity but missing NIL_EXT" do
      # LARGE_TUPLE_EXT (105) with arity 0 - should work, but let's test malformed version
      binary = <<131, 105, 0, 0, 0, 1>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end
  end

  describe "binary_to_term/1, lists" do
    test "decodes empty list (NIL_EXT)" do
      binary = :erlang.term_to_binary([])

      assert :erlang.binary_to_term(binary) == []
    end

    test "decodes string list (STRING_EXT)" do
      binary = :erlang.term_to_binary([1, 2, 3])

      assert :erlang.binary_to_term(binary) == [1, 2, 3]
    end

    test "decodes proper list (LIST_EXT)" do
      binary = :erlang.term_to_binary([100, 200, 300])

      assert :erlang.binary_to_term(binary) == [100, 200, 300]
    end

    test "decodes improper list (LIST_EXT)" do
      binary = :erlang.term_to_binary([1 | [2 | [3 | 4]]])

      assert :erlang.binary_to_term(binary) == [1 | [2 | [3 | 4]]]
    end

    test "decodes LIST_EXT with proper list tail (LIST_EXT)" do
      # LIST_EXT (108) [1 | tail] with tail = LIST_EXT [2]
      binary = <<131, 108, 0, 0, 0, 1, 97, 1, 108, 0, 0, 0, 1, 97, 2, 106>>

      assert :erlang.binary_to_term(binary) == [1, 2]
    end

    test "decodes LIST_EXT with proper list tail (STRING_EXT)" do
      # LIST_EXT (108) [1 | tail] with tail = STRING_EXT [2, 3]
      binary = <<131, 108, 0, 0, 0, 1, 97, 1, 107, 0, 2, 2, 3>>

      assert :erlang.binary_to_term(binary) == [1, 2, 3]
    end

    test "decodes LIST_EXT with improper list tail" do
      # LIST_EXT (108) [1 | tail] with tail = LIST_EXT [2 | 3]
      binary = <<131, 108, 0, 0, 0, 1, 97, 1, 108, 0, 0, 0, 1, 97, 2, 97, 3>>

      assert :erlang.binary_to_term(binary) == [1, 2 | 3]
    end

    test "decodes LIST_EXT with length 0 and non-list tail to the tail term" do
      # LIST_EXT (108) with length 0 and SMALL_INTEGER_EXT (97) 1 as tail
      binary = <<131, 108, 0, 0, 0, 0, 97, 1>>

      assert :erlang.binary_to_term(binary) == 1
    end

    test "decodes LIST_EXT with length 0 and NIL_EXT tail to empty list" do
      binary = <<131, 108, 0, 0, 0, 0, 106>>

      assert :erlang.binary_to_term(binary) == []
    end

    test "decodes LIST_EXT with length 0 and improper-list tail to the tail term" do
      # LIST_EXT (108) with length 0 and tail = LIST_EXT [1 | 2]
      binary = <<131, 108, 0, 0, 0, 0, 108, 0, 0, 0, 1, 97, 1, 97, 2>>

      assert :erlang.binary_to_term(binary) == [1 | 2]
    end

    test "raises ArgumentError for malformed STRING_EXT with length exceeding data" do
      # STRING_EXT (107) with length 100 but only 2 bytes of data
      binary = <<131, 107, 0, 100, 65, 66>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for malformed LIST_EXT with length exceeding data" do
      # LIST_EXT (108) with length 10 but no elements
      binary = <<131, 108, 0, 0, 0, 10>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end
  end

  describe "binary_to_term/1, maps" do
    test "decodes empty map" do
      binary = :erlang.term_to_binary(%{})

      assert :erlang.binary_to_term(binary) == %{}
    end

    test "decodes maps and tuples that hold empty ones among other items" do
      term = {%{}, {}, %{1 => {}, %{} => [{}, %{} | {}]}, 2}
      binary = :erlang.term_to_binary(term)

      assert :erlang.binary_to_term(binary) == term
    end

    test "decodes map with atom keys" do
      binary = :erlang.term_to_binary(%{a: 1, b: 2})

      assert :erlang.binary_to_term(binary) == %{a: 1, b: 2}
    end

    test "raises ArgumentError for malformed MAP_EXT with arity exceeding data" do
      # MAP_EXT (116) with arity 10 but no key-value pairs
      binary = <<131, 116, 0, 0, 0, 10>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for MAP_EXT with duplicate keys" do
      # MAP_EXT (116) arity=2, key1=:a value=1, key2=:a value=2 (duplicate).
      binary = <<131, 116, 0, 0, 0, 2, 100, 0, 1, ?a, 97, 1, 100, 0, 1, ?a, 97, 2>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for MAP_EXT with reference keys that differ only by trailing zero ID words" do
      # MAP_EXT (116) arity=2, the keys are NEWER_REFERENCE_EXT (90) of node a@host, Creation=1,
      # ID words [5] and [5, 0]
      binary =
        <<131, 116, 2::32, 90, 1::16, 119, 6, "a@host", 1::32, 5::32, 97, 1, 90, 2::16, 119, 6,
          "a@host", 1::32, 5::32, 0::32, 97, 2>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "decodes a map of more than 32 pairs with reference keys that differ only by trailing zero ID words" do
      # MAP_EXT (116) arity=34, the first two keys are NEWER_REFERENCE_EXT (90) of node a@host,
      # Creation=1, ID words [5] and [5, 0], the other ones the integers from 0 to 31
      ref_bytes_1 = <<90, 1::16, 119, 6, "a@host", 1::32, 5::32>>
      ref_bytes_2 = <<90, 2::16, 119, 6, "a@host", 1::32, 5::32, 0::32>>
      integer_pairs = for i <- 0..31, into: <<>>, do: <<97, i, 97, i>>

      binary =
        <<131, 116, 34::32, ref_bytes_1::binary, 97, 1, ref_bytes_2::binary, 97, 2,
          integer_pairs::binary>>

      result = :erlang.binary_to_term(binary)

      assert map_size(result) == 34
      assert result[:erlang.binary_to_term(<<131, ref_bytes_1::binary>>)] == 1
      assert result[:erlang.binary_to_term(<<131, ref_bytes_2::binary>>)] == 2
    end

    test "raises ArgumentError for MAP_EXT of more than 32 pairs with duplicate keys" do
      # MAP_EXT (116) arity=34, the keys are the integers from 0 to 32 and 0 again
      pairs = for i <- 0..33, into: <<>>, do: <<97, rem(i, 33), 97, i>>
      binary = <<131, 116, 34::32, pairs::binary>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "decodes a map holding both 0.0 and -0.0 keys" do
      # MAP_EXT (116) arity=2, each key is a NEW_FLOAT_EXT (70)
      binary = <<131, 116, 2::32, 70, -0.0::float, 97, 2, 70, 0.0::float, 97, 1>>
      result = :erlang.binary_to_term(binary)

      assert map_size(result) == 2
      assert :erlang.map_get(+0.0, result) == 1
      assert :erlang.map_get(-0.0, result) == 2
    end

    test ~S'decodes a map holding both {:a, :b} and {:"a),atom(b"} keys' do
      binary =
        <<131, 116, 2::32, 104, 1, 119, 9, "a),atom(b", 97, 2, 104, 2, 119, 1, "a", 119, 1, "b",
          97, 1>>

      assert :erlang.binary_to_term(binary) == %{{:a, :b} => 1, {:"a),atom(b"} => 2}
    end
  end

  describe "binary_to_term/1, floats" do
    test "decodes NEW_FLOAT_EXT (IEEE 754 double)" do
      binary = :erlang.term_to_binary(3.14159)

      assert :erlang.binary_to_term(binary) == 3.14159
    end

    test "decodes NEW_FLOAT_EXT for negative float" do
      binary = :erlang.term_to_binary(-2.5)

      assert :erlang.binary_to_term(binary) == -2.5
    end

    test "decodes NEW_FLOAT_EXT for zero" do
      binary = :erlang.term_to_binary(0.0)

      assert :erlang.binary_to_term(binary) == 0.0
    end

    test "decodes FLOAT_EXT (deprecated string format)" do
      # Manually construct FLOAT_EXT binary
      iodata = :io_lib.format("~.20e", [1.5])
      float_str = IO.iodata_to_binary(iodata)
      padded = String.pad_trailing(float_str, 31, <<0>>)
      binary = <<131, 99, padded::binary>>

      assert :erlang.binary_to_term(binary) == 1.5
    end

    test "raises ArgumentError for FLOAT_EXT with truncated data" do
      # FLOAT_EXT (tag 99) with only 10 bytes instead of required 31
      binary = <<131, 99, "1.23", 0, 0, 0, 0, 0, 0>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for NEW_FLOAT_EXT truncated" do
      # NEW_FLOAT_EXT (70) but only 4 bytes instead of 8
      binary = <<131, 70, 0, 0, 0, 0>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for NEW_FLOAT_EXT with NaN bit pattern" do
      # NEW_FLOAT_EXT (70) followed by IEEE 754 quiet NaN bytes.
      binary = <<131, 70, 127, 248, 0, 0, 0, 0, 0, 0>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for NEW_FLOAT_EXT with +Infinity bit pattern" do
      # NEW_FLOAT_EXT (70) followed by IEEE 754 +Infinity bytes.
      binary = <<131, 70, 127, 240, 0, 0, 0, 0, 0, 0>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for NEW_FLOAT_EXT with -Infinity bit pattern" do
      # NEW_FLOAT_EXT (70) followed by IEEE 754 -Infinity bytes.
      binary = <<131, 70, 255, 240, 0, 0, 0, 0, 0, 0>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for FLOAT_EXT with Infinity string" do
      # FLOAT_EXT (99) with the string "Infinity" - OTP rejects non-finite floats.
      padded = String.pad_trailing("Infinity", 31, <<0>>)
      binary = <<131, 99, padded::binary>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end
  end

  describe "binary_to_term/1, floats, FLOAT_EXT text" do
    test "accepts 1.5" do
      padded = String.pad_trailing("1.5", 31, <<0>>)

      assert :erlang.binary_to_term(<<131, 99, padded::binary>>) === 1.5
    end

    test "accepts 1.50000000000000000000e+00" do
      padded = String.pad_trailing("1.50000000000000000000e+00", 31, <<0>>)

      assert :erlang.binary_to_term(<<131, 99, padded::binary>>) === 1.5
    end

    test "accepts -0.0" do
      padded = String.pad_trailing("-0.0", 31, <<0>>)

      assert :erlang.binary_to_term(<<131, 99, padded::binary>>) === -0.0
    end

    test "accepts 1.0e5" do
      padded = String.pad_trailing("1.0e5", 31, <<0>>)

      assert :erlang.binary_to_term(<<131, 99, padded::binary>>) === 100_000.0
    end

    test "accepts +1.5" do
      padded = String.pad_trailing("+1.5", 31, <<0>>)

      assert :erlang.binary_to_term(<<131, 99, padded::binary>>) === 1.5
    end

    test "accepts 1.5E+00" do
      padded = String.pad_trailing("1.5E+00", 31, <<0>>)

      assert :erlang.binary_to_term(<<131, 99, padded::binary>>) === 1.5
    end

    test "accepts 01.5" do
      padded = String.pad_trailing("01.5", 31, <<0>>)

      assert :erlang.binary_to_term(<<131, 99, padded::binary>>) === 1.5
    end

    test "accepts 1,5" do
      padded = String.pad_trailing("1,5", 31, <<0>>)

      assert :erlang.binary_to_term(<<131, 99, padded::binary>>) === 1.5
    end

    test "accepts -1,5e3" do
      padded = String.pad_trailing("-1,5e3", 31, <<0>>)

      assert :erlang.binary_to_term(<<131, 99, padded::binary>>) === -1500.0
    end

    test "ignores everything after the first NUL" do
      padded = String.pad_trailing("1.5\0\nabc", 31, <<0>>)

      assert :erlang.binary_to_term(<<131, 99, padded::binary>>) === 1.5
    end

    test "accepts a NUL in the last byte" do
      zeros = String.duplicate("0", 27)

      assert :erlang.binary_to_term(<<131, 99, "1.5", zeros::binary, 0>>) === 1.5
    end

    test "refuses text with no NUL" do
      zeros = String.duplicate("0", 28)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [<<131, 99, "1.5", zeros::binary>>]}
    end

    test "refuses \"1\"" do
      padded = String.pad_trailing("1", 31, <<0>>)
      binary = <<131, 99, padded::binary>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "refuses \" 1.5\"" do
      padded = String.pad_trailing(" 1.5", 31, <<0>>)
      binary = <<131, 99, padded::binary>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "refuses \"1.5x\"" do
      padded = String.pad_trailing("1.5x", 31, <<0>>)
      binary = <<131, 99, padded::binary>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "refuses \"1.5e\"" do
      padded = String.pad_trailing("1.5e", 31, <<0>>)
      binary = <<131, 99, padded::binary>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "refuses \".5\"" do
      padded = String.pad_trailing(".5", 31, <<0>>)
      binary = <<131, 99, padded::binary>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "refuses \"0x10\"" do
      padded = String.pad_trailing("0x10", 31, <<0>>)
      binary = <<131, 99, padded::binary>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "refuses \"1.5   \"" do
      padded = String.pad_trailing("1.5   ", 31, <<0>>)
      binary = <<131, 99, padded::binary>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "refuses \"1_0.0\"" do
      padded = String.pad_trailing("1_0.0", 31, <<0>>)
      binary = <<131, 99, padded::binary>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "refuses \"1e5\"" do
      padded = String.pad_trailing("1e5", 31, <<0>>)
      binary = <<131, 99, padded::binary>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "refuses \"inf\"" do
      padded = String.pad_trailing("inf", 31, <<0>>)
      binary = <<131, 99, padded::binary>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "refuses \"1.\"" do
      padded = String.pad_trailing("1.", 31, <<0>>)
      binary = <<131, 99, padded::binary>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "ignores what follows the NUL" do
      padded = String.pad_trailing("1.5\0xyz", 31, <<0>>)

      assert :erlang.binary_to_term(<<131, 99, padded::binary>>) === 1.5
    end
  end

  describe "binary_to_term/1, bitstrings" do
    test "decodes BIT_BINARY_EXT with partial byte" do
      # Bitstring with 5 bits
      bitstring = <<1::5>>
      binary = :erlang.term_to_binary(bitstring)

      assert :erlang.binary_to_term(binary) == bitstring
    end

    test "decodes BIT_BINARY_EXT with full bytes (Bits=8)" do
      # The server encodes whole bytes as BINARY_EXT, so the bytes are written by hand.
      # 131 - VERSION_NUMBER
      # 77 - BIT_BINARY_EXT
      # 0, 0, 0, 2 - length (2 bytes)
      # 8 - bits used in the last byte
      # 255, 0 - the data bytes
      binary = <<131, 77, 0, 0, 0, 2, 8, 255, 0>>

      assert :erlang.binary_to_term(binary) == <<255, 0>>
    end

    test "raises ArgumentError for malformed BIT_BINARY_EXT with length exceeding data" do
      # BIT_BINARY_EXT (77) with length 100 but only 2 bytes
      binary = <<131, 77, 0, 0, 0, 100, 5, 65, 66>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for BIT_BINARY_EXT with Bits=0" do
      # BIT_BINARY_EXT (77) with length 1, bits 0 (invalid - spec says 1-8).
      binary = <<131, 77, 0, 0, 0, 1, 0, 0>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for BIT_BINARY_EXT with Length=0" do
      # BIT_BINARY_EXT (77) with length 0, bits 8. OTP rejects: trailing-bits
      # count is meaningless without any data byte.
      binary = <<131, 77, 0, 0, 0, 0, 8>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end
  end

  describe "binary_to_term/1, references" do
    test "decodes REFERENCE_EXT" do
      binary = <<131, 101, 119, 13, "nonode@nohost", 0, 0, 0, 42, 1>>
      result = :erlang.binary_to_term(binary)

      # Another creation means another node, whose text has no creation.
      assert is_reference(result)

      assert :erlang.term_to_binary(result) ==
               <<131, 90, 1::16, 119, 13, "nonode@nohost", 1::32, 42::32>>
    end

    test "decodes REFERENCE_EXT with SMALL_ATOM_EXT" do
      # Integration test: SMALL_ATOM_EXT (115) used as the node sub-term.
      # 131 - VERSION_NUMBER
      # 101 - REFERENCE_EXT
      # 115 - SMALL_ATOM_EXT
      # 13 - node name length (8-bit)
      # "nonode@nohost" - node name
      # 0, 0, 1, 200 - single ID word (32-bit)
      # 3 - creation (8-bit)
      binary = <<131, 101, 115, 13, "nonode@nohost", 0, 0, 1, 200, 3>>
      result = :erlang.binary_to_term(binary)

      # Another creation means another node, whose text has no creation.
      assert is_reference(result)

      assert :erlang.term_to_binary(result) ==
               <<131, 90, 1::16, 119, 13, "nonode@nohost", 3::32, 456::32>>
    end

    test "decodes NEW_REFERENCE_EXT" do
      # NEW_REFERENCE_EXT of nonode@nohost, Len=3, Creation=0, ID words 1, 2 and 3
      binary = <<131, 114, 3::16, 119, 13, "nonode@nohost", 0, 1::32, 2::32, 3::32>>
      result = :erlang.binary_to_term(binary)

      assert is_reference(result)
      assert node(result) == :nonode@nohost
      assert :erlang.ref_to_list(result) == ~c"#Ref<0.3.2.1>"
    end

    test "decodes NEW_REFERENCE_EXT with ATOM_EXT" do
      binary =
        <<131, 114, 0, 3, 100, 0, 13, "nonode@nohost", 1, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0, 3>>

      result = :erlang.binary_to_term(binary)

      # Another creation means another node, whose text has no creation.
      assert is_reference(result)

      assert :erlang.term_to_binary(result) ==
               <<131, 90, 3::16, 119, 13, "nonode@nohost", 1::32, 1::32, 2::32, 3::32>>
    end

    test "decodes NEWER_REFERENCE_EXT with SMALL_ATOM_UTF8_EXT" do
      # Manually construct NEWER_REFERENCE_EXT binary
      binary =
        <<131, 90, 0, 3, 119, 13, "nonode@nohost", 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0,
          3>>

      result = :erlang.binary_to_term(binary)

      assert is_reference(result)
      assert node(result) == :nonode@nohost
      assert :erlang.ref_to_list(result) == ~c"#Ref<0.3.2.1>"
    end

    test "decodes NEWER_REFERENCE_EXT with ATOM_EXT" do
      # Manually construct NEWER_REFERENCE_EXT binary with ATOM_EXT node
      binary =
        <<131, 90, 0, 3, 100, 0, 13, "nonode@nohost", 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0,
          3>>

      result = :erlang.binary_to_term(binary)

      assert is_reference(result)
      assert node(result) == :nonode@nohost
      assert :erlang.ref_to_list(result) == ~c"#Ref<0.3.2.1>"
    end

    test "raises ArgumentError for malformed NEW_REFERENCE_EXT with len exceeding data" do
      # NEW_REFERENCE_EXT (114) with len=10 but insufficient id bytes
      binary = <<131, 114, 0, 10, 119, 4, 110, 111, 100, 101, 0, 0, 0, 1>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for NEW_REFERENCE_EXT with len exceeding OTP cap of 5" do
      # NEW_REFERENCE_EXT (114), Len=6, Node=ATOM "n", Creation=0,
      # ID=6*4 zero bytes (OTP rejects Len > 5).
      binary = <<131, 114, 0, 6, 100, 0, 1, ?n, 0>> <> :binary.copy(<<0>>, 6 * 4)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for NEWER_REFERENCE_EXT with len exceeding OTP cap of 5" do
      # NEWER_REFERENCE_EXT (90), Len=6, Node=ATOM "n", Creation=0 (4 bytes),
      # ID=6*4 zero bytes (OTP rejects Len > 5).
      binary = <<131, 90, 0, 6, 100, 0, 1, ?n, 0, 0, 0, 0>> <> :binary.copy(<<0>>, 6 * 4)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    # OTP 28 decodes these.
    if String.to_integer(System.otp_release()) >= 29 do
      test "raises ArgumentError for NEW_REFERENCE_EXT without ID words" do
        # NEW_REFERENCE_EXT (114), Len=0, Node=ATOM "n", Creation=0
        binary = <<131, 114, 0, 0, 100, 0, 1, ?n, 0>>

        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid external representation of a term"),
                     {:erlang, :binary_to_term, [binary]}
      end

      test "raises ArgumentError for NEWER_REFERENCE_EXT without ID words" do
        # NEWER_REFERENCE_EXT (90), Len=0, Node=ATOM "n", Creation=0 (4 bytes)
        binary = <<131, 90, 0, 0, 100, 0, 1, ?n, 0, 0, 0, 0>>

        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid external representation of a term"),
                     {:erlang, :binary_to_term, [binary]}
      end
    end

    test "decodes the same NEWER_REFERENCE_EXT twice into equal references" do
      binary =
        <<131, 90, 0, 3, 119, 13, "nonode@nohost", 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0,
          3>>

      assert :erlang.binary_to_term(binary) === :erlang.binary_to_term(binary)
    end

    test "decodes NEWER_REFERENCE_EXT into a reference equal to the one the server sends" do
      # NEWER_REFERENCE_EXT of nonode@nohost, Len=3, Creation=0, ID words 2, 1 and 3. The second one is
      # the scheduler's number, and list_to_ref/1 raises for a number over the count of schedulers.
      binary = <<131, 90, 3::16, 119, 13, "nonode@nohost", 0::32, 2::32, 1::32, 3::32>>

      # The text has the ID words from the last one to the first.
      assert :erlang.binary_to_term(binary) === :erlang.list_to_ref(~c"#Ref<0.3.1.2>")
    end

    test "raises ArgumentError for NEWER_REFERENCE_EXT with a non-atom node" do
      # NEWER_REFERENCE_EXT (90), Len=1, Node=SMALL_INTEGER_EXT 1 (not an
      # atom), Creation=0 (4 bytes), ID=1
      binary = <<131, 90, 0, 1, 97, 1, 0, 0, 0, 0, 0, 0, 0, 1>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for a creation over 3 in the old reference formats" do
      # REFERENCE_EXT (101) and NEW_REFERENCE_EXT (114) of node n, ID word 7
      for binary <- [
            <<131, 101, 119, 1, ?n, 7::32, 4>>,
            <<131, 101, 119, 1, ?n, 7::32, 255>>,
            <<131, 114, 1::16, 119, 1, ?n, 4, 7::32>>,
            <<131, 114, 1::16, 119, 1, ?n, 255, 7::32>>
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid external representation of a term"),
                     {:erlang, :binary_to_term, [binary]}
      end
    end

    test "decodes the largest first ID word of the old formats" do
      for binary <- [
            <<131, 101, 119, 1, ?n, 262_143::32, 3>>,
            <<131, 114, 1::16, 119, 1, ?n, 3, 262_143::32>>
          ] do
        ref = :erlang.binary_to_term(binary)

        assert to_string(:erlang.ref_to_list(ref)) =~ ~r/^#Ref<\d+\.262143>$/
      end
    end

    test "raises ArgumentError for a first ID word over 18 bits in the old formats" do
      # ID word 2^18, Creation=0
      for binary <- [
            <<131, 101, 119, 1, ?n, 262_144::32, 0>>,
            <<131, 114, 1::16, 119, 1, ?n, 0, 262_144::32>>
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid external representation of a term"),
                     {:erlang, :binary_to_term, [binary]}
      end
    end

    # The expected references come from build_ref/3, since list_to_ref/1 refuses a middle word over
    # the node's scheduler count.
    test "gives the node's own references 3 ID words" do
      # NEWER_REFERENCE_EXT (90), Creation=0
      for {id_words, expected_id_words} <- [
            {[7], [7, 0, 0]},
            {[7, 8], [7, 8, 0]},
            {[7, 0, 9], [7, 0, 9]},
            {[7, 0, 9, 10, 11], [7, 0, 9]}
          ] do
        assert build_ref(:nonode@nohost, 0, id_words) ==
                 build_ref(:nonode@nohost, 0, expected_id_words)
      end
    end

    test "limits only the first ID word of the node's own references, to 18 bits" do
      ref = build_ref(:nonode@nohost, 0, [262_143, 4_294_967_295, 4_294_967_295])

      assert :erlang.ref_to_list(ref) == ~c"#Ref<0.4294967295.4294967295.262143>"

      # NEWER_REFERENCE_EXT (90), Creation=0
      for binary <- [
            <<131, 90, 1::16, 119, 13, "nonode@nohost", 0::32, 262_144::32>>,
            <<131, 90, 3::16, 119, 13, "nonode@nohost", 0::32, 262_144::32, 4_294_967_295::32,
              4_294_967_295::32>>
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid external representation of a term"),
                     {:erlang, :binary_to_term, [binary]}
      end

      # Another creation means another node.
      other_ref = build_ref(:nonode@nohost, 1, [262_144])

      assert to_string(:erlang.ref_to_list(other_ref)) =~ ~r/^#Ref<\d+\.262144>$/
    end

    test "decodes a first ID word over 18 bits in NEWER_REFERENCE_EXT" do
      binary = <<131, 90, 1::16, 119, 1, ?n, 1::32, 262_144::32>>
      ref = :erlang.binary_to_term(binary)

      assert to_string(:erlang.ref_to_list(ref)) =~ ~r/^#Ref<\d+\.262144>$/
    end
  end

  describe "binary_to_term/1, PIDs" do
    test "decodes PID_EXT" do
      # Manually construct PID_EXT binary
      # 131 - VERSION, 103 - PID_EXT, then node atom, ID, Serial, Creation
      binary =
        <<131, 103, 119, 13, "nonode@nohost", 0, 0, 0, 100, 0, 0, 0, 50, 0>>

      result = :erlang.binary_to_term(binary)

      assert is_pid(result)
      assert node(result) == :nonode@nohost
      assert :erlang.pid_to_list(result) == ~c"<0.100.50>"
    end

    test "decodes NEW_PID_EXT" do
      # NEW_PID_EXT of nonode@nohost, ID=100, Serial=50, Creation=0
      binary = <<131, 88, 119, 13, "nonode@nohost", 100::32, 50::32, 0::32>>
      result = :erlang.binary_to_term(binary)

      assert is_pid(result)
      assert node(result) == :nonode@nohost
      assert :erlang.pid_to_list(result) == ~c"<0.100.50>"
    end

    test "decodes the same NEW_PID_EXT twice into equal PIDs" do
      binary = <<131, 88, 119, 13, "nonode@nohost", 0, 0, 0, 100, 0, 0, 0, 50, 0, 0, 0, 0>>

      assert :erlang.binary_to_term(binary) === :erlang.binary_to_term(binary)
    end

    test "decodes NEW_PID_EXT into a PID equal to the one the server sends" do
      # NEW_PID_EXT of nonode@nohost, ID=11, Serial=222, Creation=0
      binary = <<131, 88, 119, 13, "nonode@nohost", 0, 0, 0, 11, 0, 0, 0, 222, 0, 0, 0, 0>>

      result = :erlang.binary_to_term(binary)
      expected = pid("0.11.222")

      assert result === expected
      assert :erlang.<(result, expected) == false
      assert :erlang.>(result, expected) == false
    end

    test "decodes PIDs of different nodes with the same serial and creation, which order by id" do
      # NEW_PID_EXT of a@host, ID=2, Serial=5, Creation=1
      pid_1 =
        :erlang.binary_to_term(<<131, 88, 119, 6, "a@host", 0, 0, 0, 2, 0, 0, 0, 5, 0, 0, 0, 1>>)

      # NEW_PID_EXT of b@host, ID=1, Serial=5, Creation=1
      pid_2 =
        :erlang.binary_to_term(<<131, 88, 119, 6, "b@host", 0, 0, 0, 1, 0, 0, 0, 5, 0, 0, 0, 1>>)

      assert :erlang.<(pid_2, pid_1) == true
      assert :erlang.<(pid_1, pid_2) == false
    end

    test "decodes the largest ID and serial of the node's own PID" do
      binary = <<131, 88, 119, 13, "nonode@nohost", 268_435_455::32, 4_294_967_295::32, 0::32>>
      pid = :erlang.binary_to_term(binary)

      assert :erlang.pid_to_list(pid) == ~c"<0.268435455.4294967295>"
    end

    test "raises ArgumentError for PID_EXT with a too large ID of the node's own PID" do
      binary = <<131, 103, 119, 13, "nonode@nohost", 268_435_456::32, 0::32, 0::8>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for NEW_PID_EXT with a too large ID of the node's own PID" do
      binary = <<131, 88, 119, 13, "nonode@nohost", 268_435_456::32, 0::32, 0::32>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "decodes an ID over 28 bits of another node's PID" do
      # NEW_PID_EXT (88), Node=ATOM "n", ID=2^28, Serial=0, Creation=1
      binary = <<131, 88, 100, 0, 1, ?n, 16, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1>>
      pid = :erlang.binary_to_term(binary)

      assert to_string(:erlang.pid_to_list(pid)) =~ ~r/^<\d+\.268435456\.0>$/
    end

    test "raises ArgumentError for NEW_PID_EXT with a non-atom node" do
      # NEW_PID_EXT (88), Node=SMALL_INTEGER_EXT 1 (not an atom), ID=1,
      # Serial=2, Creation=3
      binary = <<131, 88, 97, 1, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0, 3>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for PID_EXT with a creation over 3" do
      # PID_EXT (103) of node n, ID=5, Serial=0
      for binary <- [
            <<131, 103, 119, 1, ?n, 5::32, 0::32, 4>>,
            <<131, 103, 119, 1, ?n, 5::32, 0::32, 255>>
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid external representation of a term"),
                     {:erlang, :binary_to_term, [binary]}
      end
    end
  end

  describe "binary_to_term/1, ports" do
    test "decodes PORT_EXT" do
      # Manually construct PORT_EXT binary
      # 131 - VERSION, 102 - PORT_EXT, then node atom, ID, Creation
      binary = <<131, 102, 119, 13, "nonode@nohost", 0, 0, 0, 5, 0>>
      result = :erlang.binary_to_term(binary)

      assert is_port(result)
      assert node(result) == :nonode@nohost
      assert :erlang.port_to_list(result) == ~c"#Port<0.5>"
    end

    test "decodes NEW_PORT_EXT" do
      # Manually construct NEW_PORT_EXT binary
      # 131 - VERSION, 89 - NEW_PORT_EXT, then node atom, ID (4 bytes), Creation (4 bytes)
      binary = <<131, 89, 119, 13, "nonode@nohost", 0, 0, 0, 5, 0, 0, 0, 0>>
      result = :erlang.binary_to_term(binary)

      assert is_port(result)
      assert node(result) == :nonode@nohost
      assert :erlang.port_to_list(result) == ~c"#Port<0.5>"
    end

    test "decodes V4_PORT_EXT" do
      # V4_PORT_EXT of nonode@nohost, ID=5, Creation=0
      binary = <<131, 120, 119, 13, "nonode@nohost", 5::64, 0::32>>
      result = :erlang.binary_to_term(binary)

      assert is_port(result)
      assert node(result) == :nonode@nohost
      assert :erlang.port_to_list(result) == ~c"#Port<0.5>"
    end

    test "decodes a V4_PORT_EXT id over 2^53 exactly" do
      # ID = 2^53 + 1, Creation = 0
      binary = <<131, 120, 119, 13, "nonode@nohost", 9_007_199_254_740_993::64, 0::32>>
      result = :erlang.binary_to_term(binary)

      assert :erlang.port_to_list(result) == ~c"#Port<0.9007199254740993>"
    end

    test "decodes V4_PORT_EXT ids either side of 2^53 into different ports" do
      # IDs 2^53 and 2^53 + 1, Creation = 0
      binary_1 = <<131, 120, 119, 13, "nonode@nohost", 9_007_199_254_740_992::64, 0::32>>
      binary_2 = <<131, 120, 119, 13, "nonode@nohost", 9_007_199_254_740_993::64, 0::32>>

      refute :erlang.binary_to_term(binary_1) === :erlang.binary_to_term(binary_2)
    end

    test "decodes the same V4_PORT_EXT twice into equal ports" do
      binary = <<131, 120, 119, 13, "nonode@nohost", 0, 0, 0, 0, 0, 0, 0, 5, 0, 0, 0, 0>>

      assert :erlang.binary_to_term(binary) === :erlang.binary_to_term(binary)
    end

    test "raises ArgumentError for V4_PORT_EXT with a non-atom node" do
      # V4_PORT_EXT (120), Node=SMALL_INTEGER_EXT 1 (not an atom), ID=5
      # (8 bytes), Creation=0 (4 bytes)
      binary = <<131, 120, 97, 1, 0, 0, 0, 0, 0, 0, 0, 5, 0, 0, 0, 0>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for PORT_EXT with a creation over 3" do
      # PORT_EXT (102) of node n, ID=5
      for binary <- [
            <<131, 102, 119, 1, ?n, 5::32, 4>>,
            <<131, 102, 119, 1, ?n, 5::32, 255>>
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid external representation of a term"),
                     {:erlang, :binary_to_term, [binary]}
      end
    end

    test "decodes the largest ID of the node's own port" do
      binary = <<131, 120, 119, 13, "nonode@nohost", 1_152_921_504_606_846_975::64, 0::32>>
      port = :erlang.binary_to_term(binary)

      assert :erlang.port_to_list(port) == ~c"#Port<0.1152921504606846975>"
    end

    test "raises ArgumentError for V4_PORT_EXT with a too large ID of the node's own port" do
      binary = <<131, 120, 119, 13, "nonode@nohost", 1_152_921_504_606_846_976::64, 0::32>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "decodes an ID over 60 bits of another node's port" do
      binary = <<131, 120, 119, 1, ?n, 1_152_921_504_606_846_976::64, 0::32>>
      port = :erlang.binary_to_term(binary)

      assert to_string(:erlang.port_to_list(port)) =~ ~r/^#Port<\d+\.1152921504606846976>$/
    end
  end

  describe "binary_to_term/1, exports (function captures)" do
    test "decodes EXPORT_EXT (function capture)" do
      # EXPORT_EXT of &Enum.map/2
      binary = <<131, 113, 119, 11, "Elixir.Enum", 119, 3, "map", 97, 2>>
      result = :erlang.binary_to_term(binary)

      assert is_function(result, 2)
      assert Function.info(result, :module) == {:module, Enum}
      assert Function.info(result, :name) == {:name, :map}
    end

    test "decodes a capture of an Elixir function that can be called" do
      binary = :erlang.term_to_binary(&Module1.fun_2/2)
      result = :erlang.binary_to_term(binary)

      assert result.(3, 4) == 7
    end

    test "decodes a capture of an Erlang function that can be called" do
      binary = :erlang.term_to_binary(&:erlang.+/2)
      result = :erlang.binary_to_term(binary)

      assert result.(2, 3) == 5
    end

    test "decodes a capture equal to the one make_fun/3 gives" do
      elixir_binary = :erlang.term_to_binary(&Enum.map/2)
      erlang_binary = :erlang.term_to_binary(&:erlang.+/2)

      assert :erlang.binary_to_term(elixir_binary) === :erlang.make_fun(Enum, :map, 2)
      assert :erlang.binary_to_term(erlang_binary) === :erlang.make_fun(:erlang, :+, 2)
    end

    test "decodes EXPORT_EXT with arity encoded as INTEGER_EXT" do
      binary = <<131, 113, 119, 11, "Elixir.Enum", 119, 3, "map", 98, 0, 0, 0, 2>>

      assert :erlang.binary_to_term(binary) == (&Enum.map/2)
    end

    test "decodes EXPORT_EXT with the maximum arity 255" do
      binary = <<131, 113, 119, 11, "Elixir.Enum", 119, 3, "map", 97, 255>>

      assert is_function(:erlang.binary_to_term(binary), 255)
    end

    test "raises ArgumentError for EXPORT_EXT with non-atom module" do
      # EXPORT_EXT (113), Module = SMALL_INTEGER_EXT 5 (not an atom),
      # Function = ATOM_EXT "f", Arity = SMALL_INTEGER_EXT 2
      binary = <<131, 113, 97, 5, 100, 0, 1, ?f, 97, 2>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for EXPORT_EXT with non-atom function" do
      # EXPORT_EXT (113), Module = ATOM_EXT "m", Function = SMALL_INTEGER_EXT 5,
      # Arity = SMALL_INTEGER_EXT 2
      binary = <<131, 113, 100, 0, 1, ?m, 97, 5, 97, 2>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for EXPORT_EXT with non-integer arity" do
      # EXPORT_EXT (113), Module = ATOM_EXT "m", Function = ATOM_EXT "f",
      # Arity = ATOM_EXT "a" (not an integer)
      binary = <<131, 113, 100, 0, 1, ?m, 100, 0, 1, ?f, 100, 0, 1, ?a>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for EXPORT_EXT with arity over 255" do
      # &Enum.map with Arity = INTEGER_EXT 256
      binary = <<131, 113, 119, 11, "Elixir.Enum", 119, 3, "map", 98, 0, 0, 1, 0>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for EXPORT_EXT with negative arity" do
      # &Enum.map with Arity = INTEGER_EXT -1
      binary = <<131, 113, 119, 11, "Elixir.Enum", 119, 3, "map", 98, 255, 255, 255, 255>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for EXPORT_EXT with arity encoded as SMALL_BIG_EXT" do
      # &Enum.map with Arity = SMALL_BIG_EXT 2
      binary = <<131, 113, 119, 11, "Elixir.Enum", 119, 3, "map", 110, 1, 0, 2>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end
  end

  describe "binary_to_term/1, local funs" do
    test "decodes NEW_FUN_EXT of a fun with no env" do
      binary = new_fun_binary("erlang_test_fun_no_env", 1)
      fun = :erlang.binary_to_term(binary)

      assert :erlang.fun_info(fun) == [
               pid: pid("0.0.0"),
               module: :erlang_test_fun_no_env,
               new_index: 0,
               new_uniq: :binary.copy(<<1>>, 16),
               index: 0,
               uniq: 123,
               name: [],
               arity: 1,
               env: [],
               type: :local
             ]

      assert inspect(fun) == "#Function<0.123/1 in :erlang_test_fun_no_env>"
    end

    test "decodes NEW_FUN_EXT of a fun with env" do
      env = [1, :a, "x"]
      binary = new_fun_binary("erlang_test_fun_env", 2, index: 2, arity: 2, env: env)
      fun = :erlang.binary_to_term(binary)

      assert :erlang.fun_info(fun, :env) == {:env, env}
      assert :erlang.fun_info(fun, :arity) == {:arity, 2}
      assert inspect(fun) == "#Function<2.123/2 in :erlang_test_fun_env>"
    end

    test "decodes NEW_FUN_EXT with a wrong size" do
      binary = new_fun_binary("erlang_test_fun_wrong_size", 3, size: 0)

      fun = :erlang.binary_to_term(binary)

      assert :erlang.fun_info(fun, :module) ==
               {:module, :erlang_test_fun_wrong_size}
    end

    test "decodes NEW_FUN_EXT with the new index 2^32 - 1 as -1" do
      binary =
        new_fun_binary("erlang_test_fun_max_index", 4,
          index: 0xFFFFFFFF,
          old_index: <<98, -1::signed-32>>
        )

      fun = :erlang.binary_to_term(binary)

      assert :erlang.fun_info(fun, :new_index) == {:new_index, -1}
      assert :erlang.fun_info(fun, :index) == {:index, -1}
    end

    test "decodes NEW_FUN_EXT with an old index other than the new index" do
      binary = new_fun_binary("erlang_test_fun_old_index", 5, index: 3, old_index: <<97, 9>>)
      fun = :erlang.binary_to_term(binary)

      assert :erlang.fun_info(fun, :new_index) == {:new_index, 3}
      assert :erlang.fun_info(fun, :index) == {:index, 9}
      assert inspect(fun) == "#Function<3.123/1 in :erlang_test_fun_old_index>"

      # From the arity through the old uniq, since the pid's node and so the size differ.
      length = 1 + 16 + 4 + 4 + 2 + byte_size("erlang_test_fun_old_index") + 2 + 2

      assert binary_part(:erlang.term_to_binary(fun), 6, length) == binary_part(binary, 6, length)
    end

    test "decodes NEW_FUN_EXT with the pid as PID_EXT" do
      pid = <<103, 119, 13, "nonode@nohost", 0::32, 0::32, 0>>
      binary = new_fun_binary("erlang_test_fun_old_pid", 6, pid: pid)

      fun = :erlang.binary_to_term(binary)

      assert :erlang.fun_info(fun, :module) ==
               {:module, :erlang_test_fun_old_pid}
    end

    test "calling a fun decoded from NEW_FUN_EXT whose module isn't there raises UndefinedFunctionError" do
      binary = new_fun_binary("erlang_test_fun_call", 7)
      fun = :erlang.binary_to_term(binary)

      assert_raise UndefinedFunctionError, fn -> fun.(1) end
    end

    test "funs decoded from NEW_FUN_EXT are == when only their new uniqs differ, and not ===" do
      binary = new_fun_binary("erlang_test_fun_equality", 8, env: [1])
      other_version_binary = new_fun_binary("erlang_test_fun_equality", 9, env: [1])

      fun = :erlang.binary_to_term(binary)
      other_version_fun = :erlang.binary_to_term(other_version_binary)

      assert fun == :erlang.binary_to_term(binary)
      assert fun === :erlang.binary_to_term(binary)
      assert fun == other_version_fun
      refute fun === other_version_fun
      assert map_size(%{fun => 1, other_version_fun => 2}) == 2
    end

    # OTP 28 decodes these.
    if String.to_integer(System.otp_release()) >= 29 do
      test "raises ArgumentError for NEW_FUN_EXT with the old index as SMALL_BIG_EXT" do
        binary = new_fun_binary("erlang_test_fun_big_old_index", 10, old_index: <<110, 1, 0, 0>>)

        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid external representation of a term"),
                     {:erlang, :binary_to_term, [binary]}
      end

      test "raises ArgumentError for NEW_FUN_EXT with the old uniq as SMALL_BIG_EXT" do
        binary = new_fun_binary("erlang_test_fun_big_old_uniq", 11, old_uniq: <<110, 1, 0, 123>>)

        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid external representation of a term"),
                     {:erlang, :binary_to_term, [binary]}
      end
    end

    test "raises ArgumentError for NEW_FUN_EXT with over 255 free vars" do
      binary = new_fun_binary("erlang_test_fun_num_free", 12, num_free: 256)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for NEW_FUN_EXT with a module that isn't an atom" do
      binary = new_fun_binary("erlang_test_fun_bad_module", 13, module: <<97, 5>>)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for NEW_FUN_EXT with the old index as a float" do
      binary =
        new_fun_binary("erlang_test_fun_float_old_index", 14, old_index: <<70, 0::64>>)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for NEW_FUN_EXT with an atom as the pid" do
      binary = new_fun_binary("erlang_test_fun_atom_pid", 15, pid: <<119, 1, ?x>>)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for truncated NEW_FUN_EXT" do
      binary = new_fun_binary("erlang_test_fun_truncated", 16, env: [1])
      truncated = binary_part(binary, 0, byte_size(binary) - 1)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [truncated]}
    end

    test "encodes a decoded fun to the same bytes, but for the pid" do
      pid = <<88, 119, 13, "nonode@nohost", 5::32, 6::32, 0::32>>
      binary = new_fun_binary("erlang_test_fun_reencoded", 20, env: [1], pid: pid)
      expected = new_fun_binary("erlang_test_fun_reencoded", 20, env: [1])

      result =
        binary
        |> :erlang.binary_to_term()
        |> :erlang.term_to_binary()

      assert result == expected
    end
  end

  describe "binary_to_term/1, native records" do
    # OTP 28 has no native records.
    if String.to_integer(System.otp_release()) >= 29 do
      test "decodes RECORD_EXT of an exported record, fields in declaration order" do
        binary =
          <<131, 67, 0, 0, 0, 2, 1, 119, 6, "my_mod", 119, 6, "my_rec", 119, 1, "y", 119, 1, "x",
            97, 1, 97, 2>>

        assert :erlang.binary_to_term(binary) ===
                 Hologram.NativeRecord.from_parts(:my_mod, :my_rec, true, y: 1, x: 2)
      end

      test "decodes RECORD_EXT of a non-exported record" do
        binary =
          <<131, 67, 0, 0, 0, 1, 0, 119, 6, "my_mod", 119, 6, "my_rec", 119, 1, "x", 97, 1>>

        assert :erlang.binary_to_term(binary) ===
                 Hologram.NativeRecord.from_parts(:my_mod, :my_rec, false, x: 1)
      end

      test "decodes RECORD_EXT without fields" do
        binary = <<131, 67, 0, 0, 0, 0, 1, 119, 6, "my_mod", 119, 6, "my_rec">>

        assert :erlang.binary_to_term(binary) ===
                 Hologram.NativeRecord.from_parts(:my_mod, :my_rec, true, [])
      end

      test "decodes RECORD_EXT nested in a record and a tuple" do
        inner = Hologram.NativeRecord.from_parts(:my_mod, :my_rec, false, x: 1)
        term = {Hologram.NativeRecord.from_parts(:my_mod, :my_rec, true, x: inner), 5}

        binary =
          <<131, 104, 2, 67, 0, 0, 0, 1, 1, 119, 6, "my_mod", 119, 6, "my_rec", 119, 1, "x", 67,
            0, 0, 0, 1, 0, 119, 6, "my_mod", 119, 6, "my_rec", 119, 1, "x", 97, 1, 97, 5>>

        assert :erlang.binary_to_term(binary) === term
      end

      test "decodes RECORD_EXT with Latin-1 atoms" do
        binary = <<131, 67, 0, 0, 0, 1, 1, 115, 1, 233, 100, 0, 1, "r", 100, 0, 1, "f", 97, 1>>

        assert :erlang.binary_to_term(binary) ===
                 Hologram.NativeRecord.from_parts(:é, :r, true, f: 1)
      end

      test "raises ArgumentError for RECORD_EXT with an exported byte other than 0 and 1" do
        # my_mod:my_rec, exported byte = 2
        binary = <<131, 67, 0, 0, 0, 0, 2, 119, 6, "my_mod", 119, 6, "my_rec">>

        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid external representation of a term"),
                     {:erlang, :binary_to_term, [binary]}
      end

      test "raises ArgumentError for RECORD_EXT with non-atom module" do
        # Module = SMALL_INTEGER_EXT 1
        binary = <<131, 67, 0, 0, 0, 0, 1, 97, 1, 119, 6, "my_rec">>

        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid external representation of a term"),
                     {:erlang, :binary_to_term, [binary]}
      end

      test "raises ArgumentError for RECORD_EXT with non-atom name" do
        # Name = SMALL_INTEGER_EXT 1
        binary = <<131, 67, 0, 0, 0, 0, 1, 119, 6, "my_mod", 97, 1>>

        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid external representation of a term"),
                     {:erlang, :binary_to_term, [binary]}
      end

      test "raises ArgumentError for RECORD_EXT with non-atom field name" do
        # field name = SMALL_INTEGER_EXT 1
        binary = <<131, 67, 0, 0, 0, 1, 1, 119, 6, "my_mod", 119, 6, "my_rec", 97, 1, 97, 1>>

        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid external representation of a term"),
                     {:erlang, :binary_to_term, [binary]}
      end

      test "raises ArgumentError for RECORD_EXT with duplicate field names" do
        # field names x, y, x
        binary =
          <<131, 67, 0, 0, 0, 3, 1, 119, 6, "my_mod", 119, 6, "my_rec", 119, 1, "x", 119, 1, "y",
            119, 1, "x", 97, 1, 97, 2, 97, 3>>

        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid external representation of a term"),
                     {:erlang, :binary_to_term, [binary]}
      end

      test "raises ArgumentError for RECORD_EXT with field count exceeding data" do
        # 2 fields, 1 value
        binary =
          <<131, 67, 0, 0, 0, 2, 1, 119, 6, "my_mod", 119, 6, "my_rec", 119, 1, "x", 119, 1, "y",
            97, 1>>

        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid external representation of a term"),
                     {:erlang, :binary_to_term, [binary]}
      end
    end
  end

  describe "binary_to_term/1, complex nested structures" do
    test "decodes Code.fetch_docs/1 style tuple" do
      term = {:docs_v1, 1, :elixir, "text/markdown", %{}, %{}, []}
      binary = :erlang.term_to_binary(term)

      assert :erlang.binary_to_term(binary) == term
    end

    test "decodes complex nested structure" do
      term =
        {:docs_v1, 1, :elixir, "text/markdown", %{"en" => "Module docs"}, %{since: "1.0.0"},
         [{{:function, :my_func, 2}, 10, ["signature"], %{}, %{}}]}

      binary = :erlang.term_to_binary(term)

      assert :erlang.binary_to_term(binary) == term
    end
  end

  describe "binary_to_term/1, deeply nested terms" do
    test "improperList" do
      term = nest_deeply(1, &[&1 | 1])
      binary = :erlang.term_to_binary(term)

      assert :erlang.binary_to_term(binary) == term
    end

    test "list" do
      term = nest_deeply(1, &[&1])
      binary = :erlang.term_to_binary(term)

      assert :erlang.binary_to_term(binary) == term
    end

    test "mapKey" do
      term = nest_deeply(1, &%{&1 => 1})
      binary = :erlang.term_to_binary(term)

      assert :erlang.binary_to_term(binary) == term
    end

    test "mapValue" do
      term = nest_deeply(1, &%{a: &1})
      binary = :erlang.term_to_binary(term)

      assert :erlang.binary_to_term(binary) == term
    end

    test "tuple" do
      term = nest_deeply(1, &{&1})
      binary = :erlang.term_to_binary(term)

      assert :erlang.binary_to_term(binary) == term
    end

    test "mix" do
      term = nest_deeply(1, &[[%{%{a: {&1}} => 1}] | 1], div(@deep_nesting, 5))

      binary = :erlang.term_to_binary(term)

      assert :erlang.binary_to_term(binary) == term
    end

    test "LIST_EXT in the tail of LIST_EXT" do
      opening = :binary.copy(<<108, 0, 0, 0, 1, 97, 1>>, @deep_nesting)
      binary = <<131, opening::binary, 106>>

      assert :erlang.binary_to_term(binary) == List.duplicate(1, @deep_nesting)
    end

    test "LIST_EXT with length 0 in the tail of LIST_EXT with length 0" do
      opening = :binary.copy(<<108, 0, 0, 0, 0>>, @deep_nesting)
      binary = <<131, opening::binary, 97, 1>>

      assert :erlang.binary_to_term(binary) == 1
    end

    test "map with several keys on each level of nested keys" do
      opening = :binary.copy(<<116, 0, 0, 0, 2>>, @deep_nesting)
      closing = :binary.copy(<<97, 1, 97, 5, 97, 6>>, @deep_nesting)
      binary = <<131, opening::binary, 97, 1, closing::binary>>

      assert :erlang.binary_to_term(binary) == nest_deeply(1, &%{&1 => 1, 5 => 6})
    end

    # OTP 28 has no native records.
    if String.to_integer(System.otp_release()) >= 29 do
      test "RECORD_EXT" do
        # my_mod:my_rec with a field x, not exported
        opening =
          :binary.copy(
            <<67, 0, 0, 0, 1, 0, 119, 6, "my_mod", 119, 6, "my_rec", 119, 1, "x">>,
            @deep_nesting
          )

        expected =
          nest_deeply(1, &Hologram.NativeRecord.from_parts(:my_mod, :my_rec, false, x: &1))

        assert :erlang.binary_to_term(<<131, opening::binary, 97, 1>>) == expected
      end
    end
  end

  describe "binary_to_term/1, compressed terms" do
    test "decodes compressed term (COMPRESSED tag 80) with repeated string" do
      # Real Erlang-generated compressed term for String.duplicate("hello", 100)
      # Generated with: :erlang.term_to_binary(String.duplicate("hello", 100), [compressed: 9])
      binary =
        <<131, 80, 0, 0, 1, 249, 120, 218, 203, 101, 96, 96, 252, 146, 145, 154, 147, 147, 63, 74,
          140, 40, 2, 0, 21, 94, 209, 51>>

      expected = String.duplicate("hello", 100)

      assert :erlang.binary_to_term(binary) == expected
    end

    test "decodes compressed term with list of tuples" do
      # Real Erlang-generated compressed term for a list of 50 identical tuples
      # Generated with: :erlang.term_to_binary(List.duplicate({:ok, 42}, 50), [compressed: 9])
      binary =
        <<131, 80, 0, 0, 1, 150, 120, 218, 203, 97, 96, 96, 48, 202, 96, 42, 103, 202, 207, 78,
          212, 26, 165, 7, 7, 157, 5, 0, 189, 136, 115, 25>>

      expected = List.duplicate({:ok, 42}, 50)

      assert :erlang.binary_to_term(binary) == expected
    end

    test "ignores bytes after the compressed data" do
      # The term of the first test with 3 bytes added
      binary =
        <<131, 80, 0, 0, 1, 249, 120, 218, 203, 101, 96, 96, 252, 146, 145, 154, 147, 147, 63, 74,
          140, 40, 2, 0, 21, 94, 209, 51, 99, 99, 99>>

      expected = String.duplicate("hello", 100)

      assert :erlang.binary_to_term(binary) == expected
    end

    test "raises ArgumentError for compressed term with truncated uncompressed size" do
      # COMPRESSED tag but missing uncompressed size bytes
      binary = <<131, 80, 0, 0>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for compressed term with invalid zlib data" do
      # COMPRESSED tag with invalid compressed data
      binary = <<131, 80, 0, 0, 0, 2, 255, 255, 255>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for compressed term with size mismatch" do
      # The term of the first test, with a size 1 byte lower and 1 byte higher than its 505 bytes
      for size <- [504, 506] do
        binary =
          <<131, 80, size::32, 120, 218, 203, 101, 96, 96, 252, 146, 145, 154, 147, 147, 63, 74,
            140, 40, 2, 0, 21, 94, 209, 51>>

        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid external representation of a term"),
                     {:erlang, :binary_to_term, [binary]}
      end
    end

    test "raises ArgumentError for nested COMPRESSED tag" do
      # SMALL_TUPLE_EXT (104) of arity 1 wrapping a COMPRESSED-prefixed payload.
      # OTP accepts COMPRESSED only at the top level.
      binary =
        <<131, 104, 1, 80, 0, 0, 1, 249, 120, 218, 203, 101, 96, 96, 252, 146, 145, 154, 147, 147,
          63, 74, 140, 40, 2, 0, 21, 94, 209, 51>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "ignores bytes after the term inside the compressed data" do
      # <<97, 5, 1, 2, 3>> compressed with :zlib.compress/1
      binary = <<131, 80, 5::32, 120, 156, 75, 100, 101, 100, 98, 6, 0, 2, 8, 0, 109>>

      assert :erlang.binary_to_term(binary) == 5
    end

    test "raises ArgumentError for compressed data without a term" do
      # <<>> compressed with :zlib.compress/1
      binary = <<131, 80, 0::32, 120, 156, 3, 0, 0, 0, 0, 1>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end
  end

  describe "binary_to_term/1, local form" do
    test "gives back what the encoder wrote" do
      term =
        {self(), hd(Port.list()), make_ref(), build_pid(:nonode@nohost, 1, 2, 3),
         build_pid(:n, 1, 2, 3), build_port(:n, 5, 3), build_ref(:n, 3, [1, 2]), %{a: [1, "abc"]}}

      binary = :erlang.term_to_binary(term, [:local])

      assert <<131, 121, _hash::32, _rest::binary>> = binary
      assert :erlang.binary_to_term(binary) == term
    end

    test "reads an omitted node in every identifier format" do
      own_pid = pid("0.5.6")
      own_port = port("0.5")
      own_ref = build_ref(:nonode@nohost, 0, [7, 0, 0])

      for {bytes, expected} <- [
            {<<103, 106, 5::32, 6::32, 0>>, own_pid},
            {<<88, 106, 5::32, 6::32, 0::32>>, own_pid},
            {<<102, 106, 5::32, 0>>, own_port},
            {<<89, 106, 5::32, 0::32>>, own_port},
            {<<120, 106, 5::64, 0::32>>, own_port},
            {<<101, 106, 7::32, 0>>, own_ref},
            {<<114, 1::16, 106, 0, 7::32>>, own_ref},
            {<<90, 1::16, 106, 0::32, 7::32>>, own_ref}
          ] do
        binary = local_form_binary(bytes)

        assert :erlang.binary_to_term(binary) == {expected, 1}
      end
    end

    test "ignores the creation when the node is omitted" do
      binary = local_form_binary(<<88, 106, 5::32, 6::32, 9::32>>)

      assert :erlang.binary_to_term(binary) == {pid("0.5.6"), 1}
    end

    test "raises ArgumentError for a creation over 3 in an old format when the node is omitted" do
      assert_invalid_term(local_form_binary(<<103, 106, 5::32, 6::32, 4>>))
    end

    test "raises ArgumentError for a too large ID when the node is omitted" do
      # PID ID=2^28, port ID=2^60
      assert_invalid_term(local_form_binary(<<88, 106, 268_435_456::32, 6::32, 0::32>>))

      assert_invalid_term(local_form_binary(<<120, 106, 1_152_921_504_606_846_976::64, 0::32>>))
    end

    test "ignores trailing bytes" do
      binary = :erlang.term_to_binary(self(), [:local])

      assert :erlang.binary_to_term(binary <> <<1, 2>>) == self()
    end

    test "nested in a tuple, with terms around it" do
      <<131, local::binary>> = :erlang.term_to_binary(self(), [:local])
      binary = <<131, 104, 4, 97, 1, local::binary, local::binary, 97, 2>>

      assert :erlang.binary_to_term(binary) == {1, self(), self(), 2}
    end

    test "as a map key and value and a list's tail" do
      <<131, key::binary>> = :erlang.term_to_binary(self(), [:local])
      <<131, value::binary>> = :erlang.term_to_binary(1, [:local])
      <<131, tail::binary>> = :erlang.term_to_binary([2], [:local])

      assert :erlang.binary_to_term(<<131, 116, 1::32, key::binary, value::binary>>) ==
               %{self() => 1}

      # LIST_EXT of 1 item, with STRING_EXT [2] as the tail
      assert :erlang.binary_to_term(<<131, 108, 1::32, 97, 1, tail::binary>>) == [1, 2]
    end

    test "inside compressed data, with bytes after it" do
      <<131, local::binary>> = :erlang.term_to_binary(self(), [:local])
      payload = local <> <<9>>
      binary = <<131, 80, byte_size(payload)::32, :zlib.compress(payload)::binary>>

      assert :erlang.binary_to_term(binary) == self()
    end

    test "doesn't check the hash of a local form that holds another one" do
      <<131, local::binary>> = :erlang.term_to_binary(self(), [:local])
      <<121, hash::32, _rest::binary>> = local
      binary = <<131, 121, hash + 1::32, 104, 1, local::binary>>

      assert :erlang.binary_to_term(binary) == {self()}
    end

    test "deeply nested" do
      # Only the innermost hash is checked, so the outer ones can be 0
      opening = :binary.copy(<<121, 0::32>>, @deep_nesting)
      <<131, local::binary>> = :erlang.term_to_binary(1, [:local])

      assert :erlang.binary_to_term(<<131, opening::binary, local::binary>>) == 1
    end

    test "raises ArgumentError for an omitted node after a nested local form" do
      <<131, local::binary>> = :erlang.term_to_binary(self(), [:local])

      # NEW_PID_EXT (88), Node=NIL_EXT, ID=5, Serial=6, Creation=0
      assert_invalid_term(
        <<131, 121, 0::32, 104, 2, local::binary, 88, 106, 5::32, 6::32, 0::32>>
      )
    end

    test "raises ArgumentError for a wrong hash" do
      <<131, 121, hash::32, rest::binary>> = :erlang.term_to_binary(self(), [:local])
      local = <<121, hash + 1::32, rest::binary>>

      assert_invalid_term(<<131, local::binary>>)
      assert_invalid_term(<<131, 104, 1, local::binary>>)
    end

    test "raises ArgumentError when any byte of the hash or the term changed" do
      binary = :erlang.term_to_binary(self(), [:local])

      for index <- 2..(byte_size(binary) - 1) do
        <<prefix::binary-size(^index), byte, rest::binary>> = binary

        assert_invalid_term(<<prefix::binary, Bitwise.bxor(byte, 1), rest::binary>>)
      end
    end

    test "raises ArgumentError for an omitted node outside a local form" do
      # NEW_PID_EXT (88), Node=NIL_EXT, ID=5, Serial=6, Creation=0
      own_pid = <<88, 106, 5::32, 6::32, 0::32>>
      <<131, local::binary>> = :erlang.term_to_binary(self(), [:local])

      for binary <- [
            <<131, own_pid::binary>>,
            <<131, 104, 2, local::binary, own_pid::binary>>
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid external representation of a term"),
                     {:erlang, :binary_to_term, [binary]}
      end
    end

    test "raises ArgumentError where only an atom is accepted" do
      <<131, atom::binary>> = :erlang.term_to_binary(:x, [:local])

      # PID node, then module and function of a capture, then field name of a native record
      for binary <- [
            <<131, 88, atom::binary, 5::32, 0::32, 1::32>>,
            <<131, 113, atom::binary, 119, 1, ?x, 97, 0>>,
            <<131, 113, 119, 1, ?x, atom::binary, 97, 0>>,
            <<131, 67, 1::32, 0, 119, 1, ?x, 119, 1, ?x, atom::binary, 97, 1>>
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid external representation of a term"),
                     {:erlang, :binary_to_term, [binary]}
      end
    end

    test "raises ArgumentError for a truncated local form" do
      for binary <- [<<131, 121>>, <<131, 121, 0, 0>>, <<131, 121, 0::32>>] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid external representation of a term"),
                     {:erlang, :binary_to_term, [binary]}
      end
    end

    test "raises ArgumentError for compressed data inside a local form" do
      # <<97, 1>> compressed with :zlib.compress/1
      stream = <<120, 156, 75, 100, 4, 0, 0, 197, 0, 99>>

      assert_invalid_term(local_form_binary(<<80, 2::32, stream::binary>>))
    end
  end

  describe "binary_to_term/1, error handling" do
    test "raises ArgumentError if argument is not a binary" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:erlang, :binary_to_term, [:test]}
    end

    test "raises ArgumentError if argument is a non-binary bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:erlang, :binary_to_term, [<<1::1, 0::1, 1::1>>]}
    end

    test "raises ArgumentError if binary has invalid version byte" do
      # Wrong version byte (130 instead of 131)
      binary = <<130, 97, 42>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError if binary is truncated" do
      # Only version byte, no data
      binary = <<131>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "ignores trailing bytes after a valid term" do
      # OTP decodes the prefix and silently discards any tail.
      binary = <<131, 97, 42, 99, 99, 99>>

      assert :erlang.binary_to_term(binary) == 42
    end

    test "raises ArgumentError for unsupported ETF tag (tag 50)" do
      # Tag 50 is not a valid ETF tag
      binary = <<131, 50>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "raises ArgumentError for FUN_EXT (legacy anonymous fun, tag 117)" do
      # Well-formed FUN_EXT: NumFree=0, Pid + Module + Index + Uniq.
      # OTP stopped decoding FUN_EXT in OTP 23; both runtimes reject it.
      binary =
        <<131, 117, 0, 0, 0, 0, 103, 119, 13, "nonode@nohost", 0, 0, 0, 1, 0, 0, 0, 1, 0, 119, 1,
          ?m, 97, 0, 97, 0>>

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid external representation of a term"),
                   {:erlang, :binary_to_term, [binary]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :erlang.binary_to_term(<<1>>)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :binary_to_term, [<<1>>], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "binary_to_term/2" do
    # The decoding itself is covered by the binary_to_term/1 tests.

    test "no options" do
      assert :erlang.binary_to_term(<<131, 97, 42, 99>>, []) == 42
    end
  end

  describe "binary_to_term/2, used" do
    test "plain term" do
      assert :erlang.binary_to_term(<<131, 97, 42>>, [:used]) == {42, 3}
    end

    test "nested term" do
      binary = :erlang.term_to_binary({1, "ab"})

      assert :erlang.binary_to_term(binary, [:used]) == {{1, "ab"}, 12}
    end

    test "doesn't count the bytes after the term" do
      assert :erlang.binary_to_term(<<131, 97, 42, 99, 99, 99>>, [:used]) == {42, 3}
    end

    test "compressed term" do
      # <<97, 1>> compressed with :zlib.compress/1
      binary = <<131, 80, 2::32, 120, 156, 75, 100, 4, 0, 0, 197, 0, 99>>

      assert :erlang.binary_to_term(binary, [:used]) == {1, 16}
    end

    test "doesn't count the bytes after the compressed data" do
      binary = <<131, 80, 2::32, 120, 156, 75, 100, 4, 0, 0, 197, 0, 99, "zz">>

      assert :erlang.binary_to_term(binary, [:used]) == {1, 16}
    end

    test "counts the whole compressed data when it has bytes after the term" do
      # <<97, 1, 9, 9, 9>> compressed with :zlib.compress/1
      binary = <<131, 80, 5::32, 120, 156, 75, 100, 228, 228, 228, 4, 0, 2, 36, 0, 126, "zz">>

      assert :erlang.binary_to_term(binary, [:used]) == {1, 19}
    end

    test "repeated" do
      assert :erlang.binary_to_term(<<131, 97, 42>>, [:used, :used]) == {42, 3}
    end
  end

  describe "binary_to_term/2, safe" do
    test "alone" do
      assert :erlang.binary_to_term(<<131, 97, 42>>, [:safe]) == 42
    end

    test "with used" do
      assert :erlang.binary_to_term(<<131, 97, 42>>, [:safe, :used]) == {42, 3}
    end

    test "atoms that exist" do
      assert :erlang.binary_to_term(<<131, 119, 3, "abc">>, [:safe]) == :abc
      assert :erlang.binary_to_term(<<131, 104, 2, 119, 3, "abc", 97, 1>>, [:safe]) == {:abc, 1}
    end

    # No atom has the name of a new reference.

    test "refuses an atom that doesn't exist, and doesn't make it" do
      name = inspect(make_ref())
      unknown = <<119, byte_size(name), name::binary>>

      assert_unsafe_term(<<131, unknown::binary>>)
      assert_unsafe_term(<<131, unknown::binary>>, [:safe, :used])
      assert_unsafe_term(<<131, 104, 2, 97, 1, unknown::binary>>)

      assert_raise ArgumentError, fn -> :erlang.binary_to_existing_atom(name, :utf8) end
    end

    test "refuses an atom that doesn't exist in each atom format" do
      name = inspect(make_ref())
      size = byte_size(name)

      assert_unsafe_term(<<131, 100, size::16, name::binary>>)
      assert_unsafe_term(<<131, 115, size, name::binary>>)
      assert_unsafe_term(<<131, 118, size::16, name::binary>>)
      assert_unsafe_term(<<131, 119, size, name::binary>>)

      assert_raise ArgumentError, fn -> :erlang.binary_to_existing_atom(name, :utf8) end
    end

    test "makes an atom that doesn't exist without the option" do
      name_1 = inspect(make_ref())
      name_2 = inspect(make_ref())

      for name <- [name_1, name_2] do
        assert_raise ArgumentError, fn -> :erlang.binary_to_existing_atom(name, :utf8) end
      end

      result_1 = :erlang.binary_to_term(<<131, 119, byte_size(name_1), name_1::binary>>, [])
      result_2 = :erlang.binary_to_term(<<131, 119, byte_size(name_2), name_2::binary>>)

      assert :erlang.binary_to_existing_atom(name_1, :utf8) == result_1
      assert :erlang.binary_to_existing_atom(name_2, :utf8) == result_2
    end

    test "refuses an external fun whose module or function doesn't exist as an atom" do
      name = inspect(make_ref())
      unknown = <<119, byte_size(name), name::binary>>
      known = <<119, 5, "lists">>

      assert_unsafe_term(<<131, 113, unknown::binary, known::binary, 97, 2>>)
      assert_unsafe_term(<<131, 113, known::binary, unknown::binary, 97, 2>>)
    end

    @tag server_only:
           "the BEAM refuses a function that no loaded module exports, the client accepts it until #3306 is fixed"
    test "refuses an external fun of atoms that exist, whose function doesn't exist" do
      assert_unsafe_term(<<131, 113, 119, 5, "lists", 119, 3, "map", 97, 77>>)
    end

    test "refuses a PID, port or reference whose node doesn't exist as an atom" do
      name = inspect(make_ref())
      node = <<119, byte_size(name), name::binary>>

      assert_unsafe_term(<<131, 88, node::binary, 1::32, 0::32, 5::32>>)
      assert_unsafe_term(<<131, 120, node::binary, 1::64, 5::32>>)
      assert_unsafe_term(<<131, 90, 1::16, node::binary, 5::32, 1::32>>)
    end

    test "accepts a PID and a reference of this node" do
      for term <- [self(), make_ref()] do
        binary = :erlang.term_to_binary(term)

        assert :erlang.binary_to_term(binary, [:safe]) == term
      end
    end

    test "refuses a fun whose module doesn't exist as an atom" do
      name = inspect(make_ref())
      unknown = <<119, byte_size(name), name::binary>>
      known = <<119, 5, "lists">>

      # NEW_FUN_EXT with no free vars, and a PID_EXT at the end
      fun_binary = fn module ->
        <<131, 112, 0::32, 1, 0::128, 0::32, 0::32, module::binary, 97, 0, 97, 0, 103,
          known::binary, 1::32, 0::32, 0>>
      end

      known_binary = fun_binary.(known)

      assert is_function(:erlang.binary_to_term(known_binary, [:safe]), 1)
      assert_unsafe_term(fun_binary.(unknown))
    end

    if String.to_integer(System.otp_release()) >= 29 do
      test "refuses a native record whose module, name or field doesn't exist as an atom" do
        name = inspect(make_ref())
        unknown = <<119, byte_size(name), name::binary>>
        known = <<119, 5, "lists">>

        assert_unsafe_term(<<131, 67, 0::32, 0, unknown::binary, known::binary>>)
        assert_unsafe_term(<<131, 67, 0::32, 0, known::binary, unknown::binary>>)

        assert_unsafe_term(
          <<131, 67, 1::32, 0, known::binary, known::binary, unknown::binary, 97, 1>>
        )
      end
    end
  end

  describe "binary_to_term/2, errors" do
    test "options not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a list"),
                   {:erlang, :binary_to_term, [<<131, 97, 42>>, :used]}
    end

    test "options not a proper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a proper list"),
                   {:erlang, :binary_to_term, [<<131, 97, 42>>, [:used | :a]]}
    end

    test "invalid option" do
      for opt <- [{:used, true}, :unsafe] do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "invalid option in list"),
                     {:erlang, :binary_to_term, [<<131, 97, 42>>, [opt]]}
      end
    end

    test "checks the options before the binary's content" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid option in list"),
                   {:erlang, :binary_to_term, [<<1>>, [:a]]}
    end

    test "invalid option next to a non-binary" do
      assert_error ArgumentError,
                   "errors were found at the given arguments:\n\n  * 1st argument: not a binary\n  * 2nd argument: invalid option in list\n",
                   {:erlang, :binary_to_term, [:a, [:a]]}
    end

    test "not a binary" do
      for term <- [:a, <<1::1, 0::1, 1::1>>] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not a binary"),
                     {:erlang, :binary_to_term, [term, [:used]]}
      end
    end

    test "invalid content" do
      for binary <- [<<>>, <<1>>, <<131>>, <<131, 80, 2::32, 1>>] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid external representation of a term"),
                     {:erlang, :binary_to_term, [binary, [:used]]}
      end
    end

    test "invalid content with safe" do
      assert_error ArgumentError,
                   build_argument_error_msg(
                     1,
                     "invalid or unsafe external representation of a term"
                   ),
                   {:erlang, :binary_to_term, [<<1>>, [:safe]]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :erlang.binary_to_term(<<1>>, [:used])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :binary_to_term, [<<1>>, [:used]],
                [error_info: %{module: :erl_erts_errors}]}
    end

    test "error frame carries the cause for invalid options" do
      top_frame =
        try do
          :erlang.binary_to_term(<<1>>, [:a])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :binary_to_term, [<<1>>, [:a]],
                [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
    end
  end

  describe "bit_size/1" do
    test "bitstring" do
      assert :erlang.bit_size(<<2::7>>) == 7
    end

    test "not bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a bitstring"),
                   {:erlang, :bit_size, [:abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.bit_size(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :bit_size, [:abc], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "bitstring_to_list/1" do
    test "bytes-based binary" do
      assert :erlang.bitstring_to_list(<<1, 2, 255>>) === [1, 2, 255]
    end

    test "text-based binary" do
      assert :erlang.bitstring_to_list("ał") === [97, 197, 130]
    end

    test "empty binary" do
      assert :erlang.bitstring_to_list("") === []
    end

    test "whole bytes and leftover bits" do
      assert :erlang.bitstring_to_list(<<1, 2, 5::4>>) === [1, 2, <<5::4>>]
    end

    test "only leftover bits" do
      assert :erlang.bitstring_to_list(<<5::3>>) === [<<5::3>>]
    end

    test "part of a bitstring that starts in the middle of a byte" do
      <<_skipped::4, part::bitstring-size(15), _rest::bitstring>> = <<0xF0, 0x1A, 0xBC>>

      # 0x01, then the first 7 bits of 0xab
      assert :erlang.bitstring_to_list(part) === [1, <<0b1010101::7>>]
    end

    test "raises ArgumentError if the argument is not a bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a bitstring"),
                   {:erlang, :bitstring_to_list, [:abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.bitstring_to_list(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :bitstring_to_list, [:abc], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "bnot/1" do
    test "positive integer" do
      # 2 = 0b00000010, -3 = 0b11111101
      assert :erlang.bnot(2) == -3
    end

    test "zero" do
      # 0 = 0b00000000, -1 = 0b11111111
      assert :erlang.bnot(0) == -1
    end

    test "negative integer" do
      # -3 = 0b11111101, 2 = 0b00000010
      assert :erlang.bnot(-3) == 2
    end

    test "argument above JS Number.MAX_SAFE_INTEGER" do
      # Number.MAX_SAFE_INTEGER == 9_007_199_254_740_991
      assert :erlang.bnot(9_007_199_254_740_992) == -9_007_199_254_740_993
    end

    test "argument below JS Number.MIN_SAFE_INTEGER" do
      # Number.MIN_SAFE_INTEGER == -9_007_199_254_740_991
      assert :erlang.bnot(-9_007_199_254_740_992) == 9_007_199_254_740_991
    end

    test "result crossing JS Number.MIN_SAFE_INTEGER" do
      # bnot Number.MAX_SAFE_INTEGER == -(2 ** 53)
      assert :erlang.bnot(9_007_199_254_740_991) == -9_007_199_254_740_992
    end

    # Added to the operand, so a failure doesn't print a million-digit integer.
    test "result just below the integer size limit" do
      integer = max_integer() - 1

      result = :erlang.bnot(integer)

      assert result + integer == -1
    end

    test "raises SystemLimitError if the result is at the integer size limit" do
      max = max_integer()

      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :bnot, [max]}
    end

    test "raises ArithmeticError if the argument is not an integer" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: Bitwise.bnot(2.0)",
                   {:erlang, :bnot, [2.0]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(2.0)

      top_frame =
        try do
          :erlang.bnot(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :bnot, [2.0], @erts_info}
    end

    # Compared outside the assert, so a failure doesn't print a million-digit integer.
    test "error frame carries args and error_info if the result is too large" do
      max = max_integer()

      {module, function, args, info} =
        try do
          :erlang.bnot(max)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert {module, function, info} == {:erlang, :bnot, @erts_info}

      same_args? = args == [max]
      assert same_args?
    end
  end

  describe "bor/2" do
    test "both arguments are positive" do
      # 4 = 0b00000100, 3 = 0b00000011, 7 = 0b00000111
      assert :erlang.bor(4, 3) == 7
    end

    test "both arguments are zero" do
      # 0 = 0b00000000
      assert :erlang.bor(0, 0) == 0
    end

    test "left argument is zero" do
      # 0 = 0b00000000, 8 = 0b00001000
      assert :erlang.bor(0, 8) == 8
    end

    test "right argument is zero" do
      # 4 = 0b00000100, 0 = 0b00000000
      assert :erlang.bor(4, 0) == 4
    end

    test "left argument is negative" do
      # -4 = 0b11111100, 3 = 0b00000011, -1 = 0b11111111
      assert :erlang.bor(-4, 3) == -1
    end

    test "right argument is negative" do
      # 4 = 0b00000100, -3 = 0b11111101
      assert :erlang.bor(4, -3) == -3
    end

    test "both arguments are negative" do
      # -4 = 0b11111100, -3 = 0b11111101
      assert :erlang.bor(-4, -3) == -3
    end

    test "arguments above JS Number.MAX_SAFE_INTEGER" do
      # Number.MAX_SAFE_INTEGER == 9_007_199_254_740_991
      #   805_215_019_090_496_300 = 0b101100101100101100101100101100101100101100101100101100101100
      #   457_508_533_574_145_625 = 0b011001011001011001011001011001011001011001011001011001011001
      # 1_116_320_821_920_915_325 = 0b111101111101111101111101111101111101111101111101111101111101
      assert :erlang.bor(805_215_019_090_496_300, 457_508_533_574_145_625) ==
               1_116_320_821_920_915_325
    end

    test "arguments below JS Number.MIN_SAFE_INTEGER" do
      # Number.MIN_SAFE_INTEGER == -9_007_199_254_740_991
      # -347_706_485_516_350_676 = 0b1111101100101100101100101100101100101100101100101100101100101100
      # -695_412_971_032_701_351 = 0b1111011001011001011001011001011001011001011001011001011001011001
      #  -36_600_682_685_931_651 = 0b1111111101111101111101111101111101111101111101111101111101111101
      assert :erlang.bor(-347_706_485_516_350_676, -695_412_971_032_701_351) ==
               -36_600_682_685_931_651
    end

    test "arguments crossing JS Number.MAX_SAFE_INTEGER" do
      # 2 ** 52 bor (2 ** 52 - 1) == Number.MAX_SAFE_INTEGER, 2 ** 53 bor -1 == -1
      assert :erlang.bor(4_503_599_627_370_496, 4_503_599_627_370_495) == 9_007_199_254_740_991
      assert :erlang.bor(9_007_199_254_740_992, -1) == -1
    end

    test "raises ArithmeticError if the first argument is not an integer" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: Bitwise.bor(1.0, 2)",
                   {:erlang, :bor, [1.0, 2]}
    end

    test "raises ArithmeticError if the second argument is not an integer" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: Bitwise.bor(1, 2.0)",
                   {:erlang, :bor, [1, 2.0]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1.0)

      top_frame =
        try do
          :erlang.bor(arg, 2)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :bor, [1.0, 2], @erts_info}
    end
  end

  describe "bsl/2" do
    test "common usage" do
      # 1 = 0b00000001, 16 = 0b00010000
      assert :erlang.bsl(1, 4) == 16
    end

    test "zero shift" do
      # 247 = 0b11110111
      assert :erlang.bsl(247, 0) == 247
    end

    test "shift right via negative shift" do
      # 16 = 0b00010000, 8 = 0b00001000
      assert :erlang.bsl(16, -1) == 8
    end

    test "negative integer left shift" do
      # -2 = 0b11111110, -4 = 0b11111100
      assert :erlang.bsl(-2, 1) == -4
    end

    test "large shift for positive integer" do
      # 1 << 64 = 18_446_744_073_709_551_616
      assert :erlang.bsl(1, 64) == 18_446_744_073_709_551_616
    end

    test "large shift for negative integer" do
      # -1 << 64 = -18_446_744_073_709_551_616
      assert :erlang.bsl(-1, 64) == -18_446_744_073_709_551_616
    end

    test "above JS Number.MAX_SAFE_INTEGER" do
      # Number.MAX_SAFE_INTEGER == 9_007_199_254_740_991
      #  9_007_199_254_740_992 = 0b100000000000000000000000000000000000000000000000000000
      # 18_014_398_509_481_984 = 0b1000000000000000000000000000000000000000000000000000000
      assert :erlang.bsl(9_007_199_254_740_992, 1) == 18_014_398_509_481_984
    end

    test "below JS Number.MIN_SAFE_INTEGER" do
      # Number.MIN_SAFE_INTEGER == -9_007_199_254_740_991
      #  -9_007_199_254_740_992 = 0b1111111111100000000000000000000000000000000000000000000000000000
      # -18_014_398_509_481_984 = 0b1111111111000000000000000000000000000000000000000000000000000000
      assert :erlang.bsl(-9_007_199_254_740_992, 1) == -18_014_398_509_481_984
    end

    test "result crossing JS Number.MAX_SAFE_INTEGER" do
      # 2 ** 52 + 1 bsl 1 == 2 ** 53 + 2
      assert :erlang.bsl(4_503_599_627_370_497, 1) == 9_007_199_254_740_994
    end

    # Shifted back, so a failure doesn't print a million-digit integer. The shift is wrapped, since
    # the compiler would build the integer itself otherwise.
    test "result just below the integer size limit" do
      shift = wrap_term(4_194_239)

      result = :erlang.bsl(1, shift)

      assert :erlang.bsl(result, -shift) == 1
    end

    test "zero with a huge shift" do
      assert :erlang.bsl(0, wrap_term(2 ** 64)) == 0
    end

    test "-1 with a huge negative shift" do
      assert :erlang.bsl(-1, wrap_term(-(2 ** 64))) == -1
    end

    test "raises SystemLimitError if the result is at the integer size limit" do
      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :bsl, [1, 4_194_240]}
    end

    test "raises SystemLimitError if the shift is huge" do
      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :bsl, [1, 2 ** 64]}
    end

    test "raises ArithmeticError if the first argument is not an integer" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: Bitwise.bsl(1.0, 2)",
                   {:erlang, :bsl, [1.0, 2]}
    end

    test "raises ArithmeticError if the second argument is not an integer" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: Bitwise.bsl(1, 2.0)",
                   {:erlang, :bsl, [1, 2.0]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1.0)

      top_frame =
        try do
          :erlang.bsl(arg, 2)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :bsl, [1.0, 2], @erts_info}
    end

    test "error frame carries args and error_info if the result is too large" do
      shift = wrap_term(2 ** 64)

      top_frame =
        try do
          :erlang.bsl(1, shift)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :bsl, [1, 2 ** 64], @erts_info}
    end
  end

  describe "bsr/2" do
    test "common usage" do
      # 16 = 0b00010000, 8 = 0b00001000
      assert :erlang.bsr(16, 1) == 8
    end

    test "zero shift" do
      # 247 = 0b11110111
      assert :erlang.bsr(247, 0) == 247
    end

    test "shift left via negative shift" do
      # 1 = 0b00000001, 16 = 0b00010000
      assert :erlang.bsr(1, -4) == 16
    end

    test "negative keeps sign bit" do
      # -16 = 0b11110000, -8 = 0b11111000
      assert :erlang.bsr(-16, 1) == -8
    end

    test "shift beyond size for positive integer" do
      # 255 = 0b1111111, 0 = 0b00000000
      assert :erlang.bsr(255, 9) == 0
    end

    test "shift beyond size for negative integer" do
      # -127 = 0b10000001, -1 = 0b11111111
      assert :erlang.bsr(-127, 8) == -1
    end

    test "above JS Number.MAX_SAFE_INTEGER" do
      # Number.MAX_SAFE_INTEGER == 9_007_199_254_740_991
      # 18_014_398_509_481_984 = 0b1000000000000000000000000000000000000000000000000000000
      #  9_007_199_254_740_992 = 0b0100000000000000000000000000000000000000000000000000000
      assert :erlang.bsr(18_014_398_509_481_984, 1) == 9_007_199_254_740_992
    end

    test "below JS Number.MIN_SAFE_INTEGER" do
      # Number.MIN_SAFE_INTEGER == -9_007_199_254_740_991
      # -18_014_398_509_481_984 = 0b1111111111000000000000000000000000000000000000000000000000000000
      #  -9_007_199_254_740_992 = 0b1111111111100000000000000000000000000000000000000000000000000000
      assert :erlang.bsr(-18_014_398_509_481_984, 1) == -9_007_199_254_740_992
    end

    test "result crossing JS Number.MAX_SAFE_INTEGER" do
      # 2 ** 53 bsr 1 == 2 ** 52
      assert :erlang.bsr(9_007_199_254_740_992, 1) == 4_503_599_627_370_496
    end

    # Shifted back, so a failure doesn't print a million-digit integer. The shift is wrapped, since
    # the compiler would build the integer itself otherwise.
    test "result just below the integer size limit" do
      shift = wrap_term(-4_194_239)

      result = :erlang.bsr(1, shift)

      assert :erlang.bsr(result, -shift) == 1
    end

    test "zero with a huge negative shift" do
      assert :erlang.bsr(0, wrap_term(-(2 ** 64))) == 0
    end

    test "-1 with a huge shift" do
      assert :erlang.bsr(-1, wrap_term(2 ** 64)) == -1
    end

    test "raises SystemLimitError if the result is at the integer size limit" do
      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :bsr, [1, -4_194_240]}
    end

    test "raises SystemLimitError if the negative shift is huge" do
      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :bsr, [1, -(2 ** 64)]}
    end

    test "raises ArithmeticError if the first argument is not an integer" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: Bitwise.bsr(1.0, 2)",
                   {:erlang, :bsr, [1.0, 2]}
    end

    test "raises ArithmeticError if the second argument is not an integer" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: Bitwise.bsr(1, 2.0)",
                   {:erlang, :bsr, [1, 2.0]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1.0)

      top_frame =
        try do
          :erlang.bsr(arg, 2)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :bsr, [1.0, 2], @erts_info}
    end

    test "error frame carries args and error_info if the result is too large" do
      shift = wrap_term(-(2 ** 64))

      top_frame =
        try do
          :erlang.bsr(1, shift)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :bsr, [1, -(2 ** 64)], @erts_info}
    end
  end

  describe "bump_reductions/1" do
    test "zero" do
      assert :erlang.bump_reductions(0) == true
    end

    test "positive integer" do
      assert :erlang.bump_reductions(134_217_727) == true
    end

    test "largest allowed integer" do
      assert :erlang.bump_reductions(Integer.pow(2, 59) - 1) == true
    end

    test "integer that is too large" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :bump_reductions, [Integer.pow(2, 59)]}
    end

    test "negative integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "out of range"),
                   {:erlang, :bump_reductions, [-1]}
    end

    test "not integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an integer"),
                   {:erlang, :bump_reductions, [1.0]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.bump_reductions(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :bump_reductions, [:abc], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "bxor/2" do
    test "valid arguments" do
      # 5 = 0b00000101, 3 = 0b00000011, 6 = 0b00000110
      assert :erlang.bxor(5, 3) == 6
    end

    test "both arguments are zero" do
      # 0 = 0b00000000
      assert :erlang.bxor(0, 0) == 0
    end

    test "left argument is zero" do
      # 0 = 0b00000000, 5 = 0b00000101
      assert :erlang.bxor(0, 5) == 5
    end

    test "right argument is zero" do
      # 5 = 0b00000101, 0 = 0b00000000
      assert :erlang.bxor(5, 0) == 5
    end

    test "same values result in zero" do
      # 5 = 0b00000101, 0 = 0b00000000
      assert :erlang.bxor(5, 5) == 0
    end

    test "left argument is negative" do
      # -5 = 0b11111011, 5 = 0b00000101, -2 = 0b11111110
      assert :erlang.bxor(-5, 5) == -2
    end

    test "right argument is negative" do
      # 5 = 0b00000101, -5 = 0b11111011, -2 = 0b11111110
      assert :erlang.bxor(5, -5) == -2
    end

    test "both arguments are negative" do
      # -5 = 0b11111011, -3 = 0b11111101, 6 = 0b00000110
      assert :erlang.bxor(-5, -3) == 6
    end

    test "arguments above JS Number.MAX_SAFE_INTEGER" do
      # Number.MAX_SAFE_INTEGER == 9_007_199_254_740_991
      # 805_215_019_090_496_300 = 0b101100101100101100101100101100101100101100101100101100101100
      # 457_508_533_574_145_625 = 0b011001011001011001011001011001011001011001011001011001011001
      # 969_918_091_177_188_725 = 0b110101110101110101110101110101110101110101110101110101110101
      assert :erlang.bxor(805_215_019_090_496_300, 457_508_533_574_145_625) ==
               969_918_091_177_188_725
    end

    test "arguments below JS Number.MIN_SAFE_INTEGER" do
      # Number.MIN_SAFE_INTEGER == -9_007_199_254_740_991
      # -347_706_485_516_350_676 = 0b1111101100101100101100101100101100101100101100101100101100101100
      # -695_412_971_032_701_351 = 0b1111011001011001011001011001011001011001011001011001011001011001
      #  969_918_091_177_188_725 = 0b0000110101110101110101110101110101110101110101110101110101110101
      assert :erlang.bxor(-347_706_485_516_350_676, -695_412_971_032_701_351) ==
               969_918_091_177_188_725
    end

    test "arguments crossing JS Number.MIN_SAFE_INTEGER" do
      # Number.MAX_SAFE_INTEGER bxor -1 == -(2 ** 53)
      assert :erlang.bxor(9_007_199_254_740_991, -1) == -9_007_199_254_740_992
    end

    # Added to the operand, so a failure doesn't print a million-digit integer.
    test "result just below the integer size limit" do
      integer = max_integer() - 1

      result = :erlang.bxor(integer, -1)

      assert result + integer == -1
    end

    test "raises SystemLimitError if the result is at the integer size limit" do
      max = max_integer()

      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :bxor, [max, -1]}
    end

    test "raises ArithmeticError if the first argument is not an integer" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: Bitwise.bxor(5.0, 3)",
                   {:erlang, :bxor, [5.0, 3]}
    end

    test "raises ArithmeticError if the second argument is not an integer" do
      assert_error ArithmeticError,
                   "bad argument in arithmetic expression: Bitwise.bxor(5, 3.0)",
                   {:erlang, :bxor, [5, 3.0]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(5.0)

      top_frame =
        try do
          :erlang.bxor(arg, 3)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :bxor, [5.0, 3], @erts_info}
    end

    # Compared outside the assert, so a failure doesn't print a million-digit integer. The operand is
    # wrapped, since the compiler drops the try around bxor/2 when it knows both operands are integers.
    test "error frame carries args and error_info if the result is too large" do
      max = wrap_term(max_integer())

      {module, function, args, info} =
        try do
          :erlang.bxor(max, -1)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert {module, function, info} == {:erlang, :bxor, @erts_info}

      same_args? = args == [max, -1]
      assert same_args?
    end
  end

  describe "byte_size/1" do
    test "empty bitstring" do
      assert :erlang.byte_size("") == 0
    end

    test "binary bitstring" do
      assert :erlang.byte_size("abc") == 3
    end

    test "non-binary bitstring" do
      bitstring = <<1::1, 0::1, 1::1, 0::1, 1::1, 0::1, 1::1, 0::1, 1::1, 0::1, 1::1, 0::1>>
      assert :erlang.byte_size(bitstring) == 2
    end

    test "part of a binary starting off a byte boundary" do
      <<_skipped::4, part::bitstring-size(16), _rest::bitstring>> = wrap_term("abc")

      assert :erlang.byte_size(part) == 2
    end

    test "not bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a bitstring"),
                   {:erlang, :byte_size, [:abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.byte_size(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :byte_size, [:abc], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "cancel_timer/1" do
    @message {:my_message, 1}

    test "returns the milliseconds left and stops the timer" do
      ref_1 = :erlang.send_after(60_000, self(), @message)

      assert :erlang.cancel_timer(ref_1) in 1..60_000
      assert :erlang.read_timer(ref_1) == false

      ref_2 = :erlang.send_after(50, self(), @message)
      :erlang.cancel_timer(ref_2)

      refute_receive @message, 100
    end

    test "stops a timer set by start_timer" do
      ref = :erlang.start_timer(60_000, self(), @message)

      assert :erlang.cancel_timer(ref) in 1..60_000
      assert :erlang.read_timer(ref) == false
    end

    test "leaves the other timers running" do
      ref_1 = :erlang.send_after(60_000, self(), @message)
      ref_2 = :erlang.send_after(60_000, self(), @message)

      :erlang.cancel_timer(ref_1)

      assert :erlang.read_timer(ref_2) in 1..60_000
    end

    test "stops a timer set by another process" do
      parent = self()

      spawn_link(fn -> send(parent, {:ref, :erlang.send_after(60_000, parent, @message)}) end)
      assert_receive {:ref, ref}, 5_000

      assert :erlang.cancel_timer(ref) in 1..60_000
    end

    test "returns 0 if the time has passed but the message isn't sent yet" do
      ref = :erlang.send_after(0, self(), @message)

      # The message can be sent right after the first call, and then the result is false.
      case :erlang.cancel_timer(ref) do
        0 -> refute_receive @message, 20
        false -> assert_receive @message, 5_000
      end
    end

    test "returns false if the timer has fired" do
      ref = :erlang.send_after(0, self(), @message)
      assert_receive @message, 5_000

      assert :erlang.cancel_timer(ref) == false
    end

    test "returns false if the timer is already cancelled" do
      ref = :erlang.send_after(60_000, self(), @message)
      :erlang.cancel_timer(ref)

      assert :erlang.cancel_timer(ref) == false
    end

    test "returns false if the timer's process has ended" do
      {pid, monitor} = spawn_monitor(fn -> receive do: (:stop -> :ok) end)
      ref = :erlang.send_after(60_000, pid, @message)

      send(pid, :stop)
      assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}, 5_000

      assert :erlang.cancel_timer(ref) == false
    end

    test "returns false if the reference was never a timer" do
      assert :erlang.cancel_timer(make_ref()) == false
    end

    test "returns false if the reference is of another node" do
      # In the external term format: there is no other way to make one without a second node.
      ref =
        :erlang.binary_to_term(
          <<131, 90, 3::16, 119, 15, "my_node@my_host", 1::32, 3::32, 2::32, 1::32>>
        )

      assert :erlang.cancel_timer(ref) == false
    end

    test "raises ArgumentError if the argument is not a reference" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a reference"),
                   {:erlang, :cancel_timer, [:a]}
    end

    test "error frame carries args and error_info without a cause" do
      assert timer_error_frame(:cancel_timer, [:a]) ==
               {:erlang, :cancel_timer, [:a], @erts_info}
    end
  end

  describe "cancel_timer/2" do
    @message {:my_message, 1}

    setup do
      [ref: :erlang.send_after(60_000, self(), @message)]
    end

    test "returns the milliseconds left and stops the timer if there are no options", %{ref: ref} do
      assert :erlang.cancel_timer(ref, []) in 1..60_000
      assert :erlang.read_timer(ref) == false
    end

    test "returns false if there are no options and no active timer" do
      assert :erlang.cancel_timer(make_ref(), []) == false
    end

    test "returns the milliseconds left with {async, false} and {info, true}", %{ref: ref} do
      assert :erlang.cancel_timer(ref, async: false, info: true) in 1..60_000
    end

    test "returns ok with {info, false}, and stops the timer", %{ref: ref} do
      assert :erlang.cancel_timer(ref, info: false) == :ok
      assert :erlang.read_timer(ref) == false
    end

    test "returns ok with {info, false} if there is no active timer" do
      assert :erlang.cancel_timer(make_ref(), info: false) == :ok
    end

    test "returns ok and sends the milliseconds left with {async, true}", %{ref: ref} do
      assert :erlang.cancel_timer(ref, async: true) == :ok

      assert_receive {:cancel_timer, ^ref, time_left}, 5_000
      assert time_left in 1..60_000
      assert :erlang.read_timer(ref) == false
    end

    test "returns ok and sends false with {async, true} if there is no active timer" do
      ref = make_ref()

      assert :erlang.cancel_timer(ref, async: true) == :ok
      assert_receive {:cancel_timer, ^ref, false}, 5_000
    end

    test "sends the {async, true} reply to the caller, not to the timer's process", %{ref: ref} do
      parent = self()

      spawn_link(fn ->
        :erlang.cancel_timer(ref, async: true)

        receive do
          message -> send(parent, {:received, message})
        end
      end)

      assert_receive {:received, {:cancel_timer, ^ref, time_left}}, 5_000
      assert time_left in 1..60_000
      refute_received {:cancel_timer, _ref, _result}
    end

    test "sends no reply with both {async, true} and {info, false}", %{ref: ref} do
      assert :erlang.cancel_timer(ref, async: true, info: false) == :ok
      refute_receive {:cancel_timer, _ref, _result}, 20
    end

    test "uses the last one if an option is repeated" do
      for options <- [[async: true, async: false], [info: false, info: true]] do
        ref = :erlang.send_after(60_000, self(), @message)
        assert :erlang.cancel_timer(ref, options) in 1..60_000
      end

      for options <- [[async: false, async: true], [info: true, info: false]] do
        ref = :erlang.send_after(60_000, self(), @message)
        assert :erlang.cancel_timer(ref, options) == :ok
      end
    end

    test "raises ArgumentError if the first argument is not a reference" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a reference"),
                   {:erlang, :cancel_timer, [:a, []]}
    end

    test "raises ArgumentError if the options are not a list", %{ref: ref} do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a list"),
                   {:erlang, :cancel_timer, [ref, :a]}

      assert :erlang.read_timer(ref) in 1..60_000
    end

    test "raises ArgumentError if the options are not a proper list", %{ref: ref} do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a proper list"),
                   {:erlang, :cancel_timer, [ref, [{:async, true} | :x]]}
    end

    test "raises ArgumentError if an option is invalid", %{ref: ref} do
      for option <- [
            :async,
            {:async},
            {:async, 1},
            {:info, nil},
            {:async, true, true},
            {:abs, true},
            {"async", true}
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "invalid option in list"),
                     {:erlang, :cancel_timer, [ref, [{:async, true}, option]]}
      end

      assert :erlang.read_timer(ref) in 1..60_000
      refute_received {:cancel_timer, _ref, _result}
    end

    test "raises ArgumentError that reports all the invalid arguments" do
      expected_msg = build_multi_argument_error_msg([{1, "not a reference"}, {2, "not a list"}])

      assert_error ArgumentError, expected_msg, {:erlang, :cancel_timer, [:a, :b]}
    end

    test "raises ArgumentError that doesn't report an invalid option next to an invalid reference" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a reference"),
                   {:erlang, :cancel_timer, [:a, [:b]]}
    end

    test "error frame carries args and error_info without a cause" do
      assert timer_error_frame(:cancel_timer, [:a, [:b]]) ==
               {:erlang, :cancel_timer, [:a, [:b]], @erts_info}
    end
  end

  describe "ceil/1" do
    test "rounds positive float with fractional part up" do
      assert :erlang.ceil(1.23) == 2
    end

    test "rounds negative float with fractional part up toward zero" do
      assert :erlang.ceil(-1.23) == -1
    end

    test "keeps positive float without fractional part unchanged" do
      assert :erlang.ceil(1.0) == 1
    end

    test "keeps negative float without fractional part unchanged" do
      assert :erlang.ceil(-1.0) == -1
    end

    test "keeps signed negative zero float unchanged" do
      assert :erlang.ceil(-0.0) == 0
    end

    test "keeps signed positive zero float unchanged" do
      assert :erlang.ceil(+0.0) == 0
    end

    test "keeps unsigned zero float unchanged" do
      assert :erlang.ceil(0.0) == 0
    end

    test "keeps positive integer unchanged" do
      assert :erlang.ceil(1) == 1
    end

    test "keeps negative integer unchanged" do
      assert :erlang.ceil(-1) == -1
    end

    test "keeps zero integer unchanged" do
      assert :erlang.ceil(0) == 0
    end

    test "raises ArgumentError if the argument is not a number" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:erlang, :ceil, [:abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.ceil(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :ceil, [:abc], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "loading prepared code" do
    # Returns prepared code of a module with the given name, whose on_load function, if it has one,
    # gives :b.
    defp prepare(name, has_on_load? \\ false) do
      function = {:function, 1, :init, 0, [{:clause, 1, [], [], [{:atom, 1, :b}]}]}

      on_load_forms =
        if has_on_load?, do: [{:attribute, 1, :on_load, {:init, 0}}, function], else: []

      forms = [{:attribute, 1, :module, name} | on_load_forms]
      {:ok, ^name, binary} = :compile.forms(forms, [:deterministic])

      on_exit(fn ->
        :code.purge(name)
        :code.delete(name)
        :code.purge(name)
      end)

      :erlang.prepare_loading(name, binary)
    end

    # Loads prepared code of modules with the given names at once.
    defp finish_all(names) do
      names
      |> Enum.map(&prepare/1)
      |> :erlang.finish_loading()
    end

    # Starts loading a module that has an on_load function, and ends it when the test exits.
    defp load_pending(name) do
      {:on_load, [^name]} = :erlang.finish_loading([prepare(name, true)])

      on_exit(fn ->
        # The purger waits forever for a module that isn't being loaded any more.
        if pending?(name), do: :erts_code_purger.finish_after_on_load(name, false)
      end)
    end

    defp pending?(name) do
      :erlang.call_on_load_function(name)
      true
    rescue
      ArgumentError -> false
    end

    test "call_on_load_function/1, returns what the function gives" do
      load_pending(:erlang_test_pending_1)

      assert :erlang.call_on_load_function(:erlang_test_pending_1) == :b
      refute :erlang.module_loaded(:erlang_test_pending_1)
    end

    test "call_on_load_function/1, raises ArgumentError if the module isn't waiting for its on_load function, or isn't an atom" do
      load_module(:erlang_test_pending_2)

      for term <- [:erlang_test_pending_2, :erlang_test_not_loaded, 1] do
        assert_error ArgumentError,
                     "argument error",
                     {:erlang, :call_on_load_function, [term]}
      end
    end

    test "finish_after_on_load/2, makes the module current when it's kept" do
      load_pending(:erlang_test_pending_3)

      assert :erts_code_purger.finish_after_on_load(:erlang_test_pending_3, true) == :ok
      assert :erlang.module_loaded(:erlang_test_pending_3)
    end

    test "finish_after_on_load/2, leaves the module as it is when it isn't kept" do
      load_pending(:erlang_test_pending_7)

      assert :erts_code_purger.finish_after_on_load(:erlang_test_pending_7, false) == :ok
      refute :erlang.module_loaded(:erlang_test_pending_7)
    end

    test "finish_after_on_load/2, raises ArgumentError if an argument is invalid" do
      for args <- [[:erlang_test_not_loaded, true], [1, true]] do
        assert_error ArgumentError,
                     "argument error",
                     {:erlang, :finish_after_on_load, args}
      end
    end

    test "finish_loading/1, loads each module" do
      names = [:erlang_test_prepared_1, :erlang_test_prepared_2]

      assert finish_all(names) == :ok
      assert Enum.all?(names, &:erlang.module_loaded/1)
    end

    test "finish_loading/1, empty list" do
      assert :erlang.finish_loading([]) == :ok
    end

    test "finish_loading/1, module that's in the list twice" do
      names = [:erlang_test_prepared_3, :erlang_test_prepared_4, :erlang_test_prepared_3]

      assert finish_all(names) ==
               {:duplicated, [:erlang_test_prepared_3]}
    end

    test "finish_loading/1, modules with old code" do
      names = [:erlang_test_prepared_5, :erlang_test_prepared_6]
      Enum.each(names ++ names, &load_module/1)

      assert finish_all(names) ==
               {:not_purged, [:erlang_test_prepared_6, :erlang_test_prepared_5]}
    end

    test "finish_loading/1, module with an on_load function" do
      load_pending(:erlang_test_pending_4)

      refute :erlang.module_loaded(:erlang_test_pending_4)
    end

    test "finish_loading/1, raises ArgumentError if the argument is not a proper list of prepared code" do
      loaded = prepare(:erlang_test_prepared_7)
      :erlang.finish_loading([loaded])

      for term <- [:a, [:a], [loaded], [prepare(:erlang_test_prepared_7) | :a]] do
        assert_error ArgumentError, "argument error", {:erlang, :finish_loading, [term]}
      end
    end

    test "finish_loading/1, raises SystemLimitError if one of several modules has an on_load function" do
      codes = [prepare(:erlang_test_prepared_8), prepare(:erlang_test_pending_5, true)]

      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :finish_loading, [codes]}

      refute :erlang.module_loaded(:erlang_test_prepared_8)
    end

    test "has_prepared_code_on_load/1, tells whether the module has an on_load function" do
      code = prepare(:erlang_test_prepared_9)
      refute :erlang.has_prepared_code_on_load(code)

      code_with_on_load = prepare(:erlang_test_pending_6, true)
      assert :erlang.has_prepared_code_on_load(code_with_on_load)
    end

    test "has_prepared_code_on_load/1, raises ArgumentError if the argument is not prepared code" do
      for term <- [:a, make_ref()] do
        assert_error ArgumentError,
                     "argument error",
                     {:erlang, :has_prepared_code_on_load, [term]}
      end
    end
  end

  describe "check_old_code/1" do
    test "returns false for a module that isn't loaded" do
      assert :erlang.check_old_code(:erlang_test_not_loaded) == false
    end

    test "returns false for a loaded module without old code" do
      load_module(:erlang_test_check_old_code_1)

      assert :erlang.check_old_code(:erlang_test_check_old_code_1) == false
    end

    test "returns true for a module with current and old code" do
      load_module(:erlang_test_check_old_code_2)
      load_module(:erlang_test_check_old_code_2)

      assert :erlang.check_old_code(:erlang_test_check_old_code_2) == true
    end

    test "returns true for a deleted module" do
      load_module(:erlang_test_check_old_code_3)
      :erlang.delete_module(:erlang_test_check_old_code_3)

      assert :erlang.check_old_code(:erlang_test_check_old_code_3) == true
    end

    test "raises ArgumentError if the argument is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom"),
                   {:erlang, :check_old_code, [1]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.check_old_code(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :check_old_code, [1], @erts_info}
    end
  end

  describe "crc32/1" do
    test "sums iodata" do
      cases = [
        {"Wikipedia", 2_913_648_686},
        {"", 0},
        {[], 0},
        {["he", [?l, ["lo"]], ?\s | "world"], 222_957_957},
        {for(i <- 0..9_999, into: <<>>, do: <<rem(i, 251)>>), 2_780_508_273},
        {String.duplicate(<<255>>, 10_000), 322_730_253}
      ]

      for {data, checksum} <- cases do
        assert :erlang.crc32(data) == checksum
      end
    end

    test "raises ArgumentError if the argument is not iodata" do
      for data <- [:abc, <<5::3>>, [<<5::3>>], [256], ["a" | 1]] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not an iodata term"),
                     {:erlang, :crc32, [data]}
      end
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.crc32(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :crc32, [:abc], @erts_info}
    end
  end

  describe "crc32/2" do
    test "goes on from the start sum" do
      start = :erlang.crc32("Wiki")

      cases = [
        {start, "pedia", 2_913_648_686},
        {start, ["pe", "dia"], 2_913_648_686},
        {5, "a", 2_564_639_436},
        {5, "abc", 871_334_697},
        {4_294_967_295, "abc", 899_311_407},
        {5, "", 5},
        {4_294_967_295, [], 4_294_967_295}
      ]

      for {start_sum, data, checksum} <- cases do
        assert :erlang.crc32(start_sum, data) == checksum
      end
    end

    test "raises ArgumentError if an argument is invalid" do
      cases = [
        {-1, "a", [{1, "out of range"}]},
        {4_294_967_296, "a", [{1, "out of range"}]},
        {1.0, "a", [{1, "not an integer"}]},
        {1, :abc, [{2, "not an iodata term"}]},
        {-1, :abc, [{1, "out of range"}, {2, "not an iodata term"}]}
      ]

      for {start, data, errors} <- cases do
        assert_error ArgumentError,
                     build_multi_argument_error_msg(errors),
                     {:erlang, :crc32, [start, data]}
      end
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.crc32(1, arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :crc32, [1, :abc], @erts_info}
    end
  end

  describe "crc32_combine/3" do
    test "gives the sum of the joined data" do
      first = String.duplicate("abc", 5_000)
      second = String.duplicate("xyz", 30_000)

      first_sum = :erlang.crc32(first)
      second_sum = :erlang.crc32(second)

      assert :erlang.crc32_combine(first_sum, second_sum, 90_000) ==
               :erlang.crc32(first <> second)
    end

    # A size of 0 isn't tested here, as its result depends on the zlib the BEAM is linked against.
    test "combines any 32-bit integers" do
      cases = [
        {4_294_967_295, 4_294_967_295, 1, 3_523_407_757},
        {4_294_967_280, 4_294_967_260, 1, 1_119_744_575},
        {4_294_967_295, 4_294_967_295, 4_294_967_295, 0},
        {305_419_896, 7, 2_147_483_648, 3_969_631_808},
        {1, 4_294_967_295, 1, 2_298_007_401}
      ]

      for {first, second, size, checksum} <- cases do
        assert :erlang.crc32_combine(first, second, size) == checksum
      end
    end

    test "raises ArgumentError if an argument is invalid" do
      invalid = [
        {-1, "out of range"},
        {4_294_967_296, "out of range"},
        {1.0, "not an integer"}
      ]

      for {term, message} <- invalid do
        assert_error ArgumentError,
                     build_argument_error_msg(1, message),
                     {:erlang, :crc32_combine, [term, 1, 1]}

        assert_error ArgumentError,
                     build_argument_error_msg(2, message),
                     {:erlang, :crc32_combine, [1, term, 1]}
      end

      assert_error ArgumentError,
                   build_argument_error_msg(3, "out of range"),
                   {:erlang, :crc32_combine, [1, 1, -1]}

      assert_error ArgumentError,
                   build_argument_error_msg(3, "not an integer"),
                   {:erlang, :crc32_combine, [1, 1, 1.0]}

      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :crc32_combine, [1, 1, 4_294_967_296]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.crc32_combine(1, 2, arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :crc32_combine, [1, 2, :abc], @erts_info}
    end
  end

  describe "date/0" do
    test "returns a 3-tuple" do
      assert {year, month, day} = :erlang.date()

      assert year in 1970..2100
      assert month in 1..12
      assert day in 1..31
    end

    test "matches localtime/0" do
      # Repeated when the second changes between the calls
      {localtime, date} =
        fn -> {:erlang.localtime(), :erlang.date(), :erlang.localtime()} end
        |> Stream.repeatedly()
        |> Enum.find_value(fn {before, date, after_call} ->
          before == after_call && {before, date}
        end)

      assert date == elem(localtime, 0)
    end
  end

  describe "decode_packet/3" do
    test "gives all the bytes for raw and 0" do
      rows = [
        {:raw, "abc", [], {:ok, "abc", ""}},
        {0, "abc", [], {:ok, "abc", ""}},
        {:raw, <<255, 0, 128>>, [], {:ok, <<255, 0, 128>>, ""}},
        {:raw, "", [], {:more, :undefined}},
        {0, "", [], {:more, :undefined}},
        {:raw, "", [packet_size: 1], {:more, :undefined}},
        {:raw, "abc", [packet_size: 3], {:ok, "abc", ""}},
        {:raw, "abcd", [packet_size: 3], {:error, :invalid}},
        {:raw, "abcd", [line_length: 3], {:ok, "abcd", ""}}
      ]

      for {type, input, options, expected} <- rows do
        assert :erlang.decode_packet(type, input, options) == expected
      end
    end

    test "reads a packet with its length in 1, 2 or 4 bytes" do
      rows = [
        {1, <<3, "abcde">>, [], {:ok, "abc", "de"}},
        {1, <<3, "abc">>, [], {:ok, "abc", ""}},
        {1, <<0, "ab">>, [], {:ok, "", "ab"}},
        {1, "", [], {:more, :undefined}},
        {1, <<255, "ab">>, [], {:more, 256}},
        {1, <<3, "abc">>, [packet_size: 3], {:ok, "abc", ""}},
        {1, <<4, "abcd">>, [packet_size: 3], {:error, :invalid}},
        {1, <<4>>, [packet_size: 3], {:error, :invalid}},
        {2, <<0, 3, "abcde">>, [], {:ok, "abc", "de"}},
        {2, <<0, 0>>, [], {:ok, "", ""}},
        {2, "", [], {:more, :undefined}},
        {2, <<1>>, [], {:more, :undefined}},
        {2, <<1, 2, "ab">>, [], {:more, 260}},
        {2, <<0, 4, "abcd">>, [packet_size: 3], {:error, :invalid}},
        {2, <<0>>, [packet_size: 1], {:error, :invalid}},
        {2, <<0>>, [packet_size: 2], {:more, :undefined}},
        {4, <<0, 0, 0, 3, "abcde">>, [], {:ok, "abc", "de"}},
        {4, <<0, 0, 0, 0>>, [], {:ok, "", ""}},
        {4, "", [], {:more, :undefined}},
        {4, <<0, 0, 0>>, [], {:more, :undefined}},
        {4, <<0, 1, 2, 3, "ab">>, [], {:more, 66_055}},
        {4, <<0, 0, 0, 4, "abcd">>, [packet_size: 3], {:error, :invalid}},
        {4, <<0, 0, 0>>, [packet_size: 3], {:error, :invalid}},
        {4, <<0, 0, 0>>, [packet_size: 4], {:more, :undefined}},
        {4, <<0x7F, 0xFF, 0xFF, 0xFB>>, [], {:more, 2_147_483_647}},
        {4, <<0x7F, 0xFF, 0xFF, 0xFC>>, [], {:error, :invalid}},
        {4, <<0x7F, 0xFF, 0xFF, 0xFF>>, [], {:error, :invalid}},
        {4, <<0x80, 0, 0, 1, "a">>, [], {:error, :invalid}}
      ]

      for {type, input, options, expected} <- rows do
        assert :erlang.decode_packet(type, input, options) == expected
      end
    end

    test "reads a sunrm packet" do
      rows = [
        {:sunrm, <<0, 0, 0, 3, "abcde">>, [], {:ok, <<0, 0, 0, 3, "abc">>, "de"}},
        {:sunrm, <<0x80, 0, 0, 3, "abcde">>, [], {:ok, <<0x80, 0, 0, 3, "abc">>, "de"}},
        {:sunrm, "", [], {:more, :undefined}},
        {:sunrm, <<0x80, 0, 0>>, [], {:more, :undefined}},
        {:sunrm, <<0x80, 0, 0, 3, "ab">>, [], {:more, 7}},
        {:sunrm, <<0x80, 0, 0, 3, "abc">>, [packet_size: 3], {:ok, <<0x80, 0, 0, 3, "abc">>, ""}},
        {:sunrm, <<0x80, 0, 0, 4, "abcd">>, [packet_size: 3], {:error, :invalid}},
        {:sunrm, <<0x80, 0, 0>>, [packet_size: 3], {:error, :invalid}},
        {:sunrm, <<0xFF, 0xFF, 0xFF, 0xFB>>, [], {:more, 2_147_483_647}},
        {:sunrm, <<0xFF, 0xFF, 0xFF, 0xFC>>, [], {:error, :invalid}}
      ]

      for {type, input, options, expected} <- rows do
        assert :erlang.decode_packet(type, input, options) == expected
      end
    end

    test "reads an asn1 packet" do
      rows = [
        # Short tag, short length
        {:asn1, <<0x30, 3, "abcde">>, [], {:ok, <<0x30, 3, "abc">>, "de"}},
        {:asn1, <<0x30, 0, "ab">>, [], {:ok, <<0x30, 0>>, "ab"}},
        {:asn1, "", [], {:more, :undefined}},
        {:asn1, <<0x30>>, [], {:more, :undefined}},
        {:asn1, <<0x30, 3, "ab">>, [], {:more, 5}},
        {:asn1, <<0x30, 3, "abc">>, [packet_size: 3], {:ok, <<0x30, 3, "abc">>, ""}},
        {:asn1, <<0x30, 4, "abcd">>, [packet_size: 3], {:error, :invalid}},
        {:asn1, <<0x30>>, [packet_size: 1], {:error, :invalid}},
        # Long tag
        {:asn1, <<0x1F, 0x81, 0x01, 2, "abc">>, [], {:ok, <<0x1F, 0x81, 0x01, 2, "ab">>, "c"}},
        {:asn1, <<0x3F, 0x01, 2, "abc">>, [], {:ok, <<0x3F, 0x01, 2, "ab">>, "c"}},
        {:asn1, <<0x1F, 0x81>>, [], {:more, :undefined}},
        {:asn1, <<0x1F, 0x81, 0x82>>, [], {:more, :undefined}},
        {:asn1, <<0x1F, 0x81, 0x01>>, [], {:more, :undefined}},
        {:asn1, <<0x1F, 0x81, 0x01>>, [packet_size: 3], {:error, :invalid}},
        {:asn1, <<0x1F, 0x81, 0x01, 2>>, [], {:more, 6}},
        # Long length
        {:asn1, <<0x30, 0x80, "ab">>, [], {:ok, <<0x30, 0x80>>, "ab"}},
        {:asn1, <<0x30, 0x81, 2, "abc">>, [], {:ok, <<0x30, 0x81, 2, "ab">>, "c"}},
        {:asn1, <<0x30, 0x82, 0, 2, "abc">>, [], {:ok, <<0x30, 0x82, 0, 2, "ab">>, "c"}},
        {:asn1, <<0x30, 0x83, 0, 0, 2, "abc">>, [], {:ok, <<0x30, 0x83, 0, 0, 2, "ab">>, "c"}},
        {:asn1, <<0x30, 0x84, 0, 0, 0, 2, "abc">>, [],
         {:ok, <<0x30, 0x84, 0, 0, 0, 2, "ab">>, "c"}},
        {:asn1, <<0x30, 0x85, 0, 0, 0, 0, 2, "abc">>, [], {:error, :invalid}},
        {:asn1, <<0x30, 0x82, 1, 2>>, [], {:more, 262}},
        {:asn1, <<0x30, 0x83, 1, 2, 3>>, [], {:more, 66_056}},
        {:asn1, <<0x30, 0x84, 0x7F, 0xFF, 0xFF, 0xF9>>, [], {:more, 2_147_483_647}},
        {:asn1, <<0x30, 0x84, 0x7F, 0xFF, 0xFF, 0xFA>>, [], {:error, :invalid}},
        {:asn1, <<0x30, 0x84, 0xFF, 0xFF, 0xFF, 0xFF>>, [], {:error, :invalid}},
        {:asn1, <<0x30, 0x81>>, [], {:more, :undefined}},
        {:asn1, <<0x30, 0x84, 0, 0, 0>>, [], {:more, :undefined}},
        {:asn1, <<0x30, 0x85, 0, 0, 0, 0>>, [], {:more, :undefined}},
        {:asn1, <<0x30, 0x84, 0>>, [packet_size: 3], {:error, :invalid}},
        # Long tag and long length
        {:asn1, <<0x1F, 0x81, 0x01, 0x81, 2, "abc">>, [],
         {:ok, <<0x1F, 0x81, 0x01, 0x81, 2, "ab">>, "c"}}
      ]

      for {type, input, options, expected} <- rows do
        assert :erlang.decode_packet(type, input, options) == expected
      end
    end

    test "reads a cdr packet" do
      rows = [
        {:cdr, <<"GIOP", 1, 2, 0, 0, 0, 0, 0, 3, "abcde">>, [],
         {:ok, <<"GIOP", 1, 2, 0, 0, 0, 0, 0, 3, "abc">>, "de"}},
        {:cdr, <<"GIOP", 1, 2, 1, 0, 3, 0, 0, 0, "abcde">>, [],
         {:ok, <<"GIOP", 1, 2, 1, 0, 3, 0, 0, 0, "abc">>, "de"}},
        {:cdr, <<"GIOP", 1, 2, 2, 0, 0, 0, 0, 3, "abc">>, [],
         {:ok, <<"GIOP", 1, 2, 2, 0, 0, 0, 0, 3, "abc">>, ""}},
        {:cdr, "", [], {:more, :undefined}},
        {:cdr, <<"GIOP", 1, 2, 0, 0, 0, 0, 0>>, [], {:more, :undefined}},
        {:cdr, "abc", [], {:more, :undefined}},
        {:cdr, <<"GIOP", 1, 2, 0, 0, 0, 0, 0, 3, "ab">>, [], {:more, 15}},
        {:cdr, <<"GIOP", 1, 2, 0, 0, 0, 0, 0, 4, "abcd">>, [packet_size: 3], {:error, :invalid}},
        {:cdr, "GIO", [packet_size: 3], {:error, :invalid}},
        {:cdr, <<"GIOP", 1, 2, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF>>, [], {:error, :invalid}},
        {:cdr, <<"GIOP", 1, 2, 1, 0, 0, 0, 0, 0x80>>, [], {:error, :invalid}},
        {:cdr, <<"GIOX", 1, 2, 0, 0, 0, 0, 0, 3, "abc">>, [], {:error, :invalid}}
      ]

      for {type, input, options, expected} <- rows do
        assert :erlang.decode_packet(type, input, options) == expected
      end
    end

    test "reads an fcgi packet and drops its padding" do
      rows = [
        {:fcgi, <<1, 6, 0, 1, 0, 3, 0, 0, "abcde">>, [],
         {:ok, <<1, 6, 0, 1, 0, 3, 0, 0, "abc">>, "de"}},
        {:fcgi, <<1, 6, 0, 1, 0, 3, 2, 0, "abc", 0, 0, "de">>, [],
         {:ok, <<1, 6, 0, 1, 0, 3, 2, 0, "abc">>, "de"}},
        {:fcgi, <<1, 6, 0, 1, 0, 0, 2, 0, 0, 0>>, [], {:ok, <<1, 6, 0, 1, 0, 0, 2, 0>>, ""}},
        {:fcgi, "", [], {:more, :undefined}},
        {:fcgi, <<1, 6, 0, 1, 0, 3, 2>>, [], {:more, :undefined}},
        {:fcgi, <<1, 6, 0, 1, 1, 3, 2, 0, "abc">>, [], {:more, 269}},
        {:fcgi, <<1, 6, 0, 1, 0, 3, 2, 0, "abc", 0, 0>>, [packet_size: 5],
         {:ok, <<1, 6, 0, 1, 0, 3, 2, 0, "abc">>, ""}},
        {:fcgi, <<1, 6, 0, 1, 0, 3, 2, 0, "abc", 0, 0>>, [packet_size: 4], {:error, :invalid}},
        {:fcgi, <<1, 6, 0>>, [packet_size: 3], {:error, :invalid}},
        {:fcgi, <<2, 6, 0, 1, 0, 3, 0, 0, "abc">>, [], {:error, :invalid}}
      ]

      for {type, input, options, expected} <- rows do
        assert :erlang.decode_packet(type, input, options) == expected
      end
    end

    test "reads a tpkt packet" do
      rows = [
        {:tpkt, <<3, 0, 0, 7, "abcde">>, [], {:ok, <<3, 0, 0, 7, "abc">>, "de"}},
        {:tpkt, <<3, 0, 0, 4, "ab">>, [], {:ok, <<3, 0, 0, 4>>, "ab"}},
        {:tpkt, "", [], {:more, :undefined}},
        {:tpkt, <<3, 0, 0>>, [], {:more, :undefined}},
        {:tpkt, <<3, 0, 1, 7, "ab">>, [], {:more, 263}},
        {:tpkt, <<3, 0, 0, 7, "abc">>, [packet_size: 3], {:ok, <<3, 0, 0, 7, "abc">>, ""}},
        {:tpkt, <<3, 0, 0, 8, "abcd">>, [packet_size: 3], {:error, :invalid}},
        {:tpkt, <<3, 0, 0>>, [packet_size: 3], {:error, :invalid}},
        {:tpkt, <<2, 0, 0, 7, "abc">>, [], {:error, :invalid}},
        {:tpkt, <<3, 0, 0, 3, "abc">>, [], {:error, :invalid}},
        {:tpkt, <<3, 0, 0, 0>>, [], {:error, :invalid}}
      ]

      for {type, input, options, expected} <- rows do
        assert :erlang.decode_packet(type, input, options) == expected
      end
    end

    test "reads an ssl_tls packet" do
      rows = [
        {:ssl_tls, <<23, 3, 1, 0, 3, "abcde">>, [],
         {:ok, {:ssl_tls, [], 23, {3, 1}, "abc"}, "de"}},
        {:ssl_tls, <<21, 3, 3, 0, 0>>, [], {:ok, {:ssl_tls, [], 21, {3, 3}, ""}, ""}},
        {:ssl_tls, <<0x96, 3, 3, 0, 1, "ab">>, [], {:ok, {:ssl_tls, [], 0x96, {3, 3}, "a"}, "b"}},
        {:ssl_tls, "", [], {:more, :undefined}},
        {:ssl_tls, <<22, 3, 1, 0>>, [], {:more, :undefined}},
        {:ssl_tls, <<22, 3, 1, 1, 3, "ab">>, [], {:more, 264}},
        {:ssl_tls, <<22, 3, 1, 0, 3, "abc">>, [packet_size: 3],
         {:ok, {:ssl_tls, [], 22, {3, 1}, "abc"}, ""}},
        {:ssl_tls, <<22, 3, 1, 0, 4, "abcd">>, [packet_size: 3], {:error, :invalid}},
        {:ssl_tls, <<22, 3, 1>>, [packet_size: 3], {:error, :invalid}},
        # SSL v2 client hello
        {:ssl_tls, <<0x80, 6, 1, 3, 2, "abcde">>, [],
         {:ok, {:ssl_tls, [], 22, {3, 2}, <<1, 0, 0, 5, 3, 2, "abc">>}, "de"}},
        {:ssl_tls, <<0x80, 3, 1, 3, 2>>, [],
         {:ok, {:ssl_tls, [], 22, {3, 2}, <<1, 0, 0, 2, 3, 2>>}, ""}},
        {:ssl_tls, <<0x81, 6, 1, 3, 2, "abc">>, [], {:more, 264}},
        {:ssl_tls, <<0x80, 7, 1, 3, 2, "abcd">>, [packet_size: 3], {:error, :invalid}},
        {:ssl_tls, <<0x80, 2, 1, 3, 2>>, [], {:error, :invalid}}
      ]

      for {type, input, options, expected} <- rows do
        assert :erlang.decode_packet(type, input, options) == expected
      end
    end

    test "reads a line" do
      rows = [
        {:line, "abc\nde", [], {:ok, "abc\n", "de"}},
        {:line, "abc\r\n", [], {:ok, "abc\r\n", ""}},
        {:line, "\nab", [], {:ok, "\n", "ab"}},
        {:line, "", [], {:more, :undefined}},
        {:line, "abc", [], {:more, :undefined}},
        {:line, "ab;cd\n", [line_delimiter: ?;], {:ok, "ab;", "cd\n"}},
        {:line, "ab\ncd", [line_delimiter: ?;], {:more, :undefined}},
        {:line, <<"ab", 0, "cd\n">>, [line_delimiter: 0], {:ok, <<"ab", 0>>, "cd\n"}},
        {:line, <<"ab", 255, "cd\n">>, [line_delimiter: 255], {:ok, <<"ab", 255>>, "cd\n"}}
      ]

      for {type, input, options, expected} <- rows do
        assert :erlang.decode_packet(type, input, options) == expected
      end
    end

    test "limits a line with line_length and packet_size" do
      rows = [
        # line_length cuts the line
        {:line, "abcdef\ngh", [line_length: 4], {:ok, "abcd", "ef\ngh"}},
        {:line, "abcdef", [line_length: 4], {:ok, "abcd", "ef"}},
        {:line, "abcd", [line_length: 4], {:ok, "abcd", ""}},
        {:line, "abcd\n", [line_length: 4], {:ok, "abcd", "\n"}},
        {:line, "abc\nde", [line_length: 4], {:ok, "abc\n", "de"}},
        {:line, "abc", [line_length: 4], {:more, :undefined}},
        {:line, "", [line_length: 4], {:more, :undefined}},
        # packet_size, which counts the delimiter
        {:line, "abc\nde", [packet_size: 4], {:ok, "abc\n", "de"}},
        {:line, "abcd\ne", [packet_size: 4], {:error, :invalid}},
        {:line, "abc", [packet_size: 4], {:more, :undefined}},
        {:line, "abcd", [packet_size: 4], {:error, :invalid}},
        {:line, "abcde", [packet_size: 4], {:error, :invalid}},
        # Both
        {:line, "ab\ncd", [packet_size: 4, line_length: 4], {:ok, "ab\n", "cd"}},
        {:line, "ab", [packet_size: 4, line_length: 4], {:more, :undefined}},
        {:line, "abc\nde", [packet_size: 4, line_length: 2], {:ok, "ab", "c\nde"}},
        {:line, "abc", [packet_size: 4, line_length: 2], {:ok, "ab", "c"}},
        {:line, "abcd\ne", [packet_size: 4, line_length: 5], {:error, :invalid}},
        {:line, "abcdef", [packet_size: 4, line_length: 5], {:error, :invalid}}
      ]

      for {type, input, options, expected} <- rows do
        assert :erlang.decode_packet(type, input, options) == expected
      end
    end

    # The checks of otp_9389_line in OTP's decode_packet_SUITE. The last one has a test of its own, which
    # is client-only.
    test "reads the lines of OTP's test of packet_size and line_length" do
      line_1 = "0123456789012345678\n"
      line_2 = "0123456789\n"
      line_3 = "01234567890123456789\n"

      rows = [
        {:line, line_1 <> line_2 <> line_3, [packet_size: 20], {:ok, line_1, line_2 <> line_3}},
        {:line, line_2 <> line_3, [packet_size: 20], {:ok, line_2, line_3}},
        {:line, line_3, [packet_size: 20], {:error, :invalid}},
        {:line, line_1 <> line_2 <> line_3, [line_length: 20], {:ok, line_1, line_2 <> line_3}},
        {:line, line_2 <> line_3, [line_length: 20], {:ok, line_2, line_3}},
        {:line, line_3, [line_length: 20], {:ok, "01234567890123456789", "\n"}},
        {:line, line_1 <> line_2 <> line_3, [packet_size: 20, line_length: 20],
         {:ok, line_1, line_2 <> line_3}},
        {:line, line_2 <> line_3, [packet_size: 20, line_length: 20], {:ok, line_2, line_3}}
      ]

      for {type, input, options, expected} <- rows do
        assert :erlang.decode_packet(type, input, options) == expected
      end
    end

    test "reads an HTTP line only when it's whole" do
      rows = [
        # No input
        {:http, "", [], {:more, :undefined}},
        {:httph, "", [], {:more, :undefined}},
        {:http_bin, "", [], {:more, :undefined}},
        {:httph_bin, "", [], {:more, :undefined}},
        {:http, "", [packet_size: 1], {:more, :undefined}},
        # No newline
        {:http, "GET / HTTP/1.1", [], {:more, :undefined}},
        {:http, "GET / HTTP/1.1\r", [], {:more, :undefined}},
        {:httph, "Host: a", [], {:more, :undefined}},
        # A header line may go on in the next one
        {:httph, "Host: a\r\n", [], {:more, :undefined}},
        {:httph, "Host: a\r\n b\r\n", [], {:more, :undefined}},
        {:httph, "Host: a\r\n b", [], {:more, :undefined}},
        # packet_size, which counts the newline
        {:http, "GET /\nab", [packet_size: 6],
         {:ok, {:http_request, :GET, {:abs_path, ~c"/"}, {0, 9}}, "ab"}},
        {:http, "GET /\nab", [packet_size: 5], {:error, :invalid}},
        {:httph, "A: b\r\n\r\n", [packet_size: 6],
         {:ok, {:http_header, 0, ~c"A", ~c"A", ~c"b"}, "\r\n"}},
        {:httph, "A: b\r\n\r\n", [packet_size: 5], {:error, :invalid}},
        {:http, "GET /", [packet_size: 6], {:more, :undefined}},
        {:http, "GET /", [packet_size: 5], {:error, :invalid}},
        {:http, "GET /ab", [packet_size: 5], {:error, :invalid}},
        {:httph, "A: b\n", [packet_size: 5], {:error, :invalid}},
        {:httph, "A: b\n", [packet_size: 6], {:more, :undefined}},
        # line_length limits the line when there's no packet_size
        {:http, "GET /\nab", [line_length: 6],
         {:ok, {:http_request, :GET, {:abs_path, ~c"/"}, {0, 9}}, "ab"}},
        {:http, "GET /\nab", [line_length: 5], {:error, :invalid}},
        {:http, "GET /", [line_length: 6], {:more, :undefined}},
        {:http, "GET /", [line_length: 5], {:error, :invalid}},
        {:http, "GET /\nab", [packet_size: 6, line_length: 5],
         {:ok, {:http_request, :GET, {:abs_path, ~c"/"}, {0, 9}}, "ab"}},
        {:http, "GET /\nab", [packet_size: 5, line_length: 6], {:error, :invalid}},
        # Only packet_size limits an empty line
        {:httph, "\r\n", [line_length: 1], {:ok, :http_eoh, ""}},
        {:httph, "\r\n", [packet_size: 1], {:error, :invalid}},
        {:httph, "\r\n", [packet_size: 2], {:ok, :http_eoh, ""}},
        {:httph, "\n", [packet_size: 1], {:ok, :http_eoh, ""}}
      ]

      for {type, input, options, expected} <- rows do
        assert :erlang.decode_packet(type, input, options) == expected
      end
    end

    test "reads an HTTP request line" do
      rows = [
        {:http, "GET / HTTP/1.1\r\nHost: a\r\n", [],
         {:ok, {:http_request, :GET, {:abs_path, ~c"/"}, {1, 1}}, "Host: a\r\n"}},
        {:http, "GET / HTTP/1.1\nab", [],
         {:ok, {:http_request, :GET, {:abs_path, ~c"/"}, {1, 1}}, "ab"}},
        {:http, "GET / HTTP/1.1\n b\n", [],
         {:ok, {:http_request, :GET, {:abs_path, ~c"/"}, {1, 1}}, " b\n"}},
        {:http, "GET\t /a \t HTTP/1.0\r\n", [],
         {:ok, {:http_request, :GET, {:abs_path, ~c"/a"}, {1, 0}}, ""}},
        {:http, "GET / HTTP/12.345\r\n", [],
         {:ok, {:http_request, :GET, {:abs_path, ~c"/"}, {12, 345}}, ""}},
        # No version
        {:http, "GET /\r\n", [], {:ok, {:http_request, :GET, {:abs_path, ~c"/"}, {0, 9}}, ""}},
        {:http, "GET / \r\n", [], {:ok, {:http_request, :GET, {:abs_path, ~c"/"}, {0, 9}}, ""}},
        # Bytes after the version
        {:http, "GET / HTTP/1.1 abc\r\n", [],
         {:ok, {:http_request, :GET, {:abs_path, ~c"/"}, {1, 1}}, ""}},
        {:http, "GET / HTTP/1.1abc\r\n", [],
         {:ok, {:http_request, :GET, {:abs_path, ~c"/"}, {1, 1}}, ""}},
        # Numbers wrap at 32 bits
        {:http, "GET / HTTP/4294967297.2147483648\r\n", [],
         {:ok, {:http_request, :GET, {:abs_path, ~c"/"}, {1, -2_147_483_648}}, ""}},
        # Unknown methods
        {:http, "PATCH / HTTP/1.1\r\n", [],
         {:ok, {:http_request, ~c"PATCH", {:abs_path, ~c"/"}, {1, 1}}, ""}},
        {:http, "get / HTTP/1.1\r\n", [],
         {:ok, {:http_request, ~c"get", {:abs_path, ~c"/"}, {1, 1}}, ""}},
        {:http, "OPTIONSX / HTTP/1.1\r\n", [],
         {:ok, {:http_request, ~c"OPTIONSX", {:abs_path, ~c"/"}, {1, 1}}, ""}},
        {:http, <<"A", 127, " / HTTP/1.1\r\n">>, [],
         {:ok, {:http_request, [65, 127], {:abs_path, ~c"/"}, {1, 1}}, ""}},
        # An empty line after the request line
        {:http, "GET /\n\r\n", [],
         {:ok, {:http_request, :GET, {:abs_path, ~c"/"}, {0, 9}}, "\r\n"}},
        # Only one CR is dropped
        {:http, "GET /a\r\r\n", [],
         {:ok, {:http_request, :GET, {:abs_path, ~c"/a\r"}, {0, 9}}, ""}}
      ]

      for {type, input, options, expected} <- rows do
        assert :erlang.decode_packet(type, input, options) == expected
      end
    end

    test "reads the URI of an HTTP request line" do
      rows = [
        {:http, "GET * HTTP/1.1\r\n", [], {:ok, {:http_request, :GET, :*, {1, 1}}, ""}},
        {:http, "GET / HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:abs_path, ~c"/"}, {1, 1}}, ""}},
        {:http, "GET /a/b?c=d HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:abs_path, ~c"/a/b?c=d"}, {1, 1}}, ""}},
        {:http, "GET a HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:abs_path, ~c"a"}, {1, 1}}, ""}},
        {:http, "GET //a/b HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:abs_path, ~c"//a/b"}, {1, 1}}, ""}},
        {:http, "GET ** HTTP/1.1\r\n", [], {:ok, {:http_request, :GET, ~c"**", {1, 1}}, ""}},
        {:http, "GET http://a.b/c HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:absoluteURI, :http, ~c"a.b", :undefined, ~c"/c"}, {1, 1}},
          ""}},
        {:http, "GET https://a.b/c HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:absoluteURI, :https, ~c"a.b", :undefined, ~c"/c"}, {1, 1}},
          ""}},
        {:http, "GET HtTp://a.b/C HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:absoluteURI, :http, ~c"a.b", :undefined, ~c"/C"}, {1, 1}},
          ""}},
        {:http, "GET HTTPS://a.b/c HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:absoluteURI, :https, ~c"a.b", :undefined, ~c"/c"}, {1, 1}},
          ""}},
        {:http, "GET http://a.b HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:absoluteURI, :http, ~c"a.b", :undefined, ~c"/"}, {1, 1}},
          ""}},
        {:http, "GET http:// HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:absoluteURI, :http, ~c"", :undefined, ~c"/"}, {1, 1}}, ""}},
        {:http, "GET https:// HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:absoluteURI, :https, ~c"", :undefined, ~c"/"}, {1, 1}}, ""}},
        {:http, "GET http:///a HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:absoluteURI, :http, ~c"", :undefined, ~c"/a"}, {1, 1}}, ""}},
        {:http, "GET http://a:80/b HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:absoluteURI, :http, ~c"a", 80, ~c"/b"}, {1, 1}}, ""}},
        {:http, "GET http://a:80 HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:absoluteURI, :http, ~c"a", 80, ~c"/"}, {1, 1}}, ""}},
        {:http, "GET http://a:/b HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:absoluteURI, :http, ~c"a", :undefined, ~c"/b"}, {1, 1}},
          ""}},
        {:http, "GET http://a:0/b HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:absoluteURI, :http, ~c"a", :undefined, ~c"/b"}, {1, 1}},
          ""}},
        {:http, "GET http://a:8x/b HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:absoluteURI, :http, ~c"a", :undefined, ~c"/b"}, {1, 1}},
          ""}},
        {:http, "GET http://a:1:2/b HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:absoluteURI, :http, ~c"a", :undefined, ~c"/b"}, {1, 1}},
          ""}},
        {:http, "GET http://a:4294967296/b HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:absoluteURI, :http, ~c"a", :undefined, ~c"/b"}, {1, 1}},
          ""}},
        {:http, "GET http://a:4294967297/b HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:absoluteURI, :http, ~c"a", 1, ~c"/b"}, {1, 1}}, ""}},
        {:http, "GET http://a:2147483648/b HTTP/1.1\r\n", [],
         {:ok,
          {:http_request, :GET, {:absoluteURI, :http, ~c"a", -2_147_483_648, ~c"/b"}, {1, 1}}, ""}},
        {:http, "GET http://a/b:80 HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:absoluteURI, :http, ~c"a", :undefined, ~c"/b:80"}, {1, 1}},
          ""}},
        {:http, "GET http://[::1]/a HTTP/1.1\r\n", [],
         {:ok,
          {:http_request, :GET, {:absoluteURI, :http, ~c"[::1]", :undefined, ~c"/a"}, {1, 1}}, ""}},
        {:http, "GET http://[::1]:4000/a HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:absoluteURI, :http, ~c"[::1]", 4000, ~c"/a"}, {1, 1}}, ""}},
        {:http, "GET http://[::1]:4000 HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:absoluteURI, :http, ~c"[::1]", 4000, ~c"/"}, {1, 1}}, ""}},
        {:http, "GET http://[::1]:/a HTTP/1.1\r\n", [],
         {:ok,
          {:http_request, :GET, {:absoluteURI, :http, ~c"[::1]", :undefined, ~c"/a"}, {1, 1}}, ""}},
        {:http, "GET http://[::1]:0/a HTTP/1.1\r\n", [],
         {:ok,
          {:http_request, :GET, {:absoluteURI, :http, ~c"[::1]", :undefined, ~c"/a"}, {1, 1}}, ""}},
        {:http, "GET http://[::1]:4x/a HTTP/1.1\r\n", [],
         {:ok,
          {:http_request, :GET, {:absoluteURI, :http, ~c"[::1]", :undefined, ~c"/a"}, {1, 1}}, ""}},
        {:http, "GET http://[::1]b:4/a HTTP/1.1\r\n", [],
         {:ok,
          {:http_request, :GET, {:absoluteURI, :http, ~c"[::1]", :undefined, ~c"/a"}, {1, 1}}, ""}},
        {:http, "GET http://[::1]:4:5/a HTTP/1.1\r\n", [],
         {:ok,
          {:http_request, :GET, {:absoluteURI, :http, ~c"[::1]", :undefined, ~c"/a"}, {1, 1}}, ""}},
        {:http, "GET http://[::1/a HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:absoluteURI, :http, ~c"[", :undefined, ~c"/a"}, {1, 1}},
          ""}},
        {:http, "GET http://[a]/b HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:absoluteURI, :http, ~c"[a]", :undefined, ~c"/b"}, {1, 1}},
          ""}},
        {:http, "GET http://a[::1]:4/b HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:absoluteURI, :http, ~c"a[", :undefined, ~c"/b"}, {1, 1}},
          ""}},
        {:http, "GET mailto:a@b HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:scheme, ~c"mailto", ~c"a@b"}, {1, 1}}, ""}},
        {:http, "GET a:80 HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:scheme, ~c"a", ~c"80"}, {1, 1}}, ""}},
        {:http, "GET :a HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:scheme, ~c"", ~c"a"}, {1, 1}}, ""}},
        {:http, "GET a: HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:scheme, ~c"a", ~c""}, {1, 1}}, ""}},
        {:http, "GET http:/a HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:scheme, ~c"http", ~c"/a"}, {1, 1}}, ""}},
        {:http, "GET https: HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:scheme, ~c"https", ~c""}, {1, 1}}, ""}},
        {:http, "GET abc HTTP/1.1\r\n", [], {:ok, {:http_request, :GET, ~c"abc", {1, 1}}, ""}},
        {:http, "GET a/b HTTP/1.1\r\n", [], {:ok, {:http_request, :GET, ~c"a/b", {1, 1}}, ""}}
      ]

      for {type, input, options, expected} <- rows do
        assert :erlang.decode_packet(type, input, options) == expected
      end
    end

    test "reads an HTTP response line" do
      rows = [
        {:http, "HTTP/1.1 200 OK\r\nHost: a\r\n", [],
         {:ok, {:http_response, {1, 1}, 200, ~c"OK"}, "Host: a\r\n"}},
        {:http, "HTTP/1.0 404 Not Found\nab", [],
         {:ok, {:http_response, {1, 0}, 404, ~c"Not Found"}, "ab"}},
        {:http, "HTTP/1.1\t 200 \t OK \r\n", [],
         {:ok, {:http_response, {1, 1}, 200, ~c"OK "}, ""}},
        # An empty phrase
        {:http, "HTTP/1.1 200\r\n", [], {:ok, {:http_response, {1, 1}, 200, ~c""}, ""}},
        {:http, "HTTP/1.1 200 \r\n", [], {:ok, {:http_response, {1, 1}, 200, ~c""}, ""}},
        {:http, "HTTP/1.1 \r\n", [], {:ok, {:http_response, {1, 1}, 0, ~c""}, ""}},
        {:http, <<"HTTP/1.1 200 ", 233, "\r\n">>, [],
         {:ok, {:http_response, {1, 1}, 200, [233]}, ""}},
        # Numbers wrap at 32 bits
        {:http, "HTTP/4294967297.2147483648 4294967496 OK\r\n", [],
         {:ok, {:http_response, {1, -2_147_483_648}, 200, ~c"OK"}, ""}}
      ]

      for {type, input, options, expected} <- rows do
        assert :erlang.decode_packet(type, input, options) == expected
      end
    end

    test "gives an error term for a bad HTTP request or response line" do
      rows = [
        {:http, "\nab", [], {:ok, {:http_error, ~c"\n"}, "ab"}},
        {:http, "\r\nab", [], {:ok, {:http_error, ~c"\r\n"}, "ab"}},
        {:http, " \r\n", [], {:ok, {:http_error, ~c" \r\n"}, ""}},
        {:http, "GET\r\n", [], {:ok, {:http_error, ~c"GET\r\n"}, ""}},
        {:http, "GET \r\nab", [], {:ok, {:http_error, ~c"GET \r\n"}, "ab"}},
        {:http, " GET / HTTP/1.1\r\n", [], {:ok, {:http_error, ~c" GET / HTTP/1.1\r\n"}, ""}},
        {:http, "G@T / HTTP/1.1\r\n", [], {:ok, {:http_error, ~c"G@T / HTTP/1.1\r\n"}, ""}},
        {:http, <<"G", 233, "T / HTTP/1.1\r\n">>, [],
         {:ok, {:http_error, [71, 233, 84, 32, 47, 32, 72, 84, 84, 80, 47, 49, 46, 49, 13, 10]},
          ""}},
        {:http, "GET / abc\n", [], {:ok, {:http_error, ~c"GET / abc\n"}, ""}},
        {:http, "GET / http/1.1\r\n", [], {:ok, {:http_error, ~c"GET / http/1.1\r\n"}, ""}},
        {:http, "GET / HTTP\r\n", [], {:ok, {:http_error, ~c"GET / HTTP\r\n"}, ""}},
        {:http, "GET / HTTP/\r\n", [], {:ok, {:http_error, ~c"GET / HTTP/\r\n"}, ""}},
        {:http, "GET / HTTP/1\r\n", [], {:ok, {:http_error, ~c"GET / HTTP/1\r\n"}, ""}},
        {:http, "GET / HTTP/1.\r\n", [], {:ok, {:http_error, ~c"GET / HTTP/1.\r\n"}, ""}},
        {:http, "GET / HTTP/.1\r\n", [], {:ok, {:http_error, ~c"GET / HTTP/.1\r\n"}, ""}},
        {:http, "GET / HTTP/1,1\r\n", [], {:ok, {:http_error, ~c"GET / HTTP/1,1\r\n"}, ""}},
        {:http, "GET / a HTTP/1.1\r\n", [], {:ok, {:http_error, ~c"GET / a HTTP/1.1\r\n"}, ""}},
        {:http, "HTTP/\r\n", [], {:ok, {:http_error, ~c"HTTP/\r\n"}, ""}},
        {:http, "HTTP/1 200 OK\r\n", [], {:ok, {:http_error, ~c"HTTP/1 200 OK\r\n"}, ""}},
        {:http, "HTTP/1\r\n", [], {:ok, {:http_error, ~c"HTTP/1\r\n"}, ""}},
        {:http, "HTTP/.1 200 OK\r\n", [], {:ok, {:http_error, ~c"HTTP/.1 200 OK\r\n"}, ""}},
        {:http, "HTTP/1. 200 OK\r\n", [], {:ok, {:http_error, ~c"HTTP/1. 200 OK\r\n"}, ""}},
        {:http, "HTTP/1.1\r\n", [], {:ok, {:http_error, ~c"HTTP/1.1\r\n"}, ""}},
        {:http, "HTTP/1.1a 200 OK\r\n", [], {:ok, {:http_error, ~c"HTTP/1.1a 200 OK\r\n"}, ""}},
        {:http, "HTTP/1.1 OK\r\n", [], {:ok, {:http_error, ~c"HTTP/1.1 OK\r\n"}, ""}},
        {:http, "HTTP/1.1 200OK\r\n", [], {:ok, {:http_error, ~c"HTTP/1.1 200OK\r\n"}, ""}},
        {:http, "HTTP 200 OK\r\n", [], {:ok, {:http_error, ~c"HTTP 200 OK\r\n"}, ""}}
      ]

      for {type, input, options, expected} <- rows do
        assert :erlang.decode_packet(type, input, options) == expected
      end
    end

    test "reads an HTTP header line" do
      rows = [
        {:httph, "Host: a.b\r\nab", [],
         {:ok, {:http_header, 14, :Host, ~c"Host", ~c"a.b"}, "ab"}},
        {:httph, "hOST:a.b\nab", [], {:ok, {:http_header, 14, :Host, ~c"hOST", ~c"a.b"}, "ab"}},
        {:httph, "CONTENT-type: \t a b \r\n\r\n", [],
         {:ok, {:http_header, 42, :"Content-Type", ~c"CONTENT-type", ~c"a b "}, "\r\n"}},
        # Unknown names
        {:httph, "x-aBC-dE: 1\r\n\r\n", [],
         {:ok, {:http_header, 0, ~c"X-Abc-De", ~c"x-aBC-dE", ~c"1"}, "\r\n"}},
        {:httph, "a--b: 1\r\n\r\n", [],
         {:ok, {:http_header, 0, ~c"A--b", ~c"a--b", ~c"1"}, "\r\n"}},
        {:httph, "-a-: 1\r\n\r\n", [], {:ok, {:http_header, 0, ~c"-a-", ~c"-a-", ~c"1"}, "\r\n"}},
        {:httph, "aB1.c_D: 1\r\n\r\n", [],
         {:ok, {:http_header, 0, ~c"Ab1.c_d", ~c"aB1.c_D", ~c"1"}, "\r\n"}},
        {:httph, ": a\r\n\r\n", [], {:ok, {:http_header, 0, ~c"", ~c"", ~c"a"}, "\r\n"}},
        {:httph, <<"a", 127, "B: 1\r\n\r\n">>, [],
         {:ok, {:http_header, 0, [65, 127, 98], [97, 127, 66], ~c"1"}, "\r\n"}},
        # Names of 50 and 51 bytes
        {:httph, "xaB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-c: 1\r\n\r\n", [],
         {:ok,
          {:http_header, 0, ~c"Xab-Ab-Ab-Ab-Ab-Ab-Ab-Ab-Ab-Ab-Ab-Ab-Ab-Ab-Ab-Ab-C",
           ~c"xaB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-c", ~c"1"}, "\r\n"}},
        {:httph, "xaB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-cD: 1\r\n\r\n", [],
         {:ok,
          {:http_header, 0, ~c"xaB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-cD",
           ~c"xaB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-cD", ~c"1"}, "\r\n"}},
        # Continuation lines
        {:httph, "Host: a\r\n b\r\n\tc\r\nab", [],
         {:ok, {:http_header, 14, :Host, ~c"Host", ~c"a\r\n b\r\n\tc"}, "ab"}},
        {:httph, "Host: a\n b\nab", [],
         {:ok, {:http_header, 14, :Host, ~c"Host", ~c"a\n b"}, "ab"}},
        {:httph, "a\n b\n", [], {:ok, {:http_error, ~c"a\n"}, " b\n"}},
        # Values
        {:httph, "Host:\r\n\r\n", [], {:ok, {:http_header, 14, :Host, ~c"Host", ~c""}, "\r\n"}},
        {:httph, "Host: \r\n\r\n", [], {:ok, {:http_header, 14, :Host, ~c"Host", ~c""}, "\r\n"}},
        {:httph, <<"Host: ", 233, "\r\n\r\n">>, [],
         {:ok, {:http_header, 14, :Host, ~c"Host", [233]}, "\r\n"}},
        {:httph, "Host: a:b\r\n\r\n", [],
         {:ok, {:http_header, 14, :Host, ~c"Host", ~c"a:b"}, "\r\n"}},
        # The end of the headers
        {:httph, "\r\nab", [], {:ok, :http_eoh, "ab"}},
        {:httph, "\r\n", [], {:ok, :http_eoh, ""}},
        {:httph, "\n", [], {:ok, :http_eoh, ""}},
        {:httph, "\nab", [], {:ok, :http_eoh, "ab"}},
        # Bad lines
        {:httph, "Host\r\nab", [], {:ok, {:http_error, ~c"Host\r\n"}, "ab"}},
        {:httph, "Host : a\r\nab", [], {:ok, {:http_error, ~c"Host : a\r\n"}, "ab"}},
        {:httph, " Host: a\r\nab", [], {:ok, {:http_error, ~c" Host: a\r\n"}, "ab"}},
        {:httph, "Ho@st: a\r\nab", [], {:ok, {:http_error, ~c"Ho@st: a\r\n"}, "ab"}},
        {:httph, <<"H", 233, "st: a\r\nab">>, [],
         {:ok, {:http_error, [72, 233, 115, 116, 58, 32, 97, 13, 10]}, "ab"}},
        {:httph, "GET / HTTP/1.1\r\nab", [], {:ok, {:http_error, ~c"GET / HTTP/1.1\r\n"}, "ab"}}
      ]

      for {type, input, options, expected} <- rows do
        assert :erlang.decode_packet(type, input, options) == expected
      end
    end

    test "gives binaries for http_bin and httph_bin" do
      rows = [
        {:http_bin, "GET /a HTTP/1.1\r\nab", [],
         {:ok, {:http_request, :GET, {:abs_path, "/a"}, {1, 1}}, "ab"}},
        {:http_bin, "PATCH * HTTP/1.1\r\n", [], {:ok, {:http_request, "PATCH", :*, {1, 1}}, ""}},
        {:http_bin, "GET http://a HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:absoluteURI, :http, "a", :undefined, "/"}, {1, 1}}, ""}},
        {:http_bin, "GET https://a:80/b HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:absoluteURI, :https, "a", 80, "/b"}, {1, 1}}, ""}},
        {:http_bin, "GET a:b HTTP/1.1\r\n", [],
         {:ok, {:http_request, :GET, {:scheme, "a", "b"}, {1, 1}}, ""}},
        {:http_bin, "GET ab HTTP/1.1\r\n", [], {:ok, {:http_request, :GET, "ab", {1, 1}}, ""}},
        {:http_bin, "HTTP/1.1 200 OK\r\n", [], {:ok, {:http_response, {1, 1}, 200, "OK"}, ""}},
        {:http_bin, "HTTP/1.1 200\r\n", [], {:ok, {:http_response, {1, 1}, 200, ""}, ""}},
        {:http_bin, "GET\r\nab", [], {:ok, {:http_error, "GET\r\n"}, "ab"}},
        {:http_bin, "GET\r\n", [], {:ok, {:http_error, "GET\r\n"}, ""}},
        {:httph_bin, "hOST: a\r\nab", [], {:ok, {:http_header, 14, :Host, "hOST", "a"}, "ab"}},
        {:httph_bin, "x-aBC: a\r\nab", [], {:ok, {:http_header, 0, "X-Abc", "x-aBC", "a"}, "ab"}},
        {:httph_bin, "xaB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-cD:\r\nab", [],
         {:ok,
          {:http_header, 0, "xaB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-cD",
           "xaB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-aB-cD", ""}, "ab"}},
        {:httph_bin, "Host: a\r\n b\r\n\r\n", [],
         {:ok, {:http_header, 14, :Host, "Host", "a\r\n b"}, "\r\n"}},
        {:httph_bin, <<"Host: ", 233, "\r\n\r\n">>, [],
         {:ok, {:http_header, 14, :Host, "Host", <<233>>}, "\r\n"}},
        {:httph_bin, "\r\nab", [], {:ok, :http_eoh, "ab"}},
        {:httph_bin, "Host\r\nab", [], {:ok, {:http_error, "Host\r\n"}, "ab"}}
      ]

      for {type, input, options, expected} <- rows do
        assert :erlang.decode_packet(type, input, options) == expected
      end
    end

    test "knows the HTTP header names and methods of OTP" do
      names = [
        {:"Cache-Control", 1},
        {:Connection, 2},
        {:Date, 3},
        {:Pragma, 4},
        {:"Transfer-Encoding", 5},
        {:Upgrade, 6},
        {:Via, 7},
        {:Accept, 8},
        {:"Accept-Charset", 9},
        {:"Accept-Encoding", 10},
        {:"Accept-Language", 11},
        {:Authorization, 12},
        {:From, 13},
        {:Host, 14},
        {:"If-Modified-Since", 15},
        {:"If-Match", 16},
        {:"If-None-Match", 17},
        {:"If-Range", 18},
        {:"If-Unmodified-Since", 19},
        {:"Max-Forwards", 20},
        {:"Proxy-Authorization", 21},
        {:Range, 22},
        {:Referer, 23},
        {:"User-Agent", 24},
        {:Age, 25},
        {:Location, 26},
        {:"Proxy-Authenticate", 27},
        {:Public, 28},
        {:"Retry-After", 29},
        {:Server, 30},
        {:Vary, 31},
        {:Warning, 32},
        {:"Www-Authenticate", 33},
        {:Allow, 34},
        {:"Content-Base", 35},
        {:"Content-Encoding", 36},
        {:"Content-Language", 37},
        {:"Content-Length", 38},
        {:"Content-Location", 39},
        {:"Content-Md5", 40},
        {:"Content-Range", 41},
        {:"Content-Type", 42},
        {:Etag, 43},
        {:Expires, 44},
        {:"Last-Modified", 45},
        {:"Accept-Ranges", 46},
        {:"Set-Cookie", 47},
        {:"Set-Cookie2", 48},
        {:"X-Forwarded-For", 49},
        {:Cookie, 50},
        {:"Keep-Alive", 51},
        {:"Proxy-Connection", 52}
      ]

      for {name, number} <- names do
        original_name =
          name
          |> Atom.to_string()
          |> String.downcase()

        packet = {:http_header, number, name, original_name, "a"}

        assert :erlang.decode_packet(:httph_bin, original_name <> ": a\n\n", []) ==
                 {:ok, packet, "\n"}
      end

      for method <- [:OPTIONS, :GET, :HEAD, :POST, :PUT, :DELETE, :TRACE] do
        packet = {:http_request, method, {:abs_path, "/"}, {1, 1}}

        assert :erlang.decode_packet(:http_bin, "#{method} / HTTP/1.1\n", []) == {:ok, packet, ""}
      end
    end

    test "takes the options up to their limits, and the last one of a repeated option" do
      rows = [
        {:raw, "abc", [packet_size: 2, packet_size: 3], {:ok, "abc", ""}},
        {:raw, "abc", [packet_size: 3, packet_size: 2], {:error, :invalid}},
        {:line, "abcd\n", [line_length: 2, line_length: 3], {:ok, "abc", "d\n"}},
        {:line, "a;b,c", [line_delimiter: ?;, line_delimiter: ?,], {:ok, "a;b,", "c"}},
        {:raw, "abc", [packet_size: 2, packet_size: 0], {:ok, "abc", ""}},
        {:line, "abc\n", [packet_size: 0, line_length: 0], {:ok, "abc\n", ""}},
        {:line, "abc\n", [packet_size: 0xFFFFFFFF, line_length: 0xFFFFFFFF], {:ok, "abc\n", ""}},
        {4, <<0xFF, 0xFF, 0xFF, 0xFF>>, [packet_size: 0xFFFFFFFF], {:error, :invalid}},
        {1, <<1, "ab">>, [line_length: 0], {:ok, "a", "b"}}
      ]

      for {type, input, options, expected} <- rows do
        assert :erlang.decode_packet(type, input, options) == expected
      end
    end

    test "reads a binary that starts inside a byte of a bigger bitstring" do
      rows = [
        {:raw, "abc", [], {:ok, "abc", ""}},
        {1, <<3, "abcde">>, [], {:ok, "abc", "de"}},
        {:fcgi, <<1, 6, 0, 1, 0, 3, 2, 0, "abc", 0, 0, "de">>, [],
         {:ok, <<1, 6, 0, 1, 0, 3, 2, 0, "abc">>, "de"}},
        {:line, "abc\nde", [], {:ok, "abc\n", "de"}},
        {:ssl_tls, <<23, 3, 1, 0, 3, "abcde">>, [],
         {:ok, {:ssl_tls, [], 23, {3, 1}, "abc"}, "de"}},
        {:ssl_tls, <<0x80, 6, 1, 3, 2, "abcde">>, [],
         {:ok, {:ssl_tls, [], 22, {3, 2}, <<1, 0, 0, 5, 3, 2, "abc">>}, "de"}},
        {:http_bin, "GET http://a:80/b HTTP/1.1\nab", [],
         {:ok, {:http_request, :GET, {:absoluteURI, :http, "a", 80, "/b"}, {1, 1}}, "ab"}},
        {:httph, "x-a: b\r\nab", [], {:ok, {:http_header, 0, ~c"X-A", ~c"x-a", ~c"b"}, "ab"}},
        {:httph_bin, "x-a: b\r\nab", [], {:ok, {:http_header, 0, "X-A", "x-a", "b"}, "ab"}}
      ]

      for {type, input, options, expected} <- rows do
        <<_start::3, tail::binary>> = <<5::3, input::binary, 9>>
        shifted = binary_part(tail, 0, byte_size(input))

        assert :erlang.decode_packet(type, shifted, options) == expected
        assert shifted == input
      end
    end

    test "raises ArgumentError if the type is unknown" do
      for type <- [:a, :"1", 3, -1, 1.0, 2 ** 70, "raw", [], {:raw}] do
        assert_error ArgumentError,
                     build_multi_argument_error_msg([
                       {1, "invalid packet type"},
                       {3, "invalid option in list"}
                     ]),
                     {:erlang, :decode_packet, [type, "abc", []]}
      end
    end

    test "raises ArgumentError if the type is unknown and the second argument is not a binary" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {1, "invalid packet type"},
                     {2, "not a binary"}
                   ]),
                   {:erlang, :decode_packet, [:a, :b, []]}
    end

    test "raises ArgumentError if the second argument is not a binary" do
      for term <- [:a, ~c"abc", <<5::3>>, <<"abc", 1::1>>] do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "not a binary"),
                     {:erlang, :decode_packet, [:raw, term, []]}
      end
    end

    test "raises ArgumentError if the options are not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a list"),
                   {:erlang, :decode_packet, [:raw, "abc", :a]}
    end

    test "raises ArgumentError if the options are an improper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a proper list"),
                   {:erlang, :decode_packet, [:raw, "abc", [{:packet_size, 5} | :a]]}
    end

    test "raises ArgumentError for an invalid option" do
      rows = [
        {:raw, :packet_size},
        {:raw, {:a, 1}},
        {:raw, {"packet_size", 1}},
        {:raw, {:packet_size}},
        {:raw, {:packet_size, 1, 2}},
        {:raw, {:packet_size, -1}},
        {:raw, {:packet_size, 0x100000000}},
        {:raw, {:packet_size, 2 ** 70}},
        {:raw, {:packet_size, 1.0}},
        {:raw, {:packet_size, :a}},
        {:line, {:line_length, -1}},
        {:line, {:line_length, 0x100000000}},
        {:line, {:line_delimiter, -1}},
        {:line, {:line_delimiter, 256}},
        {:line, {:line_delimiter, "\n"}},
        {:raw, {:line_delimiter, 10}},
        {:http, {:line_delimiter, 10}}
      ]

      for {type, option} <- rows do
        assert_error ArgumentError,
                     build_argument_error_msg(3, "invalid option in list"),
                     {:erlang, :decode_packet, [type, "abc", [{:packet_size, 5}, option]]}
      end
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :erlang.decode_packet(:raw, wrap_term(:a), [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :decode_packet, [:raw, :a, []],
                [error_info: %{module: :erl_erts_errors}]}
    end

    test "error frame carries the cause for an unknown type" do
      top_frame =
        try do
          :a
          |> wrap_term()
          |> :erlang.decode_packet("abc", [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :decode_packet, [:a, "abc", []],
                [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
    end
  end

  describe "delete_element/2" do
    test "deletes the only item from a single-item tuple" do
      assert :erlang.delete_element(1, {5}) == {}
    end

    test "deletes the first item from a tuple with multiple items" do
      assert :erlang.delete_element(1, {5, 6, 7}) == {6, 7}
    end

    test "deletes a middle item from a tuple with multiple items" do
      assert :erlang.delete_element(2, {5, 6, 7}) == {5, 7}
    end

    test "deletes the last item from a tuple with multiple items" do
      assert :erlang.delete_element(3, {5, 6, 7}) == {5, 6}
    end

    test "raises ArgumentError if the first argument is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an integer"),
                   {:erlang, :delete_element, [:abc, {5, 6, 7}]}
    end

    test "raises ArgumentError if the second argument is not a tuple" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a tuple"),
                   {:erlang, :delete_element, [1, :abc]}
    end

    test "raises ArgumentError if the given index is greater than the number of elements in the tuple" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "out of range"),
                   {:erlang, :delete_element, [10, {5, 6, 7}]}
    end

    test "raises ArgumentError if the given index is 0" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "out of range"),
                   {:erlang, :delete_element, [0, {5, 6, 7}]}
    end

    test "raises ArgumentError if the given index is negative" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "out of range"),
                   {:erlang, :delete_element, [-1, {5, 6, 7}]}
    end

    test "error frame carries args and error_info" do
      index = wrap_term(:a)
      tuple = wrap_term(:b)

      top_frame =
        try do
          :erlang.delete_element(index, tuple)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :delete_element, [:a, :b], @erts_info}
    end
  end

  describe "delete_module/1" do
    test "returns undefined for a module that isn't loaded" do
      assert :erlang.delete_module(:erlang_test_not_loaded) == :undefined
    end

    test "deletes the current version of a module" do
      load_module(:erlang_test_delete_module_1)

      assert :erlang.delete_module(:erlang_test_delete_module_1) == true
      assert :erlang.module_loaded(:erlang_test_delete_module_1) == false
    end

    test "returns true for a module whose code was deleted and purged" do
      load_module(:erlang_test_delete_module_3)
      :erlang.delete_module(:erlang_test_delete_module_3)
      :erts_code_purger.purge(:erlang_test_delete_module_3)

      assert :erlang.delete_module(:erlang_test_delete_module_3) == true
      assert :erlang.check_old_code(:erlang_test_delete_module_3) == false
    end

    test "raises ArgumentError if the module has old code" do
      load_module(:erlang_test_delete_module_2)
      :erlang.delete_module(:erlang_test_delete_module_2)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom"),
                   {:erlang, :delete_module, [:erlang_test_delete_module_2]}
    end

    test "raises ArgumentError if the argument is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom"),
                   {:erlang, :delete_module, [1]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.delete_module(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :delete_module, [1], @erts_info}
    end
  end

  describe "demonitor/1" do
    test "takes away a monitor that hasn't fired, so it never fires" do
      pid = spawn(fn -> Process.sleep(:infinity) end)
      ref = :erlang.monitor(:process, pid)

      assert :erlang.demonitor(ref) === true

      Process.exit(pid, :my_reason)
      ref2 = :erlang.monitor(:process, pid)
      assert_receive {:DOWN, ^ref2, :process, ^pid, _reason}
      refute_received {:DOWN, ^ref, _type, _item, _reason}
    end

    test "returns true and leaves the DOWN message after the monitor fired" do
      pid = spawn(fn -> Process.sleep(:infinity) end)
      ref = :erlang.monitor(:process, pid)
      Process.exit(pid, :my_reason)
      wait_for_down(ref)

      assert :erlang.demonitor(ref) === true
      assert_received {:DOWN, ^ref, :process, ^pid, :my_reason}
    end

    test "returns true for a reference of no monitor, also of the client's node from another creation" do
      for ref <- [make_ref(), remote_ref(node(), 7)] do
        assert :erlang.demonitor(ref) === true
      end
    end

    test "leaves a monitor of another process with the reference" do
      target = spawn(fn -> Process.sleep(:infinity) end)
      test_pid = self()

      spawn(fn ->
        ref = :erlang.monitor(:process, target)

        # Waits until the target has the monitor. Without it, the exit signal of the test process can
        # get there first.
        {:monitored_by, [_pid]} = :erlang.process_info(target, :monitored_by)

        send(test_pid, {:monitored, ref})
        receive do: (message -> send(test_pid, {:forwarded, message}))
      end)

      assert_receive {:monitored, ref}
      assert :erlang.demonitor(ref) === true

      Process.exit(target, :my_reason)
      assert_receive {:forwarded, {:DOWN, ^ref, :process, ^target, :my_reason}}
    end

    test "raises ArgumentError if the argument is not a reference, or is one of another node" do
      for ref <- [:a, remote_ref()] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not a reference"),
                     {:erlang, :demonitor, [ref]}
      end
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:a)

      top_frame =
        try do
          :erlang.demonitor(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :demonitor, [:a], @erts_info}
    end
  end

  describe "demonitor/2" do
    # Gives a monitor that has fired, with its DOWN message in the caller's mailbox.
    defp fired_monitor do
      pid = spawn(fn -> Process.sleep(:infinity) end)
      ref = :erlang.monitor(:process, pid)
      Process.exit(pid, :my_reason)
      wait_for_down(ref)

      {ref, pid}
    end

    test "takes away a monitor that hasn't fired, like demonitor/1, with no options" do
      pid = spawn(fn -> Process.sleep(:infinity) end)
      ref = :erlang.monitor(:process, pid)

      assert :erlang.demonitor(ref, []) === true

      Process.exit(pid, :my_reason)
      ref2 = :erlang.monitor(:process, pid)
      assert_receive {:DOWN, ^ref2, :process, ^pid, _reason}
      refute_received {:DOWN, ^ref, _type, _item, _reason}
    end

    test "with info, returns true if it took the monitor away" do
      pid = spawn(fn -> Process.sleep(:infinity) end)
      on_exit(fn -> Process.exit(pid, :kill) end)
      ref = :erlang.monitor(:process, pid)

      assert :erlang.demonitor(ref, [:info]) === true
    end

    test "with info, returns false after the monitor fired, and leaves the DOWN message" do
      {ref, pid} = fired_monitor()

      assert :erlang.demonitor(ref, [:info]) === false
      assert_received {:DOWN, ^ref, :process, ^pid, :my_reason}
    end

    test "with info, returns false for a reference of no monitor and for a monitor of the caller on itself" do
      self_ref = :erlang.monitor(:process, self())

      for ref <- [make_ref(), self_ref] do
        assert :erlang.demonitor(ref, [:info]) === false
      end
    end

    test "with info, takes away a monitor of the time offset" do
      ref = :erlang.monitor(:time_offset, :clock_service)

      assert :erlang.demonitor(ref, [:info]) === true
      assert :erlang.demonitor(ref, [:info]) === false
    end

    test "with flush, takes out the first 5-tuple with the reference after the monitor fired" do
      {ref, _pid} = fired_monitor()
      other = {:a, make_ref()}

      send(self(), other)
      send(self(), {:z, ref, 1, 2, 3})

      assert :erlang.demonitor(ref, [:flush]) === true
      assert {:messages, [^other, {:z, ^ref, 1, 2, 3}]} = Process.info(self(), :messages)
    end

    test "with flush, takes out only the first 5-tuple with the reference" do
      ref = make_ref()

      send(self(), {:z, ref, 1, 2, 3})
      send(self(), {:z, ref, 1, 2, 3})

      assert :erlang.demonitor(ref, [:flush]) === true
      assert {:messages, [{:z, ^ref, 1, 2, 3}]} = Process.info(self(), :messages)
    end

    test "with flush, takes nothing out when it took the monitor away" do
      pid = spawn(fn -> Process.sleep(:infinity) end)
      on_exit(fn -> Process.exit(pid, :kill) end)
      ref = :erlang.monitor(:process, pid)

      send(self(), {:z, ref, 1, 2, 3})

      assert :erlang.demonitor(ref, [:flush]) === true
      assert {:messages, [{:z, ^ref, 1, 2, 3}]} = Process.info(self(), :messages)
    end

    test "with flush and info, returns false and takes the DOWN message out after the monitor fired" do
      {ref, _pid} = fired_monitor()

      assert :erlang.demonitor(ref, [:flush, :info]) === false
      assert {:messages, []} = Process.info(self(), :messages)
    end

    test "takes repeated options" do
      assert :erlang.demonitor(make_ref(), [:info, :info, :flush]) === false
    end

    test "works in a spawned process" do
      target = spawn(fn -> Process.sleep(:infinity) end)
      on_exit(fn -> Process.exit(target, :kill) end)
      test_pid = self()

      spawn(fn ->
        ref = :erlang.monitor(:process, target)
        send(test_pid, {:result, :erlang.demonitor(ref, [:info])})
      end)

      assert_receive {:result, true}
    end

    test "raises ArgumentError if the first argument is not a reference" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a reference"),
                   {:erlang, :demonitor, [:a, []]}
    end

    test "raises ArgumentError if the reference is of another node" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid option in list"),
                   {:erlang, :demonitor, [remote_ref(), [:info]]}
    end

    test "raises ArgumentError if the options are not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a list"),
                   {:erlang, :demonitor, [make_ref(), :info]}
    end

    test "raises ArgumentError if the options are not a proper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a proper list"),
                   {:erlang, :demonitor, [make_ref(), [:info | :flush]]}
    end

    test "raises ArgumentError if an option is invalid, and takes no monitor away" do
      pid = spawn(fn -> Process.sleep(:infinity) end)
      on_exit(fn -> Process.exit(pid, :kill) end)
      ref = :erlang.monitor(:process, pid)

      for option <- [:a, {:info, true}, "info"] do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "invalid option in list"),
                     {:erlang, :demonitor, [ref, [:info, option]]}
      end

      assert :erlang.demonitor(ref, [:info]) === true
    end

    test "raises ArgumentError that reports all the invalid arguments" do
      expected_msg = build_multi_argument_error_msg([{1, "not a reference"}, {2, "not a list"}])

      assert_error ArgumentError, expected_msg, {:erlang, :demonitor, [:a, :b]}
    end

    test "raises ArgumentError that doesn't report an invalid option next to an invalid reference" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a reference"),
                   {:erlang, :demonitor, [:a, [:b]]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:a)

      top_frame =
        try do
          :erlang.demonitor(arg, [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :demonitor, [:a, []], @erts_info}
    end
  end

  describe "display/1" do
    # The text goes to the OS process's stdout, which a test can't capture, so it shows up in the
    # output of the test run.
    test "prints the term and returns true" do
      assert :erlang.display(:display_test) == true
    end
  end

  describe "display_string/2" do
    # The texts go to the OS process's stdout and stderr, which a test can't capture, so they show up
    # in the output of the test run.
    test "prints a charlist to stdout" do
      assert :erlang.display_string(:stdout, ~c"aż😀\n") == true
    end

    test "prints a binary to stderr" do
      assert :erlang.display_string(:stderr, "aż😀\n") == true
    end

    test "prints a binary that isn't valid UTF-8" do
      assert :erlang.display_string(:stdout, <<97, 255, 98>>) == true
    end

    test "returns true for an empty string" do
      assert :erlang.display_string(:stdout, []) == true
    end

    test "raises ArgumentError if the string isn't a flat list of characters or a binary" do
      invalid_strings = [
        :a,
        <<1::1, 0::1, 1::1>>,
        [97 | 98],
        [97, :x],
        [~c"a"],
        [-1],
        [0xD800],
        [0x110000]
      ]

      for string <- invalid_strings do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "not a list of characters"),
                     {:erlang, :display_string, [:stdout, string]}
      end
    end

    test "raises ArgumentError if the device isn't valid, also with an invalid string" do
      for device <- [:user, "stdout"] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not a valid device type"),
                     {:erlang, :display_string, [device, :a]}
      end
    end
  end

  describe "dist_ctrl_get_data/1" do
    test "plausible args" do
      handle = make_ref()

      assert_error ErlangError,
                   build_erlang_error_msg(":notsup"),
                   {:erlang, :dist_ctrl_get_data, [handle]}
    end

    test "args of wrong types" do
      assert_error ErlangError,
                   build_erlang_error_msg(":notsup"),
                   {:erlang, :dist_ctrl_get_data, [1]}
    end

    test "error frame carries args and error_info" do
      handle = make_ref()

      top_frame =
        try do
          :erlang.dist_ctrl_get_data(handle)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :dist_ctrl_get_data, [handle], @erts_info}
    end
  end

  describe "dist_ctrl_get_data_notification/1" do
    test "plausible args" do
      handle = make_ref()

      assert_error ErlangError,
                   build_erlang_error_msg(":notsup"),
                   {:erlang, :dist_ctrl_get_data_notification, [handle]}
    end

    test "args of wrong types" do
      assert_error ErlangError,
                   build_erlang_error_msg(":notsup"),
                   {:erlang, :dist_ctrl_get_data_notification, [1]}
    end

    test "error frame carries args and error_info" do
      handle = make_ref()

      top_frame =
        try do
          :erlang.dist_ctrl_get_data_notification(handle)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :dist_ctrl_get_data_notification, [handle], @erts_info}
    end
  end

  describe "dist_ctrl_get_opt/2" do
    test "plausible args" do
      handle = make_ref()

      assert_error ErlangError,
                   build_erlang_error_msg(":notsup"),
                   {:erlang, :dist_ctrl_get_opt, [handle, :get_size]}
    end

    test "args of wrong types" do
      assert_error ErlangError,
                   build_erlang_error_msg(":notsup"),
                   {:erlang, :dist_ctrl_get_opt, [1, 2]}
    end

    test "error frame carries args and error_info" do
      handle = make_ref()

      top_frame =
        try do
          :erlang.dist_ctrl_get_opt(handle, :get_size)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :dist_ctrl_get_opt, [handle, :get_size], @erts_info}
    end
  end

  describe "dist_ctrl_input_handler/2" do
    test "plausible args" do
      handle = make_ref()

      assert_error ErlangError,
                   build_erlang_error_msg(":notsup"),
                   {:erlang, :dist_ctrl_input_handler, [handle, self()]}
    end

    test "args of wrong types" do
      assert_error ErlangError,
                   build_erlang_error_msg(":notsup"),
                   {:erlang, :dist_ctrl_input_handler, [1, 2]}
    end

    test "error frame carries args and error_info" do
      handle = make_ref()

      top_frame =
        try do
          :erlang.dist_ctrl_input_handler(handle, self())
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :dist_ctrl_input_handler, [handle, self()], @erts_info}
    end
  end

  describe "dist_ctrl_put_data/2" do
    test "plausible args" do
      handle = make_ref()

      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :dist_ctrl_put_data, [handle, "abc"]}
    end

    test "args of wrong types" do
      assert_error ArgumentError, "argument error", {:erlang, :dist_ctrl_put_data, [1, 2]}
    end

    test "error frame carries args and error_info" do
      handle = make_ref()

      top_frame =
        try do
          :erlang.dist_ctrl_put_data(handle, "abc")
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :dist_ctrl_put_data, [handle, "abc"], @erts_info}
    end
  end

  describe "dist_ctrl_set_opt/3" do
    test "plausible args" do
      handle = make_ref()

      assert_error ErlangError,
                   build_erlang_error_msg(":notsup"),
                   {:erlang, :dist_ctrl_set_opt, [handle, :get_size, true]}
    end

    test "args of wrong types" do
      assert_error ErlangError,
                   build_erlang_error_msg(":notsup"),
                   {:erlang, :dist_ctrl_set_opt, [1, 2, 3]}
    end

    test "error frame carries args and error_info" do
      handle = make_ref()

      top_frame =
        try do
          :erlang.dist_ctrl_set_opt(handle, :get_size, true)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :dist_ctrl_set_opt, [handle, :get_size, true], @erts_info}
    end
  end

  describe "dist_get_stat/1" do
    test "plausible args" do
      handle = make_ref()

      assert_error ArgumentError, "argument error", {:erlang, :dist_get_stat, [handle]}
    end

    test "args of wrong types" do
      assert_error ArgumentError, "argument error", {:erlang, :dist_get_stat, [1]}
    end

    test "error frame carries args and error_info" do
      handle = make_ref()

      top_frame =
        try do
          :erlang.dist_get_stat(handle)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :dist_get_stat, [handle], @erts_info}
    end
  end

  describe "div/2" do
    test "divides positive integers" do
      assert :erlang.div(10, 3) === 3
    end

    test "divides negative dividend by positive divisor" do
      assert :erlang.div(-10, 3) === -3
    end

    test "divides positive dividend by negative divisor" do
      assert :erlang.div(10, -3) === -3
    end

    test "divides negative integers" do
      assert :erlang.div(-10, -3) === 3
    end

    test "divides evenly" do
      assert :erlang.div(12, 4) === 3
    end

    test "divides a big integer into the safe range" do
      assert :erlang.div(18_014_398_509_481_984, 4) === 4_503_599_627_370_496
    end

    test "divides the max safe integer exactly" do
      assert :erlang.div(9_007_199_254_740_991, 2) === 4_503_599_627_370_495
    end

    test "truncates toward zero for positive result" do
      assert :erlang.div(7, 2) === 3
    end

    test "truncates toward zero for negative result" do
      assert :erlang.div(-7, 2) === -3
    end

    test "divides by 1" do
      assert :erlang.div(42, 1) === 42
    end

    test "divides by -1" do
      assert :erlang.div(42, -1) === -42
    end

    test "divides 0 by non-zero" do
      assert :erlang.div(0, 5) === 0
    end

    test "divides an integer above JS Number.MAX_SAFE_INTEGER" do
      # Number.MAX_SAFE_INTEGER == 9_007_199_254_740_991
      assert :erlang.div(9_007_199_254_740_993, 3) === 3_002_399_751_580_331
    end

    test "truncates toward zero for a negative integer above JS Number.MAX_SAFE_INTEGER" do
      # Number.MAX_SAFE_INTEGER == 9_007_199_254_740_991
      assert :erlang.div(-1_208_925_819_614_629_174_706_176, 3) ===
               -402_975_273_204_876_391_568_725
    end

    test "divides by a divisor above JS Number.MAX_SAFE_INTEGER" do
      # Number.MAX_SAFE_INTEGER == 9_007_199_254_740_991
      assert :erlang.div(1_208_925_819_614_629_174_706_176, 1_152_921_504_606_846_977) ===
               1_048_575
    end

    test "returns 0 when an integer above JS Number.MAX_SAFE_INTEGER is divided by a larger one" do
      # Number.MAX_SAFE_INTEGER == 9_007_199_254_740_991
      assert :erlang.div(9_007_199_254_740_995, 9_007_199_254_740_996) === 0
    end

    test "divides integers above the float range" do
      dividend = Integer.pow(2, 2000)
      divisor = Integer.pow(2, 1990)

      assert :erlang.div(dividend, divisor) === 1024
    end

    test "raises ArithmeticError when dividing by zero" do
      assert_error ArithmeticError, "bad argument in arithmetic expression: div(5, 0)", fn ->
        assert :erlang.div(5, 0)
      end
    end

    test "raises ArithmeticError if the first argument is a float" do
      assert_error ArithmeticError, "bad argument in arithmetic expression: div(5.5, 2)", fn ->
        assert 5.5
               |> wrap_term()
               |> :erlang.div(2)
      end
    end

    test "raises ArithmeticError if the second argument is a float" do
      assert_error ArithmeticError, "bad argument in arithmetic expression: div(5, 2.5)", fn ->
        assert :erlang.div(5, wrap_term(2.5))
      end
    end

    test "raises ArithmeticError if the first argument is not a number" do
      assert_error ArithmeticError, "bad argument in arithmetic expression: div(:abc, 2)", fn ->
        assert :abc
               |> wrap_term()
               |> :erlang.div(2)
      end
    end

    test "raises ArithmeticError if the second argument is not a number" do
      assert_error ArithmeticError, "bad argument in arithmetic expression: div(5, :abc)", fn ->
        assert :erlang.div(5, wrap_term(:abc))
      end
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(0)

      top_frame =
        try do
          :erlang.div(5, arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :div, [5, 0], @erts_info}
    end
  end

  describe "element/2" do
    test "returns the element at the one-based index in the tuple" do
      assert :erlang.element(2, {5, 6, 7}) == 6
    end

    test "raises ArgumentError if the first argument is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an integer"),
                   {:erlang, :element, [:abc, {5, 6, 7}]}
    end

    test "raises ArgumentError if the second argument is not a tuple" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a tuple"),
                   {:erlang, :element, [1, :abc]}
    end

    test "raises ArgumentError if the given index is greater than the number of elements in the tuple" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "out of range"),
                   {:erlang, :element, [10, {5, 6, 7}]}
    end

    test "raises ArgumentError if the given index is smaller than 1" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "out of range"),
                   {:erlang, :element, [0, {5, 6, 7}]}
    end

    test "error frame carries args and error_info" do
      index = wrap_term(:a)
      tuple = wrap_term(:b)

      top_frame =
        try do
          :erlang.element(index, tuple)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :element, [:a, :b], @erts_info}
    end
  end

  describe "erase/0" do
    test "returns an empty list for an empty dictionary" do
      result =
        run_in_new_process(fn ->
          :erlang.erase()
        end)

      assert result === []
    end

    test "returns the key-value pairs and empties the dictionary" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:b, 2)
          :erlang.put(:a, 1)

          {Enum.sort(:erlang.erase()), :erlang.get()}
        end)

      assert result === {[a: 1, b: 2], []}
    end

    test "leaves the dictionary usable" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, 1)
          :erlang.erase()
          :erlang.put(:b, 2)
          :erlang.get()
        end)

      assert result === [b: 2]
    end

    test "leaves the dictionary of another process as it was" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, 1)

          {run_in_new_process(fn -> :erlang.erase() end), :erlang.get()}
        end)

      assert result === {[], [a: 1]}
    end
  end

  describe "erase/1" do
    test "returns :undefined for a missing key, leaving the others" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, 1)

          {:erlang.erase(:b), :erlang.get(:a)}
        end)

      assert result === {:undefined, 1}
    end

    test "removes the key and returns its value" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, 1)
          :erlang.put(:b, 2)

          {:erlang.erase(:a), :erlang.get(:a), :erlang.get(:b)}
        end)

      assert result === {1, :undefined, 2}
    end

    test "returns a stored nil" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, nil)

          {:erlang.erase(:a), :erlang.get(:a)}
        end)

      assert result === {nil, :undefined}
    end

    test "returns a stored :undefined" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, :undefined)

          {:erlang.erase(:a), :erlang.get(:a)}
        end)

      assert result === {:undefined, :undefined}
    end

    test "returns the last value of an overwritten key" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, 1)
          :erlang.put(:a, 2)

          {:erlang.erase(:a), :erlang.get(:a)}
        end)

      assert result === {2, :undefined}
    end

    test "treats 1 and 1.0 as different keys" do
      result =
        run_in_new_process(fn ->
          :erlang.put(1, :a)

          {:erlang.erase(1.0), :erlang.erase(1)}
        end)

      assert result === {:undefined, :a}
    end

    test "removes a compound key" do
      result =
        run_in_new_process(fn ->
          :erlang.put({:a, [1, 2.0]}, 3)

          {:erlang.erase({:a, [1, 2.0]}), :erlang.get({:a, [1, 2.0]})}
        end)

      assert result === {3, :undefined}
    end

    test "leaves the key in the dictionary of another process" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, 1)

          {run_in_new_process(fn -> :erlang.erase(:a) end), :erlang.get(:a)}
        end)

      assert result === {:undefined, 1}
    end
  end

  describe "error/1" do
    test "raises the given reason" do
      reason = %RuntimeError{message: "my message"}

      result =
        reason
        |> :erlang.error()
        |> catch_error()

      assert result == reason
    end

    test "normalizes a bare reason into an exception struct" do
      result =
        try do
          :erlang.error(:badarg)
        rescue
          error -> error
        end

      assert result == %ArgumentError{}
    end

    test "keeps the caller's arity on the raising frame" do
      caller = fn -> :erlang.error(:my_reason) end

      top_frame =
        try do
          caller.()
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert {module, _function, 0, [file: _file, line: _line]} = top_frame
      assert module == __MODULE__
    end
  end

  describe "error/2" do
    test "raises the given reason" do
      reason = %RuntimeError{message: "my message"}

      result =
        reason
        |> :erlang.error([1, 2])
        |> catch_error()

      assert result == reason
    end

    test "replaces the caller's arity with the given args on the raising frame" do
      caller = fn -> :erlang.error(:my_reason, [1, 2]) end

      top_frame =
        try do
          caller.()
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert {module, _function, [1, 2], [file: _file, line: _line]} = top_frame
      assert module == __MODULE__
    end
  end

  describe "error/3" do
    test "raises the given reason" do
      reason = %RuntimeError{message: "my message"}

      result =
        reason
        |> :erlang.error([1, 2], [])
        |> catch_error()

      assert result == reason
    end

    test "copies the caller frame into the raising frame" do
      caller = fn -> :erlang.error(:my_reason, :none, []) end

      top_frame =
        try do
          caller.()
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert {module, _function, 0, [file: _file, line: _line]} = top_frame
      assert module == __MODULE__
    end

    test "replaces the caller's arity with args given as a proper list" do
      caller = fn -> :erlang.error(:my_reason, [1, 2], []) end

      top_frame =
        try do
          caller.()
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert {_module, _function, [1, 2], [file: _file, line: _line]} = top_frame
    end

    test "replaces the caller's arity with args given as an improper list" do
      caller = fn -> :erlang.error(:my_reason, wrap_term([1 | 2]), []) end

      top_frame =
        try do
          caller.()
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert {_module, _function, [1 | 2], [file: _file, line: _line]} = top_frame
    end

    test "keeps the caller's arity when args is not a list" do
      caller = fn -> :erlang.error(:my_reason, wrap_term(:my_args), []) end

      top_frame =
        try do
          caller.()
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert {_module, _function, 0, [file: _file, line: _line]} = top_frame
    end

    test "attaches error_info from options to the raising frame" do
      caller = fn ->
        :erlang.error(:my_reason, :none, error_info: %{module: :my_format_module})
      end

      top_frame =
        try do
          caller.()
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert {_module, _function, 0, [file: _file, line: _line, error_info: error_info]} =
               top_frame

      assert error_info == %{module: :my_format_module}
    end

    test "uses the last error_info when several are given" do
      caller = fn ->
        :erlang.error(
          :my_reason,
          :none,
          wrap_term([{:error_info, %{a: 1}}, {:error_info, %{b: 1}}])
        )
      end

      top_frame =
        try do
          caller.()
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert {_module, _function, 0, [file: _file, line: _line, error_info: error_info]} =
               top_frame

      assert error_info == %{b: 1}
    end

    test "ignores options other than error_info" do
      caller = fn -> :erlang.error(:my_reason, :none, wrap_term([:my_option])) end

      top_frame =
        try do
          caller.()
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert {_module, _function, 0, [file: _file, line: _line]} = top_frame
    end

    test "ignores tuples other than error_info" do
      caller = fn -> :erlang.error(:my_reason, :none, wrap_term([{:bad, :tuple}])) end

      top_frame =
        try do
          caller.()
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert {_module, _function, 0, [file: _file, line: _line]} = top_frame
    end

    test "ignores error_info that is not a map" do
      caller = fn -> :erlang.error(:my_reason, :none, wrap_term([{:error_info, :not_map}])) end

      top_frame =
        try do
          caller.()
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert {_module, _function, 0, [file: _file, line: _line]} = top_frame
    end

    test "ignores error_info given before an invalid option" do
      caller = fn ->
        :erlang.error(:my_reason, :none, wrap_term([{:error_info, %{a: 1}}, :bad]))
      end

      top_frame =
        try do
          caller.()
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert {_module, _function, 0, [file: _file, line: _line]} = top_frame
    end

    test "ignores error_info given after an invalid option" do
      caller = fn ->
        :erlang.error(:my_reason, :none, wrap_term([:bad, {:error_info, %{a: 1}}]))
      end

      top_frame =
        try do
          caller.()
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert {_module, _function, 0, [file: _file, line: _line]} = top_frame
    end

    test "ignores error_info given before error_info that is not a map" do
      caller = fn ->
        :erlang.error(
          :my_reason,
          :none,
          wrap_term([{:error_info, %{a: 1}}, {:error_info, :not_map}])
        )
      end

      top_frame =
        try do
          caller.()
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert {_module, _function, 0, [file: _file, line: _line]} = top_frame
    end

    test "ignores error_info given after error_info that is not a map" do
      caller = fn ->
        :erlang.error(
          :my_reason,
          :none,
          wrap_term([{:error_info, :not_map}, {:error_info, %{a: 1}}])
        )
      end

      top_frame =
        try do
          caller.()
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert {_module, _function, 0, [file: _file, line: _line]} = top_frame
    end

    test "ignores error_info in an improper list" do
      caller = fn ->
        :erlang.error(:my_reason, :none, wrap_term([{:error_info, %{a: 1}} | :x]))
      end

      top_frame =
        try do
          caller.()
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert {_module, _function, 0, [file: _file, line: _line]} = top_frame
    end

    test "ignores options that are not a list" do
      caller = fn -> :erlang.error(:my_reason, :none, wrap_term(:my_options)) end

      top_frame =
        try do
          caller.()
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert {_module, _function, 0, [file: _file, line: _line]} = top_frame
    end

    test "excludes :erlang.error dispatch frames from the trace" do
      caller = fn -> :erlang.error(:my_reason, :none, []) end

      stacktrace =
        try do
          caller.()
        rescue
          _error -> __STACKTRACE__
        end

      refute Enum.any?(stacktrace, fn frame ->
               match?({:erlang, :error, _arity_or_args, _location}, frame)
             end)
    end

    test "keeps the frames below the caller in the trace" do
      caller = fn -> :erlang.error(:my_reason, :none, []) end

      # The inner call must not be in tail position - the BEAM drops
      # tail-calling frames from the trace.
      outer_caller = fn ->
        caller.()
        :ok
      end

      stacktrace =
        try do
          outer_caller.()
        rescue
          _error -> __STACKTRACE__
        end

      assert [
               {module_1, function_1, _arity_or_args_1, _location_1},
               {module_2, function_2, _arity_or_args_2, _location_2} | _rest
             ] =
               stacktrace

      assert module_1 == __MODULE__
      assert module_2 == __MODULE__
      assert function_1 != function_2
    end

    test "derives the message from error_info at normalize time" do
      expected_message = """
      errors were found at the given arguments:

        * 2nd argument: not a map
      """

      result =
        try do
          :erlang.error(:badarg, [:a, :b], error_info: %{module: Module3})
        rescue
          error -> error
        end

      assert result == %ArgumentError{message: expected_message}
    end

    test "keeps the reason and the args when args is an improper list and error_info is given" do
      caller = fn -> :erlang.error(:my_reason, wrap_term([1 | 2]), error_info: %{}) end

      {reason, top_frame} =
        try do
          caller.()
        catch
          :error, reason -> {reason, hd(wrap_term(__STACKTRACE__))}
        end

      assert reason == :my_reason

      assert {_module, _function, [1 | 2], [file: _file, line: _line, error_info: %{}]} =
               top_frame
    end
  end

  describe "exit/1" do
    test "exits with the given reason" do
      reason = :my_reason

      result =
        reason
        |> :erlang.exit()
        |> catch_exit()

      assert result == reason
    end
  end

  describe "exit/2" do
    # Spawns a process that sets trap_exit, tells the caller it's ready, then sends the caller each
    # message it gets.
    defp spawn_waiting(trap_exit) do
      test_pid = self()

      pid =
        spawn(fn ->
          Process.flag(:trap_exit, trap_exit)
          send(test_pid, :ready)
          forward_messages(test_pid)
        end)

      on_exit(fn -> Process.exit(pid, :kill) end)

      assert_receive :ready
      pid
    end

    defp forward_messages(dest) do
      receive do
        message -> send(dest, {:forwarded, message})
      end

      forward_messages(dest)
    end

    # Runs fun in a new process and gives the reason it ended with, and whether fun returned.
    defp run_in_process(fun) do
      test_pid = self()

      {pid, monitor} =
        spawn_monitor(fn ->
          fun.(self())
          send(test_pid, :reached)
          # A signal can reach the process after the call returns, so it waits for it.
          receive do
          after
            100 -> :ok
          end
        end)

      assert_receive {:DOWN, ^monitor, :process, ^pid, reason}

      reached =
        receive do
          :reached -> true
        after
          0 -> false
        end

      {reason, reached}
    end

    test "ends a process that doesn't trap exits with the reason" do
      pid = spawn_waiting(false)
      monitor = Process.monitor(pid)

      assert :erlang.exit(pid, :my_reason) === true
      assert_receive {:DOWN, ^monitor, :process, ^pid, :my_reason}
    end

    test "does nothing to a process that doesn't trap exits for normal" do
      pid = spawn_waiting(false)

      assert :erlang.exit(pid, :normal) === true
      send(pid, :alive)
      assert_receive {:forwarded, :alive}
    end

    test "gives a process that traps exits an EXIT message from the caller" do
      pid = spawn_waiting(true)
      test_pid = self()

      assert :erlang.exit(pid, :my_reason) === true
      assert :erlang.exit(pid, :normal) === true

      assert_receive {:forwarded, {:EXIT, ^test_pid, :my_reason}}
      assert_receive {:forwarded, {:EXIT, ^test_pid, :normal}}
    end

    test "ends a process with killed for kill, also when it traps exits" do
      pid = spawn_waiting(false)
      trapping = spawn_waiting(true)
      monitor = Process.monitor(pid)
      trapping_monitor = Process.monitor(trapping)

      assert :erlang.exit(pid, :kill) === true
      assert :erlang.exit(trapping, :kill) === true

      assert_receive {:DOWN, ^monitor, :process, ^pid, :killed}
      assert_receive {:DOWN, ^trapping_monitor, :process, ^trapping, :killed}
    end

    test "ends a process that waits in a receive with a timeout, with nothing of it left" do
      pid =
        spawn(fn ->
          receive do
          after
            60_000 -> :ok
          end
        end)

      monitor = Process.monitor(pid)

      assert :erlang.exit(pid, :my_reason) === true
      assert_receive {:DOWN, ^monitor, :process, ^pid, :my_reason}
    end

    test "ends the processes linked to the one it ends" do
      linked = spawn_waiting(false)
      test_pid = self()

      pid =
        spawn(fn ->
          Process.link(linked)
          send(test_pid, :linked)
          Process.sleep(:infinity)
        end)

      assert_receive :linked
      linked_monitor = Process.monitor(linked)

      assert :erlang.exit(pid, :kill) === true
      assert_receive {:DOWN, ^linked_monitor, :process, ^linked, :killed}
    end

    test "ends the caller when it kills a process the caller is linked to" do
      child = spawn_waiting(false)

      {reason, _reached} =
        run_in_process(fn _self ->
          Process.link(child)
          monitor = Process.monitor(child)
          :erlang.exit(child, :kill)

          # The signal of the link comes before the DOWN message.
          receive do
            {:DOWN, ^monitor, :process, ^child, :killed} -> :ok
          end
        end)

      assert reason == :killed
    end

    test "ends the caller that sends itself a reason" do
      assert run_in_process(&:erlang.exit(&1, :my_reason)) == {:my_reason, false}
    end

    test "ends the caller that sends itself normal when it doesn't trap exits" do
      assert run_in_process(&:erlang.exit(&1, :normal)) == {:normal, false}
    end

    test "ends the caller that sends itself kill with killed, also when it traps exits" do
      result =
        run_in_process(fn self ->
          Process.flag(:trap_exit, true)
          :erlang.exit(self, :kill)
        end)

      assert result == {:killed, false}
    end

    test "gives the caller that traps exits an EXIT message for what it sends itself" do
      test_pid = self()

      {reason, reached} =
        run_in_process(fn self ->
          Process.flag(:trap_exit, true)
          assert :erlang.exit(self, :normal) === true
          assert :erlang.exit(self, :my_reason) === true
          send(test_pid, {:messages, Process.info(self, :messages)})
        end)

      assert {reason, reached} == {:normal, true}

      assert_receive {:messages, {:messages, messages}}
      assert [{:EXIT, pid, :normal}, {:EXIT, pid, :my_reason}] = messages
      assert is_pid(pid)
    end

    # Spawns a process that sets trap_exit, makes an alias with the options, and then sends the
    # caller each message it gets. Gives the process, a monitor on it and the alias.
    defp spawn_with_alias(trap_exit, opts \\ []) do
      test_pid = self()

      {pid, monitor} =
        spawn_monitor(fn ->
          Process.flag(:trap_exit, trap_exit)
          send(test_pid, {:alias, :erlang.alias(opts)})
          forward_messages(test_pid)
        end)

      on_exit(fn -> Process.exit(pid, :kill) end)

      assert_receive {:alias, ref}
      {pid, monitor, ref}
    end

    test "to an alias, ends a process that doesn't trap exits with the reason, and with killed for kill" do
      {pid1, monitor1, ref1} = spawn_with_alias(false)
      {pid2, monitor2, ref2} = spawn_with_alias(false)

      assert :erlang.exit(ref1, :my_reason) === true
      assert :erlang.exit(ref2, :kill) === true

      assert_receive {:DOWN, ^monitor1, :process, ^pid1, :my_reason}
      assert_receive {:DOWN, ^monitor2, :process, ^pid2, :killed}
    end

    test "to an alias, does nothing to a process that doesn't trap exits for normal" do
      {pid, _monitor, ref} = spawn_with_alias(false)

      assert :erlang.exit(ref, :normal) === true
      send(pid, :alive)
      assert_receive {:forwarded, :alive}
    end

    test "to an alias, gives a process that traps exits an EXIT message from the caller, but for kill" do
      {pid, monitor, ref} = spawn_with_alias(true)
      test_pid = self()

      assert :erlang.exit(ref, :my_reason) === true
      assert :erlang.exit(ref, :normal) === true

      assert_receive {:forwarded, {:EXIT, ^test_pid, :my_reason}}
      assert_receive {:forwarded, {:EXIT, ^test_pid, :normal}}

      assert :erlang.exit(ref, :kill) === true
      assert_receive {:DOWN, ^monitor, :process, ^pid, :killed}
    end

    test "to an alias, ends the caller that sends its own alias a reason or kill" do
      for {sent, expected} <- [my_reason: :my_reason, kill: :killed] do
        {reason, _reached} =
          run_in_process(fn _self ->
            ref = :erlang.alias([])
            :erlang.exit(ref, sent)
          end)

        assert reason == expected
      end
    end

    test "to an alias, does nothing to the caller that sends its own alias normal when it doesn't trap exits" do
      result =
        run_in_process(fn _self ->
          ref = :erlang.alias([])
          assert :erlang.exit(ref, :normal) === true
        end)

      assert result == {:normal, true}
    end

    test "to an alias, gives the caller that traps exits an EXIT message for what it sends its own alias" do
      test_pid = self()

      {_reason, reached} =
        run_in_process(fn self ->
          Process.flag(:trap_exit, true)
          ref = :erlang.alias([])
          :erlang.exit(ref, :normal)
          :erlang.exit(ref, :my_reason)

          assert_receive {:EXIT, ^self, :normal}
          assert_receive {:EXIT, ^self, :my_reason}
          send(test_pid, :received)
        end)

      assert reached
      assert_receive :received
    end

    test "to an alias, leaves a reply alias, which still takes one message" do
      {_pid, _monitor, ref} = spawn_with_alias(true, [:reply])
      test_pid = self()

      assert :erlang.exit(ref, :my_reason) === true
      send(ref, :a)
      send(ref, :b)

      assert_receive {:forwarded, {:EXIT, ^test_pid, :my_reason}}
      assert_receive {:forwarded, :a}
      refute_receive {:forwarded, :b}
    end

    test "to an alias, does nothing for an alias that was taken away" do
      ref = :erlang.alias([])
      :erlang.unalias(ref)

      assert :erlang.exit(ref, :kill) === true
    end

    test "does nothing for a process that has ended, a PID or a port of the client's node from another creation, a process of another node, a port or a reference that is no alias" do
      {pid, monitor} = spawn_monitor(fn -> :ok end)
      assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}

      dests = [
        pid,
        remote_pid(node(), 7),
        other_creation_port(),
        remote_pid(),
        closed_port(),
        make_ref()
      ]

      for dest <- dests do
        assert :erlang.exit(dest, :kill) === true
      end

      assert Process.info(self(), :messages) == {:messages, []}
    end

    test "raises ArgumentError if the destination is not a pid, a port or a reference" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid destination"),
                   {:erlang, :exit, [:a, :my_reason]}
    end

    test "raises ArgumentError if the destination is a port of another node" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid destination"),
                   {:erlang, :exit, [remote_port(), :my_reason]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:a)

      top_frame =
        try do
          :erlang.exit(arg, :my_reason)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :exit, [:a, :my_reason], @erts_info}
    end
  end

  # Sends the exit signal with each reason to the PID and to an alias of a process, or of the caller
  # itself, trapping exits and not, and checks what the process gets or ends with. The function is
  # exit/3 or exit_signal/2,3, called with the given args after the reason. A normal reason a process
  # sends to its own PID ends it when ended_by_own_normal? is true.
  defp assert_exit_signals(function, extra_args, ended_by_own_normal?) do
    for own? <- [true, false],
        alias? <- [true, false],
        trap_exit <- [true, false],
        reason <- [:normal, :kill, :my_reason] do
      expected =
        cond do
          reason == :kill -> :killed
          trap_exit -> {:shutdown, {:message, reason}}
          reason != :normal -> reason
          own? and not alias? and ended_by_own_normal? -> :normal
          true -> {:shutdown, :no_message}
        end

      result = exit_signal_result(function, extra_args, own?, alias?, trap_exit, reason)

      assert {{own?, alias?, trap_exit, reason}, result} ==
               {{own?, alias?, trap_exit, reason}, expected}
    end
  end

  # Gives the reason the process ends with. One that lives on after the signal ends with a shutdown
  # reason that has the EXIT message it got, once it's told to go on.
  defp exit_signal_result(function, extra_args, own?, alias?, trap_exit, reason) do
    test_pid = self()

    {pid, monitor} =
      spawn_monitor(fn ->
        Process.flag(:trap_exit, trap_exit)
        dest = if alias?, do: :erlang.alias([]), else: self()
        sender = if own?, do: self(), else: test_pid

        if own?, do: true = apply(:erlang, function, [dest, reason | extra_args])

        send(test_pid, {:dest, self(), dest})

        receive do
          {:go_on, ^test_pid} -> :ok
        end

        receive do
          {:EXIT, ^sender, exit_reason} -> exit({:shutdown, {:message, exit_reason}})
        after
          0 -> exit({:shutdown, :no_message})
        end
      end)

    # The process of an own signal can end before it sends its destination.
    receive do
      {:dest, ^pid, dest} ->
        if not own? do
          assert apply(:erlang, function, [dest, reason | extra_args]) === true
        end

        # Signals from one process to another come in order, so the exit signal is there first.
        send(pid, {:go_on, test_pid})
        assert_receive {:DOWN, ^monitor, :process, ^pid, down_reason}, 5_000
        down_reason

      {:DOWN, ^monitor, :process, ^pid, down_reason} ->
        down_reason
    after
      5_000 -> flunk("the process neither ended nor went on")
    end
  end

  # Sends exit signals with exit/3 or exit_signal/3 to the calling process, which traps exits and has an
  # ordinary message, and checks that the EXIT message goes ahead of that one only when both the alias
  # and the signal have the priority option.
  defp assert_priority_exits(function) do
    Process.flag(:trap_exit, true)
    message = {:EXIT, self(), :my_reason}

    for {dest, options, ahead?} <- [
          {:erlang.alias([:priority]), [:priority], true},
          {:erlang.alias([:priority]), [], false},
          {:erlang.alias([]), [:priority], false},
          {self(), [:priority], false}
        ] do
      send(self(), :ordinary)
      assert apply(:erlang, function, [dest, :my_reason, options]) === true

      assert_priority_order(message, :ordinary, ahead?)
    end
  end

  # Checks which of the two messages in the mailbox is first, and takes them both out.
  defp assert_priority_order(message, ordinary, ahead?) do
    expected = if ahead?, do: [message, ordinary], else: [ordinary, message]

    assert Process.info(self(), :messages) == {:messages, expected}
    assert_received ^message
    assert_received ^ordinary
  end

  # Like assert_priority_order/3 for a DOWN message and :ordinary, but waits for the DOWN first.
  defp assert_down_order(down, ahead?) do
    wait_for_message_count(2)
    assert_priority_order(down, :ordinary, ahead?)
  end

  defp assert_exit_signal_goes_nowhere(function, extra_args) do
    {pid, monitor} = spawn_monitor(fn -> :ok end)
    assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}

    dests = [
      pid,
      remote_pid(node(), 7),
      remote_pid(),
      closed_port(),
      other_creation_port(),
      make_ref(),
      remote_ref()
    ]

    for dest <- dests do
      assert apply(:erlang, function, [dest, :kill | extra_args]) === true
    end

    assert Process.info(self(), :messages) == {:messages, []}
  end

  defp exit_error_frame(function, args) do
    apply(:erlang, function, args)
  rescue
    _error -> hd(wrap_term(__STACKTRACE__))
  end

  describe "exit/3" do
    @valid_options [[], [:priority], [:priority, :priority]]

    test "sends each reason to the caller and to another process, by PID and alias, with each option" do
      for options <- @valid_options do
        assert_exit_signals(:exit, [options], true)
      end
    end

    # The BEAM logs an error for each signal to a PID, reference or port of another creation.
    @tag :capture_log
    test "does nothing for a destination that is gone or of another node, with each option" do
      for options <- @valid_options do
        assert_exit_signal_goes_nowhere(:exit, [options])
      end
    end

    test "priority puts the message ahead only through a priority alias" do
      assert_priority_exits(:exit)
    end

    test "raises ArgumentError if the destination is invalid" do
      for dest <- [:a, remote_port()], options <- @valid_options do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid destination"),
                     {:erlang, :exit, [dest, :my_reason, options]}
      end
    end

    test "raises ArgumentError if an option is invalid, and sends nothing" do
      for option <- [:a, 1, {:priority, true}] do
        assert_error ArgumentError,
                     build_argument_error_msg(3, "invalid option in list"),
                     {:erlang, :exit, [self(), :kill, [:priority, option]]}
      end
    end

    test "raises ArgumentError if the options are not a proper list" do
      for {options, text} <- [
            {:priority, "not a list"},
            {[:priority | :priority], "not a proper list"}
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(3, text),
                     {:erlang, :exit, [self(), :kill, options]}
      end
    end

    test "checks the options before the destination" do
      args = [:a, :my_reason, [:a]]

      assert exit_error_frame(:exit, args) ==
               {:erlang, :exit, args, [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
    end

    test "error frame carries the options for an invalid destination" do
      args = [:a, :my_reason, []]

      assert exit_error_frame(:exit, args) == {:erlang, :exit, args, @erts_info}
    end
  end

  describe "exit_signal/2" do
    test "sends each reason to the caller and to another process, by PID and alias" do
      assert_exit_signals(:exit_signal, [], false)
    end

    # The BEAM logs an error for each signal to a PID, reference or port of another creation.
    @tag :capture_log
    test "does nothing for a destination that is gone or of another node" do
      assert_exit_signal_goes_nowhere(:exit_signal, [])
    end

    test "raises ArgumentError if the destination is invalid" do
      for dest <- [:a, remote_port()] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid destination"),
                     {:erlang, :exit_signal, [dest, :my_reason]}
      end
    end

    test "error frame carries args and error_info" do
      args = [:a, :my_reason]

      assert exit_error_frame(:exit_signal, args) == {:erlang, :exit_signal, args, @erts_info}
    end
  end

  # exit_signal/3 is new in OTP 29.
  if String.to_integer(System.otp_release()) >= 29 do
    describe "exit_signal/3" do
      @valid_options [[], [:priority], [:priority, :priority]]

      test "sends each reason to the caller and to another process, by PID and alias, with each option" do
        for options <- @valid_options do
          assert_exit_signals(:exit_signal, [options], false)
        end
      end

      # The BEAM logs an error for each signal to a PID, reference or port of another creation.
      @tag :capture_log
      test "does nothing for a destination that is gone or of another node, with each option" do
        for options <- @valid_options do
          assert_exit_signal_goes_nowhere(:exit_signal, [options])
        end
      end

      test "priority puts the message ahead only through a priority alias" do
        assert_priority_exits(:exit_signal)
      end

      test "raises ArgumentError if the destination is invalid" do
        for dest <- [:a, remote_port()], options <- @valid_options do
          assert_error ArgumentError,
                       build_argument_error_msg(1, "invalid destination"),
                       {:erlang, :exit_signal, [dest, :my_reason, options]}
        end
      end

      test "raises ArgumentError if an option is invalid, and sends nothing" do
        for option <- [:a, 1, {:priority, true}] do
          assert_error ArgumentError,
                       build_argument_error_msg(3, "invalid option in list"),
                       {:erlang, :exit_signal, [self(), :kill, [:priority, option]]}
        end
      end

      test "raises ArgumentError if the options are not a proper list" do
        for {options, text} <- [
              {:priority, "not a list"},
              {[:priority | :priority], "not a proper list"}
            ] do
          assert_error ArgumentError,
                       build_argument_error_msg(3, text),
                       {:erlang, :exit_signal, [self(), :kill, options]}
        end
      end

      test "checks the options before the destination" do
        args = [:a, :my_reason, [:a]]

        assert exit_error_frame(:exit_signal, args) ==
                 {:erlang, :exit_signal, args,
                  [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
      end

      test "error frame carries the options for an invalid destination" do
        args = [:a, :my_reason, []]

        assert exit_error_frame(:exit_signal, args) == {:erlang, :exit_signal, args, @erts_info}
      end
    end
  end

  describe "external_size/1" do
    test "small term" do
      assert :erlang.external_size(1) == 3
    end

    test "nested term" do
      assert :erlang.external_size({1.5, String.duplicate("a", 200)}) == 217
    end
  end

  describe "external_size/2" do
    setup do
      [term: {1.5, String.duplicate("a", 200)}]
    end

    test "no options", %{term: term} do
      assert :erlang.external_size(term, []) == 217
    end

    test "compressed doesn't change the size", %{term: term} do
      assert :erlang.external_size(term, [:compressed]) == 217
      assert :erlang.external_size(term, compressed: 9) == 217
    end

    test "compressed with minor_version 0", %{term: term} do
      assert :erlang.external_size(term, [:compressed, {:minor_version, 0}]) == 240
    end

    test "deterministic", %{term: term} do
      assert :erlang.external_size(term, [:deterministic]) == 217
    end

    test "local", %{term: term} do
      assert :erlang.external_size(term, [:local]) == 222
    end
  end

  describe "external_size/2, error handling" do
    for {title, opts} <- [
          {"unknown atom", [:bad]},
          {"deterministic with local", [:deterministic, :local]},
          {"minor version above 2", [minor_version: 3]},
          {"compression level above 9", [compressed: 10]},
          {"compression level below 0", [compressed: -1]},
          {"a tuple of another size", [{:minor_version, 1, 2}]}
        ] do
      @opts opts

      test "raises ArgumentError on #{title}" do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "invalid option in list"),
                     {:erlang, :external_size, [1, @opts]}
      end
    end

    test "raises ArgumentError if the options are not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a list"),
                   {:erlang, :external_size, [1, :compressed]}
    end

    test "raises ArgumentError if the options are an improper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a proper list"),
                   {:erlang, :external_size, [1, [:compressed | :local]]}
    end

    test "error frame carries args and error_info" do
      opts = wrap_term([:bad])

      top_frame =
        try do
          :erlang.external_size(1, opts)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :external_size, [1, [:bad]], @erts_info}
    end
  end

  describe "float/1" do
    test "converts integer to float" do
      assert :erlang.float(1) == 1.0
    end

    test "is idempotent for float" do
      assert :erlang.float(1.0) == 1.0
    end

    test "converts an integer of 2^64 or more the way the BEAM does" do
      n = Integer.pow(2, 120) + Integer.pow(2, 67) + 1

      assert :erlang.float(n) === 1.329_227_995_784_916_2e36
    end

    test "converts an integer of 2^64 or more the way the BEAM does (negative integer)" do
      n = Integer.pow(2, 120) + Integer.pow(2, 67) + 1

      assert :erlang.float(-n) === -1.329_227_995_784_916_2e36
    end

    test "raises ArgumentError if the argument is not a number" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:erlang, :float, [:abc]}
    end

    test "raises ArgumentError if a positive integer is too big for a float" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:erlang, :float, [Integer.pow(2, 1100)]}
    end

    test "raises ArgumentError if a negative integer is too big for a float" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:erlang, :float, [-Integer.pow(2, 1100)]}
    end

    test "raises ArgumentError if the integer rounds up past the max float" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:erlang, :float, [Integer.pow(2, 1024) - Integer.pow(2, 970)]}
    end

    # Boundary check, passes without the overflow fix.
    test "returns the max float if the integer rounds down to it" do
      integer = Integer.pow(2, 1024) - Integer.pow(2, 970) - 1

      assert :erlang.float(integer) == 1.797_693_134_862_315_7e308
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.float(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :float, [:abc], @erts_info}
    end
  end

  describe "float_to_binary/1" do
    test "formats a float with 20 decimal digits in scientific notation" do
      assert :erlang.float_to_binary(0.1) == "1.00000000000000005551e-01"
    end

    test "negative zero" do
      assert :erlang.float_to_binary(-0.0) == "-0.00000000000000000000e+00"
    end

    test "rounds a tie down to an even digit" do
      assert :erlang.float_to_binary(30_362_806_462_743.55) == "3.03628064627435507812e+13"
    end

    test "raises ArgumentError if the argument is not a float" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a float"),
                   {:erlang, :float_to_binary, [:abc]}
    end

    test "raises ArgumentError if the argument is an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a float"),
                   {:erlang, :float_to_binary, [1]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.float_to_binary(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :float_to_binary, [1], @erts_info}
    end
  end

  describe "float_to_binary/2" do
    @input_above_10 1000 / 3
    @input_between_1_and_10 10 / 3
    @input_below_1 1 / 30

    # default format is equaivalent to [{:scientific, 20}]

    test "default format, input > 10, padding not needed" do
      assert :erlang.float_to_binary(@input_above_10, []) == "3.33333333333333314386e+02"
    end

    test "default format, input > 10, padding needed" do
      assert :erlang.float_to_binary(128.0, []) == "1.28000000000000000000e+02"
    end

    test "default format, input between 1 and 10, padding not needed" do
      assert :erlang.float_to_binary(@input_between_1_and_10, []) == "3.33333333333333348136e+00"
    end

    test "default format, input between 1 and 10, padding needed" do
      assert :erlang.float_to_binary(2.0, []) == "2.00000000000000000000e+00"
    end

    test "default format, input < 1, padding not needed" do
      assert :erlang.float_to_binary(@input_below_1, []) == "3.33333333333333328707e-02"
    end

    test "default format, input < 1, padding needed" do
      assert :erlang.float_to_binary(0.0625, []) == "6.25000000000000000000e-02"
    end

    test "default format, input is signed positive zero" do
      assert :erlang.float_to_binary(+0.0, []) == "0.00000000000000000000e+00"
    end

    test "default format, input is signed negative zero" do
      assert :erlang.float_to_binary(-0.0, []) == "-0.00000000000000000000e+00"
    end

    test "default format, input is unsigned zero" do
      assert :erlang.float_to_binary(0.0, []) == "0.00000000000000000000e+00"
    end

    test "default format, input is negative" do
      assert :erlang.float_to_binary(-@input_between_1_and_10, []) ==
               "-3.33333333333333348136e+00"
    end

    test "default format, tie rounds down to an even digit" do
      assert :erlang.float_to_binary(30_362_806_462_743.55, []) == "3.03628064627435507812e+13"
    end

    test "default format, smallest subnormal" do
      assert :erlang.float_to_binary(5.0e-324, []) == "4.94065645841246544177e-324"
    end

    test "default format, largest float" do
      assert :erlang.float_to_binary(1.797_693_134_862_315_7e308, []) ==
               "1.79769313486231570815e+308"
    end

    test ":decimals option, input > 10, padding not needed" do
      assert :erlang.float_to_binary(@input_above_10, [{:decimals, 4}]) == "333.3333"
    end

    test ":decimals option, input > 10, padding needed" do
      assert :erlang.float_to_binary(128.0, [{:decimals, 4}]) == "128.0000"
    end

    test ":decimals option, input between 1 and 10, padding not needed" do
      assert :erlang.float_to_binary(@input_between_1_and_10, [{:decimals, 4}]) == "3.3333"
    end

    test ":decimals option, input between 1 and 10, padding needed" do
      assert :erlang.float_to_binary(2.0, [{:decimals, 4}]) == "2.0000"
    end

    test ":decimals option, input < 1, padding not needed" do
      assert :erlang.float_to_binary(@input_below_1, [{:decimals, 4}]) == "0.0333"
    end

    test ":decimals option, input < 1, padding needed" do
      assert :erlang.float_to_binary(0.5, [{:decimals, 4}]) == "0.5000"
    end

    test ":decimals option, input is signed positive zero" do
      assert :erlang.float_to_binary(+0.0, [{:decimals, 4}]) == "0.0000"
    end

    test ":decimals option, input is signed negative zero" do
      assert :erlang.float_to_binary(-0.0, [{:decimals, 4}]) == "-0.0000"
    end

    test ":decimals option, input is unsigned zero" do
      assert :erlang.float_to_binary(0.0, [{:decimals, 4}]) == "0.0000"
    end

    test ":decimals option, input is negative" do
      assert :erlang.float_to_binary(-@input_between_1_and_10, [{:decimals, 4}]) == "-3.3333"
    end

    test ":decimals option, accepts option value 0 (the min allowed value)" do
      assert :erlang.float_to_binary(123.45, [{:decimals, 0}]) == "123"
    end

    test ":decimals option, accepts option value 253 (the max allowed value)" do
      result = :erlang.float_to_binary(@input_below_1, [{:decimals, 253}])

      expected =
        "0.033333333333333332870740406406184774823486804962158203125" <>
          String.duplicate("0", 196)

      assert result == expected
    end

    test ":decimals option, rounds a tie in the scaled fraction away from zero" do
      assert :erlang.float_to_binary(4.94475, [{:decimals, 4}]) == "4.9448"
    end

    test ":decimals option, rounds a tie in the scaled fraction away from zero, negative input" do
      assert :erlang.float_to_binary(-4.94475, [{:decimals, 4}]) == "-4.9448"
    end

    test ":decimals option, carries the rounded fraction into the whole part" do
      assert :erlang.float_to_binary(0.995, [{:decimals, 2}]) == "1.00"
    end

    test ":decimals option, keeps all digits of a fraction above 2^53" do
      assert :erlang.float_to_binary(1.981414794921875, [{:decimals, 17}]) ==
               "1.98141479492187504"
    end

    test ":decimals option, 18 decimals (the last option value with the fraction scaled as a float)" do
      assert :erlang.float_to_binary(1.1, [{:decimals, 18}]) == "1.100000000000000096"
    end

    test ":decimals option, 19 decimals (the first option value with exact digits), tie rounds to even" do
      assert :erlang.float_to_binary(9.5367431640625e-7, [{:decimals, 19}]) ==
               "0.0000009536743164062"
    end

    test ":decimals option, keeps exact digits past 100 decimals" do
      assert :erlang.float_to_binary(1.0e-30, [{:decimals, 130}]) ==
               "0.0000000000000000000000000000010000000000000000833364206075859853509313360268686545023645097835488625154102063086192231367022031918"
    end

    test ":decimals option, input > 2^53, zero option value" do
      assert :erlang.float_to_binary(1.0e22, [{:decimals, 0}]) == "10000000000000000000000"
    end

    test ":decimals option, input > 2^53, positive option value" do
      assert :erlang.float_to_binary(1.0e22, [{:decimals, 2}]) == "10000000000000000000000.00"
    end

    test ":decimals option, input < -2^53" do
      assert :erlang.float_to_binary(-1.0e22, [{:decimals, 2}]) == "-10000000000000000000000.00"
    end

    test ":decimals option, raises ArgumentError if option is not an integer" do
      expected_msg = build_argument_error_msg(2, "invalid option in list")

      assert_error ArgumentError, expected_msg, fn ->
        :erlang.float_to_binary(@input_above_10, [{:decimals, 1.23}])
      end
    end

    test ":decimals option, raises ArgumentError if option is less than zero" do
      expected_msg = build_argument_error_msg(2, "invalid option in list")

      assert_error ArgumentError, expected_msg, fn ->
        :erlang.float_to_binary(@input_above_10, [{:decimals, -1}])
      end
    end

    test ":decimals option, raises ArgumentError if option is greater than 253" do
      expected_msg = build_argument_error_msg(2, "invalid option in list")

      assert_error ArgumentError, expected_msg, fn ->
        :erlang.float_to_binary(@input_above_10, [{:decimals, 254}])
      end
    end

    test ":scientific option, positive option value, input > 10, padding not needed" do
      assert :erlang.float_to_binary(@input_above_10, [{:scientific, 4}]) == "3.3333e+02"
    end

    test ":scientific option, positive option value, input > 10, padding needed" do
      assert :erlang.float_to_binary(128.0, [{:scientific, 4}]) == "1.2800e+02"
    end

    test ":scientific option, positive option value, input between 1 and 10, padding not needed" do
      assert :erlang.float_to_binary(@input_between_1_and_10, [{:scientific, 4}]) == "3.3333e+00"
    end

    test ":scientific option, positive option value, input between 1 and 10, padding needed" do
      assert :erlang.float_to_binary(2.0, [{:scientific, 4}]) == "2.0000e+00"
    end

    test ":scientific option, positive option value, input < 1, padding not needed" do
      assert :erlang.float_to_binary(@input_below_1, [{:scientific, 4}]) == "3.3333e-02"
    end

    test ":scientific option, positive option value, input < 1, padding needed" do
      assert :erlang.float_to_binary(0.0625, [{:scientific, 4}]) == "6.2500e-02"
    end

    test ":scientific option, positive option value, input is signed positive zero" do
      assert :erlang.float_to_binary(+0.0, [{:scientific, 4}]) == "0.0000e+00"
    end

    test ":scientific option, positive option value, input is signed negative zero" do
      assert :erlang.float_to_binary(-0.0, [{:scientific, 4}]) == "-0.0000e+00"
    end

    test ":scientific option, positive option value, input is unsigned zero" do
      assert :erlang.float_to_binary(0.0, [{:scientific, 4}]) == "0.0000e+00"
    end

    test ":scientific option, positive option value, input is negative" do
      assert :erlang.float_to_binary(-@input_between_1_and_10, [{:scientific, 4}]) ==
               "-3.3333e+00"
    end

    test ":scientific option, zero option value, input > 10" do
      assert :erlang.float_to_binary(@input_above_10, [{:scientific, 0}]) == "3e+02"
    end

    test ":scientific option, zero option value, input between 1 and 10" do
      assert :erlang.float_to_binary(@input_between_1_and_10, [{:scientific, 0}]) == "3e+00"
    end

    test ":scientific option, zero option value, input < 1" do
      assert :erlang.float_to_binary(@input_below_1, [{:scientific, 0}]) == "3e-02"
    end

    test ":scientific option, zero option value, tie rounds down to an even digit" do
      assert :erlang.float_to_binary(2.5, [{:scientific, 0}]) == "2e+00"
    end

    test ":scientific option, zero option value, tie rounds up to an even digit" do
      assert :erlang.float_to_binary(3.5, [{:scientific, 0}]) == "4e+00"
    end

    test ":scientific option, zero option value, negative tie rounds to an even digit" do
      assert :erlang.float_to_binary(-2.5, [{:scientific, 0}]) == "-2e+00"
    end

    test ":scientific option, zero option value, just past a tie rounds up" do
      assert :erlang.float_to_binary(2.5000000000000004, [{:scientific, 0}]) == "3e+00"
    end

    test ":scientific option, zero option value, rounding carries into the exponent" do
      assert :erlang.float_to_binary(9.5, [{:scientific, 0}]) == "1e+01"
    end

    test ":scientific option, negative option value, input > 10, padding not needed" do
      assert :erlang.float_to_binary(@input_above_10, [{:scientific, -4}]) == "3.333333e+02"
    end

    test ":scientific option, negative option value, input > 10, padding needed" do
      assert :erlang.float_to_binary(128.0, [{:scientific, -4}]) == "1.280000e+02"
    end

    test ":scientific option, negative option value, input between 1 and 10, padding not needed" do
      assert :erlang.float_to_binary(@input_between_1_and_10, [{:scientific, -4}]) ==
               "3.333333e+00"
    end

    test ":scientific option, negative option value, input between 1 and 10, padding needed" do
      assert :erlang.float_to_binary(2.0, [{:scientific, -4}]) == "2.000000e+00"
    end

    test ":scientific option, negative option value, input < 1, padding not needed" do
      assert :erlang.float_to_binary(@input_below_1, [{:scientific, -4}]) == "3.333333e-02"
    end

    test ":scientific option, negative option value, input < 1, padding needed" do
      assert :erlang.float_to_binary(0.0625, [{:scientific, -4}]) == "6.250000e-02"
    end

    test ":scientific option, negative option value, input is signed positive zero" do
      assert :erlang.float_to_binary(+0.0, [{:scientific, -4}]) == "0.000000e+00"
    end

    test ":scientific option, negative option value, input is signed negative zero" do
      assert :erlang.float_to_binary(-0.0, [{:scientific, -4}]) == "-0.000000e+00"
    end

    test ":scientific option, negative option value, input is unsigned zero" do
      assert :erlang.float_to_binary(0.0, [{:scientific, -4}]) == "0.000000e+00"
    end

    test ":scientific option, negative option value, input is negative" do
      assert :erlang.float_to_binary(-@input_between_1_and_10, [{:scientific, -4}]) ==
               "-3.333333e+00"
    end

    test ":scientific option, more than 100 significant digits" do
      assert :erlang.float_to_binary(2.4283683267886632e-83, [{:scientific, 150}]) ==
               "2.428368326788663229335374289454063761414819802032413975683925332683929903795137260396954392157193413614040424618835156753033609696922883435212273613175e-83"
    end

    test ":scientific option, accepts option value 249 (the max allowed value)" do
      result = :erlang.float_to_binary(@input_between_1_and_10, [{:scientific, 249}])

      expected =
        "3.333333333333333481363069950020872056484222412109375" <>
          String.duplicate("0", 198) <> "e+00"

      assert result == expected
    end

    test ":scientific option, raises ArgumentError if option is not an integer" do
      expected_msg = build_argument_error_msg(2, "invalid option in list")

      assert_error ArgumentError, expected_msg, fn ->
        :erlang.float_to_binary(@input_above_10, [{:scientific, 1.23}])
      end
    end

    test ":scientific option, raises ArgumentError if option is greater than 249" do
      expected_msg = build_argument_error_msg(2, "invalid option in list")

      assert_error ArgumentError, expected_msg, fn ->
        :erlang.float_to_binary(@input_above_10, [{:scientific, 250}])
      end
    end

    test ":short option, input > 10, infinite" do
      assert :erlang.float_to_binary(@input_above_10, [:short]) == "333.3333333333333"
    end

    test ":short option, input > 10, finite" do
      assert :erlang.float_to_binary(128.5, [:short]) == "128.5"
    end

    test ":short option, input between 1 and 10, infinite" do
      assert :erlang.float_to_binary(@input_between_1_and_10, [:short]) == "3.3333333333333335"
    end

    test ":short option, input between 1 and 10, finite" do
      assert :erlang.float_to_binary(8.5, [:short]) == "8.5"
    end

    test ":short option, input < 1, infinite" do
      assert :erlang.float_to_binary(@input_below_1, [:short]) == "0.03333333333333333"
    end

    test ":short option, input < 1, finite" do
      assert :erlang.float_to_binary(0.25, [:short]) == "0.25"
    end

    test ":short option, input is signed positive zero" do
      assert :erlang.float_to_binary(+0.0, [:short]) == "0.0"
    end

    test ":short option, input is signed negative zero" do
      assert :erlang.float_to_binary(-0.0, [:short]) == "-0.0"
    end

    test ":short option, input is unsigned zero" do
      assert :erlang.float_to_binary(0.0, [:short]) == "0.0"
    end

    test ":short option, input is negative" do
      assert :erlang.float_to_binary(-@input_between_1_and_10, [:short]) ==
               "-3.3333333333333335"
    end

    test ":short option, decimal is shorter than exponential" do
      # 0.001: Decimal "0.001" (5 chars) vs Exponential "1.0e-3" (6 chars) → decimal wins
      assert :erlang.float_to_binary(0.001, [:short]) == "0.001"
    end

    test ":short option, exponential is shorter than decimal" do
      # 0.00099: Decimal "0.00099" (7 chars) vs Exponential "9.9e-4" (6 chars) → exponential wins
      assert :erlang.float_to_binary(0.00099, [:short]) == "9.9e-4"
    end

    test ":short option, tie - decimal wins" do
      # 0.0009: Decimal "0.0009" (6 chars) vs Exponential "9.0e-4" (6 chars) → decimal wins tie
      assert :erlang.float_to_binary(0.0009, [:short]) == "0.0009"
    end

    test ":short option, value at 2^53 boundary uses exponential" do
      # 2^53 = 9_007_199_254_740_992
      assert :erlang.float_to_binary(9_007_199_254_740_992.0, [:short]) == "9.007199254740992e15"
    end

    test ":short option, value below 2^53 boundary uses decimal" do
      # 2^53 - 1 = 9_007_199_254_740_991
      assert :erlang.float_to_binary(9_007_199_254_740_991.0, [:short]) ==
               "9007199254740991.0"
    end

    test ":short option, value at -2^53 boundary uses exponential" do
      # -2^53 = -9_007_199_254_740_992
      assert :erlang.float_to_binary(-9_007_199_254_740_992.0, [:short]) ==
               "-9.007199254740992e15"
    end

    test ":short option, value above -2^53 boundary uses decimal" do
      # -2^53 + 1 = -9_007_199_254_740_991
      assert :erlang.float_to_binary(-9_007_199_254_740_991.0, [:short]) ==
               "-9007199254740991.0"
    end

    test ":short option, large value with a one-digit mantissa" do
      assert :erlang.float_to_binary(1.0e16, [:short]) == "1.0e16"
    end

    test ":short option, small value with a one-digit mantissa" do
      assert :erlang.float_to_binary(1.0e-7, [:short]) == "1.0e-7"
    end

    test ":short option, negative small value with a one-digit mantissa" do
      assert :erlang.float_to_binary(-1.0e-7, [:short]) == "-1.0e-7"
    end

    test ":short option, smallest subnormal" do
      assert :erlang.float_to_binary(5.0e-324, [:short]) == "5.0e-324"
    end

    test ":short option, whole float whose exponential form is shorter" do
      assert :erlang.float_to_binary(1000.0, [:short]) == "1.0e3"
    end

    test ":short option, whole float with a multi-digit mantissa whose exponential form is shorter" do
      assert :erlang.float_to_binary(12_300.0, [:short]) == "1.23e4"
    end

    test ":short option, positive-exponent tie stays decimal" do
      assert :erlang.float_to_binary(100.0, [:short]) == "100.0"
    end

    test ":compact option by itself is same as default format" do
      assert :erlang.float_to_binary(@input_above_10, [:compact]) ==
               :erlang.float_to_binary(@input_above_10, [])
    end

    test ":compact + :decimals option, input > 10, infinite" do
      assert :erlang.float_to_binary(@input_above_10, [:compact, {:decimals, 4}]) == "333.3333"
    end

    test ":compact + :decimals option, input > 10, finite" do
      assert :erlang.float_to_binary(128.5, [:compact, {:decimals, 4}]) == "128.5"
    end

    test ":compact + :decimals option, input between 1 and 10, infinite" do
      assert :erlang.float_to_binary(@input_between_1_and_10, [:compact, {:decimals, 4}]) ==
               "3.3333"
    end

    test ":compact + :decimals option, input between 1 and 10, finite" do
      assert :erlang.float_to_binary(8.5, [:compact, {:decimals, 4}]) == "8.5"
    end

    test ":compact + :decimals option, input < 1, infinite" do
      assert :erlang.float_to_binary(@input_below_1, [:compact, {:decimals, 4}]) == "0.0333"
    end

    test ":compact + :decimals option, input < 1, finite" do
      assert :erlang.float_to_binary(0.25, [:compact, {:decimals, 4}]) == "0.25"
    end

    test ":compact + :decimals option, input is signed positive zero" do
      assert :erlang.float_to_binary(+0.0, [:compact, {:decimals, 4}]) == "0.0"
    end

    test ":compact + :decimals option, input is signed negative zero" do
      assert :erlang.float_to_binary(-0.0, [:compact, {:decimals, 4}]) == "-0.0"
    end

    test ":compact + :decimals option, input is unsigned zero" do
      assert :erlang.float_to_binary(0.0, [:compact, {:decimals, 4}]) == "0.0"
    end

    test ":compact + :decimals option, order of options doesn't matter" do
      assert :erlang.float_to_binary(128.5, [{:decimals, 4}, :compact]) == "128.5"
    end

    test ":compact + :decimals option, accepts compact option with decimals 0" do
      assert :erlang.float_to_binary(128.0, [:compact, {:decimals, 0}]) == "128"
    end

    test ":compact + :decimals option, input > 2^53" do
      assert :erlang.float_to_binary(1.0e22, [:compact, {:decimals, 4}]) ==
               "10000000000000000000000.0"
    end

    test ":compact + :decimals option, input > 2^53, decimals 0 strips the zeros of the whole part" do
      assert :erlang.float_to_binary(1.0e22, [:compact, {:decimals, 0}]) == "1"
    end

    test ":compact + :decimals option, input <= 2^53, decimals 0 keeps the zeros of the whole part" do
      assert :erlang.float_to_binary(100.0, [:compact, {:decimals, 0}]) == "100"
    end

    test ":compact option is ignored when used with :scientific option" do
      scientific_result = :erlang.float_to_binary(@input_above_10, [{:scientific, 4}])

      assert :erlang.float_to_binary(@input_above_10, [{:scientific, 4}, :compact]) ==
               scientific_result

      assert :erlang.float_to_binary(@input_above_10, [:compact, {:scientific, 4}]) ==
               scientific_result
    end

    test ":compact option is ignored when used with :short option" do
      short_result = :erlang.float_to_binary(@input_above_10, [:short])

      assert :erlang.float_to_binary(@input_above_10, [:short, :compact]) == short_result
      assert :erlang.float_to_binary(@input_above_10, [:compact, :short]) == short_result
    end

    test "multiple opts, last opt is :scientific" do
      assert :erlang.float_to_binary(7.12, [{:decimals, 4}, {:scientific, 3}]) == "7.120e+00"
    end

    test "multiple opts, last opt is :scientific followed by :compact" do
      assert :erlang.float_to_binary(7.12, [{:decimals, 4}, {:scientific, 3}, :compact]) ==
               "7.120e+00"
    end

    test "multiple opts, last opt is :scientific preceded by :compact" do
      assert :erlang.float_to_binary(7.12, [:compact, {:decimals, 4}, {:scientific, 3}]) ==
               "7.120e+00"
    end

    test "multiple opts, last opt is :scientific with :compact in the middle" do
      assert :erlang.float_to_binary(7.12, [{:decimals, 4}, :compact, {:scientific, 3}]) ==
               "7.120e+00"
    end

    test "multiple opts, last opt is :decimals" do
      assert :erlang.float_to_binary(7.12, [:short, {:decimals, 4}]) == "7.1200"
    end

    test "multiple opts, last opt is :decimals followed by :compact" do
      assert :erlang.float_to_binary(7.12, [{:scientific, 3}, {:decimals, 4}, :compact]) == "7.12"
    end

    test "multiple opts, last opt is :decimals preceded by :compact" do
      assert :erlang.float_to_binary(7.12, [:compact, {:scientific, 3}, {:decimals, 4}]) == "7.12"
    end

    test "multiple opts, last opt is :decimals with :compact in the middle" do
      assert :erlang.float_to_binary(7.12, [{:scientific, 3}, :compact, {:decimals, 4}]) == "7.12"
    end

    test "multiple opts, last opt is :short" do
      assert :erlang.float_to_binary(7.12, [{:scientific, 3}, :short]) == "7.12"
    end

    test "multiple opts, last opt is :short followed by :compact" do
      assert :erlang.float_to_binary(7.12, [{:scientific, 3}, :short, :compact]) == "7.12"
    end

    test "multiple opts, last opt is :short preceded by :compact" do
      assert :erlang.float_to_binary(7.12, [:compact, {:scientific, 3}, :short]) == "7.12"
    end

    test "multiple opts, last opt is :short with :compact in the middle" do
      assert :erlang.float_to_binary(7.12, [{:scientific, 3}, :compact, :short]) == "7.12"
    end

    test "allows result with exactly 255 bytes (boundary condition)" do
      # Test boundary: 1.0 with decimals=253 → "1." + 253 zeros = 255 chars (allowed)
      result = :erlang.float_to_binary(1.0, [{:decimals, 253}])

      assert String.length(result) == 255
      assert result == "1." <> String.duplicate("0", 253)
    end

    test "allows result with exactly 255 bytes, input > 2^53" do
      result = :erlang.float_to_binary(1.0e22, [{:decimals, 231}])

      assert String.length(result) == 255
      assert result == "10000000000000000000000." <> String.duplicate("0", 231)
    end

    test "raises ArgumentError if result exceeds 255-byte buffer limit" do
      # Native Erlang enforces a 256-byte buffer limit (result must be < 256) but reports it as
      # "2nd argument: invalid option in list" rather than a clearer error message
      # Test boundary: 10.0 with decimals=253 → "10." + 253 zeros = 256 chars (not allowed)
      expected_msg = build_argument_error_msg(2, "invalid option in list")

      assert_error ArgumentError, expected_msg, fn ->
        :erlang.float_to_binary(10.0, [{:decimals, 253}])
      end
    end

    test "raises ArgumentError if result exceeds 255-byte buffer limit, input > 2^53" do
      expected_msg = build_argument_error_msg(2, "invalid option in list")

      assert_error ArgumentError, expected_msg, fn ->
        :erlang.float_to_binary(1.0e22, [{:decimals, 232}])
      end
    end

    test "raises ArgumentError if result exceeds 255-byte buffer limit, max float" do
      expected_msg = build_argument_error_msg(2, "invalid option in list")

      assert_error ArgumentError, expected_msg, fn ->
        :erlang.float_to_binary(1.797_693_134_862_315_7e308, [{:decimals, 2}])
      end
    end

    test "raises ArgumentError if result exceeds 255-byte buffer limit before it's compacted" do
      expected_msg = build_argument_error_msg(2, "invalid option in list")

      assert_error ArgumentError, expected_msg, fn ->
        :erlang.float_to_binary(10.0, [:compact, {:decimals, 253}])
      end
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1.0)

      top_frame =
        try do
          :erlang.float_to_binary(arg, [:bad])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :float_to_binary, [1.0, [:bad]],
                [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "float_to_binary/2, args type validation" do
    test "raises ArgumentError if the first argument is not a float" do
      assert_error ArgumentError, build_argument_error_msg(1, "not a float"), fn ->
        :erlang.float_to_binary(123, [:short])
      end
    end

    test "raises ArgumentError if the second argument is not a list" do
      assert_error ArgumentError, build_argument_error_msg(2, "not a list"), fn ->
        :erlang.float_to_binary(@input_above_10, 123)
      end
    end

    test "raises ArgumentError if the second argument is not a proper list" do
      assert_error ArgumentError, build_argument_error_msg(2, "not a proper list"), fn ->
        :erlang.float_to_binary(@input_above_10, [:compact | {:decimals, 4}])
      end
    end

    test "raises ArgumentError if the second argument has invalid option in list" do
      assert_error ArgumentError, build_argument_error_msg(2, "invalid option in list"), fn ->
        :erlang.float_to_binary(@input_above_10, [:abc])
      end
    end
  end

  describe "float_to_list/1" do
    test "number with a short decimal representation" do
      assert :erlang.float_to_list(1.5) == ~c"1.50000000000000000000e+00"
    end

    test "number without an exact binary representation" do
      assert :erlang.float_to_list(0.1) == ~c"1.00000000000000005551e-01"
    end

    test "number above 1 without an exact binary representation" do
      assert :erlang.float_to_list(3.14) == ~c"3.14000000000000012434e+00"
    end

    test "large number" do
      assert :erlang.float_to_list(1.0e22) == ~c"1.00000000000000000000e+22"
    end

    test "zero" do
      assert :erlang.float_to_list(0.0) == ~c"0.00000000000000000000e+00"
    end

    test "negative zero" do
      assert :erlang.float_to_list(-0.0) == ~c"-0.00000000000000000000e+00"
    end

    test "negative number" do
      assert :erlang.float_to_list(-123.456) == ~c"-1.23456000000000003070e+02"
    end

    test "rounds a tie down to an even digit" do
      assert :erlang.float_to_list(30_362_806_462_743.55) == ~c"3.03628064627435507812e+13"
    end

    test "raises ArgumentError if the argument is not a float" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a float"),
                   {:erlang, :float_to_list, [:abc]}
    end

    test "raises ArgumentError if the argument is an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a float"),
                   {:erlang, :float_to_list, [1]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.float_to_list(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :float_to_list, [1], @erts_info}
    end
  end

  # Delegates to float_to_binary/2, only need to test opts passthrough and codepoint conversion
  describe "float_to_list/2" do
    test "returns a list of character code points" do
      result = :erlang.float_to_list(2.0, [:short])

      # [50, 46, 48] == ~c"2.0"
      assert result == [50, 46, 48]
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.float_to_list(arg, [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :float_to_list, [1, []], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "floor/1" do
    test "rounds positive float with fractional part down" do
      assert :erlang.floor(1.23) == 1
    end

    test "rounds negative float with fractional part down" do
      assert :erlang.floor(-1.23) == -2
    end

    test "keeps positive float without fractional part unchanged" do
      assert :erlang.floor(1.0) == 1
    end

    test "keeps negative float without fractional part unchanged" do
      assert :erlang.floor(-1.0) == -1
    end

    test "keeps signed negative zero float unchanged" do
      assert :erlang.floor(-0.0) == 0
    end

    test "keeps signed positive zero float unchanged" do
      assert :erlang.floor(+0.0) == 0
    end

    test "keeps unsigned zero float unchanged" do
      assert :erlang.floor(0.0) == 0
    end

    test "keeps positive integer unchanged" do
      assert :erlang.floor(1) == 1
    end

    test "keeps negative integer unchanged" do
      assert :erlang.floor(-1) == -1
    end

    test "keeps zero integer unchanged" do
      assert :erlang.floor(0) == 0
    end

    test "raises ArgumentError if the argument is not a number" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:erlang, :floor, [:abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.floor(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :floor, [:abc], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "fun_info/2" do
    test "external function, arity 0" do
      assert fun_info_items(&Module1.fun_0/0) == external_fun_items(Module1, :fun_0, 0)
    end

    test "external function, arity 1" do
      assert fun_info_items(&Module1.fun_1/1) == external_fun_items(Module1, :fun_1, 1)
    end

    test "external function, arity 2" do
      assert fun_info_items(&Module1.fun_2/2) == external_fun_items(Module1, :fun_2, 2)
    end

    test "external function, Erlang module" do
      assert fun_info_items(&:erlang.abs/1) == external_fun_items(:erlang, :abs, 1)
    end

    test "local function, arity 0, empty env" do
      fun = fn -> 123 end
      items = fun_info_items(fun)

      assert Keyword.drop(items, [:new_index, :new_uniq, :index, :uniq]) == [
               pid: pid("0.0.0"),
               module: __MODULE__,
               name: :"-test fun_info/2 local function, arity 0, empty env/1-fun-0-",
               arity: 0,
               env: [],
               refc: 1,
               type: :local
             ]

      assert is_integer(items[:index])
      assert items[:new_index] == items[:index]
      assert items[:new_uniq] == __MODULE__.module_info(:md5)
      assert is_integer(items[:uniq])
    end

    test "local function, arity 1, closure reference" do
      my_var = wrap_term(123)
      fun = fn x -> x + my_var end
      items = fun_info_items(fun)

      assert Keyword.drop(items, [:new_index, :new_uniq, :index, :uniq]) == [
               pid: pid("0.0.0"),
               module: __MODULE__,
               name: :"-test fun_info/2 local function, arity 1, closure reference/1-fun-0-",
               arity: 1,
               env: [123],
               refc: 1,
               type: :local
             ]

      assert is_integer(items[:index])
      assert items[:new_index] == items[:index]
      assert items[:new_uniq] == __MODULE__.module_info(:md5)
      assert is_integer(items[:uniq])
    end

    test "local function, arity 2, multiple closure references" do
      var_a = wrap_term(10)
      var_b = wrap_term(20)
      fun = fn x, y -> x + y + var_a + var_b end
      items = fun_info_items(fun)

      assert Keyword.drop(items, [:new_index, :new_uniq, :index, :uniq]) == [
               pid: pid("0.0.0"),
               module: __MODULE__,
               name:
                 :"-test fun_info/2 local function, arity 2, multiple closure references/1-fun-0-",
               arity: 2,
               env: [10, 20],
               refc: 1,
               type: :local
             ]

      assert is_integer(items[:index])
      assert items[:new_index] == items[:index]
      assert items[:new_uniq] == __MODULE__.module_info(:md5)
      assert is_integer(items[:uniq])
    end

    test "compiled fun" do
      binary =
        compile_erlang("""
        -module(fun_info_test_compiled).
        -export([a/2, b/0]).
        b() -> {fun() -> 1 end, fun() -> 2 end, fun() -> 3 end}.
        a(A, B) -> fun(X) -> {X, A, B} end.
        """)

      module = wrap_term(:fun_info_test_compiled)
      load_module(module, binary)

      items = fun_info_items(module.a(1, :b))

      assert Keyword.delete(items, :uniq) == [
               pid: pid("0.0.0"),
               module: module,
               new_index: 3,
               new_uniq: module.module_info(:md5),
               index: 3,
               name: :"-a/2-fun-0-",
               arity: 1,
               env: [1, :b],
               refc: 1,
               type: :local
             ]

      assert is_integer(items[:uniq])
    end

    test "compiled fun whose code the page doesn't hold, name item" do
      <<131, pid::binary>> = :erlang.term_to_binary(self())

      # NEW_FUN_EXT of a fun of a module that isn't loaded
      binary =
        <<131, 112, 0::32, 1, 0::128, 0::32, 0::32, 119, 21, "fun_info_test_no_code", 97, 0, 97,
          123, pid::binary>>

      fun = :erlang.binary_to_term(binary)

      assert :erlang.fun_info(fun, :name) == {:name, []}
    end

    test "raises ArgumentError if the first arg is not a fun" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a fun"),
                   {:erlang, :fun_info, [:abc, :arity]}
    end

    test "raises ArgumentError if the second arg is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid item"),
                   {:erlang, :fun_info, [&Module1.fun_1/1, 123]}
    end

    test "external function, invalid item raises ArgumentError" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid item"),
                   {:erlang, :fun_info, [&Module1.fun_1/1, :invalid_item]}
    end

    test "local function, invalid item raises ArgumentError" do
      fun = fn x -> x + 1 end

      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid item"),
                   {:erlang, :fun_info, [fun, :invalid_item]}
    end

    test "blames the first arg when neither arg is valid" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a fun"),
                   {:erlang, :fun_info, [:abc, :invalid_item]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.fun_info(arg, :arity)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :fun_info, [:abc, :arity], @erts_info}
    end
  end

  describe "fun_info_mfa/1" do
    test "external function, Elixir module" do
      assert :erlang.fun_info_mfa(&Module1.fun_1/1) == {Module1, :fun_1, 1}
    end

    test "external function, Erlang module" do
      assert :erlang.fun_info_mfa(&:erlang.abs/1) == {:erlang, :abs, 1}
    end

    test "local function" do
      fun = fn x, y -> x + y end
      {:name, name} = :erlang.fun_info(fun, :name)

      assert :erlang.fun_info_mfa(fun) == {__MODULE__, name, 2}
    end

    test "compiled fun, its environment isn't counted in the arity" do
      var = wrap_term(1)
      fun = fn x -> {x, var} end

      assert {__MODULE__, _name, 1} = :erlang.fun_info_mfa(fun)
    end

    test "compiled fun whose code the page doesn't hold" do
      <<131, pid::binary>> = :erlang.term_to_binary(self())

      # NEW_FUN_EXT of a fun of a module that isn't loaded
      binary =
        <<131, 112, 0::32, 1, 0::128, 0::32, 0::32, 119, 25, "fun_info_mfa_test_no_code", 97, 0,
          97, 123, pid::binary>>

      fun = :erlang.binary_to_term(binary)

      assert :erlang.fun_info_mfa(fun) == {:fun_info_mfa_test_no_code, [], 1}
    end

    test "raises ArgumentError if the arg is not a fun" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a fun"),
                   {:erlang, :fun_info_mfa, [:abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.fun_info_mfa(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :fun_info_mfa, [:abc], @erts_info}
    end
  end

  describe "fun_to_list/1" do
    test "local function" do
      fun = fn x -> x + 1 end
      {:index, index} = :erlang.fun_info(fun, :index)
      {:uniq, uniq} = :erlang.fun_info(fun, :uniq)

      assert :erlang.fun_to_list(fun) == ~c"#Fun<#{__MODULE__}.#{index}.#{uniq}>"
    end

    test "the module of a local function is written as UTF-8 bytes, with no quotes" do
      <<131, pid::binary>> = :erlang.term_to_binary(self())

      # NEW_FUN_EXT of a fun of a module that isn't loaded
      binary =
        <<131, 112, 0::32, 1, 0::128, 0::32, 0::32, 119, 5, "é@ā", 97, 0, 97, 123, pid::binary>>

      fun = :erlang.binary_to_term(binary)

      assert :erlang.fun_to_list(fun) == :erlang.binary_to_list("#Fun<é@ā.0.123>")
    end

    test "capture, Elixir module" do
      assert :erlang.fun_to_list(&Module1.fun_1/1) ==
               ~c"fun 'Elixir.Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module1':fun_1/1"
    end

    test "capture, Erlang module" do
      assert :erlang.fun_to_list(&:erlang.abs/1) == ~c"fun erlang:abs/1"
    end

    test "capture, the function name is quoted by the same rules" do
      assert :erlang.fun_to_list(&:erlang.+/1) == ~c"fun erlang:'+'/1"
    end

    test "capture, a letter past ASCII gives its UTF-8 bytes" do
      module = wrap_term(:é)

      assert :erlang.fun_to_list(&module.x/1) == [102, 117, 110, 32, 195, 169, 58, 120, 47, 49]
    end

    test "capture, a name of lowercase and uppercase letters, digits and underscores is bare" do
      module = wrap_term(:a1_Z)

      assert :erlang.fun_to_list(&module.x/1) == :erlang.binary_to_list("fun a1_Z:x/1")
    end

    test "capture, a reserved word is bare" do
      module = wrap_term(:after)

      assert :erlang.fun_to_list(&module.x/1) == :erlang.binary_to_list("fun after:x/1")
    end

    test "capture, a name of latin1 letters is bare" do
      module = wrap_term(:éÀ)

      assert :erlang.fun_to_list(&module.x/1) == :erlang.binary_to_list("fun éÀ:x/1")
    end

    test "capture, a name that starts with an uppercase letter is quoted" do
      module = wrap_term(:Ab)

      assert :erlang.fun_to_list(&module.x/1) == :erlang.binary_to_list("fun 'Ab':x/1")
    end

    test "capture, a name that starts with an uppercase latin1 letter is quoted" do
      module = wrap_term(:À)

      assert :erlang.fun_to_list(&module.x/1) == :erlang.binary_to_list("fun 'À':x/1")
    end

    test "capture, a name that starts with a digit is quoted" do
      module = wrap_term(:"1a")

      assert :erlang.fun_to_list(&module.x/1) == :erlang.binary_to_list("fun '1a':x/1")
    end

    test "capture, a name that starts with an underscore is quoted" do
      module = wrap_term(:_a)

      assert :erlang.fun_to_list(&module.x/1) == :erlang.binary_to_list("fun '_a':x/1")
    end

    test "capture, a name with an at sign is quoted" do
      module = wrap_term(:a@b)

      assert :erlang.fun_to_list(&module.x/1) == :erlang.binary_to_list("fun 'a@b':x/1")
    end

    test "capture, a name with a latin1 sign that isn't a letter is quoted" do
      module = wrap_term(:"a×÷")

      assert :erlang.fun_to_list(&module.x/1) == :erlang.binary_to_list("fun 'a×÷':x/1")
    end

    test "capture, a name with a letter past latin1 is quoted" do
      module = wrap_term(:aā)

      assert :erlang.fun_to_list(&module.x/1) == :erlang.binary_to_list("fun 'aā':x/1")
    end

    test "capture, an empty name is quoted" do
      module = wrap_term(:"")

      assert :erlang.fun_to_list(&module.x/1) == :erlang.binary_to_list("fun '':x/1")
    end

    test "capture, a quote and a backslash are escaped" do
      module = wrap_term(:"'\\")

      assert :erlang.fun_to_list(&module.x/1) == :erlang.binary_to_list("fun '\\'\\\\':x/1")
    end

    test "capture, control characters with a short escape" do
      module = wrap_term(:"\b\t\n\v\f\r")

      assert :erlang.fun_to_list(&module.x/1) ==
               :erlang.binary_to_list("fun '\\b\\t\\n\\v\\f\\r':x/1")
    end

    test "capture, other control characters are escaped in octal" do
      module = wrap_term(:"\0\e\x1F\u0080\u009F")

      assert :erlang.fun_to_list(&module.x/1) ==
               :erlang.binary_to_list("fun '\\000\\033\\037\\200\\237':x/1")
    end

    test "capture, delete, a no-break space and a double quote aren't escaped" do
      module = wrap_term(:"\d\u00A0\"")

      assert :erlang.fun_to_list(&module.x/1) == :erlang.binary_to_list("fun '\d\u00A0\"':x/1")
    end

    test "raises ArgumentError if the arg is not a fun" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a fun"),
                   {:erlang, :fun_to_list, [:abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.fun_to_list(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :fun_to_list, [:abc], @erts_info}
    end
  end

  describe "function_exported/3" do
    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.function_exported(arg, :f, 1)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :function_exported, [1, :f, 1], @erts_info}
    end
  end

  describe "function_exported/3, Erlang module" do
    test "returns true for existing function" do
      assert :erlang.function_exported(:erlang, :abs, 1) == true
    end

    test "returns false for non-existing function" do
      assert :erlang.function_exported(:erlang, :nonexistent_function, 1) == false
    end

    test "returns false for wrong arity" do
      assert :erlang.function_exported(:erlang, :abs, 2) == false
    end

    test "returns false for non-existing module" do
      assert :erlang.function_exported(:nonexistent_module, :foo, 1) == false
    end
  end

  describe "function_exported/3, Elixir module" do
    test "returns true for public function" do
      Code.ensure_loaded!(Module2)

      assert :erlang.function_exported(Module2, :public_fun, 1) == true
    end

    test "returns false for private function" do
      Code.ensure_loaded!(Module2)

      assert :erlang.function_exported(Module2, :private_fun, 1) == false
    end

    test "returns false for non-existing function" do
      Code.ensure_loaded!(Module2)

      assert :erlang.function_exported(Module2, :nonexistent_function, 1) == false
    end

    test "returns false for wrong arity" do
      Code.ensure_loaded!(Module2)

      assert :erlang.function_exported(Module2, :public_fun, 2) == false
    end

    test "returns false for non-existing module" do
      assert :erlang.function_exported(NonExistentModule, :foo, 1) == false
    end
  end

  describe "function_exported/3, module_info" do
    test "returns true for module_info/0 in Erlang module" do
      assert :erlang.function_exported(:erlang, :module_info, 0) == true
    end

    test "returns true for module_info/1 in Erlang module" do
      assert :erlang.function_exported(:erlang, :module_info, 1) == true
    end

    test "returns true for module_info/0 in Elixir module" do
      Code.ensure_loaded!(Module2)

      assert :erlang.function_exported(Module2, :module_info, 0) == true
    end

    test "returns true for module_info/1 in Elixir module" do
      Code.ensure_loaded!(Module2)

      assert :erlang.function_exported(Module2, :module_info, 1) == true
    end

    test "returns false for module_info with other arity" do
      Code.ensure_loaded!(Module2)

      assert :erlang.function_exported(Module2, :module_info, 2) == false
    end

    test "returns false for module_info/0 in non-existing module" do
      assert :erlang.function_exported(NonExistentModule, :module_info, 0) == false
    end
  end

  describe "function_exported/3, arity edge cases" do
    test "returns true for arity 0" do
      Code.ensure_loaded!(Module2)

      assert :erlang.function_exported(Module2, :public_fun_0, 0) == true
    end

    test "returns false for negative arity" do
      Code.ensure_loaded!(Module2)

      assert :erlang.function_exported(Module2, :public_fun, -1) == false
    end

    test "returns false for arity greater than 255" do
      Code.ensure_loaded!(Module2)

      assert :erlang.function_exported(Module2, :public_fun, 256) == false
    end

    test "returns false for the highest small integer arity" do
      assert :erlang.function_exported(:erlang, :abs, Integer.pow(2, 59) - 1) == false
    end

    test "returns false for the lowest small integer arity" do
      assert :erlang.function_exported(:erlang, :abs, -Integer.pow(2, 59)) == false
    end
  end

  describe "function_exported/3, errors" do
    test "raises ArgumentError if module is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom"),
                   {:erlang, :function_exported, ["not_atom", :foo, 1]}
    end

    test "raises ArgumentError if function is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an atom"),
                   {:erlang, :function_exported, [:erlang, "not_atom", 1]}
    end

    test "raises ArgumentError if arity is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not an integer"),
                   {:erlang, :function_exported, [:erlang, :abs, 2.0]}
    end

    test "raises ArgumentError if arity is above the small integer range" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :function_exported, [:erlang, :abs, Integer.pow(2, 59)]}
    end

    test "raises ArgumentError if arity is below the small integer range" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "out of range"),
                   {:erlang, :function_exported, [:erlang, :abs, -Integer.pow(2, 59) - 1]}
    end

    test "raises ArgumentError for such an arity if the module doesn't exist" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :function_exported, [:nonexistent_module, :foo, Integer.pow(2, 59)]}
    end
  end

  describe "get/0" do
    test "returns an empty list for an empty dictionary" do
      result =
        run_in_new_process(fn ->
          :erlang.get()
        end)

      assert result === []
    end

    test "returns an empty list once the last key is erased" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, 1)
          :erlang.erase(:a)
          :erlang.get()
        end)

      assert result === []
    end

    test "returns the key-value pairs" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:b, 2)
          :erlang.put(:a, 1)

          Enum.sort(:erlang.get())
        end)

      assert result === [a: 1, b: 2]
    end

    test "keeps the dictionary as it was" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, 1)
          :erlang.get()
          :erlang.get()
        end)

      assert result === [a: 1]
    end

    test "doesn't see the dictionary of another process" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, 1)

          {run_in_new_process(fn -> :erlang.get() end), :erlang.get()}
        end)

      assert result === {[], [a: 1]}
    end
  end

  describe "get/1" do
    test "returns :undefined for a missing key" do
      result =
        run_in_new_process(fn ->
          :erlang.get(:a)
        end)

      assert result === :undefined
    end

    test "returns the stored value" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, 1)
          :erlang.put(:b, 2)

          {:erlang.get(:a), :erlang.get(:b)}
        end)

      assert result === {1, 2}
    end

    test "returns a stored nil" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, nil)
          :erlang.get(:a)
        end)

      assert result === nil
    end

    test "returns a stored :undefined" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, :undefined)
          :erlang.get(:a)
        end)

      assert result === :undefined
    end

    test "returns the last value of an overwritten key" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, 1)
          :erlang.put(:a, 2)
          :erlang.get(:a)
        end)

      assert result === 2
    end

    test "treats 1 and 1.0 as different keys" do
      result =
        run_in_new_process(fn ->
          :erlang.put(1, :a)

          {:erlang.get(1), :erlang.get(1.0)}
        end)

      assert result === {:a, :undefined}
    end

    test "finds a compound key" do
      result =
        run_in_new_process(fn ->
          :erlang.put({:a, [1, 2.0]}, 3)
          :erlang.get({:a, [1, 2.0]})
        end)

      assert result === 3
    end

    test "doesn't see the dictionary of another process" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, 1)

          {run_in_new_process(fn -> :erlang.get(:a) end), :erlang.get(:a)}
        end)

      assert result === {:undefined, 1}
    end
  end

  describe "get_keys/0" do
    test "returns an empty list for an empty dictionary" do
      result =
        run_in_new_process(fn ->
          :erlang.get_keys()
        end)

      assert result === []
    end

    test "returns an empty list once the last key is erased" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, 1)
          :erlang.erase(:a)
          :erlang.get_keys()
        end)

      assert result === []
    end

    test "returns the keys" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:b, 2)
          :erlang.put(:a, 1)

          Enum.sort(:erlang.get_keys())
        end)

      assert result === [:a, :b]
    end

    test "doesn't see the dictionary of another process" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, 1)

          {run_in_new_process(fn -> :erlang.get_keys() end), :erlang.get_keys()}
        end)

      assert result === {[], [:a]}
    end
  end

  describe "get_keys/1" do
    test "returns an empty list for an empty dictionary" do
      result =
        run_in_new_process(fn ->
          :erlang.get_keys(1)
        end)

      assert result === []
    end

    test "returns an empty list when no key has the value" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, 1)
          :erlang.get_keys(2)
        end)

      assert result === []
    end

    test "returns the keys that have the value" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:b, 1)
          :erlang.put(:c, 2)
          :erlang.put(:a, 1)

          :erlang.get_keys(1)
        end)

      assert Enum.sort(result) === [:a, :b]
    end

    test "treats 1 and 1.0 as different values" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, 1)
          :erlang.put(:b, 1.0)

          {:erlang.get_keys(1), :erlang.get_keys(1.0)}
        end)

      assert result === {[:a], [:b]}
    end

    test "finds a compound value" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:b, {:a, [1, 2.0]})
          :erlang.get_keys({:a, [1, 2.0]})
        end)

      assert result === [:b]
    end

    test "doesn't see the dictionary of another process" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, 1)

          {run_in_new_process(fn -> :erlang.get_keys(1) end), :erlang.get_keys(1)}
        end)

      assert result === {[], [:a]}
    end
  end

  describe "get_module_info/1" do
    test "returns the items in the order of the BEAM" do
      Code.ensure_loaded!(Module2)

      assert :erlang.get_module_info(Module2) == [
               module: Module2,
               exports: :erlang.get_module_info(Module2, :exports),
               attributes: :erlang.get_module_info(Module2, :attributes),
               compile: :erlang.get_module_info(Module2, :compile),
               md5: :erlang.get_module_info(Module2, :md5)
             ]
    end

    test "raises ArgumentError if the module is not an atom" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :get_module_info, ["erlang"]}
    end

    test "raises ArgumentError if the module doesn't exist" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :get_module_info, [:nonexistent_module]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:nonexistent_module)

      top_frame =
        try do
          :erlang.get_module_info(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :get_module_info, [:nonexistent_module], @erts_info}
    end
  end

  describe "get_module_info/2" do
    setup do
      Code.ensure_loaded!(Module2)
      :ok
    end

    test "attributes" do
      assert [_vsn | _rest] = :erlang.get_module_info(Module2, :attributes)[:vsn]
    end

    test "compile" do
      version = :erlang.get_module_info(Module2, :compile)[:version]

      assert List.ascii_printable?(version)
    end

    test "exports" do
      exports = :erlang.get_module_info(Module2, :exports)

      assert {:public_fun, 1} in exports
      refute {:private_fun, 1} in exports
    end

    test "functions" do
      functions = :erlang.get_module_info(Module2, :functions)

      assert {:public_fun, 1} in functions
      assert {:private_fun, 1} in functions
    end

    test "md5" do
      assert <<_md5::binary-size(16)>> = :erlang.get_module_info(Module2, :md5)
    end

    test "module" do
      assert :erlang.get_module_info(Module2, :module) == Module2
    end

    test "native" do
      assert :erlang.get_module_info(Module2, :native) == false
    end

    test "native_addresses" do
      assert :erlang.get_module_info(Module2, :native_addresses) == []
    end

    test "nifs" do
      assert :erlang.get_module_info(Module2, :nifs) == []

      nifs = :erlang.get_module_info(:erl_tracer, :nifs)
      assert Enum.sort(nifs) == [enabled: 3, trace: 5]
    end

    test "raises ArgumentError if the module is not an atom" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :get_module_info, ["erlang", :md5]}
    end

    test "raises ArgumentError if the module doesn't exist" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :get_module_info, [:nonexistent_module, :module]}
    end

    test "raises ArgumentError if the item is not an atom" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :get_module_info, [Module2, "md5"]}
    end

    test "raises ArgumentError if the item is unknown" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :get_module_info, [Module2, :abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.get_module_info(Module2, arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :get_module_info, [Module2, :abc], @erts_info}
    end
  end

  describe "group_leader/0" do
    test "returns the PID of the group leader" do
      assert is_pid(:erlang.group_leader())
    end
  end

  describe "group_leader/2" do
    defp dead_pid do
      {pid, monitor} = spawn_monitor(fn -> :ok end)
      assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}

      pid
    end

    setup do
      [other_creation_pid: remote_pid(node(), :erlang.system_info(:creation) + 1)]
    end

    test "sets the group leader of the caller" do
      leader = dead_pid()

      result =
        run_in_new_process(fn ->
          {:erlang.group_leader(leader, self()), :erlang.group_leader()}
        end)

      assert result === {true, leader}
    end

    test "sets a group leader of another node or of another creation of the local node", %{
      other_creation_pid: other_creation_pid
    } do
      for leader <- [remote_pid(), other_creation_pid] do
        result =
          run_in_new_process(fn ->
            {:erlang.group_leader(leader, self()), :erlang.group_leader()}
          end)

        assert result === {true, leader}
      end
    end

    test "does nothing for a process of another node" do
      group_leader = :erlang.group_leader()

      assert :erlang.group_leader(remote_pid(), remote_pid()) === true
      assert :erlang.group_leader() === group_leader
    end

    test "sets the group leader of another process" do
      pid = spawn_link(fn -> Process.sleep(:infinity) end)
      group_leader = :erlang.group_leader()
      leader = remote_pid()

      assert :erlang.group_leader(leader, pid) === true
      assert Process.info(pid, :group_leader) === {:group_leader, leader}
      assert :erlang.group_leader() === group_leader
    end

    test "raises ArgumentError if the group leader is not a PID" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a pid"),
                   {:erlang, :group_leader, [:abc, self()]}
    end

    test "raises ArgumentError if the second argument is not a PID, also for a port" do
      for term <- [:abc, closed_port()] do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "not a pid"),
                     {:erlang, :group_leader, [remote_pid(), term]}
      end
    end

    test "raises ArgumentError if neither argument is a PID" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([{1, "not a pid"}, {2, "not a pid"}]),
                   {:erlang, :group_leader, [:abc, 1]}
    end

    test "raises ArgumentError for a process that has ended" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :group_leader, [remote_pid(), dead_pid()]}
    end

    test "raises ArgumentError for a PID of the local node from another creation", %{
      other_creation_pid: other_creation_pid
    } do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :group_leader, [remote_pid(), other_creation_pid]}
    end

    test "stacktrace for a PID of the local node from another creation", %{
      other_creation_pid: other_creation_pid
    } do
      leader = remote_pid()

      stacktrace =
        try do
          :erlang.group_leader(leader, other_creation_pid)
        rescue
          ArgumentError -> __STACKTRACE__
        end

      assert [
               {:erts_internal, :group_leader, [^leader, ^other_creation_pid],
                [error_info: %{module: :erl_erts_errors}]},
               {:erlang, :group_leader, 2, []}
               | _rest
             ] = stacktrace
    end

    test "error frame carries args and error_info" do
      stacktrace =
        try do
          :erlang.group_leader(:abc, 1)
        rescue
          ArgumentError -> __STACKTRACE__
        end

      assert [
               {:erlang, :group_leader, [:abc, 1], [error_info: %{module: :erl_erts_errors}]}
               | _rest
             ] = stacktrace
    end
  end

  describe "hd/1" do
    test "returns the first item in the list" do
      assert :erlang.hd([1, 2, 3]) === 1
    end

    test "raises ArgumentError if the argument is an empty list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a nonempty list"),
                   {:erlang, :hd, [[]]}
    end

    test "raises ArgumentError if the argument is not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a nonempty list"),
                   {:erlang, :hd, [123]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.hd(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :hd, [:abc], @erts_info}
    end
  end

  describe "hibernate/3" do
    test "raises ArgumentError if the first argument is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom"),
                   {:erlang, :hibernate, [123, :fun_0, []]}
    end

    test "raises ArgumentError if the second argument is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an atom"),
                   {:erlang, :hibernate, [Module1, 123, []]}
    end

    test "raises ArgumentError if the third argument is not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a list"),
                   {:erlang, :hibernate, [Module1, :fun_0, 123]}
    end

    test "raises ArgumentError if the third argument is not a proper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a proper list"),
                   {:erlang, :hibernate, [Module1, :fun_2, [1 | 2]]}
    end

    test "raises ArgumentError that reports all the invalid arguments" do
      expected_msg =
        build_multi_argument_error_msg([
          {1, "not an atom"},
          {2, "not an atom"},
          {3, "not a list"}
        ])

      assert_error ArgumentError, expected_msg, {:erlang, :hibernate, [1, 2, 3]}
    end

    test "raises SystemLimitError if there are 257 arguments" do
      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :hibernate, [Module1, :fun_0, List.duplicate(1, 257)]}
    end

    test "raises ArgumentError if an improper list has 255 elements before the tail" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a proper list"),
                   {:erlang, :hibernate, [Module1, :fun_0, List.duplicate(1, 255) ++ 1]}
    end

    test "raises SystemLimitError if an improper list has 256 elements before the tail" do
      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :hibernate, [Module1, :fun_0, List.duplicate(1, 256) ++ 1]}
    end

    test "raises ArgumentError if the first argument is not an atom and there are 257 arguments" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom"),
                   {:erlang, :hibernate, [123, :fun_0, List.duplicate(1, 257)]}
    end

    test "raises ArgumentError if the second argument is not an atom and there are 257 arguments" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an atom"),
                   {:erlang, :hibernate, [Module1, 123, List.duplicate(1, 257)]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:bad)

      top_frame =
        try do
          :erlang.hibernate(:m, :f, arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :hibernate, [:m, :f, :bad], @erts_info}
    end
  end

  describe "insert_element/3" do
    test "inserts the given value into an empty tuple" do
      assert :erlang.insert_element(1, {}, :a) === {:a}
    end

    test "inserts the given value at the beginning of a one-element tuple" do
      assert :erlang.insert_element(1, {1}, :a) === {:a, 1}
    end

    test "inserts the given value at the end of a one-element tuple" do
      assert :erlang.insert_element(2, {1}, :a) === {1, :a}
    end

    test "inserts the given value at the beginning of a multi-element tuple" do
      assert :erlang.insert_element(1, {1, 2}, :a) === {:a, 1, 2}
    end

    test "inserts the given value into the middle of a multi-element tuple" do
      assert :erlang.insert_element(2, {1, 2}, :a) === {1, :a, 2}
    end

    test "inserts the given value at the end of a multi-element tuple" do
      assert :erlang.insert_element(3, {1, 2}, :a) === {1, 2, :a}
    end

    test "raises ArgumentError if the first argument is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an integer"),
                   {:erlang, :insert_element, [:b, {1, 2}, :a]}
    end

    test "raises ArgumentError if the second argument is not a tuple" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a tuple"),
                   {:erlang, :insert_element, [1, :b, :a]}
    end

    test "raises ArgumentError if the index is larger than the size of the tuple plus one" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "out of range"),
                   {:erlang, :insert_element, [4, {1, 2}, :a]}
    end

    test "raises ArgumentError if the index is not positive" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "out of range"),
                   {:erlang, :insert_element, [0, {1, 2}, :a]}
    end

    test "error frame carries args and error_info" do
      index = wrap_term(:a)
      tuple = wrap_term(:b)

      top_frame =
        try do
          :erlang.insert_element(index, tuple, :c)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :insert_element, [:a, :b, :c], @erts_info}
    end
  end

  describe "integer_to_binary/1" do
    test "delegates to integer_to_binary/2" do
      assert :erlang.integer_to_binary(123_123) == :erlang.integer_to_binary(123_123, 10)
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:a)

      top_frame =
        try do
          :erlang.integer_to_binary(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :integer_to_binary, [:a], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "integer_to_binary/2" do
    test "positive integer, base = 1" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an integer in the range 2 through 36"),
                   {:erlang, :integer_to_binary, [123_123, 1]}
    end

    test "positive integer, base = 2" do
      assert :erlang.integer_to_binary(123_123, 2) == "11110000011110011"
    end

    test "positive integer, base = 16" do
      assert :erlang.integer_to_binary(123_123, 16) == "1E0F3"
    end

    test "positive integer, base = 36" do
      assert :erlang.integer_to_binary(123_123, 36) == "2N03"
    end

    test "positive integer, base = 37" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an integer in the range 2 through 36"),
                   {:erlang, :integer_to_binary, [123_123, 37]}
    end

    test "negative integer" do
      assert :erlang.integer_to_binary(-123_123, 16) == "-1E0F3"
    end

    test "1st argument (integer) is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an integer"),
                   {:erlang, :integer_to_binary, [:abc, 16]}
    end

    test "2nd argument (base) is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an integer in the range 2 through 36"),
                   {:erlang, :integer_to_binary, [123_123, :abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:a)

      top_frame =
        try do
          :erlang.integer_to_binary(arg, 10)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :integer_to_binary, [:a, 10], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "integer_to_list/1" do
    test "delegates to integer_to_list/2 with base 10" do
      assert :erlang.integer_to_list(123) == :erlang.integer_to_list(123, 10)
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:a)

      top_frame =
        try do
          :erlang.integer_to_list(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :integer_to_list, [:a], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "integer_to_list/2" do
    test "base 2 (min allowed value for base param)" do
      assert :erlang.integer_to_list(123, 2) == ~c"1111011"
    end

    test "base 10" do
      assert :erlang.integer_to_list(123, 10) == ~c"123"
    end

    test "base 36 (max allowed value for base param)" do
      assert :erlang.integer_to_list(123, 36) == ~c"3F"
    end

    test "negative integer, base 10" do
      assert :erlang.integer_to_list(-123, 10) == ~c"-123"
    end

    test "negative integer, base other than 10" do
      assert :erlang.integer_to_list(-123, 16) == ~c"-7B"
    end

    test "zero, base 10" do
      assert :erlang.integer_to_list(0, 10) == ~c"0"
    end

    test "zero, base other than 10" do
      assert :erlang.integer_to_list(0, 16) == ~c"0"
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:a)

      top_frame =
        try do
          :erlang.integer_to_list(arg, 50)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :integer_to_list, [:a, 50], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "integer_to_list/2, error cases" do
    test "raises ArgumentError when the first argument is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an integer"),
                   {:erlang, :integer_to_list, [3.14, 10]}
    end

    test "raises ArgumentError when base is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an integer in the range 2 through 36"),
                   {:erlang, :integer_to_list, [123, 3.14]}
    end

    test "raises ArgumentError for base < 2" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an integer in the range 2 through 36"),
                   {:erlang, :integer_to_list, [123, 1]}
    end

    test "raises ArgumentError for base > 36" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an integer in the range 2 through 36"),
                   {:erlang, :integer_to_list, [123, 37]}
    end
  end

  describe "iolist_size/1" do
    test "binary" do
      iodata = wrap_term("abc")

      assert :erlang.iolist_size(iodata) == 3
    end

    test "binary with multi-byte characters counts bytes" do
      iodata = wrap_term("aé")

      assert :erlang.iolist_size(iodata) == 3
    end

    test "empty list" do
      iodata = wrap_term([])

      assert :erlang.iolist_size(iodata) == 0
    end

    test "list of empty lists" do
      iodata = wrap_term([[] | []])

      assert :erlang.iolist_size(iodata) == 0
    end

    test "nested list with integers, binaries and a binary tail" do
      iodata = wrap_term([1, [2, "ab" | "cd"]])

      assert :erlang.iolist_size(iodata) == 6
    end

    test "binary improper tail" do
      iodata = wrap_term([1 | "ab"])

      assert :erlang.iolist_size(iodata) == 3
    end

    test "integers at the byte range bounds" do
      iodata = wrap_term([0, 255])

      assert :erlang.iolist_size(iodata) == 2
    end

    test "deeply nested list" do
      iolist = nest_deeply([1], &[&1], 100_000)

      assert :erlang.iolist_size(iolist) == 1
    end

    test "raises ArgumentError for an integer improper tail" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   {:erlang, :iolist_size, [[1 | 2]]}
    end

    test "raises ArgumentError for a non-binary bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   {:erlang, :iolist_size, [<<1::3>>]}
    end

    test "raises ArgumentError for a nested non-binary bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   {:erlang, :iolist_size, [["a", <<1::3>>]]}
    end

    test "raises ArgumentError for an integer above 255" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   {:erlang, :iolist_size, [[256]]}
    end

    test "raises ArgumentError for a negative integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   {:erlang, :iolist_size, [[-1]]}
    end

    test "raises ArgumentError for a float item" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   {:erlang, :iolist_size, [[1.0]]}
    end

    test "raises ArgumentError for an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   {:erlang, :iolist_size, [:a]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.iolist_size(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :iolist_size, [:abc], @erts_info}
    end
  end

  describe "iolist_to_binary/1" do
    test "returns a binary unchanged" do
      binary = <<1, 2, 3>>

      assert :erlang.iolist_to_binary(binary) == binary
    end

    test "delegates valid list input to :erlang.list_to_binary/1" do
      fragment = [<<"0">> | <<"1">>]
      iodata = [<<"2022">> | [45 | [fragment | [45 | fragment]]]]

      assert :erlang.iolist_to_binary(iodata) == "2022-01-01"
    end

    test "raises ArgumentError for non-list input" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   {:erlang, :iolist_to_binary, [123]}
    end

    test "remaps invalid iolist errors from :erlang.list_to_binary/1" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   {:erlang, :iolist_to_binary, [[<<1::3>>]]}
    end

    test "deeply nested iolist" do
      expected = :binary.copy(<<1>>, @deep_nesting) <> <<3>> <> :binary.copy(<<2>>, @deep_nesting)

      iolist = deep_iolist([3])

      assert :erlang.iolist_to_binary(iolist) == expected
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.iolist_to_binary(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :iolist_to_binary, [:abc], @erts_info}
    end
  end

  describe "iolist_to_iovec/1" do
    test "nested iolist" do
      assert :erlang.iolist_to_iovec([1, ["ab", [2, "c"]] | "d"]) == [<<1, "ab", 2, "cd">>]
    end

    test "binary" do
      assert :erlang.iolist_to_iovec("abc") == ["abc"]
    end

    test "empty binary" do
      assert :erlang.iolist_to_iovec("") == []
    end

    test "empty list" do
      assert :erlang.iolist_to_iovec([]) == []
    end

    test "list with only empty items" do
      assert :erlang.iolist_to_iovec([[], ""]) == []
    end

    test "raises ArgumentError for an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   {:erlang, :iolist_to_iovec, [:abc]}
    end

    test "raises ArgumentError for an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   {:erlang, :iolist_to_iovec, [123]}
    end

    test "raises ArgumentError for a non-binary bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   {:erlang, :iolist_to_iovec, [<<1::1>>]}
    end

    test "raises ArgumentError for a nested non-binary bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   {:erlang, :iolist_to_iovec, [[<<1::1>>]]}
    end

    # Called directly here and in the next test, because when the BEAM calls the function through
    # apply/3 with a name known only at runtime, the error for a list names the internal
    # erts_internal:iolist_to_iovec_continue/1 and has no details.
    test "raises ArgumentError for an integer above 255" do
      iolist = wrap_term([256])

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   fn -> :erlang.iolist_to_iovec(iolist) end
    end

    test "raises ArgumentError for an integer improper tail" do
      iolist = wrap_term([1 | 2])

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   fn -> :erlang.iolist_to_iovec(iolist) end
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.iolist_to_iovec(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :iolist_to_iovec, [:abc], @erts_info}
    end
  end

  describe "is_alive/0" do
    test "returns false" do
      assert :erlang.is_alive() == false
    end
  end

  describe "is_atom/1" do
    test "atom" do
      assert :erlang.is_atom(:abc) == true
    end

    test "non-atom" do
      assert :erlang.is_atom(123) == false
    end
  end

  describe "is_binary/1" do
    test "binary bitsting" do
      assert :erlang.is_binary("abc") == true
    end

    test "non-binary bitstring" do
      assert :erlang.is_binary(<<2::size(3)>>) == false
    end

    test "non-bitstring" do
      assert :erlang.is_binary(:abc) == false
    end
  end

  describe "is_bitstring/1" do
    test "bitstring" do
      assert :erlang.is_bitstring(<<2::size(3)>>) == true
    end

    test "non-bitstring" do
      assert :erlang.is_bitstring(:abc) == false
    end
  end

  describe "is_boolean/1" do
    test "boolean" do
      assert :erlang.is_boolean(true) == true
    end

    test "non-boolean" do
      assert :erlang.is_boolean(nil) == false
    end
  end

  describe "is_float/1" do
    test "float" do
      assert :erlang.is_float(1.0) == true
    end

    test "non-float" do
      assert :erlang.is_float(:abc) == false
    end
  end

  describe "is_function/1" do
    test "function" do
      assert :erlang.is_function(fn x -> x end) == true
    end

    test "non-function" do
      assert :erlang.is_function(:abc) == false
    end
  end

  describe "is_function/2" do
    test "function with the given arity" do
      term = fn x, y, z -> {x, y, z} end
      assert :erlang.is_function(term, 3) == true
    end

    test "function with a different arity" do
      term = fn x, y, z -> {x, y, z} end
      assert :erlang.is_function(term, 4) == false
    end

    test "returns false for an integer arity above 255" do
      term = fn x, y, z -> {x, y, z} end
      assert :erlang.is_function(term, 300) == false
    end

    test "non-function" do
      assert :erlang.is_function(:abc, 3) == false
    end

    test "raises ArgumentError when the arity is an atom" do
      term = fn x, y, z -> {x, y, z} end

      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an integer"),
                   {:erlang, :is_function, [term, :a]}
    end

    test "raises ArgumentError when the arity is a float equal to the function's arity" do
      term = fn x, y, z -> {x, y, z} end

      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an integer"),
                   {:erlang, :is_function, [term, 3.0]}
    end

    test "raises ArgumentError when the arity is negative" do
      term = fn x, y, z -> {x, y, z} end

      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   {:erlang, :is_function, [term, -1]}
    end

    test "raises ArgumentError for a bad arity when the first argument is not a function" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an integer"),
                   {:erlang, :is_function, [:abc, :a]}
    end

    test "error frame carries args and error_info" do
      arity = wrap_term(:a)

      top_frame =
        try do
          :erlang.is_function(:abc, arity)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :is_function, [:abc, :a], @erts_info}
    end
  end

  describe "is_integer/1" do
    test "integer" do
      assert :erlang.is_integer(1) == true
    end

    test "non-integer" do
      assert :erlang.is_integer(:abc) == false
    end
  end

  # is_integer/3 is new in OTP 29.
  if String.to_integer(System.otp_release()) >= 29 do
    describe "is_integer/3" do
      test "integer in range" do
        assert :erlang.is_integer(5, 1, 10) == true
      end

      test "integer equal to the lower bound" do
        assert :erlang.is_integer(1, 1, 10) == true
      end

      test "integer equal to the upper bound" do
        assert :erlang.is_integer(10, 1, 10) == true
      end

      test "integer below the lower bound" do
        assert :erlang.is_integer(0, 1, 10) == false
      end

      test "integer above the upper bound" do
        assert :erlang.is_integer(11, 1, 10) == false
      end

      test "float in range" do
        assert :erlang.is_integer(5.0, 1, 10) == false
      end

      test "non-number" do
        assert :erlang.is_integer(:abc, 1, 10) == false
      end

      test "lower bound above the upper bound" do
        assert :erlang.is_integer(5, 10, 1) == false
      end

      test "big integers in range" do
        term = 2 ** 70
        upper = 2 ** 71

        assert :erlang.is_integer(term, 1, upper) == true
      end

      test "big integer above a big upper bound" do
        upper = 2 ** 71
        term = upper + 1

        assert :erlang.is_integer(term, 1, upper) == false
      end

      test "small integer between big bounds" do
        upper = 2 ** 70
        lower = -upper

        assert :erlang.is_integer(0, lower, upper) == true
      end

      test "integers next to each other beyond 2^53" do
        bound = 2 ** 60
        term = bound + 1

        assert :erlang.is_integer(term, bound, bound) == false
      end

      test "raises ArgumentError when the lower bound is not an integer" do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not an integer"),
                     {:erlang, :is_integer, [5, :a, 10]}
      end

      test "raises ArgumentError when the lower bound is a float" do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not an integer"),
                     {:erlang, :is_integer, [5, 1.0, 10]}
      end

      test "raises ArgumentError when the upper bound is not an integer" do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not an integer"),
                     {:erlang, :is_integer, [5, 1, :a]}
      end

      test "raises ArgumentError for a bad bound when the term is not an integer" do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not an integer"),
                     {:erlang, :is_integer, [:a, :a, 10]}
      end

      test "raises ArgumentError for a bad upper bound when the lower bound is above it" do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not an integer"),
                     {:erlang, :is_integer, [5, 10, :a]}
      end

      test "error frame carries args and error_info" do
        upper = wrap_term(:a)

        top_frame =
          try do
            :erlang.is_integer(5, 1, upper)
          rescue
            _error -> hd(wrap_term(__STACKTRACE__))
          end

        assert top_frame == {:erlang, :is_integer, [5, 1, :a], @erts_info}
      end
    end
  end

  describe "is_list/1" do
    test "list" do
      assert :erlang.is_list([1, 2]) == true
    end

    test "non-list" do
      assert :erlang.is_list(:abc) == false
    end
  end

  describe "is_map/1" do
    test "map" do
      assert :erlang.is_map(%{a: 1, b: 2}) == true
    end

    test "non-map" do
      assert :erlang.is_map(:abc) == false
    end
  end

  describe "is_map_key/2" do
    test "returns true if the given map has the given key" do
      assert :erlang.is_map_key(:b, %{a: 1, b: 2}) == true
    end

    test "returns false if the given map doesn't have the given key" do
      assert :erlang.is_map_key(:c, %{a: 1, b: 2}) == false
    end

    test "raises BadMapError if the second argument is not a map" do
      assert_error BadMapError, build_bad_map_error_msg(:abc), {:erlang, :is_map_key, [:x, :abc]}
    end

    test "error frame carries args and error_info" do
      map = wrap_term(:b)

      top_frame =
        try do
          :erlang.is_map_key(:a, map)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :is_map_key, [:a, :b], @erts_info}
    end
  end

  describe "is_number/1" do
    test "float" do
      assert :erlang.is_number(1.0) == true
    end

    test "integer" do
      assert :erlang.is_number(1) == true
    end

    test "non-number" do
      assert :erlang.is_number(:abc) == false
    end
  end

  describe "is_pid/1" do
    test "pid" do
      assert :erlang.is_pid(self()) == true
    end

    test "non-pid" do
      assert :erlang.is_pid(:abc) == false
    end
  end

  describe "is_port/1" do
    test "port" do
      port = port("0.11")
      assert :erlang.is_port(port) == true
    end

    test "non-port" do
      assert :erlang.is_port(:abc) == false
    end
  end

  describe "is_process_alive/1" do
    test "the process itself" do
      assert :erlang.is_process_alive(self()) == true
    end

    test "process that waits" do
      pid = spawn_link(fn -> Process.sleep(:infinity) end)

      assert :erlang.is_process_alive(pid) == true
    end

    test "process that hasn't run yet" do
      pid = :erlang.spawn_opt(fn -> Process.sleep(:infinity) end, [:link])

      assert :erlang.is_process_alive(pid) == true
    end

    test "process that has ended" do
      {pid, monitor} = spawn_monitor(fn -> :ok end)
      assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}

      assert :erlang.is_process_alive(pid) == false
    end

    test "process of another creation of the local node" do
      pid = remote_pid(node(), :erlang.system_info(:creation) + 1)

      assert :erlang.is_process_alive(pid) == false
    end

    test "raises ArgumentError if the process is of another node" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a local pid"),
                   {:erlang, :is_process_alive, [remote_pid()]}
    end

    test "raises ArgumentError if the argument is not a PID" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a pid"),
                   {:erlang, :is_process_alive, [:abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.is_process_alive(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :is_process_alive, [:abc], @erts_info}
    end
  end

  # OTP 28 has no native records and no is_record/1.
  if String.to_integer(System.otp_release()) >= 29 do
    describe "is_record/1" do
      test "exported native record" do
        record = Hologram.NativeRecord.from_parts(:nr, :point, true, x: 1, y: 2)
        assert :erlang.is_record(record) == true
      end

      test "non-exported native record" do
        record = Hologram.NativeRecord.from_parts(:nr, :point, false, x: 1, y: 2)
        assert :erlang.is_record(record) == true
      end

      test "tuple" do
        assert :erlang.is_record({:point, 1}) == false
      end

      test "atom" do
        assert :erlang.is_record(:point) == false
      end
    end
  end

  describe "is_record/2" do
    test "tuple with the given tag" do
      assert :erlang.is_record({:point, 1}, :point) == true
    end

    test "tuple with another tag" do
      assert :erlang.is_record({:point, 1}, :line) == false
    end

    test "empty tuple" do
      assert :erlang.is_record({}, :point) == false
    end

    test "non-tuple" do
      assert :erlang.is_record(:point, :point) == false
    end

    # OTP 28 has no native records.
    if String.to_integer(System.otp_release()) >= 29 do
      test "own module's native record with the given name" do
        record = Hologram.NativeRecord.from_parts(:my_mod, :point, true, x: 1, y: 2)
        assert :erlang.is_record(record, :point) == true
      end

      test "another module's non-exported native record with the given name" do
        record = Hologram.NativeRecord.from_parts(:other_mod, :point, false, x: 1, y: 2)
        assert :erlang.is_record(record, :point) == true
      end

      test "native record with another name" do
        record = Hologram.NativeRecord.from_parts(:nr, :point, true, x: 1, y: 2)
        assert :erlang.is_record(record, :line) == false
      end
    end

    # OTP's error formatter blames the 1st argument, though the tag is the 2nd.
    test "raises ArgumentError if the tag is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom"),
                   {:erlang, :is_record, [{1}, 1]}
    end

    test "error frame carries args and error_info" do
      tag = wrap_term(1)

      top_frame =
        try do
          :erlang.is_record({1}, tag)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :is_record, [{1}, 1], @erts_info}
    end
  end

  describe "is_record/3" do
    test "tuple of the given size with the given tag" do
      assert :erlang.is_record({:point, 1}, :point, 2) == true
    end

    test "tuple of another size" do
      assert :erlang.is_record({:point, 1}, :point, 3) == false
    end

    test "tuple with another tag" do
      assert :erlang.is_record({:point, 1}, :line, 2) == false
    end

    test "negative size" do
      assert :erlang.is_record({:point, 1}, :point, -2) == false
    end

    test "empty tuple with size 0" do
      assert :erlang.is_record({}, :point, 0) == false
    end

    test "largest small integer size" do
      size = wrap_term(Integer.pow(2, 59) - 1)
      assert :erlang.is_record({:point, 1}, :point, size) == false
    end

    test "smallest small integer size" do
      size = wrap_term(-Integer.pow(2, 59))
      assert :erlang.is_record({:point, 1}, :point, size) == false
    end

    # OTP 28 has no native records and raises badarg for an atom third argument.
    if String.to_integer(System.otp_release()) >= 29 do
      test "atom name with a tuple" do
        assert :erlang.is_record({:point, 1}, :nr, :point) == false
      end

      test "exported native record with the given module and name" do
        record = Hologram.NativeRecord.from_parts(:nr, :point, true, x: 1, y: 2)
        assert :erlang.is_record(record, :nr, :point) == true
      end

      test "non-exported native record with the given module and name" do
        record = Hologram.NativeRecord.from_parts(:nr, :point, false, x: 1, y: 2)
        assert :erlang.is_record(record, :nr, :point) == true
      end

      test "native record from another module" do
        record = Hologram.NativeRecord.from_parts(:nr, :point, true, x: 1, y: 2)
        assert :erlang.is_record(record, :other, :point) == false
      end

      test "native record with another name" do
        record = Hologram.NativeRecord.from_parts(:nr, :point, true, x: 1, y: 2)
        assert :erlang.is_record(record, :nr, :line) == false
      end

      test "native record with an integer size" do
        record = Hologram.NativeRecord.from_parts(:nr, :point, true, x: 1, y: 2)
        assert :erlang.is_record(record, :nr, 3) == false
      end
    end

    test "raises ArgumentError if the size is above the small integer range" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :is_record, [{:point, 1}, :point, Integer.pow(2, 59)]}
    end

    test "raises ArgumentError if the size is below the small integer range" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :is_record, [{:point, 1}, :point, -Integer.pow(2, 59) - 1]}
    end

    test "raises ArgumentError if the second argument is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an atom"),
                   {:erlang, :is_record, [{:point, 1}, 1, 2]}
    end

    test "raises ArgumentError if the third argument is not an atom or an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not an integer"),
                   {:erlang, :is_record, [{:point, 1}, :point, 2.0]}
    end

    test "raises ArgumentError if both the second and third arguments are invalid" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([{2, "not an atom"}, {3, "not an integer"}]),
                   {:erlang, :is_record, [{:point, 1}, 1, 2.0]}
    end

    # OTP's error formatter blames an atom third argument too.
    test "raises ArgumentError if the second argument is not an atom and the third is an atom" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([{2, "not an atom"}, {3, "not an integer"}]),
                   {:erlang, :is_record, [{:point, 1}, 1, :point]}
    end

    test "error frame carries args and error_info" do
      module_or_tag = wrap_term(1)

      top_frame =
        try do
          :erlang.is_record({:point, 1}, module_or_tag, 2)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :is_record, [{:point, 1}, 1, 2], @erts_info}
    end
  end

  describe "is_reference/1" do
    test "reference" do
      assert :erlang.is_reference(make_ref()) == true
    end

    test "non-reference" do
      assert :erlang.is_reference(:abc) == false
    end
  end

  describe "is_tuple/1" do
    test "tuple" do
      assert :erlang.is_tuple({1, 2}) == true
    end

    test "non-tuple" do
      assert :erlang.is_tuple(:abc) == false
    end
  end

  describe "length/1" do
    test "returns the number of items in the list" do
      assert :erlang.length([1, 2]) == 2
    end

    test "raises ArgumentError if the argument is not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list"),
                   {:erlang, :length, [:abc]}
    end

    # A list has no length until it is walked to the end, and an improper one
    # has no end to reach.
    test "raises ArgumentError if the argument is an improper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list"),
                   {:erlang, :length, [[1 | 2]]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.length(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :length, [:abc], @erts_info}
    end
  end

  describe "link/1" do
    test "links the caller and the process with the PID" do
      pid = spawn_link(fn -> Process.sleep(:infinity) end)
      Process.unlink(pid)

      assert :erlang.link(pid) === true
      assert {:links, [pid]} == Process.info(self(), :links)
      assert {:links, [self()]} == Process.info(pid, :links)
    end

    test "makes one link when called twice" do
      pid = spawn(fn -> Process.sleep(:infinity) end)

      assert :erlang.link(pid) === true
      assert :erlang.link(pid) === true
      assert {:links, [pid]} == Process.info(self(), :links)
    end

    test "does nothing for the caller itself" do
      assert :erlang.link(self()) === true
      assert {:links, []} == Process.info(self(), :links)
    end

    test "raises ErlangError for a process that has ended" do
      {pid, monitor} = spawn_monitor(fn -> :ok end)
      assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}

      assert_error ErlangError, build_erlang_error_msg(":noproc"), {:erlang, :link, [pid]}
    end

    test "raises ErlangError for a PID of the client's node from another creation" do
      assert_error ErlangError,
                   build_erlang_error_msg(":noproc"),
                   {:erlang, :link, [remote_pid(node(), 7)]}
    end

    test "raises ErlangError for a port, also of the client's node from another creation, since the client has none open" do
      for port <- [closed_port(), other_creation_port()] do
        assert_error ErlangError,
                     build_erlang_error_msg(":noproc"),
                     {:erlang, :link, [port]}
      end
    end

    test "gives a caller that traps exits an EXIT message for a process that has ended" do
      {pid, monitor} = spawn_monitor(fn -> :ok end)
      assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}
      Process.flag(:trap_exit, true)

      assert :erlang.link(pid) === true
      assert_receive {:EXIT, ^pid, :noproc}
    end

    test "gives a caller that traps exits an EXIT message for a PID of the client's node from another creation" do
      pid = remote_pid(node(), 7)
      Process.flag(:trap_exit, true)

      assert :erlang.link(pid) === true
      assert_receive {:EXIT, ^pid, :noproc}
    end

    test "gives a caller that traps exits an EXIT message for a port, also of the client's node from another creation" do
      Process.flag(:trap_exit, true)

      for port <- [closed_port(), other_creation_port()] do
        assert :erlang.link(port) === true
        assert_receive {:EXIT, ^port, :noproc}
      end
    end

    test "gives a caller that traps exits an EXIT message for a process of another node" do
      pid = remote_pid()
      Process.flag(:trap_exit, true)

      assert :erlang.link(pid) === true
      assert_receive {:EXIT, ^pid, :noconnection}
    end

    test "ends the caller for a process of another node when it doesn't trap exits" do
      pid = remote_pid()

      # The signal reaches the caller after the call returns, so the caller waits for it.
      {caller, monitor} =
        spawn_monitor(fn ->
          :erlang.link(pid)
          Process.sleep(:infinity)
        end)

      assert_receive {:DOWN, ^monitor, :process, ^caller, :noconnection}
    end

    test "raises ArgumentError if the argument is not a pid or a port" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a pid or a port"),
                   {:erlang, :link, [:a]}
    end

    test "raises ArgumentError if the argument is a port of another node" do
      assert_error ArgumentError,
                   build_argument_error_msg(
                     1,
                     "the port identifier does not refer to an existing port"
                   ),
                   {:erlang, :link, [remote_port()]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:a)

      top_frame =
        try do
          :erlang.link(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :link, [:a], @erts_info}

      port = wrap_term(closed_port())

      noproc_frame =
        try do
          :erlang.link(port)
        catch
          :error, :noproc -> hd(wrap_term(__STACKTRACE__))
        end

      assert noproc_frame == {:erlang, :link, [closed_port()], @erts_info}
    end
  end

  describe "link/2" do
    @valid_options [[], [:priority], [:priority, :priority]]

    test "links the caller and the process with the PID, with each option" do
      for options <- @valid_options do
        pid = spawn(fn -> Process.sleep(:infinity) end)

        assert :erlang.link(pid, options) === true
        assert {:links, [pid]} == Process.info(self(), :links)
        assert {:links, [self()]} == Process.info(pid, :links)

        Process.unlink(pid)
      end
    end

    test "does nothing for the caller itself" do
      for options <- @valid_options do
        assert :erlang.link(self(), options) === true
      end

      assert {:links, []} == Process.info(self(), :links)
    end

    test "raises ErlangError for a process that has ended and a port" do
      {pid, monitor} = spawn_monitor(fn -> :ok end)
      assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}

      for target <- [pid, closed_port()], options <- @valid_options do
        assert_error ErlangError,
                     build_erlang_error_msg(":noproc"),
                     {:erlang, :link, [target, options]}
      end
    end

    test "gives a caller that traps exits an EXIT message for a process that has ended, a port and a process of another node" do
      {pid, monitor} = spawn_monitor(fn -> :ok end)
      assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}
      Process.flag(:trap_exit, true)

      for {target, reason} <- [
            {pid, :noproc},
            {closed_port(), :noproc},
            {remote_pid(), :noconnection}
          ],
          options <- @valid_options do
        assert :erlang.link(target, options) === true
        assert_receive {:EXIT, ^target, ^reason}
      end
    end

    test "priority puts the EXIT message of the caller's side ahead" do
      Process.flag(:trap_exit, true)

      # Each has the options of the caller's links, in order.
      for {option_lists, ahead?} <- [
            {[[:priority]], true},
            {[[]], false},
            {[[], [:priority]], true},
            {[[:priority], []], false},
            {[[:priority], nil], false}
          ] do
        pid = spawn(fn -> Process.sleep(:infinity) end)
        monitor = Process.monitor(pid)
        send(self(), :ordinary)

        for options <- option_lists do
          if options, do: :erlang.link(pid, options), else: :erlang.link(pid)
        end

        # The DOWN comes after the EXIT.
        Process.exit(pid, :b)
        assert_receive {:DOWN, ^monitor, :process, ^pid, :b}

        assert_priority_order({:EXIT, pid, :b}, :ordinary, ahead?)
      end
    end

    test "priority puts an immediate EXIT message ahead" do
      {pid, monitor} = spawn_monitor(fn -> :ok end)
      assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}
      Process.flag(:trap_exit, true)

      for {target, reason} <- [
            {pid, :noproc},
            {closed_port(), :noproc},
            {remote_pid(), :noconnection}
          ],
          {options, ahead?} <- [{[], false}, {[:priority], true}] do
        send(self(), :ordinary)
        :erlang.link(target, options)

        # The EXIT can take a moment, and the DOWN comes after it.
        type = if is_port(target), do: :port, else: :process
        monitor = :erlang.monitor(type, target)
        assert_receive {:DOWN, ^monitor, ^type, _item, ^reason}

        assert_priority_order({:EXIT, target, reason}, :ordinary, ahead?)
      end
    end

    test "raises ArgumentError if the first argument is not a pid or a port" do
      for options <- @valid_options do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not a pid or a port"),
                     {:erlang, :link, [:a, options]}
      end
    end

    test "raises ArgumentError if the first argument is a port of another node" do
      assert_error ArgumentError,
                   build_argument_error_msg(
                     1,
                     "the port identifier does not refer to an existing port"
                   ),
                   {:erlang, :link, [remote_port(), []]}
    end

    test "raises ArgumentError if an option is invalid" do
      for option <- [:a, 1, {:priority, true}] do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "invalid option in list"),
                     {:erlang, :link, [self(), [:priority, option]]}
      end
    end

    test "raises ArgumentError if the options are not a proper list" do
      for {options, text} <- [
            {:priority, "not a list"},
            {[:priority | :priority], "not a proper list"}
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(2, text),
                     {:erlang, :link, [self(), options]}
      end
    end

    test "checks the options before the first argument" do
      args = [:a, [:a]]

      assert link_error_frame(args) ==
               {:erlang, :link, args, [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
    end

    test "error frame carries the options for an invalid first argument and noproc" do
      for target <- [:a, closed_port()] do
        assert link_error_frame([target, []]) == {:erlang, :link, [target, []], @erts_info}
      end
    end

    defp link_error_frame(args) do
      apply(:erlang, :link, args)
    rescue
      _error -> hd(wrap_term(__STACKTRACE__))
    end
  end

  describe "list_to_atom/1" do
    test "empty list" do
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      assert :erlang.list_to_atom([]) == :""
    end

    test "ASCII characters" do
      # ~c"abc" = [97, 98, 99]
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      assert :erlang.list_to_atom([97, 98, 99]) == :abc
    end

    test "Unicode characters" do
      # ~c"全息图" = [20840, 24687, 22270]
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      assert :erlang.list_to_atom([20_840, 24_687, 22_270]) == :全息图
    end

    test "mixed ASCII and Unicode characters" do
      # ~c"aπb" = [97, 960, 98]
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      assert :erlang.list_to_atom([97, 960, 98]) == String.to_atom("aπb")
    end

    test "single character" do
      # ~c"a" = [97]
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      assert :erlang.list_to_atom([97]) == :a
    end

    test "raises ArgumentError if the argument is not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list"),
                   {:erlang, :list_to_atom, [:abc]}
    end

    test "raises ArgumentError if the argument is an improper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a proper list"),
                   {:erlang, :list_to_atom, [[97 | 98]]}
    end

    test "raises ArgumentError if list contains non-integer element" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list of characters"),
                   {:erlang, :list_to_atom, [[97, :x, 99]]}
    end

    test "raises ArgumentError if list contains invalid codepoint" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list of characters"),
                   {:erlang, :list_to_atom, [[-1]]}
    end

    test "raises ArgumentError if list contains a surrogate code point" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list of characters"),
                   {:erlang, :list_to_atom, [[0xD800]]}
    end

    test "raises ArgumentError if given a binary instead of a charlist" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list"),
                   {:erlang, :list_to_atom, ["abc"]}
    end

    test "raises ArgumentError if given chardata with nested list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list of characters"),
                   {:erlang, :list_to_atom, [[[97, 98], 99]]}
    end

    test "raises ArgumentError if given iolist containing binary" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list of characters"),
                   {:erlang, :list_to_atom, [[97, "bc"]]}
    end

    test "255 ASCII characters" do
      list = List.duplicate(?a, 255)

      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      result = :erlang.list_to_atom(list)

      assert Atom.to_charlist(result) == list
    end

    test "255 emoji" do
      list = List.duplicate(?😀, 255)

      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      result = :erlang.list_to_atom(list)

      assert Atom.to_charlist(result) == list
    end

    test "raises SystemLimitError if the list has 256 ASCII characters" do
      list = List.duplicate(?a, 256)

      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :list_to_atom, [list]}
    end

    test "raises SystemLimitError if the list has 256 emoji" do
      list = List.duplicate(?😀, 256)

      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :list_to_atom, [list]}
    end

    test "raises SystemLimitError if the list has 200,000 characters" do
      list = List.duplicate(?a, 200_000)

      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :list_to_atom, [list]}
    end

    test "raises ArgumentError if the 255th item is not a character" do
      list = List.duplicate(?a, 254) ++ [:x, ?a]

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list of characters"),
                   {:erlang, :list_to_atom, [list]}
    end

    test "raises SystemLimitError if the 256th item is not a character" do
      list = List.duplicate(?a, 255) ++ [:x, ?a]

      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :list_to_atom, [list]}
    end

    test "raises ArgumentError if an improper list has 255 characters before the tail" do
      list = List.duplicate(?a, 255) ++ ?a

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a proper list"),
                   {:erlang, :list_to_atom, [list]}
    end

    test "raises SystemLimitError if an improper list has 256 characters before the tail" do
      list = List.duplicate(?a, 256) ++ ?a

      assert_error SystemLimitError,
                   "a system limit has been reached",
                   {:erlang, :list_to_atom, [list]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
          :erlang.list_to_atom(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :list_to_atom, [:abc], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "list_to_binary/1" do
    test "empty list" do
      assert :erlang.list_to_binary([]) == <<>>
    end

    test "list of integers" do
      assert :erlang.list_to_binary([1, 2, 3]) == <<1, 2, 3>>
    end

    test "list of binaries" do
      assert :erlang.list_to_binary([<<1, 2>>, <<3, 4>>]) == <<1, 2, 3, 4>>
    end

    test "binary that isn't valid UTF-8, text already read, and text binary" do
      assert :erlang.list_to_binary([<<255, 254>>, "a"]) == <<255, 254, 97>>
    end

    test "bytes on both sides of a binary" do
      assert :erlang.list_to_binary([1, 2, <<3, 4>>, 5, 6]) == <<1, 2, 3, 4, 5, 6>>
    end

    test "bytes on both sides of a text binary" do
      assert :erlang.list_to_binary([97, "b", 99]) == "abc"
    end

    test "nested list" do
      assert :erlang.list_to_binary([[1, 2], [3, 4]]) == <<1, 2, 3, 4>>
    end

    test "bytes before, in and after a nested list" do
      assert :erlang.list_to_binary([1, [2, 3], 4]) == <<1, 2, 3, 4>>
    end

    test "deeply nested list" do
      assert :erlang.list_to_binary([[1, [2, [3, [4]]]]]) == <<1, 2, 3, 4>>
    end

    test "improper list with binary tail" do
      assert :erlang.list_to_binary([1 | <<2, 3>>]) == <<1, 2, 3>>
    end

    test "nested improper list with binary tail inside a proper list" do
      assert :erlang.list_to_binary([1, [2 | <<3>>], 4]) == <<1, 2, 3, 4>>
    end

    test "nested improper list with list tail" do
      fragment = [<<"0">> | <<"1">>]
      iodata = [<<"2022">> | [45 | [fragment | [45 | fragment]]]]

      assert :erlang.list_to_binary(iodata) == "2022-01-01"
    end

    test "mixed integers and binaries (iolist from doc example)" do
      bin1 = <<1, 2, 3>>
      bin2 = <<4, 5>>
      bin3 = <<6>>

      assert :erlang.list_to_binary([bin1, 1, [2, 3, bin2], 4 | bin3]) ==
               <<1, 2, 3, 1, 2, 3, 4, 5, 4, 6>>
    end

    test "list with empty sublists" do
      assert :erlang.list_to_binary([[], [], []]) == <<>>
    end

    test "boundary values 0 and 255" do
      assert :erlang.list_to_binary([0, 255]) == <<0, 255>>
    end

    test "raises ArgumentError if the argument is not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iolist term"),
                   {:erlang, :list_to_binary, [:abc]}
    end

    test "raises ArgumentError if the argument is a binary" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iolist term"),
                   {:erlang, :list_to_binary, ["abc"]}
    end

    test "raises ArgumentError if list contains an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iolist term"),
                   {:erlang, :list_to_binary, [[:abc]]}
    end

    test "raises ArgumentError if list contains a float" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iolist term"),
                   {:erlang, :list_to_binary, [[1.0]]}
    end

    test "raises ArgumentError if list contains an integer greater than 255" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iolist term"),
                   {:erlang, :list_to_binary, [[256]]}
    end

    test "raises ArgumentError if list contains a negative integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iolist term"),
                   {:erlang, :list_to_binary, [[-1]]}
    end

    test "raises ArgumentError if improper list has a non-binary tail" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iolist term"),
                   {:erlang, :list_to_binary, [[1, 2 | :abc]]}
    end

    test "raises ArgumentError if list contains a non-byte-aligned bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iolist term"),
                   {:erlang, :list_to_binary, [[<<1::3>>]]}
    end

    test "deeply nested iolist" do
      expected = :binary.copy(<<1>>, @deep_nesting) <> <<3>> <> :binary.copy(<<2>>, @deep_nesting)

      iolist = deep_iolist([3])

      assert :erlang.list_to_binary(iolist) == expected
    end

    test "raises ArgumentError if a deeply nested iolist has an invalid byte at the bottom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iolist term"),
                   {:erlang, :list_to_binary, [deep_iolist([256])]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.list_to_binary(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :list_to_binary, [:abc], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "list_to_bitstring/1" do
    test "empty list" do
      assert :erlang.list_to_bitstring([]) == <<>>
    end

    test "nested list of integers and binaries" do
      assert :erlang.list_to_bitstring([1, [<<2, 3>>, 4]]) == <<1, 2, 3, 4>>
    end

    test "bitstrings with leftover bits" do
      assert :erlang.list_to_bitstring([<<0b101::3>>, 255, <<0b01::2>>]) ==
               <<0b1011111111101::13>>
    end

    test "bitstring with leftover bits between bytes" do
      assert :erlang.list_to_bitstring([1, 2, <<0b101::3>>, 3, 4]) ==
               <<1, 2, 0b101::3, 3, 4>>
    end

    test "bitstrings with leftover bits, text already read" do
      assert :erlang.list_to_bitstring([<<0b0100::4>>, <<0b0100::4>>]) == "D"
    end

    test "improper list with a bitstring tail" do
      assert :erlang.list_to_bitstring([255 | <<0b10::2>>]) == <<0b1111111110::10>>
    end

    test "nested improper list with a bitstring tail inside a proper list" do
      assert :erlang.list_to_bitstring([[<<1::1>> | <<0b01::2>>], 255]) == <<0b10111111111::11>>
    end

    test "deeply nested list" do
      expected = :binary.copy(<<1>>, @deep_nesting) <> <<3>> <> :binary.copy(<<2>>, @deep_nesting)

      iolist = deep_iolist([3])

      assert :erlang.list_to_bitstring(iolist) == expected
    end

    test "raises ArgumentError if the argument is not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a bitstring list"),
                   {:erlang, :list_to_bitstring, [:abc]}
    end

    test "raises ArgumentError if the argument is a binary" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a bitstring list"),
                   {:erlang, :list_to_bitstring, ["abc"]}
    end

    test "raises ArgumentError if list contains an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a bitstring list"),
                   {:erlang, :list_to_bitstring, [[:abc]]}
    end

    test "raises ArgumentError if list contains an integer greater than 255" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a bitstring list"),
                   {:erlang, :list_to_bitstring, [[256]]}
    end

    test "raises ArgumentError if list contains a negative integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a bitstring list"),
                   {:erlang, :list_to_bitstring, [[-1]]}
    end

    test "raises ArgumentError if improper list has a non-bitstring tail" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a bitstring list"),
                   {:erlang, :list_to_bitstring, [[1 | 2]]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.list_to_bitstring(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :list_to_bitstring, [:abc], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "list_to_existing_atom/1" do
    test "returns an atom that exists" do
      assert :erlang.list_to_existing_atom(~c"abc") == :abc
    end

    test "raises ArgumentError if the atom doesn't exist, and doesn't make it" do
      # No atom has the name of a new reference.
      list = :erlang.ref_to_list(make_ref())

      for _attempt <- 1..2 do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not an already existing atom"),
                     {:erlang, :list_to_existing_atom, [list]}
      end
    end

    test "raises ArgumentError if the argument is not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list"),
                   {:erlang, :list_to_existing_atom, [:abc]}
    end

    test "raises ArgumentError if the argument is an improper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a proper list"),
                   {:erlang, :list_to_existing_atom, [[?a | ?b]]}
    end

    test "error frame carries args and error_info" do
      # No atom has the name of a new reference.
      list = :erlang.ref_to_list(make_ref())

      top_frame =
        try do
          :erlang.list_to_existing_atom(list)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :list_to_existing_atom, [list],
                [error_info: %{module: :erl_erts_errors}]}
    end

    test "raises ArgumentError if list contains a surrogate code point" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list of characters"),
                   {:erlang, :list_to_existing_atom, [[0xD800]]}
    end

    test "raises ArgumentError if the list has 256 characters" do
      list = List.duplicate(?a, 256)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an already existing atom"),
                   {:erlang, :list_to_existing_atom, [list]}
    end
  end

  describe "list_to_float/1" do
    test "positive float without sign in decimal notation" do
      # ~c"1.23" = [49, 46, 50, 51]
      assert :erlang.list_to_float([49, 46, 50, 51]) == 1.23
    end

    test "positive float with sign in decimal notation" do
      # ~c"+1.23" = [43, 49, 46, 50, 51]
      assert :erlang.list_to_float([43, 49, 46, 50, 51]) == 1.23
    end

    test "negative float in decimal notation" do
      # ~c"-1.23" = [45, 49, 46, 50, 51]
      assert :erlang.list_to_float([45, 49, 46, 50, 51]) == -1.23
    end

    test "unsigned zero float in decimal notation" do
      # ~c"0.0" = [48, 46, 48]
      assert :erlang.list_to_float([48, 46, 48]) === 0.0
    end

    test "signed positive zero float in decimal notation" do
      # ~c"+0.0" = [43, 48, 46, 48]
      assert :erlang.list_to_float([43, 48, 46, 48]) === +0.0
    end

    test "signed negative zero float in decimal notation" do
      # ~c"-0.0" = [45, 48, 46, 48]
      assert :erlang.list_to_float([45, 48, 46, 48]) === -0.0
    end

    test "positive float in scientific notation" do
      # ~c"1.23456e+3" = [49, 46, 50, 51, 52, 53, 54, 101, 43, 51]
      assert :erlang.list_to_float([49, 46, 50, 51, 52, 53, 54, 101, 43, 51]) == 1234.56
    end

    test "negative float in scientific notation" do
      # ~c"-1.23456e+3" = [45, 49, 46, 50, 51, 52, 53, 54, 101, 43, 51]
      assert :erlang.list_to_float([45, 49, 46, 50, 51, 52, 53, 54, 101, 43, 51]) == -1234.56
    end

    test "unsigned zero float in scientific notation" do
      # ~c"0.0e+1" = [48, 46, 48, 101, 43, 49]
      assert :erlang.list_to_float([48, 46, 48, 101, 43, 49]) === 0.0
    end

    test "signed positive zero float in scientific notation" do
      # ~c"+0.0e+1" = [43, 48, 46, 48, 101, 43, 49]
      assert :erlang.list_to_float([43, 48, 46, 48, 101, 43, 49]) === +0.0
    end

    test "signed negative zero float in scientific notation" do
      # ~c"-0.0e+1" = [45, 48, 46, 48, 101, 43, 49]
      assert :erlang.list_to_float([45, 48, 46, 48, 101, 43, 49]) === -0.0
    end

    test "with leading zeros" do
      # ~c"00012.34" = [48, 48, 48, 49, 50, 46, 51, 52]
      assert :erlang.list_to_float([48, 48, 48, 49, 50, 46, 51, 52]) == 12.34
    end

    test "uppercase scientific notation" do
      # ~c"1.23456E3" = [49, 46, 50, 51, 52, 53, 54, 69, 51]
      assert :erlang.list_to_float([49, 46, 50, 51, 52, 53, 54, 69, 51]) == 1234.56
    end

    test "negative exponent" do
      # ~c"1.23e-3" = [49, 46, 50, 51, 101, 45, 51]
      assert :erlang.list_to_float([49, 46, 50, 51, 101, 45, 51]) == 0.00123
    end

    test "raises ArgumentError if the argument is not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list"),
                   {:erlang, :list_to_float, [:abc]}
    end

    test "raises ArgumentError if the argument is an improper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list"),
                   {:erlang, :list_to_float, [[49, 46 | 50]]}
    end

    test "raises ArgumentError if list contains non-integer element" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [[49, :abc, 51]]}
    end

    test "positive integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [[49, 50, 51]]}
    end

    test "negative integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [[45, 49, 50, 51]]}
    end

    test "zero integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [[48]]}
    end

    test "with underscore" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [[49, 95, 48, 48, 48, 46, 53]]}
    end

    test "invalid float format" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [[49, 50, 46, 51, 46, 52]]}
    end

    test "non-numeric text" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [[97, 98, 99]]}
    end

    test "empty input" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [[]]}
    end

    test "decimal point only" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [[46]]}
    end

    test "with leading dot" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [[46, 53]]}
    end

    test "with trailing dot" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [[53, 46]]}
    end

    test "scientific notation without the fractional part" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [[51, 101, 49, 48]]}
    end

    test "with trailing exponent marker" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [[50, 101]]}
    end

    test "with leading whitespace" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [[32, 49, 50, 46, 51]]}
    end

    test "with trailing whitespace" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [[49, 50, 46, 51, 32]]}
    end

    test "with multiple exponent markers" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [[49, 101, 50, 101, 51]]}
    end

    test "Infinity text" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [[73, 110, 102, 105, 110, 105, 116, 121]]}
    end

    test "hex-style JS float" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [[48, 120, 49, 46, 102, 112, 50]]}
    end

    test "positive text above the max float" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [~c"1.0e400"]}
    end

    test "negative text above the max float" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [~c"-1.0e400"]}
    end

    test "float that rounds past the max float" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [~c"1.7976931348623159e308"]}
    end

    # Boundary check, passes without the overflow fix: the text just below overflow gives the max float.
    test "float that rounds to the max float" do
      assert :erlang.list_to_float(~c"1.7976931348623158e308") == 1.797_693_134_862_315_7e308
    end

    test "with trailing NUL" do
      assert :erlang.list_to_float([49, 46, 53, 101, 51, 0]) == 1500.0
    end

    test "with text after a NUL" do
      assert :erlang.list_to_float([49, 46, 53, 0, 120]) == 1.5
    end

    test "with the highest byte after a NUL" do
      assert :erlang.list_to_float([49, 46, 53, 0, 255]) == 1.5
    end

    # Boundary check, passes without the NUL fix: a leading NUL leaves no text to read.
    test "with leading NUL" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [[0, 49, 46, 53]]}
    end

    # Boundary check, passes without the NUL fix: the text after the NUL isn't joined to the text before it.
    test "with a NUL inside the float" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [[49, 0, 46, 53]]}
    end

    # Boundary check, passes without the NUL fix: the codes after the NUL are checked too.
    test "with a code above 255 after a NUL" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [[49, 46, 53, 0, 256]]}
    end

    # Boundary check, passes without the NUL fix: the codes after the NUL are checked too.
    test "with a negative code after a NUL" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [[49, 46, 53, 0, -1]]}
    end

    test "with a code that wraps around to a digit in 16 bits" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [[65_585, 46, 53]]}
    end

    test "with comma as the decimal point" do
      assert :erlang.list_to_float(~c"1,5") == 1.5
    end

    test "with comma as the decimal point and an exponent" do
      assert :erlang.list_to_float(~c"1,5e3") == 1500.0
    end

    test "with comma as the decimal point in a negative float" do
      assert :erlang.list_to_float(~c"-1,5") == -1.5
    end

    # Boundary check, passes without the comma fix: only one decimal point is taken.
    test "with a dot after a comma" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [~c"1,5.2"]}
    end

    # Boundary check, passes without the comma fix: only one decimal point is taken.
    test "with a comma after a dot" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [~c"1.5,2"]}
    end

    # Boundary check, passes without the comma fix: the decimal part can't be empty.
    test "with no digits after a comma" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a float"),
                   {:erlang, :list_to_float, [~c"1,"]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.list_to_float(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :list_to_float, [:abc], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "list_to_pid/1" do
    test "valid textual representation of PID" do
      assert :erlang.list_to_pid(~c"<0.11.222>") == pid("0.11.222")
    end

    test "textual representation of the init process PID" do
      assert :erlang.list_to_pid(~c"<0.0.0>") == pid("0.0.0")
    end

    test "largest numbers" do
      pid = :erlang.list_to_pid(~c"<0.268435455.4294967295>")

      assert :erlang.pid_to_list(pid) == ~c"<0.268435455.4294967295>"
    end

    test "numbers that wrap around at 64 bits" do
      assert :erlang.list_to_pid(~c"<0.18446744073709551627.18446744073709551838>") ==
               pid("0.11.222")
    end

    test "local incarnation ID that wraps around at 64 bits" do
      assert :erlang.list_to_pid(~c"<18446744073709551616.11.222>") == pid("0.11.222")
    end

    test "64 characters" do
      zeros = String.duplicate("0", 54)

      assert :erlang.list_to_pid(~c"<0.11.#{zeros}222>") == pid("0.11.222")
    end

    test "too large ID" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a pid"),
                   {:erlang, :list_to_pid, [~c"<0.268435456.222>"]}
    end

    test "too large serial" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a pid"),
                   {:erlang, :list_to_pid, [~c"<0.11.4294967296>"]}
    end

    test "over 64 characters" do
      zeros = String.duplicate("0", 55)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a pid"),
                   {:erlang, :list_to_pid, [~c"<0.11.#{zeros}222>"]}
    end

    test "non-existent local incarnation ID" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a pid"),
                   {:erlang, :list_to_pid, [~c"<999.11.222>"]}
    end

    test "invalid textual representation of PID" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a pid"),
                   {:erlang, :list_to_pid, [~c"<0.11>"]}
    end

    test "not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list"),
                   {:erlang, :list_to_pid, [123]}
    end

    test "improper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list"),
                   {:erlang, :list_to_pid, [[?<, ?0, ?., ?1, ?., ?2 | ?>]]}
    end

    test "a list that contains a non-integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a pid"),
                   {:erlang, :list_to_pid, [[60, :abc, 46]]}
    end

    test "a list that contains an invalid codepoint" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a pid"),
                   {:erlang, :list_to_pid, [[60, 255, 46]]}
    end

    test "a list that contains a surrogate" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a pid"),
                   {:erlang, :list_to_pid, [[60, 0xD800, 46]]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.list_to_pid(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :list_to_pid, [:abc], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "list_to_port/1" do
    test "valid textual representation of port" do
      # The port/1 helper calls list_to_port/1 itself, so the expected port is decoded instead.
      port = :erlang.binary_to_term(<<131, 120, 119, 13, "nonode@nohost", 11::64, 0::32>>)

      assert :erlang.list_to_port(~c"#Port<0.11>") == port
    end

    test "ID over 2^53" do
      port = :erlang.list_to_port(~c"#Port<0.9007199254740993>")

      assert :erlang.port_to_list(port) == ~c"#Port<0.9007199254740993>"
    end

    test "largest ID" do
      port = :erlang.list_to_port(~c"#Port<0.1152921504606846975>")

      assert :erlang.port_to_list(port) == ~c"#Port<0.1152921504606846975>"
    end

    test "ID that wraps around at 64 bits" do
      assert :erlang.list_to_port(~c"#Port<0.18446744073709551621>") == port("0.5")
    end

    test "local incarnation ID that wraps around at 32 bits" do
      assert :erlang.list_to_port(~c"#Port<4294967296.5>") == port("0.5")
    end

    test "38 characters" do
      zeros = String.duplicate("0", 28)

      assert :erlang.list_to_port(~c"#Port<0.#{zeros}5>") == port("0.5")
    end

    test "over 38 characters" do
      zeros = String.duplicate("0", 29)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a port"),
                   {:erlang, :list_to_port, [~c"#Port<0.#{zeros}5>"]}
    end

    test "too large ID" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a port"),
                   {:erlang, :list_to_port, [~c"#Port<0.1152921504606846976>"]}
    end

    test "non-existent local incarnation ID" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a port"),
                   {:erlang, :list_to_port, [~c"#Port<999.5>"]}
    end

    test "invalid textual representation of port" do
      for text <- [
            ~c"",
            ~c"#Port<0>",
            ~c"#Port<0.>",
            ~c"#Port<.5>",
            ~c"#Port<0.5.6>",
            ~c"#Port<0.-5>",
            ~c"#Port<0.5",
            ~c"#Port<0.5>x",
            ~c"x#Port<0.5>",
            ~c"#port<0.5>"
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not a textual representation of a port"),
                     {:erlang, :list_to_port, [text]}
      end
    end

    test "not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list"),
                   {:erlang, :list_to_port, [123]}
    end

    test "improper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list"),
                   {:erlang, :list_to_port, [[?#, ?P | ?o]]}
    end

    test "a list that contains a non-integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a port"),
                   {:erlang, :list_to_port, [[35, :abc, 80]]}
    end

    test "a list that contains an invalid codepoint" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a port"),
                   {:erlang, :list_to_port, [[35, 255, 80]]}
    end

    test "a list that contains a surrogate" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a port"),
                   {:erlang, :list_to_port, [[35, 0xD800, 80]]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.list_to_port(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :list_to_port, [:abc], @erts_info}
    end
  end

  describe "list_to_ref/1" do
    test "valid textual representation of reference for local node" do
      assert :erlang.list_to_ref(~c"#Ref<0.2.1.3>") == ref("0.2.1.3")
    end

    test "largest numbers" do
      ref = :erlang.list_to_ref(~c"#Ref<0.4294967295.4294901761.262143>")

      assert :erlang.ref_to_list(ref) == ~c"#Ref<0.4294967295.4294901761.262143>"
    end

    test "largest first number after the node" do
      ref = :erlang.list_to_ref(~c"#Ref<0.4294967295.1.3>")

      assert :erlang.ref_to_list(ref) == ~c"#Ref<0.4294967295.1.3>"
    end

    test "numbers that wrap around at 64 bits" do
      assert :erlang.list_to_ref(~c"#Ref<0.18446744073709551618.1.3>") == ref("0.2.1.3")
    end

    test "local incarnation ID that wraps around at 64 bits" do
      assert :erlang.list_to_ref(~c"#Ref<18446744073709551616.2.1.3>") == ref("0.2.1.3")
    end

    test "reads back what ref_to_list/1 writes for a reference with the largest numbers" do
      ref = build_ref(:nonode@nohost, 0, [262_143, 4_294_901_761, 4_294_967_295])

      text = :erlang.ref_to_list(ref)

      assert :erlang.list_to_ref(text) == ref
    end

    test "71 characters" do
      zeros = String.duplicate("0", 58)

      assert :erlang.list_to_ref(~c"#Ref<0.2.1.#{zeros}3>") == ref("0.2.1.3")
    end

    test "too large first number after the node" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a reference"),
                   {:erlang, :list_to_ref, [~c"#Ref<0.4294967296.1.3>"]}
    end

    test "too large second number after the node" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a reference"),
                   {:erlang, :list_to_ref, [~c"#Ref<0.1.4294967296.3>"]}
    end

    test "too large third number after the node" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a reference"),
                   {:erlang, :list_to_ref, [~c"#Ref<0.2.1.4294967296>"]}
    end

    test "own reference with a last number over 18 bits" do
      for text <- [
            ~c"#Ref<0.2.1.262144>",
            ~c"#Ref<0.2.1.4294967295>",
            ~c"#Ref<0.11.10.9.0.262144>"
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not a textual representation of a reference"),
                     {:erlang, :list_to_ref, [text]}
      end
    end

    # The JS test uses the client's scheduler count, which is 1.
    test "own reference with a scheduler ID over the scheduler count" do
      scheduler_id = :erlang.system_info(:schedulers) + 1

      # The scheduler ID is the low 16 bits of the number before the last one.
      for text <- [
            ~c"#Ref<0.1.#{scheduler_id}.3>",
            ~c"#Ref<0.1.4294967295.3>",
            ~c"#Ref<0.1.#{0xFFFF0000 + scheduler_id}.3>",
            ~c"#Ref<0.11.10.9.#{scheduler_id}.7>"
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not a textual representation of a reference"),
                     {:erlang, :list_to_ref, [text]}
      end
    end

    test "over 71 characters" do
      zeros = String.duplicate("0", 59)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a reference"),
                   {:erlang, :list_to_ref, [~c"#Ref<0.2.1.#{zeros}3>"]}
    end

    test "own reference with 5 ID words keeps the first 3 of them" do
      assert :erlang.list_to_ref(~c"#Ref<0.11.10.9.0.7>") == ref("0.9.0.7")
    end

    test "own reference with 1, 2 or 4 ID words" do
      for text <- [~c"#Ref<0.7>", ~c"#Ref<0.8.7>", ~c"#Ref<0.10.9.0.7>"] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not a textual representation of a reference"),
                     {:erlang, :list_to_ref, [text]}
      end
    end

    test "too many numbers" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a reference"),
                   {:erlang, :list_to_ref, [~c"#Ref<0.1.2.3.4.5.6>"]}
    end

    test "invalid textual representation of reference (missing parts)" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a reference"),
                   {:erlang, :list_to_ref, [~c"#Ref<0>"]}
    end

    test "non-existent local incarnation ID" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a reference"),
                   {:erlang, :list_to_ref, [~c"#Ref<999.1.2.3>"]}
    end

    test "not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list"),
                   {:erlang, :list_to_ref, [123]}
    end

    test "not a proper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list"),
                   {:erlang, :list_to_ref, [[123 | 124]]}
    end

    test "a list that contains a non-integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a reference"),
                   # 36 = $, 82 = R
                   {:erlang, :list_to_ref, [[36, :abc, 82]]}
    end

    test "a list that contains an invalid codepoint" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a reference"),
                   # 36 = $, 82 = R
                   {:erlang, :list_to_ref, [[36, 255, 82]]}
    end

    test "a list that contains a surrogate" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a textual representation of a reference"),
                   # 36 = $, 82 = R
                   {:erlang, :list_to_ref, [[36, 0xD800, 82]]}
    end
  end

  describe "list_to_tuple/1" do
    test "non-empty list" do
      assert :erlang.list_to_tuple([1, 2, 3]) == {1, 2, 3}
    end

    test "empty list" do
      assert :erlang.list_to_tuple([]) == {}
    end

    test "raises ArgumentError if the argument is not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list"),
                   {:erlang, :list_to_tuple, [:abc]}
    end

    test "raises ArgumentError if the argument is an improper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list"),
                   {:erlang, :list_to_tuple, [[1, 2 | 3]]}
    end

    test "accepts a list as long as the max tuple size" do
      list = :lists.duplicate(16_777_215, :a)

      assert tuple_size(:erlang.list_to_tuple(list)) == 16_777_215
    end

    test "raises ArgumentError if the list is longer than the max tuple size" do
      list = :lists.duplicate(16_777_216, :a)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list"),
                   {:erlang, :list_to_tuple, [list]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.list_to_tuple(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :list_to_tuple, [:abc], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "localtime/0" do
    test "returns a tuple with date and time" do
      assert {{year, month, day}, {hour, minute, second}} = :erlang.localtime()

      assert year in 1970..2100
      assert month in 1..12
      assert day in 1..31
      assert hour in 0..23
      assert minute in 0..59
      assert second in 0..59
    end
  end

  describe "loaded/0" do
    test "lists the loaded modules" do
      load_module(:erlang_test_loaded_1)

      assert [:erlang, :lists, :erlang_test_loaded_1] -- :erlang.loaded() == []
    end

    test "lists a module with current and old code once" do
      load_module(:erlang_test_loaded_2)
      load_module(:erlang_test_loaded_2)

      assert Enum.count(:erlang.loaded(), &(&1 == :erlang_test_loaded_2)) == 1
    end

    test "lists a deleted module with old code" do
      load_module(:erlang_test_loaded_3)
      :erlang.delete_module(:erlang_test_loaded_3)

      assert :erlang_test_loaded_3 in :erlang.loaded()
    end

    test "doesn't list a module that isn't loaded" do
      refute :erlang_test_not_loaded in :erlang.loaded()
    end
  end

  describe "localtime_to_universaltime/2" do
    test "raises ArgumentError if the year is below 1902" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid local time"),
                   {:erlang, :localtime_to_universaltime,
                    [{{1901, 12, 31}, {23, 59, 59}}, :undefined]}
    end

    test "raises ArgumentError if the year is above 2147483646" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid local time"),
                   {:erlang, :localtime_to_universaltime,
                    [{{2_147_483_647, 1, 1}, {0, 0, 0}}, :undefined]}
    end

    test "raises ArgumentError if the month is out of range" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid local time"),
                   {:erlang, :localtime_to_universaltime,
                    [{{2023, 13, 1}, {0, 0, 0}}, :undefined]}
    end

    test "raises ArgumentError if the day doesn't exist" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid local time"),
                   {:erlang, :localtime_to_universaltime,
                    [{{2023, 2, 29}, {0, 0, 0}}, :undefined]}
    end

    test "raises ArgumentError if the hour is 24" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid local time"),
                   {:erlang, :localtime_to_universaltime,
                    [{{2023, 1, 1}, {24, 0, 0}}, :undefined]}
    end

    test "raises ArgumentError if the minute is 60" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid local time"),
                   {:erlang, :localtime_to_universaltime,
                    [{{2023, 1, 1}, {0, 60, 0}}, :undefined]}
    end

    test "raises ArgumentError if the second is 60" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid local time"),
                   {:erlang, :localtime_to_universaltime,
                    [{{2023, 1, 1}, {0, 0, 60}}, :undefined]}
    end

    test "raises ArgumentError if the first argument is not a tuple" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid local time"),
                   {:erlang, :localtime_to_universaltime, [:a, :undefined]}
    end

    test "raises ArgumentError if the first argument has the wrong shape" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid local time"),
                   {:erlang, :localtime_to_universaltime, [{{2023, 1, 1}}, :undefined]}
    end

    test "raises ArgumentError if the date has the wrong shape" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid local time"),
                   {:erlang, :localtime_to_universaltime, [{{2023, 1}, {0, 0, 0}}, :undefined]}
    end

    test "raises ArgumentError if the time has the wrong shape" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid local time"),
                   {:erlang, :localtime_to_universaltime, [{{2023, 1, 1}, {0, 0}}, :undefined]}
    end

    test "raises ArgumentError if an element is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid local time"),
                   {:erlang, :localtime_to_universaltime,
                    [{{2023, 1, 1}, {0, 0, 1.0}}, :undefined]}
    end

    test "raises ArgumentError if the flag is a different atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not 'true', 'false', or 'undefined'"),
                   {:erlang, :localtime_to_universaltime, [{{2026, 7, 15}, {12, 0, 0}}, nil]}
    end

    test "raises ArgumentError if the flag is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not 'true', 'false', or 'undefined'"),
                   {:erlang, :localtime_to_universaltime, [{{2026, 7, 15}, {12, 0, 0}}, 1]}
    end

    test "raises ArgumentError if both arguments are invalid" do
      assert_error ArgumentError,
                   "errors were found at the given arguments:\n\n  * 1st argument: not a valid local time\n  * 2nd argument: not 'true', 'false', or 'undefined'\n",
                   {:erlang, :localtime_to_universaltime, [:a, :b]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:a)

      top_frame =
        try do
          :erlang.localtime_to_universaltime(arg, :b)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :localtime_to_universaltime, [:a, :b], @erts_info}
    end
  end

  describe "make_fun/3" do
    test "creates a function capture from an Elixir module function with no args" do
      assert :erlang.make_fun(Module1, :fun_0, 0) == (&Module1.fun_0/0)
    end

    test "creates a function capture from an Elixir module function with a single arg" do
      assert :erlang.make_fun(Module1, :fun_1, 1) == (&Module1.fun_1/1)
    end

    test "creates a function capture from an Elixir module function with multiple args" do
      assert :erlang.make_fun(Module1, :fun_2, 2) == (&Module1.fun_2/2)
    end

    test "creates a function capture from an Erlang module function" do
      assert :erlang.make_fun(:erlang, :+, 2) == (&:erlang.+/2)
    end

    test "creates a function capture with maximum arity 255" do
      result = :erlang.make_fun(Module1, :fun_0, 255)

      assert is_function(result, 255)
    end

    test "creates a function capture for a non-existent module" do
      result = :erlang.make_fun(NonExistentModule, :some_fun, 1)

      assert is_function(result, 1)
    end

    test "creates a function capture for a non-existent function" do
      result = :erlang.make_fun(Module1, :nonexistent_fun, 1)

      assert is_function(result, 1)
    end

    test "creates a function capture for a non-matching arity" do
      result = :erlang.make_fun(Module1, :fun_1, 2)

      assert is_function(result, 2)
    end

    test "raises ArgumentError if the first argument is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom"),
                   {:erlang, :make_fun, [123, :fun_0, 0]}
    end

    test "raises ArgumentError if the second argument is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an atom"),
                   {:erlang, :make_fun, [Module1, 123, 0]}
    end

    test "raises ArgumentError if the third argument is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not an integer"),
                   {:erlang, :make_fun, [Module1, :fun_0, 2.0]}
    end

    test "raises ArgumentError if the third argument is a negative integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "out of range"),
                   {:erlang, :make_fun, [Module1, :fun_0, -1]}
    end

    test "raises ArgumentError if the third argument exceeds maximum arity" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :make_fun, [Module1, :fun_0, 256]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.make_fun(arg, :f, -1)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :make_fun, [1, :f, -1], @erts_info}
    end
  end

  describe "make_ref/0" do
    test "returns a reference" do
      result = :erlang.make_ref()

      assert is_reference(result)
    end

    test "consecutive calls return unique references" do
      ref1 = :erlang.make_ref()
      ref2 = :erlang.make_ref()

      assert ref1 != ref2
    end
  end

  describe "make_tuple/2" do
    test "creates tuple of the given size with all elements set to the given value" do
      assert :erlang.make_tuple(3, :a) === {:a, :a, :a}
    end

    test "creates an empty tuple when arity is zero" do
      assert :erlang.make_tuple(0, :a) === {}
    end

    test "raises ArgumentError when arity is negative" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "out of range"),
                   {:erlang, :make_tuple, [-1, :a]}
    end

    test "raises ArgumentError when arity is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "out of range"),
                   {:erlang, :make_tuple, [2.0, :a]}
    end

    test "raises ArgumentError when arity is one past the max tuple size" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "out of range"),
                   {:erlang, :make_tuple, [16_777_216, :a]}
    end

    test "raises ArgumentError when arity is past the max JavaScript array length" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "out of range"),
                   {:erlang, :make_tuple, [10_000_000_000_000, :a]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:a)

      top_frame =
        try do
          :erlang.make_tuple(arg, :x)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :make_tuple, [:a, :x], @erts_info}
    end
  end

  describe "make_tuple/3" do
    test "creates tuple with all elements set to the default value when there are no pairs" do
      assert :erlang.make_tuple(3, :a, []) === {:a, :a, :a}
    end

    test "sets the elements at the given positions" do
      assert :erlang.make_tuple(3, :a, [{3, :c}, {1, :b}]) === {:b, :a, :c}
    end

    test "uses the last pair when a position is repeated" do
      assert :erlang.make_tuple(3, :a, [{2, :b}, {2, :c}]) === {:a, :c, :a}
    end

    test "creates an empty tuple when arity is zero" do
      assert :erlang.make_tuple(0, :a, []) === {}
    end

    test "raises ArgumentError when arity is negative" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "out of range"),
                   {:erlang, :make_tuple, [-1, :a, []]}
    end

    test "raises ArgumentError when arity is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an integer"),
                   {:erlang, :make_tuple, [2.0, :a, []]}
    end

    test "raises ArgumentError when arity is one past the max tuple size" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid option in list"),
                   {:erlang, :make_tuple, [16_777_216, :a, []]}
    end

    test "raises ArgumentError when the third argument is not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a list"),
                   {:erlang, :make_tuple, [3, :a, :b]}
    end

    test "raises ArgumentError when the third argument is an improper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a proper list"),
                   {:erlang, :make_tuple, [3, :a, [{1, :b} | :c]]}
    end

    test "raises ArgumentError when a list item is not a tuple" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid option in list"),
                   {:erlang, :make_tuple, [3, :a, [:b]]}
    end

    test "raises ArgumentError when a list item is not a pair" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid option in list"),
                   {:erlang, :make_tuple, [3, :a, [{1, :b, :c}]]}
    end

    test "raises ArgumentError when a position is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid option in list"),
                   {:erlang, :make_tuple, [3, :a, [{1.0, :b}]]}
    end

    test "raises ArgumentError when a position is zero" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid option in list"),
                   {:erlang, :make_tuple, [3, :a, [{0, :b}]]}
    end

    test "raises ArgumentError when a position is one past the arity" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid option in list"),
                   {:erlang, :make_tuple, [3, :a, [{4, :b}]]}
    end

    test "raises ArgumentError when a position is given for arity zero" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid option in list"),
                   {:erlang, :make_tuple, [0, :a, [{1, :b}]]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:a)

      top_frame =
        try do
          :erlang.make_tuple(arg, :x, [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :make_tuple, [:a, :x, []], @erts_info}
    end
  end

  describe "map_get/2" do
    test "returns the value associated with the given key if map contains the key" do
      assert :erlang.map_get(:b, %{a: 1, b: 2}) == 2
    end

    test "raises BadMapError if the second argument is not a map" do
      assert_error BadMapError, build_bad_map_error_msg(1), {:erlang, :map_get, [:a, 1]}
    end

    test "raises KeyError if the map doesn't contain the given key" do
      assert_error KeyError, build_key_error_msg(:a, %{}), {:erlang, :map_get, [:a, %{}]}
    end

    test "error frame carries args and error_info" do
      map = wrap_term(:b)

      top_frame =
        try do
          :erlang.map_get(:a, map)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :map_get, [:a, :b], @erts_info}
    end

    test "error frame carries args and error_info for a missing key" do
      map = wrap_term(%{b: 2})

      top_frame =
        try do
          :erlang.map_get(:a, map)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :map_get, [:a, %{b: 2}], @erts_info}
    end
  end

  describe "map_size/1" do
    test "returns the number of items in the map" do
      assert :erlang.map_size(%{a: 1, b: 2}) == 2
    end

    test "raises BadMapError if the argument is not a map" do
      assert_error BadMapError,
                   build_bad_map_error_msg(:abc),
                   {:erlang, :map_size, [:abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.map_size(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :map_size, [:abc], @erts_info}
    end
  end

  describe "match_spec_test/3" do
    test "returns an error if the spec is not a list" do
      assert :erlang.match_spec_test(:a, :x, :table) ==
               {:error, [{:error, ~c"Match programs are not in a list."}]}
    end

    test "returns an error if the spec is an empty list" do
      assert :erlang.match_spec_test(:a, [], :table) ==
               {:error, [{:error, ~c"Match programs are not in a list."}]}
    end

    test "returns an error if the spec is not a proper list" do
      spec = [{:a, [], [:ok]} | :y]

      assert :erlang.match_spec_test(:a, spec, :table) ==
               {:error, [{:error, ~c"Match programs are not in a proper list."}]}
    end

    test "returns an error if a clause is not a tuple of arity 3" do
      spec = [{:a, [], [:ok]}, {:a, :b}]

      assert :erlang.match_spec_test(:a, spec, :table) ==
               {:error, [{:error, ~c"Match program part is not a tuple of arity 3."}]}
    end

    test "returns an error if the guards are not a list" do
      spec = [{:a, :x, [:ok]}]

      assert :erlang.match_spec_test(:a, spec, :table) ==
               {:error, [{:error, ~c"Match expression is not a list."}]}
    end

    test "returns an error if the guards are not a proper list" do
      spec = [{:a, [true | :x], [:ok]}]

      assert :erlang.match_spec_test(:a, spec, :table) ==
               {:error, [{:error, ~c"Match expression is not a proper list."}]}
    end

    test "returns an error if the body is not a proper list" do
      spec = [{:a, [], [:ok | :x]}]

      assert :erlang.match_spec_test(:a, spec, :table) ==
               {:error, [{:error, ~c"Match expression is not a proper list."}]}
    end

    test "returns an error if the body is an empty list" do
      spec = [{:a, [], []}]

      assert :erlang.match_spec_test(:a, spec, :table) ==
               {:error, [{:error, ~c"Body clause does not return anything."}]}
    end

    test "returns an error if the body is not a list" do
      spec = [{:a, [], :x}]

      assert :erlang.match_spec_test(:a, spec, :table) ==
               {:error, [{:error, ~c"Body clause does not return anything."}]}
    end

    test "returns the errors of one clause in order" do
      spec = [{:a, :x, :y}]

      assert :erlang.match_spec_test(:a, spec, :table) ==
               {:error,
                [
                  {:error, ~c"Match expression is not a list."},
                  {:error, ~c"Body clause does not return anything."}
                ]}
    end

    test "returns only the errors of the first clause that has errors" do
      spec = [{:a, [], :x}, {:b, :y, []}]

      assert :erlang.match_spec_test(:a, spec, :table) ==
               {:error, [{:error, ~c"Body clause does not return anything."}]}
    end

    test "returns the body result if the term matches a constant head" do
      assert :erlang.match_spec_test(:a, [{:a, [], [:ok]}], :table) == {:ok, :ok, [], []}
    end

    test "returns false if the term doesn't match a constant head" do
      assert :erlang.match_spec_test(:b, [{:a, [], [:ok]}], :table) == {:ok, false, [], []}
    end

    test "matches a term that is not a tuple against an underscore head" do
      assert :erlang.match_spec_test([:a], [{:_, [], [:ok]}], :table) == {:ok, :ok, [], []}
    end

    test "returns the body result if the guard is true" do
      assert :erlang.match_spec_test(:a, [{:a, [true], [:ok]}], :table) == {:ok, :ok, [], []}
    end

    test "returns false if the guard is false" do
      assert :erlang.match_spec_test(:a, [{:a, [false], [:ok]}], :table) ==
               {:ok, false, [], []}
    end

    test "returns the last expression of a body with several" do
      spec = [{:a, [], [:x, 1, "b"]}]

      assert :erlang.match_spec_test(:a, spec, :table) == {:ok, "b", [], []}
    end

    test "binds the variables of a tuple head" do
      spec = [{{:"$1", :_, :b}, [], [:"$1"]}]

      assert :erlang.match_spec_test({:a, :x, :b}, spec, :table) == {:ok, :a, [], []}
    end

    test "returns false if the term is a tuple of another size than the head" do
      spec = [{{:"$1"}, [], [:ok]}]

      assert :erlang.match_spec_test({:a, :b}, spec, :table) == {:ok, false, [], []}
    end

    test "matches a list head" do
      spec = [{[:"$1", :"$2"], [], [:"$$"]}]

      assert :erlang.match_spec_test([:a, :b], spec, :table) == {:ok, [:a, :b], [], []}
    end

    test "matches an improper list head" do
      spec = [{[:"$1" | :"$2"], [], [:"$$"]}]

      assert :erlang.match_spec_test([:a, :b | :c], spec, :table) ==
               {:ok, [:a, [:b | :c]], [], []}
    end

    test "doesn't match an integer head against a float" do
      assert :erlang.match_spec_test(1.0, [{1, [], [:ok]}], :table) == {:ok, false, [], []}
    end

    test "matches a map head against a map with more keys" do
      spec = [{%{a: :"$1"}, [], [:"$1"]}]

      assert :erlang.match_spec_test(%{a: 1, b: 2}, spec, :table) == {:ok, 1, [], []}
    end

    test "matches an empty map head against any map" do
      assert :erlang.match_spec_test(%{a: 1}, [{%{}, [], [:ok]}], :table) == {:ok, :ok, [], []}
    end

    test "returns false if the term lacks a key of the map head" do
      spec = [{%{c: :_}, [], [:ok]}]

      assert :erlang.match_spec_test(%{a: 1}, spec, :table) == {:ok, false, [], []}
    end

    test "doesn't match a float key of a map head against an integer key" do
      spec = [{%{1.0 => :"$1"}, [], [:"$1"]}]

      assert :erlang.match_spec_test(%{1 => :a}, spec, :table) == {:ok, false, [], []}
    end

    test "returns an error if a key of a map head is a variable" do
      spec = [{%{:"$1" => :a}, [], [:ok]}]

      assert :erlang.match_spec_test(%{1 => :a}, spec, :table) ==
               {:error, [{:error, ~c"Variable found in map key."}]}
    end

    test "returns an error if a key of a map head is an underscore" do
      spec = [{%{:_ => :a}, [], [:ok]}]

      assert :erlang.match_spec_test(%{1 => :a}, spec, :table) ==
               {:error, [{:error, ~c"Underscore found in map key."}]}
    end

    test "matches a variable nested in a key of a map head as an atom" do
      spec = [{%{{:a, :"$1"} => :"$2"}, [], [:"$$"]}]

      assert :erlang.match_spec_test(%{{:a, :"$1"} => 1}, spec, :table) == {:ok, [1], [], []}
    end

    test "returns the error of the last container of a head first" do
      spec = [{{%{:"$1" => 1}, %{:_ => 2}}, [], [:ok]}]

      assert :erlang.match_spec_test({%{}, %{}}, spec, :table) ==
               {:error, [{:error, ~c"Underscore found in map key."}]}
    end

    test "matches a repeated variable against equal terms" do
      spec = [{{:"$1", :"$1"}, [], [:"$$"]}]

      assert :erlang.match_spec_test({1, 1}, spec, :table) == {:ok, [1], [], []}
    end

    test "doesn't match a repeated variable against different terms" do
      spec = [{{:"$1", :"$1"}, [], [:"$$"]}]

      assert :erlang.match_spec_test({1, 1.0}, spec, :table) == {:ok, false, [], []}
    end

    test "binds variable $0" do
      assert :erlang.match_spec_test(:x, [{:"$0", [], [:"$0"]}], :table) == {:ok, :x, [], []}
    end

    test "matches a dollar atom with a leading zero as an atom" do
      assert :erlang.match_spec_test(:x, [{:"$01", [], [:ok]}], :table) == {:ok, false, [], []}
    end

    test "binds the variable with the largest number" do
      spec = [{:"$2147483647", [], [:"$2147483647"]}]

      assert :erlang.match_spec_test(:x, spec, :table) == {:ok, :x, [], []}
    end

    test "matches a dollar atom with a number past the largest as an atom" do
      spec = [{:"$2147483648", [], [:ok]}]

      assert :erlang.match_spec_test(:x, spec, :table) == {:ok, false, [], []}
    end

    test "reads a variable number past 32 bits as its wrapped value" do
      spec = [{{:"$1", :"$4294967297"}, [], [:"$$"]}]

      assert :erlang.match_spec_test({:a, :a}, spec, :table) == {:ok, [:a], [], []}
    end

    test "returns the values of the variables in the order of their numbers" do
      spec = [{{:"$3", :"$1", :"$2"}, [], [:"$$"]}]

      assert :erlang.match_spec_test({1, :a, [:x]}, spec, :table) ==
               {:ok, [:a, [:x], 1], [], []}
    end

    test "returns the whole term for $_" do
      spec = [{:"$1", [], [:"$_"]}]

      assert :erlang.match_spec_test({:a, :b}, spec, :table) == {:ok, {:a, :b}, [], []}
    end

    test "returns the body result if a bound variable guard is true" do
      spec = [{:"$1", [:"$1"], [:ok]}]

      assert :erlang.match_spec_test(true, spec, :table) == {:ok, :ok, [], []}
    end

    test "returns false if a bound variable guard is not true" do
      spec = [{:"$1", [:"$1"], [:ok]}]

      assert :erlang.match_spec_test(:a, spec, :table) == {:ok, false, [], []}
    end

    test "returns the unbound variable errors of the guards and the body in order" do
      spec = [{:"$1", [:"$2", :"$3"], [:"$4"]}]

      assert :erlang.match_spec_test(:a, spec, :table) ==
               {:error,
                [
                  {:error, ~c"Variable $2 is unbound."},
                  {:error, ~c"Variable $3 is unbound."},
                  {:error, ~c"Variable $4 is unbound."}
                ]}
    end

    test "returns an unbound variable error before the error of the list tail" do
      spec = [{:"$1", [:"$2" | :x], [:ok]}]

      assert :erlang.match_spec_test(:a, spec, :table) ==
               {:error,
                [
                  {:error, ~c"Variable $2 is unbound."},
                  {:error, ~c"Match expression is not a proper list."}
                ]}
    end

    test "renumbers the variables in map keys when a head has a variable numbered 25 or more" do
      spec = [{{%{{:a, :"$30"} => 1}, :"$30"}, [], [:"$$"]}]

      assert :erlang.match_spec_test({%{{:a, :"$0"} => 1}, 2}, spec, :table) ==
               {:ok, [2], [], []}
    end

    test "doesn't match the variables in map keys by their old numbers after renumbering" do
      spec = [{{%{{:a, :"$30"} => 1}, :"$30"}, [], [:"$$"]}]

      assert :erlang.match_spec_test({%{{:a, :"$30"} => 1}, 2}, spec, :table) ==
               {:ok, false, [], []}
    end

    test "renumbers the variables in map keys of clauses before the one that has a variable numbered 25 or more" do
      spec = [{{%{{:a, :"$1"} => 1}}, [], [:ok]}, {{:"$30"}, [], [:x]}]

      assert :erlang.match_spec_test({%{{:a, :"$1"} => 1}}, spec, :table) == {:ok, :x, [], []}
    end

    test "keeps the order of the variables after renumbering" do
      spec = [{{:"$30", :"$1"}, [], [:"$$"]}]

      assert :erlang.match_spec_test({1, 2}, spec, :table) == {:ok, [2, 1], [], []}
    end

    test "returns an unbound variable error with the old number after renumbering" do
      spec = [{{:"$30", :"$1"}, [], [:"$101"]}]

      assert :erlang.match_spec_test({1, 2}, spec, :table) ==
               {:error, [{:error, ~c"Variable $101 is unbound."}]}
    end

    test "renumbers the variables that are only in map keys too" do
      spec = [{{%{{:a, :"$5"} => 1}, :"$30"}, [], [:"$$"]}]

      assert :erlang.match_spec_test({%{{:a, :"$0"} => 1}, 2}, spec, :table) ==
               {:ok, [2], [], []}
    end

    test "doesn't renumber the variables when the largest in a head is $24" do
      spec = [{{%{{:a, :"$24"} => 1}, :"$24"}, [], [:"$$"]}]

      assert :erlang.match_spec_test({%{{:a, :"$24"} => 1}, 2}, spec, :table) ==
               {:ok, [2], [], []}
    end

    test "renumbers the variables when a head has $25" do
      spec = [{{%{{:a, :"$25"} => 1}, :"$25"}, [], [:"$$"]}]

      assert :erlang.match_spec_test({%{{:a, :"$0"} => 1}, 2}, spec, :table) ==
               {:ok, [2], [], []}
    end

    test "needs as many keys in the term as in a map head whose keys are the same after renumbering" do
      head = {%{{:a, :"$1"} => :"$2", {:a, :"$4294967297"} => :"$3"}, :"$30"}
      spec = [{head, [], [:"$$"]}]

      assert :erlang.match_spec_test({%{{:a, :"$0"} => 1}, 2}, spec, :table) ==
               {:ok, false, [], []}
    end

    test "matches a deeply nested head" do
      nest = &nest_deeply(&1, fn term -> [%{a: {term}} | 1] end, div(@deep_nesting, 3))
      spec = [{nest.(:"$1"), [], [:"$1"]}]
      term = nest.(2)

      assert :erlang.match_spec_test(term, spec, :table) == {:ok, 2, [], []}
    end

    test "raises ArgumentError if the third argument is not a valid type" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid type for match spec"),
                   {:erlang, :match_spec_test, [:a, [{:a, [], [:ok]}], :x]}
    end

    test "raises ArgumentError if the type is trace and the term is not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list"),
                   {:erlang, :match_spec_test, [:a, [{:a, [], [:ok]}], :trace]}
    end
  end

  describe "match_spec_test/3, terms in guards and bodies" do
    test "builds the terms of a body" do
      # A map with the keys from 1 to 40, each its own value but for the key 7
      identity_map = Map.new(1..40, &{&1, &1})
      big_map = &Map.put(identity_map, 7, &1)

      big_map_with_key = fn key, value ->
        value
        |> big_map.()
        |> Map.put(key, value)
      end

      rows = [
        {[{{:"$1", :"$2"}}], {1, 2}},
        {[{{:"$1", {{:"$2", {{:"$1"}}}}}}], {1, {2, {1}}}},
        {[{{}}], {}},
        {[[:"$1", :"$2"]], [1, 2]},
        {[[:"$1" | :"$2"]], [1 | 2]},
        # The tail's value is a list, so the built list is a proper one.
        {[[:"$1" | :"$$"]], [1, 1, 2]},
        {[List.duplicate(:"$1", 500)], List.duplicate(1, 500)},
        {[{{:"$_", :"$$"}}], {{1, 2}, [1, 2]}},
        {[[:"$_", :"$$"]], [{1, 2}, [1, 2]]},
        {[{{:a, [1 | 2]}}], {:a, [1 | 2]}},
        {[[:a, {{:b}}]], [:a, {:b}]},
        {[{{:a, :"$1", :b, [:x, :"$2", :y]}}], {:a, 1, :b, [:x, 2, :y]}},
        {[:"$1", {{:"$1"}}, [:"$2"]], [2]},
        {[%{:a => :"$1", 3 => :"$2"}], %{:a => 1, 3 => 2}},
        {[%{:"$1" => :"$2"}], %{1 => 2}},
        {[%{}], %{}},
        {[%{a: {{1}}}], %{a: {1}}},
        {[{{:a, %{b: :"$1"}}}], {:a, %{b: 1}}},
        {[%{{{:"$1"}} => {{:"$2"}}}], %{{1} => {2}}},
        {[big_map.(:"$2")], big_map.(2)},
        {[big_map_with_key.({{:"$1"}}, :"$2")], big_map_with_key.({1}, 2)},
        {[{:const, {{3}}}], {{3}}},
        {[{:const, :"$1"}], :"$1"},
        {[{:const, {1}}], {1}},
        {[[{{3}}, {:const, {{:a}}}]], [{3}, {{:a}}]},
        {[{{:"$1", {:const, :"$2"}}}], {1, :"$2"}}
      ]

      for {body, expected} <- rows do
        spec = [{{:"$1", :"$2"}, [], body}]

        assert :erlang.match_spec_test({1, 2}, spec, :table) == {:ok, expected, [], []}
      end
    end

    test "fails the clause for a guard that builds a term other than true" do
      for guard <- [{{true}}, [true], %{true => true}, {:const, :x}] do
        spec = [{{:"$1", :"$2"}, [guard], [:ok]}]

        assert :erlang.match_spec_test({1, 2}, spec, :table) == {:ok, false, [], []}
      end
    end

    test "passes a guard that is the constant true" do
      spec = [{{:"$1", :"$2"}, [{:const, true}], [:ok]}]

      assert :erlang.match_spec_test({1, 2}, spec, :table) == {:ok, :ok, [], []}
    end

    test "renumbers the variables in a constant when a head has $25" do
      spec = [{{:"$25"}, [], [{:const, :"$25"}]}]

      assert :erlang.match_spec_test({1}, spec, :table) == {:ok, :"$0", [], []}
    end

    test "returns the unbound variable errors in the order the parts are compiled" do
      # The keys from 1 to 40 and one key that is a variable
      big_map_with_variable_key =
        1..40
        |> Map.new(&{&1, &1})
        |> Map.put(:"$3", :"$4")

      rows = [
        {[], [{{:"$1", [:"$2", :"$3"], :"$4"}}], [4, 2, 3, 1]},
        {[], [{{:"$1", [:"$2", :"$3" | :"$4"], :"$5"}}], [5, 2, 3, 4, 1]},
        {[[:"$2"]], [{{:"$3", :"$1"}}], [2, 1, 3]},
        {[], [%{:"$3" => :"$4"}], [4, 3]},
        {[], [%{{{:"$1"}} => :"$2", [:"$3"] => :"$4"}], [4, 2, 3, 1]},
        {[], [big_map_with_variable_key], [3, 4]}
      ]

      for {guards, body, numbers} <- rows do
        errors = Enum.map(numbers, &{:error, ~c"Variable $#{&1} is unbound."})

        assert :erlang.match_spec_test(:a, [{:a, guards, body}], :table) == {:error, errors}
      end
    end

    test "returns an error for a malformed tuple or const in a guard or a body" do
      rows = [
        {{}, neither_error("{}")},
        {{1}, neither_error("{1}")},
        {{:"$1", :x}, neither_error("{'$1',x}")},
        {{{1}, 2}, neither_error("{{1},2}")},
        {{:const}, const_error("{const}")},
        {{:const, :a, :b}, const_error("{const,a,b}")}
      ]

      for {expression, error} <- rows do
        expected = term_error_result([error])
        head = {:"$1", :"$2"}

        assert :erlang.match_spec_test({1, 2}, [{head, [expression], [:ok]}], :table) == expected
        assert :erlang.match_spec_test({1, 2}, [{head, [], [expression]}], :table) == expected
      end
    end

    test "returns the errors for malformed tuples in the order the parts are compiled" do
      neither_errors = fn numbers -> Enum.map(numbers, &neither_error("{#{&1}}")) end

      rows = [
        {[], [{{:"$1", [{1}], %{:"$1" => {2}}}}], neither_errors.([2, 1])},
        {[], [%{{1} => {2}, [{3} | {4}] => {5}}], neither_errors.([5, 2, 3, 4, 1])},
        {[{1}, {:const}], [{2}, {3}],
         [neither_error("{1}"), const_error("{const}") | neither_errors.([2, 3])]},
        {[], [{{:"$3", {1}, :"$4"}}],
         ["Variable $4 is unbound.", neither_error("{1}"), "Variable $3 is unbound."]}
      ]

      for {guards, body, errors} <- rows do
        spec = [{{:"$1", :"$2"}, guards, body}]

        assert :erlang.match_spec_test({1, 2}, spec, :table) == term_error_result(errors)
      end
    end

    test "returns the error for a malformed tuple in an improper list of expressions" do
      assert :erlang.match_spec_test(:a, [{:a, [], [{1} | {2}]}], :table) ==
               term_error_result([neither_error("{1}"), "Match expression is not a proper list."])
    end

    test "doesn't compile the clauses after one with a malformed tuple" do
      spec = [{:b, [], [{1}]}, {:a, [], [{2}]}]

      assert :erlang.match_spec_test(:a, spec, :table) ==
               term_error_result([neither_error("{1}")])
    end

    test "renumbers the variables in a printed term when a head has $25" do
      spec = [{{:"$25"}, [], [{:const, :"$25", :x}, :"$26", {:"$26", 1}]}]

      assert :erlang.match_spec_test(:a, spec, :table) ==
               term_error_result([
                 const_error("{const,'$0',x}"),
                 "Variable $26 is unbound.",
                 neither_error("{'$1',1}")
               ])
    end

    test "doesn't count a variable that is a clause's whole guards or body when renumbering" do
      expressions = [{:const, :"$25", :x}]
      error = const_error("{const,'$0',x}")

      rows = [
        {[{{:"$25"}, expressions, :"$3"}], [error, "Body clause does not return anything."]},
        {[{{:"$25"}, :"$3", expressions}], ["Match expression is not a list.", error]},
        {[{{:"$25"}, [], expressions}, {:a, [], :"$3"}], [error]}
      ]

      for {spec, errors} <- rows do
        assert :erlang.match_spec_test(:a, spec, :table) == term_error_result(errors)
      end
    end

    test "cuts an error with a printed term at 99 bytes" do
      long_tuple = Tuple.duplicate(1, 200)

      rows = [
        {123_456_789_012_345_678_901_234_567_890,
         "{1,123456789012345678901234567890} is neither a function call, nor a tuple (tuples are written {{ ."},
        {long_tuple, "{1,{" <> String.duplicate("1,", 47) <> "1"},
        {nest_deeply(1, &{&1}, 200), "{1," <> String.duplicate("{", 96)},
        # The last byte is the first of the two bytes of an "é".
        {{:éééééééééééééééééééééééééééééééééééééééééééééééééé},
         "{1,{" <> String.duplicate("é", 47) <> <<0xC3>>}
      ]

      for {printed, expected} <- rows do
        assert byte_size(expected) == 99

        assert :erlang.match_spec_test({1, 2}, [{{:"$1", :"$2"}, [], [{1, printed}]}], :table) ==
                 {:error, [error: :binary.bin_to_list(expected)]}
      end
    end

    test "prints integers and atoms in errors" do
      rows = [
        {-5, "-5"},
        {123_456_789_012_345_678_901_234_567_890, "123456789012345678901234567890"},
        {:a_B1, "a_B1"},
        {:if, "if"},
        {:ß, "ß"},
        {:aéÀ, "aéÀ"},
        {:"", "''"},
        {Enum, "'Elixir.Enum'"},
        {:_a, "'_a'"},
        {:"1a", "'1a'"},
        {:À, "'À'"},
        {:"÷", "'÷'"},
        {:a@b, "'a@b'"},
        {:"a b", "'a b'"},
        {:"a÷", "'a÷'"},
        {:"a×", "'a×'"},
        {:"aª", "'aª'"},
        {:ał, "'ał'"},
        {:"a😀", "'a😀'"},
        {:"it's\\", "'it\\'s\\\\'"},
        {:"\n\f\t\r\b\v", "'\\n\\f\\t\\r\\b\\v'"},
        {:"\u0000\u001F", "'\\000\\037'"},
        {:"\u007F", "'\u007F'"},
        {:"\u0080\u009F\u00A0", "'\\200\\237\u00A0'"}
      ]

      for {printed, text} <- rows do
        assert :erlang.match_spec_test({1, 2}, [{{:"$1", :"$2"}, [], [{1, printed}]}], :table) ==
                 term_error_result([neither_error("{1,#{text}}")])
      end
    end

    test "prints lists and maps in errors" do
      rows = [
        {[], "[]"},
        {%{}, "\#{}"},
        {~c"it's a~", "\"it's a~\""},
        {[34, 10, 9, 13, 92, 160, 255], <<34, 92, 34, 92, 110, 9, 13, 92, 160, 255, 34>>},
        {[31], "[31]"},
        {[127], "[127]"},
        {[97, 159], "[97,159]"},
        {[97, 256], "[97,256]"},
        {[97, :b], "[97,b]"},
        {[1 | 2], "[1|2]"},
        {[97 | 98], "[97|98]"},
        {[1, 2 | :a], "[1,2|a]"},
        {[1, 97, 98], "[1,97,98]"},
        {[:a, ~c"bc", []], "[a,\"bc\",[]]"},
        {%{:a => [1], 1 => 2, {1} => ~c"ab"}, "\#{1=>2,a=>[1],{1}=>\"ab\"}"},
        {%{%{} => %{[] => {}}}, "\#{\#{}=>\#{[]=>{}}}"},
        # Cut at 99 bytes. The whole list is checked for being a string, also past the cut.
        {List.duplicate(?a, 200), "\"" <> String.duplicate("a", 200)},
        {List.duplicate(255, 200), "\"" <> String.duplicate(<<255>>, 200)},
        {List.duplicate(?a, 94) ++ ~c"\"a", "\"" <> String.duplicate("a", 94) <> "\\\"a"},
        {List.duplicate(?a, 200) ++ [1, 1], "[" <> String.duplicate("97,", 200)},
        {List.duplicate(?a, 200) ++ :b, "[" <> String.duplicate("97,", 200)},
        {List.duplicate(1, 200), "[" <> String.duplicate("1,", 200)},
        {nest_deeply(1, &[&1], 200), String.duplicate("[", 200)},
        {nest_deeply(1, &%{1 => &1}, 200), String.duplicate("\#{1=>", 200)}
      ]

      for {printed, text} <- rows do
        assert :erlang.match_spec_test({1, 2}, [{{:"$1", :"$2"}, [], [{1, printed}]}], :table) ==
                 term_error_result([neither_error("{1,#{text}}")])
      end
    end

    test "prints floats in errors" do
      rows = [
        {1.5, "1.500000e+00"},
        {0.0, "0.000000e+00"},
        {-0.0, "-0.000000e+00"},
        # Halfway between two texts, so the last digit is rounded to an even one.
        {10_000_005.0, "1.000000e+07"},
        {-10_000_005.0, "-1.000000e+07"},
        {10_000_015.0, "1.000002e+07"},
        {4.8828125e-4, "4.882812e-04"},
        # The closest float is a bit below the halfway point.
        {9.9999995, "9.999999e+00"},
        {1.0e-5, "1.000000e-05"},
        {1.0e100, "1.000000e+100"},
        {5.0e-324, "4.940656e-324"},
        {1.797_693_134_862_315_7e308, "1.797693e+308"},
        {%{1 => :a, 1.0 => :b}, "\#{1=>a,1.000000e+00=>b}"}
      ]

      for {printed, text} <- rows do
        assert :erlang.match_spec_test({1, 2}, [{{:"$1", :"$2"}, [], [{1, printed}]}], :table) ==
                 term_error_result([neither_error("{1,#{text}}")])
      end
    end

    test "prints bitstrings in errors" do
      # Views into a larger binary that start at its 4th bit
      <<_skipped_1::3, unaligned_bitstring::bitstring-size(13), _rest_1::bitstring>> =
        <<0::3, 1, 5::5, 0>>

      <<_skipped_2::3, unaligned_text::binary-size(2), _rest_2::bitstring>> = <<0::3, "ab", 0::5>>

      rows = [
        {"abc", ~s'<<"abc">>'},
        {~S'a"\b', ~S'<<"a\"\b">>'},
        {" ~", ~s'<<" ~">>'},
        {"", "<<>>"},
        {<<1, 2>>, "<<1,2>>"},
        {"é", "<<195,169>>"},
        {<<31>>, "<<31>>"},
        {<<127>>, "<<127>>"},
        {"a\n", "<<97,10>>"},
        {<<5::3>>, "<<5:3>>"},
        {<<1, 5::3>>, "<<1,5:3>>"},
        {<<"a", 5::3>>, "<<97,5:3>>"},
        {unaligned_bitstring, "<<1,5:5>>"},
        {unaligned_text, ~s'<<"ab">>'},
        # Cut at 99 bytes. The whole binary is checked for being printable, also past the cut.
        {String.duplicate("a", 200), ~s'<<"' <> String.duplicate("a", 200)},
        {String.duplicate(<<1>>, 200), "<<" <> String.duplicate("1,", 200)},
        {String.duplicate("a", 200) <> <<1>>, "<<" <> String.duplicate("97,", 200)}
      ]

      for {printed, text} <- rows do
        assert :erlang.match_spec_test({1, 2}, [{{:"$1", :"$2"}, [], [{1, printed}]}], :table) ==
                 term_error_result([neither_error("{1,#{text}}")])
      end
    end

    test "prints external funs in errors" do
      rows = [
        {&:erlang.length/1, "fun erlang:length/1"},
        {&:erlang.+/2, "fun erlang:'+'/2"},
        {&Enum.map/2, "fun 'Elixir.Enum':map/2"},
        {&String.Chars.to_string/1, "fun 'Elixir.String.Chars':to_string/1"},
        {[1.5, {"abc", <<1, 5::3>>}, (&Enum.map/2) | 2.0],
         ~s"[1.500000e+00,{<<\"abc\">>,<<1,5:3>>},fun 'Elixir.Enum':map/2|2.000000e+00]"}
      ]

      for {printed, text} <- rows do
        assert :erlang.match_spec_test({1, 2}, [{{:"$1", :"$2"}, [], [{1, printed}]}], :table) ==
                 term_error_result([neither_error("{1,#{text}}")])
      end
    end

    test "renumbers the variables in a printed map when a head has $25" do
      rows = [
        {%{:"$25" => :"$30"}, "\#{'$0'=>'$2'}"},
        # The keys keep the order they had before.
        {%{{:"$25"} => 1, {:"$3"} => 2}, "\#{{'$1'}=>1,{'$0'}=>2}"},
        # Both keys are variable 1, whose number wraps in the second one.
        {%{{:"$1"} => 1, {:"$4294967297"} => 2}, "\#{{'$0'}=>1,{'$0'}=>2}"}
      ]

      for {map, text} <- rows do
        assert :erlang.match_spec_test(:a, [{{:"$25"}, [], [:"$26", {1, map}]}], :table) ==
                 term_error_result(["Variable $26 is unbound.", neither_error("{1,#{text}}")])
      end
    end

    test "builds nested tuples and lists" do
      rows = [
        {nest_deeply(:"$1", &{{&1}}, 500), nest_deeply(1, &{&1}, 500)},
        {nest_deeply(:"$1", &[&1], 500), nest_deeply(1, &[&1], 500)}
      ]

      for {body, expected} <- rows do
        spec = [{{:"$1", :"$2"}, [], [body]}]

        assert :erlang.match_spec_test({1, 2}, spec, :table) == {:ok, expected, [], []}
      end
    end
  end

  describe "match_spec_test/3, terms in guards and bodies, native records" do
    # OTP 28 has no native records.
    if String.to_integer(System.otp_release()) >= 29 do
      test "prints native records in errors" do
        inner = Hologram.NativeRecord.from_parts(:nr, :q, true, x: {1.5, "a"})

        rows = [
          {Hologram.NativeRecord.from_parts(:nr, :p, true, x: 1), "#nr:p{x=1}"},
          {Hologram.NativeRecord.from_parts(:nr, :p, false, x: 1), "#nr:p{x=1}"},
          {Hologram.NativeRecord.from_parts(:nr, :p, true, []), "#nr:p{}"},
          {Hologram.NativeRecord.from_parts(:A, :if1, true, "X y": :a), "#'A':if1{'X y'=a}"},
          {Hologram.NativeRecord.from_parts(:nr, :p, true, x: inner),
           ~s'#nr:p{x=#nr:q{x={1.500000e+00,<<"a">>}}}'},
          # Cut at 99 bytes.
          {Hologram.NativeRecord.from_parts(:nr, :p, true, x: List.duplicate(:a, 200)),
           "#nr:p{x=[#{Enum.map_join(1..200, ",", fn _i -> "a" end)}]}"}
        ]

        for {printed, text} <- rows do
          assert :erlang.match_spec_test({1, 2}, [{{:"$1", :"$2"}, [], [{1, printed}]}], :table) ==
                   term_error_result([neither_error("{1,#{text}}")])
        end
      end

      test "renumbers the variables in a printed native record when a head has $25" do
        rows = [
          {Hologram.NativeRecord.from_parts(:nr, :p, true, x: {:"$3", :"$25"}),
           "#nr:p{x={'$0','$1'}}"},
          {Hologram.NativeRecord.from_parts(:"$3", :"$25", true, "$26": 1), "#'$0':'$1'{'$2'=1}"}
        ]

        for {printed, text} <- rows do
          spec = [{{:"$3", :"$25"}, [], [{1, printed}]}]

          assert :erlang.match_spec_test({1, 2}, spec, :table) ==
                   term_error_result([neither_error("{1,#{text}}")])
        end
      end

      test "renumbers the variables in a native record in a body when a head has $25" do
        record = Hologram.NativeRecord.from_parts(:nr, :p, false, x: {:"$3", :"$25"})
        renamed = Hologram.NativeRecord.from_parts(:nr, :p, false, x: {:"$0", :"$1"})

        rows = [
          {{:const, record}, renamed},
          {{:const, {:a, record}}, {:a, renamed}},
          {record, renamed},
          {{{record, :"$25"}}, {renamed, 2}}
        ]

        for {body, expected} <- rows do
          spec = [{{:"$3", :"$25"}, [], [body]}]

          assert :erlang.match_spec_test({1, 2}, spec, :table) == {:ok, expected, [], []}
        end
      end

      test "renumbers the variables in the module, name and field names of a native record" do
        record = Hologram.NativeRecord.from_parts(:"$3", :"$25", true, "$26": 1)
        renamed = Hologram.NativeRecord.from_parts(:"$0", :"$1", true, "$2": 1)
        spec = [{{:"$3", :"$25"}, [], [{:const, record}]}]

        # The server renames these names in place, and the record it gives is == to a new one, but
        # not === to it.
        assert :erlang.match_spec_test({1, 2}, spec, :table) == {:ok, renamed, [], []}
      end

      test "renumbers the variables in a native record in a head when the head has $25" do
        build_record = &Hologram.NativeRecord.from_parts(:nr, :p, true, x: &1, y: &2)
        original = build_record.(:"$3", :"$25")
        renamed = build_record.(:"$0", :"$1")

        spec = [{{:"$25", original}, [], [:"$25"]}]
        assert :erlang.match_spec_test({1, renamed}, spec, :table) == {:ok, 1, [], []}
        assert :erlang.match_spec_test({1, original}, spec, :table) == {:ok, false, [], []}

        key_spec = [{{:"$25", %{original => 2}}, [], [:"$25"]}]
        assert :erlang.match_spec_test({1, %{renamed => 2}}, key_spec, :table) == {:ok, 1, [], []}

        assert :erlang.match_spec_test({1, %{original => 2}}, key_spec, :table) ==
                 {:ok, false, [], []}
      end

      test "doesn't renumber the variables when $25 is only inside a native record in a head" do
        record = Hologram.NativeRecord.from_parts(:nr, :p, true, x: :"$25")
        spec = [{{:"$1", record}, [], [{:const, {:"$1", :"$25"}}]}]

        assert :erlang.match_spec_test({1, record}, spec, :table) ==
                 {:ok, {:"$1", :"$25"}, [], []}
      end
    end
  end

  describe "match_spec_test/3, terms in guards and bodies, function calls" do
    test "calls functions in a body" do
      rows = [
        {{:is_atom, :a}, true},
        {{:is_atom, :"$1"}, false},
        {{:>, :"$2", :"$1"}, true},
        {{:-, :"$1"}, -1},
        {{:-, :"$2", 3}, -1},
        {{:element, :"$2", :"$_"}, 2},
        {{:map_get, :a, %{a: :"$1"}}, 1},
        {{:size, :"$_"}, 2},
        {{:binary_part, "abc", {{:"$1", 1}}}, "b"},
        {{:binary_part, "abc", :"$1", :"$2"}, "bc"},
        {{:length, :"$$"}, 2},
        # The client's node is another one.
        {{:node}, :nonode@nohost},
        {{:+, {:*, :"$2", 3}, {:hd, :"$$"}}, 7},
        {{{{:is_atom, :a}, :b}}, {true, :b}}
      ]

      for {expression, expected} <- rows do
        spec = [{{:"$1", :"$2"}, [], [expression]}]

        assert :erlang.match_spec_test({1, 2}, spec, :table) == {:ok, expected, [], []}
      end
    end

    test "gives 'EXIT' for a call that fails in a body, and goes on with the rest" do
      rows = [
        {{:hd, 1}, :EXIT},
        {{:+, :a, 1}, :EXIT},
        {{:/, :"$1", 0}, :EXIT},
        {{:/, :"$1", -0.0}, :EXIT},
        {{:*, 1.0e308, 10}, :EXIT},
        {{:map_size, :"$1"}, :EXIT},
        {{:map_get, :a, %{}}, :EXIT},
        {{:element, 3, :"$_"}, :EXIT},
        {{:bsl, :"$1", 100_000_000}, :EXIT},
        {{:is_atom, {:hd, 1}}, true},
        {{{{:hd, 1}, :"$1"}}, {:EXIT, 1}},
        {[{:hd, 1}, :"$1"], [:EXIT, 1]},
        {%{a: {:hd, 1}}, %{a: :EXIT}}
      ]

      for {expression, expected} <- rows do
        spec = [{{:"$1", :"$2"}, [], [expression]}]

        assert :erlang.match_spec_test({1, 2}, spec, :table) == {:ok, expected, [], []}
      end
    end

    test "tries the next clause when a call in a guard fails or doesn't give true" do
      rows = [
        {[{:<, :"$1", :"$2"}], :a},
        {[{:<, :"$1", :"$2"}, {:is_list, :"$$"}], :a},
        {[{:>, :"$1", :"$2"}], :b},
        {[{:+, :"$1", :"$2"}], :b},
        {[{:hd, 1}], :b},
        {[{:<, :"$1", :"$2"}, {:hd, 1}], :b},
        {[{:element, 3, :"$_"}], :b},
        # These would be true with :EXIT in place of the failing call.
        {[{:is_atom, {:hd, 1}}], :b},
        {[{:is_tuple, {{{:hd, 1}}}}], :b},
        {[{:is_list, [{:hd, 1}]}], :b},
        {[{:is_map, %{a: {:hd, 1}}}], :b}
      ]

      for {guards, expected} <- rows do
        spec = [{{:"$1", :"$2"}, guards, [:a]}, {:_, [], [:b]}]

        assert :erlang.match_spec_test({1, 2}, spec, :table) == {:ok, expected, [], []}
      end
    end

    # OTP 28 has no is_integer/3, and its is_record/3 fails for an atom as the last argument.
    if String.to_integer(System.otp_release()) >= 29 do
      test "calls is_integer/3, and is_record/3 with an atom as the last argument" do
        rows = [
          {{:is_integer, :"$2", :"$1", 3}, true},
          {{:is_integer, :"$2", 1.0, 3}, :EXIT},
          {{:is_record, :"$_", :a, :b}, false}
        ]

        for {expression, expected} <- rows do
          spec = [{{:"$1", :"$2"}, [], [expression]}]

          assert :erlang.match_spec_test({1, 2}, spec, :table) == {:ok, expected, [], []}
        end
      end
    end

    # The specs are what ets:fun2ms/1 makes of the funs in the comments.
    test "runs specs made by ets:fun2ms/1" do
      # fun({A, B} = O) when A < B, is_integer(A), element(2, O) =/= 3 -> {B, A} end
      compare = [
        {{:"$1", :"$2"},
         [{:<, :"$1", :"$2"}, {:is_integer, :"$1"}, {:"=/=", {:element, 2, :"$_"}, 3}],
         [{{:"$2", :"$1"}}]}
      ]

      # fun({K, M}) when map_get(age, M) >= 18 -> {K, map_get(name, M)} end
      read_map = [
        {{:"$1", :"$2"}, [{:>=, {:map_get, :age, :"$2"}, 18}],
         [{{:"$1", {:map_get, :name, :"$2"}}}]}
      ]

      # fun(O) when is_record(O, user) -> {found, element(2, O)} end
      check_record = [
        {:"$1", [{:is_record, :"$1", :user, 3}], [{{:found, {:element, 2, :"$1"}}}]}
      ]

      # fun(#user{} = U) when U#user.age > 30 -> U#user.name end
      read_record = [{{:user, :_, :_}, [{:>, {:element, 3, :"$_"}, 30}], [{:element, 2, :"$_"}]}]

      # fun({A, B}) when is_atom(A) -> {A, a}; ({A, B}) -> [{A}, A + B * 2] end
      clauses = [
        {{:"$1", :"$2"}, [{:is_atom, :"$1"}], [{{:"$1", :a}}]},
        {{:"$1", :"$2"}, [], [[{{:"$1"}}, {:+, :"$1", {:*, :"$2", 2}}]]}
      ]

      rows = [
        {compare, {1, 2}, {2, 1}},
        {compare, {1, 3}, false},
        {compare, {1.0, 2}, false},
        {read_map, {1, %{age: 18, name: "x"}}, {1, "x"}},
        {read_map, {1, %{age: 17, name: "x"}}, false},
        {read_map, {1, %{name: "x"}}, false},
        {read_map, {1, %{age: 18}}, {1, :EXIT}},
        {check_record, {:user, "x", 31}, {:found, "x"}},
        {check_record, {:user, "x"}, false},
        {read_record, {:user, "x", 31}, "x"},
        {read_record, {:user, "x", 30}, false},
        {clauses, {:b, 2}, {:b, :a}},
        {clauses, {1, 2}, [{1}, 5]}
      ]

      for {spec, term, expected} <- rows do
        assert :erlang.match_spec_test(term, spec, :table) == {:ok, expected, [], []}
      end
    end

    test "returns the errors for functions that can't be called and for the arguments" do
      unknown = &"Function #{&1} does_not_exist."
      trace_only = &"Function #{&1} cannot be called in this context."

      rows = [
        {{:foo, :"$3"}, [unknown.("foo/1")]},
        {{:min, :"$1", :"$2", :"$3"}, [unknown.("min/3")]},
        {{:get_tcw, 1}, [unknown.("get_tcw/1")]},
        {{:_}, [unknown.("'_'/0")]},
        {{:"$_"}, [unknown.("'$_'/0")]},
        {{:"is a"}, [unknown.("'is a'/0")]},
        {{:<=, 1, 2}, [unknown.("'<='/2")]},
        {{:get_tcw}, [trace_only.("get_tcw/0")]},
        {{:set_tcw, 1}, [trace_only.("set_tcw/1")]},
        {{:set_tcw_fake, :"$3"}, [trace_only.("set_tcw_fake/1")]},
        {{:+, :"$3", {:hd, :"$4"}}, ["Variable $4 is unbound.", "Variable $3 is unbound."]},
        {{{{:foo}, {:hd, {:bar}}}}, [unknown.("bar/0"), unknown.("foo/0")]}
      ]

      for {expression, errors} <- rows do
        expected = term_error_result(errors)
        head = {:"$1", :"$2"}

        assert :erlang.match_spec_test({1, 2}, [{head, [expression], [:ok]}], :table) == expected
        assert :erlang.match_spec_test({1, 2}, [{head, [], [expression]}], :table) == expected
      end
    end
  end

  describe "match_spec_test/3, terms in guards and bodies, special forms" do
    test "gives the values of and, or and self in a body" do
      and_false = {:and, true, false}
      or_true = {:or, false, true}

      rows = [
        {{:and, true}, true},
        {{:and, true, true, false}, false},
        {{:or, false, false, true}, true},
        {{:or, false}, false},
        {{{and_false, :"$1"}}, {false, 1}},
        {[:"$1", or_true], [1, true]},
        {%{a: and_false}, %{a: false}},
        {{:and, {:<, :"$1", :"$2"}, {:is_list, :"$$"}}, true},
        {{:or, and_false, {:not, or_true}}, false},
        {{:self}, self()},
        {{{{:self}, :"$1"}}, {self(), 1}}
      ]

      for {expression, expected} <- rows do
        spec = [{{:"$1", :"$2"}, [], [expression]}]

        assert :erlang.match_spec_test({1, 2}, spec, :table) == {:ok, expected, [], []}
      end
    end

    test "gives 'EXIT' for an and or an or that fails in a body, and goes on with the rest" do
      rows = [
        {{:and, 5}, :EXIT},
        {{:and, false, {:hd, :"$1"}}, :EXIT},
        {{:or, true, {:hd, :"$1"}}, :EXIT},
        {{:and, false, 5}, :EXIT},
        {{{:"$1", {:or, 5}, :"$2"}}, {1, :EXIT, 2}}
      ]

      for {expression, expected} <- rows do
        spec = [{{:"$1", :"$2"}, [], [expression]}]

        assert :erlang.match_spec_test({1, 2}, spec, :table) == {:ok, expected, [], []}
      end
    end

    test "tries the next clause when a special form in a guard fails or doesn't give true" do
      rows = [
        {{:and, true}, :a},
        {{:and, true, true, false}, :b},
        {{:or, false, false, true}, :a},
        {{:or, false}, :b},
        {{:and, {:<, :"$1", :"$2"}, {:is_list, :"$$"}}, :a},
        {{:is_pid, {:self}}, :a},
        {{:self}, :b},
        {{:and, 5}, :b},
        {{:and, false, {:hd, :"$1"}}, :b},
        {{:or, true, {:hd, :"$1"}}, :b},
        {{:or, true, 5}, :b},
        # This would be true with :EXIT in place of the failing form.
        {{:is_atom, {:and, 5}}, :b}
      ]

      for {guard, expected} <- rows do
        spec = [{{:"$1", :"$2"}, [guard], [:a]}, {:_, [], [:b]}]

        assert :erlang.match_spec_test({1, 2}, spec, :table) == {:ok, expected, [], []}
      end
    end

    test "returns the errors for and, or and self" do
      rows = [
        {{:and}, ["Special form 'and' called without arguments in {and}."]},
        {{:or}, ["Special form 'or' called without arguments in {or}."]},
        {{:self, 1}, ["Special form 'self' called with arguments in {self,1}."]},
        # The arguments aren't compiled, so the unbound variable gives no error.
        {{:self, :"$3"}, ["Special form 'self' called with arguments in {self,'$3'}."]},
        {{:and, :"$3", :"$4"}, ["Variable $4 is unbound.", "Variable $3 is unbound."]}
      ]

      for {expression, errors} <- rows do
        expected = term_error_result(errors)
        head = {:"$1", :"$2"}

        assert :erlang.match_spec_test({1, 2}, [{head, [expression], [:ok]}], :table) == expected
        assert :erlang.match_spec_test({1, 2}, [{head, [], [expression]}], :table) == expected
      end
    end

    test "gives the values of andalso, andthen and orelse in a body" do
      andalso_false = {:andalso, false, {:hd, :"$1"}}
      orelse_true = {:orelse, true, {:hd, :"$1"}}

      rows = [
        {{:andalso, true, 5}, 5},
        {{:andalso, 5}, 5},
        {andalso_false, false},
        {{:andthen, true, true, 7}, 7},
        {{:andthen, true, false, {:hd, :"$1"}}, false},
        {{:orelse, false, 5}, 5},
        {{:orelse, 5}, 5},
        {orelse_true, true},
        {{:orelse, false, true, {:hd, :"$1"}}, true},
        {{:orelse, andalso_false, :"$1"}, 1},
        {{:andalso, orelse_true, :"$1"}, 1},
        {{:andalso, true, orelse_true}, true},
        {{:orelse, false, andalso_false}, false},
        {{:andalso, {:<, :"$1", :"$2"}, {{:"$2", :"$1"}}}, {2, 1}}
      ]

      for {expression, expected} <- rows do
        spec = [{{:"$1", :"$2"}, [], [expression]}]

        assert :erlang.match_spec_test({1, 2}, spec, :table) == {:ok, expected, [], []}
      end
    end

    test "builds a container around an andalso or an orelse from the form's value" do
      andalso_false = {:andalso, false, :x}
      orelse_true = {:orelse, true, :x}

      rows = [
        {{{andalso_false}}, {false}},
        {[andalso_false], [false]},
        {%{a: orelse_true}, %{a: true}},
        {{{andalso_false, :a}}, {false, :a}},
        {{{:a, orelse_true}}, {:a, true}},
        # The tuple of constants is built when the spec is compiled, after a form and as an operand
        # that is skipped.
        {{{{{:a, :b}}, andalso_false}}, {{:a, :b}, false}},
        {{{{:orelse, true, {{:a, :b}}}, :"$1"}}, {true, 1}}
      ]

      for {expression, expected} <- rows do
        spec = [{{:"$1", :"$2"}, [], [expression]}]

        assert :erlang.match_spec_test({1, 2}, spec, :table) == {:ok, expected, [], []}
      end
    end

    test "gives 'EXIT' for an andalso or an orelse that fails in a body, and goes on with the rest" do
      rows = [
        {{:andalso, 5, true}, :EXIT},
        {{:andthen, true, 5, true}, :EXIT},
        {{:orelse, {:hd, :"$1"}, true}, :EXIT},
        {{:andalso, true, {:hd, :"$1"}}, :EXIT},
        {{:orelse, {:andalso, 5, true}, true}, :EXIT},
        {{{:"$1", {:orelse, 5, true}, :"$2"}}, {1, :EXIT, 2}}
      ]

      for {expression, expected} <- rows do
        spec = [{{:"$1", :"$2"}, [], [expression]}]

        assert :erlang.match_spec_test({1, 2}, spec, :table) == {:ok, expected, [], []}
      end
    end

    test "tries the next clause when an andalso or an orelse in a guard fails or doesn't give true" do
      rows = [
        {{:andalso, true, {:<, :"$1", :"$2"}}, :a},
        {{:andthen, true, true}, :a},
        {{:orelse, true, {:hd, :"$1"}}, :a},
        {{:not, {:andalso, false, {:hd, :"$1"}}}, :a},
        {{:andalso, false, {:hd, :"$1"}}, :b},
        {{:orelse, false, false}, :b},
        {{:andalso, true, 5}, :b},
        {{:andalso, 5, true}, :b},
        {{:orelse, {:hd, :"$1"}, true}, :b},
        # This would be true with :EXIT in place of the failing form.
        {{:is_atom, {:andalso, 5, true}}, :b}
      ]

      for {guard, expected} <- rows do
        spec = [{{:"$1", :"$2"}, [guard], [:a]}, {:_, [], [:b]}]

        assert :erlang.match_spec_test({1, 2}, spec, :table) == {:ok, expected, [], []}
      end
    end

    test "returns the errors for andalso, andthen and orelse" do
      unbound_errors = ["Variable $3 is unbound.", "Variable $4 is unbound."]

      rows = [
        {{:andalso}, ["Special form 'andalso' called without arguments in {andalso}."]},
        {{:andthen}, ["Special form 'andalso' called without arguments in {andthen}."]},
        {{:orelse}, ["Special form 'orelse' called without arguments in {orelse}."]},
        {{:andalso, :"$3", :"$4"}, unbound_errors},
        {{:andthen, :"$3", :"$4"}, unbound_errors},
        {{:orelse, :"$3", :"$4"}, unbound_errors}
      ]

      for {expression, errors} <- rows do
        expected = term_error_result(errors)
        head = {:"$1", :"$2"}

        assert :erlang.match_spec_test({1, 2}, [{head, [expression], [:ok]}], :table) == expected
        assert :erlang.match_spec_test({1, 2}, [{head, [], [expression]}], :table) == expected
      end
    end

    test "returns the errors for the forms of the trace dialect, whatever their arity" do
      wrong_dialect = &"Special form '#{&1}' used in wrong dialect."

      names =
        ~w(caller caller_line current_stacktrace disable_trace display enable_trace exception_trace get_seq_token is_seq_trace message process_dump return_trace set_seq_token silent trace)a

      form_rows =
        Enum.flat_map(names, fn name ->
          printed_name = if name == :set_seq_token, do: :set_seq_trace, else: name
          errors = [wrong_dialect.(printed_name)]

          # The arguments aren't compiled, so the unbound variable gives no error.
          [{{name}, errors}, {{name, :"$3", :a, :b, 1}, errors}]
        end)

      # The operands are compiled last to first.
      nested_row =
        {{:and, {:message}, {:caller}}, [wrong_dialect.("caller"), wrong_dialect.("message")]}

      for {expression, errors} <- [nested_row | form_rows] do
        expected = term_error_result(errors)
        head = {:"$1", :"$2"}

        assert :erlang.match_spec_test({1, 2}, [{head, [expression], [:ok]}], :table) == expected
        assert :erlang.match_spec_test({1, 2}, [{head, [], [expression]}], :table) == expected
      end
    end

    test "renumbers the variables in the error for self when a head has $25" do
      assert :erlang.match_spec_test(:a, [{{:"$25"}, [], [{:self, :"$25"}]}], :table) ==
               term_error_result(["Special form 'self' called with arguments in {self,'$0'}."])
    end

    # The specs are what ets:fun2ms/1 makes of the funs in the comments.
    test "runs specs made by ets:fun2ms/1 that use special forms" do
      head = {:"$1", :"$2"}
      is_none = {:"=:=", :"$2", :none}
      starts_with_1 = {:"=:=", {:hd, :"$2"}, 1}

      # fun({K, V}) when is_list(V) andalso hd(V) =:= 1 -> K end
      andalso_guard = [{head, [{:andalso, {:is_list, :"$2"}, starts_with_1}], [:"$1"]}]

      # fun({K, V}) when V =:= none orelse hd(V) =:= 1 -> K end
      orelse_guard = [{head, [{:orelse, is_none, starts_with_1}], [:"$1"]}]

      # fun({K, V}) when V =:= none orelse (hd(V) =:= 1 andalso length(V) > 1) -> K end
      nested_guard = [
        {head, [{:orelse, is_none, {:andalso, starts_with_1, {:>, {:length, :"$2"}, 1}}}],
         [:"$1"]}
      ]

      # fun({K, V}) when is_list(V) and (hd(V) =:= 1) -> K end
      and_guard = [{head, [{:and, {:is_list, :"$2"}, starts_with_1}], [:"$1"]}]

      # fun({K, V}) when (V =:= none) or (hd(V) =:= 1) -> K end
      or_guard = [{head, [{:or, is_none, starts_with_1}], [:"$1"]}]

      # fun({K, V}) when V =:= self() -> {K, self()} end
      own_pid = [{head, [{:"=:=", :"$2", {:self}}], [{{:"$1", {:self}}}]}]

      # fun({K, V}) -> {K, V andalso K} end
      andalso_body = [{head, [], [{{:"$1", {:andalso, :"$2", :"$1"}}}]}]

      rows = [
        {andalso_guard, {7, [1]}, 7},
        {andalso_guard, {7, [2]}, false},
        {andalso_guard, {7, :none}, false},
        {andalso_guard, {7, []}, false},
        {orelse_guard, {7, :none}, 7},
        {orelse_guard, {7, [1]}, 7},
        {orelse_guard, {7, [2]}, false},
        {orelse_guard, {7, []}, false},
        {nested_guard, {7, :none}, 7},
        {nested_guard, {7, [1, 2]}, 7},
        {nested_guard, {7, [1]}, false},
        {nested_guard, {7, [2, 1]}, false},
        {nested_guard, {7, []}, false},
        {nested_guard, {7, [1 | 2]}, false},
        {and_guard, {7, [1]}, 7},
        {and_guard, {7, [2]}, false},
        {and_guard, {7, :none}, false},
        {or_guard, {7, [1]}, 7},
        {or_guard, {7, [2]}, false},
        # The first operand is true, but the second one fails.
        {or_guard, {7, :none}, false},
        {own_pid, {7, self()}, {7, self()}},
        {own_pid, {7, :none}, false},
        {andalso_body, {7, true}, {7, 7}},
        {andalso_body, {7, false}, {7, false}},
        {andalso_body, {7, :none}, {7, :EXIT}}
      ]

      for {spec, term, expected} <- rows do
        assert :erlang.match_spec_test(term, spec, :table) == {:ok, expected, [], []}
      end
    end
  end

  describe "match_spec_test/3, terms in guards and bodies, excessive nesting" do
    test "returns the errors for a guard or a body nested too deep, and for what follows it" do
      flat_error = nesting_error("[" <> String.duplicate("a,", 99))
      list_error = nesting_error(String.duplicate("[", 99))
      map_error = nesting_error(String.duplicate("\#{k=>", 99))
      tuple_error = nesting_error(String.duplicate("{", 99))

      flat_list = List.duplicate(:a, 100_000)

      rows = [
        {nest_deeply(:"$1", &{{&1}}, 100_000), [tuple_error]},
        {nest_deeply(:"$1", &[&1], 100_000), [list_error, nesting_error("[]")]},
        {nest_deeply(:"$1", &%{k: &1}, 100_000), [map_error, nesting_error("k")]},
        {flat_list, [nesting_error("a"), flat_error]},
        {flat_list ++ :b, [nesting_error("a"), flat_error]}
      ]

      for {expression, errors} <- rows do
        expected = term_error_result(Enum.concat(errors, [neither_error("{1}")]))
        expressions = [expression, {1}]
        head = {:"$1", :"$2"}

        for spec <- [[{head, expressions, [:ok]}], [{head, [], expressions}]] do
          result = :erlang.match_spec_test({1, 2}, spec, :table)
          assert dedup_key_nesting_errors(result) == expected
        end
      end
    end

    test "returns the errors for the other parts of an expression nested too deep" do
      deep_map = nest_deeply(:"$1", &%{k: &1}, 100_000)
      deep_tuple = nest_deeply(:"$1", &{{&1}}, 100_000)
      spec = [{{:"$1", :"$2"}, [], [{{deep_map, {2}, deep_tuple}}]}]
      result = :erlang.match_spec_test({1, 2}, spec, :table)

      assert dedup_key_nesting_errors(result) ==
               term_error_result([
                 nesting_error(String.duplicate("{", 99)),
                 neither_error("{2}"),
                 nesting_error(String.duplicate("\#{k=>", 99)),
                 nesting_error("k")
               ])
    end

    test "returns the error for a body nested too deep in an improper list of expressions" do
      deep_tuple = nest_deeply(:"$1", &{{&1}}, 100_000)
      spec = [{{:"$1", :"$2"}, [], [deep_tuple | deep_tuple]}]

      assert :erlang.match_spec_test({1, 2}, spec, :table) ==
               term_error_result([
                 nesting_error(String.duplicate("{", 99)),
                 "Match expression is not a proper list."
               ])
    end

    test "renumbers the variables in the error for excessive nesting when a head has $25" do
      spec = [{{:"$25"}, [], [List.duplicate(:"$25", 100_000)]}]

      assert :erlang.match_spec_test(:a, spec, :table) ==
               term_error_result([
                 nesting_error("'$0'"),
                 nesting_error("[" <> String.duplicate("'$0',", 99))
               ])
    end

    test "doesn't compile a function call nested too deep" do
      body = nest_deeply({:+, :"$1", 1}, &{{&1}}, 100_000)

      assert :erlang.match_spec_test({1, 2}, [{{:"$1", :"$2"}, [], [body]}], :table) ==
               term_error_result([nesting_error(String.duplicate("{", 99))])
    end

    test "returns the error for a special form nested too deep" do
      rows = [
        # The form has an error of its own, but it isn't compiled.
        {nest_deeply({:and}, &{{&1}}, 100_000), String.duplicate("{", 99)},
        {nest_deeply(:"$1", &{:and, &1}, 100_000), String.duplicate("{and,", 99)},
        {nest_deeply(:"$1", &{:andalso, &1}, 100_000), String.duplicate("{andalso,", 99)}
      ]

      for {expression, printed_term} <- rows do
        spec = [{{:"$1", :"$2"}, [], [expression]}]

        assert :erlang.match_spec_test({1, 2}, spec, :table) ==
                 term_error_result([nesting_error(printed_term)])
      end
    end

    test "doesn't limit how deep a constant is" do
      for wrapper <- [&{&1}, &[&1]] do
        constant = nest_deeply(:"$1", wrapper, 100_000)
        spec = [{{:"$1", :"$2"}, [], [{:const, constant}]}]

        assert :erlang.match_spec_test({1, 2}, spec, :table) == {:ok, constant, [], []}
      end
    end
  end

  describe "max/2" do
    test "returns the first term when it is larger" do
      left = wrap_term(2)
      right = wrap_term(1)

      assert :erlang.max(left, right) === 2
    end

    test "returns the second term when it is larger" do
      left = wrap_term(1)
      right = wrap_term(2)

      assert :erlang.max(left, right) === 2
    end

    test "returns the first term when the terms are equal" do
      left = wrap_term(1)
      right = wrap_term(1.0)

      assert :erlang.max(left, right) === 1
    end

    test "returns the larger term of different types" do
      left = wrap_term(:a)
      right = wrap_term(1)

      assert :erlang.max(left, right) === :a
    end

    test "returns the larger map" do
      left = wrap_term(%{a: 1})
      right = wrap_term(%{b: 1})

      assert :erlang.max(left, right) === %{b: 1}
    end

    test "returns the first map when the maps are equal" do
      left = wrap_term(%{a: 1})
      right = wrap_term(%{a: 1.0})

      assert :erlang.max(left, right) === %{a: 1}
    end
  end

  describe "md5/1" do
    test "hashes the RFC 1321 test vectors" do
      vectors = [
        {"", "d41d8cd98f00b204e9800998ecf8427e"},
        {"a", "0cc175b9c0f1b6a831c399e269772661"},
        {"abc", "900150983cd24fb0d6963f7d28e17f72"},
        {"message digest", "f96b697d7cb7938d525a2f31aaf161d0"},
        {"abcdefghijklmnopqrstuvwxyz", "c3fcd3d76192e4007dfb496cca67e13b"},
        {"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789",
         "d174ab98d277d9f5a5611c2c9f419d9f"},
        {"12345678901234567890123456789012345678901234567890123456789012345678901234567890",
         "57edf4a22be3c955ac49da2e2107b67a"}
      ]

      for {data, digest} <- vectors do
        assert :erlang.md5(data) == Base.decode16!(digest, case: :lower)
      end
    end

    test "hashes data with a length around the padding and block edges" do
      digests = [
        {55, "ef1772b6dff9a122358552954ad0df65"},
        {56, "3b0c8ac703f828b04c6c197006d17218"},
        {57, "652b906d60af96844ebd21b674f35e93"},
        {63, "b06521f39153d618550606be297466d5"},
        {64, "014842d480b571495a4a0363793f7367"},
        {65, "c743a45e0d2e6a95cb859adae0248435"},
        {119, "8a7bd0732ed6a28ce75f6dabc90e1613"},
        {120, "5f61c0ccad4cac44c75ff505e1f1e537"},
        {128, "e510683b3f5ffe4093d021808bc6ff70"}
      ]

      for {length, digest} <- digests do
        data = String.duplicate("a", length)

        assert :erlang.md5(data) == Base.decode16!(digest, case: :lower)
      end
    end

    test "hashes bytes that are not valid UTF-8" do
      assert :erlang.md5(<<255, 0, 128, 254>>) ==
               Base.decode16!("9fbe01ce18f44006eab926b7c4cda950", case: :lower)
    end

    test "hashes an iolist like the binary it makes" do
      iolist = ["he", [?l, ["lo"]], ?\s | "world"]

      assert :erlang.md5(iolist) ==
               Base.decode16!("5eb63bbbe01eeed093cb22bb8f5acdc3", case: :lower)
    end

    test "hashes a binary that starts inside a byte of a bigger bitstring" do
      <<_prefix::4, data::binary-11, _suffix::4>> = wrap_term(<<5::4, "hello world", 5::4>>)

      assert :erlang.md5(data) == Base.decode16!("5eb63bbbe01eeed093cb22bb8f5acdc3", case: :lower)
    end

    test "hashes a large binary" do
      data = for i <- 0..99_999, into: <<>>, do: <<rem(i, 251)>>

      assert :erlang.md5(data) == Base.decode16!("28cb595c158e9b74e34ae9e8da710fff", case: :lower)
    end

    test "raises ArgumentError if the argument is an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   {:erlang, :md5, [:abc]}
    end

    test "raises ArgumentError if the argument is a bitstring that is not a binary" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   {:erlang, :md5, [<<5::3>>]}
    end

    test "raises ArgumentError if the list has a byte out of range" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   {:erlang, :md5, [[256]]}
    end

    test "raises ArgumentError if the improper tail of the list is an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   {:erlang, :md5, [["a" | 1]]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.md5(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :md5, [:abc], @erts_info}
    end
  end

  describe "md5_final/1" do
    test "gives the digest of empty data for a fresh context" do
      assert :erlang.md5_final(:erlang.md5_init()) ==
               Base.decode16!("d41d8cd98f00b204e9800998ecf8427e", case: :lower)
    end

    test "gives the same digest when called twice" do
      context = :erlang.md5_update(:erlang.md5_init(), "abc")
      digest = Base.decode16!("900150983cd24fb0d6963f7d28e17f72", case: :lower)

      assert :erlang.md5_final(context) == digest
      assert :erlang.md5_final(context) == digest
    end

    test "leaves the context usable for another update" do
      context = :erlang.md5_update(:erlang.md5_init(), "hello ")
      :erlang.md5_final(context)

      digest =
        context
        |> :erlang.md5_update("world")
        |> :erlang.md5_final()

      assert digest == Base.decode16!("5eb63bbbe01eeed093cb22bb8f5acdc3", case: :lower)
    end

    test "finishes a context with a full buffer" do
      context =
        :erlang.md5_init()
        |> :erlang.md5_update(String.duplicate("a", 60))
        |> :erlang.md5_update("bbbb")

      assert :erlang.md5_final(context) ==
               Base.decode16!("be178d750c9dc9ab2b8b304a41ce263e", case: :lower)
    end

    # The context has another layout before OTP 29. The client follows OTP 29.
    if String.to_integer(System.otp_release()) >= 29 do
      test "wraps the byte count at 2^64" do
        # 2^64 - 64 hashed bytes and 64 pending ones
        context =
          Base.decode16!("0123456789ABCDEFFEDCBA9876543210") <>
            <<0xFFFFFFFFFFFFFFC0::little-64, 64::little-64>> <> String.duplicate("a", 64)

        assert :erlang.md5_final(context) ==
                 Base.decode16!("9c06142d8ff072ddb52ff1e2e4029467", case: :lower)
      end
    end

    test "raises ArgumentError if the context is not a binary" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:erlang, :md5_final, [:abc]}
    end

    test "raises ArgumentError if the context has a wrong size" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid MD5 context"),
                   {:erlang, :md5_final, ["abc"]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.md5_final(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :md5_final, [:abc], @erts_info}
    end
  end

  describe "md5_init/0" do
    # The context has another layout before OTP 29. The client follows OTP 29.
    if String.to_integer(System.otp_release()) >= 29 do
      test "returns the initial context" do
        expected =
          Base.decode16!("0123456789ABCDEFFEDCBA9876543210") <> :binary.copy(<<0>>, 80)

        assert :erlang.md5_init() == expected
      end
    else
      test "returns the initial context" do
        expected =
          Base.decode16!("0123456789ABCDEFFEDCBA9876543210") <> :binary.copy(<<0>>, 76)

        assert :erlang.md5_init() == expected
      end
    end
  end

  describe "md5_update/2" do
    test "gives the digest of the whole data wherever it is split" do
      data = for i <- 0..129, into: <<>>, do: <<i>>
      digest = Base.decode16!("7c05c285d0263c40a0437421b387a2a1", case: :lower)

      for size <- 0..130 do
        {part_1, part_2} = :erlang.split_binary(data, size)

        context =
          :erlang.md5_init()
          |> :erlang.md5_update(part_1)
          |> :erlang.md5_update(part_2)

        assert :erlang.md5_final(context) == digest
      end
    end

    test "returns an equal context for empty data" do
      context = :erlang.md5_update(:erlang.md5_init(), "abc")

      assert :erlang.md5_update(context, "") == context
    end

    test "hashes an iolist like the binary it makes" do
      iolist = ["he", [?l, ["lo"]], ?\s | "world"]
      context = :erlang.md5_update(:erlang.md5_init(), iolist)

      assert :erlang.md5_final(context) ==
               Base.decode16!("5eb63bbbe01eeed093cb22bb8f5acdc3", case: :lower)
    end

    test "doesn't change the given context" do
      context = :erlang.md5_update(:erlang.md5_init(), "abc")
      :erlang.md5_update(context, String.duplicate("a", 100))

      assert :erlang.md5_final(context) ==
               Base.decode16!("900150983cd24fb0d6963f7d28e17f72", case: :lower)
    end

    test "continues from a context with a full buffer" do
      context =
        :erlang.md5_init()
        |> :erlang.md5_update(String.duplicate("a", 60))
        |> :erlang.md5_update("bbbb")

      assert :erlang.md5_update(context, "") == context

      digest =
        context
        |> :erlang.md5_update("c")
        |> :erlang.md5_final()

      assert digest == Base.decode16!("296e768251a6a590e0a3bae7bfee85f0", case: :lower)
    end

    # The context has another layout before OTP 29. The client follows OTP 29.
    if String.to_integer(System.otp_release()) >= 29 do
      test "context after 3 bytes" do
        context = :erlang.md5_update(:erlang.md5_init(), "abc")

        expected =
          Base.decode16!("0123456789abcdeffedcba9876543210", case: :lower) <>
            <<0::little-64, 3::little-64>> <> "abc" <> :binary.copy(<<0>>, 61)

        assert context == expected
      end

      test "context after 64 bytes" do
        context = :erlang.md5_update(:erlang.md5_init(), String.duplicate("a", 64))

        expected =
          Base.decode16!("56ffd48962d95c1233deca6925e33300", case: :lower) <>
            <<64::little-64, 0::little-64>> <> :binary.copy(<<0>>, 64)

        assert context == expected
      end

      test "context after 65 bytes" do
        context = :erlang.md5_update(:erlang.md5_init(), String.duplicate("a", 65))

        expected =
          Base.decode16!("56ffd48962d95c1233deca6925e33300", case: :lower) <>
            <<64::little-64, 1::little-64>> <> "a" <> :binary.copy(<<0>>, 63)

        assert context == expected
      end

      test "context after 60 and 4 bytes" do
        context =
          :erlang.md5_init()
          |> :erlang.md5_update(String.duplicate("a", 60))
          |> :erlang.md5_update(String.duplicate("b", 4))

        expected =
          Base.decode16!("0123456789abcdeffedcba9876543210", case: :lower) <>
            <<0::little-64, 64::little-64>> <> String.duplicate("a", 60) <> "bbbb"

        assert context == expected
      end

      test "context after 60 and 5 bytes" do
        context =
          :erlang.md5_init()
          |> :erlang.md5_update(String.duplicate("a", 60))
          |> :erlang.md5_update(String.duplicate("b", 5))

        expected =
          Base.decode16!("dda901dc94839f3f051e1a97fd115e3c", case: :lower) <>
            <<64::little-64, 1::little-64>> <> "b" <> String.duplicate("a", 59) <> "bbbb"

        assert context == expected
      end

      test "wraps the byte count at 2^64" do
        # 2^64 - 64 hashed bytes and 60 pending ones
        full_context =
          Base.decode16!("0123456789ABCDEFFEDCBA9876543210") <>
            <<0xFFFFFFFFFFFFFFC0::little-64, 60::little-64>> <> String.duplicate("a", 64)

        context = :erlang.md5_update(full_context, String.duplicate("a", 10))

        expected =
          Base.decode16!("56ffd48962d95c1233deca6925e33300", case: :lower) <>
            <<0::little-64, 6::little-64>> <> String.duplicate("a", 64)

        assert context == expected
      end
    end

    test "raises ArgumentError if the context is not a binary" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:erlang, :md5_update, [:abc, "data"]}
    end

    test "raises ArgumentError if the context has a wrong size" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid MD5 context"),
                   {:erlang, :md5_update, ["abc", "data"]}
    end

    test "raises ArgumentError if the data is not iodata" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an iodata term"),
                   {:erlang, :md5_update, [:erlang.md5_init(), :abc]}
    end

    test "raises ArgumentError if both the context and the data are invalid" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {1, "invalid MD5 context"},
                     {2, "not an iodata term"}
                   ]),
                   {:erlang, :md5_update, ["abc", :abc]}
    end

    test "error frame carries args and error_info" do
      context = wrap_term(:a)
      data = wrap_term(:abc)

      top_frame =
        try do
          :erlang.md5_update(context, data)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :md5_update, [:a, :abc], @erts_info}
    end
  end

  describe "min/2" do
    test "returns the first term when it is smaller" do
      left = wrap_term(1)
      right = wrap_term(2)

      assert :erlang.min(left, right) === 1
    end

    test "returns the second term when it is smaller" do
      left = wrap_term(2)
      right = wrap_term(1)

      assert :erlang.min(left, right) === 1
    end

    test "returns the first term when the terms are equal" do
      left = wrap_term(1)
      right = wrap_term(1.0)

      assert :erlang.min(left, right) === 1
    end

    test "returns the smaller term of different types" do
      left = wrap_term(:a)
      right = wrap_term(1)

      assert :erlang.min(left, right) === 1
    end

    test "returns the smaller map" do
      left = wrap_term(%{b: 1})
      right = wrap_term(%{a: 1})

      assert :erlang.min(left, right) === %{a: 1}
    end

    test "returns the first map when the maps are equal" do
      left = wrap_term(%{a: 1})
      right = wrap_term(%{a: 1.0})

      assert :erlang.min(left, right) === %{a: 1}
    end
  end

  describe "module_loaded/1" do
    test "returns true for a loaded module" do
      assert :erlang.module_loaded(:lists) == true
    end

    test "returns false for a module that isn't loaded" do
      assert :erlang.module_loaded(:erlang_test_not_loaded) == false
    end

    test "raises ArgumentError if the argument is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom"),
                   {:erlang, :module_loaded, [1]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.module_loaded(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :module_loaded, [1], @erts_info}
    end
  end

  describe "monitor/2" do
    test "monitors a live process, which sends DOWN with its exit reason when it ends" do
      pid = spawn(fn -> Process.sleep(:infinity) end)

      ref = :erlang.monitor(:process, pid)

      assert is_reference(ref)
      refute_received _message

      Process.exit(pid, :my_reason)
      assert_receive {:DOWN, ^ref, :process, ^pid, :my_reason}
    end

    test "gives a new reference each time, and each monitor fires" do
      pid = spawn(fn -> Process.sleep(:infinity) end)

      ref1 = :erlang.monitor(:process, pid)
      ref2 = :erlang.monitor(:process, pid)

      assert ref1 != ref2

      Process.exit(pid, :my_reason)

      assert_receive {:DOWN, ^ref1, :process, ^pid, :my_reason}
      assert_receive {:DOWN, ^ref2, :process, ^pid, :my_reason}
    end

    test "makes no monitor of the caller on itself" do
      ref = :erlang.monitor(:process, self())

      assert is_reference(ref)
      assert :erlang.demonitor(ref, [:info]) === false
      refute_received _message
    end

    test "sends DOWN with noproc at once for a process that has ended, or a PID of the client's node from another creation" do
      {dead_pid, monitor} = spawn_monitor(fn -> :ok end)
      assert_receive {:DOWN, ^monitor, :process, ^dead_pid, :normal}

      for pid <- [dead_pid, remote_pid(node(), 7)] do
        ref = :erlang.monitor(:process, pid)
        assert_receive {:DOWN, ^ref, :process, ^pid, :noproc}
      end
    end

    test "sends DOWN with noconnection at once for a process of another node" do
      pid = remote_pid()

      ref = :erlang.monitor(:process, pid)

      assert_receive {:DOWN, ^ref, :process, ^pid, :noconnection}
    end

    test "monitors a process by its name, also given with the client's node" do
      pid = spawn(fn -> Process.sleep(:infinity) end)
      :erlang.register(:my_name_to_monitor_1, pid)

      ref1 = :erlang.monitor(:process, :my_name_to_monitor_1)
      ref2 = :erlang.monitor(:process, {:my_name_to_monitor_1, node()})

      refute_received _message

      Process.exit(pid, :my_reason)

      for ref <- [ref1, ref2] do
        assert_receive {:DOWN, ^ref, :process, {:my_name_to_monitor_1, node}, :my_reason}
                       when node == node()
      end
    end

    test "keeps watching the process when its name is unregistered" do
      pid = spawn(fn -> Process.sleep(:infinity) end)
      :erlang.register(:my_name_to_monitor_2, pid)

      ref = :erlang.monitor(:process, :my_name_to_monitor_2)
      :erlang.unregister(:my_name_to_monitor_2)

      refute_received _message

      Process.exit(pid, :my_reason)

      assert_receive {:DOWN, ^ref, :process, {:my_name_to_monitor_2, node}, :my_reason}
                     when node == node()
    end

    test "makes no monitor of the caller on itself by its name" do
      :erlang.register(:my_name_to_monitor_3, self())

      ref = :erlang.monitor(:process, :my_name_to_monitor_3)

      assert is_reference(ref)
      assert :erlang.demonitor(ref, [:info]) === false
      refute_received _message
    end

    test "sends DOWN with noproc at once for a port monitor on the name of a process" do
      :erlang.register(:my_name_to_monitor_4, self())

      ref = :erlang.monitor(:port, :my_name_to_monitor_4)

      assert_receive {:DOWN, ^ref, :port, {:my_name_to_monitor_4, node}, :noproc}
                     when node == node()
    end

    test "sends DOWN with noproc at once for a name nobody has, also given with the client's node" do
      for type <- [:process, :port], item <- [:my_name, {:my_name, node()}] do
        ref = :erlang.monitor(type, item)
        assert_receive {:DOWN, ^ref, ^type, {:my_name, node}, :noproc} when node == node()
      end
    end

    test "sends DOWN with noproc at once for a port, also of the client's node from another creation" do
      for port <- [closed_port(), other_creation_port()] do
        ref = :erlang.monitor(:port, port)
        assert_receive {:DOWN, ^ref, :port, ^port, :noproc}
      end
    end

    test "monitors the time offset with a monitor that never fires" do
      ref = :erlang.monitor(:time_offset, :clock_service)

      assert is_reference(ref)
      refute_received _message
      assert :erlang.demonitor(ref, [:info]) === true
    end

    test "monitors from a spawned process" do
      target = spawn(fn -> Process.sleep(:infinity) end)
      test_pid = self()

      spawn(fn ->
        ref = :erlang.monitor(:process, target)

        # Waits until the target has the monitor. Without it, the exit signal of the test process can
        # get there first.
        {:monitored_by, [_pid]} = :erlang.process_info(target, :monitored_by)

        send(test_pid, {:monitored, ref})

        receive do
          message -> send(test_pid, {:forwarded, message})
        end
      end)

      assert_receive {:monitored, ref}
      Process.exit(target, :my_reason)

      assert_receive {:forwarded, {:DOWN, ^ref, :process, ^target, :my_reason}}
    end

    test "raises ArgumentError if the type is not a monitor type" do
      for type <- [:a, 1] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid monitor type"),
                     {:erlang, :monitor, [type, self()]}
      end
    end

    test "raises ArgumentError if a process item is not a pid, a name or a name on the client's node" do
      for item <- [
            1,
            closed_port(),
            make_ref(),
            {:my_name, :a@host},
            {1, node()},
            {:my_name, node(), node()}
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "not a pid"),
                     {:erlang, :monitor, [:process, item]}
      end
    end

    test "raises ArgumentError if a port item is not a port, a name or a name on the client's node" do
      for item <- [1, self(), {:my_name, :a@host}] do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "not a port"),
                     {:erlang, :monitor, [:port, item]}
      end
    end

    test "raises ArgumentError if a port item is a port of another node" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a local port"),
                   {:erlang, :monitor, [:port, remote_port()]}
    end

    test "raises ArgumentError if a time offset item is not clock_service" do
      for item <- [:a, self()] do
        assert_error ArgumentError, "argument error", {:erlang, :monitor, [:time_offset, item]}
      end
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.monitor(:process, arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :monitor, [:process, 1], @erts_info}
    end

    test "error frame carries the badtype cause for a bad type" do
      arg = wrap_term(:a)

      top_frame =
        try do
          :erlang.monitor(arg, :my_name)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :monitor, [:a, :my_name],
                [error_info: %{cause: :badtype, module: :erl_erts_errors}]}
    end
  end

  describe "monitor/3" do
    @monitor_alias_modes [:explicit_unalias, :demonitor, :reply_demonitor]

    # Sends the messages to the reference, and returns the ones that came through.
    defp deliver_through(ref, messages) do
      Enum.each(messages, &send(ref, {ref, &1}))

      # A process's signals to itself keep their order, so the ones to the alias are handled by now.
      send(self(), {ref, :done})

      collect_until_done(ref)
    end

    defp collect_until_done(ref) do
      receive do
        {^ref, :done} -> []
        {^ref, message} -> [message | collect_until_done(ref)]
      end
    end

    test "with no options is like monitor/2" do
      pid = spawn(fn -> Process.sleep(:infinity) end)

      ref = :erlang.monitor(:process, pid, [])
      assert deliver_through(ref, [1]) == []

      Process.exit(pid, :my_reason)
      assert_receive {:DOWN, ^ref, :process, ^pid, :my_reason}
    end

    test "the tag takes the place of DOWN when the process ends" do
      pid = spawn(fn -> Process.sleep(:infinity) end)

      ref = :erlang.monitor(:process, pid, tag: {:my_tag, 1})
      Process.exit(pid, :my_reason)

      assert_receive {{:my_tag, 1}, ^ref, :process, ^pid, :my_reason}
    end

    test "the tag takes the place of DOWN in the messages sent at once" do
      dead_pid = remote_pid(node(), 7)
      remote_pid = remote_pid()
      port = closed_port()

      for {type, item, down_item, reason} <- [
            {:process, dead_pid, dead_pid, :noproc},
            {:process, :my_name, {:my_name, node()}, :noproc},
            {:process, remote_pid, remote_pid, :noconnection},
            {:port, port, port, :noproc}
          ] do
        ref = :erlang.monitor(type, item, tag: {:my_tag, 1})
        assert_receive {{:my_tag, 1}, ^ref, ^type, ^down_item, ^reason}
      end
    end

    test "takes the options for a monitor of a live process by its name" do
      pid = spawn(fn -> Process.sleep(:infinity) end)
      :erlang.register(:my_name_to_monitor_6, pid)

      ref =
        :erlang.monitor(:process, :my_name_to_monitor_6, alias: :demonitor, tag: {:my_tag, 1})

      assert deliver_through(ref, [1]) == [1]
      Process.exit(pid, :my_reason)

      assert_receive {{:my_tag, 1}, ^ref, :process, {:my_name_to_monitor_6, node}, :my_reason}
                     when node == node()

      assert :erlang.unalias(ref) == false
    end

    test "each alias mode takes messages until its monitor is taken away" do
      for {mode, received, active?, received_afterwards} <- [
            {:explicit_unalias, [1, 2], true, [3]},
            {:demonitor, [1, 2], true, []},
            {:reply_demonitor, [1], false, []}
          ] do
        pid = spawn_link(fn -> Process.sleep(:infinity) end)
        ref = :erlang.monitor(:process, pid, alias: mode)

        assert deliver_through(ref, [1, 2]) == received
        assert :erlang.demonitor(ref, [:info]) == active?
        assert deliver_through(ref, [3]) == received_afterwards
      end
    end

    test "only an explicit_unalias alias stays after the DOWN, also after one sent at once" do
      for mode <- @monitor_alias_modes do
        pid = spawn(fn -> Process.sleep(:infinity) end)
        ref = :erlang.monitor(:process, pid, alias: mode)
        Process.exit(pid, :my_reason)
        assert_receive {:DOWN, ^ref, :process, ^pid, :my_reason}

        for {type, item} <- [
              {:process, pid},
              {:process, :my_name},
              {:process, remote_pid()},
              {:port, closed_port()}
            ] do
          immediate_ref = :erlang.monitor(type, item, alias: mode)
          assert_receive {:DOWN, ^immediate_ref, ^type, _item, _reason}
          assert_alias_after_down(immediate_ref, mode)
        end

        assert_alias_after_down(ref, mode)
      end
    end

    defp assert_alias_after_down(ref, mode) do
      kept? = mode == :explicit_unalias

      assert deliver_through(ref, [1]) == if(kept?, do: [1], else: [])
      assert :erlang.unalias(ref) == kept?
    end

    test "makes no alias for a monitor of the caller on itself" do
      :erlang.register(:my_name_to_monitor_5, self())

      for mode <- @monitor_alias_modes, item <- [self(), :my_name_to_monitor_5] do
        ref = :erlang.monitor(:process, item, alias: mode)

        assert deliver_through(ref, [1]) == []
        assert :erlang.unalias(ref) == false
      end
    end

    test "makes an alias for a monitor of the time offset" do
      for mode <- @monitor_alias_modes do
        ref = :erlang.monitor(:time_offset, :clock_service, alias: mode)
        reply? = mode == :reply_demonitor

        assert deliver_through(ref, [1, 2]) == if(reply?, do: [1], else: [1, 2])
        assert :erlang.demonitor(ref, [:info]) == not reply?
      end
    end

    test "the last one of repeated options wins" do
      pid = spawn(fn -> Process.sleep(:infinity) end)

      ref =
        :erlang.monitor(:process, pid,
          tag: :a,
          alias: :reply_demonitor,
          tag: :b,
          alias: :explicit_unalias
        )

      Process.exit(pid, :my_reason)

      assert_receive {:b, ^ref, :process, ^pid, :my_reason}
      assert :erlang.unalias(ref) == true
    end

    test "priority puts the DOWN message ahead when the process ends" do
      for {options, tag, ahead?} <- [
            {[], :DOWN, false},
            {[:priority], :DOWN, true},
            {[:priority, tag: :my_tag], :my_tag, true},
            {[:priority, alias: :demonitor], :DOWN, true}
          ] do
        pid = spawn(fn -> Process.sleep(:infinity) end)
        send(self(), :ordinary)
        ref = :erlang.monitor(:process, pid, options)
        Process.exit(pid, :my_reason)

        assert_down_order({tag, ref, :process, pid, :my_reason}, ahead?)
      end
    end

    test "priority puts a DOWN message sent at once ahead" do
      {dead_pid, monitor} = spawn_monitor(fn -> :ok end)
      assert_receive {:DOWN, ^monitor, :process, ^dead_pid, :normal}

      named_item = {:my_name, node()}
      port = closed_port()
      remote_pid = remote_pid()

      for {type, item, down_item, reason} <- [
            {:process, dead_pid, dead_pid, :noproc},
            {:process, :my_name, named_item, :noproc},
            {:process, remote_pid, remote_pid, :noconnection},
            {:port, port, port, :noproc},
            {:port, :my_name, named_item, :noproc}
          ],
          {options, ahead?} <- [
            {[], false},
            {[:priority], true},
            {[:priority, alias: :explicit_unalias], true}
          ] do
        send(self(), :ordinary)
        ref = :erlang.monitor(type, item, options)

        assert_down_order({:DOWN, ref, type, down_item, reason}, ahead?)
      end
    end

    test "raises ArgumentError if an option is invalid" do
      for option <- [
            :a,
            :alias,
            :tag,
            {:alias, :reply},
            {:alias, 1},
            {:tag, :a, :b},
            {:priority, true},
            {1, :a},
            1
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(3, "invalid option in list"),
                     {:erlang, :monitor, [:process, self(), [:priority, option]]}
      end
    end

    test "raises ArgumentError if the options are not a proper list" do
      for {options, message} <- [{:a, "not a list"}, {[:priority | :a], "not a proper list"}] do
        assert_error ArgumentError,
                     build_argument_error_msg(3, message),
                     {:erlang, :monitor, [:process, self(), options]}
      end
    end

    test "checks the options before the type and the item" do
      for args <- [[:a, self(), [:a]], [:process, 1, [:a]], [:time_offset, :a, [:a]]] do
        assert monitor_error_frame(args) ==
                 {:erlang, :monitor, args,
                  [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
      end
    end

    test "error frame carries the options for a bad type and a bad item" do
      assert monitor_error_frame([:a, 1, []]) ==
               {:erlang, :monitor, [:a, 1, []],
                [error_info: %{cause: :badtype, module: :erl_erts_errors}]}

      assert monitor_error_frame([:process, 1, []]) ==
               {:erlang, :monitor, [:process, 1, []], @erts_info}
    end

    defp monitor_error_frame(args) do
      apply(:erlang, :monitor, args)
    rescue
      _error -> hd(wrap_term(__STACKTRACE__))
    end
  end

  # On the server, the local node is `nonode@nohost` if the node is not alive. On the client it's
  # always `hologram_client`.
  describe "monitor_node/2" do
    test "local node, turned on" do
      assert :erlang.monitor_node(:nonode@nohost, true) == true
    end

    test "local node, turned off" do
      assert :erlang.monitor_node(:nonode@nohost, false) == true
    end

    test "another node" do
      assert_error ErlangError,
                   build_erlang_error_msg(":notalive"),
                   {:erlang, :monitor_node, [:a@host, true]}
    end

    # The client's message has a hint about the flag that the server's rescue doesn't show.
    test "another node and flag is not a boolean" do
      flag = wrap_term(2)

      assert catch_error(:erlang.monitor_node(:a@host, flag)) == :notalive
    end

    test "node is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom"),
                   {:erlang, :monitor_node, [1, true]}
    end

    test "flag is not a boolean" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a boolean ('true' or 'false')"),
                   {:erlang, :monitor_node, [:nonode@nohost, 2]}
    end

    test "node is not an atom and flag is not a boolean" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {1, "not an atom"},
                     {2, "not a boolean ('true' or 'false')"}
                   ]),
                   {:erlang, :monitor_node, [1, 2]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :erlang.monitor_node(:a@host, true)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :monitor_node, [:a@host, true], @erts_info}
    end
  end

  # On the server, the local node is `nonode@nohost` if the node is not alive. On the client it's
  # always `hologram_client`.
  describe "monitor_node/3" do
    test "local node, no options" do
      assert :erlang.monitor_node(:nonode@nohost, true, []) == true
    end

    test "local node, allow_passive_connect option" do
      assert :erlang.monitor_node(:nonode@nohost, true, [:allow_passive_connect]) == true
    end

    test "local node, turned off" do
      assert :erlang.monitor_node(:nonode@nohost, false, []) == true
    end

    test "another node" do
      assert_error ErlangError,
                   build_erlang_error_msg(":notalive"),
                   {:erlang, :monitor_node, [:a@host, true, []]}
    end

    # The client's message has a hint about the flag that the server's rescue doesn't show.
    test "another node and flag is not a boolean" do
      flag = wrap_term(2)

      assert catch_error(:erlang.monitor_node(:a@host, flag, [])) == :notalive
    end

    test "another node and unknown option" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid option in list"),
                   {:erlang, :monitor_node, [:a@host, true, [:bad]]}
    end

    test "node is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom"),
                   {:erlang, :monitor_node, [1, true, []]}
    end

    test "flag is not a boolean" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a boolean ('true' or 'false')"),
                   {:erlang, :monitor_node, [:nonode@nohost, 2, []]}
    end

    test "unknown option" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid option in list"),
                   {:erlang, :monitor_node,
                    [:nonode@nohost, true, [:allow_passive_connect, :bad]]}
    end

    test "option is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid option in list"),
                   {:erlang, :monitor_node, [:nonode@nohost, true, [1]]}
    end

    test "options are not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a list"),
                   {:erlang, :monitor_node, [:nonode@nohost, true, :allow_passive_connect]}
    end

    test "options are an improper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a proper list"),
                   {:erlang, :monitor_node,
                    [:nonode@nohost, true, [:allow_passive_connect | :bad]]}
    end

    test "node, flag and options are all wrong" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {1, "not an atom"},
                     {2, "not a boolean ('true' or 'false')"},
                     {3, "invalid option in list"}
                   ]),
                   {:erlang, :monitor_node, [1, 2, [:bad]]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :erlang.monitor_node(:a@host, true, [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :monitor_node, [:a@host, true, []], @erts_info}
    end

    test "error frame carries the badopt cause for bad options" do
      top_frame =
        try do
          :erlang.monitor_node(:nonode@nohost, true, [:bad])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :monitor_node, [:nonode@nohost, true, [:bad]],
                [
                  error_info: %{cause: :badopt, module: :erl_erts_errors}
                ]}
    end
  end

  describe "monotonic_time/0" do
    test "returns an integer" do
      assert is_integer(:erlang.monotonic_time())
    end

    test "is monotonic non-decreasing" do
      t1 = :erlang.monotonic_time()
      t2 = :erlang.monotonic_time()

      assert t2 >= t1
    end
  end

  describe "monotonic_time/1" do
    test "with valid atom unit" do
      assert is_integer(:erlang.monotonic_time(:second))
    end

    test "with valid integer unit" do
      assert is_integer(:erlang.monotonic_time(1000))
    end

    test "applies time unit conversion" do
      micro = :erlang.monotonic_time(:microsecond)
      nano = :erlang.monotonic_time(:nanosecond)

      # Use absolute values since monotonic_time can be negative
      abs_micro = abs(micro)
      abs_nano = abs(nano)

      # Allow small timing drift between calls
      assert abs_nano >= abs_micro * 999
      assert abs_nano <= abs_micro * 1001 + 1000
    end

    test "raises ArgumentError when argument is not atom or integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid time unit"),
                   {:erlang, :monotonic_time, [1.0]}
    end

    test "raises ArgumentError when atom argument is not a valid time unit" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid time unit"),
                   {:erlang, :monotonic_time, [:invalid]}
    end

    test "raises ArgumentError when integer argument is 0" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid time unit"),
                   {:erlang, :monotonic_time, [0]}
    end

    test "raises ArgumentError when integer argument is negative" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid time unit"),
                   {:erlang, :monotonic_time, [-1]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:bad)

      top_frame =
        try do
          :erlang.monotonic_time(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :monotonic_time, [:bad], @erts_info}
    end
  end

  # On the server, node/0 returns `nonode@nohost` if the node is not alive,
  # or the actual node name if it is. On the client it always returns `hologram_client`.
  describe "node/0" do
    test "returns local node" do
      assert :erlang.node() == :nonode@nohost
    end
  end

  # On the server, the local node's identifiers give `nonode@nohost` if the node is not alive,
  # or the actual node name if it is. On the client they always give `hologram_client`.
  describe "node/1" do
    test "local node's PID" do
      term = pid("0.11.222")

      assert :erlang.node(term) == :nonode@nohost
    end

    test "another node's PID" do
      term = build_pid(:a@host, 11, 222, 1)

      assert :erlang.node(term) == :a@host
    end

    test "local node's port" do
      term = port("0.5")

      assert :erlang.node(term) == :nonode@nohost
    end

    test "another node's port" do
      term = build_port(:a@host, 5, 1)

      assert :erlang.node(term) == :a@host
    end

    test "local node's reference" do
      term = make_ref()

      assert :erlang.node(term) == :nonode@nohost
    end

    test "another node's reference" do
      term = build_ref(:a@host, 1, [1, 2, 3])

      assert :erlang.node(term) == :a@host
    end

    test "not a PID, port or reference" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a pid"),
                   {:erlang, :node, [:abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.node(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :node, [:abc], @erts_info}
    end
  end

  describe "nodes/0" do
    test "returns an empty list" do
      assert :erlang.nodes() == []
    end
  end

  # On the server, the local node is `nonode@nohost` if the node is not alive. On the client it's
  # always `hologram_client`. Other tests leave nodes behind on the server, so there the known nodes
  # are checked by membership.
  describe "nodes/1" do
    test "visible" do
      assert :erlang.nodes(:visible) == []
    end

    test "hidden" do
      assert :erlang.nodes(:hidden) == []
    end

    test "connected" do
      assert :erlang.nodes(:connected) == []
    end

    test "this" do
      assert :erlang.nodes(:this) == [:nonode@nohost]
    end

    test "known, with a PID of another node" do
      pid = build_pid(:a@host, 11, 222, 1)
      nodes = :erlang.nodes(:known)

      assert :a@host in nodes
      assert List.last(nodes) == :nonode@nohost
      assert :erlang.node(pid) == :a@host
    end

    test "known, with PIDs of two other nodes" do
      pid_1 = build_pid(:b@host, 11, 222, 1)
      pid_2 = build_pid(:a@host, 11, 222, 1)
      nodes = :erlang.nodes(:known)

      assert :b@host in nodes
      assert :a@host in nodes
      assert List.last(nodes) == :nonode@nohost
      assert :erlang.node(pid_1) == :b@host
      assert :erlang.node(pid_2) == :a@host
    end

    test "empty list" do
      assert :erlang.nodes([]) == []
    end

    test "list of types" do
      assert :erlang.nodes([:visible, :this]) == [:nonode@nohost]
    end

    test "list with a duplicated type" do
      assert :erlang.nodes([:this, :this]) == [:nonode@nohost]
    end

    test "list of types with a node in common" do
      pid = build_pid(:a@host, 11, 222, 1)
      nodes = :erlang.nodes([:this, :known])

      assert :a@host in nodes
      assert Enum.count(nodes, &(&1 == :nonode@nohost)) == 1
      assert List.last(nodes) == :nonode@nohost
      assert :erlang.node(pid) == :a@host
    end

    test "invalid type" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid node type"),
                   {:erlang, :nodes, [:abc]}
    end

    test "list with an invalid type" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list of valid node types"),
                   {:erlang, :nodes, [[:this, :abc]]}
    end

    test "list with an item that isn't an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list of valid node types"),
                   {:erlang, :nodes, [[1]]}
    end

    test "improper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list of valid node types"),
                   {:erlang, :nodes, [[:this | :known]]}
    end

    test "not an atom or a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(
                     1,
                     "not a valid node type or list of valid node types"
                   ),
                   {:erlang, :nodes, [1]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.nodes(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :nodes, [:abc], @erts_info}
    end
  end

  # On the server, the local node is `nonode@nohost` if the node is not alive. On the client it's
  # always `hologram_client`. Other tests leave nodes behind on the server, so there the known nodes
  # are checked by membership.
  describe "nodes/2" do
    test "empty options" do
      assert :erlang.nodes(:this, %{}) == [{:nonode@nohost, %{}}]
    end

    test "connection_id" do
      assert :erlang.nodes(:this, %{connection_id: true}) == [
               {:nonode@nohost, %{connection_id: :undefined}}
             ]
    end

    test "node_type" do
      assert :erlang.nodes(:this, %{node_type: true}) == [{:nonode@nohost, %{node_type: :this}}]
    end

    test "both options" do
      assert :erlang.nodes(:this, %{connection_id: true, node_type: true}) == [
               {:nonode@nohost, %{connection_id: :undefined, node_type: :this}}
             ]
    end

    test "options set to false" do
      assert :erlang.nodes(:this, %{connection_id: false, node_type: false}) == [
               {:nonode@nohost, %{}}
             ]
    end

    test "known, with a PID of another node" do
      pid = build_pid(:a@host, 11, 222, 1)
      nodes = :erlang.nodes(:known, %{connection_id: true, node_type: true})

      assert {:a@host, %{connection_id: :undefined, node_type: :known}} in nodes

      assert List.last(nodes) ==
               {:nonode@nohost, %{connection_id: :undefined, node_type: :this}}

      assert :erlang.node(pid) == :a@host
    end

    test "type with no nodes" do
      assert :erlang.nodes(:visible, %{node_type: true}) == []
    end

    test "list of types" do
      assert :erlang.nodes([:visible, :this], %{node_type: true}) == [
               {:nonode@nohost, %{node_type: :this}}
             ]
    end

    test "invalid type" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid node type"),
                   {:erlang, :nodes, [:abc, %{}]}
    end

    test "list with an invalid type" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list of valid node types"),
                   {:erlang, :nodes, [[:this, :abc], %{}]}
    end

    test "list with an item that isn't an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list of valid node types"),
                   {:erlang, :nodes, [[1], %{}]}
    end

    test "types not an atom or a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(
                     1,
                     "not a valid node type or list of valid node types"
                   ),
                   {:erlang, :nodes, [1, %{}]}
    end

    test "improper list of valid types" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :nodes, [[:this | :known], %{}]}
    end

    test "improper list with an invalid tail" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :nodes, [[:this | :abc], %{}]}
    end

    test "improper list of valid types, options not a map" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :nodes, [[:this | :known], 1]}
    end

    test "improper list with an invalid type before the tail" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list of valid node types"),
                   {:erlang, :nodes, [[:abc | :this], %{}]}
    end

    test "improper list with an invalid type before the tail, options not a map" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {1, "not a list of valid node types"},
                     {2, "not a map"}
                   ]),
                   {:erlang, :nodes, [[:abc | :this], 1]}
    end

    test "options not a map" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a map"),
                   {:erlang, :nodes, [:this, 1]}
    end

    test "unknown option" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid options in map"),
                   {:erlang, :nodes, [:this, %{abc: true}]}
    end

    test "unknown option next to a valid one" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid options in map"),
                   {:erlang, :nodes, [:this, %{abc: true, node_type: true}]}
    end

    test "option key not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid options in map"),
                   {:erlang, :nodes, [:this, %{1 => true}]}
    end

    test "option value not a boolean" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid options in map"),
                   {:erlang, :nodes, [:this, %{node_type: 1}]}
    end

    test "invalid type, options not a map" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {1, "not a valid node type"},
                     {2, "not a map"}
                   ]),
                   {:erlang, :nodes, [:abc, 1]}
    end

    test "list with an invalid type, unknown option" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {1, "not a list of valid node types"},
                     {2, "invalid options in map"}
                   ]),
                   {:erlang, :nodes, [[:abc], %{abc: true}]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.nodes(arg, %{})
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :nodes, [:abc, %{}], @erts_info}
    end
  end

  describe "not/1" do
    test "true" do
      assert :erlang.not(true) == false
    end

    test "false" do
      assert :erlang.not(false) == true
    end

    test "not boolean" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :not, ["abc"]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.not(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :not, [1], @erts_info}
    end
  end

  # The module is wrapped, since a direct call gives a deprecation warning.
  describe "now/0" do
    test "returns a 3-tuple of non-negative integers" do
      assert {mega_secs, secs, micro_secs} = wrap_term(:erlang).now()

      assert is_integer(mega_secs) and mega_secs >= 0
      assert is_integer(secs) and secs in 0..999_999
      assert is_integer(micro_secs) and micro_secs in 0..999_999
    end

    test "is close to the system time" do
      before = :os.system_time(:second)
      {mega_secs, secs, _micro_secs} = wrap_term(:erlang).now()
      after_call = :os.system_time(:second)

      # The value can be a bit ahead of the system time after many calls in a row.
      assert (mega_secs * 1_000_000 + secs) in (before - 1)..(after_call + 1)
    end

    test "returns a value above the previous one each time it is called" do
      values = Enum.map(1..1_000, fn _index -> wrap_term(:erlang).now() end)

      sorted_unique_values =
        values
        |> Enum.sort()
        |> Enum.uniq()

      assert values == sorted_unique_values
    end
  end

  describe "open_port/2" do
    # A valid {:spawn, _} or {:fd, _, _} opens a port on the BEAM, so only the JavaScript tests have those.

    test "program that does not exist" do
      assert_error ErlangError,
                   build_erlang_error_msg(":enoent"),
                   {:erlang, :open_port, [{:spawn_executable, "/nosuch_hologram"}, []]}
    end

    test "program that does not exist, args option" do
      assert_error ErlangError,
                   build_erlang_error_msg(":enoent"),
                   {:erlang, :open_port, [{:spawn_executable, "/nosuch_hologram"}, [args: ["a"]]]}
    end

    test "driver that does not exist" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid port name"),
                   {:erlang, :open_port, [{:spawn_driver, "nosuch_hologram"}, []]}
    end

    test "name is not a tuple" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :open_port, [:abc, []]}
    end

    test "name is an empty tuple" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid port name"),
                   {:erlang, :open_port, [{}, []]}
    end

    test "name of an unknown kind" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid port name"),
                   {:erlang, :open_port, [{:abc, "nosuch_hologram"}, []]}
    end

    test "args option for a command" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "must be spawn_executable"),
                   {:erlang, :open_port, [{:spawn, "nosuch_hologram"}, [args: []]]}
    end

    test "directory is not a name" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid port name"),
                   {:erlang, :open_port, [{:spawn_executable, "/nosuch_hologram"}, [cd: 1]]}
    end

    test "unknown option" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid option in list"),
                   {:erlang, :open_port, [{:spawn_executable, "/nosuch_hologram"}, [:abc]]}
    end

    test "options are not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid option in list"),
                   {:erlang, :open_port, [{:spawn_executable, "/nosuch_hologram"}, :abc]}
    end

    test "options are an improper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid option in list"),
                   {:erlang, :open_port,
                    [{:spawn_executable, "/nosuch_hologram"}, [:binary | :eof]]}
    end

    test "name is not a tuple and an unknown option" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {1, "not a tuple"},
                     {2, "invalid option in list"}
                   ]),
                   {:erlang, :open_port, [:abc, [:abc]]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term({})

      top_frame =
        try do
          :erlang.open_port(arg, [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :open_port, [{}, []], @erts_info}
    end

    test "error frame carries args and error_info with the badopt cause" do
      arg = wrap_term({})

      top_frame =
        try do
          :erlang.open_port(arg, [:abc])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :open_port, [{}, [:abc]],
                [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
    end
  end

  describe "or/2" do
    test "true or true" do
      assert apply(:erlang, :or, wrap_term([true, true])) == true
    end

    test "true or false" do
      assert apply(:erlang, :or, wrap_term([true, false])) == true
    end

    test "false or true" do
      assert apply(:erlang, :or, wrap_term([false, true])) == true
    end

    test "false or false" do
      assert apply(:erlang, :or, wrap_term([false, false])) == false
    end

    test "raises ArgumentError if the first argument is not a boolean" do
      assert_error ArgumentError, "argument error", {:erlang, :or, [:abc, true]}
    end

    test "raises ArgumentError if the second argument is not a boolean" do
      assert_error ArgumentError, "argument error", {:erlang, :or, [true, :abc]}
    end

    test "raises ArgumentError if the first argument decides the result but the second is not a boolean" do
      assert_error ArgumentError, "argument error", {:erlang, :or, [true, 1]}
    end

    test "error frame carries args and error_info" do
      module = wrap_term(:erlang)

      top_frame =
        try do
          module.or(1, true)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :or, [1, true], @erts_info}
    end
  end

  describe "phash/2" do
    test "atom" do
      assert phash(:abc) == 26_500
    end

    test "atom with a latin1 character" do
      assert phash(:é) == 234
    end

    test "atom with a character beyond latin1" do
      assert phash(:日本) == 251_805_805
    end

    test "atom long enough to wrap the hash" do
      assert phash(:"a much longer atom name that overflows the hash twice") == 8_392_614
    end

    test "empty atom" do
      assert phash(:"") == 1
    end

    test "atom after another term" do
      assert phash({:abc}) == 915_833_699
    end

    test "zero" do
      assert phash(0) == 1
    end

    test "positive integer" do
      assert phash(123) == 3_732_090_138
    end

    test "negative integer" do
      assert phash(-123) == 504_357_880
    end

    test "small negative integer" do
      assert phash(-5) == 4_105_959_050
    end

    test "-2^27" do
      term = -Integer.pow(2, 27)
      assert phash(term) == 2_147_489_129
    end

    test "2^27 - 1" do
      term = Integer.pow(2, 27) - 1
      assert phash(term) == 1_192_343_453
    end

    test "2^27" do
      term = Integer.pow(2, 27)
      assert phash(term) == 2_147_483_673
    end

    test "-2^27 - 1" do
      term = -Integer.pow(2, 27) - 1
      assert phash(term) == 3_827_674_398
    end

    test "2^32" do
      term = Integer.pow(2, 32)
      assert phash(term) == 2_788_898_428
    end

    test "2^64 - 1" do
      term = Integer.pow(2, 64) - 1
      assert phash(term) == 966_800_009
    end

    test "2^64" do
      term = Integer.pow(2, 64)
      assert phash(term) == 2_788_898_428
    end

    test "negative big integer" do
      term = -Integer.pow(2, 130)
      assert phash(term) == 2_425_773_781
    end

    test "float" do
      assert phash(1.5) == 1_073_217_537
    end

    test "0.0" do
      assert phash(0.0) == 1
    end

    test "-0.0, like 0.0" do
      assert phash(-0.0) == 1
    end

    test "empty binary" do
      assert phash("") == 1
    end

    test "binary under 12 bytes" do
      assert phash("hello") == 476_327_964
    end

    test "binary of 12 bytes" do
      assert phash("hello world!") == 625_310_646
    end

    test "binary over 12 bytes" do
      assert phash("hello world!!") == 3_968_928_950
    end

    test "binary that isn't text" do
      assert phash(<<1, 2, 255>>) == 3_909_090_682
    end

    test "bitstring with leftover bits" do
      assert phash(<<1, 2, 5::5>>) == 3_363_651_576
    end

    test "bitstring under 1 byte" do
      assert phash(<<1::3>>) == 1_345_689_961
    end

    test "empty list" do
      assert phash([]) == 2
    end

    test "byte list" do
      assert phash([1, 2]) == 1_096_597_535
    end

    test "list with bytes and other items" do
      assert phash([1, 2, :a, 3, 256]) == 793_437_714
    end

    test "list with a nested list of bytes and other items" do
      assert phash([[1, :a], 2, :b]) == 1_582_883_309
    end

    test "list with integers next to the byte range" do
      assert phash([255, 256, -1]) == 1_958_111_569
    end

    test "improper list with a byte" do
      assert phash([1 | 2]) == 2_402_949_552
    end

    test "improper list with no bytes" do
      assert phash([:a | :b]) == 4_159_696_708
    end

    test "nested list" do
      assert phash([[1], [[:a], 2]]) == 650_189_165
    end

    test "empty tuple" do
      assert phash({}) == 1
    end

    test "tuple" do
      assert phash({1, :a, "x"}) == 3_493_925_601
    end

    test "empty map" do
      assert phash(%{}) == 1_113_425_985
    end

    test "map" do
      assert phash(%{a: 1, b: 2}) == 2_251_123_467
    end

    test "map with over 32 keys" do
      term = Map.new(1..40, &{&1, &1 * 2})
      assert phash(term) == 1_554_451_579
    end

    test "nested map" do
      assert phash(%{a: %{b: 1}, c: 2}) == 2_386_035_241
    end

    test "map inside a tuple" do
      assert phash({%{a: 1}, 2}) == 3_507_274_550
    end

    test "pid" do
      term = build_pid(:a@host, 11, 5, 1)
      assert phash(term) == 2_392_405_116
    end

    test "port" do
      term = build_port(:a@host, 5, 1)
      assert phash(term) == 3_777_324_194
    end

    test "port with a number over 2^32" do
      term = build_port(:a@host, 5_000_000_007, 1)
      assert phash(term) == 3_443_565_512
    end

    test "reference" do
      term = build_ref(:a@host, 1, [11, 22, 33])
      assert phash(term) == 1_438_165_552
    end

    test "capture of an Elixir function" do
      assert phash(&Enum.map/2) == 3_304_570_586
    end

    test "capture of an Erlang function" do
      assert phash(&:lists.map/2) == 904_024_396
    end

    test "deeply nested list" do
      term = Enum.reduce(1..200_000, [], fn _i, acc -> [acc] end)
      assert phash(term) == 3_299_406_914
    end

    # OTP 28 has no native records.
    if String.to_integer(System.otp_release()) >= 29 do
      test "native record with no fields" do
        record = Hologram.NativeRecord.from_parts(:nr, :empty, true, [])
        assert phash(record) == 3_313_950_340
      end

      test "exported native record" do
        record = Hologram.NativeRecord.from_parts(:nr, :point, true, x: 1)
        assert phash(record) == 2_646_475_405
      end

      test "non-exported native record" do
        record = Hologram.NativeRecord.from_parts(:nr, :point, false, x: 1)
        assert phash(record) == 3_212_439_024
      end
    end

    test "small range" do
      assert phash(:abc, 1000) == 500
    end

    test "range of 1" do
      assert phash(:abc, 1) == 1
    end

    test "raises ArgumentError if the range is 0" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   {:erlang, :phash, [:abc, 0]}
    end

    test "raises ArgumentError if the range is negative" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   {:erlang, :phash, [:abc, -1]}
    end

    test "raises ArgumentError if the range is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an integer"),
                   {:erlang, :phash, [:abc, 1.0]}
    end

    test "raises ArgumentError if the range is over 2^32" do
      assert_error ArgumentError, "argument error", {:erlang, :phash, [:abc, 4_294_967_297]}
    end

    test "error frame carries args and error_info" do
      range = wrap_term(0)

      top_frame =
        try do
          phash(:abc, range)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :phash, [:abc, 0], @erts_info}
    end
  end

  describe "phash2/1" do
    test "keeps the low 27 bits of the hash" do
      assert :erlang.phash2([]) == 113_427_502
    end

    test "hash under 2^27" do
      assert :erlang.phash2(:abc) == 26_499
    end
  end

  # The range of 2^32 gives the whole hash.
  describe "phash2/2" do
    test "atom" do
      assert :erlang.phash2(:abc, 4_294_967_296) == 26_499
    end

    test "atom with a latin1 character" do
      assert :erlang.phash2(:é, 4_294_967_296) == 233
    end

    test "atom with a character beyond latin1" do
      assert :erlang.phash2(:日本, 4_294_967_296) == 251_805_804
    end

    test "atom long enough to wrap the hash" do
      assert :erlang.phash2(
               :"a much longer atom name that overflows the hash twice",
               4_294_967_296
             ) == 8_392_613
    end

    test "empty atom" do
      assert :erlang.phash2(:"", 4_294_967_296) == 0
    end

    test "atom after another term" do
      assert :erlang.phash2({:abc}, 4_294_967_296) == 2_032_039_329
    end

    test "zero" do
      assert :erlang.phash2(0, 4_294_967_296) == 3_175_731_469
    end

    test "positive integer" do
      assert :erlang.phash2(123, 4_294_967_296) == 1_784_059_606
    end

    test "negative integer" do
      assert :erlang.phash2(-123, 4_294_967_296) == 2_831_902_324
    end

    test "-2^27" do
      term = -Integer.pow(2, 27)
      assert :erlang.phash2(term, 4_294_967_296) == 874_979_335
    end

    test "2^27 - 1" do
      term = Integer.pow(2, 27) - 1
      assert :erlang.phash2(term, 4_294_967_296) == 4_273_352_567
    end

    test "2^27" do
      term = Integer.pow(2, 27)
      assert :erlang.phash2(term, 4_294_967_296) == 2_562_491_755
    end

    test "-2^27 - 1" do
      term = -Integer.pow(2, 27) - 1
      assert :erlang.phash2(term, 4_294_967_296) == 1_418_916_782
    end

    test "2^32" do
      term = Integer.pow(2, 32)
      assert :erlang.phash2(term, 4_294_967_296) == 2_108_323_275
    end

    test "2^64 - 1" do
      term = Integer.pow(2, 64) - 1
      assert :erlang.phash2(term, 4_294_967_296) == 321_870_806
    end

    test "2^64" do
      term = Integer.pow(2, 64)
      assert :erlang.phash2(term, 4_294_967_296) == 2_519_041_713
    end

    test "negative big integer" do
      term = -Integer.pow(2, 130)
      assert :erlang.phash2(term, 4_294_967_296) == 552_595_767
    end

    test "float" do
      assert :erlang.phash2(1.5, 4_294_967_296) == 2_023_646_235
    end

    test "0.0" do
      assert :erlang.phash2(0.0, 4_294_967_296) == 423_528_920
    end

    test "-0.0, like 0.0" do
      assert :erlang.phash2(-0.0, 4_294_967_296) == 423_528_920
    end

    test "empty binary" do
      assert :erlang.phash2("", 4_294_967_296) == 147_926_629
    end

    test "binary under 12 bytes" do
      assert :erlang.phash2("hello", 4_294_967_296) == 1_658_093_459
    end

    test "binary of 12 bytes" do
      assert :erlang.phash2("hello world!", 4_294_967_296) == 965_223_795
    end

    test "binary over 12 bytes" do
      assert :erlang.phash2("hello world!!", 4_294_967_296) == 2_552_201_628
    end

    test "binary that isn't text" do
      assert :erlang.phash2(<<1, 2, 255>>, 4_294_967_296) == 2_144_384_101
    end

    test "bitstring with leftover bits" do
      assert :erlang.phash2(<<1, 2, 5::5>>, 4_294_967_296) == 3_057_004_998
    end

    test "bitstring under 1 byte" do
      assert :erlang.phash2(<<1::3>>, 4_294_967_296) == 3_965_351_140
    end

    test "empty list" do
      assert :erlang.phash2([], 4_294_967_296) == 3_468_870_702
    end

    test "byte list with no leftover bytes" do
      assert :erlang.phash2([1, 2, 3, 4], 4_294_967_296) == 1_029_573_448
    end

    test "byte list with leftover bytes" do
      assert :erlang.phash2([1, 2, 3, 4, 5, 6], 4_294_967_296) == 3_827_357_235
    end

    test "list with bytes and other items" do
      assert :erlang.phash2([1, 2, :a, 3, 256], 4_294_967_296) == 1_432_785_149
    end

    test "list with integers next to the byte range" do
      assert :erlang.phash2([255, 256, -1], 4_294_967_296) == 3_936_543_069
    end

    test "improper list with a byte" do
      assert :erlang.phash2([1 | 2], 4_294_967_296) == 3_844_221_178
    end

    test "improper list with no bytes" do
      assert :erlang.phash2([:a | :b], 4_294_967_296) == 2_356_411_656
    end

    test "nested list" do
      assert :erlang.phash2([[1], [[:a], 2]], 4_294_967_296) == 571_479_868
    end

    test "empty tuple" do
      assert :erlang.phash2({}, 4_294_967_296) == 221_703_996
    end

    test "tuple" do
      assert :erlang.phash2({1, :a, "x"}, 4_294_967_296) == 2_382_252_364
    end

    test "empty map" do
      assert :erlang.phash2(%{}, 4_294_967_296) == 844_985_373
    end

    test "map" do
      assert :erlang.phash2(%{a: 1, b: 2}, 4_294_967_296) == 1_982_682_855
    end

    test "map with over 32 keys" do
      term = Map.new(1..40, &{&1, &1 * 2})
      assert :erlang.phash2(term, 4_294_967_296) == 1_286_010_967
    end

    test "nested map" do
      assert :erlang.phash2(%{a: %{b: 1}, c: 2}, 4_294_967_296) == 2_117_594_629
    end

    test "map inside a tuple" do
      assert :erlang.phash2({%{a: 1}, 2}, 4_294_967_296) == 674_598_296
    end

    test "pid" do
      term = build_pid(:a@host, 11, 5, 1)
      assert :erlang.phash2(term, 4_294_967_296) == 3_001_080_532
    end

    test "port" do
      term = build_port(:a@host, 5, 1)
      assert :erlang.phash2(term, 4_294_967_296) == 2_004_953_508
    end

    test "port with a number over 2^32" do
      term = build_port(:a@host, 5_000_000_007, 1)
      assert :erlang.phash2(term, 4_294_967_296) == 2_859_030_588
    end

    test "reference" do
      term = build_ref(:a@host, 1, [11, 22, 33])
      assert :erlang.phash2(term, 4_294_967_296) == 778_779_601
    end

    test "capture of an Elixir function" do
      assert :erlang.phash2(&Enum.map/2, 4_294_967_296) == 3_561_230_584
    end

    test "capture of an Erlang function" do
      assert :erlang.phash2(&:lists.map/2, 4_294_967_296) == 840_287_883
    end

    test "deeply nested list" do
      term = Enum.reduce(1..200_000, [], fn _i, acc -> [acc] end)
      assert :erlang.phash2(term, 4_294_967_296) == 4_086_731_718
    end

    # OTP 28 has no native records.
    if String.to_integer(System.otp_release()) >= 29 do
      test "native record with no fields" do
        record = Hologram.NativeRecord.from_parts(:nr, :empty, true, [])
        assert :erlang.phash2(record, 4_294_967_296) == 318_950_346
      end

      test "exported native record" do
        record = Hologram.NativeRecord.from_parts(:nr, :point, true, x: 1)
        assert :erlang.phash2(record, 4_294_967_296) == 104_362_012
      end

      test "non-exported native record" do
        record = Hologram.NativeRecord.from_parts(:nr, :point, false, x: 1)
        assert :erlang.phash2(record, 4_294_967_296) == 1_393_367_639
      end
    end

    test "small range" do
      assert :erlang.phash2(:abc, 1000) == 499
    end

    test "range of 1" do
      assert :erlang.phash2(:abc, 1) == 0
    end

    test "raises ArgumentError if the range is 0" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   {:erlang, :phash2, [:abc, 0]}
    end

    test "raises ArgumentError if the range is negative" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   {:erlang, :phash2, [:abc, -1]}
    end

    test "raises ArgumentError if the range is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an integer"),
                   {:erlang, :phash2, [:abc, 1.0]}
    end

    test "raises ArgumentError if the range is over 2^32" do
      assert_error ArgumentError, "argument error", {:erlang, :phash2, [:abc, 4_294_967_297]}
    end

    test "error frame carries args and error_info" do
      range = wrap_term(0)

      top_frame =
        try do
          :erlang.phash2(:abc, range)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :phash2, [:abc, 0], @erts_info}
    end
  end

  describe "pid_to_list/1" do
    test "single digit segments" do
      pid = pid("0.1.2")

      assert :erlang.pid_to_list(pid) == ~c"<0.1.2>"
    end

    test "multi-digit segments" do
      pid = pid("0.11.222")

      assert :erlang.pid_to_list(pid) == ~c"<0.11.222>"
    end

    test "server node PID" do
      # The node number is the server's own.
      assert to_string(:erlang.pid_to_list(remote_pid())) =~ ~r/^<[1-9]\d*\.1\.0>$/
    end

    test "not a pid" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a pid"),
                   {:erlang, :pid_to_list, [123]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.pid_to_list(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :pid_to_list, [:abc], @erts_info}
    end
  end

  describe "port_call/2" do
    test "closed local port" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :port_call, [closed_port(), :abc]}
    end

    test "server node port" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :port_call, [remote_port(), :abc]}
    end

    test "atom that names no port" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :port_call, [:nosuch_hologram, :abc]}
    end

    test "not a port" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :port_call, [1, :abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.port_call(arg, :abc)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :port_call, [1, :abc], @erts_info}
    end
  end

  describe "port_call/3" do
    test "closed local port" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :port_call, [closed_port(), 0, :abc]}
    end

    test "server node port" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a local port"),
                   {:erlang, :port_call, [remote_port(), 0, :abc]}
    end

    test "atom that names no port" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :port_call, [:nosuch_hologram, 0, :abc]}
    end

    test "not a port" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a port"),
                   {:erlang, :port_call, [1, 0, :abc]}
    end

    test "operation is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an integer"),
                   {:erlang, :port_call, [closed_port(), :abc, :abc]}
    end

    test "operation is out of range" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   {:erlang, :port_call, [closed_port(), -1, :abc]}
    end

    test "not a port and the operation is not an integer" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([{1, "not a port"}, {2, "not an integer"}]),
                   {:erlang, :port_call, [1, :abc, :abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.port_call(arg, 0, :abc)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :port_call, [1, 0, :abc], @erts_info}
    end
  end

  describe "port_close/1" do
    test "closed local port" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :port_close, [closed_port()]}
    end

    test "server node port" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a local port"),
                   {:erlang, :port_close, [remote_port()]}
    end

    test "atom that names no port" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :port_close, [:nosuch_hologram]}
    end

    test "not a port" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a port"),
                   {:erlang, :port_close, [1]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.port_close(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :port_close, [1], @erts_info}
    end
  end

  describe "port_command/2" do
    test "closed local port" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :port_command, [closed_port(), "abc"]}
    end

    test "server node port" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a local port"),
                   {:erlang, :port_command, [remote_port(), "abc"]}
    end

    test "atom that names no port" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :port_command, [:nosuch_hologram, "abc"]}
    end

    test "not a port" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a port"),
                   {:erlang, :port_command, [1, "abc"]}
    end

    test "data is not iodata" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an iodata term"),
                   {:erlang, :port_command, [closed_port(), :abc]}
    end

    test "not a port and the data is not iodata" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([{1, "not a port"}, {2, "not an iodata term"}]),
                   {:erlang, :port_command, [1, :abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.port_command(arg, "abc")
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :port_command, [1, "abc"], @erts_info}
    end
  end

  describe "port_command/3" do
    test "closed local port" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :port_command, [closed_port(), "abc", []]}
    end

    test "closed local port, valid options" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :port_command, [closed_port(), "abc", [:force, :nosuspend]]}
    end

    test "server node port" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a local port"),
                   {:erlang, :port_command, [remote_port(), "abc", []]}
    end

    test "atom that names no port" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :port_command, [:nosuch_hologram, "abc", []]}
    end

    test "not a port" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a port"),
                   {:erlang, :port_command, [1, "abc", []]}
    end

    test "data is not iodata" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an iodata term"),
                   {:erlang, :port_command, [closed_port(), :abc, []]}
    end

    test "unknown option" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid option in list"),
                   {:erlang, :port_command, [closed_port(), "abc", [:abc]]}
    end

    test "options are not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a list"),
                   {:erlang, :port_command, [closed_port(), "abc", :abc]}
    end

    test "options are an improper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a proper list"),
                   {:erlang, :port_command, [closed_port(), "abc", [:force | :nosuspend]]}
    end

    test "all arguments are invalid" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {1, "not a port"},
                     {2, "not an iodata term"},
                     {3, "invalid option in list"}
                   ]),
                   {:erlang, :port_command, [1, :abc, [:abc]]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.port_command(arg, "abc", [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :port_command, [1, "abc", []], @erts_info}
    end

    test "error frame carries args and error_info with the badopt cause" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.port_command(arg, "abc", [:abc])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :port_command, [1, "abc", [:abc]],
                [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
    end
  end

  describe "port_connect/2" do
    test "closed local port" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :port_connect, [closed_port(), self()]}
    end

    test "server node port" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a local port"),
                   {:erlang, :port_connect, [remote_port(), self()]}
    end

    test "atom that names no port" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :port_connect, [:nosuch_hologram, self()]}
    end

    test "not a port" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a port"),
                   {:erlang, :port_connect, [1, self()]}
    end

    test "server node PID" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a local pid"),
                   {:erlang, :port_connect, [closed_port(), remote_pid()]}
    end

    test "not a PID" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a pid"),
                   {:erlang, :port_connect, [closed_port(), :abc]}
    end

    test "server node port and PID" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {1, "not a local port"},
                     {2, "not a local pid"}
                   ]),
                   {:erlang, :port_connect, [remote_port(), remote_pid()]}
    end

    test "not a port and not a PID" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([{1, "not a port"}, {2, "not a pid"}]),
                   {:erlang, :port_connect, [1, :abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.port_connect(arg, :abc)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :port_connect, [1, :abc], @erts_info}
    end
  end

  describe "port_control/3" do
    test "closed local port" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :port_control, [closed_port(), 0, "abc"]}
    end

    test "server node port" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a local port"),
                   {:erlang, :port_control, [remote_port(), 0, "abc"]}
    end

    test "atom that names no port" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :port_control, [:nosuch_hologram, 0, "abc"]}
    end

    test "not a port" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a port"),
                   {:erlang, :port_control, [1, 0, "abc"]}
    end

    test "operation is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an integer"),
                   {:erlang, :port_control, [closed_port(), :abc, "abc"]}
    end

    test "operation is out of range" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   {:erlang, :port_control, [closed_port(), -1, "abc"]}
    end

    test "data is not iodata" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not an iodata term"),
                   {:erlang, :port_control, [closed_port(), 0, :abc]}
    end

    test "all arguments are invalid" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {1, "not a port"},
                     {2, "not an integer"},
                     {3, "not an iodata term"}
                   ]),
                   {:erlang, :port_control, [1, :abc, :abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.port_control(arg, 0, "abc")
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :port_control, [1, 0, "abc"], @erts_info}
    end
  end

  describe "port_get_data/1" do
    test "closed local port" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :port_get_data, [closed_port()]}
    end

    test "server node port" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :port_get_data, [remote_port()]}
    end

    test "atom that names no port" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :port_get_data, [:nosuch_hologram]}
    end

    test "not a port" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :port_get_data, [1]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.port_get_data(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :port_get_data, [1], @erts_info}
    end
  end

  describe "port_info/1" do
    test "closed local port" do
      assert :erlang.port_info(closed_port()) == :undefined
    end

    test "server node port" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a local port"),
                   {:erlang, :port_info, [remote_port()]}
    end

    test "atom that names no port" do
      assert :erlang.port_info(:nosuch_hologram) == :undefined
    end

    test "not a port" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a port"),
                   {:erlang, :port_info, [1]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.port_info(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :port_info, [1], @erts_info}
    end
  end

  describe "port_info/2" do
    test "closed local port" do
      assert :erlang.port_info(closed_port(), :id) == :undefined
    end

    test "server node port" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a local port"),
                   {:erlang, :port_info, [remote_port(), :id]}
    end

    test "atom that names no port" do
      assert :erlang.port_info(:nosuch_hologram, :id) == :undefined
    end

    test "not a port" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a port"),
                   {:erlang, :port_info, [1, :id]}
    end

    test "unknown item, closed local port" do
      assert :erlang.port_info(closed_port(), :abc) == :undefined
    end

    test "unknown item, not a port" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a port"),
                   {:erlang, :port_info, [1, :abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.port_info(arg, :id)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :port_info, [1, :id],
                [error_info: %{cause: :badtype, module: :erl_erts_errors}]}
    end
  end

  describe "port_set_data/2" do
    test "closed local port" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :port_set_data, [closed_port(), :abc]}
    end

    test "server node port" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :port_set_data, [remote_port(), :abc]}
    end

    test "atom that names no port" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :port_set_data, [:nosuch_hologram, :abc]}
    end

    test "not a port" do
      assert_error ArgumentError,
                   "argument error",
                   {:erlang, :port_set_data, [1, :abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.port_set_data(arg, :abc)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :port_set_data, [1, :abc], @erts_info}
    end
  end

  describe "port_to_list/1" do
    test "local port" do
      port = :erlang.binary_to_term(<<131, 120, 119, 13, "nonode@nohost", 11::64, 0::32>>)

      assert :erlang.port_to_list(port) == ~c"#Port<0.11>"
    end

    test "ID over 2^53" do
      port =
        :erlang.binary_to_term(
          <<131, 120, 119, 13, "nonode@nohost", 9_007_199_254_740_993::64, 0::32>>
        )

      assert :erlang.port_to_list(port) == ~c"#Port<0.9007199254740993>"
    end

    test "server node port" do
      port = :erlang.binary_to_term(<<131, 120, 119, 6, "a@host", 5::64, 7::32>>)

      assert to_string(:erlang.port_to_list(port)) =~ ~r/^#Port<[1-9]\d*\.5>$/
    end

    test "not a port" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a port"),
                   {:erlang, :port_to_list, [123]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.port_to_list(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :port_to_list, [:abc], @erts_info}
    end
  end

  describe "posixtime_to_universaltime/1" do
    test "epoch" do
      assert :erlang.posixtime_to_universaltime(0) == {{1970, 1, 1}, {0, 0, 0}}
    end

    test "time after the epoch" do
      assert :erlang.posixtime_to_universaltime(1_700_000_000) == {{2023, 11, 14}, {22, 13, 20}}
    end

    test "time before the epoch" do
      assert :erlang.posixtime_to_universaltime(-1) == {{1969, 12, 31}, {23, 59, 59}}
    end

    test "start of year 0" do
      assert :erlang.posixtime_to_universaltime(-62_167_219_200) == {{-1, 12, 31}, {0, 0, 0}}
    end

    test "highest time" do
      assert :erlang.posixtime_to_universaltime(9_223_372_036_854_775_807) ==
               {{292_277_026_596, 12, 4}, {15, 30, 7}}
    end

    test "lowest time" do
      assert :erlang.posixtime_to_universaltime(-9_223_372_036_854_775_808) ==
               {{-292_277_022_657, 1, 26}, {8, 29, 52}}
    end

    test "leap day" do
      assert :erlang.posixtime_to_universaltime(1_709_164_800) == {{2024, 2, 29}, {0, 0, 0}}
    end

    test "round trips with universaltime_to_posixtime/1" do
      for time <- [
            0,
            1_700_000_000,
            -1,
            -86_401,
            951_782_400,
            -11_676_096_000,
            67_767_976_201_996_799
          ] do
        datetime = :erlang.posixtime_to_universaltime(time)

        assert :erlang.universaltime_to_posixtime(datetime) == time
      end
    end

    test "raises ArgumentError if the argument is above the 64-bit range" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an integer"),
                   {:erlang, :posixtime_to_universaltime, [9_223_372_036_854_775_808]}
    end

    test "raises ArgumentError if the argument is below the 64-bit range" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an integer"),
                   {:erlang, :posixtime_to_universaltime, [-9_223_372_036_854_775_809]}
    end

    test "raises ArgumentError if the argument is a float" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an integer"),
                   {:erlang, :posixtime_to_universaltime, [1.0]}
    end

    test "raises ArgumentError if the argument is an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an integer"),
                   {:erlang, :posixtime_to_universaltime, [:a]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:a)

      top_frame =
        try do
          :erlang.posixtime_to_universaltime(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :posixtime_to_universaltime, [:a], @erts_info}
    end
  end

  describe "process_flag/2" do
    test "sets trap_exit and gives its old value" do
      assert :erlang.process_flag(:trap_exit, true) === false
      assert {:trap_exit, true} == Process.info(self(), :trap_exit)

      assert :erlang.process_flag(:trap_exit, true) === true
      assert :erlang.process_flag(:trap_exit, false) === true
      assert {:trap_exit, false} == Process.info(self(), :trap_exit)

      assert :erlang.process_flag(:trap_exit, false) === false
    end

    test "sets trap_exit of the process that calls it" do
      test_pid = self()

      {pid, monitor} =
        spawn_monitor(fn ->
          :erlang.process_flag(:trap_exit, true)
          send(test_pid, {:trap_exit, Process.info(self(), :trap_exit)})
        end)

      assert_receive {:trap_exit, {:trap_exit, true}}
      assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}
      assert {:trap_exit, false} == Process.info(self(), :trap_exit)
    end

    test "sets the other flags and gives their old values" do
      run_in_new_process(fn ->
        for {flag, default, value} <- [
              {:async_dist, false, true},
              {:error_handler, :error_handler, :a},
              {:fullsweep_after, 65_535, 10},
              {:max_heap_size, max_heap_size(0), max_heap_size(5_000_000)},
              {:message_queue_data, :on_heap, :off_heap},
              {:min_bin_vheap_size, 46_422, 75_113},
              {:min_heap_size, 233, 376},
              {:priority, :normal, :max},
              {:save_calls, 0, 10_000},
              {:scheduler, 0, 1},
              {:sensitive, false, true}
            ] do
          assert :erlang.process_flag(flag, value) == default
          assert :erlang.process_flag(flag, default) == value
          assert :erlang.process_flag(flag, default) == default
        end
      end)
    end

    test "sets the flags of the process that calls it" do
      old_value = :erlang.process_flag(:priority, :normal)

      result =
        run_in_new_process(fn ->
          :erlang.process_flag(:priority, :high)
          :erlang.process_flag(:priority, :low)
        end)

      assert result == :high
      assert :erlang.process_flag(:priority, old_value) == :normal
    end

    test "keeps some values in another form" do
      run_in_new_process(fn ->
        for {flag, value, expected} <- [
              {:fullsweep_after, 65_536, 0},
              {:fullsweep_after, 70_000, 4_464},
              {:fullsweep_after, 2 ** 59 - 1, 65_535},
              {:min_bin_vheap_size, 0, 46_422},
              {:min_bin_vheap_size, 46_423, 75_113},
              {:min_heap_size, 0, 233},
              {:min_heap_size, 233, 233},
              {:min_heap_size, 234, 376},
              {:min_heap_size, 1_000, 1_598},
              {:min_heap_size, 1_599, 2_586},
              {:min_heap_size, 100_000, 121_536},
              {:min_heap_size, 1_000_000, 1_199_557},
              {:min_heap_size, 5_000_000, 5_157_867}
            ] do
          :erlang.process_flag(flag, value)
          assert :erlang.process_flag(flag, 0) == expected
        end
      end)
    end

    test "keeps max_heap_size as the full map, with defaults for the missing keys" do
      options = %{
        size: 5_000_000,
        kill: false,
        error_logger: false,
        include_shared_binaries: true,
        a: 1
      }

      run_in_new_process(fn ->
        :erlang.process_flag(:max_heap_size, options)

        assert :erlang.process_flag(:max_heap_size, 6_000_000) == Map.delete(options, :a)
        assert :erlang.process_flag(:max_heap_size, 0) == max_heap_size(6_000_000)
      end)
    end

    test "takes a max_heap_size from the process's min_heap_size up, or 0" do
      run_in_new_process(fn ->
        # Rounded up to 5_157_867
        :erlang.process_flag(:min_heap_size, 5_000_000)

        assert_error ArgumentError,
                     build_argument_error_msg(2, "invalid value for this process flag"),
                     {:erlang, :process_flag, [:max_heap_size, 5_157_866]}

        :erlang.process_flag(:max_heap_size, 5_157_867)

        # min_heap_size can go above the limit
        :erlang.process_flag(:min_heap_size, 5_157_868)

        assert :erlang.process_flag(:max_heap_size, 0) == max_heap_size(5_157_867)
      end)
    end

    @tag timeout: 120_000
    test "takes the smallest sizes and the missing max_heap_size options from the system flags" do
      result =
        eval_on_peer(
          quote do
            parent = self()

            flags = [
              max_heap_size: %{size: 5_000_000, kill: true},
              min_bin_vheap_size: 0,
              min_heap_size: 0
            ]

            # Runs before the system flags change, so its own flags still have the BEAM's defaults.
            pid =
              spawn(fn ->
                receive do
                  :go ->
                    values =
                      for {flag, value} <- flags do
                        before = :erlang.process_flag(flag, value)
                        {flag, before, :erlang.process_flag(flag, value)}
                      end

                    send(parent, {:values, values})
                end
              end)

            :erlang.system_flag(:min_heap_size, 1_000)
            :erlang.system_flag(:min_bin_vheap_size, 50_000)
            :erlang.system_flag(:max_heap_size, %{size: 0, error_logger: false, kill: false})
            send(pid, :go)

            receive do
              {:values, values} -> values
            end
          end
        )

      assert result == [
               {:max_heap_size, max_heap_size(0),
                %{max_heap_size(5_000_000) | error_logger: false}},
               {:min_bin_vheap_size, 46_422, 75_113},
               {:min_heap_size, 233, 1_598}
             ]
    end

    test "counts how many times monitor_nodes was turned on" do
      run_in_new_process(fn ->
        counts =
          for value <- [true, true, true, false, false] do
            :erlang.process_flag(:monitor_nodes, value)
          end

        assert counts == [0, 1, 2, 3, 0]
      end)
    end

    test "counts monitor_nodes separately for each set of options" do
      # The flags in one group share a counter
      groups = [
        [:monitor_nodes, {:monitor_nodes, []}],
        [
          {:monitor_nodes, %{}},
          {:monitor_nodes, %{nodedown_reason: false}},
          {:monitor_nodes, %{connection_id: false, nodedown_reason: false}}
        ],
        [{:monitor_nodes, %{node_type: :all}}],
        [
          {:monitor_nodes, %{node_type: :visible}},
          {:monitor_nodes, %{node_type: :visible, connection_id: false}}
        ],
        [{:monitor_nodes, %{node_type: :hidden}}],
        [{:monitor_nodes, %{nodedown_reason: true}}],
        [{:monitor_nodes, %{connection_id: true}}],
        [{:monitor_nodes, %{connection_id: true, nodedown_reason: true}}],
        [{:monitor_nodes, %{node_type: :all, connection_id: true}}]
      ]

      run_in_new_process(fn ->
        for group <- groups, {flag, index} <- Enum.with_index(group) do
          assert :erlang.process_flag(flag, true) == index
        end

        for [flag | _rest] = group <- groups do
          assert :erlang.process_flag(flag, false) == length(group)
        end
      end)
    end

    test "raises ArgumentError if the monitor_nodes options are invalid" do
      for options <- [
            :a,
            1,
            [:nodedown_reason],
            %{a: 1},
            %{1 => true},
            %{node_type: :a},
            %{node_type: 1},
            %{connection_id: 1},
            %{nodedown_reason: :a}
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "invalid value for this process flag"),
                     {:erlang, :process_flag, [{:monitor_nodes, options}, true]}
      end
    end

    test "raises ArgumentError if the monitor_nodes value is not a boolean" do
      for flag <- [:monitor_nodes, {:monitor_nodes, []}, {:monitor_nodes, %{}}] do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "invalid value for this process flag"),
                     {:erlang, :process_flag, [flag, 1]}
      end
    end

    test "raises ArgumentError if the value of another flag is invalid" do
      for {flag, value} <- [
            {:async_dist, 1},
            {:error_handler, 1},
            {:fullsweep_after, -1},
            {:fullsweep_after, 2 ** 59},
            {:max_heap_size, :a},
            {:max_heap_size, -1},
            {:max_heap_size, 2 ** 59},
            {:max_heap_size, 232},
            {:max_heap_size, %{}},
            {:max_heap_size, %{size: :a}},
            {:max_heap_size, %{size: 5_000_000, kill: 1}},
            {:message_queue_data, :mixed},
            {:min_bin_vheap_size, -1},
            {:min_bin_vheap_size, 2 ** 59},
            {:min_heap_size, :a},
            {:min_heap_size, -1},
            {:min_heap_size, 2 ** 59},
            {:priority, :a},
            {:priority, 1},
            {:save_calls, :a},
            {:save_calls, -1},
            {:save_calls, 10_001},
            {:scheduler, -1},
            {:scheduler, :a},
            {:sensitive, 1}
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "invalid value for this process flag"),
                     {:erlang, :process_flag, [flag, value]}
      end
    end

    test "raises ArgumentError if the trap_exit value is not a boolean" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid value for this process flag"),
                   {:erlang, :process_flag, [:trap_exit, 1]}
    end

    test "raises ArgumentError if the flag is an unknown atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid process flag"),
                   {:erlang, :process_flag, [:a, true]}
    end

    test "raises ArgumentError if the flag is not an atom" do
      for flag <- [1, {:a, 1}, {:monitor_nodes, [], 1}] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid process flag"),
                     {:erlang, :process_flag, [flag, true]}
      end
    end

    test "error frame carries args and error_info" do
      value = wrap_term(1)

      top_frame =
        try do
          :erlang.process_flag(:trap_exit, value)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :process_flag, [:trap_exit, 1], @erts_info}

      flag = wrap_term(:a)

      badopt_frame =
        try do
          :erlang.process_flag(flag, value)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert badopt_frame ==
               {:erlang, :process_flag, [:a, 1],
                [error_info: %{cause: :badopt, module: :erl_erts_errors}]}

      save_calls_frame =
        try do
          :erlang.process_flag(:save_calls, flag)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert save_calls_frame ==
               {:erlang, :process_flag, [:save_calls, :a],
                [error_info: %{cause: :none, module: :erl_erts_errors}]}
    end
  end

  describe "process_info/2" do
    @invalid_item_msg build_argument_error_msg(2, "invalid item or item list")

    defp assert_info(pid, item, expected) do
      assert :erlang.process_info(pid, item) == {item, expected}
      assert :erlang.process_info(pid, [item]) == [{item, expected}]
    end

    # The process ends with the test.
    defp spawn_waiting_process do
      pid = spawn_link(fn -> Process.sleep(:infinity) end)
      wait_for_status(pid, :waiting)

      pid
    end

    defp wait_for_status(pid, status) do
      unless Process.info(pid, :status) == {:status, status} do
        Process.sleep(1)
        wait_for_status(pid, status)
      end
    end

    # The tuples keep the recursive calls from being tail calls.
    defp recursive_stacktrace(0), do: :erlang.process_info(self(), :current_stacktrace)

    defp recursive_stacktrace(count), do: {recursive_stacktrace(count - 1)}

    # The client gives the same placeholder values for every process, so only their shapes are
    # compared here.
    defp assert_placeholder_shapes(pid) do
      assert [heap_size: heap_size, reductions: reductions, stack_size: stack_size] =
               :erlang.process_info(pid, [:heap_size, :reductions, :stack_size])

      for size <- [heap_size, reductions, stack_size] do
        assert is_integer(size)
        assert size >= 0
      end
    end

    test "gives the items of a list in its order, repeated ones too" do
      assert :erlang.process_info(self(), [:status, :trap_exit, :status]) ==
               [status: :running, trap_exit: false, status: :running]
    end

    test "gives an empty list for an empty list" do
      assert :erlang.process_info(self(), []) == []
    end

    test "returns :undefined for a process that has ended" do
      pid = ended_pid()

      items = [
        :async_dist,
        :binary,
        :catchlevel,
        :current_function,
        :current_stacktrace,
        :dictionary,
        :error_handler,
        :fullsweep_after,
        :garbage_collection,
        :group_leader,
        :heap_size,
        :initial_call,
        :label,
        :last_calls,
        :links,
        :magic_ref,
        :max_heap_size,
        :message_queue_data,
        :message_queue_len,
        :messages,
        :min_bin_vheap_size,
        :min_heap_size,
        :monitored_by,
        :monitors,
        :priority,
        :priority_messages,
        :reductions,
        :registered_name,
        :sequential_trace_token,
        :stack_size,
        :status,
        :suspending,
        :trace,
        :trap_exit
      ]

      for arg <- items ++ [items, [], {:dictionary, :a}, :memory] do
        assert :erlang.process_info(pid, arg) == :undefined
      end
    end

    test "returns :undefined for a PID of another creation of the local node" do
      pid = remote_pid(node(), :erlang.system_info(:creation) + 1)

      assert :erlang.process_info(pid, :links) == :undefined

      assert_error ArgumentError, @invalid_item_msg, {:erlang, :process_info, [pid, :a]}
    end

    test "raises ArgumentError if the first argument is not a PID" do
      for item <- [:links, :a] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not a pid"),
                     {:erlang, :process_info, [:a, item]}
      end
    end

    test "raises ArgumentError if the PID is of another node" do
      for item <- [:links, :a, []] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not a local pid"),
                     {:erlang, :process_info, [remote_pid(), item]}
      end
    end

    test "raises ArgumentError if the item is invalid" do
      for item <- [
            :a,
            1,
            "links",
            {:dictionary},
            {:dictionary, 1, 2},
            {:a, 1},
            [:links, :a],
            [:memory, :a],
            [[:links]],
            [:links | :links]
          ] do
        assert_error ArgumentError, @invalid_item_msg, {:erlang, :process_info, [self(), item]}
      end
    end

    test "raises ArgumentError if the item is invalid and the process has ended" do
      pid = ended_pid()

      for item <- [:a, [:a]] do
        assert_error ArgumentError, @invalid_item_msg, {:erlang, :process_info, [pid, item]}
      end
    end

    test "error frame carries args and error_info" do
      item = wrap_term(:a)

      top_frame =
        try do
          :erlang.process_info(self(), item)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :process_info, [self(), :a], @erts_info}
    end
  end

  describe "process_info/2, binary, magic_ref, sequential_trace_token and trace" do
    # The client has no reference-counted binaries, so only the shape of the binary item is compared.
    defp assert_constants(pid) do
      assert {:binary, binaries} = :erlang.process_info(pid, :binary)
      assert is_list(binaries)

      assert_info(pid, :magic_ref, [])
      assert_info(pid, :sequential_trace_token, [])
      assert_info(pid, :trace, 0)
    end

    test "the process itself" do
      run_in_new_process(fn -> assert_constants(self()) end)
    end

    test "a waiting process" do
      assert_constants(spawn_waiting_process())
    end
  end

  describe "process_info/2, catchlevel" do
    defp own_catchlevel, do: :erlang.process_info(self(), :catchlevel)

    # The new process is spawned directly, since run_in_new_process/1 can catch errors.
    test "the process itself" do
      test_pid = self()

      spawn_link(fn -> send(test_pid, {:without_try, own_catchlevel()}) end)

      spawn_link(fn ->
        result =
          try do
            own_catchlevel()
          rescue
            error -> error
          end

        send(test_pid, {:in_try, result})
      end)

      assert_receive {:without_try, {:catchlevel, 0}}
      assert_receive {:in_try, {:catchlevel, 1}}
    end

    test "a waiting process" do
      assert_info(spawn_waiting_process(), :catchlevel, 0)

      pid =
        spawn_link(fn ->
          try do
            Process.sleep(:infinity)
          rescue
            error -> error
          end
        end)

      wait_for_status(pid, :waiting)

      assert_info(pid, :catchlevel, 1)
    end
  end

  describe "process_info/2, current_function, current_location and backtrace" do
    test "the process itself" do
      assert {:current_function, {__MODULE__, function, 1}} =
               :erlang.process_info(self(), :current_function)

      assert Atom.to_string(function) =~ "the process itself"

      assert {:current_location, {__MODULE__, ^function, 1, [file: file, line: line]}} =
               :erlang.process_info(self(), :current_location)

      assert List.to_string(file) =~ "erlang_test.exs"
      assert is_integer(line)

      assert {:backtrace, backtrace} = :erlang.process_info(self(), :backtrace)
      assert backtrace =~ "the process itself'/1"
    end

    test "a waiting process" do
      pid = spawn_waiting_process()

      assert_info(pid, :current_function, {Process, :sleep, 1})

      assert {:current_location, {Process, :sleep, 1, [file: file, line: line]}} =
               :erlang.process_info(pid, :current_location)

      assert List.to_string(file) =~ "process.ex"
      assert is_integer(line)

      assert {:backtrace, backtrace} = :erlang.process_info(pid, :backtrace)
      assert backtrace =~ ~r/^Program counter: .*\('Elixir\.Process':sleep\/1/
      assert backtrace =~ "Return addr"
    end

    test "a process that hibernates with a function to wake up in" do
      pid = spawn_link(fn -> :erlang.hibernate(:erlang, :self, []) end)
      wait_for_status(pid, :waiting)

      assert_info(pid, :current_function, {:erlang, :hibernate, 3})
      assert_info(pid, :current_location, {:erlang, :hibernate, 3, []})

      assert {:backtrace, backtrace} = :erlang.process_info(pid, :backtrace)
      assert backtrace =~ ~r/^Program counter: .*\(unknown function\)/
    end
  end

  describe "process_info/2, current_stacktrace" do
    test "the process itself" do
      assert {:current_stacktrace, [{__MODULE__, _function, 1, location} | _rest]} =
               :erlang.process_info(self(), :current_stacktrace)

      assert [file: file, line: line] = location
      assert List.to_string(file) =~ "erlang_test.exs"
      assert is_integer(line)
    end

    test "a waiting process" do
      assert {:current_stacktrace, [{Process, :sleep, 1, _location} | _rest]} =
               :erlang.process_info(spawn_waiting_process(), :current_stacktrace)
    end

    test "gives one entry for the equal frames in a row of a recursive call" do
      assert {{{{:current_stacktrace, [_inner, recursive, caller | _rest]}}}} =
               recursive_stacktrace(3)

      assert {__MODULE__, :recursive_stacktrace, 1, _location} = recursive
      refute match?({__MODULE__, :recursive_stacktrace, 1, _location}, caller)
    end
  end

  describe "process_info/2, dictionary and {dictionary, Key}" do
    test "the process itself" do
      # The test process can have entries of its own.
      assert_info(self(), {:dictionary, :a}, :undefined)

      Process.put(:a, 1)

      assert {:dictionary, dictionary} = :erlang.process_info(self(), :dictionary)
      assert {:a, 1} in dictionary

      assert_info(self(), {:dictionary, :a}, 1)
      assert_info(self(), {:dictionary, :b}, :undefined)
    end

    test "a waiting process" do
      empty_pid = spawn_waiting_process()
      assert_info(empty_pid, :dictionary, [])
      assert_info(empty_pid, {:dictionary, :a}, :undefined)

      filled_pid =
        spawn_link(fn ->
          Process.put(:a, 1)
          Process.sleep(:infinity)
        end)

      wait_for_status(filled_pid, :waiting)

      assert_info(filled_pid, :dictionary, a: 1)
      assert_info(filled_pid, {:dictionary, :a}, 1)
      assert_info(filled_pid, {:dictionary, :b}, :undefined)
    end

    test "compares the key exactly" do
      Process.put(1, :a)

      assert_info(self(), {:dictionary, 1}, :a)
      assert_info(self(), {:dictionary, 1.0}, :undefined)
    end
  end

  describe "process_info/2, group_leader" do
    test "the process itself" do
      assert_info(self(), :group_leader, Process.group_leader())

      leader = spawn_waiting_process()

      run_in_new_process(fn ->
        Process.group_leader(self(), leader)
        assert_info(self(), :group_leader, leader)
      end)
    end

    test "a waiting process" do
      pid = spawn_waiting_process()
      assert_info(pid, :group_leader, Process.group_leader())

      leader = spawn_waiting_process()
      Process.group_leader(pid, leader)

      assert_info(pid, :group_leader, leader)
    end
  end

  describe "process_info/2, heap_size, reductions and stack_size" do
    test "the process itself" do
      assert_placeholder_shapes(self())
    end

    test "a waiting process" do
      assert_placeholder_shapes(spawn_waiting_process())
    end
  end

  describe "process_info/2, initial_call" do
    test "the process itself" do
      run_in_new_process(fn -> assert_info(self(), :initial_call, {:erlang, :apply, 2}) end)
    end

    test "a process spawned with a fun" do
      assert_info(spawn_waiting_process(), :initial_call, {:erlang, :apply, 2})
    end

    test "a process spawned with a module, a function and args" do
      pid = :erlang.spawn(:timer, :sleep, [:infinity])
      assert_info(pid, :initial_call, {:timer, :sleep, 1})
      Process.exit(pid, :kill)

      opt_pid = :erlang.spawn_opt(:timer, :sleep, [:infinity], [:link])
      assert_info(opt_pid, :initial_call, {:timer, :sleep, 1})
    end
  end

  describe "process_info/2, label" do
    test "the process itself" do
      run_in_new_process(fn ->
        assert_info(self(), :label, :undefined)

        Process.put(:"$process_label", :a)
        assert_info(self(), :label, :a)
      end)
    end

    test "a waiting process" do
      assert_info(spawn_waiting_process(), :label, :undefined)

      pid =
        spawn_link(fn ->
          Process.put(:"$process_label", :b)
          Process.sleep(:infinity)
        end)

      wait_for_status(pid, :waiting)

      assert_info(pid, :label, :b)
    end
  end

  describe "process_info/2, last_calls" do
    test "the process itself" do
      assert_info(self(), :last_calls, false)
    end

    test "a waiting process" do
      assert_info(spawn_waiting_process(), :last_calls, false)
    end
  end

  describe "process_info/2, links" do
    test "the process itself" do
      # The test process can have links of its own.
      {:links, links} = :erlang.process_info(self(), :links)
      pid = spawn_waiting_process()

      {:links, new_links} = :erlang.process_info(self(), :links)
      assert Enum.sort(new_links) == Enum.sort([pid | links])

      Process.unlink(pid)
      {:links, last_links} = :erlang.process_info(self(), :links)
      assert Enum.sort(last_links) == Enum.sort(links)

      Process.exit(pid, :kill)
    end

    # The order of the links differs, so they're sorted here.
    test "a waiting process with many links" do
      test_pid = self()

      pid =
        spawn_link(fn ->
          pid_2 = spawn_link(fn -> Process.sleep(:infinity) end)
          send(test_pid, {:linked, pid_2})
          Process.sleep(:infinity)
        end)

      assert_receive {:linked, pid_2}

      assert {:links, links} = :erlang.process_info(pid, :links)
      assert Enum.sort(links) == Enum.sort([test_pid, pid_2])
    end
  end

  describe "process_info/2, messages and message_queue_len" do
    test "the process itself" do
      assert_info(self(), :messages, [])
      assert_info(self(), :message_queue_len, 0)

      send(self(), :a)
      send(self(), :b)

      assert_info(self(), :messages, [:a, :b])
      assert_info(self(), :message_queue_len, 2)
    end

    test "a waiting process" do
      pid = spawn_waiting_process()
      send(pid, :a)
      send(pid, :b)

      assert_info(pid, :messages, [:a, :b])
      assert_info(pid, :message_queue_len, 2)
    end

    test "leave out a received message" do
      for message <- [:a, :b, :c], do: send(self(), message)

      assert_received :a

      assert_info(self(), :messages, [:b, :c])
      assert_info(self(), :message_queue_len, 2)
    end

    test "include a message that a receive has skipped" do
      send(self(), :a)

      receive do
        :b -> :ok
      after
        0 -> :ok
      end

      assert_info(self(), :messages, [:a])
      assert_info(self(), :message_queue_len, 1)
    end
  end

  describe "process_info/2, monitors and monitored_by" do
    # The order of the monitors differs, so they're sorted here.
    defp sorted_info(pid, item) do
      {^item, values} = :erlang.process_info(pid, item)
      assert :erlang.process_info(pid, [item]) == [{item, values}]

      Enum.sort(values)
    end

    test "the process itself" do
      pid = spawn_waiting_process()

      run_in_new_process(fn ->
        assert_info(self(), :monitors, [])

        ref = Process.monitor(pid)
        assert_info(self(), :monitors, process: pid)
        assert_info(pid, :monitored_by, [self()])

        Process.demonitor(ref)
        assert_info(self(), :monitors, [])
      end)
    end

    test "a waiting process with many monitors" do
      pid_2 = spawn_waiting_process()
      pid_3 = spawn_waiting_process()

      pid =
        spawn_link(fn ->
          for target <- [pid_2, pid_3, pid_2], do: Process.monitor(target)
          Process.sleep(:infinity)
        end)

      wait_for_status(pid, :waiting)

      assert sorted_info(pid, :monitors) ==
               Enum.sort(process: pid_2, process: pid_3, process: pid_2)

      assert_info(pid, :monitored_by, [])
      assert_info(pid_2, :monitored_by, [pid, pid])
      assert_info(pid_3, :monitored_by, [pid])
    end

    test "a monitor made with a registered name" do
      pid = spawn_waiting_process()
      Process.register(pid, :my_process_info_name_3)

      run_in_new_process(fn ->
        :erlang.monitor(:process, :my_process_info_name_3)

        assert_info(self(), :monitors, process: {:my_process_info_name_3, node()})
        assert_info(pid, :monitored_by, [self()])
      end)

      end_process(pid)
    end

    test "a monitor of the time offset" do
      run_in_new_process(fn ->
        :erlang.monitor(:time_offset, :clock_service)

        assert_info(self(), :monitors, time_offset: :clock_service)
      end)
    end

    test "leave out a monitor of the process itself" do
      run_in_new_process(fn ->
        {:monitored_by, monitored_by} = :erlang.process_info(self(), :monitored_by)
        Process.monitor(self())

        assert_info(self(), :monitors, [])
        assert_info(self(), :monitored_by, monitored_by)
      end)
    end
  end

  describe "process_info/2, parent" do
    test "the process itself" do
      test_pid = self()

      spawn_link(fn -> send(test_pid, {:info, :erlang.process_info(self(), :parent)}) end)

      assert_receive {:info, {:parent, ^test_pid}}
    end

    test "a process spawned by another one that ended" do
      test_pid = self()

      {parent_pid, ref} =
        spawn_monitor(fn ->
          send(test_pid, {:child, spawn(fn -> Process.sleep(:infinity) end)})
        end)

      assert_receive {:child, child_pid}
      assert_receive {:DOWN, ^ref, :process, ^parent_pid, :normal}

      assert_info(child_pid, :parent, parent_pid)
      Process.exit(child_pid, :kill)
    end
  end

  describe "process_info/2, priority_messages" do
    test "the process itself" do
      run_in_new_process(fn ->
        assert_info(self(), :priority_messages, false)

        ref = :erlang.alias([:priority])
        assert_info(self(), :priority_messages, true)

        :erlang.unalias(ref)
        assert_info(self(), :priority_messages, false)
      end)
    end

    test "a waiting process" do
      pid_2 = spawn_waiting_process()

      pid =
        spawn_link(fn ->
          :erlang.link(pid_2, [:priority])
          Process.sleep(:infinity)
        end)

      wait_for_status(pid, :waiting)

      assert_info(pid, :priority_messages, true)
      assert_info(pid_2, :priority_messages, false)
    end

    test "a process with a priority monitor" do
      pid = spawn_waiting_process()

      run_in_new_process(fn ->
        ref = :erlang.monitor(:process, pid, [:priority])
        assert_info(self(), :priority_messages, true)
        assert_info(pid, :priority_messages, false)

        :erlang.demonitor(ref)
        assert_info(self(), :priority_messages, false)
      end)
    end
  end

  describe "process_info/2, registered_name" do
    test "the process itself" do
      Process.register(self(), :my_process_info_name_1)

      assert_info(self(), :registered_name, :my_process_info_name_1)
    end

    test "a waiting process" do
      pid = spawn_waiting_process()
      Process.register(pid, :my_process_info_name_2)

      assert_info(pid, :registered_name, :my_process_info_name_2)

      end_process(pid)
    end

    test "gives an empty list alone, and a tuple in a list, for a process with no name" do
      for pid <- [self(), spawn_waiting_process()] do
        assert :erlang.process_info(pid, :registered_name) == []
        assert :erlang.process_info(pid, [:registered_name]) == [registered_name: []]
      end
    end

    # The name goes through :erlang.register/2, since Process.register/2 refuses nil.
    test "takes nil as a name" do
      pid = spawn_waiting_process()
      :erlang.register(nil, pid)

      assert_info(pid, :registered_name, nil)

      end_process(pid)
    end
  end

  describe "process_info/2, status" do
    test "the process itself" do
      assert_info(self(), :status, :running)
    end

    test "a waiting process" do
      assert_info(spawn_waiting_process(), :status, :waiting)
    end

    # A suspended process would say suspended, so this one is kept busy. It's running or, while it
    # waits for its turn, runnable.
    test "a process that is ready to run" do
      pid =
        spawn_link(fn ->
          [1]
          |> Stream.cycle()
          |> Stream.run()
        end)

      assert {:status, status} = :erlang.process_info(pid, :status)
      assert status in [:garbage_collecting, :runnable, :running]

      Process.unlink(pid)
      Process.exit(pid, :kill)
    end

    test "a suspended process, waiting or ready to run" do
      waiting = spawn_waiting_process()

      busy =
        spawn_link(fn ->
          [1]
          |> Stream.cycle()
          |> Stream.run()
        end)

      for pid <- [waiting, busy] do
        :erlang.suspend_process(pid)
        assert_info(pid, :status, :suspended)

        :erlang.resume_process(pid)
        assert {:status, status} = :erlang.process_info(pid, :status)
        assert status != :suspended

        end_process(pid)
      end
    end
  end

  describe "process_info/2, suspending" do
    test "the process itself" do
      pid = spawn_waiting_process()
      pid_2 = spawn_waiting_process()

      run_in_new_process(fn ->
        assert_info(self(), :suspending, [])

        for target <- [pid, pid, pid_2], do: :erlang.suspend_process(target)
        assert sorted_info(self(), :suspending) == Enum.sort([{pid, 2, 0}, {pid_2, 1, 0}])

        for target <- [pid, pid_2], do: :erlang.resume_process(target)
        assert_info(self(), :suspending, [{pid, 1, 0}])
      end)
    end

    test "a waiting process" do
      pid_2 = spawn_waiting_process()

      pid =
        spawn_link(fn ->
          :erlang.suspend_process(pid_2)
          Process.sleep(:infinity)
        end)

      wait_for_status(pid, :waiting)

      assert_info(pid, :suspending, [{pid_2, 1, 0}])
      assert_info(pid_2, :suspending, [])
    end
  end

  describe "process_info/2, the flag items and garbage_collection" do
    # Each flag's default and another value
    @flag_items [
      {:async_dist, false, true},
      {:error_handler, :error_handler, :a},
      {:fullsweep_after, 65_535, 3},
      {:max_heap_size, %{size: 0, kill: true, error_logger: true, include_shared_binaries: false},
       %{size: 9_000_000, kill: true, error_logger: true, include_shared_binaries: false}},
      {:message_queue_data, :on_heap, :off_heap},
      {:min_bin_vheap_size, 46_422, 75_113},
      {:min_heap_size, 233, 376},
      {:priority, :normal, :high}
    ]

    @default_flag_values for {flag, default, _other} <- @flag_items, do: {flag, default}
    @other_flag_values for {flag, _default, other} <- @flag_items, do: {flag, other}

    # The number of minor garbage collections is only on the BEAM, so it isn't compared.
    defp assert_flag_values(infos, values) do
      {[garbage_collection: garbage_collection], flags} =
        Keyword.split(infos, [:garbage_collection])

      assert flags == values

      assert [
               max_heap_size: max_heap_size,
               min_bin_vheap_size: min_bin_vheap_size,
               min_heap_size: min_heap_size,
               fullsweep_after: fullsweep_after,
               minor_gcs: minor_gcs
             ] = garbage_collection

      assert max_heap_size == values[:max_heap_size]
      assert min_bin_vheap_size == values[:min_bin_vheap_size]
      assert min_heap_size == values[:min_heap_size]
      assert fullsweep_after == values[:fullsweep_after]
      assert is_integer(minor_gcs)
    end

    defp flag_item_names, do: [:garbage_collection | Keyword.keys(@default_flag_values)]

    # Puts error_handler back at once, since the process may still have to load a module.
    defp read_own_other_flag_values do
      names = flag_item_names()
      for {flag, value} <- @other_flag_values, do: :erlang.process_flag(flag, value)
      infos = :erlang.process_info(self(), names)
      :erlang.process_flag(:error_handler, :error_handler)

      infos
    end

    test "the process itself" do
      {defaults, others} =
        run_in_new_process(fn ->
          {:erlang.process_info(self(), flag_item_names()), read_own_other_flag_values()}
        end)

      assert_flag_values(defaults, @default_flag_values)
      assert_flag_values(others, @other_flag_values)
    end

    test "a waiting process" do
      default_pid = spawn_waiting_process()

      default_pid
      |> :erlang.process_info(flag_item_names())
      |> assert_flag_values(@default_flag_values)

      for {flag, value} <- @default_flag_values, do: assert_info(default_pid, flag, value)

      pid =
        spawn_link(fn ->
          for {flag, value} <- @other_flag_values, do: :erlang.process_flag(flag, value)
          :erlang.hibernate(:timer, :sleep, [:infinity])
        end)

      wait_for_status(pid, :waiting)

      pid
      |> :erlang.process_info(flag_item_names())
      |> assert_flag_values(@other_flag_values)
    end
  end

  describe "process_info/2, the items of a sensitive process" do
    defp make_sensitive do
      Process.put(:a, 1)
      Process.put(:"$process_label", :b)
      Process.flag(:sensitive, true)
    end

    defp assert_hidden(pid) do
      send(pid, :a)

      assert_info(pid, :messages, [])
      assert_info(pid, :dictionary, [])
      assert_info(pid, {:dictionary, :a}, :undefined)
      assert_info(pid, {:dictionary, :"$process_label"}, :undefined)
      assert_info(pid, :backtrace, "")

      # The other items stay, like these ones
      assert {:current_function, {_module, _function, 1}} =
               :erlang.process_info(pid, :current_function)

      assert_info(pid, :label, :b)
      assert_info(pid, :message_queue_len, 1)
    end

    test "the process itself" do
      run_in_new_process(fn ->
        make_sensitive()
        assert_hidden(self())
      end)
    end

    test "a waiting process" do
      pid =
        spawn_link(fn ->
          make_sensitive()
          Process.sleep(:infinity)
        end)

      wait_for_status(pid, :waiting)

      assert_hidden(pid)
    end

    test "has a message_queue_len of 0 only in a list with messages" do
      run_in_new_process(fn ->
        send(self(), :a)
        make_sensitive()

        assert :erlang.process_info(self(), [:message_queue_len, :messages]) ==
                 [message_queue_len: 0, messages: []]

        assert :erlang.process_info(self(), [:messages, :message_queue_len]) ==
                 [messages: [], message_queue_len: 0]

        assert :erlang.process_info(self(), [:message_queue_len, :trap_exit]) ==
                 [message_queue_len: 1, trap_exit: false]
      end)
    end

    test "come back once the flag is off" do
      run_in_new_process(fn ->
        make_sensitive()
        Process.flag(:sensitive, false)

        assert_info(self(), {:dictionary, :a}, 1)
      end)
    end
  end

  describe "process_info/2, trap_exit" do
    test "the process itself" do
      assert_info(self(), :trap_exit, false)

      Process.flag(:trap_exit, true)
      assert_info(self(), :trap_exit, true)
    end

    test "a waiting process" do
      assert_info(spawn_waiting_process(), :trap_exit, false)

      test_pid = self()

      pid =
        spawn(fn ->
          Process.flag(:trap_exit, true)
          send(test_pid, :trapping)
          Process.sleep(:infinity)
        end)

      assert_receive :trapping
      assert_info(pid, :trap_exit, true)

      Process.exit(pid, :kill)
    end
  end

  describe "processes/0" do
    test "lists the process that asks and another one" do
      pid = spawn_link(fn -> Process.sleep(:infinity) end)

      result = :erlang.processes()

      assert self() in result
      assert pid in result
    end

    test "leaves out a process that has ended" do
      {pid, monitor} = spawn_monitor(fn -> Process.sleep(:infinity) end)
      assert pid in :erlang.processes()

      Process.exit(pid, :kill)
      assert_receive {:DOWN, ^monitor, :process, ^pid, :killed}

      refute pid in :erlang.processes()
    end
  end

  describe "put/2" do
    test "returns :undefined for a missing key" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, 1)
        end)

      assert result === :undefined
    end

    test "stores the value" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, 1)
          :erlang.put(:b, 2)

          {:erlang.get(:a), :erlang.get(:b)}
        end)

      assert result === {1, 2}
    end

    test "returns a stored nil" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, nil)
          :erlang.put(:a, 1)
        end)

      assert result === nil
    end

    test "returns a stored :undefined" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, :undefined)
          :erlang.put(:a, 1)
        end)

      assert result === :undefined
    end

    test "overwrites the value and returns the previous one" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, 1)

          {:erlang.put(:a, 2), :erlang.get(:a)}
        end)

      assert result === {1, 2}
    end

    test "treats 1 and 1.0 as different keys" do
      result =
        run_in_new_process(fn ->
          :erlang.put(1, :a)

          {:erlang.put(1.0, :b), :erlang.get(1), :erlang.get(1.0)}
        end)

      assert result === {:undefined, :a, :b}
    end

    test "overwrites the value of a compound key" do
      result =
        run_in_new_process(fn ->
          :erlang.put({:a, [1, 2.0]}, 3)

          {:erlang.put({:a, [1, 2.0]}, 4), :erlang.get({:a, [1, 2.0]})}
        end)

      assert result === {3, 4}
    end

    test "leaves the dictionary of another process as it was" do
      result =
        run_in_new_process(fn ->
          :erlang.put(:a, 1)

          {run_in_new_process(fn -> {:erlang.put(:a, 2), :erlang.get(:a)} end), :erlang.get(:a)}
        end)

      assert result === {{:undefined, 2}, 1}
    end
  end

  describe "raise/3" do
    test "raises with the given kind and reason" do
      reason = :my_reason

      result =
        :throw
        |> :erlang.raise(reason, [])
        |> catch_throw()

      assert result == reason
    end

    test "normalizes a bare :error reason into an exception struct" do
      result =
        try do
          :erlang.raise(:error, :badarg, [])
        rescue
          error -> error
        end

      assert result == %ArgumentError{}
    end

    test "preserves the given stacktrace" do
      stacktrace = [{:my_mod, :my_fun, 2, [file: ~c"my_file.ex", line: 7]}]

      result =
        try do
          :erlang.raise(:error, :my_reason, stacktrace)
        rescue
          _error -> __STACKTRACE__
        end

      assert result == stacktrace
    end

    test "derives an error's struct against the given stacktrace" do
      map = %{a: 1}
      stacktrace = [{:maps, :get, [:b, map], []}]

      result =
        try do
          :erlang.raise(:error, {:badkey, :b}, stacktrace)
        rescue
          error -> error
        end

      assert %KeyError{term: ^map} = result
    end

    test "preserves a stacktrace entry with args in place of arity" do
      stacktrace = [{:my_mod, :my_fun, [1, 2], []}]

      result =
        try do
          :erlang.raise(:error, :my_reason, stacktrace)
        rescue
          _error -> __STACKTRACE__
        end

      assert result == stacktrace
    end

    test "keeps the reason and the stacktrace when the top entry has an improper list of args" do
      stacktrace = [{:my_mod, :my_fun, wrap_term([1 | 2]), []}, {:my_mod, :my_caller, 3, []}]

      result =
        try do
          :erlang.raise(:error, :undef, stacktrace)
        catch
          :error, reason -> {reason, __STACKTRACE__}
        end

      assert result == {:undef, stacktrace}
    end

    test "preserves a fun stacktrace entry" do
      fun = fn -> :ok end
      stacktrace = [{fun, 0, []}]

      result =
        try do
          :erlang.raise(:error, :my_reason, stacktrace)
        rescue
          _error -> __STACKTRACE__
        end

      assert result == stacktrace
    end

    test "adds an empty location to an entry with an arity and no location" do
      stacktrace = [{:my_mod, :my_fun, 2}]

      result =
        try do
          :erlang.raise(:error, :my_reason, stacktrace)
        rescue
          _error -> __STACKTRACE__
        end

      assert result == [{:my_mod, :my_fun, 2, []}]
    end

    test "adds an empty location to an entry with args and no location" do
      stacktrace = [{:my_mod, :my_fun, [1, 2]}]

      result =
        try do
          :erlang.raise(:error, :my_reason, stacktrace)
        rescue
          _error -> __STACKTRACE__
        end

      assert result == [{:my_mod, :my_fun, [1, 2], []}]
    end

    test "adds an empty location to a fun entry with no location" do
      fun = fn -> :ok end
      stacktrace = [{fun, 0}]

      result =
        try do
          :erlang.raise(:error, :my_reason, stacktrace)
        rescue
          _error -> __STACKTRACE__
        end

      assert result == [{fun, 0, []}]
    end

    test "completes only the entries with no location in a mixed stacktrace" do
      fun = fn -> :ok end
      entry_with_location = {:my_mod, :my_fun, 2, [line: 7]}
      fun_entry_with_location = {fun, 0, [line: 7]}

      stacktrace = [
        entry_with_location,
        {:my_mod, :my_fun, 1},
        fun_entry_with_location,
        {fun, 0}
      ]

      result =
        try do
          :erlang.raise(:error, :my_reason, stacktrace)
        rescue
          _error -> __STACKTRACE__
        end

      assert result == [
               entry_with_location,
               {:my_mod, :my_fun, 1, []},
               fun_entry_with_location,
               {fun, 0, []}
             ]
    end

    test "preserves an empty stacktrace" do
      stacktrace = []

      result =
        try do
          :erlang.raise(:error, :my_reason, stacktrace)
        rescue
          _error -> __STACKTRACE__
        end

      assert result == stacktrace
    end

    test "returns :badarg when the kind is not a valid exception class" do
      result = apply(:erlang, :raise, wrap_term([:not_a_kind, :my_reason, []]))

      assert result == :badarg
    end

    test "returns :badarg when the stacktrace is not a list" do
      result = apply(:erlang, :raise, wrap_term([:error, :my_reason, :not_a_list]))

      assert result == :badarg
    end

    test "returns :badarg when the stacktrace is an improper list" do
      stacktrace = [{:my_mod, :my_fun, 0, []} | :tail]

      result = apply(:erlang, :raise, wrap_term([:error, :my_reason, stacktrace]))

      assert result == :badarg
    end

    test "returns :badarg when a stacktrace entry is not a tuple" do
      stacktrace = [:not_a_tuple]

      result = apply(:erlang, :raise, wrap_term([:error, :my_reason, stacktrace]))

      assert result == :badarg
    end

    test "returns :badarg when an entry past the depth limit isn't valid" do
      entries = List.duplicate({:my_mod, :my_fun, 2, []}, 100)
      stacktrace = Enum.concat(entries, [:not_a_tuple])

      result = apply(:erlang, :raise, wrap_term([:error, :my_reason, stacktrace]))

      assert result == :badarg
    end

    test "returns :badarg when a stacktrace entry's module is not an atom" do
      stacktrace = [{123, :my_fun, 0, []}]

      result = apply(:erlang, :raise, wrap_term([:error, :my_reason, stacktrace]))

      assert result == :badarg
    end

    test "returns :badarg when a stacktrace entry's function is not an atom" do
      stacktrace = [{:my_mod, 123, 0, []}]

      result = apply(:erlang, :raise, wrap_term([:error, :my_reason, stacktrace]))

      assert result == :badarg
    end

    test "returns :badarg when a stacktrace entry's location is not a list" do
      stacktrace = [{:my_mod, :my_fun, 0, :bad_location}]

      result = apply(:erlang, :raise, wrap_term([:error, :my_reason, stacktrace]))

      assert result == :badarg
    end

    test "returns :badarg when a stacktrace entry is an empty tuple" do
      stacktrace = [{}]

      result = apply(:erlang, :raise, wrap_term([:error, :my_reason, stacktrace]))

      assert result == :badarg
    end

    test "returns :badarg when a stacktrace entry is a 1-element tuple" do
      stacktrace = [{:my_mod}]

      result = apply(:erlang, :raise, wrap_term([:error, :my_reason, stacktrace]))

      assert result == :badarg
    end

    test "returns :badarg when a 2-element stacktrace entry's first element is not a fun" do
      stacktrace = [{:my_mod, :my_fun}]

      result = apply(:erlang, :raise, wrap_term([:error, :my_reason, stacktrace]))

      assert result == :badarg
    end

    test "returns :badarg when a 3-element stacktrace entry has neither a fun nor a module and a function" do
      stacktrace = [{:my_mod, 0, []}]

      result = apply(:erlang, :raise, wrap_term([:error, :my_reason, stacktrace]))

      assert result == :badarg
    end
  end

  describe "read_timer/1" do
    @message {:my_message, 1}

    test "returns the milliseconds left and keeps the timer running" do
      ref = :erlang.send_after(100, self(), @message)

      assert :erlang.read_timer(ref) in 0..100
      assert_receive @message, 5_000
    end

    test "returns false if the timer has fired" do
      ref = :erlang.send_after(0, self(), @message)
      assert_receive @message, 5_000

      assert :erlang.read_timer(ref) == false
    end

    test "returns false if the reference was never a timer" do
      assert :erlang.read_timer(make_ref()) == false
    end

    test "raises ArgumentError if the argument is not a reference" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a reference"),
                   {:erlang, :read_timer, [:a]}
    end

    test "error frame carries args and error_info without a cause" do
      assert timer_error_frame(:read_timer, [:a]) == {:erlang, :read_timer, [:a], @erts_info}
    end
  end

  describe "read_timer/2" do
    @message {:my_message, 1}

    setup do
      [ref: :erlang.send_after(60_000, self(), @message)]
    end

    test "returns the milliseconds left and keeps the timer running", %{ref: ref} do
      for options <- [[], [async: false]] do
        assert :erlang.read_timer(ref, options) in 1..60_000
      end

      assert :erlang.read_timer(ref) in 1..60_000
    end

    test "returns ok and sends the milliseconds left with {async, true}", %{ref: ref} do
      assert :erlang.read_timer(ref, async: true) == :ok

      assert_receive {:read_timer, ^ref, time_left}, 5_000
      assert time_left in 1..60_000
      assert :erlang.read_timer(ref) in 1..60_000
    end

    test "returns ok and sends false with {async, true} if there is no active timer" do
      ref = make_ref()

      assert :erlang.read_timer(ref, async: true) == :ok
      assert_receive {:read_timer, ^ref, false}, 5_000
    end

    test "raises ArgumentError if the first argument is not a reference" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a reference"),
                   {:erlang, :read_timer, [:a, []]}
    end

    test "raises ArgumentError if the options are not a list", %{ref: ref} do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a list"),
                   {:erlang, :read_timer, [ref, :a]}
    end

    test "raises ArgumentError if the options include {info, _}", %{ref: ref} do
      for value <- [true, false] do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "invalid option in list"),
                     {:erlang, :read_timer, [ref, [async: true, info: value]]}
      end

      refute_received {:read_timer, _ref, _result}
    end

    test "error frame carries args and error_info without a cause" do
      assert timer_error_frame(:read_timer, [:a, [:b]]) ==
               {:erlang, :read_timer, [:a, [:b]], @erts_info}
    end
  end

  describe "ref_to_list/1" do
    test "reference for local node" do
      result =
        "0.1.2.3"
        |> ref()
        |> :erlang.ref_to_list()

      assert result == ~c"#Ref<0.1.2.3>"
    end

    test "not a reference" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a reference"),
                   {:erlang, :ref_to_list, [:abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.ref_to_list(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :ref_to_list, [:abc], @erts_info}
    end
  end

  describe "register/2" do
    @name_in_use_msg build_argument_error_msg(1, "name is in use")

    defp ended_pid do
      {pid, monitor} = spawn_monitor(fn -> :ok end)
      assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}

      pid
    end

    defp register_error_frame(name, pid_or_port) do
      :erlang.register(name, pid_or_port)
    rescue
      _error -> hd(wrap_term(__STACKTRACE__))
    end

    test "registers the process itself and returns true" do
      assert :erlang.register(:my_name_to_register_1, self()) == true
      assert :erlang.whereis(:my_name_to_register_1) == self()
    end

    test "registers another process and returns true" do
      pid = spawn_link(fn -> Process.sleep(:infinity) end)

      assert :erlang.register(:my_name_to_register_2, pid) == true
      assert :erlang.whereis(:my_name_to_register_2) == pid

      end_process(pid)
    end

    test "takes nil, true and false as names" do
      for name <- [nil, true, false] do
        assert :erlang.register(name, self()) == true
        assert :erlang.whereis(name) == self()

        :erlang.unregister(name)
      end
    end

    test "gives a process a new name after its name is unregistered" do
      :erlang.register(:my_name_to_register_3, self())
      :erlang.unregister(:my_name_to_register_3)

      assert :erlang.register(:my_name_to_register_4, self()) == true
      assert :erlang.whereis(:my_name_to_register_4) == self()
    end

    test "takes the name of an ended process" do
      register_ended_process(:my_name_to_register_5, :normal)

      assert :erlang.register(:my_name_to_register_5, self()) == true
      assert :erlang.whereis(:my_name_to_register_5) == self()
    end

    test "raises ArgumentError if the name is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom"),
                   {:erlang, :register, [1, self()]}
    end

    test "raises ArgumentError if the name is undefined" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "'undefined' is not a valid name"),
                   {:erlang, :register, [:undefined, self()]}
    end

    test "raises ArgumentError if the second argument is not a PID or a port" do
      for arg <- [1, :my_name_to_register_6] do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "not a pid or port"),
                     {:erlang, :register, [:my_name_to_register_6, arg]}
      end
    end

    test "raises ArgumentError if the PID is of another node" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a local pid"),
                   {:erlang, :register, [:my_name_to_register_6, remote_pid()]}
    end

    test "raises ArgumentError if the port is of another node" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a local port"),
                   {:erlang, :register, [:my_name_to_register_6, remote_port()]}
    end

    # The BEAM blames the name here, since the node is the local one.
    test "raises ArgumentError if the PID is of another creation of the local node" do
      pid = remote_pid(node(), :erlang.system_info(:creation) + 1)

      assert_error ArgumentError,
                   @name_in_use_msg,
                   {:erlang, :register, [:my_name_to_register_6, pid]}
    end

    # The BEAM blames the name here, since the port is a local one.
    test "raises ArgumentError if the port is closed" do
      assert_error ArgumentError,
                   @name_in_use_msg,
                   {:erlang, :register, [:my_name_to_register_6, closed_port()]}
    end

    test "raises ArgumentError that reports both invalid arguments" do
      expected_msg =
        build_multi_argument_error_msg([{1, "not an atom"}, {2, "not a pid or port"}])

      assert_error ArgumentError, expected_msg, {:erlang, :register, [1, 2]}
    end

    test "raises ArgumentError if the process has ended" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "the pid does not refer to an existing process"),
                   {:erlang, :register, [:my_name_to_register_6, ended_pid()]}
    end

    test "raises ArgumentError if the process already has a name" do
      :erlang.register(:my_name_to_register_7, self())

      for name <- [:my_name_to_register_7, :my_name_to_register_6] do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "this process or port already has a name"),
                     {:erlang, :register, [name, self()]}
      end

      assert :erlang.whereis(:my_name_to_register_7) == self()
      assert :erlang.whereis(:my_name_to_register_6) == :undefined
    end

    test "raises ArgumentError if another process has the name" do
      pid = spawn_link(fn -> Process.sleep(:infinity) end)
      :erlang.register(:my_name_to_register_8, pid)

      assert_error ArgumentError,
                   @name_in_use_msg,
                   {:erlang, :register, [:my_name_to_register_8, self()]}

      assert :erlang.whereis(:my_name_to_register_8) == pid

      end_process(pid)
    end

    test "raises ArgumentError if a standard output device has the name" do
      for name <- [:user, :standard_error] do
        assert_error ArgumentError, @name_in_use_msg, {:erlang, :register, [name, self()]}
      end
    end

    test "raises ArgumentError if a standard output device is given a second name" do
      expected_msg = build_argument_error_msg(2, "this process or port already has a name")

      assert_error ArgumentError,
                   expected_msg,
                   {:erlang, :register, [:my_name_to_register_device, Process.whereis(:user)]}
    end

    test "blames the name if it's invalid and the process has ended" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "'undefined' is not a valid name"),
                   {:erlang, :register, [:undefined, ended_pid()]}
    end

    test "blames the ended process if the name is taken too" do
      :erlang.register(:my_name_to_register_9, self())

      assert_error ArgumentError,
                   build_argument_error_msg(2, "the pid does not refer to an existing process"),
                   {:erlang, :register, [:my_name_to_register_9, ended_pid()]}
    end

    test "blames the process that has a name if the name is taken too" do
      pid = spawn_link(fn -> Process.sleep(:infinity) end)
      :erlang.register(:my_name_to_register_10, pid)
      :erlang.register(:my_name_to_register_11, self())

      assert_error ArgumentError,
                   build_argument_error_msg(2, "this process or port already has a name"),
                   {:erlang, :register, [:my_name_to_register_10, self()]}

      end_process(pid)
    end

    test "error frame carries args and error_info with the none cause for invalid arguments" do
      assert register_error_frame(1, 2) ==
               {:erlang, :register, [1, 2],
                [error_info: %{cause: :none, module: :erl_erts_errors}]}
    end

    test "error frame carries args and error_info with the notalive cause for an ended process" do
      pid = ended_pid()

      assert register_error_frame(:my_name_to_register_6, pid) ==
               {:erlang, :register, [:my_name_to_register_6, pid],
                [error_info: %{cause: :notalive, module: :erl_erts_errors}]}
    end

    test "error frame carries args and error_info with the registered_name cause for a process that has a name" do
      :erlang.register(:my_name_to_register_12, self())

      assert register_error_frame(:my_name_to_register_6, self()) ==
               {:erlang, :register, [:my_name_to_register_6, self()],
                [error_info: %{cause: :registered_name, module: :erl_erts_errors}]}
    end

    test "error frame carries args and error_info with the none cause for a taken name" do
      pid = spawn_link(fn -> Process.sleep(:infinity) end)
      :erlang.register(:my_name_to_register_13, pid)

      assert register_error_frame(:my_name_to_register_13, self()) ==
               {:erlang, :register, [:my_name_to_register_13, self()],
                [error_info: %{cause: :none, module: :erl_erts_errors}]}

      end_process(pid)
    end
  end

  describe "registered/0" do
    test "includes the standard output devices" do
      result = :erlang.registered()

      assert :user in result
      assert :standard_error in result
    end

    test "returns the names of all processes that have one" do
      pid = spawn_link(fn -> Process.sleep(:infinity) end)
      :erlang.register(:my_registered_name_1, self())
      :erlang.register(:my_registered_name_2, pid)

      result = :erlang.registered()

      assert :my_registered_name_1 in result
      assert :my_registered_name_2 in result

      end_process(pid)
    end

    test "includes nil as a name" do
      :erlang.register(nil, self())

      assert nil in :erlang.registered()

      # The test process can outlive the test for a moment, and other tests take the same name.
      :erlang.unregister(nil)
    end

    test "leaves out an unregistered name" do
      :erlang.register(:my_registered_name_3, self())
      :erlang.unregister(:my_registered_name_3)

      refute :my_registered_name_3 in :erlang.registered()
    end

    test "leaves out the name of an ended process" do
      register_ended_process(:my_registered_name_4, :normal)

      refute :my_registered_name_4 in :erlang.registered()
    end
  end

  describe "rem/2" do
    test "returns remainder of positive integers" do
      assert :erlang.rem(10, 3) === 1
    end

    test "returns remainder with negative dividend and positive divisor" do
      assert :erlang.rem(-10, 3) === -1
    end

    test "returns remainder with positive dividend and negative divisor" do
      assert :erlang.rem(10, -3) === 1
    end

    test "returns remainder with negative integers" do
      assert :erlang.rem(-10, -3) === -1
    end

    test "returns remainder of a big integer" do
      assert :erlang.rem(1_152_921_504_606_846_981, 8) === 5
    end

    test "returns 0 when dividend is evenly divisible" do
      assert :erlang.rem(12, 4) === 0
    end

    test "returns 0 when dividend is 0" do
      assert :erlang.rem(0, 5) === 0
    end

    test "returns 0 when dividend is 1" do
      assert :erlang.rem(42, 1) === 0
    end

    test "returns 0 when dividend is -1" do
      assert :erlang.rem(42, -1) === 0
    end

    test "raises ArithmeticError when dividend is 0" do
      assert_error ArithmeticError, "bad argument in arithmetic expression: rem(5, 0)", fn ->
        assert :erlang.rem(5, 0)
      end
    end

    test "raises ArithmeticError if the first argument is a float" do
      assert_error ArithmeticError, "bad argument in arithmetic expression: rem(5.5, 2)", fn ->
        assert 5.5
               |> wrap_term()
               |> :erlang.rem(2)
      end
    end

    test "raises ArithmeticError if the second argument is a float" do
      assert_error ArithmeticError, "bad argument in arithmetic expression: rem(5, 2.5)", fn ->
        assert :erlang.rem(5, wrap_term(2.5))
      end
    end

    test "raises ArithmeticError if the first argument is not a number" do
      assert_error ArithmeticError, "bad argument in arithmetic expression: rem(:abc, 2)", fn ->
        assert :abc
               |> wrap_term()
               |> :erlang.rem(2)
      end
    end

    test "raises ArithmeticError if the second argument is not a number" do
      assert_error ArithmeticError, "bad argument in arithmetic expression: rem(5, :abc)", fn ->
        assert :erlang.rem(5, wrap_term(:abc))
      end
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(0)

      top_frame =
        try do
          :erlang.rem(5, arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :rem, [5, 0], @erts_info}
    end
  end

  describe "resume_process/1" do
    @not_suspended_msg "process is not suspended or is not alive"

    defp spawn_idle_process, do: spawn_link(fn -> Process.sleep(:infinity) end)

    test "resumes a process that the caller suspends" do
      pid = spawn_idle_process()
      :erlang.suspend_process(pid)

      assert :erlang.resume_process(pid) == true
      refute Process.info(pid, :status) == {:status, :suspended}
    end

    test "takes one suspend away on each call" do
      pid = spawn_idle_process()
      :erlang.suspend_process(pid)
      :erlang.suspend_process(pid)

      assert :erlang.resume_process(pid) == true
      assert Process.info(pid, :status) == {:status, :suspended}

      assert :erlang.resume_process(pid) == true
      refute Process.info(pid, :status) == {:status, :suspended}

      assert_error ArgumentError,
                   build_argument_error_msg(1, @not_suspended_msg),
                   {:erlang, :resume_process, [pid]}
    end

    test "raises ArgumentError if the process is not suspended" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, @not_suspended_msg),
                   {:erlang, :resume_process, [spawn_idle_process()]}
    end

    test "raises ArgumentError if only another process suspends the process" do
      test_pid = self()
      pid = spawn_idle_process()

      spawn_link(fn ->
        :erlang.suspend_process(pid)
        send(test_pid, :suspended)
        Process.sleep(:infinity)
      end)

      assert_receive :suspended

      assert_error ArgumentError,
                   build_argument_error_msg(1, @not_suspended_msg),
                   {:erlang, :resume_process, [pid]}

      assert Process.info(pid, :status) == {:status, :suspended}
    end

    test "raises ArgumentError if the PID is of the caller" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, @not_suspended_msg),
                   {:erlang, :resume_process, [self()]}

      fn ->
        assert_error ArgumentError,
                     build_argument_error_msg(1, @not_suspended_msg),
                     {:erlang, :resume_process, [self()]}
      end
      |> Task.async()
      |> Task.await()
    end

    test "raises ArgumentError if the process has ended" do
      pid = spawn_idle_process()
      end_process(pid)

      assert_error ArgumentError,
                   build_argument_error_msg(1, @not_suspended_msg),
                   {:erlang, :resume_process, [pid]}
    end

    test "raises ArgumentError if the PID is of the client's node from another creation" do
      pid = remote_pid(node(), :erlang.system_info(:creation) + 1)

      assert_error ArgumentError,
                   build_argument_error_msg(1, @not_suspended_msg),
                   {:erlang, :resume_process, [pid]}
    end

    test "raises ArgumentError if the PID is of another node" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a local pid"),
                   {:erlang, :resume_process, [remote_pid()]}
    end

    test "raises ArgumentError if the argument is not a PID" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a pid"),
                   {:erlang, :resume_process, [:a]}
    end
  end

  describe "round/1" do
    test "rounds positive float with fractional part less than 0.5 down" do
      assert :erlang.round(1.23) == 1
    end

    test "rounds positive float with fractional part greater than 0.5 up" do
      assert :erlang.round(1.67) == 2
    end

    test "rounds positive float with fractional part equal to 0.5 away from zero (up)" do
      assert :erlang.round(5.5) == 6
    end

    test "rounds negative float with fractional part less than 0.5 up toward zero" do
      assert :erlang.round(-1.23) == -1
    end

    test "rounds negative float with fractional part greater than 0.5 down away from zero" do
      assert :erlang.round(-1.67) == -2
    end

    test "rounds negative float with fractional part equal to 0.5 away from zero (down)" do
      assert :erlang.round(-5.5) == -6
    end

    test "keeps positive float without fractional part unchanged" do
      assert :erlang.round(1.0) == 1
    end

    test "keeps negative float without fractional part unchanged" do
      assert :erlang.round(-1.0) == -1
    end

    test "keeps signed negative zero float unchanged" do
      assert :erlang.round(-0.0) == 0
    end

    test "keeps signed positive zero float unchanged" do
      assert :erlang.round(+0.0) == 0
    end

    test "keeps unsigned zero float unchanged" do
      assert :erlang.round(0.0) == 0
    end

    test "rounds 0.5 away from zero" do
      assert :erlang.round(0.5) == 1
    end

    test "rounds -0.5 away from zero" do
      assert :erlang.round(-0.5) == -1
    end

    test "keeps positive integer unchanged" do
      assert :erlang.round(1) == 1
    end

    test "keeps negative integer unchanged" do
      assert :erlang.round(-1) == -1
    end

    test "keeps zero integer unchanged" do
      assert :erlang.round(0) == 0
    end

    test "handles MAX_SAFE_INTEGER float" do
      # Number.MAX_SAFE_INTEGER == 9_007_199_254_740_991
      assert :erlang.round(9_007_199_254_740_991.0) == 9_007_199_254_740_991
    end

    test "handles MIN_SAFE_INTEGER float" do
      # Number.MIN_SAFE_INTEGER == -9_007_199_254_740_991
      assert :erlang.round(-9_007_199_254_740_991.0) == -9_007_199_254_740_991
    end

    test "handles large float that loses precision" do
      # This demonstrates that float representation limits apply before rounding
      # 36_028_797_018_963_969.0 cannot be represented exactly as a float
      # It's stored as 36_028_797_018_963_968.0
      assert :erlang.round(36_028_797_018_963_969.0) == 36_028_797_018_963_968
    end

    test "raises ArgumentError if the argument is not a number" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:erlang, :round, [:abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.round(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :round, [:abc], @erts_info}
    end
  end

  describe "self/0" do
    test "returns the process's own PID inside a spawned process" do
      parent = self()
      pid = spawn(fn -> send(parent, {:self_result, :erlang.self()}) end)

      assert_receive {:self_result, ^pid}
    end
  end

  describe "send/2" do
    @message {:my_message, 1}

    test "sends to the process itself" do
      assert :erlang.send(self(), @message) === @message
      assert_received @message
    end

    test "sends to another process" do
      pid = spawn_link(fn -> Process.sleep(:infinity) end)

      assert :erlang.send(pid, @message) === @message
      assert Process.info(pid, :messages) == {:messages, [@message]}
      refute_received @message
    end

    test "wakes a process waiting for a message" do
      parent = self()

      pid =
        spawn_link(fn ->
          receive do
            message -> send(parent, {:woken_with, message})
          end
        end)

      :erlang.send(pid, @message)

      assert_receive {:woken_with, @message}
    end

    test "sends to a registered name" do
      pid = spawn_link(fn -> Process.sleep(:infinity) end)
      :erlang.register(:my_name_to_send_to_1, pid)

      assert :erlang.send(:my_name_to_send_to_1, @message) === @message
      assert Process.info(pid, :messages) == {:messages, [@message]}
      refute_received @message

      end_process(pid)
    end

    test "sends to the name of the process itself" do
      :erlang.register(:my_name_to_send_to_2, self())

      assert :erlang.send(:my_name_to_send_to_2, @message) === @message
      assert_received @message
    end

    test "sends to a registered name on the local node" do
      pid = spawn_link(fn -> Process.sleep(:infinity) end)
      :erlang.register(:my_name_to_send_to_3, pid)

      assert :erlang.send({:my_name_to_send_to_3, node()}, @message) === @message
      assert Process.info(pid, :messages) == {:messages, [@message]}
      refute_received @message

      end_process(pid)
    end

    test "sends to an alias" do
      ref = :erlang.alias([])

      assert :erlang.send(ref, @message) === @message
      assert_receive @message
    end

    test "drops a message to an alias of an ended process" do
      parent = self()

      {pid, monitor} = spawn_monitor(fn -> send(parent, {:alias, :erlang.alias([])}) end)

      assert_receive {:alias, ref}
      assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}

      assert :erlang.send(ref, @message) === @message
      refute_received @message
    end

    test "drops a message to an ended process" do
      {pid, monitor} = spawn_monitor(fn -> :ok end)
      assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}

      assert :erlang.send(pid, @message) === @message
      refute_received @message
    end

    test "drops a message to a PID of another node" do
      pid = remote_pid()

      assert :erlang.send(pid, @message) === @message
      refute_received @message
    end

    test "drops a message to a reference" do
      assert :erlang.send(make_ref(), @message) === @message
      refute_received @message
    end

    test "drops a message to a port" do
      port = port("0.999999999")

      assert :erlang.send(port, @message) === @message
      refute_received @message
    end

    test "drops a message to an unregistered name on the local node" do
      assert :erlang.send({:my_unregistered_name, node()}, @message) === @message
      refute_received @message
    end

    test "drops a message to a name on another node" do
      assert :erlang.send({:my_unregistered_name, :my_node@my_host}, @message) === @message
      refute_received @message
    end

    test "drops a message to a name on another node if the name is registered on the local one" do
      :erlang.register(:my_name_to_send_to_4, self())

      assert :erlang.send({:my_name_to_send_to_4, :my_node@my_host}, @message) === @message
      refute_received @message
    end

    test "drops a message to undefined on the local node" do
      assert :erlang.send({:undefined, node()}, @message) === @message
      refute_received @message
    end

    test "raises ArgumentError if the destination is an unregistered name" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid destination"),
                   {:erlang, :send, [:my_unregistered_name, @message]}
    end

    test "raises ArgumentError if the name of the destination is no longer registered" do
      :erlang.register(:my_name_to_send_to_5, self())
      :erlang.unregister(:my_name_to_send_to_5)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid destination"),
                   {:erlang, :send, [:my_name_to_send_to_5, @message]}

      refute_received @message
    end

    test "raises ArgumentError if the destination is the name of an ended process" do
      register_ended_process(:my_name_to_send_to_6, :normal)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid destination"),
                   {:erlang, :send, [:my_name_to_send_to_6, @message]}
    end

    test "raises ArgumentError if the destination is undefined" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid destination"),
                   {:erlang, :send, [:undefined, @message]}
    end

    test "raises ArgumentError if the destination is an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid destination"),
                   {:erlang, :send, [1, @message]}
    end

    test "raises ArgumentError if the destination is a port of another node" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid destination"),
                   {:erlang, :send, [remote_port(), @message]}
    end

    test "raises ArgumentError if the name in a tuple is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid destination"),
                   {:erlang, :send, [{1, node()}, @message]}
    end

    test "raises ArgumentError if the node in a tuple is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid destination"),
                   {:erlang, :send, [{:a, 1}, @message]}
    end

    test "raises ArgumentError if the destination is a 3-element tuple" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid destination"),
                   {:erlang, :send, [{:a, :b, :c}, @message]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.send(arg, :a)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :send, [1, :a], @erts_info}
    end
  end

  describe "send/3" do
    @message {:my_message, 1}

    @valid_options [
      [],
      [:noconnect],
      [:nosuspend],
      [:priority],
      [:noconnect, :nosuspend, :priority, :noconnect]
    ]

    test "sends to each kind of local destination, with each option" do
      :erlang.register(:my_name_to_send_3_to_1, self())

      for options <- @valid_options,
          dest <- [
            self(),
            :my_name_to_send_3_to_1,
            {:my_name_to_send_3_to_1, node()},
            :erlang.alias([])
          ] do
        assert :erlang.send(dest, @message, options) == :ok
        assert_receive @message
        refute_received @message
      end
    end

    test "sends to another process" do
      pid = spawn_link(fn -> Process.sleep(:infinity) end)

      assert :erlang.send(pid, @message, []) == :ok
      assert Process.info(pid, :messages) == {:messages, [@message]}
      refute_received @message
    end

    test "a reply alias takes one message" do
      ref = :erlang.alias([:reply])

      assert :erlang.send(ref, @message, []) == :ok
      assert :erlang.send(ref, @message, []) == :ok

      assert_receive @message
      refute_receive @message, 10
    end

    test "priority puts the message ahead only through a priority alias" do
      priority_monitor =
        :erlang.monitor(:time_offset, :clock_service, [:priority, alias: :explicit_unalias])

      for {dest, options, ahead?} <- [
            {:erlang.alias([:priority]), [:priority], true},
            {:erlang.alias([:reply, :priority]), [:nosuspend, :priority, :noconnect], true},
            {:erlang.alias([:priority]), [], false},
            {:erlang.alias([:priority]), [:nosuspend], false},
            {:erlang.alias([]), [:priority], false},
            {priority_monitor, [:priority], false},
            {self(), [:priority], false}
          ] do
        send(self(), :ordinary)
        assert :erlang.send(dest, @message, options) == :ok

        assert_priority_order(@message, :ordinary, ahead?)
      end
    end

    # The BEAM logs an error for each message to a PID, reference or port of another creation.
    @tag :capture_log
    test "drops a message to a destination of the client's node that is gone, with each option" do
      {ended_pid, monitor} = spawn_monitor(fn -> :ok end)
      assert_receive {:DOWN, ^monitor, :process, ^ended_pid, :normal}

      for options <- @valid_options,
          dest <- [
            ended_pid,
            remote_pid(node(), 7),
            make_ref(),
            remote_ref(node(), 7),
            closed_port(),
            other_creation_port(),
            {:my_unregistered_name, node()},
            {:undefined, node()}
          ] do
        assert :erlang.send(dest, @message, options) == :ok
      end

      refute_received @message
    end

    test "drops a message to another node, and returns noconnect with that option" do
      :erlang.register(:my_name_to_send_3_to_2, self())

      for dest <- [remote_pid(), remote_ref(), {:my_name_to_send_3_to_2, :a@host}] do
        assert Enum.map(@valid_options, &:erlang.send(dest, @message, &1)) ==
                 [:ok, :noconnect, :ok, :ok, :noconnect]
      end

      refute_received @message
    end

    test "raises ArgumentError if the destination is invalid" do
      for dest <- [
            1,
            :my_unregistered_name,
            :undefined,
            remote_port(),
            {1, node()},
            {:a, 1},
            {:a, :b, :c}
          ],
          options <- @valid_options do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid destination"),
                     {:erlang, :send, [dest, @message, options]}
      end
    end

    test "raises ArgumentError if an option is invalid" do
      for option <- [:a, 1, {:priority, true}] do
        assert_error ArgumentError,
                     build_argument_error_msg(3, "invalid option in list"),
                     {:erlang, :send, [self(), @message, [:noconnect, option]]}
      end

      refute_received @message
    end

    test "raises ArgumentError if the options are not a proper list" do
      for {options, text} <- [
            {:a, "not a list"},
            {[:noconnect | :nosuspend], "not a proper list"}
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(3, text),
                     {:erlang, :send, [self(), @message, options]}
      end

      refute_received @message
    end

    test "checks the options before the destination" do
      args = [1, @message, [:a]]

      assert send_error_frame(args) ==
               {:erlang, :send, args, [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
    end

    test "error frame carries the options for an invalid destination" do
      args = [1, @message, []]

      assert send_error_frame(args) == {:erlang, :send, args, @erts_info}
    end

    defp send_error_frame(args) do
      apply(:erlang, :send, args)
    rescue
      _error -> hd(wrap_term(__STACKTRACE__))
    end
  end

  describe "send_after/3" do
    @message {:my_message, 1}

    test "sends the message itself at the given time, not before" do
      start_time = System.monotonic_time()
      ref = :erlang.send_after(100, self(), @message)

      assert is_reference(ref)
      assert :erlang.read_timer(ref) in 0..100

      assert_receive @message, 5_000

      assert System.monotonic_time() - start_time >=
               System.convert_time_unit(100, :millisecond, :native)

      assert :erlang.read_timer(ref) == false
    end

    test "sends to another process" do
      parent = self()

      pid =
        spawn_link(fn ->
          receive do
            message -> send(parent, {:received, message})
          end
        end)

      :erlang.send_after(10, pid, @message)

      assert_receive {:received, @message}, 5_000
      refute_received @message
    end

    test "doesn't send the message before it returns if the time is 0" do
      # The message can arrive right after the call, so the test can't check that it isn't there yet.
      :erlang.send_after(0, self(), @message)

      assert_receive @message, 5_000
    end

    test "gives each timer its own reference" do
      ref_1 = :erlang.send_after(10, self(), @message)
      ref_2 = :erlang.send_after(10, self(), @message)

      assert ref_1 != ref_2
    end

    test "returns a reference but sets no timer if the process has ended" do
      {pid, monitor} = spawn_monitor(fn -> :ok end)
      assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}

      ref = :erlang.send_after(60_000, pid, @message)

      assert is_reference(ref)
      assert :erlang.read_timer(ref) == false
    end

    test "sends to a registered name" do
      :erlang.register(:my_name_to_send_after_to, self())
      :erlang.send_after(10, :my_name_to_send_after_to, @message)

      assert_receive @message, 5_000
    end

    test "sets a timer for an unregistered name, and drops the message" do
      ref = :erlang.send_after(60_000, :my_unregistered_name, @message)
      assert :erlang.cancel_timer(ref) in 1..60_000

      :erlang.send_after(0, :my_unregistered_name, @message)
      refute_receive @message, 20
    end

    test "accepts a time that ends by the end of the clock" do
      # The margin is for the time that passes until the call.
      time = clock_limit(:end_time) - :erlang.monotonic_time(:millisecond) - 60_000
      ref = :erlang.send_after(time, self(), @message)

      assert :erlang.cancel_timer(ref) in (time - 60_000)..time
    end

    test "raises ArgumentError if the time ends after the end of the clock" do
      time = clock_limit(:end_time) - :erlang.monotonic_time(:millisecond) + 10

      assert_error ArgumentError,
                   build_argument_error_msg(1, "exceeds the maximum supported time value"),
                   {:erlang, :send_after, [time, self(), @message]}
    end

    test "raises ArgumentError if the time is larger than 64 bits" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "exceeds the maximum supported time value"),
                   {:erlang, :send_after, [2 ** 80, self(), @message]}
    end

    test "raises ArgumentError if the time is negative" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "out of range"),
                   {:erlang, :send_after, [-1, self(), @message]}
    end

    test "raises ArgumentError if the time is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an integer"),
                   {:erlang, :send_after, [1.0, self(), @message]}
    end

    test "raises ArgumentError if the destination is a PID of another node" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a local pid"),
                   {:erlang, :send_after, [1, remote_pid(), @message]}
    end

    # The BEAM blames no argument here, since the node is the local one.
    test "raises ArgumentError if the destination is a PID of another creation of the local node" do
      pid = remote_pid(node(), :erlang.system_info(:creation) + 1)

      assert_error ArgumentError, "argument error", {:erlang, :send_after, [1, pid, @message]}
    end

    test "raises ArgumentError if the destination is a {name, node} tuple" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a pid or an atom"),
                   {:erlang, :send_after, [1, {:a, node()}, @message]}
    end

    test "raises ArgumentError if the destination is a reference" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a pid or an atom"),
                   {:erlang, :send_after, [1, make_ref(), @message]}
    end

    test "raises ArgumentError that reports all the invalid arguments" do
      expected_msg =
        build_multi_argument_error_msg([{1, "not an integer"}, {2, "not a pid or an atom"}])

      assert_error ArgumentError, expected_msg, {:erlang, :send_after, [:a, 5, @message]}
    end

    test "error frame carries args and error_info with the cause for an invalid time" do
      # The destination is invalid too, but the time is checked first.
      assert timer_error_frame(:send_after, [-1, 5, :a]) ==
               {:erlang, :send_after, [-1, 5, :a],
                [error_info: %{cause: :time, module: :erl_erts_errors}]}
    end

    test "error frame carries args and error_info without a cause for an invalid destination" do
      assert timer_error_frame(:send_after, [1, 5, :a]) ==
               {:erlang, :send_after, [1, 5, :a], @erts_info}
    end
  end

  describe "send_after/4" do
    @message {:my_message, 1}

    # Sets a timer with the given time and options, and returns the milliseconds it has left.
    defp send_after_time_left(time, options) do
      time
      |> :erlang.send_after(self(), @message, options)
      |> :erlang.cancel_timer()
    end

    test "takes a relative time if there are no options" do
      assert send_after_time_left(60_000, []) in 1..60_000
    end

    test "takes a relative time with {abs, false}" do
      assert send_after_time_left(60_000, abs: false) in 1..60_000
    end

    test "takes an Erlang monotonic time with {abs, true}" do
      time = :erlang.monotonic_time(:millisecond) + 60_000

      assert send_after_time_left(time, abs: true) in 1..60_000
    end

    test "uses the last one if an option is repeated" do
      time = :erlang.monotonic_time(:millisecond) + 60_000

      assert send_after_time_left(60_000, abs: true, abs: false) in 1..60_000
      assert send_after_time_left(time, abs: false, abs: true) in 1..60_000
    end

    test "sends the message itself at an absolute time" do
      time = :erlang.monotonic_time(:millisecond) + 100
      :erlang.send_after(time, self(), @message, abs: true)

      assert_receive @message, 5_000
      assert :erlang.monotonic_time(:millisecond) >= time
    end

    test "sends the message at once, but after it returns, if an absolute time has passed" do
      # The message can arrive right after the call, so the test can't check that it isn't there yet.
      time = :erlang.monotonic_time(:millisecond) - 100
      :erlang.send_after(time, self(), @message, abs: true)

      assert_receive @message, 5_000
    end

    test "accepts an absolute time at the start and at the end of the clock" do
      start_time = clock_limit(:start_time)
      end_time = clock_limit(:end_time)

      assert is_reference(:erlang.send_after(start_time, self(), @message, abs: true))
      assert is_integer(send_after_time_left(end_time, abs: true))
    end

    test "raises ArgumentError if an absolute time is before the start of the clock" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "out of range"),
                   {:erlang, :send_after,
                    [clock_limit(:start_time) - 1, self(), @message, [abs: true]]}
    end

    test "raises ArgumentError if an absolute time is after the end of the clock" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "exceeds the maximum supported time value"),
                   {:erlang, :send_after,
                    [clock_limit(:end_time) + 1, self(), @message, [abs: true]]}
    end

    test "raises ArgumentError if a relative time is negative" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "out of range"),
                   {:erlang, :send_after, [-1, self(), @message, [abs: false]]}
    end

    test "raises ArgumentError if the destination is invalid" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a pid or an atom"),
                   {:erlang, :send_after, [1, 5, @message, []]}
    end

    # The BEAM reports the options, the 4th argument, as the 3rd one.
    test "raises ArgumentError if the options are not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a list"),
                   {:erlang, :send_after, [1, self(), @message, :a]}
    end

    test "raises ArgumentError if the options are not a proper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a proper list"),
                   {:erlang, :send_after, [1, self(), @message, [{:abs, true} | :x]]}
    end

    test "raises ArgumentError if an option is invalid" do
      for option <- [
            :abs,
            {:abs},
            {:abs, 1},
            {:abs, nil},
            {:abs, true, true},
            {:a, true},
            {"abs", true}
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(3, "invalid option in list"),
                     {:erlang, :send_after, [1, self(), @message, [{:abs, true}, option]]}
      end
    end

    test "raises ArgumentError that reports all the invalid arguments" do
      expected_msg =
        build_multi_argument_error_msg([
          {1, "not an integer"},
          {2, "not a pid or an atom"},
          {3, "invalid option in list"}
        ])

      assert_error ArgumentError, expected_msg, {:erlang, :send_after, [:a, 5, @message, [:b]]}
    end

    test "raises ArgumentError that doesn't report a time past the end of the clock next to invalid options" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid option in list"),
                   {:erlang, :send_after, [2 ** 80, self(), @message, [:a]]}
    end

    test "error frame carries args and error_info with the cause for invalid options" do
      # The time and the destination are invalid too, but the options are checked first.
      assert timer_error_frame(:send_after, [-1, 5, :a, [:b]]) ==
               {:erlang, :send_after, [-1, 5, :a, [:b]],
                [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
    end

    test "error frame carries args and error_info with the cause for an invalid time" do
      assert timer_error_frame(:send_after, [-1, 5, :a, []]) ==
               {:erlang, :send_after, [-1, 5, :a, []],
                [error_info: %{cause: :time, module: :erl_erts_errors}]}
    end

    test "error frame carries args and error_info without a cause for an invalid destination" do
      assert timer_error_frame(:send_after, [1, 5, :a, []]) ==
               {:erlang, :send_after, [1, 5, :a, []], @erts_info}
    end
  end

  # On the server, the local node is `nonode@nohost` if the node is not alive. On the client it's
  # always `hologram_client`.
  describe "set_cookie/2" do
    test "local node" do
      assert_error ArgumentError,
                   build_argument_error_msg(
                     1,
                     "the node name is not part of a distributed system"
                   ),
                   {:erlang, :set_cookie, [:nonode@nohost, :my_cookie]}
    end

    test "another node" do
      assert_error ErlangError,
                   build_erlang_error_msg(":distribution_not_started"),
                   {:erlang, :set_cookie, [:a@host, :my_cookie]}
    end

    test "node is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom"),
                   {:erlang, :set_cookie, [1, :my_cookie]}
    end

    test "cookie is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an atom"),
                   {:erlang, :set_cookie, [:a@host, 2]}
    end

    test "local node and cookie is not an atom" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {1, "the node name is not part of a distributed system"},
                     {2, "not an atom"}
                   ]),
                   {:erlang, :set_cookie, [:nonode@nohost, 2]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.set_cookie(arg, :my_cookie)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :set_cookie, [1, :my_cookie], @erts_info}
    end
  end

  describe "setelement/3" do
    test "replaces a middle element" do
      assert :erlang.setelement(2, {1, 2, 3}, :a) === {1, :a, 3}
    end

    test "replaces the first element" do
      assert :erlang.setelement(1, {1, 2}, :a) === {:a, 2}
    end

    test "replaces the last element" do
      assert :erlang.setelement(2, {1, 2}, :a) === {1, :a}
    end

    test "raises ArgumentError if the first argument is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an integer"),
                   {:erlang, :setelement, [:b, {1, 2}, :a]}
    end

    test "raises ArgumentError if the second argument is not a tuple" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a tuple"),
                   {:erlang, :setelement, [1, :b, :a]}
    end

    test "raises ArgumentError if the index is larger than the size of the tuple" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "out of range"),
                   {:erlang, :setelement, [3, {1, 2}, :a]}
    end

    test "raises ArgumentError if the index is not positive" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "out of range"),
                   {:erlang, :setelement, [0, {1, 2}, :a]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(0)

      top_frame =
        try do
          :erlang.setelement(arg, {:a}, :x)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :setelement, [0, {:a}, :x], @erts_info}
    end
  end

  describe "setnode/2" do
    test "plausible args" do
      assert_error ArgumentError, "argument error", {:erlang, :setnode, [:a@host, 1]}
    end

    test "args of wrong types" do
      assert_error ArgumentError, "argument error", {:erlang, :setnode, [1, :a]}
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :erlang.setnode(:a@host, 1)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :setnode, [:a@host, 1], @erts_info}
    end
  end

  describe "size/1" do
    test "returns the number of elements in a tuple" do
      assert :erlang.size({:a, :b}) == 2
    end

    test "returns 0 for an empty tuple" do
      assert :erlang.size({}) == 0
    end

    test "returns the number of bytes in a binary" do
      assert :erlang.size("abc") == 3
    end

    test "returns 0 for an empty binary" do
      assert :erlang.size("") == 0
    end

    test "rounds the size of a bitstring down to whole bytes" do
      assert :erlang.size(<<1, 2, 3::3>>) == 2
    end

    test "returns 0 for a bitstring shorter than a byte" do
      assert :erlang.size(<<3::3>>) == 0
    end

    test "raises ArgumentError if the argument is not a tuple or a bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not tuple or binary"),
                   {:erlang, :size, [:abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.size(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :size, [:abc], @erts_info}
    end
  end

  describe "spawn/1" do
    test "returns a new PID each time" do
      pid_1 = :erlang.spawn(fn -> :ok end)
      pid_2 = :erlang.spawn(fn -> :ok end)

      assert is_pid(pid_1)
      assert is_pid(pid_2)
      assert pid_1 != pid_2
      assert pid_1 != self()
    end

    test "runs the fun as the process with the returned PID" do
      parent = self()
      pid = :erlang.spawn(fn -> :erlang.send(parent, {:self_result, :erlang.self()}) end)

      assert_receive {:self_result, ^pid}
    end

    @tag :capture_log
    test "fails only the spawned process if the fun raises" do
      reason = exit_reason_of_spawned(fn -> :erlang.spawn(fn -> raise "my message" end) end)

      assert {%RuntimeError{message: "my message"}, _stacktrace} = reason
    end

    @tag :capture_log
    test "fails only the spawned process if the fun takes args" do
      fun = wrap_term(fn x -> x end)
      reason = exit_reason_of_spawned(fn -> :erlang.spawn(fun) end)

      assert {{:badarity, {^fun, []}}, _stacktrace} = reason
    end

    @tag :capture_log
    test "fails only the spawned process if the argument is a tuple of two atoms" do
      arg = wrap_term({Module1, :fun_0})
      reason = exit_reason_of_spawned(fn -> :erlang.spawn(arg) end)

      assert {{:badfun, {Module1, :fun_0}}, _stacktrace} = reason
    end

    test "raises ArgumentError if the argument is an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a fun"),
                   {:erlang, :spawn, [1]}
    end

    test "raises ArgumentError if the first element of a tuple is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a fun"),
                   {:erlang, :spawn, [{1, :a}]}
    end

    test "raises ArgumentError if the second element of a tuple is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a fun"),
                   {:erlang, :spawn, [{:a, 1}]}
    end

    test "raises ArgumentError if the argument is a 3-element tuple" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a fun"),
                   {:erlang, :spawn, [{:a, :b, :c}]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.spawn(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :spawn, [1], @erts_info}
    end
  end

  describe "spawn/3" do
    test "calls the function with the args in a new process" do
      pid = :erlang.spawn(:erlang, :send, [self(), :my_message])

      assert is_pid(pid)
      assert pid != self()
      assert_receive :my_message
    end

    @tag :capture_log
    test "fails only the spawned process if the function doesn't exist" do
      reason =
        exit_reason_of_spawned(fn -> :erlang.spawn(Module1, :nonexistent_fun, [1, 2]) end)

      assert {:undef, [{Module1, :nonexistent_fun, [1, 2], _location} | _rest]} = reason
    end

    @tag :capture_log
    test "fails only the spawned process if there are 1024 arguments" do
      args = List.duplicate(1, 1_024)
      reason = exit_reason_of_spawned(fn -> :erlang.spawn(Module1, :fun_0, args) end)

      assert {:system_limit, [{:erlang, :apply, [Module1, :fun_0, ^args], _location} | _rest]} =
               reason
    end

    test "raises ArgumentError if the first argument is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom"),
                   {:erlang, :spawn, [123, :fun_0, []]}
    end

    test "raises ArgumentError if the second argument is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an atom"),
                   {:erlang, :spawn, [Module1, 123, []]}
    end

    test "raises ArgumentError if the third argument is not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a list"),
                   {:erlang, :spawn, [Module1, :fun_0, 123]}
    end

    test "raises ArgumentError if the third argument is not a proper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a proper list"),
                   {:erlang, :spawn, [Module1, :fun_2, [1 | 2]]}
    end

    test "raises ArgumentError that reports all the invalid arguments" do
      expected_msg =
        build_multi_argument_error_msg([
          {1, "not an atom"},
          {2, "not an atom"},
          {3, "not a list"}
        ])

      assert_error ArgumentError, expected_msg, {:erlang, :spawn, [1, 2, 3]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:bad)

      top_frame =
        try do
          :erlang.spawn(:m, :f, arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :spawn, [:m, :f, :bad], @erts_info}
    end
  end

  describe "spawn_link/3" do
    test "links the new process to the caller before it runs" do
      # It sleeps, so the link is still there when it's read.
      pid = :erlang.spawn_link(:timer, :sleep, [:infinity])
      on_exit(fn -> Process.exit(pid, :kill) end)

      assert {:links, [self_pid]} = Process.info(self(), :links)
      assert self_pid == pid
    end

    test "sends the caller an exit signal when the new process ends" do
      Process.flag(:trap_exit, true)

      pid = :erlang.spawn_link(:erlang, :exit, [:boom])

      assert_receive {:EXIT, ^pid, :boom}
    end

    test "the new process's flags have the defaults, whatever the parent's flags are" do
      assert_default_process_flags(&:erlang.spawn_link(:erlang, :apply, [&1, []]))
    end

    test "raises ArgumentError if the first argument is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom"),
                   {:erlang, :spawn_link, [123, :a, []]}
    end

    test "raises ArgumentError if the second argument is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an atom"),
                   {:erlang, :spawn_link, [:erlang, 123, []]}
    end

    test "raises ArgumentError if the third argument is not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a list"),
                   {:erlang, :spawn_link, [:erlang, :a, 123]}
    end

    test "raises ArgumentError if the third argument is not a proper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a proper list"),
                   {:erlang, :spawn_link, [:erlang, :a, [1 | 2]]}
    end

    test "raises ArgumentError that reports all the invalid arguments" do
      expected_msg =
        build_multi_argument_error_msg([
          {1, "not an atom"},
          {2, "not an atom"},
          {3, "not a list"}
        ])

      assert_error ArgumentError, expected_msg, {:erlang, :spawn_link, [1, 2, 3]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:bad)

      top_frame =
        try do
          :erlang.spawn_link(:m, :f, arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :spawn_link, [:m, :f, :bad], @erts_info}
    end
  end

  describe "spawn_opt/4" do
    @spawn_flag_defaults [
      async_dist: false,
      fullsweep_after: 65_535,
      max_heap_size: %{size: 0, kill: true, error_logger: true, include_shared_binaries: false},
      message_queue_data: :on_heap,
      min_bin_vheap_size: 46_422,
      min_heap_size: 233,
      priority: :normal,
      scheduler: 0
    ]

    # Spawns a process that sets the flag, and returns the old value it got.
    defp child_flag(name, options) do
      parent = self()
      ref = make_ref()

      read = fn ->
        send(parent, {ref, :erlang.process_flag(name, @spawn_flag_defaults[name])})
      end

      :erlang.spawn_opt(:erlang, :apply, [read, []], options)

      assert_receive {^ref, value}
      value
    end

    test "with no options spawns the process without a link or a monitor" do
      pid = :erlang.spawn_opt(:erlang, :is_atom, [:a], [])

      assert is_pid(pid)
      assert Process.info(self(), :links) == {:links, []}
      assert Process.info(self(), :monitors) == {:monitors, []}
    end

    test "with link links the new process to the caller before it runs" do
      # It sleeps, so the link is still there when it's read.
      pid = :erlang.spawn_opt(:timer, :sleep, [:infinity], [:link])
      on_exit(fn -> Process.exit(pid, :kill) end)

      assert {:links, [self_pid]} = Process.info(self(), :links)
      assert self_pid == pid
    end

    test "with priority inside link, the last link option with a list sets the priority of the caller's side" do
      Process.flag(:trap_exit, true)

      for {options, ahead?} <- [
            {[link: []], false},
            {[link: [:priority]], true},
            {[{:link, [:priority]}, :link], true},
            {[:link, {:link, [:priority]}], true},
            {[link: [], link: [:priority]], true},
            {[link: [:priority], link: []], false},
            {[{:link, [:priority]}, {:link, []}, :link], false}
          ] do
        send(self(), :ordinary)
        {pid, monitor} = :erlang.spawn_opt(:erlang, :exit, [:boom], [:monitor | options])

        # The DOWN comes after the EXIT.
        assert_receive {:DOWN, ^monitor, :process, ^pid, :boom}

        assert_priority_order({:EXIT, pid, :boom}, :ordinary, ahead?)
      end
    end

    test "with monitor returns the PID and the monitor's reference, and monitors the new process before it runs" do
      {pid, ref} = :erlang.spawn_opt(:erlang, :is_atom, [:a], [:monitor])

      assert is_reference(ref)
      assert Process.info(self(), :links) == {:links, []}
      assert_receive {:DOWN, ^ref, :process, ^pid, :normal}
    end

    test "with link and monitor gives the EXIT before the DOWN" do
      Process.flag(:trap_exit, true)

      for options <- [[:link, :monitor], [:monitor, :link], [{:monitor, []}, {:link, []}]] do
        {pid, ref} = :erlang.spawn_opt(:erlang, :exit, [:boom], options)

        assert_receive message_1
        assert_receive message_2

        assert message_1 == {:EXIT, pid, :boom}
        assert message_2 == {:DOWN, ref, :process, pid, :boom}
      end
    end

    test "takes each option" do
      max_heap_map = %{
        size: 233,
        kill: true,
        error_logger: false,
        include_shared_binaries: true,
        other: 1
      }

      option_lists = [
        [priority: :low],
        [priority: :normal],
        [priority: :high],
        [priority: :max],
        [min_heap_size: 0],
        [min_heap_size: 1000],
        [min_bin_vheap_size: 46_422],
        [max_heap_size: 0],
        [min_heap_size: 1000, max_heap_size: 0],
        [max_heap_size: 2 ** 59 - 1],
        [max_heap_size: max_heap_map],
        [fullsweep_after: 0],
        [fullsweep_after: 2 ** 59 - 1],
        [message_queue_data: :off_heap],
        [message_queue_data: :on_heap],
        [async_dist: true],
        [async_dist: false],
        [scheduler: 0],
        [scheduler: 1]
      ]

      for options <- option_lists do
        assert is_pid(:erlang.spawn_opt(:erlang, :is_atom, [:a], options))
      end

      assert Process.info(self(), :links) == {:links, []}
      assert Process.info(self(), :monitors) == {:monitors, []}
    end

    @tag timeout: 120_000
    test "compares the system flags' sizes too" do
      result =
        eval_on_peer(
          quote do
            spawn_with = fn options ->
              try do
                is_pid(:erlang.spawn_opt(:erlang, :is_atom, [:a], options))
              rescue
                error in ArgumentError -> error.message
              end
            end

            :erlang.system_flag(:max_heap_size, 5_000_000)

            fitting_defaults =
              Enum.map(
                [[], [min_heap_size: 5_000_000], [min_heap_size: 5_000_000, max_heap_size: 0]],
                spawn_with
              )

            # The system flags alone don't fit together now.
            :erlang.system_flag(:min_heap_size, 5_000_000)

            unfitting_defaults =
              Enum.map([[], [:link], [min_heap_size: 0], [max_heap_size: 0]], spawn_with)

            # Without a list of options nothing is compared.
            {fitting_defaults, unfitting_defaults,
             is_pid(:erlang.spawn_link(:erlang, :is_atom, [:a]))}
          end
        )

      message = build_argument_error_msg(4, "invalid spawn option")

      assert result == {[true, message, true], [message, message, message, true], true}
    end

    test "compares max_heap_size with the last min_heap_size, rounded up to a heap size" do
      for options <- [
            [min_heap_size: 2_000, max_heap_size: 2_586],
            [max_heap_size: 2_586, min_heap_size: 2_000],
            [min_heap_size: 5_000, max_heap_size: 300, min_heap_size: 0],
            [min_heap_size: 5_000, max_heap_size: 300, max_heap_size: 0]
          ] do
        assert is_pid(:erlang.spawn_opt(:erlang, :is_atom, [:a], options))
      end

      for options <- [
            [min_heap_size: 2_000, max_heap_size: 2_000],
            [min_heap_size: 2_000, max_heap_size: 2_585],
            [max_heap_size: 2_585, min_heap_size: 2_000],
            [min_heap_size: 234, max_heap_size: 375]
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(4, "invalid spawn option"),
                     {:erlang, :spawn_opt, [:erlang, :is_atom, [:a], options]}
      end
    end

    test "with priority inside monitor, the last monitor option decides whether the DOWN message goes ahead" do
      for {options, ahead?} <- [
            {[:monitor], false},
            {[monitor: []], false},
            {[monitor: [:priority]], true},
            {[:monitor, {:monitor, [:priority]}], true},
            {[monitor: [], monitor: [:priority]], true},
            {[{:monitor, [:priority]}, :monitor], false},
            {[monitor: [:priority], monitor: []], false}
          ] do
        send(self(), :ordinary)
        {pid, ref} = :erlang.spawn_opt(:erlang, :is_atom, [:a], options)

        assert_down_order({:DOWN, ref, :process, pid, :normal}, ahead?)
      end
    end

    test "takes priority in {link, Opts} and {monitor, Opts}" do
      options = [link: [:priority], monitor: [:priority]]
      {pid, ref} = :erlang.spawn_opt(:timer, :sleep, [:infinity], options)
      on_exit(fn -> Process.exit(pid, :kill) end)

      assert is_reference(ref)
      assert Process.info(self(), :links) == {:links, [pid]}
      assert Process.info(self(), :monitors) == {:monitors, [process: pid]}
    end

    test "raises ArgumentError for a bad argument next to valid {link, Opts} and {monitor, Opts}" do
      options = [link: [:priority], monitor: [tag: :a]]

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom"),
                   {:erlang, :spawn_opt, [1, :is_atom, [:a], options]}
    end

    test "raises ArgumentError if an option is invalid" do
      option_lists = [
        [:a],
        [:reply],
        [reply_tag: :a],
        [link: :a],
        [link: [:a]],
        [{:link, [], 1}],
        [monitor: [:a]],
        [monitor: [alias: :a]],
        [monitor: [alias: :reply]],
        [monitor: [{:tag, :a} | :a]],
        # A bad option counts also when a later one replaces it.
        [{:monitor, [:a]}, :monitor],
        [priority: :a],
        [min_heap_size: -1],
        [min_heap_size: 2 ** 59],
        [min_bin_vheap_size: -1],
        [max_heap_size: -1],
        [max_heap_size: 232],
        [max_heap_size: 2 ** 59],
        [max_heap_size: 1.0],
        [max_heap_size: %{}],
        [max_heap_size: %{kill: true}],
        [max_heap_size: %{size: 0, kill: 1}],
        [max_heap_size: %{size: 5}],
        [min_heap_size: 1000, max_heap_size: 500],
        [max_heap_size: 500, min_heap_size: 1000],
        [fullsweep_after: -1],
        [message_queue_data: :a],
        [async_dist: 1],
        # Flags that aren't options.
        [error_handler: :a],
        [monitor_nodes: true],
        [save_calls: 1],
        [sensitive: true],
        [trap_exit: true],
        [scheduler: -1],
        [scheduler: :a]
      ]

      for options <- option_lists do
        assert_error ArgumentError,
                     build_argument_error_msg(4, "invalid spawn option"),
                     {:erlang, :spawn_opt, [:erlang, :is_atom, [:a], options]}
      end
    end

    test "raises ArgumentError if the fourth argument is not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(4, "not a list"),
                   {:erlang, :spawn_opt, [:erlang, :is_atom, [:a], :link]}
    end

    test "raises ArgumentError if the fourth argument is not a proper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(4, "not a proper list"),
                   {:erlang, :spawn_opt, [:erlang, :is_atom, [:a], [:link | :monitor]]}
    end

    test "raises ArgumentError if the first argument is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom"),
                   {:erlang, :spawn_opt, [123, :is_atom, [:a], []]}
    end

    test "raises ArgumentError if the second argument is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an atom"),
                   {:erlang, :spawn_opt, [:erlang, 123, [:a], []]}
    end

    test "raises ArgumentError if the third argument is not a proper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a proper list"),
                   {:erlang, :spawn_opt, [:erlang, :is_atom, [1 | 2], []]}
    end

    test "raises ArgumentError that reports the invalid arguments and the invalid option" do
      expected_msg =
        build_multi_argument_error_msg([
          {1, "not an atom"},
          {2, "not an atom"},
          {3, "not a list"},
          {4, "invalid spawn option"}
        ])

      assert_error ArgumentError, expected_msg, {:erlang, :spawn_opt, [1, 2, 3, [:a]]}
    end

    test "error frame carries args and error_info, with the badopt cause for an invalid option" do
      bad_args = wrap_term([:m, :f, :a, []])
      bad_options = wrap_term([:erlang, :is_atom, [:a], [:a]])

      for {args, error_info} <- [
            {bad_args, @erts_info},
            {bad_options, [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
          ] do
        top_frame =
          try do
            apply(:erlang, :spawn_opt, args)
          rescue
            _error -> hd(wrap_term(__STACKTRACE__))
          end

        assert top_frame == {:erlang, :spawn_opt, args, error_info}
      end
    end
  end

  describe "spawn_opt/4, the new process's flags" do
    test "are the options" do
      cases = [
        {:async_dist, true, true},
        {:fullsweep_after, 10, 10},
        {:fullsweep_after, 70_000, 4_464},
        {:max_heap_size, 5_000, max_heap_size(5_000)},
        {:max_heap_size, %{size: 233, kill: false, other: 1},
         %{max_heap_size(233) | kill: false}},
        {:message_queue_data, :off_heap, :off_heap},
        {:min_heap_size, 1_000, 1_598},
        {:priority, :max, :max},
        {:scheduler, 1, 1}
      ]

      for {name, value, expected} <- cases do
        assert child_flag(name, [{name, value}]) == expected
      end
    end

    test "keep min_bin_vheap_size only next to some of the other options" do
      min_bin_vheap_size = {:min_bin_vheap_size, 46_423}

      for others <- [[], [:link], [async_dist: true], [message_queue_data: :off_heap]] do
        assert child_flag(:min_bin_vheap_size, [min_bin_vheap_size | others]) == 46_422
      end

      for other <- [
            fullsweep_after: 65_535,
            max_heap_size: 0,
            min_heap_size: 0,
            priority: :normal,
            scheduler: 0
          ],
          options <- [[min_bin_vheap_size, other], [other, min_bin_vheap_size]] do
        assert child_flag(:min_bin_vheap_size, options) == 75_113
      end
    end

    test "are the last values of repeated options" do
      options = [
        max_heap_size: %{size: 5_000, kill: false},
        priority: :low,
        max_heap_size: 6_000,
        priority: :high
      ]

      assert child_flag(:max_heap_size, options) == max_heap_size(6_000)
      assert child_flag(:priority, options) == :high
    end

    @tag timeout: 120_000
    test "are at least the sizes of the system flags, which also fill the missing max_heap_size options" do
      no_limit = %{max_heap_size(0) | error_logger: false, kill: false}

      cases = [
        {:fullsweep_after, [], 7},
        {:fullsweep_after, [priority: :low], 7},
        {:fullsweep_after, [fullsweep_after: 3], 3},
        {:max_heap_size, [], no_limit},
        {:max_heap_size, [max_heap_size: 5_000_000], %{no_limit | size: 5_000_000}},
        {:min_heap_size, [], 1_598},
        {:min_heap_size, [min_heap_size: 300], 1_598},
        {:min_heap_size, [min_heap_size: 2_000], 2_586},
        {:min_bin_vheap_size, [min_bin_vheap_size: 90_000], 75_113},
        {:min_bin_vheap_size, [priority: :low, min_bin_vheap_size: 100], 75_113}
      ]

      result =
        eval_on_peer(
          quote do
            :erlang.system_flag(:fullsweep_after, 7)
            :erlang.system_flag(:min_heap_size, 1_000)
            :erlang.system_flag(:min_bin_vheap_size, 50_000)
            :erlang.system_flag(:max_heap_size, %{size: 0, error_logger: false, kill: false})

            parent = self()

            for {flag, options, _expected} <- unquote(Macro.escape(cases)) do
              read = fn -> send(parent, {:value, :erlang.process_flag(flag, 0)}) end
              :erlang.spawn_opt(:erlang, :apply, [read, []], options)

              receive do
                {:value, value} -> value
              end
            end
          end
        )

      assert result == for({_flag, _options, expected} <- cases, do: expected)
    end

    test "have the defaults without options, whatever the parent's flags are" do
      assert_default_process_flags(&:erlang.spawn_opt(:erlang, :apply, [&1, []], []))
    end
  end

  describe "spawn_opt/4, {monitor, Opts} with options" do
    test "puts the tag in the DOWN message" do
      {pid, ref} = :erlang.spawn_opt(:erlang, :is_atom, [:a], monitor: [tag: :my_tag])

      assert_receive {:my_tag, ^ref, :process, ^pid, :normal}
      refute :erlang.unalias(ref)
    end

    test "makes an alias of the caller with the monitor's reference" do
      for {mode, kept?} <- [explicit_unalias: true, demonitor: false, reply_demonitor: false] do
        {pid, ref} = :erlang.spawn_opt(:erlang, :is_atom, [:a], monitor: [alias: mode])

        assert_receive {:DOWN, ^ref, :process, ^pid, :normal}
        assert :erlang.unalias(ref) == kept?
      end
    end

    test "is replaced whole by a later monitor option" do
      tag = {:tag, :my_tag}
      alias_option = {:alias, :explicit_unalias}

      for {options, expected_tag, alias?} <- [
            {[{:monitor, [tag, alias_option]}, :monitor], :DOWN, false},
            {[monitor: [tag, alias_option], monitor: []], :DOWN, false},
            {[monitor: [alias_option], monitor: [tag]], :my_tag, false},
            {[monitor: [tag], monitor: [alias_option]], :DOWN, true},
            {[:monitor, {:monitor, [tag, alias_option]}], :my_tag, true}
          ] do
        {pid, ref} = :erlang.spawn_opt(:erlang, :is_atom, [:a], options)

        assert_receive {^expected_tag, ^ref, :process, ^pid, :normal}
        assert :erlang.unalias(ref) == alias?
      end
    end
  end

  describe "spawn_request_abandon/1" do
    test "returns false for a spawn request, which is answered already" do
      ref = :erts_internal.spawn_request(:erlang, :node, [], [])

      assert :erlang.spawn_request_abandon(ref) === false

      # The reply stays in the mailbox
      assert_received {:spawn_reply, ^ref, :ok, _pid}
    end

    test "returns false for a reference of no request, also of another node" do
      remote_ref =
        :erlang.binary_to_term(<<131, 90, 3::16, 119, 6, "a@host", 1::32, 3::32, 2::32, 1::32>>)

      assert :erlang.spawn_request_abandon(make_ref()) === false
      assert :erlang.spawn_request_abandon(remote_ref) === false
    end

    test "error frame carries args and error_info" do
      top_frame =
        try do
          :a
          |> wrap_term()
          |> :erlang.spawn_request_abandon()
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :spawn_request_abandon, [:a], @erts_info}
    end
  end

  describe "split_binary/2" do
    test "splits binary at position 0" do
      binary = "0123456789"

      assert :erlang.split_binary(binary, 0) == {"", "0123456789"}
    end

    test "splits binary at middle position" do
      binary = "0123456789"

      assert :erlang.split_binary(binary, 3) == {"012", "3456789"}
    end

    test "splits binary at end position" do
      binary = "0123456789"

      assert :erlang.split_binary(binary, 10) == {"0123456789", ""}
    end

    test "splits empty binary" do
      binary = ""

      assert :erlang.split_binary(binary, 0) == {"", ""}
    end

    test "splits single character binary" do
      binary = "a"

      assert :erlang.split_binary(binary, 1) == {"a", ""}
    end

    test "splits Unicode binary" do
      binary = "全息图全息图"

      assert :erlang.split_binary(binary, 4) ==
               {<<229, 133, 168, 230>>,
                <<129, 175, 229, 155, 190, 229, 133, 168, 230, 129, 175, 229, 155, 190>>}
    end

    test "raises ArgumentError if the first argument is not a binary" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:erlang, :split_binary, [:abc, 1]}
    end

    test "raises ArgumentError if the first argument is a non-binary bitstring" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a binary"),
                   {:erlang, :split_binary, [<<1::1, 0::1, 1::1>>, 1]}
    end

    test "raises ArgumentError if the second argument is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an integer"),
                   {:erlang, :split_binary, ["abc", :invalid]}
    end

    test "raises ArgumentError if the second argument is a negative integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   {:erlang, :split_binary, ["abc", -1]}
    end

    test "raises ArgumentError if position is greater than binary size" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   {:erlang, :split_binary, ["abc", 4]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:a)

      top_frame =
        try do
          :erlang.split_binary(arg, 1)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :split_binary, [:a, 1], @erts_info}
    end
  end

  describe "start_timer/3" do
    @message {:my_message, 1}

    test "sends a {timeout, ref, message} tuple at the given time, not before" do
      start_time = System.monotonic_time()
      ref = :erlang.start_timer(100, self(), @message)

      assert is_reference(ref)
      assert :erlang.read_timer(ref) in 0..100

      assert_receive {:timeout, ^ref, @message}, 5_000

      assert System.monotonic_time() - start_time >=
               System.convert_time_unit(100, :millisecond, :native)
    end

    test "sends to a registered name" do
      :erlang.register(:my_name_to_start_timer_to, self())
      ref = :erlang.start_timer(10, :my_name_to_start_timer_to, @message)

      assert_receive {:timeout, ^ref, @message}, 5_000
    end

    test "raises ArgumentError if the time is invalid" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "out of range"),
                   {:erlang, :start_timer, [-1, self(), @message]}
    end

    test "raises ArgumentError if the destination is invalid" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a pid or an atom"),
                   {:erlang, :start_timer, [1, 5, @message]}
    end

    test "error frame carries args and error_info with the cause for an invalid time" do
      assert timer_error_frame(:start_timer, [-1, 5, :a]) ==
               {:erlang, :start_timer, [-1, 5, :a],
                [error_info: %{cause: :time, module: :erl_erts_errors}]}
    end

    test "error frame carries args and error_info without a cause for an invalid destination" do
      assert timer_error_frame(:start_timer, [1, 5, :a]) ==
               {:erlang, :start_timer, [1, 5, :a], @erts_info}
    end
  end

  describe "start_timer/4" do
    @message {:my_message, 1}

    test "sends a {timeout, ref, message} tuple after a relative time if there are no options" do
      ref = :erlang.start_timer(100, self(), @message, [])

      assert :erlang.read_timer(ref) in 0..100
      assert_receive {:timeout, ^ref, @message}, 5_000
    end

    test "sends a {timeout, ref, message} tuple at an absolute time with {abs, true}" do
      time = :erlang.monotonic_time(:millisecond) + 100
      ref = :erlang.start_timer(time, self(), @message, abs: true)

      assert :erlang.read_timer(ref) in 0..100
      assert_receive {:timeout, ^ref, @message}, 5_000
      assert :erlang.monotonic_time(:millisecond) >= time
    end

    test "raises ArgumentError if the time is invalid" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "out of range"),
                   {:erlang, :start_timer, [-1, self(), @message, []]}
    end

    test "raises ArgumentError if the destination is invalid" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a pid or an atom"),
                   {:erlang, :start_timer, [1, 5, @message, []]}
    end

    # The BEAM reports the options, the 4th argument, as the 3rd one.
    test "raises ArgumentError if the options are invalid" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "invalid option in list"),
                   {:erlang, :start_timer, [1, self(), @message, [:a]]}
    end

    test "error frame carries args and error_info with the cause for invalid options" do
      args = [1, self(), :a, [:b]]

      assert timer_error_frame(:start_timer, args) ==
               {:erlang, :start_timer, args,
                [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
    end
  end

  describe "system_flag/2" do
    # The tests that change a flag boot a node, which on a busy machine can take most of the default 60
    # seconds a test has.
    @tag timeout: 120_000
    test "returns the previous backtrace_depth and sets the given one" do
      assert set_backtrace_depths_on_peer([20, 8]) == [8, 20]
    end

    @tag timeout: 120_000
    test "sets a backtrace_depth above 64 to 64" do
      assert set_backtrace_depths_on_peer([65, 8]) == [8, 64]
    end

    @tag timeout: 120_000
    test "takes the largest small integer as the backtrace_depth" do
      assert set_backtrace_depths_on_peer([Bitwise.bsl(1, 59) - 1, 8]) == [8, 64]
    end

    @tag timeout: 120_000
    test "gives a backtrace_depth of 0 back as 0" do
      assert set_backtrace_depths_on_peer([0, 8]) == [8, 0]
    end

    # The BEAM's number depends on the machine, while the client has one.
    test "returns the previous schedulers_online" do
      count = :erlang.system_info(:schedulers_online)

      assert :erlang.system_flag(:schedulers_online, count) == count
    end

    @tag timeout: 120_000
    test "returns the previous heap defaults and sets the given ones" do
      cases = [
        {:fullsweep_after, 65_535, 10},
        {:max_heap_size, max_heap_size(0), max_heap_size(5_000_000)},
        {:min_bin_vheap_size, 46_422, 75_113},
        {:min_heap_size, 233, 376}
      ]

      result =
        eval_on_peer(
          quote do
            for {flag, default, value} <- unquote(Macro.escape(cases)) do
              for new_value <- [value, default, default] do
                :erlang.system_flag(flag, new_value)
              end
            end
          end
        )

      assert result == for({_flag, default, value} <- cases, do: [default, value, default])
    end

    @tag timeout: 120_000
    test "keeps some heap defaults in another form" do
      cases = [
        {:fullsweep_after, 0, 0},
        {:fullsweep_after, 65_536, 65_535},
        {:fullsweep_after, 70_000, 65_535},
        {:fullsweep_after, 2 ** 59 - 1, 65_535},
        {:min_bin_vheap_size, 0, 12},
        {:min_bin_vheap_size, 100, 142},
        {:min_bin_vheap_size, 50_000, 75_113},
        {:min_heap_size, 0, 12},
        {:min_heap_size, 12, 12},
        {:min_heap_size, 13, 38},
        {:min_heap_size, 1_000, 1_598},
        {:min_heap_size, 6_000, 6_772},
        # The largest heap size that fits in a signed 32-bit integer. The min_heap_size is the last
        # case, since a process spawned after it would ask for 17 GB.
        {:min_bin_vheap_size, 2_115_685_508, 2_115_685_508},
        {:min_heap_size, 2_115_685_508, 2_115_685_508}
      ]

      result =
        eval_on_peer(
          quote do
            for {flag, value, _expected} <- unquote(Macro.escape(cases)) do
              :erlang.system_flag(flag, value)
              :erlang.system_info(flag)
            end
          end
        )

      assert result == for({flag, _value, expected} <- cases, do: {flag, expected})
    end

    @tag timeout: 120_000
    test "fills the options missing from a max_heap_size with the current ones" do
      result =
        eval_on_peer(
          quote do
            for value <- [%{size: 0, kill: false, a: 1}, 5_000_000] do
              :erlang.system_flag(:max_heap_size, value)
              :erlang.system_info(:max_heap_size)
            end
          end
        )

      assert result == [
               %{max_heap_size(0) | kill: false},
               %{max_heap_size(5_000_000) | kill: false}
             ]
    end

    @tag timeout: 120_000
    test "takes a max_heap_size from the current min_heap_size up, or 0" do
      result =
        eval_on_peer(
          quote do
            # Rounded up to 5_157_867
            :erlang.system_flag(:min_heap_size, 5_000_000)

            message =
              try do
                :erlang.system_flag(:max_heap_size, 5_157_866)
              rescue
                error in ArgumentError -> error.message
              end

            :erlang.system_flag(:max_heap_size, 5_157_867)

            # min_heap_size can go above the limit
            :erlang.system_flag(:min_heap_size, 5_157_868)

            {message, :erlang.system_flag(:max_heap_size, 0)}
          end
        )

      assert result ==
               {build_argument_error_msg(2, "invalid value for this system flag"),
                max_heap_size(5_157_867)}
    end

    @tag timeout: 120_000
    test "changes the heap defaults of the processes spawned after it" do
      cases = [
        {:fullsweep_after, 65_535, 10},
        {:max_heap_size, max_heap_size(0), max_heap_size(5_000_000)},
        {:min_bin_vheap_size, 46_422, 75_113},
        {:min_heap_size, 233, 376}
      ]

      result =
        eval_on_peer(
          quote do
            parent = self()

            # Spawns a process that sets the flag to its default once it's told to, and sends the old
            # value it had.
            spawn_reader = fn flag, default ->
              spawn(fn ->
                receive do
                  :go -> send(parent, {self(), :erlang.process_flag(flag, default)})
                end
              end)
            end

            for {flag, default, value} <- unquote(Macro.escape(cases)) do
              older = spawn_reader.(flag, default)
              :erlang.system_flag(flag, value)
              newer = spawn_reader.(flag, default)

              for pid <- [older, newer] do
                send(pid, :go)

                receive do
                  {^pid, old_value} -> old_value
                end
              end
            end
          end
        )

      assert result == for({_flag, default, value} <- cases, do: [default, value])
    end

    # The BEAM's number depends on the machine, while the client has one.
    test "returns the previous dirty_cpu_schedulers_online" do
      count = :erlang.system_info(:dirty_cpu_schedulers_online)

      assert :erlang.system_flag(:dirty_cpu_schedulers_online, count) == count
    end

    @tag timeout: 120_000
    test "returns the previous plain values and sets the given ones" do
      cases = [
        {:microstate_accounting, true, false},
        {:microstate_accounting, true, true},
        {:microstate_accounting, :reset, true},
        {:microstate_accounting, false, true},
        {:microstate_accounting, :reset, false},
        {:microstate_accounting, false, false},
        {:outstanding_system_requests_limit, 134_217_727, 1},
        {:outstanding_system_requests_limit, 2, 134_217_727},
        {:trace_control_word, 4_294_967_295, 0},
        {:trace_control_word, 0, 4_294_967_295}
      ]

      # The BEAM's default limit depends on the machine, so it's changed first.
      assert [default_limit | old_values] =
               set_flags_on_peer([{:outstanding_system_requests_limit, 1} | cases])

      assert is_integer(default_limit)
      assert old_values == Enum.map(cases, &elem(&1, 2))
    end

    @tag timeout: 120_000
    test "changes the system info of the plain values" do
      result =
        eval_on_peer(
          quote do
            for {flag, value} <- [outstanding_system_requests_limit: 5, trace_control_word: 7] do
              :erlang.system_flag(flag, value)
              :erlang.system_info(flag)
            end
          end
        )

      assert result == [5, 7]
    end

    @tag timeout: 120_000
    test "gives fixed answers for the flags that keep nothing" do
      cases = [
        {:debug_flags, :abc, true},
        {:reset_seq_trace, :abc, true},
        {:scheduler_bind_type, :unbound, :unbound},
        {:scheduling_statistics, :enable, true},
        {:scheduling_statistics, :disable, true},
        {:scheduling_statistics, :clear, true},
        {:time_offset, :finalize, :volatile}
      ]

      # A BEAM that can bind schedulers takes a scheduler_bind_type only when it has a CPU topology,
      # which some Linux machines hide. The old topology isn't checked, since it depends on the machine.
      topology = [{:cpu, -1, 0, -1, 0, 0, 0}]

      assert [_detected | old_values] =
               set_flags_on_peer([{:internal_cpu_topology, topology} | cases])

      assert old_values == Enum.map(cases, &elem(&1, 2))
    end

    test "returns that an unknown erts_alloc setting isn't supported" do
      for {allocator, value} <- [
            binary_alloc: 1,
            driver_alloc: 1,
            eheap_alloc: 1,
            ets_alloc: 1,
            fix_alloc: 1,
            literal_alloc: 1,
            ll_alloc: 1,
            sl_alloc: 1,
            std_alloc: 1,
            sys_alloc: -1,
            temp_alloc: 2 ** 70,
            test_alloc: 1
          ] do
        assert :erlang.system_flag(:erts_alloc, {allocator, :abc, value}) == :notsup
      end
    end

    test "raises ArgumentError on an invalid plain value" do
      limit = :erlang.system_info(:outstanding_system_requests_limit)

      for {flag, value} <- [
            {:dirty_cpu_schedulers_online, 0},
            {:dirty_cpu_schedulers_online, :a},
            {:dirty_cpu_schedulers_online, 1.0},
            {:erts_alloc, :a},
            {:erts_alloc, {:sys_alloc, :a}},
            {:erts_alloc, {:sys_alloc, :a, :b}},
            {:erts_alloc, {:sys_alloc, 1, 1}},
            {:erts_alloc, {1, :a, 1}},
            {:erts_alloc, {:alloc_util, :a, 1}},
            {:erts_alloc, {:mseg_alloc, :a, 1}},
            {:microstate_accounting, :a},
            {:microstate_accounting, 1},
            {:outstanding_system_requests_limit, 0},
            {:outstanding_system_requests_limit, 134_217_728},
            {:outstanding_system_requests_limit, -1},
            {:outstanding_system_requests_limit, :a},
            {:outstanding_system_requests_limit, 1.0},
            {:scheduling_statistics, :a},
            {:scheduling_statistics, true},
            {:trace_control_word, -1},
            {:trace_control_word, 4_294_967_296},
            {:trace_control_word, :a},
            {:trace_control_word, 1.0}
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "invalid value for this system flag"),
                     {:erlang, :system_flag, [flag, value]}
      end

      assert :erlang.system_info(:outstanding_system_requests_limit) == limit
      assert :erlang.system_info(:trace_control_word) == 0
    end

    test "raises ArgumentError on a negative backtrace_depth" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid value for this system flag"),
                   {:erlang, :system_flag, [:backtrace_depth, -1]}
    end

    test "raises ArgumentError on a non-integer backtrace_depth" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid value for this system flag"),
                   {:erlang, :system_flag, [:backtrace_depth, :abc]}
    end

    test "raises ArgumentError on a float backtrace_depth" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid value for this system flag"),
                   {:erlang, :system_flag, [:backtrace_depth, 1.0]}
    end

    test "raises ArgumentError on a backtrace_depth that isn't a small integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid value for this system flag"),
                   {:erlang, :system_flag, [:backtrace_depth, Bitwise.bsl(1, 59)]}
    end

    test "raises ArgumentError on a schedulers_online of 0" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid value for this system flag"),
                   {:erlang, :system_flag, [:schedulers_online, 0]}
    end

    test "raises ArgumentError on a non-integer schedulers_online" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid value for this system flag"),
                   {:erlang, :system_flag, [:schedulers_online, :abc]}
    end

    test "raises ArgumentError on an invalid heap default" do
      for {flag, value} <- [
            {:fullsweep_after, :a},
            {:fullsweep_after, 1.0},
            {:fullsweep_after, -1},
            {:fullsweep_after, 2 ** 59},
            {:max_heap_size, :a},
            {:max_heap_size, -1},
            {:max_heap_size, 2 ** 59},
            {:max_heap_size, 232},
            {:max_heap_size, %{}},
            {:max_heap_size, %{size: 0, kill: 1}},
            {:min_bin_vheap_size, :a},
            {:min_bin_vheap_size, -1},
            {:min_bin_vheap_size, 2 ** 59},
            {:min_heap_size, :a},
            {:min_heap_size, -1},
            {:min_heap_size, 2 ** 59}
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "invalid value for this system flag"),
                     {:erlang, :system_flag, [flag, value]}
      end
    end

    test "raises ArgumentError on an unknown flag" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid system flag"),
                   {:erlang, :system_flag, [:abc, 1]}
    end

    test "raises ArgumentError on a non-atom flag" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid system flag"),
                   {:erlang, :system_flag, [123, 1]}
    end

    test "raises ArgumentError on time_offset with a value other than finalize" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid system flag"),
                   {:erlang, :system_flag, [:time_offset, :abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.system_flag(arg, 1)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :system_flag, [:abc, 1],
                [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
    end
  end

  describe "system_flag/2, CPU topology" do
    # The first old value isn't checked, since the BEAM detects the topology on some platforms.
    @tag timeout: 120_000
    test "returns the previous internal_cpu_topology and sets the given one" do
      topology_1 = [{:cpu, -1, 0, -1, 0, 0, 0}]
      topology_2 = [{:cpu, -1, 0, -1, 0, 0, 65_535}]

      assert [_detected, ^topology_1, ^topology_2] =
               set_flags_on_peer([
                 {:internal_cpu_topology, topology_1},
                 {:internal_cpu_topology, topology_2},
                 {:internal_cpu_topology, :undefined}
               ])
    end

    @tag timeout: 120_000
    test "keeps an internal_cpu_topology sorted" do
      cases = [
        # By processor, core and thread
        {[
           {:cpu, -1, 1, -1, 0, 0, 0},
           {:cpu, -1, 0, -1, 1, 0, 1},
           {:cpu, -1, 0, -1, 0, 1, 2},
           {:cpu, -1, 0, -1, 0, 0, 3}
         ], [3, 2, 1, 0]},
        # By processor before node
        {[{:cpu, 0, 1, -1, 0, 0, 0}, {:cpu, 1, 0, -1, 0, 0, 1}], [1, 0]},
        # By the node in the processor
        {[{:cpu, -1, 0, 1, 0, 0, 0}, {:cpu, -1, 0, 0, 0, 0, 1}], [1, 0]},
        # A processor in a node, and one with a node in it
        {[{:cpu, -1, 1, 1, 0, 0, 0}, {:cpu, 0, 0, -1, 0, 0, 1}], [1, 0]},
        {[{:cpu, 1, 0, 1, 0, 0, 0}], [0]},
        {[{:cpu, -1, 0, -1, 0, 0, -1}], [-1]}
      ]

      result =
        eval_on_peer(
          quote do
            for {topology, _expected} <- unquote(Macro.escape(cases)) do
              :erlang.system_flag(:internal_cpu_topology, topology)

              :internal_cpu_topology
              |> :erlang.system_flag(:undefined)
              |> Enum.map(&elem(&1, 6))
            end
          end
        )

      assert result == Enum.map(cases, &elem(&1, 1))
    end

    @tag timeout: 120_000
    test "raises ArgumentError on an invalid internal_cpu_topology" do
      cpu = {:cpu, -1, 0, -1, 0, 0, 0}
      kept = [{:cpu, -1, 0, -1, 0, 0, 9}]

      values = [
        :a,
        [],
        [1],
        [{:cpu, 1}],
        [{:a, -1, 0, -1, 0, 0, 0}],
        [cpu | :a],
        [{:cpu, -2, 0, -1, 0, 0, 0}],
        [{:cpu, -1, 0, -1, 0, 0, 65_536}],
        # The same logical id
        [cpu, {:cpu, -1, 0, -1, 1, 0, 0}],
        # The same place
        [cpu, {:cpu, -1, 0, -1, 0, 0, 1}],
        # A node only for some processors
        [cpu, {:cpu, 0, 1, -1, 0, 0, 1}],
        [cpu, {:cpu, -1, 1, 0, 0, 0, 1}],
        [{:cpu, 0, 0, -1, 0, 0, 0}, {:cpu, -1, 1, -1, 0, 0, 1}],
        # A processor in two nodes
        [{:cpu, 0, 0, -1, 0, 0, 0}, {:cpu, 1, 0, -1, 0, 0, 1}],
        # A processor in a node, with a node in it
        [{:cpu, 0, 0, -1, 0, 0, 0}, {:cpu, 1, 1, 1, 0, 0, 1}]
      ]

      result =
        eval_on_peer(
          quote do
            :erlang.system_flag(:internal_cpu_topology, unquote(Macro.escape(kept)))

            messages =
              for value <- unquote(Macro.escape(values)) do
                try do
                  :erlang.system_flag(:internal_cpu_topology, value)
                rescue
                  error in ArgumentError -> error.message
                end
              end

            {messages, :erlang.system_flag(:internal_cpu_topology, :undefined)}
          end
        )

      message = build_argument_error_msg(2, "invalid value for this system flag")

      assert result == {List.duplicate(message, length(values)), kept}
    end
  end

  describe "system_flag/2, flags tied to processes" do
    @tag timeout: 120_000
    test "counts the multi_scheduling blocks of a process" do
      cases = [
        {:multi_scheduling, :unblock, :enabled},
        {:multi_scheduling, :unblock_normal, :enabled},
        {:multi_scheduling, :block, :blocked},
        {:multi_scheduling, :block, :blocked},
        {:multi_scheduling, :unblock, :blocked},
        {:multi_scheduling, :block_normal, :blocked},
        {:multi_scheduling, :unblock, :blocked_normal},
        {:multi_scheduling, :unblock_normal, :enabled},
        {:multi_scheduling, :unblock_normal, :enabled}
      ]

      result =
        eval_on_peer(
          quote do
            for {flag, value, _state} <- unquote(Macro.escape(cases)) do
              {:erlang.system_flag(flag, value), :erlang.system_info(flag)}
            end
          end
        )

      assert result == for({_flag, _value, state} <- cases, do: {state, state})
    end

    @tag timeout: 120_000
    test "keeps the multi_scheduling blocks of each process until it ends" do
      result =
        eval_on_flag_setters_peer(
          quote do
            {pid_1, result_1} = spawn_setter.(:multi_scheduling, :block)
            {pid_2, result_2} = spawn_setter.(:multi_scheduling, :block_normal)

            # This process has no block of its own to take off.
            result_3 = :erlang.system_flag(:multi_scheduling, :unblock)

            end_process.(pid_1)
            state_1 = :erlang.system_info(:multi_scheduling)

            end_process.(pid_2)
            state_2 = :erlang.system_info(:multi_scheduling)

            {result_1, result_2, result_3, state_1, state_2}
          end
        )

      assert result == {:blocked, :blocked, :blocked, :blocked_normal, :enabled}
    end

    @tag timeout: 120_000
    test "counts the scheduler_wall_time calls of a process" do
      cases = [
        {:scheduler_wall_time, false, false},
        {:scheduler_wall_time, true, false},
        {:scheduler_wall_time, true, true},
        {:scheduler_wall_time, false, true},
        {:scheduler_wall_time, false, true},
        {:scheduler_wall_time, false, false}
      ]

      assert set_flags_on_peer(cases) == Enum.map(cases, &elem(&1, 2))
    end

    @tag timeout: 120_000
    test "keeps scheduler_wall_time on until each process that has it on ends" do
      result =
        eval_on_flag_setters_peer(
          quote do
            {pid, result} = spawn_setter.(:scheduler_wall_time, true)

            # The first call has none of its own to take off.
            results =
              for value <- [false, true, false] do
                :erlang.system_flag(:scheduler_wall_time, value)
              end

            end_process.(pid)

            # The process that counts can get its message about the end later than this one, so this waits
            # until the ended process is off its list, for up to 10 seconds.
            released? =
              Enum.any?(1..1_000, fn _attempt ->
                gone? = not is_map_key(:sys.get_state(:kernel_refc).scheduler_wall_time, pid)
                gone? || Process.sleep(10)

                gone?
              end)

            {result, results, released?, :erlang.system_flag(:scheduler_wall_time, false)}
          end
        )

      assert result == {false, [true, true, true], true, false}
    end

    @tag timeout: 120_000
    test "returns the previous sequential_tracer and sets the given one" do
      result =
        eval_on_flag_setters_peer(
          quote do
            {pid, _result} = spawn_setter.(:scheduler_wall_time, false)

            for {value, expected} <- [
                  {pid, false},
                  {self(), pid},
                  {false, self()},
                  {false, false}
                ] do
              old_value = :erlang.system_flag(:sequential_tracer, value)

              {old_value == expected,
               :erlang.system_info(:sequential_tracer) == {:sequential_tracer, value}}
            end
          end
        )

      assert result == List.duplicate({true, true}, 4)
    end

    @tag timeout: 120_000
    test "has no sequential_tracer once it has ended" do
      result =
        eval_on_flag_setters_peer(
          quote do
            {pid, _result} = spawn_setter.(:scheduler_wall_time, false)
            :erlang.system_flag(:sequential_tracer, pid)
            end_process.(pid)

            {:erlang.system_info(:sequential_tracer),
             :erlang.system_flag(:sequential_tracer, false)}
          end
        )

      assert result == {{:sequential_tracer, false}, false}
    end

    @tag timeout: 120_000
    test "returns a previous sequential_tracer that has ended when its item wasn't read since" do
      result =
        eval_on_flag_setters_peer(
          quote do
            {pid, _result} = spawn_setter.(:scheduler_wall_time, false)
            :erlang.system_flag(:sequential_tracer, pid)
            end_process.(pid)

            {:erlang.system_flag(:sequential_tracer, false) == pid,
             :erlang.system_flag(:sequential_tracer, false)}
          end
        )

      assert result == {true, false}
    end

    @tag timeout: 120_000
    test "takes a sequential_tracer given with its tracer module" do
      result =
        eval_on_flag_setters_peer(
          quote do
            {pid, _result} = spawn_setter.(:scheduler_wall_time, false)

            {:erlang.system_flag(:sequential_tracer, {:erl_tracer, pid}),
             :erlang.system_info(:sequential_tracer) == {:sequential_tracer, pid},
             :erlang.system_flag(:sequential_tracer, false) == pid}
          end
        )

      assert result == {false, true, true}
    end

    # The kernel application sets it to a process at the start of the node, so it's put to logger first.
    @tag timeout: 120_000
    test "returns the previous system_logger and sets the given one" do
      result =
        eval_on_flag_setters_peer(
          quote do
            {pid, _result} = spawn_setter.(:scheduler_wall_time, false)
            :erlang.system_flag(:system_logger, :logger)

            for {value, expected} <- [
                  {pid, :logger},
                  {:undefined, pid},
                  {:logger, :undefined},
                  {:logger, :logger}
                ] do
              old_value = :erlang.system_flag(:system_logger, value)

              {old_value == expected, :erlang.system_info(:system_logger) == value}
            end
          end
        )

      assert result == List.duplicate({true, true}, 4)
    end

    @tag timeout: 120_000
    test "takes a process that has ended as the system_logger" do
      result =
        eval_on_flag_setters_peer(
          quote do
            {pid, _result} = spawn_setter.(:scheduler_wall_time, false)
            end_process.(pid)
            :erlang.system_flag(:system_logger, :logger)

            {:erlang.system_flag(:system_logger, pid), :erlang.system_info(:system_logger) == pid}
          end
        )

      assert result == {:logger, true}
    end

    test "raises ArgumentError on an invalid value" do
      ended_pid = spawn(fn -> :ok end)
      ref = Process.monitor(ended_pid)
      assert_receive {:DOWN, ^ref, :process, ^ended_pid, _reason}

      external_pid = remote_pid()

      for {flag, value} <- [
            {:multi_scheduling, :a},
            {:multi_scheduling, 1},
            {:multi_scheduling, true},
            {:sequential_tracer, []},
            {:sequential_tracer, true},
            {:sequential_tracer, :a},
            {:sequential_tracer, 1},
            {:sequential_tracer, ended_pid},
            {:sequential_tracer, external_pid},
            {:sequential_tracer, {:erl_tracer, ended_pid}},
            {:sequential_tracer, {:erl_tracer, false}},
            {:sequential_tracer, {:erl_tracer, self(), 1}},
            {:sequential_tracer, {:a, self()}},
            {:system_logger, false},
            {:system_logger, :a},
            {:system_logger, 1},
            {:system_logger, []},
            {:system_logger, external_pid},
            {:scheduler_wall_time, :a},
            {:scheduler_wall_time, 1}
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "invalid value for this system flag"),
                     {:erlang, :system_flag, [flag, value]}
      end
    end
  end

  describe "system_info/1" do
    test "returns the names of the allocators" do
      assert :erlang.system_info(:alloc_util_allocators) == [
               :temp_alloc,
               :sl_alloc,
               :std_alloc,
               :ll_alloc,
               :eheap_alloc,
               :ets_alloc,
               :fix_alloc,
               :literal_alloc,
               :binary_alloc,
               :driver_alloc
             ]
    end

    # The client can't measure any area.
    test "returns the allocated areas" do
      areas = :erlang.system_info(:allocated_areas)

      assert is_list(areas)
      assert Enum.all?(areas, &(is_atom(elem(&1, 0)) and is_integer(elem(&1, 1))))
    end

    # The library, the allocators that are on and their settings depend on the BEAM and the OS, while the
    # client has only sys_alloc.
    test "returns the allocator settings" do
      assert {library, version, features, settings} = :erlang.system_info(:allocator)

      assert library in [:glibc, :undefined]
      assert is_list(version)
      assert :sys_alloc in features
      assert [{:sys_alloc, [{:e, true}, {:m, :libc} | _options]} | _settings] = settings
      assert settings[:test_alloc] == [e: false]
      assert settings[:lock_physical_memory] == :no
    end

    # Only these allocators are the same on the client and on a BEAM with the default settings.
    test "returns the info and the sizes of an allocator" do
      assert [{:instance, 0, [options: [{:e, true}, {:m, :libc} | _options]]}] =
               :erlang.system_info({:allocator, :sys_alloc})

      assert :erlang.system_info({:allocator_sizes, :sys_alloc}) == [{:instance, 0, []}]

      assert :erlang.system_info({:allocator, :test_alloc}) == false
      assert :erlang.system_info({:allocator_sizes, :test_alloc}) == false
    end

    test "returns the info and the sizes of a list of allocators, in its order" do
      assert [test_alloc: false, sys_alloc: [{:instance, 0, [options: _options]}]] =
               :erlang.system_info({:allocator, [:test_alloc, :sys_alloc]})

      assert :erlang.system_info({:allocator_sizes, [:test_alloc, :sys_alloc]}) ==
               [test_alloc: false, sys_alloc: [{:instance, 0, []}]]
    end

    # Each scheduler of the BEAM sends a message, and only one of them has the entries of these allocators.
    test "sends the info and the sizes of allocators to the caller" do
      for kind <- [:allocator, :allocator_sizes, :memory_internal] do
        ref = make_ref()

        assert :erlang.system_info({kind, ref, [:test_alloc, :sys_alloc]}) == true

        entries =
          Enum.flat_map(2..:erts_internal.no_aux_work_threads(), fn _index ->
            assert_receive {^ref, thread_id, entries} when is_integer(thread_id)
            entries
          end)

        if kind == :allocator do
          assert [{:test_alloc, false}, {:sys_alloc, 0, [options: _options]}] = entries
        else
          assert entries == [{:test_alloc, false}, {:sys_alloc, 0, []}]
        end
      end
    end

    # The other tests make atoms too, which never go away.
    test "returns the atom count, which goes up with a new atom" do
      count = :erlang.system_info(:atom_count)

      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      _atom = String.to_atom("system_info_test_#{System.unique_integer([:positive])}")

      assert :erlang.system_info(:atom_count) > count
    end

    test "returns the build type" do
      assert :erlang.system_info(:build_type) == :opt
    end

    test "returns that the build isn't a debug one" do
      assert :erlang.system_info(:debug_compiled) == false
    end

    test "returns the context reductions" do
      assert :erlang.system_info(:context_reductions) == 4000
    end

    # The BEAM detects the topology on some platforms, while the client can't.
    test "returns the CPU topology" do
      for item <- [:cpu_topology, {:cpu_topology, :detected}, {:cpu_topology, :used}] do
        result = :erlang.system_info(item)

        assert result == :undefined or match?([{_tag, _value} | _rest], result)
      end

      assert :erlang.system_info({:cpu_topology, :defined}) == :undefined
    end

    # The BEAM gives 0 while it has no distribution, and the client a creation of its page load.
    test "returns the creation" do
      result = :erlang.system_info(:creation)

      assert is_integer(result)
      assert result >= 0
    end

    # The BEAM's number depends on the machine, while the client has one.
    test "returns the number of online dirty CPU schedulers" do
      result = :erlang.system_info(:dirty_cpu_schedulers_online)

      assert is_integer(result)
      assert result >= 1
    end

    test "returns the emulator type" do
      assert :erlang.system_info(:emu_type) == :opt
    end

    test "returns the endian" do
      assert :erlang.system_info(:endian) == :little
    end

    test "returns the end time" do
      # The BEAM's clock starts below 0 and the client's at 0, so the ends differ too.
      result = :erlang.system_info(:end_time)

      assert is_integer(result)
      assert result > :erlang.monotonic_time()
    end

    test "returns that ETS tables aren't always compressed" do
      assert :erlang.system_info(:ets_always_compress) == false
    end

    # Many tables, since the other tests make and delete some at the same time. The count can go down
    # a bit after the delete, when the process has moved to another scheduler since it made the tables.
    test "returns the ETS table count, which goes up with a new table and down with a deleted one" do
      count_1 = :erlang.system_info(:ets_count)

      tables = for _index <- 1..1_000, do: :ets.new(:my_table, [])
      count_2 = :erlang.system_info(:ets_count)

      assert count_2 > count_1 + 500

      Enum.each(tables, &:ets.delete/1)

      wait_until(fn -> :erlang.system_info(:ets_count) < count_2 - 500 end)
    end

    @tag server_only: "the client has no thread library"
    test "returns the details of the thread library" do
      assert [_detail | _rest] = :erlang.system_info(:ethread_info)
    end

    test "returns the default fullsweep_after" do
      assert :erlang.system_info(:fullsweep_after) == {:fullsweep_after, 65_535}
    end

    @tag timeout: 120_000
    test "returns the garbage collection defaults" do
      result =
        eval_on_peer(
          quote do
            before = :erlang.system_info(:garbage_collection)
            :erlang.system_flag(:max_heap_size, 5_000_000)
            :erlang.system_flag(:min_heap_size, 1_000)

            {before, :erlang.system_info(:garbage_collection)}
          end
        )

      assert result ==
               {[
                  max_heap_size: 0,
                  min_bin_vheap_size: 46_422,
                  min_heap_size: 233,
                  fullsweep_after: 65_535
                ],
                [
                  max_heap_size: 5_000_000,
                  min_bin_vheap_size: 46_422,
                  min_heap_size: 1_598,
                  fullsweep_after: 65_535
                ]}
    end

    test "returns the heap sizes" do
      sizes = :erlang.system_info(:heap_sizes)

      assert length(sizes) == 137
      assert Enum.at(sizes, 0) == 12
      assert Enum.at(sizes, 22) == 833_026
      assert Enum.at(sizes, 23) == 999_631
      assert Enum.at(sizes, 136) == 885_767_171_276_247
    end

    test "returns the heap type" do
      assert :erlang.system_info(:heap_type) == :private
    end

    test "returns the number of logical processors" do
      for item <- [
            :logical_processors,
            :logical_processors_available,
            :logical_processors_online
          ] do
        result = :erlang.system_info(item)

        assert result == :unknown or (is_integer(result) and result >= 1)
      end
    end

    test "returns the default max_heap_size" do
      assert :erlang.system_info(:max_heap_size) == max_heap_size(0)
    end

    test "returns the max integer" do
      # 2^4194240 is past the limit itself, so the expected value is built from its half
      half = Bitwise.bsl(1, 4_194_239)
      expected = half - 1 + half

      # Compared outside of the assertion, which would print the whole integer on a failure
      equal? = :erlang.system_info(:max_integer) == expected

      assert equal?
    end

    test "returns the default message_queue_data" do
      assert :erlang.system_info(:message_queue_data) == :on_heap
    end

    test "returns the default min_bin_vheap_size" do
      assert :erlang.system_info(:min_bin_vheap_size) == {:min_bin_vheap_size, 46_422}
    end

    test "returns the default min_heap_size" do
      assert :erlang.system_info(:min_heap_size) == {:min_heap_size, 233}
    end

    # The client port hardcodes the newest emulated OTP release, so this test
    # fails when the server runtime gets ahead of it - bump the release in the
    # :erlang.system_info/1 port together with this assertion.
    test "returns the OTP release" do
      result = :erlang.system_info(:otp_release)

      assert is_list(result)
      assert Enum.all?(result, &(&1 in ?0..?9))
      assert List.to_integer(result) <= 29
    end

    test "returns that multi-scheduling is enabled" do
      assert :erlang.system_info(:multi_scheduling) == :enabled
    end

    # A BEAM with more schedulers lists the processes that block, while one with one scheduler, like the
    # client, never does.
    test "returns the multi-scheduling blockers" do
      assert :erlang.system_info(:multi_scheduling_blockers) == []
      assert :erlang.system_info(:normal_multi_scheduling_blockers) == []
    end

    # The BEAM's number depends on the machine, while the client has the one of a BEAM with one scheduler.
    test "returns the default outstanding_system_requests_limit" do
      result = :erlang.system_info(:outstanding_system_requests_limit)

      assert is_integer(result)
      assert result >= 2
    end

    # The functions, the resolutions and the clock_id, which the client doesn't have, depend on the OS.
    test "returns the source of the OS monotonic time" do
      result = :erlang.system_info(:os_monotonic_time_source)

      assert Keyword.keys(result) -- [:clock_id] ==
               [:function, :resolution, :used_resolution, :extended, :parallel, :time]

      assert is_atom(result[:function])
      assert is_integer(result[:resolution])
      assert is_integer(result[:used_resolution])
      assert result[:extended] in [:no, :yes]
      assert result[:parallel] in [:no, :yes]
      assert is_integer(result[:time])
    end

    test "returns the source of the OS system time" do
      result = :erlang.system_info(:os_system_time_source)

      assert Keyword.keys(result) -- [:clock_id] == [:function, :resolution, :parallel, :time]

      assert is_atom(result[:function])
      assert is_integer(result[:resolution])
      assert result[:parallel] == :yes
      assert abs(:os.system_time() - result[:time]) < 60_000_000_000
    end

    # The BEAM has some ports of its own, while the client has none.
    test "returns the port count" do
      result = :erlang.system_info(:port_count)

      assert is_integer(result)
      assert result >= 0
    end

    # Many processes, since the other tests start and end some at the same time.
    test "returns the process count, which goes up with a new process and down with an ended one" do
      count_1 = :erlang.system_info(:process_count)

      processes = for _index <- 1..1_000, do: spawn_monitor(fn -> Process.sleep(:infinity) end)
      count_2 = :erlang.system_info(:process_count)

      for {pid, _ref} <- processes, do: Process.exit(pid, :kill)

      for {_pid, ref} <- processes,
          do: assert_receive({:DOWN, ^ref, :process, _pid, :killed}, 5_000)

      count_3 = :erlang.system_info(:process_count)

      assert count_2 > count_1 + 500
      assert count_3 < count_2 - 500
    end

    test "returns that schedulers aren't bound to CPUs" do
      assert :erlang.system_info(:scheduler_bind_type) == :unbound

      # One element per scheduler
      bindings = :erlang.system_info(:scheduler_bindings)

      assert bindings == Tuple.duplicate(:unbound, tuple_size(bindings))
    end

    # The BEAM's number depends on the machine, while the client has one.
    test "returns the number of schedulers" do
      result = :erlang.system_info(:schedulers)

      assert is_integer(result)
      assert result >= 1
    end

    # The BEAM's number depends on the machine, while the client has one.
    test "returns the number of online schedulers" do
      result = :erlang.system_info(:schedulers_online)

      assert is_integer(result)
      assert result >= 1
    end

    test "returns no sequential tracer when none was set" do
      assert :erlang.system_info(:sequential_tracer) == {:sequential_tracer, false}
    end

    test "returns that SMP is supported" do
      assert :erlang.system_info(:smp_support) == true
    end

    test "returns the start time" do
      # The BEAM's clock starts below 0 and the client's at 0.
      result = :erlang.system_info(:start_time)

      assert is_integer(result)
      assert result <= :erlang.monotonic_time()
    end

    # The kernel application sets it to a process at the start of the node, which the client doesn't have.
    test "returns the system logger" do
      result = :erlang.system_info(:system_logger)

      assert result == :logger or is_pid(result)
    end

    test "returns the time warp mode" do
      assert :erlang.system_info(:time_warp_mode) == :multi_time_warp
    end

    test "returns the default trace_control_word" do
      assert :erlang.system_info(:trace_control_word) == 0
    end

    test "returns the word size" do
      assert :erlang.system_info(:wordsize) == 8
    end

    test "returns the internal word size" do
      assert :erlang.system_info({:wordsize, :internal}) == 8
    end

    test "returns the external word size" do
      assert :erlang.system_info({:wordsize, :external}) == 8
    end

    # The JS test expects the client's own value for the items checked only by their shape here, which
    # depend on the machine, the OTP release or the build of the BEAM, or on features that only the BEAM has.
    # The one exact value here that differs there is delayed_node_table_gc, which is infinity on the client,
    # since it never drops a node entry.
    # The JS test also covers reader_groups_map, which no test here may ask for, since a BEAM with one scheduler
    # crashes on it.
    test "returns the constant items" do
      positive_integer? = &(is_integer(&1) and &1 >= 1)
      version? = &(List.to_string(&1) =~ ~r/^\d+(\.\d+)+$/)

      scheduler_state? = fn {total, online, active} ->
        Enum.all?([total, online, active], positive_integer?)
      end

      scheduling_statistics = [
        {:process_max, 0, 0},
        {:process_high, 0, 0},
        {:process_normal, 0, 0},
        {:process_low, 0, 0},
        {:port, 0, 0}
      ]

      items = [
        all_schedulers_state: fn states ->
          Enum.map(states, &elem(&1, 0)) == [:normal, :dirty_cpu, :dirty_io] and
            Enum.all?(states, &scheduler_state?.(Tuple.delete_at(&1, 0)))
        end,
        async_dist: false,
        atom_limit: 1_048_576,
        break_ignored: &is_boolean/1,
        c_compiler_used: &match?({name, _version} when is_atom(name), &1),
        check_io: &is_list/1,
        compat_rel: &(&1 in [28, 29]),
        constant_pool_support: true,
        cpu_quota: &(&1 == :unknown or positive_integer?.(&1)),
        decentralized_counter_groups_map: &is_list/1,
        delayed_node_table_gc: 60,
        dirty_cpu_schedulers: positive_integer?,
        dirty_io_schedulers: positive_integer?,
        dist_buf_busy_limit: 1_048_576,
        dist_ctrl: &is_list/1,
        driver_version: version?,
        dynamic_trace: :none,
        dynamic_trace_probes: false,
        eager_check_io: true,
        embedded_3pps: &match?(%{included: [_lib | _rest], excluded: _excluded}, &1),
        emu_flavor: &(&1 in [:emu, :jit]),
        ets_limit: 8192,
        ets_realloc_moves: false,
        halt_flush_timeout: :infinity,
        hipe_architecture: :undefined,
        io_thread: false,
        kernel_poll: &is_boolean/1,
        lock_checking: false,
        lock_counting: false,
        machine: ~c"BEAM",
        modified_timing_level: :undefined,
        nif_version: version?,
        port_limit: positive_integer?,
        port_parallelism: false,
        port_tasks: true,
        process_limit: 1_048_576,
        run_queues: positive_integer?,
        scheduler_id: positive_integer?,
        schedulers_active: positive_integer?,
        schedulers_state: scheduler_state?,
        schedulers_total: positive_integer?,
        scheduling_statistics: scheduling_statistics,
        system_architecture: &match?([_char | _rest], &1),
        system_version: &match?(~c"Erlang/OTP " ++ _rest, &1),
        taints: &is_list/1,
        thread_pool_size: 1,
        threads: true,
        time_correction: &is_boolean/1,
        time_offset: :volatile,
        tolerant_timeofday: :disabled,
        total_scheduling_statistics: scheduling_statistics,
        update_cpu_info: &(&1 in [:changed, :unchanged]),
        version: version?
      ]

      for {item, expected} <- items do
        result = :erlang.system_info(item)
        valid? = if is_function(expected), do: expected.(result), else: result == expected

        assert valid?, "unexpected #{item}: #{inspect(result)}"
      end
    end

    test "returns that there's no memory checker" do
      assert :erlang.system_info({:memory_checker, :test_leak}) == :ok

      for item <- [
            {:memory_checker},
            {:memory_checker, :running},
            {:memory_checker, :check_leaks},
            {:memory_checker, :print},
            {:memory_checker, :log},
            {:memory_checker, :print, ~c"a"},
            {:memory_checker, :log, ~c"a"}
          ] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid system info item"),
                     {:erlang, :system_info, [item]}
      end
    end

    # The error is about the item with a new reference that the BEAM asks itself for, so only the message is
    # compared.
    test "raises ArgumentError on invalid allocators" do
      message = build_argument_error_msg(1, "invalid system info item")

      for kind <- [:allocator, :allocator_sizes],
          asked <- [
            :abc,
            [],
            [:sys_alloc, :abc],
            [:sys_alloc, 1],
            [:sys_alloc, :sys_alloc],
            [:sys_alloc | :test_alloc]
          ] do
        assert_error ArgumentError, message, fn -> :erlang.system_info({kind, asked}) end
      end
    end

    test "raises FunctionClauseError when the allocators are neither an atom nor a list" do
      for kind <- [:allocator, :allocator_sizes] do
        assert_error FunctionClauseError,
                     build_function_clause_error_msg(":erlang.get_alloc_info/2", [kind, 1]),
                     fn -> :erlang.system_info({kind, 1}) end
      end
    end

    test "raises ArgumentError on an invalid request for a message about allocators" do
      message = build_argument_error_msg(1, "invalid system info item")
      ref = make_ref()

      items =
        for kind <- [:allocator, :allocator_sizes, :memory_internal],
            args <- [
              [],
              [ref, :sys_alloc],
              [ref, []],
              [ref, [:abc]],
              [ref, [:sys_alloc, :sys_alloc]],
              [ref, [:sys_alloc | :test_alloc]],
              [:abc, [:sys_alloc]],
              [remote_ref(), [:sys_alloc]],
              [ref, [:sys_alloc], :abc]
            ],
            do: List.to_tuple([kind | args])

      for item <- [{:memory_internal, [:sys_alloc]} | items] do
        assert_error ArgumentError, message, {:erlang, :system_info, [item]}
      end

      refute_received {^ref, _thread_id, _entries}
    end

    test "raises ArgumentError on non-atom item" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid system info item"),
                   {:erlang, :system_info, [123]}
    end

    test "raises ArgumentError on an unknown item" do
      for item <- [:abc, {:abc, 1}] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid system info item"),
                     {:erlang, :system_info, [item]}
      end
    end

    test "raises ArgumentError on an invalid cpu_topology tuple" do
      for item <- [{:cpu_topology}, {:cpu_topology, :a}, {:cpu_topology, :used, :a}] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "invalid system info item"),
                     {:erlang, :system_info, [item]}
      end
    end

    test "raises ArgumentError on unknown word size kind" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid system info item"),
                   {:erlang, :system_info, [{:wordsize, :abc}]}
    end

    test "raises ArgumentError on wordsize tuple of another size" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid system info item"),
                   {:erlang, :system_info, [{:wordsize}]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.system_info(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :system_info, [1], @erts_info}
    end
  end

  describe "system_info/1, text reports" do
    # The client's node has another name, which needs no quotes.
    test "returns the distribution report" do
      assert :erlang.system_info(:dist) =~ ~r/\A=node:\S+\n=no_distribution\n/
    end

    # The BEAM has more tables.
    test "returns the sizes of the tables" do
      report = :erlang.system_info(:info)

      for {table, limit} <- [{"atom_tab", 1_048_576}, {"module_code", 65_536}] do
        assert report =~
                 ~r/=hash_table:#{table}\nsize: \d+\nused: \d+\nobjs: \d+\ndepth: \d+\n/

        assert report =~ ~r/=index_table:#{table}\nsize: \d+\nlimit: #{limit}\nentries: \d+\n/
      end

      assert report =~
               ~r/=hash_table:process_reg\nsize: \d+\nused: \d+\nobjs: \d+\ndepth: \d+\n/
    end

    # The client can't measure any code.
    test "returns the loaded modules" do
      report = :erlang.system_info(:loaded)

      assert report =~ ~r/\ACurrent code: \d+\nOld code: \d+\n/
      assert report =~ ~r/^erlang \d+$/m
      assert report =~ ~r/^'Elixir\.Enum' \d+$/m
    end

    test "marks the modules with old code" do
      load_module(:erlang_test_report)
      load_module(:erlang_test_report)

      assert :erlang.system_info(:loaded) =~ ~r/^erlang_test_report \d+ \(\d+ old\)$/m
    end

    @tag timeout: 120_000
    test "returns the call a process was spawned with" do
      entry =
        eval_on_process_report_peer(
          quote do
            :timer
            |> spawn_link(:sleep, [:infinity])
            |> process_entry.()
          end
        )

      assert "Spawned as: timer:sleep/1" in entry
    end

    # The BEAM gives more lines for each process.
    @tag timeout: 120_000
    test "returns the processes, with their states, names and messages" do
      {own_entry, pid_entry} =
        eval_on_process_report_peer(
          quote do
            pid =
              spawn_link(fn ->
                receive do
                  :stop -> :ok
                end
              end)

            Process.register(pid, :"system info report")
            send(pid, :unknown)

            Helpers.wait_until(fn ->
              Process.info(pid, :status) == {:status, :waiting}
            end)

            {process_entry.(self()), process_entry.(pid)}
          end
        )

      assert "State: Running" in own_entry
      assert "State: Waiting" in pid_entry
      assert "Name: 'system info report'" in pid_entry
      assert "Spawned as: erlang:apply/2" in pid_entry
      assert "Message queue length: 1" in pid_entry
      assert Enum.any?(pid_entry, &(&1 =~ ~r/^Reductions: \d+$/))
    end

    @tag timeout: 120_000
    test "returns the links and the monitors of the processes" do
      {own_entry, pid_entry, own_pid_text, pid_text, ref_texts, node} =
        eval_on_process_report_peer(
          quote do
            pid =
              spawn_link(fn ->
                receive do
                  :stop -> :ok
                end
              end)

            Process.register(pid, :"system info links")

            ref_1 = Process.monitor(pid)
            ref_2 = Process.monitor(:"system info links")
            ref_3 = :erlang.monitor(:time_offset, :clock_service)

            # A monitor gets to the other process as a signal, so it can take a moment.
            Helpers.wait_until(fn ->
              Process.info(pid, :monitored_by) == {:monitored_by, [self(), self()]}
            end)

            {
              process_entry.(self()),
              process_entry.(pid),
              :erlang.pid_to_list(self()),
              :erlang.pid_to_list(pid),
              Enum.map([ref_1, ref_2, ref_3], &:erlang.ref_to_list/1),
              node()
            }
          end
        )

      [ref_text_1, ref_text_2, ref_text_3] = ref_texts

      own_links = Enum.find(own_entry, &String.starts_with?(&1, "Link list: ["))
      assert own_links =~ ~r/[\[ ]#{Regex.escape("#{pid_text}")}[,\]]/
      assert own_links =~ "{to,#{pid_text},#{ref_text_1}}"
      assert own_links =~ "{to,{'system info links','#{node}'},#{ref_text_2}}"
      assert own_links =~ "{to,clock_service,#{ref_text_3}}"

      links = Enum.find(pid_entry, &String.starts_with?(&1, "Link list: ["))
      assert links =~ ~r/[\[ ]#{Regex.escape("#{own_pid_text}")}[,\]]/
      assert links =~ "{from,#{own_pid_text},#{ref_text_1}}"
      assert links =~ "{from,#{own_pid_text},#{ref_text_2}}"
    end

    @tag timeout: 120_000
    test "returns an empty link list for a process with only an alias" do
      {aliased_entry, unaliased_entry} =
        eval_on_process_report_peer(
          quote do
            parent = self()

            pid =
              spawn(fn ->
                alias_ref = :erlang.alias()
                send(parent, :aliased)

                receive do
                  :unalias -> :erlang.unalias(alias_ref)
                end

                send(parent, :unaliased)

                receive do
                  :stop -> :ok
                end
              end)

            receive do
              :aliased -> :ok
            end

            aliased_entry = process_entry.(pid)

            send(pid, :unalias)

            receive do
              :unaliased -> :ok
            end

            {aliased_entry, process_entry.(pid)}
          end
        )

      assert "Link list: []" in aliased_entry
      refute "Link list: []" in unaliased_entry
    end

    @tag timeout: 120_000
    test "returns an empty link list for a process with only the monitor_nodes flag" do
      entries =
        eval_on_process_report_peer(
          quote do
            parent = self()

            for flag <- [:monitor_nodes, {:monitor_nodes, %{nodedown_reason: true}}] do
              pid =
                spawn(fn ->
                  :erlang.process_flag(flag, true)
                  send(parent, :flag_on)

                  receive do
                    :turn_off -> :erlang.process_flag(flag, false)
                  end

                  send(parent, :flag_off)

                  receive do
                    :stop -> :ok
                  end
                end)

              receive do
                :flag_on -> :ok
              end

              flag_on_entry = process_entry.(pid)

              send(pid, :turn_off)

              receive do
                :flag_off -> :ok
              end

              {flag_on_entry, process_entry.(pid)}
            end
          end
        )

      assert length(entries) == 2

      for {flag_on_entry, flag_off_entry} <- entries do
        assert "Link list: []" in flag_on_entry
        refute "Link list: []" in flag_off_entry
      end
    end
  end

  # Simplified tests since JS port delegates to :os.system_time/0
  describe "system_time/0" do
    test "returns current system time in native time unit (nanoseconds)" do
      before = :os.system_time()
      result = :erlang.system_time()
      after_call = :os.system_time()

      assert is_integer(result)

      # Erlang's clock is a bit off the OS clock, and further after the OS clock is adjusted, so there's
      # 1 s of slack.
      assert result in (before - 1_000_000_000)..(after_call + 1_000_000_000)
    end
  end

  # Simplified tests since JS port delegates to :os.system_time/1
  describe "system_time/1" do
    test "returns current system time in the given time unit" do
      unit = :microsecond
      before = :os.system_time(unit)
      result = :erlang.system_time(unit)
      after_call = :os.system_time(unit)

      assert is_integer(result)

      # Erlang's clock is a bit off the OS clock, and further after the OS clock is adjusted, so there's
      # 1 s of slack.
      assert result in (before - 1_000_000)..(after_call + 1_000_000)
    end
  end

  describe "term_to_binary/1" do
    test "integer" do
      assert :erlang.term_to_binary(1) == <<131, 97, 1>>
      assert_term_to_binary_round_trip(1)
    end

    test "nested data" do
      term = {:a, [1.0, "abc" | 2], %{b: [1, 2]}}

      expected =
        <<131, 104, 3, 119, 1, "a", 108, 2::32, 70, 1.0::float, 109, 3::32, "abc", 97, 2, 116,
          1::32, 119, 1, "b", 107, 2::16, 1, 2>>

      assert :erlang.term_to_binary(term) == expected
      assert_term_to_binary_round_trip(term)
    end

    test "PID of another node" do
      term = build_pid(:a@host, 1, 2, 3)

      assert :erlang.term_to_binary(term) ==
               <<131, 88, 119, 6, "a@host", 1::32, 2::32, 3::32>>

      assert_term_to_binary_round_trip(term)
    end

    test "own PID" do
      assert_term_to_binary_round_trip(self())
    end

    test "port of another node, 64-bit id" do
      term = build_port(:a@host, 0xFFFFFFFFFFFFFFFE, 1)

      assert :erlang.term_to_binary(term) ==
               <<131, 120, 119, 6, "a@host", 0xFFFFFFFFFFFFFFFE::64, 1::32>>

      assert_term_to_binary_round_trip(term)
    end

    test "reference of another node" do
      binary = <<131, 90, 3::16, 119, 6, "a@host", 1::32, 1::32, 2::32, 3::32>>
      term = :erlang.binary_to_term(binary)

      assert :erlang.term_to_binary(term) == binary
      assert_term_to_binary_round_trip(term)
    end

    test "references that differ only by trailing zero ID words" do
      for binary <- [
            <<131, 90, 1::16, 119, 6, "a@host", 1::32, 5::32>>,
            <<131, 90, 2::16, 119, 6, "a@host", 1::32, 5::32, 0::32>>
          ] do
        ref = :erlang.binary_to_term(binary)

        assert :erlang.term_to_binary(ref) == binary
      end
    end

    test "own reference" do
      assert_term_to_binary_round_trip(make_ref())
    end

    test "Elixir function capture" do
      term = &Enum.map/2

      assert :erlang.term_to_binary(term) ==
               <<131, 113, 119, 11, "Elixir.Enum", 119, 3, "map", 97, 2>>

      assert_term_to_binary_round_trip(term)
    end

    test "Erlang function capture" do
      term = &:lists.map/2

      assert :erlang.term_to_binary(term) ==
               <<131, 113, 119, 5, "lists", 119, 3, "map", 97, 2>>

      assert_term_to_binary_round_trip(term)
    end

    test "local fun, laid out as fun_info/1 describes it" do
      x = wrap_term(5)
      fun = fn y -> x + y end
      info = :erlang.fun_info(fun)

      encode_nested = fn item ->
        <<131, rest::binary>> = :erlang.term_to_binary(info[item])
        rest
      end

      rest =
        <<1, info[:new_uniq]::binary, info[:new_index]::32, 1::32,
          encode_nested.(:module)::binary, encode_nested.(:index)::binary,
          encode_nested.(:uniq)::binary, encode_nested.(:pid)::binary, 97, 5>>

      assert :erlang.term_to_binary(fun) == <<131, 112, byte_size(rest) + 4::32, rest::binary>>
    end

    # OTP 28 has no native records.
    if String.to_integer(System.otp_release()) >= 29 do
      test "native record" do
        term = Hologram.NativeRecord.from_parts(:my_mod, :my_rec, true, y: 1, x: 2)

        expected =
          <<131, 67, 2::32, 1, 119, 6, "my_mod", 119, 6, "my_rec", 119, 1, "y", 119, 1, "x", 97,
            1, 97, 2>>

        assert :erlang.term_to_binary(term) == expected
        assert_term_to_binary_round_trip(term)
      end
    end
  end

  describe "term_to_binary/2" do
    test "no options" do
      assert :erlang.term_to_binary(1, []) == <<131, 97, 1>>
    end

    test "deterministic" do
      map = Map.new(1..40, &{&1, &1})
      pairs = for number <- 1..40, into: "", do: <<97, number, 97, number>>

      assert :erlang.term_to_binary(map, [:deterministic]) == <<131, 116, 40::32, pairs::binary>>
    end
  end

  # What the BEAM compresses to depends on the zlib it's linked to, so compressed bytes aren't
  # compared here.
  describe "term_to_binary/2, compressed" do
    test "gives a term that decodes back" do
      result = :erlang.term_to_binary(@compressible, [:compressed])

      assert <<131, 80, 71::32, _stream::binary>> = result
      assert :erlang.binary_to_term(result) == @compressible
    end

    test "gives a term that decodes back at each level" do
      for level <- 1..9 do
        result = :erlang.term_to_binary(@compressible, compressed: level)

        assert <<131, 80, 71::32, _stream::binary>> = result
        assert :erlang.binary_to_term(result) == @compressible
      end
    end

    test "level 0 doesn't compress" do
      assert :erlang.term_to_binary(@compressible, compressed: 0) ==
               :erlang.term_to_binary(@compressible)
    end

    test "keeps the uncompressed form when the compressed one would be larger" do
      assert :erlang.term_to_binary("abcdefghijklmn", [:compressed]) ==
               <<131, 109, 14::32, "abcdefghijklmn">>
    end

    test "keeps a term of a few bytes uncompressed" do
      assert :erlang.term_to_binary([], [:compressed]) == <<131, 106>>
    end
  end

  describe "term_to_binary/2, minor_version" do
    test "0" do
      assert :erlang.term_to_binary({:é, 1.5}, minor_version: 0) ==
               <<131, 104, 2, 100, 1::16, 233, 99, "1.50000000000000000000e+00", 0::40>>
    end

    test "1" do
      assert :erlang.term_to_binary({:é, 1.5}, minor_version: 1) ==
               <<131, 104, 2, 100, 1::16, 233, 70, 1.5::float>>
    end

    test "2" do
      assert :erlang.term_to_binary({:é, 1.5}, minor_version: 2) ==
               <<131, 104, 2, 119, 2, "é", 70, 1.5::float>>
    end
  end

  describe "term_to_binary/2, local" do
    test "gives the local form, which decodes back" do
      term = {self(), 1}
      result = :erlang.term_to_binary(term, [:local])

      assert <<131, 121, _rest::binary>> = result
      assert :erlang.binary_to_term(result) == term
    end

    # The node that runs the tests has no name, so its creation is 0 anyway. A named OTP 29.2 node,
    # whose creation isn't 0, writes 0 here too.
    test "leaves out the node of its own PID" do
      own_pid = pid("0.5.6")
      binary = :erlang.term_to_binary(own_pid, [:local])

      assert <<131, 121, _hash::32, 88, 106, 5::32, 6::32, 0::32>> = binary
    end

    test "together with compressed, decodes back" do
      term = [self(), @compressible]
      result = :erlang.term_to_binary(term, [:local, :compressed])

      assert <<131, 80, _rest::binary>> = result
      assert :erlang.binary_to_term(result) == term
    end
  end

  describe "term_to_binary/2, repeated options" do
    test "level 0 after compressed" do
      assert :erlang.term_to_binary(@compressible, [:compressed, {:compressed, 0}]) ==
               :erlang.term_to_binary(@compressible)
    end

    test "compressed after level 0" do
      result = :erlang.term_to_binary(@compressible, [{:compressed, 0}, :compressed])

      assert <<131, 80, 71::32, _stream::binary>> = result
      assert :erlang.binary_to_term(result) == @compressible
    end

    test "the last minor version wins" do
      assert :erlang.term_to_binary(:é, minor_version: 2, minor_version: 1) ==
               <<131, 100, 1::16, 233>>
    end
  end

  describe "term_to_binary/2, error handling" do
    for {title, opts} <- [
          {"unknown atom", [:bad]},
          {"unknown option in a tuple", [bad: 1]},
          {"an option that isn't an atom or a tuple", [1]},
          {"a tuple of another size", [{:compressed}]},
          {"a flag given as a tuple", [local: true]},
          {"compression level below 0", [compressed: -1]},
          {"compression level above 9", [compressed: 10]},
          {"compression level over 64 bits", [compressed: 18_446_744_073_709_551_617]},
          {"float compression level", [compressed: 1.0]},
          {"minor version below 0", [minor_version: -1]},
          {"minor version above 2", [minor_version: 3]},
          {"float minor version", [minor_version: 1.0]},
          {"bad option before a valid one", [{:compressed, 10}, :compressed]},
          {"deterministic with local", [:deterministic, :local]},
          {"local with deterministic", [:local, :deterministic]}
        ] do
      @opts opts

      test "raises ArgumentError on #{title}" do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "invalid option in list"),
                     {:erlang, :term_to_binary, [1, @opts]}
      end
    end

    test "raises ArgumentError if the options are not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a list"),
                   {:erlang, :term_to_binary, [1, :compressed]}
    end

    test "raises ArgumentError if the options are an improper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a proper list"),
                   {:erlang, :term_to_binary, [1, [:compressed | :local]]}
    end

    test "error frame carries args and error_info" do
      opts = wrap_term([:bad])

      top_frame =
        try do
          :erlang.term_to_binary(1, opts)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :term_to_binary, [1, [:bad]], @erts_info}
    end
  end

  # The BEAM may give several binaries, the client always gives one, so only the joined bytes of
  # larger terms are compared.
  describe "term_to_iovec/1" do
    test "small term" do
      assert :erlang.term_to_iovec(1) == [<<131, 97, 1>>]
    end

    test "joins to the bytes of term_to_binary/1 for a term with a large binary" do
      term = {1, String.duplicate("a", 200)}

      result =
        term
        |> :erlang.term_to_iovec()
        |> IO.iodata_to_binary()

      assert result == :erlang.term_to_binary(term)
    end
  end

  describe "term_to_iovec/2" do
    test "no options" do
      assert :erlang.term_to_iovec(1, []) == [<<131, 97, 1>>]
    end

    test "minor_version" do
      assert :erlang.term_to_iovec(:é, minor_version: 1) == [<<131, 100, 1::16, 233>>]
    end

    test "compressed" do
      term = String.duplicate("a", 200)

      result =
        term
        |> :erlang.term_to_iovec([:compressed])
        |> IO.iodata_to_binary()

      assert <<131, 80, _rest::binary>> = result
      assert result == :erlang.term_to_binary(term, [:compressed])
    end

    test "local" do
      term = {self(), 1}

      result =
        term
        |> :erlang.term_to_iovec([:local])
        |> IO.iodata_to_binary()

      assert result == :erlang.term_to_binary(term, [:local])
    end
  end

  describe "term_to_iovec/2, error handling" do
    for {title, opts} <- [
          {"unknown atom", [:bad]},
          {"deterministic with local", [:deterministic, :local]},
          {"minor version above 2", [minor_version: 3]},
          {"compression level above 9", [compressed: 10]},
          {"compression level below 0", [compressed: -1]},
          {"a tuple of another size", [{:minor_version, 1, 2}]}
        ] do
      @opts opts

      test "raises ArgumentError on #{title}" do
        assert_error ArgumentError,
                     build_argument_error_msg(2, "invalid option in list"),
                     {:erlang, :term_to_iovec, [1, @opts]}
      end
    end

    test "raises ArgumentError if the options are not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a list"),
                   {:erlang, :term_to_iovec, [1, :compressed]}
    end

    test "raises ArgumentError if the options are an improper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a proper list"),
                   {:erlang, :term_to_iovec, [1, [:compressed | :local]]}
    end

    test "error frame carries args and error_info" do
      opts = wrap_term([:bad])

      top_frame =
        try do
          :erlang.term_to_iovec(1, opts)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :term_to_iovec, [1, [:bad]], @erts_info}
    end
  end

  describe "throw/1" do
    test "throws the given value" do
      value = :my_value

      result =
        value
        |> :erlang.throw()
        |> catch_throw()

      assert result == value
    end
  end

  describe "time/0" do
    test "returns a 3-tuple" do
      assert {hour, minute, second} = :erlang.time()

      assert hour in 0..23
      assert minute in 0..59
      assert second in 0..59
    end

    test "matches localtime/0" do
      # Repeated when the second changes between the calls
      {localtime, time} =
        fn -> {:erlang.localtime(), :erlang.time(), :erlang.localtime()} end
        |> Stream.repeatedly()
        |> Enum.find_value(fn {before, time, after_call} ->
          before == after_call && {before, time}
        end)

      assert time == elem(localtime, 1)
    end
  end

  describe "time_offset/0" do
    test "returns an integer" do
      assert is_integer(:erlang.time_offset())
    end

    test "returns difference between system time and monotonic time" do
      # The system time is read first and last, so time lost between the calls only widens the range.
      system_time_before = :os.system_time()
      monotonic_time_before = :erlang.monotonic_time()
      offset = :erlang.time_offset()
      monotonic_time_after = :erlang.monotonic_time()
      system_time_after = :os.system_time()

      min = system_time_before - monotonic_time_before
      max = system_time_after - monotonic_time_after

      # Erlang's clock is a bit off the OS clock, and further after the OS clock is adjusted, so there's
      # 1 s of slack.
      assert offset in (min - 1_000_000_000)..(max + 1_000_000_000)
    end

    test "returns the same value each time it is called" do
      offsets = Enum.map(1..1_000, fn _index -> :erlang.time_offset() end)

      # The offset can change once in between, when the BEAM brings it back in line with the OS clock
      assert length(Enum.uniq(offsets)) <= 2
    end
  end

  describe "time_offset/1" do
    test "with valid atom unit" do
      assert is_integer(:erlang.time_offset(:second))
    end

    test "with valid integer unit" do
      assert is_integer(:erlang.time_offset(1000))
    end

    test "applies time unit conversion" do
      micro = :erlang.time_offset(:microsecond)
      nano = :erlang.time_offset(:nanosecond)

      # Use absolute values since time_offset can be negative
      abs_micro = abs(micro)
      abs_nano = abs(nano)

      # Allow small timing drift between calls
      assert abs_nano >= abs_micro * 999
      assert abs_nano <= abs_micro * 1001 + 1000
    end

    test "raises ArgumentError when argument is not atom or integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid time unit"),
                   {:erlang, :time_offset, [1.0]}
    end

    test "raises ArgumentError when atom argument is not a valid time unit" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid time unit"),
                   {:erlang, :time_offset, [:invalid]}
    end

    test "raises ArgumentError when integer argument is 0" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid time unit"),
                   {:erlang, :time_offset, [0]}
    end

    test "raises ArgumentError when integer argument is negative" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid time unit"),
                   {:erlang, :time_offset, [-1]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:bad)

      top_frame =
        try do
          :erlang.time_offset(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :time_offset, [:bad], @erts_info}
    end
  end

  describe "timestamp/0" do
    test "returns a 3-tuple of non-negative integers" do
      assert {mega_secs, secs, micro_secs} = :erlang.timestamp()

      assert is_integer(mega_secs) and mega_secs >= 0
      assert is_integer(secs) and secs in 0..999_999
      assert is_integer(micro_secs) and micro_secs in 0..999_999
    end

    test "matches the system time" do
      before = :os.system_time(:second)
      {mega_secs, secs, _micro_secs} = :erlang.timestamp()
      after_call = :os.system_time(:second)

      # Erlang's clock is a bit off the OS clock, so the second can change in one before the other.
      assert (mega_secs * 1_000_000 + secs) in (before - 1)..(after_call + 1)
    end
  end

  describe "tl/1" do
    test "proper list, 1 item" do
      assert :erlang.tl([1]) == []
    end

    test "proper list, 2 items" do
      assert :erlang.tl([1, 2]) == [2]
    end

    test "proper list, 3 items" do
      assert :erlang.tl([1, 2, 3]) == [2, 3]
    end

    test "improper list, 2 items" do
      assert :erlang.tl([1 | 2]) == 2
    end

    test "improper list, 3 items" do
      assert :erlang.tl([1, 2 | 3]) == [2 | 3]
    end

    test "raises ArgumentError if the argument is an empty list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a nonempty list"),
                   {:erlang, :tl, [[]]}
    end

    test "raises ArgumentError if the argument is not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a nonempty list"),
                   {:erlang, :tl, [123]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.tl(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :tl, [:abc], @erts_info}
    end
  end

  describe "trunc/1" do
    test "drops fractional part of positive float" do
      assert :erlang.trunc(1.23) == 1
    end

    test "drops fractional part of negative float" do
      assert :erlang.trunc(-1.23) == -1
    end

    test "drops fractional part of negative zero float" do
      assert :erlang.trunc(-0.0) == 0
    end

    test "drops fractional part of positive zero float" do
      assert :erlang.trunc(+0.0) == 0
    end

    test "drops fractional part of unsigned zero float" do
      assert :erlang.trunc(0.0) == 0
    end

    test "keeps positive integer unchanged" do
      assert :erlang.trunc(1) == 1
    end

    test "keeps negative integer unchanged" do
      assert :erlang.trunc(-1) == -1
    end

    test "keeps zero integer unchanged" do
      assert :erlang.trunc(0) == 0
    end

    test "demonstrates floating-point precision limits for large numbers" do
      assert :erlang.trunc(36_028_797_018_963_969.0) == 36_028_797_018_963_968
    end

    test "raises ArgumentError if the argument is not a number" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a number"),
                   {:erlang, :trunc, [:abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.trunc(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :trunc, [:abc], @erts_info}
    end
  end

  describe "tuple_size/1" do
    test "returns the number of elements in the tuple" do
      assert :erlang.tuple_size({1, 2, 3}) == 3
    end

    test "returns 0 for an empty tuple" do
      assert :erlang.tuple_size({}) == 0
    end

    test "raises ArgumentError if the argument is not a tuple" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a tuple"),
                   {:erlang, :tuple_size, [:abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.tuple_size(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :tuple_size, [:abc], @erts_info}
    end
  end

  describe "tuple_to_list/1" do
    test "returns a list corresponding to the given tuple" do
      assert :erlang.tuple_to_list({1, 2, 3}) == [1, 2, 3]
    end

    test "raises ArgumentError if the argument is not a tuple" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a tuple"),
                   {:erlang, :tuple_to_list, [:abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erlang.tuple_to_list(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erlang, :tuple_to_list, [:abc], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "unalias/1" do
    test "takes the alias away, so messages to it are dropped" do
      ref = :erlang.alias([])
      send(ref, 1)
      assert_receive 1

      assert :erlang.unalias(ref) === true

      send(ref, 2)
      refute_receive 2, 20
    end

    test "returns false for an alias that is gone" do
      ref = :erlang.alias([])
      :erlang.unalias(ref)

      reply_ref = :erlang.alias([:reply])
      send(reply_ref, 1)
      assert_receive 1

      assert :erlang.unalias(ref) === false
      assert :erlang.unalias(reply_ref) === false
    end

    test "returns false for an alias of another process, which stays" do
      parent = self()

      spawn_link(fn ->
        send(parent, {:alias, :erlang.alias([])})

        receive do
          message -> send(parent, {:got, message})
        end
      end)

      assert_receive {:alias, ref}

      assert :erlang.unalias(ref) === false

      send(ref, 1)
      assert_receive {:got, 1}
    end

    test "returns false for a reference of no alias, also of another node" do
      remote_ref =
        :erlang.binary_to_term(<<131, 90, 3::16, 119, 6, "a@host", 1::32, 3::32, 2::32, 1::32>>)

      assert :erlang.unalias(make_ref()) === false
      assert :erlang.unalias(remote_ref) === false
    end

    test "raises ArgumentError if the argument is not a reference" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a reference"),
                   {:erlang, :unalias, [:a]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:a)

      top_frame =
        try do
          :erlang.unalias(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :unalias, [:a], @erts_info}
    end
  end

  describe "unique_integer/0" do
    test "returns a unique integer each time it is called" do
      integer_1 = :erlang.unique_integer()
      assert is_integer(integer_1)

      integer_2 = :erlang.unique_integer()
      assert is_integer(integer_2)

      assert integer_1 != integer_2
    end
  end

  describe "unique_integer/1" do
    test "returns a unique integer each time it is called with empty modifier list" do
      integer_1 = :erlang.unique_integer([])
      assert is_integer(integer_1)

      integer_2 = :erlang.unique_integer([])
      assert is_integer(integer_2)

      assert integer_1 != integer_2
    end

    test "returns a unique integer with positive modifier" do
      integer_1 = :erlang.unique_integer([:positive])
      assert is_integer(integer_1)

      integer_2 = :erlang.unique_integer([:positive])
      assert is_integer(integer_2)

      assert integer_1 != integer_2
    end

    test "returns a unique integer with monotonic modifier" do
      integer_1 = :erlang.unique_integer([:monotonic])
      assert is_integer(integer_1)

      integer_2 = :erlang.unique_integer([:monotonic])
      assert is_integer(integer_2)

      assert integer_1 != integer_2
    end

    test "returns a unique integer with both positive and monotonic modifiers" do
      integer_1 = :erlang.unique_integer([:positive, :monotonic])
      assert is_integer(integer_1)

      integer_2 = :erlang.unique_integer([:positive, :monotonic])
      assert is_integer(integer_2)

      assert integer_1 != integer_2
    end

    test "raises ArgumentError if the argument is not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list"),
                   {:erlang, :unique_integer, [:abc]}
    end

    test "raises ArgumentError if the argument is not a proper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a proper list"),
                   {:erlang, :unique_integer, [[:positive | :abc]]}
    end

    test "raises ArgumentError if the modifier is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid modifier"),
                   {:erlang, :unique_integer, [[123]]}
    end

    test "raises ArgumentError if the modifier is not a valid modifier" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid modifier"),
                   {:erlang, :unique_integer, [[:invalid]]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:bad)

      top_frame =
        try do
          :erlang.unique_integer(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :unique_integer, [:bad], @erts_info}
    end
  end

  describe "universaltime/0" do
    test "returns a datetime tuple" do
      assert {{year, month, day}, {hour, minute, second}} = :erlang.universaltime()

      assert Enum.all?([year, month, day, hour, minute, second], &is_integer/1)
    end

    test "matches the system time" do
      before = :os.system_time(:second)
      result = :erlang.universaltime()
      after_call = :os.system_time(:second)

      # Erlang's clock is a bit off the OS clock, so the second can change in one before the other.
      assert :erlang.universaltime_to_posixtime(result) in (before - 1)..(after_call + 1)
    end
  end

  describe "universaltime_to_localtime/1" do
    test "raises ArgumentError if the year is below 1902" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid universal time"),
                   {:erlang, :universaltime_to_localtime, [{{1901, 12, 31}, {23, 59, 59}}]}
    end

    test "raises ArgumentError if the year is above 2147483646" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid universal time"),
                   {:erlang, :universaltime_to_localtime, [{{2_147_483_647, 1, 1}, {0, 0, 0}}]}
    end

    test "raises ArgumentError if the month is out of range" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid universal time"),
                   {:erlang, :universaltime_to_localtime, [{{2023, 13, 1}, {0, 0, 0}}]}
    end

    test "raises ArgumentError if the day doesn't exist" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid universal time"),
                   {:erlang, :universaltime_to_localtime, [{{2023, 2, 29}, {0, 0, 0}}]}
    end

    test "raises ArgumentError if the hour is 24" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid universal time"),
                   {:erlang, :universaltime_to_localtime, [{{2023, 1, 1}, {24, 0, 0}}]}
    end

    test "raises ArgumentError if the minute is 60" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid universal time"),
                   {:erlang, :universaltime_to_localtime, [{{2023, 1, 1}, {0, 60, 0}}]}
    end

    test "raises ArgumentError if the second is 60" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid universal time"),
                   {:erlang, :universaltime_to_localtime, [{{2023, 1, 1}, {0, 0, 60}}]}
    end

    test "raises ArgumentError if the argument is not a tuple" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid universal time"),
                   {:erlang, :universaltime_to_localtime, [:a]}
    end

    test "raises ArgumentError if the argument has the wrong shape" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid universal time"),
                   {:erlang, :universaltime_to_localtime, [{{2023, 1, 1}}]}
    end

    test "raises ArgumentError if the date has the wrong shape" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid universal time"),
                   {:erlang, :universaltime_to_localtime, [{{2023, 1}, {0, 0, 0}}]}
    end

    test "raises ArgumentError if the time has the wrong shape" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid universal time"),
                   {:erlang, :universaltime_to_localtime, [{{2023, 1, 1}, {0, 0}}]}
    end

    test "raises ArgumentError if an element is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid universal time"),
                   {:erlang, :universaltime_to_localtime, [{{2023, 1, 1}, {0, 0, 1.0}}]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:a)

      top_frame =
        try do
          :erlang.universaltime_to_localtime(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :universaltime_to_localtime, [:a], @erts_info}
    end
  end

  describe "universaltime_to_posixtime/1" do
    test "epoch" do
      assert :erlang.universaltime_to_posixtime({{1970, 1, 1}, {0, 0, 0}}) == 0
    end

    test "datetime after the epoch" do
      assert :erlang.universaltime_to_posixtime({{2023, 11, 14}, {22, 13, 20}}) == 1_700_000_000
    end

    test "datetime before the epoch" do
      assert :erlang.universaltime_to_posixtime({{1969, 12, 31}, {23, 59, 59}}) == -1
    end

    test "lowest datetime" do
      assert :erlang.universaltime_to_posixtime({{1600, 1, 1}, {0, 0, 0}}) == -11_676_096_000
    end

    test "highest datetime" do
      assert :erlang.universaltime_to_posixtime({{2_147_483_646, 12, 31}, {23, 59, 59}}) ==
               67_767_976_201_996_799
    end

    test "leap day" do
      assert :erlang.universaltime_to_posixtime({{2024, 2, 29}, {0, 0, 0}}) == 1_709_164_800
    end

    test "raises ArgumentError if the year is below 1600" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid universal time"),
                   {:erlang, :universaltime_to_posixtime, [{{1599, 12, 31}, {23, 59, 59}}]}
    end

    test "raises ArgumentError if the year is negative" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid universal time"),
                   {:erlang, :universaltime_to_posixtime, [{{-1, 12, 31}, {0, 0, 0}}]}
    end

    test "raises ArgumentError if the year is above 2147483646" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid universal time"),
                   {:erlang, :universaltime_to_posixtime, [{{2_147_483_647, 1, 1}, {0, 0, 0}}]}
    end

    test "raises ArgumentError if the month is out of range" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid universal time"),
                   {:erlang, :universaltime_to_posixtime, [{{2023, 13, 1}, {0, 0, 0}}]}
    end

    test "raises ArgumentError if the day doesn't exist" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid universal time"),
                   {:erlang, :universaltime_to_posixtime, [{{1900, 2, 29}, {0, 0, 0}}]}
    end

    test "raises ArgumentError if the second is 60" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid universal time"),
                   {:erlang, :universaltime_to_posixtime, [{{2023, 1, 1}, {0, 0, 60}}]}
    end

    test "raises ArgumentError if the argument has the wrong shape" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid universal time"),
                   {:erlang, :universaltime_to_posixtime, [{{2023, 1, 1}}]}
    end

    test "raises ArgumentError if an element is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a valid universal time"),
                   {:erlang, :universaltime_to_posixtime, [{{2023, 1, 1}, {0, 0, 1.0}}]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:a)

      top_frame =
        try do
          :erlang.universaltime_to_posixtime(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :universaltime_to_posixtime, [:a], @erts_info}
    end
  end

  describe "unlink/1" do
    test "takes the link away from both ends" do
      pid = spawn_link(fn -> Process.sleep(:infinity) end)
      on_exit(fn -> Process.exit(pid, :kill) end)

      assert :erlang.unlink(pid) === true
      assert {:links, []} == Process.info(self(), :links)
      assert {:links, []} == Process.info(pid, :links)
    end

    test "returns true for a process it isn't linked to, itself, a process that has ended, a process of another node and a port, also of the client's node from another creation" do
      waiting = spawn(fn -> Process.sleep(:infinity) end)
      on_exit(fn -> Process.exit(waiting, :kill) end)
      {ended, monitor} = spawn_monitor(fn -> :ok end)
      assert_receive {:DOWN, ^monitor, :process, ^ended, :normal}

      for arg <- [waiting, self(), ended, remote_pid(), closed_port(), other_creation_port()] do
        assert :erlang.unlink(arg) === true
      end
    end

    test "leaves an EXIT message that is already in the mailbox" do
      Process.flag(:trap_exit, true)
      # Linked and monitored at once, since the process can end before a later monitor is set.
      {pid, monitor} = :erlang.spawn_opt(fn -> exit(:boom) end, [:link, :monitor])

      # The ended process sends its link signals before its monitor ones, and signals from one sender
      # keep their order, so the EXIT message is in the mailbox once the DOWN one is.
      assert_receive {:DOWN, ^monitor, :process, ^pid, :boom}

      assert :erlang.unlink(pid) === true
      assert_received {:EXIT, ^pid, :boom}
    end

    test "raises ArgumentError if the argument is not a pid or a port" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a pid"),
                   {:erlang, :unlink, [:a]}
    end

    test "raises ArgumentError if the argument is a port of another node" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a pid"),
                   {:erlang, :unlink, [remote_port()]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:a)

      top_frame =
        try do
          :erlang.unlink(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :unlink, [:a], @erts_info}
    end
  end

  describe "unregister/1" do
    test "returns true and frees the name" do
      :erlang.register(:my_name_to_unregister_1, self())

      assert :erlang.unregister(:my_name_to_unregister_1) == true
      assert :erlang.whereis(:my_name_to_unregister_1) == :undefined
    end

    test "frees the name of another process" do
      pid = spawn_link(fn -> Process.sleep(:infinity) end)
      :erlang.register(:my_name_to_unregister_2, pid)

      assert :erlang.unregister(:my_name_to_unregister_2) == true
      assert :erlang.whereis(:my_name_to_unregister_2) == :undefined

      end_process(pid)
    end

    test "frees nil as a name" do
      :erlang.register(nil, self())

      assert :erlang.unregister(nil) == true
      assert :erlang.whereis(nil) == :undefined
    end

    test "lets the process get a new name" do
      :erlang.register(:my_name_to_unregister_3, self())
      :erlang.unregister(:my_name_to_unregister_3)
      :erlang.register(:my_new_name, self())

      assert :erlang.whereis(:my_name_to_unregister_3) == :undefined
      assert :erlang.whereis(:my_new_name) == self()
    end

    test "raises ArgumentError if nobody has the name" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a pid"),
                   {:erlang, :unregister, [:my_unused_name]}
    end

    test "raises ArgumentError if the name is already unregistered" do
      :erlang.register(:my_name_to_unregister_4, self())
      :erlang.unregister(:my_name_to_unregister_4)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a pid"),
                   {:erlang, :unregister, [:my_name_to_unregister_4]}
    end

    test "raises ArgumentError if the process with the name has ended" do
      register_ended_process(:my_name_to_unregister_5, :normal)

      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a pid"),
                   {:erlang, :unregister, [:my_name_to_unregister_5]}
    end

    test "raises ArgumentError if the name is undefined" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a pid"),
                   {:erlang, :unregister, [:undefined]}
    end

    test "raises ArgumentError if the argument is not an atom" do
      for arg <- [1, self()] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not a pid"),
                     {:erlang, :unregister, [arg]}
      end
    end

    test "error frame carries args and error_info without a cause" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.unregister(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :unregister, [1], @erts_info}
    end
  end

  describe "whereis/1" do
    test "returns the PID of the process itself" do
      :erlang.register(:my_name_to_find_1, self())

      assert :erlang.whereis(:my_name_to_find_1) == self()
    end

    test "returns the PID of another process" do
      pid = spawn_link(fn -> Process.sleep(:infinity) end)
      :erlang.register(:my_name_to_find_2, pid)

      assert :erlang.whereis(:my_name_to_find_2) == pid

      end_process(pid)
    end

    test "finds a process named nil, true or false" do
      for name <- [nil, true, false] do
        :erlang.register(name, self())
        assert :erlang.whereis(name) == self()

        :erlang.unregister(name)
      end
    end

    test "finds the standard output devices" do
      assert is_pid(:erlang.whereis(:user))
      assert is_pid(:erlang.whereis(:standard_error))
    end

    test "returns undefined if nobody has the name" do
      assert :erlang.whereis(:my_unused_name) == :undefined
    end

    test "returns undefined for undefined" do
      assert :erlang.whereis(:undefined) == :undefined
    end

    test "returns undefined if the process with the name has finished" do
      register_ended_process(:my_name_to_find_3, :normal)

      assert :erlang.whereis(:my_name_to_find_3) == :undefined
    end

    test "returns undefined if the process with the name has crashed" do
      register_ended_process(:my_name_to_find_4, :my_reason)

      assert :erlang.whereis(:my_name_to_find_4) == :undefined
    end

    test "raises ArgumentError if the argument is not an atom" do
      for arg <- [1, self()] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not an atom"),
                     {:erlang, :whereis, [arg]}
      end
    end

    test "error frame carries args and error_info without a cause" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.whereis(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :whereis, [1], @erts_info}
    end
  end

  describe "xor/2" do
    test "true xor false" do
      assert :erlang.xor(true, false) == true
    end

    test "false xor true" do
      assert :erlang.xor(false, true) == true
    end

    test "true xor true" do
      assert :erlang.xor(true, true) == false
    end

    test "false xor false" do
      assert :erlang.xor(false, false) == false
    end

    test "raises ArgumentError if the first argument is not a boolean" do
      assert_error ArgumentError, "argument error", {:erlang, :xor, [:abc, true]}
    end

    test "raises ArgumentError if the second argument is not a boolean" do
      assert_error ArgumentError, "argument error", {:erlang, :xor, [true, :abc]}
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(1)

      top_frame =
        try do
          :erlang.xor(arg, true)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :xor, [1, true], @erts_info}
    end
  end

  describe "yield/0" do
    test "returns true" do
      assert :erlang.yield() == true
    end
  end

  # Asserts that binary_to_term/1 refuses the binary.
  defp assert_invalid_term(binary) do
    assert_error ArgumentError,
                 build_argument_error_msg(1, "invalid external representation of a term"),
                 {:erlang, :binary_to_term, [binary]}
  end

  defp assert_term_to_binary_round_trip(term) do
    result =
      term
      |> :erlang.term_to_binary()
      |> :erlang.binary_to_term()

    assert result === term
  end

  # Asserts that binary_to_term/2 refuses the binary with the safe option.
  defp assert_unsafe_term(binary, opts \\ [:safe]) do
    assert_error ArgumentError,
                 build_argument_error_msg(
                   1,
                   "invalid or unsafe external representation of a term"
                 ),
                 {:erlang, :binary_to_term, [binary, opts]}
  end

  # Builds a PID of another node from its NEW_PID_EXT fields, so no cluster is needed.
  defp build_pid(node, id, serial, creation) do
    node_name = Atom.to_string(node)

    :erlang.binary_to_term(
      <<131, 88, 119, byte_size(node_name), node_name::binary, id::32, serial::32, creation::32>>
    )
  end

  # Builds a port of another node from its V4_PORT_EXT fields, so no cluster is needed.
  defp build_port(node, id, creation) do
    node_name = Atom.to_string(node)

    :erlang.binary_to_term(
      <<131, 120, 119, byte_size(node_name), node_name::binary, id::64, creation::32>>
    )
  end

  # Builds a reference of another node from its NEWER_REFERENCE_EXT fields, so no cluster is needed.
  defp build_ref(node, creation, id_words) do
    node_name = Atom.to_string(node)
    words = for word <- id_words, into: <<>>, do: <<word::32>>

    :erlang.binary_to_term(
      <<131, 90, length(id_words)::16, 119, byte_size(node_name), node_name::binary, creation::32,
        words::binary>>
    )
  end

  # Gives the binary of {term, 1} in the local form, with the bytes of the term written by hand. Only
  # the BEAM can hash them, but it doesn't check the hash of a local form that holds another one, so
  # the 1 is in a local form of its own.
  defp local_form_binary(term_bytes) do
    <<131, local::binary>> = :erlang.term_to_binary(1, [:local])

    <<131, 121, 0::32, 104, 2, term_bytes::binary, local::binary>>
  end

  # Builds the NEW_FUN_EXT bytes of a fun of the module, which isn't loaded, with each of the 16 new
  # uniq bytes equal to new_uniq_byte. The BEAM keeps what it decodes for a module, new uniq and
  # index, so each test gives its own module and new uniq. The old index, old uniq, pid and module
  # options take the bytes of their terms.
  defp new_fun_binary(module_name, new_uniq_byte, opts \\ []) do
    index = Keyword.get(opts, :index, 0)
    env = Keyword.get(opts, :env, [])
    module = Keyword.get(opts, :module, <<119, byte_size(module_name), module_name::binary>>)
    pid = Keyword.get(opts, :pid, <<88, 119, 13, "nonode@nohost", 0::32, 0::32, 0::32>>)

    env_bytes =
      for term <- env, <<131, bytes::binary>> <- [:erlang.term_to_binary(term)], into: <<>> do
        bytes
      end

    rest =
      <<Keyword.get(opts, :arity, 1), :binary.copy(<<new_uniq_byte>>, 16)::binary, index::32,
        Keyword.get(opts, :num_free, length(env))::32, module::binary,
        Keyword.get(opts, :old_index, <<97, index>>)::binary,
        Keyword.get(opts, :old_uniq, <<97, 123>>)::binary, pid::binary, env_bytes::binary>>

    <<131, 112, Keyword.get(opts, :size, byte_size(rest) + 4)::32, rest::binary>>
  end

  # Elixir warns about a direct call, since phash/2 is deprecated. The default range of 2^32 gives the
  # whole hash.
  defp phash(term, range \\ 4_294_967_296) do
    # credo:disable-for-next-line Credo.Check.Refactor.Apply
    apply(:erlang, :phash, [term, range])
  end
end
