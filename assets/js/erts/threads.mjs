/* eslint-disable hologram/no-term-field-access -- the envelopes and their bodies, not terms */

"use strict";

import ERTS from "../erts.mjs";
import ProcessNumber from "./process_number.mjs";
import ProcessStatus from "./process_status.mjs";
import RemoteProcesses from "./remote_processes.mjs";

// After how many entries of a worker the page confirms them, when it may have nothing else to post to it.
const CONFIRM_INTERVAL = 256;

// The channels between the threads: the page and its web workers. Each thread has a slot, 0 for the page
// and 1 to 255 for the workers, and each pair of slots has one MessageChannel. When a worker can't start,
// the page stands in for it, so the page can have more than one slot, each with ports of its own. Two
// slots of the page talk over their channel like any others.
//
// What goes over a channel is an envelope, {body, clock, knows, lastNow, now, pageNow}:
//
// - body: a plain object with a type, whose handler is in Threads.handlers. Three types mean something
//   here too: a "spawn" starts a process on the slot it's sent to, see RemoteProcesses, an "entry" is a
//   change to the state the threads share, see makeEntry(), and a "confirm" has no handler and only brings
//   what the page knows. An entry of the kind "status" goes to ProcessStatus instead of the handler.
// - clock: the sender's clock, see tick().
// - knows: how many entries and spawns the sender had seen when it made the body, as {entries, spawns}.
//   The entries are [origin, count] pairs, with the own slot of the thread that made them, and the spawns
//   are [pair, count] ones, with ProcessNumber.slotPair() of the spawner and the home. The ones that a slot
//   has started itself count too, so that the receiver can tell their PIDs from made-up ones. Only the counts
//   that changed since the last envelope on the channel are there, or all of them with an entry that a
//   worker kept for a slot that starts later, see postEntry().
// - lastNow: the highest value of :erlang.now/0 that the sender has used or got, in microseconds. Left out
//   when there is none.
// - now: the sender's monotonic time in milliseconds.
// - pageNow: performance.now() in the page. Left out by a worker.
//
// A port keeps the order of two threads' messages, and knows keeps the order across three. An envelope
// waits until every entry its sender had seen, and every spawn to the receiving slot from another one, has
// arrived. So a process that gets a message sees all the changes its sender saw, and a message can't
// overtake the spawn of its target. The envelopes after it on the channel wait as well, and the other
// channels go on. The bodies on a channel are in the order they were made, and an envelope waits only for
// what was made before its body, so channels can't wait for each other in a circle.
export default class Threads {
  // How many slots there can be, the page's included.
  static SLOT_COUNT = 256;

  // Called before a body is posted or an entry is made, and can post entries itself, which then come
  // first. Null when nothing has to come first. See SharedState.
  static beforePost = null;

  // The highest clock this thread has used or got. See tick().
  //
  // Made public to make tests easier
  static clock = 0;

  // The functions that handle what arrives, by the type of the body. Each takes the body, the slot it came
  // from and the one it was sent to, and runs as code of the root process. So the acting slot isn't the one
  // it was sent to when the page stands in for that, and a handler has to name the slot in what it posts.
  static handlers = {...RemoteProcesses.handlers};

  // The slot that the next spawn of Scheduler.spawnDescribed() goes to, whichever process makes it, or null
  // for the acting one. Set by JS code of the runtime.
  static nextSpawnSlot = null;

  // The slot this thread was made for: 0 in the page.
  static ownSlot = 0;

  // Which processes live on the slots. Here for the scheduler, like remoteProcesses.
  static processStatus = ProcessStatus;

  // Here for the scheduler, which reaches the channels and what goes over them only through ERTS.threads.
  static remoteProcesses = RemoteProcesses;

  // The states of the slots that aren't unstarted any more: "starting" until the worker has loaded the
  // scripts it was started with, "ready" from then on, "retired" once a script failed to load in it
  // later, or "adopted" when its worker couldn't start, so that the page stands in for it. The page sets
  // them, and the workers get them in the snapshot and as entries.
  static slotStates = new Map();

  // The channels by the pair of their slots, the peer as the spawner. Each is {slot, peerSlot, port,
  // changedEntries, changedSpawns, arrivedSpawns, waiting}: the slot of this thread, the one at the other
  // end, the keys of the counts to send with the next envelope, how many spawns have arrived, and the
  // envelopes not handled yet, oldest first.
  static #channels = new Map();

  // The slots that a worker has posted to without having heard that they were started.
  static #earlySlots = new Set();

  // How many entries of each thread this one has seen, its own included, by the thread's own slot.
  static #entryCounts = new Map();

  // The entries of a worker that the page hasn't confirmed yet, oldest first, each as {entry, knows}, with
  // what the worker knew when it made the entry. The page's snapshot for a new worker may not have them.
  static #keptEntries = [];

  // How many spawns this thread knows of, by the pair of their slots. The ones that a slot of this thread has
  // started itself are brought up to date by #countLocalSpawns().
  static #spawnCounts = new Map();

  // The slot that the running code acts for: the one its process lives on. Outside a spawned process, that's
  // the root process, which lives on the thread's own slot.
  static get actingSlot() {
    return ProcessNumber.homeSlot(ERTS.scheduler.current().id);
  }

  // Whether this thread has its channels. The page makes them as it starts the slots.
  static get isConnected() {
    return $.ownSlot === 0 || $.#channels.size > 0;
  }

  // How many spawns have arrived at the slots of this thread, as [pair, count] pairs, the ones that a slot has
  // started itself included.
  static arrivedSpawnCounts() {
    return [
      ...Array.from($.#channels, ([pair, {arrivedSpawns}]) => [
        pair,
        arrivedSpawns,
      ]),
      ...$.#localSpawnCounts(),
    ].filter(([_pair, count]) => count > 0);
  }

  // Whether the slot can have a process, as far as this thread knows. A PID or a reference made from text can
  // name any slot, and then nothing may be posted to it. A real one can't arrive before the count of the
  // spawns to its slot, except from a slot that is started.
  static canHaveProcess(slot) {
    return (
      slot === 0 ||
      $.slotStates.has(slot) ||
      [...$.#spawnCounts.keys()].some(
        (pair) => ProcessNumber.homeOfPair(pair) === slot,
      )
    );
  }

  // Moves this thread's times up to the ones that times() gave in another thread, and never down. So
  // neither goes back from a message's sender to its receiver.
  static catchUp({lastNow = 0n, now, pageNow}) {
    ERTS.clockFloor = Math.max(ERTS.clockFloor, now);

    // Puts a worker right that is behind, for example because it was slow to read its first message. Only
    // the page's own clock can do that. Nothing moves that one, so the clocks can't drive each other ahead.
    // In the page, which gets its own clock from the slots it stands in for, this changes nothing.
    if (pageNow !== undefined) {
      ERTS.clockOffset = Math.max(
        ERTS.clockOffset,
        pageNow - performance.now(),
      );
    }

    if (lastNow > ERTS.lastNowMicroseconds) {
      ERTS.lastNowMicroseconds = lastNow;
    }
  }

  // Starts to use the port as the given slot's end of its channel with the peer slot. What was sent to the
  // port before is handled too.
  static connect(slot, peerSlot, port) {
    const channel = {
      slot: slot,
      peerSlot: peerSlot,
      port: port,
      changedEntries: new Set($.#entryCounts.keys()),
      changedSpawns: new Set($.#spawnCounts.keys()),
      arrivedSpawns: 0,
      waiting: [],
    };

    $.#channels.set(ProcessNumber.slotPair(peerSlot, slot), channel);

    // Setting onmessage also starts the port.
    port.onmessage = (event) => {
      channel.waiting.push(event.data);
      $.#handleWaiting();
    };

    $.processStatus.reportLater();
  }

  // Makes an entry with the given fields: a change to the state the threads share, which this thread
  // makes to its own copy in the same task. The entries of a thread are numbered from 1. They must be
  // posted to a slot in that order, and before anything else is, or it would wait there for an entry behind
  // it. The fields must be ones that a port can copy, since an entry that's never sent would hold the other
  // threads' channels for good.
  //
  // Made public to make tests easier
  static makeEntry(fields) {
    const number = ($.#entryCounts.get($.ownSlot) ?? 0) + 1;
    $.#setEntryCount($.ownSlot, number);

    return {...fields, type: "entry", origin: $.ownSlot, number: number};
  }

  // Sends the body to the peer slot from the given one, which must be a slot of this thread. What is sent
  // for a process has to go from its home, or it could overtake what the process itself sent. That isn't the
  // acting slot when the process is switched out. Terms in the body must be serialized. When it can't be
  // copied, this raises, and it's as if nothing was sent. But an entry is counted when it's made.
  static post(peerSlot, body, slot = $.actingSlot) {
    $.#postPending();

    if ($.#isUnheardOf(peerSlot)) {
      $.#earlySlots.add(peerSlot);
      $.#postKeptEntries(peerSlot);
    }

    $.#send(peerSlot, body, slot);
  }

  // Makes an entry with the given fields, see makeEntry(), and posts it to every other thread. A slot that
  // is unstarted gets nothing: its worker starts with a snapshot of the page's state, and with the entries
  // that a worker made before it heard of the start, see setSlotState().
  static postEntry(fields) {
    // Before the entry gets its number, since what this posts can be entries.
    $.#postPending();
    $.#countLocalSpawns();

    const entry = $.makeEntry(fields);

    if ($.ownSlot !== 0) {
      $.#keptEntries.push({
        entry: entry,
        knows: {
          // The entry's number tells the own count.
          entries: [...$.#entryCounts].filter(
            ([origin]) => origin !== $.ownSlot,
          ),
          spawns: [...$.#spawnCounts],
        },
      });
    }

    [0, ...$.slotStates.keys(), ...$.#earlySlots]
      .filter((slot) => $.#getsEntries(slot))
      .forEach((slot) => $.#send(slot, entry));
  }

  // Makes the page start the slot, unless this thread knows that it's started already. The slot can be posted
  // to from then on.
  static requestStart(slot) {
    if ($.slotStates.has(slot) || slot === 0) {
      return;
    }

    if ($.actingSlot === 0) {
      ERTS.workerPool.startSlot(slot);
    } else {
      $.post(0, {type: "start", slot: slot});
    }
  }

  // Closes the ports and forgets everything but the handlers and the hook.
  static reset() {
    for (const {port} of $.#channels.values()) {
      port.onmessage = null;
      port.close();
    }

    $.#channels.clear();
    $.#earlySlots.clear();
    $.#keptEntries = [];
    $.#entryCounts.clear();
    $.#spawnCounts.clear();
    $.clock = 0;
    $.nextSpawnSlot = null;
    $.ownSlot = 0;
    $.processStatus.reset();
    $.slotStates = new Map();
  }

  // Takes over what snapshot() gave in the page, in a worker that has just started. So the worker waits
  // only for the entries made after the snapshot, and tells the others of the spawns behind the PIDs that
  // the shared state has.
  static restore({clock, entryCounts, processStatus, slotStates, spawnCounts}) {
    $.clock = clock;
    $.#entryCounts = entryCounts;
    $.processStatus.restore(processStatus);
    $.slotStates = slotStates;
    $.#spawnCounts = spawnCounts;
  }

  // Notes the state that the page has given to the slot. A worker that hears of a new slot this way posts
  // the entries to it that the page hadn't seen when it made the snapshot for it.
  static setSlotState(slot, state) {
    const isNew = !$.#getsEntries(slot);

    $.slotStates.set(slot, state);
    $.#earlySlots.delete(slot);

    if (isNew && $.#getsEntries(slot)) {
      $.#postKeptEntries(slot);
    }
  }

  // What a new worker has to know about the threads, for its restore(). The entries counted here aren't
  // sent to the worker, so the state they changed has to be sent along, and each entry made later has to
  // be posted to the worker.
  static snapshot() {
    // First, since it can make an entry.
    const processStatus = $.processStatus.snapshot();
    $.#countLocalSpawns();

    return {
      clock: $.clock,
      entryCounts: new Map($.#entryCounts),
      processStatus: processStatus,
      slotStates: new Map($.slotStates),
      spawnCounts: new Map($.#spawnCounts),
    };
  }

  // How many spawns this thread knows of for the pair of slots.
  static spawnCount(pair) {
    $.#countLocalSpawns();

    return $.#spawnCounts.get(pair) ?? 0;
  }

  // Returns the slot that the process being spawned goes to, and sets nextSpawnSlot back.
  static takeSpawnSlot() {
    const slot = $.nextSpawnSlot ?? $.actingSlot;
    $.nextSpawnSlot = null;

    return slot;
  }

  // Returns the next value of the clock, a whole number. It's the monotonic time in microseconds, or one
  // more than the highest value this thread has used or got, when that is higher. So it's above every
  // value its thread, or the sender of anything that arrived here, had used, and values of threads that
  // haven't talked compare by time.
  static tick() {
    $.clock = Math.max($.clock + 1, Math.floor(ERTS.monotonicTime() * 1_000));

    return $.clock;
  }

  // This thread's times for the catchUp() of another one, as the lastNow, now and pageNow of an envelope.
  static times() {
    return {
      ...(ERTS.lastNowMicroseconds > 0n && {
        lastNow: ERTS.lastNowMicroseconds,
      }),
      now: ERTS.monotonicTime(),
      ...($.ownSlot === 0 && {pageNow: performance.now()}),
    };
  }

  // Returns the next value for :erlang.unique_integer/0, a BigInt. No other thread can make the same one,
  // since it has the thread's slot in it, and it's above every one that this thread, or the sender of
  // anything that arrived here, had made.
  static uniqueInteger() {
    return BigInt($.tick()) * BigInt($.SLOT_COUNT) + BigInt($.ownSlot);
  }

  // Whether everything that the envelope's sender had seen before it has arrived.
  static #canHandle({slot}, {body, knows}) {
    return (
      (body.type !== "entry" || $.#hasEntries(body.origin, body.number - 1)) &&
      knows.entries.every(([origin, count]) => $.#hasEntries(origin, count)) &&
      knows.spawns.every(
        ([pair, count]) =>
          ProcessNumber.homeOfPair(pair) !== slot ||
          // What the slot has started itself doesn't arrive.
          pair === ProcessNumber.slotPair(slot, slot) ||
          ($.#channels.get(pair)?.arrivedSpawns ?? 0) >= count,
      )
    );
  }

  // Counts what the slots of this thread have started themselves since the last time. It's done only when the
  // counts are needed, so that such a spawn costs nothing.
  static #countLocalSpawns() {
    $.#localSpawnCounts().forEach(([pair, count]) =>
      $.#setSpawnCount(pair, count),
    );
  }

  // Drops the kept entries that the page says it has seen.
  static #confirmEntries(peerSlot, seenEntries) {
    if (peerSlot !== 0 && $.slotStates.get(peerSlot) !== "adopted") {
      return;
    }

    for (const [origin, count] of seenEntries) {
      if (origin === $.ownSlot) {
        $.#keptEntries = $.#keptEntries.filter(
          ({entry}) => entry.number > count,
        );
      }
    }
  }

  static #envelope(body, knows) {
    return {
      body: body,
      clock: $.clock,
      knows: knows,
      ...$.times(),
    };
  }

  // Whether this thread posts its entries to the slot. An adopted slot shares the page's state.
  static #getsEntries(slot) {
    return (
      slot !== $.ownSlot &&
      $.slotStates.get(slot) !== "adopted" &&
      (slot === 0 || $.slotStates.has(slot) || $.#earlySlots.has(slot))
    );
  }

  static #handle(channel, {body, clock, knows, lastNow, now, pageNow}) {
    $.clock = Math.max($.clock, clock);
    $.catchUp({lastNow: lastNow, now: now, pageNow: pageNow});

    knows.spawns.forEach(([pair, count]) => $.#setSpawnCount(pair, count));

    $.#confirmEntries(channel.peerSlot, knows.entries);

    if (body.type === "entry") {
      // The page can get an entry on the channel of each of its slots.
      if ($.#hasEntries(body.origin, body.number)) {
        return;
      }

      $.#setEntryCount(body.origin, body.number);
    } else if (body.type === "spawn") {
      ++channel.arrivedSpawns;

      $.#setSpawnCount(
        ProcessNumber.slotPair(channel.peerSlot, channel.slot),
        channel.arrivedSpawns,
      );

      $.processStatus.noteArrival();
    } else if (body.type === "confirm") {
      return;
    }

    try {
      if (body.type === "entry" && body.kind === "status") {
        $.processStatus.apply(body);
      } else {
        $.handlers[body.type](body, channel.peerSlot, channel.slot);
      }
    } catch (error) {
      // Counts as an uncaught error, and what comes after the body is still handled.
      reportError(error);
    }

    // What the envelope knows is all that this is for.
    if (
      $.ownSlot === 0 &&
      body.type === "entry" &&
      body.number % CONFIRM_INTERVAL === 0
    ) {
      $.post(body.origin, {type: "confirm"});
    }
  }

  // Handles the envelopes that don't have to wait, on every channel, since each can be what an envelope on
  // another channel waits for.
  static #handleWaiting() {
    let hasHandled;

    do {
      hasHandled = false;

      for (const channel of $.#channels.values()) {
        const {waiting} = channel;

        while (waiting.length > 0 && $.#canHandle(channel, waiting[0])) {
          $.#handle(channel, waiting.shift());
          hasHandled = true;
        }
      }
    } while (hasHandled);
  }

  static #hasEntries(origin, count) {
    return ($.#entryCounts.get(origin) ?? 0) >= count;
  }

  // Whether the slot is another worker's, which this one hasn't posted to yet, and hasn't heard of.
  static #isUnheardOf(slot) {
    return (
      $.ownSlot !== 0 &&
      slot !== 0 &&
      slot !== $.ownSlot &&
      !$.slotStates.has(slot) &&
      !$.#earlySlots.has(slot)
    );
  }

  // How many processes each slot of this thread has started itself, as [pair, count] pairs.
  static #localSpawnCounts() {
    const adoptedSlots =
      $.ownSlot === 0
        ? [...$.slotStates.keys()].filter(
            (slot) => $.slotStates.get(slot) === "adopted",
          )
        : [];

    return [$.ownSlot, ...adoptedSlots].map((slot) => {
      const pair = ProcessNumber.slotPair(slot, slot);

      return [pair, ProcessNumber.spawnCount(pair)];
    });
  }

  // Without calling beforePost, whose entries would come before the kept ones.
  //
  // Each entry goes with what this worker knew when it made it. With what it knows now, the kept entries of
  // two workers that have seen each other's would wait for each other. The changed counts of the channel
  // stay, so the next envelope brings the current ones.
  static #postKeptEntries(slot) {
    const pair = ProcessNumber.slotPair(slot, $.actingSlot);

    $.#keptEntries.forEach(({entry, knows}) =>
      $.#channels.get(pair).port.postMessage($.#envelope(entry, knows)),
    );
  }

  // Posts what has to come before anything else that leaves the thread.
  static #postPending() {
    $.beforePost?.();
    $.processStatus.reportEnds();
  }

  static #send(peerSlot, body, slot = $.actingSlot) {
    $.#countLocalSpawns();

    const channel = $.#channels.get(ProcessNumber.slotPair(peerSlot, slot));
    const {changedEntries, changedSpawns} = channel;

    // An entry's number tells the receiver what comes before it, and the count can be ahead of it, when
    // more entries were made before this one was posted. Then the count is told after it, since those
    // entries can go over the channel of another slot of this thread.
    const skippedOrigin = body.type === "entry" ? body.origin : null;

    const knows = {
      entries: [...changedEntries]
        .filter((origin) => origin !== skippedOrigin)
        .map((origin) => [origin, $.#entryCounts.get(origin)]),
      spawns: [...changedSpawns].map((pair) => [
        pair,
        $.#spawnCounts.get(pair),
      ]),
    };

    channel.port.postMessage($.#envelope(body, knows));

    const isSkippedLeft =
      changedEntries.has(skippedOrigin) &&
      body.number < $.#entryCounts.get(skippedOrigin);

    changedEntries.clear();
    changedSpawns.clear();

    if (isSkippedLeft) {
      changedEntries.add(skippedOrigin);
    }

    if (body.type === "spawn") {
      const pair = ProcessNumber.slotPair(slot, peerSlot);
      $.#setSpawnCount(pair, ($.#spawnCounts.get(pair) ?? 0) + 1);

      // The peer counts the spawn itself when it arrives.
      changedSpawns.delete(pair);
    }
  }

  static #setEntryCount(origin, count) {
    $.#entryCounts.set(origin, count);
    $.#channels.forEach(({changedEntries}) => changedEntries.add(origin));
  }

  // Does nothing when the thread knows of that many already.
  static #setSpawnCount(pair, count) {
    if (($.#spawnCounts.get(pair) ?? 0) < count) {
      $.#spawnCounts.set(pair, count);
      $.#channels.forEach(({changedSpawns}) => changedSpawns.add(pair));
    }
  }
}

const $ = Threads;
