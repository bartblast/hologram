"use strict";

import Clock from "./clock.mjs";
import LocalDatabase from "./local_database.mjs";
import Model from "./model.mjs";

// The writes this client has made and the server has not answered yet, folded over the rows the
// server sent.
//
// The base is what LocalDatabase holds, and only frames and page-carried rows write it. A batch
// sits on top as the writes themselves, and every read of a row passes through here on its way
// out - so a row reads as its writer left it while the row underneath stays exactly what the
// server last said. That is what lets a rejection put things back by DROPPING A LAYER rather than
// by undoing anything, and what lets a frame land under a pending write without disturbing it.
//
// Folding is the same rule the server merges by, which is the point: re-applying a batch onto a
// base that has moved is this function again, not a re-run of anything.
export default class Overlay {
  // Open and pending batches, in the order they were made - which is the order they will ship, and
  // so the order their effects stack.
  static #batches = [];

  // The batches holding a write of any of the given types, in the order they were made - a write whose
  // frame has come back included, as for namesType/1.
  static batchesOf(types) {
    const read = new Set(types);

    return Overlay.#batches.filter((batch) =>
      batch.writes.some((write) => read.has(write.entity_type)),
    );
  }

  // Whether any pending write names this row - "applied" for as long as one does, "confirmed" once
  // none does. A row never reads as rejected: a refused batch is dropped, and what is left is the
  // server's row.
  static durability(type, id) {
    return Overlay.names(type, id) ? "applied" : "confirmed";
  }

  // The row as the pending writes leave it, or the base itself when none names it - the same
  // object in that case, because the overwhelming majority of reads are of rows nothing is pending
  // for, and a copy per read would cost the whole database on every render.
  static foldRow(type, id, base) {
    if (!Overlay.names(type, id)) {
      return base;
    }

    let row = base;

    for (const write of Overlay.#writesFor(type, id)) {
      row = Overlay.#applyWrite(type, row, write);
    }

    return row;
  }

  // A type's whole table as the pending writes leave it - what a query reads. Nothing is cached:
  // the fold is rebuilt per call, deliberately.
  //
  // A cache here would have to be dropped whenever the base moves, whenever a batch is pushed or
  // dropped, AND whenever a write is appended to the batch that is still open - and it is that
  // last one that decides it. An action writes and then reads its own write on the next line, so a
  // cache that misses an append breaks read-your-writes, which is the promise this whole seam
  // exists to keep. Rebuilding costs a shallow copy of one table, and only while a write is
  // pending: with nothing pending the base is handed straight back, untouched and uncopied.
  static foldTable(type, base) {
    if (!Overlay.namesType(type)) {
      return base;
    }

    const table = Object.assign({}, base);

    for (const batch of Overlay.#batches) {
      batch.writes.forEach((write, index) => {
        if (write.entity_type !== type) {
          return;
        }

        const unlanded = batch.unlanded(index);

        if (unlanded !== null) {
          Overlay.#fold(table, type, unlanded);
        }
      });
    }

    return table;
  }

  // The target ids of one relationship of one row, as the pending edge writes leave them. An
  // inverse of a to-many holds the ids of the related rows whose own edges name this row, so it
  // is folded with THEIR pending writes - an edge added or removed on one of them, or the row
  // deleted.
  static foldTargetIds(type, relationship, sourceId, base) {
    const inverse = Overlay.#joinInverse(type, relationship);

    if (inverse) {
      return Overlay.#foldInverseIds(inverse, sourceId, base);
    }

    if (!Overlay.names(type, sourceId)) {
      return base;
    }

    let targetIds = new Set(base);

    for (const write of Overlay.#writesFor(type, sourceId)) {
      targetIds = Overlay.#applyEdge(targetIds, relationship, write);
    }

    return targetIds;
  }

  // What the pending batches holding a write of any of the given types fold over the rows, as a list
  // that stays equal, value by value, while they fold the same. An action that takes writes back and
  // makes others can leave as many, so the last one is in it.
  static foldedOf(types) {
    return Overlay.batchesOf(types).flatMap((batch) => [
      batch,
      batch.seq,
      batch.writes.length,
      batch.writes.at(-1),
      batch.syncedWriteIndexes.size,
      batch.includedWriteIndexes.size,
    ]);
  }

  // The base lets go of every row it holds (see forgetIncluded).
  static forgetAllIncluded() {
    for (const batch of Overlay.#batches) {
      batch.includedWriteIndexes.clear();
    }
  }

  // The base lets go of the copy it holds of the given row, so a pending write that copy included
  // folds whole again (see Batch.includedWriteIndexes).
  static forgetIncluded(type, id) {
    for (const batch of Overlay.#batches) {
      batch.forgetIncluded(type, id);
    }
  }

  // The base takes other values for the given fields of the copy a page brought, so a pending move of
  // any of them folds again, and so does a pending cancel when the job's status is among them (see
  // Batch.forgetIncludedMoves).
  static forgetIncludedMoves(type, id, fields) {
    for (const batch of Overlay.#batches) {
      batch.forgetIncludedMoves(type, id, fields);
    }
  }

  // Whether the given batch is pending and folded over the rows.
  static holds(batch) {
    return Overlay.#batches.includes(batch);
  }

  // Whether any pending batch has anything to say about this row - which INCLUDES a write whose
  // frame has already come back. Such a write no longer folds, but its batch is still unanswered
  // and still the user's own work, so a row it names is still a row a pending batch names. What
  // it is read for is durability and eviction, neither of which is a question about the fold.
  static names(type, id) {
    const key = `${type} ${id}`;

    return Overlay.#batches.some((batch) => batch.rowKeys().has(key));
  }

  // Whether any pending batch holds a write of this type - a write whose frame has come back
  // included, as for names/2: the server has not answered its batch yet.
  static namesType(type) {
    return Overlay.#batches.some((batch) =>
      batch.writes.some((write) => write.entity_type === type),
    );
  }

  // A confirmed batch's put values ARE what the server stored, and a moved counter is an
  // estimate until its patch frame lands, since the base it was added to can be out of date. Both
  // move out of the overlay and into the base, and the layer goes with them. What a reader sees
  // does not change - the folded value and the promoted value are the same - which is why nothing
  // flickers whichever arrives first, this answer or the frame carrying the same rows.
  //
  // Applied against the BASE row rather than the folded one: a later batch may still be pending
  // over the same row, and its values are not the server's to store.
  //
  // A cancel of a job isn't moved: the server alone sets the status, and its answer names it.
  //
  // Where a write LOST, the answer says what stands in its place, and that is absorbed into the
  // base first - so the column goes straight from what this client wrote to the winning value,
  // with nothing shown in between. Without it the only thing left to show is the value the row
  // held before either writer touched it, which is a value nobody wrote.
  //
  // A column named in `overriddenValues` that the server sent no value back for is left as the base
  // holds it: the value lost, and the server doesn't say what stands there to someone whose rule
  // couldn't judge it, or who may not read the row, so the winner's frame is what brings it.
  //
  // Given `fillPending`, a whole fill is on its way, so a create filed here is one nothing has
  // vouched for yet (see LocalDatabase.markPromoted). Past its type's marker it is a batch the fill
  // didn't read, since the marker landed the ones it did (see Batches.landUnsent), and it waits for
  // its session. Asked of the base before the write, since #absorb can file the row itself. A
  // create over a row the base holds files nothing.
  //
  // `syncTokensDigest` is the digest of the sync tokens the answer named, which the numbers of a
  // row it answers with were taken under, or null when it named none.
  static promote(
    batch,
    replacementValues,
    {fillPending = false, overriddenValues, syncTokensDigest = null} = {},
  ) {
    batch.writes.forEach((_write, index) => {
      // A write whose frame has already arrived is in the base as the server resolved it, so
      // there is nothing left to move - and folding it in again would apply a moved counter a
      // second time, which is exactly what the frame arriving first would otherwise cost. A create
      // a fill's marker ruled out is passed over the same way: the row is gone or its user may not
      // read it, so it is not this client's to file (see Batches.landUnsent).
      const write = batch.unlanded(index);

      if (write === null) {
        return;
      }

      // Optional because a batch can be answered by a node that predates the key - a rolling
      // deploy serves this bundle from one node and answers from another - and an answer that
      // names nothing kept is one this client simply cannot show early.
      const replacementEntry = replacementValues?.[String(index)];

      // A row the server doesn't show this user: one they may not read, or a resent batch's grant
      // revoked or hidden from them since. Applying the write would file its own version of a row
      // no frame ever corrects, or take away a row the sync never said went.
      if (replacementEntry?.$withheld === true) {
        return;
      }

      // The page's copy includes the write, so there is something to file only where a patch has put
      // an older value in that copy since. Otherwise the row is left as the page has it.
      if (
        batch.isLanded(index) &&
        !Overlay.#isNewerThanBase(write, replacementEntry)
      ) {
        return;
      }

      const awaitsMarker =
        fillPending &&
        write.op === "create" &&
        LocalDatabase.baseRow(write.entity_type, write.entity_id) === null;

      LocalDatabase.markAnswered(write.entity_type, write.entity_id);

      Overlay.#absorb(write, replacementEntry, syncTokensDigest);

      // A delete answered with a whole row leaves that row standing: the server dropped it, or a
      // resent revocation's grant was made again since. Its stamp can't be weighed against that
      // row: a replay answers the row as it is now, whose revisions can sit below the stamp when
      // the clock that wrote them ran behind this one.
      if (
        write.op === "delete" &&
        replacementEntry !== undefined &&
        "id" in replacementEntry
      ) {
        return;
      }

      // A cancel only asks, and the answer says what came of it: the job cancelled, or ended first.
      // It has no stamp to weigh against the base, so applied here, a replayed answer could cancel a
      // job a newer frame put back in the queue. A user who may not read the job is answered
      // nothing, and the base stays as it was.
      if (write.op === "cancel") {
        return;
      }

      const overriddenEntry = overriddenValues?.[String(index)];

      // An edge the server had nowhere to put. Only an edge write has a relationship.
      if (
        write.relationship !== undefined &&
        Object.hasOwn(overriddenEntry ?? {}, write.relationship)
      ) {
        return;
      }

      Overlay.#promoteWrite(
        Overlay.#withoutUnanswered(write, overriddenEntry, replacementEntry),
      );

      if (awaitsMarker) {
        LocalDatabase.markPromoted(
          write.entity_type,
          write.entity_id,
          batch.seq,
        );
      }
    });

    batch.promoted = true;

    Overlay.remove(batch);
  }

  static push(batch) {
    Overlay.#batches.push(batch);
  }

  // For a numbered batch taken up from elsewhere, which can arrive after a higher one: a row folds
  // through the batches in this order, and the late one can hold the create the other updates.
  //
  // Right after the last LOWER number, since that's the batch it can build on. The numbers here
  // aren't in order themselves: a batch takes its place when it opens and its number later. A batch
  // with no number stays above it, since it has never left this tab, ships after this one, and its
  // action can still write to a row this one creates.
  static insert(batch) {
    const index =
      Overlay.#batches.findLastIndex(
        (held) => held.seq !== null && held.seq < batch.seq,
      ) + 1;

    Overlay.#batches.splice(index, 0, batch);
  }

  static remove(batch) {
    Overlay.#batches = Overlay.#batches.filter((held) => held !== batch);
  }

  // Answers the batches it took out.
  static removeWhere(predicate) {
    const removed = Overlay.#batches.filter(predicate);

    Overlay.#batches = Overlay.#batches.filter((held) => !predicate(held));

    return removed;
  }

  // Deliberately NOT called by LocalDatabase.reset(): a resync replaces what the server said, and
  // what this client has written and not yet sent is not the server's to take away.
  static reset() {
    Overlay.#batches = [];
  }

  // Answers the given function run with the given batches' writes folded over nothing, so it reads the
  // rows as they stand without them. The function must not write or wait for anything.
  static without(batches, fun) {
    const held = Overlay.#batches;
    const left = new Set(batches);

    Overlay.#batches = held.filter((batch) => !left.has(batch));

    try {
      return fun();
    } finally {
      Overlay.#batches = held;
    }
  }

  // What the server kept where this write lost, written into the base as the answer lands.
  //
  // Per column, and only where the answer's revision is above the one the base holds. An answer
  // can be REPLAYED - a resend of a batch already applied is answered from the record - and such
  // an answer is older than whatever frames have delivered since, so taking it whole would walk
  // the row backwards.
  //
  // A row the base no longer holds is passed over: the client has been told to let it go, and
  // filing it again would put back a row the server says is not this client's to have.
  static #absorb(write, replacementEntry, syncTokensDigest) {
    if (!replacementEntry) {
      return;
    }

    const revisions = replacementEntry["$revisions"] ?? {};

    // The clock's receive rule, the same one a frame's revisions go through: everything that
    // arrives lifts the clock past it, so a stamp this client authors next is above it.
    for (const revision of Object.values(revisions)) {
      Clock.observe(revision);
    }

    const base = LocalDatabase.baseRow(write.entity_type, write.entity_id);

    // A create the server answered with a whole row - it carries an id, which the per-column
    // entry of an update never does - is a create the server did not perform because the row was
    // already there: a role grant made twice. The base holds nothing under the id yet (the row's
    // own frame went out when it was first made, to whoever could see it then), and promoting
    // would file this client's guess of it with no frame ever coming to correct it, since the
    // server wrote nothing. So the answer's row is filed as the row, whole - its sort keys are
    // computed by #promoteWrite, which re-files whatever the base holds under the id next. Its
    // numbers are the server's, held back as a frame's are until they are final, or left out when
    // they were taken under another digest of the sync tokens than the one held.
    if (base === null && write.op === "create" && "id" in replacementEntry) {
      LocalDatabase.putRow(
        write.entity_type,
        Model.readIntegers(
          write.entity_type,
          LocalDatabase.holdAnsweredNumbers(
            write.entity_type,
            replacementEntry,
            syncTokensDigest,
          ),
        ),
      );

      return;
    }

    if (base === null) {
      return;
    }

    const absorbed = Object.assign({}, base);
    absorbed["$revisions"] = Object.assign({}, base["$revisions"] ?? {});

    const columns = Object.entries(replacementEntry).filter(
      ([field]) => field !== "$revisions",
    );

    for (const [field, value] of columns) {
      const revision = Overlay.revision(revisions, field);

      if (revision > Overlay.revision(absorbed["$revisions"], field)) {
        absorbed[field] = value;
        absorbed["$revisions"][field] = revision;
      }
    }

    LocalDatabase.putRow(
      write.entity_type,
      Model.computeSortKeys(
        write.entity_type,
        Model.readIntegers(write.entity_type, absorbed),
      ),
    );
  }

  static #applyEdge(targetIds, relationship, write) {
    // A row that is gone takes its outgoing edges with it, which is what the database itself does
    // when it drops one - the pairs it was the source of say nothing once there is no row.
    //
    // Judged unconditionally, where the ROW fold asks whether the delete still stands. The two
    // are not inconsistent: an edge fold is handed a set of target ids and never the row, so
    // there are no revisions here to weigh a delete against. A delete that turns out to have lost
    // costs an empty set until the answer arrives, where the row itself keeps standing - narrow,
    // and closing it means handing this the row, which no reader of a fact set has.
    if (write.op === "delete") {
      return new Set();
    }

    if (write.relationship !== relationship) {
      return targetIds;
    }

    if (write.op === "add_relationship") {
      targetIds.add(write.target_id);
    } else if (write.op === "delete_relationship") {
      targetIds.delete(write.target_id);
    }

    return targetIds;
  }

  static #applyWrite(type, row, write) {
    switch (write.op) {
      case "cancel":
        return Overlay.#cancelled(row);

      // A base row under an id this client minted can only be the frame confirming this very
      // create, arriving before its answer did - nothing else writes that id. What the server
      // filed is then the better copy of the row: it carries whatever the server settled beyond
      // what the write named, and building the row from the write again would put that back to
      // what this client guessed.
      case "create":
        return row === null ? Overlay.#created(type, write) : row;

      // A delete takes the row only when nothing has moved past the stamp it was made at, which
      // is the server's own rule for one. A newer edit from elsewhere means the server is going
      // to keep the row - so it keeps standing here too, rather than being gone until an answer
      // says it never went.
      case "delete":
        return Overlay.#deleteWins(type, row, write) ? null : row;

      // A row the client no longer holds cannot be updated onto anything - the write still ships,
      // and the server answers for it against the row it has.
      case "update":
        return row === null ? null : Overlay.#updated(type, row, write);

      // An edge changes no column, so the row it names folds to the row it already was.
      default:
        return row;
    }
  }

  // The job as a cancel will leave it, or the row itself when the job has ended, which the server
  // leaves as it is too. So when the job ended first, that shows as soon as its frame lands. Only the
  // status changes: the server's clock says when the job ended, and stamps both.
  static #cancelled(row) {
    return row !== null && ["queued", "running"].includes(row.status)
      ? Object.assign({}, row, {status: "cancelled"})
      : row;
  }

  // The row a create will store, built from the write alone - the id it minted, the values it
  // carries, and both timestamps from its own stamp, which is the instant its writer made it. The
  // server's pair is nil: it is the moment the row reaches the server, which has not happened
  // yet, and the server's own row brings it.
  // Every settable field takes that stamp as its revision, which is what the server's insert does
  // with the same number. A job's framework fields aren't in the write, so the ones with a
  // default take it here: an absent attempt would box to nil, which compares above every number.
  // Who the job runs as is the current user, whose batches are the only ones folded. The server
  // decides it for itself.
  //
  // Reached only while the base holds no such row - once one is there, it is the server's own
  // copy and stands on its own.
  static #created(type, write) {
    const timestamp = Model.wireDateTime(write.stamp);

    const revisions = Object.fromEntries(
      Model.settableFields(type).map((field) => [field, write.stamp]),
    );

    const row = Object.assign(
      {id: write.entity_id},
      Overlay.#frameworkDefaults(type),
      write.new_data,
      Model.jobActor(type, LocalDatabase.actorEntityId),
      {
        created_at: timestamp,
        server_created_at: null,
        server_created_seq: null,
        server_updated_at: null,
        server_updated_seq: null,
        updated_at: timestamp,
        $revisions: revisions,
      },
    );

    return Model.computeSortKeys(type, row);
  }

  // Whether a delete still stands against the base - the mirror of the server's rule for one,
  // which takes the row only when the write wins against EVERY revision it holds. One column
  // moved past the stamp is enough to keep the whole row, because a delete is a claim about all
  // of them at once. A job's framework fields don't count, since no app code can write them and so
  // there's no edit to keep.
  //
  // A row holding no revisions has nothing that could have moved, and a row that is already gone
  // has nothing to keep - both answer that the delete stands.
  static #deleteWins(type, row, write) {
    if (row === null) {
      return true;
    }

    const frameworkFields = Model.isEntityType(type)
      ? Model.entry(type).frameworkFields
      : [];

    return Object.keys(row["$revisions"] ?? {}).every(
      (field) =>
        frameworkFields.includes(field) || Overlay.#wins(row, write, field),
    );
  }

  static #fold(table, type, write) {
    const folded = Overlay.#applyWrite(
      type,
      table[write.entity_id] ?? null,
      write,
    );

    if (folded === null) {
      delete table[write.entity_id];
    } else {
      table[write.entity_id] = folded;
    }
  }

  static #foldInverseIds(inverse, targetId, base) {
    if (!Overlay.namesType(inverse.type)) {
      return base;
    }

    const sourceIds = new Set(base);

    for (const batch of Overlay.#batches) {
      batch.writes.forEach((write, index) => {
        if (write.entity_type !== inverse.type || batch.isLanded(index)) {
          return;
        }

        if (write.op === "delete") {
          sourceIds.delete(write.entity_id);
        } else if (
          write.relationship === inverse.forward &&
          write.target_id === targetId
        ) {
          if (write.op === "add_relationship") {
            sourceIds.add(write.entity_id);
          } else if (write.op === "delete_relationship") {
            sourceIds.delete(write.entity_id);
          }
        }
      });
    }

    return sourceIds;
  }

  // The defaults of the given type's framework fields, as a row spells them.
  static #frameworkDefaults(type) {
    const entry = Model.entry(type);

    return Object.fromEntries(
      entry.frameworkFields
        .filter((name) => Object.hasOwn(entry.defaults, name))
        .map((name) => [
          name,
          Model.unbox(entry.defaults[name], entry.attributes[name]),
        ]),
    );
  }

  // Whether the base holds both rows the given edge names. Asked of the model's types and not of
  // the bundle's list of synced ones, which a deploy changing only rules can leave behind what the
  // server sends. An edge of a type or to a type the model doesn't name can't be judged, so it
  // counts as held.
  static #holdsEnds(write) {
    if (!Model.isEntityType(write.entity_type)) {
      return true;
    }

    const relationship = Model.relationships(write.entity_type)[
      write.relationship
    ];

    if (!relationship || !Model.isEntityType(relationship.type)) {
      return true;
    }

    return (
      LocalDatabase.baseRow(write.entity_type, write.entity_id) !== null &&
      LocalDatabase.baseRow(relationship.type, write.target_id) !== null
    );
  }

  // Whether the base's row holds an older value than one the given write sets, or than one the server
  // kept where the write lost. False when the base holds no such row.
  static #isNewerThanBase(write, replacementEntry) {
    const row = LocalDatabase.baseRow(write.entity_type, write.entity_id);

    if (row === null) {
      return false;
    }

    return (
      Object.keys(write.new_data).some((field) =>
        Overlay.#wins(row, write, field),
      ) ||
      Object.entries(replacementEntry?.["$revisions"] ?? {}).some(
        ([field, revision]) =>
          revision > Overlay.revision(row["$revisions"], field),
      )
    );
  }

  // The inverse of a to-many the given relationship of the given type is, when it is one - an
  // entry the build bakes for a type this client holds.
  static #joinInverse(type, relationship) {
    if (!Model.isEntityType(type)) {
      return null;
    }

    const inverses = Model.inverses(type);

    if (!Object.hasOwn(inverses, relationship)) {
      return null;
    }

    const inverse = inverses[relationship];

    return inverse.reference ? null : inverse;
  }

  // A confirmed edge is the server's, so the inverses reading it hold it too - promoted into the
  // ids filed for the target row, where those are filed at all, so a confirmation landing before
  // the frame carrying the same edge shows nothing in between. An unfiled set is not this client's
  // to start: the row it would belong to was never sent with it.
  static #promoteInverseEdge(write, apply) {
    if (!Model.isEntityType(write.entity_type)) {
      return;
    }

    const relationship = Model.relationships(write.entity_type)[
      write.relationship
    ];

    if (!relationship || !Model.isEntityType(relationship.type)) {
      return;
    }

    for (const [name, inverse] of Object.entries(
      Model.inverses(relationship.type),
    )) {
      if (
        !inverse.reference &&
        inverse.forward === write.relationship &&
        inverse.type === write.entity_type &&
        LocalDatabase.hasFacts(relationship.type, name, write.target_id)
      ) {
        LocalDatabase.markAnswered(relationship.type, write.target_id);

        apply(relationship.type, name, write.target_id, write.entity_id);
      }
    }
  }

  static #promoteWrite(write) {
    if (write.op === "add_relationship") {
      // A row can leave while its batch waits, and sync tells nothing of a pair naming a row the
      // client doesn't hold, so nothing would ever take this one out again. Leaving it unfiled
      // loses nothing: should the row become this client's, the server tells the pair then.
      if (!Overlay.#holdsEnds(write)) {
        return;
      }

      LocalDatabase.addFact(
        write.entity_type,
        write.relationship,
        write.entity_id,
        write.target_id,
      );

      Overlay.#promoteInverseEdge(write, LocalDatabase.addFact);

      return;
    }

    if (write.op === "delete_relationship") {
      LocalDatabase.deleteFact(
        write.entity_type,
        write.relationship,
        write.entity_id,
        write.target_id,
      );

      Overlay.#promoteInverseEdge(write, LocalDatabase.deleteFact);

      return;
    }

    const base = LocalDatabase.baseRow(write.entity_type, write.entity_id);
    const promoted = Overlay.#applyWrite(write.entity_type, base, write);

    if (promoted === null) {
      LocalDatabase.deleteRow(write.entity_type, write.entity_id);

      return;
    }

    LocalDatabase.putRow(
      write.entity_type,
      Model.computeSortKeys(write.entity_type, promoted),
    );
  }

  // A moved counter takes no revision. There is nothing for an increment to be based on and
  // nothing for it to lose, which is what makes two clients' moves add up - its revision arrives
  // with the patch frame instead. A move is therefore applied whatever the base holds, exactly as
  // the server applies it: what keeps a move that has ALREADY landed from being added a second
  // time is the batch's marks (see Batch.unlanded), never a revision read here, since the server
  // does not store a mover's stamp when it advances a contended counter. An equal revision does
  // tell, and only of a page's row, where it puts a mark down (see Batches.landIncluded).
  //
  // A VALUE column is the opposite, and is applied only where it still wins against what the base
  // now holds. That is the server's own merge rule read locally, so what shows is the answer the
  // server is going to give rather than a guess at it: a newer value from elsewhere appears the
  // moment its frame lands, instead of sitting under a pending write until the round trip ends.
  //
  // Nothing applies, nothing is built - the base row is handed back UNCOPIED, which keeps a write
  // whose columns have all been overtaken from costing a copy of the row on every read.
  static #updated(type, row, write) {
    const newData = write.new_data ?? {};
    const attributeOps = Object.entries(write.attribute_ops ?? {});

    const applied = Object.keys(newData).filter((field) =>
      Overlay.#wins(row, write, field),
    );

    if (applied.length === 0 && attributeOps.length === 0) {
      return row;
    }

    const writtenAt = Model.wireDateTime(write.stamp);
    const heldAt = row.updated_at ?? null;

    // updated_at never goes back, as on the server: a later one the row holds stays.
    // server_updated_at stays as the base holds it: the server moves it when the write lands,
    // and its row says so.
    const updated = Object.assign({}, row, {
      updated_at:
        heldAt !== null && Model.compareTemporal(heldAt, writtenAt) > 0
          ? heldAt
          : writtenAt,
    });

    // Copied rather than shared: writing a revision into it otherwise reaches into the base's own
    // map, which every other reader of that row is holding.
    updated["$revisions"] = Object.assign({}, row["$revisions"] ?? {});

    for (const field of applied) {
      updated[field] = newData[field];
      updated["$revisions"][field] = write.stamp;
    }

    for (const [counter, {increment}] of attributeOps) {
      updated[counter] = Model.addIntegers(row[counter], increment);
    }

    return Model.computeSortKeys(type, updated);
  }

  // Whether a write's value for one column still stands against the base, which is what the
  // server's merge asks of it: the stamp has to be above the revision the column now holds.
  //
  // The server's other half - "the writer saw the revision that is stored" - is implied here
  // rather than checked. A client stamps above every revision it has observed, and base_revisions
  // is what it observed, so a column that has not moved passes the stamp comparison by
  // construction.
  //
  // A row the server stored has a revision for every column a write can set. A column the base
  // holds no revision for is one this client received none of, and reads as revision zero.
  static #wins(row, write, field) {
    return write.stamp > Overlay.revision(row["$revisions"], field);
  }

  // The revision recorded for a column, or zero. Only an own property counts, since a column can
  // be named like something every object inherits, such as constructor.
  static revision(revisions, field) {
    return (
      (Object.hasOwn(revisions ?? {}, field) ? revisions[field] : null) ?? 0
    );
  }

  // The write without the columns it lost and got no value back for, and without the operations
  // the server had no counter for, which `overriddenEntry` names under $attribute_ops.
  static #withoutUnanswered(write, overriddenEntry, replacementEntry) {
    const unanswered = Object.keys(overriddenEntry ?? {}).filter(
      (field) => !Object.hasOwn(replacementEntry ?? {}, field),
    );

    if (unanswered.length === 0) {
      return write;
    }

    const attributeOps = Object.fromEntries(
      Object.entries(write.attribute_ops ?? {}).filter(
        ([field]) =>
          !Object.hasOwn(overriddenEntry.$attribute_ops ?? {}, field),
      ),
    );

    const newData = Object.fromEntries(
      Object.entries(write.new_data ?? {}).filter(
        ([field]) => !unanswered.includes(field),
      ),
    );

    return {...write, attribute_ops: attributeOps, new_data: newData};
  }

  // What still folds of every pending write naming one row, in the order they were made.
  static #writesFor(type, id) {
    return Overlay.#batches.flatMap((batch) =>
      batch.writes.flatMap((write, index) => {
        if (write.entity_type !== type || write.entity_id !== id) {
          return [];
        }

        const unlanded = batch.unlanded(index);

        return unlanded === null ? [] : [unlanded];
      }),
    );
  }
}
