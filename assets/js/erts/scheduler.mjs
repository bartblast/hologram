"use strict";

import HologramInterpreterError from "../errors/interpreter_error.mjs";
import Process from "./process.mjs";

// Runs processes on the main thread with a trampoline: compiled code is split into blocks at its
// call sites, and the loop in run() calls one block after another, so a process's calls live on its
// own stack instead of the JS stack.
//
// The block contract compiled code follows:
// 1. A block is a JS function with no parameters. It reads its arguments from the register file
//    Scheduler.state.x (x[0] is x0) and returns the next block to run.
// 2. Scheduler.state is {process, stack, x}: the running process, its stack and the register file.
//    The loop sets process and stack when it switches a process in. The object and the x array are
//    never replaced, so compiled code may keep them in a local.
// 3. A call pushes what the caller needs after the call (saved values, then its continuation block)
//    on state.stack and returns the callee's entry block. A return puts the result in x[0] and
//    returns state.stack.pop(), the caller's continuation. The frame layout is the compiled code's
//    choice: the runtime only places the bottom entry, the exit block, which compiled code pops like
//    any continuation.
// 4. When a process's first function returns, the exit block records x[0] as the process's result,
//    marks it done and returns null, which ends the loop for that process.
// 5. Registers aren't kept when a process is switched out. A process is switched out only when it
//    ends, so the loop never saves them, and they are cleared when the loop ends.
//
// A block that throws fails its process, with the thrown value as its error. A block that returns
// null or undefined without ending its process is a runtime bug, which fails the process too.
//
// Hot state lives in module-level constants and lets rather than static private fields, which
// esbuild's target turns into WeakMap lookups.

const state = {process: null, stack: null, x: []};

// Taking from the front is O(1) amortized: queueHead moves forward, and the taken entries are
// dropped once they are more than half of the array.
const queue = [];
let queueHead = 0;

let running = false;

function exitBlock() {
  const process = state.process;
  process.result = state.x[0];
  process.status = "done";

  return null;
}

function failProcess(process, error) {
  process.status = "failed";
  process.next = null;
  process.error = error;
}

function takeFromQueue() {
  const process = queue[queueHead];
  queue[queueHead] = undefined;
  ++queueHead;

  if (queueHead === queue.length) {
    queue.length = 0;
    queueHead = 0;
  } else if (queueHead * 2 > queue.length) {
    queue.splice(0, queueHead);
    queueHead = 0;
  }

  return process;
}

export default class Scheduler {
  static state = state;

  static reset() {
    queue.length = 0;
    queueHead = 0;
    running = false;
    state.process = null;
    state.stack = null;
    state.x.length = 0;
  }

  // Runs the queued processes until none is left. A call made while the loop already runs, from JS
  // that a block calls, returns at once: the running loop takes whatever got queued.
  static run() {
    if (running) {
      return;
    }

    running = true;

    try {
      while (queueHead < queue.length) {
        const process = takeFromQueue();

        // Switching the process in. Anything else that has to follow the running process goes here
        // and in the switch out below.
        state.process = process;
        state.stack = process.stack;

        const values = process.x;

        if (values !== null) {
          const x = state.x;

          for (let i = 0; i < values.length; ++i) {
            x[i] = values[i];
          }

          process.x = null;
        }

        let block = process.next;
        process.next = null;
        process.status = "running";

        try {
          while (block !== null && block !== undefined) {
            block = block();
          }

          if (process.status === "running") {
            failProcess(
              process,
              new HologramInterpreterError(
                `a block returned ${block} without ending its process`,
              ),
            );
          }
        } catch (error) {
          failProcess(process, error);
        }

        if (process.status === "done" || process.status === "failed") {
          process.stack = null;
        }

        // Switching the process out.
        state.process = null;
        state.stack = null;
      }
    } finally {
      running = false;
      state.process = null;
      state.stack = null;
      state.x.length = 0;
    }
  }

  // Starts a process that runs entry with args in x[0..], and returns it.
  static spawn(entry, args) {
    const process = new Process(entry, args);
    process.stack.push(exitBlock);
    queue.push(process);

    return process;
  }
}
