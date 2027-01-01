"use strict";

// The client's entity database: one plain table per entity type plus to-many relationship
// facts, holding rows exactly as the wire spells them - plain JSON values, sort keys beside
// them. Boxed terms are built only at the query result boundary, never stored here.
//
// The pot is flat. An entity reached through another entity's include lives in its own table
// like any other, and a to-many relationship is a fact pairing two ids - assembling includes is
// the reader's job, at read time. What the database holds is decided by the server, row by row:
// there is no client-side eviction, a row leaves when the server says it is no longer this
// client's to hold.

import Model from "./model.mjs";
import Overlay from "./overlay.mjs";
import PageAnswers from "./page_answers.mjs";
import SyncStream from "./sync_stream.mjs";

// What joins a type and an id into one carried-mark key. A NUL cannot occur in either half, so
// the two can never be told apart wrongly - and it is spelled as an escape rather than written
// into the file as a raw byte, which is what used to make git call this source binary and every
// grep over it come back empty.
const SEPARATOR = "\u0000";

// How many carried counts are kept. They last until the client can count for itself, so a tab that
// visits pages and never hears a marker would otherwise keep one for every query it was handed.
const CARRIED_COUNTS_LIMIT = 1000;

// How much text their keys may add up to, since a key spells a whole query and every value in it.
const CARRIED_COUNT_KEYS_LENGTH_LIMIT = 4_000_000;

// How much of that text one page snapshot may save, since a snapshot that doesn't fit in session
// storage on unload is lost whole.
const SAVED_COUNT_KEYS_LENGTH_LIMIT = 256_000;

// How much text the last ready answers one page snapshot saves may add up to, for the same reason.
const SAVED_ANSWERS_LENGTH_LIMIT = 256_000;

// What a put spells a row the client's own batch created with, beside its data (see
// Hologram.Sync.Frame.put_entity/3).
const OWN = "$own";

// What a page's row spells the numbers its render hid with, beside its data, because they weren't
// final under the render's limit (see LocalDatabase.carryNumbers).
const WAITING = "$waiting";

// The numbers that place a row in the server's order, which a row holds only once they are final.
const SEQUENCE_FIELDS = ["server_created_seq", "server_updated_seq"];

// What the point the carried rows were rendered at is once no single one can be told, because a
// page came without a readable one or without its digest of the sync tokens, or pages came with
// different digests.
const UNKNOWN = Symbol("unknown");

export default class LocalDatabase {
  // Who the client is, the session's user id as exact text from the server - null for a visitor.
  // It only tells owners apart: it names whose rows and queued writes this database holds, and is
  // never an id to look up. It arrives with the page rather than with the rows, and a resync does
  // not clear it: what the client may see can change without anyone becoming someone else.
  static get actorKey() {
    return LocalDatabase.#actorKey;
  }

  static set actorKey(actorKey) {
    if (
      LocalDatabase.isActorKeySet &&
      (actorKey ?? null) !== (LocalDatabase.#actorKey ?? null)
    ) {
      LocalDatabase.actorKeyChanges += 1;
    }

    LocalDatabase.#actorKey = actorKey;
    LocalDatabase.isActorKeySet = true;
  }

  // How many times the user above changed. A user who signs out and back in is the same id again,
  // and this tells the two apart: what was read in between was somebody else's. The first page
  // saying who the client is isn't a change: nothing was read for anyone before it.
  static actorKeyChanges = 0;

  // Made public to make tests easier
  //
  // Whether the user above was ever set, which is when changes of it start counting. A reset leaves
  // it, like the user.
  static isActorKeySet = false;

  // The same user as the data layer reads them - the id of a user entity, or null for a visitor and
  // for a user id no user entity can have, like an app's own serial id. The rules, the grants and
  // the session user ask about this one, the way the server's data layer does; who owns the rows
  // and the queued writes is the id above, which keeps two such users of one browser apart.
  static actorEntityId = null;

  // The entity types each count in syncCounts reads, under the same key - which types this client
  // has to hold every row of before it counts for itself.
  static syncCountTypes = {};

  // What the renders that handed pages over counted, keyed by the field and the query each ran -
  // held across page visits, so a page Back or Forward returns to finds its number, until this
  // client's own database is complete enough to count for itself.
  static syncCounts = {};

  // The identity period the held counts were carried in (see IdentityTracker).
  static syncCountsPeriod = null;

  static #actorKey = null;

  // What the page that filed each row before the store was read said of the batches the row includes,
  // null when it said nothing, by "<type> <id>" (see keepApplied).
  static #carriedApplied = new Map();

  // The lowest point the pages filed since the last restore or reset were rendered at, as a BigInt:
  // the final limit their renders read under (see Hologram.Template.Renderer). UNKNOWN once any of
  // them came without a readable one or named no digest of the sync tokens, or two of them named
  // different ones, and null while none was noted. The lowest, since `restore` judges every held
  // row by one comparison and the oldest render is the one that can be behind. Points worked out
  // under different digests have no order.
  static #carriedPoint = null;

  // The digest of the rules the pages noted with the point above were judged by, as a cursor names
  // it (see Hologram.Sync.Cursor). UNKNOWN once one of them named none or two of them named different
  // ones, and null while none was noted.
  static #carriedPolicyDigest = null;

  // The lowest rebuild seq the pages noted with the point above were rendered under (see
  // Hologram.Sync.Rebuild), and null while none was noted. The lowest for the same reason.
  static #carriedRebuildSeq = null;

  // The digest of the sync tokens the point above was worked out under. It can be another than the
  // one held (see #syncTokensDigest), which a page naming another doesn't change (see
  // DataLayer.ingestMountData).
  static #carriedSyncTokensDigest = null;

  // type -> relationship -> source id -> Set of target ids
  static #facts = {};

  // How many times anything was filed here, which lets a reader of every id skip reading them again
  // (see `filings`). A reset leaves it: a reset adds no id, and whatever is filed after one moves it.
  static #filings = 0;

  // How many times anything was taken out of here, for `changes`. A reset counts too.
  static #removals = 0;

  // The rows held on an earlier word of the server's - a page render's, or a stream's from before
  // a resync - until this fill confirms them. What is still here when the fill declares itself
  // complete was never the client's to hold, or is no longer: a grant revoked between a render
  // and a connect, or a row deleted while the browser was away.
  static #carried = new Set();

  // The rows an answer filed while a fill was on its way, each with the number of the batch that
  // created them. Each is carried until a frame delivers it or the fill ends, so nothing stores it
  // before then. The type's marker takes away the ones whose batch the fill read and left out (see
  // #settlePromoted). The rest wait here, out of the marker's sweep, until the marker ending the
  // fill. A record describes only the copy the answer filed, so it goes as soon as that copy is
  // delivered, vouched for or deleted: a copy carried after that is swept like any other.
  static #promotedSeqs = new Map();

  // Whether the server has declared everything complete, and the entity types it has declared
  // complete before that - until a type is, the database answers a query over it with part of the
  // truth and its readers must not treat it as the whole.
  static #syncedAll = false;

  static #syncedTypes = new Set();

  // type -> id -> how far the log went when what the row holds was read, as the wire spelled it: every
  // logged change in the row, its sets and its verdicts is at or below it. Every write to a row
  // forgets its seq, and whoever wrote it notes one again when it knows one covering all the row
  // holds. Taken under the digest of the sync tokens held, as the numbers are. A seq covers what a
  // migration changed too, since it logs the rows it fills, converts or drops. It says nothing of the
  // rules the sets and the verdicts were judged by, since a change of rules is not in the log.
  static #logSeqs = {};

  // The rows an answer to one of this client's own batches can have changed since a seq covering all
  // they hold was last noted (see #logSeqs). An answer can overtake what the session read before the
  // batch, so the seq of that read doesn't cover the change. Deleting a row leaves it here, since a page
  // can bring the row back before what the session read ahead of the delete arrives. The seq of the
  // page's row leaves it here too, for the same reason.
  static #answeredRows = new Set();

  // The bundle's lazy types (Hologram.sync.lazyTypes) as a set, with the list it was made from.
  static #lazy = {list: null, set: new Set()};

  // The lazy queries this tab knows of, by key (the spelling of the query, see
  // QuerySpelling.spell), each with its state. A query reading a lazy type can't be answered from
  // whatever rows of the type are held, since the client holds only the rows its queries loaded.
  // A carried query is one a page's render answered in full: the rows it read came with the page,
  // so they are the whole answer until the query's own subscription is ready. Each holds the ids
  // of the rows it was answered with, in order (rootIds), or null for a count, and the number of the
  // last of this client's own batches the server read that answer with (appliedSeq), or null for none
  // or one that isn't known. With them go the values the server stated of derived fields the client
  // can't compute from the rows it holds (values), for the answer's rows and the ones embedded under
  // them, as type -> id -> field -> value, each spelled as an attribute of its type is on the wire.
  //
  // The rows whose place in the answer this client's own batches changed past that are kept with it
  // (own, the id of each with the set of the batches that changed it): the ids know nothing
  // of them. They outlive the overlay, since a batch's answer and its rows can come before the ids read
  // with it do. A row goes once ids read with all its batches come, or they are let go of unconfirmed.
  // All the batches those places were told with are kept beside them the same way (ownBatches), since
  // one that changed no place can have made or deleted a row another's change is judged by.
  //
  // The eager queries a page answered are here too, as carried ones, while the page's answer lasts (see
  // PageAnswers).
  //
  // Not stored and not part of the identity's rows: a refill keeps it, since the rows the render
  // carried stay held, and a reset wipes it with them.
  static #queries = new Map();

  // The last ready answer of each derived field reading a lazy type, by the field's slot (see
  // DataLayer.answerDerivedQuery): the key of the query it answered and that query's term, with
  // the ids of the rows it answered with (rootIds) and the values stated with them (values, see
  // #queries), or the number for a count. A field whose current query isn't ready shows it, read over
  // the held rows of those ids, so a row deleted since leaves it. Wiped by a reset with the rows and
  // by a page mount, kept by a refill. A page restored from its snapshot starts with the ones the
  // snapshot saved.
  static #answers = new Map();

  // The ones of a page being restored from its snapshot, until it mounts and they take the place of
  // the left page's. Null with none being restored. Wiped as #answers is.
  static #restoredAnswers = null;

  // The rows whose inverse sets the current frame moved with a pair of a to-many (see
  // #addToInverses), each keyed "<type> <id>", for this tab to store (see takeMovedInverseKeys).
  static #movedInverseKeys = new Set();

  // The sets not stated with a row the server put or confirmed, or with a stored one that went over a
  // page's (see restore), each waiting for the marker of its source type to be worked out:
  // "<type> <name>" -> {ids, name, type}, the row's type and the inverse's name there. A record leaves
  // such a set out (see records).
  static #unstatedInverses = new Map();

  // The numbers the server counted for the lazy count queries this tab subscribes to, by key. Each
  // is kept current over the stream, so it comes before one a page's render carried (syncCounts).
  static #liveCounts = new Map();

  // The rows of lazy types held since before a refill (see #carried), which are presented to the
  // session with no number. Their numbers can have been taken under another digest of the sync
  // tokens than the current one, and an equal number under that one would have the session take an
  // old row for the current one. So can a row's values be wrong under the number that is current,
  // when the refill is a rebuild (see Hologram.Sync.Rebuild). A row a page brought that can have
  // been rendered before the rebuild this client did, or is to do, is one of them for the same
  // reason: the fill never sends a lazy type, so only the session takes such a row away.
  static #refilled = new Set();

  // type -> relationship -> source id -> Set of the ids its stored set names and the set held here
  // doesn't: a set a page filed is kept in a tab that leads from the store when the store isn't
  // past the page's render, and a row made again since the stored one takes no stored set (see
  // `restore`), while the stored one stays as it was. A pair a cut stream left there would come back
  // on a later page load, so a drop naming one takes it out of the stored set too (see
  // `takeStoredFactRemovals`). Only the pair: the holder held here can be older than the stored one,
  // so it isn't written over it.
  static #storedOnlyFacts = {};

  // What the last frame took out of stored sets, each `{id, relationship, targetIds, type}`, until
  // the tab storing that frame takes it.
  static #storedFactRemovals = [];

  // What has been marked complete since this client last changed identity, which a refill doesn't
  // take back. A number saved before the client counted a query for itself is behind what it
  // counted, even while a refill has it waiting to count again. Giving up a place counts as
  // everything marked, since the server hands one out only for a whole pot, and a document that
  // resumed from a stored place may have heard no marker yet (see noteHeldPlace). That holds on
  // every path that drops a whole pot's place, which is why it's noted where the place goes, not by
  // the refill that can follow later.
  static #everSyncedAll = false;

  static #everSyncedTypes = new Set();

  // type -> id -> row
  static #tables = {};

  // How far every number the client holds is final: it holds every row it may read whose number is
  // at or below it, so a row numbered above it can still be followed by one numbered below, which
  // would sort ahead of it. The highest the server told, whichever node told it - each works out
  // its own - until the digest of the sync tokens changes (see `forgetFinal`).
  static #finalSeq = null;

  // type -> number: how far a fill's marker made the numbers of its type final, while the fill
  // that sent it runs. The marker carries the fill's one point, but only for its own type: the
  // rows of a type still to come arrive in no number order, so until its marker a number at or
  // below the point can still be followed by a lower one. The marker ending the fill makes the
  // point every type's, and anything that resets or replaces the final point drops them (see
  // #dropTypeFinals).
  static #typeFinalSeqs = {};

  // The digest of the sync tokens the final points and the numbers the rows hold were taken under,
  // or null while it isn't known. A number compares only with a point taken under the same digest:
  // under another one the server may give the same numbers to other saves. Changed in one place
  // (see adoptSyncTokensDigest).
  static #syncTokensDigest = null;

  // type -> id -> {numbers: {field: number}, shown?: {field: number}, own: boolean} - each number
  // a row came with above the final point, or a page's render hid from a row it carried (see
  // carryNumbers), held back from the row until the point reaches it. The row holds the number it
  // had before, final, or null when it had none, so a number a reader finds is always final and no
  // reader has to ask. Shown is the numbers a page carried above the point: final on the server, so
  // a list orders the row by them (see orderingKey), and kept only beside the page's version of the
  // row (see holdNumbers and putStored). Own is whether the row's own batch created it, kept while
  // its created number waits: until then it is this client's own unnumbered row.
  static #waiting = {};

  // Files nothing under a name the type has no set by (see knowsSet), and neither do deleteFact and
  // replaceFacts.
  //
  // A pair of a to-many is filed in the inverse sets reversing it too, and deleteFact takes it out of
  // them. The server tells a pair under both ends, but it names an inverse as its own build does, and
  // an inverse isn't in the model digest, so a tab of another build can know the set by another name.
  // The to-many's name is in the digest, so both builds agree on it.
  //
  // `startsInverseOf` is for a pair the stream told (see #addToInverses).
  static addFact(
    type,
    relationship,
    sourceId,
    targetId,
    {startsInverseOf = null} = {},
  ) {
    if (!LocalDatabase.knowsSet(type, relationship)) {
      return;
    }

    LocalDatabase.#filings += 1;
    LocalDatabase.#forgetLogSeq(type, sourceId);

    const targetIds = LocalDatabase.#targetIds(type, relationship, sourceId);

    if (!targetIds.has(targetId)) {
      PageAnswers.forgetUnchanged(type, sourceId);
      targetIds.add(targetId);
    }

    LocalDatabase.#addToInverses(
      type,
      relationship,
      sourceId,
      targetId,
      startsInverseOf,
    );
  }

  // The three below answer what the SERVER last said, with no pending write folded in. Ingest
  // asks these: a frame is a statement about the server's row, so deciding whether the client
  // holds one has to be asked of the server's copy - a row that exists only as a write this
  // client has not sent yet is not a row the server can be talking about.
  static baseRow(type, id) {
    return LocalDatabase.#tables[type]?.[id] ?? null;
  }

  static baseTable(type) {
    return LocalDatabase.#tables[type] ?? {};
  }

  static baseTargetIds(type, relationship, sourceId) {
    return LocalDatabase.#facts[type]?.[relationship]?.[sourceId] ?? new Set();
  }

  // Every held row goes back to awaiting the server's word, because a whole fill is about to say
  // which of them are still this client's. The rows and their facts STAY - the screen goes on
  // showing them and an action can still read and write them - and the marker ending the fill
  // takes away whatever it never delivered, through the same sweep that takes away the rows a
  // page carried and the stream never vouched for.
  //
  // The completeness marks go, because nothing is complete again until a marker says so. A carried
  // count stays: it's the only number the client has for a query it can't count yet, and the first
  // greeting of a page load comes here right after the page filed its counts. Like the rows kept
  // above, it can be behind what the user may now read, until the marker of the last type it
  // reads. Counting sooner would count a table still being filled or swept. One the client has
  // been counting itself goes, while the marks still say which those are. Kept past them, it would
  // come back as a number the rows have moved on from. Whether the client held a place before
  // this isn't the refill's to know: the place can be gone well before it (see noteHeldPlace).
  static beginRefill() {
    for (const [type, table] of Object.entries(LocalDatabase.#tables)) {
      for (const id of Object.keys(table)) {
        LocalDatabase.markCarried(type, id);

        if (LocalDatabase.isLazyType(type)) {
          LocalDatabase.markRefilled(type, id);
        }
      }
    }

    // A row answered before this fill's session began is in everything the fill reads, so every
    // marker covers it and it needs no number of its own. An answer can overtake a resync frame,
    // and then the marker may take away a row its session is about to judge. The session hands it
    // back after the fill when its user may read it.
    LocalDatabase.#promotedSeqs = new Map();

    LocalDatabase.#dropCountable();
    LocalDatabase.#dropTypeFinals();
    LocalDatabase.#syncedAll = false;
    LocalDatabase.#syncedTypes = new Set();
    LocalDatabase.#unstatedInverses = new Map();
  }

  // Files the counts a page visit carried beside the ones earlier visits did. A number for a query
  // the client can already count is no use, so it isn't kept, and neither is one held from before
  // its types were marked. The oldest go when there are too many, but never the ones given here:
  // they are the numbers of the page being mounted.
  static carryCounts(counts, countTypes) {
    LocalDatabase.#dropCountable();

    for (const [key, count] of Object.entries(counts)) {
      LocalDatabase.#fileCount(key, count, countTypes[key]);
    }

    LocalDatabase.#trimCounts(new Set(Object.keys(counts)));
  }

  // Marks the given lazy queries carried, the ones a page's render answered in full, given as
  // key -> the ids of the rows the render answered it with, in order, or null for a count. A live
  // count from before goes, since the render's is the newer. The number is that of the last of this
  // client's own batches the render is known to have read, or null for none: what those changed is in
  // the answer already. The values are the ones the render stated (see #queries), by key, with no
  // entry for a query it stated none for.
  static carryQueries(queries, appliedSeq = null, values = {}) {
    for (const [key, rootIds] of Object.entries(queries)) {
      LocalDatabase.#liveCounts.delete(key);

      const query = LocalDatabase.#queries.get(key);

      LocalDatabase.#queries.set(key, {
        appliedSeq,
        own: LocalDatabase.#uncoveredOwn(query?.own ?? new Map(), appliedSeq),
        ownBatches: LocalDatabase.#uncovered(
          query?.ownBatches ?? [],
          appliedSeq,
        ),
        rootIds: rootIds ?? null,
        state: "carried",
        values: values[key] ?? {},
      });
    }
  }

  // Forgets the lazy query under the given key and its answer.
  static dropQuery(key) {
    LocalDatabase.#dropCounts(key);
    LocalDatabase.#queries.delete(key);
  }

  // The live count of the lazy query under the given key, or null when there is none.
  static liveCount(key) {
    return LocalDatabase.#liveCounts.get(key) ?? null;
  }

  // Takes the number the server counted for the lazy query under the given key.
  static putLiveCount(key, count) {
    LocalDatabase.#liveCounts.set(key, count);
  }

  // Marks the given lazy query stale: the server no longer answers it, so its answer isn't kept
  // current from here on.
  static staleQuery(key) {
    LocalDatabase.#dropCounts(key);

    LocalDatabase.#queries.set(key, {
      appliedSeq: null,
      own: LocalDatabase.#queries.get(key)?.own ?? new Map(),
      ownBatches: LocalDatabase.#queries.get(key)?.ownBatches ?? new Set(),
      rootIds: LocalDatabase.queryRootIds(key),
      state: "stale",
      values: LocalDatabase.queryValues(key),
    });
  }

  // Notes the rows whose places in the answer to the lazy query under the given key this client's own
  // batches changed (see #queries), given as id -> the batches that changed the row's, and all the
  // batches they were told with.
  static noteOwnRows(key, changes, told = []) {
    const {own, ownBatches} = LocalDatabase.#queries.get(key);

    for (const batch of told) {
      ownBatches.add(batch);
    }

    for (const [id, batches] of changes) {
      own.set(id, new Set([...(own.get(id) ?? []), ...batches]));
    }
  }

  // The ids of the rows whose place in the answer to the lazy query under the given key this client's
  // own batches changed, where the query's root ids don't cover it (see #queries).
  static queryOwnIds(key) {
    const own = LocalDatabase.#queries.get(key)?.own ?? new Map();

    return new Set(
      [...own.keys()].filter((id) =>
        [...own.get(id)].some(LocalDatabase.#stands),
      ),
    );
  }

  // The batches the rows' places were told with, the ones that changed none of them among them.
  static queryOwnBatches(key) {
    const batches = LocalDatabase.#queries.get(key)?.ownBatches ?? [];

    return [...batches].filter(LocalDatabase.#stands);
  }

  // What noteOwnRows was last told from for the answer of the given lazy query, as noteOwnBasis took
  // it, or null when it wasn't since the answer came.
  static ownBasis(key) {
    return LocalDatabase.#queries.get(key)?.ownBasis ?? null;
  }

  static noteOwnBasis(key, basis) {
    LocalDatabase.#queries.get(key).ownBasis = basis;
  }

  // Marks the given lazy query ready: the server read it with this client's own batches up to the
  // given number, or null for none, and it was answered with the rows of the given ids, in order, and
  // the given stated values (see #queries), which take the place of all the ones before.
  static readyQuery(key, rootIds, appliedSeq, values = {}) {
    const query = LocalDatabase.#queries.get(key);

    LocalDatabase.#queries.set(key, {
      appliedSeq,
      own: LocalDatabase.#uncoveredOwn(query?.own ?? new Map(), appliedSeq),
      ownBatches: LocalDatabase.#uncovered(query?.ownBatches ?? [], appliedSeq),
      rootIds,
      state: "ready",
      values,
    });
  }

  // This client's own pending batches holding a write of any of the given types that the root ids of
  // the lazy query under the given key don't cover, in the order they were made.
  static uncoveredBatches(key, types) {
    const appliedSeq = LocalDatabase.queryAppliedSeq(key);

    return Overlay.batchesOf(types).filter(
      (batch) => !LocalDatabase.#covers(appliedSeq, batch),
    );
  }

  // The last ready answer kept for the given field slot, or null (see #answers).
  static keptAnswer(slot) {
    return LocalDatabase.#answers.get(slot) ?? null;
  }

  // Keeps the given ready answer as the given field slot's last one (see #answers).
  static keepAnswer(slot, answer) {
    LocalDatabase.#answers.set(slot, answer);
  }

  // The ids of the rows the lazy query under the given key was answered with, in order, or null
  // when they aren't known.
  static queryRootIds(key) {
    return LocalDatabase.#queries.get(key)?.rootIds ?? null;
  }

  // The values of derived fields the server stated with the answer to the lazy query under the given
  // key (see #queries), empty when it stated none.
  static queryValues(key) {
    return LocalDatabase.#queries.get(key)?.values ?? {};
  }

  // The number of the last of this client's own batches the server read the lazy query under the
  // given key with, or null for none or one that isn't known.
  static queryAppliedSeq(key) {
    return LocalDatabase.#queries.get(key)?.appliedSeq ?? null;
  }

  // Whether the lazy query under the given key is answered by its root ids (see #queries).
  static isQueryAnswered(key) {
    return ["carried", "ready"].includes(LocalDatabase.queryState(key));
  }

  // The state of the lazy query under the given key, or null for one this tab knows nothing of.
  static queryState(key) {
    return LocalDatabase.#queries.get(key)?.state ?? null;
  }

  // The last ready answers of the page on screen, or of the one being restored, as [slot, answer],
  // the form a page snapshot stores them in (see #answers). One that doesn't fit is left out.
  static answerEntries() {
    const answers = LocalDatabase.#restoredAnswers ?? LocalDatabase.#answers;
    let length = 0;

    return [...answers].filter(([slot, answer]) => {
      const answerLength = LocalDatabase.#answerLength(slot, answer);

      if (length + answerLength > SAVED_ANSWERS_LENGTH_LIMIT) {
        return false;
      }

      length += answerLength;

      return true;
    });
  }

  // The given carried counts that are still held and that the client can't count yet, as
  // [key, number, types or null], the form a page snapshot stores them in. Not the ones that read a
  // lazy type, which come back as the last ready answers of their fields (see answerEntries): one
  // brought back as carried would pass for an answer to the query as it stands.
  static countEntries(keys) {
    const entries = [];
    let length = 0;

    for (const key of keys) {
      if (
        !Object.hasOwn(LocalDatabase.syncCounts, key) ||
        LocalDatabase.#readsLazyType(LocalDatabase.syncCountTypes[key]) ||
        LocalDatabase.countsLocally(key)
      ) {
        continue;
      }

      length += key.length;

      if (length > SAVED_COUNT_KEYS_LENGTH_LIMIT) {
        break;
      }

      entries.push([
        key,
        LocalDatabase.syncCounts[key],
        LocalDatabase.syncCountTypes[key] ?? null,
      ]);
    }

    return entries;
  }

  // Whether the client counts the query under the given key for itself: it holds every row of each
  // type the query reads, or everything, and none of them is lazy. A count carried with no types
  // waits for everything, and never counts locally while the bundle declares a lazy type.
  static countsLocally(key) {
    return LocalDatabase.#isCountable(LocalDatabase.syncCountTypes[key]);
  }

  static deleteFact(type, relationship, sourceId, targetId) {
    if (!LocalDatabase.knowsSet(type, relationship)) {
      return;
    }

    LocalDatabase.#removals += 1;

    if (
      LocalDatabase.#facts[type]?.[relationship]?.[sourceId]?.delete(targetId)
    ) {
      LocalDatabase.#forgetLogSeq(type, sourceId);
      PageAnswers.forgetUnchanged(type, sourceId);
    }

    LocalDatabase.#deleteFromInverses(type, relationship, sourceId, targetId);
  }

  // Forgets what is noted for the tab storing a frame, which each frame starts by. A tab that
  // doesn't store frames never takes it. Kept, a removal could take out a pair told again since,
  // and a row whose inverse set an answer moved could be stored before the row at the pair's other
  // end, which waits for the frame telling the pair.
  static discardUnstored() {
    LocalDatabase.#movedInverseKeys = new Set();
    LocalDatabase.takeStoredFactRemovals();
  }

  // Drops the last ready answer kept for the given field slot (see #answers).
  static dropAnswer(slot) {
    LocalDatabase.#answers.delete(slot);
  }

  // Drops the last ready answers kept for any but the given field slots (see #answers).
  static keepAnswersOf(slots) {
    for (const slot of LocalDatabase.#answers.keys()) {
      if (!slots.has(slot)) {
        LocalDatabase.#answers.delete(slot);
      }
    }
  }

  // Drops every last ready answer kept, and the ones of a page being restored (see #answers).
  static dropAnswers() {
    LocalDatabase.#answers = new Map();
    LocalDatabase.#restoredAnswers = null;
  }

  // A page is being restored, with the last ready answers its snapshot saved, in the form
  // answerEntries gives them. They are kept aside until the page mounts (see mountAnswers).
  static restoreAnswers(entries) {
    LocalDatabase.#restoredAnswers = new Map(entries);
  }

  // The page being restored mounts: its last ready answers take the place of the left page's.
  static mountAnswers() {
    LocalDatabase.#answers = LocalDatabase.#restoredAnswers ?? new Map();
    LocalDatabase.#restoredAnswers = null;
  }

  // A number counted for one user must never answer for another.
  static dropCounts() {
    PageAnswers.dropCounts();

    LocalDatabase.syncCountTypes = {};
    LocalDatabase.syncCounts = {};
  }

  // Files the counts a page snapshot saved, in the form countEntries gives them. A number already
  // held stays. It's usually from a later render, and when it isn't, both are old server counts
  // that end at the same marker. Each is filed as the newest either way, since they are the numbers
  // of the page being restored.
  static restoreCountEntries(entries) {
    LocalDatabase.#dropCountable();

    for (const [key, count, types] of entries) {
      const isHeld = Object.hasOwn(LocalDatabase.syncCounts, key);

      if (!isHeld && LocalDatabase.#wasCountable(types ?? undefined)) {
        continue;
      }

      LocalDatabase.#fileCount(
        key,
        isHeld ? LocalDatabase.syncCounts[key] : count,
        isHeld ? LocalDatabase.syncCountTypes[key] : (types ?? undefined),
      );
    }

    LocalDatabase.#trimCounts(new Set(entries.map(([key]) => key)));
  }

  // Every pair filed under a held row that names one of the given rows of the given type: in a
  // to-many of that type, and in an inverse of a to-many whose source is of that type. Answers the
  // key of every row the stream vouched for whose set lost one, which storing keeps.
  //
  // Given `writeHolders: false`, for ids the client no longer holds a row of or never did, it answers
  // none and queues each pair to be taken out of the stored set alone (see
  // `takeStoredFactRemovals`). The holder held here can come from a page older than its stored
  // record, and such a pair is no reason to write it over that record.
  //
  // The pairs of `kept`, as holder type -> relationship -> holder id -> a list of target ids, stay,
  // in the stored sets too.
  static deleteFactsNaming(type, ids, {kept = {}, writeHolders = true} = {}) {
    if (ids.size === 0) {
      return [];
    }

    const written = [];

    for (const [holderType, names] of LocalDatabase.#setsNaming(type)) {
      for (const holderId of Object.keys(LocalDatabase.baseTable(holderType))) {
        let changed = false;

        // Read through the set rather than through the dropped ids, which can be many more than
        // a set holds.
        for (const name of names) {
          const keptIds = new Set(kept[holderType]?.[name]?.[holderId]);

          const isDropped = (targetId) =>
            ids.has(targetId) && !keptIds.has(targetId);

          const named = Array.from(
            LocalDatabase.baseTargetIds(holderType, name, holderId),
          ).filter(isDropped);

          for (const targetId of named) {
            LocalDatabase.deleteFact(holderType, name, holderId, targetId);
            changed = true;
          }

          LocalDatabase.#queueStoredRemoval(
            holderType,
            name,
            holderId,
            isDropped,
            writeHolders ? [] : named,
          );
        }

        // A row a page carried is never stored, so one whose set changed isn't written either.
        if (
          writeHolders &&
          changed &&
          !LocalDatabase.#carried.has(`${holderType}${SEPARATOR}${holderId}`)
        ) {
          written.push(`${holderType} ${holderId}`);
        }
      }
    }

    return written;
  }

  // A row leaving takes its relationship facts with it - the pairs it was the source of say
  // nothing once there is no row to read them from.
  static deleteRow(type, id) {
    LocalDatabase.forgetPageCopy(type, id);
    LocalDatabase.#removals += 1;
    LocalDatabase.#forgetLogSeq(type, id);
    LocalDatabase.#promotedSeqs.delete(`${type}${SEPARATOR}${id}`);

    const table = LocalDatabase.#tables[type];

    if (table) {
      delete table[id];
    }

    delete LocalDatabase.#waiting[type]?.[id];

    const typeFacts = LocalDatabase.#facts[type];

    if (typeFacts) {
      for (const relationship of Object.keys(typeFacts)) {
        delete typeFacts[relationship][id];
      }
    }

    for (const relationshipFacts of Object.values(
      LocalDatabase.#storedOnlyFacts[type] ?? {},
    )) {
      delete relationshipFacts[id];
    }
  }

  // The given row a page carried as the base files it: a copy with every number above the final
  // point replaced by null, as a stream row's is (see holdNumbers). The render showed only numbers
  // final on the server, so each is kept beside the row as shown, and a list orders the row by it
  // while the field reads as not final here (see orderingKey).
  //
  // The numbers the render hid, because they weren't final under its limit, come beside the row's
  // data as `$waiting`, which doesn't reach the row. Each is its version's own number, held back
  // like a stream row's: filed when the point here reaches it - the render's node was behind this
  // one - and otherwise waiting beside the row until it does, so a reload whose stored place is
  // past the number still gets it.
  //
  // A held row takes none of the page's numbers, shown or hidden: its values aren't the page's
  // version, a number of which filed under them would pass comparisons their own fails, and the
  // stream brings their own.
  //
  // The digest of the sync tokens is the one the page named, or the message a user row came with
  // (see DataLayer.followIdentity). The numbers taken under another digest than the one held say
  // nothing here, so the row keeps neither kind, and a row the stream sends comes with its own. Nor
  // do the hidden numbers of a page naming no digest, while one is held. Its shown ones stay, since
  // a page naming no digest shows numbers only in a test sandbox, where every number is final: one
  // whose render found the final limit may be stale partway through carries none (see
  // Hologram.Sync.Carry.take/1).
  static carryNumbers(type, row, syncTokensDigest = null) {
    const filed = Object.assign({}, row);

    delete filed[OWN];
    delete filed[WAITING];

    if (LocalDatabase.baseRow(type, row.id) !== null) {
      return filed;
    }

    if (
      syncTokensDigest !== null &&
      syncTokensDigest !== LocalDatabase.#syncTokensDigest
    ) {
      return LocalDatabase.#withoutNumbers(filed);
    }

    for (const field of SEQUENCE_FIELDS) {
      if (
        !Object.hasOwn(row, field) ||
        LocalDatabase.isFinal(type, row[field])
      ) {
        continue;
      }

      filed[field] = null;

      LocalDatabase.#show(type, row.id, field, row[field]);
    }

    if (syncTokensDigest === LocalDatabase.#syncTokensDigest) {
      LocalDatabase.#holdHidden(type, row.id, row[WAITING] ?? {}, filed);
    }

    LocalDatabase.#settleEntry(type, row.id);

    return filed;
  }

  // Makes the given digest of the sync tokens the one the final points and the numbers the rows
  // hold were taken under. What was said under another digest is forgotten (see forgetFinal), and
  // so is a point held while no digest was known.
  //
  // With no digest known and no point held, only the numbers waiting beside the rows go, and the
  // own flags with them: they were taken under a digest not known, so a point taken under this one
  // can't say whether they are final. The numbers held as shown stay, whatever brought them.
  // Keeping a page's is safe, since a page naming no digest shows numbers only in a test sandbox,
  // where every number is final. The same goes for a user row. A stored record's come once the
  // digest stored with them is adopted (see restore and Tabs.#takeStore), and that doesn't vouch
  // for the ones of a store naming no digest. The seqs of the log kept with the rows go too. A page's
  // are noted only under the digest held, so none is known before one is adopted (see
  // DataLayer.ingestMountData).
  //
  // The answers of a page that named another digest go here rather than in forgetFinal, since they hold
  // through a refill under the same one (see PageAnswers).
  //
  // Null or undefined names no digest, so nothing is adopted.
  static adoptSyncTokensDigest(syncTokensDigest) {
    if (
      syncTokensDigest === null ||
      syncTokensDigest === undefined ||
      syncTokensDigest === LocalDatabase.#syncTokensDigest
    ) {
      return;
    }

    if (
      LocalDatabase.#syncTokensDigest === null &&
      LocalDatabase.#finalSeq === null &&
      Object.keys(LocalDatabase.#typeFinalSeqs).length === 0
    ) {
      LocalDatabase.#dropHidden();
      LocalDatabase.#logSeqs = {};
    } else {
      LocalDatabase.forgetFinal();
    }

    PageAnswers.keepUnder(syncTokensDigest);

    LocalDatabase.#syncTokensDigest = syncTokensDigest;
  }

  // How far the numbers the client holds are final, or null when it was told nothing yet.
  static finalSeq() {
    return LocalDatabase.#finalSeq;
  }

  // Forgets the digest of the sync tokens, how far the numbers are final, the numbers waiting for
  // it, the numbers the rows hold and the seqs of the log kept with them: the digest they were
  // taken under is no longer the server's, and under another one the server may give the same
  // numbers to other saves, so none of them says anything about the numbers that follow. A row kept
  // its number in place of one that waits, and a stored waiting number is taken up only over an
  // older one, so a number taken under the old digest left in a row would stay there past the
  // refill. A wrong number or point would stay the same way, so a rebuild forgets them too. Each
  // row goes on a copy, since readers hold the rows they were handed.
  //
  // The pages whose answers are kept take the seqs over, since each was read under the same digest as
  // its seqs, and the rows stay held through the refill (see PageAnswers).
  static forgetFinal() {
    PageAnswers.keepLogSeqs(LocalDatabase.#logSeqs);

    LocalDatabase.#finalSeq = null;
    LocalDatabase.#syncTokensDigest = null;
    LocalDatabase.#dropTypeFinals();
    LocalDatabase.#logSeqs = {};
    LocalDatabase.#waiting = {};

    for (const [type, table] of Object.entries(LocalDatabase.#tables)) {
      for (const row of Object.values(table)) {
        const numbered = SEQUENCE_FIELDS.filter(
          (field) => (row[field] ?? null) !== null,
        );

        if (numbered.length > 0) {
          const copy = Object.assign({}, row);

          for (const field of numbered) {
            copy[field] = null;
          }

          LocalDatabase.putRow(type, copy);
        }
      }
    }
  }

  // The copy of the row a page brought goes, for another copy or for none, and with it what the page
  // said of the batches it includes, and that the server sent it again as it was (see
  // PageAnswers.noteTold). A patch leaves the copy standing, so it doesn't come here: it takes back
  // only what was said of the counters it names (see Deltas.apply).
  static forgetPageCopy(type, id) {
    LocalDatabase.#carriedApplied.delete(`${type} ${id}`);

    Overlay.forgetIncluded(type, id);
    PageAnswers.forgetUnchanged(type, id);
  }

  // Forgets the verdicts every held row carries: they were, or can have been, worked out under rules
  // the server no longer enforces, and rules that differ only in what the browser never sees name
  // their verdicts by the same keys. Or they can be among what a rebuild repairs. A row the fill
  // sends again brings the new ones with it, and until then its operations answer as for a row that
  // came with none. Each row goes on a copy, since readers hold the rows they were handed.
  static forgetVerdicts() {
    for (const [type, table] of Object.entries(LocalDatabase.#tables)) {
      for (const row of Object.values(table)) {
        if (Object.hasOwn(row, "$verdicts")) {
          const copy = Object.assign({}, row);

          delete copy.$verdicts;

          LocalDatabase.putRow(type, copy);
        }
      }
    }
  }

  // The given row an answer to a batch carried as the base files it (see holdNumbers), with its
  // numbers only where the answer named the digest of the sync tokens held here,
  // `syncTokensDigest`, or neither is known. The numbers taken under another digest say nothing
  // here, and reading them as taken under this one could call one final. A row the stream sends
  // comes with its own.
  static holdAnsweredNumbers(type, row, syncTokensDigest) {
    return LocalDatabase.holdNumbers(
      type,
      syncTokensDigest === LocalDatabase.#syncTokensDigest
        ? row
        : LocalDatabase.#withoutNumbers(row),
    );
  }

  // The given row or patch as the base files it, a copy with every number above the final point
  // held back: the copy carries the number the row already holds in its place, or null, and the
  // number waits beside the row (see #waiting). A number at or below the point is filed as it
  // came, leaving one waiting for the same field to wait: a waiting number is above the point, so
  // it is the newer of the two, which a delivery sent again from an older place can put second.
  // The own flag doesn't reach the row. A number a page showed goes when the item names another for
  // its field: the item's values are another version than the page's, whose number it isn't.
  static holdNumbers(type, item) {
    const filed = Object.assign({}, item);

    delete filed[OWN];
    delete filed[WAITING];

    const held = LocalDatabase.baseRow(type, item.id);
    const entry = LocalDatabase.#waitingEntry(type, item.id);

    for (const field of SEQUENCE_FIELDS) {
      if (!Object.hasOwn(item, field)) {
        continue;
      }

      if (!LocalDatabase.isFinal(type, item[field])) {
        entry.numbers[field] = item[field];
        filed[field] = held?.[field] ?? null;
      }
    }

    for (const [field, number] of Object.entries(entry.shown ?? {})) {
      if (
        Object.hasOwn(item, field) &&
        !LocalDatabase.#sameNumber(item[field], number)
      ) {
        delete entry.shown[field];
      }
    }

    entry.own ||= item[OWN] === true;

    LocalDatabase.#settleEntry(type, item.id);

    return filed;
  }

  // Moves the final point up to the given one, and files every waiting number it now reaches into
  // its row. A point at or below the one held moves nothing: another node can be behind this one.
  static raiseFinal(finalSeq) {
    if (
      finalSeq === null ||
      finalSeq === undefined ||
      (LocalDatabase.#finalSeq !== null &&
        BigInt(finalSeq) <= BigInt(LocalDatabase.#finalSeq))
    ) {
      return;
    }

    LocalDatabase.#finalSeq = finalSeq;

    LocalDatabase.#fileFinal();
  }

  // Moves the final point of each given type up to the given one, for the rest of the fill whose
  // marker named them, and files every waiting number of theirs it now reaches. A point the one
  // held for everything reaches adds nothing.
  static raiseTypeFinal(types, finalSeq) {
    if (finalSeq === null || finalSeq === undefined) {
      return;
    }

    for (const type of types) {
      if (!LocalDatabase.isFinal(type, finalSeq)) {
        LocalDatabase.#typeFinalSeqs[type] = finalSeq;
      }
    }

    LocalDatabase.#fileFinal();
  }

  // Whether the field is one of the numbers a save is given, which a list orders by the rule in
  // orderingKey.
  static isSequenceField(name) {
    return SEQUENCE_FIELDS.includes(name);
  }

  // Where a row stands in a list ordered by one of its numbers, as `[rank, number]`, lowest first:
  // 0 for a number final here or one a page showed, 1 for no number known, 2 for a row this
  // client's own batch created, ordered among its kind by the number it waits for, and 3 for a row
  // the server has not saved yet. A row whose number isn't final here goes at the newest end, since
  // its number is above every final one, and so does this client's own work, which is newer still.
  static orderingKey(type, row, field) {
    const value = row[field] ?? null;
    const entry = LocalDatabase.#waiting[type]?.[row.id];
    const shown = entry?.shown?.[field];

    if (
      shown !== undefined &&
      (value === null || BigInt(shown) > BigInt(value))
    ) {
      return [0, LocalDatabase.#readNumber(shown)];
    }

    if (value !== null) {
      return [0, value];
    }

    if (entry?.own) {
      return [
        2,
        LocalDatabase.#readNumber(
          entry.numbers[field] ?? entry.numbers.server_created_seq,
        ),
      ];
    }

    return [(row.server_created_at ?? null) === null ? 3 : 1, null];
  }

  // The numbers the given row waits for, as `{numbers, own}` with the ones a page showed as
  // `shown`, or null when it waits for none.
  static waitingNumbers(type, id) {
    return LocalDatabase.#waiting[type]?.[id] ?? null;
  }

  // How far the log went when what the given row holds was read, as the wire spelled it, or null when
  // it isn't known (see #logSeqs).
  static logSeq(type, id) {
    return LocalDatabase.#logSeqs[type]?.[id] ?? null;
  }

  // Keeps the given seq with the given row, or none for null or undefined (see #logSeqs). It has to
  // cover all the row holds. Called once the row and its sets are filed, since filing them forgets it,
  // and once a page's row is marked carried, which keeps it among the answered ones (see
  // #answeredRows).
  static noteLogSeq(type, id, logSeq) {
    if (logSeq === null || logSeq === undefined) {
      LocalDatabase.#forgetLogSeq(type, id);
      return;
    }

    (LocalDatabase.#logSeqs[type] ??= {})[id] = logSeq;

    if (!LocalDatabase.isCarried(type, id)) {
      LocalDatabase.#answeredRows.delete(`${type}${SEPARATOR}${id}`);
    }
  }

  // The higher of the two given seqs of the log, as it came, which covers all that either covers, or
  // null when one of them isn't known.
  static higherLogSeq(logSeq1, logSeq2) {
    if ((logSeq1 ?? null) === null || (logSeq2 ?? null) === null) {
      return null;
    }

    return BigInt(logSeq1) > BigInt(logSeq2) ? logSeq1 : logSeq2;
  }

  // Keeps the given seq with a row just filed whole, with the sets that are keys of `stated`. When the
  // row has a set besides those, it stayed from another copy, which the seq says nothing of, so the
  // row gets `mixedLogSeq` instead, the one covering both copies, none by default. A fill's row
  // states no set of a lazy type, for one.
  static noteFiledLogSeq(type, id, logSeq, stated, mixedLogSeq = null) {
    const isWhole = Object.entries(LocalDatabase.#facts[type] ?? {}).every(
      ([relationship, targetIdsById]) =>
        targetIdsById[id] === undefined || Object.hasOwn(stated, relationship),
    );

    LocalDatabase.noteLogSeq(type, id, isWhole ? logSeq : mixedLogSeq);
  }

  // Keeps the given seq with a row the stream just put. The sets of its inverses the put doesn't state
  // are worked out from the other side (see workOutPutInverses), which forgets the seq when it changes
  // one, so they count as stated. Not for a row an answer changed since: its set can hold the answer's
  // pair, which the seq needn't cover.
  static notePutLogSeq(type, logSeq, row) {
    const unstated = LocalDatabase.#isAnswered(type, row.id)
      ? []
      : LocalDatabase.#workableInverses(type).filter(
          ({isLazy, name}) => !isLazy && !Object.hasOwn(row, name),
        );

    const stated =
      unstated.length === 0
        ? row
        : Object.assign(
            {},
            row,
            Object.fromEntries(unstated.map(({name}) => [name, true])),
          );

    LocalDatabase.noteFiledLogSeq(type, row.id, logSeq, stated);
  }

  // Keeps the seq the session read the given row at when it found the row readable, or none when it
  // named none. A higher one held stays, since a page rendered after that read can have brought the row
  // back. A row an answer changed since is left as it is: the read can be from before the change
  // (see #answeredRows). `held` is the seq the row had before the links told with it were filed.
  static noteHeldLogSeq(
    type,
    id,
    logSeq,
    held = LocalDatabase.logSeq(type, id),
  ) {
    if (LocalDatabase.#isAnswered(type, id)) {
      return;
    }

    LocalDatabase.noteLogSeq(
      type,
      id,
      held === null ? logSeq : LocalDatabase.higherLogSeq(held, logSeq),
    );
  }

  // Notes that an answer to one of this client's own batches is about to change the given row, or a
  // set of it (see #answeredRows).
  static markAnswered(type, id) {
    PageAnswers.noteAnswered(type, id);

    LocalDatabase.#answeredRows.add(`${type}${SEPARATOR}${id}`);
  }

  // The rows an answer to one of this client's own batches changed that still await a refill's word,
  // as `[type, id]` pairs (see #answeredRows and #carried).
  static answeredCarriedRows() {
    return LocalDatabase.carriedEntries().filter(([type, id]) =>
      LocalDatabase.#answeredRows.has(`${type}${SEPARATOR}${id}`),
    );
  }

  // Answers a number that moves whenever a row or a pair is filed, so a caller holding what it read
  // of every id can tell whether reading them again could find a new one.
  static filings() {
    return LocalDatabase.#filings;
  }

  // Answers a value that differs whenever a row or a pair was filed or taken out since, so a caller
  // that worked something out from the rows can tell whether they still stand.
  static changes() {
    return `${LocalDatabase.#filings} ${LocalDatabase.#removals}`;
  }

  // Every READ passes through the overlay, so what a query, a policy check or an action sees is
  // the row as this client last left it - its own unsent writes folded over what the server sent.
  // With nothing pending each of these hands back exactly what the base one does, same object
  // included.
  static getRow(type, id) {
    return Overlay.foldRow(type, id, LocalDatabase.baseRow(type, id));
  }

  static getTable(type) {
    return Overlay.foldTable(type, LocalDatabase.baseTable(type));
  }

  static getTargetIds(type, relationship, sourceId) {
    return Overlay.foldTargetIds(
      type,
      relationship,
      sourceId,
      LocalDatabase.baseTargetIds(type, relationship, sourceId),
    );
  }

  // Whether a target set has been FILED for the triple, which is not the same as its holding
  // something. A row states the whole set of a relationship it names, empty sets included, so
  // "filed and empty" is a fact about the world and "never filed" is the absence of one - and the
  // absence is what a stored set may still speak for. `baseTargetIds` cannot tell them apart,
  // answering an empty set for both.
  static hasFacts(type, relationship, sourceId) {
    return LocalDatabase.#facts[type]?.[relationship]?.[sourceId] !== undefined;
  }

  // The ids of the given type the client holds a row of, or finds in a set of a row it holds, here
  // or in that set's stored copy. A set can name a row that never arrived or has already left: a
  // stream cut inside a batch or a catch-up leaves such a pair, and only a drop by hash or a keep
  // list can reach it afterwards, since the server doesn't know the client has it.
  static heldOrNamedIds(type) {
    const ids = new Set(Object.keys(LocalDatabase.baseTable(type)));

    for (const [holderType, names] of LocalDatabase.#setsNaming(type)) {
      for (const holderId of Object.keys(LocalDatabase.baseTable(holderType))) {
        for (const name of names) {
          for (const targetId of LocalDatabase.baseTargetIds(
            holderType,
            name,
            holderId,
          )) {
            ids.add(targetId);
          }

          const storedOnly =
            LocalDatabase.#storedOnlyFacts[holderType]?.[name]?.[holderId];

          for (const targetId of storedOnly ?? []) {
            ids.add(targetId);
          }
        }
      }
    }

    return ids;
  }

  // Whether the given name is one the model files a set of the given type under: a to-many, or an
  // inverse of a to-many. An inverse isn't in the model digest, so a server of another build can name
  // one this bundle doesn't have, and so can a store another build's bundle wrote. Nothing here would
  // read such a set. A type outside the model says nothing of its names, so any of them passes.
  static knowsSet(type, name) {
    if (!Model.isEntityType(type)) {
      return true;
    }

    const relationship = Model.own(Model.relationships(type) ?? {}, name);

    if (relationship !== undefined) {
      return Boolean(relationship.toMany);
    }

    const inverse = Model.own(Model.inverses(type), name);

    return inverse !== undefined && !inverse.reference;
  }

  // Keeps what a page said of this browser's batches with the rows it filed, each row its own page's
  // word, for a page mounted before the store was read: the queue it is about comes from the store
  // (see DataLayer.restore). A stored record going over a row takes it away, since the record can
  // lack a batch the page's copy had.
  //
  // The rows of a page that said nothing are kept too, with null: their revisions can still tell of a
  // batch (see Batches.landIncluded).
  static keepApplied(syncApplied, rowKeys) {
    for (const rowKey of rowKeys) {
      LocalDatabase.#carriedApplied.set(rowKey, syncApplied ?? null);
    }
  }

  // The types the bundle declares lazy.
  static lazyTypes() {
    return [...LocalDatabase.#lazyTypes()];
  }

  // The digest of the sync tokens the numbers held were taken under, or null while it isn't known.
  static syncTokensDigest() {
    return LocalDatabase.#syncTokensDigest;
  }

  static isAllSynced() {
    return LocalDatabase.#syncedAll;
  }

  // Whether the bundle declares the given entity type lazy (`sync_mode: :lazy`). No marker makes
  // such a type whole: the client holds only the rows its queries loaded, so a sweep or a count
  // over it would take part of the type for all of it.
  static isLazyType(type) {
    return LocalDatabase.#lazyTypes().has(type);
  }

  // Whether the client holds every row of the given entity type it may read, as of the place it's at:
  // the type has been marked complete, or the place held is a whole pot, which a tab that resumed from
  // the store can hold before it hears any marker (see noteHeldPlace).
  static isTypeWhole(type) {
    return (
      LocalDatabase.wasTypeSynced(type) ||
      (!LocalDatabase.isLazyType(type) &&
        SyncStream.syncCursor !== null &&
        SyncStream.placeIsWhole)
    );
  }

  static isTypeSynced(type) {
    return (
      !LocalDatabase.isLazyType(type) &&
      (LocalDatabase.#syncedAll || LocalDatabase.#syncedTypes.has(type))
    );
  }

  // Whether the given entity type has been marked complete since this client last changed identity. A
  // refill doesn't take that back, since it keeps the rows held.
  static wasTypeSynced(type) {
    return (
      !LocalDatabase.isLazyType(type) &&
      (LocalDatabase.#everSyncedAll || LocalDatabase.#everSyncedTypes.has(type))
    );
  }

  // Whether the given types are the ones the bundle declares lazy.
  static declaresLazyTypes(types) {
    const declared = LocalDatabase.#lazyTypes();
    const given = new Set(types);

    return (
      given.size === declared.size &&
      [...given].every((type) => declared.has(type))
    );
  }

  // Whether the bundle declares any entity type lazy.
  static hasLazyTypes() {
    return LocalDatabase.#lazyTypes().size > 0;
  }

  // Everything marked complete so far, as one value: whether all of it is, and which types are.
  //
  // Nothing stores it: completeness is declared by a marker on a STREAM, so a database read back at
  // a page load has been told nothing about it and starts with none, however much it holds. Which is
  // why it can be asked for whole - the answer is only ever what this run of the client has been
  // told.
  static syncedState() {
    return {
      all: LocalDatabase.#syncedAll,
      types: Array.from(LocalDatabase.#syncedTypes),
    };
  }

  static carriedEntries() {
    return Array.from(LocalDatabase.#carried, (entry) =>
      entry.split(SEPARATOR),
    );
  }

  // Whether the given row is held only on an earlier word of the server's (see #carried).
  static isCarried(type, id) {
    return LocalDatabase.#carried.has(`${type}${SEPARATOR}${id}`);
  }

  // Whether a number of the given type is final here: at or below the point every type has, or the
  // one its type's marker gave it in the fill running now. With a null type, only the point every type
  // has counts.
  static isFinal(type, number) {
    if (number === null || number === undefined) {
      return true;
    }

    return [
      LocalDatabase.#finalSeq,
      LocalDatabase.#typeFinalSeqs[type] ?? null,
    ].some((point) => point !== null && BigInt(number) <= BigInt(point));
  }

  // Whether the given row is presented to the session with no number (see #refilled).
  static isRefilled(type, id) {
    return LocalDatabase.#refilled.has(`${type}${SEPARATOR}${id}`);
  }

  // The held rows of lazy types, as a list of [type, id].
  static lazyRows() {
    return [...LocalDatabase.#lazyTypes()].flatMap((type) =>
      Object.keys(LocalDatabase.baseTable(type)).map((id) => [type, id]),
    );
  }

  // Those of them held on an earlier word of the server's than its session's (see #carried).
  static carriedLazyRows() {
    return LocalDatabase.carriedEntries().filter(
      ([type, id]) =>
        LocalDatabase.isLazyType(type) &&
        LocalDatabase.baseRow(type, id) !== null,
    );
  }

  // The number of the version of the given row this client holds, as its digits, for the session to
  // compare with the current one, or null when it isn't known. It's the number its last update was
  // given, or its creation for a row never updated: the highest one known, which can still be
  // waiting beside the row (see #waiting). Not for one whose values can be wrong under the number
  // they came with (see #refilled).
  static presentedSeq(type, id) {
    if (LocalDatabase.isRefilled(type, id)) {
      return null;
    }

    const number = LocalDatabase.#versionNumber(
      LocalDatabase.baseRow(type, id),
      LocalDatabase.#waiting[type]?.[id],
    );

    return number === null ? null : String(number);
  }

  static markCarried(type, id) {
    LocalDatabase.#carried.add(`${type}${SEPARATOR}${id}`);
  }

  // A row an answer filed while a fill is on its way, with the number of its batch. Nothing is
  // known yet of whether its user may read it, so it is carried and not stored. If its type's
  // marker is still to come and the fill read the batch without sending the row, the marker takes
  // it away. Otherwise its session judges it. The record lasts until this copy is delivered,
  // vouched for or deleted, its type's marker settles it, or the fill ends.
  static markPromoted(type, id, seq) {
    LocalDatabase.#promotedSeqs.set(`${type}${SEPARATOR}${id}`, seq);
    LocalDatabase.markCarried(type, id);
  }

  // Marks every row of a lazy type held only on an earlier word of the server's refilled.
  static markCarriedRefilled() {
    for (const [type, id] of LocalDatabase.carriedLazyRows()) {
      LocalDatabase.markRefilled(type, id);
    }
  }

  // A row to present with no number, in this tab or in the one that handed it over (see #refilled).
  static markRefilled(type, id) {
    LocalDatabase.#refilled.add(`${type}${SEPARATOR}${id}`);
  }

  // A row no longer carried has been vouched for or is gone, so an answer's record of it has
  // nothing left to spare from a sweep (see #promotedSeqs). The seq a page kept of it goes too, since
  // it's of an earlier copy (see PageAnswers.keepLogSeqs).
  static unmarkCarried(type, id) {
    PageAnswers.forgetLogSeq(type, id);

    const key = `${type}${SEPARATOR}${id}`;

    LocalDatabase.#carried.delete(key);
    LocalDatabase.#refilled.delete(key);
    LocalDatabase.#promotedSeqs.delete(key);
  }

  // The whole-pot marker is what makes a carried row's absence mean something: the fill is
  // complete at "all" by definition, so a row still held only because a page carried it is one
  // the server never sent - a grant revoked between that render and this connect leaves exactly
  // that. Dropped here rather than left to be read, which is the discard the resync path makes.
  //
  // Only the first time: a row a page carried since is one the stream has yet to deliver, or to be
  // told about, and a mark told again - a tab of the group posting its state on every join - is no
  // new word about it.
  static markAllSynced() {
    LocalDatabase.#dropTypeFinals();

    if (LocalDatabase.#syncedAll) {
      return;
    }

    LocalDatabase.#syncedAll = true;
    LocalDatabase.#everSyncedAll = true;

    // A row still recorded is one its session will judge, or one of a type sync doesn't send. It
    // stays as the answer filed it. A lazy one stays carried: its batch can be one the session
    // started past, with no fill of the type to have read it, so it is presented to the session.
    for (const key of LocalDatabase.#promotedSeqs.keys()) {
      if (!LocalDatabase.isLazyType(key.slice(0, key.indexOf(SEPARATOR)))) {
        LocalDatabase.#carried.delete(key);
      }
    }

    LocalDatabase.#promotedSeqs = new Map();

    // This marker also ends a catch-up, whose store was never cleared, so a pair naming a swept row
    // can be stored. Only the pair leaves it, as for a row dropped by id (see Deltas.apply).
    //
    // A lazy row is left: the fill never sends a lazy type, so its absence says nothing.
    const swept = LocalDatabase.#sweepCarried(
      (type) => !LocalDatabase.isLazyType(type),
    );

    for (const [type, ids] of swept) {
      LocalDatabase.deleteFactsNaming(type, ids, {writeHolders: false});
    }

    LocalDatabase.#workOutWaiting();
  }

  // A type's marker says the same of that type's rows: the fill sends every row of a type the
  // client may see before it, so a row of the type still held only because a page carried it, or
  // from before a refill, is one the server did not send. Swept here for the same reason, and
  // before anything counts over the type: a count would otherwise include a row deleted while the
  // browser was away.
  //
  // Only for a type marked for the first time, for the same reason the whole pot's is swept once.
  // Never for a lazy type, which the fill never sends.
  //
  // `appliedSeq` is how far this client's batches are in what the fill read of the types, which
  // settles the rows answers filed meanwhile (see #settlePromoted). A row taken away leaves the
  // sets naming it too. Answers the keys of the rows the stream vouched for whose sets lost one,
  // which storing keeps.
  static markTypesSynced(types, appliedSeq = null) {
    const marked = new Set(
      types.filter(
        (type) =>
          !LocalDatabase.#syncedTypes.has(type) &&
          !LocalDatabase.isLazyType(type),
      ),
    );

    for (const type of marked) {
      LocalDatabase.#syncedTypes.add(type);
      LocalDatabase.#everSyncedTypes.add(type);
    }

    LocalDatabase.#settlePromoted(marked, appliedSeq);

    const written = new Set();

    if (LocalDatabase.#syncedAll) {
      return written;
    }

    const swept = LocalDatabase.#sweepCarried(
      (type, id) =>
        marked.has(type) &&
        !LocalDatabase.#promotedSeqs.has(`${type}${SEPARATOR}${id}`),
    );

    for (const [type, ids] of swept) {
      for (const key of LocalDatabase.deleteFactsNaming(type, ids)) {
        written.add(key);
      }
    }

    LocalDatabase.#workOutWaiting();

    return written;
  }

  // The client gives up a place it held. The server hands one out only for a whole pot, so the
  // client has held everything it may see, which keeps a saved number it doesn't hold from being
  // taken over the one it counted (see #everSyncedAll). Only a place over this bundle's own lazy
  // types: over others a type this bundle syncs whole can be partial, so such a place is dropped
  // without saying so (see SyncStream.giveUpPlace).
  static noteHeldPlace() {
    LocalDatabase.#everSyncedAll = true;
  }

  static putRow(type, row) {
    LocalDatabase.#filings += 1;
    LocalDatabase.#forgetLogSeq(type, row.id);

    let table = LocalDatabase.#tables[type];

    if (!table) {
      table = {};
      LocalDatabase.#tables[type] = table;
    }

    table[row.id] = row;
  }

  // What one frame's rows look like on their way to durable storage: a record per row, holding the
  // row exactly as the base holds it - plain values, sort keys, $revisions - with the target ids of
  // its to-many relationships beside it.
  //
  // The facts ride WITH their source row rather than in a place of their own, because that is how
  // they are keyed here: a row leaving takes them with it, and an edge names the row whose
  // relationships changed. So one row is one record, and one change is one write. A to-one is not
  // among them - it lives in the row itself, as a reference field.
  //
  // A key the base no longer holds answers a record with no row, which is what a frame that
  // deleted or unsynced one leaves behind. Deciding what to do about that is the reader's.
  //
  // The numbers a row waits for ride beside it as `waiting`, so the next page load holds them back
  // the way this one does (see `restore`). So does how far the log went when what the row holds was
  // read, as `logSeq`, when it's known (see #logSeqs).
  //
  // A set waiting for the marker of its source type is left out: it can be wrong until then, and the tab
  // can close before. Whoever takes the record works the set out, and the marker has the row stored again
  // (see #workOutWaiting).
  //
  // What each inverse set among the facts reverses here rides beside them as `inverses`, name ->
  // [source type, forward relationship], left out when there is none. A tab of another build can take the
  // record, or a later page load, and an inverse of the same name can reverse something else there (see
  // ownRecords).
  static records(rowKeys) {
    return Array.from(rowKeys, (rowKey) => {
      const separator = rowKey.indexOf(" ");
      const type = rowKey.slice(0, separator);
      const id = rowKey.slice(separator + 1);
      const row = LocalDatabase.baseRow(type, id);

      if (row === null) {
        return {id, row: null, type};
      }

      const facts = LocalDatabase.#toManyFacts(type, id);
      const record = {facts, id, row, type};
      const inverses = LocalDatabase.#factMeanings(type, facts);
      const logSeq = LocalDatabase.logSeq(type, id);
      const waiting = LocalDatabase.waitingNumbers(type, id);

      if (Object.keys(inverses).length > 0) {
        record.inverses = inverses;
      }

      if (logSeq !== null) {
        record.logSeq = logSeq;
      }

      if (waiting !== null) {
        record.waiting = LocalDatabase.#copyEntry(waiting);
      }

      return record;
    });
  }

  // The given records without the inverse sets that can't be read as this build's: one the record says
  // reverses something else than this build's inverse of the name (see Model.isForeignInverse), and one it
  // says nothing of, as in a record of a build from before records said it, when the rows in the set are
  // of a type synced whole. What is left out is then unstated, and worked out from the pairs of the
  // to-many the inverse reverses, once the records are filed (see restore, workOutRecordInverses and
  // workOutHeldRecordInverses). A set of rows of a lazy type, or of one the server doesn't send, would lose
  // members that way, so it's trusted when the record says nothing of it.
  //
  // For every record read, from the store or from another tab, before anything is made of its sets. The
  // given records stay as they are.
  static ownRecords(records) {
    const wholeByType = new Map();

    return records.map((record) => {
      if (record.row === null) {
        return record;
      }

      const {facts, inverses = {}, type} = record;

      if (!wholeByType.has(type)) {
        wholeByType.set(
          type,
          new Set(
            LocalDatabase.#workableInverses(type)
              .filter(({isLazy}) => !isLazy)
              .map(({name}) => name),
          ),
        );
      }

      const dropped = Object.keys(facts).filter((name) => {
        const meaning = Model.own(inverses, name);

        return meaning === undefined
          ? wholeByType.get(type).has(name)
          : Model.isForeignInverse(type, name, meaning);
      });

      return dropped.length === 0
        ? record
        : LocalDatabase.withoutSets(record, new Set(dropped));
    });
  }

  // The rows the STREAM vouched for, each keyed "<type> <id>" the way a frame names one - so the
  // answer is what `records` takes, and a whole database can be written down the way one frame's
  // rows are.
  //
  // A carried row is left out, which is the same rule durable storage already follows a frame at a
  // time: a page's rows are the server's word for one render, every visit carries them again, and
  // a row held only because a page carried it is one a completeness marker may yet take away.
  static vouchedRowKeys() {
    const rowKeys = new Set();

    for (const [type, table] of Object.entries(LocalDatabase.#tables)) {
      for (const id of Object.keys(table)) {
        if (!LocalDatabase.#carried.has(`${type}${SEPARATOR}${id}`)) {
          rowKeys.add(`${type} ${id}`);
        }
      }
    }

    return rowKeys;
  }

  // Hands over what keepApplied kept, as [row key, what its page said] pairs, and forgets it.
  static takeApplied() {
    const applied = Array.from(LocalDatabase.#carriedApplied);

    LocalDatabase.#carriedApplied = new Map();

    return applied;
  }

  // Answers the rows whose inverse sets the last frame moved with a pair of a to-many, keyed as
  // `records` takes them, for the tab storing the frame, and forgets them. The frame needn't name
  // such a row, so they aren't among the rows it wrote, and no pending write lands by them. A row
  // held only as a page carried it isn't stored, and one no longer held is left to whatever took it
  // away.
  static takeMovedInverseKeys() {
    const keys = LocalDatabase.#movedInverseKeys;

    LocalDatabase.#movedInverseKeys = new Set();

    return Array.from(keys).filter((key) => {
      const separator = key.indexOf(" ");
      const type = key.slice(0, separator);
      const id = key.slice(separator + 1);

      return (
        LocalDatabase.baseRow(type, id) !== null &&
        !LocalDatabase.isCarried(type, id)
      );
    });
  }

  // Answers what the last frame took out of stored sets, for the tab storing it, and forgets it
  // (see discardUnstored).
  //
  // A pair back in its set by now stays in the stored one too. An inverse set gets one back from
  // the other end of the pair, which can come after the pair was taken out (see
  // SyncStream.#relink).
  static takeStoredFactRemovals() {
    const removals = LocalDatabase.#storedFactRemovals;

    LocalDatabase.#storedFactRemovals = [];

    return removals
      .map((removal) => {
        const {id, relationship, targetIds, type} = removal;
        const held = LocalDatabase.baseTargetIds(type, relationship, id);

        return Object.assign({}, removal, {
          targetIds: targetIds.filter((targetId) => !held.has(targetId)),
        });
      })
      .filter(({targetIds}) => targetIds.length > 0);
  }

  // The whole current target set for one (source, relationship) - the snapshot statement a row's
  // id list carries, replacing whatever pairs were held before.
  //
  // Given `movesInverses: true`, the inverse sets reversing the relationship gain the source of every
  // pair given and lose the source of each one it no longer has (see addFact). A pair held before is
  // added too, since a page can have filed it, which leaves the inverse sets alone. Not for a row of a
  // page, or one restored under it: its copy and the target row's aren't of one moment, so a pair only
  // one of them has can be the older one's. A tab taking up the store's place can mix such copies too,
  // but the stream then sends it all that came after that place.
  // `startsInverseOf` is for a row the stream told (see #addToInverses).
  static replaceFacts(
    type,
    relationship,
    sourceId,
    targetIds,
    {movesInverses = false, startsInverseOf = null} = {},
  ) {
    if (!LocalDatabase.knowsSet(type, relationship)) {
      return;
    }

    LocalDatabase.#filings += 1;
    LocalDatabase.#forgetLogSeq(type, sourceId);

    delete LocalDatabase.#storedOnlyFacts[type]?.[relationship]?.[sourceId];

    const targets = LocalDatabase.#targetIds(type, relationship, sourceId);

    const inverses = movesInverses
      ? Model.inversesReversing(type, relationship)
      : [];

    // A catch-up hands a row over without its pairs to rows of a lazy type, so a set that names one no
    // longer doesn't say the pair is gone.
    const lost =
      inverses.length > 0 && !LocalDatabase.isLazyType(inverses[0].type)
        ? new Set(targets)
        : new Set();

    targets.clear();

    for (const targetId of targetIds) {
      targets.add(targetId);
      lost.delete(targetId);

      if (inverses.length > 0) {
        LocalDatabase.#addToInverses(
          type,
          relationship,
          sourceId,
          targetId,
          startsInverseOf,
        );
      }
    }

    for (const targetId of lost) {
      LocalDatabase.#deleteFromInverses(type, relationship, sourceId, targetId);
    }
  }

  // Notes the point a page's render read at, as the server sent it: a string of digits, which can
  // be past what a JavaScript Number holds, the digest of the sync tokens it was worked out under,
  // the rebuild seq of the node that rendered it, 0 for a page naming none, and the digest of the
  // rules its rows were judged by. Any other point or digest of the sync tokens, none included,
  // leaves the point unknown until the next restore or reset, and so does a page naming another
  // digest than one noted before it. With the rules the same goes for them alone.
  static noteCarriedPoint(
    point,
    syncTokensDigest,
    rebuildSeq = 0,
    policyDigest = null,
  ) {
    if (LocalDatabase.#carriedPoint === UNKNOWN) {
      return;
    }

    const isFirst = LocalDatabase.#carriedPoint === null;

    if (
      typeof point !== "string" ||
      !/^\d+$/.test(point) ||
      typeof syncTokensDigest !== "string" ||
      (!isFirst && syncTokensDigest !== LocalDatabase.#carriedSyncTokensDigest)
    ) {
      LocalDatabase.#carriedPoint = UNKNOWN;
      return;
    }

    const noted = BigInt(point);

    if (isFirst || noted < LocalDatabase.#carriedPoint) {
      LocalDatabase.#carriedPoint = noted;
      LocalDatabase.#carriedSyncTokensDigest = syncTokensDigest;
    }

    if (isFirst || rebuildSeq < LocalDatabase.#carriedRebuildSeq) {
      LocalDatabase.#carriedRebuildSeq = rebuildSeq;
    }

    if (isFirst) {
      LocalDatabase.#carriedPolicyDigest = policyDigest ?? UNKNOWN;
    } else if (policyDigest !== LocalDatabase.#carriedPolicyDigest) {
      LocalDatabase.#carriedPolicyDigest = UNKNOWN;
    }
  }

  // The number of the last rebuild done by a client standing at the given place, the cursor's
  // seventh field (see Hologram.Sync.Cursor). 0 for a cursor naming none, and for no place.
  static rebuildSeqOf(cursor) {
    const field = String(cursor ?? "").split(".")[6] ?? "";

    return /^\d+$/.test(field) ? Number(field) : 0;
  }

  // Fills the database with what a previous page load left in durable storage, given with the final
  // point and the place written down with it, whether this tab leads from that place (see
  // Tabs.leadsFromStore), the digest of the sync tokens the stored numbers were taken under, and the
  // records of the batches still queued.
  //
  // That digest is adopted before any stored row or point is taken, so the stored numbers are read
  // by the point taken under their own digest, and those of rows a page naming another digest
  // brought go (see adoptSyncTokensDigest).
  //
  // A row only the store holds is filed as stored, also one a page's render left out because it was
  // deleted or changed since. The queries the page answered don't show such a row, since they are
  // answered with the page's own rows until this tab has caught up with the render (see PageAnswers).
  // A query no page answered does, until the stream brings the change.
  //
  // A row held already is one a page carried, and which of the two copies stays depends on what the
  // tab is told after this. A copy is safe to keep when every change it lacks reaches the tab again.
  // The stored record always is: it holds every frame up to the stored place, and what follows comes
  // from the server to a leader, and as frames to a follower. A follower joins before it reads the
  // store, and a frame is posted only once it is stored, so each is in what it read or held for it
  // (see DataLayer.boot). The page's copy can lack changes the store holds, and is safe only when
  // those come again:
  //
  // - a tab that leads from the stored place greets the server from it, and the server reads again
  //   every row that moved after it. Every save numbered at or below the point the page's render
  //   read at had ended when the render read, so the page lacks only changes numbered above the
  //   point. When the stored place isn't past the point, those all moved after the place and come
  //   again.
  // - a tab that follows is told only what the leader hears after it joined, and the store's place
  //   can lag the rows it holds, since a frame can carry a row read later than the place it names.
  //   Nothing has to bring back what the page lacks then. The same goes for a tab handed the lead
  //   while it was starting: it replays what it held first, and greets from where that left it.
  //
  // So a tab that leads from the stored place starts from the stored record of a held row when the
  // store is past the page: the place's seq, which leads the cursor (see Hologram.Sync.Cursor), is
  // above the lowest noted point, or can't be read. Any other tab always does. The record's sets and
  // verdicts go over the page's, and one the record has none of stays as the page filed it, but for
  // the inverse sets worked out from the other side (see below).
  //
  // The record can be older than the page's row too, when the render saw saves the store doesn't
  // hold yet. When its `logSeq` is known and not above the lowest noted point, the page's row has
  // every change the record has, so it stays the way one the store isn't past does, in any tab, with
  // its values, sets and verdicts. What it lacks is numbered above the point, and so above the
  // `logSeq`. A tab that had heard such a change would have stored a higher one or none, so the
  // change is still to come. The exception is a verdict that changed and changed back, or a set
  // member that left and came back, before the session read. The session tells nothing then, so a page
  // rendered in between keeps what it read until the row changes again.
  //
  // That needs the page and the store to be judged by the same rules, the ones the place names (see
  // #isJudgedAsStored). A change of rules is not in the log, so a record judged by newer rules can
  // have a `logSeq` at the page's point, and its verdicts and sets were told already.
  //
  // Otherwise the values the page has newer stay over the stored ones, told by the revision of each
  // (see #mergeStored). A page's row made again since the stored one, by a restore or under the
  // same id, stays the way one the store isn't past does, and in any tab takes neither a stored set
  // nor the stored own flag, which are the earlier row's (see #isMadeAgain). Nothing the
  // server sends has to correct such a set.
  //
  // That needs copies that compare. When there is no stored place, the noted point can't be read,
  // nothing was noted, or the two aren't known to be taken under the same digest of the sync tokens,
  // the record goes in whole - values, numbers and every stored set - and the screen can show older
  // values until the stream or the leader's frames bring the newer ones. The user row a follow files
  // is read outside any render, so the follow notes it as unknown (see DataLayer.followIdentity).
  //
  // So does the record of a row one of the given queued batches moves a counter of, in any tab, also
  // one leading from a store that isn't past the page. The page can have been rendered after the
  // server applied the batch, while its move is still added to whatever is held here, and would
  // count twice over the page's value. A row with no record keeps the page's value, and what the page
  // said of the batches it includes, or the counter's revision, settles whether the move is added
  // (see Batches.landIncluded).
  //
  // The record goes in whole as well when the place's rebuild seq is above the lowest one noted (see
  // rebuildSeqOf), whatever the points say. The page can have been rendered by the code the rebuild
  // repairs, which can have got a row wrong that no change after the place will bring again.
  //
  // A row only such a page holds is swept when its type's marker comes, except one of a lazy type,
  // which the fill never sends. So those are marked refilled, in any tab, also when what the pages
  // noted isn't known and the place names a rebuild.
  //
  // Seqs of different logs have no order, and nothing here says which of the two logs is newer. If
  // it's the store's, the server takes the stored place and sends only what moved after it, so a
  // page's copy would stay as it is. If it's the page's, the server refuses the place and the
  // refill replaces the rows.
  //
  // Otherwise the page's row wins on its values, and a stored set fills only a relationship the
  // page filed none for: a page's row states the target sets of the relationships its query
  // included and stays silent about the rest, and a set nobody has filed is one the stored record
  // may speak for. The page's row then takes no stored number, waiting, shown or in the stored row:
  // its numbers go with its values, and the page carried every number of that version it knew,
  // including the ones its render hid (see carryNumbers). A stored number can be another
  // version's, which filed under the page's would pass comparisons the page's own number fails.
  // Only the stored own flag comes across, which lasts only while a created number the page hid
  // waits above the restored point (see #settleEntry).
  //
  // Either way a held row is unmarked as carried, because holding a stored record for it IS the
  // evidence the stream vouched for it on an earlier load. Left marked, it would be swept the
  // moment the server declares the pot complete - and a resuming client is told only what changed
  // while it was away, so nothing would resend it.
  //
  // A stored row can hold a number the stored point doesn't reach, which goes back beside it (see
  // #holdStoredAbove). The noted point is used up: the rows filed from here on aren't judged by it.
  //
  // A row that is the stored record whole keeps the record's `logSeq`. One holding anything of a
  // page's gets the higher of the record's and the page's, which covers what both read, and none when
  // either isn't known or the copies don't compare (see #logSeqs).
  //
  // A set of an inverse that neither the record nor a page's row states is worked out from the other
  // side (see #workOutInverses): another build's bundle of the same model can have written the store,
  // naming the inverse another way or reversing something else by it (see ownRecords, which the given
  // records have been through), or the set can have waited for a marker (see records). So is one a
  // page's row states when the stored row goes over it, but for a set of rows of a lazy type, which a
  // record of this build can lack too. The store can hold a part of the rows such a set is worked out
  // from, as after a deploy that started to sync their type, so the page's set stays until the marker
  // of that type.
  static restore(
    records,
    finalSeq = null,
    cursor = null,
    leadsFromStore = false,
    syncTokensDigest = null,
    queued = [],
  ) {
    const comparable = LocalDatabase.#isStoreComparable(
      cursor,
      syncTokensDigest,
    );
    const ahead =
      !leadsFromStore || !comparable || LocalDatabase.#isStoreAhead(cursor);
    const moved = LocalDatabase.#movedRowKeys(queued);
    const rebuiltSince = LocalDatabase.#isRebuiltSincePages(cursor);
    const point = LocalDatabase.#carriedPoint;
    const judgedAsStored = LocalDatabase.#isJudgedAsStored(cursor);

    LocalDatabase.#carriedPoint = null;
    LocalDatabase.#carriedPolicyDigest = null;
    LocalDatabase.#carriedRebuildSeq = null;
    LocalDatabase.#carriedSyncTokensDigest = null;
    LocalDatabase.adoptSyncTokensDigest(syncTokensDigest);
    LocalDatabase.raiseFinal(finalSeq);

    // The rows of a page a stored one goes over, each keyed "<type> <id>".
    const replaced = new Set();

    for (const record of records) {
      // A snapshot of a gone row is never written down, and the shape allows one, so it is passed
      // over rather than filed as a row with nothing in it.
      if (record.row === null) {
        continue;
      }

      const {facts, id, logSeq = null, row, type} = record;

      const held = LocalDatabase.baseRow(type, id) !== null;

      // Read before the row is written, which forgets it.
      const pageLogSeq = LocalDatabase.logSeq(type, id);

      const isMoved = moved.has(`${type} ${id}`);
      const merges = comparable && !isMoved;

      const madeAgain =
        held && merges && LocalDatabase.#isMadeAgain(type, row, record.waiting);

      // What covers the row when it ends up with something of both copies.
      const mixedLogSeq = merges
        ? LocalDatabase.higherLogSeq(logSeq, pageLogSeq)
        : null;

      // Whether the page's render read everything the record holds, under the same rules. The point is
      // a BigInt when the copies compare.
      const isReadBefore =
        merges && judgedAsStored && logSeq !== null && BigInt(logSeq) <= point;

      // Whether the row ends up as the record has it, with nothing of another copy.
      let isWhole = !held;

      if (held && (ahead || isMoved) && !madeAgain && !isReadBefore) {
        if (merges) {
          isWhole = LocalDatabase.#mergeStored(type, row, record.waiting);
        } else {
          LocalDatabase.putStored(type, row, record.waiting);
          isWhole = true;
        }

        LocalDatabase.forgetPageCopy(type, id);
        LocalDatabase.unmarkCarried(type, id);
        replaced.add(`${type} ${id}`);

        for (const [relationship, targetIds] of Object.entries(facts)) {
          LocalDatabase.replaceFacts(type, relationship, id, targetIds);
        }

        LocalDatabase.noteFiledLogSeq(
          type,
          id,
          isWhole ? logSeq : mixedLogSeq,
          facts,
          mixedLogSeq,
        );

        continue;
      }

      if (held) {
        LocalDatabase.unmarkCarried(type, id);

        if (!madeAgain) {
          LocalDatabase.#takeOwn(type, id, record.waiting);
        }
      } else {
        LocalDatabase.putRow(type, row);
        LocalDatabase.#takeWaiting(type, id, record.waiting);
        LocalDatabase.#holdStoredAbove(type, id);
      }

      for (const [relationship, targetIds] of Object.entries(facts)) {
        if (!madeAgain && !LocalDatabase.hasFacts(type, relationship, id)) {
          LocalDatabase.replaceFacts(type, relationship, id, targetIds);
        } else {
          LocalDatabase.#noteStoredOnly(type, relationship, id, targetIds);
          isWhole = false;
        }
      }

      LocalDatabase.noteFiledLogSeq(
        type,
        id,
        isWhole ? logSeq : mixedLogSeq,
        facts,
        mixedLogSeq,
      );
    }

    const unstated = LocalDatabase.#unstatedOf(
      records,
      (type, {name}, id) => !LocalDatabase.hasFacts(type, name, id),
    );

    const overPages = LocalDatabase.#unstatedOf(
      records,
      (type, {isLazy, name}, id) =>
        !isLazy &&
        replaced.has(`${type} ${id}`) &&
        LocalDatabase.hasFacts(type, name, id),
    );

    for (const {ids, name, type} of overPages.values()) {
      LocalDatabase.#noteUntilSynced(unstated, type, name, ids);
    }

    LocalDatabase.#workOutInverses(unstated);

    if (rebuiltSince) {
      LocalDatabase.markCarriedRefilled();
    }

    LocalDatabase.#fileFinal();
  }

  // The given store records without the rows of the given types and the pairs naming them, which
  // is what a page load leaves of the rows a type stored before the bundle declared it lazy (see
  // Durability.restore): the fill no longer sends the type, so nothing would ever sweep them, nor
  // the pairs, which the fill no longer keeps current either. Answers the records kept, the
  // [type, id] of each one taken away, and the kept records that lost a pair, to store again.
  static withoutStoredTypes(records, types) {
    if (types.size === 0) {
      return {kept: records, removed: [], rewritten: []};
    }

    const naming = new Map();

    for (const type of types) {
      for (const [holderType, names] of LocalDatabase.#setsNaming(type)) {
        if (!naming.has(holderType)) {
          naming.set(holderType, new Set());
        }

        for (const name of names) {
          naming.get(holderType).add(name);
        }
      }
    }

    const kept = [];
    const removed = [];
    const rewritten = [];

    for (const record of records) {
      if (types.has(record.type)) {
        removed.push([record.type, record.id]);

        continue;
      }

      const names = naming.get(record.type);
      const facts = record.facts ?? {};

      if (
        names === undefined ||
        !Object.keys(facts).some((name) => names.has(name))
      ) {
        kept.push(record);

        continue;
      }

      const copy = LocalDatabase.withoutSets(record, names);

      kept.push(copy);
      rewritten.push(copy);
    }

    return {kept, removed, rewritten};
  }

  // A copy of the given record without the sets of the given names, nor what they reverse.
  static withoutSets(record, names) {
    const without = (object) =>
      Object.fromEntries(
        Object.entries(object).filter(([name]) => !names.has(name)),
      );

    const copy = Object.assign({}, record, {facts: without(record.facts)});

    if (record.inverses !== undefined) {
      copy.inverses = without(record.inverses);
    }

    return copy;
  }

  // Files a row the store holds as the store holds it, over anything held under its id, with the
  // numbers the store says it waits for - what a tab taking up the store's place does with each of
  // its rows (see Tabs.#takeStore), after `takeStoredFinal`, and `restore` with each one that goes
  // over a held row (see #mergeStored for one the page has newer values of), after `raiseFinal`. A
  // number this tab's page showed stays when the store's version has it too, in the row or waiting:
  // it is final on the server, so a list keeps ordering the row by it. Any other is another
  // version's, and goes. They are the ones held beside the row now, and the given ones, which
  // `shownNumbers` took before the row was dropped. The numbers the page's render hid go with the
  // page's row, since they are its version's, and the store's row brings its own. A number the
  // store's point doesn't reach goes back beside the row, as `restore` does with it. The caller notes
  // the record's `logSeq` once it has filed the record's sets too (see noteFiledLogSeq).
  static putStored(type, row, waiting, shown = {}) {
    LocalDatabase.forgetPageCopy(type, row.id);

    const kept = Object.entries(
      Object.assign({}, LocalDatabase.#waiting[type]?.[row.id]?.shown),
    )
      .concat(Object.entries(shown))
      .filter(([field, number]) =>
        [row[field], waiting?.numbers?.[field]].some((own) =>
          LocalDatabase.#sameNumber(own, number),
        ),
      );

    LocalDatabase.putRow(type, row);

    delete LocalDatabase.#waiting[type]?.[row.id];

    for (const [field, number] of kept) {
      LocalDatabase.#show(type, row.id, field, number);
    }

    LocalDatabase.#takeWaiting(type, row.id, waiting);
    LocalDatabase.#holdStoredAbove(type, row.id);

    // Only this row's numbers can have changed, and a take-up puts every stored row this way, so
    // settling the whole waiting list here would cost rows times entries.
    const entry = LocalDatabase.#waiting[type]?.[row.id];

    if (entry !== undefined) {
      LocalDatabase.#fileEntry(type, row.id, entry);
    }
  }

  // The numbers a page showed for each row, keyed "<type> <id>" as vouchedRowKeys are, for a tab
  // about to drop the rows it holds and take up the store's (see putStored).
  static shownNumbers() {
    const shown = new Map();

    for (const [type, entries] of Object.entries(LocalDatabase.#waiting)) {
      for (const [id, entry] of Object.entries(entries)) {
        if (entry.shown !== undefined) {
          shown.set(`${type} ${id}`, Object.assign({}, entry.shown));
        }
      }
    }

    return shown;
  }

  // Takes up the final point the store holds, in place of the one held: the rows held from now on
  // are the store's, and its point is the one written down with them. Its digest of the sync tokens
  // is adopted before this, when the store names one (see Tabs.#takeStore). A row only a page
  // carried stays, and a number of its filed under a higher point than the store's moves back
  // beside it as shown, so a number in a row is still final by that point. It is one the row held
  // itself, so it is no newer than the row's values, and it goes again when a stored row without it
  // replaces the row (see putStored).
  static takeStoredFinal(finalSeq) {
    LocalDatabase.#finalSeq = finalSeq ?? null;
    LocalDatabase.#dropTypeFinals();

    for (const [type, id] of LocalDatabase.carriedEntries()) {
      const held = LocalDatabase.baseRow(type, id);

      if (held === null) {
        continue;
      }

      const above = SEQUENCE_FIELDS.filter(
        (field) =>
          (held[field] ?? null) !== null &&
          !LocalDatabase.isFinal(type, held[field]),
      );

      if (above.length === 0) {
        continue;
      }

      const row = Object.assign({}, held);

      for (const field of above) {
        LocalDatabase.#show(type, id, field, held[field]);
        row[field] = null;
      }

      LocalDatabase.putRow(type, row);
    }

    // A number the page showed can be final under the store's point: the stored rows put after
    // this settle only themselves (see putStored).
    LocalDatabase.#fileFinal();
  }

  // Works out the sets of the given inverses, each as `{name, type}`, for every held row: the ones new
  // rules brought (see Model.replaceRules), which nothing filed a set under before. They aren't
  // stored, since the next frame starts by dropping what was noted to be, and the next page load's
  // `restore` works them out again.
  static workOutAddedInverses(inverses) {
    const unstated = new Map();

    for (const {name, type} of inverses) {
      if (
        LocalDatabase.#workableInverses(type).some(
          (inverse) => inverse.name === name,
        )
      ) {
        LocalDatabase.#noteUnstated(
          unstated,
          type,
          name,
          Object.keys(LocalDatabase.baseTable(type)),
        );
      }
    }

    LocalDatabase.#workOutInverses(unstated);
  }

  // Works out the sets a page stated under the rows it just filed, keyed "<type> <id>", but which reverse
  // something else here, given as type -> names (see Model.foreignInverses). Only one whose source type
  // is synced, since what is held of any other type can be a part of the set, which would then pass for
  // the whole one, in `restore` and in a tab handed the row. What the stream tells of the row later
  // fills such a set (see workOutPutInverses and addFact).
  static workOutPageInverses(rowKeys, foreignInverses) {
    const unstated = new Map();

    for (const [type, names] of foreignInverses) {
      const prefix = `${type} `;

      const ids = Array.from(rowKeys)
        .filter((key) => key.startsWith(prefix))
        .map((key) => key.slice(prefix.length));

      for (const {name, sourceType} of LocalDatabase.#workableInverses(type)) {
        if (names.has(name) && LocalDatabase.isTypeSynced(sourceType)) {
          LocalDatabase.#noteUnstated(unstated, type, name, ids);
        }
      }
    }

    LocalDatabase.#workOutInverses(unstated);
  }

  // Works out the sets the rows the stream just put, given as type -> rows, don't state, which a server
  // of another build names another way (see addFact). Until the marker of an inverse's source type the
  // rows held of it can be a part of them, so the set stays as it was and the marker works it out.
  //
  // Not a set of rows of a lazy type: a fill leaves it out under any name, so its absence says nothing
  // of another build. Its pairs start it instead (see #addToInverses), and it only loses the members
  // put with the row that don't name it (see #dropUnnamedSources).
  static workOutPutInverses(rowsByType) {
    const unstated = new Map();

    for (const [type, rows] of Object.entries(rowsByType)) {
      for (const inverse of LocalDatabase.#workableInverses(type)) {
        if (inverse.isLazy) {
          LocalDatabase.#dropUnnamedSources(
            type,
            inverse,
            rows,
            rowsByType[inverse.sourceType] ?? [],
          );

          continue;
        }

        const waiting = LocalDatabase.#unstatedInverses.get(
          `${type} ${inverse.name}`,
        );

        // A set put before without being stated can be stated by now, as by a node of this build.
        for (const {id} of rows) {
          waiting?.ids.delete(id);
        }

        LocalDatabase.#noteUntilSynced(
          unstated,
          type,
          inverse.name,
          rows
            .filter((row) => !Object.hasOwn(row, inverse.name))
            .map(({id}) => id),
        );
      }
    }

    LocalDatabase.#workOutInverses(unstated);
  }

  // Works out the sets under the given rows, as type -> ids, once the session confirmed them, the filed
  // ones too. It tells such a row's sets alone, so one a server of another build names another way is
  // lost, and a page can have filed a member no pair names. The session confirms rows only past the
  // marker of the whole pot, but a tab that follows can hear them before it learns what is complete
  // (see Tabs.ready), so there a set waits for its source type like one of a put row.
  //
  // Not a set of rows of a lazy type, which the links told with the rows start.
  static workOutConfirmedInverses(idsByType) {
    const unstated = new Map();

    for (const [type, ids] of Object.entries(idsByType)) {
      for (const inverse of LocalDatabase.#workableInverses(type)) {
        if (inverse.isLazy) {
          continue;
        }

        LocalDatabase.#noteUntilSynced(unstated, type, inverse.name, ids);
      }
    }

    LocalDatabase.#workOutInverses(unstated);
  }

  // Works out the sets the records of confirmed rows don't state, once all of them are filed (see
  // workOutRecordInverses). A tab that follows can hear them before it learns what is complete, so a set
  // of an eager source type a page filed waits for that type, like one of a confirmed row. The
  // records can be of rows no confirmation names, so the wait is noted here.
  static workOutHeldRecordInverses(records) {
    const awaitsSource = (type, {isLazy, name}, id) =>
      !isLazy && LocalDatabase.hasFacts(type, name, id);

    const unstated = LocalDatabase.#unstatedOf(
      records,
      (type, inverse, id) => !awaitsSource(type, inverse, id),
    );

    const filed = LocalDatabase.#unstatedOf(records, awaitsSource);

    for (const {ids, name, type} of filed.values()) {
      LocalDatabase.#noteUntilSynced(unstated, type, name, ids);
    }

    LocalDatabase.#workOutInverses(unstated);
  }

  // Works out the sets the given records don't state, once all of them are filed: a tab of another
  // build that wrote them can name an inverse another way, and one of this build leaves out a set
  // waiting for a marker (see records).
  static workOutRecordInverses(records) {
    LocalDatabase.#workOutInverses(LocalDatabase.#unstatedOf(records));
  }

  // The overlay is deliberately NOT reset here. This runs on a resync, which replaces what the
  // SERVER said - and what this client has written and not yet sent is not the server's to take
  // away. Overlay.reset() exists for the callers that do mean it. Only what it noted of the rows'
  // copies goes with them (see forgetPageCopy).
  static reset() {
    Overlay.forgetAllIncluded();
    PageAnswers.reset();

    LocalDatabase.dropCounts();
    LocalDatabase.syncCountsPeriod = null;
    LocalDatabase.#everSyncedAll = false;
    LocalDatabase.#everSyncedTypes = new Set();
    LocalDatabase.#answeredRows = new Set();
    LocalDatabase.#carried = new Set();
    LocalDatabase.#carriedApplied = new Map();
    LocalDatabase.#answers = new Map();
    LocalDatabase.#carriedPoint = null;
    LocalDatabase.#carriedPolicyDigest = null;
    LocalDatabase.#carriedRebuildSeq = null;
    LocalDatabase.#carriedSyncTokensDigest = null;
    LocalDatabase.#facts = {};
    LocalDatabase.#finalSeq = null;
    LocalDatabase.#liveCounts = new Map();
    LocalDatabase.#logSeqs = {};
    LocalDatabase.#movedInverseKeys = new Set();
    LocalDatabase.#promotedSeqs = new Map();
    LocalDatabase.#queries = new Map();
    LocalDatabase.#refilled = new Set();
    LocalDatabase.#removals += 1;
    LocalDatabase.#restoredAnswers = null;
    LocalDatabase.#storedFactRemovals = [];
    LocalDatabase.#storedOnlyFacts = {};
    LocalDatabase.#syncTokensDigest = null;
    LocalDatabase.#syncedAll = false;
    LocalDatabase.#syncedTypes = new Set();
    LocalDatabase.#tables = {};
    LocalDatabase.#typeFinalSeqs = {};
    LocalDatabase.#unstatedInverses = new Map();
    LocalDatabase.#waiting = {};
  }

  // Adds the source of a pair of a to-many to the inverse sets reversing it under the target, where
  // they are filed. A target whose set changed forgets its log seq, since nothing says the seq covers
  // the pair, and one whose set has the source already keeps it. A changed one is noted to be
  // stored too (see takeMovedInverseKeys), and so is one an answer changed: the answer can have
  // moved the set before the frame telling the pair, which then finds nothing left to move.
  //
  // A set not filed is started only for a source of a lazy type, whose rows come with links rather
  // than in the target's set, so nothing else would start it. `startsInverseOf` says whether the set
  // of the target of the given type and id may be, and null starts none, as for a pair the stream
  // didn't tell.
  static #addToInverses(
    type,
    relationship,
    sourceId,
    targetId,
    startsInverseOf,
  ) {
    for (const inverse of Model.inversesReversing(type, relationship)) {
      const isFiled = LocalDatabase.hasFacts(
        inverse.type,
        inverse.name,
        targetId,
      );

      const isStarted =
        !isFiled &&
        startsInverseOf !== null &&
        LocalDatabase.isLazyType(type) &&
        startsInverseOf(inverse.type, targetId);

      if (!isFiled && !isStarted) {
        continue;
      }

      const sources = LocalDatabase.#targetIds(
        inverse.type,
        inverse.name,
        targetId,
      );

      if (!sources.has(sourceId)) {
        LocalDatabase.#forgetLogSeq(inverse.type, targetId);
        LocalDatabase.#movedInverseKeys.add(`${inverse.type} ${targetId}`);
        PageAnswers.forgetUnchanged(inverse.type, targetId);
        sources.add(sourceId);
      } else if (LocalDatabase.#isAnswered(inverse.type, targetId)) {
        LocalDatabase.#movedInverseKeys.add(`${inverse.type} ${targetId}`);
      }
    }
  }

  // Takes the source of a pair of a to-many out of the inverse sets reversing it under the target (see
  // #addToInverses).
  static #deleteFromInverses(type, relationship, sourceId, targetId) {
    for (const inverse of Model.inversesReversing(type, relationship)) {
      const sources =
        LocalDatabase.#facts[inverse.type]?.[inverse.name]?.[targetId];

      if (sources?.delete(sourceId)) {
        LocalDatabase.#forgetLogSeq(inverse.type, targetId);
        LocalDatabase.#movedInverseKeys.add(`${inverse.type} ${targetId}`);
        PageAnswers.forgetUnchanged(inverse.type, targetId);
      } else if (
        sources !== undefined &&
        LocalDatabase.#isAnswered(inverse.type, targetId)
      ) {
        LocalDatabase.#movedInverseKeys.add(`${inverse.type} ${targetId}`);
      }
    }
  }

  // Takes out of the given inverse's set, one of rows of a lazy type, under each of the given rows that
  // doesn't state it, the given sources whose to-many doesn't name the row. The rows and the sources are
  // the ones one frame put. The server tells no pair between two rows it puts, since their sets say it:
  // a source's set leaves out only rows this client isn't known to hold, and a row put with it is known
  // to be held. A source put without its to-many says nothing, so it stays.
  //
  // Unless one frame puts both rows, a member whose pair is gone stays until its row is presented to the
  // session again (see SyncStream.#relink).
  static #dropUnnamedSources(type, {forward, name, sourceType}, rows, sources) {
    const statingIds = sources
      .filter((source) => Object.hasOwn(source, forward))
      .map(({id}) => id);

    if (statingIds.length === 0) {
      return;
    }

    for (const row of rows) {
      const held = LocalDatabase.#facts[type]?.[name]?.[row.id];

      if (held === undefined || Object.hasOwn(row, name)) {
        continue;
      }

      const lost = statingIds.filter(
        (id) =>
          held.has(id) &&
          !LocalDatabase.baseTargetIds(sourceType, forward, id).has(row.id),
      );

      if (lost.length === 0) {
        continue;
      }

      for (const id of lost) {
        held.delete(id);
      }

      LocalDatabase.#removals += 1;
      LocalDatabase.#forgetLogSeq(type, row.id);
      LocalDatabase.#movedInverseKeys.add(`${type} ${row.id}`);
    }
  }

  // Adds the given rows to the ones the given inverse's set isn't stated for, in the form
  // #workOutInverses takes.
  static #noteUnstated(unstated, type, name, ids) {
    if (ids.length === 0) {
      return;
    }

    const key = `${type} ${name}`;
    let noted = unstated.get(key);

    if (noted === undefined) {
      noted = {ids: new Set(), name, type};
      unstated.set(key, noted);
    }

    for (const id of ids) {
      noted.ids.add(id);
    }
  }

  // Notes the given sets as unstated in the given map, or as waiting for the marker of their source
  // type until it is synced (see #workOutWaiting).
  static #noteUntilSynced(unstated, type, name, ids) {
    const sourceType = Model.inverses(type)[name].type;

    LocalDatabase.#noteUnstated(
      LocalDatabase.isTypeSynced(sourceType)
        ? unstated
        : LocalDatabase.#unstatedInverses,
      type,
      name,
      ids,
    );
  }

  // The sets the given records don't state, in the form #workOutInverses takes, less the ones the given
  // test turns down.
  static #unstatedOf(records, picks = () => true) {
    const inversesByType = new Map();
    const unstated = new Map();

    for (const {facts, id, row, type} of records) {
      if (row === null) {
        continue;
      }

      if (!inversesByType.has(type)) {
        inversesByType.set(type, LocalDatabase.#workableInverses(type));
      }

      for (const inverse of inversesByType.get(type)) {
        if (!Object.hasOwn(facts, inverse.name) && picks(type, inverse, id)) {
          LocalDatabase.#noteUnstated(unstated, type, inverse.name, [id]);
        }
      }
    }

    return unstated;
  }

  // The inverses of a to-many the given type has whose sets can be worked out from the other side, each
  // with its name, the to-many it reverses, the type of the rows in the set and whether that one is
  // lazy. Not one over a type the server doesn't send: it states no such set, and what is held of the
  // type says nothing of the whole.
  static #workableInverses(type) {
    if (!Model.isEntityType(type)) {
      return [];
    }

    const served = globalThis.Hologram.sync?.syncedTypes;

    return Object.entries(Model.inverses(type))
      .filter(([_name, inverse]) => !inverse.reference)
      .map(([name, inverse]) => ({
        forward: inverse.forward,
        isLazy: LocalDatabase.isLazyType(inverse.type),
        name,
        sourceType: inverse.type,
      }))
      .filter(
        ({isLazy, sourceType}) =>
          isLazy || !Array.isArray(served) || served.includes(sourceType),
      );
  }

  // Works out the sets of the given inverses under the given rows, as "<type> <name>" -> {ids, name,
  // type}, from the to-many each reverses, in one walk over the held rows of each source type. The
  // to-many's name is in the model digest, so every build files its pairs under it (see addFact).
  //
  // Only a part of a lazy type is held, and the to-many of a held row can be partly known: an answer
  // starts it from one pair, and the server leaves out the targets this client doesn't hold. So a source
  // that doesn't name the row proves nothing, and the set of such a type only gains members here (see
  // #dropUnnamedSources for the ones it loses).
  static #workOutInverses(unstated) {
    const setsBySource = new Map();

    for (const {ids, name, type} of unstated.values()) {
      const {forward, type: sourceType} = Model.inverses(type)[name];

      const held = Array.from(ids).filter(
        (id) => LocalDatabase.baseRow(type, id) !== null,
      );

      if (held.length === 0) {
        continue;
      }

      if (!setsBySource.has(sourceType)) {
        setsBySource.set(sourceType, []);
      }

      setsBySource.get(sourceType).push({
        forward,
        name,
        sourcesById: new Map(held.map((id) => [id, new Set()])),
        type,
      });
    }

    for (const [sourceType, sets] of setsBySource) {
      for (const sourceId of Object.keys(LocalDatabase.baseTable(sourceType))) {
        for (const {forward, sourcesById} of sets) {
          for (const targetId of LocalDatabase.baseTargetIds(
            sourceType,
            forward,
            sourceId,
          )) {
            sourcesById.get(targetId)?.add(sourceId);
          }
        }
      }

      for (const {name, sourcesById, type} of sets) {
        for (const [id, sources] of sourcesById) {
          LocalDatabase.#replaceInverse(type, name, id, sources, sourceType);
        }
      }
    }
  }

  // Works out the sets waiting for the marker of their source type (see workOutPutInverses), for the
  // types marked by now. Their rows are noted to be stored, also when the set turned out as it was, since
  // the records stored meanwhile lack it (see records).
  static #workOutWaiting() {
    const due = new Map();

    for (const [key, unstated] of LocalDatabase.#unstatedInverses) {
      const sourceType = Model.inverses(unstated.type)[unstated.name].type;

      if (LocalDatabase.isTypeSynced(sourceType)) {
        due.set(key, unstated);
        LocalDatabase.#unstatedInverses.delete(key);
      }
    }

    LocalDatabase.#workOutInverses(due);

    for (const {ids, type} of due.values()) {
      for (const id of ids) {
        LocalDatabase.#movedInverseKeys.add(`${type} ${id}`);
      }
    }
  }

  // Makes the given sources the whole set of the given inverse under the given row. A member the set
  // had besides them goes, since a page can have filed it without its pair, but for one of a lazy type
  // (see #workOutInverses). A row whose set changed forgets its log seq and is noted to be stored, as
  // when a pair moves the set (see #addToInverses). One an answer changed needs no note: the rows a
  // frame puts or confirms are stored anyway, and the marker notes the ones that waited for it (see
  // #workOutWaiting).
  //
  // An empty set of an eager type is filed too, since only a filed one gains the pairs told later. It
  // holds nothing the row's seq doesn't cover. One of a lazy type is left to the first of its pairs.
  static #replaceInverse(type, name, id, sources, sourceType) {
    const isFiled = LocalDatabase.hasFacts(type, name, id);
    const isLazy = LocalDatabase.isLazyType(sourceType);

    if (!isFiled && sources.size === 0 && isLazy) {
      return;
    }

    const held = LocalDatabase.#targetIds(type, name, id);
    const added = Array.from(sources).filter((source) => !held.has(source));

    const lost = isLazy
      ? []
      : Array.from(held).filter((source) => !sources.has(source));

    delete LocalDatabase.#storedOnlyFacts[type]?.[name]?.[id];

    for (const source of added) {
      held.add(source);
    }

    for (const source of lost) {
      held.delete(source);
    }

    if (added.length > 0) {
      LocalDatabase.#filings += 1;
    }

    if (lost.length > 0) {
      LocalDatabase.#removals += 1;
    }

    if (added.length > 0 || lost.length > 0) {
      LocalDatabase.#forgetLogSeq(type, id);
      LocalDatabase.#movedInverseKeys.add(`${type} ${id}`);
      PageAnswers.forgetUnchanged(type, id);
    }
  }

  // About how much text the given last ready answer takes in a page snapshot: its slot, its key, its
  // term, which spells about as long as the key, its ids and the values stated with them.
  static #answerLength(slot, {key, rootIds = [], values = {}}) {
    return rootIds.reduce(
      (length, id) => length + String(id).length,
      slot.length + key.length * 2 + JSON.stringify(values).length,
    );
  }

  // Whether the given stored place, taken under the given digest of the sync tokens, compares with
  // the point the held rows were rendered at, and so the stored rows with the held ones: both known,
  // both were taken under one digest, and the place's rebuild seq isn't above the one the rows were
  // rendered under. A store naming no digest matches none. The place's seq isn't asked here, since
  // the rows compare by their own numbers (see #mergeStored).
  static #isStoreComparable(cursor, syncTokensDigest) {
    return (
      typeof LocalDatabase.#carriedPoint === "bigint" &&
      typeof cursor === "string" &&
      syncTokensDigest === LocalDatabase.#carriedSyncTokensDigest &&
      !LocalDatabase.#isRebuiltSincePages(cursor)
    );
  }

  // Whether the given stored place, one that compares with the point the held rows were rendered at
  // (see #isStoreComparable), can be past it, which it is unless its seq is at or below the point. A
  // seq that isn't all digits, an empty one included, reads as unknown rather than as a number.
  static #isStoreAhead(cursor) {
    const seq = cursor.split(".", 1)[0];

    return !/^\d+$/.test(seq) || BigInt(seq) > LocalDatabase.#carriedPoint;
  }

  // Whether the rows of the noted pages were judged by the rules the given stored place names, the
  // cursor's fifth field (see Hologram.Sync.Cursor). A store is cleared before a refill under other
  // rules, and names no place until the refill ends, so what the server told of its rows was judged by
  // the rules it names. A page's row judged by other rules can be among them, kept in a tab leading
  // from the store and stored by a later frame. So a stored set or verdict can still go over a page's
  // judged by the rules named, when the stored row was read after the page.
  static #isJudgedAsStored(cursor) {
    return (
      typeof cursor === "string" &&
      cursor.split(".")[4] === LocalDatabase.#carriedPolicyDigest
    );
  }

  // Whether a client standing at the given place did a rebuild since the oldest of the held pages was
  // rendered, as far as it's known. A rebuild seq is noted only beside a point that reads, so with
  // the point unknown the pages can be of any rebuild.
  static #isRebuiltSincePages(cursor) {
    const seq = LocalDatabase.rebuildSeqOf(cursor);

    return (
      seq > 0 &&
      (typeof LocalDatabase.#carriedPoint !== "bigint" ||
        seq > LocalDatabase.#carriedRebuildSeq)
    );
  }

  static #copyEntry(entry) {
    const copy = {numbers: Object.assign({}, entry.numbers), own: entry.own};

    if (entry.shown !== undefined) {
      copy.shown = Object.assign({}, entry.shown);
    }

    return copy;
  }

  // Whether the server had applied the given batch when it had applied this client's own batches up to
  // the given number. A batch with no number has not been sent.
  static #covers(appliedSeq, batch) {
    return (
      Number.isInteger(appliedSeq) &&
      batch.seq !== null &&
      batch.seq <= appliedSeq
    );
  }

  // Whether what the given batch wrote can show: it is pending, or confirmed and in the base rows.
  static #stands(batch) {
    return batch.promoted || Overlay.holds(batch);
  }

  // The given batches without the ones the given number covers and the ones whose writes don't show.
  static #uncovered(batches, appliedSeq) {
    return new Set(
      [...batches].filter(
        (batch) =>
          LocalDatabase.#stands(batch) &&
          !LocalDatabase.#covers(appliedSeq, batch),
      ),
    );
  }

  // The given own rows (see #queries) without the batches the given number covers and the ones whose
  // writes don't show, and without the rows left with none.
  static #uncoveredOwn(own, appliedSeq) {
    const left = new Map();

    for (const [id, batches] of own) {
      const uncovered = LocalDatabase.#uncovered(batches, appliedSeq);

      if (uncovered.size > 0) {
        left.set(id, uncovered);
      }
    }

    return left;
  }

  // The points a fill's markers gave their types go once the fill is over, or another starts: the
  // marker ending it makes its point everyone's, and a fill begun again says nothing of a type until
  // its own marker.
  static #dropTypeFinals() {
    LocalDatabase.#typeFinalSeqs = {};
  }

  // The numbers waiting beside the rows go, and the ones a page showed stay.
  static #dropHidden() {
    for (const [type, entries] of Object.entries(LocalDatabase.#waiting)) {
      for (const [id, entry] of Object.entries(entries)) {
        entry.numbers = {};

        LocalDatabase.#settleEntry(type, id);
      }
    }
  }

  static #dropCountable() {
    for (const key of Object.keys(LocalDatabase.syncCounts)) {
      if (LocalDatabase.countsLocally(key)) {
        LocalDatabase.#forgetCount(key);
      }
    }
  }

  // Deleted first, so that a number filed again counts as the newest.
  static #fileCount(key, count, types) {
    LocalDatabase.#forgetCount(key);

    if (LocalDatabase.#isCountable(types)) {
      return;
    }

    LocalDatabase.syncCounts[key] = count;

    if (types !== undefined) {
      LocalDatabase.syncCountTypes[key] = types;
    }
  }

  static #forgetCount(key) {
    delete LocalDatabase.syncCounts[key];
    delete LocalDatabase.syncCountTypes[key];
  }

  static #forgetLogSeq(type, id) {
    delete LocalDatabase.#logSeqs[type]?.[id];
  }

  // Whether an answer to one of this client's own batches can have changed the row since its seq
  // was last noted (see #answeredRows).
  static #isAnswered(type, id) {
    return LocalDatabase.#answeredRows.has(`${type}${SEPARATOR}${id}`);
  }

  // A count reading a lazy type is never countable: the client holds only part of the type.
  static #isCountable(types) {
    return (
      !LocalDatabase.#readsLazyType(types) &&
      (LocalDatabase.#syncedAll ||
        (types !== undefined &&
          types.every((type) => LocalDatabase.#syncedTypes.has(type))))
    );
  }

  static #lazyTypes() {
    const list = globalThis.Hologram.sync?.lazyTypes ?? null;

    if (LocalDatabase.#lazy.list !== list) {
      LocalDatabase.#lazy = {list, set: new Set(list ?? [])};
    }

    return LocalDatabase.#lazy.set;
  }

  // A count with no types, which a snapshot of an earlier build can hold, may read one.
  static #readsLazyType(types) {
    if (types === undefined || types === null) {
      return LocalDatabase.hasLazyTypes();
    }

    return types.some((type) => LocalDatabase.isLazyType(type));
  }

  // The numbers of the lazy count query under the given key, its live one and the ones pages carried,
  // which answer in its place. They are spelled after the module and the field (see
  // DataLayer.#carriedCount).
  static #dropCounts(key) {
    LocalDatabase.#liveCounts.delete(key);

    for (const carriedKey of Object.keys(LocalDatabase.syncCounts)) {
      if (carriedKey.endsWith(`/${key}`)) {
        LocalDatabase.#forgetCount(carriedKey);
      }
    }
  }

  // Oldest first, which is the order the keys are in. The kept ones were filed last, so the walk
  // ends at the first of them.
  static #trimCounts(kept) {
    const keys = Object.keys(LocalDatabase.syncCounts);

    let excess = keys.length - CARRIED_COUNTS_LIMIT;
    let length = keys.reduce((sum, key) => sum + key.length, 0);

    for (const key of keys) {
      if (
        kept.has(key) ||
        (excess <= 0 && length <= CARRIED_COUNT_KEYS_LENGTH_LIMIT)
      ) {
        return;
      }

      LocalDatabase.#forgetCount(key);

      excess -= 1;
      length -= key.length;
    }
  }

  static #wasCountable(types) {
    return (
      !LocalDatabase.#readsLazyType(types) &&
      (LocalDatabase.#everSyncedAll ||
        (types !== undefined && types.every(LocalDatabase.wasTypeSynced)))
    );
  }

  // Queues the given ids taken out of a set here, and the dropped ones only its stored copy names, to
  // be taken out of the stored set when the frame is stored.
  static #queueStoredRemoval(
    type,
    relationship,
    sourceId,
    isDropped,
    removedIds,
  ) {
    const storedOnly =
      LocalDatabase.#storedOnlyFacts[type]?.[relationship]?.[sourceId];

    const storedOnlyIds = Array.from(storedOnly ?? []).filter(isDropped);

    for (const id of storedOnlyIds) {
      storedOnly.delete(id);
    }

    const targetIds = removedIds.concat(storedOnlyIds);

    if (targetIds.length === 0) {
      return;
    }

    LocalDatabase.#storedFactRemovals.push({
      id: sourceId,
      relationship,
      targetIds,
      type,
    });
  }

  // Whether the row a page brought was made again since the version the store holds under its id, by
  // a restore of the deleted row or by another create, for copies whose numbers compare (see
  // #isStoreComparable). It was when its created number is above the stored version's number, which
  // is never below the number its own row was created with. The revisions start over then, so they
  // don't tell which copy is newer, and nothing the store holds is of the page's row.
  static #isMadeAgain(type, row, waiting) {
    const created = LocalDatabase.#highestNumber(
      LocalDatabase.baseRow(type, row.id),
      LocalDatabase.#waiting[type]?.[row.id],
      "server_created_seq",
    );

    const stored = LocalDatabase.#versionNumber(row, waiting);

    return created !== null && stored !== null && created > stored;
  }

  // The rows the given stored records of batches move a counter of, keyed "<type> <id>". A write
  // whose frame has come is left out, since it isn't added to anything any more.
  static #movedRowKeys(records) {
    return new Set(
      records.flatMap(({syncedWriteIndexes = [], writes = []}) =>
        writes
          .filter(
            (write, index) =>
              Object.keys(write.attribute_ops ?? {}).length > 0 &&
              !syncedWriteIndexes.includes(index),
          )
          .map((write) => `${write.entity_type} ${write.entity_id}`),
      ),
    );
  }

  // Files a row the store holds over the one a page brought under its id, less what the page has
  // newer, for copies whose numbers compare (see #isStoreComparable), and of a row not made again
  // between them (see #isMadeAgain).
  //
  // The stored row goes in whole when its version's number is the higher one, or either isn't known.
  // The revisions can't be trusted there: they start over when a row is deleted and restored.
  //
  // Otherwise each value with a revision is the page's where its revision is higher, since the
  // server raises a column's revision on every update of the row that sets it. On a tie the stored
  // value stays: it can hold this browser's own confirmed counter move, which takes no revision
  // until its frame comes. When the page's number is above the stored one, the row's numbers, the
  // ones waiting beside it and server_updated_at are the page's too, and only the stored own flag
  // comes across (see `restore`). So is updated_at, unless the stored one is later, as it can be
  // with this browser's own confirmed edit: updated_at never goes back, as on the server.
  //
  // The stored verdicts stay, and the page's do when the store has none. The merged row is a copy,
  // since readers hold the rows they were handed.
  //
  // Answers whether the row is the stored one whole, with nothing of the page's in it.
  static #mergeStored(type, row, waiting) {
    const held = LocalDatabase.baseRow(type, row.id);
    const storedNumber = LocalDatabase.#versionNumber(row, waiting);

    const heldNumber = LocalDatabase.#versionNumber(
      held,
      LocalDatabase.#waiting[type]?.[row.id],
    );

    if (
      heldNumber === null ||
      storedNumber === null ||
      storedNumber > heldNumber
    ) {
      LocalDatabase.putStored(type, row, waiting);
      return true;
    }

    const merged = Object.assign({}, row);

    const takesVerdicts =
      !Object.hasOwn(row, "$verdicts") && Object.hasOwn(held, "$verdicts");

    if (takesVerdicts) {
      merged.$verdicts = held.$verdicts;
    }

    const newer = Object.keys(held.$revisions ?? {}).filter(
      (field) =>
        Overlay.revision(held.$revisions, field) >
        Overlay.revision(row.$revisions, field),
    );

    if (newer.length > 0) {
      merged.$revisions = Object.assign({}, row.$revisions ?? {});

      for (const field of newer) {
        merged[field] = held[field];
        merged.$revisions[field] = held.$revisions[field];
      }

      Model.computeSortKeys(type, merged);
    }

    if (heldNumber === storedNumber) {
      LocalDatabase.putStored(type, merged, waiting);
      return newer.length === 0 && !takesVerdicts;
    }

    for (const field of [...SEQUENCE_FIELDS, "server_updated_at"]) {
      if (Object.hasOwn(held, field)) {
        merged[field] = held[field];
      }
    }

    const heldAt = held.updated_at ?? null;
    const storedAt = row.updated_at ?? null;

    if (
      heldAt !== null &&
      (storedAt === null || Model.compareTemporal(heldAt, storedAt) > 0)
    ) {
      merged.updated_at = heldAt;
    }

    LocalDatabase.putRow(type, merged);
    LocalDatabase.#takeOwn(type, row.id, waiting);

    return false;
  }

  static #noteStoredOnly(type, relationship, sourceId, storedIds) {
    const held = LocalDatabase.baseTargetIds(type, relationship, sourceId);
    const storedOnly = storedIds.filter((id) => !held.has(id));

    if (storedOnly.length === 0) {
      return;
    }

    LocalDatabase.#filings += 1;

    const typeFacts = (LocalDatabase.#storedOnlyFacts[type] ??= {});
    const relationshipFacts = (typeFacts[relationship] ??= {});

    relationshipFacts[sourceId] = new Set(storedOnly);
  }

  // The sets that can name a row of the given type, as `[holder type, names]`: its to-manys pointing
  // at the type, and its inverses of a to-many whose source is of the type.
  static #setsNaming(type) {
    const sets = [];

    for (const holderType of Object.keys(
      globalThis.Hologram.sync?.model ?? {},
    )) {
      const relationships = Object.entries(
        Model.relationships(holderType) ?? {},
      )
        .filter(
          ([_name, relationship]) =>
            relationship.toMany && relationship.type === type,
        )
        .map(([name]) => name);

      const inverses = Object.entries(Model.inverses(holderType) ?? {})
        .filter(
          ([_name, inverse]) => !inverse.reference && inverse.type === type,
        )
        .map(([name]) => name);

      const names = relationships.concat(inverses);

      if (names.length > 0) {
        sets.push([holderType, names]);
      }
    }

    return sets;
  }

  // What a marker makes of the rows answers filed while the given types were being filled. One
  // whose batch is at or below the number was in what the fill read, so unless a frame delivered
  // it, the row is gone or its user may not read it. It stops being recorded, and the marker's
  // sweep takes it if it is still carried. One above the number committed after the read, so its
  // session judges it, and a marker naming no number makes no claim. Those stay recorded.
  static #settlePromoted(types, appliedSeq) {
    if (!Number.isInteger(appliedSeq)) {
      return;
    }

    for (const [key, seq] of LocalDatabase.#promotedSeqs) {
      const type = key.slice(0, key.indexOf(SEPARATOR));

      if (types.has(type) && seq <= appliedSeq) {
        LocalDatabase.#promotedSeqs.delete(key);
      }
    }
  }

  // The carried rows the given test picks, taken away and unmarked. Answers their ids, per type.
  static #sweepCarried(picks) {
    const swept = new Map();

    for (const [type, id] of LocalDatabase.carriedEntries()) {
      if (picks(type, id)) {
        LocalDatabase.deleteRow(type, id);
        LocalDatabase.unmarkCarried(type, id);

        if (!swept.has(type)) {
          swept.set(type, new Set());
        }

        swept.get(type).add(id);
      }
    }

    return swept;
  }

  // Files every waiting or shown number at or below the final point into its row, the higher of
  // the two when both are, on a copy of the row, since readers hold the rows they were handed. A
  // shown number is a page's number of the version the row holds (see holdNumbers and putStored),
  // or one the row held itself (see takeStoredFinal), so filing it puts no newer version's number
  // on the row's values. It can be filed while a newer one waits: it is final, and older than what
  // waits.
  static #fileFinal() {
    for (const [type, entries] of Object.entries(LocalDatabase.#waiting)) {
      for (const [id, entry] of Object.entries(entries)) {
        LocalDatabase.#fileEntry(type, id, entry);
      }
    }
  }

  // Files one row's waiting or shown numbers at or below the final point, as #fileFinal does for
  // every row.
  static #fileEntry(type, id, entry) {
    const held = LocalDatabase.baseRow(type, id);

    if (held === null) {
      return;
    }

    let row = null;

    for (const field of SEQUENCE_FIELDS) {
      let filed = null;

      for (const numbers of [entry.numbers, entry.shown ?? {}]) {
        const number = numbers[field];

        if (number !== undefined && LocalDatabase.isFinal(type, number)) {
          delete numbers[field];

          if (filed === null || BigInt(number) > BigInt(filed)) {
            filed = number;
          }
        }
      }

      const current = held[field] ?? null;

      if (
        filed !== null &&
        (current === null || BigInt(filed) > BigInt(current))
      ) {
        row ??= Object.assign({}, held);
        row[field] = filed;
      }
    }

    // Filing a number changes nothing else the row holds, so the seq still covers it.
    if (row !== null) {
      const logSeq = LocalDatabase.logSeq(type, id);

      LocalDatabase.putRow(type, Model.readIntegers(type, row));
      LocalDatabase.noteLogSeq(type, id, logSeq);
    }

    LocalDatabase.#settleEntry(type, id);
  }

  // Moves each number a stored row holds above the point back beside it, unless a newer one waits
  // there already. A frame naming no place is stored with its rows filed under the point held then,
  // while the point stored stays the one written with the last place (see Durability.persistFrame).
  // Kept in the row, such a number would be one a reader finds while an older one stored beside
  // another row still waits, and a count from it would never take that older one in.
  static #holdStoredAbove(type, id) {
    const held = LocalDatabase.baseRow(type, id);

    const above = SEQUENCE_FIELDS.filter(
      (field) =>
        (held[field] ?? null) !== null &&
        !LocalDatabase.isFinal(type, held[field]),
    );

    if (above.length === 0) {
      return;
    }

    const row = Object.assign({}, held);
    const entry = LocalDatabase.#waitingEntry(type, id);

    for (const field of above) {
      const waiting = entry.numbers[field];

      if (waiting === undefined || BigInt(waiting) < BigInt(held[field])) {
        entry.numbers[field] = held[field];
      }

      row[field] = null;
    }

    LocalDatabase.putRow(type, row);
  }

  // Files each number a page's render hid into the given copy of a row not held yet when the point
  // reaches it, and holds the rest back beside the row, in place of any waiting for the field: the
  // page's is the number of the version it carries. Kept as the wire spelled them, as holdNumbers
  // keeps a stream row's.
  static #holdHidden(type, id, hidden, filed) {
    for (const field of SEQUENCE_FIELDS) {
      const number = hidden[field] ?? null;

      if (number === null) {
        continue;
      }

      if (LocalDatabase.isFinal(type, number)) {
        filed[field] = number;
        continue;
      }

      LocalDatabase.#waitingEntry(type, id).numbers[field] = number;
    }
  }

  // A waiting number as the wire spelled it, which is a string past 2^53.
  static #readNumber(number) {
    return typeof number === "string" ? BigInt(number) : (number ?? null);
  }

  // The highest number known for the given field of the given copy of a row, in the row or among the
  // ones it waits for or a page showed for it, as a BigInt, or null when none is.
  static #highestNumber(row, entry, field) {
    return [row?.[field], entry?.numbers?.[field], entry?.shown?.[field]]
      .filter((number) => number !== null && number !== undefined)
      .map((number) => BigInt(number))
      .reduce((a, b) => (a === null || b > a ? b : a), null);
  }

  // The number of the version the given copy of a row is, with the numbers it waits for: the one its
  // last update was given, or its creation for a row never updated. Null when it isn't known.
  static #versionNumber(row, entry) {
    return (
      LocalDatabase.#highestNumber(row, entry, "server_updated_seq") ??
      LocalDatabase.#highestNumber(row, entry, "server_created_seq")
    );
  }

  // Whether two numbers are the same one, either as the wire spelled it, and neither missing.
  static #sameNumber(a, b) {
    return (
      a !== null &&
      a !== undefined &&
      b !== null &&
      b !== undefined &&
      BigInt(a) === BigInt(b)
    );
  }

  // A row whose created number is final is numbered, so it is no longer anybody's own, and an entry
  // waiting for nothing goes.
  static #settleEntry(type, id) {
    const entries = LocalDatabase.#waiting[type];
    const entry = entries?.[id];

    if (entry === undefined) {
      return;
    }

    if (!Object.hasOwn(entry.numbers, "server_created_seq")) {
      entry.own = false;
    }

    if (entry.shown !== undefined && Object.keys(entry.shown).length === 0) {
      delete entry.shown;
    }

    if (Object.keys(entry.numbers).length === 0 && entry.shown === undefined) {
      delete entries[id];
    }
  }

  // Keeps a number a page showed beside the row, unless one it showed before is newer. Only a row's
  // own version's number is shown (see carryNumbers).
  static #show(type, id, field, number) {
    const entry = LocalDatabase.#waitingEntry(type, id);
    const shown = entry.shown?.[field];

    if (shown === undefined || BigInt(number) > BigInt(shown)) {
      entry.shown ??= {};
      entry.shown[field] = number;
    }
  }

  // Takes the stored numbers a row the store filled waits for, each only when the row holds an
  // older one for the field, or none, and no page showed one for it at least as new: that one is
  // the version the row holds, and an older version's number filed under it would pass comparisons
  // its own fails.
  static #takeWaiting(type, id, stored) {
    if (stored === undefined || stored === null) {
      return;
    }

    const row = LocalDatabase.baseRow(type, id);
    const entry = LocalDatabase.#waitingEntry(type, id);

    for (const [field, number] of Object.entries(stored.numbers)) {
      const held = row[field];
      const shown = entry.shown?.[field];

      if (
        (held === null ||
          held === undefined ||
          BigInt(held) < BigInt(number)) &&
        (shown === undefined || BigInt(shown) < BigInt(number))
      ) {
        entry.numbers[field] = number;
      }
    }

    for (const [field, number] of Object.entries(stored.shown ?? {})) {
      const held = row[field];

      if (
        held === null ||
        held === undefined ||
        BigInt(held) < BigInt(number)
      ) {
        LocalDatabase.#show(type, id, field, number);
      }
    }

    entry.own ||= stored.own === true;

    LocalDatabase.#settleEntry(type, id);
  }

  // Takes the stored own flag into a row the page brought: the row is this client's own while the
  // created number the page hid waits, and the page can't say whose batch created it. With no
  // created number waiting the flag is dropped again (see #settleEntry).
  static #takeOwn(type, id, stored) {
    if (stored?.own !== true) {
      return;
    }

    LocalDatabase.#waitingEntry(type, id).own = true;
    LocalDatabase.#settleEntry(type, id);
  }

  static #waitingEntry(type, id) {
    let entries = LocalDatabase.#waiting[type];

    if (!entries) {
      entries = {};
      LocalDatabase.#waiting[type] = entries;
    }

    entries[id] ??= {numbers: {}, own: false};

    return entries[id];
  }

  // What the inverse sets among the given facts of a row of the given type reverse here, as name ->
  // [source type, forward relationship].
  static #factMeanings(type, facts) {
    return Object.fromEntries(
      Object.entries(Model.inverses(type))
        .filter(([name]) => Object.hasOwn(facts, name))
        .map(([name, {forward, type: sourceType}]) => [
          name,
          [sourceType, forward],
        ]),
    );
  }

  // The facts a row is filed with: its to-many relationships', and its inverses' of a to-many.
  //
  // A relationship nothing has FILED a set for is left out, rather than written down as empty.
  // `baseTargetIds` answers an empty set for both, so storing what it returns would turn "nobody
  // has said" into "the server said none" - an assertion nobody made, which `restore` would then
  // act on by filing it. The two are told apart by `hasFacts`, and the whole point of that
  // distinction is lost if the snapshot flattens it.
  //
  // So is a set waiting to be worked out (see records).
  static #toManyFacts(type, id) {
    const facts = {};

    const factNames = Object.entries(Model.relationships(type))
      .filter(([_name, relationship]) => relationship.toMany)
      .concat(
        Object.entries(Model.inverses(type)).filter(
          ([_name, inverse]) => !inverse.reference,
        ),
      )
      .map(([name]) => name);

    for (const name of factNames) {
      const isWaiting =
        LocalDatabase.#unstatedInverses.get(`${type} ${name}`)?.ids.has(id) ??
        false;

      if (!isWaiting && LocalDatabase.hasFacts(type, name, id)) {
        facts[name] = Array.from(LocalDatabase.baseTargetIds(type, name, id));
      }
    }

    return facts;
  }

  static #targetIds(type, relationship, sourceId) {
    let typeFacts = LocalDatabase.#facts[type];

    if (!typeFacts) {
      typeFacts = {};
      LocalDatabase.#facts[type] = typeFacts;
    }

    let relationshipFacts = typeFacts[relationship];

    if (!relationshipFacts) {
      relationshipFacts = {};
      typeFacts[relationship] = relationshipFacts;
    }

    let targets = relationshipFacts[sourceId];

    if (!targets) {
      targets = new Set();
      relationshipFacts[sourceId] = targets;
    }

    return targets;
  }

  // A copy of the given row with its numbers replaced by null.
  static #withoutNumbers(row) {
    const numberless = Object.assign({}, row);

    for (const field of SEQUENCE_FIELDS) {
      if (Object.hasOwn(row, field)) {
        numberless[field] = null;
      }
    }

    return numberless;
  }
}
