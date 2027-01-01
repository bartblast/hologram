"use strict";

// Imported by path and installed by hand (see durability_test.mjs).
import fakeIndexedDB from "../../assets/node_modules/fake-indexeddb/build/esm/fakeIndexedDB.js";
import FDBDatabase from "../../assets/node_modules/fake-indexeddb/build/esm/FDBDatabase.js";
import FDBKeyRange from "../../assets/node_modules/fake-indexeddb/build/esm/FDBKeyRange.js";

import {
  assert,
  componentRegistryEntryFixture,
  defineRuntimeGlobals,
  registerWebApis,
  sinon,
  waitForEventLoop,
} from "./support/helpers.mjs";

import ActionScheduler from "../../assets/js/action_scheduler.mjs";
import App from "../../assets/js/app.mjs";
import Batch from "../../assets/js/batch.mjs";
import Batches from "../../assets/js/batches.mjs";
import Bitstring from "../../assets/js/bitstring.mjs";
import Client from "../../assets/js/client.mjs";
import ComponentRegistry from "../../assets/js/component_registry.mjs";
import DataLayer from "../../assets/js/data_layer.mjs";
import Deltas from "../../assets/js/deltas.mjs";
import Deserializer from "../../assets/js/deserializer.mjs";
import Durability from "../../assets/js/durability.mjs";
import ERTS from "../../assets/js/erts.mjs";
import Hologram from "../../assets/js/hologram.mjs";
import IdentityTracker from "../../assets/js/identity_tracker.mjs";
import Inspector from "../../assets/js/inspector.mjs";
import Interpreter from "../../assets/js/interpreter.mjs";
import LazyQueries from "../../assets/js/lazy_queries.mjs";
import LocalDatabase from "../../assets/js/local_database.mjs";
import * as ManuallyPortedElixirHologramAuth from "../../assets/js/elixir/hologram/auth.mjs";
import * as ManuallyPortedElixirHologramDB from "../../assets/js/elixir/hologram/db.mjs";
import * as ManuallyPortedElixirHologramEntity from "../../assets/js/elixir/hologram/entity.mjs";
import {entityFieldNames} from "../../assets/js/elixir/hologram/entity.mjs";
import * as ManuallyPortedElixirHologramJob from "../../assets/js/elixir/hologram/job.mjs";
import * as ManuallyPortedElixirHologramQueryStage from "../../assets/js/elixir/hologram/query/stage.mjs";
import {structFromTerm} from "../../assets/js/elixir/hologram/query/stage.mjs";
import Model from "../../assets/js/model.mjs";
import OldDatabases from "../../assets/js/old_databases.mjs";
import Overlay from "../../assets/js/overlay.mjs";
import QueryAnswers from "../../assets/js/query_answers.mjs";
import QueryCheck from "../../assets/js/query_check.mjs";
import QueryKernel from "../../assets/js/query_kernel.mjs";
import QuerySpelling from "../../assets/js/query_spelling.mjs";
import ReloadNotice from "../../assets/js/reload_notice.mjs";
import Replica from "../../assets/js/replica.mjs";
import ReplicaCookie from "../../assets/js/replica_cookie.mjs";
import Serializer from "../../assets/js/serializer.mjs";
import Sse from "../../assets/js/sse.mjs";
import SyncStream from "../../assets/js/sync_stream.mjs";
import Tabs from "../../assets/js/tabs.mjs";
import Type from "../../assets/js/type.mjs";
import Writes from "../../assets/js/writes.mjs";

defineRuntimeGlobals();
registerWebApis();

// Takes the sender wake-up a handshake's pair leaves for the stream's answer, which a later test
// would otherwise take.
const clearHandshakeWake = () => {
  const flush = sinon.stub(Batches, "flush");

  DataLayer.wakeSender();
  flush.restore();
};

describe("DataLayer", () => {
  let originalSync;

  beforeEach(() => {
    originalSync = globalThis.Hologram.sync;
  });

  afterEach(() => {
    // Any test that follows another user sets it, and renders nothing that would clear it.
    DataLayer.isRenderedForPreviousUser = false;

    sinon.restore();

    globalThis.Hologram.sync = originalSync;
  });

  describe("actorKeyChanges()", () => {
    let actorKeyChanges;

    beforeEach(() => {
      actorKeyChanges = LocalDatabase.actorKeyChanges;
    });

    afterEach(() => {
      LocalDatabase.actorKeyChanges = actorKeyChanges;
    });

    it("answers how many times the logged-in user changed", () => {
      LocalDatabase.actorKeyChanges = 3;

      assert.strictEqual(DataLayer.actorKeyChanges(), 3);
    });
  });

  describe("answerDerivedQuery()", () => {
    const TASK = "MyApp.Task";

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [TASK]: {
            attributes: {done: "boolean", id: "id", title: "string"},
            relationships: {},
            serverOnly: [],
          },
        },
      };

      Model.reset();
      LocalDatabase.reset();

      LocalDatabase.putRow(TASK, {
        done: false,
        id: "t1",
        title: "Buy milk",
        title$sort: "buy milk",
      });
      LocalDatabase.putRow(TASK, {
        done: true,
        id: "t2",
        title: "Call Ann",
        title$sort: "call ann",
      });
    });

    afterEach(() => {
      LocalDatabase.reset();
      delete globalThis.Hologram.sync;
    });

    it("answers a count from the local database", () => {
      const term = DataLayer.normalizeQuery(
        ManuallyPortedElixirHologramQueryStage["count/1"](Type.alias(TASK)),
      );

      assert.deepStrictEqual(
        DataLayer.answerDerivedQuery(
          null,
          "MyApp.Tasks",
          Type.atom("total"),
          [],
          term,
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
        ).value,
        Type.integer(2),
      );
    });

    // The page carries a count under the field's name and the query it ran, spelled the way the
    // server spells it (see the QuerySpelling tests).
    it("answers a count with the count the page carried under the field's name and its query", () => {
      const term = DataLayer.normalizeQuery(
        ManuallyPortedElixirHologramQueryStage["count/1"](Type.alias(TASK)),
      );

      LocalDatabase.syncCounts = {
        'MyApp.Tasks/total/{"cardinality":"count","entity":"MyApp.Task","filter":[],"include":{},"skip":null,"sort":[],"take":null}': 42,
      };

      assert.deepStrictEqual(
        DataLayer.answerDerivedQuery(
          null,
          "MyApp.Tasks",
          Type.atom("total"),
          [],
          term,
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
        ).value,
        Type.integer(42),
      );
    });

    // Back or Forward reads no mount data, so a page it returns to has only what earlier visits
    // left.
    describe("after another page's mount data", () => {
      const answerTotal = (term) =>
        DataLayer.answerDerivedQuery(
          null,
          "MyApp.Tasks",
          Type.atom("total"),
          [],
          term,
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
        ).value;

      const visitPages = (term) => {
        const key = `MyApp.Tasks/total/${QuerySpelling.spell(term)}`;

        sinon.stub(Deltas, "apply").returns(new Set());

        DataLayer.ingestMountData({
          actorKey: null,
          syncCountTypes: {[key]: [TASK]},
          syncCounts: {[key]: 42},
          syncRows: {},
        });

        DataLayer.ingestMountData({
          actorKey: null,
          syncCountTypes: {},
          syncCounts: {},
          syncRows: {},
        });
      };

      it("still answers the carried count while the type is filling", () => {
        const term = DataLayer.normalizeQuery(
          ManuallyPortedElixirHologramQueryStage["count/1"](Type.alias(TASK)),
        );

        visitPages(term);

        assert.deepStrictEqual(answerTotal(term), Type.integer(42));
      });

      it("counts locally once the client holds the whole type", () => {
        const term = DataLayer.normalizeQuery(
          ManuallyPortedElixirHologramQueryStage["count/1"](Type.alias(TASK)),
        );

        visitPages(term);
        LocalDatabase.markTypesSynced([TASK]);

        assert.deepStrictEqual(answerTotal(term), Type.integer(2));
      });
    });

    const count = ManuallyPortedElixirHologramQueryStage["count/1"];
    const filter = ManuallyPortedElixirHologramQueryStage["filter/2"];
    const sort = ManuallyPortedElixirHologramQueryStage["sort/2"];

    const doneCount = (done) =>
      DataLayer.normalizeQuery(
        count(
          filter(
            Type.alias(TASK),
            Type.list([Type.tuple([Type.atom("done"), Type.boolean(done)])]),
          ),
        ),
      );

    const notDoneCount = () => doneCount(false);

    // The key the page carries the given term's count under.
    const carriedKey = (module, name, term) =>
      `${module}/${name}/${QuerySpelling.spell(term)}`;

    const sortedByTitle = () =>
      DataLayer.normalizeQuery(sort(Type.alias(TASK), Type.atom("title")));

    // The struct type and the title of each boxed task, in the order the result holds them.
    const boxedTasks = (result) =>
      Array.from(Type.listItems(result), (task) => [
        Type.mapGet(task, Type.atom("__struct__")),
        Bitstring.toText(Type.mapGet(task, Type.atom("title"))),
      ]);

    const allTasks = () => [
      [Type.alias(TASK), "Buy milk"],
      [Type.alias(TASK), "Call Ann"],
    ];

    it("answers rows from the local database, boxed for the template", () => {
      const result = DataLayer.answerDerivedQuery(
        null,
        "MyApp.Listing",
        Type.atom("tasks"),
        [],
        sortedByTitle(),
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
      ).value;

      assert.deepStrictEqual(boxedTasks(result), allTasks());
    });

    it("answers rows with the ones the page answered with, until the tab has caught up", () => {
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      sinon.stub(SyncStream, "syncCursor").value(null);
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      sinon.stub(SyncStream, "placeIsWhole").value(true);

      const titles = () =>
        boxedTasks(
          DataLayer.answerDerivedQuery(
            null,
            "MyApp.Listing",
            Type.atom("tasks"),
            [],
            sortedByTitle(),
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
          ).value,
        ).map(([_type, title]) => title);

      DataLayer.ingestMountData({
        actorKey: LocalDatabase.actorKey,
        syncAnswers: {[QuerySpelling.spell(sortedByTitle())]: ["t2"]},
        syncLogSeq: 50,
        syncPoint: "50",
        syncRebuildSeq: 0,
        syncRows: {},
        syncTokensDigest: "digest-1",
      });

      assert.deepStrictEqual(titles(), ["Call Ann"]);

      SyncStream.syncCursor = "50.0.0.0.0.0.0";

      assert.deepStrictEqual(titles(), ["Buy milk", "Call Ann"]);
    });

    it("counts locally once the whole pot is complete", () => {
      LocalDatabase.syncCounts = {
        [carriedKey("MyApp.Complete", "count", notDoneCount())]: 42,
      };
      LocalDatabase.markAllSynced();

      const result = DataLayer.answerDerivedQuery(
        null,
        "MyApp.Complete",
        Type.atom("count"),
        [],
        notDoneCount(),
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
      ).value;

      assert.deepStrictEqual(result, Type.integer(1));
    });

    it("spells no key for a count once the whole pot is complete", () => {
      LocalDatabase.markAllSynced();

      const spell = sinon.spy(QuerySpelling, "spell");

      DataLayer.answerDerivedQuery(
        null,
        "MyApp.Complete",
        Type.atom("count"),
        [],
        notDoneCount(),
      );

      sinon.assert.notCalled(spell);
    });

    // A tab holding every row it was told of can still be behind the page.
    describe("a count of a page the tab hasn't caught up with", () => {
      const place = (seq) => `${seq}.0.0.0.0.0.0`;

      const mount = (counts, syncPoint = "50") => {
        const keyed = (value) =>
          Object.fromEntries(
            Object.entries(counts).map(([module, count]) => [
              carriedKey(module, "count", notDoneCount()),
              value(count),
            ]),
          );

        DataLayer.ingestMountData({
          actorKey: LocalDatabase.actorKey,
          syncAnswers: {},
          syncCountTypes: keyed(() => [TASK]),
          syncCounts: keyed((count) => count),
          syncLogSeq: null,
          syncPoint,
          syncRebuildSeq: 0,
          syncRows: {},
          syncTokensDigest: "digest-1",
        });
      };

      const answerCount = (module = "MyApp.Behind") =>
        DataLayer.answerDerivedQuery(
          null,
          module,
          Type.atom("count"),
          [],
          notDoneCount(),
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
        ).value;

      const ownCreate = () => {
        const batch = new Batch("cid");

        batch.append({
          entity_id: "t3",
          entity_type: TASK,
          new_data: {done: false, title: "Own"},
          op: "create",
          stamp: 1_756_100_000_123_000,
        });

        batch.seq = 1;
        Overlay.push(batch);

        return batch;
      };

      beforeEach(() => {
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        sinon.stub(SyncStream, "syncCursor").value(place(40));
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        sinon.stub(SyncStream, "placeIsWhole").value(true);
        LocalDatabase.markTypesSynced([TASK]);
        LocalDatabase.markAllSynced();
      });

      afterEach(() => {
        Overlay.reset();
        Batches.pending = [];
      });

      it("is the page's in a tab whose types are complete", () => {
        mount({"MyApp.Behind": 0});

        assert.deepStrictEqual(answerCount(), Type.integer(0));
      });

      it("stays the page's as the types are marked after the page came", () => {
        LocalDatabase.beginRefill();
        mount({"MyApp.Behind": 0});
        LocalDatabase.markTypesSynced([TASK]);

        assert.deepStrictEqual(answerCount(), Type.integer(0));
      });

      it("is that page's again once Back returns to it", () => {
        mount({"MyApp.Behind": 0});
        mount({"MyApp.Other": 5});

        DataLayer.restoreCounts([]);

        assert.deepStrictEqual(answerCount(), Type.integer(0));
        assert.deepStrictEqual(answerCount("MyApp.Other"), Type.integer(5));
      });

      it("is local once the place reaches the point", () => {
        mount({"MyApp.Behind": 0});
        SyncStream.syncCursor = place(50);

        assert.deepStrictEqual(answerCount(), Type.integer(1));
      });

      it("is local with an own write of its type, pending and confirmed", () => {
        mount({"MyApp.Behind": 0});

        const batch = ownCreate();
        Batches.pending = [batch];

        assert.deepStrictEqual(answerCount(), Type.integer(2));

        sinon.stub(SyncStream, "scheduleRender");

        Batches.settle(1, {
          overridden_values: {},
          replacement_values: {},
          status: "confirmed",
        });

        assert.deepStrictEqual(answerCount(), Type.integer(2));
      });

      it("is the page's again once an own write is refused", () => {
        mount({"MyApp.Behind": 0});

        const batch = ownCreate();

        assert.deepStrictEqual(answerCount(), Type.integer(2));

        Overlay.remove(batch);

        assert.deepStrictEqual(answerCount(), Type.integer(0));
      });

      it("has no key spelled once the tab has caught up, asked for before or not", () => {
        mount({"MyApp.Behind": 0, "MyApp.Unasked": 0});
        answerCount();
        SyncStream.syncCursor = place(50);

        const spell = sinon.spy(QuerySpelling, "spell");

        answerCount();

        sinon.assert.notCalled(spell);
      });
    });

    // The types the server carried with the count, under the count's own key.
    const countReading = (module, types) => {
      LocalDatabase.syncCountTypes = {
        [carriedKey(module, "count", notDoneCount())]: types,
      };
    };

    describe("of rows filtered through a relationship", () => {
      const PROJECT = "MyApp.Project";

      const inProjectCount = () => ({
        ...notDoneCount(),
        filter: [[["project", "id"], "==", "p1"]],
      });

      const answerCount = (module = "MyApp.NavigatedTo") =>
        DataLayer.answerDerivedQuery(
          null,
          module,
          Type.atom("count"),
          [],
          inProjectCount(),
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
        ).value;

      const carryCount = (module) => {
        const key = carriedKey(module, "count", inProjectCount());

        LocalDatabase.syncCountTypes = {[key]: [TASK, PROJECT]};
        LocalDatabase.syncCounts = {[key]: 42};
      };

      beforeEach(() => {
        const model = globalThis.Hologram.sync.model;

        model[PROJECT] = {
          attributes: {id: "id"},
          relationships: {},
          serverOnly: [],
        };

        model[TASK].relationships = {
          project: {toMany: false, type: PROJECT},
        };

        Model.reset();

        LocalDatabase.putRow(PROJECT, {id: "p1"});
        LocalDatabase.putRow(TASK, {
          ...LocalDatabase.baseRow(TASK, "t1"),
          project_id: "p1",
        });

        carryCount("MyApp.NavigatedTo");
      });

      afterEach(() => {
        Model.reset();
      });

      // Whichever page the component is on, and whether or not the stream connected on it: a
      // type's marker is a claim about the rows the client holds.
      it("counts locally once every type the count reads is complete", () => {
        LocalDatabase.markTypesSynced([TASK, PROJECT]);

        assert.deepStrictEqual(answerCount(), Type.integer(1));
      });

      it("keeps carrying while a type the count reads is not complete", () => {
        LocalDatabase.markTypesSynced([TASK]);

        assert.deepStrictEqual(answerCount(), Type.integer(42));
      });

      // A tab that took over the stream greets with the page it is on, which may not be the page the
      // completeness it holds was told for (#1582). A type's marker is the same claim on every page,
      // so the count waits for the types it reads, whatever page the stream was greeted with.
      it("keeps carrying on a page reached by a tab that took over until every type the count reads is complete", () => {
        carryCount("MyApp.TakenOverPage");
        LocalDatabase.markTypesSynced([TASK]);

        assert.deepStrictEqual(
          answerCount("MyApp.TakenOverPage"),
          Type.integer(42),
        );

        LocalDatabase.markTypesSynced([PROJECT]);

        assert.deepStrictEqual(
          answerCount("MyApp.TakenOverPage"),
          Type.integer(1),
        );
      });

      // The types travel per query, not per field: one instance's types being complete says nothing
      // about another's.
      it("waits for the types the query it ran reads, apart from another instance's", () => {
        const synced = carriedKey("MyApp.TwoReads", "count", doneCount(true));
        const filling = carriedKey("MyApp.TwoReads", "count", inProjectCount());

        LocalDatabase.syncCounts = {[filling]: 42, [synced]: 7};
        LocalDatabase.syncCountTypes = {
          [filling]: [TASK, PROJECT],
          [synced]: [TASK],
        };
        LocalDatabase.markTypesSynced([TASK]);

        const answer = (isDone, term) =>
          DataLayer.answerDerivedQuery(
            null,
            "MyApp.TwoReads",
            Type.atom("count"),
            [Type.boolean(isDone)],
            term,
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
          ).value;

        assert.deepStrictEqual(answer(true, doneCount(true)), Type.integer(1));

        assert.deepStrictEqual(
          answer(false, inProjectCount()),
          Type.integer(42),
        );
      });
    });

    // A count carried with no types can only count on the whole pot.
    it("keeps carrying until everything is complete for a count carried with no types", () => {
      LocalDatabase.syncCounts = {
        [carriedKey("MyApp.Unlisted", "count", notDoneCount())]: 42,
      };
      LocalDatabase.markTypesSynced([TASK]);

      const result = DataLayer.answerDerivedQuery(
        null,
        "MyApp.Unlisted",
        Type.atom("count"),
        [],
        notDoneCount(),
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
      ).value;

      assert.deepStrictEqual(result, Type.integer(42));
    });

    // Two instances of one component answer two counts, and the queries their functions built are
    // what tell them apart.
    it("reads the count of the query the function built", () => {
      LocalDatabase.syncCounts = {
        [carriedKey("MyApp.TwoInstances", "count", doneCount(false))]: 42,
        [carriedKey("MyApp.TwoInstances", "count", doneCount(true))]: 7,
      };

      const result = DataLayer.answerDerivedQuery(
        null,
        "MyApp.TwoInstances",
        Type.atom("count"),
        [Type.boolean(true)],
        doneCount(true),
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
      ).value;

      assert.deepStrictEqual(result, Type.integer(7));
    });

    // The client holds only the rows of a lazy type its queries loaded, so no marker makes a count
    // over one local.
    describe("a count reading a lazy type", () => {
      beforeEach(() => {
        globalThis.Hologram.sync.lazyTypes = [TASK];
      });

      it("keeps carrying once the whole pot is complete", () => {
        countReading("MyApp.Lazy", [TASK]);
        LocalDatabase.syncCounts = {
          [carriedKey("MyApp.Lazy", "count", notDoneCount())]: 42,
        };
        LocalDatabase.markAllSynced();

        const result = DataLayer.answerDerivedQuery(
          null,
          "MyApp.Lazy",
          Type.atom("count"),
          [],
          notDoneCount(),
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
        ).value;

        assert.deepStrictEqual(result, Type.integer(42));
      });

      it("keeps carrying once its types are marked", () => {
        countReading("MyApp.Lazy", [TASK]);
        LocalDatabase.syncCounts = {
          [carriedKey("MyApp.Lazy", "count", notDoneCount())]: 42,
        };
        LocalDatabase.markTypesSynced([TASK]);

        const result = DataLayer.answerDerivedQuery(
          null,
          "MyApp.Lazy",
          Type.atom("count"),
          [],
          notDoneCount(),
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
        ).value;

        assert.deepStrictEqual(result, Type.integer(42));
      });

      it("counts a count reading no lazy type locally once the whole pot is complete", () => {
        globalThis.Hologram.sync.lazyTypes = ["MyApp.Project"];

        countReading("MyApp.Eager", [TASK]);
        LocalDatabase.syncCounts = {
          [carriedKey("MyApp.Eager", "count", notDoneCount())]: 42,
        };
        LocalDatabase.markAllSynced();

        const result = DataLayer.answerDerivedQuery(
          null,
          "MyApp.Eager",
          Type.atom("count"),
          [],
          notDoneCount(),
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
        ).value;

        assert.deepStrictEqual(result, Type.integer(1));
      });
    });

    it("leaves a query that does not count alone", () => {
      LocalDatabase.syncCounts = {
        [carriedKey("MyApp.NotCounting", "tasks", sortedByTitle())]: 42,
      };

      const result = DataLayer.answerDerivedQuery(
        null,
        "MyApp.NotCounting",
        Type.atom("tasks"),
        [],
        sortedByTitle(),
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
      ).value;

      assert.deepStrictEqual(boxedTasks(result), allTasks());
    });

    // The client holds only the rows of a lazy type some query loaded, so a query reading one is
    // never answered from them: it waits until it is ready, holding its last ready answer.
    describe("a query reading a lazy type", () => {
      const CID = Type.bitstring("my_component");
      const HELD_ID = "02wLIRxqmq3AUo6vl2OW37";
      const one = ManuallyPortedElixirHologramQueryStage["one/1"];

      const doneTasks = (done) =>
        DataLayer.normalizeQuery(
          filter(
            Type.alias(TASK),
            Type.list([Type.tuple([Type.atom("done"), Type.boolean(done)])]),
          ),
        );

      const taskById = (id) =>
        DataLayer.normalizeQuery(
          one(
            filter(
              Type.alias(TASK),
              Type.list([Type.tuple([Type.atom("id"), Type.bitstring(id)])]),
            ),
          ),
        );

      const answer = (cid, term) =>
        DataLayer.answerDerivedQuery(
          cid,
          "MyApp.Lazy",
          Type.atom("tasks"),
          [],
          term,
        );

      const carry = (term, rootIds) =>
        LocalDatabase.carryQueries({[QuerySpelling.spell(term)]: rootIds});

      const titles = (result) =>
        boxedTasks(result).map(([_type, title]) => title);

      beforeEach(() => {
        globalThis.Hologram.sync.lazyTypes = [TASK];
      });

      it("answers an empty set, not ready, for a set nothing carried", () => {
        assert.deepStrictEqual(answer(CID, sortedByTitle()), {
          ready: false,
          value: Type.list(),
        });
      });

      it("answers nil, not ready, for one row nothing carried", () => {
        const term = DataLayer.normalizeQuery(one(Type.alias(TASK)));

        assert.deepStrictEqual(answer(CID, term), {
          ready: false,
          value: Type.nil(),
        });
      });

      it("answers nil, not ready, for a count nothing carried", () => {
        assert.deepStrictEqual(answer(CID, notDoneCount()), {
          ready: false,
          value: Type.nil(),
        });
      });

      it("answers a carried query with the rows it was answered with, in their order", () => {
        LocalDatabase.putRow(TASK, {
          done: true,
          id: "t3",
          title: "Ask Bob",
          title$sort: "ask bob",
        });

        carry(sortedByTitle(), ["t2", "t1"]);

        const result = answer(CID, sortedByTitle());

        assert.isTrue(result.ready);
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.deepStrictEqual(titles(result.value), ["Call Ann", "Buy milk"]);
      });

      describe("with this client's own writes", () => {
        const KEY = QuerySpelling.spell;
        const STAMP = 1_756_100_000_123 * 1000;

        const pushed = (write, seq = null) => {
          const batch = new Batch("tasks");

          batch.append({entity_type: TASK, stamp: STAMP, ...write});
          batch.seq = seq;
          Overlay.push(batch);

          return batch;
        };

        const create = (title, seq = null) =>
          pushed(
            {
              entity_id: "t3",
              new_data: {done: false, title, title$sort: title.toLowerCase()},
              op: "create",
            },
            seq,
          );

        const ready = (term, rootIds, appliedSeq = null) =>
          LocalDatabase.readyQuery(KEY(term), rootIds, appliedSeq);

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        const shown = (term) => titles(answer(CID, term).value);

        beforeEach(() => {
          Object.assign(globalThis.Hologram.sync.model[TASK], {
            constraints: {},
            defaults: {},
            enumValues: {},
            frameworkFields: [],
          });

          Model.reset();
          Overlay.reset();
        });

        afterEach(() => {
          Overlay.reset();
        });

        it("answers a ready query with its ids, though other held rows match", () => {
          ready(sortedByTitle(), ["t2"]);

          assert.deepStrictEqual(shown(sortedByTitle()), ["Call Ann"]);
        });

        it("answers a skipping query with its ids, though the rows it skips aren't held", () => {
          const term = {...sortedByTitle(), skip: 1};
          ready(term, ["t1", "t2"]);

          assert.deepStrictEqual(shown(term), ["Buy milk", "Call Ann"]);
        });

        it("leaves out a held row the server didn't answer with, though no held row makes a none fail", () => {
          globalThis.Hologram.sync.model[TASK].relationships = {
            parents: {toMany: true, type: TASK},
          };

          Model.reset();

          const term = {
            ...sortedByTitle(),
            filter: [
              {
                filter: [["done", "==", true]],
                quantifier: "none",
                source: ["parents"],
              },
            ],
          };

          ready(term, ["t1"]);
          pushed({entity_id: "t2", new_data: {title: "Call Al"}, op: "update"});

          assert.deepStrictEqual(shown(term), ["Buy milk"]);
        });

        it("adds a row its own write created", () => {
          ready(sortedByTitle(), ["t1", "t2"]);
          create("Buy tea");

          assert.deepStrictEqual(shown(sortedByTitle()), [
            "Buy milk",
            "Buy tea",
            "Call Ann",
          ]);
        });

        it("adds a row its own write created to a carried answer", () => {
          carry(sortedByTitle(), ["t1", "t2"]);
          create("Buy tea");

          assert.deepStrictEqual(shown(sortedByTitle()), [
            "Buy milk",
            "Buy tea",
            "Call Ann",
          ]);
        });

        it("drops a row its own write made match no more", () => {
          ready(doneTasks(false), ["t1"]);
          pushed({entity_id: "t1", new_data: {done: true}, op: "update"});

          assert.deepStrictEqual(shown(doneTasks(false)), []);
        });

        it("keeps a row its own write created, with a none that rows not held can fail, once confirmed", () => {
          globalThis.Hologram.sync.model[TASK].relationships = {
            parents: {toMany: true, type: TASK},
          };

          Model.reset();

          const term = {
            ...sortedByTitle(),
            filter: [
              {
                filter: [["done", "==", true]],
                quantifier: "none",
                source: ["parents"],
              },
            ],
          };

          ready(term, ["t1", "t2"]);
          const batch = create("Buy tea", 4);
          const expected = ["Buy milk", "Buy tea", "Call Ann"];

          assert.deepStrictEqual(shown(term), expected);

          Overlay.promote(batch, {}, {});

          assert.deepStrictEqual(shown(term), expected);
        });

        describe("of a query the page no longer shows", () => {
          const render = (term) => {
            DataLayer.markRendered();
            const result = answer(CID, term);
            DataLayer.rendered();

            return result;
          };

          beforeEach(() => {
            LazyQueries.reset();
          });

          afterEach(() => {
            LazyQueries.reset();
          });

          it("keeps the row of a batch confirmed meanwhile", () => {
            ready(sortedByTitle(), ["t1", "t2"]);
            render(sortedByTitle());
            render(doneTasks(true));

            const batch = create("Buy tea", 4);
            render(doneTasks(true));
            Overlay.promote(batch, {}, {});

            const result = render(sortedByTitle());

            assert.isTrue(result.ready);

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.deepStrictEqual(titles(result.value), [
              "Buy milk",
              "Buy tea",
              "Call Ann",
            ]);
          });

          describe("notes the writes", () => {
            let noting, batch;

            const isTagged = () =>
              LocalDatabase.baseTargetIds(TASK, "tags", "t1").has("x");

            beforeEach(() => {
              globalThis.Hologram.sync.model[TASK].relationships = {
                tags: {toMany: true, type: "MyApp.Tag"},
              };

              Model.reset();

              LocalDatabase.addFact(TASK, "tags", "t1", "x");

              ready(sortedByTitle(), ["t1", "t2"]);
              render(sortedByTitle());

              batch = create("Buy tea", 4);
              render(doneTasks(true));

              noting = sinon.spy(QueryKernel, "ownChanges");
            });

            afterEach(() => {
              noting.restore();
            });

            it("once while nothing changes", () => {
              render(doneTasks(true));

              sinon.assert.notCalled(noting);
            });

            for (const [what, change] of [
              ["a batch is made", () => create("Buy jam", 5)],
              [
                "a write is added to a batch",
                () =>
                  batch.append({
                    entity_id: "t1",
                    entity_type: TASK,
                    new_data: {done: true},
                    op: "update",
                    stamp: STAMP,
                  }),
              ],
              [
                "a write takes the place of another",
                () => {
                  const write = batch.writes.pop();
                  batch.append({
                    ...write,
                    new_data: {...write.new_data, done: true},
                  });
                },
              ],
              ["a write lands", () => batch.land(new Set([`${TASK} t3`]))],
              ["a batch is numbered anew", () => batch.seal(6)],
              [
                "a row is filed",
                () =>
                  LocalDatabase.putRow(TASK, LocalDatabase.baseRow(TASK, "t1")),
              ],
              ["a row goes", () => LocalDatabase.deleteRow(TASK, "t2")],
              [
                "a pair goes",
                () => {
                  assert.isTrue(isTagged());
                  LocalDatabase.deleteFact(TASK, "tags", "t1", "x");
                  assert.isFalse(isTagged());
                },
              ],
              [
                "the query is answered again",
                () => ready(sortedByTitle(), ["t1", "t2"]),
              ],
            ]) {
              it(`again when ${what}`, () => {
                change();
                render(doneTasks(true));

                sinon.assert.calledOnce(noting);
              });
            }
          });

          it("notes the writes again when a type it reads is marked whole", () => {
            const PROJECT = "MyApp.Project";
            const model = globalThis.Hologram.sync.model;

            model[PROJECT] = {
              attributes: {id: "id"},
              relationships: {},
              serverOnly: [],
            };

            model[TASK].relationships = {
              project: {toMany: false, type: PROJECT},
            };

            Model.reset();

            const term = {
              ...sortedByTitle(),
              filter: [[["project", "id"], "!=", "p1"]],
            };

            ready(term, ["t1", "t2"]);
            render(term);

            create("Buy tea", 4);
            render(doneTasks(true));

            const noting = sinon.spy(QueryKernel, "ownChanges");
            render(doneTasks(true));
            sinon.assert.notCalled(noting);

            LocalDatabase.markTypesSynced([PROJECT]);
            render(doneTasks(true));

            sinon.assert.calledOnce(noting);
          });

          it("leaves one the session hasn't answered as it is", () => {
            render(sortedByTitle());
            render(doneTasks(true));

            create("Buy tea", 4);
            render(doneTasks(true));

            assert.isNull(LocalDatabase.queryState(KEY(sortedByTitle())));
          });
        });

        it("keeps the row of a batch confirmed before the query is read with it", () => {
          ready(sortedByTitle(), ["t1", "t2"]);
          const batch = create("Buy tea", 4);
          answer(CID, sortedByTitle());

          Overlay.promote(batch, {}, {});

          assert.deepStrictEqual(shown(sortedByTitle()), [
            "Buy milk",
            "Buy tea",
            "Call Ann",
          ]);
        });

        it("leaves it to the ids once the query is read with the batch", () => {
          ready(sortedByTitle(), ["t1", "t2"]);
          create("Buy tea", 4);
          answer(CID, sortedByTitle());

          ready(sortedByTitle(), ["t2", "t1"], 4);

          assert.deepStrictEqual(shown(sortedByTitle()), [
            "Call Ann",
            "Buy milk",
          ]);
        });

        it("leaves a row to the ids read with the batch changing it, though another batch waits", () => {
          ready(sortedByTitle(), ["t1", "t2"]);
          create("Buy tea", 4);
          pushed(
            {entity_id: "t2", new_data: {title: "Call Al"}, op: "update"},
            5,
          );
          answer(CID, sortedByTitle());

          ready(sortedByTitle(), ["t1", "t2"], 4);

          assert.deepStrictEqual(shown(sortedByTitle()), [
            "Buy milk",
            "Call Al",
          ]);
        });

        it("takes back what a refused batch changed", () => {
          ready(sortedByTitle(), ["t1", "t2"]);
          const batch = pushed({entity_id: "t1", op: "delete"}, 4);
          assert.deepStrictEqual(shown(sortedByTitle()), ["Call Ann"]);

          Overlay.remove(batch);

          assert.deepStrictEqual(shown(sortedByTitle()), [
            "Buy milk",
            "Call Ann",
          ]);
        });
      });

      it("answers one held row asked for by its id at once", () => {
        LocalDatabase.putRow(TASK, {
          done: false,
          id: HELD_ID,
          title: "Ask Bob",
          title$sort: "ask bob",
        });

        const result = answer(CID, taskById(HELD_ID));

        assert.isTrue(result.ready);

        assert.deepStrictEqual(
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          Type.mapGet(result.value, Type.atom("title")),
          Type.bitstring("Ask Bob"),
        );
      });

      it("answers one row asked for by its id once it is held, though the page's render found none", () => {
        carry(taskById(HELD_ID), []);

        assert.deepStrictEqual(answer(CID, taskById(HELD_ID)), {
          ready: true,
          value: Type.nil(),
        });

        LocalDatabase.putRow(TASK, {
          done: false,
          id: HELD_ID,
          title: "Ask Bob",
          title$sort: "ask bob",
        });

        const result = answer(CID, taskById(HELD_ID));

        assert.isTrue(result.ready);

        assert.deepStrictEqual(
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          Type.mapGet(result.value, Type.atom("title")),
          Type.bitstring("Ask Bob"),
        );
      });

      it("waits for one held row asked for by its id when it includes a lazy type", () => {
        globalThis.Hologram.sync.model[TASK].relationships = {
          parent: {toMany: false, type: TASK},
        };

        Model.reset();

        LocalDatabase.putRow(TASK, {
          done: false,
          id: HELD_ID,
          parent_id: null,
          title: "Ask Bob",
          title$sort: "ask bob",
        });

        const term = {
          ...taskById(HELD_ID),
          include: {parent: DataLayer.normalizeQuery(Type.alias(TASK))},
        };

        assert.deepStrictEqual(answer(CID, term), {
          ready: false,
          value: Type.nil(),
        });
      });

      it("waits for one row asked for by an id that isn't held", () => {
        assert.deepStrictEqual(answer(CID, taskById(HELD_ID)), {
          ready: false,
          value: Type.nil(),
        });
      });

      it("holds the last ready answer while the new query isn't ready", () => {
        carry(doneTasks(false), ["t1"]);
        answer(CID, doneTasks(false));

        const result = answer(CID, doneTasks(true));

        assert.isFalse(result.ready);
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.deepStrictEqual(titles(result.value), ["Buy milk"]);
      });

      it("swaps the new answer in at once when the new query is ready", () => {
        carry(doneTasks(false), ["t1"]);
        answer(CID, doneTasks(false));
        answer(CID, doneTasks(true));

        carry(doneTasks(true), ["t2"]);

        const result = answer(CID, doneTasks(true));

        assert.isTrue(result.ready);
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.deepStrictEqual(titles(result.value), ["Call Ann"]);
      });

      it("drops a row deleted since from the last ready answer", () => {
        carry(sortedByTitle(), ["t1", "t2"]);
        answer(CID, sortedByTitle());

        LocalDatabase.deleteRow(TASK, "t1");

        const result = answer(CID, doneTasks(true));

        assert.isFalse(result.ready);
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.deepStrictEqual(titles(result.value), ["Call Ann"]);
      });

      it("answers a count with its live number ahead of the one the page carried", () => {
        LocalDatabase.syncCounts = {
          [carriedKey("MyApp.Lazy", "tasks", notDoneCount())]: 42,
        };

        LocalDatabase.putLiveCount(QuerySpelling.spell(notDoneCount()), 0);

        assert.deepStrictEqual(answer(CID, notDoneCount()), {
          ready: true,
          value: Type.integer(0),
        });
      });

      it("holds the live number of a count that went stale, not ready", () => {
        LocalDatabase.syncCounts = {
          [carriedKey("MyApp.Lazy", "tasks", notDoneCount())]: 3,
        };

        LocalDatabase.putLiveCount(QuerySpelling.spell(notDoneCount()), 5);
        answer(CID, notDoneCount());

        LocalDatabase.staleQuery(QuerySpelling.spell(notDoneCount()));

        assert.deepStrictEqual(answer(CID, notDoneCount()), {
          ready: false,
          value: Type.integer(5),
        });
      });

      it("holds the last answer of a query that went stale, not ready", () => {
        carry(doneTasks(false), ["t1"]);
        answer(CID, doneTasks(false));

        LocalDatabase.staleQuery(QuerySpelling.spell(doneTasks(false)));

        const result = answer(CID, doneTasks(false));

        assert.isFalse(result.ready);
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.deepStrictEqual(titles(result.value), ["Buy milk"]);
      });

      it("holds the last carried count while the new count isn't ready", () => {
        LocalDatabase.syncCounts = {
          [carriedKey("MyApp.Lazy", "tasks", notDoneCount())]: 42,
        };

        answer(CID, notDoneCount());

        assert.deepStrictEqual(answer(CID, doneCount(true)), {
          ready: false,
          value: Type.integer(42),
        });
      });

      it("holds no last answer once the field was answered without a lazy query", () => {
        carry(doneTasks(false), ["t1"]);
        answer(CID, doneTasks(false));

        globalThis.Hologram.sync.lazyTypes = ["MyApp.Project"];
        answer(CID, sortedByTitle());
        globalThis.Hologram.sync.lazyTypes = [TASK];

        assert.deepStrictEqual(answer(CID, doneTasks(true)), {
          ready: false,
          value: Type.list(),
        });
      });

      it("holds no last answer from before an eager count the page carried", () => {
        LocalDatabase.syncCounts = {
          [carriedKey("MyApp.Lazy", "tasks", notDoneCount())]: 42,
          [carriedKey("MyApp.Lazy", "tasks", doneCount(true))]: 7,
        };

        answer(CID, notDoneCount());

        globalThis.Hologram.sync.lazyTypes = ["MyApp.Project"];
        answer(CID, doneCount(true));
        globalThis.Hologram.sync.lazyTypes = [TASK];

        LocalDatabase.syncCounts = {};

        assert.deepStrictEqual(answer(CID, doneCount(true)), {
          ready: false,
          value: Type.nil(),
        });
      });

      describe("subscribing", () => {
        const ARGS = [Type.integer(1)];

        const answerWith = (cid, term, args) =>
          DataLayer.answerDerivedQuery(
            cid,
            "MyApp.Lazy",
            Type.atom("tasks"),
            args,
            term,
          );

        let showing;

        beforeEach(() => {
          LazyQueries.reset();
          showing = sinon.spy(LazyQueries, "show");
        });

        afterEach(() => {
          LazyQueries.reset();
        });

        it("shows the lazy queries the finished render answered, with what they were called with", () => {
          DataLayer.markRendered();
          answerWith(CID, doneTasks(false), ARGS);
          answerWith(null, notDoneCount(), []);
          DataLayer.rendered();

          assert.deepStrictEqual(
            [...showing.firstCall.args[0]],
            [
              [
                QuerySpelling.spell(doneTasks(false)),
                {
                  args: ARGS,
                  cids: new Set([CID]),
                  field: "tasks",
                  module: "MyApp.Lazy",
                  term: doneTasks(false),
                },
              ],
              [
                QuerySpelling.spell(notDoneCount()),
                {
                  args: [],
                  cids: new Set([null]),
                  field: "tasks",
                  module: "MyApp.Lazy",
                  term: notDoneCount(),
                },
              ],
            ],
          );
        });

        it("shows a query with the cid of each component that answered it", () => {
          const other = Type.bitstring("other_component");

          DataLayer.markRendered();
          answerWith(CID, doneTasks(false), ARGS);
          answerWith(other, doneTasks(false), ARGS);
          DataLayer.rendered();

          const [query] = showing.firstCall.args[0].values();

          assert.deepStrictEqual([...query.cids], [CID, other]);
        });

        it("shows no query answered before the render", () => {
          answerWith(CID, doneTasks(false), ARGS);
          DataLayer.markRendered();
          DataLayer.rendered();

          assert.equal(showing.firstCall.args[0].size, 0);
        });

        it("shows no query reading no lazy type", () => {
          globalThis.Hologram.sync.lazyTypes = ["MyApp.Project"];

          DataLayer.markRendered();
          answerWith(CID, doneTasks(false), ARGS);
          DataLayer.rendered();

          assert.equal(showing.firstCall.args[0].size, 0);
        });

        describe("a query the page showed before", () => {
          const render = (term) => {
            DataLayer.markRendered();
            const result = answerWith(CID, term, ARGS);
            DataLayer.rendered();

            return result;
          };

          const ready = (term, rootIds) =>
            LocalDatabase.readyQuery(QuerySpelling.spell(term), rootIds, null);

          let posting;

          beforeEach(() => {
            posting = sinon.stub(Client, "sendSyncOps").resolves(204);
            LazyQueries.started("my_token");

            render(doneTasks(false));
            ready(doneTasks(false), ["t1"]);
            render(doneTasks(true));
            ready(doneTasks(true), ["t2"]);
          });

          it("answers at once when it is shown again, and nothing is asked", async () => {
            await new Promise((resolve) => setTimeout(resolve));

            const asked = posting.args
              .flatMap(([_token, _numbers, ops]) => ops)
              .filter(([op]) => op === "subscribe")
              .map(([_op, key]) => key);

            assert.sameMembers(asked, [
              QuerySpelling.spell(doneTasks(false)),
              QuerySpelling.spell(doneTasks(true)),
            ]);

            posting.resetHistory();

            const result = render(doneTasks(false));
            await new Promise((resolve) => setTimeout(resolve));

            assert.isTrue(result.ready);
            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.deepStrictEqual(titles(result.value), ["Buy milk"]);
            sinon.assert.notCalled(posting);
          });

          it("answers at once when it is shown again with the stream closed", () => {
            DataLayer.streamClosed();

            assert.isTrue(render(doneTasks(false)).ready);
          });

          for (const [mount, leave] of [
            ["a page mount", () => DataLayer.ingestMountData({})],
            ["a restore", () => DataLayer.mountRestoredPage()],
          ]) {
            it(`isn't ready when it is shown again after ${mount}`, () => {
              leave();
              render(doneTasks(true));

              assert.isFalse(render(doneTasks(false)).ready);
            });
          }
        });

        describe("a page's answer", () => {
          const KEY = "my_key";

          const mount = () =>
            DataLayer.ingestMountData({
              actorKey: LocalDatabase.actorKey,
              syncLazyKeys: {[KEY]: ["t1"]},
              syncRows: [],
            });

          it("replaces an answer the session doesn't keep current", () => {
            LocalDatabase.readyQuery(KEY, ["t2"], null);

            mount();

            assert.equal(LocalDatabase.queryState(KEY), "carried");
            assert.deepStrictEqual(LocalDatabase.queryRootIds(KEY), ["t1"]);
          });

          it("leaves an answer the session keeps current", () => {
            sinon.stub(LazyQueries, "keepsCurrent").returns(true);
            LocalDatabase.readyQuery(KEY, ["t2"], null);
            LocalDatabase.putLiveCount(KEY, 3);

            mount();

            assert.equal(LocalDatabase.queryState(KEY), "ready");
            assert.deepStrictEqual(LocalDatabase.queryRootIds(KEY), ["t2"]);
            assert.equal(LocalDatabase.liveCount(KEY), 3);
          });

          it("has its rows presented after its render", async () => {
            const carrying = sinon.spy(LazyQueries, "pageCarried");
            const posting = sinon.stub(Client, "sendSyncOps").resolves(204);

            // The rows the tab holds already are presented and answered first.
            LazyQueries.started("my_token");
            await new Promise((resolve) => setTimeout(resolve));
            LazyQueries.held({});
            posting.resetHistory();

            DataLayer.ingestMountData({
              actorKey: LocalDatabase.actorKey,
              syncLazyKeys: {[KEY]: ["t_new"]},
              syncRows: {
                put_entity: {[TASK]: [{id: "t_new", server_created_seq: 7}]},
              },
            });

            sinon.assert.calledOnceWithExactly(carrying, [KEY]);

            await new Promise((resolve) => setTimeout(resolve));
            sinon.assert.notCalled(posting);

            DataLayer.markRendered();
            DataLayer.rendered();

            assert.deepStrictEqual(
              posting.args.map(([_token, _numbers, ops]) => ops),
              [[["hold", {[TASK]: [["t_new", "7"]]}]]],
            );
          });
        });
      });

      describe("across renders", () => {
        const OTHER_CID = Type.bitstring("other_component");

        const renderAnswering = (...answered) => {
          DataLayer.markRendered();
          const results = answered.map(([cid, term]) => answer(cid, term));
          DataLayer.rendered();

          return results;
        };

        beforeEach(() => {
          DataLayer.leavePage();
          carry(doneTasks(false), ["t1"]);
        });

        it("holds the last answer of a component in each render", () => {
          renderAnswering([CID, doneTasks(false)]);
          renderAnswering([CID, doneTasks(true)]);

          const [result] = renderAnswering([CID, doneTasks(true)]);

          assert.isFalse(result.ready);
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.deepStrictEqual(titles(result.value), ["Buy milk"]);
        });

        it("holds no last answer of a component a finished render left out", () => {
          renderAnswering([CID, doneTasks(false)]);
          renderAnswering([OTHER_CID, doneTasks(false)]);

          const [result] = renderAnswering([CID, doneTasks(true)]);

          assert.deepStrictEqual(result, {ready: false, value: Type.list()});
        });

        it("holds the last answer of a component a render that raised left out", () => {
          renderAnswering([CID, doneTasks(false)]);

          DataLayer.markRendered();

          const [result] = renderAnswering([CID, doneTasks(true)]);

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.deepStrictEqual(titles(result.value), ["Buy milk"]);
        });

        it("holds no last answer an action computed for a component that left the page", () => {
          renderAnswering([CID, doneTasks(false)]);
          renderAnswering([OTHER_CID, doneTasks(false)]);

          answer(CID, doneTasks(false));

          const [result] = renderAnswering([CID, doneTasks(true)]);

          assert.deepStrictEqual(result, {ready: false, value: Type.list()});
        });
      });

      it("holds no last answer from an earlier page's mount", () => {
        carry(doneTasks(false), ["t1"]);
        answer(CID, doneTasks(false));

        DataLayer.ingestMountData({});

        assert.deepStrictEqual(answer(CID, doneTasks(true)), {
          ready: false,
          value: Type.list(),
        });
      });

      describe("in a page restored from its snapshot", () => {
        const KEY = QuerySpelling.spell;
        const OTHER_CID = Type.bitstring("other_component");

        // What a snapshot holds is what comes back from its serialization.
        const restored = (entries) =>
          Deserializer.deserialize(Serializer.serialize(entries, "client"));

        const save = () => restored(DataLayer.pageAnswers());

        const restore = (entries) => {
          DataLayer.restoreAnswers(entries);
          DataLayer.mountRestoredPage();
        };

        // The page is left for one that shows another component, whose queries are closed.
        const leave = () => {
          DataLayer.ingestMountData({});
          DataLayer.markRendered();
          DataLayer.rendered();
          LocalDatabase.dropQuery(KEY(doneTasks(false)));
          LocalDatabase.dropQuery(KEY(notDoneCount()));
        };

        beforeEach(() => {
          DataLayer.leavePage();
        });

        afterEach(() => {
          LazyQueries.reset();
        });

        it("answers with the rows it showed, not ready", () => {
          carry(sortedByTitle(), ["t2", "t1"]);
          answer(CID, sortedByTitle());

          const entries = save();
          leave();
          LocalDatabase.dropQuery(KEY(sortedByTitle()));
          restore(entries);

          const result = answer(CID, sortedByTitle());

          assert.isFalse(result.ready);

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.deepStrictEqual(titles(result.value), [
            "Call Ann",
            "Buy milk",
          ]);
        });

        it("leaves out a row gone since", () => {
          carry(sortedByTitle(), ["t2", "t1"]);
          answer(CID, sortedByTitle());

          const entries = save();
          leave();
          LocalDatabase.dropQuery(KEY(sortedByTitle()));
          LocalDatabase.deleteRow(TASK, "t2");
          restore(entries);

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.deepStrictEqual(titles(answer(CID, sortedByTitle()).value), [
            "Buy milk",
          ]);
        });

        it("answers with the number it showed for a count, not ready", () => {
          const term = notDoneCount();

          LocalDatabase.carryQueries({[KEY(term)]: null});
          LocalDatabase.putLiveCount(KEY(term), 7);
          answer(CID, term);

          const entries = save();
          leave();
          restore(entries);

          assert.deepStrictEqual(answer(CID, term), {
            ready: false,
            value: Type.integer(7),
          });
        });

        it("is ready once the query is answered", () => {
          carry(doneTasks(false), ["t1"]);
          answer(CID, doneTasks(false));

          const entries = save();
          leave();
          restore(entries);

          assert.isFalse(answer(CID, doneTasks(false)).ready);

          LocalDatabase.readyQuery(KEY(doneTasks(false)), [], null);

          assert.deepStrictEqual(answer(CID, doneTasks(false)), {
            ready: true,
            value: Type.list(),
          });
        });

        it("asks for the query after its first render", () => {
          carry(doneTasks(false), ["t1"]);
          answer(CID, doneTasks(false));

          const entries = save();
          leave();
          restore(entries);

          const showing = sinon.spy(LazyQueries, "show");

          DataLayer.markRendered();
          answer(CID, doneTasks(false));
          DataLayer.rendered();

          assert.deepStrictEqual(
            [...showing.firstCall.args[0].keys()],
            [KEY(doneTasks(false))],
          );
        });

        it("doesn't hold the last answers of the page left", () => {
          carry(doneTasks(false), ["t1"]);
          answer(OTHER_CID, doneTasks(false));

          restore([]);

          assert.deepStrictEqual(answer(OTHER_CID, doneTasks(true)), {
            ready: false,
            value: Type.list(),
          });
        });

        it("holds none for a snapshot an earlier build took", () => {
          carry(doneTasks(false), ["t1"]);
          answer(CID, doneTasks(false));

          restore(undefined);

          assert.deepStrictEqual(DataLayer.pageAnswers(), []);
        });

        it("leaves the last answers of the page being left until the mount", () => {
          carry(doneTasks(false), ["t1"]);
          answer(CID, doneTasks(false));

          DataLayer.restoreAnswers([]);

          const result = answer(CID, doneTasks(true));

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.deepStrictEqual(titles(result.value), ["Buy milk"]);
        });

        it("saves the answers it arrived with before its mount", () => {
          carry(doneTasks(false), ["t1"]);
          answer(CID, doneTasks(false));

          const entries = save();
          leave();
          answer(OTHER_CID, doneTasks(true));
          DataLayer.restoreAnswers(entries);

          assert.deepStrictEqual(DataLayer.pageAnswers(), entries);
        });

        it("holds none when another page mounted in its place", () => {
          carry(doneTasks(false), ["t1"]);
          answer(CID, doneTasks(false));

          DataLayer.restoreAnswers(save());
          DataLayer.ingestMountData({});

          assert.deepStrictEqual(DataLayer.pageAnswers(), []);
        });

        // Marked carried, the count Back brought was ready in the first render and dropped by a
        // session that started before it.
        it("holds the number of a count when a session starts before its first render", () => {
          const term = notDoneCount();
          const countKey = `MyApp.Lazy/tasks/${KEY(term)}`;

          LocalDatabase.carryCounts({[countKey]: 7}, {[countKey]: [TASK]});
          answer(CID, term);

          const entries = save();
          const counts = DataLayer.pageCounts();

          leave();
          DataLayer.restoreAnswers(entries);
          DataLayer.restoreCounts(counts);
          LazyQueries.started("my_token");
          DataLayer.mountRestoredPage();

          assert.deepStrictEqual(counts, []);

          assert.deepStrictEqual(answer(CID, term), {
            ready: false,
            value: Type.integer(7),
          });
        });
      });

      it("holds no last answer for a component rendered without a cid", () => {
        carry(doneTasks(false), ["t1"]);
        answer(null, doneTasks(false));

        assert.deepStrictEqual(answer(null, doneTasks(true)), {
          ready: false,
          value: Type.list(),
        });
      });

      it("answers a query reading no lazy type from the held rows", () => {
        globalThis.Hologram.sync.lazyTypes = ["MyApp.Project"];

        const result = answer(CID, sortedByTitle());

        assert.isTrue(result.ready);
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.deepStrictEqual(boxedTasks(result.value), allTasks());
      });
    });
  });

  describe("boot()", () => {
    const identity = (readActorKey = () => "u1") => ({
      readActorKey: readActorKey,
      replica: {id: "r1", token: "SFMyNTY.minted"},
    });

    let joining, leaving, loading, offering, opening;
    let disowning, originalLeader, originalMode, originalName;

    beforeEach(() => {
      originalMode = Durability.mode;
      originalLeader = Tabs.leader;
      originalName = Tabs.name;

      offering = sinon.stub(Replica, "offer");
      opening = sinon.stub(Durability, "open").resolves();
      loading = sinon.stub(Durability, "load").resolves();
      joining = sinon.stub(Tabs, "join").resolves();
      leaving = sinon.stub(Tabs, "leave").resolves();
      disowning = sinon.stub(Batches, "disown");

      sinon.stub(Durability, "databaseName").returns("hologram.1.a3f9c2");
    });

    afterEach(() => {
      Durability.mode = originalMode;
      Tabs.leader = originalLeader;
      Tabs.name = originalName;

      delete globalThis.Hologram.durability;
      delete globalThis.Hologram.writes;
    });

    it("offers the page's replica pair before the store is read", async () => {
      Durability.mode = "memory";

      await DataLayer.boot(identity());

      sinon.assert.calledOnceWithExactly(offering, {
        id: "r1",
        token: "SFMyNTY.minted",
      });

      assert.isTrue(offering.calledBefore(opening));
    });

    // What the stream's handshake is held to (see takeHandshake).
    it("follows the identity the document was rendered for", async () => {
      const originalTag = IdentityTracker.tag;
      Durability.mode = "memory";
      IdentityTracker.tag = "3.tag-3";

      try {
        await DataLayer.boot(identity());

        assert.equal(SyncStream.followedTag, "3.tag-3");
      } finally {
        IdentityTracker.tag = originalTag;
        SyncStream.followedTag = null;
      }
    });

    it("joins the group named for the database and the acting user", async () => {
      Durability.mode = "indexeddb";

      await DataLayer.boot(identity());

      sinon.assert.calledOnceWithExactly(joining, "hologram.1.a3f9c2.u1", {});
      assert.isTrue(joining.calledAfter(opening));
    });

    // A frame the tab holding the stream stores and posts while this tab starts is either in the
    // store this tab reads or a message it hears - but only if it is listening before it reads.
    it("reads the store once it has joined the group", async () => {
      Durability.mode = "indexeddb";

      let joined;
      joining.returns(new Promise((resolve) => (joined = resolve)));

      const booting = DataLayer.boot(identity());

      await new Promise((resolve) => setTimeout(resolve, 0));

      sinon.assert.calledOnce(joining);
      sinon.assert.notCalled(loading);

      joined(false);
      await booting;

      sinon.assert.calledOnceWithExactly(loading);
    });

    it("reads the store when it joins no group", async () => {
      Durability.mode = "memory";

      await DataLayer.boot(identity());

      sinon.assert.calledOnceWithExactly(loading);
      sinon.assert.notCalled(joining);
    });

    // The page doesn't wait for other bundles' databases.
    it("takes up the clocks of other bundles' databases without waiting", async () => {
      const observing = sinon
        .stub(Durability, "observeOldClocks")
        .returns(new Promise(() => {}));

      await DataLayer.boot(identity());

      sinon.assert.calledOnceWithExactly(observing);
      assert.isTrue(observing.calledAfter(loading));
    });

    // The store opened, the group was joined, and then the read failed: nothing is left to share,
    // so the tab leads itself as it would had the open failed.
    it("leaves the group when the store could not be read", async () => {
      Durability.mode = "indexeddb";

      loading.callsFake(async () => {
        Durability.mode = "memory";
      });

      joining.callsFake(async (name) => {
        Tabs.name = name;
      });

      await DataLayer.boot(identity());

      sinon.assert.calledOnceWithExactly(leaving);
      assert.isTrue(leaving.calledAfter(loading));
    });

    // Before its mount a tab has made no batch of its own, so whatever it holds came from the group
    // and was numbered under the group's identity - whichever role the tab had when it left.
    for (const leader of [false, true]) {
      it(`lets go of the batches it holds when it ${leader ? "led" : "followed"}`, async () => {
        Durability.mode = "indexeddb";

        loading.callsFake(async () => {
          Durability.mode = "memory";
        });

        joining.callsFake(async (name) => {
          Tabs.leader = leader;
          Tabs.name = name;
        });

        leaving.callsFake(async () => {
          Tabs.leader = true;
          Tabs.name = null;
        });

        await DataLayer.boot(identity());

        sinon.assert.calledOnceWithExactly(disowning);
        assert.isTrue(disowning.calledAfter(leaving));
      });
    }

    it("stays in the group when the store was read", async () => {
      Durability.mode = "indexeddb";

      joining.callsFake(async (name) => {
        Tabs.name = name;
      });

      await DataLayer.boot(identity());

      sinon.assert.notCalled(leaving);
    });

    // A store failure another tab reported ends the group (see Tabs.dissolve), and can do it while
    // this tab is still reading.
    it("leaves no group when a store failure already ended it", async () => {
      Durability.mode = "indexeddb";

      joining.callsFake(async (name) => {
        Tabs.name = name;
      });

      loading.callsFake(async () => {
        Durability.mode = "memory";
        Tabs.name = null;
      });

      await DataLayer.boot(identity());

      sinon.assert.notCalled(leaving);
    });

    // The read comes before the mount, which is what lets the restore after it be synchronous.
    it("resolves only once the store is read", async () => {
      let finishLoad;

      loading.returns(new Promise((resolve) => (finishLoad = resolve)));
      Durability.mode = "indexeddb";

      let booted = false;
      const booting = DataLayer.boot(identity()).then(() => (booted = true));

      await new Promise((resolve) => setImmediate(resolve));
      assert.isFalse(booted);

      finishLoad();
      await booting;

      assert.isTrue(booted);
    });

    // The join comes before the mount, so boot is not done while the join is still pending.
    it("resolves only once the group is joined", async () => {
      let finishJoin;

      joining.returns(new Promise((resolve) => (finishJoin = resolve)));
      Durability.mode = "indexeddb";

      let booted = false;
      const booting = DataLayer.boot(identity()).then(() => (booted = true));

      await new Promise((resolve) => setImmediate(resolve));
      assert.isFalse(booted);

      finishJoin();
      await booting;

      assert.isTrue(booted);
    });

    it("joins as anonymous when the page mounts under no user", async () => {
      Durability.mode = "indexeddb";

      await DataLayer.boot(identity(() => null));

      sinon.assert.calledOnceWithExactly(
        joining,
        "hologram.1.a3f9c2.anonymous",
        {},
      );
    });

    // The tabs of a browser that cannot store share nothing, so each is a replica of its own - and
    // the actor, read only to name the group, is not read at all.
    it("joins no group when the store is in memory", async () => {
      const reading = sinon.spy(() => "u1");

      Durability.mode = "memory";

      await DataLayer.boot(identity(reading));

      sinon.assert.notCalled(joining);
      sinon.assert.notCalled(reading);
    });

    describe("the read-only windows", () => {
      let originals;

      beforeEach(() => {
        originals = {
          inFlight: Durability.inFlight,
          leader: Tabs.leader,
          name: Tabs.name,
          persisted: Durability.persisted,
          storedBatches: Durability.storedBatches,
        };

        Durability.inFlight = 2;
        Durability.persisted = true;
        Durability.storedBatches = 3;
        Replica.adopt({id: "r-held", token: "SFMyNTY.held"});
        SyncStream.syncCursor = "Nzc4LjA";
        Tabs.leader = false;
        Tabs.name = "hologram.1.a3f9c2.u1";
      });

      afterEach(() => {
        Durability.inFlight = originals.inFlight;
        Durability.persisted = originals.persisted;
        Durability.storedBatches = originals.storedBatches;
        Replica.reset();
        SyncStream.syncCursor = null;
        Tabs.leader = originals.leader;
        Tabs.name = originals.name;
      });

      for (const mode of ["indexeddb", "memory"]) {
        it(`opens them onto the write queue and the store, in ${mode} mode`, async () => {
          Durability.mode = mode;

          await DataLayer.boot(identity());

          assert.deepStrictEqual(globalThis.Hologram.writes, {
            oldestPendingSeq: Batches.oldestPendingSeq,
            pendingCount: Batches.pendingCount,
            rejected: Batches.rejectedSummaries,
          });

          const durability = globalThis.Hologram.durability;

          assert.deepStrictEqual(
            Object.fromEntries(
              Object.entries(durability).map(([key, read]) => [key, read()]),
            ),
            {
              cursor: "Nzc4LjA",
              group: "hologram.1.a3f9c2.u1",
              leader: false,
              mode: mode,
              pendingWrites: 2,
              persisted: true,
              replicaId: "r-held",
              storedBatches: 3,
            },
          );
        });
      }
    });
  });

  describe("buildStreamGreeting()", () => {
    it("answers the greeting the sync stream builds", () => {
      const pageModule = Type.atom("Elixir.MyApp.BoardPage");
      const greeting = {page: "MyApp.BoardPage"};

      const building = sinon
        .stub(SyncStream, "buildGreeting")
        .returns(greeting);

      assert.strictEqual(DataLayer.buildStreamGreeting(pageModule), greeting);
      sinon.assert.calledOnceWithExactly(building, pageModule);
    });
  });

  describe("closeBatch()", () => {
    it("seals the action's batch", () => {
      const closing = sinon.stub(Batches, "close");
      const batch = {};

      DataLayer.closeBatch(batch);

      sinon.assert.calledOnceWithExactly(closing, batch);
    });
  });

  describe("commandIdentity()", () => {
    let wasFollowed;

    beforeEach(() => {
      wasFollowed = SyncStream.followedTag;
      globalThis.Hologram.sync = {
        dataModelDigest: "model-1",
        protocolVersion: 3,
      };
    });

    afterEach(() => {
      SyncStream.followedTag = wasFollowed;
      delete globalThis.Hologram.sync;
    });

    it("names the identity the tab follows, its model and its protocol version", () => {
      SyncStream.followedTag = "1.tag-1";

      assert.deepStrictEqual(DataLayer.commandIdentity(), {
        dataModelDigest: "model-1",
        identityTag: "1.tag-1",
        protocolVersion: 3,
      });
    });

    it("is null when the tab follows none", () => {
      SyncStream.followedTag = null;

      assert.isNull(DataLayer.commandIdentity());
    });
  });

  it("enforceRules()", () => {
    const frame = {policy_digest: "fedcba9876543210", rules: {}};
    const stub = sinon.stub(SyncStream, "enforceRules");

    DataLayer.enforceRules(frame);

    sinon.assert.calledOnceWithExactly(stub, frame);
  });

  describe("defineManuallyPortedFunctions()", () => {
    // Global module proxies, so each is put back the way it was found: a proxy left behind here
    // would answer for its module in every file that runs after this one.
    const MODULES = [
      "Elixir_Hologram_Auth",
      "Elixir_Hologram_DB",
      "Elixir_Hologram_Entity",
      "Elixir_Hologram_Job",
      "Elixir_Hologram_Query_Stage",
    ];

    let originals;
    let originalEntityFieldNames;
    let originalStructFromQueryTerm;

    beforeEach(() => {
      originals = Object.fromEntries(
        MODULES.map((name) => [name, globalThis[name]]),
      );

      originalStructFromQueryTerm = Inspector.structFromQueryTerm;
      Inspector.structFromQueryTerm = null;

      originalEntityFieldNames = ERTS.entityFieldNames;
      ERTS.entityFieldNames = null;

      MODULES.forEach((name) => delete globalThis[name]);
    });

    afterEach(() => {
      MODULES.forEach((name) => {
        if (originals[name] === undefined) {
          delete globalThis[name];
        } else {
          globalThis[name] = originals[name];
        }
      });

      ERTS.entityFieldNames = originalEntityFieldNames;
      Inspector.structFromQueryTerm = originalStructFromQueryTerm;
    });

    it("gives ERTS the field names of the entity types", () => {
      DataLayer.defineManuallyPortedFunctions();

      assert.strictEqual(ERTS.entityFieldNames, entityFieldNames);
    });

    it("gives the inspector the conversion of query terms", () => {
      DataLayer.defineManuallyPortedFunctions();

      assert.strictEqual(Inspector.structFromQueryTerm, structFromTerm);
    });

    it("defines the struct functions of the model's entity types", () => {
      const sync = globalThis.Hologram.sync;

      globalThis.Hologram.sync = {model: {"MyApp.StructDefined": {}}};

      try {
        DataLayer.defineManuallyPortedFunctions();

        assert.isTrue(
          globalThis.Elixir_MyApp_StructDefined.__exports__.has("__struct__/0"),
        );

        assert.isTrue(
          globalThis.Elixir_MyApp_StructDefined.__exports__.has("__struct__/1"),
        );
      } finally {
        globalThis.Hologram.sync = sync;
        delete globalThis.Elixir_MyApp_StructDefined;
      }
    });

    it("defines the hand-written Auth, DB, Entity, Job and Query.Stage functions as public functions of their modules", () => {
      DataLayer.defineManuallyPortedFunctions();

      assert.deepStrictEqual(
        globalThis.Elixir_Hologram_Auth.__exports__,
        new Set([
          "can?/3",
          "can?/4",
          "grant_role/2",
          "grant_role/3",
          "grant_role/4",
          "has_role?/2",
          "has_role?/3",
          "revoke_role/2",
          "revoke_role/3",
          "revoke_role/4",
        ]),
      );

      assert.deepStrictEqual(
        globalThis.Elixir_Hologram_DB.__exports__,
        new Set([
          "create!/1",
          "create/1",
          "delete!/1",
          "delete!/2",
          "delete/1",
          "delete/2",
          "read/1",
          "read/2",
          "rollback/1",
          "transaction/1",
          "transaction/2",
          "update!/1",
          "update!/3",
          "update/1",
          "update/3",
        ]),
      );

      assert.deepStrictEqual(
        globalThis.Elixir_Hologram_Entity.__exports__,
        new Set([
          "generate_id/0",
          "new/1",
          "new/2",
          "validate/1",
          "validate/2",
        ]),
      );

      assert.deepStrictEqual(
        globalThis.Elixir_Hologram_Job.__exports__,
        new Set([
          "cancel/1",
          "cancel/2",
          "create!/1",
          "create!/2",
          "create!/3",
          "create/1",
          "create/2",
          "create/3",
          "framework_field_names/0",
        ]),
      );

      assert.deepStrictEqual(
        globalThis.Elixir_Hologram_Query_Stage.__exports__,
        new Set([
          "add_relationship/3",
          "count/1",
          "decrement/3",
          "delete_relationship/3",
          "filter/2",
          "filter/3",
          "include/2",
          "include/3",
          "increment/3",
          "normalize/1",
          "one/1",
          "pinned_value/1",
          "put_attribute/2",
          "put_attribute/3",
          "skip/2",
          "sort/2",
          "sort/3",
          "take/2",
          "trust/1",
        ]),
      );
    });

    // Compares what each definition is given, so that one pointing at another port function, or at a
    // key the port doesn't have, fails.
    it("defines each function as its own hand-written version", () => {
      const ports = {
        "Hologram.Auth": ManuallyPortedElixirHologramAuth,
        "Hologram.DB": ManuallyPortedElixirHologramDB,
        "Hologram.Entity": ManuallyPortedElixirHologramEntity,
        "Hologram.Job": ManuallyPortedElixirHologramJob,
        "Hologram.Query.Stage": ManuallyPortedElixirHologramQueryStage,
      };

      const defining = sinon.spy(Interpreter, "defineManuallyPortedFunction");

      DataLayer.defineManuallyPortedFunctions();

      // The struct functions of the entity types are defined the same way.
      const defined = defining.args.filter(([moduleName]) =>
        Object.hasOwn(ports, moduleName),
      );

      // The port files export helpers too, whose names have no arity.
      const expected = Object.entries(ports).flatMap(([moduleName, port]) =>
        Object.keys(port)
          .filter((key) => key.includes("/"))
          .map((key) => [moduleName, key, "public", port[key]]),
      );

      assert.sameDeepMembers(defined, expected);
    });
  });

  describe("discardBatch()", () => {
    it("drops the action's batch", () => {
      const discarding = sinon.stub(Batches, "discard");
      const batch = {};

      DataLayer.discardBatch(batch);

      sinon.assert.calledOnceWithExactly(discarding, batch);
    });
  });

  describe("flush()", () => {
    it("wakes the sender", () => {
      const flushing = sinon.stub(Batches, "flush");

      DataLayer.flush();

      sinon.assert.calledOnceWithExactly(flushing);
    });
  });

  describe("queuedReplicaId()", () => {
    beforeEach(() => {
      Replica.adopt({id: "replica-1", token: "token-1"});
    });

    afterEach(() => {
      Replica.reset();
    });

    it("is the replica in use while a write is queued", () => {
      sinon.stub(Batches, "pendingCount").returns(1);

      assert.equal(DataLayer.queuedReplicaId(), "replica-1");
    });

    it("is the replica in use while an own write is kept on top of a page's answer", () => {
      sinon.stub(Batches, "pendingCount").returns(0);
      sinon.stub(QueryAnswers, "hasOwnChanges").returns(true);

      assert.equal(DataLayer.queuedReplicaId(), "replica-1");
    });

    it("is null with nothing queued", () => {
      sinon.stub(Batches, "pendingCount").returns(0);

      assert.isNull(DataLayer.queuedReplicaId());
    });
  });

  describe("holdsUnsentWrites()", () => {
    let originalMode;

    beforeEach(() => {
      originalMode = Durability.mode;
      Durability.mode = "memory";

      sinon.stub(Batches, "pendingCount").returns(1);
      sinon.stub(Tabs, "sends").returns(true);
      sinon.stub(SyncStream, "holdsWrites").returns(false);
    });

    afterEach(() => {
      Durability.mode = originalMode;
    });

    it("is true for a tab with no store that can still send a write", () => {
      assert.isTrue(DataLayer.holdsUnsentWrites());
    });

    it("is false when the store holds the writes", () => {
      Durability.mode = "indexeddb";

      assert.isFalse(DataLayer.holdsUnsentWrites());
    });

    it("is false with nothing to send", () => {
      Batches.pendingCount.returns(0);

      assert.isFalse(DataLayer.holdsUnsentWrites());
    });

    it("is false for a tab that doesn't send", () => {
      Tabs.sends.returns(false);

      assert.isFalse(DataLayer.holdsUnsentWrites());
    });

    it("is true for a tab stopped over its model, which still sends", () => {
      SyncStream.holdsWrites.callThrough();
      SyncStream.stopReason = "data_model_digest";

      try {
        assert.isTrue(DataLayer.holdsUnsentWrites());
      } finally {
        SyncStream.stopReason = null;
      }
    });

    it("is false for a tab that holds its writes", () => {
      SyncStream.holdsWrites.returns(true);

      assert.isFalse(DataLayer.holdsUnsentWrites());
    });
  });

  describe("holdsWritesWithNoStore()", () => {
    let originalActorKey, originalMode;

    const seal = () => {
      Batches.open("todos");

      Batches.current().append({
        entity_id: "t1",
        entity_type: "MyApp.Todo",
        op: "delete",
        stamp: 1,
      });

      return Batches.close();
    };

    beforeEach(() => {
      originalActorKey = LocalDatabase.actorKey;
      LocalDatabase.actorKey = "u1";

      originalMode = Durability.mode;
      Durability.mode = "memory";

      Batches.reset();
      sinon.stub(SyncStream, "scheduleRender");
    });

    afterEach(() => {
      Batches.reset();
      Durability.mode = originalMode;
      LocalDatabase.actorKey = originalActorKey;
    });

    it("is false with no write", () => {
      assert.isFalse(DataLayer.holdsWritesWithNoStore());
    });

    it("is true for a write in the queue", () => {
      seal();

      assert.isTrue(DataLayer.holdsWritesWithNoStore());
    });

    it("is false in a tab with a store", () => {
      seal();
      Durability.mode = "indexeddb";

      assert.isFalse(DataLayer.holdsWritesWithNoStore());
    });

    it("is true in a tab that holds its writes back or doesn't send", () => {
      seal();
      sinon.stub(SyncStream, "holdsWrites").returns(true);
      sinon.stub(Tabs, "sends").returns(false);

      assert.isTrue(DataLayer.holdsWritesWithNoStore());
    });

    it("is true for a write put aside for another user", () => {
      seal();
      Batches.releaseForeign("u2");

      assert.equal(Batches.pendingCount(), 0);
      assert.isTrue(DataLayer.holdsWritesWithNoStore());
    });
  });

  it("isSending()", () => {
    const isSending = sinon.stub(Batches, "isSending").returns(true);

    assert.isTrue(DataLayer.isSending());

    isSending.returns(false);

    assert.isFalse(DataLayer.isSending());
  });

  describe("ingestMountData()", () => {
    let applying;

    let originalPeriod;

    beforeEach(() => {
      applying = sinon.stub(Deltas, "apply").returns(new Set());

      originalPeriod = IdentityTracker.period;
      IdentityTracker.period = null;

      LocalDatabase.actorKey = null;
      LocalDatabase.actorEntityId = null;
      LocalDatabase.syncCountTypes = {};
      LocalDatabase.syncCounts = {};
      LocalDatabase.syncCountsPeriod = null;
    });

    afterEach(() => {
      IdentityTracker.period = originalPeriod;

      LocalDatabase.actorKey = null;
      LocalDatabase.actorEntityId = null;
      LocalDatabase.syncCountTypes = {};
      LocalDatabase.syncCounts = {};
      LocalDatabase.syncCountsPeriod = null;
    });

    it("takes the page's components as rendered for the previous user when the tab moved before the mount", () => {
      const mark = sinon.stub(ComponentRegistry, "markForPreviousUser");
      DataLayer.isRenderedForPreviousUser = true;

      DataLayer.ingestMountData({});
      mark.restore();

      sinon.assert.calledOnce(mark);
    });

    it("leaves the page's components as they were when the tab didn't move", () => {
      const mark = sinon.stub(ComponentRegistry, "markForPreviousUser");

      DataLayer.ingestMountData({});
      mark.restore();

      sinon.assert.notCalled(mark);
    });

    it("files the rows the page carried, and the counts beside them with their types", () => {
      const inverses = {"MyApp.Tag": {tasks: ["MyApp.Task", "tags"]}};
      const rows = {put_entity: {"MyApp.Task": [{id: "t1"}]}};

      DataLayer.ingestMountData({
        actorEntityId: "u1",
        actorKey: "u1",
        syncCountTypes: {"MyApp.Counting/count/": ["MyApp.Task"]},
        syncCounts: {"MyApp.Counting/count/": 3},
        syncInverses: inverses,
        syncRows: rows,
      });

      sinon.assert.calledOnceWithExactly(applying, rows, {
        insertOnly: true,
        inverses,
        logSeq: null,
        syncTokensDigest: null,
      });

      assert.equal(LocalDatabase.actorEntityId, "u1");
      assert.equal(LocalDatabase.actorKey, "u1");

      assert.deepStrictEqual(LocalDatabase.syncCounts, {
        "MyApp.Counting/count/": 3,
      });

      assert.deepStrictEqual(LocalDatabase.syncCountTypes, {
        "MyApp.Counting/count/": ["MyApp.Task"],
      });
    });

    it("marks the lazy queries the page answered carried", () => {
      DataLayer.ingestMountData({
        actorKey: null,
        syncLazyKeys: {'{"a":1}': []},
        syncRows: {},
      });

      assert.equal(LocalDatabase.queryState('{"a":1}'), "carried");
    });

    it("notes the point the page's render read at, with its digest of the sync tokens, its node's rebuild seq and its policy digest", () => {
      const noting = sinon.spy(LocalDatabase, "noteCarriedPoint");

      DataLayer.ingestMountData({
        actorKey: null,
        syncPoint: "42",
        syncPolicyDigest: "p0",
        syncRebuildSeq: 3,
        syncRows: {},
        syncTokensDigest: "digest-1",
      });

      sinon.assert.calledOnceWithExactly(noting, "42", "digest-1", 3, "p0");
      sinon.assert.callOrder(noting, applying);
    });

    it("notes no point and no digest of the sync tokens for a page that carried none", () => {
      const noting = sinon.spy(LocalDatabase, "noteCarriedPoint");

      DataLayer.ingestMountData({actorKey: null, syncRows: {}});

      sinon.assert.calledOnceWithExactly(noting, null, null, 0, null);
    });

    for (const [name, held, syncTokensDigest, expected] of [
      ["under the digest of the sync tokens held", "digest-1", "digest-1", 45],
      ["under the first digest told", null, "digest-1", 45],
      ["not under another digest", "digest-2", "digest-1", null],
      ["not under no digest", null, undefined, null],
    ]) {
      it(`files how far the log went when the rows were read ${name}`, () => {
        applying.restore();
        LocalDatabase.adoptSyncTokensDigest(held);

        DataLayer.ingestMountData({
          actorKey: null,
          syncLogSeq: 45,
          syncRows: {put_entity: {"MyApp.Task": [{id: "t1"}]}},
          syncTokensDigest,
        });

        assert.isNotNull(LocalDatabase.baseRow("MyApp.Task", "t1"));
        assert.equal(LocalDatabase.logSeq("MyApp.Task", "t1"), expected);
      });
    }

    describe("a page rendered before a rebuild", () => {
      const key = "MyApp.Counting/count/";
      const rows = {put_entity: {"MyApp.Task": [{id: "t1"}]}};

      let originalCursor;

      beforeEach(() => {
        originalCursor = SyncStream.syncCursor;
      });

      afterEach(() => {
        SyncStream.syncCursor = originalCursor;
      });

      const mount = (cursor, syncRebuildSeq) => {
        SyncStream.syncCursor = cursor;

        DataLayer.ingestMountData({
          actorEntityId: "u1",
          actorKey: "u1",
          syncCountTypes: {[key]: ["MyApp.Task"]},
          syncCounts: {[key]: 3},
          syncPoint: "42",
          syncRebuildSeq,
          syncRows: rows,
          syncTokensDigest: "digest-1",
        });
      };

      const rebuilt = "12.7.1700000000000000.digest-1.p0.t0.2";
      const neverRebuilt = "12.7.1700000000000000.digest-1.p0.t0";

      for (const [name, seq] of [
        ["lower than the held place's", 1],
        ["missing", undefined],
      ]) {
        it(`files no rows and no counts of a page whose seq is ${name}`, () => {
          const noting = sinon.spy(LocalDatabase, "noteCarriedPoint");

          mount(rebuilt, seq);

          sinon.assert.notCalled(applying);
          sinon.assert.notCalled(noting);
          assert.deepStrictEqual(LocalDatabase.syncCounts, {});
          assert.deepStrictEqual(LocalDatabase.syncCountTypes, {});

          // Who the page is for is the session's, which no rebuild repairs.
          assert.equal(LocalDatabase.actorEntityId, "u1");
          assert.equal(LocalDatabase.actorKey, "u1");
        });
      }

      it("takes the components of a page whose seq is lower as rendered for the previous user when the tab moved before the mount", () => {
        const mark = sinon.stub(ComponentRegistry, "markForPreviousUser");
        DataLayer.isRenderedForPreviousUser = true;

        mount(rebuilt, 1);

        sinon.assert.notCalled(applying);
        sinon.assert.calledOnce(mark);
      });

      for (const [name, cursor, seq] of [
        ["equal to the held place's", rebuilt, 2],
        ["higher than the held place's", rebuilt, 3],
        ["0, with a place of no rebuild held", neverRebuilt, 0],
        ["0, with no place held", null, 0],
      ]) {
        it(`files the rows and the counts of a page whose seq is ${name}`, () => {
          mount(cursor, seq);

          sinon.assert.calledOnceWithExactly(applying, rows, {
            insertOnly: true,
            inverses: undefined,
            logSeq: null,
            syncTokensDigest: "digest-1",
          });

          assert.deepStrictEqual(LocalDatabase.syncCounts, {[key]: 3});
        });
      }
    });

    // Nothing says yet which rebuild the place to come names.
    describe("the lazy rows of a page", () => {
      const PROJECT = "MyApp.Project";
      const TASK = "MyApp.Task";

      const mount = () =>
        DataLayer.ingestMountData({
          actorKey: null,
          syncPoint: "42",
          syncRebuildSeq: 1,
          syncRows: {
            put_entity: {
              [PROJECT]: [{id: "p1"}],
              [TASK]: [{id: "t_held"}, {id: "t_page", server_updated_seq: 5}],
            },
          },
          syncTokensDigest: "digest-1",
        });

      const refilled = () =>
        [
          [PROJECT, "p1"],
          [TASK, "t_held"],
          [TASK, "t_page"],
        ]
          .filter(([type, id]) => LocalDatabase.isRefilled(type, id))
          .map(([_type, id]) => id);

      beforeEach(() => {
        applying.restore();

        const definition = {
          attributes: {id: "id", server_updated_seq: "integer"},
          relationships: {},
          serverOnly: [],
        };

        globalThis.Hologram.sync = {
          lazyTypes: [TASK],
          model: {[PROJECT]: definition, [TASK]: definition},
        };

        Model.reset();
        LocalDatabase.reset();

        DataLayer.isStoreRestored = true;
        SyncStream.syncCursor = null;
      });

      afterEach(() => {
        DataLayer.isStoreRestored = false;
        SyncStream.syncCursor = null;

        LocalDatabase.reset();
        delete globalThis.Hologram.sync;
        Model.reset();
      });

      it("are presented with no number when filed during a first fill", () => {
        LocalDatabase.putRow(TASK, {id: "t_held"});
        LocalDatabase.markCarried(TASK, "t_held");

        mount();

        assert.deepStrictEqual(refilled(), ["t_page"]);
        assert.isNull(LocalDatabase.presentedSeq(TASK, "t_page"));
      });

      it("are presented with no number when filed during a refill", () => {
        // The session vouched for the held row since the refill began, and a write was promoted
        // onto it, which marks it carried again.
        LocalDatabase.putRow(TASK, {id: "t_held"});
        LocalDatabase.beginRefill();
        LocalDatabase.unmarkCarried(TASK, "t_held");
        LocalDatabase.markCarried(TASK, "t_held");

        mount();

        assert.deepStrictEqual(refilled(), ["t_page"]);
      });

      it("keep their numbers before the store is read", () => {
        DataLayer.isStoreRestored = false;

        mount();

        assert.deepStrictEqual(refilled(), []);
        assert.equal(LocalDatabase.presentedSeq(TASK, "t_page"), "5");
      });

      it("keep their numbers in a tab that holds a place", () => {
        SyncStream.syncCursor = "12.7.1700000000000000.digest-1.p0.t0.1";

        mount();

        assert.deepStrictEqual(refilled(), []);
        assert.equal(LocalDatabase.presentedSeq(TASK, "t_page"), "5");
      });
    });

    describe("the digest of the sync tokens the page names", () => {
      const TASK = "MyApp.Task";

      const row = (id) => ({
        $waiting: {server_updated_seq: 70},
        id,
        server_created_seq: 60,
        server_updated_seq: null,
      });

      const mount = (id, syncTokensDigest) =>
        DataLayer.ingestMountData({
          actorKey: null,
          syncRows: {put_entity: {[TASK]: [row(id)]}},
          syncTokensDigest: syncTokensDigest,
        });

      beforeEach(() => {
        applying.restore();

        globalThis.Hologram.sync = {
          model: {
            [TASK]: {
              attributes: {
                id: "id",
                server_created_seq: "integer",
                server_updated_seq: "integer",
              },
              relationships: {},
              serverOnly: [],
            },
          },
        };

        Model.reset();
        LocalDatabase.reset();
      });

      afterEach(() => {
        LocalDatabase.reset();
        delete globalThis.Hologram.sync;
        Model.reset();
      });

      const numbers = (shown, hidden) => ({
        numbers: hidden === null ? {} : {server_updated_seq: hidden},
        own: false,
        shown: {server_created_seq: shown},
      });

      it("is adopted at boot, before the page's rows are filed", () => {
        mount("t1", "digest-1");

        assert.equal(LocalDatabase.syncTokensDigest(), "digest-1");

        assert.deepStrictEqual(
          LocalDatabase.waitingNumbers(TASK, "t1"),
          numbers(60, 70),
        );
      });

      it("is adopted by a page that carried no rows", () => {
        DataLayer.ingestMountData({
          actorKey: null,
          syncRows: {},
          syncTokensDigest: "digest-1",
        });

        assert.equal(LocalDatabase.syncTokensDigest(), "digest-1");
      });

      it("forgets a point held under a digest not known", () => {
        LocalDatabase.raiseFinal(100);

        mount("t1", "digest-1");

        assert.isNull(LocalDatabase.finalSeq());
        assert.isNull(LocalDatabase.baseRow(TASK, "t1").server_created_seq);
      });

      it("files the numbers of a page naming the digest held", () => {
        LocalDatabase.adoptSyncTokensDigest("digest-1");
        LocalDatabase.raiseFinal(100);

        mount("t1", "digest-1");

        assert.equal(LocalDatabase.finalSeq(), 100);
        assert.equal(LocalDatabase.baseRow(TASK, "t1").server_created_seq, 60);
        assert.equal(LocalDatabase.baseRow(TASK, "t1").server_updated_seq, 70);
      });

      it("files no number of a page naming another digest, and keeps the one held", () => {
        LocalDatabase.adoptSyncTokensDigest("digest-1");
        LocalDatabase.raiseFinal(100);

        mount("t1", "digest-2");

        assert.equal(LocalDatabase.syncTokensDigest(), "digest-1");
        assert.equal(LocalDatabase.finalSeq(), 100);
        assert.isNull(LocalDatabase.baseRow(TASK, "t1").server_created_seq);
        assert.isNull(LocalDatabase.baseRow(TASK, "t1").server_updated_seq);
        assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
      });

      it("files only the shown numbers of a page naming no digest", () => {
        LocalDatabase.adoptSyncTokensDigest("digest-1");

        mount("t1", null);

        assert.equal(LocalDatabase.syncTokensDigest(), "digest-1");

        assert.deepStrictEqual(
          LocalDatabase.waitingNumbers(TASK, "t1"),
          numbers(60, null),
        );
      });

      it("takes the numbers as they come when no digest is known on either side", () => {
        mount("t1", undefined);

        assert.isNull(LocalDatabase.syncTokensDigest());

        assert.deepStrictEqual(
          LocalDatabase.waitingNumbers(TASK, "t1"),
          numbers(60, 70),
        );
      });

      it("is the first page's when a second page names another", () => {
        mount("t1", "digest-1");
        mount("t2", "digest-2");

        assert.equal(LocalDatabase.syncTokensDigest(), "digest-1");

        assert.deepStrictEqual(
          LocalDatabase.waitingNumbers(TASK, "t1"),
          numbers(60, 70),
        );

        assert.isNull(LocalDatabase.waitingNumbers(TASK, "t2"));
      });

      it("drops an earlier page's hidden numbers when that one named none", () => {
        mount("t1", null);
        mount("t2", "digest-1");

        assert.deepStrictEqual(
          LocalDatabase.waitingNumbers(TASK, "t1"),
          numbers(60, null),
        );

        assert.deepStrictEqual(
          LocalDatabase.waitingNumbers(TASK, "t2"),
          numbers(60, 70),
        );
      });

      // The follow's reset would clear a digest adopted before it.
      it("is adopted after the reset that follows the page's user", () => {
        LocalDatabase.adoptSyncTokensDigest("digest-1");
        LocalDatabase.actorKey = "u1";
        DataLayer.isStoreRestored = true;

        sinon.stub(DataLayer, "followIdentity").callsFake(() => {
          LocalDatabase.reset();
        });

        try {
          DataLayer.ingestMountData({
            actorKey: "u2",
            syncRows: {put_entity: {[TASK]: [row("t1")]}},
            syncTokensDigest: "digest-2",
          });
        } finally {
          DataLayer.isStoreRestored = false;
          SyncStream.awaitingIdentity = false;
        }

        assert.equal(LocalDatabase.syncTokensDigest(), "digest-2");

        assert.deepStrictEqual(
          LocalDatabase.waitingNumbers(TASK, "t1"),
          numbers(60, 70),
        );
      });
    });

    // The server sends a user id no user entity can have as it is, beside no entity id.
    it("files a user id no user entity can have beside no entity id", () => {
      DataLayer.ingestMountData({
        actorEntityId: null,
        actorKey: "i7",
        syncRows: {},
      });

      assert.isNull(LocalDatabase.actorEntityId);
      assert.equal(LocalDatabase.actorKey, "i7");
    });

    it("keeps the counts an earlier page carried", () => {
      LocalDatabase.syncCounts = {"MyApp.Earlier/count/": 9};
      LocalDatabase.syncCountTypes = {"MyApp.Earlier/count/": ["MyApp.Task"]};

      DataLayer.ingestMountData({
        actorKey: null,
        syncCountTypes: {"MyApp.Later/count/": ["MyApp.Task"]},
        syncCounts: {"MyApp.Later/count/": 3},
        syncRows: {},
      });

      assert.deepStrictEqual(LocalDatabase.syncCounts, {
        "MyApp.Earlier/count/": 9,
        "MyApp.Later/count/": 3,
      });

      assert.deepStrictEqual(LocalDatabase.syncCountTypes, {
        "MyApp.Earlier/count/": ["MyApp.Task"],
        "MyApp.Later/count/": ["MyApp.Task"],
      });
    });

    it("keeps the earlier counts for mount data carrying no counts", () => {
      LocalDatabase.syncCounts = {"MyApp.Earlier/count/": 9};
      LocalDatabase.syncCountTypes = {"MyApp.Earlier/count/": ["MyApp.Task"]};

      DataLayer.ingestMountData({actorKey: null, syncRows: {}});

      assert.deepStrictEqual(LocalDatabase.syncCounts, {
        "MyApp.Earlier/count/": 9,
      });
    });

    it("takes a newer number and its types for a count already held", () => {
      LocalDatabase.syncCounts = {"MyApp.Held/count/": 9};
      LocalDatabase.syncCountTypes = {"MyApp.Held/count/": ["MyApp.Task"]};

      DataLayer.ingestMountData({
        actorKey: null,
        syncCountTypes: {"MyApp.Held/count/": ["MyApp.Note"]},
        syncCounts: {"MyApp.Held/count/": 10},
        syncRows: {},
      });

      assert.deepStrictEqual(LocalDatabase.syncCounts, {
        "MyApp.Held/count/": 10,
      });

      assert.deepStrictEqual(LocalDatabase.syncCountTypes, {
        "MyApp.Held/count/": ["MyApp.Note"],
      });
    });

    it("drops the earlier counts when the page is for another user", () => {
      LocalDatabase.actorKey = "u1";
      LocalDatabase.syncCounts = {"MyApp.Earlier/count/": 9};
      LocalDatabase.syncCountTypes = {"MyApp.Earlier/count/": ["MyApp.Task"]};

      DataLayer.ingestMountData({
        actorKey: "u2",
        syncCountTypes: {"MyApp.Later/count/": ["MyApp.Task"]},
        syncCounts: {"MyApp.Later/count/": 3},
        syncRows: {},
      });

      assert.deepStrictEqual(LocalDatabase.syncCounts, {
        "MyApp.Later/count/": 3,
      });

      assert.deepStrictEqual(LocalDatabase.syncCountTypes, {
        "MyApp.Later/count/": ["MyApp.Task"],
      });
    });

    // A user who signed out and back in has one id, so only the period tells the two visits apart.
    it("drops the earlier counts when the identity period changed under the same id", () => {
      LocalDatabase.actorKey = "u1";
      LocalDatabase.syncCounts = {"MyApp.Earlier/count/": 9};
      LocalDatabase.syncCountTypes = {"MyApp.Earlier/count/": ["MyApp.Task"]};

      IdentityTracker.period = "period-2";

      DataLayer.ingestMountData({
        actorKey: "u1",
        syncRows: {},
      });

      assert.deepStrictEqual(LocalDatabase.syncCounts, {});
      assert.deepStrictEqual(LocalDatabase.syncCountTypes, {});
      assert.equal(LocalDatabase.syncCountsPeriod, "period-2");
    });

    // The identity can change between a page arriving and its mount, so a count the old identity's
    // page carried must not pass for the new one's.
    it("files a late page's counts under the period it was rendered in", () => {
      IdentityTracker.period = "period-2";

      DataLayer.ingestMountData({
        actorKey: 9007199254740992,
        identityPeriod: "period-1",
        syncCountTypes: {"MyApp.Late/count/": ["MyApp.Task"]},
        syncCounts: {"MyApp.Late/count/": 42},
        syncRows: {},
      });

      assert.equal(LocalDatabase.syncCountsPeriod, "period-1");

      DataLayer.ingestMountData({
        actorKey: 9007199254740992,
        identityPeriod: "period-2",
        syncRows: {},
      });

      assert.deepStrictEqual(LocalDatabase.syncCounts, {});
      assert.deepStrictEqual(LocalDatabase.syncCountTypes, {});
    });

    it("keeps the earlier counts while the identity period lasts", () => {
      IdentityTracker.period = "period-1";
      LocalDatabase.syncCountsPeriod = "period-1";
      LocalDatabase.syncCounts = {"MyApp.Earlier/count/": 9};

      DataLayer.ingestMountData({actorKey: null, syncRows: {}});

      assert.deepStrictEqual(LocalDatabase.syncCounts, {
        "MyApp.Earlier/count/": 9,
      });
    });

    it("drops the earlier counts when a visitor signs in", () => {
      LocalDatabase.syncCounts = {"MyApp.Earlier/count/": 9};

      DataLayer.ingestMountData({actorKey: "u1", syncRows: {}});

      assert.deepStrictEqual(LocalDatabase.syncCounts, {});
    });

    it("drops the earlier counts when the user signs out", () => {
      LocalDatabase.actorKey = "u1";
      LocalDatabase.syncCounts = {"MyApp.Earlier/count/": 9};

      DataLayer.ingestMountData({actorKey: null, syncRows: {}});

      assert.deepStrictEqual(LocalDatabase.syncCounts, {});
    });

    it("leaves the database as it was for mount data carrying no rows", () => {
      LocalDatabase.syncCounts = {"MyApp.Held/count/": 9};

      DataLayer.ingestMountData({actorKey: "u1", syncCounts: {}});

      sinon.assert.notCalled(applying);

      assert.isNull(LocalDatabase.actorKey);
      assert.isNull(LocalDatabase.actorEntityId);
      assert.deepStrictEqual(LocalDatabase.syncCounts, {
        "MyApp.Held/count/": 9,
      });
    });
  });

  describe("holdsOtherUser()", () => {
    afterEach(() => {
      DataLayer.isStoreRestored = false;
      LocalDatabase.actorKey = null;
    });

    it("is true for another user once the store is read", () => {
      DataLayer.isStoreRestored = true;
      LocalDatabase.actorKey = "u1";

      assert.isTrue(DataLayer.holdsOtherUser("u2"));
    });

    it("is false for the user it holds", () => {
      DataLayer.isStoreRestored = true;
      LocalDatabase.actorKey = "u1";

      assert.isFalse(DataLayer.holdsOtherUser("u1"));
    });

    it("takes undefined and null as the same visitor", () => {
      DataLayer.isStoreRestored = true;
      LocalDatabase.actorKey = undefined;

      assert.isFalse(DataLayer.holdsOtherUser(null));
    });

    // The document's first mount is what says who it is for.
    it("is false before the store is read", () => {
      LocalDatabase.actorKey = "u1";

      assert.isFalse(DataLayer.holdsOtherUser("u2"));
    });
  });

  describe("catchUpIdentity()", () => {
    let reconnecting, timers, wasStarted;

    // Runs a catch-up, then lets the stream's moment to tell the tab pass.
    const catchUp = () => {
      DataLayer.catchUpIdentity();
      timers.tick(DataLayer.CATCH_UP_DELAY_MS);
    };

    beforeEach(() => {
      timers = sinon.useFakeTimers({toFake: ["setTimeout", "clearTimeout"]});

      wasStarted = Sse.isStarted;
      Sse.isStarted = true;

      reconnecting = sinon.stub(Sse, "reconnect");

      // A follow to another user starts the tab over.
      sinon.stub(Deltas, "apply").returns(new Set());
      sinon.stub(SyncStream, "scheduleRender");

      IdentityTracker.init("1.tag-1");
      IdentityTracker.observe("2.tag-2");

      DataLayer.caughtUpTag = null;
      LocalDatabase.reset();
      LocalDatabase.actorKey = "u1";
      Replica.reset();
      SyncStream.followedTag = "1.tag-1";
    });

    afterEach(() => {
      clearTimeout(DataLayer.catchUpTimer);
      DataLayer.catchUpTimer = null;

      Sse.isStarted = wasStarted;

      IdentityTracker.documentPeriod = null;
      IdentityTracker.period = null;
      IdentityTracker.periods = new Set();
      IdentityTracker.tag = null;

      DataLayer.caughtUpTag = null;
      LocalDatabase.reset();
      LocalDatabase.actorKey = null;
      LocalDatabase.actorEntityId = null;
      Replica.reset();
      SyncStream.awaitingIdentity = false;
      SyncStream.awaitingPair = false;
      SyncStream.followedTag = null;
      SyncStream.laggingCookie = false;
      SyncStream.rowsChangedSinceRender = false;
      SyncStream.syncCursor = null;
    });

    it("opens a new stream for an identity the tab doesn't follow", () => {
      catchUp();

      sinon.assert.calledOnce(reconnecting);
    });

    // The reply names only the tag: the handshake names who the session serves.
    it("follows nothing itself", () => {
      catchUp();

      assert.equal(SyncStream.followedTag, "1.tag-1");
      assert.equal(LocalDatabase.actorKey, "u1");
    });

    it("gives the stream a moment to tell the tab of the identity", () => {
      DataLayer.catchUpIdentity();
      timers.tick(DataLayer.CATCH_UP_DELAY_MS - 1);

      sinon.assert.notCalled(reconnecting);
    });

    // The reply usually lands before the stream's word on the change, which a new stream would only
    // repeat.
    it("leaves the stream alone when it tells the tab of the identity meanwhile", () => {
      DataLayer.catchUpIdentity();

      DataLayer.followIdentity({
        actorEntityId: "entity-2",
        actorKey: "u2",
        identityTag: "2.tag-2",
      });

      timers.tick(DataLayer.CATCH_UP_DELAY_MS);

      sinon.assert.notCalled(reconnecting);
    });

    it("catches up with the identity of the latest reply once the moment is over", () => {
      DataLayer.catchUpIdentity();
      IdentityTracker.observe("3.tag-3");
      DataLayer.catchUpIdentity();
      timers.tick(DataLayer.CATCH_UP_DELAY_MS);

      sinon.assert.calledOnce(reconnecting);
      assert.equal(DataLayer.caughtUpTag, "3.tag-3");
    });

    it("leaves the stream alone for the identity the tab follows", () => {
      SyncStream.followedTag = "2.tag-2";

      catchUp();

      sinon.assert.notCalled(reconnecting);
    });

    it("opens no stream before the page has", () => {
      Sse.isStarted = false;

      catchUp();

      sinon.assert.notCalled(reconnecting);
    });

    it("opens no stream while no identity is known", () => {
      IdentityTracker.tag = null;

      catchUp();

      sinon.assert.notCalled(reconnecting);
    });

    // A follow of an identity it couldn't take for the latest, or a mount, has one coming.
    it("opens no stream for a tab waiting to hear who it serves", () => {
      SyncStream.awaitingIdentity = true;

      catchUp();

      sinon.assert.notCalled(reconnecting);
    });

    // A reply that lands while the handshake is on its way would throw that handshake away, and
    // one that names no tag follows nothing.
    it("opens one stream per identity", () => {
      catchUp();
      catchUp();

      sinon.assert.calledOnce(reconnecting);
    });

    it("opens another stream for the next identity", () => {
      catchUp();
      IdentityTracker.observe("3.tag-3");
      catchUp();

      sinon.assert.calledTwice(reconnecting);
    });

    // A cookie set back brings an earlier tag back, stamp and all.
    it("catches up with a tag again once the tab has followed another", () => {
      catchUp();

      DataLayer.followIdentity({
        actorEntityId: "entity-3",
        actorKey: "u3",
        identityTag: "3.tag-3",
      });

      IdentityTracker.tag = "2.tag-2";
      catchUp();

      sinon.assert.calledTwice(reconnecting);
    });

    // An older cookie set back while the handshake was on its way names the tag the tab follows,
    // and a later reply can bring the newer one back.
    it("catches up with a tag again once a handshake names the one the tab follows", () => {
      catchUp();

      IdentityTracker.tag = "1.tag-1";

      DataLayer.takeHandshake({
        actorEntityId: "entity-1",
        actorKey: "u1",
        identityTag: "1.tag-1",
        replica: null,
      });

      IdentityTracker.tag = "2.tag-2";
      catchUp();

      sinon.assert.calledTwice(reconnecting);
    });

    // Without a tag the handshake follows nothing, and a stream per reply would follow nothing too.
    it("waits for a handshake that names a tag", () => {
      catchUp();

      DataLayer.takeHandshake({
        actorEntityId: "entity-1",
        actorKey: "u1",
        identityTag: null,
        replica: null,
      });

      catchUp();

      sinon.assert.calledOnce(reconnecting);
    });

    // Its handshake names the new user, and the tab follows it there.
    it("is answered by the handshake's follow", () => {
      catchUp();

      DataLayer.takeHandshake({
        actorEntityId: "entity-2",
        actorKey: "u2",
        identityTag: "2.tag-2",
        replica: {id: "replica-2", token: "token-2"},
      });

      catchUp();

      sinon.assert.calledOnce(reconnecting);
      assert.equal(LocalDatabase.actorKey, "u2");
      assert.equal(SyncStream.followedTag, "2.tag-2");
      assert.deepStrictEqual(Replica.current(), {
        id: "replica-2",
        token: "token-2",
      });

      clearHandshakeWake();
    });
  });

  describe("followIdentity()", () => {
    const TASK = "MyApp.Task";

    const pair = {id: "replica-2", token: "token-2"};

    const sealed = (id) => {
      Batches.open("tasks");
      Batches.current().append({
        entity_id: id,
        entity_type: TASK,
        op: "delete",
        stamp: 1,
      });

      return Batches.close();
    };

    let originalTracker, persisting, rendering;

    beforeEach(() => {
      originalTracker = {
        documentPeriod: IdentityTracker.documentPeriod,
        period: IdentityTracker.period,
        periods: IdentityTracker.periods,
        tag: IdentityTracker.tag,
      };

      globalThis.Hologram.sync = {
        model: {
          [TASK]: {
            attributes: {id: "id", title: "string"},
            relationships: {},
            serverOnly: [],
          },
        },
      };

      Model.reset();
      Batches.reset();
      Replica.reset();
      LocalDatabase.reset();
      IdentityTracker.init("1.tag-1");

      LocalDatabase.actorKey = "u1";
      LocalDatabase.actorEntityId = "entity-1";
      LocalDatabase.putRow(TASK, {id: "t1", title: "the first user's"});

      SyncStream.followedTag = null;
      SyncStream.rowsChangedSinceRender = false;
      SyncStream.syncCursor = "place-1";

      Replica.adopt({id: "replica-1", token: "token-1"});

      persisting = sinon.stub(Durability, "persistReplica");
      rendering = sinon.stub(SyncStream, "scheduleRender");
    });

    afterEach(() => {
      Object.assign(IdentityTracker, originalTracker);

      Batches.reset();
      Replica.reset();
      LocalDatabase.reset();

      LocalDatabase.actorKey = null;
      LocalDatabase.actorEntityId = null;

      SyncStream.awaitingIdentity = false;
      SyncStream.awaitingPair = false;
      SyncStream.followedTag = null;
      SyncStream.laggingCookie = false;
      SyncStream.rowsChangedSinceRender = false;
      SyncStream.syncCursor = null;

      Tabs.leader = true;
      Tabs.name = null;
      Tabs.takingLead = false;

      delete globalThis.Hologram.sync;
    });

    const followToSecondUser = (fields = {}, options) =>
      DataLayer.followIdentity(
        {
          actorEntityId: "entity-2",
          actorKey: "u2",
          identityTag: "2.tag-2",
          ...fields,
        },
        options,
      );

    // A tab in a group, for what a follow does before the move is under way.
    const inGroup = (follow) => {
      const originalMode = Durability.mode;

      Durability.mode = "indexeddb";
      Tabs.name = "hologram.1.model.u1";

      sinon.stub(Tabs, "move").returns(new Promise(() => {}));

      try {
        follow();
      } finally {
        Durability.mode = originalMode;
        Tabs.name = null;
      }
    };

    it("tells the stream's client who the user is, so it drops what it holds for others", () => {
      const noting = sinon.stub(Sse, "noteIdentity");

      followToSecondUser();

      sinon.assert.calledOnceWithExactly(noting, {
        actorKey: "u2",
        identityTag: "2.tag-2",
      });
    });

    it("tells the stream's client nothing for an identity from before the current one", () => {
      const noting = sinon.stub(Sse, "noteIdentity");
      sinon.stub(Client, "settleIdentity").returns(new Promise(() => {}));

      followToSecondUser({identityTag: "0.tag-0"});

      sinon.assert.notCalled(noting);
    });

    // The server may have applied one whose answer never came, and only the pair it went under
    // tells it so.
    describe("and back, with batches no store holds", () => {
      let originalMode;

      const followBack = () =>
        DataLayer.followIdentity({
          actorEntityId: "entity-1",
          actorKey: "u1",
          identityTag: "3.tag-3",
        });

      beforeEach(() => {
        originalMode = Durability.mode;
        Durability.mode = "memory";
      });

      afterEach(() => {
        Durability.mode = originalMode;
      });

      it("sends them under the pair they went under", () => {
        const batch = sealed("t1");

        followToSecondUser();
        Replica.adoptOwn({id: "replica-2", token: "token-2"});
        followBack();

        assert.deepStrictEqual(Batches.pending, [batch]);
        assert.deepStrictEqual(Replica.current(), {
          id: "replica-1",
          token: "token-1",
        });
        assert.isFalse(SyncStream.holdsWrites());
      });

      // A number this tab spent under its group's pair would be recorded nowhere.
      it("brings back a pair its group shared as shared", () => {
        sealed("t1");

        followToSecondUser();
        Replica.adoptOwn({id: "replica-2", token: "token-2"});
        followBack();

        assert.equal(Replica.id, "replica-1");
        assert.isFalse(Replica.minted);
      });

      it("brings back a pair minted for this tab as minted", () => {
        Replica.adoptOwn({id: "replica-1", token: "token-1"});
        sealed("t1");

        followToSecondUser();
        followBack();

        assert.equal(Replica.id, "replica-1");
        assert.isTrue(Replica.minted);
      });

      describe("in a tab waiting for a pair of its own", () => {
        const page = {id: "replica-1", token: "token-1"};
        const next = {id: "replica-3", token: "token-3"};

        let batch, sent;

        const takeNext = () =>
          DataLayer.takeHandshake({
            actorEntityId: "entity-1",
            actorKey: "u1",
            identityTag: "3.tag-3",
            replica: next,
          });

        beforeEach(() => {
          sent = [];

          sinon.stub(Writes, "send").callsFake(async ({seq}) => {
            sent.push({replicaId: Replica.id, seq});

            return {
              overridden_values: {},
              replacement_values: {},
              status: "confirmed",
            };
          });

          batch = sealed("t1");

          Replica.offer(page);
          Replica.requestOwn();

          followToSecondUser();
        });

        it("sends them once, under the pair of the handshake that brings the user back", async () => {
          takeNext();
          await DataLayer.wakeSender();

          assert.deepStrictEqual(sent, [{replicaId: next.id, seq: 1}]);
          assert.isTrue(Replica.minted);
          assert.deepStrictEqual(Batches.pending, []);
        });

        // The reply names no pair, so the stream is opened again for one.
        it("holds them after a command's reply until the next handshake", async () => {
          const originalIsStarted = Sse.isStarted;
          const originalIsStoreRestored = DataLayer.isStoreRestored;
          const reconnecting = sinon.stub(Sse, "reconnect");

          DataLayer.isStoreRestored = true;
          Sse.isStarted = true;

          try {
            DataLayer.followReplyIdentity({
              actorEntityId: "entity-1",
              actorKey: "u1",
              identityTag: "3.tag-3",
            });

            await Batches.flush();

            sinon.assert.calledOnce(reconnecting);
            assert.deepStrictEqual(sent, []);
            assert.deepStrictEqual(Batches.pending, [batch]);

            takeNext();
            await DataLayer.wakeSender();

            assert.deepStrictEqual(sent, [{replicaId: next.id, seq: 1}]);
          } finally {
            DataLayer.isStoreRestored = originalIsStoreRestored;
            Sse.isStarted = originalIsStarted;
          }
        });
      });

      it("holds no pair for a user with none waiting", () => {
        followToSecondUser();
        followBack();

        assert.isNull(Replica.id);
      });

      it("keeps the pair until its user returns", () => {
        sealed("t1");

        followToSecondUser();
        DataLayer.followIdentity({actorKey: "u3", identityTag: "3.tag-3"});
        DataLayer.followIdentity({
          actorEntityId: "entity-1",
          actorKey: "u1",
          identityTag: "4.tag-4",
        });

        assert.equal(Replica.id, "replica-1");
      });
    });

    describe("to another user", () => {
      it("drops the previous user's rows", () => {
        followToSecondUser();

        assert.isNull(LocalDatabase.getRow(TASK, "t1"));
      });

      it("answers for the new user", () => {
        followToSecondUser();

        assert.equal(LocalDatabase.actorKey, "u2");
        assert.equal(LocalDatabase.actorEntityId, "entity-2");
      });

      it("takes a sign-out as nobody", () => {
        followToSecondUser({actorEntityId: undefined, actorKey: null});

        assert.isNull(LocalDatabase.actorKey);
        assert.isNull(LocalDatabase.actorEntityId);
      });

      it("gives up the place, which dated the previous user's rows", () => {
        followToSecondUser();

        assert.isNull(SyncStream.syncCursor);
      });

      it("has the next action compute its fields again and asks for a render", () => {
        followToSecondUser();

        assert.isTrue(SyncStream.rowsChangedSinceRender);
        sinon.assert.calledOnce(rendering);
      });

      it("has the next action render the page first", () => {
        followToSecondUser();

        assert.isTrue(DataLayer.isRenderedForPreviousUser);
      });

      it("takes the registry's components as rendered for the previous user", () => {
        const mark = sinon.stub(ComponentRegistry, "markForPreviousUser");

        followToSecondUser();
        mark.restore();

        sinon.assert.calledOnce(mark);
      });

      it("takes in the new user's own row", () => {
        const applying = sinon.stub(Deltas, "apply").returns(new Set());
        const inverses = {"MyApp.User": {teams: ["MyApp.Team", "members"]}};
        const userRow = {put_entity: {"MyApp.User": [{id: "entity-2"}]}};

        followToSecondUser({inverses, userRow});

        sinon.assert.calledOnceWithExactly(applying, userRow, {
          insertOnly: true,
          inverses,
          syncTokensDigest: null,
        });
      });

      for (const [title, isStoreRestored] of [
        ["presents the new user's row of a lazy type with no number", true],
        ["leaves that row to the store read when it comes", false],
      ]) {
        it(title, () => {
          globalThis.Hologram.sync.lazyTypes = [TASK];
          DataLayer.isStoreRestored = isStoreRestored;

          try {
            followToSecondUser({
              syncTokensDigest: "digest-1",
              userRow: {put_entity: {[TASK]: [{id: "entity-2"}]}},
            });

            assert.isNotNull(LocalDatabase.baseRow(TASK, "entity-2"));

            assert.equal(
              LocalDatabase.isRefilled(TASK, "entity-2"),
              isStoreRestored,
            );
          } finally {
            DataLayer.isStoreRestored = false;
          }
        });
      }

      describe("the digest of the sync tokens the user row's message names", () => {
        const userRow = {
          put_entity: {
            [TASK]: [
              {
                $waiting: {server_updated_seq: 70},
                id: "entity-2",
                server_created_seq: 60,
                server_updated_seq: null,
              },
            ],
          },
        };

        const numbers = (hidden) => ({
          numbers: hidden,
          own: false,
          shown: {server_created_seq: 60},
        });

        it("is adopted, and the row keeps its hidden numbers under it", () => {
          followToSecondUser({syncTokensDigest: "digest-1", userRow});

          assert.equal(LocalDatabase.syncTokensDigest(), "digest-1");

          // A page naming the same digest.
          LocalDatabase.adoptSyncTokensDigest("digest-1");

          assert.deepStrictEqual(
            LocalDatabase.waitingNumbers(TASK, "entity-2"),
            numbers({server_updated_seq: 70}),
          );
        });

        it("is adopted in place of the digest held for the previous user", () => {
          LocalDatabase.adoptSyncTokensDigest("digest-1");
          LocalDatabase.raiseFinal(100);

          followToSecondUser({syncTokensDigest: "digest-2", userRow});

          assert.equal(LocalDatabase.syncTokensDigest(), "digest-2");
          assert.isNull(LocalDatabase.finalSeq());

          assert.deepStrictEqual(
            LocalDatabase.waitingNumbers(TASK, "entity-2"),
            numbers({server_updated_seq: 70}),
          );
        });

        it("is not adopted without a row", () => {
          followToSecondUser({syncTokensDigest: "digest-1"});

          assert.isNull(LocalDatabase.syncTokensDigest());
        });

        it("is read as a page's naming no digest when it is null", () => {
          followToSecondUser({syncTokensDigest: null, userRow});

          assert.isNull(LocalDatabase.syncTokensDigest());

          LocalDatabase.adoptSyncTokensDigest("digest-1");

          assert.deepStrictEqual(
            LocalDatabase.waitingNumbers(TASK, "entity-2"),
            numbers({}),
          );
        });
      });

      // A page mounting before the store is read can't vouch for a row read outside its render.
      it("has the store read keep the stored copy of the new user's row", () => {
        const userRow = {put_entity: {"MyApp.User": [{id: "entity-2"}]}};
        const stored = {id: "entity-2", name: "Stored"};

        sinon
          .stub(Deltas, "apply")
          .callsFake(() =>
            LocalDatabase.putRow("MyApp.User", {id: "entity-2", name: "Read"}),
          );

        followToSecondUser({userRow});
        LocalDatabase.noteCarriedPoint("100", "digest-1");

        LocalDatabase.restore(
          [{facts: {}, id: "entity-2", row: stored, type: "MyApp.User"}],
          null,
          "50.7.1700000000000000.digest-1.p0.t0",
          true,
          "digest-1",
        );

        assert.deepStrictEqual(
          LocalDatabase.baseRow("MyApp.User", "entity-2"),
          stored,
        );
      });

      it("lets the previous user's batches go", () => {
        sealed("t2");

        followToSecondUser();

        assert.deepStrictEqual(Batches.pending, []);
        assert.isFalse(Overlay.names(TASK, "t2"));
      });

      it("answers that it moved the tab", () => {
        assert.isTrue(followToSecondUser());
      });

      // One it took while the previous user was signed in, or still waits for.
      it("forgets the pair of its own this tab took or waits for", () => {
        Replica.adoptOwn({id: "replica-1", token: "token-1"});
        Replica.requestOwn();

        followToSecondUser();

        assert.isFalse(Replica.minted);
        assert.isFalse(Replica.awaitingOwn);
      });

      // The store or the new user's group hands it the new user's pair once the move settles.
      it("holds no pair in a group", () => {
        Replica.fresh = {id: "replica-1", token: "token-1"};

        inGroup(() => followToSecondUser());

        assert.isNull(Replica.id);
        assert.isNull(Replica.fresh);
        assert.isTrue(SyncStream.holdsWrites());
      });

      // The stream's listener opens a new one, whose handshake hands the tab a pair of its own.
      describe("in no group", () => {
        let reconnecting, wasStarted;

        beforeEach(() => {
          wasStarted = Sse.isStarted;
          Sse.isStarted = true;

          reconnecting = sinon.stub(Sse, "reconnect");
        });

        afterEach(() => {
          Sse.isStarted = wasStarted;
        });

        it("holds no pair", () => {
          Replica.fresh = {id: "replica-1", token: "token-1"};

          followToSecondUser();

          assert.isNull(Replica.id);
          assert.isNull(Replica.token);
          assert.isNull(Replica.fresh);
          assert.isTrue(SyncStream.holdsWrites());
        });

        // Left to the caller: a handshake's follow opens the stream it was made for.
        it("opens no stream itself", () => {
          followToSecondUser();

          sinon.assert.notCalled(reconnecting);
        });

        // The follow drops the pair the tab held, and the handshake that told it of the new user
        // hands it the new one.
        it("takes the pair of a handshake that tells it of the new user", () => {
          DataLayer.takeHandshake({
            actorEntityId: "entity-2",
            actorKey: "u2",
            identityTag: "2.tag-2",
            replica: pair,
          });

          assert.equal(LocalDatabase.actorKey, "u2");
          assert.deepStrictEqual(Replica.current(), pair);
          assert.isNull(Replica.fresh);
          assert.isFalse(SyncStream.holdsWrites());

          clearHandshakeWake();
        });
      });

      // The move settles a lead before the tab sends, and the lead reads the new user's pair from
      // the store, where a pair taken up now would be written over it.
      it("takes no pair from a handshake that moves it to the new user's group", () => {
        const originalMode = Durability.mode;

        Durability.mode = "indexeddb";
        Tabs.name = "hologram.1.model.u1";

        // A move whose lock was granted at once, before its lead settles: a tab still waiting for
        // the lock is a follower, which takes no pair anyway.
        sinon.stub(Tabs, "move").callsFake((name) => {
          Tabs.name = name;
          Tabs.leader = true;
          Tabs.takingLead = true;

          return new Promise(() => {});
        });

        try {
          DataLayer.takeHandshake({
            actorEntityId: "entity-2",
            actorKey: "u2",
            identityTag: "2.tag-2",
            replica: pair,
          });

          assert.isNull(Replica.id);
          assert.deepStrictEqual(Replica.fresh, pair);
          sinon.assert.notCalled(persisting);
        } finally {
          Durability.mode = originalMode;
        }
      });

      it("goes on waiting for a pair", () => {
        SyncStream.awaitingPair = true;

        followToSecondUser();

        assert.isTrue(SyncStream.awaitingPair);
      });

      // The previous user's pair would be sent under the new user's session, or written into
      // their slot, and the page offered it for the previous user too.
      it("holds no pair", () => {
        Replica.fresh = {id: "replica-1", token: "token-1"};

        followToSecondUser();

        assert.isNull(Replica.id);
        assert.isNull(Replica.token);
        assert.isNull(Replica.fresh);
      });

      // With no pair a send could only be refused.
      it("waits for a pair", () => {
        followToSecondUser();

        assert.isTrue(SyncStream.holdsWrites());
      });

      it("holds the pair slot for the new user", () => {
        Replica.owner = "u1";

        followToSecondUser();

        assert.equal(Replica.owner, "u2");
      });

      it("stays in no group when the tab is in none", () => {
        const moving = sinon.stub(Tabs, "move").resolves(null);

        followToSecondUser();

        sinon.assert.notCalled(moving);
      });

      // What the previous user's group shares is theirs: their store's claim, their pair, their
      // queue.
      describe("in a group", () => {
        const resumed = {
          batches: [{seq: 4, writes: []}],
          cursor: "place-2",
          placeIsWhole: true,
          readForeign: false,
          seq: 5,
        };

        const visit = {};

        let adopting,
          dissolving,
          flushing,
          loading,
          moving,
          posting,
          readying,
          reconnecting,
          restoring,
          resumingFrom,
          wasMode,
          wasStarted;

        beforeEach(() => {
          wasMode = Durability.mode;
          wasStarted = Sse.isStarted;

          Durability.mode = "indexeddb";
          Sse.isStarted = true;
          Tabs.name = "hologram.1.model.u1";

          adopting = sinon.stub(Batches, "adopt");
          dissolving = sinon.stub(Tabs, "dissolve");
          flushing = sinon.stub(Batches, "flush");
          loading = sinon.stub(Durability, "load").resolves();
          moving = sinon.stub(Tabs, "move").resolves(visit);
          posting = sinon.stub(Tabs, "post");
          readying = sinon.stub(Tabs, "ready");
          reconnecting = sinon.stub(Sse, "reconnect");
          restoring = sinon.stub(Durability, "restore").returns(resumed);
          resumingFrom = sinon.stub(Batches, "resumeFrom");

          sinon.stub(Tabs, "isVisit").callsFake((given) => given === visit);
        });

        afterEach(() => {
          Durability.mode = wasMode;
          Sse.isStarted = wasStarted;
          Tabs.name = null;
          SyncStream.heldSync = false;
          SyncStream.placeIsWhole = false;
        });

        const settle = () => new Promise((resolve) => setTimeout(resolve, 0));

        it("moves the tab to the new user's group", async () => {
          followToSecondUser();
          await settle();

          sinon.assert.calledOnceWithExactly(
            moving,
            Durability.groupName("u2"),
          );
        });

        // Joined first, read after, as a page load does.
        it("takes up what the store holds for the new user", async () => {
          Tabs.leader = false;

          followToSecondUser();
          await settle();

          assert.isTrue(moving.calledBefore(loading));
          sinon.assert.calledOnceWithExactly(restoring, false, false);
          sinon.assert.calledOnceWithExactly(resumingFrom, 5);
          sinon.assert.calledOnceWithExactly(adopting, resumed.batches);
          sinon.assert.calledOnceWithExactly(readying, false);
          sinon.assert.calledOnceWithExactly(posting, {kind: "joined"});
          sinon.assert.calledOnce(flushing);

          assert.equal(SyncStream.syncCursor, "place-2");
          assert.isTrue(SyncStream.placeIsWhole);
        });

        it("wakes the sender of the old databases once it has moved", async () => {
          const draining = sinon.stub(OldDatabases, "drain");

          followToSecondUser();
          sinon.assert.notCalled(draining);

          await settle();

          sinon.assert.calledOnceWithExactly(draining);
          assert.isTrue(draining.calledAfter(readying));
        });

        // A store of another user's gives no place, and the tab readies as one that read it.
        it("takes up a store of another user's with no place", async () => {
          Tabs.leader = false;
          restoring.returns({...resumed, cursor: null, readForeign: true});

          followToSecondUser();
          await settle();

          sinon.assert.calledOnceWithExactly(readying, true);
          assert.isNull(SyncStream.syncCursor);
        });

        // Only the current visit's read counts: a newer move loads again.
        it("reads the store for the visit it moved to", async () => {
          followToSecondUser();
          await settle();

          const isCurrent = loading.firstCall.args[0];

          assert.isTrue(isCurrent());

          Tabs.isVisit.callsFake(() => false);

          assert.isFalse(isCurrent());
        });

        it("asks for sync again when it leads the new group", async () => {
          followToSecondUser();
          await settle();

          sinon.assert.calledOnce(reconnecting);
        });

        it("closes the sync session its stream held when it follows", async () => {
          SyncStream.heldSync = true;
          Tabs.leader = false;

          followToSecondUser();
          await settle();

          sinon.assert.calledOnce(reconnecting);
        });

        // A follow a handshake made: the stream that handshake opens replaces the one that held it.
        it("leaves a sync session to the caller that says it's closed", async () => {
          SyncStream.heldSync = true;
          Tabs.leader = false;

          followToSecondUser({}, {heldSync: false});
          await settle();

          sinon.assert.notCalled(reconnecting);
        });

        // The lock came to it while it read, so it judges whose the store is as the tab that leads,
        // and the page's rows as one that follows (see Tabs.leadsFromStore). The lead it takes at
        // ready() opens its own stream.
        it("takes up the store as the leader when handed the lead while it read", async () => {
          Tabs.leader = false;

          loading.callsFake(async () => {
            Tabs.leader = true;
            sinon.stub(Tabs, "leadsFromStore").returns(false);
          });

          followToSecondUser();
          await settle();

          sinon.assert.calledOnceWithExactly(restoring, true, false);
          sinon.assert.notCalled(reconnecting);
        });

        it("takes up the store as one that leads from its place when it led from the join", async () => {
          followToSecondUser();
          await settle();

          sinon.assert.calledOnceWithExactly(restoring, true, true);
        });

        it("leaves the stream to a lead handed over while it read, though it held sync", async () => {
          Tabs.leader = false;
          SyncStream.heldSync = true;

          loading.callsFake(async () => {
            Tabs.leader = true;
            sinon.stub(Tabs, "leadsFromStore").returns(false);
          });

          followToSecondUser();
          await settle();

          sinon.assert.notCalled(reconnecting);
        });

        it("keeps a stream that held no sync when it follows", async () => {
          Tabs.leader = false;

          followToSecondUser();
          await settle();

          sinon.assert.notCalled(reconnecting);
        });

        // The page opens one after the mount, which greets as the tab now stands.
        it("opens no stream before the page has", async () => {
          Sse.isStarted = false;

          followToSecondUser();
          await settle();

          sinon.assert.notCalled(reconnecting);
        });

        it("stops when a newer move took the tab elsewhere while it joined", async () => {
          moving.resolves(null);

          followToSecondUser();
          await settle();

          sinon.assert.notCalled(loading);
          sinon.assert.notCalled(restoring);
        });

        it("takes up nothing when a newer move took the tab elsewhere while it read", async () => {
          loading.callsFake(async () => {
            Tabs.isVisit.callsFake(() => false);
          });

          followToSecondUser();
          await settle();

          sinon.assert.notCalled(restoring);
          sinon.assert.notCalled(readying);
          sinon.assert.notCalled(reconnecting);
        });

        describe("when the store already stopped", () => {
          let disowning, leaving;

          beforeEach(() => {
            disowning = sinon.stub(Batches, "disown");
            leaving = sinon.stub(Tabs, "leave");

            Durability.mode = "memory";
          });

          // Joined, it could lead the new user's tabs from memory.
          it("leaves its group and joins no other", async () => {
            followToSecondUser();
            await settle();

            sinon.assert.calledOnce(leaving);
            sinon.assert.notCalled(moving);
            sinon.assert.notCalled(loading);
          });

          // The ones it made since the store stopped were never stored.
          it("keeps the batches it holds", async () => {
            followToSecondUser();
            await settle();

            sinon.assert.notCalled(disowning);
          });

          it("asks for sync as a replica of its own", async () => {
            Tabs.leader = false;

            followToSecondUser();
            await settle();

            sinon.assert.calledOnce(reconnecting);
          });

          // It left its group, so the group's pair isn't its to send under: its reconnect's
          // handshake hands it one of its own.
          it("holds no pair until its own stream hands it one", async () => {
            followToSecondUser();
            await settle();

            assert.isNull(Replica.id);
            assert.isNull(Replica.fresh);
            assert.isTrue(SyncStream.holdsWrites());
          });
        });

        describe("when the store can't be read", () => {
          let disowning, leaving;

          beforeEach(() => {
            disowning = sinon.stub(Batches, "disown");
            leaving = sinon.stub(Tabs, "leave");

            loading.callsFake(async () => {
              Durability.mode = "memory";
            });
          });

          // As at boot: with nothing stored, there is nothing to share.
          it("leaves the group", async () => {
            followToSecondUser();
            await settle();

            sinon.assert.calledOnce(leaving);
            sinon.assert.notCalled(restoring);
          });

          // They're in the store, where another tab sends them under its own pair.
          it("lets go of the batches the store holds, though it leads", async () => {
            followToSecondUser();
            await settle();

            sinon.assert.calledOnce(disowning);
            sinon.assert.notCalled(dissolving);
          });

          // A filing still out decides whether its batch is one the store holds.
          it("lets go of them once its filings settle", async () => {
            let filed;

            sinon
              .stub(Batches, "recorded")
              .returns(new Promise((resolve) => (filed = resolve)));

            followToSecondUser();
            await settle();

            sinon.assert.notCalled(disowning);

            filed();
            await settle();

            sinon.assert.calledOnce(disowning);
          });

          it("leaves them to a newer follow made while its filings settle", async () => {
            let filed;

            sinon
              .stub(Batches, "recorded")
              .returns(new Promise((resolve) => (filed = resolve)));

            followToSecondUser();
            await settle();

            Tabs.isVisit.callsFake(() => false);
            filed();
            await settle();

            sinon.assert.notCalled(disowning);
          });

          it("asks for sync as a replica of its own", async () => {
            Tabs.leader = false;

            followToSecondUser();
            await settle();

            sinon.assert.calledOnce(reconnecting);
          });

          it("holds no pair until its own stream hands it one", async () => {
            followToSecondUser();
            await settle();

            assert.isNull(Replica.id);
            assert.isNull(Replica.fresh);
            assert.isTrue(SyncStream.holdsWrites());
          });
        });

        it("stays in its group for the same user", async () => {
          DataLayer.followIdentity({
            actorEntityId: "entity-1",
            actorKey: "u1",
            identityTag: "1.tag-1",
          });

          await settle();

          sinon.assert.notCalled(moving);
        });
      });

      it("moves to the new identity's period", () => {
        const period = IdentityTracker.period;

        followToSecondUser();

        assert.equal(IdentityTracker.tag, "2.tag-2");
        assert.notEqual(IdentityTracker.period, period);
      });

      describe("named by an event no newer than what the tab knows", () => {
        let reconnecting, settling;

        beforeEach(() => {
          IdentityTracker.init("5.tag");
          LocalDatabase.actorKey = "u1";
          settling = sinon.stub(Client, "settleIdentity").resolves();
          reconnecting = sinon.stub(Sse, "reconnect");
        });

        afterEach(() => {
          settling.restore();
          reconnecting.restore();
          SyncStream.awaitingIdentity = false;
        });

        const followBehind = () =>
          DataLayer.followIdentity({
            actorEntityId: "entity-2",
            actorKey: "u2",
            identityTag: "4.other",
          });

        it("stays with the user it holds", () => {
          followBehind();

          assert.equal(LocalDatabase.actorKey, "u1");
          assert.equal(IdentityTracker.tag, "5.tag");
        });

        // The settle opens the stream, so the caller mustn't open another.
        it("answers that it didn't move the tab", () => {
          assert.isFalse(followBehind());
        });

        // The stream's server side has moved to that identity all the same.
        it("takes nothing more from this stream", () => {
          followBehind();

          assert.isTrue(SyncStream.awaitingIdentity);
        });

        it("opens a new stream once the server has said who is signed in", async () => {
          followBehind();

          sinon.assert.calledOnce(settling);
          sinon.assert.notCalled(reconnecting);

          await settling.firstCall.returnValue;
          await Promise.resolve();

          sinon.assert.calledOnce(reconnecting);
        });
      });

      it("remembers the tag it followed", () => {
        followToSecondUser();

        assert.equal(SyncStream.followedTag, "2.tag-2");
      });

      it("treats a visitor named undefined as a visitor", () => {
        LocalDatabase.actorKey = undefined;

        DataLayer.followIdentity({actorKey: null, identityTag: "2.tag-2"});

        assert.isNotNull(LocalDatabase.getRow(TASK, "t1"));
      });
    });

    describe("to the same user", () => {
      const followToSameUser = (fields = {}) =>
        DataLayer.followIdentity({
          actorEntityId: "entity-1",
          actorKey: "u1",
          identityTag: "1.tag-1",
          ...fields,
        });

      it("keeps the rows and the place", () => {
        followToSameUser();

        assert.isNotNull(LocalDatabase.getRow(TASK, "t1"));
        assert.equal(SyncStream.syncCursor, "place-1");
        sinon.assert.notCalled(rendering);
      });

      it("keeps the pair", () => {
        followToSameUser();

        assert.equal(Replica.id, "replica-1");
        sinon.assert.notCalled(persisting);
      });

      // A new session of the same user, like a login again in another tab.
      it("keeps the rows, the place and the pair under a new session of that user", () => {
        followToSameUser({identityTag: "2.tag-2"});

        assert.isNotNull(LocalDatabase.getRow(TASK, "t1"));
        assert.equal(SyncStream.syncCursor, "place-1");
        assert.equal(Replica.id, "replica-1");
        assert.equal(SyncStream.followedTag, "2.tag-2");
        sinon.assert.notCalled(rendering);
      });

      it("has the next action render nothing first", () => {
        followToSameUser({identityTag: "2.tag-2"});

        assert.isFalse(DataLayer.isRenderedForPreviousUser);
      });

      it("leaves the registry's components as they were", () => {
        const mark = sinon.stub(ComponentRegistry, "markForPreviousUser");

        followToSameUser({identityTag: "2.tag-2"});
        mark.restore();

        sinon.assert.notCalled(mark);
      });

      it("answers that it didn't move the tab", () => {
        assert.isFalse(followToSameUser());
      });
    });

    describe("from a page's mount data", () => {
      let reconnecting;

      const mount = (actorKey) =>
        DataLayer.ingestMountData({
          actorEntityId: "entity-2",
          actorKey,
          identityPeriod: IdentityTracker.period,
          syncRows: {},
        });

      beforeEach(() => {
        DataLayer.isStoreRestored = true;
        Sse.isStarted = true;
        reconnecting = sinon.stub(Sse, "reconnect");
      });

      afterEach(() => {
        // Run while the stub is in place, so a test that mounted leaves no stream to replace.
        DataLayer.reconnectIfFollowed();

        DataLayer.isStoreRestored = false;
        Sse.isStarted = false;
      });

      // The follow's reset would clear a point noted before it.
      it("notes the page's point after the reset that follows its user", () => {
        const resetting = sinon.spy(LocalDatabase, "reset");
        const noting = sinon.spy(LocalDatabase, "noteCarriedPoint");

        DataLayer.ingestMountData({
          actorKey: "u2",
          identityPeriod: IdentityTracker.period,
          syncPoint: "42",
          syncRows: {},
          syncTokensDigest: "digest-1",
        });

        sinon.assert.calledOnceWithExactly(noting, "42", "digest-1", 0, null);
        sinon.assert.callOrder(resetting, noting);
      });

      it("follows a user the page was rendered for", () => {
        mount("u2");

        assert.equal(LocalDatabase.actorKey, "u2");
        assert.isNull(LocalDatabase.getRow(TASK, "t1"));
      });

      it("drops the frames of the stream it had", () => {
        mount("u2");

        assert.isTrue(SyncStream.awaitingIdentity);
      });

      // The previous user's carried queries go with their rows, and then the page files its own.
      it("marks the lazy queries the page answered carried for the user it follows", () => {
        LocalDatabase.carryQueries({'{"earlier":1}': []});

        DataLayer.ingestMountData({
          actorKey: "u2",
          identityPeriod: IdentityTracker.period,
          syncLazyKeys: {'{"later":1}': []},
          syncRows: {},
        });

        assert.isNull(LocalDatabase.queryState('{"earlier":1}'));
        assert.equal(LocalDatabase.queryState('{"later":1}'), "carried");
      });

      // Its response carries no pair.
      it("holds writes until it has a pair", () => {
        mount("u2");

        assert.isTrue(SyncStream.holdsWrites());
      });

      // The handshake presents the page's receipts, which the mount has yet to take in.
      it("opens a new stream only once the mount is done", () => {
        mount("u2");

        sinon.assert.notCalled(reconnecting);

        DataLayer.restore();

        sinon.assert.calledOnce(reconnecting);
      });

      it("opens one new stream per follow", () => {
        mount("u2");

        DataLayer.restore();
        DataLayer.restore();

        sinon.assert.calledOnce(reconnecting);
      });

      it("opens none before the stream has started", () => {
        Sse.isStarted = false;

        mount("u2");
        DataLayer.restore();

        sinon.assert.notCalled(reconnecting);
      });

      // A mount that raises doesn't reach the store's restore.
      it("replaces the stream when asked after a mount that raised", () => {
        mount("u2");

        DataLayer.reconnectIfFollowed();

        sinon.assert.calledOnce(reconnecting);
      });

      it("does nothing for the user it already holds", () => {
        mount("u1");
        DataLayer.restore();

        assert.isNotNull(LocalDatabase.getRow(TASK, "t1"));
        assert.isFalse(SyncStream.awaitingIdentity);
        sinon.assert.notCalled(reconnecting);
      });

      // Every signed-in page load starts with no actor, and following that would drop what the
      // page carried.
      it("only sets the ids on the document's first mount", () => {
        DataLayer.isStoreRestored = false;

        mount("u2");

        assert.equal(LocalDatabase.actorKey, "u2");
        assert.isNotNull(LocalDatabase.getRow(TASK, "t1"));
        assert.isFalse(SyncStream.awaitingIdentity);
      });
    });
  });

  describe("readsLazyType()", () => {
    const TASK = "MyApp.Task";

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [TASK]: {
            attributes: {id: "id", title: "string"},
            relationships: {},
            serverOnly: [],
          },
        },
      };

      Model.reset();
    });

    afterEach(() => {
      Model.reset();
      delete globalThis.Hologram.sync;
    });

    it("tells a query reading a lazy type from another", () => {
      const term = DataLayer.normalizeQuery(Type.alias(TASK));

      globalThis.Hologram.sync.lazyTypes = ["MyApp.Project"];

      assert.isFalse(DataLayer.readsLazyType(term));

      globalThis.Hologram.sync.lazyTypes = [TASK];

      assert.isTrue(DataLayer.readsLazyType(term));
    });
  });

  describe("followReplyIdentity()", () => {
    const TASK = "MyApp.Task";

    const identity = {
      actorEntityId: "entity-2",
      actorKey: "u2",
      identityTag: "2.tag-2",
      syncTokensDigest: "digest-1",
      userRow: {put_entity: {"MyApp.User": [{id: "entity-2"}]}},
    };

    let applying, originalTracker, reconnecting, wasMode, wasStarted;

    beforeEach(() => {
      originalTracker = {
        documentPeriod: IdentityTracker.documentPeriod,
        period: IdentityTracker.period,
        periods: IdentityTracker.periods,
        tag: IdentityTracker.tag,
      };

      globalThis.Hologram.sync = {
        dataModelDigest: "model-1",
        protocolVersion: 3,
        model: {
          [TASK]: {
            attributes: {id: "id", title: "string"},
            relationships: {},
            serverOnly: [],
          },
        },
      };

      wasMode = Durability.mode;
      wasStarted = Sse.isStarted;
      Sse.isStarted = true;

      Model.reset();
      Batches.reset();
      Replica.reset();
      LocalDatabase.reset();

      // Stands for the reply whose header named the new identity.
      IdentityTracker.init("1.tag-1");
      IdentityTracker.observe("2.tag-2");

      DataLayer.isStoreRestored = true;
      LocalDatabase.actorKey = "u1";
      LocalDatabase.actorEntityId = "entity-1";
      LocalDatabase.putRow(TASK, {id: "t1", title: "the first user's"});
      SyncStream.followedTag = "1.tag-1";

      applying = sinon.stub(Deltas, "apply").returns(new Set());
      reconnecting = sinon.stub(Sse, "reconnect");
      sinon.stub(SyncStream, "scheduleRender");
    });

    afterEach(() => {
      Object.assign(IdentityTracker, originalTracker);

      Batches.reset();
      Replica.reset();
      LocalDatabase.reset();

      DataLayer.isStoreRestored = false;
      Durability.mode = wasMode;
      LocalDatabase.actorKey = null;
      LocalDatabase.actorEntityId = null;
      Sse.isStarted = wasStarted;
      SyncStream.awaitingIdentity = false;
      SyncStream.awaitingPair = false;
      SyncStream.followedTag = null;
      SyncStream.heldSync = false;
      SyncStream.rowsChangedSinceRender = false;
      SyncStream.syncCursor = null;
      Tabs.leader = true;
      Tabs.name = null;

      delete globalThis.Hologram.sync;
    });

    it("moves the tab to the user it names", () => {
      DataLayer.followReplyIdentity(identity);

      assert.equal(LocalDatabase.actorKey, "u2");
      assert.equal(LocalDatabase.actorEntityId, "entity-2");
      assert.equal(SyncStream.followedTag, "2.tag-2");
      assert.isNull(LocalDatabase.getRow(TASK, "t1"));
    });

    it("takes in the new user's own row, under the digest of the sync tokens the reply names", () => {
      const inverses = {"MyApp.User": {teams: ["MyApp.Team", "members"]}};

      DataLayer.followReplyIdentity({...identity, inverses});

      assert.equal(LocalDatabase.syncTokensDigest(), "digest-1");

      sinon.assert.calledOnceWithExactly(applying, identity.userRow, {
        insertOnly: true,
        inverses,
        syncTokensDigest: "digest-1",
      });
    });

    it("takes a sign-out as nobody", () => {
      DataLayer.followReplyIdentity({
        actorEntityId: null,
        actorKey: null,
        identityTag: "2.tag-2",
      });

      assert.isNull(LocalDatabase.actorKey);
      assert.isNull(LocalDatabase.actorEntityId);
      sinon.assert.notCalled(applying);
    });

    // The stream in front can be one that missed the change.
    it("drops the frames of the stream it had and opens a new one", () => {
      DataLayer.followReplyIdentity(identity);

      assert.isTrue(SyncStream.awaitingIdentity);
      sinon.assert.calledOnce(reconnecting);
    });

    it("leaves nothing for the catch-up that ends the reply", () => {
      DataLayer.followReplyIdentity(identity);
      DataLayer.catchUpIdentity();

      assert.isNull(DataLayer.catchUpTimer);
    });

    it("opens no stream before the page has", () => {
      Sse.isStarted = false;

      DataLayer.followReplyIdentity(identity);

      assert.equal(LocalDatabase.actorKey, "u2");
      assert.isTrue(SyncStream.awaitingIdentity);
      sinon.assert.notCalled(reconnecting);
    });

    it("does nothing for the user the tab holds", () => {
      DataLayer.followReplyIdentity({...identity, actorKey: "u1"});

      assert.equal(SyncStream.followedTag, "1.tag-1");
      assert.isNotNull(LocalDatabase.getRow(TASK, "t1"));
      assert.isFalse(SyncStream.awaitingIdentity);
      sinon.assert.notCalled(reconnecting);
    });

    it("does nothing when the stream has told the tab already", () => {
      DataLayer.followIdentity(identity);
      applying.resetHistory();

      DataLayer.followReplyIdentity(identity);

      assert.isFalse(SyncStream.awaitingIdentity);
      sinon.assert.notCalled(applying);
      sinon.assert.notCalled(reconnecting);
    });

    it("does nothing before this document has read its store", () => {
      DataLayer.isStoreRestored = false;

      DataLayer.followReplyIdentity(identity);

      assert.equal(LocalDatabase.actorKey, "u1");
      assert.equal(SyncStream.followedTag, "1.tag-1");
      assert.isFalse(SyncStream.awaitingIdentity);
      sinon.assert.notCalled(reconnecting);
    });

    describe("in a group", () => {
      beforeEach(() => {
        Durability.mode = "indexeddb";
        Tabs.name = "hologram.1.model.u1";
      });

      it("moves to the new user's group and opens a new stream at once", () => {
        const moving = sinon.stub(Tabs, "move").returns(new Promise(() => {}));

        DataLayer.followReplyIdentity(identity);

        sinon.assert.calledOnceWithExactly(moving, Durability.groupName("u2"));
        assert.isTrue(SyncStream.awaitingIdentity);
        sinon.assert.calledOnce(reconnecting);
      });

      // The new stream closed the sync session the old one held.
      it("opens no other stream for a tab that ends up following", async () => {
        const visit = {};

        sinon.stub(Batches, "adopt");
        sinon.stub(Batches, "flush");
        sinon.stub(Batches, "resumeFrom");
        sinon.stub(Durability, "load").resolves();
        sinon.stub(Durability, "restore").returns({
          batches: [],
          cursor: null,
          readForeign: false,
          seq: 1,
        });
        sinon.stub(Tabs, "isVisit").callsFake((given) => given === visit);
        sinon.stub(Tabs, "move").callsFake(async () => {
          Tabs.leader = false;

          return visit;
        });
        sinon.stub(Tabs, "post");
        sinon.stub(Tabs, "ready");

        SyncStream.heldSync = true;

        DataLayer.followReplyIdentity(identity);
        await new Promise((resolve) => setTimeout(resolve, 0));

        sinon.assert.calledOnce(Tabs.ready);
        sinon.assert.calledOnce(reconnecting);
      });

      // The move opens a tab's own stream at once when its store has stopped.
      it("opens one stream when the store already stopped", () => {
        const wasRun = Sse.runId;

        Durability.mode = "memory";
        sinon.stub(Tabs, "leave");
        reconnecting.callsFake(() => Sse.runId++);

        try {
          DataLayer.followReplyIdentity(identity);

          sinon.assert.calledOnce(reconnecting);
          assert.isTrue(SyncStream.awaitingIdentity);
        } finally {
          Sse.runId = wasRun;
        }
      });
    });

    describe("from the reply of a command", () => {
      const serialized = (term) =>
        JSON.parse(Serializer.serialize(term, "server"));

      const target = Type.bitstring("my_target");

      const command = Type.commandStruct({
        name: Type.atom("log_in"),
        params: Type.map(),
        target,
      });

      let originalDataLayer, originalInstanceId, originalInstanceToken;

      beforeEach(() => {
        originalDataLayer = Hologram.dataLayer;
        originalInstanceId = App.instanceId;
        originalInstanceToken = App.instanceToken;

        App.instanceId = "test-instance-id";
        App.instanceToken = "test-instance-token";
        Hologram.dataLayer = DataLayer;
        IdentityTracker.init("1.tag-1");

        ComponentRegistry.clear();
        ComponentRegistry.putEntry(
          target,
          componentRegistryEntryFixture({module: Type.alias("MyComponent")}),
        );
      });

      afterEach(() => {
        clearTimeout(DataLayer.catchUpTimer);
        DataLayer.catchUpTimer = null;

        App.instanceId = originalInstanceId;
        App.instanceToken = originalInstanceToken;
        ComponentRegistry.clear();
        Hologram.dataLayer = originalDataLayer;
      });

      it("makes the batch of an action it pushes the new user's", async () => {
        sinon.stub(globalThis, "fetch").resolves({
          headers: new Headers({"hologram-identity-tag": "2.tag-2"}),
          ok: true,
          json: sinon.stub().resolves({
            action: serialized(
              Type.actionStruct({name: Type.atom("logged_in")}),
            ),
            identity,
            selfEchoes: serialized(Type.list()),
            status: 1,
            subReceiptAdds: serialized(Type.list()),
            subReceiptDrops: serialized(Type.list()),
          }),
        });

        let batchUserId;

        sinon.stub(ActionScheduler, "schedulePushed").callsFake(() => {
          Batches.open("page");
          batchUserId = Batches.current().actorKey;
          Batches.discard();
        });

        await Client.sendCommand(command);

        assert.equal(batchUserId, "u2");
      });
    });
  });

  describe("takeHandshake()", () => {
    const pair = {id: "replica-2", token: "token-2"};

    const answer = (fields = {}) => ({
      actorEntityId: "entity-1",
      actorKey: "u1",
      identityTag: "1.tag-1",
      replica: pair,
      ...fields,
    });

    let originalLeader, originalName, originalTakingLead, originalTracker;
    let persisting, posting;

    beforeEach(() => {
      originalLeader = Tabs.leader;
      originalName = Tabs.name;
      originalTakingLead = Tabs.takingLead;

      originalTracker = {
        documentPeriod: IdentityTracker.documentPeriod,
        period: IdentityTracker.period,
        periods: IdentityTracker.periods,
        tag: IdentityTracker.tag,
      };

      Replica.reset();
      IdentityTracker.init("1.tag-1");

      LocalDatabase.actorKey = "u1";
      Replica.owner = "u1";
      SyncStream.followedTag = "1.tag-1";

      Tabs.leader = true;
      Tabs.name = null;
      Tabs.takingLead = false;

      persisting = sinon.stub(Durability, "persistReplica");
      posting = sinon.stub(Tabs, "postState");
    });

    afterEach(() => {
      // What the handshake left for the stream's answer to act on, which a later test would take.
      sinon.stub(Batches, "flush");
      DataLayer.wakeSender();

      Object.assign(IdentityTracker, originalTracker);

      Replica.reset();

      LocalDatabase.actorKey = null;
      SyncStream.awaitingIdentity = false;
      SyncStream.awaitingPair = false;
      SyncStream.followedTag = null;
      SyncStream.laggingCookie = false;

      Tabs.leader = originalLeader;
      Tabs.name = originalName;
      Tabs.takingLead = originalTakingLead;
    });

    it("opens the stream for the identity the tab follows", () => {
      const following = sinon.stub(DataLayer, "followIdentity");

      assert.isTrue(DataLayer.takeHandshake(answer()));
      assert.isFalse(SyncStream.laggingCookie);
      sinon.assert.notCalled(following);
    });

    it("isn't held to an identity by a server that names none", () => {
      SyncStream.laggingCookie = true;

      assert.isTrue(DataLayer.takeHandshake(answer({identityTag: undefined})));
      assert.isFalse(SyncStream.laggingCookie);
      assert.deepStrictEqual(Replica.current(), pair);
    });

    // A login made outside Hologram announces nothing, and a stream opened after the announcement
    // never hears it. The stream about to open replaces the one that held any sync session.
    it("follows an identity the tab missed", () => {
      const following = sinon
        .stub(DataLayer, "followIdentity")
        .callsFake(({identityTag}) => {
          SyncStream.followedTag = identityTag;
        });

      const opens = DataLayer.takeHandshake(
        answer({
          actorEntityId: "entity-2",
          actorKey: "u2",
          identityTag: "2.tag-2",
        }),
      );

      assert.isTrue(opens);
      assert.isFalse(SyncStream.laggingCookie);

      sinon.assert.calledOnceWithExactly(
        following,
        {actorEntityId: "entity-2", actorKey: "u2", identityTag: "2.tag-2"},
        {heldSync: false},
      );
    });

    describe("on a cookie behind the identity the tab follows", () => {
      let reconnecting, settling;

      beforeEach(() => {
        IdentityTracker.init("2.tag-2");
        SyncStream.followedTag = "2.tag-2";

        reconnecting = sinon.stub(Sse, "reconnect");
        settling = sinon.stub(Client, "settleIdentity").resolves();
      });

      const takeBehind = () =>
        DataLayer.takeHandshake(
          answer({actorKey: "u0", identityTag: "1.tag-1"}),
        );

      it("opens no stream", () => {
        assert.isFalse(takeBehind());
      });

      it("holds writes, which the server would take for the previous user's", () => {
        takeBehind();

        assert.isTrue(SyncStream.laggingCookie);
        assert.isTrue(SyncStream.holdsWrites());
      });

      it("opens a new stream once the server has said who is signed in", async () => {
        takeBehind();

        sinon.assert.calledOnce(settling);

        await settling.firstCall.returnValue;
        await Promise.resolve();

        sinon.assert.calledOnce(reconnecting);
      });

      // A page mounted while the question was out, say, and its stream serves the session as it
      // stands.
      it("opens none once another stream was opened in the meantime", async () => {
        takeBehind();

        Sse.runId += 1;

        await settling.firstCall.returnValue;
        await Promise.resolve();

        sinon.assert.notCalled(reconnecting);
      });

      it("keeps the user it follows", () => {
        takeBehind();

        assert.equal(LocalDatabase.actorKey, "u1");
        assert.equal(SyncStream.followedTag, "2.tag-2");
      });

      // Minted for the previous user.
      it("takes no pair from it", () => {
        takeBehind();

        assert.isNull(Replica.id);
        assert.isNull(Replica.fresh);
      });

      it("leaves a tab waiting for its own pair to the next handshake", () => {
        Replica.adopt({id: "replica-1", token: "token-1"});
        Replica.requestOwn();

        takeBehind();

        assert.isTrue(Replica.awaitingOwn);
        assert.equal(Replica.id, "replica-1");

        const next = {id: "replica-3", token: "token-3"};

        DataLayer.takeHandshake(
          answer({identityTag: "2.tag-2", replica: next}),
        );

        assert.isFalse(Replica.awaitingOwn);
        assert.deepStrictEqual(Replica.current(), next);
      });

      it("lets writes go once a handshake catches up", () => {
        takeBehind();

        DataLayer.takeHandshake(answer({identityTag: "2.tag-2"}));

        assert.isFalse(SyncStream.laggingCookie);
        assert.isFalse(SyncStream.holdsWrites());
      });
    });

    // A page response came back for the next user while the handshake was on its way, and the tab
    // hasn't followed that user yet. The stream would serve the previous one.
    describe("on a cookie of the identity the tab follows, behind the latest response", () => {
      let reconnecting, settling;

      beforeEach(() => {
        IdentityTracker.observe("2.tag-2");

        reconnecting = sinon.stub(Sse, "reconnect");
        settling = sinon.stub(Client, "settleIdentity").resolves();
      });

      it("opens no stream, and holds writes", () => {
        assert.isFalse(DataLayer.takeHandshake(answer()));
        assert.isTrue(SyncStream.laggingCookie);
      });

      it("opens a new stream once the server has said who is signed in", async () => {
        DataLayer.takeHandshake(answer());

        sinon.assert.calledOnce(settling);

        await settling.firstCall.returnValue;
        await Promise.resolve();

        sinon.assert.calledOnce(reconnecting);
      });
    });

    describe("the pair it hands", () => {
      it("is kept as the fresh one", () => {
        Replica.adopt({id: "replica-1", token: "token-1"});

        DataLayer.takeHandshake(answer());

        assert.deepStrictEqual(Replica.fresh, pair);
        assert.deepStrictEqual(Replica.current(), {
          id: "replica-1",
          token: "token-1",
        });
      });

      it("can be taken as a spare", () => {
        Replica.adopt({id: "replica-1", token: "token-1"});

        DataLayer.takeHandshake(answer());

        assert.deepStrictEqual(Replica.takeSpare(), pair);
      });

      it("is taken up by a tab in no group that holds none", () => {
        DataLayer.takeHandshake(answer());

        assert.deepStrictEqual(Replica.current(), pair);
        sinon.assert.notCalled(persisting);
        sinon.assert.notCalled(posting);
      });

      it("ends a wait for a pair", () => {
        SyncStream.awaitingPair = true;

        DataLayer.takeHandshake(answer());

        assert.isFalse(SyncStream.holdsWrites());
      });

      // The writes held for a pair have one now, and nothing else wakes the sender.
      it("wakes the sender once the handshake is taken", () => {
        const sending = Promise.resolve();
        const flush = sinon.stub(Batches, "flush").returns(sending);

        try {
          SyncStream.awaitingPair = true;

          DataLayer.takeHandshake(answer());

          assert.strictEqual(DataLayer.wakeSender(), sending);
          sinon.assert.calledOnce(flush);

          assert.isNull(DataLayer.wakeSender());
          sinon.assert.calledOnce(flush);
        } finally {
          flush.restore();
        }
      });

      it("wakes the sender of a leader that writes it down", () => {
        const flush = sinon.stub(Batches, "flush");

        try {
          Tabs.name = "hologram.1.model.u1";

          DataLayer.takeHandshake(answer());
          DataLayer.wakeSender();

          sinon.assert.calledOnce(flush);
        } finally {
          flush.restore();
        }
      });

      // The writes held over the lagging cookie have nothing else to wake them, and the tab keeps
      // its pair.
      it("wakes the sender once a handshake ends a hold over a lagging cookie", () => {
        const flush = sinon.stub(Batches, "flush");

        try {
          Replica.adopt({id: "replica-1", token: "token-1"});
          SyncStream.laggingCookie = true;

          DataLayer.takeHandshake(answer());
          DataLayer.wakeSender();

          sinon.assert.calledOnce(flush);

          DataLayer.wakeSender();

          sinon.assert.calledOnce(flush);
        } finally {
          flush.restore();
        }
      });

      it("leaves the sender alone when the tab keeps the pair it holds", () => {
        const flush = sinon.stub(Batches, "flush");

        try {
          Replica.adopt({id: "replica-1", token: "token-1"});

          DataLayer.takeHandshake(answer());
          DataLayer.wakeSender();

          sinon.assert.notCalled(flush);
        } finally {
          flush.restore();
        }
      });

      // Minted for this tab alone, so its batches are numbered under it as under one it asked for.
      it("counts as the tab's own in a tab in no group that holds none", () => {
        DataLayer.takeHandshake(answer());

        assert.isTrue(Replica.minted);
        assert.isFalse(Replica.awaitingOwn);
      });

      describe("in a tab waiting for a pair of its own", () => {
        const page = {id: "replica-1", token: "token-1"};

        beforeEach(() => {
          sinon.stub(SyncStream, "scheduleRender");

          Replica.offer(page);
          Replica.requestOwn();
        });

        it("is put in use in place of the pair the tab holds", () => {
          DataLayer.takeHandshake(answer());

          assert.deepStrictEqual(Replica.current(), pair);
          assert.isTrue(Replica.minted);
          assert.isFalse(Replica.awaitingOwn);
          assert.isNull(Replica.fresh);
          sinon.assert.notCalled(persisting);
          sinon.assert.notCalled(posting);
        });

        it("wakes the sender once", () => {
          const flush = sinon.stub(Batches, "flush");

          DataLayer.takeHandshake(answer());
          DataLayer.wakeSender();
          DataLayer.wakeSender();

          sinon.assert.calledOnce(flush);

          flush.restore();
        });

        it("is put in use when a visitor's session was replaced by another's", () => {
          LocalDatabase.actorKey = null;
          Replica.owner = null;

          DataLayer.takeHandshake(
            answer({
              actorEntityId: null,
              actorKey: null,
              identityTag: "2.tag-2",
            }),
          );

          assert.equal(SyncStream.followedTag, "2.tag-2");
          assert.deepStrictEqual(Replica.current(), pair);
          assert.isFalse(Replica.awaitingOwn);
        });

        it("is put in use when the user changed", () => {
          DataLayer.takeHandshake(
            answer({
              actorEntityId: "entity-2",
              actorKey: "u2",
              identityTag: "2.tag-2",
            }),
          );

          assert.equal(LocalDatabase.actorKey, "u2");
          assert.deepStrictEqual(Replica.current(), pair);
          assert.isTrue(Replica.minted);
          assert.isFalse(Replica.awaitingOwn);
          assert.isFalse(SyncStream.holdsWrites());
        });

        // The wait was the previous user's, and the store may hold the new user's pair.
        it("is left alone when the user changed and the tab moves to a new group", () => {
          const originalMode = Durability.mode;

          Durability.mode = "indexeddb";
          Tabs.name = "hologram.1.model.u1";

          sinon.stub(Durability, "groupName").returns("hologram.1.model.u2");

          sinon.stub(Tabs, "move").callsFake((name) => {
            Tabs.name = name;
            Tabs.takingLead = true;

            return new Promise(() => {});
          });

          try {
            DataLayer.takeHandshake(
              answer({
                actorEntityId: "entity-2",
                actorKey: "u2",
                identityTag: "2.tag-2",
              }),
            );

            assert.isFalse(Replica.awaitingOwn);
            assert.isNull(Replica.id);
            assert.deepStrictEqual(Replica.fresh, pair);
            sinon.assert.notCalled(persisting);
          } finally {
            Durability.mode = originalMode;
          }
        });
      });

      describe("in a group", () => {
        beforeEach(() => {
          Tabs.name = "hologram.1.model.u1";
        });

        it("is written down and handed to the group by a leader that holds none", () => {
          DataLayer.takeHandshake(answer());

          assert.deepStrictEqual(Replica.current(), pair);
          sinon.assert.calledOnceWithExactly(persisting, pair);
          sinon.assert.calledOnce(posting);
        });

        // A leader sends only under a pair it has written down.
        it("isn't taken up by a leader whose store slot is another user's", () => {
          Replica.owner = "u0";

          DataLayer.takeHandshake(answer());

          assert.isNull(Replica.id);
          sinon.assert.notCalled(persisting);
          sinon.assert.notCalled(posting);
        });

        // It takes the group's: two pairs in one group would number one queue twice.
        it("is left alone by a follower", () => {
          Tabs.leader = false;

          DataLayer.takeHandshake(answer());

          assert.isNull(Replica.id);
          assert.deepStrictEqual(Replica.fresh, pair);
          sinon.assert.notCalled(persisting);
        });

        // It reads the store's pair, and its next handshake comes once it has settled.
        it("is left alone by a lead still being settled", () => {
          Tabs.takingLead = true;

          DataLayer.takeHandshake(answer());

          assert.isNull(Replica.id);
          sinon.assert.notCalled(persisting);
        });
      });
    });
  });

  describe("pageCounts() and restoreCounts()", () => {
    const TASK = "MyApp.Task";

    let key, term;

    const answer = () =>
      DataLayer.answerDerivedQuery(
        null,
        "MyApp.Tasks",
        Type.atom("total"),
        [],
        term,
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
      ).value;

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [TASK]: {
            attributes: {id: "id", title: "string"},
            relationships: {},
            serverOnly: [],
          },
        },
      };

      Model.reset();
      LocalDatabase.reset();
      DataLayer.restoreCounts(null);
      DataLayer.isStoreRestored = true;
      SyncStream.syncCursor = null;

      term = DataLayer.normalizeQuery(
        ManuallyPortedElixirHologramQueryStage["count/1"](Type.alias(TASK)),
      );

      key = `MyApp.Tasks/total/${QuerySpelling.spell(term)}`;
    });

    afterEach(() => {
      DataLayer.restoreCounts(null);
      DataLayer.isStoreRestored = false;
      LocalDatabase.reset();
      SyncStream.syncCursor = null;
      delete globalThis.Hologram.sync;
    });

    it("gives the counts the page answered with", () => {
      LocalDatabase.carryCounts({[key]: 42}, {[key]: [TASK]});

      answer();

      assert.deepStrictEqual(DataLayer.pageCounts(), [[key, 42, [TASK]]]);
    });

    it("leaves out a held count the page didn't answer with", () => {
      LocalDatabase.carryCounts({[key]: 42}, {[key]: [TASK]});

      assert.deepStrictEqual(DataLayer.pageCounts(), []);
    });

    it("starts over for the next page's mount data", () => {
      LocalDatabase.carryCounts({[key]: 42}, {[key]: [TASK]});
      answer();

      sinon.stub(Deltas, "apply").returns(new Set());
      DataLayer.ingestMountData({actorKey: null, syncRows: {}});

      assert.deepStrictEqual(DataLayer.pageCounts(), []);
    });

    it("starts over for a page restored from its snapshot", () => {
      LocalDatabase.carryCounts({[key]: 42}, {[key]: [TASK]});
      answer();

      DataLayer.restoreCounts(null);

      assert.deepStrictEqual(DataLayer.pageCounts(), []);
    });

    it("answers with a count restored while the client holds no place", () => {
      DataLayer.restoreCounts([[key, 42, [TASK]]]);

      assert.deepStrictEqual(answer(), Type.integer(42));
    });

    it("gives the counts the page arrived with before its first render", () => {
      sinon.stub(Deltas, "apply").returns(new Set());

      DataLayer.ingestMountData({
        actorKey: null,
        syncCountTypes: {[key]: [TASK]},
        syncCounts: {[key]: 42},
        syncRows: {},
      });

      assert.deepStrictEqual(DataLayer.pageCounts(), [[key, 42, [TASK]]]);
    });

    it("gives the counts a restored page saved before its first render", () => {
      DataLayer.restoreCounts([[key, 42, [TASK]]]);

      assert.deepStrictEqual(DataLayer.pageCounts(), [[key, 42, [TASK]]]);
    });

    it("gives the held counts of a page this document saved", () => {
      LocalDatabase.carryCounts({[key]: 42}, {[key]: [TASK]});

      DataLayer.restoreCounts([[key, 42, [TASK]]]);

      assert.deepStrictEqual(DataLayer.pageCounts(), [[key, 42, [TASK]]]);
    });

    // This document counted for itself since it saved it, so the saved number is behind.
    it("files nothing for a count the client has counted itself", () => {
      LocalDatabase.markTypesSynced([TASK]);
      LocalDatabase.beginRefill();

      DataLayer.restoreCounts([[key, 42, [TASK]]]);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {});
    });

    // Held back before the first mount, then saved again under this document's period.
    it("files a saved count this document never held", () => {
      DataLayer.isStoreRestored = false;
      DataLayer.restoreCounts([[key, 42, [TASK]]]);

      const saved = DataLayer.pageCounts();

      DataLayer.isStoreRestored = true;
      DataLayer.restoreCounts(saved);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {[key]: 42});
    });

    it("clears the page's counts for mount data carrying no rows", () => {
      DataLayer.isStoreRestored = false;
      DataLayer.restoreCounts([[key, 42, [TASK]]]);

      DataLayer.ingestMountData({actorKey: null});

      assert.deepStrictEqual(DataLayer.pageCounts(), []);
    });

    describe("before this document has read its store", () => {
      beforeEach(() => {
        DataLayer.isStoreRestored = false;
      });

      // A stored place isn't read back yet, so a null one says nothing.
      it("files nothing", () => {
        DataLayer.restoreCounts([[key, 42, [TASK]]]);

        assert.deepStrictEqual(LocalDatabase.syncCounts, {});
      });

      it("keeps the counts for the page's next save", () => {
        DataLayer.restoreCounts([[key, 42, [TASK]]]);

        assert.deepStrictEqual(DataLayer.pageCounts(), [[key, 42, [TASK]]]);
      });

      it("ends once the store is read", () => {
        sinon.stub(Durability, "restore").returns(null);

        DataLayer.restore();

        assert.isTrue(DataLayer.isStoreRestored);
      });

      it("lets them go at the next page's mount data", () => {
        DataLayer.restoreCounts([[key, 42, [TASK]]]);

        sinon.stub(Deltas, "apply").returns(new Set());
        DataLayer.ingestMountData({actorKey: null, syncRows: {}});

        assert.deepStrictEqual(DataLayer.pageCounts(), []);
      });

      // A Back before the first mount restores them while nothing has read the store yet.
      describe("once the store is read", () => {
        const restoreWith = (resumed) => {
          sinon.stub(Durability, "restore").returns(resumed);
          sinon.stub(Batches, "adopt");
          sinon.stub(Batches, "flush");
          sinon.stub(Batches, "resumeFrom");
          sinon.stub(Tabs, "post");
          sinon.stub(Tabs, "ready");

          DataLayer.restore();
        };

        afterEach(() => {
          SyncStream.syncCursor = null;
        });

        it("files them when the store held no place", () => {
          DataLayer.restoreCounts([[key, 42, [TASK]]]);

          restoreWith({batches: [], cursor: null, seq: 0});

          assert.deepStrictEqual(LocalDatabase.syncCounts, {[key]: 42});
        });

        it("files them where there is no store to read", () => {
          DataLayer.restoreCounts([[key, 42, [TASK]]]);

          restoreWith(null);

          assert.deepStrictEqual(LocalDatabase.syncCounts, {[key]: 42});
        });

        // A place says a fill finished, so a saved number is only older.
        it("files nothing when the store held a place", () => {
          DataLayer.restoreCounts([[key, 42, [TASK]]]);

          restoreWith({batches: [], cursor: "Nzc4LjA", seq: 0});

          assert.deepStrictEqual(LocalDatabase.syncCounts, {});
        });

        // Filing trims to the cap, and a page's own counts are kept past it.
        it("leaves the page's own counts alone when none wait", () => {
          const trimming = sinon.spy(LocalDatabase, "restoreCountEntries");

          restoreWith({batches: [], cursor: null, seq: 0});

          sinon.assert.notCalled(trimming);
        });

        it("holds them no longer", () => {
          DataLayer.restoreCounts([[key, 42, [TASK]]]);

          restoreWith({batches: [], cursor: "Nzc4LjA", seq: 0});

          assert.deepStrictEqual(DataLayer.pageCounts(), []);
        });
      });
    });

    // A place says a fill finished, so the rows are whole and a saved number is only older.
    it("restores nothing while the client holds a place", () => {
      SyncStream.syncCursor = "Nzc4LjA";

      DataLayer.restoreCounts([[key, 42, [TASK]]]);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {});
    });

    it("restores nothing for no entries", () => {
      DataLayer.restoreCounts(null);
      DataLayer.restoreCounts(undefined);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {});
    });
  });

  describe("listenToStream()", () => {
    it("hands the stream to the sync stream to listen on", () => {
      const eventSource = {addEventListener: () => {}};
      const listening = sinon.stub(SyncStream, "listen");

      DataLayer.listenToStream(eventSource);

      sinon.assert.calledOnceWithExactly(listening, eventSource);
    });
  });

  describe("markRendered()", () => {
    it("marks the rows as the ones the last render saw", () => {
      SyncStream.rowsChangedSinceRender = true;

      DataLayer.markRendered();

      assert.isFalse(DataLayer.rowsChangedSinceRender());
    });

    // A render that raises leaves the props the previous user's.
    it("leaves the page as rendered for the previous user", () => {
      DataLayer.isRenderedForPreviousUser = true;

      DataLayer.markRendered();

      assert.isTrue(DataLayer.isRenderedForPreviousUser);
    });
  });

  describe("normalizeQuery()", () => {
    it("normalizes a query as the server does before running it", () => {
      globalThis.Hologram.sync = {
        model: {
          "MyApp.Task": {
            attributes: {id: "id"},
            relationships: {},
            serverOnly: [],
          },
        },
      };

      Model.reset();

      assert.deepStrictEqual(
        DataLayer.normalizeQuery(Type.alias("MyApp.Task")),
        ManuallyPortedElixirHologramQueryStage["normalize/1"](
          Type.alias("MyApp.Task"),
        ),
      );
    });
  });

  describe("openBatch()", () => {
    it("opens the action's batch for its target", () => {
      const batch = {};
      const opening = sinon.stub(Batches, "open").returns(batch);

      assert.strictEqual(DataLayer.openBatch("my_component"), batch);
      sinon.assert.calledOnceWithExactly(opening, "my_component");
    });
  });

  describe("queryRefusal()", () => {
    it("answers why the browser can't answer a query, as QueryCheck does", () => {
      globalThis.Hologram.sync = {
        model: {
          "MyApp.Task": {
            attributes: {id: "id", token: "string"},
            relationships: {},
            serverOnly: ["token"],
          },
        },
      };

      Model.reset();

      const term = {
        cardinality: "set",
        entity: "MyApp.Task",
        filter: [["token", "==", "x"]],
        include: {},
        skip: null,
        sort: [],
        take: null,
      };

      assert.strictEqual(
        DataLayer.queryRefusal(term),
        QueryCheck.refusal(term),
      );
      assert.match(DataLayer.queryRefusal(term), /^filters or sorts/);
    });

    // In the order the server refuses them: what the browser may not hold, then what sync never
    // sends.
    it("refuses a type sync never sends once nothing else is refused", () => {
      globalThis.Hologram.sync = {
        model: {
          "MyApp.Task": {
            attributes: {id: "id", token: "string"},
            relationships: {},
            serverOnly: ["token"],
          },
        },
        syncedTypes: [],
      };

      Model.reset();

      const term = (filter) => ({
        cardinality: "set",
        entity: "MyApp.Task",
        filter,
        include: {},
        skip: null,
        sort: [],
        take: null,
      });

      assert.match(
        DataLayer.queryRefusal(term([["token", "==", "x"]])),
        /^filters or sorts/,
      );

      assert.match(
        DataLayer.queryRefusal(term([])),
        /^reads MyApp\.Task, which browser code never names/,
      );
    });

    describe("its cache", () => {
      const term = (filter) => ({
        cardinality: "set",
        entity: "MyApp.Task",
        filter,
        include: {},
        skip: null,
        sort: [],
        take: null,
      });

      beforeEach(() => {
        globalThis.Hologram.sync = {
          model: {
            "MyApp.Task": {
              attributes: {id: "id", title: "string"},
              relationships: {},
              serverOnly: [],
            },
          },
          syncedTypes: ["MyApp.Task"],
        };

        Model.reset();
      });

      // Every render asks again, so a query spelled alike - whatever object holds it - is answered
      // from what the first ask worked out.
      it("works out a query spelled alike once", () => {
        const refusal = sinon.spy(QueryCheck, "refusal");

        assert.isNull(DataLayer.queryRefusal(term([["title", "==", "x"]])));
        assert.isNull(DataLayer.queryRefusal(term([["title", "==", "x"]])));

        sinon.assert.calledOnce(refusal);
      });

      it("works out a query spelled otherwise anew", () => {
        const refusal = sinon.spy(QueryCheck, "refusal");

        DataLayer.queryRefusal(term([["title", "==", "x"]]));
        DataLayer.queryRefusal(term([["title", "==", "y"]]));

        sinon.assert.calledTwice(refusal);
      });

      // A long text a user keeps editing would otherwise keep every version of itself.
      it("keeps no answer for a query with a very long spelling", () => {
        const refusal = sinon.spy(QueryCheck, "refusal");
        const query = term([["title", "==", "x".repeat(5000)]]);

        DataLayer.queryRefusal(query);
        DataLayer.queryRefusal(query);

        sinon.assert.calledTwice(refusal);
      });

      it("works out anew once the synced types change", () => {
        assert.isNull(DataLayer.queryRefusal(term([])));

        globalThis.Hologram.sync.syncedTypes = [];

        assert.match(DataLayer.queryRefusal(term([])), /^reads MyApp\.Task/);
      });

      // A rules frame reads the model afresh, which can make an attribute server-only.
      it("works out anew once the model is read afresh", () => {
        const query = term([["title", "==", "x"]]);

        assert.isNull(DataLayer.queryRefusal(query));

        globalThis.Hologram.sync.model["MyApp.Task"].serverOnly = ["title"];
        Model.reset();

        assert.match(DataLayer.queryRefusal(query), /^filters or sorts/);
      });
    });
  });

  describe("rendered()", () => {
    afterEach(() => {
      SyncStream.servedDataModelDigest = null;
      SyncStream.stopReason = null;
    });

    it("takes the page as rendered for the user the tab holds", () => {
      sinon.stub(ReloadNotice, "update");
      DataLayer.isRenderedForPreviousUser = true;

      DataLayer.rendered();

      assert.isFalse(DataLayer.isRenderedForPreviousUser);
    });

    // Served across models, it goes on working; only its next page loads afresh.
    it("leaves the notice down in a tab a server of another model serves", () => {
      const updating = sinon.stub(ReloadNotice, "update");
      const sync = globalThis.Hologram.sync;
      globalThis.Hologram.sync = {...sync, dataModelDigest: "a3f9c2"};

      try {
        SyncStream.servedDataModelDigest = "b7e1d4";

        DataLayer.rendered();

        sinon.assert.calledOnceWithExactly(updating, false);
      } finally {
        globalThis.Hologram.sync = sync;
      }
    });

    it("puts the notice up in a tab the server stopped", () => {
      const updating = sinon.stub(ReloadNotice, "update");

      SyncStream.stopReason = "data_model_digest";

      DataLayer.rendered();

      sinon.assert.calledOnceWithExactly(updating, true);
    });

    it("leaves the notice down in a tab the server serves", () => {
      const updating = sinon.stub(ReloadNotice, "update");

      DataLayer.rendered();

      sinon.assert.calledOnceWithExactly(updating, false);
    });
  });

  describe("resumeBatch()", () => {
    it("puts the action's batch back in the slot", () => {
      const resuming = sinon.stub(Batches, "resume");
      const batch = {};

      DataLayer.resumeBatch(batch);

      sinon.assert.calledOnceWithExactly(resuming, batch);
    });
  });

  describe("restore()", () => {
    let adopting, flushing, posting, readying, resuming;

    beforeEach(() => {
      DataLayer.isStoreRestored = false;

      adopting = sinon.stub(Batches, "adopt");
      flushing = sinon.stub(Batches, "flush");
      resuming = sinon.stub(Batches, "resumeFrom");
      posting = sinon.stub(Tabs, "post");
      readying = sinon.stub(Tabs, "ready");
    });

    afterEach(() => {
      DataLayer.isStoreRestored = false;
      SyncStream.syncCursor = null;
      SyncStream.placeIsWhole = false;
      Tabs.leader = true;
    });

    it("takes up what a previous page load left", () => {
      const batch = {seq: 4, writes: []};

      const restoring = sinon.stub(Durability, "restore").returns({
        batches: [batch],
        cursor: "Nzc4LjA",
        placeIsWhole: true,
        seq: 5,
      });

      // Not the default, so the hook is seen passing the tab's own answer rather than a literal.
      Tabs.leader = false;

      DataLayer.restore();

      sinon.assert.calledOnceWithExactly(restoring, false, false);
      sinon.assert.calledOnceWithExactly(resuming, 5);
      sinon.assert.calledOnceWithExactly(adopting, [batch]);
      sinon.assert.calledOnceWithExactly(posting, {kind: "joined"});
      sinon.assert.calledOnce(readying);

      assert.equal(SyncStream.syncCursor, "Nzc4LjA");
      assert.isTrue(SyncStream.placeIsWhole);

      // The counter first, then the batches it counts on from; the tab ready before it asks the
      // group for what the store could not tell it.
      assert.isTrue(resuming.calledBefore(adopting));
      assert.isTrue(readying.calledBefore(posting));

      // The stream can have opened, and flushed an empty queue, before these batches were taken
      // up - so the sender is woken after them.
      assert.isTrue(flushing.calledAfter(adopting));
    });

    it("wakes the sender of the old databases once the tab is ready", () => {
      const draining = sinon.stub(OldDatabases, "drain");

      sinon
        .stub(Durability, "restore")
        .returns({batches: [], cursor: null, seq: 1});

      DataLayer.restore();

      sinon.assert.calledOnceWithExactly(draining);
      assert.isTrue(draining.calledAfter(readying));
    });

    it("takes up the store as one that leads from its place when it led from the join", () => {
      const restoring = sinon.stub(Durability, "restore").returns(null);

      DataLayer.restore();

      sinon.assert.calledOnceWithExactly(restoring, true, true);
    });

    it("judges the page's rows as one that follows when handed the lead while starting", () => {
      const restoring = sinon.stub(Durability, "restore").returns(null);

      sinon.stub(Tabs, "leadsFromStore").returns(false);

      DataLayer.restore();

      sinon.assert.calledOnceWithExactly(restoring, true, false);
    });

    it("does nothing on a visit after the first", () => {
      sinon.stub(Durability, "restore").returns(null);

      DataLayer.restore();

      sinon.assert.notCalled(resuming);
      sinon.assert.notCalled(adopting);
      sinon.assert.notCalled(readying);
      sinon.assert.notCalled(posting);
      sinon.assert.notCalled(flushing);

      assert.isNull(SyncStream.syncCursor);
    });

    // A tab that moved to another user's group takes up what it read for that group itself.
    it("reads no store on a visit after the first", () => {
      const restoring = sinon
        .stub(Durability, "restore")
        .returns({batches: [], cursor: null, seq: 0});

      DataLayer.restore();
      DataLayer.restore();

      sinon.assert.calledOnce(restoring);
    });

    for (const [title, cursor, refilled] of [
      ["with no number when it took up no place", null, true],
      ["with their numbers when it took up one", "Nzc4LjA", false],
    ]) {
      it(`presents the lazy rows of the page ${title}`, () => {
        const originalSync = globalThis.Hologram.sync;

        globalThis.Hologram.sync = {lazyTypes: ["MyApp.Task"], model: {}};

        LocalDatabase.reset();
        LocalDatabase.putRow("MyApp.Task", {id: "t1"});
        LocalDatabase.markCarried("MyApp.Task", "t1");

        sinon
          .stub(Durability, "restore")
          .returns({batches: [], cursor, seq: 0, tookRows: true});

        let wasRefilled;

        readying.callsFake(() => {
          wasRefilled = LocalDatabase.isRefilled("MyApp.Task", "t1");
        });

        try {
          DataLayer.restore();

          assert.equal(wasRefilled, refilled);
        } finally {
          LocalDatabase.reset();
          globalThis.Hologram.sync = originalSync;
        }
      });
    }

    // A row taken up can hold the writes the store says have landed, and one refused doesn't.
    it("takes the landed marks of the stored batches with rows it takes up, before it says it is ready", () => {
      const batches = [{seq: 7}];
      const marking = sinon.stub(Batches, "takeLanded");

      sinon
        .stub(Durability, "restore")
        .returns({batches, cursor: null, seq: 7, tookRows: true});

      DataLayer.restore();

      sinon.assert.calledOnceWithExactly(marking, batches);
      sinon.assert.callOrder(marking, readying);
    });

    it("takes no landed marks with rows it refuses", () => {
      const marking = sinon.stub(Batches, "takeLanded");

      sinon
        .stub(Durability, "restore")
        .returns({batches: [], cursor: null, seq: 0, tookRows: false});

      DataLayer.restore();

      sinon.assert.notCalled(marking);
    });
  });

  describe("rowsChangedSinceRender()", () => {
    afterEach(() => {
      SyncStream.rowsChangedSinceRender = false;
    });

    it("answers whether rows changed since the last render", () => {
      SyncStream.rowsChangedSinceRender = true;

      assert.isTrue(DataLayer.rowsChangedSinceRender());
    });
  });

  describe("saved()", () => {
    it("waits for what this tab sealed to be written down", async () => {
      const recording = sinon.stub(Batches, "recorded").resolves([]);

      await DataLayer.saved();

      sinon.assert.calledOnce(recording);
    });

    // A store write that never answers would otherwise leave a link doing nothing.
    it("stops waiting after three seconds", async () => {
      const clock = sinon.useFakeTimers();

      sinon.stub(Batches, "recorded").returns(new Promise(() => {}));

      let settled = false;

      DataLayer.saved().then(() => {
        settled = true;
      });

      await clock.tickAsync(2999);

      assert.isFalse(settled);

      await clock.tickAsync(1);

      assert.isTrue(settled);
    });
  });

  describe("sessionUser()", () => {
    const USER = "MyApp.User";

    const field = (boxed, name) => Type.mapGet(boxed, Type.atom(name));

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [USER]: {
            attributes: {
              email: "string",
              id: "id",
              password_hash: "string",
            },
            relationships: {},
            serverOnly: ["password_hash"],
          },
        },
        userEntity: USER,
      };

      Model.reset();
      LocalDatabase.reset();
      LocalDatabase.actorKey = "u1";
      LocalDatabase.actorEntityId = "u1";

      LocalDatabase.putRow(USER, {
        email: "ann@example.com",
        email$sort: "ann@example.com",
        id: "u1",
      });

      LocalDatabase.putRow(USER, {
        email: "bob@example.com",
        email$sort: "bob@example.com",
        id: "u2",
      });
    });

    afterEach(() => {
      LocalDatabase.reset();
      LocalDatabase.actorKey = null;
      LocalDatabase.actorEntityId = null;
      Overlay.reset();
      delete globalThis.Hologram.sync;
    });

    // The server reads a user id no user entity can have as no session user, even one spelled like
    // a row's id, so this does too.
    it("answers nil for a user id no user entity can have", () => {
      LocalDatabase.actorEntityId = null;

      assert.deepStrictEqual(DataLayer.sessionUser(), Type.nil());
    });

    it("answers the acting user's row", () => {
      const user = DataLayer.sessionUser();

      assert.deepStrictEqual(field(user, "id"), Type.bitstring("u1"));

      assert.deepStrictEqual(
        field(user, "email"),
        Type.bitstring("ann@example.com"),
      );
    });

    // What the server hands over for it in the context too.
    it("answers an attribute the client may not have as the sentinel naming it", () => {
      assert.deepStrictEqual(
        field(DataLayer.sessionUser(), "password_hash"),
        Type.map([
          [Type.atom("__struct__"), Type.alias("Hologram.Entity.ServerOnly")],
          [
            Type.atom("__meta__"),
            Type.map([[Type.atom("field"), Type.atom("password_hash")]]),
          ],
        ]),
      );
    });

    it("answers the row as it stands now", () => {
      LocalDatabase.putRow(USER, {
        email: "ann@example.org",
        email$sort: "ann@example.org",
        id: "u1",
      });

      assert.deepStrictEqual(
        field(DataLayer.sessionUser(), "email"),
        Type.bitstring("ann@example.org"),
      );
    });

    // The server confirms a write within moments and syncs the row back, so a feature test can't
    // tell the pending write from the synced row.
    it("answers the row with this tab's pending writes applied", () => {
      const batch = new Batch("users");

      batch.append({
        entity_id: "u1",
        entity_type: USER,
        new_data: {email: "ann@example.org"},
        op: "update",
        stamp: 1,
      });

      Overlay.push(batch);

      assert.deepStrictEqual(
        field(DataLayer.sessionUser(), "email"),
        Type.bitstring("ann@example.org"),
      );
    });

    it("answers nil when the acting user's row isn't held", () => {
      LocalDatabase.actorKey = "u3";
      LocalDatabase.actorEntityId = "u3";

      assert.deepStrictEqual(DataLayer.sessionUser(), Type.nil());
    });

    it("answers nil for an anonymous session", () => {
      LocalDatabase.actorKey = null;
      LocalDatabase.actorEntityId = null;

      assert.deepStrictEqual(DataLayer.sessionUser(), Type.nil());
    });

    // The server reads no row for a session user id that is not a canonical entity id.
    it("answers nil for an actor id spelled like a member every object inherits", () => {
      LocalDatabase.actorKey = "constructor";
      LocalDatabase.actorEntityId = "constructor";

      assert.deepStrictEqual(DataLayer.sessionUser(), Type.nil());
    });

    // A table reads an undefined key as the string "undefined".
    it("answers nil for an actor id the mount data left out", () => {
      LocalDatabase.putRow(USER, {
        email: "eve@example.com",
        email$sort: "eve@example.com",
        id: "undefined",
      });

      LocalDatabase.actorKey = undefined;
      LocalDatabase.actorEntityId = undefined;

      assert.deepStrictEqual(DataLayer.sessionUser(), Type.nil());
    });
  });

  describe("stopped()", () => {
    afterEach(() => {
      SyncStream.servedDataModelDigest = null;
      SyncStream.stopReason = null;
    });

    // Served, but the next page would be the new build's, over this tab's runtime and store.
    it("is true while a server of another model serves the tab", () => {
      const sync = globalThis.Hologram.sync;
      globalThis.Hologram.sync = {...sync, dataModelDigest: "a3f9c2"};

      try {
        SyncStream.servedDataModelDigest = "b7e1d4";

        assert.isTrue(DataLayer.stopped());
      } finally {
        globalThis.Hologram.sync = sync;
      }
    });

    it("is true once the server stopped serving the tab", () => {
      SyncStream.stopReason = "protocol_version";

      assert.isTrue(DataLayer.stopped());
    });

    it("is false while the server serves it", () => {
      assert.isFalse(DataLayer.stopped());
    });

    it("is false while a server of this bundle's model serves it", () => {
      const sync = globalThis.Hologram.sync;
      globalThis.Hologram.sync = {...sync, dataModelDigest: "a3f9c2"};

      try {
        SyncStream.servedDataModelDigest = "a3f9c2";

        assert.isFalse(DataLayer.stopped());
      } finally {
        globalThis.Hologram.sync = sync;
      }
    });
  });

  describe("suspendBatch()", () => {
    it("takes the action's batch out of the slot", () => {
      const suspending = sinon.stub(Batches, "suspend");

      DataLayer.suspendBatch();

      sinon.assert.calledOnceWithExactly(suspending);
    });
  });

  describe("a counter move a page's row includes", () => {
    const POST = "MyApp.Post";

    const move = (seq, amount = 1) => ({
      actorKey: null,
      id: `batch-${seq}`,
      seq,
      syncedWriteIndexes: [],
      writes: [
        {
          attribute_ops: {likes: {increment: amount}},
          entity_id: "p1",
          entity_type: POST,
          op: "update",
          stamp: 150,
        },
      ],
    });

    const likes = () => LocalDatabase.getRow(POST, "p1").likes;

    // Mounts a page whose render read the post with the given likes, last moved by another browser
    // unless the revision says otherwise.
    const mount = (count, syncApplied, revision = 200) =>
      DataLayer.ingestMountData({
        actorKey: null,
        syncApplied,
        syncPoint: "10",
        syncRows: {
          put_entity: {
            [POST]: [post(count, revision)],
          },
        },
      });

    const post = (count, revision) => ({
      $revisions: {likes: revision},
      id: "p1",
      likes: count,
    });

    // Takes a frame patching the post, which says up to which batch its values go.
    const patch = (changes, appliedSeq) =>
      SyncStream.receiveFrame("sync_deltas", {
        applied_seq: appliedSeq,
        cursor: null,
        deltas: {patch_entity: {[POST]: [changes]}},
        final_seq: null,
        log_seq: null,
        sync_tokens_digest: null,
      });

    // Reads a store holding the given batches, and the records the given function restores.
    const restore = (batches, restoreRows = null) => {
      sinon.stub(Durability, "restore").callsFake(() => {
        restoreRows?.();

        return {
          batches,
          cursor: null,
          seq: batches.at(-1).seq,
          tookRows: restoreRows !== null,
        };
      });

      DataLayer.restore();
    };

    const confirm = (seq) =>
      Batches.settle(seq, {
        overridden_values: {},
        replacement_values: {},
        status: "confirmed",
      });

    const reset = () => {
      Batches.reset();
      Replica.reset();
      LocalDatabase.reset();
      LocalDatabase.actorKey = null;
      Model.reset();

      DataLayer.isStoreRestored = false;
      SyncStream.syncCursor = null;
    };

    beforeEach(() => {
      reset();

      globalThis.Hologram.sync = {
        model: {
          [POST]: {
            attributes: {id: "id", likes: "integer", title: "string"},
            relationships: {},
            serverOnly: [],
          },
        },
      };

      Replica.adopt({id: "replica-1", token: "token-1"});

      sinon.stub(Batches, "flush");
      sinon.stub(OldDatabases, "drain");
      sinon.stub(SyncStream, "scheduleRender");
      sinon.stub(Tabs, "post");
      sinon.stub(Tabs, "ready");
    });

    afterEach(reset);

    describe("the replica cookie an earlier load left", () => {
      const COOKIE = "hologram_replica=replica-1";

      let originalMode;

      beforeEach(() => {
        originalMode = Durability.mode;
        Durability.mode = "indexeddb";

        ReplicaCookie.set("replica-1");
      });

      afterEach(() => {
        Durability.mode = originalMode;
        ReplicaCookie.clear();
      });

      it("goes when no stored batch moves a counter", () => {
        restore([{...move(1), writes: []}]);

        assert.equal(document.cookie, "");
      });

      it("stays while a stored batch moves a counter", () => {
        restore([move(1)]);

        assert.equal(document.cookie, COOKIE);
      });

      it("stays in a tab that doesn't send", () => {
        sinon.stub(Tabs, "sends").returns(false);

        restore([{...move(1), writes: []}]);

        assert.equal(document.cookie, COOKIE);
      });

      it("stays in a tab with no store", () => {
        Durability.mode = "memory";

        restore([{...move(1), writes: []}]);

        assert.equal(document.cookie, COOKIE);
      });
    });

    it("isn't added again after a reload", () => {
      mount(2, {replicaId: "replica-1", seq: 1});
      restore([move(1)]);

      assert.equal(likes(), 2);
    });

    it("isn't added again when the store names the replica only as it is read", () => {
      Replica.reset();
      Replica.offer({id: "replica-2", token: "token-2"});

      mount(2, {replicaId: "replica-1", seq: 1});
      restore([move(1)], () =>
        Replica.adopt({id: "replica-1", token: "token-1"}),
      );

      assert.equal(likes(), 2);
    });

    it("isn't added again when there is nothing to restore", () => {
      sinon.stub(Durability, "restore").returns(null);

      mount(2, {replicaId: "replica-1", seq: 1});
      Batches.adopt([move(1)]);
      DataLayer.restore();

      assert.equal(likes(), 2);
    });

    it("still shows for a batch above the page's number", () => {
      mount(2, {replicaId: "replica-1", seq: 1});
      restore([move(1), move(2, 10)]);

      assert.equal(likes(), 12);
    });

    it("still shows when the page names no number", () => {
      mount(2, null);
      restore([move(1)]);

      assert.equal(likes(), 3);
    });

    it("still shows when the page names another replica", () => {
      mount(2, {replicaId: "replica-2", seq: 1});
      restore([move(1)]);

      assert.equal(likes(), 3);
    });

    it("is added to the stored copy that goes over the page's", () => {
      mount(2, {replicaId: "replica-1", seq: 1});

      restore([move(1)], () =>
        LocalDatabase.restore(
          [{facts: {}, id: "p1", row: post(1, 100), type: POST}],
          null,
          null,
          false,
          null,
          [move(1)],
        ),
      );

      assert.equal(LocalDatabase.baseRow(POST, "p1").likes, 1);
      assert.equal(likes(), 2);
    });

    it("is judged by the page that filed the row, not by a later one", () => {
      mount(1, null);
      mount(2, {replicaId: "replica-1", seq: 1});
      restore([move(1)]);

      assert.equal(likes(), 2);
      assert.equal(LocalDatabase.baseRow(POST, "p1").likes, 1);
    });

    it("isn't judged by a page whose rows went before the store was read", () => {
      mount(2, {replicaId: "replica-1", seq: 1});
      LocalDatabase.reset();
      mount(1, null);
      restore([move(1)]);

      assert.equal(likes(), 2);
    });

    it("isn't judged by a page whose row went before the store was read", () => {
      mount(2, {replicaId: "replica-1", seq: 1});
      LocalDatabase.deleteRow(POST, "p1");
      mount(1, null);
      restore([move(1)]);

      assert.equal(likes(), 2);
    });

    describe("told by the counter's revision", () => {
      const withWrites = (seq, writes) => ({
        ...move(seq),
        writes: writes.map((write) => ({...move(seq).writes[0], ...write})),
      });

      it("isn't added again when the page names no number", () => {
        mount(2, null, 150);
        restore([move(1)]);

        assert.equal(likes(), 2);
      });

      it("isn't added again when the page is from a server that says nothing of numbers", () => {
        mount(2, undefined, 150);
        restore([move(1)]);

        assert.equal(likes(), 2);
      });

      it("isn't added again when the page names another replica", () => {
        mount(2, {replicaId: "replica-2", seq: 7}, 150);
        restore([move(1)]);

        assert.equal(likes(), 2);
      });

      it("isn't added again when the page's number is below the batch", () => {
        mount(2, {replicaId: "replica-1", seq: 1}, 150);
        restore([move(2)]);

        assert.equal(likes(), 2);
      });

      it("isn't added again on a page mounted after the store was read", () => {
        DataLayer.isStoreRestored = true;
        Batches.adopt([move(1)]);

        mount(2, null, 150);

        assert.equal(likes(), 2);
      });

      it("still shows over a lower revision", () => {
        mount(2, null, 149);
        restore([move(1)]);

        assert.equal(likes(), 3);
      });

      it("still shows over a higher revision", () => {
        mount(2, null, 151);
        restore([move(1)]);

        assert.equal(likes(), 3);
      });

      it("still shows over a row with no revision of the counter", () => {
        mount(2, null, undefined);
        LocalDatabase.baseRow(POST, "p1").$revisions = {title: 150};
        restore([move(1)]);

        assert.equal(likes(), 3);
      });

      it("still shows for a batch behind the head", () => {
        const behind = withWrites(2, [
          {attribute_ops: {likes: {increment: 10}}, stamp: 160},
        ]);

        mount(2, null, 160);
        restore([move(1), behind]);

        assert.equal(likes(), 13);
      });

      it("still shows over the stored copy that goes over the page's", () => {
        mount(2, null, 150);

        restore([move(1)], () =>
          LocalDatabase.restore(
            [{facts: {}, id: "p1", row: post(1, 100), type: POST}],
            null,
            null,
            false,
            null,
            [move(1)],
          ),
        );

        assert.equal(LocalDatabase.baseRow(POST, "p1").likes, 1);
        assert.equal(likes(), 2);
      });

      it("is judged by the last of the batch's moves", () => {
        const batch = withWrites(1, [{stamp: 150}, {stamp: 151}]);

        mount(3, null, 151);
        restore([batch]);

        assert.equal(likes(), 3);
      });

      it("still shows when only an earlier move's stamp is the revision", () => {
        const batch = withWrites(1, [{stamp: 150}, {stamp: 151}]);

        mount(1, null, 150);
        restore([batch]);

        assert.equal(likes(), 3);
      });

      it("is judged by a value the batch sets after the move", () => {
        const batch = withWrites(1, [
          {stamp: 150},
          {attribute_ops: {}, new_data: {likes: 7}, stamp: 151},
        ]);

        mount(7, null, 151);
        restore([batch]);

        assert.equal(likes(), 7);
      });

      describe("for a batch that writes more of the row", () => {
        const mountWith = (revisions) => {
          mount(2, null, 150);
          Object.assign(
            LocalDatabase.baseRow(POST, "p1").$revisions,
            revisions,
          );
        };

        const batch = withWrites(1, [{new_data: {title: "new"}}]);

        it("isn't added again when the other field's revision is higher", () => {
          mountWith({title: 160});
          restore([batch]);

          assert.equal(likes(), 2);
        });

        it("isn't added again when the page sent no revision of the other field", () => {
          mountWith({});
          restore([batch]);

          assert.equal(likes(), 2);
        });

        it("isn't added again when an earlier write of the batch set the other field", () => {
          mount(2, null, 151);
          LocalDatabase.baseRow(POST, "p1").$revisions.title = 150;

          restore([
            withWrites(1, [
              {attribute_ops: {}, new_data: {title: "new"}},
              {stamp: 151},
            ]),
          ]);

          assert.equal(likes(), 2);
        });

        it("still shows when the other field's revision is lower", () => {
          mountWith({title: 149});
          restore([batch]);

          assert.equal(likes(), 3);
        });
      });

      it("isn't told by the revision of another field", () => {
        const batch = withWrites(1, [{new_data: {title: "new"}}]);

        mount(2, null, 140);
        LocalDatabase.baseRow(POST, "p1").$revisions.title = 150;
        restore([batch]);

        assert.equal(likes(), 3);
      });
    });

    it("isn't added again when its answer comes", () => {
      mount(2, {replicaId: "replica-1", seq: 1});
      restore([move(1)]);
      confirm(1);

      assert.deepStrictEqual(Batches.pending, []);
      assert.equal(likes(), 2);
    });

    describe("on a page mounted after the store was read", () => {
      beforeEach(() => {
        DataLayer.isStoreRestored = true;
        Batches.adopt([move(1)]);
      });

      it("isn't added again", () => {
        mount(2, {replicaId: "replica-1", seq: 1});

        assert.equal(likes(), 2);
      });

      it("still shows over a row the page didn't file", () => {
        Deltas.apply({put_entity: {[POST]: [post(1, 100)]}});
        mount(2, {replicaId: "replica-1", seq: 1});

        assert.equal(likes(), 2);
        assert.equal(LocalDatabase.baseRow(POST, "p1").likes, 1);
      });

      it("still shows for a batch with no number yet", () => {
        const batch = Batches.open("page");

        batch.append(move(null, 10).writes[0]);
        Batches.pending.push(batch);

        mount(2, {replicaId: "replica-1", seq: 1});

        assert.isNull(batch.seq);
        assert.equal(likes(), 12);
      });

      it("shows again over an older whole row a frame brings", () => {
        mount(2, {replicaId: "replica-1", seq: 1});
        Deltas.apply({put_entity: {[POST]: [post(1, 100)]}});

        assert.equal(likes(), 2);
        assert.equal(LocalDatabase.baseRow(POST, "p1").likes, 1);

        confirm(1);

        assert.equal(LocalDatabase.baseRow(POST, "p1").likes, 2);
      });

      it("shows again over an older value a patch brings", () => {
        mount(2, {replicaId: "replica-1", seq: 1});
        patch({$revisions: {likes: 210}, id: "p1", likes: 5}, 0);

        assert.equal(LocalDatabase.baseRow(POST, "p1").likes, 5);
        assert.equal(likes(), 6);

        confirm(1);

        assert.equal(LocalDatabase.baseRow(POST, "p1").likes, 6);
      });

      it("isn't added again over a patch of another field", () => {
        mount(2, {replicaId: "replica-1", seq: 1});
        patch({$revisions: {title: 210}, id: "p1", title: "new"}, 0);

        assert.equal(LocalDatabase.getRow(POST, "p1").title, "new");
        assert.equal(likes(), 2);
      });

      it("isn't added again over a patch that has it", () => {
        mount(2, {replicaId: "replica-1", seq: 1});
        patch({$revisions: {likes: 210}, id: "p1", likes: 5}, 1);

        assert.equal(likes(), 5);

        confirm(1);

        assert.equal(LocalDatabase.baseRow(POST, "p1").likes, 5);
      });

      describe("in a batch that sets a value too", () => {
        const setTitle = {
          entity_id: "p1",
          entity_type: POST,
          new_data: {title: "mine"},
          op: "update",
          stamp: 150,
        };

        const shown = () => LocalDatabase.getRow(POST, "p1");

        // The page's row after the batch, and a frame read before it, which has an older title.
        const mountAndPatch = (writes) => {
          Batches.reset();
          Batches.adopt([{...move(1), writes}]);

          mountIncluded();
          patch({$revisions: {title: 140}, id: "p1", title: "older"}, 0);
        };

        const mountIncluded = () =>
          DataLayer.ingestMountData({
            actorKey: null,
            syncApplied: {replicaId: "replica-1", seq: 1},
            syncPoint: "10",
            syncRows: {
              put_entity: {
                [POST]: [
                  {
                    ...post(2, 150),
                    $revisions: {likes: 150, title: 150},
                    title: "mine",
                  },
                ],
              },
            },
          });

        for (const [what, writes] of [
          ["alone", [setTitle]],
          [
            "in the write that moves the counter",
            [{...move(1).writes[0], new_data: {title: "mine"}}],
          ],
          ["beside the move", [setTitle, move(1).writes[0]]],
        ]) {
          it(`keeps showing the value over an older one a patch brings, set ${what}`, () => {
            mountAndPatch(writes);

            assert.equal(LocalDatabase.baseRow(POST, "p1").title, "older");
            assert.equal(shown().title, "mine");
            assert.equal(shown().likes, 2);
            assert.equal(LocalDatabase.getTable(POST).p1.title, "mine");
            assert.equal(LocalDatabase.getTable(POST).p1.likes, 2);

            confirm(1);

            assert.equal(LocalDatabase.baseRow(POST, "p1").title, "mine");
            assert.equal(shown().title, "mine");
            assert.equal(shown().likes, 2);
          });
        }

        it("shows a newer value a patch brings", () => {
          mountAndPatch([setTitle]);
          patch({$revisions: {title: 160}, id: "p1", title: "newer"}, 0);

          assert.equal(shown().title, "newer");

          confirm(1);

          assert.equal(shown().title, "newer");
        });

        it("leaves the page's row as it is", () => {
          Batches.reset();
          Batches.adopt([
            {
              ...move(1),
              writes: [{...move(1).writes[0], new_data: {title: "mine"}}],
            },
          ]);

          mountIncluded();
          const row = LocalDatabase.baseRow(POST, "p1");

          assert.strictEqual(shown(), row);
          assert.strictEqual(LocalDatabase.getTable(POST).p1, row);

          confirm(1);

          assert.strictEqual(LocalDatabase.baseRow(POST, "p1"), row);
        });
      });

      describe("in a batch that cancels a job", () => {
        const JOB = "MyApp.ImportJob";

        const job = (status, revision) => ({
          $revisions: {status: revision},
          id: "j1",
          status,
        });

        const patchJob = (changes, appliedSeq) =>
          SyncStream.receiveFrame("sync_deltas", {
            applied_seq: appliedSeq,
            cursor: null,
            deltas: {patch_entity: {[JOB]: [{id: "j1", ...changes}]}},
            final_seq: null,
            log_seq: null,
            sync_tokens_digest: null,
          });

        const shown = () => LocalDatabase.getRow(JOB, "j1").status;

        beforeEach(() => {
          globalThis.Hologram.sync.model[JOB] = {
            attributes: {id: "id", label: "string", status: "enum"},
            enumValues: {
              status: ["queued", "running", "done", "failed", "cancelled"],
            },
            relationships: {},
            serverOnly: [],
          };

          Model.reset();
          Batches.reset();

          Batches.adopt([
            {
              ...move(1),
              writes: [{entity_id: "j1", entity_type: JOB, op: "cancel"}],
            },
          ]);

          DataLayer.ingestMountData({
            actorKey: null,
            syncApplied: {replicaId: "replica-1", seq: 1},
            syncPoint: "10",
            syncRows: {put_entity: {[JOB]: [job("cancelled", 150)]}},
          });
        });

        it("keeps showing the job as cancelled over an older status a patch brings", () => {
          patchJob(job("running", 140), 0);

          assert.equal(LocalDatabase.baseRow(JOB, "j1").status, "running");
          assert.equal(shown(), "cancelled");
          assert.equal(LocalDatabase.getTable(JOB).j1.status, "cancelled");

          Batches.settle(1, {
            overridden_values: {},
            replacement_values: {
              0: {$revisions: {status: 150}, status: "cancelled"},
            },
            status: "confirmed",
          });

          assert.equal(LocalDatabase.baseRow(JOB, "j1").status, "cancelled");
          assert.equal(shown(), "cancelled");
        });

        it("shows the job as ended when a patch says so", () => {
          patchJob(job("done", 160), 0);

          assert.equal(shown(), "done");
        });
      });

      it("shows again over a stored copy put in place of the page's", () => {
        mount(2, {replicaId: "replica-1", seq: 1});
        LocalDatabase.putStored(POST, post(1, 100), undefined);

        assert.equal(likes(), 2);
        assert.equal(LocalDatabase.baseRow(POST, "p1").likes, 1);
      });

      it("is judged anew when the row went and another page brings it", () => {
        mount(2, {replicaId: "replica-1", seq: 1});
        LocalDatabase.deleteRow(POST, "p1");
        mount(1, null);

        assert.equal(likes(), 2);
      });

      it("is judged anew when every row went", () => {
        mount(2, {replicaId: "replica-1", seq: 1});
        LocalDatabase.reset();
        mount(1, null);

        assert.equal(likes(), 2);
      });
    });
  });

  // Over a real store and a real election, for what the pieces do together.
  describe("taking up the store of a running group", () => {
    const TASK = "MyApp.Task";
    const USER = "MyApp.User";

    let originalTracker, previousIndexedDB, previousKeyRange, releases;

    before(() => {
      previousIndexedDB = globalThis.indexedDB;
      previousKeyRange = globalThis.IDBKeyRange;

      globalThis.indexedDB = fakeIndexedDB;
      globalThis.IDBKeyRange = FDBKeyRange;
    });

    after(() => {
      if (previousIndexedDB === undefined) {
        delete globalThis.indexedDB;
      } else {
        globalThis.indexedDB = previousIndexedDB;
      }

      if (previousKeyRange === undefined) {
        delete globalThis.IDBKeyRange;
      } else {
        globalThis.IDBKeyRange = previousKeyRange;
      }
    });

    beforeEach(async () => {
      originalTracker = {
        documentPeriod: IdentityTracker.documentPeriod,
        period: IdentityTracker.period,
        periods: IdentityTracker.periods,
        tag: IdentityTracker.tag,
      };

      releases = [];

      globalThis.Hologram.sync = {
        dataModelDigest: "model-a",
        model: {
          [TASK]: {
            attributes: {id: "id", title: "string"},
            relationships: {},
            serverOnly: [],
          },
          [USER]: {
            attributes: {id: "id", name: "string", points: "integer"},
            relationships: {},
            serverOnly: [],
          },
        },
        policyDigest: "0123456789abcdef",
        protocolVersion: 7,
      };

      Model.reset();
      Batches.reset();
      Replica.reset();
      LocalDatabase.reset();
      IdentityTracker.init("1.tag-1");

      DataLayer.isStoreRestored = false;
      LocalDatabase.actorKey = "u1";

      sinon.stub(Batches, "flush");
      sinon.stub(Sse, "reconnect");
      sinon.stub(SyncStream, "scheduleRender");

      await Durability.reset();
    });

    afterEach(async () => {
      await Tabs.leave();

      releases.forEach((release) => release());

      await Durability.reset();

      Object.assign(IdentityTracker, originalTracker);

      Batches.reset();
      Replica.reset();
      LocalDatabase.reset();

      DataLayer.isStoreRestored = false;
      LocalDatabase.actorKey = null;
      LocalDatabase.actorEntityId = null;

      SyncStream.awaitingIdentity = false;
      SyncStream.awaitingPair = false;
      SyncStream.followedTag = null;
      SyncStream.rowsChangedSinceRender = false;
      SyncStream.syncCursor = null;

      Tabs.takingLead = false;

      delete globalThis.Hologram.durability;
      delete globalThis.Hologram.sync;
      delete globalThis.Hologram.writes;
    });

    // Takes the group's lock the way another tab would, and answers what lets it go.
    const holdLeaderLock = async (group) => {
      let release;

      const held = new Promise((resolve) => {
        release = resolve;
      });

      await new Promise((granted) => {
        navigator.locks.request(`${group}.leader`, () => {
          granted();

          return held;
        });
      });

      releases.push(release);

      return release;
    };

    // Writes to the store the way another tab would, over a connection of its own. The first one
    // creates it, as durability_test.mjs does.
    const writeStore = (write) =>
      new Promise((resolve, reject) => {
        const opening = globalThis.indexedDB.open(Durability.databaseName(), 1);

        opening.onupgradeneeded = () => {
          const db = opening.result;

          db.createObjectStore("entities", {keyPath: ["type", "id"]});
          db.createObjectStore("meta");
          db.createObjectStore("queue", {keyPath: "seq"});
        };

        opening.onerror = () => reject(opening.error);

        opening.onsuccess = () => {
          const db = opening.result;

          const transaction = db.transaction(
            ["entities", "meta", "queue"],
            "readwrite",
          );

          write(transaction);

          transaction.onabort = () => reject(transaction.error);

          transaction.oncomplete = () => {
            db.close();
            resolve();
          };
        };
      });

    const putMeta = (transaction, entries) => {
      const meta = transaction.objectStore("meta");

      for (const [key, value] of Object.entries(entries)) {
        meta.put(value, key);
      }
    };

    // Only for what must not happen, after a wait for what does: a busy machine can need longer.
    const settled = () => new Promise((resolve) => setTimeout(resolve, 50));

    // Waits until the given assertions pass, and fails with their error if they don't in time.
    const eventually = async (check) => {
      const deadline = Date.now() + 1_000;

      for (;;) {
        try {
          await check();

          return;
        } catch (error) {
          if (Date.now() >= deadline) {
            throw error;
          }
        }

        await waitForEventLoop();
      }
    };

    const write = (id) => {
      Batches.open("page");
      Batches.current().append({
        entity_id: id,
        entity_type: TASK,
        op: "delete",
        stamp: 1,
      });

      return Batches.close();
    };

    describe("a write whose save failed during a change of user", () => {
      const page = {id: "replica-page", token: "token-page"};

      let sent, user;

      const follow = (actorKey, identityTag) => {
        user = {actorEntityId: actorKey, actorKey, identityTag};

        DataLayer.followIdentity(user);
      };

      // Each send is answered and its batch dropped by then, so nothing is left to go out again.
      const allSent = (expected) =>
        eventually(async () => {
          assert.deepStrictEqual(sent, expected);
          assert.deepStrictEqual(Batches.pending, []);
          assert.deepStrictEqual(await Durability.queuedBatches(), []);
        });

      // Another tab stores a batch under the next number, then tells this one, which sends it.
      const writeElsewhere = async (id) => {
        const batch = new Batch(null);

        batch.actorKey = "u1";
        batch.append({
          entity_id: id,
          entity_type: TASK,
          op: "delete",
          stamp: 1,
        });

        await writeStore((transaction) => {
          const counter = transaction.objectStore("meta").get("seq");

          counter.onsuccess = () => {
            batch.seal((counter.result ?? 0) + 1);
            transaction.objectStore("queue").put(batch.record());
            putMeta(transaction, {seq: batch.seq});
          };
        });

        Tabs.receive({kind: "sealed", record: batch.record()});

        await eventually(() =>
          assert.include(
            sent.map(([, , sentId]) => sentId),
            id,
          ),
        );
      };

      beforeEach(async () => {
        sent = [];
        user = {actorEntityId: "u1", actorKey: "u1", identityTag: "1.tag-1"};

        Batches.flush.restore();

        sinon.stub(Replica, "requestOwn").callThrough();
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        sinon.stub(Sse, "isStarted").value(true);

        // The server mints a pair for every stream that opens.
        Sse.reconnect.callsFake(async () => {
          await waitForEventLoop();

          const count = Sse.reconnect.callCount;
          const replica = {id: `replica-${count}`, token: `token-${count}`};

          if (DataLayer.takeHandshake({...user, replica})) {
            DataLayer.streamOpened();
          }
        });

        sinon.stub(Writes, "send").callsFake(async ({seq, writes}) => {
          sent.push([Replica.id, seq, writes[0].entity_id]);

          return {
            overridden_values: {},
            replacement_values: {},
            status: "confirmed",
          };
        });

        await DataLayer.boot({readActorKey: () => "u1", replica: page});
        DataLayer.restore();
      });

      it("goes out ahead of another tab's later writes once the user is back", async () => {
        const starting = sinon.spy(FDBDatabase.prototype, "transaction");

        const own = write("own");
        const saving = starting.lastCall.returnValue;

        follow("u2", "2.tag-2");
        saving.abort();

        await eventually(() => {
          assert.isTrue(own.filed);
          assert.equal(Tabs.name, Durability.groupName("u2"));
        });

        await settled();

        assert.deepStrictEqual(sent, []);

        follow("u1", "3.tag-3");
        await allSent([[page.id, 1, "own"]]);

        await writeElsewhere("created");
        await writeElsewhere("edited");

        await allSent([
          [page.id, 1, "own"],
          [page.id, 2, "created"],
          [page.id, 3, "edited"],
        ]);

        sinon.assert.notCalled(Replica.requestOwn);
      });

      // Either way an error event tells of the failure before the abort event does, so the save is
      // made again before the abort is known.
      for (const [how, errorName, fail] of [
        ["is aborted", undefined, (saving) => saving.abort()],
        [
          "fails on a request",
          "ConstraintError",
          (saving) => {
            const queue = saving.objectStore("queue");

            queue.add({seq: 1});
            queue.add({seq: 1});
          },
        ],
      ]) {
        it(`goes out ahead of newer writes when the user is back before the save ${how}`, async () => {
          const starting = sinon.spy(FDBDatabase.prototype, "transaction");

          write("own");
          const saving = starting.lastCall.returnValue;

          follow("u2", "2.tag-2");
          follow("u1", "3.tag-3");
          write("second");
          fail(saving);
          write("third");

          await allSent([
            [page.id, 1, "own"],
            [page.id, 2, "second"],
            [page.id, 3, "third"],
          ]);

          await writeElsewhere("created");

          await allSent([
            [page.id, 1, "own"],
            [page.id, 2, "second"],
            [page.id, 3, "third"],
            [page.id, 4, "created"],
          ]);

          assert.equal(saving.error?.name, errorName);
          assert.equal(Durability.mode, "indexeddb");
          sinon.assert.notCalled(Replica.requestOwn);
        });
      }
    });

    describe("a pair for the tab's writes", () => {
      const page = {id: "replica-page", token: "token-page"};
      const next = {id: "replica-next", token: "token-next"};

      let sent;

      const replaceSession = () =>
        DataLayer.takeHandshake({
          actorEntityId: null,
          actorKey: null,
          identityTag: "2.tag-2",
          replica: next,
        });

      const bootVisitor = async () => {
        LocalDatabase.actorKey = null;

        await DataLayer.boot({readActorKey: () => null, replica: page});
        DataLayer.restore();
      };

      beforeEach(() => {
        sent = [];

        Batches.flush.restore();

        // The server refuses a pair bound to a session that is gone.
        sinon.stub(Writes, "send").callsFake(async () => {
          sent.push(Replica.id);

          return Replica.id === next.id
            ? {
                overridden_values: {},
                replacement_values: {},
                status: "confirmed",
              }
            : {httpStatus: 403, status: "failed"};
        });
      });

      // What the wait rests on: a pair taken by a tab still in its group would be written nowhere.
      it("is waited for outside the group by a tab that led when its store failed", async () => {
        await DataLayer.boot({readActorKey: () => "u1", replica: page});
        DataLayer.restore();

        const starting = sinon.spy(FDBDatabase.prototype, "transaction");

        assert.isTrue(Tabs.leader);
        assert.isNotNull(Tabs.name);

        write("t1");
        starting.lastCall.returnValue.abort();

        await eventually(() => {
          assert.isTrue(Replica.awaitingOwn);
          assert.isNull(Tabs.name);
        });

        await settled();

        assert.equal(Batches.pending.length, 1);
        assert.deepStrictEqual(sent, []);
      });

      it("is the new session's, written down, once a visitor's session was replaced", async () => {
        await bootVisitor();

        assert.isTrue(replaceSession());
        assert.deepStrictEqual(Replica.current(), page);

        write("t1");

        await eventually(() => {
          assert.deepStrictEqual(sent, [page.id, next.id]);
          assert.deepStrictEqual(Batches.pending, []);
          assert.isTrue(Durability.holdsIdentity());
        });
      });

      it("is the new session's once a visitor's session was replaced, with no store", async () => {
        const indexedDB = globalThis.indexedDB;

        globalThis.indexedDB = undefined;

        try {
          await bootVisitor();
        } finally {
          globalThis.indexedDB = indexedDB;
        }

        write("t1");
        await eventually(() => assert.isTrue(Replica.awaitingOwn));
        await settled();

        assert.deepStrictEqual(sent, []);

        assert.isTrue(replaceSession());
        await DataLayer.wakeSender();

        assert.deepStrictEqual(sent, [next.id]);
        assert.deepStrictEqual(Batches.pending, []);
      });
    });

    // The stored place isn't past the page's point, so a tab leading from it would keep the page's.
    it("takes the stored record over the page's older row in a tab handed the lead while starting", async () => {
      await writeStore((transaction) => {
        putMeta(transaction, {
          actorKey: "u1",
          clock: 0,
          cursor: "12.7.1700000000000000.digest-1.p0.t0",
          syncTokensDigest: "digest-1",
          "replica:u1": {id: "replica-1", token: "token-1"},
          seq: 0,
        });

        transaction.objectStore("entities").put({
          facts: {},
          id: "t1",
          row: {id: "t1", title: "stored"},
          type: TASK,
        });
      });

      const release = await holdLeaderLock(Durability.groupName("u1"));

      await DataLayer.boot({
        readActorKey: () => "u1",
        replica: {id: "replica-2", token: "token-2"},
      });

      release();
      await waitForEventLoop();

      assert.isTrue(Tabs.leader);

      DataLayer.ingestMountData({
        actorKey: "u1",
        identityPeriod: IdentityTracker.period,
        syncPoint: "20",
        syncRows: {put_entity: {[TASK]: [{id: "t1", title: "the page's"}]}},
        syncTokensDigest: "digest-1",
      });

      assert.equal(LocalDatabase.baseRow(TASK, "t1").title, "the page's");

      DataLayer.restore();

      assert.equal(LocalDatabase.baseRow(TASK, "t1").title, "stored");
    });

    // The stored place isn't past the page's point either way, and compares with it only under
    // the same digest of the sync tokens.
    for (const [kept, syncTokensDigest] of [
      ["the page's", "digest-1"],
      ["the stored", "digest-2"],
    ]) {
      it(`keeps ${kept} copy over a store of ${syncTokensDigest}, leading from it with a page of digest-1`, async () => {
        await writeStore((transaction) => {
          putMeta(transaction, {
            actorKey: "u1",
            clock: 0,
            cursor: `12.7.1700000000000000.${syncTokensDigest}.p0.t0`,
            syncTokensDigest,
            "replica:u1": {id: "replica-1", token: "token-1"},
            seq: 0,
          });

          transaction.objectStore("entities").put({
            facts: {},
            id: "t1",
            row: {id: "t1", title: "the stored"},
            type: TASK,
          });
        });

        await DataLayer.boot({
          readActorKey: () => "u1",
          replica: {id: "replica-2", token: "token-2"},
        });

        assert.isTrue(Tabs.leadsFromStore());

        DataLayer.ingestMountData({
          actorKey: "u1",
          identityPeriod: IdentityTracker.period,
          syncPoint: "20",
          syncRows: {put_entity: {[TASK]: [{id: "t1", title: "the page's"}]}},
          syncTokensDigest: "digest-1",
        });

        DataLayer.restore();

        assert.equal(LocalDatabase.baseRow(TASK, "t1").title, kept);
      });
    }

    // The first page includes the move and the store has no copy of the row. A patch of another field
    // then stores the whole row, move included, and the second load reads it back.
    it("counts a move once after a second reload over a page's row a patch stored", async () => {
      const move = new Batch(null);

      move.actorKey = "u1";
      move.append({
        attribute_ops: {points: {increment: 1}},
        entity_id: "u5",
        entity_type: USER,
        op: "update",
        stamp: 150,
      });
      move.seal(1);

      await writeStore((transaction) => {
        putMeta(transaction, {
          actorKey: "u1",
          clock: 0,
          cursor: "12.7.1700000000000000.digest-1.p0.t0",
          "replica:u1": {id: "replica-1", token: "token-1"},
          seq: 1,
        });

        transaction.objectStore("queue").put(move.record());
      });

      const points = () => LocalDatabase.getRow(USER, "u5").points;

      await DataLayer.boot({
        readActorKey: () => "u1",
        replica: {id: "replica-2", token: "token-2"},
      });

      DataLayer.ingestMountData({
        actorKey: "u1",
        identityPeriod: IdentityTracker.period,
        syncApplied: {replicaId: "replica-1", seq: 1},
        syncPoint: "20",
        syncRows: {
          put_entity: {
            [USER]: [{$revisions: {points: 200}, id: "u5", points: 2}],
          },
        },
      });

      DataLayer.restore();

      assert.equal(points(), 2);

      const listeners = {};

      SyncStream.listen({
        addEventListener: (type, listener) => {
          listeners[type] = listener;
        },
      });

      const persisting = sinon.spy(Durability, "persistFrame");

      listeners.sync_deltas({
        data: JSON.stringify({
          applied_seq: null,
          cursor: null,
          data_model_digest: "model-a",
          deltas: {
            patch_entity: {
              [USER]: [{$revisions: {name: 210}, id: "u5", name: "new"}],
            },
          },
        }),
      });

      await persisting.firstCall.returnValue;

      // The second load, whose page carries no row.
      Batches.reset();
      Replica.reset();
      LocalDatabase.reset();
      DataLayer.isStoreRestored = false;
      SyncStream.syncCursor = null;

      await Durability.load();
      DataLayer.restore();

      assert.equal(LocalDatabase.getRow(USER, "u5").name, "new");
      assert.equal(Batches.pending.length, 1);
      assert.equal(points(), 2);
    });

    // The tab files a move between its follow and its join. The tab leading the new user's group
    // sends it, and stores the frame and the landed mark before this tab reads, but the answer
    // reaches this tab only after its restore.
    it("counts a move once when the stored row already holds it", async () => {
      await writeStore((transaction) =>
        putMeta(transaction, {
          actorKey: "u2",
          clock: 0,
          cursor: "10.7.1700000000000000.digest-1.p0.t0",
          "replica:u2": {id: "replica-2", token: "token-2"},
          seq: 6,
        }),
      );

      await Durability.open();
      await Tabs.join(Durability.groupName("u1"), {});
      await holdLeaderLock(Durability.groupName("u2"));

      const move = Tabs.move;

      let seal;

      const sealed = new Promise((resolve) => {
        seal = resolve;
      });

      sinon.stub(Tabs, "move").callsFake(async (group) => {
        await sealed;
        await Batches.recorded();

        const [filed] = Batches.pending;

        await writeStore((transaction) => {
          putMeta(transaction, {
            cursor: "12.7.1700000000000000.digest-1.p0.t0",
          });

          transaction
            .objectStore("queue")
            .put({...filed.record(), syncedWriteIndexes: [0]});

          transaction.objectStore("entities").put({
            facts: {},
            id: "u2",
            row: {$revisions: {}, id: "u2", points: 2},
            type: USER,
          });
        });

        return move.call(Tabs, group);
      });

      const readied = new Promise((resolve) => {
        const ready = Tabs.ready;

        sinon.stub(Tabs, "ready").callsFake((readForeign) => {
          ready.call(Tabs, readForeign);
          resolve();
        });
      });

      DataLayer.followIdentity({
        actorEntityId: "u2",
        actorKey: "u2",
        identityTag: "2.tag-2",
        userRow: {
          put_entity: {[USER]: [{$revisions: {}, id: "u2", points: 1}]},
        },
      });

      Batches.open("page");

      Batches.current().append({
        attribute_ops: {points: {increment: 1}},
        entity_id: "u2",
        entity_type: USER,
        op: "update",
        stamp: 1_756_100_000_123_000,
      });

      Batches.close();
      seal();

      await readied;

      const [{seq}] = Batches.pending;

      assert.equal(seq, 7);
      assert.equal(LocalDatabase.getRow(USER, "u2").points, 2);

      Tabs.receive({
        answer: {
          overridden_values: {},
          replacement_values: {},
          status: "confirmed",
        },
        kind: "answered",
        seq,
      });

      assert.deepStrictEqual(Batches.pending, []);
      assert.equal(LocalDatabase.baseRow(USER, "u2").points, 2);
    });
  });

  describe("wakeSender()", () => {
    it("wakes nothing when no handshake left anything to wake it for", () => {
      const flush = sinon.stub(Batches, "flush");

      assert.isNull(DataLayer.wakeSender());
      sinon.assert.notCalled(flush);

      flush.restore();
    });
  });

  describe("wantsReplica()", () => {
    afterEach(() => {
      Replica.reset();
    });

    it("answers whether the tab is waiting for an identity", () => {
      assert.isFalse(DataLayer.wantsReplica());

      Replica.requestOwn();

      assert.isTrue(DataLayer.wantsReplica());
    });
  });

  it("streamClosed()", () => {
    const ending = sinon.stub(LazyQueries, "disconnected");

    DataLayer.streamClosed();

    sinon.assert.calledOnce(ending);
  });

  describe("streamOpened()", () => {
    it("wakes the sender", () => {
      const flushing = sinon.stub(Batches, "flush");

      DataLayer.streamOpened();

      sinon.assert.calledOnceWithExactly(flushing);
    });

    it("wakes the sender of the old databases", () => {
      sinon.stub(Batches, "flush");

      const draining = sinon.stub(OldDatabases, "drain");

      DataLayer.streamOpened();

      sinon.assert.calledOnceWithExactly(draining);
    });
  });

  describe("streamBeat()", () => {
    it("wakes the sender when the queue is empty", () => {
      const flushing = sinon.stub(Batches, "flush");

      sinon.stub(Batches, "pendingCount").returns(0);

      DataLayer.streamBeat();

      sinon.assert.calledOnceWithExactly(flushing);
    });

    // A beat must never send a batch again: it would cut a retry's backoff short, and repeat a send
    // that raised.
    it("leaves a queue holding batches alone", () => {
      const flushing = sinon.stub(Batches, "flush");

      sinon.stub(Batches, "pendingCount").returns(1);

      DataLayer.streamBeat();

      sinon.assert.notCalled(flushing);
    });

    it("counts the beat for the old databases, whatever the queue holds", () => {
      const beating = sinon.stub(OldDatabases, "beat");

      sinon.stub(Batches, "flush");
      sinon.stub(Batches, "pendingCount").onFirstCall().returns(0).returns(1);

      DataLayer.streamBeat();
      DataLayer.streamBeat();

      sinon.assert.calledTwice(beating);
    });
  });
});
