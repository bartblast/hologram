"use strict";

import {
  assert,
  assertRegexParseError,
  defineRuntimeGlobals,
} from "../../support/helpers.mjs";

import {buildRegexUnicode, NEW_LETTER} from "../../support/regex_unicode.mjs";

import ERTS from "../../../../assets/js/erts.mjs";
import HologramRuntimeError from "../../../../assets/js/errors/runtime_error.mjs";
import {walkAst} from "../../../../assets/js/erts/regex/regex_analyzer.mjs";
import RegexParser from "../../../../assets/js/erts/regex/regex_parser.mjs";

defineRuntimeGlobals();

// Factories for common AST nodes, keeping expected trees compact.
// Assertions about code point values keep raw node objects instead.
const concat = (...items) => ({type: "concatenation", items: items});

const grp = (number, content, name = null) => ({
  type: "group",
  number: number,
  name: name,
  content: content,
});

const lit = (char) => ({type: "literal", codePoint: char.codePointAt(0)});

const needed = (char) => ({
  type: "startOption",
  name: "neededCharacter",
  value: char.codePointAt(0),
});

const minLength = (length) => ({
  type: "startOption",
  name: "minLength",
  value: length,
});

const quant = (min, max, mode, item) => ({
  type: "quantifier",
  min: min,
  max: max,
  mode: mode,
  item: item,
});

const risky = (length) => ({
  type: "startOption",
  name: "riskyLength",
  value: length,
});

const range = (from, to) => ({
  type: "range",
  from: from.codePointAt(0),
  to: to.codePointAt(0),
});

describe("RegexParser", () => {
  describe("parse()", () => {
    describe("alpha assertions", () => {
      it("parses (*atomic:...) as atomic group", () => {
        assert.deepEqual(
          RegexParser.parse("(*atomic:a+)b"),
          concat(
            needed("b"),
            {type: "atomicGroup", content: quant(1, null, "greedy", lit("a"))},
            lit("b"),
          ),
        );
      });

      it("parses (*pla:...) as positive lookahead", () => {
        assert.deepEqual(RegexParser.parse("(*pla:a)"), {
          type: "lookaround",
          direction: "ahead",
          negated: false,
          atomic: true,
          content: lit("a"),
          lengths: null,
        });
      });

      it("parses (*positive_lookahead:...) as positive lookahead", () => {
        assert.deepEqual(RegexParser.parse("(*positive_lookahead:a)"), {
          type: "lookaround",
          direction: "ahead",
          negated: false,
          atomic: true,
          content: lit("a"),
          lengths: null,
        });
      });

      it("parses (*nla:...) as negative lookahead", () => {
        assert.deepEqual(RegexParser.parse("(*nla:a)"), {
          type: "lookaround",
          direction: "ahead",
          negated: true,
          atomic: true,
          content: lit("a"),
          lengths: null,
        });
      });

      it("parses (*plb:...) as positive lookbehind", () => {
        assert.deepEqual(RegexParser.parse("(*plb:a)"), {
          type: "lookaround",
          direction: "behind",
          negated: false,
          atomic: true,
          content: lit("a"),
          lengths: [1],
        });
      });

      it("parses (*nlb:...) as negative lookbehind", () => {
        assert.deepEqual(RegexParser.parse("(*nlb:a)"), {
          type: "lookaround",
          direction: "behind",
          negated: true,
          atomic: true,
          content: lit("a"),
          lengths: [1],
        });
      });

      it("parses (*napla:...) as non-atomic positive lookahead", () => {
        assert.deepEqual(RegexParser.parse("(*napla:a)"), {
          type: "lookaround",
          direction: "ahead",
          negated: false,
          atomic: false,
          content: lit("a"),
          lengths: null,
        });
      });

      it("parses (*naplb:...) as non-atomic positive lookbehind", () => {
        assert.deepEqual(RegexParser.parse("(*naplb:a)"), {
          type: "lookaround",
          direction: "behind",
          negated: false,
          atomic: false,
          content: lit("a"),
          lengths: [1],
        });
      });

      it("parses the long names of the non-atomic lookarounds", () => {
        assert.deepEqual(
          RegexParser.parse("(*non_atomic_positive_lookahead:a)"),
          RegexParser.parse("(*napla:a)"),
        );

        assert.deepEqual(
          RegexParser.parse("(*non_atomic_positive_lookbehind:a)"),
          RegexParser.parse("(*naplb:a)"),
        );
      });

      it("parses (?* as non-atomic positive lookahead", () => {
        assert.deepEqual(RegexParser.parse("(?*a)"), {
          type: "lookaround",
          direction: "ahead",
          negated: false,
          atomic: false,
          content: lit("a"),
          lengths: null,
        });
      });

      it("parses (?<* as non-atomic positive lookbehind", () => {
        assert.deepEqual(RegexParser.parse("(?<*a)"), {
          type: "lookaround",
          direction: "behind",
          negated: false,
          atomic: false,
          content: lit("a"),
          lengths: [1],
        });
      });

      it("parses (*sr:...) as script run", () => {
        assert.deepEqual(RegexParser.parse("(*sr:ab)"), {
          type: "scriptRun",
          atomic: false,
          content: concat(lit("a"), lit("b")),
        });
      });

      it("parses (*asr:...) as atomic script run", () => {
        assert.deepEqual(RegexParser.parse("(*asr:ab)"), {
          type: "scriptRun",
          atomic: true,
          content: concat(lit("a"), lit("b")),
        });
      });

      it("raises on unbounded alpha lookbehind", () => {
        assertRegexParseError(
          "(*plb:a*)b",
          "length of lookbehind assertion is not limited",
          2,
        );
      });

      it("raises on unknown alpha assertion name", () => {
        for (const [source, position] of [
          ["(*foo:a)", 5],
          ["(*pL:a)", 4],
          ["(*constructor:a)", 13],
        ]) {
          assertRegexParseError(
            source,
            "(*alpha_assertion) not recognized",
            position,
          );
        }
      });

      it("raises on alpha assertion without colon", () => {
        for (const [source, position] of [
          ["(*atomic)", 9],
          ["(*pla :a)", 6],
          ["(*pla😀:a)", 7],
        ]) {
          assertRegexParseError(
            source,
            "(*alpha_assertion) not recognized",
            position,
            {unicode: true},
          );
        }
      });

      it("raises on alpha assertion name at the end of the pattern", () => {
        assertRegexParseError("(*pl", "missing closing parenthesis", 4);
      });

      it("raises on alpha assertion name longer than 128 chars", () => {
        const name = "a".repeat(129);

        for (const [source, position] of [
          [`(*${name}:a)`, 131],
          [`(*${name})`, 131],
          [`(*${name}`, 131],
          [`(?(*${name}:a)b)`, 133],
        ]) {
          assertRegexParseError(
            source,
            "subpattern name is too long (maximum 128 code units)",
            position,
          );
        }
      });

      it("raises on unknown alpha assertion name of 128 chars", () => {
        assertRegexParseError(
          `(*${"a".repeat(128)}:a)`,
          "(*alpha_assertion) not recognized",
          130,
        );
      });
    });

    describe("anchors", () => {
      it("parses ^ as line start", () => {
        assert.deepEqual(RegexParser.parse("^"), {
          type: "anchor",
          kind: "lineStart",
        });
      });

      it("parses $ as line end", () => {
        assert.deepEqual(RegexParser.parse("$"), {
          type: "anchor",
          kind: "lineEnd",
        });
      });

      it("parses \\A as subject start", () => {
        assert.deepEqual(RegexParser.parse("\\A"), {
          type: "anchor",
          kind: "subjectStart",
        });
      });

      it("parses \\z as subject end", () => {
        assert.deepEqual(RegexParser.parse("\\z"), {
          type: "anchor",
          kind: "subjectEnd",
        });
      });

      it("parses \\Z as subject end before final newline", () => {
        assert.deepEqual(RegexParser.parse("\\Z"), {
          type: "anchor",
          kind: "subjectEndBeforeFinalNewline",
        });
      });

      it("parses \\b as word boundary", () => {
        assert.deepEqual(RegexParser.parse("\\b"), {
          type: "anchor",
          kind: "wordBoundary",
        });
      });

      it("parses \\B as non-word boundary", () => {
        assert.deepEqual(RegexParser.parse("\\B"), {
          type: "anchor",
          kind: "nonWordBoundary",
        });
      });

      it("parses \\G as match start", () => {
        assert.deepEqual(RegexParser.parse("\\G"), {
          type: "anchor",
          kind: "matchStart",
        });
      });

      it("parses anchors around literals", () => {
        assert.deepEqual(
          RegexParser.parse("^a$"),
          concat({type: "anchor", kind: "lineStart"}, lit("a"), {
            type: "anchor",
            kind: "lineEnd",
          }),
        );
      });

      it("raises when quantifier follows ^ anchor", () => {
        assertRegexParseError(
          "^*",
          "quantifier does not follow a repeatable item",
          2,
        );
      });

      it("raises when quantifier follows escape anchor", () => {
        assertRegexParseError(
          "\\A*",
          "quantifier does not follow a repeatable item",
          3,
        );
      });
    });

    describe("alternation", () => {
      it("parses two branches", () => {
        assert.deepEqual(RegexParser.parse("a|b"), {
          type: "alternation",
          branches: [lit("a"), lit("b")],
        });
      });

      it("parses three branches as a flat list", () => {
        assert.deepEqual(RegexParser.parse("a|b|c"), {
          type: "alternation",
          branches: [lit("a"), lit("b"), lit("c")],
        });
      });

      it("parses branches with multiple characters", () => {
        assert.deepEqual(RegexParser.parse("ab|cd"), {
          type: "alternation",
          branches: [concat(lit("a"), lit("b")), concat(lit("c"), lit("d"))],
        });
      });

      it("parses empty leading branch", () => {
        assert.deepEqual(RegexParser.parse("|a"), {
          type: "alternation",
          branches: [concat(), lit("a")],
        });
      });

      it("parses empty trailing branch", () => {
        assert.deepEqual(RegexParser.parse("a|"), {
          type: "alternation",
          branches: [lit("a"), concat()],
        });
      });
    });

    describe("auto-possessification", () => {
      const singleByte = {type: "singleByte"};

      const startOption = (name) => ({
        type: "startOption",
        name: name,
        value: null,
      });

      it("makes a repeat after \\C possessive when it can't match the next item", () => {
        assert.deepEqual(
          RegexParser.parse("\\Ca*b", {unicode: true}),
          concat(singleByte, quant(0, null, "possessive", lit("a")), lit("b")),
        );
      });

      it("makes a repeat before an item that PCRE2 wrongly takes for disjoint possessive", () => {
        const expected = concat(
          quant(0, null, "possessive", {type: "newlineSequence"}),
          {type: "shorthand", letter: "s", negated: false},
        );

        assert.deepEqual(
          RegexParser.parse("\\R*\\s", {unicode: true}),
          expected,
        );
        assert.deepEqual(RegexParser.parse("\\R*\\s"), expected);
      });

      it("keeps a repeat greedy without \\C", () => {
        assert.deepEqual(
          RegexParser.parse("a*b", {unicode: true}),
          concat(needed("b"), quant(0, null, "greedy", lit("a")), lit("b")),
        );
      });

      it("keeps a repeat greedy outside Unicode mode", () => {
        assert.deepEqual(
          RegexParser.parse("\\Ca*b"),
          concat(singleByte, quant(0, null, "greedy", lit("a")), lit("b")),
        );
      });

      it("keeps a repeat greedy with (*NO_AUTO_POSSESS)", () => {
        assert.deepEqual(
          RegexParser.parse("(*UTF)(*NO_AUTO_POSSESS)\\Ca*b"),
          concat(
            startOption("UTF"),
            startOption("NO_AUTO_POSSESS"),
            singleByte,
            quant(0, null, "greedy", lit("a")),
            lit("b"),
          ),
        );
      });

      it("reads the options and the start option verbs", () => {
        const mode = (source, opts) =>
          RegexParser.parse(source, opts).items.find(
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            ({type}) => type === "quantifier",
          ).mode;

        assert.equal(mode("(*UTF)\\Ca*A"), "possessive");
        assert.equal(mode("(*UTF)\\Ca*A", {caseless: true}), "greedy");
        assert.equal(mode("(*UTF)\\C\\R*.", {dotall: true}), "greedy");
        assert.equal(mode("(*UTF)\\C\\h*$", {multiline: true}), "greedy");
        assert.equal(mode("(*UTF)\\Ca*", {ungreedy: true}), "greedy");
        assert.equal(mode("(*UTF)\\C\\W*é"), "greedy");
        assert.equal(mode("(*UTF)\\C\\W*é", {ucp: true}), "possessive");
        assert.equal(mode("(*UTF)(*UCP)\\C\\W*é"), "possessive");
        assert.equal(mode("\\x00*$"), "greedy");
        assert.equal(mode("\\x00*$", {newline: "nul"}), "possessive");
        assert.equal(mode("(*NUL)\\x00*$"), "possessive");
        assert.equal(mode("(*UTF)(*UCP)\\x{301}*\\w"), "possessive");
        assert.equal(mode("(*NO_AUTO_POSSESS)\\R*\\s"), "greedy");
      });

      it("runs the check for an atomic group and a possessive repeat of a group", () => {
        const mode = (source, opts) =>
          RegexParser.parse(source, opts).items.find(
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            ({type}) => type === "quantifier",
          ).mode;

        assert.equal(mode("a*(?>b?|c)a"), "possessive");
        assert.equal(mode("a*(*atomic:b?|c)a"), "possessive");
        assert.equal(mode("a*(?:b?|c)?+a"), "possessive");
        assert.equal(mode("a*(?i:b?|c)?+a"), "possessive");
        assert.equal(mode("a*(b)?+a"), "possessive");
        assert.equal(mode("a*(?:b)? + a", {extended: true}), "possessive");
        assert.equal(mode("a*(?>c|b?)a"), "greedy");
      });

      it("reads the check's items and calls in the source", () => {
        for (const source of [
          ".*\\R",
          "\\S*\\v",
          "\\P{L}*\\P{N}",
          "\\p{Beng}*\\p{Deva}",
          "a*b(?R)?",
          "a*b(?0)?",
          "a*b()(?1)?",
          "a*b()(?-1)?",
          "a*b(?+1)?()",
          "a*b(?<x>)(?&x)?",
          "a*b(?<x>)(?P>x)?",
          "a*b()\\g<1>?",
        ]) {
          const {items} = RegexParser.parse(source);

          assert.equal(
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            items.find(({type}) => type === "quantifier").mode,
            "possessive",
            source,
          );
        }
      });

      it("reads the check's characters past U+00FF in the source", () => {
        for (const source of [
          "[ab]*[^\\x{100}\\x{200}]?+c",
          "[ab]*[^\\o{400}\\o{401}]?+c",
          "[ab]*[^\\400\\401]?+c",
          "[ab]*[^\\N{U+100}\\N{U+200}]?+c",
          "[ab]*[^ĀȀ]?+c",
        ]) {
          const {items} = RegexParser.parse(source, {unicode: true});

          assert.equal(
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            items.find(({type}) => type === "quantifier").mode,
            "possessive",
            source,
          );
        }
      });
    });

    describe("backreferences", () => {
      it("parses single-digit backreference", () => {
        assert.deepEqual(
          RegexParser.parse("(a)\\1"),
          concat(grp(1, lit("a")), {
            type: "backreference",
            number: 1,
            name: null,
          }),
        );
      });

      it("parses forward reference", () => {
        assert.deepEqual(
          RegexParser.parse("\\2(a)(b)"),
          concat(
            {type: "backreference", number: 2, name: null},
            grp(1, lit("a")),
            grp(2, lit("b")),
          ),
        );
      });

      it("parses multi-digit backreference when the group exists", () => {
        const groups = [..."abcdefghijkl"].map((char, index) =>
          grp(index + 1, lit(char)),
        );

        assert.deepEqual(
          RegexParser.parse("(a)(b)(c)(d)(e)(f)(g)(h)(i)(j)(k)(l)\\12"),
          concat(...groups, {type: "backreference", number: 12, name: null}),
        );
      });

      it("parses multi-digit escape as octal when the group doesn't exist", () => {
        assert.deepEqual(RegexParser.parse("\\12"), {
          type: "literal",
          codePoint: 10,
        });
      });

      it("parses multi-digit escape as octal when the group opens after it", () => {
        const groups = [..."abcdefghij"].map((char, index) =>
          grp(index + 1, lit(char)),
        );

        assert.deepEqual(
          RegexParser.parse("\\10(a)(b)(c)(d)(e)(f)(g)(h)(i)(j)"),
          concat({type: "literal", codePoint: 8}, ...groups),
        );
      });

      it("counts the groups of the current branch only in a branch reset", () => {
        const groups = [..."abcdefghij"].map((char, index) =>
          grp(index + 1, lit(char)),
        );

        assert.deepEqual(
          RegexParser.parse("(?|(a)(b)(c)(d)(e)(f)(g)(h)(i)(j)|\\10)"),
          {
            type: "branchResetGroup",
            content: {
              type: "alternation",
              branches: [concat(...groups), {type: "literal", codePoint: 8}],
            },
          },
        );
      });

      it("stops octal fallback at non-octal digit", () => {
        assert.deepEqual(
          RegexParser.parse("\\19"),
          concat({type: "literal", codePoint: 1}, lit("9")),
        );
      });

      it("binds quantifier to the literal digit after octal fallback", () => {
        assert.deepEqual(
          RegexParser.parse("\\19*"),
          concat(
            {type: "literal", codePoint: 1},
            quant(0, null, "greedy", lit("9")),
          ),
        );
      });

      it("parses octal fallback above \\377 in unicode mode", () => {
        assert.deepEqual(RegexParser.parse("\\777", {unicode: true}), {
          type: "literal",
          codePoint: 511,
        });
      });

      it("parses \\g with plain number", () => {
        assert.deepEqual(
          RegexParser.parse("(a)\\g1"),
          concat(grp(1, lit("a")), {
            type: "backreference",
            number: 1,
            name: null,
          }),
        );
      });

      it("parses \\g with braced number", () => {
        assert.deepEqual(
          RegexParser.parse("(a)\\g{1}"),
          concat(grp(1, lit("a")), {
            type: "backreference",
            number: 1,
            name: null,
          }),
        );
      });

      it("resolves \\g with negative relative number", () => {
        assert.deepEqual(
          RegexParser.parse("(a)(b)\\g{-1}"),
          concat(grp(1, lit("a")), grp(2, lit("b")), {
            type: "backreference",
            number: 2,
            name: null,
          }),
        );
      });

      it("resolves \\g with positive relative number", () => {
        assert.deepEqual(
          RegexParser.parse("\\g{+1}(a)"),
          concat(
            {type: "backreference", number: 1, name: null},
            grp(1, lit("a")),
          ),
        );
      });

      it("parses \\g with braced name", () => {
        assert.deepEqual(
          RegexParser.parse("(?<x>a)\\g{x}"),
          concat(grp(1, lit("a"), "x"), {
            type: "backreference",
            number: null,
            name: "x",
          }),
        );
      });

      it("resolves \\g with a negative relative number without delimiters", () => {
        assert.deepEqual(
          RegexParser.parse("(a)(b)\\g-1"),
          concat(grp(1, lit("a")), grp(2, lit("b")), {
            type: "backreference",
            number: 2,
            name: null,
          }),
        );
      });

      it("resolves \\g with a positive relative number without delimiters", () => {
        assert.deepEqual(
          RegexParser.parse("\\g+1(a)"),
          concat(
            {type: "backreference", number: 1, name: null},
            grp(1, lit("a")),
          ),
        );
      });

      it("resolves a relative \\g number against the running count in a branch reset", () => {
        assert.deepEqual(RegexParser.parse("(?|(a)(b)|(c)\\g-1)"), {
          type: "branchResetGroup",
          content: {
            type: "alternation",
            branches: [
              concat(grp(1, lit("a")), grp(2, lit("b"))),
              concat(grp(1, lit("c")), {
                type: "backreference",
                number: 1,
                name: null,
              }),
            ],
          },
        });
      });

      it("parses \\g with spaces and tabs around a braced number", () => {
        assert.deepEqual(
          RegexParser.parse("(a)\\g{ \t1\t }"),
          concat(grp(1, lit("a")), {
            type: "backreference",
            number: 1,
            name: null,
          }),
        );
      });

      it("parses \\g with spaces around a braced name", () => {
        assert.deepEqual(
          RegexParser.parse("(?<x>a)\\g{ x }"),
          concat(grp(1, lit("a"), "x"), {
            type: "backreference",
            number: null,
            name: "x",
          }),
        );
      });

      it("parses \\k with spaces around a braced name", () => {
        assert.deepEqual(
          RegexParser.parse("(?<x>a)\\k{ x }"),
          concat(grp(1, lit("a"), "x"), {
            type: "backreference",
            number: null,
            name: "x",
          }),
        );
      });

      it("parses \\k with angle-bracketed name", () => {
        assert.deepEqual(
          RegexParser.parse("(?<x>a)\\k<x>"),
          concat(grp(1, lit("a"), "x"), {
            type: "backreference",
            number: null,
            name: "x",
          }),
        );
      });

      it("parses \\k with quoted name", () => {
        assert.deepEqual(
          RegexParser.parse("(?<x>a)\\k'x'"),
          concat(grp(1, lit("a"), "x"), {
            type: "backreference",
            number: null,
            name: "x",
          }),
        );
      });

      it("parses \\k with braced name", () => {
        assert.deepEqual(
          RegexParser.parse("(?<x>a)\\k{x}"),
          concat(grp(1, lit("a"), "x"), {
            type: "backreference",
            number: null,
            name: "x",
          }),
        );
      });

      it("parses (?P=name) reference", () => {
        assert.deepEqual(
          RegexParser.parse("(?P<x>a)(?P=x)"),
          concat(grp(1, lit("a"), "x"), {
            type: "backreference",
            number: null,
            name: "x",
          }),
        );
      });

      it("parses forward named reference", () => {
        assert.deepEqual(
          RegexParser.parse("\\k<x>(?<x>a)"),
          concat(
            {type: "backreference", number: null, name: "x"},
            grp(1, lit("a"), "x"),
          ),
        );
      });

      it("raises on single-digit reference to non-existent group", () => {
        assertRegexParseError("\\1", "reference to non-existent subpattern", 2);
      });

      it("raises on multi-digit reference starting with 8 or 9", () => {
        assertRegexParseError(
          "\\89",
          "reference to non-existent subpattern",
          3,
        );
      });

      it("reports a multi-digit reference at its own position", () => {
        assertRegexParseError(
          "\\81(?<=\\81)",
          "reference to non-existent subpattern",
          10,
        );
      });

      it("raises on a number above 65535 starting with 8 or 9", () => {
        assertRegexParseError("\\80000", "subpattern number is too big", 6);
      });

      it("raises on octal fallback above \\377 in 8-bit mode", () => {
        assertRegexParseError(
          "\\777",
          "octal value is greater than \\377 in 8-bit non-UTF-8 mode",
          4,
        );
      });

      it("raises on \\g without reference", () => {
        assertRegexParseError(
          "\\g",
          "\\g is not followed by a braced, angle-bracketed, or quoted name/number or by a plain number",
          2,
        );
      });

      it("raises on \\g with empty braces", () => {
        assertRegexParseError("(a)\\g{}", "subpattern name expected", 6);
      });

      it("raises on \\g reference to non-existent group", () => {
        assertRegexParseError(
          "(a)\\g{2}",
          "reference to non-existent subpattern",
          8,
        );
      });

      it("raises on \\g relative reference before first group", () => {
        assertRegexParseError(
          "\\g{-1}",
          "reference to non-existent subpattern",
          2,
        );
      });

      it("raises on \\g{0} before other missing groups", () => {
        assertRegexParseError(
          "(a)\\g{0}\\5",
          "reference to non-existent subpattern",
          8,
        );
      });

      it("raises on \\g with a number without delimiters before the first group", () => {
        assertRegexParseError(
          "(a)\\g-2",
          "reference to non-existent subpattern",
          7,
        );
      });

      it("raises on a relative zero in braced \\g", () => {
        assertRegexParseError(
          "(a)\\g{-0}",
          "a relative value of zero is not allowed",
          5,
        );
      });

      it("raises on a relative zero in \\g without delimiters", () => {
        assertRegexParseError(
          "(a)\\g+0",
          "a relative value of zero is not allowed",
          7,
        );
      });

      it("raises on a too big number in braced \\g", () => {
        assertRegexParseError(
          "(a)\\g{99999}",
          "subpattern number is too big",
          5,
        );
      });

      it("raises on a too big number in \\g without delimiters", () => {
        assertRegexParseError(
          "(a)\\g99999",
          "subpattern number is too big",
          10,
        );
      });

      it("raises on a relative \\g number too big with the groups so far", () => {
        assertRegexParseError(
          "(a)\\g{+65535}",
          "subpattern number is too big",
          5,
        );
      });

      it("raises on braced \\g number without closing brace", () => {
        assertRegexParseError(
          "(a)\\g{1",
          "syntax error in subpattern number (missing terminator?)",
          7,
        );
      });

      it("raises on a sign without a number in braced \\g", () => {
        assertRegexParseError("(a)\\g{-}", "subpattern name expected", 6);
      });

      it("raises on braced \\k with only spaces", () => {
        assertRegexParseError("\\k{ }", "subpattern name expected", 4);
      });

      it("raises on a digit after a space in braced \\k", () => {
        assertRegexParseError(
          "\\k{ 1}",
          "subpattern name must start with a non-digit",
          5,
        );
      });

      it("raises on invalid character after a space in braced \\k", () => {
        assertRegexParseError(
          "(?<n>a)\\k{n x}",
          "syntax error in subpattern name (missing terminator?)",
          12,
        );
      });

      it("reports a missing name in braces past the spaces", () => {
        assertRegexParseError(
          "\\k{ x}",
          "reference to non-existent subpattern",
          4,
        );
      });

      it("raises on \\k without delimited name", () => {
        assertRegexParseError(
          "\\k",
          "\\k is not followed by a braced, angle-bracketed, or quoted name",
          2,
        );
      });

      it("raises on \\k reference to non-existent name", () => {
        assertRegexParseError(
          "(?<x>a)\\k<y>",
          "reference to non-existent subpattern",
          10,
        );
      });

      it("raises on (?P=) reference to non-existent name", () => {
        assertRegexParseError(
          "(?<x>a)(?P=y)",
          "reference to non-existent subpattern",
          11,
        );
      });

      it("raises on invalid character in \\k name", () => {
        assertRegexParseError(
          "(?<x>a)\\k<x*>",
          "syntax error in subpattern name (missing terminator?)",
          11,
        );
      });
    });

    describe("branch reset groups", () => {
      it("restarts group numbering in each branch", () => {
        assert.deepEqual(RegexParser.parse("(?|(a)|(b))"), {
          type: "branchResetGroup",
          content: {
            type: "alternation",
            branches: [grp(1, lit("a")), grp(1, lit("b"))],
          },
        });
      });

      it("continues numbering after the widest branch", () => {
        assert.deepEqual(
          RegexParser.parse("(?|(a)(b)|(c))(d)"),
          concat(
            {
              type: "branchResetGroup",
              content: {
                type: "alternation",
                branches: [
                  concat(grp(1, lit("a")), grp(2, lit("b"))),
                  grp(1, lit("c")),
                ],
              },
            },
            grp(3, lit("d")),
          ),
        );
      });

      it("parses single branch", () => {
        assert.deepEqual(RegexParser.parse("(?|(a))"), {
          type: "branchResetGroup",
          content: grp(1, lit("a")),
        });
      });

      it("allows duplicate names across branches", () => {
        assert.deepEqual(RegexParser.parse("(?|(?<x>a)|(?<x>b))"), {
          type: "branchResetGroup",
          content: {
            type: "alternation",
            branches: [grp(1, lit("a"), "x"), grp(1, lit("b"), "x")],
          },
        });
      });

      it("raises on duplicate names in the same branch", () => {
        assertRegexParseError(
          "(?|(?<x>a)(?<x>b))",
          "two named subpatterns have the same name (PCRE2_DUPNAMES not set)",
          15,
        );
      });

      it("raises on a name repeated or a number named twice, whichever PCRE2 finds first", () => {
        const sameName =
          "two named subpatterns have the same name (PCRE2_DUPNAMES not set)";

        const sameNumber =
          "different names for subpatterns of the same number are not allowed";

        for (const [source, message, position, opts] of [
          ["(?|(?<n>a)|(?<m>b))", sameNumber, 16],
          ["(?|(?<n>a)|(?<m>b))", sameNumber, 16, {dupnames: true}],
          ["(?|(?<n>a)|(b)(?<n>c))", sameName, 19],
          ["(?|(?<n>a)(?<m>b)|(?<m>c)(?<n>d))", sameNumber, 23],
          ["(?<n>a)(?|(?<m>b)|(?<n>c))", sameName, 23],
          // The first number of the name counts, also when the pair is there already
          ["(?J)(?|(?<n>a)(?<n>b)|(?-J)(x)(?<n>c))", sameName, 35],
        ]) {
          assertRegexParseError(source, message, position, opts);
        }
      });

      it("allows another name for a number when the name comes first", () => {
        for (const source of [
          "(?<n>a)(?|(?<m>b)|(?<n>c))",
          "(?<n>a)(?<m>b)(?|(?<n>c)|(?<m>d))",
          "(?|(?<n>a)(?<m>b)|(?<n>x)(?<n>c))",
          "(?|(?<n>a)(?<m>b)|(x)(?<n>c))",
        ]) {
          assert.doesNotThrow(() =>
            RegexParser.parse(source, {dupnames: true}),
          );
        }
      });
    });

    describe("character classes", () => {
      it("parses class with single characters", () => {
        assert.deepEqual(RegexParser.parse("[abc]"), {
          type: "class",
          negated: false,
          items: [lit("a"), lit("b"), lit("c")],
        });
      });

      it("parses negated class", () => {
        assert.deepEqual(RegexParser.parse("[^ab]"), {
          type: "class",
          negated: true,
          items: [lit("a"), lit("b")],
        });
      });

      it("parses range", () => {
        assert.deepEqual(RegexParser.parse("[a-z]"), {
          type: "class",
          negated: false,
          items: [range("a", "z")],
        });
      });

      it("parses range mixed with single characters", () => {
        assert.deepEqual(RegexParser.parse("[a-z0]"), {
          type: "class",
          negated: false,
          items: [range("a", "z"), lit("0")],
        });
      });

      it("parses non-ASCII BMP range", () => {
        assert.deepEqual(RegexParser.parse("[à-ü]"), {
          type: "class",
          negated: false,
          items: [{type: "range", from: 224, to: 252}],
        });
      });

      it("parses astral range", () => {
        assert.deepEqual(RegexParser.parse("[😀-😂]"), {
          type: "class",
          negated: false,
          items: [{type: "range", from: 128512, to: 128514}],
        });
      });

      it("parses leading - as literal", () => {
        assert.deepEqual(RegexParser.parse("[-a]"), {
          type: "class",
          negated: false,
          items: [lit("-"), lit("a")],
        });
      });

      it("parses trailing - as literal", () => {
        assert.deepEqual(RegexParser.parse("[a-]"), {
          type: "class",
          negated: false,
          items: [lit("a"), lit("-")],
        });
      });

      it("parses - after range as literal", () => {
        assert.deepEqual(RegexParser.parse("[a-z-0]"), {
          type: "class",
          negated: false,
          items: [range("a", "z"), lit("-"), lit("0")],
        });
      });

      it("parses leading ] as literal", () => {
        assert.deepEqual(RegexParser.parse("[]a]"), {
          type: "class",
          negated: false,
          items: [lit("]"), lit("a")],
        });
      });

      it("parses leading ] in negated class as literal", () => {
        assert.deepEqual(RegexParser.parse("[^]a]"), {
          type: "class",
          negated: true,
          items: [lit("]"), lit("a")],
        });
      });

      it("parses leading ] as range start", () => {
        assert.deepEqual(RegexParser.parse("[]-a]"), {
          type: "class",
          negated: false,
          items: [range("]", "a")],
        });
      });

      it("parses ^ not in first position as literal", () => {
        assert.deepEqual(RegexParser.parse("[a^]"), {
          type: "class",
          negated: false,
          items: [lit("a"), lit("^")],
        });
      });

      it("parses ^ after an \\E as negation", () => {
        assert.deepEqual(RegexParser.parse("[\\E^a]"), {
          type: "class",
          negated: true,
          items: [lit("a")],
        });
      });

      it("parses ^ after an empty quote as negation", () => {
        assert.deepEqual(RegexParser.parse("[\\Q\\E^]]"), {
          type: "class",
          negated: true,
          items: [lit("]")],
        });
      });

      it("parses ^ after a space in extended-more mode as negation", () => {
        assert.deepEqual(
          RegexParser.parse("(?xx)[ ^a]"),
          concat(
            {type: "optionSetting", reset: false, set: "xx", unset: ""},
            {type: "class", negated: true, items: [lit("a")]},
          ),
        );
      });

      it("parses second ^ as literal", () => {
        assert.deepEqual(RegexParser.parse("[^\\E^]"), {
          type: "class",
          negated: true,
          items: [lit("^")],
        });
      });

      it("parses quoted ^ as literal", () => {
        assert.deepEqual(RegexParser.parse("[\\Q^\\E]"), {
          type: "class",
          negated: false,
          items: [lit("^")],
        });
      });

      it("parses [ as literal", () => {
        assert.deepEqual(RegexParser.parse("[[]"), {
          type: "class",
          negated: false,
          items: [lit("[")],
        });
      });

      it("parses quantifier metacharacters as literals", () => {
        assert.deepEqual(RegexParser.parse("[*+]"), {
          type: "class",
          negated: false,
          items: [lit("*"), lit("+")],
        });
      });

      it("parses anchor and dot metacharacters as literals", () => {
        assert.deepEqual(RegexParser.parse("[.$^]"), {
          type: "class",
          negated: false,
          items: [lit("."), lit("$"), lit("^")],
        });
      });

      it("parses quantified class", () => {
        assert.deepEqual(
          RegexParser.parse("[ab]*"),
          quant(0, null, "greedy", {
            type: "class",
            negated: false,
            items: [lit("a"), lit("b")],
          }),
        );
      });

      it("parses POSIX class", () => {
        assert.deepEqual(RegexParser.parse("[[:alpha:]]"), {
          type: "class",
          negated: false,
          items: [{type: "posixClass", name: "alpha", negated: false}],
        });
      });

      it("parses negated POSIX class", () => {
        assert.deepEqual(RegexParser.parse("[[:^lower:]]"), {
          type: "class",
          negated: false,
          items: [{type: "posixClass", name: "lower", negated: true}],
        });
      });

      it("parses multiple POSIX classes", () => {
        assert.deepEqual(RegexParser.parse("[[:alpha:][:digit:]]"), {
          type: "class",
          negated: false,
          items: [
            {type: "posixClass", name: "alpha", negated: false},
            {type: "posixClass", name: "digit", negated: false},
          ],
        });
      });

      it("parses [ without POSIX shape as literal", () => {
        assert.deepEqual(
          RegexParser.parse("[[:a]]"),
          concat(
            {
              type: "class",
              negated: false,
              items: [lit("["), lit(":"), lit("a")],
            },
            lit("]"),
          ),
        );
      });

      it("parses [: before nested [: as literal", () => {
        assert.deepEqual(RegexParser.parse("[[:a[:digit:]]"), {
          type: "class",
          negated: false,
          items: [
            lit("["),
            lit(":"),
            lit("a"),
            {type: "posixClass", name: "digit", negated: false},
          ],
        });
      });

      it("parses POSIX shape after quoted [ as literals", () => {
        assert.deepEqual(RegexParser.parse("[\\Q[\\E:x:]"), {
          type: "class",
          negated: false,
          items: [lit("["), lit(":"), lit("x"), lit(":")],
        });
      });

      it("parses escaped characters", () => {
        assert.deepEqual(RegexParser.parse("[\\n\\t]"), {
          type: "class",
          negated: false,
          items: [
            {type: "literal", codePoint: 10},
            {type: "literal", codePoint: 9},
          ],
        });
      });

      it("parses \\b as backspace", () => {
        assert.deepEqual(RegexParser.parse("[\\b]"), {
          type: "class",
          negated: false,
          items: [{type: "literal", codePoint: 8}],
        });
      });

      it("parses hex escapes", () => {
        assert.deepEqual(RegexParser.parse("[\\x41]"), {
          type: "class",
          negated: false,
          items: [lit("A")],
        });
      });

      it("parses octal escapes", () => {
        assert.deepEqual(RegexParser.parse("[\\101]"), {
          type: "class",
          negated: false,
          items: [lit("A")],
        });
      });

      it("parses octal escapes above \\377 in unicode mode", () => {
        assert.deepEqual(RegexParser.parse("[\\777]", {unicode: true}), {
          type: "class",
          negated: false,
          items: [{type: "literal", codePoint: 511}],
        });
      });

      it("parses \\8 and \\9 as literal digits", () => {
        assert.deepEqual(RegexParser.parse("[\\8\\9]"), {
          type: "class",
          negated: false,
          items: [lit("8"), lit("9")],
        });
      });

      it("parses \\g and \\k as literal letters", () => {
        assert.deepEqual(RegexParser.parse("[\\g\\k]"), {
          type: "class",
          negated: false,
          items: [lit("g"), lit("k")],
        });
      });

      it("parses escaped dash as literal", () => {
        assert.deepEqual(RegexParser.parse("[\\-]"), {
          type: "class",
          negated: false,
          items: [lit("-")],
        });
      });

      it("parses range with escaped endpoints", () => {
        assert.deepEqual(RegexParser.parse("[\\x00-\\x1f]"), {
          type: "class",
          negated: false,
          items: [{type: "range", from: 0, to: 31}],
        });
      });

      it("parses shorthand escapes", () => {
        assert.deepEqual(RegexParser.parse("[\\d\\W]"), {
          type: "class",
          negated: false,
          items: [
            {type: "shorthand", letter: "d", negated: false},
            {type: "shorthand", letter: "w", negated: true},
          ],
        });
      });

      it("parses shorthand in negated class", () => {
        assert.deepEqual(RegexParser.parse("[^\\s]"), {
          type: "class",
          negated: true,
          items: [{type: "shorthand", letter: "s", negated: false}],
        });
      });

      it("parses - after shorthand before ] as literal", () => {
        assert.deepEqual(RegexParser.parse("[\\s-]"), {
          type: "class",
          negated: false,
          items: [{type: "shorthand", letter: "s", negated: false}, lit("-")],
        });
      });

      it("parses quoted metacharacters as literal members", () => {
        assert.deepEqual(RegexParser.parse("[\\Qa-b\\E]"), {
          type: "class",
          negated: false,
          items: [lit("a"), lit("-"), lit("b")],
        });
      });

      it("parses quoted ] as literal member", () => {
        assert.deepEqual(RegexParser.parse("[\\Q]\\E]"), {
          type: "class",
          negated: false,
          items: [lit("]")],
        });
      });

      it("parses quoted backslash as literal member", () => {
        assert.deepEqual(RegexParser.parse("[\\Q\\d\\E]"), {
          type: "class",
          negated: false,
          items: [lit("\\"), lit("d")],
        });
      });

      it("parses range with quoted start", () => {
        assert.deepEqual(RegexParser.parse("[\\Qa\\E-z]"), {
          type: "class",
          negated: false,
          items: [range("a", "z")],
        });
      });

      it("keeps quoted space literal in extended-more mode", () => {
        assert.deepEqual(
          RegexParser.parse("(?xx)[\\Q \\E]"),
          concat(
            {type: "optionSetting", reset: false, set: "xx", unset: ""},
            {type: "class", negated: false, items: [lit(" ")]},
          ),
        );
      });

      it("parses range over \\E before the dash", () => {
        assert.deepEqual(RegexParser.parse("[a\\E-c]"), {
          type: "class",
          negated: false,
          items: [range("a", "c")],
        });
      });

      it("parses range over \\E after the dash", () => {
        assert.deepEqual(RegexParser.parse("[a-\\Ec]"), {
          type: "class",
          negated: false,
          items: [range("a", "c")],
        });
      });

      it("parses range of one character", () => {
        assert.deepEqual(RegexParser.parse("[a-a]"), {
          type: "class",
          negated: false,
          items: [range("a", "a")],
        });
      });

      it("parses range to quoted ]", () => {
        assert.deepEqual(RegexParser.parse("[!-\\Q]\\E]"), {
          type: "class",
          negated: false,
          items: [range("!", "]")],
        });
      });

      it("parses range to quoted -", () => {
        assert.deepEqual(RegexParser.parse("[+-\\Q-\\E]"), {
          type: "class",
          negated: false,
          items: [range("+", "-")],
        });
      });

      it("parses range from -", () => {
        assert.deepEqual(RegexParser.parse("[--a]"), {
          type: "class",
          negated: false,
          items: [range("-", "a")],
        });
      });

      it("parses - before \\E and ] as literal", () => {
        assert.deepEqual(RegexParser.parse("[a-\\E]"), {
          type: "class",
          negated: false,
          items: [lit("a"), lit("-")],
        });
      });

      it("ends class at ] after - and \\E", () => {
        assert.deepEqual(
          RegexParser.parse("[!-\\E]]"),
          concat(
            {type: "class", negated: false, items: [lit("!"), lit("-")]},
            lit("]"),
          ),
        );
      });

      it("parses - before empty quote and ] as literal", () => {
        assert.deepEqual(RegexParser.parse("[a-\\Q\\E]"), {
          type: "class",
          negated: false,
          items: [lit("a"), lit("-")],
        });
      });

      it("parses - between two \\E as literal", () => {
        assert.deepEqual(RegexParser.parse("[a\\E-\\E]"), {
          type: "class",
          negated: false,
          items: [lit("a"), lit("-")],
        });
      });

      it("parses - after shorthand and before \\E as literal", () => {
        assert.deepEqual(RegexParser.parse("[\\d-\\E]"), {
          type: "class",
          negated: false,
          items: [{type: "shorthand", letter: "d", negated: false}, lit("-")],
        });
      });

      it("parses - after POSIX class before ] as literal", () => {
        assert.deepEqual(RegexParser.parse("[[:digit:]-]"), {
          type: "class",
          negated: false,
          items: [
            {type: "posixClass", name: "digit", negated: false},
            lit("-"),
          ],
        });
      });

      it("parses two - before \\E as literals", () => {
        assert.deepEqual(RegexParser.parse("[--\\E]"), {
          type: "class",
          negated: false,
          items: [lit("-"), lit("-")],
        });
      });

      it("parses range over space before the dash in extended-more mode", () => {
        assert.deepEqual(
          RegexParser.parse("(?xx)[a -c]"),
          concat(
            {type: "optionSetting", reset: false, set: "xx", unset: ""},
            {type: "class", negated: false, items: [range("a", "c")]},
          ),
        );
      });

      it("parses range over space after the dash in extended-more mode", () => {
        assert.deepEqual(
          RegexParser.parse("(?xx)[a- b]"),
          concat(
            {type: "optionSetting", reset: false, set: "xx", unset: ""},
            {type: "class", negated: false, items: [range("a", "b")]},
          ),
        );
      });

      it("parses range from escaped tab in extended-more mode", () => {
        assert.deepEqual(
          RegexParser.parse("(?xx)[\\t- b]"),
          concat(
            {type: "optionSetting", reset: false, set: "xx", unset: ""},
            {type: "class", negated: false, items: [range("\t", "b")]},
          ),
        );
      });

      it("parses - after ignored tab in extended-more mode as literal", () => {
        assert.deepEqual(
          RegexParser.parse("(?xx)[\t- b]"),
          concat(
            {type: "optionSetting", reset: false, set: "xx", unset: ""},
            {type: "class", negated: false, items: [lit("-"), lit("b")]},
          ),
        );
      });

      it("parses range from - over spaces in extended-more mode", () => {
        assert.deepEqual(
          RegexParser.parse("(?xx)[ - -a]"),
          concat(
            {type: "optionSetting", reset: false, set: "xx", unset: ""},
            {type: "class", negated: false, items: [range("-", "a")]},
          ),
        );
      });

      it("parses - before \\E, space and ] in extended-more mode as literal", () => {
        assert.deepEqual(
          RegexParser.parse("(?xx)[a-\\E ]"),
          concat(
            {type: "optionSetting", reset: false, set: "xx", unset: ""},
            {type: "class", negated: false, items: [lit("a"), lit("-")]},
          ),
        );
      });

      it("raises on unterminated class", () => {
        assertRegexParseError(
          "[abc",
          "missing terminating ] for character class",
          4,
        );
      });

      it("raises on class unterminated inside quote", () => {
        assertRegexParseError(
          "[\\Qa",
          "missing terminating ] for character class",
          4,
        );
      });

      it("raises on class closed only by literal ]", () => {
        assertRegexParseError(
          "[]",
          "missing terminating ] for character class",
          2,
        );
      });

      it("raises on range out of order", () => {
        assertRegexParseError(
          "[z-a]",
          "range out of order in character class",
          4,
        );
      });

      it("raises on unknown POSIX class name", () => {
        assertRegexParseError("[[:foo:]]", "unknown POSIX class name", 8);
      });

      it("raises on POSIX class used outside class", () => {
        assertRegexParseError(
          "[:alpha:]",
          "POSIX named classes are supported only within a class",
          9,
        );
      });

      it("raises on POSIX class name with space", () => {
        assertRegexParseError("[[:al pha:]]", "unknown POSIX class name", 11);
      });

      it("raises on POSIX class name with non-ASCII letter", () => {
        assertRegexParseError("[[:é:]]", "unknown POSIX class name", 6);
      });

      it("raises on POSIX class name with \\E", () => {
        assertRegexParseError("[[:alpha\\E:]]", "unknown POSIX class name", 12);
      });

      it("raises on POSIX class name with escaped ]", () => {
        assertRegexParseError("[[:a\\]b:]]", "unknown POSIX class name", 9);
      });

      it("raises on POSIX class name with escaped backslash", () => {
        assertRegexParseError("[[:a\\\\:]]", "unknown POSIX class name", 8);
      });

      it("raises on POSIX class name with [ before other terminator", () => {
        assertRegexParseError("[[:a[.b:]]", "unknown POSIX class name", 9);
      });

      it("raises on word start class with other members", () => {
        assertRegexParseError("[a[:<:]]", "unknown POSIX class name", 7);
      });

      it("raises on POSIX class name outside class with non-alphanumeric characters", () => {
        assertRegexParseError(
          "[:a-z:]",
          "POSIX named classes are supported only within a class",
          7,
        );
      });

      it("raises on [.name.] in class", () => {
        assertRegexParseError(
          "[[.a.]]",
          "POSIX collating elements are not supported",
          6,
        );
      });

      it("raises on [=name=] in class", () => {
        assertRegexParseError(
          "[[=a=]]",
          "POSIX collating elements are not supported",
          6,
        );
      });

      it("raises on [.name.] outside class", () => {
        assertRegexParseError(
          "[.a-z.]",
          "POSIX collating elements are not supported",
          7,
        );
      });

      it("raises on [=name=] outside class", () => {
        assertRegexParseError(
          "[=a=]",
          "POSIX collating elements are not supported",
          5,
        );
      });

      it("raises on range ending with [.name.] before the collating error", () => {
        assertRegexParseError(
          "[a-[.a.]]",
          "invalid range in character class",
          8,
        );
      });

      it("raises on range ending with unknown POSIX class before the name error", () => {
        assertRegexParseError(
          "[z-[:x:]]",
          "invalid range in character class",
          8,
        );
      });

      it("raises on [.name.] after shorthand and - before the collating error", () => {
        assertRegexParseError(
          "[\\d-[.a.]]",
          "invalid range in character class",
          4,
        );
      });

      it("raises on POSIX class as range endpoint", () => {
        assertRegexParseError(
          "[a-[:digit:]]",
          "invalid range in character class",
          12,
        );
      });

      it("parses \\N{U+hhhh} as range endpoints", () => {
        assert.deepEqual(
          RegexParser.parse("[\\N{ U+41 }-\\N{U+43}]", {unicode: true}),
          RegexParser.parse("[A-C]"),
        );
      });

      it("raises on \\N{U+hhhh} in class in 8-bit mode", () => {
        assertRegexParseError(
          "[\\N{U+41}]",
          "\\N{U+dddd} is supported only in Unicode (UTF) mode",
          9,
        );
      });

      it("raises on \\N in class", () => {
        assertRegexParseError("[\\N]", "\\N is not supported in a class", 3);
      });

      it("raises on \\N{name} form in class", () => {
        for (const source of ["[\\N{foo}]", "[\\N{2}]", "[\\N{}]", "[\\N{"]) {
          assertRegexParseError(
            source,
            "PCRE2 does not support \\F, \\L, \\l, \\N{name}, \\U, or \\u",
            4,
          );
        }
      });

      it("raises on \\R in class", () => {
        assertRegexParseError(
          "[\\R]",
          "escape sequence is invalid in character class",
          3,
        );
      });

      it("raises on \\X in class", () => {
        assertRegexParseError(
          "[\\X]",
          "escape sequence is invalid in character class",
          3,
        );
      });

      it("raises on \\C in class", () => {
        assertRegexParseError(
          "[\\C]",
          "escape sequence is invalid in character class",
          3,
        );
      });

      it("raises on assertion escapes in class", () => {
        for (const letter of ["A", "B", "G", "K", "Z", "z"]) {
          assertRegexParseError(
            `[\\${letter}]`,
            "escape sequence is invalid in character class",
            3,
          );
        }
      });

      it("raises on octal escape above \\377 in 8-bit mode", () => {
        assertRegexParseError(
          "[\\777]",
          "octal value is greater than \\377 in 8-bit non-UTF-8 mode",
          5,
        );
      });

      it("raises on unrecognized escape in class", () => {
        assertRegexParseError("[\\j]", "unrecognized character follows \\", 3);
      });

      it("raises on shorthand as range start", () => {
        assertRegexParseError("[\\d-a]", "invalid range in character class", 4);
      });

      it("raises on shorthand as range endpoint", () => {
        assertRegexParseError("[a-\\d]", "invalid range in character class", 5);
      });

      it("raises on POSIX class as range start", () => {
        assertRegexParseError(
          "[[:digit:]-a]",
          "invalid range in character class",
          11,
        );
      });

      it("raises on property as range start", () => {
        assertRegexParseError(
          "[\\p{L}-a]",
          "invalid range in character class",
          7,
        );
      });

      it("raises on shorthand and - separated by \\E", () => {
        assertRegexParseError(
          "[\\d\\E-a]",
          "invalid range in character class",
          6,
        );
      });

      it("raises on shorthand and - separated by space in extended-more mode", () => {
        assertRegexParseError(
          "(?xx)[\\d -a]",
          "invalid range in character class",
          10,
        );
      });

      it("raises right after the dash when skipped characters follow it", () => {
        assertRegexParseError(
          "[\\d-\\E\\Ea]",
          "invalid range in character class",
          4,
        );
      });

      it("raises on shorthand after shorthand and -", () => {
        assertRegexParseError(
          "[\\d-\\w]",
          "invalid range in character class",
          4,
        );
      });

      it("raises on \\N after shorthand and - before the range error", () => {
        assertRegexParseError(
          "[\\d-\\N]",
          "\\N is not supported in a class",
          6,
        );
      });

      it("raises on \\Z after shorthand and - before the range error", () => {
        assertRegexParseError(
          "[\\d-\\Z]",
          "escape sequence is invalid in character class",
          6,
        );
      });

      it("raises on range out of order over skipped characters", () => {
        assertRegexParseError(
          "[z\\E-\\Ea]",
          "range out of order in character class",
          8,
        );
      });

      it("raises on class unterminated after shorthand and -", () => {
        assertRegexParseError(
          "[\\d-",
          "missing terminating ] for character class",
          4,
        );
      });

      it("raises on class unterminated after - and quote start", () => {
        assertRegexParseError(
          "[a-\\Q",
          "missing terminating ] for character class",
          5,
        );
      });

      it("raises on class unterminated after - and space in extended-more mode", () => {
        assertRegexParseError(
          "(?xx)[a- ",
          "missing terminating ] for character class",
          9,
        );
      });

      it("parses word start class", () => {
        assert.deepStrictEqual(
          RegexParser.parse("[[:<:]]"),
          concat(
            {type: "anchor", kind: "wordBoundary"},
            {
              type: "lookaround",
              direction: "ahead",
              negated: false,
              atomic: true,
              content: {type: "shorthand", letter: "w", negated: false},
              lengths: null,
            },
          ),
        );
      });

      it("parses word end class", () => {
        assert.deepStrictEqual(
          RegexParser.parse("[[:>:]]"),
          concat(
            {type: "anchor", kind: "wordBoundary"},
            {
              type: "lookaround",
              direction: "behind",
              negated: false,
              atomic: true,
              content: {type: "shorthand", letter: "w", negated: false},
              lengths: [1],
            },
          ),
        );
      });

      it("applies quantifier after word start class to its lookaround", () => {
        assert.deepStrictEqual(
          RegexParser.parse("a[[:<:]]?b"),
          concat(
            needed("b"),
            lit("a"),
            {type: "anchor", kind: "wordBoundary"},
            quant(0, 1, "greedy", {
              type: "lookaround",
              direction: "ahead",
              negated: false,
              atomic: true,
              content: {type: "shorthand", letter: "w", negated: false},
              lengths: null,
            }),
            lit("b"),
          ),
        );
      });

      it("parses word start class with ucp option", () => {
        assert.deepStrictEqual(
          RegexParser.parse("[[:<:]]", {ucp: true}),
          concat(
            {type: "anchor", kind: "wordBoundary"},
            {
              type: "lookaround",
              direction: "ahead",
              negated: false,
              atomic: true,
              content: {type: "unicodeProperty", name: "Xwd", negated: false},
              lengths: null,
            },
          ),
        );
      });

      it("parses word end class with UCP start option", () => {
        assert.deepStrictEqual(
          RegexParser.parse("(*UCP)[[:>:]]"),
          concat(
            {type: "startOption", name: "UCP", value: null},
            {type: "anchor", kind: "wordBoundary"},
            {
              type: "lookaround",
              direction: "behind",
              negated: false,
              atomic: true,
              content: {type: "unicodeProperty", name: "Xwd", negated: false},
              lengths: [1],
            },
          ),
        );
      });
    });

    describe("comments", () => {
      it("skips comment", () => {
        assert.deepEqual(
          RegexParser.parse("a(?#c)b"),
          concat(lit("a"), lit("b")),
        );
      });

      it("skips empty comment", () => {
        assert.deepEqual(
          RegexParser.parse("a(?#)b"),
          concat(lit("a"), lit("b")),
        );
      });

      it("binds quantifier through comment to preceding item", () => {
        assert.deepEqual(
          RegexParser.parse("a(?#c)*"),
          quant(0, null, "greedy", lit("a")),
        );
      });

      it("raises on unterminated comment", () => {
        assertRegexParseError("a(?#bc", "missing ) after (?# comment", 6);
      });
    });

    describe("concatenation", () => {
      it("parses two characters", () => {
        assert.deepEqual(RegexParser.parse("ab"), concat(lit("a"), lit("b")));
      });

      it("parses three characters as a flat list", () => {
        assert.deepEqual(
          RegexParser.parse("abc"),
          concat(lit("a"), lit("b"), lit("c")),
        );
      });
    });

    describe("conditionals", () => {
      it("parses numeric condition", () => {
        assert.deepEqual(
          RegexParser.parse("(a)(?(1)b|c)"),
          concat(grp(1, lit("a")), {
            type: "conditional",
            condition: {kind: "group", number: 1, name: null},
            yes: lit("b"),
            no: lit("c"),
          }),
        );
      });

      it("parses condition without no-branch", () => {
        assert.deepEqual(
          RegexParser.parse("(a)(?(1)b)"),
          concat(grp(1, lit("a")), {
            type: "conditional",
            condition: {kind: "group", number: 1, name: null},
            yes: lit("b"),
            no: null,
          }),
        );
      });

      it("resolves relative numeric condition", () => {
        assert.deepEqual(
          RegexParser.parse("(a)(?(-1)b|c)"),
          concat(grp(1, lit("a")), {
            type: "conditional",
            condition: {kind: "group", number: 1, name: null},
            yes: lit("b"),
            no: lit("c"),
          }),
        );
      });

      it("parses angle-bracketed name condition", () => {
        assert.deepEqual(
          RegexParser.parse("(?<x>a)(?(<x>)b|c)"),
          concat(grp(1, lit("a"), "x"), {
            type: "conditional",
            condition: {kind: "group", number: null, name: "x"},
            yes: lit("b"),
            no: lit("c"),
          }),
        );
      });

      it("parses bare name condition", () => {
        assert.deepEqual(
          RegexParser.parse("(?<x>a)(?(x)b|c)"),
          concat(grp(1, lit("a"), "x"), {
            type: "conditional",
            condition: {kind: "group", number: null, name: "x"},
            yes: lit("b"),
            no: lit("c"),
          }),
        );
      });

      it("parses name starting with R as name condition", () => {
        assert.deepEqual(
          RegexParser.parse("(?<Rx>a)(?(Rx)b|c)"),
          concat(grp(1, lit("a"), "Rx"), {
            type: "conditional",
            condition: {kind: "group", number: null, name: "Rx"},
            yes: lit("b"),
            no: lit("c"),
          }),
        );
      });

      it("parses bare name condition with a non-ASCII letter", () => {
        assert.deepEqual(
          RegexParser.parse("(?<é>a)(?(é)b)", {unicode: true}),
          RegexParser.parse("(?<é>a)(?(<é>)b)", {unicode: true}),
        );
      });

      it("parses quoted name that has another meaning as a bare word", () => {
        for (const name of ["DEFINE", "R", "R1", "VERSION1"]) {
          for (const quoted of [`<${name}>`, `'${name}'`]) {
            const ast = RegexParser.parse(`(?<${name}>a)(?(${quoted})b)`);

            assert.deepEqual(ast.items[1].condition, {
              kind: "group",
              number: null,
              name: name,
            });
          }
        }
      });

      it("parses whole-pattern recursion condition", () => {
        assert.deepEqual(
          RegexParser.parse("(a)(?(R)b|c)"),
          concat(grp(1, lit("a")), {
            type: "conditional",
            condition: {kind: "recursion", number: null, name: null},
            yes: lit("b"),
            no: lit("c"),
          }),
        );
      });

      it("parses numeric recursion condition", () => {
        assert.deepEqual(
          RegexParser.parse("(a)(b)(?(R2)c|d)"),
          concat(grp(1, lit("a")), grp(2, lit("b")), {
            type: "conditional",
            condition: {kind: "recursion", number: 2, name: null},
            yes: lit("c"),
            no: lit("d"),
          }),
        );
      });

      it("parses recursion condition with a zero as any recursion", () => {
        const expected = RegexParser.parse("(?(R)a|b)");

        assert.deepEqual(RegexParser.parse("(?(R0)a|b)"), expected);
        assert.deepEqual(RegexParser.parse("(?(R00)a|b)"), expected);
      });

      it("parses condition on a group named like a recursion", () => {
        for (const word of ["R", "R0", "R1", "R99999"]) {
          for (const [start, end] of [
            [`(?<${word}>a)(?(`, ")b|c)"],
            // The group can come later
            ["(?=(?(", `)b|c)*)(?<${word}>a)`],
          ]) {
            assert.deepEqual(
              RegexParser.parse(`${start}${word}${end}`),
              RegexParser.parse(`${start}<${word}>${end}`),
            );
          }
        }
      });

      it("parses recursion condition when a group has another recursion's name", () => {
        const ast = RegexParser.parse("(?<R>a)(?<R01>b)(?(R1)c)");

        assert.deepEqual(ast.items[2].condition, {
          kind: "recursion",
          number: 1,
          name: null,
        });
      });

      it("parses named recursion condition", () => {
        assert.deepEqual(
          RegexParser.parse("(?<x>a)(?(R&x)b|c)"),
          concat(grp(1, lit("a"), "x"), {
            type: "conditional",
            condition: {kind: "recursion", number: null, name: "x"},
            yes: lit("b"),
            no: lit("c"),
          }),
        );
      });

      it("parses DEFINE condition", () => {
        assert.deepEqual(
          RegexParser.parse("(?(DEFINE)(?<x>a))(?&x)"),
          concat(
            risky(10),
            {
              type: "conditional",
              condition: {kind: "define"},
              yes: grp(1, lit("a"), "x"),
              no: null,
            },
            {type: "subroutine", number: null, name: "x"},
          ),
        );
      });

      it("parses assertion condition", () => {
        assert.deepEqual(RegexParser.parse("(?(?=a)ab|cd)"), {
          type: "conditional",
          condition: {
            kind: "assertion",
            assertion: {
              type: "lookaround",
              direction: "ahead",
              negated: false,
              atomic: true,
              content: lit("a"),
              lengths: null,
            },
          },
          yes: concat(lit("a"), lit("b")),
          no: concat(lit("c"), lit("d")),
        });
      });

      it("parses alpha assertion condition", () => {
        const equivalents = [
          ["(*pla:a)", "(?=a)"],
          ["(*positive_lookahead:a)", "(?=a)"],
          ["(*nla:a)", "(?!a)"],
          ["(*plb:a)", "(?<=a)"],
          ["(*negative_lookbehind:a)", "(?<!a)"],
        ];

        for (const [alpha, symbolic] of equivalents) {
          assert.deepEqual(
            RegexParser.parse(`(?(${alpha.slice(1)}b|c)`),
            RegexParser.parse(`(?(${symbolic.slice(1)}b|c)`),
          );
        }
      });

      it("parses assertion condition after what PCRE2 ignores", () => {
        const expected = RegexParser.parse("(?(?=a)a|b)");

        for (const ignored of [
          "(?#x)",
          "(?#x)(?#y)",
          "(?#x)\\E",
          "(?#x)\\Q\\E",
        ]) {
          assert.deepEqual(
            RegexParser.parse(`(?(${ignored.slice(1)}(?=a)a|b)`),
            expected,
          );
        }

        assert.deepEqual(
          RegexParser.parse("(?(?#x) #y\n(?=a)a|b)", {extended: true}),
          expected,
        );
      });

      it("parses VERSION condition with >=", () => {
        assert.deepEqual(RegexParser.parse("(?(VERSION>=10.4)a|b)"), {
          type: "conditional",
          condition: {kind: "version", gte: true, major: 10, minor: 4},
          yes: lit("a"),
          no: lit("b"),
        });
      });

      it("parses VERSION condition with =", () => {
        assert.deepEqual(RegexParser.parse("(?(VERSION=10.4)a|b)"), {
          type: "conditional",
          condition: {kind: "version", gte: false, major: 10, minor: 4},
          yes: lit("a"),
          no: lit("b"),
        });
      });

      it("parses VERSION condition with the biggest allowed numbers", () => {
        assert.deepEqual(RegexParser.parse("(?(VERSION>=1000.1000)a)"), {
          type: "conditional",
          condition: {kind: "version", gte: true, major: 1000, minor: 1000},
          yes: lit("a"),
          no: null,
        });
      });

      it("parses VERSION condition without minor version", () => {
        assert.deepEqual(RegexParser.parse("(?(VERSION>=10)a)"), {
          type: "conditional",
          condition: {kind: "version", gte: true, major: 10, minor: 0},
          yes: lit("a"),
          no: null,
        });
      });

      it("raises on more than two branches", () => {
        assertRegexParseError(
          "(?(1)a|b|c)(x)",
          "conditional subpattern contains more than two branches",
          0,
        );
      });

      it("raises on more than two branches at the last position PCRE2 kept in the branch", () => {
        for (const [source, position] of [
          ["x(?(?=)a|b|c)", 0],
          ["(x)\\1(?(?=a)a|b|c)", 5],
          ["(x)\\1\\1(?(?=a)a|b|c)", 5],
          ["(x)(?1)(?(?=a)a|b|c)", 6],
          ["(x)(?R)(?(?=a)a|b|c)", 6],
          ["(?<n>x)\\k<n>(?(?=a)a|b|c)", 10],
          ["(x)(?(1)y)(?(?=a)a|b|c)", 3],
          ["(x)(?(DEFINE)y)(?(?=a)a|b|c)", 6],
          ["(x)(?(+1)a|b|c)(y)", 4],
          ["(x)(?(01)a|b|c)", 4],
          // The offset starts at 0 in each branch, and an inner one doesn't change it
          ["(x)(?:\\1)(?(?=a)a|b|c)", 0],
          ["(x)\\1|(?(R)a|b|c)", 0],
          ["(x)\\1(?=(?(R)a|b|c))", 0],
          ["(x)(?(?=\\1)a|b|c)", 0],
          ["(x)(?(1)a\\1|b|c)", 3],
        ]) {
          assertRegexParseError(
            source,
            "conditional subpattern contains more than two branches",
            position,
          );
        }
      });

      it("raises on more than two branches after the errors that come later", () => {
        assertRegexParseError(
          "()(?(1)a|b|c)(",
          "missing closing parenthesis",
          14,
        );

        assertRegexParseError(
          "()(?(1)a|b|c)(?5)",
          "reference to non-existent subpattern",
          16,
        );
      });

      it("checks the branches past the second for other errors", () => {
        assertRegexParseError(
          "()(?(1)a|b|(?<=c*))",
          "length of lookbehind assertion is not limited",
          11,
        );
      });

      it("raises the error of the group that closes first when more groups have too many branches", () => {
        assertRegexParseError(
          "()(?(1)(?(DEFINE)a|b)|b|c)",
          "DEFINE subpattern contains more than one branch",
          10,
        );
      });

      it("raises on DEFINE with more than one branch", () => {
        assertRegexParseError(
          "(?(DEFINE)a|b)",
          "DEFINE subpattern contains more than one branch",
          3,
        );
      });

      it("raises on DEFINE with more than one branch after the errors that come later", () => {
        assertRegexParseError(
          "(?(DEFINE)a|b)(",
          "missing closing parenthesis",
          15,
        );
      });

      it("parses an assertion condition that starts with a newline", () => {
        const {condition} = RegexParser.parse("(?(?=\n)a)");

        assert.deepEqual(condition.assertion.content, lit("\n"));
      });

      it("raises on a condition that isn't an assertion", () => {
        const conditions = [
          "?:a)",
          "?>a)",
          "?*a)",
          "?<*a)",
          "?<n>a)",
          "?i)",
          "?1)",
          "?:a",
          "?=",
        ];

        for (const condition of conditions) {
          assertRegexParseError(
            `(?(${condition}`,
            "atomic assertion expected after (?( or (?(?C)",
            3,
          );
        }
      });

      it("raises on what can't be a condition after a comment", () => {
        const items = [
          ["\\Qa\\E", 7],
          ["\\Q", 7],
          ["\\", 8],
          [" (?=a)", 8],
          ["(1)", 8],
          ["(?:a)", 8],
          ["(?=", 8],
          ["😀", 9],
        ];

        for (const [item, position] of items) {
          assertRegexParseError(
            `(?(?#x)${item}`,
            "atomic assertion expected after (?( or (?(?C)",
            position,
            {unicode: true},
          );
        }

        assertRegexParseError("(?(?#x)", "missing closing parenthesis", 7);
        assertRegexParseError("(?(?#x", "missing ) after (?# comment", 6);
      });

      it("raises on an alpha condition that isn't an atomic lookaround", () => {
        const conditions = [
          ["*napla:a", 9],
          ["*naplb:a", 9],
          ["*atomic:a", 10],
          ["*sr:a", 6],
          ["*asr:a", 7],
          ["*scs:(1)a", 7],
          ["*scan_substring:(1)a", 18],
          ["*non_atomic_positive_lookahead:a", 33],
          ["*ACCEPT:a", 3],
          ["*F", 3],
          ["*:a", 3],
          ["*p", 3],
        ];

        for (const [condition, position] of conditions) {
          assertRegexParseError(
            // Without the closing parentheses there are too few chars after (*p
            condition === "*p" ? "(?(*p" : `(?(${condition})a)`,
            "atomic assertion expected after (?( or (?(?C)",
            position,
          );
        }
      });

      it("raises on a malformed alpha condition", () => {
        for (const [source, position] of [
          ["(?(*p:a)a)", 5],
          ["(?(*foo:a)a)", 7],
          ["(?(*pla)a)", 8],
        ]) {
          assertRegexParseError(
            source,
            "(*alpha_assertion) not recognized",
            position,
          );
        }

        assertRegexParseError("(?(*pla", "missing closing parenthesis", 7);

        assertRegexParseError(
          "(?(*plb:a+)b)",
          "length of lookbehind assertion is not limited",
          4,
        );
      });

      it("raises on a quantifier after an assertion condition", () => {
        for (const [source, position] of [
          ["(?(?=a)+b|c)", 8],
          ["(?(*pla:a)+b|c)", 11],
          ["(?(?#x)(?=a){2}b)", 15],
        ]) {
          assertRegexParseError(
            source,
            "quantifier does not follow a repeatable item",
            position,
          );
        }
      });

      it("raises on a condition with a wrong group number", () => {
        const missing = "reference to non-existent subpattern";
        const tooBig = "subpattern number is too big";
        const zero = "a relative value of zero is not allowed";

        for (const [source, message, position] of [
          ["(?(2)a|b)(x)", missing, 2],
          ["(?(20)a)", missing, 3],
          ["^(a)(?(+1)b|c)$", missing, 7],
          ["x(?(+33)a)", missing, 5],
          ["(?(65535)b)", missing, 6],
          // These are known before the rest of the pattern is parsed
          ["x(?(-33)a)", missing, 7],
          ["(a)(?(0)b)", missing, 7],
          ["(?(00)b)", missing, 5],
          ["(?(0x)a)", missing, 4],
          ["(?(-1", missing, 5],
          ["(?(65536)b)", tooBig, 8],
          ["(?(65536x)b)", tooBig, 8],
          ["(?(+0)b)", zero, 5],
          ["(?(-0)b)", zero, 5],
        ]) {
          assertRegexParseError(source, message, position);
        }
      });

      it("raises on a condition without a name", () => {
        for (const condition of [
          ")a)",
          "+a)b)",
          "-",
          " 1)a)",
          "!)a)",
          "é)b)",
        ]) {
          assertRegexParseError(
            `(?(${condition}`,
            "subpattern name expected",
            3,
          );
        }
      });

      it("raises on condition referencing non-existent name", () => {
        assertRegexParseError(
          "(?<x>a)(?(y)b|c)",
          "reference to non-existent subpattern",
          10,
        );
      });

      it("raises on recursion condition referencing non-existent group", () => {
        assertRegexParseError(
          "(?(R99)a)(b)",
          "reference to non-existent subpattern",
          3,
        );
      });

      it("raises on a too big recursion number in source order with other errors", () => {
        const tooBig = "subpattern number is too big";

        for (const [source, message, position] of [
          ["(?(R65536)a)", tooBig, 8],
          ["(?(R0065536)a)", tooBig, 10],
          ["(?(R99999999999)a)", tooBig, 8],
          ["(?(R65535)a)", "reference to non-existent subpattern", 3],
          ["(?(R65536)a)(?=\\K)", tooBig, 8],
          [
            "(?=\\K)(?(R65536)a)",
            "\\K is not allowed in lookarounds (but see PCRE2_EXTRA_ALLOW_LOOKAROUND_BSK)",
            18,
          ],
          ["(?(2)b)(?(R65536)a)", "reference to non-existent subpattern", 2],
          ["(?(R65536)a)(?(2)b)", tooBig, 8],
          ["(?(R)a|b|c)(?(R65536)a)", tooBig, 19],
        ]) {
          assertRegexParseError(source, message, position);
        }
      });

      it("raises on junk after condition number", () => {
        assertRegexParseError(
          "(?(1x)a)(x)",
          "missing closing parenthesis for condition",
          4,
        );
      });

      it("raises on condition at end of pattern", () => {
        assertRegexParseError("(?(", "missing closing parenthesis", 3);
      });

      it("raises on unterminated bare name condition", () => {
        assertRegexParseError(
          "(?(x",
          "syntax error in subpattern name (missing terminator?)",
          4,
        );
      });

      it("raises on a malformed VERSION condition", () => {
        for (const [source, position, opts] of [
          ["(?(VERSION>10)a)", 11],
          ["(?(VERSION =1)a|b)", 11],
          ["(?(VERSION1)a)", 11],
          ["(?<VERSION1>a)(?(VERSION1)b|c)", 25],
          ["(?(VERSION>=a)", 12],
          ["(?(VERSION=a1)", 12],
          ["(?(VERSION=\u{1F600})a)", 13, {unicode: true}],
          ["(?(VERSION>=1001)a)", 16],
          ["(?(VERSION>=10.1001)a)", 19],
          ["(?(VERSION>=10.99999)a)", 20],
          ["(?(VERSION>=10.)a|b)", 16],
          ["(?(VERSION>=10.", 15],
          ["(?(VERSION=1.2.3)a|b)", 15],
          ["(?(VERSION>=10", 14],
        ]) {
          assertRegexParseError(
            source,
            "syntax error or number too big in (?(VERSION condition",
            position,
            opts,
          );
        }
      });

      // PCRE2 wants 10 code units, which are bytes in UTF mode
      it("reads VERSION as a name near the end of the pattern", () => {
        const missingTerminator =
          "syntax error in subpattern name (missing terminator?)";

        assertRegexParseError("(?(VERSION1", missingTerminator, 11);

        assertRegexParseError("(?(VERSION\u00E9", missingTerminator, 11, {
          unicode: true,
        });

        assertRegexParseError(
          "(?(VERSION\u00E91",
          "syntax error or number too big in (?(VERSION condition",
          11,
          {unicode: true},
        );
      });

      it("raises on bare VERSION treated as name condition", () => {
        assertRegexParseError(
          "(?(VERSION)a)",
          "reference to non-existent subpattern",
          3,
        );
      });
    });

    // Most of these patterns end in a missing parenthesis, because the passes that
    // run after the parser recurse on the JS stack, which would overflow there.
    describe("deep nesting", () => {
      // The test functions run on the test runner's stack, and what comes after an
      // await starts on an empty one
      const assertUnclosed = async (source, opts = {}) => {
        await null;

        assertRegexParseError(
          source,
          "missing closing parenthesis",
          source.length,
          opts,
        );
      };

      it("parses deeply nested capturing groups", async () => {
        await null;

        const source = `${"(".repeat(1179)}a${")".repeat(1179)}`;
        let node = RegexParser.parse(source);

        for (let number = 1; number <= 1179; number++) {
          const {content, ...group} = node;

          assert.deepEqual(group, {type: "group", number: number, name: null});
          node = content;
        }

        assert.deepEqual(node, lit("a"));
      });

      // Each of these openers is nested alone
      const openers = {
        alternation: "(b|",
        "atomic group": "(?>",
        "atomic group in the (*atomic:...) form": "(*atomic:",
        "capturing group": "(",
        conditional: "(?(R)",
        "conditional with an assertion": "(?(?=a)",
        lookahead: "(?=",
        "lookahead in the (*pla:...) form": "(*pla:",
        lookbehind: "(?<=",
        "negative lookahead": "(?!",
        "non-atomic lookahead": "(?*",
        "non-atomic lookbehind": "(?<*",
        "script run": "(*sr:",
      };

      for (const [name, opener] of Object.entries(openers)) {
        it(`raises on 9,000 unclosed groups: ${name}`, async () => {
          await assertUnclosed(opener.repeat(9000));
        });
      }

      it("raises on 9,000 unclosed groups: named group", async () => {
        const names = Array.from({length: 9000}, (_item, index) => index);

        await assertUnclosed(names.map((name) => `(?<n${name}>`).join(""));
      });

      // PCRE2 allows at most 375 of these to be open, so they stand in plain groups
      const blockOpeners = {
        "atomic script run": "(*asr:",
        "branch reset group": "(?|",
        "non-capturing group": "(?:",
        "option group": "(?i:",
      };

      for (const [name, opener] of Object.entries(blockOpeners)) {
        it(`raises on 375 unclosed groups in 9,000 others: ${name}`, async () => {
          await assertUnclosed("(".repeat(9000) + opener.repeat(375));
        });
      }

      it("raises on unclosed groups nested in the assertion of a condition", async () => {
        await assertUnclosed(`(?(?=${"(".repeat(9000)}`);
      });

      it("raises on 9,000 unclosed groups with no_auto_capture", async () => {
        await assertUnclosed("(".repeat(9000), {no_auto_capture: true});
      });
    });

    describe("nesting limits", () => {
      // Closes the groups that the given openers leave open
      const nest = (openers) => {
        const openCount = openers.split("(").length - openers.split(")").length;

        return openers + ")".repeat(openCount);
      };

      // The test functions run on the test runner's stack, and what comes after an
      // await starts on an empty one
      const assertParses = async (source, opts = {}) => {
        await null;

        assert.doesNotThrow(() => RegexParser.parse(source, opts));
      };

      const assertRaises = async (source, message, position, opts = {}) => {
        await null;

        assertRegexParseError(source, message, position, opts);
      };

      describe("option blocks", () => {
        const message =
          "(?| and/or (?J: or (?x: parentheses are too deeply nested";

        // Each opener with the number of its chars that PCRE2 has read when it raises
        const openers = [
          ["branch reset group", "(?|", 2],
          ["non-capturing group", "(?:", 2],
          ["option group", "(?i:", 2],
          ["option group that unsets", "(?-i:", 2],
          ["option group with ^", "(?^:", 2],
          ["atomic script run", "(*asr:", 6],
          ["atomic script run, long form", "(*atomic_script_run:", 20],
          ["lookahead condition", "(?(?=", 5],
          ["negative lookahead condition", "(?(?!", 5],
          ["lookbehind condition", "(?(?<=", 6],
          ["negative lookbehind condition", "(?(?<!", 6],
          ["alpha lookahead condition", "(?(*pla:", 8],
          ["alpha lookbehind condition", "(?(*nlb:", 8],
        ];

        for (const [name, opener, length] of openers) {
          it(`allows 375 nested blocks: ${name}`, async () => {
            await assertParses(nest(opener.repeat(375)));
          });

          it(`raises on 376 nested blocks: ${name}`, async () => {
            await assertRaises(
              nest(opener.repeat(376)),
              message,
              375 * opener.length + length,
            );
          });
        }

        it("counts all the kinds together", async () => {
          const openers = "(?:(?|(?i:(*asr:(?(?=".repeat(75);

          await assertParses(nest(openers));
          await assertRaises(nest(`${openers}(?:`), message, 75 * 21 + 2);
        });

        it("doesn't count the other groups", async () => {
          const blocks = "(?:".repeat(375);

          await assertParses(
            nest(`${blocks}()(?<n>(?>(?=(?!(?<=(*sr:(?(1)(?#c)(?1)`),
          );
        });

        it("doesn't count the groups that closed", async () => {
          await assertParses("(?:a)(?i:a)(?|a)(*asr:a)(?(?=a)a)".repeat(376));
        });

        it("counts one block for the option settings of a group without one", async () => {
          const openers = "(?:".repeat(373);

          await assertParses(nest(`${openers}((?i)a(?x)b(?s)(?:`));
          await assertRaises(
            nest(`${openers}((?i)a(?x)b(?s)(?:(?:`),
            message,
            373 * 3 + 1 + 14 + 3 + 2,
          );
        });

        it("keeps the block of an option setting after a nested group", async () => {
          await assertParses(nest(`${"(?:".repeat(373)}((?i)(a)(?x)(?:`));
        });

        it("raises on a condition that isn't an assertion first", async () => {
          for (const condition of ["?:a)", "?i)", "?i:a)", "?|a)"]) {
            await assertRaises(
              nest(`${"(?:".repeat(375)}(?(${condition}b`),
              "atomic assertion expected after (?( or (?(?C)",
              375 * 3 + 3,
            );
          }
        });

        it("closes the block of an option setting with its group", async () => {
          await assertParses(nest(`${"(?:".repeat(374)}((?i)a)(?:`));
        });

        it("counts the option settings outside groups", async () => {
          await assertParses(nest(`(?i)${"(?:".repeat(374)}`));
          await assertRaises(
            nest(`(?i)${"(?:".repeat(375)}`),
            message,
            4 + 374 * 3 + 2,
          );
        });

        it("needs a free block for an option setting in a group that has one", async () => {
          await assertParses(nest(`${"(?:".repeat(374)}(?i)(?:`));
          await assertRaises(
            nest(`${"(?:".repeat(375)}(?i)`),
            message,
            375 * 3 + 2,
          );
        });

        it("raises before it reads the letters of an option setting", async () => {
          await assertRaises(`${"(?:".repeat(375)}(?z`, message, 375 * 3 + 2);
        });
      });

      describe("depth", () => {
        const message = "parentheses are too deeply nested";

        for (const opener of ["(", "(?>", "(?<="]) {
          it(`raises past the 10,001st nested group: ${opener}`, async () => {
            const position = 10_001 * opener.length;

            await assertRaises(
              nest(`${opener.repeat(10_001)}a`),
              message,
              position,
            );

            await assertRaises(`${opener.repeat(10_001)}a`, message, position);
          });
        }

        it("allows 10,000 nested groups", async () => {
          const source = `${"(".repeat(10_000)}a`;

          await assertRaises(
            source,
            "missing closing parenthesis",
            source.length,
          );
        });

        it("doesn't raise at the end of the pattern", async () => {
          await assertRaises(
            "(".repeat(10_001),
            "missing closing parenthesis",
            10_001,
          );
        });

        it("counts a conditional and the assertion of its condition", async () => {
          await assertRaises(
            `${"(".repeat(9998)}(?(?=a)b)`,
            "missing closing parenthesis",
            9998 + 9,
          );

          await assertRaises(`${"(".repeat(9999)}(?(?=a)b)`, message, 9999 + 5);

          await assertRaises(
            `${"(".repeat(10_000)}(?(?=a)b)`,
            message,
            10_000 + 2,
          );
          await assertRaises(
            `${"(".repeat(10_000)}(?(1)b)`,
            message,
            10_000 + 5,
          );
        });

        it("raises on a condition that isn't an assertion first", async () => {
          await assertRaises(
            `${"(".repeat(9999)}(?(?>a)b)`,
            "atomic assertion expected after (?( or (?(?C)",
            9999 + 3,
          );
        });

        it("doesn't count the groups that closed", async () => {
          await assertRaises(
            `${"(a)(?|a)(?(?=a)a)".repeat(10_001)}(`,
            "missing closing parenthesis",
            10_001 * 17 + 1,
          );
        });
      });

      describe("workspace", () => {
        const message = "regular expression is too complicated";

        // Asserts that the workspace is big enough for the pattern. The passes after the
        // parser would overflow the JS stack, so this adds the one error that comes
        // after the workspace's.
        const assertFits = async (source, opts = {}) => {
          await assertRaises(
            `()(?(1)a|b|c)${source}`,
            "conditional subpattern contains more than two branches",
            2,
            opts,
          );
        };

        // The deepest nesting that PCRE2 has workspace for, when only groups are counted
        const openers = [
          ["atomic group", "", "(?>", 1964],
          ["capturing group", "", "(", 1179],
          ["conditional", "()", "(?(1)", 982],
          ["conditional on a duplicated name", "(?<n>)(?<n>)", "(?(<n>)", 737],
          ["conditional on a duplicated name R", "(?<R>)(?<R>)", "(?(R)", 737],
          ["DEFINE conditional", "", "(?(DEFINE)", 1473],
          ["lookahead", "", "(?=", 1964],
          ["lookbehind", "", "(?<=", 1964],
          ["lookbehind with a fixed length", "", "(?<=a", 982],
          ["lookbehind with a variable length", "", "(?<=a?", 737],
          ["script run", "", "(*sr:", 1964],
          ["VERSION conditional", "", "(?(VERSION>=10)", 1473],
        ];

        for (const [name, start, opener, limit] of openers) {
          const opts = {dupnames: true};

          it(`allows ${limit} nested groups: ${name}`, async () => {
            await assertFits(start + nest(opener.repeat(limit)), opts);
          });

          it(`raises on ${limit + 1} nested groups: ${name}`, async () => {
            await assertRaises(
              start + nest(opener.repeat(limit + 1)),
              message,
              0,
              opts,
            );
          });
        }

        it("counts the kinds of groups together", async () => {
          const plain = "(".repeat(1000);

          await assertFits(nest(plain + "(?>".repeat(298)));
          await assertRaises(nest(plain + "(?>".repeat(299)), message, 0);
        });

        it("counts a conditional on an assertion", async () => {
          const plain = "(".repeat(1176);

          await assertFits(nest(`${plain}(?>(?>(?(?=)a)`));
          await assertRaises(nest(`${plain}(?>(?>(?>(?(?=)a)`), message, 0);
        });

        it("counts a name that repeats with the same number as one", async () => {
          const start = "(?|(?<n>)|(?<n>))";

          await assertFits(start + nest("(?(<n>)".repeat(982)));
          await assertRaises(start + nest("(?(<n>)".repeat(983)), message, 0);
        });

        it("counts an atomic script run as two groups", async () => {
          await assertFits(nest(`${"(".repeat(1177)}(*asr:`));
          await assertRaises(nest(`${"(".repeat(1178)}(*asr:`), message, 0);
        });

        it("counts a group that closed", async () => {
          await assertFits(nest(`${"(".repeat(1178)}(?:a)`));
          await assertRaises(nest(`${"(".repeat(1179)}(?:a)`), message, 0);
        });

        it("doesn't count (?!) without a quantifier", async () => {
          await assertFits(nest(`${"(".repeat(1179)}(?!)`));
          await assertRaises(nest(`${"(".repeat(1179)}(?!)*`), message, 0);
        });

        it("counts the groups in every branch and repeat", async () => {
          const deep = nest("(".repeat(1180));

          await assertRaises(`a|b${deep}`, message, 0);
          await assertRaises(`(?:${deep})+`, message, 0);
          await assertRaises(`()(?(1)a|${deep})`, message, 0);
          await assertRaises(`(?(?=${deep})a)`, message, 0);
        });
      });

      describe("order of the workspace error and the others", () => {
        const deep = nest("(".repeat(1180));
        const message = "regular expression is too complicated";

        it("raises on a missing reference only when it comes first", async () => {
          await assertRaises(
            `(?5000)${deep}`,
            "reference to non-existent subpattern",
            6,
          );

          await assertRaises(`${deep}(?5000)`, message, 0);
        });

        it("raises on a condition with a missing reference only when it comes first", async () => {
          await assertRaises(
            `(?(<x>)a)${deep}`,
            "reference to non-existent subpattern",
            4,
          );

          await assertRaises(`${deep}(?(<x>)a)`, message, 0);
        });

        it("raises on \\K in a lookaround only when it comes first", async () => {
          const source = `(?=\\K)${deep}`;

          await assertRaises(
            source,
            "\\K is not allowed in lookarounds (but see PCRE2_EXTRA_ALLOW_LOOKAROUND_BSK)",
            source.length,
          );

          await assertRaises(`${deep}(?=\\K)`, message, 0);
        });

        it("raises on a lookbehind first", async () => {
          const error = "length of lookbehind assertion is not limited";

          await assertRaises(`(?<=a*)${deep}`, error, 0);
          await assertRaises(`${deep}(?<=a*)`, error, deep.length);
        });

        it("raises on a missing parenthesis first", async () => {
          const error = "missing closing parenthesis";

          await assertRaises(`(${deep}`, error, deep.length + 1);
          await assertRaises(`${deep}(`, error, deep.length + 1);
        });

        it("raises on too many branches of a conditional last", async () => {
          await assertRaises(`()(?(1)a|b|c)${deep}`, message, 0);
          await assertRaises(`(?(DEFINE)a|b)${deep}`, message, 0);
          await assertRaises(`()(?(1)a|b|${deep})`, message, 0);
        });
      });
    });

    describe("dot", () => {
      it("parses . as dot", () => {
        assert.deepEqual(RegexParser.parse("."), {type: "dot"});
      });

      it("parses quantified dot", () => {
        assert.deepEqual(
          RegexParser.parse(".*"),
          quant(0, null, "greedy", {type: "dot"}),
        );
      });
    });

    describe("empty pattern", () => {
      it("parses to empty concatenation", () => {
        assert.deepEqual(RegexParser.parse(""), concat());
      });
    });

    describe("escapes", () => {
      it("parses \\N as not-newline", () => {
        assert.deepEqual(RegexParser.parse("\\N"), {type: "notNewline"});
      });

      it("parses quantified \\N", () => {
        assert.deepEqual(
          RegexParser.parse("\\N*"),
          quant(0, null, "greedy", {type: "notNewline"}),
        );
      });

      it("parses \\N{U+hhhh} in unicode mode", () => {
        assert.deepEqual(
          RegexParser.parse("\\N{U+41}", {unicode: true}),
          lit("A"),
        );
      });

      it("parses \\N{U+hhhh} with spaces", () => {
        assert.deepEqual(
          RegexParser.parse("\\N{ U+41 }", {unicode: true}),
          lit("A"),
        );
      });

      it("parses \\N{U+} with a space and no digits as NUL", () => {
        assert.deepEqual(RegexParser.parse("\\N{U+ }", {unicode: true}), {
          type: "literal",
          codePoint: 0,
        });
      });

      it("parses \\N with a brace quantifier", () => {
        assert.deepEqual(
          RegexParser.parse("\\N{2}"),
          quant(2, 2, "greedy", {type: "notNewline"}),
        );
      });

      it("parses \\N with a lazy brace quantifier with spaces", () => {
        assert.deepEqual(
          RegexParser.parse("\\N{ 2 , 3 }?"),
          quant(2, 3, "lazy", {type: "notNewline"}),
        );
      });

      it("parses simple character escapes", () => {
        assert.deepEqual(
          RegexParser.parse("\\a\\e\\f\\n\\r\\t"),
          concat(
            {type: "literal", codePoint: 7},
            {type: "literal", codePoint: 27},
            {type: "literal", codePoint: 12},
            {type: "literal", codePoint: 10},
            {type: "literal", codePoint: 13},
            {type: "literal", codePoint: 9},
          ),
        );
      });

      it("parses \\x with one hex digit", () => {
        assert.deepEqual(RegexParser.parse("\\x4"), {
          type: "literal",
          codePoint: 4,
        });
      });

      it("parses \\x with two hex digits", () => {
        assert.deepEqual(RegexParser.parse("\\x41"), lit("A"));
      });

      it("stops \\x after two hex digits", () => {
        assert.deepEqual(
          RegexParser.parse("\\x411"),
          concat(lit("A"), lit("1")),
        );
      });

      it("parses \\x{hhh...}", () => {
        assert.deepEqual(RegexParser.parse("\\x{41}"), lit("A"));
      });

      it("parses \\x{hhh...} up to 0xff in 8-bit mode", () => {
        assert.deepEqual(RegexParser.parse("\\x{ff}"), {
          type: "literal",
          codePoint: 255,
        });
      });

      it("parses \\x{hhh...} beyond BMP in unicode mode", () => {
        assert.deepEqual(RegexParser.parse("\\x{1F600}", {unicode: true}), {
          type: "literal",
          codePoint: 128512,
        });
      });

      it("parses \\x{} with spaces and tabs around the digits", () => {
        assert.deepEqual(RegexParser.parse("\\x{ \t41 \t}"), lit("A"));
      });

      it("parses \\0 as NUL", () => {
        assert.deepEqual(RegexParser.parse("\\0"), {
          type: "literal",
          codePoint: 0,
        });
      });

      it("parses \\0 with two more octal digits", () => {
        assert.deepEqual(RegexParser.parse("\\012"), {
          type: "literal",
          codePoint: 10,
        });
      });

      it("stops \\0 octal after three digits", () => {
        assert.deepEqual(
          RegexParser.parse("\\0123"),
          concat({type: "literal", codePoint: 10}, lit("3")),
        );
      });

      it("parses \\o{ddd...}", () => {
        assert.deepEqual(RegexParser.parse("\\o{101}"), lit("A"));
      });

      it("parses \\o{} with spaces around the digits", () => {
        assert.deepEqual(RegexParser.parse("\\o{ 101 }"), lit("A"));
      });

      it("parses \\c with uppercase letter", () => {
        assert.deepEqual(RegexParser.parse("\\cA"), {
          type: "literal",
          codePoint: 1,
        });
      });

      it("parses \\c with lowercase letter", () => {
        assert.deepEqual(RegexParser.parse("\\ca"), {
          type: "literal",
          codePoint: 1,
        });
      });

      it("parses \\c with punctuation character", () => {
        assert.deepEqual(RegexParser.parse("\\c["), {
          type: "literal",
          codePoint: 27,
        });
      });

      it("parses escaped metacharacter as literal", () => {
        assert.deepEqual(RegexParser.parse("\\."), lit("."));
      });

      it("parses escaped backslash as literal", () => {
        assert.deepEqual(RegexParser.parse("\\\\"), lit("\\"));
      });

      it("parses escaped non-alphanumeric non-ASCII as literal", () => {
        assert.deepEqual(RegexParser.parse("\\é"), {
          type: "literal",
          codePoint: 233,
        });
      });

      it("parses \\d as digit shorthand", () => {
        assert.deepEqual(RegexParser.parse("\\d"), {
          type: "shorthand",
          letter: "d",
          negated: false,
        });
      });

      it("parses \\D as negated digit shorthand", () => {
        assert.deepEqual(RegexParser.parse("\\D"), {
          type: "shorthand",
          letter: "d",
          negated: true,
        });
      });

      it("parses all shorthand letters", () => {
        assert.deepEqual(
          RegexParser.parse("\\s\\S\\w\\W\\h\\H\\v\\V"),
          concat(
            {type: "shorthand", letter: "s", negated: false},
            {type: "shorthand", letter: "s", negated: true},
            {type: "shorthand", letter: "w", negated: false},
            {type: "shorthand", letter: "w", negated: true},
            {type: "shorthand", letter: "h", negated: false},
            {type: "shorthand", letter: "h", negated: true},
            {type: "shorthand", letter: "v", negated: false},
            {type: "shorthand", letter: "v", negated: true},
          ),
        );
      });

      it("parses quantified shorthand", () => {
        assert.deepEqual(
          RegexParser.parse("\\d+"),
          quant(1, null, "greedy", {
            type: "shorthand",
            letter: "d",
            negated: false,
          }),
        );
      });

      it("parses \\R as newline sequence", () => {
        assert.deepEqual(RegexParser.parse("\\R"), {type: "newlineSequence"});
      });

      it("parses quantified \\R", () => {
        assert.deepEqual(
          RegexParser.parse("\\R*"),
          quant(0, null, "greedy", {type: "newlineSequence"}),
        );
      });

      it("parses \\X as grapheme cluster", () => {
        assert.deepEqual(RegexParser.parse("\\X"), {type: "graphemeCluster"});
      });

      it("parses quantified \\X", () => {
        assert.deepEqual(
          RegexParser.parse("\\X*"),
          quant(0, null, "greedy", {type: "graphemeCluster"}),
        );
      });

      it("parses \\C as single byte", () => {
        assert.deepEqual(RegexParser.parse("\\C"), {type: "singleByte"});
      });

      it("parses \\K as match start reset", () => {
        assert.deepEqual(
          RegexParser.parse("a\\Kb"),
          concat(lit("a"), {type: "matchStartReset"}, lit("b")),
        );
      });

      it("raises on \\ at end of pattern", () => {
        assertRegexParseError("a\\", "\\ at end of pattern", 2);
      });

      it("raises when quantifier follows \\K", () => {
        assertRegexParseError(
          "a\\K*",
          "quantifier does not follow a repeatable item",
          4,
        );
      });

      it("raises on \\x without hex digits", () => {
        assertRegexParseError(
          "\\x",
          "digits missing after \\x or in \\x{} or \\o{} or \\N{U+}",
          2,
        );
      });

      it("raises on empty \\x{}", () => {
        assertRegexParseError(
          "\\x{}",
          "digits missing after \\x or in \\x{} or \\o{} or \\N{U+}",
          3,
        );
      });

      it("raises on \\x{} with only spaces", () => {
        assertRegexParseError(
          "\\x{ }",
          "digits missing after \\x or in \\x{} or \\o{} or \\N{U+}",
          4,
        );
      });

      it("raises on \\x{ at end of pattern", () => {
        assertRegexParseError(
          "\\x{",
          "digits missing after \\x or in \\x{} or \\o{} or \\N{U+}",
          3,
        );
      });

      it("raises on non-hex character in \\x{}", () => {
        assertRegexParseError(
          "\\x{4g}",
          "non-hex character in \\x{} (closing brace missing?)",
          5,
        );
      });

      it("raises on a space between the digits of \\x{}", () => {
        assertRegexParseError(
          "\\x{4 1}",
          "non-hex character in \\x{} (closing brace missing?)",
          6,
        );
      });

      it("raises past a non-BMP character in \\x{}", () => {
        assertRegexParseError(
          "\\x{\ud83d\ude00}",
          "non-hex character in \\x{} (closing brace missing?)",
          5,
          {unicode: true},
        );
      });

      it("raises on \\x{} without closing brace", () => {
        assertRegexParseError(
          "\\x{41",
          "non-hex character in \\x{} (closing brace missing?)",
          5,
        );
      });

      it("raises on \\x{} value too large for 8-bit mode", () => {
        assertRegexParseError(
          "\\x{100}",
          "character code point value in \\x{} or \\o{} is too large",
          6,
        );
      });

      it("raises on too large \\x{} value past the remaining digits", () => {
        assertRegexParseError(
          "\\x{100 7 7}",
          "character code point value in \\x{} or \\o{} is too large",
          8,
        );
      });

      it("raises on too large \\x{} value before a missing closing brace", () => {
        assertRegexParseError(
          "\\x{1000zz",
          "character code point value in \\x{} or \\o{} is too large",
          7,
        );
      });

      it("raises on \\x{} value too large for unicode mode", () => {
        assertRegexParseError(
          "\\x{110000}",
          "character code point value in \\x{} or \\o{} is too large",
          9,
          {unicode: true},
        );
      });

      it("raises on \\x{} surrogate value in unicode mode", () => {
        assertRegexParseError(
          "\\x{d800}",
          "disallowed Unicode code point (>= 0xd800 && <= 0xdfff)",
          7,
          {unicode: true},
        );
      });

      it("raises on \\x{} surrogate value before a missing closing brace", () => {
        assertRegexParseError(
          "\\x{d800",
          "disallowed Unicode code point (>= 0xd800 && <= 0xdfff)",
          7,
          {unicode: true},
        );
      });

      it("raises on \\o without opening brace", () => {
        assertRegexParseError("\\o", "missing opening brace after \\o", 2);
      });

      it("raises on empty \\o{}", () => {
        assertRegexParseError(
          "\\o{}",
          "digits missing after \\x or in \\x{} or \\o{} or \\N{U+}",
          3,
        );
      });

      it("raises on non-octal character in \\o{}", () => {
        assertRegexParseError(
          "\\o{8}",
          "non-octal character in \\o{} (closing brace missing?)",
          4,
        );
      });

      it("raises on \\o{} without closing brace", () => {
        assertRegexParseError(
          "\\o{7",
          "non-octal character in \\o{} (closing brace missing?)",
          4,
        );
      });

      it("raises on \\N{U+} without closing brace in unicode mode", () => {
        assertRegexParseError(
          "\\N{U+41",
          "non-hex character in \\x{} (closing brace missing?)",
          7,
          {unicode: true},
        );
      });

      it("raises on \\N{U+ at end of pattern in unicode mode", () => {
        assertRegexParseError(
          "\\N{U+",
          "digits missing after \\x or in \\x{} or \\o{} or \\N{U+}",
          5,
          {unicode: true},
        );
      });

      it("raises on a space before the digits of \\N{U+}", () => {
        assertRegexParseError(
          "\\N{U+ 41}",
          "non-hex character in \\x{} (closing brace missing?)",
          7,
          {unicode: true},
        );
      });

      it("raises on \\o{} value too large for 8-bit mode", () => {
        assertRegexParseError(
          "\\o{400}",
          "character code point value in \\x{} or \\o{} is too large",
          6,
        );
      });

      it("raises on \\c at end of pattern", () => {
        assertRegexParseError("\\c", "\\c at end of pattern", 2);
      });

      it("raises on \\c followed by non-printable ASCII", () => {
        assertRegexParseError(
          "\\cé",
          "\\c must be followed by a printable ASCII character",
          3,
        );
      });

      it("raises on unrecognized escape", () => {
        assertRegexParseError("\\j", "unrecognized character follows \\", 2);
      });

      it("raises on escape unsupported by PCRE2", () => {
        assertRegexParseError(
          "\\u",
          "PCRE2 does not support \\F, \\L, \\l, \\N{name}, \\U, or \\u",
          2,
        );
      });

      it("raises on \\N{name} form", () => {
        assertRegexParseError(
          "\\N{x}",
          "PCRE2 does not support \\F, \\L, \\l, \\N{name}, \\U, or \\u",
          3,
        );
      });

      it("raises on \\N{U+hhhh} in 8-bit mode", () => {
        assertRegexParseError(
          "\\N{U+41}",
          "\\N{U+dddd} is supported only in Unicode (UTF) mode",
          8,
        );
      });

      it("raises on \\N{U+} with invalid digits in 8-bit mode", () => {
        assertRegexParseError(
          "\\N{U+zz}",
          "\\N{U+dddd} is supported only in Unicode (UTF) mode",
          5,
        );
      });

      it("raises on \\N with brace quantifier bounds out of order", () => {
        assertRegexParseError(
          "\\N{3,2}",
          "numbers out of order in {} quantifier",
          2,
        );
      });

      it("raises on \\N with a too big brace quantifier bound", () => {
        assertRegexParseError(
          "\\N{99999}",
          "number too big in {} quantifier",
          2,
        );
      });
    });

    describe("extended character classes", () => {
      const cls = (items, negated = false) => ({
        type: "class",
        negated: negated,
        items: items,
      });

      const op = (operator, ...operands) => ({
        type: "classOperation",
        operator: operator,
        operands: operands,
      });

      const a = cls([lit("a")]);
      const b = cls([lit("b")]);
      const c = cls([lit("c")]);

      const digit = {type: "shorthand", letter: "d", negated: false};
      const posixDigit = {type: "posixClass", name: "digit", negated: false};

      const assertParsed = (source, expected, opts = {}) =>
        assert.deepStrictEqual(RegexParser.parse(source, opts), expected);

      const nested = (depth, operand) =>
        `(?[${"(".repeat(depth)}${operand}${")".repeat(depth)}])`;

      describe("operators", () => {
        it("parses each binary operator", () => {
          assertParsed("(?[ [a] + [b] ])", op("or", a, b));
          assertParsed("(?[ [a] | [b] ])", op("or", a, b));
          assertParsed("(?[ [a] & [b] ])", op("and", a, b));
          assertParsed("(?[ [a] - [b] ])", op("subtract", a, b));
          assertParsed("(?[ [a] ^ [b] ])", op("xor", a, b));
        });

        it("parses !", () => {
          assertParsed("(?[ ![a] ])", op("not", a));
          assertParsed("(?[ !\\d ])", op("not", cls([digit])));
          assertParsed("(?[ ! ! [a] ])", op("not", op("not", a)));
        });

        it("keeps at most two ! operators in a row", () => {
          assertParsed("(?[ !!![a] ])", op("not", a));
          assertParsed("(?[ !!!![a] ])", op("not", op("not", a)));

          assertParsed(`(?[ ${"!".repeat(50001)}[a] ])`, op("not", a));
        });

        it("binds ! tighter than &", () => {
          assertParsed("(?[ ![a] & [b] ])", op("and", op("not", a), b));
          assertParsed("(?[ [a] & ![b] ])", op("and", a, op("not", b)));
        });

        it("binds & tighter than the other binary operators", () => {
          for (const [char, operator] of [
            ["+", "or"],
            ["|", "or"],
            ["-", "subtract"],
            ["^", "xor"],
          ]) {
            assertParsed(
              `(?[ [a] ${char} [b] & [c] ])`,
              op(operator, a, op("and", b, c)),
            );

            assertParsed(
              `(?[ [a] & [b] ${char} [c] ])`,
              op(operator, op("and", a, b), c),
            );
          }
        });

        it("groups operators of one level from the left", () => {
          assertParsed(
            "(?[ [a] - [b] + [c] ])",
            op("or", op("subtract", a, b), c),
          );

          assertParsed("(?[ [a] | [b] ^ [c] ])", op("xor", op("or", a, b), c));

          assertParsed("(?[ [a] & [b] & [c] ])", op("and", op("and", a, b), c));
        });

        it("groups operators by parentheses", () => {
          assertParsed(
            "(?[ [a] - ([b] + [c]) ])",
            op("subtract", a, op("or", b, c)),
          );

          assertParsed("(?[ !([a] + [b]) ])", op("not", op("or", a, b)));
        });
      });

      describe("operands", () => {
        it("parses a single operand without brackets as an ordinary class", () => {
          assertParsed("(?[ \\d ])", cls([digit]));
          assertParsed("(?[\\n])", cls([lit("\n")]));
          assertParsed("(?[ \\b ])", cls([lit("\b")]));
          assertParsed("(?[ \\x{41} ])", cls([lit("A")]));
          assertParsed("(?[ \\] ])", cls([lit("]")]));
          assertParsed("(?[ [:digit:] ])", cls([posixDigit]));

          assertParsed(
            "(?[ [:^digit:] ])",
            cls([{type: "posixClass", name: "digit", negated: true}]),
          );

          assertParsed(
            "(?[ \\P{Lu} ])",
            cls([{type: "unicodeProperty", name: "Lu", negated: true}]),
          );
        });

        it("parses a single operand in brackets as a union of one operand", () => {
          assertParsed("(?[[a]])", op("or", a));
          assertParsed("(?[ [^a] ])", op("or", cls([lit("a")], true)));
          assertParsed("(?[ (\\d) ])", op("or", cls([digit])));
          assertParsed("(?[ (([a])) ])", op("or", a));
        });

        it("makes no node for parentheses", () => {
          assertParsed("(?[ ([a] + [b]) ])", op("or", a, b));
          assertParsed("(?[ [a] + ([b]) ])", op("or", a, b));
        });

        it("parses operands without brackets in an operation", () => {
          assertParsed(
            "(?[ [:digit:] - \\n & \\d ])",
            op(
              "subtract",
              cls([posixDigit]),
              op("and", cls([lit("\n")]), cls([digit])),
            ),
          );
        });

        it("parses the start of a bracketed class like in an ordinary one", () => {
          assertParsed("(?[ []] ])", op("or", cls([lit("]")])));
          assertParsed(
            "(?[ [^]a] ])",
            op("or", cls([lit("]"), lit("a")], true)),
          );

          assertParsed(
            "(?[ [\\E^\\Q\\E]a] ])",
            op("or", cls([lit("]"), lit("a")], true)),
          );
        });

        it("parses ranges, sets and brackets in a bracketed class", () => {
          assertParsed("(?[ [a-c] ])", op("or", cls([range("a", "c")])));

          assertParsed(
            "(?[ [[:digit:]\\d[(+] ])",
            op("or", cls([posixDigit, digit, lit("["), lit("("), lit("+")])),
          );
        });
      });

      describe("ignored characters", () => {
        it("skips spaces and tabs between operands", () => {
          assertParsed("(?[\t [a]\t+ [b] \t])", op("or", a, b));
          assertParsed("(?[[a]+[b]])", op("or", a, b));
        });

        it("skips spaces and tabs in a bracketed class", () => {
          assertParsed("(?[ [ a\t] ])", op("or", a));
          assertParsed("(?[ [ ^ a ] ])", op("or", cls([lit("a")], true)));
          assertParsed("(?[ [ ]a ] ])", op("or", cls([lit("]"), lit("a")])));
          assertParsed("(?[ [a - c] ])", op("or", cls([range("a", "c")])));
        });

        it("keeps quoted and escaped spaces in a bracketed class", () => {
          assertParsed("(?[ [\\Q \\E] ])", op("or", cls([lit(" ")])));
          assertParsed("(?[ [\\ ] ])", op("or", cls([lit(" ")])));
        });

        it("keeps spaces in an ordinary class after it", () => {
          assertParsed(
            "(?[ [a b] ])[ c]",
            concat(
              op("or", cls([lit("a"), lit("b")])),
              cls([lit(" "), lit("c")]),
            ),
          );
        });

        it("skips \\E and empty quotes", () => {
          assertParsed("(?[\\Q\\E[a]\\E+\\Q\\E\\E[b]\\E])", op("or", a, b));
        });
      });

      describe("place in the pattern", () => {
        it("can be repeated", () => {
          assertParsed("(?[ [a] ])+", quant(1, null, "greedy", op("or", a)));

          assertParsed(
            "(?[ [a] + [b] ]){2,3}?",
            quant(2, 3, "lazy", op("or", a, b)),
          );
        });

        it("can come after a condition", () => {
          const node = RegexParser.parse("(x)?(?(1)(?[ [a] ])|(?[ \\d ]))");
          const {yes, no} = node.items.at(-1);

          assert.deepStrictEqual(yes, op("or", a));
          assert.deepStrictEqual(no, cls([digit]));
        });

        it("can't be a condition", () => {
          assertRegexParseError(
            "(?(?[ [a] ])b|c)",
            "atomic assertion expected after (?( or (?(?C)",
            3,
          );
        });

        it("has a length of one character in a lookbehind", () => {
          assertParsed("(?<=(?[ [a] + [b] ]))", {
            type: "lookaround",
            direction: "behind",
            negated: false,
            atomic: true,
            content: op("or", a, b),
            lengths: [1],
          });
        });

        it("counts no option block", () => {
          // PCRE2 allows 375 of them open at the same time
          const node = RegexParser.parse("(?[ [a] ])".repeat(400));

          assert.equal(node.items.length, 400);
        });
      });

      describe("passes after the parser", () => {
        const singleByte = {type: "singleByte"};

        const allCharacters = (to) => cls([{type: "range", from: 0, to: to}]);

        // After \C on a 3-byte character such a class takes the rest of it
        it("replaces an operation that matches everything with a class of all characters", () => {
          assertParsed(
            "\\C(?[ [^a] + [a] ])",
            concat(singleByte, allCharacters(0x10ffff)),
            {unicode: true},
          );

          assertParsed(
            "\\C(?[ [^a] + [a] ])",
            concat(singleByte, allCharacters(0xff)),
          );
        });

        it("replaces it also with (*NO_AUTO_POSSESS)", () => {
          assertParsed(
            "(*NO_AUTO_POSSESS)\\C(?[ [^a] + [a] ])",
            concat(
              {type: "startOption", name: "NO_AUTO_POSSESS", value: null},
              singleByte,
              allCharacters(0x10ffff),
            ),
            {unicode: true},
          );
        });

        it("keeps an operation that doesn't match everything", () => {
          assertParsed(
            "\\C(?[ [^a] + [b] ])",
            concat(singleByte, op("or", cls([lit("a")], true), b)),
            {unicode: true},
          );
        });

        it("makes a repeat possessive, unless (*NO_AUTO_POSSESS) turns that off", () => {
          const source = "c(?R)a|(?[ [a] + [b] ])*\\d?";

          const repeatMode = (ast) => {
            const [repeat] = ast.branches[1].items;
            assert.deepStrictEqual(repeat.item, op("or", a, b));

            return repeat.mode;
          };

          const [, alternation] = RegexParser.parse(source).items;
          assert.equal(repeatMode(alternation), "possessive");

          const {items} = RegexParser.parse(`(*NO_AUTO_POSSESS)(?:${source})`);

          assert.equal(repeatMode(items.at(-1).content), "greedy");
        });
      });

      describe("nesting", () => {
        it("parses up to 15 levels, the outer class included", () => {
          assertParsed(nested(13, "[a]"), op("or", a));
          assertParsed(nested(14, "\\d"), op("or", cls([digit])));
          assertParsed(nested(14, "[:digit:]"), op("or", cls([posixDigit])));
        });

        it("raises on more", () => {
          const message = "extended character class nesting is too deep";

          assertRegexParseError(nested(14, "[a]"), message, 17);
          assertRegexParseError(nested(15, "\\d"), message, 17);
          assertRegexParseError(`(?[${"(".repeat(15)}`, message, 17);
        });
      });

      describe("errors", () => {
        const assertErrors = (message, cases) => {
          for (const [source, position, opts] of cases) {
            assertRegexParseError(source, message, position, opts);
          }
        };

        it("raises on an operand without an operator before it", () => {
          assertErrors(
            "unexpected expression in extended character class (no preceding operator)",
            [
              ["(?[ [a] [b] ])", 9],
              ["(?[ [a] ([b]) ])", 9],
              ["(?[ [a] ![b] ])", 9],
              ["(?[ [a] \\d ])", 10],
              ["(?[ [a] \\n ])", 10],
              ["(?[ [a] \\x{41} ])", 14],
              ["(?[ [a] [:digit:] ])", 17],
              ["(?[ [a] [:foo:] ])", 15],
              ["(?[ [a] [.x.] ])", 13],
              // Comes before the error for the depth
              [nested(14, "\\d[a]"), 20],
            ],
          );
        });

        it("raises on a binary operator without an operand before it", () => {
          assertErrors(
            "unexpected operator in extended character class (no preceding operand)",
            [
              ["(?[ + [a] ])", 5],
              ["(?[ & [a] ])", 5],
              ["(?[^[a]])", 4],
              ["(?[ [a] + + [b] ])", 11],
              ["(?[ [a] && [b] ])", 10],
              ["(?[ ! - [a] ])", 7],
              ["(?[ ( | [a]) ])", 7],
            ],
          );
        });

        it("raises on an operator without an operand after it", () => {
          assertErrors(
            "expected operand after operator in extended character class",
            [
              ["(?[ [a] + ])", 11],
              ["(?[ [a] & ])", 11],
              ["(?[ ! ])", 7],
              ["(?[ [a] + ! ])", 13],
              ["(?[ ([a] + ) ])", 12],
            ],
          );
        });

        it("raises on an empty class or empty parentheses", () => {
          assertErrors("empty expression in extended character class", [
            ["(?[]", 4],
            ["(?[ ])", 5],
            ["(?[ () ])", 6],
          ]);
        });

        it("raises when no ) follows the final ]", () => {
          assertErrors(
            "terminating ] with no following closing parenthesis in (?[...]",
            [
              ["(?[ [a] ]", 9],
              ["(?[ [a] ] )", 9, {extended: true}],
              ["(?[[a]]])", 7],
            ],
          );
        });

        it("raises on an unexpected character", () => {
          assertErrors(
            "unexpected character in (?[...]) extended character class",
            [
              ["(?[a])", 4],
              ["(?[ [a] b ])", 9],
              ["(?[\n[a]])", 4, {extended: true}],
              ["(?[ # ])", 5, {extended: true}],
              ["(?[:alpha:])", 4],
              ["(?[\\Qa\\E])", 6],
              ["(?[ [a] \\Qb\\E ])", 11],
              ["(?[ \\Q ])", 7],
            ],
          );
        });

        it("raises after the whole unexpected character", () => {
          assertErrors(
            "unexpected character in (?[...]) extended character class",
            [
              ["(?[ \u{1F600} ])", 6, {unicode: true}],
              ["(?[ \\Q\u{1F600}\\E ])", 8, {unicode: true}],
            ],
          );
        });

        it("raises on brackets that don't match", () => {
          assertErrors("missing closing parenthesis", [
            ["(?[ ([a] ])", 9],
            ["(?[ ( ])", 6],
            // Comes before the error for the operator
            ["(?[ ([a] + ])", 11],
          ]);

          assertErrors("unmatched closing parenthesis", [
            ["(?[ [a]) ])", 8],
            ["(?[ ) ])", 5],
            ["(?[ [a] + ) ])", 11],
          ]);
        });

        it("raises when the pattern ends in it", () => {
          assertErrors("missing terminating ] for character class", [
            ["(?[", 3],
            ["(?[ [a", 6],
            ["(?[ [a]", 7],
            ["(?[ [a] +", 9],
            ["(?[ !", 5],
            ["(?[ \\Q", 6],
            ["(?[ ( ", 6],
            ["(?[ ([a]", 8],
          ]);

          assertErrors("missing closing parenthesis", [["(?[ (", 5]]);
          assertErrors("\\ at end of pattern", [["(?[ [a] \\", 9]]);
        });

        it("raises the errors of an escape before the one for a missing operator", () => {
          assertErrors("escape sequence is invalid in character class", [
            ["(?[ \\B ])", 6],
            ["(?[ [a] \\B ])", 10],
            ["(?[ \\R ])", 6],
            ["(?[ \\X ])", 6],
          ]);

          assertErrors("\\N is not supported in a class", [["(?[ \\N ])", 6]]);

          assertErrors("unknown property after \\P or \\p", [
            ["(?[ [a] \\p{Foo} ])", 15],
          ]);
        });

        it("raises on an invalid POSIX class", () => {
          assertErrors("unknown POSIX class name", [["(?[ [:foo:] ])", 11]]);

          assertErrors("POSIX collating elements are not supported", [
            ["(?[ [.a.] ])", 9],
            ["(?[ [=a=] ])", 9],
          ]);
        });

        it("raises on an invalid range in a bracketed class", () => {
          assertErrors("invalid range in character class", [
            ["(?[ [a-\\d] ])", 9],
          ]);
        });
      });
    });

    describe("extended mode", () => {
      it("ignores whitespace", () => {
        assert.deepEqual(
          RegexParser.parse("a b", {extended: true}),
          concat(lit("a"), lit("b")),
        );
      });

      it("skips # comment until end of line", () => {
        assert.deepEqual(
          RegexParser.parse("a # c\nb", {extended: true}),
          concat(lit("a"), lit("b")),
        );
      });

      it("ignores Unicode pattern whitespace", () => {
        assert.deepEqual(
          RegexParser.parse("a\u0085\u200e\u200f\u2028\u2029b", {
            extended: true,
            unicode: true,
          }),
          concat(lit("a"), lit("b")),
        );
      });

      it("keeps no-break space literal", () => {
        assert.deepEqual(
          RegexParser.parse("a\u00a0b", {extended: true}),
          concat(lit("a"), lit("\u00a0"), lit("b")),
        );
      });

      it("ends # comment at the newline of the newline option", () => {
        assert.deepEqual(
          RegexParser.parse("a #c\nb\rd", {extended: true, newline: "cr"}),
          concat(lit("a"), lit("d")),
        );
      });

      it("ends # comment at the newline of the last newline verb", () => {
        assert.deepEqual(
          RegexParser.parse("(*CR)(*NUL)a #c\nb\rd\0e", {
            extended: true,
            newline: "crlf",
          }),
          concat(
            {type: "startOption", name: "CR", value: null},
            {type: "startOption", name: "NUL", value: null},
            lit("a"),
            lit("e"),
          ),
        );
      });

      it("keeps escaped space literal", () => {
        assert.deepEqual(
          RegexParser.parse("a\\ b", {extended: true}),
          concat(lit("a"), lit(" "), lit("b")),
        );
      });

      it("keeps space in class literal", () => {
        assert.deepEqual(RegexParser.parse("[a ]", {extended: true}), {
          type: "class",
          negated: false,
          items: [lit("a"), lit(" ")],
        });
      });

      it("applies whitespace before quantifier", () => {
        assert.deepEqual(
          RegexParser.parse("a {2}", {extended: true}),
          quant(2, 2, "greedy", lit("a")),
        );
      });

      it("applies whitespace before quantifier mode suffix", () => {
        assert.deepEqual(
          RegexParser.parse("a * +", {extended: true}),
          quant(0, null, "possessive", lit("a")),
        );
      });

      it("starts with inline x setting", () => {
        assert.deepEqual(
          RegexParser.parse("(?x)a b"),
          concat(
            {type: "optionSetting", reset: false, set: "x", unset: ""},
            lit("a"),
            lit("b"),
          ),
        );
      });

      it("restores mode after scoped x group", () => {
        assert.deepEqual(
          RegexParser.parse("(?x:a b)c d"),
          concat(
            {
              type: "optionGroup",
              reset: false,
              set: "x",
              unset: "",
              content: concat(lit("a"), lit("b")),
            },
            lit("c"),
            lit(" "),
            lit("d"),
          ),
        );
      });

      it("ignores space in class with inline xx setting", () => {
        assert.deepEqual(
          RegexParser.parse("(?xx)[a ]"),
          concat(
            {type: "optionSetting", reset: false, set: "xx", unset: ""},
            {type: "class", negated: false, items: [lit("a")]},
          ),
        );
      });

      it("allows spaces in {} bounds regardless of mode", () => {
        assert.deepEqual(
          RegexParser.parse("a{1, 2}"),
          quant(1, 2, "greedy", lit("a")),
        );
      });
    });

    describe("groups", () => {
      it("parses capturing group", () => {
        assert.deepEqual(RegexParser.parse("(a)"), grp(1, lit("a")));
      });

      it("numbers groups by opening parenthesis order", () => {
        assert.deepEqual(
          RegexParser.parse("(a)(b)"),
          concat(grp(1, lit("a")), grp(2, lit("b"))),
        );
      });

      it("numbers nested groups outside-in", () => {
        assert.deepEqual(RegexParser.parse("((a))"), grp(1, grp(2, lit("a"))));
      });

      it("parses alternation inside group", () => {
        assert.deepEqual(
          RegexParser.parse("(a|b)"),
          grp(1, {type: "alternation", branches: [lit("a"), lit("b")]}),
        );
      });

      it("parses empty group", () => {
        assert.deepEqual(RegexParser.parse("()"), grp(1, concat()));
      });

      it("parses quantified group", () => {
        assert.deepEqual(
          RegexParser.parse("(ab)*"),
          quant(0, null, "greedy", grp(1, concat(lit("a"), lit("b")))),
        );
      });

      it("parses non-capturing group", () => {
        assert.deepEqual(RegexParser.parse("(?:ab)"), {
          type: "nonCapturingGroup",
          content: concat(lit("a"), lit("b")),
        });
      });

      it("skips non-capturing groups in numbering", () => {
        assert.deepEqual(
          RegexParser.parse("(?:a)(b)"),
          concat(
            {type: "nonCapturingGroup", content: lit("a")},
            grp(1, lit("b")),
          ),
        );
      });

      it("parses atomic group", () => {
        assert.deepEqual(RegexParser.parse("(?>a+)"), {
          type: "atomicGroup",
          content: quant(1, null, "greedy", lit("a")),
        });
      });

      it("parses named group with angle brackets", () => {
        assert.deepEqual(RegexParser.parse("(?<x>a)"), grp(1, lit("a"), "x"));
      });

      it("parses named group with quotes", () => {
        assert.deepEqual(RegexParser.parse("(?'x'a)"), grp(1, lit("a"), "x"));
      });

      it("parses named group with P prefix", () => {
        assert.deepEqual(RegexParser.parse("(?P<x>a)"), grp(1, lit("a"), "x"));
      });

      it("parses unicode letters in group name in unicode mode", () => {
        assert.deepEqual(
          RegexParser.parse("(?<héé>a)", {unicode: true}),
          grp(1, lit("a"), "héé"),
        );
      });

      describe("group names with characters the browser gets wrong", () => {
        const defaultData = ERTS.regexUnicode;

        beforeEach(() => {
          ERTS.regexUnicode = buildRegexUnicode([
            // The server takes é for no letter here, and ² for a digit
            [0xb2, 0xb2, ["N", "Nd"]],
            [0xe9, 0xe9, []],
            NEW_LETTER,
          ]);
        });

        afterEach(() => {
          ERTS.regexUnicode = defaultData;
        });

        it("parses the server's letters and digits", () => {
          assert.deepEqual(
            RegexParser.parse("(?<\u088f²>x)", {unicode: true}),
            grp(1, lit("x"), "\u088f²"),
          );
        });

        it("raises on a letter that the server doesn't take", () => {
          assertRegexParseError("(?<é>x)", "subpattern name expected", 3, {
            unicode: true,
          });
        });

        it("raises on the server's digit at the start", () => {
          assertRegexParseError(
            "(?<²a>x)",
            "subpattern name must start with a non-digit",
            4,
            {unicode: true},
          );
        });

        it("raises without the data", () => {
          ERTS.regexUnicode = null;

          assert.throws(
            () => RegexParser.parse("(?<é>x)", {unicode: true}),
            HologramRuntimeError,
            "The Unicode data of \\p{Nd} is not loaded",
          );
        });

        it("raises without the data of a property in a repeat", () => {
          ERTS.regexUnicode = null;

          assert.throws(
            () => RegexParser.parse("\\C\\p{L}*a", {unicode: true}),
            HologramRuntimeError,
            "The Unicode data of \\p{L} is not loaded",
          );
        });
      });

      it("parses supplementary letter in group name in unicode mode", () => {
        assert.deepEqual(
          RegexParser.parse("(?<\u{1d400}>a)", {unicode: true}),
          grp(1, lit("a"), "𝐀"),
        );
      });

      it("parses unicode digit after first char in group name in unicode mode", () => {
        assert.deepEqual(
          RegexParser.parse("(?<a١>b)", {unicode: true}),
          grp(1, lit("b"), "a١"),
        );
      });

      it("numbers named and unnamed groups together", () => {
        assert.deepEqual(
          RegexParser.parse("(a)(?<x>b)"),
          concat(grp(1, lit("a")), grp(2, lit("b"), "x")),
        );
      });

      it("allows duplicate names with dupnames option", () => {
        assert.deepEqual(
          RegexParser.parse("(?<x>a)(?<x>b)", {dupnames: true}),
          concat(grp(1, lit("a"), "x"), grp(2, lit("b"), "x")),
        );
      });

      it("makes plain groups non-capturing with no_auto_capture option", () => {
        assert.deepEqual(
          RegexParser.parse("(?<x>a)(b)", {no_auto_capture: true}),
          concat(grp(1, lit("a"), "x"), {
            type: "nonCapturingGroup",
            content: lit("b"),
          }),
        );
      });

      it("raises on missing closing parenthesis", () => {
        assertRegexParseError("(a", "missing closing parenthesis", 2);
      });

      it("raises on unmatched closing parenthesis", () => {
        assertRegexParseError("a)b", "unmatched closing parenthesis", 2);
      });

      it("raises on unmatched closing parenthesis at pattern start", () => {
        assertRegexParseError(")", "unmatched closing parenthesis", 1);
      });

      it("raises on empty group name", () => {
        assertRegexParseError("(?<>a)", "subpattern name expected", 3);
      });

      it("raises on group name starting with digit", () => {
        assertRegexParseError(
          "(?<1a>x)",
          "subpattern name must start with a non-digit",
          4,
        );
      });

      it("raises on group name starting with unicode digit in unicode mode", () => {
        assertRegexParseError(
          "(?<١x>a)",
          "subpattern name must start with a non-digit",
          4,
          {unicode: true},
        );
      });

      it("raises on unicode letter in group name without unicode mode", () => {
        assertRegexParseError(
          "(?<héé>a)",
          "syntax error in subpattern name (missing terminator?)",
          4,
        );
      });

      it("raises on unicode symbol in group name in unicode mode", () => {
        assertRegexParseError(
          "(?<a★b>x)",
          "syntax error in subpattern name (missing terminator?)",
          4,
          {unicode: true},
        );
      });

      it("raises on too long group name", () => {
        assertRegexParseError(
          `(?<${"a".repeat(129)}>x)`,
          "subpattern name is too long (maximum 128 code units)",
          132,
        );
      });

      it("raises on too long group name counted in UTF-8 bytes in unicode mode", () => {
        assertRegexParseError(
          `(?<${"é".repeat(65)}>x)`,
          "subpattern name is too long (maximum 128 code units)",
          68,
          {unicode: true},
        );
      });

      it("raises on unterminated group name", () => {
        assertRegexParseError(
          "(?<ab)x",
          "syntax error in subpattern name (missing terminator?)",
          5,
        );
      });

      it("raises on duplicate group name", () => {
        assertRegexParseError(
          "(?<ab>x)(?<ab>y)",
          "two named subpatterns have the same name (PCRE2_DUPNAMES not set)",
          14,
        );
      });

      describe("too many capturing groups", () => {
        const message = "too many capturing groups (maximum 65535)";
        const groups = "()".repeat(65_535);

        it("allows 65,535 groups", () => {
          const {items} = RegexParser.parse(groups);

          assert.equal(items.at(-1).number, 65_535);
        });

        it("raises on the opening of the 65,536th group", () => {
          const reset = `(?|${groups}`;

          const cases = [
            [`${groups}()`, 131_071],
            [`${groups}()[`, 131_071],
            [`${groups}(?<n>a)`, 131_075],
            [`${groups}(?<n>`, 131_075],
            [`${groups}(?P<n>a)`, 131_076],
            [`${groups}(?'n'a)`, 131_075],
            [`${reset}()|a)`, 131_074],
            [`${reset}|a)()`, 131_077],
          ];

          for (const [source, position] of cases) {
            assertRegexParseError(source, message, position);
          }
        });

        it("raises before the errors for named groups", () => {
          const names = Array.from(
            {length: 10_000},
            (_item, index) => `(?<n${index + 1}>)`,
          ).join("");

          assertRegexParseError(
            `(?<n>a)${"()".repeat(65_534)}(?<n>a)`,
            message,
            131_080,
          );

          assertRegexParseError(
            `${names}${"()".repeat(55_535)}(?<x>)`,
            message,
            209_969,
          );
        });

        it("raises after the errors in the opening", () => {
          const cases = [
            ["(", "missing closing parenthesis", 131_071],
            ["(?<", "subpattern name expected", 131_073],
            [
              "(?<n",
              "syntax error in subpattern name (missing terminator?)",
              131_074,
            ],
          ];

          for (const [opening, openingMessage, position] of cases) {
            assertRegexParseError(groups + opening, openingMessage, position);
          }
        });
      });

      describe("too many named groups", () => {
        const message = "too many named subpatterns (maximum 10000)";

        const names = (count) =>
          Array.from({length: count}, (_item, index) => `(?<n${index + 1}>)`);

        // An unclosed group at the end gives this error only when the named groups fit
        const assertFits = (source, opts = {}) =>
          assertRegexParseError(
            `${source}(`,
            "missing closing parenthesis",
            source.length + 1,
            opts,
          );

        it("allows 10,000 named groups", () => {
          const {items} = RegexParser.parse(names(10_000).join(""));

          assert.equal(items.length, 10_000);
          assert.equal(items[9999].name, "n10000");
        });

        it("raises on 10,001 named groups", () => {
          assertRegexParseError(names(10_001).join(""), message, 98_904);
        });

        it("raises on 10,001 nested named groups", () => {
          const openers = Array.from(
            {length: 10_001},
            (_item, index) => `(?<n${index}>`,
          );

          assertRegexParseError(
            `${openers.join("")}a${")".repeat(10_001)}`,
            message,
            88_900,
          );
        });

        it("raises before the error for a repeated name", () => {
          const source = `${names(10_000).join("")}(?<n1>)`;

          assertRegexParseError(source, message, 98_900);
          assertRegexParseError(source, message, 98_900, {dupnames: true});
        });

        it("raises after the errors in the name", () => {
          assertRegexParseError(
            `${names(10_000).join("")}(?<a`,
            "syntax error in subpattern name (missing terminator?)",
            98_898,
          );
        });

        it("counts a repeated name with another number", () => {
          const opts = {dupnames: true};

          assertFits("(?<n>)".repeat(10_000), opts);

          assertRegexParseError("(?<n>)".repeat(10_001), message, 60_005, opts);
        });

        it("counts a repeated name with the same number once", () => {
          const start = "(?|(?<a>)|(?<a>))";

          assertFits(start + names(9999).join(""));

          assertRegexParseError(
            start + names(10_000).join(""),
            message,
            98_910,
          );
        });

        it("raises on a repeated name with the same number past the limit", () => {
          assertRegexParseError(
            `(?|(?<a>)${names(9999).join("")}|(?<a>))`,
            message,
            98_898,
          );
        });
      });

      it("raises on unrecognized character after (?P", () => {
        assertRegexParseError("(?Px)", "unrecognized character after (?P", 4);
      });

      it("raises on unrecognized character after (?", () => {
        assertRegexParseError(
          "(?_x)",
          "unrecognized character after (? or (?-",
          3,
        );
      });
    });

    describe("inline options", () => {
      it("parses option setting", () => {
        assert.deepEqual(
          RegexParser.parse("(?i)a"),
          concat(
            {type: "optionSetting", reset: false, set: "i", unset: ""},
            lit("a"),
          ),
        );
      });

      it("parses setting and unsetting multiple options", () => {
        assert.deepEqual(
          RegexParser.parse("(?im-sU)a"),
          concat(
            {type: "optionSetting", reset: false, set: "im", unset: "sU"},
            lit("a"),
          ),
        );
      });

      it("parses option group", () => {
        assert.deepEqual(RegexParser.parse("(?i:ab)"), {
          type: "optionGroup",
          reset: false,
          set: "i",
          unset: "",
          content: concat(lit("a"), lit("b")),
        });
      });

      it("parses option group with unset only", () => {
        assert.deepEqual(RegexParser.parse("(?-i:a)"), {
          type: "optionGroup",
          reset: false,
          set: "",
          unset: "i",
          content: lit("a"),
        });
      });

      it("parses reset setting", () => {
        assert.deepEqual(
          RegexParser.parse("(?^)a"),
          concat(
            {type: "optionSetting", reset: true, set: "", unset: ""},
            lit("a"),
          ),
        );
      });

      it("parses reset with following options", () => {
        assert.deepEqual(RegexParser.parse("(?^i:a)"), {
          type: "optionGroup",
          reset: true,
          set: "i",
          unset: "",
          content: lit("a"),
        });
      });

      it("parses empty unset as no-op", () => {
        assert.deepEqual(
          RegexParser.parse("(?-)a"),
          concat(
            {type: "optionSetting", reset: false, set: "", unset: ""},
            lit("a"),
          ),
        );
      });

      it("allows duplicate names after inline J setting", () => {
        assert.deepEqual(
          RegexParser.parse("(?J)(?<x>a)(?<x>b)"),
          concat(
            {type: "optionSetting", reset: false, set: "J", unset: ""},
            grp(1, lit("a"), "x"),
            grp(2, lit("b"), "x"),
          ),
        );
      });

      it("makes plain groups non-capturing after inline n setting", () => {
        assert.deepEqual(
          RegexParser.parse("(?n)(a)"),
          concat(
            {type: "optionSetting", reset: false, set: "n", unset: ""},
            {type: "nonCapturingGroup", content: lit("a")},
          ),
        );
      });

      it("restores parse options after enclosing group closes", () => {
        assertRegexParseError(
          "((?J))(?<x>a)(?<x>b)",
          "two named subpatterns have the same name (PCRE2_DUPNAMES not set)",
          18,
        );
      });

      it("restores parse options after alpha assertion closes", () => {
        assertRegexParseError(
          "(*pla:(?J))(?<x>a)(?<x>b)",
          "two named subpatterns have the same name (PCRE2_DUPNAMES not set)",
          23,
        );
      });

      it("restores parse options after assertion condition closes", () => {
        assert.deepEqual(RegexParser.parse("(?(?=(?x)a) b)"), {
          type: "conditional",
          condition: {
            kind: "assertion",
            assertion: {
              type: "lookaround",
              direction: "ahead",
              negated: false,
              atomic: true,
              content: concat(
                {type: "optionSetting", reset: false, set: "x", unset: ""},
                lit("a"),
              ),
              lengths: null,
            },
          },
          yes: concat(lit(" "), lit("b")),
          no: null,
        });
      });

      it("parses option setting without letters", () => {
        assert.deepEqual(RegexParser.parse("(?)"), {
          type: "optionSetting",
          reset: false,
          set: "",
          unset: "",
        });
      });

      it("parses ASCII option pair", () => {
        assert.deepEqual(
          RegexParser.parse("(?aD)b"),
          concat(
            {type: "optionSetting", reset: false, set: "aD", unset: ""},
            lit("b"),
          ),
        );
      });

      it("parses bare ASCII option letter", () => {
        assert.deepEqual(
          RegexParser.parse("(?a)b"),
          concat(
            {type: "optionSetting", reset: false, set: "a", unset: ""},
            lit("b"),
          ),
        );
      });

      it("parses unset ASCII option letter", () => {
        assert.deepEqual(
          RegexParser.parse("(?-a)b"),
          concat(
            {type: "optionSetting", reset: false, set: "", unset: "a"},
            lit("b"),
          ),
        );
      });

      it("parses multiple ASCII option pairs", () => {
        assert.deepEqual(
          RegexParser.parse("(?aDaW)b"),
          concat(
            {type: "optionSetting", reset: false, set: "aDaW", unset: ""},
            lit("b"),
          ),
        );
      });

      it("parses ASCII option group", () => {
        assert.deepEqual(RegexParser.parse("(?aP:b)"), {
          type: "optionGroup",
          reset: false,
          set: "aP",
          unset: "",
          content: lit("b"),
        });
      });

      it("raises on invalid ASCII option pair", () => {
        assertRegexParseError(
          "(?aX)b",
          "unrecognized character after (? or (?-",
          4,
        );
      });

      it("raises on unrecognized option letter", () => {
        assertRegexParseError(
          "(?z)a",
          "unrecognized character after (? or (?-",
          3,
        );
      });

      it("raises on options at end of pattern", () => {
        assertRegexParseError("(?i", "missing closing parenthesis", 3);
      });

      it("raises on hyphen after reset", () => {
        assertRegexParseError("(?^-i)a", "invalid hyphen in option setting", 4);
      });
    });

    describe("literal", () => {
      it("parses ASCII character", () => {
        assert.deepEqual(RegexParser.parse("a"), lit("a"));
      });

      it("parses non-ASCII BMP character", () => {
        assert.deepEqual(RegexParser.parse("é"), {
          type: "literal",
          codePoint: 233,
        });
      });

      it("parses astral character as a single literal", () => {
        assert.deepEqual(RegexParser.parse("😀"), {
          type: "literal",
          codePoint: 128512,
        });
      });
    });

    describe("lookbehind lengths", () => {
      const lookbehindLengths = (source) => {
        const lengths = [];

        walkAst(RegexParser.parse(source), (node) => {
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          if (node.type === "lookaround" && node.direction === "behind") {
            lengths.push(node.lengths);
          }
        });

        return lengths;
      };

      it("branches of fixed length", () => {
        assert.deepEqual(lookbehindLengths("(?<=a|bcd)"), [[1, 3]]);
      });

      it("an empty branch", () => {
        assert.deepEqual(lookbehindLengths("(?<=|a)"), [[0, 1]]);
      });

      it("a branch of variable length", () => {
        assert.deepEqual(lookbehindLengths("(?<=a{1,3}|b)"), [[[1, 3], 1]]);
      });

      it("the min of the shortest branch", () => {
        assert.deepEqual(lookbehindLengths("(?<=a?|bc)"), [
          [
            [0, 1],
            [0, 2],
          ],
        ]);
      });

      it("branches of a group", () => {
        assert.deepEqual(lookbehindLengths("(?<=x(?:a|bc))"), [[[2, 3]]]);
      });

      it("a repeated item", () => {
        assert.deepEqual(lookbehindLengths("(?<=(?:ab){2}c{0})"), [[4]]);
      });

      it("a line break sequence", () => {
        assert.deepEqual(lookbehindLengths("(?<=\\R)"), [[[1, 2]]]);
      });

      it("an item without a length", () => {
        assert.deepEqual(lookbehindLengths("(?<=^(?i)(?=abc){2}a)"), [[1]]);
      });

      it("a conditional group without a no branch", () => {
        assert.deepEqual(lookbehindLengths("(a)?(?<=(?(1)bc))"), [[2]]);
      });

      it("a conditional group with an assertion", () => {
        assert.deepEqual(lookbehindLengths("(?<=(?(?<=ab)c|de))"), [
          [[1, 2]],
          [2],
        ]);
      });

      it("a DEFINE group", () => {
        assert.deepEqual(lookbehindLengths("(?<=(?(DEFINE)abc)d)"), [[1]]);
      });

      it("a branch that (*ACCEPT) ends", () => {
        assert.deepEqual(lookbehindLengths("(?<=ab(*ACCEPT)c)"), [[2]]);
      });

      it("a branch that (*FAIL) ends", () => {
        assert.deepEqual(lookbehindLengths("(?<=a(*FAIL)c|b)"), [[1, 1]]);
      });

      it("a forward reference to a name", () => {
        assert.deepEqual(lookbehindLengths("(?<=(?&n))(?<n>ab)"), [[2]]);
      });

      it("a backreference", () => {
        assert.deepEqual(lookbehindLengths("(ab?)(?<=\\1)"), [[[1, 2]]]);
      });

      it("a call to a number that several groups have", () => {
        assert.deepEqual(lookbehindLengths("(?<=(?1))(?|(a)|(bc))"), [[1]]);
      });

      it("nested lookbehinds", () => {
        assert.deepEqual(lookbehindLengths("(?<=(?<=ab)(?=(?<=c?))d)"), [
          [1],
          [2],
          [[0, 1]],
        ]);
      });

      it("a lookbehind in a group and in a condition", () => {
        assert.deepEqual(lookbehindLengths("((?<=a))(?(?<=bc)d|(?<=e?))"), [
          [1],
          [2],
          [[0, 1]],
        ]);
      });

      it("a repeated lookbehind", () => {
        assert.deepEqual(lookbehindLengths("(?<=ab)?c"), [[2]]);
      });

      it("no lengths for a lookbehind in a DEFINE group of another", () => {
        assert.deepEqual(lookbehindLengths("(?<=(?(DEFINE)(?<=a)))"), [
          [0],
          null,
        ]);
      });

      it("no lengths for a lookbehind after (*ACCEPT) in another", () => {
        assert.deepEqual(lookbehindLengths("(?<=(*ACCEPT)(?<=a))"), [
          [0],
          null,
        ]);
      });

      it("lengths for a called lookbehind in a DEFINE group", () => {
        assert.deepEqual(
          lookbehindLengths("(?<=(?(DEFINE)(?<n>(?<=ab)))(?&n))"),
          [[0], [2]],
        );
      });
    });

    describe("lookarounds", () => {
      it("parses positive lookahead", () => {
        assert.deepEqual(RegexParser.parse("(?=a)"), {
          type: "lookaround",
          direction: "ahead",
          negated: false,
          atomic: true,
          content: lit("a"),
          lengths: null,
        });
      });

      it("parses negative lookahead", () => {
        assert.deepEqual(RegexParser.parse("(?!a)"), {
          type: "lookaround",
          direction: "ahead",
          negated: true,
          atomic: true,
          content: lit("a"),
          lengths: null,
        });
      });

      it("parses positive lookbehind", () => {
        assert.deepEqual(RegexParser.parse("(?<=a)"), {
          type: "lookaround",
          direction: "behind",
          negated: false,
          atomic: true,
          content: lit("a"),
          lengths: [1],
        });
      });

      it("parses negative lookbehind", () => {
        assert.deepEqual(RegexParser.parse("(?<!a)"), {
          type: "lookaround",
          direction: "behind",
          negated: true,
          atomic: true,
          content: lit("a"),
          lengths: [1],
        });
      });

      it("parses capturing group inside lookahead", () => {
        assert.deepEqual(RegexParser.parse("(?=(a))"), {
          type: "lookaround",
          direction: "ahead",
          negated: false,
          atomic: true,
          content: grp(1, lit("a")),
          lengths: null,
        });
      });

      it("parses quantified lookahead", () => {
        assert.deepEqual(
          RegexParser.parse("(?=a)*"),
          quant(0, null, "greedy", {
            type: "lookaround",
            direction: "ahead",
            negated: false,
            atomic: true,
            content: lit("a"),
            lengths: null,
          }),
        );
      });

      it("parses bounded variable-length lookbehind", () => {
        assert.deepEqual(RegexParser.parse("(?<=a{0,255})"), {
          type: "lookaround",
          direction: "behind",
          negated: false,
          atomic: true,
          content: quant(0, 255, "greedy", lit("a")),
          lengths: [[0, 255]],
        });
      });

      it("parses lookbehind with variable-length alternation", () => {
        assert.deepEqual(RegexParser.parse("(?<=(a|bc))"), {
          type: "lookaround",
          direction: "behind",
          negated: false,
          atomic: true,
          content: grp(1, {
            type: "alternation",
            branches: [lit("a"), concat(lit("b"), lit("c"))],
          }),
          lengths: [[1, 2]],
        });
      });

      it("parses lookahead nested inside lookbehind", () => {
        assert.deepEqual(RegexParser.parse("(?<=(?=a*)b)"), {
          type: "lookaround",
          direction: "behind",
          negated: false,
          atomic: true,
          content: concat(
            {
              type: "lookaround",
              direction: "ahead",
              negated: false,
              atomic: true,
              content: quant(0, null, "greedy", lit("a")),
              lengths: null,
            },
            lit("b"),
          ),
          lengths: [1],
        });
      });

      it("parses a long fixed-length lookbehind", () => {
        assert.deepEqual(RegexParser.parse("(?<=a{300})"), {
          type: "lookaround",
          direction: "behind",
          negated: false,
          atomic: true,
          content: quant(300, 300, "greedy", lit("a")),
          lengths: [300],
        });
      });

      it("parses a backreference to a fixed-length group in a lookbehind", () => {
        assert.deepEqual(
          RegexParser.parse("(a{5})(?<=\\1)"),
          concat(grp(1, quant(5, 5, "greedy", lit("a"))), {
            type: "lookaround",
            direction: "behind",
            negated: false,
            atomic: true,
            content: {type: "backreference", number: 1, name: null},
            lengths: [5],
          }),
        );
      });

      it("parses a forward reference in a lookbehind", () => {
        assert.deepEqual(
          RegexParser.parse("(?<=\\1)(a)"),
          concat(
            {
              type: "lookaround",
              direction: "behind",
              negated: false,
              atomic: true,
              content: {type: "backreference", number: 1, name: null},
              lengths: [1],
            },
            grp(1, lit("a")),
          ),
        );
      });

      it("parses a subroutine call to a fixed-length group in a lookbehind", () => {
        assert.deepEqual(
          RegexParser.parse("(a{5})(?<=(?1))"),
          concat(
            {type: "startOption", name: "neededAfterStart", value: null},
            {type: "startOption", name: "neededCharacter", value: 97},
            minLength(5),
            risky(20),
            grp(1, quant(5, 5, "greedy", lit("a"))),
            {
              type: "lookaround",
              direction: "behind",
              negated: false,
              atomic: true,
              content: {type: "subroutine", number: 1, name: null},
              lengths: [5],
            },
          ),
        );
      });

      it("raises on unbounded lookbehind", () => {
        assertRegexParseError(
          "(?<=a*)b",
          "length of lookbehind assertion is not limited",
          0,
        );
      });

      it("raises on unbounded lookbehind not at pattern start", () => {
        assertRegexParseError(
          "x(?<=a+)b",
          "length of lookbehind assertion is not limited",
          1,
        );
      });

      it("raises on unbounded negative lookbehind", () => {
        assertRegexParseError(
          "(?<!a*)b",
          "length of lookbehind assertion is not limited",
          0,
        );
      });

      it("raises on too long lookbehind branch", () => {
        assertRegexParseError(
          "(?<=a{0,256})b",
          "branch too long in variable-length lookbehind assertion",
          0,
        );
      });

      it("raises on a fixed branch over 255 chars beside a variable branch", () => {
        assertRegexParseError(
          "(?<=a{300}|a{1,2})",
          "branch too long in variable-length lookbehind assertion",
          0,
        );
      });

      it("raises on a fixed-length lookbehind over 65535 chars", () => {
        assertRegexParseError(
          "(?<=a{65535}b)",
          "lookbehind assertion is too long",
          0,
        );
      });

      it("raises on a backreference to a variable-length group in a lookbehind", () => {
        assertRegexParseError(
          "(a+)(?<=\\1)",
          "length of lookbehind assertion is not limited",
          4,
        );
      });

      it("raises on a forward reference to a variable-length group in a lookbehind", () => {
        assertRegexParseError(
          "(?<=\\1)(a+)",
          "length of lookbehind assertion is not limited",
          0,
        );
      });

      it("raises on a backreference in a lookbehind when the pattern uses branch reset", () => {
        assertRegexParseError(
          "(?|(a)|(b))(?<=\\1)",
          "length of lookbehind assertion is not limited",
          11,
        );
      });

      it("raises on a backreference to a duplicated name in a lookbehind", () => {
        assertRegexParseError(
          "(?J)(?<g>a)(?<g>b)(?<=\\k<g>)",
          "length of lookbehind assertion is not limited",
          18,
        );
      });

      it("raises on a subroutine call to a variable-length group in a lookbehind", () => {
        assertRegexParseError(
          "(a+)(?<=(?1))",
          "length of lookbehind assertion is not limited",
          4,
        );
      });

      it("raises on a recursive subroutine call in a lookbehind", () => {
        assertRegexParseError(
          "(a(?1)?)(?<=(?1))",
          "length of lookbehind assertion is not limited",
          8,
        );
      });

      it("raises on whole-pattern recursion in a lookbehind", () => {
        assertRegexParseError(
          "(?<=(?R))x",
          "length of lookbehind assertion is not limited",
          0,
        );
      });

      it("raises on an unbounded option group in a lookbehind", () => {
        assertRegexParseError(
          "(?<=(?i:a+))",
          "length of lookbehind assertion is not limited",
          0,
        );
      });

      it("raises on an unbounded conditional branch in a lookbehind", () => {
        assertRegexParseError(
          "(a)(?<=(?(1)x+|y))",
          "length of lookbehind assertion is not limited",
          3,
        );
      });

      it("raises on a missing reference inside a lookbehind", () => {
        assertRegexParseError(
          "(?<=\\1)",
          "reference to non-existent subpattern",
          6,
        );
      });

      it("reports a lookbehind error before a missing reference", () => {
        assertRegexParseError(
          "(?2)(?<=a+)",
          "length of lookbehind assertion is not limited",
          4,
        );
      });

      it("raises on \\C in a lookbehind in Unicode mode", () => {
        assertRegexParseError(
          "(?<=\\C)a",
          "\\C is not allowed in a lookbehind assertion in UTF-8 mode",
          0,
          {unicode: true},
        );

        assertRegexParseError(
          "(*UTF)(?<=\\C)a",
          "\\C is not allowed in a lookbehind assertion in UTF-8 mode",
          6,
        );
      });

      it("raises on \\C in a group called in a lookbehind in Unicode mode", () => {
        assertRegexParseError(
          "(\\C)(?<=(?1))a",
          "\\C is not allowed in a lookbehind assertion in UTF-8 mode",
          4,
          {unicode: true},
        );
      });

      it("reports the first problem in a lookbehind", () => {
        assertRegexParseError(
          "(?<=\\Ca*)b",
          "\\C is not allowed in a lookbehind assertion in UTF-8 mode",
          0,
          {unicode: true},
        );

        assertRegexParseError(
          "(?<=\\C|a*)b",
          "\\C is not allowed in a lookbehind assertion in UTF-8 mode",
          0,
          {unicode: true},
        );

        assertRegexParseError(
          "(?<=\\K\\C)b",
          "\\C is not allowed in a lookbehind assertion in UTF-8 mode",
          0,
          {unicode: true},
        );

        assertRegexParseError(
          "(?<=a*|\\5)",
          "length of lookbehind assertion is not limited",
          0,
        );
      });

      it("reports a problem in an outer lookbehind before a later nested one", () => {
        assertRegexParseError(
          "(?<=a*(?<=b*))c",
          "length of lookbehind assertion is not limited",
          0,
        );
      });

      it("reports a problem in a nested lookbehind before a later one in the outer", () => {
        assertRegexParseError(
          "(?<=(?=(?<=\\C))a*)b",
          "\\C is not allowed in a lookbehind assertion in UTF-8 mode",
          7,
          {unicode: true},
        );
      });

      it("checks a lookbehind condition inside a lookbehind", () => {
        assertRegexParseError(
          "(?<=(?(?<=\\C)a|b))",
          "\\C is not allowed in a lookbehind assertion in UTF-8 mode",
          6,
          {unicode: true},
        );
      });

      it("raises on an unbounded quantifier in a lookbehind whatever it repeats", () => {
        assertRegexParseError(
          "(?<=(?:)*)a",
          "length of lookbehind assertion is not limited",
          0,
        );

        assertRegexParseError(
          "(?<=(?:a*){0})b",
          "length of lookbehind assertion is not limited",
          0,
        );

        assertRegexParseError(
          "(?<=(?<=a)*)b",
          "length of lookbehind assertion is not limited",
          0,
        );
      });

      it("raises on a reference in a lookbehind to a group it stands in", () => {
        assertRegexParseError(
          "(a(?<=\\1))b",
          "length of lookbehind assertion is not limited",
          2,
        );

        assertRegexParseError(
          "(a(?<=(?1)))b",
          "length of lookbehind assertion is not limited",
          2,
        );
      });

      it("raises on a too long lookbehind before looking at what follows", () => {
        assertRegexParseError(
          "(?<=a{65535}a?)b",
          "lookbehind assertion is too long",
          0,
        );

        assertRegexParseError(
          "(?<=a{65535}(?:a)*)b",
          "lookbehind assertion is too long",
          0,
        );

        assertRegexParseError(
          "(?<=(?:a{40000}a{40000}){0})b",
          "lookbehind assertion is too long",
          0,
        );
      });

      it("raises on too many branches in a lookbehind", () => {
        assertRegexParseError(
          `(?<=${"a|".repeat(2001)}a)b`,
          "lookbehind is too complicated",
          0,
        );

        assertRegexParseError(
          "[[:>:]]".repeat(2002),
          "lookbehind is too complicated",
          0,
        );

        assertRegexParseError(
          `(?<=${"a|".repeat(2000)}(?(?<=x)a|b))`,
          "lookbehind is too complicated",
          0,
        );
      });

      it("measures long chains of groups that call each other", () => {
        // The group at each number up to the count calls the next one
        const chain = (count, buildGroup) => {
          const groups = Array.from({length: count - 1}, (_item, index) =>
            buildGroup(index + 2),
          );

          return `(?<=(?1))${groups.join("")}(a)`;
        };

        const callChain = (count) => chain(count, (next) => `((?${next}))`);

        const lookbehindChain = (count) =>
          chain(count, (next) => `((?<=(?${next})))`);

        const message = "lookbehind is too complicated";

        assert.doesNotThrow(() => RegexParser.parse(callChain(2000)));
        assertRegexParseError(callChain(2001), message, 0);

        assert.doesNotThrow(() => RegexParser.parse(lookbehindChain(667)));

        // A lookbehind measured before has 65535 in the high 32 bits
        assertRegexParseError(lookbehindChain(668), message, 281470681751909);
        assertRegexParseError(lookbehindChain(1000), message, 281470681743381);
        assertRegexParseError(lookbehindChain(1001), message, 12892);

        // Also when its branches have different fixed lengths
        assertRegexParseError(
          chain(600, (next) => `((?<=a|(?${next})bb))`),
          message,
          65535 * 2 ** 32 + 1621,
        );

        // Its shortest length when a branch varies
        assertRegexParseError(
          chain(700, (next) => `((?<=(?${next})bb?))`),
          message,
          2 ** 32 + 9520,
        );

        assertRegexParseError(
          chain(700, (next) => `((?<=(?${next})b?))`),
          message,
          8919,
        );
      });

      it("skips lookbehinds inside DEFINE in a lookbehind", () => {
        assert.doesNotThrow(() =>
          RegexParser.parse("(?<=(?(DEFINE)(?<=a*)))b"),
        );
      });

      it("ignores what follows (*ACCEPT) or (*FAIL) in a lookbehind branch", () => {
        assert.doesNotThrow(() => RegexParser.parse("(?<=a(*ACCEPT)b*)c"));

        assert.doesNotThrow(() => RegexParser.parse("(?<=a(*F)b*)c"));
      });

      it("measures a call to a duplicated number by its first group", () => {
        assert.doesNotThrow(() =>
          RegexParser.parse("(?|(a)|(?<n>b*))(?<=(?&n))"),
        );
      });

      it("reports a lookbehind with a long name three chars before its colon", () => {
        assertRegexParseError(
          "x(*naplb:a*)",
          "length of lookbehind assertion is not limited",
          5,
        );

        assertRegexParseError(
          "x(*positive_lookbehind:a*)",
          "length of lookbehind assertion is not limited",
          19,
        );
      });

      it("raises on \\K inside lookaround", () => {
        assertRegexParseError(
          "(?=a\\K)",
          "\\K is not allowed in lookarounds (but see PCRE2_EXTRA_ALLOW_LOOKAROUND_BSK)",
          7,
        );
      });

      it("reports a \\K error before a missing reference after the \\K", () => {
        assertRegexParseError(
          "(?=\\K\\5)",
          "\\K is not allowed in lookarounds (but see PCRE2_EXTRA_ALLOW_LOOKAROUND_BSK)",
          8,
        );
      });

      it("reports a missing call in a lookbehind at its own position", () => {
        assertRegexParseError(
          "(?5)(?<=(?5))",
          "reference to non-existent subpattern",
          11,
        );
      });

      it("reports a missing name in a lookbehind at its own position", () => {
        assertRegexParseError(
          "\\k<n>(?<=\\k<n>)",
          "reference to non-existent subpattern",
          12,
        );
      });

      it("reports the \\K error at the end of the pattern", () => {
        assertRegexParseError(
          "(?=a\\K)xyz",
          "\\K is not allowed in lookarounds (but see PCRE2_EXTRA_ALLOW_LOOKAROUND_BSK)",
          10,
        );
      });
    });

    describe("quantifiers", () => {
      it("parses * as 0 to unbounded", () => {
        assert.deepEqual(
          RegexParser.parse("a*"),
          quant(0, null, "greedy", lit("a")),
        );
      });

      it("parses + as 1 to unbounded", () => {
        assert.deepEqual(
          RegexParser.parse("a+"),
          quant(1, null, "greedy", lit("a")),
        );
      });

      it("parses ? as 0 to 1", () => {
        assert.deepEqual(
          RegexParser.parse("a?"),
          quant(0, 1, "greedy", lit("a")),
        );
      });

      it("parses {n} as exact count", () => {
        assert.deepEqual(
          RegexParser.parse("a{3}"),
          quant(3, 3, "greedy", lit("a")),
        );
      });

      it("parses {n,} as n to unbounded", () => {
        assert.deepEqual(
          RegexParser.parse("a{2,}"),
          quant(2, null, "greedy", lit("a")),
        );
      });

      it("parses {n,m} as range", () => {
        assert.deepEqual(
          RegexParser.parse("a{2,5}"),
          quant(2, 5, "greedy", lit("a")),
        );
      });

      it("parses {,m} as 0 to m", () => {
        assert.deepEqual(
          RegexParser.parse("a{,5}"),
          quant(0, 5, "greedy", lit("a")),
        );
      });

      it("parses lazy mode", () => {
        assert.deepEqual(
          RegexParser.parse("a*?"),
          quant(0, null, "lazy", lit("a")),
        );
      });

      it("parses possessive mode", () => {
        assert.deepEqual(
          RegexParser.parse("a++"),
          quant(1, null, "possessive", lit("a")),
        );
      });

      it("parses lazy mode on {} quantifier", () => {
        assert.deepEqual(
          RegexParser.parse("a{2,5}?"),
          quant(2, 5, "lazy", lit("a")),
        );
      });

      it("parses possessive mode on {} quantifier", () => {
        assert.deepEqual(
          RegexParser.parse("a{2,5}+"),
          quant(2, 5, "possessive", lit("a")),
        );
      });

      it("skips ignored chars before the mode suffix", () => {
        assert.deepEqual(
          RegexParser.parse("a* \\E\\Q\\E(?#c) #d\n?", {extended: true}),
          quant(0, null, "lazy", lit("a")),
        );
      });

      it("doesn't read a quoted ? as the mode suffix", () => {
        assert.deepEqual(
          RegexParser.parse("a*\\Q?\\E"),
          concat(needed("?"), quant(0, null, "greedy", lit("a")), lit("?")),
        );
      });

      it("binds to the last atom only", () => {
        assert.deepEqual(
          RegexParser.parse("ab*"),
          concat(lit("a"), quant(0, null, "greedy", lit("b"))),
        );
      });

      it("quantifies astral character", () => {
        assert.deepEqual(
          RegexParser.parse("😀*"),
          quant(0, null, "greedy", {type: "literal", codePoint: 128512}),
        );
      });

      it("accepts maximum repetition count", () => {
        assert.deepEqual(
          RegexParser.parse("a{65535}"),
          quant(65535, 65535, "greedy", lit("a")),
        );
      });

      it("parses { without bounds as literal", () => {
        assert.deepEqual(RegexParser.parse("a{"), concat(lit("a"), lit("{")));
      });

      it("parses incomplete bounds as literals", () => {
        assert.deepEqual(
          RegexParser.parse("a{2,"),
          concat(lit("a"), lit("{"), lit("2"), lit(",")),
        );
      });

      it("parses two bounds without a comma as literals", () => {
        assert.deepEqual(
          RegexParser.parse("a{2 3}"),
          concat(...Array.from("a{2 3}", lit)),
        );
      });

      it("parses unmatched } as literal", () => {
        assert.deepEqual(RegexParser.parse("a}"), concat(lit("a"), lit("}")));
      });

      it("raises when quantifier has nothing to repeat", () => {
        assertRegexParseError(
          "*",
          "quantifier does not follow a repeatable item",
          1,
        );
      });

      it("raises when quantifier follows quantifier", () => {
        assertRegexParseError(
          "a**",
          "quantifier does not follow a repeatable item",
          3,
        );
      });

      it("raises before the mode suffix", () => {
        assertRegexParseError(
          "^*?a",
          "quantifier does not follow a repeatable item",
          2,
        );
      });

      it("raises when quantifier follows option setting", () => {
        assertRegexParseError(
          "a(?i)*",
          "quantifier does not follow a repeatable item",
          6,
        );
      });

      it("raises when {} quantifier has nothing to repeat", () => {
        assertRegexParseError(
          "{2}",
          "quantifier does not follow a repeatable item",
          3,
        );
      });

      it("raises when numbers are out of order", () => {
        assertRegexParseError(
          "a{2,1}",
          "numbers out of order in {} quantifier",
          5,
        );
      });

      it("raises when number is too big", () => {
        assertRegexParseError("a{65536}", "number too big in {} quantifier", 7);
      });
    });

    describe("quoting", () => {
      it("parses quoted metacharacters as literals", () => {
        assert.deepEqual(
          RegexParser.parse("\\Qa*\\E"),
          concat(lit("a"), lit("*")),
        );
      });

      it("binds quantifier after \\E to the last quoted char", () => {
        assert.deepEqual(
          RegexParser.parse("\\Qab\\E*"),
          concat(lit("a"), quant(0, null, "greedy", lit("b"))),
        );
      });

      it("quotes to the end of pattern without \\E", () => {
        assert.deepEqual(
          RegexParser.parse("a\\Qb*"),
          concat(lit("a"), lit("b"), lit("*")),
        );
      });

      it("ignores \\E without preceding \\Q", () => {
        assert.deepEqual(
          RegexParser.parse("a\\Eb"),
          concat(lit("a"), lit("b")),
        );
      });

      it("quotes group metacharacters", () => {
        assert.deepEqual(RegexParser.parse("\\Q(\\E"), lit("("));
      });

      it("parses empty quote as nothing", () => {
        assert.deepEqual(RegexParser.parse("\\Q\\Ea"), lit("a"));
      });

      it("preserves whitespace inside quote in extended mode", () => {
        assert.deepEqual(
          RegexParser.parse("\\Qa b\\E", {extended: true}),
          concat(lit("a"), lit(" "), lit("b")),
        );
      });

      it("raises when quantifier follows empty quote at pattern start", () => {
        assertRegexParseError(
          "\\Q\\E*",
          "quantifier does not follow a repeatable item",
          5,
        );
      });
    });

    describe("start options", () => {
      it("parses option verb", () => {
        assert.deepEqual(
          RegexParser.parse("(*UCP)a"),
          concat({type: "startOption", name: "UCP", value: null}, lit("a")),
        );
      });

      it("parses multiple option verbs", () => {
        assert.deepEqual(
          RegexParser.parse("(*UTF)(*UCP)a"),
          concat(
            {type: "startOption", name: "skipsTornStart", value: null},
            {type: "startOption", name: "UTF", value: null},
            {type: "startOption", name: "UCP", value: null},
            lit("a"),
          ),
        );
      });

      it("puts an option in front when a match can't start inside a CRLF pair", () => {
        const option = {
          type: "startOption",
          name: "skipsStartInsideCrlf",
          value: null,
        };

        const crlf = {type: "startOption", name: "CRLF", value: null};

        assert.deepEqual(
          RegexParser.parse("(*CRLF)ab"),
          concat(option, crlf, lit("a"), lit("b")),
        );

        assert.deepEqual(
          RegexParser.parse("a", {newline: "any"}),
          concat(option, lit("a")),
        );

        assert.deepEqual(
          RegexParser.parse("(*LF)a", {newline: "crlf"}),
          concat({type: "startOption", name: "LF", value: null}, lit("a")),
        );
      });

      it("puts the skipped starts of a pattern with \\C in front", () => {
        assert.deepEqual(
          RegexParser.parse("(*UTF)a\\C{2}", {newline: "crlf"}).items.slice(
            0,
            4,
          ),
          [
            {type: "startOption", name: "skipsTornStart", value: null},
            {type: "startOption", name: "minLength", value: 3},
            {type: "startOption", name: "skipsStartInsideCrlf", value: null},
            {type: "startOption", name: "UTF", value: null},
          ],
        );
      });

      it("puts the skipped starts of a pattern with a UTF verb in front", () => {
        for (const name of ["UTF", "UTF8"]) {
          assert.deepEqual(
            RegexParser.parse(`(*${name})a`),
            concat(
              {type: "startOption", name: "skipsTornStart", value: null},
              {type: "startOption", name: name, value: null},
              lit("a"),
            ),
          );
        }
      });

      it("doesn't put the skipped starts in front with only the unicode option", () => {
        assert.deepEqual(RegexParser.parse("a", {unicode: true}), lit("a"));
      });

      it("doesn't put the skipped starts in front when a match can start with anything", () => {
        assert.deepEqual(
          RegexParser.parse("(*UTF)x*"),
          concat(
            {type: "startOption", name: "UTF", value: null},
            {
              type: "quantifier",
              min: 0,
              max: null,
              mode: "greedy",
              item: lit("x"),
            },
          ),
        );
      });

      it("puts the least length of a pattern with a backreference in its group in front", () => {
        assert.deepEqual(RegexParser.parse("(aa|b\\1?)", {}), {
          type: "concatenation",
          items: [
            {type: "startOption", name: "minLength", value: 2},
            {
              type: "group",
              number: 1,
              name: null,
              content: {
                type: "alternation",
                branches: [
                  {
                    type: "concatenation",
                    items: [
                      {type: "literal", codePoint: 97},
                      {type: "literal", codePoint: 97},
                    ],
                  },
                  {
                    type: "concatenation",
                    items: [
                      {type: "literal", codePoint: 98},
                      {
                        type: "quantifier",
                        min: 0,
                        max: 1,
                        mode: "greedy",
                        item: {type: "backreference", number: 1, name: null},
                      },
                    ],
                  },
                ],
              },
            },
          ],
        });
      });

      it("puts the risky length in front", () => {
        assert.deepEqual(
          RegexParser.parse("(1+)+$"),
          concat(
            minLength(1),
            risky(16),
            quant(
              1,
              null,
              "greedy",
              grp(1, quant(1, null, "greedy", lit("1"))),
            ),
            {type: "anchor", kind: "lineEnd"},
          ),
        );
      });

      it("puts the risky length in front only when no possessive repeat rules it out", () => {
        const source = "(?:\\w+\\s)+x";
        const opts = {ucp: true, unicode: true};

        const names = (ast) => ast.items.map((item) => item.name);

        assert.notInclude(
          names(RegexParser.parse(source, opts)),
          "riskyLength",
        );

        // Without this verb PCRE2 makes the \w+ possessive
        assert.deepInclude(
          RegexParser.parse(`(*NO_AUTO_POSSESS)${source}`, opts).items,
          risky(9),
        );
      });

      it("puts the needed character in front", () => {
        const crlf = {type: "startOption", name: "CRLF", value: null};

        const skips = {
          type: "startOption",
          name: "skipsStartInsideCrlf",
          value: null,
        };

        assert.deepEqual(
          RegexParser.parse("(*CRLF)a*b"),
          concat(
            needed("b"),
            skips,
            crlf,
            quant(0, null, "greedy", lit("a")),
            lit("b"),
          ),
        );
      });

      it("parses UTF8 alias", () => {
        assert.deepEqual(
          RegexParser.parse("(*UTF8)a"),
          concat(
            {type: "startOption", name: "skipsTornStart", value: null},
            {type: "startOption", name: "UTF8", value: null},
            lit("a"),
          ),
        );
      });

      it("parses newline convention verb", () => {
        assert.deepEqual(
          RegexParser.parse("(*CR)a"),
          concat({type: "startOption", name: "CR", value: null}, lit("a")),
        );
      });

      it("parses limit verb with value", () => {
        assert.deepEqual(
          RegexParser.parse("(*LIMIT_MATCH=1000)a"),
          concat(
            {type: "startOption", name: "LIMIT_MATCH", value: 1000},
            lit("a"),
          ),
        );
      });

      it("parses obsolete LIMIT_RECURSION limit verb", () => {
        assert.deepEqual(
          RegexParser.parse("(*LIMIT_RECURSION=1000)a"),
          concat(
            {type: "startOption", name: "LIMIT_RECURSION", value: 1000},
            lit("a"),
          ),
        );
      });

      it("switches to unicode mode with UTF verb", () => {
        assert.deepEqual(
          RegexParser.parse("(*UTF)\\x{100}"),
          concat(
            {type: "startOption", name: "skipsTornStart", value: null},
            {type: "startOption", name: "UTF", value: null},
            {type: "literal", codePoint: 256},
          ),
        );
      });

      it("keeps top-level alternation as one item", () => {
        assert.deepEqual(
          RegexParser.parse("(*UTF)a|b"),
          concat(
            {type: "startOption", name: "skipsTornStart", value: null},
            {type: "startOption", name: "UTF", value: null},
            {type: "alternation", branches: [lit("a"), lit("b")]},
          ),
        );
      });

      it("raises on option verb not at pattern start", () => {
        assertRegexParseError(
          "a(*UTF)",
          "(*VERB) not recognized or malformed",
          6,
        );
      });

      it("raises on limit verb without value", () => {
        assertRegexParseError(
          "(*LIMIT_MATCH)a",
          "(*VERB) not recognized or malformed",
          13,
        );
      });

      it("parses limit verb with the largest value", () => {
        assert.deepEqual(
          RegexParser.parse("(*LIMIT_MATCH=4294967289)a"),
          concat(
            {type: "startOption", name: "LIMIT_MATCH", value: 4_294_967_289},
            lit("a"),
          ),
        );
      });

      it("parses limit verb with leading zeros", () => {
        assert.deepEqual(
          RegexParser.parse("(*LIMIT_MATCH=000000004294967289)a"),
          concat(
            {type: "startOption", name: "LIMIT_MATCH", value: 4_294_967_289},
            lit("a"),
          ),
        );
      });

      describe("limit verb with a wrong value", () => {
        const assertLimitError = (source, position, opts) =>
          assertRegexParseError(
            source,
            "(*VERB) not recognized or malformed",
            position,
            opts,
          );

        it("raises on a value that isn't a number", () => {
          assertLimitError("(*LIMIT_MATCH=x)a", 14);
        });

        it("raises on an empty value", () => {
          assertLimitError("(*LIMIT_MATCH=)a", 14);
        });

        it("raises on a char after the digits", () => {
          assertLimitError("(*LIMIT_MATCH=12x)a", 16);
        });

        it("raises on a missing closing parenthesis", () => {
          assertLimitError("(*LIMIT_MATCH=12", 16);
        });

        it("raises on a value one over the largest", () => {
          assertLimitError("(*LIMIT_MATCH=4294967290)a", 23);
        });

        it("raises on a value with 11 digits", () => {
          assertLimitError("(*LIMIT_MATCH=42949672890)a", 24);
        });

        it("raises on a too big value with leading zeros", () => {
          assertLimitError("(*LIMIT_MATCH=000000004294967295)a", 31);
        });

        it("raises for each of the other limit verbs", () => {
          assertLimitError("(*LIMIT_DEPTH=x)a", 14);
          assertLimitError("(*LIMIT_HEAP=x)a", 13);
          assertLimitError("(*LIMIT_RECURSION=x)a", 18);
        });

        it("raises after UTF verb", () => {
          assertLimitError("(*UTF)(*LIMIT_MATCH=x)a", 20);
        });

        it("raises before the error of never UTF option", () => {
          assertLimitError("(*UTF)(*LIMIT_MATCH=x)a", 20, {never_utf: true});
        });
      });

      it("raises on UTF verb with never UTF option", () => {
        assertRegexParseError(
          "(*UTF)a",
          "using UTF is disabled by the application",
          6,
          {never_utf: true},
        );
      });

      it("raises on UTF8 verb with never UTF option", () => {
        assertRegexParseError(
          "(*UTF8)a",
          "using UTF is disabled by the application",
          7,
          {never_utf: true},
        );
      });

      it("raises on UTF verb preceded by other verbs with never UTF option", () => {
        assertRegexParseError(
          "(*CRLF)(*UTF)a",
          "using UTF is disabled by the application",
          13,
          {never_utf: true},
        );
      });

      it("raises past the last verb on UTF verb followed by other verbs with never UTF option", () => {
        assertRegexParseError(
          "(*UTF)(*CR)a",
          "using UTF is disabled by the application",
          11,
          {never_utf: true},
        );
      });

      it("raises past the last verb with unicode and never UTF options", () => {
        assertRegexParseError(
          "(*CR)a",
          "using UTF is disabled by the application",
          5,
          {never_utf: true, unicode: true},
        );
      });
    });

    describe("subroutine calls", () => {
      it("parses (?R) as whole-pattern recursion", () => {
        assert.deepEqual(
          RegexParser.parse("(?R)"),
          concat(risky(20), {
            type: "subroutine",
            number: 0,
            name: null,
          }),
        );
      });

      it("parses quantified recursion", () => {
        assert.deepEqual(
          RegexParser.parse("a(?R)?"),
          concat(
            minLength(1),
            risky(20),
            lit("a"),
            quant(0, 1, "greedy", {type: "subroutine", number: 0, name: null}),
          ),
        );
      });

      it("parses (?0) as whole-pattern recursion", () => {
        assert.deepEqual(
          RegexParser.parse("(?0)"),
          concat(risky(20), {
            type: "subroutine",
            number: 0,
            name: null,
          }),
        );
      });

      it("parses numeric call", () => {
        assert.deepEqual(
          RegexParser.parse("(a)(?1)"),
          concat(minLength(2), risky(20), grp(1, lit("a")), {
            type: "subroutine",
            number: 1,
            name: null,
          }),
        );
      });

      it("resolves negative relative call", () => {
        assert.deepEqual(
          RegexParser.parse("(a)(?-1)"),
          concat(minLength(2), risky(20), grp(1, lit("a")), {
            type: "subroutine",
            number: 1,
            name: null,
          }),
        );
      });

      it("resolves positive relative call", () => {
        assert.deepEqual(
          RegexParser.parse("(?+1)(a)"),
          concat(
            needed("a"),
            minLength(2),
            risky(20),
            {type: "subroutine", number: 1, name: null},
            grp(1, lit("a")),
          ),
        );
      });

      it("parses (?&name) call", () => {
        assert.deepEqual(
          RegexParser.parse("(?<x>a)(?&x)"),
          concat(minLength(2), risky(20), grp(1, lit("a"), "x"), {
            type: "subroutine",
            number: null,
            name: "x",
          }),
        );
      });

      it("parses (?P>name) call", () => {
        assert.deepEqual(
          RegexParser.parse("(?P<x>a)(?P>x)"),
          concat(minLength(2), risky(20), grp(1, lit("a"), "x"), {
            type: "subroutine",
            number: null,
            name: "x",
          }),
        );
      });

      it("parses \\g with angle-bracketed number", () => {
        assert.deepEqual(
          RegexParser.parse("(a)\\g<1>"),
          concat(minLength(2), risky(20), grp(1, lit("a")), {
            type: "subroutine",
            number: 1,
            name: null,
          }),
        );
      });

      it("parses \\g with quoted number", () => {
        assert.deepEqual(
          RegexParser.parse("(a)\\g'1'"),
          concat(minLength(2), risky(20), grp(1, lit("a")), {
            type: "subroutine",
            number: 1,
            name: null,
          }),
        );
      });

      it("parses \\g with angle-bracketed name", () => {
        assert.deepEqual(
          RegexParser.parse("(?<x>a)\\g<x>"),
          concat(minLength(2), risky(20), grp(1, lit("a"), "x"), {
            type: "subroutine",
            number: null,
            name: "x",
          }),
        );
      });

      it("resolves \\g with relative angle-bracketed number", () => {
        assert.deepEqual(
          RegexParser.parse("\\g<+1>(a)"),
          concat(
            needed("a"),
            minLength(2),
            risky(20),
            {type: "subroutine", number: 1, name: null},
            grp(1, lit("a")),
          ),
        );
      });

      it("raises on (?R without closing parenthesis", () => {
        assertRegexParseError(
          "(?R",
          "(?R (recursive pattern call) must be followed by a closing parenthesis",
          3,
        );
      });

      it("raises on call to non-existent group", () => {
        assertRegexParseError(
          "(a)(?2)",
          "reference to non-existent subpattern",
          6,
        );
      });

      it("raises on relative call before first group", () => {
        assertRegexParseError(
          "(?-1)",
          "reference to non-existent subpattern",
          4,
        );
      });

      it("raises on a relative zero call", () => {
        assertRegexParseError(
          "(a)(?+0)",
          "a relative value of zero is not allowed",
          7,
        );
      });

      it("raises on a relative zero \\g call", () => {
        assertRegexParseError(
          "(a)\\g<-0>",
          "a relative value of zero is not allowed",
          5,
        );
      });

      it("raises on a too big call number", () => {
        assertRegexParseError("(?99999)", "subpattern number is too big", 7);
      });

      it("raises on a too big \\g call number", () => {
        assertRegexParseError(
          "(a)\\g'+65535'",
          "subpattern number is too big",
          5,
        );
      });

      it("raises on relative \\g call before first group", () => {
        assertRegexParseError(
          "(a)\\g<-2>",
          "reference to non-existent subpattern",
          5,
        );
      });

      it("raises on (?+ at end of pattern", () => {
        assertRegexParseError("(?+", "missing closing parenthesis", 3);
      });

      it("raises on (?+ without a digit", () => {
        assertRegexParseError("(a)(?+ 1)", "digit expected after (?+", 7);
      });

      it("raises past a non-BMP character after (?+", () => {
        assertRegexParseError("(?+😀)", "digit expected after (?+", 5, {
          unicode: true,
        });
      });

      it("raises on (?&name without closing parenthesis", () => {
        assertRegexParseError("(?&n", "missing closing parenthesis", 4);
      });

      it("raises on (?P>name without closing parenthesis", () => {
        assertRegexParseError("(?P>n x)", "missing closing parenthesis", 5);
      });

      it("raises on numeric call without closing parenthesis", () => {
        assertRegexParseError("(?1x)(a)", "missing closing parenthesis", 3);
      });

      it("raises on (?&) without name", () => {
        assertRegexParseError("(?&)", "subpattern name expected", 3);
      });

      it("raises on (?&name) call to non-existent name", () => {
        assertRegexParseError(
          "(?<x>a)(?&y)",
          "reference to non-existent subpattern",
          10,
        );
      });

      it("raises on \\g<> without name", () => {
        assertRegexParseError("(a)\\g<>", "subpattern name expected", 6);
      });

      it("raises on \\g call to non-existent group", () => {
        assertRegexParseError(
          "(a)\\g<2>",
          "reference to non-existent subpattern",
          8,
        );
      });

      it("raises on invalid character in \\g number", () => {
        assertRegexParseError(
          "(a)\\g<1x>",
          "syntax error in subpattern number (missing terminator?)",
          7,
        );
      });
    });

    describe("unicode properties", () => {
      it("parses braced property", () => {
        assert.deepEqual(RegexParser.parse("\\p{L}"), {
          type: "unicodeProperty",
          name: "L",
          negated: false,
        });
      });

      it("parses single-letter property", () => {
        assert.deepEqual(RegexParser.parse("\\pL"), {
          type: "unicodeProperty",
          name: "L",
          negated: false,
        });
      });

      it("parses negated \\P property", () => {
        assert.deepEqual(RegexParser.parse("\\P{L}"), {
          type: "unicodeProperty",
          name: "L",
          negated: true,
        });
      });

      it("parses caret-negated property", () => {
        assert.deepEqual(RegexParser.parse("\\p{^L}"), {
          type: "unicodeProperty",
          name: "L",
          negated: true,
        });
      });

      it("parses double-negated property as positive", () => {
        assert.deepEqual(RegexParser.parse("\\P{^L}"), {
          type: "unicodeProperty",
          name: "L",
          negated: false,
        });
      });

      it("parses script property", () => {
        assert.deepEqual(RegexParser.parse("\\p{Greek}"), {
          type: "unicodeProperty",
          name: "scx=Grek",
          negated: false,
        });
      });

      it("parses name=value property", () => {
        assert.deepEqual(RegexParser.parse("\\p{sc=Greek}"), {
          type: "unicodeProperty",
          name: "sc=Grek",
          negated: false,
        });
      });

      it("gives each spelling of a property the same name", () => {
        const cases = [
          ["\\p{greek}", "scx=Grek"],
          ["\\p{Script=Grek}", "sc=Grek"],
          ["\\p{L&}", "LC"],
          ["\\p{bc=AL}", "bidiAL"],
          ["\\p{White_Space}", "space"],
          ["\\pl", "L"],
        ];

        for (const [source, name] of cases) {
          assert.deepEqual(RegexParser.parse(source), {
            type: "unicodeProperty",
            name: name,
            negated: false,
          });
        }
      });

      it("skips whitespace, hyphens and underscores before the caret", () => {
        for (const source of ["\\p{ ^Lu}", "\\p{_^-Lu}", "\\p{\t^ Lu}"]) {
          assert.deepEqual(RegexParser.parse(source), {
            type: "unicodeProperty",
            name: "Lu",
            negated: true,
          });
        }
      });

      it("doesn't count the skipped characters in the length of a name", () => {
        const source = "\\p{^" + "-".repeat(60) + "Lu" + " ".repeat(60) + "}";

        assert.deepEqual(RegexParser.parse(source), {
          type: "unicodeProperty",
          name: "Lu",
          negated: true,
        });
      });

      it("parses quantified property", () => {
        assert.deepEqual(
          RegexParser.parse("\\p{L}+"),
          quant(1, null, "greedy", {
            type: "unicodeProperty",
            name: "L",
            negated: false,
          }),
        );
      });

      it("parses properties as class members", () => {
        assert.deepEqual(RegexParser.parse("[\\p{L}\\P{N}]"), {
          type: "class",
          negated: false,
          items: [
            {type: "unicodeProperty", name: "L", negated: false},
            {type: "unicodeProperty", name: "N", negated: true},
          ],
        });
      });

      it("raises on bare \\p", () => {
        assertRegexParseError("\\p", "malformed \\P or \\p sequence", 2);
      });

      it("raises on \\p followed by a char that isn't a letter", () => {
        for (const source of ["\\p1", "\\P1", "\\p-", "\\pé"]) {
          assertRegexParseError(source, "malformed \\P or \\p sequence", 3);
        }
      });

      it("raises on \\p followed by a char that isn't a letter in class", () => {
        for (const source of ["[\\p]", "[\\p1]", "[\\p-a]"]) {
          assertRegexParseError(source, "malformed \\P or \\p sequence", 4);
        }
      });

      it("raises on unterminated property braces", () => {
        assertRegexParseError("\\p{L", "malformed \\P or \\p sequence", 4);
      });

      it("raises on empty property name", () => {
        assertRegexParseError("\\p{}", "unknown property after \\P or \\p", 4);
      });

      it("raises on unknown single-letter property", () => {
        assertRegexParseError("\\pQ", "unknown property after \\P or \\p", 3);
      });

      it("raises on unknown two-letter property", () => {
        assertRegexParseError(
          "\\p{Zz}",
          "unknown property after \\P or \\p",
          6,
        );
      });

      it("raises on unknown property with a longer name", () => {
        const cases = [
          ["\\p{Letter}", 10],
          ["\\p{gc=Lu}", 9],
          ["\\p{sc=}", 7],
          ["\\p{^}", 5],
          ["\\p{^^Lu}", 8],
          ["\\p{sc=^Grek}", 12],
          ["\\p{L.u}", 7],
          ["\\p{" + "a".repeat(48) + "}", 52],
        ];

        for (const [source, position] of cases) {
          assertRegexParseError(
            source,
            "unknown property after \\P or \\p",
            position,
          );
        }
      });

      it("raises on a character that no property name can have", () => {
        const cases = [
          ["\\p{L{}", 5],
          ["\\p{L%u}", 5],
          ["\\p{Lé}", 5],
          ["\\p{L\u00a0}", 5],
          ["\\p{😀}", 5],
        ];

        for (const [source, position] of cases) {
          assertRegexParseError(
            source,
            "malformed \\P or \\p sequence",
            position,
          );
        }
      });

      it("raises on a property name that is too long", () => {
        assertRegexParseError(
          "\\p{^ " + "a".repeat(49) + "}",
          "malformed \\P or \\p sequence",
          54,
        );
      });

      it("raises on property as range endpoint", () => {
        assertRegexParseError(
          "[a-\\p{L}]",
          "invalid range in character class",
          8,
        );
      });
    });

    describe("verbs", () => {
      it("parses (*FAIL)", () => {
        assert.deepEqual(
          RegexParser.parse("a(*FAIL)"),
          concat(lit("a"), {type: "verb", verb: "fail", name: null}),
        );
      });

      it("parses (*F) as fail", () => {
        assert.deepEqual(
          RegexParser.parse("a(*F)"),
          concat(lit("a"), {type: "verb", verb: "fail", name: null}),
        );
      });

      it("parses all simple verbs", () => {
        assert.deepEqual(
          RegexParser.parse("a(*ACCEPT)(*COMMIT)(*PRUNE)(*SKIP)(*THEN)"),
          concat(
            lit("a"),
            {type: "verb", verb: "accept", name: null},
            {type: "verb", verb: "commit", name: null},
            {type: "verb", verb: "prune", name: null},
            {type: "verb", verb: "skip", name: null},
            {type: "verb", verb: "then", name: null},
          ),
        );
      });

      it("parses (*MARK:name)", () => {
        assert.deepEqual(
          RegexParser.parse("a(*MARK:x)"),
          concat(lit("a"), {type: "verb", verb: "mark", name: "x"}),
        );
      });

      it("parses (*:name) as mark", () => {
        assert.deepEqual(
          RegexParser.parse("a(*:x)"),
          concat(lit("a"), {type: "verb", verb: "mark", name: "x"}),
        );
      });

      it("parses named (*SKIP:name)", () => {
        assert.deepEqual(
          RegexParser.parse("a(*SKIP:x)"),
          concat(lit("a"), {type: "verb", verb: "skip", name: "x"}),
        );
      });

      it("wraps quantified (*ACCEPT) in a non-capturing group", () => {
        assert.deepEqual(
          RegexParser.parse("(*ACCEPT)?"),
          quant(0, 1, "greedy", {
            type: "nonCapturingGroup",
            content: {type: "verb", verb: "accept", name: null},
          }),
        );
      });

      it("raises on unrecognized verb", () => {
        assertRegexParseError(
          "a(*XYZ)",
          "(*VERB) not recognized or malformed",
          6,
        );
      });

      it("raises on unrecognized verb with lowercase letters", () => {
        assertRegexParseError(
          "a(*Fail)",
          "(*VERB) not recognized or malformed",
          7,
        );
      });

      it("raises on verb named like a built-in object property", () => {
        assertRegexParseError(
          "(*__proto__)",
          "(*VERB) not recognized or malformed",
          11,
        );
      });

      it("raises on verb name longer than 128 chars", () => {
        assertRegexParseError(
          `(*${"A".repeat(129)})`,
          "subpattern name is too long (maximum 128 code units)",
          131,
        );
      });

      it("raises on unrecognized lowercase verb", () => {
        assertRegexParseError(
          "a(*fail)",
          "(*alpha_assertion) not recognized",
          8,
        );
      });

      it("raises on empty (*)", () => {
        assertRegexParseError(
          "a(*)",
          "quantifier does not follow a repeatable item",
          3,
        );
      });

      it("raises on (*MARK) without argument", () => {
        assertRegexParseError("a(*MARK)", "(*MARK) must have an argument", 7);
      });

      it("raises on (*MARK:) with empty argument", () => {
        assertRegexParseError("a(*MARK:)", "(*MARK) must have an argument", 8);
      });

      it("parses a verb with a name of 255 code units", () => {
        const name = "a".repeat(255);

        assert.deepEqual(RegexParser.parse(`(*MARK:${name})`), {
          type: "verb",
          verb: "mark",
          name: name,
        });
      });

      it("raises on a verb with a name longer than 255 code units", () => {
        const name = "a".repeat(256);

        for (const verb of [
          "",
          "MARK",
          "ACCEPT",
          "COMMIT",
          "F",
          "FAIL",
          "PRUNE",
          "SKIP",
          "THEN",
        ]) {
          assertRegexParseError(
            `(*${verb}:${name})`,
            "name is too long in (*MARK), (*PRUNE), (*SKIP), or (*THEN)",
            verb.length + 259,
          );
        }
      });

      it("counts the name of a verb in UTF-8 bytes only in unicode mode", () => {
        const source = `(*MARK:${"é".repeat(128)})`;

        assert.equal(RegexParser.parse(source).name.length, 128);

        assertRegexParseError(
          source,
          "name is too long in (*MARK), (*PRUNE), (*SKIP), or (*THEN)",
          135,
          {unicode: true},
        );
      });

      it("raises on a too long verb name without the closing parenthesis", () => {
        assertRegexParseError(
          `(*MARK:${"a".repeat(256)}`,
          "(*VERB) not recognized or malformed",
          263,
        );
      });

      it("raises when quantifier follows verb", () => {
        assertRegexParseError(
          "a(*FAIL)*",
          "quantifier does not follow a repeatable item",
          9,
        );
      });
    });
  });
});
