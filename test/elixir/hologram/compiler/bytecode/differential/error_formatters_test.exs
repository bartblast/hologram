defmodule Hologram.Compiler.Bytecode.Differential.ErrorFormattersTest do
  # Compares the hand ports of OTP's error formatters with the originals. ErlangErrorTest runs the
  # formatters compiled, so it doesn't cover the ports.

  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.Differential

  alias Hologram.Compiler.CallGraph
  alias Hologram.Test.BytecodeRunner
  alias Hologram.Test.ErrorArgs

  @moduletag :tmp_dir

  # How many random candidate calls each function gets for each of its reasons and causes. Only the ones
  # that check something new run on the client.
  @calls_per_case 20

  # How many of the candidates with the same function, reason, cause and BEAM result run on the client.
  # More than one, so that each text gets a few different args.
  @calls_per_result 3

  # Args that the random ones miss, which get each of the function's reasons and causes too.
  @chosen_args %{
    {:erlang, :binary_to_atom, 2} => [["ab", :bogus]]
  }

  # The modules whose errors each formatter explains. The functions of :erl_ddll, and the ones of :trace
  # that the browser can run so far, have no texts in OTP either.
  @formatted_modules %{
    erl_erts_errors: [:atomics, :counters, :erlang, :persistent_term],
    erl_kernel_errors: [:erl_ddll, :os, :trace],
    erl_stdlib_errors: [:binary, :ets, :io, :json, :lists, :maps, :math, :re, :unicode]
  }

  # Their texts are registered by the function that raises the error, so a formatter called alone
  # doesn't have them.
  @registered_modules %{erl_kernel_errors: [:code]}
  @registered_functions [{:erlang, :module_loaded, 1}]

  # The causes that real calls give, by function, taken from the clauses of OTP's formatters.
  @causes %{
    {:atomics, :new, 2} => [:badopt],
    {:binary, :replace, 4} => [:badopt],
    {:counters, :new, 2} => [:badopt],
    {:erlang, :binary_to_term, 2} => [:badopt],
    {:erlang, :check_process_code, 3} => [:bad_option],
    {:erlang, :decode_packet, 3} => [:badopt],
    {:erlang, :display_string, 2} => [:enxio],
    {:erlang, :exit, 3} => [:badopt],
    {:erlang, :exit_signal, 3} => [:badopt],
    {:erlang, :garbage_collect, 2} => [:bad_option],
    {:erlang, :halt, 2} => [:badopt],
    {:erlang, :link, 2} => [:badopt],
    {:erlang, :monitor, 2} => [:badtype],
    {:erlang, :monitor, 3} => [:badopt, :badtype],
    {:erlang, :monitor_node, 3} => [:badopt],
    {:erlang, :open_port, 2} => [:badopt],
    {:erlang, :port_command, 3} => [:badopt],
    {:erlang, :port_info, 2} => [:badtype],
    {:erlang, :process_display, 2} => [:badopt],
    {:erlang, :process_flag, 2} => [:badopt],
    {:erlang, :process_flag, 3} => [:badtype],
    {:erlang, :register, 2} => [:notalive, :registered_name],
    {:erlang, :send, 3} => [:badopt],
    {:erlang, :send_after, 3} => [:time],
    {:erlang, :send_after, 4} => [:badopt, :time],
    {:erlang, :send_nosuspend, 3} => [:badopt],
    {:erlang, :spawn_opt, 2} => [:badopt],
    {:erlang, :spawn_opt, 3} => [:badopt],
    {:erlang, :spawn_opt, 4} => [:badopt],
    {:erlang, :spawn_opt, 5} => [:badopt],
    {:erlang, :spawn_request, 2} => [:badopt],
    {:erlang, :spawn_request, 3} => [:badopt],
    {:erlang, :spawn_request, 4} => [:badopt],
    {:erlang, :spawn_request, 5} => [:badopt],
    {:erlang, :start_timer, 3} => [:time],
    {:erlang, :start_timer, 4} => [:badopt, :time],
    {:erlang, :suspend_process, 2} => [:badopt],
    {:erlang, :system_flag, 2} => [:badopt],
    {:erlang, :trace, 3} => [:badopt],
    {:erlang, :trace_info, 2} => [:badopt],
    {:erlang, :trace_pattern, 2} => [:badopt, :call_count, :match_spec],
    {:erlang, :trace_pattern, 3} => [:badopt, :call_count, :match_spec],
    {:ets, :new, 2} => [:already_exists],
    {:os, :cmd, 1} => [{:open_port, :enoent}, {:open_port, :system_limit}],
    {:os, :cmd, 2} => [:badopt, {:open_port, :enoent}, {:open_port, :system_limit}],
    {:os, :set_signal, 2} => [:badopt],
    {:re, :compile, 2} => [:badopt],
    {:re, :replace, 4} => [:badopt],
    {:re, :run, 3} => [:badopt],
    {:re, :split, 3} => [:badopt],
    {:trace, :function, 4} => [:badopt, :call_count, :match_spec, :session],
    {:trace, :info, 3} => [:badopt, :session],
    {:trace, :port, 4} => [:badopt, :session],
    {:trace, :process, 4} => [:badopt, :session],
    {:trace, :recv, 3} => [:badopt, :match_spec, :session],
    {:trace, :send, 3} => [:badopt, :match_spec, :session]
  }

  # The causes of the modules whose functions share them.
  @module_causes %{
    ets: [
      :access,
      :badkey,
      :default,
      :id,
      :keypos,
      :not_owner,
      :owner,
      :position,
      :table_type,
      :type
    ],
    io: [
      {:device, :arguments},
      {:device, :enospc},
      {:device, :format},
      {:device, {:no_translation, :unicode, :latin1}},
      {:device, :put_chars},
      {:io, :arguments},
      {:io, :calling_self},
      {:io, :terminated}
    ]
  }

  # The atoms of the causes above that OTP's formatters take in a variable, so no clause names them.
  @variable_cause_atoms [
    :enoent,
    :enospc,
    :enxio,
    :latin1,
    :put_chars,
    :system_limit,
    :unicode
  ]

  # The reasons that only some functions raise, next to :badarg and :system_limit.
  @reasons %{
    {:erlang, :memory, 1} => [:notsup],
    {:erlang, :monitor_node, 2} => [:notalive],
    {:erlang, :monitor_node, 3} => [:notalive]
  }

  # The reasons that :json raises, which come with a position as the cause. The bytes are the edges of
  # the printable range and of the byte itself.
  @json_reasons [
    {:unexpected_sequence, "\\ud800"}
    | Enum.map([0, 31, 32, ?a, 126, 127, 255], &{:invalid_byte, &1})
  ]

  # The functions whose argument error comes from a BIF they call. Until the BIF is ported, they can't
  # raise it in the browser, so its text isn't there. Porting the BIF brings them into the test.
  @waiting_for_bif %{
    {:erlang, :halt, 1} => {:erlang, :halt, 2},
    {:erlang, :process_display, 2} => {:erts_internal, :process_display, 2},
    {:erlang, :system_monitor, 2} => {:erts_internal, :system_monitor, 3},
    {:erlang, :trace, 3} => {:erts_internal, :trace, 3},
    {:erlang, :trace_pattern, 2} => {:erts_internal, :trace_pattern, 3},
    {:erlang, :trace_pattern, 3} => {:erts_internal, :trace_pattern, 3},
    {:trace, :function, 4} => {:erts_internal, :trace_pattern, 4},
    {:trace, :info, 3} => {:erts_internal, :trace_info, 3},
    {:trace, :port, 4} => {:erts_internal, :trace, 4},
    {:trace, :process, 4} => {:erts_internal, :trace, 4},
    {:trace, :recv, 3} => {:erts_internal, :trace_pattern, 4},
    {:trace, :send, 3} => {:erts_internal, :trace_pattern, 4},
    {:trace, :session_create, 3} => {:erts_internal, :trace_session_create, 3},
    {:trace, :session_destroy, 1} => {:erts_internal, :trace_session_destroy, 1},
    {:trace, :session_info, 1} => {:erts_internal, :trace_info, 3}
  }

  # What the formatters call, and the BadStructError that Elixir 1.20 doesn't have.
  @other_modules Enum.filter(
                   [
                     :erl_posix_msg,
                     :io_lib,
                     :io_lib_format,
                     :proplists,
                     BadStructError,
                     RuntimeError
                   ],
                   &Code.ensure_loaded?/1
                 )

  setup_all do
    ported = CallGraph.manually_ported_elixir_mfas() ++ hand_ported([:erlang])

    [
      prepared_other_modules:
        prepare_other_modules(@other_modules ++ elixir_modules(ErlangError),
          main: ErlangError,
          ported: ported
        )
    ]
  end

  # Runs the formatter on both sides for the functions of its modules, through the ErlangError.normalize/2
  # that puts its texts in the message.
  defp assert_formats_like_beam(formatter, context) do
    calls_by_module = Map.new(@formatted_modules[formatter], &{&1, module_calls(formatter, &1)})

    for {module, calls} <- calls_by_module do
      assert calls != [], "no calls for #{inspect(module)}"
    end

    calls = Enum.flat_map(calls_by_module, fn {_module, calls} -> calls end)

    run =
      assert_module_runs_like_beam(ErlangError, context.tmp_dir,
        only: [normalize: 2],
        args: %{{:normalize, 2} => calls},
        on_beam_limit: :flunk,
        prepared_other_modules: context.prepared_other_modules,
        setup_js: BytecodeRunner.ported_functions_js()
      )

    # A call that reached a function the client lacks wasn't compared.
    assert run.skipped_calls == %{}
  end

  # The functions of the module with args that the browser has and that can raise there.
  defp browser_functions(module) do
    ported = hand_ported([:erlang, :erts_internal, module])

    exports =
      :exports
      |> module.module_info()
      |> Enum.sort()

    for {name, arity} <- exports,
        arity > 0,
        name != :module_info,
        mfa = {module, name, arity},
        mfa in ported or not :erlang.is_builtin(module, name, arity),
        mfa not in @registered_functions,
        not is_map_key(@waiting_for_bif, mfa) or @waiting_for_bif[mfa] in ported do
      mfa
    end
  end

  # Keeps the first calls of each function, reason, cause and BEAM result, and any call that has a value
  # at an arg position where no kept call of the function has it yet. The other calls repeat what these
  # check, and with them the test can run past its time limit on a slow machine.
  defp calls_with_new_checks(calls) do
    {kept_calls, _seen} =
      calls
      |> Enum.uniq()
      |> Enum.flat_map_reduce({%{}, MapSet.new()}, fn call, {result_counts, seen_values} ->
        [reason, [{module, name, args, info}] = stacktrace] = call
        mfa = {module, name, length(args)}

        result_key = {mfa, reason, info, ErlangError.normalize(reason, stacktrace)}
        result_count = Map.get(result_counts, result_key, 0)

        call_values =
          for {value, position} <- Enum.with_index(args),
              into: MapSet.new(),
              do: {mfa, position, value}

        if result_count < @calls_per_result or not MapSet.subset?(call_values, seen_values) do
          new_counts = Map.put(result_counts, result_key, result_count + 1)
          {[call], {new_counts, MapSet.union(seen_values, call_values)}}
        else
          {[], {result_counts, seen_values}}
        end
      end)

    kept_calls
  end

  # The reasons and the causes, nil for none, that the function's calls get.
  defp cases({:json, _name, _arity}) do
    with_position =
      for reason <- @json_reasons, position <- [0, 12], do: {reason, %{position: position}}

    [{:badarg, nil} | with_position]
  end

  defp cases({module, _name, _arity} = mfa) do
    causes = Map.get(@causes, mfa, []) ++ Map.get(@module_causes, module, [])
    reasons = [:badarg, :system_limit | Map.get(@reasons, mfa, [])]

    for reason <- reasons, cause <- [nil | causes], do: {reason, cause}
  end

  defp cause_atoms(formatter) do
    patterns =
      formatter
      |> forms()
      |> cause_patterns()

    for atom <- pattern_atoms(patterns),
        atom != :none,
        into: MapSet.new(),
        do: atom
  end

  # What the code compares the cause with: the patterns of the function clauses at the position of the
  # cause, the ones of each case of it, alone or in a tuple, and the atoms of the guards.

  # It matches on the names of the texts, one of which holds a cause.
  defp cause_patterns({:function, _position, :expand_error, _arity, _clauses}), do: []

  defp cause_patterns({:function, _position, _name, _arity, clauses} = form) do
    params = Enum.map(clauses, &elem(&1, 2))

    patterns_at_cause(params) ++ cause_patterns(Tuple.to_list(form))
  end

  defp cause_patterns({:case, _position, {:var, _var_position, :Cause}, clauses} = form) do
    for({:clause, _clause_position, [pattern], _guards, _body} <- clauses, do: pattern) ++
      cause_patterns(Tuple.to_list(form))
  end

  defp cause_patterns({:case, _position, {:tuple, _tuple_position, subjects}, clauses} = form) do
    tuples =
      for {:clause, _clause_position, [{:tuple, _pattern_position, patterns}], _guards, _body} <-
            clauses,
          do: patterns

    patterns_at_cause([subjects | tuples]) ++ cause_patterns(Tuple.to_list(form))
  end

  defp cause_patterns({:op, _position, :"=:=", {:var, _var_position, :Cause}, value}), do: [value]

  defp cause_patterns(form) when is_tuple(form) do
    form
    |> Tuple.to_list()
    |> cause_patterns()
  end

  defp cause_patterns(forms) when is_list(forms), do: Enum.flat_map(forms, &cause_patterns/1)

  defp cause_patterns(_form), do: []

  defp cause_var?({:var, _position, name}), do: name in [:Cause, :_Cause]

  defp cause_var?({:tuple, _position, elements}), do: Enum.any?(elements, &cause_var?/1)

  defp cause_var?(_pattern), do: false

  # The args of the ErlangError.normalize/2 call that formats the error of the function.
  defp formatter_call(formatter, {module, name, _arity}, {reason, cause}, args) do
    cause_info = if cause == nil, do: %{}, else: %{cause: cause}
    error_info = Map.put(cause_info, :module, formatter)

    [reason, [{module, name, args, [error_info: error_info]}]]
  end

  defp forms(module) do
    {^module, binary, _path} = :code.get_object_code(module)

    {:ok, {^module, [abstract_code: {:raw_abstract_v1, forms}]}} =
      :beam_lib.chunks(binary, [:abstract_code])

    forms
  end

  defp hand_ported(modules), do: BytecodeRunner.otp_module_opts(modules)[:ported]

  # The modules that the case in the formatter's format_error/2 names.
  defp handled_modules(formatter) do
    {:function, _position, _name, _arity, [{:clause, _clause_position, _params, _guards, body}]} =
      formatter
      |> forms()
      |> List.keyfind(:format_error, 2)

    [clauses] =
      for {:match, _match_position, _pattern, {:case, _case_position, subject, clauses}} <- body,
          match?({:var, _var_position, :M}, subject),
          do: clauses

    for {:clause, _clause_position, [{:atom, _atom_position, module}], _guards, _body} <- clauses,
        into: MapSet.new(),
        do: module
  end

  defp module_calls(formatter, module) do
    mfas = browser_functions(module)

    random_calls =
      for mfa <- mfas,
          function_cases = cases(mfa),
          call_count = @calls_per_case * length(function_cases),
          args_lists = ErrorArgs.random_args(mfa, call_count),
          repeated_cases = Stream.cycle(function_cases),
          {function_case, args} <- Enum.zip(repeated_cases, args_lists),
          real?(mfa, args, elem(function_case, 1)) do
        formatter_call(formatter, mfa, function_case, args)
      end

    chosen_calls =
      for mfa <- mfas,
          args <- Map.get(@chosen_args, mfa, []),
          function_case <- cases(mfa),
          real?(mfa, args, elem(function_case, 1)) do
        formatter_call(formatter, mfa, function_case, args)
      end

    calls_with_new_checks(random_calls) ++ chosen_calls
  end

  defp pattern_atoms({:atom, _position, atom}), do: [atom]

  defp pattern_atoms(pattern) when is_tuple(pattern) do
    pattern
    |> Tuple.to_list()
    |> pattern_atoms()
  end

  defp pattern_atoms(patterns) when is_list(patterns),
    do: Enum.flat_map(patterns, &pattern_atoms/1)

  defp pattern_atoms(_pattern), do: []

  # Takes lists of patterns, like the params of each clause of a function, and returns the ones at the
  # position that holds the cause in one of the lists.
  defp patterns_at_cause(pattern_lists) do
    pattern_lists
    |> Enum.zip_with(& &1)
    |> Enum.filter(fn patterns -> Enum.any?(patterns, &cause_var?/1) end)
    |> Enum.concat()
  end

  # Whether a real call can fail with these args and this cause. OTP's formatters give a text, or crash,
  # for some that can't.

  # A valid binary with a valid encoding always gives an atom, or the system_limit that has no text.
  defp real?({:erlang, :binary_to_atom, 1}, [binary], _cause),
    do: not (is_binary(binary) and String.valid?(binary))

  defp real?({:erlang, :binary_to_atom, 2}, [binary, encoding], _cause),
    do:
      not (is_binary(binary) and String.valid?(binary) and encoding in [:latin1, :unicode, :utf8])

  # These args are valid.
  defp real?({:erlang, :is_function, 2}, [_term, arity], _cause),
    do: not (is_integer(arity) and arity >= 0)

  # The reason is {:badmap, term}, never :badarg, and it has no text.
  defp real?({:erlang, :map_size, 1}, _args, _cause), do: false

  defp real?(_mfa, _args, _cause), do: true

  # The atoms of a cause in the tables.
  defp term_atoms(term) when is_atom(term), do: [term]

  defp term_atoms(term) when is_tuple(term) do
    term
    |> Tuple.to_list()
    |> Enum.flat_map(&term_atoms/1)
  end

  test "the formatters handle the modules and the causes that the tests cover" do
    for {formatter, modules} <- @formatted_modules do
      covered_modules = modules ++ Map.get(@registered_modules, formatter, [])
      assert handled_modules(formatter) == MapSet.new(covered_modules)

      function_causes =
        for {{module, _name, _arity}, causes} <- @causes, module in modules, do: causes

      module_causes = for {module, causes} <- @module_causes, module in modules, do: causes

      # The cause that cases/1 gives the reasons of :json.
      json_atoms = if :json in modules, do: [:position], else: []

      covered_atoms =
        (function_causes ++ module_causes)
        |> Enum.concat()
        |> Enum.flat_map(&term_atoms/1)
        |> Enum.concat(json_atoms)
        |> Enum.reject(&(&1 in @variable_cause_atoms))
        |> MapSet.new()

      assert cause_atoms(formatter) == covered_atoms
    end
  end

  test "erl_erts_errors", context do
    assert_formats_like_beam(:erl_erts_errors, context)
  end

  test "erl_kernel_errors", context do
    assert_formats_like_beam(:erl_kernel_errors, context)
  end

  test "erl_stdlib_errors", context do
    assert_formats_like_beam(:erl_stdlib_errors, context)
  end
end
