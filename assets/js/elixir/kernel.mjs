"use strict";

import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// Hand-ported, not compiled: Elixir's version would add about 80 KB (Brotli) to every page. About
// 57 KB of that is what :io_lib.format/2 brings, the rest is Inspect itself.
const Elixir_Kernel = {
  // Deps: [Kernel.inspect/2]
  "inspect/1": (term) => {
    return Elixir_Kernel["inspect/2"](term, Type.keywordList());
  },

  "inspect/2": (term, opts) => {
    if (!Type.isList(opts)) {
      Interpreter.raiseFunctionClauseError("Kernel", "inspect", 2, [
        term,
        opts,
      ]);
    }

    return Type.bitstring(Interpreter.inspect(term, opts));
  },
};

export default Elixir_Kernel;
