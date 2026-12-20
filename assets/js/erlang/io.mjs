"use strict";

import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Io = {
  // The BEAM answers :unicode only when started with +pc unicode, which the
  // client has no way to be.
  // Start printable_range/0
  "printable_range/0": () => Type.atom("latin1"),
  // End printable_range/0
  // Deps: []
};

export default Erlang_Io;
