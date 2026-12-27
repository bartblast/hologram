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
  // Turns a trie of 32 keys or fewer into a flat map, and returns any other map
  // as it is.
  static compact(map) {
    return map instanceof HashMap && HashMap.size(map) <= FlatMap.MAX_SIZE
      ? HashMap.toFlatMap(map)
      : map;
  }

  // Deleting a missing key returns the same map.
  static delete(map, key) {
    if (map instanceof FlatMap) {
      return FlatMap.delete(map, key);
    }

    return PersistentMap.compact(HashMap.delete(map, key));
  }

  // Returns the empty map to put the given number of pairs in. More than 32
  // pairs go to a hash trie from the first one, as on the BEAM: a flat map would
  // merge two references that a trie keeps apart (see KeyHash.#feedReference).
  // When duplicate keys leave such a trie with 32 keys or fewer, it has to be
  // turned flat with compact.
  static emptyFor(pairCount) {
    return pairCount > FlatMap.MAX_SIZE ? HashMap.EMPTY : FlatMap.EMPTY;
  }

  // Returns new [key, value] pairs in iteration order.
  static entries(map) {
    return map instanceof FlatMap ? FlatMap.entries(map) : HashMap.entries(map);
  }

  // Builds a map from an array of [key, value] pairs. For a duplicate key, the
  // later value wins and the first key object stays. Each kind of map has a loop
  // of its own, since one loop with PersistentMap.put is slower for flat maps.
  // More than 32 pairs go to a trie from the first one (see emptyFor).
  static fromPairs(pairs) {
    if (pairs.length > FlatMap.MAX_SIZE) {
      let trie = HashMap.EMPTY;

      for (const [key, value] of pairs) {
        trie = HashMap.put(trie, key, value);
      }

      return PersistentMap.compact(trie);
    }

    let map = FlatMap.EMPTY;

    for (const [key, value] of pairs) {
      map = FlatMap.put(map, key, value);
    }

    return map;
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
