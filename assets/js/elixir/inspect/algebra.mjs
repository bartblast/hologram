"use strict";

import InspectAlgebra from "../../inspect_algebra.mjs";
import Inspector from "../../inspector.mjs";
import Interpreter from "../../interpreter.mjs";
import Type from "../../type.mjs";

// Hand-ported, not compiled: the runtime has the code of all but color_doc/3 anyway, as
// Kernel.inspect/2 prints with it.
const Elixir_Inspect_Algebra = {
  // The client prints without colors, so the document stays as it is, and IO.ANSI isn't needed.
  // Deps: []
  "color_doc/3": (doc, colorKey, opts) => {
    if (!InspectAlgebra.isDoc(doc) || !Type.isStruct(opts, "Inspect.Opts")) {
      Interpreter.raiseFunctionClauseError("Inspect.Algebra", "color_doc", 3, [
        doc,
        colorKey,
        opts,
      ]);
    }

    return doc;
  },

  // Deps: []
  "format/2": (doc, width) => {
    return InspectAlgebra.formatToIodata(doc, width);
  },

  // Deps: []
  "to_doc/2": (term, opts) => {
    return Inspector.toDocWithOpts(term, opts).doc;
  },

  // Deps: []
  "to_doc_with_opts/2": (term, opts) => {
    const result = Inspector.toDocWithOpts(term, opts);

    return Type.tuple([result.doc, result.opts]);
  },
};

export default Elixir_Inspect_Algebra;
