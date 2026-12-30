"use strict";

import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Beam_Lib = {
  // The browser has no file system yet, so there's no .erlang.crypt file to take the key from.
  // Hand-ported, not compiled: OTP's version evaluates the file, which would add Erlang's evaluator
  // and qlc, over 300 KB gzipped, to every page that can reach it.
  // TODO: look for the file in the client's file system, once it has one (#1532).
  // Start crypto_key_fun_from_file/0
  "crypto_key_fun_from_file/0": () => Type.atom("error"),
  // End crypto_key_fun_from_file/0
  // Deps: []
};

export default Erlang_Beam_Lib;
