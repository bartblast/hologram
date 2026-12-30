"use strict";

// A faithful IndexedDB rather than a stand-in of our own: what this module claims is that it
// drives the browser's database correctly, and only a real implementation of it can say so.
//
// The factory is imported and installed BY HAND rather than through the package's `auto` entry.
// That entry assigns to `window` wherever one exists, and under jsdom the window is not the global
// object the way it is in a browser - so `auto` would leave globalThis.indexedDB undefined, which
// is precisely the absence this module treats as "this browser cannot store". Imported by path
// like every dependency in this suite: node_modules lives under assets/, and a bare specifier
// resolves upward from the importing file, which never reaches it.
import fakeIndexedDB from "../../assets/node_modules/fake-indexeddb/build/esm/fakeIndexedDB.js";

// Installed beside the factory and for the same reason: a range is how a read names the part of a
// store it wants, and jsdom puts no IDBKeyRange on the global any more than it puts indexedDB there.
import FDBKeyRange from "../../assets/node_modules/fake-indexeddb/build/esm/FDBKeyRange.js";

// Its prototype is where a test makes a read fail: the module's own connection is private.
import FDBDatabase from "../../assets/node_modules/fake-indexeddb/build/esm/FDBDatabase.js";
import FDBObjectStore from "../../assets/node_modules/fake-indexeddb/build/esm/FDBObjectStore.js";

import {
  assert,
  defineRuntimeGlobals,
  registerWebApis,
  sinon,
  waitForEventLoop,
} from "./support/helpers.mjs";

import Batch from "../../assets/js/batch.mjs";
import Clock from "../../assets/js/clock.mjs";
import Deltas from "../../assets/js/deltas.mjs";
import Durability from "../../assets/js/durability.mjs";
import LocalDatabase from "../../assets/js/local_database.mjs";
import Logger from "../../assets/js/logger.mjs";
import Model from "../../assets/js/model.mjs";
import Replica from "../../assets/js/replica.mjs";
import SyncStream from "../../assets/js/sync_stream.mjs";
import Tabs from "../../assets/js/tabs.mjs";
import Type from "../../assets/js/type.mjs";

// registerWebApis puts sessionStorage on the global, which is where Logger writes - and every path
// through this module that gives up on storage says so through Logger.
defineRuntimeGlobals();
registerWebApis();

describe("Durability", () => {
  // Named for the store layout, and the protocol and the model the runtime globals below declare.
  const DATABASE_NAME = "hologram.1.7.model-a";

  // Installed for this suite and taken back down after it, never at module scope: mocha runs every
  // file in one process, and `open()` reads the absence of indexedDB as "this browser cannot
  // store" - so a factory left on the global would hand every later suite a working IndexedDB and
  // make its storage-mode answers depend on file order. Restored by deletion when it was absent,
  // so what comes after finds exactly what it would have found alone.
  let previousIndexedDB;
  let previousKeyRange;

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

  // Every connection this suite opens for itself, closed centrally below.
  let raw = [];

  beforeEach(async () => {
    globalThis.Hologram.sync = {dataModelDigest: "model-a", protocolVersion: 7};

    Clock.reset();
    LocalDatabase.reset();
    Replica.reset();
    sessionStorage.clear();

    await Durability.reset();
  });

  // The handles are closed HERE rather than at the end of each test, because a test that fails
  // never reaches its own close - and an open connection blocks deleteDatabase, so the next red
  // test would hang instead of failing. A hang says nothing about what broke.
  afterEach(async () => {
    raw.forEach((db) => db.close());
    raw = [];

    await Durability.reset();
    await deleteEveryDatabase();

    Clock.reset();
    LocalDatabase.reset();

    // Left alone by LocalDatabase.reset() on purpose - a resync replaces what the server said and
    // does not change who is signed in - so the seed's owner has to be put back by hand, or it
    // reaches every suite that runs after this file.
    LocalDatabase.actorKey = null;
    LocalDatabase.actorEntityId = null;

    Replica.reset();
    sinon.restore();

    delete globalThis.Hologram.sync;
  });

  // Every database this suite may have left, gone - `reset()` deletes only the one the current
  // model names, and a test that opens under another model leaves a second one behind.
  const deleteEveryDatabase = async () => {
    const databases = await globalThis.indexedDB.databases();

    for (const {name} of databases) {
      if (/^x?hologram|^myapp/.test(name)) {
        await new Promise((resolve) => {
          const request = globalThis.indexedDB.deleteDatabase(name);

          request.onsuccess = resolve;
          request.onerror = resolve;
        });
      }
    }
  };

  // Read back through a database of the test's own, never through the module under test - a module
  // trusted to read its own writes can agree with itself about a mistake in both directions.
  //
  // No version by default, which opens whatever is current: a reader that pinned one would fail
  // against a database another tab had already upgraded, which is precisely the state one of these
  // tests leaves behind. A version is passed only to FORCE an upgrade.
  const rawOpen = (version, name = DATABASE_NAME) =>
    new Promise((resolve, reject) => {
      const request =
        version === undefined
          ? globalThis.indexedDB.open(name)
          : globalThis.indexedDB.open(name, version);

      let upgraded = false;

      request.onupgradeneeded = () => (upgraded = true);
      request.onerror = () => reject(request.error);

      request.onsuccess = () => {
        raw.push(request.result);
        resolve({db: request.result, upgraded});
      };
    });

  const readAll = async (storeName, name = DATABASE_NAME) => {
    const {db} = await rawOpen(undefined, name);

    return new Promise((resolve, reject) => {
      const request = db.transaction(storeName).objectStore(storeName).getAll();

      request.onerror = () => reject(request.error);
      request.onsuccess = () => resolve(request.result);
    });
  };

  // Whether a promise has settled, without waiting on it: a settled one runs its callback in the
  // next microtask, and a store write does not complete before the next task.
  const isSettled = async (promise) => {
    let settled = false;

    promise.then(() => (settled = true));

    await Promise.resolve();
    await Promise.resolve();

    return settled;
  };

  // Every store write started so far is complete.
  const allStored = async () => {
    while (Durability.inFlight > 0) {
      await waitForEventLoop();
    }
  };

  const readMeta = async (key) => {
    const {db} = await rawOpen();

    return new Promise((resolve, reject) => {
      const request = db.transaction("meta").objectStore("meta").get(key);

      request.onerror = () => reject(request.error);
      request.onsuccess = () => resolve(request.result);
    });
  };

  // The pair stored for the given user, by default the one this page is mounted for.
  const readPair = async (owner = LocalDatabase.actorKey ?? null) =>
    readMeta(`replica:${owner ?? "anonymous"}`);

  const writeMeta = async (entries, name = DATABASE_NAME) => {
    const {db} = await rawOpen(undefined, name);

    return new Promise((resolve, reject) => {
      const transaction = db.transaction("meta", "readwrite");
      const meta = transaction.objectStore("meta");

      for (const [key, value] of Object.entries(entries)) {
        meta.put(value, key);
      }

      transaction.onerror = () => reject(transaction.error);
      transaction.oncomplete = () => resolve();
    });
  };

  const taskRecord = (id, title) => ({
    facts: {tags: []},
    id,
    row: {id, title},
    type: "MyApp.Task",
  });

  const sealedBatch = (seq, actorKey = "u1") => {
    const batch = new Batch(null);

    batch.actorKey = actorKey;
    batch.append({entity_id: "t1", entity_type: "MyApp.Task", op: "delete"});
    batch.seal(seq);

    return batch;
  };

  // Through a real batch rather than a literal of its own, so a seed writes exactly what the
  // module writes and the two cannot drift apart.
  const batchRecord = (seq, actorKey = "u1") =>
    sealedBatch(seq, actorKey).record();

  // A batch as filing leaves it: its record in the queue, and its number and the clock in meta.
  const storeBatch = async (seq, actorKey = "u1") => {
    await writeBatches([batchRecord(seq, actorKey)]);
    await writeMeta({clock: Clock.last(), seq});
  };

  // Unsealed, because filing is what gives a batch its number.
  const unfiledBatch = (actorKey = "u1") => {
    const batch = new Batch(null);

    batch.actorKey = actorKey;
    batch.append({entity_id: "t1", entity_type: "MyApp.Task", op: "delete"});

    return batch;
  };

  const writeBatches = async (records, name = DATABASE_NAME) => {
    const {db} = await rawOpen(undefined, name);

    return new Promise((resolve, reject) => {
      const transaction = db.transaction("queue", "readwrite");
      const queue = transaction.objectStore("queue");

      records.forEach((record) => queue.put(record));

      transaction.onerror = () => reject(transaction.error);
      transaction.oncomplete = () => resolve();
    });
  };

  const writeRecords = async (records) => {
    const {db} = await rawOpen();

    return new Promise((resolve, reject) => {
      const transaction = db.transaction("entities", "readwrite");
      const entities = transaction.objectStore("entities");

      records.forEach((record) => entities.put(record));

      transaction.onerror = () => reject(transaction.error);
      transaction.oncomplete = () => resolve();
    });
  };

  // The seed writes before this page has opened the adapter, so it creates the schema itself.
  // Deliberately NOT folded into rawOpen, which has to stay dumb: a reader that created stores
  // would let the open() test pass against an upgrade that created none.
  const createSchema = (name = DATABASE_NAME) =>
    new Promise((resolve, reject) => {
      const request = globalThis.indexedDB.open(name, 1);

      request.onupgradeneeded = () => {
        const db = request.result;

        db.createObjectStore("entities", {keyPath: ["type", "id"]});
        db.createObjectStore("meta");
        db.createObjectStore("queue", {keyPath: "seq"});
      };

      request.onerror = () => reject(request.error);

      request.onsuccess = () => {
        raw.push(request.result);
        resolve();
      };
    });

  // What a browser looks like one page load in: rows, the place they are dated at, the identity it
  // was minted, the number it counted to and where its clock stood.
  const seedPreviousLoad = async (overrides = {}) => {
    await createSchema();
    await writeRecords([taskRecord("t1", "Draft copy")]);

    const {replica, ...meta} = {
      actorKey: "u1",
      clock: 1_756_100_000_123_004,
      cursor: "place-1",
      replica: {id: "r-stored", token: "statement-stored"},
      seq: 41,
      ...overrides,
    };

    await writeMeta(
      replica
        ? {
            ...meta,
            [`replica:${meta.actorKey ?? "anonymous"}`]: replica,
          }
        : meta,
    );

    LocalDatabase.actorKey = "u1";
    Replica.offer({id: "r-fresh", token: "statement-fresh"});
  };

  describe("queuedBatches()", () => {
    it("answers the whole queue, oldest first", async () => {
      await Durability.open();
      await Durability.load();

      const [second, fifth, ninth] = [2, 5, 9].map((seq) => batchRecord(seq));

      await writeBatches([ninth, second, fifth]);

      assert.deepStrictEqual(await Durability.queuedBatches(), [
        second,
        fifth,
        ninth,
      ]);
    });

    it("answers only the records below a number, oldest first", async () => {
      await Durability.open();
      await Durability.load();

      const [second, fifth, ninth] = [2, 5, 9].map((seq) => batchRecord(seq));

      await writeBatches([ninth, second, fifth]);

      assert.deepStrictEqual(await Durability.queuedBatches(9), [
        second,
        fifth,
      ]);
    });

    it("answers nothing for a number nothing was filed below", async () => {
      await Durability.open();
      await Durability.load();
      await writeBatches([batchRecord(2), batchRecord(5)]);

      assert.deepStrictEqual(await Durability.queuedBatches(2), []);
    });

    it("answers nothing in memory mode", async () => {
      assert.deepStrictEqual(await Durability.queuedBatches(), []);
      assert.equal(Durability.mode, "memory");
    });

    // A read that cannot be answered has lost nothing - the batches are still filed, and the next
    // send asks again - so it does not take the storage down the way a failed WRITE does.
    it("answers null when the store cannot be read, and goes on storing", async () => {
      await Durability.open();
      await Durability.load();
      await writeBatches([batchRecord(2)]);

      sinon.stub(FDBObjectStore.prototype, "getAll").throws(new Error("read"));

      assert.isNull(await Durability.queuedBatches());
      assert.equal(Durability.mode, "indexeddb");
    });
  });

  describe("readLost()", () => {
    it("lets go of the store, steps the tab down and keeps everything stored", async () => {
      const losing = sinon.stub(Tabs, "storeLost");
      const steppingDown = sinon.stub(Tabs, "stepDown");

      await seedPreviousLoad();
      await writeBatches([batchRecord(7)]);
      await Durability.open();
      await Durability.load();

      Durability.readLost("the reason");

      assert.equal(Durability.mode, "memory");
      sinon.assert.calledOnce(steppingDown);
      assert.isFalse(losing.called);

      assert.include(Logger.getLogs(), "durable storage stopped (the reason)");

      assert.equal((await readAll("entities")).length, 1);
      assert.equal((await readAll("queue")).length, 1);
      assert.equal(await readMeta("cursor"), "place-1");
      assert.equal(await readMeta("seq"), 41);
    });

    it("does nothing in memory mode", () => {
      const steppingDown = sinon.stub(Tabs, "stepDown");

      Durability.readLost("the reason");

      assert.isFalse(steppingDown.called);
      assert.notInclude(Logger.getLogs() ?? "", "durable storage stopped");
    });
  });

  describe("clear()", () => {
    it("drops the rows and the place, and keeps what this browser did", async () => {
      LocalDatabase.adoptSyncTokensDigest("digest-1");

      await Durability.open();
      await Durability.load();
      await Durability.persistFrame(
        [taskRecord("t1", "Draft copy")],
        "place-1",
        [],
        12,
      );

      await writeMeta({
        actorKey: "u1",
        "replica:u1": {id: "r1", token: "statement"},
        seq: 41,
      });

      LocalDatabase.actorKey = "u1";

      await Durability.clear();

      assert.deepStrictEqual(await readAll("entities"), []);
      assert.isUndefined(await readMeta("cursor"));
      assert.isUndefined(await readMeta("finalSeq"));
      assert.isUndefined(await readMeta("syncTokensDigest"));
      assert.isUndefined(await readMeta("write"));

      assert.equal(await readMeta("actorKey"), "u1");
      assert.equal(await readMeta("seq"), 41);

      assert.deepStrictEqual(await readPair("u1"), {
        id: "r1",
        token: "statement",
      });
    });

    // A batch waiting to go out is this browser's own work rather than a copy of anything the
    // server holds, so the server replacing everything it says leaves it where it was.
    it("keeps the stored batches", async () => {
      await Durability.open();
      await Durability.load();
      await writeBatches([batchRecord(1)]);

      await Durability.clear();

      assert.deepStrictEqual(
        (await readAll("queue")).map((record) => record.seq),
        [1],
      );
    });
  });

  // A row carrying something the browser cannot copy into its own storage. Real rather than
  // stubbed: what reaches this store is JSON the wire spelled, so a value like this is a bug in
  // the framework - and what the store does about one is what these tests are for.
  const unstorableRecord = () => ({
    facts: {},
    id: "t9",
    row: {id: "t9", title: () => "not JSON"},
    type: "MyApp.Task",
  });

  describe("a write that fails", () => {
    it("drops the rows and the place, and stops storing for this page", async () => {
      await Durability.open();
      await Durability.load();
      await Durability.persistFrame(
        [taskRecord("t1", "Draft copy")],
        "place-1",
      );

      await Durability.persistFrame([unstorableRecord()], "place-2");

      assert.equal(Durability.mode, "memory");
      assert.include(Logger.getLogs(), "durable storage stopped");
      assert.deepStrictEqual(await readAll("entities"), []);
      assert.isUndefined(await readMeta("cursor"));
    });

    // The tab can follow another user while the wipe reads whose the store is. The store is still
    // the failed tab's user's, and a later page of theirs would resume past the frame that failed.
    it("drops the rows and the place when the tab follows another user meanwhile", async () => {
      await Durability.open();
      await Durability.load();
      await Durability.persistFrame(
        [taskRecord("t1", "Draft copy")],
        "place-1",
      );

      assert.lengthOf(await readAll("entities"), 1);
      assert.equal(await readMeta("cursor"), "place-1");

      sinon.stub(Tabs, "storeLost").callsFake(() => {
        LocalDatabase.actorKey = "u2";
        Replica.owner = "u2";
      });

      await Durability.persistFrame([unstorableRecord()], "place-2");

      assert.equal(Durability.mode, "memory");
      assert.deepStrictEqual(await readAll("entities"), []);
      assert.isUndefined(await readMeta("cursor"));
    });

    // The rows and the place are gone for the whole browser, not for this tab - so a tab that goes
    // on writing frames into it would be dating rows the store no longer holds.
    it("tells the group it has stopped storing", async () => {
      const losing = sinon.stub(Tabs, "storeLost");

      await Durability.open();
      await Durability.load();
      await Durability.persistFrame([unstorableRecord()], "place-2");

      sinon.assert.calledOnce(losing);
    });

    // The tab has left the group by then, so a second message would end a group it isn't in.
    it("does nothing more for a write that fails after the store was let go", async () => {
      const losing = sinon.stub(Tabs, "storeLost");

      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      const starting = sinon.spy(FDBDatabase.prototype, "transaction");
      const writing = Durability.persistFrame(
        [taskRecord("t2", "second")],
        "place-2",
      );

      const transaction = starting.lastCall.returnValue;

      Durability.detach();
      transaction.abort();

      await writing;

      sinon.assert.notCalled(losing);
      assert.notInclude(Logger.getLogs() ?? "", "durable storage stopped");
      assert.equal(await readMeta("cursor"), "place-1");
    });

    // The log line goes to session storage, whose own quota the log can fill. Thrown, it would
    // reject the identity write every send waits on, and leave the store open and unwiped.
    it("stops storing even when the failure cannot be logged", async () => {
      const losing = sinon.stub(Tabs, "storeLost");

      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      sinon
        .stub(Object.getPrototypeOf(sessionStorage), "setItem")
        .throws(new DOMException("full", "QuotaExceededError"));

      // A pair the store cannot hold, so the write fails.
      Durability.persistReplica({id: () => {}, token: "statement"});

      await Durability.replicaWritten();

      assert.equal(Durability.mode, "memory");
      sinon.assert.calledOnce(losing);

      assert.isUndefined(await readMeta("cursor"));
      assert.equal((await readPair()).id, "r-stored");
    });

    // Only the tab that leads writes rows and a place, so a follower's failed write leaves them
    // true. A wipe from it could land ahead of a frame the leader has already started, and the
    // store would then name a place holding that frame's rows alone.
    it("leaves the rows and the place alone in a tab that follows", async () => {
      sinon.stub(Tabs, "storeLost");

      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      const batch = unfiledBatch();

      batch.append({
        entity_id: "t2",
        entity_type: "MyApp.Task",
        held: () => {},
        op: "delete",
      });

      Tabs.leader = false;

      try {
        await Durability.fileBatch(batch);
      } finally {
        Tabs.leader = true;
      }

      assert.equal(Durability.mode, "memory");
      assert.equal(await readMeta("cursor"), "place-1");
      assert.equal((await readAll("entities")).length, 1);
    });

    it("keeps the identity and the counter in a tab that follows", async () => {
      sinon.stub(Tabs, "storeLost");

      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      const batch = unfiledBatch();

      batch.append({
        entity_id: "t2",
        entity_type: "MyApp.Task",
        held: () => {},
        op: "delete",
      });

      Tabs.leader = false;

      try {
        await Durability.fileBatch(batch);
      } finally {
        Tabs.leader = true;
      }

      assert.equal((await readPair()).id, "r-stored");
      assert.equal(await readMeta("seq"), 41);
    });

    it("drops the digest of the sync tokens", async () => {
      LocalDatabase.adoptSyncTokensDigest("digest-1");

      await Durability.open();
      await Durability.load();
      await Durability.persistFrame(
        [taskRecord("t1", "Draft copy")],
        "place-1",
      );

      assert.equal(await readMeta("syncTokensDigest"), "digest-1");

      await Durability.persistFrame([unstorableRecord()], "place-2");

      assert.equal(Durability.mode, "memory");
      assert.isUndefined(await readMeta("syncTokensDigest"));
    });

    // The stored queue goes out again under them, which is what lets the server answer a batch it
    // has already applied from its record. Nothing spends a number under them without the store.
    it("keeps the identity and the counter", async () => {
      await Durability.open();
      await Durability.load();
      await storeBatch(41);
      await Durability.persistReplica({id: "r1", token: "statement"});

      await Durability.persistFrame([unstorableRecord()], "place-1");

      assert.equal(Durability.mode, "memory");
      assert.equal(await readMeta("seq"), 41);

      assert.deepStrictEqual(await readPair(), {
        id: "r1",
        token: "statement",
      });
    });

    it("keeps another user's identity", async () => {
      const pair = {id: "r-other", token: "statement-other"};

      await Durability.open();
      await Durability.load();
      await writeMeta({"replica:u9": pair});

      await Durability.persistFrame([unstorableRecord()], "place-1");

      assert.equal(Durability.mode, "memory");
      assert.deepStrictEqual(await readPair("u9"), pair);
    });

    // It only ever moves forward, so it cannot go stale the way the counter does - and a clock
    // restarted low writes revisions the server reads as moved.
    it("keeps the clock", async () => {
      await Durability.open();
      await Durability.load();
      await storeBatch(41);

      await Durability.persistFrame([unstorableRecord()], "place-1");

      assert.equal(Durability.mode, "memory");
      assert.isNumber(await readMeta("clock"));
    });

    it("leaves nothing in flight", async () => {
      await Durability.open();
      await Durability.load();
      await Durability.persistFrame([unstorableRecord()], "place-1");

      assert.equal(Durability.inFlight, 0);
    });

    // Unlike the counter, a stored batch cannot go stale through this page carrying on: nothing
    // has answered it, and nothing will while there is nowhere to send it. It is the user's
    // unfinished work, and a later page load is the only thing that can still deliver it.
    it("keeps the stored batches", async () => {
      await Durability.open();
      await Durability.load();
      await writeBatches([batchRecord(1)]);

      await Durability.persistFrame([unstorableRecord()], "place-1");

      assert.equal(Durability.mode, "memory");

      assert.deepStrictEqual(
        (await readAll("queue")).map((record) => record.seq),
        [1],
      );
    });
  });

  describe("detach()", () => {
    it("closes the database and keeps everything stored", async () => {
      await seedPreviousLoad();
      await writeBatches([batchRecord(7)]);
      await Durability.open();
      await Durability.load();

      Durability.detach();

      assert.equal(Durability.mode, "memory");
      assert.equal((await readAll("entities")).length, 1);
      assert.equal((await readAll("queue")).length, 1);
      assert.equal(await readMeta("cursor"), "place-1");
      assert.equal(await readMeta("seq"), 41);
      assert.notInclude(Logger.getLogs() ?? "", "durable storage stopped");
    });

    // A tab that leads and hears of another tab's failure: the frame it already started goes down
    // whole, with its rows and its place together.
    it("lets a frame still being written finish", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      const writing = Durability.persistFrame(
        [taskRecord("t2", "second")],
        "place-2",
      );

      Durability.detach();

      await writing;

      assert.equal(await readMeta("cursor"), "place-2");
      assert.equal((await readAll("entities")).length, 2);
    });
  });

  describe("holdsIdentity()", () => {
    it("is true for the identity the load read", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      Durability.restore(true);

      assert.isTrue(Durability.holdsIdentity());
    });

    it("is true once an identity it wrote has committed", async () => {
      await Durability.open();
      await Durability.load();

      Replica.adopt({id: "r1", token: "statement"});

      const writing = Durability.persistReplica(Replica.current());

      assert.isFalse(Durability.holdsIdentity());

      await writing;

      assert.isTrue(Durability.holdsIdentity());
    });

    it("is false after a write of the identity that failed", async () => {
      sinon.stub(Tabs, "storeLost");

      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      const refused = {id: () => {}, token: "statement"};

      Replica.adopt(refused);

      await Durability.persistReplica(refused);

      assert.isFalse(Durability.holdsIdentity());
    });

    it("is true for an identity its group named", () => {
      Replica.adopt({id: "r-group", token: "statement"});

      Durability.noteStoredReplica(Replica.current());

      assert.isTrue(Durability.holdsIdentity());
    });

    it("is false with no identity in use", () => {
      Durability.noteStoredReplica({id: null});

      assert.isFalse(Durability.holdsIdentity());
    });
  });

  describe("forgetBatch()", () => {
    it("deletes the record of the given number and no other", async () => {
      await Durability.open();
      await Durability.load();
      await storeBatch(7);
      await storeBatch(8);

      await Durability.forgetBatch(7);

      assert.deepStrictEqual(
        (await readAll("queue")).map((record) => record.seq),
        [8],
      );
    });

    it("does nothing in memory mode", async () => {
      await Durability.forgetBatch(7);

      assert.equal(Durability.mode, "memory");
      assert.equal(Durability.inFlight, 0);
      assert.notInclude(Logger.getLogs() ?? "", "durable storage stopped");
    });

    describe("when the delete itself fails", () => {
      const failingDelete = async () => {
        sinon.stub(Tabs, "storeLost");

        await seedPreviousLoad();
        await writeBatches([batchRecord(7), batchRecord(8)]);
        await Durability.open();
        await Durability.load();

        Durability.restore(true);

        raw.forEach((connection) => connection.close());
        raw = [];

        const start = FDBDatabase.prototype.transaction;
        let failed = false;

        sinon.stub(FDBDatabase.prototype, "transaction").callsFake(function (
          names,
          ...rest
        ) {
          if (!failed && names.length === 1 && names[0] === "queue") {
            failed = true;

            throw new Error("disk full");
          }

          return start.call(this, names, ...rest);
        });
      };

      const queued = async () =>
        (await readAll("queue")).map((record) => record.seq);

      // Not every verdict is on the server's record, so one left here could apply on the next load.
      it("takes the answered batch out over a connection of its own", async () => {
        await failingDelete();

        await Durability.forgetBatch(7);

        assert.equal(Durability.mode, "memory");
        assert.deepStrictEqual(await queued(), [8]);
      });

      // An answer to the next batch can move the tab to another identity during the delete.
      it("goes by the identity the tab held when the batch was answered", async () => {
        sinon.stub(Tabs, "storeLost");

        await seedPreviousLoad();
        await writeBatches([batchRecord(7), batchRecord(8)]);
        await Durability.open();
        await Durability.load();

        Durability.restore(true);

        raw.forEach((connection) => connection.close());
        raw = [];

        const starting = sinon.spy(FDBDatabase.prototype, "transaction");
        const forgetting = Durability.forgetBatch(7);
        const deleting = starting.lastCall.returnValue;

        Replica.adopt({id: "r-next", token: "statement-next"});
        deleting.abort();

        await forgetting;

        assert.deepStrictEqual(await queued(), [8]);
      });
    });

    describe("in a tab that has let go of the store", () => {
      const letGo = async () => {
        await seedPreviousLoad();
        await writeBatches([batchRecord(7), batchRecord(8)]);
        await Durability.open();
        await Durability.load();

        Durability.restore(true);
        Durability.detach();

        raw.forEach((connection) => connection.close());
        raw = [];
      };

      const queued = async () =>
        (await readAll("queue")).map((record) => record.seq);

      // Not every verdict is on the server's record, so one left here could apply on the next load.
      it("takes the answered batch out of the store", async () => {
        await letGo();

        await Durability.forgetBatch(7);

        assert.equal(Durability.mode, "memory");
        assert.deepStrictEqual(await queued(), [8]);
      });

      // The tab can follow a sign-in while the batch is out.
      it("goes by the identity the batch was sent under", async () => {
        await letGo();

        const sentUnder = Durability.sentUnder();
        Replica.owner = "u2";
        Replica.adopt({id: "r-minted", token: "statement-minted"});

        await Durability.forgetBatch(7, sentUnder);

        assert.deepStrictEqual(await queued(), [8]);
      });

      it("leaves the batch when the tab no longer presents the stored identity", async () => {
        await letGo();

        Replica.adopt({id: "r-minted", token: "statement-minted"});

        const opening = sinon.spy(globalThis.indexedDB, "open");

        await Durability.forgetBatch(7);

        sinon.assert.notCalled(opening);
        opening.restore();

        assert.deepStrictEqual(await queued(), [7, 8]);
      });

      // Under another identity, the same number can be a different batch.
      it("leaves the batch when the store has moved to another identity", async () => {
        await letGo();
        await writeMeta({
          [`replica:${LocalDatabase.actorKey ?? "anonymous"}`]: {
            id: "r-other",
            token: "statement-other",
          },
        });

        await Durability.forgetBatch(7);

        assert.deepStrictEqual(await queued(), [7, 8]);
      });

      // Opened with nothing there, it would come back with no stores in it.
      it("doesn't bring back a database deleted meanwhile", async () => {
        await letGo();

        await new Promise((resolve) => {
          globalThis.indexedDB.deleteDatabase(DATABASE_NAME).onsuccess =
            resolve;
        });

        await Durability.forgetBatch(7);

        const names = (await globalThis.indexedDB.databases()).map(
          ({name}) => name,
        );

        assert.notInclude(names, DATABASE_NAME);
      });

      it("closes the connection it opened", async () => {
        await letGo();

        const closing = sinon.spy(FDBDatabase.prototype, "close");

        await Durability.forgetBatch(7);

        sinon.assert.calledOnce(closing);
      });

      it("never throws when the store can't be reached", async () => {
        await letGo();

        const indexedDB = globalThis.indexedDB;

        globalThis.indexedDB = undefined;

        try {
          await Durability.forgetBatch(7);
        } finally {
          globalThis.indexedDB = indexedDB;
        }
      });
    });
  });

  describe("open()", () => {
    // Its count lives in memory, and a browser can hand the page's pair to another tab.
    it("asks for an identity when the browser has no store", async () => {
      const indexedDB = globalThis.indexedDB;

      globalThis.indexedDB = undefined;

      try {
        await Durability.open();
      } finally {
        globalThis.indexedDB = indexedDB;
      }

      assert.equal(Durability.mode, "memory");
      assert.isTrue(Replica.awaitingOwn);
    });

    it("asks for no identity when the store opens", async () => {
      await Durability.open();

      assert.isFalse(Replica.awaitingOwn);
    });

    // A bundle carrying another store layout, speaking another protocol or on another model, must
    // open a database of its own - which is what stops two tabs on different versions from ever
    // sharing one, or a group.
    it("names the database for the layout of the store, the protocol and the model it speaks", async () => {
      await Durability.open();

      const names = (await globalThis.indexedDB.databases()).map(
        (db) => db.name,
      );

      assert.include(names, DATABASE_NAME);
    });

    it("opens in indexeddb mode and creates the three object stores", async () => {
      await Durability.open();

      assert.equal(Durability.mode, "indexeddb");

      const {db} = await rawOpen();

      assert.deepStrictEqual(Array.from(db.objectStoreNames), [
        "entities",
        "meta",
        "queue",
      ]);

      db.close();
    });

    it("keys a row record by its type and id together", async () => {
      await Durability.open();

      const {db} = await rawOpen();

      assert.deepStrictEqual(
        db.transaction("entities").objectStore("entities").keyPath,
        ["type", "id"],
      );

      db.close();
    });

    // Keyed by its number rather than out of line, which is what makes reading the queue back a
    // read in the order the batches ship - a later batch may name a row an earlier one created,
    // and its base_revisions for a column an earlier one wrote is that batch's own stamp.
    it("keys a batch record by its number, so they read back in the order they ship", async () => {
      await Durability.open();

      await writeBatches([batchRecord(9), batchRecord(2)]);

      assert.deepStrictEqual(
        (await readAll("queue")).map((record) => record.seq),
        [2, 9],
      );
    });

    it("stays in memory mode when the browser has no IndexedDB", async () => {
      const indexedDB = globalThis.indexedDB;

      try {
        delete globalThis.indexedDB;

        await Durability.open();

        assert.equal(Durability.mode, "memory");
      } finally {
        globalThis.indexedDB = indexedDB;
      }
    });

    // A store shared by tabs needs one of them to speak for the rest, and the lock is what elects
    // it. Without one, every tab streams and sends on its own under one identity - so a browser
    // that cannot elect keeps its tabs independent instead, each from its own memory.
    it("stays in memory mode when the browser has no Web Locks", async () => {
      const navigator = Object.getOwnPropertyDescriptor(
        globalThis,
        "navigator",
      );

      try {
        Object.defineProperty(globalThis, "navigator", {
          configurable: true,
          value: {},
        });

        await Durability.open();

        assert.equal(Durability.mode, "memory");

        assert.include(Logger.getLogs(), "no durable storage (no Web Locks)");
      } finally {
        Object.defineProperty(globalThis, "navigator", navigator);
      }
    });

    // A database another tab already moved past this bundle's version cannot be opened by it at
    // all - which is the shape every open failure has from here: no store, and a page that carries
    // on without one.
    it("stays in memory mode when opening fails", async () => {
      const {db} = await rawOpen(2);
      db.close();

      await Durability.open();

      assert.equal(Durability.mode, "memory");
    });

    // Storage that is present but refuses to be REACHED: a sandboxed iframe, an opaque origin, a
    // browser told to block site data. Both the property read and the open() call throw
    // synchronously there, and the runtime awaits this during boot - so a throw escaping would
    // fail the whole page, not merely leave it without a store.
    it("stays in memory mode when reaching IndexedDB throws", async () => {
      const indexedDB = globalThis.indexedDB;

      try {
        globalThis.indexedDB = {
          open: () => {
            throw new DOMException(
              "The operation is insecure.",
              "SecurityError",
            );
          },
        };

        await Durability.open();

        assert.equal(Durability.mode, "memory");
      } finally {
        globalThis.indexedDB = indexedDB;
      }
    });

    // Holding it open would block that tab for as long as this page lives, and the durability this
    // page gives up is one page's worth.
    // Nothing stored has become untrue, and the bundle doing the upgrading decides what to carry
    // across - so this lets go without taking anything with it. Wiping would also block the very
    // upgrade the event exists to get out of the way of.
    // Seeded through the module's own connection rather than a raw one: a raw connection stays
    // open for the rest of the test, and an upgrade cannot start while anything else holds the
    // database - the very thing this test is here to drive.
    it("lets the database go when another tab needs a new version", async () => {
      await Durability.open();
      await Durability.fileBatch(unfiledBatch());
      await Durability.persistReplica({id: "r1", token: "statement"});
      await Durability.persistFrame(
        [taskRecord("t1", "Draft copy")],
        "place-1",
      );

      const dissolving = sinon.stub(Tabs, "dissolve");

      const {db} = await rawOpen(2);

      assert.equal(Durability.mode, "memory");
      sinon.assert.calledOnce(dissolving);

      db.close();

      assert.equal(await readMeta("seq"), 1);
      assert.equal(await readMeta("cursor"), "place-1");
      assert.equal((await readAll("entities")).length, 1);

      assert.deepStrictEqual(await readPair(), {
        id: "r1",
        token: "statement",
      });
    });
  });

  describe("the lock that marks the database as open", () => {
    const LOCK_NAME = `${DATABASE_NAME}.open`;

    let releases;

    beforeEach(() => {
      releases = [];
    });

    afterEach(() => releases.forEach((release) => release()));

    // Takes the lock the way another tab would, and answers what lets it go, once it's granted.
    const holdLock = (mode) =>
      new Promise((resolve) => {
        navigator.locks.request(
          LOCK_NAME,
          {mode},
          () =>
            new Promise((release) => {
              releases.push(release);
              resolve(release);
            }),
        );
      });

    const isLockFree = () =>
      navigator.locks.request(
        LOCK_NAME,
        {ifAvailable: true},
        (lock) => lock !== null,
      );

    const heldModes = async () => {
      const {held} = await navigator.locks.query();

      return held
        .filter((lock) => lock.name === LOCK_NAME)
        .map((lock) => lock.mode);
    };

    it("is held once the database is open", async () => {
      assert.isTrue(await isLockFree());

      await Durability.open();

      assert.isFalse(await isLockFree());
    });

    it("is held before the database is opened", async () => {
      const opening = sinon.spy(globalThis.indexedDB, "open");
      const release = await holdLock("exclusive");

      const opened = Durability.open();

      try {
        await waitForEventLoop();

        sinon.assert.notCalled(opening);
        assert.equal(Durability.mode, "memory");
      } finally {
        release();
        await opened;
      }

      sinon.assert.calledOnce(opening);
      assert.equal(Durability.mode, "indexeddb");
    });

    it("is held together with another tab", async () => {
      await holdLock("shared");
      await Durability.open();

      assert.equal(Durability.mode, "indexeddb");
      assert.deepStrictEqual(await heldModes(), ["shared", "shared"]);
    });

    it("is let go when the database is let go", async () => {
      await Durability.open();

      Durability.detach();

      await waitForEventLoop();

      assert.isTrue(await isLockFree());
    });

    it("is let go when the store fails", async () => {
      sinon.stub(Tabs, "storeLost");

      await Durability.open();
      await Durability.load();
      await Durability.persistFrame([unstorableRecord()], "place-1");

      assert.equal(Durability.mode, "memory");
      await waitForEventLoop();

      assert.isTrue(await isLockFree());
    });

    it("is let go when the database doesn't open", async () => {
      const {db} = await rawOpen(2);
      db.close();

      await Durability.open();

      assert.equal(Durability.mode, "memory");
      await waitForEventLoop();

      assert.isTrue(await isLockFree());
    });

    it("leaves the page in memory mode when it isn't granted in time", async () => {
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      sinon.stub(Durability, "OPEN_LOCK_TIMEOUT_MS").value(10);

      const opening = sinon.spy(globalThis.indexedDB, "open");
      const release = await holdLock("exclusive");

      await Durability.open();

      sinon.assert.notCalled(opening);
      assert.equal(Durability.mode, "memory");

      assert.include(Logger.getLogs(), "the open lock is held elsewhere");

      // Not taken later, by a page that has given up on it.
      release();
      await waitForEventLoop();

      assert.isTrue(await isLockFree());
    });

    it("leaves the page in memory mode when it can't be asked for", async () => {
      sinon
        .stub(navigator.locks, "request")
        .rejects(new DOMException("denied", "SecurityError"));

      await Durability.open();

      assert.equal(Durability.mode, "memory");
      assert.isTrue(Replica.awaitingOwn);
    });

    it("stays held after the time to wait for it has passed", async () => {
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      sinon.stub(Durability, "OPEN_LOCK_TIMEOUT_MS").value(10);

      await Durability.open();
      await new Promise((resolve) => setTimeout(resolve, 30));

      assert.equal(Durability.mode, "indexeddb");
      assert.isFalse(await isLockFree());
    });
  });

  describe("old databases", () => {
    const OLD_NAME = "hologram.1.7.a1";
    const OTHER_NAME = "hologram.1.6.b2";

    // Opens this page's database with the given time, and lets nothing else move it.
    const openAt = async (time) => {
      const now = sinon.stub(Date, "now").returns(time);

      await Durability.open();
      now.restore();
    };

    const seedOld = async (name, {meta = {}, records = []} = {}) => {
      await createSchema(name);
      await writeMeta({openedAt: 1_000, ...meta}, name);
      await writeBatches(records, name);
    };

    const deleteDatabase = (name) =>
      new Promise((resolve, reject) => {
        const request = globalThis.indexedDB.deleteDatabase(name);

        request.onerror = () => reject(request.error);
        request.onsuccess = () => resolve();
      });

    const closeRaw = () => {
      raw.forEach((db) => db.close());
      raw = [];
    };

    const databaseNames = async () =>
      (await globalThis.indexedDB.databases()).map(({name}) => name);

    const listedNames = async (owner = "u1") =>
      (await Durability.oldDatabases(owner)).map(({name}) => name);

    const stampedRecord = (seq, stamp, actorKey = "u1") => ({
      ...batchRecord(seq, actorKey),
      writes: [
        {entity_id: "t1", entity_type: "MyApp.Task", op: "delete", stamp},
      ],
    });

    const queuedSeqs = async (name) =>
      (await readAll("queue", name)).map(({seq}) => seq);

    describe("oldDatabases()", () => {
      it("lists a database opened before this page opened its own", async () => {
        await seedOld(OLD_NAME, {meta: {clock: 5}});
        await openAt(2_000);

        assert.deepStrictEqual(await Durability.oldDatabases("u1"), [
          {clock: 5, dataModelDigest: "a1", name: OLD_NAME},
        ]);
      });

      it("lists databases of any sync protocol", async () => {
        await seedOld(OLD_NAME, {meta: {clock: 1}});
        await seedOld(OTHER_NAME, {meta: {clock: 2}});
        await openAt(2_000);

        assert.deepStrictEqual(await listedNames(), [OLD_NAME, OTHER_NAME]);
      });

      it("leaves out a database opened after this page's", async () => {
        await seedOld(OLD_NAME, {meta: {openedAt: 3_000}});
        await openAt(2_000);

        assert.deepStrictEqual(await listedNames(), []);
      });

      it("leaves out a database opened in the same millisecond", async () => {
        await seedOld(OLD_NAME, {meta: {openedAt: 2_000}});
        await openAt(2_000);

        assert.deepStrictEqual(await listedNames(), []);
      });

      // A device clock set back leaves the stored time later than the one this page opened at.
      it("compares against this page's own time, not the one stored", async () => {
        await createSchema();
        await writeMeta({openedAt: 4_000});
        await seedOld(OLD_NAME, {meta: {openedAt: 3_000}});
        await openAt(2_000);

        assert.deepStrictEqual(await listedNames(), []);
      });

      it("counts a database with no time written down as old", async () => {
        await createSchema(OLD_NAME);
        await openAt(2_000);

        assert.deepStrictEqual(await Durability.oldDatabases("u1"), [
          {clock: 0, dataModelDigest: "a1", name: OLD_NAME},
        ]);
      });

      it("leaves out this page's own database", async () => {
        globalThis.Hologram.sync.dataModelDigest = "a1";

        await openAt(2_000);
        await writeMeta({openedAt: 1_000}, OLD_NAME);

        assert.deepStrictEqual(await listedNames(), []);
      });

      for (const name of [
        "hologram.2.7.a1",
        "hologram.1.7.a1.b2",
        "hologram.1.7",
        "hologram.1.x.a1",
        "hologram.1.7.A1",
        "myapp.1.7.a1",
        "xhologram.1.7.a1",
        "hologram-1.7.a1",
        "hologram.1-7.a1",
        "hologram.1.7-a1",
      ]) {
        it(`leaves out a database named ${name}`, async () => {
          await seedOld(name);
          await openAt(2_000);

          const opening = sinon.spy(globalThis.indexedDB, "open");
          const listed = await listedNames();

          sinon.assert.notCalled(opening);
          assert.deepStrictEqual(listed, []);
        });
      }

      it("leaves out a database it can't read", async () => {
        const {db} = await rawOpen(undefined, OTHER_NAME);
        db.close();

        await seedOld(OLD_NAME);
        await openAt(2_000);

        assert.deepStrictEqual(await listedNames(), [OLD_NAME]);
      });

      it("leaves out a database deleted since it was listed, and doesn't bring it back", async () => {
        await seedOld(OLD_NAME);
        await openAt(2_000);

        const listed = await globalThis.indexedDB.databases();
        sinon.stub(globalThis.indexedDB, "databases").resolves(listed);

        closeRaw();
        await deleteDatabase(OLD_NAME);

        assert.deepStrictEqual(await listedNames(), []);

        globalThis.indexedDB.databases.restore();

        assert.notInclude(await databaseNames(), OLD_NAME);
      });

      it("orders them by the first stamp of the owner's first batch", async () => {
        await seedOld(OLD_NAME, {
          meta: {clock: 1},
          records: [stampedRecord(1, 20), stampedRecord(2, 5)],
        });

        await seedOld(OTHER_NAME, {
          meta: {clock: 99},
          records: [stampedRecord(1, 90, "u2"), stampedRecord(2, 10)],
        });

        await openAt(2_000);

        assert.deepStrictEqual(await listedNames("u1"), [OTHER_NAME, OLD_NAME]);
        assert.deepStrictEqual(await listedNames("u2"), [OLD_NAME, OTHER_NAME]);
      });

      it("passes over a write with no stamp for the next one of the batch", async () => {
        await seedOld(OLD_NAME, {
          meta: {clock: 1},
          records: [
            {
              ...batchRecord(1),
              writes: [
                {entity_id: "j1", entity_type: "MyApp.Job", op: "cancel"},
                {
                  entity_id: "t1",
                  entity_type: "MyApp.Task",
                  op: "delete",
                  stamp: 20,
                },
              ],
            },
          ],
        });

        await seedOld(OTHER_NAME, {records: [stampedRecord(1, 10)]});
        await openAt(2_000);

        assert.deepStrictEqual(await listedNames(), [OTHER_NAME, OLD_NAME]);
      });

      it("orders by the clock when no write of the batch has a stamp", async () => {
        await seedOld(OLD_NAME, {
          meta: {clock: 15},
          records: [batchRecord(1)],
        });

        await seedOld(OTHER_NAME, {
          meta: {clock: 99},
          records: [stampedRecord(1, 10)],
        });

        await openAt(2_000);

        assert.deepStrictEqual(await listedNames(), [OTHER_NAME, OLD_NAME]);
      });

      it("lists none while this page has opened no database", async () => {
        await createSchema(OLD_NAME);

        assert.deepStrictEqual(await listedNames(), []);
      });

      it("lists none, saying so once, where the browser can't list its databases", async () => {
        await seedOld(OLD_NAME);
        await openAt(2_000);

        // Put back here, since the cleanup after each test lists the databases.
        const listing = sinon
          .stub(globalThis.indexedDB, "databases")
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          .value(undefined);

        try {
          assert.deepStrictEqual(await listedNames(), []);
          assert.deepStrictEqual(await listedNames(), []);
        } finally {
          listing.restore();
        }

        const lines = Logger.getLogs()
          .split("\n")
          .filter((line) => line.includes("can't list its databases"));

        assert.equal(lines.length, 1);
      });

      it("lists none when the listing fails", async () => {
        await seedOld(OLD_NAME);
        await openAt(2_000);

        const listing = sinon
          .stub(globalThis.indexedDB, "databases")
          .rejects(new DOMException("denied", "SecurityError"));

        try {
          assert.deepStrictEqual(await listedNames(), []);
        } finally {
          listing.restore();
        }
      });

      it("closes the connections it opened", async () => {
        await seedOld(OLD_NAME);
        await seedOld(OTHER_NAME);
        await openAt(2_000);

        closeRaw();
        const closing = sinon.spy(FDBDatabase.prototype, "close");

        await Durability.oldDatabases("u1");

        sinon.assert.calledTwice(closing);
      });
    });

    describe("oldBatch()", () => {
      beforeEach(async () => {
        await openAt(2_000);
      });

      it("reads the owner's first batch and their pair", async () => {
        const pair = {id: "r-old", token: "statement-old"};

        await seedOld(OLD_NAME, {
          meta: {
            "replica:u1": pair,
            "replica:u2": {id: "r-other", token: "statement-other"},
          },
          records: [
            batchRecord(1, "u2"),
            batchRecord(2, null),
            batchRecord(3),
            batchRecord(4),
          ],
        });

        const {record, replica} = await Durability.oldBatch(OLD_NAME, "u1");

        assert.equal(record.seq, 3);
        assert.equal(record.actorKey, "u1");
        assert.deepStrictEqual(replica, pair);
      });

      it("reads a visitor's", async () => {
        const pair = {id: "r-old", token: "statement-old"};

        await seedOld(OLD_NAME, {
          meta: {"replica:anonymous": pair},
          records: [batchRecord(1), batchRecord(2, null)],
        });

        const {record, replica} = await Durability.oldBatch(OLD_NAME, null);

        assert.equal(record.seq, 2);
        assert.deepStrictEqual(replica, pair);
      });

      it("reads none for an owner with no batch and no pair", async () => {
        await seedOld(OLD_NAME, {records: [batchRecord(1, "u2")]});

        assert.deepStrictEqual(await Durability.oldBatch(OLD_NAME, "u1"), {
          record: null,
          replica: null,
        });
      });

      it("answers null for a database opened later than this page's, and takes up its clock", async () => {
        await seedOld(OLD_NAME, {
          meta: {clock: 5, openedAt: 3_000},
          records: [batchRecord(1)],
        });

        assert.isNull(await Durability.oldBatch(OLD_NAME, "u1"));
        assert.equal(Clock.last(), 5);
      });

      it("moves the clock past the database's", async () => {
        await seedOld(OLD_NAME, {meta: {clock: 5}, records: [batchRecord(1)]});
        await Durability.oldBatch(OLD_NAME, "u1");

        assert.equal(Clock.last(), 5);
      });

      it("passes over a clock too far ahead", async () => {
        await seedOld(OLD_NAME, {
          meta: {clock: (Date.now() + 3_600_000) * 1000},
          records: [batchRecord(1)],
        });

        const {record} = await Durability.oldBatch(OLD_NAME, "u1");

        assert.equal(record.seq, 1);
        assert.equal(Clock.last(), 0);
      });

      it("answers null for a database that is gone, and doesn't bring it back", async () => {
        assert.isNull(await Durability.oldBatch(OLD_NAME, "u1"));
        assert.notInclude(await databaseNames(), OLD_NAME);
      });

      it("answers null for a database it can't read", async () => {
        const {db} = await rawOpen(undefined, OLD_NAME);
        db.close();

        assert.isNull(await Durability.oldBatch(OLD_NAME, "u1"));
      });

      it("yields to a tab deleting the database", async () => {
        await seedOld(OLD_NAME);
        closeRaw();

        // A read that never ends, so that nothing but the delete closes its connection.
        let reading;

        const hasRead = new Promise((resolve) => {
          reading = sinon
            .stub(FDBObjectStore.prototype, "openCursor")
            .callsFake(() => {
              resolve();

              return {};
            });
        });

        const opening = sinon.spy(globalThis.indexedDB, "open");

        Durability.oldBatch(OLD_NAME, "u1");
        await hasRead;

        // Closed with the rest in the cleanup, which would otherwise hang had it not yielded.
        raw.push(opening.firstCall.returnValue.result);

        await new Promise((resolve, reject) => {
          const request = globalThis.indexedDB.deleteDatabase(OLD_NAME);

          request.onblocked = () => reject(new Error("the delete is blocked"));
          request.onerror = () => reject(request.error);
          request.onsuccess = () => resolve();
        });

        sinon.assert.calledOnce(reading);
        assert.notInclude(await databaseNames(), OLD_NAME);
      });

      it("gives up on a database that doesn't open in time", async () => {
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        sinon.stub(Durability, "CONNECT_TIMEOUT_MS").value(10);

        await seedOld(OLD_NAME);

        // The seed's own connections hold the delete up, and the delete the open.
        const deleting = deleteDatabase(OLD_NAME);

        assert.isNull(await Durability.oldBatch(OLD_NAME, "u1"));

        closeRaw();
        await deleting;
      });

      it("closes a connection that comes too late", async () => {
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        sinon.stub(Durability, "CONNECT_TIMEOUT_MS").value(10);

        const request = {result: {close: sinon.spy()}};
        const opening = sinon
          .stub(globalThis.indexedDB, "open")
          .returns(request);

        assert.isNull(await Durability.oldBatch(OLD_NAME, "u1"));
        sinon.assert.notCalled(request.result.close);

        request.onsuccess();
        await waitForEventLoop();

        sinon.assert.calledOnce(request.result.close);
        opening.restore();
      });

      it("closes the connection it opened", async () => {
        await seedOld(OLD_NAME);

        closeRaw();
        const closing = sinon.spy(FDBDatabase.prototype, "close");

        await Durability.oldBatch(OLD_NAME, "u1");

        sinon.assert.calledOnce(closing);
      });
    });

    describe("forgetOldBatch()", () => {
      it("takes the batch out of the queue", async () => {
        const record = batchRecord(1);

        await seedOld(OLD_NAME, {records: [record, batchRecord(2)]});

        assert.isTrue(await Durability.forgetOldBatch(OLD_NAME, record));
        assert.deepStrictEqual(await queuedSeqs(OLD_NAME), [2]);
      });

      it("leaves another batch under the same number", async () => {
        await seedOld(OLD_NAME, {records: [batchRecord(1)]});

        assert.isTrue(
          await Durability.forgetOldBatch(OLD_NAME, batchRecord(1)),
        );

        assert.deepStrictEqual(await queuedSeqs(OLD_NAME), [1]);
      });

      it("answers true for a batch already gone", async () => {
        await seedOld(OLD_NAME);

        assert.isTrue(
          await Durability.forgetOldBatch(OLD_NAME, batchRecord(1)),
        );
      });

      it("answers false for a database that is gone, and doesn't bring it back", async () => {
        assert.isFalse(
          await Durability.forgetOldBatch(OLD_NAME, batchRecord(1)),
        );

        assert.notInclude(await databaseNames(), OLD_NAME);
      });

      it("answers false when the delete fails", async () => {
        const record = batchRecord(1);

        await seedOld(OLD_NAME, {records: [record]});

        const deleting = sinon
          .stub(FDBObjectStore.prototype, "delete")
          .callsFake(function () {
            this.transaction.abort();
          });

        assert.isFalse(await Durability.forgetOldBatch(OLD_NAME, record));
        sinon.assert.calledOnce(deleting);
        deleting.restore();

        assert.deepStrictEqual(await queuedSeqs(OLD_NAME), [1]);
      });
    });

    describe("deleteOldDatabase()", () => {
      const LOCK_NAME = `${OLD_NAME}.open`;

      let releases;

      beforeEach(() => {
        releases = [];
      });

      afterEach(() => releases.forEach((release) => release()));

      // Holds the old database open the way a tab of its bundle does.
      const holdOpen = () =>
        new Promise((resolve) => {
          navigator.locks.request(
            LOCK_NAME,
            {mode: "shared"},
            () =>
              new Promise((release) => {
                releases.push(release);
                resolve();
              }),
          );
        });

      const isLockFree = () =>
        navigator.locks.request(
          LOCK_NAME,
          {ifAvailable: true, mode: "shared"},
          (lock) => lock !== null,
        );

      // Granted once the delete is over, since its lock is held until then.
      const deleteDone = () =>
        navigator.locks.request(LOCK_NAME, {mode: "shared"}, () => {});

      // The connections of the test's own are closed, since they would block the delete.
      const seedClosed = async (options) => {
        await seedOld(OLD_NAME, options);
        closeRaw();
      };

      it("deletes a database with nothing queued that no tab has open", async () => {
        await seedClosed();
        await openAt(2_000);

        assert.isTrue(await Durability.deleteOldDatabase(OLD_NAME));
        await deleteDone();

        assert.deepStrictEqual(await databaseNames(), [DATABASE_NAME]);
        assert.isTrue(await isLockFree());
      });

      it("flushes the clock to the disk before the delete", async () => {
        await seedClosed();
        await openAt(2_000);

        const start = FDBDatabase.prototype.transaction;
        const committed = sinon.spy();
        const modes = [];

        sinon.stub(FDBDatabase.prototype, "transaction").callsFake(function (
          ...args
        ) {
          const transaction = start.apply(this, args);

          if (args[1] === "readwrite") {
            modes.push(args[2]);
            transaction.addEventListener("complete", committed);
          }

          return transaction;
        });

        const deleting = sinon.spy(globalThis.indexedDB, "deleteDatabase");

        await Durability.deleteOldDatabase(OLD_NAME);
        await deleteDone();

        assert.deepStrictEqual(modes, [{durability: "strict"}]);
        sinon.assert.calledOnce(committed);
        sinon.assert.calledOnce(deleting);
        sinon.assert.callOrder(committed, deleting);
      });

      it("deletes a database with no time written down", async () => {
        await createSchema(OLD_NAME);
        closeRaw();
        await openAt(2_000);

        assert.isTrue(await Durability.deleteOldDatabase(OLD_NAME));
        await deleteDone();

        assert.notInclude(await databaseNames(), OLD_NAME);
      });

      it("keeps one a tab has open, and doesn't wait for that tab", async () => {
        await seedClosed();
        await openAt(2_000);
        await holdOpen();

        assert.isFalse(await Durability.deleteOldDatabase(OLD_NAME));
        assert.include(await databaseNames(), OLD_NAME);

        const {pending} = await navigator.locks.query();

        assert.deepStrictEqual(
          pending.filter(({name}) => name === LOCK_NAME),
          [],
        );
      });

      it("keeps one with a batch queued, of any user", async () => {
        await seedClosed({records: [batchRecord(1, "u2")]});
        await openAt(2_000);

        assert.isFalse(await Durability.deleteOldDatabase(OLD_NAME));
        assert.include(await databaseNames(), OLD_NAME);
        assert.isTrue(await isLockFree());
      });

      for (const [what, openedAt] of [
        ["after this page's", 3_000],
        ["in the same millisecond", 2_000],
      ]) {
        it(`keeps one opened ${what}`, async () => {
          await seedClosed({meta: {openedAt}});
          await openAt(2_000);

          assert.isFalse(await Durability.deleteOldDatabase(OLD_NAME));
          assert.include(await databaseNames(), OLD_NAME);
        });
      }

      it("keeps this page's own", async () => {
        await openAt(2_000);

        assert.isFalse(await Durability.deleteOldDatabase(DATABASE_NAME));
        assert.include(await databaseNames(), DATABASE_NAME);
      });

      it("keeps one when this page has opened no database", async () => {
        await seedClosed();

        assert.isFalse(await Durability.deleteOldDatabase(OLD_NAME));
        assert.include(await databaseNames(), OLD_NAME);
      });

      it("keeps one it can't read", async () => {
        const {db} = await rawOpen(undefined, OLD_NAME);
        db.close();

        await openAt(2_000);

        assert.isFalse(await Durability.deleteOldDatabase(OLD_NAME));
        assert.include(await databaseNames(), OLD_NAME);
      });

      it("doesn't bring back one that is gone", async () => {
        await openAt(2_000);

        assert.isFalse(await Durability.deleteOldDatabase(OLD_NAME));
        assert.notInclude(await databaseNames(), OLD_NAME);
      });

      it("reads the database under the lock, and closes it before the delete", async () => {
        await seedClosed();
        await openAt(2_000);

        const opening = sinon.spy(globalThis.indexedDB, "open");
        const closing = sinon.spy(FDBDatabase.prototype, "close");
        const deleting = sinon.spy(globalThis.indexedDB, "deleteDatabase");
        const locking = sinon.spy(navigator.locks, "request");

        await Durability.deleteOldDatabase(OLD_NAME);

        sinon.assert.callOrder(locking, opening, closing, deleting);

        await deleteDone();
      });

      it("holds the lock while the delete is blocked, until it's done", async () => {
        await seedOld(OLD_NAME);
        await openAt(2_000);

        const deleting = sinon.spy(globalThis.indexedDB, "deleteDatabase");

        assert.isTrue(await Durability.deleteOldDatabase(OLD_NAME));

        await new Promise((resolve) => {
          deleting.firstCall.returnValue.addEventListener("blocked", resolve);
        });

        await waitForEventLoop();

        assert.isFalse(await isLockFree());

        closeRaw();
        await deleteDone();

        assert.notInclude(await databaseNames(), OLD_NAME);
      });

      it("lists the database no more while the delete is blocked", async () => {
        await seedOld(OLD_NAME);
        await openAt(2_000);

        assert.deepStrictEqual(await listedNames(), [OLD_NAME]);

        await Durability.deleteOldDatabase(OLD_NAME);

        const opening = sinon.spy(globalThis.indexedDB, "open");

        assert.deepStrictEqual(await listedNames(), []);
        sinon.assert.notCalled(opening);

        closeRaw();
        await deleteDone();
      });

      it("moves the clock past the database's and writes it down first", async () => {
        const clock = (Date.now() + 60_000) * 1000;

        await seedClosed({meta: {clock}});
        await openAt(2_000);

        // Refused, so that what is stored by then is seen.
        const deleting = sinon
          .stub(globalThis.indexedDB, "deleteDatabase")
          .throws(new Error("no delete"));

        await Durability.deleteOldDatabase(OLD_NAME);
        deleting.restore();

        sinon.assert.calledOnce(deleting);
        assert.equal(Clock.last(), clock);
        assert.equal(await readMeta("clock"), clock);
      });

      it("leaves the clock where the database's is too far ahead", async () => {
        await seedClosed({meta: {clock: (Date.now() + 600_000) * 1000}});
        await openAt(2_000);

        assert.isTrue(await Durability.deleteOldDatabase(OLD_NAME));
        await deleteDone();

        assert.equal(Clock.last(), 0);
      });

      for (const [what, breakWrite] of [
        [
          "can't be started",
          () => {
            throw new Error("no write");
          },
        ],
        [
          "is aborted",
          (transaction) => {
            queueMicrotask(() => transaction.abort());

            return transaction;
          },
        ],
      ]) {
        it(`keeps the database, and the storage, when the clock's write ${what}`, async () => {
          await seedClosed();
          await openAt(2_000);

          const transacting = FDBDatabase.prototype.transaction;

          sinon
            .stub(FDBDatabase.prototype, "transaction")
            .callsFake(function (stores, mode, options) {
              if (this.name !== DATABASE_NAME || mode !== "readwrite") {
                return transacting.call(this, stores, mode, options);
              }

              return breakWrite(transacting.call(this, stores, mode, options));
            });

          assert.isFalse(await Durability.deleteOldDatabase(OLD_NAME));
          FDBDatabase.prototype.transaction.restore();

          assert.include(await databaseNames(), OLD_NAME);
          assert.isTrue(await isLockFree());
          assert.equal(Durability.mode, "indexeddb");
          assert.equal(Durability.inFlight, 0);
        });
      }

      it("lists the database again when the delete fails, and lets go of the lock", async () => {
        await seedClosed();
        await openAt(2_000);

        const request = {};

        const deleting = sinon
          .stub(globalThis.indexedDB, "deleteDatabase")
          .returns(request);

        // Settled also after a failed assertion, since the lock would hold up the tests that follow.
        try {
          assert.isTrue(await Durability.deleteOldDatabase(OLD_NAME));
          assert.isFalse(await isLockFree());
        } finally {
          deleting.restore();
          request.onerror?.();

          await deleteDone();
        }

        assert.isTrue(await isLockFree());
        assert.deepStrictEqual(await listedNames(), [OLD_NAME]);
      });

      it("answers false when the lock or the delete can't be asked for", async () => {
        await seedClosed();
        await openAt(2_000);

        const deleting = sinon
          .stub(globalThis.indexedDB, "deleteDatabase")
          .throws(new Error("no delete"));

        try {
          assert.isFalse(await Durability.deleteOldDatabase(OLD_NAME));
        } finally {
          deleting.restore();
        }

        const locking = sinon
          .stub(navigator.locks, "request")
          .rejects(new Error("no lock"));

        try {
          assert.isFalse(await Durability.deleteOldDatabase(OLD_NAME));
        } finally {
          locking.restore();
        }

        assert.include(await databaseNames(), OLD_NAME);
      });
    });

    describe("observeOldClock()", () => {
      const NOW = 1_756_100_000_000;

      // The furthest stamp the server takes.
      const FURTHEST = (NOW + 300_000) * 1000;

      beforeEach(() => {
        sinon.stub(Date, "now").returns(NOW);
      });

      it("takes up a clock within the server's allowance", () => {
        Durability.observeOldClock(FURTHEST);

        assert.equal(Clock.last(), FURTHEST);
      });

      it("passes over a clock further ahead", () => {
        Durability.observeOldClock(FURTHEST + 1);

        assert.equal(Clock.last(), 0);
      });

      it("never moves the clock back", () => {
        Clock.observe(FURTHEST);
        Durability.observeOldClock(NOW * 1000);

        assert.equal(Clock.last(), FURTHEST);
      });
    });

    describe("observeOldClocks()", () => {
      it("moves the clock past every other database's", async () => {
        const ahead = (Date.now() + 60_000) * 1000;

        await seedOld(OLD_NAME, {meta: {clock: ahead + 1}});
        await seedOld(OTHER_NAME, {meta: {clock: ahead}});
        await openAt(2_000);

        await Durability.observeOldClocks();

        assert.equal(Clock.last(), ahead + 1);
        assert.equal(Clock.stamp(), ahead + 2);
      });

      // The server would refuse every write stamped above it.
      it("passes over a clock too far ahead, and takes the rest", async () => {
        await seedOld(OLD_NAME, {
          meta: {clock: (Date.now() + 3_600_000) * 1000},
        });

        await seedOld(OTHER_NAME, {meta: {clock: 5}});
        await openAt(2_000);

        await Durability.observeOldClocks();

        assert.equal(Clock.last(), 5);
      });

      // A device clock set back leaves both the time and the stamps later than this page's.
      it("takes a database opened after this page's too", async () => {
        await seedOld(OLD_NAME, {meta: {clock: 5, openedAt: 3_000}});
        await openAt(2_000);

        await Durability.observeOldClocks();

        assert.equal(Clock.last(), 5);
      });

      it("takes none from a database of another layout", async () => {
        await seedOld("hologram.2.7.a1", {meta: {clock: 5}});
        await openAt(2_000);

        await Durability.observeOldClocks();

        assert.equal(Clock.last(), 0);
      });

      it("reads the rest when one can't be read", async () => {
        await seedOld(OLD_NAME, {meta: {clock: 5}});
        await rawOpen(undefined, OTHER_NAME);

        await Durability.observeOldClocks();

        assert.equal(Clock.last(), 5);
      });

      it("never throws when there is no storage", async () => {
        const indexedDB = globalThis.indexedDB;

        globalThis.indexedDB = undefined;

        try {
          await Durability.open();
          await Durability.observeOldClocks();
        } finally {
          globalThis.indexedDB = indexedDB;
        }

        assert.equal(Clock.last(), 0);
      });
    });
  });

  describe("the time the database was opened", () => {
    it("is written down and kept", async () => {
      sinon.stub(Date, "now").returns(1_000);

      await Durability.open();

      assert.equal(Durability.openedAt, 1_000);
      assert.equal(await readMeta("openedAt"), 1_000);
      await allStored();
    });

    it("isn't waited for while another tab holds the store", async () => {
      await createSchema();

      const other = await rawOpen();

      const meta = other.db
        .transaction(["meta"], "readwrite")
        .objectStore("meta");

      let held = true;

      const hold = () => {
        if (held) {
          meta.get("cursor").onsuccess = hold;
        }
      };

      hold();

      sinon.stub(Date, "now").returns(1_000);

      let timeout;

      try {
        const opened = await Promise.race([
          Durability.open().then(() => true),
          new Promise((resolve) => {
            timeout = setTimeout(() => resolve(false), 500);
          }),
        ]);

        assert.isTrue(opened);
        assert.equal(Durability.mode, "indexeddb");
        assert.equal(Durability.inFlight, 1);
      } finally {
        clearTimeout(timeout);
        held = false;
        other.db.close();
      }

      await allStored();

      assert.equal(await readMeta("openedAt"), 1_000);
    });

    it("moves with each page load", async () => {
      await createSchema();
      await writeMeta({openedAt: 1_000});

      sinon.stub(Date, "now").returns(2_000);

      await Durability.open();

      assert.equal(Durability.openedAt, 2_000);
      assert.equal(await readMeta("openedAt"), 2_000);
    });

    it("is never stored older than the one before", async () => {
      await createSchema();
      await writeMeta({openedAt: 3_000});

      sinon.stub(Date, "now").returns(2_000);

      await Durability.open();

      assert.equal(await readMeta("openedAt"), 3_000);

      // What other databases are compared against, which a raised time would make pass for older.
      assert.equal(Durability.openedAt, 2_000);
    });

    it("outlives a clear", async () => {
      sinon.stub(Date, "now").returns(1_000);

      await Durability.open();
      await Durability.load();
      await Durability.clear();

      assert.equal(await readMeta("openedAt"), 1_000);
    });

    // The tab hasn't joined its group yet, so it can't tell whether the rows are its to wipe.
    it("keeps the store when it can't be written", async () => {
      await seedPreviousLoad();

      sinon.stub(Date, "now").returns(1_000);

      const put = sinon
        .stub(FDBObjectStore.prototype, "put")
        .throws(new DOMException("full", "QuotaExceededError"));

      await Durability.open();
      await allStored();

      sinon.assert.calledOnce(put);
      put.restore();

      assert.equal(Durability.mode, "indexeddb");
      assert.equal(Durability.inFlight, 0);
      assert.equal(Durability.openedAt, 1_000);
      assert.equal(await readMeta("cursor"), "place-1");
      assert.equal((await readAll("entities")).length, 1);
    });

    it("is none when no database opens", async () => {
      const {db} = await rawOpen(2);
      db.close();

      await Durability.open();

      assert.isNull(Durability.openedAt);
    });

    it("is forgotten by a reset", async () => {
      await Durability.open();
      await Durability.reset();

      assert.isNull(Durability.openedAt);
    });
  });

  describe("groupName()", () => {
    it("names a visitor's group", () => {
      assert.equal(Durability.groupName(null), `${DATABASE_NAME}.anonymous`);
    });

    it("names a user's group with the server's text for them", () => {
      assert.equal(Durability.groupName("i7"), `${DATABASE_NAME}.i7`);
    });

    it("is the group over another database when given its name", () => {
      assert.equal(
        Durability.groupName(null, "hologram.1.7.a1"),
        "hologram.1.7.a1.anonymous",
      );
    });

    it("keeps a user whose id is the word anonymous out of the visitors' group", () => {
      assert.notEqual(
        Durability.groupName("sanonymous"),
        Durability.groupName(null),
      );
    });
  });

  describe("load()", () => {
    it("asks for an identity when the group's store fails while it is being read", async () => {
      await Durability.open();

      const loading = Durability.load();

      Durability.detach();
      await loading;

      assert.isTrue(Replica.awaitingOwn);
    });

    it("asks for an identity when the store is taken for a new version while it is being read", async () => {
      await Durability.open();

      const loading = Durability.load();

      const {db} = await rawOpen(2);

      db.close();

      await loading;

      assert.equal(Durability.mode, "memory");
      assert.isTrue(Replica.awaitingOwn);
    });

    it("asks for an identity when the store is taken for a new version after the read", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      // The seed's own connections would block the upgrade.
      raw.forEach((connection) => connection.close());

      const {db} = await rawOpen(2);

      db.close();

      assert.equal(Durability.mode, "memory");
      assert.isTrue(Replica.awaitingOwn);
    });

    it("asks for no identity when a write fails after a read that found one", async () => {
      sinon.stub(Tabs, "storeLost");

      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();
      await Durability.persistFrame([unstorableRecord()], "place-2");

      Durability.restore(true);

      assert.equal(Durability.mode, "memory");
      assert.isFalse(Replica.awaitingOwn);
    });

    it("asks for an identity when a write fails after a read that found none", async () => {
      sinon.stub(Tabs, "storeLost");

      await Durability.open();
      await Durability.load();
      await Durability.persistFrame([unstorableRecord()], "place-2");

      Durability.restore(true);

      assert.equal(Durability.mode, "memory");
      assert.isTrue(Replica.awaitingOwn);
    });

    it("asks for no identity when the store goes after the restore", async () => {
      await Durability.open();
      await Durability.load();
      Durability.restore(true);

      Durability.detach();

      assert.isFalse(Replica.awaitingOwn);
    });

    it("asks for an identity when the store can't be read", async () => {
      await Durability.open();

      sinon
        .stub(FDBDatabase.prototype, "transaction")
        .throws(new DOMException("broken", "UnknownError"));

      await Durability.load();

      assert.equal(Durability.mode, "memory");
      assert.isTrue(Replica.awaitingOwn);
    });

    it("counts the stored batches", async () => {
      await createSchema();
      await writeBatches([batchRecord(1), batchRecord(2)]);

      await Durability.open();

      assert.equal(Durability.storedBatches, 0);

      await Durability.load();

      assert.equal(Durability.storedBatches, 2);
    });

    // The tab joins its group between the two, so what the store holds is read only once it is
    // listening (see DataLayer.boot).
    it("reads nothing until asked", async () => {
      await seedPreviousLoad();
      await Durability.open();

      assert.isNull(Durability.restore(true));

      await Durability.load();

      assert.equal(Durability.restore(true).cursor, "place-1");
    });

    it("does nothing in memory mode", async () => {
      await seedPreviousLoad();
      await Durability.load();

      assert.equal(Durability.mode, "memory");
      assert.isNull(Durability.restore(true));
      assert.notInclude(Logger.getLogs() ?? "", "read failed");
    });

    it("stays in memory mode when the read fails", async () => {
      await seedPreviousLoad();
      await Durability.open();

      sinon
        .stub(FDBDatabase.prototype, "transaction")
        .throws(new DOMException("The read was refused.", "UnknownError"));

      await Durability.load();

      assert.equal(Durability.mode, "memory");
      assert.isNull(Durability.restore(true));
      assert.include(Logger.getLogs(), "no durable storage (read failed");
    });

    // A store let go while it was read - another tab could not write, or needs a new version -
    // leaves this tab leading itself, and the stored identity and queue are the group leader's.
    it("keeps nothing it read once the store was let go meanwhile", async () => {
      await seedPreviousLoad();
      await Durability.open();

      const loading = Durability.load();

      Durability.detach();

      await loading;

      assert.equal(Durability.mode, "memory");
      assert.isNull(Durability.restore(true));
    });

    // Another tab moving the database on ends this tab's group, and the stored identity and queue
    // are for whichever tab leads after the upgrade.
    it("keeps nothing it read when the database closes for a new version before the restore", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      // The seed's own connections would block the upgrade.
      raw.forEach((connection) => connection.close());

      const {db} = await rawOpen(2);

      db.close();

      assert.equal(Durability.mode, "memory");
      assert.isNull(Durability.restore(true));
    });

    // The group ends with a store failure another tab reported, and a follower that took a fresh
    // identity and let its batches go would take both back.
    it("keeps nothing it read once the store was let go before the restore", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      Durability.detach();

      assert.isNull(Durability.restore(true));
    });

    // A tab that moved to another group while this read ran loads again for that group, and what
    // this read found would be taken up as that group's.
    it("keeps nothing it read once the read stopped being current", async () => {
      await seedPreviousLoad();
      await Durability.open();

      let current = true;

      const loading = Durability.load(() => current);

      current = false;

      await loading;

      assert.equal(Durability.mode, "indexeddb");
      assert.isNull(Durability.restore(true));
    });

    // The move the tab went on to reads the store for itself.
    it("keeps storing when a read that stopped being current fails", async () => {
      await Durability.open();

      const starting = sinon.spy(FDBDatabase.prototype, "transaction");
      let current = true;

      const loading = Durability.load(() => current);

      current = false;
      starting.firstCall.returnValue.abort();

      await loading;

      assert.equal(Durability.mode, "indexeddb");
    });
  });

  describe("noteWrite()", () => {
    it("takes an id when it knows of no write", () => {
      Durability.noteWrite("write-1");

      assert.equal(Durability.writeId, "write-1");
    });

    it("takes a newer id", () => {
      Durability.writeId = "write-1";

      Durability.noteWrite("write-2");

      assert.equal(Durability.writeId, "write-2");
    });

    // A frame held while the tab started can be older than the rows it read from the store.
    it("leaves an older id", () => {
      Durability.writeId = "write-2";

      Durability.noteWrite("write-1");

      assert.equal(Durability.writeId, "write-2");
    });
  });

  describe("asking the browser to keep the data", () => {
    let persistStub, previousNavigator;

    // Neither exists under jsdom, so both are installed here and taken back down after - a stub
    // left on the global would answer for every suite that runs later in this process.
    const equipBrowser = (state) => {
      persistStub = sinon.stub().resolves(true);

      navigator.storage = {persist: persistStub};

      navigator.permissions = {
        query:
          state === null
            ? sinon.stub().rejects(new TypeError("unknown permission"))
            : sinon.stub().resolves({state}),
      };
    };

    beforeEach(() => {
      previousNavigator = {
        permissions: navigator.permissions,
        storage: navigator.storage,
      };
    });

    afterEach(() => {
      navigator.permissions = previousNavigator.permissions;
      navigator.storage = previousNavigator.storage;
    });

    it("asks the browser to keep the data the first time a batch is stored", async () => {
      equipBrowser("granted");

      await Durability.open();
      await Durability.load();
      await Durability.fileBatch(unfiledBatch());
      await waitForEventLoop();

      assert.isTrue(persistStub.calledOnce);
      assert.isTrue(Durability.persisted);
    });

    it("asks once, however many batches are stored", async () => {
      equipBrowser("granted");

      await Durability.open();
      await Durability.load();
      await Durability.fileBatch(unfiledBatch());
      await Durability.fileBatch(unfiledBatch());
      await waitForEventLoop();

      assert.isTrue(persistStub.calledOnce);
    });

    // The whole of how a dialog is avoided: the permission is READ first, and `prompt` means
    // asking would raise one.
    it("does not ask where the browser would put a dialog in front of the user", async () => {
      equipBrowser("prompt");

      await Durability.open();
      await Durability.load();
      await Durability.fileBatch(unfiledBatch());
      await waitForEventLoop();

      assert.isFalse(persistStub.called);
      assert.isFalse(Durability.persisted);
    });

    // Safari knows no such permission and never prompts - and its seven-day eviction is what makes
    // this worth doing at all, so an unknown permission is the case to go ahead on.
    it("asks where the browser does not know the permission", async () => {
      equipBrowser(null);

      await Durability.open();
      await Durability.load();
      await Durability.fileBatch(unfiledBatch());
      await waitForEventLoop();

      assert.isTrue(persistStub.calledOnce);
    });

    it("records a refusal", async () => {
      equipBrowser("denied");
      persistStub.resolves(false);

      await Durability.open();
      await Durability.load();
      await Durability.fileBatch(unfiledBatch());
      await waitForEventLoop();

      assert.isFalse(Durability.persisted);
      assert.include(Logger.getLogs(), "did not agree to keep");
    });

    it("asks nothing in memory mode", async () => {
      equipBrowser("granted");

      await Durability.fileBatch(unfiledBatch());
      await waitForEventLoop();

      assert.equal(Durability.mode, "memory");
      assert.isFalse(persistStub.called);
      assert.isNull(Durability.persisted);
    });
  });

  describe("fileBatch()", () => {
    it("writes the batch, its number and the clock together", async () => {
      await Durability.open();
      await Durability.load();

      Clock.observe(1_756_100_000_123_004);

      const batch = unfiledBatch();

      await Durability.fileBatch(batch);

      assert.equal(batch.seq, 1);

      assert.deepStrictEqual(await readAll("queue"), [
        {...batchRecord(1), id: batch.id},
      ]);

      assert.equal(await readMeta("seq"), 1);
      assert.equal(await readMeta("clock"), 1_756_100_000_123_004);
    });

    // The sender waits on this one write before a batch goes out, so what it answers has to stay
    // pending until the batch is DOWN - not merely until it has been asked for. Nothing in flight
    // at the moment it settles is what says so, and one thing in flight before that is what says
    // the batch and its number went in a single transaction rather than two.
    it("answers a promise that settles once the batch is stored", async () => {
      await Durability.open();
      await Durability.load();

      const batch = unfiledBatch();
      const filing = Durability.fileBatch(batch);

      assert.equal(Durability.inFlight, 1);

      await filing;

      assert.equal(Durability.inFlight, 0);
      assert.deepStrictEqual(await readAll("queue"), [batch.record()]);
    });

    // What tells a batch the store holds from one that exists only in its tab.
    describe("whether it was stored", () => {
      it("answers so once the batch is down", async () => {
        await Durability.open();
        await Durability.load();

        const batch = unfiledBatch();

        assert.isTrue(await Durability.fileBatch(batch));
        assert.deepStrictEqual(await readAll("queue"), [batch.record()]);
      });

      it("answers not when the write failed", async () => {
        await Durability.open();
        await Durability.load();
        await writeMeta({seq: 41});

        const opening = sinon.spy(FDBDatabase.prototype, "transaction");
        const filing = Durability.fileBatch(unfiledBatch());

        opening.lastCall.returnValue.abort();

        assert.isFalse(await filing);
        assert.deepStrictEqual(await readAll("queue"), []);
        assert.equal(await readMeta("seq"), 41);
      });

      // The tab joined another group while the write ran.
      it("leaves the store to the group of the tab's new visit", async () => {
        const losing = sinon.stub(Tabs, "storeLost");

        await Durability.open();
        await Durability.load();

        let visit = "visit-left";

        sinon.stub(Tabs, "visit").get(() => visit);
        sinon.stub(Tabs, "isVisit").callsFake((given) => given === visit);

        const opening = sinon.spy(FDBDatabase.prototype, "transaction");
        const filing = Durability.fileBatch(unfiledBatch());

        visit = "visit-joined";
        opening.lastCall.returnValue.abort();

        assert.isFalse(await filing);
        assert.notEqual(Durability.mode, "memory");
        sinon.assert.notCalled(losing);
      });

      it("answers not with nowhere to file it", async () => {
        assert.isFalse(await Durability.fileBatch(unfiledBatch()));
      });
    });

    // The later batch may name a row the earlier one created, so it can't go out ahead of it.
    it("stores no batch behind one whose transaction aborted", async () => {
      sinon.stub(Tabs, "storeLost");

      await Durability.open();
      await Durability.load();

      const starting = sinon.spy(FDBDatabase.prototype, "transaction");
      const first = unfiledBatch();
      const second = unfiledBatch();
      const filings = [
        Durability.fileBatch(first),
        Durability.fileBatch(second),
      ];

      starting.firstCall.returnValue.abort();

      assert.deepStrictEqual(await Promise.all(filings), [false, false]);
      assert.isNull(first.seq);
      assert.isNull(second.seq);
      assert.deepStrictEqual(await readAll("queue"), []);
    });

    // The earlier one was filed for the group the tab has left, and its failure is that group's,
    // which ends no write of the group the tab is in now.
    it("stores a batch of the tab's new visit behind one of its last visit that aborted", async () => {
      sinon.stub(Tabs, "storeLost");

      await Durability.open();
      await Durability.load();

      let visit = "visit-left";

      sinon.stub(Tabs, "visit").get(() => visit);
      sinon.stub(Tabs, "isVisit").callsFake((given) => given === visit);

      const starting = sinon.spy(FDBDatabase.prototype, "transaction");
      const first = Durability.fileBatch(unfiledBatch());

      visit = "visit-joined";

      const later = unfiledBatch("u2");
      const second = Durability.fileBatch(later);

      starting.firstCall.returnValue.abort();

      assert.isFalse(await first);
      assert.isTrue(await second);
      assert.deepStrictEqual(
        (await readAll("queue")).map((record) => record.seq),
        [later.seq],
      );
    });

    // An action that started under the user of the left visit closes in the new one, and may name a
    // row the batch that aborted created. A batch of another user in between doesn't break the line.
    it("stores no batch of the same user filed in the new visit behind one that aborted", async () => {
      const losing = sinon.stub(Tabs, "storeLost");

      await Durability.open();
      await Durability.load();

      let visit = "visit-left";

      sinon.stub(Tabs, "visit").get(() => visit);
      sinon.stub(Tabs, "isVisit").callsFake((given) => given === visit);

      const starting = sinon.spy(FDBDatabase.prototype, "transaction");
      const first = Durability.fileBatch(unfiledBatch("u1"));

      visit = "visit-joined";

      const other = unfiledBatch("u2");
      const second = Durability.fileBatch(other);
      const third = Durability.fileBatch(unfiledBatch("u1"));
      const next = unfiledBatch("u2");
      const fourth = Durability.fileBatch(next);

      starting.firstCall.returnValue.abort();

      assert.deepStrictEqual(
        await Promise.all([first, second, third, fourth]),
        [false, true, false, true],
      );

      assert.deepStrictEqual(
        (await readAll("queue")).map((record) => record.seq),
        [other.seq, next.seq],
      );

      assert.equal(Durability.mode, "indexeddb");
      sinon.assert.notCalled(losing);
    });

    // Under its own user, although another one is signed in by then.
    it("stores a batch filed again after its transaction aborted under the next number", async () => {
      await Durability.open();
      await Durability.load();
      await writeMeta({seq: 41});

      let visit = "visit-left";

      sinon.stub(Tabs, "visit").get(() => visit);
      sinon.stub(Tabs, "isVisit").callsFake((given) => given === visit);

      const starting = sinon.spy(FDBDatabase.prototype, "transaction");
      const batch = unfiledBatch("u1");
      const filing = Durability.fileBatch(batch);

      visit = "visit-joined";
      LocalDatabase.actorKey = "u2";

      starting.lastCall.returnValue.abort();

      assert.isFalse(await filing);
      assert.isTrue(await Durability.fileBatch(batch));
      assert.equal(batch.seq, 42);
      assert.deepStrictEqual(await readAll("queue"), [batch.record()]);
    });

    it("holds a batch back until the earlier one of its user is stored", async () => {
      await Durability.open();
      await Durability.load();

      let visit = "visit-left";

      sinon.stub(Tabs, "visit").get(() => visit);
      sinon.stub(Tabs, "isVisit").callsFake((given) => given === visit);

      const starting = sinon.spy(FDBDatabase.prototype, "transaction");
      const first = unfiledBatch("u1");
      const second = unfiledBatch("u1");
      const filing = Durability.fileBatch(first);

      visit = "visit-joined";

      starting.lastCall.returnValue.abort();

      assert.isFalse(await filing);
      assert.isFalse(await Durability.fileBatch(second));
      assert.isFalse(await Durability.fileBatch(second));
      assert.isNull(second.seq);

      assert.isTrue(await Durability.fileBatch(first));
      assert.isTrue(await Durability.fileBatch(second));

      assert.deepStrictEqual(await readAll("queue"), [
        first.record(),
        second.record(),
      ]);
    });

    it("keeps the store over a batch of the user the tab is back to behind one that aborted", async () => {
      const losing = sinon.stub(Tabs, "storeLost");

      await Durability.open();
      await Durability.load();

      let visit = "visit-left";

      sinon.stub(Tabs, "visit").get(() => visit);
      sinon.stub(Tabs, "isVisit").callsFake((given) => given === visit);

      const starting = sinon.spy(FDBDatabase.prototype, "transaction");
      const first = unfiledBatch("u1");
      const second = unfiledBatch("u1");
      const filings = [Durability.fileBatch(first)];

      visit = "visit-back";
      LocalDatabase.actorKey = "u1";

      filings.push(Durability.fileBatch(second));

      starting.firstCall.returnValue.abort();

      assert.deepStrictEqual(await Promise.all(filings), [false, false]);
      assert.equal(Durability.mode, "indexeddb");
      sinon.assert.notCalled(losing);

      const again = [Durability.fileBatch(first), Durability.fileBatch(second)];

      assert.deepStrictEqual(await Promise.all(again), [true, true]);

      assert.deepStrictEqual(await readAll("queue"), [
        first.record(),
        second.record(),
      ]);
    });

    // The one held back waited in line until the tab was back to its user. It's no failure of the
    // store then either.
    it("stores the next user's batch behind one held back when the tab got back to its user", async () => {
      const losing = sinon.stub(Tabs, "storeLost");

      await Durability.open();
      await Durability.load();

      let visit = "visit-1";

      sinon.stub(Tabs, "visit").get(() => visit);
      sinon.stub(Tabs, "isVisit").callsFake((given) => given === visit);

      const starting = sinon.spy(FDBDatabase.prototype, "transaction");
      const first = Durability.fileBatch(unfiledBatch("u1"));

      visit = "visit-2";
      LocalDatabase.actorKey = "u2";

      const held = Durability.fileBatch(unfiledBatch("u1"));
      const next = unfiledBatch("u2");
      const filing = Durability.fileBatch(next);

      visit = "visit-3";
      LocalDatabase.actorKey = "u1";

      starting.firstCall.returnValue.abort();

      assert.deepStrictEqual(await Promise.all([first, held, filing]), [
        false,
        false,
        true,
      ]);

      assert.deepStrictEqual(
        (await readAll("queue")).map((batch) => batch.seq),
        [next.seq],
      );

      assert.equal(Durability.mode, "indexeddb");
      sinon.assert.notCalled(losing);
    });

    // The one right ahead of it aborted too, and is another user's.
    it("stores no batch of the same user behind one that aborted two filings back", async () => {
      sinon.stub(Tabs, "storeLost");

      await Durability.open();
      await Durability.load();

      let visit = "visit-1";

      sinon.stub(Tabs, "visit").get(() => visit);
      sinon.stub(Tabs, "isVisit").callsFake((given) => given === visit);

      const starting = sinon.spy(FDBDatabase.prototype, "transaction");
      const first = Durability.fileBatch(unfiledBatch("u1"));

      visit = "visit-2";

      const second = Durability.fileBatch(unfiledBatch("u2"));

      visit = "visit-3";

      const third = Durability.fileBatch(unfiledBatch("u1"));

      starting.firstCall.returnValue.abort();
      starting.secondCall.returnValue.abort();

      assert.deepStrictEqual(await Promise.all([first, second, third]), [
        false,
        false,
        false,
      ]);

      assert.deepStrictEqual(await readAll("queue"), []);
    });

    // Waiting for the first to settle before starting the next would leave the next one out of the
    // store, and it would go out alone while the first waits there for a later page load.
    it("stores every filing in line when the tab lets go of the store", async () => {
      await Durability.open();
      await Durability.load();

      const first = unfiledBatch();
      const second = unfiledBatch();
      const filings = [
        Durability.fileBatch(first),
        Durability.fileBatch(second),
      ];

      Durability.detach();

      assert.deepStrictEqual(await Promise.all(filings), [true, true]);
      assert.equal(first.seq, 1);
      assert.equal(second.seq, 2);
      assert.equal((await readAll("queue")).length, 2);
    });

    it("numbers the batch above the stored counter", async () => {
      await Durability.open();
      await Durability.load();
      await storeBatch(4);

      const batch = unfiledBatch();

      await Durability.fileBatch(batch);

      assert.equal(batch.seq, 5);
      assert.equal(await readMeta("seq"), 5);
    });

    // The ordinary state of a browser that has been using the app: every batch was answered and
    // dropped from the queue, and the counter is the only thing that remembers what has been spent.
    // Numbering from the queue alone would start again at 1, on numbers the server has already
    // answered - so it would answer the new batch from the record of an old one.
    it("numbers the batch above the counter when the queue is empty", async () => {
      await Durability.open();
      await Durability.load();
      await storeBatch(9);
      await Durability.forgetBatch(9);

      const batch = unfiledBatch();

      await Durability.fileBatch(batch);

      assert.deepStrictEqual(await readAll("queue"), [batch.record()]);
      assert.equal(batch.seq, 10);
    });

    // The two part in a store an earlier build failed on, which dropped the counter and kept the
    // queue - and counting from below a stored batch would hand its number to something else, whose
    // record would then overwrite it.
    it("numbers the batch above every stored batch when the counter was dropped", async () => {
      await Durability.open();
      await Durability.load();
      await writeBatches([batchRecord(7)]);

      const batch = unfiledBatch();

      await Durability.fileBatch(batch);

      assert.equal(batch.seq, 8);
      assert.equal(await readMeta("seq"), 8);
    });

    // Two tabs filing at the same moment is the case this exists for: the lock is what makes the
    // second read the first one's number rather than the number they both started from.
    it("numbers two batches filed at once apart", async () => {
      await Durability.open();
      await Durability.load();

      const first = unfiledBatch();
      const second = unfiledBatch();

      await Promise.all([
        Durability.fileBatch(first),
        Durability.fileBatch(second),
      ]);

      assert.sameMembers([first.seq, second.seq], [1, 2]);

      assert.sameMembers(
        (await readAll("queue")).map((record) => record.seq),
        [1, 2],
      );
    });

    it("leaves the batch unnumbered in memory mode", async () => {
      const batch = unfiledBatch();

      assert.isFalse(await Durability.fileBatch(batch));

      assert.isNull(batch.seq);
      assert.equal(Durability.mode, "memory");
      assert.equal(Durability.inFlight, 0);
    });

    it("answers that the batch is stored", async () => {
      await Durability.open();
      await Durability.load();

      assert.isTrue(await Durability.fileBatch(unfiledBatch()));
    });

    // The number was read and put on the batch inside a transaction that then failed, so nothing
    // records it and another tab can file under it.
    it("leaves the caller's number on a batch when the store failed on the spot", async () => {
      await Durability.open();
      await Durability.load();

      sinon
        .stub(FDBDatabase.prototype, "transaction")
        .throws(new DOMException("broken", "UnknownError"));

      const batch = unfiledBatch();
      const filing = Durability.fileBatch(batch);

      assert.equal(Durability.mode, "memory");

      batch.seal(7);

      assert.isFalse(await filing);
      assert.equal(batch.seq, 7);
    });

    it("takes the number back when the batch can't be stored", async () => {
      await Durability.open();
      await Durability.load();

      const batch = unfiledBatch();

      batch.append({
        entity_id: "t2",
        entity_type: "MyApp.Task",
        op: "delete",
        held: () => {},
      });

      const sealing = sinon.spy(batch, "seal");

      assert.isFalse(await Durability.fileBatch(batch));

      sinon.assert.calledOnceWithExactly(sealing, 1);
      assert.isNull(batch.seq);
      assert.equal(Durability.mode, "memory");
      assert.deepStrictEqual(await readAll("queue"), []);
    });
  });

  describe("persistFrame()", () => {
    it("writes the final point with the place", async () => {
      await Durability.open();
      await Durability.load();
      await Durability.persistFrame([], "place-1", [], 12);

      assert.equal(await readMeta("finalSeq"), 12);
    });

    // A frame naming no place can come mid-fill, with the rows of a type still to come unstored.
    it("leaves the stored final point alone for a frame naming no place", async () => {
      await Durability.open();
      await Durability.load();
      await Durability.persistFrame([], "place-1", [], 12);
      await Durability.persistFrame([], null, [], 20);

      assert.equal(await readMeta("finalSeq"), 12);
    });

    it("leaves the stored final point alone for a frame of the same digest naming no place", async () => {
      LocalDatabase.adoptSyncTokensDigest("digest-1");

      await Durability.open();
      await Durability.load();
      await Durability.persistFrame([], "place-1", [], 12);
      await Durability.persistFrame([], null, [], 20);

      assert.equal(await readMeta("finalSeq"), 12);
      assert.equal(await readMeta("syncTokensDigest"), "digest-1");
    });

    it("takes the stored final point away for a frame of another digest naming no place", async () => {
      LocalDatabase.adoptSyncTokensDigest("digest-1");

      await Durability.open();
      await Durability.load();
      await Durability.persistFrame([], "place-1", [], 12);

      LocalDatabase.adoptSyncTokensDigest("digest-2");

      await Durability.persistFrame([], null, [], null);

      assert.equal(await readMeta("cursor"), "place-1");
      assert.isUndefined(await readMeta("finalSeq"));
      assert.equal(await readMeta("syncTokensDigest"), "digest-2");
    });

    it("takes the stored final point away for a place told with none", async () => {
      await Durability.open();
      await Durability.load();
      await Durability.persistFrame([], "place-1", [], 12);
      await Durability.persistFrame([], "place-2", [], null);

      assert.isUndefined(await readMeta("finalSeq"));
    });

    for (const [name, cursor] of [
      ["a place", "place-1"],
      ["no place", null],
    ]) {
      it(`writes the digest of the sync tokens with a frame naming ${name}`, async () => {
        LocalDatabase.adoptSyncTokensDigest("digest-1");

        await Durability.open();
        await Durability.load();
        await Durability.persistFrame([], cursor);

        assert.equal(await readMeta("syncTokensDigest"), "digest-1");
      });
    }

    it("writes the digest of the sync tokens held when the frame was handed over", async () => {
      LocalDatabase.adoptSyncTokensDigest("digest-1");

      await Durability.open();
      await Durability.load();

      const persisting = Durability.persistFrame([], "place-1");

      LocalDatabase.adoptSyncTokensDigest("digest-2");

      await persisting;

      assert.equal(await readMeta("syncTokensDigest"), "digest-1");
    });

    it("takes the stored digest of the sync tokens away when the one held is not known", async () => {
      LocalDatabase.adoptSyncTokensDigest("digest-1");

      await Durability.open();
      await Durability.load();
      await Durability.persistFrame([], "place-1");

      LocalDatabase.forgetFinal();

      await Durability.persistFrame([], null);

      assert.isUndefined(await readMeta("syncTokensDigest"));
    });

    it("writes a row's waiting numbers with its record", async () => {
      const record = {
        ...taskRecord("t1", "Draft copy"),
        waiting: {numbers: {server_updated_seq: 15}, own: true},
      };

      await Durability.open();
      await Durability.load();
      await Durability.persistFrame([record], "place-1", [], 12);

      assert.deepStrictEqual(await readAll("entities"), [record]);
    });

    it("puts a held row's record and deletes a gone row's", async () => {
      await Durability.open();
      await Durability.load();
      await Durability.persistFrame(
        [taskRecord("t1", "Draft copy"), taskRecord("t2", "Ship it")],
        "place-1",
      );

      await Durability.persistFrame(
        [{id: "t1", row: null, type: "MyApp.Task"}],
        "place-2",
      );

      assert.deepStrictEqual(await readAll("entities"), [
        taskRecord("t2", "Ship it"),
      ]);
    });

    // The row held in memory can be older than the stored one, so only the pair goes.
    it("takes a pair out of a stored set, leaving the rest of the record", async () => {
      const stored = {
        facts: {labels: ["l1"], tags: ["g1", "g2"]},
        id: "t1",
        row: {id: "t1", title: "Stored title"},
        type: "MyApp.Task",
      };

      await Durability.open();
      await Durability.load();
      await Durability.persistFrame([stored], "place-1");

      await Durability.persistFrame([], "place-2", [
        {id: "t1", relationship: "tags", targetIds: ["g2"], type: "MyApp.Task"},
      ]);

      assert.deepStrictEqual(await readAll("entities"), [
        {...stored, facts: {labels: ["l1"], tags: ["g1"]}},
      ]);
    });

    // The drop can be of a change the seq doesn't cover.
    it("takes how far the log went out of a record it takes a pair out of", async () => {
      const stored = (id) => ({
        facts: {tags: ["g1"]},
        id,
        logSeq: 7,
        row: {id},
        type: "MyApp.Task",
      });

      await Durability.open();
      await Durability.load();
      await Durability.persistFrame([stored("t1"), stored("t2")], "place-1");

      await Durability.persistFrame([], "place-2", [
        {id: "t1", relationship: "tags", targetIds: ["g1"], type: "MyApp.Task"},
      ]);

      assert.deepStrictEqual(await readAll("entities"), [
        {facts: {tags: []}, id: "t1", row: {id: "t1"}, type: "MyApp.Task"},
        stored("t2"),
      ]);
    });

    it("keeps how far the log went in a record that doesn't hold the pair to take out", async () => {
      const written = {
        facts: {tags: ["g1"]},
        id: "t1",
        logSeq: 7,
        row: {id: "t1"},
        type: "MyApp.Task",
      };

      await Durability.open();
      await Durability.load();

      await Durability.persistFrame([written], "place-1", [
        {id: "t1", relationship: "tags", targetIds: ["g2"], type: "MyApp.Task"},
      ]);

      assert.deepStrictEqual(await readAll("entities"), [written]);
    });

    it("takes pairs out of two sets of one record", async () => {
      const stored = {
        facts: {labels: ["l1", "x"], tags: ["g1", "x"]},
        id: "t1",
        row: {id: "t1", title: "Stored title"},
        type: "MyApp.Task",
      };

      await Durability.open();
      await Durability.load();
      await Durability.persistFrame([stored], "place-1");

      await Durability.persistFrame([], "place-2", [
        {
          id: "t1",
          relationship: "labels",
          targetIds: ["x"],
          type: "MyApp.Task",
        },
        {id: "t1", relationship: "tags", targetIds: ["x"], type: "MyApp.Task"},
      ]);

      assert.deepStrictEqual(await readAll("entities"), [
        {...stored, facts: {labels: ["l1"], tags: ["g1"]}},
      ]);
    });

    describe("a pair to take out of an inverse set", () => {
      beforeEach(() => {
        globalThis.Hologram.sync.model = {
          "MyApp.Tag": {
            attributes: {id: "id"},
            inverses: {
              tasks: {
                forward: "tags",
                reference: false,
                sort: [],
                toMany: true,
                type: "MyApp.Task",
              },
            },
            relationships: {},
            serverOnly: [],
          },
          "MyApp.Task": {
            attributes: {id: "id", title: "string"},
            relationships: {
              old_tags: {toMany: true, type: "MyApp.Tag"},
              tags: {toMany: true, type: "MyApp.Tag"},
            },
            serverOnly: [],
          },
        };

        Model.reset();
      });

      afterEach(() => {
        Model.reset();
      });

      const removal = [
        {id: "g1", relationship: "tasks", targetIds: ["t1"], type: "MyApp.Tag"},
      ];

      const tag = (extra) => ({
        facts: {labels: ["l1"], tasks: ["t1", "t2"]},
        id: "g1",
        row: {id: "g1"},
        type: "MyApp.Tag",
        ...extra,
      });

      const persist = async (stored) => {
        await Durability.open();
        await Durability.load();
        await Durability.persistFrame([stored], "place-1");
        await Durability.persistFrame([], "place-2", removal);

        return readAll("entities");
      };

      it("takes the whole set that reverses something else out", async () => {
        const stored = tag({
          inverses: {tasks: ["MyApp.Task", "old_tags"]},
          logSeq: 7,
        });

        assert.deepStrictEqual(await persist(stored), [
          tag({facts: {labels: ["l1"]}, inverses: {}}),
        ]);
      });

      it("takes the pair alone out of a set that reverses the same", async () => {
        const inverses = {tasks: ["MyApp.Task", "tags"]};

        assert.deepStrictEqual(await persist(tag({inverses})), [
          tag({facts: {labels: ["l1"], tasks: ["t2"]}, inverses}),
        ]);
      });

      it("takes the pair alone out of a set the record says nothing of", async () => {
        assert.deepStrictEqual(await persist(tag()), [
          tag({facts: {labels: ["l1"], tasks: ["t2"]}}),
        ]);
      });
    });

    it("judges a pair to take out against a record the same frame wrote", async () => {
      const written = {
        facts: {tags: ["g1", "g2"]},
        id: "t1",
        row: {id: "t1", title: "Written"},
        type: "MyApp.Task",
      };

      await Durability.open();
      await Durability.load();

      await Durability.persistFrame([written], "place-1", [
        {id: "t1", relationship: "tags", targetIds: ["g2"], type: "MyApp.Task"},
      ]);

      assert.deepStrictEqual(await readAll("entities"), [
        {...written, facts: {tags: ["g1"]}},
      ]);
    });

    it("passes over a pair to take out of a record it doesn't hold", async () => {
      await Durability.open();
      await Durability.load();

      await Durability.persistFrame([], "place-1", [
        {id: "t9", relationship: "tags", targetIds: ["g1"], type: "MyApp.Task"},
      ]);

      assert.deepStrictEqual(await readAll("entities"), []);
    });

    // The rows and the place go together, which is what stops a client naming a place it does not
    // hold the rows for - it would be told only what changed since, and the rows it never wrote
    // would be missing for good.
    it("writes a frame's rows and the place they are dated at", async () => {
      await Durability.open();
      await Durability.load();
      await Durability.persistFrame(
        [taskRecord("t1", "Draft copy")],
        "place-1",
      );

      assert.deepStrictEqual(await readAll("entities"), [
        taskRecord("t1", "Draft copy"),
      ]);

      assert.equal(await readMeta("cursor"), "place-1");
    });

    // Mid-fill the server names no place, and the one already stored still describes the rows that
    // were there before the fill started.
    it("leaves the stored place alone for a frame naming none", async () => {
      await Durability.open();
      await Durability.load();
      await Durability.persistFrame([], "place-1");
      await Durability.persistFrame([], null);

      assert.equal(await readMeta("cursor"), "place-1");
    });

    it("writes a fresh write id with the rows", async () => {
      await Durability.open();
      await Durability.load();
      await Durability.persistFrame([taskRecord("t1", "Draft")], "place-1");

      const first = await readMeta("write");

      assert.isString(first);
      assert.equal(Durability.writeId, first);

      await Durability.persistFrame([taskRecord("t1", "Ship it")], "place-2");

      const second = await readMeta("write");

      assert.isTrue(second > first);
      assert.equal(Durability.writeId, second);
    });

    // It changes the stored rows and leaves the place, so only the id tells them apart.
    it("writes a fresh write id for a frame naming no place", async () => {
      await Durability.open();
      await Durability.load();
      await Durability.persistFrame([], "place-1");

      const first = await readMeta("write");

      await Durability.persistFrame([taskRecord("t1", "Draft")], null);

      const second = await readMeta("write");

      assert.isTrue(second > first);
      assert.equal(Durability.writeId, second);
    });

    // A message made in the same turn names the frame's write.
    it("moves this tab's write id before the write lands", async () => {
      await Durability.open();
      await Durability.load();

      const writing = Durability.persistFrame([], "place-1");
      const id = Durability.writeId;

      assert.isString(id);

      await writing;

      assert.equal(await readMeta("write"), id);
    });

    // Where the frame comes from a stream, as SyncStream.tell relies on it.
    it("writes the write id the group is told of with the frame", async () => {
      const listeners = {};
      const posting = sinon.stub(Tabs, "post");

      sinon.stub(SyncStream, "scheduleRender");
      sinon.stub(Tabs, "postState");

      await Durability.open();
      await Durability.load();

      SyncStream.listen({
        addEventListener: (type, listener) => (listeners[type] = listener),
      });

      try {
        listeners.sync_deltas({
          data: JSON.stringify({
            applied_seq: null,
            cursor: "place-1",
            data_model_digest: "model-a",
            deltas: {},
            protocol_version: 7,
          }),
        });

        const [message, written] = posting.firstCall.args;

        await written;

        assert.isString(message.writeId);
        assert.equal(await readMeta("write"), message.writeId);
      } finally {
        SyncStream.served = false;
        SyncStream.servedDataModelDigest = null;
        SyncStream.syncCursor = null;
      }
    });

    it("writes each frame's own write id when another follows before it lands", async () => {
      await Durability.open();
      await Durability.load();

      const puts = sinon.spy(FDBObjectStore.prototype, "put");

      const first = Durability.persistFrame([], "place-1");
      const firstId = Durability.writeId;

      const second = Durability.persistFrame([], "place-2");
      const secondId = Durability.writeId;

      await Promise.all([first, second]);

      assert.deepStrictEqual(
        puts.args.filter(([, key]) => key === "write").map(([id]) => id),
        [firstId, secondId],
      );
    });

    it("writes where the clock stands", async () => {
      await Durability.open();
      await Durability.load();

      Clock.observe(1_756_100_000_123_004);

      await Durability.persistFrame([], "place-1");

      assert.equal(await readMeta("clock"), 1_756_100_000_123_004);
    });

    it("counts a transaction in flight until it completes", async () => {
      await Durability.open();
      await Durability.load();

      const writing = Durability.persistFrame([taskRecord("t1", "Draft")], "p");

      assert.equal(Durability.inFlight, 1);

      await writing;

      assert.equal(Durability.inFlight, 0);
    });

    // Silently, which is the part worth asserting: without the check the write is attempted
    // against a database that is not there, and a page with no storage would report a failure for
    // every frame it received.
    it("does nothing in memory mode", async () => {
      await Durability.persistFrame(
        [taskRecord("t1", "Draft copy")],
        "place-1",
      );

      assert.equal(Durability.mode, "memory");
      assert.equal(Durability.inFlight, 0);
      assert.notInclude(Logger.getLogs() ?? "", "durable storage stopped");
    });

    describe("with marks of a page's rows", () => {
      const MARKS = [{indexes: [0], seq: 7}];

      const storedMarks = async () =>
        (await readAll("queue")).map(({seq, syncedWriteIndexes}) => [
          seq,
          syncedWriteIndexes,
        ]);

      const persist = (marks, landing = null) =>
        Durability.persistFrame(
          [taskRecord("t1", "Draft copy")],
          null,
          [],
          null,
          landing,
          marks,
        );

      beforeEach(async () => {
        await Durability.open();
        await Durability.load();
      });

      it("adds them to the records they name, with the rows", async () => {
        await storeBatch(7, null);
        await storeBatch(8, null);

        await persist(MARKS);

        assert.deepStrictEqual(await storedMarks(), [
          [7, [0]],
          [8, []],
        ]);

        assert.deepStrictEqual(await readAll("entities"), [
          taskRecord("t1", "Draft copy"),
        ]);

        assert.equal(await readMeta("seq"), 8);
      });

      it("keeps the marks the record holds, the frame's own among them", async () => {
        const batch = new Batch(null);

        for (const id of ["t1", "t2", "t3"]) {
          batch.append({
            entity_id: id,
            entity_type: "MyApp.Task",
            op: "delete",
          });
        }

        batch.seal(7);

        await writeBatches([{...batch.record(), syncedWriteIndexes: [2]}]);

        await persist(MARKS, {
          appliedSeq: 7,
          rowKeys: new Set(["MyApp.Task t2"]),
        });

        assert.deepStrictEqual(await storedMarks(), [[7, [0, 1, 2]]]);
      });

      it("adds them to a record that has no marks field", async () => {
        const {syncedWriteIndexes: _syncedWriteIndexes, ...older} = batchRecord(
          7,
          null,
        );

        await writeBatches([older]);
        await persist(MARKS);

        assert.deepStrictEqual(await storedMarks(), [[7, [0]]]);
      });

      it("puts no record the queue let go of back", async () => {
        await persist(MARKS);

        assert.deepStrictEqual(await readAll("queue"), []);
      });

      it("leaves another user's record alone", async () => {
        await storeBatch(7, "u2");
        await persist(MARKS);

        assert.deepStrictEqual(await storedMarks(), [[7, []]]);
      });

      // They say something of the refused rows alone, unlike a frame's.
      it("adds none when the rows are refused", async () => {
        await storeBatch(7, null);
        await writeMeta({actorKey: "u2"});

        await persist(MARKS);

        assert.deepStrictEqual(await storedMarks(), [[7, []]]);
        assert.deepStrictEqual(await readAll("entities"), []);
      });
    });

    describe("with a landing", () => {
      const landing = (appliedSeq) => ({
        appliedSeq,
        rowKeys: new Set(["MyApp.Task t1"]),
      });

      const storedMarks = async () =>
        (await readAll("queue")).map(({seq, syncedWriteIndexes}) => ({
          seq,
          syncedWriteIndexes,
        }));

      // The batch's answer came first and the tab let go of it, so no batch in memory carries the
      // mark: stored apart, it would not go down at all, and a record whose delete is lost would
      // be folded over rows that already hold it on the next load.
      it("marks the writes naming the frame's rows on a stored record at or below the number", async () => {
        await Durability.open();
        await Durability.load();
        await storeBatch(7, null);

        await Durability.persistFrame(
          [taskRecord("t1", "Draft copy")],
          "place-1",
          [],
          12,
          landing(7),
        );

        assert.deepStrictEqual(await storedMarks(), [
          {seq: 7, syncedWriteIndexes: [0]},
        ]);
        assert.deepStrictEqual(await readAll("entities"), [
          taskRecord("t1", "Draft copy"),
        ]);
      });

      it("leaves a record above the number alone", async () => {
        await Durability.open();
        await Durability.load();
        await storeBatch(7, null);
        await storeBatch(8, null);

        await Durability.persistFrame([], "place-1", [], null, landing(7));

        assert.deepStrictEqual(await storedMarks(), [
          {seq: 7, syncedWriteIndexes: [0]},
          {seq: 8, syncedWriteIndexes: []},
        ]);
      });

      // Another user's batches are not this tab's to take up, so the frame says nothing of them.
      it("leaves another user's record alone", async () => {
        await Durability.open();
        await Durability.load();
        await storeBatch(7, "u2");

        await Durability.persistFrame([], "place-1", [], null, landing(7));

        assert.deepStrictEqual(await storedMarks(), [
          {seq: 7, syncedWriteIndexes: []},
        ]);
      });

      it("keeps the marks the record already holds", async () => {
        await Durability.open();
        await Durability.load();

        const batch = new Batch(null);

        batch.actorKey = null;
        batch.append({
          entity_id: "t2",
          entity_type: "MyApp.Task",
          op: "delete",
        });
        batch.append({
          entity_id: "t1",
          entity_type: "MyApp.Task",
          op: "delete",
        });
        batch.seal(7);

        await writeBatches([{...batch.record(), syncedWriteIndexes: [0]}]);

        await Durability.persistFrame([], "place-1", [], null, landing(7));

        assert.deepStrictEqual(await storedMarks(), [
          {seq: 7, syncedWriteIndexes: [0, 1]},
        ]);
      });

      // The record's shape is frozen: a record an older bundle wrote has no marks at all.
      it("marks a record that has no marks field", async () => {
        await Durability.open();
        await Durability.load();

        const {syncedWriteIndexes: _syncedWriteIndexes, ...older} = batchRecord(
          7,
          null,
        );

        await writeBatches([older]);

        await Durability.persistFrame([], "place-1", [], null, landing(7));

        assert.deepStrictEqual(await storedMarks(), [
          {seq: 7, syncedWriteIndexes: [0]},
        ]);
      });

      // See persistLanded: an earlier batch's number put down would walk the counter backwards.
      it("leaves the counter where it was", async () => {
        await Durability.open();
        await Durability.load();
        await storeBatch(7, null);
        await storeBatch(8, null);

        await Durability.persistFrame([], "place-1", [], null, landing(7));

        assert.equal(await readMeta("seq"), 8);
        assert.deepStrictEqual(await storedMarks(), [
          {seq: 7, syncedWriteIndexes: [0]},
          {seq: 8, syncedWriteIndexes: []},
        ]);
      });

      it("marks nothing for a frame naming no number", async () => {
        await Durability.open();
        await Durability.load();
        await storeBatch(7, null);

        await Durability.persistFrame([], "place-1", [], null, landing(null));

        assert.deepStrictEqual(await storedMarks(), [
          {seq: 7, syncedWriteIndexes: []},
        ]);
      });

      it("marks nothing without a landing", async () => {
        await Durability.open();
        await Durability.load();
        await storeBatch(7, null);

        await Durability.persistFrame([], "place-1", [], null);

        assert.deepStrictEqual(await storedMarks(), [
          {seq: 7, syncedWriteIndexes: []},
        ]);
      });

      // The rows stay out, but the queue is kept per user and the marks say what the server's rows
      // hold, which a later fill brings: left unmarked, the record would be folded over them.
      it("marks this user's record when the store belongs to another user", async () => {
        await Durability.open();
        await Durability.load();
        await storeBatch(7, null);
        await writeMeta({actorKey: "u2"});

        await Durability.persistFrame(
          [taskRecord("t1", "Draft copy")],
          "place-1",
          [],
          null,
          landing(7),
        );

        assert.deepStrictEqual(await storedMarks(), [
          {seq: 7, syncedWriteIndexes: [0]},
        ]);
        assert.deepStrictEqual(await readAll("entities"), []);
      });

      // Taken when the frame is stored: a frame heard later lands its own rows.
      it("marks the rows as they stood when asked", async () => {
        await Durability.open();
        await Durability.load();
        await storeBatch(7, null);

        const rowKeys = new Set(["MyApp.Task t1"]);
        const writing = Durability.persistFrame([], "place-1", [], null, {
          appliedSeq: 7,
          rowKeys,
        });

        rowKeys.clear();

        await writing;

        assert.deepStrictEqual(await storedMarks(), [
          {seq: 7, syncedWriteIndexes: [0]},
        ]);
      });
    });
  });

  describe("big integers", () => {
    const COUNTED = "MyApp.Counted";

    beforeEach(() => {
      globalThis.Hologram.sync.model = {
        [COUNTED]: {
          attributes: {id: "id", n: "integer"},
          relationships: {},
          serverOnly: [],
        },
      };

      Model.reset();
    });

    afterEach(() => {
      Model.reset();
    });

    it("brings a row's big integer back as the BigInt it was filed as", async () => {
      await Durability.open();
      await Durability.load();

      Deltas.apply({
        put_entity: {[COUNTED]: [{id: "c1", n: "9007199254740993"}]},
      });

      await Durability.persistFrame(
        [
          {
            facts: {},
            id: "c1",
            row: LocalDatabase.baseRow(COUNTED, "c1"),
            type: COUNTED,
          },
        ],
        "place-1",
      );

      LocalDatabase.reset();

      await Durability.load();
      Durability.restore(true);

      assert.strictEqual(
        LocalDatabase.baseRow(COUNTED, "c1").n,
        9007199254740993n,
      );
    });

    it("brings a queued write's big integer back as a BigInt", async () => {
      await Durability.open();
      await Durability.load();

      const batch = unfiledBatch();

      batch.writes[0] = {
        ...batch.writes[0],
        attribute_ops: {
          n: {
            increment: Model.unbox(Type.integer(9007199254740993n), "integer"),
          },
        },
      };

      await Durability.fileBatch(batch);

      const [record] = await Durability.queuedBatches();

      assert.strictEqual(
        record.writes[0].attribute_ops.n.increment,
        9007199254740993n,
      );
    });
  });

  describe("persistLanded()", () => {
    it("rewrites the record with the marks", async () => {
      await Durability.open();
      await Durability.load();

      const batch = sealedBatch(7);

      await writeBatches([batch.record()]);

      batch.land(new Set(["MyApp.Task t1"]));

      await Durability.persistLanded(batch);

      assert.deepStrictEqual(
        (await readAll("queue")).map((record) => record.syncedWriteIndexes),
        [[0]],
      );
    });

    // A frame can land the writes of a batch that is not the newest one sealed - the counter
    // belongs to whatever was sealed last, and putting this batch's number down would walk it
    // backwards, onto a number a later batch has already spent.
    it("leaves the counter where it was", async () => {
      await Durability.open();
      await Durability.load();
      await storeBatch(7);
      await storeBatch(8);

      await Durability.persistLanded(sealedBatch(7));

      assert.equal(await readMeta("seq"), 8);
    });

    // Another tab heard more frames and stored more marks: a mark lost is a move a later read of
    // the store promotes a second time.
    it("keeps the marks the record already holds", async () => {
      await Durability.open();
      await Durability.load();

      const batch = new Batch(null);

      batch.actorKey = "u1";
      batch.append({entity_id: "t1", entity_type: "MyApp.Task", op: "delete"});
      batch.append({entity_id: "t2", entity_type: "MyApp.Task", op: "delete"});
      batch.seal(7);

      await writeBatches([{...batch.record(), syncedWriteIndexes: [1]}]);

      batch.land(new Set(["MyApp.Task t1"]));

      await Durability.persistLanded(batch);

      assert.deepStrictEqual(
        (await readAll("queue")).map((record) => record.syncedWriteIndexes),
        [[0, 1]],
      );
    });

    // The record's shape is frozen: a record an older bundle wrote has no marks at all.
    it("takes a record with no marks as one with none landed", async () => {
      await Durability.open();
      await Durability.load();

      const batch = new Batch(null);

      batch.actorKey = "u1";
      batch.append({entity_id: "t1", entity_type: "MyApp.Task", op: "delete"});
      batch.seal(7);

      const {syncedWriteIndexes: _syncedWriteIndexes, ...older} =
        batch.record();

      await writeBatches([older]);

      batch.land(new Set(["MyApp.Task t1"]));

      await Durability.persistLanded(batch);

      assert.equal(Durability.mode, "indexeddb");

      assert.deepStrictEqual(
        (await readAll("queue")).map((record) => record.syncedWriteIndexes),
        [[0]],
      );
    });

    // A later frame's mark has its own write coming, behind that frame's rows: written here, it
    // would go down ahead of them.
    it("writes the marks as they stood when asked, not when the record answers", async () => {
      await Durability.open();
      await Durability.load();

      const batch = new Batch(null);

      batch.actorKey = "u1";
      batch.append({entity_id: "t1", entity_type: "MyApp.Task", op: "delete"});
      batch.append({entity_id: "t2", entity_type: "MyApp.Task", op: "delete"});
      batch.seal(7);

      await writeBatches([batch.record()]);

      batch.land(new Set(["MyApp.Task t1"]));

      const writing = Durability.persistLanded(batch);

      batch.land(new Set(["MyApp.Task t2"]));

      await writing;

      assert.deepStrictEqual(
        (await readAll("queue")).map((record) => record.syncedWriteIndexes),
        [[0]],
      );
    });

    // The tab that sent it was answered and let go of it: written back, the next page load would
    // send an answered batch again.
    it("writes nothing for a batch the queue no longer holds", async () => {
      await Durability.open();
      await Durability.load();
      await storeBatch(8);

      const batch = sealedBatch(7);

      batch.land(new Set(["MyApp.Task t1"]));

      await Durability.persistLanded(batch);

      assert.deepStrictEqual(
        (await readAll("queue")).map((record) => record.seq),
        [8],
      );
    });
  });

  describe("persistReplica()", () => {
    it("leaves another user's pair", async () => {
      const pair = {id: "r-other", token: "statement-other"};

      await Durability.open();
      await Durability.load();
      await writeMeta({"replica:u9": pair});

      await Durability.persistReplica({id: "r1", token: "statement"});

      assert.deepStrictEqual(await readPair("u9"), pair);
    });

    // The actor moves at a page visit while the pair stays the document's.
    it("writes under the user the pair was taken up for", async () => {
      await seedPreviousLoad();
      await writeMeta({"replica:u2": {id: "r-u2", token: "statement-u2"}});
      await Durability.open();
      await Durability.load();

      Durability.restore(true);

      LocalDatabase.actorKey = "u2";

      await Durability.persistReplica({id: "r-u1b", token: "statement-u1b"});

      assert.equal((await readPair("u1")).id, "r-u1b");
      assert.equal((await readPair("u2")).id, "r-u2");
    });

    it("keeps an id and the same id spelled as a string apart", async () => {
      await Durability.open();
      await Durability.load();

      LocalDatabase.actorKey = "i1";
      await Durability.persistReplica({id: "r-number", token: "statement"});

      LocalDatabase.actorKey = "s1";
      await Durability.persistReplica({id: "r-string", token: "statement"});

      assert.equal((await readPair("i1")).id, "r-number");
      assert.equal((await readPair("s1")).id, "r-string");
    });

    it("writes the pair", async () => {
      await Durability.open();
      await Durability.load();
      await Durability.persistReplica({id: "r1", token: "statement"});

      assert.deepStrictEqual(await readPair(), {
        id: "r1",
        token: "statement",
      });
    });

    // Writes to the store commit in the order they were made, so the last one settled is all of
    // them settled.
    it("answers the write for replicaWritten() to wait on", async () => {
      await Durability.open();
      await Durability.load();

      Durability.persistReplica({id: "r1", token: "statement"});

      const writing = Durability.persistReplica({
        id: "r2",
        token: "statement-2",
      });

      assert.strictEqual(Durability.replicaWritten(), writing);
      assert.isFalse(await isSettled(Durability.replicaWritten()));

      await writing;

      assert.isTrue(await isSettled(Durability.replicaWritten()));
    });

    // A tab that follows another user before that user's stream handed it a pair holds none, and
    // a pair of nulls stored would be taken up as the pair a later page load presents.
    it("leaves a stored pair when the tab holds none", async () => {
      const pair = {id: "r1", token: "statement"};

      await Durability.open();
      await Durability.load();
      await writeMeta({"replica:anonymous": pair});

      await Durability.persistReplica({id: null, token: null});

      assert.deepStrictEqual(await readPair(), pair);
    });

    it("leaves nothing for replicaWritten() to wait on in memory mode", async () => {
      Durability.persistReplica({id: "r1", token: "statement"});

      assert.isTrue(await isSettled(Durability.replicaWritten()));
    });
  });

  describe("readBase()", () => {
    it("answers the final point stored with the place, with the rows", async () => {
      await seedPreviousLoad({finalSeq: 12});
      await Durability.open();
      await Durability.load();

      assert.equal((await Durability.readBase("place-0")).finalSeq, 12);
    });

    it("answers the digest of the sync tokens stored with the rows", async () => {
      await seedPreviousLoad({syncTokensDigest: "digest-1"});
      await Durability.open();
      await Durability.load();

      assert.equal(
        (await Durability.readBase("place-0")).syncTokensDigest,
        "digest-1",
      );
    });

    it("answers the stored place and every row, when the place differs", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      assert.deepStrictEqual(await Durability.readBase("place-0"), {
        cursor: "place-1",
        finalSeq: null,
        landed: [],
        owner: "u1",
        placeIsWhole: true,
        records: [taskRecord("t1", "Draft copy")],
        syncTokensDigest: null,
        writeId: null,
      });
    });

    describe("a type the bundle declares lazy", () => {
      const PRODUCT = "MyApp.Product";

      const shipIt = (facts) => ({
        facts,
        id: "t2",
        row: {id: "t2", title: "Ship it"},
        type: "MyApp.Task",
      });

      const seedWithProduct = async (meta = {}) => {
        await seedPreviousLoad(meta);
        await writeRecords([
          {facts: {}, id: "p1", row: {id: "p1"}, type: PRODUCT},
          shipIt({products: ["p1"], tags: []}),
        ]);
      };

      beforeEach(() => {
        globalThis.Hologram.sync.lazyTypes = [PRODUCT];
        globalThis.Hologram.sync.model = {
          [PRODUCT]: {
            attributes: {id: "id"},
            relationships: {},
            serverOnly: [],
          },
          "MyApp.Task": {
            attributes: {id: "id", title: "string"},
            relationships: {products: {toMany: true, type: PRODUCT}},
            serverOnly: [],
          },
        };

        Model.reset();
      });

      afterEach(() => {
        Model.reset();
      });

      // A store a leader of an earlier build kept, which this bundle's leader hasn't written its
      // set into yet.
      it("leaves out the rows of a type stored before it turned lazy, and the pairs naming them", async () => {
        await seedWithProduct();
        await Durability.open();
        await Durability.load();

        const {records} = await Durability.readBase("place-0");

        assert.deepStrictEqual(records, [
          taskRecord("t1", "Draft copy"),
          shipIt({tags: []}),
        ]);
      });

      // Whatever goes wrong, it answers: a tab waits on it before it hears its group again.
      it("answers nothing when leaving them out fails", async () => {
        sinon.stub(LocalDatabase, "withoutStoredTypes").throws(new Error("x"));

        await seedWithProduct();
        await Durability.open();
        await Durability.load();

        assert.isNull(await Durability.readBase("place-0"));
      });

      // Rows of a type declared eager since can be partial (see SyncStream.placeIsWhole).
      it("answers the place as no whole pot when the store says other lazy types", async () => {
        await seedWithProduct();
        await Durability.open();
        await Durability.load();

        const {cursor, placeIsWhole} = await Durability.readBase("place-0");

        assert.equal(cursor, "place-1");
        assert.isFalse(placeIsWhole);
      });

      it("answers the place as a whole pot when the store says the bundle's lazy types", async () => {
        await seedWithProduct({lazyTypes: [PRODUCT]});
        await Durability.open();
        await Durability.load();

        const {placeIsWhole} = await Durability.readBase("place-0");

        assert.isTrue(placeIsWhole);
      });

      it("keeps the rows of a type stored while lazy", async () => {
        await seedWithProduct({lazyTypes: [PRODUCT]});
        await Durability.open();
        await Durability.load();

        const {records} = await Durability.readBase("place-0");

        assert.deepStrictEqual(records, [
          {facts: {}, id: "p1", row: {id: "p1"}, type: PRODUCT},
          taskRecord("t1", "Draft copy"),
          shipIt({products: ["p1"], tags: []}),
        ]);
      });
    });

    // The same place and the same write are the same rows.
    it("answers the stored place and no rows, when both the place and the write id are the ones given", async () => {
      await seedPreviousLoad({write: "write-1"});
      await Durability.open();
      await Durability.load();

      assert.deepStrictEqual(await Durability.readBase("place-1", "write-1"), {
        cursor: "place-1",
        owner: "u1",
        records: null,
        writeId: "write-1",
      });
    });

    // What an untold frame naming no place leaves: other rows, at the place that stood.
    for (const held of ["write-0", null]) {
      it(`answers every row, when the place is the one given and the write id is another (given: ${held})`, async () => {
        await seedPreviousLoad({write: "write-1"});
        await Durability.open();
        await Durability.load();

        assert.deepStrictEqual(await Durability.readBase("place-1", held), {
          cursor: "place-1",
          finalSeq: null,
          landed: [],
          owner: "u1",
          placeIsWhole: true,
          records: [taskRecord("t1", "Draft copy")],
          syncTokensDigest: null,
          writeId: "write-1",
        });
      });
    }

    it("answers every row, when a write id is given and the store has none", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      assert.deepStrictEqual(await Durability.readBase("place-1", "write-1"), {
        cursor: "place-1",
        finalSeq: null,
        landed: [],
        owner: "u1",
        placeIsWhole: true,
        records: [taskRecord("t1", "Draft copy")],
        syncTokensDigest: null,
        writeId: null,
      });
    });

    it("answers the stored place and no rows, when neither side holds a write id", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      assert.deepStrictEqual(await Durability.readBase("place-1"), {
        cursor: "place-1",
        owner: "u1",
        records: null,
        writeId: null,
      });
    });

    it("answers the stored place and every row, when the tab holds no place", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      assert.deepStrictEqual(await Durability.readBase(null), {
        cursor: "place-1",
        finalSeq: null,
        landed: [],
        owner: "u1",
        placeIsWhole: true,
        records: [taskRecord("t1", "Draft copy")],
        syncTokensDigest: null,
        writeId: null,
      });
    });

    // Rows with no place are a fill that never finished, which nothing takes up.
    it("answers no place and no rows, when the store holds no place", async () => {
      await seedPreviousLoad({cursor: undefined});
      await Durability.open();
      await Durability.load();

      assert.deepStrictEqual(await Durability.readBase("place-1"), {
        cursor: null,
        owner: "u1",
        records: null,
        writeId: null,
      });

      assert.deepStrictEqual(await Durability.readBase(null), {
        cursor: null,
        owner: "u1",
        records: null,
        writeId: null,
      });
    });

    it("answers no rows for a store with no place, whatever the write id", async () => {
      await seedPreviousLoad({cursor: undefined, write: "write-1"});
      await Durability.open();
      await Durability.load();

      for (const held of ["write-0", "write-1"]) {
        assert.deepStrictEqual(await Durability.readBase("place-1", held), {
          cursor: null,
          owner: "u1",
          records: null,
          writeId: "write-1",
        });
      }
    });

    // What the tab that led wrote since this tab loaded.
    it("reads the store as it is now, not as it was loaded", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();
      await Durability.persistFrame([taskRecord("t2", "Later")], "place-2");

      assert.deepStrictEqual(await Durability.readBase("place-1"), {
        cursor: "place-2",
        finalSeq: null,
        landed: [],
        owner: "u1",
        placeIsWhole: true,
        records: [taskRecord("t1", "Draft copy"), taskRecord("t2", "Later")],
        syncTokensDigest: null,
        writeId: Durability.writeId,
      });
    });

    // A write made right after the read began lands after the whole read, not between the place
    // and its rows.
    it("reads the place and its rows as one", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      const reading = Durability.readBase("place-0");

      const writing = Durability.persistFrame(
        [taskRecord("t2", "Later")],
        "place-2",
      );

      assert.equal(Durability.inFlight, 1);

      assert.deepStrictEqual(await reading, {
        cursor: "place-1",
        finalSeq: null,
        landed: [],
        owner: "u1",
        placeIsWhole: true,
        records: [taskRecord("t1", "Draft copy")],
        syncTokensDigest: null,
        writeId: null,
      });

      await writing;
    });

    // One store serves every user of the browser, each in a group of their own.
    it("answers who the store belongs to", async () => {
      await seedPreviousLoad({actorKey: "u2"});
      await Durability.open();
      await Durability.load();

      assert.equal((await Durability.readBase("place-1")).owner, "u2");
    });

    it("answers nobody as the owner of a store nobody signed in to", async () => {
      await seedPreviousLoad({actorKey: undefined});
      await Durability.open();
      await Durability.load();

      assert.isNull((await Durability.readBase("place-1")).owner);
    });

    // A stored frame can have landed a batch a tab holds unlanded.
    it("answers what the queue records as landed, with the rows", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      const batch = sealedBatch(7);

      batch.land(new Set(["MyApp.Task t1"]));

      await writeBatches([batch.record()]);

      assert.deepStrictEqual((await Durability.readBase("place-0")).landed, [
        {seq: 7, syncedWriteIndexes: [0]},
      ]);
    });

    it("answers no marks for a stored batch that predates them", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      const {syncedWriteIndexes: _syncedWriteIndexes, ...older} =
        sealedBatch(7).record();

      await writeBatches([older]);

      assert.deepStrictEqual((await Durability.readBase("place-0")).landed, [
        {seq: 7, syncedWriteIndexes: []},
      ]);
    });

    it("answers nothing in memory mode", async () => {
      assert.isNull(await Durability.readBase("place-1"));
      assert.equal(Durability.mode, "memory");
    });

    // Nothing has been lost, so it does not take the storage down the way a failed WRITE does.
    it("answers nothing when the store cannot be read, and goes on storing", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      sinon
        .stub(FDBDatabase.prototype, "transaction")
        .throws(new DOMException("The read was refused.", "UnknownError"));

      assert.isNull(await Durability.readBase("place-0"));
      assert.equal(Durability.mode, "indexeddb");
    });

    it("answers nothing when the rows cannot be read", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      sinon
        .stub(FDBObjectStore.prototype, "getAll")
        .throws(new DOMException("The read was refused.", "UnknownError"));

      assert.isNull(await Durability.readBase("place-0"));
      assert.equal(Durability.inFlight, 0);
    });
  });

  describe("repair()", () => {
    it("writes nothing when the store already holds the place and neither side a write id", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      const repairing = Durability.repair(
        [taskRecord("t2", "in memory")],
        "place-1",
      );

      assert.isFalse(await repairing);

      assert.equal(Durability.inFlight, 0);

      assert.deepStrictEqual(
        (await readAll("entities")).map((record) => record.id),
        ["t1"],
      );
    });

    it("writes nothing when the store holds the place and the write id", async () => {
      await seedPreviousLoad({write: "write-1"});
      await Durability.open();
      await Durability.load();

      Durability.writeId = "write-1";

      assert.isFalse(
        await Durability.repair([taskRecord("t2", "in memory")], "place-1"),
      );

      assert.deepStrictEqual(await readAll("entities"), [
        taskRecord("t1", "Draft copy"),
      ]);

      assert.equal(await readMeta("write"), "write-1");
      assert.equal(Durability.writeId, "write-1");
    });

    for (const held of ["write-0", null]) {
      it(`rewrites the rows at the same place under another write id (held: ${held})`, async () => {
        await seedPreviousLoad({write: "write-1"});
        await Durability.open();
        await Durability.load();

        Durability.writeId = held;

        assert.isFalse(
          await Durability.repair([taskRecord("t2", "in memory")], "place-1"),
        );

        assert.deepStrictEqual(await readAll("entities"), [
          taskRecord("t2", "in memory"),
        ]);

        assert.equal(await readMeta("cursor"), "place-1");
      });
    }

    for (const [title, place, marks] of [
      ["adds the marks of a page's rows it rewrites", "place-2", [0]],
      ["adds no marks when it writes nothing", "place-1", []],
    ]) {
      it(title, async () => {
        await seedPreviousLoad();
        await writeBatches([batchRecord(7)]);
        await Durability.open();
        await Durability.load();

        await Durability.repair([taskRecord("t1", "in memory")], place, null, [
          {indexes: [0], seq: 7},
        ]);

        const [record] = await readAll("queue");

        assert.deepStrictEqual(record.syncedWriteIndexes, marks);
      });
    }

    it("rewrites the rows at the same place when the store has no write id", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      Durability.writeId = "write-1";

      await Durability.repair([taskRecord("t2", "in memory")], "place-1");

      assert.deepStrictEqual(await readAll("entities"), [
        taskRecord("t2", "in memory"),
      ]);
    });

    // Neither the store's nor the tab's own, so every tab that holds other rows takes up the store.
    it("rewrites under a fresh write id", async () => {
      await seedPreviousLoad({write: "write-1"});
      await Durability.open();
      await Durability.load();

      Durability.writeId = "write-0";

      await Durability.repair([taskRecord("t2", "in memory")], "place-2");

      const stored = await readMeta("write");

      assert.isString(stored);
      assert.notInclude(["write-0", "write-1"], stored);
      assert.equal(Durability.writeId, stored);
    });

    it("leaves the write id over a store that holds no place", async () => {
      await seedPreviousLoad({cursor: undefined, write: "write-1"});
      await Durability.open();
      await Durability.load();

      Durability.writeId = "write-0";

      assert.equal(
        await Durability.repair([taskRecord("t2", "in memory")], "place-2"),
        "place",
      );

      assert.equal(await readMeta("write"), "write-1");
      assert.equal(Durability.writeId, "write-0");
    });

    // The tab that led stored a frame naming no place and closed before telling anyone, so the tab
    // that leads next holds the place the store stands at, and none of what the frame did.
    describe("over a frame naming no place that no other tab heard", () => {
      // Stored by the tab that led, as this tab never heard of it.
      const storeUntold = async (records) => {
        const held = Durability.writeId;

        await Durability.persistFrame(records, null);

        Durability.writeId = held;
      };

      beforeEach(async () => {
        await seedPreviousLoad({write: "write-1"});
        await Durability.open();
        await Durability.load();

        Durability.writeId = "write-1";
      });

      // The server sends nothing about a row this tab doesn't hold.
      it("takes away a row the frame stored", async () => {
        await storeUntold([taskRecord("t9", "Untold")]);

        await Durability.repair([taskRecord("t1", "Draft copy")], "place-1");
        await Durability.persistFrame([], "place-2");

        assert.deepStrictEqual(await readAll("entities"), [
          taskRecord("t1", "Draft copy"),
        ]);

        assert.equal(await readMeta("cursor"), "place-2");
      });

      it("takes away a pair the frame filed under a held row", async () => {
        await storeUntold([
          {...taskRecord("t1", "Draft copy"), facts: {tags: ["g9"]}},
        ]);

        await Durability.repair([taskRecord("t1", "Draft copy")], "place-1");

        assert.deepStrictEqual(await readAll("entities"), [
          taskRecord("t1", "Draft copy"),
        ]);
      });

      it("brings back a row the frame took away", async () => {
        await storeUntold([{id: "t1", row: null, type: "MyApp.Task"}]);

        assert.deepStrictEqual(await readAll("entities"), []);

        await Durability.repair([taskRecord("t1", "Draft copy")], "place-1");

        assert.deepStrictEqual(await readAll("entities"), [
          taskRecord("t1", "Draft copy"),
        ]);
      });
    });

    it("rewrites the rows and the place when the store names another", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      Clock.observe(1_756_100_000_999_000);

      await Durability.repair(
        [taskRecord("t2", "second"), taskRecord("t3", "third")],
        "place-2",
      );

      assert.deepStrictEqual(
        (await readAll("entities")).map((record) => record.id),
        ["t2", "t3"],
      );

      assert.equal(await readMeta("cursor"), "place-2");
      assert.equal(await readMeta("clock"), 1_756_100_000_999_000);
    });

    it("rewrites the final point with the place", async () => {
      await seedPreviousLoad({finalSeq: 12});
      await Durability.open();
      await Durability.load();

      await Durability.repair([taskRecord("t2", "second")], "place-2", 20);

      assert.equal(await readMeta("finalSeq"), 20);
    });

    it("rewrites the digest of the sync tokens with the place", async () => {
      await seedPreviousLoad({syncTokensDigest: "digest-1"});
      await Durability.open();
      await Durability.load();

      LocalDatabase.adoptSyncTokensDigest("digest-2");

      await Durability.repair([taskRecord("t2", "second")], "place-2", 20);

      assert.equal(await readMeta("syncTokensDigest"), "digest-2");
    });

    it("takes the stored digest of the sync tokens away when the one held is not known", async () => {
      await seedPreviousLoad({syncTokensDigest: "digest-1"});
      await Durability.open();
      await Durability.load();

      await Durability.repair([taskRecord("t2", "second")], "place-2", 20);

      assert.isUndefined(await readMeta("syncTokensDigest"));
    });

    it("leaves the stored digest of the sync tokens alone when the store already holds the place", async () => {
      await seedPreviousLoad({syncTokensDigest: "digest-1"});
      await Durability.open();
      await Durability.load();

      LocalDatabase.adoptSyncTokensDigest("digest-2");

      await Durability.repair([taskRecord("t2", "second")], "place-1", 20);

      assert.equal(await readMeta("syncTokensDigest"), "digest-1");
    });

    // A store with no place may have been cleared by a start-over nobody heard of, and whatever
    // emptied it, the rows the tab holds are not what it vouches for - so the tab starts over.
    it("writes nothing and says so when the store holds no place", async () => {
      await seedPreviousLoad({cursor: undefined});
      await Durability.open();
      await Durability.load();

      assert.equal(
        await Durability.repair([taskRecord("t2", "second")], "place-2"),
        "place",
      );

      assert.deepStrictEqual(
        (await readAll("entities")).map((record) => record.id),
        ["t1"],
      );

      assert.isUndefined(await readMeta("cursor"));
    });

    it("says the store held a place when it rewrote it", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      assert.isFalse(
        await Durability.repair([taskRecord("t2", "second")], "place-2"),
      );
    });

    // A tab handed the lead while starting asks for the repair from its restore, and its page opens
    // the stream right after - so the stream's first frame can be stored while the repair is still
    // deciding, and has to land on top of it rather than under it.
    it("keeps a frame stored while it runs", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      const repairing = Durability.repair(
        [taskRecord("t2", "in memory")],
        "place-2",
      );

      const persisting = Durability.persistFrame(
        [taskRecord("t3", "from the new stream")],
        "place-3",
      );

      await Promise.all([repairing, persisting]);

      assert.deepStrictEqual(
        (await readAll("entities")).map((record) => record.id),
        ["t2", "t3"],
      );

      assert.equal(await readMeta("cursor"), "place-3");
    });

    // The frame's write lands after the repair's, so the store stands at the frame's id.
    it("keeps the write id of a frame stored while it runs", async () => {
      await seedPreviousLoad({write: "write-1"});
      await Durability.open();
      await Durability.load();

      Durability.writeId = "write-0";

      const puts = sinon.spy(FDBObjectStore.prototype, "put");

      const repairing = Durability.repair(
        [taskRecord("t2", "in memory")],
        "place-2",
      );

      const persisting = Durability.persistFrame([], null);
      const frameId = Durability.writeId;

      await Promise.all([repairing, persisting]);

      assert.equal(Durability.writeId, frameId);
      assert.equal(await readMeta("write"), frameId);

      const ids = puts.args
        .filter(([, key]) => key === "write")
        .map(([id]) => id);

      assert.lengthOf(ids, 2);

      // Ahead of the frame's, as the ids sort, since the frame's write lands after the repair's.
      assert.isTrue(ids[0] < ids[1]);
    });

    // Skipped, the repair would leave the store naming another place with nothing to say so.
    it("stops storing when the store cannot be read", async () => {
      const losing = sinon.stub(Tabs, "storeLost");

      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      sinon
        .stub(FDBDatabase.prototype, "transaction")
        .throws(new DOMException("The read was refused.", "UnknownError"));

      assert.isFalse(
        await Durability.repair([taskRecord("t2", "second")], "place-2"),
      );

      assert.equal(Durability.mode, "memory");
      sinon.assert.calledOnce(losing);
    });

    it("does nothing in memory mode", async () => {
      assert.isFalse(
        await Durability.repair([taskRecord("t2", "second")], "place-2"),
      );

      assert.equal(Durability.mode, "memory");
      assert.equal(Durability.inFlight, 0);
    });
  });

  describe("restore()", () => {
    it("holds the stored rows' numbers back against the stored final point", async () => {
      await createSchema();

      await writeRecords([
        {
          facts: {},
          id: "t1",
          row: {id: "t1", server_updated_seq: 8, title: "Draft copy"},
          type: "MyApp.Task",
          waiting: {numbers: {server_updated_seq: 15}, own: false},
        },
      ]);

      await writeMeta({
        actorKey: "u1",
        cursor: "place-1",
        finalSeq: 10,
        syncTokensDigest: "digest-1",
      });

      LocalDatabase.actorKey = "u1";

      await Durability.open();
      await Durability.load();

      Durability.restore(true);

      assert.equal(LocalDatabase.finalSeq(), 10);
      assert.equal(LocalDatabase.syncTokensDigest(), "digest-1");

      assert.equal(
        LocalDatabase.baseRow("MyApp.Task", "t1").server_updated_seq,
        8,
      );

      assert.deepStrictEqual(LocalDatabase.waitingNumbers("MyApp.Task", "t1"), {
        numbers: {server_updated_seq: 15},
        own: false,
      });
    });

    describe("a stored inverse set", () => {
      beforeEach(() => {
        globalThis.Hologram.sync.model = {
          "MyApp.Tag": {
            attributes: {id: "id"},
            inverses: {
              tasks: {
                forward: "tags",
                reference: false,
                sort: [],
                toMany: true,
                type: "MyApp.Task",
              },
            },
            relationships: {},
            serverOnly: [],
          },
          "MyApp.Task": {
            attributes: {id: "id", title: "string"},
            relationships: {
              old_tags: {toMany: true, type: "MyApp.Tag"},
              tags: {toMany: true, type: "MyApp.Tag"},
            },
            serverOnly: [],
          },
        };

        Model.reset();
      });

      afterEach(() => {
        Model.reset();
      });

      // The set names t2, which only `old_tags` links to g1.
      const restoredTasks = async (extra, meta) => {
        await seedPreviousLoad(meta);

        await writeRecords([
          {
            facts: {tasks: ["t2"]},
            id: "g1",
            row: {id: "g1"},
            type: "MyApp.Tag",
            ...extra,
          },
          {
            ...taskRecord("t1", "Draft copy"),
            facts: {old_tags: [], tags: ["g1"]},
          },
          {
            ...taskRecord("t2", "Ship it"),
            facts: {old_tags: ["g1"], tags: []},
          },
        ]);

        await Durability.open();
        await Durability.load();

        Durability.restore(true);

        return LocalDatabase.baseTargetIds("MyApp.Tag", "tasks", "g1");
      };

      it("is worked out when it reverses something else than this build's", async () => {
        const inverses = {tasks: ["MyApp.Task", "old_tags"]};

        assert.deepStrictEqual(
          await restoredTasks({inverses}),
          new Set(["t1"]),
        );
      });

      // The leading tab restores before it connects, and the server's rules come after.
      it("stays as it was worked out when the rules handed over next redefine the inverse", async () => {
        const inverses = {tasks: ["MyApp.Task", "old_tags"]};

        await restoredTasks({inverses});

        const {tasks} = Model.inverses("MyApp.Tag");

        LocalDatabase.workOutAddedInverses(
          Model.replaceRules({
            "MyApp.Tag": {
              derived: {},
              inverses: {tasks: {...tasks, forward: "old_tags"}},
              operations: [],
              policy: {},
            },
          }),
        );

        const [record] = LocalDatabase.records(["MyApp.Tag g1"]);

        assert.deepStrictEqual(record.facts, {tasks: ["t1"]});
        assert.deepStrictEqual(record.inverses, {
          tasks: ["MyApp.Task", "tags"],
        });
      });

      it("is worked out when the record says nothing of it and its rows are synced whole", async () => {
        assert.deepStrictEqual(await restoredTasks(), new Set(["t1"]));
      });

      it("is kept when the record says nothing of it and its rows are of a lazy type", async () => {
        globalThis.Hologram.sync.lazyTypes = ["MyApp.Task"];

        assert.deepStrictEqual(
          await restoredTasks({}, {lazyTypes: ["MyApp.Task"]}),
          new Set(["t2"]),
        );
      });
    });

    // The page can count a queued move already, and the batch still adds it.
    it("puts the stored row whole when a queued batch of this user moves its counter", async () => {
      const TASK = "MyApp.Task";

      const task = (likes, number, revision) => ({
        $revisions: {likes: revision},
        id: "t1",
        likes,
        server_updated_seq: number,
      });

      await createSchema();

      await writeRecords([
        {facts: {}, id: "t1", row: task(1, 4, 100), type: TASK},
      ]);

      await writeMeta({
        actorKey: "u1",
        cursor: "12.7.1700000000000000.digest-1.p0.t0",
        finalSeq: 10,
        syncTokensDigest: "digest-1",
      });

      await writeBatches([
        {
          actorKey: "u1",
          seq: 1,
          syncedWriteIndexes: [],
          writes: [
            {
              attribute_ops: {likes: {increment: 1}},
              entity_id: "t1",
              entity_type: TASK,
              op: "update",
            },
          ],
        },
      ]);

      LocalDatabase.actorKey = "u1";
      LocalDatabase.adoptSyncTokensDigest("digest-1");
      LocalDatabase.putRow(TASK, task(2, 9, 200));
      LocalDatabase.noteCarriedPoint("10", "digest-1");

      await Durability.open();
      await Durability.load();

      Durability.restore(false);

      assert.equal(LocalDatabase.baseRow(TASK, "t1").likes, 1);
    });

    describe("a type the bundle declares lazy", () => {
      const PRODUCT = "MyApp.Product";

      const productRecord = (id) => ({
        facts: {},
        id,
        row: {id},
        type: PRODUCT,
      });

      const seedWithProduct = async (meta = {}) => {
        await seedPreviousLoad(meta);
        await writeRecords([
          productRecord("p1"),
          {
            facts: {products: ["p1"], tags: []},
            id: "t2",
            row: {id: "t2", title: "Ship it"},
            type: "MyApp.Task",
          },
        ]);
      };

      beforeEach(() => {
        globalThis.Hologram.sync.lazyTypes = [PRODUCT];
        globalThis.Hologram.sync.model = {
          [PRODUCT]: {
            attributes: {id: "id"},
            relationships: {},
            serverOnly: [],
          },
          "MyApp.Task": {
            attributes: {id: "id", title: "string"},
            relationships: {products: {toMany: true, type: PRODUCT}},
            serverOnly: [],
          },
        };

        Model.reset();
      });

      afterEach(() => {
        Model.reset();
      });

      // Stored while the type was eager: the fill no longer sends it, so nothing would sweep a
      // row deleted or revoked meanwhile.
      it("drops the rows it stored before it turned lazy, and the pairs naming them", async () => {
        await seedWithProduct();
        await Durability.open();
        await Durability.load();

        Durability.restore(true);

        assert.isNull(LocalDatabase.baseRow(PRODUCT, "p1"));
        assert.isNotNull(LocalDatabase.baseRow("MyApp.Task", "t1"));

        assert.deepEqual(
          LocalDatabase.baseTargetIds("MyApp.Task", "products", "t2"),
          new Set(),
        );

        const stored = await readAll("entities");

        assert.deepStrictEqual(
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          stored.map(({id, type}) => [type, id]),
          [
            ["MyApp.Task", "t1"],
            ["MyApp.Task", "t2"],
          ],
        );

        assert.deepStrictEqual(stored[1].facts, {tags: []});
        assert.deepStrictEqual(await readMeta("lazyTypes"), [PRODUCT]);
      });

      it("drops the rows another tab stored after this one read the store", async () => {
        await seedWithProduct();
        await Durability.open();
        await Durability.load();
        await writeRecords([
          productRecord("p2"),
          {
            facts: {products: ["p2"], tags: []},
            id: "t3",
            row: {id: "t3", title: "Review it"},
            type: "MyApp.Task",
          },
        ]);

        Durability.restore(true);

        const stored = await readAll("entities");

        assert.deepStrictEqual(
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          stored.map(({id, type}) => [type, id]),
          [
            ["MyApp.Task", "t1"],
            ["MyApp.Task", "t2"],
            ["MyApp.Task", "t3"],
          ],
        );

        assert.deepStrictEqual(stored[2].facts, {tags: []});
      });

      // A tab that stops before the claim leaves the previous user's rows for their next load.
      it("writes no set into a store another user owns until it is claimed", async () => {
        await seedWithProduct();
        LocalDatabase.actorKey = "u2";

        await Durability.open();
        await Durability.load();

        const stored = await readAll("entities");
        assert.deepInclude(stored[2].facts, {products: ["p1"]});

        sinon.stub(Durability, "claim");
        Durability.restore(true);

        assert.deepStrictEqual(await readAll("entities"), stored);
        assert.isUndefined(await readMeta("lazyTypes"));
      });

      it("writes the set into a store it claims from another user", async () => {
        await seedWithProduct();
        LocalDatabase.actorKey = "u2";

        await Durability.open();
        await Durability.load();

        Durability.restore(true);

        assert.deepStrictEqual(await readAll("entities"), []);
        assert.deepStrictEqual(await readMeta("lazyTypes"), [PRODUCT]);
      });

      it("writes the set again when another tab wrote another one after this one read the store", async () => {
        await seedWithProduct({lazyTypes: [PRODUCT]});
        await Durability.open();
        await Durability.load();
        await writeMeta({lazyTypes: ["MyApp.Other"]});

        Durability.restore(true);

        assert.deepStrictEqual(
          (await readAll("entities")).map(({id}) => id),
          ["t1", "t2"],
        );

        assert.deepStrictEqual(await readMeta("lazyTypes"), [PRODUCT]);
      });

      // A tab of another bundle can have led the group before this one.
      for (const cursor of ["place-1", "place-2"]) {
        it(`has the tab that repairs the store start over, and writes nothing (place: ${cursor})`, async () => {
          await seedWithProduct({write: "write-1"});
          await Durability.open();
          await Durability.load();

          Durability.writeId = "write-1";

          const before = await readAll("entities");
          const cursorBefore = await readMeta("cursor");

          assert.equal(
            await Durability.repair([taskRecord("t1", "Other copy")], cursor),
            "lazyTypes",
          );

          assert.deepStrictEqual(await readAll("entities"), before);
          assert.equal(await readMeta("cursor"), cursorBefore);
          assert.isUndefined(await readMeta("lazyTypes"));
          assert.equal(await readMeta("write"), "write-1");
        });
      }

      // A tab of another bundle cleared it to start over and closed, and the store still says its
      // lazy types.
      it("has the tab that repairs a store holding no place start over as over other lazy types", async () => {
        await seedWithProduct({cursor: undefined, lazyTypes: ["MyApp.Other"]});
        await Durability.open();
        await Durability.load();

        assert.equal(
          await Durability.repair([taskRecord("t1", "Other copy")], "place-1"),
          "lazyTypes",
        );
      });

      // A type declared eager since keeps rows stored while lazy, which can be partial.
      it("answers the place as no whole pot when the store says other lazy types", async () => {
        await seedWithProduct({lazyTypes: ["MyApp.Other"]});
        await Durability.open();
        await Durability.load();

        const resumed = Durability.restore(true);

        assert.equal(resumed.cursor, "place-1");
        assert.isFalse(resumed.placeIsWhole);
      });

      it("answers the place as a whole pot when the store says the bundle's lazy types", async () => {
        await seedWithProduct({lazyTypes: [PRODUCT]});
        await Durability.open();
        await Durability.load();

        const resumed = Durability.restore(true);

        assert.equal(resumed.cursor, "place-1");
        assert.isTrue(resumed.placeIsWhole);
      });

      it("writes the set when the store is cleared", async () => {
        await seedWithProduct();
        await Durability.open();
        await Durability.load();

        await Durability.clear();

        assert.deepStrictEqual(await readAll("entities"), []);
        assert.deepStrictEqual(await readMeta("lazyTypes"), [PRODUCT]);
      });

      // A write refused on a full disk would stop the storage.
      it("writes nothing when the store says the set already", async () => {
        await seedWithProduct({lazyTypes: [PRODUCT]});
        await Durability.open();
        await Durability.load();

        const writes = ["add", "clear", "delete", "put"].map((name) =>
          sinon.spy(FDBObjectStore.prototype, name),
        );

        Durability.restore(true);
        await readAll("entities");

        writes.forEach((write) => sinon.assert.notCalled(write));
      });

      it("keeps the rows it stored while lazy", async () => {
        await seedWithProduct({lazyTypes: [PRODUCT]});
        await Durability.open();
        await Durability.load();

        Durability.restore(true);

        assert.isNotNull(LocalDatabase.baseRow(PRODUCT, "p1"));

        assert.deepStrictEqual(
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          (await readAll("entities")).map(({id, type}) => [type, id]),
          [
            [PRODUCT, "p1"],
            ["MyApp.Task", "t1"],
            ["MyApp.Task", "t2"],
          ],
        );
      });

      // The fill sends it again and sweeps whatever it no longer holds.
      it("keeps the rows of a type that turned eager", async () => {
        globalThis.Hologram.sync.lazyTypes = [];

        await seedWithProduct({lazyTypes: [PRODUCT]});
        await Durability.open();
        await Durability.load();

        Durability.restore(true);

        assert.isNotNull(LocalDatabase.baseRow(PRODUCT, "p1"));
        assert.equal((await readAll("entities")).length, 3);
        assert.deepStrictEqual(await readMeta("lazyTypes"), []);
      });

      // The set written over it would have the next load take the place as a whole pot, over rows
      // stored while the type was lazy.
      it("drops the place stored while a type that turned eager was lazy", async () => {
        globalThis.Hologram.sync.lazyTypes = [];

        await seedWithProduct({lazyTypes: [PRODUCT]});
        await Durability.open();
        await Durability.load();

        const resumed = Durability.restore(true);

        assert.equal(resumed.cursor, "place-1");
        assert.isFalse(resumed.placeIsWhole);
        assert.isUndefined(await readMeta("cursor"));
      });

      it("keeps the place when a type only turned lazy", async () => {
        await seedWithProduct({lazyTypes: []});
        await Durability.open();
        await Durability.load();

        Durability.restore(true);

        assert.deepStrictEqual(await readMeta("lazyTypes"), [PRODUCT]);
        assert.equal(await readMeta("cursor"), "place-1");
      });

      // A follower writes nothing; the leader of the group writes the set.
      it("drops the rows in a follower without writing the store", async () => {
        await seedWithProduct();

        const stored = await readAll("entities");

        await Durability.open();
        await Durability.load();

        Durability.restore(false);

        assert.isNull(LocalDatabase.baseRow(PRODUCT, "p1"));
        assert.deepStrictEqual(await readAll("entities"), stored);
        assert.isUndefined(await readMeta("lazyTypes"));
      });
    });

    // The stored place tells whether the store is past the page's rows (see LocalDatabase.restore).
    it("hands the stored place to the database with the rows", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      const restoring = sinon.spy(LocalDatabase, "restore");

      Durability.restore(true);

      sinon.assert.calledOnce(restoring);
      assert.equal(restoring.firstCall.args[2], "place-1");
    });

    // Which copy of a row stays rests on the place the tab resumes from, not on who leads now.
    for (const [leader, leadsFromStore] of [
      [true, true],
      [true, false],
      [false, false],
    ]) {
      it(`tells the database whether the tab leads from the store (leader: ${leader}, from the store: ${leadsFromStore})`, async () => {
        await seedPreviousLoad();
        await Durability.open();
        await Durability.load();

        const restoring = sinon.spy(LocalDatabase, "restore");

        Durability.restore(leader, leadsFromStore);

        sinon.assert.calledOnce(restoring);
        assert.strictEqual(restoring.firstCall.args[3], leadsFromStore);
      });
    }

    it("refuses rows as the leader when it leads, though not from the store", async () => {
      await seedPreviousLoad({cursor: undefined});
      await Durability.open();
      await Durability.load();

      const restoring = sinon.spy(LocalDatabase, "restore");

      Durability.restore(true, false);

      sinon.assert.notCalled(restoring);
    });

    it("takes the stored write id with the rows", async () => {
      await seedPreviousLoad({write: "write-1"});
      await Durability.open();
      await Durability.load();

      Durability.restore(true);

      assert.equal(Durability.writeId, "write-1");
    });

    it("holds no write id when the store has none", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      Durability.writeId = "write-before";
      Durability.restore(true);

      assert.isNull(Durability.writeId);
    });

    it("holds no write id when it refuses the rows", async () => {
      await seedPreviousLoad({cursor: undefined, write: "write-1"});
      await Durability.open();
      await Durability.load();

      Durability.writeId = "write-before";
      Durability.restore(true);

      assert.isNull(Durability.writeId);
    });

    for (const leader of [true, false]) {
      it(`holds no write id when the rows are another user's (leader: ${leader})`, async () => {
        await seedPreviousLoad({write: "write-1"});
        await Durability.open();
        await Durability.load();

        LocalDatabase.actorKey = "u2";

        Durability.writeId = "write-before";
        Durability.restore(leader);

        assert.isNull(Durability.writeId);
      });
    }

    it("answers that it took the rows", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      assert.isTrue(Durability.restore(true).tookRows);
    });

    // The leader is filling right now, so the place can't tell.
    it("answers that it took the rows as a follower, though no place is stored", async () => {
      await seedPreviousLoad({cursor: undefined});
      await Durability.open();
      await Durability.load();

      const resumed = Durability.restore(false);

      assert.isTrue(resumed.tookRows);
      assert.isNotOk(resumed.cursor);
    });

    it("answers that it took no rows when it refuses them", async () => {
      await seedPreviousLoad({cursor: undefined});
      await Durability.open();
      await Durability.load();

      assert.isFalse(Durability.restore(true).tookRows);
    });

    it("answers that it took no rows as a follower of another user's store", async () => {
      await seedPreviousLoad({actorKey: "u9"});
      await Durability.open();
      await Durability.load();

      assert.isFalse(Durability.restore(false).tookRows);
    });

    it("takes up no final point with rows it refuses", async () => {
      await seedPreviousLoad({cursor: undefined, finalSeq: 10});
      await Durability.open();
      await Durability.load();

      Durability.restore(true);

      assert.isNull(LocalDatabase.finalSeq());
    });

    it("fills the database with the stored rows and answers the place they are dated at", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      const resumed = Durability.restore(true);

      assert.deepStrictEqual(LocalDatabase.baseRow("MyApp.Task", "t1"), {
        id: "t1",
        title: "Draft copy",
      });

      assert.equal(resumed.cursor, "place-1");
    });

    it("adopts the stored identity over the page's", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      Durability.restore(true);

      assert.equal(Replica.id, "r-stored");
      assert.equal(Replica.token, "statement-stored");
    });

    // The stored clock has to be AHEAD of this machine's wall clock for the lifting to be
    // observable at all: a stamp is at least the wall clock, so a stored value in the past is
    // cleared without anything being resumed. Ahead is also the case that matters - a burst of
    // stamps inside one millisecond runs ahead of the wall clock, and a clock set back leaves
    // every earlier stamp above it.
    it("answers the stored counter and lifts the clock above it", async () => {
      const stored = Date.now() * 1000 + 10_000_000;

      await seedPreviousLoad({clock: stored});
      await Durability.open();
      await Durability.load();

      const resumed = Durability.restore(true);

      assert.equal(resumed.seq, 41);
      assert.isAbove(Clock.stamp(), stored);
    });

    // Rows written by a fill that never finished. Nothing dates them, so the server cannot be
    // asked what changed since - and a row deleted while this browser was away would never be
    // taken off the screen.
    // Sent under the user of the session that sends them, so a page takes up only what its own
    // user made - and reads them back in the order they were made, which is the order they ship.
    it("answers the stored batches of the page's own user, oldest first", async () => {
      await seedPreviousLoad();
      await writeBatches([
        batchRecord(9),
        batchRecord(7),
        batchRecord(8, "u2"),
      ]);
      await Durability.open();
      await Durability.load();

      assert.deepStrictEqual(
        Durability.restore(true).batches.map((record) => record.seq),
        [7, 9],
      );
    });

    // Not dropped and not sent - somebody else's unfinished work, waiting for a page that mounts
    // under them. Nothing else can deliver it: the server knows nothing of a batch never sent.
    it("leaves another user's batches in the store", async () => {
      sinon.stub(Durability, "clear");

      await seedPreviousLoad();
      await writeBatches([batchRecord(7), batchRecord(8, "u2")]);
      await Durability.open();
      await Durability.load();

      LocalDatabase.actorKey = "u2";

      assert.deepStrictEqual(
        Durability.restore(true).batches.map((record) => record.seq),
        [8],
      );

      assert.deepStrictEqual(
        (await readAll("queue")).map((record) => record.seq),
        [7, 8],
      );
    });

    it("treats two anonymous loads as one owner's batches", async () => {
      await seedPreviousLoad({actorKey: null});
      await writeBatches([batchRecord(7, null)]);
      await Durability.open();
      await Durability.load();

      LocalDatabase.actorKey = null;

      assert.deepStrictEqual(
        Durability.restore(true).batches.map((record) => record.seq),
        [7],
      );
    });

    // The rows going does not take the queue with it. A pending write over a base that has started
    // again is the resync case: a create folds as a new row, and an update waits for the fill to
    // bring the row its revisions are weighed against.
    it("answers the batches when the stored rows are refused", async () => {
      sinon.stub(Durability, "clear");

      await seedPreviousLoad({cursor: null});
      await writeBatches([batchRecord(7)]);
      await Durability.open();
      await Durability.load();

      const resumed = Durability.restore(true);

      assert.isNull(resumed.cursor);

      assert.deepStrictEqual(
        resumed.batches.map((record) => record.seq),
        [7],
      );
    });

    // A storage failure drops the counter and keeps the queue, so the two can disagree - and
    // counting from below a stored batch would hand its number to something else, overwriting its
    // record with a batch that is not it.
    it("counts on from above the stored batches when the counter was dropped", async () => {
      await createSchema();
      await writeBatches([batchRecord(4)]);

      LocalDatabase.actorKey = "u1";

      await Durability.open();
      await Durability.load();

      assert.equal(Durability.restore(true).seq, 4);
    });

    // The other tabs hold the same rows out of the same store, and are told to let go the way a
    // server resync tells everyone - one judgement, made once, for the group.
    // Naming the types this bundle syncs, as every frame told to the group does.
    it("tells the group to start over when it refuses the stored rows", async () => {
      globalThis.Hologram.sync.syncedTypes = ["MyApp.Task"];

      sinon.stub(Durability, "clear");

      const posting = sinon.stub(Tabs, "post");

      await seedPreviousLoad({cursor: undefined});
      await Durability.open();
      await Durability.load();

      Durability.restore(true);

      sinon.assert.calledOnceWithExactly(posting, {
        event: "sync_resync",
        frame: {reason: "no place to resume from"},
        kind: "frame",
        lazyTypes: [],
        syncedTypes: ["MyApp.Task"],
      });
    });

    // Every tab of the group was mounted for this tab's user, so what it holds is its own page's.
    // The word `identity` would drop those rows at once.
    it("tells the group to refill in place when the store was somebody else's", async () => {
      const posting = sinon.stub(Tabs, "post");

      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      LocalDatabase.actorKey = "u2";

      Durability.restore(true);

      await Durability.replicaWritten();

      sinon.assert.calledOnceWithExactly(posting, {
        event: "sync_resync",
        frame: {reason: "somebody else is logged in"},
        kind: "frame",
        lazyTypes: [],
        syncedTypes: undefined,
      });
    });

    it("leaves a tab of the same user the row its page carried", async () => {
      const posting = sinon.stub(Tabs, "post");

      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      LocalDatabase.actorKey = "u2";

      Durability.restore(true);

      await Durability.replicaWritten();

      const {event, frame} = posting.firstCall.args[0];

      // The other tab of the group, mounted for the same user.
      LocalDatabase.reset();
      LocalDatabase.putRow("MyApp.Task", {id: "t2", title: "Carried"});
      LocalDatabase.markCarried("MyApp.Task", "t2");

      const refilling = sinon.spy(LocalDatabase, "beginRefill");

      SyncStream.receiveFrame(event, frame);

      sinon.assert.calledOnce(refilling);

      assert.deepStrictEqual(LocalDatabase.baseRow("MyApp.Task", "t2"), {
        id: "t2",
        title: "Carried",
      });
    });

    it("makes somebody else's store this user's", async () => {
      sinon.stub(Tabs, "post");

      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      LocalDatabase.actorKey = "u2";

      Durability.restore(true);

      await Durability.replicaWritten();

      assert.deepStrictEqual(await readAll("entities"), []);
      assert.isUndefined(await readMeta("cursor"));
      assert.equal(await readMeta("actorKey"), "u2");

      assert.deepStrictEqual(await readPair(), {
        id: "r-fresh",
        token: "statement-fresh",
      });
    });

    it("tells the group nothing when it takes the stored rows", async () => {
      const posting = sinon.stub(Tabs, "post");

      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      Durability.restore(true);

      await Durability.replicaWritten();

      sinon.assert.notCalled(posting);
    });

    // A follower takes what the store holds and judges nothing: the leader judges once for the
    // group, and a follower that took stale rows is told to start over by it. What that buys is
    // the case where a follower's own judgement would be WRONG - rows with no place because the
    // leader is filling right now, half of a base the frames are about to complete.
    describe("for a follower", () => {
      it("takes the rows when there is no place to resume from", async () => {
        const clearing = sinon.stub(Durability, "clear");

        await seedPreviousLoad({cursor: undefined});
        await Durability.open();
        await Durability.load();

        const resumed = Durability.restore(false);

        assert.deepStrictEqual(LocalDatabase.baseRow("MyApp.Task", "t1"), {
          id: "t1",
          title: "Draft copy",
        });

        assert.isNull(resumed.cursor);
        assert.isFalse(clearing.called);
      });

      // Until the leader has judged the store, a query would answer from another person's rows.
      it("takes no rows and no place from somebody else's store, and clears nothing", async () => {
        await seedPreviousLoad();
        await Durability.open();
        await Durability.load();

        LocalDatabase.actorKey = "u2";

        const resumed = Durability.restore(false);

        assert.isNull(LocalDatabase.baseRow("MyApp.Task", "t1"));
        assert.isNull(resumed.cursor);
        assert.equal(Replica.id, "r-fresh");

        assert.equal((await readAll("entities")).length, 1);
        assert.equal(await readMeta("cursor"), "place-1");
        assert.equal(await readMeta("actorKey"), "u1");
      });

      it("adopts a stored identity", async () => {
        await seedPreviousLoad();
        await Durability.open();
        await Durability.load();

        Durability.restore(false);

        assert.equal(Replica.id, "r-stored");
      });

      it("writes no identity when none is stored", async () => {
        await seedPreviousLoad({replica: undefined});
        await Durability.open();
        await Durability.load();

        Durability.restore(false);

        assert.equal(Replica.id, "r-fresh");
        assert.isUndefined(await readPair());
      });

      it("writes no owner", async () => {
        await seedPreviousLoad({actorKey: "u2"});
        await Durability.open();
        await Durability.load();

        Durability.restore(false);

        assert.equal(await readMeta("actorKey"), "u2");
      });

      it("tells the group nothing", async () => {
        const posting = sinon.stub(Tabs, "post");

        await seedPreviousLoad({cursor: undefined});
        await Durability.open();
        await Durability.load();

        Durability.restore(false);

        sinon.assert.notCalled(posting);
      });
    });

    it("drops the rows when no place was stored", async () => {
      const clearing = sinon.stub(Durability, "clear");

      await seedPreviousLoad({cursor: undefined});
      await Durability.open();
      await Durability.load();

      const resumed = Durability.restore(true);

      assert.isNull(LocalDatabase.baseRow("MyApp.Task", "t1"));
      assert.isNull(resumed.cursor);
      assert.isTrue(clearing.calledOnce);
    });

    // Not "drops the rows when the model changed" - there is nothing to drop. A bundle on another
    // model never sees the old model's database at all, and the old one is left exactly as it was
    // for the tabs still on it.
    it("finds nothing under another model, and leaves the old model's database alone", async () => {
      await seedPreviousLoad();

      globalThis.Hologram.sync = {dataModelDigest: "model-b"};

      await Durability.open();
      await Durability.load();

      const resumed = Durability.restore(true);

      assert.isNull(LocalDatabase.baseRow("MyApp.Task", "t1"));
      assert.isNull(resumed.cursor);
      assert.equal(resumed.seq, 0);

      assert.equal((await readAll("entities", DATABASE_NAME)).length, 1);
    });

    // Their rows are what SOMEBODY ELSE was allowed to see, and a resuming stream is told what
    // moved rather than what this client should no longer be holding - so they would stay.
    it("drops the rows and the identity when somebody else is logged in", async () => {
      sinon.stub(Durability, "clear");

      await seedPreviousLoad();

      LocalDatabase.actorKey = "u2";

      await Durability.open();
      await Durability.load();

      Durability.restore(true);

      assert.isNull(LocalDatabase.baseRow("MyApp.Task", "t1"));
      assert.equal(Replica.id, "r-fresh");
    });

    // Two visitors on one browser share a session-bound identity the server already treats as one,
    // so nobody has become anybody.
    it("treats two anonymous loads as one owner", async () => {
      await seedPreviousLoad({actorKey: null});

      LocalDatabase.actorKey = null;

      await Durability.open();
      await Durability.load();

      const resumed = Durability.restore(true);

      assert.equal(resumed.cursor, "place-1");
      assert.equal(Replica.id, "r-stored");
    });

    // Their queued batches were numbered under it, and sent under another pair a batch whose answer
    // was lost would be applied twice.
    it("takes up this user's own pair from a store somebody else holds", async () => {
      sinon.stub(Tabs, "post");

      await seedPreviousLoad({
        actorKey: "u2",
        replica: {id: "r-u2", token: "statement-u2"},
      });

      await writeMeta({"replica:u1": {id: "r-u1", token: "statement-u1"}});

      LocalDatabase.actorKey = "u1";

      await Durability.open();
      await Durability.load();

      Durability.restore(true);

      await Durability.replicaWritten();

      assert.equal(Replica.id, "r-u1");

      assert.deepStrictEqual(await readPair("u1"), {
        id: "r-u1",
        token: "statement-u1",
      });

      assert.deepStrictEqual(await readPair("u2"), {
        id: "r-u2",
        token: "statement-u2",
      });
    });

    it("writes the page's pair when none was stored", async () => {
      await seedPreviousLoad({replica: undefined});
      await Durability.open();
      await Durability.load();

      Durability.restore(true);

      assert.equal(Replica.id, "r-fresh");

      // The first send waits for it.
      assert.isFalse(await isSettled(Durability.replicaWritten()));

      await Durability.replicaWritten();

      assert.deepStrictEqual(await readPair(), {
        id: "r-fresh",
        token: "statement-fresh",
      });
    });

    it("remembers who this page belongs to", async () => {
      sinon.stub(Durability, "clear");

      await seedPreviousLoad({actorKey: null});

      LocalDatabase.actorKey = "u1";

      await Durability.open();
      await Durability.load();

      Durability.restore(true);

      await storeBatch(41);

      assert.equal(await readMeta("actorKey"), "u1");
    });

    it("answers nothing to resume from in memory mode", () => {
      assert.isNull(Durability.restore(true));
    });

    // Called once per page visit, and only the first visit has anything to take up. A later one
    // answering a place of null would take away the place the stream had been keeping.
    it("answers nothing the second time it is asked", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      Durability.restore(true);

      assert.isNull(Durability.restore(true));
    });
  });

  describe("claim()", () => {
    const replica = {id: "r-claimed", token: "statement-claimed"};

    it("wipes another owner's rows, place, log and write id, and writes the owner and the pair", async () => {
      await seedPreviousLoad({syncTokensDigest: "digest-1", write: "write-1"});
      await Durability.open();
      await Durability.load();

      await Durability.claim("u2", replica);

      assert.deepStrictEqual(await readAll("entities"), []);
      assert.isUndefined(await readMeta("cursor"));
      assert.isUndefined(await readMeta("syncTokensDigest"));
      assert.isUndefined(await readMeta("write"));
      assert.equal(await readMeta("actorKey"), "u2");
      assert.deepStrictEqual(await readPair("u2"), replica);
    });

    it("writes a new claim id when the owner changes", async () => {
      await seedPreviousLoad({claim: "claim-before"});
      await Durability.open();
      await Durability.load();

      await Durability.claim("u2", replica);

      const claim = await readMeta("claim");

      assert.isString(claim);
      assert.notEqual(claim, "claim-before");
    });

    it("keeps the claim id when the store is already this user's", async () => {
      await seedPreviousLoad({claim: "claim-before"});
      await Durability.open();
      await Durability.load();

      await Durability.claim("u1", replica);

      assert.equal(await readMeta("claim"), "claim-before");
    });

    it("writes a claim id when a visitor takes the store", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      await Durability.claim(null, replica);

      assert.isString(await readMeta("claim"));
    });

    // They come back to it, with batches numbered under it.
    it("leaves the previous owner's pair", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      await Durability.claim("u2", replica);

      assert.deepStrictEqual(await readPair("u1"), {
        id: "r-stored",
        token: "statement-stored",
      });
    });

    // A tab can have read the store before another tab of its group claimed it.
    it("keeps the rows and the place of a store already this user's", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      await Durability.claim("u1", replica);

      assert.equal((await readAll("entities")).length, 1);
      assert.equal(await readMeta("cursor"), "place-1");
      assert.equal(await readMeta("actorKey"), "u1");
      assert.deepStrictEqual(await readPair(), replica);
    });

    it("takes a store for a visitor", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      await Durability.claim(null, replica);

      assert.deepStrictEqual(await readAll("entities"), []);
      assert.isNull(await readMeta("actorKey"));
    });

    it("leaves the queue alone", async () => {
      await seedPreviousLoad();
      await writeBatches([batchRecord(7)]);
      await Durability.open();
      await Durability.load();

      await Durability.claim("u2", replica);

      assert.equal((await readAll("queue")).length, 1);
    });

    // Apart, a tab reading between the two would find an empty store under the previous owner.
    it("does it all in one transaction", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      const transaction = sinon.spy(FDBDatabase.prototype, "transaction");

      await Durability.claim("u2", replica);

      sinon.assert.calledOnce(transaction);
    });

    it("is what a send waits for", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      const claiming = Durability.claim("u2", replica);

      assert.strictEqual(Durability.replicaWritten(), claiming);

      await claiming;
    });
  });

  // One store serves every user of a browser, and the last page load to claim it owns it. A tab of
  // anyone else goes on from memory, and what it stores must not land among the owner's rows.
  describe("a store another user owns", () => {
    const replica = {id: "r-u2", token: "statement-u2"};

    const expectOwnerUntouched = async () => {
      assert.deepStrictEqual(await readAll("entities"), [
        taskRecord("t1", "Draft copy"),
      ]);

      assert.equal(await readMeta("cursor"), "place-1");
      assert.equal(await readMeta("actorKey"), "u1");
    };

    beforeEach(async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      LocalDatabase.actorKey = "u2";
    });

    it("takes no frame's rows or place", async () => {
      await Durability.persistFrame(
        [
          taskRecord("t2", "Not theirs"),
          {id: "t1", row: null, type: "MyApp.Task"},
        ],
        "place-2",
      );

      await expectOwnerUntouched();
    });

    it("takes no frame's write id", async () => {
      await Durability.persistFrame([], null);

      assert.isUndefined(await readMeta("write"));
    });

    it("still records where the clock stands", async () => {
      Clock.observe(1_756_100_000_999_000);

      await Durability.persistFrame([], "place-2");

      assert.equal(await readMeta("clock"), Clock.last());
    });

    // The owner's rows can carry revisions this tab's clock hasn't reached.
    it("doesn't move the stored clock back", async () => {
      await writeMeta({clock: 8_000_000_000_000_000});

      await Durability.persistFrame([], "place-2");

      assert.equal(await readMeta("clock"), 8_000_000_000_000_000);
    });

    it("is not cleared", async () => {
      await Durability.clear();

      await expectOwnerUntouched();
    });

    it("is not repaired, and does not read as placeless", async () => {
      assert.isFalse(
        await Durability.repair([taskRecord("t2", "Not theirs")], "place-2"),
      );

      await expectOwnerUntouched();
    });

    it("keeps its write id through a repair, and so does this tab", async () => {
      await writeMeta({write: "write-1"});

      Durability.writeId = "write-0";

      await Durability.repair([taskRecord("t2", "Not theirs")], "place-1");

      assert.equal(await readMeta("write"), "write-1");
      assert.equal(Durability.writeId, "write-0");
    });

    it("does not read as placeless with no place of its own", async () => {
      await writeMeta({actorKey: "u1"});

      const {db} = await rawOpen();

      await new Promise((resolve) => {
        const transaction = db.transaction("meta", "readwrite");

        transaction.objectStore("meta").delete("cursor");
        transaction.oncomplete = resolve;
      });

      assert.isFalse(
        await Durability.repair([taskRecord("t2", "Not theirs")], "place-2"),
      );

      assert.isUndefined(await readMeta("cursor"));
    });

    it("keeps its rows through this tab's storage failure", async () => {
      await writeMeta({"replica:u2": replica});

      Replica.owner = "u2";

      // A pair the store cannot hold, so the write fails.
      Durability.persistReplica({id: () => {}, token: "statement"});

      await Durability.replicaWritten();

      assert.equal(Durability.mode, "memory");
      await expectOwnerUntouched();
      assert.deepStrictEqual(await readPair("u2"), replica);
      assert.equal((await readPair("u1")).id, "r-stored");
    });

    it("leaves this tab's queue and pair writable", async () => {
      Replica.owner = "u2";

      await Durability.persistFrame([], "place-2");
      await Durability.persistReplica(replica);

      const batch = unfiledBatch("u2");

      await Durability.fileBatch(batch);

      assert.deepStrictEqual(await readPair("u2"), replica);

      assert.deepStrictEqual(
        (await readAll("queue")).map((record) => record.actorKey),
        ["u2"],
      );

      await expectOwnerUntouched();
    });

    // Back under this user through another tab, it holds rows this tab never saw, and a frame on
    // top would date them at a place they are not at.
    it("stays closed to a tab that lost it, when it comes back to that tab's user", async () => {
      await Durability.persistFrame([], "place-2");

      await writeMeta({
        actorKey: "u2",
        claim: "claim-of-another-tab",
        cursor: "place-3",
      });

      await Durability.persistFrame(
        [taskRecord("t2", "Missed the frames before it")],
        "place-4",
      );

      assert.equal(await readMeta("cursor"), "place-3");

      assert.deepStrictEqual(
        (await readAll("entities")).map((record) => record.id),
        ["t1"],
      );
    });

    // The tab wrote nothing while the store was someone else's, so only the claim can tell it.
    it("stays closed to an idle tab when the store went away and came back", async () => {
      LocalDatabase.actorKey = "u1";

      await writeMeta({
        actorKey: "u1",
        claim: "claim-of-another-tab",
        cursor: "place-9",
      });

      await Durability.persistFrame(
        [taskRecord("t2", "One frame of many")],
        "place-10",
      );

      assert.equal(await readMeta("cursor"), "place-9");

      assert.deepStrictEqual(
        (await readAll("entities")).map((record) => record.id),
        ["t1"],
      );
    });

    // A follower can have read the store before its leader claimed it, and takes the lead later.
    it("takes up a newer claim of its own user through a repair", async () => {
      LocalDatabase.actorKey = "u1";

      await writeMeta({claim: "claim-of-the-leader"});

      await Durability.repair([taskRecord("t2", "From memory")], "place-2");
      await Durability.persistFrame([taskRecord("t3", "Next")], "place-3");

      assert.equal(await readMeta("cursor"), "place-3");

      assert.deepStrictEqual(
        (await readAll("entities")).map((record) => record.id),
        ["t2", "t3"],
      );
    });

    it("takes up a newer claim of its own user through a clear", async () => {
      LocalDatabase.actorKey = "u1";

      await writeMeta({claim: "claim-of-the-leader"});

      await Durability.clear();
      await Durability.persistFrame([taskRecord("t2", "Refilled")], "place-2");

      assert.equal(await readMeta("cursor"), "place-2");

      assert.deepStrictEqual(
        (await readAll("entities")).map((record) => record.id),
        ["t2"],
      );
    });

    it("takes up no claim through a clear it was refused", async () => {
      await writeMeta({claim: "claim-of-the-owner"});

      await Durability.clear();

      await writeMeta({actorKey: "u2"});

      await Durability.persistFrame(
        [taskRecord("t2", "Not theirs")],
        "place-2",
      );

      assert.equal(await readMeta("cursor"), "place-1");
    });

    it("opens again once this tab claims it", async () => {
      await Durability.persistFrame([], "place-2");
      await Durability.claim("u2", replica);

      await Durability.persistFrame(
        [taskRecord("t2", "Theirs now")],
        "place-3",
      );

      assert.equal(await readMeta("cursor"), "place-3");

      assert.deepStrictEqual(
        (await readAll("entities")).map((record) => record.id),
        ["t2"],
      );
    });

    // Transactions run in the order they were created, so the frame started before the claim is
    // refused and the one after it lands.
    it("takes a frame started right after this tab's claim", async () => {
      const {db} = await rawOpen();

      const refused = Durability.persistFrame(
        [taskRecord("t2", "Before the claim")],
        "place-2",
      );

      // What the store holds between the two, since the claim wipes it.
      const between = new Promise((resolve, reject) => {
        const transaction = db.transaction(["entities", "meta"]);
        const entities = transaction.objectStore("entities").getAll();
        const cursor = transaction.objectStore("meta").get("cursor");

        transaction.onerror = () => reject(transaction.error);

        transaction.oncomplete = () =>
          resolve({cursor: cursor.result, entities: entities.result});
      });

      const claimed = Durability.claim("u2", replica);

      const taken = Durability.persistFrame(
        [taskRecord("t3", "After the claim")],
        "place-3",
      );

      await Promise.all([refused, claimed, taken]);

      assert.deepStrictEqual(await between, {
        cursor: "place-1",
        entities: [taskRecord("t1", "Draft copy")],
      });

      assert.equal(await readMeta("cursor"), "place-3");

      assert.deepStrictEqual(
        (await readAll("entities")).map((record) => record.id),
        ["t3"],
      );
    });
  });

  // The frame refused while the actor was away is missing from the store, so a place stored after
  // it would claim rows that were never written.
  describe("a tab whose user changed and changed back", () => {
    beforeEach(async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      Durability.restore(true);
      await Durability.replicaWritten();

      LocalDatabase.actorKey = "u2";

      await Durability.persistFrame(
        [taskRecord("t2", "The frame refused")],
        "place-2",
      );

      LocalDatabase.actorKey = "u1";
    });

    it("stores no frame past the one it was refused", async () => {
      await Durability.persistFrame(
        [taskRecord("t3", "The frame after it")],
        "place-3",
      );

      assert.equal(await readMeta("cursor"), "place-1");

      assert.deepStrictEqual(
        (await readAll("entities")).map((record) => record.id),
        ["t1"],
      );
    });

    it("stores frames again after a clear", async () => {
      await Durability.clear();

      await Durability.persistFrame(
        [taskRecord("t3", "The refill")],
        "place-3",
      );

      assert.equal(await readMeta("cursor"), "place-3");

      assert.deepStrictEqual(
        (await readAll("entities")).map((record) => record.id),
        ["t3"],
      );
    });

    it("stores frames again after a repair", async () => {
      await Durability.repair([taskRecord("t4", "From memory")], "place-4");

      await Durability.persistFrame(
        [taskRecord("t5", "The next frame")],
        "place-5",
      );

      assert.equal(await readMeta("cursor"), "place-5");

      assert.deepStrictEqual(
        (await readAll("entities")).map((record) => record.id),
        ["t4", "t5"],
      );
    });
  });

  // A navigation moves the actor while the tab still holds the previous user's rows and place.
  describe("a tab whose user changed at a navigation", () => {
    const expectNewUserUntouched = async () => {
      assert.deepStrictEqual(
        (await readAll("entities")).map((record) => record.id),
        ["t2"],
      );

      assert.equal(await readMeta("cursor"), "place-of-u2");
      assert.equal(await readMeta("actorKey"), "u2");
    };

    beforeEach(async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      Durability.restore(true);
      await Durability.replicaWritten();

      // A page load of the new user takes the store and fills it.
      const {db} = await rawOpen();

      await new Promise((resolve) => {
        const transaction = db.transaction("entities", "readwrite");
        const entities = transaction.objectStore("entities");

        entities.clear();
        entities.put(taskRecord("t2", "The new user's"));
        transaction.oncomplete = resolve;
      });

      await writeMeta({
        actorKey: "u2",
        claim: "claim-of-u2",
        cursor: "place-of-u2",
      });

      LocalDatabase.actorKey = "u2";
    });

    it("does not repair the new user's store with the previous user's rows", async () => {
      assert.isFalse(
        await Durability.repair(
          [taskRecord("t1", "The old user's")],
          "place-1",
        ),
      );

      await expectNewUserUntouched();
    });

    it("does not clear the new user's store", async () => {
      await Durability.clear();

      await expectNewUserUntouched();
    });

    it("stores no frame in the new user's store", async () => {
      await Durability.persistFrame(
        [taskRecord("t3", "The old user's")],
        "place-2",
      );

      await expectNewUserUntouched();
    });

    it("does not wipe the new user's store on a storage failure", async () => {
      // A pair the store cannot hold, so the write fails.
      Durability.persistReplica({id: () => {}, token: "statement"});

      await Durability.replicaWritten();

      assert.equal(Durability.mode, "memory");
      await expectNewUserUntouched();
    });
  });

  describe("wasAnswered()", () => {
    const restored = async () => {
      await seedPreviousLoad();
      await writeBatches([batchRecord(7), batchRecord(9)]);
      await Durability.open();
      await Durability.load();

      Durability.restore(true);
    };

    it("answers true for a number spent before the read and gone from the queue", async () => {
      await restored();

      assert.isTrue(Durability.wasAnswered(8));
      assert.isTrue(Durability.wasAnswered(41));
    });

    it("answers false for a number still in the queue", async () => {
      await restored();

      assert.isFalse(Durability.wasAnswered(7));
      assert.isFalse(Durability.wasAnswered(9));
    });

    it("answers false for a number above what the read saw", async () => {
      await restored();

      assert.isFalse(Durability.wasAnswered(42));
    });

    it("answers false before any restore", async () => {
      await seedPreviousLoad();
      await Durability.open();
      await Durability.load();

      assert.isFalse(Durability.wasAnswered(8));
    });

    // The restore runs again on every client-side navigation, and takes up nothing after the first.
    it("answers the same after a later restore that takes up nothing", async () => {
      await restored();

      assert.isNull(Durability.restore(true));

      assert.isTrue(Durability.wasAnswered(8));
      assert.isFalse(Durability.wasAnswered(9));
    });

    it("forgets what the read saw on reset", async () => {
      await restored();
      await Durability.reset();

      assert.isFalse(Durability.wasAnswered(8));
    });
  });

  describe("reset()", () => {
    it("deletes the database", async () => {
      await Durability.open();
      await Durability.load();
      await Durability.reset();

      const {db, upgraded} = await rawOpen();

      assert.isTrue(upgraded);
      assert.equal(Durability.mode, "memory");

      db.close();
    });

    it("forgets the write id", async () => {
      Durability.writeId = "write-1";

      await Durability.reset();

      assert.isNull(Durability.writeId);
    });
  });
});
