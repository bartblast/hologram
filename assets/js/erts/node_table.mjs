/* eslint-disable hologram/no-term-field-access -- the class's own lookup Maps, not terms */

"use strict";

import Utils from "../utils.mjs";

export default class NodeTable {
  static CLIENT_NODE = "hologram_client";

  // The creation of every PID, port and reference this page load makes. Each page load is a new
  // incarnation of the client node, as each start of a BEAM node is, so its identifiers differ from
  // those of an earlier page load or another tab. 0 to 3 are left out, as on the BEAM: they are the
  // creations the old external formats can hold.
  //
  // It can be assigned: a worker takes the page's value, before it makes its first identifier.
  static clientCreation = Math.max(4, Utils.randomUint32());

  // Made public to make tests easier
  static data = new Map();

  // Reverse lookup: localIncarnationId -> {node, creation}, without ID 0, which is this page load's
  // Made public to make tests easier
  static reverseData = new Map();

  // The names of the other nodes seen in a PID, port or reference, first seen first.
  // Made public to make tests easier
  static knownNodes = new Set();

  // Made public to make tests easier
  static sequence = 0;

  // Returns 0 for the client node with this page load's creation, which every identifier the page
  // load makes has, and an auto-incremented ID for any other node and creation, so an identifier of
  // another page load doesn't print as one of this page load's own.
  static getLocalIncarnationId(node, creation) {
    if ($.isLocal(node, creation)) {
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

  // Returns the names of the other nodes seen so far, first seen first, without the client's own.
  static getKnownNodes() {
    return Array.from($.knownNodes);
  }

  static getNodeAndCreation(localIncarnationId) {
    if (localIncarnationId === 0) {
      return {node: $.CLIENT_NODE, creation: $.clientCreation};
    }

    return $.reverseData.get(localIncarnationId) || null;
  }

  // Tells whether getLocalIncarnationId() has an ID for the node and creation already, without
  // giving them one.
  static hasLocalIncarnationId(node, creation) {
    return $.isLocal(node, creation) || $.data.has(`${node}:${creation}`);
  }

  // Whether an identifier with the given node and creation is of this page load.
  static isLocal(node, creation) {
    return node === $.CLIENT_NODE && creation === $.clientCreation;
  }

  // Remembers the node of a PID, port or reference, unless it's the client's own. A node is never
  // dropped, because the client can't tell when the last identifier of it is gone.
  static registerNode(node) {
    if (node !== $.CLIENT_NODE) {
      $.knownNodes.add(node);
    }
  }

  // Leaves clientCreation alone, since the page load stays the same.
  static reset() {
    $.data = new Map();
    $.knownNodes = new Set();
    $.reverseData = new Map();
    $.sequence = 0;
  }
}

const $ = NodeTable;
