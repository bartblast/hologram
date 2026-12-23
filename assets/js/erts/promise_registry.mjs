"use strict";

import RefTable from "./ref_table.mjs";

export default class PromiseRegistry {
  static #table = new RefTable();

  static get size() {
    return $.#table.size;
  }

  static clear() {
    $.#table.clear();
  }

  static delete(ref) {
    $.#table.delete(ref);
  }

  static get(ref) {
    return $.#table.get(ref);
  }

  static link(ref, key) {
    $.#table.link(ref, key);
  }

  static put(ref, promise) {
    $.#table.put(ref, promise);
  }
}

const $ = PromiseRegistry;
