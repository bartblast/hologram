defmodule Hologram.Compiler.Bytecode.Differential.LoggerServerTest do
  # Not async: a test boots a VM of its own, which can time out while other tests load the machine.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Test.BytecodeRunner,
    only: [compile_erlang: 1, ported_functions_js: 0, run_js: 4]

  import Hologram.Test.Differential
  import Hologram.Test.OtpModules

  alias Hologram.Compiler.CallGraph
  alias Hologram.Test.BytecodeRunner
  alias Hologram.Test.Fixtures.Compiler.Bytecode.Module12

  @moduletag :tmp_dir

  # The Elixir modules the client's log handler uses.
  @logger_elixir_modules [
    Enum,
    Inspect.Algebra,
    Inspect.Opts,
    Kernel,
    Logger,
    Logger.Utils,
    Map,
    Process
  ]

  @settings_source ~S"""
  -module(logger_server_test_settings).
  -export([errors/0, filters/0, levels/0, metadata/0, module_levels/0, replaced/0, stop/2]).
  stop(_Event, _Arg) -> stop.
  levels() ->
    Set = logger:set_primary_config(level, error),
    #{level := Level} = logger:get_primary_config(),
    Allowed = {logger:allow(error, my_module), logger:allow(warning, my_module)},
    Updated = logger:update_primary_config(#{level => debug}),
    #{level := NewLevel} = logger:get_primary_config(),
    {Set, Level, Allowed, Updated, NewLevel, logger:allow(debug, my_module)}.
  metadata() ->
    Set = logger:set_primary_config(metadata, #{a => 1}),
    #{metadata := Metadata} = logger:get_primary_config(),
    Updated = logger:update_primary_config(#{metadata => #{b => 2}}),
    #{metadata := NewMetadata} = logger:get_primary_config(),
    {Set, Metadata, Updated, NewMetadata}.
  module_levels() ->
    ok = logger:set_primary_config(level, error),
    Set = logger:set_module_level([module_a, module_b], debug),
    Levels = {logger:get_module_level(), logger:get_module_level(module_a)},
    Allowed = {logger:allow(debug, module_a), logger:allow(debug, module_c)},
    UnsetOne = logger:unset_module_level(module_a),
    LevelsAfterOne = {logger:get_module_level(), logger:allow(debug, module_a)},
    UnsetAll = logger:unset_module_level(),
    {Set, Levels, Allowed, UnsetOne, LevelsAfterOne, UnsetAll, logger:get_module_level()}.
  filters() ->
    ok = logger:set_primary_config(filters, []),
    Filter = {fun logger_server_test_settings:stop/2, my_arg},
    Added = logger:add_primary_filter(my_filter, Filter),
    AddedAgain = logger:add_primary_filter(my_filter, Filter),
    Ids = filter_ids(),
    ok = logger:add_primary_filter(other_filter, Filter),
    NewIds = filter_ids(),
    Removed = logger:remove_primary_filter(my_filter),
    RemovedAgain = logger:remove_primary_filter(my_filter),
    {Added, AddedAgain, Ids, NewIds, Removed, RemovedAgain, filter_ids()}.
  replaced() ->
    Set = logger:set_primary_config(#{level => warning, filter_default => stop}),
    {Set, logger:get_primary_config()}.
  errors() ->
    [
      logger:set_primary_config(level, my_level),
      logger:set_primary_config(my_key, 1),
      logger:set_primary_config(my_config),
      logger:update_primary_config(#{filter_default => my_default}),
      logger:add_primary_filter(my_filter, not_a_filter),
      logger:set_module_level(my_module, my_level),
      logger:set_module_level([1], debug),
      logger:unset_module_level([1]),
      logger:get_handler_config(my_handler),
      logger:set_handler_config(my_handler, level, debug),
      logger:set_handler_config(default, level, my_level),
      logger:update_handler_config(my_handler, #{level => debug}),
      logger:update_formatter_config(my_handler, #{a => 1}),
      logger:update_formatter_config(default, my_config),
      logger:add_handler_filter(my_handler, my_filter, {fun logger_server_test_settings:stop/2, 1}),
      logger:remove_handler_filter(my_handler, my_filter),
      logger:remove_handler(my_handler)
    ].
  filter_ids() ->
    #{filters := Filters} = logger:get_primary_config(),
    [Id || {Id, _Filter} <- Filters].
  """

  # The functions of :logger the source calls.
  @settings_mfas [
    {:logger, :add_handler_filter, 3},
    {:logger, :add_primary_filter, 2},
    {:logger, :allow, 2},
    {:logger, :get_handler_config, 1},
    {:logger, :get_module_level, 0},
    {:logger, :get_module_level, 1},
    {:logger, :get_primary_config, 0},
    {:logger, :remove_handler, 1},
    {:logger, :remove_handler_filter, 2},
    {:logger, :remove_primary_filter, 1},
    {:logger, :set_handler_config, 3},
    {:logger, :set_module_level, 2},
    {:logger, :set_primary_config, 1},
    {:logger, :set_primary_config, 2},
    {:logger, :unset_module_level, 0},
    {:logger, :unset_module_level, 1},
    {:logger, :update_formatter_config, 2},
    {:logger, :update_handler_config, 2},
    {:logger, :update_primary_config, 1}
  ]

  # A call on the client starts with the initial settings, so each one silences the default handler.
  @handlers_source ~S"""
  -module(logger_server_test_handlers).
  -export([added_by_funs/0, changed/0, events/0, filtered/0, formatted/0]).
  -export([log_only/0, old_callback/0, rejected/0, stop_tagged/2, waits/0]).
  events() ->
    only_my_handler(),
    Added = add(logger_server_test_full_handler, #{level => notice}),
    logger:info("below the level"),
    logger:error("text"),
    logger:warning("~p and ~s", [1, "two"], #{my_key => 1}),
    logger:notice(#{a => 1}),
    logger:log(alert, [{b, 2}], #{domain => [my_domain]}),
    Ids = lists:sort(logger:get_handler_ids()),
    Removed = logger:remove_handler(my_handler),
    logger:error("after the handler"),
    {Added, Ids, Removed, received()}.
  filtered() ->
    only_my_handler(),
    Filter = {fun logger_server_test_handlers:stop_tagged/2, my_tag},
    ok = add(logger_server_test_full_handler, #{filters => [{my_filter, Filter}]}),
    logger:error("stopped", #{tag => my_tag}),
    logger:error("let through"),
    ok = logger:remove_handler_filter(my_handler, my_filter),
    logger:error("let through too", #{tag => my_tag}),
    ok = logger:set_handler_config(my_handler, filter_default, stop),
    logger:error("stopped by default"),
    ok = logger:remove_handler(my_handler),
    received().
  stop_tagged(#{meta := #{tag := Tag}}, Tag) -> stop;
  stop_tagged(_Event, _Tag) -> ignore.
  changed() ->
    only_my_handler(),
    ok = add(logger_server_test_full_handler, #{secret => 1}),
    Initial = config(),
    SetKey = logger:set_handler_config(my_handler, level, error),
    Updated = logger:update_handler_config(my_handler, #{my_key => 1}),
    UpdatedConfig = config(),
    Rejected = logger:set_handler_config(my_handler, my_key, rejected),
    Set = logger:set_handler_config(my_handler, #{config => #{to => self()}, level => info}),
    SetConfig = config(),
    ok = logger:remove_handler(my_handler),
    {Initial, SetKey, Updated, UpdatedConfig, Rejected, Set, SetConfig, received()}.
  log_only() ->
    only_my_handler(),
    Added = logger:add_handler(my_handler, logger_server_test_log_only, #{config => #{to => self()}}),
    AddedAgain = logger:add_handler(my_handler, logger_server_test_log_only, #{}),
    Changed = logger:set_handler_config(my_handler, level, error),
    logger:warning("below the level"),
    logger:error("text"),
    Config = config(),
    Removed = logger:remove_handler(my_handler),
    {Added, AddedAgain, Changed, Config, Removed, logger:get_handler_config(my_handler), received()}.
  old_callback() ->
    only_my_handler(),
    ok = logger:add_handler(my_handler, logger_server_test_old_callback, #{}),
    Changed = logger:set_handler_config(my_handler, my_key, 1),
    Config = config(),
    ok = logger:remove_handler(my_handler),
    {Changed, Config}.
  rejected() ->
    only_my_handler(),
    Results = [
      add(logger_server_test_full_handler, #{error => my_reason}),
      logger:add_handler(my_handler, lists, #{}),
      logger:add_handler(my_handler, logger_server_test_no_module, #{}),
      logger:add_handler(my_handler, logger_server_test_log_only, #{level => my_level})
    ],
    {Results, logger:get_handler_config(my_handler), received()}.
  formatted() ->
    only_my_handler(),
    ok = logger:add_handler(my_handler, logger_server_test_printer, #{config => #{to => self()}}),
    {ok, #{formatter := Default}} = logger:get_handler_config(my_handler),
    ok = logger:update_formatter_config(my_handler, #{template => [level, ": ", msg, my_key]}),
    logger:error("~p", [{1, two}], #{my_key => "!"}),
    logger:warning(#{a => 1}),
    BadConfig = logger:set_handler_config(my_handler, formatter, {logger_server_test_formatter, bad}),
    Formatter = {logger_server_test_formatter, #{prefix => "> "}},
    ok = logger:set_handler_config(my_handler, formatter, Formatter),
    logger:error("text"),
    ok = logger:remove_handler(my_handler),
    {Default, BadConfig, received()}.
  added_by_funs() ->
    only_my_handler(),
    Handlers = [{my_handler, logger_server_test_fun_handler}],
    Formatters = [{logger_server_test_fun_formatter, my_config}],
    Config = #{config => #{to => self()}},
    Added = lists:map(fun({Id, Module}) -> logger:add_handler(Id, Module, Config) end, Handlers),
    SetFormatter = fun(Value) -> logger:set_handler_config(my_handler, formatter, Value) end,
    Set = lists:map(SetFormatter, Formatters),
    logger:error("text"),
    ok = logger:remove_handler(my_handler),
    {Added, Set, received()}.
  waits() ->
    only_my_handler(),
    Echo = spawn(fun() -> receive {From, Msg} -> From ! {self(), Msg} end end),
    Config = #{echo => Echo, to => self()},
    ok = logger:add_handler(my_handler, logger_server_test_waiting, #{config => Config}),
    ok = logger:error("text"),
    ok = logger:remove_handler(my_handler),
    received().
  only_my_handler() ->
    ok = logger:set_primary_config(level, all),
    ok = logger:set_handler_config(default, level, none).
  add(Module, Config) ->
    OwnConfig = maps:with([error], Config),
    HandlerConfig = maps:without([error], Config),
    logger:add_handler(my_handler, Module, HandlerConfig#{config => OwnConfig#{to => self()}}).
  config() ->
    {ok, Config} = logger:get_handler_config(my_handler),
    maps:remove(config, Config).
  received() -> receive Msg -> [Msg | received()] after 0 -> [] end.
  """

  # None of them declares a behaviour of the logger.
  @handler_modules [
    logger_server_test_fun_formatter: ~S"""
    -module(logger_server_test_fun_formatter).
    -export([format/2]).
    format(#{msg := {string, Text}}, my_config) -> ["fun ", Text].
    """,
    logger_server_test_fun_handler: ~S"""
    -module(logger_server_test_fun_handler).
    -export([log/2]).
    log(Event, #{config := #{to := Pid}, formatter := {Module, Config}}) ->
      Pid ! Module:format(Event, Config).
    """,
    logger_server_test_formatter: ~S"""
    -module(logger_server_test_formatter).
    -export([check_config/1, format/2]).
    check_config(#{prefix := _Prefix}) -> ok;
    check_config(Config) -> {error, {my_bad_config, Config}}.
    format(#{level := Level, msg := {string, Text}}, #{prefix := Prefix}) ->
      [Prefix, atom_to_list(Level), $\s, Text].
    """,
    logger_server_test_full_handler: ~S"""
    -module(logger_server_test_full_handler).
    -export([adding_handler/1, changing_config/3, filter_config/1, log/2, removing_handler/1]).
    adding_handler(#{config := #{error := Reason}}) -> {error, Reason};
    adding_handler(Config) ->
      send(Config, adding),
      {ok, Config#{added => true}}.
    changing_config(_SetOrUpdate, _OldConfig, #{my_key := rejected}) -> {error, my_reason};
    changing_config(SetOrUpdate, OldConfig, NewConfig) ->
      send(NewConfig, {changing, SetOrUpdate, maps:remove(config, OldConfig)}),
      {ok, NewConfig#{changed => SetOrUpdate}}.
    filter_config(Config) -> maps:remove(secret, Config).
    log(#{level := Level, msg := Msg, meta := Meta}, Config) ->
      OwnMeta = maps:without([gl, pid, time], Meta),
      send(Config, {Level, Msg, OwnMeta, maps:remove(config, Config)}).
    removing_handler(Config) -> send(Config, removing).
    send(#{config := #{to := Pid}}, Msg) -> Pid ! Msg.
    """,
    logger_server_test_log_only: ~S"""
    -module(logger_server_test_log_only).
    -export([log/2]).
    log(#{msg := Msg}, #{config := #{to := Pid}}) -> Pid ! Msg.
    """,
    logger_server_test_old_callback: ~S"""
    -module(logger_server_test_old_callback).
    -export([changing_config/2, log/2]).
    changing_config(_OldConfig, NewConfig) -> {ok, NewConfig#{changed => true}}.
    log(_Event, _Config) -> ok.
    """,
    logger_server_test_printer: ~S"""
    -module(logger_server_test_printer).
    -export([log/2]).
    log(Event, #{config := #{to := Pid}, formatter := {Module, Config}}) ->
      Pid ! unicode:characters_to_list(Module:format(Event, Config)).
    """,
    logger_server_test_waiting: ~S"""
    -module(logger_server_test_waiting).
    -export([log/2]).
    log(#{msg := Msg}, #{config := #{echo := Echo, to := Pid}}) ->
      Echo ! {self(), Msg},
      receive {Echo, Reply} -> Pid ! {echoed, Reply} end.
    """
  ]

  # The Elixir modules that Logger's translator, its formatter and the functions that change its
  # translators use.
  @translator_elixir_modules @logger_elixir_modules ++
                               [
                                 Access,
                                 Application,
                                 ArithmeticError,
                                 Code.Identifier,
                                 Exception,
                                 IO.ANSI,
                                 Keyword,
                                 List,
                                 Logger.Formatter,
                                 Logger.Translator,
                                 Module12,
                                 Macro,
                                 Regex,
                                 String
                               ]

  # The calls of a source that start a server to end it, and read what a handler got.
  @reports_source ~S"""
  -module(logger_server_test_reports).
  -behaviour(gen_server).
  -export([added_translator/0, badmatch/0, crash/0, formatted/0, inspect_opts/0, left_out/0, stop/0, undef/0]).
  -export([handle_call/3, handle_cast/2, init/1]).
  badmatch() -> ended_with(badmatch).
  crash() -> ended_with(crash).
  stop() -> ended_with(stop).
  undef() ->
    only_my_handler(),
    ok = logger:add_handler(my_handler, logger_server_test_report_handler, config()),
    end_server(undef),
    Translator = {logger_server_test_translator, translate},
    ok = 'Elixir.Logger':add_translator(Translator),
    end_server(undef),
    end_server(translated),
    ok = 'Elixir.Logger':remove_translator(Translator),
    finish().
  inspect_opts() ->
    only_my_handler(),
    ok = logger:set_primary_config(level, debug),
    ok = application:set_env(logger, translator_inspect_opts, [{limit, 2}, {charlists, as_lists}]),
    ok = logger:add_handler(my_handler, logger_server_test_report_handler, config()),
    List = [1, 2, 3],
    Stacktrace = [{my_module, my_fun, 2, []}],
    Common = #{name => {my_name, List}, process_label => List},
    Server = Common#{client_info => undefined, last_message => "abc", state => List},
    Statem = Common#{client_info => undefined, queue => List, postponed => List, state => {my_state, List}},
    Event = Common#{handler => {my_handler, List}, last_message => List, state => List},
    Task = Common#{starter => {my_starter, List}, function => {my_fun, List}, args => List},
    logger:error(Server#{label => {gen_server, terminate}, log => [], reason => {my_reason, List}}),
    logger:error(Statem#{
      label => {gen_statem, terminate}, callback_mode => List, state_enter => false,
      modules => [my_module], timeouts => {0, []}, log => [], reason => {error, {my_reason, List}, Stacktrace}
    }),
    logger:error(Event#{label => {gen_event, terminate}, reason => {'EXIT', {my_reason, List}}}),
    logger:error(#{
      label => {'Elixir.Task.Supervisor', terminating},
      report => Task#{reason => {{my_reason, List}, Stacktrace}}
    }),
    ok = logger:set_primary_config(level, notice),
    finish().
  ended_with(Msg) ->
    only_my_handler(),
    ok = logger:add_handler(my_handler, logger_server_test_report_handler, config()),
    end_server(Msg),
    finish().
  left_out() ->
    only_my_handler(),
    ok = logger:add_handler(my_handler, logger_server_test_report_handler, config()),
    logger:error(#{label => {supervisor, child_terminated}, report => []}, #{domain => [otp, sasl]}),
    logger:error(#{label => {supervisor, progress}, report => []}, #{domain => [supervisor_report]}),
    logger:error(#{label => {gen_server, no_handle_info}, message => my_message}),
    {Pid, Ref} = proc_lib:spawn_opt(fun() -> exit(my_reason) end, [monitor]),
    receive {'DOWN', Ref, process, Pid, _Reason} -> ok end,
    logger:error(#{label => my_label, report => []}),
    logger:error(#{a => 1}),
    finish().
  added_translator() ->
    only_my_handler(),
    ok = logger:add_handler(my_handler, logger_server_test_report_handler, config()),
    Translator = {logger_server_test_translator, translate},
    Report = #{label => my_label, a => 1},
    logger:error(Report),
    Added = 'Elixir.Logger':add_translator(Translator),
    logger:error(Report),
    logger:error("~p", [translated]),
    end_server(stop),
    Removed = 'Elixir.Logger':remove_translator(Translator),
    logger:error(Report),
    {Added, Removed, finish()}.
  formatted() ->
    only_my_handler(),
    Handler = 'Elixir.Hologram.Test.Fixtures.Compiler.Bytecode.Module12',
    ok = logger:add_handler(my_handler, Handler, config()),
    logger:error("text", #{my_key => 1}),
    logger:warning("~p and ~s", [{1, two}, "x"]),
    logger:notice(#{a => 1}),
    end_server(stop),
    finish().
  config() -> #{config => #{to => self()}}.
  only_my_handler() ->
    ok = logger:set_primary_config(level, notice),
    ok = logger:set_handler_config(default, level, none).
  end_server(Msg) ->
    Name = logger_server_test_reports,
    {ok, Pid} = gen_server:start({local, Name}, Name, my_state, []),
    Ref = monitor(process, Pid),
    gen_server:cast(Pid, Msg),
    receive {'DOWN', Ref, process, Pid, _Reason} -> ok end.
  init(State) -> {ok, State}.
  handle_call(_Request, _From, State) -> {reply, ok, State}.
  handle_cast(badmatch, State) -> {my_value, NewState} = State, {noreply, NewState};
  handle_cast(crash, State) -> {noreply, State + 1};
  handle_cast(stop, State) -> {stop, my_reason, State};
  handle_cast(translated, State) -> {stop, translated, State};
  handle_cast(undef, State) -> {stop, {undef, [{my_module, '__changeset__', [], []}]}, State}.
  finish() ->
    ok = logger:remove_handler(my_handler),
    received().
  received() -> receive Msg -> [Msg | received()] after 0 -> [] end.
  """

  @report_modules [
    logger_server_test_report_handler: ~S"""
    -module(logger_server_test_report_handler).
    -export([log/2]).
    log(#{msg := Msg, meta := Meta}, #{config := #{to := Pid}}) ->
      CrashReason =
        case Meta of
          #{crash_reason := {Reason, Stacktrace}} -> {Reason, is_list(Stacktrace)};
          #{} -> none
        end,
      Pid ! {text(Msg, Meta), CrashReason, maps:get(registered_name, Meta, none), maps:get(my_meta, Meta, none)}.
    text({report, #{elixir_translation := Translation} = Report}, #{report_cb := Callback}) ->
      {Format, Args} = Callback(Report),
      {translated, binary(Translation), binary(io_lib:format(Format, Args))};
    text(Msg, _Meta) -> Msg.
    binary(Chardata) -> unicode:characters_to_binary(Chardata).
    """,
    logger_server_test_translator: ~S"""
    -module(logger_server_test_translator).
    -export([translate/4]).
    translate(notice, error, report, {logger, #{label := my_label, a := A}}) ->
      receive after 1 -> ok end,
      {ok, ["mine ", integer_to_list(A)], [{my_meta, A}]};
    translate(notice, error, format, {"~p", [translated]}) -> {ok, "my format"};
    translate(notice, error, report, {logger, #{reason := translated}}) -> {ok, "my crash"};
    translate(_MinLevel, _Level, _Kind, _Message) -> none.
    """
  ]

  # A fresh node has OTP's logger, without the one of Elixir unless that's among the apps.
  defp run_on_peer(binary, calls, apps \\ [:elixir]) do
    with_peer([args: Enum.flat_map(:code.get_path(), &[~c"-pa", &1])], fn call ->
      for app <- apps, do: {:ok, _apps} = call.(:application, :ensure_all_started, [app])
      call.(BytecodeRunner, :run_beam, [binary, calls])
    end)
  end

  # The client has other stacktraces. Their lines in a text start with 4 spaces and end with the arity or
  # the args of a function.
  defp without_frames(text) when is_binary(text),
    do: String.replace(text, ~r/\n    .*(\/\d+|\))$/m, "")

  defp without_frames([head | tail]), do: [without_frames(head) | without_frames(tail)]

  defp without_frames(term) when is_tuple(term) do
    term
    |> Tuple.to_list()
    |> without_frames()
    |> List.to_tuple()
  end

  defp without_frames(term), do: term

  # Only the calls that return before they ask the server, since the others would change the settings of
  # the test VM.
  test ":logger_server", %{tmp_dir: tmp_dir} do
    args = %{
      {:add_filter, 2} => [
        [:primary, {:my_filter, :not_a_filter}],
        [:primary, :not_a_filter],
        [:my_handler, {:my_filter, {:not_a_fun, 1}}]
      ],
      {:add_handler, 3} => [
        [:my_handler, 1, %{}],
        [1, :my_module, %{}],
        [:my_handler, :my_module, %{level: :my_level}]
      ],
      {:set_config, 2} => [[:primary, :my_config], [:primary, %{my_key: 1}], [:my_handler, 1]],
      {:set_config, 3} => [[:primary, :level, :my_level], [:primary, :my_key, 1]],
      {:set_module_level, 2} => [
        [[:my_module, 1], :debug],
        [:my_module, :debug],
        [[:my_module], :my_level]
      ],
      {:unset_module_level, 1} => [[[:my_module, 1]], [:my_module]],
      {:update_config, 2} => [[:primary, %{filter_default: :my_default}], [:my_handler, 1]],
      {:update_config, 3} => [[:primary, :level, :my_level], [:my_handler, :filters, :abc]],
      {:update_formatter_config, 2} => [[:my_handler, :my_config]]
    }

    run =
      assert_module_runs_like_beam(:logger_server, tmp_dir,
        args: args,
        calls: 0,
        only: Map.keys(args),
        other_modules: [:lists, :logger, :logger_config, :maps]
      )

    # A call that reached a function the client lacks wasn't compared.
    assert run.skipped_calls == %{}
  end

  # The BEAM runs the calls on a node of its own, whose settings they can change. The client runs them on
  # nothing but the functions the call graph finds.
  #
  # The boot (45 seconds), the two calls (30 each) and the JS run (30) can take up to 135 seconds,
  # more than the default 60 a test has.
  @tag timeout: 180_000
  test "the settings of :logger", %{tmp_dir: tmp_dir} do
    binary = compile_erlang(@settings_source)

    calls = [
      levels: [],
      metadata: [],
      module_levels: [],
      filters: [],
      replaced: [],
      errors: []
    ]

    js_results =
      run_js(binary, calls, tmp_dir,
        other_modules: reached_modules(@settings_mfas, elixir_modules: @logger_elixir_modules),
        pausable: :all
      )

    assert js_results == run_on_peer(binary, calls)
    assert Enum.all?(js_results, &match?({:ok, _result}, &1))
  end

  # Run like the calls above. The source is on the code path too, so the call graph finds the handlers
  # from it.
  @tag timeout: 180_000
  test "the handlers of :logger", %{tmp_dir: tmp_dir} do
    source_module = :logger_server_test_handlers
    write_beams([{source_module, @handlers_source} | @handler_modules], tmp_dir)

    functions = [
      :events,
      :filtered,
      :changed,
      :log_only,
      :old_callback,
      :rejected,
      :formatted,
      :added_by_funs,
      :waits
    ]

    binary = compile_erlang(@handlers_source)
    calls = Enum.map(functions, &{&1, []})

    reached_modules =
      reached_modules(Enum.map(functions, &{source_module, &1, 0}),
        elixir_modules: @translator_elixir_modules,
        gated_calls: :needed
      )

    js_results =
      run_js(binary, calls, tmp_dir,
        other_modules: Enum.reject(reached_modules, &(&1.module == source_module)),
        pausable: :all
      )

    peer_results = run_on_peer(binary, calls)

    for {function, js_result, peer_result} <- Enum.zip([functions, js_results, peer_results]) do
      assert {function, js_result} == {function, peer_result}
      assert {^function, {:ok, _result}} = {function, js_result}
    end
  end

  # Runs the functions of @reports_source on the client and on a node with Elixir's Logger.
  defp run_reports(functions, tmp_dir, opts \\ []) do
    source_module = :logger_server_test_reports
    write_beams([{source_module, @reports_source} | @report_modules], tmp_dir)

    binary = compile_erlang(@reports_source)
    calls = Enum.map(functions, &{&1, []})

    # The client's runtime has the code of the errors.
    messages = [{ArithmeticError, :message, 1}, {MatchError, :message, 1}]

    mfas =
      for {name, arity} <- [{:handle_cast, 2}, {:init, 1} | Enum.map(functions, &{&1, 0})],
          do: {source_module, name, arity}

    reached_modules =
      reached_modules(messages ++ mfas,
        elixir_modules: [MatchError | @translator_elixir_modules],
        gated_calls: :needed
      )

    js_opts = [
      other_modules: Enum.reject(reached_modules, &(&1.module == source_module)),
      pausable: :all,
      ported: CallGraph.manually_ported_elixir_mfas(),
      setup_js: ported_functions_js()
    ]

    js_results = run_js(binary, calls, tmp_dir, js_opts ++ opts)
    peer_results = run_on_peer(binary, calls, [:elixir, :logger])

    {js_results, peer_results}
  end

  @tag timeout: 180_000
  test "the reports of OTP that handlers get", %{tmp_dir: tmp_dir} do
    functions = [
      :badmatch,
      :crash,
      :stop,
      :left_out,
      :added_translator,
      :formatted,
      :inspect_opts
    ]

    {js_results, peer_results} = run_reports(functions, tmp_dir)

    for {function, js_result, peer_result} <- Enum.zip([functions, js_results, peer_results]) do
      assert {function, without_frames(js_result)} == {function, without_frames(peer_result)}
      assert {^function, {:ok, _result}} = {function, js_result}
    end
  end

  # Only the client has the hint. The app's translator, added before the second crash, leaves that one
  # alone.
  @tag timeout: 180_000
  test "the hint in the report of a server that called a function the client lacks", %{
    tmp_dir: tmp_dir
  } do
    {[ok: js_events], [ok: peer_events]} = run_reports([:undef], tmp_dir)

    assert [crash, crash, {{:translated, "my crash", "my crash"}, :none, :none, :none}] =
             js_events

    assert {{:translated, text, text}, {%UndefinedFunctionError{message: nil}, true}, name, :none} =
             crash

    assert name == :logger_server_test_reports

    assert text =~
             ~r/ function :my_module\.__changeset__\/0 is undefined .*\. A reflection function \(__changeset__\/0/

    texts = fn events ->
      for {{:translated, text, text}, crash_reason, name, meta} <- events do
        text_without_hint = String.replace(text, ~r/\. A reflection function .*$/m, "")
        {without_frames(text_without_hint), crash_reason, name, meta}
      end
    end

    assert texts.(js_events) == texts.(peer_events)
  end

  # The only frame of the error has no name then, and its line would be nil.nil/0.
  @tag timeout: 180_000
  test "the report of an error without a stacktrace", %{tmp_dir: tmp_dir} do
    {js_results, peer_results} = run_reports([:badmatch], tmp_dir, stacktraces?: false)

    assert [ok: [_event]] = js_results
    assert js_results == without_frames(peer_results)
  end
end
