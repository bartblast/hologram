"use strict";

import ERTS from "../erts.mjs";
import ProcessNumber from "./process_number.mjs";

// For how many milliseconds the changes of a thread are collected before it tells the others of them.
const REPORT_INTERVAL = 16;

// What this thread knows of which processes live on the slots, for code that can't wait for another slot to
// tell. Each thread tells the others of the processes that started and ended on its slots, in entries of the
// kind "status" (see Threads.makeEntry()) with these fields:
//
// - started: the numbers of the processes that have started since its last report, and still live.
// - ended: the numbers of the ones it had reported as started, and that have ended since.
// - spawnCounts: how many spawns have arrived, as [pair, count] pairs with ProcessNumber.slotPair() of the
//   spawner and the home. Only the counts that changed since the last report are there.
//
// A report goes out REPORT_INTERVAL after the first change, or later in a hidden tab, where browsers slow
// timers down. But when a process has ended, it goes before anything else that leaves the thread. So whoever
// hears of the end, from an exit signal, a DOWN message or what a process that got one sends on, has the
// report first. Until then an ended process counts as alive.
//
// A process whose start isn't reported yet counts as alive too. Its number is past the count that its home has
// reported, and below the count of the spawns that this thread knows of (see Threads.spawnCount()), which
// comes along with the PID. A number past both was never spawned. So nothing is kept of an ended process.
//
// The thread's own reports are applied here too. So code of one slot of the page finds the processes of
// another one, which the page stands in for, as the other threads do.
export default class ProcessStatus {
  // The numbers of the processes that have ended since the last report, without the ones that started since.
  static #ended = [];

  // Whether there is something to report.
  static #hasChanged = false;

  // Whether a process has ended since the last report.
  static #hasEnded = false;

  // The numbers of the processes that code of this thread has sent a kill to, on another slot, until their
  // home reports the end.
  static #killed = new Set();

  // The numbers of the processes reported as started, and not as ended.
  static #live = new Set();

  // How many spawns the home has reported, by the pair of their slots.
  static #spawnCounts = new Map();

  // The numbers of the processes that have started since the last report and still live.
  static #started = new Set();

  static #timer = null;

  // Takes over a report.
  static apply({ended, spawnCounts, started}) {
    started.forEach((number) => $.#live.add(number));
    ended.forEach((number) => $.#live.delete(number));
    spawnCounts.forEach(([pair, count]) => $.#spawnCounts.set(pair, count));

    for (const number of $.#killed) {
      if (!$.#isListed(number)) {
        $.#killed.delete(number);
      }
    }
  }

  // Whether the process with the number, which lives on another slot than the one that asks, is alive, as far as
  // this thread knows. False for a number that no process has had.
  static isAlive(number) {
    const index = ProcessNumber.index(number);

    if (index < ProcessNumber.FIRST_SPAWNED) {
      return $.#isPermanent(number, index);
    }

    return !$.#killed.has(number) && $.#isListed(number);
  }

  // Notes that a spawn has arrived from another slot, also when its process can't be started.
  static noteArrival() {
    $.#noteChange();
  }

  static noteEnd(number) {
    if (!$.#started.delete(number)) {
      $.#ended.push(number);
    }

    $.#hasEnded = true;
    $.#noteChange();
  }

  // Notes that code of this thread sends a kill to the process with the number, on another slot. It counts as
  // ended here at once, as the sender expects. The root processes and the devices can't be ended.
  static noteKill(number) {
    if (
      ProcessNumber.index(number) >= ProcessNumber.FIRST_SPAWNED &&
      $.#isListed(number)
    ) {
      $.#killed.add(number);
    }
  }

  static noteStart(number) {
    $.#started.add(number);
    $.#noteChange();
  }

  // Tells the other threads of the changes since the last report, if there are any.
  static report() {
    if (!$.#hasChanged) {
      return;
    }

    const fields = {
      started: [...$.#started],
      ended: $.#ended,
      spawnCounts: ERTS.threads
        .arrivedSpawnCounts()
        .filter(([pair, count]) => count !== $.#spawnCounts.get(pair)),
    };

    // First, since posting the entry asks for the report of the ends again.
    $.#clearChanges();

    $.apply(fields);
    ERTS.threads.postEntry({kind: "status", ...fields});
  }

  // Reports the changes when a process has ended since the last report. Called before anything leaves the
  // thread.
  static reportEnds() {
    if ($.#hasEnded) {
      $.report();
    }
  }

  // Reports the changes when REPORT_INTERVAL has passed, if there are any. Without channels there is nobody to
  // tell: a worker gets them only once it has loaded its scripts, and then this is called again.
  static reportLater() {
    if ($.#hasChanged && ERTS.threads.isConnected) {
      $.#timer ??= setTimeout($.report, REPORT_INTERVAL);
    }
  }

  static reset() {
    $.#clearChanges();
    $.#killed.clear();
    $.#live.clear();
    $.#spawnCounts.clear();
  }

  // Takes over what snapshot() gave in the page, in a worker that has just started.
  static restore({live, spawnCounts}) {
    $.#live = live;
    $.#spawnCounts = spawnCounts;
  }

  // What a new worker has to know, for its restore(). Reports the page's own changes first, in an entry, so
  // that they are in it.
  static snapshot() {
    $.report();

    return {
      live: new Set($.#live),
      spawnCounts: new Map($.#spawnCounts),
    };
  }

  static #clearChanges() {
    clearTimeout($.#timer);
    $.#timer = null;
    $.#ended = [];
    $.#hasChanged = false;
    $.#hasEnded = false;
    $.#started = new Set();
  }

  // Whether the process with the number, which isn't one of #isPermanent(), is alive by the reports, or its
  // start isn't reported yet.
  static #isListed(number) {
    if ($.#live.has(number)) {
      return true;
    }

    const pair = ProcessNumber.slotPair(
      ProcessNumber.spawnerSlot(number),
      ProcessNumber.homeSlot(number),
    );

    const position = ProcessNumber.index(number) - ProcessNumber.FIRST_SPAWNED;

    return (
      position >= ($.#spawnCounts.get(pair) ?? 0) &&
      position < ERTS.threads.spawnCount(pair)
    );
  }

  // Whether the number is the one of a process that nobody spawns and that never ends: the root process of a
  // thread, or an output device of the page. An adopted slot has no thread of its own.
  static #isPermanent(number, index) {
    const homeSlot = ProcessNumber.homeSlot(number);

    return (
      ProcessNumber.spawnerSlot(number) === homeSlot &&
      (homeSlot === 0 ||
        (index === 0 && ERTS.threads.slotStates.get(homeSlot) !== "adopted"))
    );
  }

  static #noteChange() {
    $.#hasChanged = true;
    $.reportLater();
  }
}

const $ = ProcessStatus;
