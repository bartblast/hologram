"use strict";

import DeepWalk, {MAX_DEPTH} from "./deep_walk.mjs";
import ERTS from "./erts.mjs";
import Interpreter from "./interpreter.mjs";
import Type from "./type.mjs";

// How many levels deep box() goes before it raises. A plain object's getters can make new objects
// each time they're read, so a value can go on without end.
const MAX_LEVELS = 1_000_000;

export default class JsInterop {
  // Makes the atom of a name given as JavaScript text. Raises what binary_to_atom/2 raises for a name
  // with more characters than an atom can have. Anything that isn't a string goes through unchecked.
  static atomFromName(name) {
    if (typeof name === "string" && Type.isAtomTextTooLong(name)) {
      // This function has no frame of its own, so the top one is of the code that runs it, like
      // JS.call/4. The empty caller keeps that frame in the stacktrace.
      Interpreter.raiseBifError(
        "system_limit",
        "erlang",
        "binary_to_atom",
        [Type.bitstring(name), Type.atom("utf8")],
        undefined,
        null,
        {},
      );
    }

    return Type.atom(name);
  }

  // Converts a JavaScript value to a Hologram boxed type.
  static box(value) {
    return $._boxValue(value, false);
  }

  // Like box() but uses atom keys for plain objects (matching Elixir action param conventions).
  // Goes through arrays and nested objects. Boxes other values the way box() does.
  // A lone surrogate in a key becomes U+FFFD, so the atom is the one binary_to_atom/2 makes from the
  // same text. A key with more characters than an atom can have raises, as it does there.
  static boxActionParam(value) {
    return $._boxValue(value, true);
  }

  // Boxes a value nested the given number of levels deep in what box() or boxActionParam() was
  // given. It's the step of DeepWalk.fold(), with no walk for a value that holds no other values.
  //
  // Not a # method, and neither are the helpers box() calls on every value, as the es2021 bundle
  // turns a call to a private static method into a checked one.
  static _boxStep(value, depth, results, walk) {
    if (value === null) {
      return Type.nil();
    }

    switch (typeof value) {
      case "bigint":
        return Type.nativeValueStruct("bigint", Type.integer(value));

      case "boolean":
        return Type.boolean(value);

      case "number":
        if (Number.isInteger(value)) {
          return Type.integer(value);
        }

        if (!Number.isFinite(value)) {
          return $.#boxNonFiniteNumber(value);
        }

        return Type.float(value);

      case "string":
        return Type.bitstring(value);

      case "undefined":
        return Type.nativeValueStruct("undefined", Type.nil());
    }

    if (Array.isArray(value)) {
      if (depth === MAX_DEPTH) return $.#cut(value, results, walk);

      // The walk that starts over goes into the items #childrenOf() read
      const source = results === null ? value : $._items(value, walk);

      // A for loop, not map() with a closure, as this runs for every array. The length is read
      // once, as map() does, so an index getter that adds items doesn't add them to the list.
      const items = [];
      const length = $._arrayLength(source);

      for (let i = 0; i < length; ++i) {
        items.push($._boxStep(source[i], depth + 1, results, walk));
      }

      return Type.list(items);
    }

    if (value instanceof Promise) {
      return $._registerOnce(value, ERTS.registerPromise, results, walk);
    }

    if ($._isPlainObject(value)) {
      if (depth === MAX_DEPTH) return $.#cut(value, results, walk);

      let entries;

      if (results === null) {
        entries = Object.entries(value);
        walk.readEntries.push(value, entries);
      } else {
        entries = $._entries(value, walk);
      }

      // A for loop, not map() with a closure, as this runs for every plain object
      const atomKeys = walk.atomKeys;
      const pairs = [];

      for (let i = 0; i < entries.length; ++i) {
        const key = entries[i][0];

        pairs.push([
          atomKeys ? $.atomFromName(key.toWellFormed()) : Type.bitstring(key),
          $._boxStep(entries[i][1], depth + 1, results, walk),
        ]);
      }

      return Type.map(pairs);
    }

    return $._registerOnce(value, $.#boxOpaqueNativeValue, results, walk);
  }

  // Float terms can't hold NaN or infinity, so these box as native values
  // that unbox back to the original JS number.
  static #boxNonFiniteNumber(value) {
    let name;

    if (Number.isNaN(value)) {
      name = "nan";
    } else if (value > 0) {
      name = "infinity";
    } else {
      name = "neg_infinity";
    }

    return Type.nativeValueStruct("number", Type.atom(name));
  }

  static #boxOpaqueNativeValue(value) {
    const ref = ERTS.registerNativeObject(value);

    return Type.nativeValueStruct(typeof value, ref);
  }

  // A value nested thousands of levels deep would overflow the stack in a plain recursion, so the
  // values that hold other values go through DeepWalk.fold(). Its first run is made here, so a
  // shallow value doesn't pay for the closures the fold takes. A value that contains itself raises.
  static _boxValue(value, atomKeys) {
    if (
      typeof value !== "object" ||
      (!Array.isArray(value) && !$._isPlainObject(value))
    ) {
      return $._boxStep(value, 0, null, null);
    }

    const walk = {
      atomKeys: atomKeys,
      // The entries read from the plain objects, by the object, once the walk starts over.
      entries: null,
      // The items read from the arrays, by the array, once the walk starts over.
      items: null,
      // The plain objects the first, thrown away run of the step read, with their entries.
      readEntries: [],
      // The containers #cut() gave the result of.
      handedOut: null,
      // The values the first, thrown away run of the step registered, with what it boxed them to.
      registered: null,
      // The same, by the value, for the walk that starts over.
      reusable: null,
    };

    try {
      return $._boxStep(value, 0, null, walk);
    } catch (error) {
      return DeepWalk.foldAfter(
        error,
        value,
        (nested, depth, results) => $._boxStep(nested, depth, results, walk),
        (nested) => $.#childrenOf(nested, walk),
        MAX_LEVELS,
      );
    }
  }

  // Returns the values _boxStep() goes into from the given value, or null for one that holds none.
  static #childrenOf(value, walk) {
    if (Array.isArray(value)) {
      return $._items(value, walk);
    }

    if ($._isPlainObject(value)) {
      return $._entries(value, walk).map(([, item]) => item);
    }

    return null;
  }

  // Gives the result of a container MAX_DEPTH levels down. The result is the same object for each
  // place the container is at, so a container found again is boxed again: each place gets its own
  // promise registrations, as each Task can be awaited only once.
  static #cut(value, results, walk) {
    if (results === null) return DeepWalk.cut(value, results);

    walk.handedOut ??= new Set();

    if (walk.handedOut.has(value)) {
      return $._boxValue(value, walk.atomKeys);
    }

    walk.handedOut.add(value);

    return DeepWalk.cut(value, results);
  }

  // Gives a plain object's entries in the walk that starts over: the ones the first run read, so
  // the walk finds the same values, even ones a getter makes anew each time it's read, and no
  // getter runs again. An object read later is read once.
  //
  // The first run reads an object once for each place it's at, and only the first read is kept.
  // So in a value deeper than MAX_DEPTH with the same plain object in two places, a getter that
  // makes a new promise or native object each time it's read leaves the second one registered and
  // unused. A lookup in the first run would avoid it, but it made boxing plain objects 12% slower,
  // and before deep values were walked such a value raised a stack overflow.
  static _entries(object, walk) {
    if (walk.entries === null) {
      walk.entries = new Map();

      for (let i = walk.readEntries.length - 2; i >= 0; i -= 2) {
        walk.entries.set(walk.readEntries[i], walk.readEntries[i + 1]);
      }
    }

    let entries = walk.entries.get(object);

    if (entries === undefined) {
      entries = Object.entries(object);
      walk.entries.set(object, entries);
    }

    return entries;
  }

  // An array's length the way map() reads it, for a Proxy whose length isn't a plain count:
  // made a whole number from 0 up, and a RangeError past what an array can hold.
  static _arrayLength(array) {
    const length = Math.trunc(Number(array.length));

    if (!(length > 0)) return 0;

    if (length > 4_294_967_295) throw new RangeError("Invalid array length");

    return length;
  }

  // Gives an array's items in the walk that starts over, read by index once, so the walk finds the
  // same values when it looks for the containers to cut and when it boxes them, even ones an index
  // getter makes anew each time it's read.
  static _items(array, walk) {
    walk.items ??= new Map();

    let items = walk.items.get(array);

    if (items === undefined) {
      items = [];
      const length = $._arrayLength(array);

      for (let i = 0; i < length; ++i) {
        items.push(array[i]);
      }

      walk.items.set(array, items);
    }

    return items;
  }

  static _isPlainObject(value) {
    if (value === null || typeof value !== "object") {
      return false;
    }

    const proto = Object.getPrototypeOf(value);

    return proto === Object.prototype || proto === null;
  }

  // Registers a promise or a native object with the given function. The first run of the step over
  // a deep value is thrown away, and the walk that starts over takes what that run registered,
  // instead of registering the same value again. Each place a value is at still gets its own entry.
  static _registerOnce(value, register, results, walk) {
    if (walk === null) {
      return register(value);
    }

    if (results === null) {
      const boxed = register(value);
      (walk.registered ??= []).push(value, boxed);

      return boxed;
    }

    // Each value's queue is built last first, so pop() takes them in order: shift() moves the rest
    // of a long queue each time.
    if (walk.reusable === null && walk.registered !== null) {
      walk.reusable = new Map();

      for (let i = walk.registered.length - 2; i >= 0; i -= 2) {
        const registeredValue = walk.registered[i];

        if (!walk.reusable.has(registeredValue)) {
          walk.reusable.set(registeredValue, []);
        }

        walk.reusable.get(registeredValue).push(walk.registered[i + 1]);
      }
    }

    const reusable = walk.reusable?.get(value);

    return reusable !== undefined && reusable.length > 0
      ? reusable.pop()
      : register(value);
  }
}

const $ = JsInterop;

const {box, boxActionParam} = JsInterop;
export {box, boxActionParam};
