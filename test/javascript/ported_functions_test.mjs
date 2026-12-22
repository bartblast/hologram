"use strict";

import {assert, defineRuntimeGlobals} from "./support/helpers.mjs";

import PortedFunctions from "../../assets/js/ported_functions.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("PortedFunctions", () => {
  // Global module proxies, so each is put back the way it was found: a proxy left behind here
  // would answer for its module in every file that runs after this one.
  const MODULES = [
    "Elixir_Application",
    "Elixir_Cldr_Locale",
    "Elixir_Cldr_Validity_U",
    "Elixir_Code",
    "Elixir_Exception",
    "Elixir_FunctionClauseError",
    "Elixir_Hologram_JS",
    "Elixir_Hologram_Router_Helpers",
    "Elixir_IO",
    "Elixir_Kernel",
    "Elixir_Protocol_UndefinedError",
    "Elixir_String",
    "Elixir_String_Tokenizer",
    "Elixir_Task",
    "Elixir_URI",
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

      assert.isTrue(globalThis.Elixir_String.__exports__.has("upcase/1"));

      assert.deepStrictEqual(
        globalThis.Elixir_String["upcase/1"](Type.bitstring("abc")),
        Type.bitstring("ABC"),
      );
    });
  });
});
