defmodule HologramFeatureTests.IOTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.IOPage

  @faint_css "color: color-mix(in srgb, currentcolor 60%, transparent)"

  @page_path "app/pages/io_page.ex"

  describe ":erlang.display/1" do
    feature "prints the term to the console", %{session: session} do
      session
      |> visit(IOPage)
      |> record_console("log")
      |> click(button("Display"))
      |> assert_text(css("#result"), "true")
      |> await_printed([["1.5"]])
    end
  end

  describe ":ets.i/1" do
    feature "prints the whole table and the prompt to the console", %{session: session} do
      session
      |> visit(IOPage)
      |> record_console("log")
      |> click(button("List table"))
      |> assert_text(css("#result"), ":ok")
      |> await_printed([
        ["<1   > {1,a}"],
        [~s'<2   > {2,<<"abcdef">>}'],
        ["<3   > {3,c}"],
        ["<4   > {4,d}"],
        ["EOT  (q)uit (p)Digits (k)ill /Regexp -->"]
      ])
    end
  end

  describe ":ets.i/2" do
    feature "stops after the first page", %{session: session} do
      session
      |> visit(IOPage)
      |> record_console("log")
      |> click(button("List page"))
      |> assert_text(css("#result"), ":ok")
      |> await_printed([
        ["<1   > {1,a}"],
        [~s'<2   > {2,<<"abcdef">>}'],
        ["(c)ontinue (q)uit (p)Digits (k)ill /Regexp -->"]
      ])
    end
  end

  describe ":ets.i/3" do
    feature "cuts a row to the width", %{session: session} do
      session
      |> visit(IOPage)
      |> record_console("log")
      |> click(button("List narrow page"))
      |> assert_text(css("#result"), ":ok")
      |> await_printed([
        ["<1   > {1,a}"],
        [~s'<2   > {2,<<"a  ...'],
        ["(c)ontinue (q)uit (p)Digits (k)ill /Regexp -->"]
      ])
    end
  end

  describe ":io.format/2" do
    feature "prints the formatted text to the console", %{session: session} do
      session
      |> visit(IOPage)
      |> record_console("log")
      |> click(button("Format text"))
      |> assert_text(css("#result"), ":ok")
      |> await_printed([["{a,1.5} and żó"]])
    end

    feature "raises for arguments that don't match the format", %{session: session} do
      expected_msg = """
      errors were found at the given arguments:

        * 1st argument: wrong number of arguments
      """

      assert_client_error(session, ArgumentError, expected_msg, fn ->
        session
        |> visit(IOPage)
        |> click(button("Format badly"))
      end)
    end

    feature "raises for an argument of a wrong type", %{session: session} do
      expected_msg = """
      errors were found at the given arguments:

        * 2nd argument: element 1 must be of type string
      """

      assert_client_error(session, ArgumentError, expected_msg, fn ->
        session
        |> visit(IOPage)
        |> click(button("Format wrong type"))
      end)
    end

    feature "raises for an invalid control character", %{session: session} do
      expected_msg = """
      errors were found at the given arguments:

        * 1st argument: format string invalid (invalid control ~y)
      """

      assert_client_error(session, ArgumentError, expected_msg, fn ->
        session
        |> visit(IOPage)
        |> click(button("Format invalid control"))
      end)
    end
  end

  describe ":io.fwrite/3" do
    feature "raises for text that can't be formatted", %{session: session} do
      expected_msg = """
      errors were found at the given arguments:

        * 2nd argument: failed to format string
      """

      assert_client_error(session, ArgumentError, expected_msg, fn ->
        session
        |> visit(IOPage)
        |> click(button("Format to stderr badly"))
      end)
    end
  end

  describe "Code.with_diagnostics/2" do
    feature "collects the warning instead of printing it", %{session: session} do
      session
      |> visit(IOPage)
      |> record_console("warn")
      |> click(button("Collect warning"))
      |> assert_text(css("#result"), ~s({:ok, :warning, "abc", "lib/example.ex", 7}))
      |> await_printed([])
    end
  end

  describe "dbg" do
    feature "prints each step of a pipe to the console", %{session: session} do
      dbg_line = line_of("|> dbg()")

      session
      |> visit(IOPage)
      |> record_console("log")
      |> click(button("Dbg"))
      |> assert_text(css("#result"), "12")
      |> await_printed([
        [
          "%c[#{@page_path}:#{dbg_line}: HologramFeatureTests.IOPage.action/3]",
          "color: #1191b0; font-style: italic"
        ],
        ["[1, 2, 3]%c #=>%c [1, 2, 3]", @faint_css, ""],
        [
          "%c|> %cEnum.map(&(&1 * 2))%c #=>%c [2, 4, 6]",
          @faint_css,
          "",
          @faint_css,
          ""
        ],
        # dbg prints an empty line after a pipe.
        ["%c|> %cEnum.sum()%c #=>%c 12\n", @faint_css, "", @faint_css, ""]
      ])
    end

    feature "breaks a term wider than 80 columns", %{session: session} do
      dbg_line = line_of("dbg(Enum.to_list(1..30))")
      expected_term = inspect(Enum.to_list(1..30), pretty: true, width: 80)

      assert expected_term =~ "\n"

      session
      |> visit(IOPage)
      |> record_console("log")
      |> click(button("Debug wide term"))
      |> await_printed([
        [
          "%c[#{@page_path}:#{dbg_line}: HologramFeatureTests.IOPage.action/3]",
          "color: #1191b0; font-style: italic"
        ],
        # dbg prints an empty line after the term.
        ["Enum.to_list(1..30)%c #=>%c #{expected_term}\n", @faint_css, ""]
      ])
    end
  end

  describe "IO.gets/1" do
    feature "prints the prompt and gives :eof", %{session: session} do
      session
      |> visit(IOPage)
      |> record_console("log")
      |> click(button("Gets"))
      |> assert_text(css("#result"), ":eof")
      |> await_printed([["Name? "]])
    end
  end

  describe "IO.inspect" do
    feature "prints the term to the console", %{session: session} do
      session
      |> visit(IOPage)
      |> record_console("log")
      |> click(button("Inspect term"))
      |> await_printed([[~s({:a, 1.5, "b"})]])
    end

    feature "prints the label before the term", %{session: session} do
      session
      |> visit(IOPage)
      |> record_console("log")
      |> click(button("Inspect with label"))
      |> await_printed([[~s(my label: {:a, 1.5, "b"})]])
    end

    feature "warns about the deprecated char_lists option", %{session: session} do
      line = line_of(~s'IO.inspect(~c"abc", wrap_term(char_lists: :as_lists))')

      expected_warning =
        String.trim_trailing("""
        the :char_lists inspect option is deprecated, use :charlists instead
          (elixir #{System.version()}) IO.inspect/2
          (hologram_feature_tests 0.1.0) #{@page_path}:#{line}: HologramFeatureTests.IOPage.action/3
        """)

      session
      |> visit(IOPage)
      |> record_console("log")
      |> record_console("warn")
      |> click(button("Inspect with deprecated option"))
      |> await_printed([
        [expected_warning],
        ["[97, 98, 99]"]
      ])
    end

    feature "breaks a term wider than 80 columns", %{session: session} do
      expected_term = inspect(Enum.to_list(1..30), pretty: true, width: 80)

      assert expected_term =~ "\n"

      session
      |> visit(IOPage)
      |> record_console("log")
      |> click(button("Inspect wide term"))
      |> await_printed([[expected_term]])
    end

    feature "raises for a device that doesn't exist", %{session: session} do
      assert_client_error(session, ArgumentError, unknown_device_msg(), fn ->
        session
        |> visit(IOPage)
        |> click(button("Inspect to unknown device"))
      end)
    end

    feature "prints to the app's own process as the group leader", %{session: session} do
      session
      |> visit(IOPage)
      |> click(button("Inspect to group leader"))
      |> assert_text(
        css("#result"),
        inspect({{:a, 1.5, "b"}, [~s(my label: {:a, 1.5, "b"}\n)]})
      )
    end

    feature "prints to the app's own process given by its PID", %{session: session} do
      session
      |> visit(IOPage)
      |> click(button("Inspect to process"))
      |> assert_text(css("#result"), inspect({{:a, 1.5, "b"}, [~s({:a, 1.5, "b"}\n)]}))
    end

    feature "raises when the app's own process ends before it replies", %{session: session} do
      session
      |> visit(IOPage)
      |> click(button("Inspect to ending process"))
      |> assert_text(css("#result"), "{:rescued, :terminated}")
    end
  end

  describe "IO.puts" do
    feature "prints the line to the console", %{session: session} do
      session
      |> visit(IOPage)
      |> record_console("log")
      |> click(button("Puts line"))
      |> assert_text(css("#result"), ":ok")
      |> await_printed([["abc"]])
    end

    feature "prints to the console's errors for :stderr", %{session: session} do
      session
      |> visit(IOPage)
      |> record_console("error")
      |> click(button("Puts to stderr"))
      |> await_printed([["abc"]])
    end

    feature "raises for a device that doesn't exist", %{session: session} do
      assert_client_error(session, ArgumentError, unknown_device_msg(), fn ->
        session
        |> visit(IOPage)
        |> click(button("Puts to unknown device"))
      end)
    end

    feature "raises for a dead process", %{session: session} do
      expected_msg = """
      Erlang error: :terminated:

        * 1st argument: the device has terminated
      """

      assert_client_error(session, ErlangError, expected_msg, fn ->
        session
        |> visit(IOPage)
        |> click(button("Puts to dead process"))
      end)
    end
  end

  describe "IO.warn/1" do
    feature "prints iodata and the current stacktrace to the console", %{session: session} do
      line = line_of(~s'IO.warn(["a", ?b, ["c"]])')

      session
      |> visit(IOPage)
      |> record_console("warn")
      |> click(button("Warn plainly"))
      |> await_printed([
        [
          "abc\n  (hologram_feature_tests 0.1.0) #{@page_path}:#{line}: HologramFeatureTests.IOPage.action/3"
        ]
      ])
    end
  end

  describe "IO.warn/2" do
    feature "prints the given stacktrace", %{session: session} do
      expected_text =
        String.trim_trailing("""
        abc
          (hologram_feature_tests 0.1.0) lib/my_file.ex:12: HologramFeatureTests.IOPage.my_fun/2
          lib/example.ex:7: MyApp.Example.main/1
        """)

      session
      |> visit(IOPage)
      |> record_console("warn")
      |> click(button("Warn with stacktrace"))
      |> await_printed([[expected_text]])
    end

    feature "prints the location in the given keyword list", %{session: session} do
      session
      |> visit(IOPage)
      |> record_console("warn")
      |> click(button("Warn with keyword list"))
      |> await_printed([["abc\n└─ lib/example.ex:7: MyApp.Example.main/1"]])
    end

    feature "prints the location in the given env", %{session: session} do
      line = line_of(~s'IO.warn("abc", __ENV__)')

      # The file in __ENV__ is an absolute path, which isn't in the page's working directory.
      path = Path.absname(@page_path)

      session
      |> visit(IOPage)
      |> record_console("warn")
      |> click(button("Warn with env"))
      |> await_printed([
        [
          "abc\n└─ (hologram_feature_tests 0.1.0) #{path}:#{line}: HologramFeatureTests.IOPage.action/3"
        ]
      ])
    end

    feature "prints to the app's own process", %{session: session} do
      session
      |> visit(IOPage)
      |> click(button("Warn to process"))
      |> assert_text(
        css("#result"),
        inspect({:ok, ["warning: abc\n└─ lib/example.ex:7: (file)\n\n"]})
      )
    end

    feature "prints a struct whose String.Chars implementation waits", %{session: session} do
      session
      |> visit(IOPage)
      |> click(button("Warn with waiting struct"))
      |> assert_text(css("#result"), inspect({:ok, ["warning: waited(abc)\n\n"]}))
    end
  end

  describe "IO.warn_once/3" do
    feature "prints the warning only the first time", %{session: session} do
      line = line_of(~s'IO.warn_once(:my_key, fn -> "abc" end, 2)')

      session
      |> visit(IOPage)
      |> record_console("warn")
      |> click(button("Warn once"))
      |> assert_text(css("#result"), "1")
      |> click(button("Warn once"))
      |> assert_text(css("#result"), "2")
      |> await_printed([
        [
          "abc\n  (hologram_feature_tests 0.1.0) #{@page_path}:#{line}: HologramFeatureTests.IOPage.action/3"
        ]
      ])
    end

    feature "prints to the app's own process the text of a function that waits", %{
      session: session
    } do
      line = line_of("result = IO.warn_once(:my_key, &await_message/0, 2)")

      expected_text =
        "warning: abc\n  (hologram_feature_tests 0.1.0) #{@page_path}:#{line}: HologramFeatureTests.IOPage.action/3\n\n"

      session
      |> visit(IOPage)
      |> click(button("Warn with waiting function"))
      |> assert_text(css("#result"), inspect({:ok, [expected_text]}))
    end
  end

  describe "IO.write/1" do
    feature "joins the parts of a line", %{session: session} do
      session
      |> visit(IOPage)
      |> record_console("log")
      |> click(button("Write"))
      |> await_printed([["abc"]])
    end
  end

  describe "Range.new/2" do
    feature "prints its deprecation once, with the line that calls it", %{session: session} do
      line = line_of("Range.new(3, 1)")

      expected_msg =
        "Range.new/2 and first..last default to a step of -1 when last < first. " <>
          "Use Range.new(first, last, -1) or first..last//-1, or pass 1 if that was your intention"

      session
      |> visit(IOPage)
      |> record_console("warn")
      |> click(button("Build decreasing range"))
      |> assert_text(css("#result"), "1")
      |> click(button("Build decreasing range"))
      |> assert_text(css("#result"), "2")
      |> await_printed([
        [
          "#{expected_msg}\n  (hologram_feature_tests 0.1.0) #{@page_path}:#{line}: HologramFeatureTests.IOPage.action/3"
        ]
      ])
    end
  end

  # Each call is the list of its arguments.
  defp await_printed(session, calls) do
    await_script_result(session, "return globalThis.__printed;", calls)
  end

  # The number of the line of the page's file that has only the given code.
  defp line_of(code) do
    index =
      @page_path
      |> File.read!()
      |> String.split("\n")
      |> Enum.find_index(&(String.trim(&1) == code))

    index + 1
  end

  defp unknown_device_msg do
    """
    errors were found at the given arguments:

      * 1st argument: the device does not exist
    """
  end
end
