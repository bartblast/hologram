defmodule Hologram.Assets.ChunkRegistry do
  @moduledoc false

  use GenServer

  require Hologram.NativeRecord

  alias Hologram.Commons.PLT
  alias Hologram.NativeRecord
  alias Hologram.Reflection

  @doc """
  Returns the path of the dump file used by the chunk registry registered process.
  """
  @callback dump_path() :: String.t()

  @doc """
  Returns the name of the ETS table used by the chunk registry registered process.
  """
  @callback ets_table_name() :: atom

  @doc """
  Starts chunk registry process.
  """
  @spec start_link([]) :: GenServer.on_start()
  def start_link([]) do
    GenServer.start_link(__MODULE__, nil)
  end

  @impl GenServer
  def init(nil) do
    [table_name: impl().ets_table_name()]
    |> PLT.start()
    |> populate()

    {:ok, nil}
  end

  @doc """
  Returns true if a page or a struct type needs the chunk with the given digest, one with code that
  pages share included, or false otherwise.
  Reads the whole registry, so it is not for a path that runs on every request.
  """
  @spec chunk?(String.t()) :: boolean
  def chunk?(digest) do
    impl().ets_table_name()
    |> plt()
    |> PLT.get_all()
    |> Enum.any?(fn {key, value} ->
      key != :ported_functions and is_list(value) and digest in value
    end)
  end

  @doc """
  Returns the implementation of the chunk registry's dump path.
  """
  @spec dump_path() :: String.t()
  def dump_path do
    Path.join([Reflection.build_dir(), Reflection.chunk_registry_plt_dump_file_name()])
  end

  @doc """
  Returns the implementation of the chunk registry's ETS table name.
  """
  @spec ets_table_name() :: atom
  def ets_table_name do
    __MODULE__
  end

  @doc """
  Returns the digest of all the bundles the build serves (see `Hologram.Compiler.build_digest/1`),
  which changes when any of them does.
  """
  @spec lookup_build_digest :: String.t()
  def lookup_build_digest do
    impl().ets_table_name()
    |> plt()
    |> PLT.get!(:build_digest)
  end

  @doc """
  Returns the digest of the build's chunks (see `Hologram.Compiler.build_chunk_registry_plt/4`),
  which changes when any chunk's code does.
  """
  @spec lookup_chunks_digest :: String.t()
  def lookup_chunks_digest do
    impl().ets_table_name()
    |> plt()
    |> PLT.get!(:chunks_digest)
  end

  @doc """
  Returns the digests of the chunks the given page module preloads, sorted: the ones the types its
  client code and the runtime's name need, the one with the implementations of the types synced
  rows can hold (see `Hologram.Compiler.merge_held_chunks/2`), the regex engine's, the regex
  compiler's, the one with the regex Unicode data, the one with the runtime's atoms and the file
  system's when the page needs them, and the ones with the code it shares with other pages (see
  `Hologram.Compiler.build_chunk_registry_plt/4`). A chunk's digest names its file
  (see `Hologram.Router.Helpers.chunk_bundle_path/1`).
  """
  @spec lookup_page(module) :: [String.t()]
  def lookup_page(page_module) do
    impl().ets_table_name()
    |> plt()
    |> PLT.get!({:page, page_module})
  end

  @doc """
  Returns the names of the manually ported Elixir functions that the build's runtime defines (see
  `Hologram.Compiler.list_runtime_ported_function_names/2`).
  """
  @spec lookup_ported_functions :: [String.t()]
  def lookup_ported_functions do
    impl().ets_table_name()
    |> plt()
    |> PLT.get!(:ported_functions)
  end

  @doc """
  Returns the digest of the names `lookup_ported_functions/0` returns (see
  `Hologram.Compiler.ported_functions_digest/1`), which the build's runtime has too.
  """
  @spec lookup_ported_functions_digest :: String.t()
  def lookup_ported_functions_digest do
    impl().ets_table_name()
    |> plt()
    |> PLT.get!(:ported_functions_digest)
  end

  @doc """
  Returns the digests of the chunks the given term needs on the client, each once, sorted:

    * the chunks of the struct types it names (see `named_modules/1`): the types of the structs it
      holds, and the types it holds the module of, with which client code can build a struct of the
      type

    * the chunks of the `blame/2` of the exception types it names, since client code can blame an
      exception it was sent, or one it built from the module

    * the chunks of the `exception/1` of the exception types it holds the module of as a value, with
      which client code can raise a new exception. A struct alone doesn't bring them, since it can be
      raised again without `exception/1`.

  The chunks of a callback leave out what the type's own chunks hold (see
  `Hologram.Compiler.build_chunk_registry_plt/4`), and always come together with them here.
  """
  @spec lookup_term(term) :: [String.t()]
  def lookup_term(term) do
    {named_modules, held_modules} = collect_modules(term, {MapSet.new(), MapSet.new()})

    named_keys = Enum.flat_map(named_modules, &[{:type, &1}, {:blame, &1}])
    held_keys = Enum.map(held_modules, &{:exception, &1})

    named_keys
    |> Enum.concat(held_keys)
    |> Enum.flat_map(&lookup_digests/1)
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Returns the digests of the chunks the given struct type needs, sorted. A type that needs none has
  no entry, and gives an empty list.
  """
  @spec lookup_type(module) :: [String.t()]
  def lookup_type(type) do
    lookup_digests({:type, type})
  end

  @doc """
  Returns the modules the given term names, at any depth: every atom in it that has the form of a
  module's name (see `Hologram.Reflection.alias?/1`), among the keys and values of maps and of
  structs' fields, the elements of lists (improper ones included) and tuples, and the values of
  native records, whose defining module counts as one more atom. The module of a struct the term
  holds is one of them, and so is a module the term holds as a value. An exported regex, the tuple
  that `:re.compile/2` returns with the `:export` option, names `Regex`. What an anonymous function
  captures is not looked at. An atom among them that is no struct type has no chunk to look up
  (see `lookup_type/1`).
  """
  @spec named_modules(term) :: MapSet.t(module)
  def named_modules(term) do
    {named_modules, _held_modules} = collect_modules(term, {MapSet.new(), MapSet.new()})

    named_modules
  end

  @doc """
  Reloads the chunk registry data.
  """
  @spec reload :: PLT.t()
  def reload do
    impl().ets_table_name()
    |> plt()
    |> PLT.reload(impl().dump_path())
  end

  # Collects two sets: the modules the term names, and those among them it holds as a value. The
  # module of a struct or of a native record is only named, unless the term also holds it elsewhere.
  defp collect_modules(term, {named_modules, held_modules} = acc) when is_atom(term) do
    if Reflection.alias?(term) do
      {MapSet.put(named_modules, term), MapSet.put(held_modules, term)}
    else
      acc
    end
  end

  defp collect_modules(%{__struct__: module} = term, acc) when is_atom(module) do
    term
    |> Map.delete(:__struct__)
    |> collect_modules(put_named_module(acc, module))
  end

  defp collect_modules(term, acc) when is_map(term) do
    :maps.fold(
      fn key, value, entry_acc ->
        key_acc = collect_modules(key, entry_acc)
        collect_modules(value, key_acc)
      end,
      acc,
      term
    )
  end

  defp collect_modules([head | tail], acc) do
    head_acc = collect_modules(head, acc)
    collect_modules(tail, head_acc)
  end

  # Client code can import and run an exported regex, for which it needs what a Regex struct does.
  defp collect_modules({:re_exported_pattern, _header, _source, _opts, _code}, acc) do
    put_named_module(acc, Regex)
  end

  defp collect_modules(term, acc) when is_tuple(term) do
    term
    |> Tuple.to_list()
    |> collect_modules(acc)
  end

  # A record's field names are atoms that name no module.
  if NativeRecord.supported?() do
    defp collect_modules(term, acc) when :erlang.is_record(term) do
      {module, _name, _exported?, pairs} = NativeRecord.to_parts(term)

      Enum.reduce(pairs, put_named_module(acc, module), fn {_field, value}, value_acc ->
        collect_modules(value, value_acc)
      end)
    end
  end

  defp collect_modules(_term, acc), do: acc

  defp impl do
    Application.get_env(:hologram, :chunk_registry_impl, __MODULE__)
  end

  defp lookup_digests(key) do
    plt = plt(impl().ets_table_name())

    case PLT.get(plt, key) do
      {:ok, digests} -> digests
      :error -> []
    end
  end

  defp plt(table_name) do
    %PLT{table_name: table_name, table_ref: :ets.whereis(table_name)}
  end

  defp populate(plt) do
    PLT.load(plt, impl().dump_path())
  end

  defp put_named_module({named_modules, held_modules} = acc, module) do
    if Reflection.alias?(module) do
      {MapSet.put(named_modules, module), held_modules}
    else
      acc
    end
  end
end
