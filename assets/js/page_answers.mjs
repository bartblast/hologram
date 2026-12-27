"use strict";

import LocalDatabase from "./local_database.mjs";
import Model from "./model.mjs";
import Overlay from "./overlay.mjs";
import QueryCheck from "./query_check.mjs";
import QuerySpelling from "./query_spelling.mjs";
import Replica from "./replica.mjs";
import SyncStream from "./sync_stream.mjs";

// The rows each query of a page's render answered with, and the numbers it counted, kept until this
// tab has caught up with that render.
//
// The store brings back rows as an earlier page load left them, so a row deleted or changed out of a
// query while the browser was away is held again until the tab is told. The page says nothing of a
// row it leaves out, and nothing here tells such a row from one no query of the page asked about. The
// ids do: until the tab holds what the render read, a query the page answered is answered by them.
//
// Kept by query rather than by page, since a page Back or Forward returns to reads no mount data. Only
// the last pages filed keep theirs (see MAX_PAGES).
export default class PageAnswers {
  // How many pages can have ids or numbers kept at once. Each notes seqs for every held row (see
  // keepLogSeqs), so a tab that stays behind would otherwise grow with every page it opens. The queries
  // of a page past that read the held rows again.
  static MAX_PAGES = 10;

  // By key (the field and the query it ran, see DataLayer.#carriedCount): the number the render counted
  // (count), what the page says of this client's own batches its render read (syncApplied), the page
  // (see #page) and the entity types the count reads (types). None reads a lazy type. Apart from the
  // ids, since a count is asked for by another key and has no rows.
  static #counts = new Map();

  // By key (the spelling of the query, see QuerySpelling.spell): the ids of the rows the render
  // answered with, in order (rootIds), the page (see #page), whether the query reads a lazy type
  // (isLazy), and the query's normalized term (term) with the entity types it reads (types), both null
  // until the query is first asked for, since a page gives neither.
  static #entries = new Map();

  // How many pages were filed, which numbers the next one (see #page).
  static #filedCount = 0;

  // The pages with an answer kept, each once, or null when an entry was added or dropped since they
  // were last worked out (see #pages). Every row that arrives asks for them.
  static #keptPages = null;

  // What the last page that answered the given normalized query term says of it, as {key, page,
  // rootIds}, or null when none did or the tab has caught up with it. The page is what
  // QueryKernel.runIds takes as its page rows.
  static answer(term) {
    // Before the key, which spells the whole query. Nothing is kept in a tab that has caught up.
    if ($.#entries.size === 0) {
      return null;
    }

    const key = QuerySpelling.spell(term);
    const entry = $.#entries.get(key);

    if (entry === undefined) {
      return null;
    }

    if (entry.term === null) {
      entry.term = term;
      entry.types = QueryCheck.readTypes(term);
    }

    if (!$.#lasts(entry)) {
      $.#drop(key);

      return null;
    }

    return {key, page: entry.page, rootIds: entry.rootIds};
  }

  // The copy held of the given row, for noteTold to compare with what the server is about to say of the
  // row, or null when no page kept here counts it as the one its render read.
  //
  // Taken from the held rows rather than from the page's: a page's row names only the sets its queries
  // read, and the stream's names them all.
  static copyRead(type, id) {
    if ($.#entries.size === 0) {
      return null;
    }

    const pages = [...$.#pages()].filter((page) => page.isCopyRead(type, id));

    return pages.length === 0 ? null : {pages, record: $.#record(type, id)};
  }

  // The number the last page that ran the count under the given key gave it, or null when none did, the
  // tab has caught up with that page, or a pending write of this client's own the render isn't known to
  // have read names a type the count reads. The number may lack such a write, so the held rows are
  // counted instead once those types are complete. Until then the number LocalDatabase keeps answers,
  // which can be this page's own.
  static count(key) {
    const entry = $.#counts.get(key);

    if (entry === undefined) {
      return null;
    }

    if (!$.#lasts(entry)) {
      $.#counts.delete(key);

      return null;
    }

    return Overlay.batchesOf(entry.types).some((batch) =>
      $.#isUnread(batch, entry),
    )
      ? null
      : entry.count;
  }

  // Forgets the numbers alone (see LocalDatabase.dropCounts).
  static dropCounts() {
    $.#counts = new Map();
  }

  // The queries reading no lazy type that were asked for and whose answers still stand, as [key, term].
  static eagerTerms() {
    if ($.#entries.size === 0) {
      return [];
    }

    $.settle();

    return [...$.#entries]
      .filter(([_key, {isLazy, term}]) => !isLazy && term !== null)
      .map(([key, {term}]) => [key, term]);
  }

  // Keeps what the render of the page with the given mount data answered, each in place of what an
  // earlier page's did. Called once the page's rows are filed and the digest of the sync tokens it
  // names is adopted.
  //
  // Nothing is kept when the point the render read at doesn't read, or was taken under another digest
  // of the sync tokens than the one held, since nothing would tell when the tab gets there. Nor for a
  // page of a node that sends no answers. An earlier page's answers to the same queries go all the
  // same, since they would answer for a render made after theirs, and all of them do when the page
  // doesn't say which queries it ran. A page with no rows is kept: its queries can have found none
  // because the only ones were deleted.
  static file(mountData) {
    const {syncAnswers, syncPoint, syncTokensDigest} = mountData;
    const counts = mountData.syncCounts ?? {};

    if (!syncAnswers) {
      $.#dropWhere(() => true);

      return;
    }

    const lazyAnswers = mountData.syncLazyKeys ?? {};

    if (
      typeof syncPoint !== "string" ||
      !/^\d+$/.test(syncPoint) ||
      typeof syncTokensDigest !== "string" ||
      syncTokensDigest !== LocalDatabase.syncTokensDigest()
    ) {
      $.#dropWhere(
        (_entry, key) =>
          Object.hasOwn(syncAnswers, key) ||
          Object.hasOwn(lazyAnswers, key) ||
          Object.hasOwn(counts, key),
      );

      return;
    }

    const page = $.#page(mountData);

    // Another replica's number counts other batches.
    const {syncApplied} = mountData;

    const appliedSeq =
      syncApplied && syncApplied.replicaId === Replica.id
        ? syncApplied.seq
        : null;

    for (const [key, rootIds] of Object.entries(syncAnswers)) {
      $.#fileEntry(
        key,
        {isLazy: false, page, rootIds, term: null, types: null},
        appliedSeq,
      );
    }

    // A count has no ids.
    for (const [key, rootIds] of Object.entries(lazyAnswers)) {
      if (rootIds !== null) {
        $.#fileEntry(key, {
          isLazy: true,
          page,
          rootIds,
          term: null,
          types: null,
        });
      }
    }

    for (const [key, count] of Object.entries(counts)) {
      $.#fileCount(key, {
        count,
        page,
        syncApplied: syncApplied ?? null,
        types: mountData.syncCountTypes?.[key],
      });
    }

    $.#dropOldestPages();
  }

  // Whether any page's number still stands, to ask before spelling the key of a count. The ones the tab
  // has caught up with go first, or one no field asks for any more would have every count spelled.
  static hasCounts() {
    $.#dropCountsWhere((entry) => !$.#lasts(entry));

    return $.#counts.size > 0;
  }

  // The given digest of the sync tokens is the one held from now on. The point of a page that named
  // another says nothing under it, so its answers go.
  static keepUnder(syncTokensDigest) {
    $.#dropWhere(({page}) => page.syncTokensDigest !== syncTokensDigest);
  }

  // Forgets that the given row was found unchanged (see noteTold): its copy is about to change, or to
  // go. A seq kept of it isn't the seq of the copy left here either.
  static forgetUnchanged(type, id) {
    if ($.#entries.size === 0) {
      return;
    }

    for (const page of $.#pages()) {
      page.movedKeys.add(`${type} ${id}`);
      page.unchangedKeys.delete(`${type} ${id}`);
    }
  }

  // Forgets the seq kept of the given row (see keepLogSeqs), whose copy the server vouched for or
  // replaced, or which is gone. Read past that, it would pass for the seq of the later copy once
  // another refill makes the row await a word again.
  static forgetLogSeq(type, id) {
    for (const page of $.#pages()) {
      page.keptLogSeqs.delete(`${type} ${id}`);
    }
  }

  // Keeps the given seqs of the log, by type and id, which the held rows are about to lose (see
  // LocalDatabase.forgetFinal). Until the refill that follows sends a row again, what its copy held
  // here was read at is still what tells whether the page is newer.
  static keepLogSeqs(logSeqs) {
    for (const page of $.#pages()) {
      for (const [type, seqs] of Object.entries(logSeqs)) {
        for (const [id, logSeq] of Object.entries(seqs)) {
          page.keptLogSeqs.set(`${type} ${id}`, logSeq);
          page.movedKeys.delete(`${type} ${id}`);
        }
      }
    }
  }

  // Notes that the server's answer to one of this client's own batches is about to change the given
  // row, so its copy is newer than the pages kept here. Nothing else tells that from the row itself
  // when it awaits a refill's word: its seq of the log isn't known, as for one the store brought back.
  static noteAnswered(type, id) {
    for (const page of $.#pages()) {
      page.answeredKeys.add(`${type} ${id}`);
      page.keptLogSeqs.delete(`${type} ${id}`);
      page.unchangedKeys.delete(`${type} ${id}`);
    }
  }

  // Notes that the server confirmed the given batch of this client's own. A number of a type it wrote,
  // from a page whose render isn't known to have read the batch, goes from here for good: the write is
  // no longer pending, and the number would take it back off a count of the held rows (see count).
  static noteConfirmed(batch) {
    $.#dropCountsWhere(
      (entry) =>
        batch.writes.some(({entity_type: type}) =>
          entry.types.includes(type),
        ) && $.#isUnread(batch, entry),
    );
  }

  // Notes whether what the server just said of the given row left it as the given copy has it, the one
  // copyRead gave before. If so it is still what the pages' renders read, though its seq of the log can
  // now be past theirs: the server names the end of the log as it sends a row, not the row's last
  // change. A row that can't be told to be the same counts as changed.
  static noteTold(type, id, copy) {
    if (copy === null) {
      return;
    }

    const isUnchanged = $.#isSameRecord(copy.record, $.#record(type, id));

    for (const page of copy.pages) {
      if (isUnchanged) {
        page.unchangedKeys.add(`${type} ${id}`);
      } else {
        page.unchangedKeys.delete(`${type} ${id}`);
      }
    }
  }

  // Forgets everything, with the rows (see LocalDatabase.reset).
  static reset() {
    $.#counts = new Map();
    $.#entries = new Map();
    $.#keptPages = null;
  }

  // Drops the answers the tab has caught up with. Called while the tab still holds the place that says
  // so: without it, an answer not asked for since would count as current again.
  static settle() {
    $.#dropWhere((entry) => !$.#lasts(entry));
  }

  static #drop(key) {
    const {isLazy} = $.#entries.get(key);

    $.#entries.delete(key);
    $.#keptPages = null;

    // A lazy query's own answer is dropped by the ones keeping it open (see LazyQueries).
    if (!isLazy) {
      LocalDatabase.dropQuery(key);
    }
  }

  static #dropCountsWhere(isDropped) {
    for (const [key, entry] of [...$.#counts]) {
      if (isDropped(entry, key)) {
        $.#counts.delete(key);
      }
    }
  }

  // Drops what the pages filed the longest ago still have, past the number of pages kept. An answer a
  // later page gave again is that page's, so it stays. What the tab has caught up with goes first, so
  // it doesn't push out an answer that stands.
  static #dropOldestPages() {
    if ($.#filedPages().length <= $.MAX_PAGES) {
      return;
    }

    $.settle();

    const dropped = new Set($.#filedPages().slice(0, -$.MAX_PAGES));

    if (dropped.size > 0) {
      $.#dropWhere(({page}) => dropped.has(page));
    }
  }

  // The ids and the numbers alike.
  static #dropWhere(isDropped) {
    $.#dropCountsWhere(isDropped);

    for (const [key, entry] of [...$.#entries]) {
      if (isDropped(entry, key)) {
        $.#drop(key);
      }
    }
  }

  // A count reading a lazy type isn't kept: its number goes with the query's own answer (see
  // LocalDatabase.staleQuery), and no held rows ever take its place. Nor one with no types, which
  // nothing tells the end of.
  static #fileCount(key, entry) {
    const isKept =
      entry.types !== undefined &&
      !entry.types.some((type) => LocalDatabase.isLazyType(type)) &&
      $.#lasts(entry);

    if (isKept) {
      $.#counts.set(key, entry);
    } else {
      $.#counts.delete(key);
    }
  }

  static #fileEntry(key, entry, appliedSeq) {
    if (!$.#lasts(entry)) {
      if ($.#entries.has(key)) {
        $.#drop(key);
      }

      return;
    }

    $.#entries.set(key, entry);
    $.#keptPages = null;

    // An eager query's answer is noted beside the lazy ones, which is where the rows this client's own
    // writes changed past an answer are kept. The keys never meet: a query is one or the other.
    if (!entry.isLazy) {
      LocalDatabase.carryQueries({[key]: entry.rootIds}, appliedSeq);
    }
  }

  // The pages with ids or numbers kept, each once, in the order they were filed. Goes through every
  // answer, so it's for when a page is filed, not for every row that arrives (see #pages).
  static #filedPages() {
    const pages = new Set(
      [...$.#entries.values(), ...$.#counts.values()].map(({page}) => page),
    );

    return [...pages].sort(
      (page1, page2) => page1.filedIndex - page2.filedIndex,
    );
  }

  // Whether the two given records (see LocalDatabase.records) hold the same row with the same sets. The
  // revisions are compared with the values, so a value changed and changed back isn't the same. The
  // verdicts aren't, since no query reads them, and a sequence number only when both records have it: it
  // is missing while it isn't final here. A set only one of them names could have changed.
  static #isSameRecord(before, after) {
    if (before.row === null || after.row === null) {
      return false;
    }

    const fields = new Set([
      ...Object.keys(before.row),
      ...Object.keys(after.row),
    ]);

    const names = new Set([
      ...Object.keys(before.facts),
      ...Object.keys(after.facts),
    ]);

    return (
      [...fields].every((field) => {
        const [old, current] = [before.row[field], after.row[field]];

        if (LocalDatabase.isSequenceField(field)) {
          return (
            (old ?? null) === null ||
            (current ?? null) === null ||
            BigInt(old) === BigInt(current)
          );
        }

        return field === "$verdicts" || $.#isSameValue(old, current);
      }) &&
      [...names].every((name) => {
        const [old, current] = [before.facts[name], after.facts[name]];

        if (old === undefined || current === undefined) {
          return false;
        }

        const currentIds = new Set(current);

        return (
          old.length === currentIds.size &&
          old.every((id) => currentIds.has(id))
        );
      })
    );
  }

  static #isSameValue(value1, value2) {
    if (
      typeof value1 !== "object" ||
      typeof value2 !== "object" ||
      value1 === null ||
      value2 === null
    ) {
      return value1 === value2;
    }

    const keys = Object.keys(value1);

    return (
      keys.length === Object.keys(value2).length &&
      keys.every(
        (key) =>
          Object.hasOwn(value2, key) &&
          $.#isSameValue(value1[key], value2[key]),
      )
    );
  }

  // Whether a fill has brought every type the given answer reads up to the page's point (see #lasts).
  static #isFilled({page, types}) {
    if (types === null || types === undefined) {
      return (
        LocalDatabase.isAllSynced() && LocalDatabase.isFinal(null, page.point)
      );
    }

    return types.every(
      (type) =>
        (LocalDatabase.isLazyType(type) || LocalDatabase.isTypeSynced(type)) &&
        LocalDatabase.isFinal(type, page.point),
    );
  }

  // Whether the render that gave the given count isn't known to have read the given batch of this
  // client's own. A batch keeps its number when the tab takes up another replica, so the replica is
  // compared as it is now. One with no number has not been sent. The exception is a pair another load
  // of the same cached page counted under too (see Batches.land).
  static #isUnread(batch, {syncApplied}) {
    return !(
      syncApplied !== null &&
      syncApplied.replicaId === Replica.id &&
      batch.seq !== null &&
      batch.seq <= syncApplied.seq
    );
  }

  // Whether the tab hasn't caught up with the page yet, so its answer stands.
  //
  // A tab holding a place has once the place's seq reaches the point the render read at, or the
  // numbers of every type are final up to it: a batch names the place it was read from, so in a quiet
  // app the place stays below a save the tab was told of long ago. A place whose seq doesn't read
  // counts as past the point, or the answer might never go. So does one of a later rebuild than the
  // page's node knew, since the rebuild can have repaired what the render read. One of an earlier
  // rebuild counts as below it, since the held rows can be ones the rebuild repaired.
  //
  // A tab with no place is being filled, or is about to be. So is one whose place isn't a whole pot
  // (see SyncStream.placeIsWhole): the rows stored under other lazy types can be part of a type this
  // bundle syncs whole. It has caught up with a query once every type the query reads is marked
  // complete and its numbers are final up to the point: the marker comes after all the type's rows,
  // and sweeps the ones the server didn't send. The numbers alone don't tell, since a refill keeps how
  // far they were final. A lazy type is never marked, so there they have to. With the types not known
  // yet, only the marker and the point of every type tell.
  static #lasts({page, types}) {
    const place = SyncStream.syncCursor;

    if (place === null) {
      return !$.#isFilled({page, types});
    }

    const seq = String(place).split(".", 1)[0];
    const rebuildSeq = LocalDatabase.rebuildSeqOf(place);

    if (!/^\d+$/.test(seq) || rebuildSeq > page.rebuildSeq) {
      return false;
    }

    if (rebuildSeq < page.rebuildSeq) {
      return true;
    }

    if (!SyncStream.placeIsWhole) {
      return !$.#isFilled({page, types});
    }

    return BigInt(seq) < page.point && !LocalDatabase.isFinal(null, page.point);
  }

  // What the page with the given mount data says of the held rows, shared by all its answers: the
  // point its render read at (point), a save numbered at or below which had ended by then, how far the
  // log went when its rows were read (logSeq), or null when it brought none, the two questions
  // QueryKernel.runIds asks, and the rows changed after the render (changedIds). With them go the seqs
  // a refill took from the held rows (keptLogSeqs, see keepLogSeqs), the rows an answer changed that
  // can be newer than the page (answeredKeys, see noteAnswered), and the rows it brought that the server
  // sent again as they were (unchangedKeys, see noteTold). The rows whose copy changed since its seq was
  // kept are noted beside them (movedKeys, see forgetUnchanged). Its place among the pages filed
  // (filedIndex) tells which go first (see #dropOldestPages).
  static #page(mountData) {
    const point = BigInt(mountData.syncPoint);

    const logSeq =
      (mountData.syncLogSeq ?? null) === null
        ? null
        : BigInt(mountData.syncLogSeq);

    const rowKeys = new Set(
      Object.entries(mountData.syncRows?.put_entity ?? {}).flatMap(
        ([type, rows]) => rows.map(({id}) => `${type} ${id}`),
      ),
    );

    // A row an answer changed before the page got here can be newer than it all the same: the render
    // can have been made before the batch, as for a page prefetched. Only a row awaiting the word of
    // the refill still running is noted. Any other can still be left out once a later refill begins,
    // until that refill sends it, which is accepted.
    const answeredKeys = new Set(
      LocalDatabase.answeredCarriedRows().map(([type, id]) => `${type} ${id}`),
    );

    const keptLogSeqs = new Map();

    // A kept seq stands for the known one only while the row awaits a refill's word.
    const heldLogSeq = (type, id) => {
      const known =
        LocalDatabase.logSeq(type, id) ??
        (LocalDatabase.isCarried(type, id)
          ? keptLogSeqs.get(`${type} ${id}`)
          : null) ??
        null;

      return known === null ? null : BigInt(known);
    };

    const foreignInverses = Model.foreignInverses(mountData.syncInverses);
    const movedKeys = new Set();
    const unchangedKeys = new Set();

    // Whether the page brought the row and its held copy has no change from after the render read it.
    // The copy can be older than the page's, since a page leaves a held row as it is.
    const isAsRead = (type, id) => {
      const key = `${type} ${id}`;

      if (!rowKeys.has(key)) {
        return false;
      }

      const held = heldLogSeq(type, id);

      return (
        unchangedKeys.has(key) ||
        (held !== null && logSeq !== null && held <= logSeq)
      );
    };

    return {
      answeredKeys,

      // The ids of the held rows of the given type that changed after the render, for a query it
      // answered with the given ids. A row it answered with, or brought for another query, was read no
      // later than the page's logSeq, which is also the seq such a row is filed under, unless the server
      // sent it again as it was. Of any other row the render only surely saw the saves up to the point.
      // Only a row whose seq of the log is known tells.
      changedIds: (type, rootIds) => {
        const answered = new Set(rootIds);

        return Object.keys(LocalDatabase.baseTable(type)).filter((id) => {
          if (unchangedKeys.has(`${type} ${id}`)) {
            return false;
          }

          const held = heldLogSeq(type, id);
          const wasRead = answered.has(id) || rowKeys.has(`${type} ${id}`);
          const readAt = wasRead ? logSeq : point;

          return held !== null && readAt !== null && held > readAt;
        });
      },

      filedIndex: $.#filedCount++,
      keptLogSeqs,
      logSeq,
      point,
      rebuildSeq: mountData.syncRebuildSeq ?? 0,
      syncTokensDigest: mountData.syncTokensDigest,

      // A row the page brought that is as the render read it, so the page brought the rows related to
      // it too.
      isAnswered: (type, id) => isAsRead(type, id) && !Overlay.names(type, id),

      // The same, and the copy held is the one that tells it: not one whose sets changed after the seq
      // kept of it was read, as when a refill takes a related row away before it sends the row.
      isCopyRead: (type, id) =>
        isAsRead(type, id) &&
        (LocalDatabase.logSeq(type, id) !== null ||
          !movedKeys.has(`${type} ${id}`)),

      // Whether the page's node reverses something else under the given inverse's name than this build.
      isForeignInverse: (type, name) =>
        foreignInverses.get(type)?.has(name) ?? false,

      // A row the page didn't bring that the render would have read as it is held here. With its seq
      // of the log not known, it is one when it is held only on an earlier word of the server's, and no
      // answer to a batch filed it since the page: any other can be newer than the page.
      isLeftOut: (type, id) => {
        if (rowKeys.has(`${type} ${id}`) || Overlay.names(type, id)) {
          return false;
        }

        const held = heldLogSeq(type, id);

        return held === null
          ? LocalDatabase.isCarried(type, id) &&
              !answeredKeys.has(`${type} ${id}`)
          : held <= point;
      },

      movedKeys,
      unchangedKeys,
    };
  }

  // The pages with ids kept, each once. A page with only numbers isn't among them, since a count has
  // no rows to note anything of.
  static #pages() {
    $.#keptPages ??= new Set([...$.#entries.values()].map(({page}) => page));

    return $.#keptPages;
  }

  static #record(type, id) {
    return LocalDatabase.records([`${type} ${id}`])[0];
  }
}

const $ = PageAnswers;
