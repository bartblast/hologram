defmodule Hologram.Compiler.Bytecode.HologramLoggerTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.BytecodeRunner
  import Hologram.Test.OtpModules, only: [without_translator: 1]

  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Reflection

  @moduletag :tmp_dir

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

  # What the functions call, compiled like in a build.
  @modules [
    Access,
    Enum,
    Inspect.Algebra,
    Inspect.Opts,
    Kernel,
    Logger,
    Logger.Utils,
    Map,
    Process,
    :application,
    :application_controller,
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

  # What Logger's translator adds to them.
  @translator_modules [
    Application,
    ArithmeticError,
    Code.Identifier,
    Exception,
    Keyword,
    Logger.Translator,
    Macro,
    RuntimeError,
    String,
    :gen_server
  ]

  @callbacks :hologram_logger_test_callbacks
  @formatter {:hologram_logger, %{}}
  @frame {:my_module, :my_fun, 2, [file: ~c"my_file.erl", line: 12]}
  @translator {Logger.Translator, :translate}

  @server_report %{
    label: {:gen_server, :terminate},
    name: :my_server,
    last_message: :my_message,
    state: 123,
    log: [],
    reason: {:badarith, [@frame]},
    client_info: :undefined,
    process_label: :undefined
  }

  @source ~S"""
  -module(hologram_logger_test_callbacks).
  -export([change/2, check_config/1, format/2, format_error/2, format_translated/3, format_translated/4]).
  -export([format_with_client/4, format_with_failing_default_inspect/2, format_with_failing_inspect/2, message/1]).
  -export([metadata_with_failing_default_inspect/2]).
  -export([format_with_inspect_fun/2, format_with_inspect_opts/2, log/2, log_with_throwing_inspect/2, printed/0]).
  -export([process_level/2, translate/2, translate_message/2, translate_my_reason/4]).
  -export([raises/1, returns_atom/1]).
  -export([returns_format/1, returns_invalid/2, returns_reason/1, returns_text/2, waits/1]).
  change(callback, #{meta := Meta} = Event) ->
    Event#{meta := Meta#{report_cb := fun hologram_logger_test_callbacks:returns_reason/1}};
  change(message, Event) -> Event#{msg := {string, "my string"}};
  change(no_callback, #{meta := Meta} = Event) -> Event#{meta := maps:remove(report_cb, Meta)};
  change(none, Event) -> Event;
  change(report, #{msg := {report, _}, meta := Meta} = Event) ->
    Event#{msg := {report, #{a => 1}}, meta := maps:remove(report_cb, Meta)};
  change(text, #{msg := {report, Report}} = Event) ->
    Event#{msg := {report, Report#{elixir_translation := ["my ", "text"]}}}.
  check_config(Config) -> hologram_logger:check_config(Config).
  format(#{level := _}, error) -> error(my_error);
  format(#{level := _}, exit) -> exit(my_reason);
  format(#{level := _}, throw) -> throw(my_value);
  format(Level, {Msg, Meta}) ->
    Event = #{level => Level, msg => Msg, meta => Meta},
    unicode:characters_to_binary(hologram_logger:format(Event, #{})).
  format_error(_Reason, _Stacktrace) -> #{general => "my details"}.
  format_translated(PrimaryLevel, Translators, Event) ->
    format_translated(PrimaryLevel, Translators, Event, none).
  format_translated(PrimaryLevel, Translators, Event, Change) ->
    [{Key, Config}] = ets:lookup(logger, '$primary_config$'),
    ets:insert(logger, {Key, Config#{level := PrimaryLevel}}),
    FilterConfig = #{otp => true, sasl => false, translators => Translators},
    Translated =
      case hologram_logger:translate(Event, FilterConfig) of
        ignore -> Event;
        NewEvent -> NewEvent
      end,
    #{level := Level, msg := Msg, meta := Meta} = change(Change, Translated),
    format(Level, {Msg, Meta}).
  format_with_client(PrimaryLevel, Name, Stacktrace, Report) ->
    Client = {self(), {Name, Stacktrace}},
    Event = #{level => error, msg => {report, Report#{client_info := Client}}, meta => #{}},
    format_translated(PrimaryLevel, [{'Elixir.Logger.Translator', translate}], Event).
  format_with_failing_default_inspect(Kind, Event) ->
    'Elixir.Inspect.Opts':default_inspect_fun(failing_inspect_fun(Kind)),
    format_translated(debug, [{'Elixir.Logger.Translator', translate}], Event).
  format_with_failing_inspect(Kind, Event) ->
    format_with_inspect_opts([{inspect_fun, failing_inspect_fun(Kind)}], Event).
  failing_inspect_fun(Kind) ->
    fun(my_secret, _Opts) -> fail(Kind); (_Term, _Opts) -> <<"shown">> end.
  fail(error) -> error(my_error);
  fail(missing) -> unicode_util:cp("abc");
  fail(throw) -> throw(my_value).
  format_with_inspect_opts(Opts, Event) ->
    ok = application:set_env(logger, translator_inspect_opts, Opts),
    format_translated(debug, [{'Elixir.Logger.Translator', translate}], Event).
  format_with_inspect_fun(Level, Message) ->
    'Elixir.Inspect.Opts':default_inspect_fun(fun(_Term, _Opts) -> <<"custom">> end),
    format(Level, Message).
  log(Event, Formatter) -> hologram_logger:log(Event, #{formatter => Formatter}).
  log_with_throwing_inspect(Event, Formatter) ->
    'Elixir.Inspect.Opts':default_inspect_fun(fun(_Term, _Opts) -> throw(my_failure) end),
    log(Event, Formatter).
  message(#{kind := Kind}) -> fail(Kind).
  metadata_with_failing_default_inspect(Kind, Message) ->
    'Elixir.Inspect.Opts':default_inspect_fun(failing_inspect_fun(Kind)),
    translate_message(error, Message).
  printed() -> bytecode_runner_js:printed().
  process_level(ProcessLevel, Level) ->
    ok = 'Elixir.Logger':put_process_level(self(), ProcessLevel),
    hologram_logger:process_level(#{level => Level, msg => {string, <<"x">>}, meta => #{}}, []).
  raises(_Report) -> error(my_error).
  returns_atom(_Report) -> my_atom.
  returns_format(#{a := A}) -> {"one ~p ~ts", [A, <<"ż"/utf8>>]}.
  returns_invalid(_Report, _Config) -> [my_atom].
  returns_reason(#{reason := Reason}) -> {"my callback ~p", [Reason]}.
  returns_text(#{a := A}, #{chars_limit := _, depth := unlimited, single_line := false}) -> io_lib:format("two ~p", [A]).
  translate(Event, Config) -> hologram_logger:translate(Event, Config).
  translate_message(Level, Message) ->
    {ok, _Text, Metadata} = hologram_logger:translate_message(info, Level, report, Message),
    Metadata.
  translate_my_reason(_PrimaryLevel, _Level, report, {logger, #{reason := my_reason}}) ->
    Runs = case get(runs) of undefined -> 1; Count -> Count + 1 end,
    put(runs, Runs),
    {ok, io_lib:format("my translation ~p", [Runs])};
  translate_my_reason(_PrimaryLevel, _Level, _Kind, _Message) -> none.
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

  # With `translator?: true` the page has Logger's translator, like one that can change a log handler. With
  # `stacktraces: true` client stacktraces are on.
  defp run(calls, tmp_dir, pausable, opts \\ []) do
    translator? = Keyword.get(opts, :translator?, false)
    modules = if translator?, do: @translator_modules ++ @modules, else: @modules

    other_modules =
      for module <- modules do
        {^module, binary, _file} = :code.get_object_code(module)

        if module == Logger.Utils and not translator?,
          do: without_translator(binary),
          else: binary
      end

    erlang_ports =
      for module <- [:erts_internal | modules],
          {name, arity} <- CompiledErlang.hand_ported_functions(module, @erlang_js_dir),
          do: {module, name, arity}

    @source
    |> compile_erlang()
    |> run_js(calls, tmp_dir,
      other_modules: other_modules,
      pausable: pausable,
      ported: erlang_ports ++ CallGraph.manually_ported_elixir_mfas(),
      setup_js: ported_functions_js() <> console_js(),
      stacktraces: Keyword.get(opts, :stacktraces, false)
    )
  end

  # Runs the calls on a page without Logger's translator and on one with it, which has to give the same.
  defp run_on_both_pages(calls, tmp_dir) do
    results = run(calls, tmp_dir)
    assert run(calls, tmp_dir, :all, translator?: true) == results

    results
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
        event = report_event(report, %{report_cb: callback(:raises, 1)})
        {:format_translated, [level, [@translator], event]}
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

    assert run_on_both_pages(calls ++ client_calls, tmp_dir) == expected ++ client_expected
  end

  # Returns the map whose keys and values the text lists.
  defp eval_report(text) do
    {report, _bindings} = Code.eval_string(text)
    Map.new(report)
  end

  defp report_event(report, meta \\ %{}), do: %{level: :error, msg: {:report, report}, meta: meta}

  # Logger splits a report that has nothing else.
  defp translator_message(%{label: label, report: values}), do: {label, values}

  defp translator_message(report), do: {:logger, report}

  defp translator_text(level, report) do
    {:ok, chardata, _metadata} =
      Logger.Translator.translate(level, :error, :report, translator_message(report))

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
      changes = [
        %{},
        %{reason: {:my_reason, [@frame]}},
        %{reason: :my_reason},
        %{reason: {:badarith, [{:my_module, :my_fun, [:a, 1], []}]}},
        %{reason: {:"function not exported", [{:my_module, :my_fun, 2, []}]}},
        %{reason: {:"module could not be loaded", [{:my_module, :my_fun, [:a], []}]}},
        %{reason: {%{__exception__: true}, [@frame]}},
        %{reason: {%{__struct__: :my_struct}, [@frame]}},
        %{reason: %{__struct__: :my_struct}},
        %{reason: {{:bad_return_value, :oops}, [@frame]}},
        %{reason: {:my_reason, [{:a, :b, :c, []}]}},
        %{reason: {:badarith, [1]}},
        %{process_label: :my_label}
      ]

      assert_formats_reports_like_translator(@server_report, changes, [@server_report], tmp_dir)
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

    test "the report of a task that ended", %{tmp_dir: tmp_dir} do
      values = %{
        name: :my_task,
        starter: :my_starter,
        function: :my_fun,
        args: [1, "x"],
        reason: {:badarith, [@frame]},
        process_label: :undefined
      }

      report = %{label: {Task.Supervisor, :terminating}, report: values}

      value_changes = [
        %{},
        %{reason: {:my_reason, [@frame]}},
        %{reason: {{:nocatch, :my_value}, [@frame]}},
        %{reason: {%RuntimeError{message: "my message"}, [@frame]}},
        %{args: [], process_label: :my_label}
      ]

      changes = Enum.map(value_changes, &%{report: Map.merge(values, &1)})

      assert_formats_reports_like_translator(report, changes, [], tmp_dir)
    end

    # The server's filter and formatter give the texts to compare with.
    test "a translated report that a filter changes", %{tmp_dir: tmp_dir} do
      # The server's filter takes the level of the test VM.
      %{level: primary_level} = :logger.get_primary_config()
      config = %{otp: true, sasl: false, translators: [@translator]}
      event = report_event(@server_report, %{report_cb: &:gen_server.format_log/2})
      changes = [:none, :text, :callback, :report, :message]

      calls =
        for change <- changes,
            do: {:format_translated, [primary_level, [@translator], event, change]}

      expected =
        for change <- changes do
          translated_event = Logger.Utils.translator(event, config)
          %{msg: msg, meta: meta} = callback(:change, 2).(change, translated_event)

          {:ok, "[error] " <> server_text(msg, meta)}
        end

      assert run_on_both_pages(calls, tmp_dir) == expected
    end

    # The keys of the printed map can have another order than on the server.
    test "a translated report whose callback a filter removes", %{tmp_dir: tmp_dir} do
      calls = [
        format_translated: [:info, [@translator], report_event(@server_report), :no_callback]
      ]

      assert [ok: "[error] " <> text] = run_on_both_pages(calls, tmp_dir)
      {:ok, "[error] " <> translation} = translator_text(:info, @server_report)

      assert eval_report(text) == Map.put(@server_report, :elixir_translation, translation)
    end

    test "the hint for a function the client lacks", %{tmp_dir: tmp_dir} do
      report = %{@server_report | reason: {:undef, [{:my_module, :__changeset__, [], []}]}}
      calls = [format_translated: [:info, [@translator], report_event(report)]]

      assert [ok: text] = run_on_both_pages(calls, tmp_dir)
      assert text =~ "function :my_module.__changeset__/0 is undefined"
      assert text =~ "A reflection function (__changeset__/0"
    end

    test "a report with an app's translator", %{tmp_dir: tmp_dir} do
      app_translator = {@callbacks, :translate_my_reason}
      undef_reason = {:undef, [{:my_module, :__changeset__, [], []}]}

      calls =
        for translators <- [[app_translator, @translator], [@translator, app_translator]],
            reason <- [:my_reason, undef_reason] do
          event = report_event(%{@server_report | reason: reason})
          {:format_translated, [:info, translators, event]}
        end

      assert [ok: app_text, ok: hint_text, ok: own_text, ok: hint_text] =
               run(calls, tmp_dir, :all, translator?: true)

      # The number is how many times the translator has given a text.
      assert app_text == "[error] my translation 1"
      assert hint_text =~ "A reflection function (__changeset__/0"
      assert {:ok, own_text} == translator_text(:info, %{@server_report | reason: :my_reason})
    end

    test "a report without Logger's own translator", %{tmp_dir: tmp_dir} do
      calls = [
        format_translated: [:info, [], report_event(@server_report)],
        format_translated: [
          :info,
          [{@callbacks, :translate_my_reason}],
          report_event(@server_report)
        ]
      ]

      assert [ok: "[error] " <> text_1, ok: "[error] " <> text_2] =
               run(calls, tmp_dir, :all, translator?: true)

      assert eval_report(text_1) == @server_report
      assert eval_report(text_2) == @server_report
    end

    test "a report with OTP's callback, without Logger's own translator", %{tmp_dir: tmp_dir} do
      event = report_event(@server_report, %{report_cb: &:gen_server.format_log/2})
      calls = [format_translated: [:info, [], event]]

      assert run(calls, tmp_dir, :all, translator?: true) ==
               [{:ok, "[error] " <> server_text(event.msg, event.meta)}]
    end

    # The differential test of :logger_server compares the texts of the translated reports.
    test "a report with a state that can't be inspected", %{tmp_dir: tmp_dir} do
      event = report_event(%{@server_report | state: :my_secret})

      failures = [
        error: "** (error) :my_error",
        missing: "unicode_util:cp/1 is missing on the client",
        throw: "** (throw) :my_value"
      ]

      for {kind, failure} <- failures do
        calls = [format_with_failing_inspect: [kind, event]]
        assert [ok: text] = run_on_both_pages(calls, tmp_dir)

        assert String.starts_with?(text, """
               [error] GenServer :my_server terminating
               ** (ArithmeticError) bad argument in arithmetic expression
                   my_file.erl:12: :my_module.my_fun/2
               Last message: shown
               State: \
               """)

        assert text =~ failure
      end
    end

    test "a crash whose frame args can't be printed", %{tmp_dir: tmp_dir} do
      reason = {:badarith, [{:my_module, :my_fun, [:my_secret], []}]}
      event = report_event(%{@server_report | reason: reason})

      for kind <- [:error, :missing, :throw] do
        # Only the stacktrace is left out.
        assert {kind,
                run_on_both_pages([format_with_failing_default_inspect: [kind, event]], tmp_dir)} ==
                 {kind,
                  [
                    ok:
                      "[error] GenServer shown terminating\n" <>
                        "** (shown) bad argument in arithmetic expression\n" <>
                        "Last message: shown\nState: shown"
                  ]}
      end
    end

    test "a crash whose exception message can't be printed", %{tmp_dir: tmp_dir} do
      for kind <- [:error, :missing, :throw], translator? <- [false, true] do
        exception = %{__struct__: @callbacks, __exception__: true, kind: kind}
        event = report_event(%{@server_report | reason: {exception, [@frame]}})
        calls = [format_translated: [:info, [@translator], event]]

        assert [ok: text] = run(calls, tmp_dir, :all, translator?: translator?)

        assert text =~
                 ~r/^\[error\] GenServer :my_server terminating\n\*\* \(:hologram_logger_test_callbacks\) ./

        assert String.ends_with?(
                 text,
                 "\n    my_file.erl:12: :my_module.my_fun/2\nLast message: :my_message"
               )
      end
    end

    # Logger's own translator fails on most of them.
    test "the crash reason of a crash that can't be printed", %{tmp_dir: tmp_dir} do
      args_reason = {%RuntimeError{message: "x"}, [{:my_module, :my_fun, [:my_secret], []}]}

      for kind <- [:error, :missing, :throw] do
        exception = %{__struct__: @callbacks, __exception__: true, kind: kind}
        reasons = [args_reason, {exception, [@frame]}, {:my_reason, [@frame]}]

        calls =
          for reason <- reasons do
            message = {:logger, %{@server_report | reason: reason}}
            {:metadata_with_failing_default_inspect, [kind, message]}
          end

        expected =
          for reason <- reasons, do: {:ok, [crash_reason: reason, registered_name: :my_server]}

        assert {kind, run(calls, tmp_dir, :all, translator?: true)} == {kind, expected}
      end
    end

    test "the inspect options of Logger's translator", %{tmp_dir: tmp_dir} do
      opts = [limit: 2, charlists: :as_lists]
      server_report = %{@server_report | reason: :my_reason, state: [1, 2, 3]}
      plain_report = [a: [1, 2, 3], b: ~c"abc"]

      calls =
        for report <- [server_report, plain_report],
            do: {:format_with_inspect_opts, [opts, report_event(report)]}

      assert [ok: server_text, ok: plain_text] = run_on_both_pages(calls, tmp_dir)
      assert server_text =~ "State: [1, 2, ...]"
      assert plain_text == "[error] " <> inspect(plain_report, opts)
    end

    test "the report of a task that ended, below the error level", %{tmp_dir: tmp_dir} do
      report = %{
        label: {Task.Supervisor, :terminating},
        report: %{
          name: :my_task,
          starter: :my_starter,
          function: :my_fun,
          args: [],
          reason: {:my_reason, [@frame]},
          process_label: :undefined
        }
      }

      event = %{report_event(report) | level: :warning}
      calls = [format_translated: [:info, [@translator], event]]

      assert Logger.Translator.translate(:info, :warning, :report, {report.label, report.report}) ==
               :none

      assert [ok: "[warning] [label: {Task.Supervisor, :terminating}, report: %{" <> _rest] =
               run_on_both_pages(calls, tmp_dir)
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

  # The page has no Logger.Utils.translator/2, which needs code that can change a handler. The server
  # runs it.
  test "translate/2 stops the same reports as Logger without its translator", %{tmp_dir: tmp_dir} do
    terminate_labels =
      for server <- [:gen_event, :gen_server, :gen_statem], do: {server, :terminate}

    task_values = %{
      name: :my_task,
      starter: :my_starter,
      function: :my_fun,
      args: [],
      reason: :my_reason,
      process_label: :undefined
    }

    reports =
      for(label <- terminate_labels, do: %{label: label, my_key: 1}) ++
        [
          %{label: {:gen_server, :no_handle_info}, my_key: 1},
          %{label: {:error_logger, :error_msg}, my_key: 1},
          %{label: :my_label, my_key: 1},
          %{label: :my_label},
          %{label: :my_label, my_key: 1, report: [a: 1]},
          %{label: :my_label, report: [a: 1]},
          %{label: {:error_logger, :error_msg}, args: [1], format: ~c"~p"},
          %{label: {:error_logger, :error_msg}, args: [1], format: ~c"~p", my_key: 1},
          %{label: {Task.Supervisor, :terminating}, my_key: 1, report: task_values},
          %{my_key: 1},
          [label: :my_label]
        ]

    msgs = [{:string, "x"}, {~c"~p", [1]} | Enum.map(reports, &{:report, &1})]

    args =
      for msg <- msgs do
        config = %{otp: true, sasl: false, translators: [@translator]}
        [%{level: :error, msg: msg, meta: %{}}, config]
      end

    expected =
      for call_args <- args do
        case apply(Logger.Utils, :translator, call_args) do
          :stop -> {:ok, :stop}
          _not_stopped -> {:ok, :ignore}
        end
      end

    assert {:ok, :stop} in expected

    assert args
           |> Enum.map(&{:translate, &1})
           |> run(tmp_dir) == expected
  end

  # The servers of the test VM run with Logger, whose translator gives the metadata to compare with.
  test "translate_message/4 gives the same metadata as Logger's translator", %{tmp_dir: tmp_dir} do
    exception = %RuntimeError{message: "my message"}
    missing_frame = {:my_module, :my_missing_fun, 1, []}
    error_info_frame = {:my_module, :my_fun, 2, [error_info: %{module: @callbacks}]}

    crashes = [
      {exception, [@frame]},
      {%{__struct__: :my_struct}, [@frame]},
      {:badarith, [@frame]},
      {:badarg, [error_info_frame]},
      {:my_error, [error_info_frame]},
      {{:badarg, :my_value}, [@frame]},
      {{:badkey, :my_key, :my_value}, [@frame]},
      {{:badmatch, :my_value}, [@frame]},
      {:function_clause, [{:my_module, :my_fun, [1, 2], []}, @frame]},
      {:undef, [missing_frame, @frame]},
      {:undef, [{:my_module, :__changeset__, [], []}]},
      {:"function not exported", [missing_frame, @frame]},
      {:"module could not be loaded", [{:my_module, :my_missing_fun, [1, 2], []}]},
      {{:nocatch, :my_value}, [@frame]},
      {:my_reason, [@frame]}
    ]

    stops = [
      :my_reason,
      exception,
      {:my_reason, 1},
      {:my_reason, [1]},
      {:my_reason, [{:a, :b, :c, []}]},
      {:badarith, [@frame | :my_tail]},
      {:badarith, [{:my_module, :my_fun, 2, [:x | :y]}]},
      {:badarg, []},
      {:my_reason, []}
    ]

    event_reasons =
      Enum.map(crashes ++ stops, &{:EXIT, &1}) ++ crashes ++ stops

    statem_reasons = [
      {:exit, :my_reason, [1]},
      {:error, :badarg, []}
      | for(kind <- [:error, :exit, :throw], {value, stack} <- crashes, do: {kind, value, stack})
    ]

    statem_report = %{
      label: {:gen_statem, :terminate},
      name: :my_statem,
      queue: [],
      postponed: [],
      callback_mode: :state_functions,
      state_enter: false,
      state: :my_state,
      reason: nil,
      client_info: :undefined,
      process_label: :undefined
    }

    event_report = %{
      label: {:gen_event, :terminate},
      handler: :my_handler,
      name: :my_manager,
      last_message: :my_message,
      state: 123,
      reason: nil,
      process_label: :undefined
    }

    task_values = %{
      name: :my_task,
      starter: :my_starter,
      function: :my_fun,
      args: [],
      reason: nil,
      process_label: :undefined
    }

    task_report = fn values -> %{label: {Task.Supervisor, :terminating}, report: values} end

    reports =
      for(reason <- crashes ++ stops, do: %{@server_report | reason: reason}) ++
        for(reason <- statem_reasons, do: %{statem_report | reason: reason}) ++
        for(reason <- event_reasons, do: %{event_report | reason: reason}) ++
        for(reason <- crashes ++ stops, do: task_report.(%{task_values | reason: reason})) ++
        [
          %{@server_report | name: {:my_name, 1}},
          %{statem_report | name: "my name", reason: {:exit, :my_reason, [@frame]}},
          %{event_report | name: [1], reason: :my_reason},
          task_report.(%{task_values | name: {:my_name, 1}, reason: :my_reason})
        ]

    messages = Enum.map(reports, &translator_message/1)

    results =
      messages
      |> Enum.map(&{:translate_message, [:error, &1]})
      |> run(tmp_dir, :all, stacktraces: true, translator?: true)

    for {message, result} <- Enum.zip(messages, results) do
      {:ok, _text, metadata} = Logger.Translator.translate(:info, :error, :report, message)
      assert {message, result} == {message, {:ok, metadata}}
    end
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
