"use strict";

import {
  assert,
  assertTermRefused,
  buildArgumentErrorMsg,
  defineRuntimeGlobals,
  identifierFixtures,
  inspectOptsFixture,
} from "../../support/helpers.mjs";

import * as Elixir_Inspect_Reference from "../../../../assets/js/elixir/inspect/reference.mjs";
import NodeTable from "../../../../assets/js/erts/node_table.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/elixir/inspect/reference_test.exs
// Always update both together.

describe("Elixir_Inspect_Reference", () => {
  describe("inspect/2", () => {
    const inspect = Elixir_Inspect_Reference["inspect/2"];

    it("gives the text, whatever the options are", () => {
      const term = Type.reference(
        NodeTable.CLIENT_NODE,
        NodeTable.clientCreation,
        [3, 1, 1],
      );
      const expected = Type.bitstring("#Reference<0.1.1.3>");

      assert.deepStrictEqual(inspect(term, inspectOptsFixture()), expected);
      assert.deepStrictEqual(inspect(term, Type.nil()), expected);
    });

    it("raises ArgumentError for a term of another type", () => {
      const {pid, port} = identifierFixtures();

      for (const term of [Type.atom("a"), pid, port]) {
        assertTermRefused(
          "Inspect.Reference",
          inspect,
          [term, inspectOptsFixture()],
          {
            errorType: "ArgumentError",
            message: buildArgumentErrorMsg(1, "not a reference"),
            frames: [
              ["erlang", "ref_to_list", [term]],
              ["Inspect.Reference", "inspect", 2],
            ],
          },
        );
      }
    });
  });
});
