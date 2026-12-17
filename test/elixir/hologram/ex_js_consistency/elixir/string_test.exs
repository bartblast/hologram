defmodule Hologram.ExJsConsistency.Elixir.StringTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/string_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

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

  describe "downcase/1" do
    test "delegates to downcase/2" do
      assert String.downcase("HoLoGrAm") == "hologram"
    end
  end

  describe "downcase/2" do
    test "default mode, ASCII string" do
      assert String.downcase("HoLoGrAm", :default) == "hologram"
    end

    test "default mode, Unicode string" do
      assert String.downcase("ŹRÓDŁO", :default) == "źródło"
    end

    test "default mode, invalid bytes only, never read as text" do
      assert String.downcase(<<255, 254>>, :default) == <<255, 254>>
    end

    test "default mode, invalid bytes only, already read as text" do
      assert String.downcase(<<255, 254>>, :default) == <<255, 254>>
    end

    test "default mode, invalid byte between text" do
      assert String.downcase(<<" AbÉ", 255, "Cd ">>, :default) == <<" abé", 255, "cd ">>
    end

    test "default mode, invalid 1-byte casing prefix swallows the next byte" do
      assert String.downcase(<<0xC3, "AB">>, :default) == <<0xC3, "Ab">>
    end

    test "default mode, invalid 1-byte casing prefix swallows a lead byte" do
      assert String.downcase(<<0xC3, 0xC3, 0x89>>, :default) == <<0xC3, 0xC3, 0x89>>
    end

    test "default mode, invalid 2-byte casing prefix swallows the next byte" do
      assert String.downcase(<<0xE1, 0xB8, "A">>, :default) == <<0xE1, 0xB8, "A">>
    end

    test "default mode, invalid 3-byte casing prefix swallows the next byte" do
      assert String.downcase(<<0xF0, 0x90, 0x90, "A">>, :default) == <<0xF0, 0x90, 0x90, "A">>
    end

    test "default mode, invalid lead byte that isn't a casing prefix" do
      assert String.downcase(<<0xDC, "A">>, :default) == <<0xDC, "a">>
    end

    test "default mode, invalid casing prefix at the end" do
      assert String.downcase(<<"A", 0xC3>>, :default) == <<"a", 0xC3>>
    end

    test "default mode, invalid upcase-only casing prefix" do
      assert String.downcase(<<0xCA, "AB">>, :default) == <<0xCA, "ab">>
    end

    # The attempted function clauses come from the clause heads the runtime script
    # registers at bundle load, which unit tests don't run, so the JavaScript twin
    # asserts the message without them.
    test "raises FunctionClauseError if the first arg is not a bitstring" do
      expected_msg =
        build_function_clause_error_msg(
          "String.downcase/2",
          [:abc, :default],
          downcase_clauses([
            "def downcase(-\"\"-, _mode)",
            "def downcase(string, :default) when -is_binary(string)-",
            "def downcase(string, -:ascii-) when -is_binary(string)-",
            "def downcase(string, -:greek-) when -is_binary(string)-",
            "def downcase(string, mode) when -is_binary(string)- and (-mode === :greek- or -mode === :turkic-)"
          ])
        )

      assert_error FunctionClauseError, expected_msg, fn ->
        :abc
        |> wrap_term()
        |> String.downcase(:default)
      end
    end

    # The attempted function clauses come from the clause heads the runtime script
    # registers at bundle load, which unit tests don't run, so the JavaScript twin
    # asserts the message without them.
    test "raises FunctionClauseError if the first arg is a non-binary bitstring" do
      arg_1 = <<1::1, 0::1, 1::1, 0::1>>

      expected_msg =
        build_function_clause_error_msg(
          "String.downcase/2",
          [arg_1, :default],
          downcase_clauses([
            "def downcase(-\"\"-, _mode)",
            "def downcase(string, :default) when -is_binary(string)-",
            "def downcase(string, -:ascii-) when -is_binary(string)-",
            "def downcase(string, -:greek-) when -is_binary(string)-",
            "def downcase(string, mode) when -is_binary(string)- and (-mode === :greek- or -mode === :turkic-)"
          ])
        )

      assert_error FunctionClauseError, expected_msg, fn ->
        arg_1
        |> wrap_term()
        |> String.downcase(:default)
      end
    end

    # The attempted function clauses come from the clause heads the runtime script
    # registers at bundle load, which unit tests don't run, so the JavaScript twin
    # asserts the message without them.
    test "raises FunctionClauseError if the second arg is not an atom" do
      expected_msg =
        build_function_clause_error_msg(
          "String.downcase/2",
          ["HoLoGrAm", 123],
          downcase_clauses([
            "def downcase(-\"\"-, _mode)",
            "def downcase(string, -:default-) when is_binary(string)",
            "def downcase(string, -:ascii-) when is_binary(string)",
            "def downcase(string, -:greek-) when is_binary(string)",
            "def downcase(string, mode) when is_binary(string) and (-mode === :greek- or -mode === :turkic-)"
          ])
        )

      assert_error FunctionClauseError, expected_msg, fn ->
        String.downcase("HoLoGrAm", 123)
      end
    end

    # The attempted function clauses come from the clause heads the runtime script
    # registers at bundle load, which unit tests don't run, so the JavaScript twin
    # asserts the message without them.
    test "raises FunctionClauseError if the second arg is an atom, but is not a valid mode" do
      expected_msg =
        build_function_clause_error_msg(
          "String.downcase/2",
          ["HoLoGrAm", :abc],
          downcase_clauses([
            "def downcase(-\"\"-, _mode)",
            "def downcase(string, -:default-) when is_binary(string)",
            "def downcase(string, -:ascii-) when is_binary(string)",
            "def downcase(string, -:greek-) when is_binary(string)",
            "def downcase(string, mode) when is_binary(string) and (-mode === :greek- or -mode === :turkic-)"
          ])
        )

      assert_error FunctionClauseError, expected_msg, fn ->
        String.downcase("HoLoGrAm", :abc)
      end
    end

    test "error frame carries args" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          String.downcase(arg, :default)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Elixir code inside string.ex, so its frame
      # location also carries the corresponding file and line, which the
      # client doesn't mirror.
      assert {String, :downcase, [:abc, :default], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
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

  describe "upcase/1" do
    test "delegates to upcase/2" do
      assert String.upcase("HoLoGrAm") == "HOLOGRAM"
    end
  end

  describe "upcase/2" do
    test "default mode, ASCII string" do
      assert String.upcase("HoLoGrAm", :default) == "HOLOGRAM"
    end

    test "default mode, Unicode string" do
      assert String.upcase("źródło", :default) == "ŹRÓDŁO"
    end

    test "default mode, invalid bytes only, never read as text" do
      assert String.upcase(<<255, 254>>, :default) == <<255, 254>>
    end

    test "default mode, invalid bytes only, already read as text" do
      assert String.upcase(<<255, 254>>, :default) == <<255, 254>>
    end

    test "default mode, invalid byte between text" do
      assert String.upcase(<<" AbÉ", 255, "Cd ">>, :default) == <<" ABÉ", 255, "CD ">>
    end

    test "default mode, invalid casing prefix swallows the next byte" do
      assert String.upcase(<<0xC3, "ab">>, :default) == <<0xC3, "aB">>
    end

    test "default mode, invalid upcase-only casing prefix swallows the next byte" do
      assert String.upcase(<<0xCA, "ab">>, :default) == <<0xCA, "aB">>
    end

    # The attempted function clauses come from the clause heads the runtime script
    # registers at bundle load, which unit tests don't run, so the JavaScript twin
    # asserts the message without them.
    test "raises FunctionClauseError if the first arg is not a bitstring" do
      expected_msg =
        build_function_clause_error_msg("String.upcase/2", [:abc, :default], [
          "def upcase(-\"\"-, _mode)",
          "def upcase(string, :default) when -is_binary(string)-",
          "def upcase(string, -:ascii-) when -is_binary(string)-",
          "def upcase(string, mode) when -is_binary(string)- and (-mode === :greek- or -mode === :turkic-)"
        ])

      assert_error FunctionClauseError, expected_msg, fn ->
        :abc
        |> wrap_term()
        |> String.upcase(:default)
      end
    end

    # The attempted function clauses come from the clause heads the runtime script
    # registers at bundle load, which unit tests don't run, so the JavaScript twin
    # asserts the message without them.
    test "raises FunctionClauseError if the first arg is a non-binary bitstring" do
      arg_1 = <<1::1, 0::1, 1::1, 0::1>>

      expected_msg =
        build_function_clause_error_msg("String.upcase/2", [arg_1, :default], [
          "def upcase(-\"\"-, _mode)",
          "def upcase(string, :default) when -is_binary(string)-",
          "def upcase(string, -:ascii-) when -is_binary(string)-",
          "def upcase(string, mode) when -is_binary(string)- and (-mode === :greek- or -mode === :turkic-)"
        ])

      assert_error FunctionClauseError, expected_msg, fn ->
        arg_1
        |> wrap_term()
        |> String.upcase(:default)
      end
    end

    # The attempted function clauses come from the clause heads the runtime script
    # registers at bundle load, which unit tests don't run, so the JavaScript twin
    # asserts the message without them.
    test "raises FunctionClauseError if the second arg is not an atom" do
      expected_msg =
        build_function_clause_error_msg("String.upcase/2", ["HoLoGrAm", 123], [
          "def upcase(-\"\"-, _mode)",
          "def upcase(string, -:default-) when is_binary(string)",
          "def upcase(string, -:ascii-) when is_binary(string)",
          "def upcase(string, mode) when is_binary(string) and (-mode === :greek- or -mode === :turkic-)"
        ])

      assert_error FunctionClauseError, expected_msg, fn ->
        String.upcase("HoLoGrAm", 123)
      end
    end

    # The attempted function clauses come from the clause heads the runtime script
    # registers at bundle load, which unit tests don't run, so the JavaScript twin
    # asserts the message without them.
    test "raises FunctionClauseError if the second arg is an atom, but is not a valid mode" do
      expected_msg =
        build_function_clause_error_msg("String.upcase/2", ["HoLoGrAm", :abc], [
          "def upcase(-\"\"-, _mode)",
          "def upcase(string, -:default-) when is_binary(string)",
          "def upcase(string, -:ascii-) when is_binary(string)",
          "def upcase(string, mode) when is_binary(string) and (-mode === :greek- or -mode === :turkic-)"
        ])

      assert_error FunctionClauseError, expected_msg, fn ->
        String.upcase("HoLoGrAm", :abc)
      end
    end

    test "error frame carries args" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          String.upcase(arg, :default)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Elixir code inside string.ex, so its frame
      # location also carries the corresponding file and line, which the
      # client doesn't mirror.
      assert {String, :upcase, [:abc, :default], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end
  end

  # Elixir 1.20.4 added a separate String.downcase/2 clause for the :greek mode.
  defp downcase_clauses(clauses) do
    if Version.match?(System.version(), ">= 1.20.4") do
      clauses
    else
      Enum.reject(clauses, &String.starts_with?(&1, "def downcase(string, -:greek-)"))
    end
  end
end
