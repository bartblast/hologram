"use strict";

import {assert, defineRuntimeGlobals, sinon} from "./support/helpers.mjs";

import Batch from "../../assets/js/batch.mjs";
import Clock from "../../assets/js/clock.mjs";
import Deltas from "../../assets/js/deltas.mjs";
import LocalDatabase from "../../assets/js/local_database.mjs";
import Model from "../../assets/js/model.mjs";
import Overlay from "../../assets/js/overlay.mjs";

defineRuntimeGlobals();

describe("LocalDatabase", () => {
  let originalSync;

  beforeEach(() => {
    originalSync = globalThis.Hologram.sync;

    LocalDatabase.reset();
    Overlay.reset();
  });

  // The overlay is module state and only a reset drops a pushed batch - LocalDatabase.reset() does
  // not touch it - so a suite that leaves one behind folds its own pending writes into whatever
  // reads next. Only the LAST test to push is exposed, which is what makes this a trap rather than
  // a bug: the ordering decides, not the code.
  afterEach(() => {
    Overlay.reset();

    globalThis.Hologram.sync = originalSync;
  });

  // A delete is the one write that folds without asking the model anything, which is what makes it
  // the cheapest way to prove a getter goes through the overlay at all. What the fold ANSWERS is
  // Overlay's own suite's business - these three say only that the reads route and the base reads
  // do not.
  //
  // The rows they file carry NO revisions, which is what leaves this stamp of 1 free to be any
  // number: a delete stands against a row holding nothing that could have moved. Give one of them
  // a `$revisions` and the delete starts being weighed against it.
  const pendingDelete = (type, id) => {
    const batch = new Batch("cid");

    batch.append({entity_id: id, entity_type: type, op: "delete", stamp: 1});
    Overlay.push(batch);
  };

  // A stored place with the given seq, under the given digest of the sync tokens.
  const place = (seq, syncTokensDigest = "digest-1") =>
    `${seq}.7.1700000000000000.${syncTokensDigest}.p0.t0`;

  // Restores a store of the page's digest of the sync tokens, whose place isn't past the point the
  // page's render read at, which keeps the rows the page carried (see LocalDatabase.restore).
  const restoreUnderPage = (records, finalSeq = null) => {
    LocalDatabase.noteCarriedPoint("100", "digest-1");
    LocalDatabase.restore(records, finalSeq, place("100"), true, "digest-1");
  };

  describe("getRow() and baseRow()", () => {
    it("reads a pending write, where the base read does not", () => {
      const row = {id: "t1", title: "Draft copy"};

      LocalDatabase.putRow("MyApp.Task", row);
      pendingDelete("MyApp.Task", "t1");

      assert.isNull(LocalDatabase.getRow("MyApp.Task", "t1"));
      assert.strictEqual(LocalDatabase.baseRow("MyApp.Task", "t1"), row);
    });
  });

  describe("getTable() and baseTable()", () => {
    it("reads a pending write, where the base read does not", () => {
      LocalDatabase.putRow("MyApp.Task", {id: "t1", title: "Draft copy"});
      pendingDelete("MyApp.Task", "t1");

      assert.deepEqual(LocalDatabase.getTable("MyApp.Task"), {});
      assert.deepEqual(Object.keys(LocalDatabase.baseTable("MyApp.Task")), [
        "t1",
      ]);
    });
  });

  describe("getTargetIds() and baseTargetIds()", () => {
    it("reads a pending write, where the base read does not", () => {
      LocalDatabase.addFact("MyApp.Project", "tasks", "p1", "t1");
      pendingDelete("MyApp.Project", "p1");

      assert.deepEqual(
        LocalDatabase.getTargetIds("MyApp.Project", "tasks", "p1"),
        new Set(),
      );

      assert.deepEqual(
        LocalDatabase.baseTargetIds("MyApp.Project", "tasks", "p1"),
        new Set(["t1"]),
      );
    });
  });

  // What a frame does to a row a pending write is sitting on. Each of the three modules has its
  // own suite for its own half, and what is true only of them together is that they agree about
  // the revisions: Deltas files the arriving ones into the base, Overlay weighs the pending write
  // against them, and the getter is where the two meet. A frame and a write that disagree are
  // spelled here end to end rather than as two halves nobody puts side by side.
  describe("a frame landing under a pending write", () => {
    const TASK = "MyApp.Task";
    const stamp = 1_756_100_000_123 * 1000;

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [TASK]: {
            attributes: {id: "id", title: "string"},
            constraints: {},
            defaults: {},
            enumValues: {},
            frameworkFields: [],
            relationships: {},
            serverOnly: [],
          },
        },
      };

      Clock.reset();
      Model.reset();
    });

    // Ingest lifts the clock past every revision it sees, and these carry huge ones - left behind,
    // they would stamp whatever suite reads the clock next.
    afterEach(() => {
      Clock.reset();
    });

    const filed = (revision) =>
      Deltas.apply({
        put_entity: {
          [TASK]: [
            {id: "t1", title: "Draft copy", $revisions: {title: revision}},
          ],
        },
      });

    const patched = (title, revision) =>
      Deltas.apply({
        patch_entity: {
          [TASK]: [{id: "t1", title, $revisions: {title: revision}}],
        },
      });

    const pending = (write) => {
      const batch = new Batch("cid");

      batch.append(write);
      Overlay.push(batch);
    };

    it("reads a newer server value through a pending write to the same column", () => {
      filed(10);
      pending({
        entity_id: "t1",
        entity_type: TASK,
        new_data: {title: "Mine"},
        op: "update",
        stamp,
      });

      assert.equal(LocalDatabase.getRow(TASK, "t1").title, "Mine");

      patched("Theirs", stamp + 1);

      assert.equal(LocalDatabase.getRow(TASK, "t1").title, "Theirs");
    });

    it("keeps a pending delete's row once a newer edit lands", () => {
      filed(10);
      pending({entity_id: "t1", entity_type: TASK, op: "delete", stamp});

      assert.isNull(LocalDatabase.getRow(TASK, "t1"));

      patched("Theirs", stamp + 1);

      assert.equal(LocalDatabase.getRow(TASK, "t1").title, "Theirs");
    });
  });

  describe("actorKey", () => {
    beforeEach(() => {
      LocalDatabase.actorKey = null;
      LocalDatabase.isActorKeySet = false;
      LocalDatabase.actorKeyChanges = 0;
    });

    it("doesn't count the first user set as a change", () => {
      LocalDatabase.actorKey = "user-1";

      assert.strictEqual(LocalDatabase.actorKeyChanges, 0);
      assert.strictEqual(LocalDatabase.actorKey, "user-1");
    });

    it("counts a later change of user", () => {
      LocalDatabase.actorKey = "user-1";
      LocalDatabase.actorKey = "user-2";

      assert.strictEqual(LocalDatabase.actorKeyChanges, 1);
    });

    it("doesn't count the same user set again", () => {
      LocalDatabase.actorKey = "user-1";
      LocalDatabase.actorKey = "user-1";

      assert.strictEqual(LocalDatabase.actorKeyChanges, 0);
    });

    it("counts a user set after a first visitor once", () => {
      LocalDatabase.actorKey = null;
      LocalDatabase.actorKey = "user-1";

      assert.strictEqual(LocalDatabase.actorKeyChanges, 1);
    });
  });

  describe("isFinal()", () => {
    const NOTE = "MyApp.Note";
    const TASK = "MyApp.Task";

    it("holds for no number", () => {
      assert.isTrue(LocalDatabase.isFinal(TASK, null));
    });

    it("doesn't hold with no point told", () => {
      assert.isFalse(LocalDatabase.isFinal(TASK, 5));
    });

    it("goes by the point every type has", () => {
      LocalDatabase.raiseFinal(10);

      assert.isTrue(LocalDatabase.isFinal(TASK, 10));
      assert.isTrue(LocalDatabase.isFinal(null, 10n));
      assert.isFalse(LocalDatabase.isFinal(TASK, 11));
    });

    it("goes by the point of the given type alone", () => {
      LocalDatabase.raiseTypeFinal([TASK], 10);

      assert.isTrue(LocalDatabase.isFinal(TASK, 10));
      assert.isFalse(LocalDatabase.isFinal(NOTE, 10));
      assert.isFalse(LocalDatabase.isFinal(null, 10));
    });
  });

  describe("reset()", () => {
    it("leaves the pending writes alone, which are not the server's to take away", () => {
      LocalDatabase.putRow("MyApp.Task", {id: "t1", title: "Draft copy"});
      pendingDelete("MyApp.Task", "t1");

      LocalDatabase.reset();

      assert.isTrue(Overlay.names("MyApp.Task", "t1"));
    });
  });

  describe("addFact()", () => {
    it("records a pair", () => {
      LocalDatabase.addFact("MyApp.Project", "tasks", "p1", "t1");

      assert.deepEqual(
        LocalDatabase.getTargetIds("MyApp.Project", "tasks", "p1"),
        new Set(["t1"]),
      );
    });

    it("records a repeated pair once", () => {
      LocalDatabase.addFact("MyApp.Project", "tasks", "p1", "t1");
      LocalDatabase.addFact("MyApp.Project", "tasks", "p1", "t1");

      assert.deepEqual(
        LocalDatabase.getTargetIds("MyApp.Project", "tasks", "p1"),
        new Set(["t1"]),
      );
    });
  });

  describe("the inverse sets reversing a to-many", () => {
    const POST = "MyApp.Post";
    const TAG = "MyApp.Tag";

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [POST]: {
            attributes: {id: "id"},
            relationships: {tags: {toMany: true, type: TAG}},
            serverOnly: [],
          },
          [TAG]: {
            attributes: {id: "id"},
            inverses: {
              posts: {
                forward: "tags",
                reference: false,
                sort: [],
                toMany: true,
                type: POST,
              },
            },
            relationships: {},
            serverOnly: [],
          },
        },
      };

      Model.reset();

      LocalDatabase.putRow(TAG, {id: "g1"});
      LocalDatabase.replaceFacts(TAG, "posts", "g1", ["p1"]);
      LocalDatabase.noteLogSeq(TAG, "g1", 5);
    });

    afterEach(() => {
      globalThis.Hologram.sync = originalSync;
      Model.reset();
    });

    const posts = (id) =>
      Array.from(LocalDatabase.baseTargetIds(TAG, "posts", id));

    it("gain the source of a pair filed", () => {
      LocalDatabase.addFact(POST, "tags", "p2", "g1");

      assert.deepStrictEqual(posts("g1"), ["p1", "p2"]);
      assert.isNull(LocalDatabase.logSeq(TAG, "g1"));
    });

    it("lose the source of a pair taken out", () => {
      LocalDatabase.deleteFact(POST, "tags", "p1", "g1");

      assert.deepStrictEqual(posts("g1"), []);
      assert.isNull(LocalDatabase.logSeq(TAG, "g1"));
    });

    it("keep the log seq when nothing in them changes", () => {
      LocalDatabase.addFact(POST, "tags", "p1", "g1");
      LocalDatabase.deleteFact(POST, "tags", "p2", "g1");

      assert.equal(LocalDatabase.logSeq(TAG, "g1"), 5);
    });

    it("are named once by takeMovedInverseKeys() when they change", () => {
      LocalDatabase.addFact(POST, "tags", "p1", "g1");
      assert.deepStrictEqual(LocalDatabase.takeMovedInverseKeys(), []);

      LocalDatabase.addFact(POST, "tags", "p2", "g1");
      LocalDatabase.deleteFact(POST, "tags", "p1", "g1");

      assert.deepStrictEqual(LocalDatabase.takeMovedInverseKeys(), [
        `${TAG} g1`,
      ]);

      assert.deepStrictEqual(LocalDatabase.takeMovedInverseKeys(), []);
    });

    it("are named by takeMovedInverseKeys() when a pair told again was moved by an answer", () => {
      LocalDatabase.markAnswered(TAG, "g1");
      LocalDatabase.addFact(POST, "tags", "p1", "g1");

      assert.deepStrictEqual(LocalDatabase.takeMovedInverseKeys(), [
        `${TAG} g1`,
      ]);

      LocalDatabase.deleteFact(POST, "tags", "p2", "g1");

      assert.deepStrictEqual(LocalDatabase.takeMovedInverseKeys(), [
        `${TAG} g1`,
      ]);
    });

    it("aren't named by takeMovedInverseKeys() after discardUnstored()", () => {
      LocalDatabase.addFact(POST, "tags", "p2", "g1");
      LocalDatabase.discardUnstored();

      assert.deepStrictEqual(LocalDatabase.takeMovedInverseKeys(), []);
    });

    it("aren't named by takeMovedInverseKeys() once their row is gone", () => {
      LocalDatabase.addFact(POST, "tags", "p2", "g1");
      LocalDatabase.deleteRow(TAG, "g1");

      assert.deepStrictEqual(LocalDatabase.takeMovedInverseKeys(), []);
    });

    it("aren't named by takeMovedInverseKeys() after a reset", () => {
      LocalDatabase.addFact(POST, "tags", "p2", "g1");
      LocalDatabase.reset();
      LocalDatabase.putRow(TAG, {id: "g1"});

      assert.deepStrictEqual(LocalDatabase.takeMovedInverseKeys(), []);
    });

    it("aren't started by a pair the stream didn't tell", () => {
      globalThis.Hologram.sync.lazyTypes = [POST];
      LocalDatabase.putRow(TAG, {id: "g2"});

      LocalDatabase.addFact(POST, "tags", "p1", "g2");

      assert.isFalse(LocalDatabase.hasFacts(TAG, "posts", "g2"));
    });

    it("move with a set replaced only when asked to", () => {
      LocalDatabase.replaceFacts(POST, "tags", "p2", ["g1"]);
      assert.deepStrictEqual(posts("g1"), ["p1"]);

      LocalDatabase.replaceFacts(POST, "tags", "p3", ["g1"], {
        movesInverses: true,
      });

      assert.deepStrictEqual(posts("g1"), ["p1", "p3"]);
    });

    describe("not stated by a record", () => {
      const tag = (facts) => ({facts, id: "g2", row: {id: "g2"}, type: TAG});

      const post = (id, tags) => ({facts: {tags}, id, row: {id}, type: POST});

      it("are worked out by restore(), whichever record comes first", () => {
        LocalDatabase.restore([
          post("p1", ["g2"]),
          tag({articles: ["p1", "p2"]}),
          post("p2", ["g2"]),
        ]);

        assert.deepStrictEqual(posts("g2"), ["p1", "p2"]);
      });

      describe("for a row a page carried", () => {
        const restore = (cursor, records = [post("p2", ["g1"])]) =>
          LocalDatabase.restore(
            [{facts: {}, id: "g1", row: {id: "g1"}, type: TAG}, ...records],
            null,
            cursor,
            true,
            "digest-1",
          );

        beforeEach(() => {
          LocalDatabase.markCarried(TAG, "g1");
          LocalDatabase.noteCarriedPoint("100", "digest-1");
        });

        it("are left by restore() as the page filed them when the page is newer", () => {
          restore("90.1");
          LocalDatabase.markAllSynced();

          assert.deepStrictEqual(posts("g1"), ["p1"]);
        });

        it("lose a wrong member at the marker when the store is newer", () => {
          restore("110.1");
          assert.deepStrictEqual(posts("g1"), ["p1"]);

          LocalDatabase.markAllSynced();
          assert.deepStrictEqual(posts("g1"), ["p2"]);
        });

        it("are worked out by restore() at once when the store is newer and the source type is synced", () => {
          LocalDatabase.markTypesSynced([POST]);
          restore("110.1");

          assert.deepStrictEqual(posts("g1"), ["p2"]);
        });

        it("lose a wrong member at the marker when the store names no place", () => {
          restore(null);
          assert.deepStrictEqual(posts("g1"), ["p1"]);

          LocalDatabase.markAllSynced();
          assert.deepStrictEqual(posts("g1"), ["p2"]);
        });

        it("are left out of the row's record until the marker", () => {
          restore("110.1");
          const facts = () => LocalDatabase.records([`${TAG} g1`])[0].facts;

          assert.deepStrictEqual(facts(), {});

          LocalDatabase.markAllSynced();
          assert.deepStrictEqual(facts(), {posts: ["p2"]});
        });

        it("are left by restore() as the page filed them for a lazy source type", () => {
          globalThis.Hologram.sync.lazyTypes = [POST];
          restore("110.1");
          LocalDatabase.markAllSynced();

          assert.deepStrictEqual(posts("g1"), ["p1"]);
        });

        // A deploy started to sync the source type after the store was written.
        it("stay until the marker when the store lacks the source rows", () => {
          LocalDatabase.deleteRow(POST, "p1");
          restore("110.1", []);
          assert.deepStrictEqual(posts("g1"), ["p1"]);

          LocalDatabase.putRow(POST, {id: "p1"});
          LocalDatabase.replaceFacts(POST, "tags", "p1", ["g1"]);
          LocalDatabase.markAllSynced();
          assert.deepStrictEqual(posts("g1"), ["p1"]);
        });

        // A catch-up puts a source without its pairs to the rows of a lazy type, and the session tells
        // them after the marker, once it confirms the lazy row.
        it("stay until the marker when a source is stored without its pair to a lazy row, and come back with the pair", () => {
          globalThis.Hologram.sync.lazyTypes = [TAG];
          restore("110.1", [post("p1", [])]);
          assert.deepStrictEqual(posts("g1"), ["p1"]);

          LocalDatabase.markAllSynced();
          assert.deepStrictEqual(posts("g1"), []);

          LocalDatabase.addFact(POST, "tags", "p1", "g1");
          assert.deepStrictEqual(posts("g1"), ["p1"]);
        });
      });

      it("are left by restore() as the record states them", () => {
        LocalDatabase.restore([tag({posts: ["p1"]}), post("p2", ["g2"])]);

        assert.deepStrictEqual(posts("g2"), ["p1"]);
      });

      it("are filed empty for a source type that isn't lazy alone", () => {
        LocalDatabase.restore([tag({})]);
        assert.isTrue(LocalDatabase.hasFacts(TAG, "posts", "g2"));

        LocalDatabase.reset();
        globalThis.Hologram.sync.lazyTypes = [POST];
        LocalDatabase.restore([tag({})]);
        assert.isFalse(LocalDatabase.hasFacts(TAG, "posts", "g2"));
      });

      it("are worked out by restore() for a lazy source type", () => {
        globalThis.Hologram.sync.lazyTypes = [POST];
        LocalDatabase.restore([tag({}), post("p1", ["g2"])]);

        assert.deepStrictEqual(posts("g2"), ["p1"]);
      });

      it("are left unfiled by restore() for a source type that isn't served", () => {
        globalThis.Hologram.sync.syncedTypes = [TAG];
        LocalDatabase.restore([tag({}), post("p1", ["g2"])]);

        assert.isFalse(LocalDatabase.hasFacts(TAG, "posts", "g2"));
      });
    });

    describe("worked out at the marker", () => {
      const wait = () =>
        LocalDatabase.workOutPutInverses({[TAG]: [{id: "g1"}]});

      it("move changes() when they gain a member", () => {
        for (const id of ["p1", "p2"]) {
          LocalDatabase.putRow(POST, {id});
          LocalDatabase.replaceFacts(POST, "tags", id, ["g1"]);
        }

        wait();
        const before = LocalDatabase.changes();
        LocalDatabase.markAllSynced();

        assert.deepStrictEqual(posts("g1"), ["p1", "p2"]);
        assert.notEqual(LocalDatabase.changes(), before);
      });

      it("move changes() when they lose a member", () => {
        wait();
        const before = LocalDatabase.changes();
        LocalDatabase.markAllSynced();

        assert.deepStrictEqual(posts("g1"), []);
        assert.notEqual(LocalDatabase.changes(), before);
      });

      // The row is stored with the set worked out, so the stored one has no other member by then.
      it("drop the members only the stored set had", () => {
        LocalDatabase.noteCarriedPoint("100", "digest-1");

        LocalDatabase.restore(
          [{facts: {posts: ["p9"]}, id: "g1", row: {id: "g1"}, type: TAG}],
          null,
          "90.1",
          true,
          "digest-1",
        );

        assert.include(LocalDatabase.heldOrNamedIds(POST), "p9");

        wait();
        LocalDatabase.markAllSynced();

        assert.notInclude(LocalDatabase.heldOrNamedIds(POST), "p9");
      });
    });

    it("are worked out for every held row by workOutAddedInverses()", () => {
      LocalDatabase.putRow(TAG, {id: "g2"});
      LocalDatabase.putRow(POST, {id: "p2"});
      LocalDatabase.replaceFacts(POST, "tags", "p2", ["g1", "g2"]);

      LocalDatabase.workOutAddedInverses([{name: "posts", type: TAG}]);

      assert.deepStrictEqual(posts("g1"), ["p2"]);
      assert.deepStrictEqual(posts("g2"), ["p2"]);
    });

    it("are left alone by a restored row", () => {
      LocalDatabase.restore([
        {facts: {tags: ["g1"]}, id: "p2", row: {id: "p2"}, type: POST},
      ]);

      assert.deepStrictEqual(posts("g1"), ["p1"]);
      assert.equal(LocalDatabase.logSeq(TAG, "g1"), 5);
    });
  });

  describe("carryCounts()", () => {
    const NOTE = "MyApp.Note";
    const TASK = "MyApp.Task";

    it("files the counts with their types", () => {
      LocalDatabase.carryCounts({"a/count/": 3}, {"a/count/": [TASK]});

      assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 3});
      assert.deepStrictEqual(LocalDatabase.syncCountTypes, {
        "a/count/": [TASK],
      });
    });

    it("skips a count the client already counts itself", () => {
      LocalDatabase.markTypesSynced([TASK]);

      LocalDatabase.carryCounts({"a/count/": 3}, {"a/count/": [TASK]});

      assert.deepStrictEqual(LocalDatabase.syncCounts, {});
      assert.deepStrictEqual(LocalDatabase.syncCountTypes, {});
    });

    it("drops a held count whose types have since been marked", () => {
      LocalDatabase.carryCounts(
        {"a/count/": 3, "b/count/": 4},
        {"a/count/": [TASK], "b/count/": [NOTE]},
      );

      LocalDatabase.markTypesSynced([TASK]);
      LocalDatabase.carryCounts({}, {});

      assert.deepStrictEqual(LocalDatabase.syncCounts, {"b/count/": 4});
      assert.deepStrictEqual(LocalDatabase.syncCountTypes, {
        "b/count/": [NOTE],
      });
    });

    it("holds nothing once everything is marked", () => {
      LocalDatabase.carryCounts({"a/count/": 3}, {});
      LocalDatabase.markAllSynced();

      LocalDatabase.carryCounts({"b/count/": 4}, {"b/count/": [TASK]});

      assert.deepStrictEqual(LocalDatabase.syncCounts, {});
      assert.deepStrictEqual(LocalDatabase.syncCountTypes, {});
    });

    it("clears the types held under a key filed again with none", () => {
      LocalDatabase.carryCounts({"a/count/": 3}, {"a/count/": [TASK]});

      LocalDatabase.carryCounts({"a/count/": 4}, {});

      assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 4});
      assert.deepStrictEqual(LocalDatabase.syncCountTypes, {});
    });

    describe("past the limit", () => {
      const counts = (from, to) =>
        Object.fromEntries(
          Array.from({length: to - from}, (_item, index) => [
            `key/${from + index}/`,
            from + index,
          ]),
        );

      const typesOf = (carried) =>
        Object.fromEntries(Object.keys(carried).map((key) => [key, [TASK]]));

      it("drops the oldest from both maps and keeps the ones just filed", () => {
        const earlier = counts(0, 1000);
        const later = counts(1000, 1002);

        LocalDatabase.carryCounts(earlier, typesOf(earlier));
        LocalDatabase.carryCounts(later, typesOf(later));

        assert.equal(Object.keys(LocalDatabase.syncCounts).length, 1000);
        assert.equal(Object.keys(LocalDatabase.syncCountTypes).length, 1000);

        assert.notProperty(LocalDatabase.syncCounts, "key/0/");
        assert.notProperty(LocalDatabase.syncCounts, "key/1/");
        assert.notProperty(LocalDatabase.syncCountTypes, "key/0/");
        assert.notProperty(LocalDatabase.syncCountTypes, "key/1/");

        assert.equal(LocalDatabase.syncCounts["key/2/"], 2);
        assert.equal(LocalDatabase.syncCounts["key/1001/"], 1001);
      });

      it("keeps every count just filed, however many there are", () => {
        const carried = counts(0, 1001);

        LocalDatabase.carryCounts(carried, typesOf(carried));

        assert.equal(Object.keys(LocalDatabase.syncCounts).length, 1001);
      });

      it("drops the oldest once the keys hold too much text", () => {
        const longKey = (name) => `${name}/${"x".repeat(1_500_000)}`;

        for (const name of ["a", "b", "c"]) {
          LocalDatabase.carryCounts(
            {[longKey(name)]: 1},
            {[longKey(name)]: [TASK]},
          );
        }

        assert.notProperty(LocalDatabase.syncCounts, longKey("a"));
        assert.notProperty(LocalDatabase.syncCountTypes, longKey("a"));
        assert.property(LocalDatabase.syncCounts, longKey("b"));
        assert.property(LocalDatabase.syncCounts, longKey("c"));
      });

      it("keeps a count just filed whose key alone holds too much text", () => {
        const key = `a/${"x".repeat(4_000_001)}`;

        LocalDatabase.carryCounts({[key]: 1}, {[key]: [TASK]});

        assert.property(LocalDatabase.syncCounts, key);
      });

      it("counts a key filed again as the newest", () => {
        const earlier = counts(0, 1000);

        LocalDatabase.carryCounts(earlier, typesOf(earlier));
        LocalDatabase.carryCounts(
          {"key/0/": 0, "key/1000/": 1000},
          {"key/0/": [TASK], "key/1000/": [TASK]},
        );

        assert.equal(LocalDatabase.syncCounts["key/0/"], 0);
        assert.notProperty(LocalDatabase.syncCounts, "key/1/");
      });
    });
  });

  describe("lazy queries and rows", () => {
    const PROJECT = "MyApp.Project";
    const TASK = "MyApp.Task";

    let originalSync;

    beforeEach(() => {
      originalSync = globalThis.Hologram.sync;
      globalThis.Hologram.sync = {...originalSync, lazyTypes: [TASK]};
    });

    afterEach(() => {
      globalThis.Hologram.sync = originalSync;
    });

    it("forgets a query with its live count", () => {
      LocalDatabase.readyQuery("my_key", ["t1"], null);
      LocalDatabase.putLiveCount("my_key", 3);

      LocalDatabase.dropQuery("my_key");

      assert.isNull(LocalDatabase.queryState("my_key"));
      assert.isNull(LocalDatabase.liveCount("my_key"));
    });

    it("keeps the ids of a query that went stale, and no live count", () => {
      LocalDatabase.readyQuery("my_key", ["t1"], 4);
      LocalDatabase.putLiveCount("my_key", 3);

      LocalDatabase.staleQuery("my_key");

      assert.equal(LocalDatabase.queryState("my_key"), "stale");
      assert.deepStrictEqual(LocalDatabase.queryRootIds("my_key"), ["t1"]);
      assert.isNull(LocalDatabase.liveCount("my_key"));
    });

    for (const forget of ["dropQuery", "staleQuery"]) {
      it(`drops the numbers pages carried for a count, and no other's (${forget})`, () => {
        LocalDatabase.syncCounts = {
          'MyApp.Board/total/{"a":1}': 3,
          'MyApp.Board/total/{"a":2}': 4,
          'MyApp.Other/count/{"a":1}': 3,
        };

        LocalDatabase[forget]('{"a":1}');

        assert.deepStrictEqual(LocalDatabase.syncCounts, {
          'MyApp.Board/total/{"a":2}': 4,
        });
      });
    }

    it("drops the live count of a query a page carries again", () => {
      LocalDatabase.putLiveCount("my_key", 3);

      LocalDatabase.carryQueries({my_key: null});

      assert.isNull(LocalDatabase.liveCount("my_key"));
    });

    it("drops the live counts on a reset", () => {
      LocalDatabase.putLiveCount("my_key", 3);

      LocalDatabase.reset();

      assert.isNull(LocalDatabase.liveCount("my_key"));
    });

    it("answers the rows of lazy types, and the carried ones of them", () => {
      LocalDatabase.putRow(PROJECT, {id: "p1"});
      LocalDatabase.markCarried(PROJECT, "p1");
      LocalDatabase.putRow(TASK, {id: "t1"});
      LocalDatabase.putRow(TASK, {id: "t2"});
      LocalDatabase.markCarried(TASK, "t2");
      LocalDatabase.markCarried(TASK, "t3");

      assert.deepStrictEqual(LocalDatabase.lazyRows(), [
        [TASK, "t1"],
        [TASK, "t2"],
      ]);
      assert.deepStrictEqual(LocalDatabase.carriedLazyRows(), [[TASK, "t2"]]);
    });

    describe("presentedSeq()", () => {
      const put = (row) =>
        LocalDatabase.putRow(TASK, LocalDatabase.holdNumbers(TASK, row));

      const seq = () => LocalDatabase.presentedSeq(TASK, "t1");

      it("is the row's updated number", () => {
        put({id: "t1", server_created_seq: 3, server_updated_seq: 5});

        assert.strictEqual(seq(), "5");
      });

      it("is the created number of a row never updated", () => {
        put({id: "t1", server_created_seq: 3, server_updated_seq: null});

        assert.strictEqual(seq(), "3");
      });

      it("is the number waiting beside the row, when it has one", () => {
        LocalDatabase.raiseFinal(4);

        put({id: "t1", server_created_seq: 3, server_updated_seq: 4});
        put({id: "t1", server_created_seq: 3, server_updated_seq: 9});

        assert.strictEqual(seq(), "9");
      });

      it("is the number a page showed, when it is above the final point", () => {
        LocalDatabase.raiseFinal(4);

        const row = {id: "t1", server_created_seq: 3, server_updated_seq: 9};
        LocalDatabase.putRow(TASK, LocalDatabase.carryNumbers(TASK, row));

        assert.strictEqual(seq(), "9");
      });

      it("keeps the digits of a number past 2^53", () => {
        LocalDatabase.putRow(TASK, {
          id: "t1",
          server_updated_seq: "9007199254740993",
        });

        assert.strictEqual(seq(), "9007199254740993");
      });

      it("is null for a row with no number, or none held", () => {
        LocalDatabase.putRow(TASK, {id: "t1", server_created_seq: null});

        assert.isNull(seq());
        assert.isNull(LocalDatabase.presentedSeq(TASK, "t2"));
      });

      it("is null for a row kept from before a refill, until the stream vouches for it", () => {
        LocalDatabase.putRow(TASK, {id: "t1", server_updated_seq: 5});

        LocalDatabase.beginRefill();
        assert.isNull(seq());

        LocalDatabase.unmarkCarried(TASK, "t1");
        assert.strictEqual(seq(), "5");
      });

      it("is null for a row another tab kept from before a refill", () => {
        LocalDatabase.putRow(TASK, {id: "t1", server_updated_seq: 5});
        assert.isFalse(LocalDatabase.isRefilled(TASK, "t1"));

        LocalDatabase.markRefilled(TASK, "t1");

        assert.isTrue(LocalDatabase.isRefilled(TASK, "t1"));
        assert.isNull(seq());
      });
    });

    it("marks the carried rows of lazy types refilled", () => {
      LocalDatabase.putRow(PROJECT, {id: "p1"});
      LocalDatabase.markCarried(PROJECT, "p1");
      LocalDatabase.putRow(TASK, {id: "t1"});
      LocalDatabase.putRow(TASK, {id: "t2"});
      LocalDatabase.markCarried(TASK, "t2");

      LocalDatabase.markCarriedRefilled();

      assert.isFalse(LocalDatabase.isRefilled(PROJECT, "p1"));
      assert.isFalse(LocalDatabase.isRefilled(TASK, "t1"));
      assert.isTrue(LocalDatabase.isRefilled(TASK, "t2"));
    });

    // The fill never sends a lazy type, so only the session takes such a row away.
    describe("restored over the rows of a page rendered before a rebuild", () => {
      const restoreStore = (rebuildSeq, leadsFromStore = true) =>
        LocalDatabase.restore(
          [
            {
              facts: {},
              id: "t_stored",
              row: {id: "t_stored", server_updated_seq: 4},
              type: TASK,
            },
          ],
          null,
          `${place("12")}${rebuildSeq}`,
          leadsFromStore,
          "digest-1",
        );

      const refilled = () =>
        [
          [PROJECT, "p1"],
          [TASK, "t_page"],
          [TASK, "t_stored"],
        ]
          .filter(([type, id]) => LocalDatabase.isRefilled(type, id))
          .map(([_type, id]) => id);

      beforeEach(() => {
        for (const [type, id] of [
          [PROJECT, "p1"],
          [TASK, "t_page"],
          [TASK, "t_stored"],
        ]) {
          LocalDatabase.putRow(type, {id, server_updated_seq: 5});
          LocalDatabase.markCarried(type, id);
        }
      });

      for (const [tab, leads] of [
        ["leads", true],
        ["follows", false],
      ]) {
        it(`presents with no number the lazy rows only the page had, in a tab that ${tab}`, () => {
          LocalDatabase.noteCarriedPoint("100", "digest-1", 1);
          restoreStore(".2", leads);

          assert.deepStrictEqual(refilled(), ["t_page"]);
          assert.isNull(LocalDatabase.presentedSeq(TASK, "t_page"));
          assert.equal(LocalDatabase.presentedSeq(TASK, "t_stored"), "4");
        });

        for (const [title, pageSeq, storeSeq] of [
          ["the same", 2, ".2"],
          ["an earlier", 3, ".2"],
          ["no", 0, ""],
        ]) {
          it(`presents the number of each for a store of ${title} rebuild, in a tab that ${tab}`, () => {
            LocalDatabase.noteCarriedPoint("100", "digest-1", pageSeq);
            restoreStore(storeSeq, leads);

            assert.deepStrictEqual(refilled(), []);
            assert.equal(LocalDatabase.presentedSeq(TASK, "t_page"), "5");
          });
        }
      }

      it("reads an unknown point as of any rebuild", () => {
        LocalDatabase.noteCarriedPoint(null, null);
        restoreStore(".2");

        assert.deepStrictEqual(refilled(), ["t_page"]);
      });

      it("isn't vouched for by a page noted before one of an unknown point", () => {
        LocalDatabase.noteCarriedPoint("100", "digest-1", 2);
        LocalDatabase.noteCarriedPoint(null, null);
        restoreStore(".2");

        assert.deepStrictEqual(refilled(), ["t_page"]);
      });

      it("marks nothing for an unknown point and a store of no rebuild", () => {
        LocalDatabase.noteCarriedPoint(null, null);
        restoreStore("");

        assert.deepStrictEqual(refilled(), []);
      });
    });
  });

  const VALUES = {"MyApp.Room": {r1: {post_count: 3}}};

  describe("carryQueries()", () => {
    it("marks each of the given lazy queries carried", () => {
      LocalDatabase.carryQueries({'{"a":1}': [], '{"b":2}': []});

      assert.equal(LocalDatabase.queryState('{"a":1}'), "carried");
      assert.equal(LocalDatabase.queryState('{"b":2}'), "carried");
    });

    it("keeps the queries an earlier page carried", () => {
      LocalDatabase.carryQueries({'{"a":1}': []});
      LocalDatabase.carryQueries({'{"b":2}': []});

      assert.equal(LocalDatabase.queryState('{"a":1}'), "carried");
      assert.equal(LocalDatabase.queryState('{"b":2}'), "carried");
    });

    it("keeps the values stated for each query, none for one with no entry", () => {
      LocalDatabase.readyQuery("b", ["r1"], null, VALUES);

      LocalDatabase.carryQueries({a: ["r1"], b: ["r1"]}, null, {a: VALUES});

      assert.deepStrictEqual(LocalDatabase.queryValues("a"), VALUES);
      assert.deepStrictEqual(LocalDatabase.queryValues("b"), {});
    });
  });

  describe("keepAnswer() and keptAnswer()", () => {
    it("answers null for a slot with no answer kept", () => {
      assert.isNull(LocalDatabase.keptAnswer("my_slot"));
    });

    it("keeps each slot's latest answer", () => {
      LocalDatabase.keepAnswer("my_slot", {count: 1, key: "a"});
      LocalDatabase.keepAnswer("other_slot", {count: 2, key: "b"});
      LocalDatabase.keepAnswer("my_slot", {count: 3, key: "c"});

      assert.deepStrictEqual(LocalDatabase.keptAnswer("my_slot"), {
        count: 3,
        key: "c",
      });
    });
  });

  describe("dropAnswer()", () => {
    it("drops the answer of the given slot only", () => {
      LocalDatabase.keepAnswer("my_slot", {count: 1, key: "a"});
      LocalDatabase.keepAnswer("other_slot", {count: 2, key: "b"});

      LocalDatabase.dropAnswer("my_slot");

      assert.isNull(LocalDatabase.keptAnswer("my_slot"));
      assert.isNotNull(LocalDatabase.keptAnswer("other_slot"));
    });
  });

  describe("keepAnswersOf()", () => {
    it("drops the answers of every slot but the given ones", () => {
      LocalDatabase.keepAnswer("my_slot", {count: 1, key: "a"});
      LocalDatabase.keepAnswer("other_slot", {count: 2, key: "b"});

      LocalDatabase.keepAnswersOf(new Set(["other_slot"]));

      assert.isNull(LocalDatabase.keptAnswer("my_slot"));
      assert.isNotNull(LocalDatabase.keptAnswer("other_slot"));
    });
  });

  describe("dropAnswers()", () => {
    it("drops the answers of every slot", () => {
      LocalDatabase.keepAnswer("my_slot", {count: 1, key: "a"});

      LocalDatabase.dropAnswers();

      assert.isNull(LocalDatabase.keptAnswer("my_slot"));
    });

    it("drops the answers of a page being restored", () => {
      LocalDatabase.restoreAnswers([["my_slot", {count: 1, key: "a"}]]);

      LocalDatabase.dropAnswers();

      assert.deepStrictEqual(LocalDatabase.answerEntries(), []);

      LocalDatabase.mountAnswers();

      assert.isNull(LocalDatabase.keptAnswer("my_slot"));
    });
  });

  describe("answerEntries()", () => {
    it("gives each slot with its answer", () => {
      const rows = {key: "b", rootIds: ["t1"], term: {entity: "MyApp.Task"}};

      LocalDatabase.keepAnswer("my_slot", {count: 1, key: "a"});
      LocalDatabase.keepAnswer("other_slot", rows);

      assert.deepStrictEqual(LocalDatabase.answerEntries(), [
        ["my_slot", {count: 1, key: "a"}],
        ["other_slot", rows],
      ]);
    });

    it("gives the answers of a page being restored instead", () => {
      const entries = [["other_slot", {count: 2, key: "b"}]];

      LocalDatabase.keepAnswer("my_slot", {count: 1, key: "a"});
      LocalDatabase.restoreAnswers(entries);

      assert.deepStrictEqual(LocalDatabase.answerEntries(), entries);
    });

    it("leaves out an answer too long for a snapshot and gives the ones after it that fit", () => {
      const ids = (length) =>
        Array.from({length}, (_id, index) => String(index).padStart(22, "0"));

      const long = {key: "a", rootIds: ids(20_000), term: {}};
      const short = {key: "b", rootIds: ids(2), term: {}};

      LocalDatabase.keepAnswer("my_slot", long);
      LocalDatabase.keepAnswer("other_slot", short);

      assert.deepStrictEqual(LocalDatabase.answerEntries(), [
        ["other_slot", short],
      ]);
    });

    it("leaves out an answer whose values are too long for a snapshot", () => {
      const counts = Object.fromEntries(
        Array.from({length: 20_000}, (_count, index) => [
          `r${index}`,
          {post_count: index},
        ]),
      );

      const long = {
        key: "a",
        rootIds: ["r1"],
        term: {},
        values: {"MyApp.Room": counts},
      };

      const short = {key: "b", rootIds: ["r1"], term: {}, values: VALUES};

      LocalDatabase.keepAnswer("my_slot", long);
      LocalDatabase.keepAnswer("other_slot", short);

      assert.deepStrictEqual(LocalDatabase.answerEntries(), [
        ["other_slot", short],
      ]);
    });

    it("leaves out an answer whose key is too long beside the ones before it", () => {
      const first = {count: 1, key: "x".repeat(100_000)};
      const second = {count: 2, key: "y".repeat(100_000)};

      LocalDatabase.keepAnswer("my_slot", first);
      LocalDatabase.keepAnswer("other_slot", second);

      assert.deepStrictEqual(LocalDatabase.answerEntries(), [
        ["my_slot", first],
      ]);
    });
  });

  describe("restoreAnswers() and mountAnswers()", () => {
    it("leave the answers kept until the mount", () => {
      LocalDatabase.keepAnswer("my_slot", {count: 1, key: "a"});

      LocalDatabase.restoreAnswers([["other_slot", {count: 2, key: "b"}]]);

      assert.deepStrictEqual(LocalDatabase.keptAnswer("my_slot"), {
        count: 1,
        key: "a",
      });

      assert.isNull(LocalDatabase.keptAnswer("other_slot"));
    });

    it("replace the answers kept at the mount", () => {
      LocalDatabase.keepAnswer("my_slot", {count: 1, key: "a"});

      LocalDatabase.restoreAnswers([["other_slot", {count: 2, key: "b"}]]);
      LocalDatabase.mountAnswers();

      assert.isNull(LocalDatabase.keptAnswer("my_slot"));

      assert.deepStrictEqual(LocalDatabase.keptAnswer("other_slot"), {
        count: 2,
        key: "b",
      });
    });

    it("keep the answers of the page mounted after it", () => {
      LocalDatabase.restoreAnswers([["my_slot", {count: 1, key: "a"}]]);
      LocalDatabase.mountAnswers();
      LocalDatabase.keepAnswer("my_slot", {count: 2, key: "b"});

      assert.deepStrictEqual(LocalDatabase.answerEntries(), [
        ["my_slot", {count: 2, key: "b"}],
      ]);
    });

    it("drop the answers kept at a mount nothing was restored for", () => {
      LocalDatabase.keepAnswer("my_slot", {count: 1, key: "a"});

      LocalDatabase.mountAnswers();

      assert.isNull(LocalDatabase.keptAnswer("my_slot"));
    });
  });

  describe("queryOwnIds()", () => {
    const KEY = "my_key";

    const pending = (seq = null) => {
      const batch = new Batch("cid");

      batch.append({
        entity_id: "t1",
        entity_type: "MyApp.Task",
        op: "delete",
        stamp: 1,
      });
      batch.seq = seq;
      Overlay.push(batch);

      return batch;
    };

    const ownIds = () => [...LocalDatabase.queryOwnIds(KEY)];

    const own = (ids, batch) => new Map(ids.map((id) => [id, [batch]]));

    beforeEach(() => {
      LocalDatabase.readyQuery(KEY, ["t1"], null);
    });

    it("answers none for a query this tab knows nothing of", () => {
      assert.equal(LocalDatabase.queryOwnIds("other_key").size, 0);
    });

    it("answers the ids a pending batch changed", () => {
      LocalDatabase.noteOwnRows(KEY, own(["t1", "t2"], pending()));

      assert.deepStrictEqual(ownIds(), ["t1", "t2"]);
    });

    it("answers the ids a confirmed batch changed", () => {
      const batch = pending(4);
      LocalDatabase.noteOwnRows(KEY, own(["t1"], batch));

      Overlay.promote(batch, {}, {});

      assert.deepStrictEqual(ownIds(), ["t1"]);
    });

    it("answers no ids a batch let go of unconfirmed changed", () => {
      const batch = pending(4);
      LocalDatabase.noteOwnRows(KEY, own(["t1"], batch));

      Overlay.remove(batch);

      assert.deepStrictEqual(ownIds(), []);
    });

    it("answers an id while one of the batches that changed it stands", () => {
      const refused = pending(5);
      LocalDatabase.noteOwnRows(KEY, own(["t1"], pending(4)));
      LocalDatabase.noteOwnRows(KEY, own(["t1"], refused));

      Overlay.remove(refused);

      assert.deepStrictEqual(ownIds(), ["t1"]);
    });

    it("answers an id while the newer of the batches that changed it stands", () => {
      const first = pending(4);
      const second = pending(5);
      LocalDatabase.noteOwnRows(KEY, own(["t1"], first));
      LocalDatabase.noteOwnRows(KEY, own(["t1"], second));

      Overlay.remove(first);
      assert.deepStrictEqual(ownIds(), ["t1"]);

      Overlay.remove(second);
      assert.deepStrictEqual(ownIds(), []);
    });

    it("answers no ids the query was read with the batch of", () => {
      LocalDatabase.noteOwnRows(KEY, own(["t1"], pending(4)));

      LocalDatabase.readyQuery(KEY, ["t1"], 4);

      assert.deepStrictEqual(ownIds(), []);
    });

    it("keeps the ids of a batch numbered above the one the query was read with", () => {
      LocalDatabase.noteOwnRows(KEY, own(["t1"], pending(5)));

      LocalDatabase.readyQuery(KEY, ["t1"], 4);

      assert.deepStrictEqual(ownIds(), ["t1"]);
    });

    it("keeps the ids of a batch not numbered yet", () => {
      LocalDatabase.noteOwnRows(KEY, own(["t1"], pending()));

      LocalDatabase.readyQuery(KEY, ["t1"], 4);

      assert.deepStrictEqual(ownIds(), ["t1"]);
    });

    it("keeps the ids when the query is carried again", () => {
      LocalDatabase.noteOwnRows(KEY, own(["t1"], pending()));

      LocalDatabase.carryQueries({[KEY]: ["t1"]});

      assert.deepStrictEqual(ownIds(), ["t1"]);
    });
  });

  describe("queryOwnBatches()", () => {
    const KEY = "my_key";

    const pending = () => {
      const batch = new Batch("cid");

      batch.append({
        entity_id: "t1",
        entity_type: "MyApp.Task",
        op: "delete",
        stamp: 1,
      });
      Overlay.push(batch);

      return batch;
    };

    beforeEach(() => {
      LocalDatabase.readyQuery(KEY, ["t1"], null);
    });

    it("answers none for a query this tab knows nothing of", () => {
      assert.deepStrictEqual(LocalDatabase.queryOwnBatches("other_key"), []);
    });

    it("answers each batch the rows were told with, and one that changed no row", () => {
      const first = pending();
      const second = pending();

      LocalDatabase.noteOwnRows(KEY, new Map([["t1", [second]]]), [first]);
      LocalDatabase.noteOwnRows(KEY, new Map(), [first, second]);

      const batches = LocalDatabase.queryOwnBatches(KEY);

      assert.lengthOf(batches, 2);
      assert.strictEqual(batches[0], first);
      assert.strictEqual(batches[1], second);
    });

    it("keeps a confirmed batch and leaves out one let go of unconfirmed", () => {
      const confirmed = pending();
      const refused = pending();

      LocalDatabase.noteOwnRows(KEY, new Map(), [confirmed, refused]);

      Overlay.promote(confirmed, {}, {});
      Overlay.remove(refused);

      const batches = LocalDatabase.queryOwnBatches(KEY);

      assert.lengthOf(batches, 1);
      assert.strictEqual(batches[0], confirmed);
    });

    it("keeps only the batches the query wasn't read with", () => {
      const read = pending();
      read.seq = 4;

      const unread = pending();
      unread.seq = 5;

      LocalDatabase.noteOwnRows(KEY, new Map(), [read, unread]);
      LocalDatabase.readyQuery(KEY, ["t1"], 4);

      const batches = LocalDatabase.queryOwnBatches(KEY);

      assert.lengthOf(batches, 1);
      assert.strictEqual(batches[0], unread);
    });

    it("keeps the batches when the query is carried again", () => {
      const batch = pending();
      LocalDatabase.noteOwnRows(KEY, new Map(), [batch]);

      LocalDatabase.carryQueries({[KEY]: ["t1"]});

      const batches = LocalDatabase.queryOwnBatches(KEY);

      assert.lengthOf(batches, 1);
      assert.strictEqual(batches[0], batch);
    });
  });

  describe("wasTypeSynced()", () => {
    afterEach(() => {
      delete globalThis.Hologram.sync;
      LocalDatabase.reset();
    });

    it("is false for a type not marked", () => {
      LocalDatabase.markTypesSynced(["MyApp.Note"]);

      assert.isFalse(LocalDatabase.wasTypeSynced("MyApp.Task"));
    });

    it("is true for a type marked before a refill", () => {
      LocalDatabase.markTypesSynced(["MyApp.Task"]);
      LocalDatabase.beginRefill();

      assert.isTrue(LocalDatabase.wasTypeSynced("MyApp.Task"));
      assert.isFalse(LocalDatabase.isTypeSynced("MyApp.Task"));
    });

    it("is true for every type once all are marked", () => {
      LocalDatabase.markAllSynced();

      assert.isTrue(LocalDatabase.wasTypeSynced("MyApp.Task"));
    });

    it("is false for a lazy type", () => {
      globalThis.Hologram.sync = {lazyTypes: ["MyApp.Task"], model: {}};
      LocalDatabase.markAllSynced();

      assert.isFalse(LocalDatabase.wasTypeSynced("MyApp.Task"));
    });
  });

  describe("readyQuery()", () => {
    it("marks the query ready with the ids answering it, over the ones it was carried with", () => {
      LocalDatabase.carryQueries({my_key: ["r1"]});

      LocalDatabase.readyQuery("my_key", ["r2", "r1"], 3);

      assert.equal(LocalDatabase.queryState("my_key"), "ready");
      assert.deepStrictEqual(LocalDatabase.queryRootIds("my_key"), [
        "r2",
        "r1",
      ]);
    });

    it("keeps the values stated with the answer, over the ones it was carried with", () => {
      LocalDatabase.carryQueries({my_key: ["r1"]}, null, {my_key: VALUES});

      const values = {"MyApp.Room": {r1: {post_count: 4}}};
      LocalDatabase.readyQuery("my_key", ["r1"], null, values);

      assert.deepStrictEqual(LocalDatabase.queryValues("my_key"), values);
    });

    it("clears the values kept when the answer comes with none", () => {
      LocalDatabase.readyQuery("my_key", ["r1"], null, VALUES);
      LocalDatabase.readyQuery("my_key", ["r1"], null);

      assert.deepStrictEqual(LocalDatabase.queryValues("my_key"), {});
    });
  });

  describe("queryValues()", () => {
    it("still answers the values of a stale query", () => {
      LocalDatabase.readyQuery("my_key", ["r1"], null, VALUES);
      LocalDatabase.staleQuery("my_key");

      assert.deepStrictEqual(LocalDatabase.queryValues("my_key"), VALUES);
    });

    it("answers none for a query this tab knows nothing of", () => {
      assert.deepStrictEqual(LocalDatabase.queryValues("my_key"), {});
    });
  });

  describe("isQueryAnswered()", () => {
    it("is true for a carried query and a ready one", () => {
      LocalDatabase.carryQueries({a: ["t1"]});
      LocalDatabase.readyQuery("b", [], null);

      assert.isTrue(LocalDatabase.isQueryAnswered("a"));
      assert.isTrue(LocalDatabase.isQueryAnswered("b"));
    });

    it("is false for a stale query and an unknown one", () => {
      LocalDatabase.readyQuery("a", [], null);
      LocalDatabase.staleQuery("a");

      assert.isFalse(LocalDatabase.isQueryAnswered("a"));
      assert.isFalse(LocalDatabase.isQueryAnswered("b"));
    });
  });

  describe("ownBasis()", () => {
    it("gives what was noted for the query's answer", () => {
      LocalDatabase.readyQuery("a", [], null);
      LocalDatabase.noteOwnBasis("a", [1]);

      assert.deepStrictEqual(LocalDatabase.ownBasis("a"), [1]);
    });

    it("is null once another answer comes, and for a query with none noted", () => {
      LocalDatabase.readyQuery("a", [], null);
      LocalDatabase.noteOwnBasis("a", [1]);
      LocalDatabase.readyQuery("a", [], null);

      assert.isNull(LocalDatabase.ownBasis("a"));
      assert.isNull(LocalDatabase.ownBasis("b"));
    });
  });

  describe("changes()", () => {
    const TYPE = "MyApp.Thing";

    beforeEach(() => {
      LocalDatabase.putRow(TYPE, {id: "x"});
      LocalDatabase.addFact(TYPE, "r", "x", "y");
    });

    for (const [what, change, isDone] of [
      [
        "a row is filed",
        () => LocalDatabase.putRow(TYPE, {id: "z"}),
        () => LocalDatabase.baseRow(TYPE, "z") !== null,
      ],
      [
        "a row goes",
        () => LocalDatabase.deleteRow(TYPE, "x"),
        () => LocalDatabase.baseRow(TYPE, "x") === null,
      ],
      [
        "a pair is filed",
        () => LocalDatabase.addFact(TYPE, "r", "x", "z"),
        () => LocalDatabase.baseTargetIds(TYPE, "r", "x").has("z"),
      ],
      [
        "a pair goes",
        () => LocalDatabase.deleteFact(TYPE, "r", "x", "y"),
        () => LocalDatabase.baseTargetIds(TYPE, "r", "x").size === 0,
      ],
      [
        "a set is filed",
        () => LocalDatabase.replaceFacts(TYPE, "r", "x", []),
        () => LocalDatabase.baseTargetIds(TYPE, "r", "x").size === 0,
      ],
      [
        "everything goes",
        () => LocalDatabase.reset(),
        () => LocalDatabase.baseRow(TYPE, "x") === null,
      ],
    ]) {
      it(`moves when ${what}`, () => {
        assert.isFalse(isDone());

        const before = LocalDatabase.changes();

        assert.equal(LocalDatabase.changes(), before);

        change();

        assert.isTrue(isDone());
        assert.notEqual(LocalDatabase.changes(), before);
      });
    }
  });

  describe("uncoveredBatches()", () => {
    const pending = (seq) => {
      const batch = new Batch("cid");

      batch.append({
        entity_id: "t1",
        entity_type: "MyApp.Task",
        op: "delete",
        stamp: 1,
      });
      batch.seq = seq;
      Overlay.push(batch);

      return batch;
    };

    it("answers the batches the query wasn't read with", () => {
      pending(3);
      const higher = pending(4);
      const unnumbered = pending(null);

      LocalDatabase.readyQuery("my_key", [], 3);

      const batches = LocalDatabase.uncoveredBatches("my_key", ["MyApp.Task"]);

      assert.lengthOf(batches, 2);
      assert.strictEqual(batches[0], higher);
      assert.strictEqual(batches[1], unnumbered);
    });

    it("answers every batch of a carried query", () => {
      const batch = pending(1);

      LocalDatabase.carryQueries({my_key: []});

      const batches = LocalDatabase.uncoveredBatches("my_key", ["MyApp.Task"]);

      assert.lengthOf(batches, 1);
      assert.strictEqual(batches[0], batch);
    });

    it("leaves out the batches writing other types", () => {
      pending(1);

      LocalDatabase.carryQueries({my_key: []});

      assert.deepStrictEqual(
        LocalDatabase.uncoveredBatches("my_key", ["MyApp.Note"]),
        [],
      );
    });
  });

  describe("queryAppliedSeq()", () => {
    it("answers the number the query was read with", () => {
      LocalDatabase.readyQuery("a", ["r1"], 4);

      assert.equal(LocalDatabase.queryAppliedSeq("a"), 4);
    });

    it("answers null for a carried query, and for one this tab knows nothing of", () => {
      LocalDatabase.carryQueries({a: ["r1"]});

      assert.isNull(LocalDatabase.queryAppliedSeq("a"));
      assert.isNull(LocalDatabase.queryAppliedSeq("b"));
    });
  });

  describe("queryRootIds()", () => {
    it("answers the ids of the rows a carried query was answered with, in order", () => {
      LocalDatabase.carryQueries({'{"a":1}': ["r2", "r1"]});

      assert.deepStrictEqual(LocalDatabase.queryRootIds('{"a":1}'), [
        "r2",
        "r1",
      ]);
    });

    it("answers null for a carried count", () => {
      LocalDatabase.carryQueries({'{"a":1}': null});

      assert.isNull(LocalDatabase.queryRootIds('{"a":1}'));
    });

    it("answers null for a query this tab knows nothing of", () => {
      assert.isNull(LocalDatabase.queryRootIds('{"a":1}'));
    });
  });

  describe("queryState()", () => {
    it("answers null for a query this tab knows nothing of", () => {
      assert.isNull(LocalDatabase.queryState('{"a":1}'));
    });
  });

  describe("countsLocally()", () => {
    const NOTE = "MyApp.Note";
    const TASK = "MyApp.Task";

    it("answers true once every type the count reads is marked", () => {
      LocalDatabase.syncCountTypes = {"a/count/": [TASK, NOTE]};

      LocalDatabase.markTypesSynced([TASK, NOTE]);

      assert.isTrue(LocalDatabase.countsLocally("a/count/"));
    });

    it("answers false while one of its types is not marked", () => {
      LocalDatabase.syncCountTypes = {"a/count/": [TASK, NOTE]};

      LocalDatabase.markTypesSynced([TASK]);

      assert.isFalse(LocalDatabase.countsLocally("a/count/"));
    });

    it("answers false for a count with no types until everything is marked", () => {
      LocalDatabase.markTypesSynced([TASK]);

      assert.isFalse(LocalDatabase.countsLocally("a/count/"));

      LocalDatabase.markAllSynced();

      assert.isTrue(LocalDatabase.countsLocally("a/count/"));
    });
  });

  // The client holds only the rows of a lazy type its queries loaded, so no marker makes one whole.
  describe("a lazy type", () => {
    const NOTE = "MyApp.Note";
    const PRODUCT = "MyApp.Product";
    const SHOP = "MyApp.Shop";

    beforeEach(() => {
      globalThis.Hologram.sync = {
        lazyTypes: [PRODUCT],
        model: {
          [NOTE]: {
            attributes: {id: "id", shop_id: "id"},
            relationships: {},
            serverOnly: [],
          },
          [PRODUCT]: {
            attributes: {id: "id"},
            relationships: {},
            serverOnly: [],
          },
          [SHOP]: {
            attributes: {id: "id"},
            relationships: {
              notes: {toMany: true, type: NOTE},
              products: {toMany: true, type: PRODUCT},
            },
            serverOnly: [],
          },
        },
      };

      Model.reset();
    });

    afterEach(() => {
      delete globalThis.Hologram.sync;
      Model.reset();
    });

    it("isLazyType() answers whether the bundle declares the type lazy", () => {
      assert.isTrue(LocalDatabase.isLazyType(PRODUCT));
      assert.isFalse(LocalDatabase.isLazyType(NOTE));
    });

    it("isLazyType() answers false for a bundle with no list", () => {
      delete globalThis.Hologram.sync.lazyTypes;

      assert.isFalse(LocalDatabase.isLazyType(PRODUCT));
    });

    it("hasLazyTypes() answers whether the bundle declares any type lazy", () => {
      assert.isTrue(LocalDatabase.hasLazyTypes());

      globalThis.Hologram.sync.lazyTypes = [];

      assert.isFalse(LocalDatabase.hasLazyTypes());
    });

    it("lazyTypes() answers the types the bundle declares lazy", () => {
      assert.deepStrictEqual(LocalDatabase.lazyTypes(), [PRODUCT]);

      delete globalThis.Hologram.sync.lazyTypes;

      assert.deepStrictEqual(LocalDatabase.lazyTypes(), []);
    });

    it("declaresLazyTypes() compares the given types in any order", () => {
      globalThis.Hologram.sync.lazyTypes = [PRODUCT, NOTE];

      assert.isTrue(LocalDatabase.declaresLazyTypes([NOTE, PRODUCT]));
      assert.isFalse(LocalDatabase.declaresLazyTypes([PRODUCT]));
      assert.isFalse(LocalDatabase.declaresLazyTypes([PRODUCT, "MyApp.Other"]));
    });

    it("markAllSynced() keeps a carried lazy row and sweeps an eager one", () => {
      LocalDatabase.putRow(PRODUCT, {id: "p1"});
      LocalDatabase.putRow(NOTE, {id: "n1"});
      LocalDatabase.markCarried(PRODUCT, "p1");
      LocalDatabase.markCarried(NOTE, "n1");

      LocalDatabase.markAllSynced();

      assert.isNotNull(LocalDatabase.getRow(PRODUCT, "p1"));
      assert.isNull(LocalDatabase.getRow(NOTE, "n1"));
      assert.deepEqual(LocalDatabase.carriedEntries(), [[PRODUCT, "p1"]]);
    });

    it("markAllSynced() keeps a lazy row an answer filed during the fill carried", () => {
      LocalDatabase.putRow(PRODUCT, {id: "p1"});
      LocalDatabase.putRow(NOTE, {id: "n1"});
      LocalDatabase.markPromoted(PRODUCT, "p1", 3);
      LocalDatabase.markPromoted(NOTE, "n1", 3);

      LocalDatabase.markAllSynced();

      assert.isNotNull(LocalDatabase.getRow(PRODUCT, "p1"));
      assert.isNotNull(LocalDatabase.getRow(NOTE, "n1"));
      assert.deepEqual(LocalDatabase.carriedLazyRows(), [[PRODUCT, "p1"]]);
      assert.deepEqual(LocalDatabase.carriedEntries(), [[PRODUCT, "p1"]]);
    });

    it("markTypesSynced() neither marks a lazy type nor sweeps its carried rows", () => {
      LocalDatabase.putRow(PRODUCT, {id: "p1"});
      LocalDatabase.markCarried(PRODUCT, "p1");

      LocalDatabase.markTypesSynced([PRODUCT]);

      assert.isNotNull(LocalDatabase.getRow(PRODUCT, "p1"));
      assert.deepEqual(LocalDatabase.carriedEntries(), [[PRODUCT, "p1"]]);
      assert.deepEqual(LocalDatabase.syncedState().types, []);
    });

    it("isTypeSynced() answers false once everything is marked", () => {
      LocalDatabase.markAllSynced();

      assert.isFalse(LocalDatabase.isTypeSynced(PRODUCT));
      assert.isTrue(LocalDatabase.isTypeSynced(NOTE));
    });

    it("countsLocally() answers false for a count reading it once everything is marked", () => {
      LocalDatabase.syncCountTypes = {"a/count/": [NOTE, PRODUCT]};

      LocalDatabase.markAllSynced();

      assert.isFalse(LocalDatabase.countsLocally("a/count/"));
    });

    // A snapshot of an earlier build can hold a count with no types, which may read a lazy type.
    it("countsLocally() answers false for a count with no types once everything is marked", () => {
      LocalDatabase.markAllSynced();

      assert.isFalse(LocalDatabase.countsLocally("a/count/"));
    });

    it("carryCounts() keeps a count reading it once everything is marked", () => {
      LocalDatabase.markAllSynced();

      LocalDatabase.carryCounts({"a/count/": 3}, {"a/count/": [PRODUCT]});

      assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 3});
    });

    it("restoreCountEntries() files a count reading it that the client counted before a refill", () => {
      LocalDatabase.markAllSynced();
      LocalDatabase.beginRefill();

      LocalDatabase.restoreCountEntries([["a/count/", 3, [PRODUCT]]]);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 3});
    });

    it("restoreCountEntries() files a count saved with no types that the client counted before a refill", () => {
      LocalDatabase.markAllSynced();
      LocalDatabase.beginRefill();

      LocalDatabase.restoreCountEntries([["a/count/", 3, null]]);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 3});
    });

    describe("withoutStoredTypes()", () => {
      it("takes away what a set it takes away reverses", () => {
        globalThis.Hologram.sync.model[SHOP].inverses = {
          suppliers: {
            forward: "shops",
            reference: false,
            sort: [],
            toMany: true,
            type: PRODUCT,
          },
        };

        Model.reset();

        const {kept} = LocalDatabase.withoutStoredTypes(
          [
            {
              facts: {notes: ["n1"], suppliers: ["p1"]},
              id: "s1",
              inverses: {suppliers: [PRODUCT, "shops"]},
              row: {id: "s1"},
              type: SHOP,
            },
          ],
          new Set([PRODUCT]),
        );

        assert.deepStrictEqual(kept, [
          {
            facts: {notes: ["n1"]},
            id: "s1",
            inverses: {},
            row: {id: "s1"},
            type: SHOP,
          },
        ]);
      });

      const records = () => [
        {facts: {}, id: "p1", row: {id: "p1"}, type: PRODUCT},
        {facts: {}, id: "n1", row: {id: "n1"}, type: NOTE},
        {
          facts: {notes: ["n1"], products: ["p1"]},
          id: "s1",
          row: {id: "s1"},
          type: SHOP,
        },
      ];

      it("takes away the rows of the given types and the pairs naming them", () => {
        const [, note] = records();

        const shop = {
          facts: {notes: ["n1"]},
          id: "s1",
          row: {id: "s1"},
          type: SHOP,
        };

        assert.deepStrictEqual(
          LocalDatabase.withoutStoredTypes(records(), new Set([PRODUCT])),
          {kept: [note, shop], removed: [[PRODUCT, "p1"]], rewritten: [shop]},
        );
      });

      it("keeps every record when no type is given", () => {
        assert.deepStrictEqual(
          LocalDatabase.withoutStoredTypes(records(), new Set()),
          {kept: records(), removed: [], rewritten: []},
        );
      });
    });
  });

  describe("countEntries()", () => {
    const TASK = "MyApp.Task";

    it("gives each held count with its number and types", () => {
      LocalDatabase.carryCounts({"a/count/": 3}, {"a/count/": [TASK]});

      assert.deepStrictEqual(LocalDatabase.countEntries(["a/count/"]), [
        ["a/count/", 3, [TASK]],
      ]);
    });

    it("gives null for a count with no types", () => {
      LocalDatabase.carryCounts({"a/count/": 3}, {});

      assert.deepStrictEqual(LocalDatabase.countEntries(["a/count/"]), [
        ["a/count/", 3, null],
      ]);
    });

    it("leaves out a key no count is held under", () => {
      assert.deepStrictEqual(LocalDatabase.countEntries(["a/count/"]), []);
    });

    it("leaves out a count the client now counts itself", () => {
      LocalDatabase.carryCounts({"a/count/": 3}, {"a/count/": [TASK]});
      LocalDatabase.markTypesSynced([TASK]);

      assert.deepStrictEqual(LocalDatabase.countEntries(["a/count/"]), []);
    });

    describe("in a bundle that declares a lazy type", () => {
      let originalSync;

      beforeEach(() => {
        originalSync = globalThis.Hologram.sync;
        globalThis.Hologram.sync = {...originalSync, lazyTypes: [TASK]};
      });

      afterEach(() => {
        globalThis.Hologram.sync = originalSync;
      });

      // It comes back as its field's last answer, which is never ready.
      it("leaves out a count reading it", () => {
        LocalDatabase.carryCounts(
          {"a/count/": 3, "b/count/": 4},
          {"a/count/": [TASK], "b/count/": ["MyApp.Project"]},
        );

        assert.deepStrictEqual(LocalDatabase.syncCounts, {
          "a/count/": 3,
          "b/count/": 4,
        });

        assert.deepStrictEqual(
          LocalDatabase.countEntries(["a/count/", "b/count/"]),
          [["b/count/", 4, ["MyApp.Project"]]],
        );
      });

      it("leaves out a count with no types, which may read it", () => {
        LocalDatabase.carryCounts({"a/count/": 3}, {});
        assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 3});

        assert.deepStrictEqual(LocalDatabase.countEntries(["a/count/"]), []);
      });
    });

    it("stops before the keys hold too much text for a snapshot", () => {
      const first = `a/${"x".repeat(200_000)}`;
      const second = `b/${"x".repeat(200_000)}`;

      LocalDatabase.carryCounts({[first]: 1, [second]: 2}, {});

      assert.deepStrictEqual(LocalDatabase.countEntries([first, second]), [
        [first, 1, null],
      ]);
    });
  });

  describe("restoreCountEntries()", () => {
    const TASK = "MyApp.Task";

    it("files a count that isn't held", () => {
      LocalDatabase.restoreCountEntries([["a/count/", 3, [TASK]]]);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 3});
      assert.deepStrictEqual(LocalDatabase.syncCountTypes, {
        "a/count/": [TASK],
      });
    });

    it("files a count saved with no types", () => {
      LocalDatabase.restoreCountEntries([["a/count/", 3, null]]);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 3});
      assert.deepStrictEqual(LocalDatabase.syncCountTypes, {});
    });

    it("keeps the number held over the one saved", () => {
      LocalDatabase.carryCounts({"a/count/": 9}, {"a/count/": [TASK]});

      LocalDatabase.restoreCountEntries([["a/count/", 3, [TASK]]]);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 9});
    });

    it("skips a count the client can count itself", () => {
      LocalDatabase.markTypesSynced([TASK]);

      LocalDatabase.restoreCountEntries([["a/count/", 3, [TASK]]]);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {});
    });

    // The client counted it for itself since the snapshot was saved, so the saved number is
    // behind, though a refill has the client waiting to count again.
    it("skips a count the client counted itself before a refill", () => {
      LocalDatabase.markTypesSynced([TASK]);
      LocalDatabase.beginRefill();

      LocalDatabase.restoreCountEntries([["a/count/", 3, [TASK]]]);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {});
    });

    it("skips a count with no types once everything was marked before a refill", () => {
      LocalDatabase.markAllSynced();
      LocalDatabase.beginRefill();

      LocalDatabase.restoreCountEntries([["a/count/", 3, null]]);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {});
    });

    // The server hands out a place only for a whole pot, so a document that resumed from a stored
    // place counts for itself though it may have heard no marker yet.
    it("skips a count not held after a refill that gave up a place", () => {
      LocalDatabase.noteHeldPlace();
      LocalDatabase.beginRefill();

      LocalDatabase.restoreCountEntries([["a/count/", 3, [TASK]]]);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {});
    });

    it("keeps a held count after a refill that gave up a place", () => {
      LocalDatabase.carryCounts({"a/count/": 9}, {"a/count/": [TASK]});
      LocalDatabase.noteHeldPlace();
      LocalDatabase.beginRefill();

      LocalDatabase.restoreCountEntries([["a/count/", 3, [TASK]]]);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 9});
    });

    it("files a count after a refill that gave up no place", () => {
      LocalDatabase.beginRefill();

      LocalDatabase.restoreCountEntries([["a/count/", 3, [TASK]]]);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 3});
    });

    it("files a count again once a change of identity follows a given-up place", () => {
      LocalDatabase.noteHeldPlace();
      LocalDatabase.beginRefill();
      LocalDatabase.reset();

      LocalDatabase.restoreCountEntries([["a/count/", 3, [TASK]]]);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 3});
    });

    it("files a count again after a change of identity", () => {
      LocalDatabase.markTypesSynced([TASK]);
      LocalDatabase.reset();

      LocalDatabase.restoreCountEntries([["a/count/", 3, [TASK]]]);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 3});
    });

    it("keeps the restored page's counts past the limit, a held one included", () => {
      const held = Object.fromEntries(
        Array.from({length: 1000}, (_item, index) => [`key/${index}/`, index]),
      );

      LocalDatabase.carryCounts(held, {});

      LocalDatabase.restoreCountEntries([
        ["key/0/", 99, null],
        ["new/count/", 3, null],
      ]);

      assert.equal(LocalDatabase.syncCounts["key/0/"], 0);
      assert.equal(LocalDatabase.syncCounts["new/count/"], 3);
      assert.notProperty(LocalDatabase.syncCounts, "key/1/");
      assert.equal(Object.keys(LocalDatabase.syncCounts).length, 1000);
    });
  });

  describe("dropCounts()", () => {
    it("empties the counts and their types", () => {
      LocalDatabase.syncCounts = {"a/count/": 3};
      LocalDatabase.syncCountTypes = {"a/count/": ["MyApp.Task"]};

      LocalDatabase.dropCounts();

      assert.deepStrictEqual(LocalDatabase.syncCounts, {});
      assert.deepStrictEqual(LocalDatabase.syncCountTypes, {});
    });
  });

  describe("beginRefill()", () => {
    const PROJECT = "MyApp.Project";
    const TASK = "MyApp.Task";

    it("drops the completeness marks and the counts the client counted itself", () => {
      LocalDatabase.syncCounts = {"MyApp.Component/todos/": 3};
      LocalDatabase.syncCountTypes = {"MyApp.Component/todos/": [TASK]};
      LocalDatabase.markTypesSynced([TASK]);
      LocalDatabase.markAllSynced();

      LocalDatabase.beginRefill();

      assert.deepStrictEqual(LocalDatabase.syncCounts, {});
      assert.deepStrictEqual(LocalDatabase.syncCountTypes, {});
      assert.isFalse(LocalDatabase.isAllSynced());
      assert.isFalse(LocalDatabase.isTypeSynced(TASK));
    });

    it("keeps the live counts", () => {
      LocalDatabase.putLiveCount("my_key", 3);

      LocalDatabase.beginRefill();

      assert.equal(LocalDatabase.liveCount("my_key"), 3);
    });

    // The rows the render carried stay held, so they still answer its queries.
    it("keeps the queries a page carried", () => {
      LocalDatabase.carryQueries({'{"a":1}': ["t2", "t1"]});

      LocalDatabase.beginRefill();

      assert.equal(LocalDatabase.queryState('{"a":1}'), "carried");

      assert.deepStrictEqual(LocalDatabase.queryRootIds('{"a":1}'), [
        "t2",
        "t1",
      ]);
    });

    it("keeps a count the client can't count yet", () => {
      LocalDatabase.syncCounts = {"MyApp.Component/todos/": 3};
      LocalDatabase.syncCountTypes = {"MyApp.Component/todos/": [TASK]};

      LocalDatabase.beginRefill();

      assert.deepStrictEqual(LocalDatabase.syncCounts, {
        "MyApp.Component/todos/": 3,
      });

      assert.deepStrictEqual(LocalDatabase.syncCountTypes, {
        "MyApp.Component/todos/": [TASK],
      });
    });

    it("keeps a count with no types while not everything is marked", () => {
      LocalDatabase.syncCounts = {"MyApp.Component/todos/": 3};
      LocalDatabase.markTypesSynced([TASK]);

      LocalDatabase.beginRefill();

      assert.deepStrictEqual(LocalDatabase.syncCounts, {
        "MyApp.Component/todos/": 3,
      });
    });

    it("keeps a count only one of whose types is marked", () => {
      LocalDatabase.syncCounts = {"MyApp.Component/todos/": 3};
      LocalDatabase.syncCountTypes = {
        "MyApp.Component/todos/": [PROJECT, TASK],
      };
      LocalDatabase.markTypesSynced([TASK]);

      LocalDatabase.beginRefill();

      assert.deepStrictEqual(LocalDatabase.syncCounts, {
        "MyApp.Component/todos/": 3,
      });
    });

    it("lets a kept count go only at the marker of the last type it reads", () => {
      const key = "MyApp.Component/todos/";

      LocalDatabase.syncCounts = {[key]: 3};
      LocalDatabase.syncCountTypes = {[key]: [PROJECT, TASK]};

      LocalDatabase.beginRefill();

      LocalDatabase.markTypesSynced([PROJECT]);
      assert.isFalse(LocalDatabase.countsLocally(key));

      LocalDatabase.markTypesSynced([TASK]);
      assert.isTrue(LocalDatabase.countsLocally(key));
    });

    // The client has been counting it, so the number it was carried with is behind by now.
    it("doesn't bring back a count the client was counting itself", () => {
      LocalDatabase.syncCounts = {"MyApp.Component/todos/": 3};
      LocalDatabase.syncCountTypes = {"MyApp.Component/todos/": [TASK]};
      LocalDatabase.markTypesSynced([TASK]);

      LocalDatabase.beginRefill();

      assert.isUndefined(LocalDatabase.syncCounts["MyApp.Component/todos/"]);
      assert.isFalse(LocalDatabase.countsLocally("MyApp.Component/todos/"));
    });

    // The whole point of marking rather than dropping: the screen goes on showing what it showed,
    // and an action that reads or writes one of these rows finds it there.
    it("keeps the rows and their relationship facts", () => {
      LocalDatabase.putRow(TASK, {id: "t1", title: "held before the resync"});
      LocalDatabase.addFact(PROJECT, "tasks", "p1", "t1");

      LocalDatabase.beginRefill();

      assert.deepStrictEqual(LocalDatabase.getRow(TASK, "t1"), {
        id: "t1",
        title: "held before the resync",
      });

      assert.deepEqual(
        LocalDatabase.getTargetIds(PROJECT, "tasks", "p1"),
        new Set(["t1"]),
      );
    });

    // The other half of the design, stated end to end: the fill delivers what this client may
    // still see, and the marker ending it takes away the rest.
    it("lets the marker sweep what the fill did not confirm", () => {
      LocalDatabase.putRow(TASK, {id: "t1", title: "delivered again"});
      LocalDatabase.putRow(TASK, {id: "t2", title: "no longer sent"});

      LocalDatabase.beginRefill();
      LocalDatabase.unmarkCarried(TASK, "t1");
      LocalDatabase.markAllSynced();

      assert.deepStrictEqual(LocalDatabase.getRow(TASK, "t1"), {
        id: "t1",
        title: "delivered again",
      });

      assert.isNull(LocalDatabase.getRow(TASK, "t2"));
    });

    it("marks a row already carried once", () => {
      LocalDatabase.putRow(TASK, {id: "t1", title: "carried by the page"});
      LocalDatabase.markCarried(TASK, "t1");

      LocalDatabase.beginRefill();

      assert.deepStrictEqual(LocalDatabase.carriedEntries(), [[TASK, "t1"]]);
    });

    it("marks every held row as awaiting the fill", () => {
      LocalDatabase.putRow(TASK, {id: "t1", title: "a task"});
      LocalDatabase.putRow(TASK, {id: "t2", title: "another task"});
      LocalDatabase.putRow(PROJECT, {id: "p1", name: "a project"});

      LocalDatabase.beginRefill();

      assert.sameDeepMembers(LocalDatabase.carriedEntries(), [
        [PROJECT, "p1"],
        [TASK, "t1"],
        [TASK, "t2"],
      ]);
    });
  });

  describe("deleteFact()", () => {
    it("removes a pair, keeping the source's other pairs", () => {
      LocalDatabase.addFact("MyApp.Project", "tasks", "p1", "t1");
      LocalDatabase.addFact("MyApp.Project", "tasks", "p1", "t2");

      LocalDatabase.deleteFact("MyApp.Project", "tasks", "p1", "t1");

      assert.deepEqual(
        LocalDatabase.getTargetIds("MyApp.Project", "tasks", "p1"),
        new Set(["t2"]),
      );
    });

    it("does nothing for a pair never recorded", () => {
      LocalDatabase.deleteFact("MyApp.Project", "tasks", "p1", "t1");

      assert.deepEqual(
        LocalDatabase.getTargetIds("MyApp.Project", "tasks", "p1"),
        new Set(),
      );
    });
  });

  describe("deleteRow()", () => {
    it("removes the row", () => {
      LocalDatabase.putRow("MyApp.Task", {id: "t1", title: "Draft copy"});

      LocalDatabase.deleteRow("MyApp.Task", "t1");

      assert.isNull(LocalDatabase.getRow("MyApp.Task", "t1"));
    });

    it("removes the row's relationship facts with it", () => {
      LocalDatabase.putRow("MyApp.Project", {id: "p1", name: "Website"});
      LocalDatabase.addFact("MyApp.Project", "tasks", "p1", "t1");

      LocalDatabase.deleteRow("MyApp.Project", "p1");

      assert.deepEqual(
        LocalDatabase.getTargetIds("MyApp.Project", "tasks", "p1"),
        new Set(),
      );
    });

    it("keeps other rows and their facts", () => {
      LocalDatabase.putRow("MyApp.Project", {id: "p1", name: "Website"});
      LocalDatabase.putRow("MyApp.Project", {id: "p2", name: "Launch"});
      LocalDatabase.addFact("MyApp.Project", "tasks", "p2", "t2");

      LocalDatabase.deleteRow("MyApp.Project", "p1");

      assert.deepEqual(LocalDatabase.getRow("MyApp.Project", "p2"), {
        id: "p2",
        name: "Launch",
      });

      assert.deepEqual(
        LocalDatabase.getTargetIds("MyApp.Project", "tasks", "p2"),
        new Set(["t2"]),
      );
    });

    it("does nothing for a row never held", () => {
      LocalDatabase.deleteRow("MyApp.Task", "t1");

      assert.isNull(LocalDatabase.getRow("MyApp.Task", "t1"));
    });
  });

  describe("logSeq()", () => {
    const PROJECT = "MyApp.Project";
    const TASK = "MyApp.Task";

    const logSeq = () => LocalDatabase.logSeq(PROJECT, "p1");

    afterEach(() => Model.reset());

    beforeEach(() => {
      LocalDatabase.putRow(PROJECT, {id: "p1", server_updated_seq: null});
      LocalDatabase.replaceFacts(PROJECT, "tasks", "p1", ["t1"]);
      LocalDatabase.noteLogSeq(PROJECT, "p1", 5);
    });

    it("answers the seq noted for the row, as it came", () => {
      LocalDatabase.noteLogSeq(PROJECT, "p2", "9007199254740993");

      assert.equal(logSeq(), 5);
      assert.equal(LocalDatabase.logSeq(PROJECT, "p2"), "9007199254740993");
    });

    it("answers null for a row none was noted for", () => {
      assert.isNull(LocalDatabase.logSeq(PROJECT, "p2"));
      assert.isNull(LocalDatabase.logSeq(TASK, "p1"));
    });

    for (const none of [null, undefined]) {
      it(`is forgotten by noting ${none}`, () => {
        LocalDatabase.noteLogSeq(PROJECT, "p1", none);

        assert.isNull(logSeq());
      });
    }

    for (const [name, write] of [
      ["putting the row", () => LocalDatabase.putRow(PROJECT, {id: "p1"})],
      [
        "adding a pair to a set of the row",
        () => LocalDatabase.addFact(PROJECT, "tasks", "p1", "t2"),
      ],
      [
        "taking a pair out of a set of the row",
        () => LocalDatabase.deleteFact(PROJECT, "tasks", "p1", "t1"),
      ],
      [
        "replacing a set of the row",
        () => LocalDatabase.replaceFacts(PROJECT, "tasks", "p1", ["t1"]),
      ],
      ["deleting the row", () => LocalDatabase.deleteRow(PROJECT, "p1")],
      ["forgetting the numbers", () => LocalDatabase.forgetFinal()],
      [
        "adopting a digest of the sync tokens",
        () => LocalDatabase.adoptSyncTokensDigest("digest-1"),
      ],
      ["a reset", () => LocalDatabase.reset()],
    ]) {
      it(`is forgotten by ${name}`, () => {
        write();

        assert.isNull(logSeq());
      });
    }

    it("stays when a pair to take out isn't in the set", () => {
      LocalDatabase.deleteFact(PROJECT, "tasks", "p1", "t2");

      assert.equal(logSeq(), 5);
    });

    it("stays when another row is written", () => {
      LocalDatabase.putRow(PROJECT, {id: "p2"});
      LocalDatabase.putRow(TASK, {id: "p1"});

      assert.equal(logSeq(), 5);
    });

    it("stays when a waiting number of the row becomes final", () => {
      globalThis.Hologram.sync = {
        model: {
          [PROJECT]: {
            attributes: {id: "id", server_updated_seq: "integer"},
            relationships: {},
            serverOnly: [],
          },
        },
      };

      Model.reset();

      LocalDatabase.raiseFinal(10);

      LocalDatabase.putRow(
        PROJECT,
        LocalDatabase.holdNumbers(PROJECT, {id: "p1", server_updated_seq: 12}),
      );

      LocalDatabase.noteLogSeq(PROJECT, "p1", 12);
      LocalDatabase.raiseFinal(20);

      assert.equal(LocalDatabase.baseRow(PROJECT, "p1").server_updated_seq, 12);

      assert.equal(logSeq(), 12);
    });
  });

  describe("noteFiledLogSeq()", () => {
    const TASK = "MyApp.Task";

    const note = (logSeq, stated) =>
      LocalDatabase.noteFiledLogSeq(TASK, "t1", logSeq, stated);

    beforeEach(() => {
      LocalDatabase.putRow(TASK, {id: "t1"});
      LocalDatabase.replaceFacts(TASK, "tags", "t1", ["g1"]);
      LocalDatabase.replaceFacts(TASK, "labels", "t2", ["l1"]);
    });

    it("notes the seq of a row with only the stated sets", () => {
      note(7, {tags: ["g1"]});

      assert.equal(LocalDatabase.logSeq(TASK, "t1"), 7);
    });

    it("notes none when none is given", () => {
      LocalDatabase.noteLogSeq(TASK, "t1", 5);
      note(undefined, {tags: ["g1"]});

      assert.isNull(LocalDatabase.logSeq(TASK, "t1"));
    });

    it("notes none for a row with a set that isn't stated", () => {
      note(7, {});

      assert.isNull(LocalDatabase.logSeq(TASK, "t1"));
    });

    it("notes the one covering both copies for such a row when it's given", () => {
      LocalDatabase.noteFiledLogSeq(TASK, "t1", 7, {}, 9);

      assert.equal(LocalDatabase.logSeq(TASK, "t1"), 9);
    });
  });

  describe("higherLogSeq()", () => {
    it("answers the higher one, as it came", () => {
      assert.equal(LocalDatabase.higherLogSeq(5, 8), 8);
      assert.equal(LocalDatabase.higherLogSeq(8, 5), 8);

      // Read as Numbers the two would be equal.
      assert.equal(
        LocalDatabase.higherLogSeq("9007199254740993", "9007199254740992"),
        "9007199254740993",
      );
    });

    for (const unknown of [null, undefined]) {
      it(`answers null when one is ${unknown}`, () => {
        assert.isNull(LocalDatabase.higherLogSeq(unknown, 5));
        assert.isNull(LocalDatabase.higherLogSeq(5, unknown));
      });
    }
  });

  describe("noteHeldLogSeq()", () => {
    const TASK = "MyApp.Task";

    const answer = () => {
      LocalDatabase.markAnswered(TASK, "t1");
      LocalDatabase.putRow(TASK, {id: "t1", title: "Mine"});
    };

    beforeEach(() => {
      LocalDatabase.putRow(TASK, {id: "t1"});
    });

    it("notes the seq", () => {
      LocalDatabase.noteHeldLogSeq(TASK, "t1", 7);

      assert.equal(LocalDatabase.logSeq(TASK, "t1"), 7);
    });

    it("raises the one held", () => {
      LocalDatabase.noteLogSeq(TASK, "t1", 5);
      LocalDatabase.noteHeldLogSeq(TASK, "t1", 7);

      assert.equal(LocalDatabase.logSeq(TASK, "t1"), 7);
    });

    // A page rendered after the session read the row brought it back.
    it("leaves a higher one held", () => {
      LocalDatabase.noteLogSeq(TASK, "t1", 9);
      LocalDatabase.noteHeldLogSeq(TASK, "t1", 7);

      assert.equal(LocalDatabase.logSeq(TASK, "t1"), 9);
    });

    it("notes none for a row an answer changed", () => {
      answer();
      LocalDatabase.noteHeldLogSeq(TASK, "t1", 7);

      assert.isNull(LocalDatabase.logSeq(TASK, "t1"));
    });

    it("notes the seq again once one covering the whole row was noted", () => {
      answer();
      LocalDatabase.noteFiledLogSeq(TASK, "t1", 8, {});
      LocalDatabase.noteHeldLogSeq(TASK, "t1", 9);

      assert.equal(LocalDatabase.logSeq(TASK, "t1"), 9);
    });

    // A page can bring the row back before what the session read ahead of the delete arrives.
    it("notes none for a row an answer changed that was deleted and filed again", () => {
      answer();
      LocalDatabase.deleteRow(TASK, "t1");
      LocalDatabase.putRow(TASK, {id: "t1"});
      LocalDatabase.noteHeldLogSeq(TASK, "t1", 7);

      assert.isNull(LocalDatabase.logSeq(TASK, "t1"));
    });

    it("leaves the page's with such a row a page brought back", () => {
      answer();
      LocalDatabase.deleteRow(TASK, "t1");
      LocalDatabase.putRow(TASK, {id: "t1"});
      LocalDatabase.markCarried(TASK, "t1");
      LocalDatabase.noteLogSeq(TASK, "t1", 9);
      LocalDatabase.unmarkCarried(TASK, "t1");
      LocalDatabase.noteHeldLogSeq(TASK, "t1", 7);

      assert.equal(LocalDatabase.logSeq(TASK, "t1"), 9);
    });

    it("notes the seq for a row filed again after a reset", () => {
      answer();
      LocalDatabase.reset();
      LocalDatabase.putRow(TASK, {id: "t1"});
      LocalDatabase.noteHeldLogSeq(TASK, "t1", 7);

      assert.equal(LocalDatabase.logSeq(TASK, "t1"), 7);
    });
  });

  describe("getRow()", () => {
    it("returns the held row", () => {
      const row = {id: "t1", title: "Draft copy"};
      LocalDatabase.putRow("MyApp.Task", row);

      assert.equal(LocalDatabase.getRow("MyApp.Task", "t1"), row);
    });

    it("returns null for an id not held", () => {
      LocalDatabase.putRow("MyApp.Task", {id: "t1", title: "Draft copy"});

      assert.isNull(LocalDatabase.getRow("MyApp.Task", "t9"));
    });

    it("returns null for a type never filed", () => {
      assert.isNull(LocalDatabase.getRow("MyApp.Task", "t1"));
    });
  });

  describe("getTable()", () => {
    it("returns the type's rows keyed by id", () => {
      const first = {id: "t1", title: "Draft copy"};
      const second = {id: "t2", title: "Ship it"};

      LocalDatabase.putRow("MyApp.Task", first);
      LocalDatabase.putRow("MyApp.Task", second);

      assert.deepEqual(LocalDatabase.getTable("MyApp.Task"), {
        t1: first,
        t2: second,
      });
    });

    it("returns an empty table for a type never filed", () => {
      assert.deepEqual(LocalDatabase.getTable("MyApp.Task"), {});
    });
  });

  describe("getTargetIds()", () => {
    it("returns the source's pair targets", () => {
      LocalDatabase.addFact("MyApp.Project", "tasks", "p1", "t1");
      LocalDatabase.addFact("MyApp.Project", "tasks", "p1", "t2");

      assert.deepEqual(
        LocalDatabase.getTargetIds("MyApp.Project", "tasks", "p1"),
        new Set(["t1", "t2"]),
      );
    });

    it("returns an empty set for a source never recorded", () => {
      assert.deepEqual(
        LocalDatabase.getTargetIds("MyApp.Project", "tasks", "p1"),
        new Set(),
      );
    });
  });

  describe("hasFacts()", () => {
    it("answers true for a set that was filed and is empty", () => {
      LocalDatabase.replaceFacts("MyApp.Task", "tags", "t1", []);

      assert.isTrue(LocalDatabase.hasFacts("MyApp.Task", "tags", "t1"));
    });

    it("answers false for a triple nothing was ever filed under", () => {
      assert.isFalse(LocalDatabase.hasFacts("MyApp.Task", "tags", "t1"));
    });
  });

  describe("heldOrNamedIds()", () => {
    const PROJECT = "MyApp.Project";
    const TASK = "MyApp.Task";

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [PROJECT]: {
            attributes: {id: "id"},
            relationships: {tasks: {toMany: true, type: TASK}},
            serverOnly: [],
          },
          [TASK]: {
            attributes: {id: "id"},
            inverses: {
              owners: {
                forward: "tasks",
                reference: false,
                sort: [],
                toMany: true,
                type: PROJECT,
              },
            },
            relationships: {},
            serverOnly: [],
          },
        },
      };

      Model.reset();
    });

    afterEach(() => {
      delete globalThis.Hologram.sync;
      Model.reset();
    });

    it("answers the ids of the rows it holds", () => {
      LocalDatabase.putRow(TASK, {id: "t1"});

      assert.deepEqual(LocalDatabase.heldOrNamedIds(TASK), new Set(["t1"]));
    });

    it("answers an id a to-many of a held row names", () => {
      LocalDatabase.putRow(PROJECT, {id: "p1"});
      LocalDatabase.addFact(PROJECT, "tasks", "p1", "t1");

      assert.deepEqual(LocalDatabase.heldOrNamedIds(TASK), new Set(["t1"]));
    });

    it("answers an id an inverse of a held row names", () => {
      LocalDatabase.putRow(TASK, {id: "t1"});
      LocalDatabase.addFact(TASK, "owners", "t1", "p1");

      assert.deepEqual(LocalDatabase.heldOrNamedIds(PROJECT), new Set(["p1"]));
    });

    it("leaves out an id named only under a row it doesn't hold", () => {
      LocalDatabase.addFact(PROJECT, "tasks", "p1", "t1");

      assert.deepEqual(LocalDatabase.heldOrNamedIds(TASK), new Set());
    });
  });

  describe("knowsSet()", () => {
    const TASK = "MyApp.Task";

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [TASK]: {
            attributes: {id: "id", title: "string"},
            inverses: {
              notes: {forward: "task", reference: true, type: "MyApp.Note"},
              projects: {
                forward: "tasks",
                reference: false,
                type: "MyApp.Project",
              },
            },
            relationships: {
              owner: {toMany: false, type: "MyApp.User"},
              tags: {toMany: true, type: "MyApp.Tag"},
            },
            serverOnly: [],
          },
        },
      };

      Model.reset();
    });

    afterEach(() => Model.reset());

    it("knows a to-many and an inverse of one", () => {
      assert.isTrue(LocalDatabase.knowsSet(TASK, "tags"));
      assert.isTrue(LocalDatabase.knowsSet(TASK, "projects"));
    });

    for (const name of ["constructor", "notes", "other", "owner", "title"]) {
      it(`doesn't know ${name}`, () => {
        assert.isFalse(LocalDatabase.knowsSet(TASK, name));
      });
    }

    it("knows any name of a type outside the model", () => {
      assert.isTrue(LocalDatabase.knowsSet("MyApp.Other", "tags"));
    });
  });

  describe("isAllSynced()", () => {
    it("answers false before the marker arrived", () => {
      assert.isFalse(LocalDatabase.isAllSynced());
    });

    it("answers true once everything is marked", () => {
      LocalDatabase.markAllSynced();

      assert.isTrue(LocalDatabase.isAllSynced());
    });

    it("answers false while only types are marked", () => {
      LocalDatabase.markTypesSynced(["MyApp.Task"]);

      assert.isFalse(LocalDatabase.isAllSynced());
    });
  });

  describe("isTypeSynced()", () => {
    it("answers false before the type's marker arrived", () => {
      assert.isFalse(LocalDatabase.isTypeSynced("MyApp.Task"));
    });

    it("answers true once the type is marked", () => {
      LocalDatabase.markTypesSynced(["MyApp.Task"]);

      assert.isTrue(LocalDatabase.isTypeSynced("MyApp.Task"));
    });

    it("marks each type on its own", () => {
      LocalDatabase.markTypesSynced(["MyApp.Task"]);

      assert.isFalse(LocalDatabase.isTypeSynced("MyApp.Project"));
    });

    // Everything complete is every type complete, the ones no marker named included.
    it("answers true for any type once everything is marked", () => {
      LocalDatabase.markAllSynced();

      assert.isTrue(LocalDatabase.isTypeSynced("MyApp.Task"));
    });
  });

  describe("markAllSynced()", () => {
    describe("a pair naming a swept row", () => {
      const PROJECT = "MyApp.Project";
      const TASK = "MyApp.Task";

      beforeEach(() => {
        globalThis.Hologram.sync = {
          model: {
            [PROJECT]: {
              attributes: {id: "id"},
              relationships: {tasks: {toMany: true, type: TASK}},
              serverOnly: [],
            },
            [TASK]: {
              attributes: {id: "id"},
              relationships: {},
              serverOnly: [],
            },
          },
        };

        Model.reset();

        LocalDatabase.putRow(PROJECT, {id: "p1"});
        LocalDatabase.putRow(TASK, {id: "t1"});
        LocalDatabase.putRow(TASK, {id: "t2"});
        LocalDatabase.replaceFacts(PROJECT, "tasks", "p1", ["t1", "t2"]);
        LocalDatabase.markCarried(TASK, "t1");
      });

      afterEach(() => {
        delete globalThis.Hologram.sync;
        Model.reset();
      });

      it("takes the pair and leaves one naming a row still held", () => {
        LocalDatabase.markAllSynced();

        assert.deepEqual(
          LocalDatabase.baseTargetIds(PROJECT, "tasks", "p1"),
          new Set(["t2"]),
        );
      });

      // This marker also ends a catch-up, whose store still holds the pair.
      it("queues the pair to be taken out of the stored set", () => {
        LocalDatabase.markAllSynced();

        assert.deepEqual(LocalDatabase.takeStoredFactRemovals(), [
          {id: "p1", relationship: "tasks", targetIds: ["t1"], type: PROJECT},
        ]);
      });
    });

    // What a page still carries when the whole pot declares itself complete was never this
    // client's to hold - a grant revoked between the render and the connect leaves exactly that.
    it("drops a carried row the fill never delivered", () => {
      LocalDatabase.putRow("MyApp.Task", {id: "t1", title: "Draft copy"});
      LocalDatabase.markCarried("MyApp.Task", "t1");

      LocalDatabase.markAllSynced();

      assert.isNull(LocalDatabase.getRow("MyApp.Task", "t1"));
      assert.deepEqual(LocalDatabase.carriedEntries(), []);
    });

    it("keeps a carried row the fill delivered", () => {
      LocalDatabase.putRow("MyApp.Task", {id: "t1", title: "Draft copy"});
      LocalDatabase.markCarried("MyApp.Task", "t1");
      LocalDatabase.unmarkCarried("MyApp.Task", "t1");

      LocalDatabase.markAllSynced();

      assert.deepEqual(LocalDatabase.getRow("MyApp.Task", "t1"), {
        id: "t1",
        title: "Draft copy",
      });
    });

    it("sweeps nothing when told again", () => {
      LocalDatabase.markAllSynced();

      LocalDatabase.putRow("MyApp.Task", {id: "t1", title: "carried since"});
      LocalDatabase.markCarried("MyApp.Task", "t1");

      LocalDatabase.markAllSynced();

      assert.isNotNull(LocalDatabase.getRow("MyApp.Task", "t1"));
    });

    it("keeps a row no page carried", () => {
      LocalDatabase.putRow("MyApp.Task", {id: "t1", title: "Draft copy"});

      LocalDatabase.markAllSynced();

      assert.deepEqual(LocalDatabase.getRow("MyApp.Task", "t1"), {
        id: "t1",
        title: "Draft copy",
      });
    });

    // A swept row takes its relationship facts with it, the way any row leaving the pot does.
    it("takes the swept row's relationship facts with it", () => {
      LocalDatabase.putRow("MyApp.Project", {id: "p1", name: "Board"});
      LocalDatabase.addFact("MyApp.Project", "tasks", "p1", "t1");
      LocalDatabase.markCarried("MyApp.Project", "p1");

      LocalDatabase.markAllSynced();

      assert.deepEqual(
        LocalDatabase.getTargetIds("MyApp.Project", "tasks", "p1"),
        new Set(),
      );
    });
  });

  describe("markTypesSynced()", () => {
    // The fill sends every row of a type the client may see before the type's marker, so a row of
    // it still held only because a page carried it, or from before a refill, is not the client's.
    it("drops a carried row of a marked type the fill never delivered", () => {
      LocalDatabase.putRow("MyApp.Task", {id: "t1", title: "Draft copy"});
      LocalDatabase.markCarried("MyApp.Task", "t1");

      LocalDatabase.markTypesSynced(["MyApp.Task"]);

      assert.isNull(LocalDatabase.getRow("MyApp.Task", "t1"));
      assert.deepEqual(LocalDatabase.carriedEntries(), []);
    });

    it("keeps a carried row of a marked type the fill delivered", () => {
      LocalDatabase.putRow("MyApp.Task", {id: "t1", title: "Draft copy"});
      LocalDatabase.markCarried("MyApp.Task", "t1");
      LocalDatabase.unmarkCarried("MyApp.Task", "t1");

      LocalDatabase.markTypesSynced(["MyApp.Task"]);

      assert.isNotNull(LocalDatabase.getRow("MyApp.Task", "t1"));
    });

    // A type's marker says nothing about another type's rows, which may still be on their way.
    it("keeps a carried row of a type no marker named", () => {
      LocalDatabase.putRow("MyApp.Project", {id: "p1", name: "Board"});
      LocalDatabase.markCarried("MyApp.Project", "p1");

      LocalDatabase.markTypesSynced(["MyApp.Task"]);

      assert.deepEqual(LocalDatabase.carriedEntries(), [
        ["MyApp.Project", "p1"],
      ]);
      assert.isNotNull(LocalDatabase.getRow("MyApp.Project", "p1"));
    });

    // A mark told again - a tab of the group posting its state on every join - is no new word about
    // a row a page carried since, which the stream has yet to deliver.
    it("sweeps nothing for a type already marked", () => {
      LocalDatabase.markTypesSynced(["MyApp.Task"]);

      LocalDatabase.putRow("MyApp.Task", {id: "t1", title: "carried since"});
      LocalDatabase.markCarried("MyApp.Task", "t1");

      LocalDatabase.markTypesSynced(["MyApp.Task"]);

      assert.isNotNull(LocalDatabase.getRow("MyApp.Task", "t1"));
    });

    it("sweeps nothing once everything is marked", () => {
      LocalDatabase.markAllSynced();

      LocalDatabase.putRow("MyApp.Task", {id: "t1", title: "carried since"});
      LocalDatabase.markCarried("MyApp.Task", "t1");

      LocalDatabase.markTypesSynced(["MyApp.Task"]);

      assert.isNotNull(LocalDatabase.getRow("MyApp.Task", "t1"));
    });

    it("marks every type it is given", () => {
      LocalDatabase.markTypesSynced(["MyApp.Project", "MyApp.Task"]);

      assert.isTrue(LocalDatabase.isTypeSynced("MyApp.Project"));
      assert.isTrue(LocalDatabase.isTypeSynced("MyApp.Task"));
    });
  });

  describe("a row an answer filed during a fill", () => {
    const TAG = "MyApp.Tag";
    const TASK = "MyApp.Task";

    const promoted = (seq, type = TASK, id = "t1") => {
      LocalDatabase.putRow(type, {id, title: "created here"});
      LocalDatabase.markPromoted(type, id, seq);
    };

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [TAG]: {
            attributes: {id: "id", name: "string"},
            enumValues: {},
            inverses: {
              tasks: {
                forward: "tags",
                reference: false,
                sort: [],
                toMany: true,
                type: TASK,
              },
            },
            relationships: {},
            serverOnly: [],
          },
          [TASK]: {
            attributes: {id: "id", title: "string"},
            enumValues: {},
            inverses: {},
            relationships: {
              tags: {optional: true, toMany: true, type: TAG},
            },
            serverOnly: [],
          },
        },
      };

      Model.reset();
    });

    afterEach(() => {
      delete globalThis.Hologram.sync;

      Model.reset();
    });

    it("carries the row until its type's marker", () => {
      promoted(3);

      assert.deepEqual(LocalDatabase.carriedEntries(), [[TASK, "t1"]]);
      assert.isFalse(LocalDatabase.vouchedRowKeys().has(`${TASK} t1`));
    });

    // The fill read the batch and left the row out, so its user may not read it.
    it("takes the row away at a marker at or above its batch", () => {
      promoted(3);

      LocalDatabase.markTypesSynced([TASK], 3);

      assert.isNull(LocalDatabase.baseRow(TASK, "t1"));
      assert.deepEqual(LocalDatabase.carriedEntries(), []);
    });

    it("keeps a row the fill delivered", () => {
      promoted(3);

      LocalDatabase.unmarkCarried(TASK, "t1");
      LocalDatabase.markTypesSynced([TASK], 3);

      assert.isNotNull(LocalDatabase.baseRow(TASK, "t1"));
    });

    // Committed after the type was read, so its session judges it.
    it("keeps the row at a marker below its batch, and at the marker for everything", () => {
      promoted(4);

      LocalDatabase.markTypesSynced([TASK], 3);

      assert.isNotNull(LocalDatabase.baseRow(TASK, "t1"));
      assert.isFalse(LocalDatabase.vouchedRowKeys().has(`${TASK} t1`));

      LocalDatabase.markAllSynced();

      assert.isNotNull(LocalDatabase.baseRow(TASK, "t1"));
      assert.isTrue(LocalDatabase.vouchedRowKeys().has(`${TASK} t1`));
    });

    it("keeps the row at a marker naming no number", () => {
      promoted(3);

      LocalDatabase.markTypesSynced([TASK], null);

      assert.isNotNull(LocalDatabase.baseRow(TASK, "t1"));

      LocalDatabase.markAllSynced();

      assert.isNotNull(LocalDatabase.baseRow(TASK, "t1"));
      assert.deepEqual(LocalDatabase.carriedEntries(), []);
    });

    // The record describes only the copy the answer filed, so a copy a page carries once that one
    // is gone is swept like any other.
    describe("drops a copy a page carried after the delivered answer copy was deleted", () => {
      beforeEach(() => {
        promoted(5);

        LocalDatabase.unmarkCarried(TASK, "t1");
        LocalDatabase.deleteRow(TASK, "t1");
        LocalDatabase.putRow(TASK, {id: "t1", title: "carried"});
        LocalDatabase.markCarried(TASK, "t1");
      });

      it("at a marker naming no number", () => {
        LocalDatabase.markTypesSynced([TASK], null);

        assert.isNull(LocalDatabase.baseRow(TASK, "t1"));
        assert.deepEqual(LocalDatabase.carriedEntries(), []);
      });

      it("at a marker below the answer's batch", () => {
        LocalDatabase.markTypesSynced([TASK], 4);

        assert.isNull(LocalDatabase.baseRow(TASK, "t1"));
        assert.deepEqual(LocalDatabase.carriedEntries(), []);
      });

      it("at the marker for everything", () => {
        LocalDatabase.markAllSynced();

        assert.isNull(LocalDatabase.baseRow(TASK, "t1"));
        assert.deepEqual(LocalDatabase.carriedEntries(), []);
      });
    });

    it("drops a copy a page carried after the answer copy was deleted before any delivery", () => {
      promoted(5);

      LocalDatabase.deleteRow(TASK, "t1");
      LocalDatabase.putRow(TASK, {id: "t1", title: "carried"});
      LocalDatabase.markCarried(TASK, "t1");
      LocalDatabase.markTypesSynced([TASK], null);

      assert.isNull(LocalDatabase.baseRow(TASK, "t1"));
      assert.deepEqual(LocalDatabase.carriedEntries(), []);
    });

    it("drops a delivered answer copy carried again", () => {
      promoted(5);

      LocalDatabase.unmarkCarried(TASK, "t1");
      LocalDatabase.markCarried(TASK, "t1");
      LocalDatabase.markTypesSynced([TASK], null);

      assert.isNull(LocalDatabase.baseRow(TASK, "t1"));
      assert.deepEqual(LocalDatabase.carriedEntries(), []);
    });

    it("keeps the row at a marker of an older node, which names no number at all", () => {
      promoted(3);

      LocalDatabase.markTypesSynced([TASK], undefined);

      assert.isNotNull(LocalDatabase.baseRow(TASK, "t1"));
    });

    it("leaves the row carried at another type's marker", () => {
      promoted(3);

      LocalDatabase.markTypesSynced([TAG], 3);

      assert.isNotNull(LocalDatabase.baseRow(TASK, "t1"));
      assert.deepEqual(LocalDatabase.carriedEntries(), [[TASK, "t1"]]);
    });

    // Neither a fill nor a session speaks for a type sync doesn't send.
    it("keeps a row of a type no marker named at the marker for everything", () => {
      promoted(3);

      LocalDatabase.markAllSynced();

      assert.isNotNull(LocalDatabase.baseRow(TASK, "t1"));
      assert.deepEqual(LocalDatabase.carriedEntries(), []);
    });

    it("takes the row out of the sets naming it, and answers the holders", () => {
      promoted(3, TAG, "g1");

      LocalDatabase.putRow(TASK, {id: "t1", title: "held"});
      LocalDatabase.replaceFacts(TASK, "tags", "t1", ["g1", "g2"]);

      const written = LocalDatabase.markTypesSynced([TAG], 3);

      assert.deepEqual(
        Array.from(LocalDatabase.baseTargetIds(TASK, "tags", "t1")),
        ["g2"],
      );

      assert.deepEqual(Array.from(written), [`${TASK} t1`]);
    });

    // A row a page carried is never stored, so its set has nothing to be written down.
    it("doesn't answer a holder a page carried", () => {
      promoted(3, TAG, "g1");

      LocalDatabase.putRow(TASK, {id: "t1", title: "carried"});
      LocalDatabase.markCarried(TASK, "t1");
      LocalDatabase.replaceFacts(TASK, "tags", "t1", ["g1"]);

      const written = LocalDatabase.markTypesSynced([TAG], 3);

      assert.equal(LocalDatabase.baseTargetIds(TASK, "tags", "t1").size, 0);
      assert.equal(written.size, 0);
    });

    // The holder is kept for its session to judge, so no stream has vouched for it yet.
    it("doesn't answer a holder still waiting for its session", () => {
      promoted(4, TASK, "h1");
      promoted(3, TAG, "g1");

      LocalDatabase.replaceFacts(TASK, "tags", "h1", ["g1"]);
      LocalDatabase.markTypesSynced([TASK], 2);

      const written = LocalDatabase.markTypesSynced([TAG], 4);

      assert.isNull(LocalDatabase.baseRow(TAG, "g1"));
      assert.equal(LocalDatabase.baseTargetIds(TASK, "tags", "h1").size, 0);
      assert.equal(written.size, 0);
    });

    // A create over a row a page carried is never recorded, and the sweep still takes the row.
    it("takes a swept page-carried row out of the sets naming it", () => {
      LocalDatabase.putRow(TAG, {id: "g1", name: "carried"});
      LocalDatabase.markCarried(TAG, "g1");
      LocalDatabase.putRow(TASK, {id: "t1", title: "held"});
      LocalDatabase.replaceFacts(TASK, "tags", "t1", ["g1"]);

      const written = LocalDatabase.markTypesSynced([TAG], 3);

      assert.equal(LocalDatabase.baseTargetIds(TASK, "tags", "t1").size, 0);
      assert.deepEqual(Array.from(written), [`${TASK} t1`]);
    });

    it("leaves the sets naming a row it keeps", () => {
      promoted(4, TAG, "g1");

      LocalDatabase.putRow(TASK, {id: "t1", title: "held"});
      LocalDatabase.replaceFacts(TASK, "tags", "t1", ["g1"]);

      const written = LocalDatabase.markTypesSynced([TAG], 3);

      assert.isTrue(LocalDatabase.baseTargetIds(TASK, "tags", "t1").has("g1"));
      assert.equal(written.size, 0);
    });

    // An answer landing before a greeting committed before that fill, so every marker covers it,
    // whatever number it was recorded with.
    it("forgets the number at a refill, and the marker takes the row", () => {
      promoted(5);

      LocalDatabase.beginRefill();
      LocalDatabase.markTypesSynced([TASK], 3);

      assert.isNull(LocalDatabase.baseRow(TASK, "t1"));
    });

    it("forgets the number at a reset", () => {
      promoted(5);

      LocalDatabase.reset();

      LocalDatabase.putRow(TASK, {id: "t1", title: "carried"});
      LocalDatabase.markCarried(TASK, "t1");
      LocalDatabase.markTypesSynced([TASK], 3);

      assert.isNull(LocalDatabase.baseRow(TASK, "t1"));
    });
  });

  describe("putRow()", () => {
    it("files the row under its id", () => {
      const row = {id: "t1", title: "Draft copy"};

      LocalDatabase.putRow("MyApp.Task", row);

      assert.equal(LocalDatabase.getRow("MyApp.Task", "t1"), row);
    });

    it("replaces the row already held under the id", () => {
      LocalDatabase.putRow("MyApp.Task", {id: "t1", title: "Draft copy"});

      const fresher = {id: "t1", title: "Ship it"};
      LocalDatabase.putRow("MyApp.Task", fresher);

      assert.equal(LocalDatabase.getRow("MyApp.Task", "t1"), fresher);
    });
  });

  describe("records()", () => {
    const TAG = "MyApp.Tag";
    const TASK = "MyApp.Task";

    // The model is read for one thing only - which of a type's relationships and inverses hold
    // facts - so what is baked here is that and the little Model.entry insists on.
    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [TAG]: {
            attributes: {id: "id", name: "string"},
            enumValues: {},
            inverses: {
              tasks: {
                forward: "tags",
                reference: false,
                sort: [],
                toMany: true,
                type: TASK,
              },
            },
            relationships: {},
            serverOnly: [],
          },
          [TASK]: {
            attributes: {id: "id", title: "string"},
            enumValues: {},
            relationships: {
              project: {optional: false, toMany: false, type: "MyApp.Project"},
              tags: {optional: true, toMany: true, type: TAG},
            },
            serverOnly: [],
          },
        },
      };

      Model.reset();
    });

    afterEach(() => {
      delete globalThis.Hologram.sync;
      Model.reset();
    });

    // The whole record is asserted rather than its facts alone, which is what pins the to-one out:
    // a project lives in the row as a reference field, and naming it here would store it twice.
    it("snapshots a held row with its to-many facts", () => {
      const row = {id: "t1", project_id: "p1", title: "Draft copy"};

      LocalDatabase.putRow(TASK, row);
      LocalDatabase.replaceFacts(TASK, "tags", "t1", ["g1", "g2"]);

      assert.deepStrictEqual(LocalDatabase.records([`${TASK} t1`]), [
        {facts: {tags: ["g1", "g2"]}, id: "t1", row, type: TASK},
      ]);
    });

    it("snapshots a row whose type declares no to-many with empty facts", () => {
      const row = {id: "g1", name: "urgent"};

      LocalDatabase.putRow(TAG, row);

      assert.deepStrictEqual(LocalDatabase.records([`${TAG} g1`]), [
        {facts: {}, id: "g1", row, type: TAG},
      ]);
    });

    it("snapshots the facts of an inverse of a to-many beside the row, with what it reverses", () => {
      const row = {id: "g1", name: "urgent"};

      LocalDatabase.putRow(TAG, row);
      LocalDatabase.replaceFacts(TAG, "tasks", "g1", ["t1"]);

      assert.deepStrictEqual(LocalDatabase.records([`${TAG} g1`]), [
        {
          facts: {tasks: ["t1"]},
          id: "g1",
          inverses: {tasks: [TASK, "tags"]},
          row,
          type: TAG,
        },
      ]);
    });

    // Written down as empty, it would say the server declared the relationship empty - which
    // nobody did - and restoring it would file that assertion. The pair below is the whole claim:
    // a set that WAS filed and is empty is stored, one nobody filed is left out.
    it("leaves out a to-many nothing was filed under", () => {
      LocalDatabase.putRow(TASK, {id: "t1", title: "Draft copy"});

      assert.deepStrictEqual(
        LocalDatabase.records([`${TASK} t1`])[0].facts,
        {},
      );
    });

    it("stores a filed to-many that is empty", () => {
      LocalDatabase.putRow(TASK, {id: "t1", title: "Draft copy"});
      LocalDatabase.replaceFacts(TASK, "tags", "t1", []);

      assert.deepStrictEqual(LocalDatabase.records([`${TASK} t1`])[0].facts, {
        tags: [],
      });
    });

    it("answers no row for a key the base does not hold", () => {
      assert.deepStrictEqual(LocalDatabase.records([`${TASK} t1`]), [
        {id: "t1", row: null, type: TASK},
      ]);
    });

    it("keeps the order of the keys given", () => {
      LocalDatabase.putRow(TAG, {id: "g1", name: "urgent"});
      LocalDatabase.putRow(TASK, {id: "t1", title: "Draft copy"});

      const snapshot = LocalDatabase.records([`${TASK} t1`, `${TAG} g1`]);

      assert.deepStrictEqual(
        snapshot.map((record) => record.id),
        ["t1", "g1"],
      );
    });

    it("names how far the log went when the row was read, when it's known", () => {
      LocalDatabase.putRow(TASK, {id: "t1"});
      LocalDatabase.putRow(TASK, {id: "t2"});
      LocalDatabase.noteLogSeq(TASK, "t1", 7);

      const [known, unknown] = LocalDatabase.records([
        `${TASK} t1`,
        `${TASK} t2`,
      ]);

      assert.equal(known.logSeq, 7);
      assert.notProperty(unknown, "logSeq");
    });

    // What goes to durable storage is what the SERVER said, never what this client has written and
    // not yet had answered - a pending delete's row is still the server's row until it lands.
    it("reads the base, not the overlay", () => {
      const row = {id: "t1", title: "Draft copy"};

      LocalDatabase.putRow(TASK, row);
      pendingDelete(TASK, "t1");

      assert.isNull(LocalDatabase.getRow(TASK, "t1"));

      assert.deepStrictEqual(LocalDatabase.records([`${TASK} t1`]), [
        {facts: {}, id: "t1", row, type: TASK},
      ]);
    });
  });

  describe("ownRecords()", () => {
    const POST = "MyApp.Post";
    const TAG = "MyApp.Tag";

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [POST]: {
            attributes: {id: "id"},
            relationships: {
              draft_tags: {toMany: true, type: TAG},
              tags: {toMany: true, type: TAG},
            },
            serverOnly: [],
          },
          [TAG]: {
            attributes: {id: "id"},
            inverses: {
              posts: {
                forward: "tags",
                reference: false,
                sort: [],
                toMany: true,
                type: POST,
              },
            },
            relationships: {related: {toMany: true, type: TAG}},
            serverOnly: [],
          },
        },
      };

      Model.reset();
    });

    afterEach(() => {
      globalThis.Hologram.sync = originalSync;
      Model.reset();
    });

    const tag = (extra = {}) => ({
      facts: {posts: ["p1"], related: ["g2"]},
      id: "g1",
      row: {id: "g1"},
      type: TAG,
      ...extra,
    });

    const withoutPosts = {facts: {related: ["g2"]}};

    it("leaves out a set that reverses something else here, and keeps the given record", () => {
      const record = tag({inverses: {posts: [POST, "draft_tags"]}, logSeq: 7});
      const given = structuredClone(record);

      assert.deepStrictEqual(LocalDatabase.ownRecords([record]), [
        tag({...withoutPosts, inverses: {}, logSeq: 7}),
      ]);

      assert.deepStrictEqual(record, given);
    });

    it("leaves out such a set of rows of a lazy type too", () => {
      globalThis.Hologram.sync.lazyTypes = [POST];

      assert.deepStrictEqual(
        LocalDatabase.ownRecords([
          tag({inverses: {posts: [POST, "draft_tags"]}}),
        ]),
        [tag({...withoutPosts, inverses: {}})],
      );
    });

    it("keeps a set that reverses the same here", () => {
      const record = tag({inverses: {posts: [POST, "tags"]}});

      assert.deepStrictEqual(LocalDatabase.ownRecords([record]), [record]);
    });

    it("leaves out a set the record says nothing of when its rows are of a type synced whole", () => {
      globalThis.Hologram.sync.syncedTypes = [POST, TAG];

      assert.deepStrictEqual(LocalDatabase.ownRecords([tag()]), [
        tag(withoutPosts),
      ]);
    });

    it("keeps a set the record says nothing of when its rows are of a lazy type", () => {
      globalThis.Hologram.sync.lazyTypes = [POST];

      assert.deepStrictEqual(LocalDatabase.ownRecords([tag()]), [tag()]);
    });

    it("keeps a set the record says nothing of when the server doesn't send its rows", () => {
      globalThis.Hologram.sync.syncedTypes = [TAG];

      assert.deepStrictEqual(LocalDatabase.ownRecords([tag()]), [tag()]);
    });

    it("keeps a set by a name the model doesn't have", () => {
      const record = tag({
        facts: {articles: ["p1"]},
        inverses: {articles: [POST, "tags"]},
      });

      assert.deepStrictEqual(LocalDatabase.ownRecords([record]), [record]);
    });

    it("keeps a record of a gone row and one of a type the model doesn't have", () => {
      const records = [
        {id: "g1", row: null, type: TAG},
        {
          facts: {posts: ["p1"]},
          id: "s1",
          row: {id: "s1"},
          type: "MyApp.Stray",
        },
      ];

      assert.deepStrictEqual(LocalDatabase.ownRecords(records), records);
    });
  });

  describe("replaceFacts()", () => {
    it("records the whole target set", () => {
      LocalDatabase.replaceFacts("MyApp.Project", "tasks", "p1", ["t1", "t2"]);

      assert.deepEqual(
        LocalDatabase.getTargetIds("MyApp.Project", "tasks", "p1"),
        new Set(["t1", "t2"]),
      );
    });

    it("drops pairs the new set no longer holds", () => {
      LocalDatabase.replaceFacts("MyApp.Project", "tasks", "p1", ["t1", "t2"]);

      LocalDatabase.replaceFacts("MyApp.Project", "tasks", "p1", ["t2", "t3"]);

      assert.deepEqual(
        LocalDatabase.getTargetIds("MyApp.Project", "tasks", "p1"),
        new Set(["t2", "t3"]),
      );
    });

    it("records an empty set as truly empty", () => {
      LocalDatabase.replaceFacts("MyApp.Project", "tasks", "p1", ["t1"]);

      LocalDatabase.replaceFacts("MyApp.Project", "tasks", "p1", []);

      assert.deepEqual(
        LocalDatabase.getTargetIds("MyApp.Project", "tasks", "p1"),
        new Set(),
      );
    });
  });

  describe("restore()", () => {
    const TASK = "MyApp.Task";

    const record = (id, attributes = {}, facts = {}) => ({
      facts,
      id,
      row: {id, ...attributes},
      type: TASK,
    });

    it("files a row the base does not hold, with its facts", () => {
      LocalDatabase.restore([
        record("t1", {title: "Draft copy"}, {tags: ["g1", "g2"]}),
      ]);

      assert.deepStrictEqual(LocalDatabase.baseRow(TASK, "t1"), {
        id: "t1",
        title: "Draft copy",
      });

      assert.deepStrictEqual(
        Array.from(LocalDatabase.baseTargetIds(TASK, "tags", "t1")),
        ["g1", "g2"],
      );
    });

    // With the store not past the page's render, the stored row adds nothing to the page's - the
    // same object comes back, not a copy of the stored values.
    it("leaves a held row's values alone", () => {
      const carried = {id: "t1", title: "Ship it"};

      LocalDatabase.putRow(TASK, carried);
      restoreUnderPage([record("t1", {title: "Draft copy"})]);

      assert.strictEqual(LocalDatabase.baseRow(TASK, "t1"), carried);
    });

    it("unmarks a held row as carried", () => {
      LocalDatabase.putRow(TASK, {id: "t1", title: "Ship it"});
      LocalDatabase.markCarried(TASK, "t1");

      restoreUnderPage([record("t1", {title: "Draft copy"})]);

      assert.deepStrictEqual(LocalDatabase.carriedEntries(), []);
    });

    it("leaves another row's carried mark alone", () => {
      LocalDatabase.putRow(TASK, {id: "t1", title: "Ship it"});
      LocalDatabase.putRow(TASK, {id: "t2", title: "Draft copy"});
      LocalDatabase.markCarried(TASK, "t1");

      LocalDatabase.restore([record("t2")]);

      assert.deepStrictEqual(LocalDatabase.carriedEntries(), [[TASK, "t1"]]);
    });

    it("fills a held row's facts for a relationship nothing was filed under", () => {
      LocalDatabase.putRow(TASK, {id: "t1", title: "Ship it"});

      restoreUnderPage([record("t1", {}, {tags: ["g1"]})]);

      assert.deepStrictEqual(
        Array.from(LocalDatabase.baseTargetIds(TASK, "tags", "t1")),
        ["g1"],
      );
    });

    // A page's row states the whole set of every relationship it named, an empty one included -
    // so a filed set is this page's word about the world and outranks the stored one.
    it("leaves a held row's filed facts alone, empty ones included", () => {
      LocalDatabase.putRow(TASK, {id: "t1", title: "Ship it"});
      LocalDatabase.replaceFacts(TASK, "tags", "t1", []);

      restoreUnderPage([record("t1", {}, {tags: ["g1"]})]);

      assert.deepStrictEqual(
        Array.from(LocalDatabase.baseTargetIds(TASK, "tags", "t1")),
        [],
      );
    });

    describe("how far the log went when the stored row was read", () => {
      const seqRecord = (attributes, facts = {}) => ({
        ...record("t1", attributes, facts),
        logSeq: 7,
      });

      const logSeq = () => LocalDatabase.logSeq(TASK, "t1");

      afterEach(() => Model.reset());

      it("is kept with a row the base does not hold", () => {
        LocalDatabase.restore([seqRecord({}, {tags: ["g1"]})]);

        assert.equal(logSeq(), 7);
      });

      // A bundle that names an inverse otherwise can have left the store.
      it("is kept with a row whose record has a set under a name the model doesn't have", () => {
        globalThis.Hologram.sync = {
          model: {
            [TASK]: {
              attributes: {id: "id"},
              relationships: {tags: {toMany: true, type: "MyApp.Tag"}},
              serverOnly: [],
            },
          },
        };

        Model.reset();

        LocalDatabase.restore([seqRecord({}, {holders: ["p1"], tags: ["g1"]})]);

        assert.isFalse(LocalDatabase.hasFacts(TASK, "holders", "t1"));
        assert.isTrue(LocalDatabase.hasFacts(TASK, "tags", "t1"));
        assert.equal(logSeq(), 7);
      });

      it("is kept when the restore files a waiting number of the row", () => {
        globalThis.Hologram.sync = {
          model: {
            [TASK]: {
              attributes: {id: "id", server_updated_seq: "integer"},
              relationships: {},
              serverOnly: [],
            },
          },
        };

        Model.reset();

        LocalDatabase.restore(
          [
            {
              ...seqRecord({server_updated_seq: null}),
              waiting: {numbers: {server_updated_seq: 6}, own: false},
            },
          ],
          10,
        );

        assert.equal(LocalDatabase.baseRow(TASK, "t1").server_updated_seq, 6);
        assert.equal(logSeq(), 7);
      });

      it("is not known for a record naming none", () => {
        LocalDatabase.restore([record("t1")]);

        assert.isNull(logSeq());
      });

      it("is kept with a stored row put whole over a held one", () => {
        LocalDatabase.putRow(TASK, {id: "t1", title: "Ship it"});
        LocalDatabase.replaceFacts(TASK, "tags", "t1", ["g2"]);
        LocalDatabase.restore([seqRecord({title: "Draft"}, {tags: ["g1"]})]);

        assert.equal(LocalDatabase.baseRow(TASK, "t1").title, "Draft");
        assert.equal(logSeq(), 7);
      });

      it("is not kept when a set the page filed stays", () => {
        LocalDatabase.putRow(TASK, {id: "t1", title: "Ship it"});
        LocalDatabase.replaceFacts(TASK, "tags", "t1", ["g2"]);
        LocalDatabase.restore([seqRecord({title: "Draft"})]);

        assert.isNull(logSeq());
      });

      for (const [name, pageLogSeq, expected] of [
        ["the page's is kept when it's higher than the stored one", 9, 9],
        ["the stored one is kept when it's higher than the page's", 5, 7],
        ["none is kept when the page named none", null, null],
      ]) {
        it(`${name}, with a page's row that stays`, () => {
          LocalDatabase.adoptSyncTokensDigest("digest-1");
          LocalDatabase.putRow(TASK, {id: "t1", title: "Ship it"});
          LocalDatabase.noteLogSeq(TASK, "t1", pageLogSeq);
          restoreUnderPage([seqRecord({title: "Draft"}, {tags: ["g1"]})]);

          assert.equal(LocalDatabase.baseRow(TASK, "t1").title, "Ship it");
          assert.equal(logSeq(), expected);
        });
      }

      it("none is kept with a page's row that stays when the stored row names none", () => {
        LocalDatabase.adoptSyncTokensDigest("digest-1");
        LocalDatabase.putRow(TASK, {id: "t1", title: "Ship it"});
        LocalDatabase.noteLogSeq(TASK, "t1", 9);
        restoreUnderPage([record("t1", {title: "Draft"})]);

        assert.equal(LocalDatabase.baseRow(TASK, "t1").title, "Ship it");
        assert.isNull(logSeq());
      });
    });

    // The record naming a gone row is passed over and the one behind it is still filed - a skip
    // rather than a stop.
    it("passes over a record whose row is gone", () => {
      LocalDatabase.restore([
        {id: "t1", row: null, type: TASK},
        record("t2", {title: "Draft copy"}),
      ]);

      assert.isNull(LocalDatabase.baseRow(TASK, "t1"));
      assert.isNotNull(LocalDatabase.baseRow(TASK, "t2"));
    });

    // A change landed between the page's render and the store read, and another tab stored it with
    // a place past it. The tab resumes from that place, so nothing sends the change again.
    describe("whose place is past the page's render", () => {
      const PROJECT = "MyApp.Project";

      const project = (attributes = {}) => ({
        id: "p1",
        name: "Website",
        note: "Draft",
        server_created_seq: 5,
        server_updated_seq: 8,
        ...attributes,
      });

      const stored = (
        attributes = {},
        facts = {tasks: ["t1", "t2"]},
        extra = {},
      ) => ({
        facts,
        id: "p1",
        row: project({
          name: "Website v2",
          server_updated_seq: 12,
          ...attributes,
        }),
        type: PROJECT,
        ...extra,
      });

      const carry = (attributes = {}) =>
        Deltas.apply(
          {put_entity: {[PROJECT]: [project({tasks: ["t1"], ...attributes})]}},
          {insertOnly: true},
        );

      const tasks = () =>
        Array.from(LocalDatabase.baseTargetIds(PROJECT, "tasks", "p1"));

      beforeEach(() => {
        globalThis.Hologram.sync = {
          model: {
            [PROJECT]: {
              attributes: {
                id: "id",
                name: "string",
                note: "string",
                server_created_seq: "integer",
                server_updated_seq: "integer",
              },
              relationships: {
                owner: {toMany: false, type: "MyApp.User"},
                tasks: {toMany: true, type: TASK},
              },
              serverOnly: [],
            },
            [TASK]: {
              attributes: {id: "id", title: "string"},
              relationships: {},
              serverOnly: [],
            },
          },
        };

        Deltas.reset();
        Model.reset();
      });

      afterEach(() => {
        delete globalThis.Hologram.sync;
        Deltas.reset();
        Model.reset();
      });

      it("puts the stored row, its numbers and its sets over the page's", () => {
        carry();
        LocalDatabase.noteCarriedPoint("10", "digest-1");

        LocalDatabase.restore([stored()], 12, place("12"), true, "digest-1");

        assert.deepStrictEqual(
          LocalDatabase.baseRow(PROJECT, "p1"),
          stored().row,
        );
        assert.isNull(LocalDatabase.waitingNumbers(PROJECT, "p1"));
        assert.deepStrictEqual(tasks(), ["t1", "t2"]);
        assert.deepStrictEqual(LocalDatabase.carriedEntries(), []);
      });

      it("writes the stored values when a later frame writes the row", () => {
        carry();
        LocalDatabase.noteCarriedPoint("10", "digest-1");
        LocalDatabase.restore([stored()], 12, place("12"), true, "digest-1");

        Deltas.apply({patch_entity: {[PROJECT]: [{id: "p1", note: "Final"}]}});

        const [record] = LocalDatabase.records([`${PROJECT} p1`]);

        assert.equal(record.row.name, "Website v2");
        assert.equal(record.row.note, "Final");
        assert.deepStrictEqual(record.facts.tasks, ["t1", "t2"]);
      });

      // The user row a follow files after its reset is read outside any render.
      it("puts the stored row over a held one when no page was noted", () => {
        carry();

        LocalDatabase.restore([stored()], 12, place("12"), true, "digest-1");

        assert.equal(LocalDatabase.baseRow(PROJECT, "p1").name, "Website v2");
      });

      for (const [name, note, cursor] of [
        ["a page came without a point", [null, "100"], place("12")],
        ["a page's point isn't digits", ["1e3"], place("12")],
        ["the stored place is unknown", ["100"], null],
        ["the stored place's seq is empty", ["100"], place("")],
        ["the stored place's seq isn't digits", ["100"], place("12a")],
      ]) {
        it(`puts the stored row over the page's when ${name}`, () => {
          carry();

          for (const point of note) {
            LocalDatabase.noteCarriedPoint(point, "digest-1");
          }

          LocalDatabase.restore([stored()], 12, cursor, true, "digest-1");

          assert.equal(LocalDatabase.baseRow(PROJECT, "p1").name, "Website v2");
        });
      }

      // Every held row is judged by one comparison, and the oldest render is the one behind.
      it("judges the pages noted by the lowest point", () => {
        carry();
        LocalDatabase.noteCarriedPoint("20", "digest-1");
        LocalDatabase.noteCarriedPoint("10", "digest-1");
        LocalDatabase.noteCarriedPoint("30", "digest-1");

        LocalDatabase.restore([stored()], 12, place("12"), true, "digest-1");

        assert.equal(LocalDatabase.baseRow(PROJECT, "p1").name, "Website v2");
      });

      it("compares points past what a Number holds exactly", () => {
        carry();
        LocalDatabase.noteCarriedPoint("9007199254740992", "digest-1");

        LocalDatabase.restore(
          [stored()],
          12,
          place("9007199254740993"),
          true,
          "digest-1",
        );

        assert.equal(LocalDatabase.baseRow(PROJECT, "p1").name, "Website v2");
      });

      it("takes the stored waiting numbers and own flag", () => {
        carry();
        LocalDatabase.noteCarriedPoint("10", "digest-1");

        LocalDatabase.restore(
          [
            stored(
              {server_created_seq: null, server_updated_seq: null},
              {tasks: ["t1", "t2"]},
              {
                waiting: {
                  numbers: {server_created_seq: 15, server_updated_seq: 15},
                  own: true,
                },
              },
            ),
          ],
          12,
          place("12"),
          true,
          "digest-1",
        );

        assert.deepStrictEqual(LocalDatabase.waitingNumbers(PROJECT, "p1"), {
          numbers: {server_created_seq: 15, server_updated_seq: 15},
          own: true,
        });
      });

      // A number the page showed is final on the server, and stays only beside a version that has
      // it.
      it("keeps only the page's shown numbers the stored version has", () => {
        carry({server_created_seq: 15, server_updated_seq: 18});
        LocalDatabase.noteCarriedPoint("10", "digest-1");

        LocalDatabase.restore(
          [stored({server_created_seq: 15, server_updated_seq: 20})],
          12,
          place("12"),
          true,
          "digest-1",
        );

        assert.deepStrictEqual(LocalDatabase.waitingNumbers(PROJECT, "p1"), {
          numbers: {server_created_seq: 15, server_updated_seq: 20},
          own: false,
          shown: {server_created_seq: 15},
        });
      });

      it("leaves a set the page stated and the stored record has none for", () => {
        carry();
        LocalDatabase.noteCarriedPoint("10", "digest-1");

        LocalDatabase.restore(
          [stored({}, {})],
          12,
          place("12"),
          true,
          "digest-1",
        );

        assert.deepStrictEqual(tasks(), ["t1"]);
      });

      // The page's node can have run the code the rebuild repairs, so its point says nothing.
      describe("by being of a later rebuild", () => {
        const restoreOf = (rebuildSeq, seq = "12") =>
          LocalDatabase.restore(
            [stored()],
            12,
            `${place(seq)}${rebuildSeq}`,
            true,
            "digest-1",
          );

        const name = () => LocalDatabase.baseRow(PROJECT, "p1").name;

        for (const seq of ["90", "100"]) {
          it(`puts the stored row over the page's, with the place's seq at ${seq} and the point at 100`, () => {
            carry();
            LocalDatabase.noteCarriedPoint("100", "digest-1", 1);
            restoreOf(".2", seq);

            assert.deepStrictEqual(
              LocalDatabase.baseRow(PROJECT, "p1"),
              stored().row,
            );
            assert.deepStrictEqual(tasks(), ["t1", "t2"]);
            assert.deepStrictEqual(LocalDatabase.carriedEntries(), []);
          });
        }

        it("compares the rebuilds as numbers", () => {
          carry();
          LocalDatabase.noteCarriedPoint("100", "digest-1", 9);
          restoreOf(".10");

          assert.equal(name(), "Website v2");
        });

        for (const [title, pageSeq, storeSeq] of [
          ["the same", 2, ".2"],
          ["an earlier", 3, ".2"],
          ["no", 0, ""],
        ]) {
          it(`goes by the points for a store of ${title} rebuild`, () => {
            carry();
            LocalDatabase.noteCarriedPoint("100", "digest-1", pageSeq);
            restoreOf(storeSeq);

            assert.equal(name(), "Website");
          });

          it(`takes a store past the point and of ${title} rebuild`, () => {
            carry();
            LocalDatabase.noteCarriedPoint("10", "digest-1", pageSeq);
            restoreOf(storeSeq);

            assert.equal(name(), "Website v2");
          });
        }

        it("reads a page naming no rebuild as of none", () => {
          carry();
          LocalDatabase.noteCarriedPoint("100", "digest-1");
          restoreOf(".1");

          assert.equal(name(), "Website v2");
        });

        it("reads a store naming no rebuild as of none", () => {
          carry();
          LocalDatabase.noteCarriedPoint("100", "digest-1", 1);
          restoreOf("");

          assert.equal(name(), "Website");
        });

        // The lowest seq need not come with the lowest point.
        for (const seqs of [
          [1, 2],
          [2, 1],
        ]) {
          it(`judges the pages noted by the lowest rebuild, noted as ${seqs}`, () => {
            carry();
            LocalDatabase.noteCarriedPoint("100", "digest-1", seqs[0]);
            LocalDatabase.noteCarriedPoint("200", "digest-1", seqs[1]);
            restoreOf(".2");

            assert.equal(name(), "Website v2");
          });
        }

        for (const [title, clear] of [
          ["a reset", () => LocalDatabase.reset()],
          ["a restore", () => restoreOf(".2")],
        ]) {
          it(`isn't judged by a page noted before ${title}`, () => {
            LocalDatabase.noteCarriedPoint("100", "digest-1", 1);
            clear();
            LocalDatabase.deleteRow(PROJECT, "p1");

            carry();
            LocalDatabase.noteCarriedPoint("100", "digest-1", 2);
            restoreOf(".2");

            assert.equal(name(), "Website");
          });
        }
      });

      // The log was replaced after the page's render, and another tab stored rows of the new one.
      // Its places start over, so the stored one is below the page's point and the row isn't sent
      // again.
      describe("by naming another digest of the sync tokens", () => {
        const carryUnder = (syncTokensDigest, attributes = {}) => {
          LocalDatabase.adoptSyncTokensDigest(syncTokensDigest);

          Deltas.apply(
            {
              put_entity: {
                [PROJECT]: [project({tasks: ["t1"], ...attributes})],
              },
            },
            {insertOnly: true, syncTokensDigest},
          );

          LocalDatabase.noteCarriedPoint("900", syncTokensDigest);
        };

        const restoreAt40 = (
          syncTokensDigest = "digest-2",
          records = [stored()],
        ) =>
          LocalDatabase.restore(
            records,
            12,
            place("40", syncTokensDigest),
            true,
            syncTokensDigest,
          );

        it("puts the stored row, its numbers and its sets over the page's", () => {
          carryUnder("digest-1");
          restoreAt40();

          assert.deepStrictEqual(
            LocalDatabase.baseRow(PROJECT, "p1"),
            stored().row,
          );
          assert.isNull(LocalDatabase.waitingNumbers(PROJECT, "p1"));
          assert.deepStrictEqual(tasks(), ["t1", "t2"]);
          assert.deepStrictEqual(LocalDatabase.carriedEntries(), []);
        });

        // The same serial under two digests is two saves.
        it("keeps none of the page's shown numbers, though the stored version has the same one", () => {
          carryUnder("digest-1", {server_created_seq: 15});

          restoreAt40("digest-2", [
            stored({server_created_seq: 15, server_updated_seq: 20}),
          ]);

          assert.deepStrictEqual(LocalDatabase.waitingNumbers(PROJECT, "p1"), {
            numbers: {server_created_seq: 15, server_updated_seq: 20},
            own: false,
          });
        });

        it("writes the stored values when a later frame writes the row", () => {
          carryUnder("digest-1");
          restoreAt40();

          Deltas.apply({
            patch_entity: {[PROJECT]: [{id: "p1", note: "Final"}]},
          });

          const [record] = LocalDatabase.records([`${PROJECT} p1`]);

          assert.equal(record.row.name, "Website v2");
          assert.equal(record.row.note, "Final");
        });

        it("leaves the page's row over a store of the page's digest", () => {
          carryUnder("digest-1");
          restoreAt40("digest-1");

          assert.equal(LocalDatabase.baseRow(PROJECT, "p1").name, "Website");
          assert.deepStrictEqual(tasks(), ["t1"]);
        });

        for (const [name, pageSyncTokensDigest, storeSyncTokensDigest] of [
          ["the page names no digest", null, "digest-1"],
          ["the store names no digest", "digest-1", null],
          ["neither names a digest", null, null],
        ]) {
          it(`puts the stored row over the page's when ${name}`, () => {
            carryUnder(pageSyncTokensDigest);
            restoreAt40(storeSyncTokensDigest);

            assert.equal(
              LocalDatabase.baseRow(PROJECT, "p1").name,
              "Website v2",
            );
          });
        }

        // The second page's rows are judged by the same comparison as the first's.
        for (const [name, syncTokensDigest] of [
          ["naming another digest", "digest-2"],
          ["naming no digest", null],
        ]) {
          for (const point of ["950", "850"]) {
            for (const storeSyncTokensDigest of ["digest-1", "digest-2"]) {
              it(`puts the stored row of ${storeSyncTokensDigest} over the page's after a second page ${name}, at ${point}`, () => {
                carryUnder("digest-1");
                LocalDatabase.noteCarriedPoint(point, syncTokensDigest);

                restoreAt40(storeSyncTokensDigest);

                assert.equal(
                  LocalDatabase.baseRow(PROJECT, "p1").name,
                  "Website v2",
                );
              });
            }
          }
        }

        it("leaves the page's row after a second page naming the same digest", () => {
          carryUnder("digest-1");
          LocalDatabase.noteCarriedPoint("950", "digest-1");

          restoreAt40("digest-1");

          assert.equal(LocalDatabase.baseRow(PROJECT, "p1").name, "Website");
        });
      });
    });

    // A follower is told only what the leader hears after it joined, so nothing brings back a
    // change the store holds and the page lacks.
    describe("in a tab that follows", () => {
      for (const [name, seq] of [
        ["at", "100"],
        ["below", "99"],
      ]) {
        it(`puts the stored row over the page's when the stored place's seq is ${name} its point`, () => {
          LocalDatabase.putRow(TASK, {id: "t1", title: "Ship it"});
          LocalDatabase.replaceFacts(TASK, "tags", "t1", ["g1"]);
          LocalDatabase.markCarried(TASK, "t1");
          LocalDatabase.noteCarriedPoint("100", "digest-1");

          LocalDatabase.restore(
            [record("t1", {title: "Draft copy"}, {tags: ["g1", "g2"]})],
            null,
            place(seq),
            false,
            "digest-1",
          );

          assert.deepStrictEqual(LocalDatabase.baseRow(TASK, "t1"), {
            id: "t1",
            title: "Draft copy",
          });

          assert.deepStrictEqual(
            Array.from(LocalDatabase.baseTargetIds(TASK, "tags", "t1")),
            ["g1", "g2"],
          );

          assert.deepStrictEqual(LocalDatabase.carriedEntries(), []);
        });
      }
    });

    // The page was rendered after a save the store doesn't hold yet, so each copy can have a value
    // newer than the other's.
    describe("over a page's row newer in some values", () => {
      const NOTE = "MyApp.Note";

      const row = (attributes = {}, revisions = {}) => ({
        body: "Old body",
        id: "n1",
        likes: 1,
        server_created_seq: 2,
        server_updated_at: "2026-01-01T00:00:01Z",
        server_updated_seq: 4,
        title: "Old title",
        updated_at: "2026-01-01T00:00:01Z",
        ...attributes,
        $revisions: {body: 100, likes: 100, title: 100, ...revisions},
      });

      // A later edit of the title.
      const pageRow = (attributes = {}, revisions = {}) =>
        row(
          {
            server_updated_at: "2026-01-01T00:00:09Z",
            server_updated_seq: 9,
            title: "New title",
            updated_at: "2026-01-01T00:00:09Z",
            ...attributes,
          },
          {title: 200, ...revisions},
        );

      const storedRow = (attributes = {}, revisions = {}) =>
        Model.computeSortKeys(NOTE, row(attributes, revisions));

      const carry = (item, logSeq) =>
        Deltas.apply(
          {put_entity: {[NOTE]: [item]}},
          {insertOnly: true, logSeq, syncTokensDigest: "digest-1"},
        );

      const held = () => LocalDatabase.baseRow(NOTE, "n1");
      const waiting = () => LocalDatabase.waitingNumbers(NOTE, "n1");

      const tags = () =>
        Array.from(LocalDatabase.baseTargetIds(NOTE, "tags", "n1"));

      beforeEach(() => {
        globalThis.Hologram.sync = {
          model: {
            [NOTE]: {
              attributes: {
                body: "string",
                id: "id",
                likes: "integer",
                server_created_seq: "integer",
                server_updated_at: "datetime",
                server_updated_seq: "integer",
                title: "string",
                updated_at: "datetime",
              },
              relationships: {tags: {toMany: true, type: "MyApp.Tag"}},
              serverOnly: [],
            },
          },
        };

        Deltas.reset();
        Model.reset();
        LocalDatabase.adoptSyncTokensDigest("digest-1");
        LocalDatabase.raiseFinal(10);
      });

      afterEach(() => {
        Deltas.reset();
        Model.reset();
      });

      for (const [name, leadsFromStore, seq] of [
        ["in a tab that follows", false, "5"],
        ["in a tab leading from a place past the page's render", true, "12"],
      ]) {
        describe(name, () => {
          const restore = (
            stored,
            {facts = {}, own, cursor = place(seq), logSeq, queued} = {},
          ) =>
            LocalDatabase.restore(
              [
                {
                  facts,
                  id: "n1",
                  logSeq,
                  row: stored,
                  type: NOTE,
                  waiting: own,
                },
              ],
              5,
              cursor,
              leadsFromStore,
              "digest-1",
              queued,
            );

          const note = (point = "10", rebuildSeq = 0, policyDigest = "p0") =>
            LocalDatabase.noteCarriedPoint(
              point,
              "digest-1",
              rebuildSeq,
              policyDigest,
            );

          it("takes each value from the copy with its higher revision", () => {
            carry(pageRow());
            note();
            restore(storedRow({body: "New body"}, {body: 150}));

            assert.equal(held().title, "New title");
            assert.equal(held().body, "New body");
            assert.deepStrictEqual(held().$revisions, {
              body: 150,
              likes: 100,
              title: 200,
            });
            assert.deepStrictEqual(LocalDatabase.carriedEntries(), []);
          });

          // A confirmed counter move takes no revision until its frame comes.
          it("keeps the stored value on a tie", () => {
            carry(pageRow());
            note();
            restore(storedRow({likes: 2}));

            assert.equal(held().likes, 2);
          });

          it("reads a missing revision as zero", () => {
            const stored = storedRow({body: "Stored body"});
            delete stored.$revisions;

            const page = pageRow({body: "Page body"});
            delete page.$revisions.body;

            carry(page);
            note();
            restore(stored);

            assert.equal(held().title, "New title");
            assert.equal(held().body, "Stored body");
            assert.deepStrictEqual(held().$revisions, {likes: 100, title: 200});
          });

          it("computes the sort key of a value the page has newer", () => {
            carry(pageRow());
            note();
            restore(storedRow({body: "New body"}, {body: 150}));

            assert.equal(held().title$sort, "new title");
            assert.equal(held().body$sort, "new body");
          });

          it("takes the page's numbers and update times when its number is higher", () => {
            carry(pageRow());
            note();
            restore(storedRow());

            assert.equal(held().server_created_seq, 2);
            assert.equal(held().server_updated_seq, 9);
            assert.equal(held().server_updated_at, "2026-01-01T00:00:09Z");
            assert.equal(held().updated_at, "2026-01-01T00:00:09Z");
            assert.isNull(waiting());
          });

          it("takes them when no value of the page is newer", () => {
            carry(pageRow({title: "Old title"}, {title: 100}));
            note();
            restore(storedRow());

            assert.equal(held().server_updated_seq, 9);
            assert.equal(held().updated_at, "2026-01-01T00:00:09Z");
          });

          it("keeps the page's waiting numbers when its number is higher", () => {
            carry(
              pageRow({
                $waiting: {server_updated_seq: 20},
                server_updated_seq: null,
              }),
            );
            note();
            restore(storedRow({server_updated_seq: 4}), {
              own: {numbers: {server_updated_seq: 15}, own: false},
            });

            assert.equal(held().title, "New title");
            assert.isNull(held().server_updated_seq);
            assert.deepStrictEqual(waiting(), {
              numbers: {server_updated_seq: 20},
              own: false,
            });
          });

          it("keeps the page's shown numbers when its number is higher", () => {
            carry(pageRow({server_updated_seq: 20}));
            note();
            restore(storedRow());

            assert.equal(held().title, "New title");
            assert.deepStrictEqual(waiting(), {
              numbers: {},
              own: false,
              shown: {server_updated_seq: 20},
            });
          });

          it("takes the stored own flag beside the page's waiting created number", () => {
            carry(
              pageRow({
                $waiting: {server_created_seq: 15, server_updated_seq: 20},
                server_created_seq: null,
                server_updated_seq: null,
              }),
            );
            note();
            restore(
              storedRow({server_created_seq: null, server_updated_seq: null}),
              {own: {numbers: {server_created_seq: 15}, own: true}},
            );

            assert.equal(held().title, "New title");
            assert.deepStrictEqual(waiting(), {
              numbers: {server_created_seq: 15, server_updated_seq: 20},
              own: true,
            });
          });

          it("compares numbers past what a Number holds exactly", () => {
            carry(pageRow({server_updated_seq: "9007199254740993"}));
            note();
            restore(storedRow({server_updated_seq: 9007199254740992n}));

            assert.equal(held().title, "New title");
            assert.equal(
              LocalDatabase.presentedSeq(NOTE, "n1"),
              "9007199254740993",
            );
          });

          it("keeps the stored numbers and update times when the numbers are equal", () => {
            carry(pageRow({server_updated_seq: 4}));
            note();
            restore(storedRow({server_updated_seq: null}), {
              own: {numbers: {server_updated_seq: 4}, own: false},
            });

            assert.equal(held().title, "New title");
            assert.equal(held().server_updated_seq, 4);
            assert.equal(held().server_updated_at, "2026-01-01T00:00:01Z");
            assert.equal(held().updated_at, "2026-01-01T00:00:01Z");
          });

          it("puts the stored row as it is when the numbers are equal and no value of the page is newer", () => {
            const stored = storedRow({likes: 2});

            carry(row());
            note();
            restore(stored);

            assert.deepStrictEqual(held(), stored);
          });

          it("puts the stored row whole when its number is higher", () => {
            const stored = storedRow({server_updated_seq: 10});

            carry(pageRow());
            note();
            restore(stored);

            assert.deepStrictEqual(held(), stored);
          });

          it("puts the stored row whole when its waiting number is higher", () => {
            const stored = storedRow();

            carry(pageRow());
            note();
            restore(stored, {
              own: {numbers: {server_updated_seq: 15}, own: false},
            });

            assert.deepStrictEqual(held(), stored);
            assert.deepStrictEqual(waiting(), {
              numbers: {server_updated_seq: 15},
              own: false,
            });
          });

          it("keeps how far the log went with a stored row put whole for a queued counter move", () => {
            carry(pageRow());
            note();
            restore(storedRow(), {
              facts: {tags: []},
              logSeq: 11,
              queued: [
                {
                  writes: [
                    {
                      attribute_ops: {likes: 1},
                      entity_id: "n1",
                      entity_type: NOTE,
                    },
                  ],
                },
              ],
            });

            assert.equal(held().title, "Old title");
            assert.equal(LocalDatabase.logSeq(NOTE, "n1"), 11);
          });

          it("keeps the higher one with a page's row made again since the stored version", () => {
            carry(pageRow({server_created_seq: 8}), 12);
            note();
            restore(storedRow(), {logSeq: 11});

            assert.equal(held().title, "New title");
            assert.equal(LocalDatabase.logSeq(NOTE, "n1"), 12);
          });

          it("keeps none with a row holding a set of the page when the copies don't compare", () => {
            carry(pageRow({tags: ["g1"]}), 12);
            note("10", 1);
            restore(storedRow(), {cursor: `${place(seq)}.2`, logSeq: 11});

            assert.equal(held().title, "Old title");
            assert.deepStrictEqual(tags(), ["g1"]);
            assert.isNull(LocalDatabase.logSeq(NOTE, "n1"));
          });

          for (const [name, page, stored, expected] of [
            [
              "with the stored row put whole",
              () => pageRow(),
              () => storedRow({server_updated_seq: 10}),
              11,
            ],
            [
              "with no value from the page and the same number",
              () => row(),
              () => storedRow(),
              11,
            ],
            [
              "with a value from the page",
              () => pageRow({server_updated_seq: 4}),
              () => storedRow(),
              null,
            ],
            [
              "with the page's numbers",
              () => pageRow({title: "Old title"}, {title: 100}),
              () => storedRow(),
              null,
            ],
            [
              "with the page's verdicts",
              () => row({$verdicts: {update: true}}),
              () => storedRow(),
              null,
            ],
          ]) {
            it(`${expected === null ? "forgets" : "keeps"} how far the log went ${name} when the page names none`, () => {
              carry(page());
              note();
              restore(stored(), {facts: {tags: []}, logSeq: 11});

              assert.equal(LocalDatabase.logSeq(NOTE, "n1"), expected);
            });

            it(`keeps ${expected === null ? "the page's higher one" : "the stored one"} ${name}`, () => {
              carry(page(), 12);
              note();
              restore(stored(), {facts: {tags: []}, logSeq: 11});

              assert.equal(LocalDatabase.logSeq(NOTE, "n1"), expected ?? 12);
            });
          }

          for (const [copy, pageNumbers, storedNumbers] of [
            [
              "page's",
              {server_created_seq: null, server_updated_seq: null},
              {},
            ],
            [
              "stored",
              {},
              {server_created_seq: null, server_updated_seq: null},
            ],
          ]) {
            it(`puts the stored row whole when the ${copy} number isn't known`, () => {
              const stored = storedRow(storedNumbers);

              carry(pageRow(pageNumbers));
              note();
              restore(stored);

              assert.deepStrictEqual(held(), stored);
            });
          }

          // updated_at never goes back, as on the server.
          it("keeps a later stored updated_at when the page's number is higher", () => {
            carry(pageRow());
            note();
            restore(
              storedRow(
                {body: "Own body", updated_at: "2026-01-01T00:00:12Z"},
                {body: 300},
              ),
            );

            assert.equal(held().title, "New title");
            assert.equal(held().body, "Own body");
            assert.equal(held().server_updated_at, "2026-01-01T00:00:09Z");
            assert.equal(held().updated_at, "2026-01-01T00:00:12Z");
          });

          // The revisions start over when a row is deleted and made again.
          describe("made again since the stored version", () => {
            const madeAgain = (attributes = {}) =>
              pageRow(
                {body: "New body", server_created_seq: 8, ...attributes},
                {body: 90, likes: 90, title: 90},
              );

            it("leaves the page's row", () => {
              carry(madeAgain({$verdicts: {edit: true}}));
              const carried = held();

              note();
              restore(storedRow({$verdicts: {edit: false}}));

              assert.strictEqual(held(), carried);
              assert.deepStrictEqual(LocalDatabase.carriedEntries(), []);
            });

            it("leaves the page's sets", () => {
              carry(madeAgain({tags: ["g1"]}));
              note();
              restore(storedRow(), {facts: {tags: ["g1", "g2"]}});

              assert.deepStrictEqual(tags(), ["g1"]);
            });

            it("takes no stored set the page filed none for", () => {
              carry(madeAgain());
              note();
              restore(storedRow(), {facts: {tags: ["g1"]}});

              assert.isFalse(LocalDatabase.hasFacts(NOTE, "tags", "n1"));
            });

            it("doesn't take the stored own flag", () => {
              carry(
                madeAgain({
                  $waiting: {server_created_seq: 20, server_updated_seq: 20},
                  server_created_seq: null,
                  server_updated_seq: null,
                }),
              );
              note();
              restore(
                storedRow({server_created_seq: null, server_updated_seq: null}),
                {own: {numbers: {server_created_seq: 15}, own: true}},
              );

              assert.equal(held().title, "New title");
              assert.deepStrictEqual(waiting(), {
                numbers: {server_created_seq: 20, server_updated_seq: 20},
                own: false,
              });
            });
          });

          describe("a queued batch moves a counter of", () => {
            const batch = (write = {}, attributes = {}) => ({
              seq: 1,
              syncedWriteIndexes: [],
              writes: [
                {
                  attribute_ops: {likes: {increment: 1}},
                  entity_id: "n1",
                  entity_type: NOTE,
                  op: "update",
                  ...write,
                },
              ],
              ...attributes,
            });

            // The page can count the move already, and the batch still adds it.
            it("puts the stored row whole", () => {
              const stored = storedRow();

              carry(pageRow({likes: 2}, {likes: 200}));
              note();
              restore(stored, {queued: [batch()]});

              assert.deepStrictEqual(held(), stored);
            });

            for (const [name, queued] of [
              ["the batch moves another row", batch({entity_id: "n2"})],
              ["the batch moves no counter", batch({attribute_ops: {}})],
              [
                "the frame of the move has come",
                batch({}, {syncedWriteIndexes: [0]}),
              ],
            ]) {
              it(`keeps the page's newer values when ${name}`, () => {
                carry(pageRow({likes: 2}, {likes: 200}));
                note();
                restore(storedRow(), {queued: [queued]});

                assert.equal(held().likes, 2);
                assert.equal(held().title, "New title");
              });
            }
          });

          it("keeps the stored sets and verdicts", () => {
            carry(pageRow({$verdicts: {edit: true}, tags: ["g1"]}));
            note();
            restore(storedRow({$verdicts: {edit: false}}), {
              facts: {tags: ["g1", "g2"]},
            });

            assert.equal(held().title, "New title");
            assert.deepStrictEqual(held().$verdicts, {edit: false});
            assert.deepStrictEqual(tags(), ["g1", "g2"]);
          });

          it("leaves the page's set and verdicts when the store has none", () => {
            carry(pageRow({$verdicts: {edit: true}, tags: ["g1"]}));
            note();
            restore(storedRow());

            assert.deepStrictEqual(held().$verdicts, {edit: true});
            assert.deepStrictEqual(tags(), ["g1"]);
          });

          it("changes neither copy it was handed", () => {
            const stored = storedRow();

            carry(pageRow());
            const carried = held();
            const carriedBefore = structuredClone(carried);

            note();
            restore(stored);

            assert.deepStrictEqual(carried, carriedBefore);
            assert.deepStrictEqual(stored, storedRow());
          });

          it("writes the merged values when a later frame writes the row", () => {
            carry(pageRow());
            note();
            restore(storedRow({body: "New body"}, {body: 150}));

            Deltas.apply({
              patch_entity: {
                [NOTE]: [{$revisions: {likes: 300}, id: "n1", likes: 3}],
              },
            });

            const [record] = LocalDatabase.records([`${NOTE} n1`]);

            assert.equal(record.row.title, "New title");
            assert.equal(record.row.body, "New body");
            assert.equal(record.row.likes, 3);
            assert.deepStrictEqual(record.row.$revisions, {
              body: 150,
              likes: 300,
              title: 200,
            });
          });

          // The page's render read everything the stored row holds.
          describe("told how far the log went when the stored row was read", () => {
            // Each stored value would win by its revision, and the set and the verdicts by being
            // stored.
            const stored = () =>
              storedRow(
                {$verdicts: {edit: false}, body: "Stored body"},
                {body: 300},
              );

            const facts = {tags: ["g1", "g2"]};

            for (const [name, logSeq] of [
              ["at the page's point", 10],
              ["below it", 9],
            ]) {
              it(`leaves the page's row, sets and verdicts with the stored row read ${name}`, () => {
                carry(pageRow({$verdicts: {edit: true}, tags: ["g1"]}));
                const carried = held();

                note();
                restore(stored(), {facts, logSeq});

                assert.strictEqual(held(), carried);
                assert.deepStrictEqual(held().$verdicts, {edit: true});
                assert.deepStrictEqual(tags(), ["g1"]);
                assert.deepStrictEqual(LocalDatabase.carriedEntries(), []);
                assert.isNull(LocalDatabase.logSeq(NOTE, "n1"));
              });
            }

            // A deploy that changes only the rules logs nothing, so the seq says nothing of them.
            for (const [name, prepare] of [
              ["the page was judged by other rules", () => note("10", 0, "p1")],
              ["the page names no rules", () => note("10", 0, null)],
              [
                "pages were judged by different rules",
                () => {
                  note("10", 0, "p1");
                  note();
                },
              ],
              [
                "a later page names no rules",
                () => {
                  note();
                  note("10", 0, null);
                },
              ],
            ]) {
              it(`takes the stored sets and verdicts when ${name}`, () => {
                carry(pageRow({$verdicts: {edit: true}, tags: ["g1"]}));
                prepare();
                restore(stored(), {facts, logSeq: 10});

                assert.equal(held().title, "New title");
                assert.deepStrictEqual(held().$verdicts, {edit: false});
                assert.deepStrictEqual(tags(), ["g1", "g2"]);
              });
            }

            it("leaves the page's row when each page was judged by the store's rules", () => {
              carry(pageRow({tags: ["g1"]}));
              note();
              note("12");
              restore(stored(), {facts, logSeq: 10});

              assert.deepStrictEqual(tags(), ["g1"]);
            });

            for (const [name, clear] of [
              ["a reset", () => LocalDatabase.reset()],
              ["a restore", () => LocalDatabase.restore([])],
            ]) {
              it(`forgets the rules noted before ${name}`, () => {
                note("10", 0, "p1");
                clear();

                LocalDatabase.adoptSyncTokensDigest("digest-1");
                carry(pageRow({tags: ["g1"]}));
                note();
                restore(stored(), {facts, logSeq: 10});

                assert.deepStrictEqual(tags(), ["g1"]);
              });
            }

            it("leaves a set the page has empty", () => {
              carry(pageRow({tags: []}));
              note();
              restore(stored(), {facts, logSeq: 10});

              assert.deepStrictEqual(tags(), []);
            });

            it("leaves a page's row with no verdicts without them", () => {
              carry(pageRow());
              note();
              restore(stored(), {facts, logSeq: 10});

              assert.notProperty(held(), "$verdicts");
            });

            it("fills a set the page filed none for", () => {
              carry(pageRow());
              note();
              restore(stored(), {facts, logSeq: 10});

              assert.equal(held().body, "Old body");
              assert.deepStrictEqual(tags(), ["g1", "g2"]);
            });

            it("takes the stored own flag", () => {
              carry(
                pageRow({
                  $waiting: {server_created_seq: 15, server_updated_seq: 20},
                  server_created_seq: null,
                  server_updated_seq: null,
                }),
              );
              const carried = held();

              note();
              restore(
                storedRow({server_created_seq: null, server_updated_seq: null}),
                {
                  logSeq: 10,
                  own: {numbers: {server_created_seq: 15}, own: true},
                },
              );

              assert.strictEqual(held(), carried);
              assert.isTrue(waiting().own);
            });

            it("merges a stored row read above the page's point", () => {
              carry(pageRow({$verdicts: {edit: true}, tags: ["g1"]}));
              note();
              restore(stored(), {facts, logSeq: 11});

              assert.equal(held().title, "New title");
              assert.equal(held().body, "Stored body");
              assert.deepStrictEqual(held().$verdicts, {edit: false});
              assert.deepStrictEqual(tags(), ["g1", "g2"]);
            });

            it("merges a stored row that doesn't say when it was read", () => {
              carry(pageRow({tags: ["g1"]}));
              note();
              restore(stored(), {facts});

              assert.equal(held().title, "New title");
              assert.equal(held().body, "Stored body");
              assert.deepStrictEqual(tags(), ["g1", "g2"]);
            });

            // Read as Numbers the two would be equal.
            it("compares seqs past what a Number holds exactly", () => {
              carry(pageRow());
              note("9007199254740992");
              restore(stored(), {
                cursor: place("9007199254740993"),
                logSeq: "9007199254740993",
              });

              assert.equal(held().body, "Stored body");
            });

            it("goes by the lowest point of the pages", () => {
              carry(pageRow());
              note("12");
              note("10");
              restore(stored(), {logSeq: 11});

              assert.equal(held().body, "Stored body");
            });

            it("puts the stored row whole when the copies don't compare", () => {
              carry(pageRow({tags: ["g1"]}));
              note("10", 1);
              restore(stored(), {
                cursor: `${place(seq)}.2`,
                facts,
                logSeq: 10,
              });

              assert.deepStrictEqual(held(), stored());
              assert.deepStrictEqual(tags(), ["g1", "g2"]);
              assert.equal(LocalDatabase.logSeq(NOTE, "n1"), 10);
            });

            it("puts the stored row whole when a queued batch moves a counter of it", () => {
              carry(pageRow({likes: 2}, {likes: 200}));
              note();
              restore(stored(), {
                logSeq: 10,
                queued: [
                  {
                    writes: [
                      {
                        attribute_ops: {likes: {increment: 1}},
                        entity_id: "n1",
                        entity_type: NOTE,
                      },
                    ],
                  },
                ],
              });

              assert.deepStrictEqual(held(), stored());
            });
          });

          for (const [reason, prepare, cursor] of [
            ["no page was noted", () => {}, place(seq)],
            ["a page came without a point", () => note(null), place(seq)],
            ["the stored place is unknown", () => note(), null],
            [
              "a page named another digest of the sync tokens",
              () => LocalDatabase.noteCarriedPoint("10", "digest-2"),
              place(seq),
            ],
            [
              "the store did a rebuild since the page",
              () => note("10", 1),
              `${place(seq)}.2`,
            ],
          ]) {
            it(`puts the stored row whole when ${reason}`, () => {
              const stored = storedRow();

              carry(pageRow());
              prepare();
              restore(stored, {cursor});

              assert.deepStrictEqual(held(), stored);
            });
          }
        });
      }

      // A leading tab reloads, a patch of the row is stored, and the browser closes. Then a set of the
      // row changes, and two tabs are restored, one of which follows.
      it("keeps a joining page's newer set over a row stored after a reload of the leading tab", () => {
        const note = (point) =>
          LocalDatabase.noteCarriedPoint(point, "digest-1", 0, "p0");

        const restore = (records, cursor, leadsFromStore) =>
          LocalDatabase.restore(records, 5, cursor, leadsFromStore, "digest-1");

        const filled = {
          facts: {tags: ["g1"]},
          id: "n1",
          logSeq: 8,
          row: storedRow(),
          type: NOTE,
        };

        carry(row({tags: ["g1"]}), 10);
        note("10");
        restore([filled], place("8"), true);

        Deltas.apply(
          {
            patch_entity: {
              [NOTE]: [{$revisions: {likes: 300}, id: "n1", likes: 3}],
            },
          },
          {logSeq: 12},
        );

        const stored = LocalDatabase.records([`${NOTE} n1`]);

        assert.equal(stored[0].logSeq, 12);

        LocalDatabase.reset();
        LocalDatabase.adoptSyncTokensDigest("digest-1");

        carry(row({likes: 3, tags: ["g1", "g2"]}, {likes: 300}), 20);
        note("20");
        restore(stored, place("12"), false);

        assert.equal(held().likes, 3);
        assert.deepStrictEqual(tags(), ["g1", "g2"]);
      });

      describe("in a tab leading from a place that isn't past the page's render", () => {
        const restore = (stored, facts, queued) => {
          LocalDatabase.noteCarriedPoint("10", "digest-1");

          LocalDatabase.restore(
            [{facts, id: "n1", row: stored, type: NOTE}],
            5,
            place("5"),
            true,
            "digest-1",
            queued,
          );
        };

        // The page can count the move already, and the batch still adds it.
        it("puts the stored row whole when a queued batch moves a counter of it", () => {
          const stored = storedRow();

          carry(pageRow({likes: 2, tags: ["g1"]}, {likes: 200}));

          restore(stored, {tags: ["g1", "g2"]}, [
            {
              seq: 1,
              syncedWriteIndexes: [],
              writes: [
                {
                  attribute_ops: {likes: {increment: 1}},
                  entity_id: "n1",
                  entity_type: NOTE,
                  op: "update",
                },
              ],
            },
          ]);

          assert.deepStrictEqual(held(), stored);
          assert.deepStrictEqual(tags(), ["g1", "g2"]);
          assert.deepStrictEqual(LocalDatabase.carriedEntries(), []);
        });

        it("fills no set of a row made again since the stored version", () => {
          carry(pageRow({server_created_seq: 8}));
          const carried = held();

          restore(storedRow(), {tags: ["g1"]});

          assert.strictEqual(held(), carried);
          assert.isFalse(LocalDatabase.hasFacts(NOTE, "tags", "n1"));
        });
      });
    });

    describe("whose place isn't past the page's render", () => {
      for (const [name, seq] of [
        ["at", "100"],
        ["below", "99"],
      ]) {
        it(`leaves the page's row when the stored place's seq is ${name} its point`, () => {
          const carried = {id: "t1", title: "Ship it"};

          LocalDatabase.putRow(TASK, carried);
          LocalDatabase.noteCarriedPoint("100", "digest-1");

          LocalDatabase.restore(
            [record("t1", {title: "Draft copy"})],
            null,
            place(seq),
            true,
            "digest-1",
          );

          assert.strictEqual(LocalDatabase.baseRow(TASK, "t1"), carried);
        });
      }

      it("files a row only the store holds", () => {
        restoreUnderPage([record("t1", {title: "Draft copy"}, {tags: ["g1"]})]);

        assert.deepStrictEqual(LocalDatabase.baseRow(TASK, "t1"), {
          id: "t1",
          title: "Draft copy",
        });

        assert.deepStrictEqual(
          Array.from(LocalDatabase.baseTargetIds(TASK, "tags", "t1")),
          ["g1"],
        );
      });
    });

    describe("the noted point", () => {
      const restoreHeld = () => {
        LocalDatabase.putRow(TASK, {id: "t1", title: "Ship it"});

        LocalDatabase.restore(
          [record("t1", {title: "Draft copy"})],
          null,
          place("50"),
          true,
          "digest-1",
        );

        return LocalDatabase.baseRow(TASK, "t1").title;
      };

      it("is cleared by a reset", () => {
        LocalDatabase.noteCarriedPoint("100", "digest-1");
        LocalDatabase.reset();

        assert.equal(restoreHeld(), "Draft copy");
      });

      it("is used up by a restore", () => {
        LocalDatabase.noteCarriedPoint("100", "digest-1");
        LocalDatabase.restore([], null, place("50"), true, "digest-1");

        assert.equal(restoreHeld(), "Draft copy");
      });

      it("is unknown until a restore once a page came without one", () => {
        LocalDatabase.noteCarriedPoint(undefined, "digest-1");
        LocalDatabase.noteCarriedPoint("100", "digest-1");

        assert.equal(restoreHeld(), "Draft copy");
      });

      it("is read again after a restore that used up an unknown one", () => {
        LocalDatabase.noteCarriedPoint(null, "digest-1");
        LocalDatabase.restore([], null, place("50"), true, "digest-1");
        LocalDatabase.noteCarriedPoint("100", "digest-1");

        assert.equal(restoreHeld(), "Ship it");
      });

      it("is unknown until a restore once pages named different digests of the sync tokens", () => {
        LocalDatabase.noteCarriedPoint("100", "digest-2");
        LocalDatabase.noteCarriedPoint("100", "digest-1");
        LocalDatabase.noteCarriedPoint("100", "digest-1");

        assert.equal(restoreHeld(), "Draft copy");
      });

      for (const [name, clear] of [
        ["a reset", () => LocalDatabase.reset()],
        [
          "a restore",
          () => LocalDatabase.restore([], null, place("50"), true, "digest-1"),
        ],
      ]) {
        it(`can be under another digest of the sync tokens after ${name}`, () => {
          LocalDatabase.noteCarriedPoint("100", "digest-2");
          clear();
          LocalDatabase.noteCarriedPoint("100", "digest-1");

          assert.equal(restoreHeld(), "Ship it");
        });
      }
    });
  });

  describe("rebuildSeqOf()", () => {
    it("reads the seventh field", () => {
      assert.equal(LocalDatabase.rebuildSeqOf(`${place("12")}.34`), 34);
    });

    for (const [name, cursor] of [
      ["no place", null],
      ["a cursor naming no rebuild", place("12")],
      ["a seventh field that's empty", `${place("12")}.`],
      ["a seventh field that isn't digits", `${place("12")}.3a`],
      ["a cursor that isn't a string", 12],
    ]) {
      it(`answers 0 for ${name}`, () => {
        assert.equal(LocalDatabase.rebuildSeqOf(cursor), 0);
      });
    }
  });

  describe("syncedState()", () => {
    it("answers nothing complete before any marker has arrived", () => {
      assert.deepStrictEqual(LocalDatabase.syncedState(), {
        all: false,
        types: [],
      });
    });

    it("answers what has been marked so far", () => {
      LocalDatabase.markTypesSynced(["MyApp.Task", "MyApp.Project"]);
      LocalDatabase.markAllSynced();

      const state = LocalDatabase.syncedState();

      assert.isTrue(state.all);
      assert.sameMembers(state.types, ["MyApp.Project", "MyApp.Task"]);
    });
  });

  describe("vouchedRowKeys()", () => {
    const TASK = "MyApp.Task";

    it("answers every base row that no page carried", () => {
      LocalDatabase.putRow(TASK, {id: "t1", title: "from the stream"});
      LocalDatabase.putRow(TASK, {id: "t2", title: "from the page"});
      LocalDatabase.markCarried(TASK, "t2");

      assert.deepStrictEqual(Array.from(LocalDatabase.vouchedRowKeys()), [
        `${TASK} t1`,
      ]);
    });

    it("answers the rows of every type it holds", () => {
      LocalDatabase.putRow(TASK, {id: "t1", title: "a task"});
      LocalDatabase.putRow("MyApp.Project", {id: "p1", name: "a project"});

      assert.sameMembers(Array.from(LocalDatabase.vouchedRowKeys()), [
        "MyApp.Project p1",
        `${TASK} t1`,
      ]);
    });

    it("answers a row again once it is unmarked", () => {
      LocalDatabase.putRow(TASK, {id: "t1", title: "from the page"});
      LocalDatabase.markCarried(TASK, "t1");
      LocalDatabase.unmarkCarried(TASK, "t1");

      assert.deepStrictEqual(Array.from(LocalDatabase.vouchedRowKeys()), [
        `${TASK} t1`,
      ]);
    });

    it("answers nothing for a database holding nothing", () => {
      assert.deepStrictEqual(Array.from(LocalDatabase.vouchedRowKeys()), []);
    });
  });

  describe("carriedEntries()", () => {
    it("returns the rows marked as arrived with a page", () => {
      LocalDatabase.markCarried("MyApp.Task", "t1");
      LocalDatabase.markCarried("MyApp.Project", "p1");

      assert.sameDeepMembers(LocalDatabase.carriedEntries(), [
        ["MyApp.Task", "t1"],
        ["MyApp.Project", "p1"],
      ]);
    });

    it("returns nothing once a row is unmarked", () => {
      LocalDatabase.markCarried("MyApp.Task", "t1");
      LocalDatabase.unmarkCarried("MyApp.Task", "t1");

      assert.deepEqual(LocalDatabase.carriedEntries(), []);
    });

    it("returns a row whose id was unmarked under another type", () => {
      LocalDatabase.markCarried("MyApp.Task", "t1");
      LocalDatabase.unmarkCarried("MyApp.Project", "t1");

      assert.deepEqual(LocalDatabase.carriedEntries(), [["MyApp.Task", "t1"]]);
    });
  });

  describe("the final point", () => {
    const TASK = "MyApp.Task";

    const row = (id, created, updated) => ({
      id,
      server_created_seq: created,
      server_updated_seq: updated,
      title: "Draft copy",
    });

    const hold = (item) =>
      LocalDatabase.putRow(TASK, LocalDatabase.holdNumbers(TASK, item));

    const carryRow = (item) =>
      LocalDatabase.putRow(TASK, LocalDatabase.carryNumbers(TASK, item));

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [TASK]: {
            attributes: {
              id: "id",
              server_created_seq: "integer",
              server_updated_seq: "integer",
              title: "string",
            },
            relationships: {},
            serverOnly: [],
          },
        },
      };

      Model.reset();
    });

    afterEach(() => {
      delete globalThis.Hologram.sync;
      Model.reset();
    });

    it("is null until the server tells one", () => {
      assert.isNull(LocalDatabase.finalSeq());
    });

    // The point a fill's marker gives its type, which numbers of other types don't reach.
    describe("raiseTypeFinal()", () => {
      const NOTE = "MyApp.Note";

      const created = (type, id) =>
        LocalDatabase.baseRow(type, id).server_created_seq;

      const holdNote = (item) =>
        LocalDatabase.putRow(NOTE, LocalDatabase.holdNumbers(NOTE, item));

      beforeEach(() => {
        Model.reset();

        globalThis.Hologram.sync.model[NOTE] =
          globalThis.Hologram.sync.model[TASK];
      });

      it("files the waiting numbers of the given types, and only those", () => {
        hold(row("t1", 80, 80));
        holdNote(row("n1", 80, 80));

        LocalDatabase.raiseTypeFinal([TASK], 100);

        assert.equal(created(TASK, "t1"), 80);
        assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
        assert.isNull(created(NOTE, "n1"));
        assert.isNull(LocalDatabase.finalSeq());
      });

      it("files a number of the type at or below the point as it comes", () => {
        LocalDatabase.raiseTypeFinal([TASK], 100);

        hold(row("t1", 100, 100));
        hold(row("t2", 101, 101));
        holdNote(row("n1", 90, 90));

        assert.equal(created(TASK, "t1"), 100);
        assert.isNull(created(TASK, "t2"));
        assert.isNull(created(NOTE, "n1"));
      });

      it("keeps the point every type has for the type", () => {
        LocalDatabase.raiseFinal(50);
        LocalDatabase.raiseTypeFinal([TASK], 40);

        hold(row("t1", 45, 45));

        assert.equal(created(TASK, "t1"), 45);
      });

      it("keeps the highest point it was told for the type", () => {
        LocalDatabase.raiseTypeFinal([TASK], 100);
        LocalDatabase.raiseTypeFinal([TASK], 90);
        LocalDatabase.raiseTypeFinal([TASK], null);

        hold(row("t1", 95, 95));

        assert.equal(created(TASK, "t1"), 95);
      });

      it("takes a page's number of the type at or below the point as final", () => {
        LocalDatabase.raiseTypeFinal([TASK], 100);

        const filed = LocalDatabase.carryNumbers(TASK, row("t1", 90, 90));
        const note = LocalDatabase.carryNumbers(NOTE, row("n1", 90, 90));

        assert.equal(filed.server_created_seq, 90);
        assert.isNull(note.server_created_seq);
      });

      for (const [name, end] of [
        ["the marker for everything", () => LocalDatabase.markAllSynced()],
        ["a refill", () => LocalDatabase.beginRefill()],
        ["a lost digest of the sync tokens", () => LocalDatabase.forgetFinal()],
        [
          "the store's point taken up",
          () => LocalDatabase.takeStoredFinal(null),
        ],
        ["a reset", () => LocalDatabase.reset()],
      ]) {
        it(`drops the type's point on ${name}`, () => {
          LocalDatabase.raiseTypeFinal([TASK], 100);

          end();

          hold(row("t1", 90, 90));

          assert.isNull(created(TASK, "t1"));
        });
      }
    });

    it("files the waiting numbers the point reaches, and only those", () => {
      LocalDatabase.raiseFinal(10);

      hold(row("t1", 12, 12));
      hold(row("t2", 15, 15));

      LocalDatabase.raiseFinal(13);

      assert.equal(LocalDatabase.finalSeq(), 13);
      assert.equal(LocalDatabase.baseRow(TASK, "t1").server_created_seq, 12);
      assert.equal(LocalDatabase.baseRow(TASK, "t1").server_updated_seq, 12);
      assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));

      assert.isNull(LocalDatabase.baseRow(TASK, "t2").server_created_seq);
      assert.isNotNull(LocalDatabase.waitingNumbers(TASK, "t2"));
    });

    it("files a waiting number on a copy of the row", () => {
      LocalDatabase.raiseFinal(10);

      hold(row("t1", 12, 12));

      const handed = LocalDatabase.baseRow(TASK, "t1");

      LocalDatabase.raiseFinal(12);

      assert.isNull(handed.server_created_seq);
      assert.notStrictEqual(LocalDatabase.baseRow(TASK, "t1"), handed);
    });

    it("files a big waiting number as a big integer", () => {
      LocalDatabase.raiseFinal(10);

      hold(row("t1", "9007199254740993", "9007199254740993"));

      LocalDatabase.raiseFinal("9007199254740993");

      assert.strictEqual(
        LocalDatabase.baseRow(TASK, "t1").server_created_seq,
        9007199254740993n,
      );
    });

    it("keeps the highest point it was told", () => {
      LocalDatabase.raiseFinal(20);
      LocalDatabase.raiseFinal(15);
      LocalDatabase.raiseFinal(null);

      assert.equal(LocalDatabase.finalSeq(), 20);
    });

    it("files nothing for a point below the one it holds", () => {
      LocalDatabase.raiseFinal(20);

      hold(row("t1", 25, 25));

      LocalDatabase.raiseFinal(15);

      assert.isNull(LocalDatabase.baseRow(TASK, "t1").server_created_seq);
    });

    it("drops the own flag once the created number is filed", () => {
      LocalDatabase.raiseFinal(10);

      hold({...row("t1", 12, 14), $own: true});

      LocalDatabase.raiseFinal(12);

      assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
        numbers: {server_updated_seq: 14},
        own: false,
      });
    });

    it("forgets the point, the waiting numbers and the rows' numbers", () => {
      LocalDatabase.raiseFinal(10);

      hold(row("t1", 5, 5));
      hold(row("t1", 5, 12));

      LocalDatabase.forgetFinal();

      assert.isNull(LocalDatabase.finalSeq());
      assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));

      assert.deepStrictEqual(LocalDatabase.baseRow(TASK, "t1"), {
        ...row("t1", 5, 5),
        server_created_seq: null,
        server_updated_seq: null,
      });
    });

    it("forgets a row's numbers on a copy of the row", () => {
      LocalDatabase.raiseFinal(10);

      hold(row("t1", 5, 5));

      const handed = LocalDatabase.baseRow(TASK, "t1");

      LocalDatabase.forgetFinal();

      assert.equal(handed.server_created_seq, 5);
      assert.notStrictEqual(LocalDatabase.baseRow(TASK, "t1"), handed);
    });

    it("leaves a row that holds no numbers as it is", () => {
      LocalDatabase.putRow(TASK, {id: "t1", title: "Draft copy"});

      const handed = LocalDatabase.baseRow(TASK, "t1");

      LocalDatabase.forgetFinal();

      assert.strictEqual(LocalDatabase.baseRow(TASK, "t1"), handed);
    });

    it("forgets the digest of the sync tokens with the point", () => {
      LocalDatabase.adoptSyncTokensDigest("digest-1");
      LocalDatabase.forgetFinal();

      assert.isNull(LocalDatabase.syncTokensDigest());
    });

    it("is dropped by a reset, with the waiting numbers", () => {
      LocalDatabase.raiseFinal(10);

      hold(row("t1", 12, 12));

      LocalDatabase.reset();

      assert.isNull(LocalDatabase.finalSeq());
      assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
    });

    it("is kept by a refill, with the waiting numbers", () => {
      LocalDatabase.raiseFinal(10);

      hold(row("t1", 12, 12));

      LocalDatabase.beginRefill();

      assert.equal(LocalDatabase.finalSeq(), 10);
      assert.isNotNull(LocalDatabase.waitingNumbers(TASK, "t1"));
    });

    it("hands a row's waiting numbers to its record", () => {
      LocalDatabase.raiseFinal(10);

      hold({...row("t1", 12, 12), $own: true});

      const [record] = LocalDatabase.records([`${TASK} t1`]);

      assert.deepStrictEqual(record.waiting, {
        numbers: {server_created_seq: 12, server_updated_seq: 12},
        own: true,
      });

      assert.isNull(record.row.server_created_seq);
    });

    it("hands a record no waiting numbers for a row that waits for none", () => {
      LocalDatabase.raiseFinal(12);

      hold(row("t1", 12, 12));

      assert.notProperty(LocalDatabase.records([`${TASK} t1`])[0], "waiting");
    });

    it("holds a restored row's numbers back again", () => {
      LocalDatabase.restore(
        [
          {
            facts: {},
            id: "t1",
            row: row("t1", 5, 8),
            type: TASK,
            waiting: {numbers: {server_updated_seq: 15}, own: false},
          },
        ],
        10,
      );

      assert.equal(LocalDatabase.finalSeq(), 10);
      assert.equal(LocalDatabase.baseRow(TASK, "t1").server_updated_seq, 8);

      assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
        numbers: {server_updated_seq: 15},
        own: false,
      });
    });

    it("files a restored waiting number the restored point reaches", () => {
      LocalDatabase.restore(
        [
          {
            facts: {},
            id: "t1",
            row: row("t1", 5, 8),
            type: TASK,
            waiting: {numbers: {server_updated_seq: 15}, own: false},
          },
        ],
        15,
      );

      assert.equal(LocalDatabase.baseRow(TASK, "t1").server_updated_seq, 15);
      assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
    });

    // A frame naming no place is stored with its rows filed under the point held then, and the
    // point stored with them is the one written with the last place.
    it("holds a restored row's number above the restored point back", () => {
      LocalDatabase.restore(
        [{facts: {}, id: "t1", row: row("t1", 5, 15), type: TASK}],
        10,
      );

      assert.equal(LocalDatabase.baseRow(TASK, "t1").server_created_seq, 5);
      assert.isNull(LocalDatabase.baseRow(TASK, "t1").server_updated_seq);

      assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
        numbers: {server_updated_seq: 15},
        own: false,
      });
    });

    it("keeps a restored row's newer waiting number over the one it holds above the point", () => {
      LocalDatabase.restore(
        [
          {
            facts: {},
            id: "t1",
            row: row("t1", 12, 15),
            type: TASK,
            waiting: {numbers: {server_updated_seq: 18}, own: false},
          },
        ],
        10,
      );

      assert.isNull(LocalDatabase.baseRow(TASK, "t1").server_created_seq);
      assert.isNull(LocalDatabase.baseRow(TASK, "t1").server_updated_seq);

      assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
        numbers: {server_created_seq: 12, server_updated_seq: 18},
        own: false,
      });
    });

    it("leaves the numbers of a row the page brought above the restored point alone", () => {
      LocalDatabase.putRow(TASK, row("t1", 5, 15));

      restoreUnderPage(
        [{facts: {}, id: "t1", row: row("t1", 5, 8), type: TASK}],
        10,
      );

      assert.equal(LocalDatabase.baseRow(TASK, "t1").server_updated_seq, 15);
      assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
    });

    // A row the page brought holds its own version's numbers, and a stored number can be another
    // version's.
    it("takes no number a held row holds none for from the stored row", () => {
      LocalDatabase.putRow(TASK, row("t1", null, null));

      restoreUnderPage(
        [{facts: {}, id: "t1", row: row("t1", 5, 8), type: TASK}],
        10,
      );

      assert.isNull(LocalDatabase.baseRow(TASK, "t1").server_created_seq);
      assert.isNull(LocalDatabase.baseRow(TASK, "t1").server_updated_seq);
      assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
    });

    it("takes no stored waiting number newer than a held row's", () => {
      LocalDatabase.putRow(TASK, row("t1", 5, 8));

      restoreUnderPage(
        [
          {
            facts: {},
            id: "t1",
            row: row("t1", 5, 8),
            type: TASK,
            waiting: {numbers: {server_updated_seq: 15}, own: false},
          },
        ],
        10,
      );

      LocalDatabase.raiseFinal(15);

      assert.equal(LocalDatabase.baseRow(TASK, "t1").server_updated_seq, 8);
      assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
    });

    it("takes no stored waiting number older than the one a held row waits for", () => {
      LocalDatabase.adoptSyncTokensDigest("digest-1");

      LocalDatabase.putRow(
        TASK,
        LocalDatabase.carryNumbers(
          TASK,
          {...row("t1", 5, null), $waiting: {server_updated_seq: 20}},
          "digest-1",
        ),
      );

      restoreUnderPage(
        [
          {
            facts: {},
            id: "t1",
            row: row("t1", 5, 8),
            type: TASK,
            waiting: {numbers: {server_updated_seq: 14}, own: false},
          },
        ],
        10,
      );

      LocalDatabase.raiseFinal(14);

      assert.isNull(LocalDatabase.baseRow(TASK, "t1").server_updated_seq);

      assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
        numbers: {server_updated_seq: 20},
        own: false,
      });
    });

    it("takes no stored shown number into a held row", () => {
      LocalDatabase.putRow(TASK, row("t1", 5, null));

      restoreUnderPage(
        [
          {
            facts: {},
            id: "t1",
            row: row("t1", 5, 8),
            type: TASK,
            waiting: {
              numbers: {},
              own: false,
              shown: {server_updated_seq: 15},
            },
          },
        ],
        10,
      );

      assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
    });

    it("takes the stored own flag into a held row whose hidden created number waits", () => {
      LocalDatabase.adoptSyncTokensDigest("digest-1");

      LocalDatabase.putRow(
        TASK,
        LocalDatabase.carryNumbers(
          TASK,
          {
            ...row("t1", null, null),
            $waiting: {server_created_seq: 12, server_updated_seq: 12},
          },
          "digest-1",
        ),
      );

      restoreUnderPage(
        [
          {
            facts: {},
            id: "t1",
            row: row("t1", null, null),
            type: TASK,
            waiting: {
              numbers: {server_created_seq: 12, server_updated_seq: 12},
              own: true,
            },
          },
        ],
        10,
      );

      assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
        numbers: {server_created_seq: 12, server_updated_seq: 12},
        own: true,
      });
    });

    it("drops the stored own flag of a held row whose created number waits for nothing", () => {
      LocalDatabase.putRow(TASK, row("t1", null, null));

      restoreUnderPage(
        [
          {
            facts: {},
            id: "t1",
            row: row("t1", null, null),
            type: TASK,
            waiting: {
              numbers: {server_created_seq: 12, server_updated_seq: 12},
              own: true,
            },
          },
        ],
        10,
      );

      assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
    });

    it("takes up a stored row with the numbers the store says it waits for", () => {
      LocalDatabase.raiseFinal(30);

      hold(row("t1", 25, 25));
      hold(row("t1", 25, 40));

      LocalDatabase.takeStoredFinal(10);

      LocalDatabase.putStored(TASK, row("t1", null, null), {
        numbers: {server_created_seq: 12},
        own: true,
      });

      assert.equal(LocalDatabase.finalSeq(), 10);
      assert.isNull(LocalDatabase.baseRow(TASK, "t1").server_created_seq);

      assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
        numbers: {server_created_seq: 12},
        own: true,
      });
    });

    it("holds a stored row's number above the store's point back", () => {
      LocalDatabase.takeStoredFinal(10);
      LocalDatabase.putStored(TASK, row("t1", 5, 15), null);

      assert.isNull(LocalDatabase.baseRow(TASK, "t1").server_updated_seq);

      assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
        numbers: {server_updated_seq: 15},
        own: false,
      });
    });

    // A take-up puts every stored row, so each one settles only itself: settling the whole
    // waiting list per row would read rows times entries.
    it("settles only the stored row it puts", () => {
      LocalDatabase.takeStoredFinal(10);

      const baseRow = sinon.spy(LocalDatabase, "baseRow");

      try {
        for (let i = 0; i < 100; i++) {
          LocalDatabase.putStored(TASK, row(`t${i}`, 15, 15), null);
        }

        assert.isBelow(baseRow.callCount, 1000);
      } finally {
        baseRow.restore();
      }

      assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t0"), {
        numbers: {server_created_seq: 15, server_updated_seq: 15},
        own: false,
      });
    });

    it("files a number the page showed that the store's point reaches", () => {
      LocalDatabase.carryNumbers(TASK, row("t1", 8, 8));
      LocalDatabase.putRow(TASK, row("t1", null, null));

      LocalDatabase.takeStoredFinal(10);

      assert.equal(LocalDatabase.baseRow(TASK, "t1").server_created_seq, 8);
    });

    it("files a stored row's waiting number the store's point reaches", () => {
      LocalDatabase.takeStoredFinal(12);

      LocalDatabase.putStored(TASK, row("t1", null, null), {
        numbers: {server_created_seq: 12},
        own: true,
      });

      assert.equal(LocalDatabase.baseRow(TASK, "t1").server_created_seq, 12);
      assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
    });

    it("keeps a carried row's numbers above the point beside it as shown", () => {
      LocalDatabase.raiseFinal(10);

      const filed = LocalDatabase.carryNumbers(TASK, row("t1", 12, 14));

      assert.isNull(filed.server_created_seq);
      assert.isNull(filed.server_updated_seq);

      assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
        numbers: {},
        own: false,
        shown: {server_created_seq: 12, server_updated_seq: 14},
      });
    });

    it("carries a row's numbers the point reaches as they came", () => {
      LocalDatabase.raiseFinal(12);

      const filed = LocalDatabase.carryNumbers(TASK, row("t1", 11, 12));

      assert.equal(filed.server_created_seq, 11);
      assert.equal(filed.server_updated_seq, 12);
      assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
    });

    // The held row's values aren't the page's version, so the page's numbers aren't its own.
    it("takes no number a page showed into a held row", () => {
      LocalDatabase.raiseFinal(10);

      hold(row("t1", 5, 8));

      LocalDatabase.carryNumbers(TASK, row("t1", 5, 14));

      assert.equal(LocalDatabase.baseRow(TASK, "t1").server_updated_seq, 8);
      assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
    });

    it("keeps the newest number a page showed", () => {
      LocalDatabase.raiseFinal(10);

      LocalDatabase.carryNumbers(TASK, row("t1", 12, 14));
      LocalDatabase.carryNumbers(TASK, row("t1", 12, 13));

      assert.equal(
        LocalDatabase.waitingNumbers(TASK, "t1").shown.server_updated_seq,
        14,
      );
    });

    it("files a shown number the point reaches", () => {
      LocalDatabase.raiseFinal(10);

      carryRow(row("t1", 12, 15));

      LocalDatabase.raiseFinal(20);

      assert.equal(LocalDatabase.baseRow(TASK, "t1").server_created_seq, 12);
      assert.equal(LocalDatabase.baseRow(TASK, "t1").server_updated_seq, 15);
      assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
    });

    // The stream's row is a newer version than the page's, which the page's number isn't of.
    it("drops a shown number once a stream patch brings another version", () => {
      LocalDatabase.raiseFinal(10);

      carryRow(row("t1", 5, 14));

      Deltas.apply({
        patch_entity: {[TASK]: [{id: "t1", server_updated_seq: 16}]},
      });

      LocalDatabase.raiseFinal(14);

      assert.isNull(LocalDatabase.baseRow(TASK, "t1").server_updated_seq);

      assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
        numbers: {server_updated_seq: 16},
        own: false,
      });
    });

    it("drops a shown number once a stream put brings another version", () => {
      LocalDatabase.raiseFinal(10);

      carryRow(row("t1", 12, 14));
      hold(row("t1", 12, 16));

      assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
        numbers: {server_created_seq: 12, server_updated_seq: 16},
        own: false,
        shown: {server_created_seq: 12},
      });
    });

    it("keeps a shown number the stream's row has too", () => {
      LocalDatabase.raiseFinal(10);

      carryRow(row("t1", 5, 14));
      hold(row("t1", 5, "14"));

      assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
        numbers: {server_updated_seq: "14"},
        own: false,
        shown: {server_updated_seq: 14},
      });
    });

    it("hands a row's shown numbers to its record and takes them back", () => {
      LocalDatabase.raiseFinal(10);

      carryRow(row("t1", 5, 14));

      const [record] = LocalDatabase.records([`${TASK} t1`]);

      assert.deepStrictEqual(record.waiting, {
        numbers: {},
        own: false,
        shown: {server_updated_seq: 14},
      });

      LocalDatabase.reset();
      LocalDatabase.restore([record], 10);

      assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
        numbers: {},
        own: false,
        shown: {server_updated_seq: 14},
      });
    });

    it("keeps a row's shown numbers when the store's copy of the version is taken up", () => {
      LocalDatabase.raiseFinal(10);

      carryRow(row("t1", 5, 14));

      LocalDatabase.takeStoredFinal(10);
      LocalDatabase.putStored(TASK, row("t1", 5, 14), null);

      assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
        numbers: {server_updated_seq: 14},
        own: false,
        shown: {server_updated_seq: 14},
      });
    });

    it("keeps a shown number the store's copy waits for", () => {
      LocalDatabase.raiseFinal(10);

      carryRow(row("t1", 5, 14));

      LocalDatabase.takeStoredFinal(10);

      LocalDatabase.putStored(TASK, row("t1", 5, null), {
        numbers: {server_updated_seq: 14},
        own: false,
      });

      assert.equal(
        LocalDatabase.waitingNumbers(TASK, "t1").shown.server_updated_seq,
        14,
      );
    });

    it("drops a row's shown numbers when the store's copy is another version", () => {
      LocalDatabase.raiseFinal(10);

      carryRow(row("t1", 5, 14));

      LocalDatabase.takeStoredFinal(10);
      LocalDatabase.putStored(TASK, row("t1", 5, 16), null);

      assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
        numbers: {server_updated_seq: 16},
        own: false,
      });
    });

    it("moves a carried row's numbers above a lower stored point beside it", () => {
      LocalDatabase.raiseFinal(20);

      LocalDatabase.putRow(
        TASK,
        LocalDatabase.carryNumbers(TASK, row("t1", 12, 15)),
      );

      LocalDatabase.markCarried(TASK, "t1");

      LocalDatabase.takeStoredFinal(12);

      const held = LocalDatabase.baseRow(TASK, "t1");

      assert.equal(held.server_created_seq, 12);
      assert.isNull(held.server_updated_seq);

      assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
        numbers: {},
        own: false,
        shown: {server_updated_seq: 15},
      });
    });

    it("leaves the numbers of a row a page didn't carry to the store", () => {
      LocalDatabase.raiseFinal(20);

      hold(row("t1", 12, 15));

      LocalDatabase.takeStoredFinal(12);

      assert.equal(LocalDatabase.baseRow(TASK, "t1").server_updated_seq, 15);
      assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
    });

    describe("adoptSyncTokensDigest()", () => {
      const carry = (item) =>
        Deltas.apply({put_entity: {[TASK]: [item]}}, {insertOnly: true});

      it("keeps the point and the numbers for the digest held", () => {
        LocalDatabase.adoptSyncTokensDigest("digest-1");
        LocalDatabase.raiseFinal(10);

        hold(row("t1", 5, 5));
        hold(row("t1", 5, 12));

        LocalDatabase.adoptSyncTokensDigest("digest-1");

        assert.equal(LocalDatabase.syncTokensDigest(), "digest-1");
        assert.equal(LocalDatabase.finalSeq(), 10);
        assert.equal(LocalDatabase.baseRow(TASK, "t1").server_updated_seq, 5);

        assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
          numbers: {server_updated_seq: 12},
          own: false,
        });
      });

      it("forgets the point and the numbers taken under another digest", () => {
        LocalDatabase.adoptSyncTokensDigest("digest-1");
        LocalDatabase.raiseFinal(10);

        hold(row("t1", 5, 5));
        hold(row("t1", 5, 12));

        LocalDatabase.adoptSyncTokensDigest("digest-2");

        assert.equal(LocalDatabase.syncTokensDigest(), "digest-2");
        assert.isNull(LocalDatabase.finalSeq());
        assert.isNull(LocalDatabase.baseRow(TASK, "t1").server_updated_seq);
        assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
      });

      for (const [name, raise] of [
        ["a point", () => LocalDatabase.raiseFinal(10)],
        ["a type's point", () => LocalDatabase.raiseTypeFinal([TASK], 10)],
      ]) {
        it(`forgets ${name} held under a digest not known`, () => {
          raise();
          hold(row("t1", 5, 5));

          LocalDatabase.adoptSyncTokensDigest("digest-1");

          assert.equal(LocalDatabase.syncTokensDigest(), "digest-1");
          assert.isNull(LocalDatabase.finalSeq());
          assert.isNull(LocalDatabase.baseRow(TASK, "t1").server_updated_seq);

          hold(row("t2", 5, 5));

          assert.isNull(LocalDatabase.baseRow(TASK, "t2").server_updated_seq);
        });
      }

      it("drops only the hidden numbers when no digest and no point is held", () => {
        carry({...row("t1", 5, null), $waiting: {server_updated_seq: 8}});
        carry({...row("t2", null, null), $waiting: {server_updated_seq: 9}});

        LocalDatabase.adoptSyncTokensDigest("digest-1");

        assert.equal(LocalDatabase.syncTokensDigest(), "digest-1");

        assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
          numbers: {},
          own: false,
          shown: {server_created_seq: 5},
        });

        assert.isNull(LocalDatabase.waitingNumbers(TASK, "t2"));
      });

      it("ends the own flag with the hidden numbers", () => {
        carry(row("t1", 12, null));
        hold({...row("t1", 12, 14), $own: true});

        assert.isTrue(LocalDatabase.waitingNumbers(TASK, "t1").own);

        LocalDatabase.adoptSyncTokensDigest("digest-1");

        assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
          numbers: {},
          own: false,
          shown: {server_created_seq: 12},
        });
      });

      for (const syncTokensDigest of [null, undefined]) {
        it(`keeps the digest held, its point and its numbers for ${syncTokensDigest}`, () => {
          LocalDatabase.adoptSyncTokensDigest("digest-1");
          LocalDatabase.raiseFinal(10);

          hold(row("t1", 5, 5));
          hold(row("t1", 5, 12));

          LocalDatabase.adoptSyncTokensDigest(syncTokensDigest);

          assert.equal(LocalDatabase.syncTokensDigest(), "digest-1");
          assert.equal(LocalDatabase.finalSeq(), 10);
          assert.equal(LocalDatabase.baseRow(TASK, "t1").server_updated_seq, 5);

          assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
            numbers: {server_updated_seq: 12},
            own: false,
          });
        });

        it(`keeps the numbers taken under a digest not known for ${syncTokensDigest}`, () => {
          carry({...row("t1", 5, null), $waiting: {server_updated_seq: 8}});

          LocalDatabase.adoptSyncTokensDigest(syncTokensDigest);

          assert.isNull(LocalDatabase.syncTokensDigest());

          assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
            numbers: {server_updated_seq: 8},
            own: false,
            shown: {server_created_seq: 5},
          });
        });
      }
    });

    describe("the digest of the sync tokens a store names", () => {
      const stored = (id, waiting) => ({
        facts: {},
        id,
        row: row(id, 5, 8),
        type: TASK,
        waiting: {numbers: waiting, own: false},
      });

      const restore = (syncTokensDigest) =>
        LocalDatabase.restore(
          [stored("t1", {server_updated_seq: 15})],
          10,
          "100.7.1700000000000000",
          true,
          syncTokensDigest,
        );

      // A page naming the digest held, whose row waits for a number.
      const carry = () => {
        LocalDatabase.adoptSyncTokensDigest("digest-1");
        LocalDatabase.raiseFinal(6);

        Deltas.apply(
          {put_entity: {[TASK]: [row("t2", 5, 14)]}},
          {insertOnly: true},
        );
      };

      it("keeps the point and the numbers held, restored under the same digest", () => {
        carry();
        restore("digest-1");

        assert.equal(LocalDatabase.syncTokensDigest(), "digest-1");
        assert.equal(LocalDatabase.finalSeq(), 10);
        assert.equal(LocalDatabase.baseRow(TASK, "t2").server_created_seq, 5);

        assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t2"), {
          numbers: {},
          own: false,
          shown: {server_updated_seq: 14},
        });

        assert.equal(LocalDatabase.baseRow(TASK, "t1").server_updated_seq, 8);

        assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
          numbers: {server_updated_seq: 15},
          own: false,
        });
      });

      it("forgets the point and the numbers held, restored under another digest", () => {
        carry();
        LocalDatabase.raiseFinal(1000);
        restore("digest-2");

        assert.equal(LocalDatabase.syncTokensDigest(), "digest-2");
        assert.equal(LocalDatabase.finalSeq(), 10);
        assert.isNull(LocalDatabase.baseRow(TASK, "t2").server_created_seq);
        assert.isNull(LocalDatabase.waitingNumbers(TASK, "t2"));

        assert.equal(LocalDatabase.baseRow(TASK, "t1").server_updated_seq, 8);

        assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
          numbers: {server_updated_seq: 15},
          own: false,
        });
      });

      it("keeps the digest, the point and the numbers held for a store naming none", () => {
        carry();
        restore(null);

        assert.equal(LocalDatabase.syncTokensDigest(), "digest-1");
        assert.equal(LocalDatabase.finalSeq(), 10);
        assert.equal(LocalDatabase.baseRow(TASK, "t2").server_created_seq, 5);
      });

      // A store mid-download holds rows and no place or point.
      it("keeps the hidden numbers of rows stored mid-download when their digest is named again", () => {
        LocalDatabase.restore(
          [stored("t1", {server_updated_seq: 15})],
          null,
          null,
          false,
          "digest-1",
        );

        const before = LocalDatabase.waitingNumbers(TASK, "t1");

        assert.equal(before.numbers.server_updated_seq, 15);

        LocalDatabase.adoptSyncTokensDigest("digest-1");

        assert.deepStrictEqual(
          LocalDatabase.waitingNumbers(TASK, "t1"),
          before,
        );

        LocalDatabase.raiseFinal(20);

        assert.equal(LocalDatabase.baseRow(TASK, "t1").server_updated_seq, 15);
      });

      it("drops the hidden numbers of rows stored mid-download when another digest is named", () => {
        LocalDatabase.restore(
          [stored("t1", {server_updated_seq: 15})],
          null,
          null,
          false,
          "digest-1",
        );

        LocalDatabase.adoptSyncTokensDigest("digest-2");
        LocalDatabase.raiseFinal(20);

        assert.isNull(LocalDatabase.baseRow(TASK, "t1").server_updated_seq);
        assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
      });
    });

    describe("the digest of the sync tokens a page names", () => {
      const carried = (syncTokensDigest) => {
        const filed = LocalDatabase.carryNumbers(
          TASK,
          {...row("t1", 5, 14), $waiting: {server_updated_seq: 16}},
          syncTokensDigest,
        );

        return {filed, waiting: LocalDatabase.waitingNumbers(TASK, "t1")};
      };

      beforeEach(() => {
        LocalDatabase.adoptSyncTokensDigest("digest-1");
        LocalDatabase.raiseFinal(10);
      });

      it("takes the numbers of a page naming the digest held", () => {
        const {filed, waiting} = carried("digest-1");

        assert.equal(filed.server_created_seq, 5);
        assert.isNull(filed.server_updated_seq);

        assert.deepStrictEqual(waiting, {
          numbers: {server_updated_seq: 16},
          own: false,
          shown: {server_updated_seq: 14},
        });
      });

      it("takes no number of a page naming another digest", () => {
        const {filed, waiting} = carried("digest-2");

        assert.deepStrictEqual(filed, row("t1", null, null));
        assert.isNull(waiting);
      });

      it("leaves a held row and its numbers alone for a page naming another digest", () => {
        hold(row("t1", 5, 12));

        const {waiting} = carried("digest-2");

        assert.equal(LocalDatabase.baseRow(TASK, "t1").server_created_seq, 5);

        assert.deepStrictEqual(waiting, {
          numbers: {server_updated_seq: 12},
          own: false,
        });
      });

      it("takes only the shown numbers of a page naming no digest", () => {
        const {filed, waiting} = carried(null);

        assert.equal(filed.server_created_seq, 5);
        assert.isNull(filed.server_updated_seq);

        assert.deepStrictEqual(waiting, {
          numbers: {},
          own: false,
          shown: {server_updated_seq: 14},
        });
      });
    });

    // The numbers a page's render hid because they weren't final under its limit, which its row
    // carries beside its data.
    describe("a page row's hidden numbers", () => {
      const hidden = (id, waiting) =>
        Object.assign(row(id, null, null), {$waiting: waiting});

      const carry = (item) =>
        Deltas.apply({put_entity: {[TASK]: [item]}}, {insertOnly: true});

      // A reload's page is applied before the store is restored, so no point is held yet, and the
      // stored place can be past the hidden numbers, so catch-up never sends the row again.
      it("files them once a reload restores a point that reaches them", () => {
        LocalDatabase.adoptSyncTokensDigest("digest-1");

        Deltas.apply(
          {
            put_entity: {
              [TASK]: [
                hidden("t1", {server_created_seq: 5, server_updated_seq: 8}),
              ],
            },
          },
          {insertOnly: true, syncTokensDigest: "digest-1"},
        );

        restoreUnderPage(
          [{facts: {}, id: "t1", row: row("t1", 5, 8), type: TASK}],
          10,
        );

        const held = LocalDatabase.baseRow(TASK, "t1");

        assert.equal(held.server_created_seq, 5);
        assert.equal(held.server_updated_seq, 8);
        assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
      });

      it("files one the point reaches straight into the row", () => {
        LocalDatabase.raiseFinal(10);

        carry(hidden("t1", {server_updated_seq: 8}));

        assert.equal(LocalDatabase.baseRow(TASK, "t1").server_updated_seq, 8);
        assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
      });

      it("holds one above the point back until the point reaches it", () => {
        LocalDatabase.raiseFinal(10);

        carry(hidden("t1", {server_updated_seq: 12}));

        assert.isNull(LocalDatabase.baseRow(TASK, "t1").server_updated_seq);

        assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
          numbers: {server_updated_seq: 12},
          own: false,
        });

        LocalDatabase.raiseFinal(12);

        assert.equal(LocalDatabase.baseRow(TASK, "t1").server_updated_seq, 12);
        assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
      });

      // The page's number is the one of the version it carries, whatever else waits.
      it("replaces a number already waiting for the field", () => {
        LocalDatabase.raiseFinal(10);

        LocalDatabase.holdNumbers(TASK, row("t1", 5, 15));

        LocalDatabase.carryNumbers(
          TASK,
          hidden("t1", {server_updated_seq: 12}),
        );

        assert.equal(
          LocalDatabase.waitingNumbers(TASK, "t1").numbers.server_updated_seq,
          12,
        );
      });

      it("give way to a newer number a stream put brings", () => {
        LocalDatabase.raiseFinal(10);

        carry(hidden("t1", {server_updated_seq: 12}));
        hold(row("t1", 5, 15));

        assert.equal(
          LocalDatabase.waitingNumbers(TASK, "t1").numbers.server_updated_seq,
          15,
        );
      });

      it("give way to a newer number a stream patch brings", () => {
        LocalDatabase.raiseFinal(10);

        carry(hidden("t1", {server_updated_seq: 12}));

        Deltas.apply({
          patch_entity: {[TASK]: [{id: "t1", server_updated_seq: 15}]},
        });

        assert.isNull(LocalDatabase.baseRow(TASK, "t1").server_updated_seq);

        assert.equal(
          LocalDatabase.waitingNumbers(TASK, "t1").numbers.server_updated_seq,
          15,
        );
      });

      // The page's row is put over by the store's, which brings its own version's numbers.
      it("go when a tab takes up the store's copy", () => {
        LocalDatabase.raiseFinal(10);

        carry(hidden("t1", {server_updated_seq: 12}));

        LocalDatabase.takeStoredFinal(10);
        LocalDatabase.putStored(TASK, row("t1", 5, 8), null);

        assert.equal(LocalDatabase.baseRow(TASK, "t1").server_updated_seq, 8);
        assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
      });

      it("holds back a number past 2^53 the wire spells as text", () => {
        LocalDatabase.raiseFinal(10);

        carry(hidden("t1", {server_updated_seq: "9007199254740993"}));

        assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
          numbers: {server_updated_seq: "9007199254740993"},
          own: false,
        });

        LocalDatabase.raiseFinal("9007199254740993");

        assert.strictEqual(
          LocalDatabase.baseRow(TASK, "t1").server_updated_seq,
          9007199254740993n,
        );
      });

      it("leaves them off the row it files", () => {
        LocalDatabase.raiseFinal(10);

        carry(hidden("t1", {server_updated_seq: 8}));

        assert.notProperty(LocalDatabase.baseRow(TASK, "t1"), "$waiting");
      });

      // The held row's values aren't the page's version, so the page's numbers aren't its own.
      it("ignores them for a row held already", () => {
        LocalDatabase.raiseFinal(10);

        hold(row("t1", 5, null));

        carry(hidden("t1", {server_updated_seq: 8}));
        carry(hidden("t1", {server_updated_seq: 12}));

        assert.isNull(LocalDatabase.baseRow(TASK, "t1").server_updated_seq);
        assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
      });
    });
  });

  describe("orderingKey()", () => {
    const TASK = "MyApp.Task";
    const SAVED_AT = "2026-11-24T10:00:00.000000Z";

    const row = (id, created, updated, extra = {}) =>
      Object.assign(
        {
          id,
          server_created_at: SAVED_AT,
          server_created_seq: created,
          server_updated_seq: updated,
          title: "Draft copy",
        },
        extra,
      );

    const hold = (item) =>
      LocalDatabase.putRow(TASK, LocalDatabase.holdNumbers(TASK, item));

    const carryRow = (item) =>
      LocalDatabase.putRow(TASK, LocalDatabase.carryNumbers(TASK, item));

    const key = (id, field = "server_updated_seq") =>
      LocalDatabase.orderingKey(TASK, LocalDatabase.baseRow(TASK, id), field);

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [TASK]: {
            attributes: {
              id: "id",
              server_created_at: "utc_datetime_usec",
              server_created_seq: "integer",
              server_updated_seq: "integer",
              title: "string",
            },
            relationships: {},
            serverOnly: [],
          },
        },
      };

      Model.reset();
      LocalDatabase.raiseFinal(10);
    });

    afterEach(() => {
      delete globalThis.Hologram.sync;
      Model.reset();
    });

    it("places a row by its number final here", () => {
      hold(row("t1", 5, 8));

      assert.deepStrictEqual(key("t1"), [0, 8]);
    });

    it("places a row by the number a page showed", () => {
      carryRow(row("t1", 5, 14));

      assert.deepStrictEqual(key("t1"), [0, 14]);
    });

    it("places a row by a big number a page showed as a big integer", () => {
      carryRow(row("t1", 5, "9007199254740995"));

      assert.deepStrictEqual(key("t1"), [0, 9007199254740995n]);
    });

    it("places a stranger's row whose number waits after the numbered ones", () => {
      hold(row("t1", 12, 12));

      assert.deepStrictEqual(key("t1"), [1, null]);
    });

    it("places this client's own row by the number it waits for", () => {
      hold(row("t1", 12, 14, {$own: true}));

      assert.deepStrictEqual(key("t1"), [2, 14]);
      assert.deepStrictEqual(key("t1", "server_created_seq"), [2, 12]);
    });

    it("places an own row waiting for no updated number by its created one", () => {
      hold(row("t1", 12, null, {$own: true}));

      assert.deepStrictEqual(key("t1"), [2, 12]);
    });

    it("places a big waiting number as a big integer", () => {
      hold(row("t1", "9007199254740993", "9007199254740995", {$own: true}));

      assert.deepStrictEqual(key("t1"), [2, 9007199254740995n]);
    });

    it("places a row the server hasn't saved last", () => {
      LocalDatabase.putRow(
        TASK,
        row("t1", null, null, {server_created_at: null}),
      );

      assert.deepStrictEqual(key("t1"), [3, null]);
    });
  });

  describe("reset()", () => {
    it("drops the answers kept for derived fields", () => {
      LocalDatabase.keepAnswer("my_slot", {count: 1, key: "a"});

      LocalDatabase.reset();

      assert.isNull(LocalDatabase.keptAnswer("my_slot"));
    });

    it("drops the answers of a page being restored", () => {
      LocalDatabase.restoreAnswers([["my_slot", {count: 1, key: "a"}]]);

      LocalDatabase.reset();
      LocalDatabase.mountAnswers();

      assert.isNull(LocalDatabase.keptAnswer("my_slot"));
    });

    it("drops the queries a page carried", () => {
      LocalDatabase.carryQueries({'{"a":1}': []});

      LocalDatabase.reset();

      assert.isNull(LocalDatabase.queryState('{"a":1}'));
    });

    it("drops the rows, the facts, the completeness marks and what a page carried", () => {
      LocalDatabase.putRow("MyApp.Task", {id: "t1", title: "Draft copy"});
      LocalDatabase.addFact("MyApp.Project", "tasks", "p1", "t1");
      LocalDatabase.markCarried("MyApp.Task", "t1");
      LocalDatabase.markTypesSynced(["MyApp.Project"]);
      LocalDatabase.markAllSynced();

      LocalDatabase.reset();

      assert.deepEqual(LocalDatabase.carriedEntries(), []);

      assert.isNull(LocalDatabase.getRow("MyApp.Task", "t1"));

      assert.deepEqual(
        LocalDatabase.getTargetIds("MyApp.Project", "tasks", "p1"),
        new Set(),
      );

      assert.isFalse(LocalDatabase.isAllSynced());
      assert.isFalse(LocalDatabase.isTypeSynced("MyApp.Project"));
    });

    it("drops the digest of the sync tokens the numbers were taken under", () => {
      LocalDatabase.adoptSyncTokensDigest("digest-1");
      LocalDatabase.reset();

      assert.isNull(LocalDatabase.syncTokensDigest());
    });
  });
});
