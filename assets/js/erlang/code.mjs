"use strict";

import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Code = {
  // This function is simplified - it returns either {:module, MyModule} or {:error, :nofile}.
  // Hand-ported, not compiled: OTP's version asks the code server about a module that isn't loaded
  // yet, and the client runs no code server. A loaded one only needs erlang:module_loaded/1.
  // Start ensure_loaded/1
  "ensure_loaded/1": (module) => {
    if (!Type.isAtom(module)) {
      Interpreter.raiseFunctionClauseError("code", "ensure_loaded", 1, [
        module,
      ]);
    }

    return typeof Interpreter.moduleProxy(module) === "undefined"
      ? Type.tuple([Type.atom("error"), Type.atom("nofile")])
      : Type.tuple([Type.atom("module"), module]);
  },
  // End ensure_loaded/1
  // Deps: []

  // Hand-ported for the reason given at ensure_loaded/1. A module the client doesn't have always gives
  // nofile. io_lib calls this function when it's given a bad format.
  // Start ensure_modules_loaded/1
  "ensure_modules_loaded/1": (modules) => {
    if (
      !Type.isProperList(modules) ||
      !Type.listToArray(modules).every(Type.isAtom)
    ) {
      Interpreter.raiseFunctionClauseError("code", "ensure_modules_loaded", 1, [
        modules,
      ]);
    }

    const missingModules = Type.listToArray(modules).filter(
      (module) => typeof Interpreter.moduleProxy(module) === "undefined",
    );

    if (missingModules.length === 0) {
      return Type.atom("ok");
    }

    // OTP gives each module once, in no fixed order. The client sorts them in descending order, the one
    // OTP gives most often.
    const errors = Array.from(new Set(missingModules))
      .sort((module1, module2) => Interpreter.compareTerms(module2, module1))
      .map((module) => Type.tuple([module, Type.atom("nofile")]));

    return Type.tuple([Type.atom("error"), Type.list(errors)]);
  },
  // End ensure_modules_loaded/1
  // Deps: []
};

export default Erlang_Code;
