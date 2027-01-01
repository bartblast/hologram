defmodule Hologram.Compiler do
  @moduledoc false

  require Hologram.NativeRecord

  alias Hologram.Auth.RoleGrant
  alias Hologram.Commons.CryptographicUtils
  alias Hologram.Commons.FileUtils
  alias Hologram.Commons.PathUtils
  alias Hologram.Commons.PLT
  alias Hologram.Commons.SystemUtils
  alias Hologram.Commons.TaskUtils
  alias Hologram.Commons.Types, as: T
  alias Hologram.Compiler.AST
  alias Hologram.Compiler.BodyAtoms
  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile, as: BytecodeFile
  alias Hologram.Compiler.Bytecode.Constant
  alias Hologram.Compiler.Bytecode.ServerOnlyDefaults
  alias Hologram.Compiler.Bytecode.SharedNames
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.ClauseHeadEncoder
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Compiler.Context
  alias Hologram.Compiler.Digraph
  alias Hologram.Compiler.DynamicCallGate
  alias Hologram.Compiler.Esbuild
  alias Hologram.Compiler.IR
  alias Hologram.Compiler.JsCode
  alias Hologram.Compiler.LibraryIR
  alias Hologram.Compiler.Normalizer
  alias Hologram.Compiler.PausableFunctions
  alias Hologram.Compiler.QueryChains
  alias Hologram.Compiler.QueryExtractor
  alias Hologram.Compiler.RegexUnicode
  alias Hologram.Compiler.ServerOnlyFunctions
  alias Hologram.Compiler.Transformer
  alias Hologram.Compiler.UnicodeDifferences
  alias Hologram.Compiler.UnicodeLiterals
  alias Hologram.DB.Codec
  alias Hologram.DB.IndexPlan
  alias Hologram.Entity
  alias Hologram.Entity.Derived
  alias Hologram.Entity.Model
  alias Hologram.Entity.ServerOnly
  alias Hologram.Entity.Validator
  alias Hologram.Job
  alias Hologram.Migration.History
  alias Hologram.NativeRecord
  alias Hologram.Policy
  alias Hologram.Policy.Edges
  alias Hologram.Query.Ordering
  alias Hologram.Query.Stage
  alias Hologram.Query.Window
  alias Hologram.Reflection
  alias Hologram.Regex, as: HologramRegex
  alias Hologram.Runtime.Serializer
  alias Hologram.Sync.Fill
  alias Hologram.Sync.Frame

  # The MFAs whose presence in a page's client code makes the page a permission checker - one
  # that reads grant rows in the browser. The grant verbs join can?/3 because each asks the gate
  # locally before it writes, and the role checks because they read the grant rows themselves.
  #
  # What being a checker buys a page: the grant type and the types its rules read among the page's
  # own types, filled first (first-render completeness), and, build-wide, that they sync at all.
  @permission_mfas [
    {Hologram.Auth, :can?, 3},
    {Hologram.Auth, :can?, 4},
    {Hologram.Auth, :grant_role, 3},
    {Hologram.Auth, :grant_role, 4},
    {Hologram.Auth, :has_role?, 2},
    {Hologram.Auth, :has_role?, 3},
    {Hologram.Auth, :revoke_role, 3},
    {Hologram.Auth, :revoke_role, 4}
  ]

  # The functions that need the code loader (see build_code_loader_js/1): the hand-ported ones that read
  # it, and code:finish_loading/1, whose request to the server the loader answers. The other functions
  # that send it such a request also prepare the code, with erts_internal:prepare_loading/2.
  @code_loader_mfas [
    {:code, :finish_loading, 1},
    {:erlang, :call_on_load_function, 1},
    {:erlang, :finish_after_on_load, 2},
    {:erlang, :finish_loading, 1},
    {:erlang, :has_prepared_code_on_load, 1},
    {:erts_code_purger, :finish_after_on_load, 2},
    {:erts_internal, :prepare_loading, 2}
  ]

  # The functions that need the code table (see build_code_table_js/1), besides the ones above: the
  # hand-ported ones that read it and can't do without it, unlike code_server:is_loaded/1.
  @code_table_mfas [
    {:code_server, :call, 1},
    {:code_server, :is_sticky, 1},
    {:erlang, :check_old_code, 1},
    {:erlang, :delete_module, 1},
    {:erlang, :loaded, 0},
    {:erlang, :pre_loaded, 0},
    {:erts_code_purger, :purge, 1},
    {:erts_code_purger, :soft_purge, 1},
    {:erts_internal, :check_process_code, 1},
    {:erts_internal, :check_process_code, 3}
  ]

  # The names the regex chunks have in place of struct types (see put_regex_chunks/2).
  @regex_scripts [:regex_compiler, :regex_engine, :regex_unicode, :regex_used_unicode]

  # The types of the chunks with no functions, each made of a script (see build_script_chunk_js/2).
  @script_chunk_types [:code_loader, :code_table, :file_system, :runtime_atoms | @regex_scripts]

  # The position of the operation among the arguments of the calls an app spells one at (see
  # Hologram.Reflection.operation_ask_mfas/0).
  @operation_position 1

  # The modules the runtime entry file always imports, by class and file under the js dir.
  @runtime_imports [
    {"Bitstring", "bitstring.mjs"},
    {"ERTS", "erts.mjs"},
    {"Hologram", "hologram.mjs"},
    {"HologramBoxedError", "errors/boxed_error.mjs"},
    {"HologramInterpreterError", "errors/interpreter_error.mjs"},
    {"Interpreter", "interpreter.mjs"},
    {"MemoryStorage", "memory_storage.mjs"},
    {"PerformanceTimer", "performance_timer.mjs"},
    {"PortedFunctions", "ported_functions.mjs"},
    {"Type", "type.mjs"},
    {"Utils", "utils.mjs"}
  ]

  # The name the data model bundle's file starts with, and the bundle's name in a size error.
  @data_model_bundle_name "data-model"

  # The struct a field of each attribute type is in the browser (see Model.boxValue in
  # assets/js/model.mjs).
  @field_struct_types %{date: Date, datetime: DateTime, time: Time}

  # The structs a row holds whatever its type declares (see Model.box in assets/js/model.mjs): its
  # metadata, and what stands in for a field it wasn't given.
  @row_struct_types [
    Hologram.Entity.Metadata,
    Hologram.Entity.NotIncluded,
    Hologram.Entity.ServerOnly
  ]

  # The runtime's classes that the code of every script besides the runtime is defined with (see
  # render_script_deps/1). The keys of what scriptDeps() in assets/js/script_deps.mjs returns, without
  # the ones a single script takes: Inspector, for the regex engine's (see build_regex_engine_js/1),
  # and DroppedFileRegistry, for the file system's (see build_file_system_js/1).
  @script_deps ~w(
    Bitstring
    ERTS
    ElementRefRegistry
    HologramBoxedError
    HologramInterpreterError
    Interpreter
    MemoryStorage
    Type
    Utils
  )

  # The private functions the manually ported Elixir functions raise a FunctionClauseError for, as the
  # server does. Their clause heads are rendered too.
  @clause_error_private_functions [{String, :list_contains?}, {String.Tokenizer, :continue}]

  # The manually ported modules whose clause heads aren't rendered. The ones of String.Unicode take
  # 0.8 KB on every page, and its callers only give it binaries, which its functions always take.
  @modules_without_clause_heads [String.Unicode]

  # The key of a struct's type in the pairs of a map literal's IR.
  @struct_key_ir %IR.AtomType{value: :__struct__}

  # The POSIX classes with the same characters as the shorthands that ucp changes.
  #
  # WARNING: must equal the client's UCP_SHORTHAND_CLASSES (regex_ucp_sets.mjs).
  @ucp_shorthand_classes %{"d" => "digit", "s" => "space", "w" => "word"}

  # The hand-written runtime modules a build ships only when it needs them, each with its file under
  # the js dir, its class, the handle the runtime reads it through, the class that owns the handle,
  # the Elixir modules whose manually ported functions ship only with it and the struct types it
  # builds itself (see @runtime_struct_modules). The handle is a public static of its owner, null when
  # the module is not shipped: the runtime reads the data layer's, the dev tools', the threads' and the
  # worker pool's through `?.` or a null check, and gets the scheduler's from
  # Interpreter.scheduler(), which throws when it is null. The bundler only follows imports, so a
  # module no other runtime module imports is left out of a bundle whose entry file does not import
  # it either.
  @optional_runtime_subsystems [
    data_layer: %{
      class: "DataLayer",
      file: "data_layer.mjs",
      handle: "dataLayer",
      owner: "Hologram",
      ported_modules: [
        Hologram.Auth,
        Hologram.DB,
        Hologram.Entity,
        Hologram.Job,
        Hologram.Query.Stage
      ],
      struct_modules: [
        Date,
        DateTime,
        Hologram.AccessDeniedError,
        Hologram.Entity.Metadata,
        Hologram.Entity.NotIncluded,
        Hologram.Entity.ServerOnly,
        Hologram.Query,
        Hologram.WriteBatchTooLargeError,
        Hologram.WriteError,
        Time
      ]
    },
    dev_tools: %{
      class: "DevTools",
      file: "dev_tools.mjs",
      handle: "devTools",
      owner: "Hologram",
      ported_modules: [],
      struct_modules: []
    },
    scheduler: %{
      class: "Scheduler",
      file: "erts/scheduler.mjs",
      handle: "scheduler",
      owner: "ERTS",
      ported_modules: [],
      struct_modules: []
    },
    threads: %{
      class: "Threads",
      file: "erts/threads.mjs",
      handle: "threads",
      owner: "ERTS",
      ported_modules: [],
      struct_modules: []
    },
    worker_pool: %{
      class: "WorkerPool",
      file: "erts/worker_pool.mjs",
      handle: "workerPool",
      owner: "ERTS",
      ported_modules: [],
      struct_modules: []
    }
  ]

  # The struct types the hand-written runtime modules build themselves whose field names every
  # runtime script registers, since it can be that no script the page loads defines their
  # __struct__/0. KeyError is here for the {:badkey, key} reasons the runtime modules raise, which
  # become that struct when rescued. The types that only an optional subsystem builds are in its
  # :struct_modules, except for Regex, which is here. BadStructError isn't in every Elixir version
  # Hologram supports: 1.20 has none.
  @version_dependent_struct_modules Enum.filter([BadStructError], &Code.ensure_loaded?/1)
  @runtime_struct_modules [
    ArgumentError,
    ArithmeticError,
    BadArityError,
    BadBooleanError,
    BadFunctionError,
    BadMapError,
    CaseClauseError,
    CondClauseError,
    ErlangError,
    FunctionClauseError,
    Hologram.AssetNotFoundError,
    Hologram.Component,
    Hologram.Component.Action,
    Hologram.Component.Command,
    Hologram.Component.Metadata,
    Hologram.Component.NotComputed,
    Hologram.File,
    Hologram.JS.NativeValue,
    Hologram.JSError,
    Hologram.MisuseError,
    Hologram.PropError,
    Hologram.StateError,
    Inspect.Opts,
    KeyError,
    MatchError,
    Range,
    Regex,
    RuntimeError,
    SystemLimitError,
    Task,
    TryClauseError,
    UndefinedFunctionError,
    WithClauseError
  ]

  @typedoc """
  The sets of functions that aren't compiled as plain code only: `async_mfas`, the functions whose
  calls lead to `Task.await/1`, compiled as code that waits (see `CallGraph.list_async_mfas/1`),
  `copy_mfas`, the functions that get a waiting copy (see `CallGraph.list_async_copy_mfas/2`),
  `pausable_mfas`, the compiled Erlang functions that run as blocks of the scheduler loop (see
  `PausableFunctions.list/2`), none when pausable execution is off, and `server_only_mfas`, the
  functions that only the server can run, whose calls raise (see `CallGraph.server_only_mfas/1`).
  """
  @type mfa_sets :: %{
          async_mfas: MapSet.t(mfa),
          copy_mfas: MapSet.t(mfa),
          pausable_mfas: MapSet.t(PausableFunctions.pausable()),
          server_only_mfas: MapSet.t(mfa)
        }

  @typedoc """
  The functions that have a stub in the runtime until the error bundle defines them (see
  `list_error_stubs/3`): the texts of their modules' atoms, each with the functions' keys, like
  `"message/1"`, or `"map@async/2"` for a waiting copy.
  """
  @type error_stubs :: [{String.t(), [String.t()]}]

  @typedoc """
  The definition of every derived field of a build, keyed by entity type and field name, and the
  modules whose code resolving them read or ran: the entity types whose fields call a query builder,
  and the project modules the walks followed calls into, ran or captured. What a function that was
  run for real calls in turn isn't listed, so an edit of a module that isn't there can change a
  definition too. Empty exactly when no field calls a query builder (see
  `resolve_derived_definitions/2`).
  """
  @type derived_definitions :: %{
          definitions: %{{module, atom} => Derived.definition()},
          read_modules: [module]
        }

  @typedoc """
  What the data layer keeps of a page's reach between compiles: whether the page's client code
  reaches a permission check (see `pages_checking_permissions/2`), the atoms its client code spells
  (see `build_kept_page_reach/4`), the modules it names, which are the ones it reaches, the struct
  types it names and the ones the implementations it can dispatch to spell, the modules those
  implementations reach, which only say when an edit moves the page's reach, whether one of the
  components among them reads the session user from the context, and the queries its client code
  writes in one piece (see `Hologram.Compiler.QueryChains`).
  """
  @type kept_page_reach :: %{
          atoms: MapSet.t(atom),
          checks_permissions?: boolean,
          impl_modules: MapSet.t(module),
          modules: MapSet.t(module),
          query_chains: [QueryChains.t()],
          reads_session_user?: boolean
        }

  @typedoc """
  What a page's client code reaches (see `list_reach_by_page/3`): the MFAs reachable from it, the
  struct types it names, which carry no MFA of their own in the list, and, when listed with the
  `:impls?` opt, the MFAs it reaches through the protocol implementations for struct types.
  """
  @type page_reach :: %{
          required(:mfas) => [mfa],
          required(:types) => [module],
          optional(:impl_mfas) => [mfa]
        }

  @typedoc """
  What the data layer reads of the MFAs a walk of protocol implementations lists (see
  `read_impl_mfas/3`): the atoms they spell, the modules they name, the queries they write in one
  piece, and whether they check permissions or read the session user.
  """
  @type impl_read :: %{
          atoms: MapSet.t(atom),
          checks_permissions?: boolean,
          names: MapSet.t(module),
          query_chains: [QueryChains.t()],
          reads_session_user?: boolean
        }

  @typedoc """
  The walks of each page's protocol implementations with the types it holds through rows (see
  `fold_held_impls/5`), by page and by the held types of the walk: what it read, and the modules it
  reached and named, an edit of which makes it stale.
  """
  @type held_impl_walks :: %{
          module => %{MapSet.t(module) => %{modules: MapSet.t(module), read: impl_read}}
        }

  @typedoc """
  What the client's data layer is compiled with (see `build_sync_constants/3`).
  """
  @type sync_constants :: %{
          data_model_digest: String.t() | nil,
          entity_types: MapSet.t(module),
          lazy_types: list(module),
          page_types: %{module => list(module)},
          policy_digest: String.t() | nil,
          role_modules: list(module),
          synced_types: list(module),
          user_entity: module | nil
        }

  @type js_input_fingerprint ::
          {:digest, integer} | {:stat, non_neg_integer, non_neg_integer} | :fresh | :missing

  @typedoc """
  The literal refs a template declares, laid out the way the template renders them: in sequence,
  as alternatives only one of which renders (the clauses of the case an `{%if}` expands to, in
  clause order, so an `{%else}` comes first), or repeated (the body of a `{%for}`), with the
  components it renders in their places. A ref is its name and the number of parts after it,
  so `$ref="search"` is `{:ref, :search, 0}` and `$ref={:message, message.id}` is
  `{:ref, :message, 1}`.
  """
  @type template_refs ::
          {:seq, [template_refs]}
          | {:alt, [template_refs]}
          | {:loop, template_refs}
          | {:ref, atom, non_neg_integer}
          | {:component, module}

  # A chunk whose rendered definitions are smaller than this many bytes is folded into another
  # chunk (see fold_small_chunks/4), because shipping it as a file of its own costs more than it
  # holds. The measured part: a bundled chunk with no function is 403 bytes, and the response
  # headers of a static script are about 185 bytes, so a file costs about 590 bytes on the wire
  # before its first function. Rendered definitions minify to about 0.69 of their size (measured on
  # the chunks under 2 KB of Hologram's own test build), which makes 590 bytes on the wire about 850
  # rendered ones. The policy part: a request is counted as costing those bytes and nothing else.
  @chunk_fold_bound 850

  # The longest command line, in characters, that esbuild is started with for a group of chunks (see
  # bundle/2). The given part: Windows starts a program with a command line of 32767 characters at
  # most, the lowest limit of the supported OSes. The policy part: the bound is a quarter of that,
  # which leaves ample room for what the count can't see, like quotes that are escaped, and still
  # fits about 100 chunks. It is applied on every OS, so that the chunks are bundled the same way
  # everywhere.
  @max_chunks_command_length 8_191

  @doc """
  Aggregates JS imports from all Elixir modules referenced by the given MFAs,
  skipping the modules whose bindings another bundle already registers. The module info PLT says which
  modules declare imports; with nil, every module is asked.
  Returns a map with:
  - `:imports` — unique imports with generated `$1`, `$2`, ... aliases for JS import statements
  - `:bindings` — per-module map of user alias to generated alias for `__bindings__` on module proxies
  """
  @spec aggregate_js_imports(list(mfa), PLT.t(), PLT.t() | nil, MapSet.t(module)) :: %{
          imports: list(%{from: String.t(), export: String.t(), alias: String.t()}),
          bindings: %{module => %{String.t() => String.t()}}
        }
  def aggregate_js_imports(mfas, ir_plt, module_info_plt, excluded_modules \\ MapSet.new()) do
    modules_with_imports =
      mfas
      |> list_js_import_modules(ir_plt, module_info_plt)
      |> Enum.reject(&MapSet.member?(excluded_modules, &1))

    unique_imports =
      modules_with_imports
      |> Enum.flat_map(fn module ->
        Enum.map(module.__js_imports__(), fn %{from: from, export: export} ->
          {from, export}
        end)
      end)
      |> Enum.uniq()
      |> Enum.sort()

    alias_map =
      unique_imports
      |> Enum.with_index(1)
      |> Map.new(fn {{from, export}, index} -> {{from, export}, "$#{index}"} end)

    imports =
      Enum.map(unique_imports, fn {from, export} ->
        %{from: from, export: export, alias: alias_map[{from, export}]}
      end)

    bindings =
      Map.new(modules_with_imports, fn module ->
        module_bindings =
          Map.new(module.__js_imports__(), fn %{as: as, from: from, export: export} ->
            {as, alias_map[{from, export}]}
          end)

        {module, module_bindings}
      end)

    %{imports: imports, bindings: bindings}
  end

  @doc """
  Whether the application versions `build_app_versions/1` computes can differ from the ones an earlier
  compile computed from the same call graph, given that compile's module digests diff and the project's
  OTP application. When the graph changed they can differ whatever the diff holds, since an edited
  function can start or stop calling another application.

  With the graph the same, only an application's version can change, which for a dependency comes with
  its modules being recompiled, so they show up in the diff. An edit to the project's own modules
  doesn't change one, so the kept versions stand.

  A module of no application, or of a sibling application in an umbrella, counts as not the
  project's: recomputing then is safe, and cheap next to being wrong.
  """
  @spec app_versions_changed?(map, atom) :: boolean
  def app_versions_changed?(module_digests_diff, otp_app) do
    module_digests_diff.added_modules != [] or module_digests_diff.removed_modules != [] or
      Enum.any?(
        module_digests_diff.edited_modules,
        &(Application.get_application(&1) != otp_app)
      )
  end

  @doc """
  Returns the version of each OTP application the given call graph reaches, keyed by application
  name and sorted by it.

  A stacktrace frame names the application its module belongs to and that application's version,
  the way the server renders one, and this is where the client reads the version from.

  Benchmark: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/compiler/build_app_versions_1/README.md
  """
  @spec build_app_versions(CallGraph.t()) :: keyword(String.t())
  def build_app_versions(call_graph) do
    # Application.get_application/1 walks the module lists of every loaded application on each call.
    module_apps = Reflection.list_module_applications()

    call_graph
    |> CallGraph.vertices()
    |> Enum.map(&CallGraph.vertex_module/1)
    |> Enum.uniq()
    |> Enum.map(&module_apps[&1])
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.map(fn app -> {app, Application.spec(app, :vsn)} end)
    |> Enum.reject(fn {_app, vsn} -> is_nil(vsn) end)
    |> Enum.map(fn {app, vsn} -> {app, to_string(vsn)} end)
    |> Enum.sort()
  end

  @doc """
  Builds the call graph the mix tasks that list bundle contents read: the graph of the Elixir and
  Erlang modules the runtime, the broadcast callers and the given pages reach, each built from its
  BEAM file, as the compile task grows its graph. The IR of the Elixir ones is built into the given
  IR PLT when it doesn't hold it.

  The given pages are the only ones the graph knows as pages: any other page counts as a plain module,
  so a link to it doesn't bring its route and params functions.

  Benchmark: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/compiler/build_bundle_call_graph!_2/README.md
  """
  @spec build_bundle_call_graph!(PLT.t(), [module]) :: CallGraph.t()
  def build_bundle_call_graph!(ir_plt, page_modules \\ []) do
    module_info_plt = build_module_info_plt!(PLT.start(), nil)
    put_unlisted_page_infos!(module_info_plt, page_modules)

    # The walk starts from every page the PLT flags, so only the given ones keep the flag.
    for page <- PLT.keys(module_info_plt, %{page?: true}) -- page_modules do
      PLT.put(module_info_plt, page, %{PLT.get!(module_info_plt, page) | page?: false})
    end

    call_graph =
      [
        erlang_info_plt: PLT.start(),
        erlang_js_dir: Path.join([hologram_dir(), "assets", "js", "erlang"]),
        module_info_plt: module_info_plt
      ]
      |> CallGraph.start()
      |> CallGraph.add_non_discoverable_edges()

    broadcast_callers = PLT.keys(module_info_plt, %{broadcast_caller?: true})
    entry_modules = Enum.uniq(page_modules ++ broadcast_callers)

    # Built before the walk, which reads the edges of a broadcast caller to know where to start.
    build_graph_modules!(call_graph, ir_plt, entry_modules)

    build_reach!(call_graph, ir_plt)

    call_graph
  end

  @doc """
  Returns what every bundle depends on besides the modules it carries, apart from Hologram's own
  modules (see `build_bundle_inputs/2`): the client stack traces setting (bundles built with it on
  register module metadata and app versions), the pausable execution setting (the runtime bundle
  ships the scheduler only with it on), the page code sharing setting (with it on, the code several
  pages reach goes into files they share), the version of esbuild, the version of PCRE2 (the runtime
  bundle carries it), the preloaded and the other sticky modules (the code table's script lists them),
  the MD5 of `:unicode_util` (the runtime bundle carries its answers about graphemes), and the mtime
  and size of each of Hologram's JavaScript sources under the `:js_dir` opt (esbuild copies them into
  every bundle).

  The JavaScript sources are compared by mtime and size rather than by content: they belong to a
  dependency, which changes with an upgrade or a fetch, never within a second of a compile.
  """
  @spec build_bundle_inputs(T.opts()) :: %{
          client_stacktraces?: boolean,
          pausable_execution?: boolean,
          esbuild_version: String.t(),
          js_sources: [{String.t(), integer, non_neg_integer}],
          pcre2: String.t(),
          pre_loaded_modules: [module],
          share_page_code?: boolean,
          sticky_modules: [module],
          unicode_util: binary
        }
  def build_bundle_inputs(opts) do
    %{
      client_stacktraces?: Hologram.client_stacktraces?(),
      pausable_execution?: Hologram.pausable_execution?(),
      esbuild_version: Esbuild.version(),
      js_sources: list_js_sources(opts[:js_dir]),
      pcre2: :re.version(),
      pre_loaded_modules: :erlang.pre_loaded(),
      share_page_code?: Hologram.share_page_code?(),
      sticky_modules: list_sticky_modules(),
      unicode_util: :unicode_util.module_info(:md5)
    }
  end

  @doc """
  Returns what every bundle depends on besides the modules it carries: the inputs that need no
  module (see `build_bundle_inputs/1`), the digests of Hologram's own modules, the ones compiled
  from its lib dir, from the given module info PLT (they decide what JavaScript a module is compiled
  to), and the functions of Erlang modules that only the server can run (a call to one is compiled to
  an error, and no digest of a module tells when they change, like when `:cowboy` is no longer
  installed). An Ecto repo's are not among them: they change with an edit of the repo, which rebuilds
  the bundles that call it. Two compiles whose inputs are equal make the same bundle from the same
  modules; the compile task rebuilds every bundle when the inputs differ from the ones its kept bundles
  were built with (see `Hologram.Compiler.Cache.forget_bundles/0`).
  """
  @spec build_bundle_inputs(PLT.t(), T.opts()) :: %{
          client_stacktraces?: boolean,
          pausable_execution?: boolean,
          esbuild_version: String.t(),
          hologram_modules: [{module, integer}],
          js_sources: [{String.t(), integer, non_neg_integer}],
          pcre2: String.t(),
          pre_loaded_modules: [module],
          server_only_erlang_functions: [mfa],
          share_page_code?: boolean,
          sticky_modules: [module],
          unicode_util: binary
        }
  def build_bundle_inputs(module_info_plt, opts) do
    opts
    |> build_bundle_inputs()
    |> Map.merge(%{
      hologram_modules: list_hologram_module_digests(module_info_plt),
      server_only_erlang_functions: ServerOnlyFunctions.list_erlang_mfas()
    })
  end

  @doc """
  Builds the call graph the mix tasks that list a page's bundle contents read, the one the compile task
  lists the pages on: the graph of `build_bundle_call_graph!/2` without the manually ported MFAs and the
  runtime's, with the option rules that are off for the pages (see
  `CallGraph.list_chunk_mfas_with_off_rules/5`). Returns it with the gate the pages are listed with (see
  `Hologram.Compiler.DynamicCallGate`).

  It takes all pages of the project, since the code of any of them can turn a rule off.
  """
  @spec build_bundle_pages_graph!(PLT.t()) :: {CallGraph.t(), DynamicCallGate.t()}
  def build_bundle_pages_graph!(ir_plt) do
    pages = Reflection.list_pages()
    call_graph = build_bundle_call_graph!(ir_plt, pages)
    chunk_reach = build_chunk_reach!(call_graph, ir_plt, pages, Reflection.list_components())

    CallGraph.remove_manually_ported_mfas(call_graph)
    runtime_analysis = CallGraph.runtime_analysis(call_graph)

    # The gate and the rules are taken while the graph still holds the runtime's MFAs.
    gate = %{
      ir_plt: ir_plt,
      pausable_execution?: call_graph.pausable_execution?,
      runtime: CallGraph.runtime_dynamic_calls(call_graph, runtime_analysis, ir_plt)
    }

    {_mfas_by_key, off_rules} =
      CallGraph.list_chunk_mfas_with_off_rules(
        call_graph,
        pages,
        Map.merge(chunk_reach.entries_by_type, chunk_reach.entries_by_callback),
        chunk_reach.client_protocols,
        runtime_analysis
      )

    call_graph
    |> CallGraph.remove_runtime_mfas!(runtime_analysis.shared_mfas)
    |> CallGraph.turn_off_option_rules(off_rules.pages)

    {call_graph, gate}
  end

  @doc """
  Returns every place the project spells an entity operation at, sorted by the asking function: each
  call of `Hologram.Auth.can?/3` or `can?/4` with the line of the call and the operation it names - a
  literal atom, a literal `{name, role}` tuple of atoms, a literal `{:update, field}` or
  `{:update, fields}` tuple, or `{:dynamic}` when the operation is computed and the build cannot read
  it - a tuple rather than an atom, so a name an allow line carries, `:dynamic` included, is never
  mistaken for it.

  Reads every function of each module the given module info PLT marks as an operation asker (see
  `Hologram.Reflection.beam_info/1`), whether or not anything calls it. A module whose every ask
  the Erlang compiler dropped as code that can't run isn't marked. The IR the IR PLT lacks is
  built into it (see `build_missing_ir!/2`), which raises `Hologram.CompileError` for a module
  without debug info.

  ## Options

    * `:modules` - the modules whose asks are read, for a compile that validated the rest already;
      every module's are read without it (default: none).
  """
  @spec operation_asks(PLT.t(), PLT.t(), T.opts()) ::
          list(%{mfa: mfa, line: integer | nil, operation: Entity.operation() | {:dynamic}})
  def operation_asks(module_info_plt, ir_plt, opts \\ []) do
    modules =
      module_info_plt
      |> PLT.keys(%{operation_asker?: true})
      |> scope_modules(opts[:modules])
      |> Enum.sort()

    build_missing_ir!(ir_plt, modules)

    Enum.flat_map(modules, &module_operation_asks(&1, ir_plt))
  end

  @doc """
  Returns the optional runtime subsystems: the hand-written runtime modules a build ships only when
  it needs them, by key, each with its file under the js dir, its class, the name of the
  static the runtime reads it through, the runtime class that owns the static, the Elixir modules
  whose manually ported functions ship only with it and the struct types it builds itself.
  """
  @spec optional_runtime_subsystems() ::
          keyword(%{
            class: String.t(),
            file: String.t(),
            handle: String.t(),
            owner: String.t(),
            ported_modules: [module],
            struct_modules: [module]
          })
  def optional_runtime_subsystems, do: @optional_runtime_subsystems

  @doc """
  Returns the pages that can check permissions on the CLIENT - the ones whose bundled code
  reaches one of `permission_mfas/0`: a permission check, which reads the rules and the server's
  verdicts, and the grant rows when the model has a grant store, a role check, which reads grant
  rows, or a grant verb, which asks the same gate locally before it writes. The pages keep the order
  they are given in. With no page, the graph is not read.

  Takes each page's reach as `list_reach_by_page/3` lists it, on the graph without the manually ported
  functions. A page listed with the `:impls?` opt also counts for a check that only a protocol
  implementation for a struct type makes. The lists follow what the bundles ship, so a `can?` reached
  only from command handlers, which run on the server, does not count.

  Every permission MFA is manually ported, so the lists don't name one. The given call graph, the one
  BEFORE manually ported MFAs are removed, says which of the listed MFAs call one. No walk of that
  graph is needed, and one would also follow the Elixir bodies of the ported functions, which don't
  run on the client.

  Whether the app has a grant store at all is not asked here: a data model with no user entity
  type has none - the framework's grant entity joins the data model only with one - and what syncs
  the grant rows checks that where it reads this list (see `build_sync_constants/3`).
  """
  @spec pages_checking_permissions([{module, page_reach}], CallGraph.t()) :: [module]
  def pages_checking_permissions([], _call_graph), do: []

  def pages_checking_permissions(reach_by_page, call_graph) do
    callers = CallGraph.list_callers(call_graph, @permission_mfas)

    for {page_module, reach} <- reach_by_page,
        impl_mfas = Map.get(reach, :impl_mfas, []),
        Enum.any?(reach.mfas, &MapSet.member?(callers, &1)) or
          Enum.any?(impl_mfas, &MapSet.member?(callers, &1)) do
      page_module
    end
  end

  @doc """
  Returns true when some page checks permissions on the client, or false otherwise - from what the
  data layer keeps of each page's reach (see `build_kept_page_reach/4`).

  What it gates is build-wide: the related rows a checking query embeds beside the rows it returns
  (see `Hologram.Query.Window.embed/2`), the types sync sends for the rules to read, and the
  server's verdicts its rows carry. The rules and roles ship with every build that has a data model (see
  `build_sync_constants/3`).

  Whether the data model has a grant store is not asked: one with no user entity type has none,
  but its pages still check rules that name no role - an app with no logins calls `can?/3` for
  the anonymous session, and the browser answers it from the server's verdicts like any other. What
  needs the grant store, the grant type's rows, checks for it on its own (see
  `build_sync_constants/3`).
  """
  @spec permission_checking?(%{module => kept_page_reach}) :: boolean
  def permission_checking?(reach_by_page) do
    Enum.any?(reach_by_page, fn {_page_module, reach} -> reach.checks_permissions? end)
  end

  @doc false
  @spec permission_mfas() :: list(mfa)
  # Read by the test that pins every permission MFA as a manually ported one: a page reaching one
  # of these in client code would otherwise have the verb's server call tree transpiled into its
  # bundle, down to a NIF. The two lists live in two modules for two reasons, and this is the
  # invariant that ties them.
  def permission_mfas, do: @permission_mfas

  @doc false
  @spec server_only_mfas() :: list(mfa)
  # None of these may be manually ported: a ported function leaves the graph the reach is listed
  # on, so the check could never see a page reaching it.
  defdelegate server_only_mfas, to: CallGraph

  @doc """
  Refuses a page whose client code reaches a function that runs only on the server, or returns :ok.

  Takes each page's reach as the compile task lists it. Command handlers and the initialization a
  page or component runs on the server are not part of a page's reach, so a call made there
  passes. A function that runs only on the server reached from client code would have its server
  call tree transpiled into the page's bundle, down to the database driver, and fail in the
  browser when the code runs - the build fails instead, naming the page and the function. The
  pages are judged in module order, so the same build always names the same page.

  Raises Hologram.CompileError.
  """
  @spec validate_server_only_mfas!([{module, page_reach}]) :: :ok
  def validate_server_only_mfas!(reach_by_page) do
    server_only_mfas = CallGraph.server_only_mfas()

    reach_by_page
    |> Enum.sort_by(fn {page_module, _reach} -> page_module end)
    |> Enum.each(fn {page_module, %{mfas: mfas}} ->
      case Enum.find(mfas, &(&1 in server_only_mfas)) do
        nil -> :ok
        mfa -> raise Hologram.CompileError, message: server_only_mfa_message(page_module, mfa)
      end
    end)
  end

  @doc """
  Builds JavaScript code for a chunk: a script holding the given MFAs, which are the code a set of
  struct types shares, of their struct functions, an exception type's `message/1` and their
  protocol implementations, the code a set of exception callbacks shares (see
  `group_mfas_by_signature/1`), or the code a set of pages shares (see
  `Hologram.Compiler.SharedPageCode`).

  The script does not define its functions when it runs: it leaves them, with its own digest, for
  the runtime to define, and announces itself with a `hologram:scriptLoaded` event (see
  `assets/js/script_registry.mjs`). A chunk can run before the runtime does, and neither needs to
  know the other's name: the digest is read from the file name of the script element running it
  (see `Hologram.Router.Helpers.chunk_bundle_path/1`), since a file cannot hold the hash of its
  own content.

  It carries no timing code, unlike the page and runtime scripts: a document can load many chunks,
  and the bundler would put a copy of the timer in each.

  It registers the atoms that its function bodies name (see `Hologram.Compiler.BodyAtoms.list/1`),
  whether or not a page looks up atoms: a chunk can load long after the page, whose list can't know
  of it. Only the pages that share a chunk of page code load it, so when none of them needs its atoms,
  a false `:list_atoms?` opt leaves them out (default: true). The atoms the runtime names are in a
  chunk of their own (see `build_runtime_atoms_js/1`).

  With a true `:shared_page_code?` opt (default: false) the script announces itself as code that pages
  share, which a page's snapshot saves only when the page itself uses it (see
  `PageCode.snapshotChunkDigests()` in `assets/js/page_code.mjs`).

  Takes the other options `build_page_js/4` takes, but for `:reach_mfas` and `:ref_names`.

  The regex chunks are built by `build_regex_engine_js/1`, `build_regex_compiler_js/1`,
  `build_regex_unicode_js/1` and `build_regex_used_unicode_js/2` instead, and the file system's by
  `build_file_system_js/1`.
  """
  @spec build_chunk_js([mfa], PLT.t(), mfa_sets, T.opts()) :: String.t()
  def build_chunk_js(mfas, ir_plt, mfa_sets, opts) do
    %{defs: defs, import_statements: import_statements} =
      render_script_parts(mfas, ir_plt, mfa_sets, opts)

    atom_list =
      if Keyword.get(opts, :list_atoms?, true) do
        defs
        |> BodyAtoms.list()
        |> render_atom_list()
      else
        ""
      end

    announcement =
      render_script_announcement(defs <> atom_list,
        shared_page_code?: Keyword.get(opts, :shared_page_code?, false)
      )

    """
    "use strict";#{import_statements}

    #{announcement}\
    """
  end

  @doc """
  Grows the call graph until it holds the code of every chunk (see `CallGraph.build_chunk_reach/4`),
  building the IR of each Elixir module the walk asks for into the IR PLT first, and returns what
  that walk returns: the chunks' entry vertices by type and by exception callback, the client protocols,
  the modules built and what it reached.
  Erlang modules and Elixir modules that the graph's module info PLT doesn't hold are built as in
  `build_reach!/2`.
  """
  @spec build_chunk_reach!(CallGraph.t(), PLT.t(), [module], [module]) ::
          CallGraph.chunk_reach()
  def build_chunk_reach!(call_graph, ir_plt, pages, components) do
    CallGraph.build_chunk_reach(
      call_graph,
      pages,
      components,
      &build_graph_modules!(call_graph, ir_plt, &1)
    )
  end

  @doc """
  Builds the chunk registry PLT, which says which chunks to load, and returns it with the path of
  its dump in the `:build_dir` opt:

    * `{:type, type}` - the digests of the chunks a struct type needs, sorted: every chunk whose
      signature holds the type, and the regex chunks, the chunk of the runtime's atoms, the code
      table's and the file system's when those need them. A type no chunk's signature holds has no
      entry. `Regex` needs the regex engine's too, since the client runs the regexes the server sends
      it. They come
      parsed, so it doesn't need the regex compiler's. But they can use any Unicode property, so it
      needs the regex Unicode data's.

    * `{:exception, type}` and `{:blame, type}` - the digests of the chunks the `exception/1` or the
      `blame/2` of an exception type needs besides the type's own, sorted, with the regex chunks,
      the chunk of the runtime's atoms, the code scripts' and the file system's as for a type. They
      leave out what the type's own chunks hold, so whoever loads them must load the type's too. A
      callback no chunk's signature holds has no entry, and no page preloads a chunk made for callbacks.

    * `{:page, page}` - the digests of the chunks a page preloads, sorted: the ones its own types
      need and the ones the given shared types need. A page that preloads none has an empty list.
      `Regex` among those types doesn't bring the engine: a page's code can name it, to match on
      it say, and never hold a regex. The page's types hold `:regex_engine` when its code makes one,
      and `:regex_compiler` when its code compiles one from a string. They hold `:runtime_atoms` when
      its code looks up atoms, `:file_system` when it uses the client's file system, and the code
      scripts it needs (see `list_code_scripts/1`). The chunks of the code the page shares with other
      pages are listed too.

    * `:chunks_digest` - a digest of the build's chunks: the first 16 bytes of the SHA-256 of
      their digests, sorted and joined with commas, as lowercase hex. It changes when any chunk's
      code does, and a build with no chunks has one too. The server sends it to the client with
      every page, and the client stamps page snapshots with the document's.

  The compile task adds three more items:

    * `:build_digest` - a digest of all the bundles the build serves (see `build_digest/1`).

    * `:ported_functions` - the names of the manually ported Elixir functions that the runtime the
      build serves defines (see `list_runtime_ported_function_names/2`).

    * `:ported_functions_digest` - the digest of those names (see `ported_functions_digest/1`), which
      the runtime has too.

  Whatever needs the regex compiler's chunk also gets the `:regex_unicode` one, since a string can
  name any Unicode property. Whatever needs only the regex engine's gets the `:regex_used_unicode`
  one, when there is one: the regexes that the app's code holds use no other properties.

  A chunk's digest names its file (see `Hologram.Router.Helpers.chunk_bundle_path/1`).

  Takes the chunks' bundle infos by signature (see `bundle/4`), each page's types (see
  `CallGraph.list_page_reach/5`) and the types every page needs: the struct types the runtime's
  eager code names and the ones only its error code names that have an implementation of a client
  protocol (see `CallGraph.runtime_analysis/1` and `list_impl_types/1`), the ones whose
  implementations run on synced rows (see `merge_held_chunks/2`), the regex scripts every page
  needs (see `list_shared_regex_scripts/3`) and the code scripts the runtime's code needs (see
  `list_code_scripts/1`). The types and callbacks whose chunks make regex patterns are the
  `:pattern_making_types` opt, each with the regex scripts it needs (see
  `list_pattern_making_types/2`), the ones whose chunks look up atoms are the `:atom_lookup_types`
  opt (see `list_atom_lookup_types/1`), the ones whose chunks need code scripts are the
  `:code_script_types` opt, each with the ones it needs (see `list_code_script_types/1`), and the
  ones whose chunks use the file system are the `:file_system_types` opt (see
  `list_file_system_types/1`). The digests of the chunks with the code that pages share (see
  `create_shared_page_entry_files/4`) are the `:shared_digests_by_page` opt, by the pages that load
  them.
  """
  @spec build_chunk_registry_plt(
          %{CallGraph.chunk_signature() => map},
          %{module => [module]},
          Enumerable.t(module),
          T.opts()
        ) :: {PLT.t(), T.file_path()}
  def build_chunk_registry_plt(
        bundle_infos_by_signature,
        chunk_types_by_page,
        shared_types,
        opts
      ) do
    atom_scripts_by_key = Map.new(opts[:atom_lookup_types] || [], &{&1, [:runtime_atoms]})
    file_scripts_by_key = Map.new(opts[:file_system_types] || [], &{&1, [:file_system]})
    shared_digests_by_page = opts[:shared_digests_by_page] || %{}

    digests_by_key =
      bundle_infos_by_signature
      |> Enum.flat_map(fn {signature, bundle_info} ->
        Enum.map(signature, &{&1, bundle_info.digest})
      end)
      |> Enum.sort()
      |> Enum.group_by(fn {key, _digest} -> key end, fn {_key, digest} -> digest end)
      |> put_script_digests(opts[:pattern_making_types] || %{})
      |> put_script_digests(atom_scripts_by_key)
      |> put_script_digests(file_scripts_by_key)
      |> put_script_digests(opts[:code_script_types] || %{})

    page_items =
      Enum.map(chunk_types_by_page, fn {page, types} ->
        digests =
          types
          |> Enum.concat(shared_types)
          |> Enum.flat_map(&Map.get(digests_by_key, &1, []))
          |> Enum.uniq()
          |> Enum.sort()

        page_digests =
          digests
          |> put_regex_unicode_digests(digests_by_key)
          |> merge_digests(Map.get(shared_digests_by_page, page, []))

        {{:page, page}, page_digests}
      end)

    # After the page items, which Regex must not bring the engine to: the runtime's code names it,
    # so every page would preload the engine.
    chunk_items =
      digests_by_key
      |> put_regex_digests()
      |> Enum.map(fn
        {script, digests} when script in @regex_scripts ->
          {{:type, script}, digests}

        {{_callback, _type} = key, digests} ->
          {key, put_regex_unicode_digests(digests, digests_by_key)}

        {type, digests} ->
          {{:type, type}, put_regex_unicode_digests(digests, digests_by_key)}
      end)

    shared_digests = Enum.flat_map(shared_digests_by_page, fn {_page, digests} -> digests end)

    chunks_digest =
      bundle_infos_by_signature
      |> Map.values()
      |> Enum.map(& &1.digest)
      |> merge_digests(shared_digests)
      |> Enum.join(",")
      |> CryptographicUtils.short_digest(16)

    items = [{:chunks_digest, chunks_digest} | chunk_items ++ page_items]

    chunk_registry_plt = PLT.start(items: items, supervisor: opts[:supervisor])

    chunk_registry_plt_dump_path =
      Path.join([opts[:build_dir], Reflection.chunk_registry_plt_dump_file_name()])

    {chunk_registry_plt, chunk_registry_plt_dump_path}
  end

  @doc """
  Builds the JavaScript source of the code loader's script, a chunk of its own (see
  `put_code_chunks/1`), built like the regex engine's (see `build_regex_engine_js/1`). Whatever needs
  it needs the code table's script too, which can run before it or after it.
  """
  @spec build_code_loader_js(T.file_path()) :: String.t()
  def build_code_loader_js(js_dir) do
    defs =
      "CodeLoader.install({ERTS, HologramBoxedError, HologramInterpreterError, Interpreter, Type});"

    """
    "use strict";

    import CodeLoader from "#{js_dir}/erts/code_loader.mjs";

    #{render_script_announcement(defs)}\
    """
  end

  @doc """
  Builds the JavaScript source of the code table's script, a chunk of its own (see
  `put_code_chunks/1`), built like the regex engine's (see `build_regex_engine_js/1`). It also
  carries the names of the modules that `:erlang.pre_loaded/0` gives on the server, and of the other
  modules that are sticky there: all those of kernel, stdlib and compiler, whichever a page has, since
  the pages share the script.
  """
  @spec build_code_table_js(T.file_path()) :: String.t()
  def build_code_table_js(js_dir) do
    pre_loaded_names = Enum.map(:erlang.pre_loaded(), &Atom.to_string/1)
    sticky_names = Enum.map(list_sticky_modules(), &Atom.to_string/1)

    defs =
      render_block("""
      CodeTable.install({ERTS, Interpreter, Type});
      CodeTable.preLoadedNames = #{Jason.encode!(pre_loaded_names)};
      CodeTable.stickyNames = #{Jason.encode!(sticky_names)};
      """)

    """
    "use strict";

    import CodeTable from "#{js_dir}/erts/code_table.mjs";

    #{render_script_announcement(defs)}\
    """
  end

  @doc """
  Builds the JavaScript source of the data model bundle from the given statement, which sets the
  client's data layer constants (see `build_sync_constants_js/1`).

  The statement cannot run when the bundle does: the terms it builds need the runtime's classes,
  and the bundle can run before the runtime has. So the bundle leaves a function behind that runs
  the statement given the runtime's classes, and dispatches `hologram:dataModelLoaded`, and the
  runtime calls the function before it boots (see `PageCode.defineDataModel()` in
  `assets/js/page_code.mjs`).
  """
  @spec build_data_model_js(String.t()) :: String.t()
  def build_data_model_js(sync_constants_js) do
    # The function is in parentheses for the same reason as a script's define function (see
    # render_script_announcement/1). A web worker has no document to dispatch the event on.
    """
    "use strict";

    globalThis.Hologram ??= {};

    globalThis.Hologram.pendingDataModel = ((deps) => {
      #{render_script_deps(2)}

      #{sync_constants_js}
    });

    globalThis.document?.dispatchEvent(new CustomEvent("hologram:dataModelLoaded"));\
    """
  end

  @doc """
  Builds the digest of a whole build from the bundles it serves, given as maps with the
  `:static_bundle_path` of each: the first 16 bytes of the SHA-256 of their file names, each once,
  sorted and joined with commas, as lowercase hex.

  A bundle's file name holds the digest of its content, and a page's holds the page's name too, so the
  same files give the same digest, whatever their order, and it changes when any bundle does, when a
  page or a chunk is added or removed, and when two pages swap their bundles.
  """
  @spec build_digest(Enumerable.t(%{:static_bundle_path => T.file_path(), optional(atom) => any})) ::
          String.t()
  def build_digest(bundle_infos) do
    bundle_infos
    |> Enum.map(&Path.basename(&1.static_bundle_path))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.join(",")
    |> CryptographicUtils.short_digest(16)
  end

  @doc """
  Builds the JavaScript source of the error bundle, with the functions that only error reporting
  needs (the `:error_mfas` of `CallGraph.runtime_analysis/1`) and the hand ports that only it needs.

  The script runs none of its definitions: it leaves them in `globalThis.Hologram.pendingErrorCode`
  for the runtime, which defines them at the first error that needs one (see
  `assets/js/error_code.mjs`). Until then the runtime has a stub for each (see `list_error_stubs/3`).
  The function isn't in parentheses like the one of a page or a chunk, so that V8 doesn't compile it
  before it's needed. The script doesn't read its own element, since the runtime can also run it as an
  inline one.

  The field names of the struct types it defines are in the runtime script, which inspects such
  structs without it.

  Takes the options `build_page_js/4` takes, but for `:copy_mfas`, `:list_atoms?`, `:reach_mfas` and
  `:ref_names`.
  """
  @spec build_error_bundle_js([mfa], PLT.t(), mfa_sets, T.opts()) :: String.t()
  def build_error_bundle_js(error_mfas, ir_plt, mfa_sets, opts) do
    js_dir = Keyword.fetch!(opts, :js_dir)

    %{defs: defs, import_statements: import_statements} =
      render_script_parts(
        error_mfas,
        ir_plt,
        mfa_sets,
        Keyword.merge(opts, keep_js_bindings?: true, struct_fields?: false)
      )

    ported_functions =
      render_ported_functions(CallGraph.error_manually_ported_elixir_mfas(), js_dir)

    # The entries come before the functions, since BodyAtoms.list_all/1 reads the strings after the code
    # of a hand-ported Erlang function as its atoms.
    """
    "use strict";

    import ErrorPorts from "#{js_dir}/elixir/error_ports.mjs";#{import_statements}

    #{ported_functions.import_statements}

    globalThis.Hologram.pendingErrorCode = (deps) => {
      #{render_script_deps(2)}

    ErrorPorts.entries = #{ported_functions.entries};#{defs}

    ErrorPorts.provideDeps({Bitstring, HologramBoxedError, Interpreter, Type});
    ErrorPorts.define();
    };\
    """
  end

  @doc """
  Builds the given modules into the call graph from their BEAM files and returns it. It builds only
  them, not the modules they reach (see `build_reach!/2`), and needs an Erlang info PLT on the call
  graph, where their infos go.

  The IR of every given Elixir module, full or library IR (see `build_missing_module_defs!/3`), is
  built into the IR PLT when it doesn't hold it, since the module's dynamic calls are taken from it.
  An Elixir module that has no BEAM file or that the graph's module info PLT doesn't hold only gets its
  info, which says so (see `CompiledErlang.unlisted_info/3`).
  Raises `Hologram.CompileError` naming the module when a module has no debug info.
  """
  @spec build_graph_modules!(CallGraph.t(), PLT.t(), [module]) :: CallGraph.t()
  # The BEAM files are read before the IR is built, so that a module without debug info fails with
  # the error that says how to compile it (see ServerOnlyDefaults.hide/1), not with the one of
  # build_missing_module_defs!/3.
  def build_graph_modules!(call_graph, ir_plt, modules) do
    infos = list_beam_infos(call_graph, modules)
    build_missing_module_defs!(ir_plt, list_ir_modules(infos), call_graph.module_info_plt)

    TaskUtils.map_concurrently(infos, fn {module, info} ->
      build_erlang_graph_module!(call_graph, ir_plt, module, info)
    end)

    call_graph
  end

  @doc """
  Builds the JavaScript source of the script with the class for the client's files. It's a chunk of
  its own (see `put_file_system_chunk/1`), built like the regex engine's (see
  `build_regex_engine_js/1`), which only the pages and the types whose code uses the file system
  load.
  """
  @spec build_file_system_js(T.file_path()) :: String.t()
  def build_file_system_js(js_dir) do
    defs =
      render_block("""
      FileSystem.provideDeps({
        Bitstring,
        DroppedFileRegistry: deps.DroppedFileRegistry,
        ERTS,
        Type,
      });

      ERTS.fileSystem = FileSystem;
      """)

    """
    "use strict";

    import FileSystem from "#{js_dir}/file_system.mjs";

    #{render_script_announcement(defs)}\
    """
  end

  @doc """
  Returns the access needs of the statements the server runs that the build knows of (see
  `Hologram.DB.IndexPlan.needs/3`), given the shapes of the queries the code writes (see
  `list_query_shapes/3`):

    * each synced type's fill, policied,
    * each entity type bare, as `DB.read/1` reads it, raw and policied,
    * each query chain the code writes, raw, after each of its stages (see
      `Hologram.Compiler.QueryChains.terms/1`) - read wherever it is written, a derived field's
      body included, so a chain only the browser reads can add an index no statement uses, which
      costs writes where missing one would cost a scan. A stage that refuses its query gives
      nothing, nor do the ones after it, and nor does a shape on a type the mapping doesn't hold.

  Policied is under the read rules of a logged-in session and of an anonymous one. The read rules
  give the needs a policied read of any shape shares, so a query the code writes - raw, policied
  as `DB.read/1` reads it, or as a derived field's render reads it - needs no more than its raw
  needs and its type's bare ones. A query built at run time, which has no shape, has its type's
  bare needs.
  """
  @spec build_index_needs(list(module), list(QueryChains.shape()), %{module => %{atom => any}}) ::
          list(IndexPlan.need())
  def build_index_needs(synced_types, query_shapes, mapping) do
    fill_terms = Enum.map(synced_types, &Fill.term(&1, synced_types))

    bare_terms =
      mapping
      |> Map.keys()
      |> Enum.sort()
      |> Enum.map(&Stage.normalize/1)

    server_terms =
      for shape <- query_shapes,
          term <- QueryChains.terms(shape),
          Map.has_key?(mapping, term.entity),
          do: term

    raw_needs = Enum.flat_map(bare_terms ++ server_terms, &IndexPlan.needs(&1, mapping))
    policied_needs = Enum.flat_map(fill_terms ++ bare_terms, &policied_needs(&1, mapping))

    Enum.uniq(raw_needs ++ policied_needs)
  end

  @doc """
  Builds the index needs PLT, whose one item is the access needs the build derived (see
  `build_index_needs/3`), and returns it with the path to dump it at.
  """
  @spec build_index_needs_plt(list(IndexPlan.need()), T.opts()) :: {PLT.t(), T.file_path()}
  def build_index_needs_plt(index_needs, opts) do
    plt = PLT.start(items: [needs: index_needs], supervisor: opts[:supervisor])
    dump_path = Path.join([opts[:build_dir], Reflection.index_needs_plt_dump_file_name()])

    {plt, dump_path}
  end

  @doc """
  Builds IR persistent lookup table (PLT) of all modules in the project.
  Pass `modules:` to build IR for exactly those modules instead of listing them; the compile task passes the
  module info PLT's keys.
  Pass `plt:` to fill an existing PLT instead of starting one; the compile task passes the PLT it keeps between
  compiles.
  A module with a consolidated beam (see `Hologram.Reflection.list_consolidated_beams/0`) is read from it,
  whatever beam the VM loaded the module from, and whether or not the consolidated directory is on the code
  path yet.
  Neither an entity type's struct, its derived `Inspect` implementation, nor a struct literal of it in
  any module holds a default of a server-only attribute in the IR, and nor does a pattern of the whole
  struct. The type's attribute list and the copies of it in module attributes hold neither the default nor
  the attribute's validation options. A policy rule, or a copy of one, doesn't hold the values it
  compares attributes with. See `hide_server_only_defaults/2`.
  Raises `Hologram.CompileError` naming the module when a module has no debug info, which its IR is read from.

  Benchmark: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/compiler/build_ir_plt_0/README.md
  """
  @spec build_ir_plt(T.opts()) :: PLT.t()
  def build_ir_plt(opts \\ []) do
    ir_plt = opts[:plt] || PLT.start(opts)
    modules = opts[:modules] || Reflection.list_elixir_modules()

    consolidated_beams = Reflection.list_consolidated_beams()

    put_module_defs!(ir_plt, modules, consolidated_beams, fn _module -> false end)
  end

  @doc """
  Folds what each page's client code reaches, as `list_reach_by_page/3` lists it, into what the data
  layer keeps of it (see `kept_page_reach`), keyed by page module. A page reads the session user when
  one of the components among the reached modules, told by the given module info PLT, or the page
  itself declares a prop taking it from the context (`from_context: {Hologram, :user}`).
  The pages checking permissions are given as `pages_checking_permissions/2` lists them.

  The atoms are every atom literal in the IR of the functions a page's client code reaches, read
  from the given IR PLT, which the modules it lacks are built into first. They name what the page's
  code reads of the data model without a walk of it: a relationship it includes or a path goes
  through, a derived field it reads, a field a template reads off a row (see
  `build_sync_constants/3`). Every function is read but Elixir's and Hologram's, which never name
  the app's model, and the generated functions of entity types and Ecto schemas
  (`__relationships__/0`, `__schema__/1` and the like), which name every relationship and field
  their module declares. A function is read with the ones it calls in its module, since the graph
  lacks the calls erlc inlined. Kept whole, not narrowed to the names the model declares now: a model
  change derives again without listing the pages again. A function many pages reach is read once.

  The functions a page reaches through protocol implementations (see `list_reach_by_page/3`) are read
  the same way, since they run in the browser too. The modules they count as naming are the ones they
  spell, not the ones they reach, and an implementation doesn't name the type it's written for: a
  `to_string` matching `%AuditLog{}` doesn't make a type only server code names sync. A query
  written in one piece in such a function does name its root, its own type included. The
  implementations of the types a page holds only through rows are read by `fold_held_impls/5`.

  Benchmark: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/compiler/build_kept_page_reach_4/README.md
  """
  @spec build_kept_page_reach([{module, page_reach}], [module], PLT.t(), PLT.t()) :: %{
          module => kept_page_reach
        }
  def build_kept_page_reach(reach_by_page, permission_checking_pages, module_info_plt, ir_plt) do
    checking_pages = MapSet.new(permission_checking_pages)
    read_by_mfa = read_by_mfa(reach_by_page, module_info_plt, ir_plt)
    read_of = &Map.get(read_by_mfa, &1, %{atoms: MapSet.new(), chains: [], names: MapSet.new()})

    Map.new(reach_by_page, fn {page_module, reach} ->
      impl_mfas = Map.get(reach, :impl_mfas, [])
      impl_reads = Enum.map(impl_mfas, read_of)
      reads = Enum.map(reach.mfas, read_of) ++ impl_reads

      modules =
        reach
        |> list_reached_modules()
        |> MapSet.new()
        |> MapSet.union(impl_named_modules(impl_reads))

      impl_modules = MapSet.new(impl_mfas, fn {module, _function, _arity} -> module end)

      components =
        modules
        |> MapSet.union(impl_modules)
        |> reached_components(module_info_plt)
        |> Enum.concat([page_module])

      atoms = Enum.reduce(reads, MapSet.new(), &MapSet.union(&2, &1.atoms))

      query_chains =
        reads
        |> Enum.flat_map(& &1.chains)
        |> Enum.uniq()

      kept_reach = %{
        atoms: atoms,
        checks_permissions?: MapSet.member?(checking_pages, page_module),
        impl_modules: impl_modules,
        modules: modules,
        query_chains: query_chains,
        reads_session_user?: Enum.any?(components, &reads_session_user?/1)
      }

      {page_module, kept_reach}
    end)
  end

  @doc """
  Returns what the data layer reads of each given list of MFAs a walk of protocol implementations
  listed (see `CallGraph.list_page_impl_mfas/6`), by the rules `build_kept_page_reach/4` reads a
  page's implementations with: the modules they name are the ones they spell, minus an
  implementation's own type, plus the roots of the queries they write in one piece.

  Give it the call graph BEFORE manually ported MFAs are removed, which says which of the MFAs call
  a permission function (see `pages_checking_permissions/2`).
  """
  @spec read_impl_mfas(%{key => [mfa]}, CallGraph.t(), PLT.t()) :: %{key => impl_read}
        when key: term
  def read_impl_mfas(mfas_by_key, _call_graph, _ir_plt) when mfas_by_key == %{}, do: %{}

  def read_impl_mfas(mfas_by_key, call_graph, ir_plt) do
    module_info_plt = CallGraph.module_info_plt(call_graph)
    callers = CallGraph.list_callers(call_graph, @permission_mfas)

    read_by_mfa =
      mfas_by_key
      |> Enum.map(fn {key, mfas} -> {key, %{mfas: mfas}} end)
      |> read_by_mfa(module_info_plt, ir_plt)

    Map.new(mfas_by_key, fn {key, mfas} ->
      reads =
        mfas
        |> Enum.map(&Map.get(read_by_mfa, &1))
        |> Enum.reject(&is_nil/1)

      names = impl_named_modules(reads)

      components =
        mfas
        |> MapSet.new(fn {module, _function, _arity} -> module end)
        |> MapSet.union(names)
        |> reached_components(module_info_plt)

      read = %{
        atoms: Enum.reduce(reads, MapSet.new(), &MapSet.union(&2, &1.atoms)),
        checks_permissions?: Enum.any?(mfas, &MapSet.member?(callers, &1)),
        names: names,
        query_chains:
          reads
          |> Enum.flat_map(& &1.chains)
          |> Enum.uniq(),
        reads_session_user?: Enum.any?(components, &reads_session_user?/1)
      }

      {key, read}
    end)
  end

  @doc """
  Folds into each page's kept reach what the protocol implementations of the types it holds through
  rows read, so that the synced types, the page types, the permission check and the query check
  count that code like the page's own. Returns the folded reach and the walks it took.

  A page holds the types its code reaches by name, a relationship's target included, which the
  page's own walk of the implementations doesn't count (see `CallGraph.list_page_impl_mfas/6`). So
  the page is walked again with them as extra types, by the same rules: an implementation is
  entered per protocol function the code reaches, and only for a type the page can hold. A type
  only rules read isn't held: no code reads its rows by a name the build sees, and rules run with no
  protocol dispatch. Nor is a type no session may read, since no row of it reaches a browser. The
  structs a held row's fields are count as held too (see `list_row_types/1`), so an implementation
  an app writes for `Date` is read like one for an entity type.

  What an implementation names can bring more types, whose implementations can name more, so it
  repeats until no page's held types change. Each read goes onto the page's reach as given, so a
  reach kept from before folding holds no name of an implementation or relationship since removed.

  A walk among the given kept ones, by page and held types, is reused.

  Give it the graph without the manually ported functions, as `CallGraph.list_page_impl_mfas/6`
  asks, and the call graph before they are removed (see `read_impl_mfas/3`).
  """
  @spec fold_held_impls(
          %{module => kept_page_reach},
          held_impl_walks,
          CallGraph.t(),
          CallGraph.t(),
          PLT.t()
        ) :: {%{module => kept_page_reach}, held_impl_walks}
  def fold_held_impls(reach_by_page, kept_walks, split_graph, call_graph, ir_plt) do
    module_info_plt = CallGraph.module_info_plt(call_graph)

    analyses = PLT.start()

    try do
      CallGraph.with_shared_graph(split_graph, fn read_graph ->
        context = %{
          analyses: analyses,
          call_graph: call_graph,
          ir_plt: ir_plt,
          kept_walks: kept_walks,
          module_info_plt: module_info_plt,
          read_graph: read_graph,
          seeds:
            CallGraph.page_impl_seeds(read_graph.(), module_info_plt,
              server_only_functions: call_graph.server_only_functions
            )
        }

        fold_held_impl_rounds(reach_by_page, reach_by_page, %{}, context)
      end)
    after
      PLT.stop(analyses)
    end
  end

  @doc """
  Raises Hologram.CompileError when a query a page's client code writes in one piece is one no
  browser may run (see `Hologram.Compiler.QueryChains.validate!/2`), from what the data layer keeps
  of each page's reach (see `build_kept_page_reach/4`). Every page's queries are checked, kept ones
  included, since what a query may ask for moves with the data model; a query many pages reach is
  checked once.
  """
  @spec validate_query_chains!(%{module => kept_page_reach}, PLT.t() | nil) :: :ok
  def validate_query_chains!(reach_by_page, module_info_plt) do
    reach_by_page
    |> Enum.flat_map(fn {_page_module, reach} -> reach.query_chains end)
    |> Enum.uniq()
    |> Enum.sort_by(fn chain -> chain.mfa end)
    |> Enum.each(&QueryChains.validate!(&1, module_info_plt))
  end

  @doc """
  Builds the IR of the given modules that the IR PLT does not hold yet, and returns the PLT. The compile task
  calls it for the modules it is about to read, once the call graph says which they are. When the PLT holds
  every given module, it returns the PLT without reading the code path.

  Benchmark: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/compiler/build_missing_ir!_2/README.md
  """
  @spec build_missing_ir!(PLT.t(), [module]) :: PLT.t()
  def build_missing_ir!(ir_plt, modules) do
    # Asked before building: build_ir_plt/1 lists the consolidated beams first, which
    # costs more than reading a module's IR from the PLT.
    case Enum.reject(modules, &PLT.member?(ir_plt, &1)) do
      [] -> ir_plt
      missing_modules -> build_ir_plt(plt: ir_plt, modules: missing_modules)
    end
  end

  @doc """
  Builds what `CallGraph.beam_module_def/2` reads of the given Elixir modules and the IR PLT does not hold
  yet, and returns the PLT. It's for the readers that need only what the call graph and the clause heads
  take from the IR. The ones that read whole function bodies call `build_missing_ir!/2`.

  Elixir's and Hologram's own modules get library IR (see `Hologram.Compiler.LibraryIR`), with the clause
  heads of all their functions when client stacktraces are on, and the rest, protocols with a consolidated
  beam among them, get full IR. So does a module the given module info PLT doesn't hold, and every module
  without that PLT. A module the IR PLT holds full IR of gets nothing.

  Raises `Hologram.CompileError` naming the module when a module has no debug info.
  """
  @spec build_missing_module_defs!(PLT.t(), [module], PLT.t() | nil) :: PLT.t()
  def build_missing_module_defs!(ir_plt, modules, module_info_plt) do
    # Asked before building, for the reason build_missing_ir!/2 gives.
    case Enum.reject(modules, &module_def?(ir_plt, &1)) do
      [] ->
        ir_plt

      missing_modules ->
        consolidated_beams = Reflection.list_consolidated_beams()

        put_module_defs!(
          ir_plt,
          missing_modules,
          consolidated_beams,
          library_module_checker(module_info_plt, consolidated_beams)
        )
    end
  end

  @doc """
  Builds a persistent lookup table (PLT) holding, for every Elixir module in the project, the info the compiler
  needs before building IR: see `Hologram.Reflection.beam_info/1` for the entry shape.

  Each module's BEAM is read once. A module whose entry in `old_plt` has the same mtime and size as its BEAM
  now, and whose BEAM was last written at least a second before `dumped_at` (the mtime of the dump `old_plt`
  was loaded from, in posix seconds), reuses that entry without reading the BEAM. Pass nil as `dumped_at` to
  read every BEAM. A module with a consolidated beam (see `Hologram.Reflection.list_consolidated_beams/0`) is
  read from it, whatever beam the VM loaded the module from, and whether or not the consolidated directory is
  on the code path yet. The modules in the `:ignored_modules` option, a `MapSet`, get no entry.
  """
  @spec build_module_info_plt!(PLT.t(), non_neg_integer | nil, T.opts()) :: PLT.t()
  def build_module_info_plt!(old_plt, dumped_at, opts \\ []) do
    new_plt = PLT.start(opts)
    consolidated_beams = Reflection.list_consolidated_beams()
    ignored_modules = opts[:ignored_modules] || MapSet.new()

    # TODO: Remove this flag and the argument it feeds to
    # rebuild_module_info_plt_entry!/6 when resolve_beam_source/2 goes (see
    # the removal note there).
    umbrella? = Reflection.umbrella?()

    Reflection.list_candidate_modules()
    |> Enum.reject(&MapSet.member?(ignored_modules, &1))
    |> TaskUtils.map_concurrently(
      &rebuild_module_info_plt_entry!(
        &1,
        old_plt,
        dumped_at,
        new_plt,
        consolidated_beams,
        umbrella?
      )
    )

    new_plt
  end

  @doc """
  Returns the stack trace metadata of every module in the given module info PLT: its application,
  `nil` when no loaded application lists the module. It's the form
  `Hologram.Compiler.JsCode.encode_module_metadata_registration/2` renders. Computed once per
  compile, so the bundles look each module up instead of asking the VM about it per bundle.
  """
  @spec build_module_metadata(PLT.t()) :: %{module => %{app: atom | nil}}
  def build_module_metadata(module_info_plt) do
    apps = Reflection.list_module_applications()

    for module <- PLT.keys(module_info_plt), into: %{} do
      {module, %{app: apps[module]}}
    end
  end

  @doc """
  Builds page digest PLT, where the keys represent page modules,
  and the values are the digests of their JavaScript bundles (esbuild's content hashes).
  """
  @spec build_page_digest_plt(list(map), T.opts()) :: {PLT.t(), T.file_path()}
  def build_page_digest_plt(bundle_info, opts) do
    page_digest_plt_items =
      for %{bundle_name: "page", entry_name: page_module, digest: digest} <- bundle_info,
          do: {page_module, digest}

    page_digest_plt = PLT.start(items: page_digest_plt_items, supervisor: opts[:supervisor])

    page_digest_plt_dump_path =
      Path.join([opts[:build_dir], Reflection.page_digest_plt_dump_file_name()])

    {page_digest_plt, page_digest_plt_dump_path}
  end

  @doc """
  Builds the page types PLT, where the keys are page modules and the values are the synced types a
  session on each page fills first (see the `:page_types` of `build_sync_constants/3`), and returns
  it with the path to dump it at.
  """
  @spec build_page_types_plt(%{module => list(module)}, T.opts()) :: {PLT.t(), T.file_path()}
  def build_page_types_plt(page_types, opts) do
    plt = PLT.start(items: Map.to_list(page_types), supervisor: opts[:supervisor])
    dump_path = Path.join([opts[:build_dir], Reflection.page_types_plt_dump_file_name()])

    {plt, dump_path}
  end

  @doc """
  Builds the queries PLT, whose items are what a running app reads of the data layer - the derived
  fields' definitions, the entity types sync sends rows of and those of them it sends only the rows
  queries read, and whether a page checks permissions on the client - and returns it with the path
  to dump it at.
  """
  @spec build_queries_plt(%{atom => any}, T.opts()) :: {PLT.t(), T.file_path()}
  def build_queries_plt(queries, opts) do
    plt = PLT.start(items: Map.to_list(queries), supervisor: opts[:supervisor])
    dump_path = Path.join([opts[:build_dir], Reflection.queries_plt_dump_file_name()])

    {plt, dump_path}
  end

  @doc """
  Builds JavaScript code for the given Hologram page.

  The MFAs whose code the script holds are given: the page's reachable ones (see
  `CallGraph.list_page_mfas/5`), or a part of them when other scripts of the page hold the rest. The
  `:reach_mfas` opt has all of them then.

  The script announces itself the way a chunk does (see `build_chunk_js/4`): it leaves its
  function definitions, with its own digest, for the runtime to define. Its digest is in its file
  name too (see `Hologram.Router.Helpers.page_bundle_path/2`).

  When code on the page can look up atoms (see `looks_up_atoms?/1`), the page registers the atoms that
  its function bodies name, so that the lookup finds them before that code runs. The ones the runtime
  names are in a chunk of their own, which a page whose reachable MFAs hold the lookup preloads (see
  `build_runtime_atoms_js/1`).

  ## Options

    * `:compiled_erlang_plt` - a PLT that keeps the JS of the modules compiled from their BEAM files
      for one build, shared by its bundles, which all have the same MFA sets but for the copies a
      page holds (default: none, which compiles them for each bundle).
    * `:erlang_info_plt` - the infos of the Erlang and Elixir modules (see `CompiledErlang.info/3`),
      which say which functions are compiled from a BEAM file (required).
    * `:js_dir` - the directory of Hologram's JavaScript sources, which the page script imports
      from (required).
    * `:list_atoms?` - whether the script registers its atoms even when the page's reachable MFAs
      look up none, because the runtime or a chunk does (default: false).
    * `:module_info_plt` - the module info PLT the bundled modules are classified from; without it
      each module is asked, which reads the BEAM of a module that is not loaded (default: none).
    * `:module_metadata` - the stack trace metadata of modules, as `build_module_metadata/1` returns
      it; the modules it does not hold are read from the loaded modules (default: none).
    * `:copy_mfas` - the functions whose waiting copy the script holds, as
      `list_page_copy_mfas/3` returns them (default: every function in the copy set).
    * `:reach_mfas` - all of the page's reachable MFAs. A protocol's dispatcher names the
      implementations among them, and they decide whether the page looks up atoms (default: the
      given MFAs).
    * `:ref_names` - the page module and the literal refs it renders with its layout, as names with
      their numbers of parts, as `check_template_refs/2` returns them, which the script puts in
      the runtime's element ref registry (default: none).
    * `:runtime_js_binding_modules` - modules whose JS imports are skipped when the imports are
      aggregated, because the runtime script, which every page loads, already registers their
      bindings (default: none).

  Benchmark: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/compiler/build_page_js_4/README.md
  """
  @spec build_page_js([mfa], PLT.t(), mfa_sets, T.opts()) :: String.t()
  def build_page_js(mfas, ir_plt, mfa_sets, opts) do
    js_dir = Keyword.fetch!(opts, :js_dir)

    %{defs: defs, import_statements: import_statements} =
      render_script_parts(mfas, ir_plt, mfa_sets, opts)

    atom_list =
      if opts[:list_atoms?] || looks_up_atoms?(opts[:reach_mfas] || mfas) do
        defs
        |> BodyAtoms.list()
        |> render_atom_list()
      else
        ""
      end

    """
    "use strict";

    import PerformanceTimer from "#{js_dir}/performance_timer.mjs";#{import_statements}

    const startTime = performance.now();

    #{render_script_announcement(defs <> atom_list <> render_page_ref_names(opts[:ref_names]))}

    console.debug("Hologram: page script executed in", PerformanceTimer.diff(startTime));\
    """
  end

  @doc """
  Grows the call graph until it holds every module the pages, the runtime and the broadcast callers
  reach (see `CallGraph.build_reach/2`), building the IR of each Elixir module the walk asks for into
  the IR PLT first, and returns the modules built. An Elixir module that has no BEAM file or that the
  module info PLT doesn't hold, which the walk asks for with an Erlang info PLT on the call graph, gets
  no IR.

  With an Erlang info PLT on the call graph, the walk asks for Erlang modules too. Each one's info
  (see `CompiledErlang.info/3`) is put into that PLT, and the edges of its compiled functions into the
  call graph.
  """
  @spec build_reach!(CallGraph.t(), PLT.t()) :: [module]
  def build_reach!(call_graph, ir_plt) do
    CallGraph.build_reach(call_graph, &build_graph_modules!(call_graph, ir_plt, &1))
  end

  @doc """
  Builds the JavaScript source of the regex compiler's script, which compiles patterns given as
  strings. It's a chunk of its own, built like the regex engine's (see `build_regex_engine_js/1`).
  The compiler reaches the engine through the runtime when it compiles, so the two scripts can be
  defined in any order. It gets the names \\p{...} takes from the running PCRE2.
  """
  @spec build_regex_compiler_js(T.file_path()) :: String.t()
  def build_regex_compiler_js(js_dir) do
    defs =
      render_block("""
      RegexCompiler.provideDeps({Bitstring, ERTS, Type});
      RegexCompiler.providePropertyNames(#{RegexUnicode.names_literal()});
      ERTS.regexCompiler = RegexCompiler;
      """)

    """
    "use strict";

    import RegexCompiler from "#{js_dir}/erts/regex/regex_compiler.mjs";

    #{render_script_announcement(defs)}\
    """
  end

  @doc """
  Builds the JavaScript source of the regex engine's script, a chunk of its own (see
  `put_regex_chunks/2`). Like `build_chunk_js/4`, it leaves its code for the runtime to define. The
  engine gets the runtime's classes then, since a script that imported them would carry a second
  copy of the runtime's state.
  """
  @spec build_regex_engine_js(T.file_path()) :: String.t()
  def build_regex_engine_js(js_dir) do
    defs =
      render_block("""
      RegexEngine.provideDeps({Bitstring, ERTS, Inspector: deps.Inspector, Interpreter, Type});
      ERTS.regex = RegexEngine;
      """)

    """
    "use strict";

    import RegexEngine from "#{js_dir}/erts/regex/regex_engine.mjs";

    #{render_script_announcement(defs)}\
    """
  end

  @doc """
  Builds the JavaScript source of the script with the Unicode data of every regex property, a chunk
  of its own, built like the regex engine's (see `build_regex_engine_js/1`). The regexes compiled from
  strings and the ones the server sends can use any property.
  """
  @spec build_regex_unicode_js(T.file_path()) :: String.t()
  def build_regex_unicode_js(js_dir) do
    render_regex_unicode_script(
      "regexUnicode",
      UnicodeLiterals.unassigned(),
      UnicodeLiterals.regex(),
      js_dir
    )
  end

  @doc """
  Builds the JavaScript source of the script with the Unicode data of the given regex properties, the
  ones the app's fixed regexes use (see `list_used_regex_properties/2`). It's for the pages that need
  no other property, which load it in place of the script `build_regex_unicode_js/1` builds.
  """
  @spec build_regex_used_unicode_js([String.t()], T.file_path()) :: String.t()
  def build_regex_used_unicode_js(properties, js_dir) do
    {unassigned, regex} = UnicodeDifferences.used_regex_literals(properties)

    render_regex_unicode_script("usedRegexUnicode", unassigned, regex, js_dir)
  end

  @doc """
  Builds the JavaScript source of the script that registers the atoms with the given names, the ones
  the runtime names (see `list_runtime_body_atoms/3`), so that a lookup finds them before the runtime's
  code makes them. It's a chunk of its own (see `put_runtime_atoms_chunk/2`), which only the pages and
  the types whose code looks up atoms load, so the names are downloaded once and cached. Like
  `build_chunk_js/4`, it leaves its code for the runtime to define.
  """
  @spec build_runtime_atoms_js([String.t()]) :: String.t()
  def build_runtime_atoms_js(names) do
    atom_list = render_atom_list(names)

    """
    "use strict";

    #{render_script_announcement(atom_list)}\
    """
  end

  @doc """
  Builds Hologram runtime JavaScript source code. A build that ships the data layer sets the
  client's data layer constants in the data model bundle (see `build_data_model_js/1`), so the
  runtime script carries none of the app's data model and a data model edit leaves it as it is. A
  build that does not sets them to null here, and loads no data model bundle.

  The script starts the runtime once it has run. It waits for no page script: the runtime mounts
  the page when the scripts the page needs have announced themselves (see
  `assets/js/script_registry.mjs`).

  In a build with the worker pool, the pool's web workers run the same script. There it mounts no
  page, and waits for the page's messages instead (see `assets/js/erts/worker_runtime.mjs`).

  A runtime that looks up atoms (see `looks_up_atoms?/1`) registers the ones it names (see
  `list_runtime_body_atoms/3`), and there is no chunk of them then (see `put_runtime_atoms_chunk/2`).

  With an error bundle, the script holds what must be there before that bundle is: a stub for each
  of its functions (see `list_error_stubs/3`), the field names of the struct types it defines, and
  its atoms when the runtime's code or the bundle's looks up atoms.

  ## Options

    * `:compiled_erlang_plt` - a PLT that keeps the JS of the modules compiled from their BEAM files
      for one build, shared by its bundles, which all have the same MFA sets but for the copies a
      page holds (default: none, which compiles them for each bundle).
    * `:erlang_info_plt` - the infos of the Erlang and Elixir modules (see `CompiledErlang.info/3`),
      which say which functions are compiled from a BEAM file (required).
    * `:error_bundle` - the MFAs and the JavaScript source of the build's error bundle, as
      `%{js: js, mfas: mfas}` (see `build_error_bundle_js/4`). The runtime's MFAs must have none of
      them (default: none, for a runtime script that defines all the given MFAs itself, the error
      functions included, but not the hand ports of the error bundle). The compile task always gives
      it.
    * `:js_dir` - the directory of Hologram's JavaScript sources, which the runtime script imports
      from (required).
    * `:module_info_plt` - the module info PLT the bundled modules are classified from; without it
      each module is asked, which reads the BEAM of a module that is not loaded (default: none).
    * `:module_metadata` - the stack trace metadata of modules, as `build_module_metadata/1` returns
      it; the modules it does not hold are read from the loaded modules (default: none).
    * `:ported_mfas` - the manually ported Elixir functions the app's client code can call (see
      `CallGraph.list_reached_ported_mfas/2`). The runtime defines no others, and has the clause heads
      of their modules only (default: every manually ported function).
    * `:subsystems` - the keys of the optional runtime subsystems the build ships (see
      `optional_runtime_subsystems/0`), each rendered as an import, a handle the runtime reads it
      through, the manually ported functions that ship with it, their clause heads and the field
      names of the struct types it builds itself (required). Raises `ArgumentError` for a key that is
      not an optional runtime subsystem.
  """
  @spec build_runtime_js(
          list(mfa),
          PLT.t(),
          mfa_sets,
          keyword(String.t()),
          T.opts()
        ) :: String.t()
  def build_runtime_js(runtime_mfas, ir_plt, mfa_sets, app_versions, opts) do
    js_dir = Keyword.fetch!(opts, :js_dir)
    subsystem_keys = Keyword.fetch!(opts, :subsystems)
    subsystems = Enum.map(subsystem_keys, &fetch_optional_runtime_subsystem!/1)

    error_bundle = opts[:error_bundle]
    error_mfas = if error_bundle, do: error_bundle.mfas, else: []

    # Set here only by a build without the data layer, so that the runtime does not wait for a data
    # model bundle (see PageCode.defineDataModel() in assets/js/page_code.mjs).
    sync_constants_js =
      if :data_layer in subsystem_keys, do: "", else: "\n\nglobalThis.Hologram.sync = null;"

    ported_mfas = Keyword.get(opts, :ported_mfas, CallGraph.manually_ported_elixir_mfas())
    worker_pool? = :worker_pool in subsystem_keys

    # A worker has no document whose scripts set it.
    hologram_global_js = if worker_pool?, do: "globalThis.Hologram ??= {};\n\n", else: ""

    error_code_imports = if error_bundle, do: [{"ErrorCode", "error_code.mjs"}], else: []

    runtime_import_statements =
      subsystems
      |> Enum.map(&{&1.class, &1.file})
      |> Enum.concat(error_code_imports)
      |> Enum.concat(@runtime_imports)
      |> Enum.sort()
      |> Enum.map_join("\n", fn {class, file} ->
        ~s/import #{class} from "#{js_dir}\/#{file}";/
      end)

    %{imports: imports, bindings: bindings} =
      aggregate_js_imports(runtime_mfas, ir_plt, opts[:module_info_plt])

    import_statements =
      imports
      |> render_js_import_statements()
      |> render_block()

    ported_functions =
      subsystems
      |> list_runtime_ported_mfas(ported_mfas)
      |> render_ported_functions(js_dir)

    ported_functions_digest =
      subsystem_keys
      |> list_runtime_ported_function_names(ported_mfas)
      |> ported_functions_digest()

    # A module bundled into the runtime script registers its JS bindings here, because
    # remove_runtime_mfas!/2 takes its MFAs out of every page graph, so no page bundle
    # can register them.
    js_bindings_registration_call =
      bindings
      |> render_js_bindings_registration_call()
      |> render_block()

    function_defs =
      render_function_defs(
        runtime_mfas,
        ir_plt,
        mfa_sets,
        mfa_sets.copy_mfas,
        opts
      )

    module_metadata_registration =
      runtime_mfas
      |> render_module_metadata_registration(ir_plt, opts[:module_metadata])
      |> render_block()

    hand_built_struct_modules =
      @runtime_struct_modules ++
        @version_dependent_struct_modules ++ Enum.flat_map(subsystems, & &1.struct_modules)

    struct_fields_registration =
      runtime_mfas
      |> Enum.concat(error_mfas)
      |> render_struct_fields_registration(hand_built_struct_modules)
      |> render_block()

    manually_ported_clause_heads =
      ir_plt
      |> render_manually_ported_clause_heads(subsystems, ported_mfas)
      |> render_block()

    # Set before the function definitions: pausable compiled code reads the scheduler when it's defined.
    subsystem_handles =
      subsystems
      |> Enum.map_join("\n", &"#{&1.owner}.#{&1.handle} = #{&1.class};")
      |> render_block()

    # Before the function definitions, which replace the stub of a function that both hold.
    error_stubs =
      if error_bundle do
        error_mfas
        |> list_error_stubs(mfa_sets, opts)
        |> render_error_stubs()
        |> render_block()
      else
        ""
      end

    defs = function_defs <> manually_ported_clause_heads

    atom_list =
      if looks_up_atoms?(runtime_mfas) or looks_up_atoms?(error_mfas) do
        error_atoms = if error_bundle, do: BodyAtoms.list_all(error_bundle.js), else: []

        render_atom_list(BodyAtoms.list(defs) ++ error_atoms ++ list_own_js_atoms(js_dir))
      else
        ""
      end

    """
    "use strict";

    #{runtime_import_statements}#{import_statements}

    #{ported_functions.import_statements}

    const startTime = PerformanceTimer.start();

    #{hologram_global_js}globalThis.Hologram.config = #{client_config()};#{sync_constants_js}

    ERTS.appVersions = #{render_app_versions(app_versions)};

    ERTS.pcre2Version = #{Jason.encode!(:re.version())};

    ERTS.unicodeLiterals = #{UnicodeLiterals.js()};#{module_metadata_registration}#{struct_fields_registration}#{js_bindings_registration_call}#{subsystem_handles}

    PortedFunctions.digest = "#{ported_functions_digest}";

    PortedFunctions.entries = #{ported_functions.entries};#{error_stubs}#{defs}#{atom_list}

    #{render_runtime_start(worker_pool?)}\
    """
  end

  @doc """
  Bundles multiple entry files at once, and returns what `bundle/4` returns for each, in the given
  order. An entry is given as `{entry_name, entry_file_path, bundle_name}`, the entry name `nil` for
  a bundle name with a single entry.

  An entry of the `"chunk"` bundle name is bundled with other chunks in one esbuild process (see
  `bundle_chunks/2`), every other entry in a process of its own (see `bundle/4`). An app has a
  chunk per struct type or more, most of them a few hundred bytes, and starting esbuild takes
  longer than bundling such a file. A page is the opposite case: bundling it is the work, and one
  process for all the pages would hold every output and source map in memory at once. The chunks
  are split into as few groups as the command line allows, at most 8191 characters each, which is
  well under the limit of Windows.

  Benchmark: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/compiler/bundle_2/README.md
  """
  @spec bundle(list({module | String.t() | nil, T.file_path(), String.t()}), T.opts()) ::
          list(map)
  def bundle(entry_files_info, opts) do
    {chunk_entries_info, other_entries_info} =
      Enum.split_with(entry_files_info, fn {_entry_name, _entry_file_path, bundle_name} ->
        bundle_name == "chunk"
      end)

    chunk_jobs =
      chunk_entries_info
      |> Enum.map(fn {entry_name, entry_file_path, _bundle_name} ->
        {entry_name, entry_file_path}
      end)
      |> group_chunk_entries(opts)
      |> Enum.map(&{:chunks, &1})

    entry_jobs = Enum.map(other_entries_info, &{:entry, &1})

    bundle_info_by_entry =
      entry_jobs
      |> Enum.concat(chunk_jobs)
      |> TaskUtils.map_concurrently(fn
        {:chunks, entries} ->
          bundle_chunks(entries, opts)

        {:entry, {entry_name, entry_file_path, bundle_name}} ->
          [bundle(entry_name, entry_file_path, bundle_name, opts)]
      end)
      |> Enum.concat()
      |> Map.new(&{{&1.bundle_name, &1.entry_name}, &1})

    Enum.map(entry_files_info, fn {entry_name, _entry_file_path, bundle_name} ->
      Map.fetch!(bundle_info_by_entry, {bundle_name, entry_name})
    end)
  end

  @doc """
  Bundles the given entry file with esbuild, which names the output `<bundle_name>-<hash>.js` and
  its source map `<bundle_name>-<hash>.js.map` by the content hash. An entry name that is a module
  goes between the bundle name and the hash, written without its `Elixir.` prefix: the page
  bundles share a bundle name, and the name says which page a file is for. An entry name that is a
  string names the build only, its output dir under the `:tmp_dir` opt, which keeps the entries of
  a shared bundle name apart while they are bundled at once: the chunks' files are named by the
  bundle name and the hash alone. Two chunks can hold the same functions, one for struct types and one
  for exception callbacks, but no two get the same hash: it covers the source map, which names the
  entry file. The returned digest is the hash. Next to the bundle goes its gzip copy,
  `<bundle_name>-<hash>.js.gz` (see `gzip_path/1`).

  A bundle bigger than the `:max_bundle_size` config value fails the build, unless its bundle name
  is `"chunk"`: most chunks are downloaded only once the server sends something that needs them, and
  an app has chunks for types it never sends.

  The returned `js_inputs` are the files esbuild read for the bundle besides the entry file and
  Hologram's own sources under the `:js_dir` opt, with their fingerprints (see
  `fingerprint_js_inputs/2`), taken against the time esbuild started: a bundle inlines them, and a
  kept bundle whose files moved must be built again.
  """
  @spec bundle(module | String.t() | nil, T.file_path(), String.t(), T.opts()) :: map
  def bundle(entry_name, entry_file_path, bundle_name, opts) do
    # esbuild names the bundle and its source map by their content hash and writes the source map
    # comment to match, so the source map is never read back and neither file is rewritten. Each
    # bundle gets its own output dir: the name is only known once esbuild has run, so the dir is
    # listed for it, and it is recreated so that a bundle left there by a run that failed the size
    # check is not listed too.
    output_name = bundle_output_name(bundle_name, entry_name)
    output_dir_name = bundle_output_dir_name(bundle_name, entry_name)
    output_dir = Path.join(opts[:tmp_dir], "#{output_dir_name}.output")
    FileUtils.recreate_dir(output_dir)
    metafile_path = Path.join(output_dir, "meta.json")

    started_at =
      run_esbuild!(
        ["#{output_name}=#{entry_file_path}"],
        output_dir,
        "entry file: #{entry_file_path}",
        opts
      )

    [bundle_file_name] =
      output_dir
      |> File.ls!()
      |> Enum.filter(&String.ends_with?(&1, ".js"))

    output_bundle_path = Path.join(output_dir, bundle_file_name)

    maybe_ensure_bundle_within_size_limit!(bundle_name, output_name, output_bundle_path)

    {static_bundle_path, static_source_map_path} =
      move_bundle_to_static_dir(output_dir, bundle_file_name, opts)

    # Read once and removed, so that the output dir is left empty, as the bundle, its gzip copy and
    # its source map leave it.
    js_inputs =
      metafile_path
      |> read_esbuild_metafile()
      |> Map.fetch!("inputs")
      |> Map.keys()
      |> list_bundle_js_inputs(started_at, opts)

    File.rm!(metafile_path)

    %{
      bundle_name: bundle_name,
      digest: bundle_digest(bundle_file_name, output_name),
      entry_name: entry_name,
      js_inputs: js_inputs,
      static_bundle_path: static_bundle_path,
      static_source_map_path: static_source_map_path
    }
  end

  @doc """
  Bundles the given chunk entry files, each given as `{entry_name, entry_file_path}`, in one esbuild
  process, and returns what `bundle/4` returns for each, in the given order. Each entry gets a
  bundle of its own, named `chunk-<hash>.js` by its content hash like any chunk's (see `bundle/4`):
  the process is shared, the output is not. The files are written to one output dir under the
  `:tmp_dir` opt, named by the first entry's name, which keeps the groups bundled at once apart.

  The entry files must differ in their file names: esbuild reports which output it built from which
  entry file, and names the entry file by its real path, which is not the given one when a dir on
  the way is a symbolic link (a dependency's priv dir in the build dir can be one).
  """
  @spec bundle_chunks(list({String.t(), T.file_path()}), T.opts()) :: list(map)
  def bundle_chunks(entries, opts)

  def bundle_chunks([], _opts), do: []

  def bundle_chunks([{first_entry_name, _entry_file_path} | _rest] = entries, opts) do
    # Recreated for the reason bundle/4 recreates its output dir.
    output_dir = chunks_output_dir(first_entry_name, opts)
    FileUtils.recreate_dir(output_dir)
    metafile_path = Path.join(output_dir, "meta.json")

    started_at =
      run_esbuild!(chunk_entry_args(entries), output_dir, "the chunk entry files", opts)

    %{"inputs" => inputs, "outputs" => outputs} = read_esbuild_metafile(metafile_path)

    # Each bundle with the files esbuild read for it, by the file name of the entry it was built
    # from. A source map is among the outputs too, with no entry point.
    outputs_by_entry_file_name =
      for {output_path, %{"entryPoint" => entry_point}} <- outputs, into: %{} do
        input_paths = collect_esbuild_input_paths([entry_point], inputs, [])

        {Path.basename(entry_point), {Path.basename(output_path), input_paths}}
      end

    File.rm!(metafile_path)

    Enum.map(entries, fn {entry_name, entry_file_path} ->
      {bundle_file_name, input_paths} =
        Map.fetch!(outputs_by_entry_file_name, Path.basename(entry_file_path))

      {static_bundle_path, static_source_map_path} =
        move_bundle_to_static_dir(output_dir, bundle_file_name, opts)

      %{
        bundle_name: "chunk",
        digest: bundle_digest(bundle_file_name, "chunk"),
        entry_name: entry_name,
        js_inputs: list_bundle_js_inputs(input_paths, started_at, opts),
        static_bundle_path: static_bundle_path,
        static_source_map_path: static_source_map_path
      }
    end)
  end

  @doc """
  Lists the Erlang modules of the call graph's Erlang info PLT whose digest isn't the one in their
  entry any more (see `CompiledErlang.list_changed/2`), sorted: the edited ones, the ones whose BEAM
  file is gone, and the ones that have one now and had none. An Elixir module that was put into the
  graph's module info PLT or left it since its entry was made is listed too, since only a module that
  PLT holds has an entry with its functions (see `CompiledErlang.unlisted_info/3`).

  Puts the new stamps of the unchanged modules' BEAM files into their entries, so that the next
  compile doesn't read those files.
  """
  @spec check_erlang_modules(CallGraph.t()) :: [module]
  def check_erlang_modules(%{erlang_info_plt: erlang_info_plt} = call_graph) do
    infos = PLT.get_all(erlang_info_plt)
    {changed_modules, new_stamps} = CompiledErlang.list_changed(infos, call_graph.erlang_js_dir)

    Enum.each(new_stamps, fn {module, beam_stamp} ->
      PLT.put(erlang_info_plt, module, %{infos[module] | beam_stamp: beam_stamp})
    end)

    relisted_modules =
      for {module, info} <- infos,
          not CompiledErlang.missing?(info),
          CompiledErlang.unlisted?(info) != unlisted_module?(call_graph, module),
          do: module

    (changed_modules ++ relisted_modules)
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Checks the literal refs the given templates declare, as `list_template_refs/1` summarizes them,
  and raises `Hologram.CompileError` for the first mistake it finds. An atom ref names one
  element, so one that renders twice, inside a `{%for}` or in a component that renders itself is a
  mistake, and so is a ref name used with different numbers of parts. Every template is checked
  with what it renders, and each page also with its layout, since the two render together.

  Only one branch of an `{%if}` and `{%else}` renders, so refs in two branches don't clash. A
  component the summaries don't hold, like a dependency's component or one without IR, adds
  nothing. A component only a dynamic tag renders is never a usage, so it adds nothing either.

  Returns, for each page, the literal refs it renders with its layout, as names with their numbers
  of parts, sorted.

  ## Examples

      iex> check_template_refs(%{MyPage => {:ref, :search, 0}, MyLayout => {:seq, []}}, %{MyPage => MyLayout})
      %{MyPage => [{:search, 0}]}
  """
  @spec check_template_refs(%{module => template_refs}, %{module => module}) ::
          %{module => [{atom, non_neg_integer}]}
  def check_template_refs(summaries, layouts) do
    context = %{cycles: list_ref_cycles(summaries), summaries: summaries}

    {refs_by_module, _memo} =
      summaries
      |> Map.keys()
      |> Enum.sort()
      |> Enum.map_reduce(%{}, fn module, memo ->
        {refs, memo} = root_template_refs(module, layouts, context, memo)
        {{module, refs}, memo}
      end)

    Enum.each(refs_by_module, fn {module, refs} ->
      validate_root_refs(refs, root_label(module, layouts))
    end)

    refs_by_module
    |> Enum.filter(fn {module, _refs} -> Map.has_key?(layouts, module) end)
    |> Map.new(fn {page_module, refs} ->
      names =
        refs
        |> Enum.map(&{&1.name, &1.part_count})
        |> Enum.uniq()
        |> Enum.sort()

      {page_module, names}
    end)
  end

  @doc """
  Returns the digest of a chunk's signature (see `group_mfas_by_signature/1`): the first 8 hex
  digits of the MD5 of its type names, sorted, or of its exception callbacks, each written like
  `exception:Elixir.MyError`. It names the chunk while it is built, its entry file and its output
  dir, and not the file that is served (see `bundle/4`). The same signature gives the same digest in
  every compile.
  """
  @spec chunk_signature_digest(CallGraph.chunk_signature()) :: String.t()
  # sobelow_skip ["Crypto.WeakHash"]
  def chunk_signature_digest(signature) do
    key_names =
      signature
      |> Enum.sort()
      |> Enum.map_join(",", fn
        {callback, type} -> "#{callback}:#{type}"
        type -> Atom.to_string(type)
      end)

    :md5
    |> :crypto.hash(key_names)
    |> Base.encode16(case: :lower)
    |> binary_part(0, 8)
  end

  @doc """
  Returns the client config the runtime bundle sets as `globalThis.Hologram.config`: whether the
  error overlay is on, the default of inspect's `:limit` option, which depends on the Elixir
  version, whether live reload is on (see `live_reload?/0`), the most bytes the JSON of an action's
  writes may take (see `Hologram.max_write_batch_size/0`), and whether client stack traces are on.
  `liveReload` lets the client load a page afresh when it holds that page's code in an older version
  (see live_reload.mjs). The runtime bundle carries it as written here, so the compile task keeps a
  runtime bundle only while this is what it was built with.
  """
  @spec client_config() :: String.t()
  def client_config do
    "{errorOverlay: #{Hologram.client_error_overlay?()}, " <>
      "inspectLimit: #{%Inspect.Opts{}.limit}, liveReload: #{live_reload?()}, " <>
      "maxBatchSize: #{Hologram.max_write_batch_size()}, " <>
      "stacktraces: #{Hologram.client_stacktraces?()}}"
  end

  @doc """
  Creates the chunk bundle entry files, one per signature of the given folded chunks (see
  `fold_chunks/4`), and returns each signature with its digest (see `chunk_signature_digest/1`) and
  its entry file's path, sorted by digest. The chunks with no functions are rendered by
  `build_regex_engine_js/1`, `build_regex_compiler_js/1`, `build_regex_unicode_js/1`,
  `build_regex_used_unicode_js/2`, `build_runtime_atoms_js/1`, `build_code_loader_js/1`,
  `build_code_table_js/1` and `build_file_system_js/1`. Takes the options `create_page_entry_files/5`
  takes, with the modules whose JS bindings the runtime script registers as the
  `runtime_js_binding_modules:` opt. The names of the runtime's atoms (see
  `list_runtime_body_atoms/3`) are the `runtime_body_atoms:` opt, and the used regex properties (see
  `list_used_regex_properties/2`) the `used_regex_properties:` opt. Each is required when the chunk
  made from it is among the given ones.
  """
  @spec create_chunk_entry_files(
          %{CallGraph.chunk_signature() => [mfa]},
          PLT.t(),
          mfa_sets,
          T.opts()
        ) :: list({CallGraph.chunk_signature(), String.t(), T.file_path()})
  def create_chunk_entry_files(mfas_by_signature, ir_plt, mfa_sets, opts) do
    script_opts = chunk_script_opts(opts)

    mfas_by_signature
    |> Enum.map(fn {signature, mfas} -> {signature, chunk_signature_digest(signature), mfas} end)
    |> Enum.sort_by(fn {_signature, signature_digest, _mfas} -> signature_digest end)
    |> TaskUtils.map_concurrently(fn {signature, signature_digest, mfas} ->
      js =
        case MapSet.to_list(signature) do
          [type] when type in @script_chunk_types ->
            build_script_chunk_js(type, opts)

          _types ->
            build_chunk_js(mfas, ir_plt, mfa_sets, script_opts)
        end

      entry_file_path = create_entry_file(js, "chunk-" <> signature_digest, opts[:tmp_dir])

      {signature, signature_digest, entry_file_path}
    end)
  end

  @doc """
  Creates the page bundle entry files, given the MFAs whose code each page's bundle holds: the page's
  reachable ones (see `list_bundle_reach_by_page/5`), or a part of them. The `reach_mfas_by_page:` opt
  maps each page given only a part to all of its reachable MFAs (see the `:reach_mfas` opt of
  `build_page_js/4`). The compile task calls it once per batch. The module info PLT is taken from the
  `module_info_plt:` opt, and each page's literal refs from the `ref_names_by_page:` opt, as
  `check_template_refs/2` returns them. Each page holds the waiting copies its own waiting code
  reaches in the `waiting_graph:` opt (see `list_page_copy_mfas/3`), or every copy of its functions
  without one. The `erlang_info_plt:` opt, which is required, and the
  `compiled_erlang_plt:` opt are the ones `build_page_js/4` takes, and so is the `list_atoms?:` opt.

  Benchmark: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/compiler/create_page_entry_files_5/README.md
  """
  @spec create_page_entry_files(
          list({module, list(mfa)}),
          PLT.t(),
          mfa_sets,
          MapSet.t(module),
          T.opts()
        ) :: list({module, T.file_path()})
  def create_page_entry_files(
        mfas_by_page,
        ir_plt,
        mfa_sets,
        runtime_js_binding_modules,
        opts
      ) do
    ref_names_by_page = Keyword.get(opts, :ref_names_by_page, %{})

    # Taken out of the options here, so that each task below copies its own page's MFAs only.
    {reach_mfas_by_page, opts} = Keyword.pop(opts, :reach_mfas_by_page, %{})

    mfas_by_page
    |> Enum.map(fn {page_module, mfas} ->
      {page_module, mfas, reach_mfas_by_page[page_module]}
    end)
    |> TaskUtils.map_concurrently(fn {page_module, mfas, reach_mfas} ->
      entry_name = Reflection.module_name(page_module)

      entry_file_path =
        mfas
        |> build_page_js(ir_plt, mfa_sets,
          compiled_erlang_plt: opts[:compiled_erlang_plt],
          copy_mfas: page_copy_mfas(mfas, mfa_sets, opts[:waiting_graph]),
          erlang_info_plt: Keyword.fetch!(opts, :erlang_info_plt),
          js_dir: opts[:js_dir],
          list_atoms?: opts[:list_atoms?],
          module_info_plt: opts[:module_info_plt],
          module_metadata: opts[:module_metadata],
          reach_mfas: reach_mfas,
          ref_names: {page_module, Map.get(ref_names_by_page, page_module, [])},
          runtime_js_binding_modules: runtime_js_binding_modules
        )
        |> create_entry_file(entry_name, opts[:tmp_dir])

      {page_module, entry_file_path}
    end)
  end

  @doc """
  Creates the entry file of the error bundle (see `build_error_bundle_js/4`, whose options it takes),
  in the dir the `:tmp_dir` opt gives.
  """
  @spec create_error_bundle_entry_file([mfa], PLT.t(), mfa_sets, T.opts()) :: T.file_path()
  def create_error_bundle_entry_file(error_mfas, ir_plt, mfa_sets, opts) do
    error_mfas
    |> build_error_bundle_js(ir_plt, mfa_sets, opts)
    |> create_entry_file("runtime-errors", opts[:tmp_dir])
  end

  @doc """
  Creates runtime bundle entry file. Requires the `:subsystems` option: the keys of the optional
  runtime subsystems to render. The `erlang_info_plt:` opt, which is required too, and the
  `compiled_erlang_plt:`, `error_bundle:` and `ported_mfas:` opts are the ones `build_runtime_js/5`
  takes.

  Benchmark: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/compiler/create_runtime_entry_file_5/README.md
  """
  @spec create_runtime_entry_file(
          list(mfa),
          PLT.t(),
          mfa_sets,
          keyword(String.t()),
          T.opts()
        ) :: T.file_path()
  def create_runtime_entry_file(runtime_mfas, ir_plt, mfa_sets, app_versions, opts) do
    runtime_mfas
    |> build_runtime_js(ir_plt, mfa_sets, app_versions,
      compiled_erlang_plt: opts[:compiled_erlang_plt],
      erlang_info_plt: Keyword.fetch!(opts, :erlang_info_plt),
      error_bundle: opts[:error_bundle],
      js_dir: opts[:js_dir],
      module_info_plt: opts[:module_info_plt],
      module_metadata: opts[:module_metadata],
      ported_mfas: Keyword.get(opts, :ported_mfas, CallGraph.manually_ported_elixir_mfas()),
      subsystems: Keyword.fetch!(opts, :subsystems)
    )
    |> create_entry_file("runtime", opts[:tmp_dir])
  end

  @doc """
  Creates the entry files of the chunks with the code that pages share (see
  `Hologram.Compiler.SharedPageCode`), given by the key the caller names each one with, and returns
  each key with its entry file's path, sorted by key. The key names the chunk while it's built, not
  the file that is served (see `bundle/4`).

  Each chunk is given as its MFAs and whether it registers the atoms they name (see the
  `:list_atoms?` opt of `build_chunk_js/4`). Its MFAs can't hold a protocol's functions, whose
  dispatcher differs from page to page. The options are the ones `create_chunk_entry_files/4` takes for
  a chunk with functions.
  """
  @spec create_shared_page_entry_files(
          %{String.t() => %{list_atoms?: boolean, mfas: [mfa]}},
          PLT.t(),
          mfa_sets,
          T.opts()
        ) :: list({String.t(), T.file_path()})
  def create_shared_page_entry_files(shared_files_by_key, ir_plt, mfa_sets, opts) do
    script_opts = chunk_script_opts(opts)

    shared_files_by_key
    |> Enum.sort_by(fn {key, _shared_file} -> key end)
    |> TaskUtils.map_concurrently(fn {key, %{list_atoms?: list_atoms?, mfas: mfas}} ->
      entry_file_path =
        mfas
        |> build_chunk_js(
          ir_plt,
          mfa_sets,
          [{:list_atoms?, list_atoms?}, {:shared_page_code?, true} | script_opts]
        )
        |> create_entry_file("shared-" <> key, opts[:tmp_dir])

      {key, entry_file_path}
    end)
  end

  @doc """
  Returns the data model bundle a build with the given runtime subsystems serves from the given
  static dir: its JavaScript source, built from the given statement (see `build_data_model_js/1`),
  and the path it goes to, `data-model-<hash>.js` named by the hash of its content like every
  bundle. `nil` when the subsystems leave out the data layer: the runtime script sets the client's
  data layer constants to null itself then, and the page loads no data model bundle.

  Asked of the subsystems rather than of the statement, so that the runtime script and the data
  model bundle are decided by one fact: a kept statement can be older than the subsystems.

  Raises when the bundle is bigger than the `:max_bundle_size` config value, on every compile,
  whether or not its file is written: a bundle an earlier compile left in place still fails.
  """
  @spec data_model_bundle(String.t(), [atom], T.file_path()) ::
          %{js: String.t(), static_bundle_path: T.file_path()} | nil
  def data_model_bundle(sync_constants_js, subsystems, static_dir) do
    if :data_layer in subsystems do
      js = build_data_model_js(sync_constants_js)

      if Application.get_env(:hologram, :max_bundle_size) do
        ensure_bundle_size_within_limit!(@data_model_bundle_name, byte_size(js))
      end

      file_name = "#{@data_model_bundle_name}-#{data_model_bundle_digest(js)}.js"

      %{js: js, static_bundle_path: Path.join(static_dir, file_name)}
    end
  end

  @doc """
  Deletes the IR of the given modules, full and library IR, from the IR PLT and returns the PLT. The
  compile task calls it with the removed and edited modules of a compile, the modules that depend on a
  changed entity type's struct among them, and, when an entity type changed, with the modules the kept
  derived definitions were resolved from (the `read_modules` of `t:derived_definitions/0`). A removed
  module's IR is not read again, and another module's is built again from its beam, with
  `build_missing_ir!/2` or `build_missing_module_defs!/3`, by whatever reads it in this compile or a
  later one.
  """
  @spec delete_module_ir(PLT.t(), [module]) :: PLT.t()
  def delete_module_ir(ir_plt, modules) do
    TaskUtils.map_concurrently(modules, fn module ->
      ir_plt
      |> PLT.delete(module)
      |> PLT.delete({:library_ir, module})
    end)

    ir_plt
  end

  @doc """
  Compares two module info PLTs by digest and returns the added, removed, and edited modules lists.
  An entry whose mtime or size moved but whose digest did not is not an edit.
  """
  @spec diff_module_info_plts(PLT.t(), PLT.t()) :: %{
          added_modules: list(module),
          removed_modules: list(module),
          edited_modules: list(module)
        }
  def diff_module_info_plts(old_plt, new_plt) do
    old_infos = PLT.get_all(old_plt)
    new_infos = PLT.get_all(new_plt)

    added_modules =
      for {module, _info} <- new_infos, not Map.has_key?(old_infos, module), do: module

    edited_modules =
      for {module, %{digest: digest}} <- new_infos,
          edited_module?(old_infos, module, digest),
          do: module

    removed_modules =
      for {module, _info} <- old_infos, not Map.has_key?(new_infos, module), do: module

    %{
      added_modules: added_modules,
      removed_modules: removed_modules,
      edited_modules: edited_modules
    }
  end

  @doc """
  Returns the names of the given protocol's implementations for built-in types that a bundle with
  the given reachable modules leaves out, so the protocol's dispatcher in the bundle must not name
  them. The names of the built-in types the protocol has no implementation for are among them. An
  implementation for a struct type never is: it's loaded in a chunk of its own, and the dispatcher
  has to name it by then, or dispatch would fall through to `Any` or raise `Protocol.UndefinedError`
  with the implementation loaded. Which protocol a module implements is answered from the given
  module info PLT (nil to ask the modules).

  They are names, not modules, because no atom is made for an implementation that doesn't exist.
  """
  @spec dropped_protocol_impls(module, Enumerable.t(module), PLT.t() | nil) ::
          MapSet.t(String.t())
  def dropped_protocol_impls(protocol, reachable_modules, module_info_plt) do
    included_impl_names =
      reachable_modules
      |> included_protocol_implementations(protocol, module_info_plt)
      |> MapSet.new(&Atom.to_string/1)

    CallGraph.built_in_protocol_types()
    |> MapSet.new(&"#{protocol}.#{Reflection.module_name(&1)}")
    |> MapSet.difference(included_impl_names)
  end

  @doc """
  Writes the module info PLT to the dump at the given path, with a new random token next to it that
  tells this dump from any other (see `module_info_dump_stamp/1`). The token is written first, so
  that a compile that dies between the two leaves a token no dump was written with.
  """
  @spec dump_module_info_plt(PLT.t(), T.file_path()) :: :ok
  def dump_module_info_plt(plt, dump_path) do
    token =
      12
      |> :crypto.strong_rand_bytes()
      |> Base.url_encode64(padding: false)

    dump_path
    |> Path.dirname()
    |> File.mkdir_p!()

    dump_path
    |> module_info_dump_token_path()
    |> FileUtils.write_atomically!(token)

    PLT.dump(plt, dump_path)

    :ok
  end

  @doc """
  Returns the fingerprint of each given file, keyed by its path: `{:digest, digest}` of the content
  for a file outside any `node_modules` dir (the app's own JavaScript, which the dev saves,
  sometimes within the second of a compile), `{:stat, mtime, size}` for a file under one (packages
  change on install, never within a second of a compile, and a bundle can read dozens of them),
  `:fresh` for a file whose mtime is not older than `started_at` in posix seconds (it may have been
  written after the reader that started then read it, so its record must never match; nil takes no
  file as fresh) and `:missing` for a file that is not there or cannot be read (one removed between
  its stat and its read included). A bundle records the fingerprints of the files esbuild read for
  it (see `bundle/4`), and the compile task compares them with the fingerprints now to find the
  bundles to rebuild.
  """
  @spec fingerprint_js_inputs([String.t()], non_neg_integer | nil) :: %{
          String.t() => js_input_fingerprint
        }
  def fingerprint_js_inputs(paths, started_at) do
    Map.new(paths, &{&1, fingerprint_js_input(&1, started_at)})
  end

  @doc """
  Returns the chunks to bundle, by signature, with the size of each chunk given:

    * `:chunks` - the given MFAs by signature (see `group_mfas_by_signature/1`) with the small
      chunks folded into others (see `fold_small_chunks/4`).

    * `:sizes` - the size of each given chunk, keyed by its MFAs: the size of its definitions as
      rendered.

  A size given under the `:sizes` opt, keyed the same way, is taken as it is: the kept size of a
  chunk whose functions are the ones it was sized with, and whose modules were not edited since. The
  other chunks are sized, which renders each of them once (see `measure_mfas/4`). Takes the options
  `create_chunk_entry_files/4` takes, plus `:sizes`, and `:held_types` and `:pattern_makers`, which
  `fold_small_chunks/4` takes.
  """
  @spec fold_chunks(%{CallGraph.chunk_signature() => [mfa]}, PLT.t(), mfa_sets, T.opts()) ::
          %{chunks: %{CallGraph.chunk_signature() => [mfa]}, sizes: %{[mfa] => non_neg_integer}}
  def fold_chunks(mfas_by_signature, ir_plt, mfa_sets, opts) do
    mfa_lists = Map.values(mfas_by_signature)
    known_sizes = Map.take(opts[:sizes] || %{}, mfa_lists)

    sizes =
      mfa_lists
      |> Enum.reject(&is_map_key(known_sizes, &1))
      |> measure_mfas(ir_plt, mfa_sets, opts)
      |> Map.merge(known_sizes)

    size_by_signature =
      Map.new(mfas_by_signature, fn {signature, mfas} -> {signature, sizes[mfas]} end)

    held_types = opts[:held_types] || MapSet.new()
    pattern_makers = opts[:pattern_makers] || %{}

    chunks = fold_small_chunks(mfas_by_signature, size_by_signature, held_types, pattern_makers)

    %{chunks: chunks, sizes: sizes}
  end

  @doc """
  Folds each chunk that is smaller than what a separate file costs into another chunk, given the
  MFAs by signature (see `group_mfas_by_signature/1`) and each signature's size, the bytes of its
  definitions as rendered. A small chunk is merged into the chunk whose signature is its smallest
  strict superset, so that every type that needs its MFAs still loads them: those types save a
  request, and the other types of the superset load a few bytes they have no use for. A small
  chunk with no superset stays. The chunks of exception callbacks are folded the same way, only
  among themselves, since no signature holds both types and callbacks.

  The smallest chunks are folded first, and a chunk that grew to the bound by what was folded into
  it stays.

  A chunk whose signature holds one of the given held types is the one every page preloads (see
  `merge_held_chunks/2`), so nothing is folded into it: a small chunk of an unrelated type would
  load on every page. It's never folded away either, since a signature holding all of its types
  would hold a held type, and so be that chunk.

  A chunk is folded only into a chunk that needs every regex script it needs itself (see
  `list_regex_scripts/2`, which the pattern makers are for): each type of a chunk loads the regex
  scripts the chunk needs, which are far bigger than what a folded chunk saves. A chunk that needs
  none is folded into any, since its types load the superset, and its regex scripts, anyway. In the
  same way, a chunk that looks up atoms (see `looks_up_atoms?/1`) is folded only into one that does
  too, since each type of such a chunk loads the chunk of the runtime's atoms. So is a chunk that
  needs code scripts (see `list_code_scripts/1`), which have chunks of their own too: it's folded only
  into one that needs all of them. In the same way, a chunk that uses the client's file
  system (see `uses_file_system?/1`) is folded only into one that does too.

  ## Examples

      iex> fold_small_chunks(
      ...>   %{
      ...>     MapSet.new([Date]) => [{String.Chars.Date, :to_string, 1}],
      ...>     MapSet.new([Date, DateTime]) => [{Calendar.ISO, :date_to_string, 3}]
      ...>   },
      ...>   %{MapSet.new([Date]) => 300, MapSet.new([Date, DateTime]) => 4_000}
      ...> )
      %{
        MapSet.new([Date, DateTime]) => [
          {Calendar.ISO, :date_to_string, 3},
          {String.Chars.Date, :to_string, 1}
        ]
      }
  """
  @spec fold_small_chunks(
          %{CallGraph.chunk_signature() => [mfa]},
          %{CallGraph.chunk_signature() => non_neg_integer},
          MapSet.t(module),
          CallGraph.pattern_makers()
        ) :: %{CallGraph.chunk_signature() => [mfa]}
  def fold_small_chunks(
        mfas_by_signature,
        size_by_signature,
        held_types \\ MapSet.new(),
        pattern_makers \\ %{}
      ) do
    {folded_mfas_by_signature, _sizes} =
      size_by_signature
      |> Enum.filter(fn {_signature, size} -> size < @chunk_fold_bound end)
      |> Enum.sort_by(fn {signature, size} -> {size, Enum.sort(signature)} end)
      |> Enum.reduce({mfas_by_signature, size_by_signature}, fn {signature, _size}, acc ->
        fold_small_chunk(signature, acc, held_types, pattern_makers)
      end)

    folded_mfas_by_signature
  end

  @doc """
  Extracts JavaScript source code for the given ported Erlang function.

  Returns the JavaScript function code if it exists in the corresponding .mjs file,
  or nil if the file or function doesn't exist.

  ## Examples

      iex> get_erlang_function_js(:erlang, :+, 2, "/path/to/erlang")
      "(left, right) => { ... }"

      iex> get_erlang_function_js(:maps, :get, 2, "/path/to/erlang")
      "(key, map) => { ... }"

      iex> get_erlang_function_js(:erlang, :not_implemented, 2, "/path/to/erlang")
      nil
  """
  @spec get_erlang_function_js(module, atom, non_neg_integer, T.file_path()) :: String.t() | nil
  def get_erlang_function_js(module, function, arity, erlang_js_dir) do
    key = "#{function}/#{arity}"
    extract_erlang_function_js(module, erlang_js_dir, key, key)
  end

  @doc """
  Extracts JavaScript source code for the async version of the given ported Erlang function: the
  one that awaits its callbacks, between the `// Start async <fun>/<arity>` and
  `// End async <fun>/<arity>` markers, keyed `"<fun>@async/<arity>"`.

  Returns nil if the file or the async version doesn't exist.

  ## Examples

      iex> get_async_erlang_function_js(:erlang, :apply, 2, "/path/to/erlang")
      "async (fun, args) => { ... }"
  """
  @spec get_async_erlang_function_js(module, atom, non_neg_integer, T.file_path()) ::
          String.t() | nil
  def get_async_erlang_function_js(module, function, arity, erlang_js_dir) do
    extract_erlang_function_js(
      module,
      erlang_js_dir,
      "async #{function}/#{arity}",
      "#{function}@async/#{arity}"
    )
  end

  @doc """
  Groups the given MFAs by module.
  """
  @spec group_mfas_by_module(list(mfa)) :: %{module => mfa}
  def group_mfas_by_module(mfas) do
    Enum.group_by(mfas, fn {module, _function, _arity} -> module end)
  end

  @doc """
  Groups the MFAs of the given types' chunks (see `CallGraph.list_chunk_mfas_by_type/5`) by their
  signature: the set of types whose MFAs hold them. Each group is the MFAs of one chunk, sorted, so
  that an MFA several types need is in one chunk those types share, and in no other.

  The MFAs of exception callbacks are grouped the same way, but apart from the types': grouped
  together, a function that both hold would change the types' signatures, and with them the chunks
  the pages preload.

  ## Examples

      iex> group_mfas_by_signature(%{
      ...>   Date => [{Calendar.ISO, :date_to_string, 3}, {String.Chars.Date, :to_string, 1}],
      ...>   Time => [{Calendar.ISO, :time_to_string, 4}, {String.Chars.Time, :to_string, 1}],
      ...>   DateTime => [{Calendar.ISO, :date_to_string, 3}, {Calendar.ISO, :time_to_string, 4}]
      ...> })
      %{
        MapSet.new([Date]) => [{String.Chars.Date, :to_string, 1}],
        MapSet.new([Date, DateTime]) => [{Calendar.ISO, :date_to_string, 3}],
        MapSet.new([DateTime, Time]) => [{Calendar.ISO, :time_to_string, 4}],
        MapSet.new([Time]) => [{String.Chars.Time, :to_string, 1}]
      }
  """
  @spec group_mfas_by_signature(%{CallGraph.chunk_key() => [mfa]}) :: %{
          CallGraph.chunk_signature() => [mfa]
        }
  def group_mfas_by_signature(mfas_by_key) do
    mfas_by_key
    |> Enum.flat_map(fn {key, mfas} -> Enum.map(mfas, &{&1, key}) end)
    |> Enum.group_by(fn {mfa, _key} -> mfa end, fn {_mfa, key} -> key end)
    |> Enum.group_by(fn {_mfa, keys} -> MapSet.new(keys) end, fn {mfa, _keys} -> mfa end)
    |> Map.new(fn {signature, mfas} -> {signature, Enum.sort(mfas)} end)
  end

  @doc """
  Returns the size of each given list of MFAs, keyed by the list: the size in bytes of the
  definitions that a chunk with these MFAs holds, as rendered, before the minifying. Builds the IR they
  need into the IR PLT. Takes the options `create_chunk_entry_files/4` takes for a chunk with functions.
  """
  @spec measure_mfas([[mfa]], PLT.t(), mfa_sets, T.opts()) :: %{[mfa] => non_neg_integer}
  def measure_mfas(mfa_lists, ir_plt, mfa_sets, opts) do
    script_opts = chunk_script_opts(opts)

    mfa_lists
    |> Enum.concat()
    |> list_ir_modules(opts[:module_info_plt])
    |> then(&build_missing_module_defs!(ir_plt, &1, opts[:module_info_plt]))

    mfa_lists
    |> TaskUtils.map_concurrently(fn mfas ->
      %{defs: defs} = render_script_parts(mfas, ir_plt, mfa_sets, script_opts)
      {mfas, byte_size(defs)}
    end)
    |> Map.new()
  end

  @doc """
  Takes the chunks of the struct types, without the ones of the exception callbacks, and merges every
  chunk whose signature holds one of the given held types into one chunk, keyed by the union of their
  signatures, with its MFAs sorted. Every page preloads it, so that the
  implementations of the types a synced row can hold are there before any code reads a row, in one
  file however many types there are. A struct type that shares a helper with a held type is in the
  merged signature, so its lookup still gets that helper. Each MFA stays in one chunk. With no
  held type, or no chunk holding one, the chunks are returned as they are.

  ## Examples

      iex> merge_held_chunks(
      ...>   %{
      ...>     MapSet.new([Date]) => [{String.Chars.Date, :to_string, 1}],
      ...>     MapSet.new([Date, Time]) => [{Calendar.ISO, :zero_pad, 2}],
      ...>     MapSet.new([Version]) => [{Version, :__struct__, 0}]
      ...>   },
      ...>   MapSet.new([Date])
      ...> )
      %{
        MapSet.new([Date, Time]) => [
          {Calendar.ISO, :zero_pad, 2},
          {String.Chars.Date, :to_string, 1}
        ],
        MapSet.new([Version]) => [{Version, :__struct__, 0}]
      }
  """
  @spec merge_held_chunks(%{MapSet.t(module) => [mfa]}, MapSet.t(module)) ::
          %{MapSet.t(module) => [mfa]}
  def merge_held_chunks(mfas_by_signature, held_types) do
    {held_chunks, other_chunks} =
      Map.split_with(mfas_by_signature, fn {signature, _mfas} ->
        not MapSet.disjoint?(signature, held_types)
      end)

    if held_chunks == %{} do
      mfas_by_signature
    else
      signature =
        held_chunks
        |> Map.keys()
        |> Enum.reduce(&MapSet.union/2)

      mfas =
        held_chunks
        |> Map.values()
        |> Enum.concat()
        |> Enum.sort()

      Map.put(other_chunks, signature, mfas)
    end
  end

  @doc """
  Returns the struct types a synced row of the given entity types can hold: the entity types, the
  structs their fields are in the browser, for the attributes a browser gets, the system attributes
  and the derived fields, and the structs every row holds, its metadata and the stand-ins for a
  field it wasn't given. A server-only attribute's value never reaches a browser.
  """
  @spec list_row_types(Enumerable.t(module)) :: MapSet.t(module)
  def list_row_types(entity_types) do
    entity_types
    |> Enum.flat_map(&[&1 | @row_struct_types ++ field_struct_types(&1)])
    |> MapSet.new()
  end

  @doc """
  Returns the struct types with an implementation of a client protocol, given the chunks' entry
  vertices by type (see `CallGraph.list_chunk_entries/2`): the ones with an entry other than their
  own functions, the struct functions and an exception type's `message/1`.
  """
  @spec list_impl_types(%{module => [CallGraph.vertex()]}) :: MapSet.t(module)
  def list_impl_types(entries_by_type) do
    for {type, entries} <- entries_by_type,
        Enum.any?(entries, &(not match?({^type, _function, _arity}, &1))),
        into: MapSet.new() do
      type
    end
  end

  @doc """
  Returns the given struct types that have an implementation of any protocol, client protocol or
  not: code an implementation calls can dispatch a protocol no page calls. The implementations are
  read from the module info PLT. One whose type is not a literal there is not counted.
  """
  @spec list_types_with_impl(MapSet.t(module), PLT.t()) :: MapSet.t(module)
  def list_types_with_impl(types, module_info_plt) do
    module_info_plt
    |> PLT.keys(%{protocol_implementation?: true})
    |> MapSet.new(&PLT.get!(module_info_plt, &1)[:implementation_for])
    |> MapSet.intersection(types)
  end

  @doc """
  Returns the path of the gzip copy of the bundle at the given path: the bundle's path with `.gz`
  appended.
  """
  @spec gzip_path(T.file_path()) :: T.file_path()
  def gzip_path(bundle_path) do
    bundle_path <> ".gz"
  end

  @doc """
  Returns the given module's IR as the client may have it, with no default of a server-only attribute:

    * the struct an entity type's `__struct__/0` and `__struct__/1` build holds `%ServerOnly{}` in
      each server-only attribute.
    * the defaults that an `Inspect` implementation derived with `optional:` for an entity type
      compares the fields with hold it too. A hand-written implementation that looks a default up
      with the same code counts as derived.
    * a struct literal of an entity type, which Elixir expands into every field with its default, is
      left without the server-only attributes that hold their default, and the type's `__struct__/1`
      fills them in. An attribute that `@enforce_keys` lists holds `%ServerOnly{}` instead, since
      `__struct__/1` raises without it. A map literal of the whole struct, like the value of a module
      attribute, becomes such a call, and one with other keys than the struct's holds `%ServerOnly{}`
      too. An attribute set to another value keeps it.
    * a pattern that spells every field of an entity type's struct, like a module attribute in a
      clause head, holds `%ServerOnly{}` in place of the defaults. A pattern of some of the fields stays
      as it is, with the values the code spells.
    * a literal list or map of options with `server_only: true`, like the lists in an entity type's
      `__attributes__/0` or a copy of one in a module attribute, holds `%ServerOnly{}` as its
      `:default`, when it has one, and is left without the validation options. An app's own options can't
      be told apart from a copy, so they are changed too, also when their values are calls, since a copy
      can hold calls. Options that hold a variable, a pin or `_` are no copy, so they stay as they are, in
      code and in patterns. So do options that hold an anonymous function, a comprehension, a `with`, a
      `try` or `__STACKTRACE__`, since a copied value can't hold any of them.
    * a literal policy rule, like the ones in an entity type's `__policies__/0` or a copy of one in a
      module attribute, holds `%ServerOnly{}` in place of each value it compares an attribute with,
      server-only or not. The names, the operators and the search options stay. The same goes for the
      `:when` of a literal allow declaration, like the ones in a policy module's `__declarations__/0`. An
      app's own tuple of the same shape is changed too, and a rule that holds a variable, a pin or `_`
      stays as it is, in code and in patterns.
    * a function clause changed in its head or its guards loses its blame, whose texts spell the
      defaults.

  The server runs the modules themselves, so a struct built there holds the declared default.

  What is hidden of each entity type is kept in the given PLT, for the other modules of a build.
  Without one it is looked up each time.
  """
  @spec hide_server_only_defaults(IR.ModuleDefinition.t(), PLT.t() | nil) ::
          IR.ModuleDefinition.t()
  def hide_server_only_defaults(module_def, hidden_values_plt \\ nil)

  # The grant type declares no server-only attribute, and listing its attributes reads the compiled
  # data model, which the IR can be built without.
  def hide_server_only_defaults(
        %IR.ModuleDefinition{module: %IR.AtomType{value: RoleGrant}} = module_def,
        _hidden_values_plt
      ) do
    module_def
  end

  def hide_server_only_defaults(%IR.ModuleDefinition{} = module_def, hidden_values_plt) do
    new_module_def =
      if Enum.any?(module_def.body.expressions, &entity_marker?/1) do
        hide_entity_struct_defaults(module_def)
      else
        hide_derived_inspect_defaults(module_def, hidden_values_plt)
      end

    hide_struct_literal_defaults(new_module_def, hidden_values_plt)
  end

  @doc """
  Whether a bundle's recorded inputs (see `bundle/4`) no longer match the files: any recorded file
  whose fingerprint differs from its fingerprint now in `js_fingerprints` (see
  `fingerprint_js_inputs/2`), or that `js_fingerprints` does not hold. Each bundle is compared on
  its own record: two bundles can hold different fingerprints of one file, when it was saved
  between the two builds, and only the one that read the old content is stale.
  """
  @spec js_inputs_changed?(%{String.t() => js_input_fingerprint}, %{
          String.t() => js_input_fingerprint
        }) :: boolean
  def js_inputs_changed?(js_inputs, js_fingerprints) do
    Enum.any?(js_inputs, fn {path, fingerprint} ->
      Map.get(js_fingerprints, path) != fingerprint
    end)
  end

  @doc """
  Lists, for each page, what its bundle and its kept state are built from (see
  `CallGraph.list_page_reach/5`): the MFAs reachable from it, the struct types its client code names,
  and the modules of the page and its components. Each page is walked once, sharing the
  call graph's graph with the page tasks (see `CallGraph.with_shared_graph/2`) and the server callback
  analyses they compute, for this call. The compile task lists its batches with
  `list_bundle_reach_by_page/5` against a graph and analyses it shares for the whole compile; this is
  for a caller that lists once. With no page, the graph is not read: a graph still being rebuilt is
  not waited for. A caller with no graph to give (see the compile task's pages graph) passes nil with
  no page. The opts are passed on to `CallGraph.list_page_reach/5` (the `:gate` opt says which
  reflection functions the pages can call).
  """
  @spec list_bundle_reach_by_page([module], CallGraph.t() | nil, T.opts()) ::
          [{module, CallGraph.page_reach()}]
  def list_bundle_reach_by_page(page_modules, call_graph, opts \\ [])

  def list_bundle_reach_by_page([], _call_graph, _opts), do: []

  def list_bundle_reach_by_page(page_modules, call_graph, opts) do
    module_info_plt = CallGraph.module_info_plt(call_graph)
    reach_opts = Keyword.put(opts, :server_only_functions, call_graph.server_only_functions)

    with_shared_page_walks(
      call_graph,
      &list_bundle_reach_by_page(page_modules, &1, &2, module_info_plt, reach_opts)
    )
  end

  @doc """
  Lists, for each page, what its bundle and its kept state are built from (see
  `CallGraph.list_page_reach/5`), in concurrent tasks, through the reader of a shared graph (see
  `CallGraph.with_shared_graph/2`) and the PLT of server callback analyses, which the pages fill as
  they go: a caller listing pages in rounds, as the compile task does with its batches, computes each
  templatable's analysis once for all of them. The opts are passed on to `CallGraph.list_page_reach/5`:
  give it the call graph's `:server_only_functions`, or each page's walk lists them again.
  """
  @spec list_bundle_reach_by_page(
          [module],
          (-> Digraph.t()),
          PLT.t(),
          PLT.t() | nil,
          T.opts()
        ) :: [{module, CallGraph.page_reach()}]
  def list_bundle_reach_by_page(page_modules, read_graph, analyses, module_info_plt, opts \\ []) do
    # The tasks get the reader, which captures only the shared graph's key: a closure that
    # captured the graph itself would copy it into every task it starts.
    TaskUtils.map_concurrently(page_modules, fn page_module ->
      reach =
        CallGraph.list_page_reach(read_graph.(), page_module, analyses, module_info_plt, opts)

      {page_module, reach}
    end)
  end

  @doc """
  Returns every component usage found in the given IR, as `{component_module, props, has_spread?}`
  tuples, in the order they appear in the template.

  `props` holds one entry per prop written at the usage, without the framework's own `$`-prefixed
  entries, as `{name, {:ok, value}}` when the value is known without running anything, and
  `{name, :unknown}` otherwise. `has_spread?` says whether the usage carries a `...{expr}` spread,
  which makes its set of props impossible to know before the expression has a value.

  Dynamic tags (`<{@module} />`) are skipped - the component module itself is a runtime value there.

  ## Examples

      iex> list_component_usages(IR.for_module(MyApp.HomePage))
      [{MyApp.Card, [{"size", {:ok, :small}}, {"count", :unknown}], false}]
  """
  @spec list_component_usages(IR.t()) ::
          list({module, list({String.t(), {:ok, any} | :unknown}), boolean})
  def list_component_usages(ir) do
    ir
    |> collect_component_usages([])
    |> Enum.reverse()
  end

  @doc """
  Lists the component modules recorded in the given module info PLT, sorted by name.
  """
  @spec list_components(PLT.t()) :: list(module)
  def list_components(module_info_plt) do
    list_modules_where(module_info_plt, :component?)
  end

  @doc """
  Returns the digest in each entry of the given Erlang info PLT, by module, with what
  `CompiledErlang.list_changed/2` needs to work out the digest again: the types the module names and
  the MD5 of its BEAM file's content and the file's stamp.
  """
  @spec list_erlang_digests(PLT.t()) :: %{module => CompiledErlang.entry()}
  def list_erlang_digests(erlang_info_plt) do
    erlang_info_plt
    |> PLT.get_all()
    |> Map.new(fn {module, info} ->
      {module, Map.take(info, [:beam_md5, :beam_stamp, :digest, :named_types])}
    end)
  end

  @doc """
  Returns the functions that need a stub in the runtime until the error bundle with the given MFAs
  defines them (see `ErrorCode` in `assets/js/error_code.mjs`), by module, sorted: the ones that a
  call from another bundle, `apply/3` or `function_exported?/3` finds once they're defined. So
  a function that the module doesn't export isn't among them, nor is one that the client can't run.
  The waiting copies of the functions of Erlang modules are listed too. An Elixir function's waiting
  version isn't, since every function of an Elixir module has one.

  Takes the `:erlang_info_plt` and `:js_dir` options of `build_runtime_js/5`.
  """
  @spec list_error_stubs([mfa], mfa_sets, T.opts()) :: error_stubs
  def list_error_stubs(error_mfas, mfa_sets, opts) do
    erlang_info_plt = Keyword.fetch!(opts, :erlang_info_plt)

    erlang_js_dir =
      opts
      |> Keyword.fetch!(:js_dir)
      |> Path.join("erlang")

    compiled_modules = list_compiled_erlang_modules(error_mfas, erlang_info_plt)

    compiled_mfas =
      for {module, _source, functions} <- compiled_modules,
          {function, arity} <- functions,
          into: MapSet.new(),
          do: {module, function, arity}

    exported_mfas =
      Enum.flat_map(compiled_modules, fn {module, source, functions} ->
        exports = beam_exports!(source.beam_path)

        for {function, arity} <- functions,
            {function, arity} in exports,
            do: {module, function, arity}
      end)

    # Every hand port is exported, also a helper that the Erlang module doesn't define. A function
    # with no JS isn't, and has no stub: calling it tells that it isn't ported.
    ported_mfas =
      error_mfas
      |> filter_not_compiled_mfas(compiled_mfas, erlang_info_plt, erlang_js_dir)
      |> Enum.filter(fn {module, function, arity} ->
        not Reflection.alias?(module) and
          get_erlang_function_js(module, function, arity, erlang_js_dir) != nil
      end)

    async_ported_mfas = MapSet.new(CallGraph.async_ported_erlang_mfas())

    copy_mfas =
      Enum.filter(exported_mfas, fn {module, _function, _arity} = mfa ->
        not Reflection.alias?(module) and MapSet.member?(mfa_sets.copy_mfas, mfa)
      end) ++ Enum.filter(ported_mfas, &MapSet.member?(async_ported_mfas, &1))

    # The bundle always defines its hand ports of Elixir functions. They aren't among its MFAs, as the
    # call graph has no manually ported functions.
    error_ported_mfas = CallGraph.error_manually_ported_elixir_mfas()

    keyed_functions =
      Enum.map(exported_mfas ++ ported_mfas ++ error_ported_mfas, fn {module, function, arity} ->
        {Atom.to_string(module), "#{function}/#{arity}"}
      end)

    keyed_copies =
      Enum.map(copy_mfas, fn {module, function, arity} ->
        {Atom.to_string(module), "#{function}@async/#{arity}"}
      end)

    (keyed_functions ++ keyed_copies)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.map(fn {module, keys} -> {module, Enum.sort(keys)} end)
    |> Enum.sort()
  end

  @doc """
  Lists the modules whose IR, full or library IR (see `build_missing_module_defs!/3`), the entry files
  rendered from the given MFAs read: the modules of those MFAs and of the manually ported MFAs with clause
  heads, each once. All of the latter are listed, whether the runtime ships them or not, so that the IR
  kept between builds doesn't depend on which of them the app reaches. Only the modules the module info
  PLT holds are listed, since the IR PLT is built for those alone (an Erlang module has no IR).
  """
  @spec list_ir_modules([mfa], PLT.t()) :: [module]
  def list_ir_modules(mfas, module_info_plt) do
    [mfas, manually_ported_mfas_with_clause_heads()]
    |> Stream.concat()
    |> Stream.map(fn {module, _function, _arity} -> module end)
    |> Stream.uniq()
    |> Enum.filter(&PLT.member?(module_info_plt, &1))
  end

  @doc """
  Lists the Elixir modules referenced by the given MFAs that declare JS imports. The IR PLT tells
  the Elixir modules apart from the Erlang ones, and the module info PLT says which of them declare
  imports without touching their code paths; with nil, every module is asked.
  """
  @spec list_js_import_modules(list(mfa), PLT.t(), PLT.t() | nil) :: list(module)
  def list_js_import_modules(mfas, ir_plt, module_info_plt) do
    mfas
    |> filter_elixir_mfas(ir_plt)
    |> Enum.map(fn {module, _function, _arity} -> module end)
    |> Enum.uniq()
    |> Enum.filter(&(Reflection.js_imports?(&1, module_info_plt) and &1.__js_imports__() != []))
  end

  @doc """
  Lists the modules whose IR a compile keeps for its bundles: the modules the runtime entry file reads
  (see `list_ir_modules/2`) and the modules each page reaches, each once. A page's modules are given as
  the `MapSet` of the modules of its reachable MFAs, as a page state keeps it, so they include the
  page itself: every page is kept, and a component no page reaches is not. Only the modules the
  module info PLT holds are listed, since the IR PLT is built for those alone. The compile task also
  keeps the modules the derived definitions were resolved from (the `read_modules` of
  `t:derived_definitions/0`), which it adds to this list itself.
  """
  @spec list_kept_modules([mfa], [{module, MapSet.t(module)}], PLT.t()) :: [module]
  def list_kept_modules(runtime_mfas, modules_by_page, module_info_plt) do
    page_reached_modules =
      modules_by_page
      |> Enum.reduce(MapSet.new(), fn {_page_module, modules}, acc ->
        MapSet.union(acc, modules)
      end)
      |> Enum.filter(&PLT.member?(module_info_plt, &1))

    runtime_mfas
    |> list_ir_modules(module_info_plt)
    |> Enum.concat(page_reached_modules)
    |> Enum.uniq()
  end

  @doc """
  Lists, for each page, what its client code reaches: the MFAs reachable from it and the struct
  types it names, which the MFAs do not show, since a type's struct functions ship in its chunks
  rather than in the page's bundle. Each page is walked once (see `CallGraph.list_page_reach/5`), in
  concurrent tasks, through the reader of a graph shared with those tasks (see
  `CallGraph.with_shared_graph/2`) and the server callback analyses they compute, for this call.
  With no page, the graph is not read.

  What the data layer keeps of the page's reach is built from it (see `build_kept_page_reach/4`).

  ## Options

    * `:impls?` - whether to list the MFAs the page reaches through the protocol implementations for
      struct types too (see `CallGraph.list_page_impl_mfas/6`), as `:impl_mfas`. Pass it only with
      the graph without the manually ported functions. Defaults to `false`.

  Benchmark: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/compiler/list_reach_by_page_2/README.md
  """
  @spec list_reach_by_page([module], CallGraph.t(), T.opts()) :: [{module, page_reach}]
  def list_reach_by_page(page_modules, call_graph, opts \\ [])

  def list_reach_by_page([], _call_graph, _opts), do: []

  def list_reach_by_page(page_modules, call_graph, opts) do
    module_info_plt = CallGraph.module_info_plt(call_graph)
    walk_opts = [server_only_functions: call_graph.server_only_functions]

    with_shared_page_walks(call_graph, fn read_graph, analyses ->
      reach_opts =
        if opts[:impls?] do
          impl_seeds = CallGraph.page_impl_seeds(read_graph.(), module_info_plt, walk_opts)
          Keyword.put(walk_opts, :impl_seeds, impl_seeds)
        else
          walk_opts
        end

      TaskUtils.map_concurrently(page_modules, fn page_module ->
        reach =
          read_graph.()
          |> CallGraph.list_page_reach(page_module, analyses, module_info_plt, reach_opts)
          |> Map.delete(:component_modules)

        {page_module, reach}
      end)
    end)
  end

  @doc """
  Returns the functions whose waiting copy the bundle of a page with the given MFAs holds: the
  functions of its modules that its own waiting code, the async MFAs among the given ones, reaches in
  the given waiting graph (see `CallGraph.build_waiting_graph/2`), which leads through the runtime's
  and the chunks' functions too. A page with no waiting code holds no copy, and one waiting action
  leaves out the copies only another page's waiting code needs. A function of its modules that isn't
  among its MFAs is listed too, since a module compiled from its BEAM file holds each local function
  its listed ones call, even when another bundle has it. The runtime and the chunks hold every copy
  of their functions.
  """
  @spec list_page_copy_mfas([mfa], mfa_sets, Digraph.t()) :: MapSet.t(mfa)
  def list_page_copy_mfas(mfas, mfa_sets, waiting_graph) do
    case Enum.filter(mfas, &MapSet.member?(mfa_sets.async_mfas, &1)) do
      [] ->
        MapSet.new()

      waiting_mfas ->
        modules = MapSet.new(mfas, fn {module, _function, _arity} -> module end)
        list_reached_copy_mfas(waiting_mfas, modules, mfa_sets, waiting_graph)
    end
  end

  @doc """
  Lists, for each given page, the pages among the modules it reaches, itself excluded. A link or a
  path helper in a template is a call with the page module as an argument, which reaches the page's
  module vertex and through it `__params__/0` and `__route__/0` only (an error page has no
  `__route__/0`), so the modules of a page's reachable MFAs, given as the `MapSet` a page state keeps,
  name exactly the pages it links to, one hop away. A page whose modules are not given, one no compile
  has built, links to no page.
  """
  @spec list_page_links([{module, MapSet.t(module)}], [module]) :: %{module => MapSet.t(module)}
  def list_page_links(modules_by_page, page_modules) do
    page_set = MapSet.new(page_modules)

    links =
      Map.new(modules_by_page, fn {page_module, modules} ->
        linked_pages =
          modules
          |> MapSet.intersection(page_set)
          |> MapSet.delete(page_module)

        {page_module, linked_pages}
      end)

    Map.new(page_modules, &{&1, Map.get(links, &1, MapSet.new())})
  end

  @doc """
  Returns the functions of the given modules whose waiting copy the given waiting functions reach in
  the given waiting graph (see `CallGraph.build_waiting_graph/2`). For a page's own async MFAs and
  its modules, that's what a page state records: a page whose MFAs are unchanged holds other copies
  only when this differs. A function of its modules that is in the runtime or a chunk is listed too,
  since a page state has no MFA list to leave it out by.
  """
  @spec list_reached_copy_mfas([mfa], MapSet.t(module), mfa_sets, Digraph.t()) :: MapSet.t(mfa)
  def list_reached_copy_mfas(waiting_mfas, modules, mfa_sets, waiting_graph) do
    waiting_mfas
    |> walk_waiting_copies(mfa_sets, waiting_graph)
    |> Enum.filter(fn {module, _function, _arity} -> MapSet.member?(modules, module) end)
    |> MapSet.new()
  end

  @doc """
  Returns the sorted types and exception callbacks whose chunks look up atoms (see
  `looks_up_atoms?/1`): every one of each signature whose chunk does, since it loads the whole chunk.
  Takes the chunks as bundled, folded (see `fold_chunks/4`).
  """
  @spec list_atom_lookup_types(%{CallGraph.chunk_signature() => [mfa]}) :: [CallGraph.chunk_key()]
  def list_atom_lookup_types(mfas_by_signature) do
    list_types_with_chunks(mfas_by_signature, &looks_up_atoms?/1)
  end

  @doc """
  Returns the types and exception callbacks whose chunks need code scripts, each with the ones it needs
  (see `list_code_scripts/1`), as `list_pattern_making_types/2` does for the regex scripts.
  """
  @spec list_code_script_types(%{CallGraph.chunk_signature() => [mfa]}) :: %{
          CallGraph.chunk_key() => [atom]
        }
  def list_code_script_types(mfas_by_signature) do
    list_scripts_by_type(mfas_by_signature, &list_code_scripts/1)
  end

  @doc """
  Returns the names of the code scripts that the given MFAs need, sorted. They need `:code_table` when
  one of them reads the code table, which keeps the old code of modules and the ones that were replaced
  (see `build_code_table_js/1`), and `:code_loader` with it when one of them loads modules (see
  `build_code_loader_js/1`).

  `:erlang.module_loaded/1` needs none: only the module itself says whether it's loaded. Neither does
  `:code.is_loaded/1` on its own, which a page with a GenServer has for its crash reports. A caller that
  can use the file it gives reaches `:erlang.pre_loaded/0` too (see `Hologram.Compiler.CallGraph`),
  except the hand-ported `:code.which/1`, which tells the preloaded modules by itself.
  """
  @spec list_code_scripts([mfa]) :: [atom]
  def list_code_scripts(mfas) do
    cond do
      Enum.any?(mfas, &(&1 in @code_loader_mfas)) -> [:code_loader, :code_table]
      Enum.any?(mfas, &(&1 in @code_table_mfas)) -> [:code_table]
      true -> []
    end
  end

  @doc """
  Returns the sorted types and exception callbacks whose chunks use the client's file system (see
  `uses_file_system?/1`): every one of each signature whose chunk does, since it loads the whole
  chunk. Takes the chunks as bundled, folded (see `fold_chunks/4`).
  """
  @spec list_file_system_types(%{CallGraph.chunk_signature() => [mfa]}) :: [CallGraph.chunk_key()]
  def list_file_system_types(mfas_by_signature) do
    list_types_with_chunks(mfas_by_signature, &uses_file_system?/1)
  end

  @doc """
  Returns the types and exception callbacks whose chunks hold a function that makes regex patterns,
  each with the sorted list of the regex scripts it needs (see `list_regex_scripts/2`): the ones each
  chunk whose signature holds it needs, since it loads the whole chunk. Takes the chunks as bundled,
  folded (see `fold_chunks/4`), and the pattern makers `CallGraph.list_pattern_makers/1` returns.
  """
  @spec list_pattern_making_types(
          %{CallGraph.chunk_signature() => [mfa]},
          CallGraph.pattern_makers()
        ) ::
          %{CallGraph.chunk_key() => [CallGraph.regex_script()]}
  def list_pattern_making_types(mfas_by_signature, pattern_makers) do
    list_scripts_by_type(mfas_by_signature, &list_regex_scripts(&1, pattern_makers))
  end

  @doc """
  Lists the page modules recorded in the given module info PLT, sorted by name.
  """
  @spec list_pages(PLT.t()) :: list(module)
  def list_pages(module_info_plt) do
    list_modules_where(module_info_plt, :page?)
  end

  @doc """
  Returns the shapes of the queries the given modules write in one piece (see
  `Hologram.Compiler.QueryChains.shapes/1`), by module, whatever tier their functions run on. Without
  modules given, the ones of every module the given module info PLT holds.

  Only the modules the PLT records as calling a query stage are read, their IR built into the IR PLT
  where it's missing. A query a macro's body builds itself counts in the macro's module, read from the
  module's code, since the IR holds no macros. One in a macro's `quote` counts in the modules it lands
  in. A module writing no such query is left out.
  """
  @spec list_query_shapes(PLT.t(), PLT.t(), [module] | nil) ::
          %{module => [QueryChains.shape(), ...]}
  def list_query_shapes(module_info_plt, ir_plt, modules \\ nil) do
    all_stage_callers = list_modules_where(module_info_plt, :query_stages?)

    stage_callers =
      if modules do
        listed = MapSet.new(modules)
        Enum.filter(all_stage_callers, &(&1 in listed))
      else
        all_stage_callers
      end

    build_missing_ir!(ir_plt, stage_callers)

    query_shapes_by_module(stage_callers, ir_plt)
  end

  @doc """
  Returns the sorted list of the regex scripts the given MFAs need: `:regex_engine` when one of them
  makes regex patterns, and `:regex_compiler` when one compiles them from strings, given the pattern
  makers `CallGraph.list_pattern_makers/1` returns. The compiler is never listed without the
  engine, since each function that needs the compiler needs the engine too.
  """
  @spec list_regex_scripts([mfa], CallGraph.pattern_makers()) :: [CallGraph.regex_script()]
  def list_regex_scripts(mfas, pattern_makers) do
    pattern_makers
    |> Enum.filter(fn {_script, makers} -> needs_regex_script?(mfas, makers) end)
    |> Enum.map(fn {script, _makers} -> script end)
    |> Enum.sort()
  end

  @doc """
  Returns the sorted names of the runtime's atoms, which the runtime registers when it looks up
  atoms, and a chunk of their own otherwise (see `put_runtime_atoms_chunk/2`): the ones the function
  bodies in its entry file name (see `Hologram.Compiler.BodyAtoms.list/1`), all the ones in the entry
  file of the error bundle, which makes none before the first error, and the ones Hologram's own
  JavaScript in the given dir makes when it runs. The dir's `erlang` folder is left out: its functions
  are rendered into the bundles that need them.
  """
  @spec list_runtime_body_atoms(T.file_path(), T.file_path(), T.file_path()) :: [String.t()]
  def list_runtime_body_atoms(entry_file_path, error_entry_file_path, js_dir) do
    runtime_atoms =
      entry_file_path
      |> File.read!()
      |> BodyAtoms.list()

    error_atoms =
      error_entry_file_path
      |> File.read!()
      |> BodyAtoms.list_all()

    (runtime_atoms ++ error_atoms ++ list_own_js_atoms(js_dir))
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Lists the names of the manually ported Elixir functions that a runtime defines, like
  `"String.trim/1"`, sorted. Takes what the runtime is built from: the keys of its optional
  subsystems and the ported functions it's given (see the `:subsystems` and `:ported_mfas` opts of
  `build_runtime_js/5`). The functions that the error bundle defines are left out, since every build
  ships all of them.
  """
  @spec list_runtime_ported_function_names([atom], [mfa]) :: [String.t()]
  def list_runtime_ported_function_names(subsystem_keys, ported_mfas) do
    subsystem_keys
    |> Enum.map(&fetch_optional_runtime_subsystem!/1)
    |> list_runtime_ported_mfas(ported_mfas)
    |> Enum.map(fn {module, function, arity} ->
      "#{Reflection.module_name(module)}.#{function}/#{arity}"
    end)
    |> Enum.sort()
  end

  @doc """
  Lists the manually ported Elixir functions that the runtime defines from generated entries (see
  `render_ported_functions/2`): all of the given ones, by default every manually ported function, but
  the ones that the error bundle defines and the ones that ship only with an optional runtime subsystem
  which isn't among the given ones.
  """
  @spec list_runtime_ported_mfas([map], [mfa]) :: [mfa]
  def list_runtime_ported_mfas(
        subsystems,
        ported_mfas \\ CallGraph.manually_ported_elixir_mfas()
      ) do
    reject_unshipped_subsystem_ports(
      ported_mfas -- CallGraph.error_manually_ported_elixir_mfas(),
      subsystems
    )
  end

  @doc """
  Returns the sorted list of the regex scripts every page needs: the ones the runtime's code needs
  (see `list_regex_scripts/2`), and the regex engine when the client's data model holds a `format:`,
  which every write of the attribute is checked by. A `format:` comes parsed, so it doesn't need the
  regex compiler. A server-only attribute's `format:` is not in the client's model.
  """
  @spec list_shared_regex_scripts([mfa], CallGraph.pattern_makers(), [module]) ::
          [CallGraph.regex_script()]
  def list_shared_regex_scripts(runtime_mfas, pattern_makers, entity_types) do
    runtime_scripts = list_regex_scripts(runtime_mfas, pattern_makers)

    if :regex_engine not in runtime_scripts and
         Enum.any?(entity_types, &(client_formats(&1) != [])) do
      [:regex_engine | runtime_scripts]
    else
      runtime_scripts
    end
  end

  @doc """
  Lists the literal refs the template of the given module IR declares, and the components it
  renders, as `t:template_refs/0`. A ref whose name only an expression knows, like
  `$ref={@input_ref}`, is left out. So is a component a dynamic tag renders. A component's slot
  content follows it, since the template that writes the content declares its refs.

  ## Examples

      iex> list_template_refs(IR.for_module(MyComponent))
      {:seq, [{:ref, :search, 0}, {:loop, {:ref, :item, 1}}, {:component, MyApp.Card}]}
  """
  @spec list_template_refs(IR.t()) :: template_refs
  def list_template_refs(ir) do
    ir
    |> template_ir()
    |> collect_template_refs()
  end

  @doc """
  Lists the literal refs the template of each given module declares, as `list_template_refs/1`
  does, by module. A module missing from the IR PLT declares none, as `validate_prop_usages/2`
  finds it using no component: without a BEAM source it has no IR to walk.
  """
  @spec list_template_refs_by_module([module], PLT.t()) :: %{module => template_refs}
  def list_template_refs_by_module(modules, ir_plt) do
    Map.new(modules, fn module ->
      case PLT.get(ir_plt, module) do
        {:ok, ir} -> {module, list_template_refs(ir)}
        :error -> {module, {:seq, []}}
      end
    end)
  end

  @doc """
  Lists the templatables whose prop usages a compile validates: every one when no earlier validation
  is kept (`template_modules` nil), else the ones the module digests diff added or edited, and the
  ones whose template uses an added, edited or removed module, as `template_modules` (each
  templatable's used modules, from `validate_prop_usages/2`) records them. A usage's validity
  depends on its template and on the used component's props, which live in those modules' beams
  alone.
  """
  @spec list_templatables_to_validate([module], map, %{module => MapSet.t(module)} | nil) ::
          [module]
  def list_templatables_to_validate(templatable_modules, _module_digests_diff, nil) do
    templatable_modules
  end

  def list_templatables_to_validate(templatable_modules, module_digests_diff, template_modules) do
    changed_modules =
      MapSet.new(
        module_digests_diff.added_modules ++
          module_digests_diff.edited_modules ++ module_digests_diff.removed_modules
      )

    Enum.filter(templatable_modules, fn module ->
      MapSet.member?(changed_modules, module) or
        not MapSet.disjoint?(template_modules[module], changed_modules)
    end)
  end

  @doc """
  Returns the sorted names of the Unicode properties whose data the app's fixed regexes need on the
  client (see `Hologram.Compiler.RegexUnicode.data_names/1`), given the pattern makers
  `CallGraph.list_pattern_makers/1` returns and the entity types. The fixed regexes are:

    * the regex literals of each module with a function that makes patterns, read from its BEAM code.
      They can be in functions that no client code reaches.

    * the ones in the persisted attributes of such a module, when `module_info/0` or `module_info/1`
      of the module is among the pattern makers

    * the `format:` ones that the client's data model holds (see `list_shared_regex_scripts/3`)

  With ucp, which the `u` modifier sets, a regex also needs the data of the properties that its
  shorthands, POSIX classes and word boundaries are read by.

  A regex the parser doesn't handle is left out, since only the regex compiler can run it.
  """
  @spec list_used_regex_properties(CallGraph.pattern_makers(), [module]) :: [String.t()]
  def list_used_regex_properties(%{regex_engine: pattern_makers}, entity_types) do
    module_regexes =
      pattern_makers
      |> Enum.map(fn {module, _function, _arity} -> module end)
      |> Enum.uniq()
      |> TaskUtils.map_concurrently(&list_module_regexes(&1, pattern_makers))
      |> Enum.concat()

    format_regexes =
      for entity_type <- entity_types,
          format <- client_formats(entity_type),
          do: {Regex.source(format), Regex.opts(format)}

    module_regexes
    |> Enum.concat(format_regexes)
    |> Enum.uniq()
    |> Enum.flat_map(&regex_property_names/1)
    |> Enum.uniq()
    |> Enum.flat_map(&RegexUnicode.data_names/1)
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Tells whether live reload is on in the bundles this build makes. It runs in dev only, and in test,
  so that the feature tests can drive it, as the SSE stream's live reload subscription does.
  """
  @spec live_reload?() :: boolean
  def live_reload?, do: Hologram.env() in [:dev, :test]

  @doc """
  Tells whether the given MFAs look up atoms by name, as `String.to_existing_atom/1` does. All such
  lookups go through one port, which finds an atom only once something on the client made it, so the
  bundles list the atoms that code names but hasn't made yet (see `build_page_js/4`).
  """
  @spec looks_up_atoms?([mfa]) :: boolean
  def looks_up_atoms?(mfas), do: {:erlang, :_existing_atom, 1} in mfas

  @doc """
  Loads the module info PLT from its dump file in the build dir if the file exists, or creates an empty PLT.
  Returns the PLT, the dump path, and the dump file's mtime in posix seconds (nil when there is no dump),
  which `build_module_info_plt!/3` uses to decide which entries can be reused.
  """
  @spec maybe_load_module_info_plt(T.file_path(), T.opts()) ::
          {PLT.t(), String.t(), non_neg_integer | nil}
  def maybe_load_module_info_plt(build_dir, opts \\ []) do
    plt = PLT.start(opts)
    dump_path = Path.join(build_dir, Reflection.module_info_plt_dump_file_name())
    dumped_at = module_info_dumped_at(dump_path)

    PLT.maybe_load(plt, dump_path)

    {plt, dump_path, dumped_at}
  end

  @doc """
  Returns the mtime in posix seconds of the module info dump at the given path, which
  `build_module_info_plt!/3` takes as `dumped_at`, or nil when there is no dump.
  """
  @spec module_info_dumped_at(T.file_path()) :: non_neg_integer | nil
  def module_info_dumped_at(dump_path) do
    case File.stat(dump_path, time: :posix) do
      {:ok, %File.Stat{mtime: mtime}} -> mtime
      {:error, _reason} -> nil
    end
  end

  @doc """
  Returns what tells the module info dump at the given path from another one: its mtime in posix
  seconds and the token `dump_module_info_plt/2` wrote with it, or nil when there is no dump. Each
  dump gets a new random token, so another compile's dump written within the same second has
  another stamp. The token is nil when there is none, as in a build dir only an older Hologram
  wrote to. An older Hologram that rewrites the dump leaves the token there, and the mtime alone
  tells its dump apart then.
  """
  @spec module_info_dump_stamp(T.file_path()) :: {non_neg_integer, String.t() | nil} | nil
  def module_info_dump_stamp(dump_path) do
    case File.stat(dump_path, time: :posix) do
      {:ok, %File.Stat{mtime: mtime}} -> {mtime, read_module_info_dump_token(dump_path)}
      {:error, _reason} -> nil
    end
  end

  @doc """
  Splits the given pages into the ones a compile must rebuild and the ones whose bundle it can reuse.

  A page is rebuilt when the pages PLT holds no state for it (a new page, or the first compile in a
  VM), when the modules of its kept MFAs or of its components, the ones the runtime holds included,
  meet `reaching_modules` (see
  `Hologram.Compiler.CallGraph.list_modules_reaching/2`: every way a page's bundle depends on a
  module is a path in the call graph from a vertex of the page, or of a component it renders, to that
  module, except what changes through a protocol), when the bundle its kept state describes, its gzip
  copy or its source map is no longer on disk, or when that bundle belongs to a static dir other than
  the given one. For what changes through a protocol, the compile task adds the modules whose waiting
  functions or copies changed to `reaching_modules`, and `partition_pages_to_rebuild/3` checks the
  copies each page holds. A page whose bundle's recorded inputs no longer match `js_fingerprints`, the
  fingerprints of the files now, is rebuilt as well (see `js_inputs_changed?/2`): no beam moves when a
  JavaScript file a bundle inlines is edited. A page in `pending_pages` is rebuilt too: an earlier
  compile set out to build it and did not, so its kept bundle may predate an edit.

  Returns `{pages_to_rebuild, kept_pages}`, where the kept pages carry their state, both in the order
  the pages were given.
  """
  @spec partition_affected_pages(
          [module],
          MapSet.t(module),
          %{String.t() => js_input_fingerprint},
          MapSet.t(module),
          PLT.t(),
          T.file_path()
        ) ::
          {[module], [{module, map}]}
  def partition_affected_pages(
        page_modules,
        reaching_modules,
        js_fingerprints,
        pending_pages,
        pages_plt,
        static_dir
      ) do
    {kept_pages, pages_to_rebuild} =
      page_modules
      |> Enum.map(fn page_module ->
        page_state =
          keepable_page_state(
            pages_plt,
            page_module,
            reaching_modules,
            js_fingerprints,
            pending_pages,
            static_dir
          )

        {page_module, page_state}
      end)
      |> Enum.split_with(fn {_page_module, page_state} -> page_state end)

    {Enum.map(pages_to_rebuild, fn {page_module, nil} -> page_module end), kept_pages}
  end

  @doc """
  Returns what the client's data layer is compiled with, derived from what the data layer keeps of
  each page's reach (see `build_kept_page_reach/4`). Nothing is walked here, beyond the rules every
  entity type declares, which the policy digest is taken over.

  `:entity_types` are the types a client can ever hold or mention - every entity type the pages'
  client code mentions, the ones it reaches from them by the names it spells (see `:synced_types`),
  and the user entity type when a page reads the session user from the context, which the client
  answers from its database. A client
  constructs and validates entities as well as reading them, and a type it constructs is one it
  has to be told the declarations of. A type neither named nor mentioned is left out, which is what
  keeps an app's other tables out of a file every page load serves.

  When the given module info PLT records a user entity type, the grant type joins the entity
  types: a client holds grant rows, and a row of a type the model does not name cannot be read back
  at all. No browser code names that type - `can?/3` reads it inside the framework - so it is
  added here rather than derived.

  Every entity type declaring a policy or a role joins them too, with every type those types' rules
  read through relationships and every type the derived fields holding rows and the inverses of all
  of these lead to, whether or not a page checks permissions. A check's argument is whatever a
  template passes - a constructed struct as often as a queried row, `can?(user, :create, %Task{})`
  being the ordinary spelling of a create check - so which types get checked is not derivable from
  the queries. Shipping every such type's rules and roles is what lets the client answer every
  check the way the server would - a role check validates and expands the role from the type's
  own declarations, rules or none. What is left out is exactly the types declaring neither and
  led to by none, which is what lets the client read an ABSENT entry as the server's own default
  deny. And every build ships them, rather than only one whose pages check, so that any tab of a
  browser can hand its rules to a tab built with other ones (see `render_rules/1`).

  `:role_modules` are the project's global role modules: a client asking whether a user holds a
  global role needs every one of them to refuse an unknown one and to expand the one asked about.

  `:user_entity` is the project's user entity type, which a client answers the session user's
  row from (see `Hologram.Template.Renderer`'s `{Hologram, :user}` context), or nil when the model
  designates none or the client doesn't hold the type. A user entity type declaring no rule is
  one nobody may read, so no row of it ever reaches a client, and the model leaves it out unless a
  page reaches it or reads the session user.

  `:data_model_digest` is the client digest of the build (see
  `Hologram.Migration.History.client_digest/2`): the digest of the project's data model, of every
  entity type and global role the module info PLT records, whatever the pages reach, with the given
  versions of the release's finalized migrations (see `Hologram.Migration.History.release_versions/0`)
  - so that two builds share it only when they have the same model and the same migration files,
  and a migration that leaves the model's digest as it was still sets a tab of the build before it
  apart. It is the model's digest itself for a project with no finalized migration, and nil when the
  PLT records no entity type: the application declares no data model.

  `:policy_digest` is the digest of the rules of those same entity types (see
  `Hologram.Policy.digest/1`), nil with the data model digest. A client greets with it, and a server
  running other rules sends it the ones it enforces.

  `:synced_types` are the entity types sync sends rows of, sorted by name: the types the pages'
  client code mentions, those it reaches from them by the names it spells (a relationship it
  includes or a path goes through, a derived field it reads), and the user type when a page reads
  the session user, as
  for `:entity_types` - kept syncing whichever of its rows the read rules let the user hold - and,
  when the build checks permissions on the client (see `permission_checking?/1`), the types every
  rule of those types reads through relationships, with the grant type when the model has one. Read
  rules count too, since the browser decides them in `can?`. They are followed one step: client code
  checks only rows of types it queries or mentions, and a rule's chains already follow its
  delegations. A chain's types stop before its first type no session may read (see
  `Hologram.Policy.readable_prefix/2`), since no client gets a row of it, nor any row reached
  through it. Code in a protocol implementation the page can dispatch to counts as client code,
  that of a type it holds through rows once `fold_held_impls/5` has folded it into the given reach,
  but an implementation doesn't name the type it's written for (see `build_kept_page_reach/4`). A type
  only server code names, like an audit log, is left out, rules or not, and never reaches a browser.
  A name the code only builds at run time names nothing here, and a derived query reading such a
  type is refused on its render (see
  `Hologram.Template.Renderer`). The server reads the list (see
  `Hologram.DB.QueryCache.synced_types/0`). The client is told it, refusing a query that reads
  another type the same way (see `build_sync_constants_js/1`), and names it when it greets, so a
  server running a newer model can tell which types a tab built with this one reads.

  `:lazy_types` are those of the synced types declared `sync_mode: :lazy` (see `Hologram.Entity`),
  sorted by name: sync sends a browser only the rows of such a type its queries read, never the
  whole type. They stay among the synced types, so a query reading one is not refused. The server
  reads them (see `Hologram.DB.QueryCache.lazy_types/0`), and the client is told them and names
  them when it greets, so a server whose build syncs a type the other way tells it to reload.

  `:page_types` are each page's share of those, sorted by name: the types its own client code
  reaches the same way, with the user type when it reads the session user, and the types its rules
  read and the grant type when it checks permissions on the client. A session fills them first, so
  the page the client opened is answered before the rest of the app's rows arrive (see
  `Hologram.Sync.PageTypes`).

  Benchmark: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/compiler/build_sync_constants_3/README.md
  """
  @spec build_sync_constants(%{module => kept_page_reach}, PLT.t(), list(String.t())) ::
          sync_constants
  def build_sync_constants(reach_by_page, module_info_plt, migration_versions) do
    # One listing, from the module info PLT, for the mentions, the checked set and the data model
    # digest.
    all_entity_types = Reflection.list_entities(module_info_plt)
    role_modules = Reflection.list_roles(module_info_plt)

    # A page mentions an entity type however it spells the mention: `%Task{}` compiles to a call
    # to `Task.__struct__/1`, `Task.new(...)` calls an MFA of `Task`, and `Entity.new(Task, ...)`
    # hands the module over as a value. All three reach the module itself, because the call graph
    # links every module it reaches to its own `__struct__/0` and `__struct__/1` whenever the
    # module has a struct (`CallGraph.list_struct_edges/2`). Every entity type has
    # one, so every spelling lands among the struct types the page names (its MFAs leave the
    # struct functions out, which ship in the type's chunks), and telling a mention apart from a
    # call would answer nothing this does not. Each page's modules are asked about the entity types
    # rather than joined into one set: a page reaches far more modules than there are entity types.
    #
    # From the types a page mentions, the ones its code reaches through them by name: what a type
    # leads to by a relationship or a derived field whose name the page's code spells as an atom
    # (see build_kept_page_reach/4) - an include, a path, a quantifier's set, a derived field it
    # reads, a field a template reads off a row - again from those, until nothing new is named. Per
    # page, since a name means something only on the types that page reaches.
    #
    # A page reading the session user from the context reads its row though nothing names the
    # type, so the names are followed from it too.
    user_entity = Reflection.user_entity(module_info_plt)

    {reached_by_page, _named_by} =
      Enum.map_reduce(reach_by_page, %{}, fn {page_module, reach}, named_by ->
        start_types =
          all_entity_types
          |> Enum.filter(&MapSet.member?(reach.modules, &1))
          |> MapSet.new()
          |> put_page_user_type(user_entity, reach)

        {page_types, named_by} =
          named_entity_types(start_types, start_types, reach.atoms, named_by)

        {{page_module, page_types}, named_by}
      end)

    named_entity_types =
      Enum.reduce(reached_by_page, MapSet.new(), fn {_page_module, page_types}, types ->
        MapSet.union(types, page_types)
      end)

    # A page reading the session user from the context answers it from the browser's database on
    # every render, so the user type is reached like a type a query reads - kept syncing whichever
    # of its rows the read rules let the user hold - though nothing names it.
    reached_entity_types = put_session_user_type(named_entity_types, user_entity, reach_by_page)

    # Rules and roles are baked for every type declaring a rule or a role, reached or not, and for
    # the types those lead to - the set a server hands a client built with other rules (see
    # render_rules/1), so a tab of this build can hand a tab of another the same entries the server
    # would. Trimming them to the reached types would save at most about 0.5 KB gzipped on the
    # feature test app, and a type that reaches the client as data the compiler cannot see would be
    # denied there while the server allows it.
    entity_types =
      reached_entity_types
      |> MapSet.union(checked_entity_types(all_entity_types))
      |> put_grant_type(all_entity_types)
      |> rules_entity_types()

    # What each type's rules read, worked out once for the build and every checking page.
    rule_types =
      if permission_checking?(reach_by_page),
        do: Map.new(reached_entity_types, &{&1, rule_entity_types(&1)}),
        else: %{}

    page_types =
      Map.new(reached_by_page, fn {page_module, types} ->
        checks_permissions? = reach_by_page[page_module].checks_permissions?
        {page_module, synced_types(types, entity_types, checks_permissions?, rule_types)}
      end)

    synced_types =
      synced_types(
        reached_entity_types,
        entity_types,
        permission_checking?(reach_by_page),
        rule_types
      )

    lazy_entity_types =
      module_info_plt
      |> PLT.keys(%{lazy_entity?: true})
      |> MapSet.new()

    %{
      data_model_digest: data_model_digest(all_entity_types, role_modules, migration_versions),
      entity_types: entity_types,
      lazy_types: Enum.filter(synced_types, &MapSet.member?(lazy_entity_types, &1)),
      page_types: page_types,
      policy_digest: policy_digest(all_entity_types),
      role_modules: role_modules,
      synced_types: synced_types,
      user_entity: if(MapSet.member?(entity_types, user_entity), do: user_entity)
    }
  end

  @doc """
  Builds the JavaScript statement that sets the client's data layer constants,
  `globalThis.Hologram.sync`, from the given sync constants (see `build_sync_constants/3`): the
  global roles with the role modules carrying each, the model of the entity types the client holds,
  the build's client digest of the project's data model, the digest of the rules it was rendered
  with, the sync protocol version, the entity types sync sends rows of - which a query the browser
  answers may only read - those of them sync sends only the rows of the queries reading them, and
  the user entity type.

  The statement goes into the data model bundle (see `build_data_model_js/1`), which the build
  writes next to the runtime bundle, so a data model edit leaves the runtime bundle as it is. The
  constants say what the bundles were built against, said by a bundle itself. They have to be baked
  in rather than handed over at page render: the check these answer is whether a client's JAVASCRIPT
  is stale, and a value the current server puts in the page would always agree with the current
  server.

  `null` when the APPLICATION declares no entity type - the sync constants carry no data model
  digest then (see `build_sync_constants/3`) - which is the fact `application.ex` gates the database
  children on and `Handshake.check/1` refuses sync by. The three answer alike on purpose: the
  bundle claims a data layer exactly when the server has one. Null rather than nothing, so a
  client reads one unambiguous value instead of probing for a missing global - and rather than
  `{}`, which is truthy, so every "does this bundle sync?" check would pass on a bundle that never
  syncs. Such a build ships no data layer, so the runtime script sets the null itself (see
  `build_runtime_js/5`) and no data model bundle is written.

  This is NOT the same as the build's own `:entity_types` being empty, which says only that no
  page reaches a query, no type declares a rule or a role, and the model has no user entity type. Such an app HAS a database
  and will answer a greeting, so its bundle keeps saying so: the client greets, its session
  syncs no type, and its model is empty because nothing syncs yet - not because nothing
  can.

  The model is rendered from what the entity types declare when this is called, which is why the
  compile task keeps the statement with the data layer it derived, and builds the constants and
  the statement together: the rules the model renders are the ones the policy digest was taken over
  only while nothing between the two moved them.

  Benchmark: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/compiler/build_sync_constants_js_1/README.md
  """
  @spec build_sync_constants_js(sync_constants) :: String.t()
  def build_sync_constants_js(sync_constants) do
    if sync_constants.data_model_digest == nil do
      ~s/globalThis.Hologram.sync = null;/
    else
      model = render_entity_model(sync_constants.entity_types)

      expanded_roles = render_global_expanded_roles(sync_constants.role_modules)

      policy_digest = Jason.encode!(sync_constants.policy_digest)

      synced_types =
        sync_constants.synced_types
        |> Enum.map(&Codec.encode_enum_value/1)
        |> Jason.encode!()

      lazy_types =
        sync_constants.lazy_types
        |> Enum.map(&Codec.encode_enum_value/1)
        |> Jason.encode!()

      user_entity = render_user_entity(sync_constants.user_entity)

      ~s/globalThis.Hologram.sync = {dataModelDigest: "#{sync_constants.data_model_digest}", expandedRoles: #{expanded_roles}, lazyTypes: #{lazy_types}, model: #{model}, policyDigest: #{policy_digest}, protocolVersion: #{Frame.protocol_version()}, syncedTypes: #{synced_types}, userEntity: #{user_entity}};/
    end
  end

  @doc """
  Returns `{pages_to_rebuild, kept_pages}`: the pages this compile must rebuild, which it lists with
  their batches (see `list_bundle_reach_by_page/5`), and the pages whose kept bundle it can reuse,
  each with its state.

  Options:

    * `:gate` - the dynamic call gate the pages are listed with (see
      `Hologram.Compiler.DynamicCallGate`); read only with `:relist_all?`, where the kept pages are
      listed again with it, as their kept MFA lists were. Defaults to none.
    * `:mfa_sets` - the MFA sets `:waiting_graph` was built with; read only with it.
    * `:pages_plt` - the PLT of page states kept by `Hologram.Compiler.Cache`.
    * `:page_mfas_plt` - the PLT of page MFA lists kept by `Hologram.Compiler.Cache`; read only with
      `:relist_all?`. A kept page it has no list for is rebuilt then.
    * `:pending_pages` - the pages an earlier compile left unbuilt (see
      `Hologram.Compiler.Cache.put_pending_pages/1`); they are rebuilt whether or not the edit reaches
      them. It can also hold removed pages that haven't been reported yet, which match none of the
      given pages. Defaults to none.
    * `:reaching_modules` - the modules whose JavaScript can differ from what the kept bundles hold:
      the ones that reach the changed ones, from
      `Hologram.Compiler.CallGraph.list_modules_reaching/2`, and the ones whose waiting functions or
      copies changed; see `partition_affected_pages/6` for what makes a page affected.
    * `:js_fingerprints` - the fingerprints now of the files the kept bundles read (see
      `fingerprint_js_inputs/2`); a kept page whose recorded inputs, or those of a file it shares
      code through, no longer match them is rebuilt. Defaults to none, which only a page that
      recorded no input matches.
    * `:list_atoms?` - whether every page's bundle must have the atom list, because the runtime or a
      chunk looks up atoms (see `looks_up_atoms?/1`). An otherwise kept page is rebuilt when its
      bundle has the list and shouldn't, or the other way round. Defaults to false.
    * `:static_dir` - the dir this compile writes its bundles to; a kept bundle must live there.
    * `:relist_all?` - when the runtime bundle's MFA set, what its dynamic calls open or its
      indirect calls (see `Hologram.Compiler.CallGraph.runtime_dynamic_calls/3`) changed, or the option
      rules that are off for the pages (see
      `Hologram.Compiler.CallGraph.list_chunk_mfas_with_off_rules/5`). A kept page's MFAs can then
      have moved although nothing it reaches was edited: a function that joined the runtime's set
      leaves the page's bundle, and one that left it enters, and a reflection function the runtime
      opens or closes enters or leaves it, and so does the code a rule that goes off or on again
      gates. The otherwise kept pages are listed again and those whose
      list or component modules differ from the ones their bundle was built from are rebuilt, and
      listed again with their batch: few pages move, and a page's list is taken when the page is
      built.
    * `:rebuild_all?` - when the JS import modules the runtime registers changed. Page bundles leave
      those imports out, which their MFA lists do not show, so every page is rebuilt.
    * `:waiting_graph` - the graph of waiting code (see `CallGraph.build_waiting_graph/2`), given when
      it can have changed. The waiting copies a page holds can then have changed although nothing it
      reaches was edited, since `:reaching_modules` stops at protocol functions and waiting code
      reaches copies through them. The otherwise kept pages whose waiting code reaches other copies
      than their state recorded are rebuilt (see `list_reached_copy_mfas/4`). Defaults to none, which
      checks nothing.

  The call graph is read only with `:relist_all?`, so a caller that passes it false may pass nil.
  """
  @spec partition_pages_to_rebuild([module], CallGraph.t() | nil, T.opts()) ::
          {[module], [{module, map}]}
  def partition_pages_to_rebuild(page_modules, call_graph, opts) do
    {pages_to_rebuild, kept_pages} =
      if opts[:rebuild_all?] do
        {page_modules, []}
      else
        partition_affected_pages(
          page_modules,
          opts[:reaching_modules],
          Keyword.get(opts, :js_fingerprints, %{}),
          Keyword.get(opts, :pending_pages, MapSet.new()),
          opts[:pages_plt],
          opts[:static_dir]
        )
      end

    {moved_pages, still_kept_pages} =
      if opts[:relist_all?] do
        relist_kept_pages(kept_pages, call_graph, opts[:page_mfas_plt], opts[:gate])
      else
        {[], kept_pages}
      end

    {copy_changed_pages, copy_unchanged_pages} =
      partition_copy_changed_pages(still_kept_pages, opts[:mfa_sets], opts[:waiting_graph])

    {atom_list_changed_pages, unchanged_pages} =
      partition_atom_list_changed_pages(
        copy_unchanged_pages,
        Keyword.get(opts, :list_atoms?, false)
      )

    rebuilt_pages =
      Enum.concat([
        pages_to_rebuild,
        moved_pages,
        copy_changed_pages,
        atom_list_changed_pages
      ])

    {rebuilt_pages, unchanged_pages}
  end

  @doc """
  Brings the given modules of the call graph, the ones `check_erlang_modules/1` found and the
  edited and added Elixir modules, in line with their BEAM files as they are now, the Elixir modules
  among them with their definition IR, full or library IR, built into the given IR PLT first when it
  doesn't hold it (see `build_missing_module_defs!/3` and `CallGraph.patch_erlang_modules/3`). An
  Elixir module that has no BEAM file or that the graph's module info PLT doesn't hold gets no edges, as
  in `build_graph_modules!/3`.
  """
  @spec patch_erlang_modules!(CallGraph.t(), PLT.t(), [module]) :: CallGraph.t()
  def patch_erlang_modules!(call_graph, ir_plt, modules) do
    # Before the IR, since reading an info is what reports a module without debug info.
    infos = list_beam_infos(call_graph, modules)
    build_missing_module_defs!(ir_plt, list_ir_modules(infos), call_graph.module_info_plt)

    CallGraph.patch_erlang_modules(call_graph, ir_plt, Map.new(infos))
  end

  @doc """
  Brings the module info PLT of the last finished compile in this VM in line with the beams now, in
  place, and returns what changed: the module digests diff (as `diff_module_info_plts/2` returns it,
  each list sorted), whether any entry changed at all (an entry whose mtime moved but whose digest
  did not is changed, but no edit), and the entries the call replaced or removed, by module, with
  `nil` for a module it added (see `restore_module_infos/2`).

  A module the compiler reported since the last compile (`compiled_modules`, see
  `Hologram.Compiler.Tracer.peek/1`) is read, whatever its entry says. Any other beam is checked
  against its entry's mtime and size, as in `build_module_info_plt!/3`, with `dumped_at` the mtime of
  the module info dump on disk when the last compile finished, and read when they moved or when the
  beam is not older than that dump by a second: another OS process compiling the project, or a new
  implementation rewriting a consolidated protocol, changes a beam with no compile in this VM. A
  module of `editable_modules` that is not among `editable_beams` now is looked up as
  `build_module_info_plt!/3` looks up every module, and loses its entry only when the VM has no beam
  for it: a deleted module is purged, while a consolidated protocol whose directory is off the code
  path for a moment (Phoenix's reloader takes it off while it recompiles) and is not read from Mix's
  consolidation directory instead, as in an umbrella, keeps its entry. Leaving
  the entries a scan into a new PLT would copy is what makes a compile that changed nothing cheap: a
  stat per beam, no read.
  """
  @spec patch_module_info_plt!(
          PLT.t(),
          non_neg_integer | nil,
          MapSet.t(module),
          list({module, charlist}),
          MapSet.t(module)
        ) :: {map, boolean, %{module => map | nil}}
  def patch_module_info_plt!(plt, dumped_at, editable_modules, editable_beams, compiled_modules) do
    beam_results =
      TaskUtils.map_concurrently(editable_beams, fn {module, beam_path} ->
        patch_module_info_plt_entry!(plt, module, beam_path, dumped_at, compiled_modules)
      end)

    listed_modules = MapSet.new(editable_beams, fn {module, _beam_path} -> module end)
    umbrella? = Reflection.umbrella?()

    vanished_results =
      editable_modules
      |> MapSet.difference(listed_modules)
      |> Enum.map(&patch_vanished_module_info!(plt, &1, dumped_at, umbrella?))

    results = beam_results ++ vanished_results

    diff = %{
      added_modules: list_results(results, :added),
      edited_modules: list_results(results, :edited),
      removed_modules: list_results(results, :removed)
    }

    previous_infos =
      for {_kind, module, old_info} <- results, into: %{} do
        {module, old_info}
      end

    {diff, previous_infos != %{}, previous_infos}
  end

  @doc """
  Returns the kept module metadata (see `build_module_metadata/1`) brought in line with the module
  digests diff: the entries of the removed and edited modules dropped, the entries of the added and
  edited modules built as `build_module_metadata/1` builds them. The other entries hold, since the
  application tables they come from do not move within a VM.
  """
  @spec patch_module_metadata(%{module => map}, map) :: %{module => map}
  def patch_module_metadata(module_metadata, module_digests_diff) do
    rebuilt_entries =
      for module <- module_digests_diff.added_modules ++ module_digests_diff.edited_modules,
          into: %{} do
        {module, %{app: module_application(module)}}
      end

    module_metadata
    |> Map.drop(module_digests_diff.removed_modules ++ module_digests_diff.edited_modules)
    |> Map.merge(rebuilt_entries)
  end

  @doc """
  Builds the digest of the given names of ported functions (see
  `list_runtime_ported_function_names/2`): the first 16 bytes of the SHA-256 of the names, joined with
  commas, as lowercase hex. An open tab sends its runtime's digest with every page request, and the
  server compares it with its own build's to tell whether that runtime can lack a function.
  """
  @spec ported_functions_digest([String.t()]) :: String.t()
  def ported_functions_digest(names) do
    names
    |> Enum.join(",")
    |> CryptographicUtils.short_digest(16)
  end

  @doc """
  Deletes from the IR PLT the entries of modules not in the given list, full and library IR. Reads the
  keys only, never the values: the table can hold gigabytes.
  """
  @spec prune_ir_plt(PLT.t(), [module]) :: :ok
  def prune_ir_plt(ir_plt, modules) do
    kept_modules = MapSet.new(modules)

    ir_plt
    |> PLT.keys()
    |> Enum.reject(fn
      {:library_ir, module} -> MapSet.member?(kept_modules, module)
      module -> MapSet.member?(kept_modules, module)
    end)
    |> Enum.each(&PLT.delete(ir_plt, &1))
  end

  @doc """
  Puts the code loader's chunk and the code table's among the given folded chunks (see
  `fold_chunks/4`). Their signatures hold `:code_loader` and `:code_table` in place of a struct type, and
  they have no MFAs: their code is JavaScript (see `build_code_loader_js/1` and
  `build_code_table_js/1`). Like the regex chunks, they're never folded with another.
  """
  @spec put_code_chunks(%{CallGraph.chunk_signature() => [mfa]}) ::
          %{CallGraph.chunk_signature() => [mfa]}
  def put_code_chunks(mfas_by_signature) do
    mfas_by_signature
    |> Map.put_new(MapSet.new([:code_loader]), [])
    |> Map.put_new(MapSet.new([:code_table]), [])
  end

  @doc """
  Puts the file system's chunk among the given folded chunks (see `fold_chunks/4`), unless pausable
  execution is off (see `Hologram.pausable_execution?/0`), since the functions that use the file
  system only raise then. The chunk's signature holds `:file_system` in place of a struct type, and
  it has no MFAs (see `build_file_system_js/1`). Like the regex chunks, it's never folded with
  another.
  """
  @spec put_file_system_chunk(%{CallGraph.chunk_signature() => [mfa]}) ::
          %{CallGraph.chunk_signature() => [mfa]}
  def put_file_system_chunk(mfas_by_signature) do
    if Hologram.pausable_execution?(),
      do: Map.put_new(mfas_by_signature, MapSet.new([:file_system]), []),
      else: mfas_by_signature
  end

  @doc """
  Puts the regex chunks among the given folded chunks (see `fold_chunks/4`): the regex engine's, the
  regex compiler's, the one with the Unicode data of every property and, unless the given list of used
  properties is empty, the one with the data of only those (see `list_used_regex_properties/2`).
  Their signatures hold `:regex_engine`, `:regex_compiler`, `:regex_unicode` and `:regex_used_unicode`
  in place of struct types, and they have no MFAs: their code is JavaScript (see
  `build_regex_engine_js/1`, `build_regex_compiler_js/1`, `build_regex_unicode_js/1` and
  `build_regex_used_unicode_js/2`). They are put in after the folding, so they are never folded with
  another.
  """
  @spec put_regex_chunks(%{CallGraph.chunk_signature() => [mfa]}, [String.t()]) :: %{
          CallGraph.chunk_signature() => [mfa]
        }
  def put_regex_chunks(mfas_by_signature, used_properties) do
    mfas_with_scripts =
      mfas_by_signature
      |> Map.put_new(MapSet.new([:regex_compiler]), [])
      |> Map.put_new(MapSet.new([:regex_engine]), [])
      |> Map.put_new(MapSet.new([:regex_unicode]), [])

    if used_properties == [],
      do: mfas_with_scripts,
      else: Map.put_new(mfas_with_scripts, MapSet.new([:regex_used_unicode]), [])
  end

  @doc """
  Puts the chunk that registers the runtime's atoms among the given folded chunks (see
  `fold_chunks/4`), unless the given runtime MFAs look up atoms: the runtime registers its atoms itself
  then. The chunk's signature holds `:runtime_atoms` in place of a struct type, and it has no MFAs (see
  `build_runtime_atoms_js/1`). Like the regex chunks, it's never folded with another.
  """
  @spec put_runtime_atoms_chunk(%{CallGraph.chunk_signature() => [mfa]}, [mfa]) ::
          %{CallGraph.chunk_signature() => [mfa]}
  def put_runtime_atoms_chunk(mfas_by_signature, runtime_mfas) do
    if looks_up_atoms?(runtime_mfas) do
      mfas_by_signature
    else
      Map.put_new(mfas_by_signature, MapSet.new([:runtime_atoms]), [])
    end
  end

  @doc """
  Removes the data model bundles in the given static dir, each with its gzip copy, except the one
  at the given path, if any, and returns whether it removed any file. One that can't be deleted
  doesn't count, since it can still be loaded, and it would count again on every compile. A data model
  bundle is found by scanning the static dir rather than through a registry, so a replaced one must
  go before the asset path registry next scans it, or the scan can pick it over its successor.
  """
  @spec remove_data_model_bundles(T.file_path(), T.file_path() | nil) :: boolean
  def remove_data_model_bundles(static_dir, kept_bundle_path \\ nil) do
    kept_paths =
      if kept_bundle_path, do: [kept_bundle_path, gzip_path(kept_bundle_path)], else: []

    # Listed rather than matched with Path.wildcard/1, which would read glob characters in the
    # static dir's own path, a project dir named like "[work]" say, as a pattern and match nothing.
    removed_paths =
      static_dir
      |> File.ls!()
      |> Enum.filter(&String.starts_with?(&1, "#{@data_model_bundle_name}-"))
      |> Enum.map(&Path.join(static_dir, &1))
      |> Enum.filter(&(&1 not in kept_paths and File.rm(&1) == :ok))

    removed_paths != []
  end

  @doc """
  Renders the clause heads of the manually ported Elixir functions, from the IR of the functions the
  ports stand in for. The clauses of a port aren't encoded, so without the heads its raise sites have
  no attempted clauses to report. The heads of the private functions that ports raise errors for are
  rendered for the same reason. The heads of the ports that ship only with an optional subsystem are
  rendered only when it's among the given ones, since without it those ports are never defined. The
  heads of `String.Unicode` are left out, because they are big and its callers never give it a wrong
  argument. With client stacktraces off the errors report no attempted clauses, so nothing is rendered.

  Takes the ported functions the build ships, every one by default. The error bundle's always ship, so
  they needn't be given. The heads are rendered for all the ports of a module that has one which ships,
  because ports raise errors for other functions of their module too, like `IO.warn/1` for `IO.warn/2`.
  """
  @spec render_manually_ported_clause_heads(PLT.t(), [map], [mfa]) :: String.t()
  def render_manually_ported_clause_heads(
        ir_plt,
        subsystems,
        ported_mfas \\ CallGraph.manually_ported_elixir_mfas()
      ) do
    if Hologram.client_stacktraces?() do
      shipped_modules =
        ported_mfas
        |> Enum.concat(CallGraph.error_manually_ported_elixir_mfas())
        |> MapSet.new(fn {module, _function, _arity} -> module end)

      manually_ported_mfas_with_clause_heads()
      |> reject_unshipped_subsystem_ports(subsystems)
      |> Enum.map(fn {module, function, _arity} -> {module, function, :public} end)
      |> Enum.concat(
        Enum.map(@clause_error_private_functions, fn {module, function} ->
          {module, function, :private}
        end)
      )
      |> Enum.filter(fn {module, _function, _visibility} -> module in shipped_modules end)
      |> Enum.uniq()
      |> Enum.sort()
      |> Enum.flat_map(fn {module, function, visibility} ->
        render_manually_ported_clause_heads(ir_plt, module, function, visibility)
      end)
      |> Enum.join("\n")
    else
      ""
    end
  end

  @doc """
  Renders what a script defines the given manually ported Elixir functions with:

    * `:entries` - a JavaScript array with an entry per function: the args of
      `Interpreter.defineManuallyPortedFunction()` (see `assets/js/interpreter.mjs`), the waiting
      version last for a function that has one (see `CallGraph.async_manually_ported_elixir_mfas/0`).
    * `:import_statements` - the imports of the files the entries read the functions from, each under
      `elixir/` in the given directory of Hologram's JavaScript sources.

  An import takes a file's whole namespace, which the entries read single exports of, so the bundler
  leaves out the functions of the file that no entry reads.
  """
  @spec render_ported_functions([mfa], T.file_path()) :: %{
          entries: String.t(),
          import_statements: String.t()
        }
  def render_ported_functions(ported_mfas, js_dir) do
    sorted_mfas = Enum.sort(ported_mfas)

    import_statements =
      sorted_mfas
      |> Enum.map(fn {module, _function, _arity} -> module end)
      |> Enum.uniq()
      |> Enum.map_join("\n", fn module ->
        path = "#{js_dir}/elixir/#{Macro.underscore(module)}.mjs"
        ~s/import * as #{ported_module_js_name(module)} from "#{path}";/
      end)

    entries =
      if sorted_mfas == [] do
        "[]"
      else
        "[\n#{Enum.map_join(sorted_mfas, "\n", &"  #{render_ported_function_entry(&1)},")}\n]"
      end

    %{entries: entries, import_statements: import_statements}
  end

  @doc """
  Renders, as a JSON object keyed by label, the client's model entry of every entity type a build
  bakes whatever the pages reach, out of the given ones - those declaring a rule or a role, the
  types their rules read through relationships, and the grant store when the model has one - and of
  every type the derived fields and inverses of those entries lead to, each the way that build
  bakes it, but for the terms among its defaults and constraints, which are serialized (see
  `Hologram.Runtime.Serializer`) where the data model bundle spells them as JavaScript.

  What a server sends a client whose bundle was built with other rules but the same model, so it
  answers permission checks the way the server does without reloading. A whole entry rather than
  its rules alone, because rules a deploy added can read a type the client's bundle never held, and
  a derived field it redefined can lead to one. A type left out of the checked ones declares no
  rule and no role, which is the server's own default deny.
  """
  @spec render_rules(list(module)) :: String.t()
  def render_rules(entity_types) do
    entity_types
    |> checked_entity_types()
    |> put_grant_type(entity_types)
    |> rules_entity_types()
    |> Enum.sort()
    |> Enum.map(fn entity_type ->
      entry =
        entity_type
        |> entity_model_members(&Serializer.serialize!/1)
        |> render_json_object()

      {Codec.encode_enum_value(entity_type), entry}
    end)
    |> render_json_object()
  end

  @doc """
  Resolves the definition of every derived field of the given entity types: natively when the
  field's function calls no query builder (see
  `Hologram.Entity.Derived.resolve/2`), and by walking its IR, from the given IR PLT, when it does
  (see `Hologram.Compiler.QueryExtractor.derived_definition/3`).

  Raises Hologram.CompileError, located at the field's declaration or where the walk stood, when a
  definition cannot be built.
  """
  @spec resolve_derived_definitions([module], PLT.t()) :: derived_definitions
  def resolve_derived_definitions(entity_types, ir_plt) do
    resolved =
      for entity_type <- Enum.sort(entity_types),
          {name, _type, _opts} <- entity_type.__derived__() do
        resolve_derived_definition(entity_type, name, ir_plt)
      end

    read_modules =
      resolved
      |> Enum.flat_map(fn {_key, _definition, field_read_modules} -> field_read_modules end)
      |> Enum.uniq()
      |> Enum.sort()

    %{
      definitions:
        Map.new(resolved, fn {key, definition, _read_modules} -> {key, definition} end),
      read_modules: read_modules
    }
  end

  @doc """
  Puts back the entries a `patch_module_info_plt!/5` call replaced or removed in the given module
  info PLT, and deletes the ones it added: the PLT is as it was before that call.
  """
  @spec restore_module_infos(PLT.t(), %{module => map | nil}) :: PLT.t()
  def restore_module_infos(module_info_plt, previous_infos) do
    Enum.each(previous_infos, fn
      {module, nil} -> PLT.delete(module_info_plt, module)
      {module, info} -> PLT.put(module_info_plt, module, info)
    end)

    module_info_plt
  end

  @doc """
  Whether the runtime bundle and the error bundle must be rebuilt because their inputs differ from the
  ones the kept runtime state was built from: the MFAs of each (the `:eager_mfas` and the `:error_mfas`
  of the given `CallGraph.runtime_analysis/1` result), the JS import modules the runtime registers (which
  every page bundle leaves out) and the application versions it carries. True when there is no kept
  state.
  """
  @spec runtime_changed?(
          map | nil,
          %{
            :eager_mfas => [mfa],
            :error_mfas => [mfa],
            optional(atom) => any
          },
          MapSet.t(module),
          keyword(String.t())
        ) :: boolean
  def runtime_changed?(kept_runtime, runtime_analysis, js_binding_modules, app_versions)

  def runtime_changed?(nil, _runtime_analysis, _js_binding_modules, _app_versions), do: true

  def runtime_changed?(kept_runtime, runtime_analysis, js_binding_modules, app_versions) do
    kept_runtime.eager_mfas != runtime_analysis.eager_mfas or
      kept_runtime.error_mfas != runtime_analysis.error_mfas or
      kept_runtime.js_binding_modules != js_binding_modules or
      kept_runtime.app_versions != app_versions
  end

  @doc """
  Refuses an entity operation the build asks about that is neither a framework operation nor a
  name some allow line carries, or returns :ok.

  Every literal ask `operation_asks/3` reads is judged against the build's whole vocabulary - the
  framework's operations, those of job types alone only when one of the given entity types is a job
  type, and every name an allow line on any of the given entity types carries - because the entity
  argument's type is not known at the ask. A role tuple's role has to be one
  some entity type declares, and every field an `{:update, field}` or `{:update, fields}` tuple
  names a field some entity type's update sets (`Hologram.Policy.update_fields/1`). A computed
  operation passes here and is judged at run time, by `Hologram.Policy.validate_operation!/2` and
  its client twin, which know the type.

  Raises Hologram.CompileError naming the ask's function and line, the operation, and what the
  build does declare - so a typo or a renamed operation fails the build at the line that asks,
  rather than answering no forever as if the rules had been consulted.

  The opts go to `operation_asks/3`: with `:modules`, only the asks in those modules are judged.

  Benchmark: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/compiler/validate_operations!_4/README.md
  """
  @spec validate_operations!(list(module), PLT.t(), PLT.t(), T.opts()) :: :ok
  def validate_operations!(entity_types, module_info_plt, ir_plt, opts \\ []) do
    # Seeded with the framework's own rather than left to the types to carry: every type's
    # operations include them, but an app with NO entity type contributes nothing at all, and the
    # framework's own asks (Hologram.WriteBatch asks :read) are judged in every project.
    vocabulary =
      entity_types
      |> Enum.flat_map(&Policy.operations/1)
      |> Enum.concat(Policy.framework_operations())
      |> Enum.uniq()
      |> Enum.sort()

    # Taken type by type, since an operation of job types alone can be a name on any other type.
    carried_names =
      entity_types
      |> Enum.flat_map(&(Policy.operations(&1) -- Policy.framework_operations(&1)))
      |> Enum.uniq()
      |> Enum.sort()

    role_names =
      entity_types
      |> Enum.flat_map(&Keyword.keys(&1.__roles__()))
      |> Enum.uniq()
      |> Enum.sort()

    field_names =
      entity_types
      |> Enum.flat_map(&Policy.update_fields/1)
      |> MapSet.new()

    declared = %{
      carried_names: carried_names,
      field_names: field_names,
      role_names: role_names,
      vocabulary: vocabulary
    }

    module_info_plt
    |> operation_asks(ir_plt, opts)
    |> Enum.each(&validate_operation_ask!(&1, declared))
  end

  @doc """
  Whether the bundle the given bundle info describes can still be served from the given static dir:
  it was written there, and the bundle, its gzip copy and its source map are all on disk. The info
  names one static dir, so reusing it for another, like the one the bundles moved to from the app's
  static dir, would put a digest into that dir's page digest PLT whose file lives elsewhere.
  """
  @spec usable_bundle?(map, T.file_path()) :: boolean
  def usable_bundle?(bundle_info, static_dir) do
    bundle_path = bundle_info.static_bundle_path
    gzip_path = gzip_path(bundle_path)

    Path.dirname(bundle_path) == static_dir and
      File.exists?(bundle_path) and
      File.exists?(gzip_path) and
      File.exists?(bundle_info.static_source_map_path)
  end

  @doc """
  Whether the bundle of the page with the given state can still be served from the given static dir,
  along with each file that the page loads the code it shares with other pages from (see
  `usable_bundle?/2`).
  """
  @spec usable_page_bundles?(map, T.file_path()) :: boolean
  def usable_page_bundles?(page_state, static_dir) do
    page_state
    |> list_page_bundle_infos()
    |> Enum.all?(&usable_bundle?(&1, static_dir))
  end

  @doc """
  Tells whether the given MFAs use the client's file system (see `CallGraph.file_system_mfas/0`),
  whose class is in a script of its own (see `put_file_system_chunk/1`).
  """
  @spec uses_file_system?([mfa]) :: boolean
  def uses_file_system?(mfas) do
    file_system_mfas = CallGraph.file_system_mfas()
    Enum.any?(mfas, &(&1 in file_system_mfas))
  end

  @doc """
  Raises a compilation error if any page module lacks a specified route or layout, has a route that is
  not a string, has an empty segment (a leading slash and one trailing slash are fine) or has a "." or
  ".." segment, percent-encoded or not, or names a status another error page names. An error page has no
  route to check. The route, the layout and the statuses come from the pages' entries in the given
  module info PLT. A page is asked only for what its entry does not hold (a route built at runtime, say).

  Benchmark: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/compiler/validate_page_modules_2/README.md
  """
  @spec validate_page_modules(list(module), PLT.t()) :: :ok
  def validate_page_modules(page_modules, module_info_plt) do
    page_modules
    |> Enum.map(fn page_module ->
      info = PLT.get!(module_info_plt, page_module)
      error_statuses = page_error_statuses(page_module, info)

      # An error page has no route.
      if !error_statuses, do: validate_page_route(page_module, info.route)

      validate_page_layout(page_module, info.layout_module)

      {page_module, error_statuses}
    end)
    |> validate_error_statuses()
  end

  @doc """
  Raises a compilation error if a template uses a component without one of its required props.

  Only usages the compiler can decide are checked. A usage carrying a `...{expr}` spread is skipped,
  since any prop could be in the spread, and so is a prop declared with `:from_context`, which is
  never written at the usage. Those cases, along with dynamic tags, are left to the renderers.

  Modules missing from the IR PLT are skipped - a module without a BEAM source has no IR to walk.

  Returns, for each given module, the modules its template uses as components, whether or not they
  are components: with its own template, all its result depends on (see
  `list_templatables_to_validate/3`). A skipped module uses none.
  """
  @spec validate_prop_usages(list(module), PLT.t()) :: %{module => MapSet.t(module)}
  def validate_prop_usages(modules, ir_plt) do
    Map.new(modules, fn module ->
      usages =
        case PLT.get(ir_plt, module) do
          {:ok, ir} -> validate_module_prop_usages(module, ir)
          :error -> []
        end

      used_modules =
        MapSet.new(usages, fn {component_module, _prop_entries, _has_spread?} ->
          component_module
        end)

      {module, used_modules}
    end)
  end

  @doc """
  Writes the given data model bundle (see `data_model_bundle/3`) with its gzip copy, unless both are
  on disk already, and returns whether it wrote them. The bundles it replaces stay: the asset path
  registry names one of them until the compile tells it to reload, so the compile task removes them
  then (see `remove_data_model_bundles/2`).

  The gzip copy goes first, and each file is written under a temporary name and renamed, so that a
  served bundle always has its gzip copy and is never half written.
  """
  @spec write_data_model_bundle!(%{js: String.t(), static_bundle_path: T.file_path()}) :: boolean
  def write_data_model_bundle!(%{js: js, static_bundle_path: bundle_path}) do
    gzip_path = gzip_path(bundle_path)
    written? = not (File.exists?(bundle_path) and File.exists?(gzip_path))

    if written? do
      FileUtils.write_atomically!(gzip_path, :zlib.gzip(js))
      FileUtils.write_atomically!(bundle_path, js)
    end

    written?
  end

  defp ask_location(%{mfa: {module, function, arity}, line: nil}) do
    "#{inspect(module)}.#{function}/#{arity}"
  end

  defp ask_location(%{line: line} = ask) do
    "#{ask_location(%{ask | line: nil})} (line #{line})"
  end

  # A call of one of the asks records the operation it names and is walked into as well - the
  # args of one call can hold another. Everything else is walked the way collect_component_usages
  # walks: lists, maps (structs included), tuples, and nothing else.
  defp collect_operation_asks(
         %IR.RemoteFunctionCall{
           module: %IR.AtomType{value: module},
           function: function,
           args: args,
           line: line
         } = call,
         mfa,
         acc
       ) do
    if {module, function, length(args)} in Reflection.operation_ask_mfas() do
      operation =
        args
        |> Enum.at(@operation_position)
        |> literal_operation()

      collect_operation_asks(args, mfa, [%{line: line, mfa: mfa, operation: operation} | acc])
    else
      collect_operation_asks(Map.from_struct(call), mfa, acc)
    end
  end

  defp collect_operation_asks(list, mfa, acc) when is_list(list) do
    Enum.reduce(list, acc, &collect_operation_asks(&1, mfa, &2))
  end

  defp collect_operation_asks(map, mfa, acc) when is_map(map) do
    map
    |> Map.to_list()
    |> Enum.reduce(acc, fn {key, value}, key_acc ->
      collect_operation_asks(value, mfa, collect_operation_asks(key, mfa, key_acc))
    end)
  end

  defp collect_operation_asks(tuple, mfa, acc) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> Enum.reduce(acc, &collect_operation_asks(&1, mfa, &2))
  end

  defp collect_operation_asks(_ir, _mfa, acc), do: acc

  # What each MFA the given pages reach writes, keyed by MFA: the atom literals it spells, the
  # modules it spells, and the query chains it writes (see Hologram.Compiler.QueryChains) - for every
  # function but Elixir's and Hologram's (see build_kept_page_reach/4), each read once however many
  # pages reach it. The IR of their modules is built into the PLT first, in one go. Module aliases
  # are kept apart from the atoms: they name modules, and no relationship or derived field. An
  # implementation's own type is left out of its modules.
  #
  # A function is read with every function it calls in its module, directly or through another: the
  # graph lacks the calls erlc inlined, so those functions can be missing from the reach.
  defp read_by_mfa(reach_by_page, module_info_plt, ir_plt) do
    lib_dirs = lib_dirs()

    mfas_by_module =
      reach_by_page
      |> Enum.flat_map(fn {_page_module, reach} ->
        reach.mfas ++ Map.get(reach, :impl_mfas, [])
      end)
      |> Enum.uniq()
      |> Enum.group_by(fn {module, _function, _arity} -> module end)
      |> Enum.filter(fn {module, _mfas} ->
        PLT.member?(module_info_plt, module) and app_module?(module, lib_dirs, module_info_plt)
      end)

    build_missing_ir!(ir_plt, Enum.map(mfas_by_module, fn {module, _mfas} -> module end))

    mfas_by_module
    |> Enum.flat_map(fn {module, module_mfas} ->
      funs = module_funs(ir_plt, module)
      own_type = implementation_type(module, module_info_plt)

      # An entity type's and an Ecto schema's generated functions name every relationship, field
      # and derived field they declare. A component's or a page's hold what the app wrote, its prop
      # and state defaults among them, so they are read like the rest of its code. A protocol's and
      # an implementation's dispatch functions are generated whole, and spell every implementing
      # type and their own option and error keys. The functions they call are still read.
      declares_model? =
        Reflection.entity?(module, module_info_plt) or
          Reflection.ecto_schema?(module, module_info_plt)

      skipped? = fn {_module, function, _arity} = mfa ->
        (declares_model? and generated?(function)) or
          CallGraph.protocol_metadata_mfa?(mfa, module_info_plt)
      end

      callees = ir_local_callees(ir_plt, module)

      read_mfas_by_mfa =
        module_mfas
        |> Enum.map(&{&1, with_callees([&1], callees)})
        |> Enum.map(fn {mfa, mfas} -> {mfa, Enum.reject(mfas, skipped?)} end)
        |> Enum.reject(fn {_mfa, read_mfas} -> read_mfas == [] end)

      reads =
        read_mfas_by_mfa
        |> Enum.flat_map(fn {_mfa, read_mfas} -> read_mfas end)
        |> Enum.uniq()
        |> Map.new(fn {_module, function, arity} = mfa ->
          {_visibility, clauses} = Map.get(funs, {function, arity}, {:public, []})

          {mfa, read_function(clauses, mfa, own_type)}
        end)

      Enum.map(read_mfas_by_mfa, fn {mfa, read_mfas} ->
        {mfa, merge_reads(Enum.map(read_mfas, &Map.fetch!(reads, &1)))}
      end)
    end)
    |> Map.new()
  end

  # The functions each function of the given module calls with a local call in its IR.
  defp ir_local_callees(ir_plt, module) do
    callers_by_callee =
      ir_plt
      |> module_function_defs(module)
      |> CallGraph.ir_local_callers()

    for {{name, arity}, callers} <- callers_by_callee,
        {caller_name, caller_arity} <- Enum.uniq(callers),
        reduce: %{} do
      acc ->
        callee = {module, name, arity}
        Map.update(acc, {module, caller_name, caller_arity}, [callee], &[callee | &1])
    end
  end

  defp merge_reads([read]), do: read

  defp merge_reads(reads) do
    Enum.reduce(reads, fn read, acc ->
      %{
        atoms: MapSet.union(acc.atoms, read.atoms),
        chains: acc.chains ++ read.chains,
        names: MapSet.union(acc.names, read.names)
      }
    end)
  end

  # Whether the IR PLT holds what CallGraph.beam_module_def/2 reads of the given module. Full IR is only
  # looked up, since reading it copies it.
  defp module_def?(ir_plt, module),
    do: PLT.member?(ir_plt, module) or CallGraph.beam_module_def(ir_plt, module) != nil

  # The function definitions of the module the IR PLT holds, or none for a module it doesn't hold.
  defp module_function_defs(ir_plt, module) do
    case PLT.get(ir_plt, module) do
      {:ok, module_def} ->
        for %IR.FunctionDefinition{} = expr <- module_def.body.expressions, do: expr

      :error ->
        []
    end
  end

  # The asks in the module's functions, sorted by function. The sort is stable, so a function's
  # clauses keep their order.
  defp module_operation_asks(module, ir_plt) do
    ir_plt
    |> module_function_defs(module)
    |> Enum.sort_by(&{&1.name, &1.arity})
    |> Enum.flat_map(fn function_def ->
      function_def.clause.body
      |> collect_operation_asks({module, function_def.name, function_def.arity}, [])
      |> Enum.reverse()
    end)
  end

  # The given functions with every function they call, directly or through another.
  defp with_callees(functions, callees),
    do: with_callees(functions, callees, MapSet.new(functions))

  defp with_callees([], _callees, visited), do: Enum.sort(visited)

  defp with_callees([function | functions], callees, visited) do
    new_functions =
      callees
      |> Map.get(function, [])
      |> Enum.reject(&MapSet.member?(visited, &1))

    with_callees(new_functions ++ functions, callees, Enum.into(new_functions, visited))
  end

  # What the given function's clauses write: see read_by_mfa/3.
  defp read_function(clauses, mfa, own_type) do
    spelled = collect_atoms(clauses, MapSet.new())

    %{
      atoms: MapSet.reject(spelled, &Reflection.alias?/1),
      chains: QueryChains.collect(clauses, mfa),
      names: MapSet.filter(spelled, &(Reflection.alias?(&1) and &1 != own_type))
    }
  end

  # The struct type the given module implements a protocol for, or nil for any other module.
  defp implementation_type(module, module_info_plt) do
    case PLT.get(module_info_plt, module) do
      {:ok, %{protocol_implementation?: true} = info} ->
        Map.get(info, :implementation_for) || module.__impl__(:for)

      _fallback ->
        nil
    end
  end

  # The modules what a page reaches through implementations names: the ones those functions spell,
  # and the roots of the queries they write in one piece.
  defp impl_named_modules(impl_reads) do
    Enum.reduce(impl_reads, MapSet.new(), fn read, acc ->
      read.chains
      |> MapSet.new(& &1.root)
      |> MapSet.union(read.names)
      |> MapSet.union(acc)
    end)
  end

  # The functions of the given module the IR PLT holds, by name and arity, or none for a module it
  # doesn't hold.
  defp module_funs(ir_plt, module) do
    case PLT.get(ir_plt, module) do
      {:ok, ir} ->
        ir
        |> IR.aggregate_module_funs()
        |> Map.new()

      :error ->
        %{}
    end
  end

  # The shapes of the queries each given module writes, the modules writing none left out. A module's
  # macros are read from the beam build_ir_plt/1 builds its IR from.
  defp query_shapes_by_module([], _ir_plt), do: %{}

  defp query_shapes_by_module(modules, ir_plt) do
    consolidated_beams = Reflection.list_consolidated_beams()

    # TODO: Remove this flag and the argument it feeds to resolve_beam_source/3
    # when resolve_beam_source/2 goes (see the removal note there).
    umbrella? = Reflection.umbrella?()

    modules
    |> TaskUtils.map_concurrently(fn module ->
      macro_chains =
        if defines_macro?(ir_plt, module) do
          beam_source = resolve_beam_source(module, consolidated_beams, umbrella?)
          macro_query_chains(module, beam_source)
        else
          []
        end

      {module, QueryChains.shapes(function_query_chains(ir_plt, module) ++ macro_chains)}
    end)
    |> Enum.reject(fn {_module, shapes} -> shapes == [] end)
    |> Map.new()
  end

  # Whether the given module defines a macro. The IR marks where one stood, without its code.
  defp defines_macro?(ir_plt, module) do
    case PLT.get(ir_plt, module) do
      {:ok, ir} ->
        Enum.any?(ir.body.expressions, fn expression ->
          is_struct(expression, IR.IgnoredExpression) and
            expression.type in [:private_macro_definition, :public_macro_definition]
        end)

      :error ->
        false
    end
  end

  # The query chains the given module's functions write, whoever calls them.
  defp function_query_chains(ir_plt, module) do
    ir_plt
    |> module_funs(module)
    |> Enum.flat_map(fn {{function, arity}, {_visibility, clauses}} ->
      QueryChains.collect(clauses, {module, function, arity})
    end)
  end

  # The query chains the bodies of the given module's macros write, read from its code, since the IR
  # leaves macros out. A module whose beam is gone since its IR was built gives none.
  defp macro_query_chains(_module, nil), do: []

  defp macro_query_chains(module, beam_source) do
    {:defmodule, _meta, [_name, [do: {:__block__, _block_meta, definitions}]]} =
      AST.for_module(module, beam_source)

    Enum.flat_map(definitions, fn
      {:defmacro, meta, args} -> macro_clause_query_chains({:def, meta, args}, module)
      {:defmacrop, meta, args} -> macro_clause_query_chains({:defp, meta, args}, module)
      _definition -> []
    end)
  end

  # The query chains of one clause of a macro, given as a function's. Only the compiler runs a macro,
  # so a clause that can't be read gives none and the build goes on. The code is normalized again, since a
  # definition's body is normalized as a block only in a function.
  defp macro_clause_query_chains(definition, module) do
    %IR.FunctionDefinition{name: name, arity: arity, clause: clause} =
      definition
      |> Normalizer.normalize()
      |> Transformer.transform(%Context{module: module})

    QueryChains.collect([clause], {module, name, arity})
  rescue
    _error -> []
  end

  # Every atom literal in the given IR - lists, maps (structs included) and tuples walked, as
  # collect_operation_asks walks them.
  defp collect_atoms(%IR.AtomType{value: value}, acc), do: MapSet.put(acc, value)

  defp collect_atoms(list, acc) when is_list(list), do: Enum.reduce(list, acc, &collect_atoms/2)

  defp collect_atoms(map, acc) when is_map(map) do
    map
    |> Map.values()
    |> collect_atoms(acc)
  end

  defp collect_atoms(tuple, acc) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> collect_atoms(acc)
  end

  defp collect_atoms(_ir, acc), do: acc

  # Walks the pages whose held types are new, and puts what each walk read on the page's reach as
  # given to fold_held_impls/5, until no page's held types change. A later walk of a page holds more
  # types, so what it read covers the earlier ones.
  defp fold_held_impl_rounds(base_reach, reach, walks, context) do
    to_walk =
      for {page_module, types} <- held_types_by_page(reach, context.module_info_plt),
          MapSet.size(types) > 0,
          not is_map_key(Map.get(walks, page_module, %{}), types) do
        {page_module, types}
      end

    if to_walk == [] do
      {reach, walks}
    else
      new_walks = walk_held_impls(to_walk, context)

      new_reach =
        Enum.reduce(new_walks, reach, fn {page_module, _types, walk}, acc ->
          Map.put(acc, page_module, put_impl_read(walk.read, base_reach[page_module]))
        end)

      all_walks =
        Enum.reduce(new_walks, walks, fn {page_module, types, walk}, acc ->
          Map.update(acc, page_module, %{types => walk}, &Map.put(&1, types, walk))
        end)

      fold_held_impl_rounds(base_reach, new_reach, all_walks, context)
    end
  end

  # The types each page can hold through rows: the ones it reaches by name, without the ones only
  # rules read and the ones no session may read, of which no row reaches a browser, and the structs
  # those rows' fields are.
  defp held_types_by_page(reach_by_page, module_info_plt) do
    %{page_types: page_types} =
      reach_by_page
      |> Map.new(fn {page_module, reach} ->
        {page_module, %{reach | checks_permissions?: false}}
      end)
      # No migration versions: only the page types are read, not the data model digest.
      |> build_sync_constants(module_info_plt, [])

    Map.new(reach_by_page, fn {page_module, _reach} ->
      types =
        page_types
        |> Map.get(page_module, [])
        |> Enum.filter(&Policy.readable_type?/1)
        |> list_row_types()

      {page_module, types}
    end)
  end

  # The walk of each given page with its held types as extra types: a kept one, or one taken now.
  defp walk_held_impls(to_walk, context) do
    {kept, missing} =
      Enum.split_with(to_walk, fn {page_module, types} ->
        context.kept_walks
        |> Map.get(page_module, %{})
        |> is_map_key(types)
      end)

    mfas_by_key =
      missing
      |> TaskUtils.map_concurrently(fn {page_module, types} = key ->
        seeds = %{context.seeds | types: MapSet.union(context.seeds.types, types)}

        mfas =
          CallGraph.list_page_impl_mfas(
            context.read_graph.(),
            page_module,
            context.analyses,
            context.module_info_plt,
            seeds,
            server_only_functions: context.call_graph.server_only_functions
          )

        {key, mfas}
      end)
      |> Map.new()

    reads = read_impl_mfas(mfas_by_key, context.call_graph, context.ir_plt)

    new_walks =
      Enum.map(mfas_by_key, fn {{page_module, types} = key, mfas} ->
        read = Map.fetch!(reads, key)

        modules =
          mfas
          |> MapSet.new(fn {module, _function, _arity} -> module end)
          |> MapSet.union(read.names)

        {page_module, types, %{modules: modules, read: read}}
      end)

    kept_walks =
      Enum.map(kept, fn {page_module, types} ->
        {page_module, types, context.kept_walks[page_module][types]}
      end)

    kept_walks ++ new_walks
  end

  # The type of each row a chain of relationships from a row of the given type passes through, its
  # end included.
  defp chain_types(entity_type, chain) do
    for length <- 1..length(chain)//1,
        do: Entity.path_target(entity_type, Enum.take(chain, length))
  end

  # The types the rows an edge names are of: a related row's, a set's rows, and for pairs both the
  # type storing them and the rows they put into the set, the type the chain leads to - and every
  # row the chain passes through, which a client follows it through.
  defp edge_entity_types(checked_type, {:set_edges, chain, entity_type, _relationship_names}) do
    [entity_type | chain_types(checked_type, chain)]
  end

  defp edge_entity_types(checked_type, {kind, chain, entity_type, _names})
       when kind in [:relationship_attributes, :relationship_grants, :set_attributes],
       do: [entity_type | chain_types(checked_type, chain)]

  defp edge_entity_types(_checked_type, _edge), do: []

  # Whether the given role reference, as {:to, reference}, or delegation, as {:via, via}, of a rule
  # is one the client can't decide, which it answers as unknown, leaving the rule to the server's
  # verdict on the operation.
  defp deciding_item?(item, {entity_type, operation}) do
    Policy.deciding_quantifier?(entity_type, operation, item)
  end

  # The needs of the given term under the read rules of a signed-in session and of an anonymous one.
  defp policied_needs(term, mapping) do
    rules =
      term.entity
      |> Policy.build()
      |> Map.get(:read, [])

    Enum.flat_map([false, true], fn anonymous? ->
      IndexPlan.needs(term, mapping, %{anonymous?: anonymous?, rules: rules})
    end)
  end

  defp resolve_derived_definition(entity_type, name, ir_plt) do
    if name in entity_type.__derived_builder_calls__() do
      {definition, read_modules} = QueryExtractor.derived_definition(entity_type, name, ir_plt)

      # The walk reads the field's own function too, from the entity type's IR.
      {{entity_type, name}, definition, [entity_type | read_modules]}
    else
      {{entity_type, name}, Derived.resolve(entity_type, name), []}
    end
  end

  # The modules that are among the given ones, or every one when none are given.
  defp scope_modules(modules, nil), do: modules

  defp scope_modules(modules, scope) do
    scope_set = MapSet.new(scope)
    Enum.filter(modules, &MapSet.member?(scope_set, &1))
  end

  # A literal atom, a literal {name, role} tuple of atoms, or a literal {:update, fields} tuple
  # whose list holds only atoms is read; anything else is computed. A list is read only under
  # :update - can? refuses one naming roles whatever it holds, so a role list is left to it.
  defp literal_operation(%IR.AtomType{value: operation}), do: operation

  defp literal_operation(%IR.TupleType{
         data: [%IR.AtomType{value: name}, %IR.AtomType{value: role_name}]
       }),
       do: {name, role_name}

  defp literal_operation(%IR.TupleType{
         data: [%IR.AtomType{value: :update}, %IR.ListType{data: field_irs}]
       }) do
    if Enum.all?(field_irs, &match?(%IR.AtomType{}, &1)) do
      {:update, Enum.map(field_irs, & &1.value)}
    else
      {:dynamic}
    end
  end

  defp literal_operation(_ir), do: {:dynamic}

  # One branch of a block renders, so an atom ref counts as often as the branch that renders it the
  # most times. The other branches' refs still name refs the page can render, so they stay for the
  # part-count check and the names, uncounted. A tie goes to the branch whose occurrences come first
  # in term order, which doesn't depend on the order the clauses were written in.
  defp alternative_ref_occurrences(branches) do
    # Names the block, so two refs can be told to be in separate blocks rather than one, and in
    # which of its branches each one is.
    block = System.unique_integer()

    occurrences =
      branches
      |> Enum.with_index()
      |> Enum.flat_map(fn {branch, index} -> Enum.map(branch, &{index, &1}) end)

    counted_branch_by_name =
      occurrences
      |> Enum.filter(fn {_index, occurrence} -> counted_atom_ref?(occurrence) end)
      |> Enum.group_by(fn {_index, occurrence} -> occurrence.name end)
      |> Map.new(fn {name, named} ->
        {index, _paths} =
          named
          |> Enum.group_by(fn {index, _occurrence} -> index end, fn {_index, occurrence} ->
            occurrence.path
          end)
          |> Enum.min_by(fn {_index, paths} -> {-length(paths), paths} end)

        {name, index}
      end)

    Enum.map(occurrences, fn {index, occurrence} ->
      counted? =
        occurrence.counted? and
          (occurrence.part_count > 0 or counted_branch_by_name[occurrence.name] == index)

      %{occurrence | blocks: [{block, index} | occurrence.blocks], counted?: counted?}
    end)
  end

  # Branches only one of which renders, in clause order. A branch that declares nothing adds nothing
  # to what the others do, so it is dropped, but a block with one branch left stays a block: two
  # blocks that may both render are told apart from refs that always render together.
  defp alternative_refs(branches) do
    case Enum.reject(branches, &(&1 == {:seq, []})) do
      [] -> {:seq, []}
      branches -> {:alt, branches}
    end
  end

  defp atom_ref_advice(name) do
    "an atom ref names one element, so give each element a ref of its own, " <>
      "like {#{inspect(name)}, item.id} for the items of a loop"
  end

  # Builds a module into the call graph from the given info, with its definition IR from the IR PLT
  # when it's an Elixir module, then puts the info into the graph's Erlang info PLT, in that
  # order since the walk never asks again for a module with an entry.
  defp build_erlang_graph_module!(call_graph, ir_plt, module, info) do
    module_def = CallGraph.beam_module_def(ir_plt, module)

    CallGraph.build_beam_module(call_graph, module, info, module_def)
    PLT.put(call_graph.erlang_info_plt, module, info)
  end

  # The JS of a chunk with no functions, by its type.
  defp build_script_chunk_js(:code_loader, opts), do: build_code_loader_js(opts[:js_dir])

  defp build_script_chunk_js(:code_table, opts), do: build_code_table_js(opts[:js_dir])

  defp build_script_chunk_js(:file_system, opts), do: build_file_system_js(opts[:js_dir])

  defp build_script_chunk_js(:regex_compiler, opts), do: build_regex_compiler_js(opts[:js_dir])

  defp build_script_chunk_js(:regex_engine, opts), do: build_regex_engine_js(opts[:js_dir])

  defp build_script_chunk_js(:regex_unicode, opts), do: build_regex_unicode_js(opts[:js_dir])

  defp build_script_chunk_js(:regex_used_unicode, opts) do
    opts
    |> Keyword.fetch!(:used_regex_properties)
    |> build_regex_used_unicode_js(opts[:js_dir])
  end

  defp build_script_chunk_js(:runtime_atoms, opts) do
    opts
    |> Keyword.fetch!(:runtime_body_atoms)
    |> build_runtime_atoms_js()
  end

  # The digest of a bundle: the content hash esbuild put behind the given name in its file name.
  defp bundle_digest(bundle_file_name, output_name) do
    bundle_file_name
    |> Path.basename(".js")
    |> String.replace_prefix("#{output_name}-", "")
  end

  # The name of a bundle's output dir in the tmp dir, one per entry.
  defp bundle_output_dir_name(bundle_name, entry_name) when is_binary(entry_name) do
    "#{bundle_name}-#{entry_name}"
  end

  defp bundle_output_dir_name(bundle_name, entry_name) do
    bundle_output_name(bundle_name, entry_name)
  end

  # The name esbuild puts in front of the hash in a bundle's file name. An entry name, a module,
  # tells apart the entries bundled under one bundle name (the pages), so it goes into the file
  # name, without its Elixir prefix like the entry file name; a bundle name with a single entry (the
  # runtime) has none.
  defp bundle_output_name(bundle_name, entry_name)
       when is_nil(entry_name) or is_binary(entry_name) do
    bundle_name
  end

  defp bundle_output_name(bundle_name, entry_name) do
    "#{bundle_name}-#{Reflection.module_name(entry_name)}"
  end

  # The entry point arguments esbuild is given for the given chunk entries: every chunk's bundle is
  # named by the bundle name and its content hash alone (see bundle/4).
  defp chunk_entry_args(entries) do
    Enum.map(entries, fn {_entry_name, entry_file_path} -> "chunk=#{entry_file_path}" end)
  end

  # The source and the options of each exported regex in the given term, at any depth. A regex literal
  # is compiled into one.
  defp collect_exported_regexes({:re_exported_pattern, _header, source, opts, _code}, acc),
    do: [{source, opts} | acc]

  defp collect_exported_regexes([head | tail], acc),
    do: collect_exported_regexes(tail, collect_exported_regexes(head, acc))

  defp collect_exported_regexes(term, acc) when is_tuple(term) do
    term
    |> Tuple.to_list()
    |> collect_exported_regexes(acc)
  end

  defp collect_exported_regexes(term, acc) when is_map(term) do
    term
    |> :maps.to_list()
    |> collect_exported_regexes(acc)
  end

  if NativeRecord.supported?() do
    defp collect_exported_regexes(term, acc) when :erlang.is_record(term) do
      {_module, _name, _exported?, pairs} = NativeRecord.to_parts(term)

      collect_exported_regexes(pairs, acc)
    end
  end

  defp collect_exported_regexes(_term, acc), do: acc

  defp collect_property_names({:unicode_property, name, _negated?}, _ucp?, acc), do: [name | acc]

  defp collect_property_names({:posix_class, name, _negated?}, true, acc),
    do: RegexUnicode.ucp_class_names(name) ++ acc

  defp collect_property_names({:shorthand, letter, _negated?}, true, acc)
       when is_map_key(@ucp_shorthand_classes, letter),
       do: RegexUnicode.ucp_class_names(@ucp_shorthand_classes[letter]) ++ acc

  defp collect_property_names({:anchor, kind}, true, acc)
       when kind in ["wordBoundary", "nonWordBoundary"],
       do: RegexUnicode.ucp_class_names("word") ++ acc

  defp collect_property_names(node, ucp?, acc) when is_tuple(node) do
    node
    |> Tuple.to_list()
    |> collect_property_names(ucp?, acc)
  end

  defp collect_property_names(nodes, ucp?, acc) when is_list(nodes),
    do: Enum.reduce(nodes, acc, &collect_property_names(&1, ucp?, &2))

  defp collect_property_names(_value, _ucp?, acc), do: acc

  # The formats of the given entity type's attributes that the client's model holds (see
  # render_constraints/2).
  defp client_formats(entity_type) do
    server_only_names = Entity.server_only_attribute_names(entity_type)

    for {name, _type, opts} <- entity_type.__attributes__(),
        name not in server_only_names,
        {:ok, format} <- [Keyword.fetch(opts, :format)],
        do: format
  end

  # The options a chunk's script is rendered with, from the options the chunk functions take.
  defp chunk_script_opts(opts) do
    [
      compiled_erlang_plt: opts[:compiled_erlang_plt],
      erlang_info_plt: Keyword.fetch!(opts, :erlang_info_plt),
      js_dir: opts[:js_dir],
      module_info_plt: opts[:module_info_plt],
      module_metadata: opts[:module_metadata],
      runtime_js_binding_modules: opts[:runtime_js_binding_modules] || MapSet.new()
    ]
  end

  # The length of the command line esbuild is started with for the given chunk entries (see
  # bundle_chunks/2), counted generously: each argument with a space and the quotes Windows can put
  # around it.
  defp chunks_command_length([{first_entry_name, _entry_file_path} | _rest] = entries, opts) do
    output_dir = chunks_output_dir(first_entry_name, opts)

    args =
      entries
      |> chunk_entry_args()
      |> esbuild_args(output_dir)

    [opts[:esbuild_bin_path] | args]
    |> Enum.map(&(String.length(&1) + 3))
    |> Enum.sum()
  end

  # The output dir of the chunks bundled in one esbuild process, named by the first one's entry name.
  defp chunks_output_dir(first_entry_name, opts) do
    Path.join(opts[:tmp_dir], "#{bundle_output_dir_name("chunk", first_entry_name)}.output")
  end

  # The files esbuild read for the bundle of an entry point, as the given inputs of its metafile
  # name them: the given files and what they import, directly or through the files they import.
  # What the metafile lists under an output is not that: it leaves out a file none of whose bytes
  # are in the output, such as one that only gave a constant esbuild wrote in place. An import
  # esbuild did not read (an external one) is no input and is passed over.
  defp collect_esbuild_input_paths([], _inputs, acc), do: acc

  defp collect_esbuild_input_paths([path | rest], inputs, acc) do
    if path in acc or not is_map_key(inputs, path) do
      collect_esbuild_input_paths(rest, inputs, acc)
    else
      imported_paths = Enum.map(inputs[path]["imports"], & &1["path"])

      collect_esbuild_input_paths(imported_paths ++ rest, inputs, [path | acc])
    end
  end

  # A component node is a 4-element tuple whose first element is the :component atom and whose
  # second is the component module, already resolved by the time the template AST becomes IR. A
  # dynamic tag carries :dynamic_tag instead and never matches, which is what leaves it out.
  # Props and children are walked as well - props hold expressions, children hold nested usages.
  defp collect_component_usages(
         %IR.TupleType{
           data: [
             %IR.AtomType{value: :component},
             %IR.AtomType{value: component_module},
             %IR.ListType{data: props},
             %IR.ListType{data: children}
           ]
         },
         acc
       ) do
    usage = {component_module, prop_entries(props), has_spread?(props)}

    collect_component_usages(children, collect_component_usages(props, [usage | acc]))
  end

  defp collect_component_usages(list, acc) when is_list(list) do
    Enum.reduce(list, acc, &collect_component_usages/2)
  end

  # Structs are maps too, so this walks every IR node's fields without naming any of them.
  defp collect_component_usages(map, acc) when is_map(map) do
    map
    |> Map.to_list()
    |> Enum.reduce(acc, fn {key, value}, key_acc ->
      collect_component_usages(value, collect_component_usages(key, key_acc))
    end)
  end

  defp collect_component_usages(tuple, acc) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> Enum.reduce(acc, &collect_component_usages/2)
  end

  defp collect_component_usages(_ir, acc), do: acc

  # A node of the template's DOM: an element or dynamic tag, whose $ref comes before the refs of its
  # children, or a component, which renders its own template's refs before its slot content.
  defp collect_template_refs(%IR.TupleType{
         data: [
           %IR.AtomType{value: node_type},
           _name,
           %IR.ListType{data: attrs},
           children
         ]
       })
       when node_type in [:element, :dynamic_tag] do
    sequence_refs([literal_ref(attrs), collect_template_refs(children)])
  end

  defp collect_template_refs(%IR.TupleType{
         data: [
           %IR.AtomType{value: :component},
           %IR.AtomType{value: module},
           %IR.ListType{},
           children
         ]
       }) do
    sequence_refs([{:component, module}, collect_template_refs(children)])
  end

  # {%if} and {%else} expand to a case, and only one of its clauses renders.
  defp collect_template_refs(%IR.Case{clauses: clauses}) do
    clauses
    |> Enum.map(&collect_template_refs(&1.body))
    |> alternative_refs()
  end

  defp collect_template_refs(%IR.Cond{clauses: clauses}) do
    clauses
    |> Enum.map(&collect_template_refs(&1.body))
    |> alternative_refs()
  end

  # A {%for} is a comprehension, whose body renders once per item.
  defp collect_template_refs(%IR.Comprehension{mapper: mapper}) do
    case collect_template_refs(mapper) do
      {:seq, []} -> {:seq, []}
      refs -> {:loop, refs}
    end
  end

  defp collect_template_refs(list) when is_list(list) do
    list
    |> Enum.map(&collect_template_refs/1)
    |> sequence_refs()
  end

  # Structs are maps too, so this walks every IR node's fields without naming any of them.
  defp collect_template_refs(map) when is_map(map) do
    map
    |> Map.values()
    |> collect_template_refs()
  end

  defp collect_template_refs(tuple) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> collect_template_refs()
  end

  defp collect_template_refs(_ir), do: {:seq, []}

  defp component_usage_error!(component_module, name, module) do
    raise Hologram.CompileError,
      message:
        "component #{Reflection.module_name(component_module)} is missing required prop " <>
          ~s/"#{name}" in #{Reflection.module_name(module)}'s template/
  end

  defp component_value_error!(component_module, {name, value, values}, module) do
    raise Hologram.CompileError,
      message:
        ~s/prop "#{name}" of component #{Reflection.module_name(component_module)} must be one of / <>
          "#{inspect(values)}, got: #{inspect(value)}, " <>
          "in #{Reflection.module_name(module)}'s template"
  end

  # A cover-compiled module (coverage runs) is loaded from instrumented code, but its beam still
  # lives on disk in the code path. Its path is returned rather than its binary, so the module is
  # read, stat-ed and digested as any other.
  defp cover_compiled_beam_path(module) do
    case :code.get_object_code(module) do
      {^module, _binary, beam_path} -> beam_path
      :error -> nil
    end
  end

  defp counted_atom_ref?(occurrence), do: occurrence.counted? and occurrence.part_count == 0

  defp create_entry_file(js, entry_name, tmp_dir) do
    entry_file_path = Path.join(tmp_dir, "#{entry_name}.entry.js")
    File.write!(entry_file_path, js)

    entry_file_path
  end

  # A dump written by an older Hologram can hold entries without the keys added since. Fetched
  # dependencies lose their build dir, dumps included, when Mix recompiles them, but a path
  # dependency or the project itself keeps it, so the entry is checked rather than trusted.
  defp current_module_info?(info) do
    Enum.all?(Reflection.beam_info_keys(), &Map.has_key?(info, &1))
  end

  defp digest_js_input(path) do
    case File.read(path) do
      {:ok, content} -> {:digest, :erlang.phash2(content)}
      {:error, _reason} -> :missing
    end
  end

  defp edited_module?(old_infos, module, digest) do
    match?(%{digest: old_digest} when old_digest != digest, old_infos[module])
  end

  # Whether a struct literal of the given module has to give the given field.
  defp enforced_key?(module, name) do
    :struct
    |> module.__info__()
    |> Enum.any?(&(&1.field == name and &1.required))
  end

  defp entity_marker?(%IR.FunctionDefinition{name: :__is_hologram_entity__, arity: 0}), do: true

  defp entity_marker?(_expression), do: false

  # The arguments esbuild is run with for the given entry points, each given as `<name>=<path>`: a
  # bundle and its source map per entry point, named `<name>-<hash>`, in the given output dir, and
  # a metafile there that lists what was read and written.
  defp esbuild_args(entry_args, output_dir) do
    entry_args ++
      [
        "--bundle",
        "--entry-names=[name]-[hash]",
        "--log-level=warning",
        "--metafile=#{Path.join(output_dir, "meta.json")}",
        "--minify",
        "--outdir=#{output_dir}",
        "--sourcemap",
        "--sources-content=true",
        "--target=es2022"
      ]
  end

  # The refs a component renders, each with the path of templates it is reached through, starting
  # with the component's own. Templates that render one another, or one that renders itself, are
  # evaluated together (see evaluate_cycle_refs/3).
  defp evaluate_component_refs(module, context, memo) do
    cond do
      Map.has_key?(memo, module) ->
        {memo[module], memo}

      not Map.has_key?(context.summaries, module) ->
        {[], memo}

      Map.has_key?(context.cycles, module) ->
        cycle_memo = evaluate_cycle_refs(context.cycles[module], context, memo)
        {cycle_memo[module], cycle_memo}

      true ->
        {occurrences, refs_memo} =
          evaluate_refs(context.summaries[module], module, context, [], memo)

        {occurrences, Map.put(refs_memo, module, occurrences)}
    end
  end

  # Once the recursion goes a level deep, each template of a cycle renders the others and itself
  # through them, so a ref that renders next to the usage that recurses repeats like a loop's. One in
  # a branch the usage isn't in, like a list's end marker, renders at one level only. A usage of a
  # template of the same cycle adds nothing on the spot: each template renders what all of them
  # declare, which takes one pass over the cycle whatever its shape.
  defp evaluate_cycle_refs(cycle, context, memo) do
    {own_refs, own_memo} =
      Enum.map_reduce(cycle.members, memo, fn member, acc_memo ->
        {occurrences, refs_memo} =
          evaluate_refs(context.summaries[member], member, context, cycle.members, acc_memo)

        {usages, refs} = Enum.split_with(occurrences, & &1.cycle_usage?)
        loop = {:recursion, member, context.cycles[member].through}

        {{member, Enum.map(refs, &put_recursion_loop(&1, usages, loop))}, refs_memo}
      end)

    Enum.reduce(own_refs, own_memo, fn {member, occurrences}, acc_memo ->
      others =
        for {other, other_occurrences} <- own_refs,
            other != member,
            occurrence <- other_occurrences do
          %{
            occurrence
            | path: Enum.drop(context.cycles[member].paths[other], -1) ++ occurrence.path
          }
        end

      Map.put(acc_memo, member, occurrences ++ others)
    end)
  end

  defp evaluate_ref_parts(parts, module, context, cycle, memo) do
    Enum.map_reduce(parts, memo, &evaluate_refs(&1, module, context, cycle, &2))
  end

  defp evaluate_refs({:ref, name, part_count}, module, _context, _cycle, memo) do
    occurrence = %{
      blocks: [],
      counted?: true,
      cycle_usage?: false,
      part_count: part_count,
      loop: nil,
      name: name,
      path: [module]
    }

    {[occurrence], memo}
  end

  # A usage of a template of the cycle being evaluated is kept as a marker, so the cycle's
  # evaluation can tell which refs render next to it.
  defp evaluate_refs({:component, component_module}, module, context, cycle, memo) do
    if component_module in cycle do
      usage = %{blocks: [], counted?: false, cycle_usage?: true, path: [module]}
      {[usage], memo}
    else
      {occurrences, component_memo} =
        evaluate_component_refs(component_module, context, memo)

      {Enum.map(occurrences, &%{&1 | path: [module | &1.path]}), component_memo}
    end
  end

  defp evaluate_refs({:seq, parts}, module, context, cycle, memo) do
    {results, parts_memo} = evaluate_ref_parts(parts, module, context, cycle, memo)
    {Enum.concat(results), parts_memo}
  end

  defp evaluate_refs({:alt, branches}, module, context, cycle, memo) do
    {results, branches_memo} = evaluate_ref_parts(branches, module, context, cycle, memo)
    {alternative_ref_occurrences(results), branches_memo}
  end

  defp evaluate_refs({:loop, body}, module, context, cycle, memo) do
    {occurrences, body_memo} = evaluate_refs(body, module, context, cycle, memo)
    {Enum.map(occurrences, &put_ref_loop(&1, {:for, module})), body_memo}
  end

  defp extract_erlang_function_js(module, erlang_js_dir, marker_key, key) do
    file_path = "#{erlang_js_dir}/#{module}.mjs"
    start_marker = "// Start #{marker_key}"
    end_marker = "// End #{marker_key}"

    # Matches: start_marker, optional // comment lines, "key": <captured body>, end_marker
    regex =
      ~r/#{Regex.escape(start_marker)}\s+(?:\/\/[^\n]*\s+)*"#{Regex.escape(key)}":\s+(.+),\s+#{Regex.escape(end_marker)}/s

    with {:ok, file_contents} <- File.read(file_path),
         [_full_capture, js] <- Regex.run(regex, file_contents) do
      js
    else
      _not_found -> nil
    end
  end

  defp fetch_optional_runtime_subsystem!(key) do
    case Keyword.fetch(@optional_runtime_subsystems, key) do
      {:ok, subsystem} ->
        subsystem

      :error ->
        raise ArgumentError, "unknown optional runtime subsystem: #{inspect(key)}"
    end
  end

  # The functions that the module of the BEAM file at the given path exports.
  defp beam_exports!(beam_path) do
    {:ok, {_module, [exports: exports]}} = :beam_lib.chunks(beam_path, [:exports])

    MapSet.new(exports)
  end

  # The value of the given key in the PLT, put there by the function when it's missing. Processes that
  # miss at the same time each run the function. Without a PLT the function always runs.
  defp fetch_or_put(nil, _key, fun), do: fun.()

  defp fetch_or_put(plt, key, fun) do
    case PLT.get(plt, key) do
      {:ok, value} ->
        value

      :error ->
        value = fun.()
        PLT.put(plt, key, value)
        value
    end
  end

  # The IR PLT answers for every module it holds, so a module the compiler knows never costs a
  # code path lookup here, however many MFAs of it the list has.
  defp filter_elixir_mfas(mfas, ir_plt) do
    Enum.filter(mfas, fn {module, _function, _arity} ->
      Reflection.elixir_module?(module, ir_plt)
    end)
  end

  # The functions among the given ones to render as a hand port or a stub: those that aren't compiled,
  # given the compiled ones. An Elixir module gets a stub only for a function it defines that the
  # bytecode compiler can't compile or that only the server can run. A manually ported one is already
  # defined in the runtime, where a stub would overwrite it, so it gets none, and neither does a
  # function of a module with no Erlang info. One the module doesn't define renders nothing, so a call
  # to it raises undef. An Erlang module can have a hand port of such a function, like a helper of
  # other ports, which is rendered.
  defp filter_not_compiled_mfas(erlang_mfas, compiled_mfas, erlang_info_plt, erlang_js_dir) do
    {elixir_mfas, other_mfas} =
      erlang_mfas
      |> Enum.reject(
        &(CallGraph.otp_vertex?(&1) or CallGraph.records_vertex?(&1) or
            MapSet.member?(compiled_mfas, &1))
      )
      |> Enum.split_with(fn {module, _function, _arity} -> Reflection.alias?(module) end)

    manually_ported_mfas = MapSet.new(CallGraph.manually_ported_elixir_mfas())

    stubbed_elixir_mfas =
      elixir_mfas
      |> Enum.reject(&MapSet.member?(manually_ported_mfas, &1))
      |> group_mfas_by_module()
      |> Enum.sort()
      |> Enum.flat_map(fn {module, module_mfas} ->
        filter_skipped_mfas(module_mfas, PLT.get(erlang_info_plt, module))
      end)

    rendered_other_mfas =
      Enum.filter(other_mfas, fn {module, function, arity} = mfa ->
        maybe_defined_by_erlang_module?(mfa, erlang_info_plt) or
          get_erlang_function_js(module, function, arity, erlang_js_dir) != nil
      end)

    rendered_other_mfas ++ stubbed_elixir_mfas
  end

  # The given MFAs of a module that the bytecode compiler can't compile or that only the server can
  # run, going by the module's Erlang info as its PLT returns it. None without one.
  defp filter_skipped_mfas(module_mfas, {:ok, %{skipped: skipped}}) do
    Enum.filter(module_mfas, fn {_module, function, arity} ->
      MapSet.member?(skipped, {function, arity})
    end)
  end

  defp filter_skipped_mfas(_module_mfas, :error), do: []

  defp fingerprint_js_input(path, started_at) do
    case File.stat(path, time: :posix) do
      {:ok, %File.Stat{mtime: mtime}} when is_integer(started_at) and mtime >= started_at ->
        :fresh

      {:ok, %File.Stat{mtime: mtime, size: size}} ->
        if "node_modules" in Path.split(path) do
          {:stat, mtime, size}
        else
          digest_js_input(path)
        end

      {:error, _reason} ->
        :missing
    end
  end

  # Merges the chunk of the given signature into its target (see fold_target/4), when it is still
  # under the bound with what was folded into it and has one.
  defp fold_small_chunk(
         signature,
         {mfas_by_signature, size_by_signature} = acc,
         held_types,
         pattern_makers
       ) do
    size = Map.fetch!(size_by_signature, signature)
    target = fold_target(signature, mfas_by_signature, held_types, pattern_makers)

    if size < @chunk_fold_bound and target do
      {mfas, remaining_mfas_by_signature} = Map.pop!(mfas_by_signature, signature)

      {
        Map.update!(remaining_mfas_by_signature, target, &Enum.sort(&1 ++ mfas)),
        size_by_signature
        |> Map.delete(signature)
        |> Map.update!(target, &(&1 + size))
      }
    else
      acc
    end
  end

  # The signature a small chunk is folded into: its strict superset with the fewest types, the
  # first by its sorted types among several, leaving out the chunk every page preloads and the chunks
  # that don't need every regex script and code script the small one needs, or that look up no atoms
  # or don't use the file system while the small one does. Nil when no signature is left.
  defp fold_target(signature, mfas_by_signature, held_types, pattern_makers) do
    small_chunk_mfas = mfas_by_signature[signature]
    looks_up_atoms? = looks_up_atoms?(small_chunk_mfas)
    code_scripts = list_code_scripts(small_chunk_mfas)
    regex_scripts = list_regex_scripts(small_chunk_mfas, pattern_makers)
    uses_file_system? = uses_file_system?(small_chunk_mfas)

    mfas_by_signature
    |> Enum.filter(fn {candidate, mfas} ->
      candidate != signature and MapSet.subset?(signature, candidate) and
        MapSet.disjoint?(candidate, held_types) and
        Enum.all?(regex_scripts, &needs_regex_script?(mfas, pattern_makers[&1])) and
        (not looks_up_atoms? or looks_up_atoms?(mfas)) and
        (not uses_file_system? or uses_file_system?(mfas)) and
        code_scripts -- list_code_scripts(mfas) == []
    end)
    |> Enum.map(fn {candidate, _mfas} -> candidate end)
    |> Enum.min_by(&{MapSet.size(&1), Enum.sort(&1)}, fn -> nil end)
  end

  defp field_struct_types(entity_type) do
    server_only_names = Entity.server_only_attribute_names(entity_type)

    entity_type.__attributes__()
    |> Enum.reject(fn {name, _type, _opts} -> name in server_only_names end)
    |> Enum.concat(entity_type.__system_attributes__())
    |> Enum.concat(entity_type.__derived__())
    |> Enum.map(fn {_name, type, _opts} -> @field_struct_types[type] end)
    |> Enum.reject(&is_nil/1)
  end

  defp get_module_info(plt, module) do
    case PLT.get(plt, module) do
      {:ok, info} -> info
      :error -> nil
    end
  end

  # Splits the given chunk entries into the groups that one esbuild process each bundles (see
  # bundle_chunks/2): as few as the bound of the command line allows (see
  # @max_chunks_command_length), in the given order. An entry too long for the bound alone is a
  # group of its own.
  defp group_chunk_entries(entries, opts) do
    Enum.chunk_while(
      entries,
      [],
      # The group being filled is kept in reverse.
      fn entry, reversed_group ->
        extended_group = Enum.reverse([entry | reversed_group])

        if reversed_group == [] or
             chunks_command_length(extended_group, opts) <= @max_chunks_command_length do
          {:cont, [entry | reversed_group]}
        else
          {:cont, Enum.reverse(reversed_group), [entry]}
        end
      end,
      fn
        [] -> {:cont, []}
        reversed_group -> {:cont, Enum.reverse(reversed_group), []}
      end
    )
  end

  defp has_spread?(props) do
    Enum.any?(
      props,
      &match?(%IR.TupleType{data: [%IR.AtomType{value: :spread}, _expr | _prop_reads]}, &1)
    )
  end

  # What is left of a pair of a __struct__/1 call that holds a hidden default, see hide_struct_pairs/3.
  defp hidden_pair(key, sentinel, module) do
    if enforced_key?(module, key.value), do: [%IR.TupleType{data: [key, sentinel]}], else: []
  end

  # What the client gets in place of the given value of the given struct field: the sentinel when the
  # value is the default it stands in for (see hidden_values/2), or the value itself.
  defp hidden_value(%IR.AtomType{value: name}, value, hidden_values) do
    with {default, sentinel} <- hidden_values[name],
         true <- normalize_literal(value) === default do
      sentinel
    else
      _other_value -> value
    end
  end

  defp hidden_value(_key, value, _hidden_values), do: value

  # What the client may not have of the given module's struct: the {default, sentinel} pair of IR of
  # each server-only attribute, by attribute name. Empty for any module but an entity type.
  defp hidden_values(module, nil), do: list_hidden_values(module)

  defp hidden_values(module, hidden_values_plt) do
    case PLT.get(hidden_values_plt, module) do
      {:ok, hidden_values} ->
        hidden_values

      :error ->
        hidden_values = list_hidden_values(module)
        PLT.put(hidden_values_plt, module, hidden_values)

        hidden_values
    end
  end

  # The given options of a literal {name, operation, options} tuple as the client may have them. An allow
  # declaration, as a policy module's __declarations__/0 lists it, loses the values its :when compares
  # attributes with. Any other options stay as they are, like an attribute's own, and so do the ones of
  # a declaration that holds a variable, a pin or a placeholder: a copied one never does, so the
  # developer wrote it.
  defp hide_allow_opts(opts, :allow, operation) do
    if policy_operation?(operation) and literal?([operation, opts]) do
      Enum.map(opts, fn
        %IR.TupleType{data: [%IR.AtomType{value: :when} = key, %IR.ListType{} = predicates]} ->
          %IR.TupleType{data: [key, hide_predicates_values(predicates)]}

        opt ->
          opt
      end)
    else
      opts
    end
  end

  defp hide_allow_opts(opts, _name, _operation), do: opts

  # The given items of a literal list, or a map literal's pairs as such items (see
  # hide_attribute_opts_map/1), as the client may have them. The options of a server-only attribute
  # get the sentinel with the given meta as their default, when they declare one, and lose the
  # validation options. Any other items stay as they are, and so do options that aren't literal, see
  # literal?/1: options copied from a declaration always are, so the developer wrote them.
  defp hide_attribute_opts(items, sentinel_meta) do
    if server_only_opts?(items) and literal?(items) do
      sentinel = IR.for_term!(%ServerOnly{__meta__: sentinel_meta})

      items
      |> Enum.reject(fn %IR.TupleType{data: [key, _value]} ->
        key.value in ServerOnlyDefaults.validation_opts()
      end)
      |> Enum.map(fn
        %IR.TupleType{data: [%IR.AtomType{value: :default} = key, _value]} ->
          %IR.TupleType{data: [key, sentinel]}

        opt ->
          opt
      end)
    else
      items
    end
  end

  # The given pairs of a map literal as the client may have them, see hide_attribute_opts/2. The pairs of
  # a struct are its fields, not options, so they stay as they are.
  defp hide_attribute_opts_map(data) do
    if List.keymember?(data, @struct_key_ir, 0) do
      data
    else
      data
      |> Enum.map(fn {key, value} -> %IR.TupleType{data: [key, value]} end)
      |> hide_attribute_opts(%{})
      |> Enum.map(fn %IR.TupleType{data: [key, value]} -> {key, value} end)
    end
  end

  # The given value a predicate compares an attribute with, as the client may have it: an attribute
  # operand and the actor hold no value, so they stay, and so do an operator and a search's options.
  # Anything else, like a bare value or a list of operator tuples, gives way to the placeholder whole.
  defp hide_compared_value(%IR.TupleType{data: [%IR.AtomType{value: name} = operator, operand]})
       when name != :attribute do
    %IR.TupleType{data: [operator, hide_operand(operand)]}
  end

  defp hide_compared_value(%IR.TupleType{
         data: [%IR.AtomType{value: name} = operator, operand, opts]
       })
       when name in [:contains, :starts_with] do
    %IR.TupleType{data: [operator, hide_operand(operand), opts]}
  end

  defp hide_compared_value(value), do: hide_operand(value)

  # Nothing tells a derived implementation from a hand-written one but the shape of the code, see
  # put_inspect_defaults/2.
  defp hide_derived_inspect_defaults(%IR.ModuleDefinition{} = module_def, hidden_values_plt) do
    if entity_type = inspect_target(module_def) do
      hidden_values = hidden_values(entity_type, hidden_values_plt)
      expressions = put_inspect_defaults(module_def.body.expressions, hidden_values)

      %{module_def | body: %{module_def.body | expressions: expressions}}
    else
      module_def
    end
  end

  defp hide_entity_struct_defaults(%IR.ModuleDefinition{} = module_def) do
    module = module_def.module.value

    sentinels = server_only_sentinels(module)

    expressions =
      Enum.map(module_def.body.expressions, fn
        %IR.FunctionDefinition{name: :__struct__, arity: arity} = fun_def when arity in [0, 1] ->
          put_struct_values(fun_def, module, sentinels)

        expression ->
          expression
      end)

    %{module_def | body: %{module_def.body | expressions: expressions}}
  end

  # The given operand of an operator as the client may have it, see hide_compared_value/1.
  defp hide_operand(%IR.TupleType{data: [%IR.AtomType{value: :actor}]} = operand), do: operand

  defp hide_operand(%IR.TupleType{data: [%IR.AtomType{value: :attribute}, _name]} = operand),
    do: operand

  defp hide_operand(_operand), do: IR.for_term!(%ServerOnly{})

  # The given items of a literal 6-tuple as the client may have them. A policy rule, as
  # __policies__/0 lists it, loses the values its predicates compare attributes with. Any other items
  # stay as they are, and so does a rule that holds a variable, a pin or a placeholder: a copied one
  # never does, so the developer wrote it.
  defp hide_policy_values([operation, to, via, predicates, name, fields] = items) do
    if policy_items?(items) and literal?(items) do
      [operation, to, via, hide_predicates_values(predicates), name, fields]
    else
      items
    end
  end

  # The given entry of a rule's predicates as the client may have it. An alternative and a quantifier
  # are told by their shape, as the stages tell them (see scoped_triples!/3 in Hologram.Query.Stage),
  # since an attribute can have the same name. An entry of no known shape is hidden whole.
  defp hide_predicate_values(%IR.TupleType{data: [%IR.AtomType{value: :logged_in}]} = entry),
    do: entry

  defp hide_predicate_values(%IR.TupleType{
         data: [%IR.AtomType{value: :or} = name, %IR.ListType{data: alternatives} = value]
       }) do
    new_value =
      if Enum.all?(alternatives, &is_struct(&1, IR.ListType)) do
        %IR.ListType{data: Enum.map(alternatives, &hide_predicates_values/1)}
      else
        hide_compared_value(value)
      end

    %IR.TupleType{data: [name, new_value]}
  end

  defp hide_predicate_values(%IR.TupleType{
         data: [
           %IR.AtomType{value: quantifier} = name,
           %IR.TupleType{data: [source, %IR.ListType{} = predicates]} = value
         ]
       })
       when quantifier in [:all, :any, :none] do
    new_value =
      if quantifier_source?(source) do
        %IR.TupleType{data: [source, hide_predicates_values(predicates)]}
      else
        hide_compared_value(value)
      end

    %IR.TupleType{data: [name, new_value]}
  end

  # A role or an operation asked of the row after the change, along a chain of relationship names.
  defp hide_predicate_values(
         %IR.TupleType{
           data: [
             %IR.TupleType{data: [%IR.AtomType{value: check}, _asked]},
             %IR.ListType{}
           ]
         } = entry
       )
       when check in [:can, :has_role],
       do: entry

  defp hide_predicate_values(%IR.TupleType{data: [name, value]}) do
    %IR.TupleType{data: [name, hide_compared_value(value)]}
  end

  defp hide_predicate_values(_entry), do: IR.for_term!(%ServerOnly{})

  defp hide_predicates_values(%IR.ListType{data: entries}) do
    %IR.ListType{data: Enum.map(entries, &hide_predicate_values/1)}
  end

  # Hides the server-only defaults in the struct literals and the attribute options of the given IR, and
  # in its patterns that spell a whole struct or all the options. Hides the values its policy rules
  # compare attributes with too, see hide_policy_values/1 and hide_allow_opts/3.
  defp hide_struct_literal_defaults(%leaf{} = ir, _plt)
       when leaf in [IR.AtomType, IR.IntegerType, IR.StringType, IR.Variable] do
    ir
  end

  defp hide_struct_literal_defaults(
         %IR.RemoteFunctionCall{
           module: %IR.AtomType{value: module},
           function: :__struct__,
           args: [%IR.ListType{data: pairs}]
         } = call,
         plt
       ) do
    new_pairs =
      pairs
      |> hide_struct_pairs(module, hidden_values(module, plt))
      |> hide_struct_literal_defaults(plt)

    %{call | args: [%IR.ListType{data: new_pairs}]}
  end

  # A whole struct becomes a call, so that code the compiler runs at build time gets the defaults from the
  # type's __struct__/1. Anything else the code or a module attribute spells holds the sentinels.
  defp hide_struct_literal_defaults(%IR.MapType{data: data} = map_type, plt) do
    {module, hidden_values} = struct_hidden_values(data, plt)
    new_data = put_hidden_values(data, hidden_values)

    if new_data != data and whole_struct?(data, module) do
      pairs =
        for {key, value} <- data, key != @struct_key_ir, do: %IR.TupleType{data: [key, value]}

      hide_struct_literal_defaults(
        %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: module},
          function: :__struct__,
          args: [%IR.ListType{data: pairs}]
        },
        plt
      )
    else
      visible_data =
        new_data
        |> hide_attribute_opts_map()
        |> hide_struct_literal_defaults(plt)

      %{map_type | data: visible_data}
    end
  end

  # The blame holds the source of the params and the guards as Elixir expanded them, the struct's
  # defaults included, so it goes when one of them holds a hidden default.
  defp hide_struct_literal_defaults(%IR.FunctionClause{} = clause, plt) do
    guards = hide_struct_literal_defaults(clause.guards, plt)
    params = hide_struct_pattern_defaults(clause.params, plt)

    blame = if guards == clause.guards and params == clause.params, do: clause.blame

    %{
      clause
      | blame: blame,
        body: hide_struct_literal_defaults(clause.body, plt),
        guards: guards,
        params: params
    }
  end

  defp hide_struct_literal_defaults(%IR.Clause{} = clause, plt) do
    %{
      clause
      | body: hide_struct_literal_defaults(clause.body, plt),
        guards: hide_struct_literal_defaults(clause.guards, plt),
        match: hide_struct_pattern_defaults(clause.match, plt)
    }
  end

  defp hide_struct_literal_defaults(%IR.TryCatchClause{} = clause, plt) do
    %{
      clause
      | body: hide_struct_literal_defaults(clause.body, plt),
        guards: hide_struct_literal_defaults(clause.guards, plt),
        kind: hide_struct_pattern_defaults(clause.kind, plt),
        value: hide_struct_pattern_defaults(clause.value, plt)
    }
  end

  defp hide_struct_literal_defaults(%IR.WithMatchClause{} = clause, plt) do
    %{
      clause
      | expression: hide_struct_literal_defaults(clause.expression, plt),
        guards: hide_struct_literal_defaults(clause.guards, plt),
        match: hide_struct_pattern_defaults(clause.match, plt)
    }
  end

  defp hide_struct_literal_defaults(%IR.MatchOperator{} = match, plt) do
    %{
      match
      | left: hide_struct_pattern_defaults(match.left, plt),
        right: hide_struct_literal_defaults(match.right, plt)
    }
  end

  defp hide_struct_literal_defaults(
         %IR.TupleType{
           data: [%IR.AtomType{value: name} = name_ir, type_ir, %IR.ListType{data: items}]
         },
         plt
       ) do
    new_items =
      items
      |> hide_allow_opts(name, type_ir)
      |> hide_attribute_opts(%{field: name})
      |> hide_struct_literal_defaults(plt)

    %IR.TupleType{
      data: [
        name_ir,
        hide_struct_literal_defaults(type_ir, plt),
        %IR.ListType{data: new_items}
      ]
    }
  end

  defp hide_struct_literal_defaults(
         %IR.TupleType{data: [_operation, _to, _via, _predicates, _name, _fields] = items},
         plt
       ) do
    new_items =
      items
      |> hide_policy_values()
      |> hide_struct_literal_defaults(plt)

    %IR.TupleType{data: new_items}
  end

  defp hide_struct_literal_defaults(%IR.ListType{data: items}, plt) do
    new_items =
      items
      |> hide_attribute_opts(%{})
      |> hide_struct_literal_defaults(plt)

    %IR.ListType{data: new_items}
  end

  defp hide_struct_literal_defaults(list, plt) when is_list(list) do
    Enum.map(list, &hide_struct_literal_defaults(&1, plt))
  end

  defp hide_struct_literal_defaults(map, plt) when is_map(map) do
    :maps.map(fn _key, value -> hide_struct_literal_defaults(value, plt) end, map)
  end

  defp hide_struct_literal_defaults(tuple, plt) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> hide_struct_literal_defaults(plt)
    |> List.to_tuple()
  end

  defp hide_struct_literal_defaults(ir, _plt), do: ir

  # A pattern can't hold a call, and the browser's structs hold the sentinels, so a pattern of a whole
  # struct gets them. One that spells some of the fields is what the developer wrote. A pattern of an
  # attribute's options is changed like the options themselves, see hide_attribute_opts/2, and so is one
  # of a policy rule, see hide_policy_values/1 and hide_allow_opts/3.
  defp hide_struct_pattern_defaults(%IR.MapType{data: data} = map_type, plt) do
    {module, hidden_values} = struct_hidden_values(data, plt)
    new_data = put_hidden_values(data, hidden_values)

    struct_data =
      if new_data != data and whole_struct?(data, module), do: new_data, else: data

    visible_data =
      struct_data
      |> hide_attribute_opts_map()
      |> hide_struct_pattern_defaults(plt)

    %{map_type | data: visible_data}
  end

  defp hide_struct_pattern_defaults(
         %IR.TupleType{
           data: [%IR.AtomType{value: name} = name_ir, type_ir, %IR.ListType{data: items}]
         },
         plt
       ) do
    new_items =
      items
      |> hide_allow_opts(name, type_ir)
      |> hide_attribute_opts(%{field: name})
      |> hide_struct_pattern_defaults(plt)

    %IR.TupleType{
      data: [
        name_ir,
        hide_struct_pattern_defaults(type_ir, plt),
        %IR.ListType{data: new_items}
      ]
    }
  end

  defp hide_struct_pattern_defaults(
         %IR.TupleType{data: [_operation, _to, _via, _predicates, _name, _fields] = items},
         plt
       ) do
    new_items =
      items
      |> hide_policy_values()
      |> hide_struct_pattern_defaults(plt)

    %IR.TupleType{data: new_items}
  end

  defp hide_struct_pattern_defaults(%IR.ListType{data: items}, plt) do
    new_items =
      items
      |> hide_attribute_opts(%{})
      |> hide_struct_pattern_defaults(plt)

    %IR.ListType{data: new_items}
  end

  defp hide_struct_pattern_defaults(list, plt) when is_list(list) do
    Enum.map(list, &hide_struct_pattern_defaults(&1, plt))
  end

  defp hide_struct_pattern_defaults(map, plt) when is_map(map) do
    :maps.map(fn _key, value -> hide_struct_pattern_defaults(value, plt) end, map)
  end

  defp hide_struct_pattern_defaults(tuple, plt) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> hide_struct_pattern_defaults(plt)
    |> List.to_tuple()
  end

  defp hide_struct_pattern_defaults(ir, _plt), do: ir

  # The given pairs of a __struct__/1 call of the given module without the hidden defaults, or with the
  # sentinel in place of one that the call has to give.
  defp hide_struct_pairs(pairs, module, hidden_values) do
    Enum.flat_map(pairs, fn
      %IR.TupleType{data: [key, value]} ->
        case hidden_value(key, value, hidden_values) do
          ^value -> [%IR.TupleType{data: [key, value]}]
          sentinel -> hidden_pair(key, sentinel, module)
        end

      pair ->
        [pair]
    end)
  end

  # The directory of Hologram's own sources: the repo's when the Mix project at hand is Hologram itself,
  # which no dependency directory holds.
  defp hologram_dir do
    if Mix.Project.config()[:app] == :hologram do
      File.cwd!()
    else
      Reflection.hologram_dep_dir()
    end
  end

  # What the given expressions' __impl__/1 returns for the given key, or nil when they define none.
  defp impl_value(expressions, key) do
    Enum.find_value(expressions, fn
      %IR.FunctionDefinition{
        name: :__impl__,
        arity: 1,
        clause: %IR.FunctionClause{
          params: [%IR.AtomType{value: ^key}],
          body: %IR.Block{expressions: [%IR.AtomType{value: value}]}
        }
      } ->
        value

      _expression ->
        nil
    end)
  end

  # The module the given module implements Inspect for, or nil when it isn't an implementation of it.
  defp inspect_target(%IR.ModuleDefinition{body: %IR.Block{expressions: expressions}}) do
    if impl_value(expressions, :protocol) == Inspect, do: impl_value(expressions, :for)
  end

  # Only props whose value is known without running anything are judged. The comparison needs no
  # type guard: nothing casts a prop to its declared type, so a text value stays the string it was
  # written as, and the renderers compare it against values: exactly the same way.
  defp invalid_prop_values(component_module, prop_entries) do
    values_by_name =
      component_module.__props__()
      |> Enum.flat_map(fn {name, _type, opts} ->
        if opts[:values], do: [{to_string(name), opts[:values]}], else: []
      end)
      |> Map.new()

    Enum.flat_map(prop_entries, fn
      {name, {:ok, value}} ->
        values = values_by_name[name]

        if values && value not in values, do: [{name, value, values}], else: []

      {_name, :unknown} ->
        []
    end)
  end

  defp included_protocol_implementations(reachable_modules, protocol, module_info_plt) do
    Enum.filter(
      reachable_modules,
      &(Reflection.protocol_implementation(&1, module_info_plt) == protocol)
    )
  end

  # Whether a clause of a protocol's dispatcher stays in the heads a bundle ships, like in the
  # compiled code: only a clause naming a dropped implementation goes (see dropped_protocol_impls/3).
  defp keep_protocol_dispatcher_function_def?(
         %IR.FunctionDefinition{name: function, arity: 1, clause: clause},
         dropped_impls
       )
       when function in [:impl_for, :struct_impl_for] do
    case clause do
      %IR.FunctionClause{body: %IR.Block{expressions: [%IR.AtomType{value: value}]}} ->
        not MapSet.member?(dropped_impls, Atom.to_string(value))

      _clause ->
        true
    end
  end

  defp keep_protocol_dispatcher_function_def?(_function_def, _dropped_impls), do: true

  # nil when the page must be rebuilt, its kept state otherwise. The struct types that the server
  # callbacks of the page's components name are among the ones it can hold, so an edit that reaches a
  # component's module can change its reflection functions. The page's modules don't tell of a
  # component whose client functions are all in the runtime.
  defp keepable_page_state(
         pages_plt,
         page_module,
         reaching_modules,
         js_fingerprints,
         pending_pages,
         static_dir
       ) do
    with false <- MapSet.member?(pending_pages, page_module),
         {:ok, page_state} <- PLT.get(pages_plt, page_module),
         true <- MapSet.disjoint?(page_state.modules, reaching_modules),
         true <- MapSet.disjoint?(page_state.component_modules, reaching_modules),
         false <- page_js_inputs_changed?(page_state, js_fingerprints),
         true <- usable_page_bundles?(page_state, static_dir) do
      page_state
    else
      _fallback -> nil
    end
  end

  # The info of each given module, for the graph to be built from: of an unlisted module, one that lists
  # no functions (see CompiledErlang.unlisted_info/3).
  defp list_beam_infos(%{erlang_js_dir: erlang_js_dir} = call_graph, modules) do
    consolidated_beams = CompiledErlang.consolidated_beams(modules)

    TaskUtils.map_concurrently(modules, fn module ->
      info =
        if unlisted_module?(call_graph, module),
          do: CompiledErlang.unlisted_info(module, erlang_js_dir, consolidated_beams),
          else: CompiledErlang.info(module, erlang_js_dir, consolidated_beams)

      {module, info}
    end)
  end

  # The files esbuild read for a bundle, given as its metafile lists them relative to the working
  # dir, with their fingerprints taken against the time esbuild started (see fingerprint_js_inputs/2).
  # The entry file (under the tmp dir) and Hologram's own sources (under the js dir) are left out: the
  # bundle inputs cover those sources for every bundle at once (see build_bundle_inputs/2).
  defp list_bundle_js_inputs(input_paths, started_at, opts) do
    cwd = File.cwd!()

    left_out_dirs =
      [opts[:tmp_dir], opts[:js_dir]]
      |> Enum.reject(&is_nil/1)
      |> Enum.map(&Path.expand/1)

    input_paths
    |> Enum.map(&Path.expand(&1, cwd))
    |> Enum.reject(fn path -> Enum.any?(left_out_dirs, &(Path.relative_to(path, &1) != path)) end)
    |> fingerprint_js_inputs(started_at)
  end

  # The modules of the given MFAs that a bundle holds compiled code of, sorted, each with the part of
  # its info that compiling needs and the functions to compile. A module has none when the bundle
  # needs only its native records, which a records vertex stands for.
  defp list_compiled_erlang_modules(mfas, erlang_info_plt) do
    mfas
    |> Enum.group_by(fn {module, _function, _arity} -> module end)
    |> Enum.sort()
    |> Enum.flat_map(fn {module, module_mfas} ->
      with {:ok, info} <- PLT.get(erlang_info_plt, module),
           functions = list_compiled_functions(module_mfas, info),
           true <- functions != [] or needs_records?(module_mfas, info) do
        [{module, Map.take(info, [:beam_path, :skipped]), functions}]
      else
        _nothing_compiled -> []
      end
    end)
  end

  # A manually ported function of an Elixir module and a function that only the server can run are
  # listed as compiled and as skipped (see CompiledErlang.info/3), and their compiled code isn't used.
  defp list_compiled_functions(module_mfas, info) do
    for {_module, name, arity} <- module_mfas,
        function = {name, arity},
        CompiledErlang.compiled?(info, function),
        not MapSet.member?(info.skipped, function),
        do: function
  end

  # See hidden_values/2. The grant type is left out for the reason hide_server_only_defaults/2 gives.
  defp list_hidden_values(RoleGrant), do: %{}

  # An entity type with an Erlang name is one too, which Reflection.entity?/1 isn't true for.
  defp list_hidden_values(module) do
    if Reflection.has_function?(module, :__is_hologram_entity__, 0) do
      sentinels = server_only_sentinels(module)

      for {name, _type, opts} <- module.__attributes__(),
          sentinel = sentinels[name],
          into: %{} do
        default_ir = IR.for_term!(opts[:default])
        {name, {normalize_literal(default_ir), sentinel}}
      end
    else
      %{}
    end
  end

  # Hologram's own modules that the module info PLT holds, with their digests, sorted: the modules of
  # the :hologram app whose source is in Hologram's lib dir, the dir the Hologram module itself was
  # compiled from. Hologram's own tests compile their fixtures into the :hologram app too, and an
  # edit of a fixture is an edit of an app module, not of Hologram.
  defp list_hologram_module_digests(module_info_plt) do
    Application.ensure_loaded(:hologram)

    lib_dir =
      :compile
      |> Hologram.module_info()
      |> Keyword.fetch!(:source)
      |> to_string()
      |> Path.dirname()

    digests =
      for module <- Application.spec(:hologram, :modules),
          {:ok, %{digest: digest, source_path: source_path}} <- [PLT.get(module_info_plt, module)],
          is_binary(source_path),
          Path.relative_to(source_path, lib_dir) != source_path do
        {module, digest}
      end

    Enum.sort(digests)
  end

  # The modules of the given infos that need their IR built: the Elixir ones the call graph is grown by.
  defp list_ir_modules(infos) do
    for {module, info} <- infos,
        Reflection.alias?(module),
        not CompiledErlang.missing?(info),
        not CompiledErlang.unlisted?(info),
        do: module
  end

  # Every regular file under the given dir, as its path relative to the dir with its mtime and size,
  # sorted.
  defp list_js_sources(js_dir) do
    js_dir
    |> Path.join("**/*")
    |> Path.wildcard()
    |> Enum.flat_map(fn path ->
      case File.stat!(path, time: :posix) do
        %File.Stat{type: :regular, mtime: mtime, size: size} ->
          [{Path.relative_to(path, js_dir), mtime, size}]

        _directory ->
          []
      end
    end)
    |> Enum.sort()
  end

  # Filtered in the table, so no info is copied out of it.
  defp list_modules_where(module_info_plt, flag) do
    module_info_plt
    |> PLT.keys(%{flag => true})
    |> Enum.sort()
  end

  # The names of the atoms that Hologram's own JavaScript in the given dir makes when it runs, without
  # the ports (see list_runtime_body_atoms/3).
  defp list_own_js_atoms(js_dir) do
    # The dir is passed apart from the pattern, so that glob characters in its own path, a project dir
    # named like "[work]" say, aren't read as a pattern. The wildcard also matches hidden files, like
    # the dangling link an editor leaves as a lock, so only the regular files are read.
    ~c"**/*.mjs"
    |> :filelib.wildcard(String.to_charlist(js_dir))
    |> Enum.map(&List.to_string/1)
    |> Enum.reject(&String.starts_with?(&1, "erlang/"))
    |> Enum.map(&Path.join(js_dir, &1))
    |> Enum.filter(&File.regular?/1)
    |> TaskUtils.map_concurrently(fn path ->
      path
      |> File.read!()
      |> BodyAtoms.list_literals()
    end)
    |> Enum.concat()
  end

  # The infos of the page's bundle and of the files it loads the code it shares with other pages from.
  defp list_page_bundle_infos(page_state) do
    [page_state.bundle_info | Map.values(page_state.shared_bundle_infos)]
  end

  # The templates that render one another, directly or through others, each with its cycle: the
  # cycle's templates, sorted, the shortest chain of templates it renders each of the others through,
  # and the templates it renders itself through. A template that renders itself is a cycle of one.
  defp list_ref_cycles(summaries) do
    graph = :digraph.new()

    try do
      Enum.each(summaries, fn {module, _refs} -> :digraph.add_vertex(graph, module) end)

      Enum.each(summaries, fn {module, refs} ->
        refs
        |> template_ref_components()
        |> Enum.filter(&Map.has_key?(summaries, &1))
        |> Enum.each(&:digraph.add_edge(graph, module, &1))
      end)

      graph
      |> :digraph_utils.cyclic_strong_components()
      |> Enum.flat_map(fn component ->
        members = Enum.sort(component)

        Enum.map(members, fn member ->
          paths =
            for other <- members, other != member, into: %{} do
              {other, :digraph.get_short_path(graph, member, other)}
            end

          through =
            graph
            |> :digraph.get_short_cycle(member)
            |> Enum.drop(1)
            |> Enum.drop(-1)

          {member, %{members: members, paths: paths, through: through}}
        end)
      end)
      |> Map.new()
    after
      :digraph.delete(graph)
    end
  end

  # The modules of the given kind among the results of patch_module_info_plt_entry!/5, sorted.
  defp list_results(results, kind) do
    results
    |> Enum.flat_map(fn
      {^kind, module, _old_info} -> [module]
      _other -> []
    end)
    |> Enum.sort()
  end

  # The Elixir modules whose code a bundle with the given MFAs ships. The given compiled modules are
  # added because one of them can be neither in the IR PLT nor on the code path. The Erlang modules
  # are left out, since none of them is a protocol implementation, and asking whether one is reads
  # its BEAM file.
  defp list_shipped_elixir_modules(mfas, compiled_modules, ir_plt) do
    compiled_elixir_modules =
      for {module, _source, _functions} <- compiled_modules,
          Reflection.alias?(module),
          into: MapSet.new(),
          do: module

    mfas
    |> filter_elixir_mfas(ir_plt)
    |> MapSet.new(fn {module, _function, _arity} -> module end)
    |> MapSet.union(compiled_elixir_modules)
  end

  # The modules that are sticky on the server besides the preloaded ones: those in the folders of kernel,
  # stdlib and compiler, which the code server makes sticky when it starts.
  defp list_sticky_modules do
    Enum.flat_map([:compiler, :kernel, :stdlib], fn app ->
      Application.load(app)
      Application.spec(app, :modules)
    end)
  end

  # The scripts that every type and exception callback of the given signatures needs, sorted: the ones
  # that the given function returns for the MFAs of each chunk whose signature holds it. One that needs
  # none has no entry.
  defp list_scripts_by_type(mfas_by_signature, list_scripts) do
    type_scripts =
      for {signature, mfas} <- mfas_by_signature,
          script <- list_scripts.(mfas),
          type <- signature,
          uniq: true do
        {type, script}
      end

    type_scripts
    |> Enum.sort()
    |> Enum.group_by(fn {type, _script} -> type end, fn {_type, script} -> script end)
  end

  # Every type and exception callback of the signatures whose chunk's MFAs the given function returns
  # true for, sorted.
  defp list_types_with_chunks(mfas_by_signature, matches?) do
    types =
      for {signature, mfas} <- mfas_by_signature,
          matches?.(mfas),
          type <- signature,
          uniq: true,
          do: type

    Enum.sort(types)
  end

  # The hash a data model bundle is named by: 8 characters of the base32 alphabet, like the hash
  # esbuild names the other bundles by, which is what the asset path registry reads a bundle's hash
  # as.
  defp data_model_bundle_digest(js) do
    :sha256
    |> :crypto.hash(js)
    |> Base.encode32()
    |> binary_part(0, 8)
  end

  defp manually_ported_mfas_with_clause_heads do
    Enum.reject(CallGraph.manually_ported_elixir_mfas(), fn {module, _function, _arity} ->
      module in @modules_without_clause_heads
    end)
  end

  # Whether the Erlang module of the given function, which isn't compiled, defines it. Also true when
  # that isn't known: for a module with no entry in the PLT.
  defp maybe_defined_by_erlang_module?({module, function, arity}, erlang_info_plt) do
    case PLT.get(erlang_info_plt, module) do
      {:ok, %{skipped: skipped}} -> MapSet.member?(skipped, {function, arity})
      :error -> true
    end
  end

  defp maybe_ensure_bundle_within_size_limit!("chunk", _entry_name, _bundle_path), do: :ok

  defp maybe_ensure_bundle_within_size_limit!(_bundle_name, entry_name, bundle_path) do
    if Application.get_env(:hologram, :max_bundle_size) do
      ensure_bundle_size_within_limit!(entry_name, File.stat!(bundle_path).size)
    end
  end

  # Raises when the given size of the named bundle is over the :max_bundle_size config value, which
  # must be set.
  defp ensure_bundle_size_within_limit!(entry_name, bundle_size) do
    max_bundle_size = Application.fetch_env!(:hologram, :max_bundle_size)

    if bundle_size > max_bundle_size do
      raise RuntimeError,
        message: """
        Generated JavaScript bundle '#{entry_name}' is #{bundle_size} bytes, which exceeds the configured maximum of #{max_bundle_size} bytes.

        This limit acts as an early warning system to surface abnormally large bundles before they reach your app (e.g., accidentally pulling in too many modules or dependencies).

        You can change this limit by setting the [:hologram, :max_bundle_size] config value (in bytes). For example:

            config :hologram, max_bundle_size: 2 * 1024 * 1024\
        """
    end
  end

  # The modules a page reaches: those of its MFAs, and the struct types it names, each once.
  defp list_reached_modules(%{mfas: mfas, types: types}) do
    mfas
    |> Enum.map(fn {module, _function, _arity} -> module end)
    |> Enum.concat(types)
    |> Enum.uniq()
  end

  # Whether the given IR holds only what a copied value can: no variable, pin, placeholder, anonymous
  # function, comprehension, with, try or __STACKTRACE__. Any call counts as a literal: a copied date or
  # regex can be one, and a kind of call missed here would give the client a default. So does a named
  # function capture, whose IR holds variables that no code spells.
  #
  # The Erlang compiler makes funs of anonymous functions, comprehensions and some with and try
  # expressions, and numbers them within a function. Dropping an option that holds one would rename the
  # other funs of the function on bytecode, where they are matched with the server's by name.
  defp literal?(%IR.AnonymousFunctionType{captured_function: name}), do: name != nil

  defp literal?(%struct{})
       when struct in [
              IR.Comprehension,
              IR.MatchPlaceholder,
              IR.PinOperator,
              IR.Stacktrace,
              IR.Try,
              IR.Variable,
              IR.With
            ] do
    false
  end

  defp literal?(list) when is_list(list), do: Enum.all?(list, &literal?/1)

  defp literal?(map) when is_map(map) do
    map
    |> Map.values()
    |> literal?()
  end

  defp literal?(tuple) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> literal?()
  end

  defp literal?(_ir), do: true

  # The ref an element's $ref attribute names, when its name is a literal: an atom on its own, or
  # first in a tuple, with or without the braces that wrap the whole tuple (see expression_value/1
  # in Hologram.Template.Renderer). An identifier's atoms can't be nil, true or false.
  defp literal_ref(attrs) do
    Enum.find_value(attrs, fn
      %IR.TupleType{
        data: [
          %IR.StringType{value: "$ref"},
          %IR.ListType{
            data: [
              %IR.TupleType{data: [%IR.AtomType{value: :expression}, %IR.TupleType{data: parts}]}
            ]
          }
        ]
      } ->
        ref_from_parts(parts)

      _attr ->
        nil
    end)
  end

  # Any literal is resolved, composites included, as long as every part of it is one too - a single
  # expression anywhere inside makes the whole value unknowable until it runs. Pids, ports and
  # references can't be written in a template at all (they only come from calls, which aren't
  # literals), so the node types for them are not reachable here.
  defp literal_value(%IR.AtomType{value: value}), do: {:ok, value}
  defp literal_value(%IR.FloatType{value: value}), do: {:ok, value}
  defp literal_value(%IR.IntegerType{value: value}), do: {:ok, value}
  defp literal_value(%IR.StringType{value: value}), do: {:ok, value}

  defp literal_value(%IR.ListType{data: data}), do: literal_values(data)

  defp literal_value(%IR.TupleType{data: data}) do
    case literal_values(data) do
      {:ok, items} -> {:ok, List.to_tuple(items)}
      :unknown -> :unknown
    end
  end

  defp literal_value(%IR.MapType{data: data}) do
    {key_irs, value_irs} = Enum.unzip(data)

    with {:ok, keys} <- literal_values(key_irs),
         {:ok, values} <- literal_values(value_irs) do
      map =
        keys
        |> Enum.zip(values)
        |> Map.new()

      {:ok, map}
    end
  end

  defp literal_value(_ir), do: :unknown

  # One unresolvable part makes the whole composite unresolvable - a list holding an expression has
  # no value until that expression runs.
  defp literal_values(irs) do
    result =
      Enum.reduce_while(irs, {:ok, []}, fn ir, {:ok, acc} ->
        case literal_value(ir) do
          {:ok, value} -> {:cont, {:ok, [value | acc]}}
          :unknown -> {:halt, :unknown}
        end
      end)

    case result do
      {:ok, reversed_values} -> {:ok, Enum.reverse(reversed_values)}
      :unknown -> :unknown
    end
  end

  # The source and the options of each regex literal in the BEAM code of the given module, and in its
  # persisted attributes when one of the given pattern makers returns them.
  defp list_module_regexes(module, pattern_makers) do
    if beam_source = Reflection.beam_source(module) do
      literals = BytecodeFile.literals_with(beam_source, "re_exported_pattern")

      returns_attributes? = Enum.any?([0, 1], &({module, :module_info, &1} in pattern_makers))

      attributes = if returns_attributes?, do: read_attributes(beam_source), else: []

      collect_exported_regexes([literals, attributes], [])
    else
      []
    end
  end

  defp merge_digests(digests_1, digests_2) do
    digests_1
    |> Enum.concat(digests_2)
    |> Enum.uniq()
    |> Enum.sort()
  end

  # A prop sourced from context is never written at the usage, so its absence there says nothing -
  # only the renderers can tell whether the context supplied it.
  defp missing_required_props(component_module, prop_names) do
    component_module.__props__()
    |> Enum.filter(fn {name, _type, opts} ->
      opts[:required] && !opts[:from_context] && to_string(name) not in prop_names
    end)
    |> Enum.map(fn {name, _type, _opts} -> name end)
  end

  # The client digest (see Hologram.Migration.History.client_digest/2) of the data model the given
  # entity type and global role modules declare with the given migration versions, the one the
  # running build answers a client's greeting by - or nil for a project that declares no entity type
  # and so has no data model.
  defp data_model_digest([], _role_modules, _migration_versions), do: nil

  defp data_model_digest(entity_types, role_modules, migration_versions) do
    entity_types
    |> Model.from_modules(role_modules)
    |> Model.digest()
    |> History.client_digest(migration_versions)
  end

  # The application Reflection.list_module_applications/0 names for the module: the first loaded
  # application, in the same order, whose modules list it.
  defp module_application(module) do
    Enum.find_value(Application.loaded_applications(), fn {app, _description, _version} ->
      if module in List.wrap(Application.spec(app, :modules)), do: app
    end)
  end

  # Moves the bundle with the given file name and its source map from the output dir esbuild wrote
  # them to into the static dir, and returns the paths of both there. The bundle's gzip copy is
  # written in the output dir and moved first, so that a served copy is never half written and a
  # served bundle always has one.
  defp move_bundle_to_static_dir(output_dir, bundle_file_name, opts) do
    output_bundle_path = Path.join(output_dir, bundle_file_name)
    output_gzip_path = gzip_path(output_bundle_path)
    static_bundle_path = Path.join(opts[:static_dir], bundle_file_name)
    static_source_map_path = static_bundle_path <> ".map"

    gzipped_bundle =
      output_bundle_path
      |> File.read!()
      |> :zlib.gzip()

    File.write!(output_gzip_path, gzipped_bundle)

    File.rename!(output_gzip_path, gzip_path(static_bundle_path))
    File.rename!(output_bundle_path, static_bundle_path)
    File.rename!(output_bundle_path <> ".map", static_source_map_path)

    {static_bundle_path, static_source_map_path}
  end

  # The file holding the token of the module info dump at the given path (see
  # dump_module_info_plt/2).
  defp module_info_dump_token_path(dump_path), do: dump_path <> ".token"

  defp needs_regex_script?(mfas, makers), do: Enum.any?(mfas, &MapSet.member?(makers, &1))

  defp needs_records?(module_mfas, info) do
    info.records? and Enum.any?(module_mfas, &CallGraph.records_vertex?/1)
  end

  # The given literal's IR in the one form that the same term always gets, for a comparison. The order a
  # literal of a map or a struct (like a date) lists its pairs in differs between the beam and the IR of
  # the same term, so the pairs of each map in it are sorted. A struct that code writes itself, a sigil
  # like ~D included, is a call of the type's __struct__/1, so it becomes the map that the call builds.
  defp normalize_literal(%IR.MapType{data: data}) do
    sorted_data =
      data
      |> Enum.map(fn {key, value} -> {normalize_literal(key), normalize_literal(value)} end)
      |> Enum.sort()

    %IR.MapType{data: sorted_data}
  end

  defp normalize_literal(
         %IR.RemoteFunctionCall{
           module: %IR.AtomType{} = module,
           function: :__struct__,
           args: [%IR.ListType{data: pairs}]
         } = call
       ) do
    if Enum.all?(pairs, &match?(%IR.TupleType{data: [_key, _value]}, &1)) do
      fields = Enum.map(pairs, fn %IR.TupleType{data: [key, value]} -> {key, value} end)

      normalize_literal(%IR.MapType{data: [{@struct_key_ir, module} | fields]})
    else
      call
    end
  end

  # IR.for_term!/1 builds an improper list as nested cons operators.
  defp normalize_literal(%IR.ConsOperator{head: head, tail: tail} = ir) do
    %{ir | head: normalize_literal(head), tail: normalize_literal(tail)}
  end

  defp normalize_literal(%{data: data} = ir) when is_list(data) do
    %{ir | data: Enum.map(data, &normalize_literal/1)}
  end

  defp normalize_literal(ir), do: ir

  # The statuses of an error page, nil for a page with a route. A page whose entry holds neither has
  # a route built at runtime, or its beam has no literals to read, so the page is asked.
  defp page_error_statuses(page_module, %{error_statuses: nil, route: nil}) do
    if Reflection.error_page?(page_module), do: page_module.__error_statuses__()
  end

  defp page_error_statuses(_page_module, %{error_statuses: error_statuses}), do: error_statuses

  # Whether a file that esbuild read for the page's bundle or for the code it shares changed.
  defp page_js_inputs_changed?(page_state, js_fingerprints) do
    page_state
    |> list_page_bundle_infos()
    |> Enum.any?(&js_inputs_changed?(&1.js_inputs, js_fingerprints))
  end

  defp parts_text(0), do: "no parts"

  defp parts_text(1), do: "1 part"

  defp parts_text(part_count), do: "#{part_count} parts"

  # The kept pages whose bundle has an atom list it shouldn't have or lacks one, and the rest with
  # their states.
  defp partition_atom_list_changed_pages(kept_pages, list_atoms?) do
    {changed_pages, unchanged_pages} =
      Enum.split_with(kept_pages, fn {_page_module, page_state} ->
        page_state.lists_atoms? != (list_atoms? or page_state.looks_up_atoms?)
      end)

    changed_page_modules =
      Enum.map(changed_pages, fn {page_module, _page_state} -> page_module end)

    {changed_page_modules, unchanged_pages}
  end

  # The kept pages whose waiting code reaches other copies in the given waiting graph than their
  # state recorded, and the rest with their states. A page with no waiting code holds no copy, so it
  # isn't walked. Without a waiting graph every page stays kept.
  defp partition_copy_changed_pages(kept_pages, _mfa_sets, nil), do: {[], kept_pages}

  defp partition_copy_changed_pages(kept_pages, mfa_sets, waiting_graph) do
    {changed_pages, unchanged_pages} =
      Enum.split_with(kept_pages, fn {_page_module, page_state} ->
        page_state.waiting_mfas != [] and
          page_state.reached_copies !=
            list_reached_copy_mfas(
              page_state.waiting_mfas,
              page_state.modules,
              mfa_sets,
              waiting_graph
            )
      end)

    changed_page_modules =
      Enum.map(changed_pages, fn {page_module, _page_state} -> page_module end)

    {changed_page_modules, unchanged_pages}
  end

  # A compiled module is read. Any other beam is checked against its entry's mtime and size first:
  # another OS process can rewrite it, as a new implementation rewrites a consolidated protocol's,
  # with no compile this VM's tracer sees.
  defp patch_module_info_plt_entry!(plt, module, beam_path, dumped_at, compiled_modules) do
    old_info = get_module_info(plt, module)

    new_info =
      if MapSet.member?(compiled_modules, module) do
        Reflection.beam_info(beam_path)
      else
        reusable_module_info(module, beam_path, plt, dumped_at) || Reflection.beam_info(beam_path)
      end

    put_compared_module_info(plt, module, old_info, new_info)
  end

  # A module that left the listing without its beam being deleted, as the full scan would see it. A
  # path the VM still names for a module whose file is gone has nothing to read, so the module loses
  # its entry, as a deleted one, and so does a module compiled in memory with no file in the code
  # path.
  defp patch_vanished_module_info!(plt, module, dumped_at, umbrella?) do
    beam_source = resolve_beam_source(module, umbrella?)
    old_info = get_module_info(plt, module)

    new_info =
      if beam_source && (is_binary(beam_source) or File.regular?(beam_source)) do
        reusable_module_info(module, beam_source, plt, dumped_at) ||
          Reflection.beam_info(beam_source)
      end

    put_compared_module_info(plt, module, old_info, new_info)
  end

  # The digest of the rules of the given entity types, or nil for a project that declares no entity
  # type, the way its data model digest is.
  defp policy_digest([]), do: nil

  defp policy_digest(entity_types), do: Policy.digest(entity_types)

  defp policy_fields?(%IR.AtomType{value: nil}), do: true

  defp policy_fields?(%IR.TupleType{data: [%IR.AtomType{value: option}, %IR.ListType{}]})
       when option in [:except, :only],
       do: true

  defp policy_fields?(_fields), do: false

  # Whether the given items of a literal 6-tuple have the shape of a policy rule, as __policies__/0 lists
  # it.
  defp policy_items?([
         operation,
         _to,
         _via,
         %IR.ListType{},
         %IR.AtomType{},
         fields
       ]) do
    policy_operation?(operation) and policy_fields?(fields)
  end

  defp policy_items?(_items), do: false

  # Whether the given IR is an operation an allow line can grant, bare or with the roles it is about.
  defp policy_operation?(%IR.AtomType{value: name}) do
    name in Policy.framework_operations() or name in Policy.job_operations()
  end

  defp policy_operation?(%IR.TupleType{data: [%IR.AtomType{} = name, _roles]}),
    do: policy_operation?(name)

  defp policy_operation?(_operation), do: false

  # The name a script imports the file of a module's ported functions under.
  defp ported_module_js_name(module) do
    short_name =
      module
      |> Reflection.module_name()
      |> String.replace(".", "")

    "PortedElixir" <> short_name
  end

  # The grant store, when the given entity types of a data model hold it - which they do exactly
  # when it designates a user entity type.
  defp put_grant_type(entity_types, all_entity_types) do
    if RoleGrant in all_entity_types do
      MapSet.put(entity_types, RoleGrant)
    else
      entity_types
    end
  end

  # $-prefixed entries are the framework's own ($key, event bindings), never something the author
  # declared with prop/3, so they are not props as far as a usage is concerned.
  defp prop_entries(props) do
    props
    |> Enum.flat_map(fn
      %IR.TupleType{
        data: [%IR.StringType{value: name}, %IR.ListType{data: value_dom} | _prop_reads]
      } ->
        [{name, static_prop_value(value_dom)}]

      _entry ->
        []
    end)
    |> Enum.reject(fn {name, _value} -> String.starts_with?(name, "$") end)
  end

  # The given map literal pairs with the sentinels in place of the hidden defaults.
  defp put_hidden_values(data, hidden_values) do
    Enum.map(data, fn {key, value} -> {key, hidden_value(key, value, hidden_values)} end)
  end

  # Puts the sentinels in the defaults found in the given IR of an Inspect implementation. A derived
  # implementation looks a default up with `case %{name: default} do %{^field => default} -> ...`, so
  # only a literal map that a case matches with a pinned key is changed, where it holds the default a
  # sentinel stands in for (see hidden_values/2).
  defp put_inspect_defaults(
         %IR.Case{
           condition: %IR.MapType{data: data},
           clauses: [
             %IR.Clause{match: %IR.MapType{data: [{%IR.PinOperator{}, _value}]}} | _clauses
           ]
         } = ir_case,
         hidden_values
       ) do
    new_data = put_hidden_values(data, hidden_values)

    %{ir_case | condition: %IR.MapType{data: new_data}}
  end

  defp put_inspect_defaults(list, hidden_values) when is_list(list) do
    Enum.map(list, &put_inspect_defaults(&1, hidden_values))
  end

  defp put_inspect_defaults(map, hidden_values) when is_map(map) do
    :maps.map(fn _key, value -> put_inspect_defaults(value, hidden_values) end, map)
  end

  defp put_inspect_defaults(tuple, hidden_values) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> put_inspect_defaults(hidden_values)
    |> List.to_tuple()
  end

  defp put_inspect_defaults(ir, _hidden_values), do: ir

  defp put_recursion_loop(ref, usages, loop) do
    if Enum.any?(usages, &render_together?(&1, ref)), do: put_ref_loop(ref, loop), else: ref
  end

  # The innermost loop around a ref is the one it repeats with, so an outer one leaves it alone.
  defp put_ref_loop(%{loop: nil} = occurrence, loop), do: %{occurrence | loop: loop}

  defp put_ref_loop(occurrence, _loop), do: occurrence

  # Puts the given values, as IR by field name, in every literal of the given module's struct found
  # in the given IR. Where the literal sits in a generated function depends on the Elixir version, so
  # lists, maps (structs included) and tuples are walked, but not the values of a literal found.
  defp put_struct_values(%IR.MapType{data: data} = map_type, module, values) do
    struct_pair = {%IR.AtomType{value: :__struct__}, %IR.AtomType{value: module}}

    new_data =
      if struct_pair in data do
        Enum.map(data, fn {key, value} -> {key, struct_value(key, value, values)} end)
      else
        put_struct_values(data, module, values)
      end

    %{map_type | data: new_data}
  end

  defp put_struct_values(list, module, values) when is_list(list) do
    Enum.map(list, &put_struct_values(&1, module, values))
  end

  defp put_struct_values(map, module, values) when is_map(map) do
    :maps.map(fn _key, value -> put_struct_values(value, module, values) end, map)
  end

  defp put_struct_values(tuple, module, values) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> put_struct_values(module, values)
    |> List.to_tuple()
  end

  defp put_struct_values(ir, _module, _values), do: ir

  # Whether the given IR is a quantifier's source: a list of relationships, or one read on a row above.
  defp quantifier_source?(%IR.ListType{}), do: true

  defp quantifier_source?(%IR.TupleType{data: [%IR.AtomType{value: :outer}, _levels, _hops]}),
    do: true

  defp quantifier_source?(_source), do: false

  defp ref_loop_text({:for, module}),
    do: "for each item of a {%for} in the template of #{inspect(module)}"

  defp ref_loop_text({:recursion, module, []}),
    do: "for each level of #{inspect(module)}, which renders itself"

  defp ref_loop_text({:recursion, module, through}) do
    "for each level of #{inspect(module)}, which renders itself through " <>
      Enum.map_join(through, " > ", &inspect/1)
  end

  # Where a ref renders from, as a message names it: the template that declares it, and the
  # templates it is rendered through from the root.
  defp ref_place(%{path: [module]}), do: "in the template of #{inspect(module)}"

  defp ref_place(%{path: path}) do
    {through, [module]} = Enum.split(path, -1)

    "in the template of #{inspect(module)} (rendered from #{Enum.map_join(through, " > ", &inspect/1)})"
  end

  # The names of the Unicode properties the given regex uses, the ones ucp reads its shorthands, POSIX
  # classes and word boundaries by included. It ignores the option letters that keep those ASCII, like
  # (?aW), so it can give names the regex doesn't need. None when the parser doesn't handle the regex.
  defp regex_property_names({source, opts}) do
    case HologramRegex.parse(source, opts) do
      {:ok, ast} -> collect_property_names(ast, :ucp in opts or ucp_start_option?(ast), [])
      :error -> []
    end
  end

  # Leaves out the functions of the modules that ship only with an optional runtime subsystem which isn't
  # among the given ones.
  defp reject_unshipped_subsystem_ports(mfas, shipped_subsystems) do
    shipped_modules = Enum.flat_map(shipped_subsystems, & &1.ported_modules)

    optional_modules =
      Enum.flat_map(@optional_runtime_subsystems, fn {_key, subsystem} ->
        subsystem.ported_modules
      end)

    unshipped_modules = optional_modules -- shipped_modules

    Enum.reject(mfas, fn {module, _function, _arity} -> module in unshipped_modules end)
  end

  # The call that puts the literal refs a page renders in the runtime's element ref registry, with
  # the names written as JSON, since a ref's name can be any atom. A page without refs puts none.
  defp render_page_ref_names(nil), do: ""

  defp render_page_ref_names({_page_module, []}), do: ""

  defp render_page_ref_names({page_module, names}) do
    names_json =
      names
      |> Enum.map(fn {name, part_count} -> [Atom.to_string(name), part_count] end)
      |> Jason.encode!()

    render_block(
      "ElementRefRegistry.putPageRefNames(#{Jason.encode!(Atom.to_string(page_module))}, #{names_json});"
    )
  end

  defp render_ported_function_entry({module, function, arity} = mfa) do
    visibility =
      if mfa in CallGraph.private_manually_ported_elixir_mfas(), do: "private", else: "public"

    js_name = ported_module_js_name(module)
    key = "#{function}/#{arity}"

    async_args =
      if mfa in CallGraph.async_manually_ported_elixir_mfas(),
        do: [~s/#{js_name}["#{function}@async\/#{arity}"]/],
        else: []

    args = [
      ~s/"#{Reflection.module_name(module)}"/,
      ~s/"#{key}"/,
      ~s/"#{visibility}"/,
      ~s/#{js_name}["#{key}"]/ | async_args
    ]

    "[#{Enum.join(args, ", ")}]"
  end

  # Two occurrences render together unless a block they are both in renders each in another branch.
  defp render_together?(first, second) do
    first_branches = Map.new(first.blocks)

    Enum.all?(second.blocks, fn {block, branch} ->
      Map.get(first_branches, block, branch) == branch
    end)
  end

  defp root_label(module, layouts) do
    case layouts do
      %{^module => layout_module} ->
        "the page #{inspect(module)} with its layout #{inspect(layout_module)}"

      %{} ->
        "a render of #{inspect(module)}"
    end
  end

  # A page renders inside its layout, as the layout's slot content, so the layout's refs come first.
  defp root_template_refs(module, layouts, context, memo) do
    {layout_refs, layout_memo} =
      case layouts do
        %{^module => layout_module} -> evaluate_component_refs(layout_module, context, memo)
        %{} -> {[], memo}
      end

    {module_refs, module_memo} = evaluate_component_refs(module, context, layout_memo)

    {layout_refs ++ module_refs, module_memo}
  end

  # Two refs each inside a block of its own, past the blocks they share, can both render only when
  # separate blocks both take a branch that renders them. Blocks are listed outermost first, since
  # each one is added on the way out of it, so the blocks they share come first.
  defp separate_blocks?(first, second) do
    first_blocks = Enum.map(first.blocks, &elem(&1, 0))
    second_blocks = Enum.map(second.blocks, &elem(&1, 0))
    shared_count = shared_prefix_length(first_blocks, second_blocks)

    length(first_blocks) > shared_count and length(second_blocks) > shared_count
  end

  # Refs in the order they render, with nested sequences spliced in and the parts that declare
  # nothing left out.
  defp sequence_refs(parts) do
    spliced_parts =
      Enum.flat_map(parts, fn
        nil -> []
        {:seq, nested} -> nested
        refs -> [refs]
      end)

    case spliced_parts do
      [refs] -> refs
      spliced_parts -> {:seq, spliced_parts}
    end
  end

  # Whether the given items, of a literal list or made of a map literal's pairs, are options that hold
  # server_only: true. When a list repeats the option, the first one counts, as in an entity type.
  defp server_only_opts?(items) do
    Enum.all?(items, &match?(%IR.TupleType{data: [%IR.AtomType{}, _value]}, &1)) and
      items
      |> Enum.find(&match?(%IR.TupleType{data: [%IR.AtomType{value: :server_only}, _value]}, &1))
      |> then(&match?(%IR.TupleType{data: [_key, %IR.AtomType{value: true}]}, &1))
  end

  # The placeholder each server-only attribute of the given entity type holds in the browser, as IR by
  # attribute name.
  defp server_only_sentinels(entity_type) do
    entity_type
    |> Entity.server_only_attribute_names()
    |> Map.new(&{&1, IR.for_term!(%ServerOnly{__meta__: %{field: &1}})})
  end

  defp shared_prefix_length([head | first_rest], [head | second_rest]) do
    1 + shared_prefix_length(first_rest, second_rest)
  end

  defp shared_prefix_length(_first, _second), do: 0

  # Mirrors evaluate_prop_value/1 in the renderer: a lone expression yields its term as it is, and
  # anything else is rendered to a string. So a value is known here only when the expression is a
  # literal, or when the value is text with nothing interpolated into it.
  defp static_prop_value([
         %IR.TupleType{data: [%IR.AtomType{value: :expression}, %IR.TupleType{data: [expr]}]}
       ]) do
    literal_value(expr)
  end

  defp static_prop_value([_first | _rest] = value_dom) do
    if Enum.all?(
         value_dom,
         &match?(%IR.TupleType{data: [%IR.AtomType{value: :text}, %IR.StringType{}]}, &1)
       ) do
      {:ok,
       Enum.map_join(value_dom, "", fn %IR.TupleType{data: [_tag, %IR.StringType{value: str}]} ->
         str
       end)}
    else
      :unknown
    end
  end

  defp static_prop_value(_value_dom), do: :unknown

  # The type of the struct the given map literal pairs spell, whole or not, and what is hidden of it (see
  # hidden_values/2). Nil and nothing for any other map.
  defp struct_hidden_values(data, plt) do
    case List.keyfind(data, @struct_key_ir, 0) do
      {_key, %IR.AtomType{value: module}} -> {module, hidden_values(module, plt)}
      _fallback -> {nil, %{}}
    end
  end

  defp struct_value(%IR.AtomType{value: name}, value, values), do: Map.get(values, name, value)

  defp struct_value(_key, value, _values), do: value

  # The entity types sync sends rows of (see build_sync_constants/3), for the build or one page: the
  # reached ones, and where permissions are checked on the client, the types their rules read rows of through
  # relationships and the grant type. A chain's types stop before its first type no session may
  # read (see `Hologram.Policy.readable_prefix/2`): no client gets such a row, nor any row reached
  # through it. Kept to the types of the client's model: a row of a type the model does not name
  # cannot be read back. What that drops is a type declaring no rule, like one a read rule
  # delegates to, whose rows no one may read anyway, and the grant type when the model designates
  # no user entity type, which has no grant store.
  defp synced_types(reached_entity_types, model_entity_types, checks_permissions?, rule_types) do
    types =
      if checks_permissions? do
        reached_entity_types
        |> Enum.flat_map(&Map.fetch!(rule_types, &1))
        |> MapSet.new()
        |> MapSet.union(reached_entity_types)
        |> MapSet.put(RoleGrant)
      else
        reached_entity_types
      end

    types
    |> MapSet.intersection(model_entity_types)
    |> Enum.sort()
  end

  # The types the given type's rules read through relationships, each chain up to its first type no
  # session may read.
  defp rule_entity_types(entity_type) do
    entity_type
    |> Policy.related_chains()
    |> Enum.flat_map(&chain_types(entity_type, Policy.readable_prefix(entity_type, &1)))
  end

  # The types a permission check can ask about: those declaring a rule, and those
  # declaring a role, since a role check validates and expands the role from the type's own
  # declarations - and every type those rules read rows of through relationships. RoleGrant's
  # policy is framework-supplied rather than declared, so its empty __policies__ does not exclude
  # it - it joins by name beside this set.
  defp checked_entity_types(all_entity_types) do
    checked_types =
      all_entity_types
      |> Enum.filter(&(&1.__policies__() != [] or &1.__roles__() != []))
      |> MapSet.new()

    MapSet.union(checked_types, related_checked_entity_types(checked_types))
  end

  # The type of the rows the given derived field declaration holds, if it holds rows.
  defp derived_row_types({_name, [target], _opts}), do: [target]

  defp derived_row_types({_name, type, _opts}) do
    if Reflection.alias?(type), do: [type], else: []
  end

  # The types the derived fields holding rows and the inverses of the given entity type lead to.
  defp led_to_entity_types(entity_type) do
    derived_targets = Enum.flat_map(entity_type.__derived__(), &derived_row_types/1)

    inverse_targets =
      Enum.map(entity_type.__inverse_relationships__(), fn {name, _type, _opts} ->
        Entity.inverse_relationship(entity_type, name).target
      end)

    derived_targets ++ inverse_targets
  end

  # Read gives nil: not an Elixir module.
  # Puts the new entry in place of the old one and says what that was, with the module and the old
  # entry: an addition, an edit (another digest), a touch (the same digest, another mtime or size), a
  # removal (a beam that no longer reads as an Elixir module, or none), or nothing.
  defp put_compared_module_info(_plt, _module, nil, nil), do: :kept

  defp put_compared_module_info(plt, module, old_info, nil) do
    PLT.delete(plt, module)
    {:removed, module, old_info}
  end

  defp put_compared_module_info(_plt, _module, info, info), do: :kept

  defp put_compared_module_info(plt, module, old_info, new_info) do
    PLT.put(plt, module, new_info)

    cond do
      old_info == nil -> {:added, module, nil}
      old_info.digest != new_info.digest -> {:edited, module, old_info}
      true -> {:touched, module, old_info}
    end
  end

  # Builds the IR of each given module from its BEAM file into the IR PLT and returns the PLT: library IR
  # for a module the given function is true for, full IR for the rest. A module with no BEAM file gets none.
  # credo:disable-for-lines:46 Credo.Check.Refactor.Nesting
  # The above Credo check is disabled because the function is optimised this way
  defp put_module_defs!(ir_plt, modules, consolidated_beams, library_module?) do
    # Processing modules in chunks of 2 improves performance by ~7%
    # (determined experimentally)
    chunk_size = 2

    # TODO: Remove this flag and the argument it feeds to resolve_beam_source/3
    # when resolve_beam_source/2 goes (see the removal note there).
    umbrella? = Reflection.umbrella?()

    client_stacktraces? = Hologram.client_stacktraces?()

    # An entity type is asked about once per build, however many struct literals of it there are.
    hidden_values_plt = PLT.start()

    try do
      modules
      |> Enum.chunk_every(chunk_size)
      |> TaskUtils.map_concurrently(fn module_chunk ->
        Enum.each(module_chunk, fn module ->
          beam_source = resolve_beam_source(module, consolidated_beams, umbrella?)

          if beam_source do
            library? = library_module?.(module)

            # Library IR can lack the function that marks an entity type and the bodies that hold its
            # struct's defaults, so those defaults can't be hidden in it. The only entity type Hologram
            # ships is the grant type, which has nothing to hide.
            module_def =
              module
              |> read_module_ir!(beam_source, library?, client_stacktraces?)
              |> hide_server_only_defaults(hidden_values_plt)

            if library? do
              PLT.put(ir_plt, {:library_ir, module}, {client_stacktraces?, module_def})
            else
              PLT.put(ir_plt, module, module_def)
            end
          end
        end)
      end)
    after
      PLT.stop(hidden_values_plt)
    end

    ir_plt
  end

  defp put_module_info(new_plt, module, info) do
    if info, do: PLT.put(new_plt, module, info)
  end

  # Read unless reusable. A path the VM still names for a loaded module whose file another OS
  # process deleted has nothing to read, so the module gets no entry, as a deleted one. Checked only
  # when the entry is not reused, whose check of the beam found no file then.
  defp put_module_info_plt_entry!(new_plt, module, beam_source, old_plt, dumped_at) do
    info =
      cond do
        reused_info = reusable_module_info(module, beam_source, old_plt, dumped_at) ->
          reused_info

        is_binary(beam_source) or File.regular?(beam_source) ->
          Reflection.beam_info(beam_source)

        true ->
          nil
      end

    put_module_info(new_plt, module, info)
  end

  # Puts the infos of the given pages that the PLT doesn't hold, like a page compiled outside the
  # project, since a module with no entry there is added to the call graph without its functions (see
  # list_beam_infos/2). Without a dump time no old entry is read, so the PLT stands in for the old one.
  defp put_unlisted_page_infos!(module_info_plt, page_modules) do
    consolidated_beams = Reflection.list_consolidated_beams()
    umbrella? = Reflection.umbrella?()

    for page <- page_modules, not PLT.member?(module_info_plt, page) do
      rebuild_module_info_plt_entry!(
        page,
        module_info_plt,
        nil,
        module_info_plt,
        consolidated_beams,
        umbrella?
      )
    end
  end

  defp read_attributes(beam_source) do
    {:ok, {_module, [attributes: attributes]}} = :beam_lib.chunks(beam_source, [:attributes])

    attributes
  end

  # What esbuild read (`"inputs"`) and wrote (`"outputs"`) in a run, from the metafile it left.
  defp read_esbuild_metafile(metafile_path) do
    metafile_path
    |> File.read!()
    |> JSON.decode!()
  end

  # nil when the dump has no token: an older Hologram wrote it.
  defp read_module_info_dump_token(dump_path) do
    case dump_path
         |> module_info_dump_token_path()
         |> File.read() do
      {:ok, token} -> token
      {:error, _reason} -> nil
    end
  end

  # Without this, a module with no debug info would fail with BeamFile's error, which holds the BEAM
  # path or binary and doesn't say what to change. Checked only after a failure, since a check up front
  # would decode the debug info of every module twice.
  defp read_module_ir!(module, beam_source, library?, heads?) do
    if library? do
      LibraryIR.build(module, BeamFile.debug_info!(beam_source), heads?)
    else
      IR.for_module(module, beam_source)
    end
  rescue
    error in BeamFile.Error ->
      case BeamFile.debug_info(beam_source) do
        {:error, :no_debug_info} ->
          reraise Hologram.CompileError,
                  [
                    message:
                      "#{inspect(module)} has no debug info, so its code can't be read. Compile it with " <>
                        "debug info, which Mix does unless the :debug_info compiler option is turned " <>
                        "off, and don't strip it from the BEAM file."
                  ],
                  __STACKTRACE__

        _other ->
          reraise error, __STACKTRACE__
      end
  end

  # The types a checked rule reads rows of through relationships - a path in a condition, the chain
  # of a delegation or of a grant reference, the set of a quantifier - whose model a client needs to
  # follow them, whether or not they declare a rule or a role of their own. The dependency edges
  # name every one, a set's rows by the chain its pairs are named with when the condition reads
  # nothing on them. They leave out what only a condition on the row after a change walks.
  defp related_checked_entity_types(checked_types) do
    edge_types =
      checked_types
      |> Enum.to_list()
      |> Edges.derive()
      |> Enum.flat_map(fn {{checked_type, _operation}, edges} ->
        Enum.flat_map(edges, &edge_entity_types(checked_type, &1))
      end)

    new_row_types =
      Enum.flat_map(checked_types, fn checked_type ->
        checked_type
        |> Policy.new_row_chains()
        |> Enum.flat_map(&chain_types(checked_type, &1))
      end)

    MapSet.new(edge_types ++ new_row_types)
  end

  # The given entity types with every type their derived fields holding rows and their inverses
  # lead to, and those types' own in turn: a client boxing a row of one reads the type's entry.
  defp rules_entity_types(entity_types) do
    led_to =
      entity_types
      |> Enum.flat_map(&led_to_entity_types/1)
      |> MapSet.new()

    if MapSet.subset?(led_to, entity_types) do
      entity_types
    else
      entity_types
      |> MapSet.union(led_to)
      |> rules_entity_types()
    end
  end

  # The kept pages whose MFAs or component modules moved, and the ones where both are unchanged, with
  # their states. A page's MFAs as its bundle was built from them are read from the page MFAs PLT. A
  # page with no list there counts as moved: its state was loaded from the compile state dump, which
  # does not hold the lists (see Hologram.Compiler.Cache.dump_compile_state/2). The component modules
  # can move while the MFAs stay, when a function that names a component leaves the runtime and the
  # component's own functions don't. Its state would miss that component, and a later edit of the
  # component's server code would leave the bundle stale.
  defp relist_kept_pages(kept_pages, call_graph, page_mfas_plt, gate) do
    reach_by_page =
      kept_pages
      |> Enum.map(fn {page_module, _page_state} -> page_module end)
      |> list_bundle_reach_by_page(call_graph, gate: gate)
      |> Map.new()

    {changed_pages, unchanged_pages} =
      Enum.split_with(kept_pages, fn {page_module, page_state} ->
        reach = reach_by_page[page_module]

        PLT.get(page_mfas_plt, page_module) != {:ok, reach.mfas} or
          page_state.component_modules != reach.component_modules
      end)

    moved_pages = Enum.map(changed_pages, fn {page_module, _page_state} -> page_module end)

    {moved_pages, unchanged_pages}
  end

  # TODO: Drop the umbrella? param and resolve the beam path with :code.which/1
  # when resolve_beam_source/2 goes (see the removal note there).
  defp rebuild_module_info_plt_entry!(
         module,
         old_plt,
         dumped_at,
         new_plt,
         consolidated_beams,
         umbrella?
       ) do
    # No beam: not a module of this project.
    if beam_source = resolve_beam_source(module, consolidated_beams, umbrella?) do
      put_module_info_plt_entry!(new_plt, module, beam_source, old_plt, dumped_at)
    end
  end

  # A literal part that can't be in an identifier makes the ref invalid when it renders, so it
  # names nothing the build could check.
  defp ref_from_parts([%IR.TupleType{data: [_name, _part | _rest] = parts}]) do
    ref_from_parts(parts)
  end

  defp ref_from_parts([%IR.AtomType{value: name} | parts])
       when name not in [nil, true, false] do
    if Enum.all?(parts, &ref_part?/1), do: {:ref, name, length(parts)}
  end

  defp ref_from_parts(_parts), do: nil

  defp ref_part?(%IR.AtomType{value: value}), do: value not in [nil, true, false]

  defp ref_part?(%IR.FloatType{}), do: false

  defp ref_part?(_part), do: true

  # Travels with the per-module metadata, which is emitted under the same
  # setting - a bundle built without client stacktraces names no application
  # and no version anywhere.
  defp render_app_versions(app_versions) do
    if Hologram.client_stacktraces?() do
      app_versions
      |> Enum.map_join(", ", fn {app, vsn} -> ~s/"#{app}": "#{vsn}"/ end)
      |> then(&"{#{&1}}")
    else
      "{}"
    end
  end

  # The names are sorted and each is listed once, so the same names always render the same bundle.
  defp render_atom_list([]), do: ""

  defp render_atom_list(names) do
    sorted_names =
      names
      |> Enum.uniq()
      |> Enum.sort()

    render_block("Type.registerAtoms(#{Jason.encode!(sorted_names)});")
  end

  defp render_block(str) do
    str = String.trim(str)

    if str != "" do
      "\n\n" <> str
    else
      ""
    end
  end

  # What the client judges a written value by, so that a browser answers what the server answers.
  # Only the attributes holding at least one of these options are named, and each carries the
  # options the validator applies to it: those its declaration wrote, plus the defaults the
  # declaration leaves in place, such as a text attribute's min_length of 1 (see
  # Validator.effective_opts/2). A server-only attribute is left out whatever it declares: the
  # client is sent no value of it to judge.
  #
  # The options are those of ServerOnlyDefaults.validation_opts/0. What is missing from them is
  # missing on purpose: :values already travels as the entry's enum values, :default as its
  # defaults, and :server_only as the names a client is told it may not have.
  #
  # The inner keys are the option names as Elixir spells them (min_length, not minLength) rather
  # than in the camelCase of their neighbours, because they are also the words a violation is
  # reported in - one spelling, written by the build and read back in the answer.
  #
  # The terms among them - a bound, a pattern's options - are written by the given function: as
  # JavaScript for the data model bundle, and serialized for a sync frame, which carries JSON.
  defp render_constraints(entity_type, encode_term) do
    max_bytes = Validator.unique_string_max_bytes(entity_type)
    server_only_names = Entity.server_only_attribute_names(entity_type)

    entity_type.__attributes__()
    |> Enum.map(fn {name, type, opts} -> {name, type, Validator.effective_opts(type, opts)} end)
    |> Enum.filter(fn {name, _type, opts} ->
      name not in server_only_names and
        (Map.has_key?(max_bytes, name) or
           Enum.any?(ServerOnlyDefaults.validation_opts(), &Keyword.has_key?(opts, &1)))
    end)
    |> Enum.map(fn {name, _type, opts} ->
      {Atom.to_string(name),
       render_attribute_constraints(opts, Map.get(max_bytes, name), encode_term)}
    end)
    |> render_json_object()
  end

  # max_bytes is no declaration option: it is the bound the attribute's unique indexes put on a
  # string, which the server works out from the whole type - a key declared with unique shares
  # one index entry among its fields - so the client is handed the answer, not the rule.
  defp render_attribute_constraints(opts, max_bytes, encode_term) do
    opts_entries =
      Enum.flat_map(ServerOnlyDefaults.validation_opts(), fn key ->
        case Keyword.fetch(opts, key) do
          {:ok, value} ->
            [{Atom.to_string(key), render_constraint_value(key, value, encode_term)}]

          :error ->
            []
        end
      end)

    derived = if max_bytes, do: [{"max_bytes", Integer.to_string(max_bytes)}], else: []

    render_json_object(opts_entries ++ derived)
  end

  # A bound travels as the ENCODED TERM its literal becomes, for the reason a default does: a
  # violation names the bound the declaration wrote, and a float attribute takes both `max: 5` and
  # `max: 5.0`, which the wire spells alike.
  defp render_constraint_value(key, value, encode_term) when key in [:max, :min] do
    encode_term.(value)
  end

  # A pattern travels as its source, its options and its parsed form rather than as a compiled one:
  # a compiled pattern exists only inside the runtime that compiled it. The client builds the
  # pattern from the parsed form, so it doesn't need the regex compiler. The parsed form is left out
  # when the parser doesn't handle the pattern, and the client raises when it reads such a format.
  #
  # The options travel as an ENCODED TERM rather than as their names, because not all of them are
  # names: ~r/x/s reads back as [:dotall, {:newline, :anycrlf}], and a tuple has no name to write.
  # Model.normalize_value/1 keeps the same list whole for the same reason.
  defp render_constraint_value(:format, value, encode_term) do
    opts = Regex.opts(value)
    source = Regex.source(value)

    source_entry = {"source", Jason.encode!(source)}

    entries =
      case HologramRegex.to_parsed_json(source, opts) do
        {:ok, parsed} -> [{"parsed", parsed}, source_entry]
        :error -> [source_entry]
      end

    render_json_object([{"opts", encode_term.(opts)} | entries])
  end

  # A range travels as its three parts, the step included - `in: 0..100//5` admits 5 and refuses
  # 7, so a client told only the ends would answer differently from the server.
  defp render_constraint_value(:in, value, _encode_term) do
    render_json_object([
      {"first", render_range_part(value.first)},
      {"last", render_range_part(value.last)},
      {"step", render_range_part(value.step)}
    ])
  end

  defp render_constraint_value(_key, value, _encode_term), do: Jason.encode!(value)

  defp render_range_part(integer) do
    integer
    |> Codec.encode_wire(:integer)
    |> Jason.encode!()
  end

  # A value of a compiled rule or derived field. These travel as JSON, in a frame as well as in the
  # bundle, and nothing beside a literal says it's an integer the way a row's attribute does - so
  # one a JavaScript number can't hold exactly is marked, and Model reads it back as a BigInt.
  defp render_wire_value(value, :integer) when is_integer(value) do
    case Codec.encode_wire(value, :integer) do
      text when is_binary(text) -> render_json_object([{"$integer", Jason.encode!(text)}])
      number -> Jason.encode!(number)
    end
  end

  defp render_wire_value(value, type) do
    value
    |> Codec.encode_json(type)
    |> Jason.encode!()
  end

  # A set's declared order, spelled the way a term spells one - each entry a name and a direction.
  defp render_declared_order(target, sort) do
    target
    |> Stage.sort(sort)
    |> Map.fetch!(:sort)
    |> Enum.map(fn {key, direction} -> [Atom.to_string(key), Atom.to_string(direction)] end)
  end

  # A default travels as the ENCODED TERM the declared literal becomes in compiled code, rather
  # than as the way the wire spells the same value: the client applies it to a struct field, and a
  # struct field holds the literal the developer wrote. The two are not interchangeable - a float
  # attribute takes both `default: 5` and `default: 5.0`, which the wire spells alike and the
  # compiler keeps apart, and a struct built on the client has to hold the one that was declared.
  #
  # Only the attributes declaring one are named - an attribute with no default has nothing to
  # apply, and the reader fills its field the way an absent value is filled anyway. A server-only
  # attribute is left out whatever it declares: its default is one of its values, and the client is
  # sent none of them.
  defp render_defaults(entity_type, encode_term) do
    server_only_names = Entity.server_only_attribute_names(entity_type)

    entity_type.__attributes__()
    |> Enum.filter(fn {name, _type, opts} ->
      Keyword.has_key?(opts, :default) and name not in server_only_names
    end)
    |> Enum.map(fn {name, _type, opts} ->
      default =
        opts
        |> Keyword.fetch!(:default)
        |> encode_term.()

      {Atom.to_string(name), default}
    end)
    |> render_json_object()
  end

  # A type's derived fields, each with what it holds - a value of its declared type, an enum's labels
  # in their declared order, or one row or a set of rows of an entity type - and its definition in
  # the shapes the query kernel reads: a filter's clauses, and a query as the term stage.mjs builds,
  # with the owning type and the chain its rows are read from. A value is spelled the way the wire
  # spells it, by the type of what it stands for.
  defp render_derived(entity_type) do
    entity_type.__derived__()
    |> Enum.map(fn {name, type, opts} ->
      definition = Derived.definition(entity_type, name)

      {Atom.to_string(name), render_derived_field(entity_type, definition, type, opts)}
    end)
    |> render_json_object()
  end

  defp render_derived_clause({:or, alternatives}, types) do
    alternatives_js =
      alternatives
      |> Enum.map_join(",", &render_derived_clauses(&1, types))
      |> then(&"[#{&1}]")

    render_json_object([{"or", alternatives_js}])
  end

  defp render_derived_clause({quantifier, {source, clauses}}, types)
       when quantifier in [:all, :any, :none] do
    related_type = Policy.quantified_type(source, types)

    quantifier_js =
      quantifier
      |> Atom.to_string()
      |> Jason.encode!()

    render_json_object([
      {"filter", render_derived_clauses(clauses, [related_type | types])},
      {"quantifier", quantifier_js},
      {"source", render_derived_name(source)}
    ])
  end

  defp render_derived_clause({name, operator, operand}, types) do
    operator_js =
      operator
      |> Atom.to_string()
      |> Jason.encode!()

    operand_js = render_derived_operand(operand, name_type(name, types))

    "[#{render_derived_name(name)},#{operator_js},#{operand_js}]"
  end

  defp render_derived_clauses(clauses, types) do
    clauses
    |> Enum.map_join(",", &render_derived_clause(&1, types))
    |> then(&"[#{&1}]")
  end

  defp render_derived_definition({:concat, operands}, entity_type, _type) do
    operands_js =
      operands
      |> Enum.map_join(",", &render_derived_definition(&1, entity_type, :string))
      |> then(&"[#{&1}]")

    render_json_object([{"concat", operands_js}])
  end

  defp render_derived_definition({:condition, clauses}, entity_type, _type) do
    render_json_object([{"condition", render_derived_clauses(clauses, [entity_type])}])
  end

  defp render_derived_definition({:if, clauses, then_value, else_value}, entity_type, type) do
    render_json_object([
      {"else", render_derived_definition(else_value, entity_type, type)},
      {"if", render_derived_clauses(clauses, [entity_type])},
      {"then", render_derived_definition(then_value, entity_type, type)}
    ])
  end

  defp render_derived_definition({:name, name}, _entity_type, _type) do
    render_json_object([{"name", render_derived_name(name)}])
  end

  defp render_derived_definition({:query, term}, entity_type, _type) do
    render_json_object([{"query", render_derived_term(term, [term.entity, entity_type])}])
  end

  # An integer a float field holds is rendered as the float the server reads it as, so the browser
  # holds the value the field is declared to have.
  defp render_derived_definition({:value, value}, _entity_type, type) do
    value_js =
      value
      |> Ordering.widened(type)
      |> render_wire_value(type)

    render_json_object([{"value", value_js}])
  end

  defp render_derived_field(entity_type, definition, [row_type], _opts) do
    render_json_object([
      {"definition", render_derived_definition(definition, entity_type, nil)},
      {"entity", render_entity_type_label(row_type)},
      {"kind", ~s("set")}
    ])
  end

  defp render_derived_field(entity_type, definition, type, opts) do
    if Reflection.alias?(type) do
      render_json_object([
        {"definition", render_derived_definition(definition, entity_type, nil)},
        {"entity", render_entity_type_label(type)},
        {"kind", ~s("one")}
      ])
    else
      values =
        if type == :enum do
          opts
          |> Keyword.fetch!(:values)
          |> Enum.map(&Codec.encode(&1, :enum))
        end

      render_json_object([
        {"definition", render_derived_definition(definition, entity_type, type)},
        {"kind", ~s("scalar")},
        {"type", Jason.encode!(type)},
        {"values", Jason.encode!(values)}
      ])
    end
  end

  defp render_derived_include(include) do
    include
    |> Enum.map(fn
      {name, nil} -> {Atom.to_string(name), "null"}
      {name, sub_term} -> {Atom.to_string(name), render_derived_term(sub_term, [sub_term.entity])}
    end)
    |> render_json_object()
  end

  # A name as the kernel spells it: an attribute's name, a path's or a chain's names in order, or a
  # name of a row above with how many quantifiers out it lies.
  defp render_derived_name({:outer, levels, name}) do
    render_json_object([
      {"name", render_derived_name(name)},
      {"outer", Integer.to_string(levels)}
    ])
  end

  defp render_derived_name(name), do: render_policy_name(name)

  defp render_derived_operand({:attribute, other}, _type) do
    render_json_object([{"attribute", render_derived_name(other)}])
  end

  defp render_derived_operand(values, type) when is_list(values) do
    values
    |> Enum.map_join(",", &render_derived_operand(&1, type))
    |> then(&"[#{&1}]")
  end

  defp render_derived_operand(value, type), do: render_wire_value(value, type)

  # A term as stage.mjs builds one, with the owning type and the chain from its row when it is a
  # derived field's query.
  defp render_derived_term(term, types) do
    sort =
      Enum.map(term.sort, fn {key, direction} ->
        [Atom.to_string(key), Atom.to_string(direction)]
      end)

    source_members =
      case term.source do
        nil ->
          []

        {owner_type, chain} ->
          source_js =
            render_json_object([
              {"chain", render_policy_name(chain)},
              {"owner", render_entity_type_label(owner_type)}
            ])

          [{"source", source_js}]
      end

    cardinality_js =
      term.cardinality
      |> Atom.to_string()
      |> Jason.encode!()

    render_json_object([
      {"cardinality", cardinality_js},
      {"entity", render_entity_type_label(term.entity)},
      {"filter", render_derived_clauses(term.filter, types)},
      {"include", render_derived_include(term.include)},
      {"skip", render_wire_value(term.skip, :integer)},
      {"sort", Jason.encode!(sort)},
      {"take", render_wire_value(term.take, :integer)}
      | source_members
    ])
  end

  # What a client needs to read its own rows, and to build one: a value's type is not recoverable
  # from the value itself - a date, an enum, an id and a uuid all arrive as strings - so reading
  # one back means knowing the attribute it belongs to, which is what this says. Building one means
  # knowing what the declaration fills in for an attribute nobody set, which is what the defaults
  # say, but for a server-only attribute, whose default stays on the server.
  #
  # It rides with the bundle rather than with the entity modules, for two reasons. A module says
  # this through functions nothing calls statically, so nothing keeps them: the caller names them
  # on a module it is handed, an edge no call graph can see. And a module travels in its PAGE's
  # bundle, while the database holds every type the app syncs - a row of a type the current page
  # never mentions still has to be read.
  #
  # Server-only attributes are named here, without their values: what the client holds of one is the
  # knowledge that it exists and is not for it, which is what lets a read of that field say so
  # rather than answer nil.
  #
  # An enum attribute's declared value list travels too, spelled the way the rows spell their
  # values: the order a list declares IS the type's order, and ordering by an enum attribute
  # sorts by a value's position in it - which the client can only follow if it is told the list.
  defp render_entity_model(entity_types) do
    entity_types
    |> Enum.map(&{Codec.encode_enum_value(&1), render_entity_model_entry(&1)})
    |> render_json_object()
  end

  defp render_entity_model_entry(entity_type) do
    entity_type
    |> entity_model_members(&Constant.encode/1)
    |> render_json_object()
  end

  # The members of the client's model entry of the given entity type, each rendered, by name, the
  # terms among the defaults and constraints written by the given function.
  defp entity_model_members(entity_type, encode_term) do
    attributes =
      entity_type.__attributes__()
      |> Enum.concat(entity_type.__system_attributes__())
      |> Enum.map(fn {name, type, _opts} -> {Atom.to_string(name), Jason.encode!(type)} end)
      |> render_json_object()

    server_only =
      entity_type
      |> Entity.server_only_attribute_names()
      |> Enum.sort()
      |> Jason.encode!()

    [
      {"attributes", attributes},
      {"constraints", render_constraints(entity_type, encode_term)},
      {"creatorRoles", render_creator_roles(entity_type)},
      {"defaults", render_defaults(entity_type, encode_term)},
      {"derived", render_derived(entity_type)},
      {"enumValues", render_enum_values(entity_type)},
      {"expandedRoles", render_expanded_roles(entity_type)},
      {"frameworkFields", render_framework_fields(entity_type)},
      {"inverses", render_inverses(entity_type)},
      {"operations", render_operations(entity_type)},
      {"policy", render_policy(entity_type)},
      {"relationships", render_relationships(entity_type)},
      {"roles", render_roles(entity_type)},
      {"serverOnly", server_only},
      {"verdicts", render_verdicts(entity_type)}
    ] ++ render_update_names(entity_type)
  end

  # The names update lines carry, which a check of one specific change can ask. Left out for a type
  # with none.
  defp render_update_names(entity_type) do
    case Policy.update_names(entity_type) do
      [] -> []
      names -> [{"updateNames", Jason.encode!(names)}]
    end
  end

  # A type with no enum attributes carries an empty object rather than nothing at all - the reader
  # fetches the field without asking whether it is there.
  defp render_enum_values(entity_type) do
    entity_type.__attributes__()
    |> Enum.filter(fn {_name, type, _opts} -> type == :enum end)
    |> Enum.map(fn {name, _type, opts} ->
      values =
        opts
        |> Keyword.fetch!(:values)
        |> Enum.map(&Codec.encode(&1, :enum))
        |> Jason.encode!()

      {Atom.to_string(name), values}
    end)
    |> render_json_object()
  end

  # What carries each of the type's roles - the role itself and every role whose extends chain
  # reaches it, which is the set a role check reads grant rows for. Expanded here rather than in
  # the browser, the way the baked rules are, so the two tiers expand from one definition.
  defp render_expanded_roles(entity_type) do
    entity_type.__roles__()
    |> Enum.map(fn {name, _opts} ->
      expanded =
        entity_type
        |> Entity.expand_role(name)
        |> Enum.map(&Atom.to_string/1)
        |> Jason.encode!()

      {Atom.to_string(name), expanded}
    end)
    |> render_json_object()
  end

  # The fields of a job that the framework owns and nobody else writes - the ones construction
  # refuses by name, so that a client refuses them for the same reason and in the same words.
  #
  # They travel in the order the refusal walks rather than sorted, because a construction naming
  # two of them reports the FIRST, and a client reporting the other would answer a question the
  # server was never asked. Every other entity type carries an empty list, which is what makes
  # this a fact about the type rather than a rule the reader has to know jobs by.
  defp render_framework_fields(entity_type) do
    names = if Reflection.job?(entity_type), do: Job.framework_field_names(), else: []

    names
    |> Enum.map(&Atom.to_string/1)
    |> Jason.encode!()
  end

  # The global roles the client can be asked about, each with the role modules carrying it,
  # spelled the way the grant store spells a role module. The keys are the defined global roles,
  # which is what a refusal of an unknown one lists.
  defp render_global_expanded_roles(role_modules) do
    role_modules
    |> Enum.map(fn role_module ->
      expanded =
        role_module
        |> Policy.expand_global_role(role_modules)
        |> Enum.map(&Codec.encode_enum_value/1)
        |> Jason.encode!()

      {Codec.encode_enum_value(role_module), expanded}
    end)
    |> render_json_object()
  end

  # The operations a type can be asked about, framework ones included - the client's copy of
  # Policy.operations/1, so validateOperation in assets/js/model.mjs refuses what
  # Policy.validate_operation!/2 refuses without a second hand-ported list.
  defp render_operations(entity_type) do
    entity_type
    |> Policy.operations()
    |> Enum.map(&Atom.to_string/1)
    |> Jason.encode!()
  end

  # Keys are written in sorted order rather than the order a map hands them over in - that one
  # follows the atom table, which follows what the build happened to load first, and the bundle
  # this text ends up in is addressed by its content.
  defp render_json_object(members) do
    members
    |> Enum.sort_by(fn {key, _value} -> key end)
    |> Enum.map_join(",", fn {key, value} -> ~s/#{Jason.encode!(key)}:#{value}/ end)
    |> then(&"{#{&1}}")
  end

  # An inverse is spelled apart from the stored relationships, because nothing on its row stores
  # the reference: it reverses a relationship of the related type - read off the related rows'
  # reference field when that one is a to-one, a to-many's facts otherwise - in its declared order,
  # spelled the way a query term spells an order, so normalizing a term in the browser applies it
  # the way the server does.
  defp render_inverses(entity_type) do
    entity_type.__inverse_relationships__()
    |> Enum.map(fn {name, _type, _opts} ->
      inverse = Entity.inverse_relationship(entity_type, name)
      sort = render_declared_order(inverse.target, inverse.sort)

      type =
        inverse.target
        |> Codec.encode_enum_value()
        |> Jason.encode!()

      forward =
        inverse.forward
        |> Atom.to_string()
        |> Jason.encode!()

      entry =
        render_json_object([
          {"forward", forward},
          {"reference", Jason.encode!(inverse.reference?)},
          {"sort", Jason.encode!(sort)},
          {"toMany", Jason.encode!(inverse.to_many?)},
          {"type", type}
        ])

      {Atom.to_string(name), entry}
    end)
    |> render_json_object()
  end

  # A to-many is spelled apart from a to-one because they are read apart: a to-many is assembled
  # from the relationship facts, a to-one is followed through the reference field the row carries.
  #
  # Optionality rides with both, though only a to-one is judged by it: a row missing the reference
  # field of a required to-one is a row the write refuses, which is an answer the client owes as
  # much as the server does.
  defp render_relationships(entity_type) do
    entity_type.__relationships__()
    |> Enum.map(fn {name, type, opts} ->
      {Atom.to_string(name), render_relationship(type, opts)}
    end)
    |> render_json_object()
  end

  # A to-many carries the order its declaration names, the way an inverse set does.
  defp render_relationship([target], opts) do
    sort = render_declared_order(target, Keyword.get(opts, :sort, []))
    fields = render_relationship_fields(target, true, opts)

    render_json_object([{"sort", Jason.encode!(sort)} | fields])
  end

  defp render_relationship(target, opts) do
    target
    |> render_relationship_fields(false, opts)
    |> render_json_object()
  end

  defp render_relationship_fields(target, to_many?, opts) do
    type =
      target
      |> Codec.encode_enum_value()
      |> Jason.encode!()

    [
      {"optional", Jason.encode!(Keyword.get(opts, :optional) == true)},
      {"toMany", Jason.encode!(to_many?)},
      {"type", type}
    ]
  end

  # The rules a client evaluates permissions by, spelled the way the rows it evaluates them
  # against are spelled: a predicate value travels as the wire spells it, so a date compares with
  # a date rather than with the way Elixir happens to print one.
  #
  # It rides in the type's own model entry rather than in a map of its own: it is keyed by entity
  # type, the ingest and read paths already fetch the entry, and every type named here is one the
  # model names anyway.
  #
  # A per-role grant lifecycle operation and a field of an update are keyed the way the client
  # spells them when asking -
  # Policy.operation_key/1 here and operationKey in assets/js/elixir/hologram/auth.mjs are a
  # hand-ported pair, so the two must agree.
  defp render_policy(entity_type) do
    entity_type
    |> Policy.build()
    |> Enum.map(fn {operation, rules} ->
      {Policy.operation_key(operation), render_policy_rules(entity_type, operation, rules)}
    end)
    |> render_json_object()
  end

  # The server's verdicts a client answers an operation by when the rows it holds leave the answer
  # open, by operation key as the policy is: each one's verdict key, which the row's $verdicts holds
  # it under, and the types its rules read, whose unanswered writes by the client make it stale
  # (see Policy.verdict_operations/1 and Policy.operation_reads/2).
  defp render_verdicts(entity_type) do
    entity_type
    |> Policy.verdict_operations()
    |> Enum.map(fn {key, operation} ->
      reads_js =
        entity_type
        |> Policy.operation_reads(operation)
        |> Enum.map_join(",", &render_entity_type_label/1)
        |> then(&"[#{&1}]")

      entry_js = render_json_object([{"reads", reads_js}, {"verdict", Jason.encode!(key)}])

      {Policy.operation_key(operation), entry_js}
    end)
    |> render_json_object()
  end

  defp render_policy_rules(entity_type, operation, rules) do
    rules
    |> Enum.map_join(",", &render_policy_rule(entity_type, operation, &1))
    |> then(&"[#{&1}]")
  end

  defp render_policy_rule(entity_type, operation, rule) do
    verdict_context = {entity_type, operation}

    render_json_object(
      render_policy_exact(entity_type, rule) ++
        [
          {"predicates",
           render_policy_predicates(
             [entity_type],
             Policy.masked_predicates([entity_type], rule.predicates)
           )},
          {"to", render_policy_references(entity_type, rule.to, verdict_context)},
          {"via", render_policy_delegation(rule.via, verdict_context)}
        ]
    )
  end

  # The clauses a rule reading the row after the change holds as written, which only a check of one
  # specific change reads. They're read with that row one level above the rule's own.
  defp render_policy_exact(entity_type, %{exact: %{predicates: predicates}}) do
    types = [entity_type, entity_type]

    predicates_js = render_policy_predicates(types, Policy.masked_predicates(types, predicates))

    [{"new", render_json_object([{"predicates", predicates_js}])}]
  end

  defp render_policy_exact(_entity_type, _rule), do: []

  # Triples, the same shape the client's query filters take - name, operator, value - so one
  # reader spells both. The types are those of the rows the clauses are read on, nearest first: the
  # rule's own row alone outside any quantifier. The predicates come masked (see
  # Policy.masked_predicates/2): what a browser may not see stands as :server_only, the marker a
  # client answers as unknown, so the bundle and the public digests hide the same parts.
  defp render_policy_predicates(types, predicates) do
    predicates
    |> Enum.map_join(",", &render_policy_clause(types, &1))
    |> then(&"[#{&1}]")
  end

  # A disjunction is an object beside the triple arrays, holding its alternatives - the shape the
  # query kernel's filters take, so one reader tells the two apart by whether a clause is an array.
  defp render_policy_clause(types, {:or, alternatives}) do
    alternatives_js =
      alternatives
      |> Enum.map_join(",", &render_policy_predicates(types, &1))
      |> then(&"[#{&1}]")

    render_json_object([{"or", alternatives_js}])
  end

  # A part a client may not see - a predicate reading a server-only attribute, whose value no
  # client holds, or a quantifier over a derived set, whose rows it never holds - is a marker the
  # client answers as unknown, and what it compares stays off the bundle.
  defp render_policy_clause(_types, :server_only), do: render_json_object([{"server", "true"}])

  # A quantifier is an object too, in the shape the kernel's filters take it: the set its source
  # leads to, read on the row it is about or on one above it, and the condition each of the set's
  # rows is matched with, read on that row with the rows above it. A deciding one renders the same,
  # its predicates reading a server-only attribute each the marker: the rows the client holds of its
  # set decide what one row can and leave the rest unknown.
  defp render_policy_clause(types, {quantifier, {source, clauses}})
       when quantifier in [:all, :any, :none] do
    related_type = Policy.quantified_type(source, types)

    quantifier_js =
      quantifier
      |> Atom.to_string()
      |> Jason.encode!()

    members = [
      {"filter", render_policy_predicates([related_type | types], clauses)},
      {"quantifier", quantifier_js},
      {"source", render_derived_name(source)}
    ]

    render_json_object(members)
  end

  # A role asked of the row after the change: the chain to the row it's held on, that row's type and
  # the roles that count, spelled as a role reference through a chain is.
  defp render_policy_clause([entity_type | _types_above], {:has_role, {role_names, chain}}) do
    members = [
      render_policy_name(chain),
      render_entity_type_label(Entity.path_target(entity_type, chain)),
      render_policy_roles(role_names)
    ]

    render_json_object([{"hasRole", "[#{Enum.join(members, ",")}]"}])
  end

  # Whether the rule is checked for a user - an object like a disjunction, which reads no row.
  defp render_policy_clause(_types, {:logged_in}), do: render_json_object([{"loggedIn", "true"}])

  # An operation asked of the row the row after the change leads to, spelled as a delegation is.
  defp render_policy_clause(_types, {:can, {operation, chain}}) do
    operation_js =
      operation
      |> Policy.operation_key()
      |> Jason.encode!()

    render_json_object([{"can", "[#{operation_js},#{render_policy_name(chain)}]"}])
  end

  # A predicate is its triple: one reading a row of a type no client holds reads it as unknown
  # unless an empty reference on its path reads no row.
  defp render_policy_clause(types, {_name, _operator, _value} = clause),
    do: render_policy_triple(types, clause)

  defp render_policy_triple(types, {name, operator, value}) do
    name_js = render_derived_name(name)

    operator_js =
      operator
      |> Atom.to_string()
      |> Jason.encode!()

    ~s/[#{name_js},#{operator_js},#{render_policy_value(types, name, value)}]/
  end

  # The acting user's own id, named rather than carried: the client binds it when it evaluates the
  # rule.
  defp render_policy_value(_types, _name, {:actor}) do
    render_json_object([{"actor", "true"}])
  end

  # Another attribute of the row, of the row a path leads to, or of a row above inside a
  # quantifier, named rather than carried: the client reads it at evaluation, the way the query
  # kernel reads an attribute operand.
  defp render_policy_value(_types, _name, {:attribute, other}) do
    render_json_object([{"attribute", render_derived_name(other)}])
  end

  defp render_policy_value(types, name, values) when is_list(values) do
    values
    |> Enum.map_join(",", &render_policy_value(types, name, &1))
    |> then(&"[#{&1}]")
  end

  # A value is spelled by the type of the attribute it is compared with, on the row that attribute
  # is read on.
  defp render_policy_value(types, name, value) do
    render_wire_value(value, name_type(name, types))
  end

  # A grant reference names WHERE a role must be held: on the entity itself, on its whole type,
  # on a related entity, on the entity a grant row names or its whole type, or nowhere at all (a
  # global role). The verdict context is the rule's type and operation.
  defp render_policy_references(_entity_type, nil, _verdict_context), do: "null"

  defp render_policy_references(entity_type, references, verdict_context) do
    references
    |> Enum.map_join(",", &render_policy_reference(entity_type, &1, verdict_context))
    |> then(&"[#{&1}]")
  end

  defp render_policy_reference(_entity_type, {:own, role_names}, _verdict_context) do
    render_policy_reference_entry("own", [render_policy_roles(role_names)])
  end

  defp render_policy_reference(_entity_type, {:global, role_modules}, _verdict_context) do
    render_policy_reference_entry("global", [render_policy_roles(role_modules)])
  end

  # The chain a role is held through, spelled the way a delegation spells its chain. A deciding one
  # - in a read rule, one reading a row of a type no client holds - carries a fifth element, true,
  # and the client answers it as unknown.
  defp render_policy_reference(
         entity_type,
         {:rel, relationship_names, role_names} = reference,
         verdict_context
       ) do
    target_type = Entity.path_target(entity_type, relationship_names)

    verdict_entries = if deciding_item?({:to, reference}, verdict_context), do: ["true"], else: []

    render_policy_reference_entry(
      "rel",
      [
        render_policy_name(relationship_names),
        render_entity_type_label(target_type),
        render_policy_roles(role_names)
      ] ++ verdict_entries
    )
  end

  defp render_policy_reference(_entity_type, {kind, target_type, role_names}, _verdict_context) do
    render_policy_reference_entry(Atom.to_string(kind), [
      render_entity_type_label(target_type),
      render_policy_roles(role_names)
    ])
  end

  defp render_policy_reference_entry(kind, members) do
    [Jason.encode!(kind) | members]
    |> Enum.join(",")
    |> then(&"[#{&1}]")
  end

  defp render_policy_roles(role_names) do
    role_names
    |> Enum.map_join(",", fn role_name ->
      role_name
      |> Codec.encode_enum_value()
      |> Jason.encode!()
    end)
    |> then(&"[#{&1}]")
  end

  # Operation first, as the server's tuple holds it - the array shape grant references bake as. A
  # deciding one - in a read rule, one whose chain passes a row of a type no client holds - carries
  # a third element, true, and the client answers it as unknown.
  defp render_policy_delegation(nil, _verdict_context), do: "null"

  defp render_policy_delegation({operation, relationship_names} = via, verdict_context) do
    operation_js =
      operation
      |> Policy.operation_key()
      |> Jason.encode!()

    verdict_js = if deciding_item?({:via, via}, verdict_context), do: ",true", else: ""

    "[#{operation_js},#{render_policy_name(relationship_names)}#{verdict_js}]"
  end

  # An attribute as its name, and a path or the chain of a delegation or a grant reference as the
  # array of its names - the spelling the query kernel reads a filter's path by.
  defp render_policy_name(path) when is_list(path) do
    path
    |> Enum.map(&Atom.to_string/1)
    |> Jason.encode!()
  end

  defp render_policy_name(name) do
    name
    |> Atom.to_string()
    |> Jason.encode!()
  end

  # The client writes a creator's grants itself when it creates a row, so it has to be told which
  # of the type's roles those are.
  defp render_creator_roles(entity_type) do
    entity_type.__roles__()
    |> Enum.filter(fn {_name, opts} -> Keyword.get(opts, :granted_to) == :creator end)
    |> Enum.map(fn {name, _opts} -> Atom.to_string(name) end)
    |> Enum.sort()
    |> Jason.encode!()
  end

  # The name a grant row spells this type by - what its entity_type column holds, which is the
  # type's own name. A reference carries it spelled out rather than as a lookup into the model, so
  # that it may name a type the client never syncs: a role held on an admin-only type can gate a
  # synced type's rules, and the model would have nothing to look up.
  defp render_entity_type_label(entity_type) do
    entity_type
    |> Codec.encode_enum_value()
    |> Jason.encode!()
  end

  # The names a grant on this type may carry, so the browser can refuse an undeclared role with
  # the server's own sentence before anything is sent.
  defp render_roles(entity_type) do
    entity_type.__roles__()
    |> Enum.map(fn {name, _opts} -> Atom.to_string(name) end)
    |> Enum.sort()
    |> Jason.encode!()
  end

  # The given entity types and every one they lead to by a name among the given atoms, to a
  # fixpoint (see build_sync_constants/3), with what each name was found to lead to so far. Each
  # round follows the names of the types the round before added only.
  defp named_entity_types(entity_types, added_types, atoms, named_by) do
    {named, named_by} =
      Enum.reduce(added_types, {MapSet.new(), named_by}, fn entity_type, {acc, named_by} ->
        {types, named_by} = named_by(entity_type, atoms, named_by)

        {MapSet.union(acc, types), named_by}
      end)

    new_types = MapSet.difference(named, entity_types)

    if MapSet.size(new_types) == 0 do
      {entity_types, named_by}
    else
      named_entity_types(MapSet.union(entity_types, new_types), new_types, atoms, named_by)
    end
  end

  # The types the given entity type leads to by a relationship, an inverse or a derived field whose
  # name is among the given atoms: what including the name reads, as a query reads it (see
  # Hologram.Query.Window.entity_types/1) - a relationship's rows, a derived field's and the ones its
  # definition is computed from. What a name leads to is worked out once and kept by type and name.
  defp named_by(entity_type, atoms, named_by) do
    derived_names = Enum.map(entity_type.__derived__(), fn {name, _type, _opts} -> name end)

    entity_type
    |> Entity.includable_names()
    |> Enum.concat(derived_names)
    |> Enum.uniq()
    |> Enum.filter(&MapSet.member?(atoms, &1))
    |> Enum.reduce({MapSet.new(), named_by}, fn name, {acc, named_by} ->
      named_by =
        Map.put_new_lazy(named_by, {entity_type, name}, fn ->
          entity_type
          |> Stage.include(name)
          |> Stage.normalize()
          |> Window.entity_types()
        end)

      {MapSet.union(acc, MapSet.new(Map.fetch!(named_by, {entity_type, name}))), named_by}
    end)
  end

  # Whether the given module's code is read - neither Elixir's, whose applications live under the
  # given directory, nor Hologram's, whose test fixtures stand in for an app's modules. Told by the
  # module's name and where its code is rather than by the application holding it, which need not
  # be loaded while the app compiles. Asked only of a module the module info PLT records, which is
  # an Elixir module: nothing here reads its BEAM file.
  defp app_module?(module, lib_dirs, module_info_plt) do
    name = Atom.to_string(module)

    cond do
      String.starts_with?(name, "Elixir.Hologram.Test.") -> true
      String.starts_with?(name, "Elixir.Hologram.") -> false
      hologram_impl?(module, lib_dirs.hologram, module_info_plt) -> false
      true -> not loaded_from?(module, lib_dirs.elixir)
    end
  end

  # Whether the module is an implementation Hologram ships for one of its own types, like
  # Inspect.Hologram.Entity.Metadata, whose name starts with the protocol's. One an app writes for
  # such a type is the app's code, and lives in the app's build dir.
  defp hologram_impl?(module, hologram_lib_dir, module_info_plt) do
    type_name =
      module
      |> implementation_type(module_info_plt)
      |> Atom.to_string()

    String.starts_with?(type_name, "Elixir.Hologram.") and
      not String.starts_with?(type_name, "Elixir.Hologram.Test.") and
      loaded_from?(module, hologram_lib_dir)
  end

  # The function that tells which modules get library IR (see build_missing_module_defs!/3), of the ones
  # with these consolidated beams. A protocol is told by its consolidated beam, not by :code.which/1, since
  # after the code reloader's purge it stays loaded from its own beam (see resolve_beam_source/3).
  #
  # Elixir's and Hologram's own modules are told by where their code is, not by their name: an app or an
  # extension can name a module Hologram.Foo, and only a module compiled before the app can't hold a struct
  # of the app's entity types (see CallGraph.list_struct_dependents/4).
  defp library_module_checker(module_info_plt, consolidated_beams) do
    if module_info_plt == nil do
      fn _module -> false end
    else
      lib_dirs = lib_dirs()

      fn module ->
        PLT.member?(module_info_plt, module) and not is_map_key(consolidated_beams, module) and
          not test_fixture?(module) and
          (loaded_from?(module, lib_dirs.elixir) or loaded_from?(module, lib_dirs.hologram))
      end
    end
  end

  # Whether the module is one of Hologram's test fixtures, which stand in for an app's modules but live in
  # Hologram's build dir, or an implementation for one, whose name starts with the protocol's.
  defp test_fixture?(module) do
    module
    |> Atom.to_string()
    |> String.contains?(".Hologram.Test.")
  end

  defp lib_dirs do
    hologram_lib_dir =
      :hologram
      |> :code.lib_dir()
      |> to_string()

    %{elixir: elixir_lib_dir(), hologram: hologram_lib_dir <> "/"}
  end

  # The directory Elixir's own applications are installed under, elixir, eex, ex_unit, iex, logger
  # and mix side by side.
  defp elixir_lib_dir do
    :elixir
    |> :code.lib_dir()
    |> to_string()
    |> Path.dirname()
  end

  # A function the compiler generates into a module, named like __relationships__ or __schema__.
  defp generated?(function) do
    name = Atom.to_string(function)

    String.starts_with?(name, "__") and String.ends_with?(name, "__")
  end

  defp loaded_from?(module, dir) do
    case beam_path(module) do
      path when is_list(path) ->
        path
        |> to_string()
        |> String.starts_with?(dir)

      _missing ->
        false
    end
  end

  # Where the module's BEAM file is, for a cover-compiled module too, which :code.which/1 gives no
  # path for.
  defp beam_path(module) do
    case :code.which(module) do
      :cover_compiled -> :code.where_is_file(~c"#{module}.beam")
      path -> path
    end
  end

  # The type of what a clause's name reads, for spelling the values it is compared with: an
  # attribute's, a derived field's declared one, or an entity id for a reference field - the
  # fallback the query stages make. An outer name is read on the row that many levels out, a path on
  # the row the path leads to.
  defp name_type({:outer, levels, name}, types) do
    name_type(name, [Enum.at(types, levels)])
  end

  defp name_type(path, [entity_type | _types_above]) when is_list(path) do
    {relationship_names, [name]} = Enum.split(path, -1)

    name_type(name, [Entity.path_target(entity_type, relationship_names)])
  end

  defp name_type(name, [entity_type | _types_above]) do
    declaration =
      entity_type.__attributes__()
      |> Enum.concat(entity_type.__system_attributes__())
      |> Enum.concat(entity_type.__derived__())
      |> List.keyfind(name, 0)

    case declaration do
      {_name, type, _opts} when is_atom(type) -> type
      _other -> :id
    end
  end

  # The components among the given modules, as the module info PLT records them: a module it does
  # not hold (an Erlang module, a dependency's) is no component of the build.
  defp reached_components(modules, module_info_plt) do
    Enum.filter(modules, fn module ->
      match?({:ok, %{component?: true}}, PLT.get(module_info_plt, module))
    end)
  end

  # Without a waiting graph a page holds every copy of its functions.
  defp page_copy_mfas(_mfas, mfa_sets, nil), do: mfa_sets.copy_mfas

  defp page_copy_mfas(mfas, mfa_sets, waiting_graph) do
    list_page_copy_mfas(mfas, mfa_sets, waiting_graph)
  end

  # The given compiled module with the implementations to prune from its dispatcher, none when it
  # isn't a protocol. A module with an Erlang name has none either: Elixir consolidates no protocol
  # with such a name, so its dispatcher names no implementation.
  #
  # The exported dispatch functions of a protocol that the bundle doesn't list are in another
  # bundle, with the implementations that one ships. They are returned as the external functions,
  # none for any other module, so that they're called through the module proxy and don't replace the
  # other bundle's. Without impl_for/1 nothing is pruned: the Erlang compiler works out what a
  # pruned dispatcher can return and hard-codes it in the functions that call it.
  defp prepare_dispatch({module, source, functions}, reachable_modules, module_info_plt) do
    if Reflection.alias?(module) and Reflection.protocol?(module, module_info_plt) do
      external = MapSet.new([impl_for: 1, impl_for!: 1] -- functions)

      dropped_impls =
        if {:impl_for, 1} in functions,
          do: dropped_protocol_impls(module, reachable_modules, module_info_plt),
          else: MapSet.new()

      {module, source, functions, external, dropped_impls}
    else
      {module, source, functions, MapSet.new(), MapSet.new()}
    end
  end

  # A page module defines no props, so it never reads anything from the context through one. What
  # this decides also puts the user type among the synced types (see `build_sync_constants/3`).
  defp reads_session_user?(module) do
    Reflection.has_function?(module, :__props__, 0) and
      Enum.any?(module.__props__(), fn {_name, _type, opts} ->
        opts[:from_context] == {Hologram, :user}
      end)
  end

  # The registration statements of the clause heads of every function in the given definition of the
  # module, sorted by function.
  defp render_clause_heads(module, module_def) do
    module_name = Reflection.module_name(module)

    module_def
    |> IR.aggregate_module_funs()
    |> Enum.map(fn {{name, arity}, {visibility, clauses}} ->
      ClauseHeadEncoder.encode_elixir_function_clause_heads(
        module_name,
        name,
        arity,
        visibility,
        clauses,
        %Context{module: module}
      )
    end)
  end

  # The clause heads of the given functions of a module compiled from its BEAM file, one statement
  # per function, from the module's IR. The compiled code has no clauses, so without the heads an
  # error it raises has no attempted clauses to report. Only an Elixir module has IR. With client
  # stacktraces off the errors report none, so nothing is rendered. A protocol's dispatcher heads name
  # none of the given dropped implementations, like its compiled code.
  defp render_compiled_clause_heads(module, functions, dropped_impls, ir_plt) do
    with true <- Reflection.alias?(module) and Hologram.client_stacktraces?(),
         %IR.ModuleDefinition{} = module_def <- CallGraph.beam_module_def(ir_plt, module) do
      functions = MapSet.new(functions)

      function_defs =
        Enum.filter(module_def.body.expressions, fn
          %IR.FunctionDefinition{name: name, arity: arity} = function_def ->
            MapSet.member?(functions, {name, arity}) and
              keep_protocol_dispatcher_function_def?(function_def, dropped_impls)

          _expression ->
            false
        end)

      render_clause_heads(module, %{module_def | body: %IR.Block{expressions: function_defs}})
    else
      _no_heads -> []
    end
  end

  # The JS of the given functions of an Erlang module and the local functions they call, compiled
  # from the module's BEAM file, with the module's native records, the ones in the given async set
  # compiled in waiting mode, the ones in the given pausable set in pausable mode and the ones in the
  # given copy set, the bundle's, followed by their waiting copies.
  # An Elixir module's code is followed by the clause heads of the given functions (see
  # render_compiled_clause_heads/4).
  # A build passes a PLT to keep the read BEAM files and the JS in, since many bundles hold the same
  # functions. A protocol's dispatcher names no implementation among the given dropped ones, which
  # differ from bundle to bundle, so they are a part of the keys. The functions of the module in the
  # copy set differ from page to page (see list_page_copy_mfas/3), so they're in the JS's key too. The
  # external functions follow from the listed ones (see prepare_dispatch/3), which are in that key. The
  # other MFA sets and the client stacktraces option aren't, because they're fixed for one build, the
  # PLT's lifetime. Returns the JS with the names it needs declared before it (see SharedNames.extract/1).
  defp render_compiled_erlang_module(
         {module, source, functions, external, dropped_impls},
         ir_plt,
         mfa_sets,
         module_copy_mfas,
         compiled_erlang_plt
       ) do
    dropped_key = Enum.sort(dropped_impls)
    js_key = {:js, module, Enum.sort(functions), dropped_key, Enum.sort(module_copy_mfas)}

    fetch_or_put(compiled_erlang_plt, js_key, fn ->
      clause_heads = render_compiled_clause_heads(module, functions, dropped_impls, ir_plt)

      compiled_erlang_plt
      |> fetch_or_put({:beam_file, module, dropped_key}, fn ->
        source.beam_path
        |> File.read!()
        |> CompiledErlang.beam_file(dropped_impls)
      end)
      |> Bytecode.compile(Bytecode.families(),
        async_mfas: mfa_sets.async_mfas,
        copy_mfas: MapSet.new(module_copy_mfas),
        external: external,
        functions: MapSet.new(functions),
        pausable_mfas: mfa_sets.pausable_mfas,
        server_only_mfas: mfa_sets.server_only_mfas,
        skip: source.skipped,
        stacktraces?: Hologram.client_stacktraces?()
      )
      |> String.trim_trailing()
      |> SharedNames.extract()
      |> then(fn {js, names} -> {Enum.join([js | clause_heads], "\n"), names} end)
    end)
  end

  # A raise reports the arity the function was defined with, which a default
  # argument makes differ from the arity the port replaces - Task.await/1 is
  # ported, but its clause is await/2 - so every arity is registered. Only those
  # of the given visibility are, since a private function can share the name of
  # a ported one and have many clauses, like Inspect.Algebra.format/4.
  defp render_manually_ported_clause_heads(ir_plt, module, function, visibility) do
    case CallGraph.beam_module_def(ir_plt, module) do
      %IR.ModuleDefinition{} = module_def ->
        function_defs =
          Enum.filter(
            module_def.body.expressions,
            &match?(%IR.FunctionDefinition{name: ^function, visibility: ^visibility}, &1)
          )

        render_clause_heads(module, %{module_def | body: %IR.Block{expressions: function_defs}})

      nil ->
        []
    end
  end

  defp render_module_metadata_registration(mfas, ir_plt, module_metadata) do
    mfas
    |> filter_elixir_mfas(ir_plt)
    |> Enum.map(fn {module, _function, _arity} -> module end)
    |> Enum.uniq()
    |> JsCode.encode_module_metadata_registration(module_metadata)
  end

  # A port that calls callbacks has an async version too, which waiting code calls, so it's
  # rendered right after the port wherever the port is.
  defp render_not_compiled_erlang_functions(mfas, erlang_js_dir) do
    async_ported_mfas = MapSet.new(CallGraph.async_ported_erlang_mfas())

    TaskUtils.map_concurrently(mfas, fn {module, function, arity} = mfa ->
      function_def = JsCode.encode_erlang_function(module, function, arity, erlang_js_dir)

      if MapSet.member?(async_ported_mfas, mfa) do
        async_function_def =
          JsCode.encode_async_erlang_function(module, function, arity, erlang_js_dir)

        function_def <> "\n\n" <> async_function_def
      else
        function_def
      end
    end)
  end

  # A regex the server sends is run by the engine, whatever else its type needs, and can use any
  # Unicode property.
  defp put_regex_digests(digests_by_key) do
    case Enum.flat_map([:regex_engine, :regex_unicode], &Map.get(digests_by_key, &1, [])) do
      [] ->
        digests_by_key

      script_digests ->
        Map.update(
          digests_by_key,
          Regex,
          Enum.sort(script_digests),
          &merge_digests(&1, script_digests)
        )
    end
  end

  # Adds the digest of the chunk with the regex Unicode data that the regex scripts among the given
  # digests need: all of the data for the compiler, else the used properties' for the engine.
  defp put_regex_unicode_digests(digests, digests_by_key) do
    has_script? = fn script ->
      digests_by_key
      |> Map.get(script, [])
      |> Enum.any?(&(&1 in digests))
    end

    cond do
      has_script?.(:regex_compiler) or has_script?.(:regex_unicode) ->
        merge_digests(digests, Map.get(digests_by_key, :regex_unicode, []))

      has_script?.(:regex_engine) ->
        merge_digests(digests, Map.get(digests_by_key, :regex_used_unicode, []))

      true ->
        digests
    end
  end

  # Gives each type and exception callback the digests of the scripts it needs besides its own chunks,
  # like the regex engine's. Only for the ones with a chunk: one whose chunk is not built yet has no entry.
  defp put_script_digests(digests_by_key, scripts_by_key) do
    scripts_by_key
    |> Enum.filter(fn {key, _scripts} -> Map.has_key?(digests_by_key, key) end)
    |> Enum.reduce(digests_by_key, fn {key, scripts}, acc ->
      script_digests = Enum.flat_map(scripts, &Map.get(digests_by_key, &1, []))
      Map.update!(acc, key, &merge_digests(&1, script_digests))
    end)
  end

  # The script sets the given field of the runtime's ERTS class.
  defp render_regex_unicode_script(erts_field, unassigned_literal, regex_literal, js_dir) do
    defs =
      render_block("""
      ERTS.#{erts_field} = new RegexUnicode({unassigned:#{unassigned_literal},regex:#{regex_literal}});
      """)

    """
    "use strict";

    import RegexUnicode from "#{js_dir}/erts/unicode/regex_unicode.mjs";

    #{render_script_announcement(defs)}\
    """
  end

  # The end of the runtime script. In a build with the worker pool the script runs in the pool's workers
  # too, which have no document. Starting the worker must stay the last thing the script does there: an
  # error thrown after it would make the pool give up a worker that could run.
  defp render_runtime_start(true) do
    """
    if (globalThis.document === undefined) {
      WorkerPool.runtime.run(Hologram.dataLayer);
    } else {
      Hologram.run();

      console.debug("Hologram: runtime script executed in", PerformanceTimer.diff(startTime));
    }\
    """
  end

  defp render_runtime_start(false) do
    """
    Hologram.run();

    console.debug("Hologram: runtime script executed in", PerformanceTimer.diff(startTime));\
    """
  end

  # The part of a page or chunk script that leaves the script's definitions for the runtime to
  # define, with the script's digest, and announces the script (see assets/js/script_registry.mjs).
  # The digest is read from the file name of the script element running the script: both kinds of
  # file end in a dash, the digest and `.js`. A web worker has no document, so there the digest is
  # undefined and nothing is dispatched: the code that loads the scripts knows which ones ran.
  #
  # The define function is in parentheses, which esbuild keeps, because V8 compiles a parenthesized
  # function while it loads the script. Without them V8 goes through the code twice: it only checks
  # the function at load, and reads it in full when the runtime calls it, right after the load.
  #
  # With a true :shared_page_code? opt the script says that it holds code that pages share (see
  # build_chunk_js/4).
  defp render_script_announcement(defs, opts \\ []) do
    shared_page_code_flag =
      if opts[:shared_page_code?], do: "\n  isSharedPageCode: true,", else: ""

    """
    globalThis.Hologram.pendingScripts ??= [];

    globalThis.Hologram.pendingScripts.push({
      digest: globalThis.document && new URL(document.currentScript.src).pathname.match(/-([^-]+)\\.js$/)[1],#{shared_page_code_flag}
      define: ((deps) => {
        #{render_script_deps(4)}#{defs}
      }),
    });

    globalThis.document?.dispatchEvent(new CustomEvent("hologram:scriptLoaded"));\
    """
  end

  # The statement a script's define function takes the runtime's classes from its deps with, its
  # lines after the first indented by the given number of spaces: the first one goes where the
  # caller puts it.
  defp render_script_deps(indent) do
    padding = String.duplicate(" ", indent)

    names = Enum.map_join(@script_deps, fn name -> "#{padding}  #{name},\n" end)

    String.trim_leading("#{padding}const {\n#{names}#{padding}} = deps;")
  end

  # What a script holding the given MFAs is made of besides its wrapper: the import statements of
  # the JavaScript its modules bind (none for the modules whose bindings the runtime script
  # registers, the `runtime_js_binding_modules:` opt), and the definitions, each a block of its
  # own: the modules' stack trace metadata, the field names of the struct types (none with a false
  # `struct_fields?:` opt), the JS bindings (only the ones not registered yet with a true
  # `keep_js_bindings?:` opt) and the functions.
  defp render_script_parts(mfas, ir_plt, mfa_sets, opts) do
    runtime_js_binding_modules = Keyword.get(opts, :runtime_js_binding_modules, MapSet.new())

    %{imports: imports, bindings: bindings} =
      aggregate_js_imports(mfas, ir_plt, opts[:module_info_plt], runtime_js_binding_modules)

    import_statements =
      imports
      |> render_js_import_statements()
      |> render_block()

    js_bindings_registration_call =
      bindings
      |> render_js_bindings_registration_call(Keyword.get(opts, :keep_js_bindings?, false))
      |> render_block()

    copy_mfas = Keyword.get(opts, :copy_mfas, mfa_sets.copy_mfas)

    function_defs =
      render_function_defs(mfas, ir_plt, mfa_sets, copy_mfas, opts)

    module_metadata_registration =
      mfas
      |> render_module_metadata_registration(ir_plt, opts[:module_metadata])
      |> render_block()

    struct_fields_registration =
      if Keyword.get(opts, :struct_fields?, true) do
        mfas
        |> render_struct_fields_registration()
        |> render_block()
      else
        ""
      end

    %{
      defs:
        module_metadata_registration <>
          struct_fields_registration <> js_bindings_registration_call <> function_defs,
      import_statements: import_statements
    }
  end

  # Registers the types whose __struct__/0 is among the given MFAs, and the other given ones.
  defp render_struct_fields_registration(mfas, other_struct_modules \\ []) do
    defined_modules = for {module, :__struct__, 0} <- mfas, do: module

    (defined_modules ++ other_struct_modules)
    |> Enum.uniq()
    |> JsCode.encode_struct_fields_registration()
  end

  # Spelled as the model's keys are, the way a query term names its entity type.
  defp render_user_entity(nil), do: "null"

  defp render_user_entity(user_entity) do
    user_entity
    |> Codec.encode_enum_value()
    |> Jason.encode!()
  end

  # The given compiled modules are the ones list_compiled_erlang_modules/2 lists for the given MFAs.
  # Their functions are rendered after the others, by module, the ones in the async set as async
  # functions, the ones in the pausable set as pausable functions and the ones in the copy set with
  # their waiting copies. One block before the compiled modules declares the names they share.
  defp render_erlang_function_defs(
         erlang_mfas,
         compiled_modules,
         reachable_modules,
         ir_plt,
         mfa_sets,
         opts
       ) do
    # Read here, so that the tasks below don't each copy all the options.
    compiled_erlang_plt = opts[:compiled_erlang_plt]

    erlang_js_dir =
      opts
      |> Keyword.fetch!(:js_dir)
      |> Path.join("erlang")

    compiled_mfas =
      for {module, _source, functions} <- compiled_modules,
          {function, arity} <- functions,
          into: MapSet.new(),
          do: {module, function, arity}

    other_defs =
      erlang_mfas
      |> filter_not_compiled_mfas(compiled_mfas, opts[:erlang_info_plt], erlang_js_dir)
      |> render_not_compiled_erlang_functions(erlang_js_dir)

    copy_mfas_by_module =
      Enum.group_by(mfa_sets.copy_mfas, fn {module, _function, _arity} -> module end)

    {compiled_defs, names} =
      compiled_modules
      |> Enum.map(fn {module, _source, _functions} = compiled_module ->
        {prepare_dispatch(compiled_module, reachable_modules, opts[:module_info_plt]),
         Map.get(copy_mfas_by_module, module, [])}
      end)
      |> TaskUtils.map_concurrently(fn {compiled_module, module_copy_mfas} ->
        render_compiled_erlang_module(
          compiled_module,
          ir_plt,
          mfa_sets,
          module_copy_mfas,
          compiled_erlang_plt
        )
      end)
      |> Enum.unzip()

    declarations =
      names
      |> Enum.reduce(MapSet.new(), &MapSet.union/2)
      |> SharedNames.declarations_js()

    declaration_defs = if declarations == "", do: [], else: [declarations]

    Enum.join(other_defs ++ declaration_defs ++ compiled_defs, "\n\n")
  end

  # The definitions of the functions among the given MFAs, all of them compiled from BEAM files but the
  # hand ports and the stubs. The given copy MFAs are the bundle's (see list_page_copy_mfas/3). A
  # protocol's dispatcher names the implementations among the `reach_mfas:` opt, which the bundle's
  # page can get from another script, or among the given MFAs without it.
  defp render_function_defs(mfas, ir_plt, mfa_sets, copy_mfas, opts) do
    erlang_info_plt = Keyword.fetch!(opts, :erlang_info_plt)
    compiled_modules = list_compiled_erlang_modules(mfas, erlang_info_plt)

    reachable_modules =
      case opts[:reach_mfas] do
        nil ->
          list_shipped_elixir_modules(mfas, compiled_modules, ir_plt)

        reach_mfas ->
          reach_compiled_modules = list_compiled_erlang_modules(reach_mfas, erlang_info_plt)
          list_shipped_elixir_modules(reach_mfas, reach_compiled_modules, ir_plt)
      end

    mfas
    |> render_erlang_function_defs(
      compiled_modules,
      reachable_modules,
      ir_plt,
      %{mfa_sets | copy_mfas: copy_mfas},
      opts
    )
    |> render_block()
  end

  defp render_error_stubs(error_stubs) do
    entries =
      Enum.map_join(error_stubs, ", ", fn {module, keys} ->
        "#{Jason.encode!(module)}: #{Jason.encode!(keys)}"
      end)

    "ErrorCode.defineStubs({#{entries}});"
  end

  defp render_js_bindings_registration_call(bindings, keep_existing? \\ false)

  defp render_js_bindings_registration_call(bindings, _keep_existing?) when bindings == %{},
    do: ""

  defp render_js_bindings_registration_call(bindings, keep_existing?) do
    modules_arg =
      bindings
      |> Enum.sort()
      |> Enum.map_join(", ", fn {module, module_bindings} ->
        module_name = Reflection.module_name(module)

        entries =
          module_bindings
          |> Enum.sort()
          |> Enum.map_join(", ", fn {as, alias} -> ~s'"#{as}": #{alias}' end)

        "#{JsCode.encode_as_string(module_name)}: {#{entries}}"
      end)

    keep_existing_arg = if keep_existing?, do: ", true", else: ""

    ~s'Interpreter.registerJsBindings({#{modules_arg}}#{keep_existing_arg});'
  end

  defp render_js_import_statements(imports) do
    Enum.map_join(imports, "\n", fn %{from: from, export: export, alias: alias} ->
      ~s'import { #{export} as #{alias} } from "#{from}";'
    end)
  end

  # A module with a consolidated beam is read from it, whatever the VM has loaded, see
  # Hologram.Reflection.list_consolidated_beams/0 for which beams those are.
  # The compile Phoenix's reloader runs takes the consolidated directory off the code path and
  # purges its modules, a protocol the compiler calls in that window is loaded from its own beam
  # again and stays so, and :code.which/1 then names that beam: another digest, mtime and size
  # than the consolidated beam every other compile reads, so every page reaching the protocol
  # would be rebuilt. A cover-compiled module is read from the beam its object code names, and a
  # module recompiled in memory, which :code.which/1 names no beam for, from its beam in the code
  # path, as CompiledErlang.info/3 reads it.
  defp resolve_beam_source(module, consolidated_beams, umbrella?) do
    consolidated_beams[module] || resolve_beam_source(module, umbrella?)
  end

  # In umbrella projects a module can stay loaded from a consolidated protocol
  # beam that Phoenix's code reloader has purged: the reloader compiles with
  # --purge-consolidation-path-if-stale, which deletes the umbrella root
  # consolidated dir while :code.which/1 keeps pointing into it. The beam source
  # is therefore resolved through Reflection.beam_source/1, which falls back to
  # the module's object code. Single-app projects never hit that state, so they
  # resolve through a plain :code.which/1 lookup with no per-module overhead.
  # Note that this is NOT fixed by the Phoenix > 1.8.9 code reloader rework
  # (phoenixframework/phoenix#6753) - the purge flag is still passed after it.
  # TODO: Remove the umbrella branch once upstream stops leaving loaded modules
  # pointing at purged consolidated beams. That means this function,
  # Reflection.beam_source/1 and Reflection.umbrella?/0 (if nothing else uses
  # them by then), plus unwinding the umbrella? flag threaded through
  # put_module_defs!/4, build_module_info_plt!/3, query_shapes_by_module/2 and
  # rebuild_module_info_plt_entry!/6 - resolve_beam_source/3 stays, with
  # the lookup of the single-app clause below as its fallback, the cases for a
  # cover-compiled module and one recompiled in memory included.
  defp resolve_beam_source(module, true), do: Reflection.beam_source(module)

  defp resolve_beam_source(module, false) do
    case :code.which(module) do
      :non_existing -> nil
      :cover_compiled -> cover_compiled_beam_path(module)
      [] -> CompiledErlang.beam_path(module)
      beam_path -> beam_path
    end
  end

  # The previous entry is trusted only when the beam file looks untouched (same mtime and size) and was
  # written at least a second before the previous dump: mtimes have whole-second resolution, so a beam
  # rewritten during the dump's own second could match on both and still differ. A beam that came as a
  # binary (see resolve_beam_source/2) has no file to stat and is always read, as is everything when
  # there is no previous dump.
  defp reusable_module_info(module, beam_path, old_plt, dumped_at)
       when is_list(beam_path) and is_integer(dumped_at) do
    with {:ok, %{mtime: mtime, size: size} = info} when is_integer(mtime) <-
           PLT.get(old_plt, module),
         {:ok, %File.Stat{mtime: ^mtime, size: ^size}} when mtime <= dumped_at - 1 <-
           File.stat(beam_path, time: :posix),
         true <- current_module_info?(info) do
      info
    else
      _fallback -> nil
    end
  end

  defp reusable_module_info(_module, _beam_source, _old_plt, _dumped_at), do: nil

  # Runs esbuild for the given entry points (see esbuild_args/2), and returns the time it was
  # started at, in seconds: a file whose mtime is not older than that may have been written after
  # esbuild read it (see list_bundle_js_inputs/3). Raises when esbuild fails, naming what it was
  # run for with the given subject.
  # sobelow_skip ["CI.System"]
  defp run_esbuild!(entry_args, output_dir, subject, opts) do
    # Both the workspace root's and the OTP app's assets/node_modules go on
    # NODE_PATH (identical in single-app projects, hence deduplicated).
    # Non-existent dirs are silently ignored by esbuild.
    node_path =
      [Reflection.root_dir(), Reflection.otp_app_dir()]
      |> Enum.uniq()
      |> Enum.map_join(
        PathUtils.env_path_separator(),
        &Path.join([&1, "assets", "node_modules"])
      )

    esbuild_opts = [
      env: [{"NODE_PATH", node_path}],
      parallelism: true
    ]

    started_at = System.os_time(:second)

    {_exit_msg, exit_status} =
      SystemUtils.cmd_cross_platform(
        opts[:esbuild_bin_path],
        esbuild_args(entry_args, output_dir),
        esbuild_opts
      )

    if exit_status != 0 do
      raise RuntimeError,
        message:
          "esbuild bundler failed for #{subject} (probably there were JavaScript syntax errors)"
    end

    started_at
  end

  defp carried_names_description([]), do: "no allow line in this build carries a name"

  defp carried_names_description([name]),
    do: "the name this build's allow lines carry is #{inspect(name)}"

  defp carried_names_description(names),
    do: "the names this build's allow lines carry are #{spoken_names(names)}"

  defp declared_roles_description([]), do: "no entity type declares a role"

  defp declared_roles_description(role_names) do
    "declared roles are: #{Enum.map_join(role_names, ", ", &inspect/1)}"
  end

  defp put_impl_read(read, reach) do
    %{
      reach
      | atoms: MapSet.union(reach.atoms, read.atoms),
        checks_permissions?: reach.checks_permissions? or read.checks_permissions?,
        modules: MapSet.union(reach.modules, read.names),
        query_chains: Enum.uniq(reach.query_chains ++ read.query_chains),
        reads_session_user?: reach.reads_session_user? or read.reads_session_user?
    }
  end

  defp put_page_user_type(entity_types, user_entity, %{reads_session_user?: true})
       when user_entity != nil do
    MapSet.put(entity_types, user_entity)
  end

  defp put_page_user_type(entity_types, _user_entity, _reach), do: entity_types

  defp put_session_user_type(entity_types, nil, _reach_by_page), do: entity_types

  defp put_session_user_type(entity_types, user_entity, reach_by_page) do
    if Enum.any?(reach_by_page, fn {_page_module, reach} -> reach.reads_session_user? end) do
      MapSet.put(entity_types, user_entity)
    else
      entity_types
    end
  end

  defp server_only_mfa_message(page_module, {module, function, arity}) do
    "page #{inspect(page_module)} reaches #{inspect(module)}.#{function}/#{arity} in its client " <>
      "code - the SQL surface runs only on the server, so the browser could not answer it. Call " <>
      "it from a command or a job instead, and send the client what it needs through an action."
  end

  # ":a", ":a and :b", ":a, :b and :c" - the spoken form, for a message listing a few names
  defp spoken_names([name]), do: inspect(name)

  defp spoken_names(names) do
    {init, [last]} = Enum.split(names, -1)

    "#{Enum.map_join(init, ", ", &inspect/1)} and #{inspect(last)}"
  end

  defp validate_operation_ask!(%{operation: {:dynamic}}, _declared), do: :ok

  defp validate_operation_ask!(%{operation: operation} = ask, declared)
       when is_atom(operation) do
    if operation in declared.vocabulary do
      :ok
    else
      raise Hologram.CompileError,
        message:
          "unknown operation #{inspect(operation)} in #{ask_location(ask)} - it is neither a framework operation nor a name an allow line carries; #{carried_names_description(declared.carried_names)}"
    end
  end

  # The two names a role tuple may carry - Policy's own @role_operations, which a per-type check
  # there reads and this build-wide one mirrors.
  defp validate_operation_ask!(
         %{operation: {name, role_name} = operation} = ask,
         %{role_names: role_names}
       )
       when name in [:grant_role, :revoke_role] do
    if role_name in role_names do
      :ok
    else
      raise Hologram.CompileError,
        message:
          "unknown role #{inspect(role_name)} in #{inspect(operation)} in #{ask_location(ask)} - #{declared_roles_description(role_names)}"
    end
  end

  defp validate_operation_ask!(%{operation: {:update, []} = operation} = ask, _declared) do
    raise Hologram.CompileError,
      message:
        "unknown operation #{inspect(operation)} in #{ask_location(ask)} - {:update, fields} names at least one field"
  end

  defp validate_operation_ask!(
         %{operation: {:update, field_names} = operation} = ask,
         %{field_names: declared_field_names}
       )
       when is_atom(field_names) or is_list(field_names) do
    # Not List.wrap/1 or Enum.find/2: both take a field named nil for no field at all, while the
    # run-time check judges it like any other name.
    field_names = if is_list(field_names), do: field_names, else: [field_names]

    case Enum.reject(field_names, &MapSet.member?(declared_field_names, &1)) do
      [] ->
        :ok

      [field_name | _later_names] ->
        raise Hologram.CompileError,
          message:
            "unknown field #{inspect(field_name)} in #{inspect(operation)} in #{ask_location(ask)} - no entity type has a field an update sets by that name"
    end
  end

  defp validate_operation_ask!(%{operation: operation} = ask, _declared) do
    raise Hologram.CompileError,
      message:
        "unknown operation #{inspect(operation)} in #{ask_location(ask)} - the operation tuples are {:grant_role, role}, {:revoke_role, role}, {:update, field} and {:update, fields}"
  end

  defp template_ref_components({:component, module}), do: [module]

  defp template_ref_components({:ref, _name, _part_count}), do: []

  defp template_ref_components({:loop, body}), do: template_ref_components(body)

  defp template_ref_components({_kind, parts}),
    do: Enum.flat_map(parts, &template_ref_components/1)

  # Tells whether the parsed regex starts with (*UCP), also after other start options.
  defp ucp_start_option?({:concatenation, items}),
    do: Enum.any?(items, &match?({:start_option, "UCP", _value}, &1))

  defp ucp_start_option?(_ast), do: false

  # Whether the module is an Elixir-named one that the graph's module info PLT doesn't hold, like an
  # ignored module or an Erlang module with such a name. A graph without that PLT can't tell.
  defp unlisted_module?(%{module_info_plt: nil}, _module), do: false

  defp unlisted_module?(%{module_info_plt: module_info_plt}, module),
    do: Reflection.alias?(module) and not PLT.member?(module_info_plt, module)

  defp validate_atom_ref(name, occurrences, root_label) do
    # A loop in a branch that doesn't count still repeats the ref whenever that branch renders.
    case {Enum.find(occurrences, & &1.loop), Enum.filter(occurrences, & &1.counted?)} do
      {nil, [first, second | _rest]} ->
        hint =
          if separate_blocks?(first, second) do
            " - two {%if} blocks can both render, so elements that take turns go in the branches of one {%if} and {%else}"
          else
            ""
          end

        places =
          if ref_place(first) == ref_place(second) do
            "both #{ref_place(first)}"
          else
            "one #{ref_place(first)} and one #{ref_place(second)}"
          end

        raise Hologram.CompileError,
          message:
            "the ref #{inspect(name)} would name two elements in #{root_label}, #{places} - " <>
              "#{atom_ref_advice(name)}#{hint}"

      {nil, _occurrences} ->
        :ok

      {occurrence, _occurrences} ->
        raise Hologram.CompileError,
          message:
            "the ref #{inspect(name)}, #{ref_place(occurrence)}, would name an element " <>
              "#{ref_loop_text(occurrence.loop)} - #{atom_ref_advice(name)}"
    end
  end

  # The first status named twice, codes before :any, so the message doesn't depend on the order the
  # pages are given in.
  defp validate_error_statuses(error_statuses_by_page) do
    named_statuses =
      for {page_module, error_statuses} <- Enum.sort(error_statuses_by_page),
          status <- List.wrap(error_statuses) do
        {status, page_module}
      end

    named_statuses
    |> Enum.group_by(
      fn {status, _page_module} -> status end,
      fn {_status, page_module} -> page_module end
    )
    |> Enum.sort()
    |> Enum.each(fn
      {_status, [_page_module]} ->
        :ok

      {status, duplicates} ->
        module_names = Enum.map_join(duplicates, " and ", &"'#{Reflection.module_name(&1)}'")

        raise Hologram.CompileError,
          message:
            "error pages #{module_names} name the same status: #{inspect(status)} (leave it in only one of them to fix it)"
    end)
  end

  defp validate_module_prop_usages(module, ir) do
    usages =
      ir
      |> template_ir()
      |> list_component_usages()

    Enum.each(usages, &validate_prop_usage(&1, module))

    usages
  end

  # Only the template's own DOM is validated. A component node is an ordinary 4-tuple, so code
  # elsewhere in the module - a helper building DOM by hand, a fixture - can hold one without any
  # template rendering it, and validating those would fail a build over a component nobody uses.
  defp template_ir(%IR.ModuleDefinition{body: %IR.Block{expressions: expressions}}) do
    Enum.find(expressions, &match?(%IR.FunctionDefinition{name: :template, arity: 0}, &1))
  end

  defp template_ir(_ir), do: nil

  # A spread decides only whether a prop is present, so it blocks the required check and nothing
  # else. A value written at the usage is judged either way: being overridden by a later spread
  # doesn't make an invalid literal valid, it just makes it dead as well as wrong.
  defp validate_page_layout(page_module, nil) do
    if !Reflection.has_function?(page_module, :__layout_module__, 0) do
      module_name = Reflection.module_name(page_module)

      raise Hologram.CompileError,
        message:
          "page '#{module_name}' doesn't have a layout module specified (use the layout/1 macro to fix it)"
    end
  end

  defp validate_page_layout(_page_module, _layout_module), do: :ok

  # A route the module info PLT does not hold is either missing or built at runtime; only the second
  # can be asked from the page.
  defp validate_page_route(page_module, nil) do
    if !Reflection.has_function?(page_module, :__route__, 0) do
      module_name = Reflection.module_name(page_module)

      raise Hologram.CompileError,
        message:
          "page '#{module_name}' doesn't have a route specified (use the route/1 macro to fix it)"
    end

    validate_page_route_type(page_module, page_module.__route__())
  end

  defp validate_page_route(page_module, route), do: validate_page_route_type(page_module, route)

  defp validate_page_route_type(page_module, route) when is_binary(route) do
    if route_has_empty_segment?(route) do
      module_name = Reflection.module_name(page_module)

      raise Hologram.CompileError,
        message:
          "page '#{module_name}' has a route with an empty segment: #{inspect(route)} (remove the extra slash to fix it)"
    end

    if route_has_dot_segment?(route) do
      module_name = Reflection.module_name(page_module)

      raise Hologram.CompileError,
        message:
          "page '#{module_name}' has a route with a dot segment: #{inspect(route)} (browsers remove . and .. segments from the path, percent-encoded or not, so the page could never be opened - remove or rename the segment to fix it)"
    end

    :ok
  end

  defp validate_page_route_type(page_module, route) do
    module_name = Reflection.module_name(page_module)

    raise Hologram.CompileError,
      message:
        "page '#{module_name}' has a route that is not a string: #{inspect(route)} (pass a string to the route/1 macro to fix it)"
  end

  # Browsers read "%2e" as a dot here, in either case, so ".%2E" is a ".." segment too.
  defp route_has_dot_segment?(route) do
    route
    |> String.split("/")
    |> Enum.any?(&(String.replace(&1, ~r/%2e/i, ".") in [".", ".."]))
  end

  # The leading slash and one trailing slash are allowed, the same way the router matches request
  # paths.
  defp route_has_empty_segment?(route) do
    after_leading_slash =
      case String.split(route, "/") do
        ["" | rest] -> rest
        segments -> segments
      end

    segments =
      case List.last(after_leading_slash) do
        "" -> List.delete_at(after_leading_slash, -1)
        _last -> after_leading_slash
      end

    "" in segments
  end

  defp validate_prop_usage({component_module, prop_entries, has_spread?}, module) do
    if Reflection.has_function?(component_module, :__props__, 0) do
      validate_required_props(component_module, prop_entries, has_spread?, module)

      # Matched rather than iterated: both error functions only raise, so a capture of one would be
      # an anonymous function with no local return. Reporting the first violation is what iterating
      # did anyway - the raise ended it.
      case invalid_prop_values(component_module, prop_entries) do
        [] -> :ok
        [violation | _rest] -> component_value_error!(component_module, violation, module)
      end
    end
  end

  defp validate_ref_part_counts(name, [first | _rest] = occurrences, root_label) do
    case Enum.find(occurrences, &(&1.part_count != first.part_count)) do
      nil ->
        :ok

      other ->
        raise Hologram.CompileError,
          message:
            "the ref #{inspect(name)} takes #{parts_text(first.part_count)} after its name #{ref_place(first)}, " <>
              "and #{parts_text(other.part_count)} #{ref_place(other)}, both in #{root_label} - " <>
              "a ref name takes the same number of parts everywhere it can render"
    end
  end

  # A spread could supply any prop, so nothing can be proven missing at a usage carrying one.
  defp validate_required_props(_component_module, _prop_entries, true, _module), do: :ok

  defp validate_required_props(component_module, prop_entries, false, module) do
    prop_names = Enum.map(prop_entries, fn {name, _value} -> name end)

    case missing_required_props(component_module, prop_names) do
      [] -> :ok
      [name | _rest] -> component_usage_error!(component_module, name, module)
    end
  end

  # The first mistake by name, so the message doesn't depend on the order the templates render in:
  # a name used with different numbers of parts, then an atom ref that a loop or a recursion
  # repeats, then one rendered twice.
  defp validate_root_refs(refs, root_label) do
    refs
    |> Enum.group_by(& &1.name)
    |> Enum.sort()
    |> Enum.each(fn {name, occurrences} ->
      validate_ref_part_counts(name, occurrences, root_label)
      validate_atom_ref(name, Enum.filter(occurrences, &(&1.part_count == 0)), root_label)
    end)
  end

  # The copy MFAs the given waiting functions reach in the given waiting graph.
  defp walk_waiting_copies(waiting_mfas, mfa_sets, waiting_graph) do
    waiting_graph
    |> Digraph.reachable(waiting_mfas)
    |> Enum.filter(&MapSet.member?(mfa_sets.copy_mfas, &1))
  end

  # Whether the given map literal pairs spell all the fields of the given module's struct and nothing
  # else.
  defp whole_struct?(data, module) do
    keys = Enum.map(data, fn {key, _value} -> key end)
    fields = Map.keys(module.__struct__())
    field_keys = Enum.map(fields, &%IR.AtomType{value: &1})

    Enum.sort(keys) == Enum.sort(field_keys)
  end

  # Calls the function with a reader of the call graph's graph, shared so that page tasks don't copy it
  # (see CallGraph.with_shared_graph/2), and with a PLT for the server callback analyses the tasks
  # compute, kept for this call.
  defp with_shared_page_walks(call_graph, fun) do
    analyses = PLT.start()

    try do
      CallGraph.with_shared_graph(call_graph, &fun.(&1, analyses))
    after
      PLT.stop(analyses)
    end
  end
end
