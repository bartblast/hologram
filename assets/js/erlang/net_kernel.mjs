"use strict";

import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Net_Kernel = {
  // Whether the node of the process is known to understand the Unicode requests of the I/O protocol.
  // The BEAM knows it of its own node and of the ones it's connected to, and the client is never
  // connected to another node. The BEAM raises with no error_info.
  // Start dflag_unicode_io/1
  "dflag_unicode_io/1": (pid) => {
    if (!Type.isPid(pid)) {
      Interpreter.raiseBifError(
        "badarg",
        "net_kernel",
        "dflag_unicode_io",
        [pid],
        null,
      );
    }

    return Type.boolean(pid.node === ERTS.nodeTable.CLIENT_NODE);
  },
  // End dflag_unicode_io/1
  // Deps: []
};

export default Erlang_Net_Kernel;
