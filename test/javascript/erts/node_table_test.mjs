"use strict";

/* eslint-disable hologram/no-term-field-access -- NodeTable.data is a JS Map, not a term */

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import NodeTable from "../../../assets/js/erts/node_table.mjs";

defineRuntimeGlobals();

describe("NodeTable", () => {
  beforeEach(() => {
    NodeTable.reset();
  });

  describe("getLocalIncarnationId()", () => {
    it("returns 0 for client node with creation 0", () => {
      const result = NodeTable.getLocalIncarnationId("hologram_client", 0);
      assert.equal(result, 0);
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

      assert.deepEqual(result, {node: NodeTable.CLIENT_NODE, creation: 0});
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
      assert.equal(NodeTable.reverseData.size, 3);
      assert.equal(NodeTable.knownNodes.size, 1);
      assert.equal(NodeTable.sequence, 2);

      NodeTable.reset();

      assert.equal(NodeTable.data.size, 0);
      assert.equal(NodeTable.reverseData.size, 1);
      assert.equal(NodeTable.knownNodes.size, 0);
      assert.equal(NodeTable.sequence, 0);
    });
  });
});
