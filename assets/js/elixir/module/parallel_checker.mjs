"use strict";

import Interpreter from "../../interpreter.mjs";

const Elixir_Module_ParallelChecker = {
  // Only runs the function. Elixir's version then type-checks the modules the function defined, which
  // the client can't define.
  // Hand-ported, not compiled: Elixir's version brings its type checker to each page that evaluates
  // code, about 370 KB with Brotli.
  // The function can't wait for a task, and needs no version that can: Code runs only :elixir's eval
  // functions here, which the client doesn't have.
  // Deps: []
  "verify/1": (fun) => Interpreter.callAnonymousFunctionSync(fun, []),
};

export default Elixir_Module_ParallelChecker;
