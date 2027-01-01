"use strict";

import Erlang from "./erlang.mjs";
import Erlang_Code from "./code.mjs";
import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

// Hand-ported, not compiled, since OTP's versions tell a missing function from an exported one by what
// is loaded. On the client a function can exist on the server without being on the page, and the module's
// $handle_undefined_function/2 mustn't run for it. They never ask the process's own error handler about
// the function or fun they're called for, since it can be what called them. It's asked, as on the BEAM,
// when the fun given to undefined_lambda/3 is a capture of a missing function.
const Erlang_Error_Handler = {
  // Raises undef with the given stacktrace entry in front of the caller's frames. Gives badarg back when
  // the entry isn't a valid one, as on the BEAM.
  // Start _raise_undef/1
  "_raise_undef/1": (entry) => {
    Interpreter.markTailCall();

    const callStack = ERTS.callStack;

    const callerEntries = callStack.boxFrames(
      callStack.snapshot(),
      callStack.maxTraceDepth(),
    );

    return Erlang["raise/3"](
      Type.atom("error"),
      Type.atom("undef"),
      Type.list([entry, ...Type.listToArray(callerEntries)]),
    );
  },
  // End _raise_undef/1
  // Deps: [:erlang.raise/3]

  // Start raise_undef_exception/3
  "raise_undef_exception/3": (module, functionName, args) => {
    Interpreter.markTailCall();

    return Erlang_Error_Handler["_raise_undef/1"](
      Type.tuple([module, functionName, args, Type.list()]),
    );
  },
  // End raise_undef_exception/3
  // Deps: [:error_handler._raise_undef/1]

  // Start undefined_function/3
  "undefined_function/3": (module, functionName, args) => {
    // Raises for a module that isn't an atom.
    Erlang_Code["ensure_loaded/1"](module);

    const moduleProxy = Interpreter.moduleProxy(module);

    if (moduleProxy !== undefined) {
      const arity = Erlang["length/1"](args);

      // Raises for a name that isn't an atom. Its answer isn't used, since it's true for the module_info/0,1
      // of a module whose info isn't on the page. A call of one would ask the process's error handler again.
      Erlang["function_exported/3"](module, functionName, arity);

      const name = Type.atomToString(functionName);
      const argsArray = Type.listToArray(args);

      if (
        !Interpreter.isUnexported(moduleProxy, `${name}/${argsArray.length}`)
      ) {
        Interpreter.markTailCall();

        // A port can't pause, so the function can't wait here. Pausable code enters the scheduler's block
        // for undefined_function/3 instead, which lets it wait.
        return Interpreter.applySync(module, functionName, args);
      }

      const call = Interpreter.defaultUndefinedFunctionCall(
        module,
        name,
        argsArray,
      );

      if (call !== null) {
        Interpreter.markTailCall();

        return Interpreter.applySync(
          module,
          Type.atom("$handle_undefined_function"),
          Type.list(call[1]),
        );
      }
    }

    Interpreter.markTailCall();

    return Erlang_Error_Handler["raise_undef_exception/3"](
      module,
      functionName,
      args,
    );
  },
  // End undefined_function/3
  // Deps: [:code.ensure_loaded/1, :erlang.function_exported/3, :erlang.length/1, :error_handler.raise_undef_exception/3]

  // Start undefined_lambda/3
  "undefined_lambda/3": (module, fun, args) => {
    // Raises for a module that isn't an atom.
    Erlang_Code["ensure_loaded/1"](module);

    Interpreter.markTailCall();

    if (
      Interpreter.moduleProxy(module) === undefined ||
      Interpreter.isMissingLambda(fun, args)
    ) {
      return Erlang_Error_Handler["_raise_undef/1"](
        Type.tuple([fun, args, Type.list()]),
      );
    }

    // Raises for a term that isn't a fun and for bad args. As in undefined_function/3, the fun can't wait
    // here, only in the scheduler's block for undefined_lambda/3.
    return Erlang["apply/2"](fun, args);
  },
  // End undefined_lambda/3
  // Deps: [:code.ensure_loaded/1, :erlang.apply/2, :error_handler._raise_undef/1]
};

export default Erlang_Error_Handler;
