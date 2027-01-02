# Named the Erlang way, so the compiler takes it from its BEAM file like an OTP module. Only code
# compiled that way can pause, and a report callback can wait for messages.
defmodule :hologram_logger do
  @moduledoc false

  # The client's default log handler, its formatter and the two filters every message goes through. The
  # handler prints to the browser console the texts that Elixir's Logger shows on the server, with
  # [level] as the only thing before them. The logger table names the functions (see
  # assets/js/erts/ets_tables.mjs).
  #
  # Only the client runs them. The server has the handler and the formatter of Logger.

  @behaviour :logger_formatter
  @behaviour :logger_handler

  @doc """
  Returns whether a process can be spawned, which takes pausable execution. Implemented in JavaScript.
  """
  @spec can_spawn() :: boolean
  def can_spawn, do: :erlang.nif_error(:client_only)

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
  Returns the text of the report of a gen_server, a gen_statem or a gen_event handler that ended. Its state
  and whether its client is alive are in it only when the given primary level is `:debug`. Implemented in
  JavaScript.
  """
  @spec format_terminate(map, :logger.level() | :all | :none) :: String.t()
  def format_terminate(_report, _primary_level), do: :erlang.nif_error(:client_only)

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
  A filter that stops the supervisor and crash reports, which Logger leaves out by default.
  """
  @spec translate(:logger.log_event(), map) :: :ignore | :stop
  def translate(%{meta: %{domain: [:otp, :sasl | _rest]}}, %{sasl: false}), do: :stop

  def translate(%{meta: %{domain: [:supervisor_report | _rest]}}, %{sasl: false}), do: :stop

  def translate(_event, _config), do: :ignore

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

  # Logger's translator gives the next three reports their texts on the server, whatever their callbacks
  # are.
  defp format_message(
         {:report,
          %{
            label: {:gen_server, :terminate},
            client_info: _client_info,
            last_message: _last_message,
            name: _name,
            reason: _reason,
            state: _state
          } = report},
         _meta
       ),
       do: format_terminate_report(report)

  defp format_message(
         {:report,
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
          } = report},
         _meta
       ),
       do: format_terminate_report(report)

  defp format_message(
         {:report,
          %{
            label: {:gen_event, :terminate},
            handler: _handler,
            last_message: _last_message,
            name: _name,
            reason: _reason,
            state: _state
          } = report},
         _meta
       ),
       do: format_terminate_report(report)

  defp format_message({:report, report}, %{report_cb: callback} = meta) do
    cond do
      # Logger shows a report with OTP's default callback the way it shows one without any.
      is_function(callback, 1) and not default_callback?(callback) ->
        report
        |> callback.()
        |> format_message(meta)

      is_function(callback, 2) ->
        callback.(report, %{chars_limit: :unlimited, depth: :unlimited, single_line: false})

      true ->
        format_report(report)
    end
  end

  defp format_message({:report, report}, _meta), do: format_report(report)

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

  defp format_report(report) when is_map(report) do
    report
    |> Map.to_list()
    |> inspect()
  end

  defp format_report(report), do: inspect(report)

  # The level Logger's translator takes too, which can differ from the one set for a module.
  defp format_terminate_report(report) do
    %{level: primary_level} = :logger.get_primary_config()

    format_terminate(report, primary_level)
  end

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
