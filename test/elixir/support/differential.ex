defmodule Hologram.Test.Differential do
  @moduledoc false

  # Compares the results of functions compiled by the bytecode compiler, or by the IR compiler, run
  # on the JS runtime, with the results of the same functions run on the BEAM.

  import ExUnit.Assertions
  import ExUnit.CaptureIO, only: [with_io: 2]

  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.UnsupportedError
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.IR
  alias Hologram.Test.BytecodeRunner
  alias Hologram.Test.MadeFun
  alias Hologram.Test.MissingModuleHandler
  alias Hologram.Test.TermGenerator

  @default_calls 50

  @default_seed 2284

  # A BEAM call running longer, or growing its heap past this many words, is dropped.
  @beam_timeout 1_000

  # This low because a dropped call costs time in proportion to it, and generated args like a huge
  # repeat count make many of them.
  @beam_max_heap_words 1_000_000

  @max_reported_differences 10

  # The options of a module run that change only its JS, so runs that differ in them share the rest.
  @mode_opts [:pausable, :stacktraces?]

  # Stands in for a pid, port, ref or fun on both sides, whose text isn't compared.
  @opaque_marker __MODULE__.Opaque

  # Wraps a raised reason shaped like the function_clause and undef forms derived from a stacktrace,
  # so the two never compare equal.
  @literal_marker __MODULE__.Literal

  # What the standard library modules whose tests take elixir_modules/0 call, also through the errors
  # they raise and the text of those.
  @elixir_modules [
    :elixir_config,
    :erlang,
    :erts_internal,
    :lists,
    :maps,
    :sets,
    :string,
    :unicode,
    :unicode_util,
    :uri_string,
    Access,
    ArgumentError,
    Calendar,
    Calendar.ISO,
    Code.Identifier,
    Collectable,
    Collectable.BitString,
    Collectable.List,
    Collectable.Map,
    Collectable.MapSet,
    Date,
    DateTime,
    Duration,
    Enum,
    Enum.EmptyError,
    Enum.OutOfBoundsError,
    Enumerable,
    Enumerable.Function,
    Enumerable.List,
    Enumerable.Map,
    Enumerable.MapSet,
    Enumerable.Range,
    IO,
    Inspect,
    Inspect.Algebra,
    Inspect.Any,
    Inspect.Atom,
    Inspect.BitString,
    Inspect.Date,
    Inspect.Float,
    Inspect.Function,
    Inspect.Integer,
    Inspect.List,
    Inspect.Map,
    Inspect.MapSet,
    Inspect.NaiveDateTime,
    Inspect.Opts,
    Inspect.Range,
    Inspect.Time,
    Inspect.Tuple,
    Inspect.URI,
    Integer,
    Kernel,
    Kernel.Utils,
    KeyError,
    Keyword,
    List,
    Macro,
    Map,
    MapSet,
    NaiveDateTime,
    Process,
    Protocol.UndefinedError,
    Range,
    Regex,
    Stream,
    Stream.Reducers,
    String,
    String.Break,
    String.Chars,
    String.Chars.Atom,
    String.Chars.BitString,
    String.Chars.Date,
    String.Chars.DateTime,
    String.Chars.Float,
    String.Chars.Integer,
    String.Chars.List,
    String.Chars.NaiveDateTime,
    String.Chars.Time,
    String.Chars.URI,
    String.Tokenizer,
    String.Unicode,
    System,
    Time,
    Tuple,
    URI,
    URI.Error,
    UnicodeConversionError
  ]

  # The functions the JS runtime itself calls to run a comprehension, which the IR doesn't show. The
  # runtime's other Elixir calls aren't here, since parts of it check for a function first, and a
  # stub would change what they do.
  @comprehension_mfas [{Enum, :into, 2}, {Enum, :to_list, 1}]

  @opaque_types [:anonymous_function, :pid, :port, :reference]

  @type comparison ::
          :same
          | {:skipped, {:missing, mfa}}
          | {:different, compared_result, compared_result}

  # A result without its stacktrace. The last element of a strict error is its error_info.
  @type compared_result :: BytecodeRunner.js_result() | {:error, atom, term, map | nil}

  @type skip_reason ::
          :c_function
          | {:cant_compile, String.t()}
          | {:calls, {atom, arity}}
          | {:unsupported_arg, atom}
          | {:no_passing_value, %{call_outcome => pos_integer}}

  @type call_outcome ::
          :beam_limit | :different | {:missing, mfa} | :raised

  @type difference :: {{atom, [term]}, compared_result, compared_result}

  # What BytecodeRunner.prepare_other_modules/2 gives, and the exports left out because they can't
  # compile.
  @type prepared_other_modules :: %{
          body_atoms: [String.t()],
          imports: [mfa],
          js: [String.t()],
          names: MapSet.t(),
          removed_exports: [mfa]
        }

  @type run :: %{
          module: module,
          seed: integer,
          passed: non_neg_integer,
          different: [difference],
          known: [difference],
          skipped_functions: %{{atom, arity} => skip_reason},
          skipped_calls: %{(:beam_limit | {:missing, mfa}) => pos_integer}
        }

  @doc """
  Compares a `BytecodeRunner.run_beam_with_stacktrace/3` result with a
  `BytecodeRunner.run_js_with_stacktrace/4` result of the same call.

  Values are the same when equal with `===`, where a pid, port, ref or fun on the BEAM matches a
  `{:js_term, type, _text}` of the same type on JS. Errors are the same when their kinds and
  Erlang reasons are: an exception struct the JS runtime raises in place of a reason is mapped
  back to it, unless the BEAM raised a struct too, since then the two compare whole, message
  included, and a function_clause error compares the module, function and args of the function
  that raised it, or its arity when a side has no args. An undef error compares the module,
  function and arity of the function it names, when both sides name one, and a raised term shaped
  like either form never matches it. No other messages are compared. A call that reached a function
  missing on the client is skipped, since the function isn't ported yet, unless the BEAM raised
  undef for that function too: what the BEAM has decides the expected result, so a function
  neither side can call compares as undef. A JS crash is always different.

  A different result holds both sides in their compared form, without the stacktrace.

  ## Options

    * `:ignore_made_up_names` - whether a function_clause error the BEAM raised in a function the
      Erlang compiler made up, like `-map/2-inlined-0-`, matches one of any function of the same
      module with the same args, or the same arity when a side has no args (default: `false`). The
      IR compiler's JS names such a function differently, or raises in the source function. Where
      the Erlang compiler inlined a function of `:lists`, like in `-map/2-lists^map/1-0-`, the
      error matches the one `:lists` itself raises for the same improper list
    * `:strict` - whether errors must match the way compiled code raises them (default: `false`):
      with the same error_info map in the top stacktrace frame, which the compared form then
      holds too, with the reason itself rather than an exception struct on JS, and with the
      raising function named by a function_clause error on JS. Hand-written runtime functions
      can fall short of each
  """
  @spec compare(
          BytecodeRunner.result_with_stacktrace(),
          BytecodeRunner.js_result_with_stacktrace(),
          keyword
        ) :: comparison
  def compare(beam_result, js_result, opts \\ [])

  # A function the BEAM couldn't call either, like one in a BEAM file that fails to load, is
  # compared as undef on both sides rather than skipped.
  def compare(
        {:error, :error, :undef, [{module, name, args, _location} | _frames]} = beam_result,
        {:missing, {module, name, arity}},
        opts
      )
      when (is_list(args) and length(args) == arity) or args == arity do
    compare(beam_result, {:error, :error, :undef, [{module, name, arity, []}]}, opts)
  end

  def compare(_beam_result, {:missing, mfa}, _opts), do: {:skipped, {:missing, mfa}}

  def compare(beam_result, js_result, opts) do
    strict? = Keyword.get(opts, :strict, false)
    beam = form(beam_result)
    js = if strict?, do: form(js_result), else: js_form(js_result, beam_result)
    named_js = with_made_up_name(js, beam, Keyword.get(opts, :ignore_made_up_names, false))
    beam_info = error_info(beam_result)
    js_info = error_info(js_result)

    cond do
      not strict? and same?(beam, named_js) ->
        :same

      not strict? ->
        {:different, beam, js}

      same?(beam, named_js) and not bare_function_clause?(js) and beam_info === js_info ->
        :same

      true ->
        {:different, with_error_info(beam, beam_info), with_error_info(js, js_info)}
    end
  end

  # A JS frame that names no function has nil in place of the args, which leaves the reason bare.
  defp form({:error, kind, reason, [{_module, _function, nil, _location} | _frames]}),
    do: {:error, kind, literal(reason)}

  defp form({:error, :error, :function_clause, [{module, function, args, _location} | _frames]}),
    do: {:error, :error, {:function_clause, module, function, args}}

  defp form({:error, :error, :undef, [{module, function, args, _location} | _frames]}),
    do: {:error, :error, {:undef, module, function, arity(args)}}

  defp form({:error, kind, reason, _stacktrace}), do: {:error, kind, literal(reason)}

  defp form(result), do: result

  # A struct the BEAM raised too comes from the module's own code, so it stays whole.
  defp js_form(js_result, {:error, _kind, %{__struct__: _module}, _stacktrace}),
    do: form(js_result)

  defp js_form({:error, :error, %{__struct__: _module} = value, _stacktrace}, _beam_result),
    do: {:error, :error, struct_reason(value)}

  defp js_form(js_result, _beam_result), do: form(js_result)

  # Gives a function_clause on JS the BEAM's function name when the Erlang compiler made that up.
  defp with_made_up_name(
         {:error, :error, {:function_clause, :lists, js_function, js_args}} = js,
         {:error, :error, {:function_clause, module, function, _args}},
         true
       ) do
    js_name = Atom.to_string(js_function)

    if inlined_lists_function(function) in [js_name, String.replace_suffix(js_name, "_1", "")],
      do: {:error, :error, {:function_clause, module, function, js_args}},
      else: js
  end

  # :lists handles the first element in a case, so a list that is improper right after it gives a
  # case_clause there and a function_clause in the inlined loop.
  defp with_made_up_name(
         {:error, :error, {:case_clause, tail}} = js,
         {:error, :error, {:function_clause, _module, function, args}} = beam,
         true
       )
       when is_list(args) do
    if inlined_lists_function(function) != nil and List.last(args) === tail,
      do: beam_opaque(beam),
      else: js
  end

  defp with_made_up_name(
         {:error, :error, {:function_clause, js_module, _js_function, js_args}} = js,
         {:error, :error, {:function_clause, _module, function, _args}},
         true
       ) do
    if made_up_name?(function),
      do: {:error, :error, {:function_clause, js_module, function, js_args}},
      else: js
  end

  defp with_made_up_name(js, _beam, _ignore_made_up_names?), do: js

  defp made_up_name?(function) do
    function
    |> Atom.to_string()
    |> String.starts_with?("-")
  end

  # The name of the :lists function the Erlang compiler inlined as the given one, or nil.
  defp inlined_lists_function(function) do
    case Regex.run(~r"^-.*-lists\^(\w+)/\d+-\d+-$", Atom.to_string(function)) do
      [_match, name] -> name
      nil -> nil
    end
  end

  # The structs built by the raise helpers of interpreter.mjs, mapped back to the BEAM's reasons.
  defp struct_reason(%MatchError{term: term}), do: {:badmatch, term}

  defp struct_reason(%CaseClauseError{term: term}), do: {:case_clause, term}

  defp struct_reason(%TryClauseError{term: term}), do: {:try_clause, term}

  defp struct_reason(%CondClauseError{}), do: :cond_clause

  defp struct_reason(%WithClauseError{term: term}), do: {:else_clause, term}

  defp struct_reason(%ArgumentError{}), do: :badarg

  defp struct_reason(value), do: value

  defp literal({tag, _module, _function, _args_or_arity} = reason)
       when tag in [:function_clause, :undef],
       do: {@literal_marker, reason}

  defp literal(reason), do: reason

  defp error_info({:error, _kind, _reason, [{_module, _function, _args, location} | _frames]}),
    do: Keyword.get(location, :error_info)

  defp error_info(_result), do: nil

  defp with_error_info({:error, kind, reason}, error_info), do: {:error, kind, reason, error_info}

  defp with_error_info(result, _error_info), do: result

  defp bare_function_clause?(js), do: js == {:error, :error, :function_clause}

  # A bare function_clause on JS, raised as a term, names no function to compare.
  defp same?(
         {:error, :error, {:function_clause, _module, _function, _args}},
         {:error, :error, :function_clause}
       ),
       do: true

  # The BEAM or the JS frame can carry the arity alone, in place of the args.
  defp same?(
         {:error, :error, {:function_clause, module, function, beam_args}},
         {:error, :error, {:function_clause, module, function, js_args}}
       )
       when is_integer(beam_args) or is_integer(js_args),
       do: arity(beam_args) == arity(js_args)

  # An undef error compares the function it names when both sides name one.
  defp same?(
         {:error, :error, {:undef, _module, _function, _arity}},
         {:error, :error, :undef}
       ),
       do: true

  defp same?(
         {:error, :error, :undef},
         {:error, :error, {:undef, _module, _function, _arity}}
       ),
       do: true

  defp same?(beam, js), do: beam_opaque(beam) === js_opaque(js)

  defp arity(args) when is_list(args), do: length(args)

  defp arity(arity), do: arity

  defp beam_opaque(term) when is_pid(term), do: {@opaque_marker, :pid}

  defp beam_opaque(term) when is_port(term), do: {@opaque_marker, :port}

  defp beam_opaque(term) when is_reference(term), do: {@opaque_marker, :reference}

  defp beam_opaque(term) when is_function(term), do: {@opaque_marker, :anonymous_function}

  defp beam_opaque(term), do: walk(term, &beam_opaque/1)

  defp js_opaque({:js_term, type, text}) when type in @opaque_types and is_binary(text),
    do: {@opaque_marker, type}

  defp js_opaque(term), do: walk(term, &js_opaque/1)

  defp walk([head | tail], fun), do: [fun.(head) | walk_tail(tail, fun)]

  defp walk(term, fun) when is_tuple(term) do
    term
    |> Tuple.to_list()
    |> Enum.map(fun)
    |> List.to_tuple()
  end

  # Through :maps.to_list/1, since a map can be a struct, which isn't enumerable.
  defp walk(term, fun) when is_map(term) do
    term
    |> :maps.to_list()
    |> Map.new(fn {key, value} -> {fun.(key), fun.(value)} end)
  end

  defp walk(term, _fun), do: term

  defp walk_tail(tail, fun) when is_list(tail), do: walk(tail, fun)

  defp walk_tail(tail, fun), do: fun.(tail)

  @doc """
  Splits the BEAM file's functions, without module_info/0,1, into the ones the bytecode compiler
  can compile with the families and the skipped ones. Returns the BEAM file with the kept
  functions, its exports shrunk to theirs, and a map of each skipped function to its reason:

    * `:c_function` - the BEAM implements it in C, as a BIF or a NIF, so it stays hand-written. Its
      callers are kept, since they reach the hand-written function
    * `{:cant_compile, message}` - compiling the function alone raised
      `Hologram.Compiler.Bytecode.UnsupportedError`
    * `{:calls, {name, arity}}` - the function refers to a skipped local function
  """
  @spec compilable(BeamFile.t(), [module]) :: {BeamFile.t(), %{{atom, arity} => skip_reason}}
  def compilable(%BeamFile{module: module} = beam_file, families) do
    functions =
      Enum.reject(beam_file.functions, &({&1.name, &1.arity} in [module_info: 0, module_info: 1]))

    {c_functions, others} =
      Enum.split_with(
        functions,
        &(:erlang.is_builtin(module, &1.name, &1.arity) or BytecodeRunner.nif?(&1))
      )

    cant_compile =
      for function <- others,
          reason = compile_error(beam_file, function, families),
          into: %{},
          do: {{function.name, function.arity}, reason}

    own = MapSet.new(others, &{&1.name, &1.arity})
    # An external call reaches only an exported function, since the BEAM raises undef otherwise.
    targets = {own, MapSet.intersection(own, beam_file.exports)}
    deps = Map.new(others, &{{&1.name, &1.arity}, local_refs(&1.body, module, targets)})
    skipped = close_skipped(cant_compile, deps)

    kept = Enum.reject(others, &Map.has_key?(skipped, {&1.name, &1.arity}))
    kept_keys = MapSet.new(kept, &{&1.name, &1.arity})

    kept_beam_file = %{
      beam_file
      | functions: kept,
        exports: MapSet.intersection(beam_file.exports, kept_keys)
    }

    c_skipped = Map.new(c_functions, &{{&1.name, &1.arity}, :c_function})

    {kept_beam_file, Map.merge(skipped, c_skipped)}
  end

  @doc """
  Runs the module's exported functions on the BEAM and, compiled by the bytecode compiler or by the
  IR compiler, on the JS runtime, with args generated from their specs by
  `Hologram.Test.TermGenerator`, and compares each call's results with `compare/3`. Takes a module,
  whose BEAM file is read from the code path, or a BEAM binary with debug info.

  Skips the functions `compilable/2` skips, whichever compiler runs, and those the generator can't
  build args for, and drops the calls that run longer than 1 s or grow their heap past 1 M words on
  the BEAM.

  A function outside `:known` with no passing call that returned a value is skipped too, when no
  call passed at all or when some were left out because they reached a function the client lacks,
  since then only its errors were compared. One whose calls all ran and raised alike isn't. The
  reason is `{:no_passing_value, outcomes}`, with how many of its calls each outcome got:
  `:beam_limit`, `:different`, `{:missing, mfa}` or `:raised`, a passing call that raised. Its
  different results are still reported.

  ## Options

    * `:calls` - the most calls generated per function, before deduplication (default: 50)
    * `:seed` - the generator's seed (default: 2284)
    * `:compiler` - the compiler the module's JS comes from: `:bytecode`, or `:ir`, which takes only
      Elixir modules and neither `:families` nor `:pausable` (default: `:bytecode`). The functions
      run and their calls are the same for both. With `:ir`, a call to a function the client lacks
      counts as missing also when only the IR shows it, and errors are compared with the
      `:ignore_made_up_names` option of `compare/3`
    * `:families` - the instruction families to compile with (default: the real ones)
    * `:only` - the `{name, arity}` functions to run (default: every export)
    * `:args` - a map of `{name, arity}` to arg lists added to the generated ones, raising for a
      list of another length or a function the module doesn't export. A function the generator can't build args for runs only these
    * `:known` - a map of `{name, arity}` to the reason of a known difference: its issue, like
      `"#1821"`, or `"by design"` for one that comes from the machine the BEAM runs on or from the
      order of a map's atom keys. The function's differences are reported as known, except JS
      crashes, which stay different
    * `:skipped` - the `name: arity` functions the run may skip, checked by
      `assert_module_runs_like_beam/3` and ignored here. Listing a function doesn't keep it from
      running: one that compiles still runs on the BEAM, and one that can't compile yet will once it
      does. Leave a function with side effects out with `:only` instead
    * `:setup_js` - JS statements run after the module's JS and before the calls (default: none)
    * `:other_modules` - modules, or BEAM binaries with debug info, that the module calls, compiled
      by the bytecode compiler whatever `:compiler` says and put before its JS, apart from the
      functions `compilable/2` skips (default: none). Their C functions stay hand-written, and a
      call that reaches another skipped one counts as missing
    * `:pausable` - the functions to compile as pausable, as in
      `Hologram.Test.BytecodeRunner.run_js/4` (default: none)
    * `:stacktraces?` - whether to compile client stacktraces in, as in
      `Hologram.Test.BytecodeRunner.run_js/4` (default: `true`)
  """
  @spec run_module(module | binary, Path.t(), keyword) :: run
  def run_module(module_or_binary, tmp_dir, opts \\ []) do
    {mode, opts} = Keyword.split(opts, @mode_opts)
    # Checked before the defaults are filled in, since :families has one.
    validate_compiler!(opts, [mode])

    module_or_binary
    |> prepare_run(opts)
    |> run_mode(tmp_dir, mode)
  end

  # Does the part of a module run that doesn't depend on the mode options, the BEAM calls among it,
  # so that several modes can share it.
  defp prepare_run(module_or_binary, opts) do
    opts =
      opts
      |> Keyword.validate!(
        calls: @default_calls,
        seed: @default_seed,
        compiler: :bytecode,
        families: BytecodeRunner.families(),
        only: nil,
        args: %{},
        known: %{},
        skipped: [],
        setup_js: "",
        other_modules: [],
        # Taken out by the callers, and here only so that the error for an unknown option lists
        # them.
        pausable: nil,
        stacktraces?: true
      )
      |> Keyword.update!(:other_modules, &Enum.map(&1, fn other -> object_code!(other) end))

    binary = object_code!(module_or_binary)
    module = BytecodeRunner.load_beam(binary)
    # The BEAM runs the calls too, so a module given as a binary has to be loaded for it as well.
    Enum.each(opts[:other_modules], &BytecodeRunner.load_beam/1)
    beam_file = BeamFile.read(binary)
    validate_has_ir!(opts[:compiler], beam_file)
    validate_only!(opts[:only], beam_file)
    validate_args!(opts[:args], beam_file)
    only = only_filter(opts[:only])

    {kept_beam_file, compile_skipped} = compilable(beam_file, opts[:families])

    functions =
      kept_beam_file.exports
      |> Enum.sort()
      |> Enum.filter(only)

    generated_args =
      TermGenerator.generate_args_by_function(binary, functions, opts[:calls], opts[:seed])

    generated = Enum.map(functions, &{&1, function_calls(&1, generated_args[&1], opts[:args])})

    calls = for {_function, {:ok, function_calls}} <- generated, call <- function_calls, do: call

    unsupported =
      for {function, {:unsupported, form}} <- generated,
          into: %{},
          do: {function, {:unsupported_arg, form}}

    skipped_functions =
      compile_skipped
      |> Map.filter(fn {function, _reason} ->
        MapSet.member?(beam_file.exports, function) and only.(function)
      end)
      |> Map.merge(unsupported)

    {beam_calls, beam_results, limited_calls} = run_beam_limited(module, calls)
    # A kept function can still reach a removed export dynamically, which the BEAM runs and the
    # client lacks.
    removed_exports = removed_exports(beam_file, kept_beam_file)

    {main_js, ir_calls} = ir_run(opts[:compiler], module, binary)

    # Only a run with calls needs the other modules.
    {other_beam_files, other_removed_exports} =
      if beam_calls == [],
        do: {[], []},
        else: compilable_others(opts[:other_modules], opts[:families])

    %{
      beam_calls: beam_calls,
      beam_file: kept_beam_file,
      beam_results: beam_results,
      limited_calls: limited_calls,
      main_js: main_js,
      missing: removed_exports ++ ir_calls ++ other_removed_exports,
      opts: opts,
      other_modules_opt: {:other_modules, other_beam_files},
      ran_functions: for({function, {:ok, _calls}} <- generated, do: function),
      skipped_functions: skipped_functions
    }
  end

  # Runs the prepared calls on JS, compiled with the given mode options, and compares their results
  # with the BEAM's.
  defp run_mode(prepared, tmp_dir, mode) do
    js_results =
      prepared
      |> js_run_args(mode)
      |> run_js_calls(tmp_dir)

    compare_run(prepared, js_results)
  end

  defp compare_run(prepared, js_results) do
    %{beam_calls: beam_calls, limited_calls: limited_calls, opts: opts} = prepared

    compare_opts = [ignore_made_up_names: opts[:compiler] == :ir]

    compared =
      Enum.zip_with(
        [beam_calls, prepared.beam_results, js_results],
        fn [call, beam_result, js_result] ->
          {call, beam_result, js_result, compare(beam_result, js_result, compare_opts)}
        end
      )

    no_passing_value =
      no_passing_value(prepared.ran_functions, compared, limited_calls, Map.keys(opts[:known]))

    limit_hits = length(limited_calls)

    initial = %{
      module: prepared.beam_file.module,
      seed: opts[:seed],
      passed: 0,
      different: [],
      known: [],
      skipped_functions: Map.merge(prepared.skipped_functions, no_passing_value),
      skipped_calls: if(limit_hits > 0, do: %{beam_limit: limit_hits}, else: %{})
    }

    compared
    |> Enum.reduce(initial, &tally(&1, &2, opts[:known]))
    |> Map.update!(:different, &Enum.reverse/1)
    |> Map.update!(:known, &Enum.reverse/1)
  end

  @doc """
  Runs the module with `run_module/3` and flunks, printing the compiler and the seed, when a call
  gives different results (showing the first 10), when a `:known` function gave no difference, when
  a function missing from `:skipped` is skipped or a listed one isn't (C functions are always
  skipped and needn't be listed), or when no call passed. A function skipped as `:no_passing_value`, like one
  whose passing calls all raised while others reached a function the client lacks, must be listed
  too. Takes the options of `run_module/3`.
  """
  @spec assert_module_runs_like_beam(module | binary, Path.t(), keyword) :: run
  def assert_module_runs_like_beam(module_or_binary, tmp_dir, opts \\ []) do
    {mode, opts} = Keyword.split(opts, @mode_opts)
    [run] = assert_module_runs_like_beam_in_modes(module_or_binary, tmp_dir, [mode], opts)

    run
  end

  @doc """
  Does what `assert_module_runs_like_beam/3` does once for each of the given modes, and returns the
  runs in the same order. A mode is a keyword list with the `:pausable` and `:stacktraces?` options
  of `run_module/3`, where `[]` takes their defaults. The BEAM runs each call only once, and its
  results are compared with the JS results of every mode. A mode's checks are made before the next
  mode runs. Takes the other options of `run_module/3`.
  """
  @spec assert_module_runs_like_beam_in_modes(
          module | binary,
          Path.t(),
          [[pausable: nil | :all | :listed | [mfa], stacktraces?: boolean]],
          keyword
        ) :: [run]
  def assert_module_runs_like_beam_in_modes(module_or_binary, tmp_dir, modes, opts \\ []) do
    if mode_opt = Enum.find(@mode_opts, &Keyword.has_key?(opts, &1)) do
      raise ArgumentError,
            "#{inspect(mode_opt)} can't be given as an option next to a list of modes"
    end

    if modes == [] do
      raise ArgumentError, "the list of modes can't be empty"
    end

    Enum.each(modes, &Keyword.validate!(&1, @mode_opts))
    validate_compiler!(opts, modes)
    prepared = prepare_run(module_or_binary, opts)

    Enum.map(modes, fn mode ->
      prepared
      |> run_mode(tmp_dir, mode)
      |> check_run(mode, opts)
    end)
  end

  defp check_run(run, mode, opts) do
    only = only_filter(Keyword.get(opts, :only))
    pausable = if mode[:pausable] == nil, do: "", else: " as pausable code"
    stacktraces = if mode[:stacktraces?] == false, do: " without stacktraces", else: ""
    source = if opts[:compiler] == :ir, do: "IR", else: "bytecode"

    header =
      "#{inspect(run.module)} compiled from #{source}#{pausable}#{stacktraces} with seed #{run.seed}"

    if run.different != [] do
      flunk(
        "#{header}: #{length(run.different)} calls gave different results on the BEAM and on JS" <>
          format_differences(run.different)
      )
    end

    stale_known =
      opts
      |> Keyword.get(:known, %{})
      |> Map.keys()
      |> Enum.filter(fn function ->
        only.(function) and not Enum.any?(run.known, &(call_function(&1) == function))
      end)
      |> Enum.sort()

    if stale_known != [] do
      flunk(
        "#{header}: known differences gave none, remove them: #{format_functions(stale_known)}"
      )
    end

    check_skipped(run, header, Keyword.get(opts, :skipped, []), only)

    if run.passed == 0 do
      flunk("#{header}: no call passed")
    end

    run
  end

  @doc """
  Returns the modules an Elixir module's calls commonly reach, for the `:other_modules` option of
  `run_module/3`, without the module itself.
  """
  @spec elixir_modules(module) :: [module]
  def elixir_modules(module), do: List.delete(@elixir_modules, module)

  @doc """
  Loads the modules, or BEAM binaries with debug info, on the BEAM and compiles them with the
  families, apart from the functions `compilable/2` skips, for the `:prepared_other_modules` option of
  several `assert_runs_like_beam_in_both_compilers/3` runs. The result holds no BEAM files, so it's
  cheap to pass through the test context.
  """
  @spec prepare_other_modules([module | binary], [module]) :: prepared_other_modules
  def prepare_other_modules(modules, families \\ BytecodeRunner.families()) do
    binaries = Enum.map(modules, &object_code!/1)
    Enum.each(binaries, &BytecodeRunner.load_beam/1)
    {beam_files, removed_exports} = compilable_others(binaries, families)

    beam_files
    |> BytecodeRunner.prepare_other_modules(families)
    |> Map.put(:removed_exports, removed_exports)
  end

  @doc """
  Does what `assert_module_runs_like_beam/3` does twice, with the Elixir module compiled from its
  bytecode and from its IR, with the same options. The BEAM runs each call only once, and the other
  modules are compiled only once. The JS of both runs at the same time, each in its own folder of
  the tmp dir, and the bytecode run is checked first. Takes the options of `run_module/3`, except
  `:compiler`, `:pausable` and `:stacktraces?`, and:

    * `:ir` - options for the run from IR alone: `:known` and `:skipped` are added to the ones of
      both runs, and `:except` lists the `name: arity` functions it leaves out (default: none)
    * `:prepared_other_modules` - what `prepare_other_modules/2` gives for the other modules and the
      run's `:families`, in place of `:other_modules`. Raises together with `:other_modules`

  Deprecation warnings the calls print on the BEAM are left out of the output.
  """
  @spec assert_runs_like_beam_in_both_compilers(module, Path.t(), keyword) :: run
  def assert_runs_like_beam_in_both_compilers(module, tmp_dir, opts \\ []) do
    if Keyword.has_key?(opts, :prepared_other_modules) and Keyword.has_key?(opts, :other_modules) do
      raise ArgumentError, ":prepared_other_modules can't be given together with :other_modules"
    end

    functions = opts[:only] || module.module_info(:exports) -- [module_info: 0, module_info: 1]

    # A macro runs at compile time, so the IR compiler's JS has none.
    only =
      Enum.reject(functions, fn {name, _arity} ->
        name
        |> Atom.to_string()
        |> String.starts_with?("MACRO-")
      end)

    {given_ir_opts, other_opts} = Keyword.pop(opts, :ir, [])
    ir_opts = Keyword.validate!(given_ir_opts, except: [], known: %{}, skipped: [])

    {other_modules_opts, shared_opts} =
      Keyword.split(other_opts, [:other_modules, :prepared_other_modules])

    bytecode_run_opts = Keyword.put(shared_opts, :only, only)

    # Elixir makes __info__/1 when it compiles the module, so it isn't in the IR.
    ir_only = only -- [{:__info__, 1} | ir_opts[:except]]

    ir_run_opts =
      shared_opts
      |> Keyword.put(:compiler, :ir)
      |> Keyword.put(:only, ir_only)
      |> Keyword.update(:known, ir_opts[:known], &Map.merge(&1, ir_opts[:known]))
      |> Keyword.update(:skipped, ir_opts[:skipped], &(&1 ++ ir_opts[:skipped]))

    {run, _output} =
      with_io(:stderr, fn ->
        # Before the run is prepared, since its BEAM calls need the other modules loaded.
        {removed_exports, prepared_other_modules} =
          other_modules_opts
          |> prepared_other_modules(shared_opts)
          |> Map.pop!(:removed_exports)

        prepared = prepare_run(module, bytecode_run_opts)

        bytecode_prepared = %{
          prepared
          | missing: prepared.missing ++ removed_exports,
            other_modules_opt: {:prepared_other_modules, prepared_other_modules}
        }

        ir_prepared = as_ir_run(bytecode_prepared, ir_run_opts)

        {bytecode_outcome, ir_outcome} =
          run_js_calls_in_both(bytecode_prepared, ir_prepared, tmp_dir)

        # An error of the IR run is raised only after the bytecode run is checked, so it can't hide a
        # difference there.
        bytecode_prepared
        |> compare_run(js_results!(bytecode_outcome))
        |> check_run([], bytecode_run_opts)

        ir_prepared
        |> compare_run(js_results!(ir_outcome))
        |> check_run([], ir_run_opts)
      end)

    run
  end

  defp prepared_other_modules(other_modules_opts, run_opts) do
    Keyword.get_lazy(other_modules_opts, :prepared_other_modules, fn ->
      other_modules_opts
      |> Keyword.get(:other_modules, [])
      |> prepare_other_modules(Keyword.get(run_opts, :families, BytecodeRunner.families()))
    end)
  end

  # Each run writes its script under the same name, so each gets its own folder. An error is returned,
  # not raised, so when one of them fails the other still ends, since node would outlive a run killed
  # halfway.
  defp run_js_calls_in_both(bytecode_prepared, ir_prepared, tmp_dir) do
    bytecode_dir = Path.join(tmp_dir, "bytecode")
    ir_dir = Path.join(tmp_dir, "ir")
    Enum.each([bytecode_dir, ir_dir], &File.mkdir_p!/1)

    # Taken out here, so that only what the run needs is copied to the task.
    ir_args = js_run_args(ir_prepared, [])
    ir_task = Task.async(fn -> try_run_js_calls(ir_args, ir_dir) end)

    bytecode_outcome =
      bytecode_prepared
      |> js_run_args([])
      |> try_run_js_calls(bytecode_dir)

    # The node run has its own timeout, and the test has ExUnit's.
    ir_outcome = Task.await(ir_task, :infinity)

    {bytecode_outcome, ir_outcome}
  end

  defp try_run_js_calls(run_args, tmp_dir) do
    {:ok, run_js_calls(run_args, tmp_dir)}
  rescue
    error -> {:raised, error, __STACKTRACE__}
  end

  defp js_results!({:ok, js_results}), do: js_results

  defp js_results!({:raised, error, stacktrace}), do: reraise(error, stacktrace)

  # The run prepared for the module's bytecode, as prepare_run/2 prepares it for the module's IR with
  # the given options, whose :only holds some of the prepared functions.
  defp as_ir_run(prepared, opts) do
    module = prepared.beam_file.module
    binary = object_code!(module)
    only = only_filter(opts[:only])

    validate_has_ir!(:ir, BeamFile.read(binary))
    {main_js, ir_calls} = ir_run(:ir, module, binary)

    {beam_calls, beam_results} =
      prepared.beam_calls
      |> Enum.zip(prepared.beam_results)
      |> Enum.filter(fn {call, _beam_result} ->
        call
        |> function_of()
        |> only.()
      end)
      |> Enum.unzip()

    %{
      prepared
      | beam_calls: beam_calls,
        beam_results: beam_results,
        limited_calls: Enum.filter(prepared.limited_calls, &only.(function_of(&1))),
        main_js: main_js,
        missing: prepared.missing ++ ir_calls,
        opts:
          Keyword.merge(prepared.opts, Keyword.take(opts, [:compiler, :known, :only, :skipped])),
        ran_functions: Enum.filter(prepared.ran_functions, only),
        skipped_functions:
          Map.filter(prepared.skipped_functions, fn {function, _reason} -> only.(function) end)
    }
  end

  defp check_skipped(run, header, skipped_opt, only) do
    listed =
      skipped_opt
      |> MapSet.new()
      |> MapSet.filter(only)

    skipped = Map.reject(run.skipped_functions, &match?({_function, :c_function}, &1))

    unlisted =
      skipped
      |> Map.reject(fn {function, _reason} -> MapSet.member?(listed, function) end)
      |> Enum.sort()

    if unlisted != [] do
      lines =
        Enum.map_join(unlisted, "\n", fn {function, reason} ->
          "  #{format_function(function)}: #{inspect(reason)}"
        end)

      flunk("#{header}: functions skipped without being listed in :skipped:\n#{lines}")
    end

    stale =
      listed
      |> Enum.reject(&Map.has_key?(run.skipped_functions, &1))
      |> Enum.sort()

    if stale != [] do
      flunk(
        "#{header}: functions listed in :skipped ran, remove them: #{format_functions(stale)}"
      )
    end
  end

  defp object_code!(binary) when is_binary(binary), do: binary

  defp object_code!(module) when is_atom(module) do
    case :code.get_object_code(module) do
      {^module, binary, _file} -> binary
      :error -> raise ArgumentError, "can't find the BEAM file of #{inspect(module)}"
    end
  end

  defp removed_exports(beam_file, kept_beam_file) do
    for {name, arity} <- MapSet.difference(beam_file.exports, kept_beam_file.exports),
        do: {beam_file.module, name, arity}
  end

  # The IR compiler's JS of the module and the functions of other modules it calls, or no JS under
  # the bytecode compiler, so the runner compiles the module.
  defp ir_run(:bytecode, _module, _binary), do: {nil, []}

  defp ir_run(:ir, module, binary),
    do: {BytecodeRunner.ir_js([{module, binary}]), ir_calls(module, binary)}

  # The functions of other modules the IR compiler's JS calls. The BEAM file's imports lack some,
  # like the ones Elixir inlines after the IR is taken.
  defp ir_calls(module, binary) do
    call_graph = CallGraph.start()

    vertices =
      call_graph
      |> CallGraph.build(IR.for_module(module, binary))
      |> CallGraph.vertices()

    CallGraph.stop(call_graph)

    calls =
      for {other_module, name, arity} = vertex <- vertices,
          is_atom(name) and is_integer(arity),
          other_module != module,
          vertex != CallGraph.callback_call_vertex(),
          not CallGraph.option_vertex?(vertex),
          do: vertex

    Enum.uniq(@comprehension_mfas ++ calls)
  end

  # The other modules without the functions that can't compile, and the exports that removes.
  defp compilable_others(binaries, families) do
    {beam_files, removed_exports} =
      binaries
      |> Enum.map(fn binary ->
        beam_file = BeamFile.read(binary)
        {kept_beam_file, _skipped} = compilable(beam_file, families)

        {kept_beam_file, removed_exports(beam_file, kept_beam_file)}
      end)
      |> Enum.unzip()

    {beam_files, Enum.concat(removed_exports)}
  end

  # What the JS run of the prepared calls needs, without the rest of the prepared run.
  defp js_run_args(prepared, mode) do
    # The args are terms the BEAM gets too, so a {:js, expression} tuple among them is a plain
    # tuple, not JS.
    run_opts =
      [
        prepared.other_modules_opt,
        js_args: false,
        main_js: prepared.main_js,
        missing: prepared.missing
      ] ++ mode ++ Keyword.take(prepared.opts, [:families, :setup_js])

    {prepared.beam_file, prepared.beam_calls, run_opts}
  end

  defp run_js_calls({_beam_file, [], _run_opts}, _tmp_dir), do: []

  defp run_js_calls({beam_file, calls, run_opts}, tmp_dir),
    do: BytecodeRunner.run_js_with_stacktrace(beam_file, calls, tmp_dir, run_opts)

  defp tally({call, _beam_result, _js_result, comparison}, run, known) do
    case comparison do
      :same ->
        %{run | passed: run.passed + 1}

      {:skipped, reason} ->
        %{run | skipped_calls: Map.update(run.skipped_calls, reason, 1, &(&1 + 1))}

      # A crash isn't the known difference, so it stays different.
      {:different, beam, {:crash, _message} = js} ->
        %{run | different: [{call, beam, js} | run.different]}

      {:different, beam, js} ->
        key = if Map.has_key?(known, function_of(call)), do: :known, else: :different
        Map.update!(run, key, &[{call, beam, js} | &1])
    end
  end

  # The functions outside the known ones that ran with no passing call returning a value, each with
  # how many of its calls got each outcome. One with passing calls that raised counts only when
  # others reached a function the client lacks, since those could have returned a value.
  defp no_passing_value(functions, compared, limited_calls, known_functions) do
    outcomes =
      Enum.map(compared, fn {call, beam_result, _js_result, comparison} ->
        {function_of(call), outcome(comparison, beam_result)}
      end) ++ Enum.map(limited_calls, &{function_of(&1), :beam_limit})

    by_function = Enum.group_by(outcomes, &elem(&1, 0), &elem(&1, 1))

    for function <- functions,
        function not in known_functions,
        function_outcomes = Map.get(by_function, function, []),
        no_passing_value?(function_outcomes),
        into: %{},
        do: {function, {:no_passing_value, Enum.frequencies(function_outcomes)}}
  end

  defp no_passing_value?(outcomes) do
    :returned not in outcomes and
      (:raised not in outcomes or Enum.any?(outcomes, &match?({:missing, _mfa}, &1)))
  end

  defp outcome(:same, {:ok, _value}), do: :returned

  defp outcome(:same, _beam_error), do: :raised

  defp outcome({:skipped, reason}, _beam_result), do: reason

  defp outcome({:different, _beam, _js}, _beam_result), do: :different

  defp only_filter(nil), do: fn _function -> true end

  defp only_filter(only), do: &(&1 in only)

  defp validate_compiler!(opts, modes) do
    case Keyword.get(opts, :compiler, :bytecode) do
      :bytecode ->
        :ok

      :ir ->
        if Enum.any?(modes, &(&1[:pausable] != nil)) do
          raise ArgumentError, ":pausable can't be given with compiler: :ir"
        end

        if Keyword.has_key?(opts, :families) do
          raise ArgumentError, ":families can't be given with compiler: :ir"
        end

      other ->
        raise ArgumentError, ":compiler must be :bytecode or :ir, got: #{inspect(other)}"
    end
  end

  # An Erlang module has no IR.
  defp validate_has_ir!(:bytecode, _beam_file), do: :ok

  defp validate_has_ir!(:ir, beam_file) do
    if not MapSet.member?(beam_file.exports, {:__info__, 1}) do
      raise ArgumentError,
            "compiler: :ir takes only Elixir modules, got: #{inspect(beam_file.module)}"
    end

    :ok
  end

  # Checked against all the exports, so a mistyped entry raises rather than quietly running less.
  # module_info/0,1 never run, so naming one raises too.
  defp validate_only!(nil, _beam_file), do: :ok

  defp validate_only!(only, beam_file), do: validate_functions!(only, ":only entries", beam_file)

  # Every override is checked, also one of a function :only leaves out or the run skips, so a bad
  # one raises the same way whichever functions run.
  defp validate_args!(args, beam_file) do
    validate_functions!(Map.keys(args), ":args keys", beam_file)

    for {{_name, arity} = function, arg_lists} <- args,
        bad_args = Enum.find(arg_lists, &(length(&1) != arity)) do
      raise ArgumentError,
            "the :args of #{format_function(function)} hold #{inspect(bad_args)}, " <>
              "which isn't #{arity} args"
    end

    :ok
  end

  defp validate_functions!(functions, what, beam_file) do
    case Enum.reject(
           functions,
           &(MapSet.member?(beam_file.exports, &1) and not match?({:module_info, _arity}, &1))
         ) do
      [] ->
        :ok

      unknown ->
        raise ArgumentError,
              "the #{what} #{inspect(unknown)} aren't exports of #{inspect(beam_file.module)} " <>
                "other than module_info/0,1"
    end
  end

  # The returned message when compiling the function alone raises UnsupportedError, else nil.
  # A local call to an absent function goes through the module global, so the function compiles
  # alone.
  defp compile_error(beam_file, function, families) do
    Bytecode.compile(%{beam_file | functions: [function]}, families)
    nil
  rescue
    error in UnsupportedError -> {:cant_compile, Exception.message(error)}
  end

  # The local functions an instruction refers to, as a {module, name, arity} tuple anywhere in it:
  # local calls, and later local funs. External calls are {:extfunc, module, name, arity}, and
  # count when they call the module's own function, since they reach it through the module global.
  defp local_refs(term, module, targets) do
    term
    |> collect_local_refs(module, targets, [])
    |> Enum.reverse()
    |> Enum.uniq()
  end

  defp collect_local_refs({module, name, arity}, module, {own, _exported}, acc)
       when is_atom(name) and is_integer(arity) do
    if MapSet.member?(own, {name, arity}), do: [{name, arity} | acc], else: acc
  end

  defp collect_local_refs({:extfunc, module, name, arity}, module, {_own, exported}, acc) do
    if MapSet.member?(exported, {name, arity}), do: [{name, arity} | acc], else: acc
  end

  # A literal is data, so a {module, name, arity} tuple in it refers to nothing.
  defp collect_local_refs({:literal, _term}, _module, _targets, acc), do: acc

  defp collect_local_refs(term, module, targets, acc) when is_tuple(term),
    do: collect_local_refs(Tuple.to_list(term), module, targets, acc)

  defp collect_local_refs([head | tail], module, targets, acc),
    do: collect_local_refs(tail, module, targets, collect_local_refs(head, module, targets, acc))

  defp collect_local_refs(_term, _module, _targets, acc), do: acc

  # Skips every function that refers to a skipped one, until no more get skipped.
  defp close_skipped(skipped, deps) do
    newly_skipped =
      for {function, refs} <- deps,
          not Map.has_key?(skipped, function),
          ref = Enum.find(refs, &Map.has_key?(skipped, &1)),
          into: %{},
          do: {function, {:calls, ref}}

    if newly_skipped == %{},
      do: skipped,
      else: close_skipped(Map.merge(skipped, newly_skipped), deps)
  end

  defp function_calls({name, _arity} = function, generated_args, extra_args_by_function) do
    extra_args = Map.get(extra_args_by_function, function, [])

    case {generated_args, extra_args} do
      {{:ok, args}, _extra_args} ->
        {:ok, calls_of(name, args ++ extra_args)}

      {{:unsupported, _form}, [_arg | _args]} ->
        {:ok, calls_of(name, extra_args)}

      {{:unsupported, form}, []} ->
        {:unsupported, form}
    end
  end

  defp calls_of(name, args_lists) do
    args_lists
    |> Enum.uniq()
    |> Enum.map(&{name, &1})
  end

  # Runs each call in its own process, killed past the time or heap limit. Returns the calls that
  # finished, their results and the dropped calls.
  defp run_beam_limited(module, calls) do
    call_opts = [
      timeout: @beam_timeout,
      max_heap_words: @beam_max_heap_words,
      missing_modules: MissingModuleHandler.new_table()
    ]

    {finished, limited} =
      Enum.reduce(calls, {[], []}, fn call, {finished, limited} ->
        case BytecodeRunner.run_beam_call(module, call, call_opts) do
          {:ok, result} -> {[{call, result} | finished], limited}
          :beam_limit -> {finished, [call | limited]}
        end
      end)

    {beam_calls, beam_results} =
      finished
      |> Enum.reverse()
      |> Enum.unzip()

    {beam_calls, beam_results, Enum.reverse(limited)}
  end

  defp call_function({call, _beam, _js}), do: function_of(call)

  defp function_of({name, args}), do: {name, length(args)}

  defp format_differences(differences) do
    differences
    |> Enum.take(@max_reported_differences)
    |> Enum.map_join(fn {{name, args}, beam, js} ->
      "\n\n  #{name}(#{Enum.map_join(args, ", ", &inspect_arg/1)})" <>
        "\n    BEAM: #{inspect_term(beam)}\n    JS:   #{inspect_term(js)}"
    end)
  end

  # In full, so the call can be pasted into :args.
  defp inspect_arg(arg), do: inspect_term(arg, limit: :infinity, printable_limit: :infinity)

  defp inspect_term(term, opts \\ []),
    do: inspect(term, [inspect_fun: &inspect_made_fun/2] ++ opts)

  # A made-up fun prints as the expression building it, so a failing call can be pasted into :args.
  # Called for each nested term too.
  defp inspect_made_fun(term, opts) do
    if MadeFun.made?(term) do
      {:arity, arity} = Function.info(term, :arity)
      outcomes = MadeFun.outcomes(term)
      outcomes_doc = Inspect.Algebra.to_doc(outcomes, opts)

      Inspect.Algebra.concat(["MadeFun.build(#{arity}, ", outcomes_doc, ")"])
    else
      Inspect.inspect(term, opts)
    end
  end

  defp format_functions(functions), do: Enum.map_join(functions, ", ", &format_function/1)

  defp format_function({name, arity}), do: "#{name}/#{arity}"
end
