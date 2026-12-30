/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import {assert, defineRuntimeGlobals} from "../../support/helpers.mjs";

import RegexParser from "../../../../assets/js/erts/regex/regex_parser.mjs";
import {putRiskyLength} from "../../../../assets/js/erts/regex/regex_risky_length.mjs";

defineRuntimeGlobals();

const DEFAULT_SETTINGS = {newlineType: "lf", ucp: false, unicode: false};

// Returns null when the function leaves the tree alone.
const riskyLength = (source, opts = {}) => {
  const ast = RegexParser.parse(source, opts);

  const result = putRiskyLength(ast, opts, {
    newlineType: opts.newline ?? "lf",
    ucp: opts.ucp ?? false,
    unicode: opts.unicode ?? false,
  });

  if (result === ast) return null;

  const [option] = result.items;
  assert.equal(option.name, "riskyLength");

  return option.value;
};

describe("RegexRiskyLength", () => {
  describe("putRiskyLength()", () => {
    it("puts the length in front of the tree", () => {
      const ast = RegexParser.parse("(a+)+b");

      assert.deepEqual(putRiskyLength(ast, {}, DEFAULT_SETTINGS), {
        type: "concatenation",
        items: [
          {type: "startOption", name: "riskyLength", value: 16},
          ...ast.items,
        ],
      });
    });

    it("leaves the tree alone when the next character always settles what to do", () => {
      assert.isNull(riskyLength("(a|b)*c"));
      assert.isNull(riskyLength("(foo|bar|baz)+x"));
      assert.isNull(riskyLength("^\\d+(,\\d+)*$"));
      assert.isNull(riskyLength("^[a-z0-9]+(-[a-z0-9]+)*$"));
      assert.isNull(riskyLength('"(?:[^"\\\\]|\\\\.)*"'));
      assert.isNull(riskyLength("^(?:.*\\n)*x"));
    });

    it("gives a short length when the number of ways grows exponentially", () => {
      assert.equal(riskyLength("(a+)+b"), 16);
      assert.equal(riskyLength("(a+)+$"), 16);
      assert.equal(riskyLength("(a|a)*$"), 20);
      assert.equal(riskyLength("(a|aa)+$"), 20);
      assert.equal(riskyLength("(.*)*x$"), 9);
      assert.equal(riskyLength("(?:\\w+\\s?)+$"), 11);
    });

    it("gives a longer length when the number of ways grows with a power of the length", () => {
      assert.equal(riskyLength("a*a*a*c$"), 1_413);
      assert.equal(riskyLength("<(\\w+)[^>]*>.*?</\\1>"), 1_413);
      assert.equal(riskyLength(".*a.*b.*c"), 180);
    });

    it("gives 0 when even an empty text is risky", () => {
      assert.isNull(riskyLength("(?:a?|b?){9}(?!)"));
      assert.equal(riskyLength("(?:a?|b?){10}(?!)"), 3);
      assert.equal(riskyLength("(?:a?|b?){20}(?!)"), 0);
    });

    it("multiplies the ways on an empty text across a sequence", () => {
      const row = (count) => "(?:a?|b?)".repeat(count);

      assert.equal(
        riskyLength("(?:a?|b?){6}(?:c?|d?){6}(?:e?|f?){6}(?:g?|h?){6}(?!)"),
        0,
      );
      assert.equal(riskyLength(`${row(20)}(?!)`), 0);
      assert.equal(riskyLength(`${row(19)}(?!)`), 1);
      assert.equal(riskyLength(`${"(?:a?)?".repeat(20)}(?!)`), 0);
      assert.equal(riskyLength(`x${row(20)}(?!)`), 0);
    });

    it("leaves out the ways on an empty text that an atomic group drops", () => {
      const row = "(?:a?|b?)".repeat(12);

      assert.notEqual(riskyLength(`(?>${row}(?!))(?>${row}(?!))`), 0);
      assert.equal(riskyLength(`(?>${row}${row}(?!))c`), 0);
    });

    it("counts the ways on an empty text again in each round that takes characters", () => {
      const row = "(?:a?|b?)".repeat(12);

      assert.equal(riskyLength(`(?:${row}c)*(?!)`), 1);
      assert.equal(riskyLength(`(?:${row}c){0,2}(?!)`), 1);
    });

    it("counts the ways on an empty text again in each call", () => {
      assert.equal(riskyLength("((?:a?|b?){6})(?1)(?1)(?1)(?!)"), 0);
      assert.equal(riskyLength(`(a?+|b?+)${"(?1)".repeat(24)}(?!)`), 0);
    });

    it("counts all the choices again in each call", () => {
      assert.equal(riskyLength("((?:a?){10})(?1){10}(?!)"), 3);
      assert.equal(riskyLength("((?:a?){40})(?1){40}(?!)"), 2);
    });

    it("takes branches that can match nothing for ones that start alike whatever comes next", () => {
      assert.equal(riskyLength("(?:(?:a?|b?)$){24}(?!)"), 0);
      assert.equal(riskyLength("(?:(?:a?|b?)\\z){24}(?!)"), 0);
      assert.equal(riskyLength(`${"(?:|)$".repeat(24)}(?!)`), 0);
    });

    it("takes a repeat that can match nothing for a choice whatever comes next", () => {
      const row = [..."abcdefghijklmnopqrstuvwx"]
        .map((letter) => `(?:${letter}?)?`)
        .join("");

      assert.equal(riskyLength(`${row}[YZ]`), 0);
      assert.equal(riskyLength(`${"(?:a?+)*".repeat(24)}(?!)`), 0);
    });

    it("leaves out the ways that need a character on an empty text", () => {
      assert.equal(riskyLength("^(?:a?){10}(?:b?){10}$"), 5);
      assert.equal(riskyLength("^(?:\\d?[.,]?){1,5}(?:\\d?[.,]?){1,5}$"), 4);
    });

    it("leaves out a length above 500,000", () => {
      assert.isNull(riskyLength("a*b"));
      assert.isNull(riskyLength("a*ac"));
    });

    it("counts repeats with a limit", () => {
      assert.equal(riskyLength("([ab]{1,9}){1,9}\\x{e9}"), 7);
      assert.isNull(riskyLength("(a|a){19}b"));
      assert.equal(riskyLength("(a|a){20}b"), 20);
      assert.equal(riskyLength("^(.{2,9}a{2,9}){1,3}aa*?[xy]"), 5);
    });

    it("gives a short length when many rounds of a repeat can match nothing", () => {
      assert.equal(riskyLength("(?:a?){100}b"), 3);
      assert.equal(riskyLength("(?:a{0,3}){40}b"), 3);
      assert.equal(riskyLength("(?:(?:a?){10}){3}b"), 5);
      assert.equal(riskyLength("(?:a?){25,}b"), 4);
      assert.equal(riskyLength("(?:a?|c?){25}b"), 0);
      assert.equal(riskyLength("(?:a*){25}b"), 7);
      assert.equal(riskyLength("(?:a*)*b"), 9);
    });

    it("takes a round that has only an end for one that can match nothing", () => {
      assert.equal(riskyLength("(?m)(?:\\n?$){30}b"), 5);
      assert.equal(riskyLength("(?m)(?:$|\\n){30}b"), 5);
    });

    it("counts a repeat before a check that takes no character", () => {
      assert.isNull(riskyLength("a+a+b"));
      assert.equal(riskyLength("a+a+\\b"), 1_413);
      assert.equal(riskyLength("a+a+(?=b)"), 1_413);
      assert.equal(riskyLength("a+a+(?<!a)"), 1_413);
      assert.isNull(riskyLength("a+a+c\\b"));
      assert.equal(riskyLength("a+a+ad?\\b"), 999);
      assert.equal(riskyLength("a+a+\\Kb"), 1_413);
      assert.equal(riskyLength("(x)?a+a+(?(1)c|d)"), 1_413);
    });

    it("leaves out what is repeated zero times", () => {
      assert.isNull(riskyLength("(?:(?:a+)+b){0}c"));
      assert.isNull(riskyLength("a*(?:a{0}|b)c"));
    });

    it("leaves out a choice that nothing after it can fail", () => {
      assert.isNull(riskyLength("(a+)+"));
      assert.isNull(riskyLength("(a|a)*"));
      assert.isNull(riskyLength("(a+)+b?"));
      assert.equal(riskyLength("(a+)+(?=)"), 9);
      assert.equal(riskyLength("(a+)+\\b"), 9);
      assert.equal(riskyLength("(a+)+(*FAIL)"), 9);
      assert.equal(riskyLength("(a|a){2,}"), 20);
    });

    it("counts the choices of an atomic part only inside it", () => {
      assert.isNull(riskyLength("(a++)+b"));
      assert.isNull(riskyLength("(a+)++b"));
      assert.isNull(riskyLength("(?>(a+)+)b"));
      assert.isNull(riskyLength("(?>(?:a|a)*)$"));
      assert.equal(riskyLength("(?>(a+)+b)"), 16);
      assert.equal(riskyLength("(?:(a+)+b)++"), 16);
    });

    it("counts the choices of a lookaround only inside it", () => {
      assert.isNull(riskyLength("(?=(a+)+)b"));
      assert.equal(riskyLength("(?=(a+)+b)a"), 16);
      assert.equal(riskyLength("(?!(a+)+b)a"), 16);
    });

    it("counts the choices of a lookaround that isn't atomic also after it", () => {
      assert.equal(riskyLength("(?*(a+)+)b"), 9);
    });

    it("counts the choices of a script run, which can fail at its end", () => {
      assert.equal(riskyLength("(*sr:(a+)+)"), 9);
      assert.isNull(riskyLength("(*asr:(a+)+)"));
    });

    it("leaves out a repeat that has one place to stop", () => {
      assert.isNull(riskyLength("\\w+@\\w+"));
      assert.isNull(riskyLength("(?:[a-z.]+;,)+x"));

      // The regex of HTML5 for an email address
      assert.isNull(
        riskyLength(
          "^[a-zA-Z0-9.!#$%&'*+/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(?:\\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$",
        ),
      );
    });

    it("compares the branches by the characters they start with", () => {
      assert.isNull(riskyLength("(?:ab|ac)*x"));
      assert.equal(riskyLength("(?:ab|a[bc])*x"), 20);
      assert.equal(riskyLength("(?:ab|a)*x"), 20);
      assert.isNull(riskyLength("(?:a(?:b)|ac)*x"));
    });

    it("leaves out ends and lookarounds when it compares branches", () => {
      assert.equal(riskyLength("(?m)^(?:a$\\nb|a\\nb)*c"), 20);
      assert.isNull(riskyLength("(?:(?=a)a|(?=b)b)*c"));
      assert.isNull(riskyLength("(?:(?!x)a|(?!y)b)*c"));
      assert.equal(riskyLength("(?:(?*a)ab|ab)*c"), 11);
    });

    it("stops comparing branches after an item that can take more than one character", () => {
      assert.equal(riskyLength("(?:\\Ra|\\r\\na)*x"), 20);
      assert.equal(riskyLength("(?:\\Xa|bc)*x"), 11);
    });

    it("takes an empty branch for one that starts like what follows", () => {
      assert.equal(riskyLength("(?:(?:a|)a)*x"), 20);
      assert.isNull(riskyLength("(?:(?:a|)b)*x"));
    });

    it("takes the branches for ones that start alike when there are too many to compare", () => {
      const opts = {unicode: true};

      const branches = (count) =>
        Array.from({length: count}, (_item, index) =>
          String.fromCodePoint(0x4000 + index),
        ).join("|");

      assert.isNull(riskyLength(`(?:${branches(2_000)})*x`, opts));
      assert.equal(riskyLength(`(?:${branches(2_001)})*x`, opts), 2);

      // An empty branch counts too
      assert.isNull(riskyLength(`(?:(?:${branches(1_999)}|)a)*x`, opts));
      assert.equal(riskyLength(`(?:(?:${branches(2_000)}|)a)*x`, opts), 2);

      // The branches of a group count too
      assert.equal(riskyLength(`(?:(?:${branches(2_000)})|x)*y`, opts), 20);
    });

    it("finds the characters that newlines and spaces share with other items", () => {
      const cases = [
        [".", "\\R", 11],
        [".", "\\h", 11],
        [".", "\\v", 11],
        ["\\s", "\\R", 20],
        ["\\s", "\\h", 20],
        ["\\s", "\\v", 20],
        ["\\S", "\\R", 11],
        ["\\S", "\\h", 11],
        ["\\S", "\\v", 11],
      ];

      for (const opts of [{}, {unicode: true}]) {
        for (const [item1, item2, length] of cases) {
          for (const source of [
            `(?:${item1}|${item2})*x`,
            `(?:${item2}|${item1})*x`,
          ]) {
            assert.equal(riskyLength(source, opts), length, source);
          }
        }
      }

      assert.equal(riskyLength("/\\*(?:.|\\R)*?\\*/"), 11);
    });

    it("finds that items share no character", () => {
      assert.isNull(riskyLength("(?:\\d|\\D)*x"));
      assert.isNull(riskyLength("(?:\\h|\\v)*,"));
      assert.isNull(riskyLength("(?:\\h|\\v)*,", {unicode: true}));
      assert.isNull(riskyLength("(?:\\w|\\s)*,"));
    });

    it("takes two items that match many characters above U+00FF for ones that share some", () => {
      assert.isNull(riskyLength("(?:[^\\x00-\\x7f]|[^\\x80-\\xff])*,"));
      assert.equal(
        riskyLength("(?:[^\\x00-\\x7f]|[^\\x80-\\xff])*,", {unicode: true}),
        11,
      );
      assert.equal(
        riskyLength("(?:\\p{Greek}|\\p{Devanagari})*,", {unicode: true}),
        20,
      );
      assert.isNull(riskyLength("(?:\\x{3b1}|\\x{3b2})*,", {unicode: true}));
      assert.equal(
        riskyLength("(?:\\x{3b1}|\\p{Greek})*,", {unicode: true}),
        20,
      );
    });

    it("uses the characters of the newline option for the dot", () => {
      assert.isNull(riskyLength("(?:.|\\n)*,"));
      assert.equal(riskyLength("(?:.|\\r)*,"), 11);
      assert.equal(riskyLength("(?:.|\\n)*,", {newline: "cr"}), 11);
      assert.isNull(riskyLength("(?:.|\\r)*,", {newline: "cr"}));
      assert.equal(riskyLength("(?:.|\\n)*,", {newline: "crlf"}), 11);
      assert.isNull(riskyLength("(?:.|\\r)*,", {newline: "anycrlf"}));
      assert.isNull(riskyLength("(?:.|\\v)*,", {newline: "any"}));
      assert.isNull(riskyLength("(?:.|\\x00)*,", {newline: "nul"}));
      assert.equal(riskyLength("(?m)(?:\\x00+$)*,", {newline: "nul"}), 16);
    });

    it("takes a call for any number of ways", () => {
      assert.equal(riskyLength("(a)(?1)b"), 20);
      assert.equal(riskyLength("a(?R)?b"), 9);
    });

    it("takes a backreference for an item that can match anything", () => {
      assert.equal(riskyLength("(a)(?:b|\\1)*c"), 10);
      assert.equal(riskyLength("(a)b*\\1b*\\1b*c"), 1_413);
    });

    it("counts a repeat that walks over the text again after a choice", () => {
      assert.isNull(riskyLength("a*a(?:bc)*d"));
      assert.equal(riskyLength("a*a*(?:bc)*d"), 1_413);
      assert.isNull(riskyLength("a*ab*?d"));
      assert.equal(riskyLength("a*a*b*?d"), 1_413);
      assert.equal(riskyLength("a*a*(?:b)*+d"), 1_413);
      assert.isNull(riskyLength("a*a*b*+d"));
    });

    it("takes a conditional for one that can fail when one of its branches can", () => {
      assert.equal(riskyLength("(a+)+(?(1)b)"), 9);
      assert.isNull(riskyLength("(a+)+(?(1)b?)"));
    });

    it("counts both branches of a conditional and its assertion", () => {
      assert.equal(riskyLength("(d)?(?(1)(a+)+b|c)"), 9);
      assert.equal(riskyLength("(d)?(?(1)c|(a+)+b)"), 9);
      assert.equal(riskyLength("(?(?=(a+)+b)a|c)"), 16);
    });

    it("reads the options", () => {
      assert.isNull(riskyLength("(?:a|A)*x"));
      assert.equal(riskyLength("(?:a|A)*x", {caseless: true}), 20);
      assert.isNull(riskyLength("(?:.|\\n)*,"));
      assert.equal(riskyLength("(?:.|\\n)*,", {dotall: true}), 11);
      assert.isNull(riskyLength("a*a*b*d"));
      assert.equal(riskyLength("a*a*b*d", {ungreedy: true}), 1_413);
    });

    it("applies the option settings in the pattern", () => {
      assert.equal(riskyLength("(?i)(?:a|A)*x"), 20);
      assert.equal(riskyLength("(?:(?i:a)|A)*x"), 20);
      assert.equal(riskyLength("(?:(?i)a|A)*x"), 20);
      assert.isNull(riskyLength("(?i:b)(?:a|A)*x"));
      assert.isNull(riskyLength("(?:(?i)b)(?:a|A)*x"));
      assert.equal(riskyLength("(?s)(?:.|\\n)*,"), 11);
      assert.equal(riskyLength("(?U)a*a*b*d"), 1_413);
    });
  });
});
