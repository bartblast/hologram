"use strict";

import HashMap from "../persistent_map/hash_map.mjs";
import Interpreter from "../interpreter.mjs";
import MemorySize from "../memory_size.mjs";
import Type from "../type.mjs";

// The bytes the table itself takes for its objects, measured in desktop Chrome (see MemorySize). An
// array grows in steps, so the costs for a key with more objects and for an ordered_set are averages
// over the sizes between two steps.

// The array of a key's objects in a bag, with one object in it.
const BAG_ARRAY_COST = 28;
// What the array takes on top of that once it has more objects.
const BAG_ARRAY_GROWTH_COST = 20;
const BAG_ARRAY_NEXT_OBJECT_COST = 5;

const ORDERED_OBJECT_COST = 8;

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
// - heir: null, or {pid, data, process}, where data is null when the heir gets no message, and process is
//   the scheduler's process, which can have ended, or null in a build without the scheduler.
// - isCompressed, hasReadConcurrency, writeConcurrency, hasDecentralizedCounters: the settings that
//   tune the BEAM's speed and memory use, as the BEAM would report them. They change nothing here.
//   writeConcurrency is false, true, "auto" or a number of locks, and the others are booleans.
// - size: the number of objects in the table.
// - objects: for every type but ordered_set, a HashMap that tells keys apart by =:=. It maps a key
//   to its object in a set, and to a JS array of its objects, oldest first, in a bag or a duplicate
//   bag. Null in an ordered_set.
// - chunks: for an ordered_set, the objects sorted by key, where keys that are == are the same key,
//   cut into arrays of 1 to MAX_CHUNK_SIZE objects. An insert into one long array would move half of
//   it on average, which is too slow for large tables. Null in the other types.
// - fixations: how many times each process has fixed the table, by the process's own PID object. Only
//   the processes that have it fixed are there.
// - fixedAt: {monotonic, timestamp}, the terms of the time when the first of the current fixations was
//   made. It stays when that fixation goes and others are left. Null while the table isn't fixed.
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

    this.size = 0;

    const isOrdered = type === "ordered_set";
    this.objects = isOrdered ? null : HashMap.EMPTY;
    this.chunks = isOrdered ? [] : null;

    this.fixations = new Map();
    this.fixedAt = null;
    this.deletedKeys = null;
  }

  // The term :ets.new/2 returns for the table: a named table's name and the reference otherwise.
  get id() {
    return this.isNamed ? this.name : this.reference;
  }

  // Returns a new JS array of all objects, in the order a walk with first and next gives them.
  allObjects() {
    if (this.type === "ordered_set") {
      return this.chunks.flat();
    }

    const entries = HashMap.values(this.objects);

    return this.type === "set" ? entries : entries.flat();
  }

  // Deletes all objects with the given key.
  delete(key) {
    if (this.type === "ordered_set") {
      this.#deleteOrdered(key);
    } else {
      this.#deleteHashed(key);
    }
  }

  // Deletes all objects. The table's settings and fixations stay.
  deleteAllObjects() {
    if (this.deletedKeys !== null) {
      for (const key of HashMap.keys(this.objects)) {
        this.deletedKeys = HashMap.put(this.deletedKeys, key, true);
      }
    }

    if (this.type === "ordered_set") {
      this.chunks = [];
    } else {
      this.objects = HashMap.EMPTY;
    }

    this.size = 0;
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
      this.size -= stored.length - left.length;
    }
  }

  // Deletes the objects in the given JS array, which must be the same JS objects the table has, not
  // equal ones. A duplicate_bag can have one JS object in several places, and all of them go.
  deleteObjects(objects) {
    const keys = objects.map((object) => this.keyOf(object));

    if (this.type === "set" || this.type === "ordered_set") {
      for (const key of keys) {
        this.delete(key);
      }

      return;
    }

    // Each key's array is gone through once, so a key with many objects takes linear time.
    const deleted = new Set(objects);

    for (const key of this.#uniqueHashedKeys(keys)) {
      const stored = HashMap.get(this.objects, key);
      const left = stored.filter((object) => !deleted.has(object));

      if (left.length === 0) {
        this.#deleteHashed(key);
      } else {
        this.objects = HashMap.put(this.objects, key, left);
        this.size -= stored.length - left.length;
      }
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

  // Adds a fixation of the process with the given PID, which must be its own PID object. The time is
  // the current one, as fixedAt keeps it.
  fix(pid, time) {
    this.fixedAt ??= time;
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
        this.size = HashMap.size(this.objects);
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

  // Returns a new JS array of the objects with any of the keys in the given JS array, each object once
  // also when its key is repeated. An ordered_set gives them in key order, and the other types in the
  // order of the given keys.
  lookupAll(keys) {
    const uniqueKeys =
      this.type === "ordered_set"
        ? this.#uniqueOrderedKeys(keys)
        : this.#uniqueHashedKeys(keys);

    return uniqueKeys.flatMap((key) => this.lookup(key));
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

  // Estimates the number of bytes the table takes: its objects, what it keeps for each of them and,
  // while it's fixed, the deleted keys. It goes through all objects.
  memorySize() {
    if (this.type === "ordered_set") {
      return (
        MemorySize.estimate(this.chunks.flat()) +
        this.size * ORDERED_OBJECT_COST
      );
    }

    const deletedKeys = this.deletedKeys ?? HashMap.EMPTY;
    const terms = HashMap.keys(deletedKeys);

    let size =
      (HashMap.size(this.objects) + HashMap.size(deletedKeys)) *
      MemorySize.HASH_MAP_ENTRY_COST;

    for (const [key, entry] of HashMap.entries(this.objects)) {
      const objects = this.#entryObjects(entry);

      for (const object of objects) {
        terms.push(object);
      }

      // The HashMap keeps the first key it got, also once the object it came with is gone. Only a key
      // that isn't the object's own is added, since estimate counts a repeated large integer again.
      if (key !== this.keyOf(objects[0])) {
        terms.push(key);
      }

      if (this.type !== "set") {
        size += BAG_ARRAY_COST;

        if (objects.length > 1) {
          size +=
            BAG_ARRAY_GROWTH_COST +
            (objects.length - 1) * BAG_ARRAY_NEXT_OBJECT_COST;
        }
      }
    }

    return size + MemorySize.estimate(terms);
  }

  // Walks the objects of an ordered_set whose keys are below, last one first, with one search for the
  // start. isBelow takes a key and must hold for a run of keys at the start of the table. The table must
  // not change during the walk.
  *objectsBefore(isBelow) {
    const {chunkIndex, index} = this.#findPlace(isBelow);

    for (let i = chunkIndex; i >= 0; --i) {
      const chunk = this.chunks[i];
      const end = i === chunkIndex ? index : chunk.length;

      for (let j = end - 1; j >= 0; --j) {
        yield chunk[j];
      }
    }
  }

  // Works as objectsBefore, but for the objects from the first one whose key isn't below, in key order.
  *objectsFrom(isBelow) {
    const {chunkIndex, index} = this.#findPlace(isBelow);

    for (let i = chunkIndex; i < this.chunks.length; ++i) {
      const chunk = this.chunks[i];

      for (let j = i === chunkIndex ? index : 0; j < chunk.length; ++j) {
        yield chunk[j];
      }
    }
  }

  // Returns a new JS array of the objects of an ordered_set whose keys are in a range, in key order.
  // Both callbacks take a key. isBelow must hold for a run of keys at the start of the table, the ones
  // below the range, and isAbove for a run at its end, the ones above it. The runs can overlap, which
  // leaves nothing in the range. Only the chunks between the two ends are copied.
  objectsInRange(isBelow, isAbove) {
    const start = this.#findPlace(isBelow);
    const end = this.#findPlace((key) => !isAbove(key));

    return this.chunks
      .slice(start.chunkIndex, end.chunkIndex + 1)
      .flatMap((chunk, i) =>
        chunk.slice(
          i === 0 ? start.index : 0,
          start.chunkIndex + i === end.chunkIndex ? end.index : chunk.length,
        ),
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
      this.fixedAt = null;
      this.deletedKeys = null;
    }
  }

  // Takes a JS Map from objects in the table, the same JS objects, not equal ones, to the ones that take
  // their places. The key of the new object must be =:= to the old one's. A duplicate_bag can have one
  // JS object in several places, and it's replaced in all of them. Not for a bag, where two objects
  // could become equal.
  replaceObjects(replacements) {
    if (this.type === "duplicate_bag") {
      const keys = Array.from(replacements.keys(), (object) =>
        this.keyOf(object),
      );

      // Each key's array is gone through once, so a key with many objects takes linear time.
      for (const key of this.#uniqueHashedKeys(keys)) {
        const replaced = HashMap.get(this.objects, key).map(
          (object) => replacements.get(object) ?? object,
        );

        this.objects = HashMap.put(this.objects, key, replaced);
      }

      return;
    }

    for (const object of replacements.values()) {
      this.insert(object);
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
    return this.type === "ordered_set" ? this.size : HashMap.BUCKET_COUNT;
  }

  // Returns how evenly the objects are spread over the slots, and in keptCount the number of keys
  // deleted while the table is fixed that have no objects now. Not for an ordered_set, which has one
  // object in each slot. As on the BEAM, the averages and deviations are rounded to 32-bit floats. The
  // BEAM keeps the deleted objects of a fixed table in their slots and counts them there, here they're
  // gone at once.
  stats() {
    const slotCount = this.slotCount();

    let min = Infinity;
    let max = 0;
    let squareSum = 0;

    for (let i = 0; i < slotCount; ++i) {
      const {length} = this.slot(i);

      min = Math.min(min, length);
      max = Math.max(max, length);
      squareSum += length * length;
    }

    // Rounded only in the result, since a rounded average can make the variance of a huge table
    // negative.
    const average = this.size / slotCount;

    return {
      average: Math.fround(average),
      standardDeviation: Math.fround(
        Math.sqrt((squareSum - average * this.size) / slotCount),
      ),
      // The deviation a hash function that spreads the keys at random would give.
      expectedStandardDeviation: Math.fround(
        Math.sqrt(average * (1 - 1 / slotCount)),
      ),
      min,
      max,
      keptCount: this.#keptCount(),
      lockCount: this.#lockCount(),
    };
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
    const entry = HashMap.get(this.objects, key);

    if (entry === undefined) {
      return;
    }

    if (this.deletedKeys !== null) {
      this.deletedKeys = HashMap.put(this.deletedKeys, key, true);
    }

    this.objects = HashMap.delete(this.objects, key);
    this.size -= this.type === "set" ? 1 : entry.length;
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

    --this.size;
  }

  // Returns a new JS array of the objects in a value of the HashMap.
  #entryObjects(entry) {
    // The table keeps pushing to a bag's array, so the caller gets a copy.
    return this.type === "set" ? [entry] : entry.slice();
  }

  // Returns where the object with the given key is, or where it would go, as #findPlace gives it.
  #findOrdered(key) {
    const {chunkIndex, index} = this.#findPlace(
      (other) => Interpreter.compareTerms(other, key) < 0,
    );

    const object = this.chunks[chunkIndex]?.[index];

    const isFound =
      object !== undefined &&
      Interpreter.compareTerms(this.keyOf(object), key) === 0;

    return {chunkIndex, index, isFound};
  }

  // Returns the place of the first object of an ordered_set whose key isn't below, by the given
  // predicate on a key, which must hold for a run of keys at the start of the table. When all keys are
  // below, it's the end of the last chunk. In an empty table there's no chunk at chunkIndex 0.
  #findPlace(isBelow) {
    const chunkIndex = Math.min(
      this.#lowerBound(
        this.chunks,
        isBelow,
        (chunk) => chunk[chunk.length - 1],
      ),
      Math.max(this.chunks.length - 1, 0),
    );

    const chunk = this.chunks[chunkIndex] ?? [];
    const index = this.#lowerBound(chunk, isBelow, (object) => object);

    return {chunkIndex, index};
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
      ++this.size;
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
    ++this.size;
  }

  #insertOrdered(object) {
    const {chunkIndex, index, isFound} = this.#findOrdered(this.keyOf(object));

    if (!isFound) {
      ++this.size;
    }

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

  // Returns the number of keys deleted while the table is fixed that didn't come back.
  #keptCount() {
    return this.deletedKeys === null
      ? 0
      : HashMap.keys(this.deletedKeys).filter((key) => !this.has(key)).length;
  }

  // Returns the number of locks the BEAM would use for the table.
  #lockCount() {
    switch (this.writeConcurrency) {
      case false:
        return 1;

      case true:
      case "auto":
        return 64;

      default:
        return this.writeConcurrency;
    }
  }

  // Returns the index of the first item whose object has a key that isn't below, by the given predicate
  // on a key, or the number of items when there is none. The items must be sorted by the keys of their
  // objects.
  #lowerBound(items, isBelow, objectOf) {
    let low = 0;
    let high = items.length;

    while (low < high) {
      const middle = (low + high) >>> 1;

      if (isBelow(this.keyOf(objectOf(items[middle])))) {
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

  // Returns the given keys without the ones that are =:= to an earlier one.
  #uniqueHashedKeys(keys) {
    let seen = HashMap.EMPTY;

    return keys.filter((key) => {
      if (HashMap.has(seen, key)) {
        return false;
      }

      seen = HashMap.put(seen, key, true);

      return true;
    });
  }

  // Returns the given keys in the term order, with one of those that are == to each other.
  #uniqueOrderedKeys(keys) {
    const sorted = keys.toSorted(Interpreter.compareTerms);

    return sorted.filter(
      (key, i) => i === 0 || Interpreter.compareTerms(sorted[i - 1], key) !== 0,
    );
  }
}

const $ = EtsTable;
