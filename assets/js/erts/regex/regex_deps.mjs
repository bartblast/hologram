"use strict";

// The runtime's classes that the regex engine's modules use. They're handed
// over instead of imported, because a script of the engine's own that imported
// them would carry a second copy of the runtime's state. They're unset until
// the engine gets them, so the modules use them only inside functions.
export let Bitstring = null;
export let ERTS = null;
export let Type = null;

export function provideDeps(deps) {
  Bitstring = deps.Bitstring;
  ERTS = deps.ERTS;
  Type = deps.Type;
}
