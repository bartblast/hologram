"use strict";

import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Inet_Config = {
  // A browser has no resolver files, so there's nothing to load.
  // Hand-ported, not compiled: OTP's version reads the files and tells the inet_db process, which the
  // client doesn't run.
  // Start do_load_resolv/2
  "do_load_resolv/2": (_osType, _distMode) => {
    return Type.atom("ok");
  },
  // End do_load_resolv/2
  // Deps: []
};

export default Erlang_Inet_Config;
