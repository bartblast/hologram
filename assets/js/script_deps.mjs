"use strict";

import Bitstring from "./bitstring.mjs";
import DroppedFileRegistry from "./dropped_file_registry.mjs";
import ERTS from "./erts.mjs";
import ElementRefRegistry from "./element_ref_registry.mjs";
import HologramBoxedError from "./errors/boxed_error.mjs";
import HologramInterpreterError from "./errors/interpreter_error.mjs";
import Inspector from "./inspector.mjs";
import Interpreter from "./interpreter.mjs";
import MemoryStorage from "./memory_storage.mjs";
import Type from "./type.mjs";
import Utils from "./utils.mjs";
import WaitingCall from "./erts/waiting_call.mjs";

// The runtime's classes that the code of every script besides the runtime is defined with (see
// @script_deps in lib/hologram/compiler.ex), and the ones a single script takes: Inspector, for the
// regex engine's, DroppedFileRegistry, for the file system's, and WaitingCall, for the error bundle.
// It's a function because these classes import each other, so not all of them are set yet while this
// module loads.
export default function scriptDeps() {
  return {
    Bitstring,
    DroppedFileRegistry,
    ERTS,
    ElementRefRegistry,
    HologramBoxedError,
    HologramInterpreterError,
    Inspector,
    Interpreter,
    MemoryStorage,
    Type,
    Utils,
    WaitingCall,
  };
}
