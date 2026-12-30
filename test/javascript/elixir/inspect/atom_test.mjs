"use strict";

import {
  assert,
  assertBoxedError,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
  inspectOptsFixture,
} from "../../support/helpers.mjs";

import Elixir_Inspect_Atom from "../../../../assets/js/elixir/inspect/atom.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// The documents are also compared with Elixir's in
// test/elixir/hologram/compiler/bytecode/differential/inspect_test.exs.

describe("Elixir_Inspect_Atom", () => {
  describe("inspect/2", () => {
    const inspect = Elixir_Inspect_Atom["inspect/2"];

    it("gives the text", () => {
      assert.deepStrictEqual(
        inspect(Type.atom("a b"), inspectOptsFixture()),
        Type.bitstring(':"a b"'),
      );
    });

    it("raises FunctionClauseError for options that aren't an %Inspect.Opts{}", () => {
      const args = [Type.atom("a b"), Type.list()];

      assertBoxedError(
        () => inspect(...args),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Inspect.Atom.inspect/2", args),
      );
    });
  });
});
