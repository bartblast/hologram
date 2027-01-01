defmodule HologramFeatureTests.StacktraceTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.StacktraceFixture
  alias HologramFeatureTests.StacktracePage

  @fixture_file ~s(~c"app/stacktrace_fixture.ex")
  @page_file ~s(~c"app/pages/stacktrace_page.ex")

  # The lines the pinned frames point at, in app/pages/stacktrace_page.ex and
  # app/stacktrace_fixture.ex.
  @anonymous_call_line 68
  @anonymous_raise_line 63
  @fixture_raise_line 32
  @local_call_line 83
  @no_matching_clause_call_line 96
  @only_tuple_clause_line 123
  @remote_call_line 119

  # The raising frame reports the raise expression's line and carries the
  # error_info naming the exception formatter. Each caller frame below it
  # reports the line its call is made on - not the line its function starts at.
  feature "each frame points at the line its function has reached", %{session: session} do
    expected =
      "{:nested_calls_trace, [" <>
        "{#{inspect(StacktraceFixture)}, :raise_error, 1, " <>
        "[file: #{@fixture_file}, line: #{@fixture_raise_line}, error_info: %{module: Exception}]}, " <>
        "{#{inspect(StacktracePage)}, :local_fun, 1, " <>
        "[file: #{@page_file}, line: #{@remote_call_line}]}, " <>
        "{#{inspect(StacktracePage)}, :action, 3, " <>
        "[file: #{@page_file}, line: #{@local_call_line}]}]}"

    session
    |> visit(StacktracePage)
    |> click(button("Nested calls"))
    |> assert_text(css("#result"), expected)
  end

  # An anonymous function's frame is named after its enclosing definition, the
  # way the BEAM names it.
  feature "raise inside an anonymous function names its frame after the definition",
          %{session: session} do
    expected =
      "{:anonymous_function_trace, [" <>
        ~s({#{inspect(StacktracePage)}, :"-action/3-fun-0-", 1, ) <>
        "[file: #{@page_file}, line: #{@anonymous_raise_line}, error_info: %{module: Exception}]}, " <>
        "{#{inspect(StacktracePage)}, :action, 3, " <>
        "[file: #{@page_file}, line: #{@anonymous_call_line}]}]}"

    session
    |> visit(StacktracePage)
    |> click(button("Anonymous function"))
    |> assert_text(css("#result"), expected)
  end

  # A clause mismatch is raised on entering the function, before any line inside
  # it has been reached, so the frame reports the first clause - where the
  # function starts. The raising frame carries the arguments it was given in
  # place of an arity, and names no exception formatter.
  feature "a clause mismatch points at the function's first clause", %{session: session} do
    expected =
      "{:no_matching_clause_trace, [" <>
        "{#{inspect(StacktracePage)}, :only_tuple, [:not_a_tuple], " <>
        "[file: #{@page_file}, line: #{@only_tuple_clause_line}]}, " <>
        "{#{inspect(StacktracePage)}, :action, 3, " <>
        "[file: #{@page_file}, line: #{@no_matching_clause_call_line}]}]}"

    session
    |> visit(StacktracePage)
    |> click(button("No matching clause"))
    |> assert_text(css("#result"), expected)
  end

  # The functions the compiler generates for these constructs count the outer
  # variables they use in their arity. The page and the server run the same
  # code, so the error's message and the raising frame must be the same.
  describe "raising function's name matches the server" do
    feature "closure with an outer variable", %{session: session} do
      assert_same_raising_function(
        session,
        "Closure",
        :closure,
        "anonymous fn/2 in #{inspect(StacktraceFixture)}.closure/1"
      )
    end

    feature "comprehension body", %{session: session} do
      assert_same_raising_function(
        session,
        "Comprehension",
        :comprehension,
        "anonymous fn/2 in #{inspect(StacktraceFixture)}.comprehension/2"
      )
    end

    feature "then/2 body, with a call as the argument", %{session: session} do
      assert_same_raising_function(
        session,
        "Then with a call",
        :then_with_call,
        "anonymous fn/2 in #{inspect(StacktraceFixture)}.then_with_call/2"
      )
    end

    # The BEAM's compiler merges the function into the one around it.
    feature "then/2 body, with a variable as the argument", %{session: session} do
      assert_same_raising_function(
        session,
        "Then with a variable",
        :then_with_variable,
        "#{inspect(StacktraceFixture)}.then_with_variable/2"
      )
    end

    feature "with else clause", %{session: session} do
      assert_same_raising_function(
        session,
        "With else",
        :with_else,
        "anonymous fn/2 in #{inspect(StacktraceFixture)}.with_else/2"
      )
    end
  end

  # The frames of Enum's own functions stand between the function given to Enum and the one that calls
  # Enum. The page and the server run the same code, so the frames must be the same.
  describe "frames of a function given to Enum match the server" do
    feature "Enum.filter/2", %{session: session} do
      assert_same_enum_frames(session, "Enum.filter", :filter)
    end

    feature "Enum.map/2", %{session: session} do
      assert_same_enum_frames(session, "Enum.map", :map)
    end

    feature "Enum.reduce/3", %{session: session} do
      assert_same_enum_frames(session, "Enum.reduce", :reduce)
    end
  end

  # The VM's copy of a preloaded module can come without the file and line that its BEAM file has. The
  # page must show the entry the way the server gives it.
  feature "frame of a preloaded module's function matches the server", %{session: session} do
    frame = StacktraceFixture.preloaded_module_frame()

    # Makes sure the server's trace starts with the frame the test is about.
    assert {:erlang, :garbage_collect, 2, _location} = frame

    session
    |> visit(StacktracePage)
    |> click(button("Preloaded module"))
    |> assert_text(css("#result"), inspect(frame))
  end

  defp assert_same_enum_frames(session, button_text, scenario) do
    frames = StacktraceFixture.enum_frames(scenario)

    # Makes sure the server's trace holds the frames the test is about.
    assert Enum.any?(frames, &match?({Enum, _name, _arity}, &1))

    session
    |> visit(StacktracePage)
    |> click(button(button_text))
    |> assert_text(css("#result"), inspect(frames))
  end

  defp assert_same_raising_function(session, button_text, scenario, expected_mfa) do
    {message, _name, _arity} = result = StacktraceFixture.raising_function(scenario)

    # Makes sure the server's optimizer left the construct as the test needs it.
    assert message == "no function clause matching in #{expected_mfa}"

    session
    |> visit(StacktracePage)
    |> click(button(button_text))
    |> assert_text(css("#result"), inspect(result))
  end
end
