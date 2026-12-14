"use strict";

import {
  assert,
  contextFixture,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import AtomOrder from "../../../assets/js/persistent_map/atom_order.mjs";
import FlatMap from "../../../assets/js/persistent_map/flat_map.mjs";
import HashMap from "../../../assets/js/persistent_map/hash_map.mjs";
import PersistentMap from "../../../assets/js/persistent_map/persistent_map.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const context = contextFixture();

const atom = Type.atom;
const float = Type.float;
const integer = Type.integer;
const tuple = Type.tuple;

function fromIntegers(count) {
  let map = PersistentMap.empty();

  for (let i = 0; i < count; ++i) {
    map = PersistentMap.put(map, integer(i), integer(i * 10));
  }

  return map;
}

function assertHasIntegers(map, count) {
  assert.equal(PersistentMap.size(map), count);

  for (let i = 0; i < count; ++i) {
    assert.isTrue(PersistentMap.has(map, integer(i)));
    assert.deepStrictEqual(PersistentMap.get(map, integer(i)), integer(i * 10));
  }
}

describe("PersistentMap", () => {
  beforeEach(() => {
    AtomOrder.reset();
  });

  describe("delete()", () => {
    it("removes a key from a flat map", () => {
      const map = PersistentMap.delete(fromIntegers(5), integer(2));

      assert.instanceOf(map, FlatMap);
      assert.equal(PersistentMap.size(map), 4);
      assert.isFalse(PersistentMap.has(map, integer(2)));
      assert.deepStrictEqual(PersistentMap.get(map, integer(4)), integer(40));
    });

    it("returns the same flat map when deleting a missing key", () => {
      const map = fromIntegers(5);

      assert.strictEqual(PersistentMap.delete(map, integer(5)), map);
    });

    it("returns the same trie when deleting a missing key", () => {
      const map = fromIntegers(40);

      assert.strictEqual(PersistentMap.delete(map, integer(40)), map);
    });

    it("keeps a trie of 33 keys left a trie", () => {
      const map = PersistentMap.delete(fromIntegers(34), integer(33));

      assert.instanceOf(map, HashMap);
      assertHasIntegers(map, 33);
    });

    it("moves a trie left with 32 keys back to a flat map", () => {
      const map = PersistentMap.delete(fromIntegers(33), integer(32));

      assert.instanceOf(map, FlatMap);
      assert.deepStrictEqual(map, fromIntegers(32));
    });

    it("gives the same flat map as a fresh build when deleting a middle key", () => {
      const map = PersistentMap.delete(fromIntegers(33), integer(5));

      let expected = PersistentMap.empty();

      for (let i = 0; i < 33; ++i) {
        if (i !== 5) {
          expected = PersistentMap.put(expected, integer(i), integer(i * 10));
        }
      }

      assert.instanceOf(map, FlatMap);
      assert.deepStrictEqual(map, expected);
    });

    it("leaves the old trie unchanged when moving to a flat map", () => {
      const trie = fromIntegers(33);

      PersistentMap.delete(trie, integer(32));

      assert.instanceOf(trie, HashMap);
      assertHasIntegers(trie, 33);
    });

    it("returns the empty map when deleting the last key", () => {
      let map = fromIntegers(40);

      for (let i = 0; i < 40; ++i) {
        map = PersistentMap.delete(map, integer(i));
      }

      assert.strictEqual(map, PersistentMap.empty());
    });

    it("round-trips a delete and a put of the same key back to a trie", () => {
      const trie = fromIntegers(33);
      const flatMap = PersistentMap.delete(trie, integer(7));
      const map = PersistentMap.put(flatMap, integer(7), integer(70));

      assert.instanceOf(flatMap, FlatMap);
      assert.instanceOf(map, HashMap);
      assert.deepStrictEqual(map, trie);
    });
  });

  describe("empty()", () => {
    it("returns the shared empty flat map", () => {
      const map = PersistentMap.empty();

      assert.strictEqual(map, FlatMap.EMPTY);
      assert.equal(PersistentMap.size(map), 0);
      assert.isFalse(PersistentMap.has(map, integer(1)));
      assert.isUndefined(PersistentMap.get(map, integer(1)));
    });
  });

  describe("put()", () => {
    it("keeps a map of 32 keys flat", () => {
      const map = fromIntegers(32);

      assert.instanceOf(map, FlatMap);
      assertHasIntegers(map, 32);
    });

    it("moves the map to a hash trie at the 33rd new key", () => {
      const flatMap = fromIntegers(32);
      const map = PersistentMap.put(flatMap, integer(32), integer(320));

      assert.instanceOf(map, HashMap);
      assertHasIntegers(map, 33);
    });

    it("leaves the 32-key flat map unchanged when moving to a hash trie", () => {
      const flatMap = fromIntegers(32);
      const flatKeys = flatMap.keys.slice();
      const flatValues = flatMap.values.slice();

      PersistentMap.put(flatMap, integer(32), integer(320));

      assert.deepStrictEqual(flatMap.keys, flatKeys);
      assert.deepStrictEqual(flatMap.values, flatValues);
      assertHasIntegers(flatMap, 32);
      assert.isFalse(PersistentMap.has(flatMap, integer(32)));
    });

    it("keeps a 32-key map flat when replacing a value", () => {
      const map = PersistentMap.put(fromIntegers(32), integer(5), atom("five"));

      assert.instanceOf(map, FlatMap);
      assert.equal(PersistentMap.size(map), 32);
      assert.deepStrictEqual(PersistentMap.get(map, integer(5)), atom("five"));
    });

    it("returns the same flat map when putting the stored value object", () => {
      const map = fromIntegers(5);
      const value = PersistentMap.get(map, integer(2));

      assert.strictEqual(PersistentMap.put(map, integer(2), value), map);
    });

    it("returns the same trie when putting the stored value object", () => {
      const map = fromIntegers(33);
      const value = PersistentMap.get(map, integer(2));

      assert.strictEqual(PersistentMap.put(map, integer(2), value), map);
    });

    it("keeps every key readable past 33 keys", () => {
      const map = fromIntegers(500);

      assert.instanceOf(map, HashMap);
      assertHasIntegers(map, 500);
    });

    it("keeps a trie a trie when replacing a value", () => {
      const map = PersistentMap.put(fromIntegers(33), integer(5), atom("five"));

      assert.instanceOf(map, HashMap);
      assert.equal(PersistentMap.size(map), 33);
      assert.deepStrictEqual(PersistentMap.get(map, integer(5)), atom("five"));
    });
  });

  describe("get()", () => {
    it("reads mixed keys and missing keys in both layouts", () => {
      for (const count of [3, 40]) {
        let map = fromIntegers(count);
        map = PersistentMap.put(
          map,
          tuple([atom("ok"), integer(1)]),
          atom("a"),
        );
        map = PersistentMap.put(map, float(1.0), atom("b"));

        assert.deepStrictEqual(
          PersistentMap.get(map, tuple([atom("ok"), integer(1)])),
          atom("a"),
        );

        assert.deepStrictEqual(PersistentMap.get(map, float(1.0)), atom("b"));
        assert.isUndefined(PersistentMap.get(map, integer(count)));
        assert.isUndefined(PersistentMap.get(map, float(2.0)));
      }
    });

    it("finds a map key whose tied keys are stored in another order", () => {
      const capture1 = Type.functionCapture("Enum", "reverse", 1, [], context);
      const capture2 = Type.functionCapture("Enum", "reverse", 1, [], context);

      const key1 = Type.map([
        [capture1, integer(1)],
        [capture2, integer(2)],
      ]);

      const key2 = Type.map([
        [capture2, integer(2)],
        [capture1, integer(1)],
      ]);

      for (const count of [3, 40]) {
        const map = PersistentMap.put(fromIntegers(count), key1, atom("x"));

        assert.deepStrictEqual(PersistentMap.get(map, key2), atom("x"));
      }
    });
  });

  describe("has()", () => {
    it("tells stored keys from missing ones in both layouts", () => {
      for (const count of [3, 40]) {
        const map = fromIntegers(count);

        assert.isTrue(PersistentMap.has(map, integer(0)));
        assert.isTrue(PersistentMap.has(map, integer(count - 1)));
        assert.isFalse(PersistentMap.has(map, integer(count)));
        assert.isFalse(PersistentMap.has(map, float(0.0)));
      }
    });
  });

  describe("size()", () => {
    it("counts the keys in both layouts", () => {
      assert.equal(PersistentMap.size(fromIntegers(7)), 7);
      assert.equal(PersistentMap.size(fromIntegers(70)), 70);
    });
  });
});
