"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import ERTS from "../../../assets/js/erts.mjs";
import EtsTable from "../../../assets/js/erts/ets_table.mjs";
import HashMap from "../../../assets/js/persistent_map/hash_map.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const atom = Type.atom;
const float = Type.float;
const integer = Type.integer;
const tuple = Type.tuple;

const a = atom("a");
const b = atom("b");
const c = atom("c");

const time1 = {
  monotonic: integer(1),
  timestamp: tuple([integer(0), integer(0), integer(1)]),
};
const time2 = {
  monotonic: integer(2),
  timestamp: tuple([integer(0), integer(0), integer(2)]),
};

const ALL_TYPES = ["set", "ordered_set", "bag", "duplicate_bag"];

function buildTable(type, keypos = 1, writeConcurrency = false) {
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
    writeConcurrency,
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

// The objects of a whole walk with first and next.
function walkObjects(table) {
  return walkKeys(table, table.first(), "next").flatMap((key) =>
    table.lookup(key),
  );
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
        table.fix(ERTS.INIT_PID, time1);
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
      table.fix(ERTS.INIT_PID, time1);

      table.deleteObject(tuple([a, b]));
      assert.deepStrictEqual(table.lookup(a), [tuple([a, c])]);

      table.deleteObject(tuple([a, c]));
      assert.isFalse(table.has(a));
      assert.isTrue(table.hasPlace(a));
    });
  }

  for (const type of ALL_TYPES) {
    describe(`${type} fixedAt`, () => {
      const otherPid = Type.pid(ERTS.INIT_PID.node, [0, 1, 0]);

      it("is the time of the first fixation", () => {
        const table = buildTable(type);
        assert.isNull(table.fixedAt);

        table.fix(ERTS.INIT_PID, time1);
        table.fix(ERTS.INIT_PID, time2);
        table.fix(otherPid, time2);
        assert.strictEqual(table.fixedAt, time1);

        table.unfix(ERTS.INIT_PID);
        assert.strictEqual(table.fixedAt, time1);
      });

      it("stays when the process that fixed first lets go and another one doesn't", () => {
        const table = buildTable(type);
        table.fix(ERTS.INIT_PID, time1);
        table.fix(otherPid, time2);

        table.unfix(ERTS.INIT_PID);
        assert.strictEqual(table.fixedAt, time1);
      });

      it("goes with the last fixation", () => {
        const table = buildTable(type);

        table.fix(ERTS.INIT_PID, time1);
        table.unfix(ERTS.INIT_PID);
        assert.isNull(table.fixedAt);

        table.fix(ERTS.INIT_PID, time2);
        assert.strictEqual(table.fixedAt, time2);

        table.releaseFixations(ERTS.INIT_PID);
        assert.isNull(table.fixedAt);
      });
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

  for (const type of ALL_TYPES) {
    describe(`${type} size`, () => {
      it("counts inserted objects", () => {
        const table = buildTable(type);
        assert.strictEqual(table.size, 0);

        table.insert(tuple([a]));
        assert.strictEqual(table.size, 1);

        table.insert(tuple([b]));
        assert.strictEqual(table.size, 2);
      });

      it("after inserts with a stored key", () => {
        const table = buildTable(type);
        const isBag = type.endsWith("bag");
        table.insert(tuple([a, b]));

        table.insert(tuple([a, c]));
        assert.strictEqual(table.size, isBag ? 2 : 1);

        table.insert(tuple([a, b]));
        assert.strictEqual(
          table.size,
          {bag: 2, duplicate_bag: 3, ordered_set: 1, set: 1}[type],
        );
      });

      it("after inserts with keys that are == but not =:=", () => {
        const table = buildTable(type);
        insertAll(table, [tuple([integer(1)]), tuple([float(1.0)])]);

        assert.strictEqual(table.size, type === "ordered_set" ? 1 : 2);
      });

      it("after a deleted key", () => {
        for (const isFixed of [false, true]) {
          const table = buildTable(type);
          insertAll(table, [tuple([a, b]), tuple([a, c]), tuple([b])]);

          if (isFixed) {
            table.fix(ERTS.INIT_PID, time1);
          }

          table.delete(c);
          assert.strictEqual(table.size, type.endsWith("bag") ? 3 : 2);

          table.delete(a);
          assert.strictEqual(table.size, 1);

          table.delete(a);
          assert.strictEqual(table.size, 1);

          table.delete(b);
          assert.strictEqual(table.size, 0);
        }
      });

      it("after a deleted object", () => {
        const table = buildTable(type);
        insertAll(table, [tuple([a, b]), tuple([b])]);

        table.deleteObject(tuple([a, c]));
        assert.strictEqual(table.size, 2);

        table.deleteObject(tuple([a, b]));
        assert.strictEqual(table.size, 1);
      });

      it("matches the stored objects of a large table", () => {
        const table = buildTable(type);
        const numbers = shuffledRange(2_000);
        insertAll(
          table,
          numbers.map((number) => tuple([integer(number)])),
        );
        assert.strictEqual(table.size, 2_000);

        for (const number of numbers.slice(0, 1_500)) {
          table.delete(integer(number));
        }

        assert.strictEqual(table.size, 500);
      });
    });

    describe(`${type} memorySize()`, () => {
      it("is 0 for an empty table", () => {
        assert.strictEqual(buildTable(type).memorySize(), 0);
      });

      it("counts an object and what the table takes for it", () => {
        const table = buildTable(type);
        table.insert(tuple([a, float(1.5)]));

        const entrySize = {
          bag: 56 + 28,
          duplicate_bag: 56 + 28,
          ordered_set: 8,
          set: 56,
        }[type];

        assert.strictEqual(table.memorySize(), 24 + 2 * 4 + 32 + entrySize);
      });

      it("grows with objects and drops back", () => {
        const table = buildTable(type);
        table.insert(tuple([a, float(1.5)]));
        const size1 = table.memorySize();

        table.insert(tuple([b, float(2.5)]));
        const size2 = table.memorySize();
        assert.strictEqual(size2, 2 * size1);

        table.delete(b);
        assert.strictEqual(table.memorySize(), size1);

        table.delete(a);
        assert.strictEqual(table.memorySize(), 0);
      });
    });
  }

  for (const type of ["bag", "duplicate_bag"]) {
    it(`${type} size after one of a key's objects was deleted`, () => {
      const table = buildTable(type);
      insertAll(table, [tuple([a, b]), tuple([a, c]), tuple([a, b])]);
      table.deleteObject(tuple([a, b]));

      assert.strictEqual(table.size, 1);
    });

    it(`${type} memorySize() counts the grown array of a key's objects`, () => {
      const table = buildTable(type);
      insertAll(table, [tuple([a, a]), tuple([a, b]), tuple([a, c])]);

      assert.strictEqual(
        table.memorySize(),
        3 * (24 + 2 * 4) + 56 + 28 + 20 + 2 * 5,
      );

      table.deleteObject(tuple([a, b]));
      table.deleteObject(tuple([a, c]));

      assert.strictEqual(table.memorySize(), 24 + 2 * 4 + 56 + 28);
    });
  }

  for (const type of ["set", "bag", "duplicate_bag"]) {
    it(`${type} memorySize() counts the deleted keys of a fixed table`, () => {
      const table = buildTable(type);
      const key = float(1.5);
      table.insert(tuple([key]));
      const size = table.memorySize();

      table.fix(ERTS.INIT_PID, time1);
      table.delete(key);
      assert.strictEqual(table.memorySize(), 32 + 56);

      // The fixed table still keeps the deleted key.
      table.insert(tuple([key]));
      assert.strictEqual(table.memorySize(), size + 56);

      table.delete(key);
      table.unfix(ERTS.INIT_PID);
      assert.strictEqual(table.memorySize(), 0);
    });

    it(`${type} memorySize() counts the first key when its object is replaced or deleted`, () => {
      const table = buildTable(type);
      const object = tuple([float(1.5), b]);
      table.insert(object);
      const size = table.memorySize();

      table.insert(tuple([float(1.5), c]));
      table.deleteObject(object);

      assert.deepStrictEqual(table.lookup(float(1.5)), [
        tuple([float(1.5), c]),
      ]);
      assert.strictEqual(table.memorySize(), size + 32);
    });

    it(`${type} memorySize() counts a large integer key once`, () => {
      const table = buildTable(type);
      table.insert(tuple([a]));
      const size = table.memorySize();

      table.insert(tuple([integer(2n ** 63n)]));
      assert.strictEqual(table.memorySize(), 2 * size + 16);
    });

    describe(`${type} stats()`, () => {
      it("empty table", () => {
        assert.deepStrictEqual(buildTable(type).stats(), {
          average: 0,
          standardDeviation: 0,
          expectedStandardDeviation: 0,
          min: 0,
          max: 0,
          keptCount: 0,
          lockCount: 1,
        });
      });

      it("one object", () => {
        const table = buildTable(type);
        table.insert(tuple([a]));

        assert.deepStrictEqual(table.stats(), {
          average: 1 / 256,
          standardDeviation: Math.fround(Math.sqrt(255) / 256),
          expectedStandardDeviation: Math.fround(Math.sqrt(255) / 256),
          min: 0,
          max: 1,
          keptCount: 0,
          lockCount: 1,
        });
      });

      it("many objects", () => {
        const table = buildTable(type);
        insertAll(
          table,
          shuffledRange(5_000).map((number) => tuple([integer(number)])),
        );

        const lengths = Array.from(
          {length: 256},
          (_item, i) => table.slot(i).length,
        );

        const average = 5_000 / 256;

        const variance =
          lengths.reduce((sum, length) => sum + (length - average) ** 2, 0) /
          256;

        const stats = table.stats();

        assert.strictEqual(stats.average, average);
        assert.approximately(
          stats.standardDeviation,
          Math.sqrt(variance),
          1e-5,
        );
        assert.approximately(
          stats.expectedStandardDeviation,
          Math.sqrt((average * 255) / 256),
          1e-5,
        );
        assert.strictEqual(stats.min, Math.min(...lengths));
        assert.strictEqual(stats.max, Math.max(...lengths));
      });

      it("more objects than a 32-bit float can count", () => {
        const table = buildTable(type);

        // Stands in for 2^24 + 3 objects, which are too many to insert here.
        table.size = 2 ** 24 + 3;
        table.slot = (index) => new Array(index < 3 ? 65_537 : 65_536);

        const stats = table.stats();

        assert.strictEqual(stats.average, Math.fround((2 ** 24 + 3) / 256));
        assert.approximately(stats.standardDeviation, 0.107617, 1e-6);
      });

      it("deleted keys of a fixed table", () => {
        const table = buildTable(type);
        insertAll(table, [tuple([a]), tuple([b]), tuple([c])]);

        table.delete(c);
        table.fix(ERTS.INIT_PID, time1);
        assert.strictEqual(table.stats().keptCount, 0);

        table.delete(a);
        table.delete(b);
        assert.strictEqual(table.stats().keptCount, 2);
        assert.strictEqual(table.stats().max, 0);

        table.insert(tuple([a]));
        assert.strictEqual(table.stats().keptCount, 1);
        assert.strictEqual(table.stats().max, 1);

        table.unfix(ERTS.INIT_PID);
        assert.strictEqual(table.stats().keptCount, 0);
      });

      it("locks", () => {
        for (const [writeConcurrency, lockCount] of [
          [false, 1],
          [true, 64],
          ["auto", 64],
          [128, 128],
        ]) {
          const table = buildTable(type, 1, writeConcurrency);
          assert.strictEqual(table.stats().lockCount, lockCount);
        }
      });
    });
  }

  for (const type of ["bag", "duplicate_bag"]) {
    it(`${type} stats() counts every object of a key`, () => {
      const table = buildTable(type);
      insertAll(table, [tuple([a, a]), tuple([a, b]), tuple([a, c])]);
      const stats = table.stats();

      assert.strictEqual(stats.average, 3 / 256);
      assert.strictEqual(stats.min, 0);
      assert.strictEqual(stats.max, 3);
    });
  }

  for (const type of ALL_TYPES) {
    describe(`${type} allObjects()`, () => {
      it("empty table", () => {
        assert.deepStrictEqual(buildTable(type).allObjects(), []);
      });

      it("gives every object, in the order of a walk", () => {
        const count = 2 * EtsTable.MAX_CHUNK_SIZE;
        const table = buildTable(type);
        const objects = shuffledRange(count).map((number) =>
          tuple([integer(number), a]),
        );
        insertAll(table, objects);

        const result = table.allObjects();

        assert.strictEqual(result.length, count);
        assert.deepStrictEqual(result, walkObjects(table));
      });

      it("returns an array that later changes to the table and to it don't affect", () => {
        const table = buildTable(type);
        table.insert(tuple([a, integer(1)]));

        const result = table.allObjects();
        insertAll(table, [tuple([a, integer(2)]), tuple([b])]);
        assert.deepStrictEqual(result, [tuple([a, integer(1)])]);

        const expected = table.allObjects();
        table.allObjects().push(tuple([c]));
        assert.deepStrictEqual(table.allObjects(), expected);
      });
    });

    describe(`${type} deleteAllObjects()`, () => {
      it("empty table", () => {
        const table = buildTable(type);
        table.deleteAllObjects();

        assert.strictEqual(table.size, 0);
        assert.deepStrictEqual(table.allObjects(), []);
      });

      it("deletes every object", () => {
        const table = buildTable(type);
        const numbers = shuffledRange(2 * EtsTable.MAX_CHUNK_SIZE);
        insertAll(
          table,
          numbers.flatMap((number) => [
            tuple([integer(number), a]),
            tuple([integer(number), b]),
          ]),
        );

        table.deleteAllObjects();

        assert.strictEqual(table.size, 0);
        assert.deepStrictEqual(table.allObjects(), []);
        assert.isNull(table.first());
        assert.isFalse(table.has(integer(0)));
      });

      it("takes objects again", () => {
        const table = buildTable(type);
        insertAll(table, [tuple([a, integer(1)]), tuple([b])]);
        table.deleteAllObjects();
        table.insert(tuple([a, integer(2)]));

        assert.strictEqual(table.size, 1);
        assert.deepStrictEqual(table.allObjects(), [tuple([a, integer(2)])]);
      });

      it("keeps no deleted keys if the table isn't fixed", () => {
        const table = buildTable(type);
        table.insert(tuple([a]));
        table.deleteAllObjects();

        assert.isNull(table.deletedKeys);
      });

      it("keeps the fixations and the places of all keys of a fixed table", () => {
        const table = buildTable(type);
        insertAll(table, [
          tuple([a, b]),
          tuple([a, c]),
          tuple([b]),
          tuple([c]),
        ]);
        table.fix(ERTS.INIT_PID, time1);
        table.delete(c);
        table.deleteAllObjects();

        assert.strictEqual(table.fixations.get(ERTS.INIT_PID), 1);
        assert.strictEqual(table.fixedAt, time1);

        for (const key of [a, b, c]) {
          assert.isFalse(table.has(key));
          assert.isTrue(table.hasPlace(key));
          assert.isNull(table.next(key));
        }

        if (type === "ordered_set") {
          assert.isNull(table.deletedKeys);
        } else {
          assert.sameDeepMembers(HashMap.entries(table.deletedKeys), [
            [a, true],
            [b, true],
            [c, true],
          ]);
        }
      });
    });

    describe(`${type} deleteObjects()`, () => {
      it("no objects", () => {
        const table = buildTable(type);
        table.insert(tuple([a]));
        table.deleteObjects([]);

        assert.strictEqual(table.size, 1);
        assert.deepStrictEqual(table.allObjects(), [tuple([a])]);
      });

      it("deletes the given objects and keeps the others", () => {
        const table = buildTable(type, 2);
        const objects = shuffledRange(2 * EtsTable.MAX_CHUNK_SIZE).map(
          (number) => tuple([a, integer(number)]),
        );
        insertAll(table, objects);

        const isDeleted = (object) =>
          Type.integerToNumber(table.keyOf(object)) % 3 === 0;

        const left = objects.filter((object) => !isDeleted(object));
        table.deleteObjects(objects.filter(isDeleted));

        assert.strictEqual(table.size, left.length);
        assert.sameDeepMembers(table.allObjects(), left);
        assert.isFalse(table.has(integer(0)));
        assert.isTrue(table.has(integer(1)));
      });

      it("deletes every object", () => {
        const table = buildTable(type);
        insertAll(table, [tuple([a, b]), tuple([a, c]), tuple([b])]);
        table.deleteObjects(table.allObjects());

        assert.strictEqual(table.size, 0);
        assert.deepStrictEqual(table.allObjects(), []);
        assert.isNull(table.first());
      });

      it("keeps no deleted keys if the table isn't fixed", () => {
        const table = buildTable(type);
        table.insert(tuple([a]));
        table.deleteObjects(table.allObjects());

        assert.isNull(table.deletedKeys);
      });

      it("keeps the place of a deleted key of a fixed table", () => {
        const table = buildTable(type);
        insertAll(table, [tuple([a]), tuple([b])]);
        table.fix(ERTS.INIT_PID, time1);
        table.deleteObjects(table.lookup(a));

        assert.isFalse(table.has(a));
        assert.isTrue(table.hasPlace(a));

        if (type === "ordered_set") {
          assert.isNull(table.deletedKeys);
        } else {
          assert.deepStrictEqual(HashMap.entries(table.deletedKeys), [
            [a, true],
          ]);
        }
      });
    });

    describe(`${type} lookupAll()`, () => {
      function buildAtomsTable() {
        const table = buildTable(type, 2);
        insertAll(table, [tuple([integer(1), a]), tuple([integer(2), b])]);

        return table;
      }

      it("no keys", () => {
        assert.deepStrictEqual(buildAtomsTable().lookupAll([]), []);
      });

      it("missing keys", () => {
        const table = buildAtomsTable();

        assert.deepStrictEqual(table.lookupAll([c]), []);
        assert.deepStrictEqual(table.lookupAll([c, b]), [
          tuple([integer(2), b]),
        ]);
        assert.deepStrictEqual(buildTable(type).lookupAll([a, b]), []);
      });

      it("repeated keys", () => {
        assert.deepStrictEqual(buildAtomsTable().lookupAll([a, b, a, b, b]), [
          tuple([integer(1), a]),
          tuple([integer(2), b]),
        ]);
      });

      it("doesn't change the given array", () => {
        const keys = [b, a, b];
        buildAtomsTable().lookupAll(keys);

        assert.deepStrictEqual(keys, [b, a, b]);
      });
    });
  }

  for (const type of ["set", "bag", "duplicate_bag"]) {
    it(`${type} lookupAll() goes in the order of the keys and tells 1 from 1.0`, () => {
      const table = buildTable(type);
      const object1 = tuple([integer(1), a]);
      const object2 = tuple([float(1.0), b]);
      const object3 = tuple([integer(0), c]);
      insertAll(table, [object1, object2, object3]);

      assert.deepStrictEqual(
        table.lookupAll([float(1.0), integer(1), float(0.0), integer(0)]),
        [object2, object1, object3],
      );
    });
  }

  for (const type of ["bag", "duplicate_bag"]) {
    it(`${type} allObjects() and lookupAll() give all objects of a key`, () => {
      const table = buildTable(type);
      const aObjects = [tuple([a, c]), tuple([a, b]), tuple([a])];
      const bObjects = [tuple([b, c]), tuple([b, a])];
      insertAll(table, [...aObjects, ...bObjects]);

      const objects = table.allObjects();

      assert.sameDeepMembers(objects, [...aObjects, ...bObjects]);
      assert.deepStrictEqual(objects, walkObjects(table));

      assert.deepStrictEqual(table.lookupAll([b, a, b]), [
        ...bObjects,
        ...aObjects,
      ]);
    });
  }

  for (const type of ["bag", "duplicate_bag"]) {
    describe(`${type} deleteObjects() with several objects of a key`, () => {
      const [object1, object2, object3] = [c, a, b].map((term) =>
        tuple([a, term]),
      );
      const other = tuple([b, a]);

      it("keeps the key's other objects in their order", () => {
        const table = buildTable(type);
        insertAll(table, [object1, object2, object3, other]);
        table.deleteObjects([object2]);

        assert.strictEqual(table.size, 3);
        assert.deepStrictEqual(table.lookup(a), [object1, object3]);
        assert.deepStrictEqual(table.lookup(b), [other]);
      });

      it("deletes objects of several keys", () => {
        const table = buildTable(type);
        insertAll(table, [object1, object2, object3, other]);
        table.deleteObjects([object3, other, object1]);

        assert.strictEqual(table.size, 1);
        assert.deepStrictEqual(table.allObjects(), [object2]);
        assert.isFalse(table.has(b));
      });

      it("a partly deleted key of a fixed table isn't among the deleted ones", () => {
        const table = buildTable(type);
        insertAll(table, [object1, object2, other]);
        table.fix(ERTS.INIT_PID, time1);
        table.deleteObjects([object1, other]);

        assert.deepStrictEqual(HashMap.entries(table.deletedKeys), [[b, true]]);
      });
    });
  }

  it("duplicate_bag deleteObjects() deletes a JS object from all its places", () => {
    const object = tuple([a, b]);
    const other = tuple([a, c]);

    const table = buildTable("duplicate_bag");
    insertAll(table, [object, other, object]);
    table.deleteObjects([object, object]);

    assert.strictEqual(table.size, 1);
    assert.deepStrictEqual(table.allObjects(), [other]);
  });

  it("set tells 1 from 1.0 in deleteObjects()", () => {
    const table = buildTable("set");
    insertAll(table, [tuple([integer(1)]), tuple([float(1.0)])]);
    table.deleteObjects(table.lookup(integer(1)));

    assert.deepStrictEqual(table.allObjects(), [tuple([float(1.0)])]);
  });

  for (const type of ["set", "ordered_set", "duplicate_bag"]) {
    describe(`${type} replaceObjects()`, () => {
      it("no objects", () => {
        const table = buildTable(type);
        table.insert(tuple([a]));
        table.replaceObjects(new Map());

        assert.strictEqual(table.size, 1);
        assert.deepStrictEqual(table.allObjects(), [tuple([a])]);
      });

      it("replaces the given objects in their places and keeps the others", () => {
        const table = buildTable(type, 2);
        insertAll(
          table,
          shuffledRange(2 * EtsTable.MAX_CHUNK_SIZE).map((number) =>
            tuple([a, integer(number)]),
          ),
        );

        const stored = table.allObjects();
        const isReplaced = (_object, i) => i % 3 === 0;
        const replacementOf = (object) => tuple([b, table.keyOf(object), c]);

        table.replaceObjects(
          new Map(
            stored
              .filter(isReplaced)
              .map((object) => [object, replacementOf(object)]),
          ),
        );

        assert.strictEqual(table.size, stored.length);
        assert.deepStrictEqual(
          table.allObjects(),
          stored.map((object, i) =>
            isReplaced(object, i) ? replacementOf(object) : object,
          ),
        );
      });

      it("adds no deleted keys to a fixed table", () => {
        const table = buildTable(type);
        const object = tuple([a, b]);
        insertAll(table, [object, tuple([b])]);
        table.fix(ERTS.INIT_PID, time1);
        const nextStep = table.next(a);
        table.replaceObjects(new Map([[object, tuple([a, c])]]));

        assert.deepStrictEqual(table.lookup(a), [tuple([a, c])]);
        assert.deepStrictEqual(table.next(a), nextStep);

        if (type === "ordered_set") {
          assert.isNull(table.deletedKeys);
        } else {
          assert.deepStrictEqual(HashMap.entries(table.deletedKeys), []);
        }
      });
    });
  }

  it("ordered_set replaceObjects() keeps the chunks", () => {
    const table = buildTable("ordered_set");
    insertAll(
      table,
      shuffledRange(3 * EtsTable.MAX_CHUNK_SIZE).map((number) =>
        tuple([integer(number)]),
      ),
    );

    const lengths = table.chunks.map((chunk) => chunk.length);

    const replacements = new Map(
      table
        .allObjects()
        .map((object) => [object, tuple([table.keyOf(object), a])]),
    );

    table.replaceObjects(replacements);

    assert.isAbove(lengths.length, 1);
    assert.deepStrictEqual(
      table.chunks.map((chunk) => chunk.length),
      lengths,
    );
    assert.deepStrictEqual(table.allObjects(), [...replacements.values()]);
  });

  it("duplicate_bag replaceObjects() replaces several objects of a key, and a JS object in all its places", () => {
    const object1 = tuple([a, b]);
    const object2 = tuple([a, c]);
    const object3 = tuple([a, a]);
    const replacement1 = tuple([a, integer(1)]);
    const replacement2 = tuple([a, integer(2)]);

    const table = buildTable("duplicate_bag");
    insertAll(table, [object1, object2, object3, object1]);

    table.replaceObjects(
      new Map([
        [object2, replacement2],
        [object1, replacement1],
      ]),
    );

    assert.strictEqual(table.size, 4);
    assert.deepStrictEqual(table.lookup(a), [
      replacement1,
      replacement2,
      object3,
      replacement1,
    ]);
  });

  it("duplicate_bag allObjects() and lookupAll() give each copy of an object", () => {
    const table = buildTable("duplicate_bag");
    const copies = [tuple([a, b]), tuple([a, b]), tuple([a, b])];
    insertAll(table, copies);

    assert.deepStrictEqual(table.allObjects(), copies);
    assert.deepStrictEqual(table.lookupAll([a]), copies);
  });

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

    it("gives all objects of several chunks in key order", () => {
      const table = buildNumbersTable(orders.shuffled);

      assert.isAbove(table.chunks.length, 1);
      assert.deepStrictEqual(
        table.allObjects(),
        ascending.map((number) => tuple([integer(number)])),
      );
    });

    it("deletes the objects of a whole chunk", () => {
      const table = buildNumbersTable(ascending);
      const chunkCount = table.chunks.length;
      const chunk = table.chunks[1].slice();
      const first = Type.integerToNumber(table.keyOf(chunk[0]));
      table.deleteObjects(chunk);

      const left = ascending.filter(
        (number) => number < first || number >= first + chunk.length,
      );

      assert.strictEqual(table.chunks.length, chunkCount - 1);
      assert.strictEqual(table.size, left.length);
      assertChunks(table, left);
    });

    describe("objectsBefore() and objectsFrom()", () => {
      // The first numbers of the second and the third chunk.
      const [edge1, edge2] = buildNumbersTable(ascending)
        .chunks.slice(1, 3)
        .map(([object]) => Type.integerToNumber(Type.tupleGet(object, 0)));

      function isBelow(number) {
        return (key) => Interpreter.compareTerms(key, float(number)) < 0;
      }

      // Checks both walks from the given place, which splits the numbers at the given index.
      function assertWalks(number, index) {
        const table = buildNumbersTable(ascending);
        const objects = ascending.map((other) => tuple([integer(other)]));

        assert.deepStrictEqual(
          [...table.objectsBefore(isBelow(number))],
          objects.slice(0, index).reverse(),
        );

        assert.deepStrictEqual(
          [...table.objectsFrom(isBelow(number))],
          objects.slice(index),
        );
      }

      it("empty table", () => {
        const table = buildTable("ordered_set");

        assert.deepStrictEqual([...table.objectsBefore(isBelow(0))], []);
        assert.deepStrictEqual([...table.objectsFrom(isBelow(0))], []);
      });

      it("at the start", () => {
        assertWalks(-1, 0);
        assertWalks(0, 0);
        assertWalks(0.5, 1);
      });

      it("in the middle", () => {
        assertWalks(3, 3);
        assertWalks(edge1 + 2.5, edge1 + 3);
      });

      it("at a chunk's edge", () => {
        for (const edge of [edge1, edge2]) {
          assertWalks(edge - 1, edge - 1);
          assertWalks(edge - 0.5, edge);
          assertWalks(edge, edge);
          assertWalks(edge + 0.5, edge + 1);
        }
      });

      it("at the end", () => {
        assertWalks(count - 1, count - 1);
        assertWalks(count - 0.5, count);
        assertWalks(count, count);
      });

      it("search for the start once", () => {
        const table = buildNumbersTable(ascending);

        for (const name of ["objectsBefore", "objectsFrom"]) {
          let callCount = 0;

          const walk = table[name]((key) => {
            ++callCount;
            return isBelow(edge1)(key);
          });

          walk.next();
          const searchCallCount = callCount;
          assert.isBelow(searchCallCount, 25);

          assert.isAbove([...walk].length, 1);
          assert.strictEqual(callCount, searchCallCount);
        }
      });
    });

    describe("objectsInRange()", () => {
      // The objects with keys from low to high, both included.
      function rangeOf(table, low, high) {
        return table.objectsInRange(
          (key) => Interpreter.compareTerms(key, float(low)) < 0,
          (key) => Interpreter.compareTerms(key, float(high)) > 0,
        );
      }

      function assertRange(low, high, numbers) {
        assert.deepStrictEqual(
          rangeOf(buildNumbersTable(ascending), low, high),
          numbers.map((number) => tuple([integer(number)])),
        );
      }

      // The first numbers of the second and the third chunk.
      const [edge1, edge2] = buildNumbersTable(ascending)
        .chunks.slice(1, 3)
        .map(([object]) => Type.integerToNumber(Type.tupleGet(object, 0)));

      it("empty table", () => {
        assert.deepStrictEqual(rangeOf(buildTable("ordered_set"), 0, 1), []);
      });

      it("everything", () => {
        assertRange(0, count - 1, ascending);
        assertRange(-1, count, ascending);
      });

      it("nothing", () => {
        assertRange(-2, -1, []);
        assertRange(count, count + 1, []);
        assertRange(1.2, 1.8, []);
        assertRange(edge1 - 0.8, edge1 - 0.2, []);
      });

      it("one object", () => {
        for (const number of [0, 1, edge1 - 1, edge1, count - 1]) {
          assertRange(number, number, [number]);
        }
      });

      it("inside one chunk", () => {
        assertRange(1, 3, [1, 2, 3]);
        assertRange(edge1 + 0.5, edge1 + 2.5, [edge1 + 1, edge1 + 2]);
      });

      it("over several chunks", () => {
        assertRange(1, edge1, ascending.slice(1, edge1 + 1));
        assertRange(1, edge2 + 1, ascending.slice(1, edge2 + 2));
      });

      it("starting or ending at a chunk's edge", () => {
        assertRange(1, edge1 - 1, ascending.slice(1, edge1));
        assertRange(edge1, edge2 - 1, ascending.slice(edge1, edge2));
        assertRange(edge1, count - 1, ascending.slice(edge1));
      });

      it("a start after the end", () => {
        assertRange(3, 1, []);
        assertRange(edge1 + 1, edge1 - 2, []);
        assertRange(edge2 + 1, 1, []);
        assertRange(count, -1, []);
      });

      it("doesn't go through all keys", () => {
        const table = buildNumbersTable(ascending);
        let callCount = 0;

        const isBelow = (key) => {
          ++callCount;
          return Interpreter.compareTerms(key, integer(edge1)) < 0;
        };

        const isAbove = (key) => {
          ++callCount;
          return Interpreter.compareTerms(key, integer(edge1)) > 0;
        };

        assert.strictEqual(table.objectsInRange(isBelow, isAbove).length, 1);
        assert.isBelow(callCount, 50);
      });

      it("returns an array that later changes to the table and to it don't affect", () => {
        const table = buildNumbersTable([0, 1, 2]);
        const expected = [tuple([integer(0)]), tuple([integer(1)])];

        const result = rangeOf(table, 0, 1);
        table.delete(integer(0));
        table.insert(tuple([float(0.5)]));
        assert.deepStrictEqual(result, expected);

        rangeOf(table, 0, 1).push(tuple([c]));
        assert.strictEqual(rangeOf(table, 0, 1).length, 2);
      });
    });

    it("looks up many keys in key order, with 1.0 the same key as 1", () => {
      const table = buildNumbersTable(ascending);
      const keys = [
        integer(count - 1),
        float(1.0),
        integer(2),
        integer(1),
        float(0.5),
        integer(0),
        float(1.0),
      ];

      assert.deepStrictEqual(
        table.lookupAll(keys),
        [0, 1, 2, count - 1].map((number) => tuple([integer(number)])),
      );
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
