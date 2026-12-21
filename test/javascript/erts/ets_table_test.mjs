"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import ERTS from "../../../assets/js/erts.mjs";
import EtsTable from "../../../assets/js/erts/ets_table.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const atom = Type.atom;
const float = Type.float;
const integer = Type.integer;
const tuple = Type.tuple;

const a = atom("a");
const b = atom("b");
const c = atom("c");

const ALL_TYPES = ["set", "ordered_set", "bag", "duplicate_bag"];

function buildTable(type, keypos = 1) {
  return new EtsTable({
    heir: null,
    isNamed: true,
    keypos,
    name: atom("my_table"),
    owner: ERTS.INIT_PID,
    protection: "protected",
    reference: ERTS.uniqueReference(),
    type,
  });
}

// Pairs of keys that are == but not =:=.
function equalKeys() {
  const nest = (key) => tuple([a, Type.map([[b, key]])]);

  return [
    [integer(1), float(1.0)],
    [float(0.0), float(-0.0)],
    [tuple([integer(1)]), tuple([float(1.0)])],
    [nest(integer(1)), nest(float(1.0))],
    [nest(float(0.0)), nest(float(-0.0))],
  ];
}

function insertAll(table, objects) {
  for (const object of objects) {
    table.insert(object);
  }
}

// The numbers from 0 to count - 1, in an order that is the same on every run.
function shuffledRange(count) {
  // 7_919 is a prime that doesn't divide the counts used here, so no number repeats.
  return Array.from({length: count}, (_item, i) => (i * 7_919) % count);
}

describe("EtsTable", () => {
  it("constructor", () => {
    const heir = {pid: ERTS.INIT_PID, data: a};
    const name = atom("my_table");
    const reference = ERTS.uniqueReference();

    const table = new EtsTable({
      heir,
      isNamed: true,
      keypos: 2,
      name,
      owner: ERTS.INIT_PID,
      protection: "private",
      reference,
      type: "bag",
    });

    assert.strictEqual(table.heir, heir);
    assert.isTrue(table.isNamed);
    assert.strictEqual(table.keypos, 2);
    assert.strictEqual(table.name, name);
    assert.strictEqual(table.owner, ERTS.INIT_PID);
    assert.strictEqual(table.protection, "private");
    assert.strictEqual(table.reference, reference);

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    assert.strictEqual(table.type, "bag");
  });

  it("id", () => {
    const options = {
      heir: null,
      keypos: 1,
      name: a,
      owner: ERTS.INIT_PID,
      protection: "protected",
      reference: ERTS.uniqueReference(),
      type: "set",
    };

    const namedTable = new EtsTable({...options, isNamed: true});
    const unnamedTable = new EtsTable({...options, isNamed: false});

    assert.strictEqual(namedTable.id, a);
    assert.strictEqual(unnamedTable.id, options.reference);
  });

  it("keyOf()", () => {
    const object = tuple([a, b, c]);

    assert.strictEqual(buildTable("set").keyOf(object), a);
    assert.strictEqual(buildTable("set", 3).keyOf(object), c);
  });

  for (const type of ALL_TYPES) {
    describe(type, () => {
      it("finds an inserted object by its key", () => {
        const table = buildTable(type);
        insertAll(table, [tuple([a, integer(1)]), tuple([b, integer(2)])]);

        assert.deepStrictEqual(table.lookup(a), [tuple([a, integer(1)])]);
        assert.deepStrictEqual(table.lookup(b), [tuple([b, integer(2)])]);
      });

      it("finds nothing for a missing key", () => {
        const table = buildTable(type);
        assert.deepStrictEqual(table.lookup(a), []);

        table.insert(tuple([b]));
        assert.deepStrictEqual(table.lookup(a), []);
        assert.deepStrictEqual(table.lookup(c), []);
      });

      it("deletes a key", () => {
        const table = buildTable(type);
        insertAll(table, [tuple([a]), tuple([b])]);
        table.delete(a);

        assert.deepStrictEqual(table.lookup(a), []);
        assert.deepStrictEqual(table.lookup(b), [tuple([b])]);
      });

      it("ignores the deletion of a missing key", () => {
        const table = buildTable(type);
        table.delete(a);

        table.insert(tuple([b]));
        table.delete(a);
        table.delete(c);

        assert.deepStrictEqual(table.lookup(b), [tuple([b])]);
      });

      it("takes an object again after its key was deleted", () => {
        const table = buildTable(type);
        table.insert(tuple([a, integer(1)]));
        table.delete(a);
        table.insert(tuple([a, integer(2)]));

        assert.deepStrictEqual(table.lookup(a), [tuple([a, integer(2)])]);
      });

      it("uses the element at keypos as the key", () => {
        const table = buildTable(type, 2);
        insertAll(table, [tuple([a, b]), tuple([a, c])]);

        assert.deepStrictEqual(table.lookup(a), []);
        assert.deepStrictEqual(table.lookup(b), [tuple([a, b])]);

        table.delete(b);

        assert.deepStrictEqual(table.lookup(b), []);
        assert.deepStrictEqual(table.lookup(c), [tuple([a, c])]);
      });

      it("returns an array that later inserts and changes to it don't affect", () => {
        const table = buildTable(type);
        table.insert(tuple([a, integer(1)]));

        const result = table.lookup(a);
        table.insert(tuple([a, integer(2)]));
        assert.deepStrictEqual(result, [tuple([a, integer(1)])]);

        const expected = table.lookup(a);
        table.lookup(a).push(tuple([b]));
        assert.deepStrictEqual(table.lookup(a), expected);
      });
    });
  }

  for (const type of ["set", "bag", "duplicate_bag"]) {
    it(`${type} keeps keys that are == but not =:= apart`, () => {
      for (const [key1, key2] of equalKeys()) {
        const table = buildTable(type);
        insertAll(table, [tuple([key1, a]), tuple([key2, b])]);

        assert.deepStrictEqual(table.lookup(key1), [tuple([key1, a])]);
        assert.deepStrictEqual(table.lookup(key2), [tuple([key2, b])]);

        table.delete(key1);

        assert.deepStrictEqual(table.lookup(key1), []);
        assert.deepStrictEqual(table.lookup(key2), [tuple([key2, b])]);
      }
    });
  }

  it("set replaces the object with the same key", () => {
    const table = buildTable("set");
    insertAll(table, [tuple([a, integer(1)]), tuple([a, integer(2), b])]);

    assert.deepStrictEqual(table.lookup(a), [tuple([a, integer(2), b])]);
  });

  describe("bag", () => {
    it("keeps different objects with the same key in insertion order", () => {
      const table = buildTable("bag");
      const objects = [tuple([a, c]), tuple([a, b]), tuple([a])];
      insertAll(table, objects);

      assert.deepStrictEqual(table.lookup(a), objects);
    });

    it("drops a repeated object, which keeps its old place", () => {
      const table = buildTable("bag");
      insertAll(table, [tuple([a, b]), tuple([a, c]), tuple([a, b])]);

      assert.deepStrictEqual(table.lookup(a), [tuple([a, b]), tuple([a, c])]);
    });

    it("keeps objects that are == but not =:= apart", () => {
      const table = buildTable("bag");
      const object1 = tuple([integer(1), integer(1)]);
      const object2 = tuple([integer(1), float(1.0)]);
      insertAll(table, [object1, object2]);

      assert.deepStrictEqual(table.lookup(integer(1)), [object1, object2]);
    });

    it("deletes all objects with the key", () => {
      const table = buildTable("bag");
      insertAll(table, [tuple([a, b]), tuple([a, c])]);
      table.delete(a);

      assert.deepStrictEqual(table.lookup(a), []);
    });
  });

  describe("duplicate_bag", () => {
    it("keeps copies of an object, in insertion order", () => {
      const table = buildTable("duplicate_bag");
      const objects = [tuple([a, b]), tuple([a, c]), tuple([a, b])];
      insertAll(table, objects);

      assert.deepStrictEqual(table.lookup(a), objects);
    });

    it("deletes all objects with the key", () => {
      const table = buildTable("duplicate_bag");
      insertAll(table, [tuple([a, b]), tuple([a, b])]);
      table.delete(a);

      assert.deepStrictEqual(table.lookup(a), []);
    });
  });

  describe("ordered_set", () => {
    const count = 4 * EtsTable.MAX_CHUNK_SIZE;
    const ascending = Array.from({length: count}, (_item, i) => i);

    const orders = {
      ascending,
      descending: ascending.slice().reverse(),
      shuffled: shuffledRange(count),
    };

    function assertChunks(table, expectedNumbers) {
      for (const chunk of table.chunks) {
        assert.isAtLeast(chunk.length, 1);
        assert.isAtMost(chunk.length, EtsTable.MAX_CHUNK_SIZE);
      }

      assert.deepStrictEqual(
        table.chunks.flat(),
        expectedNumbers.map((number) => tuple([integer(number)])),
      );
    }

    function buildNumbersTable(numbers) {
      const table = buildTable("ordered_set");
      insertAll(
        table,
        numbers.map((number) => tuple([integer(number)])),
      );

      return table;
    }

    it("replaces the object with an equal key, key included", () => {
      for (const [key1, key2] of equalKeys()) {
        const table = buildTable("ordered_set");
        insertAll(table, [tuple([key1, a]), tuple([key2, b])]);

        assert.deepStrictEqual(table.lookup(key1), [tuple([key2, b])]);
        assert.deepStrictEqual(table.lookup(key2), [tuple([key2, b])]);

        table.delete(key1);

        assert.deepStrictEqual(table.lookup(key2), []);
      }
    });

    it("keeps maps whose keys are == but not =:= apart", () => {
      const table = buildTable("ordered_set");
      const key1 = Type.map([[integer(1), a]]);
      const key2 = Type.map([[float(1.0), a]]);
      insertAll(table, [tuple([key1, b]), tuple([key2, c])]);

      assert.deepStrictEqual(table.lookup(key1), [tuple([key1, b])]);
      assert.deepStrictEqual(table.lookup(key2), [tuple([key2, c])]);
    });

    it("compares integers too large for a float with floats exactly", () => {
      const table = buildTable("ordered_set");
      const large = 2n ** 53n;
      const object1 = tuple([integer(large)]);
      const object2 = tuple([integer(large + 1n)]);
      const object3 = tuple([float(Number(large))]);
      insertAll(table, [object1, object2, object3]);

      assert.deepStrictEqual(table.chunks, [[object3, object2]]);
    });

    it("sorts keys of different types in the term order", () => {
      const table = buildTable("ordered_set");
      const keys = [tuple([a]), b, float(1.5), a, integer(2), integer(1)];
      insertAll(
        table,
        keys.map((key) => tuple([key])),
      );

      assert.deepStrictEqual(table.chunks, [
        [integer(1), float(1.5), integer(2), a, b, tuple([a])].map((key) =>
          tuple([key]),
        ),
      ]);
    });

    it("replaces an object in a full chunk without splitting it", () => {
      const table = buildNumbersTable(
        ascending.slice(0, EtsTable.MAX_CHUNK_SIZE),
      );
      assert.strictEqual(table.chunks.length, 1);

      table.insert(tuple([integer(7), a]));

      assert.strictEqual(table.chunks.length, 1);
      assert.deepStrictEqual(table.lookup(integer(7)), [
        tuple([integer(7), a]),
      ]);
    });

    for (const [name, numbers] of Object.entries(orders)) {
      it(`holds more objects than fit in one chunk, inserted ${name}`, () => {
        const table = buildNumbersTable(numbers);

        assert.isAbove(table.chunks.length, 1);
        assertChunks(table, ascending);

        for (const number of ascending) {
          assert.deepStrictEqual(table.lookup(integer(number)), [
            tuple([integer(number)]),
          ]);

          // Between two keys, also between the chunks
          assert.deepStrictEqual(table.lookup(float(number + 0.5)), []);
        }

        assert.deepStrictEqual(table.lookup(integer(-1)), []);
      });

      it(`removes chunks that get empty, deleted ${name}`, () => {
        const table = buildNumbersTable(ascending);
        const chunkCount = table.chunks.length;
        const half = count / 2;

        for (const number of numbers.filter((number) => number < half)) {
          table.delete(integer(number));
        }

        assert.isBelow(table.chunks.length, chunkCount);
        assertChunks(table, ascending.slice(half));

        for (const number of numbers.filter((number) => number >= half)) {
          table.delete(integer(number));
        }

        assert.deepStrictEqual(table.chunks, []);

        table.insert(tuple([a]));
        assert.deepStrictEqual(table.lookup(a), [tuple([a])]);
      });
    }
  });
});
