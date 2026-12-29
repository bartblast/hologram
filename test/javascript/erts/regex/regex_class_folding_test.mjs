"use strict";

import {assert, defineRuntimeGlobals} from "../../support/helpers.mjs";

import {foldClassOperations} from "../../../../assets/js/erts/regex/regex_class_folding.mjs";
import RegexParser from "../../../../assets/js/erts/regex/regex_parser.mjs";

defineRuntimeGlobals();

const everything = (to) => ({
  type: "class",
  negated: false,
  items: [{type: "range", from: 0, to}],
});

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

const fold = (ast, {caseless = false, ucp = false, unicode = true} = {}) =>
  foldClassOperations(ast, {caseless}, {ucp, unicode});

// eslint-disable-next-line hologram/no-term-field-access -- not a term
const isFolded = (node, opts) => fold(node, opts).type === "class";

describe("RegexClassFolding", () => {
  describe("foldClassOperations()", () => {
    const either = operation("or", "[^a]", "[a]");

    it("replaces an operation that matches everything", () => {
      assert.deepEqual(fold(either), everything(0x10ffff));
      assert.deepEqual(fold(either, {unicode: false}), everything(0xff));
    });

    it("leaves an operation alone that PCRE2 doesn't fold", () => {
      const compound = operation("or", "[\\x{100}]", "[^\\x{100}]");

      assert.deepEqual(fold(structuredClone(compound)), compound);
    });

    it("applies the folding rules", () => {
      const all = "[\\x{0}-\\x{10ffff}]";
      const none = "[^\\x{0}-\\x{10ffff}]";

      const cases = [
        [operation("or", all), true],
        [operation("or", "[^a]"), false],
        [operation("or", "[\\x{100}]", all), true],
        [operation("and", all, all), true],
        [operation("and", all, "[^a]"), false],
        [operation("not", operation("and", "[a]", "[^a]")), true],
        [operation("not", operation("or", "[a]", none)), false],
        [operation("subtract", all, none), true],
        [operation("not", operation("subtract", "[a]", "[a]")), true],
        [operation("xor", "[^a]", "[a]"), true],
        [operation("xor", all, all), false],
        [operation("not", operation("xor", "[a]", "[a]")), true],
      ];

      for (const [node, expected] of cases) {
        assert.equal(isFolded(node), expected, JSON.stringify(node));
      }
    });

    it("takes a negated set for all high characters outside Unicode mode", () => {
      const opts = {unicode: false};
      const halves = operation("or", "[\\x{0}-\\x{7f}]", "[\\x{80}-\\x{ff}]");

      assert.isTrue(isFolded(operation("or", "[\\D]", "[\\d]"), opts));
      assert.isTrue(isFolded(operation("or", "[\\x{0}-\\x{ff}]"), opts));
      assert.isFalse(isFolded(halves, opts));
    });

    it("applies caseless and ucp", () => {
      const letter = operation("or", "[^k]", "[k]");
      const word = operation("or", "[\\w]", "[\\W]");

      assert.isTrue(isFolded(structuredClone(letter)));
      assert.isFalse(isFolded(letter, {caseless: true}));
      assert.isTrue(isFolded(structuredClone(word)));
      assert.isFalse(isFolded(word, {ucp: true}));
    });

    it("applies an option setting up to the end of its group", () => {
      const letter = operation("or", "[^k]", "[k]");
      const ast = RegexParser.parse("((?i)a|b)c(?i:d)", {});
      const [group, , optionGroup] = ast.items;

      group.content.branches[1] = structuredClone(letter);
      ast.items[1] = structuredClone(letter);
      optionGroup.content = structuredClone(letter);

      fold(ast);

      assert.deepEqual(group.content.branches[1], letter);
      assert.deepEqual(ast.items[1], everything(0x10ffff));
      assert.deepEqual(optionGroup.content, letter);
    });
  });
});
