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

  // Returns the pattern stored under the ref, or null. A pattern put with
  // putUnbuilt() is built by the first call, and the result replaces it.
  static get(ref) {
    const key = Type.encodeMapKey(ref);
    const pattern = $.patterns.get(key) || null;

    if (pattern === null || pattern.build === undefined) return pattern;

    const built = pattern.build();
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

  // Returns what is stored under the ref, or null, without building a pattern
  // that isn't built yet. Such a pattern has at most its parsed form.
  static peek(ref) {
    return $.patterns.get(Type.encodeMapKey(ref)) || null;
  }

  // Returns what peek() does for the ref of a compiled {:re_pattern, _, _, _, ref}
  // tuple, or null when the term has another shape.
  static peekByTerm(term) {
    if (!Type.isRecordTuple(term, "re_pattern", 5)) return null;

    return $.peek(Type.tupleGet(term, 4));
  }

  static put(ref, pattern) {
    const key = Type.encodeMapKey(ref);
    $.patterns.set(key, pattern);
  }

  // Stores the function that builds a pattern, see get(), with the parsed form
  // of the pattern when there is one.
  static putUnbuilt(ref, build, parsed) {
    $.put(ref, {build: build, parsed: parsed});
  }

  static putImport(key, imported) {
    $.imports.set(key, imported);
  }
}

const $ = RegexPatternRegistry;
