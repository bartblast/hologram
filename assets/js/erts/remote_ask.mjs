"use strict";

// What a hand-ported function returns in place of its result when only another slot can tell or do it. Only
// the ports defined with Interpreter.defineAskingPort() return one, and only when their last JS argument,
// canWait, is true. Their entry blocks, which askingPortEntry() in erts/scheduler.mjs makes, ask the slot
// and make the port's result. Ports make it with Scheduler.remoteAsk().
//
// Fields:
// - slot: the slot to ask, which can have a process (see Threads.canHaveProcess()).
// - op: the name of the handler that answers there (see RemoteProcesses.askHandlers).
// - args: an array with the terms that the handler gets.
// - finish: a function that's given the term that the handler returned, and returns the port's result.
//   Without one that term is the result. An error that the handler throws goes on to the port's caller.
export default class RemoteAsk {
  constructor(slot, op, args, finish = null) {
    this.slot = slot;
    this.op = op;
    this.args = args;
    this.finish = finish;
  }
}
