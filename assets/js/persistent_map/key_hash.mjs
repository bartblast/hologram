"use strict";

import AtomOrder from "./atom_order.mjs";
import Bitstring from "../bitstring.mjs";
import DeepWalk, {MAX_DEPTH} from "../deep_walk.mjs";
import Type from "../type.mjs";

// The 32-bit hash a persistent map's trie places its keys by. Keys that
// KeyOrder says are equal hash equal, apart from references with different
// numbers of ID words (see #feedReference). Each term feeds 32-bit words into a
// murmur3-style mixing step, starting with a tag for its type, so that 1 and
// 1.0 hash differently, and a finalizer spreads the bits of the result. Atoms
// hash by their AtomOrder number, the way the BEAM hashes atoms by their index
// in its atom table, so hashing a key numbers the atoms in it that the client
// hasn't seen yet. A container MAX_DEPTH levels down feeds in as its own hash,
// so that a deeply nested key doesn't overflow the stack.
export default class KeyHash {
  static #TYPE_TAGS = {
    anonymous_function: 1,
    atom: 2,
    bitstring: 3,
    float: 4,
    integer: 5,
    list: 6,
    map: 7,
    native_record: 8,
    pid: 9,
    port: 10,
    reference: 11,
    tuple: 12,
  };

  static #MIN_INT32 = -2147483648n;
  static #MAX_INT32 = 2147483647n;

  static #floatView = new DataView(new ArrayBuffer(8));

  // Returns an unsigned 32-bit integer.
  static hash(term) {
    return DeepWalk.fold(term, KeyHash._hashStep);
  }

  // _feedTerm and _hashStep aren't # methods, as they run for every nested term and the es2021
  // bundle turns a call to a private static method into a checked one.
  static _feedTerm(state, term, depth, results) {
    const type = Type.typeOf(term);

    state = KeyHash.#mix(state, KeyHash.#TYPE_TAGS[type]);

    switch (type) {
      case "anonymous_function":
        return KeyHash.#feedFun(state, term, depth, results);

      case "atom":
        return KeyHash.#mix(state, AtomOrder.number(Type.atomToString(term)));

      case "bitstring":
        return KeyHash.#feedBitstring(state, term);

      case "float":
        return KeyHash.#feedFloat(state, Type.floatToNumber(term));

      case "integer":
        return KeyHash.#feedInteger(state, Type.integerToBigInt(term));

      case "list":
        return KeyHash.#feedList(state, term, depth, results);

      case "map":
        return KeyHash.#feedMap(state, term, depth, results);

      case "native_record":
        return KeyHash.#feedNativeRecord(state, term, depth, results);

      case "pid":
      case "port":
        return KeyHash.#feedPidOrPort(state, term);

      case "reference":
        return KeyHash.#feedReference(state, term);

      case "tuple":
        return KeyHash.#feedTuple(state, term, depth, results);
    }
  }

  static _hashStep(term, depth, results) {
    return KeyHash.#finalize(KeyHash._feedTerm(0, term, depth, results));
  }

  static #feedBitstring(state, bitstring) {
    const bytes = Bitstring.toBytes(bitstring);
    const leftoverBitCount = Bitstring.leftoverBitCount(bitstring);

    // Bits past the end of a bitstring that doesn't fill its last byte may be
    // set, and KeyOrder ignores them, so they're masked out here as well.
    const completeByteCount =
      leftoverBitCount === 0 ? bytes.length : bytes.length - 1;

    for (let i = 0; i < completeByteCount; ++i) {
      state = KeyHash.#mix(state, bytes[i]);
    }

    if (leftoverBitCount !== 0) {
      const mask = (0xff << (8 - leftoverBitCount)) & 0xff;
      state = KeyHash.#mix(state, bytes[completeByteCount] & mask);
    }

    state = KeyHash.#mix(state, bytes.length);

    return KeyHash.#mix(state, leftoverBitCount);
  }

  static #feedFloat(state, value) {
    // The bits of -0.0 and 0.0 differ, as they're different keys.
    KeyHash.#floatView.setFloat64(0, value);
    state = KeyHash.#mix(state, KeyHash.#floatView.getInt32(0));

    return KeyHash.#mix(state, KeyHash.#floatView.getInt32(4));
  }

  // A capture is the same key as another capture of the same function, and a
  // compiled fun as another compiled fun with the same module, index, oldUniq,
  // arity, newUniq and env. Any other fun is the same key only as itself. A tag
  // word tells the three kinds apart: 0 plain, 1 capture, 2 compiled.
  static #feedFun(state, fun, depth, results) {
    if (fun.capturedModule !== null) {
      state = KeyHash.#mix(state, 1);
      state = KeyHash.#feedString(state, fun.capturedModule);
      state = KeyHash.#feedString(state, fun.capturedFunction);

      return KeyHash.#mix(state, fun.arity);
    }

    if (fun.lambda !== null) {
      if (depth === MAX_DEPTH) {
        return KeyHash.#mix(state, DeepWalk.cut(fun, results));
      }

      return KeyHash.#feedCompiledFun(state, fun, depth, results);
    }

    state = KeyHash.#mix(state, 0);

    return KeyHash.#mix(state, fun.uniq | 0);
  }

  static #feedCompiledFun(state, fun, depth, results) {
    state = KeyHash.#mix(state, 2);
    state = KeyHash.#feedString(state, Type.atomToString(fun.context.module));
    state = KeyHash.#mix(state, fun.index | 0);
    state = KeyHash.#mix(state, fun.oldUniq | 0);
    state = KeyHash.#mix(state, fun.arity);

    if (fun.newUniq === null) {
      state = KeyHash.#mix(state, 0);
    } else {
      state = KeyHash.#mix(state, 1);
      state = KeyHash.#feedBitstring(state, fun.newUniq);
    }

    state = KeyHash.#mix(state, fun.env.length);

    for (let i = 0; i < fun.env.length; ++i) {
      state = KeyHash._feedTerm(state, fun.env[i], depth + 1, results);
    }

    return state;
  }

  // A value in the signed 32-bit range feeds one word. A larger one feeds its
  // sign, then its absolute value in 32-bit chunks from the lowest, then the
  // chunk count.
  static #feedInteger(state, value) {
    if (value >= KeyHash.#MIN_INT32 && value <= KeyHash.#MAX_INT32) {
      return KeyHash.#mix(state, Number(value));
    }

    const isNegative = value < 0n;
    let absValue = isNegative ? -value : value;
    let chunkCount = 0;

    state = KeyHash.#mix(state, isNegative ? 1 : 0);

    while (absValue !== 0n) {
      state = KeyHash.#mix(state, Number(absValue & 0xffffffffn) | 0);
      absValue >>= 32n;
      ++chunkCount;
    }

    return KeyHash.#mix(state, chunkCount);
  }

  // An improper list gives its heads, then its tail as the last item, so the
  // items and the flag together tell [1, 2] and [1 | 2] apart.
  static #feedList(state, list, depth, results) {
    if (depth === MAX_DEPTH && !Type.isEmptyList(list)) {
      return KeyHash.#mix(state, DeepWalk.cut(list, results));
    }

    let itemCount = 0;

    for (const item of Type.listItems(list)) {
      state = KeyHash._feedTerm(state, item, depth + 1, results);
      ++itemCount;
    }

    state = KeyHash.#mix(state, itemCount);

    return KeyHash.#mix(state, Type.isProperList(list) ? 1 : 0);
  }

  // Entries hash on their own and are summed, so the order the entries sit in
  // doesn't change the hash.
  static #feedMap(state, map, depth, results) {
    if (depth === MAX_DEPTH) {
      return KeyHash.#mix(state, DeepWalk.cut(map, results));
    }

    const entries = Type.mapEntries(map);
    let entriesHash = 0;

    for (let i = 0; i < entries.length; ++i) {
      const [key, value] = entries[i];
      const keyHash = KeyHash._hashStep(key, depth + 1, results);
      const valueHash = KeyHash._hashStep(value, depth + 1, results);
      const entryHash = keyHash ^ Math.imul(valueHash, 3);

      entriesHash = (entriesHash + KeyHash.#finalize(entryHash)) | 0;
    }

    state = KeyHash.#mix(state, entries.length);

    return KeyHash.#mix(state, entriesHash);
  }

  // The definition feeds in before the values, so records that differ only in their module, name,
  // export or field names hash apart.
  static #feedNativeRecord(state, record, depth, results) {
    if (depth === MAX_DEPTH) {
      return KeyHash.#mix(state, DeepWalk.cut(record, results));
    }

    const fieldNames = Type.nativeRecordFieldNames(record);
    const values = Type.nativeRecordValues(record);

    state = KeyHash._feedTerm(state, Type.nativeRecordModule(record));
    state = KeyHash._feedTerm(state, Type.nativeRecordName(record));
    state = KeyHash.#mix(state, Type.nativeRecordIsExported(record) ? 1 : 0);
    state = KeyHash.#mix(state, fieldNames.length);

    for (let i = 0; i < fieldNames.length; ++i) {
      state = KeyHash._feedTerm(state, fieldNames[i], depth + 1, results);
      state = KeyHash._feedTerm(state, values[i], depth + 1, results);
    }

    return state;
  }

  static #feedPidOrPort(state, term) {
    state = KeyHash.#feedString(state, term.node);

    return KeyHash.#feedWords(state, term.segments);
  }

  // Two references that differ only by zeros at the end of their ID words, like
  // [5] and [5, 0], are equal, since the BEAM counts a missing word as zero. But
  // when the BEAM hashes a reference, it also hashes the number of words, so it
  // keeps the two as separate keys in big maps, in all ETS tables but
  // ordered_set ones and in :persistent_term. That looks like a bug in OTP, see
  // https://github.com/erlang/otp/issues/12512. We copy it on purpose, to give
  // the same results as the server. Once OTP fixes it, feed
  // Type.significantIdWords() here instead of all the words.
  //
  // Only references decoded from bytes or text written by hand can differ this
  // way, since make_ref/0 always gives the same number of words.
  static #feedReference(state, reference) {
    state = KeyHash.#feedString(state, reference.node);
    state = KeyHash.#mix(state, reference.creation | 0);

    return KeyHash.#feedWords(state, reference.idWords);
  }

  static #feedString(state, string) {
    for (let i = 0; i < string.length; ++i) {
      state = KeyHash.#mix(state, string.charCodeAt(i));
    }

    return KeyHash.#mix(state, string.length);
  }

  static #feedTuple(state, tuple, depth, results) {
    if (depth === MAX_DEPTH) {
      return KeyHash.#mix(state, DeepWalk.cut(tuple, results));
    }

    const items = Type.tupleToArray(tuple);

    state = KeyHash.#mix(state, items.length);

    for (let i = 0; i < items.length; ++i) {
      state = KeyHash._feedTerm(state, items[i], depth + 1, results);
    }

    return state;
  }

  static #feedWords(state, words) {
    for (let i = 0; i < words.length; ++i) {
      const word = words[i];

      // A port ID takes up to 64 bits, and it's a BigInt when a Number can't hold it exactly.
      if (typeof word === "bigint") {
        state = KeyHash.#mix(state, Number(BigInt.asIntN(32, word)));
        state = KeyHash.#mix(state, Number(BigInt.asIntN(32, word >> 32n)));
      } else {
        state = KeyHash.#mix(state, word | 0);
      }
    }

    return KeyHash.#mix(state, words.length);
  }

  // murmur3's fmix32
  static #finalize(state) {
    state ^= state >>> 16;
    state = Math.imul(state, 0x85ebca6b);
    state ^= state >>> 13;
    state = Math.imul(state, 0xc2b2ae35);
    state ^= state >>> 16;

    return state >>> 0;
  }

  // murmur3's step for one 32-bit word
  static #mix(state, word) {
    let k = Math.imul(word, 0xcc9e2d51);
    k = (k << 15) | (k >>> 17);
    k = Math.imul(k, 0x1b873593);

    state ^= k;
    state = (state << 13) | (state >>> 19);

    return (Math.imul(state, 5) + 0xe6546b64) | 0;
  }
}
