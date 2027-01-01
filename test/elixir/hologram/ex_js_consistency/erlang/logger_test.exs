defmodule Hologram.ExJsConsistency.Erlang.LoggerTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/logger_test.mjs
  Always update both together.
  """

  # Not async, since the log of tests that run at the same time would be captured too.
  use Hologram.Test.BasicCase, async: false

  import ExUnit.CaptureLog

  @moduletag :consistency

  @frame {:my_module, :my_fun, 2, [file: ~c"my_file.erl", line: 12]}

  defp domain_meta(domain), do: %{domain: domain}

  # log_allowed/4 is private, and macro_log/4,5 only pass their args on to it.
  defp macro_log(location, {fun_or_format, args}, metadata) do
    :logger.macro_log(location, :error, fun_or_format, args, metadata)
  end

  defp macro_log(location, message, metadata) do
    :logger.macro_log(location, :error, message, metadata)
  end

  # What Elixir's Logger prints for the message at the error level, or nil when it prints nothing.
  defp log_error(message, metadata \\ %{}, location \\ %{}) do
    log =
      capture_log([format: "$message", colors: [enabled: false]], fn ->
        assert macro_log(location, message, metadata) == :ok
      end)

    if log != "", do: log
  end

  defp terminate_report(entries \\ %{}) do
    Map.merge(
      %{
        label: {:gen_server, :terminate},
        name: :my_server,
        last_message: :my_message,
        state: 123,
        log: [],
        reason: {:badarith, [@frame]},
        client_info: :undefined,
        process_label: :undefined
      },
      entries
    )
  end

  # What Elixir's Logger gives for the report at the debug level, which is its default.
  defp translate(report) do
    {:ok, chardata, _metadata} =
      Logger.Translator.translate(:debug, :error, :report, {:logger, report})

    IO.chardata_to_string(chardata)
  end

  describe "log_allowed/4, string" do
    test "binary" do
      assert log_error("zażółć") == "zażółć"
    end

    test "charlist" do
      assert log_error(~c"zażółć") == "zażółć"
    end

    test "chardata" do
      assert log_error(["abc", 32, [~c"xyz"]]) == "abc xyz"
    end

    test "empty list" do
      log =
        capture_log([format: "$level: $message", colors: [enabled: false]], fn ->
          assert macro_log(%{}, [], %{}) == :ok
        end)

      assert log == "error: "
    end
  end

  describe "log_allowed/4, fun and arg" do
    test "prints the string the fun returns for the arg" do
      assert log_error({fn arg -> arg end, "my arg"}) == "my arg"
    end

    test "prints the format and args the fun returns" do
      assert log_error({fn _arg -> {~c"my ~ts", ["text"]} end, 1}) == "my text"
    end

    test "prints the report the fun returns" do
      assert log_error({fn arg -> %{a: arg} end, 1}) == "[a: 1]"
    end

    test "uses the metadata the fun returns" do
      assert log_error({fn arg -> {arg, domain_meta([:otp, :sasl])} end, "my arg"}) == nil
    end

    test "prints the message of a fun that returns metadata" do
      assert log_error({fn arg -> {arg, %{a: 1}} end, "my arg"}) == "my arg"
    end

    test "prints nothing when the fun returns ignore" do
      assert log_error({fn _arg -> :ignore end, 1}) == nil
    end
  end

  describe "log_allowed/4, format and args" do
    test "goes through io_lib:format/2" do
      assert log_error({~c"my ~ts", ["text"]}) == "my text"
    end
  end

  describe "log_allowed/4, report" do
    test "map without a report callback" do
      assert log_error(%{a: 1}) == "[a: 1]"
    end

    test "keyword list without a report callback" do
      assert log_error(a: 1) == "[a: 1]"
    end

    test "report callback with arity 1" do
      fun = fn %{a: a} -> {~c"my ~p", [a]} end

      assert log_error(%{a: 1}, %{report_cb: fun}) == "my 1"
    end

    test "report callback with arity 2" do
      fun = fn report, config -> inspect({report, config.depth, config.single_line}) end

      assert log_error(%{a: 1}, %{report_cb: fun}) == "{%{a: 1}, :unlimited, false}"
    end
  end

  describe "log_allowed/4, reports that are left out" do
    test "OTP's supervisor and crash reports" do
      assert log_error("x", domain_meta([:otp, :sasl])) == nil
    end

    test "domain given in the metadata of the process" do
      metadata = domain_meta([:otp, :sasl])
      :logger.set_process_metadata(metadata)

      assert log_error("x") == nil
    end

    test "domain a message fun puts in the metadata of the process" do
      metadata = domain_meta([:otp, :sasl])

      fun = fn arg ->
        :logger.set_process_metadata(metadata)
        arg
      end

      assert log_error({fun, "x"}) == nil
    end

    test "domain a message fun that raises puts in the metadata of the process" do
      metadata = domain_meta([:otp, :sasl])

      fun = fn _arg ->
        :logger.set_process_metadata(metadata)
        raise ArgumentError, "my error"
      end

      assert log_error({fun, "x"}) == nil
    end

    test "message with a fun that raises" do
      fun = fn _arg -> raise ArgumentError, "my error" end

      assert log_error({fun, 1}, domain_meta([:otp, :sasl])) == nil
    end

    test "report with a callback that raises and the domain of such a report from the fun" do
      metadata = %{domain: [:otp, :sasl], report_cb: fn _report -> raise "my error" end}

      assert log_error({fn _arg -> {%{a: 1}, metadata} end, 1}) == nil
    end

    test "supervisor reports of error_logger" do
      assert log_error("x", domain_meta([:supervisor_report])) == nil
    end

    test "domain given in the location" do
      assert log_error("x", %{}, domain_meta([:otp, :sasl])) == nil
    end

    test "keeps the other reports of OTP" do
      assert log_error("x", domain_meta([:otp])) == "x"
    end

    test "keeps a message with another domain" do
      assert log_error("x", domain_meta([:elixir])) == "x"
    end
  end

  describe "log_allowed/4, gen_server terminate report" do
    setup do
      [
        banner: "** (ArithmeticError) bad argument in arithmetic expression",
        frame_line: "    my_file.erl:12: :my_module.my_fun/2"
      ]
    end

    test "crash", %{banner: banner, frame_line: frame_line} do
      assert translate(terminate_report()) ==
               "GenServer :my_server terminating\n#{banner}\n#{frame_line}\n" <>
                 "Last message: :my_message\nState: 123"
    end

    test "ignores the report callback" do
      fun = fn _report -> {~c"x", []} end

      assert log_error(terminate_report(), %{report_cb: fun}) =~
               "GenServer :my_server terminating"
    end

    test "exit with a stacktrace", %{frame_line: frame_line} do
      assert translate(terminate_report(%{reason: {:my_reason, [@frame]}})) ==
               "GenServer :my_server terminating\n** (stop) :my_reason\n#{frame_line}\n" <>
                 "Last message: :my_message\nState: 123"
    end

    test "stop reason" do
      assert translate(terminate_report(%{reason: :my_reason})) ==
               "GenServer :my_server terminating\n** (stop) :my_reason\n" <>
                 "Last message: :my_message\nState: 123"
    end

    test "crash whose top frame has args", %{banner: banner} do
      report = terminate_report(%{reason: {:badarith, [{:erlang, :+, [:a, 1], []}]}})

      assert translate(report) =~ "terminating\n#{banner}\n    "
    end

    test "exit with a struct that isn't an exception" do
      report = terminate_report(%{reason: {%Version{major: 1, minor: 2, patch: 3}, [@frame]}})

      assert translate(report) =~ "terminating\n** (stop) %Version{"
    end

    test "exit with a plain map shaped like an exception" do
      report = terminate_report(%{reason: {%{__exception__: true}, [@frame]}})

      assert translate(report) =~ "terminating\n** (stop) %{__exception__: true}\n"
    end

    # The client shows U+FFFD for the invalid bytes.
    test "crash whose message isn't valid UTF-8", %{frame_line: frame_line} do
      report = terminate_report(%{reason: {%ArgumentError{message: <<97, 255>>}, [@frame]}})

      {:ok, iodata, _metadata} =
        Logger.Translator.translate(:debug, :error, :report, {:logger, report})

      # Not translate/1, which raises for invalid UTF-8.
      assert IO.iodata_to_binary(iodata) =~
               "terminating\n** (ArgumentError) " <> <<97, 255>> <> "\n#{frame_line}\n"
    end

    test "bad return value" do
      report = terminate_report(%{reason: {{:bad_return_value, :oops}, [@frame]}})

      assert translate(report) =~ "terminating\n** (stop) bad return value: :oops\n"
    end

    test "stop reason that is a tuple with a list of tuples" do
      report = terminate_report(%{reason: {:my_reason, [{:a, :b, :c, []}]}})

      assert translate(report) =~ "\n** (stop) {:my_reason, [{:a, :b, :c, []}]}\n"
    end

    test "stop reason that is a tuple with a list of other terms" do
      assert translate(terminate_report(%{reason: {:badarith, [1]}})) =~
               "\n** (stop) {:badarith, [1]}\n"
    end

    test "process label", %{frame_line: frame_line} do
      assert translate(terminate_report(%{process_label: :my_label})) =~
               "#{frame_line}\nProcess Label: :my_label\nLast message: "
    end

    test "live client", %{frame_line: frame_line} do
      report = terminate_report(%{client_info: {self(), {:my_client, [@frame]}}})

      text = translate(report)

      assert String.ends_with?(
               text,
               "\nLast message (from :my_client): :my_message\nState: 123\n" <>
                 "Client :my_client is alive\n\n#{frame_line}"
             )
    end

    test "dead client" do
      pid_text = inspect(self())
      report = terminate_report(%{client_info: {self(), :dead}})
      text = translate(report)

      assert String.ends_with?(
               text,
               "\nLast message (from #{pid_text}): :my_message\nState: 123\n" <>
                 "Client #{pid_text} is dead"
             )
    end
  end
end
