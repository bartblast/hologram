"use strict";

import Bitstring from "../bitstring.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Crypto = {
  // The NIF behind :crypto.strong_rand_bytes/1, which is compiled. The BEAM raises with no error_info.
  // Start strong_rand_bytes_nif/1
  "strong_rand_bytes_nif/1": (size) => {
    // The BEAM reads the size as a C int, so 2,147,483,647 is the largest one.
    if (
      !Type.isInteger(size) ||
      Type.integerToBigInt(size) < 0n ||
      Type.integerToBigInt(size) > 2_147_483_647n
    ) {
      Interpreter.raiseBifError(
        "badarg",
        "crypto",
        "strong_rand_bytes_nif",
        [size],
        null,
      );
    }

    // The BEAM returns false when it can't make the binary, and :crypto.strong_rand_bytes/1 turns that
    // into a low_entropy error. A native error would get past the rescue of the code that called it.
    // Any error counts, since Firefox throws the plain string "out of memory".
    let bytes;

    try {
      bytes = new Uint8Array(Type.integerToNumber(size));
    } catch {
      return Type.boolean(false);
    }

    // One getRandomValues() call fills at most 65,536 bytes and throws for more.
    const maxPartSize = 65_536;

    for (let offset = 0; offset < bytes.length; offset += maxPartSize) {
      crypto.getRandomValues(bytes.subarray(offset, offset + maxPartSize));
    }

    return Bitstring.fromBytes(bytes);
  },
  // End strong_rand_bytes_nif/1
  // Deps: []
};

export default Erlang_Crypto;
