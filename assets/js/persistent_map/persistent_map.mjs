"use strict";

import FlatMap from "./flat_map.mjs";
import HashMap from "./hash_map.mjs";

// The persistent map API. A map of up to 32 keys is a FlatMap, a bigger one a
// HashMap, as on the BEAM. A put that adds a 33rd key moves the entries to a
// hash trie, and a trie stays a trie on put. A delete that leaves a trie with
// 32 keys moves the entries back to a flat map.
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
}
