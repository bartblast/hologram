defmodule Hologram.LiveReload.Diagnostic do
  @moduledoc false

  # Every shape read below is Elixir's or Erlang's rather than Hologram's, so a
  # release rendering a diagnostic differently is read wrongly here. The tests
  # run a diagnostic each compiler really produced through this, so such a
  # change fails there rather than going unnoticed until somebody sees the
  # overlay.
  #
  # TODO: when live reload compiles without Phoenix, the compiler's diagnostics
  # arrive as structs and none of this reading is needed - see the TODO in
  # Hologram.LiveReload.reload_code/1.

  @typedoc """
  A run of text and the tone it reads in.
  """
  @type segment :: %{tone: atom, text: String.t()}

  # The escape sequences the compiler colors its diagnostics with when ANSI is
  # enabled, the message of a syntax error included. They carry no meaning outside a terminal, and would otherwise be
  # shown as the characters they are made of.
  @ansi_escapes_regex ~r/\e\[[0-9;]*[a-zA-Z]/

  # IMPORTANT!
  # A stack frame is read the same way on the client, in
  # assets/js/uncaught_error_overlay.mjs - an error report and a compiler
  # diagnostic both carry frames, and the two overlays are meant to render one
  # alike. The rules differ because what surrounds a frame does: here every
  # frame names an app, whereas there a message can hold a colon of its own.
  # Always change both together, or the overlays drift apart.
  #
  # A stack frame, which the compiler prints below a diagnostic raised while
  # compiling, as in
  # "  (hologram 0.10.1) lib/hologram/template.ex:40: Hologram.Template.build/1".
  # The app it came from opens it, which is what tells a frame from the rest of
  # the output - the file it names is optional, since a frame expanding a macro
  # says that instead.
  @frame_regex ~r/^(\s*\([^)]*\)\s+)(\S[^:]*(?::\d+)*:\s+)?(.*)$/u

  # A location and what it points at, as in
  # "  └─ lib/my_app.ex:3:5: MyApp.bar/0" - the marker leading it, where in the
  # source, and what was being compiled there, which a location raised outside
  # any function doesn't name.
  @location_regex ~r/^(\s*└─\s*)(\S+:\s+)?(.*)$/u

  # The gutter a source excerpt opens with, holding the line number, as in
  # "  3 │     foo()".
  @source_excerpt_regex ~r/^(\s*\d+\s*│\s?)(.*)$/u

  # The gutter an Erlang source excerpt opens with, as in "%    3| run() -> 1.".
  @erlang_source_excerpt_regex ~r/^(%\s*\d+\|\s?)(.*)$/u

  # A file the Erlang compilers report on, where in it, and what went wrong, as
  # in "src/my_mod.erl:3:14: syntax error before: '.'". The line and column are
  # optional, since a yecc conflict names the grammar alone, and a Windows
  # drive letter can open the path.
  @erlang_report_regex ~r/^((?:[A-Za-z]:)?[^:\s][^:]*\.(?:erl|hrl|yrl|xrl)(?::\d+){0,2}:\s+)(.*)$/u

  # The location alone, indented, which Mix prints below the banner of an
  # Erlang diagnostic, as in "  src/my_mod.erl:3:14".
  @erlang_location_regex ~r/^\s+(?:[A-Za-z]:)?[^:\s][^:]*\.(?:erl|hrl|yrl|xrl)(?::\d+){0,2}$/u

  @doc """
  Returns the raised exception, with the stacktrace it was raised through, as
  lines (see `exception_to_lines/3`).
  """
  @spec exception_to_lines(Exception.t(), Exception.stacktrace()) :: [[segment]]
  def exception_to_lines(exception, stacktrace) do
    exception_to_lines(:error, exception, stacktrace)
  end

  @doc """
  Returns what was raised, thrown or exited with, as the kind says, and the
  stacktrace it came through, as lines, each a list of segments.

  The banner naming the exception reads in `:banner`, on one line holding its
  whole message, so a message running over several lines is set apart from the
  frames once rather than broken up by the spacing that does it. Each stack
  frame follows on a line of its own, in stack order: the app it came from in
  `:chrome`, the file and line in `:meta` and what was running in `:body`. A
  frame naming no app reads whole in `:chrome`.

  Bytes that aren't valid UTF-8, which a message can hold, are replaced with
  `�`, so every segment can be sent as JSON.
  """
  @spec exception_to_lines(:error | :exit | :throw, term, Exception.stacktrace()) :: [[segment]]
  def exception_to_lines(kind, reason, stacktrace) do
    banner =
      kind
      |> Exception.format_banner(reason, stacktrace)
      |> strip_ansi_escapes()
      |> String.replace_invalid()

    frame_lines =
      stacktrace
      |> Exception.format_stacktrace()
      |> String.replace_invalid()
      |> String.split("\n", trim: true)
      |> Enum.map(&to_frame_segments/1)

    [[segment(:banner, banner)] | frame_lines]
  end

  @doc """
  Returns the compiler's output as lines, each a list of segments.

  IMPORTANT!
  Each tone names a class the overlay styles, in assets/js/error_overlay.mjs.
  A tone with no class there renders unstyled - always update both together.

  Every line reads in one of four tones:

    * `:banner` - what went wrong, as in `** (CompileError) ...`, `error: ...`
      and `warning: ...`
    * `:body` - the source the diagnostic points at, and the message of an
      Erlang report, as in `src/my_mod.erl:3:14: syntax error before: '.'`
    * `:chrome` - the scaffolding holding the rest apart: line-number gutters,
      carets and section rules
    * `:meta` - where it points, as in `└─ lib/my_app.ex:3:5: MyApp.bar/0`,
      and the file, line and column an Erlang report opens with

  Both Elixir's diagnostics and the reports of the Erlang compilers (for
  `.erl`, `.hrl`, `.yrl` and `.xrl` files) are read. A line matching none of
  the shapes reads in `:chrome`, so output in a shape this doesn't know is
  still shown as it was written.

  A line that isn't valid UTF-8 is read as Latin-1, the way the Erlang
  compilers' reports can come, while the rest of the output stays UTF-8.
  """
  @spec to_lines(String.t()) :: [[segment]]
  def to_lines(output) do
    output
    |> String.split("\n")
    |> Enum.map(fn line ->
      line
      |> to_utf8()
      |> strip_ansi_escapes()
      |> to_segments()
    end)
  end

  defp segment(tone, text), do: %{tone: tone, text: text}

  defp strip_ansi_escapes(text) do
    Regex.replace(@ansi_escapes_regex, text, "")
  end

  defp to_frame_segments(line) do
    case Regex.run(@frame_regex, line) do
      [_match, app, "", running] ->
        [segment(:chrome, app), segment(:body, running)]

      [_match, app, location, running] ->
        [segment(:chrome, app), segment(:meta, location), segment(:body, running)]

      _fallback ->
        [segment(:chrome, line)]
    end
  end

  # Split the way a stack frame is, so what was being compiled reads apart from
  # where it is - the same parts, told apart the same way.
  defp to_location_segments(line) do
    case Regex.run(@location_regex, line) do
      [_match, marker, "", location] ->
        [segment(:chrome, marker), segment(:meta, location)]

      [_match, marker, location, compiling] ->
        [segment(:chrome, marker), segment(:meta, location), segment(:body, compiling)]

      _fallback ->
        [segment(:meta, line)]
    end
  end

  defp to_segments(line) do
    trimmed = String.trim_leading(line)

    cond do
      String.starts_with?(trimmed, ["** (", "error:", "warning:"]) ->
        [segment(:banner, line)]

      String.starts_with?(trimmed, ["== ", "│"]) ->
        [segment(:chrome, line)]

      String.starts_with?(trimmed, "└─") ->
        to_location_segments(line)

      Regex.match?(@frame_regex, line) ->
        to_frame_segments(line)

      Regex.match?(@erlang_location_regex, line) ->
        [segment(:meta, line)]

      true ->
        to_source_excerpt_segments(line)
    end
  end

  # An excerpt is tried ahead of a report, so a source line naming an Erlang
  # file is still read as source.
  defp to_source_excerpt_segments(line) do
    excerpt_match =
      Regex.run(@source_excerpt_regex, line) || Regex.run(@erlang_source_excerpt_regex, line)

    cond do
      excerpt_match ->
        [_match, gutter, source] = excerpt_match
        [segment(:chrome, gutter), segment(:body, source)]

      report_match = Regex.run(@erlang_report_regex, line) ->
        [_match, location, message] = report_match
        [segment(:meta, location), segment(:body, message)]

      true ->
        [segment(:chrome, line)]
    end
  end

  # Read line by line: the Erlang compilers' report can come in Latin-1, which
  # no segment could then be sent as, while Mix's banner after it is UTF-8 and
  # would be garbled by a Latin-1 read.
  defp to_utf8(line) do
    if String.valid?(line) do
      line
    else
      :unicode.characters_to_binary(line, :latin1)
    end
  end
end
