"use strict";

import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Rand = {
  // A draw without a seed in the process dictionary uses Math.random() and stores nothing, since the
  // compiled seed/1 and its default seed cost about 13 KB brotli and draw 17x slower. After
  // :rand.seed/1,2 a draw goes through the compiled uniform_s/1 and stores the new state, as on the
  // BEAM, so it gives the server's numbers.
  // Start uniform/0
  "uniform/0": () => {
    const seedKey = Type.atom("rand_seed");
    const undefinedAtom = Type.atom("undefined");
    const state = ERTS.processDictionary.get(seedKey);

    // The atom undefined stored under the key counts as no seed, as in the BEAM's seed_get/0.
    if (
      state === undefined ||
      Interpreter.isStrictlyEqual(state, undefinedAtom)
    ) {
      return Type.float(Math.random());
    }

    const result = Erlang_Rand["uniform_s/1"](state);
    ERTS.processDictionary.put(seedKey, Type.tupleGet(result, 1));

    return Type.tupleGet(result, 0);
  },
  // End uniform/0
  // Deps: [:rand.uniform_s/1]

  // A draw without a seed in the process dictionary uses Math.random() and stores nothing, since the
  // compiled seed/1 and its default seed cost about 13 KB brotli and draw 17x slower. After
  // :rand.seed/1,2 a draw goes through the compiled uniform_s/2 and stores the new state, as on the
  // BEAM, so it gives the server's numbers. The argument goes to uniform_s/2 unchecked then, so a
  // bad one raises its function_clause error with the state, as on the BEAM.
  // Start uniform/1
  "uniform/1": (integer) => {
    const seedKey = Type.atom("rand_seed");
    const undefinedAtom = Type.atom("undefined");
    const state = ERTS.processDictionary.get(seedKey);

    // The atom undefined stored under the key counts as no seed, as in the BEAM's seed_get/0.
    if (
      state !== undefined &&
      !Interpreter.isStrictlyEqual(state, undefinedAtom)
    ) {
      const result = Erlang_Rand["uniform_s/2"](integer, state);
      ERTS.processDictionary.put(seedKey, Type.tupleGet(result, 1));

      return Type.tupleGet(result, 0);
    }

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
  // Deps: [:rand.uniform_s/2]
};

export default Erlang_Rand;
