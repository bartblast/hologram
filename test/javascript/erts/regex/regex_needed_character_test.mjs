/* eslint-disable hologram/no-term-field-access -- regex AST nodes, not terms */

"use strict";

import {assert, defineRuntimeGlobals} from "../../support/helpers.mjs";

import RegexParser from "../../../../assets/js/erts/regex/regex_parser.mjs";

defineRuntimeGlobals();

// Returns all the needed characters of a pattern in the same form, the ones for
// short texts with "short" in front.
const allNeeded = (source, opts) =>
  (RegexParser.parse(source, opts).items ?? [])
    .filter(({name}) => /^(n|shortN)eeded.*Character$/.test(name))
    .map(
      ({name, value}) =>
        (name.startsWith("short") ? "short " : "") +
        String.fromCodePoint(value) +
        (name.includes("Caseless") ? "i" : ""),
    );

const hasOption = (source, opts, optionName) =>
  (RegexParser.parse(source, opts).items ?? []).some(
    ({name, type}) => type === "startOption" && name === optionName,
  );

// The parser calls putNeededCharacter(), which puts the start option in front.
// Returns the character, with an i after it when its case variants count too.
const needed = (source, opts = {}) =>
  allNeeded(source, opts).find((character) => !character.startsWith("short")) ??
  null;

describe("RegexNeededCharacter", () => {
  describe("putNeededCharacter()", () => {
    it("finds the last character that every match has", () => {
      assert.equal(needed("a+b"), "b");
      assert.equal(needed("a+bc"), "c");
      assert.equal(needed("a+b\\d"), "b");
      assert.equal(needed("a+bc?"), "b");
      assert.equal(needed("a+b\\w*"), "b");
      assert.equal(needed("\\s*,\\s*"), ",");
      assert.equal(needed("a+(b)"), "b");
      assert.equal(needed("a+(?:b)"), "b");
      assert.equal(needed("a+(?>b)"), "b");
      assert.equal(needed("a+(?i:x)?(?-i:b)"), "b");
      assert.equal(needed("a+b+"), "b");
      assert.equal(needed("a+(?:bc?)+"), "b");
      assert.equal(needed("a+b{2}"), "b");
      assert.equal(needed("a+[b]"), "b");
    });

    it("counts a limited repeat that can vary in length", () => {
      assert.equal(needed("a?b"), "b");
      assert.equal(needed("a??b"), "b");
      assert.equal(needed("a{1,9}b"), "b");
      assert.equal(needed("(a?){20}b"), "b");
      assert.equal(needed("(\\w{1,9}){1,9}@"), "@");
    });

    it("finds nothing in a pattern without a repeat that can vary before the character", () => {
      assert.isNull(needed("ab"));
      assert.isNull(needed("ab+"));
      assert.isNull(needed("(?:ab+)+"));
      assert.isNull(needed("a{9}b"));
      assert.isNull(needed("(?:a{2}){3}b"));
    });

    it("counts a repeat in a part that a match can go without", () => {
      assert.equal(needed("(?:a+)?b"), "b");
      assert.equal(needed("(?=.*a)b"), "b");
      assert.equal(needed("(?:a|c+)b"), "b");
      assert.equal(needed("(?(?=a+)c|d)b"), "b");
    });

    it("counts a call as a repeat", () => {
      assert.equal(needed("a(?R)?b"), "b");
      assert.equal(needed("(a)(?1)b"), "b");
    });

    it("doesn't count a character that a match can go without", () => {
      assert.isNull(needed("a+b?"));
      assert.isNull(needed("a+b*"));
      assert.isNull(needed("a+b{0}"));
      assert.isNull(needed("a+(?:bc)?"));
      assert.isNull(needed("a+(?:b|c)"));
      assert.isNull(needed("a+(?|b|c)"));
      assert.isNull(needed("a+(?=b)"));
      assert.isNull(needed("a+(?!b)"));
      assert.isNull(needed("a+(?<=b)"));
      assert.isNull(needed("a+(?<!b)"));
      assert.isNull(needed("(a)+(?(1)b|c)"));
      assert.isNull(needed("a+(?(DEFINE)b)"));
      assert.isNull(needed("a+|b"));
      assert.isNull(needed("a+[bc]"));
      assert.isNull(needed("a+[^b]"));
      assert.isNull(needed("a+[b-c]"));
    });

    it("finds nothing with (*ACCEPT)", () => {
      assert.isNull(needed("a+(*ACCEPT)b"));
      assert.isNull(needed("a+(?:(*ACCEPT)|c)b"));
      assert.isNull(needed("a+b(?(DEFINE)(*ACCEPT))"));
    });

    it("finds nothing with \\C", () => {
      assert.isNull(needed("\\C+b"));
      assert.isNull(needed("a+b(?=\\C)"));
    });

    it("finds nothing with start optimizations off", () => {
      assert.isNull(needed("(*NO_START_OPT)a+b"));
      assert.isNull(needed("a+b", {no_start_optimize: true}));
    });

    it("tells whether case matters", () => {
      assert.equal(needed("a+b", {caseless: true}), "bi");
      assert.equal(needed("a+(?i)b"), "bi");
      assert.equal(needed("(?i)a+(?-i)b"), "b");
      assert.equal(needed("(?i)a+(?^)b"), "b");
      assert.equal(needed("(?i)a+(?s-i)b"), "b");
      assert.equal(needed("a+(?i:b)"), "bi");
      assert.equal(needed("a+(?i:c)b"), "b");
      assert.equal(needed("a+((?i)c)b"), "b");
      assert.equal(needed("a+(?:c|(?i)d)b"), "b");
      assert.equal(needed("a+(?=(?i)c)b"), "b");
      assert.equal(needed("(?i)a+(?-i:c)b"), "bi");
    });

    it("finds the character that PCRE2 looks for in a risky pattern", () => {
      const cases = [
        ["([ab]{1,9}){1,9}é", {}, ["é"]],
        ["([ab]{1,9}){1,9}k", {}, ["k"]],
        ["([ab]{1,9}){1,9}xk", {}, ["k"]],
        ["([ab]{1,9}){1,9}x(?:k)*", {}, ["x"]],
        ["([ab]{1,9}){1,9}xk*", {}, ["x"]],
        ["([ab]{1,9}){1,9}[k]", {}, ["k"]],
        ["([ab]{1,9}){1,9}é", {unicode: true}, ["é"]],
        ["([ab]{1,9}){1,9}xé", {unicode: true}, ["é"]],
        ["([ab]{1,9}){1,9}中", {unicode: true}, ["中"]],
        ["([ab]{1,9}){1,9}k", {caseless: true}, ["ki"]],
        ["([ab]{1,9}){1,9}xk", {caseless: true}, ["ki"]],
        ["([ab]{1,9}){1,9}é", {caseless: true, ucp: true}, ["éi"]],
        ["([ab]{1,9}){1,9}x(?:k)*", {caseless: true, unicode: true}, ["xi"]],
        ["([ab]{1,9}){1,9}xé*", {caseless: true, unicode: true}, ["xi"]],
      ];

      for (const [source, opts, expected] of cases) {
        assert.deepEqual(allNeeded(source, opts), expected, source);
      }
    });

    it("keeps a character that PCRE2 doesn't look for in a pattern that isn't risky", () => {
      assert.deepEqual(allNeeded("\\w+é", {caseless: true, unicode: true}), [
        "éi",
      ]);
    });

    it("puts in the character that PCRE2 doesn't look for under a name for short texts", () => {
      const cases = [
        ["([ab]{1,9}){1,9}k", {caseless: true, unicode: true}, ["short ki"]],
        ["([ab]{1,9}){1,9}[k]", {caseless: true, unicode: true}, ["short ki"]],
        [
          "([ab]{1,9}){1,9}xk",
          {caseless: true, unicode: true},
          ["xi", "short ki"],
        ],
        ["([ab]{1,9}){1,9}xk*", {caseless: true, unicode: true}, ["short xi"]],
        ["([ab]{1,9}){1,9}xk?", {caseless: true, unicode: true}, ["short xi"]],
        [
          "([ab]{1,9}){1,9}x[k]*",
          {caseless: true, unicode: true},
          ["short xi"],
        ],
        ["([ab]{1,9}){1,9}k", {caseless: true, ucp: true}, ["short ki"]],
        ["([ab]{1,9}){1,9}[k]", {caseless: true, ucp: true}, ["short ki"]],
        ["([ab]{1,9}){1,9}xk", {caseless: true, ucp: true}, ["xi", "short ki"]],
        ["([ab]{1,9}){1,9}xk*", {caseless: true, ucp: true}, ["short xi"]],
        ["([ab]{1,9}){1,9}xk?", {caseless: true, ucp: true}, ["short xi"]],
        ["([ab]{1,9}){1,9}x[k]*", {caseless: true, ucp: true}, ["short xi"]],
        ["([ab]{1,9}){1,9}é", {caseless: true, unicode: true}, ["short éi"]],
        ["([ab]{1,9}){1,9}中", {caseless: true, unicode: true}, ["short 中i"]],
        [
          "([ab]{1,9}){1,9}xé",
          {caseless: true, unicode: true},
          ["xi", "short éi"],
        ],
        [
          "([ab]{1,9}){1,9}xck*",
          {caseless: true, unicode: true},
          ["xi", "short ci"],
        ],
      ];

      for (const [source, opts, expected] of cases) {
        assert.deepEqual(allNeeded(source, opts), expected, source);
      }
    });

    it("needs a repeat before the character only in an anchored risky pattern", () => {
      const cases = [
        ["(?:a|a){30}b", {}, ["b"]],
        ["(?:a|a){30}é", {unicode: true}, ["é"]],
        ["^(?:a|a){30}b", {}, []],
        ["(?:a|a){30}b", {anchored: true}, []],
        ["\\A(?:a|a){30}b", {}, []],
        ["\\G(?:a|a){30}b", {}, []],
        ["(?i)^(?:a|a){30}b", {}, []],
        ["(?:^|\\A)(?:a|a){30}b", {}, []],
        ["(?=^)(?:a|a){30}b", {}, []],
        ["(^){2}(?:a|a){30}b", {}, []],
        ["(?>^)(?:a|a){30}b", {}, []],
        ["(?-m:^)(?:a|a){30}b", {multiline: true}, []],
        ["(?(?=^)^|^)(?:a|a){30}b", {}, []],
        ["(?(R)^|^)(?:a|a){30}b", {}, []],
        ["(?:x|^){0}(?:a|a){30}b", {}, []],
        ["(?-m:x|^){0}(?:a|a){30}b", {multiline: true}, []],
        ["^(?:a|a){30,31}b", {}, ["b"]],
        ["(?(?=x)^|^)(?:a|a){30}b", {}, ["b"]],
        ["(?(?=^)^)(?:a|a){30}b", {}, ["b"]],
        ["(?:^|x){0}(?:a|a){30}b", {}, ["b"]],
        ["(?:^){0}(?:a|a){30}b", {}, ["b"]],
        ["^(?:a|a){30}b", {multiline: true}, ["b"]],
        ["(?m)^(?:a|a){30}b", {}, ["b"]],
        ["(?:^|a)(?:a|a){30}b", {}, ["b"]],
        ["(^)?(?:a|a){30}b", {}, ["b"]],
        ["(?!c)^(?:a|a){30}b", {}, ["b"]],
      ];

      for (const [source, opts, expected] of cases) {
        assert.deepEqual(allNeeded(source, opts), expected, source);
      }
    });

    it("gives no case variants to a character above U+007F without unicode and ucp", () => {
      const cases = [["([ab]{1,9}){1,9}é", {caseless: true}, ["é"]]];

      for (const [source, opts, expected] of cases) {
        assert.deepEqual(allNeeded(source, opts), expected, source);
      }
    });

    it("keeps a longer character only when its last byte is the one that PCRE2 looks for", () => {
      const cases = [
        ["(?:a|a){12,40}(?|é)", {unicode: true}, []],
        ["(?:a|a){12,40}x(?|é)", {unicode: true}, ["short x"]],
        ["(?:a|a){12,40}é", {unicode: true}, ["é"]],
        ["(?:a|a){12,40}é(?i:k)", {unicode: true}, ["é", "short ki"]],
        ["(?:a|a){12,40}é(?i)ü", {unicode: true}, ["é", "short üi"]],
      ];

      for (const [source, opts, expected] of cases) {
        assert.deepEqual(allNeeded(source, opts), expected, source);
      }
    });

    it("marks a risky pattern that can match only at the start of the text", () => {
      const cases = [
        ["^(?:a|a)+b", {}, true],
        ["\\A(?:a|a)+b", {}, true],
        ["^(?:a|a)+b", {multiline: true}, false],
        ["(?:a|a)+b", {}, false],
        ["(?s).*(?:a|a)+b", {}, true],
        [".*(?:a|a)+b", {dotall: true}, true],
        [".*?(?:a|a)+b", {dotall: true}, true],
        [".*+(?:a|a)+b", {dotall: true}, true],
        ["(?s:.*)(?:a|a)+b", {}, true],
        ["[\\s\\S]*(?:a|a)+b", {}, true],
        ["[\\x{0}-\\x{ff}]*(?:a|a)+b", {}, true],
        ["\\C*(?:a|a)+b", {}, true],
        ["\\p{Any}*(?:a|a)+b", {unicode: true}, true],
        ["(.*)(?:a|a)+b", {dotall: true}, true],
        ["(?:.*)+(?:a|a)+b", {dotall: true}, true],
        ["(?:.*|^)(?:a|a)+b", {dotall: true}, true],
        ["(?(R).*|.*)(?:a|a)+b", {dotall: true}, true],
        [".*(?:a|a)+b", {}, false],
        [".+(?:a|a)+b", {dotall: true}, false],
        ["\\N*(?:a|a)+b", {dotall: true}, false],
        ["\\C*(?:a|a)+b", {unicode: true}, false],
        ["[\\w\\W]*(?:a|a)+b", {ucp: true}, false],
        ["(?>.*)(?:a|a)+b", {dotall: true}, false],
        ["(?=.*)(?:a|a)+b", {dotall: true}, false],
        ["(?:.*){2}+(?:a|a)+b", {dotall: true}, false],
        ["(?:.*)?(?:a|a)+b", {dotall: true}, false],
        ["(?:.*|x)(?:a|a)+b", {dotall: true}, false],
        ["(.*)\\1(?:a|a)+b", {dotall: true}, false],
        [".*(*PRUNE)(?:a|a)+b", {dotall: true}, false],
        [".*(*SKIP)(?:a|a)+b", {dotall: true}, false],
        ["(*NO_DOTSTAR_ANCHOR).*(?:a|a)+b", {dotall: true}, false],
      ];

      for (const [source, opts, expected] of cases) {
        assert.equal(hasOption(source, opts, "anchored"), expected, source);
      }
    });

    it("marks a risky pattern that starts with a known character of one byte", () => {
      const cases = [
        ['"(?:[^"]+)*"', {}, true],
        ['^"(?:[^"]+)*"', {}, true],
        ['"(?:[^"]+)*"', {anchored: true}, true],
        ["x(?:[^x]+)*X", {caseless: true}, true],
        ["é(?:[^é]+)*é", {}, true],
        ['(?m)^"(?:[^"]+)*"', {}, false],
        ['"?(?:[^"]+)*"', {}, false],
        ['(?=")(?:[^b]+)*"', {}, false],
        ["é(?:[^é]+)*é", {unicode: true}, false],
      ];

      for (const [source, opts, expected] of cases) {
        assert.equal(
          hasOption(source, opts, "neededAfterStart"),
          expected,
          source,
        );
      }
    });

    it("doesn't need a repeat before the character in a pattern with a verb", () => {
      const cases = [
        ["(*COMMIT)ab", {}, ["b"]],
        ["a(?:b(*PRUNE)|c)d", {}, ["d"]],
        ["(*COMMIT)(?=a)\\w", {}, []],
        ["(*:x)a+(b|c)", {}, []],
        ["^(*COMMIT)ab", {}, []],
        ["^a+(*COMMIT)b", {}, ["b"]],
        ["(*COMMIT)ab", {anchored: true}, []],
        ["(*COMMIT)ab", {no_start_optimize: true}, []],
        ["ab", {}, []],
        ["(*UTF)ab", {}, []],
      ];

      for (const [source, opts, expected] of cases) {
        assert.deepEqual(allNeeded(source, opts), expected, source);
      }
    });

    it("marks a pattern with a verb that can match only at the start of the text", () => {
      const cases = [
        ["^a?(*SKIP:x)a", {}, true],
        ["^(*COMMIT)[ab]", {}, true],
        [".*?(*THEN)b", {dotall: true}, true],
        [".*?(*THEN)b", {dotall: true, no_start_optimize: true}, true],
        [".*?(*THEN)b", {}, false],
        [".*?(*PRUNE)b", {dotall: true}, false],
        ["^a(*COMMIT)b", {multiline: true}, false],
        ["(*COMMIT)a", {}, false],
      ];

      for (const [source, opts, expected] of cases) {
        assert.equal(hasOption(source, opts, "anchored"), expected, source);
      }
    });

    it("marks a pattern with a verb that can match only at the start of a line", () => {
      const cases = [
        [".*?(*THEN)b", {}, true],
        ["^a(*COMMIT)b", {multiline: true}, true],
        [".*?(*THEN)b|^c", {}, true],
        ["(?:x|^y){0}.(*COMMIT)", {multiline: true}, true],
        [".*?(*THEN)b|c", {}, false],
        [".*?(*THEN)b", {dotall: true}, false],
        [".*?(*PRUNE)b", {}, false],
        ["(*NO_DOTSTAR_ANCHOR).*?(*THEN)b", {}, false],
        ["(?>.*?)(*THEN)b", {}, false],
        ["(.*?)(*THEN)b\\1", {}, false],
        ["(?=^)b(*COMMIT)", {multiline: true}, false],
        [".*?b", {}, false],
        ["(?=^)(*COMMIT)b(*ACCEPT)", {multiline: true}, false],
        ["^(*COMMIT)b(*ACCEPT)", {multiline: true}, true],
      ];

      for (const [source, opts, expected] of cases) {
        assert.equal(
          hasOption(source, opts, "skipsStartInsideLine"),
          expected,
          source,
        );
      }
    });

    it("gives the byte that PCRE2 compares with the one a lookahead asks for in a pattern with a verb", () => {
      const cases = [
        ["(*COMMIT:x)(?=a)a|(?=a)b", {}, 97],
        ["(*UTF)(*COMMIT:x)(?=a)a|(?=a)b", {}, 97],
        ["(*COMMIT:x)(?=ab)\\w|(?=a)\\w", {}, 98],
        ["(*COMMIT:x)(?=a)\\wb", {}, 98],
        ["(*COMMIT:x)(?=a)\\wé", {unicode: true}, 169],
        ["(*COMMIT:x)(?=a)\\wb?", {}, null],
        ["(*COMMIT:x)(?=a)(?i)é", {unicode: true}, null],
        ["(*COMMIT:x)(?=a)a", {}, null],
        ["(*COMMIT:x)(?=a)a|(?=a)b(*ACCEPT)", {}, null],
        // PCRE2 goes back to before the lookahead
        ["(*COMMIT:x)(?=aa)s?\\w", {caseless: true, unicode: true}, null],
        ["(*COMMIT:x)(?!a)a|b", {}, null],
        ["(*COMMIT:x)(?=a)a|(?=a)b", {no_start_optimize: true}, null],
        ["(?=a)a|(?=a)b", {}, null],
      ];

      for (const [source, opts, expected] of cases) {
        const option = RegexParser.parse(source, opts).items?.find(
          ({name, type}) => type === "startOption" && name === "requiredByte",
        );

        assert.equal(option?.value ?? null, expected, source);
      }
    });

    it("puts the start options in the same order as the server's parser", () => {
      const {items} = RegexParser.parse("(*:x)^.(?=a)b", {});

      const options = items
        .filter(({type}) => type === "startOption")
        .map(({name, value}) => [name, value]);

      assert.deepEqual(options, [
        ["requiredByte", 98],
        ["anchored", null],
      ]);
    });

    it("doesn't mark any other pattern that isn't risky or has no needed character", () => {
      for (const source of ["^a+b", "^(?:a|a)+[bc]"]) {
        assert.isFalse(hasOption(source, {}, "anchored"), source);
        assert.isFalse(hasOption(source, {}, "neededAfterStart"), source);
      }

      assert.isFalse(hasOption("a+b", {}, "neededAfterStart"));
    });
  });
});
