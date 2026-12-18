"use strict";

import Erlang from "./erlang.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

// OTP writes the whole module in Erlang, so its functions are compiled from bytecode. Only filter/2 keeps its port: the
// compiled version overflows the JS stack on version 2 sets of a few thousand elements, until compiled code can pause
// (#2304). The port takes only version 2 sets.

const Erlang_Sets = {
  // Start filter/2
  "filter/2": (fun, set) => {
    if (!Type.isAnonymousFunction(fun) || fun.arity !== 1 || !Type.isMap(set)) {
      Interpreter.raiseFunctionClauseError("sets", "filter", 2, [fun, set]);
    }

    const predicate = ([key, _value]) => {
      const result = Interpreter.callAnonymousFunctionSync(fun, [key]);

      if (!Type.isBoolean(result)) {
        Erlang["error/1"](Type.tuple([Type.atom("bad_filter"), result]));
      }

      return Type.isTrue(result);
    };

    return Type.map(Type.mapEntries(set).filter(predicate));
  },
  // End filter/2
  // Deps: [:erlang.error/1]

  // Start async filter/2
  "filter@async/2": async (fun, set) => {
    if (!Type.isAnonymousFunction(fun) || fun.arity !== 1 || !Type.isMap(set)) {
      Interpreter.raiseFunctionClauseError("sets", "filter", 2, [fun, set]);
    }

    const entries = [];

    for (const entry of Type.mapEntries(set)) {
      const result = await Interpreter.asyncCallAnonymousFunction(fun, [
        entry[0],
      ]);

      if (!Type.isBoolean(result)) {
        Erlang["error/1"](Type.tuple([Type.atom("bad_filter"), result]));
      }

      if (Type.isTrue(result)) {
        entries.push(entry);
      }
    }

    return Type.map(entries);
  },
  // End async filter/2
};

export default Erlang_Sets;
