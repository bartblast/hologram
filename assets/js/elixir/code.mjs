"use strict";

import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

const Elixir_Code = {
  // This function is simplified - it returns either {:module, MyModule} or {:error, :nofile}.
  // Hand-ported, not compiled: for a missing module Elixir's version asks :erlang.process_info/2 for
  // the error handler, which the client's port doesn't give (#2312).
  // Deps: [:code.ensure_loaded/1]
  "ensure_compiled/1": (module) => {
    if (!Type.isAtom(module)) {
      Interpreter.raiseFunctionClauseError("Code", "ensure_compiled", 1, [
        module,
      ]);
    }

    return Erlang_Code["ensure_loaded/1"](module);
  },
};

export default Elixir_Code;
