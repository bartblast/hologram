"use strict";

import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Erts_Debug = {
  // Start same/2
  "same/2": (left, right) => {
    // Whether the BEAM has only one copy of the term, as an immediate or a shared one, while the
    // client may build it twice.
    const hasSingleCopyOnBeam = (term) => {
      if (Type.isTuple(term)) {
        return Type.tupleSize(term) === 0;
      }

      if (Type.isPid(term)) {
        return ERTS.nodeTable.isLocal(term.node, term.segments[2]);
      }

      if (Type.isPort(term)) {
        return ERTS.nodeTable.isLocal(term.node, term.segments[1]);
      }

      return Type.isAnonymousFunction(term) && term.capturedModule !== null;
    };

    // Two integers past 60 bits built apart are the same here but not on the BEAM, since JS can't
    // tell two equal bigints apart. So are &my_fun/1 and &MyModule.my_fun/1 inside MyModule, since
    // compiled Elixir code builds the same capture for both.
    return Type.boolean(
      left === right ||
        (hasSingleCopyOnBeam(left) && Interpreter.isStrictlyEqual(left, right)),
    );
  },
  // End same/2
  // Deps: []
};

export default Erlang_Erts_Debug;
