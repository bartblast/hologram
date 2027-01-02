"use strict";

import Interpreter from "../interpreter.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Ram_File = {
  // OTP's version opens a port of a driver, which the client doesn't have.
  // TODO: open files in memory (#3353).
  // Start open/2
  "open/2": (_data, _modes) =>
    Interpreter.raiseNotYetPortedError("file", "open", 2, "the :ram mode"),
  // End open/2
  // Deps: []
};

export default Erlang_Ram_File;
