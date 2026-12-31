"use strict";

import {
  assert,
  assertBoxedError,
  buildFunctionClauseErrorMsg,
  buildKeyErrorMsg,
  defineRuntimeGlobals,
  inspectOptsFixture,
} from "../../support/helpers.mjs";

import Elixir_Inspect_Integer from "../../../../assets/js/elixir/inspect/integer.mjs";
import InspectAlgebra from "../../../../assets/js/inspect_algebra.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// The documents are also compared with Elixir's in
// test/elixir/hologram/compiler/bytecode/differential/inspect_test.exs.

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

    it("raises KeyError for an %Inspect.Opts{} without its fields", () => {
      const opts = Type.struct("Inspect.Opts", []);

      assertBoxedError(
        () => inspect(Type.integer(255), opts),
        "KeyError",
        buildKeyErrorMsg(Type.atom("base"), opts),
      );
    });
  });
});
