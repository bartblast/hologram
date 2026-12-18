"use strict";

// A process run by the scheduler (erts/scheduler.mjs), which owns all the logic. A process keeps
// its own stack of frames, so a call deep in its code never grows the JS stack.
//
// Fields:
// - stack: the frames, whose bottom entry is the scheduler's exit block. Null once it has ended.
// - next: the block to run when it next runs. Null while it runs and once it has ended.
// - x: the values to load into the registers when it next runs (the spawn args or the resume
//   values). Null once loaded.
// - status: "runnable", "running", "waiting", "done" or "failed".
// - result: the value it ended with when done. Null until then.
// - error: the value thrown when it failed. Null until then.
export default class Process {
  constructor(entry, args) {
    this.stack = [];
    this.next = entry;
    this.x = args.slice();
    this.status = "runnable";
    this.result = null;
    this.error = null;
  }
}
