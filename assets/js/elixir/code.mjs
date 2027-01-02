"use strict";

import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// This function is simplified - it returns either {:module, MyModule} or {:error, :nofile}.
// Hand-ported, not compiled, since Elixir's version adds about 5 KB gzipped to a page that calls it:
// for a missing module it asks :erlang.process_info/2 for the error handler, to wait for a module that
// is still being compiled, which the client never does.
// Deps: [:code.ensure_loaded/1]
const ensureCompiled = (module) => {
  if (!Type.isAtom(module)) {
    Interpreter.raiseFunctionClauseError("Code", "ensure_compiled", 1, [
      module,
    ]);
  }

  return Erlang_Code["ensure_loaded/1"](module);
};

export {ensureCompiled as "ensure_compiled/1"};
