"use strict";

import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Rand = {
  // TODO: Erlang docs say that "state in the process dictionary" is used
  // Start uniform/0
  "uniform/0": () => {
    return Type.float(Math.random());
  },
  // End uniform/0
  // Deps: []

  // TODO: Erlang docs say that "state in the process dictionary" is used
  // Start uniform/1
  "uniform/1": (integer) => {
    if (
      !Type.isInteger(integer) ||
      Interpreter.compareTerms(integer, Type.integer(0)) < 1
    ) {
      // The server's clause mismatch reports :rand.uniform_s/2 with the
      // seed state as the second argument, which the client cannot mirror,
      // so the frame carries the bare arity.
      Interpreter.raiseFunctionClauseError("rand", "uniform_s", 2);
    }

    // Draws uniformly from [0, N) with BigInt rejection sampling, so integers
    // outside the JS number range get every value with equal chance.
    const maxDraw = Type.integerToBigInt(integer) - 1n;

    if (maxDraw === 0n) {
      return Type.integer(1n);
    }

    const bitLength = maxDraw.toString(2).length;
    const topChunkBits = bitLength % 32 || 32;
    let draw;

    do {
      draw = 0n;

      for (
        let chunkBits = topChunkBits, remaining = bitLength;
        remaining > 0;
        remaining -= chunkBits, chunkBits = 32
      ) {
        const chunk = Math.floor(Math.random() * 2 ** chunkBits);
        draw = (draw << BigInt(chunkBits)) | BigInt(chunk);
      }
    } while (draw > maxDraw);

    return Type.integer(draw + 1n);
  },
  // End uniform/1
  // Deps: []
};

export default Erlang_Rand;
