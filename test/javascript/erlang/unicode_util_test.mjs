"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedStrictEqual,
  buildFunctionClauseErrorMsg,
  DEEP_NESTING,
  deepCharDataFixture,
  deepTermFixture,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import Erlang_Lists from "../../../assets/js/erlang/lists.mjs";
import Erlang_Unicode_Util from "../../../assets/js/erlang/unicode_util.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/unicode_util_test.exs
// Always update both together.

// Nests a code point 97 in improper lists that each have a binary "b" as the tail.
function deepImproperListFixture() {
  return nest(Type.list([Type.integer(97)]), (term) =>
    Type.improperList([term, Type.bitstring("b")]),
  );
}

function nest(leaf, wrap) {
  let term = leaf;

  for (let i = 0; i < DEEP_NESTING; ++i) {
    term = wrap(term);
  }

  return term;
}

describe("Erlang_Unicode_Util", () => {
  describe("cp/1", () => {
    const cp = Erlang_Unicode_Util["cp/1"];

    describe("with binary input", () => {
      it("returns empty list for empty binary", () => {
        const input = Type.bitstring("");
        const result = cp(input);

        assertBoxedStrictEqual(result, Type.list());
      });

      it("extracts first codepoint from single character", () => {
        const input = Type.bitstring("a");
        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.improperList([Type.integer(97), Type.bitstring("")]),
        );
      });

      it("extracts first codepoint from multi-character string", () => {
        const input = Type.bitstring("hello");
        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.improperList([Type.integer(104), Type.bitstring("ello")]),
        );
      });

      it("handles UTF-8 character (German ß)", () => {
        const input = Type.bitstring("ßtest");
        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.improperList([Type.integer(223), Type.bitstring("test")]),
        );
      });

      it("handles emoji (outside BMP)", () => {
        const input = Type.bitstring("😀test");
        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.improperList([Type.integer(128_512), Type.bitstring("test")]),
        );
      });

      // Client-only, Elixir can't build a string holding a lone surrogate
      it("takes a lone surrogate as U+FFFD", () => {
        const result = cp(Type.bitstring("\uD83Da"));

        assert.deepStrictEqual(
          result,
          Type.improperList([Type.integer(65533), Type.bitstring("a")]),
        );
      });

      it("returns error tuple for invalid UTF-8", () => {
        const input = Bitstring.fromBytes([255, 255]);
        const result = cp(input);

        assertBoxedStrictEqual(result, Type.tuple([Type.atom("error"), input]));
      });

      it("returns error tuple for surrogate pair", () => {
        // Create invalid UTF-8 with surrogate pair codepoint
        const input = Bitstring.fromBytes([0xed, 0xa0, 0x80]);

        const result = cp(input);

        assertBoxedStrictEqual(result, Type.tuple([Type.atom("error"), input]));
      });

      // A binary built from JS text with a lone surrogate holds U+FFFD in its bytes
      it("reads the replacement character from text with a lone surrogate", () => {
        const result = cp(Type.bitstring("\uD800a"));

        assertBoxedStrictEqual(
          result,
          Type.improperList([Type.integer(65_533), Type.bitstring("a")]),
        );
      });

      it("reads the code point at the front of an invalid binary", () => {
        const result = cp(Bitstring.fromBytes([97, 98, 255]));

        assertBoxedStrictEqual(
          result,
          Type.improperList([Type.integer(97), Bitstring.fromBytes([98, 255])]),
        );

        assertBoxedStrictEqual(
          cp(Type.listTail(result)),
          Type.improperList([Type.integer(98), Bitstring.fromBytes([255])]),
        );
      });
    });

    describe("with list of integers", () => {
      it("returns empty list for empty list", () => {
        const input = Type.list();
        const result = cp(input);

        assertBoxedStrictEqual(result, Type.list());
      });

      it("extracts single integer", () => {
        const input = Type.list([Type.integer(97)]);
        const result = cp(input);

        assertBoxedStrictEqual(result, Type.list([Type.integer(97)]));
      });

      it("extracts first integer from list", () => {
        const input = Type.list([
          Type.integer(104),
          Type.integer(101),
          Type.integer(108),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.list([Type.integer(104), Type.integer(101), Type.integer(108)]),
        );
      });

      it("handles zero codepoint", () => {
        const input = Type.list([Type.integer(0)]);
        const result = cp(input);

        assertBoxedStrictEqual(result, Type.list([Type.integer(0)]));
      });

      it("handles maximum valid codepoint", () => {
        const input = Type.list([Type.integer(0x10ffff)]);
        const result = cp(input);

        assertBoxedStrictEqual(result, Type.list([Type.integer(0x10ffff)]));
      });

      it("does not validate surrogate pair codepoint in list", () => {
        // Erlang does not validate surrogate pairs in integer lists
        const input = Type.list([Type.integer(55296)]);

        const result = cp(input);

        assertBoxedStrictEqual(result, Type.list([Type.integer(55296)]));
      });

      it("raises FunctionClauseError for negative integer", () => {
        const input = Type.list([Type.integer(-1)]);

        assertBoxedError(
          () => cp(input),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(":unicode_util.cp/1", [Type.integer(-1)]),
        );
      });

      it("raises FunctionClauseError for integer above maximum", () => {
        const input = Type.list([Type.integer(0x110000)]);

        assertBoxedError(
          () => cp(input),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(":unicode_util.cp/1", [
            Type.integer(0x110000),
          ]),
        );
      });
    });

    describe("with list starting with binary", () => {
      it("extracts codepoint from single character binary", () => {
        const input = Type.list([Type.bitstring("a"), Type.integer(98)]);
        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.list([Type.integer(97), Type.bitstring(""), Type.integer(98)]),
        );
      });

      it("extracts codepoint from multi-character binary", () => {
        const input = Type.list([Type.bitstring("hello"), Type.integer(97)]);
        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.list([
            Type.integer(104),
            Type.bitstring("ello"),
            Type.integer(97),
          ]),
        );
      });

      it("handles binary alone in list", () => {
        const input = Type.list([Type.bitstring("test")]);
        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.improperList([Type.integer(116), Type.bitstring("est")]),
        );
      });

      it("skips empty binary and processes next element", () => {
        const input = Type.list([Type.bitstring(""), Type.integer(97)]);
        const result = cp(input);

        assertBoxedStrictEqual(result, Type.list([Type.integer(97)]));
      });

      it("handles multiple empty binaries", () => {
        const input = Type.list([
          Type.bitstring(""),
          Type.bitstring(""),
          Type.integer(97),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(result, Type.list([Type.integer(97)]));
      });

      it("returns error tuple for invalid UTF-8 in binary", () => {
        const invalidBinary = Bitstring.fromBytes([255, 255]);
        const input = Type.list([invalidBinary]);
        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.atom("error"), invalidBinary]),
        );
      });

      it("raises FunctionClauseError for non-byte-aligned bitstring", () => {
        const bitstring = Type.bitstring([1, 0, 1]);
        const input = Type.list([bitstring]);

        assertBoxedError(
          () => cp(input),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(":unicode_util.cp/1", [bitstring]),
        );
      });
    });

    describe("with nested list", () => {
      it("extracts from single nested integer", () => {
        const input = Type.list([Type.list([Type.integer(97)])]);
        const result = cp(input);

        assertBoxedStrictEqual(result, Type.list([Type.integer(97)]));
      });

      it("extracts from nested list with multiple integers", () => {
        const input = Type.list([
          Type.list([Type.integer(104), Type.integer(101)]),
          Type.integer(108),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.list([Type.integer(104), Type.integer(101), Type.integer(108)]),
        );
      });

      it("extracts from nested list with binary", () => {
        const input = Type.list([
          Type.list([Type.bitstring("ab")]),
          Type.integer(99),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.list([Type.integer(97), Type.bitstring("b"), Type.integer(99)]),
        );
      });

      it("skips empty nested list", () => {
        const input = Type.list([Type.list(), Type.integer(97)]);
        const result = cp(input);

        assertBoxedStrictEqual(result, Type.list([Type.integer(97)]));
      });

      it("handles deeply nested list", () => {
        const input = Type.list([Type.list([Type.list([Type.integer(97)])])]);
        const result = cp(input);

        assertBoxedStrictEqual(result, Type.list([Type.integer(97)]));
      });

      it("returns empty list for nested empty lists", () => {
        const input = Type.list([Type.list(), Type.list()]);
        const result = cp(input);

        assertBoxedStrictEqual(result, Type.list());
      });

      it("flattens nested lists followed by a binary", () => {
        const input = Type.list([
          Type.list([Type.integer(97)]),
          Type.list([Type.integer(98)]),
          Type.bitstring("c"),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.improperList([
            Type.integer(97),
            Type.integer(98),
            Type.bitstring("c"),
          ]),
        );
      });

      it("flattens a nested list followed by a nested improper list", () => {
        const input = Type.list([
          Type.list([Type.integer(97)]),
          Type.improperList([Type.integer(98), Type.bitstring("c")]),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.improperList([
            Type.integer(97),
            Type.integer(98),
            Type.bitstring("c"),
          ]),
        );
      });

      it("flattens a doubly nested list followed by a binary", () => {
        const input = Type.list([
          Type.list([Type.integer(97), Type.list([Type.integer(98)])]),
          Type.bitstring("c"),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.improperList([
            Type.integer(97),
            Type.integer(98),
            Type.bitstring("c"),
          ]),
        );
      });

      it("flattens nested lists of several integers followed by a binary", () => {
        const input = Type.list([
          Type.list([Type.integer(97), Type.integer(98)]),
          Type.list([Type.integer(99)]),
          Type.bitstring("d"),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.improperList([
            Type.integer(97),
            Type.integer(98),
            Type.integer(99),
            Type.bitstring("d"),
          ]),
        );
      });

      it("flattens a nested list followed by a code point and a binary", () => {
        const input = Type.list([
          Type.list([Type.integer(97)]),
          Type.integer(98),
          Type.bitstring("c"),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.improperList([
            Type.integer(97),
            Type.integer(98),
            Type.bitstring("c"),
          ]),
        );
      });

      it("flattens a nested list followed by a list of a code point and a binary", () => {
        const input = Type.list([
          Type.list([Type.integer(97)]),
          Type.list([Type.integer(98), Type.bitstring("c")]),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.improperList([
            Type.integer(97),
            Type.integer(98),
            Type.bitstring("c"),
          ]),
        );
      });

      it("reads a binary after an empty nested list", () => {
        const input = Type.list([Type.list(), Type.bitstring("a")]);
        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.improperList([Type.integer(97), Type.bitstring("")]),
        );
      });

      it("handles a deeply nested list", () => {
        const result = cp(
          deepTermFixture("list", {leaf: Type.list([Type.integer(97)])}),
        );

        assertBoxedStrictEqual(result, Type.list([Type.integer(97)]));
      });

      it("handles a deeply nested list with code points around each level", () => {
        const input = Type.list([
          deepCharDataFixture({leaf: Type.integer(97)}),
          Type.integer(98),
        ]);

        // The server leaves some of the rest nested, so it's flattened here
        const result = Erlang_Lists["flatten/1"](cp(input));

        const expected = Type.list([
          ...Array(DEEP_NESTING).fill(Type.integer(1)),
          Type.integer(97),
          ...Array(DEEP_NESTING).fill(Type.integer(2)),
          Type.integer(98),
        ]);

        assert.isTrue(Interpreter.isStrictlyEqual(result, expected));
      });

      it("handles a deeply nested list with a binary after each level", () => {
        const input = nest(Type.bitstring("a"), (term) =>
          Type.list([term, Type.bitstring("b")]),
        );

        const result = cp(input);

        const expected = Type.list([
          Type.integer(97),
          Type.bitstring(""),
          ...Array(DEEP_NESTING - 1).fill(Type.list([Type.bitstring("b")])),
          Type.bitstring("b"),
        ]);

        assert.isTrue(Interpreter.isStrictlyEqual(result, expected));
      });

      it("handles a deeply nested improper list", () => {
        const result = cp(deepImproperListFixture());

        const expected = Type.improperList([
          Type.integer(97),
          ...Array(DEEP_NESTING).fill(Type.bitstring("b")),
        ]);

        assert.isTrue(Interpreter.isStrictlyEqual(result, expected));
      });

      it("returns error tuple for deeply nested invalid UTF-8", () => {
        const invalidBinary = Bitstring.fromBytes([255]);
        const result = cp(deepTermFixture("list", {leaf: invalidBinary}));

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.atom("error"), invalidBinary]),
        );
      });

      it("raises FunctionClauseError for a deeply nested atom", () => {
        const input = deepTermFixture("list", {leaf: Type.atom("abc")});

        assertBoxedError(
          () => cp(input),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(":unicode_util.cp/1", [Type.atom("abc")]),
        );
      });
    });

    describe("with improper lists", () => {
      it("handles improper list with integer tail", () => {
        const input = Type.improperList([Type.integer(97), Type.integer(98)]);
        const result = cp(input);

        assertBoxedStrictEqual(result, input);
      });

      it("handles improper list with binary tail", () => {
        const input = Type.improperList([
          Type.integer(97),
          Type.bitstring("bc"),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(result, input);
      });

      it("handles improper list with binary head and tail", () => {
        const input = Type.improperList([
          Type.bitstring("ab"),
          Type.bitstring("cd"),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.improperList([
            Type.integer(97),
            Type.bitstring("b"),
            Type.bitstring("cd"),
          ]),
        );
      });

      it("handles improper list with binary and empty list tail", () => {
        const input = Type.improperList([Type.bitstring("ab"), Type.list()]);
        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.improperList([Type.integer(97), Type.bitstring("b")]),
        );
      });

      it("handles improper list with empty binary and empty list tail", () => {
        const input = Type.improperList([Type.bitstring(""), Type.list()]);
        const result = cp(input);

        assertBoxedStrictEqual(result, Type.list());
      });

      it("handles improper list with empty lists", () => {
        const input = Type.improperList([Type.list(), Type.list()]);
        const result = cp(input);

        assertBoxedStrictEqual(result, Type.list());
      });

      it("passes through improper list with atom tail", () => {
        const input = Type.improperList([Type.integer(97), Type.atom("atom")]);
        const result = cp(input);

        assertBoxedStrictEqual(result, input);
      });

      it("passes through improper list with float tail", () => {
        const input = Type.improperList([Type.integer(97), Type.float(3.14)]);
        const result = cp(input);

        assertBoxedStrictEqual(result, input);
      });

      it("passes through improper list with non-byte-aligned bitstring tail", () => {
        const bitstring = Type.bitstring([1, 0, 1]);
        const input = Type.improperList([Type.integer(97), bitstring]);
        const result = cp(input);

        assertBoxedStrictEqual(result, input);
      });

      it("passes through improper list with invalid UTF-8 binary tail", () => {
        const invalidBinary = Bitstring.fromBytes([255, 255]);
        const input = Type.improperList([Type.integer(97), invalidBinary]);
        const result = cp(input);

        assertBoxedStrictEqual(result, input);
      });

      it("handles nested improper list with integers", () => {
        const input = Type.list([
          Type.improperList([Type.integer(97), Type.integer(98)]),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.improperList([Type.integer(97), Type.integer(98)]),
        );
      });

      it("passes through nested improper list with atom tail", () => {
        const input = Type.list([
          Type.improperList([Type.integer(97), Type.atom("atom")]),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.improperList([Type.integer(97), Type.atom("atom")]),
        );
      });

      it("handles nested improper list with binary and empty list tail", () => {
        const input = Type.list([
          Type.improperList([Type.bitstring("ab"), Type.list()]),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.improperList([Type.integer(97), Type.bitstring("b")]),
        );
      });

      it("handles improper list with nested valid codepoint and binary tail", () => {
        const input = Type.improperList([
          Type.list([Type.integer(97), Type.integer(98)]),
          Type.bitstring("cd"),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.improperList([
            Type.integer(97),
            Type.integer(98),
            Type.bitstring("cd"),
          ]),
        );
      });

      it("handles improper list of 3+ items with binary head", () => {
        const input = Type.improperList([
          Type.bitstring("bc"),
          Type.bitstring("d"),
          Type.bitstring("e"),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.improperList([
            Type.integer(98),
            Type.bitstring("c"),
            Type.bitstring("d"),
            Type.bitstring("e"),
          ]),
        );
      });

      it("handles improper list of 3+ items with list head", () => {
        const input = Type.improperList([
          Type.list([Type.integer(98)]),
          Type.bitstring("d"),
          Type.bitstring("e"),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.improperList([
            Type.integer(98),
            Type.bitstring("d"),
            Type.bitstring("e"),
          ]),
        );
      });

      it("returns error tuple with the whole list for improper list with invalid binary head", () => {
        const input = Type.improperList([
          Bitstring.fromBytes([255]),
          Type.bitstring("e"),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(result, Type.tuple([Type.atom("error"), input]));
      });

      it("returns error tuple with the whole list for improper list of 3+ items with invalid binary head", () => {
        const input = Type.improperList([
          Bitstring.fromBytes([255]),
          Type.bitstring("d"),
          Type.bitstring("e"),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(result, Type.tuple([Type.atom("error"), input]));
      });

      it("returns error tuple with the rest for a nested invalid binary followed by an improper tail", () => {
        const invalidBinary = Bitstring.fromBytes([255]);

        const input = Type.improperList([
          Type.list([invalidBinary]),
          Type.bitstring("a"),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.tuple([
            Type.atom("error"),
            Type.improperList([invalidBinary, Type.bitstring("a")]),
          ]),
        );
      });

      it("raises FunctionClauseError for nested improper list with empty list and integer tail", () => {
        const input = Type.list([
          Type.improperList([Type.list(), Type.integer(97)]),
        ]);

        assertBoxedError(
          () => cp(input),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(":unicode_util.cp/1", [Type.integer(97)]),
        );
      });

      it("raises FunctionClauseError for nested improper list with empty binary and integer tail", () => {
        const input = Type.list([
          Type.improperList([Type.bitstring(""), Type.integer(97)]),
        ]);

        assertBoxedError(
          () => cp(input),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(":unicode_util.cp/1", [Type.integer(97)]),
        );
      });
    });

    describe("with mixed content", () => {
      it("handles multiple binaries in list", () => {
        const input = Type.list([
          Type.bitstring("ab"),
          Type.bitstring("cd"),
          Type.integer(97),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.list([
            Type.integer(97),
            Type.bitstring("b"),
            Type.bitstring("cd"),
            Type.integer(97),
          ]),
        );
      });

      it("handles consecutive non-empty binaries in list", () => {
        const input = Type.list([
          Type.bitstring("ab"),
          Type.bitstring("cd"),
          Type.bitstring("ef"),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.list([
            Type.integer(97),
            Type.bitstring("b"),
            Type.bitstring("cd"),
            Type.bitstring("ef"),
          ]),
        );
      });

      it("handles list with alternating integers and binaries", () => {
        const input = Type.list([
          Type.integer(97),
          Type.bitstring("b"),
          Type.integer(99),
          Type.bitstring("d"),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.list([
            Type.integer(97),
            Type.bitstring("b"),
            Type.integer(99),
            Type.bitstring("d"),
          ]),
        );
      });

      it("does not error on invalid UTF-8 after valid integer", () => {
        const invalidBinary = Bitstring.fromBytes([255, 255]);
        const input = Type.list([Type.integer(97), invalidBinary]);
        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.list([Type.integer(97), invalidBinary]),
        );
      });

      // Tests O(n) optimization: avoids O(n²) slicing behavior when processing long lists
      it("handles very long list of integers", () => {
        const longList = Array.from({length: 100}, (_elem, index) =>
          Type.integer(index + 1),
        );

        const input = Type.list(longList);
        const result = cp(input);

        assertBoxedStrictEqual(result, input);
        assert.strictEqual(Type.listLength(result), 100);
      });

      it("handles nested then flat integers", () => {
        const input = Type.list([
          Type.list([Type.integer(97), Type.integer(98)]),
          Type.integer(99),
          Type.integer(100),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.list([
            Type.integer(97),
            Type.integer(98),
            Type.integer(99),
            Type.integer(100),
          ]),
        );
      });

      it("handles very deeply nested lists", () => {
        const input = Type.list([
          Type.list([Type.list([Type.list([Type.integer(97)])])]),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(result, Type.list([Type.integer(97)]));
      });

      it("handles multiple nested empty binaries with following integer", () => {
        const input = Type.list([
          Type.list([Type.bitstring("")]),
          Type.list([Type.bitstring("")]),
          Type.integer(97),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(result, Type.list([Type.integer(97)]));
      });

      it("handles nested empty binary and empty list with following integer", () => {
        const input = Type.list([
          Type.list([Type.bitstring(""), Type.list()]),
          Type.integer(97),
        ]);

        const result = cp(input);

        assertBoxedStrictEqual(result, Type.list([Type.integer(97)]));
      });

      it("handles empty nested list followed by valid nested list", () => {
        const input = Type.list([Type.list(), Type.list([Type.integer(97)])]);
        const result = cp(input);

        assertBoxedStrictEqual(result, Type.list([Type.integer(97)]));
      });

      it("handles list with only empty nested lists", () => {
        const input = Type.list([Type.list(), Type.list(), Type.list()]);
        const result = cp(input);

        assertBoxedStrictEqual(result, Type.list());
      });
    });

    describe("UTF-8 and encoding edge cases", () => {
      it("handles codepoint at 0 (null character)", () => {
        const input = Type.list([Type.integer(0)]);
        const result = cp(input);

        assertBoxedStrictEqual(result, Type.list([Type.integer(0)]));
      });

      it("handles binary containing null character", () => {
        const input = Bitstring.fromBytes([0, 97, 98]);
        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.improperList([Type.integer(0), Type.bitstring("ab")]),
        );
      });

      it("handles BMP boundary - maximum BMP codepoint", () => {
        const input = Type.list([Type.integer(0xffff)]);
        const result = cp(input);

        assertBoxedStrictEqual(result, Type.list([Type.integer(0xffff)]));
      });

      it("handles first codepoint above BMP", () => {
        const input = Type.list([Type.integer(0x10000)]);
        const result = cp(input);

        assertBoxedStrictEqual(result, Type.list([Type.integer(0x10000)]));
      });

      it("handles UTF-8 two-byte character (¢)", () => {
        const input = Bitstring.fromBytes([0xc2, 0xa2, 99]);
        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.improperList([Type.integer(162), Type.bitstring("c")]),
        );
      });

      it("handles UTF-8 three-byte character (€)", () => {
        const input = Bitstring.fromBytes([0xe2, 0x82, 0xac]);
        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.improperList([Type.integer(8364), Type.bitstring("")]),
        );
      });

      it("returns error tuple for overlong UTF-8 encoding", () => {
        const invalidBinary = Bitstring.fromBytes([0xc0, 0x80]);
        const result = cp(invalidBinary);

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.atom("error"), invalidBinary]),
        );
      });

      it("returns error tuple for lone continuation byte", () => {
        const invalidBinary = Bitstring.fromBytes([0x80]);
        const result = cp(invalidBinary);

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.atom("error"), invalidBinary]),
        );
      });

      it("returns error tuple for invalid 5-byte UTF-8 sequence", () => {
        const invalidBinary = Bitstring.fromBytes([
          0xf8, 0x80, 0x80, 0x80, 0x80,
        ]);

        const result = cp(invalidBinary);

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.atom("error"), invalidBinary]),
        );
      });

      it("returns error tuple for truncated UTF-8 sequence", () => {
        const invalidBinary = Bitstring.fromBytes([0xc3]);
        const result = cp(invalidBinary);

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.atom("error"), invalidBinary]),
        );
      });

      it("returns error tuple for nested invalid UTF-8", () => {
        const invalidBinary = Bitstring.fromBytes([255, 255]);
        const input = Type.list([Type.list([invalidBinary])]);
        const result = cp(input);

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.atom("error"), invalidBinary]),
        );
      });
    });

    describe("error handling", () => {
      it("raises FunctionClauseError for integer input", () => {
        const input = Type.integer(42);

        assertBoxedError(
          () => cp(input),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(":unicode_util.cp/1", [input]),
        );
      });

      it("raises FunctionClauseError for atom input", () => {
        const input = Type.atom("test");

        assertBoxedError(
          () => cp(input),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(":unicode_util.cp/1", [input]),
        );
      });

      it("raises FunctionClauseError for float input", () => {
        const input = Type.float(3.14);

        assertBoxedError(
          () => cp(input),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(":unicode_util.cp/1", [input]),
        );
      });

      it("raises FunctionClauseError for non-byte-aligned bitstring (direct)", () => {
        const bitstring = Type.bitstring([1, 0, 1]);

        assertBoxedError(
          () => cp(bitstring),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(":unicode_util.cp/1", [bitstring]),
        );
      });

      it("raises FunctionClauseError for list with atom", () => {
        const input = Type.list([Type.atom("invalid")]);

        assertBoxedError(
          () => cp(input),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(":unicode_util.cp/1", [
            Type.atom("invalid"),
          ]),
        );
      });

      it("raises FunctionClauseError for list with atom head and tail", () => {
        const input = Type.list([Type.atom("a"), Type.atom("b")]);

        assertBoxedError(
          () => cp(input),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(":unicode_util.cpl/2", [
            Type.atom("a"),
            Type.list([Type.atom("b")]),
          ]),
        );
      });

      it("raises FunctionClauseError for list with float", () => {
        const input = Type.list([Type.float(3.14)]);

        assertBoxedError(
          () => cp(input),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(":unicode_util.cp/1", [Type.float(3.14)]),
        );
      });

      it("raises FunctionClauseError for improper list with negative integer head", () => {
        const input = Type.improperList([
          Type.integer(-1),
          Type.bitstring("x"),
        ]);

        assertBoxedError(
          () => cp(input),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(":unicode_util.cpl/2", [
            Type.integer(-1),
            Type.bitstring("x"),
          ]),
        );
      });

      it("raises FunctionClauseError for improper list with out-of-range integer head", () => {
        const input = Type.improperList([
          Type.integer(0x110000),
          Type.bitstring("x"),
        ]);

        assertBoxedError(
          () => cp(input),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(":unicode_util.cpl/2", [
            Type.integer(1114112),
            Type.bitstring("x"),
          ]),
        );
      });

      it("raises FunctionClauseError for improper list of 3 elements with negative integer head", () => {
        const input = Type.improperList([
          Type.integer(-1),
          Type.integer(97),
          Type.bitstring("x"),
        ]);

        assertBoxedError(
          () => cp(input),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(":unicode_util.cpl/2", [
            Type.integer(-1),
            Type.improperList([Type.integer(97), Type.bitstring("x")]),
          ]),
        );
      });
    });

    it("error frame carries args", () => {
      let caught;

      try {
        Erlang_Unicode_Util["cp/1"](Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "unicode_util",
          function: "cp",
          arityOrArgs: Type.list([Type.atom("abc")]),
          file: null,
          line: null,
          errorInfo: null,
        },
      ]);
    });
  });

  describe("gc/1", () => {
    const gc = Erlang_Unicode_Util["gc/1"];

    describe("with binary input", () => {
      it("returns empty list for empty binary", () => {
        const result = gc(Type.bitstring(""));

        assertBoxedStrictEqual(result, Type.list());
      });

      it("extracts first grapheme from ascii string", () => {
        const result = gc(Type.bitstring("ab"));

        assertBoxedStrictEqual(
          result,
          Type.improperList([Type.integer(97), Type.bitstring("b")]),
        );
      });

      it("handles grapheme with combining mark", () => {
        const result = gc(Type.bitstring("e̊x"));

        assertBoxedStrictEqual(
          result,
          Type.improperList([
            Type.list([Type.integer(101), Type.integer(778)]),
            Type.bitstring("x"),
          ]),
        );
      });

      // Client-only, Elixir can't build a string holding a lone surrogate
      it("takes a lone surrogate as U+FFFD", () => {
        const result = gc(Type.bitstring("\uD83Da"));

        assert.deepStrictEqual(
          result,
          Type.improperList([Type.integer(65533), Type.bitstring("a")]),
        );
      });

      it("returns error tuple for invalid UTF-8", () => {
        const invalid = Bitstring.fromBytes([255, 255]);
        const result = gc(invalid);

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.atom("error"), invalid]),
        );
      });

      it("extracts single character binary", () => {
        const result = gc(Type.bitstring("a"));

        assertBoxedStrictEqual(
          result,
          Type.improperList([Type.integer(97), Type.bitstring("")]),
        );
      });

      it("handles emoji outside BMP", () => {
        const result = gc(Type.bitstring("😀x"));

        assertBoxedStrictEqual(
          result,
          Type.improperList([Type.integer(128512), Type.bitstring("x")]),
        );
      });

      it("handles flag emoji as single grapheme cluster", () => {
        const result = gc(Type.bitstring("🇺🇸"));

        assertBoxedStrictEqual(
          result,
          Type.improperList([
            Type.list([Type.integer(0x1f1fa), Type.integer(0x1f1f8)]),
            Type.bitstring(""),
          ]),
        );
      });
    });

    describe("with list input", () => {
      it("returns empty list for empty list", () => {
        const result = gc(Type.list());

        assertBoxedStrictEqual(result, Type.list());
      });

      it("extracts single-codepoint cluster when next codepoint is non-combining", () => {
        const result = gc(Type.list([Type.integer(97), Type.integer(98)]));

        assertBoxedStrictEqual(
          result,
          Type.list([Type.integer(97), Type.integer(98)]),
        );
      });

      it("groups combining marks across integers", () => {
        const result = gc(
          Type.list([Type.integer(97), Type.integer(778), Type.integer(120)]),
        );

        assertBoxedStrictEqual(
          result,
          Type.list([
            Type.list([Type.integer(97), Type.integer(778)]),
            Type.integer(120),
          ]),
        );
      });

      it("handles list starting with binary", () => {
        const result = gc(Type.list([Type.bitstring("ab"), Type.integer(98)]));

        assertBoxedStrictEqual(
          result,
          Type.list([Type.integer(97), Type.bitstring("b"), Type.integer(98)]),
        );
      });

      it("handles binary with combining marks inside list", () => {
        const result = gc(Type.list([Type.bitstring("e̊"), Type.integer(120)]));

        assertBoxedStrictEqual(
          result,
          Type.list([
            Type.list([Type.integer(101), Type.integer(778)]),
            Type.bitstring(""),
            Type.integer(120),
          ]),
        );
      });

      it("handles integer followed by empty binary", () => {
        const result = gc(Type.list([Type.integer(97), Type.bitstring("")]));

        assertBoxedStrictEqual(
          result,
          Type.list([Type.integer(97), Type.bitstring("")]),
        );
      });

      it("groups a combining mark that follows the binary of its base character", () => {
        const result = gc(
          Type.list([Type.bitstring("a"), Type.bitstring("\u0301b")]),
        );

        assertBoxedStrictEqual(
          result,
          Type.improperList([
            Type.list([Type.integer(97), Type.integer(769)]),
            Type.bitstring("b"),
          ]),
        );
      });

      it("keeps a carriage return and the newline in a binary after it in one cluster", () => {
        const input = Type.list([
          Type.list([Type.integer(13), Type.bitstring("\n")]),
          Type.integer(98),
        ]);

        const result = gc(input);

        assertBoxedStrictEqual(
          result,
          Type.list([
            Type.list([Type.integer(13), Type.integer(10)]),
            Type.bitstring(""),
            Type.integer(98),
          ]),
        );
      });

      it("keeps two regional indicators in one cluster when the second is in a binary", () => {
        const input = Type.list([
          Type.list([Type.integer(127_482), Type.bitstring("\u{1F1F8}")]),
          Type.integer(98),
        ]);

        const result = gc(input);

        assertBoxedStrictEqual(
          result,
          Type.list([
            Type.list([Type.integer(127_482), Type.integer(127_480)]),
            Type.bitstring(""),
            Type.integer(98),
          ]),
        );
      });

      it("keeps a combining mark after an empty binary out of a control character's cluster", () => {
        const input = Type.list([
          Type.integer(0),
          Type.bitstring(""),
          Type.bitstring("\u0301"),
        ]);

        const result = gc(input);

        assertBoxedStrictEqual(result, input);
      });

      it("handles an empty nested list followed by a binary", () => {
        const result = gc(Type.list([Type.list(), Type.bitstring("a")]));

        assertBoxedStrictEqual(
          result,
          Type.improperList([Type.integer(97), Type.bitstring("")]),
        );
      });

      it("treats invalid UTF-8 tail binary as boundary", () => {
        const invalid = Bitstring.fromBytes(new Uint8Array([255]));
        const result = gc(Type.list([Type.integer(97), invalid]));

        assertBoxedStrictEqual(
          result,
          Type.improperList([Type.integer(97), invalid]),
        );
      });

      it("handles single integer list", () => {
        const result = gc(Type.list([Type.integer(97)]));

        assertBoxedStrictEqual(result, Type.list([Type.integer(97)]));
      });

      it("handles list with nested list", () => {
        const result = gc(
          Type.list([Type.list([Type.integer(97)]), Type.integer(98)]),
        );

        assertBoxedStrictEqual(
          result,
          Type.list([Type.integer(97), Type.integer(98)]),
        );
      });

      it("handles improper list with integer and invalid UTF-8 binary tail", () => {
        const invalid = Bitstring.fromBytes(new Uint8Array([255]));
        const result = gc(Type.improperList([Type.integer(97), invalid]));

        assertBoxedStrictEqual(
          result,
          Type.improperList([Type.integer(97), invalid]),
        );
      });

      it("handles improper list [binary | binary] preserving all elements", () => {
        const result = gc(
          Type.improperList([Type.bitstring("ab"), Type.bitstring("cd")]),
        );

        assertBoxedStrictEqual(
          result,
          Type.improperList([
            Type.integer(97),
            Type.bitstring("b"),
            Type.bitstring("cd"),
          ]),
        );
      });

      it("handles a deeply nested list", () => {
        const result = gc(deepTermFixture("list", {leaf: Type.charlist("ab")}));

        assertBoxedStrictEqual(result, Type.charlist("ab"));
      });

      it("handles a deeply nested improper list", () => {
        const result = gc(deepImproperListFixture());

        const expected = Type.improperList([
          Type.integer(97),
          ...Array(DEEP_NESTING).fill(Type.bitstring("b")),
        ]);

        assert.isTrue(Interpreter.isStrictlyEqual(result, expected));
      });

      it("handles a grapheme cluster of many code points", () => {
        const codepoints = Type.list([
          Type.integer(97),
          ...Array(5_000).fill(Type.integer(0x0301)),
        ]);

        const result = gc(codepoints);

        assert.isTrue(
          Interpreter.isStrictlyEqual(result, Type.list([codepoints])),
        );
      });

      it("keeps an integer read past the cluster apart from a binary tail", () => {
        const result = gc(
          Type.improperList([
            Type.integer(97),
            Type.integer(98),
            Type.bitstring("x"),
          ]),
        );

        assert.deepStrictEqual(
          result,
          Type.improperList([
            Type.integer(97),
            Type.integer(98),
            Type.bitstring("x"),
          ]),
        );
      });

      it("keeps a surrogate read past the cluster apart from a binary tail", () => {
        const result = gc(
          Type.improperList([
            Type.integer(97),
            Type.integer(0xd83d),
            Type.bitstring("x"),
          ]),
        );

        assert.deepStrictEqual(
          result,
          Type.improperList([
            Type.integer(97),
            Type.integer(55357),
            Type.bitstring("x"),
          ]),
        );
      });

      it("keeps an integer read past a cluster of several codepoints apart from a binary tail", () => {
        const result = gc(
          Type.improperList([
            Type.integer(97),
            Type.integer(0x0301),
            Type.integer(98),
            Type.bitstring("x"),
          ]),
        );

        assert.deepStrictEqual(
          result,
          Type.improperList([
            Type.list([Type.integer(97), Type.integer(769)]),
            Type.integer(98),
            Type.bitstring("x"),
          ]),
        );
      });

      it("keeps an integer read past the cluster apart from an empty binary tail", () => {
        const result = gc(
          Type.improperList([
            Type.integer(97),
            Type.integer(98),
            Type.bitstring(""),
          ]),
        );

        assert.deepStrictEqual(
          result,
          Type.improperList([
            Type.integer(97),
            Type.integer(98),
            Type.bitstring(""),
          ]),
        );
      });

      it("keeps an integer read past the cluster apart from an invalid UTF-8 binary tail", () => {
        const invalid = Bitstring.fromBytes([255]);

        const result = gc(
          Type.improperList([Type.integer(97), Type.integer(98), invalid]),
        );

        assert.deepStrictEqual(
          result,
          Type.improperList([Type.integer(97), Type.integer(98), invalid]),
        );
      });

      it("keeps a binary tail whole when its first codepoint is read past the cluster", () => {
        const result = gc(
          Type.improperList([Type.integer(97), Type.bitstring("bc")]),
        );

        assert.deepStrictEqual(
          result,
          Type.improperList([Type.integer(97), Type.bitstring("bc")]),
        );
      });

      it("keeps a nested binary whole when its first codepoint is read past the cluster", () => {
        const result = gc(
          Type.list([Type.integer(97), Type.list([Type.bitstring("bc")])]),
        );

        assert.deepStrictEqual(
          result,
          Type.list([Type.integer(97), Type.list([Type.bitstring("bc")])]),
        );
      });
    });

    describe("error handling", () => {
      it("raises FunctionClauseError for non-byte-aligned bitstring", () => {
        const bitstring = Type.bitstring([1, 0, 1]);

        assertBoxedError(
          () => gc(bitstring),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(":unicode_util.cp/1", [bitstring]),
        );
      });

      it("raises FunctionClauseError for integer input", () => {
        const input = Type.integer(42);

        assertBoxedError(
          () => gc(input),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(":unicode_util.cp/1", [input]),
        );
      });

      it("raises FunctionClauseError for atom input", () => {
        const input = Type.atom("test");

        assertBoxedError(
          () => gc(input),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(":unicode_util.cp/1", [input]),
        );
      });
    });
  });
});
