"use strict";

import Batch from "./batch.mjs";
import Batches from "./batches.mjs";
import Durability from "./durability.mjs";
import Interpreter from "./interpreter.mjs";
import LocalDatabase from "./local_database.mjs";
import Replica from "./replica.mjs";
import Sse from "./sse.mjs";
import SyncStream from "./sync_stream.mjs";
import Tabs from "./tabs.mjs";

// What sending the first batch of an old database leaves to do: send the one behind it, delete the
// database, go on to the next one, also where the server failed on the batch, or end the run.
const DELETE = "delete";
const FAILED = "failed";
const NEXT_BATCH = "next_batch";
const NEXT_DATABASE = "next_database";
const END = "end";

// How many of the stream's heartbeats pass between two looks at what is left. One comes every 15
// seconds.
const BEATS_PER_RUN = 4;

// The writes older bundles left queued in this browser, sent by the bundle that replaced them.
//
// A deploy that changes the model gives the new bundle a database of its own, and what the old
// bundle hadn't sent stays in the old one (see Durability.databaseName). Its batches go out as that
// bundle would have sent them, under its model and its replica pair, and the server translates them
// to the model it runs. Where that pair can't carry a batch, it goes out under a spare one (see
// #takeSpare). None is taken up here: a batch spells the old model's names, which this bundle can't
// fold. So its writes are on no screen, and their rows come back by the stream, as another browser's
// would.
//
// One tab sends, the one that sends this bundle's own queue. An open tab of an old bundle sends its
// own, so what's sent here is what no such tab leads: each batch goes out under the old group's
// lead, taken for that batch alone. A tab of the old bundle opened meanwhile gets the lead between
// two batches and sends the rest itself.
//
// A database with nothing left in it is deleted, unless a tab has it open.
export default class OldDatabases {
  // The run that is sending, or null.
  static #running = null;

  // The heartbeats since the last look at what is left (see beat).
  static #beats = 0;

  // Whether the last run found an old database. Taken for true until one has looked.
  static #isLeft = true;

  // The ids of batches answered and still in their queue, since the delete failed. Sent again, one
  // whose verdict is on no record of the server's would be judged afresh.
  static #answered = new Set();

  // The tries since the last answer, which the next delay is computed from, and the timer waiting it
  // out, or null.
  static #retryAttempts = 0;
  static #retryTimer = null;

  // The databases left alone for the rest of this page load, by name.
  static #skipped = new Set();

  // The pair batches go out under where their own can't carry them, with the user it was minted for
  // and the number last spent under it, as `{owner, replica, seq}`, or null (see #takeSpare).
  static #spare = null;

  // Whether something asked for a run while one was sending.
  static #woken = false;

  // Called on every heartbeat of the stream. An old tab that closes tells nobody, and what it leaves
  // unsent is this tab's to send from then on, so every few beats a run looks. Only while an old
  // database is left, and the runs the other wake-ups start see whether one is.
  static beat() {
    if (!$.#isLeft) {
      return;
    }

    $.#beats++;

    if ($.#beats >= BEATS_PER_RUN) {
      $.#beats = 0;
      $.drain();
    }
  }

  // Sends what's queued, one database after another and one batch at a time, and deletes what is
  // left empty. One run at a time, and one asked for meanwhile starts when that ends, so that what
  // changed behind it isn't missed, like the user. Never rejects, since the wake-ups don't wait for
  // it.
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
    $.#clearRetry();

    $.#answered.clear();
    $.#beats = 0;
    $.#isLeft = true;
    $.#retryAttempts = 0;
    $.#skipped.clear();
    $.#spare = null;
    $.#woken = false;
  }

  static #clearRetry() {
    clearTimeout($.#retryTimer);
    $.#retryTimer = null;
  }

  // A verdict from the server, which ends the batch whichever way it went.
  static #conclude(record, answer, {dataModelDigest, group, owner}) {
    $.#answered.add(record.id);
    $.#retryAttempts = 0;

    // Nobody else says it: the batch is on no screen, so nothing goes off one. Not said to another
    // user, as in the own queue.
    if (answer.status === "rejected" && $.#owner() === owner) {
      const batch = Batch.fromRecord(record);

      batch.dataModelDigest = dataModelDigest;

      Batches.listRejected(batch, answer);

      if (Batches.refusalAtom(answer) === "batch_too_large") {
        Batches.warnTooLarge(record.seq, answer);
      } else {
        console.warn(
          "Hologram: a write queued before an update was refused",
          Interpreter.inspect(batch.rejectionReason),
        );
      }
    }

    // A tab of the old bundle that opened during the send holds the batch, and waits for the lead
    // this tab has. Told before the record goes, as in Batches.flush.
    const channel = new BroadcastChannel(group);

    channel.postMessage({answer, kind: "answered", seq: record.seq});
    channel.close();
  }

  // A run something failed in, and the one asked for meanwhile would fail the same way, so the next
  // one waits. Not where the user changed, as the failure can be due to that:
  // the server refuses a batch of another user than the session's.
  static #fail(owner) {
    if ($.#owner() === owner) {
      $.#woken = false;
      $.#scheduleRetry();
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

  // Asked right before each send, with nothing awaited from here to the request.
  static #maySendFor(owner) {
    return $.#maySend() && $.#owner() === owner;
  }

  static #owner() {
    return LocalDatabase.actorKey ?? null;
  }

  static async #run() {
    $.#clearRetry();

    do {
      const owner = $.#owner();

      $.#woken = false;

      try {
        await $.#sendAll(owner);
      } catch (error) {
        console.error(
          "Hologram: sending the writes queued before an update failed",
          error,
        );

        $.#fail(owner);
      }
    } while ($.#woken && $.#maySend());

    $.#running = null;
  }

  // The stream's delay, as for the own queue (see Batches.#scheduleRetry).
  static #scheduleRetry() {
    $.#clearRetry();

    $.#retryTimer = setTimeout(
      () => $.drain(),
      Sse.computeReconnectDelay(++$.#retryAttempts),
    );
  }

  static async #sendAll(owner) {
    const databases = await Durability.oldDatabases(owner);

    $.#isLeft = databases.length > 0;

    let hasFailed = false;

    for (const database of databases) {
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

      if (outcome === FAILED) {
        hasFailed = true;
      }

      // Not under the group's lead, since it's the lock on the whole database that says nobody uses
      // it. One that can't be deleted now is seen again by a later run.
      if (outcome === DELETE) {
        await Durability.deleteOldDatabase(database.name);
      }
    }

    // Only now, so that a run goes over every database once before the retry.
    if (hasFailed) {
      $.#fail(owner);
    }
  }

  // Sends the first batch of the queue, as read now: a tab of the old bundle can have sent the one
  // behind the last send here, or filed another.
  static async #sendFirst({dataModelDigest, group, name, owner}) {
    const queued = await Durability.oldBatch(name, owner);

    // Gone, or on its way to being deleted.
    if (queued === null) {
      return NEXT_DATABASE;
    }

    // Another user's batches can still wait there, which the delete looks for.
    if (queued.record === null) {
      return DELETE;
    }

    const {record, replica} = queued;

    if (!$.#answered.has(record.id)) {
      let answer = null;
      let isOwnPair = true;
      let mayRecover = true;

      // Answers null where the run ends. A batch the CSRF check refused goes once more, as it was, when
      // the tab has moved onto the session the browser holds now, or its page holds another seal (see
      // Writes.send). That says nothing about the pair, so none is switched. Once for the batch,
      // whichever pair it went under, so that one refused every time waits out the backoff.
      const send = async (batch, origin) => {
        let answer = await Batches.answerFor(batch, origin, {mayRecover});

        if (answer.refusal === "resend") {
          mayRecover = false;

          // The recovery can take long enough for the user or the lead to change.
          if (!$.#maySendFor(owner)) {
            return null;
          }

          answer = await Batches.answerFor(batch, origin, {mayRecover});
        }

        // The browser moved to another user, and the page is about to go. The store keeps the batch
        // for its owner.
        return answer.refusal === "reloading" ? null : answer;
      };

      // Raised where the envelope is malformed, which says nothing about the other databases.
      try {
        if (replica !== null) {
          if (!$.#maySendFor(owner)) {
            return END;
          }

          answer = await send(Batch.fromRecord(record), {
            dataModelDigest,
            replica,
          });

          if (answer === null) {
            return END;
          }
        }

        if (answer === null || Batches.refusesPair(answer)) {
          if (!$.#maySendFor(owner)) {
            return END;
          }

          const spare = $.#takeSpare(owner);

          // The next handshake brings one, and the stream it opens wakes the sender. Another
          // database's own pair may still do.
          if (spare === null) {
            return NEXT_DATABASE;
          }

          // Not its own number, which says nothing under this pair. And never one spent before: the
          // server may have recorded the batch sent under it, whatever answer came back. One it
          // recorded already it finds by the batch's id. Only a batch the CSRF check refused goes again
          // under the same one, since that check comes before anything is recorded.
          spare.seq++;
          isOwnPair = false;

          // Nor its answered-through number, counted in the same numbering: the server counts every
          // drop of the spare's batches as unseen by it.
          answer = await send(
            Batch.fromRecord({
              ...record,
              answeredThrough: null,
              seq: spare.seq,
            }),
            {dataModelDigest, replica: spare.replica},
          );

          if (answer === null) {
            return END;
          }
        }
      } catch (error) {
        console.error(
          "Hologram: a write queued before an update can't be sent",
          error,
        );

        return $.#skip(name);
      }

      // Only the spare's answer can still be one, and no verdict either.
      if (Batches.refusesPair(answer)) {
        $.#spare = null;

        return $.#fail(owner);
      }

      // With a status the server answered, and it can keep failing on this batch alone, so the other
      // databases get their turn. With none nothing got through, and theirs wouldn't either.
      if (answer.status === "failed") {
        return typeof answer.httpStatus === "number" ? FAILED : $.#fail(owner);
      }

      // The server's history can't place the model. That's no verdict about the writes, and another
      // server of a rolling deploy may place it, so the batch stays. This tab's model isn't the one
      // refused, so the tab isn't stopped over it.
      if (Batches.refusalAtom(answer) === "unknown_data_model") {
        console.warn(
          "Hologram: writes queued before an update are kept, since the server doesn't know the data model they were made under",
        );

        return $.#skip(name);
      }

      // A tab of the old bundle presents the stored pair, and no frame under it names a batch sent
      // under another one (see Batches.settle).
      $.#conclude(
        record,
        isOwnPair ? answer : {...answer, other_replica: true},
        {dataModelDigest, group, owner},
      );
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

  // The pair to send under where the old store holds none, or one the server refused: one a
  // handshake minted for this tab, and nobody uses (see Replica.takeSpare). Never the pair in use:
  // it says in which order its batches are sent (see Batches.land), and these aren't in that order.
  //
  // One serves the whole page load and every old database, unless the user changes: a pair vouches
  // for one user.
  static #takeSpare(owner) {
    if ($.#spare === null || $.#spare.owner !== owner) {
      const replica = Replica.takeSpare();

      $.#spare = replica === null ? null : {owner, replica, seq: 0};
    }

    return $.#spare;
  }
}

const $ = OldDatabases;
