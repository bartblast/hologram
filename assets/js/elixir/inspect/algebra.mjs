"use strict";

import InspectAlgebra from "../../inspect_algebra.mjs";
import Inspector from "../../inspector.mjs";
import Interpreter from "../../interpreter.mjs";
import Type from "../../type.mjs";

// Hand-ported, not compiled: the runtime has the code anyway, as Kernel.inspect/2 prints with it.
const Elixir_Inspect_Algebra = {
  // Only options with a color need the dep, so it's in a bundle only when its code can pass
  // syntax_colors (see Hologram.Compiler.FixedOptions).
  // Deps: [:io._format_ansi_fragment/1]
  "color_doc/3": (doc, colorKey, opts) => {
    const optionName = Type.atom("syntax_colors");

    if (
      !InspectAlgebra.isDoc(doc) ||
      !Type.isStruct(opts, "Inspect.Opts") ||
      !Type.mapHas(opts, optionName)
    ) {
      Interpreter.raiseFunctionClauseError("Inspect.Algebra", "color_doc", 3, [
        Inspector.boxedTerm(doc),
        colorKey,
        Inspector.boxedTerm(opts),
      ]);
    }

    return InspectAlgebra.colorDoc(
      doc,
      colorKey,
      Type.mapGet(opts, optionName),
    );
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
