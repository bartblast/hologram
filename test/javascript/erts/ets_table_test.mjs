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
    hasDecentralizedCounters: false,
    hasReadConcurrency: false,
    heir: null,
    isCompressed: false,
    isNamed: true,
    keypos,
    name: atom("my_table"),
    owner: ERTS.INIT_PID,
    protection: "protected",
    reference: ERTS.uniqueReference(),
    type,
    writeConcurrency: false,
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

// The step that first, last, next and prev return for a table where the key has one object.
function step(...elements) {
  return {key: elements[0], objects: [tuple(elements)]};
}

// The keys of a whole walk from the given step on, where move is "next" or "prev".
function walkKeys(table, firstStep, move) {
  const keys = [];

  for (let current = firstStep; current; current = table[move](current.key)) {
    keys.push(current.key);
  }

  return keys;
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
      hasDecentralizedCounters: true,
      hasReadConcurrency: true,
      heir,
      isCompressed: true,
      isNamed: true,
      keypos: 2,
      name,
      owner: ERTS.INIT_PID,
      protection: "private",
      reference,
      type: "bag",
      writeConcurrency: 64,
    });

    assert.isTrue(table.hasDecentralizedCounters);
    assert.isTrue(table.hasReadConcurrency);
    assert.strictEqual(table.heir, heir);
    assert.isTrue(table.isCompressed);
    assert.isTrue(table.isNamed);
    assert.strictEqual(table.keypos, 2);
    assert.strictEqual(table.name, name);
    assert.strictEqual(table.owner, ERTS.INIT_PID);
    assert.strictEqual(table.protection, "private");
    assert.strictEqual(table.reference, reference);

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    assert.strictEqual(table.type, "bag");

    assert.strictEqual(table.writeConcurrency, 64);
  });

  it("id", () => {
    const options = {
      hasDecentralizedCounters: false,
      hasReadConcurrency: false,
      heir: null,
      isCompressed: false,
      keypos: 1,
      name: a,
      owner: ERTS.INIT_PID,
      protection: "protected",
      reference: ERTS.uniqueReference(),
      type: "set",
      writeConcurrency: false,
    };

    const namedTable = new EtsTable({...options, isNamed: true});
    const unnamedTable = new EtsTable({...options, isNamed: false});

    assert.strictEqual(namedTable.id, a);
    assert.strictEqual(unnamedTable.id, options.reference);
  });

  it("isStorable()", () => {
    const table = buildTable("set", 2);

    assert.isTrue(table.isStorable(tuple([a, b])));
    assert.isTrue(table.isStorable(tuple([a, b, c])));
    assert.isFalse(table.isStorable(tuple([a])));
    assert.isFalse(table.isStorable(tuple([])));
    assert.isFalse(table.isStorable(a));
    assert.isFalse(table.isStorable(Type.list([a, b])));

    for (const keypos of [0, -1]) {
      assert.isFalse(buildTable("set", keypos).isStorable(tuple([a, b])));
    }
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

      it("deletes an object only if it's =:= to the given one", () => {
        for (const [key1, key2] of equalKeys()) {
          const table = buildTable(type);
          const object = tuple([key1, key1]);
          insertAll(table, [object, tuple([b])]);

          for (const other of [
            tuple([key2, key1]),
            tuple([key1, key2]),
            tuple([key1]),
            tuple([c]),
          ]) {
            table.deleteObject(other);
            assert.deepStrictEqual(table.lookup(key1), [object]);
          }

          table.deleteObject(tuple([key1, key1]));
          assert.isFalse(table.has(key1));
          assert.isTrue(table.has(b));
        }
      });

      it("takes an object again after its key was deleted", () => {
        const table = buildTable(type);
        table.insert(tuple([a, integer(1)]));
        table.delete(a);
        table.insert(tuple([a, integer(2)]));

        assert.deepStrictEqual(table.lookup(a), [tuple([a, integer(2)])]);
      });

      it("has a key while it has an object with it", () => {
        const table = buildTable(type);
        assert.isFalse(table.has(a));

        table.insert(tuple([a]));
        assert.isTrue(table.has(a));
        assert.isFalse(table.has(b));

        // A key deleted from a fixed table keeps its place, but the table doesn't have it.
        table.fix(ERTS.INIT_PID);
        table.delete(a);
        assert.isFalse(table.has(a));
      });

      it("has 1.0 for a stored 1 only if it's an ordered_set", () => {
        const table = buildTable(type);
        table.insert(tuple([integer(1)]));

        assert.isTrue(table.has(integer(1)));
        assert.strictEqual(table.has(float(1.0)), type === "ordered_set");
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

      it("has no keys to walk when it's empty", () => {
        const table = buildTable(type);

        assert.isNull(table.first());
        assert.isNull(table.last());
        assert.isNull(table.next(a));
        assert.isNull(table.prev(a));
      });

      it("walks a single key", () => {
        const table = buildTable(type, 2);
        table.insert(tuple([a, b]));

        const expected = {key: b, objects: [tuple([a, b])]};

        assert.deepStrictEqual(table.first(), expected);
        assert.deepStrictEqual(table.last(), expected);
        assert.isNull(table.next(b));
        assert.isNull(table.prev(b));
      });

      it("has nothing to walk after its only key was deleted", () => {
        const table = buildTable(type);
        table.insert(tuple([a]));
        table.delete(a);

        assert.isNull(table.first());
        assert.isNull(table.last());
        assert.isNull(table.next(a));
        assert.isNull(table.prev(a));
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

  for (const type of ["set", "bag", "duplicate_bag"]) {
    describe(`${type} walk`, () => {
      const count = 1_000;

      function buildNumbersTable() {
        const table = buildTable(type);
        insertAll(
          table,
          shuffledRange(count).map((number) => tuple([integer(number)])),
        );

        return table;
      }

      it("gives every key once, the same way in both directions", () => {
        const table = buildNumbersTable();
        const keys = walkKeys(table, table.first(), "next");

        const numbers = keys
          .map((key) => Type.integerToNumber(key))
          .sort((number1, number2) => number1 - number2);

        assert.deepStrictEqual(
          numbers,
          Array.from({length: count}, (_item, i) => i),
        );

        assert.deepStrictEqual(table.last(), table.first());
        assert.deepStrictEqual(walkKeys(table, table.last(), "prev"), keys);
      });

      it("goes on from a missing key", () => {
        const table = buildNumbersTable();
        const keys = walkKeys(table, table.first(), "next");
        const index = count / 2;
        table.delete(keys[index]);

        const expected = step(keys[index + 1]);

        assert.deepStrictEqual(table.next(keys[index]), expected);
        assert.deepStrictEqual(table.prev(keys[index]), expected);
        assert.deepStrictEqual(table.next(keys[index - 1]), expected);
      });

      it("visits both 1 and 1.0", () => {
        const table = buildTable(type);
        insertAll(table, [tuple([integer(1), a]), tuple([float(1.0), b])]);

        const first = table.first();
        const second = table.next(first.key);

        assert.sameDeepMembers(
          [first, second],
          [step(integer(1), a), step(float(1.0), b)],
        );

        assert.isNull(table.next(second.key));
      });
    });
  }

  for (const type of ["bag", "duplicate_bag"]) {
    it(`${type} walk gives all objects of a key, in an array of its own`, () => {
      const table = buildTable(type);
      const objects = [tuple([a, c]), tuple([a, b])];
      insertAll(table, [...objects, tuple([b])]);

      const steps = () => {
        const first = table.first();
        return [first, table.next(first.key)];
      };

      const expected = [{key: a, objects}, step(b)];
      const result = steps();
      assert.sameDeepMembers(result, expected);

      for (const {objects} of result) {
        objects.push(tuple([c]));
      }

      assert.sameDeepMembers(steps(), expected);
    });
  }

  for (const type of ["set", "bag", "duplicate_bag"]) {
    it(`${type} has a place only for the keys in it`, () => {
      const table = buildTable(type);
      const endOfTable = atom("$end_of_table");
      insertAll(table, [
        tuple([a]),
        ...equalKeys().map(([key]) => tuple([key])),
      ]);

      for (const [key, equalKey] of equalKeys()) {
        assert.isTrue(table.hasPlace(key));
        assert.isFalse(table.hasPlace(equalKey));
      }

      assert.isFalse(table.hasPlace(endOfTable));

      table.insert(tuple([endOfTable]));
      table.delete(a);

      assert.isTrue(table.hasPlace(endOfTable));
      assert.isFalse(table.hasPlace(a));
    });
  }

  it("ordered_set has a place for every key but the atom that ends a walk", () => {
    const table = buildTable("ordered_set");
    const endOfTable = atom("$end_of_table");

    assert.isTrue(table.hasPlace(a));
    assert.isTrue(table.hasPlace(Type.bitstring("$end_of_table")));
    assert.isFalse(table.hasPlace(endOfTable));

    table.insert(tuple([endOfTable]));
    assert.isFalse(table.hasPlace(endOfTable));
  });

  for (const type of ALL_TYPES) {
    it(`${type} has every object in one slot`, () => {
      const table = buildTable(type);
      const objects = shuffledRange(2_000).map((i) => tuple([integer(i)]));
      insertAll(table, objects);

      const slots = Array.from({length: table.slotCount()}, (_item, i) =>
        table.slot(i),
      );

      assert.sameDeepMembers(slots.flat(), objects);

      if (type === "ordered_set") {
        assert.isAbove(table.chunks.length, 1);

        assert.deepStrictEqual(
          slots,
          objects.map((_object, i) => [tuple([integer(i)])]),
        );
      } else {
        assert.strictEqual(slots.length, 256);

        // A walk that deletes objects as it goes relies on the others staying in their slots.
        slots
          .slice(0, 128)
          .flat()
          .forEach((object) => {
            table.delete(table.keyOf(object));
          });

        slots.forEach((slot, i) => {
          assert.deepStrictEqual(table.slot(i), i < 128 ? [] : slot);
        });
      }
    });

    it(`${type} without objects has ${type === "ordered_set" ? "no" : "empty"} slots`, () => {
      const table = buildTable(type);

      if (type === "ordered_set") {
        assert.strictEqual(table.slotCount(), 0);
      } else {
        assert.strictEqual(table.slotCount(), 256);
        assert.deepStrictEqual(table.slot(0), []);
        assert.deepStrictEqual(table.slot(255), []);
      }
    });
  }

  for (const type of ["bag", "duplicate_bag"]) {
    it(`${type} keeps a key's place in a fixed table once its last object is deleted`, () => {
      const table = buildTable(type);
      insertAll(table, [tuple([a, b]), tuple([a, c])]);
      table.fix(ERTS.INIT_PID);

      table.deleteObject(tuple([a, b]));
      assert.deepStrictEqual(table.lookup(a), [tuple([a, c])]);

      table.deleteObject(tuple([a, c]));
      assert.isFalse(table.has(a));
      assert.isTrue(table.hasPlace(a));
    });
  }

  for (const type of ["bag", "duplicate_bag"]) {
    it(`${type} has the objects with a key in one slot, in insertion order`, () => {
      const table = buildTable(type);
      const objects = [tuple([a, c]), tuple([a, b]), tuple([a])];
      insertAll(table, objects);

      const slots = Array.from({length: table.slotCount()}, (_item, i) =>
        table.slot(i),
      ).filter((slot) => slot.length > 0);

      assert.deepStrictEqual(slots, [objects]);

      // The slot is a copy.
      slots[0].pop();
      assert.deepStrictEqual(table.lookup(a), objects);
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

    it("walks the keys of several chunks in the term order", () => {
      const table = buildNumbersTable(orders.shuffled);
      const keys = ascending.map((number) => integer(number));

      assert.isAbove(table.chunks.length, 1);
      assert.deepStrictEqual(table.first(), step(keys[0]));
      assert.deepStrictEqual(table.last(), step(keys.at(-1)));
      assert.deepStrictEqual(walkKeys(table, table.first(), "next"), keys);

      assert.deepStrictEqual(
        walkKeys(table, table.last(), "prev"),
        keys.slice().reverse(),
      );
    });

    it("walks on from a missing key", () => {
      const table = buildNumbersTable(ascending);
      const last = count - 1;

      // Between two keys, also between the chunks
      for (const number of ascending.slice(0, -1)) {
        const key = float(number + 0.5);

        assert.deepStrictEqual(table.next(key), step(integer(number + 1)));
        assert.deepStrictEqual(table.prev(key), step(integer(number)));
      }

      assert.deepStrictEqual(table.next(integer(-1)), step(integer(0)));
      assert.isNull(table.prev(integer(-1)));

      assert.isNull(table.next(integer(count)));
      assert.deepStrictEqual(table.prev(integer(count)), step(integer(last)));
    });

    it("walks on from a deleted key at a chunk's edge", () => {
      const table = buildNumbersTable(ascending);
      const edge = Type.integerToNumber(table.keyOf(table.chunks[1][0]));

      for (const number of [edge - 1, edge]) {
        table.delete(integer(number));
      }

      for (const number of [edge - 1, edge]) {
        assert.deepStrictEqual(
          table.next(integer(number)),
          step(integer(edge + 1)),
        );

        assert.deepStrictEqual(
          table.prev(integer(number)),
          step(integer(edge - 2)),
        );
      }
    });

    it("walks from 1.0 as from 1, and gives the stored key", () => {
      const table = buildTable("ordered_set");
      insertAll(table, [
        tuple([integer(0)]),
        tuple([integer(1)]),
        tuple([integer(2)]),
      ]);

      assert.deepStrictEqual(table.next(float(1.0)), step(integer(2)));
      assert.deepStrictEqual(table.prev(float(1.0)), step(integer(0)));
      assert.deepStrictEqual(table.next(float(0.0)), step(integer(1)));
      assert.deepStrictEqual(table.prev(float(2.0)), step(integer(1)));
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
