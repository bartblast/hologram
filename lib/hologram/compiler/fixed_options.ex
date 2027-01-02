defmodule Hologram.Compiler.FixedOptions do
  @moduledoc false

  # The rules for calls whose fixed args need less code than the function they call can reach. Some
  # library functions reach a lot of code that only one option value or format string needs, like the
  # pretty printer, which io:format/2 needs for ~p and ~P only. The rules tell which calls can need
  # such code.
  #
  # A rule has:
  #
  #   * gated calls: the calls, by caller and callee, that lead to the code only some option values
  #     need. They run only when some reached code can need all of the rule's code. A rule for a
  #     function ported by hand has none, since the port is no vertex of the graph the bundles are
  #     listed on: an edge from the rule's option vertex leads to the code instead (see
  #     @ported_option_edges in Hologram.Compiler.CallGraph). The callee can also be a vertex that
  #     leads to what OTP calls on a module the caller names, like the one of a log formatter (see
  #     log_formatter_vertex/1 there).
  #   * guarded functions, each with the arg that decides and a test for a light value, one that
  #     doesn't need the gated code. Any other value needs it, and so does one that isn't known. A
  #     function with :heavy instead of a test needs it whatever its args are, and one with
  #     :literal_replace needs it unless its pattern is a non-empty string literal and its
  #     replacement a string literal. A function can be guarded by several rules.
  #   * forwarders: library functions that pass on an arg their own caller was already checked for, so
  #     their calls of guarded functions add nothing. A function erlc or the Elixir compiler made out
  #     of another one's code, like -approved/0-lc$^0/1-0-, counts as the function its name starts
  #     with. :all stands for every function of the module.
  #   * modules: a function that names one of them as a value may call its guarded functions in a way
  #     that can't be followed, like apply(mod, fun, args). The rule's own modules are left out, as
  #     they name themselves and each other only in tags and in lists of modules to load.
  #   * options: names of options. A function that names one of them as an atom at all, also only in a
  #     pattern, can put the option in a struct or a map itself, with no call of a guarded function, so
  #     it can need the rule's code, unless it's one of the rule's forwarders.
  #
  # The rules are exact MFAs, since a rule that guesses could drop code a page needs. An arg that
  # isn't known counts as one that needs all the code, which only costs size. So does the name of a
  # called function, when the definition that calls it holds the name of a guarded function as an
  # atom. A call is not seen when the definition holds no such atom, even if it makes the name from
  # a string, and no code names one of the rule's modules or options. A rule without modules and
  # options, like :replace_args, doesn't see such a call at all, and one with only options, like
  # :syntax_colors, sees it only when the code names an option.
  #
  # A rule must save at least 10 KB gzipped on a page when it names internal functions of Elixir or
  # Erlang, which any release can change. A rule that names only public functions, like :replace_args
  # and :syntax_colors, must save at least 1 KB.
  #
  # Two kinds of calls by name don't count, since they add nothing to what other code is checked for:
  # the dispatch of a protocol's function to the implementation, and the calls of
  # @safe_by_name_callers.

  alias Hologram.Compiler.Helpers
  alias Hologram.Compiler.MFARunners

  @rules %{
    # A handler that is added, or whose whole config is set, gets logger_formatter unless the config
    # has another formatter. Without the rule any code that changes a setting of the logger reaches it, even
    # one that only sets the level, which has 26 KB gzipped more on its page then. The config of the
    # logger itself and the one of its proxy have no formatter.
    default_formatter: %{
      gated: [
        {{:logger_server, :default_config, 1}, {:logger_formatter, :"$otp", 3}}
      ],
      guarded: %{
        {:logger_server, :add_handler, 3} => :heavy,
        {:logger_server, :set_config, 2} => {0, :no_handler}
      },
      forwarders: [],
      modules: [],
      options: []
    },
    # Logger's translator turns the reports of OTP into the ones an app's handlers get on the server. The
    # client's filter gives the default handler its texts without it, so only a page that can add a
    # handler, change a handler's config or add a translator needs it, 29 KB gzipped. So does one that
    # sets the logger's own list of filters, like by removing a translator, since a filter after the
    # translator gets its reports. Another change to the config of the logger itself or of its proxy, like setting
    # the level, doesn't need it, unless it takes a map that isn't known when compiling.
    log_translator: %{
      gated: [
        {{:hologram_logger, :translate_with_logger, 2}, {Logger.Utils, :translator, 2}}
      ],
      guarded: %{
        {Logger, :add_translator, 1} => :heavy,
        {:logger, :set_primary_config, 1} => {0, :no_filters},
        {:logger, :set_primary_config, 2} => {0, :no_filters},
        {:logger, :update_primary_config, 1} => {0, :no_filters},
        {:logger_server, :add_filter, 2} => {0, :no_handler},
        {:logger_server, :add_handler, 3} => :heavy,
        {:logger_server, :set_config, 2} => {0, :no_handler},
        {:logger_server, :set_config, 3} => {0, :no_handler},
        {:logger_server, :update_config, 2} => {0, :no_handler},
        {:logger_server, :update_config, 3} => {0, :no_handler}
      },
      forwarders: [],
      modules: [],
      options: []
    },
    # OTP's logger removes a handler or a filter that fails, which needs the logger's server and
    # gen_server, 37 KB gzipped on a page that logs. The handler and the filters every page starts with
    # never fail (see lib/hologram/logger.ex), and only the guarded functions, which the setters of
    # :logger call, can add others. Setting a module's level can't. The debug message about the failure
    # isn't gated, since the client's own handler logs its formatter's errors with the same function.
    # The handler and the filters a page starts with don't wait on their own either, so only a page that
    # can add others needs the process that runs them for the code that can't wait.
    logger_settings: %{
      gated: [
        {{:hologram_logger, :log_allowed, 3}, {:hologram_logger, :log_with_app_settings, 3}},
        {{:logger_backend, :call_handlers, 3}, {:logger, :internal_log, 2}},
        {{:logger_backend, :call_handlers, 3}, {:logger, :remove_handler, 1}},
        {{:logger_backend, :handle_filter_failed, 4}, {:logger, :internal_log, 2}},
        {{:logger_backend, :handle_filter_failed, 4}, {:logger_server, :remove_filter, 2}}
      ],
      guarded: %{
        {:logger_server, :add_filter, 2} => :heavy,
        {:logger_server, :add_handler, 3} => :heavy,
        {:logger_server, :set_config, 2} => :heavy,
        {:logger_server, :set_config, 3} => :heavy,
        {:logger_server, :update_config, 2} => :heavy,
        {:logger_server, :update_config, 3} => :heavy
      },
      forwarders: [],
      # Naming :logger is no sign, since code that reads its app env names it too.
      modules: [],
      options: []
    },
    # The pretty printer runs for ~p and ~P, and for the chars_limit option.
    pretty_print: %{
      gated: [
        {{:io_lib, :write, 5}, {:io_lib_pretty, :intermediate, 7}},
        {{:io_lib, :write, 5}, {:io_lib_pretty, :write, 1}},
        {{:io_lib, :write_bin, 5}, {:io_lib_pretty, :intermediate, 7}},
        {{:io_lib, :write_bin, 5}, {:io_lib_pretty, :write, 2}},
        {{:io_lib_format, :print, 12}, {:io_lib_pretty, :print, 2}},
        {{:io_lib_format, :print, 12}, {:io_lib_pretty, :print_bin, 2}}
      ],
      # io_lib_format:fwrite_g/1 and indentation/2 are left out, since they print no term.
      # io_lib:write1/4 calls the first one for floats, so guarding it would make every format heavy.
      guarded: %{
        {:io, :format, 1} => {0, :light_format},
        {:io, :format, 2} => {0, :light_format},
        {:io, :format, 3} => {1, :light_format},
        {:io, :fwrite, 1} => {0, :light_format},
        {:io, :fwrite, 2} => {0, :light_format},
        {:io, :fwrite, 3} => {1, :light_format},
        {:io, :request, 1} => :heavy,
        {:io, :request, 2} => :heavy,
        {:io, :requests, 1} => :heavy,
        {:io, :requests, 2} => :heavy,
        {:io_lib, :bformat, 2} => {0, :light_format},
        {:io_lib, :bformat, 3} => :heavy,
        {:io_lib, :bfwrite, 2} => {0, :light_format},
        {:io_lib, :bfwrite, 3} => :heavy,
        {:io_lib, :build_text, 1} => :heavy,
        {:io_lib, :build_text, 2} => :heavy,
        {:io_lib, :bwrite, 2} => :heavy,
        {:io_lib, :format, 2} => {0, :light_format},
        {:io_lib, :format, 3} => :heavy,
        {:io_lib, :fwrite, 2} => {0, :light_format},
        {:io_lib, :fwrite, 3} => :heavy,
        {:io_lib, :scan_format, 2} => :heavy,
        {:io_lib, :unscan_format, 1} => :heavy,
        {:io_lib, :write, 2} => {1, :integer},
        {:io_lib, :write, 5} => :heavy,
        {:io_lib, :write_bin, 5} => :heavy,
        {:io_lib_format, :build, 1} => :heavy,
        {:io_lib_format, :build, 2} => :heavy,
        {:io_lib_format, :build_bin, 1} => :heavy,
        {:io_lib_format, :build_bin, 2} => :heavy,
        {:io_lib_format, :fwrite, 2} => :heavy,
        {:io_lib_format, :fwrite, 3} => :heavy,
        {:io_lib_format, :fwrite_bin, 2} => :heavy,
        {:io_lib_format, :fwrite_bin, 3} => :heavy,
        {:io_lib_format, :scan, 2} => :heavy,
        {:io_lib_format, :unscan, 1} => :heavy
      },
      # The rest of io_lib isn't here: do_format_prompt/2 passes on a ~p format its caller builds.
      forwarders: [
        {:io_lib, :bformat, 2},
        {:io_lib, :bformat, 3},
        {:io_lib, :bfwrite, 2},
        {:io_lib, :bfwrite, 3},
        {:io_lib, :bwrite, 2},
        {:io_lib, :format, 2},
        {:io_lib, :format, 3},
        {:io_lib, :fwrite, 2},
        {:io_lib, :fwrite, 3},
        {:io_lib, :write, 2},
        {:io_lib_format, :all}
      ],
      modules: [:io, :io_lib, :io_lib_format],
      options: []
    },
    # Evaluating qlc:q/1,2 on a list comprehension in Erlang's abstract code transforms it first, which
    # needs qlc, qlc_pt and code only they call, over 130 KB gzipped on a page that calls
    # Code.eval_string/1. Of the Elixir code that is evaluated only a for over a bitstring gets there, and
    # it raises anyway, since qlc needs the bindings as a list and Elixir has them in a map. Elixir gives
    # a list only in elixir_erl:definition_to_anonymous/5, which only defmodule needs. In Elixir 1.19
    # elixir:eval_forms/4 calls erl_eval itself, and in 1.20 elixir:erl_eval/3 does.
    qlc_query: %{
      gated: [
        {{:erl_eval, :expr, 6}, {:qlc, :transform_from_evaluator, 2}}
      ],
      guarded: %{
        {:erl_eval, :eval_str, 1} => :heavy,
        {:erl_eval, :expr, 2} => :heavy,
        {:erl_eval, :expr, 3} => :heavy,
        {:erl_eval, :expr, 4} => :heavy,
        {:erl_eval, :expr, 5} => :heavy,
        {:erl_eval, :expr_list, 2} => :heavy,
        {:erl_eval, :expr_list, 3} => :heavy,
        {:erl_eval, :expr_list, 4} => :heavy,
        {:erl_eval, :exprs, 2} => :heavy,
        {:erl_eval, :exprs, 3} => :heavy,
        {:erl_eval, :exprs, 4} => :heavy
      },
      # Exception evaluates only the patterns and guards of a function's clauses.
      forwarders: [
        {Exception, :all},
        {:elixir, :erl_eval, 3},
        {:elixir, :eval_forms, 4},
        {:elixir_erl, :definition_to_anonymous, 5},
        {:erl_eval, :all}
      ],
      modules: [:erl_eval],
      options: []
    },
    # The port of String.replace/3 calls String.replace/4 for any args but strings with a non-empty
    # pattern. A subject that isn't a string doesn't count, since the port raises that error itself.
    # Naming String isn't a sign: Elixir's own code that every app runs names it, so the runtime would
    # get String.replace/4.
    replace_args: %{
      gated: [],
      guarded: %{{String, :replace, 3} => :literal_replace},
      forwarders: [],
      modules: [],
      options: []
    },
    # The port of Inspect.Algebra.color_doc/3 calls :io._format_ansi_fragment/1, a private port, when the
    # options have a color. An empty syntax_colors counts too, since the option's name is a sign by itself.
    syntax_colors: %{
      gated: [],
      guarded: %{
        {IO, :inspect, 2} => {1, :no_syntax_colors},
        {IO, :inspect, 3} => {2, :no_syntax_colors},
        {Inspect.Opts, :new, 1} => {0, :no_syntax_colors},
        {Kernel, :inspect, 2} => {1, :no_syntax_colors}
      },
      forwarders: [
        {Inspect.Opts, :all},
        {IO, :inspect, 2},
        {IO, :inspect, 3},
        {Kernel, :inspect, 2},
        # Passes on the options of Logger's env, which come from the code that set them.
        {:hologram_logger, :inspect_report, 1}
      ],
      modules: [],
      options: [:syntax_colors]
    },
    # The error for an unknown feature has a formatter that uses ~p. Writing any atom reaches the
    # functions that raise it, but only with the features OTP itself lists. collect_features/1 does
    # in OTP 28 what approved/0 does in OTP 29.
    unknown_feature: %{
      gated: [
        {{:erl_features, :info, 1}, {:erl_features, :format_error, 2}},
        {{:erl_features, :keywords, 1}, {:erl_features, :format_error, 2}}
      ],
      guarded: %{
        {:erl_features, :info, 1} => :heavy,
        {:erl_features, :keywords, 1} => :heavy,
        {:erl_features, :long, 1} => :heavy,
        {:erl_features, :short, 1} => :heavy
      },
      forwarders: [
        {:erl_features, :approved, 0},
        {:erl_features, :collect_features, 1},
        {:erl_features, :configurable, 0}
      ],
      modules: [:erl_features],
      options: []
    }
  }

  @gated_calls for {rule, %{gated: calls}} <- @rules, call <- calls, into: %{}, do: {call, rule}

  # The rules are sorted, so that the signs of a call always have the same order.
  @guarded_functions @rules
                     |> Enum.sort()
                     |> Enum.flat_map(fn {rule, %{guarded: functions}} ->
                       Enum.map(functions, fn {mfa, test} -> {mfa, {rule, test}} end)
                     end)
                     |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

  @guarded_names @guarded_functions
                 |> Map.keys()
                 |> Enum.group_by(fn {_module, function, _arity} -> function end)

  # The name and arity are text, as in the names of the functions made out of a function's code.
  @forwarders for {rule, %{forwarders: forwarders}} <- @rules,
                  forwarder <- forwarders,
                  into: MapSet.new(),
                  do:
                    (case forwarder do
                       {module, :all} -> {rule, module}
                       {module, function, arity} -> {rule, module, "#{function}/#{arity}"}
                     end)

  @module_rules for {rule, %{modules: modules}} <- @rules,
                    module <- modules,
                    into: %{},
                    do: {module, rule}

  @option_rules for {rule, %{options: options}} <- @rules,
                    option <- options,
                    into: %{},
                    do: {option, rule}

  # The functions that make a fun of the function their args name: the module, the function and its
  # arity.
  @capturing_mfas [{:erlang, :make_fun, 3}, {Function, :capture, 3}]

  # The names of the functions that run, or make a fun of, the function their args name, whatever their
  # arity.
  @naming_functions for {module, function, _arity} <-
                          [{:erlang, :apply, 3} | @capturing_mfas] ++ MFARunners.functions(),
                        into: %{},
                        do: {{module, function}, true}

  # Library functions whose calls by name, and the rules' modules they name, are no sign:
  #
  #   * Ecto.Type.format/1 calls format/1 of the module of a parameterized type. The exception/1 of
  #     Ecto.CastError calls it, so each app with Ecto has it in a chunk.
  #   * file:write/2 and file_io_server:put_chars/3 call the module of a #file_descriptor{} record,
  #     which is a module with file operations, like raw_file_io.
  #   * The other functions of file_io_server, the process of a file device, run the function an io
  #     request names, or pass it on. The request comes from a function of :io, whose callers are
  #     checked for the format themselves, or from code that names io_lib in it, which is a sign of
  #     its own. The io_lib they name is only for io_lib:get_until/4, which isn't guarded.
  #   * erl_error:format_fun/2 and the fun in proc_lib:format_exception/5 only compare erl_eval with the
  #     module of a fun or a stack frame. Code that prints errors reaches them, evaluated code too.
  #   * erl_lint:is_format_function/2 only compares io and io_lib with the module of a call in the code
  #     it checks. Evaluated code reaches it.
  #   * hologram_logger:try_format/3 calls format/2 of a log handler's formatter with a log event, which
  #     is no format string. Any chunk that logs has it, so as a sign it would turn the rule off for
  #     every page. Its own ~p is still one.
  @safe_by_name_callers [
    {Ecto.Type, :format, 1},
    {:erl_error, :format_fun, 2},
    {:erl_lint, :is_format_function, 2},
    {:file, :write, 2},
    {:file_io_server, :get_chars_apply, 7},
    {:file_io_server, :get_chars_empty, 6},
    {:file_io_server, :get_chars_notempty, 6},
    {:file_io_server, :invalid_unicode_error, 4},
    {:file_io_server, :io_request, 2},
    {:file_io_server, :put_chars, 3},
    {:hologram_logger, :try_format, 3},
    {:proc_lib, :"-format_exception/5-fun-0-", 3}
  ]

  # The control chars of a format that don't print with the pretty printer.
  @light_control_chars ~c"wWsefgbBxX+#c~ni"

  @type rule ::
          :default_formatter
          | :log_translator
          | :logger_settings
          | :pretty_print
          | :qlc_query
          | :replace_args
          | :syntax_colors
          | :unknown_feature

  # What a call's args, its module or its function name are known to be: a term written in the code,
  # a list or a tuple with a known number of elements, the module a protocol's impl_for!/1 returned,
  # or anything else.
  @type value ::
          {:fixed, term} | {:list, [value]} | {:tuple, [value]} | :implementation | :unknown

  # The module, the function name and the args of a function that the args of another call name.
  @type named_call :: {value, value, [value] | :unknown}

  # A sign that a function can need the gated code of a rule: it calls a guarded function or names one
  # of the rule's options, or it calls a guarded function by a name alone or names one of the rule's
  # modules, and then the guarded function may not be in the function's own bundle.
  @type sign :: {:option, rule} | {:option_by_name, rule}

  @doc """
  Returns the signs of an atom the given function names: as a module of a rule, or as an option of one.
  """
  @spec atom_signs(mfa, atom) :: [sign]
  def atom_signs(from, atom), do: module_signs(from, atom) ++ option_signs(from, atom)

  @doc """
  Returns the signs of a call the given function makes, with what's known of the called module, the
  called function's name and the args, `:unknown` when not even their number is known. The module is
  `:implementation` when it's the one a protocol's `impl_for!/1` returned.

  A call with a known module is checked against the guarded functions of that module, and one with
  only the name known against all the guarded functions with that name. A protocol's function that
  calls the implementation's function of the same name and arity calls no guarded function.
  """
  @spec call_signs(mfa, value, value, [value] | :unknown) :: [sign]
  def call_signs(from, {:fixed, module}, {:fixed, function}, args) do
    for {^module, _function, _arity} = mfa <- Map.get(@guarded_names, function, []),
        rule <- heavy_call_rules(mfa, args),
        not forwarder?(rule, from),
        uniq: true,
        do: {:option, rule}
  end

  def call_signs(from, _module, {:fixed, _function}, _args) when from in @safe_by_name_callers,
    do: []

  def call_signs({_module, function, arity}, :implementation, {:fixed, function}, args)
      when length(args) == arity,
      do: []

  def call_signs(_from, _module, {:fixed, function}, args) do
    for mfa <- Map.get(@guarded_names, function, []),
        rule <- heavy_call_rules(mfa, args),
        uniq: true,
        do: {:option_by_name, rule}
  end

  def call_signs(_from, _module, _function, _args), do: []

  @doc """
  Returns the rule that gates the call of the second function in the first one, or nil when the call
  isn't gated. The second one can also be a vertex shaped like an MFA (see
  `Hologram.Compiler.CallGraph.log_formatter_vertex/1`).
  """
  @spec gated_call_rule(mfa, mfa) :: rule | nil
  def gated_call_rule(from, to), do: @gated_calls[{from, to}]

  @doc """
  Returns the gated calls of all rules, as `{caller, callee}` tuples.
  """
  @spec gated_calls :: [{mfa, mfa}]
  def gated_calls, do: Map.keys(@gated_calls)

  @doc """
  Returns the guarded functions of the given rule.
  """
  @spec guarded_functions(rule) :: [mfa]
  def guarded_functions(rule), do: Map.keys(@rules[rule].guarded)

  @doc """
  Returns the signs of a call of a function that the args of another call name, as `split_named/2`
  returns it. When its name isn't known, it's checked with each of the given names.
  """
  @spec named_call_signs(mfa, named_call, Enumerable.t(atom)) :: [sign]
  def named_call_signs(from, {module, {:fixed, function}, args}, _names),
    do: call_signs(from, module, {:fixed, function}, args)

  def named_call_signs(from, {module, :unknown, args}, names) do
    names
    |> Enum.flat_map(&call_signs(from, module, {:fixed, &1}, args))
    |> Enum.uniq()
  end

  def named_call_signs(_from, _named_call, _names), do: []

  @doc """
  Returns the names of all rules.
  """
  @spec rules :: [rule]
  def rules, do: Map.keys(@rules)

  @doc """
  Returns the name and arity, as text, of the function in whose code the given one is written: the
  function itself, or the one the compiler made it out of.
  """
  @spec source_function(atom, arity) :: String.t()
  def source_function(function, arity) do
    case Helpers.split_nested_function_name(function) do
      {source_name, source_arity} -> "#{source_name}/#{source_arity}"
      nil -> "#{function}/#{arity}"
    end
  end

  @doc """
  Returns the calls the args of the given function name, when it runs, or makes a fun of, a function
  its args name, like `:erlang.apply/3`, one in `Hologram.Compiler.MFARunners` or
  `:erlang.make_fun/3`. Returns nil for any other function.

  When the function takes the names in a tuple and the code doesn't show it, that call has everything
  unknown.

  A named function can itself run, or make a fun of, a function its args name, like in
  `Task.start(:timer, :tc, [:io, :format, args])`. The calls it names follow its own, to any depth. When
  its args aren't known, one with everything unknown does.

  A function that runs another one is known only by its written module: in
  `Task.start(mod, :tc, [:io, :format, args])` the call of `:tc` is returned, but not the one it makes.
  A rule's module named as a value, like `:io` here, is still a sign (see `atom_signs/2`).
  """
  @spec split_named(mfa, [value]) :: [named_call, ...] | nil
  def split_named(mfa, args) do
    if named_calls = named_calls(mfa, args),
      do: Enum.flat_map(named_calls, &[&1 | calls_run_by(&1)])
  end

  # The calls that the args of a function named by another call name.
  defp calls_run_by({{:fixed, module}, {:fixed, function}, args}) when is_list(args),
    do: split_named({module, function, length(args)}, args) || []

  defp calls_run_by({{:fixed, module}, {:fixed, function}, :unknown})
       when is_map_key(@naming_functions, {module, function}),
       do: [{:unknown, :unknown, :unknown}]

  defp calls_run_by(_named_call), do: []

  defp forwarder?(rule, {module, function, arity}) do
    MapSet.member?(@forwarders, {rule, module}) or
      MapSet.member?(@forwarders, {rule, module, source_function(function, arity)})
  end

  # The rules of a guarded function whose gated code a call of it with the given args can need.
  defp heavy_call_rules({_module, _function, arity} = mfa, args) do
    for {rule, test} <- Map.fetch!(@guarded_functions, mfa),
        args == :unknown or (length(args) == arity and not light_args?(test, args)),
        do: rule
  end

  defp light_args?(:heavy, _args), do: false

  defp light_args?(:literal_replace, [_subject, {:fixed, pattern}, {:fixed, replacement}]),
    do: is_binary(pattern) and pattern != "" and is_binary(replacement)

  defp light_args?(:literal_replace, _args), do: false

  defp light_args?({index, :no_syntax_colors}, args) do
    options = Enum.at(args, index)

    case shape(options) do
      {:list, items} -> Enum.all?(items, &other_option?(&1, :syntax_colors))
      _unknown -> false
    end
  end

  defp light_args?({index, test}, args) do
    case Enum.at(args, index) do
      {:fixed, value} -> light_value?(test, value)
      _unknown -> false
    end
  end

  # Reads a format as io_lib_format:scan/2 does. An element that isn't a char isn't light, since a
  # charlist format can also hold control sequences that are already scanned, as maps.
  defp light_format?([?~ | rest]) do
    after_modifiers =
      rest
      |> skip_width()
      |> skip_precision()
      |> skip_pad_char()
      |> Enum.drop_while(&(&1 in ~c"tlkK"))

    case after_modifiers do
      [char | new_rest] when char in @light_control_chars -> light_format?(new_rest)
      _heavy_or_invalid -> false
    end
  end

  defp light_format?([char | rest]) when is_integer(char), do: light_format?(rest)

  defp light_format?(rest), do: rest == []

  defp light_value?(:integer, value), do: is_integer(value)

  defp light_value?(:light_format, value) when is_atom(value) do
    value
    |> Atom.to_charlist()
    |> light_format?()
  end

  defp light_value?(:light_format, value) when is_binary(value) do
    value
    |> :binary.bin_to_list()
    |> light_format?()
  end

  defp light_value?(:light_format, value) when is_list(value),
    do: not List.improper?(value) and light_format?(value)

  defp light_value?(:light_format, _value), do: false

  # A key of the logger's own config, or a map with some of them.
  defp light_value?(:no_filters, value),
    do: value != :filters and not (is_map(value) and is_map_key(value, :filters))

  # What logger_server sets the config of: the logger itself, its proxy or a handler.
  defp light_value?(:no_handler, value), do: value in [:primary, :proxy]

  # The args a function gets from an args list, after the given number of front args.
  defp list_values(args_list, front_args \\ 0) do
    case shape(args_list) do
      {:list, values} -> List.duplicate(:unknown, front_args) ++ values
      _unknown -> :unknown
    end
  end

  defp module_signs(from, _atom) when from in @safe_by_name_callers, do: []

  defp module_signs({from_module, _function, _arity}, atom) do
    case @module_rules do
      %{^atom => rule} ->
        if @module_rules[from_module] == rule, do: [], else: [{:option_by_name, rule}]

      _no_rule ->
        []
    end
  end

  # The calls the args of the given function name, without those that the named functions name.
  defp named_calls({:erlang, :apply, 3}, [module, function, args_list]),
    do: [{module, function, list_values(args_list)}]

  defp named_calls(mfa, [module, function, arity]) when mfa in @capturing_mfas do
    case arity do
      {:fixed, number} when number in 0..255 ->
        [{module, function, List.duplicate(:unknown, number)}]

      _unknown ->
        [{module, function, :unknown}]
    end
  end

  defp named_calls({runner_module, runner_function, _arity} = mfa, args) do
    case MFARunners.split(runner_module, runner_function, args, &shape/1) do
      nil ->
        nil

      {named_calls, other_args} ->
        calls =
          Enum.map(named_calls, fn {module, function, args_list, front_args} ->
            {module, function, list_values(args_list, front_args)}
          end)

        # The other args of rpc:parallel_eval/1 are the tuples the code doesn't show.
        if calls == [] or (mfa == {:rpc, :parallel_eval, 1} and other_args != []),
          do: [{:unknown, :unknown, :unknown} | calls],
          else: calls
    end
  end

  defp option_signs(from, atom) do
    case @option_rules do
      %{^atom => rule} -> if forwarder?(rule, from), do: [], else: [{:option, rule}]
      _no_rule -> []
    end
  end

  # Whether an item of an options list is a pair with a known key other than the given one. Its value
  # can be unknown.
  defp other_option?(item, option) do
    case shape(item) do
      {:tuple, [{:fixed, key}, _value]} -> key != option
      _unknown -> false
    end
  end

  # What a value shows of an arg (see Hologram.Compiler.MFARunners).
  defp shape({:fixed, atom}) when is_atom(atom), do: {:atom, atom}

  defp shape({:fixed, list}) when is_list(list) do
    if List.improper?(list), do: nil, else: {:list, Enum.map(list, &{:fixed, &1})}
  end

  defp shape({:fixed, tuple}) when is_tuple(tuple) do
    elements = Tuple.to_list(tuple)
    {:tuple, Enum.map(elements, &{:fixed, &1})}
  end

  defp shape({kind, _values} = value) when kind in [:list, :tuple], do: value

  defp shape(_value), do: nil

  defp skip_number([?* | rest]), do: rest

  defp skip_number(format), do: Enum.drop_while(format, &(&1 in ?0..?9))

  defp skip_pad_char([?., _char | rest]), do: rest

  defp skip_pad_char(format), do: format

  defp skip_precision([?. | rest]), do: skip_number(rest)

  defp skip_precision(format), do: format

  defp skip_width([?- | rest]), do: skip_number(rest)

  defp skip_width(format), do: skip_number(format)
end
