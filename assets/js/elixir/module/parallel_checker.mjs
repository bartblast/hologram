"use strict";

import Interpreter from "../../interpreter.mjs";
import WaitingCall from "../../erts/waiting_call.mjs";

const Elixir_Module_ParallelChecker = {
  // Only runs the function. Elixir's version then type-checks the modules the function defined, which
  // the client can't define.
  // Hand-ported, not compiled: Elixir's version brings its type checker to each page that evaluates
  // code, about 370 KB with Brotli.
  // The functions that Code runs here evaluate code, which can wait, for a message for example. The
  // scheduler's entry block of this function gives it one more argument, canWait. When it's true, it
  // returns a WaitingCall (erts/waiting_call.mjs) with the call of the function. Without it, it makes a
  // plain call.
  // Deps: []
  "verify/1": (fun, canWait) =>
    canWait
      ? new WaitingCall(
          (scheduler) => scheduler.callFun(fun, []),
          // On the server it isn't a tail call, so the frame of verify/1 stays during the call.
          (result) => result,
        )
      : Interpreter.callAnonymousFunctionSync(fun, []),
};

export default Elixir_Module_ParallelChecker;
