defmodule Hologram.Compiler.CallGraph do
  @moduledoc false

  alias Hologram.Commons.FileUtils
  alias Hologram.Commons.PLT
  alias Hologram.Commons.SerializationUtils
  alias Hologram.Commons.TaskUtils
  alias Hologram.Commons.Types, as: T
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Compiler.Digraph
  alias Hologram.Compiler.DynamicCallGate
  alias Hologram.Compiler.DynamicCallSites
  alias Hologram.Compiler.FixedOptions
  alias Hologram.Compiler.Helpers
  alias Hologram.Compiler.IR
  alias Hologram.Compiler.OtpChildren
  alias Hologram.Compiler.ServerOnlyFunctions
  alias Hologram.Reflection

  # The agent holds the graph, the modules whose definitions were built into it (see modules/1), what
  # the walk that grows it reached (see build_reach/2), and the functions that each built module with an
  # undefined function handler exports (see handler_edges/2). The Erlang info PLT holds the
  # entry (see Hologram.Compiler.CompiledErlang.info/3) of every Erlang module the walk reached. With no
  # such PLT the walk asks for no Erlang module. Elixir modules are built from their BEAM files too, and
  # have entries in the same PLT. pausable_execution? is the setting (see
  # Hologram.pausable_execution?/0) the graph is built with, since only then code that names a server
  # started on demand, the dynamic calls of OTP's servers, the modules with OTP callbacks (see
  # otp_vertex/1) and code that gives a supervisor its children (see Hologram.Compiler.OtpChildren)
  # get edges, and start functions give indirect calls (see
  # Hologram.Compiler.DynamicCallSites.list_indirect_child_starts/1). server_only_functions holds the
  # functions ServerOnlyFunctions.list/1 lists for the module info PLT, so it has to be set again when
  # the graph is given another PLT.
  defstruct pid: nil,
            module_info_plt: nil,
            erlang_info_plt: nil,
            erlang_js_dir: nil,
            pausable_execution?: false,
            server_only_functions: nil

  @type t :: %CallGraph{
          pid: pid,
          module_info_plt: PLT.t() | nil,
          erlang_info_plt: PLT.t() | nil,
          erlang_js_dir: Path.t() | nil,
          pausable_execution?: boolean,
          server_only_functions: MapSet.t(mfa)
        }

  @type broadcast_caller_analysis :: %{referenced_components: [module]}

  @type edge :: {vertex, vertex}

  # What every page's walk of the implementations it can dispatch to starts with besides its own code
  # (see page_impl_seeds/3).
  @type page_impl_seeds :: %{
          runtime_protocol_vertices: [mfa],
          types: MapSet.t(module)
        }

  # What one walk of a page lists (see list_page_reach/5).
  @type page_reach :: %{
          required(:component_modules) => MapSet.t(module),
          required(:mfas) => [mfa],
          required(:types) => [module],
          optional(:impl_mfas) => [mfa]
        }

  # A call of a reflection function on a module the code does not name, found in a function's
  # definition (see Hologram.Compiler.DynamicCallSites): a vertex the function has an edge to, so
  # that a walk reaching the function reaches the call.
  @type dynamic_call :: {:dynamic_call, mfa, atom, arity, DynamicCallSites.kind()}

  # A call that names its function but gives the graph no edge to it, found in a function's
  # definition (see Hologram.Compiler.DynamicCallSites.list_indirect_calls/1), or with pausable
  # execution on, as a start function in one (see
  # Hologram.Compiler.DynamicCallSites.list_indirect_child_starts/1). A start function on a named
  # module whose args list isn't written out is one too, though the graph has edges for the arities it's
  # likely to have (see Hologram.Compiler.OtpChildren.start_arities/3), except one of a function with an
  # arity that runs only on the server. It holds the function it was found in, the function it names and
  # the kinds of its arguments. A vertex the function has an edge to, like a dynamic call.
  @type indirect_call ::
          {:indirect_call, mfa, DynamicCallSites.indirect_target(),
           [DynamicCallSites.arg_kind()] | nil}

  # A call that runs only when some reached code can need all of a rule's code (see
  # gated_call_vertex/3): the calling function, the rule's option vertex and the called function. It
  # stands between the two functions in place of a plain edge.
  @type gated_call :: {:gated_call, mfa, mfa, mfa}

  # The functions that make regex patterns, by the script they need (see list_pattern_makers/1).
  @type pattern_makers :: %{optional(regex_script) => MapSet.t(mfa)}

  # What the walk of build_reach/2 reached: the state expand_reachable_state/4 works on, which holds
  # what the client code reached; the vertices the server code reached, which is walked apart from it;
  # and the templatables whose client entries, server callbacks and middlewares it walked. The entries
  # of a walk and the vertices it hands from round to round are kept by the same two kinds, in a map
  # with :client and :server lists.
  @type reach :: %{
          pending_gated_calls: MapSet.t(gated_call),
          pending_impl_candidates: [{module, [vertex]}],
          reached_vertices: MapSet.t(vertex),
          server_vertices: MapSet.t(vertex),
          templatables: MapSet.t(module),
          types: MapSet.t(module)
        }

  # What a chunk's code is listed for: a struct type, or a callback of an exception type that is listed
  # apart from the type, `exception/1` or `blame/2` (see list_chunk_callback_entries/1).
  @type chunk_key :: module | exception_callback

  # What a chunk's code is shared by: struct types, or exception callbacks, never both (see
  # Hologram.Compiler.group_mfas_by_signature/1).
  @type chunk_signature :: MapSet.t(chunk_key)

  # What build_chunk_reach/4 returns: the modules it built, the client protocols, the chunks' entry
  # vertices by exception callback and by struct type, and what its last round reached.
  @type chunk_reach :: %{
          built_modules: [module],
          client_protocols: MapSet.t(module),
          entries_by_callback: %{exception_callback => [vertex]},
          entries_by_type: %{module => [vertex]},
          reach: reach
        }

  @type exception_callback :: {:blame, module} | {:exception, module}

  # The scripts that run regexes on the client, and the names their chunks have in place of struct
  # types (see Hologram.Compiler.put_regex_chunks/2). The scripts with their Unicode data aren't among
  # them, since which one is needed follows from these.
  @type regex_script :: :regex_compiler | :regex_engine

  # What the runtime's own dynamic calls open for every page, what page code can still open through
  # the runtime's functions, and the runtime's indirect calls, which can land on a page's functions (see
  # runtime_dynamic_calls/3).
  @type runtime_dynamic_calls :: %{
          exposed: %{{mfa, non_neg_integer} => MapSet.t({atom, arity})},
          indirect_calls: [DynamicCallSites.indirect_call()],
          open: MapSet.t({atom, arity}),
          page_callers: %{mfa => [vertex]}
        }

  # What the runtime carries, see runtime_analysis/1.
  @type runtime_analysis :: %{
          eager_mfas: [mfa],
          error_mfas: [mfa],
          error_types: MapSet.t(module),
          mfas: [mfa],
          shared_mfas: [mfa],
          types: MapSet.t(module)
        }

  # The two lists of a runtime_analysis/1 result that say what code outside the runtime can count on:
  # what the runtime carries, and which of it pages and chunks leave out.
  @type runtime_lists :: %{
          :mfas => [mfa],
          :shared_mfas => [mfa],
          optional(atom) => any
        }

  @type server_callback_analysis :: %{
          dispatch_types: MapSet.t(module),
          server_referenced_components: [module]
        }

  # The option rules that are off for every page and for every chunk (see
  # list_chunk_mfas_with_off_rules/5).
  @type off_rules :: %{
          chunks: MapSet.t(FixedOptions.rule()),
          pages: MapSet.t(FixedOptions.rule())
        }

  @type vertex :: module | mfa | dynamic_call | gated_call | indirect_call

  # A literal empty `MapSet.new()` in the initial state reads as concrete and won't unify
  # with the opaque `MapSet.t()` inferred for the state fields. Neither does the reach
  # walk_chunk_reach/7 starts from, which is empty_reach/0 with its types replaced.
  @dialyzer {:no_opaque, [{:empty_reach, 0}, {:start_reachable_state, 5}, {:walk_chunk_reach, 7}]}

  # Types that consolidated protocols can dispatch on besides structs.
  @built_in_protocol_types [
    Any,
    Atom,
    BitString,
    Float,
    Function,
    Integer,
    List,
    Map,
    PID,
    Port,
    Reference,
    Tuple
  ]

  # The version of what dump/2 writes. A dump of another version is not loaded (see load/2), and the
  # compile starts cold: the compile task then loads neither the module info dump nor the compile
  # state written with the graph. A dump written before the version existed holds a bare graph,
  # which counts as version 0.
  #
  # WARNING: bump it with every change that makes a compile read back something the current code
  # would not write. That is not only a change in the structure of what dump/2 writes (a key added
  # to or removed from the state, a value of another kind), but also a change in what the code puts
  # in it: what build_beam_module/4 adds to the graph for a module (a new kind of vertex or edge, an
  # edge no longer added), which functions' bodies Hologram.Compiler.LibraryIR keeps, since edges of
  # Elixir's and Hologram's own modules come from them, or what Hologram.Reflection.beam_info/1 records
  # about a module. A kept dump holds the graph and the module infos of every module whose beam did not
  # change, as the Hologram that wrote it built them, so without a bump an upgrade keeps them as they
  # were, and the pages built from them can miss functions without any error. A new edge that
  # add_non_discoverable_edges/1 adds from an unchanged module to one the graph may not hold needs a
  # bump too: every compile adds the edge, but the walk starts only from changed modules, so the kept
  # module set and reach go stale. An edge or walk entry for a function that only modules compiled
  # against the new Hologram define, like __state__/0, needs no bump when the module it belongs to
  # is one of them: a module compiled against an older Hologram gets the function only when it is
  # recompiled, which changes its beam. One bump per release is enough: if
  # the value already differs from the one at the last release tag, leave it (`git show
  # <tag>:lib/hologram/compiler/call_graph.ex | grep "@dump_version"`, nothing printed meaning 0). It isn't enough
  # for data a compile reads from the dump before it rebuilds it, like the Erlang infos: a checkout
  # built from an earlier commit of the same branch would raise on every compile.
  @dump_version 19

  # The private port that turns ANSI escape codes into styles of the browser's console. The standard
  # output devices of the client runtime call it when it's in a bundle, and print the codes as they
  # are otherwise. So it ships only in apps whose code reaches a function of IO.ANSI that returns
  # escape codes, or the private port that returns them for inspect. The list comes from the module
  # itself, since newer Elixir versions add functions.
  @ansi_edges [
    {{:io, :_format_ansi_fragment, 1}, {:io, :_style_ansi_text, 2}}
    | for(
        {function, arity} <- IO.ANSI.__info__(:functions),
        function not in [:enabled?, :format, :format_fragment, :syntax_colors],
        do: {{IO.ANSI, function, arity}, {:io, :_style_ansi_text, 2}}
      )
  ]

  # The Elixir compiler's modules that have the texts of its errors and warnings. elixir_errors calls
  # format_error/1 of the module it's given. Module.Types is left out, since only defmodule reaches it
  # and it would bring the type checker.
  @elixir_error_modules [
    :elixir_aliases,
    :elixir_bitstring,
    :elixir_clauses,
    :elixir_def,
    :elixir_dispatch,
    :elixir_env,
    :elixir_erl,
    :elixir_expand,
    :elixir_fn,
    :elixir_import,
    :elixir_lexical,
    :elixir_map,
    :elixir_module,
    :elixir_overridable,
    :elixir_rewrite
  ]

  @elixir_error_edges for function <- [:file_warn, :print_error],
                          module <- @elixir_error_modules,
                          do: {{:elixir_errors, function, 4}, {module, :format_error, 1}}

  # Evaluated code can use any macro of Kernel. The ones that define modules are listed too, but don't
  # work, since their code calls functions that aren't bundled. The Elixir compiler expands a macro by
  # a name it reads from the code. The list comes from the module itself, since it differs between
  # Elixir versions.
  @kernel_macro_edges for {macro, arity} <- Kernel.__info__(:macros),
                          do: {{Code, :eval_verify, 2}, {Kernel, :"MACRO-#{macro}", arity + 1}}

  # Edges for dynamic dispatch: the caller reads the callee module from data
  # (e.g. a struct's calendar field) or gets it passed in as an argument
  # (e.g. the exception module elixir_errors:raise/3 is given, or the time zone
  # database), so static IR analysis can't see the target. Each edge points at
  # the known implementation. For the time zone database that is the default
  # one, which the client's application env starts with. A database the app
  # sets or passes in itself brings its own functions, through its module vertex
  # (see list_time_zone_database_edges/3). The printing functions of :io name
  # the function that builds the text only as data in the request they send, and
  # the device calls it.
  # :io.request/1,2 and :io.requests/1,2 have no edges, since the app gives the
  # whole request, and edges would put :io_lib in the bundles of all their
  # callers.
  # For string:equal/4 the module is known, but the name of the normal form
  # function comes from the argument. So does the name of the evaluator's function
  # for Code.eval_verify/2, which passes 3 or 4 args, depending on the Elixir
  # version. Kernel's macros, and the code they return, need the listed functions.
  # elixir_expand:expand_remote/8 calls the function of elixir_rewrite named like the
  # context the code is in.
  # Path.wildcard/2 gives Path.Wildcard to :filelib.wildcard/2 as a value, and the functions of :filelib
  # call it. The edges start at Path.wildcard/2, so other callers of :filelib don't get them.
  @dynamic_dispatch_edges [
    {{Code, :eval_verify, 2}, {:elixir, :eval_forms, 3}},
    {{Code, :eval_verify, 2}, {:elixir, :eval_forms, 4}},
    {{Code, :eval_verify, 2}, {:elixir, :eval_quoted, 3}},
    {{Code, :eval_verify, 2}, {:elixir, :eval_quoted, 4}},
    {{Date, :day_of_era, 1}, {Calendar.ISO, :day_of_era, 3}},
    {{Date, :day_of_week, 2}, {Calendar.ISO, :day_of_week, 4}},
    {{Date, :day_of_year, 1}, {Calendar.ISO, :day_of_year, 3}},
    {{Date, :days_in_month, 1}, {Calendar.ISO, :days_in_month, 2}},
    {{Date, :leap_year?, 1}, {Calendar.ISO, :leap_year?, 1}},
    {{Date, :months_in_year, 1}, {Calendar.ISO, :months_in_year, 1}},
    {{Date, :new, 4}, {Calendar.ISO, :valid_date?, 3}},
    {{Date, :quarter_of_year, 1}, {Calendar.ISO, :quarter_of_year, 3}},
    {{Date, :shift, 2}, {Calendar.ISO, :shift_date, 4}},
    {{Date, :to_string, 1}, {Calendar.ISO, :date_to_string, 3}},
    {{Date, :year_of_era, 1}, {Calendar.ISO, :year_of_era, 3}},
    {{DateTime, :from_gregorian_seconds, 3}, {Calendar.ISO, :naive_datetime_from_iso_days, 1}},
    {{DateTime, :from_iso_days, 4}, {Calendar.ISO, :naive_datetime_from_iso_days, 1}},
    {{DateTime, :from_naive, 3},
     {Calendar.UTCOnlyTimeZoneDatabase, :time_zone_periods_from_wall_datetime, 2}},
    {{DateTime, :shift, 3}, {Calendar.ISO, :naive_datetime_to_iso_days, 7}},
    {{DateTime, :shift, 3}, {Calendar.ISO, :shift_naive_datetime, 8}},
    {{DateTime, :shift_by_offset, 2}, {Calendar.ISO, :naive_datetime_from_iso_days, 1}},
    {{DateTime, :shift_zone_for_iso_days_utc, 5},
     {Calendar.ISO, :naive_datetime_from_iso_days, 1}},
    {{DateTime, :shift_zone_for_iso_days_utc, 5},
     {Calendar.UTCOnlyTimeZoneDatabase, :time_zone_period_from_utc_iso_days, 2}},
    {{DateTime, :to_iso_days, 1}, {Calendar.ISO, :naive_datetime_to_iso_days, 7}},
    {{DateTime, :to_string, 1}, {Calendar.ISO, :datetime_to_string, 11}},
    {{Inspect.Date, :inspect, 2}, {Calendar.ISO, :date_to_string, 3}},
    {{Inspect.DateTime, :inspect, 2}, {Calendar.ISO, :datetime_to_string, 11}},
    {{Inspect.NaiveDateTime, :inspect, 2}, {Calendar.ISO, :naive_datetime_to_string, 7}},
    {{Inspect.Time, :inspect, 2}, {Calendar.ISO, :time_to_string, 4}},
    {{Kernel, :"MACRO-..//", 4}, {Range, :new, 3}},
    {{Kernel, :"MACRO-dbg", 3}, {Macro, :__dbg__, 3}},
    {{Kernel, :"MACRO-dbg", 3}, {Macro, :dbg, 3}},
    {{Kernel, :"MACRO-destructure", 3}, {Kernel.Utils, :destructure, 2}},
    {{Kernel, :"MACRO-get_and_update_in", 3}, {Access, :get_and_update, 3}},
    {{Kernel, :"MACRO-pop_in", 2}, {Access, :get_and_update, 3}},
    {{Kernel, :"MACRO-pop_in", 2}, {Access, :pop, 2}},
    {{Kernel, :"MACRO-put_in", 3}, {Access, :get_and_update, 3}},
    {{Kernel, :"MACRO-sigil_D", 3}, {Calendar.ISO, :parse_date, 1}},
    {{Kernel, :"MACRO-sigil_N", 3}, {Calendar.ISO, :parse_naive_datetime, 1}},
    {{Kernel, :"MACRO-sigil_T", 3}, {Calendar.ISO, :parse_time, 1}},
    {{Kernel, :"MACRO-sigil_U", 3}, {Calendar.ISO, :parse_utc_datetime, 1}},
    {{Kernel, :"MACRO-sigil_c", 3}, {List, :to_charlist, 1}},
    {{Kernel, :"MACRO-sigil_r", 3}, {Regex, :"MACRO-__import_pattern__", 2}},
    {{Kernel, :"MACRO-sigil_r", 3}, {Regex, :__escape__, 1}},
    {{Kernel, :"MACRO-sigil_r", 3}, {Regex, :__info__, 1}},
    {{Kernel, :"MACRO-update_in", 3}, {Access, :get_and_update, 3}},
    {{NaiveDateTime, :beginning_of_day, 1}, {Calendar.ISO, :iso_days_to_beginning_of_day, 1}},
    {{NaiveDateTime, :end_of_day, 1}, {Calendar.ISO, :iso_days_to_end_of_day, 1}},
    {{NaiveDateTime, :from_iso_days, 3}, {Calendar.ISO, :naive_datetime_from_iso_days, 1}},
    {{NaiveDateTime, :new, 8}, {Calendar.ISO, :valid_date?, 3}},
    {{NaiveDateTime, :new, 8}, {Calendar.ISO, :valid_time?, 4}},
    {{NaiveDateTime, :shift, 2}, {Calendar.ISO, :shift_naive_datetime, 8}},
    {{NaiveDateTime, :to_gregorian_seconds, 1}, {Calendar.ISO, :naive_datetime_to_iso_days, 7}},
    {{NaiveDateTime, :to_iso_days, 1}, {Calendar.ISO, :naive_datetime_to_iso_days, 7}},
    {{NaiveDateTime, :to_string, 1}, {Calendar.ISO, :naive_datetime_to_string, 7}},
    {{Path, :wildcard, 2}, {Path.Wildcard, :list_dir, 1}},
    {{Path, :wildcard, 2}, {Path.Wildcard, :read_file_info, 1}},
    {{Path, :wildcard, 2}, {Path.Wildcard, :read_link_info, 1}},
    {{String.Chars.Date, :to_string, 1}, {Calendar.ISO, :date_to_string, 3}},
    {{String.Chars.DateTime, :to_string, 1}, {Calendar.ISO, :datetime_to_string, 11}},
    {{String.Chars.NaiveDateTime, :to_string, 1}, {Calendar.ISO, :naive_datetime_to_string, 7}},
    {{String.Chars.Time, :to_string, 1}, {Calendar.ISO, :time_to_string, 4}},
    {{Time, :convert, 2}, {Calendar.ISO, :time_from_day_fraction, 1}},
    {{Time, :from_seconds_after_midnight, 3}, {Calendar.ISO, :time_from_day_fraction, 1}},
    {{Time, :new, 5}, {Calendar.ISO, :valid_time?, 4}},
    {{Time, :shift, 2}, {Calendar.ISO, :shift_time, 5}},
    {{Time, :to_day_fraction, 1}, {Calendar.ISO, :time_to_day_fraction, 4}},
    {{Time, :to_string, 1}, {Calendar.ISO, :time_to_string, 4}},
    {{:elixir_errors, :compile_error, 3}, {CompileError, :exception, 1}},
    {{:elixir_errors, :parse_error, 5}, {MismatchedDelimiterError, :exception, 1}},
    {{:elixir_errors, :parse_error, 5}, {SyntaxError, :exception, 1}},
    {{:elixir_errors, :parse_error, 5}, {TokenMissingError, :exception, 1}},
    {{:elixir_expand, :expand_remote, 8}, {:elixir_rewrite, :guard, 6}},
    {{:elixir_expand, :expand_remote, 8}, {:elixir_rewrite, :match, 6}},
    {{:io, :format, 1}, {:io_lib, :format, 2}},
    {{:io, :format, 2}, {:io_lib, :format, 2}},
    {{:io, :format, 3}, {:io_lib, :format, 2}},
    {{:io, :fwrite, 1}, {:io_lib, :format, 2}},
    {{:io, :fwrite, 2}, {:io_lib, :format, 2}},
    {{:io, :fwrite, 3}, {:io_lib, :format, 2}},
    {{:io, :write, 1}, {:io_lib, :write, 1}},
    {{:io, :write, 2}, {:io_lib, :write, 1}},
    {{:string, :equal_norm, 3}, {:unicode_util, :nfc, 1}},
    {{:string, :equal_norm, 3}, {:unicode_util, :nfd, 1}},
    {{:string, :equal_norm, 3}, {:unicode_util, :nfkc, 1}},
    {{:string, :equal_norm, 3}, {:unicode_util, :nfkd, 1}},
    {{:string, :equal_norm_nocase, 3}, {:unicode_util, :nfc, 1}},
    {{:string, :equal_norm_nocase, 3}, {:unicode_util, :nfd, 1}},
    {{:string, :equal_norm_nocase, 3}, {:unicode_util, :nfkc, 1}},
    {{:string, :equal_norm_nocase, 3}, {:unicode_util, :nfkd, 1}}
    | @elixir_error_edges ++ @kernel_macro_edges
  ]

  # Edges for the dynamic calls of OTP's servers, Elixir's supervisors and elixir_config.
  # They are added only with pausable execution on, since no server can run without it.
  # The callbacks of a server are listed on the functions that start one. Some of them
  # are called only if they exist, so a missing edge can go without an error.
  # A module that code starts by name, like timer, gets its callbacks from its OTP
  # vertex (see otp_vertex/1) or, when it's an Elixir module, from its server vertex
  # (see server_vertex/1). So does a module that hands sys a system message, like
  # gen_server, which gives sys its own name, and an Elixir module that declares an OTP
  # behaviour, from its OTP vertex. Some of the edges listed here are found that way too.
  # Task.Supervisor has DynamicSupervisor start Task.Supervised with a message, which
  # doesn't name it. Its edges start at the function of Task.Supervisor that sends the
  # message. DynamicSupervisor.handle_call/3 names it too, with its args in a variable, so
  # a page with a plain DynamicSupervisor also gets the code of tasks (see
  # Hologram.Compiler.OtpChildren).
  # The client starts elixir_config on demand, and its start function is listed on the
  # functions that call the server. Naming it isn't enough, as for the other servers
  # started that way (see Hologram.Compiler.Bytecode.OnDemandServers), since
  # elixir_config is also the key of the settings other functions read without it.
  @otp_server_edges [
    {{DynamicSupervisor, :start_link, 1}, {Supervisor.Default, :init, 1}},
    {{GenServer, :start, 3}, {:gen_server, :init_it, 6}},
    {{GenServer, :start_link, 3}, {:gen_server, :init_it, 6}},
    {{Supervisor, :start_link, 2}, {Supervisor.Default, :init, 1}},
    {{Task.Supervisor, :start_child_with_spec, 4}, {Task.Supervised, :start_link, 2}},
    {{Task.Supervisor, :start_child_with_spec, 4}, {Task.Supervised, :start_link, 3}},
    {{Task.Supervisor, :start_link, 1}, {Task.Supervisor, :init, 1}},
    {{:auth, :start_link, 0}, {:auth, :handle_call, 3}},
    {{:auth, :start_link, 0}, {:auth, :handle_cast, 2}},
    {{:auth, :start_link, 0}, {:auth, :handle_info, 2}},
    {{:auth, :start_link, 0}, {:auth, :init, 1}},
    {{:auth, :start_link, 0}, {:auth, :terminate, 2}},
    {{:elixir_config, :get_and_put, 2}, {:hologram_kernel, :start_elixir_config, 1}},
    {{:elixir_config, :put, 2}, {:hologram_kernel, :start_elixir_config, 1}},
    {{:elixir_config, :serial, 1}, {:hologram_kernel, :start_elixir_config, 1}},
    {{:elixir_config, :update, 2}, {:hologram_kernel, :start_elixir_config, 1}},
    {{:erl_distribution, :init, 1}, {:auth, :start_link, 0}},
    {{:erl_distribution, :init, 1}, {:net_kernel, :start_link, 1}},
    {{:erl_distribution, :start, 1}, {:erl_distribution, :start_link, 1}},
    {{:erl_distribution, :start_link, 1}, {:erl_distribution, :init, 1}},
    {{:gen_event, :start, 0}, {:gen_event, :init_it, 6}},
    {{:gen_event, :start, 1}, {:gen_event, :init_it, 6}},
    {{:gen_event, :start, 2}, {:gen_event, :init_it, 6}},
    {{:gen_event, :start_link, 0}, {:gen_event, :init_it, 6}},
    {{:gen_event, :start_link, 1}, {:gen_event, :init_it, 6}},
    {{:gen_event, :start_link, 2}, {:gen_event, :init_it, 6}},
    {{:gen_event, :start_monitor, 0}, {:gen_event, :init_it, 6}},
    {{:gen_event, :start_monitor, 1}, {:gen_event, :init_it, 6}},
    {{:gen_event, :start_monitor, 2}, {:gen_event, :init_it, 6}},
    {{:gen_fsm, :start, 3}, {:gen_fsm, :init_it, 6}},
    {{:gen_fsm, :start, 4}, {:gen_fsm, :init_it, 6}},
    {{:gen_fsm, :start_link, 3}, {:gen_fsm, :init_it, 6}},
    {{:gen_fsm, :start_link, 4}, {:gen_fsm, :init_it, 6}},
    {{:gen_server, :start, 3}, {:gen_server, :init_it, 6}},
    {{:gen_server, :start, 4}, {:gen_server, :init_it, 6}},
    {{:gen_server, :start_link, 3}, {:gen_server, :init_it, 6}},
    {{:gen_server, :start_link, 4}, {:gen_server, :init_it, 6}},
    {{:gen_server, :start_monitor, 3}, {:gen_server, :init_it, 6}},
    {{:gen_server, :start_monitor, 4}, {:gen_server, :init_it, 6}},
    {{:gen_statem, :start, 3}, {:gen_statem, :init_it, 6}},
    {{:gen_statem, :start, 4}, {:gen_statem, :init_it, 6}},
    {{:gen_statem, :start_link, 3}, {:gen_statem, :init_it, 6}},
    {{:gen_statem, :start_link, 4}, {:gen_statem, :init_it, 6}},
    {{:gen_statem, :start_monitor, 3}, {:gen_statem, :init_it, 6}},
    {{:gen_statem, :start_monitor, 4}, {:gen_statem, :init_it, 6}},
    {{:hologram_kernel, :run, 0}, {:hologram_kernel, :init, 1}},
    {{:hologram_kernel, :run, 0}, {:supervisor, :handle_call, 3}},
    {{:hologram_kernel, :run, 0}, {:supervisor, :handle_cast, 2}},
    {{:hologram_kernel, :run, 0}, {:supervisor, :handle_info, 2}},
    {{:hologram_kernel, :run, 0}, {:supervisor, :init, 1}},
    {{:hologram_kernel, :run, 0}, {:supervisor, :terminate, 2}},
    {{:hologram_kernel, :start_elixir_config, 1}, {:elixir_config, :handle_call, 3}},
    {{:hologram_kernel, :start_elixir_config, 1}, {:elixir_config, :handle_cast, 2}},
    {{:hologram_kernel, :start_elixir_config, 1}, {:gen_server, :enter_loop, 4}},
    {{:hologram_kernel, :start_erl_signal_server, 1}, {:gen_event, :init_it, 6}},
    {{:hologram_kernel, :start_kernel_sup, 1}, {:hologram_kernel, :run, 0}},
    {{:net_kernel, :start_link, 1}, {:net_kernel, :handle_call, 3}},
    {{:net_kernel, :start_link, 1}, {:net_kernel, :handle_cast, 2}},
    {{:net_kernel, :start_link, 1}, {:net_kernel, :handle_info, 2}},
    {{:net_kernel, :start_link, 1}, {:net_kernel, :init, 1}},
    {{:net_kernel, :start_link, 1}, {:net_kernel, :terminate, 2}},
    {{:supervisor, :start_link, 2}, {:supervisor, :handle_call, 3}},
    {{:supervisor, :start_link, 2}, {:supervisor, :handle_cast, 2}},
    {{:supervisor, :start_link, 2}, {:supervisor, :handle_info, 2}},
    {{:supervisor, :start_link, 2}, {:supervisor, :init, 1}},
    {{:supervisor, :start_link, 2}, {:supervisor, :terminate, 2}},
    {{:supervisor, :start_link, 3}, {:supervisor, :handle_call, 3}},
    {{:supervisor, :start_link, 3}, {:supervisor, :handle_cast, 2}},
    {{:supervisor, :start_link, 3}, {:supervisor, :handle_info, 2}},
    {{:supervisor, :start_link, 3}, {:supervisor, :init, 1}},
    {{:supervisor, :start_link, 3}, {:supervisor, :terminate, 2}},
    {{:supervisor_bridge, :start_link, 2}, {:supervisor_bridge, :handle_call, 3}},
    {{:supervisor_bridge, :start_link, 2}, {:supervisor_bridge, :handle_cast, 2}},
    {{:supervisor_bridge, :start_link, 2}, {:supervisor_bridge, :handle_info, 2}},
    {{:supervisor_bridge, :start_link, 2}, {:supervisor_bridge, :init, 1}},
    {{:supervisor_bridge, :start_link, 2}, {:supervisor_bridge, :terminate, 2}},
    {{:supervisor_bridge, :start_link, 3}, {:supervisor_bridge, :handle_call, 3}},
    {{:supervisor_bridge, :start_link, 3}, {:supervisor_bridge, :handle_cast, 2}},
    {{:supervisor_bridge, :start_link, 3}, {:supervisor_bridge, :handle_info, 2}},
    {{:supervisor_bridge, :start_link, 3}, {:supervisor_bridge, :init, 1}},
    {{:supervisor_bridge, :start_link, 3}, {:supervisor_bridge, :terminate, 2}},
    {{:timer, :do_start, 0}, {:timer, :start_link, 0}}
  ]

  # Each group names the client-runtime mechanism that needs its edges.
  # They can't be discovered from static IR analysis, because the target
  # module is read from data - e.g. Exception.blame/3 dispatches on the module
  # of the exception struct it is given. The two exceptions here are the ones
  # whose blame/2 the error bundle always has: see @exceptions_without_blame_edge
  # for those it leaves out.
  @edges_used_by_client_runtime [
    error_message_derivation: [
      {{Exception, :blame, 3}, {ArithmeticError, :blame, 2}},
      {{Exception, :blame, 3}, {FunctionClauseError, :blame, 2}}
    ],
    server_reports: [
      {{:logger, :_format_gen_server_reason, 1}, {Exception, :format_exit, 1}}
    ]
  ]

  # The exceptions whose module vertex gets no edge to their blame/2. The runtime's error code names
  # both, so the edges would add about 37 KB gzipped to the error bundle, more than doubling it.
  @exceptions_without_blame_edge [KeyError, UndefinedFunctionError]

  # The exceptions whose blame/2 gets no chunk. Once loaded, the one of UndefinedFunctionError would run
  # for every such error on the page, and hide the hints the client's interpreter adds to the message.
  @exceptions_without_blame_chunk [UndefinedFunctionError]

  # The modules whose calls of is_loaded/1 don't need the code table. OTP's behaviours and GenEvent call
  # it when they report a crash with undef, which every page with a GenServer reaches, and Ecto when it
  # raises for a module that isn't a schema. They only check whether it gives false. The callers of the
  # functions of code get their own edge or need the table anyway, except code:all_available/0 and
  # code:which/1, whose ports do without it.
  @modules_without_loaded_file_edge [
    :code,
    Ecto.Queryable.Atom,
    GenEvent,
    :gen_event,
    :gen_fsm,
    :gen_server,
    :gen_statem
  ]

  # TODO: Determine automatically based on deps annotations next to function implementations
  @erlang_mfa_edges [
    {{:application_controller, :call, 1}, {:application_controller, :_call, 2}},
    {{:application_controller, :call, 2}, {:application_controller, :_call, 2}},
    {{:application_controller, :check_conf_data, 1}, {:io_lib, :write, 2}},
    {{:application_controller, :check_conf_data, 1}, {:lists, :keymember, 3}},
    {{:atomics, :_get_atomic, 3}, {:atomics, :_get_array, 2}},
    {{:atomics, :add, 3}, {:atomics, :_get_atomic, 3}},
    {{:atomics, :add, 3}, {:atomics, :_get_increment, 1}},
    {{:atomics, :add_get, 3}, {:atomics, :_get_atomic, 3}},
    {{:atomics, :add_get, 3}, {:atomics, :_get_increment, 1}},
    {{:atomics, :compare_exchange, 4}, {:atomics, :_get_atomic, 3}},
    {{:atomics, :compare_exchange, 4}, {:atomics, :_get_value, 2}},
    {{:atomics, :exchange, 3}, {:atomics, :_get_atomic, 3}},
    {{:atomics, :exchange, 3}, {:atomics, :_get_value, 2}},
    {{:atomics, :get, 2}, {:atomics, :_get_atomic, 3}},
    {{:atomics, :info, 1}, {:atomics, :_get_array, 2}},
    {{:atomics, :put, 3}, {:atomics, :_get_atomic, 3}},
    {{:atomics, :put, 3}, {:atomics, :_get_value, 2}},
    {{:binary, :compile_pattern, 1}, {:binary, :_pattern_data, 1}},
    {{:binary, :compile_pattern, 1}, {:erlang, :make_ref, 0}},
    {{:binary, :decode_unsigned, 1}, {:binary, :decode_unsigned, 2}},
    {{:binary, :encode_unsigned, 1}, {:binary, :encode_unsigned, 2}},
    {{:binary, :list_to_bin, 1}, {:erlang, :list_to_binary, 1}},
    {{:binary, :match, 2}, {:binary, :match, 3}},
    {{:binary, :match, 3}, {:binary, :_aho_corasick_search, 3}},
    {{:binary, :match, 3}, {:binary, :_boyer_moore_search, 4}},
    {{:binary, :match, 3}, {:binary, :_parse_search_opts, 1}},
    {{:binary, :match, 3}, {:binary, :_pattern_data, 1}},
    {{:binary, :matches, 2}, {:binary, :matches, 3}},
    {{:binary, :matches, 3}, {:binary, :_parse_search_opts, 1}},
    {{:binary, :matches, 3}, {:binary, :compile_pattern, 1}},
    {{:binary, :matches, 3}, {:binary, :match, 3}},
    {{:binary, :part, 2}, {:erlang, :binary_part, 3}},
    {{:binary, :part, 3}, {:erlang, :binary_part, 3}},
    {{:binary, :split, 2}, {:binary, :split, 3}},
    {{:binary, :split, 3}, {:binary, :_is_valid_pattern, 1}},
    {{:binary, :split, 3}, {:binary, :_parse_search_opts, 1}},
    {{:binary, :split, 3}, {:binary, :compile_pattern, 1}},
    {{:binary, :split, 3}, {:binary, :match, 3}},
    {{:code, :all_available, 0}, {:code, :which, 1}},
    {{:code, :get_coverage, 2}, {:code, :_raise_badarg, 2}},
    {{:code, :get_coverage_mode, 1}, {:code, :_raise_badarg, 2}},
    {{:code, :get_debug_info, 1}, {:code, :_raise_badarg, 2}},
    {{:code, :reset_coverage, 1}, {:code, :_raise_badarg, 2}},
    {{:code, :set_coverage_mode, 1}, {:code, :_raise_badarg, 2}},
    {{:code, :which, 1}, {:code_server, :is_loaded, 1}},
    {{:code_server, :call, 1}, {:code_server, :_folder_name, 1}},
    {{:code_server, :call, 1}, {:code_server, :_path_chars, 1}},
    {{:code_server, :call, 1}, {:erlang, :self, 0}},
    {{:code_server, :is_sticky, 1}, {:erlang, :module_loaded, 1}},
    {{:crypto, :_cipher_final, 2}, {:crypto, :_raise_error, 3}},
    {{:crypto, :_cipher_init, 6}, {:crypto, :_aes_cipher, 1}},
    {{:crypto, :_cipher_init, 6}, {:crypto, :_cipher_info, 3}},
    {{:crypto, :_cipher_init, 6}, {:crypto, :_iodata_to_bytes, 1}},
    {{:crypto, :_cipher_init, 6}, {:crypto, :_raise_error, 3}},
    {{:crypto, :_hash_final, 1}, {:crypto, :_sha256_hash_blocks, 2}},
    {{:crypto, :_hash_final, 1}, {:crypto, :_sha512_hash_blocks, 2}},
    {{:crypto, :_hash_init, 2}, {:crypto, :_raise_error, 3}},
    {{:crypto, :_hash_update, 2}, {:crypto, :_sha256_hash_blocks, 2}},
    {{:crypto, :_hash_update, 2}, {:crypto, :_sha512_hash_blocks, 2}},
    {{:crypto, :_iodata_to_bytes, 1}, {:erlang, :iolist_to_binary, 1}},
    {{:crypto, :_sha256_hash_blocks, 2}, {:crypto, :_sha2_constants, 0}},
    {{:crypto, :_sha512_hash_blocks, 2}, {:crypto, :_sha2_constants, 0}},
    {{:crypto, :cipher_info_nif, 1}, {:crypto, :_cipher_info, 3}},
    {{:crypto, :hash_final_nif, 1}, {:crypto, :_get_state, 2}},
    {{:crypto, :hash_final_nif, 1}, {:crypto, :_hash_final, 1}},
    {{:crypto, :hash_final_nif, 1}, {:crypto, :_raise_error, 3}},
    {{:crypto, :hash_init_nif, 1}, {:crypto, :_hash_init, 2}},
    {{:crypto, :hash_nif, 2}, {:crypto, :_hash_final, 1}},
    {{:crypto, :hash_nif, 2}, {:crypto, :_hash_init, 2}},
    {{:crypto, :hash_nif, 2}, {:crypto, :_hash_update, 2}},
    {{:crypto, :hash_update_nif, 2}, {:crypto, :_get_state, 2}},
    {{:crypto, :hash_update_nif, 2}, {:crypto, :_hash_update, 2}},
    {{:crypto, :hash_update_nif, 2}, {:crypto, :_raise_error, 3}},
    {{:crypto, :ng_crypto_final_nif, 1}, {:crypto, :_cipher_final, 2}},
    {{:crypto, :ng_crypto_final_nif, 1}, {:crypto, :_get_state, 2}},
    {{:crypto, :ng_crypto_final_nif, 1}, {:crypto, :_raise_error, 3}},
    {{:crypto, :ng_crypto_get_data_nif, 1}, {:crypto, :_get_state, 2}},
    {{:crypto, :ng_crypto_get_data_nif, 1}, {:crypto, :_raise_error, 3}},
    {{:crypto, :ng_crypto_init_nif, 4}, {:crypto, :_cipher_init, 6}},
    {{:crypto, :ng_crypto_init_nif, 4}, {:crypto, :_get_state, 2}},
    {{:crypto, :ng_crypto_init_nif, 4}, {:crypto, :_raise_error, 3}},
    {{:crypto, :ng_crypto_one_time_nif, 5}, {:crypto, :_cipher_final, 2}},
    {{:crypto, :ng_crypto_one_time_nif, 5}, {:crypto, :_cipher_init, 6}},
    {{:crypto, :ng_crypto_one_time_nif, 5}, {:crypto, :_cipher_update, 2}},
    {{:crypto, :ng_crypto_one_time_nif, 5}, {:crypto, :_iodata_to_bytes, 1}},
    {{:crypto, :ng_crypto_one_time_nif, 5}, {:crypto, :_raise_error, 3}},
    {{:crypto, :ng_crypto_update_nif, 2}, {:crypto, :_cipher_update, 2}},
    {{:crypto, :ng_crypto_update_nif, 2}, {:crypto, :_get_state, 2}},
    {{:crypto, :ng_crypto_update_nif, 2}, {:crypto, :_iodata_to_bytes, 1}},
    {{:crypto, :ng_crypto_update_nif, 2}, {:crypto, :_raise_error, 3}},
    {{:erl_erts_errors, :_format_atomics_error, 4}, {:atomics, :_get_array, 2}},
    {{:erl_erts_errors, :_format_atomics_error, 4}, {:erl_erts_errors, :_must_be_int, 3}},
    {{:erl_erts_errors, :_format_atomics_error, 4}, {:erl_erts_errors, :_must_be_list, 2}},
    {{:erl_erts_errors, :_format_counters_error, 4}, {:atomics, :_get_array, 2}},
    {{:erl_erts_errors, :_format_counters_error, 4}, {:erl_erts_errors, :_must_be_int, 3}},
    {{:erl_erts_errors, :_format_counters_error, 4}, {:erl_erts_errors, :_must_be_list, 2}},
    {{:erl_erts_errors, :_format_erlang_error, 3}, {:erl_stdlib_errors, :_is_iodata, 1}},
    {{:erl_erts_errors, :_format_erlang_error, 3}, {:erlang, :_is_valid_node_info_opts, 1}},
    {{:erl_erts_errors, :_format_erlang_error, 3}, {:erlang, :_is_valid_time_unit, 1}},
    {{:erl_erts_errors, :_format_erlang_error, 3}, {:erlang, :_parse_datetime, 2}},
    {{:erl_erts_errors, :_format_erlang_error, 3}, {:erlang, :_select_nodes, 1}},
    {{:erl_erts_errors, :_format_erlang_error, 3}, {:erlang, :md5_init, 0}},
    {{:erl_erts_errors, :_format_erlang_error, 3}, {:erlang, :self, 0}},
    {{:erl_erts_errors, :_format_error_map, 3}, {:erl_erts_errors, :_expand_error, 1}},
    {{:erl_erts_errors, :format_error, 2}, {:erl_erts_errors, :_format_atomics_error, 4}},
    {{:erl_erts_errors, :format_error, 2}, {:erl_erts_errors, :_format_counters_error, 4}},
    {{:erl_erts_errors, :format_error, 2}, {:erl_erts_errors, :_format_erlang_error, 3}},
    {{:erl_erts_errors, :format_error, 2}, {:erl_erts_errors, :_format_error_map, 3}},
    {{:erl_kernel_errors, :_format_error_map, 3}, {:erl_kernel_errors, :_expand_error, 1}},
    {{:erl_kernel_errors, :format_error, 2}, {:erl_kernel_errors, :_format_error_map, 3}},
    {{:erl_kernel_errors, :format_error, 2}, {:erl_kernel_errors, :_format_os_error, 3}},
    {{:erl_stdlib_errors, :_check_io_arguments, 2}, {:erl_stdlib_errors, :_must_be_fun, 2}},
    {{:erl_stdlib_errors, :_check_io_arguments, 2}, {:unicode, :_utf8_need, 1}},
    {{:erl_stdlib_errors, :_check_io_format, 3}, {:erl_stdlib_errors, :_check_format_string, 1}},
    {{:erl_stdlib_errors, :_check_io_format, 3}, {:erl_stdlib_errors, :_check_io_arguments, 2}},
    {{:erl_stdlib_errors, :_check_io_format, 3}, {:erl_stdlib_errors, :_must_be_list, 1}},
    {{:erl_stdlib_errors, :_format_binary_error, 3}, {:erl_stdlib_errors, :_must_be_binary, 1}},
    {{:erl_stdlib_errors, :_format_binary_error, 3},
     {:erl_stdlib_errors, :_must_be_binary_replacement, 1}},
    {{:erl_stdlib_errors, :_format_binary_error, 3},
     {:erl_stdlib_errors, :_must_be_endianness, 1}},
    {{:erl_stdlib_errors, :_format_binary_error, 3}, {:erl_stdlib_errors, :_must_be_hex_case, 1}},
    {{:erl_stdlib_errors, :_format_binary_error, 3}, {:erl_stdlib_errors, :_must_be_integer, 1}},
    {{:erl_stdlib_errors, :_format_binary_error, 3}, {:erl_stdlib_errors, :_must_be_list, 1}},
    {{:erl_stdlib_errors, :_format_binary_error, 3},
     {:erl_stdlib_errors, :_must_be_non_neg_integer, 1}},
    {{:erl_stdlib_errors, :_format_binary_error, 3}, {:erl_stdlib_errors, :_must_be_pattern, 1}},
    {{:erl_stdlib_errors, :_format_binary_error, 3}, {:erl_stdlib_errors, :_must_be_position, 1}},
    {{:erl_stdlib_errors, :_format_error_map, 3}, {:erl_stdlib_errors, :_expand_error, 1}},
    {{:erl_stdlib_errors, :_format_ets_error, 3}, {:erl_stdlib_errors, :_must_be_list, 1}},
    {{:erl_stdlib_errors, :_format_io_error, 3}, {:erl_stdlib_errors, :_unicode_char_data, 1}},
    {{:erl_stdlib_errors, :_format_lists_error, 2}, {:erl_stdlib_errors, :_must_be_list, 1}},
    {{:erl_stdlib_errors, :_format_maps_error, 2}, {:erl_stdlib_errors, :_must_be_fun, 2}},
    {{:erl_stdlib_errors, :_format_maps_error, 2}, {:erl_stdlib_errors, :_must_be_list, 1}},
    {{:erl_stdlib_errors, :_format_maps_error, 2}, {:erl_stdlib_errors, :_must_be_map, 1}},
    {{:erl_stdlib_errors, :_format_maps_error, 2},
     {:erl_stdlib_errors, :_must_be_map_iterator_order, 1}},
    {{:erl_stdlib_errors, :_format_maps_error, 2},
     {:erl_stdlib_errors, :_must_be_map_or_iter, 1}},
    {{:erl_stdlib_errors, :_format_math_error, 2}, {:erl_stdlib_errors, :_must_be_number, 1}},
    {{:erl_stdlib_errors, :_format_re_error, 3}, {:erl_stdlib_errors, :_must_be_iodata, 1}},
    {{:erl_stdlib_errors, :_format_re_error, 3},
     {:erl_stdlib_errors, :_must_be_re_replacement, 1}},
    {{:erl_stdlib_errors, :_format_re_error, 3}, {:erl_stdlib_errors, :_must_be_regexp, 1}},
    {{:erl_stdlib_errors, :_format_re_error, 3}, {:erl_stdlib_errors, :_re_compile_error, 1}},
    {{:erl_stdlib_errors, :_format_unicode_error, 2},
     {:erl_stdlib_errors, :_unicode_char_data, 1}},
    {{:erl_stdlib_errors, :_format_unicode_error, 2},
     {:erl_stdlib_errors, :_unicode_encoding, 1}},
    {{:erl_stdlib_errors, :_must_be_iodata, 1}, {:erl_stdlib_errors, :_is_iodata, 1}},
    {{:erl_stdlib_errors, :_must_be_map_or_iter, 1}, {:maps, :_iterator_entries, 1}},
    {{:erl_stdlib_errors, :_must_be_pattern, 1}, {:binary, :_is_valid_pattern, 1}},
    {{:erl_stdlib_errors, :_must_be_re_replacement, 1}, {:erl_stdlib_errors, :_is_iodata, 1}},
    {{:erl_stdlib_errors, :_must_be_regexp, 1}, {:erl_stdlib_errors, :_re_compile_error, 1}},
    {{:erl_stdlib_errors, :_re_compile_error, 1}, {:erl_stdlib_errors, :_is_iodata, 1}},
    {{:erl_stdlib_errors, :_re_compile_error, 1}, {:erlang, :iolist_to_binary, 1}},
    {{:erl_stdlib_errors, :_unicode_char_data, 1}, {:unicode, :_build_utf8, 2}},
    {{:erl_stdlib_errors, :_unicode_char_data, 1}, {:unicode, :_utf8_need, 1}},
    {{:erl_stdlib_errors, :format_error, 2}, {:erl_stdlib_errors, :_format_binary_error, 3}},
    {{:erl_stdlib_errors, :format_error, 2}, {:erl_stdlib_errors, :_format_error_map, 3}},
    {{:erl_stdlib_errors, :format_error, 2}, {:erl_stdlib_errors, :_format_ets_error, 3}},
    {{:erl_stdlib_errors, :format_error, 2}, {:erl_stdlib_errors, :_format_io_error, 3}},
    {{:erl_stdlib_errors, :format_error, 2}, {:erl_stdlib_errors, :_format_lists_error, 2}},
    {{:erl_stdlib_errors, :format_error, 2}, {:erl_stdlib_errors, :_format_maps_error, 2}},
    {{:erl_stdlib_errors, :format_error, 2}, {:erl_stdlib_errors, :_format_math_error, 2}},
    {{:erl_stdlib_errors, :format_error, 2}, {:erl_stdlib_errors, :_format_re_error, 3}},
    {{:erl_stdlib_errors, :format_error, 2}, {:erl_stdlib_errors, :_format_unicode_error, 2}},
    {{:erlang, :_adler32_iodata, 2}, {:erlang, :_iolist_chunks, 2}},
    {{:erlang, :_adler32_iodata, 2}, {:zlib, :_adler32, 2}},
    {{:erlang, :_allocator_info, 2}, {:erlang, :_alloc_util_allocators, 0}},
    {{:erlang, :_decode_external_term, 3}, {:erlang, :_local_term_hash, 1}},
    {{:erlang, :_decode_external_term, 3}, {:erlang, :_text_to_float, 1}},
    {{:erlang, :_decode_external_term, 3}, {:zlib, :_inflate, 2}},
    {{:erlang, :_encode_external_term, 2}, {:erlang, :_fun_identity, 1}},
    {{:erlang, :_encode_external_term, 2}, {:erlang, :_local_term_hash, 1}},
    {{:erlang, :_encode_external_term, 2}, {:erlang, :float_to_binary, 2}},
    {{:erlang, :_make_hash, 1}, {:erlang, :_atom_hash, 1}},
    {{:erlang, :_make_hash, 1}, {:erlang, :_make_hash2, 1}},
    {{:erlang, :_make_hash2, 1}, {:erlang, :_atom_hash, 1}},
    {{:erlang, :_monitor, 3}, {:erlang, :_monitor_options, 1}},
    {{:erlang, :_next_heap_size, 1}, {:erlang, :_heap_sizes, 0}},
    {{:erlang, :_process_flag_value, 2}, {:erlang, :_next_heap_size, 1}},
    {{:erlang, :_spawn_options, 2}, {:erlang, :_monitor_options, 1}},
    {{:erlang, :_spawn_options, 2}, {:erlang, :_process_flag_value, 2}},
    {{:erlang, :_spawn_with_options, 5}, {:erlang, :_spawn_options, 2}},
    {{:erlang, :_spawn_with_options, 5}, {:erlang, :_start_with_options, 5}},
    {{:erlang, :adler32, 1}, {:erlang, :_adler32_iodata, 2}},
    {{:erlang, :adler32, 2}, {:erlang, :_adler32_iodata, 2}},
    {{:erlang, :adler32, 2}, {:erlang, :_uint32, 1}},
    {{:erlang, :adler32_combine, 3}, {:erlang, :_uint32, 1}},
    {{:erlang, :adler32_combine, 3}, {:zlib, :_adler32_combine, 3}},
    {{:erlang, :big_binary_to_int, 2}, {:erts_internal, :_parse_integer, 2}},
    {{:erlang, :binary_part, 2}, {:erlang, :_binary_part, 3}},
    {{:erlang, :binary_part, 3}, {:erlang, :_binary_part, 3}},
    {{:erlang, :binary_to_atom, 2}, {:erlang, :_binary_atom_text, 2}},
    {{:erlang, :binary_to_existing_atom, 2}, {:erlang, :_binary_atom_text, 2}},
    {{:erlang, :binary_to_existing_atom, 2}, {:erlang, :_existing_atom, 1}},
    {{:erlang, :binary_to_float, 1}, {:erlang, :_text_to_float, 1}},
    {{:erlang, :binary_to_term, 1}, {:erlang, :_decode_external_term, 3}},
    {{:erlang, :binary_to_term, 2}, {:erlang, :_decode_external_term, 3}},
    {{:erlang, :binary_to_term, 2}, {:erlang, :_existing_atom, 1}},
    {{:erlang, :cancel_timer, 1}, {:erlang, :_stop_or_read_timer, 3}},
    {{:erlang, :cancel_timer, 2}, {:erlang, :_stop_or_read_timer, 3}},
    {{:erlang, :crc32, 1}, {:erlang, :iolist_to_binary, 1}},
    {{:erlang, :crc32, 1}, {:zlib, :_crc32, 2}},
    {{:erlang, :crc32, 2}, {:erlang, :_uint32, 1}},
    {{:erlang, :crc32, 2}, {:erlang, :iolist_to_binary, 1}},
    {{:erlang, :crc32, 2}, {:zlib, :_crc32, 2}},
    {{:erlang, :crc32_combine, 3}, {:erlang, :_uint32, 1}},
    {{:erlang, :crc32_combine, 3}, {:zlib, :_crc32_combine, 3}},
    {{:erlang, :date, 0}, {:erlang, :localtime, 0}},
    {{:erlang, :decode_packet, 3}, {:erlang, :_packet_get_length, 5}},
    {{:erlang, :decode_packet, 3}, {:erlang, :_packet_parse_http, 3}},
    {{:erlang, :decode_packet, 3}, {:erlang, :_packet_parse_ssl, 2}},
    {{:erlang, :demonitor, 1}, {:erlang, :_demonitor, 2}},
    {{:erlang, :demonitor, 2}, {:erlang, :_demonitor, 2}},
    {{:erlang, :error, 1}, {:erlang, :error, 3}},
    {{:erlang, :error, 2}, {:erlang, :error, 3}},
    {{:erlang, :exit, 2}, {:erlang, :_exit, 4}},
    {{:erlang, :exit, 3}, {:erlang, :_exit, 4}},
    {{:erlang, :exit_signal, 2}, {:erlang, :_exit, 4}},
    {{:erlang, :exit_signal, 3}, {:erlang, :_exit, 4}},
    {{:erlang, :external_size, 1}, {:erlang, :_encode_external_term, 2}},
    {{:erlang, :external_size, 2}, {:erlang, :_encode_external_term, 2}},
    {{:erlang, :external_size, 2}, {:erlang, :_external_term_options, 1}},
    {{:erlang, :float_to_binary, 1}, {:erlang, :float_to_binary, 2}},
    {{:erlang, :float_to_list, 1}, {:erlang, :float_to_binary, 2}},
    {{:erlang, :float_to_list, 2}, {:erlang, :float_to_binary, 2}},
    {{:erlang, :fun_info, 2}, {:erlang, :_fun_identity, 1}},
    {{:erlang, :fun_info_mfa, 1}, {:erlang, :fun_info, 2}},
    {{:erlang, :group_leader, 2}, {:erts_internal, :group_leader, 2}},
    {{:erlang, :integer_to_binary, 1}, {:erlang, :integer_to_binary, 2}},
    {{:erlang, :integer_to_list, 1}, {:erlang, :integer_to_list, 2}},
    {{:erlang, :iolist_to_binary, 1}, {:erlang, :list_to_binary, 1}},
    {{:erlang, :iolist_to_iovec, 1}, {:erlang, :iolist_to_binary, 1}},
    {{:erlang, :link, 1}, {:erlang, :_link, 2}},
    {{:erlang, :link, 2}, {:erlang, :_link, 2}},
    {{:erlang, :list_to_atom, 1}, {:erlang, :_list_atom_text, 1}},
    {{:erlang, :list_to_binary, 1}, {:erlang, :_iolist_chunks, 2}},
    {{:erlang, :list_to_bitstring, 1}, {:erlang, :_iolist_chunks, 2}},
    {{:erlang, :list_to_existing_atom, 1}, {:erlang, :_existing_atom, 1}},
    {{:erlang, :list_to_existing_atom, 1}, {:erlang, :_list_atom_text, 1}},
    {{:erlang, :list_to_float, 1}, {:erlang, :_text_to_float, 1}},
    {{:erlang, :localtime, 0}, {:erlang, :universaltime, 0}},
    {{:erlang, :localtime, 0}, {:erlang, :universaltime_to_localtime, 1}},
    {{:erlang, :localtime_to_universaltime, 2}, {:erlang, :_parse_datetime, 2}},
    {{:erlang, :match_spec_test, 3}, {:ets, :_ms_compile, 1}},
    {{:erlang, :md5, 1}, {:erlang, :iolist_to_binary, 1}},
    {{:erlang, :md5, 1}, {:erlang, :md5_final, 1}},
    {{:erlang, :md5, 1}, {:erlang, :md5_init, 0}},
    {{:erlang, :md5, 1}, {:erlang, :md5_update, 2}},
    {{:erlang, :md5_final, 1}, {:erlang, :_md5_hash_blocks, 2}},
    {{:erlang, :md5_update, 2}, {:erlang, :_md5_hash_blocks, 2}},
    {{:erlang, :md5_update, 2}, {:erlang, :iolist_to_binary, 1}},
    {{:erlang, :monitor, 2}, {:erlang, :_monitor, 3}},
    {{:erlang, :monitor, 3}, {:erlang, :_monitor, 3}},
    {{:erlang, :monitor_node, 2}, {:erlang, :_monitor_node_error, 2}},
    {{:erlang, :monitor_node, 3}, {:erlang, :_monitor_node_error, 2}},
    {{:erlang, :monotonic_time, 1}, {:erlang, :_convert_native_time, 2}},
    {{:erlang, :monotonic_time, 1}, {:erlang, :_is_valid_time_unit, 1}},
    {{:erlang, :monotonic_time, 1}, {:erlang, :monotonic_time, 0}},
    {{:erlang, :nodes, 1}, {:erlang, :_select_nodes, 1}},
    {{:erlang, :nodes, 2}, {:erlang, :_is_valid_node_info_opts, 1}},
    {{:erlang, :nodes, 2}, {:erlang, :_select_nodes, 1}},
    {{:erlang, :now, 0}, {:os, :system_time, 0}},
    {{:erlang, :open_port, 2}, {:erts_internal, :open_port, 2}},
    {{:erlang, :phash, 2}, {:erlang, :_make_hash, 1}},
    {{:erlang, :phash2, 1}, {:erlang, :_make_hash2, 1}},
    {{:erlang, :phash2, 2}, {:erlang, :_make_hash2, 1}},
    {{:erlang, :port_call, 2}, {:erts_internal, :port_call, 3}},
    {{:erlang, :port_call, 3}, {:erts_internal, :port_call, 3}},
    {{:erlang, :port_close, 1}, {:erts_internal, :port_close, 1}},
    {{:erlang, :port_command, 2}, {:erts_internal, :port_command, 3}},
    {{:erlang, :port_command, 3}, {:erts_internal, :port_command, 3}},
    {{:erlang, :port_connect, 2}, {:erts_internal, :port_connect, 2}},
    {{:erlang, :port_control, 3}, {:erts_internal, :port_control, 3}},
    {{:erlang, :port_info, 1}, {:erts_internal, :port_info, 1}},
    {{:erlang, :port_info, 2}, {:erts_internal, :port_info, 2}},
    {{:erlang, :process_flag, 2}, {:erlang, :_process_flag_value, 2}},
    {{:erlang, :read_timer, 1}, {:erlang, :_stop_or_read_timer, 3}},
    {{:erlang, :read_timer, 2}, {:erlang, :_stop_or_read_timer, 3}},
    {{:erlang, :send, 2}, {:erlang, :_send, 3}},
    {{:erlang, :send, 3}, {:erlang, :_send, 3}},
    {{:erlang, :send_after, 3}, {:erlang, :_start_timer, 5}},
    {{:erlang, :send_after, 4}, {:erlang, :_start_timer, 5}},
    {{:erlang, :set_cookie, 2}, {:erlang, :error, 1}},
    {{:erlang, :split_binary, 2}, {:erlang, :byte_size, 1}},
    {{:erlang, :spawn_link, 3}, {:erlang, :_spawn_with_options, 5}},
    {{:erlang, :spawn_opt, 4}, {:erlang, :_spawn_with_options, 5}},
    {{:erlang, :start_timer, 3}, {:erlang, :_start_timer, 5}},
    {{:erlang, :start_timer, 4}, {:erlang, :_start_timer, 5}},
    {{:erlang, :system_flag, 2}, {:erlang, :_next_heap_size, 1}},
    {{:erlang, :system_flag, 2}, {:erlang, :_process_flag_value, 2}},
    {{:erlang, :system_flag, 2}, {:erlang, :format_cpu_topology, 1}},
    {{:erlang, :system_flag, 2}, {:erlang, :self, 0}},
    {{:erlang, :system_flag, 2}, {:erlang, :set_cpu_topology, 1}},
    {{:erlang, :system_info, 1}, {:erlang, :_alloc_util_allocators, 0}},
    {{:erlang, :system_info, 1}, {:erlang, :_allocator_info, 2}},
    {{:erlang, :system_info, 1}, {:erlang, :_heap_sizes, 0}},
    {{:erlang, :system_info, 1}, {:erlang, :_system_info_report, 1}},
    {{:erlang, :system_info, 1}, {:erlang, :self, 0}},
    {{:erlang, :system_time, 0}, {:os, :system_time, 0}},
    {{:erlang, :system_time, 1}, {:os, :system_time, 1}},
    {{:erlang, :term_to_binary, 1}, {:erlang, :_encode_external_term, 2}},
    {{:erlang, :term_to_binary, 2}, {:erlang, :_encode_external_term, 2}},
    {{:erlang, :term_to_binary, 2}, {:erlang, :_external_term_options, 1}},
    {{:erlang, :term_to_binary, 2}, {:zlib, :_deflate, 2}},
    {{:erlang, :term_to_iovec, 1}, {:erlang, :term_to_binary, 1}},
    {{:erlang, :term_to_iovec, 2}, {:erlang, :term_to_binary, 2}},
    {{:erlang, :time, 0}, {:erlang, :localtime, 0}},
    {{:erlang, :time_offset, 0}, {:erlang, :monotonic_time, 0}},
    {{:erlang, :time_offset, 0}, {:os, :system_time, 0}},
    {{:erlang, :time_offset, 1}, {:erlang, :_convert_native_time, 2}},
    {{:erlang, :time_offset, 1}, {:erlang, :_is_valid_time_unit, 1}},
    {{:erlang, :time_offset, 1}, {:erlang, :time_offset, 0}},
    {{:erlang, :timestamp, 0}, {:os, :system_time, 0}},
    {{:erlang, :unique_integer, 1}, {:erlang, :unique_integer, 0}},
    {{:erlang, :universaltime, 0}, {:erlang, :posixtime_to_universaltime, 1}},
    {{:erlang, :universaltime, 0}, {:os, :system_time, 0}},
    {{:erlang, :universaltime_to_localtime, 1}, {:erlang, :_parse_datetime, 2}},
    {{:erlang, :universaltime_to_posixtime, 1}, {:erlang, :_parse_datetime, 2}},
    {{:erlang, :unregister, 1}, {:io, :put_chars, 2}},
    {{:error_handler, :_raise_undef, 1}, {:erlang, :raise, 3}},
    {{:error_handler, :raise_undef_exception, 3}, {:error_handler, :_raise_undef, 1}},
    {{:error_handler, :undefined_function, 3}, {:code, :ensure_loaded, 1}},
    {{:error_handler, :undefined_function, 3}, {:erlang, :function_exported, 3}},
    {{:error_handler, :undefined_function, 3}, {:erlang, :length, 1}},
    {{:error_handler, :undefined_function, 3}, {:error_handler, :raise_undef_exception, 3}},
    {{:error_handler, :undefined_lambda, 3}, {:code, :ensure_loaded, 1}},
    {{:error_handler, :undefined_lambda, 3}, {:erlang, :apply, 2}},
    {{:error_handler, :undefined_lambda, 3}, {:error_handler, :_raise_undef, 1}},
    {{:erts_debug, :_term_words, 2}, {:erlang, :_fun_identity, 1}},
    {{:erts_debug, :flat_size, 1}, {:erts_debug, :_term_words, 2}},
    {{:erts_debug, :size, 1}, {:erts_debug, :_term_words, 2}},
    {{:erts_internal, :beamfile_chunk, 2}, {:erts_internal, :_beam_chunks, 1}},
    {{:erts_internal, :beamfile_module_md5, 1}, {:erlang, :md5, 1}},
    {{:erts_internal, :beamfile_module_md5, 1}, {:erts_internal, :_beam_chunks, 1}},
    {{:erts_internal, :beamfile_module_md5, 1}, {:erts_internal, :_has_valid_beam_tables, 1}},
    {{:erts_internal, :binary_to_integer, 2}, {:erts_internal, :_parse_integer, 2}},
    {{:erts_internal, :check_process_code, 3}, {:erlang, :self, 0}},
    {{:erts_internal, :check_process_code, 3}, {:erts_internal, :check_process_code, 1}},
    {{:erts_internal, :counters_add, 3}, {:atomics, :_get_atomic, 3}},
    {{:erts_internal, :counters_add, 3}, {:atomics, :_get_increment, 1}},
    {{:erts_internal, :counters_get, 2}, {:atomics, :_get_atomic, 3}},
    {{:erts_internal, :counters_info, 1}, {:atomics, :_get_array, 2}},
    {{:erts_internal, :counters_put, 3}, {:atomics, :_get_atomic, 3}},
    {{:erts_internal, :counters_put, 3}, {:atomics, :_get_value, 2}},
    {{:erts_internal, :crasher, 6}, {:erlang, :exit, 1}},
    {{:erts_internal, :dist_spawn_request, 4}, {:erlang, :_monitor_options, 1}},
    {{:erts_internal, :group_leader, 2}, {:io, :put_chars, 2}},
    {{:erts_internal, :prepare_loading, 2}, {:erts_internal, :_beam_chunks, 1}},
    {{:erts_internal, :prepare_loading, 2}, {:erts_internal, :_beam_module_name, 1}},
    {{:erts_internal, :prepare_loading, 2}, {:erts_internal, :_has_valid_beam_tables, 1}},
    {{:erts_internal, :spawn_request, 4}, {:erlang, :_spawn_options, 2}},
    {{:erts_internal, :spawn_request, 4}, {:erlang, :_start_with_options, 5}},
    {{:erts_internal, :suspend_process, 2}, {:erlang, :self, 0}},
    {{:ets, :_ms_compile, 1}, {:erlang, :*, 2}},
    {{:ets, :_ms_compile, 1}, {:erlang, :+, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :+, 2}},
    {{:ets, :_ms_compile, 1}, {:erlang, :-, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :-, 2}},
    {{:ets, :_ms_compile, 1}, {:erlang, :/, 2}},
    {{:ets, :_ms_compile, 1}, {:erlang, :"/=", 2}},
    {{:ets, :_ms_compile, 1}, {:erlang, :<, 2}},
    {{:ets, :_ms_compile, 1}, {:erlang, :"=/=", 2}},
    {{:ets, :_ms_compile, 1}, {:erlang, :"=:=", 2}},
    {{:ets, :_ms_compile, 1}, {:erlang, :"=<", 2}},
    {{:ets, :_ms_compile, 1}, {:erlang, :==, 2}},
    {{:ets, :_ms_compile, 1}, {:erlang, :>, 2}},
    {{:ets, :_ms_compile, 1}, {:erlang, :>=, 2}},
    {{:ets, :_ms_compile, 1}, {:erlang, :abs, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :band, 2}},
    {{:ets, :_ms_compile, 1}, {:erlang, :binary_part, 2}},
    {{:ets, :_ms_compile, 1}, {:erlang, :binary_part, 3}},
    {{:ets, :_ms_compile, 1}, {:erlang, :bit_size, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :bnot, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :bor, 2}},
    {{:ets, :_ms_compile, 1}, {:erlang, :bsl, 2}},
    {{:ets, :_ms_compile, 1}, {:erlang, :bsr, 2}},
    {{:ets, :_ms_compile, 1}, {:erlang, :bxor, 2}},
    {{:ets, :_ms_compile, 1}, {:erlang, :byte_size, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :ceil, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :div, 2}},
    {{:ets, :_ms_compile, 1}, {:erlang, :element, 2}},
    {{:ets, :_ms_compile, 1}, {:erlang, :float, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :floor, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :hd, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :is_atom, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :is_binary, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :is_bitstring, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :is_boolean, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :is_float, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :is_function, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :is_function, 2}},
    {{:ets, :_ms_compile, 1}, {:erlang, :is_integer, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :is_integer, 3}},
    {{:ets, :_ms_compile, 1}, {:erlang, :is_list, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :is_map, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :is_map_key, 2}},
    {{:ets, :_ms_compile, 1}, {:erlang, :is_number, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :is_pid, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :is_port, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :is_record, 3}},
    {{:ets, :_ms_compile, 1}, {:erlang, :is_reference, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :is_tuple, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :length, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :map_get, 2}},
    {{:ets, :_ms_compile, 1}, {:erlang, :map_size, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :max, 2}},
    {{:ets, :_ms_compile, 1}, {:erlang, :min, 2}},
    {{:ets, :_ms_compile, 1}, {:erlang, :node, 0}},
    {{:ets, :_ms_compile, 1}, {:erlang, :node, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :not, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :rem, 2}},
    {{:ets, :_ms_compile, 1}, {:erlang, :round, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :self, 0}},
    {{:ets, :_ms_compile, 1}, {:erlang, :size, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :tl, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :trunc, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :tuple_size, 1}},
    {{:ets, :_ms_compile, 1}, {:erlang, :xor, 2}},
    {{:ets, :_ms_compile, 1}, {:ets, :_ms_print_term, 3}},
    {{:ets, :_select, 4}, {:ets, :_ms_compile, 1}},
    {{:ets, :_select_batch_hashed, 3}, {:erlang, :make_ref, 0}},
    {{:ets, :_select_batch_ordered, 3}, {:erlang, :make_ref, 0}},
    {{:ets, :_select_continue, 2}, {:ets, :_select_batch_hashed, 3}},
    {{:ets, :_select_continue, 2}, {:ets, :_select_batch_ordered, 3}},
    {{:ets, :_select_limit, 4}, {:ets, :_ms_compile, 1}},
    {{:ets, :_select_limit, 4}, {:ets, :_select_batch_hashed, 3}},
    {{:ets, :_select_limit, 4}, {:ets, :_select_batch_ordered, 3}},
    {{:ets, :info, 1}, {:ets, :_info_item, 2}},
    {{:ets, :info, 2}, {:ets, :_info_item, 2}},
    {{:ets, :internal_select_delete, 2}, {:ets, :_select, 4}},
    {{:ets, :lookup_element, 3}, {:ets, :_lookup_element, 1}},
    {{:ets, :lookup_element, 4}, {:ets, :_lookup_element, 1}},
    {{:ets, :match, 1}, {:ets, :_select_continue, 2}},
    {{:ets, :match, 2}, {:ets, :_select, 4}},
    {{:ets, :match, 3}, {:ets, :_select_limit, 4}},
    {{:ets, :match_object, 1}, {:ets, :_select_continue, 2}},
    {{:ets, :match_object, 2}, {:ets, :_select, 4}},
    {{:ets, :match_object, 3}, {:ets, :_select_limit, 4}},
    {{:ets, :match_spec_compile, 1}, {:erlang, :make_ref, 0}},
    {{:ets, :match_spec_compile, 1}, {:ets, :_ms_compile, 1}},
    {{:ets, :safe_fixtable, 2}, {:erlang, :monotonic_time, 0}},
    {{:ets, :safe_fixtable, 2}, {:erlang, :timestamp, 0}},
    {{:ets, :select, 1}, {:ets, :_select_continue, 2}},
    {{:ets, :select, 2}, {:ets, :_select, 4}},
    {{:ets, :select, 3}, {:ets, :_select_limit, 4}},
    {{:ets, :select_count, 2}, {:ets, :_select, 4}},
    {{:ets, :select_replace, 2}, {:ets, :_ms_keeps_key, 2}},
    {{:ets, :select_replace, 2}, {:ets, :_select, 4}},
    {{:ets, :select_reverse, 1}, {:ets, :_select_continue, 2}},
    {{:ets, :select_reverse, 2}, {:ets, :_select, 4}},
    {{:ets, :select_reverse, 3}, {:ets, :_select_limit, 4}},
    {{:ets, :update_counter, 3}, {:ets, :_update_counter, 1}},
    {{:ets, :update_counter, 4}, {:ets, :_update_counter, 1}},
    {{:ets, :update_element, 3}, {:ets, :_update_element, 1}},
    {{:ets, :update_element, 4}, {:ets, :_update_element, 1}},
    {{:file, :_join_line, 2}, {:file, :_text_to_chars, 1}},
    {{:file, :_join_line, 2}, {:file, :_write_term, 1}},
    {{:file, :_path_text, 1}, {:file, :_name_chars, 1}},
    {{:file, :_read_info, 3}, {:erlang, :posixtime_to_universaltime, 1}},
    {{:file, :_read_info, 3}, {:erlang, :universaltime_to_localtime, 1}},
    {{:file, :_read_info, 3}, {:file, :_path_text, 1}},
    {{:file, :_read_info, 3}, {:file, :_with_path, 2}},
    {{:file, :_read_info, 3}, {:lists, :member, 2}},
    {{:file, :_with_path, 2}, {:file, :_path_text, 1}},
    {{:file, :altname, 1}, {:file, :_path_text, 1}},
    {{:file, :format_error, 1}, {:erl_posix_msg, :message, 1}},
    {{:file, :format_error, 1}, {:file, :_join_line, 2}},
    {{:file, :format_error, 1}, {:file, :_write_term, 1}},
    {{:file, :get_cwd, 1}, {:file, :_name_chars, 1}},
    {{:file, :list_dir, 1}, {:file, :_with_path, 2}},
    {{:file, :list_dir_all, 1}, {:file, :_with_path, 2}},
    {{:file, :read_file, 1}, {:file, :_with_path, 2}},
    {{:file, :read_file, 2}, {:file, :_with_path, 2}},
    {{:file, :read_file_info, 1}, {:file, :_read_info, 3}},
    {{:file, :read_file_info, 2}, {:file, :_read_info, 3}},
    {{:file, :read_link, 1}, {:file, :_path_text, 1}},
    {{:file, :read_link_all, 1}, {:file, :read_link, 1}},
    {{:file, :read_link_info, 1}, {:file, :_read_info, 3}},
    {{:file, :read_link_info, 2}, {:file, :_read_info, 3}},
    {{:file, :set_cwd, 1}, {:file, :_with_path, 2}},
    {{:global, :re_register_name, 3}, {:global, :_check_args, 4}},
    {{:global, :register_name, 3}, {:global, :_check_args, 4}},
    {{:global, :register_name, 3}, {:logger, :log, 3}},
    {{:io, :_format_ansi_fragment, 1}, {:erlang, :iolist_to_binary, 1}},
    {{:io, :_style_ansi_text, 2}, {:io, :_ansi_style_to_css, 1}},
    {{:io, :_style_ansi_text, 2}, {:io, :_apply_ansi_codes, 2}},
    {{:io, :_style_ansi_text, 2}, {:io, :_read_ansi_sequence, 2}},
    {{:lists, :keymember, 3}, {:lists, :keyfind, 3}},
    {{:lists, :keysearch, 3}, {:lists, :keyfind, 3}},
    {{:logger, :_format_gen_server_terminate, 1}, {:logger, :_format_gen_server_reason, 1}},
    {{:logger, :_format_message, 2}, {:io_lib, :format, 2}},
    {{:logger, :_format_message, 2}, {:logger, :_format_gen_server_terminate, 1}},
    {{:logger, :_format_message, 2}, {:unicode, :characters_to_binary, 2}},
    {{:logger, :log_allowed, 4}, {:erlang, :get, 1}},
    {{:logger, :log_allowed, 4}, {:logger, :_format_message, 2}},
    {{:maps, :_iterator_entries, 1}, {:erts_internal, :map_next, 3}},
    {{:maps, :take, 2}, {:maps, :remove, 2}},
    {{:maps, :update, 3}, {:maps, :is_key, 2}},
    {{:maps, :update, 3}, {:maps, :put, 3}},
    {{:os, :cmd, 1}, {:os, :_cmd_error_cause, 1}},
    {{:os, :cmd, 2}, {:os, :_cmd_error_cause, 1}},
    {{:os, :perf_counter, 0}, {:erlang, :monotonic_time, 0}},
    {{:os, :system_time, 1}, {:erlang, :_convert_native_time, 2}},
    {{:os, :system_time, 1}, {:erlang, :_is_valid_time_unit, 1}},
    {{:os, :system_time, 1}, {:os, :system_time, 0}},
    {{:os, :timestamp, 0}, {:os, :system_time, 0}},
    {{:rand, :uniform, 0}, {:rand, :uniform_s, 1}},
    {{:rand, :uniform, 1}, {:rand, :uniform_s, 2}},
    {{:re, :compile, 1}, {:re, :compile, 2}},
    {{:re, :compile, 2}, {:erlang, :iolist_to_binary, 1}},
    {{:re, :compile, 2}, {:erlang, :make_ref, 0}},
    {{:re, :import, 1}, {:erlang, :make_ref, 0}},
    {{:re, :run, 2}, {:re, :run, 3}},
    {{:re, :run, 3}, {:erlang, :iolist_to_binary, 1}},
    {{:unicode, :_normalize_to_binary, 3}, {:unicode, :_read_normalization_input, 1}},
    {{:unicode, :characters_to_binary, 2}, {:unicode, :_build_utf8, 2}},
    {{:unicode, :characters_to_binary, 2}, {:unicode, :_utf8_need, 1}},
    {{:unicode, :characters_to_binary, 2}, {:unicode, :characters_to_binary_int, 2}},
    {{:unicode, :characters_to_list, 2}, {:unicode, :_build_utf8, 2}},
    {{:unicode, :characters_to_list, 2}, {:unicode, :_utf8_need, 1}},
    {{:unicode, :characters_to_list, 2}, {:unicode, :characters_to_list_int, 2}},
    {{:unicode, :characters_to_nfc_binary, 1}, {:unicode, :_normalize_to_binary, 3}},
    {{:unicode, :characters_to_nfc_list, 1}, {:unicode, :_read_normalization_input, 1}},
    {{:unicode, :characters_to_nfd_binary, 1}, {:unicode, :_normalize_to_binary, 3}},
    {{:unicode, :characters_to_nfkc_binary, 1}, {:unicode, :_normalize_to_binary, 3}},
    {{:unicode, :characters_to_nfkd_binary, 1}, {:unicode, :_normalize_to_binary, 3}},
    {{:unicode_util, :gc, 1}, {:unicode_util, :_starts_with_non_character, 1}},
    {{:unicode_util, :gc, 1}, {:unicode_util, :cp, 1}},
    {{:zlib, :_compress, 5}, {:zlib, :_deflate_blocks, 4}},
    {{:zlib, :_deflate, 2}, {:zlib, :_adler32, 2}},
    {{:zlib, :_deflate, 2}, {:zlib, :_deflate_blocks, 4}},
    {{:zlib, :_deflate_blocks, 4}, {:zlib, :_deflate_writer, 2}},
    {{:zlib, :_deflate_writer, 2}, {:zlib, :_huffman_code_lengths, 2}},
    {{:zlib, :_inflate, 2}, {:zlib, :_adler32, 2}},
    {{:zlib, :_inflate, 2}, {:zlib, :_inflate_blocks, 5}},
    {{:zlib, :_inflate, 2}, {:zlib, :_inflate_fail, 1}},
    {{:zlib, :_inflate_blocks, 5}, {:zlib, :_inflate_fail, 1}},
    {{:zlib, :compress, 1}, {:erlang, :iolist_to_iovec, 1}},
    {{:zlib, :compress, 1}, {:zlib, :_adler32, 2}},
    {{:zlib, :compress, 1}, {:zlib, :_compress, 5}},
    {{:zlib, :gunzip, 1}, {:erlang, :iolist_to_iovec, 1}},
    {{:zlib, :gunzip, 1}, {:zlib, :_crc32, 2}},
    {{:zlib, :gunzip, 1}, {:zlib, :_decompress, 4}},
    {{:zlib, :gunzip, 1}, {:zlib, :_inflate_blocks, 5}},
    {{:zlib, :gunzip, 1}, {:zlib, :_inflate_fail, 1}},
    {{:zlib, :gzip, 1}, {:erlang, :iolist_to_iovec, 1}},
    {{:zlib, :gzip, 1}, {:zlib, :_compress, 5}},
    {{:zlib, :gzip, 1}, {:zlib, :_crc32, 2}},
    {{:zlib, :uncompress, 1}, {:erlang, :iolist_to_iovec, 1}},
    {{:zlib, :uncompress, 1}, {:zlib, :_adler32, 2}},
    {{:zlib, :uncompress, 1}, {:zlib, :_decompress, 4}},
    {{:zlib, :uncompress, 1}, {:zlib, :_inflate_blocks, 5}},
    {{:zlib, :uncompress, 1}, {:zlib, :_inflate_fail, 1}},
    {{:zlib, :unzip, 1}, {:erlang, :iolist_to_iovec, 1}},
    {{:zlib, :unzip, 1}, {:zlib, :_decompress, 4}},
    {{:zlib, :unzip, 1}, {:zlib, :_inflate_blocks, 5}},
    {{:zlib, :zip, 1}, {:erlang, :iolist_to_iovec, 1}},
    {{:zlib, :zip, 1}, {:zlib, :_compress, 5}}
  ]

  # The private port that explains why a call of a function of :io that takes a format failed. The
  # formatting of its errors in the client runtime calls it when it's in a bundle, and gives only the
  # bare "argument error" otherwise. So it ships only in apps whose code reaches one of these
  # functions.
  @io_format_edges for function <- [:format, :fwrite],
                       arity <- 1..3,
                       do: {{:io, function, arity}, {:erl_stdlib_errors, :_check_io_format, 3}}

  # Ported Erlang functions that call callbacks. Each has an async version in its JS file, between
  # "// Start async <fun>/<arity>" and "// End async <fun>/<arity>" markers, which awaits the
  # callbacks. Waiting code calls it, so a callback that awaits a task is waited for, and it's
  # rendered right after the port wherever the port is. An async version calls nothing but what the
  # port calls and the async versions of those, so it has no "Deps" comment of its own.
  # :error_handler.undefined_function/3, :error_handler.undefined_lambda/3 and :file.format_error/1 call
  # a callback too, but have no async version (see @pausable_ported_erlang_mfas).
  @async_ported_erlang_mfas [
    # Stays a port for the bundle size.
    {:elixir_erl_pass, :no_parens_remote, 2},
    # Stays a port because pausable code doesn't go through it.
    {:erlang, :apply, 2}
  ]

  # Ported Erlang functions that call callbacks, so a function that calls one can pause: a callback can
  # wait for a message. The ones without an async version have a block in the scheduler, which lets the
  # callback wait in pausable code (see Hologram.Compiler.Bytecode.Instructions.Calls).
  @pausable_ported_erlang_mfas [
    {:error_handler, :undefined_function, 3},
    {:error_handler, :undefined_lambda, 3},
    {:file, :format_error, 1}
    | @async_ported_erlang_mfas
  ]

  # Manually ported Elixir functions (see @manually_ported_elixir_mfas) that call callbacks. Each has a
  # waiting version in its JS file, keyed "<fun>@async/<arity>", which awaits what it calls. Waiting
  # code calls it, so a callback that awaits a task is waited for, and it's registered together with
  # the port (see Compiler.render_ported_functions/2). It calls the waiting versions of the compiled
  # functions the port calls, so those have to be in @ported_option_edges, which the walks that list
  # the waiting functions and copies follow (see list_async_copy_mfas/2).
  @async_manually_ported_elixir_mfas [{String, :replace, 3}]

  # The vertex a function has an edge to when it can call a callback itself: its body calls an
  # anonymous function or makes a remote call it can pass a callback to on a module only known at
  # runtime, or it's one of @pausable_ported_erlang_mfas. A function that reaches it can end up calling
  # a callback, so it's the only kind that needs a waiting copy (see list_async_copy_mfas/2). It's
  # shaped like an MFA so walks that skip module vertices (opaque_vertex?: &is_atom/1) still reach
  # it, and of a module that doesn't exist, so no listing of the functions to bundle keeps it.
  @callback_call_vertex {:"$callback_call", :call, 0}

  # See otp_vertex/1 and server_vertex/1.
  @otp_function :"$otp"

  # See records_vertex/1.
  @records_function :"$records"

  # The modules of the option vertices (see option_vertex/1 and option_by_name_vertex/1).
  @option_module :"$option"
  @option_by_name_module :"$option_by_name"

  # What the port of an Elixir function calls only for some args, by the rule that tells which calls
  # can have such args (see Hologram.Compiler.FixedOptions). The rule's option vertex has an edge to it,
  # so it's in each bundle with such a call, and not in the others.
  @ported_option_edges [
    {:replace_args, {String, :replace, 4}},
    {:syntax_colors, {:io, :_format_ansi_fragment, 1}}
  ]

  # The option vertices of the rules in @ported_option_edges, with the function they lead to.
  @ported_option_vertices for {rule, mfa} <- @ported_option_edges,
                              module <- [@option_module, @option_by_name_module],
                              into: %{},
                              do: {{module, rule, 0}, mfa}

  # The ported functions that use the class for the client's files (see file_system.mjs), directly
  # or through a helper. A page or a chunk that holds one loads the script with the class (see
  # Hologram.Compiler.put_file_system_chunk/1).
  @file_system_mfas [
    {:file, :list_dir, 1},
    {:file, :list_dir_all, 1},
    {:file, :read_file, 1},
    {:file, :read_file, 2},
    {:file, :read_file_info, 1},
    {:file, :read_file_info, 2},
    {:file, :read_link_info, 1},
    {:file, :read_link_info, 2},
    {:file, :set_cwd, 1}
  ]

  # Ported functions, Erlang and Elixir ones, that wait for a promise, like the ones that read a
  # file. A function that calls one can pause (see Hologram.Compiler.PausableFunctions). A port here
  # that calls no callback has no edge to @callback_call_vertex, and none has an async version: in
  # waiting code, which doesn't run on the scheduler, a call of one raises. The compiler registers
  # the Erlang ones with Interpreter.defineWaitingPort(). No Elixir one is listed yet: its entry (see
  # Compiler.render_ported_functions/2) would have to register it that way too.
  @waiting_ported_mfas [{:file, :altname, 1} | @file_system_mfas]

  # These functions are transpiled manually for at least one of the following reasons:
  # * the transpiled output is too large
  # * the transpiled output is deeply nested
  # * the function doesn't make sense on the client side
  # * the function must access the Hologram client runtime
  # * the function has only a client-side implementation
  @manually_ported_elixir_mfas [
    {Code, :ensure_compiled, 1},
    {ErlangError, :normalize, 2},
    {Exception, :format_stacktrace, 1},
    {FunctionClauseError, :blame, 2},
    {FunctionClauseError, :message, 1},
    {Hologram, :schedule_action, 1},
    {Hologram.Auth, :can?, 3},
    {Hologram.Auth, :can?, 4},
    # The grant verbs and the role checks, hand-written for the client the way the data verbs below
    # are: one spelling on both tiers. A role check asks the grant store on the server and the grant
    # rows it holds in the browser. A grant verb differs at the end - the server writes the store,
    # the browser appends a create or a delete of the grant row to the running batch, and the
    # server replays the gate when the batch lands. The grant verbs' /2 forms are ported only to
    # refuse, since a global grant is trusted-only, and their /4 forms only to refuse the trust
    # claim, which is the server's to make.
    {Hologram.Auth, :grant_role, 2},
    {Hologram.Auth, :grant_role, 3},
    {Hologram.Auth, :grant_role, 4},
    {Hologram.Auth, :has_role?, 2},
    {Hologram.Auth, :has_role?, 3},
    {Hologram.Auth, :revoke_role, 2},
    {Hologram.Auth, :revoke_role, 3},
    {Hologram.Auth, :revoke_role, 4},
    # The data verbs, hand-written for the client the way the query stages are: one spelling on
    # both tiers, so a domain helper reading and writing through them moves between an action, a
    # command and a job untouched. What differs underneath is only where the rows are.
    {Hologram.DB, :create, 1},
    {Hologram.DB, :create!, 1},
    {Hologram.DB, :delete, 1},
    {Hologram.DB, :delete, 2},
    {Hologram.DB, :delete!, 1},
    {Hologram.DB, :delete!, 2},
    {Hologram.DB, :read, 1},
    {Hologram.DB, :read, 2},
    {Hologram.DB, :rollback, 1},
    {Hologram.DB, :transaction, 1},
    {Hologram.DB, :transaction, 2},
    {Hologram.DB, :update, 1},
    {Hologram.DB, :update, 3},
    {Hologram.DB, :update!, 1},
    {Hologram.DB, :update!, 3},
    {Hologram.Entity, :generate_id, 0},
    # Constructing an entity and validating one both read what the type DECLARES - its defaults,
    # its constraints, the attributes a caller may set - and an entity module ships no reflection
    # to the client. The ports read the model the build bakes instead, for the reason the query
    # stages do, and keeping the transpiled originals out of the bundle is what makes that the
    # only answer they can give.
    {Hologram.Entity, :new, 1},
    {Hologram.Entity, :new, 2},
    {Hologram.Entity, :validate, 1},
    {Hologram.Entity, :validate, 2},
    {Hologram.JS, :call, 4},
    {Hologram.JS, :call_function, 3},
    {Hologram.JS, :delete, 3},
    {Hologram.JS, :dispatch_event, 5},
    {Hologram.JS, :element, 1},
    {Hologram.JS, :eval, 1},
    {Hologram.JS, :exec, 1},
    {Hologram.JS, :get, 3},
    {Hologram.JS, :instanceof, 3},
    {Hologram.JS, :new, 3},
    {Hologram.JS, :set, 4},
    {Hologram.JS, :typeof, 2},
    # The query stages build the PLAIN term the client's kernel evaluates, and the write stages
    # record on the entity struct an action is holding. Both validate against the model baked into
    # the bundle rather than against entity reflection, which no client carries - and keeping the
    # transpiled originals out of the bundle is what makes that possible. trust/1 is here to be
    # REFUSED: the server's authority is not a client's to claim, on a write or on a read.
    # A job is an entity type, so enqueuing one is an ordinary create of its row - what this port
    # carries past that is the option parsing and the refusals. Cancelling one appends a write of
    # its own kind, which the server applies if the job hasn't ended.
    {Hologram.Job, :cancel, 1},
    {Hologram.Job, :cancel, 2},
    {Hologram.Job, :create, 1},
    {Hologram.Job, :create, 2},
    {Hologram.Job, :create, 3},
    {Hologram.Job, :create!, 1},
    {Hologram.Job, :create!, 2},
    {Hologram.Job, :create!, 3},
    {Hologram.Job, :framework_field_names, 0},
    {Hologram.Query.Stage, :add_relationship, 3},
    {Hologram.Query.Stage, :count, 1},
    {Hologram.Query.Stage, :decrement, 3},
    {Hologram.Query.Stage, :delete_relationship, 3},
    {Hologram.Query.Stage, :filter, 2},
    {Hologram.Query.Stage, :filter, 3},
    {Hologram.Query.Stage, :include, 2},
    {Hologram.Query.Stage, :include, 3},
    {Hologram.Query.Stage, :increment, 3},
    {Hologram.Query.Stage, :normalize, 1},
    {Hologram.Query.Stage, :one, 1},
    {Hologram.Query.Stage, :pinned_value, 1},
    {Hologram.Query.Stage, :put_attribute, 2},
    {Hologram.Query.Stage, :put_attribute, 3},
    {Hologram.Query.Stage, :skip, 2},
    {Hologram.Query.Stage, :sort, 2},
    {Hologram.Query.Stage, :sort, 3},
    {Hologram.Query.Stage, :take, 2},
    {Hologram.Query.Stage, :trust, 1},
    {Hologram.Router.Helpers, :asset_path, 1},
    {IO, :inspect, 1},
    {IO, :inspect, 2},
    {IO, :inspect, 3},
    {IO, :warn, 1},
    {IO, :warn, 2},
    {IO, :warn_once, 3},
    {Inspect.Algebra, :color_doc, 3},
    {Inspect.Algebra, :format, 2},
    {Inspect.Algebra, :to_doc, 2},
    {Inspect.Algebra, :to_doc_with_opts, 2},
    {Inspect.Any, :inspect, 2},
    {Inspect.Atom, :inspect, 2},
    {Inspect.BitString, :inspect, 2},
    {Inspect.Float, :inspect, 2},
    {Inspect.Function, :inspect, 2},
    {Inspect.Hologram.Query, :inspect, 2},
    {Inspect.Integer, :inspect, 2},
    {Inspect.List, :inspect, 2},
    {Inspect.Map, :inspect, 2},
    {Inspect.PID, :inspect, 2},
    {Inspect.Port, :inspect, 2},
    {Inspect.Reference, :inspect, 2},
    {Inspect.Regex, :inspect, 2},
    {Inspect.Tuple, :inspect, 2},
    {Kernel, :inspect, 1},
    {Kernel, :inspect, 2},
    {Macro, :inspect_atom, 3},
    {Module.ParallelChecker, :verify, 1},
    {Protocol.UndefinedError, :message, 1},
    {String, :contains?, 2},
    {String, :replace, 3},
    {String, :trim, 1},
    {String.Tokenizer, :tokenize, 1},
    # Elixir has it since 1.20.4.
    {String.Unicode, :case_context, 1},
    {String.Unicode, :downcase, 3},
    {String.Unicode, :upcase, 3},
    {Task, :await, 1}
  ]

  # The manually ported Elixir functions that only error reporting needs, which the error bundle defines
  # instead of the runtime (see Compiler.build_error_bundle_js/4).
  @error_manually_ported_elixir_mfas [
    {ErlangError, :normalize, 2},
    {FunctionClauseError, :blame, 2},
    {FunctionClauseError, :message, 1},
    {Protocol.UndefinedError, :message, 1}
  ]

  # The manually ported Elixir functions that are private in their module, so the client leaves them out
  # of the module's exports.
  @private_manually_ported_elixir_mfas [{String.Unicode, :case_context, 1}]

  # What the port of an Elixir function calls that is too large for the runtime of every app. The
  # vertices of ported functions are taken out of the graph the bundles are built from (see
  # remove_ported_vertices/1), so each caller of the port gets the edge in its place. What a port
  # calls only for some args is in @ported_option_edges instead.
  @manually_ported_elixir_mfa_edges [
    {{IO, :inspect, 3}, {:io, :put_chars, 2}},
    {{IO, :warn, 2}, {String, :to_charlist, 1}},
    {{String, :contains?, 2}, {:binary, :match, 2}}
  ]

  # The manually ported Elixir functions that the port of another one calls by name, so the runtime must
  # define them too. They aren't runtime entries, and the call gives them no args that need what
  # @manually_ported_elixir_mfa_edges has for them.
  @manually_ported_elixir_mfas_called_by_name %{{IO, :warn_once, 3} => [{IO, :warn, 2}]}

  # The modules whose functions only build error messages. With the message/1 and the blame/2 of every
  # exception module, their functions are the ones the runtime's eager walk stops at (see
  # error_function?/2).
  @error_modules [Exception, :erl_erts_errors, :erl_kernel_errors, :erl_stdlib_errors]

  # The exceptions that the port of ErlangError.normalize/2 builds. Elixir 1.20 has no BadStructError.
  @erlang_error_exceptions Enum.filter(
                             [
                               ArgumentError,
                               ArithmeticError,
                               BadArityError,
                               BadBooleanError,
                               BadFunctionError,
                               BadMapError,
                               BadStructError,
                               CaseClauseError,
                               CondClauseError,
                               ErlangError,
                               FunctionClauseError,
                               KeyError,
                               MatchError,
                               SystemLimitError,
                               TryClauseError,
                               UndefinedFunctionError,
                               WithClauseError
                             ],
                             &Code.ensure_loaded?/1
                           )

  @mfas_used_by_all_pages_and_components [
    # Used by __params__/0 and __props__/0 functions injected into page and component modules respectively.
    {Enum, :reverse, 1},
    {Hologram.Component, :__struct__, 0},
    {Hologram.Component.Action, :__struct__, 0},
    {Hologram.Component.Command, :__struct__, 0},
    {Hologram.Router.Helpers, :page_path, 1},
    {Hologram.Router.Helpers, :page_path, 2}
  ]

  @mfas_used_by_client_runtime [
    action_runner_class: [
      {:maps, :get, 2},
      {:maps, :put, 3}
    ],
    action_scheduler_class: [
      {:maps, :get, 2},
      {:maps, :put, 3}
    ],
    asset_path_registry_class: [
      {:maps, :put, 3}
    ],
    client_class: [
      {:maps, :get, 2}
    ],
    component_registry_class: [
      {:maps, :get, 2},
      {:maps, :is_key, 2}
    ],
    dispatch_class: [
      {:erlang, :_binary_atom_text, 2},
      {:maps, :from_list, 1},
      {:maps, :get, 2},
      {:maps, :put, 3}
    ],
    erlang_term_printer_class: [
      {:erlang, :float_to_binary, 2}
    ],
    inspector_class: [
      # A page can hold a value of these types without its code naming them, so their Inspect
      # implementations, which come with the types, are in the runtime.
      {Hologram.Component.NotComputed, :__struct__, 0},
      {IO, :warn, 1},
      {Inspect, :impl_for, 1},
      {Inspect, :inspect, 2},
      # Wrappers of container_doc_with_opts/6, which the runtime holds. A chunk or page that calls one
      # the runtime lacks would hold a second copy of everything it calls in Inspect.Algebra.
      {Inspect.Algebra, :container_doc, 5},
      {Inspect.Algebra, :container_doc, 6},
      {Inspect.Algebra, :container_doc_with_opts, 5},
      {Inspect.Error, :exception, 1},
      {Inspect.Map, :inspect_as_struct, 4},
      {MapSet, :__struct__, 0},
      {Range, :__struct__, 0},
      {Regex, :__struct__, 0},
      # The inspector builds this by name for a JS error of an Inspect implementation, so no
      # client-reachable code has to name it.
      {RuntimeError, :message, 1},
      {:erlang, :error, 1},
      {:erlang, :float_to_binary, 2},
      {:lists, :sort, 1},
      {:persistent_term, :get, 2}
    ],
    interpreter_class: [
      {Enum, :to_list, 1},
      # Renders the stacktrace of an uncaught error, for :logger too.
      {Exception, :format_stacktrace, 1},
      {Macro, :inspect_atom, 3},
      # Interpreter.applySync, the apply/3 of compiled code outside waiting code.
      {:erlang, :apply, 3},
      {:erlang, :error, 1},
      {:erlang, :hd, 1},
      {:erlang, :tl, 1},
      {:lists, :keyfind, 3},
      {:maps, :get, 2}
    ],
    manually_ported_code_module: [
      {:code, :ensure_loaded, 1}
    ],
    manually_ported_db_module: [
      {:erlang, :error, 1}
    ],
    # The entity port matches a declared format against a value by running the pattern the model
    # compiled. It reaches the engine through a module proxy, so no :re atom appears in
    # client-reachable code for the compiler to follow - the runtime holds re.run/3 today only
    # because something else in the build happens to reach it.
    manually_ported_entity_module: [
      {:re, :run, 3}
    ],
    manually_ported_io_module: [
      {String.Chars, :to_string, 1},
      {:unicode, :characters_to_binary, 2}
    ],
    manually_ported_macro_module: [
      {:erlang, :iolist_to_binary, 1},
      {:lists, :keyfind, 3}
    ],
    manually_ported_string_unicode_module: [
      {:erlang, :iolist_to_binary, 1}
    ],
    # A declared format is baked in its parsed form, and the model builds a pattern from it on the
    # format's first check, under a new reference - made through a module proxy like the port's own
    # call.
    model_class: [
      {:erlang, :make_ref, 0}
    ],
    page_prefetch_class: [
      {:maps, :get, 2}
    ],
    renderer_class: [
      {String.Chars, :to_string, 1},
      {:erlang, :binary_to_atom, 2},
      {:erlang, :float_to_binary, 2},
      {:lists, :flatten, 1},
      {:lists, :keyfind, 3},
      {:lists, :keymember, 3},
      {:lists, :member, 2},
      {:maps, :from_list, 1},
      {:maps, :get, 2},
      {:maps, :is_key, 2},
      {:maps, :merge, 2},
      {:maps, :put, 3}
    ],
    sse_class: [
      {:maps, :get, 2}
    ],
    standard_devices_class: [
      # Interpreter.applySync, for the requests that name a function to call.
      {:erlang, :apply, 3},
      {:unicode, :characters_to_binary, 2}
    ],
    type_class: [
      {:maps, :is_key, 2}
    ],
    ui_events_class: [
      {:maps, :get, 2}
    ],
    worker_pool_class: [
      {:erlang, :time_offset, 0}
    ]
  ]

  # What the client's JavaScript calls only to report an error. The functions only these reach are the
  # runtime's error functions (see runtime_analysis/1).
  @mfas_used_by_error_bundle [
    interpreter_class: [
      # Interpreter.raiseMisuseError raises this by name, for the reason given at
      # manually_ported_auth_module.
      {Hologram.MisuseError, :message, 1},
      {Exception, :blame, 3},
      {Exception, :message, 1},
      {Exception, :normalize, 3}
    ],
    # JsError.wrap builds this by name, for the reason given at manually_ported_auth_module.
    js_error_class: [
      {Hologram.JSError, :message, 1}
    ],
    # The auth port raises this by name, the way the renderer raises Hologram.PropError (see
    # renderer_class), so no module atom appears in client-reachable code for the compiler to
    # follow. Without this, deriving the message of an error the app's own code never names fails
    # with UndefinedFunctionError.
    manually_ported_auth_module: [
      {Hologram.AccessDeniedError, :message, 1}
    ],
    # The errors are raised by name by the DB and Job ports, for the reason given at
    # manually_ported_auth_module.
    manually_ported_db_module: [
      {Hologram.WriteBatchTooLargeError, :message, 1},
      {Hologram.WriteError, :message, 1}
    ],
    # The port builds the exceptions by name, for the reason given at manually_ported_auth_module.
    # Client code that rescues one can build another of its type, and can hold a protocol
    # implementation for it, so the functions that make its struct are listed too. The formatters
    # are read from the error_info that the raise sites of ports put on the raising stacktrace
    # frame, so they're visible only as data.
    manually_ported_erlang_error_module:
      [
        {IO, :chardata_to_string, 1},
        {Kernel, :inspect, 1},
        {String.Chars, :to_string, 1},
        {:erl_erts_errors, :format_bs_fail, 2},
        {:erl_erts_errors, :format_error, 2},
        {:erl_kernel_errors, :format_error, 2},
        {:erl_stdlib_errors, :format_error, 2},
        {:erlang, :error, 1},
        {:erlang, :length, 1},
        {:lists, :keyfind, 3}
      ] ++
        for(
          module <- @erlang_error_exceptions,
          {function, arity} <- [__struct__: 0, __struct__: 1, exception: 1, message: 1],
          do: {module, function, arity}
        ),
    manually_ported_function_clause_error_module: [
      {Exception, :format_mfa, 3}
    ],
    manually_ported_protocol_undefined_error_module: [
      {Kernel, :inspect, 2}
    ],
    # Raised by name, for the reason given at manually_ported_auth_module.
    manually_ported_router_helpers_module: [
      {Hologram.AssetNotFoundError, :message, 1}
    ],
    renderer_class: [
      # The renderer raises these by name - Interpreter.raiseError takes the alias as a string, so no
      # module atom appears in client-reachable code for the compiler to follow. Without this the
      # struct reaches the client but its module doesn't, and deriving the message fails with
      # UndefinedFunctionError instead of naming the prop or state entry that broke its contract.
      {Hologram.PropError, :message, 1},
      {Hologram.StateError, :message, 1}
    ]
  ]

  # The module flags under which build_beam_module/4 gives a module's own vertex edges (to its
  # template, its struct functions and the like); a module's body holds nothing else that adds edges
  # from its vertex. A module named only as a value, whose vertex the walk of build_reach/2 reaches,
  # is built when it has one of them, or OTP callbacks (see otp_vertex/1): otherwise building it
  # would add no edge to that vertex.
  @module_vertex_edge_flags [
    :component?,
    :ecto_schema?,
    :exception?,
    :page?,
    :struct?,
    :time_zone_database?
  ]

  # The functions of :re that compile a pattern given as a string. :re.import/1 makes a pattern too,
  # but from one that is parsed already.
  @pattern_compiling_mfas [
    {:re, :compile, 1},
    {:re, :compile, 2},
    {:re, :replace, 3},
    {:re, :replace, 4},
    {:re, :run, 2},
    {:re, :run, 3},
    {:re, :split, 2},
    {:re, :split, 3}
  ]

  # The functions that call :re only with a pattern that exists: the regex they're given was made by
  # another function. Which of them call :re depends on the Elixir version:
  # Regex.safe_run/3 does before 1.20.5, and Regex.do_run/3 does since then. In the BEAM file
  # Regex.maybe_import_pattern/1 is inlined into its callers, so Regex.names/1 calls :re.import/1 too.
  @pattern_running_mfas [
    {Regex, :do_run, 3},
    {Regex, :maybe_import_pattern, 1},
    {Regex, :names, 1},
    {Regex, :safe_run, 3}
  ]

  # The edges only a build with pausable execution on needs. The error formatter of :io, which is in
  # every app's error bundle, explains a POSIX error with :erl_posix_msg. Only a device process the
  # app wrote answers with such an error, and :io.execute_request/3 is what waits for its answer. In
  # other builds only the pages whose code reaches :erl_posix_msg have it, like the ones that can
  # raise a file error, through :file.format_error/1.
  # TODO: in #2305, move these edges to @erlang_mfa_edges once pausable execution is always on.
  @pausable_execution_edges [
    {{:io, :execute_request, 3}, {:erl_posix_msg, :message, 1}}
  ]

  # The functions that run only on the server: the SQL surface, which reads the database through
  # the driver and hands back names for SQL text. A page whose client code reaches one would have
  # its server call tree transpiled into the bundle, down to the driver, so the build refuses it (see
  # Hologram.Compiler.validate_server_only_mfas!/1). A protocol implementation can call one, since the
  # build can't tell an implementation the browser runs from one only the server runs, and the walks
  # that ship implementations stop at these functions. A call to one raises in the browser (see
  # Hologram.Compiler.Bytecode.Instructions.Calls). The defaulted arities are functions of their own,
  # each a vertex a page can reach. The build doesn't refuse a page that reaches one of the functions of
  # Hologram.Compiler.ServerOnlyFunctions: every walk of client code stops at those, a page's own included.
  @server_only_mfas [
    {Hologram.DB, :join_table_name, 2},
    {Hologram.DB, :schema_name, 0},
    {Hologram.DB, :sql, 1},
    {Hologram.DB, :sql, 2},
    {Hologram.DB, :sql, 3},
    {Hologram.DB, :sql!, 1},
    {Hologram.DB, :sql!, 2},
    {Hologram.DB, :sql!, 3},
    {Hologram.DB, :table_name, 1}
  ]

  @doc """
  Adds to the given MFAs of the chunked types (see `list_chunk_mfas_with_off_rules/5`) the reflection
  functions of every Ecto schema (`__changeset__/0` and `__schema__/1,2`) that some client code of the
  app can call on a module it does not name. A schema can reach a page the page's own code knows nothing
  of, in a broadcast. The client loads the schema's chunk before the broadcast's action runs, so the
  functions ship there.

  The calls that count are the ones reached from:

    * the runtime's MFAs,
    * the client code of all the given pages, with the components it reaches and the ones server
      callbacks name,
    * the protocol implementations that code can dispatch to, for the given struct types and the ones the
      pages' client and server code names,
    * the `message/1` of the exceptions among those types, when some page's client code calls
      `Exception.message/1`. A call the runtime or a struct's protocol implementation makes does not
      ask for them.

  A call counts whatever module it is made on, so a chunk can hold a function the client never calls,
  but never lacks one a page's gate opens (see `Hologram.Compiler.DynamicCallGate`). A call only the
  implementation or the `message/1` of any other type makes does not count.

  The given types are the ones a page can hold though its own code doesn't name them, the exceptions with
  no protocol implementation included. The compile task gives:

    * the ones named by the runtime's code, the server callbacks of its components, the code that calls a
      broadcast function, or code any of these reaches (see `page_impl_seeds/3`),
    * the ones a synced row can hold,
    * every exception and every struct type with an implementation that the app itself defines, since
      its code can pass one to a function that broadcasts whatever it is given.

  So an exception or a struct type of a dependency is missed when only the caller of such a function
  names it, and that caller is not a page's client code or server callback.

  The functions are added without walking on from them, and without the runtime's shared MFAs (see
  `runtime_analysis/1`).

  Reads the graph the chunks were listed on, which still has the runtime's MFAs, with the gated calls of
  the given rules, the ones that are off for the chunks, as plain ones.
  """
  @spec add_chunk_reflection_mfas(
          %{module => [mfa]},
          t,
          [module],
          MapSet.t(module),
          runtime_lists,
          MapSet.t(FixedOptions.rule())
        ) :: %{module => [mfa]}
  def add_chunk_reflection_mfas(
        mfas_by_type,
        %{module_info_plt: module_info_plt} = call_graph,
        pages,
        types,
        runtime_lists,
        off_rules
      ) do
    case PLT.keys(module_info_plt, %{ecto_schema?: true, struct?: true}) do
      # Saves the walk in an app without Ecto.
      [] ->
        mfas_by_type

      schemas ->
        functions =
          list_client_reflection_functions(call_graph, pages, types, runtime_lists, off_rules)

        added_mfas = for schema <- schemas, {name, arity} <- functions, do: {schema, name, arity}

        added_mfas
        |> reject_hex_mfas()
        |> Kernel.--(runtime_lists.shared_mfas)
        |> Enum.group_by(&vertex_module/1)
        |> Map.merge(mfas_by_type, fn _type, added, listed ->
          added
          |> Enum.concat(listed)
          |> Enum.uniq()
          |> Enum.sort()
        end)
    end
  end

  @doc """
  Adds an edge between two vertices in the call graph.
  Automatically adds vertices if they don't exist, and the edge to the undefined function handler of
  the second vertex's module when it needs one (see `build_beam_module/4`).
  """
  @spec add_edge(t, vertex, vertex) :: t
  def add_edge(%{pid: pid} = call_graph, from_vertex, to_vertex) do
    Agent.update(pid, &put_edges(&1, [{from_vertex, to_vertex}]), :infinity)
    call_graph
  end

  @doc """
  Adds multiple edges to the call graph.
  Automatically adds vertices if they don't exist, and the edges to undefined function handlers as
  `add_edge/3` does.
  """
  @spec add_edges(t, [edge]) :: t
  def add_edges(%{pid: pid} = call_graph, edges) do
    Agent.update(pid, &put_edges(&1, edges), :infinity)
    call_graph
  end

  @doc """
  Adds call graph edges that can't be discovered from static IR analysis:
  Erlang functions depending on other Erlang functions, dynamic dispatch
  where the callee module is read from data (e.g. a struct's calendar field)
  or passed as an argument (e.g. the time zone database), edges needed by
  client-runtime mechanisms (e.g. error message derivation),
  edges from the functions of IO.ANSI and the private port that return escape codes to the port that
  shows them in the browser's console, edges from the functions of :io that take
  a format to the port that explains their errors, an edge from each ported
  Erlang function that calls callbacks to the callback call vertex (see
  `callback_call_vertex/0`), an edge from each rule's by-name vertex to its
  option vertex (see `option_by_name_vertex/1`), and an edge from the option vertex
  of a rule for a manually ported Elixir function to what the port calls only for
  the args the rule looks for. With pausable execution on, also
  the edges only such a build needs, like the dynamic calls of OTP's servers and
  Elixir's supervisors, which can't run without it.

  An edge to a function `Hologram.Compiler.FixedOptions` guards gives its caller no
  edge to an option vertex. The only such edges are those from the functions of :io
  that take a format, whose own callers are checked for it, the one from the
  config check of the application controller, which calls :io_lib.write/2 with no
  chars_limit, and the one from the logger's formatting, which has an edge to the
  option vertex of its own, since the format it gets is only known at runtime.

  Also adds the runtime's entry functions (see `list_runtime_entry_mfas/0`) as vertices. The client's
  hand-written code calls them, which no edge shows, and a walk skips an entry the graph has no vertex
  for, so one that nothing else calls would be missing from the runtime.
  """
  @spec add_non_discoverable_edges(t) :: t
  def add_non_discoverable_edges(%{pid: pid} = call_graph) do
    client_runtime_edges =
      Enum.flat_map(@edges_used_by_client_runtime, fn {_mechanism, edges} -> edges end)

    callback_call_edges = Enum.map(@pausable_ported_erlang_mfas, &{&1, @callback_call_vertex})
    otp_server_edges = if call_graph.pausable_execution?, do: @otp_server_edges, else: []

    pausable_execution_edges =
      if call_graph.pausable_execution?, do: @pausable_execution_edges, else: []

    # The logger's formatting gets its format at runtime, so it can need the pretty printer.
    logger_edge = {{:logger, :_format_message, 2}, option_vertex(:pretty_print)}

    by_name_edges =
      Enum.map(FixedOptions.rules(), &{option_by_name_vertex(&1), option_vertex(&1)})

    ported_edges = for {rule, mfa} <- @ported_option_edges, do: {option_vertex(rule), mfa}

    option_edges = [logger_edge | by_name_edges ++ ported_edges]

    update_graph(pid, fn graph ->
      graph
      |> Digraph.add_vertices(list_runtime_entry_mfas())
      |> Digraph.add_edges(@ansi_edges)
      |> Digraph.add_edges(client_runtime_edges)
      |> Digraph.add_edges(@dynamic_dispatch_edges)
      |> Digraph.add_edges(@erlang_mfa_edges)
      |> Digraph.add_edges(@io_format_edges)
      |> Digraph.add_edges(callback_call_edges)
      |> Digraph.add_edges(option_edges)
      |> Digraph.add_edges(otp_server_edges)
      |> Digraph.add_edges(pausable_execution_edges)
    end)

    call_graph
  end

  @doc """
  Adds the vertex to the call graph.
  """
  @spec add_vertex(t, vertex) :: t
  def add_vertex(%{pid: pid} = call_graph, vertex) do
    update_graph(pid, &Digraph.add_vertex(&1, vertex))
    call_graph
  end

  @doc """
  Returns the definition IR to build the given module from its BEAM file with (see
  `build_beam_module/4`), which its clause heads are rendered from too: the module's full IR when the IR
  PLT holds it, otherwise its library IR (see `Hologram.Compiler.LibraryIR`), otherwise nil, as for an
  Erlang module.

  The IR PLT holds full IR under the module, and library IR under `{:library_ir, module}`, as
  `{client_stacktraces?, module_def}` with the client stacktraces setting it was built with. Library IR
  built with another setting is left out.
  """
  @spec beam_module_def(PLT.t(), module) :: IR.ModuleDefinition.t() | nil
  def beam_module_def(ir_plt, module) do
    with :error <- PLT.get(ir_plt, module),
         {:ok, {client_stacktraces?, module_def}} <- PLT.get(ir_plt, {:library_ir, module}),
         true <- client_stacktraces? == Hologram.client_stacktraces?() do
      module_def
    else
      {:ok, module_def} -> module_def
      _no_ir -> nil
    end
  end

  @doc """
  Returns the analysis of code reachable from the callers of the functions that
  broadcast actions: Hologram.Component.put_broadcast/3,4,
  put_broadcast_except/4,5 and Hologram.Realtime.broadcast_action/2,3,
  broadcast_action_except/3,4. Returns the component modules referenced in that
  code. A broadcast can deliver its payload to any connected client, so referenced
  components must be available in the runtime bundle.
  Protocol function vertices are opaque during the traversal, so consolidated
  dispatch edges don't make code referenced only in an implementation count as reachable.
  So are OTP vertices (see `otp_vertex/1`), since the callbacks of a server the code names
  don't broadcast what the code does.
  """
  @spec broadcast_caller_analysis(Digraph.t(), PLT.t() | nil) :: broadcast_caller_analysis
  def broadcast_caller_analysis(graph, module_info_plt) do
    %{
      referenced_components:
        graph
        |> broadcast_vertices(module_info_plt)
        |> extract_component_module_vertices(module_info_plt)
    }
  end

  @doc """
  Returns the types consolidated protocols can dispatch on besides structs.
  """
  @spec built_in_protocol_types :: [module]
  def built_in_protocol_types, do: @built_in_protocol_types

  @doc """
  Builds a module into the call graph from its BEAM file: adds the edges of every compiled function,
  according to the module's info (see `Hologram.Compiler.CompiledErlang.info/3`). A skipped
  function gets none of them: it runs as a hand port, whose edges are in `erlang_mfa_edges/0`, or
  raises. A manually ported Elixir function is listed as compiled too, so it gets them.

  A function that uses the native records of an Erlang module has an edge to that module's records
  vertex (see `records_vertex/1`), and so has every function of a module that defines some.

  A function that starts a server with a module it names, makes a running one switch to it or hands
  `:sys` a system message with it has an edge to that module's server vertex (see `server_vertex/1`),
  or its OTP vertex (see `otp_vertex/1`) when it's an Erlang module. With pausable execution on, that
  vertex of the built module gets the edges to the module's OTP callbacks.

  A function that names an Elixir module by its alias atom has an edge to that module's vertex,
  except a protocol metadata function (see `protocol_metadata_mfa?/2`) and a function listing the
  module's own facts (`__info__/1`, `module_info/0,1`, `behaviour_info/1`).

  An Elixir module is also recorded as built (see `modules/1`), with the edges of its module vertex,
  and every compiled function of it has a vertex, even one that calls nothing. A protocol's functions
  get no edge to the callback call vertex: they dispatch with a remote call on the implementation
  module, but their edges to the implementations already lead to the ones that call callbacks. When
  its BEAM file is gone (the info's digest is `{:missing, functions}`), the module is neither recorded
  nor given module vertex edges.

  A function that can need the code only some option values need has an edge to the option vertex of
  the rule, or to its by-name vertex (see `option_vertex/1` and `option_by_name_vertex/1`). It
  can get such an edge without needing the code, since the module a call of a function in
  `Hologram.Compiler.MFARunners` names is just an atom in the instructions. An extra edge only costs
  size.

  With the module's definition IR, an Elixir module gets the dynamic and the indirect calls of each
  of its IR functions too (see `t:dynamic_call/0` and `t:indirect_call/0`), named by the IR
  function, and with pausable execution on, the children and the start functions each can give a
  supervisor (see `Hologram.Compiler.OtpChildren`) and the indirect calls those starts make (see
  `Hologram.Compiler.DynamicCallSites.list_indirect_child_starts/1`). They go on the function of the
  same name and arity, when the BEAM file has it, and on each function erlc inlined it into. A
  protocol gets no indirect calls. Only the compiled ones among them get the
  children, and an edge to each function that a written-out call of a function in
  `Hologram.Compiler.MFARunners` names in the IR function and to each one those run in turn (see
  `Hologram.Compiler.DynamicCallSites.list_named_targets/1`), since the info can miss one. An Erlang
  module has only the ones in its info.

  When the module exports `$handle_undefined_function/2`, each vertex of a function it doesn't export
  gets an edge to that handler, which the BEAM runs when such a function is called by the module's name.
  A private function that only its own module calls gets it too, though a local call never runs the
  handler: this way the edges don't depend on which other code is in the graph. The callers can be
  built before or after the module, so an edge added later gives its target the edge to the handler too.

  With client stacktraces on, each compiled function also gets an edge to every function the guards and
  the segment sizes in the params of its IR clauses call. The clause heads are rendered next to the
  compiled code, for the attempted clauses of an error report, and they call ports where the compiled
  code tests types in place or has no call at all, since erlc folded it away.
  The setting is in the info's digest, so a change of it builds the module again.
  """
  # WARNING: a change in what this adds to the graph needs a bump of @dump_version (see the warning
  # there), or a kept graph dump keeps what the previous code added. So does a change of which functions'
  # bodies Hologram.Compiler.LibraryIR keeps, when it changes the edges.
  @spec build_beam_module(t, module, CompiledErlang.info(), IR.ModuleDefinition.t() | nil) :: t
  def build_beam_module(call_graph, module, info, module_def) do
    if Reflection.alias?(module) do
      build_elixir_beam_module(call_graph, module, info, module_def)
    else
      call_edges = beam_call_edges(call_graph, module, info, false)

      callback_edges =
        if call_graph.pausable_execution?,
          do: otp_callback_edges(otp_vertex(module), info.otp_callbacks),
          else: []

      # Taken out first: the function is copied to the agent with what it holds.
      handler_exports = CompiledErlang.undefined_handler_exports(info)

      # One message with everything, since each change waits for the agent.
      Agent.update(
        call_graph.pid,
        &put_module_edges(&1, module, call_edges ++ callback_edges, handler_exports),
        :infinity
      )

      call_graph
    end
  end

  @doc """
  Grows the graph until it holds the code of every chunk: what the struct functions of the struct
  types, the `message/1` of the exception types and their implementations of the client protocols
  (see list_client_protocols/5) reach, and what the `exception/1` and `blame/2` of the exception types
  do. Returns those entry vertices by type (see list_chunk_entries/2) and by callback (see
  list_chunk_callback_entries/1), the client protocols, the modules it asked to build, in the order
  asked, and what the walk reached.

  A graph build_reach/2 grew from nothing holds what the pages and the runtime reach, so a struct
  type no page names, its implementations, and what only they call, are not in it until this walk
  builds them. The walk starts from every entry vertex with every such type reachable, follows
  edges with the rules of reachable_mfas/5, adds the module vertex, server callbacks and middlewares
  of every component it reaches, and runs in rounds like build_reach/2: `build_modules` is called
  with the modules a round needs built, and the next round walks the graph again. When a round asks
  for no module, the graph holds everything a chunk can hold.

  A protocol whose functions only chunk code calls, the code of a component only chunks reach
  included, is no client protocol and has no entries of its own: the walk follows its functions to
  every implementation (the `:opaque_protocols` option of reachable_mfas/5), so those are built too,
  as part of what the calling chunk reaches.

  The server callbacks of the components a chunk reaches are walked apart from the client code, as in
  build_reach/2. As there, no walk goes through the Elixir body of a manually ported function, and the
  walk of the client code stops at a function that runs only on the server: it asks to build nothing
  only such code calls, nor the module of one of the graph's own server-only functions.

  Erlang modules are asked for as in build_reach/2.

  A rule's gated calls (see `gated_call_vertex/3`) can count as plain ones in the pages when a chunk
  calls a guarded function by its name, and in the chunks when a page or the runtime does (see
  list_chunk_mfas_with_off_rules/5). So the walk also builds what the gated calls build_reach/2 didn't
  follow lead to, once a chunk reaches their rule, and follows every gated call of the rules it
  reached by name.

  What the walk reached is returned under `:reach`, for prune/2, and not kept: build_reach/2's reach
  is left as it is.
  """
  @spec build_chunk_reach(t, [module], [module], ([module] -> any)) :: chunk_reach
  def build_chunk_reach(
        %{
          pid: pid,
          module_info_plt: module_info_plt,
          server_only_functions: server_only_functions
        } = call_graph,
        pages,
        components,
        build_modules
      ) do
    # Taken once, from the components build_reach/2 reached: every module their client code reaches is
    # built already, except behind a gated call of a rule nothing reached, and those lead to Erlang
    # code that calls no protocol, so no module a round builds can add a call to it. A component only
    # the chunks reach gets its calls when a round builds it, so with it the first compile and a later
    # one would list different protocols.
    #
    # Read from the graph without the manually ported functions, which is the graph the runtime and
    # the pages are listed on (see remove_manually_ported_mfas/1). Such a function runs as
    # hand-written JavaScript on the client, so what its Elixir body calls is not what the client
    # can call, and what the JavaScript calls is among the runtime's entries (see
    # @mfas_used_by_client_runtime and @mfas_used_by_error_bundle) or
    # @manually_ported_elixir_mfa_edges. A port that dispatches a protocol names the protocol's
    # function there, which makes the protocol a client protocol. Kernel.inspect/2 is one: its port
    # prints structs through Inspect.inspect/2.
    client_protocols =
      Agent.get(
        pid,
        fn %{graph: graph, reach: reach} ->
          reached_components = Enum.filter(components, &MapSet.member?(reach.templatables, &1))

          graph
          |> remove_ported_vertices()
          |> list_client_protocols(pages, reached_components, module_info_plt,
            server_only_functions: server_only_functions
          )
        end,
        :infinity
      )

    entries_by_callback = list_chunk_callback_entries(module_info_plt)
    entries_by_type = list_chunk_entries(client_protocols, module_info_plt)

    {built_modules, reach} =
      build_chunk_reach_rounds(
        call_graph,
        Map.merge(entries_by_type, entries_by_callback),
        client_protocols,
        build_modules,
        []
      )

    %{
      built_modules: built_modules,
      client_protocols: client_protocols,
      entries_by_callback: entries_by_callback,
      entries_by_type: entries_by_type,
      reach: reach
    }
  end

  @doc """
  Grows the graph until it holds every module the pages, the runtime and the broadcast callers
  reach, and returns the modules it asked to build, in the order asked.

  Client code and server code are walked apart, as the listings do. The client code is the pages',
  the components' and the runtime's. Its walk follows edges with the rules of reachable_mfas/4
  (protocol functions opaque, an implementation entered once its type is reached), over one type set
  for the whole app, and adds what the listings add: the dispatch helpers of the reached protocol
  functions, and the module vertex, server callbacks and middlewares of every component either walk
  reaches. The server code is the pages' and the components' server callbacks and middlewares, and the
  functions that broadcast. Its walk stops at protocol functions and at OTP vertices (see otp_vertex/1), so no implementation and no
  callback of a server is built for being reached there alone. The struct types it names count in the
  client code's type set, since the client can be sent such a struct.

  No listing holds the middlewares of the pages and components, which run only on the server. They
  are walked so that an edit of a module only they call reaches the pages (see
  list_modules_reaching/2).

  Both walks follow the graph without the manually ported Elixir functions (see
  remove_manually_ported_mfas/1), which the listings are made on, so a module only the Elixir body of
  a port calls is not built. The graph itself keeps the ports, since list_async_mfas/1 and list_callers/2
  need them. The walk of the client code also stops at the functions that run only on the server (see
  server_only_mfas/1), since a call to one raises in the browser, so what such a function calls is built
  only when other code reaches it. Client code that reaches one of the graph's own server-only functions
  doesn't get its module built either. The module of one of server_only_mfas/0 is built as that of any
  reached function.

  It runs in rounds: a round walks the graph as it is, and the reached functions and module
  vertices of modules the graph holds no definition of, which the module info PLT knows, are what
  `build_modules` is called with. Those are walked again in the next round, with their calls in
  place. When a round asks for no module, the graph holds everything every listing of the compile
  can reach.

  With an Erlang info PLT on the call graph, a round also asks for the Erlang module of every reached
  function the PLT has no entry for, hand-ported functions and modules with no BEAM file included. So
  is the Elixir module of a reached function that the module info PLT has no entry for, so that its
  entry says whether the module is missing.
  `build_modules` must put the entry in the PLT, or the next round asks again.

  Every call walks from an empty reach, whatever the graph already holds: the entries are the
  runtime's, those of every page and the functions of every broadcast caller that broadcast. The
  pages and the broadcast callers are the ones the module info PLT flags, so the call graph must
  have such a PLT. The graph must hold the broadcast callers already, since the edges of one tell
  which of its functions broadcast. So the reach never holds code that nothing calls any more,
  though the graph can until prune/2 drops it. What the walk reached is kept in the agent, and dumped
  with the graph, for narrow_diff/3, build_chunk_reach/4 and prune/2 to read.
  """
  @spec build_reach(t, ([module] -> any)) :: [module]
  def build_reach(%{pid: pid, module_info_plt: module_info_plt} = call_graph, build_modules) do
    entries =
      Agent.get_and_update(
        pid,
        fn state ->
          {reach_entries(state.graph, module_info_plt), %{state | reach: empty_reach()}}
        end,
        :infinity
      )

    build_reach_rounds(call_graph, entries, build_modules, [])
  end

  @doc """
  Returns a clone of the given call graph, with its modules and their undefined function handlers. The
  clone starts with nothing reached (see build_reach/2): it is a graph to list from, not one to grow.

  Benchmark: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/compiler/call_graph/clone_1/README.md
  """
  @spec clone(t, T.opts()) :: t
  def clone(%{pid: pid} = call_graph, opts \\ []) do
    state = Agent.get(pid, &Map.delete(&1, :reach), :infinity)

    opts
    |> Keyword.put(:graph, state.graph)
    |> Keyword.put(:modules, state.modules)
    |> Keyword.put(:undefined_handlers, state.undefined_handlers)
    |> Keyword.put(:module_info_plt, call_graph.module_info_plt)
    |> Keyword.put(:erlang_info_plt, call_graph.erlang_info_plt)
    |> Keyword.put(:erlang_js_dir, call_graph.erlang_js_dir)
    |> Keyword.put(:server_only_functions, call_graph.server_only_functions)
    |> start()
    |> Map.put(:pausable_execution?, call_graph.pausable_execution?)
  end

  @doc """
  Serializes the call graph, its modules, what the walk of build_reach/2 reached, the entries of
  its Erlang info PLT and the pausable execution setting included, and writes it to a file, tagged
  with the dump version that load/2 checks. The entries are in the same file because the walk asks
  only for the Erlang modules that have none: a graph loaded without them, or they without it, would
  miss edges.

  Benchmarks: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/compiler/call_graph/dump_2/README.md
  """
  @spec dump(t, String.t()) :: t
  def dump(%{pid: pid, erlang_info_plt: erlang_info_plt} = call_graph, path) do
    erlang_infos = if erlang_info_plt, do: PLT.get_all(erlang_info_plt), else: %{}

    state =
      pid
      |> Agent.get(& &1, :infinity)
      |> Map.put(:erlang_infos, erlang_infos)
      |> Map.put(:pausable_execution?, call_graph.pausable_execution?)

    data = SerializationUtils.serialize({@dump_version, state})

    path
    |> Path.dirname()
    |> File.mkdir_p!()

    FileUtils.write_atomically!(path, data)

    call_graph
  end

  @doc """
  Returns the edges for the calls of standard library functions on a module they read from data, like
  a struct's calendar, or are given, which no static analysis can discover. An edge can also start at
  the function that gives the module, like `Path.wildcard/2`.
  """
  @spec dynamic_dispatch_edges :: [{mfa, mfa}]
  def dynamic_dispatch_edges, do: @dynamic_dispatch_edges

  @doc """
  Returns graph edges.
  """
  @spec edges(t) :: [edge]
  def edges(%{pid: pid}) do
    read_graph(pid, &Digraph.edges/1)
  end

  @doc """
  Returns the function that an anonymous function or a comprehension of a BEAM file was written in
  (erlc makes each of them a function of its own), or the given function when it's neither.
  """
  @spec enclosing_function(mfa) :: mfa
  # sobelow_skip ["DOS.StringToAtom"]
  def enclosing_function({module, name, _arity} = function) do
    case Helpers.split_nested_function_name(name) do
      {enclosing_name, enclosing_arity} ->
        # The name comes from the module's own code, so this makes no more atoms than the code has.
        # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
        {module, String.to_atom(enclosing_name), enclosing_arity}

      nil ->
        function
    end
  end

  @doc """
  Returns the calls between manually ported Erlang functions, which no IR
  analysis can discover, since their bodies are JavaScript.
  """
  @spec erlang_mfa_edges :: [{mfa, mfa}]
  def erlang_mfa_edges, do: @erlang_mfa_edges

  @doc """
  Returns the list of manually ported Elixir MFAs that only error reporting needs, which the error
  bundle defines instead of the runtime.
  """
  @spec error_manually_ported_elixir_mfas :: [mfa]
  def error_manually_ported_elixir_mfas, do: @error_manually_ported_elixir_mfas

  @doc """
  Returns the list of the ported MFAs that use the class for the client's files.
  """
  @spec file_system_mfas :: [mfa]
  def file_system_mfas, do: @file_system_mfas

  @doc """
  Returns the vertex between two functions that stands for a call only some option values need (see
  `Hologram.Compiler.FixedOptions`): the caller has an edge to it, and it has one to the called
  function, in place of an edge between the two. The walks of client code go on to the called
  function only when they also reach the rule's option vertex (see `option_vertex/1`). The other walks
  go through it like through a plain edge.
  """
  @spec gated_call_vertex(FixedOptions.rule(), mfa, mfa) :: gated_call
  def gated_call_vertex(rule, from, to), do: {:gated_call, from, option_vertex(rule), to}

  @doc """
  Returns the underlying %Digraph{} struct containing vertices and edges data.
  """
  @spec get_graph(t) :: Digraph.t()
  def get_graph(%{pid: pid}) do
    read_graph(pid, & &1)
  end

  @doc """
  Checks if an edge exists between two given vertices in the call graph.
  """
  @spec has_edge?(t, vertex, vertex) :: boolean
  def has_edge?(%{pid: pid}, from_vertex, to_vertex) do
    read_graph(pid, &Digraph.has_edge?(&1, from_vertex, to_vertex))
  end

  @doc """
  Checks if the given vertex exists in the call graph.
  """
  @spec has_vertex?(t, vertex) :: boolean
  def has_vertex?(%{pid: pid}, vertex) do
    read_graph(pid, &Digraph.has_vertex?(&1, vertex))
  end

  # The IR functions of the module that call each IR function with a local call, by name and arity.
  @doc false
  @spec ir_local_callers([IR.FunctionDefinition.t()]) :: %{{atom, arity} => [{atom, arity}]}
  def ir_local_callers(function_defs) do
    Enum.reduce(function_defs, %{}, fn function_def, acc ->
      caller = {function_def.name, function_def.arity}

      function_def.clause
      |> ir_local_callees(MapSet.new())
      |> Enum.reduce(acc, fn callee, acc ->
        Map.update(acc, callee, [caller], &[caller | &1])
      end)
    end)
  end

  @doc """
  Returns the MFAs that get a waiting copy: the Elixir functions and the Erlang functions compiled
  from a BEAM file (by the call graph's Erlang info PLT, see `CompiledErlang.compiled?/2`) the given
  async MFAs (see `list_async_mfas/1`) reach, so the ones code that waits can call, that can end up
  calling a callback (they reach `callback_call_vertex/0`), except the async MFAs themselves, which
  wait already, the manually ported Elixir functions (see `manually_ported_elixir_mfas/0`) and the
  server-only functions (see `server_only_mfas/1`). A function that calls no callback, directly or
  through what it calls, never gets a promise to wait for, so its plain version serves waiting code.
  Protocol functions lead to their implementations, so a reached protocol's implementations are listed
  too. Module vertices and OTP vertices aren't followed, as in `list_async_mfas/1`.

  A hand-ported Erlang function gets no copy, and one without an async version (see
  `async_ported_erlang_mfas/0`) stops the walk both ways: waiting code calls it the plain way, so it
  neither waits for a callback it calls nor calls a copy. Without an Erlang info PLT no Erlang
  function is compiled, so none is in the set.

  Manually ported Elixir functions and server-only functions stop the walk both ways too: a port runs
  its JavaScript, never its Elixir body, and a server-only function never runs in the browser. So what
  only their bodies call gets no copy, and neither does a function that reaches a callback only
  through one. A port with a waiting version (see `async_manually_ported_elixir_mfas/0`) waits
  for the copies of what it calls, but only for some args. So a function that calls it with args that
  can need them leads to them through the option vertex of the port's rule (see `option_vertex/1`), and
  one that calls it with other args doesn't.

  Code that builds errors and structs gets no copy and doesn't pass a callback call on to its
  callers: the functions of exception modules (by the module info PLT's `exception?` flag) and of
  `Exception`, every `__struct__/0,1`, and `Kernel.struct/1,2` and `Kernel.struct!/1,2`. They call
  only callbacks of their own, never one that came from the app, so a callback call they seem to
  reach comes from a call the graph can't see through.

  Must be called on the original call graph before `remove_manually_ported_mfas/1`, like
  `list_async_mfas/1`. The walk runs inside the call graph's agent, so the graph is not copied out.
  """
  @spec list_async_copy_mfas(t, MapSet.t(mfa)) :: MapSet.t(mfa)
  def list_async_copy_mfas(call_graph, async_mfas) do
    %{module_info_plt: module_info_plt, server_only_functions: server_only_functions} = call_graph
    compiled_erlang_mfas = list_client_compiled_erlang_mfas(call_graph)

    read_graph(
      call_graph.pid,
      &list_async_copy_mfas_in_graph(
        &1,
        async_mfas,
        compiled_erlang_mfas,
        module_info_plt,
        server_only_functions
      )
    )
  end

  @doc """
  Returns the part of the call graph waiting code calls through waiting code: the async MFAs and the
  copy MFAs it holds, and the edges between them. A call from waiting code to any other function
  runs that function's plain version, so nothing it calls needs a copy for it. A page's bundle
  holds the copies its own waiting code reaches in it (see `Compiler.list_page_copy_mfas/3`).

  Must be called on the graph the copy MFAs were listed on (see `list_async_copy_mfas/2`). The
  walk runs inside the call graph's agent, and only the small graph it returns is copied out.
  """
  @spec build_waiting_graph(t, Hologram.Compiler.mfa_sets()) :: Digraph.t()
  def build_waiting_graph(call_graph, mfa_sets) do
    waiting_mfas = MapSet.union(mfa_sets.async_mfas, mfa_sets.copy_mfas)

    read_graph(call_graph.pid, fn graph ->
      present_mfas = Enum.filter(waiting_mfas, &Digraph.has_vertex?(graph, &1))

      edges = Enum.flat_map(present_mfas, &waiting_edges(graph, &1, waiting_mfas))

      Digraph.new()
      |> Digraph.add_vertices(present_mfas)
      |> Digraph.add_edges(edges)
    end)
  end

  @doc """
  Returns a MapSet of the MFAs that transitively call `Task.await/1`: Elixir functions and the
  Erlang functions compiled from a BEAM file (by the call graph's Erlang info PLT, see
  `CompiledErlang.compiled?/2`).

  A hand-ported Erlang function awaits nothing on the client, so it's never in the set, and neither
  is a function that reaches `Task.await/1` only through one. Without an Erlang info PLT no Erlang
  function is compiled, so none is in the set.

  Neither is a manually ported Elixir function other than `Task.await/1` itself (see
  `manually_ported_elixir_mfas/0`), a server-only function (see `server_only_mfas/1`), or a function
  that reaches `Task.await/1` only through one: the body of either never runs in the browser, and
  no other port returns a promise of its own. A port with a waiting version (see
  `async_manually_ported_elixir_mfas/0`) can return the promise of a compiled function it calls for
  some args. So a function that calls it with such args is in the set when that function is: the walk
  goes through the option vertex of the port's rule (see `option_vertex/1`), which isn't in the set.

  A function that only names a module whose OTP callback awaits isn't in the set either (see
  `otp_vertex/1`): OTP calls the callback, not that function.

  Must be called on the original call graph before `remove_manually_ported_mfas/1`
  strips the `Task.await/1` vertex.

  The walk runs inside the call graph's agent, so the graph is not copied out. It cannot raise: it
  is a traversal of the graph, and a raise inside the agent would take the kept graph down with it.
  """
  @spec list_async_mfas(t) :: MapSet.t(mfa)
  def list_async_mfas(call_graph) do
    %{server_only_functions: server_only_functions} = call_graph
    compiled_erlang_mfas = list_client_compiled_erlang_mfas(call_graph)

    read_graph(
      call_graph.pid,
      &list_async_mfas_in_graph(&1, compiled_erlang_mfas, server_only_functions)
    )
  end

  @doc """
  Returns the type the given implementation is for, from the module info PLT or, when it holds no
  literal, from the implementation itself.
  """
  @spec implementation_for(module, PLT.t() | nil) :: module
  def implementation_for(impl, module_info_plt) do
    fact(module_info_plt, impl, :implementation_for) || impl.__impl__(:for)
  end

  @doc """
  Returns the protocol the given implementation implements, from the module info PLT or, when it
  holds no literal, from the implementation itself.
  """
  @spec implemented_protocol(module, PLT.t() | nil) :: module
  def implemented_protocol(impl, module_info_plt) do
    fact(module_info_plt, impl, :implemented_protocol) || impl.__impl__(:protocol)
  end

  @doc """
  Returns the vertices with an edge to one of the given vertices. The caller in a gated call (see
  `gated_call_vertex/3`) is the function that makes it.
  """
  @spec list_callers(t, [vertex]) :: MapSet.t(vertex)
  def list_callers(%{pid: pid}, vertices) do
    read_graph(pid, fn graph ->
      for vertex <- vertices,
          {caller, _vertex} <- Digraph.incoming_edges(graph, vertex),
          into: MapSet.new() do
        calling_vertex(caller)
      end
    end)
  end

  @doc """
  Returns the entry vertex of each exception callback that has chunks apart from those of its type, in a
  list, by callback: `exception/1` under `{:exception, type}`, and under `{:blame, type}` the `blame/2`
  of a type that exports it. Client code can call either on an exception only the server names, but most
  pages that get one call neither, so the type's own chunks don't hold them.

  The types are the exceptions list_chunk_entries/2 lists `message/1` for. The `blame/2` of
  `UndefinedFunctionError` is left out, since it raises in the browser for a missing module. Mix's
  exceptions are left out too: a release has no Mix, and the `exception/1` of `Mix.NoTaskError` reaches
  Mix's processes, which look up atoms, so every page would list its atoms.
  """
  @spec list_chunk_callback_entries(PLT.t()) :: %{exception_callback => [vertex]}
  def list_chunk_callback_entries(module_info_plt) do
    exception_entries =
      for type <- PLT.keys(module_info_plt, %{exception?: true, struct?: true}) do
        {{:exception, type}, {type, :exception, 1}}
      end

    blame_entries =
      for type <- PLT.keys(module_info_plt, %{blame?: true, exception?: true, struct?: true}),
          type not in @exceptions_without_blame_chunk do
        {{:blame, type}, {type, :blame, 2}}
      end

    for {callback, vertex} <- exception_entries ++ blame_entries,
        vertices = reject_hex_mfas([vertex]),
        vertices != [],
        not mix_exception?(callback),
        into: %{} do
      {callback, vertices}
    end
  end

  @doc """
  Returns the entry vertices of each struct type's chunks, sorted: the type's own `__struct__/0`
  and `__struct__/1`, an exception type's own `message/1`, and `__impl__/1` and the protocol's
  functions of each of its implementations of the given protocols. The types are read from the
  module info PLT, so a type no code names is among them, and so is a type with no implementation,
  for its struct functions. An implementation for a built-in type is left out, and so are the
  struct types, the exceptions and the implementations of Hex, the build tool, which a dev build
  has loaded.
  """
  @spec list_chunk_entries(Enumerable.t(module), PLT.t()) :: %{module => [vertex]}
  def list_chunk_entries(protocols, module_info_plt) do
    impl_entries =
      for protocol <- protocols,
          functions = [{:__impl__, 1} | protocol_functions(protocol, module_info_plt)],
          # The implementations the protocol's dispatch edges are built from.
          impl <- Reflection.list_protocol_implementations(protocol, module_info_plt),
          type = implementation_for(impl, module_info_plt),
          type not in @built_in_protocol_types,
          {function, arity} <- functions do
        {type, {impl, function, arity}}
      end

    # A struct is built by its type's __struct__/0,1, on the client too, where the type can be
    # known only at runtime: a module read from the state, or the module of a struct the server
    # sent. So they are loaded with the type, like its implementations.
    struct_entries =
      for type <- PLT.keys(module_info_plt, %{struct?: true}), arity <- [0, 1] do
        {type, {type, :__struct__, arity}}
      end

    # The runtime's Exception.message/1 calls an exception's message/1 on the module of the struct
    # it is given, so like the struct functions it is loaded with the type.
    exception_entries =
      for type <- PLT.keys(module_info_plt, %{exception?: true, struct?: true}) do
        {type, {type, :message, 1}}
      end

    # Sorted before the grouping, which keeps each type's vertices in that order.
    impl_entries
    |> Enum.concat(struct_entries)
    |> Enum.concat(exception_entries)
    |> Enum.sort()
    |> Enum.group_by(fn {type, _vertex} -> type end, fn {_type, vertex} -> vertex end)
    |> Map.new(fn {type, vertices} -> {type, reject_hex_mfas(vertices)} end)
    |> Map.reject(fn {_type, vertices} -> vertices == [] end)
  end

  @doc """
  Returns the MFAs of each struct type's chunks: what the given entry vertices of the type (see
  list_chunk_entries/2), its struct functions, an exception type's `message/1` and its
  implementations', reach, sorted, without the runtime's shared MFAs, which every page has loaded. Any
  other MFA of the runtime is listed only when the type's code reaches it by more than a call of a
  shared one, which finds it in the runtime. A type none of whose MFAs is left is not among the keys:
  one the runtime's own code names, when no implementation of it is left either.

  Entry vertices of exception callbacks (see list_chunk_callback_entries/1) can be among the given ones.
  A callback's MFAs are listed under its own key the same way, as from its type, and without the ones
  listed for the type, which the client always loads with it. A callback with none left is not among the
  keys. The MFAs of the types are the same with callbacks given and without.

  The walk follows edges with the rules of reachable_mfas/5 from the type alone, so the
  implementations for the struct types the reached code names are entered too: code that turns a
  struct of the type into text can build a struct of another type on the way and dispatch on it,
  and nothing announces that one to the client.

  Only the given client protocols (see list_client_protocols/5) are dispatched by type that way. A
  protocol only chunk code calls is followed to every implementation (the `:opaque_protocols`
  option of reachable_mfas/5): a value of any type can reach the call, the server announces
  chunks for the client protocols alone, and only the code that calls the protocol can dispatch
  it, so that code's chunks carry all of its implementations.

  The walk does not go through the type's own module vertex (the `:opaque_vertices` option of
  reachable_mfas/5): its struct functions name the type, and its entries, which hold those struct
  functions and an exception's `message/1`, are what the vertex would bring the client, but for an
  exception's `exception/1` and `blame/2`, which are listed for keys of their own, and an Ecto schema's
  reflection functions.

  An Ecto schema's chunks list those of its reflection functions that the reached code calls on a
  module it does not name: an implementation can pass the schema's own name to a helper that calls
  `mod.__changeset__()`, and a page's bundle does not list a function for a call whose module is
  written in the code (see `Hologram.Compiler.DynamicCallGate`). Any such call counts, whatever
  module it is made on, so a chunk can hold one the client never calls. The walk does not go on from
  the functions listed this way. The ones the rest of the client code calls are added by
  `add_chunk_reflection_mfas/6`.

  The walk stops at a function that runs only on the server, which is not listed either.

  The gated calls of the given rules (see `gated_call_vertex/3`) count as plain ones. A type whose code
  calls a guarded function by its name also gets what the runtime's gated calls lead to, since that
  function can be one of the runtime's.
  """
  @spec list_chunk_mfas_by_type(
          t,
          %{chunk_key => [vertex]},
          MapSet.t(module),
          runtime_lists,
          MapSet.t(FixedOptions.rule())
        ) :: %{chunk_key => [mfa]}
  def list_chunk_mfas_by_type(
        %{
          pid: pid,
          module_info_plt: module_info_plt,
          server_only_functions: server_only_functions
        } = call_graph,
        entries_by_key,
        client_protocols,
        runtime_lists,
        off_rules \\ MapSet.new()
      ) do
    shared_mfa_set = MapSet.new(runtime_lists.shared_mfas)

    unshared_mfa_set =
      runtime_lists.mfas
      |> MapSet.new()
      |> MapSet.difference(shared_mfa_set)

    walk = %{
      client_protocols: client_protocols,
      module_info_plt: module_info_plt,
      server_only_functions: server_only_functions,
      shared_mfa_set: shared_mfa_set,
      unshared_gated_mfas:
        read_graph(pid, &list_unshared_gated_mfas(&1, shared_mfa_set, unshared_mfa_set)),
      unshared_mfa_set: unshared_mfa_set
    }

    open_gated_calls = &open_gated_calls(&1, off_rules, shared_mfa_set)

    # The tasks get the reader, which captures only the shared graph's key (see with_shared_graph/3).
    mfas_by_key =
      with_shared_graph(call_graph, open_gated_calls, fn read_graph ->
        entries_by_key
        |> Map.to_list()
        |> TaskUtils.map_concurrently(fn {key, entries} ->
          {key, list_chunk_mfas(read_graph.(), chunk_key_type(key), entries, walk)}
        end)
        |> Map.new()
      end)

    mfas_by_key
    |> reject_type_mfas_of_callbacks()
    |> Map.reject(fn {_key, mfas} -> mfas == [] end)
  end

  @doc """
  Returns the MFAs of each chunked type and exception callback the given entry vertices are for (see
  `list_chunk_mfas_by_type/5`) with the option rules (see `Hologram.Compiler.FixedOptions`) that are off
  for the pages and for the chunks.

  Code in one bundle can call, by a name alone, a guarded function that only another bundle on the page
  holds (see `option_by_name_vertex/1`). That other bundle has no call that shows the function needs
  the rule's gated code, so the rule is off there and its gated calls count as plain ones:

    * for every page, when the runtime or a chunk makes such a call,
    * for every chunk, when the runtime, a chunk or a page makes one.

  The runtime needs nothing: its own calls by name open its gated calls, and when it lacks what a gated
  call leads to, the bundle that makes the call by name gets it.

  With a rule off a bundle gets more code, which can make such a call too, so it's repeated until no
  other rule goes off.

  Give it the entry vertices of the types and of the callbacks together: a rule that only a callback's
  code turns off is missed without them.

  Reads the graph the runtime's MFAs were listed on, which still has them. Pages listed on the graph
  without them need `turn_off_option_rules/2`.
  """
  @spec list_chunk_mfas_with_off_rules(
          t,
          [module],
          %{chunk_key => [vertex]},
          MapSet.t(module),
          runtime_lists
        ) :: {%{chunk_key => [mfa]}, off_rules}
  def list_chunk_mfas_with_off_rules(
        %{pid: pid} = call_graph,
        pages,
        entries_by_key,
        client_protocols,
        runtime_lists
      ) do
    context = %{
      by_name_callers: read_graph(pid, &by_name_callers/1),
      call_graph: call_graph,
      client_protocols: client_protocols,
      entries_by_key: entries_by_key,
      pages: pages,
      runtime_lists: runtime_lists
    }

    runtime_lists.mfas
    |> rules_called_by_name(context.by_name_callers)
    |> list_chunk_mfas_with_page_off_rules(context)
  end

  @doc """
  Returns the protocols the client code of an app with the given pages and components can dispatch:
  the protocol modules whose functions are reachable from the pages' entry MFAs, the components'
  client code, the client code of the components referenced in broadcast caller code, and the
  runtime's entry MFAs.
  Protocol function vertices are opaque during the traversal, so a protocol called only by an
  implementation of another protocol is not among them. So are the functions that run only on the server
  (see server_only_mfas/1), since the client never runs what they call.

  The walk follows the graph it is given. Give it the graph without the manually ported functions
  (see remove_manually_ported_mfas/1), or the protocols only their Elixir bodies call are among
  the result, though no client code can dispatch them.

  ## Options

    * `:server_only_functions` - as in reachable_mfas/5.
  """
  # TODO: a set per page would let a page's chunks leave out the implementations of the protocols
  # only other pages call.
  @spec list_client_protocols(Digraph.t(), [module], [module], PLT.t() | nil, T.opts()) ::
          MapSet.t(module)
  def list_client_protocols(graph, pages, components, module_info_plt, opts \\ []) do
    server_only_functions = server_only_functions_opt(opts, module_info_plt)
    page_entry_mfas = Enum.flat_map(pages, &list_page_entry_mfas(&1, module_info_plt))
    broadcast_caller_analysis = broadcast_caller_analysis(graph, module_info_plt)

    # A component's module vertex carries the edges to its client functions.
    entry_vertices =
      page_entry_mfas ++
        components ++
        broadcast_caller_analysis.referenced_components ++ list_runtime_entry_mfas()

    # build_reach/2 stops at the server-only functions too, so the modules they call can be built or not.
    opaque_vertex? = fn vertex ->
      vertex in @server_only_mfas or MapSet.member?(server_only_functions, vertex) or
        protocol_function_mfa?(vertex, module_info_plt)
    end

    graph
    |> Digraph.reachable(entry_vertices, opaque_vertex?: opaque_vertex?)
    |> Enum.filter(&protocol_function_mfa?(&1, module_info_plt))
    |> MapSet.new(fn {protocol, _function, _arity} -> protocol end)
  end

  @doc """
  Returns the modules of every vertex from which a vertex of the given modules can be reached, the
  given modules included. The compile task uses it, before the graph is patched, to find the pages
  and components a change to those modules can affect: every way a page's bundle depends on a module
  is a path in the graph from a vertex of the page, or of a component it renders, to that module.
  The exception is what changes through a protocol, since the walk stops at protocol functions: the
  compile task finds the functions that start or stop waiting for a task, and the pages whose waiting
  copies change, with checks of their own. Given no module, it returns the empty set without reading
  the graph.

  The walk runs inside the call graph's agent, so the graph is not copied out. It cannot raise: it
  is a traversal of the graph and reads of the module info PLT, and a raise inside the agent would
  take the kept graph down with it.

  Benchmark: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/compiler/call_graph/list_modules_reaching_2/README.md
  """
  @spec list_modules_reaching(t, [module]) :: MapSet.t(module)
  # Built from the argument: an empty MapSet literal is inlined, and Dialyzer then rejects the result
  # where a caller passes it on to a MapSet function.
  def list_modules_reaching(_call_graph, [] = modules), do: MapSet.new(modules)

  def list_modules_reaching(call_graph, modules) do
    target_modules = MapSet.new(modules)

    read_graph(
      call_graph.pid,
      &list_modules_reaching_in_graph(&1, target_modules, call_graph.module_info_plt)
    )
  end

  @doc """
  Returns the functions that can make a regex pattern, by the script they need:

    * `:regex_engine` - those that compile or import one, or give `:re` a pattern that can be a
      string.

    * `:regex_compiler` - the ones of those that can give `:re` a string to compile. A function
      with only regex literals is not among them, since a literal is imported already parsed. That
      holds even for a literal `Hologram.Regex.Parser` doesn't know: the client compiles it from its
      source, which raises on a page without the regex compiler.

  A function that only runs a pattern made elsewhere, like `Regex.safe_run/3`, is in neither, and
  neither are the functions of `:re` itself.

  Must be called on the original call graph, which holds the edges to `:re`: the pages' graph loses
  them along with the runtime's MFAs (see `remove_runtime_mfas!/2`).

  A call on `:re` through a module known only at runtime is not detected.
  """
  @spec list_pattern_makers(t) :: pattern_makers
  def list_pattern_makers(call_graph) do
    %{
      regex_compiler: list_pattern_makers(call_graph, @pattern_compiling_mfas),
      regex_engine: list_pattern_makers(call_graph, [{:re, :import, 1} | @pattern_compiling_mfas])
    }
  end

  @doc """
  Lists the entry MFAs {module, function, arity} for a given page module.

  This function returns a list of MFAs that are considered entry points for a page,
  including functions from both the page module and its associated layout module.

  ## Parameters

    * `page_module` - The module of the page for which to list entry MFAs.
    * `module_info_plt` - The module info PLT that says which layout the page has and whether it is an
      error page, or nil to ask the page.

  ## Returns

  A list of MFAs (tuples of {module, function, arity}) that serve as entry points
  for the given page module and its layout. An error page has no `__route__/0`.
  """
  @spec list_page_entry_mfas(module, PLT.t() | nil) :: [mfa]
  def list_page_entry_mfas(page_module, module_info_plt) do
    layout_module = layout_module(page_module, module_info_plt)

    mfas = [
      {page_module, :__derived__, 0},
      {page_module, :__layout_module__, 0},
      {page_module, :__layout_props__, 0},
      {page_module, :__params__, 0},
      {page_module, :__route__, 0},
      {page_module, :__state__, 0},
      {page_module, :action, 3},
      {page_module, :template, 0},
      {layout_module, :__derived__, 0},
      {layout_module, :__props__, 0},
      {layout_module, :__state__, 0},
      {layout_module, :action, 3},
      {layout_module, :template, 0}
    ]

    if error_page?(page_module, module_info_plt) do
      List.delete(mfas, {page_module, :__route__, 0})
    else
      mfas
    end
  end

  @doc """
  Returns the sorted list of MFAs the given page's client code can reach through the protocol
  implementations for struct types, which `list_page_mfas/5` leaves out because they ship in chunks.
  The data layer reads them, since that code runs in the browser too. The bundles don't.

  An implementation is entered when the page can dispatch its protocol, from its own client code or
  through the runtime, and its type is one the page can hold: named by its client code, its
  templatables' server callbacks, an implementation already entered, or the seeds (see
  `page_impl_seeds/3`). What the page reaches without entering any is left out. The rest is listed:
  the implementations and what they call, struct functions of any type included, and what the
  runtime's protocol functions add: those functions, their dispatch helpers, and their
  implementations for the built-in types with what those call. The walk of the implementations stops
  at a function that runs only on the server. One of `server_only_mfas/0` is listed, unlike what it
  calls, and one of the `:server_only_functions` opt isn't.

  A type the page reaches only through a relationship or derived field name is not one it can hold
  here, unless it's among the seeds' types, which is how `Hologram.Compiler.fold_held_impls/5` walks
  a page again with the types it holds through rows. Every page preloads the implementations of
  those types, in one chunk (see `Hologram.Compiler.merge_held_chunks/2`).

  Give it the graph without the manually ported functions, as `list_client_protocols/5` asks, or the
  walk follows their Elixir bodies, which don't run on the client. `analyses` is taken as
  `list_page_mfas/5` takes it.

  ## Options

    * `:server_only_functions` - as in `reachable_mfas/5`.
  """
  @spec list_page_impl_mfas(
          Digraph.t(),
          module,
          PLT.t(),
          PLT.t() | nil,
          page_impl_seeds,
          T.opts()
        ) :: [mfa]
  def list_page_impl_mfas(graph, page_module, analyses, module_info_plt, seeds, opts \\ []) do
    walk = walk_page(graph, page_module, analyses, module_info_plt, opts)
    page_mfas = finalize_reachable_mfas(graph, walk.page_state, module_info_plt)

    walk_page_impls(graph, walk, page_mfas, analyses, module_info_plt, seeds)
  end

  @doc """
  Returns the sorted list of MFAs that are reachable by the given page.
  Server dispatch types and server-referenced components of
  the page's templatables come from their server callback analyses (see
  server_callback_analysis_by_templatable/3), which are read from `analyses`, a PLT the caller keeps
  for as long as it lists pages, and computed and put there when missing. Pages listed against the
  same PLT, at once or in rounds, compute each templatable's analysis once; tasks listing pages at
  once may compute a missing analysis twice and put the same value twice, which is harmless.
  The graph is taken as it is, so that callers running many pages at once
  can share one graph (see with_shared_graph/2) instead of each copying it out of the call graph.

  The protocol implementations for the built-in types are listed, those for struct types are not,
  whichever code names the type: they ship in chunks of their own (see list_page_reach/5).

  A struct type's `__struct__/0,1` are not listed either, whichever code reaches them: they ship in
  the type's chunks too (see list_chunk_entries/2), which the page preloads for the types its
  client code names and the server names when a struct or the module of the type is on its way to
  the client.

  The reflection functions of an Ecto schema (`__changeset__/0` and `__schema__/1,2`) are listed
  for the types that can appear at protocol dispatch on the page (the ones its client code names
  and the ones its templatables' server callbacks name), but only the ones the page can call on a
  module its code does not name: the `:gate` opt (see `Hologram.Compiler.DynamicCallGate`) says
  which, from the dynamic calls the page's client code reaches and the ones the runtime holds. A call
  in an implementation for a struct type, or in an exception's `message/1`, lists none here, unless
  the page's code reaches that function by name: the functions such calls need ship in the schemas'
  chunks (see `add_chunk_reflection_mfas/6`). With no gate, every such function of every such type
  is listed.

  ## Options

    * `:gate` - the gate described above (default: none).
    * `:server_only_functions` - as in `reachable_mfas/5`.

  Benchmark: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/compiler/call_graph/list_page_mfas_5/README.md
  """
  @spec list_page_mfas(Digraph.t(), module, PLT.t(), PLT.t() | nil, T.opts()) :: [mfa]
  def list_page_mfas(graph, page_module, analyses, module_info_plt, opts \\ []) do
    walk = walk_page(graph, page_module, analyses, module_info_plt, opts)
    page_mfas = finalize_reachable_mfas(graph, walk.page_state, module_info_plt)

    bundled_page_mfas(graph, page_module, walk, page_mfas, module_info_plt, opts[:gate])
  end

  @doc """
  Lists what the given page reaches, in one walk of the page:

    * `:mfas` - what `list_page_mfas/5` lists.
    * `:types` - the struct types the client code of the page names, sorted: the code reachable from
      the page's entry MFAs and the client code of the components its templatables' server callbacks
      reference. That code can build a struct of such a type on the client, where nothing announces
      it. A type only the server callbacks name is not among them.
    * `:component_modules` - the page itself and the components whose server callbacks it counts as
      its own: the ones its client code reaches and the ones those callbacks name. A component whose
      client functions the runtime holds is among them, though none of its functions is in `:mfas`.
    * `:impl_mfas` - what `list_page_impl_mfas/6` lists. Only there with the `:impl_seeds` opt.

  The graph and `analyses` are taken as `list_page_mfas/5` takes them.

  ## Options

    * `:gate` - the gate `list_page_mfas/5` takes.
    * `:impl_seeds` - the seeds `list_page_impl_mfas/6` takes. Give them only with the graph that
      function asks for.
    * `:server_only_functions` - as in `reachable_mfas/5`.
  """
  @spec list_page_reach(Digraph.t(), module, PLT.t(), PLT.t() | nil, T.opts()) :: page_reach
  def list_page_reach(graph, page_module, analyses, module_info_plt, opts \\ []) do
    impl_seeds = opts[:impl_seeds]

    walk = walk_page(graph, page_module, analyses, module_info_plt, opts)
    page_mfas = finalize_reachable_mfas(graph, walk.page_state, module_info_plt)

    reach = %{
      component_modules: MapSet.new(walk.templatables),
      mfas: bundled_page_mfas(graph, page_module, walk, page_mfas, module_info_plt, opts[:gate]),
      types: chunk_types(walk.client_state)
    }

    if impl_seeds do
      impl_mfas =
        walk_page_impls(graph, walk, page_mfas, analyses, module_info_plt, impl_seeds)

      Map.put(reach, :impl_mfas, impl_mfas)
    else
      reach
    end
  end

  @doc """
  Lists the manually ported Elixir functions the client code of the app can call, sorted: the ones among
  the runtime's entries (see `list_runtime_entry_mfas/0`), and the ones with a caller that the client
  walk of build_reach/2 or of build_chunk_reach/4 reached. What only server code calls doesn't count, and
  neither do the calls a server-only function makes (see `server_only_mfas/1`), since the client code
  that reaches one never runs its body.

  Takes what build_chunk_reach/4 returned, and reads the reach build_reach/2 kept, so both must have
  walked the graph since it last changed. The graph must still hold the ported functions (see
  `remove_manually_ported_mfas/1`).

  A ported function that only another ported one calls isn't listed: the walks don't go through ported
  functions, and the JavaScript of the one imports that of the other. One that the JavaScript calls by
  name is listed with its caller.
  """
  @spec list_reached_ported_mfas(t, chunk_reach) :: [mfa]
  def list_reached_ported_mfas(%{pid: pid} = call_graph, chunk_reach) do
    # The chunks' reach is compared outside the agent, so that it isn't copied there.
    calls =
      Agent.get(
        pid,
        fn %{graph: graph, reach: reach} ->
          for ported_mfa <- @manually_ported_elixir_mfas,
              {from_vertex, _ported_mfa} <- Digraph.incoming_edges(graph, ported_mfa) do
            caller = calling_vertex(from_vertex)
            {ported_mfa, caller, MapSet.member?(reach.reached_vertices, caller)}
          end
        end,
        :infinity
      )

    chunk_vertices = chunk_reach.reach.reached_vertices
    server_only_mfas = server_only_mfas(call_graph)

    called_mfas =
      for {ported_mfa, caller, reached?} <- calls,
          reached? or MapSet.member?(chunk_vertices, caller),
          not MapSet.member?(server_only_mfas, caller) do
        ported_mfa
      end

    list_runtime_entry_mfas()
    |> Enum.filter(&(&1 in @manually_ported_elixir_mfas))
    |> Enum.concat(called_mfas)
    |> Enum.flat_map(&[&1 | Map.get(@manually_ported_elixir_mfas_called_by_name, &1, [])])
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Lists entry runtime MFAs, which include MFAs used by the client runtime JS classes, the ones they
  use only to report an error among them, and client MFAs used by all pages and components.
  The returned MFAs are sorted.
  """
  @spec list_runtime_entry_mfas :: [mfa]
  def list_runtime_entry_mfas do
    error_mfas = Enum.flat_map(@mfas_used_by_error_bundle, fn {_key, mfas} -> mfas end)

    list_eager_runtime_entry_mfas()
    |> Enum.concat(error_mfas)
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Lists MFAs required by the runtime JS script of an app, sorted (see runtime_analysis/1).

  Benchmark: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/compiler/call_graph/list_runtime_mfas_1/README.md
  """
  @spec list_runtime_mfas(t) :: [mfa]
  def list_runtime_mfas(call_graph) do
    runtime_analysis(call_graph).mfas
  end

  @doc """
  Returns the modules whose IR depends on the struct of one of the given entity types, though their
  own beams do not move when the type is added, edited or removed, or when a module becomes an entity
  type or stops being one (see Hologram.Compiler.hide_server_only_defaults/2):

    * `:callers` - the modules whose IR calls the type's `__struct__/1`, and the ones whose IR holds a
      map or a pattern of the struct, which have an edge to the type itself. A module that only names
      the type has that edge too, and the given IR PLT tells the two apart: a module with no IR there
      counts, since what the graph holds of it can be out of date either way. A module with only library
      IR there doesn't, since it's compiled before the app and can't hold a struct of the app's types.
    * `:inspect_impls` - the types' `Inspect` implementations. A derived one compares the fields to
      their defaults, with no map of the struct and no call of `__struct__/1` in its IR.

  All of them are modules of the graph. The given changed modules are left out, and so are the removed
  ones, which the module info PLT no longer holds.
  """
  @spec list_struct_dependents(t, PLT.t(), [module], [module]) :: %{
          callers: [module],
          inspect_impls: [module]
        }
  def list_struct_dependents(_call_graph, _ir_plt, [], _changed_modules) do
    %{callers: [], inspect_impls: []}
  end

  # sobelow_skip ["DOS.ModuleConcat"]
  def list_struct_dependents(call_graph, ir_plt, entity_types, changed_modules) do
    %{module_info_plt: module_info_plt} = call_graph
    changed_modules = MapSet.new(changed_modules)
    graph_modules = modules(call_graph)

    dependent? = fn module ->
      not MapSet.member?(changed_modules, module) and MapSet.member?(graph_modules, module) and
        (is_nil(module_info_plt) or PLT.member?(module_info_plt, module))
    end

    inspect_impls =
      entity_types
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      |> Enum.map(&Module.concat(Inspect, &1))
      |> Enum.filter(dependent?)

    struct_vertices = Enum.map(entity_types, &{&1, :__struct__, 1})
    struct_callers = list_caller_modules(call_graph, struct_vertices)

    struct_holders =
      call_graph
      |> list_caller_modules(entity_types)
      |> MapSet.difference(struct_callers)
      |> Enum.filter(&(dependent?.(&1) and holds_struct?(ir_plt, &1, entity_types)))

    callers =
      struct_callers
      |> Enum.filter(dependent?)
      |> Enum.concat(struct_holders)
      |> Enum.reject(&(&1 in inspect_impls))
      |> Enum.sort()

    %{callers: callers, inspect_impls: Enum.sort(inspect_impls)}
  end

  @doc """
  Loads the graph, its modules and its reach from the given dump file, and the entries of the Erlang
  info PLT when the call graph has one, and returns :ok, or returns :error and leaves both as they
  are when the dump was written with another dump version (see dump/2), such as one written before
  the version existed, or with pausable execution set the other way.
  """
  @spec load(t, String.t()) :: :ok | :error
  def load(call_graph, dump_path) do
    case dump_path
         |> File.read!()
         |> SerializationUtils.deserialize(true) do
      {@dump_version, dumped_state} ->
        {erlang_infos, dumped_state} = Map.pop!(dumped_state, :erlang_infos)
        {pausable_execution?, state} = Map.pop!(dumped_state, :pausable_execution?)

        if pausable_execution? == call_graph.pausable_execution? do
          load_state(call_graph, state, erlang_infos)
        else
          :error
        end

      _other_version ->
        :error
    end
  end

  @doc """
  Returns the list of manually ported Elixir MFAs that have a waiting version, which awaits their
  callbacks.
  """
  @spec async_manually_ported_elixir_mfas :: [mfa]
  def async_manually_ported_elixir_mfas, do: @async_manually_ported_elixir_mfas

  @doc """
  Returns the list of ported Erlang MFAs that have an async version, which awaits their callbacks.
  """
  @spec async_ported_erlang_mfas :: [mfa]
  def async_ported_erlang_mfas, do: @async_ported_erlang_mfas

  @doc """
  Returns the vertex a function has an edge to when it can call a callback itself: when its body
  calls an anonymous function or makes a remote call with arguments on a module only known at
  runtime (other than a protocol's dispatch, which has edges to the implementations), and when it's
  one of `pausable_ported_erlang_mfas/0`. It's shaped like an MFA, of a module that doesn't exist.
  """
  @spec callback_call_vertex :: mfa
  def callback_call_vertex, do: @callback_call_vertex

  @doc """
  Returns the vertex that makes the call an edge from the given vertex stands for: the calling
  function for a gated call (see `gated_call_vertex/3`), the vertex itself for any other.
  """
  @spec calling_vertex(vertex) :: vertex
  def calling_vertex({:gated_call, from, _option_vertex, _to}), do: from
  def calling_vertex(vertex), do: vertex

  @doc """
  Returns the list of Elixir MFAs that are manually ported to JavaScript.
  """
  @spec manually_ported_elixir_mfas :: [mfa]
  def manually_ported_elixir_mfas, do: @manually_ported_elixir_mfas

  @doc """
  Returns the module info PLT the call graph was started with, or nil.
  """
  @spec module_info_plt(t) :: PLT.t() | nil
  def module_info_plt(%CallGraph{module_info_plt: module_info_plt}), do: module_info_plt

  @doc """
  Returns the vertices that belong to the given module (see vertex_module/1): the module's own vertex,
  its MFAs and the dynamic, gated and indirect calls of its functions.
  """
  @spec module_vertices(t, module) :: [vertex]
  def module_vertices(call_graph, module) do
    call_graph
    |> vertices()
    |> Enum.filter(&(vertex_module(&1) == module))
  end

  @doc """
  Returns the modules whose definitions were built into the graph (see build_beam_module/4): the
  graph holds a vertex per function of each and their calls as edges. A module named only by a call or
  an alias in another module's function has vertices too, but is not among them.
  """
  @spec modules(t) :: MapSet.t(module)
  def modules(%{pid: pid}) do
    Agent.get(pid, & &1.modules, :infinity)
  end

  @doc """
  Narrows a module digests diff to the modules the graph holds or must come to hold. The graph is
  built for the modules the pages, the runtime and the broadcast callers reach, and for the struct
  types, which the chunks' walk builds (see build_chunk_reach/4), so an added or edited module
  outside those has no vertices to patch and no IR to build. Kept: every removed module; an edited
  module among the graph's modules (see modules/1); an added or edited page or broadcast caller,
  which the walk that grows the graph starts from, since a new page or a module that starts
  broadcasting is reached by nobody else; an added or edited struct type, exceptions included,
  which the graph holds once the chunks' walk built it, whatever names it; an added or edited
  implementation of a protocol the graph holds, so that patch/2 refreshes the protocol's dispatch
  edges with it whether or not its type is reached yet, since implementation candidates are read
  from those edges; and an added module the graph already holds a vertex of that needs the module
  built (a function, or the module's own vertex when it is a component, a page, an Ecto schema, a
  time zone database or, with pausable execution on, a module with OTP callbacks), since code that is
  not added calls it: a module that was removed and is restored, or one written after the code that
  calls it. That takes one pass over the graph's vertices when the diff has added modules or modules
  are given. Also kept: an edited module the graph doesn't hold that needs to be built now for a vertex
  the walk of build_reach/2 reached: its own vertex, its OTP vertex (see otp_vertex/1) or its server
  vertex (see server_vertex/1) when client code reached it, like a module named as a value that becomes
  a component or a GenServer; and when server code did, its own vertex, unless only its OTP callbacks
  need it, or a function that is no protocol's any more. And an edited module among the given ones that
  had a server-only function before the edit and lacks it now, like one that stops being an Ecto repo,
  when the graph has a vertex of it as for an added module: client code that calls the function didn't
  get the module built (see build_reach/2), and the reach doesn't hold what only the chunks reach.
  """
  @spec narrow_diff(
          t,
          %{
            added_modules: [module],
            edited_modules: [module],
            removed_modules: [module]
          },
          [module]
        ) :: %{added_modules: [module], edited_modules: [module], removed_modules: [module]}
  def narrow_diff(
        %{
          pid: pid,
          module_info_plt: module_info_plt,
          erlang_info_plt: erlang_info_plt,
          pausable_execution?: pausable_execution?
        } = call_graph,
        diff,
        unlisted_modules \\ []
      ) do
    {modules, flagged_edited_modules} =
      Agent.get(
        pid,
        fn %{modules: modules, reach: reach} ->
          client_flagged_modules =
            for module <- diff.edited_modules,
                vertex <- [module, otp_vertex(module), server_vertex(module)],
                MapSet.member?(reach.reached_vertices, vertex),
                frontier_vertex?(
                  vertex,
                  modules,
                  module_info_plt,
                  erlang_info_plt,
                  pausable_execution?,
                  call_graph.server_only_functions
                ) do
              module
            end

          server_flagged_modules =
            diff.edited_modules
            |> Enum.reject(&MapSet.member?(modules, &1))
            |> list_server_flagged_modules(reach, modules, module_info_plt, erlang_info_plt)

          {modules, MapSet.new(client_flagged_modules ++ server_flagged_modules)}
        end,
        :infinity
      )

    graph_module? = fn module ->
      MapSet.member?(modules, module) or flag?(module_info_plt, module, :page?) or
        flag?(module_info_plt, module, :broadcast_caller?) or
        flag?(module_info_plt, module, :struct?) or
        implementation_of_graph_protocol?(module, modules, module_info_plt)
    end

    {graph_added_modules, other_added_modules} =
      Enum.split_with(diff.added_modules, graph_module?)

    called_modules = list_called_modules(call_graph, other_added_modules ++ unlisted_modules)
    kept_added_modules = MapSet.union(called_modules, MapSet.new(graph_added_modules))
    kept_edited_modules = MapSet.union(called_modules, flagged_edited_modules)

    %{
      diff
      | added_modules: Enum.filter(diff.added_modules, &MapSet.member?(kept_added_modules, &1)),
        edited_modules:
          Enum.filter(
            diff.edited_modules,
            &(graph_module?.(&1) or MapSet.member?(kept_edited_modules, &1))
          )
    }
  end

  @doc """
  Returns the vertex a function has an edge to when it can need the code of the given rule in a way
  that can also reach a guarded function only another bundle holds: it calls the function by a name
  alone, or names one of the rule's modules as a value (see `Hologram.Compiler.FixedOptions`). Its
  only edge leads to the rule's option vertex. It's shaped like an MFA, of a module that doesn't
  exist.
  """
  @spec option_by_name_vertex(FixedOptions.rule()) :: mfa
  def option_by_name_vertex(rule), do: {@option_by_name_module, rule, 0}

  @doc """
  Returns the vertex a function has an edge to when it can need the code of the given rule, the code
  only some option values need (see `Hologram.Compiler.FixedOptions`). It's shaped like an MFA, of a
  module that doesn't exist. The vertex of a rule for a manually ported Elixir function has an edge to
  what the port calls only for some args. Any other one gets an edge only when the runtime lacks what
  its gated call leads to (see `remove_runtime_mfas!/2`).
  """
  @spec option_vertex(FixedOptions.rule()) :: mfa
  def option_vertex(rule), do: {@option_module, rule, 0}

  @doc """
  Returns true when the given vertex is an option vertex or a by-name one (see `option_vertex/1` and
  `option_by_name_vertex/1`).
  """
  @spec option_vertex?(vertex) :: boolean
  def option_vertex?({module, _rule, _arity}),
    do: module in [@option_module, @option_by_name_module]

  def option_vertex?(_vertex), do: false

  @doc """
  Returns the vertex that leads to what OTP calls on the given module, when it only knows the module
  at runtime: the module's OTP callbacks (see `Hologram.Compiler.OtpBehaviours`) and, for an Elixir
  module, `child_spec/1`. It's shaped like an MFA, of a function no module defines. An Elixir module
  has the callbacks of the OTP behaviours it declares, like `GenServer`. An Erlang module has every
  export that can be an OTP callback, whether it declares a behaviour or not, except that some count only
  when it exports a function that shows they are callbacks, or an undefined function handler (see
  `Hologram.Compiler.OtpBehaviours.server_callbacks/2`).

  An Elixir module's own vertex has an edge to it when the module has OTP callbacks, so a page that
  names the module holds them, however the name gets to OTP. So does a function that names the module
  as a supervisor's child (see `Hologram.Compiler.OtpChildren`), whether the module has OTP callbacks
  or only `child_spec/1`. The name of an Erlang module is often just an atom in some data, so it gives
  no edge by itself: only a function that starts a server with the module, makes a running one switch
  to it or hands `:sys` a system message with it has one to its OTP vertex (see
  `Hologram.Compiler.OtpBehaviours.callback_module_functions/0` and
  `Hologram.Compiler.OtpBehaviours.switch_tuples/0`).

  It's a vertex of its own, so that the walks of server code and the ones that decide what waits can
  stop at it: OTP calls the callbacks, not the function that names the module. The graph has these
  edges only with pausable execution on.

  A function that starts a server with an Elixir module, makes a running one switch to it or hands
  `:sys` a system message with it has an edge to the module's server vertex instead, which also leads to
  the callbacks of a module that declares no OTP behaviour (see `server_vertex/1`).
  """
  @spec otp_vertex(module) :: mfa
  def otp_vertex(module), do: {module, @otp_function, 0}

  @doc """
  Returns true when the given vertex is an OTP vertex (see `otp_vertex/1`) or a server vertex (see
  `server_vertex/1`), which the walks treat alike.
  """
  @spec otp_vertex?(vertex) :: boolean
  def otp_vertex?({_module, @otp_function, _arity}), do: true
  def otp_vertex?(_vertex), do: false

  @doc """
  Returns `page_impl_seeds/3` of the given call graph, read inside its agent so that the graph is
  not copied out.
  """
  @spec page_impl_seeds(t) :: page_impl_seeds
  def page_impl_seeds(%{
        pid: pid,
        module_info_plt: module_info_plt,
        server_only_functions: server_only_functions
      }) do
    read_graph(
      pid,
      &page_impl_seeds(&1, module_info_plt, server_only_functions: server_only_functions)
    )
  end

  @doc """
  Returns what every page's walk of `list_page_impl_mfas/6` starts with besides the page's own code:

    * `:types` - the struct types any page can hold whatever its own code names: the ones broadcast
      callers' code names, since a broadcast can deliver such a struct to any connected page, the
      ones the runtime's code names, and the ones the server callbacks of the runtime's components
      name. Every page preloads the chunks of the ones the runtime's code names, but for the ones only
      its error code names that have no implementation of a client protocol.

    * `:runtime_protocol_vertices` - the protocol functions the runtime's code reaches, the
      components broadcast callers reference included. It dispatches them on a page's values with no
      call in the page's code, like the renderer turning a struct into text.

  Read from the graph without the manually ported functions, whose Elixir bodies don't run on the
  client (see `build_chunk_reach/4`).

  ## Options

    * `:server_only_functions` - as in `reachable_mfas/5`.
  """
  @spec page_impl_seeds(Digraph.t(), PLT.t() | nil, T.opts()) :: page_impl_seeds
  def page_impl_seeds(graph, module_info_plt, opts \\ []) do
    server_only_functions = server_only_functions_opt(opts, module_info_plt)
    client_graph = remove_ported_vertices(graph)
    analyses = PLT.start()

    try do
      {runtime_state, runtime_templatables} =
        runtime_client_state(
          client_graph,
          list_runtime_entry_mfas(),
          @server_only_mfas,
          analyses,
          module_info_plt,
          server_only_functions
        )

      broadcast_types =
        client_graph
        |> broadcast_vertices(module_info_plt)
        |> protocol_dispatch_types(module_info_plt)

      server_types =
        server_dispatch_types(client_graph, runtime_templatables, analyses, module_info_plt)

      runtime_protocol_vertices =
        runtime_state.reached_vertices
        |> Enum.filter(&protocol_function_mfa?(&1, module_info_plt))
        |> Enum.sort()

      types =
        broadcast_types
        |> MapSet.union(runtime_state.types)
        |> MapSet.union(server_types)

      %{runtime_protocol_vertices: runtime_protocol_vertices, types: types}
    after
      PLT.stop(analyses)
    end
  end

  @doc """
  Returns the list of ported Erlang MFAs that call callbacks, so that a function that calls one can
  pause: the ones of `async_ported_erlang_mfas/0`, and the ones with no async version, which have a
  block in the scheduler.
  """
  @spec pausable_ported_erlang_mfas :: [mfa]
  def pausable_ported_erlang_mfas, do: @pausable_ported_erlang_mfas

  @doc """
  Given a diff of changes, deletes the graph paths of the modules that have been removed and brings
  the dispatch edges of the protocols in line with the implementations that have been added or edited.
  The edited and the added modules themselves are built by patch_erlang_modules/3, which the compile
  task calls after this, before the walk of build_reach/2.

  The calls other modules make to a removed module are kept, since those modules are not rebuilt: a
  removed module stays a vertex while code that is not removed calls it, as it would in a graph built
  from scratch, and gets its calls again once it is added back. The dispatch edges of a protocol to a
  removed implementation are not kept, since the protocol has none in a graph built from scratch. The
  call of an edited module that no longer makes it goes in patch_erlang_modules/3, which leaves the
  removed module's vertex.

  Benchmarks: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/compiler/call_graph/patch_2/README.md
  """
  @spec patch(t, map) :: t
  def patch(call_graph, diff) do
    removed_modules = MapSet.new(diff.removed_modules)

    # One phase at a time, each over every removed module: a kept edge put back before the module it
    # leads to is removed would be lost with that module's vertices.
    kept_edges =
      diff.removed_modules
      |> TaskUtils.map_concurrently(&remote_incoming_edges(call_graph, &1))
      |> Enum.concat()
      |> Enum.reject(&removed_edge?(&1, removed_modules, call_graph))

    TaskUtils.map_concurrently(diff.removed_modules, &remove_module_vertices(call_graph, &1))

    add_edges(call_graph, kept_edges)

    refresh_protocol_dispatch_edges(call_graph, diff.added_modules ++ diff.edited_modules)

    call_graph
  end

  @doc """
  Replaces the edges of the given changed modules, Erlang and Elixir ones, with those of their new
  infos, given by module (see `Hologram.Compiler.CompiledErlang.info/3`), and puts the infos into the
  call graph's Erlang info PLT. An Elixir module is built with its definition IR from the given IR PLT
  when it holds it (see build_beam_module/4).

  The edges from other modules to the changed ones are kept, also to a module whose BEAM file is
  gone: its callers aren't built again, so their edges must be there when the file is back.

  A changed module's edges that aren't built from its info are removed too, so
  `add_non_discoverable_edges/1` must be called after this.

  Benchmark: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/compiler/call_graph/patch_erlang_modules_3/README.md
  """
  @spec patch_erlang_modules(t, PLT.t(), %{module => CompiledErlang.info()}) :: t
  def patch_erlang_modules(call_graph, _ir_plt, infos) when infos == %{}, do: call_graph

  def patch_erlang_modules(call_graph, ir_plt, infos) do
    erlang_info_plt = PLT.put(call_graph.erlang_info_plt, Map.to_list(infos))

    # Each task reads its module's info from the PLT: one that captured the infos would copy them all.
    rebuild_modules(
      call_graph,
      Map.keys(infos),
      &build_beam_module(
        call_graph,
        &1,
        PLT.get!(erlang_info_plt, &1),
        beam_module_def(ir_plt, &1)
      )
    )

    call_graph
  end

  @doc """
  Returns the list of manually ported Elixir MFAs that are private in their module.
  """
  @spec private_manually_ported_elixir_mfas :: [mfa]
  def private_manually_ported_elixir_mfas, do: @private_manually_ported_elixir_mfas

  @doc """
  Returns the vertices needed by the dispatch mechanism of the protocol functions
  present among the given call graph vertices: the same-module dispatch helpers
  (e.g. impl_for/1, impl_for!/1, struct_impl_for/1) and their dependencies.
  Protocol function vertices are opaque during the traversal, so consolidated
  dispatch edges don't pull protocol implementations.

  ## Options

    * `:opaque_vertices` - the vertices that are returned when reached, but not walked through.
      Defaults to an empty set.

    * `:server_only_functions` - as in reachable_mfas/5.
  """
  @spec protocol_dispatch_dependency_vertices(Digraph.t(), [vertex], PLT.t() | nil, T.opts()) ::
          [vertex]
  def protocol_dispatch_dependency_vertices(graph, vertices, module_info_plt, opts \\ []) do
    opaque_vertices = opts[:opaque_vertices] || MapSet.new()
    server_only_functions = server_only_functions_opt(opts, module_info_plt)

    helper_entry_vertices =
      protocol_dispatch_helper_entry_vertices(graph, vertices, module_info_plt)

    opaque_vertex? = fn vertex ->
      MapSet.member?(server_only_functions, vertex) or
        protocol_function_mfa?(vertex, module_info_plt)
    end

    Digraph.reachable(graph, helper_entry_vertices,
      opaque_vertex?: opaque_vertex?,
      opaque_vertices: opaque_vertices
    )
  end

  # TODO: include types declared via the client-side MFA whitelisting feature once it exists.
  @doc """
  Returns the set of types that can appear at protocol dispatch in the code
  represented by the given call graph vertices.
  The set includes the built-in protocol dispatch types, the struct modules among
  module vertices, and the modules of __struct__/0 and __struct__/1 MFAs.
  """
  @spec protocol_dispatch_types([vertex], PLT.t() | nil) :: MapSet.t(module)
  def protocol_dispatch_types(vertices, module_info_plt) do
    @built_in_protocol_types
    |> MapSet.new()
    |> put_protocol_dispatch_types(vertices, module_info_plt)
  end

  @doc """
  Returns true when the given vertex is a generated dispatch function that holds metadata rather
  than code the app wrote: `__protocol__/1`, `impl_for/1`, `impl_for!/1` or `struct_impl_for/1` of a
  protocol, or `__impl__/1` of a protocol implementation. What these spell (implementing modules,
  dispatch target types, the protocol itself, option and error keys) names nothing the app's code
  depends on.
  """
  @spec protocol_metadata_mfa?(vertex | nil, PLT.t() | nil) :: boolean
  def protocol_metadata_mfa?({module, function, 1}, module_info_plt)
      when function in [:__protocol__, :impl_for, :impl_for!, :struct_impl_for] do
    flag?(module_info_plt, module, :protocol?)
  end

  def protocol_metadata_mfa?({module, :__impl__, 1}, module_info_plt) do
    flag?(module_info_plt, module, :protocol_implementation?)
  end

  def protocol_metadata_mfa?(_vertex, _module_infos), do: false

  @doc """
  Drops from the graph the modules nothing reaches any more, and returns them: Elixir and Erlang ones.
  After it the graph is the one a build from nothing makes of the same modules.

  Takes what build_chunk_reach/4 returned, and reads the reach build_reach/2 kept, so both must have
  walked the graph since it last changed. The modules kept are the ones those walks would ask for on an
  empty graph: those of the vertices either reached, client and server code apart, that need their
  module built, those of the walks' entries (the runtime's, the pages', the broadcast callers' and the
  chunks'), and the struct types.

  A module that isn't kept loses the edges from its vertices, its place among the graph's modules (see
  `modules/1`) and its entry in the Erlang info PLT, so a later walk that reaches it builds it again. A
  vertex of it stays while kept code calls or names it.

  A vertex without edges stays only when it's that of a function a kept module defines or of one of the
  runtime's entries (see `list_runtime_entry_mfas/0`). Others are left by removed code, which named a
  module or called a function its module lacks. Such a function is dropped too when its only edge is the
  one to its module's undefined function handler (see build_beam_module/4).
  """
  @spec prune(t, chunk_reach) :: [module]
  def prune(call_graph, chunk_reach) do
    %{pid: pid, module_info_plt: module_info_plt, erlang_info_plt: erlang_info_plt} = call_graph

    info_modules = if erlang_info_plt, do: PLT.keys(erlang_info_plt), else: []

    dropped_modules =
      Agent.get_and_update(
        pid,
        fn state ->
          %{graph: graph, modules: modules, reach: reach, undefined_handlers: handlers} = state
          live_modules = list_live_modules(call_graph, reach, chunk_reach)
          live_graph_modules = MapSet.intersection(modules, live_modules)

          live_handlers =
            Map.filter(handlers, fn {module, _exports} -> module in live_modules end)

          new_graph =
            graph
            |> remove_dead_edges(live_modules)
            |> remove_uncalled_functions(live_handlers, module_info_plt, erlang_info_plt)
            |> remove_stray_vertices(live_graph_modules, erlang_info_plt)

          dropped_modules =
            info_modules
            |> MapSet.new()
            |> MapSet.union(modules)
            |> MapSet.difference(live_modules)
            |> MapSet.to_list()

          new_state = %{
            state
            | graph: new_graph,
              modules: live_graph_modules,
              undefined_handlers: live_handlers
          }

          {dropped_modules, new_state}
        end,
        :infinity
      )

    if erlang_info_plt, do: Enum.each(dropped_modules, &PLT.delete(erlang_info_plt, &1))

    # Some of them start at a function of a module that was dropped, and a runtime entry without edges
    # lost its vertex.
    add_non_discoverable_edges(call_graph)

    dropped_modules
  end

  @doc """
  Replaces the graph of the underlying Agent process with the given graph, keeping the modules.
  """
  @spec put_graph(t, Digraph.t()) :: t
  def put_graph(%{pid: pid} = call_graph, graph) do
    update_graph(pid, fn _graph -> graph end)
    call_graph
  end

  @doc """
  Lists MFAs that are reachable from the given call graph vertices with bounded
  protocol dispatch. Protocol function vertices are opaque during the traversal,
  and a protocol implementation is entered only when its target type is in the
  reachable type set: protocol_dispatch_types/1 of the reached vertices merged
  with the given extra types. The traversal iterates until no new implementations
  become reachable, since entered implementation code can make further types and
  protocols reachable. Dispatch helper vertices are retained via
  protocol_dispatch_dependency_vertices/4.
  Unimplemented protocol implementations are excluded.
  These are the semantics for computing what ships to the client for a concrete
  app, whose code bounds the types that can occur at protocol dispatch.

  ## Options

    * `:enter_struct_impls?` - whether the implementations for struct types are entered. With
      `false` only the implementations for the built-in types are, whatever struct types the code
      reaches: the listing of a bundle that carries no struct implementation, since those ship in
      chunks of their own (default: `true`).

    * `:opaque_vertices` - the vertices the traversal reaches but does not walk through. A
      module's vertex carries the edges for what a named module can be asked dynamically (its
      struct functions, an exception's `exception/1` and `message/1`, an Ecto schema's reflection
      functions), and a struct function's default map names the struct's own module: the listing
      of a struct type's chunks, whose entries are the type's own struct functions and an
      exception type's `message/1` already, stops at the type's own vertex, or an Ecto schema's
      chunks would hold the reflection functions of every schema its associations lead to. The
      listings of what ships with implementations stop at the functions that run only on the
      server too (see server_only_mfas/0), or a bundle would hold their server call trees, down to
      the database driver. A `MapSet` of vertices (default: none).

    * `:opaque_protocols` - the protocols whose functions the traversal stops at, entering an
      implementation only once its type is reachable, as described above. The functions of any
      other protocol are followed like ordinary calls, to every implementation, whatever its
      type: the listing of a chunk, whose code is the only code that can dispatch a protocol no
      page, component or runtime code calls, and so carries all of that protocol's
      implementations. `:all` or a `MapSet` of protocol modules (default: `:all`).

    * `:server_only_functions` - the functions a walk of client code never goes past and no listing
      holds, since a call to one raises in the browser (see `Hologram.Compiler.ServerOnlyFunctions`).
      Unlike the ones of server_only_mfas/0, they don't fail the build of a page that reaches one. A
      caller that lists more than once gives the set the call graph holds, so that it's built only once
      (default: the functions listed for the module info PLT).
  """
  @spec reachable_mfas(Digraph.t(), [vertex], MapSet.t(module), PLT.t() | nil, T.opts()) :: [mfa]
  def reachable_mfas(graph, entry_vertices, extra_types, module_info_plt, opts \\ []) do
    state = start_reachable_state(graph, entry_vertices, extra_types, module_info_plt, opts)
    finalize_reachable_mfas(graph, state, module_info_plt)
  end

  @doc """
  Returns the vertex a function has an edge to when it uses the native records of the given Erlang
  module, whose definitions its bundle then needs. It's shaped like an MFA, of a function no module
  defines, and it has no edges of its own.

  A compiled function can name the records of a module that defines none, or that has no BEAM file.
  The vertex is there for such a module too, so that the walk gives the module an entry.
  """
  @spec records_vertex(module) :: mfa
  def records_vertex(module), do: {module, @records_function, 0}

  @doc """
  Returns true when the given MFA is a records vertex (see `records_vertex/1`).
  """
  @spec records_vertex?(mfa) :: boolean
  def records_vertex?({_module, function, arity}),
    do: function == @records_function and arity == 0

  @doc """
  Returns the edges in which the second vertex is either the given module
  or a function from the given module, and the first vertex is a function
  from a different module, or a gated call such a function makes (see `gated_call_vertex/3`).
  """
  @spec remote_incoming_edges(t, module) :: [edge]
  def remote_incoming_edges(call_graph, to_module) do
    call_graph
    |> module_vertices(to_module)
    |> Enum.reduce([], fn vertex, acc ->
      call_graph
      |> incoming_edges(vertex)
      |> Enum.filter(fn
        {{from_module, _fun, _arity}, _target} ->
          from_module != to_module

        {{:gated_call, {from_module, _fun, _arity}, _option_vertex, _to}, _target} ->
          from_module != to_module

        _fallback ->
          false
      end)
      |> Enum.concat(acc)
    end)
  end

  @doc """
  Removes call graph vertices for Elixir functions ported manually. A function that calls one of them
  gets an edge to what its port calls and the runtime doesn't have.

  Benchmark: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/compiler/call_graph/remove_manually_ported_mfas_1/README.md
  """
  @spec remove_manually_ported_mfas(t) :: t
  def remove_manually_ported_mfas(%{pid: pid} = call_graph) do
    update_graph(pid, &remove_ported_vertices/1)
    call_graph
  end

  @doc """
  Removes call graph vertices and edges related to MFAs used by the runtime. Give it the runtime's
  shared MFAs (see `runtime_analysis/1`), the ones pages and chunks leave out.

  A runtime function can make a gated call (see `gated_call_vertex/3`) of a function the runtime
  doesn't have, since none of its own code needs it. A page that does need it calls the runtime
  function, whose edges are removed, so the rule's option vertex gets an edge to the called function.

  The graph's vertex and edge maps are filtered in one pass each. remove_vertices/2 cleans up the
  neighbours of each removed vertex one by one, and the runtime MFAs of a large app are thousands
  of functions called from all over the graph, so it touches the graph many times over: on a graph
  of 160,893 vertices and 613,932 edges with 2,812 runtime MFAs it took 8.8 s, against 0.31 s here.

  Benchmark: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/compiler/call_graph/remove_runtime_mfas!_2/README.md
  """
  @spec remove_runtime_mfas!(t, [mfa]) :: t
  def remove_runtime_mfas!(%{pid: pid} = call_graph, shared_mfas) do
    update_graph(
      pid,
      fn graph ->
        shared_mfas_map_set = MapSet.new(shared_mfas)

        runtime_gated_calls =
          for {from, to} <- FixedOptions.gated_calls(),
              MapSet.member?(shared_mfas_map_set, from),
              rule = FixedOptions.gated_call_rule(from, to),
              gated_call = gated_call_vertex(rule, from, to),
              Digraph.has_vertex?(graph, gated_call) do
            gated_call
          end

        option_edges =
          for {:gated_call, _from, option_vertex, to} <- runtime_gated_calls,
              not MapSet.member?(shared_mfas_map_set, to) do
            {option_vertex, to}
          end

        removed_vertices = MapSet.union(shared_mfas_map_set, MapSet.new(runtime_gated_calls))

        pages_graph = %Digraph{
          vertices: Map.drop(graph.vertices, MapSet.to_list(removed_vertices)),
          outgoing_edges: remove_edges_of_vertices(graph.outgoing_edges, removed_vertices),
          incoming_edges: remove_edges_of_vertices(graph.incoming_edges, removed_vertices)
        }

        Digraph.add_edges(pages_graph, option_edges)
      end
    )

    call_graph
  end

  @doc """
  Removes the vertex from the call graph.
  """
  @spec remove_vertex(t, vertex) :: t
  def remove_vertex(%{pid: pid} = call_graph, vertex) do
    update_graph(pid, &Digraph.remove_vertex(&1, vertex))
    call_graph
  end

  @doc """
  Removes the vertices from the call graph.

  Benchmarks: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/compiler/call_graph/remove_vertices_2/README.md
  """
  @spec remove_vertices(t, [vertex]) :: t
  def remove_vertices(%{pid: pid} = call_graph, vertices) do
    update_graph(pid, &Digraph.remove_vertices(&1, vertices))
    call_graph
  end

  @doc """
  Returns what the runtime JS script of an app carries: its MFAs, sorted, with the client MFAs of
  the components referenced in broadcast caller code, and the struct types that code names.

  The walk enters the protocol implementations for the built-in types and for the struct types the
  runtime's own code names: that code builds such structs on the client, on any page, where nothing
  announces them. An implementation for a struct type only a page's or a server callback's code
  names is not among the MFAs: it ships in a chunk of its own. The struct types the runtime's code
  names are returned, since a protocol the runtime does not call can have an implementation for
  one of them, which is in a chunk like any other.

  The walk stops at a function that runs only on the server, which is not among the MFAs either.

  Most of the MFAs are there only to report errors, so they are split by a second walk, which starts
  only from the entries the client needs without an error and stops at the functions that only build
  error messages (the ones of `Exception` and of Erlang's `*_errors` modules, and the `message/1` and
  the `blame/2` of every exception module). The result has:

    * `:mfas` - all of the runtime's MFAs,
    * `:eager_mfas` - the ones of the second walk,
    * `:error_mfas` - the rest, which only error reporting needs,
    * `:shared_mfas` - the ones pages and chunks leave out: the eager ones, and of the error ones
      the functions that only build error messages. A page that calls any other error MFA ships its
      own copy,
    * `:types` - the struct types the eager code names,
    * `:error_types` - the struct types only the error code names.

  The lists are sorted.

  The walks run inside the call graph's agent, so the graph is not copied out. It cannot raise: it
  is a traversal of the graph and reads of the module info PLT. The analyses PLT it starts is
  started from the agent and stopped there too, before it returns.
  """
  @spec runtime_analysis(t) :: runtime_analysis
  def runtime_analysis(call_graph) do
    %{
      pid: pid,
      module_info_plt: module_info_plt,
      server_only_functions: server_only_functions
    } = call_graph

    read_graph(pid, &runtime_analysis_in_graph(&1, module_info_plt, server_only_functions))
  end

  @doc """
  Returns what the runtime's own dynamic calls open for every page, with what page code can still
  open through the runtime's functions and the runtime's indirect calls (see
  `Hologram.Compiler.DynamicCallGate.runtime_dynamic_calls/4`, which reads the callers' code from
  the given IR PLT). Every page loads the runtime, so what its functions can call, any page can.

  The calls are taken from all of the runtime's MFAs. What is taken in place of what the pages graph
  lost goes by its shared MFAs (see `runtime_analysis/1`), the ones taken out of that graph.

  Called on the graph that still holds the runtime's MFAs: the pages graph has the shared ones and
  their dynamic calls' edges taken out (see remove_runtime_mfas!/2).

  The walk runs inside the call graph's agent, so the graph is not copied out.
  """
  @spec runtime_dynamic_calls(t, runtime_lists, PLT.t()) :: runtime_dynamic_calls
  def runtime_dynamic_calls(call_graph, runtime_lists, ir_plt) do
    read_graph(call_graph.pid, fn graph ->
      DynamicCallGate.runtime_dynamic_calls(
        graph,
        runtime_lists,
        ir_plt,
        call_graph.pausable_execution?
      )
    end)
  end

  @doc """
  Returns the server callback analysis of each given templatable module: the
  protocol dispatch types that can appear in its server-executed code (code
  reachable from its init/3 and command/3 callbacks) and the component modules
  referenced in its server-executed code.
  Templatables are analyzed sequentially, since spawning a task per templatable
  would copy the whole graph into each task process, which costs far more than
  the traversals themselves.
  The traversals stop at OTP vertices (see `otp_vertex/1`), so what only the callbacks of a server
  the code names use is in neither.

  Benchmark: https://github.com/bartblast/hologram/blob/master/benchmarks/elixir/compiler/call_graph/server_callback_analysis_by_templatable_3/README.md
  """
  @spec server_callback_analysis_by_templatable(Digraph.t(), [module], PLT.t() | nil) ::
          %{module => server_callback_analysis}
  def server_callback_analysis_by_templatable(graph, templatables, module_info_plt) do
    Map.new(templatables, fn templatable ->
      # One traversal feeds both the dispatch types and the referenced components.
      server_vertices =
        Digraph.reachable(
          graph,
          [{templatable, :command, 3}, {templatable, :init, 3}],
          opaque_vertex?: &server_opaque_vertex?(&1, module_info_plt)
        )

      analysis = %{
        dispatch_types: protocol_dispatch_types(server_vertices, module_info_plt),
        server_referenced_components:
          extract_component_module_vertices(server_vertices, module_info_plt)
      }

      {templatable, analysis}
    end)
  end

  @doc false
  @spec server_only_mfas :: [mfa]
  def server_only_mfas, do: @server_only_mfas

  @doc """
  Returns every function whose call raises the server-only error in the browser: the ones of
  `server_only_mfas/0` and the graph's own (see `Hologram.Compiler.ServerOnlyFunctions`).
  """
  @spec server_only_mfas(t) :: MapSet.t(mfa)
  def server_only_mfas(%CallGraph{server_only_functions: server_only_functions}) do
    @server_only_mfas
    |> MapSet.new()
    |> MapSet.union(server_only_functions)
  end

  @doc """
  Returns the vertex that leads to what OTP calls on the given Elixir module when code starts a server
  with it, makes a running one switch to it or hands `:sys` a system message with it, like a special
  process does: every export that can be an OTP callback, whether the module declares an OTP behaviour or
  not, with the same exceptions as in `otp_vertex/1` (see
  `Hologram.Compiler.OtpBehaviours.server_callbacks/2`).
  It's shaped like an MFA, of a function no module defines.

  Only a function that names the module in such a place has an edge to it (see
  `Hologram.Compiler.OtpBehaviours.callback_module_functions/0` and
  `Hologram.Compiler.OtpBehaviours.switch_tuples/0`). It isn't the module's OTP vertex (see
  `otp_vertex/1`), since that one is also reached from code that only lists the module where a
  supervisor's child can be written, like a plug in a list, which would then bring its `init/1`.

  The walks treat it like an OTP vertex, and `otp_vertex?/1` is true for it. The graph has its edges only
  with pausable execution on.
  """
  @spec server_vertex(module) :: mfa
  def server_vertex(module), do: {module, @otp_function, 1}

  @doc """
  Returns sorted call graph edges.
  """
  @spec sorted_edges(t) :: [edge]
  def sorted_edges(%{pid: pid}) do
    read_graph(pid, &Digraph.sorted_edges/1)
  end

  @doc """
  Returns sorted call graph vertices.
  """
  @spec sorted_vertices(t) :: [vertex]
  def sorted_vertices(%{pid: pid}) do
    read_graph(pid, &Digraph.sorted_vertices/1)
  end

  @doc """
  Starts a new call graph agent.

  ## Options

    * `:erlang_info_plt` - the PLT of the infos of the modules built into the graph, Erlang and
      Elixir ones (see `Hologram.Compiler.CompiledErlang.info/3`); defaults to none, under which the
      graph isn't grown by Erlang modules.
    * `:erlang_js_dir` - the dir of the hand-ported Erlang functions the infos are built with;
      needed with `:erlang_info_plt`.
    * `:graph` - the initial `Digraph` to seed the agent with; defaults to an empty graph.
    * `:module_info_plt` - the module info PLT (see `Hologram.Compiler.build_module_info_plt!/3`)
      the graph answers module questions from; defaults to none, under which every module fact is false.
    * `:modules` - the modules whose definitions the graph holds (see `modules/1`); defaults to none.
    * `:reach` - what the walk of `build_reach/2` reached on the graph; defaults to nothing.
    * `:server_only_functions` - the functions that only the server can run; defaults to the ones
      listed for the module info PLT (see `Hologram.Compiler.ServerOnlyFunctions.list/1`).
    * `:supervisor` - a `DynamicSupervisor` to start the agent under as a `:temporary` child;
      when omitted the agent is linked to the calling process.
    * `:undefined_handlers` - the exports of each module the graph holds that has an undefined function
      handler, as a `MapSet` by module; defaults to none.
  """
  @spec start(T.opts()) :: t
  def start(opts \\ []) do
    state = %{
      graph: opts[:graph] || Digraph.new(),
      modules: opts[:modules] || MapSet.new(),
      reach: opts[:reach] || empty_reach(),
      undefined_handlers: opts[:undefined_handlers] || %{}
    }

    {:ok, pid} =
      case opts[:supervisor] do
        nil ->
          Agent.start_link(fn -> state end)

        sup ->
          child_spec = %{
            id: :call_graph,
            restart: :temporary,
            start: {Agent, :start_link, [fn -> state end]}
          }

          DynamicSupervisor.start_child(sup, child_spec)
      end

    %CallGraph{
      pid: pid,
      module_info_plt: opts[:module_info_plt],
      erlang_info_plt: opts[:erlang_info_plt],
      erlang_js_dir: opts[:erlang_js_dir],
      pausable_execution?: Hologram.pausable_execution?(),
      server_only_functions:
        opts[:server_only_functions] || ServerOnlyFunctions.list(opts[:module_info_plt])
    }
  end

  @doc """
  Returns the vertex that a function has an edge to when it starts a server with the given module, makes
  a running one switch to it or hands `:sys` a system message with it: the module's server vertex (see
  `server_vertex/1`), or its OTP vertex (see `otp_vertex/1`) when it's an Erlang module.
  """
  @spec started_vertex(module) :: mfa
  def started_vertex(module) do
    if Reflection.alias?(module), do: server_vertex(module), else: otp_vertex(module)
  end

  @doc """
  Stops the call graph agent.
  """
  @spec stop(t) :: :ok
  def stop(%{pid: pid}) do
    Agent.stop(pid)
  end

  @doc """
  Makes the gated calls (see `gated_call_vertex/3`) of the given option rules count as plain ones in the
  graph the pages are listed on, the one without the runtime's MFAs (see `remove_runtime_mfas!/2`).

  A page can hold a guarded function that calls into the runtime, which makes the gated call but lacks
  the function it calls. The guarded function gets an edge to that function then.
  """
  @spec turn_off_option_rules(t, Enumerable.t(FixedOptions.rule())) :: t
  def turn_off_option_rules(%{pid: pid} = call_graph, rules) do
    update_graph(pid, fn graph ->
      runtime_call_edges =
        for rule <- rules,
            {_option_vertex, to} <- Digraph.outgoing_edges(graph, option_vertex(rule)),
            from <- FixedOptions.guarded_functions(rule),
            Digraph.has_vertex?(graph, from) do
          {from, to}
        end

      Digraph.add_edges(graph, plain_gated_call_edges(graph, rules) ++ runtime_call_edges)
    end)

    call_graph
  end

  @doc """
  Returns the module the given vertex belongs to: the module of an MFA, the module a module vertex
  is, and the module of the function a dynamic, a gated or an indirect call was found in.
  """
  @spec vertex_module(vertex) :: module
  def vertex_module({:dynamic_call, {module, _function, _arity}, _name, _arity_2, _kind}),
    do: module

  def vertex_module({:gated_call, {module, _function, _arity}, _option_vertex, _to}), do: module

  def vertex_module({:indirect_call, {module, _function, _arity}, _target, _arg_kinds}),
    do: module

  def vertex_module({module, _function, _arity}), do: module
  def vertex_module(module), do: module

  @doc """
  Returns call graph vertices.
  """
  @spec vertices(t) :: [vertex]
  def vertices(%{pid: pid}) do
    read_graph(pid, &Digraph.vertices/1)
  end

  @doc """
  Returns the list of ported MFAs, Erlang and Elixir ones, that wait for a promise. Each is a JS
  function that returns a promise of a term (see `Interpreter.defineWaitingPort()`), and only code
  that runs as a process can call it.
  """
  @spec waiting_ported_mfas :: [mfa]
  def waiting_ported_mfas, do: @waiting_ported_mfas

  @doc """
  Runs the function with a reader of the call graph's current graph, shared with every process
  through :persistent_term: the graph is copied out of the Agent once, each call of the reader
  returns it without copying, and it is released when the function returns or raises. The graph
  is the one at the time of the call; edits made to the call graph meanwhile are not seen.

  Pass the reader, not the graph, into the tasks that need it: a closure that captures the graph
  copies it into every task it starts, and the reader captures only the key.
  """
  @spec with_shared_graph(t, ((-> Digraph.t()) -> result)) :: result when result: term
  def with_shared_graph(call_graph, fun),
    do: with_shared_graph(call_graph, &Function.identity/1, fun)

  @doc """
  Same as `with_shared_graph/2`, for the graph the given function makes of the call graph's one, which
  stays as it is.
  """
  @spec with_shared_graph(t, (Digraph.t() -> Digraph.t()), ((-> Digraph.t()) -> result)) :: result
        when result: term
  def with_shared_graph(%{pid: pid}, change_graph, fun) do
    key = {__MODULE__, make_ref()}

    # The put runs in the Agent, so the graph goes from the Agent's heap straight into the
    # shared area, and the caller never holds a copy.
    read_graph(pid, &:persistent_term.put(key, change_graph.(&1)))

    try do
      fun.(fn -> :persistent_term.get(key) end)
    after
      :persistent_term.erase(key)
    end
  end

  # The functions with an edge to each rule's by-name vertex, by rule.
  defp by_name_callers(graph) do
    Map.new(FixedOptions.rules(), fn rule ->
      callers =
        graph
        |> Digraph.incoming_edges(option_by_name_vertex(rule))
        |> MapSet.new(fn {caller, _by_name_vertex} -> caller end)

      {rule, callers}
    end)
  end

  # Puts a dump's state into the agent and its Erlang infos into the Erlang info PLT, if any.
  defp load_state(%{pid: pid, erlang_info_plt: erlang_info_plt}, state, erlang_infos) do
    Agent.update(pid, fn _state -> state end, :infinity)
    if erlang_info_plt, do: PLT.put(erlang_info_plt, Map.to_list(erlang_infos))

    :ok
  end

  # The reflection functions (see Hologram.Compiler.DynamicCallSites) of the types that can appear
  # at protocol dispatch on the page, the ones its client code names and the ones its templatables'
  # server callbacks name: a type's __changeset__/0 and __schema__/1,2 when it is an Ecto schema,
  # which is the kind of type that defines them, and only the functions the gate opens for the page's
  # own client code and the runtime's (see Hologram.Compiler.DynamicCallGate). A named call of a
  # reflection function reaches it through an ordinary edge and needs none of this.
  # TODO: the server callbacks' types are every module they name, which is more than the types
  # whose values reach the client. A narrower set would list fewer functions.
  defp add_reflection_mfas(page_mfas, types, open_functions, module_info_plt) do
    added_mfas =
      for type <- types,
          flag?(module_info_plt, type, :ecto_schema?),
          {name, arity} <- open_functions do
        {type, name, arity}
      end

    page_mfas ++ added_mfas
  end

  # The edges that stand for a call: a plain one, or the two of a gated call (see
  # gated_call_vertex/3).
  defp call_edges(from_vertex, to_vertex) do
    case FixedOptions.gated_call_rule(from_vertex, to_vertex) do
      nil ->
        [{from_vertex, to_vertex}]

      rule ->
        gated_call = gated_call_vertex(rule, from_vertex, to_vertex)
        [{from_vertex, gated_call}, {gated_call, to_vertex}]
    end
  end

  # The edges of the module's compiled functions to what their calls in the info target. A protocol
  # module's functions get none to the callback call vertex: they dispatch with a remote call on the
  # implementation module, but their edges to the implementations already lead to the ones that call
  # callbacks.
  defp beam_call_edges(call_graph, module, info, protocol?) do
    own_records_targets = if info.records?, do: [records_vertex(module)], else: []

    Enum.flat_map(info.compiled, fn {{function, arity}, calls} ->
      from_vertex = {module, function, arity}
      names_modules? = names_modules?(from_vertex, call_graph.module_info_plt)
      call_targets = Enum.flat_map(calls, &erlang_call_targets(&1, module, names_modules?))

      for target <- own_records_targets ++ call_targets,
          not (protocol? and target == @callback_call_vertex),
          edge <- call_edges(from_vertex, target) do
        edge
      end
    end)
  end

  # The edges to the functions called in the params and the guards of the module's compiled functions,
  # which the clause heads rendered for error reports call (see build_beam_module/4). In a param only a
  # bitstring segment's size can hold a call. The compiled code has most of those calls too, but not
  # the ones erlc folds away, like tuple_size({size}).
  defp beam_clause_head_edges(_module, _info, nil), do: []

  defp beam_clause_head_edges(module, info, module_def) do
    if Hologram.client_stacktraces?() do
      for %IR.FunctionDefinition{name: name, arity: arity, clause: clause} <-
            module_def.body.expressions,
          Map.has_key?(info.compiled, {name, arity}),
          callee <- list_remote_calls([clause.params, clause.guards]),
          uniq: true do
        {{module, name, arity}, callee}
      end
    else
      []
    end
  end

  # The edges to what the IR of the module's functions shows and their compiled code may not: their
  # dynamic and indirect calls, the children they give a supervisor, and the functions named by their
  # calls of the functions in Hologram.Compiler.MFARunners, like a spawn, with the ones those run in
  # turn. A function that isn't compiled only raises on the client, so it gets no edge to a child or to
  # a function it names.
  defp beam_ir_edges(_call_graph, _module, _info, nil, _protocol?), do: []

  defp beam_ir_edges(call_graph, module, info, module_def, protocol?) do
    function_defs = for %IR.FunctionDefinition{} = expr <- module_def.body.expressions, do: expr
    ir_callers = ir_local_callers(function_defs)

    for %IR.FunctionDefinition{name: name, arity: arity, clause: clause} <- function_defs,
        mfa = {module, name, arity},
        tracked_calls = tracked_call_vertices(call_graph, mfa, clause, protocol?),
        named_targets =
          clause
          |> DynamicCallSites.list_named_targets()
          |> Enum.flat_map(&erlang_call_targets(&1, module, true)),
        targets = child_vertices(call_graph, mfa, clause) ++ named_targets,
        tracked_calls != [] or targets != [],
        {host_function, host_arity} = host <- beam_ir_hosts({name, arity}, info, ir_callers),
        host_targets = if(Map.has_key?(info.compiled, host), do: targets, else: []),
        vertex <- tracked_calls ++ host_targets,
        uniq: true do
      {{module, host_function, host_arity}, vertex}
    end
  end

  # The functions of the module's BEAM file that run the code of the given IR function: the function
  # itself when the BEAM file has it, and every caller erlc inlined it into, found through the IR's
  # local calls: a caller whose compiled code has no local call of it. A caller that erlc inlined
  # away too is followed to its own callers. Each IR function is followed once per search, so that
  # the search ends and callers shared by several branches aren't walked again. A caller that calls
  # it only from a closure, or that isn't compiled, is taken too: that adds nothing to a reach, since
  # the closure's edge leads to the function anyway and a function that isn't compiled gets only its
  # dynamic and indirect calls, which lead to no function.
  defp beam_ir_hosts(function, info, ir_callers) do
    beam_ir_hosts([function], info, ir_callers, MapSet.new([function]), [])
  end

  defp beam_ir_hosts([], _info, _ir_callers, _visited, hosts), do: hosts

  defp beam_ir_hosts([function | functions], info, ir_callers, visited, hosts) do
    hosts = if beam_function?(info, function), do: [function | hosts], else: hosts

    callers =
      ir_callers
      |> Map.get(function, [])
      |> Enum.uniq()
      |> Enum.reject(&(MapSet.member?(visited, &1) or beam_local_call?(info, &1, function)))

    visited = Enum.into(callers, visited)

    beam_ir_hosts(callers ++ functions, info, ir_callers, visited, hosts)
  end

  # Whether the module's BEAM file defines the function, compiled or not.
  defp beam_function?(info, function) do
    Map.has_key?(info.compiled, function) or MapSet.member?(info.skipped, function)
  end

  # Whether the caller's compiled code calls the function with a local call.
  defp beam_local_call?(info, caller, function) do
    case Map.fetch(info.compiled, caller) do
      {:ok, calls} -> MapSet.member?(calls, {:local, function})
      :error -> false
    end
  end

  defp build_elixir_beam_module(call_graph, module, info, module_def) do
    protocol? = module_flag?(call_graph, module, :protocol?)

    built? = not CompiledErlang.missing?(info) and not CompiledErlang.unlisted?(info)

    kind_edges = if built?, do: list_module_kind_edges(call_graph, module, info), else: []

    function_vertices =
      for {function, arity} <- Map.keys(info.compiled), do: {module, function, arity}

    # No code calls these, so the ones the module lacks get their edge to its undefined function handler
    # only through a vertex added here.
    callback_vertices =
      if CompiledErlang.undefined_handler_exports(info),
        do: framework_callback_vertices(module, call_graph.module_info_plt),
        else: []

    callback_edges =
      if call_graph.pausable_execution?,
        do: otp_callback_edges(server_vertex(module), info.otp_callbacks),
        else: []

    edges =
      kind_edges ++
        beam_call_edges(call_graph, module, info, protocol?) ++
        beam_clause_head_edges(module, info, module_def) ++
        beam_ir_edges(call_graph, module, info, module_def, protocol?) ++ callback_edges

    # Taken out first: the function is copied to the agent with what it holds.
    handler_exports = CompiledErlang.undefined_handler_exports(info)

    # One message with everything, since each change waits for the agent.
    Agent.update(
      call_graph.pid,
      fn state ->
        graph = Digraph.add_vertices(state.graph, function_vertices ++ callback_vertices)
        modules = if built?, do: MapSet.put(state.modules, module), else: state.modules

        put_module_edges(
          %{state | graph: graph, modules: modules},
          module,
          edges,
          handler_exports
        )
      end,
      :infinity
    )

    call_graph
  end

  # The MFAs list_page_mfas/5 lists, from the walk of the page and the MFAs its page state reaches. The
  # gate judges the page by its own reach. An implementation for a struct type or an exception's
  # message/1 that the runtime calls is not in it: a reflection function such code calls ships in the
  # schemas' chunks alone (see add_chunk_reflection_mfas/6).
  defp bundled_page_mfas(graph, page_module, walk, page_mfas, module_info_plt, gate) do
    %{page_state: page_state} = walk
    entries = list_page_entry_mfas(page_module, module_info_plt)

    # The page reaches a server-only function, but its code never runs in the browser, so what it passes
    # to a function it calls opens nothing.
    running_vertices =
      MapSet.difference(page_state.reached_vertices, page_state.server_only_functions)

    open_reflection_functions =
      DynamicCallGate.open_functions(graph, running_vertices, entries, gate)

    page_mfas
    |> reject_hex_mfas()
    |> add_reflection_mfas(page_state.types, open_reflection_functions, module_info_plt)
    # A struct type's struct functions live in its chunks alone, whichever edge reached them here: a
    # struct the page's client code builds, or a struct module it names.
    |> Enum.reject(&struct_function?(&1, module_info_plt))
    |> Enum.uniq()
    |> Enum.sort()
  end

  # The vertices of the children the function gives a supervisor and of the modules it starts servers
  # with, makes running ones switch to or hands sys a system message with (see
  # Hologram.Compiler.OtpChildren), only with pausable execution on, and none for a function that only
  # lists a protocol's metadata.
  defp child_vertices(call_graph, mfa, clause) do
    if call_graph.pausable_execution? and
         not protocol_metadata_mfa?(mfa, call_graph.module_info_plt),
       do: OtpChildren.list(clause),
       else: []
  end

  # Whether a vertex client code reached has its edges only once its module is built (see
  # needs_module?/3). The walk never goes past a server-only function, so that one needs nothing.
  defp client_needs_module?(vertex, module_info_plt, pausable_execution?, server_only_functions) do
    needs_module?(vertex, module_info_plt, pausable_execution?) and
      not MapSet.member?(server_only_functions, vertex)
  end

  defp chunk_key_type({_callback, type}), do: type
  defp chunk_key_type(type), do: type

  # The struct types a page's client code names, from the state of its walk (see
  # list_page_reach/5).
  defp chunk_types(client_state) do
    client_state.types
    |> MapSet.difference(MapSet.new(@built_in_protocol_types))
    |> Enum.sort()
  end

  # The broadcast callers' functions that call a broadcast function, which broadcast_caller_analysis/2
  # walks from.
  defp broadcast_caller_entries(graph, module_info_plt) do
    for broadcast_mfa <- Reflection.broadcast_mfas(),
        {caller_vertex, _broadcast_mfa} <- Digraph.incoming_edges(graph, broadcast_mfa),
        flag?(module_info_plt, vertex_module(caller_vertex), :broadcast_caller?),
        uniq: true do
      caller_vertex
    end
  end

  # What the callers of the functions that broadcast actions reach. Protocol function vertices are
  # opaque, so code referenced only in an implementation doesn't count, and so are OTP vertices, so
  # neither does code referenced only in the callbacks of a server.
  defp broadcast_vertices(graph, module_info_plt) do
    caller_vertices =
      for broadcast_mfa <- Reflection.broadcast_mfas(),
          {caller_vertex, _broadcast_mfa} <- Digraph.incoming_edges(graph, broadcast_mfa) do
        caller_vertex
      end

    Digraph.reachable(graph, caller_vertices,
      opaque_vertex?: &server_opaque_vertex?(&1, module_info_plt)
    )
  end

  # Walks a round from the given entries of the struct types and the exception callbacks (see
  # list_chunk_entries/2 and list_chunk_callback_entries/1), builds the modules it asks for, and goes on
  # until a round asks for none. Returns the modules built and what the last round reached.
  defp build_chunk_reach_rounds(
         call_graph,
         entries_by_key,
         client_protocols,
         build_modules,
         built_modules
       ) do
    %{
      pid: pid,
      module_info_plt: module_info_plt,
      erlang_info_plt: erlang_info_plt,
      pausable_execution?: pausable_execution?,
      server_only_functions: server_only_functions
    } = call_graph

    {frontier_modules, reach} =
      Agent.get(
        pid,
        &walk_chunk_reach(
          &1,
          entries_by_key,
          client_protocols,
          server_only_functions,
          module_info_plt,
          erlang_info_plt,
          pausable_execution?
        ),
        :infinity
      )

    if frontier_modules == [] do
      {built_modules, reach}
    else
      build_modules.(frontier_modules)

      build_chunk_reach_rounds(
        call_graph,
        entries_by_key,
        client_protocols,
        build_modules,
        built_modules ++ frontier_modules
      )
    end
  end

  # Walks a round, builds the modules it asks for, and goes on until a round asks for none.
  defp build_reach_rounds(call_graph, entries, build_modules, built_modules) do
    %{
      pid: pid,
      module_info_plt: module_info_plt,
      erlang_info_plt: erlang_info_plt,
      pausable_execution?: pausable_execution?,
      server_only_functions: server_only_functions
    } = call_graph

    {frontier_modules, next_entries} =
      Agent.get_and_update(
        pid,
        &walk_reach(
          &1,
          entries,
          server_only_functions,
          module_info_plt,
          erlang_info_plt,
          pausable_execution?
        ),
        :infinity
      )

    if frontier_modules == [] do
      built_modules
    else
      build_modules.(frontier_modules)

      build_reach_rounds(
        call_graph,
        next_entries,
        build_modules,
        built_modules ++ frontier_modules
      )
    end
  end

  # The functions a built module gives a vertex of their own, as the keys of a map: the compiled ones of
  # its info. A call graph with no Erlang info PLT doesn't know them.
  defp defined_functions(_module, nil), do: :unknown

  defp defined_functions(module, erlang_info_plt), do: PLT.get!(erlang_info_plt, module).compiled

  # Whether a built module gives itself the vertex even without edges: that of a function it defines
  # (see defined_functions/2). Its own vertex is in the graph only through an edge.
  defp defined_vertex?({_module, _function, _arity}, :unknown), do: true

  defp defined_vertex?({_module, function, arity}, defined_functions),
    do: Map.has_key?(defined_functions, {function, arity})

  defp defined_vertex?(_vertex, _defined_functions), do: false

  defp empty_reach do
    %{
      pending_gated_calls: MapSet.new(),
      pending_impl_candidates: [],
      reached_vertices: MapSet.new(),
      server_vertices: MapSet.new(),
      templatables: MapSet.new(),
      types: MapSet.new(@built_in_protocol_types)
    }
  end

  # The vertices a compiled function of the given Erlang module has an edge to for one of the calls
  # its info lists. Only an Erlang module is compiled with its native records, so the records of an
  # Elixir-named one get no vertex.
  # names_modules? says whether the calling function's alias atoms count (see names_modules?/2).
  defp erlang_call_targets({:local, {function, arity}}, module, _names_modules?),
    do: [{module, function, arity}]

  defp erlang_call_targets(:callback, _module, _names_modules?), do: [@callback_call_vertex]

  defp erlang_call_targets({:records, records_module}, _module, _names_modules?) do
    if Reflection.alias?(records_module), do: [], else: [records_vertex(records_module)]
  end

  defp erlang_call_targets({:module, named_module}, _module, true), do: [named_module]

  defp erlang_call_targets({:module, _named_module}, _module, false), do: []

  defp erlang_call_targets({:otp, server_module}, _module, _names_modules?),
    do: [started_vertex(server_module)]

  # The runtime runs these in place of a function or a fun without code (see
  # Hologram.Compiler.Bytecode.ErrorHandlers).
  defp erlang_call_targets({:error_handler, handler}, _module, _names_modules?),
    do: [{handler, :undefined_function, 3}, {handler, :undefined_lambda, 3}]

  defp erlang_call_targets({kind, _rule} = sign, _module, _names_modules?)
       when kind in [:option, :option_by_name],
       do: [option_sign_vertex(sign)]

  # The file is_loaded/1 gives depends on erlang:pre_loaded/0, whose names are in the code table's
  # script (see Hologram.Compiler.list_code_scripts/1).
  defp erlang_call_targets({server, :is_loaded, 1} = mfa, from_module, _names_modules?)
       when server in [:code, :code_server] and
              from_module not in @modules_without_loaded_file_edge,
       do: [mfa, {:erlang, :pre_loaded, 0}]

  defp erlang_call_targets({_module, _function, _arity} = mfa, _from_module, _names_modules?),
    do: [mfa]

  # The edges the given vertices need to undefined function handlers: one for each function that a module
  # with such a handler doesn't export, by the given exports of those modules.
  defp handler_edges(_vertices, handlers) when handlers == %{}, do: []

  defp handler_edges(vertices, handlers) do
    for {module, function, arity} = vertex <- vertices,
        is_map_key(handlers, module),
        not MapSet.member?(handlers[module], {function, arity}),
        not otp_vertex?(vertex),
        not records_vertex?(vertex) do
      {vertex, handler_vertex(module)}
    end
  end

  defp handler_vertex(module), do: {module, :"$handle_undefined_function", 2}

  # Whether the alias atoms a compiled function names give it edges to those modules. A protocol
  # metadata function names what dispatch needs, and the reflection functions every module gets
  # list the module's own facts, like its struct's defaults, not modules its code uses.
  defp names_modules?({_module, function, arity}, _module_info_plt)
       when {function, arity} in [__info__: 1, module_info: 0, module_info: 1, behaviour_info: 1],
       do: false

  defp names_modules?(vertex, module_info_plt),
    do: !protocol_metadata_mfa?(vertex, module_info_plt)

  # Whether the vertex is a function that only builds error messages. Exception.format_stacktrace/1 is
  # ported by hand, and page code can call it without an error.
  defp error_function?({Exception, :format_stacktrace, 1}, _module_info_plt), do: false

  defp error_function?({module, _function, _arity}, _module_info_plt)
       when module in @error_modules,
       do: true

  defp error_function?({module, function, arity}, module_info_plt)
       when {function, arity} in [blame: 2, message: 1] do
    flag?(module_info_plt, module, :exception?)
  end

  defp error_function?(_vertex, _module_info_plt), do: false

  # A page with statuses is an error page and a page with a route is not. A page the PLT has neither
  # for is asked.
  defp error_page?(page_module, module_info_plt) do
    cond do
      fact(module_info_plt, page_module, :error_statuses) -> true
      fact(module_info_plt, page_module, :route) -> false
      true -> Reflection.error_page?(page_module)
    end
  end

  # The callers of Exception.message/1 that are neither the runtime's shared MFAs nor among the given
  # server-only functions, whose code never runs in the browser.
  defp exception_message_callers(graph, shared_mfas, server_only_functions) do
    shared = MapSet.new(shared_mfas)

    for {caller, _callee} <- Digraph.incoming_edges(graph, {Exception, :message, 1}),
        not MapSet.member?(shared, caller),
        not MapSet.member?(server_only_functions, caller) do
      caller
    end
  end

  # The message/1 of each exception among the given types, when the graph holds it.
  defp exception_message_vertices(graph, types, module_info_plt) do
    for type <- types,
        flag?(module_info_plt, type, :exception?),
        vertex = {type, :message, 1},
        Digraph.has_vertex?(graph, vertex) do
      vertex
    end
  end

  # An Elixir-named module exists when the module info PLT has an entry for it (one ETS lookup);
  # an Erlang-named one is asked the usual way.
  defp existing_module?(module, module_info_plt) do
    if Reflection.alias?(module) do
      module_info_plt != nil and PLT.member?(module_info_plt, module)
    else
      Reflection.module?(module)
    end
  end

  # Enters the message/1 of each exception among the state's types, which the runtime's
  # Exception.message/1 calls on the struct's module, then what that reached, for all pages together,
  # until no new exception turns up.
  defp expand_exception_state_of_all_pages(graph, state, module_info_plt) do
    new_vertices =
      graph
      |> exception_message_vertices(state.types, module_info_plt)
      |> Enum.reject(&MapSet.member?(state.reached_vertices, &1))

    if new_vertices == [] do
      state
    else
      new_state = resume_walk_of_all_pages(graph, state, new_vertices, module_info_plt)
      expand_exception_state_of_all_pages(graph, new_state, module_info_plt)
    end
  end

  # Takes in the components the implementations entered reached (see list_page_impl_mfas/6): what
  # their server callbacks name and reference, which can open further implementations, until no new
  # component turns up.
  defp expand_impl_state(graph, state, templatables, analyses, module_info_plt) do
    new_components =
      state.reached_vertices
      |> Enum.filter(&is_tuple/1)
      |> extract_uniq_components(module_info_plt)
      |> Kernel.--(templatables)

    if new_components == [] do
      state
    else
      {expanded_state, expanded_templatables} =
        expand_reachable_state_with_server_referenced_components(
          graph,
          state,
          templatables ++ new_components,
          analyses,
          module_info_plt
        )

      server_types =
        server_dispatch_types(graph, expanded_templatables, analyses, module_info_plt)

      graph
      |> expand_reachable_state_with_types(expanded_state, server_types, module_info_plt)
      |> then(&expand_impl_state(graph, &1, expanded_templatables, analyses, module_info_plt))
    end
  end

  # Walks from the given client entries with the rules of expand_reachable_state/4 and from the server
  # ones as the listings walk server code (see server_opaque_vertex?/2), then from what the listings add
  # to what that reached: the implementations for the struct types the server code names, the dispatch
  # helpers of the protocol functions the client code reached, and the module vertex (as client code),
  # the server callbacks and the middlewares of each component reached for the first time, by either
  # code. Returns the grown reach and the entries of each kind that are not vertices of the graph (a
  # function of a module not built yet, or one no module defines).
  defp expand_reach(graph, reach, entries, module_info_plt) do
    client_reach = expand_reachable_state(graph, reach, entries.client, module_info_plt)

    new_server_vertices =
      Digraph.reachable(graph, entries.server,
        opaque_vertex?: &server_opaque_vertex?(&1, module_info_plt),
        visited_vertices: reach.server_vertices
      )

    server_types = protocol_dispatch_types(new_server_vertices, module_info_plt)

    expanded_reach =
      expand_reachable_state_with_types(graph, client_reach, server_types, module_info_plt)

    new_client_vertices =
      expanded_reach.reached_vertices
      |> MapSet.difference(reach.reached_vertices)
      |> MapSet.to_list()

    new_templatables =
      new_client_vertices
      |> Enum.concat(new_server_vertices)
      |> extract_uniq_components(module_info_plt)
      |> Enum.reject(&MapSet.member?(reach.templatables, &1))

    new_reach = %{
      expanded_reach
      | pending_impl_candidates: Enum.uniq(expanded_reach.pending_impl_candidates),
        server_vertices: MapSet.union(reach.server_vertices, MapSet.new(new_server_vertices)),
        templatables: MapSet.union(reach.templatables, MapSet.new(new_templatables))
    }

    missing_entries =
      Map.new(entries, fn {kind, vertices} ->
        {kind, Enum.reject(vertices, &Digraph.has_vertex?(graph, &1))}
      end)

    # A component's module vertex carries the edges to its client functions.
    more_client_entries =
      graph
      |> protocol_dispatch_helper_entry_vertices(new_client_vertices, module_info_plt)
      |> Enum.concat(new_templatables)
      |> Enum.reject(&MapSet.member?(new_reach.reached_vertices, &1))
      |> Enum.uniq()

    more_server_entries =
      new_templatables
      |> Enum.flat_map(&server_entries/1)
      |> Enum.reject(&MapSet.member?(new_reach.server_vertices, &1))

    if more_client_entries == [] and more_server_entries == [] do
      {new_reach, missing_entries}
    else
      more_entries = %{client: more_client_entries, server: more_server_entries}

      {final_reach, more_missing_entries} =
        expand_reach(graph, new_reach, more_entries, module_info_plt)

      {final_reach, merge_entries(missing_entries, more_missing_entries)}
    end
  end

  # Runs protocol-aware reachability rounds until no new implementations become
  # reachable. Each round traverses only vertices not yet in the state, extends the
  # dispatch types only from the newly reached vertices, and evaluates only the new
  # implementation candidates plus the pending ones against the grown type set.
  # A gated call is followed only once its option vertex is reached (see follow_calls/5).
  #
  # A state can name the vertices and the protocols whose functions the walk stops at (see the
  # `:opaque_vertices` and `:opaque_protocols` options of reachable_mfas/5). One that names none stops
  # at no vertex and at every protocol's functions. Every state names the server-only functions (see the
  # `:server_only_functions` option there), which the walk stops at too. The reach build_reach/2 keeps
  # holds none of the three, since a dump can hold it: walk_reach/6 names them for the walk only.
  defp expand_reachable_state(
         graph,
         %{server_only_functions: server_only_functions} = state,
         entry_vertices,
         module_info_plt
       ) do
    opaque_vertices = Map.get(state, :opaque_vertices, MapSet.new())
    opaque_protocols = Map.get(state, :opaque_protocols, :all)

    opaque_protocol_function? =
      &opaque_protocol_function_mfa?(&1, opaque_protocols, module_info_plt)

    opaque_vertex? = fn vertex ->
      MapSet.member?(server_only_functions, vertex) or MapSet.member?(opaque_vertices, vertex) or
        opaque_protocol_function?.(vertex)
    end

    {new_vertices, reached_vertices, pending_gated_calls} =
      follow_calls(
        graph,
        entry_vertices,
        opaque_vertex?,
        state.reached_vertices,
        state.pending_gated_calls
      )

    types = put_protocol_dispatch_types(state.types, new_vertices, module_info_plt)

    # An implementation of a protocol the walk does not stop at was reached through the protocol's
    # function already, so only the functions it stops at give candidates.
    pending_impl_candidates =
      extract_impl_candidates(graph, Enum.filter(new_vertices, opaque_protocol_function?)) ++
        state.pending_impl_candidates

    new_state = %{
      state
      | reached_vertices: reached_vertices,
        types: types,
        pending_gated_calls: pending_gated_calls,
        pending_impl_candidates: pending_impl_candidates
    }

    promote_pending_impl_candidates(graph, new_state, module_info_plt)
  end

  # A component module referenced in server-executed code can reach the client as a
  # runtime value - put into state by init/3 or sent in action params by command/3 -
  # and render as a dynamic tag, so its client code must be included in the page
  # bundle. Newly included components introduce new templatables (their own server
  # callbacks and the components statically referenced by their client code), so the
  # expansion loops until no new components appear.
  defp expand_reachable_state_with_server_referenced_components(
         graph,
         state,
         templatables,
         analyses,
         module_info_plt
       ) do
    # The analyses are read from the PLT, and computed into it as templatables turn up.
    new_components =
      templatables
      |> Enum.flat_map(fn templatable ->
        server_callback_analysis(graph, templatable, analyses, module_info_plt).server_referenced_components
      end)
      |> Enum.uniq()
      |> Kernel.--(templatables)

    if new_components == [] do
      {state, templatables}
    else
      new_state = expand_reachable_state(graph, state, new_components, module_info_plt)

      newly_reached_components =
        new_state.reached_vertices
        |> MapSet.difference(state.reached_vertices)
        |> Enum.filter(&is_tuple/1)
        |> extract_uniq_components(module_info_plt)

      new_templatables = Enum.uniq(templatables ++ new_components ++ newly_reached_components)

      expand_reachable_state_with_server_referenced_components(
        graph,
        new_state,
        new_templatables,
        analyses,
        module_info_plt
      )
    end
  end

  # Does for all pages together what expand_reachable_state_with_server_referenced_components/5 does for
  # one: goes on with the client code of the components the server callbacks of the given templatables
  # name, until there are no new ones. The server code is walked once, whichever callback reaches it.
  # The struct types it names go to the state's types, which matters to a walk that enters the
  # implementations for struct types, or that is resumed to enter them or the exceptions' message/1.
  defp expand_state_of_all_pages(_graph, state, [], _server_vertices, _module_info_plt), do: state

  defp expand_state_of_all_pages(graph, state, templatables, server_vertices, module_info_plt) do
    new_server_vertices =
      Digraph.reachable(graph, Enum.flat_map(templatables, &server_callback_mfas/1),
        opaque_vertex?: &server_opaque_vertex?(&1, module_info_plt),
        visited_vertices: MapSet.new(server_vertices)
      )

    new_components =
      new_server_vertices
      |> extract_component_module_vertices(module_info_plt)
      |> Enum.reject(&MapSet.member?(state.reached_vertices, &1))

    types = put_protocol_dispatch_types(state.types, new_server_vertices, module_info_plt)

    # The implementations for the new types are entered even when there are no new components.
    new_state =
      expand_reachable_state(graph, %{state | types: types}, new_components, module_info_plt)

    new_templatables =
      new_state.reached_vertices
      |> MapSet.difference(state.reached_vertices)
      |> extract_reached_components(module_info_plt)

    expand_state_of_all_pages(
      graph,
      new_state,
      Enum.uniq(new_components ++ new_templatables),
      new_server_vertices ++ server_vertices,
      module_info_plt
    )
  end

  # Resumes the fixpoint from the given state with additional dispatch types,
  # reaching exactly the vertices a from-scratch run with those types would reach.
  defp expand_reachable_state_with_types(graph, state, extra_types, module_info_plt) do
    new_state = %{state | types: MapSet.union(state.types, extra_types)}
    promote_pending_impl_candidates(graph, new_state, module_info_plt)
  end

  defp extract_component_module_vertices(vertices, module_info_plt) do
    Enum.filter(vertices, &(is_atom(&1) && flag?(module_info_plt, &1, :component?)))
  end

  # Implementation candidates are read from the dispatch edges added at build time
  # (and refreshed on patch), which is much cheaper than listing implementations
  # via reflection, since that scans BEAM files on disk.
  defp extract_impl_candidates(graph, protocol_function_vertices) do
    for {_protocol, function, arity} = vertex <- protocol_function_vertices,
        {_source_vertex, {impl, :__impl__, 1}} <- Digraph.outgoing_edges(graph, vertex),
        impl_entry_vertices =
          Enum.filter(
            [{impl, :__impl__, 1}, {impl, function, arity}],
            &Digraph.has_vertex?(graph, &1)
          ),
        impl_entry_vertices != [] do
      {impl, impl_entry_vertices}
    end
  end

  # The components some function of which is among the given vertices.
  defp extract_reached_components(vertices, module_info_plt) do
    vertices
    |> Enum.filter(&is_tuple/1)
    |> extract_uniq_components(module_info_plt)
  end

  defp extract_uniq_components(vertices, module_info_plt) do
    vertices
    |> Enum.map(&vertex_module/1)
    |> Enum.uniq()
    |> Enum.filter(&flag?(module_info_plt, &1, :component?))
  end

  # A module the compile knows nothing about (no beam, or an Erlang module) has every flag
  # false, which is what the Reflection predicates answer for it. The PLT is an ETS table
  # every process shares, so the lookup copies one entry, never the table.
  # A module fact from the PLT: nil when there is no PLT, no entry, or the entry has no such key
  # (a dump written before the key existed).
  defp fact(nil, _module, _key), do: nil

  defp fact(module_info_plt, module, key) do
    case PLT.get(module_info_plt, module) do
      {:ok, info} -> Map.get(info, key)
      :error -> nil
    end
  end

  defp flag?(nil, _module, _flag), do: false

  defp flag?(module_info_plt, module, flag) do
    match?({:ok, %{^flag => true}}, PLT.get(module_info_plt, module))
  end

  # The MFAs a listing holds, from the state of its walk. A server-only function the walk stopped at
  # isn't among them, since a call to one raises in the browser. The code protocols dispatch with is
  # added by a walk of its own, which stops at the given opaque vertices.
  defp finalize_reachable_mfas(
         graph,
         state,
         module_info_plt,
         dispatch_opaque_vertices \\ MapSet.new()
       ) do
    %{server_only_functions: server_only_functions} = state
    reached_vertices = MapSet.to_list(state.reached_vertices)

    helper_vertices =
      protocol_dispatch_dependency_vertices(graph, reached_vertices, module_info_plt,
        opaque_vertices: dispatch_opaque_vertices,
        server_only_functions: server_only_functions
      )

    vertices = Enum.uniq(reached_vertices ++ helper_vertices)

    mfas =
      Enum.filter(
        vertices,
        &(match?({_module, _function, _arity}, &1) and &1 != @callback_call_vertex and
            not option_vertex?(&1) and not otp_vertex?(&1) and
            not MapSet.member?(server_only_functions, &1))
      )

    # Asked once per module: a page can reach thousands of functions of a few Erlang modules, and
    # for one the VM has not loaded each question searches the code path.
    # Some protocol implementations are referenced but not actually implemented, e.g. Collectable.Atom
    existing_modules =
      mfas
      |> MapSet.new(fn {module, _function, _arity} -> module end)
      |> MapSet.filter(&existing_module?(&1, module_info_plt))

    Enum.filter(mfas, fn {module, _function, _arity} ->
      MapSet.member?(existing_modules, module)
    end)
  end

  # Walks from the given entries, stopping at the opaque vertices and at the gated calls, then goes on
  # from the functions called by the gated calls whose option vertex is reached, until there are none
  # left. Whichever of the two is reached first, the other one can come in a later walk, so the gated
  # calls not followed are returned to be given to it. Returns the newly reached vertices, all the
  # reached ones and the pending gated calls.
  defp follow_calls(graph, entry_vertices, opaque_vertex?, reached_vertices, pending_gated_calls) do
    new_vertices =
      Digraph.reachable(graph, entry_vertices,
        opaque_vertex?: &(gated_call?(&1) or opaque_vertex?.(&1)),
        visited_vertices: reached_vertices
      )

    new_reached_vertices = MapSet.union(reached_vertices, MapSet.new(new_vertices))

    {followed_gated_calls, unfollowed_gated_calls} =
      new_vertices
      |> Enum.filter(&gated_call?/1)
      |> Enum.concat(pending_gated_calls)
      |> Enum.split_with(fn {:gated_call, _from, option_vertex, _to} ->
        MapSet.member?(new_reached_vertices, option_vertex)
      end)

    new_pending_gated_calls = MapSet.new(unfollowed_gated_calls)

    if followed_gated_calls == [] do
      {new_vertices, new_reached_vertices, new_pending_gated_calls}
    else
      called_vertices =
        Enum.map(followed_gated_calls, fn {:gated_call, _from, _opt, to} -> to end)

      {more_vertices, all_reached_vertices, all_pending_gated_calls} =
        follow_calls(
          graph,
          called_vertices,
          opaque_vertex?,
          new_reached_vertices,
          new_pending_gated_calls
        )

      {new_vertices ++ more_vertices, all_reached_vertices, all_pending_gated_calls}
    end
  end

  # The functions of a page or a component that the framework calls by name and that the module can lack.
  defp framework_callback_vertices(module, module_info_plt) do
    if flag?(module_info_plt, module, :page?) or flag?(module_info_plt, module, :component?),
      do: [{module, :action, 3}, {module, :template, 0} | server_entries(module)],
      else: []
  end

  # What a round of a graph-growing walk needs built: the newly reached vertices of each kind (see the
  # reach type) whose modules must be built before their edges are complete (see frontier_vertex?/6 and
  # server_frontier_vertex?/4), and the modules of those vertices and of the entries that are no
  # vertices of the graph, as far as they are unbuilt (see unbuilt_module?/4), the client code's first.
  # An entry of an Elixir module that the module info PLT has no entry for, like the layout of a page
  # that names one that doesn't exist, asks for nothing: no code calls it.
  defp frontier(
         new_vertices,
         missing_entries,
         graph_modules,
         module_info_plt,
         erlang_info_plt,
         pausable_execution?,
         server_only_functions
       ) do
    client_vertices =
      Enum.filter(
        new_vertices.client,
        &frontier_vertex?(
          &1,
          graph_modules,
          module_info_plt,
          erlang_info_plt,
          pausable_execution?,
          server_only_functions
        )
      )

    server_vertices =
      Enum.filter(
        new_vertices.server,
        &server_frontier_vertex?(&1, graph_modules, module_info_plt, erlang_info_plt)
      )

    [client_entry_modules, server_entry_modules] =
      for vertices <- [missing_entries.client, missing_entries.server] do
        vertices
        |> Enum.map(&vertex_module/1)
        |> Enum.filter(&(not Reflection.alias?(&1) or PLT.member?(module_info_plt, &1)))
      end

    frontier_modules =
      [
        Enum.map(client_vertices, &vertex_module/1),
        client_entry_modules,
        Enum.map(server_vertices, &vertex_module/1),
        server_entry_modules
      ]
      |> Enum.concat()
      |> Enum.uniq()
      |> Enum.filter(&unbuilt_module?(&1, graph_modules, module_info_plt, erlang_info_plt))

    {%{client: client_vertices, server: server_vertices}, frontier_modules}
  end

  # Whether a vertex client code reached needs its module built before its edges are complete: one that
  # ever does (see client_needs_module?/4), of an unbuilt module (see unbuilt_module?/4).
  defp frontier_vertex?(
         vertex,
         graph_modules,
         module_info_plt,
         erlang_info_plt,
         pausable_execution?,
         server_only_functions
       ) do
    client_needs_module?(vertex, module_info_plt, pausable_execution?, server_only_functions) and
      vertex
      |> vertex_module()
      |> unbuilt_module?(graph_modules, module_info_plt, erlang_info_plt)
  end

  defp gated_call?({:gated_call, _from, _option_vertex, _to}), do: true
  defp gated_call?(_vertex), do: false

  # Whether the module's IR holds a map or a pattern of a struct of one of the given types, or the
  # given IR PLT holds no IR of the module to tell. A module with only library IR holds none: it's
  # Elixir's or Hologram's own, compiled before the app that defines the types.
  defp holds_struct?(ir_plt, module, types) do
    case PLT.get(ir_plt, module) do
      {:ok, module_ir} -> struct_in_ir?(module_ir, types)
      :error -> not PLT.member?(ir_plt, {:library_ir, module})
    end
  end

  # Whether the walk enters the implementation: its target type is among the types the walk reached,
  # and the walk enters the implementations for struct types or the type is a built-in one. A state
  # that says nothing about struct implementations (the reach of build_reach/2, which a dump can
  # hold) enters them.
  defp impl_enterable?(impl, state, module_info_plt) do
    protocol_implementation_reachable?(impl, state.types, module_info_plt) and
      (Map.get(state, :enter_struct_impls?, true) or
         implementation_for(impl, module_info_plt) in @built_in_protocol_types)
  end

  # The flag comes first: implemented_protocol/2 asks the module when the PLT has no literal, which
  # only an implementation can answer.
  defp implementation_of_graph_protocol?(module, graph_modules, module_info_plt) do
    flag?(module_info_plt, module, :protocol_implementation?) and
      MapSet.member?(graph_modules, implemented_protocol(module, module_info_plt))
  end

  defp incoming_edges(%{pid: pid}, vertex) do
    read_graph(pid, &Digraph.incoming_edges(&1, vertex))
  end

  defp ir_local_callees(%IR.LocalFunctionCall{function: function, args: args}, acc) do
    ir_local_callees(args, MapSet.put(acc, {function, length(args)}))
  end

  defp ir_local_callees(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &ir_local_callees/2)

  defp ir_local_callees(map, acc) when is_map(map), do: ir_local_callees(Map.values(map), acc)

  defp ir_local_callees(tuple, acc) when is_tuple(tuple),
    do: ir_local_callees(Tuple.to_list(tuple), acc)

  defp ir_local_callees(_ir, acc), do: acc

  # Like implemented_protocol/2 and implementation_for/2, a fact the traversal used to get by calling
  # the module, with that call as the fallback for a PLT that has no answer. A nil fact means the
  # value could not be read from the beam (no PLT, no entry, an old dump, a function whose value is
  # computed rather than a literal), never that the module has no such value: a page without a
  # layout is rejected by Compiler.validate_page_modules/2 before any traversal, so calling the
  # module is right.
  defp layout_module(page_module, module_info_plt) do
    fact(module_info_plt, page_module, :layout_module) || page_module.__layout_module__()
  end

  # Only the name of a module, the given sets and the module info PLT are read, so the walk can't
  # raise inside the agent.
  defp list_async_copy_mfas_in_graph(
         graph,
         async_mfas,
         compiled_erlang_mfas,
         module_info_plt,
         server_only_functions
       ) do
    plain_elixir_mfas = plain_elixir_mfas(server_only_functions)

    # A compiled Erlang function has a waiting copy like an Elixir function, and an async-ported one
    # an async version, so waiting code calls either one's waiting version.
    waiting_erlang_mfas =
      @async_ported_erlang_mfas
      |> MapSet.new()
      |> MapSet.union(compiled_erlang_mfas)

    # Any other Erlang function is called the plain way even from waiting code, so a callback it
    # calls can't be waited for: its callers need no copy for it. Error and struct building code
    # calls no callback from the app (see no_copy_mfa?/2), so its callers need no copy for it either.
    # Nor do the callers of a function whose Elixir body never runs in the browser (see
    # plain_elixir_mfas/1). What a port with a waiting version waits for is reached through the
    # option vertices of its rule instead, so only from the calls that can need it.
    opaque_vertex? = fn
      @callback_call_vertex ->
        false

      vertex when is_map_key(@ported_option_vertices, vertex) ->
        false

      {module, _function, _arity} = mfa ->
        if Reflection.alias?(module) do
          MapSet.member?(plain_elixir_mfas, mfa) or no_copy_mfa?(mfa, module_info_plt)
        else
          not MapSet.member?(waiting_erlang_mfas, mfa)
        end

      vertex ->
        is_atom(vertex)
    end

    callback_callers =
      graph
      |> Digraph.reaching([@callback_call_vertex], opaque_vertex?: opaque_vertex?)
      |> MapSet.new()

    # Nor does such an Erlang function, or an Elixir function whose body never runs in the browser,
    # call a copy itself, so what only it reaches needs none.
    copy_opaque_vertex? = fn
      {_module, @otp_function, _arity} ->
        true

      vertex when is_map_key(@ported_option_vertices, vertex) ->
        false

      {module, _function, _arity} = mfa ->
        if Reflection.alias?(module) do
          MapSet.member?(plain_elixir_mfas, mfa)
        else
          not MapSet.member?(waiting_erlang_mfas, mfa)
        end

      vertex ->
        is_atom(vertex)
    end

    graph
    |> Digraph.reachable(MapSet.to_list(async_mfas), opaque_vertex?: copy_opaque_vertex?)
    |> Enum.filter(fn
      {_module, _function, _arity} = mfa ->
        copyable_mfa?(mfa, compiled_erlang_mfas, plain_elixir_mfas, module_info_plt) and
          MapSet.member?(callback_callers, mfa) and not MapSet.member?(async_mfas, mfa)

      _vertex ->
        false
    end)
    |> MapSet.new()
  end

  # Whether the function can have a waiting copy: a compiled Erlang function, or an Elixir function
  # whose body can run in the browser (see plain_elixir_mfas/1) and that doesn't build errors or
  # structs (see no_copy_mfa?/2).
  defp copyable_mfa?(
         {module, _function, _arity} = mfa,
         compiled_erlang_mfas,
         plain_elixir_mfas,
         module_info_plt
       ) do
    if Reflection.alias?(module) do
      not MapSet.member?(plain_elixir_mfas, mfa) and not no_copy_mfa?(mfa, module_info_plt)
    else
      MapSet.member?(compiled_erlang_mfas, mfa)
    end
  end

  # Whether a reached vertex has its edges only once its module is built: a function, or the vertex of
  # a module that building gives edges, which no Erlang module's gets: its name is often just an atom
  # in some data. A module's OTP vertex gets its edges when the module is built (see otp_vertex/1), so
  # it needs that only when there is something OTP calls on the module, which only building tells for an
  # Erlang module. A server vertex always needs it, since only building tells the callbacks of a module
  # that declares no OTP behaviour (see server_vertex/1). The module's own vertex gets an edge to its
  # OTP vertex only with pausable execution on. A dynamic, a gated or an indirect call exists only once
  # its function's module is built. The callback vertex and the option vertices name no real module.
  #
  # The walks ask it which modules to build, and prune/2 which ones to keep.
  defp needs_module?({:dynamic_call, _mfa, _name, _arity, _kind}, _module_infos, _pausable?),
    do: false

  defp needs_module?({:gated_call, _from, _option_vertex, _to}, _module_infos, _pausable?),
    do: false

  defp needs_module?({:indirect_call, _mfa, _target, _arg_kinds}, _module_infos, _pausable?),
    do: false

  defp needs_module?(@callback_call_vertex, _module_infos, _pausable?), do: false

  defp needs_module?({module, @otp_function, 0}, module_info_plt, _pausable?) do
    not Reflection.alias?(module) or otp_callbacks?(module_info_plt, module) or
      flag?(module_info_plt, module, :child_spec?)
  end

  defp needs_module?({_module, @otp_function, 1}, _module_infos, _pausable?), do: true

  defp needs_module?({_module, _function, _arity} = mfa, _module_infos, _pausable?),
    do: not option_vertex?(mfa)

  defp needs_module?(module, module_info_plt, pausable_execution?) do
    Enum.any?(@module_vertex_edge_flags, &flag?(module_info_plt, module, &1)) or
      (pausable_execution? and otp_callbacks?(module_info_plt, module))
  end

  # Whether the Elixir function builds errors or structs, so it gets no waiting copy (see
  # list_async_copy_mfas/2). A rule rather than a list of names, so it doesn't go stale. Building
  # a struct calls Kernel.struct!/1,2 or __struct__/1, which reduce over the fields with a callback
  # of their own, and the exception functions build structs and format with Enum.
  # An OTP vertex is no function, and OTP calls the callbacks it leads to, not the code that names it.
  defp no_copy_mfa?({_module, :__struct__, arity}, _module_info_plt) when arity in [0, 1],
    do: true

  defp no_copy_mfa?({_module, @otp_function, _arity}, _module_info_plt), do: true

  defp no_copy_mfa?({Kernel, function, _arity}, _module_info_plt)
       when function in [:struct, :struct!],
       do: true

  defp no_copy_mfa?({Exception, _function, _arity}, _module_info_plt), do: true

  defp no_copy_mfa?({module, _function, _arity}, module_info_plt) do
    flag?(module_info_plt, module, :exception?)
  end

  # A hand-ported Erlang function runs as plain synchronous JavaScript, so one that reaches
  # Task.await/1 through an Elixir function doesn't await it, and its own callers have nothing to
  # await. A compiled Erlang function is compiled in waiting mode when it's in the set, so it awaits
  # like an Elixir function does. An Elixir function whose body never runs in the browser awaits
  # nothing either (see plain_elixir_mfas/1), except Task.await/1, the only port that returns a
  # promise of its own. The walk starts at it and doesn't go past an opaque vertex, even one it starts
  # at. A port with a waiting version returns the promise of a compiled function it calls when that one
  # awaits, so the callers whose args can lead to it have to await it: the walk goes through the
  # option vertices of the port's rule. The port stays out of the set, since waiting code would call
  # a function of the set by its plain key.
  defp list_async_mfas_in_graph(graph, compiled_erlang_mfas, server_only_functions) do
    no_await_elixir_mfas =
      server_only_functions
      |> plain_elixir_mfas()
      |> MapSet.delete({Task, :await, 1})

    no_await_vertex? = fn
      {_module, @otp_function, _arity} ->
        true

      vertex when is_map_key(@ported_option_vertices, vertex) ->
        false

      {module, _function, _arity} = mfa ->
        if Reflection.alias?(module) do
          MapSet.member?(no_await_elixir_mfas, mfa)
        else
          not MapSet.member?(compiled_erlang_mfas, mfa)
        end

      vertex ->
        is_atom(vertex)
    end

    graph
    |> Digraph.reaching([{Task, :await, 1}], opaque_vertex?: no_await_vertex?)
    # Excludes bare module atom vertices, OTP vertices, hand-ported Erlang MFAs, manually ported Elixir
    # MFAs and server-only MFAs, which the walk returns but stops at, and the gated calls and the
    # option vertices it goes through.
    # No Reflection.module?/1 guard needed in the filter (unlike reachable_mfas/2) because
    # the result is only used for MapSet.member? lookups against already-included MFAs.
    |> Enum.reject(&(gated_call?(&1) or option_vertex?(&1) or no_await_vertex?.(&1)))
    |> MapSet.new()
  end

  # The compiled Erlang MFAs of the graph (see list_compiled_erlang_mfas/1) that can run in the browser.
  # A server-only one is compiled too, but a call to it raises there, so nothing waits for it.
  defp list_client_compiled_erlang_mfas(%{
         erlang_info_plt: erlang_info_plt,
         server_only_functions: server_only_functions
       }) do
    erlang_info_plt
    |> list_compiled_erlang_mfas()
    |> MapSet.difference(server_only_functions)
  end

  # The Erlang MFAs compiled from a BEAM file, by the given Erlang info PLT (see
  # CompiledErlang.compiled?/2), read once before a walk rather than per visited vertex, which would
  # copy the module's whole info out of the PLT each time.
  # The :erlang module is left out: JsCode.encode_waiting_remote_call/4 calls its functions the
  # plain way (rule 4), so a compiled :erlang function in the async or copy set would be awaited or
  # get a waiting copy that no caller reaches.
  defp list_compiled_erlang_mfas(nil), do: MapSet.new()

  defp list_compiled_erlang_mfas(erlang_info_plt) do
    for {module, info} <- PLT.get_all(erlang_info_plt),
        module != :erlang,
        {function, arity} <- Map.keys(info.compiled),
        into: MapSet.new(),
        do: {module, function, arity}
  end

  defp list_caller_modules(call_graph, vertices) do
    call_graph
    |> list_callers(vertices)
    |> MapSet.new(&vertex_module/1)
  end

  # The given modules the graph holds a vertex of that needs the module built (see needs_module?/3),
  # as far as they are unbuilt, found in one pass over the graph's vertices inside the agent. A
  # server-only function's vertex counts here, since server code can be what calls it, and prune/2 drops
  # the module when none does. It asks the graph, not the reach of build_reach/2: that reach doesn't
  # hold what only the chunks reach, so a restored module only chunk code calls would be dropped, leaving
  # the diff empty, and no walk would build it.
  defp list_called_modules(_call_graph, []), do: MapSet.new()

  defp list_called_modules(
         %{
           pid: pid,
           module_info_plt: module_info_plt,
           erlang_info_plt: erlang_info_plt,
           pausable_execution?: pausable_execution?
         },
         modules
       ) do
    module_set = MapSet.new(modules)

    Agent.get(
      pid,
      fn %{graph: graph, modules: graph_modules} ->
        for vertex <- Digraph.vertices(graph),
            module = vertex_module(vertex),
            MapSet.member?(module_set, module),
            needs_module?(vertex, module_info_plt, pausable_execution?),
            unbuilt_module?(module, graph_modules, module_info_plt, erlang_info_plt),
            into: MapSet.new() do
          module
        end
      end,
      :infinity
    )
  end

  defp list_chunk_mfas(graph, type, entries, walk) do
    opaque_vertices = MapSet.new([type | @server_only_mfas])

    state =
      start_reachable_state(graph, entries, MapSet.new([type]), walk.module_info_plt,
        opaque_vertices: opaque_vertices,
        opaque_protocols: walk.client_protocols,
        server_only_functions: walk.server_only_functions
      )

    {unshared_mfas, mfas} =
      graph
      |> finalize_reachable_mfas(state, walk.module_info_plt)
      |> Enum.concat(list_own_reflection_mfas(type, state.reached_vertices, walk.module_info_plt))
      |> Enum.uniq()
      |> reject_hex_mfas()
      |> reject_server_only_mfas()
      |> Enum.reject(&MapSet.member?(walk.shared_mfa_set, &1))
      |> Enum.split_with(&MapSet.member?(walk.unshared_mfa_set, &1))

    needed_unshared_mfas =
      list_needed_unshared_mfas(graph, unshared_mfas, entries ++ mfas, walk, %{
        opaque_vertices: opaque_vertices,
        types: state.types
      })

    Enum.sort(mfas ++ needed_unshared_mfas)
  end

  # One round of list_chunk_mfas_with_off_rules/5: the chunks listed with the given rules off for the
  # pages, and another round when their code turns off one more.
  defp list_chunk_mfas_with_page_off_rules(page_off_rules, context) do
    chunk_off_rules =
      context.call_graph
      |> list_mfas_of_all_pages(context.pages, page_off_rules, context.runtime_lists.shared_mfas)
      |> rules_called_by_name(context.by_name_callers)
      |> MapSet.union(page_off_rules)

    mfas_by_key =
      list_chunk_mfas_by_type(
        context.call_graph,
        context.entries_by_key,
        context.client_protocols,
        context.runtime_lists,
        chunk_off_rules
      )

    new_page_off_rules =
      mfas_by_key
      |> Map.values()
      |> Enum.concat()
      |> rules_called_by_name(context.by_name_callers)
      |> MapSet.union(page_off_rules)

    if new_page_off_rules == page_off_rules do
      {mfas_by_key, %{chunks: chunk_off_rules, pages: page_off_rules}}
    else
      list_chunk_mfas_with_page_off_rules(new_page_off_rules, context)
    end
  end

  # The reflection functions, as {name, arity} tuples, that the client code of the app calls on a module
  # it does not name (see add_chunk_reflection_mfas/6).
  defp list_client_reflection_functions(
         %{
           pid: pid,
           module_info_plt: module_info_plt,
           server_only_functions: server_only_functions
         },
         pages,
         types,
         %{mfas: runtime_mfas, shared_mfas: shared_mfas},
         off_rules
       ) do
    shared_mfa_set = MapSet.new(shared_mfas)

    # The runtime dispatches these on a page's values, its error code included. The rest of its MFAs are
    # not walked from: they are all of its code already.
    runtime_protocol_functions =
      Enum.filter(runtime_mfas, &protocol_function_mfa?(&1, module_info_plt))

    read_graph(pid, fn graph ->
      opened_graph = open_gated_calls(graph, off_rules, shared_mfa_set)
      pages_state = walk_all_pages(opened_graph, pages, module_info_plt, server_only_functions)

      # Only the pages' own code asks for the exceptions' messages, so its callers are looked up before
      # the implementations for struct types are entered.
      calls_exception_message? =
        opened_graph
        |> exception_message_callers(shared_mfas, server_only_functions)
        |> Enum.any?(&MapSet.member?(pages_state.reached_vertices, &1))

      entered_state = %{
        pages_state
        | enter_struct_impls?: true,
          opaque_vertices: MapSet.new(@server_only_mfas),
          types: MapSet.union(pages_state.types, types)
      }

      impl_state =
        resume_walk_of_all_pages(
          opened_graph,
          entered_state,
          runtime_protocol_functions,
          module_info_plt
        )

      state =
        if calls_exception_message?,
          do: expand_exception_state_of_all_pages(opened_graph, impl_state, module_info_plt),
          else: impl_state

      runtime_callees =
        for mfa <- runtime_mfas, {_mfa, callee} <- Digraph.outgoing_edges(graph, mfa), do: callee

      for {:dynamic_call, _caller, name, arity, _kind} <-
            Enum.concat(runtime_callees, state.reached_vertices),
          uniq: true do
        {name, arity}
      end
    end)
  end

  # TODO: think how to avoid this
  # A component module can be passed as a prop to another component, allowing dynamic usage.
  # In such cases, when this scenario is identified, it becomes necessary
  # to include the entire component on the client side.
  # This is because we lack precise information about which specific component functions will be used.
  defp list_component_edges(call_graph, module) do
    if module_flag?(call_graph, module, :component?) do
      [
        {module, {module, :__derived__, 0}},
        {module, {module, :__props__, 0}},
        {module, {module, :__state__, 0}},
        {module, {module, :action, 3}},
        {module, {module, :init, 2}},
        {module, {module, :template, 0}}
      ]
    else
      []
    end
  end

  # The entry MFAs of the runtime that are not there only to report an error.
  defp list_eager_runtime_entry_mfas do
    @mfas_used_by_client_runtime
    |> Enum.reduce(@mfas_used_by_all_pages_and_components, fn
      {_key, mfas}, acc -> mfas ++ acc
    end)
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp list_ecto_schema_edges(call_graph, module) do
    if module_flag?(call_graph, module, :ecto_schema?) do
      [
        {module, {module, :__changeset__, 0}},
        {module, {module, :__schema__, 1}},
        {module, {module, :__schema__, 2}}
      ]
    else
      []
    end
  end

  # Exception.message/1 dispatches on the module of the struct it is given, and
  # raise/1,2 with the module in a variable calls its exception/1, so neither
  # callback is reachable from a call site - a reached exception module brings
  # its own. The same goes for the optional blame/2, which Exception.blame/3 calls
  # when the module exports it.
  defp list_exception_edges(call_graph, module) do
    if module_flag?(call_graph, module, :exception?) do
      blame_edges =
        if module_flag?(call_graph, module, :blame?) and
             module not in @exceptions_without_blame_edge,
           do: [{module, {module, :blame, 2}}],
           else: []

      [
        {module, {module, :exception, 1}},
        {module, {module, :message, 1}}
        | blame_edges
      ]
    else
      []
    end
  end

  # The modules prune/2 keeps: those of the vertices the walks reached that need their module built, as
  # the walks ask for them (see frontier/7), those of the walks' entries, which the walks ask for even
  # when the module lacks the function, and the struct types. An Elixir module that neither the module
  # info PLT nor the Erlang info PLT has an entry for is left out, since the walks didn't ask for it.
  defp list_live_modules(
         %{
           erlang_info_plt: erlang_info_plt,
           module_info_plt: module_info_plt,
           pausable_execution?: pausable_execution?,
           server_only_functions: server_only_functions
         },
         reach,
         %{
           entries_by_callback: entries_by_callback,
           entries_by_type: entries_by_type,
           reach: chunk_reach
         }
       ) do
    client_vertices =
      reach.reached_vertices
      |> MapSet.union(chunk_reach.reached_vertices)
      |> Enum.filter(
        &client_needs_module?(&1, module_info_plt, pausable_execution?, server_only_functions)
      )

    server_vertices =
      reach.server_vertices
      |> MapSet.union(chunk_reach.server_vertices)
      |> Enum.filter(&server_needs_module?(&1, module_info_plt))

    entry_modules =
      Enum.flat_map(
        [%{page?: true}, %{broadcast_caller?: true}, %{struct?: true}],
        &PLT.keys(module_info_plt, &1)
      )

    chunk_entries =
      entries_by_type
      |> Map.merge(entries_by_callback)
      |> Enum.flat_map(fn {_key, entries} -> entries end)

    [
      client_vertices,
      server_vertices,
      list_runtime_entry_mfas(),
      chunk_entries,
      entry_modules
    ]
    |> Enum.concat()
    |> MapSet.new(&vertex_module/1)
    |> MapSet.filter(
      &(not Reflection.alias?(&1) or PLT.member?(module_info_plt, &1) or
          (erlang_info_plt != nil and PLT.member?(erlang_info_plt, &1)))
    )
  end

  # The MFAs of all the given pages together, with the given option rules off, walked once and not page
  # by page: only the rules one of them calls by name are read from it. The runtime's MFAs the pages
  # reach are among them.
  defp list_mfas_of_all_pages(
         %{
           pid: pid,
           module_info_plt: module_info_plt,
           server_only_functions: server_only_functions
         },
         pages,
         off_rules,
         runtime_mfas
       ) do
    runtime_mfa_set = MapSet.new(runtime_mfas)

    read_graph(pid, fn graph ->
      opened_graph = open_gated_calls(graph, off_rules, runtime_mfa_set)

      state = walk_all_pages(opened_graph, pages, module_info_plt, server_only_functions)

      opened_graph
      |> finalize_reachable_mfas(state, module_info_plt)
      |> reject_hex_mfas()
    end)
  end

  # The edges a module gets for what it is, like a page or a struct, whatever its functions call.
  defp list_module_kind_edges(call_graph, module, info) do
    protocol_edges =
      if module_flag?(call_graph, module, :protocol?),
        do: list_protocol_edges(call_graph, module),
        else: []

    Enum.concat([
      list_page_edges(call_graph, module),
      list_component_edges(call_graph, module),
      protocol_edges,
      list_struct_edges(call_graph, module),
      list_ecto_schema_edges(call_graph, module),
      list_exception_edges(call_graph, module),
      list_time_zone_database_edges(call_graph, module, info),
      list_otp_edges(call_graph, module)
    ])
  end

  defp list_modules_reaching_in_graph(graph, target_modules, module_info_plt) do
    # One pass over the vertices rather than a scan per module: the graph holds a vertex per
    # function of the app.
    target_vertices =
      graph
      |> Digraph.vertices()
      |> Enum.filter(&MapSet.member?(target_modules, vertex_module(&1)))

    protocol_function_mfa? = &protocol_function_mfa?(&1, module_info_plt)

    graph
    |> Digraph.reaching(target_vertices, opaque_vertex?: protocol_function_mfa?)
    # A protocol's dispatch function is where the reverse walk stops, and it is dropped with the
    # walk: a page that calls the protocol depends only on the implementations for its own types.
    # Its page state holds the ones for built-in types, and the data layer's kept reach the ones for
    # struct types (see list_page_impl_mfas/6), so the pages an edited implementation affects are
    # found by that intersection rather than through the dispatch edges. What an implementation changes
    # in its protocol's callers, which functions wait for a task and which waiting copies a page holds,
    # is found apart from this walk (see async_changed_modules/3 in the compile task and
    # Hologram.Compiler.partition_pages_to_rebuild/3). Editing a protocol module itself still reaches
    # its callers, since the target modules are unioned back in.
    |> Enum.reject(protocol_function_mfa?)
    |> MapSet.new(&vertex_module/1)
    |> MapSet.union(target_modules)
  end

  # The edges of the module's OTP vertex (see otp_vertex/1), and the one that leads to it from the
  # module's own vertex.
  defp list_otp_edges(%{pausable_execution?: false}, _module), do: []

  defp list_otp_edges(%{module_info_plt: module_info_plt}, module) do
    otp_vertex = otp_vertex(module)
    otp_callbacks = fact(module_info_plt, module, :otp_callbacks) || []

    module_edges = if otp_callbacks == [], do: [], else: [{module, otp_vertex}]

    child_spec_edges =
      if flag?(module_info_plt, module, :child_spec?),
        do: [{otp_vertex, {module, :child_spec, 1}}],
        else: []

    module_edges ++ otp_callback_edges(otp_vertex, otp_callbacks) ++ child_spec_edges
  end

  # Of the given runtime MFAs that aren't shared, the ones a chunk needs a copy of: what its own code
  # reaches without going through a shared MFA. The chunk's walk goes through those, since they can
  # dispatch on its values, and so reaches what only the runtime's error code calls. When it reaches the
  # function a shared one's gated call leads to, the chunk's code can be what opens that call, so it
  # needs the function.
  defp list_needed_unshared_mfas(_graph, [], _own_vertices, _walk, _state), do: []

  defp list_needed_unshared_mfas(graph, unshared_mfas, own_vertices, walk, %{
         opaque_vertices: opaque_vertices,
         types: types
       }) do
    gated_mfas = Enum.filter(unshared_mfas, &MapSet.member?(walk.unshared_gated_mfas, &1))

    own_state =
      start_reachable_state(graph, gated_mfas ++ own_vertices, types, walk.module_info_plt,
        opaque_vertices: MapSet.union(opaque_vertices, walk.shared_mfa_set),
        opaque_protocols: walk.client_protocols,
        server_only_functions: walk.server_only_functions
      )

    needed_mfas =
      graph
      |> finalize_reachable_mfas(own_state, walk.module_info_plt, own_state.opaque_vertices)
      |> MapSet.new()

    Enum.filter(unshared_mfas, &MapSet.member?(needed_mfas, &1))
  end

  # The reflection functions of the given type that the code reached from its entries calls on a module
  # it does not name, when the type is an Ecto schema (see list_chunk_mfas_by_type/4).
  defp list_own_reflection_mfas(type, reached_vertices, module_info_plt) do
    if flag?(module_info_plt, type, :ecto_schema?) do
      for {:dynamic_call, _caller, name, arity, _kind} <- reached_vertices, uniq: true do
        {type, name, arity}
      end
    else
      []
    end
  end

  # __params__/0 and __route__/0 functions are needed to build page link href (e.g. in Hologram.UI.Link component).
  # An error page has no __route__/0.
  defp list_page_edges(call_graph, module) do
    params_edge = {module, {module, :__params__, 0}}

    cond do
      not module_flag?(call_graph, module, :page?) -> []
      error_page?(module, call_graph.module_info_plt) -> [params_edge]
      true -> [params_edge, {module, {module, :__route__, 0}}]
    end
  end

  # The functions that call one of the given functions of :re with a pattern of their own. An anonymous
  # function erlc made of a function that only runs a pattern is not among them either.
  defp list_pattern_makers(call_graph, re_mfas) do
    call_graph
    |> list_callers(re_mfas)
    |> MapSet.reject(fn {module, _function, _arity} = caller ->
      module == :re or enclosing_function(caller) in @pattern_running_mfas
    end)
  end

  # The edges of the given protocol's functions to its implementations.
  defp list_protocol_edges(call_graph, module) do
    funs = protocol_functions(module, call_graph.module_info_plt)
    impls = Reflection.list_protocol_implementations(module, call_graph.module_info_plt)

    edges =
      for impl <- impls,
          {name, arity} <- funs,
          edge <- [
            {{module, name, arity}, {impl, :__impl__, 1}},
            {{module, name, arity}, {impl, name, arity}}
          ] do
        edge
      end

    # impl_for!/1 raises Protocol.UndefinedError, whose message lists what __protocol__(:impls) returns.
    # No code calls that function on the protocol by its name.
    undefined_error_edge = {{module, :impl_for!, 1}, {module, :__protocol__, 1}}

    [undefined_error_edge | edges]
  end

  # The functions of named modules the given IR calls remotely, with repeats. :erlang.andalso/2 and
  # :erlang.orelse/2 aren't listed, since they are operators, which
  # ClauseHeadEncoder writes with JavaScript's own.
  defp list_remote_calls(%IR.RemoteFunctionCall{
         module: %IR.AtomType{value: :erlang},
         function: function,
         args: [_left, _right] = args
       })
       when function in [:andalso, :orelse] do
    list_remote_calls(args)
  end

  defp list_remote_calls(%IR.RemoteFunctionCall{
         module: %IR.AtomType{value: module},
         function: function,
         args: args
       }) do
    [{module, function, length(args)} | list_remote_calls(args)]
  end

  defp list_remote_calls(%_struct{} = ir) do
    ir
    |> Map.from_struct()
    |> Map.values()
    |> list_remote_calls()
  end

  defp list_remote_calls(list) when is_list(list) do
    Enum.flat_map(list, &list_remote_calls/1)
  end

  defp list_remote_calls(tuple) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> list_remote_calls()
  end

  defp list_remote_calls(_ir), do: []

  # The MFAs of a walk of the runtime's client code (see runtime_client_state/6), sorted. The code
  # protocols dispatch with raises errors too, so it's followed only to where the walk stops.
  defp list_runtime_state_mfas(graph, state, module_info_plt) do
    graph
    |> finalize_reachable_mfas(state, module_info_plt, state.opaque_vertices)
    |> reject_hex_mfas()
    |> reject_server_only_mfas()
    |> Enum.sort()
  end

  # The given edited modules, none of which the graph holds, that need to be built for a vertex server
  # code reached: a module named as a value that got a flag like a component's, or a protocol only
  # server code calls, never built since the walk stops at its functions, that is no protocol any more
  # or lost such a function. Found in one pass over those vertices.
  defp list_server_flagged_modules([], _reach, _graph_modules, _module_infos, _erlang_infos),
    do: []

  defp list_server_flagged_modules(
         modules,
         reach,
         graph_modules,
         module_info_plt,
         erlang_info_plt
       ) do
    module_set = MapSet.new(modules)

    reach.server_vertices
    |> Enum.filter(
      &(MapSet.member?(module_set, vertex_module(&1)) and
          server_frontier_vertex?(&1, graph_modules, module_info_plt, erlang_info_plt))
    )
    |> Enum.map(&vertex_module/1)
  end

  # The runtime's MFAs that aren't shared and that the gated calls of its shared ones lead to.
  defp list_unshared_gated_mfas(graph, shared_mfa_set, unshared_mfa_set) do
    for {from, to} <- plain_gated_call_edges(graph, FixedOptions.rules()),
        MapSet.member?(shared_mfa_set, from),
        MapSet.member?(unshared_mfa_set, to),
        into: MapSet.new() do
      to
    end
  end

  defp list_struct_edges(call_graph, module) do
    if module_flag?(call_graph, module, :struct?) do
      [
        {module, {module, :__struct__, 0}},
        {module, {module, :__struct__, 1}}
      ]
    else
      []
    end
  end

  # DateTime reads the time zone database from its argument or the application env, so no call site names
  # the functions it calls on it - a reached database brings its own. A module can export only one of
  # them, so an edge is added only to a function the module has.
  defp list_time_zone_database_edges(call_graph, module, info) do
    if module_flag?(call_graph, module, :time_zone_database?) do
      for {function, arity} <- [
            time_zone_period_from_utc_iso_days: 2,
            time_zone_periods_from_wall_datetime: 2
          ],
          beam_function?(info, {function, arity}) do
        {module, {module, function, arity}}
      end
    else
      []
    end
  end

  defp maybe_put_struct_type(types, module, module_info_plt) do
    if flag?(module_info_plt, module, :struct?) do
      MapSet.put(types, module)
    else
      types
    end
  end

  # The entries of both maps, by kind (see the reach type).
  defp merge_entries(entries, more_entries) do
    Map.merge(entries, more_entries, fn _kind, vertices, more_vertices ->
      vertices ++ more_vertices
    end)
  end

  # Whether the given exception callback is one of Mix's own exceptions.
  defp mix_exception?({_callback, type}) do
    type
    |> to_string()
    |> String.starts_with?("Elixir.Mix.")
  end

  defp module_flag?(%CallGraph{module_info_plt: module_info_plt}, module, flag) do
    flag?(module_info_plt, module, flag)
  end

  # The graph with the runtime's MFAs in it, with the gated calls of the given rules as plain ones. The
  # by-name vertex of each rule, off or not, gets an edge to what the runtime's gated calls lead to and
  # the runtime lacks: a chunk that calls a guarded function by its name can call the runtime's one, to
  # which it has no edge.
  defp open_gated_calls(graph, off_rules, runtime_mfa_set) do
    runtime_call_edges =
      for rule <- FixedOptions.rules(),
          {from, to} <- plain_gated_call_edges(graph, [rule]),
          MapSet.member?(runtime_mfa_set, from),
          not MapSet.member?(runtime_mfa_set, to) do
        {option_by_name_vertex(rule), to}
      end

    Digraph.add_edges(graph, plain_gated_call_edges(graph, off_rules) ++ runtime_call_edges)
  end

  defp option_sign_vertex({:option, rule}), do: option_vertex(rule)

  defp option_sign_vertex({:option_by_name, rule}), do: option_by_name_vertex(rule)

  # The walk of a page's client code: from its entry MFAs, then through the client code of the
  # components its templatables' server callbacks reference. Returns the state and the
  # templatables. Implementations for struct types are not entered (see reachable_mfas/5): a page
  # bundle carries none.
  defp page_client_state(graph, page_module, analyses, module_info_plt, server_only_functions) do
    entry_mfas = list_page_entry_mfas(page_module, module_info_plt)

    initial_state =
      start_reachable_state(graph, entry_mfas, MapSet.new(), module_info_plt,
        enter_struct_impls?: false,
        server_only_functions: server_only_functions
      )

    initial_templatables = [
      page_module | extract_reached_components(initial_state.reached_vertices, module_info_plt)
    ]

    expand_reachable_state_with_server_referenced_components(
      graph,
      initial_state,
      initial_templatables,
      analyses,
      module_info_plt
    )
  end

  # A page's client entries (its own and its layout's), its server callbacks and its middlewares.
  defp page_entries(page_module, module_info_plt) do
    %{
      client: list_page_entry_mfas(page_module, module_info_plt),
      server: server_entries(page_module)
    }
  end

  # The state of a page's own reach: its client code's, with what the types its templatables' server
  # callbacks name add.
  defp page_state(graph, client_state, templatables, analyses, module_info_plt) do
    server_types = server_dispatch_types(graph, templatables, analyses, module_info_plt)
    expand_reachable_state_with_types(graph, client_state, server_types, module_info_plt)
  end

  # The Elixir functions whose Elixir body never runs in the browser: a manually ported function runs
  # its JavaScript there, and a call to a server-only one raises. So what the body calls says nothing
  # about waiting code, and the call graph can hold it or not, depending on what else was built. The
  # given server-only functions can hold Erlang ones too, which no walk looks up here.
  defp plain_elixir_mfas(server_only_functions) do
    @manually_ported_elixir_mfas
    |> MapSet.new()
    |> MapSet.union(MapSet.new(@server_only_mfas))
    |> MapSet.union(server_only_functions)
  end

  # An edge from the caller to the called function for each gated call of the given rules the graph has.
  # The check of the edge also leaves out a call of a function the runtime has, once the runtime's MFAs
  # are removed.
  defp plain_gated_call_edges(graph, rules) do
    for {from, to} <- FixedOptions.gated_calls(),
        rule = FixedOptions.gated_call_rule(from, to),
        rule in rules,
        Digraph.has_edge?(graph, gated_call_vertex(rule, from, to), to) do
      {from, to}
    end
  end

  # Moves pending implementation candidates whose target type has become reachable
  # into the traversal, continuing rounds until none are promotable.
  defp promote_pending_impl_candidates(graph, state, module_info_plt) do
    {ready_candidates, pending_impl_candidates} =
      Enum.split_with(state.pending_impl_candidates, fn {impl, _impl_entry_vertices} ->
        impl_enterable?(impl, state, module_info_plt)
      end)

    impl_entry_vertices =
      ready_candidates
      |> Enum.flat_map(fn {_impl, impl_entry_vertices} -> impl_entry_vertices end)
      |> Enum.reject(&MapSet.member?(state.reached_vertices, &1))
      |> Enum.uniq()

    new_state = %{state | pending_impl_candidates: pending_impl_candidates}

    if impl_entry_vertices == [] do
      new_state
    else
      expand_reachable_state(graph, new_state, impl_entry_vertices, module_info_plt)
    end
  end

  # The same-module dispatch helpers (impl_for/1, impl_for!/1 and the like) the given protocol
  # function vertices call.
  defp protocol_dispatch_helper_entry_vertices(graph, vertices, module_info_plt) do
    for vertex <- vertices,
        protocol_function_mfa?(vertex, module_info_plt),
        {_source_vertex, target_vertex} <- Digraph.outgoing_edges(graph, vertex),
        protocol_dispatch_helper_mfa?(vertex, target_vertex, module_info_plt) do
      target_vertex
    end
  end

  defp protocol_dispatch_helper_mfa?(
         {protocol, _function, _arity},
         {protocol, _helper_function, _helper_arity} = target_vertex,
         module_info_plt
       ) do
    !protocol_function_mfa?(target_vertex, module_info_plt)
  end

  defp protocol_dispatch_helper_mfa?(_vertex, _target_vertex, _module_infos), do: false

  # Whether the vertex is a function of a protocol the walk stops at (see the `:opaque_protocols`
  # option of reachable_mfas/5).
  defp opaque_protocol_function_mfa?(vertex, :all, module_info_plt) do
    protocol_function_mfa?(vertex, module_info_plt)
  end

  defp opaque_protocol_function_mfa?(vertex, opaque_protocols, module_info_plt) do
    MapSet.member?(opaque_protocols, vertex_module(vertex)) and
      protocol_function_mfa?(vertex, module_info_plt)
  end

  # Whether OTP's behaviours call functions of the module (see otp_vertex/1).
  defp otp_callbacks?(module_info_plt, module) do
    fact(module_info_plt, module, :otp_callbacks) not in [nil, []]
  end

  # The edges of a module's OTP vertex or server vertex to the given OTP callbacks of the module.
  defp otp_callback_edges({module, _function, _arity} = vertex, otp_callbacks) do
    for {function, arity} <- otp_callbacks, do: {vertex, {module, function, arity}}
  end

  # The flag keeps the function list lookup off every module that is not a protocol.
  defp protocol_function_mfa?({module, function, arity}, module_info_plt) do
    flag?(module_info_plt, module, :protocol?) and
      {function, arity} in protocol_functions(module, module_info_plt)
  end

  defp protocol_function_mfa?(_vertex, _module_infos), do: false

  defp protocol_functions(module, module_info_plt) do
    fact(module_info_plt, module, :protocol_functions) || module.__protocol__(:functions)
  end

  defp protocol_implementation_reachable?(impl, types, module_info_plt) do
    flag?(module_info_plt, impl, :protocol_implementation?) and
      MapSet.member?(types, implementation_for(impl, module_info_plt))
  end

  # Adds the edges to the graph of the agent's state, with those their targets need to undefined function
  # handlers. The hand-kept edges of add_non_discoverable_edges/1 aren't added through here, since they
  # lead to no module with a handler, and neither are the ones a walk or a listing adds to its own copy of
  # the graph, which lead to functions that have their edges already or to modules without a handler.
  defp put_edges(%{graph: graph, undefined_handlers: handlers} = state, edges) do
    handler_edges =
      edges
      |> Stream.map(fn {_source, target} -> target end)
      |> handler_edges(handlers)

    new_graph =
      graph
      |> Digraph.add_edges(edges)
      |> Digraph.add_edges(handler_edges)

    %{state | graph: new_graph}
  end

  # Adds the edges of a module being built to the agent's state, with the module's exports when it has an
  # undefined function handler, or without the ones an earlier build of it left when they're nil. The
  # callers built before the module are in the graph already, so with a handler every vertex of the module
  # is looked at.
  defp put_module_edges(%{undefined_handlers: handlers} = state, module, edges, nil) do
    put_edges(%{state | undefined_handlers: Map.delete(handlers, module)}, edges)
  end

  defp put_module_edges(%{undefined_handlers: handlers} = state, module, edges, exports) do
    new_state =
      put_edges(%{state | undefined_handlers: Map.put(handlers, module, exports)}, edges)

    handler_edges =
      new_state.graph
      |> Digraph.vertices()
      |> handler_edges(%{module => exports})

    %{new_state | graph: Digraph.add_edges(new_state.graph, handler_edges)}
  end

  defp put_protocol_dispatch_types(types, vertices, module_info_plt) do
    Enum.reduce(vertices, types, fn
      module, acc when is_atom(module) ->
        maybe_put_struct_type(acc, module, module_info_plt)

      {module, :__struct__, arity}, acc when arity in [0, 1] ->
        MapSet.put(acc, module)

      _vertex, acc ->
        acc
    end)
  end

  # What the walk of build_reach/2 starts from, by kind (see the reach type).
  defp reach_entries(graph, module_info_plt) do
    page_entries =
      module_info_plt
      |> PLT.keys(%{page?: true})
      |> Enum.map(&page_entries(&1, module_info_plt))

    client_entries = list_runtime_entry_mfas() ++ Enum.flat_map(page_entries, & &1.client)

    server_entries =
      Enum.flat_map(page_entries, & &1.server) ++ broadcast_caller_entries(graph, module_info_plt)

    %{client: Enum.uniq(client_entries), server: Enum.uniq(server_entries)}
  end

  # Whether patch/2 drops the edge to a removed module rather than keep it: an edge from a removed
  # module, or the dispatch edge of a protocol to a removed implementation.
  defp removed_edge?({from_vertex, _to_vertex}, removed_modules, call_graph) do
    MapSet.member?(removed_modules, vertex_module(from_vertex)) or
      protocol_function_mfa?(from_vertex, call_graph.module_info_plt)
  end

  # Runs the function on the agent's graph inside the agent, so that only its result is copied out.
  defp read_graph(pid, fun) do
    Agent.get(pid, &fun.(&1.graph), :infinity)
  end

  # One phase at a time, each over every module: building one module adds edges to the vertices of
  # another, and removing those vertices after that would lose the edges. The edges from the rebuilt
  # modules themselves are left to the build, since the old ones can be out of date.
  defp rebuild_modules(call_graph, modules, build_module) do
    rebuilt_modules = MapSet.new(modules)

    kept_edges =
      modules
      |> TaskUtils.map_concurrently(&remote_incoming_edges(call_graph, &1))
      |> Enum.concat()
      |> Enum.reject(fn {from_vertex, _to_vertex} ->
        MapSet.member?(rebuilt_modules, vertex_module(from_vertex))
      end)

    TaskUtils.map_concurrently(modules, &remove_module_vertices(call_graph, &1))
    TaskUtils.map_concurrently(modules, build_module)

    add_edges(call_graph, kept_edges)
  end

  # When modules that are protocol implementations are added or edited, the protocol
  # module itself (e.g. Enumerable) is unchanged and not re-processed by patch. Its
  # dispatch edges remain stale. This function adds the edges of list_protocol_edges
  # for each affected protocol so dispatch edges reflect the current set of implementations.
  # A protocol among the added or edited modules is built after the patch, with its edges taken
  # from the same PLT, so it is skipped. Removed modules are excluded because
  # adding the edges auto-creates vertices, which would re-introduce vertices
  # that remove_module_vertices already cleaned up.
  defp refresh_protocol_dispatch_edges(call_graph, added_or_edited_modules) do
    built_modules = MapSet.new(added_or_edited_modules)

    added_or_edited_modules
    |> Enum.filter(&module_flag?(call_graph, &1, :protocol_implementation?))
    |> Enum.map(&implemented_protocol(&1, call_graph.module_info_plt))
    |> Enum.uniq()
    |> Enum.reject(&MapSet.member?(built_modules, &1))
    |> Enum.each(&add_edges(call_graph, list_protocol_edges(call_graph, &1)))
  end

  defp reject_hex_mfas(mfas) do
    Enum.reject(mfas, fn {module, _function, _arity} ->
      module_str = to_string(module)

      module_str == "Elixir.Hex" ||
        String.starts_with?(module_str, "Elixir.Hex.") ||
        String.starts_with?(module_str, "Elixir.Inspect.Hex.") ||
        String.starts_with?(module_str, "Elixir.String.Chars.Hex.")
    end)
  end

  defp reject_server_only_mfas(mfas), do: Enum.reject(mfas, &(&1 in @server_only_mfas))

  # Takes out of each exception callback's MFAs the ones listed for its type.
  defp reject_type_mfas_of_callbacks(mfas_by_key) do
    Map.new(mfas_by_key, fn
      {{_callback, type} = key, mfas} ->
        type_mfas = MapSet.new(Map.get(mfas_by_key, type, []))
        {key, Enum.reject(mfas, &MapSet.member?(type_mfas, &1))}

      type_entry ->
        type_entry
    end)
  end

  # The graph without the edges that start at a vertex of a module that isn't among the given ones. The
  # vertices stay.
  defp remove_dead_edges(graph, live_modules) do
    %{outgoing_edges: outgoing_edges, incoming_edges: incoming_edges} = graph

    {live_edges, dead_edges} =
      Map.split_with(outgoing_edges, fn {source, _targets} ->
        MapSet.member?(live_modules, vertex_module(source))
      end)

    dead_pairs =
      for {source, targets} <- dead_edges, {target, _flag} <- targets, do: {source, target}

    new_incoming_edges =
      Enum.reduce(dead_pairs, incoming_edges, fn {source, target}, acc ->
        sources = Map.delete(acc[target], source)

        if sources == %{}, do: Map.delete(acc, target), else: Map.put(acc, target, sources)
      end)

    %{graph | outgoing_edges: live_edges, incoming_edges: new_incoming_edges}
  end

  # An edge map (outgoing or incoming) without the given vertices, whether as the vertex an entry is
  # for or among its neighbours. An entry left with no neighbour is dropped, as a graph built edge by
  # edge has none.
  defp remove_edges_of_vertices(edges, vertices) do
    for {vertex, neighbours} <- edges,
        not MapSet.member?(vertices, vertex),
        kept_neighbours <- [
          Map.reject(neighbours, fn {neighbour, _flag} -> MapSet.member?(vertices, neighbour) end)
        ],
        map_size(kept_neighbours) > 0,
        into: %{} do
      {vertex, kept_neighbours}
    end
  end

  defp remove_module_vertices(%{pid: pid} = call_graph, module) do
    vertices = module_vertices(call_graph, module)

    Agent.update(
      pid,
      fn state ->
        %{
          state
          | graph: Digraph.remove_vertices(state.graph, vertices),
            modules: MapSet.delete(state.modules, module),
            undefined_handlers: Map.delete(state.undefined_handlers, module)
        }
      end,
      :infinity
    )

    call_graph
  end

  # Removes the vertices of the manually ported Elixir functions, with an edge from each caller to
  # what the port calls (see @manually_ported_elixir_mfa_edges).
  defp remove_ported_vertices(graph) do
    caller_edges =
      for {ported_mfa, called_mfa} <- @manually_ported_elixir_mfa_edges,
          {caller, _ported_mfa} <- Digraph.incoming_edges(graph, ported_mfa) do
        {caller, called_mfa}
      end

    graph
    |> Digraph.add_edges(caller_edges)
    |> Digraph.remove_vertices(@manually_ported_elixir_mfas)
  end

  # The graph without the vertices that have no edges, except those of the functions the given built
  # modules define (see defined_functions/2). It drops those of the runtime's entries too, which prune/2
  # adds back.
  defp remove_stray_vertices(graph, built_modules, erlang_info_plt) do
    %{vertices: vertices, outgoing_edges: outgoing_edges, incoming_edges: incoming_edges} = graph

    stray_vertices =
      vertices
      |> Map.keys()
      |> Enum.reject(&(is_map_key(outgoing_edges, &1) or is_map_key(incoming_edges, &1)))
      |> Enum.group_by(&vertex_module/1)
      |> Enum.flat_map(fn {module, edgeless_vertices} ->
        if MapSet.member?(built_modules, module) do
          functions = defined_functions(module, erlang_info_plt)
          Enum.reject(edgeless_vertices, &defined_vertex?(&1, functions))
        else
          edgeless_vertices
        end
      end)

    %{graph | vertices: Map.drop(vertices, stray_vertices)}
  end

  # The graph without the vertices of functions that the modules with an undefined function handler don't
  # export, that nothing calls and that have no edge but the one to the handler. That edge would keep them,
  # and a graph built from nothing doesn't have them. The ones the module's build gives a vertex without a
  # caller stay: the framework's callbacks and the functions an Elixir module defines. The modules are the
  # keys of the given map.
  defp remove_uncalled_functions(graph, handlers, module_info_plt, erlang_info_plt) do
    uncalled_functions =
      for {module, exports} <- handlers,
          functions = defined_functions(module, erlang_info_plt),
          callback_vertices = framework_callback_vertices(module, module_info_plt),
          handler_vertex = handler_vertex(module),
          {{_module, function, arity} = vertex, ^handler_vertex} <-
            Digraph.incoming_edges(graph, handler_vertex),
          vertex_module(vertex) == module,
          not otp_vertex?(vertex),
          not MapSet.member?(exports, {function, arity}),
          vertex not in callback_vertices,
          not (Reflection.alias?(module) and defined_vertex?(vertex, functions)),
          Digraph.incoming_edges(graph, vertex) == [],
          Digraph.outgoing_edges(graph, vertex) == [{vertex, handler_vertex}] do
        vertex
      end

    Digraph.remove_vertices(graph, uncalled_functions)
  end

  # Goes on with the walk of walk_all_pages/4 from the given entries, with what the state was changed to
  # let in: the components it reaches for the first time and the ones their server callbacks name
  # included. Returns the state.
  defp resume_walk_of_all_pages(graph, state, entries, module_info_plt) do
    new_state = expand_reachable_state(graph, state, entries, module_info_plt)

    new_templatables =
      new_state.reached_vertices
      |> MapSet.difference(state.reached_vertices)
      |> extract_reached_components(module_info_plt)

    expand_state_of_all_pages(graph, new_state, new_templatables, [], module_info_plt)
  end

  # The rules a guarded function of which one of the given functions calls by its name (see
  # by_name_callers/1).
  defp rules_called_by_name(mfas, by_name_callers) do
    for {rule, callers} <- by_name_callers,
        Enum.any?(mfas, &MapSet.member?(callers, &1)),
        into: MapSet.new(),
        do: rule
  end

  defp runtime_analysis_in_graph(graph, module_info_plt, server_only_functions) do
    # The runtime lists against a PLT of its own, filled on demand and stopped once the MFAs are
    # listed: its analyses are taken on the graph that still holds the runtime's functions, so they
    # must not mix with the pages'.
    analyses = PLT.start()

    {full_state, _full_templatables} =
      runtime_client_state(
        graph,
        list_runtime_entry_mfas(),
        @server_only_mfas,
        analyses,
        module_info_plt,
        server_only_functions
      )

    mfas = list_runtime_state_mfas(graph, full_state, module_info_plt)

    # What the eager walk reaches the full one reaches too, so these are all the error functions it can
    # come to. The listed MFAs have the ones that only protocol dispatch code leads to.
    error_functions =
      full_state.reached_vertices
      |> Enum.concat(mfas)
      |> Enum.uniq()
      |> Enum.filter(&error_function?(&1, module_info_plt))

    {eager_state, _eager_templatables} =
      runtime_client_state(
        graph,
        list_eager_runtime_entry_mfas(),
        @server_only_mfas ++ error_functions,
        analyses,
        module_info_plt,
        server_only_functions
      )

    PLT.stop(analyses)

    # An opaque vertex is reached too, only not walked through.
    eager_mfas = list_runtime_state_mfas(graph, eager_state, module_info_plt) -- error_functions

    error_mfas = mfas -- eager_mfas

    # The error MFAs that pages and chunks leave out. They ship their own copy of any other one, so that
    # calling it, or raising an exception, doesn't need the runtime's error code. An exception whose
    # exception/1 builds a message with error functions, like the one of Inspect.Error, still needs it.
    shared_error_mfas = Enum.filter(error_mfas, &error_function?(&1, module_info_plt))

    types = MapSet.difference(eager_state.types, MapSet.new(@built_in_protocol_types))

    error_types =
      full_state.types
      |> MapSet.difference(MapSet.new(@built_in_protocol_types))
      |> MapSet.difference(types)

    %{
      eager_mfas: eager_mfas,
      error_mfas: error_mfas,
      error_types: error_types,
      mfas: mfas,
      shared_mfas: Enum.sort(eager_mfas ++ shared_error_mfas),
      types: types
    }
  end

  # The walk of the runtime's client code from the given entry MFAs. It stops at the given opaque
  # vertices. Returns its state and its templatables.
  defp runtime_client_state(
         graph,
         entry_mfas,
         opaque_vertices,
         analyses,
         module_info_plt,
         server_only_functions
       ) do
    # A component module referenced in broadcast caller code can be delivered to any
    # connected page as a runtime value (e.g. in broadcast action params) and render
    # as a dynamic tag there, so its client code goes into the runtime bundle, which
    # every page loads.
    broadcast_caller_analysis = broadcast_caller_analysis(graph, module_info_plt)

    entry_vertices = entry_mfas ++ broadcast_caller_analysis.referenced_components

    # No type of the app is given: the implementations entered for struct types are the ones for the
    # types this walk reaches by itself.
    initial_state =
      start_reachable_state(graph, entry_vertices, MapSet.new(), module_info_plt,
        opaque_vertices: MapSet.new(opaque_vertices),
        server_only_functions: server_only_functions
      )

    initial_mfas = Enum.filter(initial_state.reached_vertices, &is_tuple/1)

    initial_templatables =
      Enum.uniq(
        broadcast_caller_analysis.referenced_components ++
          extract_uniq_components(initial_mfas, module_info_plt)
      )

    # The same server-referenced component expansion as in list_page_mfas/5, so chains
    # like a broadcast-referenced component whose own server callbacks reference
    # further components end up in the runtime bundle too.
    expand_reachable_state_with_server_referenced_components(
      graph,
      initial_state,
      initial_templatables,
      analyses,
      module_info_plt
    )
  end

  # A templatable's server callback analysis, from the PLT when it holds one, else computed and
  # put there for the pages listed after this one.
  defp server_callback_analysis(graph, templatable, analyses, module_info_plt) do
    case PLT.get(analyses, templatable) do
      {:ok, analysis} ->
        analysis

      :error ->
        analysis =
          graph
          |> server_callback_analysis_by_templatable([templatable], module_info_plt)
          |> Map.fetch!(templatable)

        PLT.put(analyses, templatable, analysis)
        analysis
    end
  end

  # The callbacks of a page or a component that run only on the server.
  defp server_callback_mfas(module), do: [{module, :command, 3}, {module, :init, 3}]

  # The struct types the server callbacks of the given templatables name.
  defp server_dispatch_types(graph, templatables, analyses, module_info_plt) do
    Enum.reduce(templatables, MapSet.new(), fn templatable, acc ->
      analysis = server_callback_analysis(graph, templatable, analyses, module_info_plt)
      MapSet.union(acc, analysis.dispatch_types)
    end)
  end

  # The functions of a page or a component that run only on the server: the one that lists its
  # middlewares, and its server callbacks.
  defp server_entries(module) do
    [{module, :__middleware__, 0} | server_callback_mfas(module)]
  end

  # Whether a vertex server code reached needs its module built before its edges are complete (see
  # frontier_vertex?/6).
  defp server_frontier_vertex?(vertex, graph_modules, module_info_plt, erlang_info_plt) do
    server_needs_module?(vertex, module_info_plt) and
      vertex
      |> vertex_module()
      |> unbuilt_module?(graph_modules, module_info_plt, erlang_info_plt)
  end

  # Whether a vertex server code reached has its edges only once its module is built (see
  # needs_module?/3). The walk never goes past a vertex it stops at, so that one needs nothing, and
  # it never enters an OTP vertex, so neither does a module named as a value for its OTP callbacks.
  defp server_needs_module?(vertex, module_info_plt) do
    needs_module?(vertex, module_info_plt, false) and
      not server_opaque_vertex?(vertex, module_info_plt)
  end

  # The functions of the `:server_only_functions` option (see reachable_mfas/5).
  defp server_only_functions_opt(opts, module_info_plt) do
    opts[:server_only_functions] || ServerOnlyFunctions.list(module_info_plt)
  end

  # Whether a walk of server code stops at the vertex: a protocol's function, whose dispatch edges
  # lead to every implementation, or an OTP vertex (see otp_vertex/1).
  defp server_opaque_vertex?(vertex, module_info_plt) do
    otp_vertex?(vertex) or protocol_function_mfa?(vertex, module_info_plt)
  end

  # Runs the protocol-aware fixpoint from the given entry vertices and returns the
  # resulting state: the reached vertex set, the accumulated dispatch types, and the
  # implementation candidates the walk has not entered: those whose target types are not
  # reachable yet, and with `enter_struct_impls?: false` (see reachable_mfas/5) those for
  # struct types, which stay there.
  defp start_reachable_state(graph, entry_vertices, extra_types, module_info_plt, opts) do
    initial_types =
      @built_in_protocol_types
      |> MapSet.new()
      |> MapSet.union(extra_types)

    state = %{
      enter_struct_impls?: Keyword.get(opts, :enter_struct_impls?, true),
      opaque_protocols: Keyword.get(opts, :opaque_protocols, :all),
      opaque_vertices: Keyword.get(opts, :opaque_vertices, MapSet.new()),
      reached_vertices: MapSet.new(),
      server_only_functions: server_only_functions_opt(opts, module_info_plt),
      types: initial_types,
      pending_gated_calls: MapSet.new(),
      pending_impl_candidates: []
    }

    expand_reachable_state(graph, state, entry_vertices, module_info_plt)
  end

  # Whether the vertex is one of a struct type's struct functions, __struct__/0 and __struct__/1.
  defp struct_function?({module, :__struct__, arity}, module_info_plt) when arity in [0, 1] do
    flag?(module_info_plt, module, :struct?)
  end

  defp struct_function?(_vertex, _module_info_plt), do: false

  # A struct literal of an entity type becomes a call of its __struct__/1 in the IR (see
  # Hologram.Compiler.hide_server_only_defaults/2). In a module built from its BEAM file, the literal
  # gives no edge to that function, only to the type.
  defp struct_in_ir?(
         %IR.RemoteFunctionCall{module: %IR.AtomType{value: module}, function: :__struct__} = call,
         types
       ) do
    module in types or struct_in_ir?(call.args, types)
  end

  defp struct_in_ir?(%IR.MapType{data: data}, types) do
    Enum.any?(data, fn
      {%IR.AtomType{value: :__struct__}, %IR.AtomType{value: type}} -> type in types
      _pair -> false
    end) or struct_in_ir?(data, types)
  end

  defp struct_in_ir?(list, types) when is_list(list),
    do: Enum.any?(list, &struct_in_ir?(&1, types))

  defp struct_in_ir?(tuple, types) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> struct_in_ir?(types)
  end

  defp struct_in_ir?(map, types) when is_map(map) do
    map
    |> Map.values()
    |> struct_in_ir?(types)
  end

  defp struct_in_ir?(_ir, _types), do: false

  # Whether the walk must ask for the module: it has no entry in the Erlang info PLT, and it's no Elixir
  # module the graph holds a definition of. With no Erlang info PLT, only an Elixir module that the
  # module info PLT knows is asked for (one it doesn't know has no beam, or is one the graph is never
  # grown by).
  #
  # A module gets an entry even when the graph isn't grown by it, so it is asked for once. That's an
  # Elixir module with no BEAM file, or one that isn't in the module info PLT, like an ignored one or an
  # Erlang module with an Elixir-style name. Once that changes, Hologram.Compiler.check_erlang_modules/1
  # lists the module, which builds it. If nothing reaches it, prune/2 drops the entry first.
  defp unbuilt_module?(module, graph_modules, module_info_plt, nil) do
    Reflection.alias?(module) and not MapSet.member?(graph_modules, module) and
      PLT.member?(module_info_plt, module)
  end

  defp unbuilt_module?(module, graph_modules, _module_info_plt, erlang_info_plt) do
    not (Reflection.alias?(module) and MapSet.member?(graph_modules, module)) and
      not PLT.member?(erlang_info_plt, module)
  end

  # The vertices of the calls whose function the graph may have no edge to: the function's dynamic
  # calls and its indirect calls, those its start functions make only with pausable execution on. A
  # protocol's function gets no indirect calls: it dispatches with a remote call on the implementation
  # module, and has edges to the implementations already.
  defp tracked_call_vertices(call_graph, mfa, clause, protocol?) do
    dynamic_calls =
      for {name, arity, kind} <- DynamicCallSites.list(clause) do
        {:dynamic_call, mfa, name, arity, kind}
      end

    indirect_calls = if protocol?, do: [], else: DynamicCallSites.list_indirect_calls(clause)

    indirect_child_starts =
      if call_graph.pausable_execution? and not protocol?,
        do: DynamicCallSites.list_indirect_child_starts(clause),
        else: []

    indirect_call_vertices =
      for {target, arg_kinds} <- indirect_calls ++ indirect_child_starts, uniq: true do
        {:indirect_call, mfa, target, arg_kinds}
      end

    dynamic_calls ++ indirect_call_vertices
  end

  # Replaces the agent's graph with what the function makes of it, keeping the modules and the reach.
  # It waits for the agent: tasks change the graph too, and the messages of different processes have
  # no guaranteed order, so a read by another process could reach the agent before a cast.
  defp update_graph(pid, fun) do
    Agent.update(pid, fn state -> %{state | graph: fun.(state.graph)} end, :infinity)
  end

  # The edges from the given function to the waiting and copy functions (see build_waiting_graph/2). A
  # gated call gives a plain edge to the function it calls, since the small graph holds no other
  # vertices, and so does an option vertex of a port's rule to the function the port calls (see
  # @ported_option_edges).
  defp waiting_edges(graph, mfa, waiting_mfas) do
    graph
    |> Digraph.outgoing_edges(mfa)
    |> Enum.map(fn
      {_source, {:gated_call, _from, _option_vertex, to}} -> {mfa, to}
      {_source, target} -> {mfa, Map.get(@ported_option_vertices, target, target)}
    end)
    |> Enum.filter(fn {_source, target} -> MapSet.member?(waiting_mfas, target) end)
  end

  # Walks the client code of all the given pages together, once and not page by page: the components it
  # reaches and the ones their server callbacks name included. Implementations for struct types are not
  # entered, as in page_client_state/5. Returns the state.
  defp walk_all_pages(graph, pages, module_info_plt, server_only_functions) do
    page_entries = Enum.flat_map(pages, &list_page_entry_mfas(&1, module_info_plt))

    initial_state =
      start_reachable_state(graph, page_entries, MapSet.new(), module_info_plt,
        enter_struct_impls?: false,
        server_only_functions: server_only_functions
      )

    templatables =
      pages ++ extract_reached_components(initial_state.reached_vertices, module_info_plt)

    expand_state_of_all_pages(graph, initial_state, templatables, [], module_info_plt)
  end

  # One round of build_chunk_reach/4, run inside the agent: walks the graph without the manually ported
  # functions from the given entries with every type they belong to reachable, on a reach of its own,
  # stopping at the functions of the given client protocols only, and returns the modules the reached
  # vertices need built (see frontier/7) and what it reached. It takes the gated calls build_reach/2
  # left and the rules it reached by name from the kept reach, since a chunk can open the first ones
  # and those rules open the chunks' own.
  defp walk_chunk_reach(
         %{graph: graph, modules: graph_modules, reach: kept_reach},
         entries_by_key,
         client_protocols,
         server_only_functions,
         module_info_plt,
         erlang_info_plt,
         pausable_execution?
       ) do
    by_name_vertices =
      FixedOptions.rules()
      |> Enum.map(&option_by_name_vertex/1)
      |> Enum.filter(&MapSet.member?(kept_reach.reached_vertices, &1))

    client_entries =
      entries_by_key
      |> Map.values()
      |> Enum.concat()
      |> Enum.concat(by_name_vertices)

    # The walk finds server code of its own, in the components it reaches.
    entries = %{client: client_entries, server: []}

    struct_types =
      entries_by_key
      |> Map.keys()
      |> Enum.filter(&is_atom/1)

    types = MapSet.new(@built_in_protocol_types ++ struct_types)

    reach =
      empty_reach()
      |> Map.put(:opaque_protocols, client_protocols)
      |> Map.put(:opaque_vertices, MapSet.new(@server_only_mfas))
      |> Map.put(:pending_gated_calls, kept_reach.pending_gated_calls)
      |> Map.put(:server_only_functions, server_only_functions)
      |> Map.put(:types, types)

    {new_reach, missing_entries} =
      graph
      |> remove_ported_vertices()
      |> expand_reach(reach, entries, module_info_plt)

    {_frontier_vertices, frontier_modules} =
      frontier(
        %{client: new_reach.reached_vertices, server: new_reach.server_vertices},
        missing_entries,
        graph_modules,
        module_info_plt,
        erlang_info_plt,
        pausable_execution?,
        server_only_functions
      )

    # What only this walk was told is left out.
    kept_new_reach =
      Map.drop(new_reach, [:opaque_protocols, :opaque_vertices, :server_only_functions])

    {frontier_modules, kept_new_reach}
  end

  # The walk of a page: the state of its client code with the templatables it found (see
  # page_client_state/5), and the state of the page's own reach, the types its server callbacks name
  # included. The options are the ones of list_page_mfas/5.
  defp walk_page(graph, page_module, analyses, module_info_plt, opts) do
    server_only_functions = server_only_functions_opt(opts, module_info_plt)

    {client_state, templatables} =
      page_client_state(graph, page_module, analyses, module_info_plt, server_only_functions)

    page_state = page_state(graph, client_state, templatables, analyses, module_info_plt)

    %{client_state: client_state, page_state: page_state, templatables: templatables}
  end

  # What the given page reaches through the implementations it can dispatch to, from the walk of the
  # page and the MFAs its page state reaches (see list_page_impl_mfas/6).
  defp walk_page_impls(graph, walk, page_mfas, analyses, module_info_plt, seeds) do
    # Put here, not in page_client_state/5: the walks of a page's own code go through these functions,
    # and the build refuses a page that reaches one (see
    # Hologram.Compiler.validate_server_only_mfas!/1). The state's server-only functions, which every
    # walk of client code stops at, stay as they are.
    bounded_state = %{walk.page_state | opaque_vertices: MapSet.new(@server_only_mfas)}

    seeded_state =
      expand_reachable_state(
        graph,
        bounded_state,
        seeds.runtime_protocol_vertices,
        module_info_plt
      )

    entered_state =
      expand_reachable_state_with_types(
        graph,
        %{seeded_state | enter_struct_impls?: true},
        seeds.types,
        module_info_plt
      )

    impl_state =
      expand_impl_state(graph, entered_state, walk.templatables, analyses, module_info_plt)

    own_mfas = MapSet.new(page_mfas)

    graph
    |> finalize_reachable_mfas(impl_state, module_info_plt)
    |> reject_hex_mfas()
    |> Enum.reject(&MapSet.member?(own_mfas, &1))
    |> Enum.sort()
  end

  # One round of build_reach/2, run inside the agent: walks the graph without the manually ported
  # functions from the given entries, the client code only up to the server-only functions, and returns
  # the modules the reached vertices need built (see frontier/7) with the entries of the next round, of the
  # same kind each: the reached vertices of those modules, taken out of the reach so that the next
  # round walks them with their calls in place, and the entries that are functions of those modules. An
  # entry that is no vertex of a built module is a function the module doesn't define, an Erlang one
  # with no edges (a hand port, or one that calls nothing) or a ported Elixir one (some runtime entries
  # are), and is dropped: it leads nowhere.
  defp walk_reach(
         %{graph: graph, modules: graph_modules, reach: reach} = state,
         entries,
         server_only_functions,
         module_info_plt,
         erlang_info_plt,
         pausable_execution?
       ) do
    bounded_reach =
      reach
      |> Map.put(:opaque_vertices, MapSet.new(@server_only_mfas))
      |> Map.put(:server_only_functions, server_only_functions)

    {expanded_reach, missing_entries} =
      graph
      |> remove_ported_vertices()
      |> expand_reach(bounded_reach, entries, module_info_plt)

    # The reach is kept and dumped, and a dump must not hold the lists of another version.
    new_reach = Map.drop(expanded_reach, [:opaque_vertices, :server_only_functions])

    new_vertices = %{
      client: MapSet.difference(new_reach.reached_vertices, reach.reached_vertices),
      server: MapSet.difference(new_reach.server_vertices, reach.server_vertices)
    }

    {frontier_vertices, frontier_modules} =
      frontier(
        new_vertices,
        missing_entries,
        graph_modules,
        module_info_plt,
        erlang_info_plt,
        pausable_execution?,
        server_only_functions
      )

    frontier_module_set = MapSet.new(frontier_modules)

    pending_entries =
      Map.new(missing_entries, fn {kind, vertices} ->
        {kind, Enum.filter(vertices, &MapSet.member?(frontier_module_set, vertex_module(&1)))}
      end)

    next_reach = %{
      new_reach
      | reached_vertices:
          MapSet.difference(new_reach.reached_vertices, MapSet.new(frontier_vertices.client)),
        server_vertices:
          MapSet.difference(new_reach.server_vertices, MapSet.new(frontier_vertices.server))
    }

    next_entries = merge_entries(frontier_vertices, pending_entries)

    {{frontier_modules, next_entries}, %{state | reach: next_reach}}
  end
end
