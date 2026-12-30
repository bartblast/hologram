/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import {assert, defineRuntimeGlobals} from "../../support/helpers.mjs";

import RegexParser from "../../../../assets/js/erts/regex/regex_parser.mjs";

defineRuntimeGlobals();

// The parser calls putMinimumLength(), which puts the start option in front.
const minLength = (source, opts = {unicode: true}) =>
  RegexParser.parse(source, opts).items?.find(({name}) => name === "minLength")
    ?.value;

describe("RegexMinimumLength", () => {
  describe("putMinimumLength()", () => {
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
      assert.equal(minLength("(*UTF)a\\C+", {}), 2);
    });

    it("gives it for a backreference inside the group that it points to", () => {
      for (const opts of [{}, {unicode: true}]) {
        assert.equal(minLength("(aa|b\\1?)", opts), 2);
        assert.equal(minLength("(?<n>aa|b\\k<n>?)", opts), 2);
        assert.equal(minLength("(?<n>aa|b(?P=n)?)", opts), 2);
        assert.equal(minLength("(aa|b\\g{-1}?)", opts), 2);
        assert.equal(minLength("(aa|b\\g1?)", opts), 2);
        assert.equal(minLength("(aa|b\\g{1}?)", opts), 2);
      }
    });

    it("gives it for groups that reference each other", () => {
      assert.equal(minLength("(aa|b\\2?)(ccc|d\\1)", {}), 4);
      assert.equal(minLength("(aa|b\\g{+1}?)(ccc|d\\1)", {}), 4);
    });

    it("gives it for a backreference to a group that calls the one around it", () => {
      assert.equal(minLength("(aaaa|b(?2))(cccccc|d\\1|e)\\1", {}), 7);
      assert.equal(minLength("(?1)(aaaa|bb(?2))(cccc|d\\1?)", {}), 8);
    });

    it("gives it for a call to a group around it that the match isn't in", () => {
      assert.equal(minLength("(?2)(x|(bbbb|c(?1)))", {}), 5);
      assert.equal(minLength("(x|(bbbb|c(?1)))(?2)", {}), 5);
      assert.equal(minLength("(?&p)(?<e>x|(?<p>bbbb|c(?&e)))", {}), 5);
      assert.equal(minLength("(?2)(x|(bbbb|c(?1)))(z)\\3", {}), 7);
    });

    it("counts a group that is only in itself through calls", () => {
      assert.equal(minLength("(aaa|b(?1))", {}), 3);
      assert.equal(minLength("(aaa|b(?1)?)(c)\\2", {}), 3);
      assert.equal(minLength("(aaa|b(?1))(c)\\2", {}), 5);
    });

    it("gives none for a backreference outside the group that it points to", () => {
      assert.isUndefined(minLength("(ab)\\1", {}));
      assert.isUndefined(minLength("(ab|c)\\1?d", {}));
      assert.isUndefined(minLength("\\1(ab)", {}));
    });

    it("counts a single byte as a character without unicode", () => {
      assert.equal(minLength("(aa|\\C\\1?)\\C", {}), 3);
      assert.equal(minLength("(aa|b\\1?)\\C{1,2}", {}), 3);
      assert.isUndefined(minLength("(aa|\\C\\1?)\\C"));
      assert.isUndefined(minLength("(aa|b\\1?)\\C{1,2}"));
    });

    it("gives it for a risky pattern", () => {
      assert.equal(minLength("(?:a|aa){30}", {}), 30);
      assert.equal(minLength("(?:a|aa){30}"), 30);
      assert.equal(minLength("(ab)(?1)", {}), 4);
      assert.equal(minLength("(aa|b\\1?)(a+)+$", {}), 3);
      assert.equal(minLength("(?:a|aa){30}\\C+"), 31);
    });

    it("gives a least number of characters of 1 for a risky pattern", () => {
      assert.equal(minLength("(a+)+$", {}), 1);
      assert.isUndefined(minLength("(a|a)*$", {}));
    });

    it("gives the same for a risky pattern with and without auto-possessification", () => {
      const cases = [
        ["(a+)+b+c", 3],
        ["(a|a)*b{2,}c?d", 3],
        ["(?:a|aa){30}\\d+x*", 31],
        ["(a+b*)+$", 1],
        ["(\\w+\\s*)+(\\d{3,}-)\\2", 9],
      ];

      for (const [source, length] of cases) {
        assert.equal(minLength(source, {}), length, source);

        assert.equal(
          minLength(`(*NO_AUTO_POSSESS)${source}`, {}),
          length,
          source,
        );
      }
    });

    it("puts nothing without start optimizations", () => {
      const opts = {no_start_optimize: true};

      assert.isUndefined(minLength("ab\\C+", {...opts, unicode: true}));
      assert.isUndefined(minLength("(*NO_START_OPT)ab\\C+"));
      assert.isUndefined(minLength("(aa|b\\1?)", opts));
      assert.isUndefined(minLength("(*NO_START_OPT)(aa|b\\1?)", {}));
      assert.isUndefined(minLength("(?:a|aa){30}", opts));
      assert.isUndefined(minLength("(*NO_START_OPT)(?:a|aa){30}", {}));
    });

    it("puts nothing without unicode or \\C", () => {
      assert.isUndefined(minLength("ab\\C+", {}));
      assert.isUndefined(minLength("ab\\S+"));
    });
  });
});
