"use strict";

import Type from "../type.mjs";
import WaitingCall from "../erts/waiting_call.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Raw_File_Io_Delayed = {
  // Opens the file without the layer, which only delays writes, and the client opens files only for
  // reading. Hand-ported, not compiled: OTP's version starts a gen_statem, which would add over 100 KB
  // (Brotli) to every page that can open a file.
  // TODO: delay the writes once the client opens files for writing (#3352).
  // Start open_layer/3
  "open_layer/3": (path, modes, _options) =>
    new WaitingCall((scheduler) =>
      scheduler.apply(
        Type.atom("raw_file_io"),
        Type.atom("open"),
        Type.list([path, modes]),
      ),
    ),
  // End open_layer/3
  // Deps: [:raw_file_io.open/2]
};

export default Erlang_Raw_File_Io_Delayed;
