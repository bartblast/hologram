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

  Elixir modules are compiled the same way. Their hand-written functions are the ones in
  `Hologram.Compiler.CallGraph.manually_ported_elixir_mfas/0` (see `info/3`).

  The functions that only the server can run (see `Hologram.Compiler.ServerOnlyFunctions`) have no JS
  either, and a call to one raises an error that says so.

  The functions are compiled from the module's BEAM with the defaults and the validation options of
  server-only attributes hidden, for a protocol its dispatcher pruned and for `:logger` its calls of
  the handlers changed (see `beam_file/2`).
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
  alias Hologram.Compiler.RegexUnicode
  alias Hologram.Compiler.ServerOnlyFunctions
  alias Hologram.Compiler.StringUnicode
  alias Hologram.Compiler.UnicodeDifferences
  alias Hologram.Compiler.UnicodeRuns
  alias Hologram.NativeRecord
  alias Hologram.Policy
  alias Hologram.Reflection
  alias Hologram.Regex, as: HologramRegex

  @compiler_modules [
    __MODULE__,
    Bytecode,
    Bytecode.Atoms,
    BeamFile,
    Bytecode.Blocks,
    Bytecode.CallGroups,
    Bytecode.Constant,
    Context,
    Bytecode.ErlangForms,
    Bytecode.ErrorHandlers,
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
    LambdaMatching,
    Bytecode.LogTargets,
    Bytecode.ModuleInfoCalls,
    Bytecode.NamedTargets,
    Bytecode.OnDemandServers,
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
    HologramRegex.AutoPossessifier,
    HologramRegex.ClassFolding,
    HologramRegex.CrlfStarts,
    HologramRegex.LaterCharacter,
    HologramRegex.LookbehindCaptures,
    HologramRegex.LookbehindLengths,
    HologramRegex.MinimumLength,
    HologramRegex.NeededCharacter,
    HologramRegex.Parser,
    HologramRegex.RiskyLength,
    HologramRegex.TornStarts,
    OtpBehaviours,
    Policy,
    RegexUnicode,
    RegexUnicode.Names,
    ServerOnlyFunctions,
    StringUnicode,
    UnicodeDifferences,
    UnicodeRuns
  ]

  # The ports that stand in for functions that wait for a message, which only a build with pausable
  # execution can do. Such a build compiles the functions instead.
  # TODO: in #2305, remove these ports once pausable execution is always on.
  @ports_without_pausable_execution [{:io, :execute_request, 3}]

  # How many seconds before the clock a BEAM file's times must be for its stamp to be kept (see
  # trusted_stamp/2).
  @stamp_min_age_s 2

  # The function the BEAM calls in place of one that its module doesn't export.
  @undefined_function_handler {:"$handle_undefined_function", 2}

  # The chunks of a BEAM file that hold a term Elixir and Erlang/OTP write in an order that depends on
  # the VM (see beam_md5/1).
  @term_chunks [~c"Attr", ~c"CInf", ~c"Dbgi"]

  # OTP's function that runs the log's filters and handlers, and the client's one that logger calls
  # instead (see beam_file/2).
  @log_allowed_mfa {:logger_backend, :log_allowed, 3}
  @client_log_allowed_mfa {:hologram_logger, :log_allowed, 3}

  # What tells that a BEAM file is still the same one: its ctime, inode, mtime and size, the times in
  # POSIX seconds. Nil when nothing can (see trusted_stamp/2).
  @type beam_stamp :: {integer, non_neg_integer, integer, non_neg_integer} | nil

  # See digest/4. The functions of a module with no BEAM file are its hand ports, sorted.
  @type digest :: binary | {:missing, [{atom, arity}]}

  # What list_changed/2 needs of a module's info.
  @type entry :: %{
          optional(atom) => term,
          beam_md5: binary | nil,
          beam_stamp: beam_stamp,
          digest: digest,
          named_types: [module]
        }

  # beam_md5 is the MD5 of the BEAM file's content (see beam_md5/1), which list_changed/2 uses instead
  # of reading the file while the file's stamp is beam_stamp. Both are nil for a module with no BEAM
  # file.
  #
  # compiled maps each compiled function to what it calls or refers to, pause_targets maps each one to
  # the functions it calls, or to :pauses (see Hologram.Compiler.Bytecode.PauseTargets), skipped holds
  # every other function the module defines and every hand port, also one of a function that the
  # module doesn't define, like a helper of other ports, records? says whether the module defines
  # native records, otp_callbacks lists the exported functions OTP calls when the module runs as a
  # server, which the module doesn't have to declare (see otp_callbacks/1), named_types lists the
  # struct types its BEAM file names, which its digest is worked out from (see digest/4), and exports
  # holds all the functions the module exports. A manually ported function of an Elixir module and a
  # function that only the server can run are in both compiled and skipped, and not in pause_targets
  # (see info/3).
  #
  # unlisted? is there only in the info of an unlisted module, which lists no functions (see
  # unlisted_info/3).
  @type info :: %{
          optional(:unlisted?) => true,
          beam_md5: binary | nil,
          beam_path: charlist | nil,
          beam_stamp: beam_stamp,
          compiled: %{{atom, arity} => MapSet.t(Context.call())},
          digest: digest,
          exports: MapSet.t({atom, arity}),
          named_types: [module],
          otp_callbacks: [{atom, arity}],
          pause_targets: %{{atom, arity} => PauseTargets.targets()},
          records?: boolean,
          skipped: MapSet.t({atom, arity})
        }

  @doc """
  Returns the BEAM file the functions of the module with the given BEAM binary are compiled from:
  the binary with the defaults and the validation options of server-only attributes and the values
  policy rules compare attributes with hidden (see
  `Hologram.Compiler.Bytecode.ServerOnlyDefaults.hide/1`) and, for a consolidated protocol, the
  given implementations dropped from its dispatcher (see
  `Hologram.Compiler.Bytecode.ProtocolDispatcher.prune/2`), read.

  `info/3` is built from it with no implementation dropped, also for a protocol whose JS is compiled
  from a pruned BEAM. The pruned code needs no other info: the dispatcher's clauses only name the
  implementations, and the local functions it calls are compiled along with it.

  The `info` is the original binary's, with the same defaults, options and values hidden in its attributes
  (see `Hologram.Compiler.Bytecode.ServerOnlyDefaults.hide_attributes/2`).

  A rewritten module keeps the server's identity: the BEAM file's MD5 is the original binary's. So
  does each lambda the original makes a fun of that runs the same code there, apart
  from the hidden values it holds (see `Hologram.Compiler.Bytecode.LambdaMatching`): its funs are
  made with the index and old uniq it has in the original, and the funs the server makes of it find
  their code on the client.

  Any other lambda keeps the identity it has in the rewritten module, with that module's own MD5 as
  its new uniq (the BEAM file's `lambda_md5s`): its funs work on the client, and neither side takes
  them for funs of the server's lambda. The rewritten MD5 changes with the rewritten code, so a fun
  kept from another build never runs other code either.

  In the module `:logger`, the calls of `:logger_backend.log_allowed/3`, which runs the filters and the
  handlers, call `:hologram_logger.log_allowed/3` instead. That one hands the event to another process
  where the code can't wait.

  Raises `Hologram.CompileError` when the defaults and the validation options can't be hidden, the
  dispatcher can't be pruned or that function isn't the only one of `:logger_backend` that `:logger` calls.
  """
  @spec beam_file(binary, MapSet.t(String.t())) :: BeamFile.t()
  def beam_file(binary, dropped_impls \\ MapSet.new()) do
    rewritten =
      binary
      |> ServerOnlyDefaults.hide()
      |> ProtocolDispatcher.prune(dropped_impls)

    beam_file =
      case rewritten do
        ^binary ->
          BeamFile.read(binary)

        rewritten ->
          rewritten
          |> BeamFile.read()
          |> keep_fun_identity(binary)
      end

    attributes = ServerOnlyDefaults.hide_attributes(beam_file.info.attributes, binary)

    redirect_log_calls(%{beam_file | info: %{beam_file.info | attributes: attributes}})
  end

  @doc """
  Returns the absolute path of the given module's BEAM file, or nil when there is none.

  The file is found for a preloaded module (like `:erlang`) and a cover-compiled one too, which
  `:code.which/1` gives no path for. The path of a module that is still loaded but whose file is
  gone isn't returned.
  """
  @spec beam_path(module) :: charlist | nil
  def beam_path(module) do
    case find_beam(module, %{}) do
      {path, _stat} -> path
      nil -> nil
    end
  end

  @doc """
  Returns true if the function is compiled, according to its module's info (see `info/3`).

  It's true for a manually ported function of an Elixir module and for a function that only the server
  can run too, whose compiled code isn't used.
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
  Returns `{:missing, functions}` when the module has no BEAM file, with its hand-ported functions,
  sorted: the info lists them, so a port that's added or removed has to change the digest.

  An Elixir module's BEAM file counts without its type signatures, which aren't compiled, and
  the order its debug info is written in doesn't count. Both can change when Mix consolidates a
  protocol again with nothing edited.

  The BEAM file is looked up in the given consolidated ones first, as in `info/3`.

  The entity types count because the module's BEAM file doesn't change when one of their defaults
  does, or when an attribute becomes server-only or stops being so, but the code compiled from it
  does.

  The named types are the ones kept in the module's info, since listing them decodes the BEAM file's
  debug info. They needn't be checked: they depend only on the BEAM file, the compiler's code and
  the Elixir and Erlang/OTP versions, so when they're out of date, one of those has changed, and the
  digest with it.
  """
  @spec digest(module, [module], Path.t(), %{module => charlist}) :: digest
  def digest(module, named_types, erlang_js_dir, consolidated_beams \\ %{}) do
    clock = System.os_time(:second)
    no_entry = %{beam_md5: nil, beam_stamp: nil}
    hidden_types = hidden_types(named_types)

    {digest, _stamp} =
      current_digest(module, no_entry, hidden_types, erlang_js_dir, consolidated_beams, clock)

    digest
  end

  @doc """
  Returns the functions of the given module that are ported by hand in the given Erlang JS dir:
  the ones its file marks with `// Start <function>/<arity>`. The set is empty when the module
  has no file there.

  With pausable execution on, the ports used only without it are left out.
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
      ~r/\/\/ Start (.+?)\/(\d+)/
      |> Regex.scan(content)
      |> MapSet.new(fn [_full, name, arity] ->
        # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
        {String.to_atom(name), String.to_integer(arity)}
      end)

    MapSet.difference(ported, unused_ports(module))
  end

  @doc """
  Returns which functions of the given module are compiled, with what each of them calls, and
  which are not, along with the functions that OTP calls when the module runs as a server (see
  `Hologram.Compiler.OtpBehaviours`), the functions the module exports, whether the module defines
  native records, the struct types it names (see `Hologram.Compiler.Bytecode.ServerOnlyDefaults.list_named_types/1`), the module's BEAM
  path and digest (see `digest/4`), and the MD5 of its BEAM file's content and the file's stamp,
  which `list_changed/2` checks the file by.

  The BEAM file is looked up in the given consolidated ones first (see `consolidated_beams/1`).
  During `mix compile` the consolidated files are off the code path, where only a protocol's own
  BEAM file is, whose dispatcher looks for the implementations at run time.

  A function of an Elixir module that is ported by hand (see
  `Hologram.Compiler.CallGraph.manually_ported_elixir_mfas/0`) is listed both as compiled and as
  skipped. Its calls are kept because the call graph holds them until the manually ported functions
  are removed from it. Its JS is never compiled, so it's skipped, which also sends the module's own
  calls of it to the hand-written version, and it can't pause.

  A function that only the server can run (see `Hologram.Compiler.ServerOnlyFunctions`) is listed the
  same way. Its calls are kept for the walks of server code, and the module's own calls of it raise, as
  the calls from other modules do.

  A module with no BEAM file has no functions but its hand ports, which are listed as skipped, and
  names no types, its digest is `{:missing, functions}`, and its MD5 and stamp are nil. The stamp is
  nil too when it can't tell that the file is still the same one: the file was written a moment ago, or
  on Windows.
  """
  @spec info(module, Path.t(), %{module => charlist}) :: info
  def info(module, erlang_js_dir, consolidated_beams \\ %{}) do
    clock = System.os_time(:second)

    with {beam_path, _stat} = beam <- find_beam(module, consolidated_beams),
         {binary, beam_stamp} <- read_beam(beam, clock) do
      hand_ported = hand_ported_functions(module, erlang_js_dir)
      manually_ported = manually_ported_functions(module)
      beam_file = beam_file(binary)
      beam_md5 = beam_md5(binary)
      named_types = ServerOnlyDefaults.list_named_types(binary)

      # The functions whose compiled code isn't used.
      unused =
        beam_file
        |> server_only_functions()
        |> MapSet.union(manually_ported)

      digest =
        build_digest(
          module,
          beam_path,
          beam_md5,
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
        |> Map.drop(MapSet.to_list(unused))

      skipped =
        for %{name: name, arity: arity} <- beam_file.functions,
            function = {name, arity},
            not Map.has_key?(compiled, function) or MapSet.member?(unused, function),
            into: hand_ported,
            do: function

      %{
        beam_md5: beam_md5,
        beam_path: beam_path,
        beam_stamp: beam_stamp,
        compiled: compiled,
        digest: digest,
        exports: MapSet.new(beam_file.exports),
        named_types: named_types,
        otp_callbacks: otp_callbacks(beam_file),
        pause_targets: pause_targets,
        records?: beam_file.records != [],
        skipped: skipped
      }
    else
      nil -> missing_info(module, erlang_js_dir)
    end
  end

  @doc """
  Lists the modules of the given entries whose digest isn't the one in their entry any more (see
  `digest/4`), sorted, with a consolidated protocol read from its consolidated BEAM file. An entry
  holds the digest, the named types, the MD5 of the BEAM file's content and the file's stamp of the
  module's info, or is the info itself.

  A BEAM file is read only when it may have changed: when its stamp isn't the one in the entry, or the
  entry has none. A moved stamp alone doesn't make a module changed, the digest decides.

  Also returns the new stamps, by module, of the unchanged modules whose file was read and has a stamp
  that can be kept now. Kept in the entries, they save the next call from reading those files.

  Debug info is decoded only to hash it, so a module whose new BEAM file has none is listed as any
  other edited one, and `info/3` raises for it.

  The cache of the code path directories is cleared first, or a BEAM file added to one of them after
  it was cached wouldn't be found. Mix caches the directories of the dependencies.
  """
  @spec list_changed(%{module => entry}, Path.t()) :: {[module], %{module => beam_stamp}}
  def list_changed(entries, erlang_js_dir) do
    # Taken before any file is looked at (see trusted_stamp/2).
    clock = System.os_time(:second)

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

    # Each task gets what it needs of its module's entry and hidden types only: one that captured the
    # entries or the map would copy them all.
    results =
      entries
      |> Enum.map(fn {module, entry} ->
        # In the order of the named types, which are sorted.
        hidden_types = Enum.flat_map(entry.named_types, &List.wrap(hidden_types_by_type[&1]))
        {module, Map.take(entry, [:beam_md5, :beam_stamp, :digest]), hidden_types}
      end)
      |> TaskUtils.map_concurrently(fn {module, entry, hidden_types} ->
        {digest, stamp} =
          current_digest(module, entry, hidden_types, erlang_js_dir, consolidated_beams, clock)

        {module, digest != entry.digest, stamp != entry.beam_stamp && stamp}
      end)

    changed_modules = for {module, true, _new_stamp} <- results, do: module

    new_stamps =
      for {module, false, new_stamp} <- results, new_stamp, into: %{}, do: {module, new_stamp}

    {Enum.sort(changed_modules), new_stamps}
  end

  @doc """
  Returns true if the module had no BEAM file when the given info was read (see `info/3`).
  """
  @spec missing?(info) :: boolean
  def missing?(%{digest: {:missing, _hand_ported}}), do: true

  def missing?(_info), do: false

  @doc """
  Returns the info of an Elixir-named module that the module info PLT doesn't hold, like an ignored
  module or an Erlang module with such a name. The call graph is never grown by one, so when it has a
  BEAM file, the info lists no functions, and only tells that the module isn't missing and when its
  file changes (see `unlisted?/1`). The file needs no debug info. With no BEAM file it's the info that
  `info/3` returns.

  The BEAM file is looked up in the given consolidated ones first, as in `info/3`.
  """
  @spec unlisted_info(module, Path.t(), %{module => charlist}) :: info
  def unlisted_info(module, erlang_js_dir, consolidated_beams \\ %{}) do
    clock = System.os_time(:second)

    with {beam_path, _stat} = beam <- find_beam(module, consolidated_beams),
         {^beam_path, beam_md5, beam_stamp} <- hash_beam(beam, clock) do
      digest =
        build_digest(
          module,
          beam_path,
          beam_md5,
          [],
          hand_ported_functions(module, erlang_js_dir),
          manually_ported_functions(module)
        )

      Map.merge(empty_info(), %{
        beam_md5: beam_md5,
        beam_path: beam_path,
        beam_stamp: beam_stamp,
        digest: digest,
        unlisted?: true
      })
    else
      nil -> missing_info(module, erlang_js_dir)
    end
  end

  @doc """
  Returns the functions the module with the given info exports when `$handle_undefined_function/2`,
  which answers for calls of any other function, is one of them, and nil otherwise.
  """
  @spec undefined_handler_exports(info) :: MapSet.t({atom, arity}) | nil
  def undefined_handler_exports(%{exports: exports}) do
    if MapSet.member?(exports, @undefined_function_handler), do: exports
  end

  @doc """
  Returns true if the info is that of a module with a BEAM file that the module info PLT doesn't hold
  (see `unlisted_info/3`).
  """
  @spec unlisted?(info) :: boolean
  def unlisted?(info), do: Map.has_key?(info, :unlisted?)

  # What beam_md5/1 hashes of a BEAM file. A file without the type signatures' chunk (ExCk), like every
  # one of Erlang/OTP, is taken whole: Mix never consolidates it, and decoding its debug info costs
  # time. So is a damaged one, which raises here.
  defp beam_content(binary) do
    {:ok, _module, chunks} = :beam_lib.all_chunks(binary)

    if List.keymember?(chunks, ~c"ExCk", 0) do
      content = for {id, data} <- chunks, id != ~c"ExCk", do: {id, chunk_content(id, data)}
      :erlang.term_to_binary(content, [:deterministic, minor_version: 2])
    else
      binary
    end
  rescue
    _error -> binary
  end

  # The MD5 of a BEAM file's content, not of its bytes. Elixir writes the type signatures, which aren't
  # compiled, and the debug info in an order that depends on when the VM created the atoms, so when Mix
  # consolidates a protocol again, only the bytes can change. The signatures are left out, and the
  # terms are written in one order. Every other chunk counts, so that one the compiler starts to read
  # later is covered too.
  #
  # Only tells changed files apart, it isn't used for security.
  # sobelow_skip ["Crypto.WeakHash"]
  defp beam_md5(binary) do
    binary
    |> beam_content()
    |> :erlang.md5()
  end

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
  defp build_digest(module, beam_path, beam_md5, hidden_types, hand_ported, manually_ported) do
    ported = MapSet.union(hand_ported, manually_ported)
    hidden = Enum.map(hidden_types, fn {type, defaults, _keys} -> {type, defaults} end)
    struct_keys = Enum.map(hidden_types, fn {type, _defaults, keys} -> {type, keys} end)
    compiler_digests = Enum.map(@compiler_modules, & &1.module_info(:md5))

    otp_version = {System.otp_release(), :erlang.system_info(:version)}

    clause_heads? = Reflection.alias?(module) and Hologram.client_stacktraces?()

    {beam_path, beam_md5, hidden, struct_keys, Enum.sort(ported), compiler_digests, otp_version,
     System.version(), Hologram.pausable_execution?(), clause_heads?}
    |> :erlang.term_to_binary([:deterministic, minor_version: 2])
    |> :erlang.md5()
  end

  # The path, the content's MD5 and the stamp of the module's BEAM file as it is now, or nil when there
  # is none. The file is read only when its stamp isn't the entry's, which goes with the entry's MD5.
  defp check_beam(module, entry, consolidated_beams, clock) do
    case find_beam(module, consolidated_beams) do
      {beam_path, stat} = beam ->
        if entry.beam_stamp != nil and stamp(stat) == entry.beam_stamp do
          {beam_path, entry.beam_md5, entry.beam_stamp}
        else
          hash_beam(beam, clock)
        end

      nil ->
        nil
    end
  end

  # The chunk is as trusted as the module it's in, whose code the VM loads and runs.
  # sobelow_skip ["Misc.BinToTerm"]
  defp chunk_content(id, data) when id in @term_chunks, do: :erlang.binary_to_term(data)

  defp chunk_content(_id, data), do: data

  # The module's digest as it is now, see digest/4, with the hidden types among its named types, and
  # the stamp to keep for its BEAM file.
  defp current_digest(module, entry, hidden_types, erlang_js_dir, consolidated_beams, clock) do
    case check_beam(module, entry, consolidated_beams, clock) do
      {beam_path, beam_md5, stamp} ->
        digest =
          build_digest(
            module,
            beam_path,
            beam_md5,
            hidden_types,
            hand_ported_functions(module, erlang_js_dir),
            manually_ported_functions(module)
          )

        {digest, stamp}

      nil ->
        digest =
          module
          |> hand_ported_functions(erlang_js_dir)
          |> missing_digest()

        {digest, nil}
    end
  end

  # The info of a module that lists no functions, without its digest and its BEAM file.
  defp empty_info do
    %{
      beam_md5: nil,
      beam_path: nil,
      beam_stamp: nil,
      compiled: %{},
      digest: nil,
      exports: MapSet.new(),
      named_types: [],
      otp_callbacks: [],
      pause_targets: %{},
      records?: false,
      skipped: MapSet.new()
    }
  end

  # From a relative code path directory, a module's path is relative until the module is loaded.
  defp expand_path(path) do
    path
    |> Path.expand()
    |> String.to_charlist()
  end

  # The absolute path of the module's BEAM file with the file's stat, or nil when there is none. The
  # given consolidated files come first, then the file the module was loaded from.
  defp find_beam(module, consolidated_beams) do
    stat_beam(consolidated_beams[module]) || stat_beam(:code.which(module)) ||
      stat_beam(:code.where_is_file(~c"#{module}.beam"))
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

  # Gives the BEAM file read from a rewritten binary the original binary's MD5 and info, and each
  # make_fun3 of a lambda with the original's code the index and old uniq the lambda has in the
  # original. The other lambdas keep their own identity, with the rewritten binary's MD5. That
  # includes one the original has the code of but makes no fun of, so that it isn't in the
  # original's fun table.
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

    %{
      beam_file
      | functions: functions,
        info: original.info,
        lambda_md5s: lambda_md5s,
        md5: original.md5
    }
  end

  # The path, the content's MD5 and the stamp to keep of the BEAM file find_beam/2 found, which is read,
  # or nil when it's gone.
  defp hash_beam({beam_path, _stat} = beam, clock) do
    with {binary, stamp} <- read_beam(beam, clock), do: {beam_path, beam_md5(binary), stamp}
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

  defp missing_digest(hand_ported), do: {:missing, Enum.sort(hand_ported)}

  # The info of a module with no BEAM file, which has no functions but its hand ports (see info/3).
  defp missing_info(module, erlang_js_dir) do
    hand_ported = hand_ported_functions(module, erlang_js_dir)
    %{empty_info() | digest: missing_digest(hand_ported), skipped: hand_ported}
  end

  defp original_fun_identity(
         {:make_fun3, {_module, name, total_arity} = mfa, own_index, own_old_uniq, dst, env},
         table
       ) do
    {index, old_uniq} = Map.get(table, {name, total_arity}, {own_index, own_old_uniq})

    {:make_fun3, mfa, index, old_uniq, dst, env}
  end

  defp original_fun_identity(instruction, _table), do: instruction

  # The functions of the module that OTP calls when the module runs as a server.
  #
  # The behaviour attribute is optional. These are only reached from code that starts a server with the
  # module, switches a running one to it or hands sys a system message with it (see
  # Hologram.Compiler.CallGraph.server_vertex/1 for an Elixir module and
  # Hologram.Compiler.CallGraph.otp_vertex/1 for an Erlang one), which already shows that it's a
  # server, so every export that can be a callback counts. The attribute still matters for a gen_fsm
  # module, which can lack the function that shows it's one (see OtpBehaviours.server_callbacks/2).
  # Erlang takes both spellings of the attribute and keeps the one the code has.
  defp otp_callbacks(%BeamFile{attributes: attributes, exports: exports}) do
    behaviours = Keyword.get(attributes, :behaviour, []) ++ Keyword.get(attributes, :behavior, [])

    OtpBehaviours.server_callbacks(behaviours, MapSet.to_list(exports))
  end

  # The content of the BEAM file find_beam/2 found, with the stamp to keep for it. The clock must be
  # taken before the file was found (see trusted_stamp/2). The file can be deleted between finding and
  # reading it, which makes the module a missing one.
  defp read_beam({path, stat}, clock) do
    case File.read(path) do
      {:ok, binary} -> {binary, trusted_stamp(stat, clock)}
      {:error, _reason} -> nil
    end
  end

  defp redirect_import(@log_allowed_mfa), do: @client_log_allowed_mfa

  defp redirect_import(mfa), do: mfa

  defp redirect_log_call(instruction)
       when is_tuple(instruction) and
              elem(instruction, 0) in [:call_ext, :call_ext_last, :call_ext_only] do
    case elem(instruction, 2) do
      {:extfunc, module, name, arity} when {module, name, arity} == @log_allowed_mfa ->
        put_elem(instruction, 2, Tuple.insert_at(@client_log_allowed_mfa, 0, :extfunc))

      _other_callee ->
        instruction
    end
  end

  defp redirect_log_call(instruction), do: instruction

  # Raises unless log_allowed/3 is all that logger calls in logger_backend, so a new OTP that runs the
  # handlers another way, even in one place, doesn't go unnoticed: an app's handler that waits would fail
  # there when the code can't wait.
  defp redirect_log_calls(%BeamFile{module: :logger} = beam_file) do
    if Enum.filter(beam_file.imports, &match?({:logger_backend, _name, _arity}, &1)) !=
         [@log_allowed_mfa] do
      raise Hologram.CompileError,
        message:
          ":logger doesn't run the log handlers with :logger_backend.log_allowed/3 alone, which Hologram " <>
            "has to replace, so this version of Erlang/OTP isn't supported."
    end

    functions =
      Enum.map(beam_file.functions, fn function ->
        %{function | body: Enum.map(function.body, &redirect_log_call/1)}
      end)

    imports = Enum.map(beam_file.imports, &redirect_import/1)

    %{beam_file | functions: functions, imports: imports}
  end

  defp redirect_log_calls(beam_file), do: beam_file

  # The functions of the module that only the server can run.
  defp server_only_functions(%BeamFile{} = beam_file) do
    exports = MapSet.to_list(beam_file.exports)

    beam_file.module
    |> ServerOnlyFunctions.list_module_functions(exports, beam_file.attributes)
    |> MapSet.new()
  end

  # The mtime and the size alone would miss an edit that keeps the size and has its mtime set back, as
  # cp -p, tar and rsync do. It still moves the ctime, which programs can't set. A file renamed over
  # another one brings its own inode, also when the ctimes are equal.
  defp stamp(stat), do: {stat.ctime, stat.inode, stat.mtime, stat.size}

  # Raw, since the file server is a single process, which the concurrent lookups would wait for.
  # code:where_is_file/1 can name a deleted file when the code path directory is cached.
  defp stat_beam(path) when is_list(path) do
    with {:ok, file_info} <- :file.read_file_info(path, [:raw, time: :posix]),
         %File.Stat{type: :regular} = stat <- File.Stat.from_record(file_info) do
      {expand_path(path), stat}
    else
      _no_file -> nil
    end
  end

  # No path: nil or one of the atoms of code:which/1 and code:where_is_file/1.
  defp stat_beam(_no_path), do: nil

  # The file's stamp, or nil when a later write could leave it as it is. The times are whole seconds,
  # so a file written again in the second of its first write, like by cp -p, can keep all four values.
  # That's why the stamp is kept only when the file's times are older than the clock, which is taken
  # before the stat, and the stat before the read: a write after the stat then gets a later ctime. One
  # second isn't enough for that: the clock that file times are taken from can be behind the system
  # clock, by a few milliseconds on Linux and by more on a container's mount. A mount whose clock is
  # behind by more than @stamp_min_age_s isn't covered. On Windows the ctime is the creation time and
  # the inode is 0, so no stamp can be kept.
  defp trusted_stamp(stat, clock) do
    if not match?({:win32, _name}, :os.type()) and
         max(stat.ctime, stat.mtime) <= clock - @stamp_min_age_s do
      stamp(stat)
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
