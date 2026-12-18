"use strict";

import {MAX_DEPTH} from "./deep_walk.mjs";

// The deepest level a map's keys are sorted at. Deeper maps are put off, so that a sort always has
// enough levels left for plain recursion.
const MAX_SORT_DEPTH = 50;

// The same for a map that is a key itself and whose order a sort waits for. It can't be put off, and
// computing its order on its own is slow when many keys of one map need it, so it gets more levels.
// It must stay below MAX_DEPTH - 1, as a pair compared at MAX_DEPTH would be put off forever.
const MAX_KEY_SORT_DEPTH = 90;

// What a sort throws when it needs the order of two maps that are too deep to sort their own keys.
class MissingOrder {
  constructor(term1, term2, mode) {
    this.term1 = term1;
    this.term2 = term2;
    this.mode = mode;
  }
}

// Runs a recursive three-way comparison over terms nested deeper than the JS stack allows.
//
// The step takes two terms, their depth and the mode given to compare(), returns -1, 0 or 1, and
// calls itself one level deeper on each nested pair. When mustDefer() is true it returns defer() for
// the pair in place of going into it. That counts the pair as equal for now, and the comparer gets
// back to it later, in walk order, so the first difference in walk order still decides.
//
// A step that can't go on without the order of a nested pair, like when it sorts a map's keys, gets
// it from orderAt() or sortedEntries(). It must first check isTooDeepToSort() and return deferMaps()
// when that's true. All the sorts of one comparison must use the same mode, as what they give is
// remembered by the terms alone.
//
// The state lives in local variables, as es2021 bundles turn private fields into WeakMap lookups.
// It's a function declaration, as KeyOrder can call it before this module runs: the import cycle
// term_comparer -> deep_walk -> type -> persistent_map -> key_order leads back here.
export default function createTermComparer(step) {
  // The deferred pairs: term1, term2 and mode of each, one after another
  const pending = [];

  // The depth the pair that orderAt() works on is compared at
  let baseDepth = 0;

  // Whether the walk that is going on has deferred a pair
  let hasDeferred = false;

  // The orders computed by compareFromInside(), by term1, then by term2
  let knownOrders = null;

  // The results of sortedEntries(), by map
  let sortedByMap = null;

  // Returns -1, 0 or 1.
  function compare(term1, term2, mode) {
    try {
      const order = orderAt(term1, term2, 0, mode);
      if (sortedByMap !== null) sortedByMap = null;

      return order;
    } catch (error) {
      // The finally block frees what the failed comparison held
      try {
        if (!(error instanceof MissingOrder)) throw error;

        return compareFromInside(term1, term2, mode, error);
      } finally {
        pending.length = 0;
        baseDepth = 0;
        knownOrders = null;
        sortedByMap = null;
      }
    }
  }

  // Computes the orders that sorts wait for first, then starts the comparison that needed them
  // again, until nothing is missing.
  function compareFromInside(term1, term2, mode, missingOrder) {
    const stack = [{term1, term2, mode}, missingOrder];
    let order;

    knownOrders = new Map();

    while (stack.length > 0) {
      const pair = stack.at(-1);
      pending.length = 0;

      try {
        order = orderAt(pair.term1, pair.term2, 0, pair.mode);
      } catch (error) {
        if (!(error instanceof MissingOrder)) throw error;

        stack.push(error);
        continue;
      }

      if (!knownOrders.has(pair.term1)) knownOrders.set(pair.term1, new Map());
      knownOrders.get(pair.term1).set(pair.term2, order);

      stack.pop();
    }

    return order;
  }

  function defer(term1, term2, mode) {
    pending.push(term1, term2, mode);
    hasDeferred = true;

    return 0;
  }

  // Puts off two maps that are too deep to sort their keys. When a sort waits for the order of these
  // very maps, they can't be put off, so their order is computed on its own.
  function deferMaps(map1, map2, depth, mode) {
    if (depth > baseDepth) return defer(map1, map2, mode);

    const order = knownOrders?.get(map1)?.get(map2);
    if (order === undefined) throw new MissingOrder(map1, map2, mode);

    return order;
  }

  // Compares the pairs deferred since start, and returns the order of the first one in walk order
  // that differs, or the given order when none does. That order comes from a pair the walk reached
  // after all of them. The next pair to compare is kept at the end of pending.
  function drain(start, orderAfter, depth) {
    let order = orderAfter;
    reversePending(start);

    while (pending.length > start) {
      const mode = pending.pop();
      const term2 = pending.pop();
      const term1 = pending.pop();
      const nestedStart = pending.length;
      hasDeferred = false;
      const pairOrder = step(term1, term2, depth, mode);

      if (pairOrder !== 0) {
        order = pairOrder;

        // Only the pairs deferred inside this one come before the difference, so the rest is dropped
        pending.copyWithin(start, nestedStart);
        pending.length -= nestedStart - start;
        reversePending(start);
      } else if (pending.length > nestedStart) {
        reversePending(nestedStart);
      }
    }

    return order;
  }

  function isTooDeepToSort(depth) {
    return depth > (depth === baseDepth ? MAX_KEY_SORT_DEPTH : MAX_SORT_DEPTH);
  }

  // Everything after the first deferred pair is deferred too. That pair may decide, and going on past
  // it could take forever: terms that hold the same nested term many times have far more pairs than
  // the walk up to the first difference goes through. The pairs after it are still put off one by one,
  // so when two wide terms differ deep inside, finding that takes up to as long as comparing two equal
  // ones.
  function mustDefer(depth) {
    return hasDeferred || depth === MAX_DEPTH;
  }

  // Returns the final order of a nested pair, with nothing in it put off.
  function orderAt(term1, term2, depth, mode) {
    const start = pending.length;
    const outerBaseDepth = baseDepth;
    const outerHasDeferred = hasDeferred;
    baseDepth = depth;
    hasDeferred = false;

    let order = step(term1, term2, depth, mode);
    if (pending.length > start) order = drain(start, order, depth);

    baseDepth = outerBaseDepth;
    hasDeferred = outerHasDeferred;

    return order;
  }

  function reversePending(start) {
    for (let i = start, j = pending.length - 3; i < j; i += 3, j -= 3) {
      for (let k = 0; k < 3; ++k) {
        const item = pending[i + k];
        pending[i + k] = pending[j + k];
        pending[j + k] = item;
      }
    }
  }

  // Sorts the entries of the map at the given depth by key, in place. The result is remembered until
  // the comparison ends, as a map that is a key itself is compared with many other keys.
  function sortedEntries(map, entries, depth, mode) {
    let result = sortedByMap?.get(map);

    if (result === undefined) {
      result = entries.sort(([key1], [key2]) =>
        orderAt(key1, key2, depth + 1, mode),
      );

      sortedByMap ??= new Map();
      sortedByMap.set(map, result);
    }

    return result;
  }

  return {
    compare,
    defer,
    deferMaps,
    isTooDeepToSort,
    mustDefer,
    orderAt,
    sortedEntries,
  };
}
