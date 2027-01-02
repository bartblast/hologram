"use strict";

import {
  assert,
  assertTermRefused,
  buildArgumentErrorMsg,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
  identifierFixtures,
  inspectOptsFixture,
} from "../../support/helpers.mjs";

import * as Elixir_Inspect_Float from "../../../../assets/js/elixir/inspect/float.mjs";
import InspectAlgebra from "../../../../assets/js/inspect_algebra.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/elixir/inspect/float_test.exs
// Always update both together.
//
// More documents are compared with Elixir's in test/elixir/hologram/compiler/bytecode/differential/inspect_test.exs.

describe("Elixir_Inspect_Float", () => {
  describe("inspect/2", () => {
    const inspect = Elixir_Inspect_Float["inspect/2"];

    it("gives the text", () => {
      assert.deepStrictEqual(
        inspect(Type.float(1), inspectOptsFixture()),
        Type.bitstring("1.0"),
      );
    });

    it("colors the text", () => {
      const opts = inspectOptsFixture({
        syntax_colors: Type.keywordList([
          [Type.atom("number"), Type.atom("red")],
        ]),
      });

      assert.equal(
        InspectAlgebra.format(inspect(Type.float(1), opts), 80),
        "\x1b[31m1.0\x1b[0m",
      );
    });

    it("raises FunctionClauseError for options that aren't an %Inspect.Opts{}", () => {
      const args = [Type.bitstring("1.0"), Type.atom("number"), Type.list()];

      assertTermRefused(
        "Inspect.Float",
        inspect,
        [Type.float(1), Type.list()],
        {
          errorType: "FunctionClauseError",
          message: buildFunctionClauseErrorMsg(
            "Inspect.Algebra.color_doc/3",
            args,
          ),
          frames: [
            ["Inspect.Algebra", "color_doc", args],
            ["my_module", "my_fun", 1],
          ],
        },
      );
    });

    it("raises ArgumentError for a term of another type", () => {
      for (const term of [
        Type.atom("a"),
        ...Object.values(identifierFixtures()),
      ]) {
        assertTermRefused(
          "Inspect.Float",
          inspect,
          [term, inspectOptsFixture()],
          {
            errorType: "ArgumentError",
            message: buildArgumentErrorMsg(1, "not a number"),
            frames: [
              ["erlang", "abs", [term]],
              ["Inspect.Float", "inspect", 2],
            ],
          },
        );
      }
    });

    it("gives the text of an integer that prints like a whole float", () => {
      for (const [value, expected] of [
        [-1n, "-1.0"],
        [9_007_199_254_740_993n, "9007199254740993.0"],
      ]) {
        assert.deepStrictEqual(
          inspect(Type.integer(value), inspectOptsFixture()),
          Type.bitstring(expected),
        );
      }
    });

    it("raises ArgumentError for any other integer", () => {
      for (const value of [0n, 10_000_000_000_000_000n]) {
        const term = Type.integer(value);

        assertTermRefused(
          "Inspect.Float",
          inspect,
          [term, inspectOptsFixture()],
          {
            errorType: "ArgumentError",
            message: buildArgumentErrorMsg(1, "not a float"),
            frames: [
              [
                "erlang",
                "float_to_list",
                [term, Type.list([Type.atom("short")])],
              ],
              ["Inspect.Float", "inspect", 2],
            ],
          },
        );
      }
    });
  });
});
