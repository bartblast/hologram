"use strict";

import Mailbox from "./mailbox.mjs";

// A process run by the scheduler (erts/scheduler.mjs), which owns all the logic. A process keeps
// its own stack of frames, so a call deep in its code never grows the JS stack.
//
// Fields:
// - pid: its PID term.
// - id: its key in the scheduler's process table, the number its PID is made from.
// - stack: the frames, whose bottom entry is the scheduler's exit block. Null once it has ended. The
//   root process, which runs outside the scheduler loop, has no exit block, and its stack is empty
//   but during a call from JS (see Scheduler.callEntry()). A resident process's is empty between turns.
// - next: the block to run when it next runs, or a label, whose function is on top of the stack.
//   Null while it runs, while it's idle and once it has ended.
// - x: the values to load into the registers when it next runs (the spawn args or the resume
//   values). Null once loaded.
// - status: "runnable", "running", "waiting", or how it ended: "done" when its first function
//   returned, "failed" when something thrown ended it, "exited" when an exit signal or
//   Scheduler.stopResident() did. A resident process is "idle" between turns, and "done" only from the
//   end of its turn until it's switched out. A suspend doesn't change it (see suspendedBy).
// - isResident: whether it stays between the calls of JS code, made by Scheduler.createResident(). Each
//   call is a turn, and its first function returning ends only the turn.
// - stopReason: null, or the reason term a resident process ends with once its turn is over.
// - onDroppedMessage: null, or for a resident process, the function its maker gave to be called with each
//   message it drops. Null once it has ended.
// - isQueued: whether it's in the scheduler's queue. Stays true when Scheduler.reset() empties the
//   queue, since nothing runs the process after that.
// - result: the value it ended with when done. Null until then. A resident process has the result of its
//   turn here only until it's switched out, when onEnd gets it.
// - error: the value thrown when it failed. Null until then.
// - exitReason: the reason term it ended with, as on the BEAM: normal when done, the reason
//   of the exit or {Reason, Stacktrace} when it failed, and the one the exit signal gave when it
//   exited. Null until then, and always for the root process, which never ends.
// - initialCall: the call it was spawned with, as a call stack frame (see CallStack.newFrame()). For a
//   process spawned with a fun that's erlang:apply/2, as on the BEAM. Every process has one.
// - restingCall: the call it's at while it has no frame that says so, as a call stack frame too: the
//   initial call until it first runs, and erlang:hibernate/3 while it hibernates with it. Null otherwise.
// - hibernating: whether it waits in erlang:hibernate/0 or erlang:hibernate/3.
// - trapExit: whether it traps exits, so exit signals become messages (the trap_exit flag).
// - flags: the other process flags it was spawned with, set itself or got from another process (only
//   save_calls), as a map of their boxed values by the flag's name. A default that a system flag had
//   changed before the process was spawned is there too (see erts/system_flags.mjs). Null while it has
//   never had any, and once it has ended. A flag that isn't there has the BEAM's own default. The
//   monitor_nodes flag has a counter for each set of options, under a name of its own (see
//   :erlang.process_flag/2).
// - links: the processes it's linked to, as a map of {pid, priority, unlinkId, relinkedId} entries by the
//   PID's map key, with priority whether this process's side of the link has the priority option. unlinkId is
//   null, or the id of the unlink that waits for the answer of a process on another slot: then they aren't
//   linked anymore. relinkedId is null, or the id of such an unlink when they were linked again after it.
//   The other process has this one in its links too. Null until the first link, and once it has ended.
// - monitors: the monitors it made, as a map of the scheduler's monitor entries by the map key of
//   their reference. Null until the first one, and once it has ended.
// - monitoredBy: the monitors that watch it, oldest first, as a map by the map key of their reference. One of a
//   process on its slot has the monitor entry, which is in its owner's monitors too. One of a process on another
//   slot has {key, owner, ownerNumber}, with owner null. Null until the first one, and once it has ended.
// - aliases: the set of the map keys of its aliases' references. The aliases themselves are the
//   scheduler's entries. Null until the first one, and once it has ended.
// - suspending: the processes it suspends, as a map from each Process to how many times it does. Each
//   has this one in its suspendedBy too. Null until the first suspend, and once it has ended.
// - suspendedBy: the set of the processes that suspend it, so it's suspended when this isn't null. Null
//   when there are none, and once it has ended.
// - isPaused: whether the scheduler holds it back because of the residents it's linked to (see
//   Scheduler.holdResidents()). It's apart from suspendedBy so that Elixir code can't see a pause. False once
//   it has ended.
// - mailbox: the messages sent to it, with the cursor of its receive (erts/mailbox.mjs). Null once it
//   has ended.
// - waitingForMessage: whether it waits in a receive for a new message.
// - awaiting: while it waits for a JS promise, an object made for that wait, which tells it from a later
//   one. Null when it doesn't.
// - receiveTimer: the timer (erts/timer.mjs) of the receive it's in. Null when it's in no receive,
//   and when the receive has no timeout or hasn't waited yet.
// - timeoutNext: the block to run, or a label like in next, when the receive it waits in times out.
//   Null when it doesn't wait in a receive, and when the receive has no timeout.
// - timers: the set of the scheduler's entries for the active message timers that send to it. Null
//   until the first one is set, and once it has ended.
// - remoteTimers: the message timers on other slots that send to it, as a map from the timer's key there to
//   the slot. Null until the first one is set, and once it has ended.
// - registeredName: the atom it's registered under. Null when it has no name, and once it has ended.
// - groupLeader: the PID its output goes to, inherited from the process that spawned it. The PID can be
//   of a process that has ended.
// - parent: the PID of the process that spawned it, which can have ended, or can live on another slot. Null
//   for a process that no process spawned: a root process, a native one and a server started on demand.
// - origin: the page and the user it works for, inherited from the process that spawned it, as
//   {epoch, actorKeyChanges} (see PageUser.originOf()), which is never changed. Null for a process that
//   works for no page. A resident process gets another one for each turn. For the root process it's
//   undefined, but while it runs a callback JavaScript calls (see Scheduler.withOrigin()).
// - worksForPage: whether it works for a page. Set when it starts and never changed, while a callback that
//   JavaScript calls gives it another origin for a while. True for a resident process, and false for a root
//   process and a native one. Scheduler.holdResidents() pauses only processes that work for a page.
// - frames: its call stack (erts/call_stack.mjs) while it's switched out. Null while it runs and once
//   it has ended. The root process's is here only while another process is switched in, since it's the
//   one installed outside the scheduler loop.
// - dictionary: its dictionary (erts/process_dictionary.mjs) while it's switched out. Null while
//   it's empty, while the process runs and once it has ended. The root process's is here only while
//   another process is switched in, like its call stack.
// - handler: null, or for a native process, which has no Erlang code, the JS function that is called
//   at once with each message sent to it. Such a process never runs or ends, and its mailbox stays
//   empty.
// - onEnd: null, or for a process made by Scheduler.start(), or a resident one in a turn, the function that
//   is called once the process or the turn has ended, with the outcome: {status, result, error,
//   exitReason}, like the fields here, with the status "done" for a turn that returned. Its caller gets
//   the error the process failed with, so the error isn't logged.
// - switchIn: null, or for a process with an onEnd, the function its caller gave to be called each time
//   the process is switched in. Null once the process or the turn has ended.
// - switchOut: the same for each time the process is switched out, also when it ends.
export default class Process {
  constructor(pid, id, entry, args) {
    this.pid = pid;
    this.id = id;
    this.stack = [];
    this.next = entry;
    this.x = args.slice();
    this.status = "runnable";
    this.isResident = false;
    this.stopReason = null;
    this.onDroppedMessage = null;
    this.isQueued = false;
    this.result = null;
    this.error = null;
    this.exitReason = null;
    this.initialCall = null;
    this.restingCall = null;
    this.hibernating = false;
    this.trapExit = false;
    this.flags = null;
    this.links = null;
    this.monitors = null;
    this.monitoredBy = null;
    this.aliases = null;
    this.suspending = null;
    this.suspendedBy = null;
    this.isPaused = false;
    this.mailbox = new Mailbox();
    this.waitingForMessage = false;
    this.awaiting = null;
    this.receiveTimer = null;
    this.timeoutNext = null;
    this.timers = null;
    this.remoteTimers = null;
    this.registeredName = null;
    this.groupLeader = null;
    this.parent = null;
    this.origin = null;
    this.worksForPage = false;
    this.frames = [];
    this.dictionary = null;
    this.handler = null;
    this.onEnd = null;
    this.switchIn = null;
    this.switchOut = null;
  }
}
