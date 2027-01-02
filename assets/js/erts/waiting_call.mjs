"use strict";

// What a hand-ported function returns in place of its result when it has to wait for another call. Two
// kinds of ports return one. The ones whose scheduler entry blocks waitingPortEntry() in
// erts/scheduler.mjs makes do it only when their last JS argument, canWait, is true. The ones defined
// with Interpreter.defineWaitingPort() do it in place of a promise, and run only in code that can wait.
// The block makes the call and the port's result.
//
// Fields:
// - enter: a function that starts the call. It's given the scheduler, and returns what the
//   scheduler's apply() or callFun() returns, so it runs as the end of a block. For a step that is a
//   function of its own on the server, it returns what the scheduler's waitingStep() returns.
// - finish: a function that's given the result of the call, and returns the port's result, or another
//   WaitingCall. Without one the call is a tail call: the port's call stack frame is dropped first, and
//   the result of the call is the port's.
// - recover: a function that's given the error (a HologramBoxedError) the call ended with, and returns
//   what finish may return, or throws the error again. It isn't given an error of finish, and it needs
//   a finish next to it. Without one an error of the call goes on to the port's caller.
export default class WaitingCall {
  constructor(enter, finish = null, recover = null) {
    this.enter = enter;
    this.finish = finish;
    this.recover = recover;
  }
}
