"use strict";

/* eslint-disable hologram/no-term-field-access -- NodeTable.data is a JS Map, not a term */

import {assert, defineRuntimeGlobals, sinon} from "../support/helpers.mjs";

import NodeTable from "../../../assets/js/erts/node_table.mjs";
import Utils from "../../../assets/js/utils.mjs";

defineRuntimeGlobals();

describe("NodeTable", () => {
  beforeEach(() => {
    NodeTable.reset();
  });

  describe("clientCreation", () => {
    it("is a 32-bit integer", () => {
      assert.isTrue(Number.isInteger(NodeTable.clientCreation));
      assert.isAtLeast(NodeTable.clientCreation, 4);
      assert.isAtMost(NodeTable.clientCreation, 2 ** 32 - 1);
    });

    it("is never one of the creations of the old external formats", async () => {
      const stub = sinon.stub(Utils, "randomUint32").returns(0);

      try {
        // The query makes a new copy of the module, which picks its creation again.
        const module =
          await import("../../../assets/js/erts/node_table.mjs?lowest-creation");

        assert.equal(module.default.clientCreation, 4);
      } finally {
        stub.restore();
      }
    });
  });

  describe("getLocalIncarnationId()", () => {
    it("returns 0 for client node with this page load's creation", () => {
      const result = NodeTable.getLocalIncarnationId(
        "hologram_client",
        NodeTable.clientCreation,
      );

      assert.equal(result, 0);
    });

    it("returns an auto-incremented ID for client node with creation 0", () => {
      const result = NodeTable.getLocalIncarnationId("hologram_client", 0);

      assert.equal(result, 1);
    });

    it("returns an auto-incremented ID for client node with another creation", () => {
      const result = NodeTable.getLocalIncarnationId("hologram_client", 7);

      assert.equal(result, 1);
      assert.deepStrictEqual(NodeTable.getNodeAndCreation(1), {
        node: "hologram_client",
        creation: 7,
      });
    });

    it("returns auto-incremented ID for server nodes", () => {
      const result1 = NodeTable.getLocalIncarnationId("server1", 0);
      const result2 = NodeTable.getLocalIncarnationId("server2", 0);

      assert.equal(result1, 1);
      assert.equal(result2, 2);
    });

    it("returns the same ID for the same node name and creation number", () => {
      const result1 = NodeTable.getLocalIncarnationId("server1", 2);
      const result2 = NodeTable.getLocalIncarnationId("server1", 2);

      assert.equal(result1, 1);
      assert.equal(result2, 1);
    });

    it("returns different IDs for the same node name but different creation number", () => {
      const result1 = NodeTable.getLocalIncarnationId("server1", 3);
      const result2 = NodeTable.getLocalIncarnationId("server1", 4);

      assert.equal(result1, 1);
      assert.equal(result2, 2);
    });
  });

  describe("getKnownNodes()", () => {
    it("returns an empty array when no node is registered", () => {
      assert.deepStrictEqual(NodeTable.getKnownNodes(), []);
    });

    it("returns the registered nodes, first registered first", () => {
      NodeTable.registerNode("server2");
      NodeTable.registerNode("server1");
      NodeTable.registerNode("server3");

      assert.deepStrictEqual(NodeTable.getKnownNodes(), [
        "server2",
        "server1",
        "server3",
      ]);
    });
  });

  describe("getNodeAndCreation()", () => {
    it("returns node and creation number for client node (localIncarnationId 0)", () => {
      const result = NodeTable.getNodeAndCreation(0);

      assert.deepEqual(result, {
        node: NodeTable.CLIENT_NODE,
        creation: NodeTable.clientCreation,
      });
    });

    it("returns node and creation number for server node", () => {
      NodeTable.getLocalIncarnationId("server1", 5);
      const localIncarnationId = NodeTable.getLocalIncarnationId("server2", 6);

      const result = NodeTable.getNodeAndCreation(localIncarnationId);

      assert.deepEqual(result, {node: "server2", creation: 6});
    });

    it("returns null for non-existent localIncarnationId", () => {
      const result = NodeTable.getNodeAndCreation(999);

      assert.equal(result, null);
    });
  });

  describe("hasLocalIncarnationId()", () => {
    it("returns true for client node with this page load's creation", () => {
      assert.isTrue(
        NodeTable.hasLocalIncarnationId(
          "hologram_client",
          NodeTable.clientCreation,
        ),
      );
    });

    it("returns true for a node and creation that have an ID", () => {
      NodeTable.getLocalIncarnationId("server1", 5);

      assert.isTrue(NodeTable.hasLocalIncarnationId("server1", 5));
    });

    it("returns false for a node or creation that has no ID, without giving it one", () => {
      NodeTable.getLocalIncarnationId("server1", 5);

      assert.isFalse(NodeTable.hasLocalIncarnationId("hologram_client", 0));
      assert.isFalse(NodeTable.hasLocalIncarnationId("server1", 6));
      assert.isFalse(NodeTable.hasLocalIncarnationId("server2", 5));

      assert.equal(NodeTable.data.size, 1);
      assert.equal(NodeTable.sequence, 1);
    });
  });

  describe("isLocal()", () => {
    it("returns true for client node with this page load's creation", () => {
      assert.isTrue(
        NodeTable.isLocal(NodeTable.CLIENT_NODE, NodeTable.clientCreation),
      );
    });

    it("returns false for client node with another creation", () => {
      const creation = (NodeTable.clientCreation ^ 1) >>> 0;

      assert.isFalse(NodeTable.isLocal(NodeTable.CLIENT_NODE, creation));
    });

    it("returns false for client node with creation 0", () => {
      assert.isFalse(NodeTable.isLocal(NodeTable.CLIENT_NODE, 0));
    });

    it("returns false for another node with this page load's creation", () => {
      assert.isFalse(NodeTable.isLocal("server1", NodeTable.clientCreation));
    });
  });

  describe("registerNode()", () => {
    it("registers a node once, at its first place", () => {
      NodeTable.registerNode("server1");
      NodeTable.registerNode("server2");
      NodeTable.registerNode("server1");

      assert.deepStrictEqual(NodeTable.getKnownNodes(), ["server1", "server2"]);
    });

    it("doesn't register the client node", () => {
      NodeTable.registerNode(NodeTable.CLIENT_NODE);

      assert.deepStrictEqual(NodeTable.getKnownNodes(), []);
    });
  });

  describe("reset()", () => {
    it("clears the data and resets the sequence", () => {
      // Populate the NodeTable with some data
      NodeTable.getLocalIncarnationId("server1", 1);
      NodeTable.getLocalIncarnationId("server2", 2);
      NodeTable.registerNode("server1");

      // Verify data was added
      assert.equal(NodeTable.data.size, 2);
      assert.equal(NodeTable.reverseData.size, 2);
      assert.equal(NodeTable.knownNodes.size, 1);
      assert.equal(NodeTable.sequence, 2);

      NodeTable.reset();

      assert.equal(NodeTable.data.size, 0);
      assert.equal(NodeTable.reverseData.size, 0);
      assert.equal(NodeTable.knownNodes.size, 0);
      assert.equal(NodeTable.sequence, 0);
    });

    it("keeps this page load's creation", () => {
      const creation = NodeTable.clientCreation;

      NodeTable.reset();

      assert.equal(NodeTable.clientCreation, creation);
    });
  });
});
