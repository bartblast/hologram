/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import {assert, defineRuntimeGlobals} from "../../support/helpers.mjs";

import RegexParser from "../../../../assets/js/erts/regex/regex_parser.mjs";

defineRuntimeGlobals();

// The parser calls putNeededCharacter(), which puts the start option in front.
// Returns the character, with an i after it when its case variants count too.
const needed = (source, opts = {}) => {
  const [first] = RegexParser.parse(source, opts).items ?? [];

  switch (first?.name) {
    case "neededCaselessCharacter":
      return String.fromCodePoint(first.value) + "i";

    case "neededCharacter":
      return String.fromCodePoint(first.value);

    default:
      return null;
  }
};

describe("RegexNeededCharacter", () => {
  describe("putNeededCharacter()", () => {
    it("finds the last character that every match has", () => {
      assert.equal(needed("a+b"), "b");
      assert.equal(needed("a+bc"), "c");
      assert.equal(needed("a+b\\d"), "b");
      assert.equal(needed("a+bc?"), "b");
      assert.equal(needed("a+b\\w*"), "b");
      assert.equal(needed("\\s*,\\s*"), ",");
      assert.equal(needed("a+(b)"), "b");
      assert.equal(needed("a+(?:b)"), "b");
      assert.equal(needed("a+(?>b)"), "b");
      assert.equal(needed("a+(?i:x)?(?-i:b)"), "b");
      assert.equal(needed("a+b+"), "b");
      assert.equal(needed("a+(?:bc?)+"), "b");
      assert.equal(needed("a+b{2}"), "b");
      assert.equal(needed("a+[b]"), "b");
    });

    it("counts a limited repeat that can vary in length", () => {
      assert.equal(needed("a?b"), "b");
      assert.equal(needed("a??b"), "b");
      assert.equal(needed("a{1,9}b"), "b");
      assert.equal(needed("(a?){20}b"), "b");
      assert.equal(needed("(\\w{1,9}){1,9}@"), "@");
    });

    it("finds nothing in a pattern without a repeat that can vary before the character", () => {
      assert.isNull(needed("ab"));
      assert.isNull(needed("ab+"));
      assert.isNull(needed("(?:ab+)+"));
      assert.isNull(needed("a{9}b"));
      assert.isNull(needed("(?:a{2}){3}b"));
    });

    it("counts a repeat in a part that a match can go without", () => {
      assert.equal(needed("(?:a+)?b"), "b");
      assert.equal(needed("(?=.*a)b"), "b");
      assert.equal(needed("(?:a|c+)b"), "b");
      assert.equal(needed("(?(?=a+)c|d)b"), "b");
    });

    it("counts a call as a repeat", () => {
      assert.equal(needed("a(?R)?b"), "b");
      assert.equal(needed("(a)(?1)b"), "b");
    });

    it("doesn't count a character that a match can go without", () => {
      assert.isNull(needed("a+b?"));
      assert.isNull(needed("a+b*"));
      assert.isNull(needed("a+b{0}"));
      assert.isNull(needed("a+(?:bc)?"));
      assert.isNull(needed("a+(?:b|c)"));
      assert.isNull(needed("a+(?|b|c)"));
      assert.isNull(needed("a+(?=b)"));
      assert.isNull(needed("a+(?!b)"));
      assert.isNull(needed("a+(?<=b)"));
      assert.isNull(needed("a+(?<!b)"));
      assert.isNull(needed("(a)+(?(1)b|c)"));
      assert.isNull(needed("a+(?(DEFINE)b)"));
      assert.isNull(needed("a+|b"));
      assert.isNull(needed("a+[bc]"));
      assert.isNull(needed("a+[^b]"));
      assert.isNull(needed("a+[b-c]"));
    });

    it("finds nothing with (*ACCEPT)", () => {
      assert.isNull(needed("a+(*ACCEPT)b"));
      assert.isNull(needed("a+(?:(*ACCEPT)|c)b"));
      assert.isNull(needed("a+b(?(DEFINE)(*ACCEPT))"));
    });

    it("finds nothing with \\C", () => {
      assert.isNull(needed("\\C+b"));
      assert.isNull(needed("a+b(?=\\C)"));
    });

    it("finds nothing with start optimizations off", () => {
      assert.isNull(needed("(*NO_START_OPT)a+b"));
      assert.isNull(needed("a+b", {no_start_optimize: true}));
    });

    it("tells whether case matters", () => {
      assert.equal(needed("a+b", {caseless: true}), "bi");
      assert.equal(needed("a+(?i)b"), "bi");
      assert.equal(needed("(?i)a+(?-i)b"), "b");
      assert.equal(needed("(?i)a+(?^)b"), "b");
      assert.equal(needed("(?i)a+(?s-i)b"), "b");
      assert.equal(needed("a+(?i:b)"), "bi");
      assert.equal(needed("a+(?i:c)b"), "b");
      assert.equal(needed("a+((?i)c)b"), "b");
      assert.equal(needed("a+(?:c|(?i)d)b"), "b");
      assert.equal(needed("a+(?=(?i)c)b"), "b");
      assert.equal(needed("(?i)a+(?-i:c)b"), "bi");
    });
  });
});
