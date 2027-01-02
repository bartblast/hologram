defmodule Hologram.Compiler.Bytecode.HologramLoggerTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Reflection

  @moduletag :tmp_dir

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

  # What the functions call, compiled like in a build.
  @modules [
    Enum,
    Inspect.Algebra,
    Inspect.Opts,
    Kernel,
    Logger,
    Logger.Utils,
    Map,
    Process,
    :binary,
    :epp,
    :erl_features,
    :erl_scan,
    :erlang,
    :hologram_logger,
    :io_lib,
    :io_lib_format,
    :io_lib_pretty,
    :lists,
    :logger,
    :logger_config,
    :maps,
    :unicode
  ]

  @callbacks :hologram_logger_test_callbacks
  @formatter {:hologram_logger, %{}}
  @frame {:my_module, :my_fun, 2, [file: ~c"my_file.erl", line: 12]}

  @source ~S"""
  -module(hologram_logger_test_callbacks).
  -export([check_config/1, format/2, format_at_level/2, format_with_client/4, format_with_inspect_fun/2, log/2, log_with_throwing_inspect/2, printed/0, process_level/2, translate/2]).
  -export([raises/1, returns_atom/1]).
  -export([returns_format/1, returns_invalid/2, returns_text/2, waits/1]).
  check_config(Config) -> hologram_logger:check_config(Config).
  format(#{level := _}, error) -> error(my_error);
  format(#{level := _}, exit) -> exit(my_reason);
  format(#{level := _}, throw) -> throw(my_value);
  format(Level, {Msg, Meta}) ->
    Event = #{level => Level, msg => Msg, meta => Meta},
    unicode:characters_to_binary(hologram_logger:format(Event, #{})).
  format_at_level(PrimaryLevel, Message) ->
    [{Key, Config}] = ets:lookup(logger, '$primary_config$'),
    ets:insert(logger, {Key, Config#{level := PrimaryLevel}}),
    format(error, Message).
  format_with_client(PrimaryLevel, Name, Stacktrace, Report) ->
    Client = {self(), {Name, Stacktrace}},
    format_at_level(PrimaryLevel, {{report, Report#{client_info := Client}}, #{}}).
  format_with_inspect_fun(Level, Message) ->
    'Elixir.Inspect.Opts':default_inspect_fun(fun(_Term, _Opts) -> <<"custom">> end),
    format(Level, Message).
  log(Event, Formatter) -> hologram_logger:log(Event, #{formatter => Formatter}).
  log_with_throwing_inspect(Event, Formatter) ->
    'Elixir.Inspect.Opts':default_inspect_fun(fun(_Term, _Opts) -> throw(my_failure) end),
    log(Event, Formatter).
  printed() -> bytecode_runner_js:printed().
  process_level(ProcessLevel, Level) ->
    ok = 'Elixir.Logger':put_process_level(self(), ProcessLevel),
    hologram_logger:process_level(#{level => Level, msg => {string, <<"x">>}, meta => #{}}, []).
  raises(_Report) -> error(my_error).
  returns_atom(_Report) -> my_atom.
  returns_format(#{a := A}) -> {"one ~p ~ts", [A, <<"ż"/utf8>>]}.
  returns_invalid(_Report, _Config) -> [my_atom].
  returns_text(#{a := A}, #{chars_limit := _, depth := unlimited, single_line := false}) -> io_lib:format("two ~p", [A]).
  translate(Event, Config) -> hologram_logger:translate(Event, Config).
  waits(#{a := A}) ->
    receive after 1 -> ok end,
    {"waited ~p", [A]}.
  """

  # The server runs the callbacks too, for the texts to compare with.
  setup_all do
    @source
    |> compile_erlang()
    |> load_beam()

    :ok
  end

  # Runs the calls with plain functions and as pausable code, which has to give the same.
  defp run(calls, tmp_dir) do
    results = run(calls, tmp_dir, nil)
    assert run(calls, tmp_dir, :all) == results

    results
  end

  defp run(calls, tmp_dir, pausable) do
    other_modules =
      for module <- @modules do
        {^module, binary, _file} = :code.get_object_code(module)
        binary
      end

    erlang_ports =
      for module <- [:erts_internal | @modules],
          {name, arity} <- CompiledErlang.hand_ported_functions(module, @erlang_js_dir),
          do: {module, name, arity}

    @source
    |> compile_erlang()
    |> run_js(calls, tmp_dir,
      other_modules: other_modules,
      pausable: pausable,
      ported: erlang_ports ++ CallGraph.manually_ported_elixir_mfas(),
      setup_js: ported_functions_js() <> console_js()
    )
  end

  defp callback(name, arity), do: Function.capture(@callbacks, name, arity)

  # The text of Logger's formatter on the server, with the limit it has by default.
  defp server_text(msg, meta) do
    %{level: :error, msg: msg, meta: meta}
    |> Logger.Formatter.format_event(8096)
    |> IO.chardata_to_string()
  end

  # What OTP's handlers on the server print for a message their formatter fails on.
  defp server_crash_text(msg) do
    event = %{level: :error, msg: {~c"FORMATTER CRASH: ~tp", [msg]}, meta: %{}}

    event
    |> :logger_formatter.format(%{template: [:msg]})
    |> IO.chardata_to_string()
  end

  defp assert_formats_like_server(messages, tmp_dir) do
    calls = for {msg, meta} <- messages, do: {:format, [:error, {msg, meta}]}
    expected = for {msg, meta} <- messages, do: {:ok, "[error] " <> server_text(msg, meta)}

    assert run(calls, tmp_dir) == expected
  end

  # Checks the texts of the report of a server that ended, with each of the changes, at the levels where
  # they differ. The texts of the client reports are checked with a client that is alive.
  defp assert_formats_reports_like_translator(report, changes, client_reports, tmp_dir) do
    # The text has the state and whether the client is alive only at the debug level.
    levels = [:debug, :info, :warning]

    cases = for level <- levels, change <- changes, do: {level, Map.merge(report, change)}

    # The report's own callback isn't used.
    calls =
      for {level, report} <- cases do
        meta = %{report_cb: callback(:raises, 1)}
        {:format_at_level, [level, {{:report, report}, meta}]}
      end

    # What Logger's filter leaves of an event, which is translated already.
    translated_calls =
      for {level, report} <- cases do
        report = Map.put(report, :elixir_translation, "my translation")
        meta = %{report_cb: &Logger.Utils.translated_cb/1}
        {:format_at_level, [level, {{:report, report}, meta}]}
      end

    client_cases = for level <- levels, report <- client_reports, do: {level, report}

    # A PID can't be given to the client, so the callback puts the client in the report.
    client_calls =
      for {level, report} <- client_cases do
        {:format_with_client, [level, :my_client, [@frame], report]}
      end

    expected = for {level, report} <- cases, do: translator_text(level, report)

    client_expected =
      for {level, report} <- client_cases do
        translator_text(level, %{report | client_info: {self(), {:my_client, [@frame]}}})
      end

    assert run(calls ++ translated_calls ++ client_calls, tmp_dir) ==
             expected ++ expected ++ client_expected
  end

  defp translator_text(level, report) do
    {:ok, chardata, _metadata} =
      Logger.Translator.translate(level, :error, :report, {:logger, report})

    {:ok, "[error] " <> IO.chardata_to_string(chardata)}
  end

  # Returns what the calls print to the browser console.
  defp printed(events, formatter, tmp_dir) do
    calls = for event <- events, do: {:log, [event, formatter]}
    results = run(Enum.concat(calls, printed: []), tmp_dir)
    {log_results, [{:ok, printed}]} = Enum.split(results, -1)

    assert log_results == List.duplicate({:ok, :ok}, length(events))

    printed
  end

  describe "format/2" do
    test "strings", %{tmp_dir: tmp_dir} do
      messages =
        for chardata <- [
              "zażółć",
              ~c"zażółć",
              "",
              [],
              ["abc", ?\s, [~c"xyz"], [[] | "tail"]]
            ] do
          {{:string, chardata}, %{}}
        end

      assert_formats_like_server(messages, tmp_dir)
    end

    test "strings that aren't chardata", %{tmp_dir: tmp_dir} do
      messages =
        for chardata <- [
              ["abc", :xyz],
              ["abc", [~c"x", {1, "y"}], :z],
              ["abc", -1],
              ["abc", 1.0],
              ["abc", <<1::1>>],
              ["abc" | :xyz]
            ] do
          {{:string, chardata}, %{}}
        end

      assert_formats_like_server(messages, tmp_dir)
    end

    test "formats and args", %{tmp_dir: tmp_dir} do
      long_list = Enum.to_list(1..60)

      messages =
        for {format, args} <- [
              {~c"~p and ~ts", [{:a, "b"}, "ż"]},
              {"~w ~tw ~tp", [~c"abc", ~c"abc", ~c"abc"]},
              {:"~p", [%{a: nil}]},
              {~c"~lp ~lw", [~c"abc", ~c"abc"]},
              {~c"~P ~W", [long_list, 3, long_list, 3]},
              {~c"~p\n~w", [long_list, long_list]},
              {~c"~20p~n~0p", [long_list, long_list]},
              {~c"~20w~n~.3p~n~-20tp|", [[a: 1], "abcdef", "ż"]},
              {~c"~s ~5.2f ~10.16.0B ~c~~", ["x", 1.234, 255, ?y]},
              {~c"no args", []},
              # What OTP's logger gives for a message fun that raises.
              {~c"LAZY_FUN CRASH: ~tp; Reason: ~tp",
               [{callback(:raises, 1), 1}, {:error, :my_error}]}
            ] do
          {{format, args}, %{}}
        end

      assert_formats_like_server(messages, tmp_dir)
    end

    test "reports", %{tmp_dir: tmp_dir} do
      messages = [
        {{:report, %{a: 1}}, %{}},
        {{:report, [a: 1, b: "x"]}, %{}},
        {{:report, %{a: 1}}, %{report_cb: callback(:returns_format, 1)}},
        {{:report, %{a: 2}}, %{report_cb: callback(:returns_text, 2)}},
        {{:report, %{a: 3}}, %{report_cb: &:logger.format_otp_report/1}},
        {{:report, %{a: 4}}, %{report_cb: :my_callback}}
      ]

      assert_formats_like_server(messages, tmp_dir)
    end

    # The JavaScript tests of the port have the cases whose text differs from the server's, like a PID.
    test "the report of a gen_server that ended", %{tmp_dir: tmp_dir} do
      report = %{
        label: {:gen_server, :terminate},
        name: :my_server,
        last_message: :my_message,
        state: 123,
        log: [],
        reason: {:badarith, [@frame]},
        client_info: :undefined,
        process_label: :undefined
      }

      changes = [
        %{},
        %{reason: {:my_reason, [@frame]}},
        %{reason: :my_reason},
        %{reason: {:badarith, [{:my_module, :my_fun, [:a, 1], []}]}},
        %{reason: {%{__exception__: true}, [@frame]}},
        %{reason: {%{__struct__: :my_struct}, [@frame]}},
        %{reason: %{__struct__: :my_struct}},
        %{reason: {{:bad_return_value, :oops}, [@frame]}},
        %{reason: {:my_reason, [{:a, :b, :c, []}]}},
        %{reason: {:badarith, [1]}},
        %{process_label: :my_label}
      ]

      assert_formats_reports_like_translator(report, changes, [report], tmp_dir)
    end

    test "the report of a gen_statem that ended", %{tmp_dir: tmp_dir} do
      report = %{
        label: {:gen_statem, :terminate},
        name: :my_statem,
        queue: [{:cast, :my_message}, {:info, "x"}],
        postponed: [{:info, :postponed}],
        modules: [:my_module],
        callback_mode: :state_functions,
        state_enter: false,
        state: {:my_state, %{a: 1}},
        timeouts: {0, []},
        log: [],
        reason: {:error, :badarith, [@frame]},
        client_info: :undefined,
        process_label: :undefined
      }

      changes = [
        %{},
        %{reason: {:error, {:my_reason, 1}, [@frame]}},
        %{reason: {:error, %RuntimeError{message: "my message"}, [@frame]}},
        %{reason: {:exit, :my_reason, [@frame]}},
        %{reason: {:exit, {:bad_return_from_state_function, :oops}, [@frame]}},
        %{reason: {:throw, :my_value, [@frame]}},
        %{name: {:my_name, :my_node}, queue: [], postponed: []},
        %{callback_mode: :handle_event_function, state_enter: true},
        %{process_label: {:my_label, 1}}
      ]

      client_report = %{report | queue: [], reason: {:exit, :my_reason, [@frame]}}

      assert_formats_reports_like_translator(report, changes, [client_report], tmp_dir)
    end

    test "the report of a gen_event handler that ended", %{tmp_dir: tmp_dir} do
      report = %{
        label: {:gen_event, :terminate},
        handler: :my_handler,
        name: :my_manager,
        last_message: :my_message,
        state: 123,
        reason: {:EXIT, {:badarith, [@frame]}},
        process_label: :undefined
      }

      changes = [
        %{},
        %{reason: {:EXIT, :my_reason}},
        %{reason: {:EXIT, {:my_reason, [@frame]}}},
        %{reason: {:EXIT, {{:nocatch, :my_value}, [@frame]}}},
        # What a handler that returns a wrong value gets.
        %{reason: :my_value},
        %{reason: {:my_value, 1}},
        %{reason: {:my_value, []}},
        %{reason: {:badarg, []}},
        %{handler: {:my_handler, :my_id}},
        %{process_label: :my_label}
      ]

      assert_formats_reports_like_translator(report, changes, [], tmp_dir)
    end

    test "a report with the label of a server that ended, but without its keys", %{
      tmp_dir: tmp_dir
    } do
      labels = [:gen_event, :gen_server, :gen_statem]

      calls =
        for label <- labels do
          {:format, [:error, {{:report, %{label: {label, :terminate}}}, %{}}]}
        end

      assert run(calls, tmp_dir) ==
               Enum.map(labels, &{:ok, "[error] [label: {#{inspect(&1)}, :terminate}]"})
    end

    test "values in a format don't use the app's default inspect function", %{tmp_dir: tmp_dir} do
      calls = [
        format_with_inspect_fun: [:error, {{~c"~p ~w", [:a, [1]]}, %{}}],
        format_with_inspect_fun: [:error, {{:report, [a: 1]}, %{}}]
      ]

      # The report shows that the function is set. Logger's formatter uses it there too.
      assert run(calls, tmp_dir) == [ok: "[error] :a [1]", ok: "[error] custom"]
    end

    test "a report callback that waits", %{tmp_dir: tmp_dir} do
      msg = {:report, %{a: 1}}
      meta = %{report_cb: callback(:waits, 1)}

      assert run([format: [:info, {msg, meta}]], tmp_dir, :all) == [ok: "[info] waited 1"]
    end

    test "raises when the message can't be formatted", %{tmp_dir: tmp_dir} do
      calls = [
        format: [:error, {{~c"~p", [:a, :b]}, %{}}],
        format: [:error, {{:report, %{a: 1}}, %{report_cb: callback(:raises, 1)}}]
      ]

      assert run(calls, tmp_dir) == [{:error, :error, :badarg}, {:error, :error, :my_error}]
    end
  end

  describe "log/2" do
    test "prints the text with the console method of the level", %{tmp_dir: tmp_dir} do
      events =
        for level <- [:error, :warning, :info, :debug] do
          %{level: level, msg: {:string, "zażółć"}, meta: %{}}
        end

      assert printed(events, @formatter, tmp_dir) == [
               {:error, "[error] zażółć"},
               {:warn, "[warning] zażółć"},
               {:info, "[info] zażółć"},
               {:debug, "[debug] zażółć"}
             ]
    end

    test "prints a report with a value whose inspection throws", %{tmp_dir: tmp_dir} do
      event = %{level: :error, msg: {:report, [a: 1]}, meta: %{}}
      calls = [log_with_throwing_inspect: [event, @formatter], printed: []]

      assert run(calls, tmp_dir) == [
               ok: :ok,
               ok: [error: "[error] FORMATTER CRASH: {report,[{a,1}]}"]
             ]
    end

    test "prints a message that can't be formatted the way OTP's handlers do", %{tmp_dir: tmp_dir} do
      long_report = %{a: ["ż" | Enum.to_list(1..60)]}

      messages = [
        {{~c"~p", [:a, :b]}, %{}},
        {{:report, %{a: 1}}, %{report_cb: callback(:raises, 1)}},
        {{:report, long_report}, %{report_cb: callback(:returns_atom, 1)}}
      ]

      events = for {msg, meta} <- messages, do: %{level: :error, msg: msg, meta: meta}
      expected = for {msg, _meta} <- messages, do: {:error, "[error] " <> server_crash_text(msg)}

      assert printed(events, @formatter, tmp_dir) == expected
    end

    test "prints a text that isn't valid the way OTP's handlers do", %{tmp_dir: tmp_dir} do
      events = [
        %{level: :error, msg: {:string, <<255>>}, meta: %{}},
        %{
          level: :info,
          msg: {:report, %{a: 1}},
          meta: %{report_cb: callback(:returns_invalid, 2)}
        }
      ]

      text = "FORMATTER ERROR: bad return value"

      assert printed(events, @formatter, tmp_dir) == [{:error, text}, {:info, text}]
    end

    test "catches every class of a formatter's error", %{tmp_dir: tmp_dir} do
      event = %{level: :error, msg: {:string, "x"}, meta: %{}}
      text = "[error] " <> server_crash_text(event.msg)

      for kind <- [:error, :exit, :throw] do
        assert printed([event], {@callbacks, kind}, tmp_dir) == [{:error, text}]
      end
    end
  end

  test "check_config/1", %{tmp_dir: tmp_dir} do
    assert run([check_config: [%{a: 1}]], tmp_dir) == [ok: :ok]
  end

  test "process_level/2", %{tmp_dir: tmp_dir} do
    # The last call has a level that isn't one.
    calls = [
      process_level: [:error, :warning],
      process_level: [:warning, :warning],
      process_level: [:none, :warning],
      process_level: [:all, :warning],
      process_level: [:error, :my_level]
    ]

    assert run(calls, tmp_dir) == [
             ok: :stop,
             ok: :ignore,
             ok: :stop,
             ok: :ignore,
             ok: :ignore
           ]
  end

  test "translate/2 stops the same domains as Logger", %{tmp_dir: tmp_dir} do
    domains = [[:otp, :sasl], [:otp, :sasl, :x], [:supervisor_report], [:otp], [:x], []]
    metas = [%{} | Enum.map(domains, &%{domain: &1})]

    args =
      for meta <- metas, sasl? <- [false, true] do
        event = %{level: :error, msg: {:string, "x"}, meta: meta}
        [event, %{otp: true, sasl: sasl?, translators: []}]
      end

    expected = Enum.map(args, &{:ok, apply(Logger.Utils, :translator, &1)})

    assert args
           |> Enum.map(&{:translate, &1})
           |> run(tmp_dir) == expected
  end
end
