"use strict";

import Interpreter from "../interpreter.mjs";

// Every ProcessExit, for is().
const exits = new WeakSet();

// Thrown to stop the code of the running process once an exit signal has ended that process, with
// the exit reason as a term. No Elixir or Erlang code can catch it, and no after block runs for it,
// so it isn't a HologramBoxedError.
export default class ProcessExit extends Error {
  constructor(reason) {
    super(ProcessExit.#message(reason));
    this.name = "ProcessExit";
    exits.add(this);

    // Non-enumerable for the same reason as the fields of HologramBoxedError: the browser leaves the
    // message out when it reports an uncaught error that has enumerable ones.
    Object.defineProperty(this, "reason", {
      value: reason,
      writable: true,
      configurable: true,
    });
  }

  // Whether a thrown value is a ProcessExit. JS code can throw anything, and checking the class of a
  // proxy runs the app's code, which can throw. Looking the value up doesn't run any, and a proxy
  // around a ProcessExit isn't one.
  static is(value) {
    return exits.has(value);
  }

  // Inspecting runs transpiled Elixir, which can raise on a term that resists it. The process has to
  // end all the same.
  static #message(reason) {
    try {
      return `** (exit) ${Interpreter.inspect(reason)}`;
    } catch {
      return "** (exit) a reason that can't be inspected";
    }
  }
}
