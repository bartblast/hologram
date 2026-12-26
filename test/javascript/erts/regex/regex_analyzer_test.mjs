"use strict";

import {assert, defineRuntimeGlobals} from "../../support/helpers.mjs";

import RegexAnalyzer, {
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

    it("routes negated compound property class member to the interpreter", () => {
      assert.equal(route("[\\P{Xan}]", {unicode: true}), "interpreted");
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

    it("routes match limit start option to interpreted", () => {
      assert.equal(route("(*LIMIT_MATCH=100)a"), "interpreted");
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

    it("routes group in a lookbehind that tries a shorter branch first to interpreted", () => {
      assert.equal(route("(?<=(a|ba))c"), "interpreted");
      assert.equal(route("(?<=(?:a|ba)(c))d|(?<=((?:a|ba)c))d"), "interpreted");
      assert.equal(route("(?<=(?:(a)|(ba)))c"), "interpreted");
    });

    it("routes group in a lookbehind with longer branches first to native", () => {
      assert.equal(route("(?<=(ba|a))c"), "native");
      assert.equal(route("(?<=(ba|[a]|\\b))c"), "native");
      assert.equal(route("(?<=(a|b))c"), "native");
      assert.equal(route("(?<=(?:(a)|(b)))c"), "native");
    });

    it("routes group in a lookbehind with branches that end in different literals to native", () => {
      assert.equal(route("(?<=(Mr|Mrs|Dr)\\.)x"), "native");
      assert.equal(route("(?<=(\\$|USD))\\d"), "native");
    });

    it("routes group in a lookbehind with branches that can end in the same character to interpreted", () => {
      assert.equal(route("(?<=(a|bA))c"), "interpreted");
      assert.equal(route("(?<=(ſ|as))c"), "interpreted");
      assert.equal(route("(?<=(a|b\\w))c"), "interpreted");
    });

    it("routes group in a lookbehind with literal branches that V8 can reorder to interpreted", () => {
      assert.equal(route("(?<=(x|ba|a))c"), "interpreted");
    });

    it("routes group in a lookbehind with top-level branches of different lengths to native", () => {
      assert.equal(route("(?<=(a)|(ba))c"), "native");
    });

    it("routes group in a lookbehind with a greedy quantifier to native", () => {
      assert.equal(route("(?<=(\\d{1,3}))px"), "native");
      assert.equal(route("(?<=\\$(\\d{1,3}))\\.\\d+"), "native");
      assert.equal(route("(?<=x(a)?)b"), "native");
      assert.equal(route("(?<=x(a\\d?)?)b"), "native");
      assert.equal(route("(?<=(?:ab){1,2}(c))d"), "native");
    });

    it("routes group in a lookbehind with a lazy quantifier to interpreted", () => {
      assert.equal(route("(?<=(b??a))c"), "interpreted");
      assert.equal(route("(?<=(a)??)c"), "interpreted");
      assert.equal(route("(?<=(a)b??)c"), "interpreted");
    });

    it("routes group in a lookbehind with a variable quantifier and the ungreedy option to interpreted", () => {
      assert.equal(route("(?<=(a{1,2}))c", {ungreedy: true}), "interpreted");
      assert.equal(route("(?U)(?<=(a{1,2}))c"), "interpreted");
    });

    it("routes group in a lookbehind with a fixed quantifier and the ungreedy option to native", () => {
      assert.equal(route("(?<=(a{2}))c", {ungreedy: true}), "native");
    });

    it("routes group in a lookbehind with two parts of varying length to interpreted", () => {
      assert.equal(route("(?<=(\\d{1,2})(\\d{1,2}))x"), "interpreted");
      assert.equal(route("(?<=\\d{1,2}(\\d{1,2}))x"), "interpreted");
      assert.equal(route("(?<=(?:a?){2}(b?))x"), "interpreted");
    });

    it("routes group in a lookbehind with only fixed lengths from the group on to native", () => {
      assert.equal(route("(?<=\\d{1,2}\\w??(b)c)x"), "native");
    });

    it("routes repeated group in a lookbehind to interpreted", () => {
      assert.equal(route("(?<=(\\d){2})x"), "interpreted");
      assert.equal(route("(?<=(?:(a)|b){2})x"), "interpreted");
    });

    it("routes optional group that can match nothing in a lookbehind to interpreted", () => {
      assert.equal(route("(?<=(a?)?)x"), "interpreted");
    });

    it("routes atomic group next to or around a group in a lookbehind to interpreted", () => {
      assert.equal(route("(?<=(?>(a)))x"), "interpreted");
      assert.equal(route("(?<=(?>a)(b))c"), "interpreted");
      assert.equal(route("(?<=(a)(?>b))c"), "interpreted");
    });

    it("routes group in a lookbehind that can also match at the subject start to native", () => {
      assert.equal(route("(?<=(^|\\s))#"), "native");
      assert.equal(route("(?<=(\\A|, ?))a"), "native");
    });

    it("routes group in a lookbehind that can also match at a line start to interpreted", () => {
      assert.equal(route("(?<=(^|\\s))#", {multiline: true}), "interpreted");
      assert.equal(route("(?m)(?<=(^|\\s))#"), "interpreted");
    });

    it("routes group in a lookbehind that can match nothing at the subject start in two ways to interpreted", () => {
      assert.equal(route("(?<=(^|\\s?))#"), "interpreted");
    });

    it("routes backreference next to a group in a lookbehind by the other parts", () => {
      assert.equal(route("(a|ab)(?<=(b)\\1)c"), "native");
      assert.equal(route("(a|ab)(?<=(b\\1))c"), "native");
    });

    it("routes backreference and another part of varying length in a lookbehind to interpreted", () => {
      assert.equal(route("(a|ab)(?<=(b?)\\1)c"), "interpreted");
    });

    it("routes group in a lookahead in a lookbehind by the lookbehind's parts", () => {
      assert.equal(route("(?<=(?=(a|ab))a)b"), "native");
      assert.equal(route("(?<=(?=(a|ab))ab?)b"), "native");
    });

    it("routes group in a lookahead in a lookbehind with a lazy quantifier to interpreted", () => {
      assert.equal(route("(?<=(?=(a|ab))a.??)b"), "interpreted");
    });

    it("routes lookbehind with a group nested in a lookaround to interpreted", () => {
      assert.equal(route("(?=(?<=(a|ba))c)"), "interpreted");
      assert.equal(route("(?<=(?<=(a|ba))c)d"), "interpreted");
      assert.equal(route("(?!(?<=(a|ba))c\\1)"), "interpreted");
    });

    it("routes lookbehind without a visible capture to native", () => {
      assert.equal(route("(?<=a|ba)c"), "native");
      assert.equal(route("(?<=(?:a|ba))c"), "native");
      assert.equal(route("(?<=a??b??)c"), "native");
      assert.equal(route("(?<!(a|ba))c"), "native");
      assert.equal(route("(?<=(?!(a|ba))a??)c"), "native");
      assert.equal(route("(a|ba)(?<=b??a)c"), "native");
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
