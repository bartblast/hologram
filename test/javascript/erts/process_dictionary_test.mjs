"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import ProcessDictionary from "../../../assets/js/erts/process_dictionary.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const keyA = Type.atom("a");
const keyB = Type.atom("b");
const value1 = Type.integer(1);
const value2 = Type.integer(2);

describe("ProcessDictionary", () => {
  beforeEach(() => {
    ProcessDictionary.clear();
  });

  after(() => {
    ProcessDictionary.clear();
  });

  describe("clear()", () => {
    it("empties a filled dictionary", () => {
      ProcessDictionary.put(keyA, value1);
      ProcessDictionary.clear();

      assert.deepStrictEqual(ProcessDictionary.entries(), []);
    });

    it("leaves an empty dictionary empty", () => {
      ProcessDictionary.clear();

      assert.deepStrictEqual(ProcessDictionary.entries(), []);
    });
  });

  describe("current()", () => {
    it("returns the current dictionary", () => {
      ProcessDictionary.put(keyA, value1);

      assert.deepStrictEqual(
        ProcessDictionary.current(),
        Type.map([[keyA, value1]]),
      );
    });

    it("returns null when the dictionary is empty", () => {
      assert.isNull(ProcessDictionary.current());
    });
  });

  describe("delete()", () => {
    it("removes the key and returns its value", () => {
      ProcessDictionary.put(keyA, value1);
      ProcessDictionary.put(keyB, value2);

      assert.strictEqual(ProcessDictionary.delete(keyA), value1);
      assert.deepStrictEqual(ProcessDictionary.entries(), [[keyB, value2]]);
    });

    it("removes the last key", () => {
      ProcessDictionary.put(keyA, value1);
      ProcessDictionary.delete(keyA);

      assert.deepStrictEqual(ProcessDictionary.entries(), []);
      assert.isUndefined(ProcessDictionary.get(keyA));
    });

    it("returns undefined for a missing key, leaving the others", () => {
      ProcessDictionary.put(keyA, value1);

      assert.isUndefined(ProcessDictionary.delete(keyB));
      assert.deepStrictEqual(ProcessDictionary.entries(), [[keyA, value1]]);
    });

    it("returns undefined when the dictionary is empty", () => {
      assert.isUndefined(ProcessDictionary.delete(keyA));
      assert.deepStrictEqual(ProcessDictionary.entries(), []);
    });
  });

  describe("entries()", () => {
    it("returns the key and value pairs", () => {
      ProcessDictionary.put(keyA, value1);
      ProcessDictionary.put(keyB, value2);

      assert.sameDeepMembers(ProcessDictionary.entries(), [
        [keyA, value1],
        [keyB, value2],
      ]);
    });

    it("returns an empty array when the dictionary is empty", () => {
      assert.deepStrictEqual(ProcessDictionary.entries(), []);
    });

    it("returns the pairs of the given dictionary", () => {
      ProcessDictionary.put(keyA, value1);

      assert.deepStrictEqual(
        ProcessDictionary.entries(Type.map([[keyB, value2]])),
        [[keyB, value2]],
      );

      assert.deepStrictEqual(ProcessDictionary.entries(null), []);
    });
  });

  describe("get()", () => {
    it("returns the value under the key", () => {
      ProcessDictionary.put(keyA, value1);

      assert.strictEqual(ProcessDictionary.get(keyA), value1);
    });

    it("returns undefined for a missing key", () => {
      ProcessDictionary.put(keyA, value1);

      assert.isUndefined(ProcessDictionary.get(keyB));
    });

    it("returns undefined when the dictionary is empty", () => {
      assert.isUndefined(ProcessDictionary.get(keyA));
    });

    it("returns the value in the given dictionary", () => {
      ProcessDictionary.put(keyA, value1);

      const dictionary = Type.map([[keyB, value2]]);

      assert.strictEqual(ProcessDictionary.get(keyB, dictionary), value2);
      assert.isUndefined(ProcessDictionary.get(keyA, dictionary));
      assert.isUndefined(ProcessDictionary.get(keyA, null));
    });

    it("compares keys exactly", () => {
      ProcessDictionary.put(Type.integer(1), keyA);
      ProcessDictionary.put(Type.float(0.0), keyB);

      assert.strictEqual(ProcessDictionary.get(Type.integer(1)), keyA);
      assert.isUndefined(ProcessDictionary.get(Type.float(1.0)));
      assert.strictEqual(ProcessDictionary.get(Type.float(0.0)), keyB);
      assert.isUndefined(ProcessDictionary.get(Type.float(-0.0)));
    });
  });

  describe("put()", () => {
    it("adds a key to an empty dictionary and returns undefined", () => {
      assert.isUndefined(ProcessDictionary.put(keyA, value1));
      assert.deepStrictEqual(ProcessDictionary.entries(), [[keyA, value1]]);
    });

    it("adds a key to a filled dictionary and returns undefined", () => {
      ProcessDictionary.put(keyA, value1);

      assert.isUndefined(ProcessDictionary.put(keyB, value2));
      assert.strictEqual(ProcessDictionary.get(keyA), value1);
      assert.strictEqual(ProcessDictionary.get(keyB), value2);
    });

    it("overwrites the value of a key and returns the previous one", () => {
      ProcessDictionary.put(keyA, value1);

      assert.strictEqual(ProcessDictionary.put(keyA, value2), value1);
      assert.deepStrictEqual(ProcessDictionary.entries(), [[keyA, value2]]);
    });
  });

  describe("swap()", () => {
    it("installs the given dictionary and returns the previous one", () => {
      ProcessDictionary.put(keyA, value1);

      const installed = Type.map([[keyB, value2]]);
      const previous = ProcessDictionary.swap(installed);

      assert.deepStrictEqual(previous, Type.map([[keyA, value1]]));
      assert.deepStrictEqual(ProcessDictionary.entries(), [[keyB, value2]]);

      ProcessDictionary.put(keyA, value2);

      assert.deepStrictEqual(installed, Type.map([[keyB, value2]]));

      ProcessDictionary.swap(previous);

      assert.deepStrictEqual(ProcessDictionary.entries(), [[keyA, value1]]);
    });

    it("takes and returns null for an empty dictionary", () => {
      assert.isNull(ProcessDictionary.swap(Type.map([[keyA, value1]])));

      ProcessDictionary.swap(null);

      assert.deepStrictEqual(ProcessDictionary.entries(), []);
    });
  });
});
