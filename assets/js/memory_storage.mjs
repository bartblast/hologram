/* eslint-disable hologram/no-term-field-access -- a plain object store, not terms */
"use strict";

import MemorySize from "./memory_size.mjs";

// The bytes an entry takes in the store's object, without its key string and value. The object grows
// in steps, so this is the average, measured in desktop Chrome (see MemorySize).
const ENTRY_COST = 24;

export default class MemoryStorage {
  // Called with the key and the value before put() changes it, and with null as the value before
  // delete() removes the key, but not when there's no such key. When it raises, nothing changes. Null in
  // an app without web workers. See SharedState.
  static changeHook = null;

  // Made public to make tests easier
  static data = {};

  // Returns whether the key was there.
  static delete(key) {
    if (MemoryStorage.get(key) === null) {
      return false;
    }

    MemoryStorage.changeHook?.(key, null);
    MemoryStorage.deleteLocal(key);

    return true;
  }

  // Changes only this thread's copy.
  static deleteLocal(key) {
    delete MemoryStorage.data[key];
  }

  static get(key) {
    return typeof MemoryStorage.data[key] !== "undefined"
      ? MemoryStorage.data[key]
      : null;
  }

  // Estimates the number of bytes the entries take, when their values are terms (see MemorySize).
  static memorySize() {
    let size = MemorySize.estimate(MemoryStorage.values());

    for (const key of Object.keys(MemoryStorage.data)) {
      size += ENTRY_COST + MemorySize.stringSize(key);
    }

    return size;
  }

  static put(key, value) {
    MemoryStorage.changeHook?.(key, value);
    MemoryStorage.putLocal(key, value);
  }

  // Changes only this thread's copy.
  static putLocal(key, value) {
    MemoryStorage.data[key] = value;
  }

  static values() {
    return Object.values(MemoryStorage.data);
  }
}
