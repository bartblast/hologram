"use strict";

import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_File = {
  // Start native_name_encoding/0
  "native_name_encoding/0": () => Type.atom("utf8"),
  // End native_name_encoding/0
  // Deps: []
};

export default Erlang_File;
