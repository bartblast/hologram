"use strict";

import Inspector from "../../inspector.mjs";

const Elixir_Inspect_BitString = {
  // Hand-ported, not compiled: the runtime has this code anyway, as Kernel.inspect/2 prints with it.
  // Deps: []
  "inspect/2": (term, opts) => {
    return Inspector.implResult("Inspect.BitString", term, opts);
  },
};

export default Elixir_Inspect_BitString;
