defmodule Hologram.Compiler.Cache do
  @moduledoc false

  # Kept between two compiles in the same VM, so that a live-reload compile patches the IR PLT and
  # the call graph with the module digests diff and builds only the IR it is missing, instead of
  # rebuilding the IR of every module and reloading the graph from its dump. What the JavaScript
  # of the bundles depends on besides their modules is kept too, so that a compile can tell whose
  # JavaScript changed without an edit. The module infos of the last finished compile are kept
  # with them, in a PLT, with the stamp of the dump that compile wrote and the modules whose beams
  # a save can rewrite: they are the picture both were brought in line with, so the next compile
  # diffs against them rather than against the dump on disk, which another VM sharing the build
  # dir may have rewritten. What each page, the runtime and the chunks were built from is kept
  # too, so that a compile rebuilds only the pages an edit reaches, with the pages a compile set
  # out to build and has not built yet, so that the next compile rebuilds them whether or not its
  # own edit reaches them, and the removed pages it has not reported yet, so that the next compile
  # reports them. So are the modules each page's and component's template uses, so that a
  # compile validates only the templates its edit can affect, and each module's stack trace
  # metadata, so that a compile rebuilds only the entries of the modules it changed. So is what
  # the data layer was derived from, so that a compile derives again only the pages' part an edit
  # reaches. The inputs every bundle depends on besides its modules (Hologram's own code and
  # JavaScript, the esbuild version, the PCRE2 version, the settings that change what is built)
  # are kept with the bundles, so that a compile whose inputs differ forgets them. Started on
  # first use and not linked to the caller, so it outlives the compile that started it. A compile
  # that finds the module infos untrusted here (no editable modules kept), or the call graph built
  # with pausable execution set the other way, starts from the build dir, so nothing depends on
  # the cache for correctness. The cache also registers Hologram.Compiler.Tracer when it starts,
  # and owns its table: the modules the tracer records are only of use to a compile that has the
  # kept state to apply them to, so the two live and die together.

  use GenServer

  alias Hologram.Commons.FileUtils
  alias Hologram.Commons.PLT
  alias Hologram.Commons.SerializationUtils
  alias Hologram.Compiler
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.QueryChains
  alias Hologram.Compiler.Tracer

  # Bumped when the compile state's shape changes, the shape of the parts forget_bundles/0 forgets
  # included: a dump of another version is not loaded. The bundle inputs, which the compile state
  # holds, don't cover an upgrade of Hologram: a VM still running the old code can compile after the
  # new code was built, and then keeps the digests of the new modules with parts of the old shape. So
  # it's also bumped when the new code can't use the bundles that the old one built, like when a list
  # moves from one bundle to another.
  @dump_version 13

  # What the chunk bundles were built from: the bundle info of each chunk's last bundle, whose
  # file can be gone, and the MFAs of each chunk as bundled, folded (see
  # Hologram.Compiler.fold_chunks/4), by signature, the modules of all the chunks' MFAs, the size
  # each chunk was folded by, keyed by its MFAs, the struct types with an implementation of a
  # client protocol, and the ones of those whose chunks were merged into the one every page
  # preloads (see Hologram.Compiler.merge_held_chunks/2). The gate's held types are the struct
  # types any page can hold, with an implementation of any protocol, and the own types are the
  # app's own exceptions and struct types with an implementation: the chunks' reflection functions
  # were listed for both, and for the types the graph alone gives (see
  # Hologram.Compiler.CallGraph.add_chunk_reflection_mfas/6). The option rules that were off for
  # the chunks and for the pages are kept here too (see
  # Hologram.Compiler.CallGraph.list_chunk_mfas_with_off_rules/5), since both are listed again
  # exactly when the chunks are. A chunk with MFAs and no bundle info, or with one marked as
  # outdated, is one still to build: the mark is for the old bundle of a chunk to rebuild. An old
  # bundle, or one of a chunk the app no longer has, also says whether its code uses the client's file
  # system, since the MFAs kept here can be newer than its code. The
  # regex engine's chunk and the regex compiler's are among them, with the signatures
  # :regex_engine and :regex_compiler and no MFAs, and so are the ones with their Unicode data,
  # :regex_unicode and, when the app's fixed regexes use a property, :regex_used_unicode, which
  # was built with the used regex properties (see Hologram.Compiler.put_regex_chunks/2). So is the
  # chunk with the runtime's atoms, with the signature :runtime_atoms, unless the runtime looks up
  # atoms (see Hologram.Compiler.put_runtime_atoms_chunk/2), and the file system's, with the
  # signature :file_system, unless pausable execution is off (see
  # Hologram.Compiler.put_file_system_chunk/1). The chunks of the exception callbacks are among them
  # too, with signatures of their own (see Hologram.Compiler.CallGraph.chunk_key). A bundle info
  # whose signature the MFAs don't have is of a chunk the app no longer has, which no compile has
  # reported yet, marked as outdated or not.
  @type chunks_state :: %{
          bundle_infos: %{CallGraph.chunk_signature() => map},
          gate_held_types: MapSet.t(module),
          held_types: MapSet.t(module),
          impl_types: MapSet.t(module),
          mfas_by_signature: %{CallGraph.chunk_signature() => [mfa]},
          modules: MapSet.t(module),
          off_rules: CallGraph.off_rules(),
          own_types: MapSet.t(module),
          sizes: %{[mfa] => non_neg_integer},
          used_regex_properties: [String.t()]
        }

  @type compile_state :: %{
          app_versions: keyword(String.t()) | nil,
          bundle_inputs: map | nil,
          chunks: chunks_state | nil,
          data_layer: data_layer_state | nil,
          encoding_inputs: encoding_inputs | nil,
          js_input_paths: MapSet.t(String.t()),
          module_metadata: %{module => %{app: atom | nil}} | nil,
          pages: %{module => page_state},
          pending_pages: MapSet.t(module),
          runtime: runtime_state | nil,
          template_modules: %{module => MapSet.t(module)} | nil,
          template_refs: %{module => Compiler.template_refs()} | nil
        }

  # What the data layer was derived from and what it rendered: the definitions of its derived
  # fields, the walks of the implementations of the types each page holds through rows, what every
  # page's walk of the implementations started with, what the data layer read of each page's reach
  # before those walks were folded in, the shapes of the queries the code writes by module, the
  # struct types a synced row can hold, and the statement the data model bundle sets the client's
  # data layer constants with.
  @type data_layer_state :: %{
          derived: Compiler.derived_definitions(),
          held_impl_walks: Compiler.held_impl_walks(),
          impl_seeds: CallGraph.page_impl_seeds(),
          pages: %{module => Compiler.kept_page_reach()},
          query_shapes: %{module => [QueryChains.shape(), ...]},
          row_types: MapSet.t(module),
          sync_constants_js: String.t()
        }

  @type encoding_inputs :: %{
          async_copy_mfas: MapSet.t(mfa),
          async_mfas: MapSet.t(mfa),
          client_stacktraces?: boolean
        }

  # The chunk types are the struct types the page's client code names, with :regex_engine when that
  # code makes regex patterns, :regex_compiler when it compiles one from a string, :runtime_atoms
  # when it looks up atoms, and :file_system when it uses the client's file system. The waiting MFAs
  # are the page's async MFAs, and the reached copies the copy MFAs of the page's modules that they
  # reached in the waiting graph the page was built with (see
  # Hologram.Compiler.list_reached_copy_mfas/4). The impl modules are the ones the dynamic call gate
  # read for the page beyond its own reach (see Hologram.Compiler.CallGraph.list_page_reach/5), the
  # impl inputs digest tells what else that reading starts from (see
  # Hologram.Compiler.impl_inputs_digest/1), and the reflection MFAs are the reflection functions
  # among the page's MFAs, which an edit of those modules can change. The page looks up atoms when
  # its own MFAs hold the port that does it (see Hologram.Compiler.looks_up_atoms?/1), and lists
  # atoms when its bundle has the list that the port needs, which every page's has when the runtime
  # or a chunk holds the port. All these are kept here because the page's MFA list isn't dumped: the
  # first edit in a new VM checks them too.
  @type page_state :: %{
          bundle_info: map,
          chunk_types: [module],
          impl_inputs_digest: String.t(),
          impl_modules: MapSet.t(module),
          lists_atoms?: boolean,
          looks_up_atoms?: boolean,
          modules: MapSet.t(module),
          reached_copies: MapSet.t(mfa),
          reflection_mfas: [mfa],
          waiting_mfas: [mfa]
        }

  # The body atoms are the names of the runtime's atoms (see
  # Hologram.Compiler.list_runtime_body_atoms/3). They say whether the chunk with those names still
  # holds the right ones, and what it registers when it's rebuilt while the runtime is kept.
  @type runtime_state :: %{
          app_versions: keyword(String.t()),
          body_atoms: [String.t()],
          bundle_info: map,
          client_config: String.t(),
          dynamic_calls: CallGraph.runtime_dynamic_calls(),
          eager_mfas: [mfa],
          error_bundle_info: map,
          error_mfas: [mfa],
          error_types: MapSet.t(module),
          js_binding_modules: MapSet.t(module),
          mfas: [mfa],
          shared_mfas: [mfa],
          subsystems: [atom],
          types: MapSet.t(module)
        }

  @type t :: %{
          app_versions: keyword(String.t()) | nil,
          bundle_inputs: map | nil,
          call_graph: CallGraph.t(),
          chunks: chunks_state | nil,
          compile_started?: boolean,
          compile_state_changed?: boolean,
          data_layer: data_layer_state | nil,
          dump_token: String.t() | nil,
          dumped_at: non_neg_integer | nil,
          editable_modules: MapSet.t(module) | nil,
          encoding_inputs: encoding_inputs | nil,
          erlang_info_plt: PLT.t(),
          ir_plt: PLT.t(),
          js_input_paths: MapSet.t(String.t()),
          module_info_plt: PLT.t(),
          module_metadata: %{module => %{app: atom | nil}} | nil,
          page_mfas_plt: PLT.t(),
          pages_plt: PLT.t(),
          pending_pages: MapSet.t(module),
          runtime: runtime_state | nil,
          seen_dump_stamp: {non_neg_integer, String.t() | nil} | nil,
          template_modules: %{module => MapSet.t(module)} | nil,
          template_refs: %{module => Compiler.template_refs()} | nil
        }

  @doc """
  Forgets the dump time and token and the editable modules, which marks the kept module infos as
  untrusted, while keeping the module info PLT's entries, the IR PLT, the Erlang info PLT, the
  encoding inputs, the module metadata, the template modules and refs, the bundle inputs, the
  paths of the files the kept bundles read, whether the compile state changed since it was last
  dumped or loaded, whether a compile started in this VM, the stamp of the module info dump it
  last saw, and the call graph, so that the next compile starts from the build dir. The compile
  task calls it before it changes the kept state in place: a compile that dies mid-way must not
  leave a half-patched graph or half-scanned infos that the next compile would trust.
  """
  @spec clear_module_infos() :: :ok
  def clear_module_infos do
    GenServer.call(server(), :clear_module_infos)
  end

  @doc """
  Forgets what a page was built from, for a page that no longer exists.
  """
  @spec delete_page(module) :: :ok
  def delete_page(page_module) do
    GenServer.call(server(), {:delete_page, page_module})
  end

  @doc """
  Forgets the given pages as pending. The compile task calls it once it has built their bundles, and
  for the pages that no longer exist right before it reports them as removed.
  """
  @spec delete_pending_pages([module]) :: :ok
  def delete_pending_pages(page_modules) do
    GenServer.call(server(), {:delete_pending_pages, page_modules})
  end

  @doc """
  Writes the compile state to the given path: the page states, the pending pages, the runtime
  state, the chunk state, the data layer state, the app versions, the encoding inputs, the module
  metadata, the template modules and refs, the bundle inputs and the paths of the files the kept
  bundles read, which a compile in a new VM needs to keep this VM's bundles (the after picture of
  a compile, next to the before picture the call graph and module info dumps are). The page MFA
  lists are left out: they are read only after a change of the runtime's MFAs or of what its
  dynamic calls open, where a page whose list moved or that has none is rebuilt. Skipped when
  nothing in it changed since it was last written or loaded, unless forced: the compile task
  forces it when the dumps on disk are not this VM's. A change is marked by the functions that
  change what it holds, and a put of the value already kept marks none, so a compile that changes
  nothing neither copies the page states out of their PLT nor writes. Returns `:written` or
  `:unchanged`.
  """
  @spec dump_compile_state(String.t(), boolean) :: :written | :unchanged
  def dump_compile_state(path, force?) do
    GenServer.call(server(), {:dump_compile_state, path, force?}, :infinity)
  end

  @doc """
  Forgets every kept bundle and what was derived for it: the page states and MFA lists, the
  pending pages, the runtime state, the chunk state, the data layer state, the template modules
  and refs, the encoding inputs and the paths of the files the kept bundles read. The call graph,
  the Erlang info PLT, the IR PLT, the module infos, the module metadata, the app versions and the
  bundle inputs describe the modules, not the JavaScript made from them, and stay. The compile
  task calls it when the bundle inputs changed (see `put_bundle_inputs/1`): the kept bundles were
  made by another Hologram build, so every page, the runtime and the chunks are built again, as on
  a fresh build dir. The PLTs are emptied in place, so their references stay valid.
  """
  @spec forget_bundles() :: :ok
  def forget_bundles do
    GenServer.call(server(), :forget_bundles)
  end

  @doc """
  Returns the kept call graph, the Erlang info PLT it was grown with, IR PLT and page states, the
  encoding inputs, the pending pages, the application versions, the module info PLT of the last
  finished compile with the mtime and token of the module info dump it wrote and the modules whose
  beams a save can rewrite, what the runtime bundle and the chunk bundles were built from, what
  the data layer was derived from, the stack trace metadata of every module, the MFA list of each
  page (apart from the rest of its state, since only the relisting after a change of the runtime's
  MFAs or of what its dynamic calls open reads it, which rebuilds the pages whose list moved), the
  modules each template uses and the inputs the bundles were built with (the dump time and token,
  the editable modules, the encoding inputs, the module metadata, the runtime state, the chunk
  state, the data layer state, the template modules and refs and the bundle inputs are nil when no
  compile has finished in this VM, and the module info PLT's entries are then not to be trusted),
  the paths of the files the kept bundles read, whether the compile state changed since it was
  last dumped or loaded, and whether a compile started in this VM since the cache started or was
  reset. Starts the cache on first use.
  """
  @spec get() :: t
  def get do
    GenServer.call(server(), :get)
  end

  @impl GenServer
  def handle_call(:clear_module_infos, _from, state) do
    {:reply, :ok, %{state | dump_token: nil, dumped_at: nil, editable_modules: nil}}
  end

  def handle_call({:delete_page, page_module}, _from, state) do
    PLT.delete(state.page_mfas_plt, page_module)
    PLT.delete(state.pages_plt, page_module)
    {:reply, :ok, %{state | compile_state_changed?: true}}
  end

  def handle_call({:delete_pending_pages, page_modules}, _from, state) do
    pending_pages = MapSet.difference(state.pending_pages, MapSet.new(page_modules))
    {:reply, :ok, put_dumped_field(state, :pending_pages, pending_pages)}
  end

  def handle_call({:dump_compile_state, path, force?}, _from, state) do
    if force? or state.compile_state_changed? do
      state
      |> build_compile_state()
      |> write_compile_state(path)

      {:reply, :written, %{state | compile_state_changed?: false}}
    else
      {:reply, :unchanged, state}
    end
  end

  def handle_call(:forget_bundles, _from, state) do
    PLT.reset(state.page_mfas_plt)
    PLT.reset(state.pages_plt)

    new_state = %{
      state
      | chunks: nil,
        compile_state_changed?: true,
        data_layer: nil,
        encoding_inputs: nil,
        js_input_paths: MapSet.new(),
        pending_pages: MapSet.new(),
        runtime: nil,
        template_modules: nil,
        template_refs: nil
    }

    {:reply, :ok, new_state}
  end

  def handle_call(:get, _from, state) do
    {:reply, state, state}
  end

  def handle_call({:load_compile_state, path}, _from, state) do
    case path
         |> File.read!()
         |> SerializationUtils.deserialize(true) do
      {@dump_version, compile_state} ->
        PLT.put(state.pages_plt, Map.to_list(compile_state.pages))

        new_state = %{
          state
          | app_versions: compile_state.app_versions,
            bundle_inputs: compile_state.bundle_inputs,
            # A dump written before the chunk state existed has no such key.
            chunks: Map.get(compile_state, :chunks),
            compile_state_changed?: false,
            # A dump written before the data layer state existed has no such key.
            data_layer: Map.get(compile_state, :data_layer),
            encoding_inputs: compile_state.encoding_inputs,
            js_input_paths: compile_state.js_input_paths,
            module_metadata: compile_state.module_metadata,
            pending_pages: compile_state.pending_pages,
            runtime: compile_state.runtime,
            template_modules: compile_state.template_modules,
            # A dump written before the refs were kept has no such key.
            template_refs: Map.get(compile_state, :template_refs)
        }

        {:reply, :ok, new_state}

      _other_version ->
        {:reply, :error, state}
    end
  end

  def handle_call(:mark_compile_started, _from, state) do
    {:reply, state.compile_started?, %{state | compile_started?: true}}
  end

  def handle_call({:put_app_versions, app_versions}, _from, state) do
    {:reply, :ok, put_dumped_field(state, :app_versions, app_versions)}
  end

  def handle_call({:put_bundle_inputs, bundle_inputs}, _from, state) do
    {:reply, :ok, put_dumped_field(state, :bundle_inputs, bundle_inputs)}
  end

  def handle_call({:put_chunks, nil}, _from, state) do
    {:reply, :ok, put_dumped_field(state, :chunks, nil)}
  end

  def handle_call({:put_chunks, chunks_state}, _from, state) do
    new_state =
      chunks_state.bundle_infos
      |> Map.values()
      |> Enum.reduce(put_dumped_field(state, :chunks, chunks_state), &add_js_input_paths(&2, &1))

    {:reply, :ok, new_state}
  end

  def handle_call({:put_data_layer, data_layer_state}, _from, state) do
    {:reply, :ok, put_dumped_field(state, :data_layer, data_layer_state)}
  end

  def handle_call({:put_encoding_inputs, encoding_inputs}, _from, state) do
    {:reply, :ok, put_dumped_field(state, :encoding_inputs, encoding_inputs)}
  end

  def handle_call({:put_module_infos, dump_stamp, editable_modules}, _from, state) do
    {dumped_at, dump_token} = dump_stamp || {nil, nil}

    new_state = %{
      state
      | dump_token: dump_token,
        dumped_at: dumped_at,
        editable_modules: editable_modules,
        seen_dump_stamp: dump_stamp
    }

    {:reply, :ok, new_state}
  end

  def handle_call({:put_module_metadata, module_metadata}, _from, state) do
    {:reply, :ok, put_dumped_field(state, :module_metadata, module_metadata)}
  end

  def handle_call({:put_page, page_module, page_state, mfas}, _from, state) do
    PLT.put(state.page_mfas_plt, page_module, mfas)
    PLT.put(state.pages_plt, page_module, page_state)

    new_state =
      add_js_input_paths(%{state | compile_state_changed?: true}, page_state.bundle_info)

    {:reply, :ok, new_state}
  end

  def handle_call({:put_page_state, page_module, page_state}, _from, state) do
    PLT.put(state.pages_plt, page_module, page_state)
    {:reply, :ok, %{state | compile_state_changed?: true}}
  end

  def handle_call({:put_pending_pages, page_modules}, _from, state) do
    {:reply, :ok, put_dumped_field(state, :pending_pages, MapSet.new(page_modules))}
  end

  def handle_call({:put_runtime, nil}, _from, state) do
    {:reply, :ok, put_dumped_field(state, :runtime, nil)}
  end

  def handle_call({:put_runtime, runtime_state}, _from, state) do
    new_state =
      state
      |> put_dumped_field(:runtime, runtime_state)
      |> add_js_input_paths(runtime_state.bundle_info)
      |> add_js_input_paths(runtime_state.error_bundle_info)

    {:reply, :ok, new_state}
  end

  def handle_call({:put_seen_dump_stamp, dump_stamp}, _from, state) do
    {:reply, :ok, %{state | seen_dump_stamp: dump_stamp}}
  end

  def handle_call({:put_template_modules, template_modules}, _from, state) do
    {:reply, :ok, put_dumped_field(state, :template_modules, template_modules)}
  end

  def handle_call({:put_template_refs, template_refs}, _from, state) do
    {:reply, :ok, put_dumped_field(state, :template_refs, template_refs)}
  end

  def handle_call(:reset, _from, state) do
    stop_kept(state)
    {:reply, :ok, initial_state()}
  end

  def handle_call(:reset_kept_state, _from, state) do
    stop_kept(state)

    new_state = %{
      initial_state()
      | compile_started?: state.compile_started?,
        seen_dump_stamp: state.seen_dump_stamp
    }

    {:reply, :ok, new_state}
  end

  @impl GenServer
  def init(nil) do
    # Before the first compile in the VM scans, so that every module compiled after it is recorded.
    Tracer.register()

    {:ok, initial_state()}
  end

  @doc """
  Loads the compile state `dump_compile_state/2` wrote at the given path into the kept state: the
  page states into the pages PLT and the rest into their fields, and marks it as unchanged, so that
  a compile that changes none of it does not write it again. Returns `:error`
  without touching anything when the dump is of another version. The compile task calls it on the
  first compile in a VM, once the call graph dump has loaded: the page states are trusted only
  against the diff of the module infos that graph was brought in line with.
  """
  @spec load_compile_state(String.t()) :: :ok | :error
  def load_compile_state(path) do
    GenServer.call(server(), {:load_compile_state, path}, :infinity)
  end

  @doc """
  Marks that a compile started in this VM, and returns whether one had already. The compile task
  calls it as a run starts, one that finds nothing changed included, and the compile leaves the mark
  however it ends: the next compile is not the VM's first, even after one that failed and left no
  module infos it can trust. `clear_module_infos/0` and `reset_kept_state/0` keep the mark, and
  `reset/0` forgets it.
  """
  @spec mark_compile_started() :: boolean
  def mark_compile_started do
    GenServer.call(server(), :mark_compile_started)
  end

  @doc """
  Keeps the version of each application the call graph reaches, as `Hologram.Compiler.build_app_versions/1`
  computes them, so that a compile whose edit cannot have changed them does not compute them again (see
  `Hologram.Compiler.app_versions_changed?/2`).
  """
  @spec put_app_versions(keyword(String.t())) :: :ok
  def put_app_versions(app_versions) do
    GenServer.call(server(), {:put_app_versions, app_versions})
  end

  @doc """
  Keeps what every bundle depends on besides the modules it carries, as
  `Hologram.Compiler.build_bundle_inputs/2` computes it, for the kept bundles. The next compile keeps
  its bundles only while its own inputs are equal to these.
  """
  @spec put_bundle_inputs(map) :: :ok
  def put_bundle_inputs(bundle_inputs) do
    GenServer.call(server(), {:put_bundle_inputs, bundle_inputs})
  end

  @doc """
  Keeps what the chunk bundles were built from: each chunk's bundle info and MFAs by its signature
  and the modules of all the chunks' MFAs. nil forgets it, so that the next compile rebuilds the
  chunk bundles. The files the bundles read (`bundle_info.js_inputs`) join the kept paths.
  """
  @spec put_chunks(chunks_state | nil) :: :ok
  def put_chunks(chunks_state) do
    GenServer.call(server(), {:put_chunks, chunks_state})
  end

  @doc """
  Keeps what the data layer was derived from and what it rendered: the definitions of its derived
  fields, what the data layer read of each page's reach, and the statement the data model bundle
  sets the client's data layer constants with. nil forgets it, so that the next compile derives the
  whole data layer again.
  """
  @spec put_data_layer(data_layer_state | nil) :: :ok
  def put_data_layer(data_layer_state) do
    GenServer.call(server(), {:put_data_layer, data_layer_state})
  end

  @doc """
  Keeps what the JavaScript of the kept bundles depends on besides their modules: the async MFAs,
  which decide what a function awaits and whether it is awaited, the async copy MFAs, which decide
  which functions get a waiting copy, and the client stacktraces setting. The next compile takes the
  modules whose functions entered or left the async or copy MFAs as changed, and reuses the kept
  chunk sizes only while its own inputs other than the copy MFAs are equal to these.
  """
  @spec put_encoding_inputs(encoding_inputs) :: :ok
  def put_encoding_inputs(encoding_inputs) do
    GenServer.call(server(), {:put_encoding_inputs, encoding_inputs})
  end

  @doc """
  Marks the entries of the kept module info PLT, which the compile has put there, as the module infos
  of a compile that finished, with the stamp of the module info dump it wrote (see
  `Hologram.Compiler.module_info_dump_stamp/1`), whose mtime in posix seconds is the dump time: the
  before picture of the next compile. The two are kept together because the reuse guard of
  `Hologram.Compiler.build_module_info_plt!/3` compares the entries against that mtime: a time read
  from the dump on disk can belong to a later compile by another VM, and would make the guard trust
  an entry it should re-read.

  With them go the modules whose beams a save can rewrite, as
  `Hologram.Reflection.list_editable_beams/0` listed them at that compile: the next compile rescans
  those and what the same directories hold then, and leaves every other entry as it is (see
  `Hologram.Compiler.patch_module_info_plt!/5`). Kept with the infos because a module among them
  that has no beam any more was removed, which the infos alone cannot tell from a dependency's
  module. The stamp's token tells the dump from another VM's written within the same second, and the
  stamp is kept as the one of the dump this VM last saw too (see `put_seen_dump_stamp/1`).
  """
  @spec put_module_infos({non_neg_integer, String.t() | nil} | nil, MapSet.t(module)) :: :ok
  def put_module_infos(dump_stamp, editable_modules) do
    GenServer.call(server(), {:put_module_infos, dump_stamp, editable_modules})
  end

  @doc """
  Keeps the stack trace metadata of every module, as `Hologram.Compiler.build_module_metadata/1`
  builds it, so that a compile builds again only the entries of the modules its edit touched. nil
  when client stack traces are off, since the bundles register no metadata then.
  """
  @spec put_module_metadata(%{module => %{app: atom | nil}} | nil) :: :ok
  def put_module_metadata(module_metadata) do
    GenServer.call(server(), {:put_module_metadata, module_metadata})
  end

  @doc """
  Keeps the modules a page reaches, the struct types its client code names, its waiting functions,
  the waiting copies they reach and the info of the bundle built from them, so that the next compile
  can reuse that bundle when neither anything the page reaches nor its waiting copies have changed,
  and the page's reachable MFAs in a PLT of their own, which the page partition reads only when the
  runtime's MFAs, or what its dynamic calls open, changed: the per-compile partition copies the state
  of every page, and the MFAs are the bulk of it. Put right after the bundle is written, so the state
  and the file on disk go together. The files the bundle read (`bundle_info.js_inputs`) join the kept
  paths.
  """
  @spec put_page(module, page_state, [mfa]) :: :ok
  def put_page(page_module, page_state, mfas) do
    GenServer.call(server(), {:put_page, page_module, page_state, mfas})
  end

  @doc """
  Keeps the given state of a page whose bundle is kept, in place of the one kept before, and leaves
  its MFA list as it is. For a compile that finds the page's bundle still right though what is
  recorded next to it moved (see `Hologram.Compiler.partition_pages_to_rebuild/3`). The bundle info
  must be the kept one: the paths of the files the bundle read are not taken again.
  """
  @spec put_page_state(module, page_state) :: :ok
  def put_page_state(page_module, page_state) do
    GenServer.call(server(), {:put_page_state, page_module, page_state})
  end

  @doc """
  Keeps the pages a compile is about to build, in place of the ones kept before, so that whatever it
  leaves unbuilt (a scheduler that stops the compile before their batch, or a failure) is rebuilt by
  the next compile. The pages that no longer exist are given too, so that the next compile reports
  them as removed when this one fails before it does.
  """
  @spec put_pending_pages([module]) :: :ok
  def put_pending_pages(page_modules) do
    GenServer.call(server(), {:put_pending_pages, page_modules})
  end

  @doc """
  Keeps what the runtime bundle and the error bundle were built from: their MFAs, the struct types
  their code names, the JS import modules the runtime registers (which every page bundle leaves out),
  the application versions it carries and the infos of the two bundles. nil forgets it, so that the
  next compile rebuilds both. The files the bundles read (their `js_inputs`) join the kept paths.
  """
  @spec put_runtime(runtime_state | nil) :: :ok
  def put_runtime(runtime_state) do
    GenServer.call(server(), {:put_runtime, runtime_state})
  end

  @doc """
  Keeps the stamp (see `Hologram.Compiler.module_info_dump_stamp/1`) of the last module info dump
  this VM wrote, loaded or found the beams in line with (`put_module_infos/2` keeps it too). A
  compile that starts from the build dir and finds another dump there checks every loaded module of
  the project, since the dump may be another OS process's (see the compile task's
  list_unload_candidates/2). Kept by `clear_module_infos/0` and `reset_kept_state/0`, forgotten by
  `reset/0`.
  """
  @spec put_seen_dump_stamp({non_neg_integer, String.t() | nil} | nil) :: :ok
  def put_seen_dump_stamp(dump_stamp) do
    GenServer.call(server(), {:put_seen_dump_stamp, dump_stamp})
  end

  @doc """
  Keeps, for each page and component, the modules its template uses as components, as
  `Hologram.Compiler.validate_prop_usages/2` returns them, so that a compile validates only the
  templates its edit can affect (see `Hologram.Compiler.list_templatables_to_validate/3`).
  """
  @spec put_template_modules(%{module => MapSet.t(module)}) :: :ok
  def put_template_modules(template_modules) do
    GenServer.call(server(), {:put_template_modules, template_modules})
  end

  @doc """
  Keeps, for each page and component, the literal refs its template declares, as
  `Hologram.Compiler.list_template_refs/1` summarizes them, so that a compile summarizes only the
  templates it validates and checks the refs of all of them (see
  `Hologram.Compiler.check_template_refs/2`).
  """
  @spec put_template_refs(%{module => Compiler.template_refs()}) :: :ok
  def put_template_refs(template_refs) do
    GenServer.call(server(), {:put_template_refs, template_refs})
  end

  @doc """
  Replaces the kept call graph, Erlang info PLT, module info PLT, IR PLT, page states and page MFA
  lists with empty ones and forgets the kept dump time and token, editable modules, encoding
  inputs, module metadata, pending pages, application versions, runtime state, chunk state, data
  layer state, template modules and refs, bundle inputs and the paths of the files the kept
  bundles read, the mark that a compile started (see `mark_compile_started/0`) and the stamp of
  the module info dump this VM last saw (see `put_seen_dump_stamp/1`), and marks the compile state
  as unchanged, so the next compile starts from the build dir, as the first one in a new VM does.
  """
  @spec reset() :: :ok
  def reset do
    GenServer.call(server(), :reset)
  end

  @doc """
  Resets the kept state as `reset/0` does, but keeps what the VM knows of its own compiles: the mark
  that a compile started and the stamp of the module info dump it last saw. The compile task calls
  it when the module infos are not to be trusted, so that the compile starts from the build dir and
  is still not taken for the VM's first.
  """
  @spec reset_kept_state() :: :ok
  def reset_kept_state do
    GenServer.call(server(), :reset_kept_state)
  end

  # The call graph's and the PLTs' processes are linked to the cache, but a normal stop does
  # not take a linked process down with it, so they are stopped here.
  @impl GenServer
  def terminate(_reason, state) do
    stop_kept(state)
  end

  defp build_compile_state(state) do
    %{
      app_versions: state.app_versions,
      bundle_inputs: state.bundle_inputs,
      chunks: state.chunks,
      data_layer: state.data_layer,
      encoding_inputs: state.encoding_inputs,
      js_input_paths: state.js_input_paths,
      module_metadata: state.module_metadata,
      pages: PLT.get_all(state.pages_plt),
      pending_pages: state.pending_pages,
      runtime: state.runtime,
      template_modules: state.template_modules,
      template_refs: state.template_refs
    }
  end

  # The call graph and the PLTs are started from within the cache process, so their processes are
  # linked to the cache, not to whichever process ran the compile.
  defp initial_state do
    erlang_info_plt = PLT.start()

    %{
      app_versions: nil,
      bundle_inputs: nil,
      call_graph: CallGraph.start(erlang_info_plt: erlang_info_plt),
      chunks: nil,
      compile_started?: false,
      compile_state_changed?: false,
      data_layer: nil,
      dump_token: nil,
      dumped_at: nil,
      editable_modules: nil,
      encoding_inputs: nil,
      erlang_info_plt: erlang_info_plt,
      ir_plt: PLT.start(),
      js_input_paths: MapSet.new(),
      module_info_plt: PLT.start(),
      module_metadata: nil,
      page_mfas_plt: PLT.start(),
      pages_plt: PLT.start(),
      pending_pages: MapSet.new(),
      runtime: nil,
      seen_dump_stamp: nil,
      template_modules: nil,
      template_refs: nil
    }
  end

  # The paths of the files the kept bundles read, with the given bundle's added: the ones each
  # compile fingerprints, to compare every kept bundle's own record with (see
  # Hologram.Compiler.js_inputs_changed?/2). A bundle's fingerprints stay in its own record only.
  defp add_js_input_paths(state, %{js_inputs: js_inputs}) do
    paths =
      js_inputs
      |> Map.keys()
      |> MapSet.new()
      |> MapSet.union(state.js_input_paths)

    put_dumped_field(state, :js_input_paths, paths)
  end

  # Sets a field the compile state dump holds, and marks the compile state as changed when the value
  # differs from the kept one: the compile task puts most of them again on every compile, and a
  # compile that changed nothing must not rewrite the dump. Compared strictly, since 1 and 1.0 are
  # different values in a derived field's query.
  defp put_dumped_field(state, key, value) do
    if Map.fetch!(state, key) === value do
      state
    else
      %{state | key => value, :compile_state_changed? => true}
    end
  end

  defp server do
    case GenServer.start(__MODULE__, nil, name: __MODULE__) do
      {:ok, pid} -> pid
      {:error, {:already_started, pid}} -> pid
    end
  end

  defp stop_kept(state) do
    CallGraph.stop(state.call_graph)
    PLT.stop(state.erlang_info_plt)
    PLT.stop(state.ir_plt)
    PLT.stop(state.module_info_plt)
    PLT.stop(state.page_mfas_plt)
    PLT.stop(state.pages_plt)
  end

  # Its own function, so that the compile task's tests can count the writes.
  defp write_compile_state(compile_state, path) do
    data = SerializationUtils.serialize({@dump_version, compile_state})

    path
    |> Path.dirname()
    |> File.mkdir_p!()

    FileUtils.write_atomically!(path, data)
  end
end
