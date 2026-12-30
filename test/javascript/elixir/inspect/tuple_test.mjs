"use strict";

import {
  assert,
  assertBoxedError,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
  inspectOptsFixture,
} from "../../support/helpers.mjs";

import Elixir_Inspect_Tuple from "../../../../assets/js/elixir/inspect/tuple.mjs";
import InspectAlgebra from "../../../../assets/js/inspect_algebra.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// The documents are also compared with Elixir's in
// test/elixir/hologram/compiler/bytecode/differential/inspect_test.exs.

describe("Elixir_Inspect_Tuple", () => {
  describe("inspect/2", () => {
    const inspect = Elixir_Inspect_Tuple["inspect/2"];

    it("gives the document and the options with what is left of the limit", () => {
      const opts = inspectOptsFixture({limit: Type.integer(10)});
      const result = inspect(
        Type.tuple([Type.integer(1), Type.integer(2)]),
        opts,
      );

      assert.equal(
        InspectAlgebra.format(Type.tupleGet(result, 0), 80),
        "{1, 2}",
      );

      assert.deepStrictEqual(
        Type.tupleGet(result, 1),
        inspectOptsFixture({limit: Type.integer(8)}),
      );
    });

    it("raises FunctionClauseError for options that aren't an %Inspect.Opts{}", () => {
      const args = [
        Type.tuple([Type.integer(1), Type.integer(2)]),
        Type.list(),
      ];

      assertBoxedError(
        () => inspect(...args),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Inspect.Tuple.inspect/2", args),
      );
    });
  });
});
