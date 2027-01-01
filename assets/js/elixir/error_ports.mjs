"use strict";

import {Interpreter, provideDeps} from "./error_deps.mjs";
import * as ManuallyPortedElixirErlangError from "./erlang_error.mjs";
import * as ManuallyPortedElixirFunctionClauseError from "./function_clause_error.mjs";
import * as ManuallyPortedElixirProtocolUndefinedError from "./protocol/undefined_error.mjs";

// Registers the manually ported Elixir functions that only error reporting needs.
export default class ErrorPorts {
  static define() {
    Interpreter.defineManuallyPortedFunction(
      "ErlangError",
      "normalize/2",
      "public",
      ManuallyPortedElixirErlangError["normalize/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "FunctionClauseError",
      "blame/2",
      "public",
      ManuallyPortedElixirFunctionClauseError["blame/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "FunctionClauseError",
      "message/1",
      "public",
      ManuallyPortedElixirFunctionClauseError["message/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Protocol.UndefinedError",
      "message/1",
      "public",
      ManuallyPortedElixirProtocolUndefinedError["message/1"],
    );
  }

  // Hands the ports the runtime's classes they use, before define() and their first use.
  static provideDeps(deps) {
    provideDeps(deps);
  }
}
