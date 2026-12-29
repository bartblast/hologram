"use strict";

import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

// What the Elixir compiler makes of the dot operator when it can't tell a map from a module. These are
// ported for the bundle size: compiled, they bring in :io_lib.format/2, which added 58 KB (Brotli) to
// the runtime of the pages benchmark. They only need it to warn about a map.field call on a module and
// a module.function() call on a map. The client doesn't warn.

const Erlang_Elixir_Erl_Pass = {
  // TODO: in #2995, let the function this calls wait for a message in pausable code. A port can't
  // pause, so it can't wait. In an action, the async version of the port awaits a task.
  // Start no_parens_remote/2
  "no_parens_remote/2": (left, right) => {
    if (Type.isAtom(left) && !Type.isBoolean(left) && !Type.isNil(left)) {
      return Type.tuple([
        Type.atom("ok"),
        Interpreter.applySync(left, right, Type.list()),
      ]);
    }

    const reason = Type.isMap(left)
      ? [Type.atom("badkey"), right, left]
      : [Type.atom("badmap"), left];

    return Type.tuple([Type.atom("error"), Type.tuple(reason)]);
  },
  // End no_parens_remote/2
  // Deps: []

  // Start async no_parens_remote/2
  "no_parens_remote@async/2": async (left, right) => {
    if (Type.isAtom(left) && !Type.isBoolean(left) && !Type.isNil(left)) {
      return Type.tuple([
        Type.atom("ok"),
        await Interpreter.asyncApply(left, right, Type.list()),
      ]);
    }

    return Erlang_Elixir_Erl_Pass["no_parens_remote/2"](left, right);
  },
  // End async no_parens_remote/2

  // Start parens_map_field/2
  "parens_map_field/2": (_key, value) => value,
  // End parens_map_field/2
  // Deps: []
};

export default Erlang_Elixir_Erl_Pass;
