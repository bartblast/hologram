"use strict";

import {
  assert,
  collectGarbage,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import ERTS from "../../../assets/js/erts.mjs";
import RefTable from "../../../assets/js/erts/ref_table.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// Each call returns a new ref object, equal to the other ones with the same number.
function buildRef(number) {
  return Type.reference(ERTS.nodeTable.CLIENT_NODE, 0, [number, 2, 1]);
}

describe("RefTable", () => {
  let table;

  beforeEach(() => {
    table = new RefTable();
  });

  describe("clear()", () => {
    it("removes all entries", () => {
      table.put(buildRef(1), "a");
      table.put(buildRef(2), "b");

      table.clear();

      assert.equal(table.size, 0);
    });

    it("removes the entry of a ref that is still held", () => {
      const ref = buildRef(1);
      table.put(ref, "a");

      table.clear();

      assert.isNull(table.get(ref));
    });

    it("leaves the table usable", () => {
      const ref = buildRef(1);
      table.put(ref, "a");

      table.clear();
      table.put(ref, "b");

      assert.equal(table.get(ref), "b");
      assert.equal(table.size, 1);
    });
  });

  describe("delete()", () => {
    it("removes the entry", () => {
      const ref1 = buildRef(1);
      const ref2 = buildRef(2);
      table.put(ref1, "a");
      table.put(ref2, "b");

      table.delete(ref1);

      assert.isNull(table.get(ref1));
      assert.equal(table.get(ref2), "b");
      assert.equal(table.size, 1);
    });

    it("removes the entry for the linked copies of the ref", () => {
      const ref = buildRef(1);
      const copy = buildRef(1);
      table.put(ref, "a");
      table.link(copy);

      table.delete(ref);

      assert.isNull(table.get(copy));
    });

    it("removes the entry when given a copy that isn't linked", () => {
      const ref = buildRef(1);
      table.put(ref, "a");

      table.delete(buildRef(1));

      assert.isNull(table.get(ref));
      assert.equal(table.size, 0);
    });

    it("does nothing when there is no entry", () => {
      table.put(buildRef(1), "a");

      table.delete(buildRef(2));

      assert.equal(table.size, 1);
    });
  });

  describe("get()", () => {
    it("returns the value put under the ref", () => {
      const ref = buildRef(1);
      const value = {a: 1};
      table.put(ref, value);

      assert.strictEqual(table.get(ref), value);
    });

    it("returns the value put under an equal ref that is another object", () => {
      const ref = buildRef(1);
      const value = {a: 1};
      table.put(ref, value);

      assert.strictEqual(table.get(buildRef(1)), value);
    });

    it("returns values that can't be weakly held", () => {
      const ref1 = buildRef(1);
      const ref2 = buildRef(2);
      const symbol = Symbol.for("a");
      table.put(ref1, symbol);
      table.put(ref2, false);

      assert.strictEqual(table.get(ref1), symbol);
      assert.isFalse(table.get(ref2));
    });

    it("returns null when there is no entry", () => {
      table.put(buildRef(1), "a");

      assert.isNull(table.get(buildRef(2)));
    });
  });

  describe("has()", () => {
    it("returns true for the ref of an entry", () => {
      const ref = buildRef(1);
      table.put(ref, "a");

      assert.isTrue(table.has(ref));
    });

    it("returns true for an equal ref that is another object", () => {
      const ref = buildRef(1);
      table.put(ref, "a");

      assert.isTrue(table.has(buildRef(1)));
      assert.isTrue(table.has(ref));
    });

    it("returns true when the value is null", () => {
      const ref = buildRef(1);
      table.put(ref, null);

      assert.isTrue(table.has(ref));
    });

    it("returns false for an unknown ref", () => {
      assert.isFalse(table.has(buildRef(1)));
    });

    it("returns false after the entry is deleted", () => {
      const ref = buildRef(1);
      table.put(ref, "a");
      table.delete(ref);

      assert.isFalse(table.has(ref));
    });
  });

  describe("link()", () => {
    it("finds the entry by the given key", () => {
      const ref = buildRef(1);
      const copy = buildRef(1);
      table.put(ref, "a");

      table.link(copy, Type.encodeMapKey(ref));

      assert.equal(table.get(copy), "a");
    });

    it("does nothing when there is no entry", () => {
      const ref = buildRef(1);

      table.link(ref);

      assert.isNull(table.get(ref));
      assert.equal(table.size, 0);
    });
  });

  describe("put()", () => {
    it("keeps a separate entry for each ref", () => {
      const ref1 = buildRef(1);
      const ref2 = buildRef(2);

      table.put(ref1, "a");
      table.put(ref2, "b");

      assert.equal(table.get(ref1), "a");
      assert.equal(table.get(ref2), "b");
      assert.equal(table.size, 2);
    });

    it("overwrites the value for every copy of the ref", () => {
      const ref = buildRef(1);
      const linkedCopy = buildRef(1);
      const newCopy = buildRef(1);
      table.put(ref, "a");
      table.link(linkedCopy);

      table.put(newCopy, "b");

      assert.equal(table.get(ref), "b");
      assert.equal(table.get(linkedCopy), "b");
      assert.equal(table.get(newCopy), "b");
      assert.equal(table.size, 1);
    });

    it("adds an entry that every copy of the ref sees after a delete", () => {
      const ref = buildRef(1);
      const linkedCopy = buildRef(1);
      table.put(ref, "a");
      table.link(linkedCopy);
      table.delete(ref);

      const newCopy = buildRef(1);
      table.put(newCopy, "b");

      assert.equal(table.get(ref), "b");
      assert.equal(table.get(linkedCopy), "b");
      assert.equal(table.size, 1);
    });
  });

  describe("garbage collection", () => {
    it("keeps an entry while its ref is held", async () => {
      const ref = buildRef(1);
      const value = {a: 1};
      table.put(ref, value);

      await collectGarbage();

      assert.equal(table.size, 1);
      assert.strictEqual(table.get(ref), value);
    });

    it("keeps an entry while a linked copy of its ref is held", async () => {
      const copy = buildRef(1);

      (() => {
        const ref = buildRef(1);
        table.put(ref, "a");
        table.link(copy);
      })();

      await collectGarbage();

      assert.equal(table.size, 1);
      assert.equal(table.get(copy), "a");
    });

    it("keeps an entry while a copy that read it is held", async () => {
      const copy = buildRef(1);

      (() => {
        const ref = buildRef(1);
        table.put(ref, "a");
        table.get(copy);
      })();

      await collectGarbage();

      assert.equal(table.size, 1);
      assert.equal(table.get(copy), "a");
    });

    it("removes the entries whose refs are gone", async () => {
      const heldRef = buildRef(0);
      table.put(heldRef, "held");

      (() => {
        for (let i = 1; i <= 100; i++) {
          table.put(buildRef(i), {});
          table.link(buildRef(i));
        }
      })();

      assert.equal(table.size, 101);

      await collectGarbage();

      assert.equal(table.size, 1);
      assert.equal(table.get(heldRef), "held");
    });

    it("removes an entry whose value points back at its ref", async () => {
      (() => {
        const ref = buildRef(1);
        table.put(ref, {callback: () => ref});
      })();

      await collectGarbage();

      assert.equal(table.size, 0);
    });

    it("keeps an entry put again under the key of a deleted one", async () => {
      const ref = buildRef(1);

      (() => {
        const oldRef = buildRef(1);
        table.put(oldRef, "old");
        table.delete(oldRef);
      })();

      table.put(ref, "new");

      // Collects the old holder, whose cleanup runs with the new entry under its key.
      await collectGarbage();

      assert.equal(table.size, 1);
      assert.equal(table.get(buildRef(1)), "new");
      assert.equal(table.get(ref), "new");
    });
  });
});
