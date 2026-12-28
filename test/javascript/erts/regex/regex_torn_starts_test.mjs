"use strict";

import {assert, defineRuntimeGlobals} from "../../support/helpers.mjs";

import RegexParser from "../../../../assets/js/erts/regex/regex_parser.mjs";

defineRuntimeGlobals();

// The parser calls putTornStarts(), which puts the start option in front.
const skips = (source, opts = {unicode: true}) =>
  RegexParser.parse(source, opts).items?.some(
    ({name}) => name === "skipsTornStart",
  ) ?? false;

describe("RegexTornStarts", () => {
  describe("putTornStarts()", () => {
    it("tells that a match can't start inside a character when its first character is known", () => {
      assert.isTrue(skips("a\\C"));
      assert.isTrue(skips("(?i)é\\C"));
      assert.isTrue(skips("(?=a)\\C"));
      assert.isTrue(skips("(a|ab)\\C"));
    });

    it("tells it when the first bytes of a match are known", () => {
      assert.isTrue(skips("\\S\\C"));
      assert.isTrue(skips("a\\C|b\\C"));
      assert.isTrue(skips("(?=\\S)\\C"));
      assert.isTrue(skips("a?b\\C"));
    });

    it("doesn't tell it when a match can start with anything", () => {
      assert.isFalse(skips("\\C"));
      assert.isFalse(skips("^\\C"));
      assert.isFalse(skips("a?\\C"));
      assert.isFalse(skips("a|\\C"));
    });

    it("doesn't tell it at items that PCRE2 gives up at", () => {
      assert.isFalse(skips("[^a]\\C"));
      assert.isFalse(skips("\\p{L}\\C"));
      assert.isFalse(skips("(?(?=a)a|b)\\C"));
    });

    it("looks past ^ without multiline, but not with it", () => {
      assert.isTrue(skips("(?:^|\\K)(*COMMIT)a\\C"));
      assert.isFalse(
        skips("(?:^|\\K)(*COMMIT)a\\C", {multiline: true, unicode: true}),
      );
    });

    it("forgets the first character at an optional backreference right after it or other backreferences", () => {
      assert.isTrue(skips("()(*COMMIT)a\\1\\C"));
      assert.isFalse(skips("()(*COMMIT)a\\1?\\C"));
      assert.isFalse(skips("()(*COMMIT)a(?i)\\1*\\C"));
      assert.isTrue(skips("()(*COMMIT)a\\1+\\C"));
      assert.isFalse(skips("()(*COMMIT)a\\1+\\1?\\C"));
      assert.isFalse(skips("()(*COMMIT)a\\1{2}\\1*\\C"));
      assert.isTrue(skips("()(*COMMIT)ab\\1?\\C"));
    });

    it("reads the UTF start verb", () => {
      assert.isTrue(skips("(*UTF)\\S\\C", {}));
      assert.isTrue(skips("(*UTF)(?=\\W)", {}));
      assert.isFalse(skips("(*UTF)x*", {}));
    });

    it("puts nothing without start optimizations", () => {
      assert.isFalse(skips("ab\\C+", {unicode: true, no_start_optimize: true}));
      assert.isFalse(skips("(*NO_START_OPT)ab\\C+"));
    });

    it("puts nothing without unicode or \\C", () => {
      assert.isFalse(skips("ab\\C+", {}));
      assert.isFalse(skips("ab\\S+"));
    });
  });
});
