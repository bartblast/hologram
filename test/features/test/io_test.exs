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

      assert_client_error session, ArgumentError, expected_msg, fn ->
        session
        |> visit(IOPage)
        |> click(button("Format badly"))
      end
    end

    feature "raises for an argument of a wrong type", %{session: session} do
      expected_msg = """
      errors were found at the given arguments:

        * 2nd argument: element 1 must be of type string
      """

      assert_client_error session, ArgumentError, expected_msg, fn ->
        session
        |> visit(IOPage)
        |> click(button("Format wrong type"))
      end
    end

    feature "raises for an invalid control character", %{session: session} do
      expected_msg = """
      errors were found at the given arguments:

        * 1st argument: format string invalid (invalid control ~y)
      """

      assert_client_error session, ArgumentError, expected_msg, fn ->
        session
        |> visit(IOPage)
        |> click(button("Format invalid control"))
      end
    end
  end

  describe ":io.fwrite/3" do
    feature "raises for text that can't be formatted", %{session: session} do
      expected_msg = """
      errors were found at the given arguments:

        * 2nd argument: failed to format string
      """

      assert_client_error session, ArgumentError, expected_msg, fn ->
        session
        |> visit(IOPage)
        |> click(button("Format to stderr badly"))
      end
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

    feature "raises for a device that doesn't exist", %{session: session} do
      assert_client_error session, ArgumentError, unknown_device_msg(), fn ->
        session
        |> visit(IOPage)
        |> click(button("Inspect to unknown device"))
      end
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
      assert_client_error session, ArgumentError, unknown_device_msg(), fn ->
        session
        |> visit(IOPage)
        |> click(button("Puts to unknown device"))
      end
    end

    feature "raises for a dead process", %{session: session} do
      expected_msg = """
      Erlang error: :terminated:

        * 1st argument: the device has terminated
      """

      assert_client_error session, ErlangError, expected_msg, fn ->
        session
        |> visit(IOPage)
        |> click(button("Puts to dead process"))
      end
    end
  end

  describe "IO.warn/1" do
    feature "prints iodata and the current stacktrace to the console", %{session: session} do
      line = line_of(~s'IO.warn(["a", ?b, ["c"]])')

      session
      |> visit(IOPage)
      |> record_console("warn")
      |> click(button("Warn"))
      |> await_printed([
        [
          "abc\n  (hologram_feature_tests 0.1.0) #{@page_path}:#{line}: HologramFeatureTests.IOPage.action/3"
        ]
      ])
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

  # The runtime logs its own timings to the console too, so those lines are left out.
  defp record_console(session, method) do
    execute_script(session, """
    globalThis.__printed = [];
    console.#{method} = (...args) => {
      if (!String(args[0]).startsWith("Hologram: ")) globalThis.__printed.push(args);
    };
    """)
  end

  defp unknown_device_msg do
    """
    errors were found at the given arguments:

      * 1st argument: the device does not exist
    """
  end
end
