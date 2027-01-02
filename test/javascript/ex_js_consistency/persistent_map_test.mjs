"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import FlatMap from "../../../assets/js/persistent_map/flat_map.mjs";
import PersistentMap from "../../../assets/js/persistent_map/persistent_map.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const atom = Type.atom;
const float = Type.float;
const integer = Type.integer;
const tuple = Type.tuple;

function fromKeys(keys) {
  let map = FlatMap.EMPTY;

  for (const key of keys) {
    map = PersistentMap.put(map, key, atom("v"));
  }

  return map;
}

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/persistent_map_test.exs
// Always update both together.
describe("PersistentMap", () => {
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
