/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import {assert, defineRuntimeGlobals} from "../../support/helpers.mjs";

import RegexParser from "../../../../assets/js/erts/regex/regex_parser.mjs";

defineRuntimeGlobals();

// The parser calls putLaterCharacter(), which puts the start option in front.
// Returns the letter, with an i after it when its case doesn't matter, or any for
// any character.
const later = (source, opts = {}) => {
  const [first] = RegexParser.parse(source, opts).items ?? [];

  switch (first?.name) {
    case "laterAnyCharacter":
      return "any";

    case "laterCaselessCharacter":
      return String.fromCodePoint(first.value) + "i";

    case "laterCharacter":
      return String.fromCodePoint(first.value);

    default:
      return null;
  }
};

describe("RegexLaterCharacter", () => {
  describe("putLaterCharacter()", () => {
    it("finds the letter that PCRE2 looks for only after the start", () => {
      assert.equal(later("(?=m)\\w*M", {caseless: true}), "Mi");
      assert.equal(later("(?=A)b?a", {caseless: true}), "ai");
      assert.equal(later("(?=a)b?[A]", {caseless: true}), "Ai");
      assert.equal(later("(?=a)b?(A)", {caseless: true}), "Ai");
      assert.equal(later("(?=a)b?A+", {caseless: true}), "Ai");
      assert.equal(later("(?=a)b?A{2}", {caseless: true}), "Ai");
      assert.equal(later("(?=a)[ab]A", {caseless: true}), "Ai");
      assert.equal(later("(?=a)b?A|(?=a)c?A", {caseless: true}), "Ai");
    });

    it("tells whether the letter's case matters", () => {
      assert.equal(later("(?=a)(?i)b?A"), "Ai");
      assert.equal(later("(?=(?i)a)b?A"), "A");
      assert.equal(later("(?i:(?=a))b?A"), "A");
    });

    it("takes the first letter of a class", () => {
      assert.equal(later("(?=a)b?[Aa]", {caseless: true}), "Ai");
      assert.isNull(later("(?=a)b?[aA]", {caseless: true}));
    });

    it("finds the letter before an item that a match can go without", () => {
      assert.equal(later("(?=a)b?Ax?", {caseless: true}), "Ai");
      assert.equal(later("(?=a)b?As?", {caseless: true}), "Ai");
      assert.equal(later("(?=a)b?A(?:x|y)", {caseless: true}), "Ai");
      assert.equal(later("(?=a)b?A(?=b)", {caseless: true}), "Ai");
      assert.equal(later("(?=a)b?A(?(DEFINE)(b))", {caseless: true}), "Ai");
      assert.equal(
        later("(?=a)\\k<n>?A(?:(?<n>x)){0}", {caseless: true}),
        "Ai",
      );
    });

    it("finds the letter in each kind of group", () => {
      assert.equal(later("(?=b)c?(B|cB)", {caseless: true}), "Bi");
      assert.equal(later("(?=b)c?(?>B|B)", {caseless: true}), "Bi");
      assert.equal(later("(?=b)c?(?|B)", {caseless: true}), "Bi");
      assert.equal(later("(?=b)c?(?(?=b)B|B)", {caseless: true}), "Bi");
    });

    it("passes over what PCRE2 does before the lookahead", () => {
      assert.equal(later("\\b(?=a)b?A", {caseless: true}), "Ai");
      assert.equal(later("\\B(?=a)b?A", {caseless: true}), "Ai");
      assert.equal(later("(?!x)(?=a)b?A", {caseless: true}), "Ai");
      assert.equal(later("(?<!x)(?=a)b?A", {caseless: true}), "Ai");
      assert.equal(later("x{0}(?=a)b?A", {caseless: true}), "Ai");
    });

    it("looks into a repeated lookahead, but not into a group repeated with +", () => {
      assert.equal(later("(?=a)+b?A", {caseless: true}), "Ai");
      assert.equal(later("(?=a){1,2}b?A", {caseless: true}), "Ai");
      assert.equal(later("(?:(?=a)){2}b?A", {caseless: true}), "Ai");
      assert.isNull(later("(?:(?=a))+b?A", {caseless: true}));
    });

    it("takes the lookaround of a conditional for a part of the yes branch", () => {
      assert.isNull(later("(?=a)c?A(?(?=xb)x|yb)", {caseless: true}));
      assert.equal(later("(?=a)c?A(?(?=x)x|yb)", {caseless: true}), "Ai");
    });

    it("doesn't look into a possessive atomic group repeated with +", () => {
      assert.isNull(later("(?>(?=a))++b?A", {caseless: true}));
      assert.equal(later("(?>(?=a))+b?A", {caseless: true}), "Ai");
      assert.equal(later("(?>(?=a)){2,}+b?A", {caseless: true}), "Ai");
    });

    it("finds any character with the anchored option when no repeat with a variable count comes before the letter", () => {
      assert.equal(
        later("(?=a)(?:|b)A", {caseless: true, anchored: true}),
        "any",
      );
      assert.equal(
        later("(?=a)(?:|b){2}A", {caseless: true, anchored: true}),
        "any",
      );
      assert.equal(
        later("(?=a)b{0}(?:|b)A", {caseless: true, anchored: true}),
        "any",
      );
      assert.equal(
        later("(?=a)(?:|b)A+", {caseless: true, anchored: true}),
        "any",
      );
      assert.equal(
        later("(?=a)(?:|b)A{2,}", {caseless: true, anchored: true}),
        "any",
      );
      assert.equal(
        later("(?=a)(?:|b)(?:A)+", {caseless: true, anchored: true}),
        "any",
      );
    });

    it("finds the letter with the anchored option when a repeat with a variable count comes before it", () => {
      assert.equal(later("(?=a)b?A", {caseless: true, anchored: true}), "Ai");
      assert.equal(
        later("(?=ac?)(?:|b)A", {caseless: true, anchored: true}),
        "Ai",
      );
      assert.equal(
        later("(?=a)(?:|b?)A", {caseless: true, anchored: true}),
        "Ai",
      );
      assert.equal(
        later("(?=a)(?:|b)(?:A|A?A)", {caseless: true, anchored: true}),
        "Ai",
      );
      assert.equal(
        later("(?=a)(?!b?c)(?:|b)A", {caseless: true, anchored: true}),
        "Ai",
      );
      assert.equal(
        later("(?=a)(?<!b|cb?)(?:|b)A", {caseless: true, anchored: true}),
        "Ai",
      );
      assert.equal(
        later("(?=a)(?(DEFINE)(b?))(?:|b)A", {caseless: true, anchored: true}),
        "Ai",
      );
      assert.equal(
        later("(?=a)(?(?=b?)b)A", {caseless: true, anchored: true}),
        "Ai",
      );
      assert.equal(
        later("(?=a)(?:b?){0}(?:|b)A", {caseless: true, anchored: true}),
        "Ai",
      );
    });

    it("keeps the needed character", () => {
      const {items} = RegexParser.parse("(?=(?i)m)\\w*M", {});

      assert.deepEqual(items.slice(0, 2), [
        {type: "startOption", name: "laterCharacter", value: 0x4d},
        {type: "startOption", name: "neededCharacter", value: 0x4d},
      ]);
    });

    it("finds nothing when every match has another letter after it", () => {
      assert.isNull(later("(?=a)b?A(?=bc)", {caseless: true}));
      assert.isNull(later("(?=a)b?A(?:xb|yb)", {caseless: true}));
      assert.isNull(later("(?=a)b?A(b|cb)", {caseless: true}));
      assert.isNull(later("(?=a)b?A(?>b|b)", {caseless: true}));
      assert.isNull(later("(?=a)b?A(?|b)", {caseless: true}));
      assert.isNull(later("(?=a)b?A(?(?=x)b|b)", {caseless: true}));
      assert.isNull(later("(?=a)b?A[b-b]", {caseless: true}));
    });

    it("finds nothing when PCRE2 goes back to before the letter", () => {
      assert.isNull(later("(?=a)b?A?", {caseless: true}));
      assert.isNull(later("(?=a)b?(A)\\1{0}", {caseless: true}));
      assert.isNull(later("(?=a)b?A(?1)?(x)?", {caseless: true}));
      assert.isNull(later("((?=A))()c*[a](*COMMIT)\\1?", {caseless: true}));
      assert.isNull(later("(?=a)()b?Ac\\b\\1?", {caseless: true}));
      assert.isNull(later("(?=a)b?As?", {caseless: true, unicode: true}));
      assert.isNull(later("(?=a)b?A(?(DEFINE)(b))?", {caseless: true}));
      assert.isNull(
        later("(?J)(?=a)\\k<n>?A(?:(?<n>x)|(?<n>y)){0}", {caseless: true}),
      );
    });

    it("finds nothing with (*ACCEPT)", () => {
      assert.isNull(later("(?=a)b?A(?:x(*ACCEPT))?", {caseless: true}));
    });

    it("finds nothing when no lookahead at the start asks for one letter", () => {
      assert.isNull(later("b?A", {caseless: true}));
      assert.isNull(later("(?!a)b?A", {caseless: true}));
      assert.isNull(later("(?<=a)b?A", {caseless: true}));
      assert.isNull(later("(?<!a)+b?A", {caseless: true}));
      assert.isNull(later("(?=[ab])b?A", {caseless: true}));
      assert.isNull(later("(?=a|A)b?A", {caseless: true}));
      assert.isNull(later("(?=a)b?A|c?A", {caseless: true}));
    });

    it("finds nothing when the two aren't the cases of one letter", () => {
      assert.isNull(later("(?=a)b?a", {caseless: true}));
      assert.isNull(later("(?=a)b?C", {caseless: true}));
      assert.isNull(later("(?=a)b?A"));
      assert.isNull(later("(?=\\[)b?{", {caseless: true}));
      assert.isNull(later("(?=é)b?É", {caseless: true, unicode: true}));
    });

    it("finds nothing when PCRE2 knows what a match starts with", () => {
      assert.isNull(later("(?=a)A", {caseless: true}));
      assert.isNull(later("^(?=a)b?A", {caseless: true}));
    });

    it("finds nothing with start optimizations off", () => {
      assert.isNull(later("(*NO_START_OPT)(?=a)b?A", {caseless: true}));
      assert.isNull(
        later("(?=a)b?A", {caseless: true, no_start_optimize: true}),
      );
    });
  });
});
