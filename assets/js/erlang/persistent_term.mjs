"use strict";

import Interpreter from "../interpreter.mjs";
import MemoryStorage from "../memory_storage.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

// Each persistent term is stored as a {key, value} tuple under its encoded key, since the key can't
// be read back from the encoded one.

const Erlang_Persistent_Term = {
  // Start erase/1
  "erase/1": (key) => {
    return Type.boolean(MemoryStorage.delete(Type.encodeHashedKey(key)));
  },
  // End erase/1
  // Deps: []

  // Start get/0
  "get/0": () => {
    return Type.list(MemoryStorage.values());
  },
  // End get/0
  // Deps: []

  // Start get/1
  "get/1": (key) => {
    const entry = MemoryStorage.get(Type.encodeHashedKey(key));

    if (entry === null) {
      Interpreter.raiseBifError("badarg", "persistent_term", "get", [key]);
    }

    return Type.tupleGet(entry, 1);
  },
  // End get/1
  // Deps: []

  // Start get/2
  "get/2": (key, defaultValue) => {
    const entry = MemoryStorage.get(Type.encodeHashedKey(key));

    return entry !== null ? Type.tupleGet(entry, 1) : defaultValue;
  },
  // End get/2
  // Deps: []

  // Start info/0
  "info/0": () => {
    return Type.map([
      [Type.atom("count"), Type.integer(MemoryStorage.values().length)],
      [Type.atom("memory"), Type.integer(MemoryStorage.memorySize())],
    ]);
  },
  // End info/0
  // Deps: []

  // Start put/2
  "put/2": (key, value) => {
    MemoryStorage.put(Type.encodeHashedKey(key), Type.tuple([key, value]));

    return Type.atom("ok");
  },
  // End put/2
  // Deps: []

  // Start put_new/2
  "put_new/2": (key, value) => {
    const encodedKey = Type.encodeHashedKey(key);
    const entry = MemoryStorage.get(encodedKey);

    if (entry === null) {
      MemoryStorage.put(encodedKey, Type.tuple([key, value]));
    } else if (!Interpreter.isStrictlyEqual(Type.tupleGet(entry, 1), value)) {
      Interpreter.raiseBifError("badarg", "persistent_term", "put_new", [
        key,
        value,
      ]);
    }

    return Type.atom("ok");
  },
  // End put_new/2
  // Deps: []
};

export default Erlang_Persistent_Term;
