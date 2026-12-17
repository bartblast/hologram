"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedFalse,
  assertBoxedTrue,
  buildArgumentErrorMsg,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import Erlang_Persistent_Term from "../../../assets/js/erlang/persistent_term.mjs";
import MemoryStorage from "../../../assets/js/memory_storage.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/persistent_term_test.exs
// Always update both together.

describe("Erlang_Persistent_Term", () => {
  const erase = Erlang_Persistent_Term["erase/1"];
  const get = Erlang_Persistent_Term["get/2"];
  const put = Erlang_Persistent_Term["put/2"];

  const key = Type.atom("my_key");

  beforeEach(() => {
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    MemoryStorage.data = {};
  });

  describe("erase/1", () => {
    it("key exists", () => {
      put(key, Type.integer(123));

      assertBoxedTrue(erase(key));
      assert.deepStrictEqual(get(key, Type.integer(234)), Type.integer(234));
    });

    it("key doesn't exist", () => {
      assertBoxedFalse(erase(key));
    });
  });

  describe("get/0", () => {
    const getAll = Erlang_Persistent_Term["get/0"];

    it("returns the key and value of each persistent term", () => {
      const key1 = Type.tuple([Type.atom("my_key"), Type.integer(1)]);
      const key2 = Type.bitstring("my_key");

      put(key1, Type.integer(123));
      put(key2, Type.integer(234));

      const result = getAll();

      assert.isTrue(Type.isList(result));

      assert.sameDeepMembers(Type.listToArray(result), [
        Type.tuple([key1, Type.integer(123)]),
        Type.tuple([key2, Type.integer(234)]),
      ]);
    });

    // Client-only, with no Elixir consistency twin: the BEAM always has persistent terms of its own.
    it("no persistent terms", () => {
      assert.deepStrictEqual(getAll(), Type.list());
    });
  });

  describe("get/1", () => {
    const get = Erlang_Persistent_Term["get/1"];

    it("key exists", () => {
      put(key, Type.integer(123));

      assert.deepStrictEqual(get(key), Type.integer(123));
    });

    it("key doesn't exist", () => {
      assertBoxedError(
        () => get(key),
        "ArgumentError",
        buildArgumentErrorMsg(1, "no persistent term stored with this key"),
      );
    });
  });

  describe("get/2", () => {
    it("key exists", () => {
      put(key, Type.integer(123));

      assert.deepStrictEqual(get(key, Type.integer(234)), Type.integer(123));
    });

    it("key exists with value 0", () => {
      put(key, Type.integer(0));

      assert.deepStrictEqual(get(key, Type.integer(234)), Type.integer(0));
    });

    it("key doesn't exist", () => {
      assert.deepStrictEqual(get(key, Type.integer(234)), Type.integer(234));
    });
  });

  describe("info/0", () => {
    const info = Erlang_Persistent_Term["info/0"];

    const memory = () => Type.mapGet(info(), Type.atom("memory"));

    it("returns the count and memory", () => {
      put(Type.atom("a"), Type.integer(1));
      put(Type.atom("b"), Type.float(1.5));

      // The slot, the key string and the {key, value} tuple.
      const entrySize = 48 + (24 + 8) + (48 + 2 * 8);

      assert.deepStrictEqual(
        info(),
        Type.map([
          [Type.atom("count"), Type.integer(2)],
          [Type.atom("memory"), Type.integer(2 * entrySize + 56)],
        ]),
      );
    });

    // The tests below are client-only, with no Elixir consistency twins: on the BEAM the persistent
    // terms are shared by the whole node, so the numbers can't be asserted.

    it("no persistent terms", () => {
      assert.deepStrictEqual(
        info(),
        Type.map([
          [Type.atom("count"), Type.integer(0)],
          [Type.atom("memory"), Type.integer(0)],
        ]),
      );
    });

    it("memory follows the size of the stored terms", () => {
      put(Type.atom("a"), Type.integer(1));
      const memoryBefore = memory();

      put(key, Type.bitstring("x".repeat(1_000_000)));
      assert.isAtLeast(memory() - memoryBefore, 1_000_000);

      erase(key);
      assert.equal(memory(), memoryBefore);
    });
  });

  describe("put/2", () => {
    it("new key", () => {
      assert.deepStrictEqual(put(key, Type.integer(123)), Type.atom("ok"));
      assert.deepStrictEqual(get(key, Type.nil()), Type.integer(123));
    });

    it("existing key", () => {
      put(key, Type.integer(123));

      assert.deepStrictEqual(put(key, Type.integer(234)), Type.atom("ok"));
      assert.deepStrictEqual(get(key, Type.nil()), Type.integer(234));
    });
  });

  describe("put_new/2", () => {
    const putNew = Erlang_Persistent_Term["put_new/2"];

    it("new key", () => {
      assert.deepStrictEqual(putNew(key, Type.integer(123)), Type.atom("ok"));
      assert.deepStrictEqual(get(key, Type.nil()), Type.integer(123));
    });

    it("existing key, strictly equal value", () => {
      putNew(key, Type.tuple([Type.integer(1)]));

      assert.deepStrictEqual(
        putNew(key, Type.tuple([Type.integer(1)])),
        Type.atom("ok"),
      );

      assert.deepStrictEqual(
        get(key, Type.nil()),
        Type.tuple([Type.integer(1)]),
      );
    });

    it("existing key, value that is not strictly equal", () => {
      putNew(key, Type.integer(1));

      assertBoxedError(
        () => putNew(key, Type.float(1.0)),
        "ArgumentError",
        "argument error",
      );

      assert.deepStrictEqual(get(key, Type.nil()), Type.integer(1));
    });
  });
});
