defmodule Hologram.Framework do
  @moduledoc false

  alias Hologram.Commons.PLT
  alias Hologram.Commons.TaskUtils
  alias Hologram.Compiler
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Compiler.Digraph
  alias Hologram.Reflection

  # The call graph needs a dir of ports to build a module. For an Elixir module it has no effect, as only
  # Erlang modules have port files, so the dir erlang_funs_availability/1 is given isn't needed there.
  @erlang_js_dir Path.expand("../../assets/js/erlang", __DIR__)

  # The compiled functions reached from Elixir that can't do their work without the port of file:call/2, which
  # only raises (see file.mjs). Between two open files file:copy/2 and /3 don't call it, but no file can be
  # open for writing yet.
  @file_server_mfas [
    {:file, :change_group, 2},
    {:file, :change_mode, 2},
    {:file, :change_owner, 2},
    {:file, :consult, 1},
    {:file, :copy, 2},
    {:file, :copy, 3},
    {:file, :rename, 2},
    {:file, :write_file_info, 2}
  ]

  @type erlang_funs_availability :: %{mfa => :available | :partial | :missing}

  @elixir_stdlib_module_groups [
    {"Core",
     [
       Kernel,
       Kernel.SpecialForms
     ]},
    {"Data Types",
     [
       Atom,
       Base,
       Bitwise,
       Date,
       DateTime,
       Duration,
       Exception,
       Float,
       Function,
       Integer,
       JSON,
       Module,
       NaiveDateTime,
       Record,
       Regex,
       String,
       Time,
       Tuple,
       URI,
       Version,
       Version.Requirement
     ]},
    {"Collections & Enumerables",
     [
       Access,
       Date.Range,
       Enum,
       Keyword,
       List,
       Map,
       MapSet,
       Range,
       Stream
     ]},
    {"IO & System",
     [
       File,
       File.Stat,
       File.Stream,
       IO,
       IO.ANSI,
       IO.Stream,
       OptionParser,
       Path,
       Port,
       StringIO,
       System
     ]},
    {"Calendar",
     [
       Calendar,
       Calendar.ISO,
       Calendar.TimeZoneDatabase,
       Calendar.UTCOnlyTimeZoneDatabase
     ]},
    {"Processes & Applications",
     [
       Agent,
       Application,
       Config,
       Config.Provider,
       Config.Reader,
       DynamicSupervisor,
       GenServer,
       Node,
       PartitionSupervisor,
       Process,
       Registry,
       Supervisor,
       Task,
       Task.Supervisor
     ]},
    {"Protocols",
     [
       Collectable,
       Enumerable,
       Inspect,
       Inspect.Algebra,
       Inspect.Opts,
       JSON.Encoder,
       List.Chars,
       Protocol,
       String.Chars
     ]},
    {"Code & Macros",
     [
       Code,
       Code.Fragment,
       Kernel.ParallelCompiler,
       Macro,
       Macro.Env
     ]},
    {"Exceptions",
     [
       ArgumentError,
       ArithmeticError,
       BadArityError,
       BadBooleanError,
       BadFunctionError,
       BadMapError,
       CaseClauseError,
       Code.LoadError,
       CompileError,
       CondClauseError,
       Enum.EmptyError,
       Enum.OutOfBoundsError,
       ErlangError,
       File.CopyError,
       File.Error,
       File.LinkError,
       File.RenameError,
       FunctionClauseError,
       IO.StreamError,
       Inspect.Error,
       JSON.DecodeError,
       Kernel.TypespecError,
       KeyError,
       MatchError,
       MismatchedDelimiterError,
       MissingApplicationsError,
       OptionParser.ParseError,
       Protocol.UndefinedError,
       Regex.CompileError,
       RuntimeError,
       SyntaxError,
       System.EnvError,
       SystemLimitError,
       TokenMissingError,
       TryClauseError,
       URI.Error,
       UndefinedFunctionError,
       UnicodeConversionError,
       Version.InvalidRequirementError,
       Version.InvalidVersionError,
       WithClauseError
     ]}
  ]

  @stdlib_status_opts [
    in_progress_erlang_funs: [],
    overrides: %{
      # They open files only with the :raw mode and only for reading.
      {File, :open, 1} => {:in_progress, 50},
      {File, :open, 2} => {:in_progress, 50},
      {File, :open, 3} => {:in_progress, 50},
      {File, :open!, 1} => {:in_progress, 50},
      {File, :open!, 2} => {:in_progress, 50},
      {File, :open!, 3} => {:in_progress, 50}
    }
  ]

  @doc """
  Builds a call graph for Elixir standard library, from its modules' BEAM files, as the client's code
  is built.

  ## Returns

  A directed graph containing call relationships between Elixir stdlib functions and their dependencies.
  A macro is in it only under the name its BEAM file has for it, like `:"MACRO-to_string"`, which no
  function calls. A function the bytecode compiler refuses has a vertex with no outgoing edges.
  Only includes functions from Elixir stdlib modules (`:elixir` OTP app) and Erlang modules.
  Non-stdlib Elixir modules (e.g., from `:ecto`, `:phoenix`) are filtered out.
  """
  @spec build_stdlib_call_graph :: Digraph.t()
  def build_stdlib_call_graph do
    call_graph = start_stdlib_call_graph()
    graph = CallGraph.get_graph(call_graph)
    CallGraph.stop(call_graph)

    graph
  end

  @doc """
  Builds the whole client runtime status of the Elixir standard library and the Erlang functions it
  depends on, on the running Elixir and Erlang/OTP versions, with the hand-written labels (see
  `stdlib_status_opts/0`).

  ## Parameters

  - `erlang_js_dir` - Path to the directory containing manually ported Erlang functions JavaScript files in the Hologram library

  ## Returns

  A `{status, warnings}` tuple. The status is a map with the results of `elixir_stdlib_module_groups/0`,
  `elixir_funs_info/3`, `elixir_modules_info/3`, `elixir_overview_stats/3`, `erlang_funs_info/3` and
  `erlang_overview_stats/3`, with the `dependencies` and `dependents` lists sorted. Each Erlang function
  also has its `method` from `erlang_funs_methods/2`. The warnings come from `stdlib_status_warnings/3`.

  ## Example

      iex> {status, warnings} = client_runtime_status("assets/js/erlang")
      iex> status.elixir_funs_info[{Process, :sleep, 1}].status
      :done
      iex> warnings
      []
  """
  @spec client_runtime_status(Path.t()) ::
          {%{
             module_groups: [{String.t(), [module]}],
             elixir_funs_info: %{mfa => map},
             elixir_modules_info: %{module => map},
             elixir_overview_stats: map,
             erlang_funs_info: %{
               mfa => %{
                 status: :done | :in_progress | :todo,
                 method: :auto | :manual,
                 dependents: [mfa],
                 dependents_count: non_neg_integer()
               }
             },
             erlang_overview_stats: map
           }, [String.t()]}
  def client_runtime_status(erlang_js_dir) do
    %{erlang_deps: stdlib_deps, refused_deps: refused_deps} = stdlib_deps()
    opts = Keyword.put(stdlib_status_opts(), :refused_deps, refused_deps)

    availability = erlang_funs_availability(erlang_js_dir)

    elixir_funs_info = elixir_funs_info(availability, stdlib_deps, opts)

    erlang_funs_info =
      availability
      |> erlang_funs_info(stdlib_deps, opts)
      |> put_erlang_funs_methods(erlang_js_dir)

    status = %{
      module_groups: elixir_stdlib_module_groups(),
      elixir_funs_info: sort_list_values(elixir_funs_info, :dependencies),
      elixir_modules_info: elixir_modules_info(availability, stdlib_deps, opts),
      elixir_overview_stats: elixir_overview_stats(availability, stdlib_deps, opts),
      erlang_funs_info: sort_list_values(erlang_funs_info, :dependents),
      erlang_overview_stats: erlang_overview_stats(availability, stdlib_deps, opts)
    }

    {status, stdlib_status_warnings(availability, stdlib_deps, opts)}
  end

  @doc """
  Aggregates information about Elixir standard library functions and macros.

  ## Parameters

  - `availability` - Map of each Erlang MFA to `:available`, `:partial` or `:missing`, from `erlang_funs_availability/1`
  - `stdlib_deps` - Precomputed Elixir stdlib Erlang dependencies from `elixir_stdlib_erlang_deps/0`
  - `opts` - Keyword list with required keys:
    - `:in_progress_erlang_funs` - List of Erlang MFA tuples currently being ported
    - `:overrides` - Map of Elixir MFA tuples to `{status, progress}` tuples where
      status is one of `:done`, `:in_progress`, or `:todo` and progress is
      an integer between 0 and 100. Both values override the calculated status and progress.
    - `:refused_deps` - Precomputed refused dependencies from `elixir_stdlib_refused_deps/0`

  The status of a function is, in this order of precedence:

  - its status in `:overrides`,
  - `:done` - when all its Erlang dependencies are done (see `erlang_funs_info/3`) and it has no
    refused dependencies,
  - `:in_progress` - when some of its Erlang dependencies are done or in progress,
  - `:todo` - otherwise. A function the bytecode compiler refuses is always here, as it raises on the
    client.

  A refused dependency counts in the progress like an Erlang dependency that isn't done.

  A macro without an override is always `:done`, as it has no dependencies (see
  `elixir_stdlib_erlang_deps/0`).
  """
  @spec elixir_funs_info(
          erlang_funs_availability(),
          %{module => %{{fun, arity} => [mfa]}},
          keyword()
        ) :: %{
          mfa => %{
            status: :done | :in_progress | :todo,
            progress: non_neg_integer(),
            method: :auto | :manual,
            dependencies: [mfa],
            dependencies_count: non_neg_integer()
          }
        }
  def elixir_funs_info(availability, stdlib_deps, opts) do
    in_progress_erlang_funs = Keyword.fetch!(opts, :in_progress_erlang_funs)
    overrides = Keyword.fetch!(opts, :overrides)
    refused_deps = Keyword.fetch!(opts, :refused_deps)

    erlang_funs_info =
      erlang_funs_info(availability, stdlib_deps,
        in_progress_erlang_funs: in_progress_erlang_funs
      )

    for {module, funs} <- stdlib_deps, {{fun, arity}, erlang_deps} <- funs, into: %{} do
      elixir_mfa = {module, fun, arity}

      {status, progress} =
        resolve_elixir_fun_status_and_progess(
          elixir_mfa,
          erlang_deps,
          Map.get(refused_deps, elixir_mfa, []),
          erlang_funs_info,
          overrides
        )

      {elixir_mfa,
       %{
         status: status,
         progress: progress,
         method: elixir_fun_method(elixir_mfa),
         dependencies: erlang_deps,
         dependencies_count: length(erlang_deps)
       }}
    end
  end

  @doc """
  Aggregates information about Elixir standard library modules.

  Includes both functions and macros for each module.

  ## Parameters

  - `availability` - Map of each Erlang MFA to `:available`, `:partial` or `:missing`, from `erlang_funs_availability/1`
  - `stdlib_deps` - Precomputed Elixir stdlib Erlang dependencies from `elixir_stdlib_erlang_deps/0`
  - `opts` - Keyword list with required keys:
    - `:in_progress_erlang_funs` - List of Erlang MFA tuples currently being worked on
    - `:overrides` - Map of Elixir MFA tuples to `{status, progress}` tuples where
      status is one of `:done`, `:in_progress`, or `:todo` and progress is
      an integer between 0 and 100. Both values override the calculated status and progress.
    - `:refused_deps` - Precomputed refused dependencies from `elixir_stdlib_refused_deps/0`

  The status of a module is, in this order of precedence:

  - `:done` - when all its functions are done (see `elixir_funs_info/3`),
  - `:in_progress` - when some of its functions are done or in progress,
  - `:todo` - otherwise.
  """
  @spec elixir_modules_info(
          erlang_funs_availability(),
          %{module => %{{fun, arity} => [mfa]}},
          keyword()
        ) :: %{
          module => %{
            group: String.t(),
            status: :done | :in_progress | :todo,
            progress: non_neg_integer(),
            functions: [{atom, arity}],
            all_fun_count: non_neg_integer(),
            done_fun_count: non_neg_integer(),
            in_progress_fun_count: non_neg_integer(),
            todo_fun_count: non_neg_integer()
          }
        }
  def elixir_modules_info(availability, stdlib_deps, opts) do
    in_progress_erlang_funs = Keyword.fetch!(opts, :in_progress_erlang_funs)
    overrides = Keyword.fetch!(opts, :overrides)
    refused_deps = Keyword.fetch!(opts, :refused_deps)

    elixir_funs_info =
      elixir_funs_info(availability, stdlib_deps,
        in_progress_erlang_funs: in_progress_erlang_funs,
        overrides: overrides,
        refused_deps: refused_deps
      )

    elixir_stdlib_module_groups = elixir_stdlib_module_groups()

    module_to_group = map_module_to_group(elixir_stdlib_module_groups)

    for {_group, modules} <- elixir_stdlib_module_groups, module <- modules, into: %{} do
      group = module_to_group[module]

      funs_and_macros =
        module
        |> documented_funs_and_macros()
        |> Enum.sort()

      module_funs_info =
        for {fun, arity} <- funs_and_macros do
          elixir_funs_info[{module, fun, arity}]
        end

      status = calculate_elixir_module_status(module_funs_info)
      progress = calculate_elixir_module_progress(module_funs_info)
      fun_counts = aggregate_counts_by_status(module_funs_info, "fun", & &1.status)

      {module,
       %{
         group: group,
         status: status,
         progress: progress,
         functions: funs_and_macros,
         all_fun_count: length(funs_and_macros),
         done_fun_count: fun_counts.done_fun_count,
         in_progress_fun_count: fun_counts.in_progress_fun_count,
         todo_fun_count: fun_counts.todo_fun_count
       }}
    end
  end

  @doc """
  Returns overview statistics of Elixir functions porting status.

  ## Parameters

  - `availability` - Map of each Erlang MFA to `:available`, `:partial` or `:missing`, from `erlang_funs_availability/1`
  - `stdlib_deps` - Precomputed Elixir stdlib Erlang dependencies from `elixir_stdlib_erlang_deps/0`
  - `opts` - Keyword list with required keys:
    - `:in_progress_erlang_funs` - List of Erlang MFA tuples currently being ported
    - `:overrides` - Map of Elixir MFA tuples to `{status, progress}` tuples where
      status is one of `:done`, `:in_progress`, or `:todo` and progress is
      an integer between 0 and 100. Both values override the calculated status and progress.
    - `:refused_deps` - Precomputed refused dependencies from `elixir_stdlib_refused_deps/0`
  """
  @spec elixir_overview_stats(
          erlang_funs_availability(),
          %{module => %{{fun, arity} => [mfa]}},
          keyword()
        ) :: %{
          done_fun_count: non_neg_integer(),
          in_progress_fun_count: non_neg_integer(),
          todo_fun_count: non_neg_integer(),
          done_module_count: non_neg_integer(),
          in_progress_module_count: non_neg_integer(),
          todo_module_count: non_neg_integer(),
          progress: non_neg_integer()
        }
  def elixir_overview_stats(availability, stdlib_deps, opts) do
    elixir_funs_info = elixir_funs_info(availability, stdlib_deps, opts)
    fun_status_fetcher = fn {_elixir_mfa, %{status: status}} -> status end
    fun_stats = aggregate_counts_by_status(elixir_funs_info, "fun", fun_status_fetcher)

    elixir_modules_info = elixir_modules_info(availability, stdlib_deps, opts)
    module_status_fetcher = fn {_module, %{status: status}} -> status end

    module_stats =
      aggregate_counts_by_status(elixir_modules_info, "module", module_status_fetcher)

    progress = calculate_elixir_overall_progress(elixir_funs_info)

    fun_stats
    |> Map.merge(module_stats)
    |> Map.put(:progress, progress)
  end

  @doc """
  Returns Erlang dependencies for Elixir standard library modules.

  Analyzes the call graph of selected Elixir standard library modules and identifies
  which Erlang functions they depend on. Includes both functions and macros. 
  Manually ported functions are excluded.

  A macro has no dependencies. It is expanded when the code compiles, so it always works itself, and
  the functions called by the code it expands to have their own status.

  ## Return Structure

  Returns a two-level nested map:
  - **Level 1**: Module (atom) -> functions and macros in that module  
  - **Level 2**: Function/macro key `{name, arity}` -> list of reachable Erlang MFAs

  ## Example

      iex> deps = elixir_stdlib_erlang_deps()
      iex> deps[Kernel][{:hd, 1}]
      [{:erlang, :hd, 1}]
      iex> deps[Kernel][{:to_string, 1}]
      []
  """
  @spec elixir_stdlib_erlang_deps :: %{module => %{{fun, arity} => [mfa]}}
  def elixir_stdlib_erlang_deps, do: stdlib_deps().erlang_deps

  @doc """
  Returns grouped Elixir standard library modules.

  The return value is a list of pairs `{group_name, modules}` where
  `group_name` is a string and `modules` is a list of Elixir module atoms.

  Modules that are not available in the current Elixir version are automatically filtered out.
  """
  @spec elixir_stdlib_module_groups() :: [{String.t(), [module]}]
  def elixir_stdlib_module_groups do
    Enum.map(@elixir_stdlib_module_groups, fn {group_name, modules} ->
      available_modules = Enum.filter(modules, &Code.ensure_loaded?/1)
      {group_name, available_modules}
    end)
  end

  @doc """
  Returns the functions the bytecode compiler refuses that each function of the selected Elixir
  standard library modules depends on, directly or not. Such a function raises on the client, and it
  depends on itself. Only the functions with such a dependency are in the map.

  What a protocol can dispatch to counts, as for the Erlang dependencies, so a function that calls
  `Enumerable` depends on the refused functions of all its implementations.

  The map is empty when the bytecode compiler compiles all the functions they depend on.

  ## Example

      iex> elixir_stdlib_refused_deps()
      %{}
  """
  @spec elixir_stdlib_refused_deps :: %{mfa => [mfa]}
  def elixir_stdlib_refused_deps, do: stdlib_deps().refused_deps

  # The same for the given call graph of the standard library, so that a test can give one with
  # refused functions.
  @doc false
  @spec elixir_stdlib_refused_deps(CallGraph.t()) :: %{mfa => [mfa]}
  def elixir_stdlib_refused_deps(call_graph), do: stdlib_deps(call_graph).refused_deps

  @doc """
  Returns whether each Erlang function of the Elixir standard library's call graph runs on the
  client, on the running Elixir and Erlang/OTP versions.

  The call graph is the one `build_stdlib_call_graph/0` builds, grown with the calls of the
  functions compiled from each Erlang module it reaches (see `Hologram.Compiler.CompiledErlang.info/3`)
  until it reaches no new Erlang module. A function is:

  - `:missing` - when it is neither ported by hand in the given Erlang JS dir nor compiled from its
    BEAM file, or when it always needs OTP's file server, which the client doesn't have,
  - `:partial` - when it is ported or compiled, but some function it calls, directly or not,
    through Erlang or Elixir functions, is missing, or is an Elixir function the bytecode compiler
    refuses,
  - `:available` - otherwise.

  Dynamic calls the compiler can't resolve aren't followed. Elixir functions have no entry.

  ## Parameters

  - `erlang_js_dir` - Path to the directory containing manually ported Erlang functions JavaScript files in the Hologram library

  ## Returns

  A map with an entry for every Erlang function in the grown call graph, which holds more than the
  standard library's functions reach.

  ## Example

      iex> availability = erlang_funs_availability("assets/js/erlang")
      iex> availability[{:erlang, :+, 2}]
      :available
  """
  @spec erlang_funs_availability(Path.t()) :: erlang_funs_availability()
  def erlang_funs_availability(erlang_js_dir) do
    call_graph = start_stdlib_call_graph()
    refused_mfas = refused_elixir_mfas(call_graph)
    built_modules = grow_erlang_modules(call_graph, erlang_js_dir, %{})
    graph = CallGraph.get_graph(call_graph)
    CallGraph.stop(call_graph)

    erlang_mfas =
      graph.vertices
      |> Map.keys()
      |> Enum.filter(&erlang_fun_vertex?/1)

    missing_mfas =
      Enum.reject(erlang_mfas, fn {module, fun, arity} = mfa ->
        %{info: info, hand_ported: hand_ported} = Map.fetch!(built_modules, module)

        mfa not in @file_server_mfas and
          (MapSet.member?(hand_ported, {fun, arity}) or
             CompiledErlang.compiled?(info, {fun, arity}))
      end)

    missing_set = MapSet.new(missing_mfas)

    reaching_missing_set =
      graph
      |> Digraph.reaching(missing_mfas ++ refused_mfas)
      |> MapSet.new()

    Map.new(erlang_mfas, fn mfa ->
      cond do
        MapSet.member?(missing_set, mfa) -> {mfa, :missing}
        MapSet.member?(reaching_missing_set, mfa) -> {mfa, :partial}
        true -> {mfa, :available}
      end
    end)
  end

  @doc """
  Aggregates information about Erlang functions used by Elixir stdlib.

  ## Parameters

  - `availability` - Map of each Erlang MFA to `:available`, `:partial` or `:missing`, from `erlang_funs_availability/1`
  - `stdlib_deps` - Precomputed Elixir stdlib Erlang dependencies from `elixir_stdlib_erlang_deps/0`
  - `opts` - Keyword list with required keys:
    - `:in_progress_erlang_funs` - List of MFA tuples currently being ported

  The status of a function is, in this order of precedence:

  - `:done` - when it is `:available`,
  - `:in_progress` - when it is in `:in_progress_erlang_funs`,
  - `:todo` - otherwise, when it is `:partial` or `:missing`.

  Raises when the availability map lacks an Erlang function of `stdlib_deps`.
  """
  @spec erlang_funs_info(
          erlang_funs_availability(),
          %{module => %{{fun, arity} => [mfa]}},
          keyword()
        ) :: %{
          mfa => %{
            status: :done | :in_progress | :todo,
            dependents: [mfa],
            dependents_count: non_neg_integer()
          }
        }
  def erlang_funs_info(availability, stdlib_deps, opts) do
    in_progress_erlang_funs_set =
      opts
      |> Keyword.fetch!(:in_progress_erlang_funs)
      |> MapSet.new()

    stdlib_deps
    |> dependents_by_erlang_mfa()
    |> Enum.map(fn {erlang_mfa, dependents} ->
      unique_dependents = Enum.uniq(dependents)

      status =
        calculate_erlang_fun_status(
          erlang_mfa,
          Map.fetch!(availability, erlang_mfa),
          in_progress_erlang_funs_set
        )

      {erlang_mfa,
       %{
         status: status,
         dependents: unique_dependents,
         dependents_count: length(unique_dependents)
       }}
    end)
    |> Enum.into(%{})
  end

  @doc """
  Returns how each of the given Erlang functions gets to the client, on the running Elixir and
  Erlang/OTP versions. The method of a function is:

  - `:auto` - when it is compiled from its BEAM file, even when some function it calls is missing
    (see `erlang_funs_availability/1`),
  - `:manual` - when it is ported by hand, or neither ported nor compiled, as porting it by hand is
    the only way left for it.

  ## Parameters

  - `mfas` - List of Erlang MFA tuples
  - `erlang_js_dir` - Path to the directory containing manually ported Erlang functions JavaScript files in the Hologram library

  ## Example

      iex> erlang_funs_methods([{:elixir_aliases, :concat, 1}, {:lists, :keyfind, 3}], "assets/js/erlang")
      %{{:elixir_aliases, :concat, 1} => :auto, {:lists, :keyfind, 3} => :manual}
  """
  @spec erlang_funs_methods([mfa], Path.t()) :: %{mfa => :auto | :manual}
  def erlang_funs_methods(mfas, erlang_js_dir) do
    infos =
      mfas
      |> Enum.map(fn {module, _fun, _arity} -> module end)
      |> Enum.uniq()
      |> TaskUtils.map_concurrently(&{&1, CompiledErlang.info(&1, erlang_js_dir)})
      |> Map.new()

    Map.new(mfas, fn {module, fun, arity} = mfa ->
      if CompiledErlang.compiled?(infos[module], {fun, arity}) do
        {mfa, :auto}
      else
        {mfa, :manual}
      end
    end)
  end

  @doc """
  Returns overview statistics of Erlang functions porting status.

  ## Parameters

  - `availability` - Map of each Erlang MFA to `:available`, `:partial` or `:missing`, from `erlang_funs_availability/1`
  - `stdlib_deps` - Precomputed Elixir stdlib Erlang dependencies from `elixir_stdlib_erlang_deps/0`
  - `opts` - Keyword list with required keys:
    - `:in_progress_erlang_funs` - List of Erlang MFA tuples currently being ported
  """
  @spec erlang_overview_stats(
          erlang_funs_availability(),
          %{module => %{{fun, arity} => [mfa]}},
          keyword()
        ) :: %{
          done_fun_count: non_neg_integer(),
          in_progress_fun_count: non_neg_integer(),
          todo_fun_count: non_neg_integer(),
          progress: non_neg_integer()
        }
  def erlang_overview_stats(availability, stdlib_deps, opts) do
    erlang_funs_info = erlang_funs_info(availability, stdlib_deps, opts)

    status_fetcher = fn {_mfa, %{status: status}} -> status end
    stats = aggregate_counts_by_status(erlang_funs_info, "fun", status_fetcher)

    fun_count = map_size(erlang_funs_info)

    progress =
      if fun_count > 0 do
        round(stats.done_fun_count * 100 / fun_count)
      else
        0
      end

    Map.put(stats, :progress, progress)
  end

  @doc """
  Lists all manually ported Erlang functions.

  ## Parameters

  - `erlang_js_dir` - Path to the directory containing manually ported Erlang functions JavaScript files in the Hologram library

  ## Returns

  A list of MFAs (module, function, arity tuples).

  ## Example

      iex> list_ported_erlang_funs("assets/js/erlang")
      [{:erlang, :*, 2}, {:lists, :keyfind, 3}, {:maps, :get, 2}, ...]
  """
  @spec list_ported_erlang_funs(Path.t()) :: [mfa]
  def list_ported_erlang_funs(erlang_js_dir) do
    erlang_js_dir
    |> File.ls!()
    |> Enum.flat_map(fn file ->
      module = extract_module_name(file)

      module
      |> CompiledErlang.hand_ported_functions(erlang_js_dir)
      |> Enum.map(fn {fun, arity} -> {module, fun, arity} end)
    end)
  end

  @doc """
  Returns the hand-written labels of the Elixir standard library's status, as the opts that
  `elixir_funs_info/3`, `elixir_modules_info/3`, `elixir_overview_stats/3`, `erlang_funs_info/3` and
  `erlang_overview_stats/3` take. The ones for Elixir also need `:refused_deps`, which isn't
  hand-written (see `elixir_stdlib_refused_deps/0`).

  ## Example

      iex> stdlib_status_opts()
      [
        in_progress_erlang_funs: [],
        overrides: %{{File, :open, 1} => {:in_progress, 50}, ...}
      ]
  """
  @spec stdlib_status_opts :: keyword()
  def stdlib_status_opts, do: @stdlib_status_opts

  @doc """
  Returns the warnings about the hand-written labels that the running Elixir and Erlang/OTP versions
  contradict or don't need.

  ## Parameters

  - `availability` - Map of each Erlang MFA to `:available`, `:partial` or `:missing`, from `erlang_funs_availability/1`
  - `stdlib_deps` - Precomputed Elixir stdlib Erlang dependencies from `elixir_stdlib_erlang_deps/0`
  - `opts` - The labels, in the form `stdlib_status_opts/0` returns them

  ## Returns

  A list with a warning for each:

  - in progress Erlang function that no Elixir function depends on,
  - in progress Erlang function that is `:available`,
  - overridden Elixir function that doesn't exist.
  """
  @spec stdlib_status_warnings(
          erlang_funs_availability(),
          %{module => %{{fun, arity} => [mfa]}},
          keyword()
        ) :: [String.t()]
  def stdlib_status_warnings(availability, stdlib_deps, opts) do
    dependents = dependents_by_erlang_mfa(stdlib_deps)
    overrides = Keyword.fetch!(opts, :overrides)

    in_progress_warnings =
      opts
      |> Keyword.fetch!(:in_progress_erlang_funs)
      |> Enum.flat_map(fn mfa ->
        cond do
          not Map.has_key?(dependents, mfa) ->
            ["#{format_mfa(mfa)} is labeled in progress but no Elixir function depends on it"]

          availability[mfa] == :available ->
            ["#{format_mfa(mfa)} is labeled in progress but is done, as it runs on the client"]

          true ->
            []
        end
      end)

    override_warnings =
      for {{module, fun, arity} = mfa, _override} <- overrides,
          not match?(%{^module => %{{^fun, ^arity} => _deps}}, stdlib_deps),
          do: "#{format_mfa(mfa)} has an override but doesn't exist"

    in_progress_warnings ++ override_warnings
  end

  # sobelow_skip ["DOS.BinToAtom"]
  defp aggregate_counts_by_status(items_info, item_type, status_fetcher) do
    Enum.reduce(
      items_info,
      # credo:disable-for-lines:5 Credo.Check.Warning.UnsafeToAtom
      %{
        "done_#{item_type}_count": 0,
        "in_progress_#{item_type}_count": 0,
        "todo_#{item_type}_count": 0
      },
      fn item_info, acc ->
        status = status_fetcher.(item_info)
        count_key = String.to_existing_atom("#{status}_#{item_type}_count")
        Map.update!(acc, count_key, &(&1 + 1))
      end
    )
  end

  defp calculate_elixir_fun_progress([], [], _erlang_funs_info), do: 100

  defp calculate_elixir_fun_progress(erlang_deps, refused_deps, erlang_funs_info) do
    done_dep_count = Enum.count(erlang_deps, &(erlang_funs_info[&1].status == :done))
    round(done_dep_count * 100 / (length(erlang_deps) + length(refused_deps)))
  end

  defp calculate_elixir_fun_status(erlang_deps, refused_deps, erlang_funs_info) do
    cond do
      refused_deps == [] and Enum.all?(erlang_deps, &(erlang_funs_info[&1].status == :done)) ->
        :done

      Enum.any?(erlang_deps, &(erlang_funs_info[&1].status in [:done, :in_progress])) ->
        :in_progress

      true ->
        :todo
    end
  end

  defp calculate_elixir_module_progress(elixir_funs_info)

  defp calculate_elixir_module_progress([]), do: 100

  defp calculate_elixir_module_progress(elixir_funs_info) do
    progress_sum = Enum.reduce(elixir_funs_info, 0, &(&2 + &1.progress))
    round(progress_sum / length(elixir_funs_info))
  end

  defp calculate_elixir_module_status(elixir_funs_info) do
    cond do
      Enum.all?(elixir_funs_info, &(&1.status == :done)) ->
        :done

      Enum.any?(elixir_funs_info, &(&1.status in [:done, :in_progress])) ->
        :in_progress

      true ->
        :todo
    end
  end

  # Calculate progress as average of function progresses
  defp calculate_elixir_overall_progress(elixir_funs_info) do
    fun_count = map_size(elixir_funs_info)

    if fun_count > 0 do
      total_progress =
        Enum.reduce(elixir_funs_info, 0, fn {_elixir_mfa, info}, acc ->
          acc + info.progress
        end)

      round(total_progress / fun_count)
    else
      0
    end
  end

  defp calculate_erlang_fun_status(erlang_mfa, availability, in_progress_erlang_funs_set) do
    cond do
      availability == :available -> :done
      MapSet.member?(in_progress_erlang_funs_set, erlang_mfa) -> :in_progress
      true -> :todo
    end
  end

  # Build a map of erlang_mfa => list of elixir mfas that depend on it
  defp dependents_by_erlang_mfa(modules_map) do
    for {module, funs} <- modules_map,
        {{fun, arity}, erlang_mfas} <- funs,
        erlang_mfa <- erlang_mfas,
        reduce: %{} do
      acc ->
        Map.update(acc, erlang_mfa, [{module, fun, arity}], fn existing ->
          [{module, fun, arity} | existing]
        end)
    end
  end

  defp documented_funs_and_macros(module) do
    :functions
    |> module.__info__()
    |> Enum.concat(module.__info__(:macros))
    |> filter_out_internal()
  end

  defp elixir_fun_method(elixir_mfa) do
    if elixir_mfa in CallGraph.manually_ported_elixir_mfas() do
      :manual
    else
      :auto
    end
  end

  # An Erlang function vertex: an MFA of a module without the Elixir prefix, built from its BEAM file
  # like in the compiler, that is no records vertex, no OTP vertex and no option vertex. A module with
  # no BEAM file counts too: none of its functions can run on the client.
  defp erlang_fun_vertex?({module, _fun, _arity} = mfa) do
    not Reflection.alias?(module) and not CallGraph.option_vertex?(mfa) and
      not CallGraph.otp_vertex?(mfa) and not CallGraph.records_vertex?(mfa)
  end

  defp erlang_fun_vertex?(_vertex), do: false

  # The OTP vertex of a module without the Elixir prefix, which gets its edges to the module's
  # callbacks when the module is built.
  defp erlang_otp_vertex?({module, _fun, _arity} = vertex) do
    CallGraph.otp_vertex?(vertex) and not Reflection.alias?(module)
  end

  defp erlang_otp_vertex?(_vertex), do: false

  # The call graph's functions of Erlang modules that exist, built from their BEAM files or not.
  defp existing_erlang_mfas(graph) do
    mfas =
      graph.vertices
      |> Map.keys()
      |> Enum.filter(&erlang_fun_vertex?/1)

    erlang_modules =
      mfas
      |> Enum.map(fn {module, _fun, _arity} -> module end)
      |> Enum.uniq()
      |> Enum.filter(&Reflection.erlang_module?/1)
      |> MapSet.new()

    mfas
    |> Enum.filter(fn {module, _fun, _arity} -> MapSet.member?(erlang_modules, module) end)
    |> MapSet.new()
  end

  # The port files are the library's own. A ported module may not be loaded yet, so its name may not
  # exist as an atom.
  # sobelow_skip ["DOS.StringToAtom"]
  defp extract_module_name(filename) do
    filename
    |> Path.basename(".mjs")
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    |> String.to_atom()
  end

  defp filter_out_internal(funs_and_macros) do
    Enum.reject(funs_and_macros, fn {fun, _arity} ->
      fun
      |> to_string()
      |> String.starts_with?("__")
    end)
  end

  defp format_mfa({module, fun, arity}) do
    Exception.format_mfa(module, fun, arity)
  end

  # Adds the edges of the compiled functions of every Erlang module the call graph's Erlang function and
  # OTP vertices name and that isn't built yet, round after round, until no new Erlang module shows up.
  # Returns the info and hand-ported functions of each built module.
  defp grow_erlang_modules(call_graph, erlang_js_dir, built_modules) do
    new_modules =
      call_graph
      |> CallGraph.vertices()
      |> Enum.filter(&(erlang_fun_vertex?(&1) or erlang_otp_vertex?(&1)))
      |> Enum.map(fn {module, _fun, _arity} -> module end)
      |> Enum.uniq()
      |> Enum.reject(&Map.has_key?(built_modules, &1))

    if new_modules == [] do
      built_modules
    else
      newly_built_modules =
        new_modules
        |> TaskUtils.map_concurrently(fn module ->
          info = CompiledErlang.info(module, erlang_js_dir)
          hand_ported = CompiledErlang.hand_ported_functions(module, erlang_js_dir)

          CallGraph.build_beam_module(call_graph, module, info, nil)

          {module, %{info: info, hand_ported: hand_ported}}
        end)
        |> Map.new()

      grow_erlang_modules(
        call_graph,
        erlang_js_dir,
        Map.merge(built_modules, newly_built_modules)
      )
    end
  end

  # Build a map of module => group
  defp map_module_to_group(module_groups) do
    module_groups
    |> Enum.flat_map(fn {group, modules} ->
      Enum.map(modules, fn module -> {module, group} end)
    end)
    |> Enum.into(%{})
  end

  # A vertex of an Elixir module from an OTP app other than :elixir.
  defp non_stdlib_elixir_mfa?({module, _fun, _arity}) do
    Reflection.elixir_module?(module) &&
      match?({:ok, app} when app != :elixir, :application.get_application(module))
  end

  defp non_stdlib_elixir_mfa?(_non_mfa), do: false

  defp put_erlang_funs_methods(erlang_funs_info, erlang_js_dir) do
    methods =
      erlang_funs_info
      |> Map.keys()
      |> erlang_funs_methods(erlang_js_dir)

    Map.new(erlang_funs_info, fn {mfa, info} ->
      {mfa, Map.put(info, :method, methods[mfa])}
    end)
  end

  # The functions of the call graph's Elixir modules that the bytecode compiler refuses. A hand-ported
  # one is skipped too, but runs on the client.
  defp refused_elixir_mfas(call_graph) do
    manually_ported_mfas = MapSet.new(CallGraph.manually_ported_elixir_mfas())

    for {module, info} <- PLT.get_all(call_graph.erlang_info_plt),
        {fun, arity} <- info.skipped,
        mfa = {module, fun, arity},
        not MapSet.member?(manually_ported_mfas, mfa),
        do: mfa
  end

  defp resolve_elixir_fun_status_and_progess(
         elixir_mfa,
         erlang_deps,
         refused_deps,
         erlang_funs_info,
         overrides
       ) do
    calculated_status = calculate_elixir_fun_status(erlang_deps, refused_deps, erlang_funs_info)

    calculated_progress =
      calculate_elixir_fun_progress(erlang_deps, refused_deps, erlang_funs_info)

    # Apply status and progress overrides if present
    case Map.get(overrides, elixir_mfa) do
      {override_status, override_progress} -> {override_status, override_progress}
      nil -> {calculated_status, calculated_progress}
    end
  end

  # The lists come in a different order on each run, which would make equal statuses differ.
  defp sort_list_values(funs_info, key) do
    Map.new(funs_info, fn {mfa, info} -> {mfa, Map.update!(info, key, &Enum.sort/1)} end)
  end

  # Builds the call graph of the Elixir standard library from the BEAM files of its modules, without
  # the vertices of non-stdlib Elixir modules (keeps only :elixir app and Erlang modules). The modules
  # include the internal ones (e.g. String.Break), besides the documented ones.
  defp start_stdlib_call_graph do
    stdlib_modules = Reflection.list_std_lib_elixir_modules()

    call_graph =
      [
        erlang_info_plt: PLT.start(),
        erlang_js_dir: @erlang_js_dir,
        module_info_plt: Compiler.build_module_info_plt!(PLT.start(), nil)
      ]
      |> CallGraph.start()
      |> Compiler.patch_erlang_modules!(PLT.start(), stdlib_modules)
      |> CallGraph.add_non_discoverable_edges()
      |> CallGraph.remove_manually_ported_mfas()

    non_stdlib_elixir_mfas =
      call_graph
      |> CallGraph.vertices()
      |> Enum.filter(&non_stdlib_elixir_mfa?/1)

    CallGraph.remove_vertices(call_graph, non_stdlib_elixir_mfas)

    # The build gives a refused function a vertex only when another function calls it.
    call_graph
    |> refused_elixir_mfas()
    |> Enum.each(&CallGraph.add_vertex(call_graph, &1))

    call_graph
  end

  # The Erlang and the refused dependencies of each documented function and macro (see
  # elixir_stdlib_erlang_deps/0 and elixir_stdlib_refused_deps/0), from one call graph, since it takes
  # seconds to build.
  defp stdlib_deps do
    call_graph = start_stdlib_call_graph()
    deps = stdlib_deps(call_graph)
    CallGraph.stop(call_graph)

    deps
  end

  defp stdlib_deps(call_graph) do
    refused_mfas =
      call_graph
      |> refused_elixir_mfas()
      |> MapSet.new()

    graph = CallGraph.get_graph(call_graph)

    # Listed once, since asking the code server about every function each one reaches takes most of
    # a minute.
    erlang_mfas = existing_erlang_mfas(graph)

    deps =
      for {_group, modules} <- elixir_stdlib_module_groups(),
          module <- modules,
          {fun, arity} <- documented_funs_and_macros(module) do
        mfa = {module, fun, arity}
        reachable_vertices = Digraph.reachable(graph, [mfa])
        reachable_erlang_mfas = Enum.filter(reachable_vertices, &MapSet.member?(erlang_mfas, &1))

        reachable_refused_mfas =
          Enum.filter(reachable_vertices, &MapSet.member?(refused_mfas, &1))

        {mfa, reachable_erlang_mfas, reachable_refused_mfas}
      end

    # A module with no functions has an entry too.
    no_deps =
      for {_group, modules} <- elixir_stdlib_module_groups(), module <- modules, into: %{} do
        {module, %{}}
      end

    erlang_deps =
      Enum.reduce(deps, no_deps, fn {{module, fun, arity}, erlang_mfas, _refused_mfas}, acc ->
        put_in(acc[module][{fun, arity}], erlang_mfas)
      end)

    refused_deps =
      for {mfa, _erlang_mfas, [_mfa | _rest] = refused_mfas} <- deps,
          into: %{},
          do: {mfa, refused_mfas}

    %{erlang_deps: erlang_deps, refused_deps: refused_deps}
  end
end
