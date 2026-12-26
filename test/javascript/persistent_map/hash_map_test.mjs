"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import FlatMap from "../../../assets/js/persistent_map/flat_map.mjs";
import HashMap, {
  CollisionNode,
  Leaf,
  TrieNode,
} from "../../../assets/js/persistent_map/hash_map.mjs";
import KeyOrder from "../../../assets/js/persistent_map/key_order.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const atom = Type.atom;
const float = Type.float;
const integer = Type.integer;
const list = Type.list;
const tuple = Type.tuple;

function fromIntegers(count) {
  let map = HashMap.EMPTY;

  for (let i = 0; i < count; ++i) {
    map = HashMap.put(map, integer(i), integer(i * 10));
  }

  return map;
}

// Puts each key, as its own value, under its forced hash.
function fromHashes(keysAndHashes) {
  let map = HashMap.EMPTY;

  for (const [key, hash] of keysAndHashes) {
    map = HashMap.put(map, key, key, hash);
  }

  return map;
}

function fromMixedKeys() {
  const keys = mixedKeys();
  let map = HashMap.EMPTY;

  for (let i = 0; i < keys.length; ++i) {
    map = HashMap.put(map, keys[i], integer(i));
  }

  return map;
}

// The values of all the buckets, one bucket after another.
function bucketsJoined(map) {
  const values = [];

  for (let i = 0; i < HashMap.BUCKET_COUNT; ++i) {
    values.push(...HashMap.bucketValues(map, i));
  }

  return values;
}

// The entries first() and next() step through.
function steppedEntries(map) {
  const entries = [];
  let entry = HashMap.first(map);

  while (entry !== null) {
    entries.push(entry);
    entry = HashMap.next(map, entry[0]);
  }

  return entries;
}

// Follows the hash nibbles from the root down to the first slot that isn't a
// trie node.
function slotAt(map, hash) {
  let slot = map.root;
  let shift = 0;

  while (slot instanceof TrieNode) {
    const bit = 1 << ((hash >>> shift) & 0xf);
    assert.notEqual(slot.bitmap & bit, 0);

    let index = 0;

    for (let i = 0; i < 16 && 1 << i < bit; ++i) {
      if (slot.bitmap & (1 << i)) {
        ++index;
      }
    }

    slot = slot.slots[index];
    shift += 4;
  }

  return {depth: shift / 4, slot};
}

// A few hundred keys of every key type.
function mixedKeys() {
  const keys = [];

  for (let i = 0; i < 100; ++i) {
    keys.push(integer(i));
    keys.push(float(i + 0.5));
    keys.push(atom(`atom_${i}`));
    keys.push(Type.bitstring(`text_${i}`));
  }

  for (let i = 0; i < 20; ++i) {
    keys.push(tuple([atom("ok"), integer(i)]));
    keys.push(list([integer(i), integer(i + 1)]));
    keys.push(Type.improperList([integer(i), integer(i + 1)]));
    keys.push(Type.map([[integer(i), atom("x")]]));
    keys.push(Type.pid("my_node", [0, i, 0]));
  }

  keys.push(integer(10000000000000000000000n));
  keys.push(float(-0.0));
  keys.push(float(0.0));
  keys.push(list([]));
  keys.push(tuple([]));

  return keys;
}

describe("HashMap", () => {
  describe("bucketValues()", () => {
    it("gives the values of values() when the buckets are put together", () => {
      for (const count of [0, 1, 40, 5000]) {
        const map = fromIntegers(count);

        assert.deepStrictEqual(bucketsJoined(map), HashMap.values(map));
      }
    });

    it("gives the values of values() when the buckets are put together, with collisions", () => {
      const map = fromHashes([
        [integer(1), 0xabcdef01],
        [integer(2), 0xabcdef01],
        [integer(3), 0x0bcdef01],
        [integer(4), 0x00000011],
        [integer(5), 0x00000032],
      ]);

      assert.deepStrictEqual(bucketsJoined(map), HashMap.values(map));
    });

    it("gives the values by the two low nibbles of the hash, the lowest one first", () => {
      const map = fromHashes([
        [integer(1), 0x321],
        [integer(2), 0x121],
        [integer(3), 0x131],
        [integer(4), 0xf2],
        [integer(5), 0xffffffff],
      ]);

      assert.deepStrictEqual(HashMap.bucketValues(map, 0x12), [
        integer(2),
        integer(1),
      ]);

      assert.deepStrictEqual(HashMap.bucketValues(map, 0x13), [integer(3)]);
      assert.deepStrictEqual(HashMap.bucketValues(map, 0x2f), [integer(4)]);
      assert.deepStrictEqual(HashMap.bucketValues(map, 0xff), [integer(5)]);
    });

    it("keeps a value in its bucket when a delete moves its leaf up to the root", () => {
      const map = HashMap.delete(
        fromHashes([
          [integer(1), 0x21],
          [integer(2), 0x31],
        ]),
        integer(1),
        0x21,
      );

      assert.instanceOf(map.root.slots[0], Leaf);
      assert.deepStrictEqual(HashMap.bucketValues(map, 0x12), []);
      assert.deepStrictEqual(HashMap.bucketValues(map, 0x13), [integer(2)]);
    });

    it("gives an empty array for a bucket with nothing", () => {
      const map = fromHashes([
        [integer(1), 0x21],
        [integer(2), 0x31],
        [integer(3), 0xf2],
      ]);

      // No root slot, no slot one level down, and a root leaf of another bucket
      assert.deepStrictEqual(HashMap.bucketValues(map, 0x00), []);
      assert.deepStrictEqual(HashMap.bucketValues(map, 0x14), []);
      assert.deepStrictEqual(HashMap.bucketValues(map, 0x2e), []);

      assert.deepStrictEqual(HashMap.bucketValues(HashMap.EMPTY, 0), []);
    });
  });

  describe("delete()", () => {
    it("removes each of a few hundred mixed keys one by one", () => {
      const keys = mixedKeys();
      let map = HashMap.EMPTY;

      for (let i = 0; i < keys.length; ++i) {
        map = HashMap.put(map, keys[i], integer(i));
      }

      for (let i = 0; i < keys.length; ++i) {
        map = HashMap.delete(map, keys[i]);

        assert.equal(HashMap.size(map), keys.length - i - 1);
        assert.isFalse(HashMap.has(map, keys[i]));
        assert.isUndefined(HashMap.get(map, keys[i]));

        if (i + 1 < keys.length) {
          assert.deepStrictEqual(HashMap.get(map, keys[i + 1]), integer(i + 1));

          assert.deepStrictEqual(
            HashMap.get(map, keys[keys.length - 1]),
            integer(keys.length - 1),
          );
        }
      }

      assert.strictEqual(map, HashMap.EMPTY);
    });

    it("leaves the old trie unchanged", () => {
      const oldMap = fromIntegers(100);

      const newMap = HashMap.delete(oldMap, integer(1));

      assert.equal(HashMap.size(oldMap), 100);
      assert.equal(HashMap.size(newMap), 99);
      assert.deepStrictEqual(HashMap.get(oldMap, integer(1)), integer(10));
      assert.deepStrictEqual(oldMap, fromIntegers(100));
    });

    it("returns the same map when the key is missing", () => {
      const map = fromIntegers(100);

      assert.strictEqual(HashMap.delete(map, integer(100)), map);
      assert.strictEqual(HashMap.delete(map, float(1.0)), map);
      assert.strictEqual(
        HashMap.delete(HashMap.EMPTY, integer(1)),
        HashMap.EMPTY,
      );
    });

    it("returns the same map when the key is missing but has the hash of a stored key", () => {
      const map = HashMap.put(fromIntegers(10), integer(100), integer(1), 7);

      assert.strictEqual(HashMap.delete(map, integer(101), 7), map);
    });

    it("returns the same map when the key is missing but has the hash of a collision node", () => {
      const hash = 0xabcdef01;
      let map = fromIntegers(10);
      map = HashMap.put(map, integer(100), integer(1), hash);
      map = HashMap.put(map, integer(101), integer(2), hash);

      assert.instanceOf(slotAt(map, hash).slot, CollisionNode);
      assert.strictEqual(HashMap.delete(map, integer(102), hash), map);
    });

    it("shares the slots off the key's path with the old trie", () => {
      let oldMap = HashMap.EMPTY;
      oldMap = HashMap.put(oldMap, integer(1), integer(10), 0x01);
      oldMap = HashMap.put(oldMap, integer(2), integer(20), 0x02);
      oldMap = HashMap.put(oldMap, integer(3), integer(30), 0x11);
      oldMap = HashMap.put(oldMap, integer(4), integer(40), 0x21);

      const newMap = HashMap.delete(oldMap, integer(3), 0x11);

      assert.notStrictEqual(newMap.root, oldMap.root);
      assert.strictEqual(newMap.root.slots[1], oldMap.root.slots[1]);
      assert.notStrictEqual(newMap.root.slots[0], oldMap.root.slots[0]);
      assert.strictEqual(
        newMap.root.slots[0].slots[0],
        oldMap.root.slots[0].slots[0],
      );
      assert.strictEqual(
        newMap.root.slots[0].slots[1],
        oldMap.root.slots[0].slots[2],
      );
    });

    it("gives the same trie as putting only the remaining keys", () => {
      const map = fromIntegers(200);

      for (const deleted of [[0], [5, 17, 99], [...Array(150).keys()]]) {
        let newMap = map;

        for (const i of deleted) {
          newMap = HashMap.delete(newMap, integer(i));
        }

        let expected = HashMap.EMPTY;

        for (let i = 0; i < 200; ++i) {
          if (!deleted.includes(i)) {
            expected = HashMap.put(expected, integer(i), integer(i * 10));
          }
        }

        assert.deepStrictEqual(newMap, expected);
      }
    });

    it("gives the same trie with collisions as putting only the remaining keys", () => {
      const entries = [
        [integer(1), 0xabcdef01],
        [integer(2), 0xabcdef01],
        [integer(3), 0xabcdef01],
        [integer(4), 0x0bcdef01],
        [integer(5), 0x00000001],
        [integer(6), 0x00000002],
      ];

      const build = (selected) => {
        let map = HashMap.EMPTY;

        for (const [key, hash] of selected) {
          map = HashMap.put(map, key, integer(0), hash);
        }

        return map;
      };

      const deleteAll = (map, selected) => {
        for (const [key, hash] of selected) {
          map = HashMap.delete(map, key, hash);
        }

        return map;
      };

      const map = build(entries);

      // From a 3-key collision node, leaving a 2-key one.
      const twoKeyMap = deleteAll(map, [entries[0]]);

      assert.deepStrictEqual(twoKeyMap, build(entries.slice(1)));
      assert.instanceOf(slotAt(twoKeyMap, 0xabcdef01).slot, CollisionNode);

      // From a 2-key collision node, collapsing it to a leaf.
      const leafMap = deleteAll(map, entries.slice(0, 2));
      const {depth, slot} = slotAt(leafMap, 0xabcdef01);

      assert.deepStrictEqual(leafMap, build(entries.slice(2)));
      assert.instanceOf(slot, Leaf);
      assert.equal(depth, 8);

      // Leaving one collision key next to key 6, so its leaf moves up to level 1.
      const loneMap = deleteAll(map, [
        entries[0],
        entries[1],
        entries[3],
        entries[4],
      ]);

      assert.deepStrictEqual(loneMap, build([entries[2], entries[5]]));

      assert.equal(slotAt(loneMap, 0xabcdef01).depth, 1);
    });

    it("returns EMPTY when deleting the only key", () => {
      const map = HashMap.put(HashMap.EMPTY, integer(1), integer(10));

      assert.strictEqual(HashMap.delete(map, integer(1)), HashMap.EMPTY);
    });
  });

  describe("EMPTY", () => {
    it("has no keys", () => {
      assert.equal(HashMap.size(HashMap.EMPTY), 0);
      assert.isFalse(HashMap.has(HashMap.EMPTY, integer(1)));
      assert.isUndefined(HashMap.get(HashMap.EMPTY, integer(1)));
    });
  });

  describe("entries()", () => {
    it("gives no entries for the empty trie", () => {
      assert.deepStrictEqual(HashMap.entries(HashMap.EMPTY), []);
    });

    it("gives keys whose hashes differ in the low nibble by that nibble", () => {
      const map = fromHashes([
        [integer(1), 0xf],
        [integer(2), 0x1],
        [integer(3), 0x7],
      ]);

      assert.deepStrictEqual(HashMap.keys(map), [
        integer(2),
        integer(3),
        integer(1),
      ]);
    });

    it("gives keys that share the low nibble by the next one, depth first", () => {
      const map = fromHashes([
        [integer(1), 0x02],
        [integer(2), 0x31],
        [integer(3), 0x00],
        [integer(4), 0x21],
        [integer(5), 0x01],
      ]);

      assert.deepStrictEqual(HashMap.keys(map), [
        integer(3),
        integer(5),
        integer(4),
        integer(2),
        integer(1),
      ]);
    });

    it("gives a collision node's keys in KeyOrder order at its place in the walk", () => {
      const map = fromHashes([
        [integer(1), 0x6],
        [atom("b"), 0x5],
        [integer(2), 0x5],
        [float(1.5), 0x5],
        [integer(3), 0x4],
      ]);

      assert.instanceOf(slotAt(map, 0x5).slot, CollisionNode);

      assert.deepStrictEqual(HashMap.keys(map), [
        integer(3),
        integer(2),
        float(1.5),
        atom("b"),
        integer(1),
      ]);
    });

    it("gives each key with its value", () => {
      let map = HashMap.EMPTY;
      map = HashMap.put(map, integer(1), integer(10), 0x2);
      map = HashMap.put(map, integer(2), integer(20), 0x1);

      assert.deepStrictEqual(HashMap.entries(map), [
        [integer(2), integer(20)],
        [integer(1), integer(10)],
      ]);
    });

    it("gives the same order for the same keys whatever the puts and deletes that built the trie", () => {
      const keys = mixedKeys();
      let mapA = HashMap.EMPTY;
      let mapB = HashMap.EMPTY;
      let mapC = HashMap.EMPTY;

      for (const key of keys.slice(0, 50)) {
        mapA = HashMap.put(mapA, key, key);
      }

      for (const key of keys.slice(0, 50).reverse()) {
        mapB = HashMap.put(mapB, key, key);
      }

      for (const key of keys) {
        mapC = HashMap.put(mapC, key, key);
      }

      for (const key of keys.slice(50)) {
        mapC = HashMap.delete(mapC, key);
      }

      const entries = HashMap.entries(mapA);

      assert.equal(entries.length, 50);
      assert.deepStrictEqual(HashMap.entries(mapB), entries);
      assert.deepStrictEqual(HashMap.entries(mapC), entries);
    });
  });

  describe("first()", () => {
    it("returns null for the empty trie", () => {
      assert.isNull(HashMap.first(HashMap.EMPTY));
    });

    it("gives the first of entries()", () => {
      for (const map of [
        fromIntegers(1),
        fromIntegers(5000),
        fromMixedKeys(),
      ]) {
        assert.deepStrictEqual(HashMap.first(map), HashMap.entries(map)[0]);
      }
    });

    it("gives the first key of a collision node", () => {
      const map = fromHashes([
        [integer(2), 0x5],
        [integer(1), 0x5],
        [integer(3), 0x6],
      ]);

      assert.deepStrictEqual(HashMap.first(map), [integer(1), integer(1)]);
    });
  });

  describe("get()", () => {
    it("reads the value of each of a few hundred mixed keys", () => {
      const keys = mixedKeys();
      let map = HashMap.EMPTY;

      for (let i = 0; i < keys.length; ++i) {
        map = HashMap.put(map, keys[i], integer(i));
      }

      assert.equal(HashMap.size(map), keys.length);

      for (let i = 0; i < keys.length; ++i) {
        assert.deepStrictEqual(HashMap.get(map, keys[i]), integer(i));
      }
    });

    it("finds a key equal to a stored one but built separately", () => {
      const map = HashMap.put(
        fromIntegers(50),
        tuple([atom("ok"), integer(1)]),
        integer(10),
      );

      assert.deepStrictEqual(
        HashMap.get(map, tuple([atom("ok"), integer(1)])),
        integer(10),
      );
    });

    it("reads a missing key as undefined", () => {
      const map = fromIntegers(100);

      assert.isUndefined(HashMap.get(map, integer(100)));
      assert.isUndefined(HashMap.get(map, float(1.0)));
      assert.isUndefined(HashMap.get(map, integer(-1)));
    });

    it("reads a missing key with the hash of a stored key as undefined", () => {
      const map = HashMap.put(HashMap.EMPTY, integer(1), integer(10), 7);

      assert.isUndefined(HashMap.get(map, integer(2), 7));
    });
  });

  describe("has()", () => {
    it("tells stored keys from missing ones", () => {
      const map = fromIntegers(50);

      assert.isTrue(HashMap.has(map, integer(0)));
      assert.isTrue(HashMap.has(map, integer(49)));
      assert.isFalse(HashMap.has(map, integer(50)));
      assert.isFalse(HashMap.has(map, float(0.0)));
    });
  });

  describe("keys()", () => {
    it("gives no keys for the empty trie", () => {
      assert.deepStrictEqual(HashMap.keys(HashMap.EMPTY), []);
    });

    it("gives the keys of entries(), one per key in the trie", () => {
      const map = fromMixedKeys();
      const keys = HashMap.keys(map);

      assert.equal(keys.length, HashMap.size(map));

      assert.deepStrictEqual(
        keys,
        HashMap.entries(map).map(([key]) => key),
      );
    });
  });

  describe("next()", () => {
    it("steps through entries() from first() on", () => {
      for (const count of [0, 1, 40, 5000]) {
        const map = fromIntegers(count);

        assert.deepStrictEqual(steppedEntries(map), HashMap.entries(map));
      }
    });

    it("steps through keys of every type", () => {
      const map = fromMixedKeys();

      assert.deepStrictEqual(steppedEntries(map), HashMap.entries(map));
    });

    it("returns null for the empty trie", () => {
      assert.isNull(HashMap.next(HashMap.EMPTY, integer(1)));
    });

    it("goes on from the place of a missing key", () => {
      // In iteration order
      const map = fromHashes([
        [integer(1), 0x02],
        [integer(2), 0x113],
        [integer(3), 0x313],
        [integer(4), 0x53],
        [integer(5), 0x46],
      ]);

      const missing = integer(9);

      const cases = [
        // Before the first key
        [0x00, 1],
        // Between two root slots
        [0x04, 5],
        // After the last key
        [0x0f, null],
        // In the slot of a lone leaf, before and after it
        [0x36, 5],
        [0x56, null],
        [0xf2, 2],
        // Before, inside and after a node two levels down
        [0x03, 2],
        [0x013, 2],
        [0x213, 3],
        [0x413, 4],
        // Between the slots of a node one level down, and after its last one
        [0x33, 4],
        [0x63, 5],
        // Past a leaf by a nibble deeper than the leaf's level
        [0x10000002, 2],
        // The hash's top bit set
        [0x80000113, 3],
      ];

      for (const [hash, expected] of cases) {
        assert.deepStrictEqual(
          HashMap.next(map, missing, hash),
          expected === null ? null : [integer(expected), integer(expected)],
          `hash 0x${hash.toString(16)}`,
        );
      }
    });

    it("compares the hashes of a leaf and a missing key from the low nibbles up", () => {
      const map = fromHashes([[integer(1), 0x12f0]]);
      const entry = [integer(1), integer(1)];

      assert.deepStrictEqual(HashMap.next(map, integer(2), 0xf1f0), entry);
      assert.isNull(HashMap.next(map, integer(2), 0x03f0));

      // A set top bit makes a nibble higher, not negative
      assert.deepStrictEqual(
        HashMap.next(
          fromHashes([[integer(1), 0x800012f0]]),
          integer(2),
          0x700012f0,
        ),
        entry,
      );
    });

    it("goes by KeyOrder next to a leaf with the same hash", () => {
      const map = fromHashes([
        [integer(2), 0x5],
        [integer(4), 0x6],
      ]);

      assert.deepStrictEqual(HashMap.next(map, integer(1), 0x5), [
        integer(2),
        integer(2),
      ]);

      assert.deepStrictEqual(HashMap.next(map, integer(3), 0x5), [
        integer(4),
        integer(4),
      ]);
    });

    it("goes by KeyOrder in a collision node", () => {
      const map = fromHashes([
        [integer(2), 0x5],
        [integer(4), 0x5],
        [integer(6), 0x5],
        [integer(8), 0x6],
      ]);

      assert.instanceOf(slotAt(map, 0x5).slot, CollisionNode);

      // Stored keys are even, missing ones odd
      for (const [key, expected] of [
        [1, 2],
        [2, 4],
        [3, 4],
        [4, 6],
        [5, 6],
        [6, 8],
        [7, 8],
      ]) {
        assert.deepStrictEqual(HashMap.next(map, integer(key), 0x5), [
          integer(expected),
          integer(expected),
        ]);
      }
    });

    it("goes on from each key after it's deleted", () => {
      const fullMap = fromIntegers(300);
      const entries = HashMap.entries(fullMap);

      // One key at a time
      for (let i = 0; i < entries.length; ++i) {
        const key = entries[i][0];

        assert.deepStrictEqual(
          HashMap.next(HashMap.delete(fullMap, key), key),
          entries[i + 1] ?? null,
        );
      }

      // All keys, in a walk that deletes as it goes
      let map = fullMap;

      for (let i = 0; i < entries.length; ++i) {
        const key = entries[i][0];
        map = HashMap.delete(map, key);

        assert.deepStrictEqual(HashMap.next(map, key), entries[i + 1] ?? null);
      }

      assert.strictEqual(map, HashMap.EMPTY);
    });

    it("goes on from each key of a collision node after it's deleted", () => {
      const hash = 0xabcdef01;

      let map = fromHashes([
        [integer(1), hash],
        [integer(2), hash],
        [integer(3), hash],
        [integer(4), 0x2],
      ]);

      for (let i = 1; i <= 3; ++i) {
        map = HashMap.delete(map, integer(i), hash);

        assert.deepStrictEqual(HashMap.next(map, integer(i), hash), [
          integer(i + 1),
          integer(i + 1),
        ]);
      }
    });
  });

  describe("put()", () => {
    it("leaves the old trie unchanged when adding a key", () => {
      const oldMap = fromIntegers(100);

      const newMap = HashMap.put(oldMap, integer(-1), integer(-10));

      assert.equal(HashMap.size(oldMap), 100);
      assert.equal(HashMap.size(newMap), 101);
      assert.isFalse(HashMap.has(oldMap, integer(-1)));
      assert.deepStrictEqual(oldMap, fromIntegers(100));
    });

    it("leaves the old trie unchanged when replacing a value", () => {
      const oldMap = fromIntegers(100);

      const newMap = HashMap.put(oldMap, integer(1), atom("new"));

      assert.deepStrictEqual(HashMap.get(oldMap, integer(1)), integer(10));
      assert.deepStrictEqual(HashMap.get(newMap, integer(1)), atom("new"));
      assert.deepStrictEqual(oldMap, fromIntegers(100));
    });

    it("keeps the size when replacing a value", () => {
      const map = HashMap.put(fromIntegers(100), integer(1), atom("new"));

      assert.equal(HashMap.size(map), 100);
    });

    it("returns the same map when putting the stored value object", () => {
      const map = fromIntegers(10);
      const value = HashMap.get(map, integer(1));

      assert.strictEqual(HashMap.put(map, integer(1), value), map);
    });

    // Equal integers are the same JS value, so the value is a tuple, which can be a separate object.
    it("returns a new map when putting an equal but separate value", () => {
      const oldMap = HashMap.put(
        fromIntegers(10),
        integer(1),
        tuple([atom("a")]),
      );
      const value = tuple([atom("a")]);

      const newMap = HashMap.put(oldMap, integer(1), value);

      assert.notStrictEqual(newMap, oldMap);
      assert.notStrictEqual(newMap.root, oldMap.root);
      assert.strictEqual(HashMap.get(newMap, integer(1)), value);
    });

    it("returns the same map when putting the stored value object in a collision node", () => {
      const hash = 0xabcdef01;
      let map = HashMap.EMPTY;

      for (let i = 1; i <= 3; ++i) {
        map = HashMap.put(map, integer(i), integer(i * 10), hash);
      }

      assert.instanceOf(slotAt(map, hash).slot, CollisionNode);

      const value = HashMap.get(map, integer(2), hash);

      assert.strictEqual(HashMap.put(map, integer(2), value, hash), map);
    });

    it("shares the slots off the key's path with the old trie", () => {
      const oldMap = HashMap.put(
        HashMap.put(HashMap.EMPTY, integer(1), integer(10), 0x01),
        integer(2),
        integer(20),
        0x02,
      );

      const newMap = HashMap.put(oldMap, integer(3), integer(30), 0x11);

      assert.notStrictEqual(newMap.root, oldMap.root);
      assert.notStrictEqual(newMap.root.slots, oldMap.root.slots);
      assert.strictEqual(newMap.root.slots[1], oldMap.root.slots[1]);
      assert.instanceOf(newMap.root.slots[0], TrieNode);
    });

    it("places keys by the low 4 bits of the hash at the root", () => {
      let map = HashMap.EMPTY;
      map = HashMap.put(map, integer(1), integer(10), 0x5);
      map = HashMap.put(map, integer(2), integer(20), 0x3);

      assert.equal(map.root.bitmap, (1 << 3) | (1 << 5));
      assert.deepStrictEqual(map.root.slots, [
        new Leaf(0x3, integer(2), integer(20)),
        new Leaf(0x5, integer(1), integer(10)),
      ]);
    });

    it("splits two leaves equal in the low nibbles only down to the level where they differ", () => {
      const hashA = 0x00000001;
      const hashB = 0x10000001;

      let map = HashMap.EMPTY;
      map = HashMap.put(map, integer(1), integer(10), hashA);
      map = HashMap.put(map, integer(2), integer(20), hashB);

      const {depth, slot} = slotAt(map, hashA);

      assert.equal(depth, 8);
      assert.instanceOf(slot, Leaf);
      assert.deepStrictEqual(slot.key, integer(1));
      assert.instanceOf(slotAt(map, hashB).slot, Leaf);

      assert.deepStrictEqual(HashMap.get(map, integer(1), hashA), integer(10));
      assert.deepStrictEqual(HashMap.get(map, integer(2), hashB), integer(20));
      assert.isUndefined(HashMap.get(map, integer(1), hashB));

      map = HashMap.put(map, integer(2), atom("new"), hashB);

      assert.equal(HashMap.size(map), 2);
      assert.deepStrictEqual(HashMap.get(map, integer(2), hashB), atom("new"));
    });

    it("stores two keys with one hash in a collision node below level 7", () => {
      const hash = 0x12345678;

      let map = HashMap.EMPTY;
      map = HashMap.put(map, integer(2), integer(20), hash);
      map = HashMap.put(map, integer(1), integer(10), hash);

      const {depth, slot} = slotAt(map, hash);

      assert.equal(depth, 8);
      assert.deepStrictEqual(
        slot,
        new CollisionNode(
          hash,
          [integer(1), integer(2)],
          [integer(10), integer(20)],
        ),
      );

      assert.equal(HashMap.size(map), 2);
      assert.deepStrictEqual(HashMap.get(map, integer(1), hash), integer(10));
      assert.deepStrictEqual(HashMap.get(map, integer(2), hash), integer(20));
      assert.isUndefined(HashMap.get(map, integer(3), hash));
    });

    it("keeps a collision node of three keys in key order and replaces values in it", () => {
      const hash = 0xffffffff;

      let map = HashMap.EMPTY;
      map = HashMap.put(map, integer(5), integer(3), hash);
      map = HashMap.put(map, atom("b"), integer(1), hash);
      map = HashMap.put(map, float(1.0), integer(2), hash);

      const collisionNode = slotAt(map, hash).slot;

      assert.instanceOf(collisionNode, CollisionNode);
      assert.deepStrictEqual(collisionNode.keys, [
        integer(5),
        float(1.0),
        atom("b"),
      ]);

      for (let i = 1; i < collisionNode.keys.length; ++i) {
        assert.equal(
          KeyOrder.compare(collisionNode.keys[i - 1], collisionNode.keys[i]),
          -1,
        );
      }

      const newMap = HashMap.put(map, float(1.0), atom("new"), hash);
      const newCollisionNode = slotAt(newMap, hash).slot;

      assert.equal(HashMap.size(newMap), 3);
      assert.strictEqual(newCollisionNode.keys, collisionNode.keys);
      assert.deepStrictEqual(
        HashMap.get(newMap, float(1.0), hash),
        atom("new"),
      );
      assert.deepStrictEqual(HashMap.get(map, float(1.0), hash), integer(2));
      assert.deepStrictEqual(HashMap.get(newMap, atom("b"), hash), integer(1));
      assert.deepStrictEqual(HashMap.get(newMap, integer(5), hash), integer(3));
    });

    it("gives the same trie for two insertion orders of the same keys", () => {
      const keys = [];

      for (let i = 0; i < 100; ++i) {
        keys.push(i % 2 === 0 ? integer(i) : atom(`key_${i}`));
      }

      const reversed = keys.slice().reverse();
      let mapA = HashMap.EMPTY;
      let mapB = HashMap.EMPTY;

      for (const key of keys) {
        mapA = HashMap.put(mapA, key, integer(1));
      }

      for (const key of reversed) {
        mapB = HashMap.put(mapB, key, integer(1));
      }

      assert.deepStrictEqual(mapA, mapB);
    });

    it("gives the same trie with collisions for two insertion orders", () => {
      const entries = [
        [integer(1), 0xabcdef01],
        [integer(2), 0xabcdef01],
        [integer(3), 0xabcdef01],
        [integer(4), 0x0bcdef01],
        [integer(5), 0x00000001],
        [integer(6), 0x00000002],
      ];

      let mapA = HashMap.EMPTY;
      let mapB = HashMap.EMPTY;

      for (const [key, hash] of entries) {
        mapA = HashMap.put(mapA, key, integer(0), hash);
      }

      for (const [key, hash] of entries.slice().reverse()) {
        mapB = HashMap.put(mapB, key, integer(0), hash);
      }

      assert.equal(HashMap.size(mapA), 6);
      assert.deepStrictEqual(mapA, mapB);
    });
  });

  describe("fromEntries()", () => {
    it("gives the same trie as successive puts", () => {
      const keys = [];
      const values = [];

      for (let i = 0; i < 32; ++i) {
        keys.push(integer(i));
        values.push(integer(i * 10));
      }

      const map = HashMap.fromEntries(keys, values);

      assert.equal(HashMap.size(map), 32);
      assert.deepStrictEqual(map, fromIntegers(32));
    });
  });

  describe("toFlatMap()", () => {
    it("gives the same flat map as putting the keys into a flat map", () => {
      const keys = [
        integer(3),
        float(1.5),
        atom("b"),
        atom("a"),
        Type.bitstring("text"),
        tuple([atom("ok"), integer(1)]),
        list([integer(1), integer(2)]),
        Type.improperList([integer(1), integer(2)]),
        Type.map([[integer(1), atom("x")]]),
        Type.pid("my_node", [0, 1, 0]),
        float(-0.0),
        float(0.0),
        list([]),
        tuple([]),
      ];

      for (let i = 0; i < 18; ++i) {
        keys.push(integer(100 + i));
      }

      let hashMap = HashMap.EMPTY;
      let flatMap = FlatMap.EMPTY;

      for (let i = 0; i < keys.length; ++i) {
        hashMap = HashMap.put(hashMap, keys[i], integer(i));
        flatMap = FlatMap.put(flatMap, keys[i], integer(i));
      }

      assert.equal(HashMap.size(hashMap), 32);
      assert.deepStrictEqual(HashMap.toFlatMap(hashMap), flatMap);
    });

    it("takes the keys out of collision nodes", () => {
      let hashMap = HashMap.EMPTY;
      let flatMap = FlatMap.EMPTY;

      for (let i = 0; i < 6; ++i) {
        // Pairs of keys share a hash.
        const hash = (i >> 1) * 0x11111111;

        hashMap = HashMap.put(hashMap, integer(i), integer(i * 10), hash);
        flatMap = FlatMap.put(flatMap, integer(i), integer(i * 10));
      }

      assert.instanceOf(slotAt(hashMap, 0x11111111).slot, CollisionNode);
      assert.deepStrictEqual(HashMap.toFlatMap(hashMap), flatMap);
    });

    it("gives an empty flat map for an empty trie", () => {
      assert.deepStrictEqual(HashMap.toFlatMap(HashMap.EMPTY), FlatMap.EMPTY);
    });
  });

  describe("values()", () => {
    it("gives no values for the empty trie", () => {
      assert.deepStrictEqual(HashMap.values(HashMap.EMPTY), []);
    });

    it("gives the values of entries(), one per key in the trie", () => {
      const map = fromMixedKeys();
      const values = HashMap.values(map);

      assert.equal(values.length, HashMap.size(map));

      assert.deepStrictEqual(
        values,
        HashMap.entries(map).map(([_key, value]) => value),
      );
    });
  });

  describe("visitNodes()", () => {
    const visited = (map, isEntered = () => true) => {
      const nodes = [];
      const leaves = [];

      HashMap.visitNodes(
        map,
        (node, slotCount) => {
          nodes.push([node, slotCount]);
          return isEntered(node);
        },
        (leaf, key, value) => leaves.push([leaf, key, value]),
      );

      return {nodes, leaves};
    };

    it("gives only the root for the empty trie", () => {
      const {nodes, leaves} = visited(HashMap.EMPTY);

      assert.deepStrictEqual(nodes, [[HashMap.EMPTY.root, 0]]);
      assert.deepStrictEqual(leaves, []);
    });

    it("gives each node with its slot count, and each leaf", () => {
      const map = fromHashes([
        [integer(1), 0x21],
        [integer(2), 0x31],
        [integer(3), 0x2],
      ]);

      const root = map.root;
      const [child, leaf3] = root.slots;
      const [leaf1, leaf2] = child.slots;

      const {nodes, leaves} = visited(map);

      assert.equal(nodes.length, 2);
      assert.strictEqual(nodes[0][0], root);
      assert.equal(nodes[0][1], 2);
      assert.strictEqual(nodes[1][0], child);
      assert.equal(nodes[1][1], 2);

      assert.equal(leaves.length, 3);
      assert.strictEqual(leaves[0][0], leaf1);
      assert.strictEqual(leaves[1][0], leaf2);
      assert.strictEqual(leaves[2][0], leaf3);

      assert.deepStrictEqual(
        leaves.map(([_leaf, key, value]) => [key, value]),
        HashMap.entries(map),
      );
    });

    it("gives the keys of a collision node with the node as their leaf", () => {
      const map = fromHashes([
        [integer(1), 0x5],
        [integer(2), 0x5],
        [integer(3), 0x5],
      ]);

      const {slot: collisionNode} = slotAt(map, 0x5);
      const {nodes, leaves} = visited(map);

      assert.instanceOf(collisionNode, CollisionNode);

      // The root, 7 more trie nodes and the collision node
      assert.equal(nodes.length, 9);
      assert.strictEqual(nodes[8][0], collisionNode);
      assert.equal(nodes[8][1], 3);

      assert.equal(leaves.length, 3);

      for (const [leaf] of leaves) {
        assert.strictEqual(leaf, collisionNode);
      }

      assert.deepStrictEqual(
        leaves.map(([_leaf, key, value]) => [key, value]),
        HashMap.entries(map),
      );
    });

    it("skips what is below a trie node when visitNode returns false", () => {
      const map = fromHashes([
        [integer(1), 0x21],
        [integer(2), 0x31],
        [integer(3), 0x2],
      ]);

      const {nodes, leaves} = visited(map, (node) => node === map.root);

      assert.equal(nodes.length, 2);
      assert.deepStrictEqual(
        leaves.map(([_leaf, key]) => key),
        [integer(3)],
      );
    });

    it("skips the keys of a collision node when visitNode returns false", () => {
      const map = fromHashes([
        [integer(1), 0x5],
        [integer(2), 0x5],
      ]);

      const {nodes, leaves} = visited(
        map,
        (node) => !(node instanceof CollisionNode),
      );

      assert.equal(nodes.length, 9);
      assert.deepStrictEqual(leaves, []);
    });

    it("skips nothing when visitNode returns undefined", () => {
      const map = fromHashes([
        [integer(1), 0x5],
        [integer(2), 0x5],
        [integer(3), 0x2],
      ]);

      const {nodes, leaves} = visited(map, () => undefined);

      assert.equal(nodes.length, 9);
      assert.equal(leaves.length, 3);
    });
  });
});
