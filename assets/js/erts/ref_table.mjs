"use strict";

/* eslint-disable hologram/no-term-field-access -- the holders of the values, not terms */

// Can't be the first runtime module loaded: the registries, in its import cycle, use it at load time.
import Type from "../type.mjs";

// Maps refs to JS values and keeps each entry only as long as a ref term for it is in memory, like
// the BEAM frees what a magic ref points to with the last copy of the ref.
//
// Equal refs can be separate objects, for example when one is decoded from bytes. An entry stays
// while any ref object linked to it does: the one it was put under, and each one that get(), put()
// or link() was called with while the entry was there.
//
// A dropped entry goes away only after the current job ends, since the browser keeps the target of
// a WeakRef until then.
export default class RefTable {
  // Key of a ref -> WeakRef of its holder. Finds the holder for an equal ref that is another object.
  #holdersByKey;

  // Ref object -> holder, a {value} object. The only strong way to a holder, and one that doesn't
  // keep the ref, so a value that points back at its own ref is still collected.
  #holdersByRef;

  // Removes the keys of collected holders.
  #keyCleaner;

  constructor() {
    this.clear();
  }

  // The number of entries, with the ones that are collected but not cleaned up yet.
  get size() {
    return this.#holdersByKey.size;
  }

  // Everything is replaced, so a ref that is still held has no entry either.
  clear() {
    this.#holdersByKey = new Map();
    this.#holdersByRef = new WeakMap();

    this.#keyCleaner = new FinalizationRegistry((key) => {
      // By now the key can have a newer entry, put after this one was deleted or collected.
      if (this.#liveHolder(key) === null) {
        this.#holdersByKey.delete(key);
      }
    });
  }

  // The holder's value is dropped as well, so the other ref objects linked to it read null too.
  delete(ref) {
    const holder = this.#findHolder(ref);

    if (holder !== null) {
      holder.value = null;
      this.#holdersByKey.delete(Type.encodeMapKey(ref));
    }
  }

  // Returns the value put under the ref or an equal one, or null.
  get(ref) {
    const holder = this.#findHolder(ref);

    return holder === null ? null : holder.value;
  }

  // Tells whether there is an entry for the ref or an equal one. Its value can be null.
  has(ref) {
    return this.#findHolder(ref) !== null;
  }

  // Makes the entry of an equal ref, if there is one, live as long as this ref object too. Takes the
  // ref's key, so that a ref linked in several tables is encoded once.
  link(ref, key = Type.encodeMapKey(ref)) {
    const holder = this.#liveHolder(key);

    if (holder !== null) {
      this.#holdersByRef.set(ref, holder);
    }
  }

  // An entry that is already there is updated in place, so every equal ref reads the new value.
  put(ref, value) {
    const existingHolder = this.#findHolder(ref);

    if (existingHolder !== null) {
      existingHolder.value = value;
      return;
    }

    const holder = {value};
    const key = Type.encodeMapKey(ref);

    this.#holdersByRef.set(ref, holder);
    this.#holdersByKey.set(key, new WeakRef(holder));
    this.#keyCleaner.register(holder, key);
  }

  // Returns the ref's holder, or null. A holder found by key gets linked to the ref object.
  #findHolder(ref) {
    const linkedHolder = this.#holdersByRef.get(ref);

    // A null value can mean that the entry was deleted, and an equal ref can have a new one since.
    if (linkedHolder !== undefined && linkedHolder.value !== null) {
      return linkedHolder;
    }

    const holder = this.#liveHolder(Type.encodeMapKey(ref));

    if (holder !== null) {
      this.#holdersByRef.set(ref, holder);
    }

    return holder;
  }

  #liveHolder(key) {
    return this.#holdersByKey.get(key)?.deref() ?? null;
  }
}
