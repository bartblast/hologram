"use strict";

import {
  assert,
  assertBoxedError,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
  inspectOptsFixture,
} from "../../support/helpers.mjs";

import Elixir_Inspect_Float from "../../../../assets/js/elixir/inspect/float.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// The documents are also compared with Elixir's in
// test/elixir/hologram/compiler/bytecode/differential/inspect_test.exs.

describe("Elixir_Inspect_Float", () => {
  describe("inspect/2", () => {
    const inspect = Elixir_Inspect_Float["inspect/2"];

    it("gives the text", () => {
      assert.deepStrictEqual(
        inspect(Type.float(1), inspectOptsFixture()),
        Type.bitstring("1.0"),
      );
    });

    it("raises FunctionClauseError for options that aren't an %Inspect.Opts{}", () => {
      const args = [Type.float(1), Type.list()];

      assertBoxedError(
        () => inspect(...args),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Inspect.Float.inspect/2", args),
      );
    });
  });
});
