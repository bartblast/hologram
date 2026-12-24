"use strict";

import {
  assert,
  collectGarbage,
  defineRuntimeGlobals,
  resetNodeTable,
} from "../support/helpers.mjs";

import BinaryPatternRegistry from "../../../assets/js/erts/binary_pattern_registry.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const ref1 = Type.reference(
  ERTS.nodeTable.CLIENT_NODE,
  ERTS.nodeTable.clientCreation,
  [3, 2, 1],
);
const ref2 = Type.reference(
  ERTS.nodeTable.CLIENT_NODE,
  ERTS.nodeTable.clientCreation,
  [4, 3, 2],
);

describe("BinaryPatternRegistry", () => {
  beforeEach(() => {
    resetNodeTable();
  });

  it("clear()", () => {
    BinaryPatternRegistry.put(ref1, "pattern_dummy_1");
    BinaryPatternRegistry.put(ref2, "pattern_dummy_2");

    assert.equal(BinaryPatternRegistry.size, 2);

    BinaryPatternRegistry.clear();

    assert.equal(BinaryPatternRegistry.size, 0);
  });

  describe("get()", () => {
    it("returns pattern when it exists", () => {
      BinaryPatternRegistry.put(ref1, "pattern_dummy");
      const result = BinaryPatternRegistry.get(ref1);

      assert.equal(result, "pattern_dummy");
    });

    it("returns null when pattern doesn't exist", () => {
      const result = BinaryPatternRegistry.get(ref1);

      assert.isNull(result);
    });
  });

  describe("link()", () => {
    it("keeps the entry of an equal ref", async () => {
      const copy = Type.reference(ERTS.nodeTable.CLIENT_NODE, 0, [5, 2, 1]);

      (() => {
        const ref = Type.reference(ERTS.nodeTable.CLIENT_NODE, 0, [5, 2, 1]);
        BinaryPatternRegistry.put(ref, "pattern_dummy");
        BinaryPatternRegistry.link(copy, Type.encodeMapKey(copy));
      })();

      await collectGarbage();

      assert.equal(BinaryPatternRegistry.get(copy), "pattern_dummy");
    });
  });

  describe("put()", () => {
    it("stores multiple patterns with different references", () => {
      BinaryPatternRegistry.put(ref1, "pattern_dummy_1");
      BinaryPatternRegistry.put(ref2, "pattern_dummy_2");

      assert.equal(BinaryPatternRegistry.size, 2);

      assert.equal(BinaryPatternRegistry.get(ref1), "pattern_dummy_1");
      assert.equal(BinaryPatternRegistry.get(ref2), "pattern_dummy_2");
    });

    it("overwrites existing pattern for the same reference", () => {
      BinaryPatternRegistry.put(ref1, "pattern_dummy_1");
      BinaryPatternRegistry.put(ref1, "pattern_dummy_2");

      assert.equal(BinaryPatternRegistry.size, 1);

      assert.equal(BinaryPatternRegistry.get(ref1), "pattern_dummy_2");
    });
  });
});
