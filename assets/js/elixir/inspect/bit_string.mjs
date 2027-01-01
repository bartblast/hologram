"use strict";

import Inspector from "../../inspector.mjs";

// Hand-ported, not compiled: the runtime has this code anyway, as Kernel.inspect/2 prints with it.
// Deps: []
const inspect = (term, opts) => {
  return Inspector.implResult("Inspect.BitString", term, opts);
};

export {inspect as "inspect/2"};
