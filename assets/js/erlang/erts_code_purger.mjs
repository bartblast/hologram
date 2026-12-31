"use strict";

import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

// On the BEAM these ask a process of their own, which checks one process after another while they all
// run. Here nothing else runs during the call, so there's no such process.

const Erlang_Erts_Code_Purger = {
  // Ends the loading of a module that has an on_load function, by whether the function gave ok. Terms of
  // other types crash the purger's process on the BEAM, and the caller waits forever, as it does for a
  // module that isn't being loaded.
  // Start finish_after_on_load/2
  "finish_after_on_load/2": (module, isKept) => {
    if (
      !Type.isAtom(module) ||
      !Type.isBoolean(isKept) ||
      !ERTS.codeLoader.hasPendingCode(Type.atomToString(module))
    ) {
      Interpreter.raiseBifError(
        "badarg",
        "erts_code_purger",
        "finish_after_on_load",
        [module, isKept],
      );
    }

    ERTS.codeLoader.finishOnLoad(
      Type.atomToString(module),
      Type.isTrue(isKept),
    );

    return Type.atom("ok");
  },
  // End finish_after_on_load/2
  // Deps: []

  // Returns {HadOldCode, DidKill}. The caller is killed too when it runs the old code.
  // Start purge/1
  "purge/1": (module) => {
    if (!Type.isAtom(module)) {
      Interpreter.raiseFunctionClauseError("erts_code_purger", "purge", 1, [
        module,
      ]);
    }

    const name = Type.atomToString(module);
    const hadOldCode = ERTS.codeTable.hasOldCode(name);

    return Type.tuple([
      Type.boolean(hadOldCode),
      Type.boolean(ERTS.codeTable.purge(name)),
    ]);
  },
  // End purge/1
  // Deps: []

  // A term that isn't an atom crashes the purger's process on the BEAM, and the caller waits forever.
  // Start soft_purge/1
  "soft_purge/1": (module) => {
    if (!Type.isAtom(module)) {
      Interpreter.raiseBifError("badarg", "erts_code_purger", "soft_purge", [
        module,
      ]);
    }

    return Type.boolean(ERTS.codeTable.softPurge(Type.atomToString(module)));
  },
  // End soft_purge/1
  // Deps: []
};

export default Erlang_Erts_Code_Purger;
