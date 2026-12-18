defmodule Hologram.LiveReload.DiagnosticTest do
  # async: false - capturing stderr takes what every process of the VM prints, so a compile
  # warning from a test running beside these lands in the captured diagnostic.
  use Hologram.Test.BasicCase, async: false

  import ExUnit.CaptureIO
  import Hologram.LiveReload.Diagnostic

  alias Hologram.CompileError

  describe "exception_to_lines/2" do
    # The overlay spaces each banner line apart from the next, so a message
    # split over several of them would read as several messages.
    test "keeps a message running over several lines in one banner line" do
      assert exception_to_lines(%CompileError{message: "line one\nline two"}, []) == [
               [%{tone: :banner, text: "** (Hologram.CompileError) line one\nline two"}]
             ]
    end

    # Elixir names no app for a module that belongs to none, so the frame has
    # nothing to split it by and is shown as it was written.
    test "reads a frame naming no app in the chrome tone" do
      stacktrace = [
        {Hologram.Test.Fixtures.LiveReload.Diagnostic.Module2, :fun, 0,
         [file: ~c"test/x.exs", line: 3]}
      ]

      assert exception_to_lines(%CompileError{message: "boom"}, stacktrace) == [
               [%{tone: :banner, text: "** (Hologram.CompileError) boom"}],
               [
                 %{
                   tone: :chrome,
                   text:
                     "    test/x.exs:3: Hologram.Test.Fixtures.LiveReload.Diagnostic.Module2.fun/0"
                 }
               ]
             ]
    end

    test "reads each frame on a line of its own, in stack order" do
      stacktrace = [
        {Hologram.Test.Fixtures.LiveReload.Diagnostic.Module2, :inner, 0,
         [file: ~c"test/x.exs", line: 3]},
        {Hologram.Test.Fixtures.LiveReload.Diagnostic.Module2, :outer, 0,
         [file: ~c"test/x.exs", line: 7]}
      ]

      assert exception_to_lines(%CompileError{message: "boom"}, stacktrace) == [
               [%{tone: :banner, text: "** (Hologram.CompileError) boom"}],
               [
                 %{
                   tone: :chrome,
                   text:
                     "    test/x.exs:3: Hologram.Test.Fixtures.LiveReload.Diagnostic.Module2.inner/0"
                 }
               ],
               [
                 %{
                   tone: :chrome,
                   text:
                     "    test/x.exs:7: Hologram.Test.Fixtures.LiveReload.Diagnostic.Module2.outer/0"
                 }
               ]
             ]
    end

    test "reads the banner naming the exception and its message in the banner tone" do
      assert exception_to_lines(%CompileError{message: "boom"}, []) == [
               [%{tone: :banner, text: "** (Hologram.CompileError) boom"}]
             ]
    end

    test "sets a frame's source location apart from what was running" do
      stacktrace = [
        {Hologram.Compiler, :validate_module_prop_usages, 2,
         [file: ~c"lib/hologram/compiler.ex", line: 2991]}
      ]

      vsn = Application.spec(:hologram, :vsn)

      assert exception_to_lines(%CompileError{message: "boom"}, stacktrace) == [
               [%{tone: :banner, text: "** (Hologram.CompileError) boom"}],
               [
                 %{tone: :chrome, text: "    (hologram #{vsn}) "},
                 %{tone: :meta, text: "lib/hologram/compiler.ex:2991: "},
                 %{tone: :body, text: "Hologram.Compiler.validate_module_prop_usages/2"}
               ]
             ]
    end
  end

  describe "exception_to_lines/3" do
    setup do
      stacktrace = [
        {Hologram.Compiler, :validate_module_prop_usages, 2,
         [file: ~c"lib/hologram/compiler.ex", line: 2991]}
      ]

      frame_line = [
        %{tone: :chrome, text: "    (hologram #{Application.spec(:hologram, :vsn)}) "},
        %{tone: :meta, text: "lib/hologram/compiler.ex:2991: "},
        %{tone: :body, text: "Hologram.Compiler.validate_module_prop_usages/2"}
      ]

      [frame_line: frame_line, stacktrace: stacktrace]
    end

    test "reads a raised exception", %{frame_line: frame_line, stacktrace: stacktrace} do
      assert exception_to_lines(:error, %CompileError{message: "boom"}, stacktrace) == [
               [%{tone: :banner, text: "** (Hologram.CompileError) boom"}],
               frame_line
             ]
    end

    test "reads an Erlang error as the exception Elixir has for it", %{
      frame_line: frame_line,
      stacktrace: stacktrace
    } do
      assert exception_to_lines(:error, {:badmatch, 1}, stacktrace) == [
               [%{tone: :banner, text: Exception.format_banner(:error, %MatchError{term: 1})}],
               frame_line
             ]
    end

    test "reads a throw", %{frame_line: frame_line, stacktrace: stacktrace} do
      assert exception_to_lines(:throw, :my_value, stacktrace) == [
               [%{tone: :banner, text: "** (throw) :my_value"}],
               frame_line
             ]
    end

    test "reads an exit", %{frame_line: frame_line, stacktrace: stacktrace} do
      assert exception_to_lines(:exit, :my_reason, stacktrace) == [
               [%{tone: :banner, text: "** (exit) :my_reason"}],
               frame_line
             ]
    end

    test "removes the escape sequences a message is colored with" do
      exception = %CompileError{message: "\e[31merror:\e[0m boom"}

      assert exception_to_lines(:error, exception, []) == [
               [%{tone: :banner, text: "** (Hologram.CompileError) error: boom"}]
             ]
    end

    test "replaces the bytes of a message that aren't valid UTF-8" do
      assert exception_to_lines(:error, %CompileError{message: "a\xFFb"}, []) == [
               [%{tone: :banner, text: "** (Hologram.CompileError) a�b"}]
             ]
    end

    test "replaces the bytes of a stack frame that aren't valid UTF-8" do
      stacktrace = [{Hologram.Compiler, :build, 2, [file: "lib/a\xFFb.ex", line: 3]}]

      assert [_banner_line, [_app_segment, location_segment, _running_segment]] =
               exception_to_lines(:error, %CompileError{message: "boom"}, stacktrace)

      assert location_segment == %{tone: :meta, text: "lib/a�b.ex:3: "}
    end
  end

  describe "to_lines/1" do
    test "reads a compilation error banner in the banner tone" do
      assert to_lines("** (CompileError) lib/my_app.ex: cannot compile module MyApp") == [
               [
                 %{
                   tone: :banner,
                   text: "** (CompileError) lib/my_app.ex: cannot compile module MyApp"
                 }
               ]
             ]
    end

    test "reads an error header in the banner tone" do
      assert to_lines("    error: undefined function foo/0") == [
               [%{tone: :banner, text: "    error: undefined function foo/0"}]
             ]
    end

    test "reads a warning header in the banner tone" do
      assert to_lines("    warning: variable \"x\" is unused") == [
               [%{tone: :banner, text: "    warning: variable \"x\" is unused"}]
             ]
    end

    # Only what is worth finding carries weight, so a line this doesn't know is
    # shown as it was written rather than given weight it hasn't earned.
    test "reads a line in no known shape in the chrome tone" do
      assert to_lines("Compiling 1 file (.ex)") == [
               [%{tone: :chrome, text: "Compiling 1 file (.ex)"}]
             ]
    end

    test "reads a caret line in the chrome tone" do
      assert to_lines("    │     ^^^") == [[%{tone: :chrome, text: "    │     ^^^"}]]
    end

    test "reads a section rule in the chrome tone" do
      assert to_lines("== Compilation error in file lib/my_app.ex ==") == [
               [%{tone: :chrome, text: "== Compilation error in file lib/my_app.ex =="}]
             ]
    end

    # Split the way a stack frame is, so both reports tell where something is
    # apart from what was there in the same way.
    test "sets a location apart from what it points at" do
      assert to_lines("    └─ lib/my_app.ex:3:5: MyApp.bar/0") == [
               [
                 %{tone: :chrome, text: "    └─ "},
                 %{tone: :meta, text: "lib/my_app.ex:3:5: "},
                 %{tone: :body, text: "MyApp.bar/0"}
               ]
             ]
    end

    test "sets a location carrying no column apart from what it points at" do
      assert to_lines("    └─ lib/my_app.ex:3: MyApp.bar/0") == [
               [
                 %{tone: :chrome, text: "    └─ "},
                 %{tone: :meta, text: "lib/my_app.ex:3: "},
                 %{tone: :body, text: "MyApp.bar/0"}
               ]
             ]
    end

    test "reads a location naming nothing it points at as the location alone" do
      assert to_lines("    └─ nofile:8:8") == [
               [%{tone: :chrome, text: "    └─ "}, %{tone: :meta, text: "nofile:8:8"}]
             ]
    end

    # A diagnostic raised while compiling carries the stacktrace it was raised
    # through, which reads the way the client reads an uncaught error's frames.
    test "sets a stack frame's source location apart from what was running" do
      line = "    (hologram 0.10.1) lib/hologram/template.ex:40: Hologram.Template.build/1"

      assert to_lines(line) == [
               [
                 %{tone: :chrome, text: "    (hologram 0.10.1) "},
                 %{tone: :meta, text: "lib/hologram/template.ex:40: "},
                 %{tone: :body, text: "Hologram.Template.build/1"}
               ]
             ]
    end

    test "sets a stack frame expanding a macro apart the same way" do
      line = "    (hologram 0.10.1) expanding macro: Hologram.Template.sigil_HOLO/2"

      assert to_lines(line) == [
               [
                 %{tone: :chrome, text: "    (hologram 0.10.1) "},
                 %{tone: :meta, text: "expanding macro: "},
                 %{tone: :body, text: "Hologram.Template.sigil_HOLO/2"}
               ]
             ]
    end

    test "sets a source excerpt's gutter apart from its source" do
      assert to_lines("  3 │     foo()") == [
               [%{tone: :chrome, text: "  3 │ "}, %{tone: :body, text: "    foo()"}]
             ]
    end

    test "removes the escape sequences the compiler colors its output with" do
      assert to_lines("\e[31m    error: undefined function foo/0\e[0m") == [
               [%{tone: :banner, text: "    error: undefined function foo/0"}]
             ]
    end

    test "sets an Erlang report's location apart from its message" do
      assert to_lines("src/my_mod.erl:3:14: syntax error before: '.'") == [
               [
                 %{tone: :meta, text: "src/my_mod.erl:3:14: "},
                 %{tone: :body, text: "syntax error before: '.'"}
               ]
             ]
    end

    test "sets an Erlang report carrying no column apart from its message" do
      assert to_lines("include/my_mod.hrl:3: syntax error before: '.'") == [
               [
                 %{tone: :meta, text: "include/my_mod.hrl:3: "},
                 %{tone: :body, text: "syntax error before: '.'"}
               ]
             ]
    end

    # A yecc conflict names the grammar alone.
    test "sets an Erlang report naming only the file apart from its message" do
      assert to_lines("src/q.yrl: Warning: conflicts: 1 shift/reduce, 0 reduce/reduce") == [
               [
                 %{tone: :meta, text: "src/q.yrl: "},
                 %{tone: :body, text: "Warning: conflicts: 1 shift/reduce, 0 reduce/reduce"}
               ]
             ]
    end

    test "sets an Erlang report on a leex file apart from its message" do
      assert to_lines("src/lexer.xrl:2:1: bad rule") == [
               [%{tone: :meta, text: "src/lexer.xrl:2:1: "}, %{tone: :body, text: "bad rule"}]
             ]
    end

    # A BEAM file is no source anybody edits, so the line is shown as written.
    test "reads a report on a file the Erlang compilers don't take in the chrome tone" do
      line = "ebin/my_mod.beam: Module name 'x' does not match file name 'my_mod'"

      assert to_lines(line) == [[%{tone: :chrome, text: line}]]
    end

    test "sets an Erlang source excerpt's gutter apart from its source" do
      assert to_lines("%    3| run() -> foo(.") == [
               [%{tone: :chrome, text: "%    3| "}, %{tone: :body, text: "run() -> foo(."}]
             ]
    end

    test "reads an Erlang caret line in the chrome tone" do
      assert to_lines("%     |              ^") == [
               [%{tone: :chrome, text: "%     |              ^"}]
             ]
    end

    test "sets an Erlang report on a path opening with a drive letter apart from its message" do
      assert to_lines("C:\\app\\src\\my_mod.erl:3:14: syntax error before: '.'") == [
               [
                 %{tone: :meta, text: "C:\\app\\src\\my_mod.erl:3:14: "},
                 %{tone: :body, text: "syntax error before: '.'"}
               ]
             ]
    end

    test "reads the location below an Erlang diagnostic's banner in the meta tone" do
      assert to_lines("  src/my_mod.erl:3:14") == [
               [%{tone: :meta, text: "  src/my_mod.erl:3:14"}]
             ]
    end

    test "reads a location naming only the file below an Erlang banner in the meta tone" do
      assert to_lines("  src/q.yrl") == [[%{tone: :meta, text: "  src/q.yrl"}]]
    end

    test "reads output that isn't valid UTF-8 as Latin-1" do
      assert to_lines("%    4| run() -> \"\xE9\".") == [
               [%{tone: :chrome, text: "%    4| "}, %{tone: :body, text: "run() -> \"é\"."}]
             ]
    end

    test "reads only the lines that aren't valid UTF-8 as Latin-1" do
      output = "src/m.erl:3:10: function caf\xE9/0 undefined\nerror: function café/0 undefined"

      assert to_lines(output) == [
               [
                 %{tone: :meta, text: "src/m.erl:3:10: "},
                 %{tone: :body, text: "function café/0 undefined"}
               ],
               [%{tone: :banner, text: "error: function café/0 undefined"}]
             ]
    end

    test "returns one entry per line of output" do
      output = """
          error: undefined function foo/0
          │
        3 │     foo()
          │     ^^^
          │
          └─ lib/my_app.ex:3:5: MyApp.bar/0
      """

      assert [
               [%{tone: :banner}],
               [%{tone: :chrome}],
               [%{tone: :chrome}, %{tone: :body}],
               [%{tone: :chrome}],
               [%{tone: :chrome}],
               [%{tone: :chrome}, %{tone: :meta}, %{tone: :body}],
               [%{tone: :chrome, text: ""}]
             ] = to_lines(output)
    end
  end

  # The shapes to_lines/1 keys on are Elixir's, not Hologram's, so the cases
  # above only pin what the compiler is believed to print. These run a
  # diagnostic the compiler really produced through the same reading, so an
  # Elixir release that renders one differently fails here rather than going
  # unnoticed until somebody sees the overlay.
  describe "to_lines/1 on a diagnostic the compiler really produced" do
    setup do
      {_result, diagnostics} =
        Code.with_diagnostics(fn ->
          try do
            Code.compile_string(
              """
              defmodule Hologram.Test.Fixtures.LiveReload.Diagnostic.Module1 do
                def bar do
                  foo()
                end
              end
              """,
              "lib/my_app.ex"
            )
          rescue
            error -> error
          end
        end)

      output = capture_io(:stderr, fn -> Enum.each(diagnostics, &Code.print_diagnostic/1) end)

      [lines: to_lines(output)]
    end

    test "reads the header naming what went wrong in the banner tone", %{lines: lines} do
      assert [%{tone: :banner, text: text}] = hd(lines)

      trimmed = String.trim_leading(text)

      assert String.starts_with?(trimmed, "error:")
    end

    test "sets the location apart from what it points at", %{lines: lines} do
      location_line =
        Enum.find(lines, fn segments ->
          Enum.any?(segments, &String.contains?(&1.text, "└─"))
        end)

      assert [
               %{tone: :chrome, text: marker},
               %{tone: :meta, text: location},
               %{tone: :body, text: compiling}
             ] = location_line

      assert String.contains?(marker, "└─")
      assert String.starts_with?(location, "lib/my_app.ex:")
      assert compiling =~ ~r"\.\w+/\d+$"
    end

    test "gives no line weight it hasn't earned", %{lines: lines} do
      weighted =
        lines
        |> List.flatten()
        |> Enum.filter(&(&1.tone == :body))
        |> Enum.map(& &1.text)

      # Only what is worth finding carries weight. A shape this doesn't know
      # falls back to :chrome, so every run here was recognised on purpose - and
      # in this diagnostic that is what was being compiled, named as an MFA.
      assert weighted != []
      assert Enum.all?(weighted, &(&1 =~ ~r"\.\w+/\d+$"))
    end
  end

  # The same for the Erlang compiler, whose report shapes are Erlang's.
  describe "to_lines/1 on an Erlang report the compiler really produced" do
    @describetag :tmp_dir

    setup %{tmp_dir: dir} do
      path = Path.join(dir, "my_mod.erl")
      File.write!(path, "-module(my_mod).\n-export([run/0]).\nrun() -> foo(.\n")

      output =
        capture_io(fn ->
          assert :error =
                   path
                   |> to_charlist()
                   |> :compile.file([:report, outdir: to_charlist(dir)])
        end)

      [lines: to_lines(output), path: path]
    end

    test "sets the report's location apart from its message", %{lines: lines, path: path} do
      assert [%{tone: :meta, text: location}, %{tone: :body, text: message}] = hd(lines)

      assert location == "#{path}:3:14: "
      assert message == "syntax error before: '.'"
    end

    test "sets the source excerpt's gutter apart from its source", %{lines: lines} do
      assert [%{tone: :chrome, text: gutter}, %{tone: :body, text: "run() -> foo(."}] =
               Enum.at(lines, 1)

      assert gutter =~ ~r/^%\s*3\|/
    end

    test "reads the caret line in the chrome tone", %{lines: lines} do
      assert [%{tone: :chrome, text: caret_line}] = Enum.at(lines, 2)
      assert String.ends_with?(caret_line, "^")
    end
  end
end
