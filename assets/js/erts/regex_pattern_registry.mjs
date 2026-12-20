"use strict";

import Type from "../type.mjs";

export default class RegexPatternRegistry {
  // Public for easier testing
  static patterns = new Map();

  // What :re.import/1 compiled, by import key, so importing the same pattern
  // again reuses it. Public for easier testing. Grows with every distinct
  // source and options pair, see #1211.
  static imports = new Map();

  static clear() {
    $.imports = new Map();
    $.patterns = new Map();
  }

  // Returns the pattern stored under the ref, or null. A pattern put as a
  // function is built by the first call, and the result replaces the function.
  static get(ref) {
    const key = Type.encodeMapKey(ref);
    const pattern = $.patterns.get(key) || null;

    if (typeof pattern !== "function") return pattern;

    const built = pattern();
    $.patterns.set(key, built);

    return built;
  }

  // Returns what was stored under the import key, or null.
  static getImport(key) {
    return $.imports.get(key) || null;
  }

  // Tells whether the ref is known, without building its pattern.
  static has(ref) {
    return $.patterns.has(Type.encodeMapKey(ref));
  }

  // Returns the import key of a pattern source and its compile options.
  static importKey(source, options) {
    return Type.encodeMapKey(Type.tuple([source, options]));
  }

  // Returns the registered entry of a compiled {:re_pattern, _, _, _, ref}
  // tuple, or null when the term has another shape or the ref is unknown.
  static lookupByTerm(term) {
    if (!Type.isRecordTuple(term, "re_pattern", 5)) return null;

    return $.get(Type.tupleGet(term, 4));
  }

  // The pattern can be a function that builds it, see get().
  static put(ref, pattern) {
    const key = Type.encodeMapKey(ref);
    $.patterns.set(key, pattern);
  }

  static putImport(key, imported) {
    $.imports.set(key, imported);
  }
}

const $ = RegexPatternRegistry;
