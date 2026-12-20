"use strict";

import Type from "../type.mjs";

// The dictionary of the current process, the one :erlang.put/2 and :erlang.get/1 work on.
//
// Each process has its own dictionary. The functions here work on the current one, which the
// scheduler (erts/scheduler.mjs) installs with swap() when it switches a process in and out.
// Outside the scheduler loop it is the root process's dictionary. It isn't read off the scheduler's
// current process, because only a build with pausable execution on ships the scheduler, while the
// dictionary works in every build.
//
// A dictionary is a map term, since map keys compare exactly, the way dictionary keys do on the
// BEAM, or null when it's empty. Null lets this module load before Type does (see ERTS.INIT_PID).
// A dictionary whose last key was deleted may also be an empty map term.

// A module-level let rather than a static private field, which esbuild's target turns into WeakMap
// lookups.
let current = null;

export default class ProcessDictionary {
  static clear() {
    current = null;
  }

  // Removes the key and returns the value it had, or undefined when the key is missing.
  static delete(key) {
    const value = $.get(key);

    if (value !== undefined) {
      current = Type.mapDelete(current, key);
    }

    return value;
  }

  // Returns new [key, value] pairs in the map's iteration order.
  static entries() {
    return current === null ? [] : Type.mapEntries(current);
  }

  // Returns the value under the key, or undefined when the key is missing.
  static get(key) {
    return current === null ? undefined : Type.mapGet(current, key);
  }

  // Puts the value under the key and returns the value the key had, or undefined when it was
  // missing.
  static put(key, value) {
    const previousValue = $.get(key);
    current = Type.mapPut(current ?? Type.map(), key, value);

    return previousValue;
  }

  // Installs the given dictionary as the current one and returns the previous one.
  static swap(dictionary) {
    const previousDictionary = current;
    current = dictionary;

    return previousDictionary;
  }
}

const $ = ProcessDictionary;
