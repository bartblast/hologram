"use strict";

export default class NodeTable {
  static CLIENT_NODE = "hologram_client";

  // Made public to make tests easier
  static data = new Map();

  // Reverse lookup: localIncarnationId -> {node, creation}
  // Made public to make tests easier
  static reverseData = new Map([
    [0, {node: NodeTable.CLIENT_NODE, creation: 0}],
  ]);

  // Made public to make tests easier
  static sequence = 0;

  // Returns 0 for the client node with creation 0, which every identifier the browser makes has,
  // and an auto-incremented ID for any other node and creation, so a decoded identifier of the
  // client node with another creation doesn't print as the browser's own.
  static getLocalIncarnationId(node, creation) {
    if (node === $.CLIENT_NODE && creation === 0) {
      return 0;
    }

    const key = `${node}:${creation}`;

    if (!$.data.has(key)) {
      $.sequence += 1;
      $.data.set(key, $.sequence);
      $.reverseData.set($.sequence, {node, creation});
    }

    return $.data.get(key);
  }

  static getNodeAndCreation(localIncarnationId) {
    return $.reverseData.get(localIncarnationId) || null;
  }

  // Tells whether getLocalIncarnationId() has an ID for the node and creation already, without
  // giving them one.
  static hasLocalIncarnationId(node, creation) {
    return (
      (node === $.CLIENT_NODE && creation === 0) ||
      $.data.has(`${node}:${creation}`)
    );
  }

  static reset() {
    $.data = new Map();
    $.reverseData = new Map([[0, {node: $.CLIENT_NODE, creation: 0}]]);
    $.sequence = 0;
  }
}

const $ = NodeTable;
