"use strict";

import Inspector from "../../inspector.mjs";

// Hand-ported, not compiled: the runtime has this code anyway, as Kernel.inspect/2 prints with it.
// Deps: []
const inspect = (term, _opts) => {
  return Inspector.implResultWithoutOpts("Inspect.Reference", term);
};

export {inspect as "inspect/2"};
