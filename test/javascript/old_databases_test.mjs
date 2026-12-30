"use strict";

// Imported by path and installed by hand, for the reasons durability_test.mjs gives.
import fakeIndexedDB from "../../assets/node_modules/fake-indexeddb/build/esm/fakeIndexedDB.js";
import FDBKeyRange from "../../assets/node_modules/fake-indexeddb/build/esm/FDBKeyRange.js";

import {
  assert,
  defineRuntimeGlobals,
  registerWebApis,
  sinon,
  waitForEventLoop,
} from "./support/helpers.mjs";

import Batches from "../../assets/js/batches.mjs";
import Clock from "../../assets/js/clock.mjs";
import Durability from "../../assets/js/durability.mjs";
import HologramRuntimeError from "../../assets/js/errors/runtime_error.mjs";
import LocalDatabase from "../../assets/js/local_database.mjs";
import OldDatabases from "../../assets/js/old_databases.mjs";
import Overlay from "../../assets/js/overlay.mjs";
import Replica from "../../assets/js/replica.mjs";
import Serializer from "../../assets/js/serializer.mjs";
import Sse from "../../assets/js/sse.mjs";
import SyncStream from "../../assets/js/sync_stream.mjs";
import Tabs from "../../assets/js/tabs.mjs";
import Type from "../../assets/js/type.mjs";
import Writes from "../../assets/js/writes.mjs";

defineRuntimeGlobals();
registerWebApis();

// Node's own BroadcastChannel delivers nothing under jsdom until it is warmed up like this, for the
// reasons tabs_test.mjs gives.
const nodeEvent = await new Promise((resolve) => {
  const controller = new AbortController();

  controller.signal.addEventListener("abort", (event) =>
    resolve(event.constructor),
  );
  controller.abort();
});

const jsdomEvent = globalThis.Event;

globalThis.Event = nodeEvent;

await new Promise((resolve) => {
  const speaking = new BroadcastChannel("hologram.warmup");
  const listening = new BroadcastChannel("hologram.warmup");

  listening.onmessage = () => {
    speaking.close();
    listening.close();

    resolve();
  };

  speaking.postMessage(0);
});

globalThis.Event = jsdomEvent;

describe("OldDatabases", () => {
  const OLD_NAME = "hologram.1.7.a1";
  const OLD_GROUP = `${OLD_NAME}.u1`;
  const OLD_PAIR = {id: "r-old", token: "statement-old"};
  const OTHER_NAME = "hologram.1.6.b2";
  const OTHER_PAIR = {id: "r-other", token: "statement-other"};

  let channels, originalIndexedDB, originalKeyRange, originalSync, releases;
  let delayStub, draining, runs, sendStub, sent, warnStub;

  before(() => {
    originalIndexedDB = globalThis.indexedDB;
    originalKeyRange = globalThis.IDBKeyRange;

    globalThis.indexedDB = fakeIndexedDB;
    globalThis.IDBKeyRange = FDBKeyRange;
  });

  after(() => {
    if (originalIndexedDB === undefined) {
      delete globalThis.indexedDB;
    } else {
      globalThis.indexedDB = originalIndexedDB;
    }

    if (originalKeyRange === undefined) {
      delete globalThis.IDBKeyRange;
    } else {
      globalThis.IDBKeyRange = originalKeyRange;
    }
  });

  beforeEach(async () => {
    channels = [];
    releases = [];
    runs = [];
    sent = [];

    originalSync = globalThis.Hologram.sync;
    globalThis.Hologram.sync = {dataModelDigest: "c3", protocolVersion: 7};

    Batches.reset();
    Clock.reset();
    LocalDatabase.reset();
    OldDatabases.reset();
    Replica.reset();

    LocalDatabase.actorKey = "u1";

    Replica.adopt({id: "r-new", token: "statement-new"});

    const drain = OldDatabases.drain;

    draining = sinon.stub(OldDatabases, "drain").callsFake(() => {
      const run = drain();

      runs.push(run);

      return run;
    });

    // Longer than any test, so that a retry runs only where a test asks for one.
    delayStub = sinon.stub(Sse, "computeReconnectDelay").returns(60_000);
    warnStub = sinon.stub(console, "warn");

    sendStub = sinon.stub(Writes, "send").callsFake(async (batch) => {
      sent.push(batch.id);

      return confirmed();
    });

    await Durability.reset();
    await Durability.open();

    await Tabs.join(Durability.groupName("u1"), {
      onLead: () => {},
      onMessage: () => {},
    });

    Tabs.ready();
  });

  afterEach(async () => {
    // A beat or a retry doesn't wait for the run it starts, which would go on into the cleanup.
    await Promise.all(runs);

    await Tabs.leave();

    releases.forEach((release) => release());
    channels.forEach((channel) => channel.close());

    Batches.reset();
    Clock.reset();
    OldDatabases.reset();
    Replica.reset();
    sinon.restore();

    SyncStream.stopReason = null;

    await Durability.reset();

    for (const {name} of await globalThis.indexedDB.databases()) {
      await settled(globalThis.indexedDB.deleteDatabase(name));
    }

    LocalDatabase.reset();
    LocalDatabase.actorKey = null;
    LocalDatabase.actorEntityId = null;

    globalThis.Hologram.sync = originalSync;
  });

  const confirmed = () => ({
    overridden_values: {},
    replacement_values: {},
    status: "confirmed",
  });

  const refused = (reason) => ({
    rejection_reason: Serializer.serialize(Type.atom(reason)),
    rejection_write_index: 0,
    status: "rejected",
  });

  const settled = (request) =>
    new Promise((resolve, reject) => {
      request.onerror = () => reject(request.error);
      request.onsuccess = () => resolve(request.result);
    });

  // Read and written through a connection of the test's own, closed at once so that nothing holds
  // up the cleanup's delete.
  const inDatabase = async (name, fn) => {
    const request = globalThis.indexedDB.open(name, 1);

    request.onupgradeneeded = () => {
      request.result.createObjectStore("entities", {keyPath: ["type", "id"]});
      request.result.createObjectStore("meta");
      request.result.createObjectStore("queue", {keyPath: "seq"});
    };

    const db = await settled(request);

    try {
      const transaction = db.transaction(["meta", "queue"], "readwrite");

      return await fn(
        transaction.objectStore("meta"),
        transaction.objectStore("queue"),
      );
    } finally {
      db.close();
    }
  };

  const record = (id, seq, {actorKey = "u1", stamp = 5_000 + seq} = {}) => ({
    actorKey,
    id,
    seq,
    syncedWriteIndexes: [],
    writes: [
      {entity_id: "t1", entity_type: "MyApp.OldTask", op: "delete", stamp},
    ],
  });

  const seed = (name, records, meta = {"replica:u1": OLD_PAIR}) =>
    inDatabase(name, async (metaStore, queue) => {
      metaStore.put(1_000, "openedAt");

      for (const [key, value] of Object.entries(meta)) {
        metaStore.put(value, key);
      }

      await Promise.all(records.map((entry) => settled(queue.put(entry))));
    });

  // Fails for a database that is gone, which would be made again here, with an empty queue.
  const queuedIds = async (name = OLD_NAME) => {
    const databases = await globalThis.indexedDB.databases();

    assert.include(
      databases.map((database) => database.name),
      name,
    );

    return inDatabase(name, async (_meta, queue) =>
      (await settled(queue.getAll())).map(({id}) => id),
    );
  };

  // A database whose batch is made after those of the old one, so it's sent after them.
  const seedOther = () =>
    seed(OTHER_NAME, [record("b9", 1, {stamp: 9_000})], {
      "replica:u1": OTHER_PAIR,
    });

  // Takes the lead of a group the way a tab of the old bundle would, waiting for it if it is held.
  const lead = (group = OLD_GROUP) => {
    const request = {granted: false};

    request.grant = new Promise((resolve) => {
      navigator.locks.request(`${group}.leader`, () => {
        request.granted = true;

        return new Promise((release) => {
          releases.push(release);
          resolve();
        });
      });
    });

    return request;
  };

  // Marks a database as open the way a tab of its bundle does, which also keeps it from being deleted
  // once its queue is empty.
  const holdOpen = (name = OLD_NAME) =>
    new Promise((resolve) => {
      navigator.locks.request(
        `${name}.open`,
        {mode: "shared"},
        () =>
          new Promise((release) => {
            releases.push(release);
            resolve();
          }),
      );
    });

  // What a tab of the old bundle hears on its group's channel.
  const listen = (group = OLD_GROUP) => {
    const channel = new BroadcastChannel(group);
    const heard = [];

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    channel.onmessage = ({data}) => heard.push(data);
    channels.push(channel);

    return heard;
  };

  const deliveries = async () => {
    await waitForEventLoop();
    await waitForEventLoop();
  };

  // Resolves once the given condition holds. A run reads the store, so how many turns of the event
  // loop it takes isn't the test's to know.
  const until = async (condition) => {
    for (let turn = 0; turn < 500; turn++) {
      if (await condition()) {
        return;
      }

      await waitForEventLoop();
    }

    assert.fail("the condition never held");
  };

  describe("beat()", () => {
    const beat = (times) => {
      for (let count = 0; count < times; count++) {
        OldDatabases.beat();
      }
    };

    it("wakes the sender on every fourth beat", () => {
      beat(3);
      sinon.assert.notCalled(draining);

      beat(1);
      sinon.assert.calledOnce(draining);

      beat(3);
      sinon.assert.calledOnce(draining);

      beat(1);
      sinon.assert.calledTwice(draining);
    });

    it("sends what a tab of the old bundle left when it closed", async () => {
      await seed(OLD_NAME, [record("b1", 1)]);
      await lead().grant;

      await OldDatabases.drain();

      sinon.assert.notCalled(sendStub);

      releases.forEach((release) => release());

      beat(4);
      await until(() => sent.length === 1);

      assert.deepStrictEqual(sent, ["b1"]);
    });

    it("goes on while an old database is left, with nothing queued", async () => {
      await seed(OLD_NAME, []);
      await holdOpen();
      await OldDatabases.drain();

      draining.resetHistory();
      beat(4);

      sinon.assert.calledOnce(draining);
    });

    it("does nothing once a run found no old database", async () => {
      await OldDatabases.drain();

      draining.resetHistory();
      beat(4);

      sinon.assert.notCalled(draining);
    });
  });

  describe("drain()", () => {
    it("sends the batches in order, under the old model and pair", async () => {
      await seed(OLD_NAME, [record("b2", 2), record("b1", 1)]);

      await OldDatabases.drain();

      assert.deepStrictEqual(sent, ["b1", "b2"]);

      const [batch, origin] = sendStub.firstCall.args;

      assert.equal(batch.actorKey, "u1");
      assert.equal(batch.seq, 1);
      assert.deepStrictEqual(batch.writes, record("b1", 1).writes);
      assert.deepStrictEqual(origin, {
        dataModelDigest: "a1",
        replica: OLD_PAIR,
      });
    });

    it("sends a batch with its answered-through number", async () => {
      await seed(OLD_NAME, [{...record("b4", 4), answeredThrough: 3}]);

      await OldDatabases.drain();

      const [batch, origin] = sendStub.firstCall.args;

      assert.equal(batch.answeredThrough, 3);
      assert.deepStrictEqual(origin.replica, OLD_PAIR);
    });

    it("sends one batch at a time", async () => {
      await seed(OLD_NAME, [record("b1", 1), record("b2", 2)]);

      let out = 0;
      let most = 0;

      sendStub.callsFake(async () => {
        most = Math.max(most, ++out);
        await waitForEventLoop();
        out--;

        return confirmed();
      });

      await OldDatabases.drain();

      sinon.assert.calledTwice(sendStub);
      assert.equal(most, 1);
    });

    it("sends the databases in the order their batches were made", async () => {
      await seed(OLD_NAME, [record("b1", 1, {stamp: 9_000})]);

      await seed(OTHER_NAME, [record("b2", 1, {stamp: 7_000})], {
        "replica:u1": OTHER_PAIR,
      });

      await OldDatabases.drain();

      assert.deepStrictEqual(sent, ["b2", "b1"]);

      assert.deepStrictEqual(sendStub.firstCall.args[1], {
        dataModelDigest: "b2",
        replica: OTHER_PAIR,
      });
    });

    it("sends a visitor's batches", async () => {
      LocalDatabase.actorKey = null;

      await seed(OLD_NAME, [record("b1", 1, {actorKey: null})], {
        "replica:anonymous": OLD_PAIR,
      });

      const heard = listen(`${OLD_NAME}.anonymous`);

      await OldDatabases.drain();
      await deliveries();

      assert.deepStrictEqual(sent, ["b1"]);
      assert.equal(heard.length, 1);
    });

    it("keeps another user's batches", async () => {
      await seed(OLD_NAME, [
        record("b1", 1, {actorKey: "u2"}),
        record("b2", 2),
      ]);

      await OldDatabases.drain();

      assert.deepStrictEqual(sent, ["b2"]);
      assert.deepStrictEqual(await queuedIds(), ["b1"]);
    });

    it("moves the clock past the old database's", async () => {
      const clock = Date.now() * 1000;

      await seed(OLD_NAME, [record("b1", 1)], {
        clock,
        "replica:u1": OLD_PAIR,
      });

      await OldDatabases.drain();

      assert.isAtLeast(Clock.last(), clock);
    });

    it("leaves the clock where the old database's is too far ahead", async () => {
      await seed(OLD_NAME, [record("b1", 1)], {
        clock: (Date.now() + 3_600_000) * 1000,
        "replica:u1": OLD_PAIR,
      });

      await OldDatabases.drain();

      assert.equal(Clock.last(), 0);
      assert.deepStrictEqual(sent, ["b1"]);
    });

    it("folds nothing of a batch it sends", async () => {
      await seed(OLD_NAME, [record("b1", 1)]);

      const names = [];

      sendStub.callsFake(async () => {
        names.push(Overlay.names("MyApp.OldTask", "t1"));

        return confirmed();
      });

      await OldDatabases.drain();

      assert.deepStrictEqual(names, [false]);
      assert.equal(Batches.pendingCount(), 0);
    });

    it("keeps a batch whose database holds no pair where there's no spare one, and goes on to the next one", async () => {
      await seed(OLD_NAME, [record("b1", 1)], {});

      await seed(OTHER_NAME, [record("b2", 1, {stamp: 9_000})], {
        "replica:u1": OTHER_PAIR,
      });

      await OldDatabases.drain();

      assert.deepStrictEqual(sent, ["b2"]);
      assert.deepStrictEqual(await queuedIds(), ["b1"]);
    });
  });

  describe("drain(), which tab sends", () => {
    const assertNothingSent = async () => {
      await OldDatabases.drain();

      sinon.assert.notCalled(sendStub);
      assert.deepStrictEqual(await queuedIds(), ["b1"]);
    };

    beforeEach(() => seed(OLD_NAME, [record("b1", 1)]));

    it("sends nothing while following", async () => {
      Tabs.leader = false;

      await assertNothingSent();

      Tabs.leader = true;
    });

    it("sends nothing in a leader that isn't ready", async () => {
      await Tabs.leave();

      await Tabs.join(Durability.groupName("u1"), {
        onLead: () => {},
        onMessage: () => {},
      });

      assert.isTrue(Tabs.leader);
      await assertNothingSent();
    });

    it("sends nothing outside a group", async () => {
      await Tabs.leave();

      await assertNothingSent();
    });

    it("sends nothing with no store", async () => {
      Durability.detach();

      await assertNothingSent();
    });

    it("sends nothing once the server stopped the tab", async () => {
      SyncStream.stopReason = "protocol_version";

      await assertNothingSent();
    });

    it("sends nothing while the tab holds its writes", async () => {
      sinon.stub(SyncStream, "holdsWrites").returns(true);

      await assertNothingSent();
    });

    it("stops before the next send once it no longer may", async () => {
      await seed(OLD_NAME, [record("b2", 2)]);

      sendStub.callsFake(async () => {
        SyncStream.stopReason = "protocol_version";

        return confirmed();
      });

      await OldDatabases.drain();

      sinon.assert.calledOnce(sendStub);
      assert.deepStrictEqual(await queuedIds(), ["b2"]);
    });

    it("sends nothing when it no longer may once the queue is read", async () => {
      const read = Durability.oldBatch;

      sinon.stub(Durability, "oldBatch").callsFake(async (...args) => {
        const queued = await read(...args);

        Tabs.leader = false;

        return queued;
      });

      await assertNothingSent();

      Tabs.leader = true;
    });

    it("stops when the user changes", async () => {
      await seed(OLD_NAME, [
        record("b2", 2),
        record("b3", 3, {actorKey: "u2"}),
      ]);

      sendStub.callsFake(async (batch) => {
        sent.push(batch.id);
        LocalDatabase.actorKey = "u2";

        return confirmed();
      });

      await OldDatabases.drain();

      assert.deepStrictEqual(sent, ["b1"]);
      assert.deepStrictEqual(await queuedIds(), ["b2", "b3"]);
    });

    it("runs again when woken while it runs", async () => {
      await seed(
        OLD_NAME,
        [record("b2", 2), record("b3", 3, {actorKey: "u2"})],
        {"replica:u2": OTHER_PAIR},
      );

      sendStub.onFirstCall().callsFake(async (batch) => {
        sent.push(batch.id);
        LocalDatabase.actorKey = "u2";
        OldDatabases.drain();

        return confirmed();
      });

      await OldDatabases.drain();

      assert.deepStrictEqual(sent, ["b1", "b3"]);
      assert.deepStrictEqual(await queuedIds(), ["b2"]);
    });

    it("can be run again after a run has ended", async () => {
      await OldDatabases.drain();

      await seed(OLD_NAME, [record("b2", 2)]);
      await OldDatabases.drain();

      assert.deepStrictEqual(sent, ["b1", "b2"]);
    });

    it("passes over a database whose group a tab leads", async () => {
      await seedOther();
      await lead().grant;

      await OldDatabases.drain();

      assert.deepStrictEqual(sent, ["b9"]);
      assert.deepStrictEqual(await queuedIds(), ["b1"]);
    });

    it("holds the group's lead while it sends, and lets go of it after", async () => {
      let granted, leading;

      sendStub.callsFake(async () => {
        leading = lead();
        await waitForEventLoop();

        granted = leading.granted;

        return confirmed();
      });

      await OldDatabases.drain();
      await leading.grant;

      assert.isFalse(granted);
    });

    it("leaves the rest to a tab that takes the lead between two batches", async () => {
      await seed(OLD_NAME, [record("b2", 2)]);

      let leading;

      sendStub.callsFake(async (batch) => {
        sent.push(batch.id);
        leading = lead();

        return confirmed();
      });

      await OldDatabases.drain();

      assert.deepStrictEqual(sent, ["b1"]);
      assert.isTrue(leading.granted);
      assert.deepStrictEqual(await queuedIds(), ["b2"]);
    });

    it("reads the queue afresh before each batch", async () => {
      await seed(OLD_NAME, [record("b2", 2), record("b3", 3)]);

      sendStub.onFirstCall().callsFake(async (batch) => {
        sent.push(batch.id);

        // Sent meanwhile by a tab of the old bundle.
        await inDatabase(OLD_NAME, (_meta, queue) => settled(queue.delete(2)));

        return confirmed();
      });

      await OldDatabases.drain();

      assert.deepStrictEqual(sent, ["b1", "b3"]);
    });

    it("goes on to the next database when one can't be read", async () => {
      await seedOther();

      const read = Durability.oldBatch;

      sinon
        .stub(Durability, "oldBatch")
        .callsFake((name, owner) =>
          name === OLD_NAME ? Promise.resolve(null) : read(name, owner),
        );

      await OldDatabases.drain();

      assert.deepStrictEqual(sent, ["b9"]);
    });
  });

  describe("drain(), what an answer does", () => {
    beforeEach(async () => {
      await seed(OLD_NAME, [record("b1", 1)]);
    });

    it("deletes a confirmed batch and tells the old group", async () => {
      await holdOpen();

      const heard = listen();

      await OldDatabases.drain();
      await deliveries();

      assert.deepStrictEqual(await queuedIds(), []);

      assert.deepStrictEqual(heard, [
        {answer: confirmed(), kind: "answered", seq: 1},
      ]);

      assert.deepStrictEqual(Batches.rejected, []);
      sinon.assert.notCalled(warnStub);
    });

    it("tells the old group each batch's number", async () => {
      await seed(OLD_NAME, [record("b4", 4)]);

      const heard = listen();

      await OldDatabases.drain();
      await deliveries();

      assert.deepStrictEqual(
        heard.map(({seq}) => seq),
        [1, 4],
      );
    });

    it("deletes a confirmed batch with untranslated values", async () => {
      await holdOpen();

      sendStub.resolves({
        ...confirmed(),
        untranslated_values: {0: {title: "Old title"}},
      });

      await OldDatabases.drain();

      assert.deepStrictEqual(await queuedIds(), []);
    });

    it("tells the old group before it deletes", async () => {
      const posting = sinon.spy(BroadcastChannel.prototype, "postMessage");
      const forgetting = sinon.spy(Durability, "forgetOldBatch");

      await OldDatabases.drain();

      sinon.assert.callOrder(posting, forgetting);
    });

    it("deletes a refused batch, lists it and says so", async () => {
      await holdOpen();

      const heard = listen();
      const answer = refused("entity_not_found");

      sendStub.resolves(answer);

      await OldDatabases.drain();
      await deliveries();

      assert.deepStrictEqual(await queuedIds(), []);
      assert.deepStrictEqual(heard, [{answer, kind: "answered", seq: 1}]);

      assert.equal(Batches.rejected.length, 1);

      const [batch] = Batches.rejected;

      assert.equal(batch.id, "b1");
      assert.equal(batch.dataModelDigest, "a1");
      assert.deepStrictEqual(
        batch.rejectionReason,
        Type.atom("entity_not_found"),
      );
      assert.equal(batch.state, "rejected");
      assert.equal(batch.rejectionWriteIndex, 0);

      sinon.assert.calledOnceWithExactly(
        warnStub,
        "Hologram: a write queued before an update was refused",
        ":entity_not_found",
      );
    });

    it("says what a proxy has to let through for a batch refused as too big", async () => {
      sendStub.resolves({
        ...refused("batch_too_large"),
        request_size: 1_200_000,
      });

      await OldDatabases.drain();

      sinon.assert.calledOnceWithExactly(
        warnStub,
        "Hologram: batch 1 was refused as too big: its request was 1200000 bytes. Let request bodies of at least 8064000 bytes through to /hologram/write, or lower max_write_batch_size under :sync.",
      );
    });

    it("says to split the writes of a batch that took too much memory to decode", async () => {
      sendStub.resolves({
        ...refused("batch_too_large"),
        memory_limit: 128_000_000,
        request_size: 7_000_000,
        server_limit: null,
      });

      await OldDatabases.drain();

      sinon.assert.calledOnceWithExactly(
        warnStub,
        "Hologram: batch 1 was refused: decoding it took more than the 128000000 bytes of memory the server allows. Split the writes of the action that made it into several actions.",
      );
    });

    it("deletes a batch refused after its user left, and tells the old group alone", async () => {
      await holdOpen();

      const heard = listen();
      const posting = sinon.spy(BroadcastChannel.prototype, "postMessage");

      sendStub.callsFake(async () => {
        LocalDatabase.actorKey = "u2";

        return refused("entity_not_found");
      });

      await OldDatabases.drain();
      await deliveries();

      assert.deepStrictEqual(await queuedIds(), []);
      assert.equal(heard.length, 1);

      const told = posting
        .getCalls()
        .filter(({args}) => args[0].kind === "answered")
        .map(({thisValue}) => thisValue.name);

      assert.deepStrictEqual(told, [OLD_GROUP]);
      assert.deepStrictEqual(Batches.rejected, []);
      sinon.assert.notCalled(warnStub);
    });

    it("goes on after a refused batch", async () => {
      await holdOpen();

      await seed(OLD_NAME, [record("b2", 2)]);

      sendStub.onFirstCall().resolves(refused("entity_not_found"));

      await OldDatabases.drain();

      assert.deepStrictEqual(sent, ["b2"]);
      assert.deepStrictEqual(await queuedIds(), []);
    });

    it("keeps a batch nobody answered and ends the run", async () => {
      await seed(OLD_NAME, [record("b2", 2)]);
      await seedOther();

      const heard = listen();

      sendStub.rejects(new Error("offline"));

      await OldDatabases.drain();
      await deliveries();

      sinon.assert.calledOnce(sendStub);
      assert.deepStrictEqual(await queuedIds(), ["b1", "b2"]);
      assert.deepStrictEqual(await queuedIds(OTHER_NAME), ["b9"]);
      assert.deepStrictEqual(heard, []);
    });

    it("keeps a batch answered without a verdict", async () => {
      sendStub.resolves({httpStatus: 503, status: "failed"});

      await OldDatabases.drain();

      assert.deepStrictEqual(await queuedIds(), ["b1"]);
    });

    it("goes on to the next database after a batch the server failed on, and retries", async () => {
      await seed(OLD_NAME, [record("b2", 2)]);
      await seedOther();

      sendStub.callsFake(async (batch) => {
        sent.push(batch.id);

        return batch.id === "b1"
          ? {httpStatus: 500, status: "failed"}
          : confirmed();
      });

      await OldDatabases.drain();

      assert.deepStrictEqual(sent, ["b1", "b9"]);
      assert.deepStrictEqual(await queuedIds(), ["b1", "b2"]);
      sinon.assert.calledOnceWithExactly(delayStub, 1);
    });

    it("isn't run again by a wake during a send that failed", async () => {
      sendStub.callsFake(async () => {
        OldDatabases.drain();

        return {httpStatus: 503, status: "failed"};
      });

      await OldDatabases.drain();

      sinon.assert.calledOnce(sendStub);
    });

    it("is run again by a wake during a send that failed as the user changed", async () => {
      await seed(OLD_NAME, [record("b2", 2, {actorKey: "u2"})], {
        "replica:u2": OTHER_PAIR,
      });

      sendStub.onFirstCall().callsFake(async () => {
        LocalDatabase.actorKey = "u2";
        OldDatabases.drain();

        return {httpStatus: 409, status: "failed"};
      });

      await OldDatabases.drain();

      assert.deepStrictEqual(sent, ["b2"]);
      assert.deepStrictEqual(await queuedIds(), ["b1"]);
    });

    it("isn't run again by a wake during a delete that failed", async () => {
      const readSpy = sinon.spy(Durability, "oldBatch");

      sinon
        .stub(Durability, "forgetOldBatch")
        .resolves(false)
        .onFirstCall()
        .callsFake(async () => {
          OldDatabases.drain();

          return false;
        });

      await OldDatabases.drain();

      sinon.assert.calledOnce(readSpy);
    });

    it("is run again by a wake during a delete that failed as the user changed", async () => {
      await seed(OLD_NAME, [record("b2", 2, {actorKey: "u2"})], {
        "replica:u2": OTHER_PAIR,
      });

      sinon
        .stub(Durability, "forgetOldBatch")
        .callThrough()
        .onFirstCall()
        .callsFake(async () => {
          LocalDatabase.actorKey = "u2";
          OldDatabases.drain();

          return false;
        });

      await OldDatabases.drain();

      assert.deepStrictEqual(sent, ["b1", "b2"]);
      assert.deepStrictEqual(await queuedIds(), ["b1"]);
    });

    it("moves the clock past that of a database it passes over for the page load", async () => {
      sendStub.resolves(refused("unknown_data_model"));

      await OldDatabases.drain();

      const clock = Date.now() * 1000;

      await seed(OLD_NAME, [], {clock});
      await OldDatabases.drain();

      sinon.assert.calledOnce(sendStub);
      assert.isAtLeast(Clock.last(), clock);
    });

    it("ends the run when the delete fails", async () => {
      await seedOther();

      sinon.stub(Durability, "forgetOldBatch").resolves(false);

      await OldDatabases.drain();

      assert.deepStrictEqual(sent, ["b1"]);
    });

    it("deletes a batch it couldn't delete before without sending it again", async () => {
      await holdOpen();

      sinon
        .stub(Durability, "forgetOldBatch")
        .callThrough()
        .onFirstCall()
        .resolves(false);

      await OldDatabases.drain();

      assert.deepStrictEqual(await queuedIds(), ["b1"]);

      await OldDatabases.drain();

      assert.deepStrictEqual(sent, ["b1"]);
      assert.deepStrictEqual(await queuedIds(), []);
    });

    it("keeps a batch whose model the server can't place, without stopping the tab", async () => {
      await seedOther();

      const heard = listen();

      sendStub.onFirstCall().resolves(refused("unknown_data_model"));

      await OldDatabases.drain();
      await deliveries();

      assert.isNull(SyncStream.stopReason);
      assert.deepStrictEqual(Batches.rejected, []);
      assert.deepStrictEqual(heard, []);

      assert.deepStrictEqual(sent, ["b9"]);
      assert.deepStrictEqual(await queuedIds(), ["b1"]);

      sinon.assert.calledOnceWithExactly(
        warnStub,
        "Hologram: writes queued before an update are kept, since the server doesn't know the data model they were made under",
      );
    });

    it("asks about a model the server can't place once per page load", async () => {
      sendStub.resolves(refused("unknown_data_model"));

      await OldDatabases.drain();
      await OldDatabases.drain();

      sinon.assert.calledOnce(sendStub);
      sinon.assert.calledOnceWithExactly(
        warnStub,
        "Hologram: writes queued before an update are kept, since the server doesn't know the data model they were made under",
      );
    });

    it("keeps a batch whose number is taken where there's no spare pair, and goes on to the next database", async () => {
      await seedOther();

      const heard = listen();

      sendStub.onFirstCall().resolves(refused("seq_taken"));

      await OldDatabases.drain();
      await deliveries();

      assert.deepStrictEqual(sent, ["b9"]);
      assert.deepStrictEqual(heard, []);
      assert.deepStrictEqual(Batches.rejected, []);
      assert.deepStrictEqual(await queuedIds(), ["b1"]);

      // Not for the page load.
      await OldDatabases.drain();

      assert.deepStrictEqual(sent, ["b9", "b1"]);
    });

    it("retries after a send that failed", async () => {
      await holdOpen();

      delayStub.returns(0);

      sendStub.onFirstCall().resolves({httpStatus: 503, status: "failed"});
      sendStub.onSecondCall().rejects(new Error("offline"));

      await OldDatabases.drain();

      assert.deepStrictEqual(await queuedIds(), ["b1"]);

      await until(async () => (await queuedIds()).length === 0);

      sinon.assert.calledThrice(sendStub);

      assert.deepStrictEqual(
        delayStub.args.map(([attempts]) => attempts),
        [1, 2],
      );
    });

    it("retries after a delete that failed", async () => {
      await holdOpen();

      delayStub.returns(0);

      sinon
        .stub(Durability, "forgetOldBatch")
        .callThrough()
        .onFirstCall()
        .resolves(false);

      await OldDatabases.drain();
      await until(async () => (await queuedIds()).length === 0);

      assert.deepStrictEqual(sent, ["b1"]);
    });

    it("counts the tries afresh after an answer", async () => {
      await seed(OLD_NAME, [record("b2", 2)]);

      const failed = {httpStatus: 503, status: "failed"};

      sendStub.onFirstCall().resolves(failed);
      sendStub.onSecondCall().resolves(confirmed());
      sendStub.onThirdCall().resolves(failed);

      await OldDatabases.drain();
      await OldDatabases.drain();

      assert.deepStrictEqual(
        delayStub.args.map(([attempts]) => attempts),
        [1, 1],
      );
    });

    it("waits out no delay left from before a run", async () => {
      const clearing = sinon.spy(globalThis, "clearTimeout");
      const timing = sinon.spy(globalThis, "setTimeout");

      sendStub.onFirstCall().resolves({httpStatus: 503, status: "failed"});

      await OldDatabases.drain();

      const index = timing.args.findIndex(([, delay]) => delay === 60_000);
      const timer = timing.returnValues[index];

      clearing.resetHistory();
      await OldDatabases.drain();

      sinon.assert.calledWithExactly(clearing, timer);
      assert.deepStrictEqual(sent, ["b1"]);
    });

    it("doesn't retry after a send that failed as the user changed", async () => {
      sendStub.callsFake(async () => {
        LocalDatabase.actorKey = "u2";

        return {httpStatus: 409, status: "failed"};
      });

      await OldDatabases.drain();

      sinon.assert.notCalled(delayStub);
    });

    it("says what a run raised, and retries", async () => {
      await holdOpen();

      const errorStub = sinon.stub(console, "error");
      const raised = new Error("no locks");

      delayStub.returns(0);

      sinon
        .stub(navigator.locks, "request")
        .callThrough()
        .onFirstCall()
        .rejects(raised);

      await OldDatabases.drain();

      sinon.assert.calledOnceWithExactly(
        errorStub,
        "Hologram: sending the writes queued before an update failed",
        raised,
      );

      await until(async () => (await queuedIds()).length === 0);

      assert.deepStrictEqual(sent, ["b1"]);
    });

    it("is run again by a wake during a run that raised as the user changed", async () => {
      sinon.stub(console, "error");

      await seed(OLD_NAME, [record("b2", 2, {actorKey: "u2"})], {
        "replica:u2": OTHER_PAIR,
      });

      sinon
        .stub(navigator.locks, "request")
        .callThrough()
        .onFirstCall()
        .callsFake(async () => {
          LocalDatabase.actorKey = "u2";
          OldDatabases.drain();

          throw new Error("no locks");
        });

      await OldDatabases.drain();

      assert.deepStrictEqual(sent, ["b2"]);
    });

    it("passes over a database with a malformed batch for the page load", async () => {
      const errorStub = sinon.stub(console, "error");

      await seedOther();

      sendStub
        .onFirstCall()
        .rejects(new HologramRuntimeError("write failed: nope"));

      await OldDatabases.drain();
      await OldDatabases.drain();

      sinon.assert.calledOnce(errorStub);
      assert.deepStrictEqual(sent, ["b9"]);
      assert.deepStrictEqual(await queuedIds(), ["b1"]);
    });

    it("doesn't count as sending this tab's own queue", async () => {
      let sending = null;

      sendStub.callsFake(async () => {
        sending = Batches.isSending();

        return confirmed();
      });

      await OldDatabases.drain();

      assert.isFalse(sending);
    });
  });

  describe("drain(), what it deletes", () => {
    const databaseNames = async () =>
      (await globalThis.indexedDB.databases()).map(({name}) => name);

    // The lock a delete holds until it's over.
    const deletesDone = (name = OLD_NAME) =>
      navigator.locks.request(`${name}.open`, {mode: "shared"}, () => {});

    const drain = async () => {
      await OldDatabases.drain();
      await deletesDone();
    };

    // Ends a delete that is blocked, when it got as far as being asked for. Also after a failed
    // assertion, since its lock would hold up the tests that follow.
    const settleDelete = async (request) => {
      request.onsuccess?.();
      await deletesDone();
    };

    it("deletes a database once its batches are answered", async () => {
      await seed(OLD_NAME, [record("b1", 1), record("b2", 2)]);

      await drain();

      assert.deepStrictEqual(sent, ["b1", "b2"]);
      assert.deepStrictEqual(await databaseNames(), [
        Durability.databaseName(),
      ]);
    });

    it("deletes a database it found empty", async () => {
      await seed(OLD_NAME, []);

      await drain();

      sinon.assert.notCalled(sendStub);
      assert.notInclude(await databaseNames(), OLD_NAME);
    });

    it("keeps a database a tab has open, and goes on to the next one", async () => {
      await seed(OLD_NAME, [record("b1", 1)]);
      await seedOther();
      await holdOpen();

      await OldDatabases.drain();
      await deletesDone(OTHER_NAME);

      assert.deepStrictEqual(sent, ["b1", "b9"]);

      const names = await databaseNames();

      assert.include(names, OLD_NAME);
      assert.notInclude(names, OTHER_NAME);
    });

    it("deletes a database kept for a tab that had it open, once that tab is gone", async () => {
      await seed(OLD_NAME, []);
      await holdOpen();
      await OldDatabases.drain();

      releases.forEach((release) => release());
      await drain();

      assert.notInclude(await databaseNames(), OLD_NAME);
    });

    it("keeps a database while a tab leads its group", async () => {
      await seed(OLD_NAME, []);
      await lead().grant;

      await drain();

      assert.include(await databaseNames(), OLD_NAME);
    });

    it("keeps a database with another user's batch", async () => {
      await seed(OLD_NAME, [
        record("b1", 1),
        record("b2", 2, {actorKey: "u2"}),
      ]);

      await drain();

      assert.deepStrictEqual(sent, ["b1"]);
      assert.deepStrictEqual(await queuedIds(), ["b2"]);
    });

    it("keeps a database a batch was filed in since its queue was read", async () => {
      await seed(OLD_NAME, []);

      const read = Durability.oldBatch;

      sinon.stub(Durability, "oldBatch").callsFake(async (name, owner) => {
        const queued = await read(name, owner);

        await seed(OLD_NAME, [record("b1", 1)]);

        return queued;
      });

      await drain();

      sinon.assert.notCalled(sendStub);
      assert.deepStrictEqual(await queuedIds(), ["b1"]);
    });

    it("keeps a database whose batch wasn't answered", async () => {
      await seed(OLD_NAME, [record("b1", 1)]);
      sendStub.resolves({status: "failed"});

      await drain();

      assert.deepStrictEqual(await queuedIds(), ["b1"]);
    });

    it("keeps a newer database and its own", async () => {
      await seed(OLD_NAME, []);

      await inDatabase(OLD_NAME, (meta) =>
        settled(meta.put(Durability.openedAt + 1, "openedAt")),
      );

      await drain();

      const names = await databaseNames();

      assert.include(names, OLD_NAME);
      assert.include(names, Durability.databaseName());
    });

    it("doesn't wait for a delete that is blocked", async () => {
      await seed(OLD_NAME, []);
      await seedOther();

      const request = {};

      const deleting = sinon.stub(globalThis.indexedDB, "deleteDatabase");

      deleting.callThrough();
      deleting.withArgs(OLD_NAME).returns(request);

      try {
        await OldDatabases.drain();
        await deletesDone(OTHER_NAME);
        deleting.restore();

        sinon.assert.calledWithExactly(deleting, OLD_NAME);

        // Held by the blocked delete.
        const isLockFree = await navigator.locks.request(
          `${OLD_NAME}.open`,
          {ifAvailable: true},
          (lock) => lock !== null,
        );

        assert.isFalse(isLockFree);
        assert.deepStrictEqual(sent, ["b9"]);
        assert.notInclude(await databaseNames(), OTHER_NAME);
      } finally {
        await settleDelete(request);
      }
    });

    it("asks for nothing while a delete is blocked", async () => {
      await seed(OLD_NAME, []);

      const request = {};

      const deleting = sinon
        .stub(globalThis.indexedDB, "deleteDatabase")
        .returns(request);

      try {
        await OldDatabases.drain();

        const opening = sinon.spy(globalThis.indexedDB, "open");

        await OldDatabases.drain();

        sinon.assert.notCalled(opening);
        sinon.assert.calledOnce(deleting);
      } finally {
        deleting.restore();

        await settleDelete(request);
      }
    });
  });

  describe("drain(), under a spare pair", () => {
    const FORBIDDEN = {httpStatus: 403, status: "failed"};
    const SPARE = {id: "r-spare", token: "statement-spare"};
    const NEXT_SPARE = {id: "r-spare-2", token: "statement-spare-2"};

    // What each send carried: the batch's id, its number and the id of its pair.
    const sends = () =>
      sendStub.args.map(([batch, {replica}]) => [
        batch.id,
        batch.seq,
        replica.id,
      ]);

    // Answers the sends under the given pair, and confirms the others.
    const answerUnder = (pair, answer) =>
      sendStub.callsFake(async (_batch, {replica}) =>
        replica.id === pair.id ? answer : confirmed(),
      );

    beforeEach(() => Replica.keepFresh(SPARE));

    it("sends a batch whose database holds no pair", async () => {
      await holdOpen();

      await seed(OLD_NAME, [record("b4", 4)], {});

      await OldDatabases.drain();

      assert.deepStrictEqual(sends(), [["b4", 1, "r-spare"]]);

      assert.deepStrictEqual(sendStub.firstCall.args[1], {
        dataModelDigest: "a1",
        replica: SPARE,
      });

      assert.deepStrictEqual(await queuedIds(), []);
    });

    // Counted in its own pair's numbering, which says nothing under the spare one.
    it("sends a batch without its answered-through number", async () => {
      await holdOpen();

      await seed(OLD_NAME, [{...record("b4", 4), answeredThrough: 3}], {});

      await OldDatabases.drain();

      assert.deepStrictEqual(sends(), [["b4", 1, "r-spare"]]);
      assert.isNull(sendStub.firstCall.args[0].answeredThrough);
    });

    it("sends a batch whose pair the server refused", async () => {
      await holdOpen();

      await seed(OLD_NAME, [record("b4", 4)]);
      answerUnder(OLD_PAIR, FORBIDDEN);

      await OldDatabases.drain();

      assert.deepStrictEqual(sends(), [
        ["b4", 4, "r-old"],
        ["b4", 1, "r-spare"],
      ]);

      assert.deepStrictEqual(await queuedIds(), []);
      sinon.assert.notCalled(delayStub);
    });

    it("sends a batch whose number is taken", async () => {
      await holdOpen();

      await seed(OLD_NAME, [record("b4", 4)]);
      answerUnder(OLD_PAIR, refused("seq_taken"));

      await OldDatabases.drain();

      assert.deepStrictEqual(sends(), [
        ["b4", 4, "r-old"],
        ["b4", 1, "r-spare"],
      ]);

      assert.deepStrictEqual(await queuedIds(), []);
      assert.deepStrictEqual(Batches.rejected, []);
    });

    it("takes none where the stored pair does", async () => {
      await seed(OLD_NAME, [record("b1", 1)]);

      await OldDatabases.drain();

      assert.deepStrictEqual(Replica.takeSpare(), SPARE);
    });

    it("takes none for another failure", async () => {
      await seed(OLD_NAME, [record("b1", 1)]);
      answerUnder(OLD_PAIR, {httpStatus: 409, status: "failed"});

      await OldDatabases.drain();

      sinon.assert.calledOnce(sendStub);
      assert.deepStrictEqual(Replica.takeSpare(), SPARE);
    });

    it("sends every database under the same one, counting on", async () => {
      await seed(OLD_NAME, [record("b4", 4), record("b5", 5)], {});
      await seed(OTHER_NAME, [record("b9", 1, {stamp: 9_000})], {});

      await OldDatabases.drain();

      assert.deepStrictEqual(sends(), [
        ["b4", 1, "r-spare"],
        ["b5", 2, "r-spare"],
        ["b9", 3, "r-spare"],
      ]);
    });

    it("keeps it across runs, and spends no number twice", async () => {
      await seed(OLD_NAME, [record("b4", 4)], {});
      sendStub.onFirstCall().rejects(new Error("offline"));

      await OldDatabases.drain();

      // A handshake since brought another.
      Replica.keepFresh(NEXT_SPARE);

      await OldDatabases.drain();

      assert.deepStrictEqual(sends(), [
        ["b4", 1, "r-spare"],
        ["b4", 2, "r-spare"],
      ]);

      assert.deepStrictEqual(Replica.takeSpare(), NEXT_SPARE);
    });

    it("tells the old group the batch's own number, and that it went under another pair", async () => {
      await seed(OLD_NAME, [record("b4", 4)], {});

      const heard = listen();

      await OldDatabases.drain();
      await deliveries();

      assert.deepStrictEqual(heard, [
        {
          answer: {...confirmed(), other_replica: true},
          kind: "answered",
          seq: 4,
        },
      ]);
    });

    it("lists a refused batch under its own number", async () => {
      await holdOpen();

      await seed(OLD_NAME, [record("b4", 4)], {});
      sendStub.resolves(refused("entity_not_found"));

      await OldDatabases.drain();

      assert.deepStrictEqual(
        Batches.rejected.map(({id, seq}) => [id, seq]),
        [["b4", 4]],
      );

      assert.deepStrictEqual(await queuedIds(), []);
    });

    [
      ["the server refused", FORBIDDEN],
      ["whose number is taken", refused("seq_taken")],
    ].forEach(([what, answer]) => {
      it(`drops one ${what}, and takes another after a delay`, async () => {
        await holdOpen();

        await seed(OLD_NAME, [record("b4", 4), record("b5", 5)], {});

        const heard = listen();
        const timing = sinon.spy(globalThis, "setTimeout");

        answerUnder(SPARE, answer);

        await OldDatabases.drain();
        await deliveries();

        assert.deepStrictEqual(sends(), [["b4", 1, "r-spare"]]);
        assert.deepStrictEqual(heard, []);
        assert.deepStrictEqual(Batches.rejected, []);
        assert.deepStrictEqual(await queuedIds(), ["b4", "b5"]);
        sinon.assert.calledOnceWithExactly(delayStub, 1);

        const retries = timing.args.filter(([, delay]) => delay === 60_000);

        assert.equal(retries.length, 1);

        Replica.keepFresh(NEXT_SPARE);

        // What the timer does once the delay ends.
        retries[0][0]();
        await Promise.all(runs);

        assert.deepStrictEqual(sends().slice(1), [
          ["b4", 1, "r-spare-2"],
          ["b5", 2, "r-spare-2"],
        ]);

        assert.deepStrictEqual(await queuedIds(), []);
      });
    });

    it("keeps it where the server can't place the model of a batch sent under it", async () => {
      await seed(OLD_NAME, [record("b4", 4)], {});
      await seed(OTHER_NAME, [record("b9", 1, {stamp: 9_000})], {});

      sendStub.onFirstCall().resolves(refused("unknown_data_model"));

      await OldDatabases.drain();

      assert.deepStrictEqual(sends(), [
        ["b4", 1, "r-spare"],
        ["b9", 2, "r-spare"],
      ]);

      assert.deepStrictEqual(await queuedIds(), ["b4"]);
      assert.deepStrictEqual(Batches.rejected, []);
    });

    it("waits for a handshake to bring one", async () => {
      Replica.takeSpare();

      await seed(OLD_NAME, [record("b4", 4)], {});
      await OldDatabases.drain();

      sinon.assert.notCalled(sendStub);
      sinon.assert.notCalled(delayStub);
      assert.deepStrictEqual(await queuedIds(), ["b4"]);

      Replica.keepFresh(SPARE);
      await OldDatabases.drain();

      assert.deepStrictEqual(sends(), [["b4", 1, "r-spare"]]);
    });

    it("never takes the page's pair, or the one in use", async () => {
      Replica.offer({id: "r-page", token: "statement-page"});

      await seed(OLD_NAME, [record("b4", 4)]);
      answerUnder(OLD_PAIR, FORBIDDEN);

      await OldDatabases.drain();

      assert.deepStrictEqual(sends(), [["b4", 4, "r-old"]]);
      assert.equal(Replica.fresh.id, "r-page");
      assert.equal(Replica.id, "r-new");
      assert.deepStrictEqual(await queuedIds(), ["b4"]);
    });

    it("takes another once the user changes", async () => {
      await seed(
        OLD_NAME,
        [record("b4", 4), record("b5", 5, {actorKey: "u2"})],
        {},
      );

      await OldDatabases.drain();

      LocalDatabase.actorKey = "u2";
      await OldDatabases.drain();

      assert.deepStrictEqual(sends(), [["b4", 1, "r-spare"]]);

      Replica.keepFresh(NEXT_SPARE);
      await OldDatabases.drain();

      assert.deepStrictEqual(sends().slice(1), [["b5", 1, "r-spare-2"]]);
    });

    it("isn't sent under one once the user changed during the send under its own", async () => {
      await seed(OLD_NAME, [record("b4", 4)]);

      sendStub.callsFake(async () => {
        LocalDatabase.actorKey = "u2";

        return FORBIDDEN;
      });

      await OldDatabases.drain();

      sinon.assert.calledOnce(sendStub);
      assert.deepStrictEqual(Replica.takeSpare(), SPARE);
      assert.deepStrictEqual(await queuedIds(), ["b4"]);
    });

    it("isn't sent under one once the tab may not send", async () => {
      await seed(OLD_NAME, [record("b4", 4)]);

      sendStub.callsFake(async () => {
        SyncStream.stopReason = "protocol_version";

        return FORBIDDEN;
      });

      await OldDatabases.drain();

      sinon.assert.calledOnce(sendStub);
      assert.deepStrictEqual(Replica.takeSpare(), SPARE);
    });

    it("passes over a database whose batch is malformed under one", async () => {
      const errorStub = sinon.stub(console, "error");

      await seed(OLD_NAME, [record("b4", 4)], {});
      await seedOther();

      sendStub
        .onFirstCall()
        .rejects(new HologramRuntimeError("write failed: nope"));

      await OldDatabases.drain();
      await OldDatabases.drain();

      sinon.assert.calledOnce(errorStub);
      assert.deepStrictEqual(sent, ["b9"]);
      assert.deepStrictEqual(await queuedIds(), ["b4"]);
    });
  });

  // The browser moved to another session, as when two tabs that load at once each start one.
  describe("drain(), a 403 of the CSRF check", () => {
    const FORBIDDEN = {httpStatus: 403, refusal: "failed", status: "failed"};
    const RELOADING = {httpStatus: 403, refusal: "reloading", status: "failed"};
    const RESEND = {httpStatus: 403, refusal: "resend", status: "failed"};
    const SPARE = {id: "r-spare", token: "statement-spare"};

    // What each send carried: the batch's id, its number, the id of its pair and whether it may
    // recover.
    const sends = () =>
      sendStub.args.map(([batch, {replica}, {mayRecover}]) => [
        batch.id,
        batch.seq,
        replica.id,
        mayRecover,
      ]);

    // Answers the sends in order, and confirms the ones after them.
    const answerInOrder = (...answers) =>
      sendStub.callsFake(async () => answers.shift() ?? confirmed());

    beforeEach(async () => {
      Replica.keepFresh(SPARE);

      await holdOpen();
    });

    it("sends the batch again under its own pair, and keeps the spare one", async () => {
      await seed(OLD_NAME, [record("b4", 4)]);
      answerInOrder(RESEND);

      await OldDatabases.drain();

      assert.deepStrictEqual(sends(), [
        ["b4", 4, "r-old", true],
        ["b4", 4, "r-old", false],
      ]);

      assert.deepStrictEqual(await queuedIds(), []);
      assert.deepStrictEqual(Replica.takeSpare(), SPARE);
      sinon.assert.notCalled(delayStub);
    });

    it("sends the batch again under the spare pair with the same number", async () => {
      await seed(OLD_NAME, [record("b4", 4), record("b5", 5)], {});
      answerInOrder(RESEND);

      await OldDatabases.drain();

      assert.deepStrictEqual(sends(), [
        ["b4", 1, "r-spare", true],
        ["b4", 1, "r-spare", false],
        ["b5", 2, "r-spare", true],
      ]);

      assert.deepStrictEqual(await queuedIds(), []);
      sinon.assert.notCalled(delayStub);
    });

    it("recovers under the spare pair when it didn't under the batch's own", async () => {
      await seed(OLD_NAME, [record("b4", 4)]);
      answerInOrder(FORBIDDEN, RESEND);

      await OldDatabases.drain();

      assert.deepStrictEqual(sends(), [
        ["b4", 4, "r-old", true],
        ["b4", 1, "r-spare", true],
        ["b4", 1, "r-spare", false],
      ]);

      assert.deepStrictEqual(await queuedIds(), []);
    });

    it("sends the batch under the spare pair when its own is refused after the recovery", async () => {
      await seed(OLD_NAME, [record("b4", 4)]);
      answerInOrder(RESEND, FORBIDDEN);

      await OldDatabases.drain();

      assert.deepStrictEqual(sends(), [
        ["b4", 4, "r-old", true],
        ["b4", 4, "r-old", false],
        ["b4", 1, "r-spare", false],
      ]);

      assert.deepStrictEqual(await queuedIds(), []);
    });

    it("recovers once for a batch, then waits out the backoff", async () => {
      await seed(OLD_NAME, [record("b4", 4)]);

      sendStub.callsFake(async (_batch, _origin, {mayRecover}) =>
        mayRecover ? RESEND : FORBIDDEN,
      );

      await OldDatabases.drain();

      assert.deepStrictEqual(sends(), [
        ["b4", 4, "r-old", true],
        ["b4", 4, "r-old", false],
        ["b4", 1, "r-spare", false],
      ]);

      assert.deepStrictEqual(await queuedIds(), ["b4"]);
      sinon.assert.calledOnceWithExactly(delayStub, 1);
    });

    [
      ["its own pair", {"replica:u1": OLD_PAIR}],
      ["the spare pair", {}],
    ].forEach(([what, meta]) => {
      // The batch would be written in the new user's name.
      it(`ends the run when the user changed during the recovery under ${what}`, async () => {
        await seed(OLD_NAME, [record("b4", 4)], meta);
        await seedOther();

        sendStub.callsFake(async () => {
          LocalDatabase.actorKey = "u2";

          return RESEND;
        });

        await OldDatabases.drain();

        sinon.assert.calledOnce(sendStub);
        sinon.assert.notCalled(delayStub);
        assert.deepStrictEqual(await queuedIds(), ["b4"]);
      });

      it(`ends the run with no retry when the page reloads over a send under ${what}`, async () => {
        await seed(OLD_NAME, [record("b4", 4)], meta);
        await seedOther();
        sendStub.resolves(RELOADING);

        await OldDatabases.drain();

        sinon.assert.calledOnce(sendStub);
        sinon.assert.notCalled(delayStub);
        assert.deepStrictEqual(await queuedIds(), ["b4"]);
      });
    });

    it("ends the run when the tab may no longer send after the recovery", async () => {
      await seed(OLD_NAME, [record("b4", 4)]);

      sendStub.callsFake(async () => {
        SyncStream.stopReason = "protocol_version";

        return RESEND;
      });

      await OldDatabases.drain();

      sinon.assert.calledOnce(sendStub);
      assert.deepStrictEqual(Replica.takeSpare(), SPARE);
      assert.deepStrictEqual(await queuedIds(), ["b4"]);
    });
  });
});
