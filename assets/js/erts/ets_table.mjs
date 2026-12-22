"use strict";

import HashMap from "../persistent_map/hash_map.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// One ETS table: its settings, the objects (tuples) stored in it and its fixations. It doesn't know
// which process is running and doesn't check access rights, and its callers check that an object has
// at least keypos elements.
//
// Fields:
// - type: "set", "ordered_set", "bag" or "duplicate_bag".
// - keypos: the 1-based position of the key in an object, a JS number.
// - protection: "public", "protected" or "private".
// - name: the name atom given to :ets.new/2. Only a named table can be found by it.
// - reference: the table's own reference, which a named table has too.
// - isNamed: whether the table is a named one.
// - owner: the PID term of the process that owns it.
// - heir: null, or {pid, data}, where data is null when the heir gets no message.
// - isCompressed, hasReadConcurrency, writeConcurrency, hasDecentralizedCounters: the settings that
//   tune the BEAM's speed and memory use, as the BEAM would report them. They change nothing here.
//   writeConcurrency is false, true, "auto" or a number of locks, and the others are booleans.
// - objects: for every type but ordered_set, a HashMap that tells keys apart by =:=. It maps a key
//   to its object in a set, and to a JS array of its objects, oldest first, in a bag or a duplicate
//   bag. Null in an ordered_set.
// - chunks: for an ordered_set, the objects sorted by key, where keys that are == are the same key,
//   cut into arrays of 1 to MAX_CHUNK_SIZE objects. An insert into one long array would move half of
//   it on average, which is too slow for large tables. Null in the other types.
// - fixations: how many times each process has fixed the table, by the process's own PID object. Only
//   the processes that have it fixed are there.
// - deletedKeys: for every type but ordered_set, a HashMap with the keys deleted while the table is
//   fixed, so that a walk can go on from them. A key that comes back can stay there. Null while the
//   table isn't fixed, and always in an ordered_set, where a walk goes on from any key.
export default class EtsTable {
  // Made public to make tests easier
  static MAX_CHUNK_SIZE = 512;

  constructor({
    hasDecentralizedCounters,
    hasReadConcurrency,
    heir,
    isCompressed,
    isNamed,
    keypos,
    name,
    owner,
    protection,
    reference,
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    type,
    writeConcurrency,
  }) {
    this.type = type;
    this.keypos = keypos;
    this.protection = protection;
    this.name = name;
    this.reference = reference;
    this.isNamed = isNamed;
    this.owner = owner;
    this.heir = heir;
    this.isCompressed = isCompressed;
    this.hasReadConcurrency = hasReadConcurrency;
    this.writeConcurrency = writeConcurrency;
    this.hasDecentralizedCounters = hasDecentralizedCounters;

    const isOrdered = type === "ordered_set";
    this.objects = isOrdered ? null : HashMap.EMPTY;
    this.chunks = isOrdered ? [] : null;

    this.fixations = new Map();
    this.deletedKeys = null;
  }

  // The term :ets.new/2 returns for the table: a named table's name and the reference otherwise.
  get id() {
    return this.isNamed ? this.name : this.reference;
  }

  // Deletes all objects with the given key.
  delete(key) {
    if (this.type === "ordered_set") {
      this.#deleteOrdered(key);
    } else {
      this.#deleteHashed(key);
    }
  }

  // Deletes all objects that are =:= to the given one, which a duplicate_bag can have many of. In an
  // ordered_set an object whose key is only == to the given one's stays.
  deleteObject(object) {
    const key = this.keyOf(object);
    const stored = this.lookup(key);

    const left = stored.filter(
      (other) => !Interpreter.isStrictlyEqual(other, object),
    );

    if (left.length === stored.length) {
      return;
    }

    if (left.length === 0) {
      this.delete(key);
    } else {
      // Only the bags can have other objects with the key.
      this.objects = HashMap.put(this.objects, key, left);
    }
  }

  // Returns {key, objects} for the first key, where objects is a new JS array of the objects with the
  // key, as lookup gives, or null for an empty table. An ordered_set walks its keys in the term order
  // and the other types in the HashMap's iteration order.
  first() {
    return this.type === "ordered_set"
      ? this.#orderedStep(this.chunks[0]?.[0])
      : this.#hashStep(HashMap.first(this.objects));
  }

  // Adds a fixation of the process with the given PID, which must be its own PID object.
  fix(pid) {
    this.fixations.set(pid, (this.fixations.get(pid) ?? 0) + 1);

    if (this.type !== "ordered_set") {
      this.deletedKeys ??= HashMap.EMPTY;
    }
  }

  // Returns whether the table has an object with the given key.
  has(key) {
    return this.type === "ordered_set"
      ? this.#findOrdered(key).isFound
      : HashMap.has(this.objects, key);
  }

  // Returns whether a walk can go on from the given key. As on the BEAM, an ordered_set takes any key
  // but the atom that ends a walk, and the other types take only the keys they have and, while the
  // table is fixed, the ones deleted since.
  hasPlace(key) {
    return this.type === "ordered_set"
      ? !Interpreter.isStrictlyEqual(key, Type.atom("$end_of_table"))
      : this.has(key) ||
          (this.deletedKeys !== null && HashMap.has(this.deletedKeys, key));
  }

  insert(object) {
    switch (this.type) {
      case "set":
        this.objects = HashMap.put(this.objects, this.keyOf(object), object);
        break;

      case "ordered_set":
        this.#insertOrdered(object);
        break;

      default:
        this.#insertIntoBag(object);
    }
  }

  // Returns whether the term is a tuple with an element at keypos. A keypos below 1, which a very high
  // one is cut to, is in no tuple. On the BEAM a keypos of 0 crashes the VM when an object is inserted,
  // so there's nothing to match.
  isStorable(term) {
    return (
      Type.isTuple(term) &&
      this.keypos >= 1 &&
      Type.tupleSize(term) >= this.keypos
    );
  }

  keyOf(object) {
    return Type.tupleGet(object, this.keypos - 1);
  }

  // Works as first, but for the last key. As on the BEAM, only an ordered_set has a last key, and the
  // other types give the first one.
  last() {
    return this.type === "ordered_set"
      ? this.#orderedStep(this.chunks.at(-1)?.at(-1))
      : this.first();
  }

  // Returns a new JS array of the objects with the given key.
  lookup(key) {
    if (this.type === "ordered_set") {
      const {chunkIndex, index, isFound} = this.#findOrdered(key);

      return isFound ? [this.chunks[chunkIndex][index]] : [];
    }

    const entry = HashMap.get(this.objects, key);

    if (entry === undefined) {
      return [];
    }

    return this.#entryObjects(entry);
  }

  // Works as first, but for the first key after the given one, which doesn't have to be in the table.
  next(key) {
    if (this.type !== "ordered_set") {
      return this.#hashStep(HashMap.next(this.objects, key));
    }

    const {chunkIndex, index, isFound} = this.#findOrdered(key);
    const nextIndex = isFound ? index + 1 : index;

    return this.#orderedStep(
      this.chunks[chunkIndex]?.[nextIndex] ?? this.chunks[chunkIndex + 1]?.[0],
    );
  }

  // Works as next, but for the last key before the given one. As on the BEAM, only an ordered_set
  // can be walked backwards, and the other types give the next key.
  prev(key) {
    if (this.type !== "ordered_set") {
      return this.next(key);
    }

    const {chunkIndex, index} = this.#findOrdered(key);

    return this.#orderedStep(
      this.chunks[chunkIndex]?.[index - 1] ??
        this.chunks[chunkIndex - 1]?.at(-1),
    );
  }

  // Drops all fixations of the process with the given PID.
  releaseFixations(pid) {
    this.fixations.delete(pid);

    if (this.fixations.size === 0) {
      this.deletedKeys = null;
    }
  }

  // Returns a new JS array of the objects in the slot with the given index, which must be from 0 to
  // slotCount() - 1. The slots of an ordered_set have one object each, in key order. In the other
  // types a key's hash alone gives its slot, so an object stays in its slot when others come or go.
  slot(index) {
    if (this.type !== "ordered_set") {
      return HashMap.bucketValues(this.objects, index).flatMap((entry) =>
        this.#entryObjects(entry),
      );
    }

    let chunkIndex = 0;

    while (index >= this.chunks[chunkIndex].length) {
      index -= this.chunks[chunkIndex].length;
      ++chunkIndex;
    }

    return [this.chunks[chunkIndex][index]];
  }

  // As on the BEAM, an ordered_set has a slot for each object, and the other types start with 256. The
  // BEAM adds slots to them as they grow, here the number stays.
  slotCount() {
    return this.type === "ordered_set"
      ? this.chunks.reduce((count, chunk) => count + chunk.length, 0)
      : HashMap.BUCKET_COUNT;
  }

  // Drops one fixation of the process with the given PID, if it has any.
  unfix(pid) {
    const count = this.fixations.get(pid) ?? 0;

    if (count > 1) {
      this.fixations.set(pid, count - 1);
    } else {
      this.releaseFixations(pid);
    }
  }

  #deleteHashed(key) {
    const objects = HashMap.delete(this.objects, key);

    // The same map comes back when the key isn't there.
    if (this.deletedKeys !== null && objects !== this.objects) {
      this.deletedKeys = HashMap.put(this.deletedKeys, key, true);
    }

    this.objects = objects;
  }

  #deleteOrdered(key) {
    const {chunkIndex, index, isFound} = this.#findOrdered(key);

    if (!isFound) {
      return;
    }

    const chunk = this.chunks[chunkIndex];

    if (chunk.length === 1) {
      this.chunks.splice(chunkIndex, 1);
    } else {
      chunk.splice(index, 1);
    }
  }

  // Returns a new JS array of the objects in a value of the HashMap.
  #entryObjects(entry) {
    // The table keeps pushing to a bag's array, so the caller gets a copy.
    return this.type === "set" ? [entry] : entry.slice();
  }

  // Returns where the object with the given key is, or where it would go. A key above all the stored
  // ones goes at the end of the last chunk. In an empty table there's no chunk at chunkIndex 0.
  #findOrdered(key) {
    const chunkIndex = Math.min(
      this.#lowerBound(this.chunks, key, (chunk) => chunk[chunk.length - 1]),
      Math.max(this.chunks.length - 1, 0),
    );

    const chunk = this.chunks[chunkIndex] ?? [];
    const index = this.#lowerBound(chunk, key, (object) => object);

    const isFound =
      index < chunk.length &&
      Interpreter.compareTerms(this.keyOf(chunk[index]), key) === 0;

    return {chunkIndex, index, isFound};
  }

  // Takes a [key, value] pair of the HashMap, or null.
  #hashStep(pair) {
    return pair && {key: pair[0], objects: this.#entryObjects(pair[1])};
  }

  #insertIntoBag(object) {
    const key = this.keyOf(object);
    const stored = HashMap.get(this.objects, key);

    if (stored === undefined) {
      this.objects = HashMap.put(this.objects, key, [object]);
      return;
    }

    // A bag holds an object once, and a repeated one keeps its old place.
    if (
      this.type === "bag" &&
      stored.some((other) => Interpreter.isStrictlyEqual(other, object))
    ) {
      return;
    }

    stored.push(object);
  }

  #insertOrdered(object) {
    const {chunkIndex, index, isFound} = this.#findOrdered(this.keyOf(object));

    if (this.chunks.length === 0) {
      this.chunks.push([object]);
      return;
    }

    const chunk = this.chunks[chunkIndex];
    chunk.splice(index, isFound ? 1 : 0, object);

    if (chunk.length > $.MAX_CHUNK_SIZE) {
      const upperHalf = chunk.splice(chunk.length >>> 1);
      this.chunks.splice(chunkIndex + 1, 0, upperHalf);
    }
  }

  // Returns the index of the first item whose object has a key that isn't below the given one, or
  // the number of items when there is none. The items must be sorted by the keys of their objects.
  #lowerBound(items, key, objectOf) {
    let low = 0;
    let high = items.length;

    while (low < high) {
      const middle = (low + high) >>> 1;
      const middleKey = this.keyOf(objectOf(items[middle]));

      if (Interpreter.compareTerms(middleKey, key) < 0) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }

    return low;
  }

  // Takes an object of an ordered_set, or undefined.
  #orderedStep(object) {
    return object ? {key: this.keyOf(object), objects: [object]} : null;
  }
}

const $ = EtsTable;
