defmodule Hologram.ExJsConsistency.Elixir.URITest do
  @moduledoc """
  No JavaScript test mirrors these tests, since the function is compiled from its BEAM file.
  Hologram.Compiler.Bytecode.DifferentialTest compares the compiled function with the BEAM.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  describe "encode/2, with &URI.char_unreserved?/1 predicate" do
    test "encodes empty string" do
      assert URI.encode("", &URI.char_unreserved?/1) == ""
    end

    test "does not encode unreserved ASCII alphanumeric characters" do
      string = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"

      assert URI.encode(string, &URI.char_unreserved?/1) == string
    end

    test "does not encode unreserved special characters: - . _ ~" do
      string = "-._~"

      assert URI.encode(string, &URI.char_unreserved?/1) == string
    end

    test "encodes reserved URI characters" do
      assert URI.encode(":/?#[]@!$&'()*+,;=", &URI.char_unreserved?/1) ==
               "%3A%2F%3F%23%5B%5D%40%21%24%26%27%28%29%2A%2B%2C%3B%3D"
    end

    test "encodes UTF-8 multi-byte characters" do
      assert URI.encode("全息图", &URI.char_unreserved?/1) == "%E5%85%A8%E6%81%AF%E5%9B%BE"
    end

    test "handles already percent-encoded strings (double encodes)" do
      assert URI.encode("hello%20world", &URI.char_unreserved?/1) == "hello%2520world"
    end

    test "encodes control characters" do
      assert URI.encode("line1\nline2\ttab", &URI.char_unreserved?/1) == "line1%0Aline2%09tab"
    end

    test "encodes a binary that isn't valid UTF-8" do
      assert URI.encode(<<0xFF, 0x41>>, &URI.char_unreserved?/1) == "%FFA"
    end
  end

  describe "encode/2, with custom predicate" do
    test "encodes characters not matching custom predicate" do
      # Custom predicate that only allows lowercase letters a-z
      predicate = fn char -> char >= 97 and char <= 122 end

      assert URI.encode("Hello123", predicate) == "%48ello%31%32%33"
    end

    test "encodes all characters when predicate always returns false" do
      predicate = fn _char -> false end

      assert URI.encode("abc", predicate) == "%61%62%63"
    end

    test "encodes no characters when predicate always returns true" do
      predicate = fn _char -> true end
      string = "Hello World!"

      assert URI.encode(string, predicate) == string
    end

    test "encodes a binary that isn't valid UTF-8" do
      # Custom predicate that only allows uppercase letters A-Z
      predicate = fn char -> char >= 65 and char <= 90 end

      assert URI.encode(<<0xFF, 0x41>>, predicate) == "%FFA"
    end
  end

  describe "encode/2, error cases" do
    test "raises FunctionClauseError when first argument is not a bitstring" do
      expected_msg =
        build_function_clause_error_msg("URI.encode/2", [:hello, &URI.char_unreserved?/1], [
          "def encode(string, predicate) when -is_binary(string)- and is_function(predicate, 1)"
        ])

      assert_error FunctionClauseError, expected_msg, fn ->
        :hello
        |> wrap_term()
        |> URI.encode(&URI.char_unreserved?/1)
      end
    end

    test "raises FunctionClauseError when first argument is a non-binary bitstring" do
      string = <<1::1, 0::1, 1::1, 0::1>>

      expected_msg =
        build_function_clause_error_msg("URI.encode/2", [string, &URI.char_unreserved?/1], [
          "def encode(string, predicate) when -is_binary(string)- and is_function(predicate, 1)"
        ])

      assert_error FunctionClauseError, expected_msg, fn ->
        string
        |> wrap_term()
        |> URI.encode(&URI.char_unreserved?/1)
      end
    end

    test "raises FunctionClauseError when second argument is not a function" do
      expected_msg =
        build_function_clause_error_msg("URI.encode/2", ["hello", :not_a_function], [
          "def encode(string, predicate) when is_binary(string) and -is_function(predicate, 1)-"
        ])

      assert_error FunctionClauseError, expected_msg, fn ->
        URI.encode("hello", wrap_term(:not_a_function))
      end
    end

    test "raises FunctionClauseError when predicate arity is not 1" do
      predicate = fn _a, _b -> true end

      expected_msg =
        build_function_clause_error_msg("URI.encode/2", ["hello", predicate], [
          "def encode(string, predicate) when is_binary(string) and -is_function(predicate, 1)-"
        ])

      assert_error FunctionClauseError, expected_msg, fn ->
        URI.encode("hello", wrap_term(predicate))
      end
    end

    test "error frame carries args" do
      string = wrap_term(:hello)
      predicate = wrap_term(:not_a_function)

      top_frame =
        try do
          URI.encode(string, predicate)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The frame's location also carries the file and line.
      assert {URI, :encode, [:hello, :not_a_function], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end
  end
end
