"use strict";

// What a hand-ported function returns in place of its result when it has to wait for another call. Only
// the ports whose scheduler entry blocks waitingPortEntry() in erts/scheduler.mjs makes return one, and
// only when their last JS argument, canWait, is true. The block makes the call and the port's result.
//
// Fields:
// - enter: a function that starts the call. It's given the scheduler, and returns what the
//   scheduler's apply() or callFun() returns, so it runs as the end of a block.
// - finish: a function that's given the result of the call, and returns the port's result, or another
//   WaitingCall. Without one the call is a tail call: the port's call stack frame is dropped first, and
//   the result of the call is the port's.
export default class WaitingCall {
  constructor(enter, finish = null) {
    this.enter = enter;
    this.finish = finish;
  }
}
