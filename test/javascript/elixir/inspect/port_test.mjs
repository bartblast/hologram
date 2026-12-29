"use strict";

import {
  assert,
  defineRuntimeGlobals,
  inspectOptsFixture,
} from "../../support/helpers.mjs";

import Elixir_Inspect_Port from "../../../../assets/js/elixir/inspect/port.mjs";
import NodeTable from "../../../../assets/js/erts/node_table.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("Elixir_Inspect_Port", () => {
  describe("inspect/2", () => {
    const inspect = Elixir_Inspect_Port["inspect/2"];

    it("gives the text, whatever the options are", () => {
      const term = Type.port(NodeTable.CLIENT_NODE, [
        11,
        NodeTable.clientCreation,
      ]);
      const expected = Type.bitstring("#Port<0.11>");

      assert.deepStrictEqual(inspect(term, inspectOptsFixture()), expected);
      assert.deepStrictEqual(inspect(term, Type.nil()), expected);
    });
  });
});
