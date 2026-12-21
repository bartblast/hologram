"use strict";

// Runs the cases of a compiled OTP or Elixir test suite on the page Hologram.Test.StdlibPage
// builds. Mocha loads every file in this folder as a test file, so this one only exports.

import Bitstring from "../../../assets/js/bitstring.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import ElementRefRegistry from "../../../assets/js/element_ref_registry.mjs";
import Hologram from "../../../assets/js/hologram.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import HologramInterpreterError from "../../../assets/js/errors/interpreter_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import MemoryStorage from "../../../assets/js/memory_storage.mjs";
import ScriptRegistry from "../../../assets/js/script_registry.mjs";
import Type from "../../../assets/js/type.mjs";
import Utils from "../../../assets/js/utils.mjs";
import {
  callRaw,
  callResult,
  encodeOutcome,
  resultJson,
} from "./bytecode_runner.mjs";

// The classes a script's define function takes, the ones the Hologram class hands to it.
export const deps = {
  Bitstring,
  ERTS,
  ElementRefRegistry,
  HologramBoxedError,
  HologramInterpreterError,
  Interpreter,
  MemoryStorage,
  Type,
  Utils,
};

// Whether init_per_testcase returned a config, which is a proper list of tuples. typeOf comes first,
// since it takes a value that isn't a term too, like one a broken port returns.
function isConfig(value) {
  return (
    Type.typeOf(value) === "list" &&
    Type.isProperList(value) &&
    Type.listToArray(value).every((item) => Type.isTuple(item))
  );
}

// Runs the case as Common Test does, between the case callbacks among the given ones, which are the
// suite's callbacks as "name/arity". init_per_testcase gets the given arg, and the case and
// end_per_testcase get the config it returned, or the arg without the callback.
//
// Returns a JSON object with a key for each step that has something to tell, with the step's result
// as JSON in the format of Hologram.Test.BytecodeRunner:
// - init: only when it didn't return a config. The other steps don't run then.
// - case: whenever it ran.
// - end: only when it raised, or returned {fail, _} or a value that isn't a term.
//
// The steps are awaited, since they can be compiled as async.
export async function runCase(module, name, arg, callbacks) {
  // The cases of a suite share the page and its root process, while on the BEAM each runs in a new
  // process, whose dictionary and tables go with it. The tables are dropped without giving them to
  // their heirs, since an heir can be the root process itself.
  ERTS.processDictionary.clear();
  ERTS.etsTables.reset();

  const moduleProxy =
    globalThis[Interpreter.moduleJsName(module)] ??
    Interpreter.missingModule(module);

  const nameAtom = Type.atom(name);
  const results = {};
  let config = arg;

  if (callbacks.includes("init_per_testcase/2")) {
    const outcome = await callRaw(
      moduleProxy,
      "init_per_testcase",
      [nameAtom, config],
      true,
    );

    if ("thrown" in outcome || !isConfig(outcome.returned)) {
      results.init = resultJson(encodeOutcome(outcome));
      return JSON.stringify(results);
    }

    config = outcome.returned;
  }

  results.case = resultJson(
    await callResult(moduleProxy, name, [config], true),
  );

  if (callbacks.includes("end_per_testcase/2")) {
    const outcome = await callRaw(
      moduleProxy,
      "end_per_testcase",
      [nameAtom, config],
      true,
    );

    const result = encodeOutcome(outcome);

    // Checked first, since isRecordTuple can throw on a value that isn't a term.
    if (!("ok" in result) || Type.isRecordTuple(outcome.returned, "fail", 2)) {
      results.end = resultJson(result);
    }
  }

  return JSON.stringify(results);
}

// Does what the runtime script and Hologram.run() do for the functions of a page, without mounting
// one.
export function start({appVersions, config, pcre2Version}) {
  globalThis.Hologram.config = config;
  ERTS.appVersions = appVersions;
  ERTS.pcre2Version = pcre2Version;

  Hologram.defineManuallyPortedFunctions();
  ScriptRegistry.defineLoaded(deps);
}
