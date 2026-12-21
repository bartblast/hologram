defmodule Hologram.Compiler.CompiledErlang do
  @moduledoc """
  Decides which functions of an Erlang module are compiled from the module's BEAM file (see
  `Hologram.Compiler.Bytecode`).

  Every function is compiled, unless:

    1. it has a hand port in the module's file in the Erlang JS dir, which is used instead,
    2. it's implemented in C, or there is no BEAM code for it: the module has no BEAM file or
       doesn't define the function,
    3. the bytecode compiler can't compile it yet.

  The table lookups of `:unicode_util` are compiled to calls on a JS class that answers from the
  browser's Unicode data and the server's answers it needs on top (see
  `Hologram.Compiler.Bytecode.UnicodeTables`).

  A function that is neither compiled nor hand-ported raises on the client when it's called.

  The functions are compiled from the module's BEAM with the defaults of server-only attributes
  hidden and, for a protocol, its dispatcher pruned (see `beam_file/2`).
  """

  alias Hologram.Commons.TaskUtils
  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.Bytecode.PauseTargets
  alias Hologram.Compiler.Bytecode.ProtocolDispatcher
  alias Hologram.Compiler.Bytecode.ServerOnlyDefaults
  alias Hologram.Compiler.StringUnicode
  alias Hologram.Compiler.UnicodeDifferences
  alias Hologram.Compiler.UnicodeRuns
  alias Hologram.NativeRecord

  @compiler_modules [
    __MODULE__,
    Bytecode,
    BeamFile,
    Bytecode.Blocks,
    Bytecode.Constant,
    Context,
    Bytecode.ErlangForms,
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
    Bytecode.NamedTargets,
    PauseTargets,
    ProtocolDispatcher,
    Bytecode.ServerOnlyDefaults,
    Bytecode.SmallIntegers,
    Bytecode.UnicodeTables,
    Bytecode.UnsupportedError,
    NativeRecord,
    StringUnicode,
    UnicodeDifferences,
    UnicodeRuns
  ]

  # compiled maps each compiled function to what it calls or refers to, pause_targets maps each one to
  # the functions it calls, or to :pauses (see Hologram.Compiler.Bytecode.PauseTargets), skipped holds
  # every other function the module defines, and records? says whether the module defines native
  # records.
  @type info :: %{
          beam_path: charlist | nil,
          compiled: %{{atom, arity} => MapSet.t(Context.call())},
          digest: binary | :missing,
          pause_targets: %{{atom, arity} => PauseTargets.targets()},
          records?: boolean,
          skipped: MapSet.t({atom, arity})
        }

  @doc """
  Returns the BEAM file the functions of the module with the given BEAM binary are compiled from:
  the binary with the defaults of server-only attributes hidden (see
  `Hologram.Compiler.Bytecode.ServerOnlyDefaults.hide/1`) and, for a consolidated protocol, the
  given implementations dropped from its dispatcher (see
  `Hologram.Compiler.Bytecode.ProtocolDispatcher.prune/2`), read.

  `info/2` is built from it with no implementation dropped, also for a protocol whose JS is compiled
  from a pruned BEAM. The pruned code needs no other info: the dispatcher's clauses only name the
  implementations, and the local functions it calls are compiled along with it.

  A rewritten module keeps the fun identity of the server's: the BEAM file's MD5 is the original
  binary's, and each fun is made with the index and old uniq its lambda has in the original, so
  the funs the server makes find their code on the client.

  Raises `Hologram.CompileError` when the defaults can't be hidden, the dispatcher can't be
  pruned, or a lambda of the rewritten module isn't in the original.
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
  Returns true if the function is compiled, according to its module's info (see `info/2`).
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
  Returns the digest of everything the given module's info is built from: the path and content of
  its BEAM file, the server-only attributes of the entity types it names, with their defaults (see
  `Hologram.Compiler.Bytecode.ServerOnlyDefaults.list_hidden/1`), its hand-ported functions, the
  compiler's own code, the Erlang/OTP version and whether pausable execution is on. Returns
  `:missing` when the module has no BEAM file.

  The entity types count because the module's BEAM file doesn't change when one of their defaults
  does, or when an attribute becomes server-only or stops being so, but the code compiled from it
  does.
  """
  @spec digest(module, Path.t()) :: binary | :missing
  def digest(module, erlang_js_dir) do
    case read_beam(module) do
      {beam_path, binary} ->
        build_digest(beam_path, binary, hand_ported_functions(module, erlang_js_dir))

      nil ->
        :missing
    end
  end

  @doc """
  Returns the digest of each of the given modules as it is now (see `digest/2`), by module.

  The cache of the code path directories is cleared first, or a BEAM file added to one of them after
  it was cached wouldn't be found. Mix caches the directories of the dependencies.
  """
  @spec digests([module], Path.t()) :: %{module => binary | :missing}
  def digests(modules, erlang_js_dir) do
    :code.clear_cache()

    modules
    |> TaskUtils.map_concurrently(&{&1, digest(&1, erlang_js_dir)})
    |> Map.new()
  end

  @doc """
  Returns the functions of the given module that are ported by hand in the given Erlang JS dir:
  the ones its file marks with `// Start <function>/<arity>`. The set is empty when the module
  has no file there.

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

    ~r/\/\/ Start (?!async )(.+?)\/(\d+)/
    |> Regex.scan(content)
    |> MapSet.new(fn [_full, name, arity] ->
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      {String.to_atom(name), String.to_integer(arity)}
    end)
  end

  @doc """
  Returns which functions of the given module are compiled, with what each of them calls, and
  which are not, along with whether the module defines native records and the module's BEAM path and
  digest (see `digest/2`).

  A module with no BEAM file has no functions, and its digest is `:missing`.
  """
  @spec info(module, Path.t()) :: info
  def info(module, erlang_js_dir) do
    case read_beam(module) do
      {beam_path, binary} ->
        hand_ported = hand_ported_functions(module, erlang_js_dir)
        beam_file = beam_file(binary)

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

        skipped =
          for %{name: name, arity: arity} <- beam_file.functions,
              not Map.has_key?(compiled, {name, arity}),
              into: MapSet.new(),
              do: {name, arity}

        %{
          beam_path: beam_path,
          compiled: compiled,
          digest: build_digest(beam_path, binary, hand_ported),
          pause_targets: pause_targets,
          records?: beam_file.records != [],
          skipped: skipped
        }

      nil ->
        %{
          beam_path: nil,
          compiled: %{},
          digest: :missing,
          pause_targets: %{},
          records?: false,
          skipped: MapSet.new()
        }
    end
  end

  # code:where_is_file/1 can name a deleted file when the code path directory is cached.
  defp beam_file?(path), do: is_list(path) and File.regular?(path)

  # The path counts because the info holds it: an OTP upgrade can move a BEAM file without changing
  # it. The OTP version counts because OTP reads the BEAM file and says which functions are in C.
  # MD5 only tells changed inputs apart here, it isn't used for security. The hidden values are
  # listed from the original binary: a hidden one lists none. The struct keys of their entity types
  # count too, because the rewrite hides a map that has every key of the struct, and a field added
  # to the entity type changes that without changing the binary. The pausable execution setting
  # counts because sends and receives are compiled only with it on.
  # sobelow_skip ["Crypto.WeakHash"]
  defp build_digest(beam_path, binary, hand_ported) do
    hidden = ServerOnlyDefaults.list_hidden(binary)

    struct_keys =
      Enum.map(hidden, fn {type, _defaults} ->
        keys =
          type.__struct__()
          |> Map.keys()
          |> Enum.sort()

        {type, keys}
      end)

    compiler_digests = Enum.map(@compiler_modules, & &1.module_info(:md5))

    otp_version = {System.otp_release(), :erlang.system_info(:version)}

    {beam_path, :erlang.md5(binary), hidden, struct_keys, Enum.sort(hand_ported),
     compiler_digests, otp_version, Hologram.pausable_execution?()}
    |> :erlang.term_to_binary(minor_version: 2)
    |> :erlang.md5()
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
  # the index and old uniq its lambda has in the original.
  defp keep_fun_identity(beam_file, original) do
    {:ok, {_module, md5}} = :beam_lib.md5(original)
    table = fun_table(original)

    functions =
      Enum.map(beam_file.functions, fn function ->
        %{function | body: Enum.map(function.body, &original_fun_identity(&1, table))}
      end)

    %{beam_file | functions: functions, md5: md5}
  end

  defp original_fun_identity(
         {:make_fun3, {module, name, total_arity} = mfa, _index, _old_uniq, dst, env},
         table
       ) do
    case Map.fetch(table, {name, total_arity}) do
      {:ok, {index, old_uniq}} ->
        {:make_fun3, mfa, index, old_uniq, dst, env}

      :error ->
        raise Hologram.CompileError,
          message:
            "the lambda #{inspect(name)}/#{total_arity} of #{inspect(module)} rewritten for " <>
              "the client isn't in the original module"
    end
  end

  defp original_fun_identity(instruction, _table), do: instruction

  # The file can be deleted between finding and reading it, which makes the module a missing one.
  defp read_beam(module) do
    with path when is_list(path) <- beam_path(module),
         {:ok, binary} <- File.read(path) do
      {path, binary}
    else
      _no_beam -> nil
    end
  end
end
