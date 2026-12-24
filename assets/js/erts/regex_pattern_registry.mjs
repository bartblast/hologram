"use strict";

import RefTable from "./ref_table.mjs";
import Type from "../type.mjs";

export default class RegexPatternRegistry {
  // How many imports are kept. Each one keeps its compiled entry, not the refs it
  // was registered under.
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

  // Returns the pattern stored under the ref, or null. A pattern put with
  // putUnbuilt() is built by the first call, and the result replaces it.
  static get(ref) {
    const pattern = $.#patterns.get(ref);

    if (pattern === null || pattern.build === undefined) return pattern;

    const built = pattern.build();
    $.#patterns.put(ref, built);

    return built;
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

  // Tells whether the ref is known, without building its pattern.
  static has(ref) {
    return $.#patterns.has(ref);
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

    return $.get(Type.tupleGet(term, 4));
  }

  // Returns what is stored under the ref, or null, without building a pattern
  // that isn't built yet. Such a pattern has at most its parsed form.
  static peek(ref) {
    return $.#patterns.get(ref);
  }

  // Returns what peek() does for the ref of a compiled {:re_pattern, _, _, _, ref}
  // tuple, or null when the term has another shape.
  static peekByTerm(term) {
    if (!Type.isRecordTuple(term, "re_pattern", 5)) return null;

    return $.peek(Type.tupleGet(term, 4));
  }

  static put(ref, pattern) {
    $.#patterns.put(ref, pattern);
  }

  // Stores the function that builds a pattern, see get(), with the parsed form
  // of the pattern when there is one.
  static putUnbuilt(ref, build, parsed) {
    $.put(ref, {build: build, parsed: parsed});
  }

  static putImport(key, imported) {
    // Setting a key that is already there would keep its old place in the order.
    $.imports.delete(key);
    $.imports.set(key, imported);

    if ($.imports.size > $.MAX_IMPORTS) {
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      $.imports.delete($.imports.keys().next().value);
    }
  }
}

const $ = RegexPatternRegistry;
