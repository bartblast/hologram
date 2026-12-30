"use strict";

import Inspector from "../../inspector.mjs";

const Elixir_Inspect_Any = {
  // Hand-ported, not compiled: Elixir's calls __info__/1 of a module known only at run time, so the
  // compiler can't tell whose field names to ship. The client has the names in its struct types.
  // Deps: [Inspect.Map.inspect_as_struct/4]
  "inspect/2": (term, opts) => {
    return Inspector.anyImplResult(term, opts);
  },
};

export default Elixir_Inspect_Any;
