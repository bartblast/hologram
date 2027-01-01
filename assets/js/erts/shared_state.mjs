/* eslint-disable hologram/no-term-field-access -- the entries, not terms */

"use strict";

import ApplicationEnv from "./application_env.mjs";
import Deserializer from "../deserializer.mjs";
import ERTS from "../erts.mjs";
import HologramRuntimeError from "../errors/runtime_error.mjs";
import MemoryStorage from "../memory_storage.mjs";
import OsEnv from "./os_env.mjs";
import Serializer from "../serializer.mjs";
import Threads from "./threads.mjs";
import Type from "../type.mjs";

// Returns the app and the key of an appEnv entry.
const appEnvKeyParts = (key) =>
  Type.tupleToArray(Deserializer.deserialize(key));

const newStamps = () => ({
  appEnv: new Map(),
  env: new Map(),
  persistentTerm: new Map(),
  workingDirectory: new Map(),
});

// Returns the key that MemoryStorage has the persistent term of a persistentTerm entry under.
const persistentTermId = (key) =>
  Type.encodeHashedKey(Deserializer.deserialize(key));

// Serializes a term for the other threads. Raises when it can't be read back either, since each thread
// would then keep its old value, and a new worker couldn't start.
const serializeForThreads = (term) => {
  const serialized = Serializer.serialize(term, "client");
  Deserializer.deserialize(serialized);

  return serialized;
};

// The stores whose changes the threads share, by the kind of their entries. An entry has the key and the
// value as something a port can copy, and read() and write() convert them. A value of null stands for no
// value. The key's id is the same for equal keys of a thread, but not across threads.
const STORES = {
  // The key is the serialized tuple {app, key}.
  appEnv: {
    id: (key) => Type.encodeMapKey(Deserializer.deserialize(key)),

    read: (key) => {
      const value = ApplicationEnv.get(...appEnvKeyParts(key), null);

      return value === null ? null : Serializer.serialize(value, "client");
    },

    write: (key, value) => {
      const [app, name] = appEnvKeyParts(key);

      if (value === null) {
        ApplicationEnv.deleteLocal(app, name);
      } else {
        ApplicationEnv.putLocal(app, name, Deserializer.deserialize(value));
      }
    },
  },

  env: {
    id: (key) => key,

    read: (key) => OsEnv.get(key) ?? null,

    write: (key, value) => {
      if (value === null) {
        OsEnv.deleteLocal(key);
      } else {
        OsEnv.putLocal(key, value);
      }
    },
  },

  // The key is the serialized key of the persistent term.
  persistentTerm: {
    id: persistentTermId,

    read: (key) => {
      const entry = MemoryStorage.get(persistentTermId(key));

      return entry === null
        ? null
        : Serializer.serialize(Type.tupleGet(entry, 1), "client");
    },

    write: (key, value) => {
      const id = persistentTermId(key);

      if (value === null) {
        MemoryStorage.deleteLocal(id);
      } else {
        MemoryStorage.putLocal(
          id,
          Type.tuple([
            Deserializer.deserialize(key),
            Deserializer.deserialize(value),
          ]),
        );
      }
    },
  },

  // There is only one, so the key is always null. It's never deleted.
  workingDirectory: {
    id: (key) => key,

    read: () => ERTS.workingDirectory,

    write: (_key, value) => {
      ERTS.workingDirectory = value;
    },
  },
};

// The state that the page and its web workers share: the OS environment, the application environment, the
// persistent terms, the working directory and the names in the atom table. Each thread has a full copy, so
// that reads are plain and at once, and tells the others of its changes in entries (see Threads). The
// entries of the kinds here have these fields:
//
// - env, appEnv, persistentTerm, workingDirectory: key, value and clock. When two threads change a key at
//   the same time, the change with the higher stamp wins in every thread. The stamp is the clock, and then
//   the slot of the thread that made the change. The stamp of a deleted key stays, or an older change that
//   arrives later would bring the key back.
// - atoms: names, the new names in the atom table of the thread.
// - rules: frame, a sync_rules frame that the page has applied (see SyncStream). Only the page makes these,
//   and WorkerRuntime applies them, as only an app with a data model has them.
//
// The atoms are collected and sent together: before anything else leaves the thread, so that the receiver
// has the atoms of a message by the time it gets it, and else once the running code is done. The atoms
// of a script aren't sent, since every thread loads the script itself, nor are the ones that came from
// another thread, unless defining the script or reading them raises (see Type.ignoringNewAtoms()).
export default class SharedState {
  // The names of the atoms that a new worker has to be told of. Only the page starts workers, so only it
  // collects them.
  static #atoms = new Set();

  // The names of the new atoms that aren't sent yet.
  static #pendingAtoms = [];

  // The sync_rules frames that the page has applied, oldest first. A new worker applies them all, since the
  // last one doesn't have everything that the ones before it added (see Model.replaceRules).
  static #rules = [];

  // The last change of each key that was ever changed, by the kind and then by the key's id, each as
  // {key, clock, slot}.
  static #stamps = newStamps();

  // Applies an entry of one of the kinds above but rules, which another thread made.
  static applyEntry(entry) {
    if (entry.kind === "atoms") {
      $.#addAtoms(entry.names);
    } else {
      $.#applyChange(entry.kind, {...entry, slot: entry.origin});
    }
  }

  // Starts to share this thread's changes. A worker does it once it has its ports.
  static install() {
    // Serializes every change before it shares the first, since a value that can't be serialized raises.
    ApplicationEnv.changeHook = (changes) =>
      changes
        .map(([app, key, value]) => [
          serializeForThreads(Type.tuple([app, key])),
          value === null ? null : serializeForThreads(value),
        ])
        .forEach(([key, value]) => $.#share("appEnv", key, value));

    // The storage has each term as a {key, value} tuple.
    MemoryStorage.changeHook = (id, entry) => {
      const [term] = Type.tupleToArray(entry ?? MemoryStorage.get(id));
      const key = serializeForThreads(term);

      const value =
        entry === null ? null : serializeForThreads(Type.tupleGet(entry, 1));

      // The other threads would have the term under another key.
      if (persistentTermId(key) !== id) {
        throw new HologramRuntimeError(
          "cannot share persistent term: its key changes when it's sent to another thread",
        );
      }

      $.#share("persistentTerm", key, value);
    };

    ERTS.workingDirectoryChangeHook = (path) =>
      $.#share("workingDirectory", null, path);

    OsEnv.changeHook = (name, value) => $.#share("env", name, value);
    Threads.beforePost = $.#postAtoms;
    Type.newAtomHook = $.#collectAtom;
  }

  // Stops sharing and forgets everything but the copies themselves.
  //
  // Made public to make tests easier
  static reset() {
    ApplicationEnv.changeHook = null;
    ERTS.workingDirectoryChangeHook = null;
    MemoryStorage.changeHook = null;
    OsEnv.changeHook = null;
    Threads.beforePost = null;
    Type.newAtomHook = null;

    $.#atoms = new Set();
    $.#pendingAtoms = [];
    $.#rules = [];
    $.#stamps = newStamps();
  }

  // Takes over what snapshot() gave in the page, in a worker that has just started. The rules are left to
  // WorkerRuntime, like in applyEntry().
  static restore({atoms, changes}) {
    $.#addAtoms(atoms);

    changes.forEach(([kind, change]) => $.#applyChange(kind, change));
  }

  // Tells the workers of a sync_rules frame that the page has just applied.
  static shareRules(frame) {
    $.#rules.push(frame);
    Threads.postEntry({kind: "rules", frame: frame});
  }

  // What a new worker has to know of the state. Has everything up to the entries that a
  // Threads.snapshot() taken in the same task counts. Atoms that aren't sent yet are here too, and the
  // worker gets them again.
  static snapshot() {
    const changes = Object.entries($.#stamps).flatMap(([kind, stamps]) =>
      Array.from(stamps.values(), (stamp) => [
        kind,
        {...stamp, value: STORES[kind].read(stamp.key)},
      ]),
    );

    return {atoms: [...$.#atoms], changes: changes, rules: [...$.#rules]};
  }

  static #addAtoms(names) {
    Type.ignoringNewAtoms(() => Type.registerAtoms(names));

    if (Threads.ownSlot === 0) {
      names.forEach((name) => $.#atoms.add(name));
    }
  }

  static #applyChange(kind, {key, value, clock, slot}) {
    Type.ignoringNewAtoms(() => {
      const store = STORES[kind];
      const id = store.id(key);
      const last = $.#stamps[kind].get(id);

      const isOlder =
        last !== undefined &&
        (clock < last.clock || (clock === last.clock && slot < last.slot));

      if (!isOlder) {
        store.write(key, value);
        $.#stamps[kind].set(id, {key: key, clock: clock, slot: slot});
      }
    });
  }

  static #collectAtom(name) {
    if (Threads.ownSlot === 0) {
      $.#atoms.add(name);
    }

    if ($.#pendingAtoms.push(name) === 1) {
      queueMicrotask($.#postAtoms);
    }
  }

  static #postAtoms() {
    if ($.#pendingAtoms.length > 0) {
      const names = $.#pendingAtoms;
      $.#pendingAtoms = [];

      Threads.postEntry({kind: "atoms", names: names});
    }
  }

  // Stamps and sends a change that this thread is about to make to its own copy. The stamp is above every
  // one this thread knows of, so the change always goes through here.
  static #share(kind, key, value) {
    const clock = Threads.tick();
    Threads.postEntry({kind: kind, key: key, value: value, clock: clock});

    $.#stamps[kind].set(STORES[kind].id(key), {
      key: key,
      clock: clock,
      slot: Threads.ownSlot,
    });
  }
}

const $ = SharedState;
