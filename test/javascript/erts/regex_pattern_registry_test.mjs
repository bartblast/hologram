"use strict";

import {
  assert,
  collectGarbage,
  defineRuntimeGlobals,
  resetNodeTable,
} from "../support/helpers.mjs";

import ERTS from "../../../assets/js/erts.mjs";
import RegexPatternRegistry from "../../../assets/js/erts/regex_pattern_registry.mjs";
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

// Stores as many imports as the cache keeps, under "key_1", "key_2" and so on.
const fillImports = () => {
  for (let i = 1; i <= RegexPatternRegistry.MAX_IMPORTS; i++) {
    RegexPatternRegistry.putImport(`key_${i}`, `imported_${i}`);
  }
};

describe("RegexPatternRegistry", () => {
  beforeEach(() => {
    resetNodeTable();
  });

  it("clear()", () => {
    RegexPatternRegistry.put(ref1, "pattern_dummy_1");
    RegexPatternRegistry.put(ref2, "pattern_dummy_2");
    RegexPatternRegistry.putImport("key_dummy", "imported_dummy");

    assert.equal(RegexPatternRegistry.size, 2);
    assert.equal(RegexPatternRegistry.imports.size, 1);

    RegexPatternRegistry.clear();

    assert.equal(RegexPatternRegistry.size, 0);
    assert.equal(RegexPatternRegistry.imports.size, 0);
  });

  describe("get()", () => {
    it("returns pattern when it exists", () => {
      RegexPatternRegistry.put(ref1, "pattern_dummy");
      const result = RegexPatternRegistry.get(ref1);

      assert.equal(result, "pattern_dummy");
    });

    it("returns null when pattern doesn't exist", () => {
      const result = RegexPatternRegistry.get(ref1);

      assert.isNull(result);
    });
  });

  describe("get(), pattern put in its parsed form", () => {
    it("builds the pattern once, on the first call", () => {
      let buildCount = 0;

      RegexPatternRegistry.putUnbuilt(
        ref1,
        () => {
          buildCount++;
          return "pattern_dummy";
        },
        "ab",
      );

      assert.equal(buildCount, 0);

      assert.equal(RegexPatternRegistry.get(ref1), "pattern_dummy");
      assert.equal(RegexPatternRegistry.get(ref1), "pattern_dummy");

      assert.equal(buildCount, 1);
    });

    it("builds the pattern on the next call when the first one raised", () => {
      let buildCount = 0;

      RegexPatternRegistry.putUnbuilt(
        ref1,
        () => {
          buildCount++;

          if (buildCount === 1) throw new Error("my message");

          return "pattern_dummy";
        },
        "ab",
      );

      assert.throw(() => RegexPatternRegistry.get(ref1), Error, "my message");
      assert.equal(RegexPatternRegistry.get(ref1), "pattern_dummy");
    });
  });

  describe("getImport()", () => {
    it("returns what was stored under the key", () => {
      RegexPatternRegistry.putImport("key_dummy", "imported_dummy");
      const result = RegexPatternRegistry.getImport("key_dummy");

      assert.equal(result, "imported_dummy");
    });

    it("returns null when nothing was stored under the key", () => {
      const result = RegexPatternRegistry.getImport("key_dummy");

      assert.isNull(result);
    });

    it("counts as a use of the import", () => {
      fillImports();

      RegexPatternRegistry.getImport("key_1");
      RegexPatternRegistry.putImport("key_new", "imported_new");

      assert.equal(RegexPatternRegistry.getImport("key_1"), "imported_1");
      assert.isNull(RegexPatternRegistry.getImport("key_2"));
    });
  });

  describe("importKey()", () => {
    const source = Type.bitstring("ab");

    it("is the same for equal sources and options", () => {
      const key1 = RegexPatternRegistry.importKey(
        Type.bitstring("ab"),
        Type.list([Type.atom("caseless")]),
      );

      const key2 = RegexPatternRegistry.importKey(
        Type.bitstring("ab"),
        Type.list([Type.atom("caseless")]),
      );

      assert.equal(key1, key2);
    });

    it("differs for different sources", () => {
      const key1 = RegexPatternRegistry.importKey(source, Type.list());

      const key2 = RegexPatternRegistry.importKey(
        Type.bitstring("ac"),
        Type.list(),
      );

      assert.notEqual(key1, key2);
    });

    it("differs for different options", () => {
      const key1 = RegexPatternRegistry.importKey(source, Type.list());

      const key2 = RegexPatternRegistry.importKey(
        source,
        Type.list([Type.atom("caseless")]),
      );

      assert.notEqual(key1, key2);
    });
  });

  describe("has()", () => {
    it("returns true for a known ref", () => {
      RegexPatternRegistry.put(ref1, "pattern_dummy");

      assert.isTrue(RegexPatternRegistry.has(ref1));
    });

    it("returns false for an unknown ref", () => {
      RegexPatternRegistry.put(ref1, "pattern_dummy");

      assert.isFalse(RegexPatternRegistry.has(ref2));
    });

    it("doesn't build a pattern put in its parsed form", () => {
      RegexPatternRegistry.putUnbuilt(
        ref1,
        () => {
          throw new Error("built");
        },
        "ab",
      );

      assert.isTrue(RegexPatternRegistry.has(ref1));
    });
  });

  describe("link()", () => {
    it("keeps the entry of an equal ref", async () => {
      const copy = Type.reference(ERTS.nodeTable.CLIENT_NODE, 0, [5, 2, 1]);

      (() => {
        const ref = Type.reference(ERTS.nodeTable.CLIENT_NODE, 0, [5, 2, 1]);
        RegexPatternRegistry.put(ref, "pattern_dummy");
        RegexPatternRegistry.link(copy, Type.encodeMapKey(copy));
      })();

      await collectGarbage();

      assert.equal(RegexPatternRegistry.get(copy), "pattern_dummy");
    });
  });

  describe("lookupByTerm()", () => {
    const rePatternTuple = (ref) =>
      Type.tuple([
        Type.atom("re_pattern"),
        Type.integer(0),
        Type.integer(0),
        Type.integer(0),
        ref,
      ]);

    it("returns the entry of a registered compiled pattern tuple", () => {
      RegexPatternRegistry.put(ref1, "pattern_dummy");

      assert.equal(
        RegexPatternRegistry.lookupByTerm(rePatternTuple(ref1)),
        "pattern_dummy",
      );
    });

    it("returns null for a compiled pattern tuple with unknown ref", () => {
      assert.isNull(RegexPatternRegistry.lookupByTerm(rePatternTuple(ref1)));
    });

    it("returns null for a tuple with another tag", () => {
      const term = Type.tuple([
        Type.atom("other_tag"),
        Type.integer(0),
        Type.integer(0),
        Type.integer(0),
        ref1,
      ]);

      assert.isNull(RegexPatternRegistry.lookupByTerm(term));
    });

    it("returns null for a tuple with another arity", () => {
      const term = Type.tuple([Type.atom("re_pattern"), ref1]);

      assert.isNull(RegexPatternRegistry.lookupByTerm(term));
    });

    it("returns null for a non-tuple term", () => {
      assert.isNull(RegexPatternRegistry.lookupByTerm(Type.atom("abc")));
    });
  });

  describe("peek()", () => {
    it("returns the pattern stored under the ref", () => {
      RegexPatternRegistry.put(ref1, "pattern_dummy");

      assert.equal(RegexPatternRegistry.peek(ref1), "pattern_dummy");
    });

    it("returns the parsed form of a pattern that isn't built yet, without building it", () => {
      RegexPatternRegistry.putUnbuilt(
        ref1,
        () => {
          throw new Error("built");
        },
        "ab",
      );

      assert.equal(RegexPatternRegistry.peek(ref1).parsed, "ab");
    });

    it("returns null for an unknown ref", () => {
      assert.isNull(RegexPatternRegistry.peek(ref1));
    });
  });

  describe("peekByTerm()", () => {
    const buildTuple = (tag, ref) =>
      Type.tuple([
        Type.atom(tag),
        Type.integer(0),
        Type.integer(0),
        Type.integer(0),
        ref,
      ]);

    it("returns what is stored for a pattern that isn't built yet, without building it", () => {
      RegexPatternRegistry.putUnbuilt(
        ref1,
        () => {
          throw new Error("built");
        },
        "ab",
      );

      const result = RegexPatternRegistry.peekByTerm(
        buildTuple("re_pattern", ref1),
      );

      assert.equal(result.parsed, "ab");
    });

    it("returns null for an unknown ref", () => {
      assert.isNull(
        RegexPatternRegistry.peekByTerm(buildTuple("re_pattern", ref1)),
      );
    });

    it("returns null for a tuple with another tag", () => {
      RegexPatternRegistry.put(ref1, "pattern_dummy");

      assert.isNull(
        RegexPatternRegistry.peekByTerm(buildTuple("other_tag", ref1)),
      );
    });
  });

  describe("put()", () => {
    it("stores multiple patterns with different references", () => {
      RegexPatternRegistry.put(ref1, "pattern_dummy_1");
      RegexPatternRegistry.put(ref2, "pattern_dummy_2");

      assert.equal(RegexPatternRegistry.size, 2);

      assert.equal(RegexPatternRegistry.get(ref1), "pattern_dummy_1");
      assert.equal(RegexPatternRegistry.get(ref2), "pattern_dummy_2");
    });

    it("overwrites existing pattern for the same reference", () => {
      RegexPatternRegistry.put(ref1, "pattern_dummy_1");
      RegexPatternRegistry.put(ref1, "pattern_dummy_2");

      assert.equal(RegexPatternRegistry.size, 1);

      assert.equal(RegexPatternRegistry.get(ref1), "pattern_dummy_2");
    });
  });

  describe("putImport()", () => {
    it("overwrites what was stored under the same key", () => {
      RegexPatternRegistry.putImport("key_dummy", "imported_dummy_1");
      RegexPatternRegistry.putImport("key_dummy", "imported_dummy_2");

      assert.equal(RegexPatternRegistry.imports.size, 1);

      assert.equal(
        RegexPatternRegistry.getImport("key_dummy"),
        "imported_dummy_2",
      );
    });

    it("drops the least recently used import when there are too many", () => {
      fillImports();

      assert.equal(RegexPatternRegistry.imports.size, 500);

      RegexPatternRegistry.putImport("key_new", "imported_new");

      assert.equal(RegexPatternRegistry.imports.size, 500);
      assert.isNull(RegexPatternRegistry.getImport("key_1"));
      assert.equal(RegexPatternRegistry.getImport("key_2"), "imported_2");
      assert.equal(RegexPatternRegistry.getImport("key_new"), "imported_new");
    });

    it("counts as a use of an import that is already there", () => {
      fillImports();

      RegexPatternRegistry.putImport("key_1", "imported_1_new");
      RegexPatternRegistry.putImport("key_new", "imported_new");

      assert.equal(RegexPatternRegistry.getImport("key_1"), "imported_1_new");
      assert.isNull(RegexPatternRegistry.getImport("key_2"));
    });
  });
});
