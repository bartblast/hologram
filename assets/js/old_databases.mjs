"use strict";

import Batch from "./batch.mjs";
import Batches from "./batches.mjs";
import Durability from "./durability.mjs";
import Interpreter from "./interpreter.mjs";
import LocalDatabase from "./local_database.mjs";
import SyncStream from "./sync_stream.mjs";
import Tabs from "./tabs.mjs";

// What sending the first batch of an old database leaves to do: send the one behind it, go on to
// the next database, or end the run.
const NEXT_BATCH = "next_batch";
const NEXT_DATABASE = "next_database";
const END = "end";

// The writes older bundles left queued in this browser, sent by the bundle that replaced them.
//
// A deploy that changes the model gives the new bundle a database of its own, and what the old
// bundle hadn't sent stays in the old one (see Durability.databaseName). Its batches go out as that
// bundle would have sent them, under its model and its replica pair, and the server translates them
// to the model it runs. None is taken up here: a batch spells the old model's names, which this
// bundle can't fold. So its writes are on no screen, and their rows come back by the stream, as
// another browser's would.
//
// One tab sends, the one that sends this bundle's own queue. An open tab of an old bundle sends its
// own, so what's sent here is what no such tab leads: each batch goes out under the old group's
// lead, taken for that batch alone. A tab of the old bundle opened meanwhile gets the lead between
// two batches and sends the rest itself.
export default class OldDatabases {
  // The run that is sending, or null.
  static #running = null;

  // The ids of batches answered and still in their queue, since the delete failed. Sent again, one
  // whose verdict is on no record of the server's would be judged afresh.
  static #answered = new Set();

  // The databases left alone for the rest of this page load, by name.
  static #skipped = new Set();

  // Whether something asked for a run while one was sending.
  static #woken = false;

  // Sends what's queued, one database after another and one batch at a time. One run at a time, and
  // one asked for meanwhile starts when that ends, so that what changed behind it isn't missed,
  // like the user.
  static drain() {
    if (!$.#maySend()) {
      return Promise.resolve();
    }

    if ($.#running === null) {
      $.#running = $.#run();
    } else {
      $.#woken = true;
    }

    return $.#running;
  }

  static reset() {
    $.#answered.clear();
    $.#skipped.clear();
    $.#woken = false;
  }

  // A verdict from the server, which ends the batch whichever way it went.
  static #conclude(batch, answer, {group, modelHash, owner}) {
    $.#answered.add(batch.id);

    // Nobody else says it: the batch is on no screen, so nothing goes off one. Not said to another
    // user, as in the own queue.
    if (answer.status === "rejected" && $.#owner() === owner) {
      batch.modelHash = modelHash;

      Batches.listRejected(batch, answer);

      console.warn(
        "Hologram: a write queued before an update was refused",
        Interpreter.inspect(batch.reason),
      );
    }

    // A tab of the old bundle that opened during the send holds the batch, and waits for the lead
    // this tab has. Told before the record goes, as in Batches.flush.
    const channel = new BroadcastChannel(group);

    channel.postMessage({answer, kind: "answered", seq: batch.seq});
    channel.close();
  }

  // A send or a delete that failed ends the run, and the one asked for meanwhile would fail the
  // same way. Not where the user changed, as the failure can be due to that: the server refuses a
  // batch of another user than the session's.
  static #fail(owner) {
    if ($.#owner() === owner) {
      $.#woken = false;
    }

    return END;
  }

  static #maySend() {
    return (
      Tabs.name !== null &&
      Tabs.sends() &&
      Durability.mode === "indexeddb" &&
      SyncStream.stopReason === null &&
      !SyncStream.holdsWrites()
    );
  }

  static #owner() {
    return LocalDatabase.actorUserId ?? null;
  }

  static async #run() {
    try {
      do {
        $.#woken = false;

        await $.#sendAll($.#owner());
      } while ($.#woken && $.#maySend());
    } finally {
      $.#running = null;
    }
  }

  static async #sendAll(owner) {
    for (const database of await Durability.oldDatabases(owner)) {
      // Again, since a tab of the old bundle can have filed a batch since the page load observed it
      // (see Durability.observeOldClocks).
      Durability.observeOldClock(database.clock);

      if ($.#skipped.has(database.name)) {
        continue;
      }

      const group = Durability.groupName(owner, database.name);

      let outcome;

      do {
        outcome = await navigator.locks.request(
          `${group}.leader`,
          {ifAvailable: true},
          (lock) =>
            lock === null
              ? NEXT_DATABASE
              : $.#sendFirst({...database, group, owner}),
        );
      } while (outcome === NEXT_BATCH);

      if (outcome === END) {
        return;
      }
    }
  }

  // Sends the first batch of the queue, as read now: a tab of the old bundle can have sent the one
  // behind the last send here, or filed another.
  static async #sendFirst({group, modelHash, name, owner}) {
    const queued = await Durability.oldBatch(name, owner);

    // Gone, or on its way to being deleted.
    if (queued === null || queued.record === null) {
      return NEXT_DATABASE;
    }

    const {record, replica} = queued;

    if (!$.#answered.has(record.id)) {
      // Under no other pair: the pair in use says in which order its batches are sent (see
      // Batches.land), and these aren't in that order.
      if (replica === null) {
        return NEXT_DATABASE;
      }

      // Asked right before the send. Nothing is awaited from here to the request.
      if (!$.#maySend() || $.#owner() !== owner) {
        return END;
      }

      const batch = Batch.fromRecord(record);

      let answer;

      // Raised where the envelope is malformed, which says nothing about the other databases.
      try {
        answer = await Batches.answerFor(batch, {modelHash, replica});
      } catch (error) {
        console.error(
          "Hologram: a write queued before an update can't be sent",
          error,
        );

        return $.#skip(name);
      }

      if (answer.status === "failed") {
        return $.#fail(owner);
      }

      const refusal = Batches.refusalAtom(answer);

      // The server's history can't place the model. That's no verdict about the writes, and another
      // server of a rolling deploy may place it, so the batch stays. This tab's model isn't the one
      // refused, so the tab isn't stopped over it.
      if (refusal === "stale_build") {
        console.warn(
          "Hologram: writes queued before an update are kept, since the server doesn't know the model they were made under",
        );

        return $.#skip(name);
      }

      // The stored pair has another batch recorded under this number, which is no verdict about
      // these writes either.
      if (refusal === "number_taken") {
        return NEXT_DATABASE;
      }

      $.#conclude(batch, answer, {group, modelHash, owner});
    }

    if (!(await Durability.forgetOldBatch(name, record))) {
      return $.#fail(owner);
    }

    $.#answered.delete(record.id);

    return NEXT_BATCH;
  }

  static #skip(name) {
    $.#skipped.add(name);

    return NEXT_DATABASE;
  }
}

const $ = OldDatabases;
