"use strict";

// How many reductions a process can use before the others get their turn, as on the BEAM.
export const SLICE = 4000;

// The reductions the running process, or the root process, has left in its slice (see the header of
// scheduler.mjs). Compiled code gets this object as Interpreter.reductions, and may keep it in a constant,
// since it's never replaced. It's in a module of its own, without imports, because Interpreter and the
// scheduler import each other, so neither can read a field of the other while the modules load.
export default {n: SLICE};
