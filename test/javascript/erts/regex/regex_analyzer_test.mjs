"use strict";

import {assert, defineRuntimeGlobals} from "../../support/helpers.mjs";

import RegexAnalyzer, {
  patternCaseless,
  resolveGroupNumbers,
  walkAst,
} from "../../../../assets/js/erts/regex/regex_analyzer.mjs";

import RegexParser from "../../../../assets/js/erts/regex/regex_parser.mjs";

defineRuntimeGlobals();

const buildGroupMap = (source, opts = {}) =>
  RegexAnalyzer.buildGroupMap(RegexParser.parse(source, opts));

const route = (source, opts = {}) => {
  const ast = RegexParser.parse(source, opts);

  return RegexAnalyzer.route(ast, RegexAnalyzer.buildGroupMap(ast), opts);
};

describe("RegexAnalyzer", () => {
  describe("buildGroupMap()", () => {
    it("returns empty map for pattern without groups", () => {
      assert.deepEqual(buildGroupMap("abc"), {count: 0, names: new Map()});
    });

    it("counts sequential groups", () => {
      assert.deepEqual(buildGroupMap("(a)(b)"), {count: 2, names: new Map()});
    });

    it("counts nested groups", () => {
      assert.deepEqual(buildGroupMap("((a))"), {count: 2, names: new Map()});
    });

    it("counts quantified group", () => {
      assert.deepEqual(buildGroupMap("(a)*"), {count: 1, names: new Map()});
    });

    it("counts group inside lookaround", () => {
      assert.deepEqual(buildGroupMap("(?=(a))"), {count: 1, names: new Map()});
    });

    it("counts group inside option group", () => {
      assert.deepEqual(buildGroupMap("(?i:(a))"), {count: 1, names: new Map()});
    });

    it("counts groups inside conditional incl. assertion condition", () => {
      assert.deepEqual(buildGroupMap("(?(?=(a))(b)|(c))"), {
        count: 3,
        names: new Map(),
      });
    });

    it("counts branch reset group by its widest branch", () => {
      assert.deepEqual(buildGroupMap("(?|(a)(b)|(c))"), {
        count: 2,
        names: new Map(),
      });
    });

    it("maps names to group numbers", () => {
      assert.deepEqual(buildGroupMap("(?<x>a)(?<y>b)"), {
        count: 2,
        names: new Map([
          ["x", [1]],
          ["y", [2]],
        ]),
      });
    });

    it("maps duplicate name to all its numbers with dupnames", () => {
      assert.deepEqual(buildGroupMap("(?<x>a)(?<x>b)", {dupnames: true}), {
        count: 2,
        names: new Map([["x", [1, 2]]]),
      });
    });

    it("deduplicates numbers of names repeated across branch reset branches", () => {
      assert.deepEqual(buildGroupMap("(?|(?<x>a)|(?<x>b))"), {
        count: 1,
        names: new Map([["x", [1]]]),
      });
    });
  });

  describe("resolveGroupNumbers()", () => {
    const names = new Map([
      ["x", [1]],
      ["y", [2, 3]],
    ]);

    it("resolves a reference by number", () => {
      assert.deepEqual(
        resolveGroupNumbers({number: 2, name: null}, names),
        [2],
      );
    });

    it("resolves a reference by name", () => {
      assert.deepEqual(
        resolveGroupNumbers({number: null, name: "x"}, names),
        [1],
      );
    });

    it("resolves a duplicate name to all its numbers", () => {
      assert.deepEqual(
        resolveGroupNumbers({number: null, name: "y"}, names),
        [2, 3],
      );
    });

    it("resolves an unknown name to no numbers", () => {
      assert.deepEqual(
        resolveGroupNumbers({number: null, name: "z"}, names),
        [],
      );
    });
  });

  describe("route()", () => {
    it("routes plain pattern to native", () => {
      assert.equal(route("^a+[b-z]*(c|d)$"), "native");
    });

    it("routes safe backreference to native", () => {
      assert.equal(route("(a)\\1"), "native");
    });

    it("routes backreference to group with alternation inside to native", () => {
      assert.equal(route("(a|b)\\1"), "native");
    });

    it("routes possessive quantifier and atomic group to native", () => {
      assert.equal(route("a*+(?>b)"), "native");
    });

    it("routes possessive quantifier in a lookbehind to the interpreter", () => {
      assert.equal(route("(?<=a{2}+)b"), "interpreted");
      assert.equal(route("(?<!(?:x|a{2}+))b"), "interpreted");
      assert.equal(route("(?<=a\\S{0,3}\\v)b"), "interpreted");
    });

    it("routes possessive quantifier in a lookahead inside a lookbehind to native", () => {
      assert.equal(route("(?<=(?=a*+)a)b"), "native");
    });

    it("routes lookarounds to native", () => {
      assert.equal(route("(?=a)(?<!b)"), "native");
    });

    it("routes property escape in unicode mode to native", () => {
      assert.equal(route("\\p{L}", {unicode: true}), "native");
    });

    it("routes property escape with UTF start option to native", () => {
      assert.equal(route("(*UTF)\\p{L}"), "native");
    });

    it("routes compound property class member in unicode mode to native", () => {
      assert.equal(route("[\\p{Xan}]", {unicode: true}), "native");
    });

    it("routes negated compound property class member in unicode mode to native", () => {
      assert.equal(route("[\\P{Xan}]", {unicode: true}), "native");
    });

    it("routes caseless unicode property escape to the interpreter", () => {
      assert.equal(
        route("\\p{L}", {caseless: true, unicode: true}),
        "interpreted",
      );
    });

    it("routes caseless unicode property class member to the interpreter", () => {
      assert.equal(
        route("[\\p{L}]", {caseless: true, unicode: true}),
        "interpreted",
      );
    });

    it("routes property escape after a caseless option group to the interpreter", () => {
      assert.equal(route("(?i:a)\\p{L}", {unicode: true}), "interpreted");
    });

    it("routes inline caseless unicode property escape to the interpreter", () => {
      assert.equal(route("(?i)a\\p{L}", {unicode: true}), "interpreted");
    });

    it("routes caseless unicode word shorthand to the interpreter", () => {
      assert.equal(
        route("\\w", {caseless: true, unicode: true}),
        "interpreted",
      );
    });

    it("routes inline caseless unicode word boundary to the interpreter", () => {
      assert.equal(route("(?i)a\\b", {unicode: true}), "interpreted");
    });

    it("routes caseless unicode POSIX class to the interpreter", () => {
      assert.equal(
        route("[[:alpha:]]", {caseless: true, unicode: true}),
        "interpreted",
      );
    });

    it("routes caseless word shorthand without unicode to native", () => {
      assert.equal(route("\\w", {caseless: true}), "native");
    });

    it("routes unicode word shorthand without caseless to native", () => {
      assert.equal(route("\\w", {unicode: true}), "native");
    });

    it("routes caseless unicode digit shorthand to native", () => {
      assert.equal(route("\\d", {caseless: true, unicode: true}), "native");
    });

    it("routes inline options to native", () => {
      assert.equal(route("(?i)a(?m:b)"), "native");
    });

    it("routes caseless backreference in a pattern with one case mode to native", () => {
      assert.equal(route("(a)\\1", {caseless: true}), "native");
      assert.equal(route("(?i)(a)\\1"), "native");
      assert.equal(route("(?i)(?<n>a)\\k<n>"), "native");
    });

    it("routes caseless backreference in a pattern that changes the case mode to interpreted", () => {
      for (const source of [
        "(a)(?i)\\1",
        "(a)(?i:\\1)",
        "(?<n>a)(?i)\\k<n>",
        "(a)(?i)(?:b(?s:\\1))",
        "(a)(?i)(?<=\\1)",
        "(a)(?<=(?i)\\1)",
        "(?i)(a)\\1(?-i)b",
        "(?i)(a)(?:(?-i))\\1",
        "(?i)(a)((?-i))\\1",
        "(?i)(a)(?=(?-i))\\1",
      ]) {
        assert.equal(route(source), "interpreted", source);
      }

      assert.equal(route("(a)\\1(?-i)b", {caseless: true}), "interpreted");
    });

    it("routes case-sensitive backreference in a pattern that changes the case mode to native", () => {
      for (const source of [
        "(a)\\1(?i)b",
        "(a)(?i:b)\\1",
        "(a)(?:(?i)b)\\1",
        "(a)(?<=(?i)a)\\1",
        "(a)(?i)b(?-i)\\1",
        "(a)(?i)b(?-i:\\1)",
        "(a)(?:(?i))\\1",
        "(a)((?i))\\1",
        "(a)(?=(?i))\\1",
      ]) {
        assert.equal(route(source), "native", source);
      }
    });

    it("routes recursion to interpreted", () => {
      assert.equal(route("a(?R)?"), "interpreted");
    });

    it("routes subroutine call to interpreted", () => {
      assert.equal(route("(a)(?1)"), "interpreted");
    });

    it("routes conditional to interpreted", () => {
      assert.equal(route("(a)(?(1)b|c)"), "interpreted");
    });

    it("routes control verb to interpreted", () => {
      assert.equal(route("a(*SKIP)b"), "interpreted");
    });

    it("routes match start reset to interpreted", () => {
      assert.equal(route("a\\Kb"), "interpreted");
    });

    it("routes \\G anchor to interpreted", () => {
      assert.equal(route("\\Ga"), "interpreted");
    });

    it("routes script run to interpreted", () => {
      assert.equal(route("(*sr:ab)"), "interpreted");
    });

    it("routes branch reset group to interpreted", () => {
      assert.equal(route("(?|(a)|(b))"), "interpreted");
    });

    it("routes non-atomic lookaround to interpreted", () => {
      assert.equal(route("(?*a)"), "interpreted");
    });

    it("routes grapheme cluster to interpreted", () => {
      assert.equal(route("\\X"), "interpreted");
    });

    it("routes single byte escape to interpreted", () => {
      assert.equal(route("\\C"), "interpreted");
    });

    it("routes property escape in 8-bit mode to interpreted", () => {
      assert.equal(route("\\p{L}"), "interpreted");
    });

    it("routes class with property escape in 8-bit mode to interpreted", () => {
      assert.equal(route("[\\p{L}]"), "interpreted");
    });

    it("routes extended class to interpreted", () => {
      const ast = {
        type: "quantifier",
        min: 1,
        max: null,
        mode: "greedy",
        item: {
          type: "classOperation",
          operator: "subtract",
          operands: [RegexParser.parse("[a-z]"), RegexParser.parse("[m]")],
        },
      };

      const groupMap = RegexAnalyzer.buildGroupMap(ast);

      assert.equal(RegexAnalyzer.route(ast, groupMap), "interpreted");

      assert.equal(
        RegexAnalyzer.route(ast, groupMap, {unicode: true}),
        "interpreted",
      );
    });

    it("routes match limit start option to interpreted", () => {
      assert.equal(route("(*LIMIT_MATCH=100)a"), "interpreted");
    });

    it("routes start options that reject empty matches to interpreted", () => {
      assert.equal(route("(*NOTEMPTY)a"), "interpreted");
      assert.equal(route("(*NOTEMPTY_ATSTART)a"), "interpreted");
    });

    it("routes option setting leaking across alternation branches to interpreted", () => {
      assert.equal(route("a(?i)b|c"), "interpreted");
    });

    it("routes group-enclosed option setting in alternation to native", () => {
      assert.equal(route("(?:a(?i)b)|c"), "native");
    });

    it("routes ucp option to interpreted", () => {
      assert.equal(route("a", {ucp: true}), "interpreted");
    });

    it("routes UCP start option to interpreted", () => {
      assert.equal(route("(*UCP)a"), "interpreted");
    });

    it("routes duplicate names to interpreted", () => {
      assert.equal(route("(?<x>a)(?<x>b)", {dupnames: true}), "interpreted");
    });

    it("routes backreference to optional group to interpreted", () => {
      assert.equal(route("(a)?\\1"), "interpreted");
    });

    it("routes forward reference to interpreted", () => {
      assert.equal(route("\\2(a)(b)"), "interpreted");
    });

    it("routes backreference to group in one alternation branch to interpreted", () => {
      assert.equal(route("((a)|b)\\2"), "interpreted");
    });

    it("routes backreference to group in the same lookbehind to interpreted", () => {
      assert.equal(route("(?<=^(a|b)\\1)c"), "interpreted");
      assert.equal(route("(?<=(?<n>a)\\k<n>)c"), "interpreted");
      assert.equal(route("(?<!(a)\\1)c"), "interpreted");
    });

    it("routes backreference to group in an outer lookbehind to interpreted", () => {
      assert.equal(route("(?<=(a)(?=\\1)a)b"), "interpreted");
      assert.equal(route("(?<=(a)(?<=\\1)b)c"), "interpreted");
      assert.equal(route("(?<=(a)(?:x|b\\1))c"), "interpreted");
    });

    it("routes backreference to group in a lookahead in the same lookbehind to interpreted", () => {
      assert.equal(route("(?<=(?=(a))\\1)b"), "interpreted");
    });

    it("routes backreference to group in a lookbehind inside a lookahead to interpreted", () => {
      assert.equal(route("(?=(?<=(a)\\1)b)b"), "interpreted");
    });

    it("routes backreference in a lookbehind to group captured before it to native", () => {
      assert.equal(route("(a)(?<=\\1)"), "native");
      assert.equal(route("(?=(a)(?<=\\1))a"), "native");
      assert.equal(route("(a)(?<=b(?<=\\1b))c"), "native");
    });

    it("routes backreference to group in the same lookahead inside a lookbehind to native", () => {
      assert.equal(route("(?<=(?=(a)\\1)aa)b"), "native");
      assert.equal(route("(?<=(?=(a)(?<=\\1))a)b"), "native");
    });

    it("routes backreference after a lookbehind to group in it to native", () => {
      assert.equal(route("(?<=(a)b)\\1"), "native");
      assert.equal(route("(?=(?<=(a)b)\\1)a"), "native");
    });

    it("routes atomic group in a lookbehind to interpreted", () => {
      assert.equal(route("(?<=(?>a))b"), "interpreted");
      assert.equal(route("(?<!(?:b|(?>a)))b"), "interpreted");
    });

    it("routes atomic group in a lookahead inside a lookbehind to native", () => {
      assert.equal(route("(?<=(?=(?>a))a)b"), "native");
    });

    const assertRoutes = (expected, sources, opts = {}) => {
      for (const source of sources) {
        assert.equal(route(source, opts), expected, source);
      }
    };

    it("routes repeated lookaround to interpreted", () => {
      const sources = [
        "(?=a)?",
        "(?!a)*",
        "(?<=a)+",
        "(?<!a){2}",
        "(?=a){0}",
        "(?=a){1}",
        "(?=a)*+",
        "(?:(?<=a)?b){0}",
      ];

      assertRoutes("interpreted", sources);
      assertRoutes("interpreted", sources, {unicode: true});
    });

    it("routes repeated group around a lookaround to native", () => {
      assertRoutes("native", ["(?:(?=a))*", "(?:(?=a)a)*", "(?:b|(?!a))?"]);
    });

    it("routes optional rounds that can match nothing and capture to interpreted", () => {
      assertRoutes("interpreted", [
        "(a*)*",
        "(a?){0,3}b",
        "(a|)+",
        "(a*)?",
        "(\\b)*a",
        "()*",
        "((?i))*A",
        "(?:(a)*)*",
        "(?:(?=(a)))?a",
        "(?>(a?))*",
        "(a)(\\1)*",
        "(a*)*+",
        "(a?){2,3}",
        "((a){0})?",
      ]);
    });

    it("routes optional rounds that try an empty match before a longer one to interpreted", () => {
      assertRoutes("interpreted", [
        "(?:|a)*",
        "(?:a*?)*",
        "(?:a??)?",
        "(?:a*|b)*",
        "(?:^|a)+",
        "(?:(?:|a)b*)*",
        "(?:(?:a*?){2})*",
        "(?:(?:|a)+)?",
        "(?:|a)*+",
      ]);
    });

    it("routes optional rounds that match nothing last, without a capture, to native", () => {
      assertRoutes("native", [
        "(?:a*)*",
        "(?:a|b?)+",
        "(?:a|)*",
        "(?:a|^|$)*",
        "(?:a*b?)*",
        "(?:\\b)*a",
        "(?:(?:a?){2})*",
        "(?:(?:a*)+)?",
        "(?>|a)*",
        "(?:(?:|a){0})*",
        "(a)(?:\\1)*",
        "(a)\\1*",
      ]);
    });

    it("routes a fixed number of rounds that can match nothing to native", () => {
      assertRoutes("native", ["(a*){2}", "(|a){3}", "(?:a*?){2}", "(a|){0}"]);
    });

    it("routes optional rounds that always take a character to native", () => {
      assertRoutes("native", [
        "(a)+",
        "(a|b)*",
        "(?:a|b)*",
        "(a+)*",
        "(a*?b)*",
        "(?>a)*",
        "(\\w+)(\\s\\w+)?",
      ]);
    });

    it("takes a greedy repeat for a lazy one when the pattern can be ungreedy", () => {
      const source = "(?:a*)*";

      assertRoutes("native", [source, "(?i)" + source, "(?s:b)" + source]);
      assertRoutes("interpreted", [source], {ungreedy: true});
      assertRoutes("interpreted", ["(?U)" + source, "(?U:b)" + source]);

      assertRoutes("native", ["(?:a+)*", "(?:a*+)*", "(?:a{2})*"], {
        ungreedy: true,
      });
    });

    it("routes several rounds with a capture that not every round sets to interpreted", () => {
      assertRoutes("interpreted", [
        "(?:(a)|b)*",
        "((a)|b)+",
        "(?:(x)?y)+",
        "(?:(a)|b){2}",
        "(?>(a)|b)*",
        "(?:(?=(a))a|b)*",
        "^(?:(\\d+)|(\\w+)|\\s)*$",
        "(?:(?:(a)|b)c)*",
      ]);
    });

    it("routes several rounds with captures that every round sets to native", () => {
      assertRoutes("native", ["((a)b)*", "(?:(?=(a))a)*", "(?:(a){2}b)+"]);
    });

    it("routes a single round with a capture that isn't always set to native", () => {
      assertRoutes("native", [
        "(?:(a)|b)?",
        "(?:(a)|b){1}",
        "(?:(a)|b){0}",
        "(?:(?:(a)|b)c){1}",
      ]);
    });

    it("routes a repeat with a capture in a negated lookaround to native", () => {
      assertRoutes("native", ["(?:(?!(a|b)).)*", "(?:b|(?<!(a)))?"]);
    });

    it("routes a repeat of a branch reset group or duplicate names to interpreted", () => {
      assertRoutes("interpreted", ["(?|(a)|(b))*", "(?:(?|(a)|(b))|c)*"]);

      assertRoutes("interpreted", ["(?:(?<n>a)|(?<n>b))*"], {dupnames: true});
    });

    it("routes group in a lookbehind that can capture other text to interpreted", () => {
      assert.equal(route("(?<=(a|ba))c"), "interpreted");
      assert.equal(route("a+(?<=(a|ba))c"), "interpreted");
      assert.equal(route("(*CRLF)(?<=(a|ba))c"), "interpreted");
    });

    it("routes group in a lookbehind that captures the same text to native", () => {
      assert.equal(route("(?<=(ba|a))c"), "native");
      assert.equal(route("a+(?<=(ba|a))c"), "native");
      assert.equal(route("(*CRLF)(?<=(ba|a))c"), "native");
    });
  });

  describe("patternCaseless()", () => {
    const mode = (source, opts = {}) =>
      patternCaseless(RegexParser.parse(source, opts), opts);

    it("returns the compile option's mode for a pattern without settings", () => {
      assert.isFalse(mode("ab"));
      assert.isTrue(mode("ab", {caseless: true}));
    });

    it("returns the mode of the settings that open the pattern", () => {
      assert.isTrue(mode("(?i)ab"));
      assert.isTrue(mode("(?m)(?i)ab"));
      assert.isFalse(mode("(?i)(?-i)ab"));
      assert.isFalse(mode("(?-i)ab", {caseless: true}));
      assert.isFalse(mode("(?^)ab", {caseless: true}));
    });

    it("skips the start options before the opening settings", () => {
      assert.isTrue(mode("(*UTF)(*CRLF)(?i)ab"));
    });

    it("returns the mode of a pattern that is only a setting", () => {
      assert.isTrue(mode("(?i)"));
      assert.isFalse(mode("(?-i)", {caseless: true}));
    });

    it("returns the shared mode when later settings don't change it", () => {
      assert.isTrue(mode("(?i)a(?i)b(?i:c)(?s)."));
      assert.isFalse(mode("a(?-i)b(?^:c)(?m:^)"));
    });

    it("returns null when a later setting changes the mode", () => {
      assert.isNull(mode("a(?i)b"));
      assert.isNull(mode("(?:(?i)a)b"));
      assert.isNull(mode("(?i)a(?-i)b"));
      assert.isNull(mode("(?i)a(?^)b"));
      assert.isNull(mode("a(?-i)b", {caseless: true}));
    });

    it("returns null when a setting opens one of the top-level branches", () => {
      assert.isNull(mode("(?i)a|b"));
    });

    it("returns null when an option group changes the mode", () => {
      assert.isNull(mode("(?i:a)"));
      assert.isNull(mode("(?i)(?-i:a)b"));
      assert.isNull(mode("(?^:a)b", {caseless: true}));
    });
  });

  describe("walkAst()", () => {
    const visitedTypes = (source) => {
      const types = [];

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      walkAst(RegexParser.parse(source), (node) => types.push(node.type));

      return types;
    };

    it("visits a leaf pattern", () => {
      assert.deepEqual(visitedTypes("a"), ["literal"]);
    });

    it("visits alternation branches in order", () => {
      assert.deepEqual(visitedTypes("a|b"), [
        "alternation",
        "literal",
        "literal",
      ]);
    });

    it("visits atomic group content", () => {
      assert.deepEqual(visitedTypes("(?>a)"), ["atomicGroup", "literal"]);
    });

    it("visits branch reset group content", () => {
      assert.deepEqual(visitedTypes("(?|(a))"), [
        "branchResetGroup",
        "group",
        "literal",
      ]);
    });

    it("visits concatenation items in order", () => {
      assert.deepEqual(visitedTypes("ab"), [
        "concatenation",
        "literal",
        "literal",
      ]);
    });

    it("visits conditional assertion condition, yes and no branches", () => {
      assert.deepEqual(visitedTypes("(?(?=x)a|b)"), [
        "conditional",
        "lookaround",
        "literal",
        "literal",
        "literal",
      ]);
    });

    it("visits conditional group condition branches only", () => {
      assert.deepEqual(visitedTypes("(x)(?(1)a|b)"), [
        "concatenation",
        "group",
        "literal",
        "conditional",
        "literal",
        "literal",
      ]);
    });

    it("visits conditional without no branch", () => {
      assert.deepEqual(visitedTypes("(?(?=x)a)"), [
        "conditional",
        "lookaround",
        "literal",
        "literal",
      ]);
    });

    it("visits group content after the group itself", () => {
      assert.deepEqual(visitedTypes("(ab)"), [
        "group",
        "concatenation",
        "literal",
        "literal",
      ]);
    });

    it("skips the content of a node that visit returns false for", () => {
      const types = [];

      walkAst(RegexParser.parse("(?=a)(b)"), (node) => {
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        types.push(node.type);

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        return node.type !== "lookaround";
      });

      assert.deepEqual(types, [
        "concatenation",
        "lookaround",
        "group",
        "literal",
      ]);
    });

    it("visits lookaround content", () => {
      assert.deepEqual(visitedTypes("(?=a)"), ["lookaround", "literal"]);
    });

    it("visits non-capturing group content", () => {
      assert.deepEqual(visitedTypes("(?:a)"), ["nonCapturingGroup", "literal"]);
    });

    it("visits option group content", () => {
      assert.deepEqual(visitedTypes("(?i:a)"), ["optionGroup", "literal"]);
    });

    it("visits quantifier item", () => {
      assert.deepEqual(visitedTypes("a+"), ["quantifier", "literal"]);
    });

    it("visits script run content", () => {
      assert.deepEqual(visitedTypes("(*script_run:a)"), [
        "scriptRun",
        "literal",
      ]);
    });
  });
});
