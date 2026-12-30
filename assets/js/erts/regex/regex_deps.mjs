"use strict";

// The runtime's classes that the regex engine's and the regex compiler's modules
// use. They're handed over instead of imported, because a script that imported
// them would carry a second copy of the runtime's state. Each of the two scripts
// holds a copy of this file and sets it on its own. The classes are unset until
// then, so the modules use them only inside functions. Inspector and Interpreter are for the engine,
// the compiler's script doesn't hand them over.
export let Bitstring = null;
export let ERTS = null;
export let Inspector = null;
export let Interpreter = null;
export let Type = null;

export function provideDeps(deps) {
  Bitstring = deps.Bitstring;
  ERTS = deps.ERTS;
  Inspector = deps.Inspector;
  Interpreter = deps.Interpreter;
  Type = deps.Type;
}
