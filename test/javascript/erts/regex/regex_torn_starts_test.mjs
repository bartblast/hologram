/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import {assert, defineRuntimeGlobals} from "../../support/helpers.mjs";

import RegexParser from "../../../../assets/js/erts/regex/regex_parser.mjs";

defineRuntimeGlobals();

// The parser calls putTornStarts(), which puts the start options in front.
const startOption = (source, name, opts) =>
  RegexParser.parse(source, opts).items?.find((item) => item.name === name);

const minLength = (source, opts = {unicode: true}) =>
  startOption(source, "minLength", opts)?.value;

const skips = (source, opts = {unicode: true}) =>
  startOption(source, "skipsTornStart", opts) !== undefined;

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

    it("gives the least number of characters", () => {
      assert.equal(minLength("a\\C{2}"), 3);
      assert.equal(minLength("\\S*\\C{2}"), 2);
      assert.equal(minLength("ab?c\\C+"), 3);
      assert.equal(minLength("(?:ab|cde)\\C+"), 3);
      assert.equal(minLength("^(?=ab)cd\\b\\C+"), 3);
    });

    it("leaves out a least number of characters below 2", () => {
      assert.isUndefined(minLength("\\C+"));
      assert.isUndefined(minLength("a?\\C+"));
      assert.isUndefined(minLength("a\\C*"));
    });

    it("gives none with a single byte that isn't repeated, or repeated once with a limit", () => {
      assert.isUndefined(minLength("\\Cab"));
      assert.isUndefined(minLength("(?:\\C|ab)cd"));
      assert.isUndefined(minLength("\\C{1,2}ab"));
      assert.equal(minLength("\\C+ab"), 3);
      assert.equal(minLength("\\C{2}ab"), 4);
      assert.equal(minLength("\\C{0,2}ab"), 2);
    });

    it("multiplies the length of a repeated group", () => {
      assert.equal(minLength("(ab){3}\\C+"), 7);
      assert.equal(minLength("(?:ab){3,}\\C+"), 7);
      assert.equal(minLength("(?:ab)?\\C{2}"), 2);
      assert.equal(minLength("(ab){0}\\C{2}"), 2);
    });

    it("takes a conditional without a second branch for nothing", () => {
      assert.equal(minLength("(?(?=a)ab|cde)\\C+"), 3);
      assert.equal(minLength("(?(?=a)ab)\\C{2}"), 2);
    });

    it("adds the lengths of called groups", () => {
      assert.equal(minLength("(ab)(?1)\\C+"), 5);
      assert.equal(minLength("(?:(?1))\\C+(ab)"), 5);
      assert.equal(minLength("(?<n>ab)(?&n)\\C+"), 5);
    });

    it("takes the first group of a call to a name", () => {
      assert.equal(
        minLength("(?<n>abc)(?<n>d)(?&n)\\C+", {unicode: true, dupnames: true}),
        8,
      );
    });

    it("adds the lengths of backreferences", () => {
      assert.equal(minLength("(ab)\\1\\C+"), 5);
      assert.equal(minLength("(ab)\\1{2}\\C+"), 7);
      assert.equal(minLength("(ab)\\1?\\C+"), 3);
    });

    it("takes the shortest group of a backreference to a name", () => {
      assert.equal(
        minLength("(?<n>abc)(?<n>d)\\k<n>\\C+", {
          unicode: true,
          dupnames: true,
        }),
        6,
      );
    });

    it("ignores a branch that calls or references a group around it, except for the first one", () => {
      assert.equal(minLength("(aaa|b\\1?)\\C*"), 3);
      assert.equal(minLength("(aaa|b(?1))\\C*"), 3);
      assert.isUndefined(minLength("(b\\1?|aaa)\\C*"));
    });

    it("ignores a branch where a call to its own group is copied", () => {
      assert.equal(minLength("(aaaa|b(?1){1,2})\\C*"), 4);
      assert.equal(minLength("(aaaa|b(?1){2,})\\C*"), 4);
      assert.equal(minLength("(aaaa|b(?1){2,}+)\\C*"), 4);
      assert.equal(minLength("(aaaa|bb(?:(?1)){2})\\C*"), 4);
      assert.equal(minLength("(aaaa|bb(?:(?1){1}))\\C*"), 4);
      assert.equal(minLength("(aaaa|bb(?:(?1){1}?))\\C*"), 4);
    });

    it("counts a branch where a group is around the call to its own group", () => {
      assert.equal(minLength("(aaaa|bb(?1)+)\\C*"), 2);
      assert.equal(minLength("(aaaa|bb(?1)*)\\C*"), 2);
      assert.equal(minLength("(aaaa|bb(?1){1,2}+)\\C*"), 2);
      assert.equal(minLength("(aaaa|bb(?1){2}+)\\C*"), 2);
      assert.equal(minLength("(aaaa|bb(?:(?1)){1}+)\\C*"), 2);
      assert.equal(minLength("(aaaa|bb(?:(?1)){2}+)\\C*"), 2);
      assert.equal(minLength("(aaaa|bb(?:(?1)){2,}+)\\C*"), 2);
      assert.equal(minLength("(aaaa|bb(?:(?1){1}+))\\C*"), 2);
    });

    it("multiplies the length of a repeated call", () => {
      assert.equal(minLength("(ab)(?1){2,}\\C+"), 7);
      assert.equal(minLength("(ab)(?1){2}+\\C+"), 7);
      assert.equal(minLength("(ab)(?1)+\\C+"), 3);
    });

    it("looks at a call in a possessive repeat on its own", () => {
      assert.equal(minLength("(?1){1}+(?1)(aaa|b\\1?)\\C*"), 5);
      assert.equal(minLength("(?1)(?:(?1)){1}+(aaa|b\\1?)\\C*"), 5);
    });

    it("gives none with a repeated backreference to a group with a single byte", () => {
      assert.isUndefined(minLength("(\\C)?\\1*(aaa|b\\2?)\\C*"));
    });

    it("forgets the lengths of the groups after a referenced group", () => {
      assert.equal(minLength("(c\\2|b\\1?)(b\\2|aa)\\C*"), 3);
    });

    it("takes a backreference to groups with the same number for nothing", () => {
      assert.equal(minLength("(?|(ab)|(cd))\\1\\C+"), 3);
      assert.equal(minLength("(?|(ab)|cd)\\1\\C+"), 5);
    });

    it("gives none with (*ACCEPT)", () => {
      assert.isUndefined(minLength("ab\\C+(*ACCEPT)"));
    });

    it("gives none with a backreference to a group above 128", () => {
      assert.equal(minLength("(a)".repeat(128) + "\\128\\C+"), 130);
      assert.isUndefined(minLength("(a)".repeat(129) + "\\129\\C+"));
    });

    it("gives none after 1000 groups", () => {
      assert.equal(minLength("(?:(?:ab){499}){2}\\C+"), 1997);
      assert.isUndefined(minLength("(?:(?:ab){500}){2}\\C+"));
    });

    it("gives at most 65535", () => {
      assert.equal(minLength("(?:a{300}){300}\\C+"), 65535);
    });

    it("reads the UTF start verb", () => {
      assert.isTrue(skips("(*UTF)\\S\\C", {}));
      assert.equal(minLength("(*UTF)a\\C+", {}), 2);
    });

    it("puts nothing without start optimizations", () => {
      const opts = {unicode: true, no_start_optimize: true};

      assert.isFalse(skips("ab\\C+", opts));
      assert.isUndefined(minLength("ab\\C+", opts));
      assert.isFalse(skips("(*NO_START_OPT)ab\\C+"));
      assert.isUndefined(minLength("(*NO_START_OPT)ab\\C+"));
    });

    it("puts nothing without unicode or \\C", () => {
      assert.isFalse(skips("ab\\C+", {}));
      assert.isUndefined(minLength("ab\\C+", {}));
      assert.isFalse(skips("ab\\S+"));
      assert.isUndefined(minLength("ab\\S+"));
    });
  });
});
