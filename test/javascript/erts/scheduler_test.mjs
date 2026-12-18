"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import HologramInterpreterError from "../../../assets/js/errors/interpreter_error.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";

defineRuntimeGlobals();

const state = Scheduler.state;
const x = state.x;

// Returns its argument.
function identity() {
  return state.stack.pop();
}

describe("Scheduler", () => {
  beforeEach(() => {
    Scheduler.reset();
  });

  it("runs a function that returns its argument", () => {
    const process = Scheduler.spawn(identity, [123]);

    Scheduler.run();

    assert.strictEqual(process.status, "done");
    assert.strictEqual(process.result, 123);
    assert.isNull(process.error);
    assert.isNull(process.stack);
    assert.isNull(process.next);
    assert.isNull(process.x);
  });

  it("calls a function and continues with its result", () => {
    // Returns x0 + 1.
    function callee() {
      x[0] = x[0] + 1;
      return state.stack.pop();
    }

    // Returns x0 * 10 + callee(x1).
    function caller() {
      state.stack.push(x[0], callerContinuation);
      x[0] = x[1];
      return callee;
    }

    function callerContinuation() {
      const saved = state.stack.pop();
      x[0] = saved * 10 + x[0];
      return state.stack.pop();
    }

    const process = Scheduler.spawn(caller, [4, 7]);

    Scheduler.run();

    assert.strictEqual(process.status, "done");
    assert.strictEqual(process.result, 48);
  });

  it("runs deep body recursion without growing the JS stack", () => {
    // sum(n) = n + sum(n - 1), sum(0) = 0
    function sum() {
      const n = x[0];

      if (n === 0) {
        return state.stack.pop();
      }

      state.stack.push(n, sumContinuation);
      x[0] = n - 1;
      return sum;
    }

    function sumContinuation() {
      const n = state.stack.pop();
      x[0] = n + x[0];
      return state.stack.pop();
    }

    const process = Scheduler.spawn(sum, [100_000]);

    Scheduler.run();

    assert.strictEqual(process.status, "done");
    assert.strictEqual(process.result, 5_000_050_000);
  });

  it("fails a process whose block throws and runs the other processes", () => {
    const error = new Error("my error");

    function thrower() {
      throw error;
    }

    const process1 = Scheduler.spawn(thrower, []);
    const process2 = Scheduler.spawn(identity, [2]);

    assert.doesNotThrow(() => Scheduler.run());

    assert.strictEqual(process1.status, "failed");
    assert.strictEqual(process1.error, error);
    assert.isNull(process1.result);
    assert.isNull(process1.stack);

    assert.strictEqual(process2.status, "done");
    assert.strictEqual(process2.result, 2);
  });

  it("fails a process whose block returns null without ending it", () => {
    const process = Scheduler.spawn(() => null, []);

    Scheduler.run();

    assert.strictEqual(process.status, "failed");
    assert.instanceOf(process.error, HologramInterpreterError);

    assert.strictEqual(
      process.error.message,
      "a block returned null without ending its process",
    );

    assert.isNull(process.stack);
  });

  it("fails a process whose block returns undefined without ending it", () => {
    const process = Scheduler.spawn(() => {}, []);

    Scheduler.run();

    assert.strictEqual(process.status, "failed");
    assert.instanceOf(process.error, HologramInterpreterError);

    assert.strictEqual(
      process.error.message,
      "a block returned undefined without ending its process",
    );

    assert.isNull(process.stack);
  });

  it("runs a process spawned from a running block in the same run, after the current one", () => {
    const log = [];
    let spawned = null;

    function logArg() {
      log.push(x[0]);
      return state.stack.pop();
    }

    function spawner() {
      log.push(x[0]);
      spawned = Scheduler.spawn(logArg, ["b"]);
      log.push(x[0]);
      return state.stack.pop();
    }

    const process = Scheduler.spawn(spawner, ["a"]);

    Scheduler.run();

    assert.deepStrictEqual(log, ["a", "a", "b"]);
    assert.strictEqual(process.status, "done");
    assert.strictEqual(process.result, "a");
    assert.strictEqual(spawned.status, "done");
    assert.strictEqual(spawned.result, "b");
  });

  it("returns at once from a run called inside a running block", () => {
    const log = [];

    function logArg() {
      log.push(x[0]);
      return state.stack.pop();
    }

    function nestedRunner() {
      Scheduler.spawn(logArg, ["b"]);
      Scheduler.run();
      log.push("a");
      return state.stack.pop();
    }

    const process1 = Scheduler.spawn(nestedRunner, []);
    const process2 = Scheduler.spawn(logArg, ["c"]);

    Scheduler.run();

    assert.deepStrictEqual(log, ["a", "c", "b"]);
    assert.strictEqual(process1.status, "done");
    assert.strictEqual(process2.status, "done");
  });

  it("sets the running process and its stack in state while a block runs", () => {
    let seenProcess = null;
    let seenStack = null;

    function inspector() {
      seenProcess = state.process;
      seenStack = state.stack;
      return state.stack.pop();
    }

    const process = Scheduler.spawn(inspector, []);
    const stack = process.stack;

    Scheduler.run();

    assert.strictEqual(seenProcess, process);
    assert.strictEqual(seenStack, stack);
    assert.isNull(state.process);
    assert.isNull(state.stack);
  });

  it("keeps the run queue FIFO past its compaction", () => {
    const log = [];

    function logArg() {
      log.push(x[0]);
      return state.stack.pop();
    }

    // The first process spawns more while the queue is drained, so the head passes half of the
    // queue with processes still queued behind it.
    function spawner() {
      for (let i = 1; i <= 10; ++i) {
        Scheduler.spawn(logArg, [i]);
      }

      return state.stack.pop();
    }

    Scheduler.spawn(spawner, []);

    for (let i = 11; i <= 20; ++i) {
      Scheduler.spawn(logArg, [i]);
    }

    Scheduler.run();

    assert.deepStrictEqual(
      log,
      [11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10],
    );
  });

  it("clears the registers when the loop ends", () => {
    Scheduler.spawn(identity, [1, 2]);

    Scheduler.run();

    assert.strictEqual(state.x, x);
    assert.strictEqual(x.length, 0);
  });

  describe("reset()", () => {
    it("empties the run queue", () => {
      const process = Scheduler.spawn(identity, [1]);

      Scheduler.reset();
      Scheduler.run();

      assert.strictEqual(process.status, "runnable");
    });

    it("clears the registers, keeping the same array", () => {
      x[0] = 1;

      Scheduler.reset();

      assert.strictEqual(state.x, x);
      assert.strictEqual(x.length, 0);
    });
  });
});
