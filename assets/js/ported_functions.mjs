"use strict";

import Interpreter from "./interpreter.mjs";

// Registers the manually ported Elixir functions, except the data layer's, which are defined in
// data_layer.mjs, and the ones that only error reporting needs, which the error bundle defines (see
// elixir/error_ports.mjs).
export default class PortedFunctions {
  // The args of Interpreter.defineManuallyPortedFunction() for each function. The runtime script sets
  // them before the runtime starts (see Compiler.render_ported_functions/2).
  static entries = [];

  static define() {
    PortedFunctions.entries.forEach((entry) =>
      Interpreter.defineManuallyPortedFunction(...entry),
    );
  }
}
