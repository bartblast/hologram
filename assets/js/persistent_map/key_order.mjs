"use strict";

import AtomOrder from "./atom_order.mjs";
import Bitstring from "../bitstring.mjs";
import createTermComparer from "../term_comparer.mjs";
import FlatMap from "./flat_map.mjs";
import StringOrder from "../string_order.mjs";
import Type from "../type.mjs";

// The order a persistent map sorts its keys in: the BEAM's exact term order,
// where every integer comes before every float and two terms are equal only
// when they are the same key. Two atom keys compare by their AtomOrder number,
// as OTP 26 and later sort a flat map's atom keys, while atoms nested inside a
// key compare by name. Pids, ports, references and funs get an order of our
// own, consistent with which of them are the same key.
export default class KeyOrder {
  static #TYPE_RANKS = {
    integer: 0,
    float: 1,
    atom: 2,
    reference: 3,
    anonymous_function: 4,
    port: 5,
    pid: 6,
    tuple: 7,
    native_record: 8,
    map: 9,
    list: 10,
    bitstring: 11,
  };

  // Returns -1, 0 or 1.
  static compare(term1, term2) {
    if (Type.isAtom(term1) && Type.isAtom(term2)) {
      if (term1 === term2) return 0;

      return AtomOrder.number(Type.atomToString(term1)) <
        AtomOrder.number(Type.atomToString(term2))
        ? -1
        : 1;
    }

    return KeyOrder.compareNested(term1, term2);
  }

  // Compares terms that sit inside a key, where atoms compare by name.
  static compareNested(term1, term2) {
    return comparer.compare(term1, term2);
  }

  // It isn't a # method, as it runs for every nested term and the es2021 bundle turns a call to a
  // private static method into a checked one.
  static _compareStep(term1, term2, depth) {
    if (term1 === term2) return 0;

    const type1 = Type.typeOf(term1);
    const rank1 = KeyOrder.#TYPE_RANKS[type1];
    const rank2 = KeyOrder.#TYPE_RANKS[Type.typeOf(term2)];

    if (rank1 !== rank2) {
      return rank1 < rank2 ? -1 : 1;
    }

    if (comparer.mustDefer(depth)) return comparer.defer(term1, term2);

    switch (type1) {
      case "anonymous_function":
        return KeyOrder.#compareFuns(term1, term2, depth);

      case "atom":
        return StringOrder.compare(
          Type.atomToString(term1),
          Type.atomToString(term2),
        );

      case "bitstring":
        return Bitstring.compare(term1, term2);

      case "float":
        return KeyOrder.#compareFloats(
          Type.floatToNumber(term1),
          Type.floatToNumber(term2),
        );

      case "integer":
        return KeyOrder.#compareValues(
          Type.integerToBigInt(term1),
          Type.integerToBigInt(term2),
        );

      case "list":
        return KeyOrder.#compareLists(term1, term2, depth);

      case "map":
        return KeyOrder.#compareMaps(term1, term2, depth);

      case "native_record":
        return KeyOrder.#compareNativeRecords(term1, term2, depth);

      case "pid":
      case "port":
        return KeyOrder.#comparePidsOrPorts(term1, term2);

      case "reference":
        return KeyOrder.#compareReferences(term1, term2);

      case "tuple":
        return KeyOrder.#compareTuples(term1, term2, depth);
    }
  }

  // Both lists hold numbers. Compares by length, then from the last item down.
  // Comparing the length first keeps the order transitive: starting from the
  // last shared item would start at a different index for each pair.
  static #compareArraysFromLast(array1, array2) {
    if (array1.length !== array2.length) {
      return array1.length < array2.length ? -1 : 1;
    }

    for (let i = array1.length - 1; i >= 0; --i) {
      if (array1[i] !== array2[i]) {
        return array1[i] < array2[i] ? -1 : 1;
      }
    }

    return 0;
  }

  // -0.0 and 0.0 are different keys, and -0.0 comes first.
  static #compareFloats(value1, value2) {
    if (value1 !== value2) {
      return value1 < value2 ? -1 : 1;
    }

    if (Object.is(value1, value2)) return 0;

    return Object.is(value1, -0) ? -1 : 1;
  }

  // A capture is the same key as another capture of the same function, and a
  // compiled fun as another compiled fun with the same module, index, oldUniq,
  // arity, newUniq and env. Any other fun is the same key only as itself.
  // Captures come first, then compiled funs, then other funs. That isn't the
  // BEAM's order, it only has to agree with which funs are the same key.
  static #compareFuns(fun1, fun2, depth) {
    const kindRank1 = KeyOrder.#funKindRank(fun1);
    const kindRank2 = KeyOrder.#funKindRank(fun2);

    if (kindRank1 !== kindRank2) {
      return kindRank1 < kindRank2 ? -1 : 1;
    }

    switch (kindRank1) {
      case 0:
        return (
          StringOrder.compare(fun1.capturedModule, fun2.capturedModule) ||
          StringOrder.compare(fun1.capturedFunction, fun2.capturedFunction) ||
          KeyOrder.#compareValues(fun1.arity, fun2.arity)
        );

      case 1:
        return KeyOrder.#compareCompiledFuns(fun1, fun2, depth);

      default:
        return KeyOrder.#compareValues(fun1.uniq, fun2.uniq);
    }
  }

  // Compares by module name, index, oldUniq, arity, newUniq (null first), env
  // length, then the env items, as Interpreter compares compiled funs for
  // strict equality.
  static #compareCompiledFuns(fun1, fun2, depth) {
    const order =
      StringOrder.compare(
        Type.atomToString(fun1.context.module),
        Type.atomToString(fun2.context.module),
      ) ||
      KeyOrder.#compareValues(fun1.index, fun2.index) ||
      KeyOrder.#compareValues(fun1.oldUniq, fun2.oldUniq) ||
      KeyOrder.#compareValues(fun1.arity, fun2.arity) ||
      KeyOrder.#compareNewUniqs(fun1.newUniq, fun2.newUniq) ||
      KeyOrder.#compareValues(fun1.env.length, fun2.env.length);

    if (order !== 0) {
      return order;
    }

    return KeyOrder.#compareTermArrays(fun1.env, fun2.env, depth);
  }

  // 0 for a capture, 1 for a compiled fun and 2 for any other fun.
  static #funKindRank(fun) {
    if (fun.capturedModule !== null) return 0;
    if (fun.lambda !== null) return 1;

    return 2;
  }

  // Lists compare element by element. When the shared elements are equal,
  // the tails decide: a proper list's tail is the empty list, an improper
  // list's tail is the last item listToArray gives, and elements remaining
  // in the longer list form a nonempty list tail.
  static #compareLists(list1, list2, depth) {
    const items1 = Type.listToArray(list1);
    const items2 = Type.listToArray(list2);
    const isProper1 = Type.isProperList(list1);
    const isProper2 = Type.isProperList(list2);

    const elementCount1 = isProper1 ? items1.length : items1.length - 1;
    const elementCount2 = isProper2 ? items2.length : items2.length - 1;

    const sharedCount = Math.min(elementCount1, elementCount2);

    for (let i = 0; i < sharedCount; ++i) {
      const itemOrder = KeyOrder._compareStep(items1[i], items2[i], depth + 1);

      if (itemOrder !== 0) {
        return itemOrder;
      }
    }

    const exhausted1 = elementCount1 === sharedCount;
    const exhausted2 = elementCount2 === sharedCount;

    if (exhausted1 && exhausted2) {
      if (isProper1 && isProper2) return 0;

      // The empty tail of a proper list against an improper list's tail
      if (isProper1) return -KeyOrder.#compareTailWithList(items2);
      if (isProper2) return KeyOrder.#compareTailWithList(items1);

      return KeyOrder._compareStep(items1.at(-1), items2.at(-1), depth + 1);
    }

    if (exhausted1) {
      // The empty tail precedes any nonempty list remainder
      if (isProper1) return -1;

      return KeyOrder.#compareTailWithList(items1);
    }

    if (isProper2) return 1;

    return -KeyOrder.#compareTailWithList(items2);
  }

  // Maps compare by size, then by their keys in ascending order, then by the
  // values in that key order. A map doesn't hold two keys that key order calls
  // equal, as it is keyed by KeyOrder itself, so sorting by key alone gives one
  // order whatever the map's iteration order. The one exception is a map that
  // holds equal references with different numbers of ID words, big or shrunk
  // from a big one (see KeyHash.#feedReference).
  static #compareMaps(map1, map2, depth) {
    const entries1 = Type.mapEntries(map1);
    const entries2 = Type.mapEntries(map2);

    if (entries1.length !== entries2.length) {
      return entries1.length < entries2.length ? -1 : 1;
    }

    if (entries1.length > FlatMap.MAX_SIZE && comparer.isTooDeepToSort(depth)) {
      return comparer.deferMaps(map1, map2, depth);
    }

    const sorted1 = KeyOrder.#sortEntries(map1, entries1, depth);
    const sorted2 = KeyOrder.#sortEntries(map2, entries2, depth);

    for (let i = 0; i < sorted1.length; ++i) {
      const keyOrder = KeyOrder._compareStep(
        sorted1[i][0],
        sorted2[i][0],
        depth + 1,
      );

      if (keyOrder !== 0) {
        return keyOrder;
      }
    }

    for (let i = 0; i < sorted1.length; ++i) {
      const valueOrder = KeyOrder._compareStep(
        sorted1[i][1],
        sorted2[i][1],
        depth + 1,
      );

      if (valueOrder !== 0) {
        return valueOrder;
      }
    }

    return 0;
  }

  // A missing newUniq (a fun built by hand) comes first.
  static #compareNewUniqs(newUniq1, newUniq2) {
    if (newUniq1 === null || newUniq2 === null) {
      return KeyOrder.#compareValues(
        newUniq1 === null ? 0 : 1,
        newUniq2 === null ? 0 : 1,
      );
    }

    return Bitstring.compare(newUniq1, newUniq2);
  }

  // Native records compare by module, then name, then export (not exported first), then field
  // count, then field names and then values, both in declaration order, as in the BEAM's order.
  static #compareNativeRecords(record1, record2, depth) {
    const fieldNames1 = Type.nativeRecordFieldNames(record1);
    const fieldNames2 = Type.nativeRecordFieldNames(record2);

    const order =
      KeyOrder._compareStep(
        Type.nativeRecordModule(record1),
        Type.nativeRecordModule(record2),
        depth + 1,
      ) ||
      KeyOrder._compareStep(
        Type.nativeRecordName(record1),
        Type.nativeRecordName(record2),
        depth + 1,
      ) ||
      KeyOrder.#compareValues(
        Type.nativeRecordIsExported(record1),
        Type.nativeRecordIsExported(record2),
      ) ||
      KeyOrder.#compareValues(fieldNames1.length, fieldNames2.length);

    if (order !== 0) {
      return order;
    }

    return (
      KeyOrder.#compareTermArrays(fieldNames1, fieldNames2, depth) ||
      KeyOrder.#compareTermArrays(
        Type.nativeRecordValues(record1),
        Type.nativeRecordValues(record2),
        depth,
      )
    );
  }

  static #comparePidsOrPorts(term1, term2) {
    return (
      KeyOrder.#compareArraysFromLast(term1.segments, term2.segments) ||
      StringOrder.compare(term1.node, term2.node)
    );
  }

  static #compareReferences(ref1, ref2) {
    return (
      StringOrder.compare(ref1.node, ref2.node) ||
      KeyOrder.#compareValues(ref1.creation, ref2.creation) ||
      KeyOrder.#compareArraysFromLast(
        Type.significantIdWords(ref1),
        Type.significantIdWords(ref2),
      )
    );
  }

  // Compares two arrays of terms of the same length item by item.
  static #compareTermArrays(items1, items2, depth) {
    for (let i = 0; i < items1.length; ++i) {
      const itemOrder = KeyOrder._compareStep(items1[i], items2[i], depth + 1);

      if (itemOrder !== 0) {
        return itemOrder;
      }
    }

    return 0;
  }

  static #compareTuples(tuple1, tuple2, depth) {
    const items1 = Type.tupleToArray(tuple1);
    const items2 = Type.tupleToArray(tuple2);

    if (items1.length !== items2.length) {
      return items1.length < items2.length ? -1 : 1;
    }

    return KeyOrder.#compareTermArrays(items1, items2, depth);
  }

  static #compareValues(value1, value2) {
    if (value1 === value2) return 0;

    return value1 < value2 ? -1 : 1;
  }

  // Sorts a map's entries by key, with atom keys by name. A map of up to FlatMap.MAX_SIZE keys gives
  // its entries in key order already, apart from its atom keys, which it keeps next to each other but
  // sorted by their AtomOrder number.
  static #sortEntries(map, entries, depth) {
    if (entries.length > FlatMap.MAX_SIZE) {
      return comparer.sortedEntries(map, entries, depth);
    }

    let start = 0;
    while (start < entries.length && !Type.isAtom(entries[start][0])) ++start;

    let end = start;
    while (end < entries.length && Type.isAtom(entries[end][0])) ++end;

    if (end - start < 2) return entries;

    const atomEntries = entries
      .slice(start, end)
      .sort(([atom1], [atom2]) =>
        StringOrder.compare(Type.atomToString(atom1), Type.atomToString(atom2)),
      );

    for (let i = start; i < end; ++i) {
      entries[i] = atomEntries[i - start];
    }

    return entries;
  }

  // Compares an improper list's tail with any list, such as the empty tail of
  // a proper list or the elements remaining in a longer list. The tail is
  // never a list, so its type rank alone decides. Takes the improper list's
  // items, the tail last.
  static #compareTailWithList(improperListItems) {
    const tailRank =
      KeyOrder.#TYPE_RANKS[Type.typeOf(improperListItems.at(-1))];

    return tailRank < KeyOrder.#TYPE_RANKS.list ? -1 : 1;
  }
}

// Private static fields are slow in the es2021 bundle, so it's kept outside the class.
const comparer = createTermComparer(KeyOrder._compareStep);
