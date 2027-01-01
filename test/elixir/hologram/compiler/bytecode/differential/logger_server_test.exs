defmodule Hologram.Compiler.Bytecode.Differential.LoggerServerTest do
  # Not async: a test boots a VM of its own, which can time out while other tests load the machine.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Test.BytecodeRunner, only: [compile_erlang: 1, run_js: 4]
  import Hologram.Test.Differential
  import Hologram.Test.OtpModules

  alias Hologram.Test.BytecodeRunner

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

    # A fresh node has OTP's logger, without the one of Elixir.
    peer_results =
      with_peer([args: Enum.flat_map(:code.get_path(), &[~c"-pa", &1])], fn call ->
        {:ok, _apps} = call.(:application, :ensure_all_started, [:elixir])
        call.(BytecodeRunner, :run_beam, [binary, calls])
      end)

    assert js_results == peer_results
    assert Enum.all?(js_results, &match?({:ok, _result}, &1))
  end
end
