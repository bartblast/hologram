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

      it("renumbers groups after synthetic group", () => {
        assert.deepEqual(translateFull("(a)(?>b)(c)\\2"), {
          source: "(a)(?=(b))(?:\\2)(c)(?:\\3)",
          flags: "",
          groupMapping: new Map([
            [1, 1],
            [2, 3],
          ]),
        });
      });

      it("numbers groups nested inside atomic group after the synthetic one", () => {
        assert.deepEqual(translateFull("(?>(a))"), {
          source: "(?=((a)))(?:\\1)",
          flags: "",
          groupMapping: new Map([[1, 2]]),
        });
      });

      it("keeps named groups and references intact", () => {
        assert.deepEqual(translate("(?<x>a)(?>b)\\k<x>"), {
          source: "(?<x>a)(?=(b))(?:\\2)\\k<x>",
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
          source: "(?<x>a)\\k<x>",
          flags: "",
        });
      });

      it("translates a group with a name past ASCII to an unnamed one", () => {
        const source = "(?>a)(?<é>b)(?<x>c)\\k<é>1\\k<x>";

        assert.deepEqual(translate(source, {unicode: true}), {
          source: "(?=(a))(?:\\1)(b)(?<x>c)(?:\\2)1\\k<x>",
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
