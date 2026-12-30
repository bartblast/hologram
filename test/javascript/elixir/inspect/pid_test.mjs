"use strict";

import {
  assert,
  defineRuntimeGlobals,
  inspectOptsFixture,
} from "../../support/helpers.mjs";

import Elixir_Inspect_PID from "../../../../assets/js/elixir/inspect/pid.mjs";
import NodeTable from "../../../../assets/js/erts/node_table.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("Elixir_Inspect_PID", () => {
  describe("inspect/2", () => {
    const inspect = Elixir_Inspect_PID["inspect/2"];

    it("gives the text, whatever the options are", () => {
      const term = Type.pid(NodeTable.CLIENT_NODE, [
        11,
        222,
        NodeTable.clientCreation,
      ]);
      const expected = Type.bitstring("#PID<0.11.222>");

      assert.deepStrictEqual(inspect(term, inspectOptsFixture()), expected);
      assert.deepStrictEqual(inspect(term, Type.nil()), expected);
    });
  });
});
