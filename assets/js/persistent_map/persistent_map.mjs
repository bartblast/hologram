"use strict";

import FlatMap from "./flat_map.mjs";
import HashMap from "./hash_map.mjs";

// The persistent map API. A map of up to 32 keys is a FlatMap, a bigger one a
// HashMap, as on the BEAM. A put that adds a 33rd key moves the entries to a
// hash trie, and a trie stays a trie on put. A delete that leaves a trie with
// 32 keys moves the entries back to a flat map.
//
// A map iterates in its stored order: a flat map in KeyOrder, a trie in its
// walk order (see FlatMap and HashMap). A flat map's order matches the BEAM's
// when at most one key is a top-level atom and no key is or holds a pid, port,
// reference or fun. A trie's order never matches the BEAM's. Atoms are
// numbered by first use in the running client, so for keys holding atoms the
// order can differ between page loads.
export default class PersistentMap {
  // Deleting a missing key returns the same map.
  static delete(map, key) {
    if (map instanceof FlatMap) {
      return FlatMap.delete(map, key);
    }

    const result = HashMap.delete(map, key);

    if (result === map) {
      return map;
    }

    return HashMap.size(result) <= FlatMap.MAX_SIZE
      ? HashMap.toFlatMap(result)
      : result;
  }

  static empty() {
    return FlatMap.EMPTY;
  }

  // Returns new [key, value] pairs in iteration order.
  static entries(map) {
    return map instanceof FlatMap ? FlatMap.entries(map) : HashMap.entries(map);
  }

  static get(map, key) {
    return map instanceof FlatMap
      ? FlatMap.get(map, key)
      : HashMap.get(map, key);
  }

  static has(map, key) {
    return map instanceof FlatMap
      ? FlatMap.has(map, key)
      : HashMap.has(map, key);
  }

  // Returns the keys in iteration order. For a flat map that is the map's own
  // array, so callers must never change it.
  static keys(map) {
    return map instanceof FlatMap ? FlatMap.keys(map) : HashMap.keys(map);
  }

  static put(map, key, value) {
    if (map instanceof HashMap) {
      return HashMap.put(map, key, value);
    }

    const result = FlatMap.put(map, key, value);

    if (result !== null) {
      return result;
    }

    return HashMap.put(HashMap.fromEntries(map.keys, map.values), key, value);
  }

  static size(map) {
    return map instanceof FlatMap ? FlatMap.size(map) : HashMap.size(map);
  }

  // Returns the values in iteration order. For a flat map that is the map's
  // own array, so callers must never change it.
  static values(map) {
    return map instanceof FlatMap ? FlatMap.values(map) : HashMap.values(map);
  }

  // Walks the trie nodes of a map of more than 32 keys (see HashMap.visitNodes).
  static visitNodes(map, visitNode, visitLeaf) {
    HashMap.visitNodes(map, visitNode, visitLeaf);
  }
}
