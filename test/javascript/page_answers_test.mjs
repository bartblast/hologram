"use strict";

import {assert, defineRuntimeGlobals} from "./support/helpers.mjs";

import Batch from "../../assets/js/batch.mjs";
import Deltas from "../../assets/js/deltas.mjs";
import LocalDatabase from "../../assets/js/local_database.mjs";
import Model from "../../assets/js/model.mjs";
import Overlay from "../../assets/js/overlay.mjs";
import PageAnswers from "../../assets/js/page_answers.mjs";
import QuerySpelling from "../../assets/js/query_spelling.mjs";
import Replica from "../../assets/js/replica.mjs";
import SyncStream from "../../assets/js/sync_stream.mjs";

defineRuntimeGlobals();

describe("PageAnswers", () => {
  const COMMENT = "MyApp.Comment";
  const TASK = "MyApp.Task";

  let originalPlace, originalPlaceIsWhole, originalSync;

  const entry = (relationships = {}) => ({
    attributes: {id: "id", title: "string"},
    relationships,
    serverOnly: [],
  });

  const term = (overrides = {}) => ({
    cardinality: "set",
    entity: TASK,
    filter: [],
    include: {},
    skip: null,
    sort: [["title", "asc"]],
    take: null,
    ...overrides,
  });

  const tasks = term();
  const withComments = term({include: {comments: term({entity: COMMENT})}});

  const KEY = QuerySpelling.spell(tasks);

  // The mount data of a page rendered at the given point, whose render answered the tasks query.
  const page = (overrides = {}) => ({
    syncAnswers: {[KEY]: ["t2", "t1"]},
    syncLogSeq: 60,
    syncPoint: "50",
    syncRebuildSeq: 0,
    syncRows: {},
    syncTokensDigest: "digest-1",
    ...overrides,
  });

  const place = (seq, rebuildSeq = 0) =>
    `${seq}.7.1700000000000000.digest-1.p0.t0.${rebuildSeq}`;

  const rootIds = (queried = tasks) =>
    PageAnswers.answer(queried)?.rootIds ?? null;

  const pend = (id) => {
    const batch = new Batch("cid");

    batch.append({entity_id: id, entity_type: TASK, op: "delete", stamp: 1});
    Overlay.push(batch);

    return batch;
  };

  beforeEach(() => {
    originalPlace = SyncStream.syncCursor;
    originalPlaceIsWhole = SyncStream.placeIsWhole;
    originalSync = globalThis.Hologram.sync;

    globalThis.Hologram.sync = {
      lazyTypes: [],
      model: {
        [COMMENT]: entry(),
        [TASK]: entry({comments: {toMany: true, type: COMMENT}}),
      },
    };

    SyncStream.syncCursor = null;
    SyncStream.placeIsWhole = true;

    Model.reset();
    Overlay.reset();
    LocalDatabase.reset();
    LocalDatabase.adoptSyncTokensDigest("digest-1");
  });

  afterEach(() => {
    globalThis.Hologram.sync = originalSync;
    SyncStream.syncCursor = originalPlace;
    SyncStream.placeIsWhole = originalPlaceIsWhole;

    Model.reset();
    Overlay.reset();
    LocalDatabase.reset();
  });

  describe("file() and answer()", () => {
    it("answers a query with the ids of the page, in their order", () => {
      PageAnswers.file(page());

      const answer = PageAnswers.answer(tasks);

      assert.equal(answer.key, KEY);
      assert.deepStrictEqual(answer.rootIds, ["t2", "t1"]);
      assert.equal(answer.page.logSeq, 60n);
      assert.equal(answer.page.point, 50n);
    });

    it("answers no query the page didn't run", () => {
      PageAnswers.file(page());

      assert.isNull(PageAnswers.answer(term({take: 1})));
    });

    it("answers nothing before any page", () => {
      assert.isNull(PageAnswers.answer(tasks));
    });

    it("keeps an empty page", () => {
      PageAnswers.file(page({syncAnswers: {[KEY]: []}, syncLogSeq: null}));

      assert.deepStrictEqual(rootIds(), []);
    });

    it("notes an eager query's answer beside the lazy ones", () => {
      PageAnswers.file(page());

      assert.equal(LocalDatabase.queryState(KEY), "carried");
      assert.deepStrictEqual(LocalDatabase.queryRootIds(KEY), ["t2", "t1"]);
    });

    it("keeps a lazy query's answer and leaves the one noted for it alone", () => {
      LocalDatabase.readyQuery(KEY, ["t3"], null);

      PageAnswers.file(
        page({syncAnswers: {}, syncLazyKeys: {[KEY]: ["t2", "t1"]}}),
      );

      assert.deepStrictEqual(rootIds(), ["t2", "t1"]);
      assert.deepStrictEqual(LocalDatabase.queryRootIds(KEY), ["t3"]);

      SyncStream.syncCursor = place(50);

      assert.isNull(rootIds());
      assert.deepStrictEqual(LocalDatabase.queryRootIds(KEY), ["t3"]);
    });

    it("keeps nothing for a lazy count", () => {
      PageAnswers.file(page({syncAnswers: {}, syncLazyKeys: {[KEY]: null}}));

      assert.isNull(rootIds());
    });

    for (const [name, overrides] of [
      ["with no answers", {syncAnswers: undefined}],
      ["with no digest", {syncTokensDigest: null}],
      ["with another digest", {syncTokensDigest: "digest-2"}],
      ["with no point", {syncPoint: undefined}],
      ["with a point that doesn't read", {syncPoint: "5x"}],
      ["with an empty point", {syncPoint: ""}],
    ]) {
      it(`keeps nothing of a page ${name}`, () => {
        PageAnswers.file(page(overrides));

        assert.isNull(rootIds());
        assert.isNull(LocalDatabase.queryState(KEY));
      });
    }

    it("keeps nothing of a page naming no digest while none is held", () => {
      LocalDatabase.reset();

      PageAnswers.file(page({syncTokensDigest: null}));

      assert.isNull(rootIds());
    });

    it("replaces an earlier page's answer to the same query only", () => {
      const other = term({take: 1});

      PageAnswers.file(
        page({
          syncAnswers: {[KEY]: ["t1"], [QuerySpelling.spell(other)]: ["t1"]},
        }),
      );

      PageAnswers.file(page({syncAnswers: {[KEY]: ["t2"]}, syncPoint: "55"}));

      assert.deepStrictEqual(rootIds(), ["t2"]);
      assert.equal(PageAnswers.answer(tasks).page.point, 55n);
      assert.deepStrictEqual(LocalDatabase.queryRootIds(KEY), ["t2"]);

      assert.deepStrictEqual(rootIds(other), ["t1"]);
      assert.equal(PageAnswers.answer(other).page.point, 50n);
    });

    it("drops an earlier page's answers to the queries of a page it can't keep", () => {
      const lazy = term({take: 1});
      const other = term({take: 2});

      PageAnswers.file(
        page({
          syncAnswers: {[KEY]: ["t1"], [QuerySpelling.spell(other)]: ["t1"]},
          syncLazyKeys: {[QuerySpelling.spell(lazy)]: ["t1"]},
        }),
      );

      PageAnswers.file(
        page({
          syncLazyKeys: {[QuerySpelling.spell(lazy)]: ["t2"]},
          syncTokensDigest: "digest-2",
        }),
      );

      assert.isNull(rootIds());
      assert.isNull(rootIds(lazy));
      assert.deepStrictEqual(rootIds(other), ["t1"]);
    });

    it("drops every earlier answer for a page that sends none", () => {
      PageAnswers.file(page());
      PageAnswers.file(page({syncAnswers: undefined}));

      assert.isNull(rootIds());
      assert.isNull(LocalDatabase.queryState(KEY));
    });

    it("drops an earlier page's answer for a page the tab has caught up with", () => {
      SyncStream.syncCursor = place(52);

      PageAnswers.file(page({syncPoint: "55"}));
      PageAnswers.file(page({syncPoint: "50"}));

      assert.isNull(rootIds());
      assert.isNull(LocalDatabase.queryState(KEY));
    });
  });

  describe("how long an answer lasts, with a place held", () => {
    beforeEach(() => {
      PageAnswers.file(page());
    });

    it("lasts while the place is below the point", () => {
      SyncStream.syncCursor = place(49);

      assert.deepStrictEqual(rootIds(), ["t2", "t1"]);
    });

    it("lasts while everything is final only below the point", () => {
      SyncStream.syncCursor = place(48);
      LocalDatabase.raiseFinal(49);

      assert.deepStrictEqual(rootIds(), ["t2", "t1"]);
    });

    it("ends once everything is final at the point, with the place still below it", () => {
      SyncStream.syncCursor = place(48);
      LocalDatabase.raiseFinal(50);

      assert.isNull(rootIds());
    });

    it("lasts with a place of an earlier rebuild, wherever it is", () => {
      SyncStream.syncCursor = place(49);
      PageAnswers.file(page({syncRebuildSeq: 1}));

      SyncStream.syncCursor = place(60);
      LocalDatabase.raiseFinal(60);

      assert.deepStrictEqual(rootIds(), ["t2", "t1"]);
    });

    for (const [name, cursor] of [
      ["reaches the point", place(50)],
      ["is past the point", place(51)],
      ["doesn't read", "x.7"],
      ["is of a later rebuild than the page", place(49, 1)],
    ]) {
      it(`ends for good once the place ${name}`, () => {
        SyncStream.syncCursor = cursor;

        assert.isNull(rootIds());
        assert.isNull(LocalDatabase.queryState(KEY));

        SyncStream.syncCursor = place(49);

        assert.isNull(rootIds());
      });
    }

    it("lasts with a place of the page's rebuild", () => {
      PageAnswers.file(page({syncRebuildSeq: 1}));
      SyncStream.syncCursor = place(49, 1);

      assert.deepStrictEqual(rootIds(), ["t2", "t1"]);
    });

    it("compares seqs past what a number holds", () => {
      PageAnswers.file(page({syncPoint: "9007199254740993"}));
      SyncStream.syncCursor = place("9007199254740992");

      assert.deepStrictEqual(rootIds(), ["t2", "t1"]);

      SyncStream.syncCursor = place("9007199254740993");

      assert.isNull(rootIds());
    });
  });

  describe("how long an answer lasts, with no place", () => {
    beforeEach(() => {
      PageAnswers.file(
        page({syncAnswers: {[QuerySpelling.spell(withComments)]: ["t1"]}}),
      );
    });

    it("ends once every type the query reads is complete and final at the point", () => {
      LocalDatabase.markTypesSynced([COMMENT, TASK]);
      LocalDatabase.raiseTypeFinal([TASK], 50);

      assert.deepStrictEqual(rootIds(withComments), ["t1"]);

      LocalDatabase.raiseTypeFinal([COMMENT], 50);

      assert.isNull(rootIds(withComments));
    });

    it("lasts while a type is final only below the point", () => {
      LocalDatabase.markTypesSynced([COMMENT, TASK]);
      LocalDatabase.raiseTypeFinal([COMMENT, TASK], 49);

      assert.deepStrictEqual(rootIds(withComments), ["t1"]);
    });

    it("ends once everything is complete and final at the point", () => {
      LocalDatabase.markAllSynced();
      LocalDatabase.raiseFinal(50);

      assert.isNull(rootIds(withComments));
    });

    // A refill keeps how far the numbers were final, but its rows are still on their way.
    it("lasts while a refill hasn't marked every type the query reads", () => {
      LocalDatabase.markAllSynced();
      LocalDatabase.raiseFinal(50);
      LocalDatabase.beginRefill();
      LocalDatabase.markTypesSynced([TASK]);

      assert.deepStrictEqual(rootIds(withComments), ["t1"]);

      LocalDatabase.markTypesSynced([COMMENT]);

      assert.isNull(rootIds(withComments));
    });

    // The rows stored under other lazy types can be part of a type this bundle syncs whole.
    it("lasts past the point at a place that isn't a whole pot, until the types are complete", () => {
      SyncStream.syncCursor = place(60);
      SyncStream.placeIsWhole = false;
      LocalDatabase.raiseFinal(60);

      assert.deepStrictEqual(rootIds(withComments), ["t1"]);

      LocalDatabase.markTypesSynced([COMMENT, TASK]);

      assert.isNull(rootIds(withComments));
    });

    it("needs no marker of a lazy type", () => {
      globalThis.Hologram.sync.lazyTypes = [COMMENT];
      LocalDatabase.markTypesSynced([TASK]);
      LocalDatabase.raiseFinal(50);

      assert.isNull(rootIds(withComments));
    });
  });

  describe("settle()", () => {
    it("drops an answer the tab has caught up with, so it doesn't come back with the place gone", () => {
      PageAnswers.file(page());
      SyncStream.syncCursor = place(50);

      PageAnswers.settle();
      SyncStream.syncCursor = null;

      assert.isNull(rootIds());
      assert.isNull(LocalDatabase.queryState(KEY));
    });

    it("keeps an answer the tab hasn't caught up with", () => {
      PageAnswers.file(page());
      SyncStream.syncCursor = place(49);

      PageAnswers.settle();
      SyncStream.syncCursor = null;

      assert.deepStrictEqual(rootIds(), ["t2", "t1"]);
    });

    it("drops an answer asked for before whose types are all final", () => {
      PageAnswers.file(page());
      PageAnswers.answer(tasks);
      LocalDatabase.markTypesSynced([TASK]);
      LocalDatabase.raiseTypeFinal([TASK], 50);

      PageAnswers.settle();
      LocalDatabase.beginRefill();

      assert.isNull(rootIds());
    });
  });

  describe("eagerTerms()", () => {
    it("gives none before the query is asked for", () => {
      PageAnswers.file(page());

      assert.deepStrictEqual(PageAnswers.eagerTerms(), []);
    });

    it("gives a query asked for", () => {
      PageAnswers.file(page());
      PageAnswers.answer(tasks);

      assert.deepStrictEqual(PageAnswers.eagerTerms(), [[KEY, tasks]]);
    });

    it("gives no lazy query", () => {
      PageAnswers.file(
        page({syncAnswers: {}, syncLazyKeys: {[KEY]: ["t2", "t1"]}}),
      );

      assert.isNotNull(PageAnswers.answer(tasks));
      assert.deepStrictEqual(PageAnswers.eagerTerms(), []);
    });

    it("gives no query whose answer has ended", () => {
      PageAnswers.file(page());
      PageAnswers.answer(tasks);
      SyncStream.syncCursor = place(50);

      assert.deepStrictEqual(PageAnswers.eagerTerms(), []);
    });
  });

  describe("count()", () => {
    const COUNT_KEY = "MyApp.Tasks/total/{}";

    const counting = (overrides = {}) =>
      page({
        syncAnswers: {},
        syncCountTypes: {[COUNT_KEY]: [COMMENT, TASK]},
        syncCounts: {[COUNT_KEY]: 3},
        ...overrides,
      });

    const count = () => PageAnswers.count(COUNT_KEY);

    beforeEach(() => {
      Replica.adopt({id: "replica-1", token: "token-1"});
    });

    afterEach(() => {
      Replica.reset();
    });

    const confirm = (seq, type = TASK) => {
      const batch = new Batch("cid");

      batch.append({
        entity_id: "t1",
        entity_type: type,
        op: "delete",
        stamp: 1,
      });
      batch.seq = seq;

      PageAnswers.noteConfirmed(batch);
    };

    it("gives the number of the page, zero included", () => {
      PageAnswers.file(counting());

      assert.equal(count(), 3);

      PageAnswers.file(counting({syncCounts: {[COUNT_KEY]: 0}}));

      assert.equal(count(), 0);
    });

    it("gives none for a count no page ran", () => {
      PageAnswers.file(counting());

      assert.isNull(PageAnswers.count("MyApp.Tasks/other/{}"));
    });

    it("keeps it past the types being marked complete", () => {
      PageAnswers.file(counting());
      LocalDatabase.markTypesSynced([COMMENT, TASK]);
      LocalDatabase.markAllSynced();

      assert.equal(count(), 3);
    });

    it("keeps it past a page that didn't run the count", () => {
      PageAnswers.file(counting());
      PageAnswers.file(page());

      assert.equal(count(), 3);
    });

    it("keeps it through a refill", () => {
      PageAnswers.file(counting());
      LocalDatabase.forgetFinal();
      LocalDatabase.forgetVerdicts();
      LocalDatabase.beginRefill();

      assert.equal(count(), 3);
    });

    it("ends for good once the place reaches the point", () => {
      PageAnswers.file(counting());
      SyncStream.syncCursor = place(49);

      assert.equal(count(), 3);

      SyncStream.syncCursor = place(50);

      assert.isNull(count());

      SyncStream.syncCursor = null;

      assert.isNull(count());
    });

    it("ends with no place once every type it reads is complete and final at the point", () => {
      PageAnswers.file(counting());
      LocalDatabase.markTypesSynced([COMMENT, TASK]);
      LocalDatabase.raiseTypeFinal([TASK], 50);

      assert.equal(count(), 3);

      LocalDatabase.raiseTypeFinal([COMMENT], 50);

      assert.isNull(count());
    });

    it("is dropped by settle() once the tab has caught up", () => {
      PageAnswers.file(counting());
      SyncStream.syncCursor = place(50);

      PageAnswers.settle();
      SyncStream.syncCursor = null;

      assert.isNull(count());
    });

    it("gives none while an own pending write names a type it reads", () => {
      PageAnswers.file(counting());
      pend("t1");

      assert.isNull(count());

      Overlay.reset();

      assert.equal(count(), 3);
    });

    it("stands while a write the render read is still pending", () => {
      PageAnswers.file(
        counting({syncApplied: {replicaId: "replica-1", seq: 4}}),
      );

      const batch = pend("t1");
      batch.seq = 4;

      assert.equal(count(), 3);

      batch.seq = 5;

      assert.isNull(count());
    });

    it("goes by no number of another replica's batches", () => {
      PageAnswers.file(
        counting({syncApplied: {replicaId: "another-replica", seq: 4}}),
      );

      confirm(4);

      assert.isNull(count());
    });

    it("isn't touched by an own pending write of another type", () => {
      PageAnswers.file(counting({syncCountTypes: {[COUNT_KEY]: [COMMENT]}}));
      pend("t1");

      assert.equal(count(), 3);
    });

    it("goes once an own write of a type it reads is confirmed", () => {
      PageAnswers.file(counting());
      confirm(1);

      assert.isNull(count());
    });

    it("stays once an own write of another type is confirmed", () => {
      PageAnswers.file(counting({syncCountTypes: {[COUNT_KEY]: [COMMENT]}}));
      confirm(1);

      assert.equal(count(), 3);
    });

    it("stays once a write the render read is confirmed, and goes with a later one", () => {
      PageAnswers.file(
        counting({syncApplied: {replicaId: "replica-1", seq: 4}}),
      );

      confirm(4);

      assert.equal(count(), 3);

      confirm(5);

      assert.isNull(count());
    });

    for (const [name, overrides] of [
      ["reads a lazy type", {}],
      ["names no types", {syncCountTypes: {}}],
      ["is of a page with no answers", {syncAnswers: undefined}],
      ["is of a page the tab has caught up with", {syncPoint: "40"}],
      ["is of a page with another digest", {syncTokensDigest: "digest-2"}],
    ]) {
      it(`keeps none, nor an earlier one, that ${name}`, () => {
        PageAnswers.file(counting());

        assert.equal(count(), 3);

        if (name === "reads a lazy type") {
          globalThis.Hologram.sync.lazyTypes = [COMMENT];
        }

        SyncStream.syncCursor = place(45);
        PageAnswers.file(counting(overrides));

        assert.isNull(count());
      });
    }

    it("is dropped with the counts, and with the rows", () => {
      PageAnswers.file(counting());
      LocalDatabase.dropCounts();

      assert.isNull(count());

      PageAnswers.file(counting());
      LocalDatabase.reset();

      assert.isNull(count());
    });

    it("is dropped when another digest is adopted", () => {
      PageAnswers.file(counting());
      LocalDatabase.adoptSyncTokensDigest("digest-2");

      assert.isNull(count());
    });

    it("tells whether any number still stands", () => {
      assert.isFalse(PageAnswers.hasCounts());

      PageAnswers.file(counting());

      assert.isTrue(PageAnswers.hasCounts());

      SyncStream.syncCursor = place(50);

      assert.isFalse(PageAnswers.hasCounts());
    });
  });

  describe("how many pages are kept", () => {
    const query = (index) => term({skip: index});
    const queryKey = (index) => QuerySpelling.spell(query(index));
    const countKey = (index) => `MyApp.Tasks/total/${index}`;

    // The numbers of the given counts, as mount data has them.
    const counts = (...indexes) => ({
      syncCountTypes: Object.fromEntries(
        indexes.map((index) => [countKey(index), [TASK]]),
      ),
      syncCounts: Object.fromEntries(
        indexes.map((index) => [countKey(index), index]),
      ),
    });

    const answers = (...indexes) => ({
      syncAnswers: Object.fromEntries(
        indexes.map((index) => [queryKey(index), [`t${index}`]]),
      ),
    });

    // Files a page for each number from the first to the last given, each with a query and a count of
    // its own.
    const fileRange = (first, last) => {
      for (let index = first; index <= last; index++) {
        PageAnswers.file(page({...answers(index), ...counts(index)}));
      }
    };

    it("keeps the last 10", () => {
      assert.equal(PageAnswers.MAX_PAGES, 10);
    });

    it("drops the ids and the numbers of the first page once one more is filed", () => {
      fileRange(1, 10);

      assert.deepStrictEqual(rootIds(query(1)), ["t1"]);
      assert.equal(PageAnswers.count(countKey(1)), 1);

      fileRange(11, 11);

      assert.isNull(rootIds(query(1)));
      assert.isNull(LocalDatabase.queryState(queryKey(1)));
      assert.isNull(PageAnswers.count(countKey(1)));

      for (let index = 2; index <= 11; index++) {
        assert.deepStrictEqual(rootIds(query(index)), [`t${index}`]);
        assert.equal(PageAnswers.count(countKey(index)), index);
      }
    });

    it("keeps an answer a later page gave again", () => {
      PageAnswers.file(page({...answers(1, 100), ...counts(1, 100)}));
      fileRange(2, 10);
      PageAnswers.file(page({...answers(1), ...counts(1)}));

      assert.deepStrictEqual(rootIds(query(1)), ["t1"]);
      assert.equal(PageAnswers.count(countKey(1)), 1);
      assert.isNull(rootIds(query(100)));
      assert.isNull(PageAnswers.count(countKey(100)));

      // The page that gave it again is the last one filed, though the query was first kept before.
      fileRange(12, 12);

      assert.deepStrictEqual(rootIds(query(1)), ["t1"]);
      assert.equal(PageAnswers.count(countKey(1)), 1);
      assert.isNull(rootIds(query(2)));
      assert.isNull(PageAnswers.count(countKey(2)));
    });

    it("counts no page whose answers were all given again", () => {
      fileRange(1, 1);

      for (let index = 0; index < 20; index++) {
        fileRange(2, 2);
      }

      assert.deepStrictEqual(rootIds(query(1)), ["t1"]);
      assert.equal(PageAnswers.count(countKey(1)), 1);
    });

    it("counts no page the tab has caught up with", () => {
      SyncStream.syncCursor = place(40);
      PageAnswers.file(page({...answers(1), ...counts(1)}));

      for (let index = 2; index <= 10; index++) {
        PageAnswers.file(
          page({...answers(index), ...counts(index), syncPoint: "45"}),
        );
      }

      SyncStream.syncCursor = place(45);
      fileRange(11, 11);

      assert.deepStrictEqual(rootIds(query(1)), ["t1"]);
      assert.equal(PageAnswers.count(countKey(1)), 1);
    });

    it("counts and drops a page with only numbers", () => {
      PageAnswers.file(page({syncAnswers: {}, ...counts(1)}));
      fileRange(2, 10);

      assert.equal(PageAnswers.count(countKey(1)), 1);

      PageAnswers.file(page({syncAnswers: {}, ...counts(11)}));

      assert.isNull(PageAnswers.count(countKey(1)));
      assert.deepStrictEqual(rootIds(query(2)), ["t2"]);
      assert.equal(PageAnswers.count(countKey(11)), 11);
    });

    it("drops the ids of a lazy query and leaves the answer noted for it alone", () => {
      LocalDatabase.readyQuery(queryKey(1), ["t3"], null);

      PageAnswers.file(
        page({syncAnswers: {}, syncLazyKeys: {[queryKey(1)]: ["t1"]}}),
      );

      fileRange(2, 11);

      assert.isNull(rootIds(query(1)));
      assert.deepStrictEqual(LocalDatabase.queryRootIds(queryKey(1)), ["t3"]);
    });
  });

  describe("what drops the answers", () => {
    beforeEach(() => {
      PageAnswers.file(page());
    });

    it("keeps them when what is final is forgotten and the same digest comes back", () => {
      LocalDatabase.forgetFinal();

      assert.deepStrictEqual(rootIds(), ["t2", "t1"]);

      LocalDatabase.adoptSyncTokensDigest("digest-1");

      assert.deepStrictEqual(rootIds(), ["t2", "t1"]);
    });

    it("keeps them when the verdicts are forgotten and a refill begins", () => {
      LocalDatabase.forgetVerdicts();
      LocalDatabase.beginRefill();

      assert.deepStrictEqual(rootIds(), ["t2", "t1"]);
    });

    it("drops them when another digest is adopted", () => {
      LocalDatabase.adoptSyncTokensDigest("digest-2");

      assert.isNull(rootIds());
      assert.isNull(LocalDatabase.queryState(KEY));
    });

    it("drops them when another digest is adopted after a refill forgot the first", () => {
      LocalDatabase.forgetFinal();
      LocalDatabase.adoptSyncTokensDigest("digest-2");

      assert.isNull(rootIds());
    });

    it("drops them with the rows", () => {
      LocalDatabase.reset();

      assert.isNull(rootIds());
    });
  });

  describe("the rows of the page", () => {
    const rows = (...ids) => ({
      put_entity: {[TASK]: ids.map((id) => ({id, title: id}))},
    });

    // The page, with its rows filed as a mount files them.
    const mounted = (overrides = {}) => {
      const mountData = page({syncRows: rows("t1"), ...overrides});

      Deltas.apply(mountData.syncRows, {
        insertOnly: true,
        logSeq: mountData.syncLogSeq,
        syncTokensDigest: "digest-1",
      });

      PageAnswers.file(mountData);

      return PageAnswers.answer(tasks).page;
    };

    // Files a row the page didn't bring, as the stream does.
    const hold = (id, logSeq) => Deltas.apply(rows(id), {logSeq});

    // Files a row the page brought as the stream sends it once it changed.
    const change = (id, logSeq) =>
      Deltas.apply({put_entity: {[TASK]: [{id, title: "changed"}]}}, {logSeq});

    describe("changedIds()", () => {
      it("gives a row it answered with only once changed after its rows were read", () => {
        const {changedIds} = mounted();

        hold("t1", 60);

        assert.deepStrictEqual(changedIds(TASK, ["t1"]), []);

        change("t1", 61);

        assert.deepStrictEqual(changedIds(TASK, ["t1"]), ["t1"]);
      });

      it("gives any other row once changed after the point", () => {
        const {changedIds} = mounted();

        hold("t2", 50);
        hold("t3", 51);

        assert.deepStrictEqual(changedIds(TASK, ["t1"]), ["t3"]);
      });

      it("gives a row it brought for another query only once changed after its rows were read", () => {
        const {changedIds} = mounted();

        assert.deepStrictEqual(changedIds(TASK, []), []);

        change("t1", 61);

        assert.deepStrictEqual(changedIds(TASK, []), ["t1"]);
      });

      it("gives no row with no known seq", () => {
        const {changedIds} = mounted();

        hold("t2", null);

        assert.deepStrictEqual(changedIds(TASK, ["t1"]), []);
      });

      it("gives a row changed after the point on a page with no rows", () => {
        const {changedIds} = mounted({syncLogSeq: null, syncRows: {}});

        hold("t2", 50);
        hold("t3", 51);

        assert.deepStrictEqual(changedIds(TASK, []), ["t3"]);
      });

      it("goes by the seqs known before through a refill that forgets them", () => {
        const {changedIds} = mounted();

        hold("t2", 10);
        hold("t3", 51);
        LocalDatabase.beginRefill();
        LocalDatabase.forgetFinal();

        assert.deepStrictEqual(changedIds(TASK, ["t1"]), ["t3"]);
      });
    });

    describe("isAnswered()", () => {
      it("holds for a row the page brought", () => {
        assert.isTrue(mounted().isAnswered(TASK, "t1"));
      });

      it("holds for a row changed last when the page's rows were read", () => {
        const {isAnswered} = mounted();

        LocalDatabase.noteLogSeq(TASK, "t1", 60);

        assert.isTrue(isAnswered(TASK, "t1"));
      });

      it("doesn't hold for a row changed since", () => {
        const {isAnswered} = mounted();

        change("t1", 61);

        assert.isFalse(isAnswered(TASK, "t1"));
      });

      it("doesn't hold for a row with no known seq", () => {
        const {isAnswered} = mounted();

        LocalDatabase.noteLogSeq(TASK, "t1", null);

        assert.isFalse(isAnswered(TASK, "t1"));
      });

      it("doesn't hold on a page that names no seq", () => {
        const {isAnswered} = mounted({syncLogSeq: null});

        LocalDatabase.noteLogSeq(TASK, "t1", 10);

        assert.isFalse(isAnswered(TASK, "t1"));
      });

      it("doesn't hold for a row a pending write names", () => {
        const {isAnswered} = mounted();

        pend("t1");

        assert.isFalse(isAnswered(TASK, "t1"));
      });

      it("doesn't hold for a left out row", () => {
        const {isAnswered, isLeftOut} = mounted();

        hold("t2", 10);

        assert.isTrue(isLeftOut(TASK, "t2"));
        assert.isFalse(isAnswered(TASK, "t2"));
      });

      it("holds through a refill that forgets the seqs", () => {
        const {isAnswered} = mounted();

        LocalDatabase.beginRefill();
        LocalDatabase.forgetFinal();

        assert.isTrue(isAnswered(TASK, "t1"));
      });

      it("doesn't hold for a row an answer changed during such a refill", () => {
        const {isAnswered} = mounted();

        LocalDatabase.beginRefill();
        LocalDatabase.forgetFinal();
        LocalDatabase.markAnswered(TASK, "t1");

        assert.isFalse(isAnswered(TASK, "t1"));
      });

      it("holds for a row the server sent again as it was", () => {
        const {changedIds, isAnswered} = mounted();

        hold("t1", 61);

        assert.isTrue(isAnswered(TASK, "t1"));
        assert.deepStrictEqual(changedIds(TASK, ["t1"]), []);
      });

      it("holds for a row such a refill sent again as it was", () => {
        const {changedIds, isAnswered} = mounted();

        LocalDatabase.beginRefill();
        LocalDatabase.forgetFinal();
        hold("t1", 61);

        assert.isTrue(isAnswered(TASK, "t1"));
        assert.deepStrictEqual(changedIds(TASK, ["t1"]), []);

        // The stream was cut, and the next one refills again.
        LocalDatabase.beginRefill();
        LocalDatabase.forgetFinal();

        assert.isTrue(isAnswered(TASK, "t1"));
      });

      it("doesn't hold for a row an answer changed after it was sent again as it was", () => {
        const {isAnswered} = mounted();

        hold("t1", 61);
        LocalDatabase.markAnswered(TASK, "t1");

        assert.isFalse(isAnswered(TASK, "t1"));
      });

      it("doesn't hold for a row such a refill sent changed with no seq", () => {
        const {isAnswered} = mounted();

        LocalDatabase.beginRefill();
        LocalDatabase.forgetFinal();
        change("t1", null);

        assert.isFalse(isAnswered(TASK, "t1"));

        // The stream was cut, and the next one refills again.
        LocalDatabase.beginRefill();

        assert.isFalse(isAnswered(TASK, "t1"));
      });

      it("tells the types apart", () => {
        const {isAnswered} = mounted();

        LocalDatabase.putRow(COMMENT, {id: "t1", title: "t1"});
        LocalDatabase.noteLogSeq(COMMENT, "t1", 10);

        assert.isFalse(isAnswered(COMMENT, "t1"));
      });
    });

    describe("copyRead() and noteTold()", () => {
      // Whether the page's answer still stands for its row t1, held as `before` with the comments
      // `had`, once the server sent `after` of it.
      const stands = (before, had, after) => {
        const {isAnswered} = mounted();

        const put = (values, logSeq) =>
          Deltas.apply(
            {put_entity: {[TASK]: [{id: "t1", title: "t1", ...values}]}},
            {logSeq},
          );

        put(had === null ? before : {...before, comments: had}, 40);
        put(after, 61);

        return isAnswered(TASK, "t1");
      };

      for (const [what, before, had, after] of [
        [
          "the same set in another order",
          {},
          ["a", "b"],
          {comments: ["b", "a"]},
        ],
        ["a set the server left out", {}, ["a"], {}],
        [
          "other verdicts",
          {$verdicts: {x: true}},
          null,
          {$verdicts: {x: false}},
        ],
        ["the same map", {meta: {a: [1]}}, null, {meta: {a: [1]}}],
        [
          "the same revisions",
          {$revisions: {title: 1}},
          null,
          {$revisions: {title: 1}},
        ],
      ]) {
        it(`takes a row with ${what} for the same`, () => {
          assert.isTrue(stands(before, had, after));
        });
      }

      for (const [what, before, had, after] of [
        ["an added target", {}, ["a"], {comments: ["a", "b"]}],
        ["a removed target", {}, ["a", "b"], {comments: ["a"]}],
        ["another target", {}, ["a"], {comments: ["b"]}],
        ["a set not known before", {}, null, {comments: []}],
        ["another map", {meta: {a: [1]}}, null, {meta: {a: [2]}}],
        ["a field gone", {meta: 1}, null, {}],
        [
          "another revision of the same value",
          {$revisions: {title: 1}},
          null,
          {$revisions: {title: 2}},
        ],
      ]) {
        it(`takes a row with ${what} for a changed one`, () => {
          assert.isFalse(stands(before, had, after));
        });
      }

      describe("of a row a refill took a related row of", () => {
        const put = (comments, logSeq) =>
          Deltas.apply(
            {put_entity: {[TASK]: [{comments, id: "t1", title: "t1"}]}},
            {logSeq},
          );

        const refill = () => {
          LocalDatabase.beginRefill();
          LocalDatabase.forgetFinal();
        };

        it("takes the row sent with what is left for a changed one", () => {
          const {isAnswered} = mounted();

          put(["a"], 40);
          refill();
          LocalDatabase.deleteFact(TASK, "comments", "t1", "a");
          put([], 61);

          assert.isFalse(isAnswered(TASK, "t1"));
        });

        it("takes it for the same again in a later refill, once sent as of before the render", () => {
          const {isAnswered} = mounted();

          put(["a"], 40);
          refill();
          LocalDatabase.deleteFact(TASK, "comments", "t1", "a");
          put([], 55);
          refill();
          put([], 61);

          assert.isTrue(isAnswered(TASK, "t1"));
        });
      });

      // The page left t1 out of the tasks with no comments, because of c1.
      it("takes a row sent again as it was for a changed one once a related row of it is dropped", () => {
        const {changedIds, isAnswered} = mounted({syncAnswers: {[KEY]: []}});

        const put = (comments, logSeq) =>
          Deltas.apply(
            {put_entity: {[TASK]: [{comments, id: "t1", title: "t1"}]}},
            {logSeq},
          );

        put(["c1"], 40);
        put(["c1"], 61);

        assert.isTrue(isAnswered(TASK, "t1"));

        Deltas.apply({unsync_entity: {[COMMENT]: ["c1"]}}, {logSeq: 62});
        put([], 62);

        assert.isFalse(isAnswered(TASK, "t1"));
        assert.deepStrictEqual(changedIds(TASK, []), ["t1"]);
      });

      describe("of a row whose set of an inverse moves from the other side", () => {
        const LABEL = "MyApp.Label";

        const put = (labels, logSeq) =>
          Deltas.apply(
            {put_entity: {[TASK]: [{id: "t1", labels, title: "t1"}]}},
            {logSeq},
          );

        // The page, with its row t1 sent again as it was, under the given labels.
        const sentAgain = (labels) => {
          const {isAnswered} = mounted();

          Deltas.apply(
            {
              put_entity: {
                [LABEL]: [{id: "l1", tasks: labels.length ? ["t1"] : []}],
              },
            },
            {logSeq: 40},
          );

          put(labels, 40);
          put(labels, 61);

          assert.isTrue(isAnswered(TASK, "t1"));

          return isAnswered;
        };

        beforeEach(() => {
          globalThis.Hologram.sync.model = {
            [LABEL]: entry({tasks: {toMany: true, type: TASK}}),
            [TASK]: {
              ...entry(),
              inverses: {
                labels: {forward: "tasks", reference: false, type: LABEL},
              },
            },
          };

          Model.reset();
        });

        it("takes it for a changed one once a pair is added", () => {
          const isAnswered = sentAgain([]);

          LocalDatabase.addFact(LABEL, "tasks", "l1", "t1");

          assert.isFalse(isAnswered(TASK, "t1"));
        });

        it("takes it for a changed one once a pair is removed", () => {
          const isAnswered = sentAgain(["l1"]);

          LocalDatabase.deleteFact(LABEL, "tasks", "l1", "t1");

          assert.isFalse(isAnswered(TASK, "t1"));
        });

        it("takes it for a changed one once the set is worked out another way", () => {
          const isAnswered = sentAgain(["l1", "l2"]);

          LocalDatabase.markTypesSynced([LABEL]);
          LocalDatabase.workOutConfirmedInverses({[TASK]: ["t1"]});

          assert.deepStrictEqual(
            [...LocalDatabase.baseTargetIds(TASK, "labels", "t1")],
            ["l1"],
          );

          assert.isFalse(isAnswered(TASK, "t1"));
        });
      });

      it("notes what is told of a row for a page that came after another row did", () => {
        mounted();
        hold("t1", 61);

        const {isAnswered} = mounted({syncLogSeq: 65, syncPoint: "55"});

        hold("t1", 70);

        assert.isTrue(isAnswered(TASK, "t1"));
      });

      it("gives no copy of a row no page brought", () => {
        mounted();
        hold("t2", 10);

        assert.isNull(PageAnswers.copyRead(TASK, "t2"));
      });

      it("gives no copy once no answer of the page is kept", () => {
        mounted();
        SyncStream.syncCursor = place(50);
        PageAnswers.settle();

        assert.isNull(PageAnswers.copyRead(TASK, "t1"));
      });
    });

    describe("isForeignInverse()", () => {
      beforeEach(() => {
        globalThis.Hologram.sync.model[TASK].inverses = {
          blocked: {
            forward: "blockers",
            reference: false,
            sort: [],
            toMany: true,
            type: TASK,
          },
        };

        Model.reset();
      });

      it("holds for a name the page's server reverses something else under", () => {
        const {isForeignInverse} = mounted({
          syncInverses: {[TASK]: {blocked: [TASK, "duplicates"]}},
        });

        assert.isTrue(isForeignInverse(TASK, "blocked"));
      });

      it("doesn't hold for a name it reverses the same under", () => {
        const {isForeignInverse} = mounted({
          syncInverses: {[TASK]: {blocked: [TASK, "blockers"]}},
        });

        assert.isFalse(isForeignInverse(TASK, "blocked"));
      });

      it("doesn't hold for a page that says nothing of its inverses", () => {
        const {isForeignInverse} = mounted();

        assert.isFalse(isForeignInverse(TASK, "blocked"));
      });
    });

    describe("isLeftOut()", () => {
      it("doesn't hold for a row the page brought", () => {
        const {isLeftOut} = mounted();

        LocalDatabase.noteLogSeq(TASK, "t1", 10);

        assert.isFalse(isLeftOut(TASK, "t1"));
      });

      it("holds for a row whose seq is at the point", () => {
        const {isLeftOut} = mounted();

        hold("t2", 50);

        assert.isTrue(isLeftOut(TASK, "t2"));
      });

      it("doesn't hold for a row whose seq is above the point", () => {
        const {isLeftOut} = mounted();

        hold("t2", 51);

        assert.isFalse(isLeftOut(TASK, "t2"));
      });

      it("goes by a known seq for a row awaiting a refill's word", () => {
        const {isLeftOut} = mounted();

        hold("t2", 51);
        LocalDatabase.markCarried(TASK, "t2");

        assert.isFalse(isLeftOut(TASK, "t2"));
      });

      it("holds for a row with no known seq that awaits a refill's word", () => {
        const {isLeftOut} = mounted();

        hold("t2", null);
        LocalDatabase.beginRefill();

        assert.isTrue(isLeftOut(TASK, "t2"));
      });

      it("doesn't hold for a row with no known seq that awaits nothing", () => {
        const {isLeftOut} = mounted();

        hold("t2", null);

        assert.isFalse(isLeftOut(TASK, "t2"));
      });

      it("tells older rows from newer ones through a refill that forgets the seqs", () => {
        const {isLeftOut} = mounted();

        hold("t2", 50);
        hold("t3", 51);

        LocalDatabase.beginRefill();
        LocalDatabase.forgetFinal();

        assert.isTrue(isLeftOut(TASK, "t2"));
        assert.isFalse(isLeftOut(TASK, "t3"));
      });

      it("doesn't hold for a row an answer filed during a fill", () => {
        const {isLeftOut} = mounted();

        LocalDatabase.markAnswered(TASK, "t2");
        LocalDatabase.putRow(TASK, {id: "t2", title: "t2"});
        LocalDatabase.markPromoted(TASK, "t2", 1);

        assert.isFalse(isLeftOut(TASK, "t2"));

        LocalDatabase.beginRefill();

        assert.isFalse(isLeftOut(TASK, "t2"));
      });

      it("doesn't hold for a row an answer filed during a fill, before the page came", () => {
        LocalDatabase.beginRefill();
        LocalDatabase.markAnswered(TASK, "t2");
        LocalDatabase.putRow(TASK, {id: "t2", title: "t2"});
        LocalDatabase.markPromoted(TASK, "t2", 1);

        const {isLeftOut} = mounted();

        assert.isFalse(isLeftOut(TASK, "t2"));
      });

      it("holds for another row awaiting the fill's word as the page came", () => {
        hold("t2", null);
        LocalDatabase.beginRefill();

        const {isLeftOut} = mounted();

        assert.isTrue(isLeftOut(TASK, "t2"));
      });

      it("holds for a row an answer filed before the page, with no fill running", () => {
        LocalDatabase.markAnswered(TASK, "t2");
        LocalDatabase.putRow(TASK, {id: "t2", title: "t2"});

        const {isLeftOut} = mounted();

        LocalDatabase.beginRefill();

        assert.isTrue(isLeftOut(TASK, "t2"));
      });

      it("doesn't hold for a row a pending write names", () => {
        const {isLeftOut} = mounted();

        hold("t2", 10);
        pend("t2");

        assert.isFalse(isLeftOut(TASK, "t2"));
      });

      it("holds for every older row on a page with no rows", () => {
        const {isLeftOut} = mounted({syncLogSeq: null, syncRows: {}});

        hold("t2", 10);

        assert.isTrue(isLeftOut(TASK, "t2"));
      });
    });
  });
});
