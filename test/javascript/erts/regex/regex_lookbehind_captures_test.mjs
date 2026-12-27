/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import {assert, defineRuntimeGlobals} from "../../support/helpers.mjs";

import RegexParser from "../../../../assets/js/erts/regex/regex_parser.mjs";

defineRuntimeGlobals();

// The parser calls putLookbehindCaptures(), which puts the start option in front.
const isUnsafe = (source, opts = {}) => {
  const items = RegexParser.parse(source, opts).items ?? [];

  return items.some(({name}) => name === "unsafeLookbehindCapture");
};

describe("RegexLookbehindCaptures", () => {
  describe("putLookbehindCaptures()", () => {
    it("is true for a group in a lookbehind that tries a shorter branch first", () => {
      assert.isTrue(isUnsafe("(?<=(a|ba))c"));
      assert.isTrue(isUnsafe("(?<=(?:a|ba)(c))d|(?<=((?:a|ba)c))d"));
      assert.isTrue(isUnsafe("(?<=(?:(a)|(ba)))c"));
    });

    it("is false for a group in a lookbehind with longer branches first", () => {
      assert.isFalse(isUnsafe("(?<=(ba|a))c"));
      assert.isFalse(isUnsafe("(?<=(ba|[a]|\\b))c"));
      assert.isFalse(isUnsafe("(?<=(a|b))c"));
      assert.isFalse(isUnsafe("(?<=(?:(a)|(b)))c"));
    });

    it("is false for a group in a lookbehind with branches that end in different literals", () => {
      assert.isFalse(isUnsafe("(?<=(Mr|Mrs|Dr)\\.)x"));
      assert.isFalse(isUnsafe("(?<=(\\$|USD))\\d"));
    });

    it("is true for a group in a lookbehind with branches that can end in the same character", () => {
      assert.isTrue(isUnsafe("(?<=(a|bA))c"));
      assert.isTrue(isUnsafe("(?<=(ſ|as))c", {unicode: true}));
      assert.isTrue(isUnsafe("(?<=(a|b\\w))c"));
    });

    it("is true for a group in a lookbehind with literal branches that V8 can reorder", () => {
      assert.isTrue(isUnsafe("(?<=(x|ba|a))c"));
    });

    it("is false for a group in a lookbehind with top-level branches of different lengths", () => {
      assert.isFalse(isUnsafe("(?<=(a)|(ba))c"));
    });

    it("is false for a group in a lookbehind with a greedy quantifier", () => {
      assert.isFalse(isUnsafe("(?<=(\\d{1,3}))px"));
      assert.isFalse(isUnsafe("(?<=\\$(\\d{1,3}))\\.\\d+"));
      assert.isFalse(isUnsafe("(?<=x(a)?)b"));
      assert.isFalse(isUnsafe("(?<=x(a\\d?)?)b"));
      assert.isFalse(isUnsafe("(?<=(?:ab){1,2}(c))d"));
    });

    it("is true for a group in a lookbehind with a lazy quantifier", () => {
      assert.isTrue(isUnsafe("(?<=(b??a))c"));
      assert.isTrue(isUnsafe("(?<=(a)??)c"));
      assert.isTrue(isUnsafe("(?<=(a)b??)c"));
    });

    it("is true for a group in a lookbehind with a variable quantifier and the ungreedy option", () => {
      assert.isTrue(isUnsafe("(?<=(a{1,2}))c", {ungreedy: true}));
      assert.isTrue(isUnsafe("(?U)(?<=(a{1,2}))c"));
    });

    it("is false for a group in a lookbehind with a fixed quantifier and the ungreedy option", () => {
      assert.isFalse(isUnsafe("(?<=(a{2}))c", {ungreedy: true}));
    });

    it("is true for a group in a lookbehind with two parts of varying length", () => {
      assert.isTrue(isUnsafe("(?<=(\\d{1,2})(\\d{1,2}))x"));
      assert.isTrue(isUnsafe("(?<=\\d{1,2}(\\d{1,2}))x"));
      assert.isTrue(isUnsafe("(?<=(?:a?){2}(b?))x"));
    });

    it("is false for a group in a lookbehind with only fixed lengths from the group on", () => {
      assert.isFalse(isUnsafe("(?<=\\d{1,2}\\w??(b)c)x"));
    });

    it("is true for a repeated group in a lookbehind", () => {
      assert.isTrue(isUnsafe("(?<=(\\d){2})x"));
      assert.isTrue(isUnsafe("(?<=(?:(a)|b){2})x"));
    });

    it("is true for an optional group that can match nothing in a lookbehind", () => {
      assert.isTrue(isUnsafe("(?<=(a?)?)x"));
    });

    it("is true for an atomic group next to or around a group in a lookbehind", () => {
      assert.isTrue(isUnsafe("(?<=(?>(a)))x"));
      assert.isTrue(isUnsafe("(?<=(?>a)(b))c"));
      assert.isTrue(isUnsafe("(?<=(a)(?>b))c"));
    });

    it("is false for a group in a lookbehind that can also match at the subject start", () => {
      assert.isFalse(isUnsafe("(?<=(^|\\s))#"));
      assert.isFalse(isUnsafe("(?<=(\\A|, ?))a"));
    });

    it("is true for a group in a lookbehind that can also match at a line start", () => {
      assert.isTrue(isUnsafe("(?<=(^|\\s))#", {multiline: true}));
      assert.isTrue(isUnsafe("(?m)(?<=(^|\\s))#"));
    });

    it("is true for a group in a lookbehind that can match nothing at the subject start in two ways", () => {
      assert.isTrue(isUnsafe("(?<=(^|\\s?))#"));
    });

    it("is false for a backreference next to a group in a lookbehind", () => {
      assert.isFalse(isUnsafe("(a|ab)(?<=(b)\\1)c"));
      assert.isFalse(isUnsafe("(a|ab)(?<=(b\\1))c"));
    });

    it("is true for a backreference and another part of varying length in a lookbehind", () => {
      assert.isTrue(isUnsafe("(a|ab)(?<=(b?)\\1)c"));
    });

    it("is false for a group in a lookahead in a lookbehind with nothing else that varies the captures", () => {
      assert.isFalse(isUnsafe("(?<=(?=(a|ab))a)b"));
      assert.isFalse(isUnsafe("(?<=(?=(a|ab))ab?)b"));
    });

    it("is true for a group in a lookahead in a lookbehind with a lazy quantifier", () => {
      assert.isTrue(isUnsafe("(?<=(?=(a|ab))a.??)b"));
    });

    it("is true for a lookbehind with a group nested in a lookaround", () => {
      assert.isTrue(isUnsafe("(?=(?<=(a|ba))c)"));
      assert.isTrue(isUnsafe("(?<=(?<=(a|ba))c)d"));
      assert.isTrue(isUnsafe("(?!(?<=(a|ba))c\\1)"));
    });

    it("is false for a lookbehind without a visible capture", () => {
      assert.isFalse(isUnsafe("(?<=a|ba)c"));
      assert.isFalse(isUnsafe("(?<=(?:a|ba))c"));
      assert.isFalse(isUnsafe("(?<=a??b??)c"));
      assert.isFalse(isUnsafe("(?<!(a|ba))c"));
      assert.isFalse(isUnsafe("(?<=(?!(a|ba))a??)c"));
      assert.isFalse(isUnsafe("(a|ba)(?<=b??a)c"));
    });

    it("is true for a possessive quantifier next to a group in a lookbehind", () => {
      assert.isTrue(isUnsafe("(?<=a?+(b))c"));
      assert.isTrue(isUnsafe("(?<=(?=\\R{1,2}+)(b))c"));
      assert.isFalse(isUnsafe("(?<=(?=\\R{1,2})(b))c"));
    });

    it("is true for a quantifier that PCRE2 makes possessive next to a group in a lookbehind", () => {
      assert.isTrue(isUnsafe("(?<=\\R?\\N(b))c"));
      assert.isFalse(isUnsafe("(*NO_AUTO_POSSESS)(?<=\\R?\\N(b))c"));
    });

    it("is false for an unlimited quantifier in a lookahead in a lookbehind", () => {
      assert.isFalse(isUnsafe("(?<=(?=(a*))a)b"));
      assert.isFalse(isUnsafe("(?<=(?=a)*(b))c"));
    });

    it("is true for a group and a backreference repeated 0 times in a lookbehind", () => {
      assert.isTrue(isUnsafe("(a)(?<=(b?)\\1{0})c"));
    });

    it("comes after the other start options that the parser adds", () => {
      const names = RegexParser.parse("(*CRLF)a+(?<=(a|ba))c", {})
        .items.filter(({type}) => type === "startOption")
        .map(({name}) => name);

      assert.deepEqual(names, [
        "neededCharacter",
        "unsafeLookbehindCapture",
        "skipsStartInsideCrlf",
        "CRLF",
      ]);
    });
  });
});
