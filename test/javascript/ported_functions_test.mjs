"use strict";

import {assert, defineRuntimeGlobals, sinon} from "./support/helpers.mjs";

import * as ElixirString from "../../assets/js/elixir/string.mjs";
import * as ElixirStringUnicode from "../../assets/js/elixir/string/unicode.mjs";
import PortedFunctions from "../../assets/js/ported_functions.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("PortedFunctions", () => {
  // Global module proxies, so each is put back the way it was found: a proxy left behind here
  // would answer for its module in every file that runs after this one.
  const MODULES = ["Elixir_String", "Elixir_String_Unicode"];

  const ENTRIES = [
    [
      "String",
      "replace/3",
      "public",
      ElixirString["replace/3"],
      ElixirString["replace@async/3"],
    ],
    ["String", "trim/1", "public", ElixirString["trim/1"]],
    [
      "String.Unicode",
      "case_context/1",
      "private",
      ElixirStringUnicode["case_context/1"],
    ],
  ];

  let originalEntries;
  let originals;

  beforeEach(() => {
    originalEntries = PortedFunctions.entries;
    PortedFunctions.entries = ENTRIES;

    originals = Object.fromEntries(
      MODULES.map((name) => [name, globalThis[name]]),
    );

    MODULES.forEach((name) => delete globalThis[name]);
  });

  afterEach(() => {
    PortedFunctions.entries = originalEntries;

    MODULES.forEach((name) => {
      if (originals[name] === undefined) {
        delete globalThis[name];
      } else {
        globalThis[name] = originals[name];
      }
    });
  });

  describe("define()", () => {
    it("makes a ported function callable through its Elixir module", () => {
      PortedFunctions.define();

      assert.isTrue(globalThis.Elixir_String.__exports__.has("trim/1"));

      assert.deepStrictEqual(
        globalThis.Elixir_String["trim/1"](Type.bitstring(" abc ")),
        Type.bitstring("abc"),
      );
    });

    it("defines only the functions of the entries", () => {
      PortedFunctions.entries = [
        ["String", "trim/1", "public", ElixirString["trim/1"]],
      ];

      PortedFunctions.define();

      assert.deepStrictEqual(
        [...globalThis.Elixir_String.__exports__],
        ["trim/1"],
      );
      assert.isUndefined(globalThis.Elixir_String_Unicode);
    });

    it("leaves a private function out of its module's exports", () => {
      PortedFunctions.define();

      assert.isFunction(globalThis.Elixir_String_Unicode["case_context/1"]);

      assert.isFalse(
        globalThis.Elixir_String_Unicode.__exports__.has("case_context/1"),
      );
    });

    it("makes the waiting version of a ported function callable through its async key", async () => {
      PortedFunctions.define();

      const compiledReplace = sinon.stub().resolves(Type.bitstring("a-c"));
      globalThis.Elixir_String["replace@async/4"] = compiledReplace;

      const args = [
        Type.bitstring("abc"),
        Type.list([Type.bitstring("b")]),
        Type.bitstring("-"),
      ];

      assert.deepStrictEqual(
        await globalThis.Elixir_String["replace@async/3"](...args),
        Type.bitstring("a-c"),
      );

      sinon.assert.calledOnceWithExactly(compiledReplace, ...args, Type.list());

      assert.isFalse(
        globalThis.Elixir_String.__exports__.has("replace@async/3"),
      );
    });
  });

  describe("lacksAny()", () => {
    it("is true when the entries have none for one of the functions", () => {
      assert.isTrue(
        PortedFunctions.lacksAny(["String.replace/3", "String.trim/2"]),
      );
    });

    it("is false when the entries have one for each of the functions", () => {
      assert.isFalse(
        PortedFunctions.lacksAny([
          "String.Unicode.case_context/1",
          "String.trim/1",
        ]),
      );
    });

    it("is false for no functions", () => {
      assert.isFalse(PortedFunctions.lacksAny([]));
    });
  });
});
