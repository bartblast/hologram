"use strict";

import {
  assert,
  collectGarbage,
  defineRuntimeGlobals,
  resetNodeTable,
} from "../support/helpers.mjs";

import ERTS from "../../../assets/js/erts.mjs";
import MatchSpecRegistry from "../../../assets/js/erts/match_spec_registry.mjs";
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

describe("MatchSpecRegistry", () => {
  beforeEach(() => {
    resetNodeTable();
  });

  it("clear()", () => {
    MatchSpecRegistry.put(ref1, "program_dummy_1");
    MatchSpecRegistry.put(ref2, "program_dummy_2");

    assert.equal(MatchSpecRegistry.size, 2);

    MatchSpecRegistry.clear();

    assert.equal(MatchSpecRegistry.size, 0);
  });

  describe("get()", () => {
    it("returns program when it exists", () => {
      MatchSpecRegistry.put(ref1, "program_dummy");
      const result = MatchSpecRegistry.get(ref1);

      assert.equal(result, "program_dummy");
    });

    it("returns null when program doesn't exist", () => {
      const result = MatchSpecRegistry.get(ref1);

      assert.isNull(result);
    });
  });

  describe("link()", () => {
    it("keeps the entry of an equal ref", async () => {
      const copy = Type.reference(ERTS.nodeTable.CLIENT_NODE, 0, [5, 2, 1]);

      (() => {
        const ref = Type.reference(ERTS.nodeTable.CLIENT_NODE, 0, [5, 2, 1]);
        MatchSpecRegistry.put(ref, "program_dummy");
        MatchSpecRegistry.link(copy, Type.encodeMapKey(copy));
      })();

      await collectGarbage();

      assert.equal(MatchSpecRegistry.get(copy), "program_dummy");
    });
  });

  describe("put()", () => {
    it("stores multiple programs with different references", () => {
      MatchSpecRegistry.put(ref1, "program_dummy_1");
      MatchSpecRegistry.put(ref2, "program_dummy_2");

      assert.equal(MatchSpecRegistry.size, 2);

      assert.equal(MatchSpecRegistry.get(ref1), "program_dummy_1");
      assert.equal(MatchSpecRegistry.get(ref2), "program_dummy_2");
    });

    it("overwrites existing program for the same reference", () => {
      MatchSpecRegistry.put(ref1, "program_dummy_1");
      MatchSpecRegistry.put(ref1, "program_dummy_2");

      assert.equal(MatchSpecRegistry.size, 1);

      assert.equal(MatchSpecRegistry.get(ref1), "program_dummy_2");
    });
  });
});
