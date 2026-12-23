"use strict";

import RefTable from "./ref_table.mjs";

// What the ref of a symbol points to in the table, in place of the symbol itself. Unlike a symbol, it
// can be the target of a WeakRef in every browser, and it's collected with the last ref linked to it.
class SymbolEntry {
  constructor(symbol, ref) {
    this.symbol = symbol;
    this.ref = ref;
  }
}

// Maps refs to JS objects, functions and symbols, and each of those back to its ref.
export default class NativeObjectRegistry {
  // Object or function -> its ref. The ref is kept as long as the object is, so a copy of the ref that
  // was decoded, or that comes back from the server, still equals the one the object is boxed with.
  // This doesn't keep the object: the ref leads to it only through the table, which holds it weakly.
  static #refsByObject = new WeakMap();

  // Removes the keys of collected symbol entries.
  static #symbolCleaner = new FinalizationRegistry((symbol) => {
    // By now the symbol can have a newer entry, put after this one was collected.
    if ($.#liveSymbolEntry(symbol) === null) {
      $.#symbolEntries.delete(symbol);
    }
  });

  // Symbol -> WeakRef of its entry. Not a WeakMap, since Symbol.for() symbols can't be its keys, and
  // older browsers refuse every symbol.
  static #symbolEntries = new Map();

  // Tells the symbol entries from the JS objects in the table. Not done with instanceof, which reads an
  // object's prototype and so can throw for a proxy.
  static #symbolEntrySet = new WeakSet();

  static #table = new RefTable();

  static get size() {
    return $.#table.size;
  }

  static clear() {
    $.#table.clear();
  }

  static get(ref) {
    const value = $.#table.get(ref);

    return $.#symbolEntrySet.has(value) ? value.symbol : value;
  }

  // Returns the ref the object, function or symbol is registered under, or null.
  static getRef(object) {
    const ref =
      typeof object === "symbol"
        ? $.#liveSymbolEntry(object)?.ref
        : $.#refsByObject.get(object);

    // The table could have been cleared, or have another object under the ref by now.
    return ref !== undefined && $.get(ref) === object ? ref : null;
  }

  static link(ref, key) {
    $.#table.link(ref, key);
  }

  // Takes only objects, functions and symbols.
  static put(ref, object) {
    if (typeof object === "symbol") {
      const entry = new SymbolEntry(object, ref);

      $.#table.put(ref, entry);
      $.#symbolEntries.set(object, new WeakRef(entry));
      $.#symbolEntrySet.add(entry);
      $.#symbolCleaner.register(entry, object);
    } else {
      $.#table.put(ref, object);
      $.#refsByObject.set(object, ref);
    }
  }

  static #liveSymbolEntry(symbol) {
    return $.#symbolEntries.get(symbol)?.deref() ?? null;
  }
}

const $ = NativeObjectRegistry;
