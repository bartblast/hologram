defmodule Hologram.Reflection do
  @moduledoc false

  alias Hologram.Commons.PLT
  alias Hologram.Commons.TaskUtils
  alias Hologram.Compiler.OtpBehaviours
  alias Hologram.Compiler.ServerOnlyFunctions

  @beam_info_keys [
    :digest,
    :mtime,
    :size,
    :page?,
    :component?,
    :entity?,
    :policy?,
    :role?,
    :migration?,
    :lazy_entity?,
    :user_entity?,
    :protocol?,
    :protocol_implementation?,
    :struct?,
    :exception?,
    :blame?,
    :ecto_schema?,
    :js_imports?,
    :broadcast_caller?,
    :operation_asker?,
    :source_path,
    :layout_module,
    :route,
    :error_statuses,
    :protocol_functions,
    :implementation_for,
    :implemented_protocol,
    :query_stages?,
    :otp_callbacks,
    :child_spec?,
    :ecto_repo?,
    :server_only_functions,
    :time_zone_database?,
    :log_formatter?,
    :log_handler?
  ]

  # Functions that broadcast action params from arbitrary server code to connected clients.
  # The Component helpers queue a broadcast on the server struct, which the framework
  # flushes after the handler returns - they reach the same audience as the immediate
  # Realtime functions, so their callers are analysed the same way.
  @broadcast_mfas [
    {Hologram.Component, :put_broadcast, 3},
    {Hologram.Component, :put_broadcast, 4},
    {Hologram.Component, :put_broadcast_except, 4},
    {Hologram.Component, :put_broadcast_except, 5},
    {Hologram.Realtime, :broadcast_action, 2},
    {Hologram.Realtime, :broadcast_action, 3},
    {Hologram.Realtime, :broadcast_action_except, 3},
    {Hologram.Realtime, :broadcast_action_except, 4}
  ]

  @before_picture_pending_file_name "before_picture.pending"

  @build_env_file_name "build_env.txt"

  @call_graph_dump_file_name "call_graph.bin"

  @chunk_registry_plt_dump_file_name "chunk_registry.plt"

  @compile_inputs_dump_file_name "compile_inputs.bin"

  @compile_state_dump_file_name "compile_state.bin"

  @compiler_lock_file_name "hologram_compiler.lock"

  @data_layer_pending_file_name "data_layer.pending"

  @data_model_inputs_dump_file_name "data_model_inputs.bin"

  @ignored_modules [Kernel.SpecialForms]

  @max_write_batch_size_file_name "max_write_batch_size.txt"

  @module_info_plt_dump_file_name "module_info.plt"

  # The calls an app spells an entity operation at. Each takes the operation as its second argument.
  @operation_ask_mfas [{Hologram.Auth, :can?, 3}, {Hologram.Auth, :can?, 4}]

  @page_digest_plt_dump_file_name "page_digest.plt"

  @page_types_plt_dump_file_name "page_types.plt"

  @index_needs_plt_dump_file_name "index_needs.plt"

  @queries_plt_dump_file_name "queries.plt"

  @query_stages_attribute :__hologram_query_stages__

  # The callbacks of the Calendar.TimeZoneDatabase behaviour, the functions DateTime calls on a time
  # zone database.
  @time_zone_database_functions [
    time_zone_period_from_utc_iso_days: 2,
    time_zone_periods_from_wall_datetime: 2
  ]

  @doc """
  Determines whether the given term is an alias.

  ## Examples

      iex> alias?(Calendar.ISO)
      true

      iex> alias?(:abc)
      false
  """
  @spec alias?(any) :: boolean
  def alias?(term)

  def alias?(term) when is_atom(term) do
    term
    |> Atom.to_string()
    |> String.starts_with?("Elixir.")
  end

  def alias?(_term), do: false

  @doc """
  Returns what the compiler needs to know about a module, read from its BEAM file in one pass and without
  loading it: a digest of the debug info for change detection, the BEAM file's mtime (posix seconds) and
  size for skipping unchanged files, and whether the module is a Hologram page or component,
  an entity type, a policy, a role, a migration, the user entity type, a protocol, a protocol implementation, a struct,
  an exception or an Ecto schema, and whether it declares JS imports. Each flag is the export table check that the `Reflection` predicate of the same name
  performs after loading the module, read from the file instead - `migration?` the one `list_migrations/0`
  lists modules by. The source path is the `:source` of
  the BEAM's compile info, the value `module.module_info(:compile)[:source]` returns once the module is
  loaded, as a string (nil when the compile info has none).
  A page's layout module and route, an error page's statuses, a protocol's functions, and the target
  and protocol of a protocol implementation are read from the debug info, where `__layout_module__/0`,
  `__route__/0`, `__error_statuses__/0`, `__protocol__(:functions)`, `__impl__(:for)` and
  `__impl__(:protocol)` return them as literals. They are nil for every other kind of module, and nil
  when the function is missing or returns something that is not a literal. An error page has no route.
  `broadcast_caller?` says whether the module calls one of the broadcast functions (see
  `broadcast_mfas/0`), read from the BEAM's import table, which lists every remote function it calls.
  `operation_asker?` says the same of the functions that ask about an entity operation (see
  `operation_ask_mfas/0`).
  `blame?` says whether the module exports `blame/2`, the optional callback of an exception.
  `query_stages?` says whether the module calls a query stage macro, in a function or in a module
  attribute, and has the code to read its queries from: the macros mark the module with a persisted
  attribute (see `query_stages_attribute/0`), and a module compiled without debug info has no code.
  `otp_callbacks` holds the exported functions that the module's OTP behaviours, like `GenServer`, call
  (see `Hologram.Compiler.OtpBehaviours`), and `child_spec?` says whether it exports `child_spec/1`.
  `ecto_repo?` says whether the module is an Ecto repo, and `server_only_functions` holds the exported
  functions that only the server can run (see `Hologram.Compiler.ServerOnlyFunctions`).
  `time_zone_database?` says whether it exports a callback of `Calendar.TimeZoneDatabase`. The declared
  behaviour doesn't matter, since `DateTime` calls the callbacks without checking it.
  `log_formatter?` and `log_handler?` say whether it declares the `:logger_formatter` and the
  `:logger_handler` behaviour.
  The route is recorded as written: a route built at runtime (with interpolation, say) is nil here, and
  `Hologram.Compiler.validate_page_modules/2` checks that every page other than an error page has a route,
  that it is a string, that it has no empty segment (a leading slash and one trailing slash are fine) and
  that it has no "." or ".." segment, percent-encoded or not.
  The digest is taken of the raw `Dbgi` chunk bytes, except for a protocol, where it is taken of the
  decoded term: when Mix consolidates a protocol again, the bytes can change with nothing edited.
  Returns nil when the BEAM is not an Elixir module (no `__info__/1` in its export table, as for an Erlang
  source named `Elixir.Something.erl`). Accepts the BEAM file path or the BEAM binary; with a binary, mtime
  and size are nil.

  ## Examples

      iex> beam_info(~c"/path/to/Elixir.MyPage.beam")
      %{
        digest: 56860599,
        mtime: 1789514623,
        size: 1355821,
        page?: true,
        component?: false,
        entity?: false,
        policy?: false,
        role?: false,
        migration?: false,
        lazy_entity?: false,
        user_entity?: false,
        protocol?: false,
        protocol_implementation?: false,
        struct?: false,
        exception?: false,
        blame?: false,
        ecto_schema?: false,
        js_imports?: false,
        broadcast_caller?: false,
        operation_asker?: false,
        source_path: "/path/to/lib/my_page.ex",
        layout_module: MyLayout,
        route: "/my-page",
        error_statuses: nil,
        protocol_functions: nil,
        implementation_for: nil,
        implemented_protocol: nil,
        query_stages?: false,
        otp_callbacks: [],
        child_spec?: false,
        ecto_repo?: false,
        server_only_functions: [],
        time_zone_database?: false,
        log_formatter?: false,
        log_handler?: false
      }
  """
  # WARNING: a change in what this records about a module needs a bump of the call graph's
  # @dump_version (see the warning in Hologram.Compiler.CallGraph), or a kept module info dump keeps
  # what the previous code recorded for every module whose beam did not change. A new key needs no
  # bump: beam_info_keys/0 makes an entry that lacks it be read again (see
  # Hologram.Compiler.build_module_info_plt!/3).
  # TODO: Narrow the spec back to charlist, and rename the param back to
  # beam_path, when beam_source/1 goes (see the removal note there) - nothing
  # passes a BEAM binary here once the umbrella fallback is gone.
  @spec beam_info(charlist | binary) ::
          %{
            digest: non_neg_integer,
            mtime: non_neg_integer | nil,
            size: non_neg_integer | nil,
            page?: boolean,
            component?: boolean,
            entity?: boolean,
            policy?: boolean,
            role?: boolean,
            migration?: boolean,
            lazy_entity?: boolean,
            user_entity?: boolean,
            protocol?: boolean,
            protocol_implementation?: boolean,
            struct?: boolean,
            exception?: boolean,
            blame?: boolean,
            ecto_schema?: boolean,
            js_imports?: boolean,
            broadcast_caller?: boolean,
            operation_asker?: boolean,
            source_path: String.t() | nil,
            layout_module: module | nil,
            route: term,
            error_statuses: list(pos_integer) | :any | nil,
            protocol_functions: list({atom, arity}) | nil,
            implementation_for: module | nil,
            implemented_protocol: module | nil,
            query_stages?: boolean,
            otp_callbacks: list({atom, arity}),
            child_spec?: boolean,
            ecto_repo?: boolean,
            server_only_functions: list({atom, arity}),
            time_zone_database?: boolean,
            log_formatter?: boolean,
            log_handler?: boolean
          }
          | nil
  def beam_info(beam_source) do
    # The stat comes before the read on purpose. If a writer replaces the file in between, the
    # entry pairs the old mtime and size with the new digest, and the next compile sees the file
    # differ from the entry and reads it again. The other order could pair the new mtime and
    # size with the old digest, and that entry would be reused as long as the file stood still.
    {mtime, size} = beam_mtime_and_size(beam_source)

    {:ok,
     {module,
      [
        {:exports, exports},
        {~c"Dbgi", dbgi_chunk},
        {:compile_info, compile_info},
        {:imports, imports},
        {:attributes, attributes}
      ]}} =
      :beam_lib.chunks(beam_source, [:exports, ~c"Dbgi", :compile_info, :imports, :attributes])

    if {:__info__, 1} in exports do
      page? = {:__is_hologram_page__, 0} in exports
      protocol? = {:__protocol__, 1} in exports
      protocol_implementation? = {:__impl__, 1} in exports
      behaviours = Keyword.get(attributes, :behaviour, [])
      query_stages_marked? = Keyword.has_key?(attributes, @query_stages_attribute)

      # Only the kinds of module that have literals to read, and the ones marked as calling a query
      # stage, get their debug info decoded; a plain module's chunk is hashed as bytes and never
      # decoded.
      debug_info =
        if Enum.any?([page?, protocol?, protocol_implementation?, query_stages_marked?]) do
          decode_debug_info(dbgi_chunk)
        end

      definitions = debug_info_definitions(debug_info)

      # Elixir writes the debug info in an order that depends on when the VM created the atoms, so when
      # Mix consolidates a protocol again, only the bytes can change. The term's hash doesn't depend on
      # that order. Mix writes every other module only when it compiles it, so its bytes are enough.
      digest_source = if protocol?, do: debug_info, else: dbgi_chunk

      %{
        digest: :erlang.phash2(digest_source),
        mtime: mtime,
        size: size,
        page?: page?,
        component?: {:__is_hologram_component__, 0} in exports,
        entity?: {:__is_hologram_entity__, 0} in exports,
        policy?: {:__is_hologram_policy__, 0} in exports,
        role?: {:__is_hologram_role__, 0} in exports,
        migration?: {:__hologram_migration__, 0} in exports,
        lazy_entity?: {:__is_hologram_lazy_entity__, 0} in exports,
        user_entity?: {:__is_hologram_user_entity__, 0} in exports,
        protocol?: protocol?,
        protocol_implementation?: protocol_implementation?,
        struct?: {:__struct__, 0} in exports and {:__struct__, 1} in exports,
        exception?: {:exception, 1} in exports and {:message, 1} in exports,
        blame?: {:blame, 2} in exports,
        ecto_schema?: {:__schema__, 1} in exports and {:__changeset__, 0} in exports,
        js_imports?: {:__js_imports__, 0} in exports,
        broadcast_caller?: Enum.any?(@broadcast_mfas, &(&1 in imports)),
        operation_asker?: Enum.any?(@operation_ask_mfas, &(&1 in imports)),
        source_path: compile_info_source(compile_info),
        layout_module: literal_return(definitions, :__layout_module__, []),
        route: literal_return(definitions, :__route__, []),
        error_statuses: literal_return(definitions, :__error_statuses__, []),
        protocol_functions: literal_return(definitions, :__protocol__, [:functions]),
        implementation_for: literal_return(definitions, :__impl__, [:for]),
        implemented_protocol: literal_return(definitions, :__impl__, [:protocol]),
        query_stages?: query_stages_marked? and definitions != nil,
        otp_callbacks: OtpBehaviours.callbacks(behaviours, exports),
        child_spec?: {:child_spec, 1} in exports,
        ecto_repo?: ServerOnlyFunctions.ecto_repo?(exports, attributes),
        server_only_functions:
          ServerOnlyFunctions.list_module_functions(module, exports, attributes),
        time_zone_database?: Enum.any?(@time_zone_database_functions, &(&1 in exports)),
        log_formatter?: :logger_formatter in behaviours,
        log_handler?: :logger_handler in behaviours
      }
    end
  end

  @doc """
  Returns the keys of a map returned by beam_info/1. A stored entry that lacks one of them was
  written by an older Hologram and has to be read again.
  """
  @spec beam_info_keys() :: [atom, ...]
  def beam_info_keys, do: @beam_info_keys

  # TODO: Remove together with Hologram.Compiler.resolve_beam_source/2 (see the
  # removal note there), consolidated_beam_removed?/1 and object_code/1 included.
  @doc """
  Returns the given module's BEAM code in a form accepted by BeamFile - the beam
  file path in the common case, or the module's object code found in the code
  path when the module was loaded from a consolidated protocol beam that no
  longer exists, or was compiled in memory. Returns nil when the BEAM code can't be located at all.

  The fallback matters during dev-time recompiles: Phoenix's code reloader purges
  stale consolidated protocol beams while the modules stay loaded, with
  `:code.which/1` still pointing at the removed files. Only consolidated beam
  paths are checked for existence (with a raw stat), so the per-module cost on
  regular beams stays a substring scan without any syscall.
  """
  @spec beam_source(module) :: charlist | binary | nil
  def beam_source(module) do
    beam_path = :code.which(module)

    cond do
      not is_list(beam_path) or beam_path == [] ->
        object_code(module)

      consolidated_beam_removed?(beam_path) ->
        object_code(module)

      true ->
        beam_path
    end
  end

  @doc """
  Returns the functions that broadcast action params from server code to connected clients. The
  compiler treats their callers as entry points: a broadcast can reach any connected client, so what
  its caller's code creates and names is app-wide.
  """
  @spec broadcast_mfas() :: [mfa]
  def broadcast_mfas, do: @broadcast_mfas

  @doc """
  Returns the build directory path.
  """
  @spec build_dir() :: String.t()
  def build_dir do
    :hologram
    |> :code.priv_dir()
    |> to_string()
  end

  @doc """
  Returns the name of the file in the build dir that marks the call graph and module info dumps as
  possibly not one before picture: a compile that stopped while writing them left it.
  """
  @spec before_picture_pending_file_name() :: String.t()
  def before_picture_pending_file_name do
    @before_picture_pending_file_name
  end

  @doc """
  Returns the name of the file in the build dir that records the Mix env the app was built in.
  """
  @spec build_env_file_name() :: String.t()
  def build_env_file_name do
    @build_env_file_name
  end

  @doc """
  Returns the path of the dir the compiler writes the bundles to and `Hologram.Router` serves them
  from: the static dir in the build dir. Each build env has a build dir of its own, so a compile in
  one env never touches the bundles another env serves. `Hologram.Router` names the same dir as
  `{:hologram, "priv/static"}`.
  """
  @spec bundles_dir() :: String.t()
  def bundles_dir do
    Path.join(build_dir(), "static")
  end

  @doc """
  Returns the call graph dump file name.
  """
  @spec call_graph_dump_file_name() :: String.t()
  def call_graph_dump_file_name do
    @call_graph_dump_file_name
  end

  @doc """
  Returns the chunk registry PLT dump file name.
  """
  @spec chunk_registry_plt_dump_file_name() :: String.t()
  def chunk_registry_plt_dump_file_name do
    @chunk_registry_plt_dump_file_name
  end

  @doc """
  Returns the compile inputs dump file name.
  """
  @spec compile_inputs_dump_file_name() :: String.t()
  def compile_inputs_dump_file_name do
    @compile_inputs_dump_file_name
  end

  @doc """
  Returns the compile state dump file name.
  """
  @spec compile_state_dump_file_name() :: String.t()
  def compile_state_dump_file_name do
    @compile_state_dump_file_name
  end

  @doc "Returns Hologram compiler lock file name."
  @spec compiler_lock_file_name :: String.t()
  def compiler_lock_file_name do
    @compiler_lock_file_name
  end

  @doc """
  Returns true if the given term is a component module (a module that has a "use Hologram.Component" directive)
  Otherwise false is returned.

  ## Examples

      iex> component?(MyComponent)
      true

      iex> component?(Hologram.Reflection)
      false
  """
  @spec component?(term) :: boolean
  def component?(term) do
    elixir_module?(term) && has_function?(term, :__is_hologram_component__, 0)
  end

  @doc """
  Returns the name of the file in the build dir that marks the data layer dumps as possibly not the
  ones the compile state and before picture on disk describe: a compile that stopped after writing
  them left it.
  """
  @spec data_layer_pending_file_name() :: String.t()
  def data_layer_pending_file_name do
    @data_layer_pending_file_name
  end

  @doc """
  Returns the data model inputs dump file name.
  """
  @spec data_model_inputs_dump_file_name() :: String.t()
  def data_model_inputs_dump_file_name do
    @data_model_inputs_dump_file_name
  end

  @doc """
  Returns true if the given term is an Ecto schema module, or false otherwise.
  """
  @spec ecto_schema?(any) :: boolean
  def ecto_schema?(term) do
    elixir_module?(term) && has_function?(term, :__schema__, 1) &&
      has_function?(term, :__changeset__, 0)
  end

  @doc """
  Like ecto_schema?/1, but answered from the given module info PLT when it records the module, so
  that a module not loaded is not read from its BEAM file. A module the PLT does not record is
  decided the ecto_schema?/1 way.
  """
  @spec ecto_schema?(any, PLT.t()) :: boolean
  def ecto_schema?(term, module_info_plt) do
    case module_info_flag(module_info_plt, term, :ecto_schema?) do
      {:ok, ecto_schema?} -> ecto_schema?
      :error -> ecto_schema?(term)
    end
  end

  @doc """
  Returns true if the given term is an existing Elixir module, or false otherwise.

  Some Erlang modules use Elixir-style naming for interop (e.g. the atom `Luerl`,
  whose source is the Erlang file `Elixir.Luerl.erl`). Such modules are compiled by
  the Erlang compiler and are not Elixir modules, so they return false even though
  their names look like Elixir aliases. They are detected by the absence of the
  `__info__/1` function that the Elixir compiler injects into every Elixir module.
  The module is not loaded to find out (see `has_function?/3`).

  ## Examples

      iex> elixir_module?(Calendar.ISO)
      true

      iex> elixir_module?(MyModule)
      false

      iex> elixir_module?(:my_module)
      false

      iex> elixir_module?(123)
      false
  """
  @spec elixir_module?(term) :: boolean
  def elixir_module?(term)

  def elixir_module?(term) when is_atom(term) do
    alias?(term) and has_function?(term, :__info__, 1)
  end

  def elixir_module?(_term), do: false

  @doc """
  Like elixir_module?/1, but answered from the given IR PLT when it can be: the IR PLT holds IR,
  full or library IR, only for Elixir modules, so a module it holds is an Elixir module and
  its code path is not consulted. A term it does not hold (an Erlang module, an Elixir-named Erlang
  module, Kernel.SpecialForms, a name with no BEAM) is decided the elixir_module?/1 way. A nil PLT
  is the same as elixir_module?/1.
  """
  @spec elixir_module?(term, PLT.t() | nil) :: boolean
  def elixir_module?(term, nil), do: elixir_module?(term)

  def elixir_module?(term, ir_plt) do
    PLT.member?(ir_plt, term) or PLT.member?(ir_plt, {:library_ir, term}) or elixir_module?(term)
  end

  @doc """
  Returns true if the given term is an entity type module (a module that has a "use Hologram.Entity" directive).
  Otherwise false is returned.

  ## Examples

      iex> entity?(MyEntity)
      true

      iex> entity?(Hologram.Reflection)
      false
  """
  @spec entity?(term) :: boolean
  def entity?(term) do
    elixir_module?(term) && has_function?(term, :__is_hologram_entity__, 0)
  end

  @doc """
  Like entity?/1, but answered from the given module info PLT when it holds the term, without
  touching the module's code path. A nil PLT, or a term the PLT does not hold, is decided the
  entity?/1 way.
  """
  @spec entity?(term, PLT.t() | nil) :: boolean
  def entity?(term, module_info_plt) do
    case module_info_flag(module_info_plt, term, :entity?) do
      {:ok, entity?} -> entity?
      :error -> entity?(term)
    end
  end

  @doc """
  Returns true if the given term is an existing Erlang module, or false otherwise.

  An Erlang module is detected by the absence of the `__info__/1` function that the
  Elixir compiler injects into every Elixir module. This means Erlang modules that
  use Elixir-style naming for interop (e.g. the atom `Luerl`, whose source is the
  Erlang file `Elixir.Luerl.erl`) are correctly recognized as Erlang modules.
  The module is not loaded to find out (see `module?/1` and `has_function?/3`).

  ## Examples

      iex> erlang_module?(:maps)
      true

      iex> erlang_module?(:my_module)
      false

      iex> erlang_module?(Calendar.ISO)
      false

      iex> erlang_module?(123)
      false
  """
  @spec erlang_module?(term) :: boolean
  def erlang_module?(term)

  def erlang_module?(term) when is_atom(term) do
    module?(term) and not has_function?(term, :__info__, 1)
  end

  def erlang_module?(_term), do: false

  @doc """
  Returns true if the given term is an error page module (a module that has a "use Hologram.ErrorPage" directive).
  Otherwise false is returned.

  ## Examples

      iex> error_page?(MyErrorPage)
      true

      iex> error_page?(MyPage)
      false
  """
  @spec error_page?(term) :: boolean
  def error_page?(term) do
    elixir_module?(term) && has_function?(term, :__error_statuses__, 0)
  end

  @doc """
  Returns the path of the dir the compiler installs the esbuild binary in. Each build env has one of
  its own. It sits beside the build dir and not in it, because `mix release` copies the build dir.
  """
  @spec esbuild_dir() :: String.t()
  def esbuild_dir do
    build_dir()
    |> Path.dirname()
    |> Path.join("esbuild")
  end

  @doc """
  Returns true if the given term is an exception module, or false otherwise.
  """
  @spec exception?(any) :: boolean
  def exception?(term) do
    elixir_module?(term) && has_function?(term, :exception, 1) &&
      has_function?(term, :message, 1)
  end

  @doc """
  Returns true if module contains a public function with the given arity, otherwise false.

  A loaded module is asked directly. A module that is not loaded is answered from the export
  table of its BEAM on the code path, without loading it; a name with no BEAM has no functions.
  """
  @spec has_function?(module, atom, integer) :: boolean
  def has_function?(module, function, arity) do
    if :code.is_loaded(module) do
      function_exported?(module, function, arity)
    else
      case :code.which(module) do
        :non_existing -> false
        beam_path -> beam_exports_function?(beam_path, function, arity)
      end
    end
  end

  @doc """
  Determines whether the given module defines its struct.
  """
  @spec has_struct?(module) :: boolean
  def has_struct?(module) do
    has_function?(module, :__struct__, 0) && has_function?(module, :__struct__, 1)
  end

  @doc """
  Returns the file name of the index needs PLT dump: the access needs of the statements the server
  runs that the build derived (see `Hologram.Compiler.build_index_needs/3`), which the database
  converges its indexes to.
  """
  @spec index_needs_plt_dump_file_name() :: String.t()
  def index_needs_plt_dump_file_name do
    @index_needs_plt_dump_file_name
  end

  @doc """
  Returns the absolute path of the Hologram dependency directory.

  Resolves through `Mix.Project.deps_paths/0`, which yields the correct
  location for any dependency type (Hex, Git or path) in both single-app and
  umbrella projects. Falls back to `<deps path>/hologram` when Hologram itself
  is not among the current project's dependencies (e.g. inside the Hologram
  repo itself).

  Requires a Mix project context (compilation or Mix tasks in any Mix env) -
  not callable inside a release, where Mix is unavailable.
  """
  @spec hologram_dep_dir() :: String.t()
  def hologram_dep_dir do
    fallback_dir = Path.join(Mix.Project.deps_path(), "hologram")
    Map.get(Mix.Project.deps_paths(), :hologram, fallback_dir)
  end

  @doc """
  Returns true if the given module declares JS imports with `Hologram.JS`, or false otherwise.
  """
  @spec js_imports?(module) :: boolean
  def js_imports?(module) do
    has_function?(module, :__js_imports__, 0)
  end

  @doc """
  Like js_imports?/1, but answered from the given module info PLT when it holds the module, without
  touching the module's code path. A nil PLT, or a module the PLT does not hold, is decided the
  js_imports?/1 way.
  """
  @spec js_imports?(module, PLT.t() | nil) :: boolean
  def js_imports?(module, module_info_plt) do
    case module_info_flag(module_info_plt, module, :js_imports?) do
      {:ok, js_imports?} -> js_imports?
      :error -> js_imports?(module)
    end
  end

  @doc """
  Returns true if the given term is a Hologram job type module, or false otherwise.

  ## Examples

      iex> job?(MyJob)
      true

      iex> job?(MyEntity)
      false
  """
  @spec job?(term) :: boolean
  def job?(term) do
    elixir_module?(term) && has_function?(term, :__is_hologram_job__, 0)
  end

  @doc """
  Returns true if the given term is an entity type module declared with sync_mode: :lazy, or false otherwise.

  ## Examples

      iex> lazy_entity?(MyProduct)
      true

      iex> lazy_entity?(MyPost)
      false
  """
  @spec lazy_entity?(term) :: boolean
  def lazy_entity?(term) do
    entity?(term) && has_function?(term, :__is_hologram_lazy_entity__, 0)
  end

  @doc """
  Lists all OTP applications, both loaded and not loaded.
  """
  @spec list_all_otp_apps() :: list(atom)
  # sobelow_skip ["DOS.StringToAtom"]
  def list_all_otp_apps do
    [root_dir(), "_build", to_string(Hologram.env()), "**", "ebin", "*.app"]
    |> Path.join()
    |> Path.wildcard()
    |> Stream.map(&Path.basename(&1, ".app"))
    |> Stream.map(&String.to_atom/1)
    |> Enum.to_list()
    |> Kernel.++(list_loaded_otp_apps())
    |> Enum.uniq()
  end

  @doc """
  Lists the Hologram component modules of the loaded OTP applications used by the project (except
  :hex), sorted by name: the modules whose beam in an application's ebin directory exports
  `__is_hologram_component__/0`. The beams are read, not loaded, and the code server is not asked about
  any module.

  Benchmark: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/reflection/list_components_0/README.md
  """
  @spec list_components() :: list(module)
  def list_components do
    project_apps()
    |> list_modules_exporting(:__is_hologram_component__, 0)
    |> Enum.sort()
  end

  @doc """
  Lists the names that may be Elixir modules in the loaded OTP applications used by the project (except :hex),
  without checking any of them: the names come from each application's spec and, in dev and test, from the
  BEAM files in its ebin directory. Modules listed in @ignored_modules module attribute are left out.
  The project OTP application is included.
  """
  @spec list_candidate_modules() :: list(module)
  def list_candidate_modules do
    list_candidate_modules(project_apps())
  end

  @doc """
  Lists the names that may be Elixir modules in the given OTP apps, without checking any of them beyond
  the name: Erlang-named modules (no `Elixir.` prefix) and modules listed in @ignored_modules module
  attribute are left out.
  """
  @spec list_candidate_modules(list(atom)) :: list(module)
  def list_candidate_modules(apps) do
    apps
    |> Enum.reduce([], &include_app_elixir_modules/2)
    |> Enum.filter(&alias?/1)
    |> Kernel.--(@ignored_modules)
  end

  @doc """
  Lists the consolidated protocol beams, as a map of module to beam path with the path as a charlist:
  the `Elixir.`-named beams in every consolidated protocols directory on the code path, and in Mix's
  consolidation directory when it is off the code path, which it is during `mix compile` until Mix puts
  it there. The directories are walked in code path order, with Mix's directory first when it is off the
  path, and a module is taken from the first directory that has it. Empty when protocols are not
  consolidated.
  """
  @spec list_consolidated_beams() :: %{module => charlist}
  def list_consolidated_beams do
    list_consolidated_dirs()
    |> Enum.flat_map(&list_beams_in_dir/1)
    |> Enum.uniq_by(fn {module, _beam_path} -> module end)
    |> Map.new()
  end

  @doc """
  Lists modules by scanning BEAM files in the given OTP app's ebin directory.
  This is useful for detecting newly compiled modules that haven't been added to
  Application.spec yet during development.
  """
  @spec list_ebin_modules(atom) :: list(module)
  # sobelow_skip ["DOS.StringToAtom"]
  def list_ebin_modules(app) do
    case :code.lib_dir(app) do
      {:error, :bad_name} ->
        []

      lib_dir ->
        ebin_path = Path.join([lib_dir, "ebin"])

        [ebin_path, "*.beam"]
        |> Path.join()
        |> Path.wildcard()
        |> Enum.map(&Path.basename(&1, ".beam"))
        |> Enum.map(&String.to_atom/1)
    end
  end

  @doc """
  Lists the loaded OTP applications whose beams a running VM can rewrite on a save: the project's
  application, in an umbrella every child application, every path dependency, and the applications
  the Phoenix endpoint is configured to reload (`:reloadable_apps`). The beams of every other
  application stand still while the VM runs, since only `mix deps.compile` rewrites them. Requires a
  Mix project context.
  """
  @spec list_editable_apps() :: list(atom)
  def list_editable_apps do
    otp_app = otp_app()
    Application.ensure_loaded(otp_app)

    umbrella_apps =
      case Mix.Project.apps_paths() do
        nil -> []
        apps_paths -> Map.keys(apps_paths)
      end

    path_dep_apps = for %Mix.Dep{app: app, scm: Mix.SCM.Path} <- Mix.Dep.cached(), do: app

    # With no endpoint configured the key is nil, and the lookup returns the default.
    phoenix_reloadable_apps =
      otp_app
      |> Application.get_env(phoenix_endpoint_for_app(otp_app), [])
      |> Keyword.get(:reloadable_apps, [])

    [otp_app | umbrella_apps ++ path_dep_apps ++ phoenix_reloadable_apps]
    |> Enum.uniq()
    |> Enum.filter(&Application.spec/1)
  end

  @doc """
  Lists the beams a save can rewrite while the VM runs, as `{module, beam_path}` pairs with the path as a
  charlist: the `Elixir.`-named beams in the ebin directory of every editable application (see
  `list_editable_apps/0`) and in every consolidated protocols directory on the code path, and in Mix's
  consolidation directory when it is off the code path, which it is during `mix compile` until Mix puts
  it there. The directories are walked in code path order, with Mix's directory first when it is off the
  path, and a module is listed once, from the first directory that has it, which is the beam the VM loads
  once the consolidated directory is on the path: a protocol of the project that is consolidated is listed
  from the consolidated directory.
  """
  @spec list_editable_beams() :: list({module, charlist})
  def list_editable_beams do
    ebin_dirs =
      for app <- list_editable_apps(),
          lib_dir = :code.lib_dir(app),
          is_list(lib_dir),
          do: expand_dir(lib_dir, "ebin")

    mix_dir = mix_consolidation_dir()

    mix_dir
    |> list_beam_dirs()
    |> Enum.filter(&(&1 in ebin_dirs or consolidated_dir?(&1, mix_dir)))
    |> Enum.flat_map(&list_beams_in_dir/1)
    |> Enum.uniq_by(fn {module, _beam_path} -> module end)
  end

  @doc """
  Lists the Elixir modules of the loaded OTP applications used by the project (except :hex), the project
  OTP application included, from the beams in each application's ebin directory (see list_elixir_modules/1).

  Benchmark: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/reflection/list_elixir_modules_0/README.md
  """
  @spec list_elixir_modules() :: list(module)
  def list_elixir_modules do
    list_elixir_modules(project_apps())
  end

  @doc """
  Lists the Elixir modules of the given OTP apps: the modules whose beam in an app's ebin directory
  exports `__info__/1`, which the Elixir compiler gives every Elixir module and an Erlang module with an
  Elixir-style name lacks. Modules listed in @ignored_modules module attribute are left out. The beams
  are read, not loaded, and the code server is not asked about any module.
  """
  @spec list_elixir_modules(list(atom)) :: list(module)
  def list_elixir_modules(apps) do
    apps
    |> list_modules_exporting(:__info__, 1)
    |> Kernel.--(@ignored_modules)
  end

  @doc """
  Lists the Hologram entity type modules of Hologram and of the loaded OTP applications that depend
  on it, directly or through other applications, sorted by name: the modules whose beam in an
  application's ebin directory exports
  `__is_hologram_entity__/0`. The beams are read once each, concurrently, and no module is loaded. A
  module an application's spec names that has no beam in any of those directories is asked instead
  (see `has_function?/3`), so that an entity type compiled in memory is a type of the model it is
  listed by: a test's, loaded with an application spec alone.

  The framework's role grant store joins the data model only when an entity type is designated
  as the user entity - without one there is nothing for its grants to point at.

  Benchmark: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/reflection/list_entities_0/README.md
  """
  @spec list_entities() :: list(module)
  def list_entities do
    entity_types =
      apps_reaching_hologram()
      |> list_modules_exporting_or_declared(:__is_hologram_entity__, 0)
      |> Enum.sort()

    user_entity_designated? = Enum.any?(entity_types, &user_entity?/1)

    reject_role_grant_without_user_entity(entity_types, user_entity_designated?)
  end

  @doc """
  Lists the modules the given module info PLT records as Hologram entity types, sorted by name,
  without listing any directory, reading any BEAM or asking the code server about any module. The
  framework's role grant store is listed only when the PLT records a user entity type (see
  `list_entities/0`).
  """
  @spec list_entities(PLT.t()) :: list(module)
  def list_entities(module_info_plt) do
    user_entity_designated? = user_entity(module_info_plt) != nil

    module_info_plt
    |> PLT.keys(%{entity?: true})
    |> Enum.sort()
    |> reject_role_grant_without_user_entity(user_entity_designated?)
  end

  @doc """
  Lists loaded OTP applications.

  ## Examples

    iex> list_loaded_otp_apps()
    [
      :inets,
      :logger,
      :stdlib,
      :file_system,
      ...
    ]
  """
  @spec list_loaded_otp_apps() :: list(:atom)
  def list_loaded_otp_apps do
    apps_info = Application.loaded_applications()
    Enum.map(apps_info, fn {app, _description, _version} -> app end)
  end

  @doc """
  Returns the application of every module listed by a loaded application, as a map. It is the
  lookup `Application.get_application/1` makes for one module at a time, which walks the module
  lists of every loaded application on each call, done once for all of them. A module listed by
  more than one application keeps the first one in `Application.loaded_applications/0` order.
  """
  @spec list_module_applications() :: %{module => atom}
  def list_module_applications do
    Enum.reduce(Application.loaded_applications(), %{}, fn {app, _description, _version}, acc ->
      app
      |> Application.spec(:modules)
      |> List.wrap()
      |> Enum.reduce(acc, &Map.put_new(&2, &1, app))
    end)
  end

  @doc """
  Lists the OTP applications that are the project's own code: the project's application, and in an
  umbrella every child application, or the ones the child at hand depends on when only that child is
  compiled. A path dependency isn't one, and neither is Hologram, which a project can have as a path
  dependency. Requires a Mix project context.
  """
  @spec list_own_apps() :: list(atom)
  def list_own_apps do
    umbrella_apps =
      case Mix.Project.apps_paths() do
        nil -> for dep <- Mix.Dep.cached(), dep.opts[:in_umbrella], do: dep.app
        apps_paths -> Map.keys(apps_paths)
      end

    [otp_app() | umbrella_apps]
    |> Enum.uniq()
    |> List.delete(:hologram)
  end

  @doc """
  Lists the Hologram page modules of the loaded OTP applications used by the project (except :hex),
  sorted by name: the modules whose beam in an application's ebin directory exports
  `__is_hologram_page__/0`. The beams are read, not loaded, and the code server is not asked about any
  module.

  Benchmark: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/reflection/list_pages_0/README.md
  """
  @spec list_pages() :: list(module)
  def list_pages do
    project_apps()
    |> list_modules_exporting(:__is_hologram_page__, 0)
    |> Enum.sort()
  end

  @doc """
  Returns the modules the given module info PLT records as implementations of the given protocol,
  without listing any directory or reading any BEAM. An implementation whose `__impl__(:protocol)` is
  not a literal has no protocol in the PLT and is not listed.
  """
  @spec list_protocol_implementations(module, PLT.t()) :: list(module)
  def list_protocol_implementations(protocol, module_info_plt) do
    PLT.keys(module_info_plt, %{implemented_protocol: protocol})
  end

  @doc """
  Lists the Hologram migration modules of Hologram and of the loaded OTP applications that depend
  on it, directly or through other applications, sorted by name: the modules whose beam in an
  application's ebin directory exports `__hologram_migration__/0`, and the ones an application's
  spec names with no beam there that export it. The beams and the specs are read as
  `list_entities/0` reads them.
  """
  @spec list_migrations() :: list(module)
  def list_migrations do
    apps_reaching_hologram()
    |> list_modules_exporting_or_declared(:__hologram_migration__, 0)
    |> Enum.sort()
  end

  @doc """
  Lists the Hologram global role modules of Hologram and of the loaded OTP applications that depend
  on it, directly or through other applications, sorted by name: the modules whose beam in an
  application's ebin directory exports
  `__is_hologram_role__/0`, and the ones an application's spec names with no beam there that export
  it. The beams and the specs are read as `list_entities/0` reads them.
  """
  @spec list_roles() :: list(module)
  def list_roles do
    apps_reaching_hologram()
    |> list_modules_exporting_or_declared(:__is_hologram_role__, 0)
    |> Enum.sort()
  end

  @doc """
  Lists the modules the given module info PLT records as Hologram global roles, sorted by name,
  without listing any directory, reading any BEAM or asking the code server about any module.
  """
  @spec list_roles(PLT.t()) :: list(module)
  def list_roles(module_info_plt) do
    module_info_plt
    |> PLT.keys(%{role?: true})
    |> Enum.sort()
  end

  @doc """
  Lists standard library Elixir modules, e.g. DateTime, Kernel, Calendar.ISO, etc., from the beams in
  the :elixir application's ebin directory (see list_elixir_modules/1).
  """
  @spec list_std_lib_elixir_modules() :: list(module)
  def list_std_lib_elixir_modules do
    list_elixir_modules([:elixir])
  end

  @doc """
  Returns true if the given term is an existing (Elixir or Erlang) module, or false otherwise.
  A module exists when the VM holds it or has a BEAM for it on the code path; it is not loaded to find out.

  ## Examples

      iex> module?(Calendar.ISO)
      true

      iex> module?(MyModule)
      false
      
      iex> module?(:maps)
      true

      iex> module?(:my_module)
      false
      
      iex> module?(123)
      false
  """
  @spec module?(term) :: boolean
  def module?(term)

  def module?(term) when is_atom(term) do
    :code.is_loaded(term) != false or :code.which(term) != :non_existing
  end

  def module?(_term), do: false

  @doc """
  Returns the name of the file in the build dir that records the write batch limit the runtime
  bundle was compiled with (see `Hologram.max_write_batch_size/0`).
  """
  @spec max_write_batch_size_file_name() :: String.t()
  def max_write_batch_size_file_name do
    @max_write_batch_size_file_name
  end

  @doc """
  Returns the module info PLT dump file name.
  """
  @spec module_info_plt_dump_file_name() :: String.t()
  def module_info_plt_dump_file_name do
    @module_info_plt_dump_file_name
  end

  @doc """
  Returns the module name without "Elixir" prefix at the beginning.

  ## Examples

      iex> module_name(Aaa.Bbb)
      "Aaa.Bbb"
  """
  @spec module_name(module()) :: String.t()
  def module_name(module) do
    module
    |> Module.split()
    |> Enum.join(".")
  end

  @doc """
  Returns the functions that ask whether the user can do an entity operation, each taking the
  operation as its second argument.
  """
  @spec operation_ask_mfas() :: list(mfa)
  def operation_ask_mfas do
    @operation_ask_mfas
  end

  @doc """
  Returns the project OTP application name.

  Resolved from the active Mix project when it defines an `:app`. Otherwise
  (umbrella root, releases) it is identified among the loaded applications as
  the one that depends on `:hologram`, disambiguated by Phoenix endpoint
  ownership when several do.
  """
  @spec otp_app() :: atom
  def otp_app do
    otp_app_from_mix_project() || otp_app_from_loaded_apps()
  end

  @doc """
  Returns the absolute path of the project OTP application's source directory.

  In an umbrella this is the app's directory under the umbrella's apps path.
  Otherwise it is the active Mix project's directory (which Mix keeps as the
  current working directory).

  Requires a Mix project context (compilation or Mix tasks in any Mix env) -
  not callable inside a release, where Mix is unavailable.
  """
  @spec otp_app_dir() :: String.t()
  def otp_app_dir do
    case Mix.Project.apps_paths() do
      nil ->
        File.cwd!()

      apps_paths ->
        apps_paths
        |> Map.fetch!(otp_app())
        |> Path.expand()
    end
  end

  @doc """
  Returns the absolute path of the priv dir of the project OTP application.

  Resolved through the code path (`:code.priv_dir/1`), so it points at the
  build dir in Mix environments and at the release dir in releases.
  """
  @spec otp_app_priv_dir() :: String.t()
  def otp_app_priv_dir do
    otp_app()
    |> :code.priv_dir()
    |> to_string()
  end

  @doc """
  Returns the root module name of the project OTP application, spelled the way the application's own modules
  spell it: the root of `:my_api` is `"MyAPI"` when its modules are `MyAPI.Project` and the like.

  The conventional spelling (`"MyApi"`) is returned when the application has a module under it, or no
  module under the root in any spelling. Among several other spellings the first one in sorted order is
  returned.
  """
  @spec otp_app_root() :: String.t()
  def otp_app_root do
    otp_app = otp_app()
    Application.ensure_loaded(otp_app)

    conventional_root = conventional_otp_app_root()

    roots =
      [otp_app]
      |> list_candidate_modules()
      |> Enum.map(&Module.split/1)
      |> Enum.map(&hd/1)
      |> Enum.filter(&otp_app_root?/1)

    if roots == [] or conventional_root in roots do
      conventional_root
    else
      Enum.min(roots)
    end
  end

  @doc """
  Returns true if the given first segment of a module name is the root module name of the project OTP application.
  Otherwise false is returned.

  Letter case is ignored, because the app's name doesn't tell how its root module spells acronyms
  and names like GitHub: the root of `:my_api` can be `MyApi` or `MyAPI`.

  Reads nothing but the app's name, never which modules are loaded, so the answer is the same at
  compile time, in Mix tasks and in a release.
  """
  @spec otp_app_root?(String.t()) :: boolean
  def otp_app_root?(segment) do
    String.downcase(segment) == String.downcase(conventional_otp_app_root())
  end

  @doc """
  Returns the absolute path of the static dir of the project OTP application.
  """
  @spec otp_app_static_dir() :: String.t()
  def otp_app_static_dir do
    Path.join(otp_app_priv_dir(), "static")
  end

  @doc """
  Returns true if the given term is a page module (a module that has a "use Hologram.Page" or "use Hologram.ErrorPage" directive)
  Otherwise false is returned.

  ## Examples

      iex> page?(MyPage)
      true

      iex> page?(Hologram.Reflection)
      false
  """
  @spec page?(term) :: boolean
  def page?(term) do
    elixir_module?(term) && has_function?(term, :__is_hologram_page__, 0)
  end

  @doc """
  Returns the page digest PLT dump file name.
  """
  @spec page_digest_plt_dump_file_name() :: String.t()
  def page_digest_plt_dump_file_name do
    @page_digest_plt_dump_file_name
  end

  @doc """
  Returns the file name of the dump of the page types PLT.
  """
  @spec page_types_plt_dump_file_name() :: String.t()
  def page_types_plt_dump_file_name do
    @page_types_plt_dump_file_name
  end

  @doc """
  Determines the project's Phoenix endpoint module - the module implementing
  the `Phoenix.Endpoint` behaviour that is configured in the project OTP
  application's environment.
  """
  @spec phoenix_endpoint :: module | nil
  def phoenix_endpoint do
    phoenix_endpoint_for_app(otp_app())
  end

  @doc """
  Returns true if the given term is a policy module (a module that has a "use Hologram.Policy" directive).
  Otherwise false is returned.

  ## Examples

      iex> policy?(MyApp.Policies.Editable)
      true

      iex> policy?(Hologram.Reflection)
      false
  """
  @spec policy?(term) :: boolean
  def policy?(term) do
    elixir_module?(term) && has_function?(term, :__is_hologram_policy__, 0)
  end

  @doc """
  Like policy?/1, but answered from the given module info PLT when it holds the term, without
  touching the module's code path. A nil PLT, or a term the PLT does not hold, is decided the
  policy?/1 way.
  """
  @spec policy?(term, PLT.t() | nil) :: boolean
  def policy?(term, module_info_plt) do
    case module_info_flag(module_info_plt, term, :policy?) do
      {:ok, policy?} -> policy?
      :error -> policy?(term)
    end
  end

  @doc """
  Returns true if the given term is a protocol module, or false otherwise.
  """
  @spec protocol?(any) :: boolean
  def protocol?(term) do
    elixir_module?(term) && has_function?(term, :__protocol__, 1)
  end

  @doc """
  Like protocol?/1, but answered from the given module info PLT when it holds the term, without
  touching the module's code path. A nil PLT, or a term the PLT does not hold, is decided the
  protocol?/1 way.
  """
  @spec protocol?(any, PLT.t() | nil) :: boolean
  def protocol?(term, module_info_plt) do
    case module_info_flag(module_info_plt, term, :protocol?) do
      {:ok, protocol?} -> protocol?
      :error -> protocol?(term)
    end
  end

  @doc """
  Returns the protocol module that the given module implements, or nil if it's not a protocol implementation.
  """
  @spec protocol_implementation(module) :: module | nil
  def protocol_implementation(module) do
    if has_function?(module, :__impl__, 1) do
      module.__impl__(:protocol)
    end
  end

  @doc """
  Like protocol_implementation/1, but answered from the given module info PLT when it holds the
  module, without touching the module's code path or loading it. The PLT records nil for an
  implementation whose `__impl__(:protocol)` is not a literal, as list_protocol_implementations/2
  treats it. A nil PLT, or a module the PLT does not hold, is decided the protocol_implementation/1
  way.
  """
  @spec protocol_implementation(module, PLT.t() | nil) :: module | nil
  def protocol_implementation(module, module_info_plt) do
    case module_info_value(module_info_plt, module, :implemented_protocol) do
      {:ok, protocol} -> protocol
      :error -> protocol_implementation(module)
    end
  end

  @doc """
  Returns true if the given module is a protocol implementation, or false otherwise.
  """
  @spec protocol_implementation?(module) :: boolean
  def protocol_implementation?(module) do
    has_function?(module, :__impl__, 1)
  end

  @doc """
  Returns the file name of the dump of the queries PLT.
  """
  @spec queries_plt_dump_file_name() :: String.t()
  def queries_plt_dump_file_name do
    @queries_plt_dump_file_name
  end

  @doc """
  Returns the name of the persisted attribute that the query stage macros mark a module calling one
  with, so that the build knows which modules to read queries from.
  """
  @spec query_stages_attribute() :: atom
  def query_stages_attribute, do: @query_stages_attribute

  @doc """
  Returns the absolute path of the workspace root - the top of the codebase
  checkout: the umbrella root in an umbrella project, the project root in a
  single-app project.

  Derived from `Mix.Project.deps_path/0`, so it assumes the deps dir sits
  directly under the workspace root (Mix's default in every layout). A custom
  external `:deps_path` or `MIX_DEPS_PATH` breaks this assumption and is not
  supported.

  Requires a Mix project context (compilation or Mix tasks in any Mix env) -
  not callable inside a release, where Mix is unavailable.
  """
  @spec root_dir() :: String.t()
  def root_dir do
    Path.dirname(Mix.Project.deps_path())
  end

  @doc """
  Returns true if the given term is a global role module (a module that has a "use Hologram.Role" directive).
  Otherwise false is returned.

  ## Examples

      iex> role?(MyApp.Roles.Admin)
      true

      iex> role?(Hologram.Reflection)
      false
  """
  @spec role?(term) :: boolean
  def role?(term) do
    elixir_module?(term) && has_function?(term, :__is_hologram_role__, 0)
  end

  @doc """
  Like role?/1, but answered from the given module info PLT when it holds the term, without
  touching the module's code path. A nil PLT, or a term the PLT does not hold, is decided the
  role?/1 way.
  """
  @spec role?(term, PLT.t() | nil) :: boolean
  def role?(term, module_info_plt) do
    case module_info_flag(module_info_plt, term, :role?) do
      {:ok, role?} -> role?
      :error -> role?(term)
    end
  end

  @doc """
  Returns the file path of the given module's source code.
  """
  @spec source_path(module()) :: String.t()
  def source_path(module) do
    # module_info(:compile) builds only the compile info, not the whole module info.
    to_string(module.module_info(:compile)[:source])
  end

  @doc """
  Returns true if the given term is a component (a module that has a "use Hologram.Component" directive)
  or a page (a module that has a "use Hologram.Page" directive).
  Otherwise false is returned.

  ## Examples

      iex> component?(MyComponent)
      true
      
      iex> component?(MyPage)
      true

      iex> component?(Hologram.Reflection)
      false
  """
  @spec templatable?(term) :: boolean
  def templatable?(term) do
    component?(term) || page?(term)
  end

  @doc """
  Returns the absolute path of the tmp directory.

  ## Examples

      iex> tmp_dir()
      "/Users/bartblast/Projects/my_project/tmp"
  """
  @spec tmp_dir() :: String.t()
  def tmp_dir do
    Path.join(root_dir(), "tmp")
  end

  # TODO: Remove when Hologram.Compiler.resolve_beam_source/2 goes (see the
  # removal note there), unless something else uses it by then - it exists to
  # keep the purged-consolidated-beam fallback off the single-app path. It also
  # keeps mix_consolidation_dir/0 from reading Mix's consolidation directory in
  # an umbrella, so keep that check when removing it.
  @doc """
  Returns true if the code runs in an umbrella project, or false otherwise.

  Detects the umbrella root through its apps path, a child app entered from the
  root through its parent project file, and a child app run directly through its
  in-umbrella deps. A child app that has no in-umbrella deps and is run directly
  is not detected.

  Requires a Mix project context (compilation or Mix tasks in any Mix env) -
  not callable inside a release, where Mix is unavailable.
  """
  @spec umbrella?() :: boolean
  def umbrella? do
    Mix.Project.apps_paths() != nil or
      Mix.Project.parent_umbrella_project_file() != nil or
      Enum.any?(Mix.Dep.cached(), & &1.opts[:in_umbrella])
  end

  @doc """
  Returns the entity type module designated as the project's user entity type, or nil when no entity type is designated.
  """
  @spec user_entity() :: module | nil
  def user_entity do
    Enum.find(list_entities(), &user_entity?/1)
  end

  @doc """
  Returns the entity type module the given module info PLT records as the project's user entity type,
  or nil when it records none, without reading any BEAM or asking the code server about any module.
  When the PLT records more than one, the first by name is returned, as `user_entity/0` returns it.
  """
  @spec user_entity(PLT.t()) :: module | nil
  def user_entity(module_info_plt) do
    module_info_plt
    |> PLT.keys(%{entity?: true, user_entity?: true})
    |> Enum.sort()
    |> List.first()
  end

  @doc """
  Returns true if the given term is the entity type module designated as the project's user entity type, or false otherwise.

  ## Examples

      iex> user_entity?(MyUser)
      true

      iex> user_entity?(MyPost)
      false
  """
  @spec user_entity?(term) :: boolean
  def user_entity?(term) do
    entity?(term) && has_function?(term, :__is_hologram_user_entity__, 0)
  end

  defp apps_depending_on_hologram do
    apps =
      for {app, _description, _version} <- Application.loaded_applications(),
          deps = Application.spec(app)[:applications],
          :hologram in deps do
        app
      end

    Enum.sort(apps)
  end

  # Hologram and the loaded OTP applications that depend on it, directly or through other
  # applications, in project_apps/0 order. A module that declares an entity type or a role uses
  # Hologram, so its application reaches it: the other applications hold none, and their beams need
  # not be read. Grown from Hologram until a pass over the applications adds none.
  #
  # A list rather than a MapSet: the compiler folds a MapSet built from a literal into a plain map,
  # which Dialyzer refuses where the opaque type is expected, and a project has few applications.
  defp apps_reaching_hologram do
    apps = project_apps()
    deps_by_app = Map.new(apps, &{&1, Application.spec(&1, :applications) || []})

    grow_apps_reaching_hologram(apps, deps_by_app, [:hologram])
  end

  defp beam_mtime_and_size(beam_path) when is_list(beam_path) do
    %File.Stat{mtime: mtime, size: size} = File.stat!(beam_path, time: :posix)
    {mtime, size}
  end

  defp beam_mtime_and_size(_beam_binary), do: {nil, nil}

  # The export table in the beam is what the VM installs on load, so reading it
  # from the file answers the same question as function_exported?/3 would after
  # loading, without loading.
  defp beam_exports_function?(beam_path, function, arity) do
    module_exporting(beam_path, function, arity) != nil
  end

  defp compile_info_source(compile_info) do
    case Keyword.get(compile_info, :source) do
      nil -> nil
      source -> to_string(source)
    end
  end

  # TODO: Remove together with beam_source/1 (see the removal note there), which
  # is its only caller.
  defp consolidated_beam_removed?(beam_path) do
    if :string.find(beam_path, ~c"/consolidated/") == :nomatch do
      false
    else
      beam_path_str = to_string(beam_path)
      not File.exists?(beam_path_str, [:raw])
    end
  end

  defp conventional_otp_app_root do
    otp_app()
    |> Atom.to_string()
    |> Macro.camelize()
  end

  # The function definitions from Elixir's decoded debug info, each {{name, arity}, kind, meta,
  # clauses} with clauses as {meta, args, guards, body} in expanded quoted form, or nil when the debug
  # info wasn't decoded, and for a module compiled without it, whose chunk holds no code.
  defp debug_info_definitions(
         {:debug_info_v1, _backend, {:elixir_v1, %{definitions: definitions}, _specs}}
       ),
       do: definitions

  defp debug_info_definitions(_debug_info), do: nil

  # The chunk is bytes of a compiled BEAM on the code path, the same code the VM loads and runs,
  # so decoding its term is as trusted as loading the module.
  # sobelow_skip ["Misc.BinToTerm"]
  defp decode_debug_info(dbgi_chunk), do: :erlang.binary_to_term(dbgi_chunk)

  # Both sides of a directory comparison are expanded, so that it does not depend on how each spells
  # the path.
  defp expand_dir(dir, subdir) do
    dir
    |> List.to_string()
    |> Path.join(subdir)
    |> Path.expand()
  end

  # The modules of the beams at the given paths whose export table has the given function, in the
  # order of the paths, read in concurrent tasks.
  defp filter_beams_exporting(beam_paths, function, arity) do
    beam_paths
    |> TaskUtils.map_concurrently(&module_exporting(&1, function, arity))
    |> Enum.reject(&is_nil/1)
  end

  defp grow_apps_reaching_hologram(apps, deps_by_app, reaching) do
    grown =
      Enum.filter(apps, fn app ->
        app in reaching or Enum.any?(deps_by_app[app], &(&1 in reaching))
      end)

    if grown == reaching do
      grown
    else
      grow_apps_reaching_hologram(apps, deps_by_app, grown)
    end
  end

  defp include_app_elixir_modules(app, modules) do
    # Get modules from Application.spec (faster, but may miss newly compiled modules)
    spec_modules =
      app
      |> Application.spec()
      |> Keyword.fetch!(:modules)

    # For dev and test environments, also scan ebin directory BEAM files to catch newly compiled modules
    # that haven't been added to Application.spec yet
    env = Hologram.env()

    ebin_modules =
      if env == :dev || env == :test do
        list_ebin_modules(app)
      else
        []
      end

    # Combine both sources and remove duplicates
    Enum.uniq(modules ++ spec_modules ++ ebin_modules)
  end

  # The paths of the Elixir-named beams in the given OTP application's ebin directory, as charlists
  # (what :beam_lib takes as a file name; a binary would be read as beam contents). An application
  # with no lib dir has none.
  defp list_app_elixir_beam_paths(app) do
    case :code.lib_dir(app) do
      {:error, :bad_name} ->
        []

      lib_dir ->
        [lib_dir, "ebin", "Elixir.*.beam"]
        |> Path.join()
        |> Path.wildcard()
        |> Enum.map(&String.to_charlist/1)
    end
  end

  # The code path directories, in code path order, each as an expanded path, with Mix's consolidation
  # directory prepended when it is off the code path, the way Mix prepends it when it puts it there.
  # During mix compile the directory is off the path until compile.elixir consolidates protocols, which
  # it does only when it compiled something, or until every compiler has run, so a compiler running in
  # between would otherwise read each protocol's own beam on one run and the consolidated beam on another.
  defp list_beam_dirs(mix_dir) do
    code_path_dirs = Enum.map(:code.get_path(), &expand_dir(&1, "."))

    case mix_dir do
      nil ->
        code_path_dirs

      dir ->
        if dir in code_path_dirs, do: code_path_dirs, else: [dir | code_path_dirs]
    end
  end

  # A beam can belong to a module that is not loaded yet, whose name is not an atom yet.
  # sobelow_skip ["DOS.StringToAtom"]
  defp list_beams_in_dir(dir) do
    dir
    |> Path.join("*.beam")
    |> Path.wildcard()
    |> Enum.map(fn beam_path ->
      module =
        beam_path
        |> Path.basename(".beam")
        # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
        |> String.to_atom()

      {module, String.to_charlist(beam_path)}
    end)
    |> Enum.filter(fn {module, _beam_path} -> alias?(module) end)
  end

  # The consolidated protocols directories that list_beam_dirs/1 lists, in its order.
  defp list_consolidated_dirs do
    mix_dir = mix_consolidation_dir()

    mix_dir
    |> list_beam_dirs()
    |> Enum.filter(&consolidated_dir?(&1, mix_dir))
  end

  # A directory named "consolidated", or Mix's consolidation directory whatever its name: a project
  # can name it with the :consolidation_path option.
  defp consolidated_dir?(dir, mix_dir) do
    dir == mix_dir or Path.basename(dir) == "consolidated"
  end

  # The modules of the given OTP applications whose beam exports the given function, from the
  # Elixir-named beams in each application's ebin directory, in directory order. Each beam's export
  # table is read from the file, in concurrent tasks, and the module name is taken from the beam: no
  # module is loaded, no name is turned into an atom, and the code server is asked once per
  # application (for its lib dir), not per module.
  defp list_modules_exporting(apps, function, arity) do
    apps
    |> Enum.flat_map(&list_app_elixir_beam_paths/1)
    |> filter_beams_exporting(function, arity)
  end

  # The modules list_modules_exporting/3 lists, and the modules the applications' specs name that
  # have no beam in any of their ebin directories and export the function: a module compiled in
  # memory, which has no export table on disk to read, so it is asked (see has_function?/3). The
  # spec names are compared with the beam file names as strings, so no name is turned into an atom.
  defp list_modules_exporting_or_declared(apps, function, arity) do
    beam_paths = Enum.flat_map(apps, &list_app_elixir_beam_paths/1)
    beam_names = MapSet.new(beam_paths, &Path.basename(&1, ".beam"))

    declared_modules =
      for app <- apps,
          spec_modules = Application.spec(app, :modules),
          module <- spec_modules,
          alias?(module),
          not MapSet.member?(beam_names, Atom.to_string(module)),
          has_function?(module, function, arity) do
        module
      end

    beam_paths
    |> filter_beams_exporting(function, arity)
    |> Kernel.++(declared_modules)
    |> Enum.uniq()
  end

  # The value returned by the clause of the named function that takes exactly the given literal
  # arguments and has no guard, when that value is a literal; nil when there is no such clause or
  # the clause computes its value. The body is the quoted form of the literal, and a binary built
  # from literal parts (a string interpolated from a module attribute, say) is quoted as the
  # expression that builds it, so the body is evaluated to get the value. Macro.quoted_literal?/1
  # has ruled out calls and variables, so evaluating it runs nothing but the construction.
  # sobelow_skip ["RCE.CodeModule"]
  defp literal_return(definitions, name, args) when is_list(definitions) do
    with {_name_arity, _kind, _meta, clauses} <-
           List.keyfind(definitions, {name, length(args)}, 0),
         {_meta, _args, [], body} <- Enum.find(clauses, &match?({_meta, ^args, [], _body}, &1)),
         true <- Macro.quoted_literal?(body) do
      {value, _binding} = Code.eval_quoted(body)
      value
    else
      _no_literal -> nil
    end
  end

  defp literal_return(nil, _name, _args), do: nil

  # The module of the beam at the given path when its export table has the function, else nil. A
  # beam that cannot be read (removed after it was found, or not a beam) exports nothing.
  # Mix's consolidated protocols directory as an expanded path, or nil outside a Mix project, in an
  # umbrella, or when the directory does not exist, which is the case when protocols are not
  # consolidated, since Mix then deletes it. In an umbrella root run the children's compile.elixir
  # deletes the root's directory and the root rebuilds it only after every child compiled, so it never
  # exists while the compilers run, and if Mix ever stopped deleting it, it would hold the previous run's
  # consolidation.
  defp mix_consolidation_dir do
    if Code.ensure_loaded?(Mix.Project) and Mix.Project.get() != nil and not umbrella?() do
      dir = Path.expand(Mix.Project.consolidation_path())
      if File.dir?(dir), do: dir
    end
  end

  defp module_exporting(beam_path, function, arity) do
    case :beam_lib.chunks(beam_path, [:exports]) do
      {:ok, {module, [{:exports, exports}]}} -> if {function, arity} in exports, do: module
      {:error, :beam_lib, _reason} -> nil
    end
  end

  # The value of a boolean flag in the module info PLT entry of the given term, or :error when there
  # is no PLT, no entry, or the entry has no such flag (a dump written before the flag existed).
  defp module_info_flag(module_info_plt, term, flag) do
    case module_info_value(module_info_plt, term, flag) do
      {:ok, value} when is_boolean(value) -> {:ok, value}
      _no_flag -> :error
    end
  end

  # The value under the given key in the module info PLT entry of the given term, nil included, or
  # :error when there is no PLT, no entry, or the entry has no such key (a dump written before the
  # key existed).
  defp module_info_value(nil, _term, _key), do: :error

  defp module_info_value(module_info_plt, term, key) do
    case PLT.get(module_info_plt, term) do
      {:ok, %{^key => value}} -> {:ok, value}
      _no_key -> :error
    end
  end

  # TODO: Remove together with beam_source/1 (see the removal note there), which
  # is its only caller.
  defp object_code(module) do
    case :code.get_object_code(module) do
      {^module, binary, _beam_path} -> binary
      :error -> nil
    end
  end

  defp otp_app_from_loaded_apps do
    case apps_depending_on_hologram() do
      [app] ->
        app

      [] ->
        raise "Hologram could not determine the project OTP application: " <>
                "no loaded application depends on :hologram."

      apps ->
        case Enum.filter(apps, &phoenix_endpoint_for_app/1) do
          [app] ->
            app

          [] ->
            raise "Hologram could not determine the project OTP application: " <>
                    "multiple loaded applications depend on :hologram (#{inspect(apps)}), " <>
                    "but none of them has a configured Phoenix endpoint."

          endpoint_apps ->
            raise "Hologram found multiple applications with configured Phoenix endpoints " <>
                    "(#{inspect(endpoint_apps)}). Hologram supports one endpoint app " <>
                    "per running BEAM instance."
        end
    end
  end

  defp otp_app_from_mix_project do
    if Code.ensure_loaded?(Mix.Project), do: Mix.Project.config()[:app]
  end

  defp phoenix_endpoint?(module) do
    elixir_module?(module) &&
      :attributes
      |> module.module_info()
      |> Keyword.get_values(:behaviour)
      |> List.flatten()
      |> Enum.member?(Phoenix.Endpoint)
  end

  defp phoenix_endpoint_for_app(app) do
    app
    |> Application.get_all_env()
    |> Enum.find_value(fn {key, value} ->
      if value && phoenix_endpoint?(key), do: key
    end)
  end

  # The loaded OTP applications used by the project, the project's own included and :hex left out.
  defp project_apps do
    Application.ensure_loaded(otp_app())
    list_loaded_otp_apps() -- [:hex]
  end

  # RoleGrant declares itself an entity type, so a listing always finds it - what is in question
  # is whether it STAYS. It does only when the project designates a user entity, without which
  # there is nothing for its grants to point at.
  #
  # The listing says whether one is designated, from the entity types it already holds or from the
  # module info PLT it reads, never through user_entity/0 - that function lists entity types
  # itself, which would recurse.
  defp reject_role_grant_without_user_entity(entity_types, true), do: entity_types

  defp reject_role_grant_without_user_entity(entity_types, false) do
    List.delete(entity_types, Hologram.Auth.RoleGrant)
  end
end
