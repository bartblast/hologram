defmodule Hologram.ExJsConsistency.Elixir.StringTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/string_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  # Returns the modules and names of the error's frames, up to this function's.
  defp contains_error_frames(patterns) do
    String.contains?("abc", wrap_term(patterns))
  rescue
    _error ->
      frames =
        Enum.map(__STACKTRACE__, fn {module, function, _args, _location} -> {module, function} end)

      index = Enum.find_index(frames, &(&1 == {__MODULE__, :contains_error_frames}))
      Enum.take(frames, index + 1)
  end

  describe "contains?/2, with a single pattern" do
    test "returns true when pattern is found" do
      assert String.contains?("hello world", "world")
    end

    test "returns false when pattern is not found" do
      refute String.contains?("hello world", "xyz")
    end

    test "returns true when subject is non-empty and pattern is empty" do
      assert String.contains?("hello", "")
    end

    test "returns true when subject is empty and pattern is empty" do
      assert String.contains?("", "")
    end

    test "returns false when subject is empty and pattern is non-empty" do
      refute String.contains?("", "test")
    end

    test "works with Unicode text" do
      assert String.contains?("全息图测试", "息图")
    end

    test "is case sensitive" do
      refute String.contains?("Hello World", "hello")
    end

    test "invalid bytes subject, never read as text" do
      refute String.contains?(<<255, 254>>, "a")
    end

    test "invalid bytes subject, already read as text" do
      refute String.contains?(<<255, 254>>, "a")
    end

    test "text pattern found in a subject with an invalid byte" do
      assert String.contains?(<<"a", 255, "b">>, "b")
    end

    test "invalid byte pattern found in a subject with an invalid byte" do
      assert String.contains?(<<"a", 255, "b">>, <<255>>)
    end

    test "invalid byte pattern not found in a text subject" do
      refute String.contains?("false", <<255>>)
    end

    test "empty pattern in an invalid bytes subject" do
      assert String.contains?(<<255, 254>>, "")
    end
  end

  describe "contains?/2, with multiple patterns" do
    test "returns true when first pattern is found" do
      assert String.contains?("hello world", ["world", "xyz", "abc"])
    end

    test "returns true when non-first pattern is found" do
      assert String.contains?("hello world", ["xyz", "world", "abc"])
    end

    test "returns true when multiple patterns are found" do
      assert String.contains?("hello world", ["hello", "world"])
    end

    test "returns false when no patterns are found" do
      refute String.contains?("hello world", ["xyz", "abc", "def"])
    end

    test "returns false when pattern list is empty" do
      refute String.contains?("hello world", [])
    end

    test "works with Unicode patterns" do
      assert String.contains?("全息图测试", ["ąćł", "测试"])
    end

    test "invalid byte pattern found in a subject with an invalid byte" do
      assert String.contains?(<<"a", 255>>, ["x", <<255>>])
    end

    test "invalid byte pattern not found in a text subject" do
      refute String.contains?("false", ["x", <<255>>])
    end

    test "doesn't check the patterns after an empty one" do
      assert String.contains?("abc", wrap_term(["", :a]))
    end

    test "skips a pattern longer than the subject" do
      assert String.contains?("abc", ["abcd", "b"])
    end

    test "skips a non-binary bitstring longer than the subject" do
      assert String.contains?("a", wrap_term([<<0b101010101::9>>, "a"]))
    end

    test "returns false when every pattern is longer than the subject" do
      refute String.contains?("a", wrap_term([<<0b101010101::9>>, "ab"]))
    end
  end

  describe "contains?/2, with a compiled pattern" do
    test "returns true when a pattern of one string is found" do
      assert String.contains?("hello world", :binary.compile_pattern("world"))
    end

    test "returns false when a pattern of one string is not found" do
      refute String.contains?("hello world", :binary.compile_pattern("xyz"))
    end

    test "returns true when a pattern of several strings is found" do
      assert String.contains?("hello world", :binary.compile_pattern(["xyz", "world"]))
    end

    test "returns false when a pattern of several strings is not found" do
      refute String.contains?("hello world", :binary.compile_pattern(["xyz", "abc"]))
    end
  end

  describe "contains?/2, error cases" do
    # The attempted function clauses come from the clause heads the runtime script
    # registers at bundle load, which unit tests don't run, so the JavaScript twin
    # asserts the message without them.
    test "raises FunctionClauseError when subject is not a bitstring" do
      expected_msg =
        build_function_clause_error_msg("String.contains?/2", [:hello, "test"], [
          "def contains?(string, contents) when -is_binary(string)- and -is_list(contents)-",
          "def contains?(string, contents) when -is_binary(string)-"
        ])

      assert_error FunctionClauseError, expected_msg, fn ->
        :hello
        |> wrap_term()
        |> String.contains?("test")
      end
    end

    # The attempted function clauses come from the clause heads the runtime script
    # registers at bundle load, which unit tests don't run, so the JavaScript twin
    # asserts the message without them.
    test "raises FunctionClauseError when subject is a non-binary bitstring" do
      subject = <<1::1, 0::1, 1::1, 0::1>>

      expected_msg =
        build_function_clause_error_msg("String.contains?/2", [subject, "test"], [
          "def contains?(string, contents) when -is_binary(string)- and -is_list(contents)-",
          "def contains?(string, contents) when -is_binary(string)-"
        ])

      assert_error FunctionClauseError, expected_msg, fn ->
        subject
        |> wrap_term()
        |> String.contains?("test")
      end
    end

    test "raises ArgumentError when pattern is invalid type" do
      assert_error ArgumentError, build_argument_error_msg(2, "not a valid pattern"), fn ->
        String.contains?("hello world", 123)
      end
    end

    test "raises ArgumentError when pattern is a non-binary bitstring" do
      pattern = <<1::1, 0::1, 1::1, 0::1>>

      assert_error ArgumentError, build_argument_error_msg(2, "not a valid pattern"), fn ->
        String.contains?("hello world", pattern)
      end
    end

    test "raises ArgumentError when pattern list contains non-bitstring pattern" do
      patterns = ["hello", :world]

      assert_error ArgumentError, build_argument_error_msg(1, "not a bitstring"), fn ->
        String.contains?("hello world", patterns)
      end
    end

    test "raises ArgumentError when pattern list contains non-binary bitstring pattern" do
      patterns = ["hello", <<1::1, 0::1, 1::1, 0::1>>]

      assert_error ArgumentError, build_argument_error_msg(2, "not a valid pattern"), fn ->
        String.contains?("hello world", patterns)
      end
    end

    # The attempted function clauses come from the clause heads the runtime script
    # registers at bundle load, which unit tests don't run, so the JavaScript twin
    # asserts the message without them.
    test "raises FunctionClauseError when pattern list is improper" do
      expected_msg =
        build_function_clause_error_msg("String.list_contains?/4", ["abc", 3, "b", ["a"]], [
          "defp list_contains?(string, size, -[head | tail]-, acc)",
          "defp list_contains?(_string, _size, -[]-, -[]-)",
          "defp list_contains?(string, _size, -[]-, contents)"
        ])

      assert_error FunctionClauseError, expected_msg, fn ->
        String.contains?("abc", wrap_term(["a" | "b"]))
      end
    end

    # The attempted function clauses come from the clause heads the runtime script
    # registers at bundle load, which unit tests don't run, so the JavaScript twin
    # asserts the message without them.
    test "raises FunctionClauseError when the tail of the pattern list is not a bitstring" do
      expected_msg =
        build_function_clause_error_msg("String.list_contains?/4", ["abc", 3, :b, ["y", "x"]], [
          "defp list_contains?(string, size, -[head | tail]-, acc)",
          "defp list_contains?(_string, _size, -[]-, -[]-)",
          "defp list_contains?(string, _size, -[]-, contents)"
        ])

      assert_error FunctionClauseError, expected_msg, fn ->
        String.contains?("abc", wrap_term(["x", "longer", "y" | :b]))
      end
    end
  end

  describe "contains?/2" do
    test "error frame carries args" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          String.contains?(arg, "a")
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Elixir code inside string.ex, so its frame
      # location also carries the corresponding file and line, which the
      # client doesn't mirror.
      assert {String, :contains?, [:abc, "a"], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end

    test "error frame carries args and error_info for a non-bitstring pattern element" do
      arg = wrap_term([1])

      top_frame =
        try do
          String.contains?("abc", arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Elixir code that sizes each pattern in the byte_size BIF, so its frame
      # location also carries the corresponding file and line, which the
      # client doesn't mirror.
      assert {:erlang, :byte_size, [1], location} = wrap_term(top_frame)
      assert location[:error_info] == %{module: :erl_erts_errors}
    end

    test "error frame carries the patterns that fit in the subject, reversed, for an invalid pattern element" do
      arg = wrap_term(["longer", "a", <<1::3>>, "yy"])

      top_frame =
        try do
          String.contains?("abc", arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Elixir code that searches with binary:match/2, so its frame
      # location also carries the corresponding file and line, which the
      # client doesn't mirror.
      assert {:binary, :match, ["abc", ["yy", <<1::3>>, "a"]], location} = wrap_term(top_frame)
      assert location[:error_info] == %{module: :erl_stdlib_errors}
    end

    test "error frame carries args and error_info for an invalid pattern type" do
      arg = wrap_term(1)

      top_frame =
        try do
          String.contains?("abc", arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Elixir code that searches with binary:match/2, so its frame
      # location also carries the corresponding file and line, which the
      # client doesn't mirror.
      assert {:binary, :match, ["abc", 1], location} = wrap_term(top_frame)
      assert location[:error_info] == %{module: :erl_stdlib_errors}
    end
  end

  describe "contains?/2, error has the frames of the functions that led to it" do
    test "invalid pattern" do
      assert contains_error_frames(1) == [
               {:binary, :match},
               {String, :contains?},
               {__MODULE__, :contains_error_frames}
             ]
    end

    test "non-bitstring pattern element" do
      assert contains_error_frames(["a", :b]) == [
               {:erlang, :byte_size},
               {String, :list_contains?},
               {__MODULE__, :contains_error_frames}
             ]
    end

    test "non-binary bitstring pattern element" do
      assert contains_error_frames(["a", <<1::3>>]) == [
               {:binary, :match},
               {String, :list_contains?},
               {__MODULE__, :contains_error_frames}
             ]
    end

    test "improper pattern list" do
      assert contains_error_frames(["a" | :b]) == [
               {String, :list_contains?},
               {__MODULE__, :contains_error_frames}
             ]
    end
  end

  describe "replace/3" do
    test "ASCII text" do
      assert String.replace("abcabc", "ab", "xy") == "xycxyc"
    end

    test "Unicode text" do
      assert String.replace("全息图全息图", "全息", "xy") == "xy图xy图"
    end

    test "grapheme 'é' which is made of the characters 'e' and the acute accent (replacing across grapheme boundaries)" do
      assert String.replace("é", "e", "o") == "ó"
    end

    test "grapheme 'é' which is represented by the single character 'e with acute' accent (no replacing at all)" do
      assert String.replace("é", "e", "o") == "é"
    end

    test "replacement with $& is inserted literally" do
      assert String.replace("aXb", "X", "$&") == "a$&b"
    end

    test "replacement with $$ is inserted literally" do
      assert String.replace("aXb", "X", "$$") == "a$$b"
    end

    test "invalid bytes subject without a match, never read as text" do
      assert String.replace(<<255, 254>>, "a", "b") == <<255, 254>>
    end

    test "invalid bytes subject without a match, already read as text" do
      assert String.replace(<<255, 254>>, "a", "b") == <<255, 254>>
    end

    test "text pattern in a subject with an invalid byte" do
      assert String.replace(<<"ab", 255, "b">>, "b", "x") == <<"ax", 255, "x">>
    end

    test "invalid byte pattern in a subject with an invalid byte" do
      assert String.replace(<<" AbÉ", 255, "Cd ">>, <<255>>, "x") == " AbÉxCd "
    end

    test "invalid byte pattern in a text subject" do
      assert String.replace("false", <<255>>, "x") == "false"
    end

    test "invalid byte replacement" do
      assert String.replace("aXb", "X", <<255>>) == <<"a", 255, "b">>
    end

    # The attempted function clauses come from the clause heads the runtime script
    # registers at bundle load, which unit tests don't run, so the JavaScript twin
    # asserts the message without them.
    test "non-binary subject arg" do
      assert_error FunctionClauseError,
                   build_function_clause_error_msg("String.replace/4", [:abc, "ab", "xy", []], [
                     "def replace(subject, pattern, replacement, options) when -is_binary(subject)- and (is_binary(replacement) or -is_function(replacement, 1)-) and is_list(options)"
                   ]),
                   fn ->
                     :abc
                     |> wrap_term()
                     |> String.replace("ab", "xy")
                   end
    end

    test "error frame carries args" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          String.replace(arg, "a", "b")
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Elixir code inside string.ex, so its frame
      # location also carries the corresponding file and line, which the
      # client doesn't mirror.
      assert {String, :replace, [:abc, "a", "b", []], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end
  end

  describe "trim/1" do
    test "handles empty bitstrings" do
      assert String.trim("") == ""
    end

    test "trims non-empty bitstrings" do
      assert String.trim("  \n\tabc\t\n  ") == "abc"
    end

    test "trims every whitespace character at both ends" do
      whitespace =
        List.to_string([
          0x0009,
          0x000A,
          0x000B,
          0x000C,
          0x000D,
          0x0020,
          0x0085,
          0x00A0,
          0x1680,
          0x2000,
          0x2001,
          0x2002,
          0x2003,
          0x2004,
          0x2005,
          0x2006,
          0x2007,
          0x2008,
          0x2009,
          0x200A,
          0x2028,
          0x2029,
          0x202F,
          0x205F,
          0x3000
        ])

      assert String.trim(whitespace <> "abc" <> whitespace) == "abc"
    end

    test "keeps U+FEFF at both ends" do
      assert String.trim(" \uFEFFabc\uFEFF ") == "\uFEFFabc\uFEFF"
    end

    test "keeps whitespace inside the text" do
      assert String.trim(" a \n\u0085 b ") == "a \n\u0085 b"
    end

    test "spaces only" do
      assert String.trim("   ") == ""
    end

    test "U+0085 only" do
      assert String.trim("\u0085") == ""
    end

    test "invalid bytes only, never read as text" do
      assert String.trim(<<255, 254>>) == <<255, 254>>
    end

    test "invalid bytes only, already read as text" do
      assert String.trim(<<255, 254>>) == <<255, 254>>
    end

    test "invalid byte before trailing whitespace" do
      assert String.trim(<<255, " ">>) == <<255>>
    end

    test "invalid byte after leading whitespace" do
      assert String.trim(<<" ", 255>>) == <<255>>
    end

    test "invalid byte between text" do
      assert String.trim(<<" AbÉ", 255, "Cd ">>) == <<"AbÉ", 255, "Cd">>
    end

    test "U+0085 next to an invalid byte" do
      assert String.trim(<<"\u0085", 255, "\u0085">>) == <<255>>
    end

    test "U+FEFF next to an invalid byte" do
      assert String.trim(<<"\uFEFF", 255, "\uFEFF">>) == <<"\uFEFF", 255, "\uFEFF">>
    end

    # The attempted function clauses come from the clause heads the runtime script
    # registers at bundle load, which unit tests don't run, so the JavaScript twin
    # asserts the message without them.
    test "raises FunctionClauseError if the arg is a non-binary bitstring" do
      bitstring = <<1::1, 0::1, 1::1, 0::1, 1::1, 0::1, 1::1, 0::1, 1::1, 0::1, 1::1, 0::1>>

      expected_msg =
        build_function_clause_error_msg("String.trim/1", [bitstring], [
          "def trim(string) when -is_binary(string)-"
        ])

      assert_error FunctionClauseError, expected_msg, fn ->
        bitstring
        |> wrap_term()
        |> String.trim()
      end
    end

    # The attempted function clauses come from the clause heads the runtime script
    # registers at bundle load, which unit tests don't run, so the JavaScript twin
    # asserts the message without them.
    test "raises FunctionClauseError if the arg is not a bitstring" do
      expected_msg =
        build_function_clause_error_msg("String.trim/1", [:abc], [
          "def trim(string) when -is_binary(string)-"
        ])

      assert_error FunctionClauseError, expected_msg, fn ->
        :abc
        |> wrap_term()
        |> String.trim()
      end
    end

    test "error frame carries args" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          String.trim(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Elixir code inside string.ex, so its frame
      # location also carries the corresponding file and line, which the
      # client doesn't mirror.
      assert {String, :trim, [:abc], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end
  end
end
