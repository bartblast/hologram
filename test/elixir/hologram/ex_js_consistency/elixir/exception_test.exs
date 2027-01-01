defmodule Hologram.ExJsConsistency.Elixir.ExceptionTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir test here has a related JavaScript test in
  test/javascript/elixir/exception_test.mjs.
  Always update both together.

  Exception.format_stacktrace/1 is manually ported rather than transpiled, so
  the client's rendering is a reproduction of Elixir's. These render the same
  frames the way Elixir does and pin what it produces - an Elixir release that
  renders a frame differently fails here, next to the JavaScript that has to
  match it.

  The modules named below have no application, so no application prefix leaks
  into the shapes being pinned. The prefix has tests of its own, which load an
  application that owns MyModule and unload it again.
  """
  # Not async: loads applications, which the whole VM sees.
  use Hologram.Test.BasicCase, async: false

  @moduletag :consistency

  @file_path ~c"lib/my_module.ex"

  # Compares the message without the attempted clauses, which the JavaScript twin
  # doesn't have.
  defp assert_no_clause(frame, fun_name, args) do
    error =
      try do
        format([wrap_term(frame)])
      rescue
        error in FunctionClauseError ->
          {blamed_error, _stacktrace} = Exception.blame(:error, error, __STACKTRACE__)
          blamed_error
      end

    assert Exception.message(%{error | clauses: nil}) ==
             build_function_clause_error_msg(fun_name, args)
  end

  defp format(frames), do: Exception.format_stacktrace(frames)

  # The application part of a rendered frame, whose module an application with the given version owns.
  defp format_application(vsn) do
    :ok = :application.load({:application, :my_app, modules: [MyModule], vsn: vsn})
    on_exit(fn -> :application.unload(:my_app) end)

    "    " <> rest = format([{MyModule, :my_fun, 1, [file: @file_path, line: 11]}])

    String.replace_suffix(rest, "lib/my_module.ex:11: MyModule.my_fun/1\n", "")
  end

  # The location part of a rendered frame.
  defp format_location(location) do
    "    " <> rest = format([{MyModule, :my_fun, 1, wrap_term(location)}])

    String.replace_suffix(rest, "MyModule.my_fun/1\n", "")
  end

  describe "format_stacktrace/1" do
    test "indents each frame and ends the line it is on" do
      frames = [
        {MyModule, :my_fun, 1, [file: @file_path, line: 11]},
        {MyModule, :my_other_fun, 2, [file: @file_path, line: 22]}
      ]

      assert format(frames) ==
               "    lib/my_module.ex:11: MyModule.my_fun/1\n" <>
                 "    lib/my_module.ex:22: MyModule.my_other_fun/2\n"
    end

    test "renders a stacktrace carrying no frames as a line of its own" do
      assert format([]) == "\n"
    end

    # The values differ from the JavaScript twin, since the module here belongs to
    # a real application. The shape being pinned is the same.
    #
    # The version is taken from the application rather than written out, since
    # the suite runs against more than one Elixir.
    test "names the application a module was compiled into" do
      {:ok, vsn} = :application.get_key(:elixir, :vsn)
      frames = [{Enum, :map, 2, [file: ~c"lib/enum.ex", line: 11]}]

      assert format(frames) ==
               "    (elixir #{vsn}) lib/enum.ex:11: Enum.map/2\n"
    end

    test "application version, empty" do
      assert format_application([]) == "(my_app ) "
    end

    test "application version, binary" do
      assert format_application("1.2.3") == "(my_app) "
    end

    test "application version, with a quote" do
      assert format_application(~c"1\"2") == "(my_app 1\"2) "
    end

    test "application version, nested chardata" do
      assert format_application(["1.", ~c"0"]) == "(my_app 1.0) "
    end

    test "application version, list that isn't text" do
      expected_msg = """
      cannot convert the given list to a string.

      To be converted to a string, a list must either be empty or only
      contain the following elements:

        * strings
        * integers representing Unicode code points
        * a list containing one of these three elements

      Please check the given list or call inspect/1 to get the list representation, got:

      [1, :a]
      """

      assert_error ArgumentError, expected_msg, fn ->
        format_application([1, :a])
      end
    end

    test "names an Erlang module as the atom it is" do
      frames = [{:my_module, :my_fun, 2, [file: ~c"my_module.erl", line: 11]}]

      assert format(frames) == "    my_module.erl:11: :my_module.my_fun/2\n"
    end

    test "places a frame carrying a file but no line by its file alone" do
      frames = [{MyModule, :my_fun, 1, [file: @file_path]}]

      assert format(frames) == "    lib/my_module.ex: MyModule.my_fun/1\n"
    end

    test "places a frame by its file alone when the line it names is zero" do
      frames = [{MyModule, :my_fun, 1, [file: @file_path, line: 0]}]

      assert format(frames) == "    lib/my_module.ex: MyModule.my_fun/1\n"
    end

    test "names the column a frame reached when it carries one" do
      frames = [{MyModule, :my_fun, 1, [file: @file_path, line: 11, column: 5]}]

      assert format(frames) == "    lib/my_module.ex:11:5: MyModule.my_fun/1\n"
    end

    test "places a frame carrying no location by what was running alone" do
      frames = [{MyModule, :my_fun, 1, []}]

      assert format(frames) == "    MyModule.my_fun/1\n"
    end

    # The BEAM writes a frame's file as a charlist and its line as an integer,
    # but a frame an app builds can hold other terms.
    test "location values the BEAM doesn't write, binary file" do
      assert format_location(file: "lib/my_module.ex", line: 11) == "lib/my_module.ex:11: "
    end

    test "location values the BEAM doesn't write, nil file" do
      assert format_location(file: nil, line: 11) == ""
    end

    test "location values the BEAM doesn't write, nil line" do
      assert format_location(file: @file_path, line: nil) == "lib/my_module.ex: "
    end

    test "location values the BEAM doesn't write, nil column" do
      assert format_location(file: @file_path, line: 11, column: nil) == "lib/my_module.ex:11: "
    end

    test "location values the BEAM doesn't write, atom file and binary line" do
      assert format_location(file: :abc, line: "7") == "abc:7: "
    end

    test "location values the BEAM doesn't write, float zero line" do
      assert format_location(file: @file_path, line: 0.0) == "lib/my_module.ex: "
    end

    test "location values the BEAM doesn't write, file with invalid UTF-8" do
      assert format_location(file: <<97, 255>>, line: 11) == <<97, 255, ":11: ">>
    end

    test "location values the BEAM doesn't write, entry that isn't a tuple" do
      assert format_location([:abc, {:file, @file_path}]) == "lib/my_module.ex: "
    end

    test "malformed frames, no tuple" do
      assert_no_clause(:abc, "Exception.format_stacktrace_entry/1", [:abc])
    end

    test "malformed frames, tuple of another size" do
      frame = {MyModule, :my_fun}

      assert_no_clause(frame, "Exception.format_stacktrace_entry/1", [frame])
    end

    test "malformed frames, location that's no list" do
      assert_no_clause({MyModule, :my_fun, 1, :abc}, "Exception.format_location/1", [:abc])
    end

    test "malformed frames, function name that's no atom" do
      assert_no_clause(
        {MyModule, "my_fun", 1, []},
        "Exception.format_mfa/3",
        [MyModule, "my_fun", 1]
      )
    end

    test "malformed frames, PID as the module" do
      assert_no_clause({self(), :my_fun, 1, []}, "Exception.format_mfa/3", [self(), :my_fun, 1])
    end

    test "malformed frames, arity that's no integer or list" do
      assert_no_clause({MyModule, :my_fun, :abc, []}, "Exception.format_arity/1", [:abc])
    end

    test "malformed frames, three elements with no function" do
      assert_no_clause({MyModule, 1, []}, "Exception.format_fa/2", [MyModule, 1])
    end

    # The args hold a function of Elixir's own, so only the name is compared.
    test "malformed frames, improper list of args" do
      expected_msg = ~s'no function clause matching in Enum."-map/2-lists^map/1-1-"/2'

      assert_error FunctionClauseError, ~r/^#{Regex.escape(expected_msg)}/, fn ->
        format([{MyModule, :my_fun, wrap_term([1 | 2]), []}])
      end
    end

    test "malformed frames, location entry that's no pair" do
      assert_error CaseClauseError, "no case clause matching:\n\n    {:file}\n", fn ->
        format_location([{:file}])
      end
    end

    test "malformed frames, surrogate in the file" do
      assert_error UnicodeConversionError, "invalid code point 55296", fn ->
        format_location(file: [0xD800])
      end
    end

    test "malformed frames, module that's no atom" do
      assert_no_clause(
        {"my_fun", :my_fun, 1, []},
        ":application.get_application/1",
        ["my_fun"]
      )
    end

    test "malformed frames, module that's no atom and location that's no list" do
      assert_no_clause(
        {"my_fun", :my_fun, 1, :abc},
        ":application.get_application/1",
        ["my_fun"]
      )
    end

    test "malformed frames, module that's no atom and file with no text form" do
      assert_no_clause(
        {"my_fun", :my_fun, 1, [file: {1}]},
        ":application.get_application/1",
        ["my_fun"]
      )
    end

    test "names the arguments a frame kept in place of its arity" do
      frames = [{MyModule, :my_fun, [:abc, 1], [file: @file_path, line: 11]}]

      assert format(frames) == "    lib/my_module.ex:11: MyModule.my_fun(:abc, 1)\n"
    end

    test "names an anonymous function after the one it was defined in" do
      frames = [{MyModule, :"-my_fun/2-fun-0-", 1, [file: @file_path, line: 11]}]

      assert format(frames) ==
               "    lib/my_module.ex:11: anonymous fn/1 in MyModule.my_fun/2\n"
    end

    # Elixir generates names for more than anonymous functions, and only the
    # ones it generated for those name the function they came from.
    test "keeps a generated name that names no function it came from" do
      frames = [
        {MyModule, :"-map/2-lists^map/1-1-", 2, [file: @file_path, line: 11]}
      ]

      assert format(frames) ==
               ~S(    lib/my_module.ex:11: MyModule."-map/2-lists^map/1-1-"/2) <> "\n"
    end

    test "writes a function name that could not be written as it stands quoted" do
      frames = [{MyModule, :"my fun", 1, [file: @file_path, line: 11]}]

      assert format(frames) ==
               ~S(    lib/my_module.ex:11: MyModule."my fun"/1) <> "\n"
    end

    test "writes an operator as it stands" do
      frames = [{:my_module, :+, 2, [file: ~c"my_module.erl", line: 11]}]

      assert format(frames) == "    my_module.erl:11: :my_module.+/2\n"
    end

    # The entries the compiler generates for a module body and a file body name
    # what they are rather than a function.
    test "names a frame generated for a module body" do
      frames = [{MyModule, :__MODULE__, 1, [file: @file_path, line: 11]}]

      assert format(frames) == "    lib/my_module.ex:11: (module)\n"
    end

    test "names a frame generated for a file body" do
      frames = [{MyModule, :__FILE__, 1, [file: @file_path, line: 11]}]

      assert format(frames) == "    lib/my_module.ex:11: (file)\n"
    end

    test "names the module a frame taken from a macro environment came from" do
      frames = [{MyModule, :__MODULE__, 0, [file: @file_path, line: 11]}]

      assert format(frames) == "    lib/my_module.ex:11: MyModule (module)\n"
    end

    # A frame can name an anonymous function rather than a module and a name.
    test "names a frame carrying a function in place of a module and a name" do
      fun = fn -> nil end
      frames = [{fun, 0, [file: @file_path, line: 11]}]

      assert format(frames) == "    lib/my_module.ex:11: #{inspect(fun)}/0\n"
    end
  end
end
