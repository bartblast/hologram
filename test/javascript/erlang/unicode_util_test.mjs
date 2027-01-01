"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedStrictEqual,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import {UNICODE_LITERALS} from "../support/unicode_runs.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import Erlang_Unicode_Util from "../../../assets/js/erlang/unicode_util.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();
ERTS.unicodeLiterals = UNICODE_LITERALS;

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/unicode_util_test.exs
// Always update both together.

// Stands in for cp/1, which is compiled from bytecode in an app. Gives the first character of the data and the rest.
function cp(chardata) {
  const pendingTails = [];
  let term = chardata;

  // The rest: the given tail, and then the tails of the lists it's nested in.
  const restWith = (tail) => {
    if (pendingTails.length === 0) {
      return tail;
    }

    const rest = pendingTails.reduce((acc, item) => Type.cons(item, acc));

    return Type.isEmptyList(tail) ? rest : Type.cons(tail, rest);
  };

  for (;;) {
    if (Type.isNonemptyList(term)) {
      const head = Type.listHead(term);
      const tail = Type.listTail(term);

      if (Type.isInteger(head) && head >= 0 && head <= 0x10ffff) {
        return Type.cons(head, restWith(tail));
      }

      if (!Type.isEmptyList(tail)) {
        pendingTails.push(tail);
      }

      term = head;
    } else if (Type.isEmptyList(term)) {
      if (pendingTails.length === 0) {
        return term;
      }

      term = pendingTails.pop();
    } else if (Type.isBitstring(term) && Type.isBinary(term)) {
      const context = Bitstring.startMatch(term);
      const codePoint = Bitstring.matchUtf8(context);

      if (codePoint !== null) {
        return Type.cons(codePoint, restWith(Bitstring.matchTail(context)));
      }

      if (context.bitCount > 0) {
        return Type.tuple([Type.atom("error"), restWith(term)]);
      }

      term = Type.list();
    } else {
      Interpreter.raiseFunctionClause("unicode_util", "cp", [term]);
    }
  }
}

// Wraps the term in more lists than JS recursion goes.
function nested(term) {
  let result = term;

  for (let i = 0; i < 50_000; i++) {
    result = Type.list([result]);
  }

  return result;
}

describe("Erlang_Unicode_Util", () => {
  // Client-only: a private function of the port.
  describe("_starts_with_non_character/1", () => {
    const startsWithNonCharacter =
      Erlang_Unicode_Util["_starts_with_non_character/1"];

    it("empty list", () => {
      assert.equal(startsWithNonCharacter(Type.list()), false);
    });

    it("nested empty lists", () => {
      assert.equal(
        startsWithNonCharacter(
          Type.list([Type.list(), Type.list([Type.list()])]),
        ),
        false,
      );
    });

    it("character", () => {
      assert.equal(startsWithNonCharacter(Type.list([97])), false);
    });

    it("last code point", () => {
      assert.equal(startsWithNonCharacter(Type.list([0x10ffff])), false);
    });

    it("nested character after empty lists", () => {
      assert.equal(
        startsWithNonCharacter(
          Type.list([Type.list(), Type.list([97]), Type.atom("abc")]),
        ),
        false,
      );
    });

    it("character before an item that isn't one", () => {
      assert.equal(startsWithNonCharacter(Type.list([97, -1])), false);
    });

    it("binary", () => {
      assert.equal(
        startsWithNonCharacter(Type.list([Type.list([Type.bitstring("a")])])),
        true,
      );
    });

    it("binary after an empty list", () => {
      assert.equal(
        startsWithNonCharacter(Type.list([Type.list(), Type.bitstring("a")])),
        true,
      );
    });

    it("binary as the tail", () => {
      assert.equal(
        startsWithNonCharacter(
          Type.improperList([Type.list(), Type.bitstring("a")]),
        ),
        true,
      );
    });

    it("negative integer", () => {
      assert.equal(startsWithNonCharacter(Type.list([Type.list([-1])])), true);
    });

    it("integer past the last code point", () => {
      assert.equal(startsWithNonCharacter(Type.list([0x110000])), true);
    });

    it("term that can't be in character data", () => {
      assert.equal(startsWithNonCharacter(Type.list([Type.atom("abc")])), true);
    });

    it("deeply nested character", () => {
      assert.equal(startsWithNonCharacter(nested(Type.list([97]))), false);
    });

    it("deeply nested binary", () => {
      assert.equal(startsWithNonCharacter(nested(Type.bitstring("a"))), true);
    });
  });

  describe("gc/1", () => {
    const gc = Erlang_Unicode_Util["gc/1"];

    before(() => {
      globalThis.Erlang_Unicode_Util["cp/1"] = cp;
    });

    after(() => {
      delete globalThis.Erlang_Unicode_Util["cp/1"];
    });

    it("empty binary", () => {
      assertBoxedStrictEqual(gc(Type.bitstring("")), Type.list());
    });

    it("empty list", () => {
      assertBoxedStrictEqual(gc(Type.list()), Type.list());
    });

    it("nested empty data", () => {
      assertBoxedStrictEqual(
        gc(Type.list([Type.list(), Type.bitstring("")])),
        Type.list(),
      );
    });

    it("single-character binary", () => {
      assertBoxedStrictEqual(
        gc(Type.bitstring("a")),
        Type.improperList([97, Type.bitstring("")]),
      );
    });

    it("single-character list", () => {
      assertBoxedStrictEqual(gc(Type.list([97])), Type.list([97]));
    });

    it("ASCII binary", () => {
      assertBoxedStrictEqual(
        gc(Type.bitstring("ab")),
        Type.improperList([97, Type.bitstring("b")]),
      );
    });

    it("ASCII list", () => {
      assertBoxedStrictEqual(gc(Type.list([97, 98])), Type.list([97, 98]));
    });

    it("non-ASCII binary", () => {
      assertBoxedStrictEqual(
        gc(Type.bitstring("日本")),
        Type.improperList([0x65e5, Type.bitstring("本")]),
      );
    });

    it("non-ASCII list", () => {
      assertBoxedStrictEqual(
        gc(Type.list([0x65e5, 0x672c])),
        Type.list([0x65e5, 0x672c]),
      );
    });

    it("Latin-1 character before one outside Latin-1", () => {
      assertBoxedStrictEqual(
        gc(Type.bitstring("é日")),
        Type.improperList([0x00e9, Type.bitstring("日")]),
      );
    });

    it("CRLF in a binary", () => {
      assertBoxedStrictEqual(
        gc(Type.bitstring("\r\na")),
        Type.improperList([Type.list([13, 10]), Type.bitstring("a")]),
      );
    });

    it("CRLF in a list", () => {
      assertBoxedStrictEqual(
        gc(Type.list([13, 10, 97])),
        Type.list([Type.list([13, 10]), 97]),
      );
    });

    it("CRLF split between a character and a binary", () => {
      assertBoxedStrictEqual(
        gc(Type.list([13, Type.bitstring("\na")])),
        Type.improperList([Type.list([13, 10]), Type.bitstring("a")]),
      );
    });

    it("CR at the end", () => {
      assertBoxedStrictEqual(gc(Type.list([13])), Type.list([13]));
    });

    it("CR before another character", () => {
      assertBoxedStrictEqual(
        gc(Type.bitstring("\ra")),
        Type.improperList([13, Type.bitstring("a")]),
      );
    });

    it("CR before a binary in a list", () => {
      assertBoxedStrictEqual(
        gc(Type.list([13, Type.bitstring("a")])),
        Type.list([13, Type.bitstring("a")]),
      );
    });

    it("LF before a CR", () => {
      assertBoxedStrictEqual(gc(Type.list([10, 13])), Type.list([10, 13]));
    });

    it("control character before a combining mark", () => {
      assertBoxedStrictEqual(
        gc(Type.list([10, 0x0301])),
        Type.list([10, 0x0301]),
      );
    });

    it("combining mark in a binary", () => {
      assertBoxedStrictEqual(
        gc(Type.bitstring("e\u0301a")),
        Type.improperList([Type.list([101, 0x0301]), Type.bitstring("a")]),
      );
    });

    it("combining mark in a list", () => {
      assertBoxedStrictEqual(
        gc(Type.list([101, 0x0301, 97])),
        Type.list([Type.list([101, 0x0301]), 97]),
      );
    });

    it("combining marks after a character outside Latin-1", () => {
      assertBoxedStrictEqual(
        gc(Type.list([0x65e5, 0x0301, 0x0302, 97])),
        Type.list([Type.list([0x65e5, 0x0301, 0x0302]), 97]),
      );
    });

    it("pictographs joined by a zero width joiner", () => {
      assertBoxedStrictEqual(
        gc(Type.list([0x1f468, 0x200d, 0x1f469, 97])),
        Type.list([Type.list([0x1f468, 0x200d, 0x1f469]), 97]),
      );
    });

    it("pictographs that aren't joined", () => {
      assertBoxedStrictEqual(
        gc(Type.list([0x1f468, 0x1f469])),
        Type.list([0x1f468, 0x1f469]),
      );
    });

    it("flag", () => {
      assertBoxedStrictEqual(
        gc(Type.list([0x1f1f5, 0x1f1f1, 0x1f1f5])),
        Type.list([Type.list([0x1f1f5, 0x1f1f1]), 0x1f1f5]),
      );
    });

    it("Indic conjunct", () => {
      assertBoxedStrictEqual(
        gc(Type.list([0x0915, 0x094d, 0x0937, 97])),
        Type.list([Type.list([0x0915, 0x094d, 0x0937]), 97]),
      );
    });

    it("Indic consonant with a spacing mark", () => {
      assertBoxedStrictEqual(
        gc(Type.list([0x0915, 0x093f, 0x0937])),
        Type.list([Type.list([0x0915, 0x093f]), 0x0937]),
      );
    });

    it("parts of a Hangul syllable", () => {
      assertBoxedStrictEqual(
        gc(Type.list([0x1100, 0x1161, 0x11a8, 97])),
        Type.list([Type.list([0x1100, 0x1161, 0x11a8]), 97]),
      );
    });

    it("Hangul syllable with a trailing part", () => {
      assertBoxedStrictEqual(
        gc(Type.list([0xac00, 0x11a8, 97])),
        Type.list([Type.list([0xac00, 0x11a8]), 97]),
      );
    });

    it("Hangul syllable that can't take a vowel part", () => {
      assertBoxedStrictEqual(
        gc(Type.list([0xac01, 0x1161])),
        Type.list([0xac01, 0x1161]),
      );
    });

    it("character that joins the next one", () => {
      assertBoxedStrictEqual(
        gc(Type.list([0x0600, 97, 98])),
        Type.list([Type.list([0x0600, 97]), 98]),
      );
    });

    it("character that joins the next one, before a control character", () => {
      assertBoxedStrictEqual(
        gc(Type.list([0x0600, 10])),
        Type.list([0x0600, 10]),
      );
    });

    it("character that joins the next one, at the end", () => {
      assertBoxedStrictEqual(gc(Type.list([0x0600])), Type.list([0x0600]));
    });

    it("nested list first", () => {
      assertBoxedStrictEqual(
        gc(Type.list([Type.list([97, 98]), 99])),
        Type.list([97, 98, 99]),
      );
    });

    it("nested lists", () => {
      assertBoxedStrictEqual(
        gc(
          Type.list([
            Type.list([Type.list([97])]),
            Type.list([Type.list([98])]),
          ]),
        ),
        Type.list([97, 98]),
      );
    });

    it("nested list after a Latin-1 character", () => {
      assertBoxedStrictEqual(
        gc(Type.list([97, Type.list([Type.list([98]), 99])])),
        Type.list([97, 98, 99]),
      );
    });

    it("binaries in a list", () => {
      assertBoxedStrictEqual(
        gc(Type.list([Type.bitstring("ab"), Type.bitstring("cd")])),
        Type.list([97, Type.bitstring("b"), Type.bitstring("cd")]),
      );
    });

    it("binary as the tail of a list", () => {
      assertBoxedStrictEqual(
        gc(Type.improperList([97, Type.bitstring("b")])),
        Type.improperList([97, Type.bitstring("b")]),
      );
    });

    it("cluster across nested data", () => {
      assertBoxedStrictEqual(
        gc(Type.list([Type.bitstring("e"), Type.list([0x0301]), 97])),
        Type.list([Type.list([101, 0x0301]), 97]),
      );
    });

    it("control character before a nested list", () => {
      assertBoxedStrictEqual(
        gc(Type.list([0, Type.list([Type.list([97])])])),
        Type.list([0, 97]),
      );
    });

    // Client-only: the server flattens the rest here too, and gives [0, -1]. The data isn't valid, and
    // both sides raise on the next call.
    it("control character before a nested list that starts with an integer that isn't a character, leaves the rest as it is", () => {
      const chardata = Type.list([0, Type.list([Type.list([-1])])]);
      assertBoxedStrictEqual(gc(chardata), chardata);
    });

    it("deeply nested character", () => {
      assertBoxedStrictEqual(gc(nested(Type.list([97]))), Type.list([97]));
    });

    it("deeply nested data after a Latin-1 character", () => {
      assertBoxedStrictEqual(
        gc(Type.list([97, nested(Type.list([98]))])),
        Type.list([97, 98]),
      );
    });

    it("deeply nested combining mark", () => {
      assertBoxedStrictEqual(
        gc(Type.list([101, nested(Type.list([0x0301]))])),
        Type.list([Type.list([101, 0x0301])]),
      );
    });

    it("invalid byte first in a binary", () => {
      assertBoxedStrictEqual(
        gc(Bitstring.fromBytes([255, 97])),
        Type.tuple([Type.atom("error"), Bitstring.fromBytes([255, 97])]),
      );
    });

    it("invalid byte first in a list", () => {
      assertBoxedStrictEqual(
        gc(Type.list([Type.list([Bitstring.fromBytes([255])]), 97])),
        Type.tuple([
          Type.atom("error"),
          Type.list([Bitstring.fromBytes([255]), 97]),
        ]),
      );
    });

    it("invalid byte after a Latin-1 character in a binary", () => {
      assertBoxedStrictEqual(
        gc(Bitstring.fromBytes([97, 255])),
        Type.improperList([97, Bitstring.fromBytes([255])]),
      );
    });

    it("invalid byte after a Latin-1 character in a list", () => {
      assertBoxedStrictEqual(
        gc(Type.list([97, Bitstring.fromBytes([255])])),
        Type.improperList([97, Bitstring.fromBytes([255])]),
      );
    });

    it("invalid byte after a character outside Latin-1", () => {
      assertBoxedStrictEqual(
        gc(Bitstring.fromBytes([196, 128, 255])),
        Type.improperList([0x0100, Bitstring.fromBytes([255])]),
      );
    });

    it("invalid byte after a combining mark", () => {
      assertBoxedStrictEqual(
        gc(Bitstring.fromBytes([101, 204, 129, 255])),
        Type.list([Type.list([101, 0x0301]), Bitstring.fromBytes([255])]),
      );
    });

    it("invalid byte after a character that joins the next one", () => {
      assertBoxedStrictEqual(
        gc(Bitstring.fromBytes([216, 128, 255])),
        Type.improperList([0x0600, Bitstring.fromBytes([255])]),
      );
    });

    it("invalid byte after a character joined by the one before it", () => {
      assertBoxedStrictEqual(
        gc(Type.list([0x0600, 97, Bitstring.fromBytes([255])])),
        Type.improperList([
          Type.list([0x0600, 97]),
          Bitstring.fromBytes([255]),
        ]),
      );
    });

    it("invalid byte after a character joined by the one before it, with a combining mark", () => {
      assertBoxedStrictEqual(
        gc(Type.list([0x0600, 97, 0x0300, Bitstring.fromBytes([255])])),
        Type.list([
          Type.list([0x0600, 97, 0x0300]),
          Bitstring.fromBytes([255]),
        ]),
      );
    });

    it("invalid byte after an Indic consonant with a linker", () => {
      assertBoxedStrictEqual(
        gc(Type.list([0x0915, 0x094d, Bitstring.fromBytes([255])])),
        Type.improperList([
          Type.list([0x0915, 0x094d]),
          Bitstring.fromBytes([255]),
        ]),
      );
    });

    it("invalid byte after a pictograph with a combining mark", () => {
      assertBoxedStrictEqual(
        gc(Type.list([0x2764, 0x0300, Bitstring.fromBytes([255])])),
        Type.improperList([
          Type.list([0x2764, 0x0300]),
          Bitstring.fromBytes([255]),
        ]),
      );
    });

    it("raises FunctionClauseError if the argument isn't character data", () => {
      assertBoxedError(
        () => gc(Type.atom("abc")),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":unicode_util.cp/1", [Type.atom("abc")]),
      );
    });

    it("raises FunctionClauseError if the first character is negative", () => {
      assertBoxedError(
        () => gc(Type.list([-1])),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":unicode_util.cp/1", [-1]),
      );
    });

    it("raises FunctionClauseError if the first character is past the last code point", () => {
      assertBoxedError(
        () => gc(Type.list([0x110000])),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":unicode_util.cp/1", [0x110000]),
      );
    });

    it("raises FunctionClauseError if the first item isn't character data", () => {
      assertBoxedError(
        () => gc(Type.list([Type.atom("abc")])),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":unicode_util.cp/1", [Type.atom("abc")]),
      );
    });

    it("raises FunctionClauseError if the next character is negative", () => {
      assertBoxedError(
        () => gc(Type.list([97, -1])),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":unicode_util.cp/1", [-1]),
      );
    });

    it("raises FunctionClauseError if the next character is past the last code point", () => {
      assertBoxedError(
        () => gc(Type.list([97, 0x110000])),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":unicode_util.cp/1", [0x110000]),
      );
    });

    it("raises FunctionClauseError if the next item isn't character data", () => {
      assertBoxedError(
        () => gc(Type.list([97, Type.atom("abc")])),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":unicode_util.cp/1", [Type.atom("abc")]),
      );
    });

    it("raises FunctionClauseError if the argument is a non-binary bitstring", () => {
      assertBoxedError(
        () => gc(Type.bitstring([0, 1, 1, 0, 0, 0, 0, 1, 0, 0, 1])),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":unicode_util.cp/1", [
          Type.bitstring([0, 1, 1, 0, 0, 0, 0, 1, 0, 0, 1]),
        ]),
      );
    });
  });
});
