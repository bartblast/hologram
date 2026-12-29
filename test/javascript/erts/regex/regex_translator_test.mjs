"use strict";

import {assert, defineRuntimeGlobals} from "../../support/helpers.mjs";

import {buildRegexUnicode} from "../../support/regex_unicode.mjs";

import ERTS from "../../../../assets/js/erts.mjs";
import RegexParser from "../../../../assets/js/erts/regex/regex_parser.mjs";
import RegexTranslator from "../../../../assets/js/erts/regex/regex_translator.mjs";

defineRuntimeGlobals();

const translate = (source, opts = {}) => {
  const {source: jsSource, flags} = translateFull(source, opts);

  return {source: jsSource, flags: flags};
};

const translateForSafari = (source, opts = {}) =>
  RegexTranslator.translate(RegexParser.parse(source, opts), opts, true);

const translateFull = (source, opts = {}) =>
  RegexTranslator.translate(RegexParser.parse(source, opts), opts);

describe("RegexTranslator", () => {
  describe("translate()", () => {
    describe("anchors", () => {
      it("translates subject anchors", () => {
        assert.deepEqual(translate("\\Aa\\z"), {source: "^a$", flags: ""});
      });

      it("translates \\Z to end-before-final-newline lookahead", () => {
        assert.deepEqual(translate("a\\Z"), {
          source: "a(?=\\n?$)",
          flags: "",
        });
      });

      it("translates default ^ and $", () => {
        assert.deepEqual(translate("^a$"), {
          source: "^a(?=\\n?$)",
          flags: "",
        });
      });

      it("translates $ with dollar_endonly", () => {
        assert.deepEqual(translate("a$", {dollar_endonly: true}), {
          source: "a$",
          flags: "",
        });
      });

      it("translates multiline ^ and $ via rewrites", () => {
        assert.deepEqual(translate("^a$", {multiline: true}), {
          source: "(?:^|(?<=\\n)(?!$))a(?=\\n|$)",
          flags: "",
        });
      });

      it("translates word boundaries", () => {
        assert.deepEqual(translate("\\ba\\B"), {
          source: "\\ba\\B",
          flags: "",
        });
      });
    });

    describe("atomic groups and possessive quantifiers", () => {
      it("emulates atomic group with capturing lookahead", () => {
        assert.deepEqual(translate("(?>a+)b"), {
          source: "(?=(a+))(?:\\1)b",
          flags: "",
        });
      });

      it("emulates possessive star", () => {
        assert.deepEqual(translate("a*+b"), {
          source: "(?=(a*))(?:\\1)b",
          flags: "",
        });
      });

      it("emulates possessive bounded quantifier", () => {
        assert.deepEqual(translate("a{2,5}+"), {
          source: "(?=(a{2,5}))(?:\\1)",
          flags: "",
        });
      });

      it("wraps a repeated atomic group, so that the quantifier covers all of it", () => {
        for (const [quantifier, jsQuantifier] of [
          ["*", "*"],
          ["+", "+"],
          ["?", "?"],
          ["*?", "*?"],
          ["{2}", "{2}"],
          ["{0,3}", "{0,3}"],
        ]) {
          assert.deepEqual(translate(`(?>a|b)${quantifier}c`), {
            source: `(?:(?=(a|b))(?:\\1))${jsQuantifier}c`,
            flags: "",
          });
        }
      });

      it("wraps an atomic group in a possessive repeat", () => {
        assert.deepEqual(translate("(?>a|b)*+c"), {
          source: "(?=((?:(?=(a|b))(?:\\2))*))(?:\\1)c",
          flags: "",
        });
      });

      it("produces a RegExp that repeats an atomic group", () => {
        const {source, flags} = translate("(?>a|b)*");
        const regex = new RegExp(source, flags);

        assert.equal(regex.exec("abc")[0], "ab");
        assert.equal(regex.exec("c")[0], "");
      });

      it("renumbers groups after synthetic group", () => {
        assert.deepEqual(translateFull("(a)(?>b)(c)\\2"), {
          source: "(a)(?=(b))(?:\\2)(c)(?:\\3)",
          flags: "",
          groupMapping: new Map([
            [1, 1],
            [2, 3],
          ]),
          earlierCopies: new Map(),
        });
      });

      it("numbers groups nested inside atomic group after the synthetic one", () => {
        assert.deepEqual(translateFull("(?>(a))"), {
          source: "(?=((a)))(?:\\1)",
          flags: "",
          groupMapping: new Map([[1, 2]]),
          earlierCopies: new Map(),
        });
      });

      it("keeps named groups and references intact", () => {
        assert.deepEqual(translate("(?<x>a)(?>b)\\k<x>"), {
          source: "(?<x>a)(?=(b))(?:\\2)(?:\\k<x>)",
          flags: "",
        });
      });

      it("returns identity mapping without synthetic groups", () => {
        assert.deepEqual(
          translateFull("(a)(b)").groupMapping,
          new Map([
            [1, 1],
            [2, 2],
          ]),
        );
      });

      it("produces a RegExp with atomic semantics", () => {
        const {source, flags} = translate("(?>a+)a");
        const regex = new RegExp(source, flags);

        assert.isFalse(regex.test("aaa"));
      });
    });

    describe("classes", () => {
      it("translates class with range and single chars", () => {
        assert.deepEqual(translate("[a-z0]"), {
          source: "[a-z0]",
          flags: "",
        });
      });

      it("translates negated class", () => {
        assert.deepEqual(translate("[^ab]"), {source: "[^ab]", flags: ""});
      });

      it("escapes ] class member", () => {
        assert.deepEqual(translate("[]a]"), {source: "[\\]a]", flags: ""});
      });

      it("escapes - class member", () => {
        assert.deepEqual(translate("[a-]"), {source: "[a\\-]", flags: ""});
      });

      it("expands shorthand members", () => {
        assert.deepEqual(translate("[\\d\\s]"), {
          source: "[0-9\\x09-\\x0d ]",
          flags: "",
        });
      });

      it("expands negated shorthand member to its complement", () => {
        assert.deepEqual(translate("[\\D]"), {
          source: "[\\x00-/:-ÿ]",
          flags: "",
        });
      });

      it("expands negated shorthand member up to the unicode maximum", () => {
        assert.deepEqual(translate("[\\D]", {unicode: true}), {
          source: "[\\x00-/:-\\u{10ffff}]",
          flags: "u",
        });
      });

      it("expands POSIX class member", () => {
        assert.deepEqual(translate("[[:digit:]]"), {
          source: "[0-9]",
          flags: "",
        });
      });

      it("expands negated POSIX class member to its complement", () => {
        assert.deepEqual(translate("[[:^alpha:]]"), {
          source: "[\\x00-@[-`{-ÿ]",
          flags: "",
        });
      });

      it("expands POSIX class member next to plain members", () => {
        assert.deepEqual(translate("[[:upper:]x]"), {
          source: "[A-Zx]",
          flags: "",
        });
      });

      it("expands caseless upper and lower POSIX class members to all letters", () => {
        for (const name of ["lower", "upper"]) {
          assert.deepEqual(translate(`[[:${name}:]]`, {caseless: true}), {
            source: "[A-Za-z]",
            flags: "i",
          });

          assert.deepEqual(translate(`[[:^${name}:]]`, {caseless: true}), {
            source: "[\\x00-@[-`{-ÿ]",
            flags: "i",
          });

          assert.deepEqual(translate(`[^[:${name}:]]`, {caseless: true}), {
            source: "[^A-Za-z]",
            flags: "i",
          });
        }
      });
    });

    describe("dot", () => {
      it("translates dot to explicit non-newline class", () => {
        assert.deepEqual(translate("."), {source: "[^\\n]", flags: ""});
      });

      it("translates dot to any-char class in dotall mode", () => {
        assert.deepEqual(translate(".", {dotall: true}), {
          source: "[\\s\\S]",
          flags: "",
        });
      });
    });

    describe("flags", () => {
      it("maps caseless to i", () => {
        assert.deepEqual(translate("a", {caseless: true}), {
          source: "a",
          flags: "i",
        });
      });

      it("maps unicode to u", () => {
        assert.deepEqual(translate("a", {unicode: true}), {
          source: "a",
          flags: "u",
        });
      });

      it("combines flags", () => {
        assert.deepEqual(translate("a", {caseless: true, unicode: true}), {
          source: "a",
          flags: "iu",
        });
      });
    });

    describe("groups and alternation", () => {
      it("translates alternation", () => {
        assert.deepEqual(translate("a|b"), {source: "a|b", flags: ""});
      });

      it("wraps alternation after start options in non-capturing group", () => {
        assert.deepEqual(translate("(*NO_JIT)a|b"), {
          source: "(?:a|b)",
          flags: "",
        });
      });

      it("translates capturing group", () => {
        assert.deepEqual(translate("(a|b)c"), {source: "(a|b)c", flags: ""});
      });

      it("translates named group", () => {
        assert.deepEqual(translate("(?<x>a)"), {
          source: "(?<x>a)",
          flags: "",
        });
      });

      it("translates non-capturing group", () => {
        assert.deepEqual(translate("(?:ab)"), {source: "(?:ab)", flags: ""});
      });

      it("translates numeric backreference", () => {
        assert.deepEqual(translate("(a)\\1"), {
          source: "(a)(?:\\1)",
          flags: "",
        });
      });

      it("isolates a numeric backreference from a following digit", () => {
        assert.deepEqual(translate("(a)\\g{1}1"), {
          source: "(a)(?:\\1)1",
          flags: "",
        });
      });

      it("translates named backreference", () => {
        assert.deepEqual(translate("(?<x>a)\\k<x>"), {
          source: "(?<x>a)(?:\\k<x>)",
          flags: "",
        });
      });

      it("wraps a repeated named backreference in a group", () => {
        assert.deepEqual(translate("(?<x>a)\\k<x>+?b"), {
          source: "(?<x>a)(?:\\k<x>)+?b",
          flags: "",
        });
      });

      it("translates a group with a name past ASCII to an unnamed one", () => {
        const source = "(?>a)(?<é>b)(?<x>c)\\k<é>1\\k<x>";

        assert.deepEqual(translate(source, {unicode: true}), {
          source: "(?=(a))(?:\\1)(b)(?<x>c)(?:\\2)1(?:\\k<x>)",
          flags: "u",
        });
      });

      it("translates lookarounds", () => {
        assert.deepEqual(translate("(?=a)(?!b)(?<=c)(?<!d)"), {
          source: "(?=a)(?!b)(?<=c)(?<!d)",
          flags: "",
        });
      });
    });

    describe("literals", () => {
      it("translates plain chars as-is", () => {
        assert.deepEqual(translate("abc"), {source: "abc", flags: ""});
      });

      it("escapes metacharacter literals", () => {
        assert.deepEqual(translate("a\\.b\\*"), {
          source: "a\\.b\\*",
          flags: "",
        });
      });

      it("translates control char to hex escape", () => {
        assert.deepEqual(translate("\\x01"), {source: "\\x01", flags: ""});
      });

      it("translates non-ASCII BMP char as-is", () => {
        assert.deepEqual(translate("é"), {source: "é", flags: ""});
      });

      it("translates astral char to braced escape in unicode mode", () => {
        assert.deepEqual(translate("😀", {unicode: true}), {
          source: "\\u{1f600}",
          flags: "u",
        });
      });
    });

    describe("escape rewrites", () => {
      it("translates \\d and \\w directly", () => {
        assert.deepEqual(translate("\\d\\D\\w\\W"), {
          source: "\\d\\D\\w\\W",
          flags: "",
        });
      });

      it("rewrites \\s to the PCRE2 whitespace set", () => {
        assert.deepEqual(translate("\\s\\S"), {
          source: "[\\x09-\\x0d ][^\\x09-\\x0d ]",
          flags: "",
        });
      });

      it("rewrites \\h to the horizontal whitespace set", () => {
        assert.deepEqual(translate("\\h"), {
          source: "[\\x09 \u00a0\u1680\u180e\u2000-\u200a\u202f\u205f\u3000]",
          flags: "",
        });
      });

      it("rewrites \\v to the vertical whitespace set", () => {
        assert.deepEqual(translate("\\v"), {
          source: "[\\x0a-\\x0d\u0085\u2028-\u2029]",
          flags: "",
        });
      });

      it("rewrites \\R to the newline sequence alternation", () => {
        assert.deepEqual(translate("\\R"), {
          source: "(?:\\r\\n|(?!\\r\\n)[\\x0a-\\x0d\u0085\u2028-\u2029])",
          flags: "",
        });
      });

      it("rewrites \\N to the non-newline class", () => {
        assert.deepEqual(translate("\\N", {dotall: true}), {
          source: "[^\\n]",
          flags: "",
        });
      });
    });

    describe("inline options", () => {
      it("translates an opening caseless setting to the i flag", () => {
        assert.deepEqual(translate("(?i)a[b-d]"), {
          source: "a[b-d]",
          flags: "i",
        });
      });

      it("translates an opening caseless-unsetting setting to no flag", () => {
        assert.deepEqual(translate("(?-i)a[b-d]", {caseless: true}), {
          source: "a[b-d]",
          flags: "",
        });
      });

      it("writes out the case variants in a caseless option group", () => {
        assert.deepEqual(translate("(?i:a)b"), {
          source: "(?:[aA])b",
          flags: "",
        });
      });

      it("writes out the case variants outside a caseless-unsetting option group", () => {
        assert.deepEqual(translate("(?-i:a)b", {caseless: true}), {
          source: "(?:a)[bB]",
          flags: "",
        });
      });

      it("writes out no variants for a char without them", () => {
        assert.deepEqual(translate("(?i:1\\.[2\\]])b"), {
          source: "(?:1\\.[2\\]])b",
          flags: "",
        });
      });

      it("writes out the case variants of class literals and ranges", () => {
        assert.deepEqual(translate("x(?i)[ab-d_]"), {
          source: "x[aAb-dB-D_]",
          flags: "",
        });
      });

      it("writes out only the case variants outside the range", () => {
        assert.deepEqual(translate("x(?i)[M-z]"), {
          source: "x[M-zA-L]",
          flags: "",
        });
      });

      it("writes out the case variants in a negated class", () => {
        assert.deepEqual(translate("x(?i)[^ab-d]"), {
          source: "x[^aAb-dB-D]",
          flags: "",
        });
      });

      it("keeps shorthands as they are in a caseless scope", () => {
        assert.deepEqual(translate("x(?i)\\d[\\da]"), {
          source: "x\\d[0-9aA]",
          flags: "",
        });
      });

      it("expands upper and lower POSIX class members only in a caseless scope", () => {
        assert.deepEqual(translate("[[:upper:]](?i)[[:upper:]]"), {
          source: "[A-Z][A-Za-z]",
          flags: "",
        });
      });

      it("writes out the case variants above Latin-1 only in unicode mode", () => {
        assert.deepEqual(translate("x(?i)ks"), {
          source: "x[kK][sS]",
          flags: "",
        });

        assert.deepEqual(translate("x(?i)ks", {unicode: true}), {
          source: "x[kK\u212a][sS\u017f]",
          flags: "u",
        });
      });

      it("writes out the case variants of a range up to the last code point", () => {
        assert.deepEqual(
          translate("x(?i)[\\x{1e922}-\\x{10ffff}]", {unicode: true}),
          {
            source: "x[\\u{1e922}-\\u{10ffff}\\u{1e900}-\\u{1e921}]",
            flags: "u",
          },
        );
      });

      it("translates multiline option group via anchor rewrites", () => {
        assert.deepEqual(translate("(?m:^a)$"), {
          source: "(?:(?:^|(?<=\\n)(?!$))a)(?=\\n?$)",
          flags: "",
        });
      });

      it("translates dotall option group via dot rewrites", () => {
        assert.deepEqual(translate("(?s:.)."), {
          source: "(?:[\\s\\S])[^\\n]",
          flags: "",
        });
      });

      it("translates ungreedy option group via quantifier flips", () => {
        assert.deepEqual(translate("(?U:a*)a*"), {
          source: "(?:a*?)a*",
          flags: "",
        });
      });

      it("scopes inline setting to the rest of the pattern", () => {
        assert.deepEqual(translate("a(?i)bc"), {
          source: "a[bB][cC]",
          flags: "",
        });
      });

      it("scopes non-caseless inline setting to the rest of the pattern", () => {
        assert.deepEqual(translate("a(?s).b."), {
          source: "a[\\s\\S]b[\\s\\S]",
          flags: "",
        });
      });

      it("resets options with inline reset setting", () => {
        assert.deepEqual(translate("(?i)a(?^)b"), {
          source: "[aA]b",
          flags: "",
        });
      });

      it("scopes inline setting to its enclosing group", () => {
        assert.deepEqual(translate("(?:(?i)a)b"), {
          source: "(?:[aA])b",
          flags: "",
        });
      });
    });

    describe("newline conventions", () => {
      it("excludes the convention newline from dot", () => {
        assert.deepEqual(translate(".", {newline: "cr"}), {
          source: "[^\\r]",
          flags: "",
        });
      });

      it("excludes only a CR before an LF from dot under crlf", () => {
        assert.deepEqual(translate(".", {newline: "crlf"}), {
          source: "(?:(?!\\r\\n)[\\s\\S])",
          flags: "",
        });
      });

      it("excludes both chars from dot under anycrlf", () => {
        assert.deepEqual(translate(".", {newline: "anycrlf"}), {
          source: "[^\\r\\n]",
          flags: "",
        });
      });

      it("excludes all newline chars from dot under any", () => {
        assert.deepEqual(translate(".", {newline: "any"}), {
          source: "[^\\x0a-\\x0d\\u0085\\u2028-\\u2029]",
          flags: "",
        });
      });

      it("applies the convention to \\N regardless of dotall", () => {
        assert.deepEqual(translate("\\N", {dotall: true, newline: "crlf"}), {
          source: "(?:(?!\\r\\n)[\\s\\S])",
          flags: "",
        });
      });

      it("applies the convention to multiline anchors", () => {
        assert.deepEqual(
          translate("^a$", {multiline: true, newline: "anycrlf"}),
          {
            source: "(?:^|(?<=[\\r\\n])(?!$))a(?=\\r|\\n|$)",
            flags: "",
          },
        );
      });

      it("applies the convention to default $", () => {
        assert.deepEqual(translate("a$", {newline: "crlf"}), {
          source: "a(?=(?:\\r\\n)?$)",
          flags: "",
        });
      });

      it("applies the convention to \\Z", () => {
        assert.deepEqual(translate("a\\Z", {newline: "cr"}), {
          source: "a(?=\\r?$)",
          flags: "",
        });
      });

      it("restricts \\R with bsr_anycrlf", () => {
        assert.deepEqual(translate("\\R", {bsr_anycrlf: true}), {
          source: "(?:\\r\\n|(?!\\r\\n)[\\r\\n])",
          flags: "",
        });
      });

      it("applies newline convention start verb", () => {
        assert.deepEqual(translate("(*CR)."), {
          source: "[^\\r]",
          flags: "",
        });
      });

      it("applies bsr start verb", () => {
        assert.deepEqual(translate("(*BSR_ANYCRLF)\\R"), {
          source: "(?:\\r\\n|(?!\\r\\n)[\\r\\n])",
          flags: "",
        });
      });

      it("applies UTF start verb to flags", () => {
        assert.deepEqual(translate("(*UTF)a"), {source: "a", flags: "u"});
      });
    });

    describe("quantifiers", () => {
      it("translates simple quantifiers", () => {
        assert.deepEqual(translate("a*b+c?"), {source: "a*b+c?", flags: ""});
      });

      it("translates bounded quantifiers", () => {
        assert.deepEqual(translate("a{2}b{2,}c{2,5}"), {
          source: "a{2}b{2,}c{2,5}",
          flags: "",
        });
      });

      it("translates lazy quantifier", () => {
        assert.deepEqual(translate("a*?"), {source: "a*?", flags: ""});
      });

      it("swaps greediness with ungreedy option", () => {
        assert.deepEqual(translate("a*b*?", {ungreedy: true}), {
          source: "a*?b*",
          flags: "",
        });
      });
    });

    describe("Safari", () => {
      const assertPlain = (source, opts = {}) =>
        assert.deepEqual(
          translateForSafari(source, opts),
          translateFull(source, opts),
        );

      // The safe source has to find the same match as the plain one. Captures can
      // differ, see earlierCopies
      const assertSafe = (source, expected, subjects, opts = {}) => {
        const safe = translateForSafari(source, opts);
        const plain = translateFull(source, opts);

        assert.equal(safe.source, `(?<=)${expected}`);
        assert.equal(safe.flags, plain.flags);

        for (const subject of subjects) {
          const safeMatch = new RegExp(safe.source, safe.flags).exec(subject);

          const plainMatch = new RegExp(plain.source, plain.flags).exec(
            subject,
          );

          assert.equal(safeMatch?.index, plainMatch?.index);
          assert.equal(safeMatch?.[0], plainMatch?.[0]);
        }
      };

      it("splits nested repeats", () => {
        assertSafe("(?:(?:ab)+c)+d", "(?:(?:ab)(?:ab)*c)(?:(?:ab)(?:ab)*c)*d", [
          "xababcabcd",
          "ababab",
        ]);
      });

      it("splits repeats side by side", () => {
        assertSafe("(?:ab)+(?:cd)+", "(?:ab)(?:ab)*(?:cd)(?:cd)*", [
          "xababcdcd",
          "abab",
        ]);
      });

      it("splits repeats with bounds", () => {
        assertSafe(
          "(?:ab){2,}(?:cd){2,4}(?:ef){1,2}",
          "(?:ab){2}(?:ab)*(?:cd){2}(?:cd){0,2}(?:ef)(?:ef)?",
          ["abababcdcdcdef", "abcdcdef"],
        );
      });

      it("splits lazy repeats", () => {
        assertSafe(
          "(?:ab)+?(?:cd){1,3}?(?:ab|cd)",
          "(?:ab)(?:ab)*?(?:cd)(?:cd){0,2}?(?:ab|cd)",
          ["ababcdcdcdab", "abab"],
        );
      });

      it("splits repeats with the ungreedy option", () => {
        assertSafe(
          "(?:ab)+(?:cd)+?",
          "(?:ab)(?:ab)*?(?:cd)(?:cd)*",
          ["ababcdcd"],
          {ungreedy: true},
        );
      });

      it("keeps repeats that can take no round or take a fixed number of them", () => {
        assertSafe(
          "(?:ab)+(?:cd)+(?:e)*(?:f)?(?:g){2}h+",
          "(?:ab)(?:ab)*(?:cd)(?:cd)*(?:e)*(?:f)?(?:g){2}h+",
          ["ababcdefgghh"],
        );
      });

      it("keeps a pattern with one varying repeat of a group", () => {
        assertPlain("^(?<x>a)+b*[cd]+(?:e)*(?:f)?(?:g){2}");
      });

      it("keeps a pattern with one varying repeat of a group and a named backreference", () => {
        assertPlain("(?<x>a)+\\k<x>");
      });

      it("splits repeats in a lookbehind in the reversed order", () => {
        assertSafe(
          "(?<!(?:ab){1,2}(?:cd){2,3})e",
          "(?<!(?:ab)?(?:ab)(?:cd)?(?:cd){2})e",
          ["ababcdcde", "abcde", "cdcde"],
        );
      });

      it("splits repeats in a lookahead in a lookbehind in the normal order", () => {
        assertSafe(
          "(?<=(?=(?:ab){2,3}(?:cd)+)a)b",
          "(?<=(?=(?:ab){2}(?:ab)?(?:cd)(?:cd)*)a)b",
          ["abababcd", "abcd"],
        );
      });

      it("splits possessive repeats", () => {
        assertSafe(
          "(?:ab)++(?:cd){2,3}+e",
          "(?=((?:ab)(?:ab)*))(?:\\1)(?=((?:cd){2}(?:cd)?))(?:\\2)e",
          ["xababcdcde", "abcde"],
        );
      });

      it("splits repeats of atomic groups", () => {
        const {source, flags} = translateForSafari("(?>ab|a)+(?>c){2,}d");

        assert.equal(
          source,
          "(?<=)(?:(?=(ab|a))(?:\\1))(?:(?=(ab|a))(?:\\2))*(?:(?=(c))(?:\\3)){2}(?:(?=(c))(?:\\4))*d",
        );

        assert.equal(
          new RegExp(source, flags).exec("xaababcccd")[0],
          "aababcccd",
        );
      });

      it("splits repeats of the dot under the crlf newline", () => {
        const dot = "(?:(?!\\r\\n)[\\s\\S])";

        assertSafe(
          ".+a.+",
          `${dot}${dot}*a${dot}${dot}*`,
          ["\r\nxayb\r\n", "a\r\n"],
          {newline: "crlf"},
        );
      });

      it("splits repeats of \\R", () => {
        const newline = "(?:\\r\\n|(?!\\r\\n)[\\r\\n])";

        assertSafe(
          "\\R+a\\R{1,2}",
          `${newline}${newline}*a${newline}${newline}?`,
          ["\r\n\na\r\n\r\n", "a\n"],
          {bsr_anycrlf: true},
        );
      });

      it("rewrites ^ and \\A", () => {
        assertSafe(
          "^(?:ab)+(?:cd)+|x^|\\Ay",
          "(?<![^])(?:ab)(?:ab)*(?:cd)(?:cd)*|x(?<![^])|(?<![^])y",
          ["ababcd", "xabcd", "y", "zy"],
        );
      });

      it("rewrites multiline ^", () => {
        assertSafe(
          "^(?:ab)+(?:cd)+",
          "(?:(?<![^])|(?<=\\n)(?!$))(?:ab)(?:ab)*(?:cd)(?:cd)*",
          ["abcd", "x\nababcd", "xabcd"],
          {multiline: true},
        );
      });

      it("drops group names", () => {
        assertSafe("(?<x>ab)+(?<y>cd)+", "(ab)(ab)*(cd)(cd)*", ["ababcd"]);
      });

      it("points a backreference in a copy to the group in the same copy", () => {
        assertSafe(
          "(?:(a|b)\\1)+(?:(?<x>c|d)\\k<x>)+",
          "(?:(a|b)(?:\\1))(?:(a|b)(?:\\2))*(?:(c|d)(?:\\3))(?:(c|d)(?:\\4))*",
          ["aabbccdd", "abcc"],
        );
      });

      it("keeps backreferences to a group outside the split repeats", () => {
        assertSafe(
          "(?<x>a|b)(?:c\\1)+(?:d\\k<x>)+\\k<x>",
          "(a|b)(?:c(?:\\1))(?:c(?:\\1))*(?:d(?:\\1))(?:d(?:\\1))*(?:\\1)",
          ["acacadaa", "acbda"],
        );
      });

      it("splits a repeated backreference", () => {
        assertSafe("(ab)\\1+(?:cd)+", "(ab)(?:\\1)(?:\\1)*(?:cd)(?:cd)*", [
          "abababcd",
          "abcd",
        ]);
      });

      it("counts a repeated named backreference as a varying repeat", () => {
        assertSafe(
          "(?<x>ab)\\k<x>+(?:cd)+",
          "(ab)(?:\\1)(?:\\1)*(?:cd)(?:cd)*",
          ["abababcd", "abcd"],
        );

        assertPlain("(?<x>ab)\\k<x>+");
      });

      it("counts a repeated named backreference as a level of nesting", () => {
        const nest = (depth) =>
          `(?<x>a)${"(?:".repeat(depth)}\\k<x>+${"b)+".repeat(depth)}`;

        assert.isNotNull(translateForSafari(nest(3)));
        assert.isNull(translateForSafari(nest(4)));
      });

      it("returns null for a backreference into a split repeat from outside", () => {
        assert.isNull(translateForSafari("(a|b)+(?:cd)+\\1"));
        assert.isNull(translateForSafari("(?<x>a|b)+(?:cd)+\\k<x>"));
        assert.isNull(translateForSafari("(?:(a|b)+\\1)+"));
      });

      it("splits repeats nested up to 4 deep", () => {
        const nest = (depth) =>
          "(?:".repeat(depth) + "a" + "b)+".repeat(depth) + "c";

        const {source, flags} = translateForSafari(nest(4));

        assert.equal(source.split("a").length - 1, 16);
        assert.equal(new RegExp(source, flags).exec("xabbbbabbbbc").index, 1);

        assert.isNull(translateForSafari(nest(5)));
      });

      it("counts the deepest nesting, not all repeats", () => {
        const {source} = translateForSafari(
          "(?:(?:(?:a)+)+)+(?:b)+(?:c)+(?:d)+",
        );

        assert.equal(source.split("a").length - 1, 8);
      });

      it("returns the JS numbers of all copies of a group", () => {
        const {earlierCopies, groupMapping, source} =
          translateForSafari("(x)((a)+b)+(y)");

        assert.equal(source, "(?<=)(x)((a)(a)*b)((a)(a)*b)*(y)");

        assert.deepEqual(
          groupMapping,
          new Map([
            [1, 1],
            [2, 5],
            [3, 7],
            [4, 8],
          ]),
        );

        assert.deepEqual(
          earlierCopies,
          new Map([
            [2, [2]],
            [3, [6, 4, 3]],
          ]),
        );
      });

      it("makes lazy repeats of groups safe, without splitting a single one", () => {
        assertSafe("(?:a(?:ac)?)*?c", "(?:a(?:ac)?)*?c", ["aaca", "b"]);
        assertSafe("(?:ab)+?c", "(?:ab)+?c", ["xababc", "ab"]);
        assertSafe("(?:ab){1,2}?c", "(?:ab){1,2}?c", ["abababc", "ab"]);
        assertSafe("(?:ab)*c", "(?:ab)*?c", ["xababc"], {ungreedy: true});
      });

      it("makes repeats of groups with several optional rounds safe", () => {
        assertSafe("(?:[ab]|bc){0,2}b", "(?:[ab]|bc){0,2}b", ["bcab", "c"]);
        assertSafe("(?:ab){2,4}c", "(?:ab){2,4}c", ["ababababc", "abc"]);
      });

      it("makes a lazy repeat of the dot under the crlf newline safe", () => {
        assertSafe(".*?a", "(?:(?!\\r\\n)[\\s\\S])*?a", ["\r\nxa", "b"], {
          newline: "crlf",
        });
      });

      it("keeps other repeats", () => {
        for (const source of [
          "(a)*b",
          "(a)+b",
          "(a)?",
          "(a)??b",
          "(a){2}",
          "(a){2}?b",
          "(a){0,1}b",
          "(a){1,2}b",
          "(a){2,}b",
          "a*?b{0,3}[cd]+?",
        ]) {
          assertPlain(source);
        }
      });

      it("makes captures in a lookahead safe", () => {
        assertSafe("(?=(b)*)a", "(?=(b)*)a", ["ba"]);
        assertSafe("(?!(b)c)[ab]", "(?!(b)c)[ab]", ["bca"]);
        assertSafe("(?=(?:(?<x>b)|a))a", "(?=(?:(b)|a))a", ["ba"]);
      });

      it("makes captures in atomic groups and possessive repeats safe", () => {
        assertSafe("(?>(b)*)a", "(?=((b)*))(?:\\1)a", ["bba", "b"]);
        assertSafe("(b)*+a", "(?=((b)*))(?:\\1)a", ["bba", "b"]);
      });

      it("keeps lookaheads and atomic groups without captures", () => {
        for (const source of ["(?=a)(b)", "(?!a)(b)", "(?>a+)(b)", "a++(b)"]) {
          assertPlain(source);
        }
      });

      it("keeps captures in a lookbehind", () => {
        assertPlain("(?<=(a))b");
      });

      it("rewrites ^ in a repeated item", () => {
        assertSafe("(?:^)?a", "(?:(?<![^]))?a", ["ba", "a"]);
        assertSafe("(?:\\A|x){2}a", "(?:(?<![^])|x){2}a", ["xa", "bxxa"]);
      });

      it("rewrites ^ in a lookaround or an atomic item", () => {
        assertSafe("(?=^|b)[ab]", "(?=(?<![^])|b)[ab]", ["cba", "a"]);
        assertSafe("(?<!^)a", "(?<!(?<![^]))a", ["ba", "a"]);
        assertSafe("(?>^|b)a", "(?=((?<![^])|b))(?:\\1)a", ["cba", "a"]);

        assertSafe("(?:b|^)*+a", "(?=((?:b|(?<![^]))*))(?:\\1)a", ["cba", "a"]);
      });

      it("rewrites ^ after another item", () => {
        assertSafe("b*^a", "b*(?<![^])a", ["a", "ba"]);
        assertSafe("b*(?:^|c)a", "b*(?:(?<![^])|c)a", ["a", "bca"]);
      });

      it("rewrites ^ in a group in a pattern with a top-level alternation", () => {
        assertSafe("(?:^|c)a|b", "(?:(?<![^])|c)a|b", ["a", "xca", "xb"]);
        assertSafe("(^)a|b", "((?<![^]))a|b", ["a", "xb"]);
        assertSafe("(?s:^)a|b", "(?:(?<![^]))a|b", ["a", "xb"]);
      });

      it("rewrites multiline ^ in a pattern with a top-level alternation", () => {
        assertSafe("^|b", "(?:(?<![^])|(?<=\\n)(?!$))|b", ["a\nb", "b"], {
          multiline: true,
        });
      });

      it("rewrites ^ that opens a later one of three or more top-level branches", () => {
        assertSafe("a|^b|aa", "a|(?<![^])b|aa", ["xaa", "b", "xb"]);
        assertSafe("a|aa|^b", "a|aa|(?<![^])b", ["xaa", "b", "xb"]);
        assertSafe("^a|^b|c", "(?<![^])a|(?<![^])b|c", ["b", "xbc"]);
      });

      it("rewrites \\b and \\B in unicode mode", () => {
        const subjects = ["hi😀", "😀hi", "hi yo", "é😀", "hiyo", "😀", ""];

        assertSafe(
          "(?:hi|yo){0,2}\\b.",
          "(?:hi|yo){0,2}(?:(?<=\\w)(?!\\w)|(?<!\\w)(?=\\w))[^\\n]",
          subjects,
          {unicode: true},
        );

        assertSafe(
          "(?:hi|yo){0,2}\\B.",
          "(?:hi|yo){0,2}(?:(?<=\\w)(?=\\w)|(?<!\\w)(?!\\w))[^\\n]",
          subjects,
          {unicode: true},
        );
      });

      it("keeps \\b and \\B without unicode mode", () => {
        assertSafe("(?:hi|yo){0,2}\\b.\\B", "(?:hi|yo){0,2}\\b[^\\n]\\B", [
          "hi yo",
          "hi  ",
        ]);
      });

      it("keeps \\b and \\B in a pattern that Safari gets right", () => {
        assertPlain("(hi)+\\b.\\B", {unicode: true});
      });

      it("keeps ^ that opens the pattern, the first branch or one of two branches", () => {
        for (const source of [
          "^a",
          "\\Aa",
          "(?:^|x)a",
          "(^a)",
          "^a|b",
          "a|^b",
          "^a|b|c",
          "(?:a|^b|c)d",
          "^(a)+",
          "(?i)^a",
          "(*CRLF)^a|b",
        ]) {
          assertPlain(source);
        }
      });

      it("keeps multiline ^ that opens a pattern without a top-level alternation", () => {
        assertPlain("^a+", {multiline: true});
      });

      it("changes nothing without isForSafari", () => {
        assert.deepEqual(translateFull("^(?<x>(a)+)+$"), {
          source: "^(?<x>(a)+)+(?=\\n?$)",
          flags: "",
          groupMapping: new Map([
            [1, 1],
            [2, 2],
          ]),
          earlierCopies: new Map(),
        });
      });
    });

    describe("Unicode properties", () => {
      it("translates property escape", () => {
        assert.deepEqual(translate("\\p{L}", {unicode: true}), {
          source: "[\\p{L}]",
          flags: "u",
        });
      });

      it("translates negated property escape", () => {
        assert.deepEqual(translate("\\P{L}", {unicode: true}), {
          source: "[^\\p{L}]",
          flags: "u",
        });
      });

      it("translates script property as a script extension", () => {
        assert.deepEqual(translate("\\p{Greek}", {unicode: true}), {
          source: "[\\p{scx=Grek}]",
          flags: "u",
        });
      });

      it("translates compound property escape", () => {
        assert.deepEqual(translate("\\p{Xan}", {unicode: true}), {
          source: "[\\p{L}\\p{N}]",
          flags: "u",
        });
      });

      it("translates negated compound property escape", () => {
        assert.deepEqual(translate("\\P{Xan}", {unicode: true}), {
          source: "[^\\p{L}\\p{N}]",
          flags: "u",
        });
      });

      it("translates property class member", () => {
        assert.deepEqual(translate("[a\\p{Lu}]", {unicode: true}), {
          source: "[a\\p{Lu}]",
          flags: "u",
        });
      });

      it("translates negated property class member", () => {
        assert.deepEqual(translate("[a\\P{Lu}]", {unicode: true}), {
          source: "[a\\P{Lu}]",
          flags: "u",
        });
      });

      it("translates property member of a negated class", () => {
        assert.deepEqual(translate("[^a\\p{Lu}]", {unicode: true}), {
          source: "[^a\\p{Lu}]",
          flags: "u",
        });
      });

      it("translates compound property class member", () => {
        assert.deepEqual(translate("[\\p{Xan}_]", {unicode: true}), {
          source: "[\\p{L}\\p{N}_]",
          flags: "u",
        });
      });

      it("translates negated compound property class member", () => {
        assert.deepEqual(translate("[\\P{Xan}_]", {unicode: true}), {
          source: "(?:(?=[_]|[^\\p{L}\\p{N}])[^])",
          flags: "u",
        });

        assert.deepEqual(translate("[^\\P{Xan}]", {unicode: true}), {
          source: "(?:(?![^\\p{L}\\p{N}])[^])",
          flags: "u",
        });
      });

      describe("with characters the browser gets wrong", () => {
        const defaultData = ERTS.regexUnicode;

        // The server takes 1 for a letter here, and b not
        const letter = "(?![\\u{62}])[\\p{L}\\u{31}]";

        beforeEach(() => {
          ERTS.regexUnicode = buildRegexUnicode([
            [0x31, 0x31, ["L"]],
            [0x62, 0x62, []],
          ]);
        });

        afterEach(() => {
          ERTS.regexUnicode = defaultData;
        });

        it("groups property escapes, so that a quantifier takes all of them", () => {
          assert.deepEqual(translate("\\p{L}+\\P{L}*", {unicode: true}), {
            source: `(?:${letter})+(?:(?!${letter})[^])*`,
            flags: "u",
          });
        });

        it("puts property class members next to the class of the others", () => {
          for (const [source, jsSource] of [
            ["[\\p{L}]", `(?:${letter})`],
            ["[^\\p{L}]", `(?:(?!(?:${letter}))[^])`],
            ["[2\\p{L}3]", `(?:(?=[23]|(?:${letter}))[^])`],
            ["[^2\\P{L}\\p{Zs}]", `(?:(?![2\\p{Zs}]|(?:(?!${letter})[^]))[^])`],
          ]) {
            assert.equal(translate(source, {unicode: true}).source, jsSource);
          }
        });
      });
    });

    it("produces a working RegExp", () => {
      const {source, flags} = translate("(a|b)+[c-e]{2}");
      const regex = new RegExp(source, flags);

      assert.isTrue(regex.test("abcd"));
      assert.isFalse(regex.test("abcf"));
    });
  });
});
