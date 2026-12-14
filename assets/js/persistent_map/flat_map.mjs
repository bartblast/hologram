"use strict";

import KeyOrder from "./key_order.mjs";

// A persistent map of up to 32 keys in the BEAM's flat layout: two parallel
// arrays, with the keys sorted by KeyOrder. An instance is never changed after
// it's built, so a put or a delete returns a new map and the old one keeps its
// contents. A put that gives a stored key the value object it already holds,
// and a delete of a missing key, return the same map.
//
// It iterates in its stored order, KeyOrder. That matches the BEAM's order
// when at most one key is a top-level atom and no key is or holds a pid, port,
// reference or fun. Atoms are numbered by first use in the running client, so
// for keys holding atoms the order can differ between page loads.
export default class FlatMap {
  static MAX_SIZE = 32;

  static EMPTY = new FlatMap([], []);

  constructor(keys, values) {
    this.keys = keys;
    this.values = values;
  }

  static delete(map, key) {
    const index = FlatMap.indexOf(map, key);

    if (index < 0) {
      return map;
    }

    const size = map.keys.length;

    if (size === 1) {
      return FlatMap.EMPTY;
    }

    const keys = new Array(size - 1);
    const values = new Array(size - 1);

    for (let i = 0; i < index; ++i) {
      keys[i] = map.keys[i];
      values[i] = map.values[i];
    }

    for (let i = index + 1; i < size; ++i) {
      keys[i - 1] = map.keys[i];
      values[i - 1] = map.values[i];
    }

    return new FlatMap(keys, values);
  }

  // Returns new [key, value] pairs in iteration order.
  static entries(map) {
    const size = map.keys.length;
    const entries = new Array(size);

    for (let i = 0; i < size; ++i) {
      entries[i] = [map.keys[i], map.values[i]];
    }

    return entries;
  }

  static get(map, key) {
    const index = FlatMap.indexOf(map, key);

    return index >= 0 ? map.values[index] : undefined;
  }

  static has(map, key) {
    return FlatMap.indexOf(map, key) >= 0;
  }

  // Returns the key's index, or -(insertion point) - 1 when the map doesn't
  // have the key.
  static indexOf(map, key) {
    const keys = map.keys;
    let low = 0;
    let high = keys.length - 1;

    while (low <= high) {
      const middle = (low + high) >>> 1;
      const order = KeyOrder.compare(keys[middle], key);

      if (order < 0) {
        low = middle + 1;
      } else if (order > 0) {
        high = middle - 1;
      } else {
        return middle;
      }
    }

    return -low - 1;
  }

  // Returns the map's own keys array, so callers must never change it: a sort or
  // a push would break the binary search, or every map for EMPTY.
  static keys(map) {
    return map.keys;
  }

  // Returns null when the map is full and the key is new: the caller moves the
  // entries to a hash trie then.
  static put(map, key, value) {
    const index = FlatMap.indexOf(map, key);

    if (index >= 0) {
      if (map.values[index] === value) {
        return map;
      }

      const values = map.values.slice();
      values[index] = value;

      return new FlatMap(map.keys, values);
    }

    const size = map.keys.length;

    if (size >= FlatMap.MAX_SIZE) {
      return null;
    }

    const insertionPoint = -index - 1;
    const keys = new Array(size + 1);
    const values = new Array(size + 1);

    for (let i = 0; i < insertionPoint; ++i) {
      keys[i] = map.keys[i];
      values[i] = map.values[i];
    }

    keys[insertionPoint] = key;
    values[insertionPoint] = value;

    for (let i = insertionPoint; i < size; ++i) {
      keys[i + 1] = map.keys[i];
      values[i + 1] = map.values[i];
    }

    return new FlatMap(keys, values);
  }

  static size(map) {
    return map.keys.length;
  }

  // Returns the map's own values array, so callers must never change it, as
  // with keys.
  static values(map) {
    return map.values;
  }
}
