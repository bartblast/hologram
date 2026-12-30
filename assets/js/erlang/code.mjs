"use strict";

import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

// The natively implemented functions about coverage do what they do on a BEAM that has no support for it.
// The other functions of the module are compiled, and get their answers from the port of code_server.
const Erlang_Code = {
  // Raises badarg for a native function, with what the server's error formatter says about its args. The
  // runtime's formatter doesn't name these functions, so that a page without them doesn't pay for it (see
  // ERTS.argErrors).
  // Start _raise_badarg/2
  "_raise_badarg/2": (functionName, args) => {
    ERTS.argErrors.set("code", (fun, argsOrArity) => {
      if (!Type.isAtom(fun) || !Type.isProperList(argsOrArity)) {
        return [];
      }

      const args = Type.listToArray(argsOrArity);

      switch (`${Type.atomToString(fun)}/${args.length}`) {
        case "get_coverage/2":
        case "get_coverage_mode/1":
        case "reset_coverage/1":
        case "set_coverage_mode/1":
          return ["this runtime system does not support coverage"];

        case "get_debug_info/1":
          if (!Type.isAtom(args[0])) {
            return ["not an atom"];
          }

          return Interpreter.moduleProxy(args[0]) === undefined
            ? ["the atom does not refer to a loaded module"]
            : ["this runtime system does not support the native debug API"];
      }

      return [];
    });

    Interpreter.raiseBifError(
      "badarg",
      "code",
      functionName,
      args,
      "erl_kernel_errors",
    );
  },
  // End _raise_badarg/2
  // Deps: []

  // Start coverage_support/0
  "coverage_support/0": () => Type.boolean(false),
  // End coverage_support/0
  // Deps: []

  // This function is simplified - it returns either {:module, MyModule} or {:error, :nofile}.
  // Hand-ported, not compiled, for the bundle size: OTP's version asks the code server about a module
  // that isn't loaded yet, and the client has no file for it. A loaded one only needs
  // erlang:module_loaded/1.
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

  // Start get_coverage/2
  "get_coverage/2": (level, module) =>
    Erlang_Code["_raise_badarg/2"]("get_coverage", [level, module]),
  // End get_coverage/2
  // Deps: [:code._raise_badarg/2]

  // Start get_coverage_mode/0
  "get_coverage_mode/0": () => Type.atom("none"),
  // End get_coverage_mode/0
  // Deps: []

  // Start get_coverage_mode/1
  "get_coverage_mode/1": (module) =>
    Erlang_Code["_raise_badarg/2"]("get_coverage_mode", [module]),
  // End get_coverage_mode/1
  // Deps: [:code._raise_badarg/2]

  // Start get_debug_info/1
  "get_debug_info/1": (module) => {
    if (!Type.isAtom(module) || Interpreter.moduleProxy(module) === undefined) {
      Erlang_Code["_raise_badarg/2"]("get_debug_info", [module]);
    }

    return Type.atom("none");
  },
  // End get_debug_info/1
  // Deps: [:code._raise_badarg/2]

  // Start reset_coverage/1
  "reset_coverage/1": (module) =>
    Erlang_Code["_raise_badarg/2"]("reset_coverage", [module]),
  // End reset_coverage/1
  // Deps: [:code._raise_badarg/2]

  // Start set_coverage_mode/1
  "set_coverage_mode/1": (mode) =>
    Erlang_Code["_raise_badarg/2"]("set_coverage_mode", [mode]),
  // End set_coverage_mode/1
  // Deps: [:code._raise_badarg/2]
};

export default Erlang_Code;
