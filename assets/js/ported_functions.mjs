"use strict";

import Interpreter from "./interpreter.mjs";

// Registers the manually ported Elixir functions, except the ones that only error reporting needs, which
// the error bundle defines (see elixir/error_ports.mjs).
export default class PortedFunctions {
  // The digest of the names of the functions in the entries, by which the server tells whether its
  // build's runtime defines others (see Compiler.ported_functions_digest/1). Set with the entries.
  static digest = null;

  // The args of Interpreter.defineManuallyPortedFunction() for each function. The runtime script sets
  // them before the runtime starts (see Compiler.render_ported_functions/2).
  static entries = [];

  static define() {
    PortedFunctions.entries.forEach((entry) =>
      Interpreter.defineManuallyPortedFunction(...entry),
    );
  }

  // Whether the runtime has no entry for one of the given functions, named like "String.trim/1".
  static lacksAny(names) {
    const ownNames = new Set(
      PortedFunctions.entries.map(([module, key]) => `${module}.${key}`),
    );

    return names.some((name) => !ownNames.has(name));
  }
}
