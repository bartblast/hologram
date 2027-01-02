/* eslint-disable hologram/no-term-field-access -- the bodies and the described entries, not terms */

"use strict";

import Deserializer from "../deserializer.mjs";
import ERTS from "../erts.mjs";
import HologramBoxedError from "../errors/boxed_error.mjs";
import HologramRuntimeError from "../errors/runtime_error.mjs";
import Interpreter from "../interpreter.mjs";
import ProcessExit from "../errors/process_exit.mjs";
import ProcessNumber from "./process_number.mjs";
import Serializer from "../serializer.mjs";
import Type from "../type.mjs";

// What goes in place of a term that can be neither written nor inspected.
const UNINSPECTABLE_TEXT = "a term that can't be inspected";

// What goes in place of the text of a thrown value that can't be read.
const UNREADABLE_ERROR_TEXT = "an error that can't be read";

// The result of erlang:cancel_timer/1 and erlang:read_timer/1 for what Scheduler.cancelTimer() and
// Scheduler.readTimer() return.
const timerResult = (timeLeft) =>
  timeLeft === null ? Type.boolean(false) : Type.integer(timeLeft);

const serialize = (term) => Serializer.serialize(term, "client");

// What processes on different slots do to each other, over the channels between the threads. Threads hands
// this class to the scheduler and gives it the bodies that arrive.
//
// A "spawn" body starts a process on the slot it's sent to. It has these fields:
//
// - number: the number of the process (see ProcessNumber), which the spawning slot picks. So the spawner has
//   the PID at once.
// - entryType and entry: what the process runs (see Scheduler.spawnDescribed()), as the type and the
//   serialized tuple of the type's terms: {fun} or {module, name, args}.
// - flags: the flags the process starts with, as [name, serialized value] pairs, or null for none. They have
//   the defaults that the spawner's thread changed. The process's own thread adds none.
// - groupLeader: the PID of its group leader, serialized.
// - origin: the page and the user it works for (see Process), or null for none.
// - parentNumber and isLinked: the number of the spawner, and whether the two are linked from the start.
// - monitorKey: the key of the monitor that the spawner has on the process from the start, or null for none.
//
// The other bodies name a process by its number, a timer by its key on the slot that set it, a monitor by its
// key on the slot of its owner, and have terms serialized:
//
// - "message": a message for a process, as number, message and isPriority.
// - "aliasMessage": a message for an alias, as ref, message and isPriority. The slot in the reference has
//   the alias, and does what Scheduler.deliverToAlias() does.
// - "watchTimer": the sending slot has set a message timer, key, that sends to the process with the number.
//   Once the process has ended, which can be before this arrives, its slot answers with a "timerEvent".
// - "unwatchTimer": that timer has expired or was cancelled. An expired one's "message" comes after it.
// - "timerEvent": what has happened to the process that the timers with the keys send to, as event: "ended",
//   "paused" when it was suspended, or "resumed".
// - "timerRequest": the process from cancels or reads the receiving slot's timer ref, as isCancel, and doesn't
//   wait. The slot sends it the result as a message, unless hasInfo is false.
// - "request": the process from wants something done to a process of the receiving slot, and waits for the
//   message about it in a receive of its own. op names one of the requestHandlers, which gets the args. The
//   ref, which the process has made for the request, is in the message. Every request gets one.
//
// These are about links, monitors and exit signals (see the header of Scheduler). number is the process
// they're for, and from the number of the one that they come from:
//
// - "link": the process from has linked itself to the other. When that has ended, its slot answers with a
//   "linkExit" with the reason noproc. A process that waits to hear of that sends an "ask" with the op link
//   instead.
// - "unlink": the process from has taken the link away, and waits for the "unlinkAnswer" with the same id.
// - "unlinkAnswer": the slot of the process from has taken its side of the link away, or had none.
// - "linkExit": the process from has ended for the reason, and was linked to the other.
// - "monitor": the process from has made the monitor with the key on the other. When that has ended, its slot
//   answers with a "down" with the reason noproc.
// - "demonitor": the process from has taken that monitor away, or has ended.
// - "down": the process from has ended for the reason, and the other had the monitor with the key on it.
// - "exit": an exit signal sent to a PID, as reason and kind (see Scheduler.exitSignal()).
// - "aliasExit": an exit signal sent to an alias, as ref, reason and isPriority, with no number.
//
// These are about suspends, with number and from as above. A suspend itself is an "ask":
//
// - "resume": the process from has taken its last suspend of the other away, or has ended.
// - "suspendEnd": the process from has ended, and the other suspended it.
//
// These let a process wait for something that only another slot can tell or do (see Scheduler.ask()), or get it
// in a message later (see Scheduler.askForMessage() and Scheduler.suspendRemote()):
//
// - "ask": a question, as the op, which names one of the askHandlers, its args, and the id that the asking
//   thread has given it. It comes after everything that its slot has sent before, like an exit signal.
// - "answer": what came of the ask with the id, as status and content. For "ok" the content is the term that
//   the handler returned. For "error" it's {Kind, Reason} of the Erlang error that the handler threw, or that
//   writing its term did, and the asker raises the same one. For "failure" it's the text of anything else
//   that was thrown, and the asker fails with it. Every ask gets an answer. An asker that gets a message gets
//   false in it for an "error" and a "failure", or badarg for a suspend.
export default class RemoteProcesses {
  // The functions that answer the asks, by their op. Each takes the args as an array of terms, the slot that
  // asks and the one that is asked, and returns a term or throws an Erlang error. It can't wait, so two
  // threads that ask each other both get their answers. Like the handlers below, it runs as code of the root
  // process, and has to name its slot in what it posts.
  static askHandlers = {
    cancelTimer: ([ref]) => timerResult(ERTS.scheduler.cancelTimer(ref)),

    // The code table of this thread, since each thread loads modules for itself. Without its script no module
    // has old code.
    checkProcessCode: ([pid, module]) =>
      Type.boolean(
        ERTS.codeTable?.isInOldCode(
          ERTS.scheduler.lookup(pid),
          Type.atomToString(module),
        ) ?? false,
      ),

    isAlive: ([pid]) => Type.boolean(ERTS.scheduler.lookup(pid) !== null),

    // Does what a "link" body does, but tells the asker whether the process is there, in place of a "linkExit".
    link: ([pid, fromPid]) =>
      Type.boolean(ERTS.scheduler.acceptLink(pid, fromPid)),

    // Not the public port, which would ask again for a process of an adopted slot. The asker has checked the
    // items. The thread may have loaded no page that has this function, so the runtime of a build with the
    // pool has it (see @optional_runtime_subsystems in lib/hologram/compiler.ex).
    //
    // Deps: [:erlang._process_info/3]
    processInfo: ([pid, itemOrItems]) =>
      Erlang["_process_info/3"](pid, itemOrItems, true),

    readTimer: ([ref]) => timerResult(ERTS.scheduler.readTimer(ref)),

    suspend: ([pid, fromPid]) =>
      Type.boolean(ERTS.scheduler.acceptSuspend(pid, fromPid)),
  };

  // The functions that handle the bodies, by their type (see Threads.handlers). A message goes straight to
  // its process, since a handler acts for its thread's own slot, and Scheduler.send() would post a message
  // for a process of an adopted slot back to that slot.
  static handlers = {
    aliasExit: ({from, isPriority, reason, ref}) => {
      const [refTerm] = $.#read(ref);

      ERTS.scheduler.handleAliasExit(
        refTerm,
        from,
        $.#readReason(reason),
        isPriority,
      );
    },

    aliasMessage: ({isPriority, message, ref}) => {
      const [refTerm, messageTerm] = $.#read(ref, message);
      ERTS.scheduler.deliverToAlias(refTerm, messageTerm, isPriority);
    },

    answer: ({content, id, status}) =>
      ERTS.scheduler.handleAnswer(id, () => $.#takeAnswer(status, content)),

    ask: RemoteProcesses.handleAsk,

    demonitor: ({key, number}) => ERTS.scheduler.handleDemonitor(number, key),

    down: ({from, key, number, reason}) =>
      ERTS.scheduler.handleDown(number, from, key, $.#readReason(reason)),

    exit: ({from, kind, number, reason}) =>
      ERTS.scheduler.handleExit(number, from, $.#readReason(reason), kind),

    link: ({from, number}) => ERTS.scheduler.handleLink(number, from),

    linkExit: ({from, number, reason}) =>
      ERTS.scheduler.handleLinkExit(number, from, $.#readReason(reason)),

    message: ({isPriority, message, number}) => {
      const [term] = $.#read(message);
      ERTS.scheduler.deliverTo(ERTS.scheduler.pidFor(number), term, isPriority);
    },

    monitor: ({from, key, number}) =>
      ERTS.scheduler.handleMonitor(number, from, key),

    request: RemoteProcesses.handleRequest,

    resume: ({from, number}) => ERTS.scheduler.handleResume(number, from),

    spawn: RemoteProcesses.handleSpawn,

    suspendEnd: ({from, number}) =>
      ERTS.scheduler.handleSuspendEnd(number, from),

    timerEvent: ({event, keys}) => ERTS.scheduler.handleTimerEvent(keys, event),

    timerRequest: RemoteProcesses.handleTimerRequest,

    unlink: ({from, id, number}) =>
      ERTS.scheduler.handleUnlink(number, from, id),

    unlinkAnswer: ({from, id, number}) =>
      ERTS.scheduler.handleUnlinkAnswer(number, from, id),

    unwatchTimer: ({key, number}) => ERTS.scheduler.unwatchTimer(number, key),

    watchTimer: ({key, number}, peerSlot) =>
      ERTS.scheduler.watchTimer(number, key, peerSlot),
  };

  // The functions that handle the requests, by their op. Each takes the args as an array of terms and returns
  // the result for the message. Like the askHandlers, it can't wait.
  static requestHandlers = {
    groupLeader: ([pid, groupLeader]) =>
      ERTS.scheduler.setGroupLeader(pid, groupLeader)
        ? Type.boolean(true)
        : Type.atom("badarg"),

    processFlag: ([pid, flag, value]) =>
      ERTS.scheduler.setProcessFlag(pid, flag, value),
  };

  // Answers the unlink with the id, which the process with the number made, for the process from.
  static answerUnlink(number, from, id) {
    $.#postPairBody({type: "unlinkAnswer", number: number, from: from, id: id});
  }

  // Asks another slot, which must be one that can have a process, from the given one. The answer goes to
  // Scheduler.handleAnswer() with the id. Raises, with nothing posted, when an arg can't be written.
  static ask(peerSlot, {args, id, op}, slot) {
    $.#post(
      peerSlot,
      {type: "ask", id: id, op: op, args: args.map((arg) => serialize(arg))},
      slot,
    );
  }

  // Takes away the monitor with the key, which the process with the number from made on the process with the
  // number.
  static demonitor({from, key, number}) {
    $.#postPairBody({type: "demonitor", number: number, from: from, key: key});
  }

  // Handles an "ask" body. What the handler throws goes on to Threads, which reports it, unless it's an
  // Erlang error. The asker gets its answer first.
  static handleAsk({args, id, op}, peerSlot, slot) {
    const answer = (fields) =>
      $.#post(peerSlot, {type: "answer", id: id, ...fields}, slot);

    // An Erlang error is for the asker, so its report isn't built here.
    const previousDeferring = HologramBoxedError.deferring;
    HologramBoxedError.deferring = true;

    try {
      const term = $.askHandlers[op]($.#read(...args), peerSlot, slot);
      answer($.#answerFields(term));
    } catch (error) {
      answer($.#errorFields(error));

      if (!HologramBoxedError.is(error)) {
        throw error;
      }
    } finally {
      HologramBoxedError.deferring = previousDeferring;
    }
  }

  // Handles a "request" body. The process waits for the message with no timeout, so it also gets one when the
  // args can't be read, which goes on to Threads, which reports it.
  static handleRequest({args, from, op, ref}, _peerSlot, slot) {
    const [refTerm] = $.#read(ref);
    let result = Type.atom("badarg");

    try {
      result = $.requestHandlers[op]($.#read(...args));
    } finally {
      $.send(from, Type.tuple([refTerm, result]), false, slot);
    }
  }

  // Handles a "spawn" body.
  static handleSpawn({
    entry,
    entryType,
    flags,
    groupLeader,
    isLinked,
    monitorKey,
    number,
    origin,
    parentNumber,
  }) {
    // The spawning thread tells the others of the atoms.
    Type.ignoringNewAtoms(() => {
      const terms = $.#readTerms(entryType, entry, groupLeader);

      ERTS.scheduler.startDescribed(terms.entry, {
        number: number,
        flags:
          flags &&
          new Map(
            flags.map(([name, value]) => [
              name,
              Deserializer.deserialize(value),
            ]),
          ),
        groupLeader: terms.groupLeader,
        origin: origin,
        parent: ERTS.scheduler.pidFor(parentNumber),
      });

      // Before the process runs.
      if (isLinked) {
        ERTS.scheduler.handleLink(number, parentNumber);
      }

      if (monitorKey !== null) {
        ERTS.scheduler.handleMonitor(number, parentNumber, monitorKey);
      }
    });
  }

  // Handles a "timerRequest" body.
  static handleTimerRequest({from, hasInfo, isCancel, ref}, _peerSlot, slot) {
    const [refTerm] = $.#read(ref);
    const op = isCancel ? "cancelTimer" : "readTimer";
    const result = $.askHandlers[op]([refTerm]);

    if (hasInfo) {
      const tag = Type.atom(isCancel ? "cancel_timer" : "read_timer");
      $.send(from, Type.tuple([tag, refTerm, result]), false, slot);
    }
  }

  // Links the process with the number to the process from, which lives on another slot.
  static link(number, from) {
    $.#postPairBody({type: "link", number: number, from: from});
  }

  // Makes the monitor with the key of the process from on the process with the number, which lives on
  // another slot.
  static monitor(number, from, key) {
    $.#postPairBody({type: "monitor", number: number, from: from, key: key});
  }

  // Returns the function that sends the message from the given slot to the process with the number, which
  // lives on another slot of this thread. Raises when the message can't be written.
  static prepareSend(number, message, slot) {
    const homeSlot = ProcessNumber.homeSlot(number);
    const serializedMessage = serialize(message);

    return () =>
      $.#postMessage(homeSlot, number, serializedMessage, false, slot);
  }

  // Requests something of another slot, which must be one that can have a process. The given slot is the one
  // of the process from. See Scheduler.request().
  static request(peerSlot, {args, from, op, ref}, slot) {
    $.#post(
      peerSlot,
      {
        type: "request",
        from: from,
        op: op,
        ref: serialize(ref),
        args: args.map((arg) => serialize(arg)),
      },
      slot,
    );
  }

  // Has another slot, which must be one that can have a process, cancel or read its timer ref. The given slot is
  // the one of the process from. See Scheduler.requestTimer().
  static requestTimer(peerSlot, ref, {from, hasInfo, isCancel}, slot) {
    $.#post(
      peerSlot,
      {
        type: "timerRequest",
        from: from,
        hasInfo: hasInfo,
        isCancel: isCancel,
        ref: serialize(ref),
      },
      slot,
    );
  }

  // Takes the suspends by the process with the number from of the process with the number away.
  static resume({from, number}) {
    $.#postPairBody({type: "resume", number: number, from: from});
  }

  // Sends the message from the given slot to the process with the number, which lives on another one. Drops
  // it when no process can have the number, and raises when it can't be written.
  static send(number, message, isPriority, slot) {
    const homeSlot = ProcessNumber.homeSlot(number);

    if (!ERTS.threads.canHaveProcess(homeSlot)) {
      return;
    }

    $.#postMessage(homeSlot, number, serialize(message), isPriority, slot);
  }

  // Sends like send() the message that wrap() makes of the term, for code that can't raise, like the end of a
  // process. When the message can't be written, a text goes in place of the term (see #serializeAnyway()).
  static sendAnyway(number, term, wrap, slot) {
    const homeSlot = ProcessNumber.homeSlot(number);

    if (!ERTS.threads.canHaveProcess(homeSlot)) {
      return;
    }

    $.#postMessage(
      homeSlot,
      number,
      $.#serializeAnyway(term, wrap),
      false,
      slot,
    );
  }

  // Tells the process with the number, whose monitor has the key, that the process with the number from has
  // ended. Never raises because of the reason.
  static sendDown({from, key, number, reason}) {
    $.#postPairBody({
      type: "down",
      number: number,
      from: from,
      key: key,
      reason: $.#serializeReason(reason),
    });
  }

  // Sends an exit signal from the process with the number from, on fromSlot, to the process with the number,
  // or of the alias ref, on the given slot. Never raises because of the reason (see #serializeAnyway()).
  static sendExit({
    from,
    fromSlot,
    isPriority,
    number,
    reason,
    ref,
    signalKind,
    slot,
  }) {
    const fields = {
      from: from,
      reason: $.#serializeReason(reason),
    };

    $.#post(
      slot,
      ref === undefined
        ? {type: "exit", number: number, kind: signalKind, ...fields}
        : {
            type: "aliasExit",
            ref: serialize(ref),
            isPriority: isPriority,
            ...fields,
          },
      fromSlot,
    );
  }

  // Sends the exit signal of the process with the number from, which has ended, through its link to the process
  // with the number. Never raises because of the reason.
  static sendLinkExit({from, number, reason}) {
    $.#postPairBody({
      type: "linkExit",
      number: number,
      from: from,
      reason: $.#serializeReason(reason),
    });
  }

  // Tells the process with the number, which suspends the process with the number from, that this has ended.
  static sendSuspendEnd({from, number}) {
    $.#postPairBody({type: "suspendEnd", number: number, from: from});
  }

  // Sends the message from the given slot to the alias ref, which the other given slot made. Drops and
  // raises like send().
  static sendToAlias(homeSlot, ref, message, isPriority, slot) {
    if (!ERTS.threads.canHaveProcess(homeSlot)) {
      return;
    }

    $.#post(
      homeSlot,
      {
        type: "aliasMessage",
        ref: serialize(ref),
        message: serialize(message),
        isPriority: isPriority,
      },
      slot,
    );
  }

  // Starts a process on the given slot, which isn't the acting one, and returns its PID. Returns null, with
  // nothing started, when the entry can't be written for another thread. The options are the ones of
  // Scheduler.spawnDescribed(), with all the flags of the process, and its group leader and origin.
  //
  // parentNumber is the number of the spawner. With isLinked, the home links the process to it, and with a
  // monitorKey other than null, it notes the spawner's monitor with that key. The spawner's side of both is up
  // to the caller.
  static spawn(
    homeSlot,
    entry,
    {flags, groupLeader, isLinked, monitorKey, origin, parentNumber},
  ) {
    const serializedEntry = $.#serializeEntry(entry);

    if (serializedEntry === null) {
      return null;
    }

    const serializedFlags =
      flags && Array.from(flags, ([name, value]) => [name, serialize(value)]);

    const serializedGroupLeader = serialize(groupLeader);

    const threads = ERTS.threads;
    const spawnerSlot = threads.actingSlot;

    // Nothing that can raise or spawn comes between this and the post, since the numbers must arrive in order
    // and without gaps (see ProcessStatus).
    const number = ProcessNumber.next(spawnerSlot, homeSlot);

    // First, since the page has no channel to an unstarted slot.
    threads.requestStart(homeSlot);

    threads.post(
      homeSlot,
      {
        type: "spawn",
        number: number,
        entryType: entry.type,
        entry: serializedEntry,
        flags: serializedFlags,
        groupLeader: serializedGroupLeader,
        origin: origin,
        parentNumber: parentNumber,
        isLinked: isLinked,
        monitorKey: monitorKey,
      },
      spawnerSlot,
    );

    return ERTS.scheduler.pidFor(number);
  }

  // Tells the timers with the keys on the given slot what has happened to the process that they send to, which
  // lives on homeSlot.
  static tellTimers(timerSlot, keys, event, homeSlot) {
    $.#post(
      timerSlot,
      {type: "timerEvent", keys: keys, event: event},
      homeSlot,
    );
  }

  // Takes the link of the process with the number to the process from away. The answer has the same id.
  static unlink(number, from, id) {
    $.#postPairBody({type: "unlink", number: number, from: from, id: id});
  }

  // Ends what watchTimer() started.
  static unwatchTimer(number, key, slot) {
    $.#post(
      ProcessNumber.homeSlot(number),
      {type: "unwatchTimer", key: key, number: number},
      slot,
    );
  }

  // Asks the slot of the process with the number to tell the timer with the key, on the given slot, when the
  // process ends, is suspended or goes on. Returns the function that sends the timer's message to the
  // process, or null when no process can have the number. Raises when the message can't be written.
  static watchTimer(number, key, message, slot) {
    const homeSlot = ProcessNumber.homeSlot(number);

    if (!ERTS.threads.canHaveProcess(homeSlot)) {
      return null;
    }

    const serializedMessage = serialize(message);

    $.#post(homeSlot, {type: "watchTimer", key: key, number: number}, slot);

    return () =>
      $.#postMessage(homeSlot, number, serializedMessage, false, slot);
  }

  // The status and the content of an answer with the term. When that can't be written, the asker gets the error.
  static #answerFields(term) {
    try {
      return {status: "ok", content: serialize(term)};
    } catch (error) {
      return $.#errorFields(error);
    }
  }

  // The status and the content of an answer for what was thrown, see "answer" in the header. Never raises.
  static #errorFields(error) {
    if (HologramBoxedError.is(error)) {
      return {
        status: "error",
        content: $.#serializeAnyway(error.value, (reason) =>
          Type.tuple([error.kind, reason]),
        ),
      };
    }

    return {status: "failure", content: $.#errorText(error)};
  }

  // The text of a thrown value that isn't a boxed error. JS code can throw anything.
  static #errorText(error) {
    try {
      return String(error?.message ?? error);
    } catch {
      return UNREADABLE_ERROR_TEXT;
    }
  }

  // Returns the inspected text of the term. For a struct, it comes from the app's own code. When that fails,
  // its error is reported and a fixed text is returned. A block of a process can end another process, so the
  // deferring flag can be on here. The error goes straight to the browser, so it must have its report.
  static #inspectedText(term) {
    try {
      return HologramBoxedError.withReport(() => Interpreter.inspect(term));
    } catch (error) {
      try {
        HologramBoxedError.withoutDeferring(() => reportError(error));
      } catch {
        // There is nowhere left to report it.
      }

      return UNINSPECTABLE_TEXT;
    }
  }

  // Posts the body from the given slot to another one that can have a process.
  static #post(peerSlot, body, slot) {
    // The page has no channel to an unstarted slot. It can know of a process there from a third thread, before
    // the spawner's own request to start the slot arrives.
    if (slot === 0) {
      ERTS.threads.requestStart(peerSlot);
    }

    ERTS.threads.post(peerSlot, body, slot);
  }

  // Posts the body, which is about a link, a monitor or a suspend, from the slot of the process from to the one of the
  // process with the number.
  static #postPairBody(body) {
    $.#post(
      ProcessNumber.homeSlot(body.number),
      body,
      ProcessNumber.homeSlot(body.from),
    );
  }

  static #postMessage(homeSlot, number, serializedMessage, isPriority, slot) {
    $.#post(
      homeSlot,
      {
        type: "message",
        number: number,
        message: serializedMessage,
        isPriority: isPriority,
      },
      slot,
    );
  }

  // Reads terms of another thread, which tells the others of their atoms itself.
  static #read(...serializedTerms) {
    return Type.ignoringNewAtoms(() =>
      serializedTerms.map((term) => Deserializer.deserialize(term)),
    );
  }

  // Reads the reason of an exit signal. One that can be written but not read gives the text of the error, as in
  // #readTerms(), since the process that it's for must still hear of the end.
  static #readReason(reason) {
    try {
      return $.#read(reason)[0];
    } catch (error) {
      return Type.bitstring(error.message);
    }
  }

  // Returns the described entry and the group leader. Some terms can be written but not read, like a PID
  // whose node has the serializer's delimiter in its name. The spawner has the PID already, so the process
  // starts all the same, and ends with an error. Its group leader is then this thread's own.
  //
  // Deps: [:erlang.error/1]
  static #readTerms(entryType, serializedEntry, serializedGroupLeader) {
    try {
      const terms = Type.tupleToArray(
        Deserializer.deserialize(serializedEntry),
      );

      return {
        entry:
          entryType === "fun"
            ? {type: "fun", fun: terms[0]}
            : {type: "apply", module: terms[0], name: terms[1], args: terms[2]},
        groupLeader: Deserializer.deserialize(serializedGroupLeader),
      };
    } catch (error) {
      return {
        entry: {
          type: "apply",
          module: Type.atom("erlang"),
          name: Type.atom("error"),
          args: Type.list([Type.bitstring(error.message)]),
        },
        groupLeader: ERTS.scheduler.current().groupLeader,
      };
    }
  }

  // Returns what wrap() makes of the term, serialized. When that can't be written, the term's inspected text, or
  // a fixed one, takes its place. The whole is written at once, since a term that can be written alone may
  // not be inside another one. Any error counts, as the serializer runs the toJSON() of the app's objects.
  // Never raises, as long as wrap() adds nothing that can't be written. No ProcessExit gets here, since an exit
  // signal that the app's code sends during the delivery of signals joins their list (see
  // Scheduler.exitSignal()).
  static #serializeAnyway(term, wrap) {
    const whole = wrap(term);

    try {
      return serialize(whole);
    } catch {
      return serialize(wrap(Type.bitstring($.#inspectedText(term))));
    }
  }

  // Never raises, see #serializeAnyway().
  static #serializeReason(reason) {
    return $.#serializeAnyway(reason, (term) => term);
  }

  // Returns null when the entry can't be written, for example because a plain JS function is in it. Throws the
  // ProcessExit when code of the app that runs meanwhile, like a toJSON(), ends the running process.
  static #serializeEntry({type, fun, module, name, args}) {
    try {
      return serialize(
        Type.tuple(type === "fun" ? [fun] : [module, name, args]),
      );
    } catch (error) {
      if (ProcessExit.is(error)) {
        throw error;
      }

      return null;
    }
  }

  // Returns the term of an answer, or throws its error, as code of the process that asked.
  static #takeAnswer(status, content) {
    if (status === "failure") {
      throw new HologramRuntimeError(content);
    }

    const [term] = $.#read(content);

    if (status === "ok") {
      return term;
    }

    const [kind, reason] = Type.tupleToArray(term);
    throw new HologramBoxedError(reason, kind);
  }
}

const $ = RemoteProcesses;
