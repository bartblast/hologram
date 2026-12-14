"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import AtomOrder from "../../../assets/js/persistent_map/atom_order.mjs";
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
    keys.push(Type.pid("my_node", [0, i, 0], "server"));
  }

  keys.push(integer(10000000000000000000000n));
  keys.push(float(-0.0));
  keys.push(float(0.0));
  keys.push(list([]));
  keys.push(tuple([]));

  return keys;
}

describe("HashMap", () => {
  beforeEach(() => {
    AtomOrder.reset();
  });

  describe("EMPTY", () => {
    it("has no keys", () => {
      assert.equal(HashMap.size(HashMap.EMPTY), 0);
      assert.isFalse(HashMap.has(HashMap.EMPTY, integer(1)));
      assert.isUndefined(HashMap.get(HashMap.EMPTY, integer(1)));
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

    it("returns a new map when putting an equal but separate value", () => {
      const oldMap = fromIntegers(10);
      const value = integer(10);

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
});
