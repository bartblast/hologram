"use strict";

import ERTS from "../../erts.mjs";
import Inspector from "../../inspector.mjs";
import Interpreter from "../../interpreter.mjs";
import Type from "../../type.mjs";

const Elixir_Inspect_Regex = {
  // Hand-ported, not compiled: every page that can hold a regex loads the regex engine, so the code
  // is with the engine and the runtime doesn't carry it. Without the engine a regex prints as a map,
  // since printing it must not raise. A term without a list in :opts is refused either way.
  // Deps: []
  "inspect/2": (term, opts) => {
    const regexOpts = Type.isMap(term)
      ? Type.mapGet(term, Type.atom("opts"))
      : undefined;

    if (
      regexOpts === undefined ||
      !Type.isList(regexOpts) ||
      !Type.isStruct(opts, "Inspect.Opts")
    ) {
      Interpreter.raiseFunctionClauseError("Inspect.Regex", "inspect", 2, [
        Inspector.boxedTerm(term),
        Inspector.boxedTerm(opts),
      ]);
    }

    return ERTS.isRegexLoaded()
      ? ERTS.regex.inspectImplResult(term, opts)
      : Inspector.mapImplResult(term, opts);
  },
};

export default Elixir_Inspect_Regex;
