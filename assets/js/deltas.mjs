"use strict";

import Clock from "./clock.mjs";
import DropDigest from "./drop_digest.mjs";
import HologramRuntimeError from "./errors/runtime_error.mjs";
import LocalDatabase from "./local_database.mjs";
import Model from "./model.mjs";
import Overlay from "./overlay.mjs";
import PageAnswers from "./page_answers.mjs";

// What a frame does to the database. Deltas arrive grouped by op and then by entity type, and
// each of them is a statement about one moment - so they may be applied in any order. A row and
// an edge of its own do both arrive in one frame, and agree rather than conflict: the row states
// the whole target set of a relationship, the edge states one pair of it, and the server read
// both from one round. A patch cannot enter into it at all, since it merges into the FILED row,
// whose relationships were split into the facts when it was filed.
//
// Rows arrive flat and are filed flat. A row carries the target ids of the relationships the
// query included, never the rows behind them - those travel as deltas of their own - so filing
// one means putting its attributes in its type's table and its target ids in the relationship
// facts, with nothing left nested.
export default class Deltas {
  // The digests of the ids of each type the client holds a row of or finds in a set, under the salt
  // of the catch-up telling them, each id hashed once per catch-up rather than once per frame -
  // every frame of one catch-up hashes under one salt. A row filed since the last hashed drop of
  // its type - one a page carried, or one the client's own write filed when its answer came - is
  // hashed when the next one arrives. Kept until the next catch-up's salt replaces them or `reset`
  // forgets them: a digest per such id of the types a catch-up dropped any of by hash, less the
  // ones a hashed drop took.
  static #digests = {byType: new Map(), salt: null};

  // Forgets the digests worked out for the last catch-up.
  static reset() {
    Deltas.#digests = {byType: new Map(), salt: null};
  }

  // `insertOnly` is how rows a page carried are applied, which changes three things and nothing
  // else: a row already held is left alone, one that is filed is remembered as unconfirmed until
  // the stream delivers it, and its numbers past the final point are kept beside the row as shown
  // rather than in it (see LocalDatabase.carryNumbers). The numbers its render hid are held back
  // like a stream row's. A row held already takes none of them. `syncTokensDigest` beside it is the
  // digest of the sync tokens the page named, which says which of its numbers count here. The user
  // row a follow files goes in the same way, under the digest its message named.
  //
  // Left alone because what a page carries can be OLDER than what the client holds - a page
  // rendered at one moment lands after the stream delivered a later change to the same row - and
  // overwriting would put back a value nothing will correct, since the server sees nothing new to
  // send. It loses nothing: every change to a row the client already has arrives on the stream, in
  // order. That holds for a row filed after the store was read. One filed before it is settled by
  // the store read: the page's copy stays when the tab leads from the store and the store, under the
  // same digest of the sync tokens, isn't past the page's render, unless a queued batch moves a
  // counter of a row the store holds. So it does in any tab when the stored copy is known to have
  // been read no later than the page's, under the same rules. Otherwise the stored copy goes over
  // it, less the values the page is known to have newer (see LocalDatabase.restore). Over a page's
  // copy that stays, the counter moves of a queued write the page or the row's revisions say it
  // includes aren't added and its cancel of a job isn't applied (see Batches.landIncluded), until a
  // patch names the counter or the job's status (see #patchRow).
  //
  // `logSeq` is how far the log went when the rows were read, null or undefined for a frame or a page
  // that doesn't say. It's kept with the rows left as they were told (see #noteLogSeq).
  //
  // `inverses` is what the inverse sets the deltas state reverse on the server. One that reverses
  // something else here is passed over as if the deltas didn't state it (see #withoutForeignSets).
  //
  // Answers the rows this frame WROTE, each keyed "<type> <id>" - what a pending write of this
  // client's is matched against to learn that the base now holds its effect.
  //
  // Written, not merely mentioned. A delta the ingest passes over - a patch for a row the client
  // does not hold, a carried row it already has - leaves the base exactly as it was, so nothing
  // about it can be said to be in there. Naming it anyway would take a pending CREATE off the
  // screen: the fold would skip a write whose row the base does not carry, and nothing would put
  // it back until the answer arrived.
  static apply(statedDeltas, opts = {}) {
    LocalDatabase.discardUnstored();

    const deltas = Deltas.#withoutForeignSets(statedDeltas, opts.inverses);
    const written = new Set();
    const dropped = new Map();
    const heldLogSeqs = Deltas.#heldLogSeqs(deltas);
    const startsInverseOf = Deltas.#startsInverseOf(deltas, opts);

    for (const [op, byType] of Object.entries(deltas)) {
      for (const [type, items] of Object.entries(byType)) {
        if (op === "unsync_hashed" || op === "keep_hashed") {
          const keys =
            op === "unsync_hashed"
              ? Deltas.#dropHashed(type, items)
              : Deltas.#keepHashed(type, items);

          for (const key of keys) {
            written.add(key);
          }

          continue;
        }

        for (const item of items) {
          // Drops come ahead of dropped edges, and the seq of a row dropped went with it. The server
          // tells no edge of such a row, so this only guards against one.
          const isDropped =
            op === "unsync_relationship" &&
            LocalDatabase.baseRow(type, item.id) === null;

          const heldLogSeq = isDropped
            ? null
            : (LocalDatabase.logSeq(type, item.id) ??
              heldLogSeqs.get(`${type} ${item.id}`));

          // A page's rows leave a held one as it is, and a dropped one is gone.
          const copy =
            opts.insertOnly || op === "unsync_entity"
              ? null
              : PageAnswers.copyRead(type, item.id);

          const id = Deltas.#applyOne(op, type, item, opts, startsInverseOf);

          if (id !== null) {
            if (op !== "unsync_entity") {
              Deltas.#noteLogSeq(op, type, item, heldLogSeq, opts);
              PageAnswers.noteTold(type, item.id, copy);
            }

            written.add(`${type} ${id}`);
          }
        }

        if (op === "unsync_entity") {
          dropped.set(type, new Set(items));
        }
      }
    }

    // The server tells the pairs it knows of that name a row it drops, but the answer to one of
    // this client's batches can have filed a pair after the server read them. The holders aren't
    // written: this frame's number would land their pending writes, and a holder from a page can be
    // older than its stored record. Only the pair leaves the stored set.
    for (const [type, ids] of dropped) {
      LocalDatabase.deleteFactsNaming(type, ids, {writeHolders: false});
    }

    // Once the whole frame is filed, since a row can come ahead of the ones its sets are worked out
    // from. A page's copies aren't of one moment with the held ones, so of its rows only the sets
    // passed over above are worked out, which would otherwise render as empty.
    if (opts.insertOnly) {
      LocalDatabase.workOutPageInverses(
        written,
        Model.foreignInverses(opts.inverses),
      );
    } else {
      LocalDatabase.workOutPutInverses(deltas.put_entity ?? {});
    }

    return written;
  }

  // Answers the id of the row it wrote, or null when it wrote none, as for an edge under a name this
  // bundle's model has no set by (see LocalDatabase.knowsSet).
  static #applyOne(op, type, item, opts, startsInverseOf) {
    switch (op) {
      // An edge names its SOURCE row, which is the row whose relationships changed - the same row
      // a batch's edge write names.
      case "put_relationship":
        if (!LocalDatabase.knowsSet(type, item.relationship)) {
          return null;
        }

        LocalDatabase.addFact(
          type,
          item.relationship,
          item.id,
          item.target_id,
          {startsInverseOf},
        );

        return item.id;

      case "unsync_relationship":
        if (!LocalDatabase.knowsSet(type, item.relationship)) {
          return null;
        }

        LocalDatabase.deleteFact(
          type,
          item.relationship,
          item.id,
          item.target_id,
        );

        return item.id;

      // A deleted row and one out of reach are both told this way: either means the client no
      // longer holds it.
      case "unsync_entity":
        LocalDatabase.deleteRow(type, item);

        return item;

      case "patch_entity":
        return Deltas.#patchRow(type, item, startsInverseOf);

      case "put_entity":
        return Deltas.#putRow(type, item, opts, startsInverseOf);

      default:
        throw new HologramRuntimeError(`unknown sync delta op: ${op}`);
    }
  }

  // The server tells a client to drop a row by hash when it can't say whether the client holds it:
  // telling it the id would tell it that a row it may not read exists. So the client drops the rows
  // it holds whose ids hash to one it was sent, and knows nothing more of the rest.
  //
  // A row it drops this way can be named by the sets of rows it still holds, and the server, not
  // knowing it was held, tells nothing of those pairs - so they go too, or a set would name a row
  // the client was never told is back. So does a pair naming a row the client doesn't hold: a stream
  // cut inside a batch or a catch-up can leave one, and this is the only word that reaches it. Such
  // an id is one the client already has, so hashing it learns nothing. Answers the key of every row
  // it dropped and of every row the stream vouched for whose set it took one out of, both of which
  // it wrote and storing keeps. The server sends these in frames claiming no number of the client's
  // own batches, so naming a row whose set changed lands no pending write on it.
  static #dropHashed(type, items) {
    const dropped = new Set();

    for (const {digests, salt} of items) {
      const hashed = Deltas.#hashedIds(type, salt);

      for (const digest of digests) {
        const id = hashed.byDigest.get(digest);

        // Forgotten once dropped, so a digest told again finds nothing and walks no pairs. Filed
        // again, the id is hashed again.
        if (id !== undefined) {
          dropped.add(id);
          hashed.byDigest.delete(digest);
          hashed.ids.delete(id);
        }
      }
    }

    return Deltas.#dropRows(type, dropped);
  }

  // The server tells a client which rows of a type it may keep, by hash, when its user lost a grant
  // reaching every row of the type: the rows the grant hid can't be named, the rows still readable
  // can. So every held row of the type whose id hashes to none of them goes, as a hashed drop takes
  // a row, and so does every pair naming an id off the list that the client holds no row of. Hashed
  // here rather than looked up in the catch-up's digests, which can miss rows filed since they were
  // worked out - and every one of those has to be judged against the list.
  static #keepHashed(type, items) {
    const dropped = new Set();

    for (const {digests, salt} of items) {
      const kept = new Set(digests);

      for (const id of LocalDatabase.heldOrNamedIds(type)) {
        if (!kept.has(DropDigest.digest(salt, id))) {
          dropped.add(id);
        }
      }
    }

    return Deltas.#dropRows(type, dropped);
  }

  // An id the client holds no row of is only taken out of the sets naming it, here and in storage.
  // It isn't a row this frame wrote, and neither are the rows whose sets named it.
  static #dropRows(type, ids) {
    if (ids.size === 0) {
      return [];
    }

    const held = new Set();
    const unheld = new Set();

    for (const id of ids) {
      (LocalDatabase.baseRow(type, id) === null ? unheld : held).add(id);
    }

    const written = [];

    for (const id of held) {
      LocalDatabase.deleteRow(type, id);
      written.push(`${type} ${id}`);
    }

    return written
      .concat(LocalDatabase.deleteFactsNaming(type, held))
      .concat(
        LocalDatabase.deleteFactsNaming(type, unheld, {writeHolders: false}),
      );
  }

  // The log seqs held with the rows the frame puts or patches, or tells an edge of, keyed
  // "<type> <id>", read before it's applied: something earlier in the frame can change a set of such a
  // row, which forgets its seq. A drop takes a pair out of it, and a pair told under its other end
  // moves the inverse set (see LocalDatabase.addFact). The frame's own seq covers both.
  static #heldLogSeqs(deltas) {
    const held = new Map();

    for (const op of [
      "patch_entity",
      "put_entity",
      "put_relationship",
      "unsync_relationship",
    ]) {
      for (const [type, items] of Object.entries(deltas[op] ?? {})) {
        for (const {id} of items) {
          const logSeq = LocalDatabase.logSeq(type, id);

          if (logSeq !== null) {
            held.set(`${type} ${id}`, logSeq);
          }
        }
      }
    }

    return held;
  }

  // The test of the rows whose inverse sets the frame's pairs may start (see LocalDatabase.addFact):
  // the ones held, and the ones the frame puts, which can come after the pair. Null for a page's rows,
  // which start none.
  static #startsInverseOf(deltas, opts) {
    if (opts.insertOnly) {
      return null;
    }

    const putKeys = new Set();

    if (LocalDatabase.hasLazyTypes()) {
      for (const [type, rows] of Object.entries(deltas.put_entity ?? {})) {
        for (const {id} of rows) {
          putKeys.add(`${type} ${id}`);
        }
      }
    }

    return (type, id) =>
      LocalDatabase.baseRow(type, id) !== null || putKeys.has(`${type} ${id}`);
  }

  static #hashedIds(type, salt) {
    if (Deltas.#digests.salt !== salt) {
      Deltas.#digests = {byType: new Map(), salt};
    }

    let hashed = Deltas.#digests.byType.get(type);

    if (hashed === undefined) {
      hashed = {byDigest: new Map(), ids: new Set(), readAt: null};
      Deltas.#digests.byType.set(type, hashed);
    }

    // Reading every id walks every pair the client holds, and a big drop arrives over many frames
    // in a row, so it's read again only when something was filed since, or new rules gave the model
    // a set that can name the type.
    const readAt = `${LocalDatabase.filings()} ${Model.generation()}`;

    if (hashed.readAt === readAt) {
      return hashed;
    }

    hashed.readAt = readAt;

    for (const id of LocalDatabase.heldOrNamedIds(type)) {
      if (!hashed.ids.has(id)) {
        hashed.byDigest.set(DropDigest.digest(salt, id), id);
        hashed.ids.add(id);
      }
    }

    return hashed;
  }

  // Keeps the log seq of the frame or the page with the row the given item just wrote, or the one held
  // before when that's higher. Without one held before, nothing says how far what the item doesn't
  // state goes, so the row gets the given one only from a put, and only when it has no set the put
  // leaves out, but for one worked out from the other side (see LocalDatabase.notePutLogSeq). A drop
  // later in the frame that takes a pair out of the row forgets the seq again. Never called for a
  // dropped row, whose item is its id.
  static #noteLogSeq(op, type, item, heldLogSeq, {insertOnly, logSeq}) {
    const held = heldLogSeq ?? null;

    if (logSeq === null || logSeq === undefined) {
      LocalDatabase.noteLogSeq(type, item.id, null);
    } else if (held !== null) {
      LocalDatabase.noteLogSeq(
        type,
        item.id,
        LocalDatabase.higherLogSeq(held, logSeq),
      );
    } else if (op === "put_entity" && !insertOnly) {
      LocalDatabase.notePutLogSeq(type, logSeq, item);
    } else if (op === "put_entity") {
      LocalDatabase.noteFiledLogSeq(type, item.id, logSeq, item);
    } else {
      LocalDatabase.noteLogSeq(type, item.id, null);
    }
  }

  // A patch names a row the client was told about, so one naming a row it does not hold is one
  // it has already been told to let go of - a resync between the two is enough for that to
  // happen. Filing the changes alone would leave a row with holes where its other attributes
  // should be, and nothing would ever fill them.
  //
  // An updated number above the final point waits beside the row, which keeps the one it held.
  //
  // The rest of a page's copy stands under a patch, and so does what the page said of the queued
  // writes it includes, except for a move of a counter the patch names, or a cancel of the job whose
  // status it names: the patch's value can be from before the write, which would then not show. One
  // whose value has the write comes in a frame naming the write's batch, which lands it in the same
  // turn (see SyncStream.receiveFrame). A value the write sets needs none of this: its revision tells
  // (see Batch.unlanded).
  static #patchRow(type, changes, startsInverseOf) {
    Deltas.#observeRevisions(changes);

    const held = LocalDatabase.baseRow(type, changes.id);

    if (held === null) {
      return null;
    }

    const merged = Object.assign(
      {},
      held,
      LocalDatabase.holdNumbers(type, changes),
    );

    // A patch carries the revisions of the columns it names and nothing else, so the row's map is
    // the held one with those written over it - the assign above would otherwise have replaced the
    // whole map with the partial one, losing the revision of every column the patch left alone.
    merged["$revisions"] = Object.assign(
      {},
      held["$revisions"] ?? {},
      changes["$revisions"] ?? {},
    );

    Overlay.forgetIncludedMoves(type, changes.id, Object.keys(changes));

    Deltas.#fileRow(type, merged, {movesInverses: true, startsInverseOf});

    return changes.id;
  }

  // A row holds only the numbers that are final here, the rest waiting beside it (see
  // LocalDatabase.holdNumbers) - or, for one a page carried, kept beside it as shown (see
  // LocalDatabase.carryNumbers), since the render left out every number the server could not call
  // final. Those it left out come beside the row as hidden numbers, which wait like a stream row's.
  static #putRow(type, row, opts, startsInverseOf) {
    Deltas.#observeRevisions(row);

    if (opts.insertOnly) {
      if (LocalDatabase.baseRow(type, row.id) !== null) {
        return null;
      }

      Deltas.#fileRow(
        type,
        LocalDatabase.carryNumbers(type, row, opts.syncTokensDigest),
      );
      LocalDatabase.markCarried(type, row.id);

      return row.id;
    }

    LocalDatabase.forgetPageCopy(type, row.id);

    Deltas.#fileRow(type, LocalDatabase.holdNumbers(type, row), {
      movesInverses: true,
      startsInverseOf,
    });

    // The stream has delivered it, so it is no longer a row the client only has because a page
    // carried it - and no longer one the completeness marker should take away.
    LocalDatabase.unmarkCarried(type, row.id);

    return row.id;
  }

  // A to-many's ids and an inverse of a to-many's ids are facts - the second read off the related
  // rows' edges by the server, and kept current by the edges it reports for them. A set under a name
  // this bundle's model doesn't have is left out of the row (see #isUnknownSet). `factOpts` says what
  // the row's sets do to the inverse sets reversing them (see LocalDatabase.replaceFacts).
  static #fileRow(type, row, factOpts = {}) {
    const relationships = Model.relationships(type);
    const inverses = Model.inverses(type);
    const attributes = {};
    const facts = [];

    for (const [key, value] of Object.entries(row)) {
      const factKey =
        (Object.hasOwn(relationships, key) && relationships[key].toMany) ||
        (Object.hasOwn(inverses, key) && !inverses[key].reference);

      if (factKey) {
        facts.push([key, value]);
      } else if (!Deltas.#isUnknownSet(type, key, value)) {
        attributes[key] = value;
      }
    }

    Model.computeSortKeys(type, Model.readIntegers(type, attributes));
    LocalDatabase.putRow(type, attributes);

    // The whole target set of the relationship as it now stands, which is what a row states
    // about one: pairs it no longer names are pairs it no longer has.
    for (const [name, targetIds] of facts) {
      LocalDatabase.replaceFacts(type, name, row.id, targetIds, factOpts);
    }
  }

  // Whether the given field of a row is a set under a name this bundle's model doesn't have, like an
  // inverse a later build renamed (see LocalDatabase.knowsSet). No attribute travels as a list, so a
  // list under such a name can only be a set's ids.
  static #isUnknownSet(type, key, value) {
    if (!Array.isArray(value) || key.startsWith("$")) {
      return false;
    }

    const {attributes, inverses, relationships} = Model.entry(type);

    return ![attributes, inverses, relationships].some((names) =>
      Object.hasOwn(names, key),
    );
  }

  // The given deltas without the sets and the edges of the inverses that reverse something else here
  // than the given meanings say (see Model.foreignInverses). What is left out is then unstated, and
  // the pairs of the to-many this build's inverse reverses say what its set holds (see
  // LocalDatabase.addFact and LocalDatabase.workOutPutInverses). A set of rows of a lazy type can keep a
  // member whose pair is gone, unless one frame puts both rows, until the member's row is presented to
  // the session again. The given deltas stay as they are, since the frame carrying them is
  // relayed to the other tabs after.
  static #withoutForeignSets(deltas, inverses) {
    const foreign = Model.foreignInverses(inverses);

    if (foreign.size === 0) {
      return deltas;
    }

    const ownRows = (rows, names) =>
      rows.map((row) =>
        Object.fromEntries(
          Object.entries(row).filter(([key]) => !names.has(key)),
        ),
      );

    const ownEdges = (edges, names) =>
      edges.filter(({relationship}) => !names.has(relationship));

    const own = Object.assign({}, deltas);

    for (const [op, ownItems] of [
      ["patch_entity", ownRows],
      ["put_entity", ownRows],
      ["put_relationship", ownEdges],
      ["unsync_relationship", ownEdges],
    ]) {
      for (const [type, names] of foreign) {
        const items = own[op]?.[type];

        if (items !== undefined) {
          own[op] = Object.assign({}, own[op], {
            [type]: ownItems(items, names),
          });
        }
      }
    }

    return own;
  }

  // The clock's receive rule: every revision that ARRIVES lifts the clock past it, so a stamp this
  // client authors is above everything the server has told it about - which is what lets a write's
  // base_revisions be read as "the revision I saw" rather than as a guess.
  //
  // Deliberately about arrival rather than about what is kept, so it runs before a patch for an
  // unheld row is passed over and before a carried row already held is left alone. Neither of
  // those can reach a base_revisions today (both concern rows this client either lacks or holds a
  // filed copy of), so the conservative reading costs nothing and needs no case analysis.
  static #observeRevisions(row) {
    for (const revision of Object.values(row["$revisions"] ?? {})) {
      Clock.observe(revision);
    }
  }
}
