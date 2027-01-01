"use strict";

import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Logger = {
  // Runs for a message whose group leader is on another node, like a server's. OTP's function sends a
  // copy to that node's logger. The client isn't connected to any node, so the copy would be dropped,
  // with 30 KB gzipped more on every page that logs. The client still prints the message itself.
  // Start log_remote/4
  "log_remote/4": (_node, _level, _message, _metadata) => Type.atom("ok"),
  // End log_remote/4
  // Deps: []
};

export default Erlang_Logger;
