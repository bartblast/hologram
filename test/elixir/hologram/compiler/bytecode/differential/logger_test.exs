defmodule Hologram.Compiler.Bytecode.Differential.LoggerTest do
  # No generated calls: they would print to the log of the test VM or change its settings.
  #
  # Functions whose message can't have the domain that both sides leave out, like error/1, would print.
  # Also left out are the calls that reach the logger server, which would change the test VM's settings,
  # and the ones that return settings, which aren't the test VM's. For the same reason allow/1,2 get no
  # invalid level: the error holds the primary level. LoggerServerTest compares the settings on a node of
  # its own, and OtpServersTest covers what's printed.
  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.Differential

  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Reflection
  alias Hologram.Test.MadeFun

  @moduletag :tmp_dir

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

  @levels [:emergency, :alert, :critical, :error, :warning, :notice, :info, :debug]

  # What a message goes through, compiled like in a build.
  @modules [
    Logger,
    Logger.Utils,
    Process,
    :error_logger,
    :hologram_logger,
    :io_lib,
    :lists,
    :logger,
    :logger_backend,
    :logger_config,
    :logger_server,
    :maps
  ]

  # Both sides leave such a message out, so the test VM doesn't print it.
  @meta %{domain: [:otp, :sasl]}

  defp assert_runs_like_beam(module, args, tmp_dir) do
    other_modules = List.delete(@modules, module)

    ported =
      for ported_module <- @modules,
          {name, arity} <- CompiledErlang.hand_ported_functions(ported_module, @erlang_js_dir),
          do: {ported_module, name, arity}

    run =
      assert_module_runs_like_beam(module, tmp_dir,
        args: args,
        calls: 0,
        only: Map.keys(args),
        other_modules: other_modules,
        ported: ported ++ CallGraph.manually_ported_elixir_mfas()
      )

    # A call that reached a function the client lacks wasn't compared.
    assert run.skipped_calls == %{}
  end

  test ":logger", %{tmp_dir: tmp_dir} do
    fun = MadeFun.build(1, {{:value, "my message"}})
    ignored_fun = MadeFun.build(1, {{:value, :ignore}})
    raising_fun = MadeFun.build(1, {{:raise, :error}})
    frame = {:my_module, :my_fun, 2, []}

    messages = ["my message", ~c"my message", %{a: 1}, [a: 1]]
    formats = [[~c"~p", [1]], ["~p", [1]], [:"~p", [1]]]
    funs = for fun <- [fun, ignored_fun, raising_fun], do: [fun, :my_arg]
    meta_args = for message <- messages, do: [message, @meta]
    format_meta_args = for [format, args] <- formats ++ funs, do: [format, args, @meta]

    level_args =
      for level <- @levels,
          args <- [{{level, 2}, meta_args}, {{level, 3}, format_meta_args}],
          into: %{},
          do: args

    other_args = %{
      {:add_default_metadata, 1} => [[%{gl: 1, pid: 2, time: 3, x: 4}], [:abc]],
      {:allow, 2} => [
        [:emergency, __MODULE__],
        [:error, __MODULE__],
        [:error, 1]
      ],
      {:compare_levels, 2} =>
        for(level <- [:all, :none, :my_level | @levels], do: [level, :error]) ++
          [[:error, :error], [:error, :none], [:error, :all], [:error, 1]],
      {:filter_stacktrace, 2} => [
        [:my_module, []],
        [:my_module, [frame]],
        [:other_module, [frame, {:other_module, :f, 0, []}, frame]],
        [:my_module, :abc]
      ],
      {:format_otp_report, 1} => [
        [%{label: :my_label, report: [a: 1]}],
        [%{a: 1}],
        [[a: 1]],
        [1]
      ],
      {:format_report, 1} => [[%{a: 1}], [[a: 1]], [[{:a, 1}, :b]], [~c"abc"], [[]], [1]],
      {:get_handler_config, 1} => [[:my_handler]],
      {:get_process_metadata, 0} => [[]],
      {:log, 3} => for(level <- @levels, args <- meta_args, do: [level | args]),
      {:log, 4} => for(level <- [:error, :debug], args <- format_meta_args, do: [level | args]),
      {:macro_log, 4} => for(args <- meta_args, do: [%{line: 1}, :error | args]),
      {:macro_log, 5} => for(args <- format_meta_args, do: [%{line: 1}, :error | args]),
      {:set_handler_config, 2} => [[:my_handler, :my_config]],
      {:set_handler_config, 3} => [[:my_handler, :level, :my_level]],
      {:set_module_level, 2} => [[[1], :debug], [:my_module, :my_level]],
      {:set_primary_config, 1} => [[:my_config], [%{level: :my_level}]],
      {:set_primary_config, 2} => [[:level, :my_level], [:my_key, 1]],
      {:set_process_metadata, 1} => [[%{a: 1}], [:abc]],
      {:unset_module_level, 1} => [[[1]]],
      {:unset_process_metadata, 0} => [[]],
      {:update_formatter_config, 2} => [[:my_handler, :my_config]],
      {:update_handler_config, 2} => [[:my_handler, :my_config]],
      {:update_primary_config, 1} => [[:my_config], [%{filter_default: :my_default}]],
      {:update_process_metadata, 1} => [[%{b: 1}], [:abc]]
    }

    assert_runs_like_beam(:logger, Map.merge(level_args, other_args), tmp_dir)
  end

  test ":logger_backend", %{tmp_dir: tmp_dir} do
    event = %{level: :error, msg: {:string, "my message"}, meta: @meta}
    config = %{filter_default: :log, filters: [], handlers: []}

    filters =
      for value <- [:ignore, :stop, event],
          do: {value, {MadeFun.build(2, {{:value, value}}), []}}

    # log_allowed/3 always returns ok. It raises for handlers that aren't a list only when the filters
    # let the event through.
    configs =
      for filter_default <- [:log, :stop],
          handlers <- [[], [:my_handler], :abc],
          filter <- filters do
        %{filter_default: filter_default, filters: [filter], handlers: handlers}
      end

    args = %{
      {:log_allowed, 3} =>
        for(config <- configs, do: [event, :logger, config]) ++
          [
            [event, :logger, config],
            [event, :logger, %{}],
            [event, :logger, :abc],
            [event, :logger, %{config | filters: :abc}],
            [event, :logger, %{config | handlers: :abc}],
            [event, :my_table, %{config | handlers: [:my_handler]}],
            [:abc, :logger, %{config | handlers: [:my_handler]}]
          ]
    }

    assert_runs_like_beam(:logger_backend, args, tmp_dir)
  end

  test ":logger_config", %{tmp_dir: tmp_dir} do
    modules = [__MODULE__.A, __MODULE__.B]

    args = %{
      {:allow, 1} => [[:emergency], [:error]],
      {:allow, 2} => [[:emergency, __MODULE__], [:error, __MODULE__]],
      {:exist, 2} => [[:logger, :primary], [:logger, :my_handler], [:my_table, :primary]],
      {:get, 2} => [[:logger, :my_handler], [:my_table, :primary]],
      {:get, 3} => [[:logger, :my_handler, :error]],
      {:level_to_int, 1} => Enum.map([:all, :none, :my_level | @levels], &[&1]),
      {:set_module_level, 2} => [[modules, :debug], [modules, :my_level], [:abc, :debug]],
      {:unset_module_level, 1} => [[modules], [[]], [:abc]]
    }

    assert_runs_like_beam(:logger_config, args, tmp_dir)
  end
end
