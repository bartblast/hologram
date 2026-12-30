"use strict";

import {assert, defineRuntimeGlobals} from "../../support/helpers.mjs";

import {putCrlfStarts} from "../../../../assets/js/erts/regex/regex_crlf_starts.mjs";
import RegexParser from "../../../../assets/js/erts/regex/regex_parser.mjs";

defineRuntimeGlobals();

// The parser calls putCrlfStarts(), which puts the start option in front.
const hasOption = (option, source, opts) => {
  const {items = []} = RegexParser.parse(source, {newline: "crlf", ...opts});

  return items.some(({name}) => name === option);
};

const skips = (source, opts = {}) =>
  hasOption("skipsStartInsideCrlf", source, opts);

const skipsAfterSkip = (source, opts = {}) =>
  hasOption("skipsLfAfterSkip", source, opts);

// The trees are built by hand from the ones of the classes in them
const operation = (operator, ...operands) => ({
  type: "classOperation",
  operator,
  operands: operands.map((operand) =>
    typeof operand === "string"
      ? RegexParser.parse(operand, {unicode: true})
      : operand,
  ),
});

describe("RegexCrlfStarts", () => {
  describe("putCrlfStarts()", () => {
    it("is true for a pattern without an explicit newline when the newline can be CR LF", () => {
      assert.isTrue(skips("[^a]b", {newline: "any"}));
      assert.isTrue(skips("[^a]b", {newline: "anycrlf"}));
      assert.isTrue(skips("[^a]b", {newline: "crlf"}));
    });

    it("is false when the newline can't be CR LF", () => {
      assert.isFalse(skips("[^a]b", {newline: "cr"}));
      assert.isFalse(skips("^a", {newline: "cr"}));
      assert.isFalse(skips("[^a]b", {newline: "lf"}));
      assert.isFalse(skips("^a", {newline: "lf"}));
      assert.isFalse(skips("[^a]b", {newline: "nul"}));
      assert.isFalse(skips("^a", {newline: "nul"}));
    });

    it("is false for an explicit CR or LF anywhere in the pattern", () => {
      assert.isFalse(skips("\\nb"));
      assert.isFalse(skips("\\x0ab"));
      assert.isFalse(skips("\\rb"));
      assert.isFalse(skips("[^a]b|\\n"));
      assert.isFalse(skips("[^a]b\\n{0}"));
      assert.isFalse(skips("[^a](?!\\r)"));
      assert.isFalse(skips("[^a\\n]b"));
      assert.isFalse(skips("[\\nb]|[^a]"));
      assert.isFalse(skips("[\\n-a]b|[^a]"));
      assert.isFalse(skips("[^\\n\\n]b"));
    });

    it("doesn't take a negated class of one character for an explicit newline", () => {
      assert.isTrue(skips("[^\\n]b"));
      assert.isTrue(skips("[^\\r]b"));
      assert.isTrue(skips("[^\\n-\\n]b"));
    });

    it("takes it for one in an extended class", () => {
      const typeWith = (leaf) => {
        const operands = [RegexParser.parse(leaf, {})];
        const inner = {type: "classOperation", operator: "not", operands};
        const ast = {type: "classOperation", operator: "or", operands: [inner]};

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        return putCrlfStarts(ast, {}, {newlineType: "crlf"}).type;
      };

      assert.equal(typeWith("[^\\n]"), "classOperation");
      assert.equal(typeWith("[^a]"), "concatenation");
    });

    it("doesn't know the first character of an extended class with only a newline", () => {
      const nameWith = (item) => {
        const lineStart = RegexParser.parse("(?=^)", {multiline: true});

        return putCrlfStarts(
          {type: "concatenation", items: [lineStart, item]},
          {multiline: true},
          {newlineType: "crlf"},
        ).items[0].name;
      };

      assert.isUndefined(nameWith({type: "literal", codePoint: 0x0a}));
      assert.equal(nameWith(operation("or", "[\\n]")), "skipsStartInsideCrlf");
    });

    it("knows the characters of a folded extended class", () => {
      const all = "[\\x{0}-\\x{10ffff}]";
      const lf = "[\\t-\\f]";

      const cases = [
        [operation("or", lf), false],
        [operation("not", operation("not", lf)), false],
        [operation("or", lf, "[\\x{100}]"), false],
        [operation("xor", "[^\\t-\\f]", all), false],
        [operation("subtract", "[\\s]", "[\\x{d}]"), false],
        [operation("or", lf, "[\\x{b}-\\x{e}]"), true],
        [operation("subtract", lf, "[\\t-\\x{b}]"), true],
        // PCRE2 gives up at these
        [operation("or", lf, "[\\p{L}]"), true],
        [operation("or", "[\\t-\\f\\x{100}]", "[\\x{200}]"), true],
        [operation("or", "[^a]", "[a]"), true],
      ];

      for (const [item, expected] of cases) {
        const items = [item, {type: "literal", codePoint: 0x62}];

        const {items: newItems} = putCrlfStarts(
          {type: "concatenation", items},
          {},
          {newlineType: "crlf", ucp: false, unicode: true},
        );

        assert.equal(
          newItems[0].name === "skipsStartInsideCrlf",
          expected,
          JSON.stringify(item),
        );
      }
    });

    it("doesn't take an escape or a range over a newline for an explicit one", () => {
      assert.isTrue(skips("\\sb"));
      assert.isTrue(skips("\\Rb"));
      assert.isTrue(skips("\\vb"));
      assert.isTrue(skips("[\\s]b"));
      assert.isTrue(skips("[[:space:]]b"));
      assert.isTrue(skips("[\\x05-\\x20]b"));
    });

    it("is true for an explicit newline when every branch starts with ^", () => {
      assert.isTrue(skips("^\\n", {multiline: true}));
      assert.isTrue(skips("^\\n|^a", {multiline: true}));
      assert.isTrue(skips("(^\\n)", {multiline: true}));
      assert.isTrue(skips("(?>^)\\n", {multiline: true}));
      assert.isTrue(skips("(?i:^)\\n", {multiline: true}));
      assert.isTrue(skips("(?|^)\\n", {multiline: true}));
      assert.isTrue(skips("(?:^)+\\n", {multiline: true}));
      assert.isTrue(skips("(?i)^\\n", {multiline: true}));
      assert.isTrue(skips("a{0}^\\n", {multiline: true}));
      assert.isTrue(skips("(*MARK:a)^\\n", {multiline: true}));
      assert.isTrue(skips("(?(DEFINE)a)^\\n", {multiline: true}));
      assert.isTrue(skips("(?=^)\\s\\n{0}", {multiline: true}));
      assert.isTrue(skips("(?(?=^)^\\n|a)", {multiline: true}));
      assert.isFalse(skips("^\\n|a", {multiline: true}));
      assert.isFalse(skips("(?:^)?\\n", {multiline: true}));
      assert.isFalse(skips("(?!^)\\n", {multiline: true}));
      assert.isFalse(skips("(?<=^)\\n", {multiline: true}));
      assert.isFalse(skips("(?:)^\\n", {multiline: true}));
      assert.isFalse(skips("()\\n"));
      assert.isFalse(skips("(?(?=a)^\\n|^)", {multiline: true}));
      assert.isFalse(skips("(a)?(?(1)^\\n|^)", {multiline: true}));
      assert.isFalse(skips("(*F:x)^\\n|^\\n", {multiline: true}));
      assert.isFalse(skips("(*ACCEPT:x)^\\n|^\\n", {multiline: true}));
      assert.isTrue(skips("(*COMMIT:x)^\\n", {multiline: true}));
    });

    it("is true for an explicit newline when every branch starts with .* that can stop at a newline", () => {
      assert.isTrue(skips(".*\\n"));
      assert.isTrue(skips(".*?\\n"));
      assert.isTrue(skips(".*+\\n"));
      assert.isTrue(skips("\\N*\\n"));
      assert.isTrue(skips("(.*)\\n"));
      assert.isTrue(skips(".{0,}\\n"));
      assert.isTrue(skips("(?-s).*\\n"));
      assert.isTrue(skips("\\N*\\n", {dotall: true}));
      assert.isTrue(skips("(?-s:.*)\\n", {dotall: true}));
      assert.isFalse(skips(".+\\n"));
      assert.isFalse(skips(".?\\n"));
      assert.isFalse(skips("(?>.*)\\n"));
      assert.isFalse(skips("(?=.*)[\\n]"));
      assert.isFalse(skips("(.*)\\n\\1"));
      assert.isFalse(skips("(?<x>.*)\\n\\k<x>"));
      assert.isFalse(skips(".*\\n(*PRUNE)"));
      assert.isFalse(skips(".*\\n(*SKIP)"));
      assert.isFalse(skips("(*NO_DOTSTAR_ANCHOR).*\\n"));
      assert.isFalse(skips("(?s).*\\n"));
      assert.isFalse(skips("(?s:.*)\\n"));
      assert.isFalse(skips(".*\\n", {dotall: true}));
    });

    it("judges an alternation repeated 0 times at the start by its second branch", () => {
      assert.isFalse(skips("(?:a|b){0}^\\n"));
      assert.isFalse(skips("(a|b|^c){0}^\\n"));
      assert.isTrue(skips("(?:a|^b){0}\\n"));
      assert.isTrue(skips("(?:a){0}^\\n"));
      assert.isTrue(skips("(?>a|.*){0}\\n"));
      assert.isTrue(skips("(?(?=a)a|^b){0}\\n"));
      assert.isFalse(skips("(?(?=a)a|b){0}^\\n"));
      assert.isTrue(skips("(?s:(?-s)a|.*){0}\\n", {dotall: true}));
      assert.isFalse(skips("(?s:a|.*){0}\\n"));
    });

    it("is false for a branch of only an item repeated 0 times", () => {
      assert.isFalse(skips("\\n{0}"));
      assert.isFalse(skips("(\\n{0})"));
      assert.isFalse(skips("^a|\\n{0}"));
      assert.isFalse(skips("(?:a{0}|b)\\n"));
    });

    it("applies an option setting to the branches after it", () => {
      assert.isTrue(skips("(?-s)^a|.*\\n", {dotall: true}));
      assert.isTrue(skips("^a(?-s)|.*\\n", {dotall: true}));
      assert.isTrue(skips("(?^m)^a|.*\\n", {dotall: true}));
      assert.isTrue(skips("(?:(?-s)a|.*){0}\\n", {dotall: true}));
      assert.isFalse(skips("(?s)^a|.*\\n"));
      assert.isFalse(skips("(?-s:^a)|.*\\n", {dotall: true}));
    });

    it("takes a backreference to a group above 31 for one to each of them", () => {
      const groups = (count) => "()".repeat(count);

      assert.isFalse(skips(`^${groups(39)}|(.*)\\n\\32`));
      assert.isFalse(skips(`^${groups(31)}|(.*)\\n\\32`));
      assert.isTrue(skips(`^${groups(31)}|(.*)\\n\\31`));
      assert.isFalse(skips(`^${groups(30)}|(.*)\\n\\31`));
      assert.isTrue(skips(`^${groups(30)}|(.*)\\n\\30`));
    });

    it("is false when every match starts with LF", () => {
      assert.isFalse(skips("(?=^)\\n", {multiline: true}));
      assert.isFalse(skips("(?=^)\\n|(?=^)(\\n)", {multiline: true}));
      assert.isFalse(skips("(?=^)(?!a)[\\n]", {multiline: true}));
      assert.isFalse(skips("(?=^)$\\K(?i)(?:)\\n+", {multiline: true}));
      assert.isFalse(skips("(?=^)(?(DEFINE)a)\\n", {multiline: true}));
      assert.isFalse(skips("(?=^)(?(?=a)\\n|\\n)", {multiline: true}));
      assert.isFalse(skips("(?=a|^b){0}\\n", {multiline: true}));
      assert.isTrue(skips("(?=^)(?:\\n|a)", {multiline: true}));
      assert.isTrue(skips("(?=^)\\n|^a", {multiline: true}));
      assert.isTrue(skips("(?=^)\\n?\\n", {multiline: true}));
      assert.isTrue(skips("(?=^)a{0}\\n", {multiline: true}));
      assert.isTrue(skips("(?=^)[\\n\\n]", {multiline: true}));
      assert.isTrue(skips("(?=^)^\\n", {multiline: true}));
      assert.isTrue(skips("(?=^)(?(?=a)\\n)", {multiline: true}));
      assert.isTrue(skips("(?=a|^b){0}(?:\\n|a)", {multiline: true}));
      assert.isFalse(skips("(?:^|\\K)\\n"));
    });

    it("looks into the lookahead of a condition, and not into a condition right inside another one", () => {
      assert.isTrue(skips("(?(?!^a)^\\n|a)"));
      assert.isFalse(skips("(?(?<!^a)^\\n|a)"));
      assert.isFalse(skips("(?(?!a)^\\n|a)"));
      assert.isFalse(skips("(?(?=^)(?(?=^)^\\n))"));
      assert.isFalse(skips("(?(?=^)(?i)(?(?=^)^\\n){2})"));
      assert.isTrue(skips("(?(?=^)(?:(?(?=^)^\\n)))"));
      assert.isTrue(skips("(?(?=^)(?(?=^)^\\n){1}+)"));
      assert.isFalse(skips("(?(?=^)^\\n)+"));
      assert.isTrue(skips("(?(?=^)^\\n|a)+"));
      assert.isTrue(skips("(?(?=^)^\\n){2}"));
      assert.isTrue(skips("(?(?<=^)^\\n|x)"));
      assert.isFalse(skips("(?(?<=^|a)^\\n|x)"));
    });

    it("passes over a condition that is always false", () => {
      assert.isTrue(skips("(?(DEFINE)a)+^\\n", {multiline: true}));
      assert.isTrue(skips("(?(VERSION>=99)a)^\\n", {multiline: true}));
      assert.isFalse(skips("(?(VERSION>=99)a|^)\\n", {multiline: true}));
      assert.isFalse(skips("(?(VERSION>=10)^)\\n", {multiline: true}));
    });

    it("doesn't count .* in a possessive repeat with a counted number of times", () => {
      assert.isTrue(skips("(?:.*)++\\n"));
      assert.isTrue(skips("(?:.*){1,2}\\n"));
      assert.isFalse(skips("(?:.*){1}+\\n"));
      assert.isFalse(skips("(?:.*){2,}+\\n"));
      assert.isTrue(skips("(?:^){2}+\\n", {multiline: true}));
      assert.isTrue(skips("(?>.*)++\\n"));
      assert.isFalse(skips("(?>.*)+\\n"));
      assert.isFalse(skips("(?>.*){2,}+\\n"));
    });

    it("takes an atomic script run repeated 0 times for one branch", () => {
      assert.isTrue(skips("(*asr:a|b){0}^\\n"));
      assert.isFalse(skips("(*asr:a|^b){0}\\n"));
      assert.isFalse(skips("(*sr:a|b){0}^\\n"));
      assert.isTrue(skips("(*sr:a|^b){0}\\n"));
    });

    it("doesn't look at how the branches start without start optimizations", () => {
      assert.isFalse(skips("(*NO_START_OPT)^\\n"));
      assert.isFalse(skips("(*NO_START_OPT).*\\n"));
      assert.isFalse(skips("^\\n", {no_start_optimize: true}));
      assert.isTrue(skips("^a", {no_start_optimize: true}));
    });

    it("is false when a match can start with LF but not with CR", () => {
      assert.isFalse(skips("[\\t-\\f]b"));
      assert.isFalse(skips("[^\\x0b-\\x20]b"));
      assert.isFalse(skips("[a\\t-\\x0b]b"));
      assert.isFalse(skips("[\\t-\\f]b|\\d"));
      assert.isFalse(skips("[\\t-\\f]b|\\h"));
      assert.isFalse(skips("[\\t-\\f]b|^x"));
      assert.isFalse(skips("[\\t-\\f]b|\\bx"));
      assert.isFalse(skips("[\\t-\\f]b|(x)\\1"));
      assert.isFalse(skips("x?[\\t-\\f]b"));
      assert.isFalse(skips("(?:x|[\\t-\\f])b"));
      assert.isFalse(skips("(*UTF)a|[\\t-\\f]b"));
      assert.isFalse(skips("[\\t-\\f\\x{100}]b", {unicode: true}));
    });

    it("is true when a match can start with CR too, or can be empty", () => {
      assert.isTrue(skips("[\\x05-\\x20]b"));
      assert.isTrue(skips("[\\t-\\f]b|\\s"));
      assert.isTrue(skips("[\\t-\\f]b|\\W"));
      assert.isTrue(skips("[\\t-\\f]b|\\R"));
      assert.isTrue(skips("[\\t-\\f]b|\\v"));
      assert.isTrue(skips("(?:\\s)?[\\t-\\f]b"));
      assert.isTrue(skips("[\\t-\\f]b|x?"));
      assert.isTrue(skips("[^\\x{100}]a|[\\t-\\f]b", {unicode: true}));
      assert.isTrue(skips("[^[:cntrl:]]|[\\t-\\f]b", {ucp: true}));
    });

    it("is true for an item where PCRE2 gives up on what a match can start with", () => {
      assert.isTrue(skips("[\\t-\\f]b|\\p{L}"));
      assert.isTrue(skips("[\\t-\\f]b|[\\p{L}]"));
      assert.isTrue(skips("[\\t-\\f]b|\\N"));
      assert.isTrue(skips("[\\t-\\f]b|\\X"));
      assert.isTrue(skips("[\\t-\\f]b|$x"));
      assert.isTrue(skips("[\\t-\\f]b|\\Ax"));
      assert.isTrue(skips("[\\t-\\f]b|\\Kx"));
      assert.isTrue(skips("[\\t-\\f]b|[^x]"));
      assert.isTrue(skips("[\\t-\\f]b|(*FAIL)"));
      assert.isTrue(skips("[\\t-\\f]b|(?!)"));
      assert.isFalse(skips("[\\t-\\f]b|(?!){1}x"));
      assert.isTrue(skips("(x)?\\1[\\t-\\f]b"));
      assert.isTrue(skips("([\\t-\\f])b|(?1)x"));
      assert.isTrue(skips("(?(?=a)b|[\\t-\\f])"));
      assert.isTrue(skips("^x|[\\t-\\f]b", {multiline: true}));
      assert.isTrue(skips("\\d|[\\t-\\f]b", {ucp: true}));
      assert.isTrue(skips("k?[\\t-\\f]b", {caseless: true, unicode: true}));
      assert.isFalse(skips("k?[\\t-\\f]b", {caseless: true}));
      assert.isFalse(
        skips("k[\\t-\\f]b|[\\t-\\f]b", {caseless: true, unicode: true}),
      );
    });

    it("looks into a lookahead unless it's before an item that takes a character", () => {
      assert.isFalse(skips("(?=\\s)a|[\\t-\\f]b"));
      assert.isFalse(skips("(?=\\s)a{2}|[\\t-\\f]b"));
      assert.isFalse(skips("(?=\\s)\\d|[\\t-\\f]b"));
      assert.isFalse(skips("(?=\\s)\\b(?!x)a|[\\t-\\f]b"));
      assert.isFalse(skips("(?=\\s)[xX]|[\\t-\\f]b"));
      assert.isTrue(skips("(?=\\s)[kK]|[\\t-\\f]b"));
      assert.isTrue(skips("(?=\\s)[ab]|[\\t-\\f]b"));
      assert.isTrue(skips("(?=\\s)a?|[\\t-\\f]b"));
      assert.isTrue(skips("(?=\\s)\\d+|[\\t-\\f]b"));
      assert.isTrue(skips("(?=\\s)(a)|[\\t-\\f]b"));
      assert.isTrue(skips("(?=\\s)[^a]|[\\t-\\f]b"));
      assert.isFalse(skips("(?=[\\t-\\f])[\\s\\S]"));
    });

    it("looks into a lookahead before a possessive repeat that's an atomic group", () => {
      assert.isTrue(skips("(?=\\s)\\d{1,3}+|[\\t-\\f]b"));
      assert.isTrue(skips("(?=\\s)\\h{1,2}+|[\\t-\\f]b"));
      assert.isTrue(
        skips("(?=\\s)k{1,2}+|[\\t-\\f]b", {caseless: true, unicode: true}),
      );
      assert.isFalse(skips("(?=\\s)k{1,2}+|[\\t-\\f]b", {caseless: true}));
      assert.isFalse(skips("(?=\\s)\\d{1}+|[\\t-\\f]b"));
      assert.isFalse(skips("(?=\\s)a{1,3}+|[\\t-\\f]b"));
      assert.isFalse(skips("(?=\\s)\\d{1,3}|[\\t-\\f]b"));
      assert.isFalse(skips("(?=\\s)\\d{1,3}x|[\\t-\\f]b"));
    });

    it("takes a repeated (?!) for an ordinary lookahead", () => {
      assert.isFalse(skips("(?!){0,2}[\\t-\\f]b"));
      assert.isFalse(skips("(?!){0,3}[\\t-\\f]b"));
      assert.isFalse(skips("(?!){1,3}x|[\\t-\\f]b"));
      assert.isFalse(skips("(?!){1}+x|[\\t-\\f]b"));
      assert.isFalse(skips("(?!){2}+x|[\\t-\\f]b"));
    });

    it("gives up after 1000 groups, counting each copy of a repeated one", () => {
      assert.isFalse(skips("(?:x?){999}[\\t-\\f]b"));
      assert.isTrue(skips("(?:x?){1000}[\\t-\\f]b"));
      assert.isFalse(skips("(?:x?){0,500}[\\t-\\f]b"));
      assert.isTrue(skips("(?:x?){0,501}[\\t-\\f]b"));
      assert.isFalse(skips("(?:(?:x?){1,3}){199}[\\t-\\f]b"));
      assert.isTrue(skips("(?:(?:x?){1,3}){200}[\\t-\\f]b"));
      assert.isFalse(skips("(?:\\d{1,3}+|){499}[\\t-\\f]b"));
      assert.isTrue(skips("(?:\\d{1,3}+|){500}[\\t-\\f]b"));
      assert.isTrue(
        skips("(?:".repeat(30) + "x?" + "){1,3}".repeat(30) + "[\\t-\\f]b"),
      );
    });

    // Writing the copies out took seconds, longer than the test runner allows
    it("looks at many big repeats without writing them out", () => {
      const repeats = "(?:b){65535}".repeat(300);

      assert.isTrue(skips(`(?:(?:a${repeats})?){500}[\\t-\\f]b`));
      assert.isFalse(skips(`(?:(?:a${repeats})?){499}[\\t-\\f]b`));
    });

    // Going some calls deeper for each copy overflowed the stack, so most of the stack is
    // used up first
    it("looks at a long optional repeat with little stack left", () => {
      const callDeeper = (count, fun) =>
        count === 0 ? fun() : [callDeeper(count - 1, fun)].flat()[0];

      let depth = 1000;

      try {
        while (true) {
          callDeeper(depth, () => null);
          depth += 100;
        }
      } catch {
        depth = Math.floor(depth * 0.75);
      }

      callDeeper(depth, () => {
        assert.isTrue(skips("(?<!\\b){0,1000}[\\t-\\f]b"));
        assert.isFalse(skips("(?<!\\b){0,999}[\\t-\\f]b"));
      });
    });

    it("takes a negative lookahead with only settings that change nothing for an empty one", () => {
      assert.isTrue(skips("(?!(?-i))x|[\\t-\\f]b"));
      assert.isTrue(skips("(?!(?^)(?-xJUna))x|[\\t-\\f]b"));
      assert.isTrue(skips("(?i)(?!(?i))x|[\\t-\\f]b"));
      assert.isTrue(skips("(?aP)(?!(?aT))x|[\\t-\\f]b"));
      assert.isTrue(skips("(?xx)(?!(?xx))x|[\\t-\\f]b"));

      const options = {
        caseless: "i",
        dotall: "s",
        dupnames: "J",
        extended: "x",
        multiline: "m",
        no_auto_capture: "n",
        ungreedy: "U",
      };

      for (const [name, letter] of Object.entries(options)) {
        const source = `(?!(?${letter}))z|[\\t-\\f]b`;

        assert.isFalse(skips(source));
        assert.isTrue(skips(source, {[name]: true}));
      }
    });

    it("looks past a negative lookahead with a setting that changes an option", () => {
      assert.isFalse(skips("(?i)(?!(?^))x|[\\t-\\f]b"));
      assert.isFalse(skips("(?!(?i)(?-i))x|[\\t-\\f]b"));
      assert.isFalse(skips("(?xx)(?!(?x))x|[\\t-\\f]b"));
      assert.isFalse(skips("(?aT)(?!(?aP))x|[\\t-\\f]b"));
      assert.isFalse(skips("(?!(?-i)){2}x|[\\t-\\f]b"));
    });

    it("looks into an optional lookaround and an optional condition", () => {
      assert.isFalse(skips("(?!\\s)a|[\\t-\\f]b"));
      assert.isTrue(skips("(?!\\s)?[\\t-\\f]b"));
      assert.isTrue(skips("(?!\\s)+a|[\\t-\\f]b"));
      assert.isFalse(skips("(?!\\s){2}a|[\\t-\\f]b"));
      assert.isFalse(skips("(?<!a)a|[\\t-\\f]b"));
      assert.isTrue(skips("(?<!a)?[\\t-\\f]b"));
      assert.isFalse(skips("(?<!\\b)?[\\t-\\f]b"));
      assert.isFalse(skips("(?(?=a)b|[\\t-\\f])?[\\t-\\f]b"));
      assert.isTrue(skips("(?(?=a)b|[\\t-\\f])*+[\\t-\\f]b"));
    });

    it("leaves out an item repeated 0 times when it looks at what a match can start with", () => {
      assert.isFalse(skips("\\s{0}[\\t-\\f]b"));
      assert.isFalse(skips("(?:\\s){0}[\\t-\\f]b"));
      assert.isTrue(skips("(?:x|^y){0}[\\t-\\f]b", {multiline: true}));
    });

    it("applies an option setting when it looks at what a match can start with", () => {
      assert.isTrue(skips("(?m)^x|[\\t-\\f]b"));
      assert.isTrue(skips("(?m:^x)|[\\t-\\f]b"));
      assert.isFalse(skips("(?-m)^x|[\\t-\\f]b", {multiline: true}));
      assert.isTrue(skips("(?i)a|k?[\\t-\\f]b", {unicode: true}));
    });

    it("doesn't look at what a match can start with without start optimizations", () => {
      assert.isTrue(skips("(*NO_START_OPT)[\\t-\\f]b"));
      assert.isTrue(skips("[\\t-\\f]b", {no_start_optimize: true}));
    });

    it("puts another option for a (*SKIP) when a match can start with LF but not with CR", () => {
      for (const newline of ["any", "anycrlf", "crlf"]) {
        assert.isTrue(skipsAfterSkip("[\\t-\\f](*SKIP)b", {newline}));
      }

      assert.isTrue(skipsAfterSkip("[\\t-\\f](*SKIP:x)b"));
      assert.isTrue(skipsAfterSkip("[\\t-\\f](?:a|(*SKIP)b)"));
      assert.isFalse(skips("[\\t-\\f](*SKIP)b"));
    });

    it("puts no other option without a (*SKIP), with an explicit newline or without a CR LF newline", () => {
      assert.isFalse(skipsAfterSkip("[\\t-\\f]b"));
      assert.isFalse(skipsAfterSkip("[\\t-\\f](*PRUNE)b"));
      assert.isFalse(skipsAfterSkip("[\\t-\\f](*SKIP)\\n"));
      assert.isFalse(skipsAfterSkip("\\n(*SKIP)b"));

      for (const newline of ["cr", "lf", "nul"]) {
        assert.isFalse(skipsAfterSkip("[\\t-\\f](*SKIP)b", {newline}));
      }
    });

    it("puts only the first option when a match can't start inside a CRLF pair at all", () => {
      const cases = [
        ["[^a](*SKIP)b", {}],
        ["[\\t-\\f](*SKIP)b", {no_start_optimize: true}],
        ["^[\\t-\\f](*SKIP)b", {}],
      ];

      for (const [source, opts] of cases) {
        assert.isTrue(skips(source, opts), source);
        assert.isFalse(skipsAfterSkip(source, opts), source);
      }
    });
  });
});
