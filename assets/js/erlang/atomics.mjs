"use strict";

import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

// The reference of an atomics array leads to a BigInt64Array, or to a BigUint64Array when the array is
// unsigned (see :erts_internal.atomics_new/2). Both wrap around at 64 bits the way the BEAM does.

const Erlang_Atomics = {
  // Returns the array of the reference, or null for a term that isn't a reference of an array of the
  // kind.
  // Start _get_array/2
  "_get_array/2": (term, kind) => {
    if (!Type.isReference(term)) {
      return null;
    }

    const object = ERTS.nativeObjectRegistry.get(term);

    return object?.[Symbol.for("hologram.atomic_array")] === kind
      ? object
      : null;
  },
  // End _get_array/2
  // Deps: []

  // Returns the {array, offset} of an atomic, or null when the index is wrong or the reference isn't one
  // of an array of the kind.
  // Start _get_atomic/3
  "_get_atomic/3": (ref, index, kind) => {
    const array = Erlang_Atomics["_get_array/2"](ref, kind);

    if (
      array === null ||
      !Type.isInteger(index) ||
      index < 1 ||
      index > array.length
    ) {
      return null;
    }

    return {array, offset: Number(index) - 1};
  },
  // End _get_atomic/3
  // Deps: [:atomics._get_array/2]

  // Returns the increment as a bigint, or null when it's neither a signed nor an unsigned 64-bit
  // integer. Which of the two the array holds doesn't matter.
  // Start _get_increment/1
  "_get_increment/1": (term) => {
    if (!Type.isInteger(term)) {
      return null;
    }

    const value = Type.integerToBigInt(term);

    return BigInt.asIntN(64, value) === value ||
      BigInt.asUintN(64, value) === value
      ? value
      : null;
  },
  // End _get_increment/1
  // Deps: []

  // Returns the value as a bigint, or null when the array can't hold it.
  // Start _get_value/2
  "_get_value/2": (array, term) => {
    if (!Type.isInteger(term)) {
      return null;
    }

    const value = Type.integerToBigInt(term);

    const wrapped =
      array instanceof BigInt64Array
        ? BigInt.asIntN(64, value)
        : BigInt.asUintN(64, value);

    return wrapped === value ? value : null;
  },
  // End _get_value/2
  // Deps: []

  // Start add/3
  "add/3": (ref, index, increment) => {
    const atomic = Erlang_Atomics["_get_atomic/3"](ref, index, "atomics");
    const value = Erlang_Atomics["_get_increment/1"](increment);

    if (atomic === null || value === null) {
      Interpreter.raiseBifError("badarg", "atomics", "add", [
        ref,
        index,
        increment,
      ]);
    }

    atomic.array[atomic.offset] += value;

    return Type.atom("ok");
  },
  // End add/3
  // Deps: [:atomics._get_atomic/3, :atomics._get_increment/1]

  // Start add_get/3
  "add_get/3": (ref, index, increment) => {
    const atomic = Erlang_Atomics["_get_atomic/3"](ref, index, "atomics");
    const value = Erlang_Atomics["_get_increment/1"](increment);

    if (atomic === null || value === null) {
      Interpreter.raiseBifError("badarg", "atomics", "add_get", [
        ref,
        index,
        increment,
      ]);
    }

    const {array, offset} = atomic;
    array[offset] += value;

    // Read back, since the array wraps the sum around.
    return Type.integer(array[offset]);
  },
  // End add_get/3
  // Deps: [:atomics._get_atomic/3, :atomics._get_increment/1]

  // Start compare_exchange/4
  "compare_exchange/4": (ref, index, expected, desired) => {
    const atomic = Erlang_Atomics["_get_atomic/3"](ref, index, "atomics");
    let expectedValue = null;
    let desiredValue = null;

    if (atomic !== null) {
      expectedValue = Erlang_Atomics["_get_value/2"](atomic.array, expected);
      desiredValue = Erlang_Atomics["_get_value/2"](atomic.array, desired);
    }

    if (expectedValue === null || desiredValue === null) {
      Interpreter.raiseBifError("badarg", "atomics", "compare_exchange", [
        ref,
        index,
        expected,
        desired,
      ]);
    }

    const {array, offset} = atomic;
    const oldValue = array[offset];

    if (oldValue !== expectedValue) {
      return Type.integer(oldValue);
    }

    array[offset] = desiredValue;

    return Type.atom("ok");
  },
  // End compare_exchange/4
  // Deps: [:atomics._get_atomic/3, :atomics._get_value/2]

  // Start exchange/3
  "exchange/3": (ref, index, desired) => {
    const atomic = Erlang_Atomics["_get_atomic/3"](ref, index, "atomics");

    const value =
      atomic === null
        ? null
        : Erlang_Atomics["_get_value/2"](atomic.array, desired);

    if (value === null) {
      Interpreter.raiseBifError("badarg", "atomics", "exchange", [
        ref,
        index,
        desired,
      ]);
    }

    const {array, offset} = atomic;
    const oldValue = array[offset];
    array[offset] = value;

    return Type.integer(oldValue);
  },
  // End exchange/3
  // Deps: [:atomics._get_atomic/3, :atomics._get_value/2]

  // Start get/2
  "get/2": (ref, index) => {
    const atomic = Erlang_Atomics["_get_atomic/3"](ref, index, "atomics");

    if (atomic === null) {
      Interpreter.raiseBifError("badarg", "atomics", "get", [ref, index]);
    }

    return Type.integer(atomic.array[atomic.offset]);
  },
  // End get/2
  // Deps: [:atomics._get_atomic/3]

  // Start info/1
  "info/1": (ref) => {
    const array = Erlang_Atomics["_get_array/2"](ref, "atomics");

    if (array === null) {
      Interpreter.raiseBifError("badarg", "atomics", "info", [ref]);
    }

    const isSigned = array instanceof BigInt64Array;

    return Type.map([
      [Type.atom("max"), Type.integer(2n ** (isSigned ? 63n : 64n) - 1n)],
      // What the BEAM takes: 8 bytes for each atomic, and 40 for the array itself
      [Type.atom("memory"), Type.integer(40 + 8 * array.length)],
      [Type.atom("min"), Type.integer(isSigned ? -(2n ** 63n) : 0)],
      [Type.atom("size"), Type.integer(array.length)],
    ]);
  },
  // End info/1
  // Deps: [:atomics._get_array/2]

  // Start put/3
  "put/3": (ref, index, term) => {
    const atomic = Erlang_Atomics["_get_atomic/3"](ref, index, "atomics");

    const value =
      atomic === null
        ? null
        : Erlang_Atomics["_get_value/2"](atomic.array, term);

    if (value === null) {
      Interpreter.raiseBifError("badarg", "atomics", "put", [ref, index, term]);
    }

    atomic.array[atomic.offset] = value;

    return Type.atom("ok");
  },
  // End put/3
  // Deps: [:atomics._get_atomic/3, :atomics._get_value/2]
};

export default Erlang_Atomics;
