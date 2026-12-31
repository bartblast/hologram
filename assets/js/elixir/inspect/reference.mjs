"use strict";

import Inspector from "../../inspector.mjs";

const Elixir_Inspect_Reference = {
  // Hand-ported, not compiled: the runtime has this code anyway, as Kernel.inspect/2 prints with it.
  // Deps: []
  "inspect/2": (term, _opts) => {
    return Inspector.implResultWithoutOpts("Inspect.Reference", term);
  },
};

export default Elixir_Inspect_Reference;
