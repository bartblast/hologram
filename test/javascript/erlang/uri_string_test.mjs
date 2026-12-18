"use strict";

import {
  assert,
  assertBoxedError,
  buildArgumentErrorMsg,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import Erlang_Unicode from "../../../assets/js/erlang/unicode.mjs";
import Erlang_Uri_String from "../../../assets/js/erlang/uri_string.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/uri_string_test.exs
// Always update both together.

// unicode:characters_to_binary/1 compiles from bytecode, which these tests
// don't load, so the list input cases stub it with what the BEAM answers.
function withCharactersToBinary(stub, callback) {
  Erlang_Unicode["characters_to_binary/1"] = stub;

  try {
    callback();
  } finally {
    delete Erlang_Unicode["characters_to_binary/1"];
  }
}

describe("Erlang_Uri_String", () => {
  describe("parse/1", () => {
    const parse = Erlang_Uri_String["parse/1"];

    it("full URI with all components (binary)", () => {
      const uri = Type.bitstring(
        "foo://user@example.com:8042/over/there?name=ferret#nose",
      );

      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("fragment"), Type.bitstring("nose")],
        [Type.atom("host"), Type.bitstring("example.com")],
        [Type.atom("path"), Type.bitstring("/over/there")],
        [Type.atom("port"), Type.integer(8042)],
        [Type.atom("query"), Type.bitstring("name=ferret")],
        [Type.atom("scheme"), Type.bitstring("foo")],
        [Type.atom("userinfo"), Type.bitstring("user")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("full URI with all components (list)", () => {
      withCharactersToBinary(
        () =>
          Type.bitstring(
            "foo://user@example.com:8042/over/there?name=ferret#nose",
          ),
        () => {
          const uri = Type.charlist(
            "foo://user@example.com:8042/over/there?name=ferret#nose",
          );

          const result = parse(uri);

          const expected = Type.map([
            [Type.atom("fragment"), Type.charlist("nose")],
            [Type.atom("host"), Type.charlist("example.com")],
            [Type.atom("path"), Type.charlist("/over/there")],
            [Type.atom("port"), Type.integer(8042)],
            [Type.atom("query"), Type.charlist("name=ferret")],
            [Type.atom("scheme"), Type.charlist("foo")],
            [Type.atom("userinfo"), Type.charlist("user")],
          ]);

          assert.deepStrictEqual(result, expected);
        },
      );
    });

    it("full URI with all components (empty list)", () => {
      withCharactersToBinary(
        () => Type.bitstring(""),
        () => {
          const uri = Type.list([]);
          const result = parse(uri);
          const expected = Type.map([[Type.atom("path"), Type.list([])]]);

          assert.deepStrictEqual(result, expected);
        },
      );
    });

    it("full URI with all components (nested chardata)", () => {
      withCharactersToBinary(
        () =>
          Type.bitstring(
            "foo://user@example.com:8042/over/there?name=ferret#nose",
          ),
        () => {
          const uri = Type.list([
            Type.bitstring("foo://user@ex"),
            Type.charlist("ample.com:8042"),
            Type.list([Type.charlist("/over/there?name=ferret")]),
            Type.bitstring("#nose"),
          ]);

          const result = parse(uri);

          const expected = Type.map([
            [Type.atom("fragment"), Type.charlist("nose")],
            [Type.atom("host"), Type.charlist("example.com")],
            [Type.atom("path"), Type.charlist("/over/there")],
            [Type.atom("port"), Type.integer(8042)],
            [Type.atom("query"), Type.charlist("name=ferret")],
            [Type.atom("scheme"), Type.charlist("foo")],
            [Type.atom("userinfo"), Type.charlist("user")],
          ]);

          assert.deepStrictEqual(result, expected);
        },
      );
    });

    it("invalid URI with list input returns error tuple", () => {
      withCharactersToBinary(
        () => Type.bitstring("http://[::1"),
        () => {
          const uri = Type.charlist("http://[::1");
          const result = parse(uri);

          const expected = Type.tuple([
            Type.atom("error"),
            Type.atom("invalid_uri"),
            Type.bitstring(""),
          ]);

          assert.deepStrictEqual(result, expected);
        },
      );
    });

    it("URI without userinfo", () => {
      const uri = Type.bitstring(
        "foo://example.com:8042/over/there?name=ferret#nose",
      );

      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("fragment"), Type.bitstring("nose")],
        [Type.atom("host"), Type.bitstring("example.com")],
        [Type.atom("path"), Type.bitstring("/over/there")],
        [Type.atom("port"), Type.integer(8042)],
        [Type.atom("query"), Type.bitstring("name=ferret")],
        [Type.atom("scheme"), Type.bitstring("foo")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("URI without port", () => {
      const uri = Type.bitstring(
        "foo://user@example.com/over/there?name=ferret#nose",
      );

      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("fragment"), Type.bitstring("nose")],
        [Type.atom("host"), Type.bitstring("example.com")],
        [Type.atom("path"), Type.bitstring("/over/there")],
        [Type.atom("query"), Type.bitstring("name=ferret")],
        [Type.atom("scheme"), Type.bitstring("foo")],
        [Type.atom("userinfo"), Type.bitstring("user")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("URI without query", () => {
      const uri = Type.bitstring("foo://user@example.com:8042/over/there#nose");
      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("fragment"), Type.bitstring("nose")],
        [Type.atom("host"), Type.bitstring("example.com")],
        [Type.atom("path"), Type.bitstring("/over/there")],
        [Type.atom("port"), Type.integer(8042)],
        [Type.atom("scheme"), Type.bitstring("foo")],
        [Type.atom("userinfo"), Type.bitstring("user")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("URI without fragment", () => {
      const uri = Type.bitstring(
        "foo://user@example.com:8042/over/there?name=ferret",
      );

      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("host"), Type.bitstring("example.com")],
        [Type.atom("path"), Type.bitstring("/over/there")],
        [Type.atom("port"), Type.integer(8042)],
        [Type.atom("query"), Type.bitstring("name=ferret")],
        [Type.atom("scheme"), Type.bitstring("foo")],
        [Type.atom("userinfo"), Type.bitstring("user")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("simple HTTP URI", () => {
      const uri = Type.bitstring("http://www.example.com");
      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("host"), Type.bitstring("www.example.com")],
        [Type.atom("path"), Type.bitstring("")],
        [Type.atom("scheme"), Type.bitstring("http")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("HTTP URI with path", () => {
      const uri = Type.bitstring("http://www.example.com/path/to/resource");
      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("host"), Type.bitstring("www.example.com")],
        [Type.atom("path"), Type.bitstring("/path/to/resource")],
        [Type.atom("scheme"), Type.bitstring("http")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("HTTPS URI with port and query", () => {
      const uri = Type.bitstring("https://example.com:443/search?q=test");
      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("host"), Type.bitstring("example.com")],
        [Type.atom("path"), Type.bitstring("/search")],
        [Type.atom("port"), Type.integer(443)],
        [Type.atom("query"), Type.bitstring("q=test")],
        [Type.atom("scheme"), Type.bitstring("https")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("URI with IPv6 address", () => {
      const uri = Type.bitstring("http://[2001:db8::1]:8080/path");
      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("host"), Type.bitstring("2001:db8::1")],
        [Type.atom("path"), Type.bitstring("/path")],
        [Type.atom("port"), Type.integer(8080)],
        [Type.atom("scheme"), Type.bitstring("http")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("URI with IPv6 address without port", () => {
      const uri = Type.bitstring("http://[2001:db8::1]/path");
      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("host"), Type.bitstring("2001:db8::1")],
        [Type.atom("path"), Type.bitstring("/path")],
        [Type.atom("scheme"), Type.bitstring("http")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("URI with empty port", () => {
      const uri = Type.bitstring("http://example.com:/path");
      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("host"), Type.bitstring("example.com")],
        [Type.atom("path"), Type.bitstring("/path")],
        [Type.atom("port"), Type.atom("undefined")],
        [Type.atom("scheme"), Type.bitstring("http")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("URI with port 0", () => {
      const uri = Type.bitstring("http://example.com:0/path");
      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("host"), Type.bitstring("example.com")],
        [Type.atom("path"), Type.bitstring("/path")],
        [Type.atom("port"), Type.integer(0)],
        [Type.atom("scheme"), Type.bitstring("http")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("relative URI (path only)", () => {
      const uri = Type.bitstring("/path/to/resource");
      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("path"), Type.bitstring("/path/to/resource")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("relative URI with query", () => {
      const uri = Type.bitstring("/path?query=value");
      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("path"), Type.bitstring("/path")],
        [Type.atom("query"), Type.bitstring("query=value")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("relative URI with fragment", () => {
      const uri = Type.bitstring("/path#section");
      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("path"), Type.bitstring("/path")],
        [Type.atom("fragment"), Type.bitstring("section")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("fragment only", () => {
      const uri = Type.bitstring("#fragment");
      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("path"), Type.bitstring("")],
        [Type.atom("fragment"), Type.bitstring("fragment")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("query only", () => {
      const uri = Type.bitstring("?query=value");
      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("path"), Type.bitstring("")],
        [Type.atom("query"), Type.bitstring("query=value")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("empty URI string", () => {
      const uri = Type.bitstring("");
      const result = parse(uri);
      const expected = Type.map([[Type.atom("path"), Type.bitstring("")]]);

      assert.deepStrictEqual(result, expected);
    });

    it("scheme with empty path", () => {
      const uri = Type.bitstring("foo:");
      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("path"), Type.bitstring("")],
        [Type.atom("scheme"), Type.bitstring("foo")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("URI with empty query", () => {
      const uri = Type.bitstring("http://example.com?");
      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("host"), Type.bitstring("example.com")],
        [Type.atom("path"), Type.bitstring("")],
        [Type.atom("query"), Type.bitstring("")],
        [Type.atom("scheme"), Type.bitstring("http")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("URI with empty fragment", () => {
      const uri = Type.bitstring("http://example.com#");
      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("host"), Type.bitstring("example.com")],
        [Type.atom("path"), Type.bitstring("")],
        [Type.atom("fragment"), Type.bitstring("")],
        [Type.atom("scheme"), Type.bitstring("http")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("mailto URI", () => {
      const uri = Type.bitstring("mailto:john@example.com");
      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("path"), Type.bitstring("john@example.com")],
        [Type.atom("scheme"), Type.bitstring("mailto")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("file URI", () => {
      const uri = Type.bitstring("file:///path/to/file.txt");
      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("host"), Type.bitstring("")],
        [Type.atom("path"), Type.bitstring("/path/to/file.txt")],
        [Type.atom("scheme"), Type.bitstring("file")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("URI with percent-encoded characters", () => {
      const uri = Type.bitstring("http://example.com/path%20with%20spaces");
      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("host"), Type.bitstring("example.com")],
        [Type.atom("path"), Type.bitstring("/path%20with%20spaces")],
        [Type.atom("scheme"), Type.bitstring("http")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("URI with special characters in query", () => {
      const uri = Type.bitstring("http://example.com?key1=value1&key2=value2");
      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("host"), Type.bitstring("example.com")],
        [Type.atom("path"), Type.bitstring("")],
        [Type.atom("query"), Type.bitstring("key1=value1&key2=value2")],
        [Type.atom("scheme"), Type.bitstring("http")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("URI with userinfo containing password", () => {
      const uri = Type.bitstring("http://user:password@example.com/path");
      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("host"), Type.bitstring("example.com")],
        [Type.atom("path"), Type.bitstring("/path")],
        [Type.atom("scheme"), Type.bitstring("http")],
        [Type.atom("userinfo"), Type.bitstring("user:password")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("URI with IPv6 host and port", () => {
      const uri = Type.bitstring("http://[::1]:8080/");
      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("host"), Type.bitstring("::1")],
        [Type.atom("path"), Type.bitstring("/")],
        [Type.atom("port"), Type.integer(8080)],
        [Type.atom("scheme"), Type.bitstring("http")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("bare authority with empty host and port", () => {
      const uri = Type.bitstring("//:80");
      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("host"), Type.bitstring("")],
        [Type.atom("path"), Type.bitstring("")],
        [Type.atom("port"), Type.integer(80)],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("double query keeps full query text", () => {
      const uri = Type.bitstring("http://h/p?x?y");
      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("host"), Type.bitstring("h")],
        [Type.atom("path"), Type.bitstring("/p")],
        [Type.atom("query"), Type.bitstring("x?y")],
        [Type.atom("scheme"), Type.bitstring("http")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("single @ in userinfo, multiple in path is valid", () => {
      const uri = Type.bitstring("http://user@host/path@with@at");
      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("host"), Type.bitstring("host")],
        [Type.atom("path"), Type.bitstring("/path@with@at")],
        [Type.atom("scheme"), Type.bitstring("http")],
        [Type.atom("userinfo"), Type.bitstring("user")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("missing closing bracket returns invalid_uri", () => {
      const uri = Type.bitstring("http://[::1");
      const result = parse(uri);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.atom("invalid_uri"),
        Type.bitstring(""),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("non-numeric port returns invalid_uri", () => {
      const uri = Type.bitstring("http://example.com:abc");
      const result = parse(uri);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.atom("invalid_uri"),
        Type.charlist("a"),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("port with trailing non-digits returns invalid_uri", () => {
      const uri = Type.bitstring("http://example.com:8080abc/path");
      const result = parse(uri);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.atom("invalid_uri"),
        Type.charlist("a"),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("second fragment separator returns invalid_uri", () => {
      const uri = Type.bitstring("http://h/p#f#x");
      const result = parse(uri);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.atom("invalid_uri"),
        Type.charlist("#"),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("multiple @ symbols in authority (bare //) returns invalid_uri", () => {
      const uri = Type.bitstring("//a@b@c/path");
      const result = parse(uri);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.atom("invalid_uri"),
        Type.charlist("@"),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("multiple @ symbols in authority (with scheme) returns invalid_uri", () => {
      const uri = Type.bitstring("http://a@b@c/path");
      const result = parse(uri);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.atom("invalid_uri"),
        Type.charlist("@"),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("multiple @ symbols in authority with port returns invalid_uri", () => {
      const uri = Type.bitstring("http://user@host@extra:8080/path");
      const result = parse(uri);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.atom("invalid_uri"),
        Type.charlist("@"),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("unclosed IPv6 host returns invalid_uri at the first non-IPv6 character", () => {
      const uri = Type.bitstring("http://[::1/path");
      const result = parse(uri);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.atom("invalid_uri"),
        Type.charlist("/"),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("hex digits after IPv6 host become part of the host", () => {
      const uri = Type.bitstring("http://[::1]a:80/p");
      const result = parse(uri);

      const expected = Type.map([
        [Type.atom("host"), Type.bitstring("::1]a")],
        [Type.atom("path"), Type.bitstring("/p")],
        [Type.atom("port"), Type.integer(80)],
        [Type.atom("scheme"), Type.bitstring("http")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("non-hex character after hex digits after IPv6 host returns invalid_uri", () => {
      const uri = Type.bitstring("http://[::1]ax");
      const result = parse(uri);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.atom("invalid_uri"),
        Type.charlist("x"),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("character after IPv6 host returns invalid_uri", () => {
      const uri = Type.bitstring("http://[::1]x/path");
      const result = parse(uri);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.atom("invalid_uri"),
        Type.charlist("x"),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("@ after IPv6 host after userinfo returns invalid_uri", () => {
      const uri = Type.bitstring("http://u@[::1]@x");
      const result = parse(uri);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.atom("invalid_uri"),
        Type.charlist("@"),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("invalid host after userinfo returns invalid_uri", () => {
      const uri = Type.bitstring("http://u@h:abc");
      const result = parse(uri);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.atom("invalid_uri"),
        Type.charlist("@"),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("second fragment separator after userinfo returns invalid_uri", () => {
      const uri = Type.bitstring("http://u@h/p#f#x");
      const result = parse(uri);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.atom("invalid_uri"),
        Type.charlist("@"),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("non-ASCII character in port returns invalid_uri", () => {
      const uri = Type.bitstring("http://h:é");
      const result = parse(uri);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.atom("invalid_uri"),
        Type.list([Type.integer(233)]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("port longer than 5 digits returns invalid_uri", () => {
      const uri = Type.bitstring("//h:123456/p");
      const result = parse(uri);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.atom("invalid_uri"),
        Type.bitstring("123456"),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("second fragment separator after port longer than 5 digits returns invalid_uri", () => {
      const uri = Type.bitstring("//h:123456/p#a#b");
      const result = parse(uri);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.atom("invalid_uri"),
        Type.charlist("#"),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("port longer than 5 digits with list input returns invalid_uri with binary payload", () => {
      withCharactersToBinary(
        () => Type.bitstring("//h:123456"),
        () => {
          const uri = Type.charlist("//h:123456");
          const result = parse(uri);

          const expected = Type.tuple([
            Type.atom("error"),
            Type.atom("invalid_uri"),
            Type.bitstring("123456"),
          ]);

          assert.deepStrictEqual(result, expected);
        },
      );
    });

    it("raises FunctionClauseError if the argument is not a bitstring or list", () => {
      const arg = Type.integer(123);

      assertBoxedError(
        () => parse(arg),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":uri_string.parse/1", [arg]),
      );
    });

    it("raises FunctionClauseError if the argument is a non-binary bitstring", () => {
      const arg = Type.bitstring([1, 0, 1]);

      assertBoxedError(
        () => parse(arg),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":uri_string.parse/1", [arg]),
      );
    });

    it("raises FunctionClauseError if the argument is a binary with invalid UTF-8", () => {
      const arg = Bitstring.fromBytes(new Uint8Array([255, 255, 255, 255]));

      assertBoxedError(
        () => parse(arg),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":uri_string.parse_scheme_start/2", [
          arg,
          Type.map(),
        ]),
      );
    });

    it("raises ArgumentError if the argument is a list containing a non-integer", () => {
      withCharactersToBinary(
        (arg) =>
          Interpreter.raiseBifError(
            "badarg",
            "unicode",
            "characters_to_binary",
            [arg],
          ),
        () => {
          const arg = Type.list([Type.atom("a")]);

          assertBoxedError(
            () => parse(arg),
            "ArgumentError",
            buildArgumentErrorMsg(
              1,
              "not valid character data (an iodata term)",
            ),
          );
        },
      );
    });

    it("raises FunctionClauseError if the argument is a list containing a negative integer", () => {
      withCharactersToBinary(
        () =>
          Type.tuple([
            Type.atom("error"),
            Type.bitstring(""),
            Type.list([Type.integer(-1)]),
          ]),
        () => {
          const arg = Type.list([Type.integer(-1)]);

          assertBoxedError(
            () => parse(arg),
            "FunctionClauseError",
            buildFunctionClauseErrorMsg(":uri_string.parse_scheme_start/2", [
              Type.tuple([Type.atom("error"), Type.bitstring(""), arg]),
              Type.map(),
            ]),
          );
        },
      );
    });

    it("raises FunctionClauseError if the argument is a list containing an out-of-range integer", () => {
      withCharactersToBinary(
        () =>
          Type.tuple([
            Type.atom("error"),
            Type.bitstring(""),
            Type.list([Type.integer(1_200_000)]),
          ]),
        () => {
          const arg = Type.list([Type.integer(1_200_000)]);

          assertBoxedError(
            () => parse(arg),
            "FunctionClauseError",
            buildFunctionClauseErrorMsg(":uri_string.parse_scheme_start/2", [
              Type.tuple([Type.atom("error"), Type.bitstring(""), arg]),
              Type.map(),
            ]),
          );
        },
      );
    });

    it("raises FunctionClauseError if the argument is a list containing a surrogate code point", () => {
      withCharactersToBinary(
        () =>
          Type.tuple([
            Type.atom("error"),
            Type.bitstring(""),
            Type.list([Type.integer(0xd800)]),
          ]),
        () => {
          const arg = Type.list([Type.integer(0xd800)]);

          assertBoxedError(
            () => parse(arg),
            "FunctionClauseError",
            buildFunctionClauseErrorMsg(":uri_string.parse_scheme_start/2", [
              Type.tuple([Type.atom("error"), Type.bitstring(""), arg]),
              Type.map(),
            ]),
          );
        },
      );
    });

    it("raises FunctionClauseError if the argument is a list with an invalid code point after valid characters", () => {
      withCharactersToBinary(
        () =>
          Type.tuple([
            Type.atom("error"),
            Type.bitstring("a"),
            Type.list([Type.integer(0xd800), Type.integer(98)]),
          ]),
        () => {
          const arg = Type.list([
            Type.integer(97),
            Type.integer(0xd800),
            Type.integer(98),
          ]);

          assertBoxedError(
            () => parse(arg),
            "FunctionClauseError",
            buildFunctionClauseErrorMsg(":uri_string.parse_scheme_start/2", [
              Type.tuple([
                Type.atom("error"),
                Type.bitstring("a"),
                Type.list([Type.integer(0xd800), Type.integer(98)]),
              ]),
              Type.map(),
            ]),
          );
        },
      );
    });

    it("error frame carries args", () => {
      let caught;

      try {
        Erlang_Uri_String["parse/1"](Type.integer(1));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "uri_string",
          function: "parse",
          arityOrArgs: Type.list([Type.integer(1)]),
          file: null,
          line: null,
          errorInfo: null,
        },
      ]);
    });

    it("error frame carries args for an invalid UTF-8 binary", () => {
      const uriString = Bitstring.fromBytes([255]);

      let caught;

      try {
        Erlang_Uri_String["parse/1"](uriString);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "uri_string",
          function: "parse_scheme_start",
          arityOrArgs: Type.list([uriString, Type.map()]),
          file: null,
          line: null,
          errorInfo: null,
        },
      ]);
    });

    it("error frame carries args and error_info for a non-integer list element", () => {
      withCharactersToBinary(
        (arg) =>
          Interpreter.raiseBifError(
            "badarg",
            "unicode",
            "characters_to_binary",
            [arg],
          ),
        () => {
          let caught;

          try {
            Erlang_Uri_String["parse/1"](Type.list([Type.atom("a")]));
          } catch (e) {
            caught = e;
          }

          assert.deepStrictEqual(caught.stacktrace, [
            {
              module: "unicode",
              function: "characters_to_binary",
              arityOrArgs: Type.list([Type.list([Type.atom("a")])]),
              file: null,
              line: null,
              errorInfo: Type.map([
                [Type.atom("module"), Type.atom("erl_stdlib_errors")],
              ]),
            },
          ]);
        },
      );
    });
  });
});
