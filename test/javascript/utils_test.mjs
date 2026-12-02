"use strict";

import {assert, defineRuntimeGlobals} from "./support/helpers.mjs";

import Utils from "../../assets/js/utils.mjs";

defineRuntimeGlobals();

describe("Utils", () => {
  describe("capitalize()", () => {
    it("empty string", () => {
      assert.equal(Utils.capitalize(""), "");
    });

    it("single-word string", () => {
      assert.equal(Utils.capitalize("aaa"), "Aaa");
    });

    it("multiple-word string", () => {
      assert.equal(Utils.capitalize("aaa bbb"), "Aaa bbb");
    });
  });

  describe("chunkArray()", () => {
    it("empty array", () => {
      const result = Utils.chunkArray([], 3);
      assert.deepStrictEqual(result, []);
    });

    it("array can be chunked into equal parts", () => {
      const result = Utils.chunkArray([1, 2, 3, 4, 5, 6, 7, 8, 9], 3);

      assert.deepStrictEqual(result, [
        [1, 2, 3],
        [4, 5, 6],
        [7, 8, 9],
      ]);
    });

    it("array can't be chunked into equal parts", () => {
      const result = Utils.chunkArray([1, 2, 3, 4, 5, 6, 7, 8], 3);

      assert.deepStrictEqual(result, [
        [1, 2, 3],
        [4, 5, 6],
        [7, 8],
      ]);
    });
  });

  describe("concatUint8Arrays()", () => {
    it("concatenates multiple 8-bit unsigned integer arrays", () => {
      const arrays = [
        new Uint8Array([1]),
        new Uint8Array([2, 3]),
        new Uint8Array([4, 5, 6]),
      ];
      const result = Utils.concatUint8Arrays(arrays);
      const expected = new Uint8Array([1, 2, 3, 4, 5, 6]);

      assert.deepStrictEqual(result, expected);
    });
  });

  describe("ordinal", () => {
    it("1st", () => {
      assert.equal(Utils.ordinal(1), "1st");
    });

    it("2nd", () => {
      assert.equal(Utils.ordinal(2), "2nd");
    });

    it("3rd", () => {
      assert.equal(Utils.ordinal(3), "3rd");
    });

    it("4th", () => {
      assert.equal(Utils.ordinal(4), "4th");
    });

    it("15th", () => {
      assert.equal(Utils.ordinal(15), "15th");
    });

    it("21st", () => {
      assert.equal(Utils.ordinal(21), "21st");
    });
  });

  describe("randomUUID()", () => {
    const uuidV4Regex =
      /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;

    it("delegates to crypto.randomUUID() when available", () => {
      const result = Utils.randomUUID();

      assert.match(result, uuidV4Regex);
    });

    it("falls back to a generated UUID when crypto.randomUUID() is unavailable", () => {
      const original = crypto.randomUUID;
      crypto.randomUUID = undefined;

      try {
        const result = Utils.randomUUID();
        assert.match(result, uuidV4Regex);
      } finally {
        crypto.randomUUID = original;
      }
    });
  });

  it("randomUint32()", () => {
    const result = Utils.randomUint32();

    assert.isTrue(Number.isInteger(result));
    assert.isAtLeast(result, 0);
    assert.isAtMost(result, 4_294_967_295);
  });

  it("runAsyncTask()", async () => {
    const obj = {a: 1, b: 2};
    const task = () => (obj.b = 3);

    const promise = Utils.runAsyncTask(task);
    assert.instanceOf(promise, Promise);

    assert.equal(obj.b, 2);

    await promise;

    assert.equal(obj.b, 3);
  });

  it("shallowCloneArray()", () => {
    const arr = [1, [3, 4]];
    const clone = Utils.shallowCloneArray(arr);

    assert.deepStrictEqual(clone, [1, [3, 4]]);

    clone[0] = 10;
    clone[1][0] = 30;

    assert.deepStrictEqual(arr, [1, [30, 4]]);
    assert.deepStrictEqual(clone, [10, [30, 4]]);
  });

  it("shallowCloneObject()", () => {
    const obj = {a: 1, b: {c: 3, d: 4}};
    const clone = Utils.shallowCloneObject(obj);

    assert.deepStrictEqual(clone, {a: 1, b: {c: 3, d: 4}});

    clone.a = 10;
    clone.b.c = 30;

    assert.deepStrictEqual(obj, {a: 1, b: {c: 30, d: 4}});
    assert.deepStrictEqual(clone, {a: 10, b: {c: 30, d: 4}});
  });

  describe("uniqWith()", () => {
    const haveEqualIds = (item1, item2) => item1.id === item2.id;

    it("empty array", () => {
      const result = Utils.uniqWith([], haveEqualIds);
      assert.deepStrictEqual(result, []);
    });

    it("no duplicates", () => {
      const items = [{id: 2}, {id: 1}, {id: 3}];
      const result = Utils.uniqWith(items, haveEqualIds);

      assert.deepStrictEqual(result, [{id: 2}, {id: 1}, {id: 3}]);
    });

    it("keeps the first of equal items and the order", () => {
      const items = [
        {id: 2, name: "a"},
        {id: 1, name: "b"},
        {id: 2, name: "c"},
        {id: 3, name: "d"},
        {id: 1, name: "e"},
        {id: 2, name: "f"},
      ];

      const result = Utils.uniqWith(items, haveEqualIds);

      assert.deepStrictEqual(result, [
        {id: 2, name: "a"},
        {id: 1, name: "b"},
        {id: 3, name: "d"},
      ]);
    });

    it("uses the comparator instead of identity", () => {
      const item = {id: 1};
      const result = Utils.uniqWith([item, item], () => false);

      assert.deepStrictEqual(result, [item, item]);
    });
  });
});
