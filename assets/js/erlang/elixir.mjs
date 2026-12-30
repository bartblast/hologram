"use strict";

import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Elixir = {
  // Takes the frames of the process's current stacktrace off the stacktrace of an error raised by
  // evaluated code. Both lists start with the outermost frame.
  // Start drop_common/3
  "drop_common/3": (current, pruned, toDrop) => {
    // With client stacktraces off the current stacktrace is empty, which it never is on the BEAM.
    // The only frame there can be is then the one that names the function an undef error is about, so
    // it has to stay.
    if (Type.isEmptyList(current)) {
      return pruned;
    }

    const prunedFrames = Type.listToArray(pruned);

    let index = 0;

    for (const frame of Type.listToArray(current)) {
      if (
        index < prunedFrames.length &&
        Interpreter.isStrictlyEqual(frame, prunedFrames[index])
      ) {
        ++index;
      }
    }

    if (index < prunedFrames.length) {
      const isAnyCommon = index > 0;
      const module = Type.tupleGet(prunedFrames[index], 0);

      if (
        (!isAnyCommon && Type.isTrue(toDrop)) ||
        Interpreter.isStrictlyEqual(module, Type.atom("elixir"))
      ) {
        ++index;
      }
    }

    return Type.list(prunedFrames.slice(index));
  },
  // End drop_common/3
  // Deps: []
};

export default Erlang_Elixir;
