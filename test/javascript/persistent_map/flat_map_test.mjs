"use strict";

import {
  assert,
  defineRuntimeGlobals,
  freshAtomName,
} from "../support/helpers.mjs";

import AtomOrder from "../../../assets/js/persistent_map/atom_order.mjs";
import FlatMap from "../../../assets/js/persistent_map/flat_map.mjs";
import KeyOrder from "../../../assets/js/persistent_map/key_order.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const atom = Type.atom;
const float = Type.float;
const integer = Type.integer;
const list = Type.list;
const tuple = Type.tuple;

function assertSorted(map) {
  for (let i = 1; i < map.keys.length; ++i) {
    assert.equal(KeyOrder.compare(map.keys[i - 1], map.keys[i]), -1);
  }
}

function fromIntegers(count) {
  let map = FlatMap.EMPTY;

  for (let i = 0; i < count; ++i) {
    map = FlatMap.put(map, integer(i), integer(i * 10));
  }

  return map;
}

// Keys of several types, put in an order other than KeyOrder.
function shuffledMap() {
  const entries = [
    [Type.bitstring("s"), integer(60)],
    [atom("a"), integer(30)],
    [list([]), integer(50)],
    [integer(1), integer(10)],
    [tuple([]), integer(40)],
    [float(1.5), integer(20)],
  ];

  let map = FlatMap.EMPTY;

  for (const [key, value] of entries) {
    map = FlatMap.put(map, key, value);
  }

  return map;
}

describe("FlatMap", () => {
  describe("delete()", () => {
    it("removes a key from the start, middle and end, keeping sorted order", () => {
      const map = fromIntegers(5);

      for (const i of [0, 2, 4]) {
        const newMap = FlatMap.delete(map, integer(i));
        const expected = [0, 1, 2, 3, 4].filter((j) => j !== i);

        assert.equal(FlatMap.size(newMap), 4);
        assert.isFalse(FlatMap.has(newMap, integer(i)));
        assertSorted(newMap);
        assert.deepStrictEqual(
          newMap.keys,
          expected.map((j) => integer(j)),
        );

        assert.deepStrictEqual(
          newMap.values,
          expected.map((j) => integer(j * 10)),
        );
      }
    });

    it("leaves the old map unchanged", () => {
      const oldMap = fromIntegers(3);
      const oldKeys = oldMap.keys.slice();
      const oldValues = oldMap.values.slice();

      FlatMap.delete(oldMap, integer(1));

      assert.equal(FlatMap.size(oldMap), 3);
      assert.deepStrictEqual(oldMap.keys, oldKeys);
      assert.deepStrictEqual(oldMap.values, oldValues);
    });

    it("returns the same map when the key is missing", () => {
      const map = fromIntegers(3);

      assert.strictEqual(FlatMap.delete(map, integer(3)), map);
      assert.strictEqual(FlatMap.delete(map, float(1.0)), map);
      assert.strictEqual(
        FlatMap.delete(FlatMap.EMPTY, integer(1)),
        FlatMap.EMPTY,
      );
    });

    it("returns EMPTY when deleting the last key", () => {
      const map = fromIntegers(1);

      assert.strictEqual(FlatMap.delete(map, integer(0)), FlatMap.EMPTY);
    });
  });

  describe("EMPTY", () => {
    it("has no keys", () => {
      assert.equal(FlatMap.size(FlatMap.EMPTY), 0);
      assert.isFalse(FlatMap.has(FlatMap.EMPTY, integer(1)));
      assert.isUndefined(FlatMap.get(FlatMap.EMPTY, integer(1)));
    });
  });

  describe("entries()", () => {
    it("gives no entries for the empty map", () => {
      assert.deepStrictEqual(FlatMap.entries(FlatMap.EMPTY), []);
    });

    it("gives the entries in KeyOrder order whatever the order of puts", () => {
      const map = shuffledMap();

      assert.deepStrictEqual(FlatMap.entries(map), [
        [integer(1), integer(10)],
        [float(1.5), integer(20)],
        [atom("a"), integer(30)],
        [tuple([]), integer(40)],
        [list([]), integer(50)],
        [Type.bitstring("s"), integer(60)],
      ]);
    });

    it("gives top-level atom keys in AtomOrder order", () => {
      const a = freshAtomName("a");
      const b = freshAtomName("b");
      const c = freshAtomName("c");

      // Numbers the atoms in an order other than by name or by put.
      for (const name of [c, a, b]) {
        AtomOrder.number(name);
      }

      let map = FlatMap.EMPTY;

      for (const name of [a, b, c]) {
        map = FlatMap.put(map, atom(name), atom(name));
      }

      assert.deepStrictEqual(FlatMap.entries(map), [
        [atom(c), atom(c)],
        [atom(a), atom(a)],
        [atom(b), atom(b)],
      ]);
    });
  });

  describe("get()", () => {
    it("reads the value of each key put, for mixed key types", () => {
      const entries = [
        [atom("a"), integer(1)],
        [integer(2), atom("two")],
        [float(2.0), float(3.5)],
        [Type.bitstring("abc"), integer(4)],
        [list([integer(1), integer(2)]), integer(5)],
        [tuple([atom("ok"), integer(1)]), integer(6)],
        [Type.map([[atom("x"), integer(1)]]), integer(7)],
        [Type.pid("my_node", [0, 11, 222], "server"), integer(8)],
      ];

      let map = FlatMap.EMPTY;

      for (const [key, value] of entries) {
        map = FlatMap.put(map, key, value);
      }

      assert.equal(FlatMap.size(map), entries.length);

      for (const [key, value] of entries) {
        assert.strictEqual(FlatMap.get(map, key), value);
      }
    });

    it("finds a key equal to a stored one but built separately", () => {
      const map = FlatMap.put(
        FlatMap.EMPTY,
        tuple([atom("ok"), integer(1)]),
        integer(10),
      );

      assert.deepStrictEqual(
        FlatMap.get(map, tuple([atom("ok"), integer(1)])),
        integer(10),
      );
    });

    it("reads a missing key as undefined", () => {
      const map = fromIntegers(5);

      assert.isUndefined(FlatMap.get(map, integer(5)));
      assert.isUndefined(FlatMap.get(map, float(1.0)));
      assert.isUndefined(FlatMap.get(map, integer(-1)));
    });
  });

  describe("has()", () => {
    it("tells stored keys from missing ones", () => {
      const map = fromIntegers(3);

      assert.isTrue(FlatMap.has(map, integer(0)));
      assert.isTrue(FlatMap.has(map, integer(2)));
      assert.isFalse(FlatMap.has(map, integer(3)));
      assert.isFalse(FlatMap.has(map, float(0.0)));
    });
  });

  describe("indexOf()", () => {
    const map = FlatMap.put(
      FlatMap.put(FlatMap.EMPTY, integer(10), integer(1)),
      integer(20),
      integer(2),
    );

    it("returns the index of a stored key", () => {
      assert.equal(FlatMap.indexOf(map, integer(10)), 0);
      assert.equal(FlatMap.indexOf(map, integer(20)), 1);
    });

    it("returns -(insertion point) - 1 for a missing key", () => {
      assert.equal(FlatMap.indexOf(map, integer(5)), -1);
      assert.equal(FlatMap.indexOf(map, integer(15)), -2);
      assert.equal(FlatMap.indexOf(map, integer(25)), -3);
    });
  });

  describe("keys()", () => {
    it("gives no keys for the empty map", () => {
      assert.deepStrictEqual(FlatMap.keys(FlatMap.EMPTY), []);
    });

    it("gives the keys in KeyOrder order whatever the order of puts", () => {
      assert.deepStrictEqual(FlatMap.keys(shuffledMap()), [
        integer(1),
        float(1.5),
        atom("a"),
        tuple([]),
        list([]),
        Type.bitstring("s"),
      ]);
    });

    it("returns the map's own keys array", () => {
      const map = shuffledMap();

      assert.strictEqual(FlatMap.keys(map), map.keys);
    });
  });

  describe("put()", () => {
    it("keeps keys sorted whatever the insertion order", () => {
      const order = [7, 3, 11, 0, 9, 1, 14, 5, 2, 13, 8, 4, 12, 6, 10];
      let map = FlatMap.EMPTY;

      for (const i of order) {
        map = FlatMap.put(map, integer(i), integer(i));
      }

      map = FlatMap.put(map, float(0.5), integer(100));
      map = FlatMap.put(map, atom("a"), integer(200));

      assertSorted(map);
      assert.equal(FlatMap.size(map), order.length + 2);
      assert.deepStrictEqual(map.keys[0], integer(0));
      assert.deepStrictEqual(map.keys[order.length], float(0.5));
      assert.deepStrictEqual(map.keys[order.length + 1], atom("a"));
    });

    it("leaves the old map unchanged when adding a key", () => {
      const oldMap = fromIntegers(3);
      const oldKeys = oldMap.keys.slice();
      const oldValues = oldMap.values.slice();

      const newMap = FlatMap.put(oldMap, integer(-1), integer(-10));

      assert.equal(FlatMap.size(oldMap), 3);
      assert.equal(FlatMap.size(newMap), 4);
      assert.isFalse(FlatMap.has(oldMap, integer(-1)));
      assert.deepStrictEqual(oldMap.keys, oldKeys);
      assert.deepStrictEqual(oldMap.values, oldValues);
    });

    it("leaves the old map unchanged when replacing a value", () => {
      const oldMap = fromIntegers(3);

      const newMap = FlatMap.put(oldMap, integer(1), atom("new"));

      assert.deepStrictEqual(FlatMap.get(oldMap, integer(1)), integer(10));
      assert.deepStrictEqual(FlatMap.get(newMap, integer(1)), atom("new"));
      assert.equal(FlatMap.size(newMap), 3);
    });

    it("shares the keys array when replacing a value", () => {
      const oldMap = fromIntegers(3);

      const newMap = FlatMap.put(oldMap, integer(1), atom("new"));

      assert.strictEqual(newMap.keys, oldMap.keys);
      assert.notStrictEqual(newMap.values, oldMap.values);
    });

    it("returns the same map when putting the stored value object", () => {
      const map = fromIntegers(3);
      const value = FlatMap.get(map, integer(1));

      assert.strictEqual(FlatMap.put(map, integer(1), value), map);
    });

    // Equal integers are the same JS value, so the value is a tuple, which can be a separate object.
    it("returns a new map when putting an equal but separate value", () => {
      const oldMap = FlatMap.put(
        fromIntegers(3),
        integer(1),
        tuple([atom("a")]),
      );
      const value = tuple([atom("a")]);

      const newMap = FlatMap.put(oldMap, integer(1), value);

      assert.notStrictEqual(newMap, oldMap);
      assert.strictEqual(FlatMap.get(newMap, integer(1)), value);
    });

    it("fits 32 keys", () => {
      const map = fromIntegers(32);

      assert.equal(FlatMap.size(map), FlatMap.MAX_SIZE);
      assertSorted(map);
    });

    it("returns null for a new key when the map has 32 keys", () => {
      assert.isNull(FlatMap.put(fromIntegers(32), integer(32), integer(320)));
    });

    it("replaces a value when the map has 32 keys", () => {
      const map = FlatMap.put(fromIntegers(32), integer(31), atom("new"));

      assert.equal(FlatMap.size(map), 32);
      assert.deepStrictEqual(FlatMap.get(map, integer(31)), atom("new"));
    });
  });

  describe("values()", () => {
    it("gives no values for the empty map", () => {
      assert.deepStrictEqual(FlatMap.values(FlatMap.EMPTY), []);
    });

    it("gives the values in the KeyOrder order of their keys", () => {
      assert.deepStrictEqual(FlatMap.values(shuffledMap()), [
        integer(10),
        integer(20),
        integer(30),
        integer(40),
        integer(50),
        integer(60),
      ]);
    });

    it("returns the map's own values array", () => {
      const map = shuffledMap();

      assert.strictEqual(FlatMap.values(map), map.values);
    });
  });
});
