"use strict";

import Interpreter from "../../interpreter.mjs";

// Only runs the function. Elixir's version then type-checks the modules the function defined, which
// the client can't define.
// Hand-ported, not compiled: Elixir's version brings its type checker to each page that evaluates
// code, about 370 KB with Brotli.
// The function can't wait for a task, and needs no version that can: the functions Code runs here
// evaluate or compile Elixir code, which the client can't do, so there is nothing to wait for.
// Deps: []
const verify = (fun) => Interpreter.callAnonymousFunctionSync(fun, []);

export {verify as "verify/1"};
