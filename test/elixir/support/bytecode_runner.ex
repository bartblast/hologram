defmodule Hologram.Test.BytecodeRunner do
  @moduledoc false

  # Runs Erlang functions compiled by the bytecode compiler on the real JS runtime under node, and
  # the same functions on the BEAM, so tests can check the compiled code behaves like the original.

  import ExUnit.Assertions

  require Hologram.NativeRecord

  alias Hologram.Commons.PLT
  alias Hologram.Compiler
  alias Hologram.Compiler.BodyAtoms
  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Constant
  alias Hologram.Compiler.Bytecode.PauseTargets
  alias Hologram.Compiler.Bytecode.SharedNames
  alias Hologram.Compiler.Bytecode.UnicodeTables
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Compiler.JsCode
  alias Hologram.Compiler.PausableFunctions
  alias Hologram.Compiler.UnicodeLiterals
  alias Hologram.NativeRecord
  alias Hologram.Test.Differential
  alias Hologram.Test.MadeFun
  alias Hologram.Test.MissingModuleHandler
  alias Hologram.Test.NodeRunner

  @root Path.expand("../../..", __DIR__)

  @erlang_js_dir Path.join([@root, "assets", "js", "erlang"])

  @result_marker "BYTECODE_RUNNER_RESULT "

  @default_timeout 30_000

  @js_term_types %{
    "anonymous_function" => :anonymous_function,
    "native_record" => :native_record,
    "pid" => :pid,
    "port" => :port,
    "reference" => :reference
  }

  @ordering_terms [
    -5,
    -1,
    0,
    1,
    5,
    6,
    9_007_199_254_740_990,
    9_007_199_254_740_991,
    9_007_199_254_740_992,
    9_007_199_254_740_993,
    -9_007_199_254_740_991,
    -9_007_199_254_740_992,
    -9_007_199_254_740_993,
    0.0,
    -0.0,
    1.0,
    5.5,
    -5.5,
    9_007_199_254_740_992.0,
    :a,
    :b,
    {1}
  ]

  @type call :: {atom, [term | {:js, String.t()}]}

  # The value of the :pausable option of run_js/4.
  @type pausable :: :all | :listed | [mfa]

  # Compiled other modules: each one's JS with short names for what it uses from the runtime, those
  # names, the atoms that only its function bodies name, the functions the modules import or call
  # without defining them, the main module of the runs when it was given, with its skipped functions,
  # the :pausable option the modules were compiled with and the pausable set it gave, the ported
  # functions left out of their JS, which are left out of the main module's too, and the JS that
  # registers the field names of their struct types.
  @type prepared_other_modules :: %{
          body_atoms: [String.t()],
          imports: [mfa],
          js: [String.t()],
          main: BeamFile.t() | nil,
          names: MapSet.t(SharedNames.name()),
          pausable: pausable,
          pausable_mfas: MapSet.t(PausableFunctions.pausable()),
          ported: [mfa],
          skip: MapSet.t({atom, arity}),
          struct_fields_js: String.t()
        }

  @type result :: {:ok, term} | {:error, atom, term}

  @type js_result :: result | {:crash, String.t()} | {:missing, mfa}

  @type result_with_stacktrace :: {:ok, term} | {:error, atom, term, Exception.stacktrace()}

  @type js_result_with_stacktrace ::
          result_with_stacktrace | {:crash, String.t()} | {:missing, mfa}

  @doc """
  Whether the given script, minified by esbuild, defines the given function from its bytecode with the
  given function of the interpreter, like `"defineErlangFunction"`.

  The code of a module calls the interpreter's function by a short name its bundle declares, and keeps
  the module's name in a variable. esbuild renames both, and writes the module's name in place of its
  variable when it's used only once.
  """
  @spec defined_in_minified?(String.t(), String.t(), module, atom | String.t(), arity) :: boolean
  def defined_in_minified?(js, define, module, function, arity) do
    args = ~s'"#{function}",#{arity},'

    # What calls the interpreter's function: its short name, or its full name in code rendered
    # another way, like a hand port's.
    short_names =
      ~r/[{,]#{define}:([\w$]+)[,}]/
      |> Regex.scan(js, capture: :all_but_first)
      |> Enum.map(fn [short_name] -> "(?<![\\w$.])" <> Regex.escape(short_name) end)

    callees = Enum.join(["\\.#{define}" | short_names], "|")

    # The module's code ends with its IIFE, as another module can use the same variable name. esbuild
    # can join the IIFEs of modules with commas, so what follows the call isn't always a semicolon.
    code_by_name =
      Regex.scan(~r/\blet ([\w$]+)="#{Regex.escape("#{module}")}"[,;](.*?)\}\)\(\)/s, js,
        capture: :all_but_first
      )

    calls? = fn code, module_js ->
      code =~ Regex.compile!("(?:#{callees})" <> Regex.escape("(#{module_js},#{args}"))
    end

    calls?.(js, ~s'"#{module}"') or
      Enum.any?(code_by_name, fn [name, code] -> calls?.(code, name) end)
  end

  @doc """
  Compiles Erlang module source, with its own -module and -export, to a BEAM binary, with extra
  `:compile` options like `:debug_info`.
  """
  @spec compile_erlang(String.t(), [term]) :: binary
  def compile_erlang(source, options \\ []) do
    forms =
      source
      |> String.to_charlist()
      |> :merl.quote()

    case :compile.noenv_forms(forms, [:binary | options]) do
      {:ok, _module, binary} -> binary
      {:ok, _module, binary, _warnings} -> binary
    end
  end

  @doc """
  Decodes a call's result from the JSON the JS side made of it (see `resultJson` in
  bytecode_runner.mjs). JSON that isn't a result Elixir can read gives a crash, like a JS exception
  does.
  """
  @spec decode_js_result(String.t()) :: js_result_with_stacktrace
  def decode_js_result(json) do
    decode_result(json)
  rescue
    error -> {:crash, "undecodable result: " <> Exception.message(error)}
  end

  @doc """
  Returns the absolute file URL of the file at the given path in the repo, for JS to import it by.
  """
  @spec import_url(String.t()) :: String.t()
  def import_url(path_in_root) do
    # The URL is absolute, since a path relative to the script breaks when the tmp dir goes through
    # a symlink (node resolves the script's real path). Path.expand/1 gives forward slashes, also
    # on Windows, where the URL needs a third slash before the drive letter. Every character but
    # the unreserved ones and the path and drive separators is escaped, so a # or ? in the path
    # isn't read as a fragment or query.
    path =
      @root
      |> Path.join(path_in_root)
      |> URI.encode(&(URI.char_unreserved?(&1) or &1 in ~c"/:"))

    if String.starts_with?(path, "/"), do: "file://" <> path, else: "file:///" <> path
  end

  @doc """
  Returns the keys of the instructions the module's functions use, without module_info/0,1:
  the opcode, or `{opcode, name}` for named instructions like `{:test, :is_list, ...}`.
  """
  @spec instruction_keys(binary | BeamFile.t()) :: MapSet.t(atom | {atom, atom})
  def instruction_keys(binary_or_beam_file) do
    for function <- without_module_info(beam_file(binary_or_beam_file)).functions,
        instruction <- function.body,
        into: MapSet.new(),
        do: instruction_key(instruction)
  end

  @doc """
  Compiles the module with the bytecode compiler, runs the calls on the JS runtime under node
  and returns one result per call:

    * `{:ok, term}`
    * `{:error, kind, value}` - a raised term
    * `{:missing, {module, function, arity}}` - the call reached a function the BEAM has and the
      client lacks: one the module imports, or a local one the module doesn't define, like a
      function the BEAM implements in C
    * `{:crash, "Name: message"}` - any other JS exception, which leaves the later calls running

  What the BEAM has decides the expected result, not what the client runtime does today: a
  function the BEAM has and the client lacks isn't ported yet, so it gives missing, while a call
  to a function the module imports and the BEAM lacks raises undef like on the BEAM, also when
  the client or the BEAM lacks its whole module. An arg is any term
  `Hologram.Compiler.Bytecode.Constant.encode/1` takes, external funs included, a fun built by
  `Hologram.Test.MadeFun.build/2`, also inside a list, tuple or map, or `{:js, expression}` for
  pids, ports, refs and other local funs. Pids, ports, refs and funs come back as
  `{:js_term, type, inspect_text}`. A failed node run raises with node's output, without its
  result lines and shortened, and a run past the timeout kills node and raises. Each call starts
  with an empty mailbox and an empty process dictionary. Options:

    * `:families` - the instruction families to compile with (default:
      `Hologram.Compiler.Bytecode.families/0`)
    * `:functions`, `:skip` - the options of `Hologram.Compiler.Bytecode.compile/3` for the main
      module (default: compile all functions, skip none). A function returning a promise, like one
      of `:setup_js`, crashes its call
    * `:drops_frames?` - the option of `Hologram.Compiler.Bytecode.compile/3`, for the main module
      and the other modules (default: `false`)
    * `:stacktraces?` - the option of `Hologram.Compiler.Bytecode.compile/3`, for the main module
      and the other modules (default: `true`). `:stacktraces` turns on the runtime's own
    * `:other_modules` - BEAM binaries, or read BEAM files, of modules the main module calls,
      compiled with the same families and put before the main module's JS (default: none)
    * `:prepared_other_modules` - what `prepare_other_modules/2` gives for the other modules and the
      run's `:families`, in place of `:other_modules`. The ported and pausable functions it was given
      count as given in `:ported` and `:pausable`. Raises together with `:drops_frames?`,
      `:other_modules`, `:pausable`, `:ported`, `:stacktraces?` or `:waiting_ports`. With modules
      prepared for a main module, raises when the run has another one or skips other functions of it.
      With modules prepared without one, raises when a prepared module imports, even without a call
      left to it, a pausable function of the main module or the one of made-up funs that it was
      compiled without knowing to be pausable, as with `:all`. A list given to
      `prepare_other_modules/2` can name the main module's functions, and then such calls work
      (default: none)
    * `:ported` - `{module, function, arity}` functions of the main module and the other modules to
      leave out of their compiled JS, so the runtime's hand ports of them run, as in a build. The
      ones of the main module count as given in `:skip` too. With `:prepared_other_modules`, give
      them to `prepare_other_modules/2` instead (default: none)
    * `:waiting_ports` - the option of `Hologram.Compiler.Bytecode.compile/3`, for the main module
      and the other modules, as a list, also for the `:listed` ones of `:pausable`. The run's
      `:setup_js` has to define them, with `Interpreter.defineWaitingPort`
      or `Interpreter.defineAskingPort`. A port of one of the
      run's own modules has to be given in `:ported` too (default: the ones of a build)
    * `:setup_js` - JS statements run after the module's JS and before the calls (default: none)
    * `:stacktraces` - whether client stacktraces are on, from before the modules' JS, as an app
      sets them (default: `false`)
    * `:js_args` - whether a `{:js, expression}` arg is JS, or a plain tuple like any other term
      (default: `true`)
    * `:pausable` - the functions to compile as pausable (default: `:listed`):

        * `:listed` - the ones a build would (see `Hologram.Compiler.PausableFunctions`), worked out
          from the run's modules alone, so hand ports of a build count as compiled: the compiled
          functions that can pause, and the called ones that neither the run nor the BEAM has, which
          are missing ones. A function that only `:setup_js` defines has to be in `:ported` or
          `:waiting_ports`, or it counts as missing
        * `:all` - every compiled function of the run's modules, the one of made-up funs included,
          except the ones that can't be: skipped functions and table lookups
        * a list of `{module, function, arity}` - the ones of `:listed` and these

      A call to a pausable function runs as a process, which starts at the function's entry. A call
      whose process is left waiting, for no promise and with no timer pending, crashes. With
      `:prepared_other_modules`, give it to `prepare_other_modules/2` instead
    * `:module_info?` - whether to compile the main module's module_info/0,1 too, with the info they
      answer from (default: `false`)
    * `:missing` - more `{module, function, arity}` functions the client lacks, stubbed like the
      ones the module refers to, for calls that reach them dynamically (default: none)
    * `:timeout` - the milliseconds the node run may take (default: 30 000)
  """
  @spec run_js(binary | BeamFile.t(), [call], Path.t(), keyword) :: [js_result]
  def run_js(binary_or_beam_file, calls, tmp_dir, opts \\ []) do
    binary_or_beam_file
    |> run_js_with_stacktrace(calls, tmp_dir, opts)
    |> Enum.map(&without_stacktrace/1)
  end

  @doc """
  Like `run_js/4`, with a stacktrace in each error result: `{:error, kind, value, stacktrace}`. It
  holds only the top frame, with the error_info map as its only location, or nothing when the
  error has no frame. The frame is `{nil, nil, nil, location}` when it names no function. With
  stacktraces off that's the case for the raises the compiler emits itself, like a failed match,
  case or if, a missing map key or a non-finite float result, and for a call to erlang:error that
  isn't in compiled code, such as one through apply.
  """
  @spec run_js_with_stacktrace(binary | BeamFile.t(), [call], Path.t(), keyword) ::
          [js_result_with_stacktrace]
  def run_js_with_stacktrace(binary_or_beam_file, calls, tmp_dir, opts \\ []) do
    pausables = [Keyword.get(opts, :pausable, :listed)]
    [results] = run_passes(binary_or_beam_file, calls, tmp_dir, opts, pausables)
    results
  end

  # Runs the calls once for each given value of the :pausable option, in one node process, with the
  # modules compiled again in between, and returns the results of each run. A run after the first
  # finds what :setup_js and the earlier calls left behind. Prepared modules bring their own pausable
  # set, so the values don't count with them.
  defp run_passes(binary_or_beam_file, calls, tmp_dir, opts, pausables) do
    # Checked before node starts, since a bad timeout would leave node running.
    timeout = timeout!(opts)
    validate_prepared_other_modules!(opts)

    read_beam_file = beam_file(binary_or_beam_file)

    beam_file =
      if opts[:module_info?], do: read_beam_file, else: without_module_info(read_beam_file)

    other_beam_files =
      opts
      |> Keyword.get(:other_modules, [])
      |> Enum.map(&without_module_info(beam_file(&1)))

    made_fun? = Enum.any?(calls, fn {_name, args} -> holds_made_fun?(args) end)

    other_imports =
      case opts[:prepared_other_modules] do
        nil -> imports(other_beam_files)
        prepared -> prepared.imports
      end

    imports = imports([beam_file]) ++ other_imports ++ Keyword.get(opts, :missing, [])

    script_path = Path.join(tmp_dir, "run.mjs")

    File.write!(
      script_path,
      script_js(
        beam_file.module,
        Enum.map(pausables, &modules_js(beam_file, other_beam_files, made_fun?, opts, &1)),
        Keyword.get(opts, :stacktraces, false),
        Keyword.get(opts, :setup_js, ""),
        Enum.split_with(imports, &beam_has_function?/1),
        calls,
        Keyword.get(opts, :js_args, true)
      )
    )

    {output, status} =
      NodeRunner.run([script_path], tmp_dir, "running #{inspect(beam_file.module)}", timeout)

    if status != 0 do
      raise "node failed with exit status #{status}. #{output_info(output)}"
    end

    results =
      for line <- output_lines(output),
          String.starts_with?(line, @result_marker),
          do: decode_js_result(String.replace_prefix(line, @result_marker, ""))

    call_count = length(calls)
    result_count = call_count * length(pausables)

    if length(results) != result_count do
      raise "expected #{result_count} results from node, got #{length(results)}. " <>
              output_info(output)
    end

    for {_pausable, index} <- Enum.with_index(pausables),
        do: Enum.slice(results, index * call_count, call_count)
  end

  defp output_lines(output), do: String.split(output, ["\r\n", "\n"])

  # Node's output for a failure message. The result lines are left out, since a run can have tens of
  # thousands of them, and the cause can be a line anywhere between them.
  defp output_info(output) do
    {result_lines, other_lines} =
      output
      |> output_lines()
      |> Enum.split_with(&String.starts_with?(&1, @result_marker))

    other_output = Enum.join(other_lines, "\n")

    "Output without its #{length(result_lines)} result lines:\n" <>
      NodeRunner.shorten_output(other_output)
  end

  # The prepared JS is compiled without these options, or with the ported functions it was prepared
  # with, so it would quietly ignore them.
  defp validate_prepared_other_modules!(opts) do
    if opts[:prepared_other_modules] do
      given =
        Enum.filter(
          [:drops_frames?, :other_modules, :pausable, :ported, :stacktraces?, :waiting_ports],
          &Keyword.has_key?(opts, &1)
        )

      if given != [] do
        raise ArgumentError,
              ":prepared_other_modules can't be given together with " <>
                Enum.map_join(given, ", ", &inspect/1)
      end
    end

    :ok
  end

  # The JS of every module of a run, all compiled with one pausable set, since a module enters or
  # calls another one's function by it. As in a build, one block declares the names the modules share.
  # It's in braces with the modules, since a run can hold the code of more than one pass.
  defp modules_js(beam_file, other_beam_files, made_fun?, opts, pausable) do
    families = Keyword.get(opts, :families, Bytecode.families())
    prepared = opts[:prepared_other_modules]
    ported = if prepared, do: prepared.ported, else: Keyword.get(opts, :ported, [])

    skip = MapSet.union(opts[:skip] || MapSet.new(), ported_functions(ported, beam_file))
    opts = Keyword.merge(opts, ported: ported, skip: skip)

    made_fun_beam_files = if made_fun?, do: [made_fun_beam_file()], else: []
    own_beam_files = [beam_file | made_fun_beam_files]

    pausable_mfas =
      if prepared,
        do: pausable_mfas_with_prepared(prepared, own_beam_files, opts),
        else: pausable_mfas(pausable, own_beam_files ++ other_beam_files, opts)

    waiting_ports =
      opts
      |> waiting_ports()
      |> MapSet.new()

    other_opts = [
      {:pausable_mfas, pausable_mfas},
      {:waiting_ports, waiting_ports}
      | Keyword.take(opts, [:drops_frames?, :stacktraces?])
    ]

    main_opts = other_opts ++ Keyword.take(opts, [:functions, :skip])

    # The module of made-up funs is compiled with the real families whatever :families says, since
    # it isn't under test. Its imports get no stubs, so they don't change what the tested module
    # sees.
    made_fun_js =
      Enum.map(
        made_fun_beam_files,
        &Bytecode.compile(&1, Bytecode.families(), other_opts)
      )

    main_js = Bytecode.compile(beam_file, families, main_opts)

    {own_js, own_names} =
      made_fun_js
      |> Enum.concat([main_js])
      |> extract_shared_names()

    {other_js, other_names, other_body_atoms, other_struct_fields_js} =
      case prepared do
        nil ->
          {js, names, body_atoms} =
            other_beam_files
            |> Enum.map(&other_module_js(&1, families, ported, other_opts))
            |> join_other_modules()

          {js, names, body_atoms, struct_fields_js(other_beam_files)}

        prepared ->
          {prepared.js, prepared.names, prepared.body_atoms, prepared.struct_fields_js}
      end

    js = declare_shared_names(own_js ++ other_js, MapSet.union(own_names, other_names))

    Enum.join(
      [
        "{",
        register_atoms_js(body_atoms(own_js, own_names) ++ other_body_atoms),
        struct_fields_js([beam_file]),
        other_struct_fields_js,
        js,
        "}"
      ],
      "\n"
    )
  end

  # The atoms that the function bodies of the modules name (see Hologram.Compiler.BodyAtoms). The
  # declarations of the shared names hold the names of the modules they call.
  defp body_atoms(extracted_js, names) do
    extracted_js
    |> declare_shared_names(names)
    |> BodyAtoms.list()
  end

  # A run has no page bundle, which would register the atoms.
  defp register_atoms_js(names) do
    "Type.registerAtoms([#{Enum.map_join(names, ", ", &JsCode.encode_as_string/1)}]);"
  end

  # As a bundle registers them. A module that is only a binary, not loaded in the VM or on its code
  # path, registers nothing, since the names are read from the loaded module.
  defp struct_fields_js(beam_files) do
    modules =
      for beam_file <- beam_files,
          Enum.any?(beam_file.functions, &(&1.name == :__struct__ and &1.arity == 0)),
          do: beam_file.module

    JsCode.encode_struct_fields_registration(modules)
  end

  # The JS of one of the other modules with short names for what it uses from the runtime, those names,
  # and the atoms that only its function bodies name. Most runs have the same OTP modules, so it's
  # kept for the later runs of the VM. An entry is never replaced with another value, since that
  # starts a garbage collection of every process: what's kept depends only on the key, so processes
  # that compile a module at the same time put equal values.
  defp other_module_js(%BeamFile{md5: nil} = beam_file, families, ported, opts),
    do: compile_other_module(beam_file, families, ported, opts)

  defp other_module_js(beam_file, families, ported, opts) do
    module_opts = Keyword.update!(opts, :pausable_mfas, &named_pausable_mfas(&1, beam_file))
    key = other_module_key(beam_file, families, ported_functions(ported, beam_file), module_opts)

    case :persistent_term.get(key, nil) do
      nil ->
        result = compile_other_module(beam_file, families, ported, module_opts)
        :persistent_term.put(key, result)
        result

      result ->
        result
    end
  end

  defp compile_other_module(beam_file, families, ported, opts) do
    module_js =
      Bytecode.compile(beam_file, families, [{:skip, ported_functions(ported, beam_file)} | opts])

    {js, names} = extract_shared_names([module_js])

    {js, names, body_atoms(js, names)}
  end

  # The BEAM file is hashed as given, since one whose functions were cut out, as OtpModules does, has
  # the MD5 of the whole module. Only tells BEAM files apart, it isn't used for security.
  # sobelow_skip ["Crypto.WeakHash"]
  defp other_module_key(beam_file, families, skip, opts) do
    beam_file_hash =
      beam_file
      |> :erlang.term_to_binary([:deterministic])
      |> :erlang.md5()

    {__MODULE__, :other_module_js, beam_file.module, beam_file.md5, beam_file_hash, families,
     skip, Enum.sort(opts)}
  end

  # The functions of the pausable set that the module defines or refers to, the only ones its JS
  # depends on. The whole set differs from run to run.
  defp named_pausable_mfas(pausable_mfas, beam_file) do
    if MapSet.size(pausable_mfas) == 0 do
      pausable_mfas
    else
      own_mfas = Enum.map(beam_file.functions, &{beam_file.module, &1.name, &1.arity})

      beam_file.functions
      |> Enum.reduce(own_mfas ++ beam_file.imports, &named_mfas(&1.body, &2))
      |> Enum.flat_map(&[&1, {:call_ext, &1}])
      |> Enum.filter(&MapSet.member?(pausable_mfas, &1))
      |> MapSet.new()
    end
  end

  # Every {module, name, arity} in the instructions, also in a literal, where it may be only data: one
  # too many only makes a run compile the module again.
  defp named_mfas({:extfunc, module, name, arity}, acc), do: [{module, name, arity} | acc]

  defp named_mfas({module, name, arity} = mfa, acc)
       when is_atom(module) and is_atom(name) and is_integer(arity),
       do: [mfa | acc]

  defp named_mfas(term, acc) when is_tuple(term), do: named_mfas(Tuple.to_list(term), acc)

  defp named_mfas([head | tail], acc), do: named_mfas(tail, named_mfas(head, acc))

  defp named_mfas(_term, acc), do: acc

  defp join_other_modules(results) do
    names =
      Enum.reduce(results, MapSet.new(), fn {_js, names, _atoms}, acc ->
        MapSet.union(acc, names)
      end)

    body_atoms =
      results
      |> Enum.flat_map(fn {_js, _names, body_atoms} -> body_atoms end)
      |> Enum.uniq()
      |> Enum.sort()

    {Enum.flat_map(results, fn {js, _names, _body_atoms} -> js end), names, body_atoms}
  end

  defp ported_functions(ported, %BeamFile{module: module}) do
    for {^module, name, arity} <- ported, into: MapSet.new(), do: {name, arity}
  end

  @doc """
  Does the part of a `run_js/4` run that depends only on its `:other_modules`, when it has no
  `:drops_frames?`, `:stacktraces?` or `:waiting_ports` option, for the `:prepared_other_modules`
  option of several runs with the same modules. Options:

    * `:families` - the instruction families to compile with, the same as the runs' (default:
      `Hologram.Compiler.Bytecode.families/0`)
    * `:main` - the main module of the runs, as a BEAM binary or a read BEAM file. Which functions can
      pause depends on it too, so `:listed` needs it. The pausable set is worked out once, over it, the
      module of made-up funs and the other modules, and the runs use it as it is (default: none)
    * `:skip` - the `:skip` option of the runs, with `:main` (default: skip none)
    * `:ported` - the ported functions of the runs, as in the `:ported` option of `run_js/4`, the ones
      of their main modules included (default: none)
    * `:pausable` - the pausable functions of the runs, as in the `:pausable` option of `run_js/4`
      (default: `:listed`). Without `:main`, `:all` makes the functions of each run's main module
      pausable too, and a list has to include the ones of the main modules that can pause only
      through the other modules, and the ones that the other modules call
  """
  @spec prepare_other_modules([BeamFile.t()], keyword) :: prepared_other_modules
  def prepare_other_modules(beam_files, opts \\ []) do
    opts =
      Keyword.validate!(opts,
        families: Bytecode.families(),
        main: nil,
        pausable: :listed,
        ported: [],
        skip: MapSet.new()
      )

    if opts[:pausable] == :listed and opts[:main] == nil do
      raise ArgumentError,
            "modules can't be prepared with pausable: :listed without :main, since which " <>
              "functions can pause depends on the main module too"
    end

    own_beam_files = Enum.map(beam_files, &without_module_info/1)
    main = if opts[:main], do: without_module_info(beam_file(opts[:main]))

    skip =
      if main,
        do: MapSet.union(opts[:skip], ported_functions(opts[:ported], main)),
        else: MapSet.new()

    # A run adds the module of made-up funs when an arg holds one. No module calls it by name, so
    # having it here changes nothing for a run without one.
    main_beam_files = if main, do: [main, made_fun_beam_file()], else: []

    pausable_mfas =
      pausable_mfas(opts[:pausable], main_beam_files ++ own_beam_files,
        ported: opts[:ported],
        skip: skip
      )

    {js, names, body_atoms} =
      own_beam_files
      |> Enum.map(
        &compile_other_module(&1, opts[:families], opts[:ported], pausable_mfas: pausable_mfas)
      )
      |> join_other_modules()

    %{
      body_atoms: body_atoms,
      imports: imports(own_beam_files),
      js: js,
      main: main,
      names: names,
      pausable: opts[:pausable],
      pausable_mfas: pausable_mfas,
      ported: opts[:ported],
      skip: skip,
      struct_fields_js: struct_fields_js(own_beam_files)
    }
  end

  # The pausable set of a run with prepared modules: the one they were compiled with, and, when they
  # were prepared without the main module, the run's own functions. A prepared module that names an own
  # function missing from the first set would call it as a plain one.
  defp pausable_mfas_with_prepared(%{main: nil} = prepared, own_beam_files, opts) do
    pausable_mfas =
      prepared.pausable
      |> pausable_mfas(own_beam_files, opts)
      |> MapSet.union(prepared.pausable_mfas)

    unknown =
      prepared.imports
      |> Enum.filter(&(&1 in pausable_mfas and &1 not in prepared.pausable_mfas))
      |> Enum.uniq()

    if unknown != [] do
      raise ArgumentError,
            "the prepared modules were compiled without knowing that these functions they name are " <>
              "pausable: " <>
              Enum.map_join(unknown, ", ", fn {module, name, arity} ->
                Exception.format_mfa(module, name, arity)
              end)
    end

    pausable_mfas
  end

  defp pausable_mfas_with_prepared(prepared, [beam_file | _made_fun_beam_files], opts) do
    if without_module_info(beam_file) != prepared.main do
      raise ArgumentError,
            "the modules were prepared for another main module than #{inspect(beam_file.module)} " <>
              "as it's given to the run: #{inspect(prepared.main.module)}"
    end

    if opts[:skip] != prepared.skip do
      raise ArgumentError,
            "the modules were prepared for a main module with other skipped functions: " <>
              "#{inspect(Enum.sort(prepared.skip))}, and not #{inspect(Enum.sort(opts[:skip]))}"
    end

    prepared.pausable_mfas
  end

  defp pausable_mfas(mfas, beam_files, opts) when is_list(mfas) do
    :listed
    |> pausable_mfas(beam_files, opts)
    |> MapSet.union(MapSet.new(mfas))
  end

  defp pausable_mfas(:listed, [], _opts), do: MapSet.new()

  defp pausable_mfas(:listed, beam_files, opts) do
    infos = pausable_infos(beam_files, opts)
    plt = PLT.start(items: Map.to_list(infos))
    listed = PausableFunctions.list(plt, waiting_ports(opts))
    PLT.stop(plt)

    all = pausable_mfas(:all, beam_files, opts)

    # A listed function that no module of the run defines is a missing one, which has an entry of its
    # own.
    MapSet.filter(listed, fn
      {:call_ext, _mfa} ->
        true

      {module, name, arity} = mfa ->
        MapSet.member?(all, mfa) or not is_map_key(infos[module].pause_targets, {name, arity})
    end)
  end

  # A skipped or ported function is a JS port, which isn't pausable. Skipped functions are ones of the
  # first module, the main one.
  defp pausable_mfas(:all, beam_files, opts) do
    skipped =
      Enum.map(opts[:skip] || [], fn {name, arity} -> {hd(beam_files).module, name, arity} end) ++
        Keyword.get(opts, :ported, [])

    for %BeamFile{module: module} = beam_file <- beam_files,
        lookups = UnicodeTables.lookups(beam_file),
        %{name: name, arity: arity} <- beam_file.functions,
        mfa = {module, name, arity},
        mfa not in skipped,
        not :erlang.is_builtin(module, name, arity),
        not MapSet.member?(lookups, {name, arity}),
        into: MapSet.new(),
        do: mfa
  end

  # The parts of the modules' infos (see Hologram.Compiler.CompiledErlang.info/3) that
  # Hologram.Compiler.PausableFunctions needs, for the modules of the run and the ones they call. The
  # infos can't be read, since a module of the run can have no BEAM file on the disk, or have only some
  # of its functions in the run.
  defp pausable_infos([main_beam_file | other_beam_files], opts) do
    ported = Keyword.get(opts, :ported, [])

    own_infos =
      Map.new(other_beam_files, &{&1.module, pausable_info(&1, ported_functions(ported, &1))})

    main_info = pausable_info(main_beam_file, opts[:skip] || MapSet.new())
    infos = Map.put(own_infos, main_beam_file.module, main_info)

    called =
      for {_module, info} <- infos,
          {_function, calls} <- info.compiled,
          {_module, _name, _arity} = mfa <- calls,
          uniq: true,
          do: mfa

    hand_ported = ported ++ waiting_ports(opts)

    # A called function that isn't in the run and isn't missing counts as not compiled.
    Enum.reduce(called, infos, fn {module, name, arity} = mfa, infos ->
      info = infos[module] || empty_pausable_info()
      function = {name, arity}

      if not is_map_key(info.compiled, function) and
           (mfa in hand_ported or beam_has_function?(mfa)) do
        Map.put(infos, module, %{info | skipped: MapSet.put(info.skipped, function)})
      else
        Map.put(infos, module, info)
      end
    end)
  end

  # A function that isn't compiled has no targets in a build.
  defp pausable_info(beam_file, skipped) do
    calls =
      beam_file
      |> Bytecode.list_calls()
      |> Map.reject(fn {_function, calls} -> calls == :unsupported end)

    not_compiled =
      for %{name: name, arity: arity} <- beam_file.functions,
          not is_map_key(calls, {name, arity}),
          into: skipped,
          do: {name, arity}

    pause_targets =
      beam_file
      |> PauseTargets.list()
      |> Map.drop(MapSet.to_list(not_compiled))

    %{
      compiled: calls,
      exports: beam_file.exports,
      pause_targets: pause_targets,
      skipped: not_compiled
    }
  end

  defp empty_pausable_info do
    %{
      compiled: %{},
      exports: MapSet.new(),
      pause_targets: %{},
      skipped: MapSet.new()
    }
  end

  @doc """
  Returns the options that make `run_js/4` run the given OTP modules compiled from their BEAM files,
  with their hand ports.
  """
  @spec otp_module_opts([module]) :: keyword
  def otp_module_opts(modules) do
    other_modules =
      for module <- modules do
        {^module, binary, _file} = :code.get_object_code(module)
        binary
      end

    ported =
      for module <- modules,
          {name, arity} <- CompiledErlang.hand_ported_functions(module, @erlang_js_dir),
          do: {module, name, arity}

    [other_modules: other_modules, ported: ported]
  end

  @doc """
  Returns the `:setup_js` that gives the client a second thread, for calls that act on processes of
  another thread. The page stands in for the thread, as for a worker that couldn't start, and
  reaches its processes with messages, as ones of a worker. `bytecode_runner_js:pick_other_thread/0`
  has the next spawned process start there. The last call has to be one of
  `bytecode_runner_js:close_other_thread/0`, or the run ends only after 30 seconds.
  """
  @spec other_thread_js() :: String.t()
  def other_thread_js do
    # The runner waits for messages only while a timer is pending, and node exits only without open
    # ports.
    """
    const {default: Threads} = await import("#{import_url("assets/js/erts/threads.mjs")}");
    const {port1, port2} = new MessageChannel();

    ERTS.threads = Threads;
    Threads.slotStates.set(1, "adopted");
    Threads.connect(0, 1, port1);
    Threads.connect(1, 0, port2);

    const pending = setTimeout(() => port1.close(), 30_000);

    Interpreter.defineErlangFunction("bytecode_runner_js", "pick_other_thread", 0, () => {
      Threads.nextSpawnSlot = 1;
      return Type.atom("ok");
    });

    Interpreter.defineErlangFunction("bytecode_runner_js", "close_other_thread", 0, () => {
      clearTimeout(pending);
      port1.close();
      return Type.atom("ok");
    });
    """
  end

  @doc """
  Returns the `:setup_js` that puts the files of the directory at the given path, relative to the
  working directory, into the client's file system, at the same relative path, for calls that read
  them on both sides. The client's directories above it have nothing else in them. They're the files
  the directory has when the run starts.
  """
  @spec files_js(Path.t()) :: String.t()
  def files_js(dir) do
    """
    const {installOpfsWithDirectory} = await import("#{import_url("test/javascript/support/opfs.mjs")}");
    installOpfsWithDirectory(#{Jason.encode!(Path.expand(dir))}, #{Jason.encode!(dir)});
    """
  end

  @doc """
  Returns the `:setup_js` that defines `bytecode_runner_js:frames/0`, which returns a
  `{function, line}` for each visible call stack frame of the module, newest first. The run needs
  `stacktraces: true` too.
  """
  @spec frames_js(module) :: String.t()
  def frames_js(module) do
    """
    const {default: CallStack} = await import("#{import_url("assets/js/erts/call_stack.mjs")}");

    Interpreter.defineErlangFunction("bytecode_runner_js", "frames", 0, () => {
      const frames = [];
      let frame;

      while ((frame = CallStack.pop()) !== undefined) frames.push(frame);
      frames.toReversed().forEach((frame) => CallStack.push(frame));

      return Type.list(
        frames
          .filter((frame) => frame.module === "#{module}" && !frame.hidden)
          .map((frame) => Type.tuple([Type.atom(frame.function), Type.integer(frame.line)])),
      );
    });
    """
  end

  @doc """
  Returns the `:setup_js` that lets the client load the given BEAM binaries at run time. The compiler
  that turns a BEAM file into JS doesn't run on the client yet (TODO: use it, in #3297), so the files
  are compiled here and the code table finds the JS of a file by its bytes. A file that isn't among them
  crashes the call. As the table requires, all the functions of a module are pausable and drop their
  frames. Options:

    * `:pausable_mfas` - functions of other modules that calls can pause in (default: none)
    * `:stacktraces?` - the option of `Hologram.Compiler.Bytecode.compile/3` (default: `true`)
  """
  @spec loadable_modules_js([binary], keyword) :: String.t()
  def loadable_modules_js(binaries, opts \\ []) do
    entries_js =
      Enum.map_join(binaries, ",\n", fn binary ->
        "[#{Jason.encode!(Base.encode64(binary))}, #{loadable_module_js(binary, opts)}]"
      end)

    """
    {
      const compiledModules = new Map([#{entries_js}]);

      ERTS.codeLoader.compileModule = (beam) => {
        const key = Buffer.from(Bitstring.toBytes(beam)).toString("base64");

        if (!compiledModules.has(key)) {
          throw new Error("the BEAM file isn't among the loadable modules of the run");
        }

        return compiledModules.get(key);
      };
    }
    """
  end

  # The {define, onLoad} object of the code table's compileModule(). The on_load instruction starts the
  # function that the BEAM runs when it loads the module, and does nothing itself.
  defp loadable_module_js(binary, opts) do
    read_beam_file = BeamFile.read(binary)
    on_load = Enum.find(read_beam_file.functions, &(:on_load in &1.body))
    functions = Enum.map(read_beam_file.functions, &%{&1 | body: List.delete(&1.body, :on_load)})

    beam_file = %{read_beam_file | functions: functions}
    own_mfas = pausable_mfas(:all, [beam_file], [])
    outside_mfas = MapSet.new(opts[:pausable_mfas] || [])

    {js, names} =
      beam_file
      |> Bytecode.compile(Bytecode.families(),
        drops_frames?: true,
        pausable_mfas: MapSet.union(own_mfas, outside_mfas),
        stacktraces?: Keyword.get(opts, :stacktraces?, true)
      )
      |> SharedNames.extract()

    on_load_name = if on_load, do: Atom.to_string(on_load.name)

    """
    {
      onLoad: #{Jason.encode!(on_load_name)},
      define: (Interpreter) => {
        #{register_atoms_js(body_atoms([js], names))}
        #{struct_fields_js([beam_file])}
        #{declare_shared_names([js], names)}
      },
    }
    """
  end

  @doc """
  Returns the `:setup_js` that keeps what the calls print to the browser console, and defines
  `bytecode_runner_js:printed/0`, which returns it as a list of `{console_method, text}`.
  """
  @spec console_js() :: String.t()
  def console_js do
    """
    const printed = [];

    for (const method of ["debug", "error", "info", "warn"]) {
      console[method] = (text) => printed.push([method, text]);
    }

    Interpreter.defineErlangFunction("bytecode_runner_js", "printed", 0, () =>
      Type.list(
        printed.map(([method, text]) =>
          Type.tuple([Type.atom(method), Type.bitstring(text)]),
        ),
      ),
    );
    """
  end

  @doc """
  Returns the JS that registers the hand ports of Elixir functions, as the runtime and the error
  bundle do, for the `:setup_js` option. Without it the runner has only the Erlang ports. The functions have to be left
  out of the compiled modules with `:ported`.
  """
  @spec ported_functions_js() :: String.t()
  def ported_functions_js do
    ported_functions =
      Compiler.render_ported_functions(
        Compiler.list_runtime_ported_mfas([]) ++ CallGraph.error_manually_ported_elixir_mfas(),
        import_url("assets/js")
      )

    # The setup JS isn't at the top level of the runner's script, where the import statements would be.
    dynamic_imports =
      String.replace(
        ported_functions.import_statements,
        ~r/^import \* as (\w+) from ("[^"]+");$/m,
        "const \\1 = await import(\\2);"
      )

    """
    const {default: PortedFunctions} = await import("#{import_url("assets/js/ported_functions.mjs")}");
    #{dynamic_imports}
    PortedFunctions.entries = #{ported_functions.entries};
    PortedFunctions.define();
    """
  end

  @doc """
  Loads the BEAM binary and applies each call, returning one result per call: `{:ok, term}` or
  `{:error, kind, reason}`. A module already loaded with this code, like an OTP module from its
  own BEAM file, isn't loaded again. Each call runs in its own process, so it starts with an empty
  mailbox, and an exit signal that ends it comes back as `{:error, :exit, reason}`. A call past the
  timeout, or killed, raises. Options:

    * `:other_modules` - BEAM binaries of modules the main module calls, loaded before it
      (default: none)
    * `:timeout` - the milliseconds each call may take (default: 30 000)
  """
  @spec run_beam(binary, [{atom, [term]}], keyword) :: [result]
  def run_beam(binary, calls, opts \\ []) do
    binary
    |> run_beam_with_stacktrace(calls, opts)
    |> Enum.map(&without_stacktrace/1)
  end

  @doc """
  Like `run_beam/3`, with the stacktrace in each error result: `{:error, kind, reason, stacktrace}`.
  The stacktrace of an exit signal is empty.
  """
  @spec run_beam_with_stacktrace(binary, [{atom, [term]}], keyword) :: [result_with_stacktrace]
  def run_beam_with_stacktrace(binary, calls, opts \\ []) do
    timeout = timeout!(opts)

    opts
    |> Keyword.get(:other_modules, [])
    |> Enum.each(&load_beam/1)

    module = load_beam(binary)

    Enum.map(calls, fn {name, args} = call ->
      case run_beam_call(module, call, timeout: timeout) do
        {:ok, result} ->
          result

        {:beam_limit, :timeout} ->
          raise "#{Exception.format_mfa(module, name, args)} didn't finish on the BEAM in " <>
                  "#{timeout} ms"

        {:beam_limit, :killed} ->
          raise "#{Exception.format_mfa(module, name, args)} was killed on the BEAM"
      end
    end)
  end

  @doc """
  Applies the call to the loaded module in a process of its own, so it starts with an empty mailbox
  and leaves no message in the caller's. Returns `{:ok, result}`, with the result as in
  `run_beam_with_stacktrace/3`, `{:beam_limit, :timeout}` when the call ran past the timeout, or
  `{:beam_limit, :killed}` when it was killed, by the heap limit or by a `:kill` signal, which give
  the same exit reason. Options:

    * `:timeout` - the milliseconds the call may take (default: 30 000)
    * `:max_heap_words` - the words the process's heap may grow to (default: no limit)
    * `:missing_modules` - a table from `Hologram.Test.MissingModuleHandler.new_table/0`, for many
      calls that may reach modules that don't exist (default: none)
  """
  @spec run_beam_call(module, {atom, [term]}, keyword) ::
          {:ok, result_with_stacktrace} | {:beam_limit, :timeout | :killed}
  # The worker waits for the go-ahead until its guard is up, so it never runs without one, and
  # exits when it never gets one, like when the caller dies before the guard starts. That exit
  # holds the ref, so a call that never started counts as past the limit, not as its own exit.
  # The worker times its own run, so a result the caller reads late still counts as past the limit
  # when the run took longer, like when the caller paused after the go-ahead.
  def run_beam_call(module, {name, args}, opts \\ []) do
    timeout = timeout!(opts)
    parent = self()
    ref = make_ref()

    {pid, monitor} =
      :erlang.spawn_opt(
        fn ->
          receive do
            ^ref ->
              if table = opts[:missing_modules], do: MissingModuleHandler.install(table)
              started_at = System.monotonic_time(:millisecond)
              result = apply_call(module, name, args)
              send(parent, {ref, result, System.monotonic_time(:millisecond) - started_at})
          after
            timeout -> exit({ref, :not_started})
          end
        end,
        [:monitor | heap_limit_opts(opts[:max_heap_words])]
      )

    guard = guard_worker(parent, pid)
    send(pid, ref)

    try do
      await_beam_call(pid, monitor, ref, timeout)
    after
      Process.exit(guard, :kill)
    end
  end

  defp heap_limit_opts(nil), do: []

  defp heap_limit_opts(words),
    do: [max_heap_size: %{size: words, kill: true, error_logger: false}]

  # Kills the worker when the caller exits before the time limit, like a test killed at its
  # timeout, since the worker isn't linked to it.
  defp guard_worker(caller, worker) do
    spawn(fn ->
      caller_monitor = Process.monitor(caller)

      receive do
        {:DOWN, ^caller_monitor, :process, ^caller, _reason} -> Process.exit(worker, :kill)
      end
    end)
  end

  defp await_beam_call(pid, monitor, ref, timeout) do
    receive do
      {^ref, _result, run_time} when run_time > timeout ->
        Process.demonitor(monitor, [:flush])
        {:beam_limit, :timeout}

      {^ref, result, _run_time} ->
        Process.demonitor(monitor, [:flush])
        {:ok, result}

      {:DOWN, ^monitor, :process, ^pid, :killed} ->
        {:beam_limit, :killed}

      {:DOWN, ^monitor, :process, ^pid, {^ref, :not_started}} ->
        {:beam_limit, :timeout}

      # An exit signal, like from exit(self(), reason), which the call can't catch.
      {:DOWN, ^monitor, :process, ^pid, reason} ->
        {:ok, {:error, :exit, reason, []}}
    after
      timeout ->
        Process.exit(pid, :kill)

        receive do
          {:DOWN, ^monitor, :process, ^pid, _reason} -> :ok
        end

        # The result can arrive between the timeout and the kill.
        receive do
          {^ref, _result, _run_time} -> :ok
        after
          0 -> :ok
        end

        {:beam_limit, :timeout}
    end
  end

  defp apply_call(module, name, args) do
    {:ok, apply(module, name, args)}
  catch
    kind, reason -> {:error, kind, reason, __STACKTRACE__}
  end

  # The upper bound is the longest wait receive ... after allows.
  defp timeout!(opts) do
    timeout = Keyword.get(opts, :timeout, @default_timeout)

    if !is_integer(timeout) or timeout <= 0 or timeout > 4_294_967_295 do
      raise ArgumentError,
            ":timeout must be a positive number of milliseconds up to 4294967295, " <>
              "got: #{inspect(timeout)}"
    end

    timeout
  end

  @doc """
  Compiles the Erlang source once, runs the calls on the BEAM and on the JS runtime, and asserts
  each call gives the same result by a strict `Hologram.Test.Differential.compare/3`: equal
  values, or errors with the same kind, reason and error_info map of the top stacktrace frame, and
  a function_clause error raised by the same function. A call that reached a function missing on
  the client fails too, so a test can't pass without running its calls.

  The calls run twice on the JS runtime: with the pausable functions of a build, `:listed`, then with
  the ones of the `:pausable` option (default: `:all`). The second run is left out with
  `pausable: :listed`. With `:prepared_other_modules` the calls run once, with the pausable functions
  they were prepared with.

  Takes the options of `run_js/4`, and passes `:other_modules` and `:timeout` to `run_beam/3` too.
  Also:

    * `:beam_results` - a map of calls to the values they return, `{:ok, term}`, that stand in
      for the BEAM's, for calls whose results differ between the BEAM's JITs (default: none)
  """
  @spec assert_runs_like_beam(String.t(), [{atom, [term]}], Path.t(), keyword) :: :ok
  def assert_runs_like_beam(source, calls, tmp_dir, opts \\ []) do
    binary = compile_erlang(source)
    overrides = Keyword.get(opts, :beam_results, %{})

    beam_results =
      binary
      |> run_beam_with_stacktrace(calls, Keyword.take(opts, [:other_modules, :timeout]))
      |> Enum.zip_with(calls, fn beam_result, call -> Map.get(overrides, call, beam_result) end)

    pausables =
      case opts[:prepared_other_modules] do
        nil -> Enum.uniq([:listed, Keyword.get(opts, :pausable, :all)])
        prepared -> [prepared.pausable]
      end

    binary
    |> run_passes(calls, tmp_dir, opts, pausables)
    |> Enum.zip(pausables)
    |> Enum.each(fn {js_results, pausable} ->
      assert_same_results(calls, beam_results, js_results, "JS#{pausable_label(pausable)}")
    end)
  end

  @doc """
  Returns the text that tells a run with the given value of the `:pausable` option from one with the
  default in a failure message, with a space before it, or nothing for the default.
  """
  @spec pausable_label(pausable) :: String.t()
  def pausable_label(:all), do: " as pausable code"

  def pausable_label(:listed), do: ""

  def pausable_label(mfas) when is_list(mfas), do: " with more pausable functions"

  defp assert_same_results(calls, beam_results, js_results, label) do
    [calls, beam_results, js_results]
    |> Enum.zip()
    |> Enum.each(fn {call, beam_result, js_result} ->
      # Checked before comparing, since compare/3 matches a missing function with a BEAM undef.
      if match?({:missing, _mfa}, js_result) do
        flunk("#{inspect(call)} didn't run on #{label}: #{inspect(js_result)}")
      end

      case Differential.compare(beam_result, js_result, strict: true) do
        :same ->
          :ok

        {:different, beam, js} ->
          flunk(
            "#{inspect(call)} gave #{inspect(js)} on #{label} and #{inspect(beam)} on the BEAM"
          )
      end
    end)
  end

  @doc """
  Returns the calls that test functions comparing their arg exactly with an atom, `[]`, or a small
  tuple like `{:num, 0}`, `{:num, 9_007_199_254_740_992}`, `{:ok, nil}`, `{:ok, []}`, `{}` or
  `{127, 0, 0, 1}`: each 1-arity function with each of these terms and with terms that differ from
  them slightly, like a float in place of the integer or one element more.
  """
  # One of the terms is an improper list on purpose.
  @dialyzer {:no_improper_lists, exact_constant_calls: 1}
  @spec exact_constant_calls([atom]) :: [call]
  def exact_constant_calls(names) do
    second_elements = [
      0,
      0.0,
      -0.0,
      1,
      9_007_199_254_740_991,
      9_007_199_254_740_992,
      9_007_199_254_740_993,
      -9_007_199_254_740_991,
      -9_007_199_254_740_992,
      -9_007_199_254_740_993,
      9_007_199_254_740_992.0,
      nil,
      [],
      [0],
      {},
      "nil",
      %{}
    ]

    tuples = for tag <- [:num, :ok], element <- second_elements, do: {tag, element}

    others = [
      {},
      {:num},
      {:ok},
      {:num, 0, 0},
      {:ok, nil, nil},
      {:ok, [], []},
      {0, :num},
      {127, 0, 0, 1},
      {128, 0, 0, 1},
      {127, 1, 0, 1},
      {127, 0, 1, 1},
      {127, 0, 0, 2},
      {127, 0, 0},
      {127, 0, 0, 1, 0},
      [],
      [:num, 0],
      [:ok, nil],
      [:ok | nil],
      :a,
      :b,
      :num,
      :ok,
      nil,
      "a",
      "",
      %{},
      %{a: 1},
      0,
      1,
      1.0,
      9_007_199_254_740_992
    ]

    for name <- names, term <- tuples ++ others, do: {name, [term]}
  end

  @doc """
  Returns the calls that test functions comparing their args by order: each 2-arity function with
  every pair of the sample terms, and each 1-arity function with every one of them. The terms are
  small integers, integers at and past both safe limits, floats, atoms and a tuple.
  """
  @spec ordering_calls([atom], [atom]) :: [call]
  def ordering_calls(binary_names, unary_names) do
    pairs = for left <- @ordering_terms, right <- @ordering_terms, do: [left, right]

    for(name <- binary_names, args <- pairs, do: {name, args}) ++
      for name <- unary_names, term <- @ordering_terms, do: {name, [term]}
  end

  @doc """
  Loads the BEAM binary and returns its module. A module whose loaded code is this binary is left
  as it is, and one whose BEAM file on the code path is this binary is loaded from there, so its
  on_load function runs at most once. A preloaded module, like `:erlang`, can't be loaded again, and
  its running code can have another md5 than its BEAM file, so it's left as it is when the binary is
  the one `:code.get_object_code/1` gives. Reloading a sticky module, like an OTP one, fails, so this
  raises for other code of a sticky module.
  """
  @spec load_beam(binary) :: module
  def load_beam(binary) do
    {:ok, {module, md5}} = :beam_lib.md5(binary)

    cond do
      :code.is_loaded(module) != false and module.module_info(:md5) == md5 ->
        :ok

      :code.is_loaded(module) == false and code_path_md5(module) == md5 ->
        {:module, ^module} = Code.ensure_loaded(module)

      preloaded_object_code?(module, binary) ->
        :ok

      true ->
        load_other_code(module, binary)
    end

    module
  end

  defp code_path_md5(module) do
    with path when is_list(path) <- :code.which(module),
         {:ok, {^module, md5}} <- :beam_lib.md5(path) do
      md5
    else
      _not_found -> nil
    end
  end

  defp preloaded_object_code?(module, binary) do
    :code.which(module) == :preloaded and
      match?({^module, ^binary, _file}, :code.get_object_code(module))
  end

  defp load_other_code(module, binary) do
    # The VM reports a module as sticky only once it's loaded, so it's loaded from the code path
    # first.
    Code.ensure_loaded(module)

    if :code.is_sticky(module) do
      raise ArgumentError, "can't load other code for the sticky module #{inspect(module)}"
    end

    {:module, ^module} = :code.load_binary(module, ~c"nofile", binary)
  end

  defp without_stacktrace({:error, kind, reason, _stacktrace}), do: {:error, kind, reason}

  defp without_stacktrace(result), do: result

  defp imports(beam_files), do: Enum.flat_map(beam_files, &(&1.imports ++ absent_local_calls(&1)))

  # The local functions the module's instructions refer to and the module doesn't define, as
  # {module, name, arity} anywhere in an instruction outside a literal. The compiled code calls
  # them through the module global, like the functions the BEAM implements in C.
  defp absent_local_calls(%BeamFile{module: module, functions: functions}) do
    # A function the BEAM implements in C keeps its BEAM stub body, which the compiler drops.
    defined =
      for function <- functions,
          not :erlang.is_builtin(module, function.name, function.arity),
          into: MapSet.new(),
          do: {function.name, function.arity}

    functions
    |> Enum.flat_map(&local_refs(&1.body, module, []))
    |> Enum.reject(fn {_module, name, arity} -> MapSet.member?(defined, {name, arity}) end)
    |> Enum.uniq()
  end

  defp local_refs({module, name, arity} = ref, module, acc)
       when is_atom(name) and is_integer(arity),
       do: [ref | acc]

  # A literal is data, so a {module, name, arity} tuple in it refers to nothing.
  defp local_refs({:literal, _term}, _module, acc), do: acc

  defp local_refs(term, module, acc) when is_tuple(term),
    do: local_refs(Tuple.to_list(term), module, acc)

  defp local_refs([head | tail], module, acc),
    do: local_refs(tail, module, local_refs(head, module, acc))

  defp local_refs(_term, _module, acc), do: acc

  @doc """
  Whether the function is the Erlang stub of a NIF, whose body the BEAM replaces with C code.
  """
  @spec nif?(map) :: boolean
  def nif?(function), do: :nif_start in function.body

  defp beam_has_function?({module, name, arity}) do
    cond do
      :erlang.is_builtin(module, name, arity) ->
        true

      :code.is_loaded(module) ->
        function_exported?(module, name, arity) or nif_loaded?(module, name, arity)

      true ->
        {name, arity} in unloaded_exports(module)
    end
  end

  # A NIF is often not exported, and then only its own module calls it.
  defp nif_loaded?(module, name, arity), do: {name, arity} in module.module_info(:nifs)

  # Read from the module's BEAM file, so checking an import loads no module into the VM.
  defp unloaded_exports(module) do
    with path when is_list(path) <- :code.which(module),
         {:ok, {^module, [exports: exports]}} <- :beam_lib.chunks(path, [:exports]) do
      exports
    else
      _not_found -> []
    end
  end

  defp beam_file(%BeamFile{} = beam_file), do: beam_file

  defp beam_file(binary) when is_binary(binary), do: BeamFile.read(binary)

  # The JS of each module with short names, and the names of all of them.
  defp extract_shared_names(modules_js) do
    {extracted_js, names} =
      modules_js
      |> Enum.map(&SharedNames.extract/1)
      |> Enum.unzip()

    {extracted_js, Enum.reduce(names, MapSet.new(), &MapSet.union/2)}
  end

  # The given JS of modules after the declarations of the names they share, as a build puts it in a
  # bundle (see Hologram.Compiler.Bytecode.SharedNames).
  defp declare_shared_names(extracted_js, names) do
    Enum.join([SharedNames.declarations_js(names) | extracted_js], "\n")
  end

  defp without_module_info(beam_file) do
    module_info? = &(&1 in [{:module_info, 0}, {:module_info, 1}])

    %{
      beam_file
      | exports: MapSet.reject(beam_file.exports, module_info?),
        functions: Enum.reject(beam_file.functions, &module_info?.({&1.name, &1.arity}))
    }
  end

  defp instruction_key(opcode) when is_atom(opcode), do: opcode

  defp instruction_key(instruction) do
    opcode = elem(instruction, 0)
    name = if tuple_size(instruction) > 1, do: elem(instruction, 1)

    if is_atom(name) and name != nil, do: {opcode, name}, else: opcode
  end

  defp script_js(
         module,
         [first_modules_js | later_modules_js],
         stacktraces?,
         setup_js,
         {stubbed_imports, absent_imports},
         calls,
         js_args?
       ) do
    calls_js =
      Enum.map_join(calls, ",\n", fn {name, args} ->
        args_js = Enum.map_join(args, ", ", &arg_js(&1, js_args?))
        "  [#{Jason.encode!(Atom.to_string(name))}, [#{args_js}]]"
      end)

    run_js = "await runCalls(#{Jason.encode!(Atom.to_string(module))}, calls());"

    # The args are made again for each run, since a fun in them holds a function of the run's code.
    # console.error and console.warn write to stdout too, since the scheduler reports each failed
    # process with the first and a spawn on another node warns with the second, and a write to stderr
    # can land inside a long result line that's still being written.
    """
    import Bitstring from "#{import_url("assets/js/bitstring.mjs")}";
    import ERTS from "#{import_url("assets/js/erts.mjs")}";
    import HologramBoxedError from "#{import_url("assets/js/errors/boxed_error.mjs")}";
    import Interpreter from "#{import_url("assets/js/interpreter.mjs")}";
    import Scheduler from "#{import_url("assets/js/erts/scheduler.mjs")}";
    import Type from "#{import_url("assets/js/type.mjs")}";
    import {defineRuntimeGlobals} from "#{import_url("test/javascript/support/runtime_globals.mjs")}";
    import {defineAskingPorts, defineWaitingPorts, installMissingImportStubs, runCalls} from "#{import_url("test/javascript/support/bytecode_runner.mjs")}";

    console.error = console.log;
    console.warn = console.log;

    defineRuntimeGlobals();
    ERTS.pcre2Version = #{Jason.encode!(:re.version())};
    defineWaitingPorts(#{Jason.encode!(Enum.map(CallGraph.waiting_ported_mfas(), &mfa_json/1))});
    defineAskingPorts(#{Jason.encode!(Enum.map(CallGraph.asking_ported_mfas(), &mfa_json/1))});
    ERTS.unicodeLiterals = #{UnicodeLiterals.js()};
    globalThis.Hologram.config.stacktraces = #{stacktraces?};

    #{first_modules_js}
    #{register_atoms_js(BodyAtoms.list(setup_js))}
    #{setup_js}
    installMissingImportStubs(
      #{Jason.encode!(Enum.map(stubbed_imports, &mfa_json/1))},
      #{Jason.encode!(Enum.map(absent_imports, &mfa_json/1))}
    );

    const calls = () => [
    #{calls_js}
    ];

    #{run_js}
    #{Enum.map_join(later_modules_js, "\n", &"#{&1}\n#{run_js}")}
    """
  end

  defp mfa_json({module, name, arity}), do: [Atom.to_string(module), Atom.to_string(name), arity]

  defp arg_js({:js, expression}, true), do: expression

  defp arg_js(term, _js_args?), do: term_js(term)

  # Constant.encode/1 raises on a local fun wherever it is in a term, so a term holding a made-up
  # fun is walked here down to the fun, and the rest of it is left to Constant.encode/1.
  defp term_js(term) do
    cond do
      MadeFun.made?(term) -> made_fun_js(term)
      holds_made_fun?(term) -> container_js(term)
      true -> Constant.encode(term)
    end
  end

  defp made_fun_js(fun) do
    {:arity, arity} = Function.info(fun, :arity)
    outcomes_js = term_js(MadeFun.outcomes(fun))

    ~s/#{JsCode.encode_as_class_name(MadeFun)}["build\/2"](#{Constant.encode(arity)}, #{outcomes_js})/
  end

  defp container_js(term) when is_tuple(term) do
    "Type.tuple([#{terms_js(Tuple.to_list(term))}])"
  end

  defp container_js(term) when is_list(term) do
    type = if List.improper?(term), do: "improperList", else: "list"

    "Type.#{type}([#{terms_js(list_parts(term))}])"
  end

  defp container_js(term) when is_map(term) do
    pairs_js =
      term
      |> :maps.to_list()
      |> Enum.sort()
      |> Enum.map_join(", ", fn {key, value} -> "[#{term_js(key)}, #{term_js(value)}]" end)

    "Type.map([#{pairs_js}])"
  end

  defp terms_js(terms), do: Enum.map_join(terms, ", ", &term_js/1)

  defp holds_made_fun?(term) when is_tuple(term), do: holds_made_fun?(Tuple.to_list(term))

  defp holds_made_fun?(term) when is_list(term) do
    term
    |> list_parts()
    |> Enum.any?(&holds_made_fun?/1)
  end

  defp holds_made_fun?(term) when is_map(term), do: holds_made_fun?(:maps.to_list(term))

  defp holds_made_fun?(term), do: MadeFun.made?(term)

  # The list's elements, with an improper tail as the last one.
  defp list_parts([head | tail]) when is_list(tail), do: [head | list_parts(tail)]

  defp list_parts([head | tail]), do: [head, tail]

  defp list_parts([]), do: []

  defp made_fun_beam_file do
    {MadeFun, binary, _file} = :code.get_object_code(MadeFun)

    binary
    |> beam_file()
    |> without_module_info()
  end

  defp decode_result(json) do
    case Jason.decode!(json) do
      %{"ok" => term} ->
        {:ok, decode_term(term)}

      %{"error" => %{"kind" => kind, "value" => value, "topFrame" => top_frame}} ->
        {:error, decode_term(kind), decode_term(value), decode_stacktrace(top_frame)}

      %{"missing" => [module, name, arity]} ->
        {:missing, {decode_term(%{"atom" => module}), decode_term(%{"atom" => name}), arity}}

      %{"crash" => message} ->
        {:crash, message}
    end
  end

  defp decode_stacktrace(nil), do: []

  defp decode_stacktrace(%{"errorInfo" => error_info} = frame) do
    location = if error_info, do: [error_info: decode_term(error_info)], else: []

    [
      {decode_term(frame["module"]), decode_term(frame["function"]),
       decode_term(frame["arityOrArgs"]), location}
    ]
  end

  # Test-only: atoms come from our own test modules.
  # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
  defp decode_term(%{"atom" => name}), do: String.to_atom(name)

  defp decode_term(%{"integer" => digits}), do: String.to_integer(digits)

  defp decode_term(%{"float" => hex}) do
    <<float::float-64>> = Base.decode16!(hex, case: :lower)
    float
  end

  # The last byte is zero-padded when the bit count isn't a multiple of 8.
  defp decode_term(%{"bitstring" => hex, "bitCount" => bit_count}) do
    <<bits::bitstring-size(^bit_count), _padding::bitstring>> = Base.decode16!(hex, case: :lower)
    bits
  end

  defp decode_term(%{"list" => items, "tail" => nil}), do: Enum.map(items, &decode_term/1)

  defp decode_term(%{"list" => items, "tail" => tail}) do
    items
    |> Enum.map(&decode_term/1)
    |> Enum.reverse()
    |> Enum.reduce(decode_term(tail), &[&1 | &2])
  end

  defp decode_term(%{"tuple" => items}) do
    items
    |> Enum.map(&decode_term/1)
    |> List.to_tuple()
  end

  defp decode_term(%{"map" => entries}),
    do: Map.new(entries, fn [key, value] -> {decode_term(key), decode_term(value)} end)

  if NativeRecord.supported?() do
    defp decode_term(%{"native_record" => record}) do
      %{"module" => encoded_module, "name" => encoded_name} = record
      module = decode_term(encoded_module)
      name = decode_term(encoded_name)

      pairs =
        Enum.map(record["fields"], fn [field, value] ->
          {decode_term(field), decode_term(value)}
        end)

      NativeRecord.from_parts(module, name, record["isExported"], pairs)
    end
  else
    defp decode_term(%{"native_record" => %{"text" => text}}),
      do: {:js_term, :native_record, text}
  end

  defp decode_term(%{"js_term" => type, "text" => text}),
    do: {:js_term, Map.fetch!(@js_term_types, type), text}

  defp waiting_ports(opts),
    do: Keyword.get_lazy(opts, :waiting_ports, &CallGraph.waitable_ported_mfas/0)
end
