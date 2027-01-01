"use strict";

// The runtime's classes that the ports of error functions use (see ErrorPorts). They're handed over
// instead of imported, because a script of its own that imported them would carry a second copy of
// the runtime's state. The classes are unset until then, so the ports use them only inside functions.
export let Bitstring = null;
export let HologramBoxedError = null;
export let Interpreter = null;
export let Type = null;
export let WaitingCall = null;

export function provideDeps(deps) {
  Bitstring = deps.Bitstring;
  HologramBoxedError = deps.HologramBoxedError;
  Interpreter = deps.Interpreter;
  Type = deps.Type;
  WaitingCall = deps.WaitingCall;
}
