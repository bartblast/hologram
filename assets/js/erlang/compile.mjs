"use strict";

import Interpreter from "../interpreter.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Compile = {
  // Raises undef, as a server without the compiler app does. qlc:string_to_handle/1,2,3 checks its
  // query with this function, and falls back to erl_lint when the call raises.
  // Hand-ported, not compiled: OTP's version calls most compiler passes by a module name in a
  // variable, so they aren't on the page, and it returns an error instead of raising. It would also
  // add over 600 KB gzipped to every page that can reach it.
  // TODO: run the compiler here, once the client has it (#2330).
  // Start noenv_forms/2
  "noenv_forms/2": (forms, options) =>
    // Not raiseUndefinedFunctionError(), which would leave the port's own frame in the stacktrace.
    Interpreter.raiseBifError(
      "undef",
      "compile",
      "noenv_forms",
      [forms, options],
      null,
    ),
  // End noenv_forms/2
  // Deps: []
};

export default Erlang_Compile;
