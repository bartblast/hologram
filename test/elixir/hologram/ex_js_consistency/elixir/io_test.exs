defmodule Hologram.ExJsConsistency.Elixir.IOTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/io_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true
  import ExUnit.CaptureIO

  @moduletag :consistency

  @file_path "lib/my_module.ex"
  @file_mfa {:elixir_compiler, :__FILE__, 1}
  @frame {MyModule, :my_fun, 1, [file: ~c"lib/my_module.ex", line: 11]}

  # Compares the message without the attempted clauses, which the JavaScript twin doesn't have.
  defp assert_no_warn_clause(message, stacktrace_info, fun_name, args) do
    error =
      try do
        IO.warn(message, wrap_term(stacktrace_info))
      rescue
        error in FunctionClauseError ->
          {blamed_error, _stacktrace} = Exception.blame(:error, error, __STACKTRACE__)
          blamed_error
      end

    assert Exception.message(%{error | clauses: nil}) ==
             build_function_clause_error_msg(fun_name, args)
  end

  # Checks the whole text, without the color codes it has when the tests run in a terminal. Other
  # tests can write to the same device in the meantime.
  defp assert_warning(message \\ "my warning", stacktrace_info, expected) do
    output =
      capture_io(:stderr, fn -> assert IO.warn(message, wrap_term(stacktrace_info)) == :ok end)

    assert String.replace(output, ~r/\e\[\d+m/, "") =~ "warning: #{expected}\n\n"
  end

  defp inspect_output(term, opts) do
    # credo:disable-for-next-line Credo.Check.Warning.IoInspect
    capture_io(fn -> IO.inspect(:stdio, term, opts) end)
  end

  # Checks the lines right under the message. The ones of the test's own callers follow them.
  defp assert_current_stacktrace(fun, expected_entries) do
    output = capture_io(:stderr, fun)
    lines = Enum.map_join(expected_entries, &"  #{&1}\n")

    assert output =~ "my warning\n#{lines}"
  end

  defp current_stacktrace_entry(function, line) do
    "#{Path.relative_to_cwd(__ENV__.file)}:#{line}: #{inspect(__MODULE__)}.#{function}"
  end

  # Gives the diagnostics as they are in the process dictionary, newest first, and what was printed.
  defp collect_diagnostics(fun, opts \\ []) do
    with_io(:stderr, fn ->
      {diagnostics, _all} =
        Code.with_diagnostics(opts, fn ->
          fun.()
          {diagnostics, _log} = Process.get(:elixir_code_diagnostics)
          diagnostics
        end)

      diagnostics
    end)
  end

  defp build_diagnostic(message, position, file, stacktrace) do
    %{
      severity: :warning,
      source: file,
      file: file,
      position: position,
      message: message,
      stacktrace: stacktrace,
      span: nil
    }
  end

  defp assert_collected(stacktrace_info, position, file, stacktrace) do
    {diagnostics, output} =
      collect_diagnostics(fn ->
        assert IO.warn("my warning", wrap_term(stacktrace_info)) == :ok
      end)

    assert diagnostics == [build_diagnostic("my warning", position, file, stacktrace)]
    refute output =~ "my warning"
  end

  defp location_stacktrace({module, function, arity}, line) do
    [{module, function, arity, [file: ~c"lib/my_module.ex", line: line]}]
  end

  defp env(data) do
    struct!(%{__ENV__ | module: nil, function: nil, file: @file_path, line: 7}, data)
  end

  # Each call is put in a list, so that it isn't a tail call. With an :ok after it the compiler still
  # makes it one, since the call gives :ok too.
  @warn_line __ENV__.line + 2
  defp warn_from_inner do
    [IO.warn("my warning")]
  end

  @outer_line __ENV__.line + 2
  defp warn_from_outer do
    [warn_from_inner()]
  end

  @tail_outer_line __ENV__.line + 2
  defp warn_through_tail_call do
    [tail_caller()]
  end

  defp tail_caller, do: warn_from_inner()

  @recursive_warn_line __ENV__.line + 2
  defp warn_from_recursive(0) do
    [IO.warn("my warning")]
  end

  @recursive_line __ENV__.line + 2
  defp warn_from_recursive(count) do
    [warn_from_recursive(count - 1)]
  end

  @recursive_outer_line __ENV__.line + 2
  defp warn_from_recursive_outer do
    [warn_from_recursive(3)]
  end

  defp warn_once(key, levels) do
    [IO.warn_once(key, &warn_once_message/0, levels)]
  end

  defp warn_once_message do
    send(self(), :message_called)
    "my warning"
  end

  @warn_once_line __ENV__.line + 2
  defp warn_once_from_inner(key, levels) do
    [IO.warn_once(key, &warn_once_message/0, levels)]
  end

  @warn_once_outer_line __ENV__.line + 2
  defp warn_once_from_outer(key, levels) do
    [warn_once_from_inner(key, levels)]
  end

  # The keys stay in the VM's table, so each test has its own.
  defp warn_once_key, do: {__MODULE__, make_ref()}

  # The entries of the stacktrace that warn_once_from_outer/2 prints with the given levels.
  defp warn_once_entries(levels) do
    output = capture_io(:stderr, fn -> warn_once_from_outer(warn_once_key(), levels) end)
    [_prefix, rest] = String.split(output, "my warning\n", parts: 2)
    [entries | _rest] = String.split(rest, "\n\n", parts: 2)

    String.split(entries, "\n")
  end

  describe "inspect/1" do
    # The client-only test has no counterpart here:
    # "goes to :io.put_chars/2 once :erlang.group_leader/2 has set another group leader"

    test "delegates to inspect/2" do
      output =
        capture_io(fn ->
          # credo:disable-for-next-line Credo.Check.Warning.IoInspect
          assert IO.inspect(true) == true
        end)

      assert output == "true\n"
    end
  end

  describe "inspect/2" do
    test "delegates to inspect/3" do
      output =
        capture_io(fn ->
          # credo:disable-for-next-line Credo.Check.Warning.IoInspect
          assert IO.inspect(%{b: 2, a: 1}, custom_options: [sort_maps: true]) == %{
                   a: 1,
                   b: 2
                 }
        end)

      assert output == "%{a: 1, b: 2}\n"
    end
  end

  # Also see the consistency tests in test/elixir/hologram/ex_js_consistency/interpreter/inspect_test.exs
  describe "inspect/3" do
    # The client-only tests have no counterpart here:
    # "passes the name of a device that another process took over to :io.put_chars/2"
    # "outputs to the group leader of the current process"
    # "passes :standard_io to :io.put_chars/2 when the group leader isn't the browser's own device"

    test "outputs inspected term to the :stdio device" do
      output =
        capture_io(fn ->
          # credo:disable-for-next-line Credo.Check.Warning.IoInspect
          assert IO.inspect(:stdio, %{b: 2, a: 1}, custom_options: [sort_maps: true]) == %{
                   a: 1,
                   b: 2
                 }
        end)

      assert output == "%{a: 1, b: 2}\n"
    end

    test "outputs inspected term to the :stderr device" do
      output =
        capture_io(:stderr, fn ->
          # credo:disable-for-next-line Credo.Check.Warning.IoInspect
          assert IO.inspect(:stderr, 123, []) == 123
        end)

      # Tests that run at the same time can print warnings to the same device
      assert output =~ "123\n"
    end

    test "colors the text" do
      output = inspect_output([1, 2], syntax_colors: [list: :red, number: :blue])

      assert output ==
               "\e[31m[\e[0m\e[34m1\e[0m\e[31m,\e[0m \e[34m2\e[0m\e[31m]\e[0m\n"
    end

    for {name, label, expected} <- [
          {"string", "abc", "abc: 1\n"},
          {"charlist", ~c"żó", "żó: 1\n"},
          {"atom", :abc, "abc: 1\n"},
          {"false", false, "1\n"}
        ] do
      test "label: #{name}" do
        # credo:disable-for-next-line Credo.Check.Warning.IoInspect
        output = capture_io(fn -> IO.inspect(:stdio, 1, label: unquote(label)) end)
        assert output == unquote(expected)
      end
    end

    test "label: invalid chardata" do
      # The capturing device of ExUnit answers with another error than the real one.
      assert_error ArgumentError, "argument error", fn ->
        # credo:disable-for-next-line Credo.Check.Warning.IoInspect
        IO.inspect(:user, 1, label: [:x])
      end
    end

    for {name, label} <- [
          {"string", "abc"},
          {"nil", nil},
          {"without a String.Chars implementation", Macro.escape({})}
        ] do
      test "options that aren't a keyword list: label: #{name}" do
        pair = {:label, unquote(label)}

        for {opts, rest} <- [
              {[pair, :bad], [:bad]},
              {[:bad, pair], [:bad, pair]},
              {[pair, {:label, 1, 2}], [{:label, 1, 2}]},
              {[pair | :bad], :bad}
            ] do
          # The server's message goes on with the function's clauses
          expected_msg =
            "Keyword.delete_key/2"
            |> build_function_clause_error_msg([rest, :label])
            |> Regex.escape()
            |> then(&Regex.compile!("^" <> &1))

          assert_error FunctionClauseError, expected_msg, fn ->
            # credo:disable-for-next-line Credo.Check.Warning.IoInspect
            IO.inspect(:stdio, 1, wrap_term(opts))
          end
        end
      end
    end

    test "options that aren't a keyword list: label that isn't in a pair" do
      for {tuple, text} <- [{{:label, 1, 2}, "{:label, 1, 2}"}, {{:label}, "{:label}"}] do
        assert_error CaseClauseError, "no case clause matching:\n\n    #{text}\n", fn ->
          # credo:disable-for-next-line Credo.Check.Warning.IoInspect
          IO.inspect(:stdio, 1, wrap_term([tuple, :bad]))
        end
      end
    end

    test "options that aren't a keyword list: no label" do
      expected_msg = ~r'^no function clause matching in anonymous fn/2 in Kernel\.struct/2'

      assert_error FunctionClauseError, expected_msg, fn ->
        # credo:disable-for-next-line Credo.Check.Warning.IoInspect
        IO.inspect(:stdio, 1, wrap_term([:bad]))
      end
    end

    test "prints a struct with its implementation" do
      assert inspect_output(10..20, base: :hex) == "0xA..0x14\n"
    end

    test "width: defaults to 80" do
      text_36 = String.duplicate("a", 36)
      text_37 = String.duplicate("a", 37)

      assert inspect_output([text_36, text_36], []) == ~s'["#{text_36}", "#{text_36}"]\n'
      assert inspect_output([text_37, text_36], []) == ~s'["#{text_37}",\n "#{text_36}"]\n'
    end

    test "width: given" do
      assert inspect_output([1, 2, 3], width: 9) == "[1, 2, 3]\n"
      assert inspect_output([1, 2, 3], width: 8) == "[1, 2,\n 3]\n"
    end

    test "width: :infinity" do
      text_36 = String.duplicate("a", 36)
      text_37 = String.duplicate("a", 37)

      assert inspect_output([text_37, text_36], width: :infinity) ==
               ~s'["#{text_37}", "#{text_36}"]\n'
    end

    test "width: is followed whatever pretty is" do
      for pretty <- [true, false, :abc] do
        assert inspect_output([1, 2, 3], pretty: pretty, width: 8) == "[1, 2,\n 3]\n"
      end
    end

    test "width: doesn't count the label" do
      assert inspect_output([1, 2, 3], label: "abc", width: 9) == "abc: [1, 2, 3]\n"
      assert inspect_output([1, 2, 3], label: "abc", width: 8) == "abc: [1, 2,\n 3]\n"
    end

    # The server's message goes on with the function's clause
    test "width: raises FunctionClauseError if it's invalid" do
      expected_msg =
        "Inspect.Algebra.format/2"
        |> build_function_clause_error_msg([{:doc_group, "1", :normal}, :abc])
        |> Regex.escape()
        |> then(&Regex.compile!("^" <> &1))

      assert_error FunctionClauseError, expected_msg, fn ->
        # credo:disable-for-next-line Credo.Check.Warning.IoInspect
        IO.inspect(:stdio, 1, wrap_term(width: :abc))
      end
    end

    test "raises ArgumentError for a name no device has" do
      expected_msg = build_argument_error_msg(1, "the device does not exist")

      assert_error ArgumentError, expected_msg, fn ->
        # credo:disable-for-next-line Credo.Check.Warning.IoInspect
        IO.inspect(:my_device, 1, [])
      end
    end

    # The attempted function clauses come from the clause heads the runtime script
    # registers at bundle load, which unit tests don't run, so the JavaScript twin
    # asserts the message without them.
    test "raises FunctionClauseError if the first arg is not an atom or a pid" do
      expected_msg =
        build_function_clause_error_msg("IO.inspect/3", [123, :abc, []], [
          "def inspect(device, item, opts) when (-is_atom(device)- or -is_pid(device)-) and is_list(opts)"
        ])

      assert_error FunctionClauseError, expected_msg, fn ->
        123
        |> wrap_term()
        # credo:disable-for-next-line Credo.Check.Warning.IoInspect
        |> IO.inspect(:abc, [])
      end
    end

    test "error frame carries args" do
      device = wrap_term(123)

      top_frame =
        try do
          # credo:disable-for-next-line Credo.Check.Warning.IoInspect
          IO.inspect(device, :abc, [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Elixir code inside io.ex, so its frame
      # location also carries the corresponding file and line, which the
      # client doesn't mirror.
      assert {IO, :inspect, [123, :abc, []], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end
  end

  describe "warn/1" do
    # These client-only tests have no counterpart here, but standard_devices_test.exs in
    # test/elixir/hologram/compiler/bytecode/ checks what such a process gets on the BEAM:
    # "goes to :io.put_chars/2 once another process has the name standard_error"
    # "current stacktrace, name standard_error held by another process"
    #
    # These have none either:
    # "current stacktrace, at most 6 entries" (ExUnit raises the limit)
    # "current stacktrace, client stacktraces off"

    test "handles string message" do
      output =
        ExUnit.CaptureIO.capture_io(:stderr, fn ->
          assert IO.warn("my warning") == :ok
        end)

      assert output =~ "my warning"
    end

    test "handles iodata message" do
      output =
        ExUnit.CaptureIO.capture_io(:stderr, fn ->
          assert IO.warn(["hello", " ", "world"]) == :ok
        end)

      assert output =~ "hello world"
    end

    test "current stacktrace, callers, innermost first" do
      assert_current_stacktrace(&warn_from_outer/0, [
        current_stacktrace_entry("warn_from_inner/0", @warn_line),
        current_stacktrace_entry("warn_from_outer/0", @outer_line)
      ])
    end

    test "current stacktrace, caller that made a tail call" do
      assert_current_stacktrace(&warn_through_tail_call/0, [
        current_stacktrace_entry("warn_from_inner/0", @warn_line),
        current_stacktrace_entry("warn_through_tail_call/0", @tail_outer_line)
      ])
    end

    test "current stacktrace, recursive calls" do
      assert_current_stacktrace(&warn_from_recursive_outer/0, [
        current_stacktrace_entry("warn_from_recursive/1", @recursive_warn_line),
        current_stacktrace_entry("warn_from_recursive/1", @recursive_line),
        current_stacktrace_entry("warn_from_recursive_outer/0", @recursive_outer_line)
      ])
    end

    test "current stacktrace, collected by Code.with_diagnostics/2" do
      {diagnostics, output} = collect_diagnostics(&warn_from_outer/0)

      assert [%{stacktrace: [inner, outer | _callers] = stacktrace} = diagnostic] = diagnostics
      assert diagnostic == build_diagnostic("my warning", 0, nil, stacktrace)

      assert {__MODULE__, :warn_from_inner, 0, inner_location} = inner
      assert inner_location[:line] == @warn_line

      assert {__MODULE__, :warn_from_outer, 0, outer_location} = outer
      assert outer_location[:line] == @outer_line

      refute output =~ "my warning"
    end
  end

  describe "warn/2" do
    # The client-only tests of the name standard_error have no counterpart here, but
    # standard_devices_test.exs in test/elixir/hologram/compiler/bytecode/ checks on the BEAM what a
    # process that took the name gets, and what happens when nobody has it.

    test "handles string message" do
      output =
        ExUnit.CaptureIO.capture_io(:stderr, fn ->
          assert IO.warn("my warning", []) == :ok
        end)

      assert output =~ "my warning"
    end

    test "handles iodata message" do
      output =
        ExUnit.CaptureIO.capture_io(:stderr, fn ->
          assert IO.warn(["hello", " ", "world"], []) == :ok
        end)

      assert output =~ "hello world"
    end

    test "handles a message with code points over 255" do
      assert capture_io(:stderr, fn -> IO.warn(~c"żó", []) end) =~ "żó"
    end

    test "raises ArgumentError for invalid UTF-8" do
      expected_msg = build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn -> IO.warn(<<255>>, []) end
    end

    # The client-only test has no counterpart here:
    # "name standard_error held by another process"

    test "with a location or a stacktrace, stacktrace" do
      stacktrace = [
        @frame,
        {MyModule, :my_fun, [1, :abc], []},
        {&String.length/1, 1, []}
      ]

      assert_warning(
        stacktrace,
        "my warning\n" <>
          "  lib/my_module.ex:11: MyModule.my_fun/1\n" <>
          "  MyModule.my_fun(1, :abc)\n" <>
          "  &String.length/1/1"
      )
    end

    test "with a location or a stacktrace, stacktrace with a module of an app" do
      {:ok, vsn} = :application.get_key(:elixir, :vsn)

      assert_warning(
        [{Enum, :map, 2, [file: ~c"lib/enum.ex", line: 11]}],
        "my warning\n  (elixir #{vsn}) lib/enum.ex:11: Enum.map/2"
      )
    end

    test "with a location or a stacktrace, keyword list" do
      for {keyword, expected} <- [
            {[file: @file_path, line: 7, column: 3, module: MyModule, function: {:my_fun, 2}],
             "lib/my_module.ex:7: MyModule.my_fun/2"},
            {[file: @file_path, line: 7, module: MyModule],
             "lib/my_module.ex:7: MyModule (module)"},
            {[file: @file_path, line: 7, function: {:my_fun, 2}], "lib/my_module.ex:7: (file)"},
            {[file: @file_path], "lib/my_module.ex: (file)"}
          ] do
        assert_warning(keyword, "my warning\n└─ #{expected}")
      end
    end

    test "with a location or a stacktrace, keyword list without a file" do
      assert_warning([line: 7, module: MyModule], "my warning")
      assert_warning([file: nil, module: MyModule], "my warning")
    end

    test "with a location or a stacktrace, keyword list with a charlist file" do
      assert_warning([file: ~c"lib/żó.ex", line: 7], "my warning\n└─ lib/żó.ex:7: (file)")
    end

    test "with a location or a stacktrace, keyword list with a relative file that isn't in its shortest form" do
      for {path, expected} <- [
            {"./lib//a.ex", "lib/a.ex"},
            {"lib/../a.ex", "a.ex"},
            {"../../lib/a.ex", "../../lib/a.ex"},
            {"lib/../../a.ex", "../a.ex"},
            {"lib/..", "."},
            {"", "."}
          ] do
        assert_warning([file: path, line: 7], "my warning\n└─ #{expected}:7: (file)")
      end
    end

    # The working directory isn't changed here, since other tests run in the same VM. So the case where
    # it's "/" is only in the JavaScript test.
    test "with a location or a stacktrace, keyword list with an absolute file" do
      cwd = File.cwd!()

      for {path, expected} <- [
            {cwd <> "/lib/a.ex", "lib/a.ex"},
            {"#{cwd}/../#{Path.basename(cwd)}//lib/./a.ex", "lib/a.ex"},
            {cwd, "."},
            {cwd <> "_2/a.ex", cwd <> "_2/a.ex"},
            {"/other/../../a.ex", "/a.ex"}
          ] do
        assert_warning([file: path, line: 7], "my warning\n└─ #{expected}:7: (file)")
      end
    end

    test "with a location or a stacktrace, keyword list with a file whose invalid UTF-8 is gone in the shortest form" do
      assert_warning([file: "a\xFF/../ż", line: 7], "my warning\n└─ ż:7: (file)")

      # The JavaScript twin has a working directory with a character that isn't ASCII.
      assert_warning([file: File.cwd!() <> "/\xFF/../a", line: 7], "my warning\n└─ a:7: (file)")
    end

    test "with a location or a stacktrace, Macro.Env" do
      for {data, expected} <- [
            {[module: MyModule, function: {:my_fun, 2}], "MyModule.my_fun/2"},
            {[module: MyModule], "MyModule (module)"},
            {[], "(file)"}
          ] do
        assert_warning(env(data), "my warning\n└─ lib/my_module.ex:7: #{expected}")
      end
    end

    test "with a location or a stacktrace, multi-line message" do
      message = "line 1\nline 2"

      assert_warning(
        message,
        [@frame],
        "line 1\nline 2\n  lib/my_module.ex:11: MyModule.my_fun/1"
      )

      assert_warning(
        message,
        [file: @file_path, line: 7],
        "line 1\nline 2\n└─ lib/my_module.ex:7: (file)"
      )
    end

    test "with a location or a stacktrace, raises FunctionClauseError for another term" do
      for term <- [:abc, [:abc], [{MyModule, 1, []}], %{}] do
        assert_no_warn_clause("my warning", term, "IO.warn/2", ["my warning", term])
      end
    end

    test "with a location or a stacktrace, raises FunctionClauseError for a file that isn't chardata" do
      fun_name = "IO.chardata_to_string/1"

      assert_no_warn_clause("my warning", [file: :abc], fun_name, [:abc])
      assert_no_warn_clause("my warning", env(file: 1), fun_name, [1])
    end

    test "with a location or a stacktrace, raises MatchError for a function that isn't a pair" do
      assert_error MatchError, build_match_error_msg(:abc), fn ->
        IO.warn("my warning", file: @file_path, module: MyModule, function: wrap_term(:abc))
      end
    end

    test "with a location or a stacktrace, raises the raw badmatch reason for a function that isn't a pair" do
      opts = [file: @file_path, module: MyModule, function: wrap_term(:abc)]

      assert catch_error(IO.warn("my warning", opts)) == {:badmatch, :abc}
    end

    test "with a location or a stacktrace, raises for a keyword list entry that isn't a pair" do
      expected_msg = ~s'no case clause matching:\n\n    {:file, "lib/my_module.ex", :abc}\n'

      assert_error CaseClauseError, expected_msg, fn ->
        IO.warn("my warning", wrap_term([{:line, :abc}, {:file, @file_path, :abc}]))
      end
    end

    test "with a location or a stacktrace, raises the raw case_clause reason for a keyword list entry that isn't a pair" do
      entry = {:file, @file_path, :abc}

      assert catch_error(IO.warn("my warning", wrap_term([{:line, :abc}, entry]))) ==
               {:case_clause, entry}
    end

    test "with a location or a stacktrace, raises for a malformed stacktrace entry" do
      assert_no_warn_clause(
        "my warning",
        [@frame, :abc],
        "Exception.format_stacktrace_entry/1",
        [:abc]
      )

      assert_no_warn_clause(
        "my warning",
        [{MyModule, :my_fun, 1, :abc}],
        "Exception.format_location/1",
        [:abc]
      )
    end

    test "with a location or a stacktrace, raises for an improper stacktrace" do
      assert_error ErlangError, build_erlang_error_msg("{:bad_generator, :abc}"), fn ->
        IO.warn("my warning", wrap_term([@frame | :abc]))
      end
    end

    test "with a location or a stacktrace, raises ArgumentError for invalid UTF-8 in the message with a file" do
      assert_error ArgumentError, "argument error", fn ->
        IO.warn([<<255>>], file: @file_path)
      end
    end

    # The JavaScript twin is "gives a file with invalid UTF-8 to String.to_charlist/1", since the compiled
    # function is a stand-in there.
    test "with a location or a stacktrace, raises UnicodeConversionError for a file with invalid UTF-8" do
      for {path, encoded, expected_msg} <- [
            {<<255>>, ~c"", "invalid encoding starting at <<255>>"},
            {<<"a", 255>>, ~c"a", "invalid encoding starting at <<255>>"},
            {<<"a", 0xC5>>, ~c"a", "incomplete encoding starting at <<197>>"},
            # The path is made relative first.
            {<<"a//", 255, "//b/./c">>, ~c"a/",
             "invalid encoding starting at <<255, 47, 98, 47, 99>>"}
          ] do
        error =
          assert_raise UnicodeConversionError, expected_msg, fn ->
            IO.warn([], file: path)
          end

        assert error.encoded == encoded
      end
    end

    test "with a location or a stacktrace, raises for the message that has no text first" do
      assert_error Protocol.UndefinedError, ~r/^protocol String.Chars not implemented/, fn ->
        {:abc}
        |> wrap_term()
        |> IO.warn(file: wrap_term(:abc))
      end
    end

    test "with a location or a stacktrace, raises for the function before the file" do
      assert_error MatchError, build_match_error_msg(:abc), fn ->
        IO.warn("my warning",
          file: wrap_term(:abc),
          module: MyModule,
          function: wrap_term(:abc)
        )
      end
    end

    test "with a location or a stacktrace, raises for the file before an invalid message" do
      assert_no_warn_clause([<<255>>], [file: :abc], "IO.chardata_to_string/1", [:abc])
    end

    test "with a location or a stacktrace, raises for an invalid message before a malformed entry" do
      expected_msg = build_argument_error_msg(1, "not valid character data (an iodata term)")

      assert_error ArgumentError, expected_msg, fn ->
        IO.warn([<<255>>], wrap_term([@frame, :abc]))
      end

      stacktrace =
        try do
          IO.warn([<<255>>], wrap_term([@frame, :abc]))
        rescue
          _error -> __STACKTRACE__
        end

      assert [{:unicode, :characters_to_binary, [chardata], _location} | _rest] = stacktrace

      # The prefix has color codes when the tests run in a terminal.
      assert [_prefix, ~c" ", {:error, "", <<255>>}] = chardata
    end

    test "with a location or a stacktrace, raises for a function name that isn't an atom before an invalid message" do
      assert_no_warn_clause(
        [<<255>>],
        [file: @file_path, module: MyModule, function: {"my warning", 2}],
        "Exception.format_mfa/3",
        [MyModule, "my warning", 2]
      )
    end

    test "inside Code.with_diagnostics/2, collects a warning with a stacktrace" do
      stacktrace = [@frame, {MyModule, :other_fun, 1, []}]

      assert_collected(stacktrace, 0, nil, stacktrace)
      assert_collected([], 0, nil, [])
    end

    test "inside Code.with_diagnostics/2, keeps a malformed stacktrace as it is" do
      stacktrace = wrap_term([@frame, :abc | :abc])

      assert_collected(stacktrace, 0, nil, stacktrace)
    end

    test "inside Code.with_diagnostics/2, collects a warning with a keyword list" do
      assert_collected(
        [file: @file_path, line: 7, column: 3, module: MyModule, function: {:my_fun, 2}],
        {7, 3},
        @file_path,
        location_stacktrace({MyModule, :my_fun, 2}, 7)
      )

      assert_collected(
        [file: @file_path, line: 7],
        7,
        @file_path,
        location_stacktrace(@file_mfa, 7)
      )

      assert_collected(
        [file: @file_path, column: 3],
        nil,
        @file_path,
        location_stacktrace(@file_mfa, nil)
      )

      assert_collected([line: 7], 0, nil, [])
    end

    test "inside Code.with_diagnostics/2, keeps a charlist file as it is" do
      assert_collected(
        [file: ~c"lib/my_module.ex", line: 7],
        7,
        ~c"lib/my_module.ex",
        location_stacktrace(@file_mfa, 7)
      )
    end

    test "inside Code.with_diagnostics/2, collects a warning with a Macro.Env" do
      assert_collected(
        env(module: MyModule),
        7,
        @file_path,
        location_stacktrace({MyModule, :__MODULE__, 0}, 7)
      )
    end

    test "inside Code.with_diagnostics/2, keeps several warnings, newest first" do
      {diagnostics, _output} =
        collect_diagnostics(fn ->
          IO.warn("warning 1", [])
          IO.warn(["warning", " 2"], [])
        end)

      assert diagnostics == [
               build_diagnostic("warning 2", 0, nil, []),
               build_diagnostic("warning 1", 0, nil, [])
             ]
    end

    test "inside Code.with_diagnostics/2, prints the warning too when log is true" do
      {diagnostics, output} =
        collect_diagnostics(
          fn ->
            assert IO.warn("my warning", file: @file_path, line: 7, column: 3) == :ok
          end,
          log: true
        )

      stacktrace = location_stacktrace(@file_mfa, 7)

      assert diagnostics == [build_diagnostic("my warning", {7, 3}, @file_path, stacktrace)]
      assert output =~ "my warning\n└─ lib/my_module.ex:7: (file)\n\n"
    end

    test "inside Code.with_diagnostics/2, keeps the error of an invalid message" do
      {diagnostics, _output} = collect_diagnostics(fn -> IO.warn([<<255>>], []) end)

      assert diagnostics == [build_diagnostic({:error, "", <<255>>}, 0, nil, [])]
    end

    test "inside Code.with_diagnostics/2, raises for an invalid message and doesn't collect it when log is true" do
      expected_msg = build_argument_error_msg(1, "not valid character data (an iodata term)")

      {diagnostics, _output} =
        collect_diagnostics(
          fn ->
            assert_error ArgumentError, expected_msg, fn -> IO.warn([<<255>>], []) end
          end,
          log: true
        )

      assert diagnostics == []
    end

    test "inside Code.with_diagnostics/2, raises CaseClauseError when log is not a boolean" do
      assert_error CaseClauseError, "no case clause matching:\n\n    {[], nil}\n", fn ->
        Code.with_diagnostics([log: wrap_term(nil)], fn -> IO.warn("my warning", []) end)
      end
    end

    test "inside Code.with_diagnostics/2, raises the raw case_clause reason when log is not a boolean" do
      callable = fn -> IO.warn("my warning", []) end

      assert catch_error(Code.with_diagnostics([log: wrap_term(nil)], callable)) ==
               {:case_clause, {[], nil}}
    end

    test "inside Code.with_diagnostics/2, prints again afterwards" do
      {_diagnostics, output} = collect_diagnostics(fn -> IO.warn("my warning", []) end)
      refute output =~ "my warning"

      assert_warning([], "my warning")
    end
  end

  describe "warn_once/3" do
    # This client-only test has no counterpart here, but standard_devices_test.exs in
    # test/elixir/hologram/compiler/bytecode/ checks what such a process gets on the BEAM:
    # "goes to :io.put_chars/2 once another process has the name standard_error"
    #
    # These have none either:
    # "raises ArgumentError when the app deleted elixir_config" (it's the test VM's own table)
    # "prints once per key with client stacktraces off"
    # "raises when the message function waits"

    test "prints once per key" do
      key = warn_once_key()

      output = capture_io(:stderr, fn -> assert warn_once_from_inner(key, 2) == [:ok] end)
      entry = current_stacktrace_entry("warn_once_from_inner/2", @warn_once_line)
      assert output =~ "my warning\n  #{entry}\n"

      refute capture_io(:stderr, fn -> assert warn_once_from_inner(key, 2) == [:ok] end) =~
               "my warning"

      assert capture_io(:stderr, fn -> warn_once_from_inner(warn_once_key(), 2) end) =~
               "my warning"
    end

    test "prints the same key again for another calling function" do
      key = warn_once_key()

      assert capture_io(:stderr, fn -> warn_once_from_inner(key, 2) end) =~ "my warning"
      assert capture_io(:stderr, fn -> warn_once(key, 2) end) =~ "my warning"
      refute capture_io(:stderr, fn -> warn_once_from_inner(key, 2) end) =~ "my warning"
    end

    test "calls the message function only when it prints" do
      key = warn_once_key()

      capture_io(:stderr, fn ->
        warn_once(key, 2)
        warn_once(key, 2)
      end)

      assert_received :message_called
      refute_received :message_called
    end

    test "keeps the count in elixir_config" do
      key = warn_once_key()
      counter_key = {:warn, key, __MODULE__, :warn_once, 2}

      for count <- [0, 1, 1] do
        capture_io(:stderr, fn -> warn_once(key, 2) end)
        assert :ets.lookup(:elixir_config, counter_key) == [{counter_key, count}]
      end
    end

    test "collected by Code.with_diagnostics/2, once per key" do
      key = warn_once_key()

      {diagnostics, output} =
        collect_diagnostics(fn ->
          warn_once_from_inner(key, 2)
          warn_once_from_inner(key, 2)
        end)

      assert [%{stacktrace: [inner | _callers] = stacktrace} = diagnostic] = diagnostics
      assert diagnostic == build_diagnostic("my warning", 0, nil, stacktrace)

      assert {__MODULE__, :warn_once_from_inner, 2, location} = inner
      assert location[:line] == @warn_once_line

      refute output =~ "my warning"
    end

    # The first two entries have no app, file and line on the client, since hand-ported functions have
    # none there.
    test "drops the given number of stacktrace levels" do
      inner = "  " <> current_stacktrace_entry("warn_once_from_inner/2", @warn_once_line)
      outer = "  " <> current_stacktrace_entry("warn_once_from_outer/2", @warn_once_outer_line)

      assert [process_info, warn_once, ^inner, ^outer | _rest] = warn_once_entries(0)
      assert process_info =~ ~r"^  \(elixir \S+\) lib/process\.ex:\d+: Process\.info/2$"
      assert warn_once =~ ~r"^  \(elixir \S+\) lib/io\.ex:\d+: IO\.warn_once/3$"

      assert [^warn_once, ^inner, ^outer | _rest] = warn_once_entries(1)
      assert [^inner, ^outer | _rest] = warn_once_entries(2)
      assert [^outer | _rest] = warn_once_entries(3)
    end

    test "drops levels from the end for a negative number" do
      # The entries after the first 4 have the line of the call below, so they aren't compared.
      all_entries = warn_once_entries(0)
      entries = warn_once_entries(4 - length(all_entries))

      assert entries == Enum.take(all_entries, 4)
    end

    test "prints each time when no levels are left" do
      key = warn_once_key()

      for levels <- [100, -100, 100] do
        assert capture_io(:stderr, fn -> warn_once(key, levels) end) =~ "my warning\n\n"
      end
    end

    test "raises FunctionClauseError if the number of levels is not an integer" do
      {error, stacktrace} =
        try do
          warn_once(warn_once_key(), wrap_term(:abc))
        rescue
          error in FunctionClauseError -> {error, __STACKTRACE__}
        end

      assert %{module: Enum, function: :drop, arity: 2} = error

      assert [{Enum, :drop, [trace, :abc], _location} | _rest] = stacktrace

      assert [{Process, :info, 2, _info_location}, {IO, :warn_once, 3, _warn_location} | _callers] =
               trace

      refute_received :message_called
    end
  end
end
