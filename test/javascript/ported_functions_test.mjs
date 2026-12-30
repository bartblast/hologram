"use strict";

import {assert, defineRuntimeGlobals, sinon} from "./support/helpers.mjs";

import PortedFunctions from "../../assets/js/ported_functions.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("PortedFunctions", () => {
  // Global module proxies, so each is put back the way it was found: a proxy left behind here
  // would answer for its module in every file that runs after this one.
  const MODULES = [
    "Elixir_Code",
    "Elixir_ErlangError",
    "Elixir_Exception",
    "Elixir_FunctionClauseError",
    "Elixir_Hologram_JS",
    "Elixir_Hologram_Router_Helpers",
    "Elixir_IO",
    "Elixir_Inspect_Algebra",
    "Elixir_Inspect_Any",
    "Elixir_Inspect_Atom",
    "Elixir_Inspect_BitString",
    "Elixir_Inspect_Float",
    "Elixir_Inspect_Function",
    "Elixir_Inspect_Hologram_Query",
    "Elixir_Inspect_Integer",
    "Elixir_Inspect_List",
    "Elixir_Inspect_Map",
    "Elixir_Inspect_PID",
    "Elixir_Inspect_Port",
    "Elixir_Inspect_Reference",
    "Elixir_Inspect_Regex",
    "Elixir_Inspect_Tuple",
    "Elixir_Kernel",
    "Elixir_Macro",
    "Elixir_Module_ParallelChecker",
    "Elixir_Protocol_UndefinedError",
    "Elixir_String",
    "Elixir_String_Tokenizer",
    "Elixir_String_Unicode",
    "Elixir_Task",
  ];

  let originals;

  beforeEach(() => {
    originals = Object.fromEntries(
      MODULES.map((name) => [name, globalThis[name]]),
    );

    MODULES.forEach((name) => delete globalThis[name]);
  });

  afterEach(() => {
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
});
