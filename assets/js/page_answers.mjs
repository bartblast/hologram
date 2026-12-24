"use strict";

import LocalDatabase from "./local_database.mjs";
import Overlay from "./overlay.mjs";
import QueryCheck from "./query_check.mjs";
import QuerySpelling from "./query_spelling.mjs";
import SyncStream from "./sync_stream.mjs";

// The rows each query of a page's render answered with, kept until this tab has caught up with that
// render.
//
// The store brings back rows as an earlier page load left them, so a row deleted or changed out of a
// query while the browser was away is held again until the tab is told. The page says nothing of a
// row it leaves out, and nothing here tells such a row from one no query of the page asked about. The
// ids do: until the tab holds what the render read, a query the page answered is answered by them.
//
// Kept by query rather than by page, since a page Back or Forward returns to reads no mount data.
export default class PageAnswers {
  // By key (the spelling of the query, see QuerySpelling.spell): the ids of the rows the render
  // answered with, in order (rootIds), the page (see #page), whether the query reads a lazy type
  // (isLazy), and the entity types it reads (types), null until the query is first asked for, since a
  // page names none.
  static #entries = new Map();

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

    entry.types ??= QueryCheck.readTypes(term);

    if (!$.#lasts(entry)) {
      $.#drop(key);

      return null;
    }

    return {key, page: entry.page, rootIds: entry.rootIds};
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
          Object.hasOwn(syncAnswers, key) || Object.hasOwn(lazyAnswers, key),
      );

      return;
    }

    const page = $.#page(mountData);

    for (const [key, rootIds] of Object.entries(syncAnswers)) {
      $.#fileEntry(key, {isLazy: false, page, rootIds, types: null});
    }

    // A count has no ids.
    for (const [key, rootIds] of Object.entries(lazyAnswers)) {
      if (rootIds !== null) {
        $.#fileEntry(key, {isLazy: true, page, rootIds, types: null});
      }
    }
  }

  // The given digest of the sync tokens is the one held from now on. The point of a page that named
  // another says nothing under it, so its answers go.
  static keepUnder(syncTokensDigest) {
    $.#dropWhere(({page}) => page.syncTokensDigest !== syncTokensDigest);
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
    }
  }

  // Forgets everything, with the rows (see LocalDatabase.reset).
  static reset() {
    $.#entries = new Map();
  }

  // Drops the answers the tab has caught up with. Called while the tab still holds the place that says
  // so: without it, an answer not asked for since would count as current again.
  static settle() {
    $.#dropWhere((entry) => !$.#lasts(entry));
  }

  static #drop(key) {
    const {isLazy} = $.#entries.get(key);

    $.#entries.delete(key);

    // A lazy query's own answer is dropped by the ones keeping it open (see LazyQueries).
    if (!isLazy) {
      LocalDatabase.dropQuery(key);
    }
  }

  static #dropWhere(isDropped) {
    for (const [key, entry] of [...$.#entries]) {
      if (isDropped(entry, key)) {
        $.#drop(key);
      }
    }
  }

  static #fileEntry(key, entry) {
    if (!$.#lasts(entry)) {
      if ($.#entries.has(key)) {
        $.#drop(key);
      }

      return;
    }

    $.#entries.set(key, entry);

    // An eager query's answer is noted beside the lazy ones, which is where the rows this client's own
    // writes changed past an answer are kept. The keys never meet: a query is one or the other.
    if (!entry.isLazy) {
      LocalDatabase.carryQueries({[key]: entry.rootIds});
    }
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
  // A tab with no place is being filled, or is about to be. It has caught up with a query once the
  // numbers of every type the query reads are final up to the point: the marker that says so comes
  // after all the type's rows, and sweeps the ones the server didn't send. With the types not known
  // yet, only the point of every type tells.
  static #lasts({page, types}) {
    const place = SyncStream.syncCursor;

    if (place === null) {
      return !(types ?? [null]).every((type) =>
        LocalDatabase.isFinal(type, page.point),
      );
    }

    const seq = String(place).split(".", 1)[0];
    const rebuildSeq = LocalDatabase.rebuildSeqOf(place);

    if (!/^\d+$/.test(seq) || rebuildSeq > page.rebuildSeq) {
      return false;
    }

    return (
      rebuildSeq < page.rebuildSeq ||
      (BigInt(seq) < page.point && !LocalDatabase.isFinal(null, page.point))
    );
  }

  // What the page with the given mount data says of the held rows, shared by all its answers: the
  // point its render read at (point), a save numbered at or below which had ended by then, how far the
  // log went when its rows were read (logSeq), or null when it brought none, and the two questions
  // QueryKernel.runIds asks. With them go the seqs a refill took from the held rows (keptLogSeqs, see
  // keepLogSeqs) and the rows an answer changed that can be newer than the page (answeredKeys, see
  // noteAnswered).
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

    return {
      answeredKeys,
      keptLogSeqs,
      logSeq,
      point,
      rebuildSeq: mountData.syncRebuildSeq ?? 0,
      syncTokensDigest: mountData.syncTokensDigest,

      // A row the page brought whose held copy has no change from after the render read it, so the
      // page brought the rows related to it too. The copy can be older than the page's, since a page
      // leaves a held row as it is.
      isAnswered: (type, id) => {
        const held = heldLogSeq(type, id);

        return (
          rowKeys.has(`${type} ${id}`) &&
          held !== null &&
          logSeq !== null &&
          held <= logSeq &&
          !Overlay.names(type, id)
        );
      },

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
    };
  }

  // The pages with an answer kept, each once.
  static #pages() {
    return new Set([...$.#entries.values()].map(({page}) => page));
  }
}

const $ = PageAnswers;
