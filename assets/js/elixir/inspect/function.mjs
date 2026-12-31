"use strict";

import Inspector from "../../inspector.mjs";

const Elixir_Inspect_Function = {
  // Hand-ported, not compiled: the runtime has this code anyway, as Kernel.inspect/2 prints with it.
  // Deps: []
  "inspect/2": (term, _opts) => {
    return Inspector.implResultWithoutOpts("Inspect.Function", term);
  },
};

export default Elixir_Inspect_Function;
