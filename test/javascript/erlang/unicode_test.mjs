"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedStrictEqual,
  buildArgumentErrorMsg,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import Erlang_Unicode from "../../../assets/js/erlang/unicode.mjs";
import HologramInterpreterError from "../../../assets/js/errors/interpreter_error.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/unicode_test.exs
// Always update both together.

function unicodeErrorFrame(functionName, args) {
  return {
    module: "unicode",
    function: functionName,
    arityOrArgs: args,
    file: null,
    line: null,
    errorInfo: Type.map([
      [Type.atom("module"), Type.atom("erl_stdlib_errors")],
    ]),
  };
}

describe("Erlang_Unicode", () => {
  describe("bin_is_7bit/1", () => {
    const bin_is_7bit = Erlang_Unicode["bin_is_7bit/1"];

    it("empty binary", () => {
      assertBoxedStrictEqual(
        bin_is_7bit(Type.bitstring("")),
        Type.boolean(true),
      );
    });

    it("binary with only 7-bit bytes", () => {
      assertBoxedStrictEqual(
        bin_is_7bit(Type.bitstring("abc")),
        Type.boolean(true),
      );
    });

    it("binary with a byte of 128 or more", () => {
      assertBoxedStrictEqual(
        bin_is_7bit(Bitstring.fromBytes([97, 200])),
        Type.boolean(false),
      );
    });

    it("non-binary bitstring", () => {
      assertBoxedStrictEqual(
        bin_is_7bit(Type.bitstring([1, 0, 1])),
        Type.boolean(false),
      );
    });

    it("not a bitstring", () => {
      assertBoxedStrictEqual(
        bin_is_7bit(Type.list([Type.integer(97)])),
        Type.boolean(false),
      );
    });
  });

  describe("characters_to_binary/1", () => {
    it("returns the same result as characters_to_binary/3 with utf8 encodings", () => {
      const input = Type.bitstring("全息图");
      const encoding = Type.atom("utf8");

      const result = Erlang_Unicode["characters_to_binary/1"](input);

      const expected = Erlang_Unicode["characters_to_binary/3"](
        input,
        encoding,
        encoding,
      );

      assert.deepStrictEqual(result, expected);
    });

    // Bytes that don't decode aren't characters: the server names what it read
    // before the break and what was left over, rather than handing the bytes
    // back.
    it("answers what it read and what was left when the bytes don't decode", () => {
      const input = Bitstring.fromBytes([0xff, 0xfe]);

      const result = Erlang_Unicode["characters_to_binary/1"](input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring(""),
        Bitstring.fromBytes([0xff, 0xfe]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("answers incomplete when the bytes break off mid-character", () => {
      const input = Bitstring.fromBytes([0x61, 0x62, 0x63, 0xc3]);

      const result = Erlang_Unicode["characters_to_binary/1"](input);

      const expected = Type.tuple([
        Type.atom("incomplete"),
        Type.bitstring("abc"),
        Bitstring.fromBytes([0xc3]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("leaves the chardata it hadn't read in the rest", () => {
      const invalid = Bitstring.fromBytes([0xff]);
      const rest = Type.bitstring("rest");
      const input = Type.list([invalid, rest]);

      const result = Erlang_Unicode["characters_to_binary/1"](input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring(""),
        Type.list([invalid, rest]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    // A list holding nothing but the bytes that broke is answered as those
    // bytes, where a longer one keeps its list form.
    // An element that breaks partway through is read up to the break, so the
    // bytes before it belong with what came before rather than with the rest.
    it("reads a binary element up to the byte that breaks it", () => {
      const input = Type.list([Bitstring.fromBytes([97, 255])]);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("a"),
        Bitstring.fromBytes([255]),
      ]);

      assert.deepStrictEqual(
        Erlang_Unicode["characters_to_binary/1"](input),
        expected,
      );
    });

    it("answers a list holding only the broken bytes as those bytes", () => {
      const invalid = Bitstring.fromBytes([0xff]);

      const result = Erlang_Unicode["characters_to_binary/1"](
        Type.list([invalid]),
      );

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring(""),
        invalid,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    // Chardata admits a binary as the tail of an improper list, so a list that
    // ends in one is read, not turned down.
    it("reads an improper list whose tail is a binary", () => {
      const input = Type.improperList([Type.integer(97), Type.bitstring("b")]);

      assert.deepStrictEqual(
        Erlang_Unicode["characters_to_binary/1"](input),
        Type.bitstring("ab"),
      );
    });

    it("raises ArgumentError for an improper list whose tail is not a binary", () => {
      const input = Type.improperList([Type.integer(97), Type.integer(98)]);

      assertBoxedError(
        () => Erlang_Unicode["characters_to_binary/1"](input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang_Unicode["characters_to_binary/1"](Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        unicodeErrorFrame(
          "characters_to_binary",
          Type.list([Type.atom("abc")]),
        ),
      ]);
    });
  });

  describe("characters_to_binary/2", () => {
    const characters_to_binary = Erlang_Unicode["characters_to_binary/2"];
    const latin1 = Type.atom("latin1");
    const utf8 = Type.atom("utf8");

    const bytes = (...items) => Bitstring.fromBytes(items);
    const int = (value) => Type.integer(value);
    const str = (text) => Type.bitstring(text);

    const errorTuple = (reason, binary, rest) =>
      Type.tuple([Type.atom(reason), binary, rest]);

    it("empty list", () => {
      assertBoxedStrictEqual(
        characters_to_binary(Type.list(), Type.atom("unicode")),
        str(""),
      );
    });

    it("valid UTF-8 binary", () => {
      const input = str("全息图");

      assert.strictEqual(characters_to_binary(input, utf8), input);
    });

    it("list consed onto a list of code points", () => {
      const input = Type.cons(int(97), Type.list([int(98), int(99)]));

      assertBoxedStrictEqual(characters_to_binary(input, utf8), str("abc"));
    });

    it("UTF-8 sequence split across binaries", () => {
      const input = Type.list([bytes(97, 0xe2), bytes(0x82, 0xac)]);

      assertBoxedStrictEqual(characters_to_binary(input, utf8), str("a€"));
    });

    it("UTF-8 sequence split across nested lists and an empty list", () => {
      const input = Type.list([
        Type.list([bytes(0xe2, 0x82)]),
        Type.list(),
        bytes(0xac),
      ]);

      assertBoxedStrictEqual(characters_to_binary(input, utf8), str("€"));
    });

    it("code point too big", () => {
      const input = Type.list([str("abc"), int(0x110000), str("x")]);

      assertBoxedStrictEqual(
        characters_to_binary(input, utf8),
        errorTuple("error", str("abc"), Type.list([int(0x110000), str("x")])),
      );
    });

    it("surrogate code point", () => {
      const input = Type.list([int(0xd800)]);

      assertBoxedStrictEqual(
        characters_to_binary(input, utf8),
        errorTuple("error", str(""), Type.list([int(0xd800)])),
      );
    });

    it("negative integer", () => {
      const input = Type.list([int(-1), int(97)]);

      assertBoxedStrictEqual(
        characters_to_binary(input, utf8),
        errorTuple("error", str(""), input),
      );
    });

    it("integer outside the small range stops the shape check", () => {
      const input = Type.list([int(2n ** 59n), Type.atom("foo")]);

      assertBoxedStrictEqual(
        characters_to_binary(input, utf8),
        errorTuple("error", str(""), input),
      );
    });

    it("negative integer outside the small range stops the shape check", () => {
      const input = Type.list([int(-(2n ** 59n) - 1n), Type.atom("foo")]);

      assertBoxedStrictEqual(
        characters_to_binary(input, utf8),
        errorTuple("error", str(""), input),
      );
    });

    it("invalid byte in a binary", () => {
      assertBoxedStrictEqual(
        characters_to_binary(bytes(97, 255, 98), utf8),
        errorTuple("error", str("a"), bytes(255, 98)),
      );
    });

    it("list holding exactly one binary with an invalid byte", () => {
      assertBoxedStrictEqual(
        characters_to_binary(Type.list([bytes(97, 255, 98)]), utf8),
        errorTuple("error", str("a"), bytes(255, 98)),
      );
    });

    it("invalid byte in a nested binary", () => {
      const input = Type.list([
        str("ab"),
        Type.list([bytes(99, 255, 100), str("e")]),
        str("f"),
      ]);

      assertBoxedStrictEqual(
        characters_to_binary(input, utf8),
        errorTuple(
          "error",
          str("abc"),
          Type.list([Type.list([bytes(255, 100), str("e")]), str("f")]),
        ),
      );
    });

    it("invalid byte in the improper tail of a nested list", () => {
      const input = Type.list([
        Type.list([int(97), Type.improperList([int(98), bytes(255)])]),
        int(99),
      ]);

      assertBoxedStrictEqual(
        characters_to_binary(input, utf8),
        errorTuple(
          "error",
          str("ab"),
          Type.list([Type.list([bytes(255)]), int(99)]),
        ),
      );
    });

    it("binary ending mid-sequence", () => {
      assertBoxedStrictEqual(
        characters_to_binary(bytes(97, 0xe2, 0x82), utf8),
        errorTuple("incomplete", str("a"), bytes(0xe2, 0x82)),
      );
    });

    it("binary ending in an overlong 2-byte lead", () => {
      assertBoxedStrictEqual(
        characters_to_binary(bytes(0xc0), utf8),
        errorTuple("incomplete", str(""), bytes(0xc0)),
      );
    });

    it("binary ending in a lead followed by a byte that isn't a continuation", () => {
      assertBoxedStrictEqual(
        characters_to_binary(bytes(0xe0, 0x41), utf8),
        errorTuple("error", str(""), bytes(0xe0, 0x41)),
      );
    });

    it("sequence split across binaries that ends the input incomplete", () => {
      const input = Type.list([bytes(0xe2), bytes(0x82)]);

      assertBoxedStrictEqual(
        characters_to_binary(input, utf8),
        errorTuple("incomplete", str(""), bytes(0xe2, 0x82)),
      );
    });

    it("sequence split across a list and its improper tail", () => {
      const input = Type.improperList([bytes(0xe2), bytes(0x82)]);

      assertBoxedStrictEqual(
        characters_to_binary(input, utf8),
        errorTuple("incomplete", str(""), bytes(0xe2, 0x82)),
      );
    });

    it("sequence split across binaries with a byte that isn't a continuation", () => {
      const input = Type.list([bytes(0xe2), bytes(0x41)]);

      assertBoxedStrictEqual(
        characters_to_binary(input, utf8),
        errorTuple("error", str(""), bytes(0xe2, 0x41)),
      );
    });

    it("sequence split across binaries that turns out invalid", () => {
      const input = Type.list([bytes(0xe2), bytes(0x41, 0x42, 0x43)]);

      assertBoxedStrictEqual(
        characters_to_binary(input, utf8),
        errorTuple(
          "error",
          str(""),
          Type.list([bytes(0xe2), Type.list([bytes(0x41, 0x42, 0x43)])]),
        ),
      );
    });

    it("binary after a binary ending mid-sequence", () => {
      const input = Type.list([bytes(97, 0xe2, 0x82), str("z")]);

      assertBoxedStrictEqual(
        characters_to_binary(input, utf8),
        errorTuple(
          "error",
          str("a"),
          Type.list([bytes(0xe2, 0x82), Type.list([str("z")])]),
        ),
      );
    });

    it("integer after binaries ending mid-sequence", () => {
      const input = Type.list([bytes(0xe2), bytes(0x82), int(97)]);

      assertBoxedStrictEqual(
        characters_to_binary(input, utf8),
        errorTuple(
          "error",
          str(""),
          Type.list([bytes(0xe2, 0x82), Type.list([int(97)])]),
        ),
      );
    });

    it("deeply nested list", () => {
      let input = Type.list([int(97)]);

      for (let i = 0; i < 100_000; ++i) {
        input = Type.list([input]);
      }

      assertBoxedStrictEqual(characters_to_binary(input, utf8), str("a"));
    });

    it("latin1 list with a code point above 255", () => {
      const input = Type.list([int(97), int(256), int(98)]);

      assertBoxedStrictEqual(
        characters_to_binary(input, latin1),
        errorTuple("error", str("a"), Type.list([int(256), int(98)])),
      );
    });

    it("latin1 binary", () => {
      assertBoxedStrictEqual(
        characters_to_binary(bytes(97, 0xe9), latin1),
        str("aé"),
      );
    });

    it("latin1 list mixing a binary and a code point", () => {
      const input = Type.list([str("é"), int(233)]);

      assertBoxedStrictEqual(characters_to_binary(input, latin1), str("Ã©é"));
    });

    it("encoding other than latin1, unicode or utf8", () => {
      const input = str("x");
      const encoding = Type.atom("utf16");
      const result = Type.atom("trapped");

      let args;

      Erlang_Unicode["characters_to_binary_int/2"] = (...received) => {
        args = received;
        return result;
      };

      try {
        assert.strictEqual(characters_to_binary(input, encoding), result);
        assert.deepStrictEqual(args, [input, encoding]);
      } finally {
        delete Erlang_Unicode["characters_to_binary_int/2"];
      }
    });

    it("raises ArgumentError for an element that isn't chardata after an invalid code point", () => {
      const input = Type.list([str("abc"), int(0x110000), Type.atom("x")]);

      assertBoxedError(
        () => characters_to_binary(input, utf8),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError for invalid chardata in a deeply nested list", () => {
      let input = Type.list([Type.atom("x")]);

      for (let i = 0; i < 100_000; ++i) {
        input = Type.list([input]);
      }

      assertBoxedError(
        () => characters_to_binary(input, utf8),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError for an element that isn't chardata after a small integer", () => {
      const input = Type.list([int(2n ** 59n - 1n), Type.atom("foo")]);

      assertBoxedError(
        () => characters_to_binary(input, utf8),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError for an element that isn't chardata before an integer outside the small range", () => {
      const input = Type.list([Type.atom("foo"), int(2n ** 70n)]);

      assertBoxedError(
        () => characters_to_binary(input, utf8),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError for an improper list whose tail isn't a binary", () => {
      const input = Type.improperList([int(97), int(98)]);

      assertBoxedError(
        () => characters_to_binary(input, utf8),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError for input that isn't a list or a bitstring", () => {
      assertBoxedError(
        () => characters_to_binary(Type.atom("foo"), utf8),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError for a non-binary bitstring", () => {
      assertBoxedError(
        () => characters_to_binary(Type.bitstring([1, 0, 1]), utf8),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        characters_to_binary(Type.atom("abc"), utf8);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        unicodeErrorFrame(
          "characters_to_binary",
          Type.list([Type.atom("abc"), utf8]),
        ),
      ]);
    });
  });

  describe("characters_to_binary/3", () => {
    const characters_to_binary = Erlang_Unicode["characters_to_binary/3"];
    const utf8Atom = Type.atom("utf8");

    it("input is an empty list", () => {
      const result = characters_to_binary(Type.list(), utf8Atom, utf8Atom);

      assert.deepStrictEqual(result, Type.bitstring(""));
    });

    it("input is a list of ASCII code points", () => {
      const input = Type.list([
        Type.integer(97), // a
        Type.integer(98), // b
        Type.integer(99), // c
      ]);

      const result = characters_to_binary(input, utf8Atom, utf8Atom);

      const expected = Type.bitstring("abc");

      assert.deepStrictEqual(result, expected);
    });

    it("input is a list of non-ASCII code points (Chinese)", () => {
      const input = Type.list([
        Type.integer(20840), // 全
        Type.integer(24687), // 息
        Type.integer(22270), // 图
      ]);

      const result = characters_to_binary(input, utf8Atom, utf8Atom);

      const expected = Type.bitstring("全息图");

      assert.deepStrictEqual(result, expected);
    });

    it("input is a binary bitstring", () => {
      const input = Type.bitstring("abc");

      const result = characters_to_binary(input, utf8Atom, utf8Atom);

      assert.deepStrictEqual(result, input);
    });

    it("input is a non-binary bitstring", () => {
      assertBoxedError(
        () =>
          characters_to_binary(Type.bitstring([1, 0, 1]), utf8Atom, utf8Atom),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("input is a list of binary bitstrings", () => {
      const input = Type.list([
        Type.bitstring("abc"),
        Type.bitstring("def"),
        Type.bitstring("ghi"),
      ]);

      const result = characters_to_binary(input, utf8Atom, utf8Atom);

      const expected = Type.bitstring("abcdefghi");

      assert.deepStrictEqual(result, expected);
    });

    it("input is a list of non-binary bitstrings", () => {
      const input = Type.list([
        Type.bitstring([1, 1, 0]),
        Type.bitstring([1, 0, 1]),
        Type.bitstring([0, 1, 1]),
      ]);

      assertBoxedError(
        () => characters_to_binary(input, utf8Atom, utf8Atom),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("input is a list of code points mixed with binary bitstrings", () => {
      const input = Type.list([
        Type.integer(97), // a
        Type.bitstring("bcd"),
        Type.integer(101), // e
        Type.bitstring("fgh"),
        Type.integer(105), // i
      ]);

      const result = characters_to_binary(input, utf8Atom, utf8Atom);

      const expected = Type.bitstring("abcdefghi");

      assert.deepStrictEqual(result, expected);
    });

    it("input is a list of elements of types other than a list or a bitstring", () => {
      const input = Type.list([Type.float(123.45), Type.atom("abc")]);

      assertBoxedError(
        () => characters_to_binary(input, utf8Atom, utf8Atom),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("input is not a list or a bitstring", () => {
      assertBoxedError(
        () => characters_to_binary(Type.atom("abc"), utf8Atom, utf8Atom),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("input is a nested list", () => {
      const input = Type.list([
        Type.integer(97), // a
        Type.list([
          Type.integer(98), // b
          Type.list([
            Type.integer(99), // c
            Type.bitstring("def"),
            Type.integer(103), // g
          ]),
          Type.integer(104), // h
        ]),
        Type.integer(105), // i
      ]);

      const result = characters_to_binary(input, utf8Atom, utf8Atom);

      const expected = Type.bitstring("abcdefghi");

      assert.deepStrictEqual(result, expected);
    });

    it("input contains invalid code points", () => {
      const input = Type.list([
        Type.integer(97), // a
        Type.bitstring("bcd"),
        // Max Unicode code point value is 1,114,112
        Type.integer(1114113),
        Type.bitstring("efg"),
      ]);

      const result = characters_to_binary(input, utf8Atom, utf8Atom);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("abcd"),
        Type.list([Type.integer(1114113), Type.bitstring("efg")]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("input contains a UTF-16 surrogate code point", () => {
      const input = Type.list([
        Type.integer(97), // a
        Type.bitstring("bcd"),
        Type.integer(0xd800),
        Type.bitstring("efg"),
      ]);

      const result = characters_to_binary(input, utf8Atom, utf8Atom);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("abcd"),
        Type.list([Type.integer(0xd800), Type.bitstring("efg")]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    // This is temporary, until the related TODO is implemented.
    it("input encoding is different than :utf8", () => {
      assert.throw(
        () => characters_to_binary(Type.list(), Type.atom("utf16"), utf8Atom),
        HologramInterpreterError,
        "encodings other than utf8 are not yet implemented in Hologram",
      );
    });

    // This is temporary, until the related TODO is implemented.
    it("output encoding is different than :utf8", () => {
      assert.throw(
        () => characters_to_binary(Type.list(), utf8Atom, Type.atom("utf16")),
        HologramInterpreterError,
        "encodings other than utf8 are not yet implemented in Hologram",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        characters_to_binary(Type.atom("abc"), utf8Atom, utf8Atom);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        unicodeErrorFrame(
          "characters_to_binary",
          Type.list([Type.atom("abc"), utf8Atom, utf8Atom]),
        ),
      ]);
    });
  });

  describe("characters_to_list/1", () => {
    const fun = Erlang_Unicode["characters_to_list/1"];

    it("converts binary to list of codepoints", () => {
      const result = fun(Type.bitstring("abc"));

      const expected = Type.list([
        Type.integer(97),
        Type.integer(98),
        Type.integer(99),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("converts binary with non-ASCII characters (Chinese)", () => {
      const result = fun(Type.bitstring("全息图"));

      const expected = Type.list([
        Type.integer(20840), // 全
        Type.integer(24687), // 息
        Type.integer(22270), // 图
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("keeps a leading byte order mark", () => {
      const result = fun(Bitstring.fromBytes([0xef, 0xbb, 0xbf, 0x61]));
      const expected = Type.list([Type.integer(65279), Type.integer(97)]);

      assert.deepStrictEqual(result, expected);
    });

    // Client-only, Elixir can't build a string holding a lone surrogate
    describe("lone surrogates", () => {
      it("binary", () => {
        const result = fun(Type.bitstring("\uD83D"));

        assert.deepStrictEqual(result, Type.list([Type.integer(65533)]));
      });

      it("binary in a list", () => {
        const result = fun(Type.list([Type.bitstring("\uD83D")]));

        assert.deepStrictEqual(result, Type.list([Type.integer(65533)]));
      });

      it("two halves of a surrogate pair in a list", () => {
        const input = Type.list([
          Type.bitstring("\uD83D"),
          Type.bitstring("\uDE00"),
        ]);

        const result = fun(input);
        const expected = Type.list([Type.integer(65533), Type.integer(65533)]);

        assert.deepStrictEqual(result, expected);
      });
    });

    it("converts list of codepoints to list of codepoints", () => {
      const input = Type.list([
        Type.integer(97),
        Type.integer(98),
        Type.integer(99),
      ]);

      const result = fun(input);

      assert.deepStrictEqual(result, input);
    });

    it("converts list of binaries", () => {
      const input = Type.list([
        Type.bitstring("abc"),
        Type.bitstring("def"),
        Type.bitstring("ghi"),
      ]);

      const result = fun(input);

      const expected = Type.list([
        Type.integer(97), // a
        Type.integer(98), // b
        Type.integer(99), // c
        Type.integer(100), // d
        Type.integer(101), // e
        Type.integer(102), // f
        Type.integer(103), // g
        Type.integer(104), // h
        Type.integer(105), // i
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("converts mixed list of codepoints and binaries", () => {
      const input = Type.list([
        Type.integer(97), // a
        Type.bitstring("bcd"),
        Type.integer(101), // e
        Type.bitstring("fgh"),
        Type.integer(105), // i
      ]);

      const result = fun(input);

      const expected = Type.list([
        Type.integer(97), // a
        Type.integer(98), // b
        Type.integer(99), // c
        Type.integer(100), // d
        Type.integer(101), // e
        Type.integer(102), // f
        Type.integer(103), // g
        Type.integer(104), // h
        Type.integer(105), // i
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("handles nested lists", () => {
      const input = Type.list([
        Type.integer(97), // a
        Type.list([
          Type.integer(98), // b
          Type.list([
            Type.integer(99), // c
            Type.bitstring("def"),
            Type.integer(103), // g
          ]),
          Type.integer(104), // h
        ]),
        Type.integer(105), // i
      ]);

      const result = fun(input);

      const expected = Type.list([
        Type.integer(97), // a
        Type.integer(98), // b
        Type.integer(99), // c
        Type.integer(100), // d
        Type.integer(101), // e
        Type.integer(102), // f
        Type.integer(103), // g
        Type.integer(104), // h
        Type.integer(105), // i
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("handles empty binary", () => {
      const result = fun(Type.bitstring(""));

      assert.deepStrictEqual(result, Type.list());
    });

    it("handles empty list", () => {
      const result = fun(Type.list());

      assert.deepStrictEqual(result, Type.list());
    });

    it("handles deeply nested lists", () => {
      const input = Type.list([
        Type.list([Type.list([Type.bitstring("abc")])]),
      ]);

      const result = fun(input);

      const expected = Type.list([
        Type.integer(97),
        Type.integer(98),
        Type.integer(99),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("handles large input", () => {
      const str = "abcdefghij".repeat(100);
      const largeInput = Type.bitstring(str);

      const result = fun(largeInput);

      const expected = Type.list(
        Array.from(str).map((char) => Type.integer(char.codePointAt(0))),
      );

      assert.deepStrictEqual(result, expected);
    });

    it("handles mixed ASCII and Unicode", () => {
      const input = Type.list([
        Type.bitstring("hello"),
        Type.bitstring(" "),
        Type.integer(0x3042), // Hiragana A
        Type.bitstring(" world"),
      ]);

      const result = fun(input);

      const expected = Type.list([
        Type.integer(104), // h
        Type.integer(101), // e
        Type.integer(108), // l
        Type.integer(108), // l
        Type.integer(111), // o
        Type.integer(32), // space
        Type.integer(0x3042), // Hiragana A
        Type.integer(32), // space
        Type.integer(119), // w
        Type.integer(111), // o
        Type.integer(114), // r
        Type.integer(108), // l
        Type.integer(100), // d
      ]);

      assert.deepStrictEqual(result, expected);
    });

    // An element that breaks partway through is read up to the break, so the
    // bytes before it belong with what came before rather than with the rest.
    it("reads a binary element up to the byte that breaks it", () => {
      const input = Type.list([Bitstring.fromBytes([97, 255])]);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.list([Type.integer(97)]),
        Type.list([Bitstring.fromBytes([255])]),
      ]);

      assert.deepStrictEqual(fun(input), expected);
    });

    it("returns error tuple on invalid UTF-8 in binary", () => {
      const input = Type.list([
        Type.bitstring("abc"),
        Bitstring.fromBytes([255, 255]),
      ]);

      const result = fun(input);

      // Set text to false to match the mutated binary in result
      const expectedRest = Bitstring.fromBytes([255, 255]);
      Bitstring.toText(expectedRest);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.list([Type.integer(97), Type.integer(98), Type.integer(99)]),
        Type.list([expectedRest]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("rejects overlong UTF-8 sequence in binary", () => {
      // Overlong encoding of NUL: 0xC0 0x80 (invalid)
      const input = Type.list([
        Type.bitstring("a"),
        Bitstring.fromBytes([0xc0, 0x80]),
      ]);

      const result = fun(input);

      // Set text to false to match the mutated binary in result
      const expectedRest = Bitstring.fromBytes([0xc0, 0x80]);
      Bitstring.toText(expectedRest);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.list([Type.integer(97)]),
        Type.list([expectedRest]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("rejects UTF-16 surrogate range in binary", () => {
      // CESU-8 style encoding of U+D800: 0xED 0xA0 0x80 (invalid in UTF-8)
      const input = Type.list([
        Type.bitstring("a"),
        Bitstring.fromBytes([0xed, 0xa0, 0x80]),
      ]);

      const result = fun(input);

      // Set text to false to match the mutated binary in result
      const expectedRest = Bitstring.fromBytes([0xed, 0xa0, 0x80]);
      Bitstring.toText(expectedRest);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.list([Type.integer(97)]),
        Type.list([expectedRest]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("rejects UTF-16 surrogate range in list", () => {
      const input = Type.list([Type.bitstring("a"), Type.integer(0xd800)]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.list([Type.integer(97)]),
        Type.list([Type.integer(0xd800)]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("rejects code points above U+10FFFF in binary", () => {
      // Leader 0xF5 starts sequences above Unicode max (invalid)
      const input = Type.list([
        Type.bitstring("a"),
        Bitstring.fromBytes([0xf5, 0x80, 0x80, 0x80]),
      ]);

      const result = fun(input);

      // Set text to false to match the mutated binary in result
      const expectedRest = Bitstring.fromBytes([0xf5, 0x80, 0x80, 0x80]);
      Bitstring.toText(expectedRest);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.list([Type.integer(97)]),
        Type.list([expectedRest]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("returns incomplete tuple for truncated UTF-8 sequence", () => {
      // First two bytes of a 3-byte sequence (incomplete)
      const input = Type.list([
        Type.bitstring("a"),
        Bitstring.fromBytes([0xe4, 0xb8]),
      ]);

      const result = fun(input);

      // Set text to false to match the mutated binary in result
      const expectedRest = Bitstring.fromBytes([0xe4, 0xb8]);
      Bitstring.toText(expectedRest);

      const expected = Type.tuple([
        Type.atom("incomplete"),
        Type.list([Type.integer(97)]),
        expectedRest,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("returns error tuple for single invalid binary not wrapped in a list", () => {
      const input = Bitstring.fromBytes([255, 255]);

      const result = fun(input);

      const expectedRest = Bitstring.fromBytes([255, 255]);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.list(),
        expectedRest,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("returns incomplete tuple for single truncated binary not wrapped in a list", () => {
      // First byte of a 2-byte sequence (incomplete)
      const input = Bitstring.fromBytes([0xc3]);

      const result = fun(input);

      const expectedRest = Bitstring.fromBytes([0xc3]);

      const expected = Type.tuple([
        Type.atom("incomplete"),
        Type.list(),
        expectedRest,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("raises ArgumentError when input is not a list or a bitstring", () => {
      assertBoxedError(
        () => fun(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError when input is a non-binary bitstring", () => {
      const input = Type.bitstring([1, 0, 1]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError when input list contains invalid types", () => {
      const input = Type.list([Type.float(123.45), Type.atom("abc")]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("returns error tuple on invalid code point (above max)", () => {
      const input = Type.list([Type.integer(97), Type.integer(0x110000)]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.list([Type.integer(97)]),
        Type.list([Type.integer(0x110000)]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    // Chardata admits a binary as the tail of an improper list, so a list that
    // ends in one is read, not turned down.
    it("reads an improper list whose tail is a binary", () => {
      const input = Type.improperList([Type.integer(97), Type.bitstring("b")]);

      assert.deepStrictEqual(fun(input), Type.charlist("ab"));
    });

    it("returns error tuple on negative integer code point", () => {
      const input = Type.list([Type.integer(-1)]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.list(),
        Type.list([Type.integer(-1)]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("raises ArgumentError for an improper list whose tail is not a binary", () => {
      const input = Type.improperList([Type.integer(97), Type.integer(98)]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        fun(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        unicodeErrorFrame("characters_to_list", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("characters_to_list/2", () => {
    const characters_to_list = Erlang_Unicode["characters_to_list/2"];
    const latin1 = Type.atom("latin1");
    const utf8 = Type.atom("utf8");

    const bytes = (...items) => Bitstring.fromBytes(items);
    const int = (value) => Type.integer(value);
    const str = (text) => Type.bitstring(text);
    const codes = (...codePoints) => Type.list(codePoints.map(int));

    const errorTuple = (reason, list, rest) =>
      Type.tuple([Type.atom(reason), list, rest]);

    it("empty list", () => {
      assertBoxedStrictEqual(
        characters_to_list(Type.list(), Type.atom("unicode")),
        Type.list(),
      );
    });

    it("valid UTF-8 binary", () => {
      assertBoxedStrictEqual(
        characters_to_list(str("全息图"), utf8),
        codes(0x5168, 0x606f, 0x56fe),
      );
    });

    it("list consed onto a list of code points", () => {
      const input = Type.cons(int(97), Type.list([int(98), int(99)]));

      assertBoxedStrictEqual(
        characters_to_list(input, utf8),
        codes(97, 98, 99),
      );
    });

    it("improper list with a binary tail", () => {
      const input = Type.improperList([int(97), str("b")]);

      assertBoxedStrictEqual(characters_to_list(input, utf8), codes(97, 98));
    });

    it("UTF-8 sequence split across binaries", () => {
      const input = Type.list([bytes(97, 0xe2), bytes(0x82, 0xac)]);

      assertBoxedStrictEqual(
        characters_to_list(input, utf8),
        codes(97, 0x20ac),
      );
    });

    it("binary starting with a byte order mark", () => {
      assertBoxedStrictEqual(
        characters_to_list(bytes(0xef, 0xbb, 0xbf, 97), utf8),
        codes(0xfeff, 97),
      );
    });

    it("4-byte code point", () => {
      assertBoxedStrictEqual(
        characters_to_list(Type.list([str("😀")]), utf8),
        codes(0x1f600),
      );
    });

    it("code point too big", () => {
      const input = Type.list([str("abc"), int(0x110000), str("x")]);

      assertBoxedStrictEqual(
        characters_to_list(input, utf8),
        errorTuple(
          "error",
          codes(97, 98, 99),
          Type.list([int(0x110000), str("x")]),
        ),
      );
    });

    it("integer outside the small range stops the shape check", () => {
      const input = Type.list([int(2n ** 59n), Type.atom("foo")]);

      assertBoxedStrictEqual(
        characters_to_list(input, utf8),
        errorTuple("error", Type.list(), input),
      );
    });

    it("invalid byte in a binary", () => {
      assertBoxedStrictEqual(
        characters_to_list(bytes(97, 255, 98), utf8),
        errorTuple("error", codes(97), bytes(255, 98)),
      );
    });

    it("list holding exactly one binary with an invalid byte", () => {
      assertBoxedStrictEqual(
        characters_to_list(Type.list([bytes(97, 255, 98)]), utf8),
        errorTuple("error", codes(97), Type.list([bytes(255, 98)])),
      );
    });

    it("invalid byte in a later binary", () => {
      const input = Type.list([str("ab"), bytes(99, 255, 100)]);

      assertBoxedStrictEqual(
        characters_to_list(input, utf8),
        errorTuple("error", codes(97, 98, 99), Type.list([bytes(255, 100)])),
      );
    });

    it("invalid byte in a nested binary", () => {
      const input = Type.list([
        str("ab"),
        Type.list([bytes(99, 255, 100), str("e")]),
        str("f"),
      ]);

      assertBoxedStrictEqual(
        characters_to_list(input, utf8),
        errorTuple(
          "error",
          codes(97, 98, 99),
          Type.list([Type.list([bytes(255, 100), str("e")]), str("f")]),
        ),
      );
    });

    it("binary ending mid-sequence", () => {
      assertBoxedStrictEqual(
        characters_to_list(bytes(97, 0xe2, 0x82), utf8),
        errorTuple("incomplete", codes(97), bytes(0xe2, 0x82)),
      );
    });

    it("binary ending in a lead followed by a byte that isn't a continuation", () => {
      assertBoxedStrictEqual(
        characters_to_list(bytes(0xe0, 0x41), utf8),
        errorTuple("error", Type.list(), bytes(0xe0, 0x41)),
      );
    });

    it("list holding one binary ending in a lead followed by a byte that isn't a continuation", () => {
      assertBoxedStrictEqual(
        characters_to_list(Type.list([bytes(0xe0, 0x41)]), utf8),
        errorTuple("error", Type.list(), bytes(0xe0, 0x41)),
      );
    });

    it("deeply nested list", () => {
      let input = Type.list([int(97)]);

      for (let i = 0; i < 100_000; ++i) {
        input = Type.list([input]);
      }

      assertBoxedStrictEqual(characters_to_list(input, utf8), codes(97));
    });

    it("latin1 binary", () => {
      assertBoxedStrictEqual(
        characters_to_list(bytes(97, 0xe9), latin1),
        codes(97, 233),
      );
    });

    it("latin1 list with a binary and a code point above 255", () => {
      const input = Type.list([bytes(97, 0xe9), int(300)]);

      assertBoxedStrictEqual(
        characters_to_list(input, latin1),
        errorTuple("error", codes(97, 233), Type.list([int(300)])),
      );
    });

    it("encoding other than latin1, unicode or utf8", () => {
      const input = str("x");
      const encoding = Type.atom("utf16");
      const result = Type.atom("trapped");

      let args;

      Erlang_Unicode["characters_to_list_int/2"] = (...received) => {
        args = received;
        return result;
      };

      try {
        assert.strictEqual(characters_to_list(input, encoding), result);
        assert.deepStrictEqual(args, [input, encoding]);
      } finally {
        delete Erlang_Unicode["characters_to_list_int/2"];
      }
    });

    it("raises ArgumentError for input that isn't a list or a bitstring", () => {
      assertBoxedError(
        () => characters_to_list(Type.atom("foo"), utf8),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError for a non-binary bitstring", () => {
      assertBoxedError(
        () => characters_to_list(Type.bitstring([1, 0, 1]), utf8),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError for an improper list whose tail isn't a binary", () => {
      const input = Type.improperList([int(97), int(98)]);

      assertBoxedError(
        () => characters_to_list(input, utf8),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        characters_to_list(Type.atom("abc"), utf8);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        unicodeErrorFrame(
          "characters_to_list",
          Type.list([Type.atom("abc"), utf8]),
        ),
      ]);
    });
  });

  describe("characters_to_nfc_binary/1", () => {
    const fun = Erlang_Unicode["characters_to_nfc_binary/1"];

    const bytes = (...items) => Bitstring.fromBytes(items);
    const str = (text) => Type.bitstring(text);

    const errorTuple = (binary, rest) =>
      Type.tuple([Type.atom("error"), binary, rest]);

    it("normalizes combining characters to NFC", () => {
      const input = Type.bitstring("a\u030a");
      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("å"));
    });

    it("handles already normalized text", () => {
      const input = Type.bitstring("åäö");
      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("åäö"));
    });

    it("normalizes nested chardata", () => {
      const input = Type.list([
        Type.bitstring("abc.."),
        Type.list([Type.bitstring("a"), Type.integer(0x030a)]),
        Type.bitstring("a"),
        Type.list([Type.integer(0x0308)]),
        Type.bitstring("o"),
        Type.integer(0x0308),
      ]);

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("abc..åäö"));
    });

    it("handles empty binary", () => {
      const input = Type.bitstring("");
      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring(""));
    });

    it("handles empty list", () => {
      const input = Type.list();
      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring(""));
    });

    it("handles deeply nested lists", () => {
      const input = Type.list([
        Type.list([Type.list([Type.bitstring("a"), Type.integer(0x030a)])]),
      ]);

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("å"));
    });

    it("returns error tuple on invalid UTF-8 in binary", () => {
      const invalidBinary = Bitstring.fromBytes([255, 255]);
      const input = Type.list([Type.bitstring("abc"), invalidBinary]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("abc"),
        invalidBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("rejects overlong UTF-8 sequence in binary", () => {
      // Overlong encoding of NUL: 0xC0 0x80 (invalid)
      const invalidBinary = Bitstring.fromBytes([0xc0, 0x80]);

      const input = Type.list([Type.bitstring("a"), invalidBinary]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("a"),
        invalidBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("rejects UTF-16 surrogate range in binary", () => {
      // CESU-8 style encoding of U+D800: 0xED 0xA0 0x80 (invalid in UTF-8)
      const invalidBinary = Bitstring.fromBytes([0xed, 0xa0, 0x80]);

      const input = Type.list([Type.bitstring("a"), invalidBinary]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("a"),
        invalidBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("rejects code points above U+10FFFF in binary", () => {
      // Leader 0xF5 starts sequences above Unicode max (invalid)
      const invalidBinary = Bitstring.fromBytes([0xf5, 0x80, 0x80, 0x80]);

      const input = Type.list([Type.bitstring("a"), invalidBinary]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("a"),
        invalidBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("returns error tuple for truncated UTF-8 sequence", () => {
      // First two bytes of a 3-byte sequence (incomplete)
      const incompleteBinary = Bitstring.fromBytes([0xe4, 0xb8]);

      const input = Type.list([Type.bitstring("a"), incompleteBinary]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("a"),
        incompleteBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("handles multiple combining marks", () => {
      const input = Type.list([
        Type.bitstring("o"),
        Type.integer(0x0308), // Combining diaeresis
        Type.integer(0x0304), // Combining macron
      ]);

      const result = fun(input);

      // Normalized form combines these in canonical order
      assert.deepStrictEqual(result, Type.bitstring("ȫ"));
    });

    it("handles large input", () => {
      const largeInput = "abcdefghij".repeat(100);
      const input = Type.bitstring(largeInput);

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring(largeInput));
    });

    it("handles mixed ASCII and Unicode", () => {
      const input = Type.list([
        Type.bitstring("hello"),
        Type.bitstring(" "),
        Type.bitstring("a"),
        Type.integer(0x030a),
        Type.bitstring(" world"),
      ]);

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("hello å world"));
    });

    it("preserves non-combining characters", () => {
      const input = Type.list([
        Type.integer(0x3042), // Hiragana A
        Type.integer(0x3044), // Hiragana I
      ]);

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("あい"));
    });

    it("invalid binary followed by another element", () => {
      const input = Type.list([str("a"), bytes(255), str("b")]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(str("a"), Type.list([bytes(255), str("b")])),
      );
    });

    it("binary breaking in the middle, followed by another element", () => {
      const input = Type.list([str("a"), bytes(98, 255, 99), str("d")]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(str("ab"), Type.list([bytes(255, 99), str("d")])),
      );
    });

    it("invalid binary in the middle of a nested list", () => {
      const input = Type.list([
        Type.list([str("a"), bytes(255), str("c")]),
        str("b"),
      ]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(
          str("a"),
          Type.list([bytes(255), Type.list([str("c")]), str("b")]),
        ),
      );
    });

    it("invalid binary before an improper tail", () => {
      const input = Type.improperList([str("a"), bytes(255), str("b")]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(str("a"), Type.improperList([bytes(255), str("b")])),
      );
    });

    it("truncated UTF-8 sequence followed by another element", () => {
      const input = Type.list([str("a"), bytes(0xc3), str("b")]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(str("a"), Type.list([bytes(0xc3), str("b")])),
      );
    });

    it("UTF-8 sequence split across binaries", () => {
      const input = Type.list([bytes(0xc3), bytes(0xa9)]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(str(""), Type.list([bytes(0xc3), bytes(0xa9)])),
      );
    });

    it("surrogate code point after an invalid binary", () => {
      const input = Type.list([str("a"), bytes(255), Type.integer(0xd800)]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(str("a"), Type.list([bytes(255), Type.integer(0xd800)])),
      );
    });

    it("term that isn't chardata after an invalid binary", () => {
      const input = Type.list([str("a"), bytes(255), Type.atom("x")]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(str("a"), Type.list([bytes(255), Type.atom("x")])),
      );
    });

    it("binary breaking in the middle, not wrapped in a list", () => {
      const input = bytes(97, 255, 98);

      assertBoxedStrictEqual(fun(input), errorTuple(str("a"), bytes(255, 98)));
    });

    it("raises ArgumentError for a surrogate code point before an invalid binary", () => {
      const input = Type.list([Type.integer(0xd800), bytes(255)]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError when input is not a list or a bitstring", () => {
      assertBoxedError(
        () => fun(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError when input is a non-binary bitstring", () => {
      const input = Type.bitstring([1, 0, 1]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError when input list contains invalid types", () => {
      const input = Type.list([Type.float(123.45), Type.atom("abc")]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError on invalid code point before normalization", () => {
      const input = Type.list([Type.integer(97), Type.integer(0x110000)]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError on invalid code point after normalization", () => {
      const input = Type.list([
        Type.bitstring("a"),
        Type.integer(0x030a),
        Type.integer(0x110000),
      ]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        fun(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        unicodeErrorFrame(
          "characters_to_nfc_binary",
          Type.list([Type.atom("abc")]),
        ),
      ]);
    });

    it("error frame carries args and error_info for invalid codepoints", () => {
      const input = Type.list([Type.integer(99999999999)]);

      let caught;

      try {
        fun(input);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        unicodeErrorFrame("characters_to_nfc_binary", Type.list([input])),
      ]);
    });
  });

  describe("characters_to_nfc_list/1", () => {
    const fun = Erlang_Unicode["characters_to_nfc_list/1"];

    const bytes = (...items) => Bitstring.fromBytes(items);
    const int = (value) => Type.integer(value);
    const str = (text) => Type.bitstring(text);
    const codes = (...codePoints) => Type.list(codePoints.map(int));

    const errorTuple = (list, rest) =>
      Type.tuple([Type.atom("error"), list, rest]);

    it("normalizes combining characters to NFC", () => {
      const result = fun(Type.list([Type.integer(97), Type.integer(0x030a)]));
      const expected = Type.list([Type.integer(229)]); // å

      assert.deepStrictEqual(result, expected);
    });

    it("handles already normalized text", () => {
      const result = fun(Type.list([Type.integer(229)]));
      const expected = Type.list([Type.integer(229)]);

      assert.deepStrictEqual(result, expected);
    });

    it("keeps a surrogate code point", () => {
      const result = fun(
        Type.list([Type.bitstring("a"), Type.integer(0xd800)]),
      );
      const expected = Type.list([Type.integer(97), Type.integer(55296)]);

      assert.deepStrictEqual(result, expected);
    });

    it("keeps two surrogate halves apart", () => {
      const result = fun(
        Type.list([Type.integer(0xd83d), Type.integer(0xde00)]),
      );
      const expected = Type.list([Type.integer(55357), Type.integer(56832)]);

      assert.deepStrictEqual(result, expected);
    });

    it("keeps a surrogate between a character and a combining mark", () => {
      const result = fun(
        Type.list([
          Type.integer(101),
          Type.integer(0xd83d),
          Type.integer(0x0301),
        ]),
      );
      const expected = Type.list([
        Type.integer(101),
        Type.integer(55357),
        Type.integer(769),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("normalizes the text on both sides of a surrogate", () => {
      const result = fun(
        Type.list([
          Type.integer(101),
          Type.integer(0x0301),
          Type.integer(0xd83d),
          Type.integer(101),
          Type.integer(0x0301),
        ]),
      );
      const expected = Type.list([
        Type.integer(233),
        Type.integer(55357),
        Type.integer(233),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("keeps two surrogate halves apart before invalid UTF-8", () => {
      const invalidBinary = Bitstring.fromBytes([255]);

      const result = fun(
        Type.list([Type.integer(0xd83d), Type.integer(0xde00), invalidBinary]),
      );

      const expected = Type.tuple([
        Type.atom("error"),
        Type.list([Type.integer(55357), Type.integer(56832)]),
        invalidBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("normalizes nested chardata", () => {
      const result = fun(
        Type.list([
          Type.bitstring("abc..a"),
          Type.integer(0x030a), // combining ring above
          Type.list([Type.integer(97)]), // a
          Type.integer(0x0308), // combining diaeresis
          Type.bitstring("o"),
          Type.integer(0x0308), // combining diaeresis
        ]),
      );

      const expected = Type.list([
        Type.integer(97), // a
        Type.integer(98), // b
        Type.integer(99), // c
        Type.integer(46), // .
        Type.integer(46), // .
        Type.integer(229), // å (a + ring composed)
        Type.integer(228), // ä (a + diaeresis composed)
        Type.integer(246), // ö (o + diaeresis composed)
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("handles empty binary", () => {
      const result = fun(Type.bitstring(""));

      assert.deepStrictEqual(result, Type.list());
    });

    it("handles empty list", () => {
      const result = fun(Type.list());

      assert.deepStrictEqual(result, Type.list());
    });

    it("handles deeply nested lists", () => {
      const result = fun(
        Type.list([
          Type.list([Type.list([Type.integer(97), Type.integer(0x030a)])]),
        ]),
      );

      const expected = Type.list([Type.integer(229)]); // å

      assert.deepStrictEqual(result, expected);
    });

    it("handles multiple combining marks", () => {
      const result = fun(
        Type.list([
          Type.integer(111),
          Type.integer(0x0308),
          Type.integer(0x0304),
        ]),
      );

      // Normalized form combines these in canonical order
      const expected = Type.list([Type.integer(0x022b)]); // ȫ

      assert.deepStrictEqual(result, expected);
    });

    it("handles large input", () => {
      const largeInput = [];

      for (let i = 0; i < 100; i++) {
        largeInput.push(
          Type.integer(97), // a
          Type.integer(98), // b
          Type.integer(99), // c
          Type.integer(100), // d
          Type.integer(101), // e
          Type.integer(102), // f
          Type.integer(103), // g
          Type.integer(104), // h
          Type.integer(105), // i
          Type.integer(106), // j
        );
      }

      const result = fun(Type.list(largeInput));
      const expected = Type.list(largeInput);

      assert.deepStrictEqual(result, expected);
    });

    it("handles mixed ASCII and Unicode", () => {
      const result = fun(
        Type.list([
          Type.bitstring("hello"),
          Type.bitstring(" "),
          Type.list([Type.integer(97), Type.integer(0x030a)]), // [?a, 0x030A]
          Type.bitstring(" world"),
        ]),
      );

      const expected = Type.list([
        Type.integer(104), // h
        Type.integer(101), // e
        Type.integer(108), // l
        Type.integer(108), // l
        Type.integer(111), // o
        Type.integer(32), // space
        Type.integer(229), // å
        Type.integer(32), // space
        Type.integer(119), // w
        Type.integer(111), // o
        Type.integer(114), // r
        Type.integer(108), // l
        Type.integer(100), // d
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("preserves non-combining characters", () => {
      const result = fun(
        Type.list([Type.integer(0x3042), Type.integer(0x3044)]),
      );

      const expected = Type.list([Type.integer(0x3042), Type.integer(0x3044)]);

      assert.deepStrictEqual(result, expected);
    });

    it("returns error tuple on invalid UTF-8 in binary", () => {
      const invalidBinary = Bitstring.fromBytes([255, 255]);
      const input = Type.list([Type.bitstring("abc"), invalidBinary]);
      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.list([Type.integer(97), Type.integer(98), Type.integer(99)]),
        invalidBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("rejects overlong UTF-8 sequence in binary", () => {
      // Overlong encoding of NUL: 0xC0 0x80 (invalid)
      const invalidBinary = Bitstring.fromBytes([0xc0, 0x80]);
      const input = Type.list([Type.bitstring("a"), invalidBinary]);
      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.list([Type.integer(97)]),
        invalidBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("rejects UTF-16 surrogate range in binary", () => {
      // CESU-8 style encoding of U+D800: 0xED 0xA0 0x80 (invalid in UTF-8)
      const invalidBinary = Bitstring.fromBytes([0xed, 0xa0, 0x80]);

      const input = Type.list([Type.bitstring("a"), invalidBinary]);
      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.list([Type.integer(97)]),
        invalidBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("rejects code points above U+10FFFF in binary", () => {
      // Leader 0xF5 starts sequences above Unicode max (invalid)
      const invalidBinary = Bitstring.fromBytes([0xf5, 0x80, 0x80, 0x80]);

      const input = Type.list([Type.bitstring("a"), invalidBinary]);
      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.list([Type.integer(97)]),
        invalidBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("returns error tuple for truncated UTF-8 sequence", () => {
      // First two bytes of a 3-byte sequence (incomplete)
      const incompleteBinary = Bitstring.fromBytes([0xe4, 0xb8]);

      const input = Type.list([Type.bitstring("a"), incompleteBinary]);
      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.list([Type.integer(97)]),
        incompleteBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("returns error tuple for single invalid binary not wrapped in a list", () => {
      const input = Bitstring.fromBytes([255, 255]);
      const result = fun(input);

      const expectedRest = Bitstring.fromBytes([255, 255]);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.list(),
        expectedRest,
      ]);

      assertBoxedStrictEqual(result, expected);
    });

    it("invalid binary followed by another element", () => {
      const input = Type.list([str("a"), bytes(255), str("b")]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(codes(97), Type.list([bytes(255), str("b")])),
      );
    });

    it("invalid binary first, followed by a code point", () => {
      const input = Type.list([bytes(255), int(98)]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(codes(), Type.list([bytes(255), int(98)])),
      );
    });

    it("last binary breaking after valid text", () => {
      const input = Type.list([str("a"), bytes(98, 255)]);

      assertBoxedStrictEqual(fun(input), errorTuple(codes(97, 98), bytes(255)));
    });

    it("binary breaking in the middle, followed by another element", () => {
      const input = Type.list([str("a"), bytes(98, 255, 99), str("d")]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(codes(97, 98), Type.list([bytes(255, 99), str("d")])),
      );
    });

    it("invalid binary last in a nested list", () => {
      const input = Type.list([Type.list([str("a"), bytes(255)]), str("b")]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(codes(97), Type.list([bytes(255), str("b")])),
      );
    });

    it("invalid binary in the middle of a nested list", () => {
      const input = Type.list([
        Type.list([str("a"), bytes(255), str("c")]),
        str("b"),
      ]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(
          codes(97),
          Type.list([bytes(255), Type.list([str("c")]), str("b")]),
        ),
      );
    });

    it("invalid binary nested two lists deep", () => {
      const input = Type.list([
        Type.list([Type.list([str("a"), bytes(255)]), str("c")]),
        str("b"),
      ]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(
          codes(97),
          Type.list([bytes(255), Type.list([str("c")]), str("b")]),
        ),
      );
    });

    it("empty lists after an invalid binary", () => {
      const input = Type.list([
        Type.list([bytes(255), Type.list()]),
        Type.list(),
      ]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(
          codes(),
          Type.list([bytes(255), Type.list([Type.list()]), Type.list()]),
        ),
      );
    });

    it("invalid binary before an improper tail", () => {
      const input = Type.improperList([str("a"), bytes(255), str("b")]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(codes(97), Type.improperList([bytes(255), str("b")])),
      );
    });

    it("invalid binary as the improper tail of a nested list", () => {
      const input = Type.list([
        Type.improperList([str("a"), bytes(98, 255)]),
        str("c"),
      ]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(codes(97, 98), Type.list([bytes(255), str("c")])),
      );
    });

    it("code point as the improper tail of a nested list", () => {
      const input = Type.list([
        Type.improperList([int(97), int(98)]),
        str("c"),
      ]);

      assertBoxedStrictEqual(fun(input), codes(97, 98, 99));
    });

    it("code point as the improper tail of a nested list before an invalid binary", () => {
      const input = Type.list([
        Type.improperList([int(97), int(98)]),
        bytes(255),
      ]);

      assertBoxedStrictEqual(fun(input), errorTuple(codes(97, 98), bytes(255)));
    });

    it("truncated UTF-8 sequence followed by another element", () => {
      const input = Type.list([str("a"), bytes(0xc3), str("b")]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(codes(97), Type.list([bytes(0xc3), str("b")])),
      );
    });

    it("UTF-8 sequence split across binaries", () => {
      const input = Type.list([bytes(0xc3), bytes(0xa9)]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(codes(), Type.list([bytes(0xc3), bytes(0xa9)])),
      );
    });

    it("term that isn't chardata after an invalid binary", () => {
      const input = Type.list([str("a"), bytes(255), Type.atom("x")]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(codes(97), Type.list([bytes(255), Type.atom("x")])),
      );
    });

    it("text normalized across elements before an invalid binary", () => {
      const input = Type.list([str("e"), int(0x0301), bytes(255), str("b")]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(codes(233), Type.list([bytes(255), str("b")])),
      );
    });

    it("binary breaking in the middle, not wrapped in a list", () => {
      const input = bytes(97, 255, 98);

      assertBoxedStrictEqual(fun(input), errorTuple(codes(97), bytes(255, 98)));
    });

    it("deeply nested invalid binary followed by another element", () => {
      let deep = bytes(255);

      for (let i = 0; i < 100_000; ++i) {
        deep = Type.list([deep]);
      }

      assertBoxedStrictEqual(
        fun(Type.list([deep, str("b")])),
        errorTuple(codes(), Type.list([bytes(255), str("b")])),
      );
    });

    it("raises ArgumentError when input is not a list or a bitstring", () => {
      assertBoxedError(
        () => fun(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError when input is a non-binary bitstring", () => {
      const input = Type.bitstring([1, 0, 1]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError when input list contains invalid types", () => {
      const input = Type.list([Type.float(123.45), Type.atom("abc")]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError on invalid code point before normalization", () => {
      const input = Type.list([Type.integer(97), Type.integer(0x110000)]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError on invalid code point after normalization", () => {
      const input = Type.list([
        Type.list([Type.integer(97), Type.integer(0x030a)]),
        Type.integer(0x110000),
      ]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    // Chardata admits a binary as the tail of an improper list, so a list that
    // ends in one is read, not turned down.
    it("reads an improper list whose tail is a binary", () => {
      const input = Type.improperList([Type.integer(97), Type.bitstring("b")]);

      assert.deepStrictEqual(fun(input), Type.charlist("ab"));
    });

    it("raises ArgumentError on negative integer code point", () => {
      const input = Type.list([Type.integer(-1)]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError for an improper list whose tail is not a binary", () => {
      const input = Type.improperList([Type.integer(97), Type.integer(98)]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        fun(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        unicodeErrorFrame(
          "characters_to_nfc_list",
          Type.list([Type.atom("abc")]),
        ),
      ]);
    });
  });

  describe("characters_to_nfd_binary/1", () => {
    const fun = Erlang_Unicode["characters_to_nfd_binary/1"];

    const bytes = (...items) => Bitstring.fromBytes(items);
    const str = (text) => Type.bitstring(text);

    const errorTuple = (binary, rest) =>
      Type.tuple([Type.atom("error"), binary, rest]);

    it("decomposes combining characters to NFD", () => {
      const input = Type.bitstring("å");
      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("a\u030a"));
    });

    it("handles already decomposed text", () => {
      const input = Type.bitstring("a\u030a");
      const result = fun(input);

      assert.deepStrictEqual(result, input);
    });

    it("decomposes nested chardata", () => {
      const input = Type.list([
        Type.bitstring("abc.."),
        Type.list([Type.bitstring("a"), Type.integer(0x030a)]),
        Type.bitstring("a"),
        Type.list([Type.integer(0x0308)]),
        Type.bitstring("o"),
        Type.integer(0x0308),
      ]);

      const result = fun(input);

      assert.deepStrictEqual(
        result,
        Type.bitstring("abc..a\u030aa\u0308o\u0308"),
      );
    });

    it("handles empty binary", () => {
      const input = Type.bitstring("");
      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring(""));
    });

    it("handles empty list", () => {
      const input = Type.list();
      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring(""));
    });

    it("handles deeply nested lists", () => {
      const input = Type.list([
        Type.list([Type.list([Type.bitstring("a"), Type.integer(0x030a)])]),
      ]);

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("a\u030a"));
    });

    it("handles multiple combining marks", () => {
      const input = Type.list([
        Type.bitstring("o"),
        Type.integer(0x0308), // Combining diaeresis
        Type.integer(0x0304), // Combining macron
      ]);

      const result = fun(input);

      // NFD preserves combining marks in canonical order
      assert.deepStrictEqual(result, Type.bitstring("o\u0308\u0304"));
    });

    it("handles large input", () => {
      const largeInput = "abcdefghij".repeat(100);
      const input = Type.bitstring(largeInput);

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring(largeInput));
    });

    it("handles mixed ASCII and Unicode", () => {
      const input = Type.list([
        Type.bitstring("hello"),
        Type.bitstring("  "),
        Type.bitstring("å"),
        Type.bitstring("  world"),
      ]);

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("hello  a\u030a  world"));
    });

    it("preserves non-combining characters", () => {
      const input = Type.list([
        Type.integer(0x3042), // Hiragana A
        Type.integer(0x3044), // Hiragana I
      ]);

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("あい"));
    });

    it("returns error tuple on invalid UTF-8 in binary", () => {
      const invalidBinary = Bitstring.fromBytes([255, 255]);
      const input = Type.list([Type.bitstring("abc"), invalidBinary]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("abc"),
        invalidBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("rejects overlong UTF-8 sequence in binary", () => {
      // Overlong encoding of NUL: 0xC0 0x80 (invalid)
      const invalidBinary = Bitstring.fromBytes([0xc0, 0x80]);

      const input = Type.list([Type.bitstring("a"), invalidBinary]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("a"),
        invalidBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("rejects UTF-16 surrogate range in binary", () => {
      // CESU-8 style encoding of U+D800: 0xED 0xA0 0x80 (invalid in UTF-8)
      const invalidBinary = Bitstring.fromBytes([0xed, 0xa0, 0x80]);

      const input = Type.list([Type.bitstring("a"), invalidBinary]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("a"),
        invalidBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("rejects code points above U+10FFFF in binary", () => {
      // Leader 0xF5 starts sequences above Unicode max (invalid)
      const invalidBinary = Bitstring.fromBytes([0xf5, 0x80, 0x80, 0x80]);

      const input = Type.list([Type.bitstring("a"), invalidBinary]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("a"),
        invalidBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("returns error tuple for truncated UTF-8 sequence", () => {
      // First two bytes of a 3-byte sequence (incomplete)
      const incompleteBinary = Bitstring.fromBytes([0xe4, 0xb8]);
      const input = Type.list([Type.bitstring("a"), incompleteBinary]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("a"),
        incompleteBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("invalid binary followed by another element", () => {
      const input = Type.list([str("a"), bytes(255), str("b")]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(str("a"), Type.list([bytes(255), str("b")])),
      );
    });

    it("invalid binary in the middle of a nested list", () => {
      const input = Type.list([
        Type.list([str("a"), bytes(255), str("c")]),
        str("b"),
      ]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(
          str("a"),
          Type.list([bytes(255), Type.list([str("c")]), str("b")]),
        ),
      );
    });

    it("text normalized to NFD before an invalid binary", () => {
      const input = Type.list([str("å"), bytes(255), str("b")]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(str("a\u030a"), Type.list([bytes(255), str("b")])),
      );
    });

    it("raises ArgumentError when input is not a list or a bitstring", () => {
      assertBoxedError(
        () => fun(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError when input is a non-binary bitstring", () => {
      const input = Type.bitstring([1, 0, 1]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError when input list contains invalid types", () => {
      const input = Type.list([Type.float(123.45), Type.atom("abc")]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError on invalid code point", () => {
      const input = Type.list([Type.integer(97), Type.integer(0x110000)]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError on invalid code point after normalization", () => {
      const input = Type.list([
        Type.bitstring("a"),
        Type.integer(0x030a),
        Type.integer(0x110000),
      ]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        fun(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        unicodeErrorFrame(
          "characters_to_nfd_binary",
          Type.list([Type.atom("abc")]),
        ),
      ]);
    });
  });

  describe("characters_to_nfkc_binary/1", () => {
    const fun = Erlang_Unicode["characters_to_nfkc_binary/1"];

    const bytes = (...items) => Bitstring.fromBytes(items);
    const str = (text) => Type.bitstring(text);

    const errorTuple = (binary, rest) =>
      Type.tuple([Type.atom("error"), binary, rest]);

    it("normalizes combining characters to NFKC", () => {
      const input = Type.bitstring("a\u030a");
      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("å"));
    });

    it("handles already normalized text", () => {
      const input = Type.bitstring("åäö");
      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("åäö"));
    });

    it("normalizes nested chardata", () => {
      const input = Type.list([
        Type.bitstring("abc.."),
        Type.list([Type.bitstring("a"), Type.integer(0x030a)]),
        Type.bitstring("a"),
        Type.list([Type.integer(0x0308)]),
        Type.bitstring("o"),
        Type.integer(0x0308),
      ]);

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("abc..åäö"));
    });

    it("handles empty binary", () => {
      const input = Type.bitstring("");
      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring(""));
    });

    it("handles empty list", () => {
      const input = Type.list();
      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring(""));
    });

    it("handles deeply nested lists", () => {
      const input = Type.list([
        Type.list([Type.list([Type.bitstring("a"), Type.integer(0x030a)])]),
      ]);

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("å"));
    });

    it("handles multiple combining marks", () => {
      const input = Type.list([
        Type.bitstring("o"),
        Type.integer(0x0308), // Combining diaeresis
        Type.integer(0x0304), // Combining macron
      ]);

      const result = fun(input);

      // Normalized form combines these in canonical order
      assert.deepStrictEqual(result, Type.bitstring("ȫ"));
    });

    it("handles large input", () => {
      const largeInput = "abcdefghij".repeat(100);
      const input = Type.bitstring(largeInput);

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring(largeInput));
    });

    it("handles mixed ASCII and Unicode", () => {
      const input = Type.list([
        Type.bitstring("hello"),
        Type.bitstring(" "),
        Type.bitstring("a"),
        Type.integer(0x030a),
        Type.bitstring(" world"),
      ]);

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("hello å world"));
    });

    it("preserves non-combining characters", () => {
      const input = Type.list([
        Type.integer(0x3042), // Hiragana A
        Type.integer(0x3044), // Hiragana I
      ]);

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("あい"));
    });

    it("normalizes compatibility characters", () => {
      // NFKC normalizes compatibility characters like ℌ (U+210C) to H (U+0048)
      const input = Type.bitstring("\u210C"); // ℌ SCRIPT CAPITAL H

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("H"));
    });

    it("normalizes ligatures", () => {
      // NFKC normalizes ligatures like ﬁ (U+FB01) to fi (U+0066 U+0069)
      const input = Type.bitstring("\uFB01"); // ﬁ LATIN SMALL LIGATURE FI

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("fi"));
    });

    it("normalizes width variants", () => {
      // NFKC normalizes fullwidth forms like Ａ (U+FF21) to A (U+0041)
      const input = Type.bitstring("\uFF21"); // Ａ FULLWIDTH LATIN CAPITAL LETTER A

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("A"));
    });

    it("normalizes fullwidth numbers", () => {
      // NFKC normalizes fullwidth digits to ASCII: ３２ (U+FF13, U+FF12) -> 32
      const input = Type.list([
        Type.integer(0xff13), // ３ FULLWIDTH DIGIT THREE
        Type.integer(0xff12), // ２ FULLWIDTH DIGIT TWO
      ]);

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("32"));
    });

    it("returns error tuple on invalid UTF-8 in binary", () => {
      const invalidBinary = Bitstring.fromBytes([255, 255]);
      const input = Type.list([Type.bitstring("abc"), invalidBinary]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("abc"),
        invalidBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("rejects overlong UTF-8 sequence in binary", () => {
      // Overlong encoding of NUL: 0xC0 0x80 (invalid)
      const invalidBinary = Bitstring.fromBytes([0xc0, 0x80]);

      const input = Type.list([Type.bitstring("a"), invalidBinary]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("a"),
        invalidBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("rejects UTF-16 surrogate range in binary", () => {
      // CESU-8 style encoding of U+D800: 0xED 0xA0 0x80 (invalid in UTF-8)
      const invalidBinary = Bitstring.fromBytes([0xed, 0xa0, 0x80]);

      const input = Type.list([Type.bitstring("a"), invalidBinary]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("a"),
        invalidBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("rejects code points above U+10FFFF in binary", () => {
      // Leader 0xF5 starts sequences above Unicode max (invalid)
      const invalidBinary = Bitstring.fromBytes([0xf5, 0x80, 0x80, 0x80]);

      const input = Type.list([Type.bitstring("a"), invalidBinary]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("a"),
        invalidBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("returns error tuple for truncated UTF-8 sequence", () => {
      // First two bytes of a 3-byte sequence (incomplete)
      const incompleteBinary = Bitstring.fromBytes([0xe4, 0xb8]);

      const input = Type.list([Type.bitstring("a"), incompleteBinary]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("a"),
        incompleteBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("returns error tuple for single invalid binary not wrapped in a list", () => {
      const input = Bitstring.fromBytes([255, 255]);

      const result = fun(input);

      const expectedRest = Bitstring.fromBytes([255, 255]);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring(""),
        expectedRest,
      ]);

      assertBoxedStrictEqual(result, expected);
    });

    it("invalid binary followed by another element", () => {
      const input = Type.list([str("a"), bytes(255), str("b")]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(str("a"), Type.list([bytes(255), str("b")])),
      );
    });

    it("invalid binary in the middle of a nested list", () => {
      const input = Type.list([
        Type.list([str("a"), bytes(255), str("c")]),
        str("b"),
      ]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(
          str("a"),
          Type.list([bytes(255), Type.list([str("c")]), str("b")]),
        ),
      );
    });

    it("text normalized to NFKC before an invalid binary", () => {
      const input = Type.list([str("ﬁ"), bytes(255), str("b")]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(str("fi"), Type.list([bytes(255), str("b")])),
      );
    });

    it("raises ArgumentError when input is not a list or a bitstring", () => {
      assertBoxedError(
        () => fun(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError when input is a non-binary bitstring", () => {
      const input = Type.bitstring([1, 0, 1]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError when input list contains invalid types", () => {
      const input = Type.list([Type.float(123.45), Type.atom("abc")]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError on negative integer code point", () => {
      const input = Type.list([Type.integer(-1)]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError on invalid code point before normalization", () => {
      const input = Type.list([Type.integer(97), Type.integer(0x110000)]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError on invalid code point after normalization", () => {
      const input = Type.list([
        Type.bitstring("a"),
        Type.integer(0x030a),
        Type.integer(0x110000),
      ]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        fun(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        unicodeErrorFrame(
          "characters_to_nfkc_binary",
          Type.list([Type.atom("abc")]),
        ),
      ]);
    });
  });

  describe("characters_to_nfkd_binary/1", () => {
    const fun = Erlang_Unicode["characters_to_nfkd_binary/1"];

    const bytes = (...items) => Bitstring.fromBytes(items);
    const str = (text) => Type.bitstring(text);

    const errorTuple = (binary, rest) =>
      Type.tuple([Type.atom("error"), binary, rest]);

    it("normalizes combining characters to NFKD", () => {
      // Input: "a" + combining ring above (decomposed form)
      // NFKD: keeps it as decomposed
      const input = Type.bitstring("a\u030a");

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("a\u030a"));
    });

    it("decomposes already normalized precomposed characters", () => {
      // Input: precomposed "å" (U+00E5)
      // NFKD: decomposes to "a" + combining ring above (U+0061 + U+030A)
      const input = Type.bitstring("å");

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("a\u030a"));
    });

    it("normalizes nested chardata", () => {
      const input = Type.list([
        Type.bitstring("abc.."),
        Type.list([Type.bitstring("a"), Type.integer(0x030a)]),
        Type.bitstring("a"),
        Type.list([Type.integer(0x0308)]),
        Type.bitstring("o"),
        Type.integer(0x0308),
      ]);

      const result = fun(input);

      // Expected: "abc.." + "a\u030a" + "a\u0308" + "o\u0308"
      assert.deepStrictEqual(
        result,
        Type.bitstring("abc..a\u030aa\u0308o\u0308"),
      );
    });

    it("handles empty binary", () => {
      const input = Type.bitstring("");
      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring(""));
    });

    it("handles empty list", () => {
      const input = Type.list();
      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring(""));
    });

    it("handles deeply nested lists", () => {
      const input = Type.list([
        Type.list([Type.list([Type.bitstring("a"), Type.integer(0x030a)])]),
      ]);

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("a\u030a"));
    });

    it("handles multiple combining marks", () => {
      const input = Type.list([
        Type.bitstring("o"),
        Type.integer(0x0308), // Combining diaeresis
        Type.integer(0x0304), // Combining macron
      ]);

      const result = fun(input);

      // NFKD keeps combining marks as-is
      assert.deepStrictEqual(result, Type.bitstring("o\u0308\u0304"));
    });

    it("handles large input", () => {
      const largeInput = "abcdefghij".repeat(100);
      const input = Type.bitstring(largeInput);

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring(largeInput));
    });

    it("handles mixed ASCII and Unicode", () => {
      const input = Type.list([
        Type.bitstring("hello"),
        Type.bitstring(" "),
        Type.bitstring("a"),
        Type.integer(0x030a),
        Type.bitstring(" world"),
      ]);

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("hello a\u030a world"));
    });

    it("preserves non-combining characters", () => {
      const input = Type.list([
        Type.integer(0x3042), // Hiragana A
        Type.integer(0x3044), // Hiragana I
      ]);

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("あい"));
    });

    it("normalizes compatibility characters", () => {
      // NFKD normalizes compatibility characters like ℌ (U+210C) to H (U+0048)
      const input = Type.bitstring("\u210C"); // ℌ DOUBLE-STRUCK CAPITAL H

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("H"));
    });

    it("normalizes ligatures", () => {
      // NFKD normalizes ligatures like ﬁ (U+FB01) to fi (U+0066 U+0069)
      const input = Type.bitstring("\uFB01"); // ﬁ LATIN SMALL LIGATURE FI

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("fi"));
    });

    it("normalizes width variants", () => {
      // NFKD normalizes fullwidth forms like Ａ (U+FF21) to A (U+0041)
      const input = Type.bitstring("\uFF21"); // Ａ FULLWIDTH LATIN CAPITAL LETTER A

      const result = fun(input);

      assert.deepStrictEqual(result, Type.bitstring("A"));
    });

    it("returns error tuple on invalid UTF-8 in binary", () => {
      const invalidBinary = Bitstring.fromBytes([255, 255]);
      const input = Type.list([Type.bitstring("abc"), invalidBinary]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("abc"),
        invalidBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("normalizes prefix in error tuple", () => {
      // Prefix contains precomposed "å" (U+00E5) which should be normalized to "a" + U+030A
      const invalidBinary = Bitstring.fromBytes([255, 255]);
      const input = Type.list([Type.bitstring("å"), invalidBinary]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("a\u030a"),
        invalidBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("rejects overlong encoding (2-byte for ASCII)", () => {
      // Overlong encoding: 'A' (U+0041) encoded as 2 bytes: 0xC1 0x81
      const invalidBinary = Bitstring.fromBytes([0xc1, 0x81]);
      const input = Type.list([Type.bitstring("abc"), invalidBinary]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("abc"),
        invalidBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("rejects overlong encoding (3-byte for 2-byte range)", () => {
      // Overlong encoding: U+007F encoded as 3 bytes: 0xE0 0x81 0xBF
      const invalidBinary = Bitstring.fromBytes([0xe0, 0x81, 0xbf]);
      const input = Type.list([Type.bitstring("test"), invalidBinary]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("test"),
        invalidBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("rejects UTF-16 surrogate (high surrogate)", () => {
      // UTF-16 high surrogate: U+D800 encoded as 0xED 0xA0 0x80
      const invalidBinary = Bitstring.fromBytes([0xed, 0xa0, 0x80]);
      const input = Type.list([Type.bitstring("hello"), invalidBinary]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("hello"),
        invalidBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("rejects UTF-16 surrogate (low surrogate)", () => {
      // UTF-16 low surrogate: U+DFFF encoded as 0xED 0xBF 0xBF
      const invalidBinary = Bitstring.fromBytes([0xed, 0xbf, 0xbf]);
      const input = Type.list([Type.bitstring("world"), invalidBinary]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("world"),
        invalidBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("rejects code point above U+10FFFF", () => {
      // U+110000 encoded as 4 bytes: 0xF4 0x90 0x80 0x80
      const invalidBinary = Bitstring.fromBytes([0xf4, 0x90, 0x80, 0x80]);
      const input = Type.list([Type.bitstring("xyz"), invalidBinary]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("xyz"),
        invalidBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("rejects 4-byte overlong encoding", () => {
      // Overlong encoding: U+FFFF encoded as 4 bytes: 0xF0 0x8F 0xBF 0xBF
      const invalidBinary = Bitstring.fromBytes([0xf0, 0x8f, 0xbf, 0xbf]);
      const input = Type.list([Type.bitstring("pre"), invalidBinary]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("pre"),
        invalidBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("returns error tuple for truncated UTF-8 sequence", () => {
      // Truncated UTF-8: start of a 2-byte sequence without continuation
      const truncatedBinary = Bitstring.fromBytes([0xc3]);
      const input = Type.list([Type.bitstring("test"), truncatedBinary]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("test"),
        truncatedBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("rejects standalone continuation byte", () => {
      // Continuation byte (10xxxxxx) at start of sequence is invalid
      const invalidBinary = Bitstring.fromBytes([0x80]);
      const input = Type.list([Type.bitstring("valid"), invalidBinary]);

      const result = fun(input);

      const expected = Type.tuple([
        Type.atom("error"),
        Type.bitstring("valid"),
        invalidBinary,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("invalid binary followed by another element", () => {
      const input = Type.list([str("a"), bytes(255), str("b")]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(str("a"), Type.list([bytes(255), str("b")])),
      );
    });

    it("invalid binary in the middle of a nested list", () => {
      const input = Type.list([
        Type.list([str("a"), bytes(255), str("c")]),
        str("b"),
      ]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(
          str("a"),
          Type.list([bytes(255), Type.list([str("c")]), str("b")]),
        ),
      );
    });

    it("text normalized to NFKD before an invalid binary", () => {
      const input = Type.list([str("ﬁ"), bytes(255), str("b")]);

      assertBoxedStrictEqual(
        fun(input),
        errorTuple(str("fi"), Type.list([bytes(255), str("b")])),
      );
    });

    it("raises ArgumentError when input is not a list or a bitstring", () => {
      assertBoxedError(
        () => fun(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError when input is a non-binary bitstring", () => {
      const input = Type.bitstring([1, 0, 1]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError when input is a single integer", () => {
      assertBoxedError(
        () => fun(Type.integer(65)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError when input list contains invalid types", () => {
      const input = Type.list([Type.float(123.45), Type.atom("abc")]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError on invalid code point before normalization", () => {
      const input = Type.list([Type.integer(97), Type.integer(0x110000)]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("raises ArgumentError on invalid code point after normalization", () => {
      const input = Type.list([
        Type.bitstring("a"),
        Type.integer(0x030a),
        Type.integer(0x110000),
      ]);

      assertBoxedError(
        () => fun(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not valid character data (an iodata term)"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        fun(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        unicodeErrorFrame(
          "characters_to_nfkd_binary",
          Type.list([Type.atom("abc")]),
        ),
      ]);
    });
  });
});
