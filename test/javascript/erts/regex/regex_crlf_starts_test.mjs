"use strict";

import {assert, defineRuntimeGlobals} from "../../support/helpers.mjs";

import RegexParser from "../../../../assets/js/erts/regex/regex_parser.mjs";

defineRuntimeGlobals();

// The parser calls putCrlfStarts(), which puts the start option in front.
const skips = (source, opts = {}) => {
  const {items = []} = RegexParser.parse(source, {newline: "crlf", ...opts});

  return items.some(({name}) => name === "skipsStartInsideCrlf");
};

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

    it("doesn't take an escape or a range over a newline for an explicit one", () => {
      assert.isTrue(skips("\\sb"));
      assert.isTrue(skips("\\Rb"));
      assert.isTrue(skips("\\vb"));
      assert.isTrue(skips("[\\s]b"));
      assert.isTrue(skips("[[:space:]]b"));
      assert.isTrue(skips("[\\x05-\\x20]b"));
    });

    it("is true for an explicit newline when every branch starts with ^", () => {
      assert.isTrue(skips("^\\n"));
      assert.isTrue(skips("^\\n|^a"));
      assert.isTrue(skips("(^\\n)"));
      assert.isTrue(skips("(?>^)\\n"));
      assert.isTrue(skips("(?i:^)\\n"));
      assert.isTrue(skips("(?|^)\\n"));
      assert.isTrue(skips("(?:^)+\\n"));
      assert.isTrue(skips("(?i)^\\n"));
      assert.isTrue(skips("a{0}^\\n"));
      assert.isTrue(skips("(*MARK:a)^\\n"));
      assert.isTrue(skips("(?(DEFINE)a)^\\n"));
      assert.isTrue(skips("(?=^)\\s\\n{0}"));
      assert.isTrue(skips("(?(?=^)^\\n|a)"));
      assert.isFalse(skips("^\\n|a"));
      assert.isFalse(skips("(?:^)?\\n"));
      assert.isFalse(skips("(?!^)\\n"));
      assert.isFalse(skips("(?<=^)\\n"));
      assert.isFalse(skips("(?:)^\\n"));
      assert.isFalse(skips("()\\n"));
      assert.isFalse(skips("(?(?=a)^\\n|^)"));
      assert.isFalse(skips("(a)?(?(1)^\\n|^)"));
      assert.isFalse(skips("(*F:x)^\\n|^\\n"));
      assert.isFalse(skips("(*ACCEPT:x)^\\n|^\\n"));
      assert.isTrue(skips("(*COMMIT:x)^\\n"));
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
      assert.isFalse(skips("(?=^)\\n"));
      assert.isFalse(skips("(?=^)\\n|(?=^)(\\n)"));
      assert.isFalse(skips("(?=^)(?!a)[\\n]"));
      assert.isFalse(skips("(?=^)$\\K(?i)(?:)\\n+"));
      assert.isFalse(skips("(?=^)(?(DEFINE)a)\\n"));
      assert.isFalse(skips("(?=^)(?(?=a)\\n|\\n)"));
      assert.isFalse(skips("(?=a|^b){0}\\n"));
      assert.isTrue(skips("(?=^)(?:\\n|a)"));
      assert.isTrue(skips("(?=^)\\n|^a"));
      assert.isTrue(skips("(?=^)\\n?\\n"));
      assert.isTrue(skips("(?=^)a{0}\\n"));
      assert.isTrue(skips("(?=^)[\\n\\n]"));
      assert.isTrue(skips("(?=^)^\\n"));
      assert.isTrue(skips("(?=^)(?(?=a)\\n)"));
      assert.isTrue(skips("(?=a|^b){0}(?:\\n|a)"));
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
      assert.isTrue(skips("(?(DEFINE)a)+^\\n"));
      assert.isTrue(skips("(?(VERSION>=99)a)^\\n"));
      assert.isFalse(skips("(?(VERSION>=99)a|^)\\n"));
      assert.isFalse(skips("(?(VERSION>=10)^)\\n"));
    });

    it("doesn't count .* in a possessive repeat with a counted number of times", () => {
      assert.isTrue(skips("(?:.*)++\\n"));
      assert.isTrue(skips("(?:.*){1,2}\\n"));
      assert.isFalse(skips("(?:.*){1}+\\n"));
      assert.isFalse(skips("(?:.*){2,}+\\n"));
      assert.isTrue(skips("(?:^){2}+\\n"));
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
  });
});
