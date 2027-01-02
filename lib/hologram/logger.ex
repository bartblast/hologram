# Named the Erlang way, so the compiler takes it from its BEAM file like an OTP module. Only code
# compiled that way can pause, and a report callback can wait for messages.
defmodule :hologram_logger do
  @moduledoc false

  # The client's default log handler, its formatter and the two filters every message goes through. The
  # handler prints to the browser console the texts that Elixir's Logger shows on the server, with
  # [level] as the only thing before them. The logger table names the functions (see
  # assets/js/erts/ets_tables.mjs).
  #
  # It also decides where the filters and the handlers run. On the BEAM that's always the process that
  # logs. On the client some code can't wait for messages, like a template or a command's callback, and a
  # handler of the app's own can, like by calling a server. So an event logged there goes to the
  # hologram_log_events process, which the client starts on demand (see :hologram_kernel).
  #
  # Only the client runs them. The server has the handler and the formatter of Logger.

  @behaviour :logger_formatter
  @behaviour :logger_handler

  # The process dictionary's key of the number of the last event hologram_log_events has handled.
  @handled_event_key :"$hologram_handled_log_event"

  # The process dictionary's key of the number of the last event a process sent to hologram_log_events.
  @sent_event_key :"$hologram_sent_log_event"

  # The labels Logger.Translator translates in a report that isn't just a label and a report. It skips such
  # a report with any other label, except the formats of error_logger (see skipped_report?/1).
  @translated_labels [
    {:gen_event, :terminate},
    {:gen_server, :terminate},
    {:gen_statem, :terminate}
  ]

  @doc """
  Returns whether a process can be spawned, which takes pausable execution. Implemented in JavaScript.
  """
  @spec can_spawn() :: boolean
  def can_spawn, do: :erlang.nif_error(:client_only)

  @doc """
  Returns whether the running code can wait for a message: it runs in a spawned process, and no JS that
  has to have its result at once called it. Implemented in JavaScript.
  """
  @spec can_wait() :: boolean
  def can_wait, do: :erlang.nif_error(:client_only)

  @doc """
  Accepts any config, since the formatter reads none.
  """
  @impl :logger_formatter
  @spec check_config(:logger.formatter_config()) :: :ok
  def check_config(_config), do: :ok

  @doc """
  Returns the level and the text `Logger.Formatter.format_event/2` gives for the message. The text
  isn't truncated, as that only protects the storage of a server's logs.

  Raises when a message can't be formatted or its report callback raises, like that function.
  """
  @impl :logger_formatter
  @spec format(:logger.log_event(), :logger.formatter_config()) :: :unicode.chardata()
  def format(%{level: level, msg: msg, meta: meta}, _config) do
    with_level(level, format_message(msg, meta))
  end

  @doc """
  Returns the text of the report of a gen_server, a gen_statem, a gen_event handler or a `Task` that ended,
  and the crash reason `Logger.Translator` puts in the metadata for it, an exception or a term with a
  stacktrace. Neither fails on a value that can't be printed.
  Its state and whether its client is alive are in it only when the given primary level is `:debug`. The
  values `Logger.Translator` inspects with the `:translator_inspect_opts` of Logger's env are inspected
  with the given options. Implemented in JavaScript.
  """
  @spec format_terminate(map, :logger.level() | :all | :none, keyword) ::
          {String.t(), {term, [term]}}
  def format_terminate(_report, _primary_level, _inspect_opts),
    do: :erlang.nif_error(:client_only)

  @doc """
  Prints the message to the browser console, with the text the config's formatter gives. Catches the
  Elixir and Erlang errors of every class: a formatter that fails gets its message printed in Erlang
  syntax, and one whose text can't be used gets a message that says so, with the texts OTP's handlers
  give. What went wrong is logged at the debug level from another process. The runtime's own errors, like
  the one for a function that isn't ported yet, pass through, as in all compiled code.
  """
  @impl :logger_handler
  @spec log(:logger.log_event(), :logger_handler.config()) :: :ok
  def log(%{level: level} = event, %{formatter: {formatter, config}}) do
    print(level, format_binary(event, formatter, config))
  end

  @doc """
  Runs the filters and the handlers for the event, like `:logger_backend.log_allowed/3`, which it stands
  in for in the functions of `:logger` (see `Hologram.Compiler.CompiledErlang.beam_file/2`).

  They run in another process when the running code can't wait and one of them could: when the page has
  other handlers or filters than it starts with. The next events of the same process go there too until
  that one has handled the earlier ones, so a handler gets the events of a process in order.
  """
  @spec log_allowed(:logger.log_event(), :ets.table(), :logger.primary_config()) :: :ok
  def log_allowed(event, table, config) do
    if not can_spawn() or starting_settings?(table, config),
      do: :logger_backend.log_allowed(event, table, config),
      else: __MODULE__.log_with_app_settings(event, table, config)
  end

  @doc """
  Logs the message from a new process, whose group leader is the page's standard output device and which
  has no metadata, as the BEAM does for a function of a server that logs. Returns once it's logged when
  the running code can wait. Without processes it logs from the running code.
  """
  @spec log_apart(:logger.level(), :io.format(), [term]) :: :ok
  def log_apart(level, format, args) do
    cond do
      not can_spawn() ->
        :logger.log(level, format, args)

      can_wait() ->
        {_pid, ref} = spawn_monitor(fn -> log_as_user(level, format, args) end)

        receive do
          {:DOWN, ^ref, :process, _pid, _reason} -> :ok
        end

      true ->
        spawn(fn -> log_as_user(level, format, args) end)
        :ok
    end
  end

  @doc """
  Runs the filters and the handlers for the event on a page with other ones than it starts with: in the
  running code when it can wait and the hologram_log_events process has no earlier event of its process
  left to handle, else in that process.

  Only a page that can add a handler or a filter, or change one, has it (see
  `Hologram.Compiler.FixedOptions`). `log_allowed/3` calls it with the module's name, since the functions
  a function calls without one are always compiled along with it.
  """
  @spec log_with_app_settings(:logger.log_event(), :ets.table(), :logger.primary_config()) :: :ok
  def log_with_app_settings(event, table, config) do
    if can_wait() and not queued_events?(),
      do: :logger_backend.log_allowed(event, table, config),
      else: log_elsewhere(event, table, config)
  end

  @doc """
  Prints the text to the browser console at the given level. Implemented in JavaScript.
  """
  @spec print(:logger.level(), String.t()) :: :ok
  def print(_level, _text), do: :erlang.nif_error(:client_only)

  @doc """
  A filter that stops the messages below the level set for the process. Ignores a level that isn't one,
  since a filter that raises is removed.
  """
  @spec process_level(:logger.log_event(), term) :: :ignore | :stop
  def process_level(event, extra) do
    Logger.Utils.process_level(event, extra)
  catch
    _kind, _reason -> :ignore
  end

  @doc """
  Runs the filters and the handlers for the events that `log_allowed/3` sends to the process, one at a
  time, in the order they were logged in. Never returns.

  The process is registered as hologram_log_events, and traps exits. Other messages are dropped.
  """
  @spec run_events() :: no_return
  def run_events do
    receive do
      {:hologram_log_event, number, event, table, config, process_level} ->
        set_process_level(process_level)
        :logger_backend.log_allowed(event, table, config)
        Process.put(@handled_event_key, number)

      _message ->
        :ok
    end

    run_events()
  end

  @doc """
  A filter that stops the reports Logger leaves out by default: the supervisor and crash reports, and
  the ones with a label that its translator skips. It also translates the reports of OTP like Logger's
  own filter, so the later filters and the handlers get them with their text. The text of a server or a
  task that ended is the client's own one (see `format_terminate/3`).

  Only a page that can change the handlers or the filters after this one, or add or remove a translator,
  has Logger's translator (see `Hologram.Compiler.FixedOptions`). On any other page only the default
  handler gets the event, so only the reports that it prints with the client's own text are translated.
  """
  @spec translate(:logger.log_event(), map) :: :ignore | :stop | :logger.log_event()
  def translate(%{meta: %{domain: [:otp, :sasl | _rest]}}, %{sasl: false}), do: :stop

  def translate(%{meta: %{domain: [:supervisor_report | _rest]}}, %{sasl: false}), do: :stop

  def translate(event, config) do
    cond do
      function_exported?(Logger.Utils, :translator, 2) -> translate_with_logger(event, config)
      terminate_event?(event) -> translate_terminate(event)
      skipped_report?(event) -> :stop
      true -> :ignore
    end
  end

  @doc """
  The translator that runs in the place of `Logger.Translator.translate/4`, with the same args and results.
  The report of a server or a task that ended doesn't go to that function, which fails on a value that
  can't be printed. It gets the client's own text, which has Hologram's hint for a function the client
  lacks, and the metadata that function gives it (see `format_terminate/3`).
  """
  @spec translate_message(
          :logger.level() | :all | :none,
          :logger.level(),
          :format | :report,
          term
        ) ::
          {:ok, :unicode.chardata(), keyword} | {:ok, :unicode.chardata()} | :skip | :none
  def translate_message(primary_level, level, kind, message) do
    report = if kind == :report, do: message_report(message)

    if terminate_report?(report, level) do
      {text, crash_reason} = format_terminate(report, primary_level, translator_inspect_opts())
      {:ok, text, [{:crash_reason, crash_reason} | registered_name(report)]}
    else
      Logger.Translator.translate(primary_level, level, kind, message)
    end
  end

  @doc """
  A report callback that gives the text a report was translated to, like `Logger.Utils.translated_cb/1`,
  which needs more code.
  """
  @spec translated_cb(map) :: {:io.format(), [term]}
  def translated_cb(%{elixir_translation: translation}), do: {~c"~ts", [translation]}

  # Runs the filters and the handlers in the hologram_log_events process. While the handlers of the app's
  # own are all that could wait, the message is printed first, in the running code, so it's in the console
  # when the log call returns, also when a handler is stuck.
  #
  # The level set for the running process goes along, since the filter that stops the messages below it
  # reads it from the dictionary of the process it runs in.
  defp log_elsewhere(event, table, %{handlers: handlers} = config) do
    default_config = %{config | handlers: [:default]}

    new_handlers =
      if :default in handlers and starting_settings?(table, default_config) do
        :logger_backend.log_allowed(event, table, default_config)
        List.delete(handlers, :default)
      else
        handlers
      end

    # Later events have higher numbers.
    number = :erlang.unique_integer([:monotonic])

    message =
      {:hologram_log_event, number, event, table, %{config | handlers: new_handlers},
       Logger.get_process_level(self())}

    send(:hologram_log_events, message)
    Process.put(@sent_event_key, number)

    :ok
  end

  defp log_as_user(level, format, args) do
    Process.group_leader(self(), Process.whereis(:user))
    :logger.log(level, format, args)
  end

  # Logger.Utils gives a translator a report that has only a label and a report split in two.
  defp message_report({:logger, report}), do: report

  defp message_report({label, report}), do: %{label: label, report: report}

  # Whether hologram_log_events still has to handle an event the running process sent it. One that started
  # anew has handled none, so it counts as having the event until it has handled the next one.
  defp queued_events? do
    with sent when sent != nil <- Process.get(@sent_event_key),
         pid when pid != nil <- Process.whereis(:hologram_log_events),
         {_item, handled} when not is_integer(handled) or handled < sent <-
           :erlang.process_info(pid, {:dictionary, @handled_event_key}) do
      true
    else
      _none_queued ->
        Process.delete(@sent_event_key)
        false
    end
  end

  # Mirrors registered_name/1 of Logger.Translator. A task keeps its name with its other values.
  defp registered_name(%{label: {Task.Supervisor, _type}, report: report}),
    do: registered_name(report)

  defp registered_name(%{name: name}) when is_atom(name), do: [registered_name: name]

  defp registered_name(_report), do: []

  # Logger's own translator is swapped for translate_message/4, so the client's text and metadata replace
  # only what that one gives. The app's translators keep their places and run once. A text that one of them
  # got by calling Logger's own translator counts as the app's.
  defp translate_with_logger(event, %{translators: translators} = config) do
    new_translators =
      Enum.map(translators, fn
        {Logger.Translator, :translate} -> {__MODULE__, :translate_message}
        translator -> translator
      end)

    Logger.Utils.translator(event, %{config | translators: new_translators})
  end

  # Does what Logger's filter does with the event, without the metadata, which only other handlers and
  # filters could read.
  defp translate_terminate(%{msg: {:report, report}, meta: meta} = event) do
    # The level is the one Logger's translator takes too, which can differ from the one set for a module.
    %{level: primary_level} = :logger.get_primary_config()

    {text, _crash_reason} = format_terminate(report, primary_level, translator_inspect_opts())

    %{
      event
      | msg: {:report, Map.put(report, :elixir_translation, text)},
        meta: Map.put(meta, :report_cb, &__MODULE__.translated_cb/1)
    }
  end

  defp translator_inspect_opts,
    do: :application.get_env(:logger, :translator_inspect_opts, [])

  # Whether the server would stop the event because Logger.Translator skips it. That's the only translator
  # of a page without Logger.Utils.translator/2. The server translates the first two kinds of reports in
  # another way. The only one it skips there is a crash report, which the domain stops before.
  defp skipped_report?(%{
         msg: {:report, %{label: {:error_logger, _type}, format: _format, args: _args}}
       }),
       do: false

  defp skipped_report?(%{msg: {:report, %{label: _label, report: _report} = report}})
       when map_size(report) == 2,
       do: false

  defp skipped_report?(%{msg: {:report, %{label: label}}}), do: label not in @translated_labels

  defp skipped_report?(_event), do: false

  defp set_process_level(nil), do: Logger.delete_process_level(self())

  defp set_process_level(level), do: Logger.put_process_level(self(), level)

  # Whether all the filters and handlers are ones a page starts with (see assets/js/erts/ets_tables.mjs),
  # which don't wait on their own. Some of them can be removed, and the default handler's formatter can
  # have another config, since a page without log_with_app_settings/3 can do that too. The handler's level
  # doesn't matter, as it can't make it wait.
  defp starting_settings?(table, %{filters: filters, handlers: handlers}) do
    starting_filters = [
      logger_translator:
        {&__MODULE__.translate/2,
         %{otp: true, sasl: false, translators: [{Logger.Translator, :translate}]}},
      logger_process_level: {&__MODULE__.process_level/2, []}
    ]

    filters -- starting_filters == [] and
      (handlers == [] or (handlers == [:default] and starting_handler?(table)))
  end

  defp starting_handler?(table) do
    match?(
      {:ok, %{filters: [], formatter: {__MODULE__, _config}, module: __MODULE__}},
      :logger_config.get(table, :default)
    )
  end

  # The server turns the text into a binary outside of the code that catches the formatter's errors,
  # and gives one that isn't valid chardata another message.
  defp format_binary(event, formatter, config) do
    text = try_format(event, formatter, config)

    try do
      text_to_binary(text)
    catch
      kind, reason ->
        log_failure(event,
          formatter_error: formatter,
          config: config,
          log_event: event,
          bad_return_value: text,
          caught: {kind, reason, __STACKTRACE__}
        )

        "FORMATTER ERROR: bad return value"
    end
  end

  defp text_to_binary(text) do
    case :unicode.characters_to_binary(text, :utf8) do
      binary when is_binary(binary) -> binary
      error -> throw(error)
    end
  end

  defp try_format(%{level: level, msg: msg} = event, formatter, config) do
    formatter.format(event, config)
  catch
    kind, reason ->
      log_failure(event,
        formatter_crashed: formatter,
        config: config,
        log_event: event,
        reason: {kind, reason, :logger.filter_stacktrace(__MODULE__, __STACKTRACE__)}
      )

      # The 0 keeps the text on one line, as OTP's formatter does.
      with_level(level, :io_lib.format(~c"FORMATTER CRASH: ~0tp", [msg]))
  end

  # Logs what went wrong in the formatter the way OTP's handlers do (see logger_h_common:try_format/3 and
  # do_log_to_binary/2 there). When the event is itself such a message, OTP's function prints the new one
  # without the log handlers, so a formatter that fails on every message can't loop.
  defp log_failure(event, report) do
    if :logger.allow(:debug, __MODULE__) and can_spawn() do
      location = %{
        file: ~c"lib/hologram/logger.ex",
        line: __ENV__.line,
        mfa: {__MODULE__, :log_failure, 2}
      }

      :logger_server.do_internal_log(:debug, location, event, [report])
    end
  end

  defp with_level(level, text), do: ["[", Atom.to_string(level), "] ", text]

  defp format_message({:report, report}, meta), do: format_report(report, meta)

  defp format_message({:string, chardata}, _meta) do
    case find_invalid(chardata) do
      {:ok, term} ->
        "cannot truncate chardata because it contains something that is not valid chardata: " <>
          inspect(term)

      :error ->
        chardata
    end
  end

  defp format_message({format, args}, _meta) do
    format
    |> :io_lib.scan_format(args)
    |> Enum.map(&inspect_arg/1)
    |> :io_lib.build_text()
  end

  # Comparing with a capture would add the function and the ones it calls, over 1 KB gzipped, to each page
  # that logs.
  defp default_callback?(callback) do
    :erlang.fun_info(callback, :module) == {:module, :logger} and
      :erlang.fun_info(callback, :name) == {:name, :format_otp_report}
  end

  defp format_report(report, %{report_cb: callback} = meta) do
    cond do
      # Logger shows a report with OTP's default callback the way it shows one without any.
      is_function(callback, 1) and not default_callback?(callback) ->
        report
        |> callback.()
        |> format_message(meta)

      is_function(callback, 2) ->
        callback.(report, %{chars_limit: :unlimited, depth: :unlimited, single_line: false})

      true ->
        inspect_report(report)
    end
  end

  defp format_report(report, _meta), do: inspect_report(report)

  defp inspect_report(report) when is_map(report) do
    report
    |> Map.to_list()
    |> inspect(translator_inspect_opts())
  end

  defp inspect_report(report), do: inspect(report, translator_inspect_opts())

  defp terminate_event?(%{level: level, msg: {:report, report}}),
    do: terminate_report?(report, level)

  defp terminate_event?(_event), do: false

  # Whether it's the report of a server or a task that ended, which Logger.Translator gives a text. It
  # does that for a task only at the error level, and when the report has no other keys.
  defp terminate_report?(
         %{
           label: {:gen_server, :terminate},
           client_info: _client_info,
           last_message: _last_message,
           name: _name,
           reason: _reason,
           state: _state
         },
         _level
       ),
       do: true

  defp terminate_report?(
         %{
           label: {:gen_statem, :terminate},
           callback_mode: _callback_mode,
           client_info: _client_info,
           name: _name,
           postponed: _postponed,
           queue: _queue,
           reason: {_kind, _reason, _stacktrace},
           state: _state,
           state_enter: _state_enter
         },
         _level
       ),
       do: true

  defp terminate_report?(
         %{
           label: {:gen_event, :terminate},
           handler: _handler,
           last_message: _last_message,
           name: _name,
           reason: _reason,
           state: _state
         },
         _level
       ),
       do: true

  defp terminate_report?(
         %{
           label: {Task.Supervisor, :terminating},
           report: %{
             args: _args,
             function: _function,
             name: _name,
             process_label: _process_label,
             reason: _reason,
             starter: _starter
           }
         } = report,
         :error
       )
       when map_size(report) == 2,
       do: true

  defp terminate_report?(_report, _level), do: false

  # The first part of the chardata that Logger refuses. It takes any integer from 0 up.
  defp find_invalid([head | tail]) do
    with :error <- find_invalid(head), do: find_invalid(tail)
  end

  defp find_invalid(term)
       when term == [] or is_binary(term) or (is_integer(term) and term >= 0),
       do: :error

  defp find_invalid(term), do: {:ok, term}

  # Gives a value for ~p, ~P, ~w or ~W in Elixir syntax, like Logger.Utils.scan_inspect/4. Calling that
  # function would add 5 KB gzipped to each page that logs: it has code that truncates, and the
  # %Inspect.Opts{} in it names :syntax_colors (see Hologram.Compiler.FixedOptions).
  defp inspect_arg(%{control_char: char, args: [term | rest], width: width} = spec)
       when char in ~c"pPwW" do
    defaults = Inspect.Opts.new([])
    line_width = if(char in ~c"wW", do: :infinity, else: width)

    opts = %{
      defaults
      | charlists: if(spec.strings, do: defaults.charlists, else: :as_lists),
        # An app can replace the default one, which Logger doesn't use here.
        inspect_fun: &Inspect.inspect/2,
        limit: if(rest == [], do: defaults.limit, else: hd(rest)),
        width: line_width
    }

    text =
      term
      |> Inspect.Algebra.to_doc(opts)
      |> Inspect.Algebra.format(if(line_width == :none, do: 80, else: line_width))

    %{spec | args: [text], control_char: ?s, encoding: :unicode, precision: :none, width: :none}
  end

  defp inspect_arg(char_or_spec), do: char_or_spec
end
