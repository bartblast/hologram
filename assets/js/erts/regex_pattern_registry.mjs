"use strict";

import RefTable from "./ref_table.mjs";
import Type from "../type.mjs";

export default class RegexPatternRegistry {
  // How many imports are kept. Each one also keeps its pattern registered.
  static MAX_IMPORTS = 500;

  static #patterns = new RefTable();

  // What :re.import/1 compiled, by import key, so importing the same pattern
  // again reuses it. Public for easier testing. Ordered from the least to the
  // most recently used, and the least recently used one is dropped when there
  // are more than MAX_IMPORTS.
  static imports = new Map();

  // The number of patterns, without the imports.
  static get size() {
    return $.#patterns.size;
  }

  static clear() {
    $.imports = new Map();
    $.#patterns.clear();
  }

  static get(ref) {
    return $.#patterns.get(ref);
  }

  // Returns what was stored under the import key, or null. Counts as a use of
  // the import.
  static getImport(key) {
    const imported = $.imports.get(key);
    if (imported === undefined) return null;

    $.imports.delete(key);
    $.imports.set(key, imported);

    return imported;
  }

  // Returns the import key of a pattern source and its compile options.
  static importKey(source, options) {
    return Type.encodeMapKey(Type.tuple([source, options]));
  }

  static link(ref, key) {
    $.#patterns.link(ref, key);
  }

  // Returns the registered entry of a compiled {:re_pattern, _, _, _, ref}
  // tuple, or null when the term has another shape or the ref is unknown.
  static lookupByTerm(term) {
    if (!Type.isRecordTuple(term, "re_pattern", 5)) return null;

    return $.get(term.data[4]);
  }

  static put(ref, pattern) {
    $.#patterns.put(ref, pattern);
  }

  static putImport(key, imported) {
    // Setting a key that is already there would keep its old place in the order.
    $.imports.delete(key);
    $.imports.set(key, imported);

    if ($.imports.size > $.MAX_IMPORTS) {
      $.imports.delete($.imports.keys().next().value);
    }
  }
}

const $ = RegexPatternRegistry;
