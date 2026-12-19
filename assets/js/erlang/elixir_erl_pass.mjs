"use strict";

import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

// What the Elixir compiler makes of the dot operator when it can't tell a map from a module. The
// server also warns about a map.field call on a module and a module.function() call on a map, once
// per place. The client doesn't, like the dot operator of code encoded from IR.

const Erlang_Elixir_Erl_Pass = {
  // Start no_parens_remote/2
  "no_parens_remote/2": (left, right) => {
    if (Type.isAtom(left) && !Type.isBoolean(left) && !Type.isNil(left)) {
      return Type.tuple([
        Type.atom("ok"),
        Interpreter.dotOperator(left, right),
      ]);
    }

    const reason = Type.isMap(left)
      ? [Type.atom("badkey"), right, left]
      : [Type.atom("badmap"), left];

    return Type.tuple([Type.atom("error"), Type.tuple(reason)]);
  },
  // End no_parens_remote/2
  // Deps: []

  // Start parens_map_field/2
  "parens_map_field/2": (_key, value) => {
    return value;
  },
  // End parens_map_field/2
  // Deps: []
};

export default Erlang_Elixir_Erl_Pass;
