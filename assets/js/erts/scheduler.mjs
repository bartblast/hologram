"use strict";

import CallStack from "./call_stack.mjs";
import ERTS from "../erts.mjs";
import HologramInterpreterError from "../errors/interpreter_error.mjs";
import NodeTable from "./node_table.mjs";
import Process from "./process.mjs";
import Timer from "./timer.mjs";
import Type from "../type.mjs";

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
// 5. A block that has to wait returns Scheduler.pause(next): the process waits, and next is the
//    block it runs when Scheduler.resume(process, values) wakes it.
// 6. Registers aren't kept across a pause. A block that pauses keeps on the stack what it needs, and
//    resume's values are loaded into x[0..] when the process runs again. A process is switched out
//    only when it pauses or ends, so the loop never saves registers, and they are cleared when the
//    loop ends.
//
// A block that throws fails its process, with the thrown value as its error. A block that returns
// null or undefined without pausing or ending its process is a runtime bug, which fails the process
// too.
//
// Each process has a PID, and the process table maps it to the process while the process lives. A
// spawned process gets the PID made from the next number of a counter that starts at 1 (see
// pidFor()), and is the table's entry for that number. Code that runs outside the loop, like actions
// and BytecodeRunner calls, runs as the root process: PID ERTS.INIT_PID (#PID<0.0.0>, number 0),
// never queued and never ending, with a mailbox but no stack and no entry. Scheduler.current() is
// the running process, or the root process outside the loop. reset() starts the counter and the
// table over and makes a new root process.
//
// Each process has its own call stack (erts/call_stack.mjs). The loop installs a process's frames
// with CallStack.swap() when it switches the process in, and takes them back when it switches it
// out. The root process keeps no frames of its own: outside the loop, the installed stack is the
// root's.
//
// A process receives the way the BEAM does, with a cursor (the save pointer) into its mailbox.
// peekMessage() gives the message at the cursor, nextMessage() moves the cursor past it,
// removeMessage() takes it out of the mailbox and resetReceive() moves the cursor back to the first
// message. A block that finds no matching message returns Scheduler.waitForMessage(next), and the
// process waits until send() gives it a new message. The cursor stays where it was, so the receive
// looks only at the new messages. Every receive ends with removeMessage() or resetReceive() (or an
// error that resets the cursor too), so the next receive starts at the first message.
//
// A receive can have a timeout: Scheduler.waitForMessage(next, timeout, timeoutNext). The first wait
// of the receive sets the deadline, and a message that wakes the process but doesn't match leaves it
// as it is. When the deadline passes while the process waits, the process runs timeoutNext. When it
// passes while the process is already woken by a message, the receive looks at the new messages
// first, and times out only when none matches. The block at timeoutNext has to call resetReceive(),
// which ends the receive like removeMessage() does and drops its timer.
//
// A message timer sends a message at a given time: startTimer() sets it, and readTimer() and
// cancelTimer() find it by its reference. A timer to a process is dropped when the process ends. A
// timer to a name belongs to no process, since the name is looked up only when the timer expires.
//
// spawn() and resume() called outside a running loop schedule one run() on a microtask. Inside a
// running loop they only queue, and the running loop takes the process.
//
// Hot state lives in module-level constants and lets rather than static private fields, which
// esbuild's target turns into WeakMap lookups.

// The BEAM's local PID id is 28 bits (see list_to_pid/1). A number past that carries into the serial.
const PID_ID_LIMIT = 2 ** 28;

const state = {process: null, stack: null, x: []};

// The live spawned processes by their number. The root process isn't in it.
const processTable = new Map();

// The number the next spawned process's PID is made from.
let nextProcessNumber = 1;

// Made when first needed, so ERTS.INIT_PID isn't read while the modules load (see ERTS.INIT_PID).
// Null until then and after reset().
let rootProcess = null;

// The active message timers by the map key of their reference. An entry is {timer, process, key}:
// the timer (erts/timer.mjs), the destination process, which is null for a name, and the entry's key
// in this map.
const messageTimers = new Map();

// Taking from the front is O(1) amortized: queueHead moves forward, and the taken entries are
// dropped once they are more than half of the array.
const queue = [];
let queueHead = 0;

let running = false;

// A run() is scheduled on a microtask and hasn't started yet.
let drainScheduled = false;

function drain() {
  // reset() or a direct run() since the microtask was queued leaves nothing for it to do.
  if (drainScheduled) {
    Scheduler.run();
  }
}

// Takes a message timer out of the active ones. Its JS timeout keeps running unless it's cancelled.
function dropMessageTimer(entry) {
  messageTimers.delete(entry.key);

  if (entry.process !== null) {
    entry.process.timers.delete(entry);
  }
}

// Ends the timeout of the process's current receive, if it has one.
function dropReceiveTimer(process) {
  if (process.receiveTimer !== null) {
    process.receiveTimer.cancel();
    process.receiveTimer = null;
    process.timeoutNext = null;
  }
}

// Drops every timer of a process, for when it ends: the one of its current receive and the message
// timers set to send to it. Each place that ends a process has to call it, also when the process
// isn't running (#2307).
function dropTimers(process) {
  dropReceiveTimer(process);

  if (process.timers !== null) {
    for (const entry of process.timers) {
      entry.timer.cancel();
      messageTimers.delete(entry.key);
    }

    process.timers = null;
  }
}

function enqueue(process) {
  queue.push(process);

  if (!running && !drainScheduled) {
    drainScheduled = true;
    queueMicrotask(drain);
  }
}

// Prints a PID of a spawned process the way Interpreter.inspect prints it.
function inspectPid(pid) {
  const [id, serial] = pid.segments;
  return `#PID<0.${id}.${serial}>`;
}

function getRootProcess() {
  if (rootProcess === null) {
    rootProcess = new Process(ERTS.INIT_PID, 0, null, []);
    rootProcess.stack = null;
    rootProcess.x = null;
    rootProcess.status = "running";
    rootProcess.frames = null;
  }

  return rootProcess;
}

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

// Runs when the deadline of the process's current receive passes.
function handleReceiveTimeout(process) {
  // A message woke the process and it hasn't run yet. The receive looks at the new messages first,
  // and its next waitForMessage() sees that the deadline has passed.
  if (!process.waitingForMessage) {
    return;
  }

  process.next = process.timeoutNext;
  Scheduler.resume(process);
}

// Drops the first live message of the process's mailbox. Like the run queue, the dropped entries are
// taken out of the array once they are more than half of it.
function removeFirstMessage(process) {
  const mailbox = process.mailbox;
  mailbox[process.mailboxHead] = undefined;
  ++process.mailboxHead;

  if (process.mailboxHead === mailbox.length) {
    mailbox.length = 0;
    process.mailboxHead = 0;
  } else if (process.mailboxHead * 2 > mailbox.length) {
    mailbox.splice(0, process.mailboxHead);
    process.mailboxHead = 0;
  }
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

  // Stops the message timer with the given reference, so its message is never sent. Returns the
  // whole milliseconds it had left, or null when the reference has no active timer.
  static cancelTimer(ref) {
    const entry = messageTimers.get(Type.encodeMapKey(ref));

    if (entry === undefined) {
      return null;
    }

    const timeLeft = entry.timer.timeLeft();
    entry.timer.cancel();
    dropMessageTimer(entry);

    return timeLeft;
  }

  // The running process, or the root process outside the loop.
  static current() {
    return state.process ?? getRootProcess();
  }

  // Whether the PID is of this client, so of a process that lives, ended or never existed here.
  static isLocalPid(pid) {
    return pid.node === NodeTable.CLIENT_NODE && pid.segments[2] === 0;
  }

  // The live process with the given PID, or null when the PID is of a process that ended, never
  // existed, or belongs to another node or creation.
  static lookup(pid) {
    const [id, serial] = pid.segments;

    if (!Scheduler.isLocalPid(pid) || id >= PID_ID_LIMIT) {
      return null;
    }

    const number = serial * PID_ID_LIMIT + id;

    if (number === 0) {
      return getRootProcess();
    }

    return processTable.get(number) ?? null;
  }

  // For receive: moves the current process's receive cursor to the next message (loop_rec_end).
  static nextMessage() {
    ++Scheduler.current().receiveIndex;
  }

  // For receive: the message at the current process's receive cursor, or undefined when the cursor
  // is past the last message (loop_rec).
  static peekMessage() {
    const process = Scheduler.current();
    return process.mailbox[process.mailboxHead + process.receiveIndex];
  }

  // Made public to make tests easier
  // The PID of the spawned process with the given number.
  static pidFor(number) {
    const id = number % PID_ID_LIMIT;
    const serial = Math.floor(number / PID_ID_LIMIT);

    return Type.pid(NodeTable.CLIENT_NODE, [id, serial, 0]);
  }

  // The whole milliseconds the message timer with the given reference has left, or null when the
  // reference has no active timer. 0 when its time has passed and its message isn't sent yet.
  static readTimer(ref) {
    const entry = messageTimers.get(Type.encodeMapKey(ref));
    return entry === undefined ? null : entry.timer.timeLeft();
  }

  // For receive: takes the message at the current process's receive cursor out of its mailbox and
  // moves the cursor back to the first message (remove_message). The cursor has to be at a message.
  // Ends the receive, so its timeout is dropped.
  static removeMessage() {
    const process = Scheduler.current();
    dropReceiveTimer(process);

    if (process.receiveIndex === 0) {
      removeFirstMessage(process);
    } else {
      process.mailbox.splice(process.mailboxHead + process.receiveIndex, 1);
      process.receiveIndex = 0;
    }
  }

  static reset() {
    for (const process of processTable.values()) {
      dropTimers(process);
    }

    // The ones left are to the root process and to names.
    for (const entry of messageTimers.values()) {
      entry.timer.cancel();
    }

    messageTimers.clear();
    processTable.clear();
    nextProcessNumber = 1;
    rootProcess = null;
    queue.length = 0;
    queueHead = 0;
    running = false;
    drainScheduled = false;
    state.process = null;
    state.stack = null;
    state.x.length = 0;
  }

  // For blocks: makes the running process wait, with next as the block to run when it's resumed.
  // The block returns what this returns.
  static pause(next) {
    const process = state.process;
    process.status = "waiting";
    process.next = next;

    return null;
  }

  // For receive: moves the current process's receive cursor back to the first message (timeout).
  // Ends the receive, so its timeout is dropped.
  static resetReceive() {
    const process = Scheduler.current();
    dropReceiveTimer(process);
    process.receiveIndex = 0;
  }

  // Makes a waiting process runnable again, with values to load into x[0..] when it runs. Ends a
  // wait for a message too, so a later send doesn't wake the process a second time. The timer of a
  // receive with a timeout stays, since the receive isn't over.
  static resume(process, values = []) {
    if (process.status !== "waiting") {
      throw new HologramInterpreterError(
        `can't resume a process that is ${process.status}, not waiting`,
      );
    }

    process.status = "runnable";
    process.waitingForMessage = false;
    process.timeoutNext = null;
    process.x = values.slice();
    enqueue(process);
  }

  // Runs the queued processes until none is left. A call made while the loop already runs, from JS
  // that a block calls, returns at once: the running loop takes whatever got queued.
  static run() {
    if (running) {
      return;
    }

    running = true;
    drainScheduled = false;

    // The root process's call stack while a process is switched in, null otherwise.
    let outsideFrames = null;

    try {
      while (queueHead < queue.length) {
        const process = takeFromQueue();

        // A block can resume its own process and then throw or end it, which leaves a finished
        // process in the queue.
        if (process.status !== "runnable") {
          continue;
        }

        // Switching the process in. Anything else that has to follow the running process goes here
        // and in the switch out below.
        state.process = process;
        state.stack = process.stack;
        outsideFrames = CallStack.swap(process.frames);
        process.frames = null;

        const values = process.x;

        if (values !== null) {
          const x = state.x;

          for (let i = 0; i < values.length; ++i) {
            x[i] = values[i];
          }

          // Drops the higher registers an earlier process left behind.
          x.length = values.length;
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
                `a block returned ${block} without pausing or ending its process`,
              ),
            );
          }
        } catch (error) {
          failProcess(process, error);
        }

        // Switching the process out.
        process.frames = CallStack.swap(outsideFrames);
        outsideFrames = null;
        state.process = null;
        state.stack = null;

        if (process.status === "failed") {
          // So a crash isn't silent. #2307 replaces this with the BEAM's crash report.
          console.error(
            `Hologram: process ${inspectPid(process.pid)} failed`,
            process.error,
          );
        }

        // Dropping everything that holds an ended process. Each later place that holds a process
        // (links and monitors #2307, registered names #2308, ETS #2315) drops it here too.
        if (process.status === "done" || process.status === "failed") {
          dropTimers(process);
          process.stack = null;
          process.frames = null;
          process.mailbox = null;
          processTable.delete(process.id);
        }
      }
    } finally {
      // Puts the root process's call stack back when something threw with a process switched in.
      if (outsideFrames !== null) {
        CallStack.swap(outsideFrames);
      }

      running = false;
      state.process = null;
      state.stack = null;
      state.x.length = 0;
    }
  }

  // Appends the message to the mailbox of the process with the given PID, and wakes the process when
  // it waits for a message. The message is dropped when no live local process has the PID, the way
  // the BEAM drops a message sent to a dead process. Terms are immutable, so the message isn't
  // copied.
  static send(pid, message) {
    const process = Scheduler.lookup(pid);

    if (process === null) {
      return;
    }

    process.mailbox.push(message);

    if (process.waitingForMessage) {
      Scheduler.resume(process);
    }
  }

  // Starts a process that runs entry with args in x[0..], and returns it.
  static spawn(entry, args) {
    const number = nextProcessNumber++;
    const process = new Process(Scheduler.pidFor(number), number, entry, args);
    processTable.set(number, process);
    process.stack.push(exitBlock);
    enqueue(process);

    return process;
  }

  // Sets a message timer: sends the message to dest, a local PID or an atom (a name), once the
  // deadline has passed. The deadline is in performance.now() milliseconds, and ref is the reference
  // readTimer() and cancelTimer() find the timer by. No timer is set for a process that isn't alive.
  static startTimer(ref, dest, message, deadline) {
    const isName = Type.isAtom(dest);
    const process = isName ? null : Scheduler.lookup(dest);

    if (!isName && process === null) {
      return;
    }

    const entry = {timer: null, process, key: Type.encodeMapKey(ref)};

    entry.timer = new Timer(deadline, () => {
      dropMessageTimer(entry);

      // #2308 looks the name up here. No process has a name yet, and the BEAM drops a message to a
      // name nobody has.
      if (!isName) {
        Scheduler.send(dest, message);
      }
    });

    messageTimers.set(entry.key, entry);

    if (process !== null) {
      process.timers ??= new Set();
      process.timers.add(entry);
    }
  }

  // For receive: makes the running process wait for a new message, with next as the block to run
  // when one arrives. The block returns what this returns. The receive cursor stays where it is, so
  // the receive looks only at the messages that arrive from now on. The root process can't wait.
  //
  // timeout is how long the receive can wait, in milliseconds, and timeoutNext is the block to run
  // when that time has passed. The time counts from the receive's first wait, so timeout is ignored
  // on the later ones. A receive with timeout 0 never waits, so the root process can do it too.
  static waitForMessage(next, timeout = Infinity, timeoutNext = null) {
    const process = Scheduler.current();

    if (timeout === 0 && process.receiveTimer === null) {
      return timeoutNext;
    }

    if (state.process === null) {
      throw new HologramInterpreterError(
        "the root process can't wait for a message",
      );
    }

    if (process.receiveTimer !== null) {
      if (process.receiveTimer.timeLeft() === 0) {
        return timeoutNext;
      }
    } else if (timeout !== Infinity) {
      process.receiveTimer = new Timer(performance.now() + timeout, () =>
        handleReceiveTimeout(process),
      );
    }

    process.waitingForMessage = true;
    process.timeoutNext = timeoutNext;

    return Scheduler.pause(next);
  }
}
