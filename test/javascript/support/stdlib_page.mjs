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
import {callResult, resultJson} from "./bytecode_runner.mjs";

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

// Calls the case with the given arg and returns its result as JSON, in the format of
// Hologram.Test.BytecodeRunner. Awaited, since a case can be compiled as async. The cases of a suite
// share the page, while on the BEAM each runs in a new process, so the process dictionary is cleared
// first.
export async function runCase(module, name, arg) {
  ERTS.processDictionary.clear();

  const moduleProxy =
    globalThis[Interpreter.moduleJsName(module)] ??
    Interpreter.missingModule(module);

  return resultJson(await callResult(moduleProxy, name, [arg], true));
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
