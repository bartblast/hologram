"use strict";

import {
  assert,
  contextFixture,
  defineRuntimeGlobals,
  inspectOptsFixture,
} from "../../support/helpers.mjs";

import Elixir_Inspect_Function from "../../../../assets/js/elixir/inspect/function.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// The documents are also compared with Elixir's in
// test/elixir/hologram/compiler/bytecode/differential/inspect_test.exs.

describe("Elixir_Inspect_Function", () => {
  describe("inspect/2", () => {
    const inspect = Elixir_Inspect_Function["inspect/2"];

    it("gives the text, whatever the options are", () => {
      const fun = Type.functionCapture("String", "trim", 1, contextFixture());
      const expected = Type.bitstring("&String.trim/1");

      assert.deepStrictEqual(inspect(fun, inspectOptsFixture()), expected);
      assert.deepStrictEqual(inspect(fun, Type.nil()), expected);
    });
  });
});
