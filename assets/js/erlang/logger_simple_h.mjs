"use strict";

import ERTS from "../erts.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Logger_Simple_H = {
  // Runs when a log handler fails on a message about such a failure (see logger_server:do_internal_log/4).
  // OTP's function sends the event to the handler's process, or prints the time and the message when it
  // isn't there. Nothing on the client starts that process, so this always prints, with the whole event in
  // Erlang syntax. Compiled, the function would bring in OTP's formatter, calendar and re.
  // Start log/2
  "log/2": (event, _config) => {
    ERTS.standardDevices.display(event);

    return Type.atom("ok");
  },
  // End log/2
  // Deps: []
};

export default Erlang_Logger_Simple_H;
