"use strict";

import ERTS from "../../erts.mjs";
import Inspector from "../../inspector.mjs";

const Elixir_Inspect_Regex = {
  // Hand-ported, not compiled: every page that can hold a regex loads the regex engine, so the code
  // is with the engine and the runtime doesn't carry it. Without the engine the struct prints as a
  // map, since printing a term must not raise.
  // Deps: []
  "inspect/2": (term, opts) => {
    return ERTS.isRegexLoaded()
      ? ERTS.regex.inspectImplResult(term, opts)
      : Inspector.mapImplResult(term, opts);
  },
};

export default Elixir_Inspect_Regex;
