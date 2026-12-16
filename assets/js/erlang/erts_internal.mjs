"use strict";

import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Erts_Internal = {
  // Start cmp_term/2
  "cmp_term/2": (term1, term2) => {
    return Type.integer(Interpreter.compareTermsExactly(term1, term2));
  },
  // End cmp_term/2
  // Deps: []

  // Start map_next/3
  "map_next/3": (path, map, acc) => {
    // Returns every remaining entry at once, never a continuation:
    // the client has no reductions to yield on.
    const raiseBadarg = () =>
      Interpreter.raiseBifError("badarg", "erts_internal", "map_next", [
        path,
        map,
        acc,
      ]);

    if (!Type.isMap(map)) {
      raiseBadarg();
    }

    const isIteratorMode =
      Type.isAtom(acc) && Type.atomToString(acc) === "iterator";

    if (!isIteratorMode && !Type.isList(acc)) {
      raiseBadarg();
    }

    let entries;

    if (Type.isInteger(path)) {
      const pathValue = Type.integerToBigInt(path);

      if (pathValue < 0n || pathValue > BigInt(Type.mapSize(map))) {
        raiseBadarg();
      }

      entries = Type.mapEntries(map);
    } else if (Type.isList(path)) {
      if (!isIteratorMode || !Type.isProperList(path)) {
        raiseBadarg();
      }

      const keys = Type.listToArray(path);

      if (!keys.every((key) => Type.mapHas(map, key))) {
        raiseBadarg();
      }

      entries = keys.map((key) => [key, Type.mapGet(map, key)]);
    } else {
      raiseBadarg();
    }

    if (isIteratorMode) {
      return entries.reduceRight(
        (next, [key, value]) => Type.tuple([key, value, next]),
        Type.atom("none"),
      );
    }

    if (entries.length === 0) {
      return acc;
    }

    const items = entries
      .map(([key, value]) => Type.tuple([key, value]))
      .concat(Type.listToArray(acc));

    return Type.isImproperList(acc)
      ? Type.improperList(items)
      : Type.list(items);
  },
  // End map_next/3
  // Deps: []

  // Start perf_counter_unit/0
  "perf_counter_unit/0": () => {
    return Type.integer(1_000_000_000n);
  },
  // End perf_counter_unit/0
  // Deps: []

  // Start time_unit/0
  "time_unit/0": () => {
    return Type.integer(1_000_000_000n);
  },
  // End time_unit/0
  // Deps: []
};

export default Erlang_Erts_Internal;
