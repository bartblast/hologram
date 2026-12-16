defmodule Hologram.ExJsConsistency.Erlang.UriStringTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/uri_string_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  describe "parse/1" do
    test "full URI with all components (binary)" do
      assert :uri_string.parse("foo://user@example.com:8042/over/there?name=ferret#nose") ==
               %{
                 fragment: "nose",
                 host: "example.com",
                 path: "/over/there",
                 port: 8042,
                 query: "name=ferret",
                 scheme: "foo",
                 userinfo: "user"
               }
    end

    test "full URI with all components (list)" do
      assert :uri_string.parse(~c"foo://user@example.com:8042/over/there?name=ferret#nose") ==
               %{
                 fragment: ~c"nose",
                 host: ~c"example.com",
                 path: ~c"/over/there",
                 port: 8042,
                 query: ~c"name=ferret",
                 scheme: ~c"foo",
                 userinfo: ~c"user"
               }
    end

    test "full URI with all components (empty list)" do
      assert :uri_string.parse([]) ==
               %{
                 path: []
               }
    end

    test "full URI with all components (nested chardata)" do
      uri = ["foo://user@ex", ~c"ample.com:8042", [~c"/over/there?name=ferret"], "#nose"]

      assert :uri_string.parse(uri) ==
               %{
                 fragment: ~c"nose",
                 host: ~c"example.com",
                 path: ~c"/over/there",
                 port: 8042,
                 query: ~c"name=ferret",
                 scheme: ~c"foo",
                 userinfo: ~c"user"
               }
    end

    test "invalid URI with list input returns error tuple" do
      assert :uri_string.parse(~c"http://[::1") == invalid_uri_after_scheme("")
    end

    test "URI without userinfo" do
      assert :uri_string.parse("foo://example.com:8042/over/there?name=ferret#nose") ==
               %{
                 fragment: "nose",
                 host: "example.com",
                 path: "/over/there",
                 port: 8042,
                 query: "name=ferret",
                 scheme: "foo"
               }
    end

    test "URI without port" do
      assert :uri_string.parse("foo://user@example.com/over/there?name=ferret#nose") ==
               %{
                 fragment: "nose",
                 host: "example.com",
                 path: "/over/there",
                 query: "name=ferret",
                 scheme: "foo",
                 userinfo: "user"
               }
    end

    test "URI without query" do
      assert :uri_string.parse("foo://user@example.com:8042/over/there#nose") ==
               %{
                 fragment: "nose",
                 host: "example.com",
                 path: "/over/there",
                 port: 8042,
                 scheme: "foo",
                 userinfo: "user"
               }
    end

    test "URI without fragment" do
      assert :uri_string.parse("foo://user@example.com:8042/over/there?name=ferret") ==
               %{
                 host: "example.com",
                 path: "/over/there",
                 port: 8042,
                 query: "name=ferret",
                 scheme: "foo",
                 userinfo: "user"
               }
    end

    test "simple HTTP URI" do
      assert :uri_string.parse("http://www.example.com") ==
               %{
                 host: "www.example.com",
                 path: "",
                 scheme: "http"
               }
    end

    test "HTTP URI with path" do
      assert :uri_string.parse("http://www.example.com/path/to/resource") ==
               %{
                 host: "www.example.com",
                 path: "/path/to/resource",
                 scheme: "http"
               }
    end

    test "HTTPS URI with port and query" do
      assert :uri_string.parse("https://example.com:443/search?q=test") ==
               %{
                 host: "example.com",
                 path: "/search",
                 port: 443,
                 query: "q=test",
                 scheme: "https"
               }
    end

    test "URI with IPv6 address" do
      assert :uri_string.parse("http://[2001:db8::1]:8080/path") ==
               %{
                 host: "2001:db8::1",
                 path: "/path",
                 port: 8080,
                 scheme: "http"
               }
    end

    test "URI with IPv6 address without port" do
      assert :uri_string.parse("http://[2001:db8::1]/path") ==
               %{
                 host: "2001:db8::1",
                 path: "/path",
                 scheme: "http"
               }
    end

    test "URI with empty port" do
      assert :uri_string.parse("http://example.com:/path") ==
               %{
                 host: "example.com",
                 path: "/path",
                 port: :undefined,
                 scheme: "http"
               }
    end

    test "URI with port 0" do
      assert :uri_string.parse("http://example.com:0/path") ==
               %{
                 host: "example.com",
                 path: "/path",
                 port: 0,
                 scheme: "http"
               }
    end

    test "relative URI (path only)" do
      assert :uri_string.parse("/path/to/resource") ==
               %{
                 path: "/path/to/resource"
               }
    end

    test "relative URI with query" do
      assert :uri_string.parse("/path?query=value") ==
               %{
                 path: "/path",
                 query: "query=value"
               }
    end

    test "relative URI with fragment" do
      assert :uri_string.parse("/path#section") ==
               %{
                 path: "/path",
                 fragment: "section"
               }
    end

    test "fragment only" do
      assert :uri_string.parse("#fragment") ==
               %{
                 path: "",
                 fragment: "fragment"
               }
    end

    test "query only" do
      assert :uri_string.parse("?query=value") ==
               %{
                 path: "",
                 query: "query=value"
               }
    end

    test "empty URI string" do
      assert :uri_string.parse("") ==
               %{
                 path: ""
               }
    end

    test "scheme with empty path" do
      assert :uri_string.parse("foo:") ==
               %{
                 path: "",
                 scheme: "foo"
               }
    end

    test "URI with empty query" do
      assert :uri_string.parse("http://example.com?") ==
               %{
                 host: "example.com",
                 path: "",
                 query: "",
                 scheme: "http"
               }
    end

    test "URI with empty fragment" do
      assert :uri_string.parse("http://example.com#") ==
               %{
                 host: "example.com",
                 path: "",
                 fragment: "",
                 scheme: "http"
               }
    end

    test "mailto URI" do
      assert :uri_string.parse("mailto:john@example.com") ==
               %{
                 path: "john@example.com",
                 scheme: "mailto"
               }
    end

    test "file URI" do
      assert :uri_string.parse("file:///path/to/file.txt") ==
               %{
                 host: "",
                 path: "/path/to/file.txt",
                 scheme: "file"
               }
    end

    test "URI with percent-encoded characters" do
      assert :uri_string.parse("http://example.com/path%20with%20spaces") ==
               %{
                 host: "example.com",
                 path: "/path%20with%20spaces",
                 scheme: "http"
               }
    end

    test "URI with special characters in query" do
      assert :uri_string.parse("http://example.com?key1=value1&key2=value2") ==
               %{
                 host: "example.com",
                 path: "",
                 query: "key1=value1&key2=value2",
                 scheme: "http"
               }
    end

    test "URI with userinfo containing password" do
      assert :uri_string.parse("http://user:password@example.com/path") ==
               %{
                 host: "example.com",
                 path: "/path",
                 scheme: "http",
                 userinfo: "user:password"
               }
    end

    test "URI with IPv6 host and port" do
      assert :uri_string.parse("http://[::1]:8080/") ==
               %{
                 host: "::1",
                 path: "/",
                 port: 8080,
                 scheme: "http"
               }
    end

    test "bare authority with empty host and port" do
      assert :uri_string.parse("//:80") ==
               %{
                 host: "",
                 path: "",
                 port: 80
               }
    end

    test "double query keeps full query text" do
      assert :uri_string.parse("http://h/p?x?y") ==
               %{
                 host: "h",
                 path: "/p",
                 query: "x?y",
                 scheme: "http"
               }
    end

    test "single @ in userinfo, multiple in path is valid" do
      assert :uri_string.parse("http://user@host/path@with@at") ==
               %{
                 host: "host",
                 path: "/path@with@at",
                 scheme: "http",
                 userinfo: "user"
               }
    end

    test "missing closing bracket returns invalid_uri" do
      assert :uri_string.parse("http://[::1") == invalid_uri_after_scheme("")
    end

    test "non-numeric port returns invalid_uri" do
      assert :uri_string.parse("http://example.com:abc") == invalid_uri_after_scheme(~c"a")
    end

    test "port with trailing non-digits returns invalid_uri" do
      assert :uri_string.parse("http://example.com:8080abc/path") ==
               invalid_uri_after_scheme(~c"a")
    end

    test "second fragment separator returns invalid_uri" do
      assert :uri_string.parse("http://h/p#f#x") == invalid_uri_after_scheme(~c"#")
    end

    test "multiple @ symbols in authority (bare //) returns invalid_uri" do
      assert :uri_string.parse("//a@b@c/path") == {:error, :invalid_uri, ~c"@"}
    end

    test "multiple @ symbols in authority (with scheme) returns invalid_uri" do
      assert :uri_string.parse("http://a@b@c/path") == invalid_uri_after_scheme(~c"@")
    end

    test "multiple @ symbols in authority with port returns invalid_uri" do
      assert :uri_string.parse("http://user@host@extra:8080/path") ==
               invalid_uri_after_scheme(~c"@")
    end

    test "unclosed IPv6 host returns invalid_uri at the first non-IPv6 character" do
      assert :uri_string.parse("http://[::1/path") == invalid_uri_after_scheme(~c"/")
    end

    test "hex digits after IPv6 host become part of the host" do
      assert :uri_string.parse("http://[::1]a:80/p") == %{
               host: "::1]a",
               path: "/p",
               port: 80,
               scheme: "http"
             }
    end

    test "non-hex character after hex digits after IPv6 host returns invalid_uri" do
      assert :uri_string.parse("http://[::1]ax") == invalid_uri_after_scheme(~c"x")
    end

    test "character after IPv6 host returns invalid_uri" do
      assert :uri_string.parse("http://[::1]x/path") == invalid_uri_after_scheme(~c"x")
    end

    test "@ after IPv6 host after userinfo returns invalid_uri" do
      assert :uri_string.parse("http://u@[::1]@x") == invalid_uri_after_scheme(~c"@")
    end

    test "invalid host after userinfo returns invalid_uri" do
      assert :uri_string.parse("http://u@h:abc") == invalid_uri_after_scheme(~c"@")
    end

    test "second fragment separator after userinfo returns invalid_uri" do
      assert :uri_string.parse("http://u@h/p#f#x") == invalid_uri_after_scheme(~c"@")
    end

    test "non-ASCII character in port returns invalid_uri" do
      assert :uri_string.parse("http://h:é") == invalid_uri_after_scheme([233])
    end

    test "port longer than 5 digits returns invalid_uri" do
      assert :uri_string.parse("//h:123456/p") == {:error, :invalid_uri, "123456"}
    end

    test "second fragment separator after port longer than 5 digits returns invalid_uri" do
      assert :uri_string.parse("//h:123456/p#a#b") == {:error, :invalid_uri, ~c"#"}
    end

    test "port longer than 5 digits with list input returns invalid_uri with binary payload" do
      assert :uri_string.parse(~c"//h:123456") == {:error, :invalid_uri, "123456"}
    end

    test "raises FunctionClauseError if the argument is not a bitstring or list" do
      expected_msg = build_function_clause_error_msg(":uri_string.parse/1", [123])

      assert_error FunctionClauseError,
                   expected_msg,
                   fn -> :uri_string.parse(123) end
    end

    test "raises FunctionClauseError if the argument is a non-binary bitstring" do
      arg = <<1::1, 0::1, 1::1>>
      expected_msg = build_function_clause_error_msg(":uri_string.parse/1", [arg])

      assert_error FunctionClauseError,
                   expected_msg,
                   fn -> :uri_string.parse(arg) end
    end

    test "raises FunctionClauseError if the argument is a binary with invalid UTF-8" do
      arg = <<255, 255, 255, 255>>

      expected_msg =
        build_function_clause_error_msg(":uri_string.parse_scheme_start/2", [arg, %{}])

      assert_error FunctionClauseError,
                   expected_msg,
                   fn -> :uri_string.parse(arg) end
    end

    test "raises ArgumentError if the argument is a list containing a non-integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not valid character data (an iodata term)"),
                   fn -> :uri_string.parse([:a]) end
    end

    test "raises FunctionClauseError if the argument is a list containing a negative integer" do
      expected_msg =
        build_function_clause_error_msg(":uri_string.parse_scheme_start/2", [
          {:error, "", [-1]},
          %{}
        ])

      assert_error FunctionClauseError,
                   expected_msg,
                   fn -> :uri_string.parse([-1]) end
    end

    test "raises FunctionClauseError if the argument is a list containing an out-of-range integer" do
      expected_msg =
        build_function_clause_error_msg(":uri_string.parse_scheme_start/2", [
          {:error, "", [1_200_000]},
          %{}
        ])

      assert_error FunctionClauseError,
                   expected_msg,
                   fn -> :uri_string.parse([1_200_000]) end
    end

    test "raises FunctionClauseError if the argument is a list containing a surrogate code point" do
      expected_msg =
        build_function_clause_error_msg(":uri_string.parse_scheme_start/2", [
          {:error, "", [0xD800]},
          %{}
        ])

      assert_error FunctionClauseError,
                   expected_msg,
                   fn -> :uri_string.parse([0xD800]) end
    end

    test "raises FunctionClauseError if the argument is a list with an invalid code point after valid characters" do
      expected_msg =
        build_function_clause_error_msg(":uri_string.parse_scheme_start/2", [
          {:error, "a", [0xD800, 98]},
          %{}
        ])

      assert_error FunctionClauseError,
                   expected_msg,
                   fn -> :uri_string.parse([97, 0xD800, 98]) end
    end

    test "error frame carries args" do
      arg = wrap_term(1)

      top_frame =
        try do
          :uri_string.parse(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside uri_string.erl, so its frame
      # location also carries the corresponding file and line, which the
      # client doesn't mirror.
      assert {:uri_string, :parse, [1], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end

    test "error frame carries args for an invalid UTF-8 binary" do
      arg = wrap_term(<<255>>)

      top_frame =
        try do
          :uri_string.parse(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside uri_string.erl, so its frame
      # location also carries the corresponding file and line, which the
      # client doesn't mirror.
      assert {:uri_string, :parse_scheme_start, [<<255>>, %{}], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end

    test "error frame carries args and error_info for a non-integer list element" do
      arg = wrap_term([:a])

      top_frame =
        try do
          :uri_string.parse(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside unicode.erl, so its frame
      # location also carries the corresponding file and line, which the
      # client doesn't mirror.
      assert {:unicode, :characters_to_binary, [[:a]], location} = wrap_term(top_frame)
      assert location[:error_info] == %{module: :erl_stdlib_errors}
    end
  end

  # Erlang/OTP 29.1 reports where parsing failed after the scheme (GH-7862),
  # earlier versions report the ":" that ends the scheme.
  defp invalid_uri_after_scheme(payload) do
    otp_version =
      [:code.root_dir(), "releases", System.otp_release(), "OTP_VERSION"]
      |> Path.join()
      |> File.read!()
      |> String.trim()
      |> String.split(".")
      |> Enum.map(&String.to_integer/1)

    {:error, :invalid_uri, if(otp_version >= [29, 1], do: payload, else: ~c":")}
  end
end
