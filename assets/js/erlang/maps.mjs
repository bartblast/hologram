"use strict";

import Erlang_Erts_Internal from "../erlang/erts_internal.mjs";
import HologramBoxedError from "../errors/boxed_error.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Maps = {
  // Walks an iterator of any kind: the :none atom, a {key, value, iterator}
  // tuple, or the [path | map] improper list, where the path is an integer or,
  // in an ordered iterator, the list of the keys. Returns the [key, value] pairs
  // up to the end or up to the first part that isn't an iterator, and whether
  // the iterator is valid to the end. The result is a JS object, not a term.
  // Start _iterator_entries/1
  "_iterator_entries/1": (iterator) => {
    const entries = [];
    let current = iterator;

    while (true) {
      if (Type.isTuple(current) && Type.tupleSize(current) === 3) {
        entries.push([Type.tupleGet(current, 0), Type.tupleGet(current, 1)]);
        current = Type.tupleGet(current, 2);
        continue;
      }

      if (Type.isAtom(current) && Type.atomToString(current) === "none") {
        return {entries, isValid: true};
      }

      if (!Type.isImproperList(current) || Type.listLength(current) !== 2) {
        return {entries, isValid: false};
      }

      const [path, map] = Type.listToArray(current);

      try {
        current = Erlang_Erts_Internal["map_next/3"](
          path,
          map,
          Type.atom("iterator"),
        );
      } catch (error) {
        // A path or map that map_next/3 rejects
        if (error instanceof HologramBoxedError) {
          return {entries, isValid: false};
        }

        throw error;
      }
    }
  },
  // End _iterator_entries/1
  // Deps: [:erts_internal.map_next/3]

  // Start find/2
  "find/2": (key, map) => {
    if (!Type.isMap(map)) {
      Interpreter.raiseBifError(["badmap", map], "maps", "find", [key, map]);
    }

    const value = Type.mapGet(map, key);

    if (value !== undefined) {
      return Type.tuple([Type.atom("ok"), value]);
    }

    return Type.atom("error");
  },
  // End find/2
  // Deps: []

  // TODO: implement iterators
  // Start fold/3
  "fold/3": (fun, initialAcc, map) => {
    if (!Type.isAnonymousFunction(fun) || fun.arity !== 3) {
      Interpreter.raiseBifError("badarg", "maps", "fold", [
        fun,
        initialAcc,
        map,
      ]);
    }

    if (!Type.isMap(map)) {
      Interpreter.raiseBifError(["badmap", map], "maps", "fold", [
        fun,
        initialAcc,
        map,
      ]);
    }

    return Type.mapEntries(map).reduce(
      (acc, [key, value]) =>
        Interpreter.callAnonymousFunctionSync(fun, [key, value, acc]),
      initialAcc,
    );
  },
  // End fold/3
  // Deps: []

  // Start async fold/3
  "fold@async/3": async (fun, initialAcc, map) => {
    if (!Type.isAnonymousFunction(fun) || fun.arity !== 3) {
      Interpreter.raiseBifError("badarg", "maps", "fold", [
        fun,
        initialAcc,
        map,
      ]);
    }

    if (!Type.isMap(map)) {
      Interpreter.raiseBifError(["badmap", map], "maps", "fold", [
        fun,
        initialAcc,
        map,
      ]);
    }

    let acc = initialAcc;

    for (const [key, value] of Type.mapEntries(map)) {
      acc = await Interpreter.asyncCallAnonymousFunction(fun, [
        key,
        value,
        acc,
      ]);
    }

    return acc;
  },
  // End async fold/3

  // Start from_keys/2
  "from_keys/2": (keys, value) => {
    if (!Type.isProperList(keys)) {
      Interpreter.raiseBifError("badarg", "maps", "from_keys", [keys, value]);
    }

    return Type.map(Array.from(Type.listItems(keys), (key) => [key, value]));
  },
  // End from_keys/2
  // Deps: []

  // Start from_list/1
  "from_list/1": (list) => {
    const isPairList = (term) => {
      if (!Type.isProperList(term)) {
        return false;
      }

      for (const elem of Type.listItems(term)) {
        if (!Type.isTuple(elem) || Type.tupleSize(elem) !== 2) {
          return false;
        }
      }

      return true;
    };

    // An element that isn't a pair derives the bare "argument error", since the
    // fragment the message is built from names only what is wrong with the
    // argument as a whole - which is a list, whatever it holds.
    if (!isPairList(list)) {
      Interpreter.raiseBifError("badarg", "maps", "from_list", [list]);
    }

    return Type.map(
      Array.from(Type.listItems(list), (tuple) => Type.tupleToArray(tuple)),
    );
  },
  // End from_list/1
  // Deps: []

  // The BEAM implements this function with the map_get BIF, so its errors
  // report the :erlang.map_get/2 identity with erts error_info.
  // Start get/2
  "get/2": (key, map) => {
    if (!Type.isMap(map)) {
      Interpreter.raiseBifError(["badmap", map], "erlang", "map_get", [
        key,
        map,
      ]);
    }

    const value = Type.mapGet(map, key);

    if (value !== undefined) {
      return value;
    }

    Interpreter.raiseBifError(["badkey", key], "erlang", "map_get", [key, map]);
  },
  // End get/2
  // Deps: []

  // Start get/3
  "get/3": (key, map, defaultValue) => {
    if (!Type.isMap(map)) {
      Interpreter.raiseFramelessError(["badmap", map]);
    }

    const value = Type.mapGet(map, key);

    if (value !== undefined) {
      return value;
    }

    return defaultValue;
  },
  // End get/3
  // Deps: []

  // Start intersect/2
  "intersect/2": (map1, map2) => {
    if (!Type.isMap(map1)) {
      Interpreter.raiseBifError(["badmap", map1], "maps", "intersect", [
        map1,
        map2,
      ]);
    }

    if (!Type.isMap(map2)) {
      Interpreter.raiseBifError(["badmap", map2], "maps", "intersect", [
        map1,
        map2,
      ]);
    }

    const pairs = [];

    for (const [key, _value1] of Type.mapEntries(map1)) {
      const value2 = Type.mapGet(map2, key);

      if (value2 !== undefined) {
        pairs.push([key, value2]);
      }
    }

    return Type.map(pairs);
  },
  // End intersect/2
  // Deps: []

  // Start intersect_with/3
  "intersect_with/3": (fun, map1, map2) => {
    if (!Type.isAnonymousFunction(fun) || fun.arity !== 3) {
      Interpreter.raiseBifError("badarg", "maps", "intersect_with", [
        fun,
        map1,
        map2,
      ]);
    }

    if (!Type.isMap(map1)) {
      Interpreter.raiseBifError(["badmap", map1], "maps", "intersect_with", [
        fun,
        map1,
        map2,
      ]);
    }

    if (!Type.isMap(map2)) {
      Interpreter.raiseBifError(["badmap", map2], "maps", "intersect_with", [
        fun,
        map1,
        map2,
      ]);
    }

    const pairs = [];

    for (const [key, value1] of Type.mapEntries(map1)) {
      const value2 = Type.mapGet(map2, key);

      if (value2 !== undefined) {
        pairs.push([
          key,
          Interpreter.callAnonymousFunctionSync(fun, [key, value1, value2]),
        ]);
      }
    }

    return Type.map(pairs);
  },
  // End intersect_with/3
  // Deps: []

  // Start async intersect_with/3
  "intersect_with@async/3": async (fun, map1, map2) => {
    if (!Type.isAnonymousFunction(fun) || fun.arity !== 3) {
      Interpreter.raiseBifError("badarg", "maps", "intersect_with", [
        fun,
        map1,
        map2,
      ]);
    }

    if (!Type.isMap(map1)) {
      Interpreter.raiseBifError(["badmap", map1], "maps", "intersect_with", [
        fun,
        map1,
        map2,
      ]);
    }

    if (!Type.isMap(map2)) {
      Interpreter.raiseBifError(["badmap", map2], "maps", "intersect_with", [
        fun,
        map1,
        map2,
      ]);
    }

    const pairs = [];

    for (const [key, value1] of Type.mapEntries(map1)) {
      const value2 = Type.mapGet(map2, key);

      if (value2 !== undefined) {
        pairs.push([
          key,
          await Interpreter.asyncCallAnonymousFunction(fun, [
            key,
            value1,
            value2,
          ]),
        ]);
      }
    }

    return Type.map(pairs);
  },
  // End async intersect_with/3

  // Doc-hidden OTP internal (-doc false), exported for :erl_stdlib_errors.
  // Covers the iterator shapes the client can produce: the :none atom,
  // {key, value, iterator} tuples (validated recursively, unlike the shallow
  // shape check next/1 uses), and the [path | map] improper list form.
  // Start is_iterator_valid/1
  "is_iterator_valid/1": (iterator) => {
    let current = iterator;

    while (Type.isTuple(current) && Type.tupleSize(current) === 3) {
      current = Type.tupleGet(current, 2);
    }

    if (Type.isAtom(current) && Type.atomToString(current) === "none") {
      return Type.boolean(true);
    }

    if (!Type.isImproperList(current)) {
      return Type.boolean(false);
    }

    const items = Type.listToArray(current);

    return Type.boolean(
      items.length === 2 && Type.isInteger(items[0]) && Type.isMap(items[1]),
    );
  },
  // End is_iterator_valid/1
  // Deps: []

  // The BEAM implements this function with the is_map_key BIF, so its errors
  // report the :erlang.is_map_key/2 identity with erts error_info.
  // Start is_key/2
  "is_key/2": (key, map) => {
    if (!Type.isMap(map)) {
      Interpreter.raiseBifError(["badmap", map], "erlang", "is_map_key", [
        key,
        map,
      ]);
    }

    return Type.boolean(Type.mapHas(map, key));
  },
  // End is_key/2
  // Deps: []

  // Start iterator/1
  "iterator/1": (map) => {
    if (!Type.isMap(map)) {
      Interpreter.raiseBifError(["badmap", map], "maps", "iterator", [map]);
    }

    return Type.improperList([Type.integer(0), map]);
  },
  // End iterator/1
  // Deps: []

  // Start keys/1
  "keys/1": (map) => {
    if (!Type.isMap(map)) {
      Interpreter.raiseBifError(["badmap", map], "maps", "keys", [map]);
    }

    return Type.list(Type.mapKeys(map));
  },
  // End keys/1
  // Deps: []

  // OTP walks the iterator as it goes, so the fun runs on the entries before a
  // broken part, and only then the badmap error is raised.
  // A key list that names a missing key is rejected whole, before the fun runs,
  // where OTP rejects only the batch of about 100 keys that the key is in.
  // Start map/2
  "map/2": (fun, mapOrIterator) => {
    if (!Type.isAnonymousFunction(fun) || fun.arity !== 2) {
      Interpreter.raiseBifError("badarg", "maps", "map", [fun, mapOrIterator]);
    }

    const {entries, isValid} = Type.isMap(mapOrIterator)
      ? {entries: Type.mapEntries(mapOrIterator), isValid: true}
      : Erlang_Maps["_iterator_entries/1"](mapOrIterator);

    const mappedEntries = entries.map(([key, value]) => [
      key,
      Interpreter.callAnonymousFunctionSync(fun, [key, value]),
    ]);

    if (!isValid) {
      Interpreter.raiseBifError(["badmap", mapOrIterator], "maps", "map", [
        fun,
        mapOrIterator,
      ]);
    }

    return Type.map(mappedEntries);
  },
  // End map/2
  // Deps: [:maps._iterator_entries/1]

  // Start async map/2
  "map@async/2": async (fun, mapOrIterator) => {
    if (!Type.isAnonymousFunction(fun) || fun.arity !== 2) {
      Interpreter.raiseBifError("badarg", "maps", "map", [fun, mapOrIterator]);
    }

    const {entries, isValid} = Type.isMap(mapOrIterator)
      ? {entries: Type.mapEntries(mapOrIterator), isValid: true}
      : Erlang_Maps["_iterator_entries/1"](mapOrIterator);

    const mappedEntries = [];

    for (const [key, value] of entries) {
      mappedEntries.push([
        key,
        await Interpreter.asyncCallAnonymousFunction(fun, [key, value]),
      ]);
    }

    if (!isValid) {
      Interpreter.raiseBifError(["badmap", mapOrIterator], "maps", "map", [
        fun,
        mapOrIterator,
      ]);
    }

    return Type.map(mappedEntries);
  },
  // End async map/2

  // Start merge/2
  "merge/2": (map1, map2) => {
    if (!Type.isMap(map1)) {
      Interpreter.raiseBifError(["badmap", map1], "maps", "merge", [
        map1,
        map2,
      ]);
    }

    if (!Type.isMap(map2)) {
      Interpreter.raiseBifError(["badmap", map2], "maps", "merge", [
        map1,
        map2,
      ]);
    }

    return Type.mapMerge(map1, map2);
  },
  // End merge/2
  // Deps: []

  // Start merge_with/3
  "merge_with/3": (combiner, map1, map2) => {
    if (!Type.isAnonymousFunction(combiner) || combiner.arity !== 3) {
      Interpreter.raiseBifError("badarg", "maps", "merge_with", [
        combiner,
        map1,
        map2,
      ]);
    }

    if (!Type.isMap(map1)) {
      Interpreter.raiseBifError(["badmap", map1], "maps", "merge_with", [
        combiner,
        map1,
        map2,
      ]);
    }

    if (!Type.isMap(map2)) {
      Interpreter.raiseBifError(["badmap", map2], "maps", "merge_with", [
        combiner,
        map1,
        map2,
      ]);
    }

    const pairs = [];

    for (const [key, value2] of Type.mapEntries(map2)) {
      const value1 = Type.mapGet(map1, key);

      const newValue =
        value1 !== undefined
          ? Interpreter.callAnonymousFunctionSync(combiner, [
              key,
              value1,
              value2,
            ])
          : value2;

      pairs.push([key, newValue]);
    }

    return Type.mapMerge(map1, Type.map(pairs));
  },
  // End merge_with/3
  // Deps: []

  // Start async merge_with/3
  "merge_with@async/3": async (combiner, map1, map2) => {
    if (!Type.isAnonymousFunction(combiner) || combiner.arity !== 3) {
      Interpreter.raiseBifError("badarg", "maps", "merge_with", [
        combiner,
        map1,
        map2,
      ]);
    }

    if (!Type.isMap(map1)) {
      Interpreter.raiseBifError(["badmap", map1], "maps", "merge_with", [
        combiner,
        map1,
        map2,
      ]);
    }

    if (!Type.isMap(map2)) {
      Interpreter.raiseBifError(["badmap", map2], "maps", "merge_with", [
        combiner,
        map1,
        map2,
      ]);
    }

    const pairs = [];

    for (const [key, value2] of Type.mapEntries(map2)) {
      const value1 = Type.mapGet(map1, key);

      const newValue =
        value1 !== undefined
          ? await Interpreter.asyncCallAnonymousFunction(combiner, [
              key,
              value1,
              value2,
            ])
          : value2;

      pairs.push([key, newValue]);
    }

    return Type.mapMerge(map1, Type.map(pairs));
  },
  // End async merge_with/3

  // Start next/1
  "next/1": (iterator) => {
    // Accepts what maps:next/1 accepts, without validating tuple tails: any
    // {key, value, iterator} tuple, a [path | map] improper list, or :none -
    // unlike the recursive is_iterator_valid/1.
    const items = Type.isImproperList(iterator)
      ? Type.listToArray(iterator)
      : null;

    const isIteratorShaped =
      (Type.isTuple(iterator) && Type.tupleSize(iterator) === 3) ||
      (items !== null &&
        items.length === 2 &&
        Type.isInteger(items[0]) &&
        Type.isMap(items[1])) ||
      (Type.isAtom(iterator) && Type.atomToString(iterator) === "none");

    if (!isIteratorShaped) {
      Interpreter.raiseBifError("badarg", "maps", "next", [iterator]);
    }

    if (Type.isTuple(iterator)) {
      return iterator;
    }

    if (items !== null) {
      return Type.mapEntries(items[1]).reduceRight(
        (acc, [key, value]) => Type.tuple([key, value, acc]),
        Type.atom("none"),
      );
    }

    return Type.atom("none");
  },
  // End next/1
  // Deps: []

  // Start put/3
  "put/3": (key, value, map) => {
    if (!Type.isMap(map)) {
      Interpreter.raiseBifError(["badmap", map], "maps", "put", [
        key,
        value,
        map,
      ]);
    }

    return Type.mapPut(map, key, value);
  },
  // End put/3
  // Deps: []

  // Start remove/2
  "remove/2": (key, map) => {
    if (!Type.isMap(map)) {
      Interpreter.raiseBifError(["badmap", map], "maps", "remove", [key, map]);
    }

    return Type.mapDelete(map, key);
  },
  // End remove/2
  // Deps: []

  // Start take/2
  "take/2": (key, map) => {
    if (!Type.isMap(map)) {
      Interpreter.raiseBifError(["badmap", map], "maps", "take", [key, map]);
    }

    const value = Erlang_Maps["get/3"](key, map, null);

    if (value === null) {
      return Type.atom("error");
    }

    const newMap = Erlang_Maps["remove/2"](key, map);

    return Type.tuple([value, newMap]);
  },
  // End take/2
  // Deps: [:maps.get/3, :maps.remove/2]

  // TODO: implement iterators
  // Start to_list/1
  "to_list/1": (mapOrIterator) => {
    if (!Type.isMap(mapOrIterator)) {
      Interpreter.raiseBifError(["badmap", mapOrIterator], "maps", "to_list", [
        mapOrIterator,
      ]);
    }

    return Type.list(
      Type.mapEntries(mapOrIterator).map(([key, value]) =>
        Type.tuple([key, value]),
      ),
    );
  },
  // End to_list/1
  // Deps: []

  // Start update/3
  "update/3": (key, value, map) => {
    if (!Type.isMap(map)) {
      Interpreter.raiseBifError(["badmap", map], "maps", "update", [
        key,
        value,
        map,
      ]);
    }

    if (Type.isFalse(Erlang_Maps["is_key/2"](key, map))) {
      Interpreter.raiseBifError(["badkey", key], "maps", "update", [
        key,
        value,
        map,
      ]);
    }

    return Erlang_Maps["put/3"](key, value, map);
  },
  // End update/3
  // Deps: [:maps.is_key/2, :maps.put/3]

  // Start values/1
  "values/1": (map) => {
    if (!Type.isMap(map)) {
      Interpreter.raiseBifError(["badmap", map], "maps", "values", [map]);
    }

    return Type.list(Type.mapValues(map));
  },
  // End values/1
  // Deps: []
};

export default Erlang_Maps;
