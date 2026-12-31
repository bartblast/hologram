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
// - status: "runnable", "running", "waiting", or how it ended: "done" when its first function
//   returned, "failed" when something thrown ended it, "exited" when an exit signal did.
// - result: the value it ended with when done. Null until then.
// - error: the value thrown when it failed. Null until then.
// - exitReason: the reason term it ended with, as on the BEAM: normal when done, the reason
//   of the exit or {Reason, Stacktrace} when it failed, and the one the exit signal gave when it
//   exited. Null until then, and always for the root process, which never ends.
// - trapExit: whether it traps exits, so exit signals become messages (the trap_exit flag).
// - flags: the other process flags it was spawned with, set itself or got from another process (only
//   save_calls), as a map of their boxed values by the flag's name. A default that a system flag had
//   changed before the process was spawned is there too (see erts/system_flags.mjs). Null while it has
//   never had any, and once it has ended. A flag that isn't there has the BEAM's own default. The
//   monitor_nodes flag has a counter for each set of options, under a name of its own (see
//   :erlang.process_flag/2).
// - links: the processes it's linked to, as a map of {pid, priority} entries by the PID's map key,
//   with priority whether this process's side of the link has the priority option. The other process
//   has this one in its links too. Null until the first link, and once it has ended.
// - monitors: the monitors it made, as a map of the scheduler's monitor entries by the map key of
//   their reference. Null until the first one, and once it has ended.
// - monitoredBy: the set of the monitor entries that watch it, oldest first. Each is in its
//   owner's monitors too. Null until the first one, and once it has ended.
// - aliases: the set of the map keys of its aliases' references. The aliases themselves are the
//   scheduler's entries. Null until the first one, and once it has ended.
// - mailbox: the messages sent to it: the priority ones, then the ordinary ones, each oldest first.
//   The live ones start at mailboxHead. Null once it has ended.
// - mailboxHead: the index in mailbox of the first live message.
// - priorityCount: how many of the live messages are priority ones.
// - receiveIndex: the receive cursor, the message a receive looks at next, relative to
//   mailboxHead.
// - waitingForMessage: whether it waits in a receive for a new message.
// - awaiting: while it waits for a JS promise, an object made for that wait, which tells it from a later
//   one. Null when it doesn't.
// - receiveTimer: the timer (erts/timer.mjs) of the receive it's in. Null when it's in no receive,
//   and when the receive has no timeout or hasn't waited yet.
// - timeoutNext: the block to run, or a label like in next, when the receive it waits in times out.
//   Null when it doesn't wait in a receive, and when the receive has no timeout.
// - timers: the set of the scheduler's entries for the active message timers that send to it. Null
//   until the first one is set, and once it has ended.
// - registeredName: the atom it's registered under. Null when it has no name, and once it has ended.
// - groupLeader: the PID its output goes to, inherited from the process that spawned it. The PID can be
//   of a process that has ended.
// - frames: its call stack (erts/call_stack.mjs) while it's switched out. Null while it runs and once
//   it has ended. The root process's is here only while another process is switched in, since it's the
//   one installed outside the scheduler loop.
// - dictionary: its dictionary (erts/process_dictionary.mjs) while it's switched out. Null while
//   it's empty, while the process runs and once it has ended. The root process's is here only while
//   another process is switched in, like its call stack.
// - handler: null, or for a native process, which has no Erlang code, the JS function that is called
//   at once with each message sent to it. Such a process never runs or ends, and its mailbox stays
//   empty.
// - onEnd: null, or for a process made by Scheduler.start(), the function that is called once it has
//   ended. Its caller gets the error the process failed with, so the error isn't logged.
// - switchIn: null, or for a process made by Scheduler.start(), the function its caller gave to be
//   called each time the process is switched in. Null once it has ended.
// - switchOut: the same for each time the process is switched out, also when it ends.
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
    this.exitReason = null;
    this.trapExit = false;
    this.flags = null;
    this.links = null;
    this.monitors = null;
    this.monitoredBy = null;
    this.aliases = null;
    this.mailbox = [];
    this.mailboxHead = 0;
    this.priorityCount = 0;
    this.receiveIndex = 0;
    this.waitingForMessage = false;
    this.awaiting = null;
    this.receiveTimer = null;
    this.timeoutNext = null;
    this.timers = null;
    this.registeredName = null;
    this.groupLeader = null;
    this.frames = [];
    this.dictionary = null;
    this.handler = null;
    this.onEnd = null;
    this.switchIn = null;
    this.switchOut = null;
  }
}
