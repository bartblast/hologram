"use strict";

import Config from "./config.mjs";
import Utils from "./utils.mjs";

// One action's writes, from the moment the action opens it until the server answers.
//
// The batch is the unit everything downstream is counted in: one envelope, one server
// transaction, one place in the pending queue, and one overlay layer whose rows read as applied
// for as long as it is there. It holds the wire objects themselves rather than a form of its own,
// so the array folded over the base rows here is the array posted to the endpoint - there is one
// spelling of a write in the system, and no step that could translate it wrongly.
export default class Batch {
  // Who was signed in when the action opened this batch, and nothing at all for a visitor.
  //
  // A batch outlives the page that made it, so what is kept of one has to say whose work it is:
  // the server applies a batch under the user of the session that SENDS it, so a batch taken up
  // by a page somebody else has since signed in on would be written in their name. Alice's note
  // would become Bob's.
  actorKey = null;

  // How many times the signed-in user had changed when the action opened this batch (see
  // LocalDatabase.actorKeyChanges). Not part of `record()`: only the action that opened the batch
  // asks.
  actorKeyChanges = 0;

  // The highest number of this replica's batches up to which the writer held every answer when the
  // action opened this batch: each batch numbered at or below it that the tab knew of was answered
  // or no longer shown, and none above it was. Null when it doesn't say, for a batch an older
  // bundle kept or one sent under a spare pair, whose numbers are another count. It lets the server
  // tell a delete an earlier batch lost, whose row the writer saw come back, from one still
  // unanswered (see WriteBatch).
  answeredThrough = null;

  // The place in the log the writer's copy stood at when the action opened this batch (the sync
  // cursor as it was then), or null when it had none. What the writes were made against: it lets
  // the server tell an entity the writer never saw from one it did (a delete blocked only by rows
  // pointed at it since then loses as a conflict), and bring back an entity deleted since then that
  // a write points at.
  copy = null;

  // Whether the store holds this batch: null while the filing is in flight, also while one that
  // failed in a working store is made again (see Batches.#number), true once it is stored and for a
  // batch read back from it, false when there was no store or it was lost first. A batch the store
  // doesn't hold exists only in this tab, so nothing else will ever send it. Not part of
  // `record()`: what is kept of a batch is filed by being kept.
  filed = null;

  // The writes the page's copy of their row already includes, by their position in `writes`, as the
  // page or the row's revisions tell (see Batches.landIncluded). Folding such a write whole would
  // count a moved counter twice, so only the values it sets still fold (see `unlanded`).
  //
  // Apart from syncedWriteIndexes, since these say something of one copy of the row and hold only
  // while it stands: another copy, like a frame's older whole row, can lack the write (see
  // LocalDatabase.forgetPageCopy), and so can a patch's value of a counter the write moves or of the
  // status of a job it cancels (see forgetIncludedMoves). Not part of `record()`: beside a stored row without the write, a stored
  // mark would hide it whole. They are stored only together with the copy they say it of, as settled
  // ones (see Batches.includedOn).
  includedWriteIndexes = new Set();

  // Which batch this is, whatever identity sends it. The number only says so under one replica
  // id, and a batch kept across a switch of identity goes out again under another one.
  //
  // Random and known to nobody but this browser and the server: for a visitor's batch it is the
  // only proof that a resend is theirs.
  id = Utils.randomId();

  // The digest of the data model the writes are spelled under, where it isn't this bundle's: set on
  // a refused batch an older bundle queued (see OldDatabases), whose names this bundle may not
  // know. Not part of `record()`: the database a batch is kept in is named for its model.
  dataModelDigest = null;

  // Whether the server confirmed this batch and its writes moved into the base rows, the ones the
  // answer let this client keep. What tells it apart from one the overlay let go of for another
  // reason, whose writes no longer fold (see LocalDatabase.queryOwnIds). Not part of `record()`: a
  // batch that was kept is one nothing has answered.
  promoted = false;

  // The write that put this batch's number down, which the sender waits on before shipping it. A
  // number is spent only once it is STORED: handed out and not written, the next page load hands
  // out the same one, and the server - which takes one batch per number - refuses that batch.
  //
  // Already settled where there is nowhere to store, so the wait costs a browser without durable
  // storage nothing at all.
  recorded = Promise.resolve();

  // Why it was refused, as the answer spells it - a deserialized term. A batch that was never
  // refused carries none. Nothing app-facing reads it yet: a rejection after the client has
  // navigated away arrives when the component's page bundle is not even loaded, so the channel
  // that can always reach app code is a handler in the runtime bundle, and that is step 10's to
  // build beside the durable queue that makes it meaningful.
  rejectionReason = null;

  // Which write a refusal named, by its index in `writes` - null for a refusal of the whole
  // batch, which is what one taken by another actor or a 413 gets.
  rejectionWriteIndex = null;

  // Taken at seal rather than at open: a number is spent in the order batches SHIP, and an action
  // that writes nothing never spends one.
  seq = null;

  // The id of the replica its number was last found taken under, or null. The marks made under that
  // one can be another page load's (see Batches.flush).
  seqTakenUnder = null;

  // "open" while its action runs, "pending" once sealed, "sending" while in flight, "rejected"
  // once refused. There is no "confirmed": a confirmed batch is promoted into the base rows and
  // dropped, so nothing is left to hold a state.
  state = "open";

  // Whether a refusal of it switched pairs, or asked for one to switch to, since the last backoff
  // retry. Every handshake hands the tab a new pair (see DataLayer.takeHandshake), so without it a
  // refusal no pair cures would switch and resend with no pause for as long as the server refuses
  // (see Batches.flush).
  switchedPair = false;

  // The writes the server has already settled, by their position in `writes`. A frame naming this
  // batch's number is what usually puts one here: the server applied it, resolved it against
  // whatever else had moved, and sent back the row it left - so folding the write on top again
  // would be applying the same change twice, which for a moved counter means counting it twice.
  // A fill's marker can put one here too: the fill read this batch and left out the row a write
  // created, so the row is gone or its user may not read it, and neither the fold nor the answer
  // may bring it back (see Batches.landUnsent).
  //
  // The wire object itself is untouched, so a batch that has to be sent again ships exactly what
  // it always would. And the batch goes on NAMING the row until the answer arrives: it is still
  // pending, still the user's unanswered work, and only the fold passes over it.
  syncedWriteIndexes = new Set();

  // The cid of the component whose action opened it, so what the server says about these writes
  // can be delivered where they were made.
  target = null;

  writes = [];

  // The running size of the writes: the one at i is the bytes the JSON of writes 0 to i takes, with a
  // comma after each. Only an open batch is appended to, so one read back from the store has none.
  #totals = [];

  constructor(target) {
    this.target = target;
  }

  // Adds the writes of one call, one write or an array of them, all of them or none. Answers null when
  // they were added, and the size in bytes they would have made the batch's writes when that is over
  // Config.batchLimit().
  append(oneOrMany) {
    // An array rather than rest arguments, since one call can write more entries than the engine can
    // spread.
    const writes = Array.isArray(oneOrMany) ? oneOrMany : [oneOrMany];

    // A rollback takes writes off the end by cutting the array.
    this.#totals.length = this.writes.length;

    const encoder = new TextEncoder();
    const totals = [];
    let total = this.#totals.at(-1) ?? 0;

    for (const write of writes) {
      // Spelled the way the request spells it (see Writes.encodePayload).
      const json = Utils.stringifyWellFormed(write);

      total += encoder.encode(json).byteLength + 1;
      totals.push(total);
    }

    // The array's two brackets, less the comma the last write doesn't have.
    const size = total + 1;

    if (size > Config.batchLimit()) {
      return size;
    }

    writes.forEach((write, index) => {
      this.writes.push(write);
      this.#totals.push(totals[index]);
    });

    return null;
  }

  // A batch as it was sealed, out of what was kept of it. Pending by construction: a batch that
  // was kept is a batch nothing has answered.
  //
  // It carries no target. The cid of a component on a page that has since been torn down names
  // nothing in the page running now, and reading one would be worse than having none.
  //
  // `recorded` is left as the settled promise it starts as, which is true rather than convenient:
  // this batch is already written down, so there is nothing to wait for before it ships.
  static fromRecord(record) {
    const batch = new Batch(null);

    batch.actorKey = record.actorKey;
    // A record an older bundle kept has neither.
    batch.answeredThrough = record.answeredThrough ?? null;
    batch.copy = record.copy ?? null;
    batch.filed = true;
    batch.id = record.id;
    batch.syncedWriteIndexes = new Set(record.syncedWriteIndexes);
    batch.writes = record.writes;

    batch.seal(record.seq);

    return batch;
  }

  // Takes back what `include` marked of the given row, whose copy the page brought is gone.
  forgetIncluded(type, id) {
    for (const index of this.includedWriteIndexes) {
      const write = this.writes[index];

      if (write.entity_type === type && write.entity_id === id) {
        this.includedWriteIndexes.delete(index);
      }
    }
  }

  // Takes back what `include` marked of the given row's writes moving any of the given fields, whose
  // values another delivery replaced in the page's copy. A cancel moves the job's status.
  forgetIncludedMoves(type, id, fields) {
    for (const index of this.includedWriteIndexes) {
      const write = this.writes[index];

      if (
        write.entity_type === type &&
        write.entity_id === id &&
        fields.some(
          (field) =>
            Object.hasOwn(write.attribute_ops ?? {}, field) ||
            (write.op === "cancel" && field === "status"),
        )
      ) {
        this.includedWriteIndexes.delete(index);
      }
    }
  }

  // Marks every write naming one of the given rows as already in the copy of it a page brought. Not
  // an edge write: a page's row states only the relationships its query included, so the edge can be
  // missing from it, and one it does have folds to the same set.
  include(rowKeys) {
    this.writes.forEach((write, index) => {
      if (
        write.relationship === undefined &&
        rowKeys.has(`${write.entity_type} ${write.entity_id}`)
      ) {
        this.includedWriteIndexes.add(index);
      }
    });
  }

  // The positions of the writes naming one of the given rows that the given function picks.
  indexesOn(rowKeys, picks) {
    return Array.from(this.writes.keys()).filter(
      (index) =>
        picks(index) &&
        rowKeys.has(
          `${this.writes[index].entity_type} ${this.writes[index].entity_id}`,
        ),
    );
  }

  // Whether the base holds the write already, by what the server settled or by the page's copy. The
  // values of one only the page's copy holds can still fold (see `unlanded`).
  isLanded(index) {
    return (
      this.syncedWriteIndexes.has(index) || this.includedWriteIndexes.has(index)
    );
  }

  // Marks every write naming one of the given rows as already in the base. Called with what a
  // frame just wrote, per row rather than per batch: one batch's writes can be told in two parts
  // and arrive as two frames, and marking the second row's write on the first frame would take it off
  // the screen until its own frame caught up.
  //
  // Answers whether anything was marked that was not marked already. Most frames name rows no
  // pending batch has anything to say about, and a mark that did not move is not worth writing
  // down.
  land(rowKeys) {
    const marked = this.syncedWriteIndexes.size;

    this.writes.forEach((write, index) => {
      if (rowKeys.has(`${write.entity_type} ${write.entity_id}`)) {
        this.syncedWriteIndexes.add(index);
      }
    });

    return this.syncedWriteIndexes.size > marked;
  }

  mark(state) {
    this.state = state;
  }

  // Whether any of its writes moves a counter.
  movesCounter() {
    return this.writes.some(
      (write) => Object.keys(write.attribute_ops ?? {}).length > 0,
    );
  }

  // What is kept of this batch, and the whole of what a later page load rebuilds it from.
  //
  // THE SHAPE IS FROZEN. A bundle reads what an older bundle wrote - a deploy that changes the
  // model leaves the old model's database standing with its unsent batches in it, and a later
  // bundle sends them (see OldDatabases) - so a field is added only with a reader that tolerates
  // its absence, and none is ever renamed or given a second meaning. The rule starts with the first
  // release: nothing was written by a bundle from before it.
  //
  // That goes for the server too. The writes are sent as they were stored, whatever sync protocol
  // their bundle spoke, and the write endpoint is told the model alone. So a server that changes
  // how a batch is spelled has to go on reading the spelling before it.
  //
  // Seven things, each here because rebuilding without it would be wrong: the writes, which are
  // what gets sent; the number, which identifies the batch under one replica id and is the order it
  // ships in; the id, which is what the server knows the batch by when it is sent again under
  // another one; who made it, which decides who may send it; the copy it was made against and the
  // batches whose answers its writer had, which decide what the server counts as seen by its
  // writer; and which of its writes the server has settled, without which a moved counter is added
  // a second time on the next load, and a row its user may not read is filed.
  record() {
    return {
      actorKey: this.actorKey,
      answeredThrough: this.answeredThrough,
      copy: this.copy,
      id: this.id,
      seq: this.seq,
      syncedWriteIndexes: Array.from(this.syncedWriteIndexes).sort(
        (left, right) => left - right,
      ),
      writes: this.writes,
    };
  }

  // The rows this batch has anything to say about, each keyed "<type> <id>" - what the overlay
  // asks in order to fold a row. A space tells the two halves apart safely because neither an
  // entity type's name nor an id can contain one. An edge names its SOURCE row, which is the row
  // whose relationships changed.
  rowKeys() {
    return new Set(
      this.writes.map((write) => `${write.entity_type} ${write.entity_id}`),
    );
  }

  seal(seq) {
    this.seq = seq;
    this.state = "pending";
  }

  // The write at the given position as it still folds over the base, or null when nothing of it does.
  //
  // An update only the page's copy includes keeps the values it sets and loses its counter moves. A
  // patch read before the write can put an older value in that copy, and the revisions tell so: over
  // the page's own value the write's loses, and over the older one it wins. Nothing tells so of a
  // move or a cancel, which is why a patch naming the counter or the job's status takes the mark away
  // (see forgetIncludedMoves).
  unlanded(index) {
    const write = this.writes[index];

    if (!this.isLanded(index)) {
      return write;
    }

    if (
      this.syncedWriteIndexes.has(index) ||
      write.op !== "update" ||
      Object.keys(write.new_data ?? {}).length === 0
    ) {
      return null;
    }

    return {...write, attribute_ops: {}};
  }
}
