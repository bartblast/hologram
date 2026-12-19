defmodule Hologram.Framework do
  @moduledoc false

  alias Hologram.Commons.TaskUtils
  alias Hologram.Compiler
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Compiler.Digraph
  alias Hologram.Reflection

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

  @stdlib_macro_deps %{
    {Agent, :__using__, 1} => [],
    {Application, :__using__, 1} => [],
    {Application, :compile_env, 2} => [{Application, :compile_env, 3}],
    {Application, :compile_env, 3} => [{Application, :compile_env, 4}],
    {Application, :compile_env!, 2} => [{Application, :compile_env!, 3}],
    {Bitwise, :__using__, 1} => [],
    {Config, :config_env, 0} => [{Config, :__env__!, 0}],
    {Config, :config_target, 0} => [{Config, :__target__!, 0}],
    {Config, :import_config, 1} => [{Config, :__import__!, 1}],
    {DynamicSupervisor, :__using__, 1} => [],
    {GenServer, :__before_compile__, 1} => [],
    {GenServer, :__using__, 1} => [],
    {Inspect, :__deriving__, 2} => [],
    {Inspect.Algebra, :is_doc, 1} => [
      {Kernel, :==, 2},
      {Kernel, :and, 2},
      {Kernel, :elem, 2},
      {Kernel, :is_binary, 1},
      {Kernel, :is_list, 1},
      {Kernel, :is_tuple, 1},
      {Kernel, :or, 2},
      {:erlang, :"=:=", 2}
    ],
    {Integer, :is_even, 1} => [
      {Bitwise, :&&&, 2},
      {Kernel, :==, 2},
      {Kernel, :and, 2},
      {Kernel, :is_integer, 1}
    ],
    {Integer, :is_odd, 1} => [
      {Bitwise, :&&&, 2},
      {Kernel, :==, 2},
      {Kernel, :and, 2},
      {Kernel, :is_integer, 1}
    ],
    {Kernel, :!, 1} => [{:erlang, :"=:=", 2}],
    {Kernel, :&&, 2} => [{Kernel.SpecialForms, :case, 2}, {:erlang, :"=:=", 2}],
    {Kernel, :.., 0} => [
      {Kernel.SpecialForms, :%, 2},
      {Kernel.SpecialForms, :%{}, 1},
      {Range, :new, 3}
    ],
    {Kernel, :.., 2} => [
      {Kernel.SpecialForms, :%, 2},
      {Kernel.SpecialForms, :%{}, 1},
      {Range, :new, 2},
      {:erlang, :>, 2},
      {:erlang, :map_get, 2}
    ],
    {Kernel, :..//, 3} => [
      {Kernel.SpecialForms, :%, 2},
      {Kernel.SpecialForms, :%{}, 1},
      {Range, :new, 3}
    ],
    {Kernel, :<>, 2} => [{Kernel.SpecialForms, :unquote_splicing, 1}],
    {Kernel, :@, 1} => [],
    {Kernel, :alias!, 1} => [],
    {Kernel, :and, 2} => [{:erlang, :error, 1}],
    {Kernel, :binding, 0} => [{Kernel, :binding, 1}],
    {Kernel, :binding, 1} => [],
    {Kernel, :dbg, 0} => [{Kernel, :dbg, 2}],
    {Kernel, :dbg, 1} => [{Kernel, :dbg, 2}],
    {Kernel, :dbg, 2} => [{Kernel, :binding, 0}],
    {Kernel, :def, 1} => [{Kernel, :def, 2}],
    {Kernel, :def, 2} => [],
    {Kernel, :defdelegate, 2} => [],
    {Kernel, :defexception, 1} => [],
    {Kernel, :defguard, 1} => [],
    {Kernel, :defguardp, 1} => [],
    {Kernel, :defimpl, 2} => [{Kernel, :defimpl, 3}],
    {Kernel, :defimpl, 3} => [],
    {Kernel, :defmacro, 1} => [{Kernel, :defmacro, 2}],
    {Kernel, :defmacro, 2} => [],
    {Kernel, :defmacrop, 1} => [{Kernel, :defmacrop, 2}],
    {Kernel, :defmacrop, 2} => [],
    {Kernel, :defmodule, 2} => [],
    {Kernel, :defoverridable, 1} => [],
    {Kernel, :defp, 1} => [{Kernel, :defp, 2}],
    {Kernel, :defp, 2} => [],
    {Kernel, :defprotocol, 2} => [],
    {Kernel, :defstruct, 1} => [],
    {Kernel, :destructure, 2} => [{Kernel.SpecialForms, :=, 2}, {Kernel.Utils, :destructure, 2}],
    {Kernel, :get_and_update_in, 2} => [
      {Access, :get_and_update, 3},
      {Kernel.SpecialForms, :fn, 1},
      {Map, :get_and_update!, 3}
    ],
    {Kernel, :get_in, 1} => [
      {Kernel.SpecialForms, :%{}, 1},
      {Kernel.SpecialForms, :case, 2},
      {:erlang, :error, 1}
    ],
    {Kernel, :if, 2} => [{Kernel.SpecialForms, :case, 2}, {:erlang, :"=:=", 2}],
    {Kernel, :in, 2} => [
      # On Elixir 1.20 "in" expands to Enum.__in__/2, which Elixir 1.19 doesn't have.
      # Enum.member?/2 stands in for it, since on 1.20 it's a thin wrapper around it.
      {Enum, :member?, 2},
      {Kernel, :-, 2},
      {Kernel.SpecialForms, :=, 2},
      {:erlang, :<, 2},
      {:erlang, :"=:=", 2},
      {:erlang, :"=<", 2},
      {:erlang, :>, 2},
      {:erlang, :>=, 2},
      {:erlang, :is_integer, 1},
      {:erlang, :rem, 2},
      {:lists, :foldl, 3},
      {:lists, :map, 2},
      {:lists, :member, 2}
    ],
    {Kernel, :is_exception, 1} => [
      {Kernel, :==, 2},
      {Kernel, :and, 2},
      {Kernel, :is_atom, 1},
      {Kernel, :is_map, 1},
      {Kernel.SpecialForms, :%, 2},
      {:erlang, :is_map_key, 2},
      {:erlang, :map_get, 2}
    ],
    {Kernel, :is_exception, 2} => [
      {Kernel, :==, 2},
      {Kernel, :and, 2},
      {Kernel, :is_atom, 1},
      {Kernel, :is_map, 1},
      {Kernel, :or, 2},
      {Kernel, :raise, 1},
      {Kernel.SpecialForms, :%, 2},
      {Kernel.SpecialForms, :^, 1},
      {Kernel.SpecialForms, :case, 2},
      {:erlang, :is_map_key, 2},
      {:erlang, :map_get, 2}
    ],
    {Kernel, :is_nil, 1} => [{Kernel, :==, 2}],
    {Kernel, :is_non_struct_map, 1} => [
      {Kernel, :and, 2},
      {Kernel, :is_atom, 1},
      {Kernel, :is_map, 1},
      {Kernel, :not, 1},
      {Kernel.SpecialForms, :%, 2},
      {Kernel.SpecialForms, :%{}, 1},
      {:erlang, :is_map_key, 2},
      {:erlang, :map_get, 2}
    ],
    {Kernel, :is_struct, 1} => [
      {Kernel, :and, 2},
      {Kernel, :is_atom, 1},
      {Kernel, :is_map, 1},
      {Kernel.SpecialForms, :%, 2},
      {:erlang, :is_map_key, 2},
      {:erlang, :map_get, 2}
    ],
    {Kernel, :is_struct, 2} => [
      {Kernel, :==, 2},
      {Kernel, :and, 2},
      {Kernel, :is_atom, 1},
      {Kernel, :is_map, 1},
      {Kernel, :or, 2},
      {Kernel, :raise, 1},
      {Kernel.SpecialForms, :%{}, 1},
      {Kernel.SpecialForms, :^, 1},
      {:erlang, :is_map_key, 2},
      {:erlang, :map_get, 2}
    ],
    {Kernel, :match?, 2} => [{Kernel.SpecialForms, :case, 2}],
    {Kernel, :or, 2} => [
      {Kernel.SpecialForms, :case, 2},
      {:erlang, :error, 1}
    ],
    {Kernel, :pop_in, 1} => [
      {Access, :get_and_update, 3},
      {Access, :pop, 2},
      {Kernel.SpecialForms, :case, 2},
      {Map, :get_and_update!, 3}
    ],
    {Kernel, :put_in, 2} => [
      {Kernel.SpecialForms, :fn, 1},
      {Map, :update!, 3},
      {:erlang, :element, 2}
    ],
    {Kernel, :raise, 1} => [
      {Kernel.Utils, :raise, 1},
      {RuntimeError, :exception, 1},
      {:erlang, :error, 3}
    ],
    {Kernel, :raise, 2} => [{:erlang, :error, 1}],
    {Kernel, :reraise, 2} => [
      {Kernel.Utils, :raise, 1},
      {RuntimeError, :exception, 1},
      {:erlang, :raise, 3}
    ],
    {Kernel, :reraise, 3} => [{:erlang, :raise, 3}],
    {Kernel, :sigil_C, 2} => [],
    {Kernel, :sigil_D, 2} => [
      {Kernel.SpecialForms, :%, 2},
      {Kernel.SpecialForms, :unquote_splicing, 1}
    ],
    {Kernel, :sigil_N, 2} => [
      {Kernel.SpecialForms, :%, 2},
      {Kernel.SpecialForms, :unquote_splicing, 1}
    ],
    {Kernel, :sigil_R, 2} => [{Regex, :compile!, 2}],
    {Kernel, :sigil_S, 2} => [],
    {Kernel, :sigil_T, 2} => [
      {Kernel.SpecialForms, :%, 2},
      {Kernel.SpecialForms, :unquote_splicing, 1}
    ],
    {Kernel, :sigil_U, 2} => [
      {Kernel.SpecialForms, :%, 2},
      {Kernel.SpecialForms, :unquote_splicing, 1}
    ],
    {Kernel, :sigil_W, 2} => [
      {String, :split, 1},
      {String, :to_atom, 1},
      {String, :to_charlist, 1},
      {:lists, :map, 2}
    ],
    {Kernel, :sigil_c, 2} => [{List, :to_charlist, 1}],
    {Kernel, :sigil_r, 2} => [{Regex, :compile!, 2}],
    {Kernel, :sigil_s, 2} => [{Kernel.SpecialForms, :<<>>, 1}],
    {Kernel, :sigil_w, 2} => [
      {String, :split, 1},
      {String, :to_atom, 1},
      {String, :to_charlist, 1},
      {:lists, :map, 2}
    ],
    {Kernel, :tap, 2} => [{Kernel.SpecialForms, :=, 2}],
    {Kernel, :then, 2} => [{Kernel.SpecialForms, :., 2}],
    {Kernel, :to_char_list, 1} => [{Kernel, :to_charlist, 1}],
    {Kernel, :to_charlist, 1} => [{List.Chars, :to_charlist, 1}],
    {Kernel, :to_string, 1} => [{String.Chars, :to_string, 1}],
    {Kernel, :unless, 2} => [{Kernel, :if, 2}],
    {Kernel, :update_in, 2} => [
      {Kernel.SpecialForms, :., 2},
      {Kernel.SpecialForms, :fn, 1},
      {Map, :update!, 3},
      {:erlang, :element, 2}
    ],
    {Kernel, :use, 1} => [{Kernel, :use, 2}],
    {Kernel, :use, 2} => [
      {Kernel.SpecialForms, :., 2},
      {Kernel.SpecialForms, :require, 2},
      {Kernel.SpecialForms, :unquote_splicing, 1}
    ],
    {Kernel, :var!, 1} => [{Kernel, :var!, 2}],
    {Kernel, :var!, 2} => [],
    {Kernel, :|>, 2} => [],
    {Kernel, :||, 2} => [{Kernel.SpecialForms, :case, 2}, {:erlang, :"=:=", 2}],
    {Protocol, :def, 1} => [],
    {Protocol, :derive, 2} => [{Protocol, :derive, 3}],
    {Protocol, :derive, 3} => [],
    {Record, :defrecord, 2} => [{Record, :defrecord, 3}],
    {Record, :defrecord, 3} => [],
    {Record, :defrecordp, 2} => [{Record, :defrecordp, 3}],
    {Record, :defrecordp, 3} => [],
    {Record, :is_record, 1} => [
      {Kernel, :>, 2},
      {Kernel, :and, 2},
      {Kernel, :elem, 2},
      {Kernel, :is_atom, 1},
      {Kernel, :is_tuple, 1},
      {Kernel, :tuple_size, 1}
    ],
    {Record, :is_record, 2} => [
      {Kernel, :==, 2},
      {Kernel, :>, 2},
      {Kernel, :and, 2},
      {Kernel, :elem, 2},
      {Kernel, :is_atom, 1},
      {Kernel, :is_tuple, 1},
      {Kernel, :tuple_size, 1}
    ],
    {Supervisor, :__using__, 1} => [],
    {Task, :__using__, 1} => []
  }

  @stdlib_status_opts [
    in_progress_erlang_funs: [
      {:erlang, :exit, 2}
    ],
    # Both go when the client supports receive, which Process.sleep/1 is built on
    overrides: %{
      {Kernel.SpecialForms, :receive, 1} => {:todo, 0},
      {Process, :sleep, 1} => {:todo, 0}
    }
  ]

  @doc """
  Builds a call graph for Elixir standard library with macro dependencies.

  ## Parameters

  - `macro_deps` - Map of macro dependencies where keys are MFA tuples and values are lists of MFA tuples they depend on.
    Edges from the key to each value in the list will be injected into the call graph.

  ## Returns

  A directed graph containing call relationships between Elixir stdlib functions/macros and their dependencies.
  Only includes functions from Elixir stdlib modules (`:elixir` OTP app) and Erlang modules.
  Non-stdlib Elixir modules (e.g., from `:ecto`, `:phoenix`) are filtered out.
  """
  @spec build_stdlib_call_graph(%{mfa => [mfa]}) :: Digraph.t()
  def build_stdlib_call_graph(macro_deps) do
    call_graph = start_stdlib_call_graph(macro_deps)
    graph = CallGraph.get_graph(call_graph)
    CallGraph.stop(call_graph)

    graph
  end

  @doc """
  Builds the whole client runtime status of the Elixir standard library and the Erlang functions it
  depends on, on the running Elixir and Erlang/OTP versions, with the hand-written macro dependencies
  and labels (see `stdlib_macro_deps/0` and `stdlib_status_opts/0`).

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
      :todo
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
    macro_deps = stdlib_macro_deps()
    opts = stdlib_status_opts()

    stdlib_deps = elixir_stdlib_erlang_deps(macro_deps)
    availability = erlang_funs_availability(erlang_js_dir, macro_deps)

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

  - `availability` - Map of each Erlang MFA to `:available`, `:partial` or `:missing`, from `erlang_funs_availability/2`
  - `stdlib_deps` - Precomputed Elixir stdlib Erlang dependencies from `elixir_stdlib_erlang_deps/1`
  - `opts` - Keyword list with required keys:
    - `:in_progress_erlang_funs` - List of Erlang MFA tuples currently being ported
    - `:overrides` - Map of Elixir MFA tuples to `{status, progress}` tuples where
      status is one of `:done`, `:in_progress`, or `:todo` and progress is
      an integer between 0 and 100. Both values override the calculated status and progress.

  The status of a function is, in this order of precedence:

  - its status in `:overrides`,
  - `:done` - when all its Erlang dependencies are done (see `erlang_funs_info/3`),
  - `:in_progress` - when some of its Erlang dependencies are done or in progress,
  - `:todo` - otherwise.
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

  - `availability` - Map of each Erlang MFA to `:available`, `:partial` or `:missing`, from `erlang_funs_availability/2`
  - `stdlib_deps` - Precomputed Elixir stdlib Erlang dependencies from `elixir_stdlib_erlang_deps/1`
  - `opts` - Keyword list with required keys:
    - `:in_progress_erlang_funs` - List of Erlang MFA tuples currently being worked on
    - `:overrides` - Map of Elixir MFA tuples to `{status, progress}` tuples where
      status is one of `:done`, `:in_progress`, or `:todo` and progress is
      an integer between 0 and 100. Both values override the calculated status and progress.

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

    elixir_funs_info =
      elixir_funs_info(availability, stdlib_deps,
        in_progress_erlang_funs: in_progress_erlang_funs,
        overrides: overrides
      )

    elixir_stdlib_module_groups = elixir_stdlib_module_groups()

    module_to_group = map_module_to_group(elixir_stdlib_module_groups)

    for {_group, modules} <- elixir_stdlib_module_groups, module <- modules, into: %{} do
      group = module_to_group[module]

      funs_and_macros =
        :functions
        |> module.__info__()
        |> Enum.concat(module.__info__(:macros))
        |> filter_out_internal()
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

  - `availability` - Map of each Erlang MFA to `:available`, `:partial` or `:missing`, from `erlang_funs_availability/2`
  - `stdlib_deps` - Precomputed Elixir stdlib Erlang dependencies from `elixir_stdlib_erlang_deps/1`
  - `opts` - Keyword list with required keys:
    - `:in_progress_erlang_funs` - List of Erlang MFA tuples currently being ported
    - `:overrides` - Map of Elixir MFA tuples to `{status, progress}` tuples where
      status is one of `:done`, `:in_progress`, or `:todo` and progress is
      an integer between 0 and 100. Both values override the calculated status and progress.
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

  ## Parameters

  - `macro_deps` - Map of macro dependencies where keys are MFA tuples and values are lists of MFA tuples they depend on.
    Edges from the key to each value in the list will be injected into the call graph.

  ## Return Structure

  Returns a two-level nested map:
  - **Level 1**: Module (atom) -> functions and macros in that module  
  - **Level 2**: Function/macro key `{name, arity}` -> list of reachable Erlang MFAs

  ## Example

      iex> deps = elixir_stdlib_erlang_deps(%{{Kernel, :!, 1} => [{:erlang, :"=:=", 2}]})
      iex> deps[Kernel][{:hd, 1}]
      [{:erlang, :hd, 1}]
  """
  @spec elixir_stdlib_erlang_deps(%{mfa => [mfa]}) :: %{module => %{{fun, arity} => [mfa]}}
  def elixir_stdlib_erlang_deps(macro_deps) do
    graph = build_stdlib_call_graph(macro_deps)

    # Now query the graph for each documented stdlib function
    elixir_stdlib_module_groups()
    |> Enum.flat_map(fn {_group, modules} -> modules end)
    |> Enum.reduce(%{}, fn module, modules_acc ->
      funs_and_macros =
        :functions
        |> module.__info__()
        |> Enum.concat(module.__info__(:macros))
        |> filter_out_internal()

      module_map =
        for {fun, arity} <- funs_and_macros, into: %{} do
          reachable_erlang_mfas = reachable_erlang_mfas(graph, {module, fun, arity})
          {{fun, arity}, reachable_erlang_mfas}
        end

      Map.put(modules_acc, module, module_map)
    end)
  end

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
  Returns whether each Erlang function of the Elixir standard library's call graph runs on the
  client, on the running Elixir and Erlang/OTP versions.

  The call graph is the one `build_stdlib_call_graph/1` builds, grown with the calls of the
  functions compiled from each Erlang module it reaches (see `Hologram.Compiler.CompiledErlang.info/2`)
  until it reaches no new Erlang module. A function is:

  - `:missing` - when it is neither ported by hand in the given Erlang JS dir nor compiled from its
    BEAM file,
  - `:partial` - when it is ported or compiled, but some function it calls, directly or not,
    through Erlang or Elixir functions, is missing,
  - `:available` - otherwise.

  Dynamic calls the compiler can't resolve aren't followed. Elixir functions are never missing.

  ## Parameters

  - `erlang_js_dir` - Path to the directory containing manually ported Erlang functions JavaScript files in the Hologram library
  - `macro_deps` - Map of macro dependencies where keys are MFA tuples and values are lists of MFA tuples they depend on.
    Edges from the key to each value in the list will be injected into the call graph.

  ## Returns

  A map with an entry for every Erlang function in the grown call graph, which holds more than the
  standard library's functions reach.

  ## Example

      iex> availability = erlang_funs_availability("assets/js/erlang", %{})
      iex> availability[{:erlang, :+, 2}]
      :available
  """
  @spec erlang_funs_availability(Path.t(), %{mfa => [mfa]}) :: erlang_funs_availability()
  def erlang_funs_availability(erlang_js_dir, macro_deps) do
    call_graph = start_stdlib_call_graph(macro_deps)
    built_modules = grow_erlang_modules(call_graph, erlang_js_dir, %{})
    graph = CallGraph.get_graph(call_graph)
    CallGraph.stop(call_graph)

    erlang_mfas =
      graph.vertices
      |> Map.keys()
      |> Enum.filter(&erlang_fun_vertex?/1)

    missing_mfas =
      Enum.reject(erlang_mfas, fn {module, fun, arity} ->
        %{info: info, hand_ported: hand_ported} = Map.fetch!(built_modules, module)

        MapSet.member?(hand_ported, {fun, arity}) or CompiledErlang.compiled?(info, {fun, arity})
      end)

    missing_set = MapSet.new(missing_mfas)

    reaching_missing_set =
      graph
      |> Digraph.reaching(missing_mfas)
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

  - `availability` - Map of each Erlang MFA to `:available`, `:partial` or `:missing`, from `erlang_funs_availability/2`
  - `stdlib_deps` - Precomputed Elixir stdlib Erlang dependencies from `elixir_stdlib_erlang_deps/1`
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
    (see `erlang_funs_availability/2`),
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

  - `availability` - Map of each Erlang MFA to `:available`, `:partial` or `:missing`, from `erlang_funs_availability/2`
  - `stdlib_deps` - Precomputed Elixir stdlib Erlang dependencies from `elixir_stdlib_erlang_deps/1`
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
      [{:erlang, :*, 2}, {:lists, :flatten, 1}, {:maps, :get, 2}, ...]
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
  Returns the hand-written macro dependencies of the Elixir standard library: the functions and macros
  that the code each macro expands to calls, which the call graph can't see.

  ## Returns

  A map where keys are MFA tuples and values are lists of MFA tuples they depend on.

  ## Example

      iex> stdlib_macro_deps()
      %{{Kernel, :is_nil, 1} => [{Kernel, :==, 2}], ...}
  """
  @spec stdlib_macro_deps :: %{mfa => [mfa]}
  def stdlib_macro_deps, do: @stdlib_macro_deps

  @doc """
  Returns the hand-written labels of the Elixir standard library's status, as the opts that
  `elixir_funs_info/3`, `elixir_modules_info/3`, `elixir_overview_stats/3`, `erlang_funs_info/3` and
  `erlang_overview_stats/3` take.

  ## Example

      iex> stdlib_status_opts()
      [
        in_progress_erlang_funs: [{:erlang, :exit, 2}],
        overrides: %{{Process, :sleep, 1} => {:todo, 0}, ...}
      ]
  """
  @spec stdlib_status_opts :: keyword()
  def stdlib_status_opts, do: @stdlib_status_opts

  @doc """
  Returns the warnings about the hand-written labels that the running Elixir and Erlang/OTP versions
  contradict or don't need.

  ## Parameters

  - `availability` - Map of each Erlang MFA to `:available`, `:partial` or `:missing`, from `erlang_funs_availability/2`
  - `stdlib_deps` - Precomputed Elixir stdlib Erlang dependencies from `elixir_stdlib_erlang_deps/1`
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

  defp build_stdlib_ir_plt do
    # Build the IR of the :elixir OTP app modules only, which keeps edges from non-stdlib modules out
    # of the call graph. This includes both documented stdlib modules AND internal implementation
    # modules that are part of the Elixir stdlib (e.g., String.Break, Enum.EmptyError).
    stdlib_modules =
      Enum.filter(Reflection.list_elixir_modules(), fn module ->
        :application.get_application(module) == {:ok, :elixir}
      end)

    Compiler.build_ir_plt(modules: stdlib_modules)
  end

  defp calculate_elixir_fun_progress([], _erlang_funs_info), do: 100

  defp calculate_elixir_fun_progress(erlang_deps, erlang_funs_info) do
    done_dep_count = Enum.count(erlang_deps, &(erlang_funs_info[&1].status == :done))
    round(done_dep_count * 100 / length(erlang_deps))
  end

  defp calculate_elixir_fun_status(erlang_deps, erlang_funs_info) do
    cond do
      Enum.all?(erlang_deps, &(erlang_funs_info[&1].status == :done)) ->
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

  defp elixir_fun_method(elixir_mfa) do
    if elixir_mfa in CallGraph.manually_ported_elixir_mfas() do
      :manual
    else
      :auto
    end
  end

  # An Erlang function vertex: an MFA of a module without the Elixir prefix, built from its BEAM file
  # like in the compiler, that is neither a records vertex nor the callback call vertex. A module with
  # no BEAM file counts too: none of its functions can run on the client.
  defp erlang_fun_vertex?({module, _fun, _arity} = mfa) do
    mfa != CallGraph.callback_call_vertex() and not Reflection.alias?(module) and
      not CallGraph.records_vertex?(mfa)
  end

  defp erlang_fun_vertex?(_vertex), do: false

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

  # Adds the edges of the compiled functions of every Erlang module the call graph's Erlang function
  # vertices name and that isn't built yet, round after round, until no new Erlang module shows up.
  # Returns the info and hand-ported functions of each built module.
  defp grow_erlang_modules(call_graph, erlang_js_dir, built_modules) do
    new_modules =
      call_graph
      |> CallGraph.vertices()
      |> Enum.filter(&erlang_fun_vertex?/1)
      |> Enum.map(fn {module, _fun, _arity} -> module end)
      |> Enum.uniq()
      |> Enum.reject(&Map.has_key?(built_modules, &1))

    if new_modules == [] do
      built_modules
    else
      new_modules
      |> TaskUtils.map_concurrently(fn module ->
        info = CompiledErlang.info(module, erlang_js_dir)
        CallGraph.build_erlang_module(call_graph, module, info)

        hand_ported = CompiledErlang.hand_ported_functions(module, erlang_js_dir)
        {module, %{info: info, hand_ported: hand_ported}}
      end)
      |> Map.new()
      |> Map.merge(built_modules)
      |> then(&grow_erlang_modules(call_graph, erlang_js_dir, &1))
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

  defp reachable_erlang_mfas(graph, source_mfa) do
    graph
    |> CallGraph.unbounded_reachable_mfas([source_mfa])
    |> Enum.filter(fn {module, _fun, _arity} -> Reflection.erlang_module?(module) end)
  end

  defp resolve_elixir_fun_status_and_progess(
         elixir_mfa,
         erlang_deps,
         erlang_funs_info,
         overrides
       ) do
    calculated_status = calculate_elixir_fun_status(erlang_deps, erlang_funs_info)
    calculated_progress = calculate_elixir_fun_progress(erlang_deps, erlang_funs_info)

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

  # Builds the call graph of the Elixir standard library with the macro edges, without the
  # vertices of non-stdlib Elixir modules (keeps only :elixir app and Erlang modules).
  defp start_stdlib_call_graph(macro_deps) do
    macro_edges =
      for {from_mfa, to_mfas} <- macro_deps, to_mfa <- to_mfas do
        {from_mfa, to_mfa}
      end

    call_graph =
      build_stdlib_ir_plt()
      |> Compiler.build_call_graph()
      |> CallGraph.remove_manually_ported_mfas()
      |> CallGraph.add_edges(macro_edges)

    non_stdlib_elixir_mfas =
      call_graph
      |> CallGraph.vertices()
      |> Enum.filter(&non_stdlib_elixir_mfa?/1)

    CallGraph.remove_vertices(call_graph, non_stdlib_elixir_mfas)
  end
end
