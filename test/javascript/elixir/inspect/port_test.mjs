"use strict";

import {
  assert,
  assertTermRefused,
  buildArgumentErrorMsg,
  defineRuntimeGlobals,
  identifierFixtures,
  inspectOptsFixture,
} from "../../support/helpers.mjs";

import Elixir_Inspect_Port from "../../../../assets/js/elixir/inspect/port.mjs";
import NodeTable from "../../../../assets/js/erts/node_table.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// Client-only: it calls the hand port with a term of the client's own node. The text is compared with Elixir's
// in test/elixir/hologram/ex_js_consistency/interpreter/inspect_test.exs.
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

    it("raises ArgumentError for a term of another type", () => {
      const {pid, reference} = identifierFixtures();

      for (const term of [Type.atom("a"), pid, reference]) {
        assertTermRefused(
          "Inspect.Port",
          inspect,
          [term, inspectOptsFixture()],
          {
            errorType: "ArgumentError",
            message: buildArgumentErrorMsg(1, "not a port"),
            frames: [
              ["erlang", "port_to_list", [term]],
              ["Inspect.Port", "inspect", 2],
            ],
          },
        );
      }
    });
  });
});
