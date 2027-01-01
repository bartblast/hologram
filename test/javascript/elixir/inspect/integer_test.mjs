"use strict";

import {
  assert,
  assertBoxedError,
  assertTermRefused,
  buildArgumentErrorMsg,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
  identifierFixtures,
  inspectOptsFixture,
  withQueryTermFixture,
} from "../../support/helpers.mjs";

import * as Elixir_Inspect_Integer from "../../../../assets/js/elixir/inspect/integer.mjs";
import InspectAlgebra from "../../../../assets/js/inspect_algebra.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/elixir/inspect/integer_test.exs
// Always update both together.
//
// More documents are compared with Elixir's in test/elixir/hologram/compiler/bytecode/differential/inspect_test.exs.

describe("Elixir_Inspect_Integer", () => {
  describe("inspect/2", () => {
    const inspect = Elixir_Inspect_Integer["inspect/2"];

    it("gives the text", () => {
      assert.deepStrictEqual(
        inspect(
          Type.integer(255),
          inspectOptsFixture({base: Type.atom("hex")}),
        ),
        Type.bitstring("0xFF"),
      );
    });

    it("colors the text", () => {
      const opts = inspectOptsFixture({
        syntax_colors: Type.keywordList([
          [Type.atom("number"), Type.atom("red")],
        ]),
      });

      assert.equal(
        InspectAlgebra.format(inspect(Type.integer(255), opts), 80),
        "\x1b[31m255\x1b[0m",
      );
    });

    it("raises FunctionClauseError for options that aren't an %Inspect.Opts{}", () => {
      const args = [Type.integer(255), Type.list()];

      assertBoxedError(
        () => inspect(...args),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Inspect.Integer.inspect/2", args),
      );
    });

    it("raises FunctionClauseError for an %Inspect.Opts{} without its fields", () => {
      const args = [Type.integer(255), Type.struct("Inspect.Opts", [])];

      assertBoxedError(
        () => inspect(...args),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Inspect.Integer.inspect/2", args),
      );
    });

    it("raises ArgumentError for a term of another type", () => {
      const opts = inspectOptsFixture({base: Type.atom("hex")});

      for (const term of [
        Type.atom("a"),
        ...Object.values(identifierFixtures()),
      ]) {
        assertTermRefused("Inspect.Integer", inspect, [term, opts], {
          errorType: "ArgumentError",
          message: buildArgumentErrorMsg(1, "not an integer"),
          frames: [
            ["erlang", "integer_to_binary", [term, Type.integer(16)]],
            ["Inspect.Integer", "inspect", 2],
          ],
        });
      }
    });

    // Client-only: the server has no query terms, only their structs.
    it("refuses a query term with its struct in the error", () => {
      withQueryTermFixture(({struct, term}) => {
        assertTermRefused(
          "Inspect.Integer",
          inspect,
          [term, inspectOptsFixture()],
          {
            errorType: "ArgumentError",
            message: buildArgumentErrorMsg(1, "not an integer"),
            frames: [
              ["erlang", "integer_to_binary", [struct, Type.integer(10)]],
              ["Inspect.Integer", "inspect", 2],
            ],
          },
        );
      });
    });

    // Client-only: the server has no query terms, only their structs.
    it("refuses wrong options with the structs of query terms in the error", () => {
      withQueryTermFixture(({struct, term}) => {
        for (const [args, boxedArgs] of [
          [
            [term, Type.list()],
            [struct, Type.list()],
          ],
          [
            [Type.integer(1), term],
            [Type.integer(1), struct],
          ],
        ]) {
          assertTermRefused("Inspect.Integer", inspect, args, {
            errorType: "FunctionClauseError",
            message: buildFunctionClauseErrorMsg(
              "Inspect.Integer.inspect/2",
              boxedArgs,
            ),
            frames: [
              ["Inspect.Integer", "inspect", boxedArgs],
              ["my_module", "my_fun", 1],
            ],
          });
        }
      });
    });
  });
});
