"use strict";

import {
  assert,
  defineRuntimeGlobals,
  inspectOptsFixture,
} from "../../support/helpers.mjs";

import Elixir_Inspect_Reference from "../../../../assets/js/elixir/inspect/reference.mjs";
import NodeTable from "../../../../assets/js/erts/node_table.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("Elixir_Inspect_Reference", () => {
  describe("inspect/2", () => {
    const inspect = Elixir_Inspect_Reference["inspect/2"];

    it("gives the text, whatever the options are", () => {
      const term = Type.reference(
        NodeTable.CLIENT_NODE,
        NodeTable.clientCreation,
        [3, 2, 1],
      );
      const expected = Type.bitstring("#Reference<0.1.2.3>");

      assert.deepStrictEqual(inspect(term, inspectOptsFixture()), expected);
      assert.deepStrictEqual(inspect(term, Type.nil()), expected);
    });
  });
});
