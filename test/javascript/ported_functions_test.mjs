"use strict";

import {assert, defineRuntimeGlobals, sinon} from "./support/helpers.mjs";

import Interpreter from "../../assets/js/interpreter.mjs";
import PortedFunctions from "../../assets/js/ported_functions.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("PortedFunctions", () => {
  // Global module proxies, so each is put back the way it was found: a proxy left behind here
  // would answer for its module in every file that runs after this one.
  const MODULES = [
    "Elixir_Code",
    "Elixir_Exception",
    "Elixir_Hologram",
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

    // Only the ports the compiler registers with Interpreter.defineWaitingPort(), and the helpers they
    // call, can return a promise. Nothing checks what any other port returns for one, so it would pass
    // on as a term.
    it("defines no port that is an async function, except the ones that wait", () => {
      const waitingPorts = [
        "Erlang_File._with_path/2",
        "Erlang_File._with_path_status/2",
        "Erlang_File.altname/1",
        "Erlang_File.make_link/2",
      ];

      const spy = sinon.spy(Interpreter, "defineManuallyPortedFunction");

      try {
        PortedFunctions.define();
      } finally {
        spy.restore();
      }

      const elixirPorts = spy.args.map(([module, function_, _, port]) => [
        `${module}.${function_}`,
        port,
      ]);

      const erlangPorts = Object.getOwnPropertyNames(globalThis)
        .filter(
          (name) =>
            /^Erlang(_|$)/.test(name) &&
            typeof globalThis[name] === "object" &&
            globalThis[name] !== null,
        )
        .flatMap((name) =>
          Object.entries(globalThis[name]).map(([key, port]) => [
            `${name}.${key}`,
            port,
          ]),
        );

      assert.isNotEmpty(elixirPorts);
      assert.isNotEmpty(erlangPorts);

      const asyncPorts = [...elixirPorts, ...erlangPorts]
        .filter(([_name, port]) => port?.constructor?.name === "AsyncFunction")
        .map(([name, _port]) => name);

      assert.sameMembers(asyncPorts, waitingPorts);
    });
  });
});
