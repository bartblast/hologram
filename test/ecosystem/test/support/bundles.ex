defmodule HologramEcosystemTests.Bundles do
  # Reads the JavaScript bundles the compiler wrote for the app, for the tests of what each holds.

  alias Hologram.Assets.ChunkRegistry
  alias Hologram.Assets.PageDigestRegistry
  alias Hologram.Reflection
  alias Hologram.Router.Helpers, as: RouterHelpers

  # The digests of the chunk bundles that load only for the exception/1 or the blame/2 of an exception
  # type, and for no struct type or page.
  def callback_chunk_digests do
    {callback_entries, other_entries} =
      ChunkRegistry.ets_table_name()
      |> :ets.tab2list()
      |> Enum.filter(&match?({{_kind, _module}, _digests}, &1))
      |> Enum.split_with(fn {{kind, _module}, _digests} -> kind in [:exception, :blame] end)

    list_digests(callback_entries) -- list_digests(other_entries)
  end

  # The content of the chunk bundle with the given digest.
  def chunk(digest) do
    digest
    |> RouterHelpers.chunk_bundle_path()
    |> bundle_file_path()
    |> File.read!()
  end

  # Whether the chunk bundle with the given digest defines the given function (see defines?/2).
  def chunk_defines?(digest, mfa) do
    digest
    |> chunk()
    |> defines?(mfa)
  end

  # The digests of every chunk bundle the compiler wrote.
  def chunk_digests do
    Reflection.bundles_dir()
    |> Path.join("chunk-????????.js")
    |> Path.wildcard()
    |> Enum.map(&Path.basename(&1, ".js"))
    |> Enum.map(&String.replace_prefix(&1, "chunk-", ""))
    |> Enum.sort()
  end

  # Whether the bundle defines the given function. A bundle can name a module without holding its
  # code (a protocol's dispatcher names every implementation), so the name alone says nothing.
  #
  # The code of a module calls the runtime's define function by a short name, and keeps the module's
  # name in a variable. esbuild renames both, and writes the module's name in place of its variable
  # when it's used only once.
  def defines?(bundle, {module, function, arity}) do
    args = ~s'"#{function}",#{arity},'

    # What calls a define function of the runtime: its short name, or its full name in a hand port.
    # A function that can pause has a define function of its own.
    short_names =
      ~r/[{,]define(?:(?:Erlang|Pausable)Function|(?:Asking|Waiting)Port):([\w$]+)(?=[,}])/
      |> Regex.scan(bundle, capture: :all_but_first)
      |> Enum.map(fn [short_name] -> "(?<![\\w$.])" <> Regex.escape(short_name) end)

    callees =
      Enum.join(
        ["\\.define(?:(?:Erlang|Pausable)Function|(?:Asking|Waiting)Port)" | short_names],
        "|"
      )

    # A module's code ends with its IIFE, as another module can use the same variable name.
    code_by_name =
      Regex.scan(
        ~r/\blet ([\w$]+)="#{Regex.escape("#{module}")}"[,;](.*?)\}\)\(\)/s,
        bundle,
        capture: :all_but_first
      )

    calls? = fn code, module_js ->
      code =~ Regex.compile!("(?:#{callees})" <> Regex.escape("(#{module_js},#{args}"))
    end

    calls?.(bundle, ~s'"#{module}"') or
      Enum.any?(code_by_name, fn [name, code] -> calls?.(code, name) end)
  end

  # The content of the given page's bundle.
  def page(page_module) do
    digest = PageDigestRegistry.lookup(page_module)

    page_module
    |> RouterHelpers.page_bundle_path(digest)
    |> bundle_file_path()
    |> File.read!()
  end

  # The content of the runtime bundle.
  def runtime do
    [runtime_bundle_path] =
      Reflection.bundles_dir()
      |> Path.join("runtime-????????.js")
      |> Path.wildcard()

    File.read!(runtime_bundle_path)
  end

  # The file the bundle at the given URL is served from, in the dir the compiler writes the bundles
  # to.
  defp bundle_file_path(bundle_url) do
    Path.join(Reflection.bundles_dir(), Path.basename(bundle_url))
  end

  defp list_digests(registry_entries) do
    registry_entries
    |> Enum.flat_map(fn {_key, digests} -> digests end)
    |> Enum.uniq()
  end
end
