defmodule Hologram.Compiler.CompiledErlang do
  @moduledoc """
  Decides which functions of an Erlang module are compiled from the module's BEAM file (see
  `Hologram.Compiler.Bytecode`).

  Every function is compiled, unless:

    1. it has a hand port in the module's file in the Erlang JS dir, which is used instead (see
       `hand_ported_functions/2`),
    2. it's implemented in C, or there is no BEAM code for it: the module has no BEAM file or
       doesn't define the function,
    3. the bytecode compiler can't compile it yet.

  The table lookups of `:unicode_util` are compiled to calls on a JS class that answers from the
  browser's Unicode data and the server's answers it needs on top (see
  `Hologram.Compiler.Bytecode.UnicodeTables`).

  A function that is neither compiled nor hand-ported raises on the client when it's called.

  An Elixir module can be compiled the same way. Its hand-written functions are the ones in
  `Hologram.Compiler.CallGraph.manually_ported_elixir_mfas/0` (see `info/3`).

  The functions are compiled from the module's BEAM with the defaults and the validation options of
  server-only attributes hidden and, for a protocol, its dispatcher pruned (see `beam_file/2`).
  """

  alias Hologram.Commons.TaskUtils
  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.Bytecode.LambdaMatching
  alias Hologram.Compiler.Bytecode.PauseTargets
  alias Hologram.Compiler.Bytecode.ProtocolDispatcher
  alias Hologram.Compiler.Bytecode.ServerOnlyDefaults
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.FixedOptions
  alias Hologram.Compiler.MFARunners
  alias Hologram.Compiler.OtpBehaviours
  alias Hologram.Compiler.StringUnicode
  alias Hologram.Compiler.UnicodeDifferences
  alias Hologram.Compiler.UnicodeRuns
  alias Hologram.NativeRecord
  alias Hologram.Reflection
  alias Hologram.Regex, as: HologramRegex

  @compiler_modules [
    __MODULE__,
    Bytecode,
    BeamFile,
    Bytecode.Blocks,
    Bytecode.CallGroups,
    Bytecode.Constant,
    Context,
    Bytecode.ErlangForms,
    Bytecode.ErrorInfoFormatters,
    Bytecode.ExactComparisons,
    Bytecode.FrameSizes,
    Bytecode.GuardChecks,
    Bytecode.Instructions.Binaries,
    Bytecode.Instructions.Calls,
    Bytecode.Instructions.Collections,
    Bytecode.Instructions.Exceptions,
    Bytecode.Instructions.Funs,
    Bytecode.Instructions.Moves,
    Bytecode.Instructions.Receives,
    Bytecode.Instructions.Records,
    Bytecode.KernelSupervisor,
    LambdaMatching,
    Bytecode.NamedTargets,
    Bytecode.OptionCalls,
    Bytecode.OtpTargets,
    PauseTargets,
    ProtocolDispatcher,
    Bytecode.RegisterValues,
    Bytecode.ServerOnlyDefaults,
    Bytecode.SharedNames,
    Bytecode.SmallIntegers,
    Bytecode.UnicodeTables,
    Bytecode.UnsupportedError,
    FixedOptions,
    MFARunners,
    NativeRecord,
    HologramRegex,
    HologramRegex.AstFormat,
    HologramRegex.Parser,
    OtpBehaviours,
    StringUnicode,
    UnicodeDifferences,
    UnicodeRuns
  ]

  # The ports that stand in for functions that wait for a message, which only a build with pausable
  # execution can do. Such a build compiles the functions instead.
  # TODO: in #2304, remove these ports once pausable execution is always on.
  @ports_without_pausable_execution [{:io, :execute_request, 3}]

  # compiled maps each compiled function to what it calls or refers to, pause_targets maps each one to
  # the functions it calls, or to :pauses (see Hologram.Compiler.Bytecode.PauseTargets), skipped holds
  # every other function the module defines, records? says whether the module defines native records,
  # otp_callbacks lists the exported functions its OTP behaviours call (see
  # Hologram.Compiler.OtpBehaviours), and named_types lists the struct types its BEAM file names,
  # which its digest is worked out from (see digest/4). A manually ported function of an Elixir module
  # is in both compiled and skipped, and not in pause_targets (see info/3).
  @type info :: %{
          beam_path: charlist | nil,
          compiled: %{{atom, arity} => MapSet.t(Context.call())},
          digest: binary | :missing,
          named_types: [module],
          otp_callbacks: [{atom, arity}],
          pause_targets: %{{atom, arity} => PauseTargets.targets()},
          records?: boolean,
          skipped: MapSet.t({atom, arity})
        }

  @doc """
  Returns the BEAM file the functions of the module with the given BEAM binary are compiled from:
  the binary with the defaults and the validation options of server-only attributes hidden (see
  `Hologram.Compiler.Bytecode.ServerOnlyDefaults.hide/1`) and, for a consolidated protocol, the
  given implementations dropped from its dispatcher (see
  `Hologram.Compiler.Bytecode.ProtocolDispatcher.prune/2`), read.

  `info/3` is built from it with no implementation dropped, also for a protocol whose JS is compiled
  from a pruned BEAM. The pruned code needs no other info: the dispatcher's clauses only name the
  implementations, and the local functions it calls are compiled along with it.

  A rewritten module keeps the server's identity: the BEAM file's MD5 is the original binary's. So
  does each lambda the original makes a fun of that runs the same code there, apart from the hidden
  values it holds (see `Hologram.Compiler.Bytecode.LambdaMatching`): its funs are made with the
  index and old uniq it has in the original, and the funs the server makes of it find their code on
  the client.

  Any other lambda keeps the identity it has in the rewritten module, with that module's own MD5 as
  its new uniq (the BEAM file's `lambda_md5s`): its funs work on the client, and neither side takes
  them for funs of the server's lambda. The rewritten MD5 changes with the rewritten code, so a fun
  kept from another build never runs other code either.

  Raises `Hologram.CompileError` when the defaults and the validation options can't be hidden or the
  dispatcher can't be pruned.
  """
  @spec beam_file(binary, MapSet.t(String.t())) :: BeamFile.t()
  def beam_file(binary, dropped_impls \\ MapSet.new()) do
    rewritten =
      binary
      |> ServerOnlyDefaults.hide()
      |> ProtocolDispatcher.prune(dropped_impls)

    case rewritten do
      ^binary ->
        BeamFile.read(binary)

      rewritten ->
        rewritten
        |> BeamFile.read()
        |> keep_fun_identity(binary)
    end
  end

  @doc """
  Returns the absolute path of the given module's BEAM file, or nil when there is none.

  The file is found for a preloaded module (like `:erlang`) and a cover-compiled one too, which
  `:code.which/1` gives no path for. The path of a module that is still loaded but whose file is
  gone isn't returned.
  """
  @spec beam_path(module) :: charlist | nil
  def beam_path(module) do
    loaded_path = :code.which(module)

    if beam_file?(loaded_path) do
      expand_path(loaded_path)
    else
      code_path = :code.where_is_file(~c"#{module}.beam")
      if beam_file?(code_path), do: expand_path(code_path)
    end
  end

  @doc """
  Returns true if the function is compiled, according to its module's info (see `info/3`).

  It's true for a manually ported function of an Elixir module too, whose compiled code isn't used.
  """
  @spec compiled?(info, {atom, arity}) :: boolean
  def compiled?(info, function), do: Map.has_key?(info.compiled, function)

  @doc """
  Returns the modules that decide what is compiled, collect the calls and build the Unicode data of
  `:unicode_util`. With any of them changed, a module's info or the JS compiled from it can be
  different for the same BEAM file, so they're part of its digest.
  """
  @spec compiler_modules() :: [module]
  def compiler_modules, do: @compiler_modules

  @doc """
  Returns the consolidated BEAM files to look the given modules up in (see
  `Hologram.Reflection.list_consolidated_beams/0`), by module, or an empty map when no Elixir
  module is among them, since listing the files walks directories.
  """
  @spec consolidated_beams([module]) :: %{module => charlist}
  def consolidated_beams(modules) do
    if Enum.any?(modules, &Reflection.alias?/1) do
      Reflection.list_consolidated_beams()
    else
      %{}
    end
  end

  @doc """
  Returns the digest of everything the given module's info is built from: the path and content of
  its BEAM file, the server-only attributes of the entity types among the given named types, with
  their defaults, and the struct keys of those types (see
  `Hologram.Compiler.Bytecode.ServerOnlyDefaults.list_hidden_of_types/1`), its hand-ported
  functions, for an Elixir module the manually ported ones and whether client stacktraces are on,
  the compiler's own code, the Erlang/OTP and Elixir versions and whether pausable execution is on.
  Returns `:missing` when the module has no BEAM file.

  The BEAM file is looked up in the given consolidated ones first, as in `info/3`.

  The entity types count because the module's BEAM file doesn't change when one of their defaults
  does, or when an attribute becomes server-only or stops being so, but the code compiled from it
  does.

  The named types are the ones kept in the module's info, since listing them decodes the BEAM file's
  debug info. They needn't be checked: they depend only on the BEAM file, the compiler's code and
  the Elixir and Erlang/OTP versions, so when they're out of date, one of those has changed, and the
  digest with it.
  """
  @spec digest(module, [module], Path.t(), %{module => charlist}) :: binary | :missing
  def digest(module, named_types, erlang_js_dir, consolidated_beams \\ %{}) do
    current_digest(module, hidden_types(named_types), erlang_js_dir, consolidated_beams)
  end

  @doc """
  Returns the functions of the given module that are ported by hand in the given Erlang JS dir:
  the ones its file marks with `// Start <function>/<arity>`. The set is empty when the module
  has no file there.

  With pausable execution on, the ports used only without it are left out.

  An async version of a port (see `Hologram.Compiler.CallGraph.async_ported_erlang_mfas/0`)
  isn't a ported function of its own.
  """
  @spec hand_ported_functions(module, Path.t()) :: MapSet.t({atom, arity})
  # The names come from the port files shipped with the library, never from a request. They may not
  # exist as atoms yet, since nothing in the VM has to name a ported function.
  # sobelow_skip ["DOS.StringToAtom"]
  def hand_ported_functions(module, erlang_js_dir) do
    path = Path.join(erlang_js_dir, "#{module}.mjs")

    content =
      case File.read(path) do
        {:ok, content} -> content
        {:error, :enoent} -> ""
        {:error, reason} -> raise File.Error, reason: reason, action: "read file", path: path
      end

    ported =
      ~r/\/\/ Start (?!async )(.+?)\/(\d+)/
      |> Regex.scan(content)
      |> MapSet.new(fn [_full, name, arity] ->
        # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
        {String.to_atom(name), String.to_integer(arity)}
      end)

    MapSet.difference(ported, unused_ports(module))
  end

  @doc """
  Returns which functions of the given module are compiled, with what each of them calls, and
  which are not, along with the functions that the module's OTP behaviours call (see
  `Hologram.Compiler.OtpBehaviours`), whether the module defines native records, the struct types it
  names (see `Hologram.Compiler.Bytecode.ServerOnlyDefaults.list_named_types/1`) and the module's
  BEAM path and digest (see `digest/4`).

  The BEAM file is looked up in the given consolidated ones first (see `consolidated_beams/1`).
  During `mix compile` the consolidated files are off the code path, where only a protocol's own
  BEAM file is, whose dispatcher looks for the implementations at run time.

  A function of an Elixir module that is ported by hand (see
  `Hologram.Compiler.CallGraph.manually_ported_elixir_mfas/0`) is listed both as compiled and as
  skipped. Its calls are kept because the call graph built from the module's IR holds them too, until
  the manually ported functions are removed from it. Its JS is never compiled, so it's skipped, which
  also sends the module's own calls of it to the hand-written version, and it can't pause.

  A module with no BEAM file has no functions and names no types, and its digest is `:missing`.
  """
  @spec info(module, Path.t(), %{module => charlist}) :: info
  def info(module, erlang_js_dir, consolidated_beams \\ %{}) do
    case read_beam(module, consolidated_beams) do
      {beam_path, binary} ->
        hand_ported = hand_ported_functions(module, erlang_js_dir)
        manually_ported = manually_ported_functions(module)
        beam_file = beam_file(binary)
        named_types = ServerOnlyDefaults.list_named_types(binary)

        digest =
          build_digest(
            module,
            beam_path,
            binary,
            hidden_types(named_types),
            hand_ported,
            manually_ported
          )

        compiled =
          beam_file
          |> Bytecode.list_calls()
          |> Map.reject(fn {function, calls} ->
            calls == :unsupported or MapSet.member?(hand_ported, function)
          end)

        pause_targets =
          beam_file
          |> PauseTargets.list()
          |> Map.take(Map.keys(compiled))
          |> Map.drop(MapSet.to_list(manually_ported))

        skipped =
          for %{name: name, arity: arity} <- beam_file.functions,
              function = {name, arity},
              not Map.has_key?(compiled, function) or MapSet.member?(manually_ported, function),
              into: MapSet.new(),
              do: function

        %{
          beam_path: beam_path,
          compiled: compiled,
          digest: digest,
          named_types: named_types,
          otp_callbacks: otp_callbacks(beam_file),
          pause_targets: pause_targets,
          records?: beam_file.records != [],
          skipped: skipped
        }

      nil ->
        %{
          beam_path: nil,
          compiled: %{},
          digest: :missing,
          named_types: [],
          otp_callbacks: [],
          pause_targets: %{},
          records?: false,
          skipped: MapSet.new()
        }
    end
  end

  @doc """
  Lists the modules of the given entries whose digest isn't the one in their entry any more (see
  `digest/4`), sorted, with a consolidated protocol read from its consolidated BEAM file. An entry
  holds the digest and the named types of the module's info, or is the info itself.

  No debug info is decoded, so a module whose new BEAM file has none is listed as any other edited
  one, and `info/3` raises for it.

  The cache of the code path directories is cleared first, or a BEAM file added to one of them after
  it was cached wouldn't be found. Mix caches the directories of the dependencies.
  """
  @spec list_changed(
          %{
            module => %{optional(atom) => term, digest: binary | :missing, named_types: [module]}
          },
          Path.t()
        ) :: [module]
  def list_changed(entries, erlang_js_dir) do
    :code.clear_cache()

    consolidated_beams =
      entries
      |> Map.keys()
      |> consolidated_beams()

    # Many modules name the same types, so each type is read once.
    hidden_types_by_type =
      entries
      |> Enum.flat_map(fn {_module, entry} -> entry.named_types end)
      |> Enum.uniq()
      |> hidden_types()
      |> Map.new(fn {type, _defaults, _keys} = hidden_type -> {type, hidden_type} end)

    # Each task gets its module's hidden types only: one that captured the entries or the map would
    # copy them all.
    entries
    |> Enum.map(fn {module, %{digest: digest, named_types: named_types}} ->
      # In the order of the named types, which are sorted.
      hidden_types = Enum.flat_map(named_types, &List.wrap(hidden_types_by_type[&1]))
      {module, digest, hidden_types}
    end)
    |> TaskUtils.map_concurrently(fn {module, digest, hidden_types} ->
      new_digest = current_digest(module, hidden_types, erlang_js_dir, consolidated_beams)
      {module, new_digest != digest}
    end)
    |> Enum.filter(fn {_module, changed?} -> changed? end)
    |> Enum.map(fn {module, _changed?} -> module end)
    |> Enum.sort()
  end

  # code:where_is_file/1 can name a deleted file when the code path directory is cached.
  defp beam_file?(path), do: is_list(path) and File.regular?(path)

  # The path counts because the info holds it: an OTP upgrade can move a BEAM file without changing
  # it. The OTP version counts because OTP reads the BEAM file and says which functions are in C.
  # The Elixir version counts because Elixir's code makes the forms that the named types and the
  # hidden code come from. MD5 only tells changed inputs apart here, it isn't used for security. The
  # struct keys of the hidden types (see hidden_types/1) count too, because the rewrite hides a map
  # that has every key of the struct, and a field added to the entity type changes that without
  # changing the binary. The pausable execution setting counts because sends and receives are
  # compiled only with it on. The client stacktraces setting counts for an Elixir module, because the
  # call graph has the calls of its clause heads only with it on (see CallGraph.build_beam_module/4).
  # An Erlang module has no manually ported functions, and an Elixir one has no port file. The
  # encoding is deterministic, because a map with atom keys, like the defaults, is otherwise written
  # in an order that depends on when the VM created the atoms, so a new VM could give another digest.
  # sobelow_skip ["Crypto.WeakHash"]
  defp build_digest(module, beam_path, binary, hidden_types, hand_ported, manually_ported) do
    ported = MapSet.union(hand_ported, manually_ported)
    hidden = Enum.map(hidden_types, fn {type, defaults, _keys} -> {type, defaults} end)
    struct_keys = Enum.map(hidden_types, fn {type, _defaults, keys} -> {type, keys} end)
    compiler_digests = Enum.map(@compiler_modules, & &1.module_info(:md5))

    otp_version = {System.otp_release(), :erlang.system_info(:version)}

    clause_heads? = Reflection.alias?(module) and Hologram.client_stacktraces?()

    {beam_path, :erlang.md5(binary), hidden, struct_keys, Enum.sort(ported), compiler_digests,
     otp_version, System.version(), Hologram.pausable_execution?(), clause_heads?}
    |> :erlang.term_to_binary([:deterministic, minor_version: 2])
    |> :erlang.md5()
  end

  # The module's digest as it is now, see digest/4, with the hidden types among its named types.
  defp current_digest(module, hidden_types, erlang_js_dir, consolidated_beams) do
    case read_beam(module, consolidated_beams) do
      {beam_path, binary} ->
        build_digest(
          module,
          beam_path,
          binary,
          hidden_types,
          hand_ported_functions(module, erlang_js_dir),
          manually_ported_functions(module)
        )

      nil ->
        :missing
    end
  end

  # From a relative code path directory, a module's path is relative until the module is loaded.
  defp expand_path(path) do
    path
    |> Path.expand()
    |> String.to_charlist()
  end

  # The FunT chunk's entries are {name, total arity, label, index, num free, old uniq}, the name an
  # index into the atom table (1-based). A module that makes no funs has no FunT chunk.
  defp fun_table(binary) do
    {:ok, {_module, [{~c"FunT", fun_chunk}, {:atoms, atoms}]}} =
      :beam_lib.chunks(binary, [~c"FunT", :atoms], [:allow_missing_chunks])

    case fun_chunk do
      :missing_chunk ->
        %{}

      <<_count::32, entries::binary>> ->
        atom_table = Map.new(atoms)

        for <<name_index::32, total_arity::32, _label::32, index::32, _num_free::32,
              old_uniq::32 <- entries>>,
            into: %{},
            do: {{Map.fetch!(atom_table, name_index), total_arity}, {index, old_uniq}}
    end
  end

  # Gives the BEAM file read from a rewritten binary the original binary's MD5, and each make_fun3
  # of a lambda with the original's code the index and old uniq the lambda has in the original. The
  # other lambdas keep their own identity, with the rewritten binary's MD5. That includes one the
  # original has the code of but makes no fun of, so that it isn't in the original's fun table.
  defp keep_fun_identity(beam_file, binary) do
    original = BeamFile.read(binary)
    hidden = ServerOnlyDefaults.list_hidden(binary)
    matching = LambdaMatching.matching(original, beam_file, hidden)

    table =
      binary
      |> fun_table()
      |> Map.filter(fn {lambda, _identity} -> MapSet.member?(matching, lambda) end)

    lambda_md5s =
      for %{body: body} <- beam_file.functions,
          {:make_fun3, {_module, name, total_arity}, _index, _old_uniq, _dst, _env} <- body,
          not is_map_key(table, {name, total_arity}),
          into: %{},
          do: {{name, total_arity}, beam_file.md5}

    functions =
      Enum.map(beam_file.functions, fn function ->
        %{function | body: Enum.map(function.body, &original_fun_identity(&1, table))}
      end)

    %{beam_file | functions: functions, lambda_md5s: lambda_md5s, md5: original.md5}
  end

  # The entity types with server-only attributes among the given types, sorted, each with the
  # defaults of those attributes and its struct keys.
  defp hidden_types(types) do
    for {type, defaults} <- ServerOnlyDefaults.list_hidden_of_types(types) do
      keys =
        type.__struct__()
        |> Map.keys()
        |> Enum.sort()

      {type, defaults, keys}
    end
  end

  # The functions of the module whose JS is hand-written in the client runtime.
  defp manually_ported_functions(module) do
    for {^module, function, arity} <- CallGraph.manually_ported_elixir_mfas(),
        into: MapSet.new(),
        do: {function, arity}
  end

  defp original_fun_identity(
         {:make_fun3, {_module, name, total_arity} = mfa, own_index, own_old_uniq, dst, env},
         table
       ) do
    {index, old_uniq} = Map.get(table, {name, total_arity}, {own_index, own_old_uniq})

    {:make_fun3, mfa, index, old_uniq, dst, env}
  end

  defp original_fun_identity(instruction, _table), do: instruction

  # The functions of the module that its OTP behaviours call. Erlang takes both spellings of the
  # attribute.
  defp otp_callbacks(%BeamFile{attributes: attributes, exports: exports}) do
    behaviours =
      for {name, modules} <- attributes,
          name in [:behavior, :behaviour],
          module <- modules,
          do: module

    OtpBehaviours.callbacks(behaviours, MapSet.to_list(exports))
  end

  # The file can be deleted between finding and reading it, which makes the module a missing one.
  defp read_beam(module, consolidated_beams) do
    with path when is_list(path) <- resolve_beam_path(module, consolidated_beams),
         {:ok, binary} <- File.read(path) do
      {path, binary}
    else
      _no_beam -> nil
    end
  end

  defp resolve_beam_path(module, consolidated_beams) do
    consolidated_path = consolidated_beams[module]

    if beam_file?(consolidated_path) do
      expand_path(consolidated_path)
    else
      beam_path(module)
    end
  end

  # The ports of the module that this build doesn't use.
  defp unused_ports(module) do
    if Hologram.pausable_execution?() do
      for {^module, function, arity} <- @ports_without_pausable_execution,
          into: MapSet.new(),
          do: {function, arity}
    else
      MapSet.new()
    end
  end
end
