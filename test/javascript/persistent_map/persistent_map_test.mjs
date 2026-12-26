"use strict";

import {
  assert,
  contextFixture,
  DEEP_TERM_SHAPES,
  deepTermFixture,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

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
  let map = FlatMap.EMPTY;

  for (let i = 0; i < count; ++i) {
    map = PersistentMap.put(map, integer(i), integer(i * 10));
  }

  return map;
}

function fromKeys(keys) {
  let map = FlatMap.EMPTY;

  for (const key of keys) {
    map = PersistentMap.put(map, key, atom("v"));
  }

  return map;
}

function compiled(module, index, oldUniq, env, arity = 1) {
  return Type.compiledFunction(
    Type.atom(module),
    "-f/1-fun-0-",
    arity,
    index,
    oldUniq,
    env,
    () => null,
  );
}

function assertHasIntegers(map, count) {
  assert.equal(PersistentMap.size(map), count);

  for (let i = 0; i < count; ++i) {
    assert.isTrue(PersistentMap.has(map, integer(i)));
    assert.deepStrictEqual(PersistentMap.get(map, integer(i)), integer(i * 10));
  }
}

describe("PersistentMap", () => {
  describe("compact()", () => {
    it("turns a trie of 32 keys into a flat map sorted by key", () => {
      let trie = HashMap.EMPTY;

      for (let i = 31; i >= 0; --i) {
        trie = HashMap.put(trie, integer(i), integer(i * 10));
      }

      const map = PersistentMap.compact(trie);

      assert.instanceOf(map, FlatMap);
      assert.deepStrictEqual(map, fromIntegers(32));
    });

    it("returns a trie of 33 keys as it is", () => {
      const map = fromIntegers(33);

      assert.strictEqual(PersistentMap.compact(map), map);
    });

    it("returns a flat map as it is", () => {
      const map = fromIntegers(32);

      assert.strictEqual(PersistentMap.compact(map), map);
    });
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

      let expected = FlatMap.EMPTY;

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

      assert.strictEqual(map, FlatMap.EMPTY);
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

  describe("emptyFor()", () => {
    it("returns the shared empty flat map for up to 32 pairs", () => {
      assert.strictEqual(PersistentMap.emptyFor(0), FlatMap.EMPTY);
      assert.strictEqual(PersistentMap.emptyFor(32), FlatMap.EMPTY);
    });

    it("returns the shared empty trie for more than 32 pairs", () => {
      assert.strictEqual(PersistentMap.emptyFor(33), HashMap.EMPTY);
    });

    it("returns a map with no keys either way", () => {
      for (const map of [
        PersistentMap.emptyFor(0),
        PersistentMap.emptyFor(33),
      ]) {
        assert.equal(PersistentMap.size(map), 0);
        assert.isFalse(PersistentMap.has(map, integer(1)));
        assert.isUndefined(PersistentMap.get(map, integer(1)));
      }
    });
  });

  describe("fromPairs()", () => {
    const pairs = (count) =>
      Array.from({length: count}, (_item, i) => [integer(i), integer(i * 10)]);

    it("returns the shared empty flat map for no pairs", () => {
      assert.strictEqual(PersistentMap.fromPairs([]), FlatMap.EMPTY);
    });

    it("builds a flat map from 32 pairs", () => {
      const map = PersistentMap.fromPairs(pairs(32).toReversed());

      assert.instanceOf(map, FlatMap);
      assert.deepStrictEqual(map, fromIntegers(32));
    });

    it("builds the same trie from 33 pairs as puts do", () => {
      const map = PersistentMap.fromPairs(pairs(33).toReversed());

      assert.instanceOf(map, HashMap);
      assert.deepStrictEqual(map, fromIntegers(33));
    });

    it("builds a flat map from more than 32 pairs with 32 distinct keys", () => {
      const map = PersistentMap.fromPairs([
        [integer(0), atom("old")],
        ...pairs(32),
      ]);

      assert.instanceOf(map, FlatMap);
      assert.deepStrictEqual(map, fromIntegers(32));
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

    it("finds a map key by one keyed with a separately built capture of the same function", () => {
      const capture1 = Type.functionCapture("Enum", "reverse", 1, [], context);
      const capture2 = Type.functionCapture("Enum", "reverse", 1, [], context);

      const key1 = Type.map([[capture1, integer(1)]]);
      const key2 = Type.map([[capture2, integer(1)]]);

      for (const count of [3, 40]) {
        const map = PersistentMap.put(fromIntegers(count), key1, atom("x"));

        assert.deepStrictEqual(PersistentMap.get(map, key2), atom("x"));
      }
    });
  });

  describe("compiled fun keys", () => {
    it("keeps separately built compiled funs with the same identity as one key in both layouts", () => {
      for (const count of [3, 40]) {
        let map = fromIntegers(count);
        map = PersistentMap.put(
          map,
          compiled("Elixir.M", 0, 123, [atom("a")]),
          atom("x"),
        );
        map = PersistentMap.put(
          map,
          compiled("Elixir.M", 0, 123, [atom("a")]),
          atom("y"),
        );

        assert.equal(PersistentMap.size(map), count + 1);

        assert.deepStrictEqual(
          PersistentMap.get(map, compiled("Elixir.M", 0, 123, [atom("a")])),
          atom("y"),
        );
      }
    });

    it("keeps compiled funs that differ in env, index, oldUniq or module as separate keys in both layouts", () => {
      const funs = [
        compiled("Elixir.M", 0, 123, [atom("a")]),
        compiled("Elixir.M", 0, 123, [atom("b")]),
        compiled("Elixir.M", 1, 123, [atom("a")]),
        compiled("Elixir.M", 0, 124, [atom("a")]),
        compiled("Elixir.N", 0, 123, [atom("a")]),
      ];

      for (const count of [3, 40]) {
        let map = fromIntegers(count);

        for (const fun of funs) {
          map = PersistentMap.put(map, fun, atom("v"));
        }

        assert.equal(PersistentMap.size(map), count + funs.length);
      }
    });
  });

  it("reads back a port key with a BigInt ID in both layouts", () => {
    const port = () => Type.port("nonode@nohost", [2n ** 53n + 1n, 0]);
    const otherPort = Type.port("nonode@nohost", [2n ** 53n + 3n, 0]);

    for (const count of [5, 40]) {
      const map = PersistentMap.put(fromIntegers(count), port(), atom("v"));

      assert.equal(PersistentMap.size(map), count + 1);
      assert.deepStrictEqual(PersistentMap.get(map, port()), atom("v"));
      assert.isFalse(PersistentMap.has(map, otherPort));
    }
  });

  // The BEAM hashes the number of ID words, so only a big map tells such keys apart (see
  // KeyHash.#feedReference).
  describe("reference keys that differ only by trailing zero ID words", () => {
    const ref1 = Type.reference("a@host", 1, [5]);
    const ref2 = Type.reference("a@host", 1, [5, 0]);

    // A trie of 34 keys that holds both references.
    function trieWithBoth() {
      let map = PersistentMap.put(fromIntegers(32), ref1, atom("v1"));
      map = PersistentMap.put(map, ref2, atom("v2"));

      assert.instanceOf(map, HashMap);
      assert.equal(PersistentMap.size(map), 34);

      return map;
    }

    it("are one key in a flat map", () => {
      const map = PersistentMap.put(
        PersistentMap.put(FlatMap.EMPTY, ref1, atom("v1")),
        ref2,
        atom("v2"),
      );

      assert.equal(PersistentMap.size(map), 1);
      assert.strictEqual(PersistentMap.keys(map)[0], ref1);

      for (const ref of [ref1, ref2]) {
        assert.strictEqual(PersistentMap.get(map, ref), atom("v2"));
        assert.isTrue(PersistentMap.has(map, ref));

        assert.strictEqual(PersistentMap.delete(map, ref), FlatMap.EMPTY);
      }
    });

    it("are two keys in a trie", () => {
      const mapWithOne = PersistentMap.put(fromIntegers(33), ref1, atom("v1"));

      assert.isUndefined(PersistentMap.get(mapWithOne, ref2));
      assert.isFalse(PersistentMap.has(mapWithOne, ref2));
      assert.strictEqual(PersistentMap.delete(mapWithOne, ref2), mapWithOne);

      const map = trieWithBoth();

      assert.strictEqual(PersistentMap.get(map, ref1), atom("v1"));
      assert.strictEqual(PersistentMap.get(map, ref2), atom("v2"));

      const mapWithoutRef1 = PersistentMap.delete(map, ref1);

      assert.equal(PersistentMap.size(mapWithoutRef1), 33);
      assert.isFalse(PersistentMap.has(mapWithoutRef1, ref1));
      assert.strictEqual(PersistentMap.get(mapWithoutRef1, ref2), atom("v2"));
    });

    it("both stay in a trie deleted back to 32 keys, where either finds one of them", () => {
      let map = trieWithBoth();
      map = PersistentMap.delete(map, integer(0));
      map = PersistentMap.delete(map, integer(1));

      assert.instanceOf(map, FlatMap);
      assert.equal(PersistentMap.size(map), 32);

      const refKeys = PersistentMap.keys(map).filter(Type.isReference);
      assert.sameMembers(refKeys, [ref1, ref2]);

      for (const ref of [ref1, ref2]) {
        assert.isTrue(PersistentMap.has(map, ref));
        assert.include([atom("v1"), atom("v2")], PersistentMap.get(map, ref));

        const mapAfterPut = PersistentMap.put(map, ref, atom("v3"));
        assert.equal(PersistentMap.size(mapAfterPut), 32);
        assert.strictEqual(PersistentMap.get(mapAfterPut, ref), atom("v3"));

        const mapAfterDelete = PersistentMap.delete(map, ref);
        assert.equal(PersistentMap.size(mapAfterDelete), 31);
        assert.isTrue(PersistentMap.has(mapAfterDelete, ref));
      }

      for (let i = 2; i < 32; ++i) {
        assert.deepStrictEqual(
          PersistentMap.get(map, integer(i)),
          integer(i * 10),
        );
      }
    });
  });

  describe("deeply nested keys", () => {
    for (const shape of DEEP_TERM_SHAPES) {
      it(`${shape}, in both layouts`, () => {
        const build = (leaf) => deepTermFixture(shape, {leaf: integer(leaf)});

        for (const count of [3, 40]) {
          let map = fromIntegers(count);
          map = PersistentMap.put(map, build(1), atom("x"));
          map = PersistentMap.put(map, build(2), atom("y"));
          map = PersistentMap.put(map, build(1), atom("z"));

          assert.equal(PersistentMap.size(map), count + 2);
          assert.deepStrictEqual(PersistentMap.get(map, build(1)), atom("z"));
          assert.deepStrictEqual(PersistentMap.get(map, build(2)), atom("y"));
          assert.isUndefined(PersistentMap.get(map, build(3)));
        }
      });
    }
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

  describe("entries()", () => {
    it("gives a flat map's entries in KeyOrder", () => {
      let map = FlatMap.EMPTY;

      for (const i of [3, 0, 4, 1, 2]) {
        map = PersistentMap.put(map, integer(i), integer(i * 10));
      }

      assert.deepStrictEqual(PersistentMap.entries(map), [
        [integer(0), integer(0)],
        [integer(1), integer(10)],
        [integer(2), integer(20)],
        [integer(3), integer(30)],
        [integer(4), integer(40)],
      ]);
    });

    it("gives a flat map of 32 keys its entries in KeyOrder", () => {
      const map = fromIntegers(32);
      const entries = PersistentMap.entries(map);

      assert.instanceOf(map, FlatMap);
      assert.deepStrictEqual(entries, FlatMap.entries(map));
      assert.deepStrictEqual(entries[31], [integer(31), integer(310)]);
    });

    it("gives a trie's entries in its walk order", () => {
      const map = fromIntegers(33);

      assert.instanceOf(map, HashMap);
      assert.deepStrictEqual(PersistentMap.entries(map), HashMap.entries(map));
      assert.lengthOf(PersistentMap.entries(map), 33);
    });

    it("gives a trie deleted back to 32 keys its entries in KeyOrder", () => {
      const map = PersistentMap.delete(fromIntegers(33), integer(32));

      assert.instanceOf(map, FlatMap);

      assert.deepStrictEqual(
        PersistentMap.entries(map),
        PersistentMap.entries(fromIntegers(32)),
      );
    });

    it("gives the empty map no entries", () => {
      assert.deepStrictEqual(PersistentMap.entries(FlatMap.EMPTY), []);
    });
  });

  describe("keys()", () => {
    it("returns a flat map's own keys array, in KeyOrder", () => {
      const map = fromKeys([3, 0, 4, 1, 2].map((i) => integer(i)));

      assert.strictEqual(PersistentMap.keys(map), map.keys);

      assert.deepStrictEqual(PersistentMap.keys(map), [
        integer(0),
        integer(1),
        integer(2),
        integer(3),
        integer(4),
      ]);
    });

    it("gives a trie's keys in its walk order", () => {
      const map = fromIntegers(40);

      assert.deepStrictEqual(
        PersistentMap.keys(map),
        HashMap.entries(map).map(([key]) => key),
      );
    });

    it("gives a trie deleted back to 32 keys its keys in KeyOrder", () => {
      const map = PersistentMap.delete(fromIntegers(33), integer(32));

      assert.deepStrictEqual(
        PersistentMap.keys(map),
        Array.from({length: 32}, (_, i) => integer(i)),
      );
    });
  });

  describe("values()", () => {
    it("returns a flat map's own values array, in key order", () => {
      const map = fromIntegers(5);

      assert.strictEqual(PersistentMap.values(map), map.values);

      assert.deepStrictEqual(PersistentMap.values(map), [
        integer(0),
        integer(10),
        integer(20),
        integer(30),
        integer(40),
      ]);
    });

    it("gives a trie's values in its walk order", () => {
      const map = fromIntegers(40);

      assert.deepStrictEqual(
        PersistentMap.values(map),
        HashMap.entries(map).map(([_key, value]) => value),
      );
    });
  });

  it("visitNodes()", () => {
    const map = fromIntegers(33);
    const nodes = [];
    const entries = [];

    PersistentMap.visitNodes(
      map,
      (node) => nodes.push(node) > 0,
      (_leaf, key, value) => entries.push([key, value]),
    );

    assert.strictEqual(nodes[0], map.root);
    assert.deepStrictEqual(entries, PersistentMap.entries(map));
  });

  // IMPORTANT!
  // Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/persistent_map_test.exs
  // Always update both together.
  describe("consistency tests", () => {
    // Builds a map by putting the expected keys in the given order of their
    // indexes, then checks it iterates in the expected order. The keys are the
    // same objects, since comparing a bitstring reads its bytes into it.
    function assertKeyOrder(expected, putOrder) {
      const map = fromKeys(putOrder.map((index) => expected[index]));

      assert.deepStrictEqual(PersistentMap.keys(map), expected);
    }

    it("orders integers before floats", () => {
      assertKeyOrder(
        [integer(1), integer(3), float(0.5), float(2.0)],
        [3, 1, 2, 0],
      );
    });

    it("orders keys of mixed types", () => {
      assertKeyOrder(
        [
          integer(1),
          integer(3),
          float(0.5),
          float(2.0),
          tuple([]),
          tuple([integer(1)]),
          tuple([atom("a"), integer(2)]),
          tuple([atom("b"), integer(1)]),
          Type.map(),
          Type.map([[integer(1), integer(2)]]),
          Type.list(),
          Type.improperList([integer(1), integer(2)]),
          Type.list([integer(1), integer(2)]),
          Type.bitstring([0, 0, 1]),
          Type.bitstring("b"),
        ],
        [7, 12, 2, 14, 9, 1, 4, 11, 13, 6, 10, 0, 8, 5, 3],
      );
    });

    it("orders one top-level atom key among other keys", () => {
      assertKeyOrder(
        [
          integer(1),
          float(2.5),
          atom("zz_only_atom"),
          tuple([integer(1)]),
          Type.bitstring("s"),
        ],
        [4, 2, 3, 1, 0],
      );
    });

    it("orders 32 keys of mixed types other than atoms", () => {
      const expected = [
        integer(-1),
        integer(1),
        integer(2),
        integer(3),
        integer(4),
        integer(5),
        integer(6),
        integer(7),
        integer(8),
        float(-0.5),
        float(0.5),
        float(1.5),
        float(2.5),
        float(3.5),
        float(4.5),
        float(5.5),
        tuple([]),
        tuple([integer(1)]),
        tuple([integer(2)]),
        tuple([integer(1), integer(2)]),
        Type.map(),
        Type.map([[integer(1), integer(2)]]),
        Type.list(),
        Type.improperList([integer(1), integer(2)]),
        Type.list([integer(1)]),
        Type.list([integer(2)]),
        Type.bitstring([0, 0, 0, 1, 0]),
        Type.bitstring([0, 0, 1]),
        Type.bitstring("a"),
        Type.bitstring("aa"),
        Type.bitstring("b"),
        Type.bitstring("ba"),
      ];

      assertKeyOrder(
        expected,
        [
          31, 14, 25, 7, 19, 26, 2, 9, 20, 28, 5, 18, 11, 23, 0, 29, 15, 16, 8,
          24, 10, 21, 3, 27, 13, 1, 17, 22, 6, 12, 30, 4,
        ],
      );

      assert.equal(expected.length, 32);
    });

    it("replaces the value and keeps the key when putting a reference with more zero ID words", () => {
      const ref1 = Type.reference("a@host", 1, [5]);
      const ref2 = Type.reference("a@host", 1, [5, 0]);

      let map = PersistentMap.put(FlatMap.EMPTY, ref1, integer(1));
      map = PersistentMap.put(map, ref2, integer(2));

      assert.equal(PersistentMap.size(map), 1);

      // The two references are equal, so their numbers of words tell which one the map holds.
      assert.deepStrictEqual(PersistentMap.keys(map)[0].idWords, [5]);

      for (const ref of [ref1, ref2]) {
        assert.deepStrictEqual(PersistentMap.get(map, ref), integer(2));
        assert.isTrue(PersistentMap.has(map, ref));
        assert.equal(PersistentMap.size(PersistentMap.delete(map, ref)), 0);
      }
    });
  });
});
