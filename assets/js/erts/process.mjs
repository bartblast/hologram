"use strict";

// A process run by the scheduler (erts/scheduler.mjs), which owns all the logic. A process keeps
// its own stack of frames, so a call deep in its code never grows the JS stack.
//
// Fields:
// - pid: its PID term.
// - id: its key in the scheduler's process table, the number its PID is made from.
// - stack: the frames, whose bottom entry is the scheduler's exit block. Null once it has ended. The
//   root process, which runs outside the scheduler loop, has no exit block, and its stack is empty
//   but during a call from JS (see Scheduler.callEntry()).
// - next: the block to run when it next runs, or a label, whose function is on top of the stack.
//   Null while it runs and once it has ended.
// - x: the values to load into the registers when it next runs (the spawn args or the resume
//   values). Null once loaded.
// - status: "runnable", "running", "waiting", "done" or "failed".
// - result: the value it ended with when done. Null until then.
// - error: the value thrown when it failed. Null until then.
// - mailbox: the messages sent to it, oldest first. The live ones start at mailboxHead. Null once
//   it has ended.
// - mailboxHead: the index in mailbox of the first live message.
// - receiveIndex: the receive cursor, the message a receive looks at next, relative to
//   mailboxHead.
// - waitingForMessage: whether it waits in a receive for a new message.
// - receiveTimer: the timer (erts/timer.mjs) of the receive it's in. Null when it's in no receive,
//   and when the receive has no timeout or hasn't waited yet.
// - timeoutNext: the block to run, or a label like in next, when the receive it waits in times out.
//   Null when it doesn't wait in a receive, and when the receive has no timeout.
// - timers: the set of the scheduler's entries for the active message timers that send to it. Null
//   until the first one is set, and once it has ended.
// - registeredName: the atom it's registered under. Null when it has no name, and once it has ended.
// - frames: its call stack (erts/call_stack.mjs) while it's switched out. Null while it runs, once
//   it has ended, and always for the root process, whose frames are the call stack installed
//   outside the scheduler loop.
// - dictionary: its dictionary (erts/process_dictionary.mjs) while it's switched out. Null while
//   it's empty, while the process runs, once it has ended, and always for the root process, whose
//   dictionary is the one installed outside the scheduler loop.
export default class Process {
  constructor(pid, id, entry, args) {
    this.pid = pid;
    this.id = id;
    this.stack = [];
    this.next = entry;
    this.x = args.slice();
    this.status = "runnable";
    this.result = null;
    this.error = null;
    this.mailbox = [];
    this.mailboxHead = 0;
    this.receiveIndex = 0;
    this.waitingForMessage = false;
    this.receiveTimer = null;
    this.timeoutNext = null;
    this.timers = null;
    this.registeredName = null;
    this.frames = [];
    this.dictionary = null;
  }
}
