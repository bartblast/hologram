/* eslint-disable hologram/no-term-field-access -- the MemoryStorage module object, not terms */
"use strict";

import {assert, defineRuntimeGlobals} from "./support/helpers.mjs";

import MemoryStorage from "../../assets/js/memory_storage.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("MemoryStorage", () => {
  beforeEach(() => {
    MemoryStorage.data = {};
  });

  it("only put() and delete() call the change hook, before the change", () => {
    const changes = [];

    MemoryStorage.changeHook = (key, value) =>
      changes.push([key, value, MemoryStorage.get(key)]);

    try {
      MemoryStorage.delete("my_key");
      MemoryStorage.put("my_key", 1);
      MemoryStorage.putLocal("my_key", 2);
      MemoryStorage.delete("my_key");
      MemoryStorage.putLocal("my_key", 3);
      MemoryStorage.deleteLocal("my_key");
    } finally {
      MemoryStorage.changeHook = null;
    }

    assert.isNull(MemoryStorage.get("my_key"));

    assert.deepStrictEqual(changes, [
      ["my_key", 1, null],
      ["my_key", null, 2],
    ]);
  });

  describe("delete()", () => {
    it("key exists", () => {
      MemoryStorage.data = {my_key_1: 123, my_key_2: 234};

      assert.isTrue(MemoryStorage.delete("my_key_1"));
      assert.deepStrictEqual(MemoryStorage.data, {my_key_2: 234});
    });

    it("key exists, falsy value (except null)", () => {
      MemoryStorage.data["my_key"] = 0;

      assert.isTrue(MemoryStorage.delete("my_key"));
      assert.deepStrictEqual(MemoryStorage.data, {});
    });

    it("key doesn't exist", () => {
      MemoryStorage.data["my_key_1"] = 123;

      assert.isFalse(MemoryStorage.delete("my_key_2"));
      assert.deepStrictEqual(MemoryStorage.data, {my_key_1: 123});
    });
  });

  describe("get()", () => {
    it("key exists, non-falsy value", () => {
      MemoryStorage.data["my_key"] = 123;
      assert.equal(MemoryStorage.get("my_key"), 123);
    });

    it("key exists, falsy value (except null)", () => {
      MemoryStorage.data["my_key"] = false;
      assert.isFalse(MemoryStorage.get("my_key"));
    });

    it("key doesn't exists", () => {
      assert.isNull(MemoryStorage.get("my_key"));
    });
  });

  describe("memorySize()", () => {
    it("no entries", () => {
      assert.equal(MemoryStorage.memorySize(), 0);
    });

    it("adds up the entries, their key strings and their values", () => {
      MemoryStorage.data = {
        my_key: Type.float(1.5),
        my_long_key: Type.integer(1),
      };

      const entrySize = 24 + (12 + 8) + 32;
      const longKeyEntrySize = 24 + (12 + 12);

      assert.equal(MemoryStorage.memorySize(), entrySize + longKeyEntrySize);
    });

    it("counts a value shared by two entries once", () => {
      const value = Type.float(1.5);
      MemoryStorage.data = {key_1: value, key_2: value};

      assert.equal(MemoryStorage.memorySize(), 2 * (24 + (12 + 8)) + 32);
    });
  });

  describe("put()", () => {
    it("new key", () => {
      MemoryStorage.put("my_key", 234);
      assert.equal(MemoryStorage.data["my_key"], 234);
    });

    it("existing key", () => {
      MemoryStorage.data["my_key"] = 123;
      MemoryStorage.put("my_key", 234);

      assert.deepStrictEqual(MemoryStorage.data, {my_key: 234});
    });
  });

  describe("values()", () => {
    it("no entries", () => {
      assert.deepStrictEqual(MemoryStorage.values(), []);
    });

    it("has entries", () => {
      MemoryStorage.data = {my_key_1: 123, my_key_2: 234};

      assert.deepStrictEqual(MemoryStorage.values(), [123, 234]);
    });
  });
});
