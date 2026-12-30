"use strict";

import {assert, defineRuntimeGlobals} from "../../support/helpers.mjs";

import {buildRegexUnicode, NEW_LETTER} from "../../support/regex_unicode.mjs";

import ERTS from "../../../../assets/js/erts.mjs";
import HologramInterpreterError from "../../../../assets/js/errors/interpreter_error.mjs";
import RegexInterpreter from "../../../../assets/js/erts/regex/regex_interpreter.mjs";
import RegexParser from "../../../../assets/js/erts/regex/regex_parser.mjs";

defineRuntimeGlobals();

const assertMatches = (cases) => {
  for (const [source, subject, expected, opts] of cases) {
    const result = match(source, subject, opts);

    assert.deepEqual(
      result && [result.start, result.end],
      expected,
      JSON.stringify([source, subject]),
    );
  }
};

const match = (source, subject, opts = {}) => {
  const result = matchFull(source, subject, opts);

  return result === null ? null : {start: result.start, end: result.end};
};

const matchFull = (source, subject, opts = {}) =>
  RegexInterpreter.match(RegexParser.parse(source, opts), subject, opts);

describe("RegexInterpreter", () => {
  describe("buildPatternData()", () => {
    describe("assertionAccepts", () => {
      const assertionAcceptCount = (source) =>
        RegexInterpreter.buildPatternData(RegexParser.parse(source))
          .assertionAccepts.size;

      it("is empty without an (*ACCEPT) in an assertion", () => {
        assert.equal(assertionAcceptCount("(?=a)((*ACCEPT))(?!b)"), 0);
      });

      it("has the (*ACCEPT) verbs written in an assertion at any depth", () => {
        for (const source of [
          "(?=(*ACCEPT))",
          "(?!(*ACCEPT))",
          "(?<=(*ACCEPT))",
          "(*napla:(*ACCEPT))",
          "(?(?=(*ACCEPT))a)",
          "(?=(?:(a(*ACCEPT))|b)*)",
          "(?=(?=a)(*ACCEPT))",
        ]) {
          assert.equal(assertionAcceptCount(source), 1, source);
        }
      });

      it("has the verb nodes of the pattern", () => {
        const ast = RegexParser.parse("(?=(*ACCEPT))(*ACCEPT)");

        assert.deepEqual(
          [...RegexInterpreter.buildPatternData(ast).assertionAccepts],
          [ast.items[0].content],
        );
      });
    });

    describe("addresses", () => {
      // Returns the start and the end of each given node
      const addressesOf = (ast, nodes) => {
        const {addresses} = RegexInterpreter.buildPatternData(ast);

        return nodes.map((node) => {
          const {end, start} = addresses.get(node);

          return [start, end];
        });
      };

      // Returns how many copies of the item the quantifier has room for
      const copyCount = (source) => {
        const ast = RegexParser.parse(`${source}(*THEN)`);

        // A start option can come first
        const quantifier = ast.items.at(-2);

        const [[start, end], [itemStart, itemEnd]] = addressesOf(ast, [
          quantifier,
          quantifier.item,
        ]);

        return (end - start - 1) / (itemEnd - itemStart);
      };

      it("is null without a (*THEN)", () => {
        const ast = RegexParser.parse("a|b");

        assert.isNull(RegexInterpreter.buildPatternData(ast).addresses);
      });

      it("numbers the nodes in the order of the pattern", () => {
        const ast = RegexParser.parse("(a|b)(*THEN)");
        const [group, verb] = ast.items;
        const [first, second] = group.content.branches;

        assert.deepEqual(
          addressesOf(ast, [ast, group, group.content, first, second, verb]),
          [
            [0, 6],
            [1, 5],
            [2, 5],
            [3, 4],
            [4, 5],
            [5, 6],
          ],
        );
      });

      it("numbers a conditional's assertion before its branches", () => {
        const ast = RegexParser.parse("(?(?=a)b|c)(*THEN)");
        const [conditional, verb] = ast.items;

        assert.deepEqual(
          addressesOf(ast, [
            conditional,
            conditional.condition.assertion,
            conditional.yes,
            conditional.no,
            verb,
          ]),
          [
            [1, 6],
            [2, 4],
            [4, 5],
            [5, 6],
            [6, 7],
          ],
        );
      });

      it("leaves room for each copy of a repeated item", () => {
        assert.equal(copyCount("(a){3}"), 3);
        assert.equal(copyCount("(a){2,4}"), 4);
        assert.equal(copyCount("(a){2,}"), 2);
        assert.equal(copyCount("(a)+"), 1);
        assert.equal(copyCount("(a)*"), 1);
        assert.equal(copyCount("(a){0}"), 1);
        assert.equal(copyCount("((a){2}){3}"), 3);
      });

      it("leaves room for one more copy of a lookaround without a maximum", () => {
        assert.equal(copyCount("(?=a)*"), 1);
        assert.equal(copyCount("(?=a){2,}"), 3);
      });
    });
  });

  describe("match()", () => {
    describe("alternation", () => {
      it("matches the first branch that succeeds", () => {
        assert.deepEqual(match("x|bc", "abcd"), {start: 1, end: 3});
      });

      it("prefers earlier branches at the same position", () => {
        assert.deepEqual(match("a|ab", "ab"), {start: 0, end: 1});
      });

      it("backtracks into later branches", () => {
        assert.deepEqual(match("ab|ac", "ac"), {start: 0, end: 2});
      });
    });

    describe("anchored matching", () => {
      it("matches at the start position", () => {
        assert.deepEqual(match("a", "ab", {anchored: true}), {
          start: 0,
          end: 1,
        });
      });

      it("attempts only the start position", () => {
        assert.isNull(match("b", "ab", {anchored: true}));
      });

      it("honors a non-zero start position", () => {
        assert.deepEqual(match("b", "ab", {anchored: true, startPosition: 1}), {
          start: 1,
          end: 2,
        });
      });
    });

    describe("anchors", () => {
      it("anchors ^ to the subject start by default", () => {
        assert.isNull(match("^b", "ab"));
      });

      it("anchors \\A to the subject start even when scanning", () => {
        assert.isNull(match("\\Ab", "ab"));
      });

      it("anchors \\z to the subject end", () => {
        assert.isNull(match("a\\z", "ab"));
      });

      it("matches \\Z before a final newline", () => {
        assert.deepEqual(match("a\\Z", "a\n"), {start: 0, end: 1});
      });

      it("matches default $ before a final newline", () => {
        assert.deepEqual(match("a$", "a\n"), {start: 0, end: 1});
      });

      it("anchors $ to the subject end with dollar_endonly", () => {
        assert.isNull(match("a$", "a\n", {dollar_endonly: true}));
      });

      it("matches multiline ^ after a newline", () => {
        assert.deepEqual(match("^b", "a\nb", {multiline: true}), {
          start: 2,
          end: 3,
        });
      });

      it("matches multiline $ before a newline", () => {
        assert.deepEqual(match("a$", "a\nb", {multiline: true}), {
          start: 0,
          end: 1,
        });
      });

      it("matches word boundary", () => {
        assert.deepEqual(match("\\bb", "a b"), {start: 2, end: 3});
      });

      it("matches non-word boundary", () => {
        assert.deepEqual(match("\\Bb", "ab"), {start: 1, end: 2});
      });

      it("takes the check start as having no character before it for word boundaries only", () => {
        const opts = {checkStart: 1, startPosition: 1, unicode: true};

        assert.deepEqual(match("\\bb", "ab", opts), {start: 1, end: 2});
        assert.isNull(match("\\Bb", "ab", opts));
        assert.isNull(match("^b", "ab", opts));
        assert.isNull(match("\\Ab", "ab", opts));
      });

      it("keeps a word boundary fold-free under caseless", () => {
        // The subject ends with long s, which folds together with S and s
        assert.deepEqual(match("a\\b", "aſ", {caseless: true, unicode: true}), {
          start: 0,
          end: 1,
        });
      });

      it("anchors \\G to the start offset", () => {
        assert.isNull(match("\\Gb", "ab"));
      });

      it("matches \\G at a non-zero start offset", () => {
        assert.deepEqual(match("\\Gb", "ab", {startPosition: 1}), {
          start: 1,
          end: 2,
        });
      });
    });

    describe("atomic matching", () => {
      it("does not backtrack into atomic group", () => {
        assert.isNull(match("(?>a+)a", "aaa"));
      });

      it("matches atomic group and continues", () => {
        assert.deepEqual(match("(?>a+)b", "aab"), {start: 0, end: 3});
      });

      it("rolls back captures locked inside a failed atomic group", () => {
        assert.deepEqual(matchFull("(?>(a))x|([a-z])y", "ay"), {
          start: 0,
          end: 2,
          captures: [null, null, {start: 0, end: 1}],
        });
      });

      it("does not give back possessive repetitions", () => {
        assert.isNull(match("a*+a", "aaa"));
      });

      it("matches possessive quantifier and continues", () => {
        assert.deepEqual(match("a*+b", "aab"), {start: 0, end: 3});
      });

      it("keeps the captures of an empty round that ends a possessive repeat", () => {
        for (const source of ["(a|)++b", "(a*)++b"]) {
          assert.deepEqual(
            matchFull(source, "aaab"),
            {start: 0, end: 4, captures: [null, {start: 3, end: 3}]},
            source,
          );
        }
      });

      it("goes back into the required calls of a possessive repeat", () => {
        assert.deepEqual(match("(a|ab)x(?1){2,}+c", "axaabc"), {
          start: 0,
          end: 6,
        });
      });

      it("drops a verb in a possessive repeat once its round has ended", () => {
        assert.deepEqual(matchFull("((*SKIP))*+ab", "bab"), {
          start: 1,
          end: 3,
          captures: [null, {start: 1, end: 1}],
        });
      });
    });

    describe("backreferences", () => {
      it("doesn't start with fewer characters left than PCRE2 thinks a match has", () => {
        assert.isNull(match("(aa|b\\1?)", "b"));
        assert.isNull(match("(aa|b\\1?)", "xb"));
        assert.isNull(match("(aa|b\\1?)", "b", {anchored: true}));
        assert.isNull(match("(aa|b\\1?)", "b", {notempty: true}));
        assert.isNull(match("(aa|b\\1?)", "bb", {startPosition: 1}));
        assert.deepEqual(match("(aa|b\\1?)", "bb"), {start: 0, end: 1});

        assert.deepEqual(match("(aa|b\\1?)", "b", {no_start_optimize: true}), {
          start: 0,
          end: 1,
        });
      });

      it("counts the characters left in bytes with unicode only", () => {
        assert.isNull(match("(aa|é\\1?)", "é"));

        assert.deepEqual(match("(aa|é\\1?)", "é", {unicode: true}), {
          start: 0,
          end: 1,
        });
      });

      it("matches captured text", () => {
        assert.deepEqual(match("(a)\\1", "aa"), {start: 0, end: 2});
      });

      it("fails when captured text differs", () => {
        assert.isNull(match("(ab)\\1", "abac"));
      });

      it("fails on reference to non-participating group", () => {
        assert.isNull(match("(a)?\\1", "b"));
      });

      it("matches reference to participating optional group", () => {
        assert.deepEqual(match("(a)?\\1", "aa"), {start: 0, end: 2});
      });

      it("matches captured text caselessly", () => {
        assert.deepEqual(match("(a)\\1", "aA", {caseless: true}), {
          start: 0,
          end: 2,
        });
      });

      // The second subject char is the Kelvin sign, which folds together
      // with K and k
      it("matches captured text across a multi-member folding class", () => {
        assert.deepEqual(
          match("(k)\\1", "kK", {caseless: true, unicode: true}),
          {start: 0, end: 2},
        );
      });

      it("matches named reference", () => {
        assert.deepEqual(match("(?<x>a)\\k<x>", "aa"), {start: 0, end: 2});
      });

      it("uses the first participating group for duplicate names", () => {
        assert.deepEqual(
          match("(?<x>a)(?<x>b)\\k<x>", "aba", {dupnames: true}),
          {start: 0, end: 3},
        );
      });

      it("sees captures from earlier quantifier iterations", () => {
        assert.deepEqual(match("^(a|b\\1)+$", "aba"), {start: 0, end: 3});
      });

      it("fails through an atomic lookahead capture", () => {
        assert.isNull(match("(?=(a|ab))\\1x", "abx"));
      });

      it("retries a non-atomic lookahead capture", () => {
        assert.deepEqual(match("(?*(a|ab))\\1x", "abx"), {start: 0, end: 3});
      });
    });

    describe("captures", () => {
      it("captures sequential groups", () => {
        assert.deepEqual(matchFull("(a)(b)", "ab"), {
          start: 0,
          end: 2,
          captures: [null, {start: 0, end: 1}, {start: 1, end: 2}],
        });
      });

      it("captures nested groups", () => {
        assert.deepEqual(matchFull("((a)b)", "ab"), {
          start: 0,
          end: 2,
          captures: [null, {start: 0, end: 2}, {start: 0, end: 1}],
        });
      });

      it("leaves non-participating group unset", () => {
        assert.deepEqual(matchFull("(a)|(b)", "b"), {
          start: 0,
          end: 1,
          captures: [null, null, {start: 0, end: 1}],
        });
      });

      it("leaves skipped optional group unset", () => {
        assert.deepEqual(matchFull("(a)?b", "b"), {
          start: 0,
          end: 1,
          captures: [null, null],
        });
      });

      it("keeps the last iteration of a quantified group", () => {
        assert.deepEqual(matchFull("([ab])+", "ab"), {
          start: 0,
          end: 2,
          captures: [null, {start: 1, end: 2}],
        });
      });

      it("restores captures abandoned by backtracking", () => {
        assert.deepEqual(matchFull("(a)b|ac", "ac"), {
          start: 0,
          end: 2,
          captures: [null, null],
        });
      });
    });

    describe("classes", () => {
      it("matches char in range", () => {
        assert.deepEqual(match("[b-d]", "ad"), {start: 1, end: 2});
      });

      it("matches char in negated class", () => {
        assert.deepEqual(match("[^a]", "aab"), {start: 2, end: 3});
      });

      it("returns null when no char is in class", () => {
        assert.isNull(match("[x-z]", "abc"));
      });

      it("matches caseless range members", () => {
        assert.deepEqual(match("[A-Z]", "x", {caseless: true}), {
          start: 0,
          end: 1,
        });
      });

      it("matches caseless class member across a multi-member folding class", () => {
        // The subject is the Kelvin sign, which folds together with K and k
        assert.deepEqual(match("[K]", "K", {caseless: true, unicode: true}), {
          start: 0,
          end: 1,
        });
      });

      it("matches caseless range member across a multi-member folding class", () => {
        // The subject is the Kelvin sign, which folds together with K and k
        assert.deepEqual(match("[f-m]", "K", {caseless: true, unicode: true}), {
          start: 0,
          end: 1,
        });
      });

      it("does not match caseless class member that folds only to itself", () => {
        assert.isNull(match("[I]", "ı", {caseless: true, unicode: true}));
      });

      it("keeps a shorthand class member fold-free under caseless", () => {
        // The subject is long s, which folds together with S and s
        assert.isNull(match("[\\w]", "ſ", {caseless: true, unicode: true}));
      });

      it("keeps a POSIX class member fold-free under caseless", () => {
        // The subject is long s, which folds together with S and s
        assert.isNull(
          match("[[:alpha:]]", "ſ", {caseless: true, unicode: true}),
        );
      });

      it("matches all ASCII letters with an upper or lower POSIX class member under caseless", () => {
        const opts = {caseless: true};

        for (const name of ["lower", "upper"]) {
          for (const letter of ["a", "A"]) {
            assert.deepEqual(
              match(`[[:${name}:]]`, letter, opts),
              {start: 0, end: 1},
              `${name} ${letter}`,
            );
          }

          assert.isNull(match(`[[:${name}:]]`, "1", opts), name);
        }
      });

      it("rejects all ASCII letters with a negated upper or lower POSIX class member under caseless", () => {
        const opts = {caseless: true};

        for (const name of ["lower", "upper"]) {
          for (const source of [`[[:^${name}:]]`, `[^[:${name}:]]`]) {
            assert.deepEqual(
              match(source, "aA1", opts),
              {start: 2, end: 3},
              source,
            );
          }

          assert.deepEqual(
            match(`[^[:^${name}:]]`, "1aA", opts),
            {start: 1, end: 2},
            name,
          );
        }
      });

      it("keeps the case of upper and lower POSIX class members under caseless with ucp", () => {
        const opts = {caseless: true, ucp: true};

        assert.deepEqual(match("[[:upper:]]", "aA", opts), {start: 1, end: 2});
        assert.deepEqual(match("[[:lower:]]", "Aa", opts), {start: 1, end: 2});
        assert.deepEqual(match("[[:^upper:]]", "Aa", opts), {start: 1, end: 2});
        assert.deepEqual(match("[[:^lower:]]", "aA", opts), {start: 1, end: 2});
      });

      it("matches an upper POSIX class member after an inline caseless setting", () => {
        assert.deepEqual(match("(?i)[[:upper:]]|x", "a"), {start: 0, end: 1});
        assert.isNull(match("(?i:x)|[[:upper:]]", "a"));
      });

      it("matches any cased letter with an Lu class member under caseless", () => {
        assert.deepEqual(
          match("[\\p{Lu}]", "a", {caseless: true, unicode: true}),
          {start: 0, end: 1},
        );
      });

      it("matches an uncased letter with an Lu class member under caseless", () => {
        // The subject is kra, a lowercase letter with no uppercase form
        assert.deepEqual(
          match("[\\p{Lu}]", "ĸ", {caseless: true, unicode: true}),
          {start: 0, end: 1},
        );
      });

      it("rejects lowercase letter with a negated Lu class member under caseless", () => {
        assert.isNull(match("[\\P{Lu}]", "a", {caseless: true}));
      });

      it("rejects an uncased letter with a negated Lu class under caseless", () => {
        // The subject is kra, a lowercase letter with no uppercase form
        assert.isNull(
          match("[^\\p{Lu}]", "ĸ", {caseless: true, unicode: true}),
        );
      });

      it("keeps a property class member fold-free under caseless", () => {
        // The subject is iota, which folds together with the combining
        // ypogegrammeni, a nonspacing mark
        assert.isNull(match("[\\p{Mn}]", "ι", {caseless: true, unicode: true}));
      });

      it("matches shorthand member", () => {
        assert.deepEqual(match("[\\d-]", "-"), {start: 0, end: 1});
      });

      it("matches negated shorthand member", () => {
        assert.deepEqual(match("[\\W]", "a!"), {start: 1, end: 2});
      });

      it("matches POSIX class member", () => {
        assert.deepEqual(match("[[:digit:]]", "a5"), {start: 1, end: 2});
      });

      it("matches negated POSIX class member", () => {
        assert.deepEqual(match("[[:^alpha:]]", "ab1"), {start: 2, end: 3});
      });

      it("matches Unicode property member", () => {
        assert.deepEqual(match("[\\p{L}5]", "!5"), {start: 1, end: 2});
      });
    });

    // The trees are built by hand from the ones of the classes in them
    describe("extended classes", () => {
      const cls = (source) => RegexParser.parse(source, {unicode: true});

      const concat = (...items) => ({type: "concatenation", items});

      const operation = (operator, ...sources) => ({
        type: "classOperation",
        operator,
        operands: sources.map((source) =>
          typeof source === "string" ? cls(source) : source,
        ),
      });

      const repeat = (item, min, max, mode = "greedy") => ({
        type: "quantifier",
        min,
        max,
        mode,
        item,
      });

      const matchTree = (ast, subject, opts = {}) => {
        const result = RegexInterpreter.match(ast, subject, opts);

        return result === null ? null : {start: result.start, end: result.end};
      };

      const letterExceptM = operation("subtract", "[a-z]", "[m]");

      it("matches what both operands of an and match", () => {
        const ast = operation("and", "[a-z]", "[x-z0]");

        assert.deepEqual(matchTree(ast, "a0x"), {start: 2, end: 3});
      });

      it("matches what any operand of an or matches", () => {
        const ast = operation("or", "[a]", "[b]");

        assert.deepEqual(matchTree(ast, "ca"), {start: 1, end: 2});
        assert.deepEqual(matchTree(ast, "cb"), {start: 1, end: 2});
        assert.isNull(matchTree(ast, "c"));
      });

      it("matches an or with a single operand", () => {
        const ast = operation("or", "[a]");

        assert.deepEqual(matchTree(ast, "ba"), {start: 1, end: 2});
      });

      it("matches what only the first operand of a subtract matches", () => {
        assert.deepEqual(matchTree(letterExceptM, "ma"), {start: 1, end: 2});
        assert.isNull(matchTree(letterExceptM, "m"));
        assert.isNull(matchTree(letterExceptM, "1"));
      });

      it("matches what exactly one operand of a xor matches", () => {
        const ast = operation("xor", "[a-m]", "[g-z]");

        assert.deepEqual(matchTree(ast, "ga"), {start: 1, end: 2});
        assert.deepEqual(matchTree(ast, "gz"), {start: 1, end: 2});
        assert.isNull(matchTree(ast, "gm"));
      });

      it("matches what the operand of a not doesn't match", () => {
        const ast = operation("not", "[a]");

        assert.deepEqual(matchTree(ast, "ab"), {start: 1, end: 2});
        assert.isNull(matchTree(ast, "a"));
      });

      it("matches negated operands", () => {
        const ast = operation("and", "[^a]", "[^b]");

        assert.deepEqual(matchTree(ast, "abc"), {start: 2, end: 3});
      });

      it("matches nested operations", () => {
        const ast = operation(
          "and",
          letterExceptM,
          operation("not", operation("or", "[a-c]", "[x]")),
        );

        assert.deepEqual(matchTree(ast, "maxd"), {start: 3, end: 4});
      });

      it("folds the case of each operand on its own under caseless", () => {
        const opts = {caseless: true};

        assert.deepEqual(matchTree(letterExceptM, "MA", opts), {
          start: 1,
          end: 2,
        });

        assert.deepEqual(
          matchTree(operation("subtract", "[a-z]", "[^m]"), "aM", opts),
          {start: 1, end: 2},
        );
      });

      it("folds the case of the operands after an inline caseless setting", () => {
        const ast = concat(RegexParser.parse("(?i)"), letterExceptM);

        assert.deepEqual(matchTree(ast, "MA"), {start: 1, end: 2});
      });

      it("matches caseless operands across a multi-member folding class", () => {
        const ast = operation("and", "[f-m]", "[k]");

        // The subject is the Kelvin sign, which folds together with K and k
        assert.deepEqual(
          matchTree(ast, "\u212a", {caseless: true, unicode: true}),
          {start: 0, end: 1},
        );
      });

      it("keeps a shorthand operand fold-free under caseless", () => {
        const ast = operation("and", "[\\w]", "[s]");
        const opts = {caseless: true, unicode: true};

        // The first subject is long s, which folds together with S and s
        assert.isNull(matchTree(ast, "\u017f", opts));
        assert.deepEqual(matchTree(ast, "S", opts), {start: 0, end: 1});
      });

      it("matches properties", () => {
        assert.deepEqual(
          matchTree(operation("subtract", "[\\p{L}]", "[\\p{Lu}]"), "1Aé", {
            unicode: true,
          }),
          {start: 2, end: 3},
        );

        assert.deepEqual(
          matchTree(operation("and", "[\\p{L}]", "[^a]"), "1ab"),
          {start: 2, end: 3},
        );
      });

      it("matches whole characters in unicode mode", () => {
        const opts = {unicode: true};

        const ast = operation(
          "subtract",
          "[\\x{100}-\\x{1f600}]",
          "[\\x{20ac}]",
        );

        assert.deepEqual(matchTree(ast, "a€😀", opts), {start: 2, end: 4});

        assert.deepEqual(matchTree(operation("not", "[a]"), "😀", opts), {
          start: 0,
          end: 2,
        });
      });

      it("matches bytes in byte mode", () => {
        const ast = operation("subtract", "[\\x80-\\xff]", "[\\xe9]");

        assert.deepEqual(matchTree(ast, "a\xe9\xe8"), {start: 2, end: 3});

        assert.deepEqual(matchTree(operation("not", "[a]"), "\xff"), {
          start: 0,
          end: 1,
        });
      });

      it("repeats", () => {
        const c = RegexParser.parse("c");

        assert.deepEqual(matchTree(repeat(letterExceptM, 1, null), "abmc"), {
          start: 0,
          end: 2,
        });

        assert.deepEqual(matchTree(repeat(letterExceptM, 2, 2), "amab"), {
          start: 2,
          end: 4,
        });

        for (const [mode, expected] of [
          ["greedy", {start: 0, end: 3}],
          ["lazy", {start: 0, end: 3}],
          ["possessive", null],
        ]) {
          const ast = concat(repeat(letterExceptM, 1, null, mode), c);

          assert.deepEqual(matchTree(ast, "abcd"), expected, mode);
        }
      });

      it("matches by the byte's value inside a character", () => {
        const matchInside = (item) =>
          matchTree(concat(RegexParser.parse("\\C"), item), "€", {
            unicode: true,
          });

        // The second byte of the character is 0x82
        const byte = {start: 0, end: 0.5};

        assert.deepEqual(matchInside(operation("or", "[\\x82]", "[b]")), byte);
        assert.deepEqual(matchInside(operation("or", "[\\x82]")), byte);
        assert.deepEqual(
          matchInside(operation("subtract", "[^a]", "[b]")),
          byte,
        );
        assert.isNull(matchInside(operation("subtract", "[^a]", "[\\x82]")));
      });

      it("repeats inside a character", () => {
        const euro = RegexParser.parse("€", {unicode: true});
        const singleByte = RegexParser.parse("\\C");
        const opts = {unicode: true};

        assert.deepEqual(
          matchTree(
            concat(singleByte, repeat(operation("or", "[\\x82]"), 1, null)),
            "€",
            opts,
          ),
          {start: 0, end: 0.5},
        );

        const others = operation("and", "[^x]", "[^y]");

        assert.deepEqual(
          matchTree(
            concat(singleByte, repeat(others, 0, null), euro),
            "€",
            opts,
          ),
          {start: 0, end: 1},
        );

        assert.isNull(
          matchTree(
            concat(singleByte, repeat(others, 0, null, "possessive"), euro),
            "€",
            opts,
          ),
        );
      });

      it("needs the same limits as PCRE2", () => {
        const aOrB = operation("or", "[a]", "[b]");

        // The lowest limits that PCRE2 matches with, when it doesn't make the repeat
        // possessive
        for (const [
          item,
          min,
          mode,
          next,
          subject,
          matchLimit,
          matchLimitRecursion,
        ] of [
          [aOrB, 0, "greedy", "b", "aaab", 4, 3],
          [aOrB, 1, "lazy", "b", "aaab", 5, 3],
          [aOrB, 0, "greedy", "c", "c", 3, 3],
          [operation("or", "[a]"), 0, "greedy", "b", "b", 3, 3],
        ]) {
          const ast = concat(
            repeat(item, min, null, mode),
            RegexParser.parse(next),
          );

          const limitError = (opts) =>
            RegexInterpreter.match(ast, subject, {...opts, reportErrors: true})
              ?.limitError;

          assert.deepEqual(
            matchTree(ast, subject, {matchLimit, matchLimitRecursion}),
            {start: 0, end: subject.length},
          );

          assert.equal(limitError({matchLimit: matchLimit - 1}), "match_limit");

          assert.equal(
            limitError({matchLimitRecursion: matchLimitRecursion - 1}),
            "match_limit_recursion",
          );
        }
      });
    });

    describe("conditionals", () => {
      it("takes the yes branch when the group participated", () => {
        assert.deepEqual(match("(a)?(?(1)b|c)", "ab"), {start: 0, end: 2});
      });

      it("takes the no branch when the group didn't participate", () => {
        assert.deepEqual(match("(a)?(?(1)b|c)", "c"), {start: 0, end: 1});
      });

      it("matches empty without a no branch", () => {
        assert.deepEqual(match("(a)?(?(1)b)", "x"), {start: 0, end: 0});
      });

      it("evaluates named group condition", () => {
        assert.deepEqual(match("(?<x>a)?(?(<x>)b|c)", "ab"), {
          start: 0,
          end: 2,
        });
      });

      it("evaluates whole-pattern recursion condition", () => {
        assert.deepEqual(match("(?(R)a|b(?R))", "ba"), {start: 0, end: 2});
      });

      it("evaluates numbered recursion condition", () => {
        assert.deepEqual(match("^(a(?(R1)b|c))(?1)$", "acab"), {
          start: 0,
          end: 4,
        });
      });

      it("never takes the DEFINE branch directly", () => {
        assert.deepEqual(match("(?(DEFINE)(?<x>a))(?&x)", "a"), {
          start: 0,
          end: 1,
        });
      });

      it("evaluates assertion condition", () => {
        assert.deepEqual(match("(?(?=a)ab|cd)", "ab"), {start: 0, end: 2});
      });

      it("takes the no branch when the assertion fails", () => {
        assert.deepEqual(match("(?(?=a)ab|cd)", "cd"), {start: 0, end: 2});
      });

      it("keeps the captures of a negated assertion that matches", () => {
        for (const [source, subject, end, ...captures] of [
          ["(?(?!(a))b|)", "ab", 0, {start: 0, end: 1}],
          ["(?(?!(a))b|)", "b", 1, null],
          ["(?(?<!(a))b|c)", "ac", 2, {start: 0, end: 1}],
          ["(?(?!(a)(*ACCEPT)b)b|a)", "a", 1, {start: 0, end: 1}],
          ["(?(?!(a)(*PRUNE)b|a)a|b)", "ac", 1, null],
          ["(?(?!(a)(*THEN)b|(a))b|a)", "ac", 1, null, {start: 0, end: 1}],
        ]) {
          const result = matchFull(source, subject);

          assert.equal(result.end, end, source);
          assert.deepEqual(result.captures, [null, ...captures], source);
        }
      });

      it("drops the marks of an assertion condition", () => {
        for (const condition of ["(?=(*MARK:q)b)b|c", "(?!(*MARK:q)b)c|b"]) {
          assert.deepEqual(match(`a+(?${condition})(*SKIP:q)x|a`, "aab"), {
            start: 0,
            end: 1,
          });
        }
      });

      describe("version condition", () => {
        const originalVersion = ERTS.pcre2Version;

        beforeEach(() => {
          ERTS.pcre2Version = "11.5 2030-01-02";
        });

        afterEach(() => {
          ERTS.pcre2Version = originalVersion;
        });

        // Each pattern matches "a" when the condition holds and "b" when it doesn't.
        const holds = (condition) =>
          match(`(?(VERSION${condition})a|b)`, "a") !== null;

        it("compares >= with the version of the server's PCRE2", () => {
          assert.isTrue(holds(">=10.48"));
          assert.isTrue(holds(">=11"));
          assert.isTrue(holds(">=11.5"));
          assert.isFalse(holds(">=11.6"));
          assert.isFalse(holds(">=12"));
        });

        it("compares = with the version of the server's PCRE2", () => {
          assert.isTrue(holds("=11.5"));
          assert.isFalse(holds("=11"));
          assert.isFalse(holds("=10.5"));
        });

        it("takes the no branch when the condition fails", () => {
          assert.deepEqual(match("(?(VERSION>=12)a|b)", "b"), {
            start: 0,
            end: 1,
          });
        });
      });
    });

    describe("escape sets", () => {
      it("matches digits with \\d", () => {
        assert.deepEqual(match("\\d+", "ab12"), {start: 2, end: 4});
      });

      it("matches non-digits with \\D", () => {
        assert.deepEqual(match("\\D", "12a"), {start: 2, end: 3});
      });

      it("excludes NBSP from \\s", () => {
        assert.isNull(match("\\s", "\u00a0"));
      });

      it("matches vertical tab with \\s", () => {
        assert.deepEqual(match("\\s", "\x0b"), {start: 0, end: 1});
      });

      it("matches NBSP with \\h", () => {
        assert.deepEqual(match("\\h", "\u00a0"), {start: 0, end: 1});
      });

      it("matches NEL with \\v", () => {
        assert.deepEqual(match("\\v", "\x85"), {start: 0, end: 1});
      });

      it("matches word chars with \\w", () => {
        assert.deepEqual(match("\\w+", "!a_1"), {start: 1, end: 4});
      });

      it("keeps \\w fold-free under caseless", () => {
        // The subject is long s, which folds together with S and s
        assert.isNull(match("\\w", "ſ", {caseless: true, unicode: true}));
      });

      it("matches letter with \\p{L}", () => {
        assert.deepEqual(match("\\p{L}", "1é"), {start: 1, end: 2});
      });

      it("rejects lowercase letter with \\p{Lu}", () => {
        assert.isNull(match("\\p{Lu}", "a"));
      });

      it("matches lowercase letter with \\p{Lu} under caseless", () => {
        assert.deepEqual(match("\\p{Lu}", "a", {caseless: true}), {
          start: 0,
          end: 1,
        });
      });

      it("matches lowercase letter with \\p{Lu} under caseless unicode", () => {
        assert.deepEqual(
          match("\\p{Lu}", "a", {caseless: true, unicode: true}),
          {start: 0, end: 1},
        );
      });

      it("matches lowercase letter with \\p{Lu} in an inline caseless scope", () => {
        assert.deepEqual(match("(?i:\\p{Lu})\\p{Lu}", "aA", {unicode: true}), {
          start: 0,
          end: 2,
        });
      });

      it("matches lowercase letter with \\P{Lu} after an inline caseless scope", () => {
        assert.deepEqual(match("(?i:\\p{Lu})\\P{Lu}", "aa", {unicode: true}), {
          start: 0,
          end: 2,
        });
      });

      it("rejects lowercase letter with \\P{Lu} under caseless", () => {
        assert.isNull(match("\\P{Lu}", "a", {caseless: true, unicode: true}));
      });

      it("matches non-letter with \\P{L}", () => {
        assert.deepEqual(match("\\P{L}", "a1"), {start: 1, end: 2});
      });

      it("matches script property", () => {
        assert.deepEqual(match("\\p{Greek}", "aα", {unicode: true}), {
          start: 1,
          end: 2,
        });
      });

      it("matches name=value property", () => {
        assert.deepEqual(match("\\p{sc=Greek}", "aα", {unicode: true}), {
          start: 1,
          end: 2,
        });
      });

      it("matches anything with \\p{Any}", () => {
        assert.deepEqual(match("\\p{Any}", "\n"), {start: 0, end: 1});
      });

      it("excludes underscore from \\p{Xan}", () => {
        assert.isNull(match("\\p{Xan}", "_"));
      });

      it("includes underscore in \\p{Xwd}", () => {
        assert.deepEqual(match("\\p{Xwd}", "_"), {start: 0, end: 1});
      });

      it("includes nonspacing marks in \\p{Xwd}", () => {
        // The subject is the combining acute accent
        assert.deepEqual(match("\\p{Xwd}", "\u0301", {unicode: true}), {
          start: 0,
          end: 1,
        });
      });

      it("includes connector punctuation in \\p{Xwd}", () => {
        // The subject is the undertie
        assert.deepEqual(match("\\p{Xwd}", "\u203f", {unicode: true}), {
          start: 0,
          end: 1,
        });
      });

      it("includes the Mongolian vowel separator in \\p{Xsp}", () => {
        assert.deepEqual(match("\\p{Xsp}", "\u180e", {unicode: true}), {
          start: 0,
          end: 1,
        });
      });

      it("matches universal character name chars with \\p{Xuc}", () => {
        assert.deepEqual(match("\\p{Xuc}", "a@"), {start: 1, end: 2});
      });

      it("matches a bidi class", () => {
        assert.deepEqual(match("\\p{bc=AL}", "a\u0628", {unicode: true}), {
          start: 1,
          end: 2,
        });

        assert.deepEqual(match("\\p{bc=L}", "1a"), {start: 1, end: 2});
      });

      it("follows the data that loads after a match", () => {
        const defaultData = ERTS.regexUnicode;

        assert.isNull(match("\\p{L}", "1"));

        try {
          ERTS.regexUnicode = buildRegexUnicode([[0x31, 0x31, ["L"]]]);

          assert.deepEqual(match("\\p{L}", "1"), {start: 0, end: 1});
        } finally {
          ERTS.regexUnicode = defaultData;
        }

        assert.isNull(match("\\p{L}", "1"));
      });

      it("matches Common script chars by script", () => {
        // The subject is the middle dot, whose script extensions are
        // other scripts
        assert.deepEqual(match("\\p{Common}", "\u00b7", {unicode: true}), {
          start: 0,
          end: 1,
        });
      });

      it("matches Inherited script chars by script", () => {
        // The subject is the Devanagari stress sign udatta, whose script
        // extensions are other scripts
        assert.deepEqual(match("\\p{Inherited}", "\u0951", {unicode: true}), {
          start: 0,
          end: 1,
        });
      });
    });

    describe("escape sets and POSIX classes with ucp", () => {
      const opts = {ucp: true, unicode: true};

      const assertMatches = (cases) => {
        for (const [source, subject, expected] of cases) {
          assert.deepEqual(
            match(source, subject, opts),
            expected,
            `${source} on ${subject}`,
          );
        }
      };

      const withData = (data, fun) => {
        const defaultData = ERTS.regexUnicode;

        try {
          ERTS.regexUnicode = data;
          fun();
        } finally {
          ERTS.regexUnicode = defaultData;
        }
      };

      it("reads them by Unicode, in a class too", () => {
        assertMatches([
          ["\\w+", "—éa", {start: 1, end: 3}],
          ["\\W", "é—", {start: 1, end: 2}],
          ["[\\d]", "é٣", {start: 1, end: 2}],
          ["[[:alpha:]]", "٣é", {start: 1, end: 2}],
          ["[[:^alpha:]]", "é٣", {start: 1, end: 2}],
          ["[[:blank:]]", "é\u2003", {start: 1, end: 2}],
        ]);
      });

      it("reads the characters around \\b and \\B by Unicode", () => {
        assertMatches([
          ["\\bé", "aé é", {start: 3, end: 4}],
          ["a\\B", "a—aé", {start: 2, end: 3}],
          ["[[:<:]]é", "aé é", {start: 3, end: 4}],
          ["\\Ba", "a𝒜a", {start: 3, end: 4}],
          ["a\\B𝒜", "a𝒜", {start: 0, end: 3}],
          ["𝒜\\b", "𝒜a𝒜😀", {start: 3, end: 5}],
        ]);
      });

      it("takes the whole character before \\b and the byte after it inside a character", () => {
        assertMatches([
          // The bytes of é are 0xC3 and 0xA9, and U+00A9 is no letter
          ["\\C\\b", "é", {start: 0, end: 0.25}],
          // The bytes of ê are 0xC3 and 0xAA, and U+00AA is a letter
          ["\\C\\B", "ê", {start: 0, end: 0.25}],
          ["\\C\\b", "😀", null],
        ]);
      });

      it("reads bytes as Latin-1 characters without unicode", () => {
        assert.deepEqual(match("\\w", "×é", {ucp: true}), {start: 1, end: 2});
        assert.isNull(match("\\bé", "aé", {ucp: true}));
      });

      it("reads them by Unicode with the UCP start verb", () => {
        assert.deepEqual(match("(*UCP)\\w", "é", {unicode: true}), {
          start: 0,
          end: 1,
        });
      });

      it("goes by the server's data, also when it loads after a match", () => {
        const cases = (expected) => [
          ["\\w", "\u088f", expected],
          ["[[:alpha:]]", "\u088f", expected],
          ["\\b\u088f", "\u088f", expected],
        ];

        const isLetter = {start: 0, end: 1};

        // The browser can know the letter already, so here the data says that it's none
        withData(buildRegexUnicode([[0x88f, 0x88f, []]]), () =>
          assertMatches(cases(null)),
        );

        withData(buildRegexUnicode([NEW_LETTER]), () =>
          assertMatches(cases(isLetter)),
        );
      });

      it("needs the data only for non-ASCII text", () => {
        // The parser needs the data too, so it runs before the data is gone
        const wordAst = RegexParser.parse("\\w", opts);
        const classAst = RegexParser.parse("[\\s[:punct:]]", opts);
        const boundaryAst = RegexParser.parse("\\ba", opts);

        withData(null, () => {
          assert.equal(RegexInterpreter.match(wordAst, "-a", opts).start, 1);
          assert.equal(RegexInterpreter.match(classAst, "a!", opts).start, 1);
          assert.equal(
            RegexInterpreter.match(boundaryAst, "-a", opts).start,
            1,
          );

          assert.throws(
            () => RegexInterpreter.match(wordAst, "é", opts),
            "is not loaded",
          );
        });
      });

      it("keeps the ones that an ASCII option letter names ASCII", () => {
        assertMatches([
          ["(?a)\\w", "é", null],
          ["(?aD)\\d", "٣", null],
          ["(?aD)\\w", "٣", {start: 0, end: 1}],
          ["(?aP)[[:alpha:]\\d]", "é٣", {start: 1, end: 2}],
          ["(?a)(?-aW)\\w", "é", {start: 0, end: 1}],
          ["(?aW)a\\b", "aé", {start: 0, end: 1}],
          ["(?aD)a\\b", "aé", null],
          // Only the \\b of [[:<:]] stays ASCII, not its lookaround
          ["(?aW)a[[:<:]]é", "aé", {start: 0, end: 2}],
        ]);

        // As without ucp, a caseless upper class is alpha then
        assert.deepEqual(
          match("(?aP)[[:upper:]]", "a", {...opts, caseless: true}),
          {start: 0, end: 1},
        );
      });

      it("scopes the ASCII option letters like the other options", () => {
        assertMatches([
          ["(?a:\\w)\\w", "aé", {start: 0, end: 2}],
          ["(?a:a\\b)é\\b", "aéé", null],
          ["(?:(?a)x|\\w)", "é", null],
          ["(?:(?a)x)?\\w", "é", {start: 0, end: 1}],
        ]);
      });

      it("calls a group with the ASCII option letters at the group", () => {
        assertMatches([
          ["(?1)(?a)|(\\w)", "é", null],
          ["(?a)(\\w)(?-a)(?1)", "aé", null],
          ["(\\w)(?a)(?1)", "aé", {start: 0, end: 2}],
          ["(?a)(a\\b)(?-a)é(?1)", "aéaé", {start: 0, end: 3}],
        ]);
      });
    });

    describe("lookarounds", () => {
      it("matches positive lookahead without consuming", () => {
        assert.deepEqual(match("a(?=b)", "ab"), {start: 0, end: 1});
      });

      it("keeps captures from positive lookahead", () => {
        assert.deepEqual(matchFull("a(?=(b))", "ab"), {
          start: 0,
          end: 1,
          captures: [null, {start: 1, end: 2}],
        });
      });

      it("matches negative lookahead", () => {
        assert.deepEqual(match("a(?!b)", "ac"), {start: 0, end: 1});
      });

      it("fails negative lookahead when content matches", () => {
        assert.isNull(match("a(?!b)", "ab"));
      });

      it("retains no captures from negative lookahead", () => {
        assert.deepEqual(matchFull("a(?!(x))", "ab"), {
          start: 0,
          end: 1,
          captures: [null, null],
        });
      });

      it("matches positive lookbehind", () => {
        assert.deepEqual(match("(?<=a)b", "ab"), {start: 1, end: 2});
      });

      it("fails positive lookbehind without preceding content", () => {
        assert.isNull(match("(?<=x)b", "ab"));
      });

      it("matches variable-length lookbehind", () => {
        assert.deepEqual(match("(?<=a{1,3})b", "aaab"), {start: 3, end: 4});
      });

      it("matches negative lookbehind", () => {
        assert.deepEqual(match("(?<!a)b", "cb"), {start: 1, end: 2});
      });

      it("fails negative lookbehind when content precedes", () => {
        assert.isNull(match("(?<!a)b", "ab"));
      });

      it("matches negative lookbehind at the subject start", () => {
        assert.deepEqual(match("(?<!a)b", "b"), {start: 0, end: 1});
      });

      it("matches lookahead nested inside lookbehind", () => {
        assert.deepEqual(match("(?<=(?=ab)a)b", "ab"), {start: 1, end: 2});
      });

      it("matches a lookbehind near the subject start", () => {
        assert.deepEqual(match("(?<=a{1,3})b", "ab"), {start: 1, end: 2});
        assert.isNull(match("(?<=a{2})b", "ab"));
        assert.isNull(match("(?<=a{2,3})b", "ab"));
      });

      it("matches a lookbehind longer than 510 characters", () => {
        const subject = `x${"a".repeat(600)}b`;

        assert.deepEqual(match("(?<=xa{600})b", subject), {
          start: 601,
          end: 602,
        });
      });

      it("doesn't try the starts that a lookbehind can't have", () => {
        const manyChars = `${"a".repeat(600)}b`;
        const manyMatches = `${"ab".repeat(20000)}aab`;

        assert.deepEqual(match("(?<=a{100})b", manyChars), {
          start: 600,
          end: 601,
        });

        assert.deepEqual(matchFull("(?<=(a)\\1)b", manyMatches), {
          start: 40002,
          end: 40003,
          captures: [null, {start: 40000, end: 40001}],
        });
      });

      it("goes back by whole characters at each position in unicode mode", () => {
        const opts = {unicode: true};

        assert.deepEqual(match("(?<=.{3})[bc]", "é😀b😀c", opts), {
          start: 6,
          end: 7,
        });

        assert.deepEqual(match("(?<=^😀a.{0,2})b", "😀a😀b", opts), {
          start: 5,
          end: 6,
        });

        assert.deepEqual(match("(?<=bé)c", "😀béc", opts), {start: 4, end: 5});
        assert.isNull(match("(?<=b)b", "aab", opts));
        assert.deepEqual(match("b(?<=ab)", "bcab", opts), {start: 3, end: 4});
      });

      it("tries the branches of a lookbehind in order", () => {
        assert.deepEqual(matchFull("(?<=(a)|(ba))c", "bac"), {
          start: 2,
          end: 3,
          captures: [null, {start: 1, end: 2}, null],
        });

        assert.deepEqual(matchFull("(?<=(ba)|(a))c", "bac"), {
          start: 2,
          end: 3,
          captures: [null, {start: 0, end: 2}, null],
        });
      });

      it("tries the longest length of a lookbehind branch first", () => {
        for (const source of ["(?<=(a|ba))c", "(?<=(b??a))c"]) {
          assert.deepEqual(matchFull(source, "bac"), {
            start: 2,
            end: 3,
            captures: [null, {start: 0, end: 2}],
          });
        }
      });

      it("lets a later (*THEN) go on inside a non-atomic lookahead", () => {
        assert.deepEqual(match("a??(?*a)(*THEN)ab", "aab"), {start: 0, end: 3});
        assert.deepEqual(match("(?:(?*)(*THEN)x)?b", "ab"), {start: 1, end: 2});
      });

      it("backtracks into the starts of a non-atomic lookbehind", () => {
        assert.deepEqual(matchFull("(?<*(b??a))c\\1b", "bacbab"), {
          start: 2,
          end: 6,
          captures: [null, {start: 0, end: 2}],
        });

        assert.deepEqual(matchFull("(?<*(a)|(ba))c\\2", "bacba"), {
          start: 2,
          end: 5,
          captures: [null, null, {start: 0, end: 2}],
        });
      });

      it("skips to the next branch of a lookbehind with (*THEN)", () => {
        for (const source of [
          "(?<=a(*THEN)x|(ba))c",
          "(?<=b?a(*THEN)x|(ba))c",
        ]) {
          assert.deepEqual(matchFull(source, "bac"), {
            start: 2,
            end: 3,
            captures: [null, {start: 0, end: 2}],
          });
        }
      });

      it("applies an option set in a lookbehind branch to the next ones", () => {
        assert.deepEqual(match("(?<=(?i)A|B)c", "bc"), {start: 1, end: 2});
      });

      it("doesn't check where a fixed-length lookbehind ends", () => {
        assert.deepEqual(match("(z)?(?<=(?(1)ab))c", "qqc"), {
          start: 2,
          end: 3,
        });

        assert.isNull(match("(z)?(?<=(?(1)ab))c", "qc"));
      });

      it("matches a lookbehind without lengths forward", () => {
        const source = "(?<=(?(DEFINE)(?<n>(?<=ab))))(?&n)ab";

        assert.deepEqual(match(source, "xab"), {start: 1, end: 3});
      });

      it("goes back by whole characters in unicode mode", () => {
        const opts = {unicode: true};

        assert.deepEqual(match("(?<=.{2})b", "😀😀b", opts), {
          start: 4,
          end: 5,
        });

        assert.isNull(match("(?<=.{3})b", "😀😀b", opts));

        assert.deepEqual(matchFull("(?<=(.{1,2}?))b", "a😀😀b", opts), {
          start: 5,
          end: 6,
          captures: [null, {start: 1, end: 5}],
        });

        assert.deepEqual(matchFull("(?<=(😀|x😀))b", "a😀b", opts), {
          start: 3,
          end: 4,
          captures: [null, {start: 1, end: 3}],
        });
      });

      it("doesn't go back past the check start", () => {
        const opts = {checkStart: 1, startPosition: 3, unicode: true};

        assert.deepEqual(match("(?<=bc)d", "abcd", opts), {start: 3, end: 4});
        assert.isNull(match("(?<=abc)d", "abcd", opts));

        assert.deepEqual(matchFull("(?<=(.{1,3}))d", "abcd", opts), {
          start: 3,
          end: 4,
          captures: [null, {start: 1, end: 3}],
        });
      });

      it("keeps the check start while the search moves on", () => {
        const opts = {checkStart: 1, startPosition: 1, unicode: true};

        assert.deepEqual(matchFull("(?<=(.{2,3}))[de]", "abcde", opts), {
          start: 3,
          end: 4,
          captures: [null, {start: 1, end: 3}],
        });

        assert.deepEqual(match("(?<=.{3})[de]", "abcde", opts), {
          start: 4,
          end: 5,
        });
      });

      it("matches non-atomic lookahead", () => {
        assert.deepEqual(match("(?*a)a", "a"), {start: 0, end: 1});
      });

      it("keeps the captures of a quantified lookaround", () => {
        assert.deepEqual(matchFull("(?=(a))?a", "a"), {
          start: 0,
          end: 1,
          captures: [null, {start: 0, end: 1}],
        });

        assert.deepEqual(matchFull("(?:(?<=(b)))?c", "bc"), {
          start: 1,
          end: 2,
          captures: [null, {start: 0, end: 1}],
        });
      });

      it("matches alpha assertion lookaround", () => {
        assert.deepEqual(match("a(*pla:b)", "ab"), {start: 0, end: 1});
      });
    });

    describe("match start reset", () => {
      it("resets the reported match start with \\K", () => {
        assert.deepEqual(match("a\\Kb", "ab"), {start: 1, end: 2});
      });

      it("discards \\K from an abandoned branch", () => {
        assert.deepEqual(match("a\\Kx|ab", "ab"), {start: 0, end: 2});
      });

      it("keeps \\K applied from inside an option scope", () => {
        assert.deepEqual(match("(?i)a\\Kb", "ab"), {start: 1, end: 2});
      });

      it("discards \\K from an abandoned atomic group", () => {
        assert.deepEqual(match("(?>a\\Kb)c|ab", "ab"), {start: 0, end: 2});
        assert.deepEqual(match("(?:a\\K)++b|ac", "ac"), {start: 0, end: 2});
      });

      it("discards \\K from an abandoned lookaround", () => {
        assert.deepEqual(match("(a\\K){0}(?=(?1))x|ab", "ab"), {
          start: 0,
          end: 2,
        });
        assert.deepEqual(match("(a\\K){0}(?*(?1))x|ab", "ab"), {
          start: 0,
          end: 2,
        });
        assert.deepEqual(match("(a\\K){0}a(?<=(?1))x|ab", "ab"), {
          start: 0,
          end: 2,
        });
      });

      it("keeps \\K run in a positive lookaround", () => {
        assert.deepEqual(match("(a\\K){0}(?=(?1))ab", "ab"), {
          start: 1,
          end: 2,
        });
      });

      it("discards \\K run in a negative lookaround", () => {
        assert.deepEqual(match("(a\\K){0}(?!(?1))x|ab", "ab"), {
          start: 0,
          end: 2,
        });
        assert.deepEqual(match("(a\\K){0}(?!(?!(?1)))ab", "ab"), {
          start: 0,
          end: 2,
        });
      });

      it("discards \\K run in an assertion condition", () => {
        assert.deepEqual(match("(a\\K){0}(?(?=(?1))ab|x)", "ab"), {
          start: 0,
          end: 2,
        });
        assert.deepEqual(match("(a\\K){0}(?(?!(?1))x|ab)", "ab"), {
          start: 0,
          end: 2,
        });
      });

      it("keeps \\K run in a non-atomic lookaround before a later (*ACCEPT)", () => {
        assert.deepEqual(match("(a\\K){0}(?*(?1))ab(*ACCEPT)", "ab"), {
          start: 1,
          end: 2,
        });
        assert.deepEqual(match("(a\\K){0}a(?<*(?1))b(*ACCEPT)", "ab"), {
          start: 1,
          end: 2,
        });
      });

      it("discards \\K run in a group call that a verb fails", () => {
        for (const verb of ["PRUNE", "SKIP", "COMMIT", "THEN"]) {
          assert.deepEqual(
            match(`(a\\K(*${verb})x){0}(?:(?1)|ab)`, "ab"),
            {start: 0, end: 2},
            verb,
          );
        }
      });

      it("discards \\K run in an abandoned group call that (*ACCEPT) ends", () => {
        assert.deepEqual(match("(a\\K(*ACCEPT)){0}(?:(?1)x|ab)", "ab"), {
          start: 0,
          end: 2,
        });
      });

      it("discards \\K run in a lookaround that a verb fails", () => {
        assert.deepEqual(match("(a\\K){0}(?:(?=(?1)(*THEN)x)|ab)", "ab"), {
          start: 0,
          end: 2,
        });
        assert.deepEqual(match("(a\\K){0}(?:(?*(?1)(*THEN)x)|ab)", "ab"), {
          start: 0,
          end: 2,
        });
      });

      it("discards \\K run in a lookaround that (*ACCEPT) ends", () => {
        assert.deepEqual(match("(a\\K){0}(?=(?1)(*ACCEPT))ab", "ab"), {
          start: 0,
          end: 2,
        });
        assert.deepEqual(match("(a\\K){0}(?*(?1)(*ACCEPT))ab", "ab"), {
          start: 0,
          end: 2,
        });
      });
    });

    describe("match limits", () => {
      it("matches within the default limits", () => {
        assert.deepEqual(match("a+b", "aaab"), {start: 0, end: 4});
      });

      it("reports no match when match_limit is exceeded", () => {
        assert.isNull(match("a+b", "aaab", {matchLimit: 2}));
      });

      it("counts steps inside option scopes toward match_limit", () => {
        assert.isNull(match("(?:(?i)ab)+$", "ab".repeat(30), {matchLimit: 31}));
      });

      it("reports no match when match_limit_recursion is exceeded", () => {
        assert.isNull(match("a+b", "aaab", {matchLimitRecursion: 2}));
      });

      it("names the exceeded match_limit when errors are reported", () => {
        assert.deepEqual(
          matchFull("a+b", "aaab", {matchLimit: 2, reportErrors: true}),
          {limitError: "match_limit"},
        );
      });

      it("names the exceeded match_limit_recursion when errors are reported", () => {
        assert.deepEqual(
          matchFull("a+b", "aaab", {
            matchLimitRecursion: 2,
            reportErrors: true,
          }),
          {limitError: "match_limit_recursion"},
        );
      });

      it("reports no match on runaway recursion when errors are reported", () => {
        assert.isNull(matchFull("(?R)", "a", {reportErrors: true}));
      });

      it("reports no match on runaway recursion after a consumed character when errors are reported", () => {
        assert.isNull(matchFull("a?(?R)", "a", {reportErrors: true}));
      });

      it("reports no match on runaway recursion between two groups when errors are reported", () => {
        assert.isNull(
          matchFull("(a?(?2))(b?(?1))", "ab", {reportErrors: true}),
        );
      });

      it("counts no step at the starts before the first newline where no match can begin", () => {
        const limitOpts = {
          firstline: true,
          matchLimit: 0,
          reportErrors: true,
        };

        const run = (source, subject, opts = {}) =>
          RegexInterpreter.match(RegexParser.parse(source), subject, {
            ...limitOpts,
            ...opts,
          });

        assert.isNull(run("b+a", "aa\nc"));

        // The first newline is always tried, except in anchored matching
        assert.deepEqual(run("a", "b\na"), {limitError: "match_limit"});

        assert.isNull(run("a", "\na", {anchored: true}));
      });

      it("caps the limit with the LIMIT_MATCH start verb", () => {
        assert.isNull(match("(*LIMIT_MATCH=2)a+b", "aaab"));
      });

      it("caps the recursion limit with the obsolete LIMIT_RECURSION verb", () => {
        assert.isNull(match("(*LIMIT_RECURSION=2)a+b", "aaab"));
      });

      it("reports no match on runaway recursion", () => {
        assert.isNull(match("(?R)", "a"));
      });

      it("counts the steps of each start position on its own", () => {
        assert.deepEqual(match("b", "aaaaab", {matchLimit: 2}), {
          start: 5,
          end: 6,
        });
      });

      it("finds a match after the starts where none can begin", () => {
        for (const [source, subject, opts, start, end] of [
          ["a", "eeba", {}, 3, 4],
          ["\\na", "x\r\n\r\na", {newline: "crlf"}, 4, 6],
          ["[^a]b|\\nb", "\r\n\nb", {newline: "crlf"}, 2, 4],
          ["b", "é😀ab", {unicode: true}, 4, 5],
          ["(?i)k", "é\u212a", {unicode: true}, 1, 2],
          ["(?:(?i)A|C)", "ec", {}, 1, 2],
          ["(?<=b)a(*COMMIT)c", "aabac", {}, 3, 5],
          ["(?=.c)(?>x|a)", "xeac", {}, 2, 3],
          ["(-?)\\d", "e-1", {}, 1, 3],
          ["\\bfoo", "xfoo foo", {}, 5, 8],
          ["\\Gb", "ab", {startPosition: 1}, 1, 2],
          ["(?m)^b", "a\nb", {}, 2, 3],
          ["[ß\\D]a", "1-a", {}, 1, 3],
          ["(?=a|(?i)a)[aA]b", "eab", {}, 1, 3],
        ]) {
          assert.deepEqual(
            match(source, subject, {...opts, matchLimit: 100}),
            {start, end},
            source,
          );

          assert.deepEqual(match(source, subject, opts), {start, end}, source);
        }
      });

      it("counts no steps at the starts where no match can begin", () => {
        for (const source of [
          "\\ba",
          "\\Ka",
          "(?<=e)a",
          "(?>a)",
          "(?|a|c)",
          "(?i:A)",
          "(?:(?i)A|C)",
          "x{0}a",
          "\\Ga",
        ]) {
          assert.isNull(
            matchFull(source, "eb", {matchLimit: 0, reportErrors: true}),
            source,
          );
        }

        for (const [source, subject] of [
          ["(?:(?i)A|C)", "ec"],
          ["\\Ga", "ab"],
          ["$", "eb"],
          ["(*FAIL)", "eb"],
          ["(?<=x)+\\d", "ae"],
        ]) {
          assert.deepEqual(
            matchFull(source, subject, {matchLimit: 0, reportErrors: true}),
            {limitError: "match_limit"},
            source,
          );
        }
      });

      it("counts no steps at the starts where no extended class can match", () => {
        for (const [source, subject, isTried, opts] of [
          ["(?[ [a-f] - [b] ])", "b", false, {}],
          ["(?[ [a-f] - [b] ])", "b", false, {unicode: true}],
          ["(?[ [a-f] - [b] ])", "a", true, {}],
          ["(?[ [a-f] - [b] ])", "", false, {}],
          ["(?[ [\\d] ])", "x", false, {}],
          ["(?[ [\\d] ])", "x", true, {ucp: true}],
        ]) {
          assert.deepEqual(
            matchFull(source, subject, {
              matchLimit: 0,
              reportErrors: true,
              ...opts,
            }),
            isTried ? {limitError: "match_limit"} : null,
            `${source} on "${subject}"`,
          );
        }
      });

      // It takes several seconds when each lookahead searches the rest of the row
      it("checks each start quickly when many lookaheads are in a row", () => {
        const source = "(?=)".repeat(800) + "[ab]";

        assert.isNull(match(source, "c".repeat(1_000), {matchLimit: 2_000}));
      });

      it("counts steps with ucp only at the starts that PCRE2 tries", () => {
        const isTried = (source, subject, opts) =>
          matchFull(source, subject, {
            matchLimit: 0,
            reportErrors: true,
            ucp: true,
            ...opts,
          }) !== null;

        for (const unicode of [false, true]) {
          for (const [source, expected] of [
            ["[ab]", false],
            ["(?i)[ks]", false],
            ["[[:blank:]]", false],
            ["[[:ascii:]]", true],
            ["[\\h\\v]", false],
            ["(?a)\\w", false],
            ["(?a)[\\w]", false],
            ["(?aP)[[:alpha:]]", false],
            ["(?aT)[[:digit:]]", false],
            ["\\w", true],
            ["[\\w]", true],
            ["[[:alpha:]]", true],
            ["[^!]", true],
          ]) {
            assert.equal(isTried(source, "!", {unicode}), expected, source);
          }
        }

        // The Kelvin sign is a case variant of k
        for (const source of ["(?i)k", "(?i)[k]"]) {
          assert.isTrue(isTried(source, "\xff"), source);
        }

        assert.isFalse(isTried("(?i)[ks]", "\xff"));
      });

      // The lowest limits that PCRE2 matches with, and the matched text when it isn't the
      // whole subject
      for (const [
        source,
        subject,
        matchLimit,
        matchLimitRecursion,
        matched = subject,
      ] of [
        ["a{3}b", "aaab", 2, 2],
        ["a++b", "aaab", 2, 2],
        ["a+b", "aaab", 3, 3],
        ["a+?b", "aaab", 5, 3],
        ["[a]*b", "aaab", 3, 3],
        ["[a-c]*b", "aaab", 4, 3],
        ["(a)*b", "aaab", 10, 10],
        ["(a)*?b", "aaab", 9, 6],
        ["(a)\\1*b", "aaab", 4, 4],
        ["(a)\\1?b", "aab", 4, 4],
        ["(a)\\1{0,2}?b", "aaab", 6, 4],
        ["(a)\\1*+b", "aaab", 3, 3],
        ["(a)\\1{2}b", "aaab", 3, 3],
        ["(c?)\\1*b", "b", 3, 3],
        ["(c)?\\1*b", "b", 4, 4],
        ["(?:ab|a)*b", "aaab", 12, 8],
        ["(?:ab|a)*b(*THEN)", "aaab", 18, 10],
        ["(?>a+)b", "aaab", 4, 4],
        ["x|y|ab", "ab", 4, 2],
        ["(*UTF)x|y|ab", "ab", 4, 2],
        ["(?=ab)a", "ab", 3, 3, "a"],
        ["(?!b)a", "ab", 3, 3, "a"],
        ["(?<=a)b", "ab", 3, 3, "b"],
        ["(?<=a?)b", "ab", 5, 5, "b"],
        ["(a)(?1)b", "aab", 4, 4],
        ["(?(?=a)a|b)", "ab", 3, 3, "a"],
        ["(?(?!a)b|ab)", "ab", 3, 3],
        ["(?(?!b)ab|b)", "ab", 3, 3],
        ["(?(?!x|a)b|ab)", "ab", 4, 3],
        ["(?(?<!(a?))a|b)", "b", 5, 5],
        ["(?(?!(a)(*ACCEPT))b|ab)", "ab", 4, 4],
        ["(?(?!a)cd|ab)++$", "ababcd", 10, 4],
        ["a(*PRUNE)(*MARK:x)b", "ab", 4, 4],
        ["(?:ab)++$", "ababab", 6, 3],
        ["(ab)++$", "ababab", 6, 3],
        ["(?:ab)*+$", "ababab", 6, 3],
        ["(?:ab|cd)++$", "abcdab", 8, 3],
        ["(?(?=a)ab|cd)++$", "ababcd", 10, 4],
        ["(?:ab){2,}+$", "ababab", 6, 4],
        ["(a)(?1){2,}+$", "aaa", 7, 7],
        ["(?(DEFINE)(a)){2,}+(?1)", "a", 3, 3],
        ["(?(VERSION>=99.0)a)?+b", "b", 2, 2],
        ["(?:ab){0,40}+$", "ababab", 7, 7],
        ["(?:ab)?+ab", "abab", 4, 4],
        ["(?:ab){0}+ab", "ab", 2, 2],
        ["(?=a)+a", "a", 5, 5],
        ["(?=a){2,}a", "a", 6, 6],
        ["(?!b){3,}a", "a", 7, 4],
      ]) {
        it(`needs the same limits as PCRE2 for ${source}`, () => {
          const limitError = (opts) =>
            matchFull(source, subject, {...opts, reportErrors: true})
              ?.limitError;

          const {start, end} = match(source, subject, {
            matchLimit,
            matchLimitRecursion,
          });

          assert.equal(subject.slice(start, end), matched);

          assert.equal(limitError({matchLimit: matchLimit - 1}), "match_limit");

          assert.equal(
            limitError({matchLimitRecursion: matchLimitRecursion - 1}),
            "match_limit_recursion",
          );
        });
      }

      // A repeat passes over the positions without the character that has to follow it,
      // and still counts the steps that PCRE2 takes there. Each row has the lowest limits
      // that PCRE2 ends without an error with, then the match.
      for (const [
        description,
        source,
        subject,
        opts,
        matchLimit,
        matchLimitRecursion,
        end,
        captures = [null],
      ] of [
        ["a greedy repeat", "\\w*b", "abaa", {}, 6, 3, 2],
        ["a lazy repeat", "\\w*?b", "aaab", {}, 6, 3, 4],
        ["an ungreedy repeat", "\\w*b", "aaab", {ungreedy: true}, 6, 3, 4],
        ["a limited greedy repeat", "\\w{1,3}b|aa", "aaaab", {}, 5, 3, 2],
        ["a limited lazy repeat", "\\w{1,3}?b|aa", "aaaab", {}, 6, 3, 2],
        ["a greedy repeat to the end", "\\w*b|a", "aaa", {}, 6, 3, 1],
        ["a lazy repeat to the end", "\\w*?b|a", "aaa", {}, 7, 3, 1],
        ["surrogate pairs", ".*b", "a😀ba", {unicode: true}, 5, 3, 4],
        ["lazy surrogate pairs", ".*?b", "é😀b", {unicode: true}, 5, 3, 4],
        ["a greedy \\C", "\\C*b", "é😀ba", {unicode: true}, 5, 3, 4],
        ["a lazy \\C", "\\C*?b", "é😀b", {unicode: true}, 5, 3, 4],
        ["a \\C in a character", "\\C\\C*?b", "é😀b", {unicode: true}, 5, 3, 4],
        ["a dot in a character", "\\C.*?b", "é😀b", {unicode: true}, 5, 3, 4],
        ["firstline", "\\w*b|a", "aa\nb", {firstline: true}, 5, 3, 1],
        [
          "a capture before a repeat that fails",
          "(a)\\w*?b|(a)",
          "aaa",
          {},
          8,
          4,
          1,
          [null, null, {start: 0, end: 1}],
        ],
        [
          "a capture of an earlier round",
          "(?:(a)\\w*b)+",
          "abaaba",
          {},
          8,
          6,
          5,
          [null, {start: 0, end: 1}],
        ],
      ]) {
        it(`counts the steps of passed over positions for ${description}`, () => {
          const run = (limits) =>
            matchFull(source, subject, {
              ...opts,
              ...limits,
              reportErrors: true,
            });

          const expected = {start: 0, end, captures};

          assert.deepEqual(run({}), expected);
          assert.deepEqual(run({matchLimit, matchLimitRecursion}), expected);

          assert.deepEqual(run({matchLimit: matchLimit - 1}), {
            limitError: "match_limit",
          });

          assert.deepEqual(
            run({matchLimitRecursion: matchLimitRecursion - 1}),
            {limitError: "match_limit_recursion"},
          );
        });
      }
    });

    describe("long texts", () => {
      const rounds = 100_000;
      const letters = "a".repeat(rounds);
      const flags = {ucp: true, unicode: true};

      const lastRound = {start: rounds - 1, end: rounds};

      for (const [description, source, subject, start, end, captures, opts] of [
        ["a repeated group", "(?:\\w|-)+", letters, 0, rounds, [null], flags],
        [
          "a repeated capturing group",
          "(a|c)*b",
          letters + "b",
          0,
          rounds + 1,
          [null, lastRound],
          flags,
        ],
        [
          "a repeated group with repeats in it",
          "^(\\w+\\s?)+$",
          "ab ".repeat(rounds),
          0,
          3 * rounds,
          [null, {start: 3 * rounds - 3, end: 3 * rounds}],
          flags,
        ],
        [
          "a repeated group in a group that calls itself",
          "(\\((?:[^()]|(?1))*\\))",
          "(" + letters + ")",
          0,
          rounds + 2,
          [null, {start: 0, end: rounds + 2}],
        ],
        [
          "deeply nested calls",
          "(\\((?:[^()]++|(?1))*+\\))",
          "(".repeat(rounds) + ")".repeat(rounds),
          0,
          2 * rounds,
          [null, {start: 0, end: 2 * rounds}],
        ],
        [
          "deep recursion of the whole pattern",
          "a(?R)?b",
          "a".repeat(50_000) + "b".repeat(50_000),
          0,
          100_000,
          [null],
        ],
        [
          "a lazy group repeat",
          "(a|c)*?b",
          letters + "b",
          0,
          rounds + 1,
          [null, lastRound],
        ],
        [
          "a possessive group repeat",
          "(a|c)*+b",
          letters + "b",
          0,
          rounds + 1,
          [null, lastRound],
        ],
        [
          "a group repeat in a lookahead",
          "(?=(a|c)*b)a",
          letters + "b",
          0,
          1,
          [null, lastRound],
        ],
        [
          "a group repeat in an atomic group",
          "(?>(a|c)*)b",
          letters + "b",
          0,
          rounds + 1,
          [null, lastRound],
        ],
        [
          "a repeated match start reset",
          "(?:a\\Kb)+$",
          "ab".repeat(50_000),
          99_999,
          100_000,
          [null],
        ],
      ]) {
        it(`matches ${description}`, () => {
          assert.deepEqual(
            matchFull(source, subject, {...opts, reportErrors: true}),
            {start, end, captures},
          );
        }).timeout(10_000);
      }

      // At two match frames a round, a repeat that isn't possessive exceeds the
      // default match_limit here
      it("matches a possessive group repeat with millions of rounds", () => {
        const end = 12_000_000;

        assert.deepEqual(
          matchFull("(ab)++$", "ab".repeat(end / 2), {reportErrors: true}),
          {start: 0, end, captures: [null, {start: end - 2, end}]},
        );
      }).timeout(30_000);

      it("needs the same limits as PCRE2", () => {
        const matchWith = (matchLimit, matchLimitRecursion) =>
          matchFull("(a|c)*b", letters + "b", {
            ...flags,
            matchLimit,
            matchLimitRecursion,
            reportErrors: true,
          });

        assert.deepEqual(matchWith(200_005, 200_004), {
          start: 0,
          end: rounds + 1,
          captures: [null, lastRound],
        });

        assert.deepEqual(matchWith(200_004, 200_004), {
          limitError: "match_limit",
        });

        assert.deepEqual(matchWith(200_005, 200_003), {
          limitError: "match_limit_recursion",
        });
      }).timeout(10_000);
    });

    describe("rejected empty matches", () => {
      it("rejects an empty match everywhere with (*NOTEMPTY)", () => {
        assert.isNull(match("(*NOTEMPTY)a*", "b"));
        assert.deepEqual(match("(*NOTEMPTY)a*", "ba"), {start: 1, end: 2});
      });

      it("goes on to a longer match at the same position with (*NOTEMPTY)", () => {
        assert.deepEqual(match("(*NOTEMPTY)|a", "a"), {start: 0, end: 1});
      });

      it("rejects an empty match only at the start position with (*NOTEMPTY_ATSTART)", () => {
        const source = "(*NOTEMPTY_ATSTART)b*";

        assert.deepEqual(match(source, "aa"), {start: 1, end: 1});

        assert.deepEqual(match(source, "aaa", {startPosition: 1}), {
          start: 2,
          end: 2,
        });
      });

      it("allows an empty match that \\K moves off the start position with (*NOTEMPTY_ATSTART)", () => {
        assert.deepEqual(match("(*NOTEMPTY_ATSTART)a\\K", "aa"), {
          start: 1,
          end: 1,
        });
      });

      it("backtracks from a rejected (*ACCEPT)", () => {
        const opts = {anchored: true};

        assert.deepEqual(
          match("(*ACCEPT)a|b", "b", {...opts, notempty: true}),
          {start: 0, end: 1},
        );

        assert.deepEqual(
          match("(*ACCEPT)a|b", "b", {...opts, notemptyAtStart: true}),
          {start: 0, end: 1},
        );

        assert.deepEqual(match("(*NOTEMPTY)(*ACCEPT)a|b", "b", opts), {
          start: 0,
          end: 1,
        });
      });

      it("drops the captures of a rejected (*ACCEPT)", () => {
        assert.deepEqual(
          matchFull("((*ACCEPT))|a(b)", "ab", {anchored: true, notempty: true}),
          {start: 0, end: 2, captures: [null, null, {start: 1, end: 2}]},
        );
      });

      it("drops the \\K start of a rejected (*ACCEPT)", () => {
        assert.deepEqual(
          match("a\\K(*ACCEPT)|ab", "ab", {anchored: true, notempty: true}),
          {start: 0, end: 2},
        );
      });
    });

    describe("captures with verbs", () => {
      it("captures only the groups open at an (*ACCEPT)", () => {
        assert.deepEqual(matchFull("(?1)(*ACCEPT)(a)", "aa"), {
          start: 0,
          end: 1,
          captures: [null, null],
        });

        assert.deepEqual(matchFull("(?1)x(a(*ACCEPT))", "axa"), {
          start: 0,
          end: 3,
          captures: [null, {start: 2, end: 3}],
        });
      });

      it("captures the last round of a group that (*ACCEPT) ends", () => {
        assert.deepEqual(matchFull("(a|b(*ACCEPT)c)+", "ab"), {
          start: 0,
          end: 2,
          captures: [null, {start: 1, end: 2}],
        });
      });

      it("doesn't capture the groups around an assertion that (*ACCEPT) ends", () => {
        assert.deepEqual(matchFull("(?:(a|b(?=(*ACCEPT))\\1))+", "aba"), {
          start: 0,
          end: 3,
          captures: [null, {start: 1, end: 3}],
        });

        for (const assertion of ["(?=(*ACCEPT))", "(*napla:(*ACCEPT))"]) {
          assert.deepEqual(matchFull(`(a${assertion}\\1)|a`, "aa"), {
            start: 0,
            end: 1,
            captures: [null, null],
          });
        }
      });

      it("doesn't capture the open groups when (*ACCEPT) runs in a call", () => {
        assert.isNull(match("(?(DEFINE)((?=(a(*ACCEPT)b))\\2))(?1)", "aa"));
      });

      it("keeps the captures of a call in which (*ACCEPT) ends an assertion", () => {
        assert.deepEqual(matchFull("(?=(?1))a|x(?=((a)(*ACCEPT)b))", "ab"), {
          start: 0,
          end: 1,
          captures: [null, null, {start: 0, end: 1}],
        });
      });

      it("keeps the captures when (*ACCEPT) ends a finished assertion once more", () => {
        assert.deepEqual(matchFull("(?=(?=a)(?:\\2(b)|(a))(*ACCEPT))", "ab"), {
          start: 0,
          end: 0,
          captures: [null, {start: 1, end: 2}, {start: 0, end: 1}],
        });
      });

      it("drops the captures of an assertion that a verb made fail", () => {
        for (const source of [
          "(?=(a)(*PRUNE)b)?\\1",
          "(?(?=(a)(*PRUNE)b)x|\\1)",
          "(?:(?=(a)(*THEN)b)|a)\\1",
          "(?=(a)(*PRUNE)b)?(?(1)a|b)",
        ]) {
          assert.isNull(match(source, "aa"), source);
        }
      });
    });

    it("raises on an unsupported node at the end of the subject", () => {
      const ast = {
        type: "scriptRun",
        content: {type: "literal", codePoint: 97},
      };

      assert.throws(
        () => RegexInterpreter.match(ast, ""),
        HologramInterpreterError,
        "Function :re.run/3 is not yet ported for the scriptRun part of a pattern.",
      );
    });

    describe("named (*SKIP)", () => {
      it("tries the start again without the (*SKIP) when it has no mark", () => {
        assertMatches([
          ["A(*SKIP:A)B|AC", "AC", [0, 2]],
          ["a(*SKIP:x)b|a(*SKIP:x)c|ad", "ad", [0, 2]],
          ["$(*SKIP:x)a|$", "b", [1, 1]],
        ]);
      });

      it("ignores the ones that ran before the one without its mark too", () => {
        assertMatches([
          ["(*:x)a(*SKIP:x)(*SKIP:y)b|ac", "ac", [0, 2]],
          ["a(*:x)a(*SKIP:y)(*SKIP:x)b|a+", "aac", [1, 2]],
          ["(*SKIP:y)b|a(*:x)a(*SKIP:x)c|a+", "aad", [1, 2]],
        ]);
      });

      it("skips to its mark", () => {
        assertMatches([
          ["a(*:x)a(*SKIP:x)b|a+", "aac", [1, 2]],
          ["a(*:x)(?>a(*SKIP:x)b)|a+", "aac", [1, 2]],
          ["(*:x)a(*SKIP:x)b|ac", "ac", null],
        ]);
      });

      it("compares the names up to a NUL", () => {
        assertMatches([
          ["a(*:x\0y)a(*SKIP:x\0z)b|a+", "aac", [1, 2]],
          ["a(*:x)a(*SKIP:x\0z)b|a+", "aac", [1, 2]],
          ["a(*:x\0y)a(*SKIP:x)b|a+", "aac", [1, 2]],
        ]);
      });

      it("finds a mark outside the assertion it's in", () => {
        assertMatches([
          ["a(*:x)(?=a(*SKIP:x)b)|a+", "aac", [1, 2]],
          ["(?:a(*:x)(?!a(*SKIP:x)b)|a+)c", "aac", [1, 3]],
        ]);
      });

      it("ends at the assertion that its mark is in", () => {
        assertMatches([
          ["(?!a(*:x)(?=a(*SKIP:x)b))a+", "aac", [0, 2]],
          ["(?(?=a(*:x)(?=a(*SKIP:x)b))a+|a)", "aac", [0, 1]],
        ]);
      });

      it("ignores all that ran before when the start is tried again", () => {
        assertMatches([["((*SKIP:x)c|b){0}a(*SKIP:y)(?1)", "ab", [0, 2]]]);
      });

      it("counts no step for an ignored one", () => {
        assertMatches([
          [
            "(*LIMIT_MATCH=3)a(*SKIP:x)b|ac",
            "ac",
            [0, 2],
            {no_start_optimize: true},
          ],
        ]);
      });

      it("tries the start again when it's in an assertion", () => {
        assertMatches([
          ["(?=a?(*SKIP:x)b|a)a", "a", [0, 1]],
          ["(?(?=a?(*SKIP:x)b|a)a|c)", "a", [0, 1]],
          ["(?!a(*SKIP:x)b)a", "ac", [0, 1]],
        ]);
      });

      it("finds no mark in an atomic group that has ended", () => {
        assertMatches([["(?>a(*:x))a(*SKIP:x)b|aac", "aac", [0, 3]]]);
      });

      it("finds no mark in the name of another verb", () => {
        assertMatches([
          ["a(*PRUNE:x)a(*SKIP:x)b|a+", "aac", null],
          ["a(*THEN:x)a(*SKIP:x)b|a+", "aac", [0, 2]],
        ]);
      });

      it("fails only the call it's in", () => {
        assertMatches([
          ["(a(*SKIP:x)b){0}(?:(?1)|ac)", "ac", [0, 2]],
          ["(a(*SKIP:x)b){0}(*:x)(?:(?1)|ac)", "ac", [0, 2]],
          ["(a(*:x)a(*SKIP:x)b){0}(?:(?1)|aac)", "aac", [0, 3]],
        ]);
      });

      it("goes on ignoring as many after a (*SKIP) to another start", () => {
        const source = "a(*SKIP:x)b|a(*SKIP)c|c(*:x)d(*SKIP:x)z|cd";

        assertMatches([
          [source.replace("|a(*SKIP)c", "|a(*SKIP)e"), "acd", [1, 3]],
          // A start that PCRE2 passes over doesn't change that, but one that fails does
          [source, "a-cd", [2, 4], {matchLimit: 1000}],
          [source, "a-cd", null, {no_start_optimize: true}],
        ]);
      });

      it("goes on ignoring as many past the starts that PCRE2 passes over", () => {
        const source = "[\\t-\\f](*SKIP:x)z|[\\t-\\f]b";
        const subject = "a\r\nc\r\nb";
        const opts = {newline: "crlf"};

        assertMatches([
          [source, subject, [5, 7], opts],
          [source, subject, null, {...opts, no_start_optimize: true}],
        ]);
      });

      it("ignores none at the start after one that fails", () => {
        assertMatches([["a(*SKIP:x)b|c(*:x)d(*SKIP:x)z|cd", "acd", null]]);
      });

      it("tries no start again in anchored matching", () => {
        assertMatches([
          ["a?(*SKIP:x)a", "a", null, {anchored: true}],
          ["a(*SKIP:x)b|ac", "ac", null, {anchored: true}],
        ]);
      });

      it("tries no start at a newline again with firstline", () => {
        assertMatches([
          ["\\n(*SKIP:x)b|\\nc", "a\nc", null, {firstline: true}],
          ["a(*SKIP:x)b|ac", "ac\n", [0, 2], {firstline: true}],
        ]);
      });

      it("tries the start position again between CR and LF", () => {
        const source = "[^a](*SKIP:x)b|[^a]c";
        const opts = {newline: "crlf", startPosition: 1};

        assertMatches([[source, "\r\nc", [1, 3], opts]]);
      });
    });

    describe("verbs in assertions", () => {
      const verbs = ["(*COMMIT)", "(*PRUNE)", "(*SKIP)"];

      it("lets all but (*THEN) go on through a positive assertion", () => {
        for (const verb of verbs) {
          // With (*COMMIT) the search ends, with the others it goes on at the next start
          const later = verb === "(*COMMIT)" ? null : [1, 2];

          assertMatches([
            [`(?=a${verb}b|a)a`, "ac", null],
            [`(?*a${verb}b|a)a`, "ac", null],
            [`(?:(?=a${verb}b)|a)c|c`, "ac", later],
            [`(?=(?=a${verb}b)|a)a|c`, "ac", later],
            [`(?<=a${verb}b|a)c|c`, "aac", null],
          ]);
        }
      });

      it("skips to the position of a (*SKIP) in a positive assertion", () => {
        assertMatches([
          ["(?=aa(*SKIP)b)a|a", "aaac", [2, 3]],
          ["(?=aa(*PRUNE)b)a|a", "aaac", [2, 3]],
        ]);
      });

      it("succeeds in a negative assertion at once", () => {
        for (const verb of verbs) {
          assertMatches([
            [`(?!a${verb}b|a)ac`, "ac", [0, 2]],
            [`(?!(?=a${verb}b)|a)ac`, "ac", [0, 2]],
            [`(?!(?*a${verb}b)|a)ac`, "ac", [0, 2]],
            [`(?<!a${verb}b|a)c`, "aac", [2, 3]],
            [`(?<!(?<=a${verb}b)|a)c`, "aac", [2, 3]],
          ]);
        }
      });

      it("makes a condition false at once", () => {
        for (const verb of verbs) {
          assertMatches([
            [`(?(?=a${verb}b|a)ab|ac)`, "ac", [0, 2]],
            [`(?(?=(?=a${verb}b)|a)ab|ac)`, "ac", [0, 2]],
            [`(?(?!a${verb}b|a)ac|ab)`, "ac", [0, 2]],
            [`(?(?!(?=a${verb}b)|a)ac|ab)`, "ac", [0, 2]],
            [`(?(?<=a${verb}b|a)x|c)`, "aac", [2, 3]],
            [`(?(?<!a${verb}b|a)c|x)`, "aac", [2, 3]],
          ]);
        }
      });

      it("tries the next branch of an assertion with (*THEN)", () => {
        assertMatches([
          ["(?=a(*THEN)b|a)ac", "ac", [0, 2]],
          ["(?!a(*THEN)b|a)ac", "ac", null],
          ["(?!a(*THEN)b|b)ac", "ac", [0, 2]],
          ["(?!(?=a(*THEN)b)|a)ac", "ac", null],
          ["(?(?=a(*THEN)b|a)ac|x)", "ac", [0, 2]],
          ["(?(?!a(*THEN)b|a)x|ac)", "ac", [0, 2]],
          ["(?(?=(?=a(*THEN)b)|a)ac|x)", "ac", [0, 2]],
        ]);
      });

      it("ends a later (*THEN) at a positive assertion that has matched", () => {
        assertMatches([
          ["a+(?=)(*THEN)ab|x", "aab", [0, 3]],
          ["a+(?=a|b)(*THEN)ab|x", "aab", [0, 3]],
          ["a+(?<=a)(*THEN)ab|x", "aab", [0, 3]],
          ["a+(?*a|b)(*THEN)ab|x", "aab", [0, 3]],
        ]);
      });

      it("lets a later (*THEN) go on through other assertions", () => {
        assertMatches([
          ["a+(?=(*ACCEPT))(*THEN)ab|x", "aab", null],
          ["a+(*napla:(*ACCEPT))(*THEN)ab|x", "aab", null],
          ["a+(?!c)(*THEN)ab|x", "aab", null],
          ["a+(?(?=a|b)(*THEN)ab|x)|x", "aab", null],
        ]);
      });

      it("lets a later verb other than (*THEN) go on through an assertion", () => {
        assertMatches([
          ["a+(?=a|b)(*COMMIT)ab|b", "aab", null],
          ["a+(?=a|b)(*PRUNE)ab|b", "aab", [2, 3]],
          ["(?*a(*:x))a(*SKIP:x)b|a+", "aac", null],
        ]);
      });
    });

    describe("starts passed over with verbs", () => {
      it("passes over the starts without the first character", () => {
        assertMatches([
          ["(*COMMIT)a", "ba", [1, 2]],
          ["(*COMMIT)(?i)a", "bA", [1, 2]],
          ["(*COMMIT)a(?:b|c){0}", "ba", [1, 2]],
          ["(*COMMIT)(?:(?m))a", "ba", [1, 2]],
        ]);
      });

      it("knows the first character also with an item after it that it can't tell the start of", () => {
        assertMatches([
          ["(*COMMIT)a+(?!b)++", "ba", [1, 2]],
          ["(*COMMIT)(?!c){2}+a", "ba", [1, 2]],
          ["(*COMMIT)a(?!(?i))?", "ba", [1, 2]],
          ["(*COMMIT)a(?(DEFINE)x){2}", "ba", [1, 2]],
          ["(*COMMIT)a(?(VERSION>=10)b)", "cab", [1, 3]],
        ]);
      });

      it("knows the first character when an (*ACCEPT) comes after it", () => {
        assertMatches([
          ["a(*ACCEPT)??(*COMMIT:x)b", "cab", [1, 3]],
          ["(*COMMIT)a(*ACCEPT)", "ba", [1, 2]],
          ["(*ACCEPT)??(*COMMIT)a", "ba", null],
          ["(*COMMIT:x)a|(*ACCEPT)??b", "cb", null],
        ]);
      });

      it("tries the starts when the first character isn't known", () => {
        assertMatches([
          ["(*COMMIT)[ab]c", "xbc", null],
          ["(*COMMIT)a|b", "xb", null],
        ]);
      });

      it("passes over the starts without the character of a lookahead", () => {
        assertMatches([
          ["(*COMMIT:x)(?=a)\\w", "ba", [1, 2]],
          ["(?=(*COMMIT:x)a)\\w", "ba", [1, 2]],
          ["(?=(*COMMIT:x)(?:c(?=a))+)", "bca", [1, 1]],
          ["(?=b*a+|(*napla:a?(?0)|^)?)a|b", "cab", [1, 2]],
        ]);
      });

      it("looks for a lookahead in a repeated group that can't match nothing", () => {
        assertMatches([
          ["(*COMMIT:x)(?:(?=a)\\w)+", "ba", [1, 2]],
          ["(*COMMIT:x)((?=a)\\w)+", "ba", [1, 2]],
          ["(*COMMIT:x)(?:(?=a)\\d|(?=a)){1}", "1a", [1, 1]],
          ["(*COMMIT:x)(?:(?=a)\\d|(?=a))+", "1a", null],
        ]);
      });

      it("uses the character of a lookahead also with an unrelated repeated group", () => {
        assertMatches([
          ["(*COMMIT:x)(?=a)\\w(?:(?=c)d?)*", "ba", [1, 2]],
          ["(*COMMIT:x)(?=a)\\w+(?:(?=\\d)\\d)*", "1ab", [1, 3]],
        ]);
      });

      it("passes over what PCRE2 doesn't look at before a lookahead", () => {
        assertMatches([
          ["(*COMMIT:x)(?!c)(?=a)\\w", "ba", [1, 2]],
          ["(*COMMIT:x)(?<!c){2}(?=a)\\w", "ba", [1, 2]],
          ["(*COMMIT:x)(?(DEFINE)x){2}(?=a)\\w", "ba", [1, 2]],
          // It puts a possessive repeat in an atomic group
          ["(*COMMIT:x)(?<!c){2}+(?=a)\\w", "ba", null],
        ]);
      });

      it("doesn't know a caseless character above U+007F of a lookahead", () => {
        assertMatches([
          ["(*COMMIT:x)(?=\u00e9)[^a]", "b\u00e9", [1, 2]],
          ["(*COMMIT:x)(?i)(?=\u00e9)[^a]", "b\u00e9", null],
        ]);
      });

      it("tries the starts when the character of a lookahead is also the needed one", () => {
        assertMatches([["(*COMMIT:x)(?=a)\\wa", "baa", null]]);
      });

      it("tries the starts when the character of a lookahead was needed in the first branch", () => {
        assertMatches([
          ["(*COMMIT:x)(?=a)a|(?=a)b", "ba", null],
          ["(*UTF)(*COMMIT:x)(?=a)a|(?=a)b", "ba", null],
          ["(*COMMIT:x)(?=ab)\\w|(?=a)\\w", "cab", [1, 2]],
          // After an (*ACCEPT) PCRE2 forgets it
          ["(*COMMIT:x)(?=a)a|(?=a)b(*ACCEPT)", "ba", [1, 2]],
        ]);
      });

      it("tries the starts when a lookahead asks for a NUL and no character is needed", () => {
        assertMatches([["(*COMMIT:x)(?=\\x00)\\w?", "b\0", null]]);
      });

      it("passes over a negated lookahead with an option setting that changes an option", () => {
        assertMatches([
          ["(?<=(*COMMIT)c)(?!(?x))?a?b", "bcab", [2, 4]],
          ["(?<=(*COMMIT)c)(?:(?!(?x))b|a)", "zzca", [3, 4]],
          ["(?<=(*COMMIT)c)(?:(?!(?x))b|a)", "zzca", null, {extended: true}],
        ]);
      });

      it("looks into a lookahead before a negated one that is empty", () => {
        assertMatches([
          ["(?<=(*COMMIT)c)(?:(?=[bd])(?!)\\w|a)", "zzca", [3, 4]],
          ["(?<=(*COMMIT)c)(?:(?=[bd])(?!z)\\w|a)", "zzca", null],
        ]);
      });

      it("passes over the repeats of a negated lookaround or a lookbehind that have to match", () => {
        assertMatches([
          ["(?<=(*COMMIT)c)(?!z){2}a?b", "bcab", [2, 4]],
          ["(?<=(*COMMIT)c)(?<!z){2}+a?b", "bcab", [2, 4]],
          ["(?<=(*COMMIT)c)(?<=c){2}a?b", "bcab", [2, 4]],
        ]);
      });

      it("looks into an optional negated lookahead like into a group", () => {
        assertMatches([
          ["(?<=(*COMMIT)c)(?!z)?a?a", "bbca", [3, 4]],
          ["(?<=(*COMMIT)c)(?!b)?a?a", "bbca", null],
          ["(?<=(*COMMIT)c)(?!^)?a?a", "bcab", [2, 3]],
        ]);
      });

      it("looks into an optional lookahead like into a group", () => {
        assertMatches([
          ["(?<=(*COMMIT)c)(?=a)*a?b", "bcab", [2, 4]],
          ["(?<=(*COMMIT)c)(?=a)?a?b", "bcab", [2, 4]],
          ["(?<=(*COMMIT)c)(?=a)?+a?b", "bcab", [2, 4]],
          ["(?<=(*COMMIT)c)(?=a){0,3}a?b", "bcab", [2, 4]],
          ["(?<=(*COMMIT)c)(?=a)?a?b", "acbb", [2, 3]],
          ["(?<=(*COMMIT)c)(?=a)*a?b", "acbb", [2, 3]],
        ]);
      });

      it("looks into a repeated lookahead that has to match", () => {
        assertMatches([
          ["(?<=(*COMMIT)c)(?=[ad])+\\w", "bcab", [2, 3]],
          ["(?<=(*COMMIT)c)(?=[ad]){1,3}\\w", "bcab", [2, 3]],
          ["(?<=(*COMMIT)c)(?=[ad]){2}+\\w", "bcab", [2, 3]],
        ]);
      });

      it("passes over a lookahead repeated a fixed number of times like over a single one", () => {
        assertMatches([
          ["(?<=(*COMMIT)c)(?=[a ])\\s", "xac ", [3, 4]],
          ["(?<=(*COMMIT)c)(?=[a ]){2}\\s", "xac ", [3, 4]],
          ["(?<=(*COMMIT)c)(?=[a ])\\s+", "xac ", null],
          ["(?<=(*COMMIT)c)(?=[a ]){2}\\s+", "xac ", null],
          // It puts a possessive repeat in an atomic group
          ["(?<=(*COMMIT)c)(?=[a ]){2}+\\s", "xac ", null],
          ["(?<=(*COMMIT)c)(?=z){0}[ab]", "bcab", [2, 3]],
        ]);
      });

      it("looks into an optional lookbehind only when every branch has no characters", () => {
        assertMatches([
          ["(?<=(*COMMIT)c)(?<=(?i))?a?b", "bcab", [2, 4]],
          ["(?<=(*COMMIT)c)(?<=\\b|)?a?b", "bcab", [2, 4]],
          ["(?<=(*COMMIT)c)(?<!(?i))*a?b", "bcab", [2, 4]],
          ["(?<=(*COMMIT)c)(?<=\\b|a)?a?b", "bcab", null],
        ]);
      });

      it("looks into an optional conditional when its condition is an assertion", () => {
        assertMatches([
          ["(?<=(*COMMIT)c)(?(?=b)\\d)?a?b", "bcab", [2, 4]],
          ["(?<=(*COMMIT)c)(?(?=b)\\d)*?a?b", "bcab", [2, 4]],
          ["(?<=(*COMMIT)c)(?(?<=b)\\d)?[a\n]", "bcab", [2, 3]],
          ["(?<=(*COMMIT)c)(?(?!b)\\d)?+[a\n]", "bcab", [2, 3]],
          ["(?<=(*COMMIT)c)(?(?=\\d)\\d|e)*[a\n]", "bcab", [2, 3]],
        ]);
      });

      it("tries the starts when a conditional that PCRE2 doesn't look into comes first", () => {
        assertMatches([
          ["(?<=(*COMMIT)c)(?(?=\\d)\\d)[a\n]", "bcab", null],
          ["(?<=(*COMMIT)c)(?(?=\\d)\\d){0,2}[a\n]", "bcab", null],
          ["(?<=(*COMMIT)c)(?(?=\\d)\\d)*+[a\n]", "bcab", null],
          ["(x)?(?<=(*COMMIT)c)(?(1)\\d)?a?b", "bcab", null],
        ]);
      });

      it("counts the groups in an optional conditional", () => {
        const source = (count) =>
          `(?<=(*COMMIT)c)(?(?=\\b)${"(?:\\b)".repeat(count)}\\d)?a?b`;

        assertMatches([
          [source(900), "bcab", [2, 4]],
          [source(1_000), "bcab", null],
        ]);
      });

      it("tries the starts when an optional lookbehind comes first", () => {
        assertMatches([["(?<=(*COMMIT)c|b)(?<!z)?+(?:a|b)", "bcab", null]]);
      });

      it("tells the starts also with an item after them that it can't tell the start of", () => {
        assertMatches([
          ["(?<=(*COMMIT)c)[ab](?=b)++", "bcab", [2, 3]],
          ["(?=(*COMMIT)a|b)\\w(?<!z)?+", " a1b", [1, 2]],
          ["(?<=(*COMMIT)c)[ab](?(DEFINE)x){2}", "bcab", [2, 3]],
          ["(?<=(*COMMIT)c)[ab](?(VERSION>=10)b)", "bcab", [2, 4]],
        ]);
      });

      it("tries the starts when a condition that never holds comes first, also repeated zero times", () => {
        assertMatches([
          ["(?<=(*COMMIT)c)(?(DEFINE)x){0}[ab]", "bcab", null],
          ["(?<=(*COMMIT)c)(?(VERSION>=99)b){0}[ab]", "bcab", null],
        ]);
      });

      it("looks into a lookahead before a possessive repeat of a lookaround", () => {
        assertMatches([
          ["(?<=(*COMMIT)z)(?=[bd])(?<!q){2}\\w", "aazb", null],
          ["(?<=(*COMMIT)z)(?=[bd])(?<!q){2}+\\w", "aazb", [3, 4]],
        ]);
      });

      it("tries every start without start optimizations", () => {
        assertMatches([["(*NO_START_OPT)(*COMMIT)a", "ba", null]]);
        assert.isNull(match("(*COMMIT)a", "ba", {no_start_optimize: true}));
      });

      it("tries only the first start when PCRE2 anchors the pattern", () => {
        assertMatches([["^a?(*SKIP:x)a", "a", null]]);
        assert.isNull(match(".*?(*THEN)b", "ab", {dotall: true}));
      });

      it("tries only the first start and the ones after a newline when every branch starts with ^ or .*", () => {
        assertMatches([
          [".*?(*THEN)b", "ab", null],
          [".*?(*THEN)b", "a\nab", null],
          [".*?(*THEN)b", "a\nb", [2, 3]],
          [".*?(*THEN)b|^c", "ab", null],
          [".*?(*THEN)b|c", "ab", [1, 2]],
          [".*?(*PRUNE)b", "ab", [1, 2]],
          ["(*NO_START_OPT).*?(*THEN)b", "ab", [1, 2]],
        ]);

        assert.isNull(match(".*?(*THEN)b", "cab", {startPosition: 1}));

        const {start} = match(".*?(*THEN)b", "ab\nb", {startPosition: 1});
        assert.equal(start, 1);
      });

      it("doesn't take a pattern with an (*ACCEPT) for one that PCRE2 knows no first character of", () => {
        const opts = {multiline: true};

        assertMatches([
          ["(?=^)(*COMMIT)b(*ACCEPT)", "a\nc\nb", [4, 5], opts],
          ["(*COMMIT:x)(?=^)b(*ACCEPT)", "a\nb", [2, 3], opts],
          ["^(*COMMIT)b(*ACCEPT)", "a\nb", null, opts],
        ]);
      });

      it("keeps what it knows about the starts with the pattern's data", () => {
        const ast = RegexParser.parse("(*COMMIT:x)(?=a)\\w", {});
        const patternData = RegexInterpreter.buildPatternData(ast);

        const startOf = (subject, opts) =>
          RegexInterpreter.match(ast, subject, {patternData, ...opts})?.start ??
          null;

        assert.equal(startOf("ba"), 1);

        const {knownStarts} = patternData;
        assert.isNotNull(knownStarts);

        assert.equal(startOf("aba", {startPosition: 1}), 2);
        assert.isNull(startOf("ba", {anchored: true}));
        assert.equal(startOf("ba", {notbol: true, noteol: true}), 1);
        assert.isNull(startOf("b\na", {firstline: true}));
        assert.equal(startOf("ba"), 1);

        assert.strictEqual(patternData.knownStarts, knownStarts);
      });

      it("reads the newline type to find the starts after a newline", () => {
        const cases = [
          ["any", "a\u2028b", 2],
          ["any", "a\r\nb", 3],
          ["anycrlf", "a\rb", 2],
          ["anycrlf", "a\u2028b", null],
          ["cr", "a\rb", 2],
          ["cr", "a\nb", null],
          ["crlf", "a\r\nb", 3],
          ["crlf", "a\nb", null],
          ["nul", "a\0b", 2],
          ["nul", "a\nb", null],
        ];

        for (const [newline, subject, expected] of cases) {
          const result = match(".*?(*THEN)b", subject, {newline});

          assert.equal(result?.start ?? null, expected, newline);
        }
      });

      it("doesn't start between the CR and LF of a pair when every branch starts with .*", () => {
        assert.isNull(match(".*?(*THEN)\\nb", "a\r\nb", {newline: "any"}));
      });

      it("tries the first newline with firstline, and the end of the text", () => {
        const {start} = match(".*?(*THEN)\\nb", "aa\nb", {firstline: true});
        assert.equal(start, 2);

        assertMatches([[".*?(*THEN)$", "ab", [2, 2]]]);
      });
    });

    describe("(*ACCEPT) written in an assertion and called from elsewhere", () => {
      it("ends the assertion around the call", () => {
        assertMatches([
          ["(?=(?1)c)a|x(?=((*ACCEPT)b))", "ab", [0, 1]],
          ["(?!(?1)c)a|x(?=((*ACCEPT)b))", "ab", null],
          ["(?<=(?1)a)b|x(?=((*ACCEPT)b))", "cb", [1, 2]],
          ["(*napla:(?1)c)a|x(?=((*ACCEPT)b))", "ab", [0, 1]],
          ["(?=(?1)c)a|x(?<=((*ACCEPT)b))", "ab", [0, 1]],
          ["(?=(?1)c)a|x(?(?=((*ACCEPT)b))c)", "ab", [0, 1]],
        ]);
      });

      it("decides a condition around the call", () => {
        assertMatches([
          ["(?(?=(?1)c)a|b)|x(?=((*ACCEPT)b))", "ab", [0, 1]],
          ["(?(?!(?1)c)a|b)|x(?=((*ACCEPT)b))", "ab", [1, 2]],
        ]);
      });

      it("returns internalError when no assertion can end", () => {
        for (const source of [
          "(?=(a(*ACCEPT)b))(?1)",
          // Finished negative assertions and conditions
          "(?!b)a(?1)|x(?=((*ACCEPT)b))",
          "(?(?=a)a(?1))|x(?=((*ACCEPT)b))",
          // An assertion in a finished atomic group
          "(?>(?=a)a)(?1)|x(?=((*ACCEPT)b))",
        ]) {
          assert.deepEqual(
            matchFull(source, "ab"),
            {internalError: true},
            source,
          );
        }
      });

      it("drops the \\K start when it ends a finished assertion once more", () => {
        assertMatches([
          [
            "(a\\K){0}(?=(?1))(?:\\3(b)|(a))(?(2)|(?4))|x(?=((*ACCEPT)b))",
            "ab",
            [0, 2],
          ],
        ]);
      });

      it("goes on at the depth of the finished assertion that it ends once more", () => {
        const source = "(?=(?=a)(?:\\2(b)|(a))(*ACCEPT))a";

        const matchWith = (matchLimitRecursion) =>
          matchFull(source, "ab", {matchLimitRecursion, reportErrors: true});

        assert.deepEqual(matchWith(4), {limitError: "match_limit_recursion"});
        assert.equal(matchWith(5).end, 1);
      });

      it("counts the text up to the verb as looked at", () => {
        // Otherwise the second call of group 1 would be a recursion loop
        assertMatches([
          ["((?(2)a|()(?=(?3))(?1))){0}(?1)|x(?=(a(*ACCEPT)b))", "ab", [0, 1]],
        ]);
      });

      it("ends the call when it's written outside of assertions", () => {
        assertMatches([["(?=(?1)c)a|x((*ACCEPT)b)", "ab", null]]);
      });
    });

    describe("branches with (*THEN)", () => {
      it("tries the next branch of the group the verb is in", () => {
        assertMatches([
          ["a(*THEN)b|ac", "ac", [0, 2]],
          ["(*UTF)a(*THEN)b|ac", "ac", [0, 2]],
          ["(?:a+(*THEN)b|aac)", "aac", [0, 3]],
          ["(?i:a(*THEN)b|A)c", "ac", [0, 2]],
          ["(?:(?:a|ab)(*THEN)c|abc)", "abc", [0, 3]],
        ]);
      });

      it("goes on through a group that has ended before the verb", () => {
        assertMatches([
          ["(?:a|ab)(*THEN)c|x", "abc", null],
          ["(a|ab)(*THEN)c|x", "abc", null],
          ["(*UTF)(a|ab)(*THEN)c|x", "abc", null],
          ["(?i:a|ab)(*THEN)c|x", "abc", null],
          ["a+(?>b||c)(*THEN)ab|x", "aab", null],
          ["(?=(?:a|ab)(*THEN)c|x)abc", "abc", null],
        ]);
      });

      it("goes on through a conditional", () => {
        assertMatches([
          ["(?(?=a)a(*THEN)b|a)|ac", "ac", [0, 2]],
          ["(?:(?(?=a)a(*THEN)b|x)|ac)", "ac", [0, 2]],
          ["(?(?=a)(?:a|ab)(*THEN)c|b)", "abc", [1, 2]],
          ["(?(?=a)(?:a|ab)|b)(*THEN)c|x", "abc", [1, 3]],
        ]);
      });

      it("tells the branches of a branch reset group apart", () => {
        assertMatches([
          ["(?|a(*THEN)b|(a))c|ac", "ac", [0, 2]],
          ["(?|(a)|(ab))(*THEN)c|x", "abc", null],
          ["(?|(?:a|ab)(*THEN)c|(ab))", "abc", [0, 2]],
        ]);
      });

      it("tells the copies of a repeated group apart", () => {
        assertMatches([
          ["(?:(*THEN)(?:a|ab)){2}c|x", "abac", null],
          ["(?:(*THEN)(?:a|ab)){1,3}c|x", "ababac", null],
          ["(?:(*THEN)(?:a|ab)){0,3}c|x", "ababac", null],
          ["(?:(*THEN)(?:a|ab)){1,3}?c|x", "ababac", [4, 6]],
          ["(?:(*THEN)(?:a|ab)){2,}?c|x", "ababac", null],
          ["(?:x|(*THEN)a){2}b|aac", "aac", [0, 3]],
        ]);
      });

      it("lets all rounds of the copy that loops share their branches", () => {
        assertMatches([
          ["(?:(*THEN)(?:a|ab))+?c|x", "ababac", [0, 6]],
          ["(?:(*THEN)a+?(?:a|b))+?c|x", "aaac", [0, 4]],
        ]);
      });

      it("tells the copies of nested repeats apart", () => {
        assertMatches([
          ["(?:(?:(*THEN)(?:a|ab)){2}c){2}d|x", "aacabacd", null],
          ["(?:(?:(*THEN)(?:a|ab)){2}c){2}d|x", "aacaabcd", [0, 8]],
        ]);
      });

      it("ends at the branches of a possessive repeat", () => {
        assertMatches([
          ["(?:x|a(*THEN)b|a)++c", "aac", [0, 3]],
          ["(?:(?:a|ab)(*THEN)c|x)++", "abc", null],
          ["((?:a|ab)(*THEN)c|x)++", "abc", null],
        ]);
      });

      it("ends at the last branch of an atomic group that has finished", () => {
        assertMatches([
          ["(?:(*THEN)a+?(?>a|b))+?c|x", "aaac", [0, 4]],
          // The verb of the second copy is behind the group of the first one
          ["(?:(*THEN)a+?(?>a|b)){1,2}?c|x", "aaac", [1, 4]],
          // A single branch never ends it
          ["(?:(*THEN)a+?(?>a))+?c|x", "aaac", [1, 4]],
        ]);
      });

      it("fails a call that the verb goes out of", () => {
        assertMatches([
          ["(a(*THEN)b){0}(?:(?1)|a)c", "ac", [0, 2]],
          ["((?:a|ab)(*THEN)c|x){0}(?1)", "abc", null],
          ["((?:a|ab)(*THEN)c|abd){0}(?1)", "abd", [0, 3]],
          ["((*THEN)(?:a|ab)){0}(?1)(?1)c|abac", "abac", [0, 4]],
        ]);
      });

      it("ends at the call that the verb runs in", () => {
        assertMatches([["(?1)?ab(?(DEFINE)(a(*THEN)c))", "ab", [0, 2]]]);
      });

      it("tells the open last copy of a possessive repeat from the earlier ones", () => {
        assertMatches([["(?:a(*THEN)(?:b|ba)){2,}+", "abaab", null]]);
      });

      it("calls the first copy of a repeated group", () => {
        assertMatches([
          ["(?:((*THEN)(?:a|ab)(?1)?)){2}c|x", "aabac", null],
          ["((?:(*THEN)(?:a|ab)){2}){0}(?1){2}c|x", "abaabac", null],
          ["(?:((*THEN)(?:a|aa))b?(?1)){2,}?c|x", "aaabaac", null],
          ["(?:((*THEN)b?(?:b|a))(?1)){2,}?c|x", "aaabaac", [1, 7]],
        ]);
      });

      it("ends at the branches of a called group only in that call", () => {
        assertMatches([
          ["(a(*THEN)b|a){0}(?1)c", "ac", [0, 2]],
          ["(a|ab){0}(?1)(*THEN)c|x", "abc", null],
          // The verb is in front of the group
          ["(?1)(*THEN)c(a|ab){0}|x", "abc", null],
          ["(?:(?1)(*THEN)c|ab)(a|ab){0}", "abc", [0, 2]],
          // A group inside the called one isn't the called one
          ["(?1)(*THEN)c((?:a|ab)){0}|x", "abc", [0, 3]],
        ]);
      });

      it("ends at the branches of the pattern in a call of the whole pattern", () => {
        for (const start of ["", "(*UTF)"]) {
          assertMatches([
            [`${start}(?:x|a(?R)?(*THEN)b)|ac`, "aabb", [0, 4]],
            [`${start}^b(?R)(*THEN)c|(?!^)a|(?!^)ab`, "babc", [1, 2]],
          ]);
        }
      });
    });

    it("goes on to the next newline after a (*SKIP) past one with firstline", () => {
      const source = "a\\na(*SKIP)b|c";

      assert.deepEqual(match(source, "a\na c\nc", {firstline: true}), {
        start: 4,
        end: 5,
      });

      assert.isNull(match(source, "a\na\nc", {firstline: true}));
    });

    it("ends at a newline that a (*SKIP) goes into with firstline", () => {
      const opts = {firstline: true, newline: "any", unicode: true};

      // The second byte of "Å" is the one of NEL
      assert.isNull(match("a\\C(*SKIP)x|b", "aÅb", opts));
    });

    describe("needed character", () => {
      // With this limit any search ends in an error
      const opts = {matchLimit: 1, reportErrors: true};
      const error = {limitError: "match_limit"};

      it("doesn't search a subject without the character", () => {
        assert.isNull(match("\\w+@", "aaaa", opts));
        assert.isNull(match("\\w+😀", "aaaa", {...opts, unicode: true}));
        assert.deepEqual(matchFull("\\w+@", "aa@", opts), error);

        assert.deepEqual(
          matchFull("\\w+@", "aaaa", {...opts, no_start_optimize: true}),
          error,
        );
      });

      it("looks for the character only from the start position on", () => {
        assert.isNull(match("\\w+@", "aa@aaa", {...opts, startPosition: 3}));

        assert.deepEqual(
          matchFull("\\w+@", "aa@aaa", {...opts, startPosition: 1}),
          error,
        );
      });

      it("stops the search after the last such character", () => {
        const matchAll = (subject, matchLimit) =>
          match("(?:b|\\w+)@1", subject, {matchLimit, reportErrors: true});

        // The starts after the @ would exceed the limit
        assert.isNull(matchAll("!@" + "ab".repeat(50), 4));
      });

      it("looks for every case variant with a caseless character", () => {
        const caseless = {caseless: true, unicode: true};

        assert.isNull(match("a+k", "aaaa", {...opts, ...caseless}));
        assert.deepEqual(match("a+k", "aaK", caseless), {start: 0, end: 3});
        assert.deepEqual(match("a+k", "aa\u212a", caseless), {
          start: 0,
          end: 3,
        });
        assert.deepEqual(match("a+(?i)s", "aaſ"), {start: 0, end: 3});
        assert.isNull(match("a+k", "aaK", {...opts, unicode: true}));
      });

      it("finds a character that is matched before the reported start", () => {
        assert.deepEqual(match("a+b\\K", "aab"), {start: 3, end: 3});
      });

      it("fails fast in a long subject", () => {
        const flags = {ucp: true, unicode: true};

        assert.isNull(match("\\w+@", "a".repeat(50_000), flags));
        assert.isNull(match(".*b", "a".repeat(50_000), flags));
      });
    });

    describe("repeats in a loop", () => {
      const letters = "a".repeat(20_000);
      const unicode = {unicode: true};

      for (const [source, subject, start, end, opts] of [
        ["a*b", letters + "b", 0, 20_001],
        ["a*?b", letters + "b", 0, 20_001],
        ["a*+b", letters + "b", 0, 20_001],
        ["a{20000}b", letters + "b", 0, 20_001],
        ["a{600}b", letters + "b", 19_400, 20_001],
        [".*b\\K$", letters + "b", 20_001, 20_001],
        ["[a-c]*c", letters + "c", 0, 20_001],
        [".*\\X", letters, 0, 20_000],
        ["\\X*b", letters + "b", 0, 20_001],
        ["\\R*b", "\r\n".repeat(10_000) + "b", 0, 20_001],
        ["\\C*b", letters + "b", 0, 20_001],
        ["\\w+@\\w+", letters + "@" + letters, 0, 40_001, unicode],
        ["😀*b", "😀".repeat(10_000) + "b", 0, 20_001, unicode],
        ["^(\\w+) (?1)$", letters + " " + letters, 0, 40_001],
        ["(a)\\1*b", letters + "b", 0, 20_001],
        ["(a)\\1*?b", letters + "b", 0, 20_001],
        ["(a)\\1*+b", letters + "b", 0, 20_001],
      ]) {
        it(`matches ${source}`, () => {
          assert.deepEqual(match(source, subject, opts), {start, end});
        }).timeout(10_000);
      }

      it("gives back whole characters", () => {
        assert.deepEqual(match("😀*😀b", "😀😀b", unicode), {start: 0, end: 5});
      });

      it("gives back whole clusters", () => {
        assert.deepEqual(match("\\X*e", "e\u0301e\u0301e"), {
          start: 0,
          end: 5,
        });

        assert.isNull(match("^\\X*\\x{301}", "e\u0301e\u0301", unicode));
      });

      it("gives back joined characters together, like PCRE2", () => {
        assert.deepEqual(match("\\X*\\X", "🇫🇷🇩🇪", unicode), {
          start: 0,
          end: 4,
        });

        assert.isNull(match("^\\X*🇩", "🇫🇷🇩🇪", unicode));
        assert.isNull(match("^\\X*👦", "a\u200d👦", unicode));

        assert.deepEqual(match("^\\X*त", "क्त", unicode), {start: 0, end: 3});
      });

      it("gives back a CRLF cluster whole", () => {
        assert.deepEqual(match("\\X*\\X", "a\r\n"), {start: 0, end: 3});
        assert.isNull(match("^\\X*\\n", "a\r\n"));
      });

      it("gives back repeats of a backreference one by one", () => {
        assert.deepEqual(match("(ab)\\1*abc", "abababc"), {start: 0, end: 7});

        // The Kelvin sign takes another number of bytes than k
        assert.deepEqual(
          match("(k)\\1*\\x{212a}k", "kk\u212ak", {
            caseless: true,
            unicode: true,
          }),
          {start: 0, end: 4},
        );
      });

      it("repeats a backreference to an unset or empty group", () => {
        assert.deepEqual(match("(c)?\\1*b", "b"), {start: 0, end: 1});
        assert.isNull(match("(c)?\\1+b", "b"));
        assert.deepEqual(match("(c?)\\1+b", "b"), {start: 0, end: 1});
      });

      it("gives back CRLF pairs whole", () => {
        assert.deepEqual(match("\\R*\\r", "\r\n\r\n"), {start: 0, end: 3});
        assert.isNull(match("^\\R*\\n", "\r\n\r\n"));
      });

      it("stays within the bounds of the repeat", () => {
        assert.deepEqual(match("a{1,2}", "aaa"), {start: 0, end: 2});
        assert.deepEqual(match("a{1,2}?a", "aaa"), {start: 0, end: 2});
        assert.isNull(match("^a{1,2}?b", "aaab"));
        assert.isNull(match("a{4,}", "aaa"));
      });
    });

    describe("newline handling", () => {
      it("excludes the newline from dot", () => {
        assert.isNull(match(".", "\n"));
      });

      it("matches newline with dot in dotall mode", () => {
        assert.deepEqual(match(".", "\n", {dotall: true}), {start: 0, end: 1});
      });

      it("matches a lone CR or LF with dot under the crlf convention", () => {
        const opts = {newline: "crlf"};

        assert.deepEqual(match(".", "\r", opts), {start: 0, end: 1});
        assert.deepEqual(match(".*", "\ra\n", opts), {start: 0, end: 3});
      });

      it("excludes a CR before an LF from dot under the crlf convention", () => {
        const opts = {newline: "crlf"};

        assert.deepEqual(match("a.*", "ab\r\nc", opts), {start: 0, end: 2});

        assert.deepEqual(match("a.*", "ab\r\nc", {...opts, dotall: true}), {
          start: 0,
          end: 5,
        });
      });

      it("excludes a CR before an LF from \\N under the crlf convention", () => {
        assert.deepEqual(
          match("a\\N+", "ab\r\nc", {dotall: true, newline: "crlf"}),
          {start: 0, end: 2},
        );
      });

      it("matches a CR before an LF with dot under the lf convention", () => {
        assert.deepEqual(match("a.*", "ab\r\nc"), {start: 0, end: 3});
      });

      it("excludes the convention newline from \\N regardless of dotall", () => {
        assert.isNull(match("\\N", "\n", {dotall: true}));
      });

      it("matches multiline ^ after a lone CR under anycrlf", () => {
        assert.deepEqual(
          match("^b", "a\rb", {multiline: true, newline: "anycrlf"}),
          {start: 2, end: 3},
        );
      });

      it("matches multiline ^ between CR and LF under anycrlf", () => {
        assert.deepEqual(
          match("\\r^\\nb", "a\r\nb", {multiline: true, newline: "anycrlf"}),
          {start: 1, end: 4},
        );
      });

      it("does not match multiline ^ between CR and LF under crlf", () => {
        assert.isNull(
          match("\\r^\\nb", "a\r\nb", {multiline: true, newline: "crlf"}),
        );
      });

      it("matches multiline ^ after a CRLF pair under crlf", () => {
        assert.deepEqual(
          match("^b", "a\r\nb", {multiline: true, newline: "crlf"}),
          {start: 3, end: 4},
        );
      });

      it("does not match multiline ^ after a newline at the subject end", () => {
        assert.isNull(match("\\n^", "a\n", {multiline: true}));

        assert.isNull(
          match("\\n^", "a\r\n", {multiline: true, newline: "crlf"}),
        );
      });

      it("matches multiline ^ in an empty subject", () => {
        assert.deepEqual(match("^", "", {multiline: true}), {start: 0, end: 0});
      });

      it("does not start a match between CR and LF", () => {
        assert.isNull(match("[^a]b", "a\r\nb", {newline: "crlf"}));
        assert.isNull(match("(*CRLF)[^a]b", "a\r\nb"));
      });

      it("starts a match between CR and LF at the start position", () => {
        assert.deepEqual(
          match("[^a]b", "a\r\nb", {newline: "crlf", startPosition: 2}),
          {start: 2, end: 4},
        );
      });

      it("starts a match between CR and LF for an explicit newline", () => {
        assert.deepEqual(match("[^a]b|\\n", "a\r\nb", {newline: "crlf"}), {
          start: 2,
          end: 4,
        });
      });

      it("does not start a match between CR and LF after a skip", () => {
        assert.isNull(
          match("[\\x0b-\\x20](*SKIP)x|[^a]b", "a\r\nb", {newline: "crlf"}),
        );
      });

      it("does not start at the LF of a CRLF after a skip when a match can start with LF but not with CR", () => {
        const opts = {newline: "crlf"};
        const source = "x\\C(*SKIP)z|[\\x09-\\x0c]y";

        assert.isNull(match(source, "x\r\ny", opts));

        // It does after a start that just fails
        assert.deepEqual(match(source, "a\r\ny", opts), {start: 2, end: 4});
        assert.deepEqual(match(source, "x\n\ny", opts), {start: 2, end: 4});
      });

      it("does not try the LF of a CRLF again after a named skip without its mark", () => {
        const source = "[\\x09-\\x0b](*SKIP:x)z|[\\x09-\\x0b]x";

        assert.isNull(match(source, "\r\nx", {newline: "anycrlf"}));

        // The start position can be there
        assert.deepEqual(
          match(source, "\r\nx", {newline: "anycrlf", startPosition: 1}),
          {start: 1, end: 3},
        );
      });

      it("matches multiline $ between CR and LF under anycrlf", () => {
        assert.deepEqual(
          match("\\r$", "a\r\nb", {multiline: true, newline: "anycrlf"}),
          {start: 1, end: 2},
        );
      });

      it("does not match multiline $ between CR and LF under crlf", () => {
        assert.isNull(
          match("\\r$", "a\r\nb", {multiline: true, newline: "crlf"}),
        );
      });

      it("matches \\Z before a final CRLF pair", () => {
        assert.deepEqual(match("a\\Z", "a\r\n", {newline: "crlf"}), {
          start: 0,
          end: 1,
        });
      });

      it("matches CRLF pair with \\R", () => {
        assert.deepEqual(match("\\R", "\r\n"), {start: 0, end: 2});
      });

      it("does not give back the CRLF pair matched by \\R", () => {
        assert.isNull(match("\\R\\n", "\r\n"));
      });

      it("excludes vertical tab from \\R with bsr_anycrlf", () => {
        assert.isNull(match("\\R", "\x0b", {bsr_anycrlf: true}));
      });

      it("matches vertical tab with \\R by default", () => {
        assert.deepEqual(match("\\R", "\x0b"), {start: 0, end: 1});
      });

      it("applies newline convention start verb", () => {
        assert.deepEqual(match("(*CR).", "\n"), {start: 0, end: 1});
      });

      it("matches any single char with \\C", () => {
        assert.deepEqual(match("\\C", "\n"), {start: 0, end: 1});
      });

      it("does not match \\C at the subject end", () => {
        assert.isNull(match("a\\C", "a"));
      });
    });

    // A position inside a character is the character's index plus a quarter per
    // UTF-8 byte. The results were checked against :re.run/2.
    describe("\\C in unicode mode", () => {
      const matchUnicode = (source, subject, opts = {}) =>
        match(source, subject, {unicode: true, ...opts});

      const matchGroups = (source, subject, opts = {}) =>
        matchFull(source, subject, {unicode: true, ...opts}).captures.slice(1);

      it("matches one byte of a character", () => {
        assert.deepEqual(matchUnicode("\\C", "é"), {start: 0, end: 0.25});
        assert.deepEqual(matchUnicode("\\C{2}", "\u2028a"), {
          start: 0,
          end: 0.5,
        });
        assert.deepEqual(matchUnicode("\\C{3}", "😀a"), {start: 0, end: 0.75});
      });

      it("goes on to the next character after the last byte", () => {
        assert.deepEqual(matchUnicode("\\C", "a"), {start: 0, end: 1});
        assert.deepEqual(matchUnicode("\\C\\Ca", "éa"), {start: 0, end: 2});
        assert.deepEqual(matchUnicode("\\C{4}a", "😀a"), {start: 0, end: 3});
      });

      it("matches one byte with the UTF start verb", () => {
        assert.deepEqual(match("(*UTF)\\C", "é"), {start: 0, end: 0.25});
      });

      it("captures single bytes", () => {
        assert.deepEqual(matchGroups("(\\C)(\\C)", "é"), [
          {start: 0, end: 0.25},
          {start: 0.25, end: 1},
        ]);
      });

      it("goes on with the start scan from the next character", () => {
        assert.deepEqual(matchUnicode("a|\\Cb", "éb", {startPosition: 0.25}), {
          start: 0.25,
          end: 2,
        });
        assert.deepEqual(matchUnicode("a", "😀a", {startPosition: 0.25}), {
          start: 2,
          end: 3,
        });
      });

      it("doesn't start inside a character that can't start a match", () => {
        const startPosition = 0.25;

        assert.deepEqual(matchUnicode("\\S\\C", "éab", {startPosition}), {
          start: 1,
          end: 3,
        });

        assert.isNull(matchUnicode("\\S\\C", "€", {startPosition}));

        assert.deepEqual(
          matchUnicode("\\S\\C", "€", {startPosition, no_start_optimize: true}),
          {start: 0.25, end: 1},
        );

        assert.isNull(
          matchUnicode("\\S\\C", "éab", {startPosition, anchored: true}),
        );
      });

      it("doesn't start inside a character after a (*SKIP) to there", () => {
        assert.isNull(matchUnicode("\\S\\C(*SKIP)\\Cb", "€€ab"));

        assert.deepEqual(
          matchUnicode("\\S\\C(*SKIP)\\Cb", "€€ab", {no_start_optimize: true}),
          {start: 1.25, end: 4},
        );
      });

      it("doesn't start with fewer bytes left than a match has characters", () => {
        assert.isNull(matchUnicode("\\S*\\C{2}", "a"));
        assert.isNull(matchUnicode("(aaa|b\\1?)\\C*", "b"));

        assert.deepEqual(matchUnicode("(aaa|b\\1?)\\C*", "bé"), {
          start: 0,
          end: 2,
        });

        assert.deepEqual(
          matchUnicode("(aaa|b\\1?)\\C*", "b", {no_start_optimize: true}),
          {start: 0, end: 1},
        );
      });

      it("counts the bytes left from each start, not from the start of the subject", () => {
        assert.isNull(matchUnicode("(aaa|b\\1?)\\C*", "ééb"));
        assert.isNull(matchUnicode("(aaa|b\\1?)\\C*", "éba"));

        assert.deepEqual(matchUnicode("(aaa|b\\1?)\\C*", "éb😀"), {
          start: 1,
          end: 4,
        });

        assert.deepEqual(matchUnicode("\\C{4}", "€€", {startPosition: 0.5}), {
          start: 0.5,
          end: 2,
        });
      });

      it("matches the rest of the character with items that match everything", () => {
        for (const item of [
          ".",
          "\\N",
          "\\p{Any}",
          "[\\s\\S]",
          "[\\p{Any}]",
          "[^\\P{Any}]",
        ]) {
          assert.deepEqual(
            matchUnicode(`\\C${item}`, "😀a"),
            {start: 0, end: 2},
            item,
          );
        }
      });

      it("matches one byte with a class that leaves out some characters", () => {
        for (const item of [
          "[^\\P{Any}a]",
          "[^a]",
          "[\\x{0}-\\x{fff}\\x{1001}-\\x{10ffff}]",
        ]) {
          assert.deepEqual(
            matchUnicode(`\\C${item}`, "😀b"),
            {start: 0, end: 0.5},
            item,
          );
        }
      });

      it("matches one byte with a class that matches everything through a property", () => {
        assert.deepEqual(matchUnicode("\\C[\\p{L}\\P{L}]", "😀b"), {
          start: 0,
          end: 0.5,
        });
      });

      it("counts what a caseless class matches by folding", () => {
        // U+212A folds to k and U+212B to å, but U+212C folds to nothing
        const opts = {caseless: true};
        const end = "\\x{10ffff}]";

        assert.deepEqual(
          matchUnicode(`\\C[\\x{0}-\\x{2129}\\x{212b}-${end}`, "😀", opts),
          {start: 0, end: 2},
        );
        assert.deepEqual(
          matchUnicode(`\\C[\\x{0}-\\x{2129}\\x{212e}-${end}`, "😀", opts),
          {start: 0, end: 0.5},
        );
      });

      it("takes shorthands and POSIX classes in a class for properties with ucp", () => {
        const opts = {ucp: true};

        for (const item of ["[\\s\\S]", "[[:alpha:][:^alpha:]]"]) {
          assert.deepEqual(
            matchUnicode(`\\C${item}`, "😀", opts),
            {start: 0, end: 0.5},
            item,
          );
        }

        for (const item of [
          "[\\h\\H]",
          "[[:ascii:][:^ascii:]]",
          "[[:blank:][:^blank:]]",
        ]) {
          assert.deepEqual(
            matchUnicode(`\\C${item}`, "😀", opts),
            {start: 0, end: 2},
            item,
          );
        }
      });

      it("matches one byte by its value with shorthands and classes", () => {
        assert.deepEqual(matchUnicode("\\C\\S", "😀"), {start: 0, end: 0.5});
        assert.deepEqual(matchUnicode("\\C[\\x{80}-\\x{bf}]", "😀"), {
          start: 0,
          end: 0.5,
        });
        assert.isNull(matchUnicode("\\C[\\x{c0}-\\x{ff}]", "é"));
      });

      it("matches the rest of the character with a required repeat of \\S", () => {
        assert.deepEqual(matchUnicode("\\C\\S+?", "😀x"), {start: 0, end: 2});
        assert.deepEqual(matchUnicode("\\C\\S{2}", "😀x"), {start: 0, end: 3});
        assert.deepEqual(matchUnicode("\\C\\S{1,2}", "😀x"), {
          start: 0,
          end: 0.75,
        });
        assert.deepEqual(matchUnicode("\\C(?:\\S)+?", "😀x"), {
          start: 0,
          end: 0.5,
        });
      });

      it("matches one byte with a required repeat of \\S and ucp", () => {
        const expected = {start: 0, end: 0.75};

        assert.deepEqual(
          matchUnicode("\\C\\S{2}", "😀x", {ucp: true}),
          expected,
        );
        assert.deepEqual(matchUnicode("(*UCP)\\C\\S{2}", "😀x"), expected);
      });

      it("doesn't match a case-sensitive literal inside a character", () => {
        // The second byte of é is 0xA9, the code point of ©
        assert.isNull(matchUnicode("\\C©", "é"));
        assert.isNull(matchUnicode("\\C[©]", "é"));
      });

      it("matches a caseless literal by the byte's value unless it's repeated", () => {
        const opts = {caseless: true};

        assert.deepEqual(matchUnicode("\\C©", "é", opts), {start: 0, end: 1});
        assert.isNull(matchUnicode("\\C©+", "é", opts));
      });

      it("matches a repeated caseless literal with more than one other case by the byte's value", () => {
        // The second byte of õ is 0xB5, the code point of µ
        assert.deepEqual(matchUnicode("\\Cμ+", "õ", {caseless: true}), {
          start: 0,
          end: 1,
        });
      });

      it("gives back whole characters with a greedy repeat", () => {
        assert.deepEqual(matchGroups("(\\C*)\\C\\C", "éé"), [
          {start: 0, end: 1},
        ]);
      });

      it("gives back the start of the character that a greedy repeat started inside of", () => {
        assert.deepEqual(matchUnicode("\\C[^x]*😀", "😀"), {start: 0, end: 2});
        assert.deepEqual(matchUnicode("\\C[^x]*\\C", "😀"), {
          start: 0,
          end: 0.25,
        });
      });

      it("gives back only the character that a repeat stopped inside of", () => {
        // \C{0,3} stops after the first byte of the second é
        assert.deepEqual(matchGroups("(\\C{0,3})é", "ééa"), [
          {start: 0, end: 1},
        ]);
      });

      it("doesn't give back anything with a possessive repeat", () => {
        assert.isNull(matchUnicode("\\C[^x]*+😀", "😀"));
      });

      it("matches whole characters with a lazy repeat of \\C", () => {
        assert.deepEqual(matchUnicode("\\C??b", "😅b"), {start: 0, end: 3});
        assert.deepEqual(matchUnicode("\\C*?b", "éb"), {start: 0, end: 2});
      });

      it("doesn't give back a part of a character that \\R can't match", () => {
        assert.isNull(matchUnicode("\\C\\C\\R?[^a].", "🅅"));
      });

      it("counts a back-reference that matches without moving on", () => {
        const opts = {caseless: true, unicode: true};

        // The group is empty and ends before its start
        for (const source of ["^\\C(.*)\\1*éx", "^\\C(.*)\\1{2,}éx"]) {
          assert.deepEqual(matchFull(source, "éx", opts), {
            start: 0,
            end: 2,
            captures: [null, {start: 0.25, end: 0}],
          });
        }
      });

      it("compares bytes in a back-reference to a part of a character", () => {
        assert.deepEqual(matchUnicode("(\\C)(\\C)\\1\\2", "éé"), {
          start: 0,
          end: 2,
        });
        assert.deepEqual(matchUnicode("(\\C)\\C\\1", "éé"), {
          start: 0,
          end: 1.25,
        });
      });

      it("compares characters in a caseless back-reference to a part of a character", () => {
        const opts = {caseless: true};

        assert.deepEqual(matchUnicode("(\\C)(\\C)\\1", "éÉ", opts), {
          start: 0,
          end: 2,
        });
        assert.deepEqual(matchUnicode("\\C(\\C)\\1", "é©", opts), {
          start: 0,
          end: 2,
        });
        assert.isNull(matchUnicode("(\\C)(\\C)\\1\\2", "éé", opts));
      });

      it("looks at the whole character before the position in \\b and multiline ^", () => {
        assert.isNull(matchUnicode("a\\C\\b", "aé"));
        assert.isNull(matchUnicode("\\n\\C^", "\né", {multiline: true}));
        assert.deepEqual(matchUnicode("\\C^", "\né", {multiline: true}), {
          start: 0,
          end: 1,
        });
      });

      it("takes the byte 0x85 for a newline", () => {
        // The bytes of ą are 0xC4 and 0x85
        assert.deepEqual(matchUnicode("\\C\\R", "ą"), {start: 0, end: 1});
        assert.isNull(matchUnicode("\\C\\R", "\u2028"));
        assert.isNull(matchUnicode("\\C.", "ą", {newline: "any"}));
      });

      it("takes the byte 0x85 for the final newline when one byte follows", () => {
        // The bytes of ⅀ are 0xE2, 0x85 and 0x80
        const opts = {newline: "any"};

        assert.deepEqual(matchUnicode("\\C$", "⅀", opts), {
          start: 0,
          end: 0.25,
        });
        assert.deepEqual(matchUnicode("\\C$", "⅀a", opts), {start: 1, end: 2});
        assert.isNull(matchUnicode("\\C$", "ą", opts));
      });

      it("matches a grapheme cluster by the byte's value", () => {
        assert.deepEqual(matchUnicode("\\C\\X", "é\u0301a"), {
          start: 0,
          end: 2,
        });

        // The second byte of ŀ is 0x80, a control character
        assert.deepEqual(matchUnicode("\\C\\X", "ŀ\u0301a"), {
          start: 0,
          end: 1,
        });
      });

      it("matches a long grapheme cluster that starts inside a character", () => {
        const marks = "\u0301".repeat(100);

        assert.deepEqual(matchUnicode("\\C\\X", `é${marks}a`), {
          start: 0,
          end: 101,
        });
      });

      it("matches a grapheme cluster whose surrogate pair is where the first read ends", () => {
        const subject = `é${"\u0301".repeat(31)}\u{e0067}a`;

        assert.deepEqual(matchUnicode("\\C\\X", subject), {start: 0, end: 34});
      });

      it("counts the character as whole in a lookbehind", () => {
        assert.deepEqual(matchUnicode("\\C(?<=é)", "é"), {start: 0, end: 0.25});
        assert.deepEqual(matchUnicode("\\C(?<=)", "é"), {start: 0, end: 0.25});
        assert.isNull(matchUnicode("\\C(?<!é)", "é"));
      });

      it("never holds a lookbehind branch of variable length inside a character", () => {
        for (const source of ["\\C(?<=é?)", "\\C(*plb:é?)", "\\C(?<*é?)"]) {
          assert.deepEqual(matchUnicode(source, "éa"), {start: 1, end: 2});
        }

        for (const source of [
          "x\\C(?<=(?:é|xé))",
          "x\\C(?<=(?:é|xé)|q)",
          "x\\C(?<=.{1,2})",
        ]) {
          assert.isNull(matchUnicode(source, "xéa"));
        }

        assert.deepEqual(matchUnicode("\\C(?<!é?)", "éa"), {
          start: 0,
          end: 0.25,
        });

        assert.deepEqual(matchUnicode("x\\C(?<!.{1,2})", "xéa"), {
          start: 0,
          end: 1.25,
        });
      });

      it("holds a lookbehind branch of fixed length next to one of another length inside a character", () => {
        for (const source of ["\\C(?<=|é)", "\\C(?<=é|)"]) {
          assert.deepEqual(matchUnicode(source, "éa"), {start: 0, end: 0.25});
        }

        for (const source of [
          "x\\C(?<=\\R|é)",
          "x\\C(?<=é|xé)",
          "x\\C(?<=.{2})",
        ]) {
          assert.deepEqual(matchUnicode(source, "xéa"), {start: 0, end: 1.25});
        }
      });
    });

    describe("subroutine calls", () => {
      it("discards captures set in a call that a verb fails", () => {
        assert.deepEqual(matchFull("((a)(*PRUNE)x){0}(?:(?1)|ab)", "ab"), {
          start: 0,
          end: 2,
          captures: [null, null, null],
        });
      });

      it("matches the called group content", () => {
        assert.deepEqual(match("(a)(?1)", "aa"), {start: 0, end: 2});
      });

      it("fails when the called content doesn't match", () => {
        assert.isNull(match("(a)(?1)", "ab"));
      });

      it("restores captures on call exit", () => {
        assert.deepEqual(matchFull("(a)(?1)", "aa"), {
          start: 0,
          end: 2,
          captures: [null, {start: 0, end: 1}],
        });
      });

      it("matches whole-pattern recursion", () => {
        assert.deepEqual(match("a(?R)?", "aaa"), {start: 0, end: 3});
      });

      it("binds anchors to the subject inside recursion", () => {
        assert.isNull(match("^a(?R)?$", "aa"));
      });

      it("matches anchored recursion base case", () => {
        assert.deepEqual(match("^a(?R)?$", "a"), {start: 0, end: 1});
      });

      it("matches balanced parentheses recursively", () => {
        assert.deepEqual(match("\\((?:[^()]|(?R))*\\)", "(a(b))"), {
          start: 0,
          end: 6,
        });
      });

      describe("loops", () => {
        // Without the loop check these run into the limit
        for (const [description, source, subject] of [
          ["a group that calls itself", "(.|(?1)a*)[xy]", "aaaa"],
          ["a named group that calls itself", "(?<n>.|(?&n)a*)[xy]", "aaaa"],
          ["the whole pattern", "(?:.|(?R)a*)[xy]", "aaaa"],
          [
            "two groups that call each other",
            "(?:(.|(?2)a*)|(b|(?1)a*))[xy]",
            "aaaa",
          ],
          ["a group with a (*THEN)", "(a|(?1)(*THEN)c|(?1)a*)[xy]", "aaaaaaaa"],
          ["a lookahead", "(?=(.|(?1)a*)[xy])a", "aaaa"],
          ["a negative lookahead", "(?!(.|(?1)a*)[xy])a", "aaaa"],
        ]) {
          it(`reports no match on a loop in ${description}`, () => {
            const opts = {matchLimit: 500, reportErrors: true};

            assert.isNull(matchFull(source, subject, opts));
          });
        }

        it("tries no later start position after a loop", () => {
          assert.isNull(match("a|(?R)c", "ba"));
          assert.isNull(match("(a|(?1)c)(?<=x)|c", "ac"));
        });

        // The server stops these at a loop that depends on how far the match has
        // looked in the text
        for (const [source, subject, opts] of [
          ["(|.|(?1)\\na)(?1)$", "\na"],
          ["([ab]*b|(?1)a)$", "baaa"],
          ["^((?=.*)|(?1)a)b", "aab"],
          ["((?<=b?a?)|(?1)b)$", "bb"],
          ["^(|b\\1|(?1)(b)?\\1?)$", "bb"],
          ["^(|é|(?1)[^é])$", "èa", {unicode: true}],
          ["(|é|(?1).)(?1)$", "a", {unicode: true}],
          ["(|s|(?1)[^a])$", "Kbb1k", {caseless: true, ucp: true}],
          ["(|.{3}|(?1).{2})(?1)$", "baaa", {dotall: true}],
        ]) {
          it(`reports no match for ${source}`, () => {
            assert.isNull(match(source, subject, opts));
          });
        }

        // Each call looks further ahead in the text than the one before
        for (const [source, subject, opts] of [
          ["^(a|(?1)c)$", "acccc"],
          ["^(?<n>a|(?&n)c)$", "acccc"],
          ["(|(?1).)$", "ca"],
          ["(|(?1)\\w)(a|(?1)b)$", "bbb", {caseless: true, unicode: true}],
          ["(\n|b||(?1)(?:\\N\\B|b+?))$", "cbb\n"],
          ["(\\D+||(?1)\\d)$", "11"],
          ["(é+||(?1)[^é])$", "aaè", {unicode: true}],
          ["(|[s]+|(?1)[1])b$", "11b", {caseless: true}],
          ["([^k]+?|(?1)[^a])$", "a1kb", {caseless: true}],
          ["(|(?1).)(?<=ab)", "abba"],
          ["(|(?<!ab)|(?1).)(?<=ab)", "cbabc"],
          ["^(a*|(?1)(c|(*ACCEPT))(?1)a)$", "cb"],
        ]) {
          it(`matches ${JSON.stringify(source)}`, () => {
            assert.equal(match(source, subject, opts).start, 0);
          });
        }

        it("matches an optional call that matches nothing", () => {
          assert.deepEqual(matchFull("a(|(?1)a)(?1)?", "a"), {
            start: 0,
            end: 1,
            captures: [null, {start: 1, end: 1}],
          });
        });

        it("runs no call at the starts where no match can begin", () => {
          const source = "(?=(a|(?1)c))a";

          assert.deepEqual(match(source, "ba"), {start: 1, end: 2});
          assert.isNull(match(source, "ba", {no_start_optimize: true}));
          assert.isNull(match(`(*NO_START_OPT)${source}`, "ba"));
        });

        it("runs no call at the starts before the first newline where no match can begin", () => {
          for (const [source, subject, expected] of [
            ["(?=(a|(?1)c))a", "ba\n", {start: 1, end: 2}],
            ["(?=(a|(?1)c))a", "ba\nx", {start: 1, end: 2}],
            ["(?=(a|(?1)c))a", "b\na", null],
            ["(?=(\n|(?1)c))\n", "ba\n", {start: 2, end: 3}],
          ]) {
            assert.deepEqual(
              match(source, subject, {firstline: true}),
              expected,
              JSON.stringify([source, subject]),
            );
          }
        });

        it("counts an empty round of an optional call as looked at", () => {
          assert.deepEqual(match("(|(?1)(*PRUNE)a(?1)?b)$", "aab"), {
            start: 1,
            end: 3,
          });
        });

        it("doesn't count the end of the text as looked at by a word boundary", () => {
          for (const [source, subject] of [
            ["a\\b(?1)c|(|(?=(?1)))a", "a"],
            ["-\\B(?1)c|(|(?=(?1)))-", "-"],
          ]) {
            assert.deepEqual(
              match(source, subject),
              {start: 0, end: 1},
              source,
            );
          }
        });

        it("counts an empty match that notempty rejects as looked at", () => {
          const opts = {notempty: true};

          assert.deepEqual(match("(\\K|(?1)b)a(?1)", "ab", opts), {
            start: 1,
            end: 2,
          });

          assert.deepEqual(match("(a?|(?=(?1)))\\K(?1)", "a", opts), {
            start: 0,
            end: 1,
          });
        });

        it("compares a literal with a character byte by byte in unicode mode", () => {
          assert.deepEqual(
            match("(\\w|(c|a*?)|\\b|(?1).a*?)(b|(?1)c)", "aécbb", {
              unicode: true,
            }),
            {start: 0, end: 3},
          );
        });
      });

      it("doesn't end a call at a verb that runs after it", () => {
        for (const verb of ["(*COMMIT)", "(*PRUNE)", "(*SKIP)"]) {
          assert.isNull(match(`(b)(?1)${verb}c|b$`, "bb", {anchored: true}));
        }

        assert.isNull(match("(b)(?1)(*COMMIT)c|b", "bbb"));
      });

      it("ignores a named (*SKIP) when its mark is in a part that has ended", () => {
        for (const source of [
          "(a)(?1)(*SKIP:x)(?>(*:x))c|aa",
          "(a)(?1)(*SKIP:x)(?=(*:x))c|aa",
          "(a)(?1)(?>(*:x))(*SKIP:x)c|aa",
          "(a)(?1)(?=(*:x))(*SKIP:x)c|aa",
          "(a)(?1)(?:(*:x)(?>(*:y))c|(*SKIP:x)c)|aa",
          "(a)(?1)(?:(*:x)(*THEN)c|(*SKIP:x)c)|aa",
          "(a)(?1)(?!(*:x)(*PRUNE)c)(*SKIP:x)c|aa",
        ]) {
          assert.deepEqual(match(source, "aa"), {start: 0, end: 2}, source);
        }

        assert.deepEqual(match("a(*SKIP:x)(?>(*:x))c|ab", "ab"), {
          start: 0,
          end: 2,
        });
      });

      it("skips to a mark set in a call that has ended", () => {
        assert.deepEqual(match("((*:x)a)(?1)(*SKIP:x)c|aa|a", "aa"), {
          start: 1,
          end: 2,
        });
      });

      it("restores the captures and the reported start of a branch that (*THEN) ends", () => {
        assert.deepEqual(matchFull("(a)(?:(?1)\\K(*THEN)b|ac)", "aac"), {
          start: 0,
          end: 3,
          captures: [null, {start: 0, end: 1}],
        });

        assert.deepEqual(matchFull("(a)(?:(?1)(b)(*THEN)c|ab)", "aab"), {
          start: 0,
          end: 3,
          captures: [null, {start: 0, end: 1}, null],
        });

        assert.deepEqual(matchFull("(?:(a)(*THEN)b|ac)", "ac"), {
          start: 0,
          end: 2,
          captures: [null, null],
        });
      });

      // Like the server, which only compares the numbers of the called groups
      it("ends a call at a verb in an outer call of the same group", () => {
        assert.isNull(match("(?1)c|(a(?1)(*COMMIT)b|a)", "aaac"));
      });

      it("matches named call", () => {
        assert.deepEqual(match("(?<x>a)(?&x)", "aa"), {start: 0, end: 2});
      });

      it("backtracks into a call when the continuation fails", () => {
        assert.deepEqual(match("(a|ab)(?1)c", "aabc"), {start: 0, end: 4});
      });

      it("references outer captures after a call", () => {
        assert.deepEqual(matchFull("((a)|b)(?1)\\2", "aba"), {
          start: 0,
          end: 3,
          captures: [null, {start: 0, end: 1}, {start: 0, end: 1}],
        });
      });
    });

    describe("options in a subroutine call", () => {
      const assertMatches = (cases) => {
        for (const [source, subject, expected, opts] of cases) {
          assert.deepEqual(match(source, subject, opts), expected, source);
        }
      };

      it("matches with the options at the group, not at the call", () => {
        assertMatches([
          ["(\\w+)-(?U:(?1))", "aaa-Aaa", {start: 0, end: 7}],
          ["(a)(?!)|(?i:(?1))", "A\na\na", {start: 2, end: 3}],
          ["(a.)(?!)|(?s:(?1))", "A\na\na", null],
          ["(^a)(?!)|\\n(?m:(?1))", "A\na\na", null],
          ["(?i)(a)(?-i:(?1))", "AA", {start: 0, end: 2}],
        ]);
      });

      it("applies to every form of a call", () => {
        assertMatches([
          ["(?<n>a)(?i:(?&n))", "aA", null],
          ["(a)(?i:(?-1))", "aA", null],
          ["(?i:(?+1))(a)", "Aa", null],
          ["(?i:(?1))(a)", "Aa", null],
          ["a(?i:(?R)?)", "aA", {start: 0, end: 1}],
        ]);
      });

      it("starts from the compile options", () => {
        assertMatches([
          ["(a)(?-i:(?1))", "AA", {start: 0, end: 2}, {caseless: true}],
          ["(?-i:(a))(?1)", "aA", null, {caseless: true}],
          ["a(?-i)(?:b(?R))?", "abA", {start: 0, end: 3}, {caseless: true}],
        ]);
      });

      it("follows option settings to the end of their group", () => {
        assertMatches([
          ["(?:(?i)x|(a))(?-i:(?1))", "aA", {start: 0, end: 2}],
          ["(?:(?i)x)?(a)(?i:(?1))", "aA", null],
          ["(x)?(?(1)(?i)y|(a))(?-i:(?2))", "aA", {start: 0, end: 2}],
          ["(?(?=(?i)a)(a)|b)(?i:(?1))", "aA", null],
          ["(?|(a)|(?i)(b))(?i:(?1))", "aA", null],
        ]);
      });

      it("goes on with the options at the call after it", () => {
        assertMatches([
          ["(a)(?i:(?1)A)", "aaa", {start: 0, end: 3}],
          ["((?i)a)(?1)a", "AAA", null],
        ]);
      });
    });

    describe("quantifiers", () => {
      it("matches greedily by default", () => {
        assert.deepEqual(match("a*", "aaa"), {start: 0, end: 3});
      });

      it("gives back greedy repetitions when needed", () => {
        assert.deepEqual(match("a*ab", "aaab"), {start: 0, end: 4});
      });

      it("matches lazily with minimal repetitions", () => {
        assert.deepEqual(match("a*?", "aaa"), {start: 0, end: 0});
      });

      it("grows lazy repetitions when needed", () => {
        assert.deepEqual(match("a*?b", "aaab"), {start: 0, end: 4});
      });

      it("matches exact count", () => {
        assert.deepEqual(match("a{2}", "aaa"), {start: 0, end: 2});
      });

      it("matches bounded range greedily", () => {
        assert.deepEqual(match("a{2,3}", "aaaa"), {start: 0, end: 3});
      });

      it("returns null below the minimum count", () => {
        assert.isNull(match("a{2,}", "a"));
      });

      it("matches optional item", () => {
        assert.deepEqual(match("ab?c", "ac"), {start: 0, end: 2});
      });

      it("matches quantified class", () => {
        assert.deepEqual(match("[ab]{2}", "xab"), {start: 1, end: 3});
      });

      it("swaps greediness with ungreedy option", () => {
        assert.deepEqual(match("a*", "aaa", {ungreedy: true}), {
          start: 0,
          end: 0,
        });
      });

      it("swaps laziness with ungreedy option", () => {
        assert.deepEqual(match("a*?", "aaa", {ungreedy: true}), {
          start: 0,
          end: 3,
        });
      });

      it("matches quantified astral char in unicode mode", () => {
        assert.deepEqual(match("😀+", "😀😀", {unicode: true}), {
          start: 0,
          end: 4,
        });
      });
    });

    describe("empty rounds", () => {
      for (const [source, subject, end, capture] of [
        ["(a|)*b", "aab", 3, {start: 2, end: 2}],
        ["(|a)*", "aa", 0, {start: 0, end: 0}],
        ["(|a)+", "aa", 0, {start: 0, end: 0}],
        ["(|a){2,}", "aa", 0, {start: 0, end: 0}],
        ["(a*)*", "aa", 2, {start: 2, end: 2}],
        ["(a?){0,3}b", "aab", 3, {start: 2, end: 2}],
        ["(a?){0,2}a", "aa", 2, {start: 1, end: 1}],
        // The repeat stops after no round first, then goes on after an empty one
        ["(|a)*?(?(1)b|c)", "b", 1, {start: 0, end: 0}],
        ["(a|)*?\\1b", "b", 1, {start: 0, end: 0}],
      ]) {
        it(`keeps the captures of ${source}`, () => {
          assert.deepEqual(matchFull(source, subject), {
            start: 0,
            end,
            captures: [null, capture],
          });
        });
      }
    });

    describe("grapheme clusters", () => {
      it("matches a single char as one cluster", () => {
        assert.deepEqual(match("\\X", "ab"), {start: 0, end: 1});
      });

      it("matches a CRLF pair as one cluster in byte mode", () => {
        assert.deepEqual(match("^\\X$", "\r\n"), {start: 0, end: 2});
      });

      it("matches a combining sequence as one cluster", () => {
        assert.deepEqual(match("^\\X$", "é", {unicode: true}), {
          start: 0,
          end: 2,
        });
      });

      it("matches quantified clusters", () => {
        assert.deepEqual(match("^\\X{2}$", "éx", {unicode: true}), {
          start: 0,
          end: 3,
        });
      });

      it("does not match at the subject end", () => {
        assert.isNull(match("a\\X", "a"));
      });

      it("counts the flag halves before the position", () => {
        const opts = {startPosition: 2, unicode: true};

        assert.deepEqual(match("\\X", "🇦🇧🇨🇩", opts), {start: 2, end: 4});
      });

      it("counts the flag halves only back to the check start", () => {
        const opts = {checkStart: 2, startPosition: 2, unicode: true};

        assert.deepEqual(match("\\X", "🇦🇧🇨🇩", opts), {start: 2, end: 6});

        assert.deepEqual(match("\\X", "🇦🇧🇨🇩", {...opts, startPosition: 4}), {
          start: 4,
          end: 6,
        });
      });

      it("keeps the clusters after a check start out of the subject cache", () => {
        const subjectCache = {graphemeSegments: null};
        const opts = {startPosition: 2, subjectCache, unicode: true};

        assert.deepEqual(match("\\X", "🇦🇧🇨🇩", opts), {start: 2, end: 4});

        assert.deepEqual(match("\\X", "🇦🇧🇨🇩", {...opts, checkStart: 2}), {
          start: 2,
          end: 6,
        });

        assert.deepEqual(match("\\X", "🇦🇧🇨🇩", opts), {start: 2, end: 4});
      });

      it("reads on from a position inside a cluster", () => {
        const unicode = {unicode: true};

        assert.deepEqual(match("^.\\X", "👩\u200d🔬", unicode), {
          start: 0,
          end: 3,
        });

        assert.deepEqual(match("^..\\X", "👩\u200d🔬", unicode), {
          start: 0,
          end: 5,
        });
      });

      it("reads a long rest of a cluster to its end", () => {
        const subject = "e" + "\u0301".repeat(100) + "a";

        assert.deepEqual(match("^.\\X", subject, {unicode: true}), {
          start: 0,
          end: 101,
        });
      });
    });

    describe("groups and options", () => {
      it("matches quantified non-capturing group", () => {
        assert.deepEqual(match("(?:ab)+c", "ababc"), {start: 0, end: 5});
      });

      it("stops empty repetitions of a group", () => {
        assert.deepEqual(match("(?:a?)*b", "b"), {start: 0, end: 1});
      });

      it("applies caseless option group within its scope", () => {
        assert.deepEqual(match("(?i:a)b", "Ab"), {start: 0, end: 2});
      });

      it("ends caseless option group scope at its close", () => {
        assert.isNull(match("(?i:a)b", "AB"));
      });

      it("applies inline option setting to the rest of the group", () => {
        assert.deepEqual(match("a(?i)b", "aB"), {start: 0, end: 2});
      });

      it("leaks inline option setting into subsequent branches", () => {
        assert.deepEqual(match("a(?i)b|c", "C"), {start: 0, end: 1});
      });

      it("leaks inline option setting from the yes into the no branch", () => {
        assert.deepEqual(match("(a)?(?(1)(?i)b|C)", "c"), {start: 0, end: 1});
      });

      it("matches empty for a lone option setting", () => {
        assert.deepEqual(match("(?i)", "a"), {start: 0, end: 0});
      });

      it("ends the scope of a lone option setting at the group's close", () => {
        assert.isNull(match("(?:(?i))A", "a"));
      });

      it("applies scoped ungreedy option", () => {
        assert.deepEqual(match("(?U:a*)", "aaa"), {start: 0, end: 0});
      });
    });

    describe("literals", () => {
      it("matches literal at a later position", () => {
        assert.deepEqual(match("b", "abc"), {start: 1, end: 2});
      });

      it("matches multi-char sequence", () => {
        assert.deepEqual(match("bc", "abcd"), {start: 1, end: 3});
      });

      it("returns null without a match", () => {
        assert.isNull(match("x", "abc"));
      });

      it("matches empty pattern at the start", () => {
        assert.deepEqual(match("", "a"), {start: 0, end: 0});
      });

      it("matches caseless literals", () => {
        assert.deepEqual(match("abc", "xABC", {caseless: true}), {
          start: 1,
          end: 4,
        });
      });

      it("matches caseless literal across a multi-member folding class", () => {
        assert.deepEqual(match("s", "ſ", {caseless: true, unicode: true}), {
          start: 0,
          end: 1,
        });
      });

      it("does not match caseless literal that folds only to itself", () => {
        assert.isNull(match("I", "ı", {caseless: true, unicode: true}));
      });

      it("matches non-ASCII literal in unicode mode", () => {
        assert.deepEqual(match("é", "xé", {unicode: true}), {
          start: 1,
          end: 2,
        });
      });

      it("matches astral literal as one char in unicode mode", () => {
        assert.deepEqual(match("😀", "a😀", {unicode: true}), {
          start: 1,
          end: 3,
        });
      });
    });
  });
});
