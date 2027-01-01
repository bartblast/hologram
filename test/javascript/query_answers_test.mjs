"use strict";

import {
  assert,
  defineRuntimeGlobals,
  registerWebApis,
  sinon,
} from "./support/helpers.mjs";

import Batch from "../../assets/js/batch.mjs";
import Batches from "../../assets/js/batches.mjs";
import DataLayer from "../../assets/js/data_layer.mjs";
import Deltas from "../../assets/js/deltas.mjs";
import Durability from "../../assets/js/durability.mjs";
import LazyQueries from "../../assets/js/lazy_queries.mjs";
import LocalDatabase from "../../assets/js/local_database.mjs";
import Model from "../../assets/js/model.mjs";
import Overlay from "../../assets/js/overlay.mjs";
import PageAnswers from "../../assets/js/page_answers.mjs";
import QueryAnswers from "../../assets/js/query_answers.mjs";
import QueryKernel from "../../assets/js/query_kernel.mjs";
import QuerySpelling from "../../assets/js/query_spelling.mjs";
import Replica from "../../assets/js/replica.mjs";
import SyncStream from "../../assets/js/sync_stream.mjs";

defineRuntimeGlobals();
registerWebApis();

describe("QueryAnswers", () => {
  const COMMENT = "MyApp.Comment";
  const TASK = "MyApp.Task";

  let originalPlace, originalPlaceIsWhole, originalSync;

  const term = (overrides = {}) => ({
    cardinality: "set",
    entity: TASK,
    filter: [["done", "==", false]],
    include: {},
    skip: null,
    sort: [["title", "asc"]],
    take: null,
    ...overrides,
  });

  const open = term();

  const unblocked = term({
    filter: [
      {
        filter: [["done", "==", false]],
        quantifier: "none",
        source: ["blockers"],
      },
    ],
  });

  const withComments = term({
    include: {
      comments: term({entity: COMMENT, filter: [], sort: [["id", "asc"]]}),
    },
  });

  const row = (id, overrides = {}) => ({
    done: false,
    id,
    title: id,
    ...overrides,
  });

  const place = (seq) => `${seq}.7.1700000000000000.digest-1.p0.t0.0`;

  // Mounts a page rendered at the given point, which brought the given tasks and answered each given
  // [term, ids] pair.
  const mount = (point, tasks, answers, overrides = {}) =>
    DataLayer.ingestMountData({
      actorKey: LocalDatabase.actorKey,
      syncAnswers: Object.fromEntries(
        answers.map(([queried, ids]) => [QuerySpelling.spell(queried), ids]),
      ),
      syncLogSeq: tasks.length === 0 ? null : point,
      syncPoint: String(point),
      syncPolicyDigest: "p0",
      syncRebuildSeq: 0,
      syncRows: tasks.length === 0 ? {} : {put_entity: {[TASK]: tasks}},
      syncTokensDigest: "digest-1",
      ...overrides,
    });

  const record = (held, facts = {}, type = TASK) => ({
    facts,
    id: held.id,
    logSeq: 10,
    row: held,
    type,
  });

  // Takes up a store last brought up to the place 10.
  const restore = (records, leads = true) => {
    LocalDatabase.restore(records, 10, place(10), leads, "digest-1");
    SyncStream.syncCursor = place(10);
  };

  // Files a row as the stream sends it.
  const hear = (held, logSeq) => {
    LocalDatabase.putRow(TASK, held);
    LocalDatabase.noteLogSeq(TASK, held.id, logSeq);
  };

  const push = (write) => {
    const batch = new Batch("cid");

    batch.append({
      entity_type: TASK,
      stamp: 1_756_100_000_123 * 1000,
      ...write,
    });

    Overlay.push(batch);

    return batch;
  };

  const create = (id, overrides = {}) => {
    const {id: _id, ...data} = row(id, overrides);

    return push({entity_id: id, new_data: data, op: "create"});
  };

  const update = (id, data) =>
    push({entity_id: id, new_data: data, op: "update"});

  const ids = (nodes) => nodes.map((node) => node.row.id);
  const shown = (queried = open) => ids(QueryAnswers.eager(queried));

  beforeEach(() => {
    originalPlace = SyncStream.syncCursor;
    originalPlaceIsWhole = SyncStream.placeIsWhole;
    originalSync = globalThis.Hologram.sync;

    const entry = (attributes, relationships = {}) => ({
      attributes: {id: "id", ...attributes},
      constraints: {},
      defaults: {},
      enumValues: {},
      frameworkFields: [],
      relationships,
      serverOnly: [],
    });

    globalThis.Hologram.sync = {
      lazyTypes: [],
      model: {
        [COMMENT]: entry({body: "string"}),
        [TASK]: entry(
          {done: "boolean", title: "string"},
          {
            blockers: {toMany: true, type: TASK},
            comments: {toMany: true, type: COMMENT},
            parent: {toMany: false, type: TASK},
          },
        ),
      },
      syncedTypes: [COMMENT, TASK],
    };

    SyncStream.syncCursor = null;
    SyncStream.placeIsWhole = false;

    Model.reset();
    Deltas.reset();
    Overlay.reset();
    LazyQueries.reset();
    LocalDatabase.reset();
  });

  afterEach(() => {
    sinon.restore();

    globalThis.Hologram.sync = originalSync;
    SyncStream.syncCursor = originalPlace;
    SyncStream.placeIsWhole = originalPlaceIsWhole;

    Model.reset();
    Deltas.reset();
    Overlay.reset();
    LazyQueries.reset();
    LocalDatabase.reset();
  });

  describe("eager() - a page over an older store", () => {
    for (const leads of [true, false]) {
      it(`answers only the page's rows in a tab that ${leads ? "leads" : "follows"}`, () => {
        mount(50, [row("kept")], [[open, ["kept"]]]);
        restore(
          ["deleted", "done", "kept"].map((id) => record(row(id))),
          leads,
        );

        assert.deepStrictEqual(shown(), ["kept"]);
      });
    }

    it("answers no row for a page that found none", () => {
      mount(50, [], [[open, []]]);
      restore([record(row("deleted"))]);

      assert.deepStrictEqual(shown(), []);
    });

    it("answers a query of one row with the page's", () => {
      const first = term({cardinality: "one"});

      mount(50, [row("b")], [[first, ["b"]]]);
      restore([record(row("a")), record(row("b"))]);

      assert.equal(QueryAnswers.eager(first).row.id, "b");
    });

    it("keeps a task a stored blocker, deleted since, would rule out", () => {
      mount(50, [row("task")], [[unblocked, ["task"]]]);

      restore([
        record(row("blocker"), {blockers: ["task"]}),
        record(row("task"), {blockers: ["blocker"]}),
      ]);

      assert.deepStrictEqual(ids(QueryKernel.run(unblocked)), []);
      assert.deepStrictEqual(shown(unblocked), ["task"]);
    });

    it("leaves out a task that is on the page for another query", () => {
      const all = term({filter: []});

      mount(
        50,
        [row("ready"), row("blocked")],
        [
          [all, ["blocked", "ready"]],
          [unblocked, ["ready"]],
        ],
      );

      assert.deepStrictEqual(shown(unblocked), ["ready"]);
      assert.deepStrictEqual(shown(all), ["blocked", "ready"]);
    });

    it("leaves such a task out though the log was past the point as the page's rows were read", () => {
      const all = term({filter: []});

      mount(
        50,
        [row("blocked"), row("blocker")],
        [
          [all, ["blocked", "blocker"]],
          [unblocked, ["blocker"]],
        ],
        {syncLogSeq: 60},
      );

      // The page doesn't say which task blocks which, so the held rows alone match both.
      assert.deepStrictEqual(ids(QueryKernel.run(unblocked)), [
        "blocked",
        "blocker",
      ]);

      assert.deepStrictEqual(shown(unblocked), ["blocker"]);
    });

    it("answers the second page of a list in a fresh browser", () => {
      const second = term({skip: 2, take: 2});

      mount(50, [row("c"), row("d")], [[second, ["c", "d"]]]);

      assert.deepStrictEqual(shown(second), ["c", "d"]);
    });

    it("lets no stored row into a window", () => {
      const first = term({take: 2});

      mount(50, [row("b"), row("c")], [[first, ["b", "c"]]]);
      restore(["a", "b", "c"].map((id) => record(row(id))));

      assert.deepStrictEqual(shown(first), ["b", "c"]);
    });

    it("leaves out the related rows the page left out", () => {
      mount(50, [], [[withComments, ["task"]]], {
        syncLogSeq: 50,
        syncRows: {
          put_entity: {
            [COMMENT]: [{body: "new", id: "c1"}],
            [TASK]: [row("task")],
          },
        },
      });

      restore([
        record({body: "old", id: "c1"}, {}, COMMENT),
        record({body: "deleted", id: "c2"}, {}, COMMENT),
        record(row("task"), {comments: ["c1", "c2"]}),
      ]);

      const [node] = QueryAnswers.eager(withComments);

      assert.deepStrictEqual(ids(node.includes.comments), ["c1"]);
    });

    describe("a page whose server reverses something else under an inverse's name", () => {
      const withBlocked = term({
        include: {
          blocked: term({filter: [], sort: [["id", "asc"]]}),
        },
      });

      const blockedOf = () =>
        ids(QueryAnswers.eager(withBlocked)[0].includes.blocked);

      beforeEach(() => {
        const {model} = globalThis.Hologram.sync;

        model[TASK].inverses = {
          blocked: {
            forward: "blockers",
            reference: false,
            sort: [],
            toMany: true,
            type: TASK,
          },
        };

        Model.reset();

        restore([
          record(row("t1"), {blocked: ["t2"]}),
          record(row("t2", {done: true}), {blockers: ["t1"]}),
        ]);
      });

      it("keeps the related rows held under this build's meaning", () => {
        mount(20, [row("t1", {blocked: []})], [[withBlocked, ["t1"]]], {
          syncInverses: {[TASK]: {blocked: [TASK, "duplicates"]}},
        });

        assert.deepStrictEqual(blockedOf(), ["t2"]);
      });

      it("leaves out the ones the page left out when it means the same", () => {
        mount(20, [row("t1", {blocked: []})], [[withBlocked, ["t1"]]], {
          syncInverses: {[TASK]: {blocked: [TASK, "blockers"]}},
        });

        assert.deepStrictEqual(blockedOf(), []);
      });
    });

    it("keeps the related rows of a row on the page for another query", () => {
      // No query of the page asked for its comments, so the page says nothing of them.
      const one = term({cardinality: "one", filter: [["id", "==", "task"]]});

      mount(50, [row("task")], [[one, ["task"]]]);

      restore([
        record({body: "stored", id: "c1"}, {}, COMMENT),
        record(row("task"), {comments: ["c1"]}),
      ]);

      const [node] = QueryAnswers.eager(withComments);

      assert.deepStrictEqual(ids(node.includes.comments), ["c1"]);
    });

    for (const reason of ["policy_digest", "retention"]) {
      it(`answers only the page's rows through a refill (${reason})`, () => {
        sinon.stub(Durability, "clear").resolves();
        sinon.stub(SyncStream, "scheduleRender");

        mount(50, [row("kept")], [[open, ["kept"]]]);
        restore([record(row("deleted")), record(row("kept"))]);
        SyncStream.receiveFrame("sync_resync", {reason});

        assert.isNull(SyncStream.syncCursor);
        assert.deepStrictEqual(shown(), ["kept"]);
      });
    }
  });

  describe("eager() - later pages", () => {
    beforeEach(() => {
      mount(50, [row("a"), row("b")], [[open, ["a", "b"]]]);
      restore([record(row("a")), record(row("b"))]);
    });

    it("answers with the rows of a page opened in a tab that's behind", () => {
      mount(60, [row("b")], [[open, ["b"]]]);

      assert.deepStrictEqual(shown(), ["b"]);
    });

    it("answers with them again on a page Back returns to", () => {
      const done = term({filter: [["done", "==", true]]});

      mount(60, [row("b")], [[open, ["b"]]]);
      mount(70, [], [[done, []]]);
      DataLayer.leavePage();

      assert.deepStrictEqual(shown(), ["b"]);
      assert.deepStrictEqual(shown(done), []);
    });

    it("reads every held row after a page that names no answers", () => {
      mount(60, [row("b")], [], {syncAnswers: undefined});

      assert.deepStrictEqual(shown(), ["a", "b"]);
    });

    it("reads every held row for a query no page ran", () => {
      mount(60, [row("b")], [[open, ["b"]]]);

      assert.deepStrictEqual(shown(term({filter: []})), ["a", "b"]);
    });

    it("reads every held row once the place reaches the point", () => {
      mount(60, [row("b")], [[open, ["b"]]]);
      SyncStream.syncCursor = place(60);
      SyncStream.placeIsWhole = true;

      assert.deepStrictEqual(shown(), ["a", "b"]);
    });

    it("counts every held row", () => {
      mount(60, [row("b")], [[open, ["b"]]]);

      assert.equal(QueryAnswers.eager(term({cardinality: "count"})), 2);
    });
  });

  describe("eager() - rows changed after the page's render", () => {
    beforeEach(() => {
      mount(50, [row("b"), row("d")], [[open, ["b", "d"]]]);
      restore(["b", "d", "stale"].map((id) => record(row(id))));
    });

    it("adds one that matches where the order puts it", () => {
      hear(row("c"), 51);

      assert.deepStrictEqual(shown(), ["b", "c", "d"]);
    });

    it("adds none that doesn't match", () => {
      hear(row("c", {done: true}), 51);

      assert.deepStrictEqual(shown(), ["b", "d"]);
    });

    it("adds none the render read", () => {
      hear(row("c"), 50);

      assert.deepStrictEqual(shown(), ["b", "d"]);
    });

    it("drops one of the page's that no longer matches", () => {
      hear(row("b", {done: true}), 51);

      assert.deepStrictEqual(shown(), ["d"]);
    });

    it("moves one of the page's whose place in the order changed", () => {
      hear(row("b", {title: "z"}), 51);

      assert.deepStrictEqual(shown(), ["d", "b"]);
    });

    it("keeps it added through a refill that forgets the seqs", () => {
      hear(row("c"), 51);
      LocalDatabase.beginRefill();
      LocalDatabase.forgetFinal();

      assert.deepStrictEqual(shown(), ["b", "c", "d"]);
    });
  });

  describe("eager() - rows the server sends again", () => {
    // Sends rows the way the stream does, under the given end of the log.
    const send = (deltas, logSeq = 60) => Deltas.apply(deltas, {logSeq});

    const task = {...row("task"), blockers: ["blocker"], comments: []};

    // The page answered with the task, since its only blocker was closed before the render.
    const mountOverBlocker = () => {
      mount(50, [row("task")], [[unblocked, ["task"]]]);

      restore([
        record(row("blocker"), {blockers: ["task"]}),
        record(row("task"), {blockers: ["blocker"], comments: []}),
      ]);
    };

    it("keeps a task sent again as it was in a catch-up, though a stale blocker is held", () => {
      mountOverBlocker();
      send({put_entity: {[TASK]: [task]}});

      assert.equal(LocalDatabase.logSeq(TASK, "task"), 60);
      assert.deepStrictEqual(shown(unblocked), ["task"]);
    });

    it("keeps one sent again as it was in a refill", () => {
      sinon.stub(Durability, "clear").resolves();
      sinon.stub(SyncStream, "scheduleRender");

      mountOverBlocker();
      SyncStream.receiveFrame("sync_resync", {reason: "retention"});
      send({put_entity: {[TASK]: [task]}});

      assert.deepStrictEqual(shown(unblocked), ["task"]);
    });

    it("keeps one sent again as it was more than once", () => {
      mountOverBlocker();
      send({put_entity: {[TASK]: [task]}}, 60);
      send({put_entity: {[TASK]: [task]}}, 70);

      assert.deepStrictEqual(shown(unblocked), ["task"]);
    });

    it("drops one sent again with a changed field", () => {
      mount(50, [row("b"), row("d")], [[open, ["b", "d"]]]);
      restore(["b", "d"].map((id) => record(row(id))));
      send({put_entity: {[TASK]: [row("b", {done: true}), row("d")]}});

      assert.deepStrictEqual(shown(), ["d"]);
    });

    it("drops one sent again with an added blocker", () => {
      mount(50, [row("task")], [[unblocked, ["task"]]]);

      restore([
        record(row("blocker"), {blockers: []}),
        record(row("task"), {blockers: [], comments: []}),
      ]);

      send({put_entity: {[TASK]: [task]}});

      assert.deepStrictEqual(shown(unblocked), []);
    });

    it("drops one given a blocker after it was sent again as it was", () => {
      mount(50, [row("task")], [[unblocked, ["task"]]]);

      restore([
        record(row("blocker"), {blockers: []}),
        record(row("task"), {blockers: [], comments: []}),
      ]);

      send({put_entity: {[TASK]: [{...task, blockers: []}]}});

      send(
        {
          put_relationship: {
            [TASK]: [
              {id: "task", relationship: "blockers", target_id: "blocker"},
            ],
          },
        },
        61,
      );

      assert.deepStrictEqual(shown(unblocked), []);
    });

    it("leaves out the related rows the page left out of a row sent again as it was", () => {
      mount(50, [row("task")], [[withComments, ["task"]]]);

      restore([
        record({body: "deleted", id: "c1"}, {}, COMMENT),
        record(row("task"), {blockers: [], comments: ["c1"]}),
      ]);

      send({
        put_entity: {
          [TASK]: [{...row("task"), blockers: [], comments: ["c1"]}],
        },
      });

      const [node] = QueryAnswers.eager(withComments);

      assert.deepStrictEqual(ids(node.includes.comments), []);
    });
  });

  describe("eager() - this client's own writes", () => {
    beforeEach(() => {
      mount(50, [row("b"), row("d")], [[open, ["b", "d"]]]);
      restore(["b", "d", "stale"].map((id) => record(row(id))));
    });

    it("adds a row one created", () => {
      create("c");

      assert.deepStrictEqual(shown(), ["b", "c", "d"]);
    });

    it("keeps it once the write is confirmed", () => {
      const batch = create("c");

      assert.deepStrictEqual(shown(), ["b", "c", "d"]);

      Overlay.promote(batch, {}, {});

      assert.deepStrictEqual(shown(), ["b", "c", "d"]);
    });

    it("drops it once the write is refused", () => {
      const batch = create("c");

      assert.deepStrictEqual(shown(), ["b", "c", "d"]);

      Overlay.remove(batch);

      assert.deepStrictEqual(shown(), ["b", "d"]);
    });

    it("drops a row one changed out of the query", () => {
      update("b", {done: true});

      assert.deepStrictEqual(shown(), ["d"]);
    });

    it("moves a row one changed the place of", () => {
      update("b", {title: "z"});

      assert.deepStrictEqual(shown(), ["d", "b"]);
    });

    it("adds no stored row one changed without making it match", () => {
      update("stale", {title: "a"});

      assert.deepStrictEqual(shown(), ["b", "d"]);
    });

    it("drops a row one deleted", () => {
      push({entity_id: "b", op: "delete"});

      assert.deepStrictEqual(shown(), ["d"]);
    });

    // A tab resumed from a stored place holds every type whole before it hears any marker.
    it("adds a row one made match through its related rows", () => {
      mount(50, [row("b")], [[unblocked, ["b"]]]);

      LocalDatabase.addFact(TASK, "blockers", "stale", "d");
      SyncStream.placeIsWhole = true;
      update("d", {done: true});

      assert.deepStrictEqual(shown(unblocked), ["b", "stale"]);
    });

    it("lists no row one reopened whose parent isn't held, under a whole place", () => {
      const all = term({filter: []});

      const underOpen = term({
        filter: [
          ["done", "==", false],
          {
            filter: [["title", "==", "closed"]],
            quantifier: "none",
            source: ["parent"],
          },
        ],
      });

      // The parent was closed after the place, and the page didn't bring it.
      mount(
        60,
        [row("ok"), row("t", {done: true, parent_id: "closed"})],
        [
          [all, ["ok", "t"]],
          [underOpen, ["ok"]],
        ],
      );

      SyncStream.placeIsWhole = true;
      update("t", {done: false});

      assert.deepStrictEqual(shown(underOpen), ["ok"]);
    });

    describe("read by the render of a later page", () => {
      beforeEach(() => {
        Replica.adopt({id: "replica-1", token: "token-1"});
      });

      afterEach(() => {
        Replica.reset();
      });

      const land = (seq) => {
        const batch = create("c");
        batch.seq = seq;

        assert.deepStrictEqual(shown(), ["b", "c", "d"]);
        Overlay.promote(batch, {}, {});
      };

      const mountLater = (syncApplied) =>
        mount(60, [row("b"), row("d")], [[open, ["b", "d"]]], {syncApplied});

      it("goes by that page", () => {
        land(3);
        assert.equal(Batches.pendingCount(), 0);
        mountLater({replicaId: DataLayer.queuedReplicaId(), seq: 3});

        assert.deepStrictEqual(shown(), ["b", "d"]);
      });

      it("keeps a write the page doesn't say it read", () => {
        land(4);
        mountLater({replicaId: DataLayer.queuedReplicaId(), seq: 3});

        assert.deepStrictEqual(shown(), ["b", "c", "d"]);
      });

      it("keeps a write the page counts under another replica", () => {
        land(3);
        mountLater({replicaId: "another-replica", seq: 3});

        assert.deepStrictEqual(shown(), ["b", "c", "d"]);
      });
    });

    it("notes a write added to a batch that is still open", () => {
      const batch = create("c");

      assert.deepStrictEqual(shown(), ["b", "c", "d"]);

      batch.append({
        entity_id: "a",
        entity_type: TASK,
        new_data: {done: false, title: "a"},
        op: "create",
        stamp: 1_756_100_000_124 * 1000,
      });

      assert.deepStrictEqual(shown(), ["a", "b", "c", "d"]);
    });
  });

  describe("eager() - with nothing stale in the store", () => {
    const TASKS = [
      row("a", {done: true}),
      row("b"),
      row("c", {title: "z"}),
      row("d"),
    ];

    const COMMENTS = [
      {body: "first", id: "c1"},
      {body: "second", id: "c2"},
    ];

    for (const [what, queried] of [
      ["every row", term({filter: []})],
      ["a filter", open],
      ["the other order", term({sort: [["title", "desc"]]})],
      ["a window", term({skip: 1, take: 1})],
      ["one row", term({cardinality: "one"})],
      ["no row", term({cardinality: "one", filter: [["title", "==", "x"]]})],
      ["a quantifier", unblocked],
      ["related rows", withComments],
    ]) {
      it(`answers a query of ${what} as QueryKernel.run does`, () => {
        const facts = {
          a: {blockers: ["b"]},
          b: {comments: ["c1", "c2"]},
          c: {blockers: ["a"]},
        };

        const records = [
          ...TASKS.map((held) => record(held, facts[held.id])),
          ...COMMENTS.map((held) => record(held, {}, COMMENT)),
        ];

        restore(records);

        const expected = QueryKernel.run(queried);
        const rootIds = ids([expected].flat().filter((node) => node !== null));

        mount(50, TASKS, [[queried, rootIds]], {
          syncRows: {put_entity: {[COMMENT]: COMMENTS, [TASK]: TASKS}},
        });

        assert.isNotNull(PageAnswers.answer(queried));
        assert.deepStrictEqual(QueryAnswers.eager(queried), expected);
      });
    }
  });

  describe("a page that takes the types for lazy ones otherwise than this bundle", () => {
    it("reads every held row once the lazy answer is let go of", () => {
      mount(50, [row("b")], [], {
        syncAnswers: {},
        syncLazyKeys: {[QuerySpelling.spell(open)]: ["b"]},
      });

      restore([record(row("a")), record(row("b"))]);
      LocalDatabase.dropQuery(QuerySpelling.spell(open));

      assert.deepStrictEqual(shown(), ["a", "b"]);
    });

    it("notes no own writes for an eager answer let go of", () => {
      mount(50, [row("b")], [[open, ["b"]]]);
      PageAnswers.answer(open);
      LocalDatabase.dropQuery(QuerySpelling.spell(open));

      QueryAnswers.notePageOwnChanges();

      assert.isNull(LocalDatabase.queryState(QuerySpelling.spell(open)));
    });
  });

  describe("heldById() and lazy()", () => {
    const byId = term({
      cardinality: "one",
      filter: [["id", "==", "task"]],
      include: withComments.include,
    });

    const mountLazy = (queried) =>
      mount(50, [], [], {
        syncAnswers: {},
        syncLazyKeys: {[QuerySpelling.spell(queried)]: ["task"]},
        syncLogSeq: 50,
        syncRows: {
          put_entity: {
            [COMMENT]: [{body: "new", id: "c1"}],
            [TASK]: [row("task"), row("other")],
          },
        },
      });

    const store = () =>
      restore([
        record({body: "deleted", id: "c2"}, {}, COMMENT),
        record(row("other"), {comments: ["c2"]}),
        record(row("task"), {comments: ["c1", "c2"]}),
      ]);

    beforeEach(() => {
      globalThis.Hologram.sync.lazyTypes = [TASK];
    });

    it("leaves out the related rows the page left out of one held row", () => {
      mountLazy(byId);
      store();

      const node = QueryAnswers.heldById(byId);

      assert.deepStrictEqual(ids(node.includes.comments), ["c1"]);
    });

    it("reads every related row of one held row once the tab has caught up", () => {
      mountLazy(byId);
      store();
      SyncStream.syncCursor = place(50);
      SyncStream.placeIsWhole = true;

      const node = QueryAnswers.heldById(byId);

      assert.deepStrictEqual(ids(node.includes.comments), ["c1", "c2"]);
    });

    it("leaves them out of a set, but for a row the session told of since", () => {
      const KEY = QuerySpelling.spell(withComments);

      mountLazy(withComments);
      store();

      LocalDatabase.readyQuery(KEY, ["other", "task"], null);

      const nodes = QueryAnswers.lazy(KEY, withComments);

      assert.deepStrictEqual(ids(nodes), ["other", "task"]);

      assert.deepStrictEqual(
        nodes.map((node) => ids(node.includes.comments)),
        [["c2"], ["c1"]],
      );
    });
  });

  describe("lazy() with the values the server stated", () => {
    const counted = term({include: {comment_count: null}});
    const KEY = QuerySpelling.spell(counted);

    const counts = () =>
      QueryAnswers.lazy(KEY, counted).map((node) => [
        node.row.id,
        node.includes.comment_count,
      ]);

    const stating = (values) => ({
      [TASK]: Object.fromEntries(
        Object.entries(values).map(([id, count]) => [
          id,
          {comment_count: count},
        ]),
      ),
    });

    beforeEach(() => {
      globalThis.Hologram.sync.lazyTypes = [COMMENT];

      globalThis.Hologram.sync.model[TASK].derived = {
        comment_count: {
          definition: {
            query: {
              ...term({
                cardinality: "count",
                entity: COMMENT,
                filter: [],
                sort: [],
              }),
              source: {chain: ["comments"], owner: TASK},
            },
          },
          kind: "scalar",
          type: "integer",
        },
      };

      Model.reset();

      LocalDatabase.putRow(TASK, row("a"));
      LocalDatabase.putRow(TASK, row("b", {done: true}));
    });

    it("answers with the values kept with the query's answer", () => {
      LocalDatabase.readyQuery(KEY, ["a"], null, stating({a: 42}));

      assert.deepStrictEqual(counts(), [["a", 42]]);
    });

    it("brings in a row this client's own write makes match ahead of its value", () => {
      LocalDatabase.readyQuery(KEY, ["a"], null, stating({a: 42}));
      update("b", {done: false});

      assert.deepStrictEqual(counts(), [
        ["a", 42],
        ["b", 0],
      ]);
    });

    it("leaves out a row this client's own write changed while a stated value decides its match", () => {
      const busy = {
        ...counted,
        filter: [...counted.filter, ["comment_count", "<", 9]],
      };

      const busyKey = QuerySpelling.spell(busy);

      LocalDatabase.readyQuery(busyKey, ["a"], null, stating({a: 4, b: 7}));
      update("b", {done: false});

      assert.deepStrictEqual(
        QueryAnswers.lazy(busyKey, busy).map((node) => node.row.id),
        ["a"],
      );
    });
  });

  describe("notePageOwnChanges()", () => {
    beforeEach(() => {
      mount(50, [row("b")], [[open, ["b"]]]);
      restore([record(row("b")), record(row("stale"))]);
    });

    it("keeps a row created while the page's query wasn't shown", () => {
      assert.deepStrictEqual(shown(), ["b"]);

      const batch = create("c");

      DataLayer.rendered();
      Overlay.promote(batch, {}, {});

      assert.deepStrictEqual(shown(), ["b", "c"]);
    });

    it("works out nothing again while nothing moved", () => {
      const working = sinon.spy(QueryKernel, "ownChanges");

      create("c");
      shown();
      QueryAnswers.notePageOwnChanges();
      shown();

      sinon.assert.calledOnce(working);
    });
  });
});
