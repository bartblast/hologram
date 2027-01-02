defmodule Hologram.Compiler.Bytecode.Differential.ErrorMessagesTest do
  # Makes the same failing calls in the browser and on the BEAM, and compares the messages of their
  # exceptions. ErrorFormattersTest gives the formatters errors that it makes up, so it doesn't show what
  # the functions themselves raise.

  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.Differential

  alias Hologram.Compiler.CallGraph
  alias Hologram.Test.BytecodeRunner
  alias Hologram.Test.ErrorArgs

  @moduletag :tmp_dir

  # The full version of OTP, like [28, 5, 0, 5].
  @otp_version [:code.root_dir(), "releases", System.otp_release(), "OTP_VERSION"]
               |> Path.join()
               |> File.read!()
               |> String.trim()
               |> String.split(".")
               |> Enum.map(&String.to_integer/1)

  # How many random calls each function gets.
  @calls_per_function 30

  # The atoms that stand for the terms that args can't hold (see arg/1 in the source below).
  @markers [:"$fun", :"$pid", :"$ref"]

  @caller_source ~S"""
  -module(hologram_error_messages_test_caller).
  -export([binary_part_size/1, binary_segment/1, binary_sized/1, bits_segment/1, bits_sized/1,
           call/3, float_16/1, float_32/1, float_little/1, float_segment/1, float_sized/1,
           integer_segment/1, integer_sized/1, integer_sized_in_bytes/1, several_segments/1,
           unaligned_binary/1, utf16_segment/1, utf32_segment/1, utf8_segment/1, value_and_size/1]).

  call(Module, Function, Args) ->
    try apply(Module, Function, [arg(Arg) || Arg <- Args]) of
      _Value -> returned
    catch
      error:Reason:Stacktrace ->
        #{'__struct__' := Exception} = Error =
          'Elixir.ErlangError':normalize(Reason, Stacktrace),
        {raised, Exception, 'Elixir.Exception':message(Error)};
      Kind:_Reason -> Kind
    end.

  arg('$fun') -> fun(Value) -> Value end;
  arg('$pid') -> self();
  arg('$ref') -> make_ref();
  arg(Arg) -> Arg.

  binary_part_size(Value) -> <<"abc":Value/binary>>.
  binary_segment(Value) -> <<Value/binary>>.
  binary_sized(Value) -> <<Value:5/binary>>.
  bits_segment(Value) -> <<Value/bitstring>>.
  bits_sized(Value) -> <<Value:3/bitstring>>.
  float_16(Value) -> <<Value:16/float>>.
  float_32(Value) -> <<Value:32/float>>.
  float_little(Value) -> <<Value:64/float-little>>.
  float_segment(Value) -> <<Value/float>>.
  float_sized(Value) -> <<1.0:Value/float>>.
  integer_segment(Value) -> <<Value:8>>.
  integer_sized(Value) -> <<1:Value>>.
  integer_sized_in_bytes(Value) -> <<1:Value/unit:8>>.
  several_segments(Value) -> <<7, Value/integer, Value/binary>>.
  unaligned_binary(Value) -> <<0:3, Value/binary>>.
  utf16_segment(Value) -> <<Value/utf16>>.
  utf32_segment(Value) -> <<Value/utf32>>.
  utf8_segment(Value) -> <<Value/utf8>>.
  value_and_size(Value) -> <<Value:Value>>.
  """

  @persistent_key {__MODULE__, :key}

  # The values for binary construction, next to the ones of ErrorArgs: large and small numbers on both
  # sides of the limits of a segment, surrogates and values whose text is long.
  @segment_values [
    :"quoted atom",
    3.0,
    17,
    70_000.0,
    100_000,
    0xD800,
    2 ** 32,
    2 ** 63 - 1,
    2 ** 64,
    10 ** 21,
    -1.0e300,
    1.0e300,
    <<1, 2, 3::5>>,
    String.duplicate("x", 200),
    Enum.to_list(1..100)
  ]

  # The functions that take the value as the size of a segment.
  @sized_by_value [:float_sized, :integer_sized, :integer_sized_in_bytes, :value_and_size]

  # The modules whose functions get random calls.
  @random_modules [
    :atomics,
    :binary,
    :counters,
    :erlang,
    :ets,
    :json,
    :lists,
    :maps,
    :math,
    :os,
    :persistent_term,
    :re,
    :unicode
  ]

  # The functions of those modules that get only the args chosen for them in chosen_calls/1.
  @chosen_only %{
    erlang: [
      # With an atom or a list the client raises :notsup on purpose, as a BEAM without that data does.
      memory: 1,

      # They change the flags of a process.
      process_flag: 2,
      process_flag: 3,

      # They start processes, which log an error when they crash.
      spawn: 1,
      spawn: 2,
      spawn: 3,
      spawn: 4,
      spawn_link: 1,
      spawn_link: 2,
      spawn_link: 3,
      spawn_link: 4,
      spawn_monitor: 1,
      spawn_monitor: 2,
      spawn_monitor: 3,
      spawn_monitor: 4,
      spawn_opt: 2,
      spawn_opt: 3,
      spawn_opt: 4,
      spawn_opt: 5,
      spawn_request: 1,
      spawn_request: 2,
      spawn_request: 3,
      spawn_request: 4,
      spawn_request: 5,

      # With a valid arg it replaces the monitor of the whole VM.
      system_monitor: 1
    ],

    # With a valid name they look for a file, which the calls can't wait for in the browser.
    os: [find_executable: 1, find_executable: 2],

    # It changes the terms that the whole VM shares.
    persistent_term: [put_new: 2]
  }

  # The functions that get no calls.
  @left_out %{
    code: [
      # The client says on purpose that its runtime doesn't support coverage.
      get_coverage: 2,
      get_coverage_mode: 1,
      reset_coverage: 1,
      set_coverage_mode: 1
    ],
    erlang: [
      # They load or remove the code of a module.
      call_on_load_function: 1,
      delete_module: 1,
      finish_after_on_load: 2,
      finish_loading: 1,
      load_module: 2,
      load_nif: 2,
      prepare_loading: 2,
      purge_module: 1,

      # They wait for a message.
      delay_trap: 2,
      gather_gc_info_result: 1,
      hibernate: 3,

      # They change the settings of the VM or of its node.
      disconnect_node: 1,
      set_cookie: 1,
      set_cookie: 2,
      set_cpu_topology: 1,
      setnode: 2,
      setnode: 3,
      system_flag: 2,
      system_monitor: 2,
      system_profile: 2,
      trace: 3,
      trace_pattern: 2,
      trace_pattern: 3,

      # They print.
      display: 1,
      display_string: 1,
      display_string: 2,
      process_display: 2,

      # They raise what they're given, or send it to a process as an exit signal. ErlangErrorTest
      # covers the messages of such errors.
      error: 1,
      error: 2,
      error: 3,
      exit: 1,
      exit: 2,
      exit: 3,
      exit_signal: 2,
      exit_signal: 3,
      nif_error: 1,
      nif_error: 2,
      raise: 3,
      throw: 1,

      # They stop the VM.
      halt: 1,
      halt: 2,

      # On the BEAM its error loses the details, but only when it's called through apply/3, as here. The
      # client matches the direct call.
      iolist_to_iovec: 1,

      # It starts an OS process.
      open_port: 2
    ],
    ets: [
      # They print, and wait for input.
      i: 1,
      i: 2,
      i: 3,

      # They write to a file.
      tab2file: 2,
      tab2file: 3
    ],
    io: [
      # An invalid request or option stops the process that prints for the whole VM.
      request: 1,
      requests: 1,
      setopts: 1,

      # They wait for input, whatever the prompt is.
      fread: 2,
      get_line: 1,
      parse_erl_exprs: 1,
      parse_erl_form: 1,
      read: 1,
      scan_erl_exprs: 1,
      scan_erl_form: 1,

      # It prints any term.
      write: 1
    ],
    os: [
      # They start an OS process.
      cmd: 1,
      cmd: 2,

      # They change the settings of the OS process.
      putenv: 2,
      set_signal: 2,
      unsetenv: 1
    ],

    # They change the terms that the whole VM shares, and take any term.
    persistent_term: [erase: 1, put: 2]
  }

  # OTP 28.4 and later look up the table before they go on, in :ets and :dets functions that take one.
  @missing_for_ets if @otp_version >= [28, 4],
                     do: [{:dets_server, :get_pid, 1}, {:disk_log_server, :open, 1}],
                     else: [{:disk_log_server, :open, 1}, {:qlc, :table, 2}]

  # The functions that the calls of each test reach and the client lacks, so their messages weren't
  # compared. One that the client gets has to be taken off the list.
  @missing %{
    erlang: [
      {:erlang, :!, 2},
      {:erlang, :append, 2},
      {:erlang, :dt_append_vm_tag_data, 1},
      {:erlang, :dt_prepend_vm_tag_data, 1},
      {:erlang, :dt_put_tag, 1},
      {:erlang, :dt_restore_tag, 1},
      {:erlang, :dt_spread_tag, 1},
      {:erlang, :is_builtin, 3},
      {:erlang, :process_info, 1},
      {:erlang, :seq_trace, 2},
      {:erlang, :seq_trace_info, 1},
      {:erlang, :seq_trace_print, 1},
      {:erlang, :seq_trace_print, 2},
      {:erlang, :statistics, 1},
      {:erlang, :subtract, 2},
      {:erlang, :trace_delivered, 1},
      {:erlang, :trace_info, 2}
    ],
    ets: @missing_for_ets,
    re: [{:re, :internal_run, 4}]
  }

  # What the calls and the exceptions' messages need, and the BadStructError that Elixir 1.20 doesn't
  # have.
  @other_modules Enum.filter(
                   [
                     :auth,
                     :dets,
                     :disk_log,
                     :erl_eval,
                     :filename,
                     :io_lib,
                     :io_lib_format,
                     :proplists,
                     ArithmeticError,
                     BadArityError,
                     BadBooleanError,
                     BadFunctionError,
                     BadMapError,
                     BadStructError,
                     CaseClauseError,
                     CondClauseError,
                     ErlangError,
                     Exception,
                     FunctionClauseError,
                     MatchError,
                     RuntimeError,
                     SystemLimitError,
                     TryClauseError,
                     UndefinedFunctionError,
                     WithClauseError
                   ],
                   &Code.ensure_loaded?/1
                 )

  setup_all do
    opts = BytecodeRunner.otp_module_opts([:code, :io | @random_modules])
    elixir_modules = elixir_modules(ErlangError) -- [:erlang, :lists, :maps, :unicode]
    other_modules = opts[:other_modules] ++ @other_modules ++ elixir_modules
    ported = CallGraph.manually_ported_elixir_mfas() ++ opts[:ported]

    caller = BytecodeRunner.compile_erlang(@caller_source, [:debug_info])

    [
      caller: caller,
      prepared_other_modules: prepare_other_modules(other_modules, main: caller, ported: ported)
    ]
  end

  defp assert_module_has_same_messages(module, context) do
    on_exit(fn -> :persistent_term.erase(@persistent_key) end)
    random_calls = if module in @random_modules, do: random_calls(module), else: []

    assert_same_messages(
      chosen_calls(module) ++ random_calls,
      context,
      Map.get(@missing, module, [])
    )
  end

  # Makes the calls on both sides and checks that each gives the same exception with the same message,
  # or none. The client has to lack exactly the given functions among the ones that the calls reach.
  defp assert_same_messages(calls, context, missing \\ []) do
    run =
      run_module(context.caller, context.tmp_dir,
        args: %{{:call, 3} => calls},
        calls: 0,
        only: [call: 3],
        prepared_other_modules: context.prepared_other_modules,
        setup_js: BytecodeRunner.ported_functions_js()
      )

    different =
      for {{:call, [module, function, args]}, beam, js} <- run.different,
          without_numbers(beam) != without_numbers(js),
          do: %{call: {module, function, args}, beam: beam, js: js}

    assert different == []
    assert run.passed > 0

    # The calls that went over the BEAM's time or memory limit, so they weren't compared.
    assert run.limited_calls == []

    assert MapSet.new(run.skipped_calls, &elem(&1, 0)) == MapSet.new(missing, &{:missing, &1})
  end

  # Calls each segment function of the caller module with every value.
  defp binary_construction_calls do
    functions =
      for {name, 1} <- caller_exports(), name != :module_info, do: name

    for function <- functions,
        value <- ErrorArgs.values() ++ @markers ++ @segment_values,
        ascii?(value),
        # A segment this long fits in memory, but takes too much of it.
        not (function in @sized_by_value and value == 2 ** 32) do
      [:hologram_error_messages_test_caller, function, [value]]
    end
  end

  # With a non-ASCII value OTP gives a text that isn't valid UTF-8, or loses it, while the client shows the
  # value.
  defp ascii?(value) when is_binary(value) do
    value
    |> :binary.bin_to_list()
    |> List.ascii_printable?()
  end

  defp ascii?(_value), do: true

  defp caller_exports do
    ~r/(\w+)\/(\d+)/
    |> Regex.scan(hd(Regex.run(~r/-export\(.*?\)\./s, @caller_source)), capture: :all_but_first)
    |> Enum.map(fn [name, arity] -> {String.to_existing_atom(name), String.to_integer(arity)} end)
  end

  # Calls with args that can't do harm, for the functions that can with others.
  defp chosen_calls(:code) do
    # No function takes a number, a binary or a tuple, apart from the ones that read a BEAM file.
    wrong_type_calls =
      for {name, arity} <- exports(:code),
          {name, arity} not in @left_out.code,
          value <- [1, "a", {}],
          do: [:code, name, List.duplicate(value, arity)]

    read_only_calls =
      for name <- [
            :ensure_loaded,
            :get_debug_info,
            :get_doc,
            :get_object_code,
            :is_loaded,
            :is_sticky,
            :lib_dir,
            :module_status,
            :priv_dir,
            :which
          ],
          value <- [:hologram_missing_module, nil, [], [1]],
          # With a list it first reads the names of all files in the code path, which can take more memory
          # than a call may use.
          not (name == :module_status and is_list(value)),
          do: [:code, name, [value]]

    wrong_type_calls ++ read_only_calls
  end

  defp chosen_calls(:erlang) do
    calls =
      existing_atom_calls() ++ process_calls() ++ process_flag_calls() ++ other_erlang_calls()

    for {function, args} <- calls, do: [:erlang, function, args]
  end

  defp chosen_calls(:io) do
    # The args that follow the device.
    device_calls = [
      columns: [],
      format: ["~p", [1]],
      fread: ["a", "~d"],
      fwrite: ["~p", [1]],
      get_chars: ["a", 1],
      get_chars: ["a", -1],
      get_line: ["a"],
      get_password: [],
      getopts: [],
      nl: [],
      parse_erl_exprs: ["a"],
      parse_erl_exprs: ["a", 1],
      parse_erl_exprs: ["a", 1, []],
      parse_erl_form: ["a"],
      parse_erl_form: ["a", 1],
      parse_erl_form: ["a", 1, []],
      put_chars: ["a"],
      read: ["a"],
      read: ["a", 1],
      read: ["a", 1, []],
      request: [:nl],
      requests: [[:nl]],
      rows: [],
      scan_erl_exprs: ["a"],
      scan_erl_exprs: ["a", 1],
      scan_erl_exprs: ["a", 1, []],
      scan_erl_form: ["a"],
      scan_erl_form: ["a", 1],
      scan_erl_form: ["a", 1, []],
      setopts: [[]],
      write: [1]
    ]

    bad_device_calls =
      for {function, args} <- device_calls,
          device <- [:hologram_missing_device, :"$pid", 1, "a"],
          do: [:io, function, [device | args]]

    # None of them prints, since the device fails to format the text.
    format_args = [
      ["a", 1],
      ["~", []],
      ["~*p", [:a, 1]],
      ["~.37B", [1]],
      ["~B", [1.5]],
      ["~c", ["a"]],
      ["~d", [1]],
      ["~e", [:a]],
      ["~f", [1]],
      ["~p", []],
      ["~p ~p", [1]],
      ["~s", [1]],
      ["~s", [[300]]],
      ["~z", [1]],
      [1, []],
      [:a, :b],
      [~c"~w", [1, 2]]
    ]

    format_calls =
      for function <- [:format, :fwrite],
          args <- [[1], ["~p"] | format_args],
          do: [:io, function, args]

    other_calls = [
      [:io, :get_chars, ["a", -1]],
      [:io, :get_chars, ["a", :a]],
      [:io, :put_chars, [1]],
      [:io, :put_chars, [:a]],
      [:io, :put_chars, [[300, :a]]],
      [:io, :put_chars, [<<255>>]]
    ]

    bad_device_calls ++ format_calls ++ other_calls
  end

  # None of them gets to looking for a file. A list that isn't a valid name fails in code of :filename that
  # differs on Windows, so there's none here.
  defp chosen_calls(:os) do
    for name <- [1, {}, %{}],
        args <- [[name], [name, ~c"ab"]],
        do: [:os, :find_executable, args]
  end

  defp chosen_calls(:persistent_term) do
    # The first call stores the value, so the second one, with another value, fails. OTP before 28.4
    # doesn't have the function.
    for value <- [1, 2],
        {:put_new, 2} in exports(:persistent_term),
        do: [:persistent_term, :put_new, [@persistent_key, value]]
  end

  defp chosen_calls(_module), do: []

  # The functions that take args.
  defp exports(module) do
    exports = module.module_info(:exports)

    for {name, arity} <- Enum.sort(exports),
        arity > 0,
        name != :module_info,
        do: {name, arity}
  end

  defp other_erlang_calls do
    # Both sides of the limits of a small integer, which random args rarely hit in a call whose other args
    # are valid.
    function_exported_calls =
      for module <- [:erlang, :hologram_missing_module],
          arity <- [-(2 ** 59) - 1, -(2 ** 59), 2 ** 59 - 1, 2 ** 59, 2 ** 70],
          do: {:function_exported, [module, :abs, arity]}

    memory_calls = for value <- [1, "a", {:total}, %{}, :"$pid"], do: {:memory, [value]}

    function_exported_calls ++
      memory_calls ++
      [
        system_monitor: [1],
        system_monitor: [:a],
        system_monitor: [[]],
        system_monitor: [{1, 2, 3}]
      ]
  end

  # Each call has one wrong arg, so no process starts, other than one that runs erlang:self/0.
  defp process_calls do
    fun = &:erlang.self/0
    mfa = [:erlang, :self, []]
    node = :hologram_missing_node

    without_opts =
      for function <- [:spawn, :spawn_link, :spawn_monitor, :spawn_request],
          args <- [[fun], [node, fun], mfa, [node | mfa]],
          # These take the options in place of the args of one that has a node.
          function != :spawn_request or args in [[fun], mfa],
          do: {function, args}

    with_opts =
      for function <- [:spawn_opt, :spawn_request],
          args <- [
            [fun, []],
            [node, fun, []],
            [:erlang, :self, [], []],
            [node, :erlang, :self, [], []]
          ],
          do: {function, args}

    wrong_arg_calls =
      for {function, args} <- without_opts ++ with_opts,
          position <- 0..(length(args) - 1),
          value <- [1, "a", {:a, 1}, [:link | :b]],
          do: {function, List.replace_at(args, position, value)}

    wrong_option_calls =
      for {function, args} <- with_opts,
          opts <- [[1], [:bogus], [priority: :bogus], [reply: :bogus]],
          do: {function, List.replace_at(args, -1, opts)}

    wrong_arg_calls ++ wrong_option_calls
  end

  defp process_flag_calls do
    own_flags = [
      [1, 1],
      [:bogus, 1],
      [:error_handler, 1],
      [:fullsweep_after, -1],
      [:max_heap_size, :bogus],
      [:message_queue_data, :bogus],
      [:min_bin_vheap_size, -1],
      [:min_heap_size, -1],
      [:priority, :bogus],
      [:save_calls, -1],
      [:sensitive, 1],
      [:trap_exit, 1]
    ]

    other_flags = [
      [1, :save_calls, 1],
      [:"$pid", :bogus, 1],
      [:"$pid", :save_calls, -1],
      [:"$pid", :trap_exit, true]
    ]

    for args <- own_flags ++ other_flags, do: {:process_flag, args}
  end

  defp random_calls(module) do
    without_random_calls = Map.get(@chosen_only, module, []) ++ Map.get(@left_out, module, [])

    for {name, arity} <- exports(module) -- without_random_calls,
        args <- ErrorArgs.random_args({module, name, arity}, @calls_per_function, @markers),
        not too_big?(module, name, args),
        not existing_atom_text?(name, args),
        do: [module, name, args]
  end

  # The calls that existing_atom_text?/2 leaves out, with a name that no code makes an atom of.
  defp existing_atom_calls do
    [
      binary_to_existing_atom: ["hologram missing atom"],
      binary_to_existing_atom: [<<255>>],
      binary_to_existing_atom: ["hologram missing atom", :latin1],
      binary_to_existing_atom: ["hologram missing atom", :utf8],
      binary_to_existing_atom: [<<255>>, :utf8],
      binary_to_existing_atom: ["hologram missing atom", :bogus],
      list_to_existing_atom: [~c"hologram missing atom"]
    ]
  end

  # Whether the result depends on the atoms that the BEAM has, which other tests can add to.
  defp existing_atom_text?(:binary_to_existing_atom, [text | _encoding]), do: is_binary(text)

  defp existing_atom_text?(:list_to_existing_atom, [text]), do: :io_lib.char_list(text)

  defp existing_atom_text?(_name, _args), do: false

  # Whether the BEAM runs out of memory on the call.
  defp too_big?(:lists, :duplicate, [count, _term]), do: is_integer(count) and count > 1_000

  defp too_big?(_module, _name, _args), do: false

  # The pids, ports and refs in a message have other numbers in the browser.
  defp without_numbers({:ok, {:raised, exception, message}}) do
    {exception, String.replace(message, ~r/#(PID|Port|Reference)<[\d.]+>/, "#\\1")}
  end

  defp without_numbers(result), do: result

  test "each function of the modules gets calls or is left out" do
    for module <- [:code, :io | @random_modules] do
      called = for [_module, name, args] <- chosen_calls(module), do: {name, length(args)}
      left_out = Map.get(@left_out, module, [])
      chosen_only = Map.get(@chosen_only, module, [])
      random = if module in @random_modules, do: exports(module) -- chosen_only, else: []

      assert exports(module) -- (called ++ random ++ left_out) == []
      assert Enum.filter(called, &(&1 in left_out)) == []
    end
  end

  test "binary construction", context do
    assert_same_messages(binary_construction_calls(), context)
  end

  for module <- [:code, :io | @random_modules] do
    test inspect(module), context do
      assert_module_has_same_messages(unquote(module), context)
    end
  end
end
