"use strict";

import {Interpreter, provideDeps} from "./error_deps.mjs";

// Registers the manually ported Elixir functions that only error reporting needs.
export default class ErrorPorts {
  // The args of Interpreter.defineManuallyPortedFunction() for each function. The error bundle sets them
  // before it calls define() (see Compiler.render_ported_functions/2).
  static entries = [];

  static define() {
    ErrorPorts.entries.forEach((entry) =>
      Interpreter.defineManuallyPortedFunction(...entry),
    );
  }

  // Hands the ports the runtime's classes they use, before define() and their first use.
  static provideDeps(deps) {
    provideDeps(deps);
  }
}
