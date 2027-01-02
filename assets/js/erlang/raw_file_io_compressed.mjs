"use strict";

import Interpreter from "../interpreter.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Raw_File_Io_Compressed = {
  // Hand-ported, not compiled: OTP's version starts a gen_statem, which would add over 100 KB (Brotli)
  // to every page that can open a file.
  // TODO: open compressed files (#3353).
  // Start open_layer/3
  "open_layer/3": (_path, _modes, _options) =>
    Interpreter.raiseNotYetPortedError(
      "file",
      "open",
      2,
      "the :compressed, :compressed_one and {:zstd, opts} modes",
    ),
  // End open_layer/3
  // Deps: []
};

export default Erlang_Raw_File_Io_Compressed;
