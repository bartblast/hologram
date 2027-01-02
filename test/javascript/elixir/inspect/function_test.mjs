"use strict";

import {
  assert,
  assertTermRefused,
  buildArgumentErrorMsg,
  contextFixture,
  defineRuntimeGlobals,
  identifierFixtures,
  inspectOptsFixture,
} from "../../support/helpers.mjs";

import * as Elixir_Inspect_Function from "../../../../assets/js/elixir/inspect/function.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/elixir/inspect/function_test.exs
// Always update both together.
//
// More documents are compared with Elixir's in test/elixir/hologram/compiler/bytecode/differential/inspect_test.exs.

describe("Elixir_Inspect_Function", () => {
  describe("inspect/2", () => {
    const inspect = Elixir_Inspect_Function["inspect/2"];

    it("gives the text, whatever the options are", () => {
      const fun = Type.functionCapture("String", "trim", 1, contextFixture());
      const expected = Type.bitstring("&String.trim/1");

      assert.deepStrictEqual(inspect(fun, inspectOptsFixture()), expected);
      assert.deepStrictEqual(inspect(fun, Type.nil()), expected);
    });

    it("raises ArgumentError for a term of another type", () => {
      for (const term of [
        Type.atom("a"),
        ...Object.values(identifierFixtures()),
      ]) {
        assertTermRefused(
          "Inspect.Function",
          inspect,
          [term, inspectOptsFixture()],
          {
            errorType: "ArgumentError",
            message: buildArgumentErrorMsg(1, "not a fun"),
            frames: [
              ["erlang", "fun_info", [term]],
              ["Inspect.Function", "inspect", 2],
            ],
          },
        );
      }
    });
  });
});
