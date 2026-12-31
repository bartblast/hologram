/* eslint-disable hologram/no-term-field-access -- the envelopes and their bodies, not terms */

"use strict";

import ERTS from "../erts.mjs";
import ProcessNumber from "./process_number.mjs";

// The channels between the threads: the page and its web workers. Each thread has a slot, 0 for the page
// and 1 to 255 for the workers, and each pair of slots has one MessageChannel. When a worker can't start,
// the page stands in for it, so the page can have more than one slot, each with ports of its own. Two
// slots of the page talk over their channel like any others.
//
// What goes over a channel is an envelope, {body, clock, knows, now}:
//
// - body: a plain object with a type, whose handler is in Threads.handlers. Two types mean something here
//   too: a "spawn" starts a process on the slot it's sent to, and an "entry" is a change to the state the
//   threads share, see makeEntry().
// - clock: the sender's clock, see tick().
// - knows: how many entries and spawns the sender has seen, as {entries, spawns}. The entries are
//   [origin, count] pairs, with the own slot of the thread that made them, and the spawns are
//   [pair, count] ones, with ProcessNumber.slotPair() of the spawner and the home. Only the counts that
//   changed since the last envelope on the channel are there.
// - now: the sender's monotonic time in milliseconds.
//
// A port keeps the order of two threads' messages, and knows keeps the order across three. An envelope
// waits until every entry its sender had seen, and every spawn to the receiving slot, has arrived. So a
// process that gets a message sees all the changes its sender saw, and a message can't overtake the spawn
// of its target. The envelopes after it on the channel wait as well, and the other channels go on. What an
// envelope waits for was always sent before it, so channels can't wait for each other in a circle.
export default class Threads {
  // The highest clock this thread has used or got. See tick().
  //
  // Made public to make tests easier
  static clock = 0;

  // The functions that handle what arrives, by the type of the body. Each takes the body and the slot it
  // came from, and runs with the slot it was sent to as the acting one.
  static handlers = {};

  // The slot this thread was made for: 0 in the page.
  static ownSlot = 0;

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

  // How many entries of each thread this one has seen, its own included, by the thread's own slot.
  static #entryCounts = new Map();

  // The slot whose envelope is being handled, or null.
  static #receivingSlot = null;

  // How many spawns this thread knows of, by the pair of their slots.
  static #spawnCounts = new Map();

  // The slot that the running code acts for: the one its process lives on. Outside a spawned process, it's
  // the slot whose envelope is being handled, or else the thread's own one.
  static get actingSlot() {
    const number = ERTS.scheduler.current().id;

    // The numbers of the root process and the output devices are the same in each thread.
    return number < ProcessNumber.FIRST_SPAWNED
      ? ($.#receivingSlot ?? $.ownSlot)
      : ProcessNumber.homeSlot(number);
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
  }

  // Makes an entry with the given fields: a change to the state the threads share, which this thread has
  // just made to its own copy. The entries of a thread are numbered from 1. They must be posted to a slot
  // in that order, and before anything else is, or it would wait there for an entry behind it. The fields
  // must be ones that a port can copy, since an entry that's never sent would hold the other threads'
  // channels for good.
  static makeEntry(fields) {
    const number = ($.#entryCounts.get($.ownSlot) ?? 0) + 1;
    $.#setEntryCount($.ownSlot, number);

    return {...fields, type: "entry", origin: $.ownSlot, number: number};
  }

  // Sends the body from the acting slot to the peer one. Terms in it must be serialized. When it can't be
  // copied, this raises, and it's as if nothing was sent. But an entry is counted when it's made.
  static post(peerSlot, body) {
    const slot = $.actingSlot;
    const channel = $.#channels.get(ProcessNumber.slotPair(peerSlot, slot));
    const {changedEntries, changedSpawns} = channel;

    // An entry's number tells the receiver what comes before it, and the count can be ahead of it, when
    // more entries were made before this one was posted. Then the count is told after it, since those
    // entries can go over the channel of another slot of this thread.
    const skippedOrigin = body.type === "entry" ? body.origin : null;

    channel.port.postMessage({
      body: body,
      clock: $.clock,
      knows: {
        entries: [...changedEntries]
          .filter((origin) => origin !== skippedOrigin)
          .map((origin) => [origin, $.#entryCounts.get(origin)]),
        spawns: [...changedSpawns].map((pair) => [
          pair,
          $.#spawnCounts.get(pair),
        ]),
      },
      now: $.#monotonicTime(),
    });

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

  // Closes the ports and forgets everything but the handlers.
  static reset() {
    for (const {port} of $.#channels.values()) {
      port.onmessage = null;
      port.close();
    }

    $.#channels.clear();
    $.#entryCounts.clear();
    $.#spawnCounts.clear();
    $.clock = 0;
    $.ownSlot = 0;
    $.slotStates = new Map();
  }

  // Takes over what snapshot() gave in the page, in a worker that has just started. So the worker waits
  // only for the entries made after the snapshot.
  static restore({clock, entryCounts, slotStates}) {
    $.clock = clock;
    $.#entryCounts = entryCounts;
    $.slotStates = slotStates;
  }

  // What a new worker has to know about the threads, for its restore(). The entries counted here aren't
  // sent to the worker, so the state they changed has to be sent along, and each entry made later has to
  // be posted to the worker.
  static snapshot() {
    return {
      clock: $.clock,
      entryCounts: new Map($.#entryCounts),
      slotStates: new Map($.slotStates),
    };
  }

  // Returns the next value of the clock, a whole number. It's the monotonic time in microseconds, or one
  // more than the highest value this thread has used or got, when that is higher. So it's above every
  // value its thread, or the sender of anything that arrived here, had used, and values of threads that
  // haven't talked compare by time.
  static tick() {
    $.clock = Math.max($.clock + 1, Math.floor($.#monotonicTime() * 1_000));

    return $.clock;
  }

  // Whether everything that the envelope's sender had seen before it has arrived.
  static #canHandle({slot}, {body, knows}) {
    return (
      (body.type !== "entry" || $.#hasEntries(body.origin, body.number - 1)) &&
      knows.entries.every(([origin, count]) => $.#hasEntries(origin, count)) &&
      knows.spawns.every(
        ([pair, count]) =>
          ProcessNumber.homeOfPair(pair) !== slot ||
          ($.#channels.get(pair)?.arrivedSpawns ?? 0) >= count,
      )
    );
  }

  static #handle(channel, {body, clock, knows, now}) {
    $.clock = Math.max($.clock, clock);

    // The monotonic time must not go back from a message's sender to its receiver. The time is read once,
    // since the offset could go down if it moved on between two reads.
    ERTS.clockOffset += Math.max(now - $.#monotonicTime(), 0);

    knows.spawns.forEach(([pair, count]) => $.#setSpawnCount(pair, count));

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
    }

    $.#receivingSlot = channel.slot;

    try {
      $.handlers[body.type](body, channel.peerSlot);
    } catch (error) {
      // Counts as an uncaught error, and what comes after the body is still handled.
      reportError(error);
    } finally {
      $.#receivingSlot = null;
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

  // In milliseconds, see :erlang.monotonic_time/0.
  static #monotonicTime() {
    return performance.now() + ERTS.clockOffset;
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
