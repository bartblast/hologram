"use strict";

import InspectAlgebra from "../../inspect_algebra.mjs";

const Elixir_Inspect_Algebra = {
  // Hand-ported, not compiled: the runtime has this code anyway, as Kernel.inspect/2 prints with it.
  // Deps: []
  "format/2": (doc, width) => {
    return InspectAlgebra.formatToIodata(doc, width);
  },
};

export default Elixir_Inspect_Algebra;
