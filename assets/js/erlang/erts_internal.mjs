"use strict";

import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Erts_Internal = {
  // Start cmp_term/2
  "cmp_term/2": (term1, term2) => {
    return Type.integer(Interpreter.compareTermsExactly(term1, term2));
  },
  // End cmp_term/2
  // Deps: []

  // Start perf_counter_unit/0
  "perf_counter_unit/0": () => {
    return Type.integer(1_000_000_000n);
  },
  // End perf_counter_unit/0
  // Deps: []

  // Start time_unit/0
  "time_unit/0": () => {
    return Type.integer(1_000_000_000n);
  },
  // End time_unit/0
  // Deps: []
};

export default Erlang_Erts_Internal;
