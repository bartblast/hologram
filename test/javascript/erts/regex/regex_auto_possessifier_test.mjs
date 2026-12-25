"use strict";

import {assert, defineRuntimeGlobals} from "../../support/helpers.mjs";

import {autoPossessify} from "../../../../assets/js/erts/regex/regex_auto_possessifier.mjs";
import RegexParser from "../../../../assets/js/erts/regex/regex_parser.mjs";

defineRuntimeGlobals();

const quantifierModes = (value) => {
  if (value === null || typeof value !== "object") return [];

  const modes = Object.values(value).flatMap(quantifierModes);

  // eslint-disable-next-line hologram/no-term-field-access -- not a term
  return value.type === "quantifier" ? [value.mode, ...modes] : modes;
};

// Returns the modes of the pattern's quantifiers in pattern order, an outer one
// before the ones inside it. The verb keeps the parser from running the check.
const modesOf = (source, opts = {}) => {
  const ast = RegexParser.parse(`(*NO_AUTO_POSSESS)${source}`, {
    unicode: true,
  });

  autoPossessify(ast, {
    caseless: false,
    dotall: false,
    multiline: false,
    ucp: false,
    ungreedy: false,
    ...opts,
  });

  return quantifierModes(ast);
};

const assertModes = (cases) => {
  for (const [source, modes, opts] of cases) {
    assert.deepEqual(modesOf(source, opts), modes, source);
  }
};

describe("RegexAutoPossessifier", () => {
  describe("autoPossessify()", () => {
    it("changes no pattern without \\C", () => {
      assertModes([["a*b", ["greedy"]]]);
    });

    it("compares a repeat with the item after it", () => {
      assertModes([
        ["\\Ca*b", ["possessive"]],
        ["\\Ca*a", ["greedy"]],
        ["a*b\\C", ["possessive"]],
      ]);
    });

    it("changes a repeat at the end only when it's greedy", () => {
      assertModes([
        ["\\Ca*", ["possessive"]],
        ["\\Ca*?", ["lazy"]],
        ["\\Ca*?b", ["possessive"]],
        ["\\Ca*", ["greedy"], {ungreedy: true}],
        ["\\C(?U)a*", ["greedy"]],
        ["\\C(?U)a*?", ["possessive"]],
      ]);
    });

    it("changes every kind of repeat but one with a fixed count", () => {
      assertModes([
        ["\\Ca+b", ["possessive"]],
        ["\\Ca?b", ["possessive"]],
        ["\\Ca{1,3}b", ["possessive"]],
        ["\\Ca{2}b", ["greedy"]],
      ]);
    });

    it("looks through optional items", () => {
      assertModes([
        ["\\Ca*b*c", ["possessive", "possessive"]],
        ["\\Ca*b*a", ["greedy", "possessive"]],
        ["\\Ca*b{0}a", ["greedy", "greedy"]],
      ]);
    });

    it("checks each branch of a group that follows", () => {
      assertModes([
        ["\\Ca*(?:b|c)", ["possessive"]],
        ["\\Ca*(b|a)", ["greedy"]],
        ["\\Ca*(?:a|b)", ["greedy"]],
        ["\\Ca*(?>b)", ["possessive"]],
        ["\\Ca*(?:b)?c", ["possessive", "greedy"]],
        ["\\Ca*(?:b)?a", ["greedy", "greedy"]],
      ]);
    });

    it("goes on after the end of a group", () => {
      assertModes([
        ["\\C(a*)b", ["possessive"]],
        ["\\C(a*|c)a", ["greedy"]],
        ["\\C(?>a*)a", ["possessive"]],
        ["\\C(?=a*)a", ["possessive"]],
        ["\\C(?:a*)+b", ["greedy", "greedy"]],
        ["\\C(a*)b(?1)", ["greedy"]],
      ]);
    });

    it("stops at an item that can match without taking a character", () => {
      assertModes([
        ["\\Ca*(?=b)", ["greedy"]],
        ["\\Ca*\\bb", ["greedy"]],
        ["()\\Ca*\\1", ["greedy"]],
        ["\\Ca*(?(?=b)b)", ["greedy"]],
        ["\\Ca*\\C", ["greedy"]],
        ["\\Ca*(*sr:b)", ["greedy"]],
      ]);
    });

    it("stops at a loop that can go round without taking a character", () => {
      assertModes([
        ["\\Ca*(?:b|c)+", ["possessive", "greedy"]],
        ["\\Ca*(?:b|\\z)+", ["greedy", "greedy"]],
        ["\\Ca*(?:b|c?)+d", ["greedy", "greedy", "greedy"]],
        ["\\Ca*(?:b|c(*ACCEPT))+", ["possessive", "greedy"]],
        ["\\Ca*(?:b|(*ACCEPT)c)+", ["greedy", "greedy"]],
        ["\\Ca*(?:b|(?(?=c)c))+", ["greedy", "greedy"]],
        ["\\Ca*(?>b|\\z)+", ["possessive", "greedy"]],
        ["\\Ca*(?:b|\\z){2,}", ["possessive", "greedy"]],
        ["\\Ca*(?>|b){2,}", ["possessive", "greedy"]],
      ]);
    });

    it("changes repeats in the assertion of a conditional", () => {
      assertModes([
        ["(?(?=\\Ca*b)a*b|b)", ["possessive", "possessive"]],
        ["(?(?!a*b)\\C)", ["possessive"]],
      ]);
    });

    it("changes a repeat in a repeated group when it holds for each round", () => {
      assertModes([
        ["\\C(?:a*b){2}", ["greedy", "possessive"]],
        ["\\C(?:a*){2}b", ["greedy", "greedy"]],
      ]);
    });

    it("applies option settings up to the end of their group", () => {
      assertModes([
        ["\\Ca*A", ["possessive"]],
        ["\\Ca*A", ["greedy"], {caseless: true}],
        ["(?i)\\Ca*A", ["greedy"]],
        ["\\C(?i:b)a*A", ["possessive"]],
        ["\\C\\n*.", ["greedy"]],
        ["\\C\\R*.", ["possessive"]],
        ["\\C\\R*.", ["greedy"], {dotall: true}],
        ["\\C\\d*$", ["possessive"]],
        ["\\C\\h*$", ["greedy"], {multiline: true}],
      ]);
    });

    it("compares shorthands", () => {
      assertModes([
        ["\\C\\d*\\D", ["possessive"]],
        ["\\C\\d*\\w", ["greedy"]],
        ["\\C\\W*é", ["greedy"]],
        ["\\C\\W*é", ["possessive"], {ucp: true}],
        ["\\C\\S*\\s", ["possessive"], {ucp: true}],
      ]);
    });

    it("keeps ASCII shorthands and POSIX classes from ucp", () => {
      assertModes([
        ["(?aW)\\C\\W*é", ["greedy"], {ucp: true}],
        ["(?aD)\\C\\W*é", ["possessive"], {ucp: true}],
        ["(?a)\\C\\W*é", ["greedy"], {ucp: true}],
        ["(?a-aW)\\C\\W*é", ["possessive"], {ucp: true}],
        ["(?aP)\\C[[:^alpha:]]*é", ["greedy"], {ucp: true}],
        ["(?aT)\\C[[:^digit:]]*٣", ["greedy"], {ucp: true}],
        ["(?aT)\\C[[:^alpha:]]*é", ["possessive"], {ucp: true}],
      ]);
    });

    it("compares classes", () => {
      assertModes([
        ["\\C[aA-A]*\\h", ["possessive"]],
        ["\\C[é-éÉ]*\\p{So}", ["possessive"]],
        ["\\C[^é]*é", ["possessive"]],
        ["\\C[^é]*[éa]", ["greedy"]],
        ["\\C[ab]*[cd]", ["possessive"]],
        ["\\C[ab]*[bc]", ["greedy"]],
        ["\\C[ab]*\\d", ["possessive"]],
        ["\\C[^ā]*[ab]", ["greedy"]],
        ["\\C[[:^alpha:]]*é", ["greedy"]],
        ["\\C[[:^alpha:]]*é", ["possessive"], {ucp: true}],
      ]);
    });

    // PCRE2 has no low characters listed for [^ā], and an optional item passes
    // with that
    it("takes a negated class of high characters for an empty one when it's optional", () => {
      assertModes([
        ["\\C[ab]*[^āĂ]", ["greedy"]],
        ["\\C[ab]*[^āĂ]*c", ["possessive", "greedy"]],
      ]);
    });

    it("compares Unicode properties", () => {
      assertModes([
        ["\\C\\p{sc=Greek}*\\p{Latin}", ["possessive"]],
        ["\\C\\P{scx:Latin}*\\p{Latn}", ["possessive"]],
        ["\\C\\p{L}*\\p{N}", ["possessive"]],
        ["\\C\\p{L}*\\p{Lu}", ["greedy"]],
        ["\\C\\P{L}*\\p{Lu}", ["possessive"]],
        ["\\C\\p{Lu}*\\p{Ll}", ["possessive"]],
        ["\\C\\p{Lu}*\\p{Ll}", ["greedy"], {caseless: true}],
        ["\\C\\p{Xan}*\\p{P}", ["possessive"]],
        ["\\C\\p{Xwd}*\\p{P}", ["greedy"]],
        ["\\C\\p{Greek}*\\p{Latin}", ["possessive"]],
        ["\\C\\p{Greek}*\\p{Grek}", ["greedy"]],
        ["\\C\\p{Any}*a", ["greedy"]],
        ["\\C\\p{L}*1", ["possessive"]],
      ]);
    });

    it("stops after 1000 comparisons", () => {
      const modes = modesOf("\\C" + "a*b".repeat(1001));

      assert.equal(modes[998], "possessive");
      assert.equal(modes[999], "greedy");
    });

    it("counts the comparisons in every round of a repeated group", () => {
      const cases = [
        // One comparison a round
        ["(?:a*b){998}", "possessive"],
        ["(?:a*b){999}", "greedy"],
        ["(?:a*b){998,}", "possessive"],
        ["(?:a*b){999,}", "greedy"],
        ["(?:a*b){998,}+", "possessive"],
        ["(?:a*b){999,}+", "greedy"],
        ["(?:a*b){500,998}", "possessive"],
        ["(?:a*b){500,999}", "greedy"],
        // Up to four in each optional round, which can be the last one
        ["(?:a*b*){0,250}", "possessive"],
        ["(?:a*b*){0,251}", "greedy"],
        // A lookaround without a max goes one round past the min
        ["(?=a*b){998}", "possessive"],
        ["(?=a*b){999}", "greedy"],
        ["(?=a*b){997,}", "possessive"],
        ["(?=a*b){998,}", "greedy"],
        // PCRE2 ignores the repeat of a group that never matches
        ["(?(DEFINE)a*b){999}", "possessive"],
        ["(?(VERSION>=99)a*b){999}", "possessive"],
        ["(?(VERSION>=10)a*b){999}", "greedy"],
        // PCRE2 checks a class with a fixed count too, unless it's possessive
        ["(?:[ab]{2}c){998}", "possessive"],
        ["(?:[ab]{2}c){999}", "greedy"],
        ["(?:[ab]{2}+c){999}", "possessive"],
        // PCRE2 writes \d{1,3}+ as (?>\d\d{0,2}) and checks the second repeat
        ["(?:\\d{1,3}+c){998}", "possessive"],
        ["(?:\\d{1,3}+c){999}", "greedy"],
        ["(?:a{1,3}+c){999}", "possessive"],
        ["(?:[ab]{1,3}+c){999}", "possessive"],
        // The same goes for a caseless character with more than two case forms
        ["(?i:k{1,3}+c){998}", "possessive"],
        ["(?i:k{1,3}+c){999}", "greedy"],
        ["(?i:[^s]{1,3}+c){999}", "greedy"],
        ["(?i:a{1,3}+c){999}", "possessive"],
        // PCRE2 checks what follows an optional call
        ["(?:a*(?1)?b){499}", "possessive"],
        ["(?:a*(?1)?b){500}", "greedy"],
        ["(?:a*(?1)b){998}", "possessive"],
        // PCRE2 doesn't look into a loop that can end at an (*ACCEPT)
        ["(?:a*(?:b|(*ACCEPT)c)+d){998}", "possessive"],
        ["(?:a*(?:b|(*ACCEPT)c)+d){999}", "greedy"],
      ];

      for (const [group, lastMode] of cases) {
        assert.equal(
          modesOf(`x${group}c|\\C[^é]*é|(y)`).at(-1),
          lastMode,
          group,
        );
      }
    });

    it("gives up on nested repeats that grow without end", () => {
      assertModes([
        ["\\C(?:(?:a*b){65535}){65535}", ["greedy", "greedy", "greedy"]],
        ["\\C(?:(?:a*b){0,65535}){0,65535}", ["greedy", "greedy", "greedy"]],
      ]);
    });
  });
});
