"use strict";

import {assert, defineRuntimeGlobals} from "../../support/helpers.mjs";

import {buildRegexUnicode, NEW_LETTER} from "../../support/regex_unicode.mjs";

import ERTS from "../../../../assets/js/erts.mjs";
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
    unicode: opts.unicode ?? true,
  });

  autoPossessify(ast, {
    caseless: false,
    dotall: false,
    multiline: false,
    newlineType: "lf",
    ucp: false,
    ungreedy: false,
    unicode: true,
    ...opts,
  });

  return quantifierModes(ast);
};

const assertModes = (cases) => {
  for (const [source, modes, opts] of cases) {
    assert.deepEqual(modesOf(source, opts), modes, source);
  }
};

const parse = (operand) =>
  typeof operand === "string"
    ? RegexParser.parse(operand, {unicode: true})
    : structuredClone(operand);

// The trees of extended classes are built by hand from the ones of the classes in them
const operation = (operator, ...operands) => ({
  type: "classOperation",
  operator,
  operands: operands.map(parse),
});

const quantifier = (min, max, item) => ({
  type: "quantifier",
  min,
  max,
  mode: "greedy",
  item,
});

// Returns the mode of the first item, repeated unless it's a repeat already, in front of
// the next one. The call makes the check mark each repeat that PCRE2 makes possessive.
const repeatMode = (base, next, opts = {}) => {
  const node = parse(base);

  const repeat =
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    node.type === "quantifier" ? node : quantifier(0, null, node);

  autoPossessify(
    {type: "concatenation", items: [parse("(?R)"), repeat, parse(next)]},
    {newlineType: "lf", ucp: false, unicode: true, ...opts},
  );

  return repeat.mode;
};

const assertRepeatModes = (cases) => {
  for (const [base, next, mode, opts] of cases) {
    const message = JSON.stringify([base, next, opts]);
    assert.equal(repeatMode(base, next, opts), mode, message);
  }
};

describe("RegexAutoPossessifier", () => {
  describe("autoPossessify()", () => {
    describe("Unicode data", () => {
      const defaultData = ERTS.regexUnicode;

      afterEach(() => {
        ERTS.regexUnicode = defaultData;
      });

      it("reads the characters of properties from the data", () => {
        ERTS.regexUnicode = buildRegexUnicode([[0x62, 0x62, []], NEW_LETTER]);

        assertModes([
          ["\\C\\p{L}*\\x{88f}", ["greedy"]],
          ["\\C\\p{L}*b", ["possessive"]],
          ["\\C\\p{Xwd}*\\x{88f}", ["greedy"]],
          ["\\C\\w*\\x{88f}", ["greedy"], {ucp: true}],
          ["\\C[[:alpha:]]*\\x{88f}", ["greedy"], {ucp: true}],
          ["\\C[[:alpha:]]*b", ["possessive"], {ucp: true}],
          ["\\C[[:^alpha:]]*b", ["greedy"], {ucp: true}],
          ["\\C[[:^alpha:]]*\\x{88f}", ["possessive"], {ucp: true}],
        ]);
      });

      it("raises without the data", () => {
        ERTS.regexUnicode = null;

        for (const source of ["\\C\\p{L}*a", "\\C[\\p{L}1]*a"]) {
          assert.throws(
            () => modesOf(source),
            "The Unicode data of \\p{L} is not loaded",
          );
        }
      });
    });

    it("leaves a repeat alone when giving characters back never finds another match", () => {
      assertModes([
        ["a*b", ["greedy"]],
        ["\\S*\\s", ["greedy"]],
        ["\\V*\\v", ["greedy"]],
        ["\\H*\\h", ["greedy"]],
        [".*\\n", ["greedy"]],
        ["\\R*\\d", ["greedy"]],
        ["\\p{L}*\\p{N}", ["greedy"]],
        ["\\S*$", ["greedy"]],
        ["\\S*", ["greedy"]],
        ["[^\\n]*\\n", ["greedy"]],
        ["\\S*\\s", ["greedy"], {unicode: false}],
        ["\\Ca*b", ["greedy"], {unicode: false}],
      ]);
    });

    it("changes a repeat of an item that PCRE2 wrongly takes for disjoint from the next one", () => {
      assertModes([
        [".*\\R", ["possessive"], {unicode: true}],
        [".*\\R", ["possessive"], {unicode: false}],
        ["\\N*\\R", ["possessive"], {unicode: true}],
        ["\\N*\\R", ["possessive"], {unicode: false}],
        ["\\R*.", ["possessive"], {unicode: true}],
        ["\\R*.", ["possessive"], {unicode: false}],
        ["\\R*\\N", ["possessive"], {unicode: true}],
        ["\\R*\\N", ["possessive"], {unicode: false}],
        ["\\R*\\s", ["possessive"], {unicode: true}],
        ["\\R*\\s", ["possessive"], {unicode: false}],
        ["\\S*\\R", ["possessive"], {unicode: true}],
        ["\\S*\\R", ["possessive"], {unicode: false}],
        ["\\S*\\v", ["possessive"], {unicode: true}],
        ["\\S*\\v", ["possessive"], {unicode: false}],
        ["\\S*\\h", ["possessive"], {unicode: true}],
        ["\\S*\\h", ["possessive"], {unicode: false}],
        ["\\v*\\S", ["possessive"], {unicode: true}],
        ["\\v*\\S", ["possessive"], {unicode: false}],
        ["\\h*\\S", ["possessive"], {unicode: true}],
        ["\\h*\\S", ["possessive"], {unicode: false}],
        [".*\\R", ["greedy"], {dotall: true}],
        ["\\R*a?\\s", ["possessive", "greedy"]],
        ["\\R*(?:a|\\s)", ["possessive"]],
        ["(?:\\R*\\s){2}", ["greedy", "possessive"]],
      ]);
    });

    it("changes a repeat before a $ that the newline option lets match a character of it", () => {
      assertModes([
        ["\\S*$", ["possessive"], {newlineType: "any"}],
        ["\\S*\\Z", ["possessive"], {newlineType: "nul"}],
        ["\\S*$", ["possessive"], {newlineType: "nul"}],
        ["\\S*$", ["greedy"], {newlineType: "anycrlf"}],
        ["\\S*\\z", ["greedy"], {newlineType: "any"}],
        ["\\x00*$", ["possessive"], {newlineType: "nul"}],
        ["\\x00*$", ["greedy"], {newlineType: "any"}],
        ["a*$", ["greedy"], {newlineType: "nul"}],
        ["(*sr:\\x00*)$", ["possessive"], {newlineType: "nul"}],
        ["(*sr:\\S*)$", ["greedy"], {newlineType: "nul"}],
      ]);
    });

    it("changes a repeat of a property that PCRE2 wrongly takes for disjoint from the next one", () => {
      assertModes([
        ["\\w*\\p{Mn}", ["possessive"], {ucp: true}],
        ["\\x{301}*\\w", ["possessive"], {ucp: true}],
        ["\\s*\\p{Cf}", ["possessive"], {ucp: true}],
        ["\\P{L}*\\P{N}", ["possessive"]],
        ["\\p{Beng}*\\p{Deva}", ["possessive"]],
        ["\\w*\\z", ["greedy"], {ucp: true}],
      ]);
    });

    it("changes a repeat before an optional negated class that lists only characters past U+00FF", () => {
      assertModes([
        ["[ab]*[^\\x{100}\\x{200}]?+c", ["possessive", "possessive"]],
        ["[^\\x{100}\\x{200}]*[ab]?+\\x{100}", ["possessive", "possessive"]],
        ["[ab]*[^\\x{100}\\x{200}]c", ["greedy"]],
        ["[ab]*[\\x{100}\\x{200}]?c", ["greedy", "greedy"]],
      ]);
    });

    it("changes a repeat before an atomic group that PCRE2 forgets it entered", () => {
      assertModes([
        ["a*(?>b?|c)a", ["possessive", "greedy"]],
        ["a*(?:b?|c)?+a", ["possessive", "possessive", "greedy"]],
        ["a*(?:b?|c){1,2}+a", ["possessive", "possessive", "greedy"]],
        ["\\w*(?>-?|$)\\w", ["possessive", "greedy"]],
        ["a*(?>b)?+a", ["possessive", "possessive"]],
        ["a*(?>(?:b?|c)|d)a", ["possessive", "greedy"]],
        ["a*(?>c|b?)a", ["greedy", "greedy"]],
        ["a*(?>b|c)d", ["greedy"]],
        ["a*?(?>b?|c)a", ["lazy", "greedy"]],
        ["(?>a*|c)a", ["greedy"]],
      ]);
    });

    it("changes a repeat that a subroutine call can go on from", () => {
      assertModes([
        ["c(?R)a|a*", ["possessive"]],
        ["a*b(?R)?", ["possessive", "greedy"]],
        ["a*b(?R)?", ["possessive", "greedy"], {unicode: false}],
        ["(a*)b(?1)", ["greedy"]],
      ]);
    });

    it("compares characters by their case variants outside Unicode mode", () => {
      assertModes([
        ["a*A(?R)?", ["greedy", "greedy"], {caseless: true, unicode: false}],
        [
          "\\xe9*\\xc9(?R)?",
          ["possessive", "greedy"],
          {caseless: true, unicode: false},
        ],
        [
          "\\xe9*\\xc9(?R)?",
          ["greedy", "greedy"],
          {caseless: true, ucp: true, unicode: false},
        ],
        [
          "[xX]*\\p{N}(?R)?",
          ["possessive", "greedy"],
          {ucp: true, unicode: false},
        ],
        ["[kK]*\\p{N}(?R)?", ["greedy", "greedy"], {ucp: true, unicode: false}],
        ["[kK]*\\p{N}(?R)?", ["greedy", "greedy"], {unicode: false}],
        [
          "[\\xe9a]*\\xc9(?R)?",
          ["possessive", "greedy"],
          {caseless: true, unicode: false},
        ],
        ["[^\\xe9]*\\xe9(?R)?", ["possessive", "greedy"], {unicode: false}],
        ["[\\x00-\\xff]*\\d(?R)?", ["greedy", "greedy"], {unicode: false}],
      ]);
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
        ["\\C\\p{sc=Greek}*\\P{scx=Grek}", ["possessive"]],
        ["\\C\\p{Common}*\\P{Zyyy}", ["possessive"]],
        ["\\C\\p{L&}*\\P{LC}", ["possessive"]],
        ["\\C\\p{bc=AL}*\\p{bc=L}", ["greedy"]],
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

    it("compares a class with a high case variant outside Unicode mode", () => {
      const opts = {caseless: true, ucp: true, unicode: false};

      assertModes([
        ["c(?R)k|k*[[:^ascii:]]?", ["greedy", "possessive"], opts],
        ["c(?R)k|k*[^\\p{L}]?", ["possessive", "possessive"], opts],
        ["c(?R)k|k*[\\p{N}[:^ascii:]]?", ["possessive", "possessive"], opts],
      ]);
    });

    it("checks a repeated extended class against a character", () => {
      const either = operation("or", "[a]", "[b]");

      assert.equal(repeatMode(either, "c"), "possessive");
      assert.equal(repeatMode(either, "b"), "greedy");
    });

    it("describes a folded extended class by the characters past the low ones", () => {
      const none = operation("or", "[ab]", "[kl]");
      const any = operation("not", "[ab]");
      const listed = operation("or", "[\\x{100}\\x{200}]", "[k]");
      const compound = operation("or", "[\\p{L}]", "[\\p{N}]");

      assertRepeatModes([
        [none, "[0-9]", "possessive"],
        [none, "[k0-9]", "greedy"],
        ["[0-9]", none, "possessive"],
        ["[k0-9]", none, "greedy"],
        [any, "[ab]", "possessive"],
        [any, "[bc]", "greedy"],
        [operation("or", "[^a]", "[a]"), "\\z", "possessive"],
        [operation("or", "[^a]", "[b]"), "\\z", "greedy"],
        [listed, "[ab]", "possessive"],
        [listed, "[kl]", "greedy"],
        [compound, "-", "possessive"],
        [compound, "[-+]", "greedy"],
      ]);
    });

    it("combines the low characters of an operand that PCRE2 drops", () => {
      const all = "[\\x{0}-\\x{10ffff}]";
      const xor = operation("xor", "[^\\x{100}\\x{200}ab]", all);
      const negatedXor = operation("not", operation("xor", "[ab]", "[^bc]"));

      assertRepeatModes([
        [
          operation("and", "[\\x{100}\\x{200}kb]", "[^b]"),
          "[ab]",
          "possessive",
        ],
        [
          operation("subtract", "[\\x{100}\\x{200}kb]", "[b]"),
          "[ab]",
          "possessive",
        ],
        [xor, "[kl]", "possessive"],
        [xor, "[ac]", "greedy"],
        [negatedXor, "[bd]", "possessive"],
        [negatedXor, "[ad]", "greedy"],
      ]);
    });

    it("has no rule for a single character in an extended class", () => {
      assertRepeatModes([
        ["k", "\\p{N}", "possessive"],
        [operation("or", "[k]"), "\\p{N}", "greedy"],
        ["[bB]", "\\p{N}", "possessive"],
        [operation("or", "[bB]"), "\\p{N}", "greedy"],
      ]);
    });

    it("checks an extended class with a property only against a character", () => {
      const property = operation("or", "[\\p{L}]");

      assert.equal(repeatMode(property, "5"), "possessive");
      assert.equal(repeatMode(property, "[0-9]"), "greedy");
    });

    // PCRE2 keeps no low characters when none of the operands need them
    it("takes an extended class that lists only high characters for one without low ones", () => {
      const all = "[\\x{0}-\\x{10ffff}]";
      const none = "[^\\x{0}-\\x{10ffff}]";
      const high = "[^\\x{100}\\x{200}]";

      const cases = [
        [operation("or", high), "possessive"],
        [operation("xor", "[\\x{100}\\x{200}]", all), "possessive"],
        [
          operation("or", high, operation("and", "[\\p{L}]", none)),
          "possessive",
        ],
        [operation("or", high, operation("and", "[\\p{L}k]", none)), "greedy"],
        [operation("or", high, "[k]"), "greedy"],
        [operation("and", high, "[^k]"), "greedy"],
      ];

      for (const [item, mode] of cases) {
        assertRepeatModes([
          ["[ab]", quantifier(0, 1, item), mode],
          ["[ab]", item, "greedy"],
        ]);
      }
    });

    it("changes a repeat next to an extended class that lists only high characters without a call", () => {
      const high = operation("or", "[^\\x{100}\\x{200}]");
      const withLow = operation("and", "[^\\x{100}\\x{200}]", "[^k]");

      for (const [base, next, last, mode] of [
        ["[ab]", high, "c", "possessive"],
        [high, "[ab]", "\\x{100}", "possessive"],
        ["[ab]", withLow, "c", "greedy"],
      ]) {
        const repeat = quantifier(0, null, parse(base));
        const optional = {...quantifier(0, 1, parse(next)), mode: "possessive"};

        autoPossessify(
          {type: "concatenation", items: [repeat, optional, parse(last)]},
          {newlineType: "lf", ucp: false, unicode: true},
        );

        assert.equal(repeat.mode, mode);
      }
    });

    it("describes an extended class outside Unicode mode", () => {
      const notDigits = operation("not", "[\\d]");
      const either = operation("or", "[\\xe9]", "[\\xeb]");
      const word = operation("or", "[\\w]");

      assertRepeatModes([
        [notDigits, "\\d", "greedy"],
        [notDigits, "\\d", "possessive", {unicode: false}],
        [word, "[-+]", "possessive", {unicode: false}],
        [word, "[-+]", "greedy", {ucp: true, unicode: false}],
        // One byte per character
        [either, "[\\xe8\\xea]", "possessive", {unicode: false}],
        [either, "[\\xe9\\xea]", "greedy", {unicode: false}],
      ]);
    });

    it("checks an extended class with a fixed count too", () => {
      const either = operation("or", "[ab]", "[kl]");

      assertRepeatModes([
        [quantifier(2, 2, either), "[0-9]", "possessive"],
        [quantifier(2, 2, either), "[k0-9]", "greedy"],
      ]);
    });

    it("gives up on nested repeats that grow without end", () => {
      assertModes([
        ["\\C(?:(?:a*b){65535}){65535}", ["greedy", "greedy", "greedy"]],
        ["\\C(?:(?:a*b){0,65535}){0,65535}", ["greedy", "greedy", "greedy"]],
      ]);
    });
  });
});
