defmodule Hologram.Compiler.Bytecode.Differential.LoggerBackendTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.BytecodeRunner
  import Hologram.Test.OtpModules

  @moduletag :tmp_dir

  # The Elixir modules the logger's server uses.
  @logger_elixir_modules [Enum, Kernel, Logger, Map, Process]

  # The handlers and their filters are in a table of the source's own, so the logger of the test VM stays
  # as it is. It's told to remove a handler or a filter that fails, but has none with the name.
  @source ~S"""
  -module(logger_backend_test_source).
  -export([bad_filter/2, change/2, f/3, failing_handler/0, log/2, pass/2, raising_filter/2, stop/2]).
  f(PrimaryFilters, FilterDefault, HandlerFilters) ->
    run(
      #{
        filter_default => FilterDefault,
        filters => filters(PrimaryFilters),
        handlers => [logger_backend_test_1, logger_backend_test_missing, logger_backend_test_2]
      },
      #{filters => filters(HandlerFilters)}
    ).
  failing_handler() ->
    run(
      #{filter_default => log, handlers => [logger_backend_test_1, logger_backend_test_2]},
      #{fails => true}
    ).
  run(PrimaryConfig, Config) ->
    Table = ets:new(logger_backend_test, [set, public]),
    Handler = #{filter_default => log, level => notice, module => logger_backend_test_source, to => self()},
    logger_config:create(Table, logger_backend_test_1, maps:merge(Handler, Config)),
    logger_config:create(Table, logger_backend_test_2, Handler#{level => error}),
    Results =
      [logger_backend:log_allowed(event(Level), Table, PrimaryConfig) || Level <- [error, notice, info]],
    logger_config:delete(Table, logger_backend_test_1),
    logger_config:delete(Table, logger_backend_test_2),
    ets:delete(Table),
    {Results, received()}.
  event(Level) -> #{level => Level, meta => #{}, msg => {string, "text"}}.
  filters(Names) ->
    [{list_to_atom("logger_backend_test_" ++ atom_to_list(Name)), {fun logger_backend_test_source:Name/2, my_arg}}
      || Name <- Names].
  log(_Event, #{fails := true}) -> error(my_error);
  log(Event, #{to := Pid} = Config) -> Pid ! {Event, maps:remove(to, Config)}.
  bad_filter(_Event, _Arg) -> my_value.
  change(#{meta := Meta} = Event, Arg) -> Event#{meta => Meta#{Arg => 1}}.
  pass(_Event, _Arg) -> ignore.
  raising_filter(_Event, _Arg) -> error(my_error).
  stop(_Event, _Arg) -> stop.
  received() -> receive Msg -> [Msg | received()] after 0 -> [] end.
  """

  test ":logger_backend", %{tmp_dir: tmp_dir} do
    filters = [[], [:pass], [:change, :pass], [:stop], [:bad_filter], [:raising_filter, :change]]

    primary_calls = for primary <- filters, default <- [:log, :stop], do: [primary, default, []]
    handler_calls = for handler <- filters, do: [[], :log, handler]
    calls = [{:failing_handler, []} | Enum.map(primary_calls ++ handler_calls, &{:f, &1})]

    binary = compile_erlang(@source)

    mfas = [
      {:logger_backend, :log_allowed, 3},
      {:logger_config, :create, 3},
      {:logger_config, :delete, 2}
    ]

    js_results =
      run_js(binary, calls, tmp_dir,
        other_modules: reached_modules(mfas, elixir_modules: @logger_elixir_modules),
        pausable: :all
      )

    beam_results = run_beam(binary, calls)

    for {call, js_result, beam_result} <- Enum.zip([calls, js_results, beam_results]) do
      assert {call, js_result} == {call, beam_result}
      assert {^call, {:ok, {[:ok, :ok, :ok], _events}}} = {call, js_result}
    end
  end
end
