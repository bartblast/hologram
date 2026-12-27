"use strict";

import RefTable from "./ref_table.mjs";

export default class BinaryPatternRegistry {
  static #table = new RefTable();

  static get size() {
    return $.#table.size;
  }

  static clear() {
    $.#table.clear();
  }

  static get(ref) {
    return $.#table.get(ref);
  }

  static link(ref, key) {
    $.#table.link(ref, key);
  }

  static put(ref, pattern) {
    $.#table.put(ref, pattern);
  }
}

const $ = BinaryPatternRegistry;
