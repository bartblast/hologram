"use strict";

import {
  assert,
  defineRuntimeGlobals,
  registerWebApis,
  sinon,
  waitForEventLoop,
} from "./support/helpers.mjs";

import Batch from "../../assets/js/batch.mjs";
import Batches from "../../assets/js/batches.mjs";
import Client from "../../assets/js/client.mjs";
import Clock from "../../assets/js/clock.mjs";
import Durability from "../../assets/js/durability.mjs";
import LazyQueries from "../../assets/js/lazy_queries.mjs";
import LocalDatabase from "../../assets/js/local_database.mjs";
import Logger from "../../assets/js/logger.mjs";
import Model from "../../assets/js/model.mjs";
import OldDatabases from "../../assets/js/old_databases.mjs";
import Overlay from "../../assets/js/overlay.mjs";
import PageAnswers from "../../assets/js/page_answers.mjs";
import Replica from "../../assets/js/replica.mjs";
import Sse from "../../assets/js/sse.mjs";
import SyncStream from "../../assets/js/sync_stream.mjs";
import Tabs from "../../assets/js/tabs.mjs";
import Type from "../../assets/js/type.mjs";

// Without this the file passes only when something else in the run has installed sessionStorage
// first: a browser that cannot coordinate its tabs is told so through Logger, which writes there.
registerWebApis();

// The data layer's constants live on the runtime's global, `globalThis.Hologram.sync`, which the
// tests here set and restore.
defineRuntimeGlobals();

// Node's own BroadcastChannel, made to work under jsdom - it does not otherwise, and the reason is
// worth knowing before anyone treats this as decoration.
//
// Node builds the message event out of whatever `Event` is GLOBAL when its messaging internals
// first load, which under `jsdom-global` is jsdom's Event rather than its own - and its dispatch
// then refuses the very event it just built ("The 'event' argument must be an instance of Event.
// Received an instance of MessageEvent"). Taking the lock works, delivering a message does not.
//
// So Node's own Event is put back for exactly as long as it takes ONE MESSAGE to be delivered,
// which is the moment those internals build that class and keep it; afterwards jsdom's Event goes
// back and every later channel - in this file and in any other - delivers. A channel merely opened
// is not enough: the class is built when a message first arrives, so the warm-up has to complete a
// round trip. Node's Event is reached through an abort event, since nothing exports the class and
// jsdom has replaced the global.
//
// The alternative was a stand-in of our own, and this suite is about using the browser's real
// election and the browser's real channel correctly, so there is nothing a stand-in could say here.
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

// Files the answer of a page rendered at the point 50, which a held digest of digest-1 lets it keep.
const fileAnswer = () =>
  PageAnswers.file({
    syncAnswers: {a_query: []},
    syncLogSeq: null,
    syncPoint: "50",
    syncRebuildSeq: 0,
    syncTokensDigest: "digest-1",
  });

// The other tabs of the group are real: a Web Lock taken the way another tab would take it, and a
// BroadcastChannel of the same name. Nothing here stands in for the browser, because what this
// module claims is that it uses the browser's own election correctly.
describe("Tabs", () => {
  let groupCount = 0;
  let openChannels;
  let releases;

  // A group of its own per test. Locks and channels are named per process here exactly as they are
  // named per origin in a browser, so a lock one test leaves held would otherwise decide what the
  // next one sees.
  const nextGroup = () => `hologram.1.model-${++groupCount}.anonymous`;

  // Takes the group's lock the way another tab would, and answers what lets it go. Waits for the
  // grant, so a test that follows knows the lock is really taken rather than merely asked for.
  const holdLeaderLock = async (group) => {
    let granted;
    let release;

    const held = new Promise((resolve) => {
      release = resolve;
    });

    const isGranted = new Promise((resolve) => {
      granted = resolve;
    });

    navigator.locks.request(`${group}.leader`, () => {
      granted();

      return held;
    });

    await isGranted;
    releases.push(release);

    return release;
  };

  const isLockFree = (group) =>
    navigator.locks.request(
      `${group}.leader`,
      {ifAvailable: true},
      (lock) => lock !== null,
    );

  const sibling = (group) => {
    const channel = new BroadcastChannel(group);

    openChannels.push(channel);

    return channel;
  };

  const stubs = () => ({onLead: () => {}, onMessage: () => {}});

  // A group is only ever formed by a bundle with a data model, whose rules a tab hands on. What an
  // earlier file left there goes back afterwards.
  let originalSync;

  beforeEach(() => {
    openChannels = [];
    releases = [];

    originalSync = globalThis.Hologram.sync;

    globalThis.Hologram.sync = {
      model: {},
      policyDigest: "0123456789abcdef",
      protocolVersion: 1,
    };
  });

  afterEach(async () => {
    await Tabs.leave();

    Durability.noteStoredReplica({id: null});
    Durability.writeId = null;

    // A tab giving up a place notes it there (see SyncStream.giveUpPlace).
    LocalDatabase.reset();
    SyncStream.placeIsWhole = false;

    // A model a test's state or frame named, which an unrelated tab's frames would otherwise be
    // judged by (see Tabs.#isUnserving).
    SyncStream.servedDataModelDigest = null;

    globalThis.Hologram.sync = originalSync;

    releases.forEach((release) => release());
    openChannels.forEach((channel) => channel.close());

    sinon.restore();
  });

  // What a tab does when the store it was sharing is gone: the group is over, and every tab goes
  // back to being a replica of its own.
  describe("dissolve()", () => {
    let disowning, reconnecting, wasStarted;

    beforeEach(() => {
      disowning = sinon.stub(Batches, "disown");
      reconnecting = sinon.stub(Sse, "reconnect");

      wasStarted = Sse.isStarted;
      Sse.isStarted = true;

      Replica.offer({id: "r-fresh", token: "statement-fresh"});
    });

    afterEach(() => {
      Sse.isStarted = wasStarted;
      Replica.reset();
    });

    it("leaves the group", async () => {
      const group = nextGroup();

      await Tabs.join(group, stubs());

      await Tabs.dissolve();

      assert.isNull(Tabs.name);
      assert.isTrue(await isLockFree(group));
    });

    // Those batches were numbered under the identity this tab is holding, and it is the only tab
    // that can still send them.
    it("keeps the identity and the queue in the tab that was leading", async () => {
      await Tabs.join(nextGroup(), stubs());

      Replica.adopt({id: "r-group", token: "statement-group"});

      Tabs.dissolve();

      assert.equal(Replica.id, "r-group");
      assert.isFalse(disowning.called);
      assert.isFalse(reconnecting.called);
    });

    // The page's own pair won't do: a browser can serve one cached page to two tabs.
    it("asks for an identity and lets the batches go in a tab that was following", async () => {
      const group = nextGroup();

      await holdLeaderLock(group);
      await Tabs.join(group, stubs());

      Replica.adopt({id: "r-group", token: "statement-group"});

      Tabs.dissolve();

      assert.isTrue(Replica.awaitingOwn);
      assert.isTrue(disowning.calledOnce);
    });

    // Asked before the reconnect, whose handshake is what carries the request.
    it("asks for the identity ahead of the stream it opens", async () => {
      const asking = sinon.spy(Replica, "requestOwn");
      const group = nextGroup();

      await holdLeaderLock(group);
      await Tabs.join(group, stubs());

      Tabs.dissolve();

      assert.isTrue(asking.calledBefore(reconnecting));
    });

    it("asks for no identity in the tab that was leading", async () => {
      await Tabs.join(nextGroup(), stubs());

      Tabs.dissolve();

      assert.isFalse(Replica.awaitingOwn);
    });

    // The frames it was being handed stop here, so it needs a stream the server serves sync on.
    it("opens a stream of its own in a tab that was following", async () => {
      const group = nextGroup();

      await holdLeaderLock(group);
      await Tabs.join(group, stubs());

      Tabs.dissolve();

      assert.isTrue(reconnecting.calledOnce);
    });

    // The stream its page opens after the mount is its own already, and one opened before it would
    // carry none of the page's subscriptions.
    it("opens no stream in a tab that was following and has not started one", async () => {
      const group = nextGroup();

      await holdLeaderLock(group);
      await Tabs.join(group, stubs());

      Sse.isStarted = false;

      Tabs.dissolve();

      assert.isFalse(reconnecting.called);
      assert.isTrue(disowning.calledOnce);
    });

    // It holds the lock, so it sends the queue - but its stream is still a follower's, which the
    // server serves no sync on.
    it("keeps the queue and opens a stream of its own in a tab handed a lead it has not taken", async () => {
      const group = nextGroup();
      const release = await holdLeaderLock(group);

      await Tabs.join(group, stubs());

      release();
      await waitForEventLoop();

      assert.isTrue(Tabs.leader);

      Replica.adopt({id: "r-group", token: "statement-group"});

      Tabs.dissolve();

      assert.equal(Replica.id, "r-group");
      assert.isFalse(disowning.called);
      assert.isTrue(reconnecting.calledOnce);
    });

    // What it held is dropped as it leaves, and a tab reading the store again - not ready either -
    // was doing so because its place was in doubt.
    it("greets the server from nowhere in a tab that is not ready", async () => {
      const group = nextGroup();

      await holdLeaderLock(group);
      await Tabs.join(group, stubs());

      SyncStream.syncCursor = "place-1";

      try {
        Tabs.dissolve();

        assert.isNull(SyncStream.syncCursor);
      } finally {
        SyncStream.syncCursor = null;
      }
    });

    // The server handed the place out for a whole pot, so the count the client counts for itself
    // once the fill starts is ahead of a saved one.
    it("skips a saved count not held after a tab that is not ready gives up its place", async () => {
      const group = nextGroup();

      await holdLeaderLock(group);
      await Tabs.join(group, stubs());

      SyncStream.syncCursor = "place-1";
      SyncStream.placeIsWhole = true;

      try {
        Tabs.dissolve();
      } finally {
        SyncStream.syncCursor = null;
      }

      LocalDatabase.restoreCountEntries([["a/count/", 42, ["MyApp.Task"]]]);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {});
    });

    it("keeps the place of a tab that is ready", async () => {
      const group = nextGroup();

      await holdLeaderLock(group);
      await Tabs.join(group, stubs());

      Tabs.ready();

      SyncStream.syncCursor = "place-1";

      try {
        Tabs.dissolve();

        assert.equal(SyncStream.syncCursor, "place-1");
      } finally {
        SyncStream.syncCursor = null;
      }
    });

    // Asking for the lock speaks for nobody yet, so what the group handed it goes back.
    it("lets the batches go in a tab that was still asking for the lock", async () => {
      sinon.stub(navigator.locks, "request").resolves();

      Tabs.join(nextGroup(), stubs());

      Tabs.dissolve();

      assert.isTrue(disowning.calledOnce);
    });

    // Nobody else will send what it holds now.
    it("wakes the sender", async () => {
      const flushing = sinon.stub(Batches, "flush");
      const group = nextGroup();

      await holdLeaderLock(group);
      await Tabs.join(group, stubs());

      Tabs.dissolve();

      assert.isTrue(flushing.calledOnce);
      assert.isTrue(flushing.calledAfter(disowning));
    });

    it("does nothing outside a group", async () => {
      const flushing = sinon.stub(Batches, "flush");

      await Tabs.dissolve();

      assert.isFalse(disowning.called);
      assert.isFalse(reconnecting.called);
      assert.isFalse(flushing.called);
    });
  });

  // A tab that can no longer read the store it leads the group of.
  describe("stepDown()", () => {
    let disowning, reconnecting, rendering, wasStarted;

    beforeEach(() => {
      disowning = sinon.stub(Batches, "disown");
      reconnecting = sinon.stub(Sse, "reconnect");
      rendering = sinon.stub(SyncStream, "scheduleRender");

      wasStarted = Sse.isStarted;
      Sse.isStarted = true;

      Replica.offer({id: "r-fresh", token: "statement-fresh"});
    });

    afterEach(() => {
      Sse.isStarted = wasStarted;
      Replica.reset();
    });

    // A tab leads its group's sends only once it's ready.
    const lead = async (group = nextGroup()) => {
      await Tabs.join(group, stubs());

      Tabs.ready();
    };

    it("leaves the group and lets its lock go", async () => {
      const group = nextGroup();

      await lead(group);
      await Tabs.stepDown();

      assert.isNull(Tabs.name);
      assert.isTrue(await isLockFree(group));
    });

    // The next leader sends under the group's identity, and sends the stored batches.
    it("leaves the identity and the queue to the next leader", async () => {
      await lead();

      Replica.adopt({id: "r-group", token: "statement-group"});

      Tabs.stepDown();

      assert.isTrue(Replica.awaitingOwn);
      assert.isTrue(disowning.calledOnce);
    });

    it("opens a stream of its own", async () => {
      const asking = sinon.spy(Replica, "requestOwn");

      await lead();

      Tabs.stepDown();

      assert.isTrue(reconnecting.calledOnce);
      assert.isTrue(asking.calledBefore(reconnecting));
    });

    it("opens no stream in a tab that has not started one", async () => {
      await lead();

      Sse.isStarted = false;

      Tabs.stepDown();

      assert.isFalse(reconnecting.called);
    });

    it("keeps its place, for the stream it opens to start from", async () => {
      await lead();

      SyncStream.syncCursor = "place-1";

      try {
        Tabs.stepDown();

        assert.equal(SyncStream.syncCursor, "place-1");
      } finally {
        SyncStream.syncCursor = null;
      }
    });

    it("renders without the batches it let go of", async () => {
      await lead();

      Tabs.stepDown();

      assert.isTrue(rendering.calledOnce);
      assert.isTrue(rendering.calledAfter(disowning));
    });

    // The store is still true for the other tabs.
    it("tells nobody", async () => {
      await lead();

      const posting = sinon.spy(BroadcastChannel.prototype, "postMessage");

      await Tabs.stepDown();

      assert.isFalse(posting.called);
    });
  });

  describe("someoneWaitsToLead()", () => {
    const waitForLead = async (group) => {
      navigator.locks.request(`${group}.leader`, () => {});

      await waitForEventLoop();
    };

    it("is true while another tab waits for the group's lock", async () => {
      const group = nextGroup();

      await Tabs.join(group, stubs());
      await waitForLead(group);

      assert.isTrue(await Tabs.someoneWaitsToLead());
    });

    it("is false with no tab waiting", async () => {
      await Tabs.join(nextGroup(), stubs());

      assert.isFalse(await Tabs.someoneWaitsToLead());
    });

    it("is false while a tab waits for another group's lock", async () => {
      const other = nextGroup();

      await holdLeaderLock(other);
      await waitForLead(other);

      await Tabs.join(nextGroup(), stubs());

      assert.isFalse(await Tabs.someoneWaitsToLead());
    });

    it("is false outside a group", async () => {
      assert.isFalse(await Tabs.someoneWaitsToLead());
    });

    it("is false when the browser can't say", async () => {
      const group = nextGroup();

      await Tabs.join(group, stubs());
      await waitForLead(group);

      sinon.stub(navigator.locks, "query").rejects(new Error("query"));

      assert.isFalse(await Tabs.someoneWaitsToLead());
    });

    it("is false in a browser that can't be asked", async () => {
      const group = nextGroup();

      await Tabs.join(group, stubs());
      await waitForLead(group);

      sinon.stub(navigator.locks, "query").value(undefined);

      assert.isFalse(await Tabs.someoneWaitsToLead());
    });
  });

  // A tab whose own write failed.
  describe("storeLost()", () => {
    const heardBy = (channel) =>
      new Promise((resolve) => {
        channel.onmessage = (event) => resolve(event.data);
      });

    beforeEach(() => {
      sinon.stub(Batches, "flush");
      sinon.stub(Batches, "disown");
      sinon.stub(Sse, "reconnect");
    });

    it("tells the group and leaves it", async () => {
      const group = nextGroup();

      await Tabs.join(group, stubs());

      const listener = sibling(group);
      const heard = heardBy(listener);

      await Tabs.storeLost();

      assert.deepStrictEqual(await heard, {kind: "storage_failed"});
      assert.isNull(Tabs.name);
    });

    // Leaving drops the messages waiting behind a store write, and this one has to arrive.
    it("tells the group ahead of a message waiting on a store write", async () => {
      const group = nextGroup();

      await Tabs.join(group, stubs());

      Tabs.post({kind: "frame"}, new Promise(() => {}));

      const listener = sibling(group);
      const heard = heardBy(listener);

      Tabs.storeLost();

      assert.deepStrictEqual(await heard, {kind: "storage_failed"});
    });

    // It writes neither rows nor a place, so they stay true for the tabs that go on using them.
    it("tells nobody when it was following", async () => {
      const group = nextGroup();

      await holdLeaderLock(group);
      await Tabs.join(group, stubs());

      const posting = sinon.spy(BroadcastChannel.prototype, "postMessage");

      await Tabs.storeLost();

      assert.isFalse(posting.called);
      assert.isNull(Tabs.name);
    });

    it("lets a later tab lead after the tab that led has failed", async () => {
      const group = nextGroup();

      await Tabs.join(group, stubs());
      await Tabs.storeLost();

      assert.isTrue(await isLockFree(group));
    });

    // Handed the lead later, it would send under the group's identity with a count of its own.
    it("never takes the lead after failing as a follower", async () => {
      const group = nextGroup();
      const led = sinon.spy();
      const release = await holdLeaderLock(group);

      await Tabs.join(group, {onLead: led, onMessage: () => {}});
      await Tabs.storeLost();

      release();
      await waitForEventLoop();

      assert.isFalse(led.called);
      assert.isTrue(await isLockFree(group));
    });

    // Kept, every tab opened later would follow a leader that doesn't exist.
    it("lets the lock go when the store fails while the tab takes the lead", async () => {
      const group = nextGroup();
      const release = await holdLeaderLock(group);

      await Tabs.join(group, {
        onLead: () => Tabs.storeLost(),
        onMessage: () => {},
      });

      Tabs.ready();

      release();
      await waitForEventLoop();

      assert.isNull(Tabs.name);
      assert.isTrue(await isLockFree(group));
    });

    // It hasn't taken the lead, so its stream is still the one a follower greeted the server with.
    it("opens a stream of its own when a held message loses the store before a handed lead is taken", async () => {
      const group = nextGroup();
      const led = sinon.spy();
      const release = await holdLeaderLock(group);
      const wasStarted = Sse.isStarted;

      await Tabs.join(group, {
        onLead: led,
        onMessage: () => Tabs.storeLost(),
      });

      sibling(group).postMessage({answer: {}, kind: "answered", seq: 1});
      await waitForEventLoop();

      release();
      await waitForEventLoop();

      Sse.isStarted = true;

      try {
        Tabs.ready();
      } finally {
        Sse.isStarted = wasStarted;
      }

      sinon.assert.calledOnce(Sse.reconnect);
      assert.isFalse(led.called);
      assert.isNull(Tabs.name);
    });

    it("leaves even when the channel can't take the message", async () => {
      await Tabs.join(nextGroup(), stubs());

      sinon
        .stub(BroadcastChannel.prototype, "postMessage")
        .throws(new DOMException("closed", "InvalidStateError"));

      await Tabs.storeLost();

      assert.isNull(Tabs.name);
    });

    // The tab that failed let the lock go, and this one was granted it before the message came. It
    // holds the group's identity as a leader would, but has no store to record a number in.
    describe("a tab handed the lead just before it hears of the failure", () => {
      const closeBatch = () => {
        Batches.open("todos");
        Batches.current().append({
          entity_id: "t1",
          entity_type: "MyApp.Todo",
          op: "delete",
          stamp: 1,
        });

        return Batches.close();
      };

      const handedTheLead = async ({ready}) => {
        const group = nextGroup();
        const release = await holdLeaderLock(group);

        await Tabs.join(group, {onLead: () => {}, onMessage: () => {}});

        if (ready) {
          Tabs.ready();
        }

        Replica.adopt({id: "r-group", token: "statement-group"});
        Durability.noteStoredReplica(Replica.current());

        release();
        await waitForEventLoop();
      };

      beforeEach(() => {
        Durability.hadStore = true;
        Batches.reset();
      });

      afterEach(() => {
        Batches.reset();
        Durability.hadStore = false;
        Replica.reset();
      });

      for (const ready of [true, false]) {
        it(`numbers nothing under the group's identity (${ready ? "ready" : "starting"})`, async () => {
          await handedTheLead({ready});

          assert.isTrue(Tabs.leader);

          await Tabs.dissolve();

          assert.isNull(closeBatch().seq);
        });
      }

      // The group's state can name a pair the tab's own read of the store didn't find.
      it("numbers nothing under a pair the store isn't known to hold", async () => {
        await handedTheLead({ready: false});

        Replica.adopt({id: "r-newer", token: "statement-newer"});

        await Tabs.dissolve();

        assert.isNull(closeBatch().seq);
      });
    });

    it("says nothing outside a group", async () => {
      const posting = sinon.spy(BroadcastChannel.prototype, "postMessage");

      await Tabs.storeLost();

      assert.isFalse(posting.called);
    });
  });

  // What a tab does the moment the group becomes its to lead, with nothing handed over by the tab
  // that was leading - which may have closed without warning.
  describe("taking the lead", () => {
    let clearing, flushing, reconnecting, repairing, wasStarted;

    // Takes the group's lock, hands this tab the follower's place in the queue behind it, and
    // answers what makes the tab lead. Waits for the lead to be taken, so what follows is settled.
    // The tab is ready first, as one that has been open a while is.
    const succeed = async (group) => {
      const release = await holdLeaderLock(group);

      await Tabs.join(group, {});

      Tabs.ready();

      release();

      await waitForEventLoop();
    };

    // The same, for a tab still starting up when the lead is handed to it: granted, and not ready.
    const handOverWhileStarting = async (group, handlers = {}) => {
      const release = await holdLeaderLock(group);

      await Tabs.join(group, handlers);

      release();

      await waitForEventLoop();
    };

    beforeEach(() => {
      // Reading the rows back for the repair asks the model which relationships are to-many, so a
      // suite with no model cannot build the argument at all.
      globalThis.Hologram.sync = {
        model: {
          "MyApp.Task": {
            attributes: {id: "id", title: "string"},
            enumValues: {},
            relationships: {},
            serverOnly: [],
          },
        },
      };

      Model.reset();

      clearing = sinon.stub(Durability, "clear");
      flushing = sinon.stub(Batches, "flush");
      reconnecting = sinon.stub(Sse, "reconnect");
      repairing = sinon.stub(Durability, "repair").resolves();

      sinon.stub(Tabs, "postState");

      wasStarted = Sse.isStarted;
      Sse.isStarted = true;
    });

    afterEach(() => {
      Sse.isStarted = wasStarted;

      delete globalThis.Hologram.sync;

      LocalDatabase.reset();
      Model.reset();
      Replica.reset();

      SyncStream.syncCursor = null;
    });

    it("opens a stream of its own and starts sending", async () => {
      SyncStream.syncCursor = "place-1";

      await succeed(nextGroup());

      assert.isTrue(Tabs.leader);
      assert.isTrue(reconnecting.calledOnce);
      assert.isTrue(flushing.calledOnce);
      assert.isTrue(Tabs.postState.calledOnce);
    });

    it("wakes the sender of the old databases", async () => {
      let storePair;

      const storing = new Promise((started) => {
        sinon.stub(Durability, "persistReplica").callsFake(() => {
          started();

          return new Promise((resolve) => {
            storePair = resolve;
          });
        });
      });

      const sends = [];

      const draining = sinon
        .stub(OldDatabases, "drain")
        .callsFake(() => sends.push(Tabs.sends()));

      await succeed(nextGroup());
      await storing;

      sinon.assert.notCalled(draining);

      storePair(true);
      await waitForEventLoop();

      sinon.assert.calledOnceWithExactly(draining);
      assert.deepStrictEqual(sends, [true]);
    });

    // The tab that was leading can have written something down and closed before telling the group,
    // and carrying on would leave the store naming a place this tab does not hold the rows for.
    it("brings the store to what it holds, when it has a place", async () => {
      LocalDatabase.putRow("MyApp.Task", {id: "t1", title: "from the stream"});

      SyncStream.syncCursor = "place-1";

      await succeed(nextGroup());

      assert.isTrue(repairing.calledOnce);

      assert.deepStrictEqual(repairing.firstCall.args[1], "place-1");

      assert.deepStrictEqual(
        repairing.firstCall.args[0].map((record) => record.id),
        ["t1"],
      );

      assert.isFalse(clearing.called);
    });

    // What sends a follower that holds other rows at the same place back to the store.
    it("names the write its repair made in the state it posts", async () => {
      const posting = sinon.stub(Tabs, "post");

      Tabs.postState.restore();

      repairing.callsFake(async () => {
        Durability.writeId = "write-2";

        return false;
      });

      Durability.writeId = "write-1";
      SyncStream.syncCursor = "place-1";

      await succeed(nextGroup());

      const states = posting.args
        .map(([message]) => message)
        .filter((message) => message.kind === "state");

      assert.deepStrictEqual(
        states.map(({cursor, writeId}) => ({cursor, writeId})),
        [{cursor: "place-1", writeId: "write-2"}],
      );
    });

    // The store goes, because it is dated by a place this tab does not have - but what is on the
    // screens does not. Every tab of the group keeps showing what it showed until the fill this
    // asks for says which of those rows are still this browser's.
    it("keeps its rows for the fill to confirm, when it has no place", async () => {
      LocalDatabase.putRow("MyApp.Task", {id: "t1", title: "from the stream"});

      sinon.stub(Tabs, "post");

      await succeed(nextGroup());

      assert.deepStrictEqual(LocalDatabase.baseRow("MyApp.Task", "t1"), {
        id: "t1",
        title: "from the stream",
      });

      assert.deepStrictEqual(LocalDatabase.carriedEntries(), [
        ["MyApp.Task", "t1"],
      ]);
    });

    it("starts over when it has no place to resume from", async () => {
      LocalDatabase.putRow("MyApp.Task", {id: "t1", title: "from the stream"});

      const posting = sinon.stub(Tabs, "post");

      await succeed(nextGroup());

      assert.isTrue(clearing.calledOnce);
      assert.isFalse(repairing.called);

      assert.deepStrictEqual(posting.firstCall.args[0], {
        event: "sync_resync",
        frame: {reason: "no place to resume from"},
        kind: "frame",
        lazyTypes: [],
        syncedTypes: undefined,
      });
    });

    // Pins the check alone: a page always starts its stream in the same run as the restore, so a
    // tab holding a place has one by the time its lead is settled.
    it("opens no stream of its own when the page has not started one", async () => {
      SyncStream.syncCursor = "place-1";
      Sse.isStarted = false;

      await succeed(nextGroup());

      assert.isFalse(reconnecting.called);
      assert.isTrue(flushing.calledOnce);
      assert.isTrue(Tabs.postState.calledOnce);
    });

    // A tab that followed wrote no identity down, and a reload after a lost answer would send the
    // stored batch again under a new pair.
    it("writes down the identity it sends under before it sends", async () => {
      let persisted;

      const persisting = sinon
        .stub(Durability, "persistReplica")
        .returns(new Promise((resolve) => (persisted = resolve)));

      Replica.offer({id: "r-1", token: "statement-1"});
      SyncStream.syncCursor = "place-1";

      await succeed(nextGroup());

      sinon.assert.calledOnceWithExactly(persisting, {
        id: "r-1",
        token: "statement-1",
      });

      assert.isFalse(flushing.called);

      persisted();
      await waitForEventLoop();

      assert.isTrue(flushing.calledOnce);
    });

    // What it says waits for that write (see postState).
    it("starts writing down the identity before it says what it holds", async () => {
      const persisting = sinon.stub(Durability, "persistReplica").resolves();

      SyncStream.syncCursor = "place-1";

      await succeed(nextGroup());

      sinon.assert.callOrder(persisting, Tabs.postState);
      sinon.assert.calledOnce(persisting);
    });

    it("writes down the identity when it starts over", async () => {
      const persisting = sinon.stub(Durability, "persistReplica").resolves();

      sinon.stub(Tabs, "post");

      Replica.offer({id: "r-1", token: "statement-1"});

      await succeed(nextGroup());

      // After the clear, which leaves the identity where it is: the two land in the order made.
      sinon.assert.callOrder(clearing, persisting);

      sinon.assert.calledOnceWithExactly(persisting, {
        id: "r-1",
        token: "statement-1",
      });

      assert.isTrue(flushing.calledOnce);
    });

    // A batch another tab files, an action and the stream opening all flush too.
    it("sends nothing from anywhere until the identity is written down", async () => {
      let persisted;

      sinon
        .stub(Durability, "persistReplica")
        .returns(new Promise((resolve) => (persisted = resolve)));

      SyncStream.syncCursor = "place-1";

      await succeed(nextGroup());

      assert.isFalse(Tabs.sends());

      persisted();
      await waitForEventLoop();

      assert.isTrue(Tabs.sends());
    });

    it("leaves the lead of a later visit to settle", async () => {
      const persisted = [];

      sinon
        .stub(Durability, "persistReplica")
        .callsFake(() => new Promise((resolve) => persisted.push(resolve)));

      SyncStream.syncCursor = "place-1";

      await succeed(nextGroup());
      await Tabs.leave();
      await succeed(nextGroup());

      persisted[0]();
      await waitForEventLoop();

      assert.isFalse(Tabs.sends());
    });

    // A lead still writing its identity down when the tab left belongs to the visit that ended.
    it("sends once ready in a group it joins after leaving a lead it had not settled", async () => {
      sinon.stub(Durability, "persistReplica").returns(new Promise(() => {}));

      SyncStream.syncCursor = "place-1";

      await succeed(nextGroup());

      assert.isFalse(Tabs.sends());

      await Tabs.leave();
      await Tabs.join(nextGroup(), {onLead: () => {}, onMessage: () => {}});

      Tabs.ready();

      assert.isTrue(Tabs.sends());
    });

    // Its restore flushes right after ready(), and a batch it held is replayed in it: both before
    // the lead has written anything down.
    it("sends nothing until the identity is written down, when handed the lead while starting", async () => {
      let persisted;

      sinon
        .stub(Durability, "persistReplica")
        .returns(new Promise((resolve) => (persisted = resolve)));

      await handOverWhileStarting(nextGroup());

      SyncStream.syncCursor = "place-1";

      Tabs.ready();

      assert.isFalse(Tabs.sends());

      await waitForEventLoop();

      assert.isFalse(Tabs.sends());

      persisted();
      await waitForEventLoop();

      assert.isTrue(Tabs.sends());
    });

    // It would be greeted with no sync until then: its page's place is not one it can vouch for
    // yet.
    it("is served no sync until it takes the lead it was handed while starting", async () => {
      await handOverWhileStarting(nextGroup(), {onLead: () => {}});

      assert.isTrue(Tabs.takingLead);

      Tabs.ready();

      assert.isFalse(Tabs.takingLead);
    });

    // Until its restore a starting tab holds no place, and taking the lead without one is asking for
    // everything again over a store that has one.
    it("waits until it is ready to take the lead it was handed while starting", async () => {
      const led = sinon.spy();

      await handOverWhileStarting(nextGroup(), {onLead: led});

      assert.isTrue(Tabs.leader);
      assert.isFalse(led.called);

      Tabs.ready();

      assert.isTrue(led.calledOnce);
    });

    // A tab that followed the session to another user reads that user's store again, and the lead
    // of their group can come to it meanwhile.
    it("waits until it is ready to take the lead it was handed while moving", async () => {
      const led = sinon.spy();
      const to = nextGroup();

      await Tabs.join(nextGroup(), {onLead: led, onMessage: () => {}});
      Tabs.ready();
      led.resetHistory();

      const release = await holdLeaderLock(to);
      const visit = await Tabs.move(to);

      assert.isFalse(Tabs.leader);

      release();
      await waitForEventLoop();

      assert.isTrue(Tabs.isVisit(visit));
      assert.isTrue(Tabs.leader);
      assert.isTrue(Tabs.takingLead);
      assert.isFalse(Tabs.sends());
      assert.isFalse(led.called);

      Tabs.ready();

      assert.isTrue(led.calledOnce);
      assert.isFalse(Tabs.takingLead);
    });

    it("takes the lead from the place its restore handed it", async () => {
      await handOverWhileStarting(nextGroup());

      // What the restore does, from the place the store held.
      SyncStream.syncCursor = "place-1";

      Tabs.ready();
      await waitForEventLoop();

      assert.isTrue(repairing.calledOnce);
      assert.equal(repairing.firstCall.args[1], "place-1");
      assert.isFalse(clearing.called);
    });

    // The tab that was leading cleared the store to start over and closed before saying so, so the
    // place this tab holds is older than that start-over.
    it("starts over when the store it would repair holds no place", async () => {
      const posting = sinon.stub(Tabs, "post");

      let stated;

      Tabs.postState.callsFake(() => (stated = SyncStream.syncCursor));

      repairing.resolves("place");
      SyncStream.syncCursor = "place-1";

      await succeed(nextGroup());

      // What the group is told names no place: the tabs that drop theirs on the resync would
      // otherwise take this one back.
      assert.isNull(stated);
      assert.isNull(SyncStream.syncCursor);
      assert.isTrue(clearing.calledOnce);
      assert.isTrue(reconnecting.calledOnce);

      sinon.assert.calledWith(posting, {
        event: "sync_resync",
        frame: {reason: "no place to resume from"},
        kind: "frame",
        lazyTypes: [],
        syncedTypes: undefined,
      });
    });

    // The server handed the place out for a whole pot, so the count the client counts for itself
    // once the fill starts is ahead of a saved one.
    it("skips a saved count not held after starting over from a store that holds no place", async () => {
      sinon.stub(Tabs, "post");

      repairing.resolves("place");
      SyncStream.syncCursor = "place-1";
      SyncStream.placeIsWhole = true;

      await succeed(nextGroup());

      LocalDatabase.restoreCountEntries([["a/count/", 42, ["MyApp.Task"]]]);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {});
    });

    it("files a saved count after starting over with no place", async () => {
      sinon.stub(Tabs, "post");

      await succeed(nextGroup());

      LocalDatabase.restoreCountEntries([["a/count/", 42, ["MyApp.Task"]]]);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 42});
    });

    // A place over other lazy types is no whole pot for this bundle: a type it syncs whole can be
    // partial under it.
    it("starts over and files a saved count when the store says other lazy types", async () => {
      sinon.stub(Tabs, "post");

      repairing.resolves("lazyTypes");
      SyncStream.syncCursor = "place-1";
      SyncStream.placeIsWhole = true;

      await succeed(nextGroup());

      LocalDatabase.restoreCountEntries([["a/count/", 42, ["MyApp.Task"]]]);

      assert.isNull(SyncStream.syncCursor);
      assert.isTrue(clearing.calledOnce);
      assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 42});
    });

    it("drops the answers of a page its place has reached, when the store says other lazy types", async () => {
      sinon.stub(Tabs, "post");

      LocalDatabase.adoptSyncTokensDigest("digest-1");
      SyncStream.syncCursor = null;
      fileAnswer();
      repairing.resolves("lazyTypes");
      SyncStream.syncCursor = "50.0.0.0.0.0.0";
      SyncStream.placeIsWhole = true;

      await succeed(nextGroup());

      assert.isNull(SyncStream.syncCursor);
      assert.isNull(LocalDatabase.queryState("a_query"));
    });

    // The page's stream greeted with no sync while this checked, so it is replaced.
    it("starts over on the stream the page started while it checked", async () => {
      let repaired;

      repairing.returns(new Promise((resolve) => (repaired = resolve)));
      Sse.isStarted = false;

      await handOverWhileStarting(nextGroup());

      SyncStream.syncCursor = "place-1";
      Tabs.ready();

      // What the page does right after the restore.
      Sse.isStarted = true;

      repaired("place");
      await waitForEventLoop();

      assert.isTrue(clearing.calledOnce);
      assert.isTrue(reconnecting.calledOnce);
    });

    // A stream the page opens while the lead is being settled is not served sync - a frame stored
    // then would land on a store about to be cleared - so it is replaced once that is settled.
    it("replaces the stream the page started while it decided", async () => {
      let repaired;

      repairing.returns(new Promise((resolve) => (repaired = resolve)));
      Sse.isStarted = false;

      await handOverWhileStarting(nextGroup());

      SyncStream.syncCursor = "place-1";
      Tabs.ready();

      assert.isTrue(Tabs.takingLead);

      // What the page does right after the restore.
      Sse.isStarted = true;

      repaired(false);
      await waitForEventLoop();

      assert.isFalse(Tabs.takingLead);
      assert.isTrue(reconnecting.calledOnce);
      assert.isTrue(flushing.calledOnce);
    });

    it("does not start over for a group it left while the store answered", async () => {
      const posting = sinon.stub(Tabs, "post");

      let repaired;

      repairing.returns(new Promise((resolve) => (repaired = resolve)));
      SyncStream.syncCursor = "place-1";

      await succeed(nextGroup());

      Tabs.leave();

      repaired("place");
      await waitForEventLoop();

      assert.equal(SyncStream.syncCursor, "place-1");
      assert.isFalse(clearing.called);
      assert.isFalse(reconnecting.called);
      assert.isFalse(Tabs.postState.called);
      assert.isFalse(posting.called);
    });

    // The tab holds the next group's pair, or none, and the slot it would write is this group's.
    it("writes no identity down for a group it left while the store answered", async () => {
      const persisting = sinon.stub(Durability, "persistReplica").resolves();

      let repaired;

      repairing.returns(new Promise((resolve) => (repaired = resolve)));
      SyncStream.syncCursor = "place-1";

      await succeed(nextGroup());

      Tabs.leave();

      repaired(false);
      await waitForEventLoop();

      assert.isFalse(persisting.called);
    });

    // The lead that would have replaced its follower's stream stops when it finds the group gone.
    it("opens a stream of its own when the group ends while the store answers", async () => {
      let repaired;

      repairing.returns(new Promise((resolve) => (repaired = resolve)));
      SyncStream.syncCursor = "place-1";

      await succeed(nextGroup());

      assert.isTrue(Tabs.takingLead);

      Tabs.dissolve();

      assert.isTrue(reconnecting.calledOnce);

      repaired(false);
      await waitForEventLoop();

      assert.isTrue(reconnecting.calledOnce);
    });

    it("leaves the next group's lead being taken when an older one answers", async () => {
      const answers = [];

      repairing.callsFake(
        () => new Promise((resolve) => answers.push(resolve)),
      );

      SyncStream.syncCursor = "place-1";

      await succeed(nextGroup());

      Tabs.leave();

      await succeed(nextGroup());

      assert.isTrue(Tabs.takingLead);

      answers[0](false);
      await waitForEventLoop();

      assert.isTrue(Tabs.takingLead);

      answers[1](false);
      await waitForEventLoop();

      assert.isFalse(Tabs.takingLead);
    });

    it("settles its lead even when the check fails", async () => {
      const persisting = sinon.stub(Durability, "persistReplica").resolves();

      repairing.rejects(new Error("refused"));
      SyncStream.syncCursor = "place-1";

      // The lead's rejection goes nowhere: the lock's callback lets it drop.
      await succeed(nextGroup());

      assert.isFalse(Tabs.takingLead);

      // Sending again, under an identity written down.
      assert.isTrue(persisting.calledOnce);
      assert.isTrue(Tabs.sends());
      assert.isTrue(flushing.calledOnce);
    });

    it("asks for everything when its restore left it no place", async () => {
      const posting = sinon.stub(Tabs, "post");

      Sse.isStarted = false;

      await handOverWhileStarting(nextGroup());

      assert.isFalse(clearing.called);

      Tabs.ready();
      await waitForEventLoop();

      assert.isTrue(clearing.calledOnce);
      assert.isFalse(repairing.called);
      assert.isFalse(reconnecting.called);

      sinon.assert.calledWith(posting, {
        event: "sync_resync",
        frame: {reason: "no place to resume from"},
        kind: "frame",
        lazyTypes: [],
        syncedTypes: undefined,
      });
    });

    it("takes no lead it was handed once it has left the group", async () => {
      const led = sinon.spy();

      await handOverWhileStarting(nextGroup(), {onLead: led});

      await Tabs.leave();

      Tabs.ready();

      assert.isFalse(led.called);
    });

    // The tab that led posted them, and they reached this tab after the lead did. Taken, a frame
    // would move the place this tab greets the server from past what the store holds.
    describe("what the tab before it still says", () => {
      const deltas = {
        event: "sync_deltas",
        frame: {applied_seq: 0, cursor: "place-2", deltas: []},
        kind: "frame",
      };

      const resync = {
        event: "sync_resync",
        frame: {reason: "identity"},
        kind: "frame",
      };

      const state = {
        completeness: {all: true, types: []},
        cursor: "place-2",
        kind: "state",
      };

      const answered = {answer: "ok", kind: "answered", seq: 3};
      const barrier = {kind: "barrier"};

      // Says the messages from another tab, with a message nothing acts on after them as the
      // barrier.
      const say = (group, messages) => {
        const other = sibling(group);

        for (const message of [...messages, barrier]) {
          other.postMessage(message);
        }
      };

      // What this tab acts on, and a promise that the barrier say() posts last is in - so whatever
      // it took of the rest it has taken by then.
      const hearing = (receive = () => {}) => {
        const seen = [];

        let arrived;

        const hasHeard = new Promise((resolve) => {
          arrived = resolve;
        });

        const onMessage = (message) => {
          seen.push(message);

          if (message.kind === "barrier") {
            arrived();
          } else {
            receive(message);
          }
        };

        return {hasHeard, onMessage, seen};
      };

      const leadReady = async (group, handlers) => {
        const release = await holdLeaderLock(group);

        await Tabs.join(group, handlers);

        Tabs.ready();

        release();
        await waitForEventLoop();

        assert.isTrue(Tabs.leader);
      };

      it("passes over a frame and the group's state once it has taken the lead", async () => {
        SyncStream.syncCursor = "place-1";

        const group = nextGroup();
        const heard = hearing();

        await leadReady(group, heard);

        say(group, [deltas, state, answered]);
        await heard.hasHeard;

        assert.deepStrictEqual(heard.seen, [answered, barrier]);
      });

      it("passes them over as the first tab of the group", async () => {
        const group = nextGroup();
        const heard = hearing();

        assert.isTrue(await Tabs.join(group, heard));

        Tabs.ready();

        say(group, [deltas, state, answered]);
        await heard.hasHeard;

        assert.deepStrictEqual(heard.seen, [answered, barrier]);
      });

      // Passed over for what it says of the rows. What model the server runs is no claim about
      // them, and a returning tab's own first frame names none.
      it("keeps the model the server runs from a state it passes over", async () => {
        const group = nextGroup();
        const heard = hearing();

        assert.isTrue(await Tabs.join(group, heard));

        say(group, [{...state, servedDataModelDigest: "b7e1d4"}]);
        await heard.hasHeard;

        try {
          Tabs.ready();

          assert.deepStrictEqual(heard.seen, [barrier]);
          assert.equal(SyncStream.servedDataModelDigest, "b7e1d4");
        } finally {
          SyncStream.servedDataModelDigest = null;
        }
      });

      it("takes them while it follows", async () => {
        const group = nextGroup();
        const heard = hearing();

        await holdLeaderLock(group);
        await Tabs.join(group, heard);

        Tabs.ready();

        say(group, [deltas, state, answered]);
        await heard.hasHeard;

        assert.deepStrictEqual(heard.seen, [deltas, state, answered, barrier]);
      });

      // The window the repair leaves open: the place it writes down is the one this tab greets from.
      it("keeps the place it repairs the store to while the repair is under way", async () => {
        SyncStream.syncCursor = "place-1";

        sinon.stub(SyncStream, "scheduleRender");

        let finishRepair;

        repairing.returns(new Promise((resolve) => (finishRepair = resolve)));

        const group = nextGroup();
        const heard = hearing(Tabs.receive);

        await leadReady(group, heard);

        assert.isTrue(Tabs.takingLead);

        say(group, [deltas]);
        await heard.hasHeard;

        finishRepair(false);
        await waitForEventLoop();

        assert.equal(SyncStream.syncCursor, "place-1");
      });

      // Somebody else signing in is said once, to the stream it happened on.
      // Taken for real, so the stream it opens is seen to greet from nowhere.
      it("takes a frame starting over, and starts over itself", async () => {
        SyncStream.syncCursor = "place-1";

        sinon.stub(Logger, "debug");

        const group = nextGroup();
        const heard = hearing(Tabs.receive);

        await leadReady(group, heard);

        clearing.resetHistory();
        reconnecting.resetHistory();

        let greetedFrom;

        reconnecting.callsFake(() => (greetedFrom = SyncStream.syncCursor));

        say(group, [resync]);
        await heard.hasHeard;

        assert.deepStrictEqual(heard.seen, [resync, barrier]);

        sinon.assert.calledOnce(clearing);
        sinon.assert.calledOnce(reconnecting);

        assert.isNull(greetedFrom);
      });

      // The server says any other start-over again, to this tab's own greeting.
      it("passes over a frame starting over for any other reason", async () => {
        const group = nextGroup();
        const heard = hearing();

        await leadReady(group, heard);

        clearing.resetHistory();
        reconnecting.resetHistory();

        say(group, [{...resync, frame: {reason: "gap"}}]);
        await heard.hasHeard;

        assert.deepStrictEqual(heard.seen, [barrier]);

        sinon.assert.notCalled(clearing);
        sinon.assert.notCalled(reconnecting);
      });

      // The lead being taken opens the stream once it has settled, from the place this leaves.
      it("leaves the stream to a lead still being taken when a frame starting over arrives", async () => {
        SyncStream.syncCursor = "place-1";

        let finishRepair;

        repairing.returns(new Promise((resolve) => (finishRepair = resolve)));

        sinon.stub(Logger, "debug");

        const group = nextGroup();
        const heard = hearing(Tabs.receive);

        await leadReady(group, heard);

        reconnecting.resetHistory();

        let greetedFrom;

        reconnecting.callsFake(() => (greetedFrom = SyncStream.syncCursor));

        say(group, [resync]);
        await heard.hasHeard;

        sinon.assert.calledOnce(clearing);
        sinon.assert.notCalled(reconnecting);

        finishRepair(false);
        await waitForEventLoop();

        sinon.assert.calledOnce(reconnecting);

        assert.isNull(greetedFrom);
      });
    });

    describe("what it held while starting", () => {
      const answered = {answer: "ok", kind: "answered", seq: 3};
      const frame = {
        event: "synced",
        frame: {cursor: "place-9", scope: "all"},
        kind: "frame",
      };
      const state = {
        completeness: {all: true, types: []},
        cursor: "place-9",
        kind: "state",
        replica: {id: "r-group", token: "statement-group"},
      };

      // Delivered behind a lock someone else holds, so the tab follows and holds them, and then the
      // lock goes to it. A barrier that is not held says they have all arrived.
      const holdThenHandOver = async (
        seen,
        {messages = [frame, state, answered], onLead = () => {}} = {},
      ) => {
        const group = nextGroup();
        const release = await holdLeaderLock(group);

        let arrived;

        const hasArrived = new Promise((resolve) => {
          arrived = resolve;
        });

        await Tabs.join(group, {
          onLead,
          onMessage: (message) => {
            seen.push(message);

            if (message.kind === "barrier") {
              arrived();
            }
          },
        });

        const other = sibling(group);

        for (const message of messages) {
          other.postMessage(message);
        }

        other.postMessage({kind: "barrier"});

        await hasArrived;

        release();
        await waitForEventLoop();
      };

      // It asks for everything, and what it held is the tail of a fill that began before it was
      // listening: replayed, the marker would call the pot complete over the tail's rows alone.
      it("drops the fill and the group's state when it leads with no place, and keeps the answers", async () => {
        const seen = [];

        await holdThenHandOver(seen);

        Tabs.ready();

        assert.deepStrictEqual(seen, [{kind: "barrier"}, answered]);
      });

      // A filed batch is about the queue, which the fill it asks for does not replace.
      it("keeps a batch another tab filed when it leads with no place", async () => {
        const sealed = {kind: "sealed", record: {seq: 4}};
        const seen = [];

        await holdThenHandOver(seen, {
          messages: [frame, sealed, state, answered],
        });

        Tabs.ready();

        assert.deepStrictEqual(seen, [{kind: "barrier"}, sealed, answered]);
      });

      // Said only once, and the one start-over that drops the rows at once: the refill would leave
      // the previous person's rows readable until it ends, this page's own among them.
      it("keeps a start-over for somebody else signing in when it leads with no place", async () => {
        const resync = {
          event: "sync_resync",
          frame: {reason: "identity"},
          kind: "frame",
        };

        const seen = [];

        await holdThenHandOver(seen, {
          messages: [frame, resync, state, answered],
        });

        Tabs.ready();

        assert.deepStrictEqual(seen, [{kind: "barrier"}, resync, answered]);
      });

      // Read before the leader wrote it, the store can lack the identity the queue was numbered
      // under - and this tab sends the queue now.
      it("takes and writes down the identity the group's state names when it leads with no place", async () => {
        const persisting = sinon.stub(Durability, "persistReplica").resolves();

        sinon.stub(Tabs, "post");

        // Null takes the real lead, where an absent one takes none.
        await holdThenHandOver([], {onLead: null});

        Tabs.ready();
        await waitForEventLoop();

        assert.equal(Replica.id, "r-group");

        sinon.assert.calledOnceWithExactly(persisting, {
          id: "r-group",
          token: "statement-group",
        });
      });

      // The restore wrote its page's pair over the one the tab that led had written since, and the
      // state is what still names it. The handler here takes nothing, so the lead itself does.
      it("takes the identity the group's state names when it leads from a place", async () => {
        await holdThenHandOver([], {messages: [state]});

        SyncStream.syncCursor = "place-1";

        Tabs.ready();

        assert.equal(Replica.id, "r-group");
      });

      // A start over held behind it is what the lead has to take, from the place the replay leaves.
      it("takes the lead after replaying what it held", async () => {
        const group = nextGroup();
        const release = await holdLeaderLock(group);

        let arrived;

        const hasArrived = new Promise((resolve) => {
          arrived = resolve;
        });

        await Tabs.join(group, {
          onMessage: (message) =>
            message.kind === "barrier" ? arrived() : Tabs.receive(message),
        });

        const other = sibling(group);

        other.postMessage({
          event: "sync_resync",
          frame: {reason: "rules"},
          kind: "frame",
        });

        other.postMessage({kind: "barrier"});

        await hasArrived;

        release();
        await waitForEventLoop();

        SyncStream.syncCursor = "place-1";

        Tabs.ready();
        await waitForEventLoop();

        assert.isTrue(clearing.calledOnce);
        assert.isFalse(repairing.called);
      });

      it("takes the identity the last state names", async () => {
        const earlier = {
          ...state,
          replica: {id: "r-old", token: "statement-old"},
        };

        await holdThenHandOver([], {messages: [earlier, state]});

        Tabs.ready();

        assert.equal(Replica.id, "r-group");
      });

      it("keeps the identity it has when the state names none", async () => {
        Replica.offer({id: "r-page", token: "statement-page"});

        const anonymous = {...state, replica: {id: null, token: null}};

        await holdThenHandOver([], {messages: [anonymous]});

        Tabs.ready();

        assert.equal(Replica.id, "r-page");
      });

      // The lead says what this tab holds to the group, and that has to name the identity it now
      // sends under.
      it("takes the identity before taking the lead", async () => {
        let posted;

        Tabs.postState.callsFake(() => (posted = Replica.id));

        // Null takes the real lead, where an absent one takes none.
        await holdThenHandOver([], {onLead: null});

        Tabs.ready();
        await waitForEventLoop();

        assert.equal(posted, "r-group");
      });

      // Replayed ahead of the lead, it would be answered with the place from before the repair.
      it("drops a request for the state when it leads from a place", async () => {
        const seen = [];

        await holdThenHandOver(seen, {messages: [{kind: "joined"}, answered]});

        SyncStream.syncCursor = "place-1";

        Tabs.ready();

        assert.deepStrictEqual(seen, [{kind: "barrier"}, answered]);
      });

      it("replays everything when it leads from a place", async () => {
        const seen = [];

        await holdThenHandOver(seen);

        SyncStream.syncCursor = "place-1";

        Tabs.ready();

        assert.deepStrictEqual(seen, [
          {kind: "barrier"},
          frame,
          state,
          answered,
        ]);
      });
    });
  });

  describe("postState()", () => {
    afterEach(() => {
      LazyQueries.reset();
      LocalDatabase.reset();
      Replica.reset();

      SyncStream.servedDataModelDigest = null;
      SyncStream.stopReason = null;
      SyncStream.syncCursor = null;
    });

    // What a joining tab cannot read out of the store: what is complete, which nothing writes down,
    // the place and the identity as they stand now, and whether the server stopped serving this
    // tab.
    it("says what this tab knows that the store cannot tell", () => {
      globalThis.Hologram.sync.syncedTypes = ["MyApp.Task"];

      const posting = sinon.stub(Tabs, "post");

      LocalDatabase.markTypesSynced(["MyApp.Task"]);
      Replica.offer({id: "r-group", token: "statement-group"});

      SyncStream.servedDataModelDigest = "b7e1d4";
      SyncStream.stopReason = "data_model_digest";
      SyncStream.syncCursor = "place-1";
      Durability.writeId = "write-1";
      LocalDatabase.adoptSyncTokensDigest("digest-1");
      LocalDatabase.raiseFinal(12);

      Tabs.postState();

      assert.deepStrictEqual(posting.firstCall.args[0], {
        completeness: {all: false, types: ["MyApp.Task"]},
        cursor: "place-1",
        finalSeq: 12,
        kind: "state",
        lazy: {served: false, tab: null},
        lazyTypes: [],
        replica: {id: "r-group", token: "statement-group"},
        rules: null,
        servedDataModelDigest: "b7e1d4",
        stopReason: "data_model_digest",
        syncTokensDigest: "digest-1",
        synced: [],
        syncedTypes: ["MyApp.Task"],
        writeId: "write-1",
      });
    });

    it("says which tab leads, and that a session serves the group", async () => {
      const posting = sinon.stub(Tabs, "post");

      await Tabs.join(nextGroup(), stubs());
      Tabs.ready();
      LazyQueries.started("token_1");

      Tabs.postState();
      const {lazy} = posting.lastCall.args[0];

      assert.isTrue(lazy.served);
      assert.isString(lazy.tab);
    });

    // A first tab takes the store's identity over the one a held state names, so a state must
    // never name one the store could still lose.
    it("says what it holds only once the identity it names is written down", () => {
      const written = new Promise(() => {});
      const posting = sinon.stub(Tabs, "post");

      sinon.stub(Durability, "replicaWritten").returns(written);

      Tabs.postState();

      assert.equal(posting.firstCall.args[0].kind, "state");
      assert.strictEqual(posting.firstCall.args[1], written);
    });

    // Before its restore the tab holds its page's identity and no place, not the ones the store
    // gave it.
    it("says nothing while the tab is still starting up in a group", async () => {
      await Tabs.join(nextGroup(), stubs());

      const posting = sinon.stub(Tabs, "post");

      Tabs.postState();

      assert.isFalse(posting.called);
    });

    // The group's state names what is complete with no number, so it says nothing about whether
    // the fill read the batch behind a row this tab filed from an answer.
    it("keeps a row an answer filed when the group's state names its type", () => {
      LocalDatabase.putRow("MyApp.Task", {id: "t1", title: "created here"});
      LocalDatabase.markPromoted("MyApp.Task", "t1", 3);

      Tabs.receive({
        completeness: {all: false, types: ["MyApp.Task"]},
        cursor: null,
        kind: "state",
        synced: [],
      });

      assert.isNotNull(LocalDatabase.baseRow("MyApp.Task", "t1"));
    });

    // Builds of one model and one protocol share a group, and a tab of an earlier build iterates
    // the scopes it is told - so they travel as the list it reads, whose "all" both builds share.
    it("tells a tab of an earlier build the whole pot as the list of scopes it reads", () => {
      const posting = sinon.stub(Tabs, "post");

      LocalDatabase.markTypesSynced(["MyApp.Task"]);
      LocalDatabase.markAllSynced();

      Tabs.postState();

      assert.deepStrictEqual(posting.firstCall.args[0].synced, ["all"]);
    });

    // A tab whose bundle was current when its stream connected is handed no rules, and a tab
    // joining it with an older bundle still needs the ones the group syncs under.
    it("hands over this bundle's own rules when the server handed this tab none", () => {
      const posting = sinon.stub(Tabs, "post");

      globalThis.Hologram.sync = {
        model: {"MyApp.Doc": {policy: {}}},
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };

      SyncStream.served = true;

      try {
        Tabs.postState();
      } finally {
        SyncStream.served = false;
      }

      assert.deepStrictEqual(posting.firstCall.args[0].rules, {
        policy_digest: "0123456789abcdef",
        protocol_version: 1,
        rules: {"MyApp.Doc": {constraints: {}, defaults: {}, policy: {}}},
      });
    });

    it("hands over the rules the server handed this tab in place of its bundle's", () => {
      const posting = sinon.stub(Tabs, "post");
      const rules = {
        policy_digest: "fedcba9876543210",
        protocol_version: 1,
        rules: {},
      };

      SyncStream.rules = rules;

      try {
        Tabs.postState();
      } finally {
        SyncStream.rules = null;
      }

      assert.deepStrictEqual(posting.firstCall.args[0].rules, rules);
    });
  });

  describe("receive()", () => {
    beforeEach(() => {
      sinon.stub(SyncStream, "receiveFrame");
      sinon.stub(LocalDatabase, "markAllSynced");
      sinon.stub(LocalDatabase, "markTypesSynced");
    });

    afterEach(() => {
      LocalDatabase.reset();
      Replica.reset();
      SyncStream.syncCursor = null;
    });

    it("applies a frame to this tab's own memory", () => {
      const frame = {applied_seq: null, cursor: "place-1", deltas: {}};

      Tabs.receive({event: "sync_deltas", frame, kind: "frame", lazyTypes: []});

      assert.isTrue(
        SyncStream.receiveFrame.calledOnceWithExactly(
          "sync_deltas",
          frame,
          true,
        ),
      );
    });

    // Its rows can be partial here, so the place it leaves is no whole pot (see
    // SyncStream.placeIsWhole).
    it("applies a frame of a tab not known to declare this bundle's lazy types as no whole pot", () => {
      const frame = {applied_seq: null, cursor: "place-1", deltas: {}};

      Tabs.receive({event: "sync_deltas", frame, kind: "frame"});

      Tabs.receive({
        event: "sync_resync",
        frame: {reason: "retention"},
        kind: "frame",
        lazyTypes: ["MyApp.Product"],
      });

      sinon.assert.calledTwice(SyncStream.receiveFrame);
      sinon.assert.calledWithExactly(
        SyncStream.receiveFrame.firstCall,
        "sync_deltas",
        frame,
        false,
      );
      sinon.assert.calledWithExactly(
        SyncStream.receiveFrame.secondCall,
        "sync_resync",
        {reason: "retention"},
        false,
      );
    });

    it("takes the write a frame names", () => {
      Durability.writeId = "write-1";

      Tabs.receive({
        event: "sync_deltas",
        frame: {applied_seq: null, cursor: null, deltas: {}},
        kind: "frame",
        writeId: "write-2",
      });

      assert.equal(Durability.writeId, "write-2");
    });

    it("keeps the write it holds for a frame naming none", () => {
      Durability.writeId = "write-1";

      Tabs.receive({
        event: "sync_deltas",
        frame: {applied_seq: null, cursor: null, deltas: {}},
        kind: "frame",
      });

      assert.equal(Durability.writeId, "write-1");
    });

    // A leader of an earlier build names the page its stream was greeted with, and the tab hands
    // the marker on whatever page it is on - receiveFrame is what passes over a scope it does not
    // know.
    it("hands on an earlier build's page marker whatever page it names", () => {
      Tabs.receive({
        event: "synced",
        frame: {cursor: "place-1", scope: "page"},
        kind: "frame",
        page: "MyApp.SettingsPage",
      });

      assert.isTrue(SyncStream.receiveFrame.calledOnce);
    });

    // A follower greets with nothing and is told nothing, so this is how it learns.
    it("takes a stop another tab was told about", () => {
      const frame = {protocol_version: 1, reason: "data_model_digest"};

      Tabs.receive({event: "sync_reload", frame, kind: "frame"});

      sinon.assert.calledOnceWithExactly(
        SyncStream.receiveFrame,
        "sync_reload",
        frame,
        false,
      );
    });

    it("takes up a batch another tab has filed", () => {
      const adopting = sinon.stub(Batches, "adopt");
      const record = {
        actorKey: null,
        id: "4fXPgrMlrHtYA9xPEmAuCe",
        seq: 3,
        syncedWriteIndexes: [],
        writes: [],
      };

      Tabs.receive({kind: "sealed", record});

      assert.isTrue(adopting.calledOnceWithExactly([record]));
    });

    // The tab that sends does not wait to read the store again for a batch it has just been told
    // about - and a tab that does not send has nothing to wake.
    it("wakes the sender for a filed batch when it leads", () => {
      sinon.stub(Batches, "adopt");

      const flushing = sinon.stub(Batches, "flush");

      Tabs.receive({
        kind: "sealed",
        record: {
          actorKey: null,
          id: "4fXPgrMlrHtYA9xPEmAuCe",
          seq: 3,
          syncedWriteIndexes: [],
          writes: [],
        },
      });

      assert.isTrue(flushing.calledOnce);
    });

    it("leaves the sender alone for a filed batch when it follows", async () => {
      const group = nextGroup();

      await holdLeaderLock(group);
      await Tabs.join(group, {onLead: () => {}});

      sinon.stub(Batches, "adopt");

      const flushing = sinon.stub(Batches, "flush");

      Tabs.receive({
        kind: "sealed",
        record: {
          actorKey: null,
          id: "4fXPgrMlrHtYA9xPEmAuCe",
          seq: 3,
          syncedWriteIndexes: [],
          writes: [],
        },
      });

      assert.isFalse(flushing.called);
    });

    it("settles the answer a message carries", () => {
      const settling = sinon.stub(Batches, "settle");
      const answer = {
        overridden_values: {},
        replacement_values: {},
        status: "confirmed",
      };

      Tabs.receive({answer, kind: "answered", seq: 3});

      assert.isTrue(settling.calledOnceWithExactly(3, answer));
    });

    describe("an answer to a batch this tab holds", () => {
      const answer = {
        overridden_values: {},
        replacement_values: {},
        status: "confirmed",
      };

      let forgetting;

      beforeEach(() => {
        Batches.reset();

        forgetting = sinon.stub(Durability, "forgetBatch").resolves();

        sinon.stub(Overlay, "promote");
        sinon.stub(SyncStream, "scheduleRender");
      });

      afterEach(() => {
        Batches.reset();
      });

      // The sender may close before its own delete lands, and the record would go out again on the
      // next load.
      it("deletes the record of a batch it holds filed, once settled", () => {
        const batch = new Batch();

        batch.seq = 3;
        batch.filed = true;
        Batches.pending = [batch];

        const settling = sinon.spy(Batches, "settle");

        Tabs.receive({answer, kind: "answered", seq: 3});

        assert.isTrue(forgetting.calledOnceWithExactly(3));
        assert.isTrue(settling.calledBefore(forgetting));
        assert.deepStrictEqual(Batches.pending, []);
      });

      // The number may belong to another tab's batch the store has not sent yet.
      it("deletes nothing for a batch it doesn't hold", () => {
        const other = new Batch();

        other.seq = 4;
        other.filed = true;
        Batches.pending = [other];

        Tabs.receive({answer, kind: "answered", seq: 3});

        assert.isFalse(forgetting.called);
      });

      it("deletes nothing for a batch whose filing is still in flight", () => {
        const batch = new Batch();

        batch.seq = 3;
        Batches.pending = [batch];

        Tabs.receive({answer, kind: "answered", seq: 3});

        assert.isFalse(forgetting.called);
      });

      it("deletes nothing for a batch the store never got", () => {
        const batch = new Batch();

        batch.seq = 3;
        batch.filed = false;
        Batches.pending = [batch];

        Tabs.receive({answer, kind: "answered", seq: 3});

        assert.isFalse(forgetting.called);
      });
    });

    // What the tab that led wiped it wiped for the whole browser, so this one stops using the store
    // too - and the group ends, because the store was what made it one.
    it("lets the store go, and the group with it, when the tab that led could not write", () => {
      const detaching = sinon.stub(Durability, "detach");
      const dissolving = sinon.stub(Tabs, "dissolve");

      Tabs.leader = false;

      try {
        Tabs.receive({kind: "storage_failed"});
      } finally {
        Tabs.leader = true;
      }

      assert.isTrue(detaching.calledOnce);
      assert.isTrue(dissolving.calledOnce);
    });

    // The lock reached it after the wipe, so it finds no place and starts over, as it does when a
    // leader simply closes.
    it("keeps the store in a tab that leads by the time it hears", () => {
      const detaching = sinon.stub(Durability, "detach");
      const dissolving = sinon.stub(Tabs, "dissolve");

      Tabs.leader = true;

      Tabs.receive({kind: "storage_failed"});

      assert.isFalse(detaching.called);
      assert.isFalse(dissolving.called);
    });

    it("answers a tab that has joined with the group's state, when it leads", async () => {
      await Tabs.join(nextGroup(), {onLead: () => {}});

      Tabs.ready();

      const posting = sinon.stub(Tabs, "post");

      Tabs.receive({kind: "joined"});

      assert.isTrue(posting.calledOnce);
      assert.equal(posting.firstCall.args[0].kind, "state");
    });

    // The place it holds may be about to go, and it says what it holds once that is settled.
    it("answers a tab that has joined with nothing, while it settles its lead", async () => {
      await Tabs.join(nextGroup(), {onLead: () => {}});

      Tabs.ready();

      const posting = sinon.stub(Tabs, "post");

      Tabs.takingLead = true;

      try {
        Tabs.receive({kind: "joined"});
      } finally {
        Tabs.takingLead = false;
      }

      assert.isFalse(posting.called);
    });

    it("answers a tab that has joined with nothing, when it follows", async () => {
      const group = nextGroup();

      await holdLeaderLock(group);
      await Tabs.join(group, {onLead: () => {}});

      const posting = sinon.stub(Tabs, "post");

      Tabs.receive({kind: "joined"});

      assert.isFalse(posting.called);
    });

    it("takes the identity, the place and what is complete from the group's state", () => {
      Tabs.receive({
        cursor: "place-1",
        kind: "state",
        replica: {id: "r-group", token: "statement-group"},
        completeness: {all: true, types: ["MyApp.Task"]},
        synced: ["all"],
      });

      assert.equal(Replica.id, "r-group");
      assert.equal(SyncStream.syncCursor, "place-1");

      sinon.assert.calledOnceWithExactly(LocalDatabase.markTypesSynced, [
        "MyApp.Task",
      ]);

      sinon.assert.calledOnce(LocalDatabase.markAllSynced);
    });

    it("leaves everything unmarked while the group's state says only types are complete", () => {
      Tabs.receive({
        cursor: null,
        kind: "state",
        replica: {id: null, token: null},
        completeness: {all: false, types: ["MyApp.Task"]},
        synced: [],
      });

      sinon.assert.notCalled(LocalDatabase.markAllSynced);
    });

    it("takes the final point with the place", () => {
      sinon.stub(SyncStream, "scheduleRender");
      Tabs.receive({
        cursor: "place-1",
        finalSeq: 12,
        kind: "state",
        replica: {id: null, token: null},
        completeness: {all: false, types: []},
        synced: [],
      });

      assert.equal(LocalDatabase.finalSeq(), 12);
    });

    it("takes a higher final point with the place it already holds", () => {
      sinon.stub(SyncStream, "scheduleRender");
      SyncStream.syncCursor = "place-1";
      LocalDatabase.raiseFinal(5);
      Tabs.leader = false;

      try {
        Tabs.receive({
          cursor: "place-1",
          finalSeq: 12,
          kind: "state",
          replica: {id: null, token: null},
          completeness: {all: false, types: []},
          synced: [],
        });
      } finally {
        Tabs.leader = true;
      }

      assert.equal(LocalDatabase.finalSeq(), 12);
    });

    // Moving the point files numbers into the rows the page shows, which nothing else in taking a
    // state renders.
    it("renders when the final point it takes moves", () => {
      const rendering = sinon.stub(SyncStream, "scheduleRender");
      SyncStream.syncCursor = "place-1";
      LocalDatabase.raiseFinal(5);

      const state = (finalSeq) => ({
        cursor: "place-1",
        finalSeq,
        kind: "state",
        replica: {id: null, token: null},
        completeness: {all: false, types: []},
        synced: [],
      });

      Tabs.leader = false;

      try {
        Tabs.receive(state(5));
        sinon.assert.notCalled(rendering);

        Tabs.receive(state(12));
        sinon.assert.calledOnce(rendering);
      } finally {
        Tabs.leader = true;
      }
    });

    // It leads with no place, so it takes the state's, whatever digest its own page named.
    describe("the digest of the sync tokens a state names, in a tab that leads with no place", () => {
      const TASK = "MyApp.Task";

      const receive = (syncTokensDigest, finalSeq) =>
        Tabs.receive({
          cursor: "place-1",
          finalSeq,
          kind: "state",
          syncTokensDigest,
          replica: {id: null, token: null},
          completeness: {all: false, types: []},
          synced: [],
        });

      beforeEach(() => {
        LocalDatabase.adoptSyncTokensDigest("digest-1");
        LocalDatabase.raiseFinal(10);

        LocalDatabase.putRow(
          TASK,
          LocalDatabase.holdNumbers(TASK, {
            id: "t1",
            server_created_seq: 5,
            server_updated_seq: 14,
          }),
        );
      });

      // A tab of an earlier build names none, and the rows under its place can be partial here.
      it("takes the place of a state as a whole pot only when it names this bundle's lazy types", () => {
        receive("digest-1", 10);

        assert.equal(SyncStream.syncCursor, "place-1");
        assert.isFalse(SyncStream.placeIsWhole);

        SyncStream.syncCursor = null;

        Tabs.receive({
          completeness: {all: false, types: []},
          cursor: "place-1",
          kind: "state",
          lazyTypes: [],
          replica: {id: null, token: null},
          synced: [],
        });

        assert.equal(SyncStream.syncCursor, "place-1");
        assert.isTrue(SyncStream.placeIsWhole);
      });

      it("files a saved count after giving up the place of a state naming no lazy types", () => {
        receive("digest-1", 10);

        SyncStream.giveUpPlace();

        LocalDatabase.restoreCountEntries([["a/count/", 42, [TASK]]]);

        assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 42});
      });

      it("forgets the point and the numbers for another digest", () => {
        const rendering = sinon.stub(SyncStream, "scheduleRender");

        receive("digest-2", 10);

        assert.equal(SyncStream.syncCursor, "place-1");
        assert.equal(LocalDatabase.syncTokensDigest(), "digest-2");
        assert.equal(LocalDatabase.finalSeq(), 10);
        assert.isNull(LocalDatabase.baseRow(TASK, "t1").server_created_seq);
        assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));

        // Though the point is the same, the row's numbers went.
        sinon.assert.calledOnce(rendering);
      });

      // A state naming no digest has none adopted, so its point may be taken under another than the
      // one held.
      for (const [syncTokensDigest, finalSeq] of [
        ["digest-1", 12],
        [null, 10],
        [undefined, 10],
      ]) {
        it(`keeps the numbers for ${syncTokensDigest}, the point at ${finalSeq}`, () => {
          sinon.stub(SyncStream, "scheduleRender");

          receive(syncTokensDigest, 12);

          assert.equal(LocalDatabase.syncTokensDigest(), "digest-1");
          assert.equal(LocalDatabase.finalSeq(), finalSeq);

          assert.equal(LocalDatabase.baseRow(TASK, "t1").server_created_seq, 5);

          assert.equal(
            LocalDatabase.waitingNumbers(TASK, "t1").numbers.server_updated_seq,
            14,
          );
        });
      }
    });

    it("leaves the final point alone with another place it already holds", () => {
      SyncStream.syncCursor = "place-2";

      Tabs.receive({
        cursor: "place-1",
        finalSeq: 12,
        kind: "state",
        replica: {id: null, token: null},
        completeness: {all: false, types: []},
        synced: [],
      });

      assert.isNull(LocalDatabase.finalSeq());
    });

    // Its own reading has already brought it further, or to somewhere else entirely - a tab that
    // leads itself, as one in no group does. (A tab that follows reads the store again, below.)
    it("keeps a place it already holds", () => {
      SyncStream.syncCursor = "place-2";

      Tabs.receive({
        cursor: "place-1",
        kind: "state",
        replica: {id: null, token: null},
        completeness: {all: false, types: []},
        synced: [],
      });

      assert.equal(SyncStream.syncCursor, "place-2");
    });

    // The group's rows were judged under the rules its stream was handed, so a tab whose bundle
    // answers by others takes those.
    it("takes the rules the group syncs under when its bundle's are others", () => {
      const rules = {
        policy_digest: "fedcba9876543210",
        protocol_version: 1,
        rules: {},
      };

      globalThis.Hologram.sync = {policyDigest: "0123456789abcdef"};

      Tabs.receive({
        cursor: null,
        kind: "state",
        replica: {id: null, token: null},
        rules,
        completeness: {all: false, types: []},
        synced: [],
      });

      sinon.assert.calledOnceWithExactly(
        SyncStream.receiveFrame,
        "sync_rules",
        rules,
      );
    });

    it("keeps its bundle's rules when they are the ones the group syncs under", () => {
      globalThis.Hologram.sync = {policyDigest: "fedcba9876543210"};

      Tabs.receive({
        cursor: null,
        kind: "state",
        replica: {id: null, token: null},
        rules: {
          policy_digest: "fedcba9876543210",
          protocol_version: 1,
          rules: {},
        },
        completeness: {all: false, types: []},
        synced: [],
      });

      sinon.assert.notCalled(SyncStream.receiveFrame);
    });

    // For a tab joining a group whose stream was stopped before it arrived: the frame that said so
    // went out before it was listening.
    it("takes the stop the group's state names", () => {
      Tabs.receive({
        cursor: null,
        kind: "state",
        replica: {id: null, token: null},
        stopReason: "protocol_version",
        completeness: {all: false, types: []},
        synced: [],
      });

      sinon.assert.calledOnceWithExactly(
        SyncStream.receiveFrame,
        "sync_reload",
        {reason: "protocol_version"},
      );
    });

    it("takes the model the group's server runs", () => {
      const noting = sinon.stub(SyncStream, "noteServedModel");

      Tabs.receive({
        cursor: null,
        kind: "state",
        replica: {id: null, token: null},
        servedDataModelDigest: "b7e1d4",
        stopReason: null,
        completeness: {all: false, types: []},
        synced: [],
      });

      sinon.assert.calledOnceWithExactly(noting, "b7e1d4");
    });

    it("takes no stop from a group's state naming none", () => {
      Tabs.receive({
        cursor: null,
        kind: "state",
        replica: {id: null, token: null},
        stopReason: null,
        completeness: {all: false, types: []},
        synced: [],
      });

      sinon.assert.notCalled(SyncStream.receiveFrame);
    });

    it("takes no stop from a group's state without the key", () => {
      Tabs.receive({
        cursor: null,
        kind: "state",
        replica: {id: null, token: null},
        completeness: {all: false, types: []},
        synced: [],
      });

      sinon.assert.notCalled(SyncStream.receiveFrame);
    });

    it("takes the whole pot from the state of a tab of an earlier build", () => {
      Tabs.receive({
        cursor: null,
        kind: "state",
        replica: {id: null, token: null},
        synced: ["all", "page"],
      });

      sinon.assert.calledOnceWithExactly(LocalDatabase.markTypesSynced, []);
      sinon.assert.calledOnce(LocalDatabase.markAllSynced);
    });

    // The page scope an earlier build spoke of names no type, and says nothing about the whole pot.
    it("takes nothing from the state of a tab of an earlier build holding only the page scope", () => {
      Tabs.receive({
        cursor: null,
        kind: "state",
        replica: {id: null, token: null},
        synced: ["page"],
      });

      sinon.assert.calledOnceWithExactly(LocalDatabase.markTypesSynced, []);
      sinon.assert.notCalled(LocalDatabase.markAllSynced);
    });

    // A tab that follows and holds another place than its group names was not brought there by its
    // own reading: the leader can have repaired the store somewhere it never followed.
    describe("the group's state, in a tab that follows", () => {
      const record = (id, title) => ({
        facts: {},
        id,
        row: {id, title},
        type: "MyApp.Task",
      });

      const state = (cursor, extra = {}) => ({
        completeness: {all: true, types: []},
        cursor,
        kind: "state",
        replica: {id: null, token: null},
        synced: ["all"],
        ...extra,
      });

      // Behind somebody else's lock, and ready, as a tab that has been open a while is.
      const follow = async (handlers = {}) => {
        const group = nextGroup();
        const release = await holdLeaderLock(group);

        await Tabs.join(group, {onLead: () => {}, ...handlers});

        Tabs.ready();

        return {group, release};
      };

      let actor, rendering;

      beforeEach(() => {
        // Nobody is signed in, as the stored rows here say: a tab takes up only a store its own
        // user's group filled, and the user is not reset between files.
        actor = LocalDatabase.actorKey;
        LocalDatabase.actorKey = null;

        rendering = sinon.stub(SyncStream, "scheduleRender");

        // Completeness is not reset between files either, and a claim already made sweeps nothing.
        LocalDatabase.reset();

        LocalDatabase.putRow("MyApp.Task", {id: "t-vouched", title: "held"});
        LocalDatabase.putRow("MyApp.Task", {id: "t-carried", title: "page"});
        LocalDatabase.markCarried("MyApp.Task", "t-carried");

        SyncStream.syncCursor = "place-1";
        SyncStream.placeIsWhole = true;
      });

      afterEach(() => {
        LocalDatabase.actorKey = actor;
      });

      // A state names an identity only once it's written down.
      it("counts the identity the group names as the one the store holds", async () => {
        await follow();

        Tabs.receive(
          state("place-1", {
            replica: {id: "r-group", token: "statement-group"},
          }),
        );

        assert.isTrue(Durability.holdsIdentity());
      });

      // Its own restore can have written another pair over this one, and #lead writes down the one
      // it settles on.
      it("doesn't count the identity the group names as stored in a tab that leads", async () => {
        await Tabs.join(nextGroup(), {onLead: () => {}});

        Tabs.receive(
          state("place-1", {
            replica: {id: "r-group", token: "statement-group"},
          }),
        );

        assert.isFalse(Durability.holdsIdentity());
      });

      // A store last written under other lazy types can hold rows partial here.
      it("takes up the store's place as no whole pot when the store names other lazy types", async () => {
        sinon.stub(Durability, "readBase").resolves({
          cursor: "place-2",
          placeIsWhole: false,
          records: [],
        });

        await follow();

        Tabs.receive(state("place-3"));
        await waitForEventLoop();

        assert.equal(SyncStream.syncCursor, "place-2");
        assert.isFalse(SyncStream.placeIsWhole);
      });

      it("takes up the store's place as a whole pot when the store names this bundle's lazy types", async () => {
        sinon.stub(Durability, "readBase").resolves({
          cursor: "place-2",
          placeIsWhole: true,
          records: [],
        });

        SyncStream.placeIsWhole = false;

        await follow();

        Tabs.receive(state("place-3"));
        await waitForEventLoop();

        assert.equal(SyncStream.syncCursor, "place-2");
        assert.isTrue(SyncStream.placeIsWhole);
      });

      // A record of a tab of another build can hold the set under another name.
      it("moves the inverse sets with the pairs of the store's rows", async () => {
        const model = globalThis.Hologram.sync.model;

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
            relationships: {tags: {toMany: true, type: "MyApp.Tag"}},
            serverOnly: [],
          },
        };

        Model.reset();

        try {
          sinon.stub(Durability, "readBase").resolves({
            cursor: "place-2",
            records: [
              {
                facts: {tasks: ["t-carried"]},
                id: "g1",
                row: {id: "g1"},
                type: "MyApp.Tag",
              },
              {...record("t-carried", "stored"), facts: {tags: []}},
              {...record("t1", "stored"), facts: {tags: ["g1"]}},
            ],
          });

          LocalDatabase.replaceFacts("MyApp.Task", "tags", "t-carried", ["g1"]);

          await follow();

          Tabs.receive(state("place-3"));
          await waitForEventLoop();

          assert.deepStrictEqual(
            LocalDatabase.baseTargetIds("MyApp.Tag", "tasks", "g1"),
            new Set(["t1"]),
          );
        } finally {
          globalThis.Hologram.sync.model = model;
          Model.reset();
        }
      });

      it("works out an inverse set that reverses something else in the store's row", async () => {
        const model = globalThis.Hologram.sync.model;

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

        try {
          sinon.stub(Durability, "readBase").resolves({
            cursor: "place-2",
            records: [
              {
                facts: {tasks: ["t2"]},
                id: "g1",
                inverses: {tasks: ["MyApp.Task", "old_tags"]},
                row: {id: "g1"},
                type: "MyApp.Tag",
              },
              {
                ...record("t1", "stored"),
                facts: {old_tags: [], tags: ["g1"]},
              },
              {
                ...record("t2", "stored"),
                facts: {old_tags: ["g1"], tags: []},
              },
            ],
          });

          await follow();

          Tabs.receive(state("place-3"));
          await waitForEventLoop();

          assert.deepStrictEqual(
            LocalDatabase.baseTargetIds("MyApp.Tag", "tasks", "g1"),
            new Set(["t1"]),
          );
        } finally {
          globalThis.Hologram.sync.model = model;
          Model.reset();
        }
      });

      // The tab that leads can be of the build before, whose inverse of the name reverses what the
      // store's set does, and hands on its rules.
      it("keeps an inverse set it worked out from the store when the group's rules redefine it", async () => {
        const {model, policyDigest} = globalThis.Hologram.sync;

        const inverse = (forward) => ({
          forward,
          reference: false,
          sort: [],
          toMany: true,
          type: "MyApp.Task",
        });

        globalThis.Hologram.sync.policyDigest = "0123456789abcdef";

        globalThis.Hologram.sync.model = {
          "MyApp.Tag": {
            attributes: {id: "id"},
            inverses: {tasks: inverse("tags")},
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

        try {
          sinon.stub(Durability, "readBase").resolves({
            cursor: "place-2",
            records: [
              {
                facts: {tasks: ["t2"]},
                id: "g1",
                inverses: {tasks: ["MyApp.Task", "old_tags"]},
                row: {id: "g1"},
                type: "MyApp.Tag",
              },
              {
                ...record("t1", "stored"),
                facts: {old_tags: [], tags: ["g1"]},
              },
              {
                ...record("t2", "stored"),
                facts: {old_tags: ["g1"], tags: []},
              },
            ],
          });

          await follow();
          SyncStream.receiveFrame.restore();

          Tabs.receive(
            state("place-3", {
              rules: {
                policy_digest: "fedcba9876543210",
                protocol_version: 1,
                rules: {
                  "MyApp.Tag": {
                    derived: {},
                    inverses: {tasks: inverse("old_tags")},
                    operations: [],
                    policy: {},
                  },
                },
              },
            }),
          );

          await waitForEventLoop();

          assert.equal(
            globalThis.Hologram.sync.policyDigest,
            "fedcba9876543210",
          );

          const [stored] = LocalDatabase.records(["MyApp.Tag g1"]);

          assert.deepStrictEqual(stored.facts, {tasks: ["t1"]});

          assert.deepStrictEqual(stored.inverses, {
            tasks: ["MyApp.Task", "tags"],
          });
        } finally {
          Object.assign(globalThis.Hologram.sync, {model, policyDigest});
          Model.reset();
        }
      });

      it("works out an inverse set the store's row names another way", async () => {
        const model = globalThis.Hologram.sync.model;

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
            relationships: {tags: {toMany: true, type: "MyApp.Tag"}},
            serverOnly: [],
          },
        };

        Model.reset();

        try {
          sinon.stub(Durability, "readBase").resolves({
            cursor: "place-2",
            records: [
              {
                facts: {holders: ["t1"]},
                id: "g1",
                row: {id: "g1"},
                type: "MyApp.Tag",
              },
              // As stored while the set waited for the marker.
              {facts: {}, id: "g2", row: {id: "g2"}, type: "MyApp.Tag"},
              {...record("t-carried", "stored"), facts: {tags: []}},
              {...record("t1", "stored"), facts: {tags: ["g1", "g2"]}},
            ],
          });

          // As a page left it, with a member neither the source's old nor new set names.
          LocalDatabase.replaceFacts("MyApp.Tag", "tasks", "g1", ["t-carried"]);

          await follow();

          Tabs.receive(state("place-3"));
          await waitForEventLoop();

          assert.deepStrictEqual(
            LocalDatabase.baseTargetIds("MyApp.Tag", "tasks", "g1"),
            new Set(["t1"]),
          );

          assert.deepStrictEqual(
            LocalDatabase.baseTargetIds("MyApp.Tag", "tasks", "g2"),
            new Set(["t1"]),
          );
        } finally {
          globalThis.Hologram.sync.model = model;
          Model.reset();
        }
      });

      it("takes up the store when the group's state names another place", async () => {
        const reading = sinon.stub(Durability, "readBase").resolves({
          cursor: "place-2",
          records: [
            record("t-stored", "stored"),
            record("t-carried", "stored"),
          ],
        });

        await follow();

        Tabs.receive(state("place-3"));
        await waitForEventLoop();

        sinon.assert.calledOnceWithExactly(reading, "place-1", null);

        // What the stream vouched for goes, and the store's rows come in as the store holds them -
        // over what the page carried too, since the place taken up is the store's.
        assert.isNull(LocalDatabase.baseRow("MyApp.Task", "t-vouched"));

        assert.deepStrictEqual(
          LocalDatabase.baseRow("MyApp.Task", "t-stored"),
          {
            id: "t-stored",
            title: "stored",
          },
        );

        assert.deepStrictEqual(
          LocalDatabase.baseRow("MyApp.Task", "t-carried"),
          {
            id: "t-carried",
            title: "stored",
          },
        );

        assert.deepStrictEqual(LocalDatabase.carriedEntries(), []);

        assert.equal(SyncStream.syncCursor, "place-2");
        assert.isTrue(rendering.calledOnce);
        sinon.assert.calledOnce(LocalDatabase.markAllSynced);
      });

      for (const [title, rebuildSeq, refilled] of [
        ["a later", 2, true],
        ["the same", 1, false],
      ]) {
        it(`takes up a store of ${title} rebuild over the lazy rows of its pages`, async () => {
          const placeOf = (seq) =>
            `12.7.1700000000000000.digest-1.p0.t0.${seq}`;

          globalThis.Hologram.sync.lazyTypes = ["MyApp.Task"];

          SyncStream.syncCursor = placeOf(1);

          LocalDatabase.putRow("MyApp.Task", {id: "t-stored", title: "page"});
          LocalDatabase.markCarried("MyApp.Task", "t-stored");

          sinon.stub(Durability, "readBase").resolves({
            cursor: placeOf(rebuildSeq),
            records: [record("t-stored", "stored")],
          });

          await follow();

          // The store moved on to the rebuild after the state was posted.
          Tabs.receive(state(placeOf(1), {writeId: "write-9"}));
          await waitForEventLoop();

          assert.equal(SyncStream.syncCursor, placeOf(rebuildSeq));
          assert.equal(
            LocalDatabase.isRefilled("MyApp.Task", "t-carried"),
            refilled,
          );
          assert.isFalse(LocalDatabase.isRefilled("MyApp.Task", "t-stored"));
        });
      }

      // The leader can have repaired the store over a frame naming no place that nobody was told of,
      // which leaves the place standing. A leader whose store has no write names null.
      for (const named of ["write-2", null]) {
        it(`takes up the store when the group's state names another write at its own place (named: ${named})`, async () => {
          const reading = sinon.stub(Durability, "readBase").resolves({
            cursor: "place-1",
            owner: null,
            records: [record("t-stored", "stored")],
            writeId: "write-3",
          });

          Durability.writeId = "write-1";

          await follow();

          Tabs.receive(state("place-1", {writeId: named}));
          await waitForEventLoop();

          sinon.assert.calledOnceWithExactly(reading, "place-1", "write-1");

          assert.isNull(LocalDatabase.baseRow("MyApp.Task", "t-vouched"));

          assert.deepStrictEqual(
            LocalDatabase.baseRow("MyApp.Task", "t-stored"),
            {id: "t-stored", title: "stored"},
          );

          assert.equal(SyncStream.syncCursor, "place-1");

          // The store's, which can be ahead of the state's.
          assert.equal(Durability.writeId, "write-3");
        });
      }

      // The store's rows were written with its point, which can be behind the one this tab heard.
      it("takes up the store's final point and the numbers its rows wait for", async () => {
        LocalDatabase.raiseFinal(30);

        sinon.stub(Durability, "readBase").resolves({
          cursor: "place-2",
          finalSeq: 10,
          records: [
            {
              ...record("t-stored", "stored"),
              waiting: {numbers: {server_created_seq: 12}, own: true},
            },
          ],
        });

        await follow();

        Tabs.receive(state("place-3"));
        await waitForEventLoop();

        assert.equal(LocalDatabase.finalSeq(), 10);

        assert.deepStrictEqual(
          LocalDatabase.waitingNumbers("MyApp.Task", "t-stored"),
          {numbers: {server_created_seq: 12}, own: true},
        );
      });

      // The rows the stream vouched for go before the store's come in, and a number the page
      // showed for one is final on the server, so it stays where the store holds the same version.
      it("keeps the numbers the page showed for the rows it takes up", async () => {
        LocalDatabase.raiseFinal(10);

        LocalDatabase.putRow(
          "MyApp.Task",
          LocalDatabase.carryNumbers("MyApp.Task", {
            id: "t-stored",
            server_updated_seq: 14,
            title: "vouched",
          }),
        );

        sinon.stub(Durability, "readBase").resolves({
          cursor: "place-2",
          finalSeq: 10,
          records: [
            Object.assign(record("t-stored", "stored"), {
              waiting: {numbers: {server_updated_seq: 14}, own: false},
            }),
          ],
        });

        await follow();

        Tabs.receive(state("place-3"));
        await waitForEventLoop();

        assert.equal(
          LocalDatabase.baseRow("MyApp.Task", "t-stored").title,
          "stored",
        );

        assert.deepStrictEqual(
          LocalDatabase.waitingNumbers("MyApp.Task", "t-stored"),
          {numbers: {}, own: false, shown: {server_updated_seq: 14}},
        );
      });

      it("takes up how far the log went with the store's rows that name it", async () => {
        LocalDatabase.noteLogSeq("MyApp.Task", "t-carried", 5);

        sinon.stub(Durability, "readBase").resolves({
          cursor: "place-2",
          records: [
            Object.assign(record("t-stored", "stored"), {logSeq: 7}),
            record("t-carried", "stored"),
          ],
        });

        await follow();

        Tabs.receive(state("place-3"));
        await waitForEventLoop();

        assert.equal(LocalDatabase.logSeq("MyApp.Task", "t-stored"), 7);
        assert.isNull(LocalDatabase.logSeq("MyApp.Task", "t-carried"));
      });

      // A number a page of another digest of the sync tokens showed says nothing of the stored row.
      it("takes up the store of another digest of the sync tokens without the numbers held", async () => {
        LocalDatabase.adoptSyncTokensDigest("digest-1");
        LocalDatabase.raiseFinal(1000);

        LocalDatabase.putRow(
          "MyApp.Task",
          LocalDatabase.carryNumbers(
            "MyApp.Task",
            {id: "t-stored", server_updated_seq: 1014, title: "vouched"},
            "digest-1",
          ),
        );

        LocalDatabase.putRow("MyApp.Task", {
          id: "t-carried",
          server_created_seq: 900,
          title: "carried",
        });

        LocalDatabase.markCarried("MyApp.Task", "t-carried");

        sinon.stub(Durability, "readBase").resolves({
          cursor: "place-2",
          finalSeq: 10,
          records: [
            Object.assign(record("t-stored", "stored"), {
              waiting: {numbers: {server_updated_seq: 1014}, own: false},
            }),
          ],
          syncTokensDigest: "digest-2",
        });

        await follow();

        Tabs.receive(state("place-3"));
        await waitForEventLoop();

        assert.equal(LocalDatabase.syncTokensDigest(), "digest-2");
        assert.equal(LocalDatabase.finalSeq(), 10);

        assert.isNull(
          LocalDatabase.baseRow("MyApp.Task", "t-carried").server_created_seq,
        );

        assert.deepStrictEqual(
          LocalDatabase.waitingNumbers("MyApp.Task", "t-stored"),
          {numbers: {server_updated_seq: 1014}, own: false},
        );
      });

      for (const [name, held, stored] of [
        ["of the same digest", "digest-1", "digest-1"],
        ["naming no digest", "digest-1", null],
        ["of a digest, with none held,", null, "digest-1"],
      ]) {
        it(`takes up the store ${name} with the numbers the page showed`, async () => {
          LocalDatabase.adoptSyncTokensDigest(held);

          if (held !== null) {
            LocalDatabase.raiseFinal(10);
          }

          LocalDatabase.putRow(
            "MyApp.Task",
            LocalDatabase.carryNumbers(
              "MyApp.Task",
              {id: "t-stored", server_updated_seq: 14, title: "vouched"},
              held,
            ),
          );

          sinon.stub(Durability, "readBase").resolves({
            cursor: "place-2",
            finalSeq: 10,
            records: [
              Object.assign(record("t-stored", "stored"), {
                waiting: {numbers: {server_updated_seq: 14}, own: false},
              }),
            ],
            syncTokensDigest: stored,
          });

          await follow();

          Tabs.receive(state("place-3"));
          await waitForEventLoop();

          assert.equal(LocalDatabase.syncTokensDigest(), "digest-1");

          assert.deepStrictEqual(
            LocalDatabase.waitingNumbers("MyApp.Task", "t-stored"),
            {numbers: {}, own: false, shown: {server_updated_seq: 14}},
          );
        });
      }

      // Before there was a store to read, it took the state's place and swept every row it held.
      it("takes up the store when it holds no place", async () => {
        const reading = sinon.stub(Durability, "readBase").resolves({
          cursor: "place-2",
          records: [record("t-stored", "stored")],
        });

        SyncStream.syncCursor = null;

        await follow();

        Tabs.receive(state("place-2"));
        await waitForEventLoop();

        sinon.assert.calledOnceWithExactly(reading, null, null);
        assert.equal(SyncStream.syncCursor, "place-2");

        assert.deepStrictEqual(
          LocalDatabase.baseRow("MyApp.Task", "t-stored"),
          {
            id: "t-stored",
            title: "stored",
          },
        );
      });

      // A stored record carries only the sets that were filed when it was written.
      it("keeps a set the page filed that the stored row says nothing about", async () => {
        LocalDatabase.replaceFacts("MyApp.Task", "tags", "t-carried", ["g1"]);

        sinon.stub(Durability, "readBase").resolves({
          cursor: "place-2",
          records: [
            {...record("t-carried", "stored"), facts: {labels: ["l1"]}},
          ],
        });

        await follow();

        Tabs.receive(state("place-2"));
        await waitForEventLoop();

        assert.deepStrictEqual(
          [...LocalDatabase.baseTargetIds("MyApp.Task", "tags", "t-carried")],
          ["g1"],
        );

        assert.deepStrictEqual(
          [...LocalDatabase.baseTargetIds("MyApp.Task", "labels", "t-carried")],
          ["l1"],
        );
      });

      // A write made over a value it just took up would otherwise weigh as older than that value.
      it("sees the revisions of the rows it takes up", async () => {
        const revision = Date.now() * 1000 * 2;

        sinon.stub(Durability, "readBase").resolves({
          cursor: "place-2",
          records: [
            {
              facts: {},
              id: "t-stored",
              row: {
                $revisions: {title: revision},
                id: "t-stored",
                title: "stored",
              },
              type: "MyApp.Task",
            },
          ],
        });

        await follow();

        try {
          Tabs.receive(state("place-2"));
          await waitForEventLoop();

          assert.isAbove(Clock.stamp(), revision);
        } finally {
          Clock.reset();
        }
      });

      it("takes a set the stored row names over the one the page filed", async () => {
        LocalDatabase.replaceFacts("MyApp.Task", "tags", "t-carried", ["g1"]);

        sinon.stub(Durability, "readBase").resolves({
          cursor: "place-2",
          records: [{...record("t-carried", "stored"), facts: {tags: ["g2"]}}],
        });

        await follow();

        Tabs.receive(state("place-2"));
        await waitForEventLoop();

        assert.deepStrictEqual(
          [...LocalDatabase.baseTargetIds("MyApp.Task", "tags", "t-carried")],
          ["g2"],
        );
      });

      // Another user's tab filled the store since: one store serves every user of the browser,
      // each in a group of their own, and nothing in this tab's group would ever bring it there.
      it("leaves the group when another user's tab filled the store", async () => {
        sinon.stub(Durability, "readBase").resolves({
          cursor: "place-2",
          owner: "u2",
          records: [record("t-stored", "stored")],
        });

        const detaching = sinon.stub(Durability, "detach");
        const disowning = sinon.stub(Batches, "disown");

        await follow();

        Tabs.receive(state("place-2"));
        await waitForEventLoop();

        assert.isNull(LocalDatabase.baseRow("MyApp.Task", "t-stored"));
        assert.isNull(Tabs.name);
        assert.isTrue(detaching.calledOnce);
        assert.isTrue(disowning.calledOnce);
        assert.isNull(SyncStream.syncCursor);
      });

      // A frame gave it the place the state names, so the place alone would send it nowhere, and
      // the state would mark everything complete over rows it never got.
      it("goes back to the store on a state, when its restore found another user's", async () => {
        const reading = sinon.stub(Durability, "readBase").resolves({
          cursor: "place-2",
          owner: "u2",
          records: [record("t-stored", "stored")],
        });

        sinon.stub(Durability, "detach");
        sinon.stub(Batches, "disown");

        const group = nextGroup();

        await holdLeaderLock(group);
        await Tabs.join(group, {onLead: () => {}});

        Tabs.ready(true);

        SyncStream.syncCursor = "place-2";

        Tabs.receive(state("place-2"));
        await waitForEventLoop();

        sinon.assert.calledOnce(reading);
        sinon.assert.notCalled(LocalDatabase.markAllSynced);
        assert.isNull(Tabs.name);
      });

      it("passes over a marker until the group has said what its foreign read means", async () => {
        const marker = {cursor: "place-9", scope: "all"};
        const resync = {reason: "somebody else is logged in"};
        const group = nextGroup();

        await holdLeaderLock(group);
        await Tabs.join(group, {onLead: () => {}});

        Tabs.ready(true);

        Tabs.receive({event: "synced", frame: marker, kind: "frame"});

        sinon.assert.notCalled(SyncStream.receiveFrame);

        Tabs.receive({event: "sync_resync", frame: resync, kind: "frame"});
        Tabs.receive({event: "synced", frame: marker, kind: "frame"});

        sinon.assert.calledTwice(SyncStream.receiveFrame);
        sinon.assert.calledWithExactly(
          SyncStream.receiveFrame.firstCall,
          "sync_resync",
          resync,
          false,
        );
        sinon.assert.calledWithExactly(
          SyncStream.receiveFrame.secondCall,
          "synced",
          marker,
          false,
        );
      });

      // Leading from a place it never held, it would be told only what changed since.
      it("holds no place a frame names until the group has said what its foreign read means", async () => {
        SyncStream.receiveFrame.callsFake(() => {
          SyncStream.syncCursor = "place-9";
        });

        const group = nextGroup();

        await holdLeaderLock(group);
        await Tabs.join(group, {onLead: () => {}});

        Tabs.ready(true);

        Tabs.receive({
          event: "sync_deltas",
          frame: {cursor: "place-9", deltas: {}},
          kind: "frame",
        });

        assert.isNull(SyncStream.syncCursor);
      });

      // The place names rows this tab never took up, so it says nothing of a whole pot here.
      it("files a saved count after dropping the place a frame named in a tab that read a foreign store", async () => {
        SyncStream.receiveFrame.callsFake(() => {
          SyncStream.syncCursor = "place-9";
        });

        const group = nextGroup();

        await holdLeaderLock(group);
        await Tabs.join(group, {onLead: () => {}});

        Tabs.ready(true);

        Tabs.receive({
          event: "sync_deltas",
          frame: {cursor: "place-9", deltas: {}},
          kind: "frame",
        });

        LocalDatabase.restoreCountEntries([["a/count/", 42, ["MyApp.Task"]]]);

        assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 42});
      });

      // The leader refused that store too, so the whole fill reaches this tab as frames.
      it("stays in the group when a start-over comes before the state", async () => {
        const reading = sinon.stub(Durability, "readBase");

        const group = nextGroup();

        await holdLeaderLock(group);
        await Tabs.join(group, {onLead: () => {}});

        Tabs.ready(true);

        Tabs.receive({
          event: "sync_resync",
          frame: {reason: "somebody else is logged in"},
          kind: "frame",
        });

        Tabs.receive(state(null, {completeness: {all: false, types: []}}));
        await waitForEventLoop();

        sinon.assert.notCalled(reading);
        assert.equal(Tabs.name, group);
      });

      // Leading from nowhere would clear and fill another user's store.
      it("leaves the group when another user's tab filled the store, though handed the lead", async () => {
        let read;

        sinon
          .stub(Durability, "readBase")
          .returns(new Promise((resolve) => (read = resolve)));

        sinon.stub(Durability, "detach");

        const disowning = sinon.stub(Batches, "disown");
        const led = sinon.spy();
        const {group, release} = await follow({onLead: led});

        Tabs.receive(state("place-2"));

        release();
        await waitForEventLoop();

        // Handed the lead while it reads, or this would be a follower leaving.
        assert.isTrue(Tabs.leader);
        assert.isTrue(Tabs.takingLead);

        read({cursor: "place-2", owner: "u2", records: []});
        await waitForEventLoop();

        assert.isFalse(led.called);
        assert.isTrue(disowning.calledOnce);
        assert.isTrue(await isLockFree(group));
      });

      it("takes up the store its own user's group filled, when signed in", async () => {
        const actor = LocalDatabase.actorKey;

        LocalDatabase.actorKey = "u1";

        sinon.stub(Durability, "readBase").resolves({
          cursor: "place-2",
          owner: "u1",
          records: [record("t-stored", "stored")],
        });

        try {
          await follow();

          Tabs.receive(state("place-2"));
          await waitForEventLoop();

          assert.deepStrictEqual(
            LocalDatabase.baseRow("MyApp.Task", "t-stored"),
            {
              id: "t-stored",
              title: "stored",
            },
          );

          assert.equal(SyncStream.syncCursor, "place-2");
        } finally {
          LocalDatabase.actorKey = actor;
        }
      });

      // A stored frame can have landed a batch this tab holds unlanded: promoted again over the
      // rows just taken up, a moved counter would count twice.
      it("takes the landed marks of the batches it holds from the store", async () => {
        Batches.adopt([
          {
            actorKey: null,
            seq: 7,
            syncedWriteIndexes: [],
            writes: [
              {
                entity_id: "t-stored",
                entity_type: "MyApp.Task",
                op: "delete",
                stamp: 1,
              },
            ],
          },
        ]);

        sinon.stub(Durability, "readBase").resolves({
          cursor: "place-2",
          landed: [{seq: 7, syncedWriteIndexes: [0]}],
          owner: null,
          records: [record("t-stored", "stored")],
        });

        try {
          await follow();

          Tabs.receive(state("place-2"));
          await waitForEventLoop();

          assert.isTrue(Batches.pending[0].isLanded(0));
        } finally {
          Batches.reset();
        }
      });

      // The tab before moved a counter from 1 to 2, stored the frame and the batch's landed mark,
      // and closed before posting either. This tab holds the batch unlanded and the counter at 1,
      // takes up the store, then takes the lead, and the server confirms the batch it sends again.
      it("moves a counter the store already holds moved only once, when it takes the lead after reading the store", async () => {
        globalThis.Hologram.sync.model["MyApp.Task"] = {
          attributes: {count: "integer", id: "id"},
          enumValues: {},
          relationships: {},
          serverOnly: [],
        };

        Model.reset();

        sinon.stub(Batches, "flush");

        LocalDatabase.putRow("MyApp.Task", {
          $revisions: {},
          count: 1,
          id: "t1",
        });

        Batches.adopt([
          {
            actorKey: null,
            seq: 7,
            syncedWriteIndexes: [],
            writes: [
              {
                attribute_ops: {count: {increment: 1}},
                entity_id: "t1",
                entity_type: "MyApp.Task",
                op: "update",
                stamp: 1_756_100_000_123_000,
              },
            ],
          },
        ]);

        let read;

        sinon
          .stub(Durability, "readBase")
          .returns(new Promise((resolve) => (read = resolve)));

        const led = sinon.spy();

        try {
          const {release} = await follow({onLead: led});

          Tabs.receive(state("place-2"));

          release();
          await waitForEventLoop();

          read({
            cursor: "place-2",
            landed: [{seq: 7, syncedWriteIndexes: [0]}],
            owner: null,
            records: [
              {
                facts: {},
                id: "t1",
                row: {$revisions: {}, count: 2, id: "t1"},
                type: "MyApp.Task",
              },
            ],
          });

          await waitForEventLoop();

          assert.isTrue(led.calledOnce);

          const promoting = sinon.spy(Overlay, "promote");

          Batches.settle(7, {
            overridden_values: {},
            replacement_values: {},
            status: "confirmed",
          });

          // The stored rows already say 2, so the count alone would pass with the batch lost.
          sinon.assert.calledOnce(promoting);

          const [promoted] = promoting.firstCall.args;

          assert.equal(promoted.seq, 7);
          assert.isTrue(promoted.isLanded(0));
          assert.deepStrictEqual(Batches.pending, []);

          assert.equal(LocalDatabase.baseRow("MyApp.Task", "t1").count, 2);
        } finally {
          Batches.reset();
          Clock.reset();
          Model.reset();
        }
      });

      // A completeness claim judges it: the server may no longer send it. So the read leaves it,
      // and the real claim, not a stand-in, is what takes it away.
      it("keeps a row only the page carried, still carried, until a completeness claim", async () => {
        LocalDatabase.markAllSynced.restore();
        LocalDatabase.markTypesSynced.restore();

        const reading = sinon.stub(Durability, "readBase").resolves({
          cursor: "place-2",
          records: [record("t-stored", "stored")],
        });

        await follow();

        Tabs.receive(
          state("place-2", {
            completeness: {all: false, types: []},
            synced: [],
          }),
        );

        await waitForEventLoop();

        assert.deepStrictEqual(
          LocalDatabase.baseRow("MyApp.Task", "t-carried"),
          {
            id: "t-carried",
            title: "page",
          },
        );

        assert.deepStrictEqual(LocalDatabase.carriedEntries(), [
          ["MyApp.Task", "t-carried"],
        ]);

        Tabs.receive(state("place-2"));
        await waitForEventLoop();

        // At the place it already holds, so the claim is taken without another read.
        sinon.assert.calledOnce(reading);

        assert.isNull(LocalDatabase.baseRow("MyApp.Task", "t-carried"));
        assert.deepStrictEqual(LocalDatabase.carriedEntries(), []);

        assert.deepStrictEqual(
          LocalDatabase.baseRow("MyApp.Task", "t-stored"),
          {
            id: "t-stored",
            title: "stored",
          },
        );
      });

      it("holds what arrives while it reads the store, and replays it after", async () => {
        let read;

        sinon
          .stub(Durability, "readBase")
          .returns(new Promise((resolve) => (read = resolve)));

        const seen = [];

        let arrived;

        const hasArrived = new Promise((resolve) => {
          arrived = resolve;
        });

        const {group} = await follow({
          onMessage: (message) => {
            seen.push(message.kind);

            if (message.kind === "barrier") {
              arrived();
            } else {
              Tabs.receive(message);
            }
          },
        });

        const other = sibling(group);

        other.postMessage(state("place-2"));
        other.postMessage({event: "sync_deltas", frame: {}, kind: "frame"});
        other.postMessage({kind: "barrier"});

        await hasArrived;

        assert.deepStrictEqual(seen, ["state", "barrier"]);
        assert.isFalse(SyncStream.receiveFrame.called);

        read({cursor: "place-2", records: []});
        await waitForEventLoop();

        assert.deepStrictEqual(seen, ["state", "barrier", "frame"]);
        sinon.assert.calledOnceWithExactly(
          SyncStream.receiveFrame,
          "sync_deltas",
          {},
          false,
        );
      });

      it("keeps its rows when the store names its own place", async () => {
        sinon
          .stub(Durability, "readBase")
          .resolves({cursor: "place-1", records: null});

        await follow();

        Tabs.receive(state("place-2"));
        await waitForEventLoop();

        assert.deepStrictEqual(
          LocalDatabase.baseRow("MyApp.Task", "t-vouched"),
          {
            id: "t-vouched",
            title: "held",
          },
        );

        assert.equal(SyncStream.syncCursor, "place-1");
        assert.isFalse(rendering.called);
        sinon.assert.calledOnce(LocalDatabase.markAllSynced);
      });

      // The leader cleared it to start over: completeness claimed over rows that are going would
      // sweep the ones the refill is about to confirm.
      it("takes no place or completeness when the store names none", async () => {
        sinon
          .stub(Durability, "readBase")
          .resolves({cursor: null, records: null});

        await follow();

        Tabs.receive(state("place-2", {stopReason: "data_model_digest"}));
        await waitForEventLoop();

        assert.equal(SyncStream.syncCursor, "place-1");
        sinon.assert.notCalled(LocalDatabase.markAllSynced);
        sinon.assert.notCalled(LocalDatabase.markTypesSynced);

        sinon.assert.calledOnceWithExactly(
          SyncStream.receiveFrame,
          "sync_reload",
          {
            reason: "data_model_digest",
          },
        );
      });

      // Nothing says which rows stand at the group's place, and the next frame naming one would
      // hand it over anyway - so it leaves, as a tab whose store cannot be read at boot does.
      it("leaves the group when the store cannot be read", async () => {
        sinon.stub(Durability, "readBase").resolves(null);

        const detaching = sinon.stub(Durability, "detach");
        const disowning = sinon.stub(Batches, "disown");
        const reconnecting = sinon.stub(Sse, "reconnect");
        const asking = sinon.stub(Replica, "requestOwn");
        const wasStarted = Sse.isStarted;

        Sse.isStarted = true;

        try {
          await follow();

          Tabs.receive(state("place-2"));
          await waitForEventLoop();

          assert.isNull(Tabs.name);
          assert.isTrue(Tabs.leader);
          assert.isTrue(detaching.calledOnce);
          assert.isTrue(disowning.calledOnce);
          assert.isTrue(asking.calledOnce);

          // A stream of its own, greeting the server from nowhere: the place it holds is in doubt.
          assert.isTrue(reconnecting.calledOnce);

          assert.isNull(SyncStream.syncCursor);
          sinon.assert.notCalled(LocalDatabase.markAllSynced);
        } finally {
          Sse.isStarted = wasStarted;
        }
      });

      // Told after leaving, the message would go nowhere, and the group's leader would send the
      // write only when something else woke it.
      it("leaves the group only once the writes it is still saving are told to the group", async () => {
        let saved;

        sinon.stub(Durability, "readBase").resolves(null);
        sinon.stub(Durability, "detach");
        sinon.stub(Batches, "disown");

        const saving = sinon
          .stub(Batches, "recorded")
          .returns(new Promise((resolve) => (saved = resolve)));

        await follow();

        Tabs.receive(state("place-2"));
        await waitForEventLoop();

        assert.isTrue(saving.calledOnce);
        assert.isNotNull(Tabs.name);

        saved();
        await waitForEventLoop();

        assert.isNull(Tabs.name);
      });

      // What it holds is its own by then, batches included, and leaving again would drop them.
      it("leaves alone a tab that left the group while its writes were being saved", async () => {
        let saved;

        sinon.stub(Durability, "readBase").resolves(null);

        const detaching = sinon.stub(Durability, "detach");
        const disowning = sinon.stub(Batches, "disown");

        sinon
          .stub(Batches, "recorded")
          .returns(new Promise((resolve) => (saved = resolve)));

        await follow();

        Tabs.receive(state("place-2"));
        await waitForEventLoop();

        await Tabs.leave();

        saved();
        await waitForEventLoop();

        assert.isTrue(Tabs.leader);
        assert.isFalse(detaching.called);
        assert.isFalse(disowning.called);
      });

      describe("declaring lazy types", () => {
        const PRODUCT = "MyApp.Product";

        let originalSync;

        beforeEach(() => {
          originalSync = globalThis.Hologram.sync;
          globalThis.Hologram.sync = {...originalSync, lazyTypes: [PRODUCT]};
        });

        afterEach(() => {
          globalThis.Hologram.sync = originalSync;
        });

        // The server stopped the leader over its lazy types, and the types its group counts whole
        // aren't the ones this tab does.
        it("leaves the group, and takes no claim, when the leader declares others", async () => {
          const detaching = sinon.stub(Durability, "detach");
          const disowning = sinon.stub(Batches, "disown");

          await follow();

          Tabs.receive(
            state("place-1", {lazyTypes: [], stopReason: "sync_mode"}),
          );

          await waitForEventLoop();

          assert.isNull(Tabs.name);
          sinon.assert.notCalled(SyncStream.receiveFrame);
          assert.isNull(SyncStream.syncCursor);
          assert.isTrue(detaching.calledOnce);
          assert.isTrue(disowning.calledOnce);
          sinon.assert.notCalled(LocalDatabase.markAllSynced);
        });

        // Its place was over the other lazy types, under which a type it syncs whole can be partial.
        it("files a saved count after leaving a leader that declares others", async () => {
          sinon.stub(Durability, "detach");
          sinon.stub(Batches, "disown");

          await follow();

          Tabs.receive(state("place-1", {lazyTypes: []}));
          await waitForEventLoop();

          LocalDatabase.restoreCountEntries([["a/count/", 42, ["MyApp.Task"]]]);

          assert.isNull(Tabs.name);
          assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 42});
        });

        it("leaves only once the writes it is still saving are told to the group", async () => {
          let saved;

          sinon.stub(Durability, "detach");
          sinon.stub(Batches, "disown");

          sinon
            .stub(Batches, "recorded")
            .returns(new Promise((resolve) => (saved = resolve)));

          await follow();

          Tabs.receive(state("place-1", {lazyTypes: []}));
          await waitForEventLoop();

          assert.isNotNull(Tabs.name);

          saved();
          await waitForEventLoop();

          assert.isNull(Tabs.name);
        });

        it("leaves alone a tab that left while its writes were being saved", async () => {
          let saved;

          const detaching = sinon.stub(Durability, "detach");

          sinon
            .stub(Batches, "recorded")
            .returns(new Promise((resolve) => (saved = resolve)));

          await follow();

          Tabs.receive(state("place-1", {lazyTypes: []}));

          await Tabs.leave();

          saved();
          await waitForEventLoop();

          assert.isFalse(detaching.called);
        });

        // A write that fails while it waits lets the store go, and the group with it. The place was
        // over the other lazy types all the same.
        it("files a saved count when its store goes while it waits to leave a leader that declares others", async () => {
          sinon.stub(Durability, "detach");
          sinon.stub(Batches, "disown");
          sinon.stub(Batches, "recorded").returns(new Promise(() => {}));

          await follow();

          Tabs.receive(state("place-1", {lazyTypes: []}));
          await waitForEventLoop();

          await Tabs.dissolve();

          LocalDatabase.restoreCountEntries([["a/count/", 42, ["MyApp.Task"]]]);

          assert.isNull(SyncStream.syncCursor);
          assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 42});
        });

        it("takes the identity and the model the state names, though nothing else", async () => {
          sinon.stub(Durability, "detach");
          sinon.stub(Batches, "disown");

          const adopting = sinon.spy(Replica, "adopt");
          const noting = sinon.spy(SyncStream, "noteServedModel");
          const replica = {id: "r-group", token: "statement-group"};

          await follow();

          Tabs.receive(
            state("place-1", {
              lazyTypes: [],
              replica,
              servedDataModelDigest: "b7e1d4",
            }),
          );

          sinon.assert.calledOnceWithExactly(adopting, replica);
          sinon.assert.calledOnceWithExactly(noting, "b7e1d4");
        });

        // Takes what the tab hears, and a promise that a message nothing acts on is in: a channel
        // keeps one sender's order, so once it is, the tab holds what was said before it.
        const hearing = () => {
          let arrived;

          const hasHeard = new Promise((resolve) => {
            arrived = resolve;
          });

          const onMessage = (message) => {
            if (message.kind === "barrier") {
              arrived();
            } else {
              Tabs.receive(message);
            }
          };

          return {hasHeard, onMessage};
        };

        // A lead granted while the tab started has it replay the state as the tab that leads.
        it("stays, and takes no claim, when it leads by now", async () => {
          const group = nextGroup();
          const release = await holdLeaderLock(group);

          const heard = hearing();
          const led = sinon.spy();

          await Tabs.join(group, {
            onLead: led,
            onMessage: heard.onMessage,
          });

          const channel = sibling(group);

          channel.postMessage(
            state("place-1", {lazyTypes: [], stopReason: "sync_mode"}),
          );

          channel.postMessage({kind: "barrier"});
          await heard.hasHeard;

          release();
          await waitForEventLoop();

          assert.isTrue(Tabs.leader);
          assert.isFalse(led.called);

          Tabs.ready();
          await waitForEventLoop();

          assert.isTrue(led.calledOnce);
          assert.isNotNull(Tabs.name);
          assert.isTrue(Tabs.leader);
          sinon.assert.notCalled(SyncStream.receiveFrame);
          assert.equal(SyncStream.syncCursor, "place-1");
          sinon.assert.notCalled(LocalDatabase.markAllSynced);
        });

        it("leaves, and takes nothing said after, when it heard the state while starting", async () => {
          sinon.stub(Durability, "detach");
          sinon.stub(Batches, "disown");

          const group = nextGroup();

          const heard = hearing();

          await holdLeaderLock(group);

          await Tabs.join(group, {
            onLead: () => {},
            onMessage: heard.onMessage,
          });

          const channel = sibling(group);

          channel.postMessage(state("place-1", {lazyTypes: []}));
          channel.postMessage({event: "deltas", frame: {}, kind: "frame"});
          channel.postMessage({kind: "barrier"});

          await heard.hasHeard;

          Tabs.ready();
          await waitForEventLoop();

          assert.isNull(Tabs.name);
          sinon.assert.notCalled(SyncStream.receiveFrame);
        });

        // Told before the state, which a tab that has just joined has yet to hear.
        it("passes over a marker and a stop of a leader that declares others", async () => {
          const receiving = SyncStream.receiveFrame;

          await follow();

          for (const event of ["sync_reload", "synced"]) {
            Tabs.receive({event, frame: {}, kind: "frame", lazyTypes: []});
          }

          sinon.assert.notCalled(receiving);

          Tabs.receive({
            event: "sync_reload",
            frame: {},
            kind: "frame",
            lazyTypes: [PRODUCT],
          });

          sinon.assert.calledOnce(receiving);
        });

        // Its rows can be partial here, so the place its frame named is no whole pot.
        it("files a saved count after a resync of a leader that declares others, over the place its frame named", async () => {
          SyncStream.receiveFrame.restore();

          await follow();

          Tabs.receive({
            event: "sync_deltas",
            frame: {applied_seq: null, cursor: "place-9", deltas: {}},
            kind: "frame",
            lazyTypes: [],
          });

          Tabs.receive({
            event: "sync_resync",
            frame: {reason: "retention"},
            kind: "frame",
            lazyTypes: [],
          });

          LocalDatabase.restoreCountEntries([["a/count/", 42, ["MyApp.Task"]]]);

          assert.isNull(SyncStream.syncCursor);
          assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 42});
        });

        it("skips a saved count not held after a resync of a leader that declares the same, over the place its frame named", async () => {
          SyncStream.receiveFrame.restore();

          await follow();

          Tabs.receive({
            event: "sync_deltas",
            frame: {applied_seq: null, cursor: "place-9", deltas: {}},
            kind: "frame",
            lazyTypes: [PRODUCT],
          });

          Tabs.receive({
            event: "sync_resync",
            frame: {reason: "retention"},
            kind: "frame",
            lazyTypes: [PRODUCT],
          });

          LocalDatabase.restoreCountEntries([["a/count/", 42, ["MyApp.Task"]]]);

          assert.deepStrictEqual(LocalDatabase.syncCounts, {});
        });

        // Only a marker and a stop hold for the leader's types alone. The rows of any other frame
        // are applied, as no whole pot here.
        it("applies any other frame of a leader that declares others, as no whole pot", async () => {
          const receiving = SyncStream.receiveFrame;

          await follow();

          for (const event of ["sync_deltas", "sync_resync", "sync_rules"]) {
            Tabs.receive({event, frame: {}, kind: "frame", lazyTypes: []});
          }

          Tabs.receive({
            event: "sync_deltas",
            frame: {},
            kind: "frame",
            lazyTypes: [PRODUCT],
          });

          assert.deepStrictEqual(
            receiving.args.map(([event, , ownLazyTypes]) => [
              event,
              ownLazyTypes,
            ]),
            [
              ["sync_deltas", false],
              ["sync_resync", false],
              ["sync_rules", false],
              ["sync_deltas", true],
            ],
          );
        });

        it("names the types it declares in its own state", () => {
          const posting = sinon.stub(Tabs, "post");

          Tabs.postState();

          assert.deepStrictEqual(posting.firstCall.args[0].lazyTypes, [
            PRODUCT,
          ]);
        });

        // Leaving would let go of the lock, and nobody would send the queue.
        it("starts over in place of leaving when handed the lead meanwhile", async () => {
          let saved;

          const detaching = sinon.stub(Durability, "detach");

          sinon
            .stub(Batches, "recorded")
            .returns(new Promise((resolve) => (saved = resolve)));

          const led = sinon.spy();
          const {release} = await follow({onLead: led});

          Tabs.receive(state("place-1", {lazyTypes: []}));

          release();
          await waitForEventLoop();

          saved();
          await waitForEventLoop();

          assert.isNotNull(Tabs.name);
          assert.isTrue(Tabs.leader);
          assert.isTrue(led.calledOnce);
          assert.isNull(SyncStream.syncCursor);
          assert.isFalse(detaching.called);
        });

        it("files a saved count after starting over in place of leaving", async () => {
          let saved;

          sinon.stub(Durability, "detach");

          sinon
            .stub(Batches, "recorded")
            .returns(new Promise((resolve) => (saved = resolve)));

          const {release} = await follow();

          Tabs.receive(state("place-1", {lazyTypes: []}));

          release();
          await waitForEventLoop();

          saved();
          await waitForEventLoop();

          LocalDatabase.restoreCountEntries([["a/count/", 42, ["MyApp.Task"]]]);

          assert.isTrue(Tabs.leader);
          assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 42});
        });

        it("takes the state of a leader that declares the same", async () => {
          await follow();

          Tabs.receive(state("place-1", {lazyTypes: [PRODUCT]}));

          assert.isNotNull(Tabs.name);
          sinon.assert.calledOnce(LocalDatabase.markAllSynced);
        });

        it("takes the state of an earlier build, which names none", async () => {
          await follow();

          Tabs.receive(state("place-1"));

          assert.isNotNull(Tabs.name);
          sinon.assert.calledOnce(LocalDatabase.markAllSynced);
        });
      });

      // A server of another model serves only the types the leader's greeting names, so the
      // group's stream can lack every row of a type this tab syncs.
      describe("syncing types the leader's stream doesn't serve", () => {
        const NOTE = "MyApp.Note";
        const TASK = "MyApp.Task";

        let originalSync;

        beforeEach(() => {
          originalSync = globalThis.Hologram.sync;

          globalThis.Hologram.sync = {
            ...originalSync,
            dataModelDigest: "model-a",
            syncedTypes: [NOTE, TASK],
          };
        });

        afterEach(() => {
          globalThis.Hologram.sync = originalSync;
        });

        // A leader whose bundle syncs fewer types, behind a server of another model.
        const unserving = (cursor, extra = {}) =>
          state(cursor, {
            completeness: {all: true, types: [TASK]},
            lazyTypes: [],
            servedDataModelDigest: "model-b",
            syncedTypes: [TASK],
            ...extra,
          });

        const frame = (event, body, syncedTypes = [TASK]) => ({
          event,
          frame: {data_model_digest: "model-b", ...body},
          kind: "frame",
          lazyTypes: [],
          syncedTypes,
        });

        // Takes what the tab hears, and a promise that a message nothing acts on is in: a channel
        // keeps one sender's order, so once it is, the tab holds what was said before it.
        const hearing = () => {
          let arrived;

          const hasHeard = new Promise((resolve) => {
            arrived = resolve;
          });

          const onMessage = (message) => {
            if (message.kind === "barrier") {
              arrived();
            } else {
              Tabs.receive(message);
            }
          };

          return {hasHeard, onMessage};
        };

        it("leaves the group, and takes no claim, when the state names another model and fewer types", async () => {
          const detaching = sinon.stub(Durability, "detach");
          const disowning = sinon.stub(Batches, "disown");

          await follow();

          Tabs.receive(unserving("place-1", {stopReason: "data_model_digest"}));

          await waitForEventLoop();

          assert.isNull(Tabs.name);
          assert.isNull(SyncStream.syncCursor);
          assert.isTrue(detaching.calledOnce);
          assert.isTrue(disowning.calledOnce);
          sinon.assert.notCalled(SyncStream.receiveFrame);
          sinon.assert.notCalled(LocalDatabase.markAllSynced);
          sinon.assert.notCalled(LocalDatabase.markTypesSynced);
        });

        // A server of this bundle's model serves its own list, whatever the greeting names.
        it("takes the state when it names this bundle's model, whatever types it names", async () => {
          await follow();

          Tabs.receive(
            unserving("place-1", {servedDataModelDigest: "model-a"}),
          );

          assert.isNotNull(Tabs.name);
          sinon.assert.calledOnce(LocalDatabase.markAllSynced);
        });

        it("takes the state of a leader that syncs every type this tab does, across models", async () => {
          await follow();

          Tabs.receive(
            unserving("place-1", {syncedTypes: ["MyApp.Product", TASK, NOTE]}),
          );

          assert.isNotNull(Tabs.name);
          sinon.assert.calledOnce(LocalDatabase.markAllSynced);
        });

        // A tab of an earlier build isn't known to sync them.
        it("leaves the group when the state names no types, across models", async () => {
          sinon.stub(Durability, "detach");
          sinon.stub(Batches, "disown");

          await follow();

          Tabs.receive(unserving("place-1", {syncedTypes: undefined}));
          await waitForEventLoop();

          assert.isNull(Tabs.name);
          sinon.assert.notCalled(LocalDatabase.markAllSynced);
        });

        it("takes the state across models when this bundle syncs no types", async () => {
          globalThis.Hologram.sync = {
            ...originalSync,
            dataModelDigest: "model-a",
          };

          await follow();

          Tabs.receive(unserving("place-1"));

          assert.isNotNull(Tabs.name);
          sinon.assert.calledOnce(LocalDatabase.markAllSynced);
        });

        it("takes a state naming no types across models when this bundle's list is empty", async () => {
          globalThis.Hologram.sync = {
            ...originalSync,
            dataModelDigest: "model-a",
            syncedTypes: [],
          };

          await follow();

          Tabs.receive(unserving("place-1", {syncedTypes: undefined}));

          assert.isNotNull(Tabs.name);
          sinon.assert.calledOnce(LocalDatabase.markAllSynced);
        });

        // Its place was over the leader's types, under which a type this tab syncs can be missing.
        it("files a saved count after leaving", async () => {
          sinon.stub(Durability, "detach");
          sinon.stub(Batches, "disown");

          await follow();

          Tabs.receive(unserving("place-1"));
          await waitForEventLoop();

          LocalDatabase.restoreCountEntries([["a/count/", 42, [TASK]]]);

          assert.isNull(Tabs.name);
          assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 42});
        });

        it("files a saved count when its store goes while it waits to leave", async () => {
          sinon.stub(Durability, "detach");
          sinon.stub(Batches, "disown");
          sinon.stub(Batches, "recorded").returns(new Promise(() => {}));

          await follow();

          Tabs.receive(unserving("place-1"));
          await waitForEventLoop();

          await Tabs.dissolve();

          LocalDatabase.restoreCountEntries([["a/count/", 42, [TASK]]]);

          assert.isNull(SyncStream.syncCursor);
          assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 42});
        });

        // A tab applies frames before it asks for the state, and the frame's model can be what
        // says the stream is another model's.
        it("passes over a marker of such a leader, and leaves", async () => {
          sinon.stub(Durability, "detach");
          sinon.stub(Batches, "disown");

          await follow();

          Tabs.receive(frame("synced", {scope: "all"}));
          await waitForEventLoop();

          sinon.assert.notCalled(SyncStream.receiveFrame);
          assert.isNull(Tabs.name);
          assert.equal(SyncStream.servedDataModelDigest, "model-b");
        });

        it("applies rows of such a leader as no whole pot, and leaves", async () => {
          sinon.stub(Durability, "detach");
          sinon.stub(Batches, "disown");

          await follow();

          const deltas = frame("sync_deltas", {cursor: "place-9", deltas: {}});

          Tabs.receive(deltas);
          await waitForEventLoop();

          sinon.assert.calledOnceWithExactly(
            SyncStream.receiveFrame,
            "sync_deltas",
            {...deltas.frame, cursor: null, final_seq: null},
            false,
          );

          assert.isNull(Tabs.name);
        });

        for (const [what, place, kept] of [
          [
            "keeps the answers of a page only such a leader has reached",
            "40",
            true,
          ],
          [
            "drops the answers of a page its own place has reached",
            "50",
            false,
          ],
        ]) {
          it(`${what}, and leaves`, async () => {
            sinon.stub(Durability, "detach");
            sinon.stub(Batches, "disown");
            SyncStream.receiveFrame.callThrough();

            await follow();

            LocalDatabase.adoptSyncTokensDigest("digest-1");
            SyncStream.syncCursor = null;
            fileAnswer();
            SyncStream.syncCursor = `${place}.0.0.0.0.0.0`;
            SyncStream.placeIsWhole = true;

            Tabs.receive(
              frame("sync_deltas", {
                applied_seq: null,
                cursor: "60.0.0.0.0.0.0",
                deltas: {},
                final_seq: 60,
                sync_tokens_digest: "digest-1",
              }),
            );

            await waitForEventLoop();

            assert.isNull(Tabs.name);
            assert.equal(LocalDatabase.queryState("a_query") !== null, kept);
          });
        }

        it("applies a start-over for somebody else of such a leader before leaving", async () => {
          sinon.stub(Durability, "detach");
          sinon.stub(Batches, "disown");

          let placeApplied;

          SyncStream.receiveFrame.callsFake(() => {
            placeApplied = SyncStream.syncCursor;
          });

          await follow();

          const resync = frame("sync_resync", {reason: "identity"});

          Tabs.receive(resync);

          sinon.assert.calledOnceWithExactly(
            SyncStream.receiveFrame,
            "sync_resync",
            resync.frame,
            false,
          );

          // Leaving drops the place, which was still held when the frame went in.
          assert.equal(placeApplied, "place-1");

          await waitForEventLoop();

          assert.isNull(Tabs.name);
        });

        it("applies the frames of a leader behind a server of this bundle's model as before", async () => {
          await follow();

          for (const event of ["synced", "sync_deltas"]) {
            Tabs.receive({
              ...frame(event, {}),
              frame: {data_model_digest: "model-a"},
            });
          }

          await waitForEventLoop();

          assert.deepStrictEqual(
            SyncStream.receiveFrame.args.map(([event, , whole]) => [
              event,
              whole,
            ]),
            [
              ["synced", true],
              ["sync_deltas", true],
            ],
          );

          assert.isNotNull(Tabs.name);
        });

        it("leaves on a frame it held while starting, and takes nothing said after", async () => {
          sinon.stub(Durability, "detach");
          sinon.stub(Batches, "disown");

          const group = nextGroup();
          const heard = hearing();

          await holdLeaderLock(group);

          await Tabs.join(group, {
            onLead: () => {},
            onMessage: heard.onMessage,
          });

          const channel = sibling(group);

          channel.postMessage(frame("sync_deltas", {deltas: {}}));
          channel.postMessage(frame("sync_deltas", {deltas: {}}));
          channel.postMessage({kind: "barrier"});

          await heard.hasHeard;

          Tabs.ready();
          await waitForEventLoop();

          assert.isNull(Tabs.name);
          sinon.assert.calledOnce(SyncStream.receiveFrame);
        });

        it("leaves, and takes nothing said after, when it heard the state while starting", async () => {
          sinon.stub(Durability, "detach");
          sinon.stub(Batches, "disown");

          const group = nextGroup();
          const heard = hearing();

          await holdLeaderLock(group);

          await Tabs.join(group, {
            onLead: () => {},
            onMessage: heard.onMessage,
          });

          const channel = sibling(group);

          channel.postMessage(unserving("place-1"));
          channel.postMessage(frame("sync_deltas", {deltas: {}}));
          channel.postMessage({kind: "barrier"});

          await heard.hasHeard;

          Tabs.ready();
          await waitForEventLoop();

          assert.isNull(Tabs.name);
          sinon.assert.notCalled(SyncStream.receiveFrame);
        });

        // Leaving would let go of the lock, and nobody would send the queue.
        it("starts over in place of leaving when handed the lead meanwhile", async () => {
          let saved;

          const detaching = sinon.stub(Durability, "detach");

          sinon
            .stub(Batches, "recorded")
            .returns(new Promise((resolve) => (saved = resolve)));

          const led = sinon.spy();
          const {release} = await follow({onLead: led});

          Tabs.receive(unserving("place-1"));

          release();
          await waitForEventLoop();

          saved();
          await waitForEventLoop();

          assert.isNotNull(Tabs.name);
          assert.isTrue(Tabs.leader);
          assert.isTrue(led.calledOnce);
          assert.isNull(SyncStream.syncCursor);
          assert.isFalse(detaching.called);
        });

        // A lead granted while the tab started has it replay what it held as the tab that leads,
        // and a claim would sweep its page's carried rows of a type the stream never sent.
        for (const [what, message] of [
          ["state", unserving("place-1", {stopReason: "data_model_digest"})],
          ["marker", frame("synced", {scope: "all"})],
        ]) {
          it(`stays, and takes no claim, when it leads by the time it replays such a ${what}`, async () => {
            const group = nextGroup();
            const release = await holdLeaderLock(group);

            const heard = hearing();
            const led = sinon.spy();

            await Tabs.join(group, {
              onLead: led,
              onMessage: heard.onMessage,
            });

            const channel = sibling(group);

            channel.postMessage(message);
            channel.postMessage({kind: "barrier"});
            await heard.hasHeard;

            release();
            await waitForEventLoop();

            assert.isTrue(Tabs.leader);

            Tabs.ready();
            await waitForEventLoop();

            assert.isTrue(led.calledOnce);
            assert.isNotNull(Tabs.name);
            assert.isTrue(Tabs.leader);
            sinon.assert.notCalled(SyncStream.receiveFrame);
            assert.equal(SyncStream.syncCursor, "place-1");
            sinon.assert.notCalled(LocalDatabase.markAllSynced);
            sinon.assert.notCalled(LocalDatabase.markTypesSynced);
          });
        }
      });

      // The server stops a tab over the model or the lazy types over a type of its greeting, which
      // can be one only the leader syncs, so this tab's own greeting can still be served. The stop
      // names no model.
      describe("a stop over the model or the lazy types from a leader syncing other types", () => {
        const NOTE = "MyApp.Note";
        const PRODUCT = "MyApp.Product";
        const TASK = "MyApp.Task";

        let originalSync;

        beforeEach(() => {
          originalSync = globalThis.Hologram.sync;

          globalThis.Hologram.sync = {
            ...originalSync,
            dataModelDigest: "model-a",
            syncedTypes: [NOTE, TASK],
          };
        });

        afterEach(() => {
          globalThis.Hologram.sync = originalSync;
        });

        const stopFrame = (reason, syncedTypes) => ({
          event: "sync_reload",
          frame: {reason},
          kind: "frame",
          lazyTypes: [],
          syncedTypes,
        });

        const stopped = (reason, syncedTypes) =>
          state("place-1", {lazyTypes: [], stopReason: reason, syncedTypes});

        for (const [what, message] of [
          ["frame", stopFrame("data_model_digest", [TASK, PRODUCT])],
          ["state", stopped("data_model_digest", [TASK, PRODUCT])],
          [
            "frame over the lazy types",
            stopFrame("sync_mode", [TASK, PRODUCT]),
          ],
          ["state over the lazy types", stopped("sync_mode", [TASK, PRODUCT])],
        ]) {
          it(`passes over a stop ${what} from a leader syncing a type this tab doesn't, and leaves`, async () => {
            const detaching = sinon.stub(Durability, "detach");
            const disowning = sinon.stub(Batches, "disown");

            await follow();

            Tabs.receive(message);
            await waitForEventLoop();

            sinon.assert.notCalled(SyncStream.receiveFrame);
            assert.isNull(Tabs.name);
            assert.isNull(SyncStream.syncCursor);
            assert.isTrue(detaching.calledOnce);
            assert.isTrue(disowning.calledOnce);
            sinon.assert.notCalled(LocalDatabase.markAllSynced);
          });
        }

        it("drops the answers of a page its place has reached as it leaves", async () => {
          sinon.stub(Durability, "detach");
          sinon.stub(Batches, "disown");

          await follow();

          LocalDatabase.adoptSyncTokensDigest("digest-1");
          SyncStream.syncCursor = null;
          fileAnswer();
          SyncStream.syncCursor = "50.0.0.0.0.0.0";

          Tabs.receive(stopFrame("data_model_digest", [TASK, PRODUCT]));
          await waitForEventLoop();

          assert.isNull(SyncStream.syncCursor);
          assert.isNull(LocalDatabase.queryState("a_query"));
        });

        for (const [what, reason, syncedTypes] of [
          [
            "of a leader syncing only this tab's types",
            "data_model_digest",
            [TASK],
          ],
          [
            "of a leader syncing the same types",
            "data_model_digest",
            [NOTE, TASK],
          ],
          [
            "over the lazy types of a leader syncing only this tab's types",
            "sync_mode",
            [TASK],
          ],
          ["with another reason", "protocol_version", [TASK, PRODUCT]],
          [
            "of a leader naming no synced types",
            "data_model_digest",
            undefined,
          ],
        ]) {
          it(`takes a stop frame ${what}`, async () => {
            await follow();

            const message = stopFrame(reason, syncedTypes);

            Tabs.receive(message);
            await waitForEventLoop();

            sinon.assert.calledOnceWithExactly(
              SyncStream.receiveFrame,
              "sync_reload",
              message.frame,
              true,
            );

            assert.isNotNull(Tabs.name);
          });

          it(`takes a state's stop ${what}`, async () => {
            await follow();

            Tabs.receive(stopped(reason, syncedTypes));
            await waitForEventLoop();

            sinon.assert.calledOnceWithExactly(
              SyncStream.receiveFrame,
              "sync_reload",
              {reason},
            );

            assert.isNotNull(Tabs.name);
          });
        }

        it("takes a stop of a leader syncing other types when this bundle syncs none", async () => {
          globalThis.Hologram.sync = {
            ...originalSync,
            dataModelDigest: "model-a",
          };

          await follow();

          Tabs.receive(stopped("data_model_digest", [TASK, PRODUCT]));
          await waitForEventLoop();

          sinon.assert.calledOnce(SyncStream.receiveFrame);
          assert.isNotNull(Tabs.name);
        });

        // A tab handed the lead greets with its own types.
        for (const [what, message] of [
          ["frame", stopFrame("data_model_digest", [TASK, PRODUCT])],
          ["state", stopped("data_model_digest", [TASK, PRODUCT])],
          [
            "frame over the lazy types",
            stopFrame("sync_mode", [TASK, PRODUCT]),
          ],
          ["state over the lazy types", stopped("sync_mode", [TASK, PRODUCT])],
        ]) {
          it(`passes over such a stop ${what}, and stays, when it leads by the time it replays it`, async () => {
            const group = nextGroup();
            const release = await holdLeaderLock(group);

            let arrived;

            const hasHeard = new Promise((resolve) => {
              arrived = resolve;
            });

            const led = sinon.spy();

            await Tabs.join(group, {
              onLead: led,
              onMessage: (heard) =>
                heard.kind === "barrier" ? arrived() : Tabs.receive(heard),
            });

            const channel = sibling(group);

            channel.postMessage(message);
            channel.postMessage({kind: "barrier"});
            await hasHeard;

            release();
            await waitForEventLoop();

            assert.isTrue(Tabs.leader);

            Tabs.ready();
            await waitForEventLoop();

            assert.isTrue(led.calledOnce);
            assert.isNotNull(Tabs.name);
            assert.isTrue(Tabs.leader);
            sinon.assert.notCalled(SyncStream.receiveFrame);
          });
        }
      });

      // It holds the lock, so it keeps the queue; but its stream is a follower's, and the place it
      // was checking is the one in doubt. It takes no lead in a group that has ended.
      it("opens a stream of its own from nowhere when the group ends while it reads with the lead", async () => {
        let read;

        sinon
          .stub(Durability, "readBase")
          .returns(new Promise((resolve) => (read = resolve)));

        sinon.stub(Durability, "detach");

        const disowning = sinon.stub(Batches, "disown");
        const reconnecting = sinon.stub(Sse, "reconnect");
        const led = sinon.spy();
        const wasStarted = Sse.isStarted;

        Sse.isStarted = true;

        try {
          const {release} = await follow({onLead: led});

          Tabs.receive(state("place-2"));

          release();
          await waitForEventLoop();

          Tabs.storeLost();

          read({cursor: "place-2", records: []});
          await waitForEventLoop();

          assert.isNull(Tabs.name);
          assert.isNull(SyncStream.syncCursor);
          assert.isTrue(reconnecting.calledOnce);
          assert.isFalse(disowning.called);
          assert.isFalse(led.called);
        } finally {
          Sse.isStarted = wasStarted;
        }
      });

      // A stream reconnecting meanwhile would greet the server with sync from the place the read
      // is checking. The lead's own reconnect greets from the place it settles on.
      it("is served no sync while it holds a lead it was handed during the read", async () => {
        let read;

        sinon
          .stub(Durability, "readBase")
          .returns(new Promise((resolve) => (read = resolve)));

        let settling;

        const led = sinon.spy(() => (settling = Tabs.takingLead));
        const {release} = await follow({onLead: led});

        Tabs.receive(state("place-2"));

        release();
        await waitForEventLoop();

        assert.isTrue(Tabs.leader);
        assert.isTrue(Tabs.takingLead);

        read({cursor: "place-2", records: []});
        await waitForEventLoop();

        assert.isTrue(led.calledOnce);
        assert.isFalse(settling);
      });

      // Leaving would let go of the lock, and with nobody waiting for it nobody would send the queue.
      it("starts over as the leader when it was handed the lead while its writes were saved", async () => {
        let saved;

        sinon.stub(Durability, "readBase").resolves(null);

        const detaching = sinon.stub(Durability, "detach");

        sinon
          .stub(Batches, "recorded")
          .returns(new Promise((resolve) => (saved = resolve)));

        const led = sinon.spy();
        const {group, release} = await follow({onLead: led});

        Tabs.receive(state("place-2"));
        await waitForEventLoop();

        release();
        await waitForEventLoop();

        saved();
        await waitForEventLoop();

        assert.isTrue(led.calledOnce);
        assert.isNull(SyncStream.syncCursor);
        assert.isFalse(detaching.called);
        assert.isFalse(await isLockFree(group));
      });

      it("starts over as the leader when it was handed the lead while a read failed", async () => {
        let read;

        sinon
          .stub(Durability, "readBase")
          .returns(new Promise((resolve) => (read = resolve)));

        const detaching = sinon.stub(Durability, "detach");
        const disowning = sinon.stub(Batches, "disown");

        let placed;

        const led = sinon.spy(() => (placed = SyncStream.syncCursor));
        const {group, release} = await follow({onLead: led});

        Tabs.receive(state("place-2"));

        release();
        await waitForEventLoop();

        read(null);
        await waitForEventLoop();

        // From nowhere: leaving would let go of the lock with nobody waiting for it.
        assert.isTrue(led.calledOnce);
        assert.isNull(placed);
        assert.equal(Tabs.name, group);
        assert.isFalse(detaching.called);
        assert.isFalse(disowning.called);
        assert.isFalse(await isLockFree(group));
      });

      // The server handed the place out for a whole pot, so the count the client counts for itself
      // once the fill starts is ahead of a saved one.
      it("skips a saved count not held after starting over as the leader when a read failed", async () => {
        let read;

        sinon
          .stub(Durability, "readBase")
          .returns(new Promise((resolve) => (read = resolve)));

        sinon.stub(Durability, "detach");
        sinon.stub(Batches, "disown");

        const {release} = await follow();

        Tabs.receive(state("place-2"));

        release();
        await waitForEventLoop();

        read(null);
        await waitForEventLoop();

        LocalDatabase.restoreCountEntries([["a/count/", 42, ["MyApp.Task"]]]);

        assert.deepStrictEqual(LocalDatabase.syncCounts, {});
      });

      // Not ready, it would hold everything its group says for the rest of its life.
      it("is ready again when taking up the store fails", async () => {
        let read;

        sinon
          .stub(Durability, "readBase")
          .returns(new Promise((resolve) => (read = resolve)));

        rendering.throws(new Error("refused"));

        // The failure goes where any uncaught one does, which here is the test runner's.
        const listeners = process.listeners("unhandledRejection");
        const rejected = [];

        process.removeAllListeners("unhandledRejection");
        process.on("unhandledRejection", (error) => rejected.push(error));

        const seen = [];

        let arrived;

        const hasArrived = new Promise((resolve) => (arrived = resolve));

        try {
          const {group} = await follow({
            onMessage: (message) => {
              seen.push(message.kind);

              if (message.kind === "barrier") {
                arrived();
              } else {
                Tabs.receive(message);
              }
            },
          });

          const other = sibling(group);

          other.postMessage(state("place-2"));
          await waitForEventLoop();

          other.postMessage({event: "sync_deltas", frame: {}, kind: "frame"});
          other.postMessage({kind: "barrier"});

          await hasArrived;

          // Held while the read is out, past a message that is not: it is the replay that brings
          // the frame.
          assert.deepStrictEqual(seen, ["state", "barrier"]);

          read({cursor: "place-2", records: []});
          await waitForEventLoop();
        } finally {
          process.removeAllListeners("unhandledRejection");
          listeners.forEach((listener) =>
            process.on("unhandledRejection", listener),
          );
        }

        assert.deepStrictEqual(seen, ["state", "barrier", "frame"]);
        assert.deepStrictEqual(
          rejected.map((error) => error.message),
          ["refused"],
        );
      });

      it("takes a lead handed to it while it read the store", async () => {
        let read;

        sinon
          .stub(Durability, "readBase")
          .returns(new Promise((resolve) => (read = resolve)));

        const led = sinon.spy();
        const {release} = await follow({onLead: led});

        Tabs.receive(state("place-2"));

        release();
        await waitForEventLoop();

        assert.isTrue(Tabs.leader);
        assert.isFalse(led.called);

        read({cursor: "place-2", records: []});
        await waitForEventLoop();

        assert.isTrue(led.calledOnce);
        assert.equal(SyncStream.syncCursor, "place-2");
      });

      it("leaves a store it read after leaving the group alone", async () => {
        let read;

        sinon
          .stub(Durability, "readBase")
          .returns(new Promise((resolve) => (read = resolve)));

        await follow();

        Tabs.receive(state("place-2"));

        await Tabs.leave();

        read({cursor: "place-2", records: [record("t-stored", "stored")]});
        await waitForEventLoop();

        assert.isNull(LocalDatabase.baseRow("MyApp.Task", "t-stored"));
        assert.equal(SyncStream.syncCursor, "place-1");
        sinon.assert.notCalled(LocalDatabase.markAllSynced);
      });

      it("takes a state naming its own place without reading the store", async () => {
        const reading = sinon.stub(Durability, "readBase");

        await follow();

        Tabs.receive(state("place-1"));

        assert.isFalse(reading.called);
        sinon.assert.calledOnce(LocalDatabase.markAllSynced);
      });

      it("takes a state naming its own place and write without reading the store", async () => {
        const reading = sinon.stub(Durability, "readBase");

        Durability.writeId = "write-1";

        await follow();

        Tabs.receive(state("place-1", {writeId: "write-1"}));

        assert.isFalse(reading.called);
        sinon.assert.calledOnce(LocalDatabase.markAllSynced);
      });

      // From a tab of an earlier build, which knows of no writes.
      it("judges a state naming no write by its place alone", async () => {
        const reading = sinon.stub(Durability, "readBase");

        Durability.writeId = "write-1";

        await follow();

        Tabs.receive(state("place-1"));

        assert.isFalse(reading.called);
        assert.equal(Durability.writeId, "write-1");
      });

      // The leader is starting over, and the start-over that follows says so.
      it("takes a state naming no place without reading the store", async () => {
        const reading = sinon.stub(Durability, "readBase");

        await follow();

        Tabs.receive(state(null, {writeId: "write-2"}));

        assert.isFalse(reading.called);
        assert.equal(SyncStream.syncCursor, "place-1");
      });

      // Handed the lead while starting, it brings the store to its own memory as it takes it.
      it("takes a state naming another place without reading the store, when it leads", async () => {
        const reading = sinon.stub(Durability, "readBase");
        const group = nextGroup();
        const release = await holdLeaderLock(group);

        let arrived;

        const hasArrived = new Promise((resolve) => (arrived = resolve));

        await Tabs.join(group, {
          onLead: () => {},
          onMessage: (message) =>
            message.kind === "barrier" ? arrived() : Tabs.receive(message),
        });

        const other = sibling(group);

        other.postMessage(state("place-2"));
        other.postMessage({kind: "barrier"});

        await hasArrived;

        release();
        await waitForEventLoop();

        assert.isTrue(Tabs.leader);

        Tabs.ready();

        assert.isFalse(reading.called);
        assert.equal(SyncStream.syncCursor, "place-1");
        sinon.assert.calledOnce(LocalDatabase.markAllSynced);
      });
    });
  });

  describe("join()", () => {
    it("leads when nobody holds the group's lock", async () => {
      assert.isTrue(await Tabs.join(nextGroup(), stubs()));
      assert.isTrue(Tabs.leader);
    });

    // What it holds before it is ready is its page's identity and no place, not what the store
    // gave it (see ready()).
    it("says nothing to a group it has just taken the lead of", async () => {
      const posting = sinon.stub(Tabs, "post");

      await Tabs.join(nextGroup(), stubs());

      assert.isFalse(posting.called);
    });

    it("says nothing to a group it has joined as a follower", async () => {
      const group = nextGroup();

      await holdLeaderLock(group);

      const posting = sinon.stub(Tabs, "post");

      await Tabs.join(group, stubs());

      assert.isFalse(posting.called);
    });

    it("follows when another tab holds it", async () => {
      const group = nextGroup();

      await holdLeaderLock(group);

      assert.isFalse(await Tabs.join(group, stubs()));
      assert.isFalse(Tabs.leader);
    });

    it("takes the lead when the holder lets go", async () => {
      const group = nextGroup();
      const release = await holdLeaderLock(group);

      let led;

      const hasLed = new Promise((resolve) => {
        led = resolve;
      });

      await Tabs.join(group, {onLead: led, onMessage: () => {}});

      Tabs.ready();

      release();
      await hasLed;

      assert.isTrue(Tabs.leader);
    });

    // A store failure another tab reports can end the group while this tab is still asking for the
    // lock, and what the tab is from then on is what leaving made it.
    it("leads itself when it left the group while asking to follow", async () => {
      const group = nextGroup();

      await holdLeaderLock(group);

      const joining = Tabs.join(group, stubs());

      await Tabs.leave();

      assert.isTrue(await joining);
      assert.isTrue(Tabs.leader);
      assert.isNull(Tabs.name);
    });

    // Granted after the visit ended, a lock kept would be one nothing ever lets go of, and no tab
    // of the group could lead it again. The grant is driven by hand: here a free lock is granted
    // inside the request itself, before anything could leave.
    it("keeps no lock it was granted after it left the group", async () => {
      let grant;

      sinon
        .stub(navigator.locks, "request")
        .callsFake((_name, _options, callback) => {
          grant = callback;

          return new Promise(() => {});
        });

      Tabs.join(nextGroup(), stubs());

      await Tabs.leave();

      assert.isUndefined(grant({}));
    });

    // A batch another tab seals during the ask is not this tab's to send.
    it("leads nothing while it asks for the lock", async () => {
      sinon.stub(navigator.locks, "request").resolves();

      Tabs.join(nextGroup(), stubs());

      assert.isFalse(Tabs.leader);
    });

    // Where the browser cannot lock, its database is in memory mode for the same reason - so there
    // is no shared counter to protect, and a tab that speaks for nobody is what every tab there is.
    it("leads itself where the browser cannot coordinate its tabs", async () => {
      const navigator = Object.getOwnPropertyDescriptor(
        globalThis,
        "navigator",
      );

      try {
        Object.defineProperty(globalThis, "navigator", {
          configurable: true,
          value: {},
        });

        assert.isTrue(await Tabs.join(nextGroup(), stubs()));
        assert.isTrue(Tabs.leader);
        assert.isNull(Tabs.name);
      } finally {
        Object.defineProperty(globalThis, "navigator", navigator);
      }
    });

    it("names the group it joined", async () => {
      const group = nextGroup();

      await Tabs.join(group, stubs());

      assert.equal(Tabs.name, group);
    });

    it("hands a sibling's message to the handler it was given", async () => {
      const group = nextGroup();

      let received;

      const hasReceived = new Promise((resolve) => {
        received = resolve;
      });

      await Tabs.join(group, {onLead: () => {}, onMessage: received});

      sibling(group).postMessage({kind: "barrier"});

      assert.deepStrictEqual(await hasReceived, {kind: "barrier"});
    });
  });

  describe("leadsFromStore()", () => {
    it("is true in a tab that led from its join", async () => {
      await Tabs.join(nextGroup(), stubs());

      assert.isTrue(Tabs.leadsFromStore());
    });

    it("is true in a tab in no group", () => {
      assert.isTrue(Tabs.leadsFromStore());
    });

    it("is false in a tab that follows", async () => {
      const group = nextGroup();

      await holdLeaderLock(group);
      await Tabs.join(group, stubs());

      assert.isFalse(Tabs.leadsFromStore());
    });

    // It replays what it held before it takes the lead, which moves its place past the store's.
    it("is false in a tab handed the lead while starting", async () => {
      const group = nextGroup();
      const release = await holdLeaderLock(group);

      await Tabs.join(group, stubs());

      release();

      await waitForEventLoop();

      assert.isTrue(Tabs.leader);
      assert.isFalse(Tabs.leadsFromStore());
    });

    it("is false in a tab handed the lead while moving", async () => {
      const group = nextGroup();
      const release = await holdLeaderLock(group);

      await Tabs.join(nextGroup(), stubs());
      await Tabs.move(group);

      release();

      await waitForEventLoop();

      assert.isTrue(Tabs.leader);
      assert.isFalse(Tabs.leadsFromStore());
    });
  });

  // What a tab does when its page follows the session to another user (see
  // DataLayer.followIdentity).
  describe("move()", () => {
    it("stays in no group when the tab is in none", async () => {
      assert.isNull(await Tabs.move(nextGroup()));
      assert.isNull(Tabs.name);
    });

    it("leaves the group it was in for the one it is given", async () => {
      const from = nextGroup();
      const to = nextGroup();

      await Tabs.join(from, stubs());

      await Tabs.move(to);

      assert.equal(Tabs.name, to);
      assert.isTrue(await isLockFree(from));
      assert.isFalse(await isLockFree(to));
      assert.isTrue(Tabs.leader);
    });

    it("answers the visit to the new group", async () => {
      await Tabs.join(nextGroup(), stubs());

      const visit = await Tabs.move(nextGroup());

      assert.isTrue(Tabs.isVisit(visit));

      Tabs.leave();

      assert.isFalse(Tabs.isVisit(visit));
    });

    it("answers nothing when a newer move took the tab elsewhere while it joined", async () => {
      await Tabs.join(nextGroup(), stubs());

      const first = Tabs.move(nextGroup());
      const second = Tabs.move(nextGroup());

      assert.isNull(await first);
      assert.isTrue(Tabs.isVisit(await second));
    });

    // The handlers are the page's, and there is no page to name them again.
    it("keeps what the tab does with the group's messages", async () => {
      const to = nextGroup();

      let received;

      const hasReceived = new Promise((resolve) => {
        received = resolve;
      });

      await Tabs.join(nextGroup(), {onLead: () => {}, onMessage: received});

      await holdLeaderLock(to);
      await Tabs.move(to);

      Tabs.ready();

      sibling(to).postMessage({kind: "joined"});

      assert.deepStrictEqual(await hasReceived, {kind: "joined"});
    });

    // Until the tab has read the new group's store, a frame its stream stored would land under a
    // claim it hasn't judged.
    it("settles where the tab starts from before its stream is served sync", async () => {
      await Tabs.join(nextGroup(), stubs());

      await Tabs.move(nextGroup());

      assert.isTrue(Tabs.takingLead);

      Tabs.ready();

      assert.isFalse(Tabs.takingLead);
    });

    // A handshake answered while the tab joins mustn't take it for a tab that sends for itself (see
    // DataLayer.takeHandshake).
    it("is settling a start from the moment it moves", async () => {
      await Tabs.join(nextGroup(), stubs());

      const moving = Tabs.move(nextGroup());

      assert.isTrue(Tabs.takingLead);

      await moving;
    });

    it("settles a follower's start the same way", async () => {
      const to = nextGroup();

      await Tabs.join(nextGroup(), stubs());

      await holdLeaderLock(to);
      await Tabs.move(to);

      assert.isFalse(Tabs.leader);
      assert.isTrue(Tabs.takingLead);

      Tabs.ready();

      assert.isFalse(Tabs.takingLead);
    });
  });

  describe("leave()", () => {
    it("releases the lock so another tab can take it", async () => {
      const group = nextGroup();

      await Tabs.join(group, stubs());
      await Tabs.leave();

      assert.isTrue(await isLockFree(group));
    });

    // A tab whose group dissolved while it was settling its lead has no lead left to settle.
    it("settles no lead afterwards", async () => {
      await Tabs.join(nextGroup(), stubs());

      Tabs.takingLead = true;

      await Tabs.leave();

      assert.isFalse(Tabs.takingLead);
    });

    it("leads itself afterwards", async () => {
      const group = nextGroup();

      await holdLeaderLock(group);
      await Tabs.join(group, stubs());
      await Tabs.leave();

      assert.isTrue(Tabs.leader);
      assert.isNull(Tabs.name);
    });

    // Left standing, the tab that leads would take it for a tab it can hand the lead to. Asked of
    // the signal, as Node lists a request called off as pending until the lock is next let go.
    it("calls off the request it waits for the lock with", async () => {
      const group = nextGroup();

      await holdLeaderLock(group);

      const requesting = sinon.spy(navigator.locks, "request");

      await Tabs.join(group, stubs());

      const {signal} = requesting.lastCall.args[1];

      assert.isFalse(signal.aborted);

      await Tabs.leave();

      assert.isTrue(signal.aborted);
    });

    // A tab that leaves while waiting is granted the lock eventually anyway, and what it does with
    // that grant has to be nothing - it belongs to a group this tab is no longer in.
    it("does not take the lead of the group it joined next", async () => {
      const left = nextGroup();
      const joined = nextGroup();
      const release = await holdLeaderLock(left);

      await Tabs.join(left, stubs());
      await Tabs.leave();

      const led = sinon.spy();

      await holdLeaderLock(joined);
      await Tabs.join(joined, {onLead: led, onMessage: () => {}});

      release();
      await waitForEventLoop();

      assert.isFalse(led.called);
      assert.isFalse(Tabs.leader);
    });
  });

  // This tab's side is the module, and the other tab of the group is a channel and a lock.
  describe("lazy queries", () => {
    const TASK = "MyApp.Task";

    const SPEC = {args: [1], field: "tasks", module: "MyApp.Board", size: 0};
    const SUBSCRIBE = ["subscribe", "a", "MyApp.Board", "tasks", [1]];

    let posting;

    const settle = async () => {
      for (let round = 0; round < 5; round += 1) {
        await waitForEventLoop();
      }
    };

    const posted = () => posting.args.map(([_token, _numbers, ops]) => ops);

    const shown = (...keys) =>
      new Map(
        keys.map((key) => [
          key,
          {
            args: [Type.integer(1)],
            field: "tasks",
            cids: new Set([null]),
            module: "MyApp.Board",
            term: {
              cardinality: "set",
              entity: key,
              filter: [],
              include: {},
              skip: null,
              sort: [],
              take: null,
            },
          },
        ]),
      );

    // A pending batch numbered 7 moving the likes of the given task.
    const moveOf = (id) => {
      const batch = new Batch(null);

      batch.append({
        attribute_ops: {likes: {increment: 1}},
        entity_id: id,
        entity_type: TASK,
        op: "update",
        stamp: 1,
      });

      batch.seal(7);
      Batches.pending = [batch];

      return batch;
    };

    // What the other tab hears of the given kinds.
    const listen = (channel, ...kinds) => {
      const heard = [];

      channel.onmessage = (event) => {
        if (kinds.includes(event.data.kind)) {
          heard.push(event.data);
        }
      };

      return heard;
    };

    // The other tab's presence, which it holds until it goes.
    const holdPresence = async (group, tab) => {
      let release;

      const held = new Promise((resolve) => {
        release = resolve;
      });

      await new Promise((granted) => {
        navigator.locks.request(`${group}.tab.${tab}`, () => {
          granted();

          return held;
        });
      });

      releases.push(release);

      return release;
    };

    const barriers = new Map();

    let lastBarrier = 0;

    const onMessage = (message) => {
      if (message.kind === "barrier") {
        barriers.get(message.id)();
      } else {
        Tabs.receive(message);
      }
    };

    const lead = async () => {
      const group = nextGroup();

      await Tabs.join(group, {onLead: () => {}, onMessage});
      Tabs.ready();

      return {channel: sibling(group), group};
    };

    const follow = async () => {
      const group = nextGroup();

      await holdLeaderLock(group);
      await Tabs.join(group, {onLead: () => {}, onMessage});
      Tabs.ready();

      return {channel: sibling(group), group};
    };

    // Says the message from another tab, with one nothing acts on after it: a channel keeps one
    // sender's order, so once that one is in, this tab has taken the message too.
    const say = async (channel, message) => {
      const barrier = {id: ++lastBarrier, kind: "barrier"};

      const heard = new Promise((resolve) => {
        barriers.set(barrier.id, resolve);
      });

      channel.postMessage(message);
      channel.postMessage(barrier);

      await heard;
      await settle();
    };

    const state = (tab, served) => ({
      completeness: {all: false, types: []},
      cursor: null,
      kind: "state",
      lazy: {served, tab},
      replica: null,
      rules: null,
      servedDataModelDigest: null,
      stopReason: null,
      synced: [],
    });

    beforeEach(() => {
      globalThis.Hologram.sync.lazyTypes = [TASK];

      globalThis.Hologram.sync.model = {
        [TASK]: {attributes: {id: "id"}, relationships: {}, serverOnly: []},
      };

      Model.reset();
      LazyQueries.reset();
      LocalDatabase.reset();

      posting = sinon.stub(Client, "sendSyncOps").resolves(204);
      sinon.stub(SyncStream, "scheduleRender");
    });

    afterEach(async () => {
      await Tabs.leave();

      Batches.reset();
      LazyQueries.reset();
      LocalDatabase.reset();
      Model.reset();

      SyncStream.refusedReason = null;
      SyncStream.syncCursor = null;
    });

    describe("in a tab that leads", () => {
      it("asks the session for what another tab shows, once for the group", async () => {
        const {channel, group} = await lead();
        await holdPresence(group, "tab_2");

        LazyQueries.started("token_1");
        LazyQueries.show(shown("b"));

        await say(channel, {
          kind: "shown",
          queries: [
            ["a", SPEC],
            ["b", SPEC],
          ],
          rows: [],
          tab: "tab_2",
        });

        assert.deepStrictEqual(
          posted()
            .flat()
            .map(([op, key]) => [op, key]),
          [
            ["subscribe", "b"],
            ["subscribe", "a"],
          ],
        );
      });

      it("asks for what another tab showed before a session served the group", async () => {
        const {channel, group} = await lead();
        await holdPresence(group, "tab_2");

        await say(channel, {
          kind: "shown",
          queries: [["a", SPEC]],
          rows: [],
          tab: "tab_2",
        });

        sinon.assert.notCalled(posting);

        LazyQueries.started("token_1");
        await settle();

        assert.deepStrictEqual(posted(), [[SUBSCRIBE]]);
      });

      it("closes a query only once no tab shows it", async () => {
        const {channel, group} = await lead();
        await holdPresence(group, "tab_2");

        LazyQueries.started("token_1");
        LazyQueries.show(shown("a"));

        await say(channel, {
          kind: "shown",
          queries: [["a", SPEC]],
          rows: [],
          tab: "tab_2",
        });

        LocalDatabase.readyQuery("a", [], null);
        LazyQueries.pageLeft();
        LazyQueries.show(shown());
        await settle();

        sinon.assert.calledOnce(posting);
        assert.equal(LocalDatabase.queryState("a"), "ready");

        await say(channel, {
          kind: "shown",
          queries: [],
          rows: [],
          tab: "tab_2",
        });

        assert.deepStrictEqual(posted()[1], [["release", "a"]]);
        assert.isNull(LocalDatabase.queryState("a"));
      });

      it("closes the queries of a tab that closed", async () => {
        const {channel, group} = await lead();
        const close = await holdPresence(group, "tab_2");

        LazyQueries.started("token_1");

        await say(channel, {
          kind: "shown",
          queries: [["a", SPEC]],
          rows: [],
          tab: "tab_2",
        });

        sinon.assert.calledOnce(posting);

        close();
        await settle();

        assert.deepStrictEqual(posted()[1], [["release", "a"]]);
      });

      it("drops the queries of the other tabs when it leaves the group", async () => {
        const {channel, group} = await lead();
        await holdPresence(group, "tab_2");

        LazyQueries.started("token_1");

        await say(channel, {
          kind: "shown",
          queries: [["a", SPEC]],
          rows: [],
          tab: "tab_2",
        });

        await Tabs.leave();

        assert.isFalse(LazyQueries.isOpen("a"));
      });

      it("answers a tab that shows a query it has the answer to", async () => {
        const {channel, group} = await lead();
        await holdPresence(group, "tab_2");

        LazyQueries.started("token_1");
        LazyQueries.show(shown("a", "n"));

        SyncStream.receiveQuery({
          applied_seq: 4,
          ids: ["t1"],
          key: "a",
          scope: "ready",
        });

        SyncStream.receiveQuery({key: "n", n: 7, scope: "count"});

        const heard = listen(channel, "query");

        await say(channel, {
          kind: "shown",
          queries: [
            ["a", SPEC],
            ["n", SPEC],
          ],
          rows: [],
          tab: "tab_2",
        });

        assert.deepStrictEqual(
          heard.map(({frame}) => frame),
          [
            {applied_seq: 4, ids: ["t1"], key: "a", scope: "ready"},
            {key: "n", n: 7, scope: "count"},
          ],
        );
      });

      it("answers a tab with the values stated with the answer", async () => {
        const {channel, group} = await lead();
        await holdPresence(group, "tab_2");

        LazyQueries.started("token_1");
        LazyQueries.show(shown("a"));

        const frame = {
          applied_seq: 4,
          ids: ["r1"],
          key: "a",
          scope: "ready",
          values: {"MyApp.Room": {r1: {post_count: 3}}},
        };

        SyncStream.receiveQuery(frame);

        const heard = listen(channel, "query");

        await say(channel, {
          kind: "shown",
          queries: [["a", SPEC]],
          rows: [],
          tab: "tab_2",
        });

        assert.deepStrictEqual(
          heard.map((message) => message.frame),
          [frame],
        );
      });

      it("answers a query again to a tab that asks anew", async () => {
        const {channel, group} = await lead();
        await holdPresence(group, "tab_2");

        LazyQueries.started("token_1");
        LazyQueries.show(shown("a"));

        SyncStream.receiveQuery({
          applied_seq: 4,
          ids: [],
          key: "a",
          scope: "ready",
        });

        const heard = listen(channel, "query");
        const counts = [];

        for (const anew of [false, false, true]) {
          await say(channel, {
            anew,
            kind: "shown",
            queries: [["a", SPEC]],
            rows: [],
            tab: "tab_2",
          });

          counts.push(heard.length);
        }

        assert.deepStrictEqual(counts, [1, 1, 2]);
      });

      it("answers no query an earlier session answered", async () => {
        const {channel, group} = await follow();
        await holdPresence(group, "tab_2");

        LazyQueries.show(shown("a"));

        await say(channel, {
          frame: {applied_seq: 4, ids: [], key: "a", scope: "ready"},
          kind: "query",
        });

        assert.isTrue(LazyQueries.keepsCurrent("a"));

        // It takes the lead, and has no session yet.
        Tabs.leader = true;

        const heard = listen(channel, "query");

        const ask = () =>
          say(channel, {
            anew: true,
            kind: "shown",
            queries: [["a", SPEC]],
            rows: [],
            tab: "tab_2",
          });

        await ask();

        LazyQueries.started("token_2");
        await ask();

        const heardBefore = [...heard];

        SyncStream.receiveQuery({
          applied_seq: 9,
          ids: [],
          key: "a",
          scope: "ready",
        });

        await ask();

        // Leaving waits for the lock of a tab that leads, and this one holds none.
        Tabs.leader = false;

        assert.deepStrictEqual(heardBefore, []);

        assert.deepStrictEqual(
          heard.map(({frame}) => frame.applied_seq),
          [9],
        );
      });

      it("answers no query the session hasn't", async () => {
        const {channel, group} = await lead();
        await holdPresence(group, "tab_2");

        LazyQueries.started("token_1");
        LazyQueries.show(shown("a"));
        LocalDatabase.readyQuery("a", [], null);

        const heard = listen(channel, "query");

        await say(channel, {
          kind: "shown",
          queries: [["a", SPEC]],
          rows: [],
          tab: "tab_2",
        });

        assert.deepStrictEqual(heard, []);
      });

      // Sent before that tab heard of the rebuild. One of an earlier build names none.
      for (const [title, rebuildSeq, presented] of [
        ["no number the rows of a tab of an earlier rebuild", 1, null],
        ["no number the rows of a tab naming no rebuild", undefined, null],
        ["their number the rows of a tab of the same rebuild", 2, "5"],
        ["their number the rows of a tab of a later rebuild", 3, "5"],
      ]) {
        it(`presents with ${title}`, async () => {
          const {channel, group} = await lead();
          await holdPresence(group, "tab_2");

          SyncStream.syncCursor = "12.7.1700000000000000.digest-1.p0.t0.2";

          await say(channel, {
            kind: "shown",
            queries: [["a", SPEC]],
            rebuildSeq,
            rows: [
              {
                facts: {},
                id: "t1",
                refilled: false,
                row: {id: "t1", server_created_seq: 5},
                type: TASK,
                waiting: null,
              },
            ],
            tab: "tab_2",
          });

          assert.equal(LocalDatabase.presentedSeq(TASK, "t1"), presented);
        });
      }

      it("presents with no number a row another tab marked after handing it over", async () => {
        const {channel, group} = await lead();
        await holdPresence(group, "tab_2");

        SyncStream.syncCursor = "place-1";
        for (const refilled of [false, true]) {
          await say(channel, {
            kind: "shown",
            queries: [["a", SPEC]],
            rows: [
              {
                facts: {},
                id: "t1",
                refilled,
                row: {id: "t1", server_created_seq: 5},
                type: TASK,
                waiting: null,
              },
            ],
            tab: "tab_2",
          });
        }

        LazyQueries.started("token_1");
        await settle();

        assert.deepStrictEqual(posted(), [
          [["hold", {[TASK]: [["t1", null]]}], SUBSCRIBE],
        ]);
      });

      // The fill under way can be a rebuild that tab hasn't heard of yet.
      it("presents with no number the rows handed over while it holds no place", async () => {
        const {channel, group} = await lead();
        await holdPresence(group, "tab_2");

        await say(channel, {
          kind: "shown",
          queries: [["a", SPEC]],
          rows: [
            {
              facts: {},
              id: "t1",
              refilled: false,
              row: {id: "t1", server_created_seq: 5},
              type: TASK,
              waiting: null,
            },
          ],
          tab: "tab_2",
        });

        assert.isNotNull(LocalDatabase.baseRow(TASK, "t1"));
        assert.isNull(LocalDatabase.presentedSeq(TASK, "t1"));
      });

      it("presents the rows another tab's pages carried", async () => {
        const {channel, group} = await lead();
        await holdPresence(group, "tab_2");

        SyncStream.syncCursor = "place-1";

        LazyQueries.started("token_1");

        await say(channel, {
          kind: "shown",
          queries: [["a", SPEC]],
          rows: [
            {
              facts: {},
              id: "t1",
              refilled: false,
              row: {id: "t1", server_created_seq: 5},
              type: TASK,
              waiting: null,
            },
            {
              facts: {},
              id: "t2",
              refilled: true,
              row: {id: "t2", server_created_seq: 6},
              type: TASK,
              waiting: null,
            },
          ],
          tab: "tab_2",
        });

        assert.deepStrictEqual(posted(), [
          [
            [
              "hold",
              {
                [TASK]: [
                  ["t1", "5"],
                  ["t2", null],
                ],
              },
            ],
            SUBSCRIBE,
          ],
        ]);

        assert.isTrue(LocalDatabase.isCarried(TASK, "t1"));
      });

      it("takes the marks another tab hands over with its carried rows", async () => {
        const {channel, group} = await lead();
        await holdPresence(group, "tab_2");

        const batch = moveOf("t1");

        await say(channel, {
          kind: "shown",
          landed: [{indexes: [0], seq: 7}],
          queries: [],
          rows: [
            {
              facts: {},
              id: "t1",
              refilled: false,
              row: {id: "t1"},
              type: TASK,
              waiting: null,
            },
          ],
          tab: "tab_2",
        });

        assert.deepStrictEqual(batch.includedWriteIndexes, new Set([0]));
      });

      it("hands back a carried row the session keeps current", async () => {
        const {channel, group} = await lead();
        await holdPresence(group, "tab_2");

        LazyQueries.started("token_1");
        LocalDatabase.putRow(TASK, {
          id: "t1",
          server_created_seq: 5,
          title: "new",
        });

        const heard = listen(channel, "held");

        await say(channel, {
          kind: "shown",
          queries: [],
          rows: [
            {
              facts: {},
              id: "t1",
              refilled: false,
              row: {id: "t1", server_created_seq: 5, title: "old"},
              type: TASK,
              waiting: null,
            },
          ],
          tab: "tab_2",
        });

        assert.equal(LocalDatabase.baseRow(TASK, "t1").title, "new");
        assert.equal(heard.length, 1);
        assert.deepStrictEqual(heard[0].ids, {});
        assert.deepStrictEqual(heard[0].links, {});
        assert.equal(heard[0].records[0].row.title, "new");
        sinon.assert.notCalled(posting);
      });

      it("hands a carried row back only once the session vouched for the one held", async () => {
        const {channel, group} = await lead();
        await holdPresence(group, "tab_2");

        LocalDatabase.putRow(TASK, {
          id: "t1",
          server_created_seq: 5,
          title: "stored",
        });

        LazyQueries.started("token_1");

        const heard = listen(channel, "held");

        const shownWith = (rows) => ({
          kind: "shown",
          queries: [],
          rows,
          tab: "tab_2",
        });

        const row = {
          facts: {},
          id: "t1",
          refilled: false,
          row: {id: "t1", server_created_seq: 5, title: "theirs"},
          type: TASK,
          waiting: null,
        };

        await say(channel, shownWith([row]));

        assert.deepStrictEqual(heard, []);
        assert.isTrue(LazyQueries.isOwed(TASK, "t1"));

        LazyQueries.held({[TASK]: ["t1"]});

        assert.isFalse(LazyQueries.isOwed(TASK, "t1"));

        await say(channel, shownWith([row]));

        assert.equal(heard[0].records[0].row.title, "stored");
      });

      it("keeps the answer of a page being mounted when the tab showing it closes", async () => {
        const {channel, group} = await lead();
        const close = await holdPresence(group, "tab_2");

        LazyQueries.started("token_1");

        await say(channel, {
          kind: "shown",
          queries: [["a", SPEC]],
          rows: [],
          tab: "tab_2",
        });

        LocalDatabase.carryQueries({a: ["t1"]});
        LazyQueries.pageCarried(["a"]);

        close();
        await settle();

        assert.equal(LocalDatabase.queryState("a"), "carried");

        LazyQueries.show(shown());

        assert.isNull(LocalDatabase.queryState("a"));
      });

      it("leaves a row it holds as carried too as it is", async () => {
        const {channel, group} = await lead();
        await holdPresence(group, "tab_2");

        LocalDatabase.putRow(TASK, {id: "t1", title: "mine"});
        LocalDatabase.markCarried(TASK, "t1");

        const heard = listen(channel, "held");

        await say(channel, {
          kind: "shown",
          queries: [],
          rows: [
            {
              facts: {},
              id: "t1",
              refilled: false,
              row: {id: "t1", title: "theirs"},
              type: TASK,
              waiting: null,
            },
          ],
          tab: "tab_2",
        });

        assert.equal(LocalDatabase.baseRow(TASK, "t1").title, "mine");
        assert.deepStrictEqual(heard, []);
      });

      it("says when a session starts and ends serving the group", async () => {
        const {channel} = await lead();
        const heard = listen(channel, "session");

        LazyQueries.started("token_1");
        LazyQueries.disconnected();
        await settle();

        assert.deepStrictEqual(
          heard.map(({served}) => served),
          [true, false],
        );
      });

      it("takes no answer another tab speaks of, held from its start either", async () => {
        const group = nextGroup();

        await Tabs.join(group, {onLead: () => {}, onMessage});

        LazyQueries.show(shown("a"));

        const channel = sibling(group);

        await say(channel, {
          frame: {applied_seq: null, ids: [], key: "a", scope: "ready"},
          kind: "query",
        });

        await say(channel, {kind: "session", served: true});

        await say(channel, {
          ids: {},
          kind: "held",
          links: {},
          records: [
            {facts: {}, id: "t1", row: {id: "t1"}, type: TASK, waiting: null},
          ],
        });

        SyncStream.syncCursor = "place-1";
        LazyQueries.show(shown("a", "b"));
        LazyQueries.started("token_1");
        LazyQueries.answered("b");
        LocalDatabase.readyQuery("b", [], null);

        Tabs.ready();

        assert.isNull(LocalDatabase.queryState("a"));
        assert.isTrue(LazyQueries.keepsCurrent("b"));
        assert.isNull(LocalDatabase.baseRow(TASK, "t1"));
      });

      it("takes no answer another tab speaks of", async () => {
        const {channel} = await lead();

        LazyQueries.show(shown("a"));

        await say(channel, {
          frame: {applied_seq: null, ids: [], key: "a", scope: "ready"},
          kind: "query",
        });

        await say(channel, {kind: "session", served: true});

        assert.isNull(LocalDatabase.queryState("a"));
        assert.isFalse(LazyQueries.isServed());
      });
    });

    describe("in a tab that follows", () => {
      it("tells the group what it shows, and asks no session", async () => {
        const {channel, group} = await follow();
        const heard = listen(channel, "shown");

        LazyQueries.show(shown("a"));
        LazyQueries.show(shown("a"));
        await settle();

        assert.equal(heard.length, 1);

        assert.deepStrictEqual(
          heard[0].queries.map(([key, {field}]) => [key, field]),
          [["a", "tasks"]],
        );

        LazyQueries.pageLeft();
        LazyQueries.show(shown());
        await settle();

        assert.deepStrictEqual(heard[1].queries, []);
        sinon.assert.notCalled(posting);

        // Its presence is held by the time the group hears of it, and until it leaves.
        const isPresenceFree = () =>
          navigator.locks.request(
            `${group}.tab.${heard[0].tab}`,
            {ifAvailable: true},
            (lock) => lock !== null,
          );

        assert.isFalse(await isPresenceFree());

        await Tabs.leave();
        await settle();

        assert.isTrue(await isPresenceFree());
      });

      it("tells the group of the queries it no longer shows and keeps open", async () => {
        const {channel} = await follow();
        const heard = listen(channel, "shown");

        LocalDatabase.readyQuery("a", [], null);
        LocalDatabase.readyQuery("b", [], null);
        LazyQueries.show(shown("a"));
        LazyQueries.show(shown("b"));
        await settle();

        assert.deepStrictEqual(
          heard[1].queries.map(([key, query]) => [key, Object.keys(query)]),
          [
            ["b", ["args", "field", "module", "size"]],
            ["a", ["args", "field", "module", "size"]],
          ],
        );

        // The same queries are open, so there is nothing to tell.
        LazyQueries.show(shown("a"));
        await settle();

        assert.equal(heard.length, 2);
      });

      it("tells the group of a query another field shows now", async () => {
        const {channel} = await follow();
        const heard = listen(channel, "shown");
        const queries = shown("a");

        LazyQueries.show(queries);
        LazyQueries.show(
          new Map([["a", {...queries.get("a"), field: "my_tasks"}]]),
        );
        await settle();

        assert.equal(heard.at(-1).queries[0][1].field, "my_tasks");
      });

      it("takes the answers the group passes on to a query it no longer shows", async () => {
        const {channel} = await follow();

        LocalDatabase.readyQuery("a", [], null);
        LazyQueries.show(shown("a"));
        LazyQueries.show(shown("b"));

        await say(channel, {
          frame: {applied_seq: 4, ids: ["t1"], key: "a", scope: "ready"},
          kind: "query",
        });

        assert.isTrue(LazyQueries.keepsCurrent("a"));
      });

      it("closes the queries it no longer shows when one of the group is over the limit", async () => {
        const {channel} = await follow();

        LocalDatabase.readyQuery("a", [], null);
        LazyQueries.show(shown("a"));
        LazyQueries.show(shown("b"));

        const heard = listen(channel, "shown");

        await say(channel, {
          frame: {key: "other", reason: "limit", scope: "refused"},
          kind: "query",
        });

        assert.isFalse(LazyQueries.isOpen("a"));

        assert.deepStrictEqual(
          heard.at(-1).queries.map(([key]) => key),
          ["b"],
        );
      });

      it("hands over the rows a page carried", async () => {
        const {channel} = await follow();
        const heard = listen(channel, "shown");

        LocalDatabase.putRow(TASK, {id: "t1"});
        LocalDatabase.putRow(TASK, {id: "t2"});
        LocalDatabase.putRow(TASK, {id: "t3"});
        LocalDatabase.markCarried(TASK, "t1");
        LocalDatabase.markCarried(TASK, "t2");
        LocalDatabase.markRefilled(TASK, "t2");

        LazyQueries.pageCarried([]);
        LazyQueries.show(shown());
        await settle();

        assert.deepStrictEqual(
          heard[0].rows.map(({id, refilled, row}) => [id, refilled, row.id]),
          [
            ["t1", false, "t1"],
            ["t2", true, "t2"],
          ],
        );
      });

      // A state of a tab that did a rebuild this one didn't hear of.
      for (const [title, rebuildSeq, refilled] of [
        ["a later", 2, true],
        ["the same", 1, false],
      ]) {
        it(`hands over the rows a page carried as of a group of ${title} rebuild`, async () => {
          const placeOf = (seq) =>
            `12.7.1700000000000000.digest-1.p0.t0.${seq}`;
          const {channel} = await follow();
          const heard = listen(channel, "shown");

          sinon.stub(Durability, "readBase").resolves({
            cursor: placeOf(rebuildSeq),
            owner: LocalDatabase.actorKey,
            records: [],
          });

          SyncStream.syncCursor = placeOf(1);

          LocalDatabase.putRow(TASK, {id: "t1"});
          LocalDatabase.markCarried(TASK, "t1");
          LazyQueries.pageCarried([]);
          LazyQueries.show(shown("a"));
          await settle();

          await say(channel, {
            ...state("tab_2", false),
            cursor: placeOf(rebuildSeq),
          });

          assert.deepStrictEqual(
            heard.map(({rows}) => rows.map((row) => row.refilled)),
            [[false], [refilled]],
          );

          // What tells a tab that leads of rows sent before this one heard of the rebuild.
          assert.deepStrictEqual(
            heard.map((message) => message.rebuildSeq),
            [1, 1],
          );
        });
      }

      it("tells a tab that just took the lead, once", async () => {
        const {channel} = await follow();

        LocalDatabase.putRow(TASK, {id: "t1"});
        LocalDatabase.markCarried(TASK, "t1");
        LazyQueries.show(shown("a"));
        await settle();

        const heard = listen(channel, "shown");

        await say(channel, state("tab_2", false));
        await say(channel, state("tab_2", false));

        assert.equal(heard.length, 1);
        assert.equal(heard[0].queries[0][0], "a");
        assert.equal(heard[0].rows[0].id, "t1");

        await say(channel, state("tab_3", false));

        assert.equal(heard.length, 2);
      });

      it("takes the answers the group passes on to what it shows", async () => {
        const {channel} = await follow();

        LazyQueries.show(shown("a"));

        await say(channel, {
          frame: {applied_seq: 4, ids: ["t1"], key: "a", scope: "ready"},
          kind: "query",
        });

        await say(channel, {
          frame: {applied_seq: 4, ids: [], key: "other", scope: "ready"},
          kind: "query",
        });

        assert.deepStrictEqual(LocalDatabase.queryRootIds("a"), ["t1"]);
        assert.isTrue(LazyQueries.keepsCurrent("a"));
        assert.isNull(LocalDatabase.queryState("other"));
      });

      it("asks a tab that just took the lead for its answers", async () => {
        const {channel} = await follow();

        LazyQueries.show(shown("a"));

        await say(channel, {
          frame: {applied_seq: 4, ids: [], key: "a", scope: "ready"},
          kind: "query",
        });

        const heard = listen(channel, "shown");

        await say(channel, state("tab_2", true));

        assert.isFalse(LazyQueries.keepsCurrent("a"));
        assert.isTrue(heard[0].anew);

        LazyQueries.show(shown("a", "b"));
        await settle();

        assert.isFalse(heard[1].anew);
      });

      it("counts on no answer once the group's session ended, or another started", async () => {
        const {channel} = await follow();

        for (const served of [false, true]) {
          LazyQueries.show(shown("a"));

          await say(channel, {
            frame: {applied_seq: 4, ids: [], key: "a", scope: "ready"},
            kind: "query",
          });

          assert.isTrue(LazyQueries.keepsCurrent("a"));

          await say(channel, {kind: "session", served});

          assert.isFalse(LazyQueries.keepsCurrent("a"));
          assert.equal(LazyQueries.isServed(), served);
        }
      });

      it("counts on the group's answers when its own stream closes", async () => {
        const {channel} = await follow();

        LazyQueries.show(shown("a"));

        await say(channel, {
          frame: {applied_seq: 4, ids: [], key: "a", scope: "ready"},
          kind: "query",
        });

        LazyQueries.disconnected();

        assert.isTrue(LazyQueries.keepsCurrent("a"));
      });

      it("counts on no answer once it left the group", async () => {
        const {channel} = await follow();

        LazyQueries.show(shown("a"));

        await say(channel, {
          frame: {applied_seq: 4, ids: [], key: "a", scope: "ready"},
          kind: "query",
        });

        await Tabs.leave();

        // Following again, it goes by what the group it joined passes on.
        Tabs.leader = false;

        assert.isFalse(LazyQueries.keepsCurrent("a"));

        Tabs.leader = true;
      });

      it("takes a refusal of the way it asks a query in, and only that", async () => {
        const {channel} = await follow();

        LazyQueries.show(shown("a"));

        const heard = listen(channel, "shown");
        await say(channel, state("tab_2", true));

        const [[_key, {args, field, module}]] = heard[0].queries;

        const refusal = (askedAs) => ({
          frame: {
            ways: [askedAs],
            key: "a",
            reason: "stale",
            scope: "refused",
          },
          kind: "query",
        });

        await say(channel, refusal('["MyApp.Old","tasks",[]]'));

        assert.isNull(LocalDatabase.queryState("a"));
        assert.isFalse(SyncStream.isStopped());

        await say(channel, refusal(JSON.stringify([module, field, args])));

        assert.equal(LocalDatabase.queryState("a"), "stale");
        assert.isTrue(SyncStream.isStopped());
      });

      it("takes the rows the session found readable", async () => {
        const {channel} = await follow();

        LocalDatabase.putRow(TASK, {id: "t1", title: "carried"});
        LocalDatabase.markCarried(TASK, "t1");
        LocalDatabase.putRow(TASK, {id: "t2", title: "current"});

        const record = (id) => ({
          facts: {},
          id,
          row: {id, title: "held"},
          type: TASK,
          waiting: null,
        });

        await say(channel, {
          ids: {[TASK]: ["t1", "t2", "t3"]},
          kind: "held",
          links: {},
          records: [record("t1"), record("t2"), record("t3")],
        });

        assert.equal(LocalDatabase.baseRow(TASK, "t1").title, "held");
        assert.isFalse(LocalDatabase.isCarried(TASK, "t1"));
        assert.equal(LocalDatabase.baseRow(TASK, "t2").title, "current");
        assert.equal(LocalDatabase.baseRow(TASK, "t3").title, "held");
      });

      // The tab that leads can be of another build, whose inverse of the name reverses what the
      // server's does.
      describe("with an inverse set that reverses something else on the server", () => {
        const TAG = "MyApp.Tag";

        const inverses = {[TAG]: {tasks: [TASK, "draft_tags"]}};

        const holders = () => LocalDatabase.baseTargetIds(TAG, "tasks", "g1");

        beforeEach(() => {
          globalThis.Hologram.sync.lazyTypes = [];

          globalThis.Hologram.sync.model = {
            [TAG]: {
              attributes: {id: "id"},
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
              attributes: {id: "id"},
              relationships: {
                draft_tags: {toMany: true, type: TAG},
                tags: {toMany: true, type: TAG},
              },
              serverOnly: [],
            },
          };

          Model.reset();

          LocalDatabase.putRow(TAG, {id: "g1"});
          LocalDatabase.putRow(TASK, {id: "t1"});
          LocalDatabase.putRow(TASK, {id: "t2"});
          LocalDatabase.replaceFacts(TASK, "tags", "t1", ["g1"]);
          LocalDatabase.replaceFacts(TAG, "tasks", "g1", ["t1"]);
        });

        it("passes over it in a relayed frame", async () => {
          const {channel} = await follow();

          await say(channel, {
            event: "sync_deltas",
            frame: {
              cursor: null,
              deltas: {
                put_relationship: {
                  [TAG]: [{id: "g1", relationship: "tasks", target_id: "t2"}],
                },
              },
              inverses,
            },
            kind: "frame",
            lazyTypes: [],
          });

          assert.deepStrictEqual(holders(), new Set(["t1"]));
        });

        it("passes over its links at the rows the session found readable", async () => {
          const {channel} = await follow();

          await say(channel, {
            ids: {[TAG]: ["g1"]},
            inverses,
            kind: "held",
            links: {[TAG]: {tasks: {g1: ["t2"]}}, [TASK]: {tags: {t1: ["g1"]}}},
            records: [],
          });

          assert.deepStrictEqual(holders(), new Set(["t1"]));
        });
      });

      it("takes the marks told with the rows the session found readable", async () => {
        const {channel} = await follow();
        const batch = moveOf("t1");

        await say(channel, {
          ids: {[TASK]: ["t1"]},
          kind: "held",
          landed: [{indexes: [0], seq: 7}],
          links: {},
          records: [
            {facts: {}, id: "t1", row: {id: "t1"}, type: TASK, waiting: null},
          ],
        });

        assert.deepStrictEqual(batch.syncedWriteIndexes, new Set([0]));
      });

      it("hands over its marks on the rows a page carried", async () => {
        const {channel} = await follow();
        const heard = listen(channel, "shown");

        LocalDatabase.putRow(TASK, {id: "t1"});
        LocalDatabase.markCarried(TASK, "t1");
        moveOf("t1").include(new Set([`${TASK} t1`]));

        LazyQueries.pageCarried([]);
        LazyQueries.show(shown());
        await settle();

        assert.deepStrictEqual(heard[0].landed, [{indexes: [0], seq: 7}]);
      });

      it("takes the write the rows found readable went down with", async () => {
        const {channel} = await follow();

        Durability.writeId = "write-1";

        await say(channel, {
          ids: {},
          kind: "held",
          links: {},
          records: [],
          writeId: "write-2",
        });

        assert.equal(Durability.writeId, "write-2");
      });

      it("keeps the write it holds when the rows found readable name none", async () => {
        const {channel} = await follow();

        Durability.writeId = "write-1";

        await say(channel, {ids: {}, kind: "held", links: {}, records: []});

        assert.equal(Durability.writeId, "write-1");
      });

      it("acts on nothing another tab that follows shows", async () => {
        const {channel, group} = await follow();

        await holdPresence(group, "tab_2");

        await say(channel, {
          kind: "shown",
          queries: [["a", SPEC]],
          rows: [],
          tab: "tab_2",
        });

        assert.isFalse(LazyQueries.isOpen("a"));
      });
    });

    it("are held until this tab has started up", async () => {
      const group = nextGroup();

      await holdLeaderLock(group);
      await Tabs.join(group, {onLead: () => {}, onMessage});

      LazyQueries.show(shown("a"));

      const channel = sibling(group);

      await say(channel, {kind: "session", served: true});

      await say(channel, {
        frame: {applied_seq: null, ids: [], key: "a", scope: "ready"},
        kind: "query",
      });

      await say(channel, {
        ids: {},
        kind: "held",
        links: {},
        records: [
          {facts: {}, id: "t1", row: {id: "t1"}, type: TASK, waiting: null},
        ],
      });

      assert.isFalse(LazyQueries.isServed());
      assert.isNull(LocalDatabase.queryState("a"));
      assert.isNull(LocalDatabase.baseRow(TASK, "t1"));

      Tabs.ready();

      assert.isTrue(LazyQueries.isServed());
      assert.equal(LocalDatabase.queryState("a"), "ready");
      assert.isTrue(LazyQueries.keepsCurrent("a"));
      assert.isNotNull(LocalDatabase.baseRow(TASK, "t1"));
    });

    it("of another tab are held until a tab that leads has started up", async () => {
      const group = nextGroup();

      await Tabs.join(group, {onLead: () => {}, onMessage});
      await holdPresence(group, "tab_2");

      await say(sibling(group), {
        kind: "shown",
        queries: [["a", SPEC]],
        rows: [],
        tab: "tab_2",
      });

      assert.isFalse(LazyQueries.isOpen("a"));

      SyncStream.syncCursor = "place-1";
      Tabs.ready();

      assert.isTrue(LazyQueries.isOpen("a"));
    });
  });

  describe("ready()", () => {
    const frame = (id) => ({event: "sync_deltas", frame: id, kind: "frame"});

    // The barrier is not decoration: a message that is NOT held travels the same channel behind the
    // two that are, and a channel keeps one sender's order - so its arrival is what says the frames
    // have been delivered and held rather than merely not delivered yet.
    const barrier = {kind: "barrier"};

    it("holds frames until the tab is ready and drains them in order", async () => {
      const seen = [];

      let arrived;

      const hasArrived = new Promise((resolve) => {
        arrived = resolve;
      });

      // A tab that follows: one that leads with no place drops both (see below).
      const group = nextGroup();

      await holdLeaderLock(group);

      await Tabs.join(group, {
        onLead: () => {},
        onMessage: (message) => {
          seen.push(message);

          if (message.kind === "barrier") {
            arrived();
          }
        },
      });

      const other = sibling(Tabs.name);

      other.postMessage(frame(1));
      other.postMessage(frame(2));
      other.postMessage(barrier);

      await hasArrived;

      assert.deepStrictEqual(seen, [barrier]);

      Tabs.ready();

      assert.deepStrictEqual(seen, [barrier, frame(1), frame(2)]);
    });

    // What a starting tab reads from the store can be newer than the frames it held meanwhile.
    it("keeps the write of a newer store when it replays older frames", async () => {
      sinon.stub(SyncStream, "receiveFrame");

      const group = nextGroup();

      await holdLeaderLock(group);

      let arrived;

      const hasArrived = new Promise((resolve) => {
        arrived = resolve;
      });

      await Tabs.join(group, {
        onLead: () => {},
        onMessage: (message) => {
          if (message.kind === "barrier") {
            arrived();
          } else {
            Tabs.receive(message);
          }
        },
      });

      const other = sibling(Tabs.name);

      other.postMessage({...frame(1), writeId: "write-1"});
      other.postMessage({...frame(2), writeId: "write-2"});
      other.postMessage(barrier);

      await hasArrived;

      Durability.writeId = "write-3";
      Tabs.ready();

      sinon.assert.calledTwice(SyncStream.receiveFrame);
      assert.equal(Durability.writeId, "write-3");
    });

    // A follower's: the tab that leads passes the frames it hears over.
    it("hands a frame straight through once the tab is ready", async () => {
      const group = nextGroup();
      const seen = [];

      let arrived;

      const hasArrived = new Promise((resolve) => {
        arrived = resolve;
      });

      await holdLeaderLock(group);

      await Tabs.join(group, {
        onLead: () => {},
        onMessage: (message) => {
          seen.push(message);
          arrived();
        },
      });

      Tabs.ready();

      sibling(Tabs.name).postMessage(frame(1));

      await hasArrived;

      assert.deepStrictEqual(seen, [frame(1)]);
    });

    // Marking the pot complete is what sweeps the rows a page carried, and a sweep before the mount
    // sweeps an empty set - leaving the page's own carried rows to sit there for the life of the
    // tab. Reachable whenever a tab is between joining and mounting while another posts state.
    it("holds the group's state until the tab is ready", async () => {
      const state = {
        cursor: null,
        kind: "state",
        replica: {id: null, token: null},
        completeness: {all: true, types: []},
        synced: ["all"],
      };

      const seen = [];

      let arrived;

      const hasArrived = new Promise((resolve) => {
        arrived = resolve;
      });

      // A tab that follows: one that leads with no place drops both (see below).
      const group = nextGroup();

      await holdLeaderLock(group);

      await Tabs.join(group, {
        onLead: () => {},
        onMessage: (message) => {
          seen.push(message);

          if (message.kind === "barrier") {
            arrived();
          }
        },
      });

      const other = sibling(Tabs.name);

      other.postMessage(state);
      other.postMessage(barrier);

      await hasArrived;

      assert.deepStrictEqual(seen, [barrier]);

      Tabs.ready();

      assert.deepStrictEqual(seen, [barrier, state]);
    });

    // An answer names a batch this tab takes up in the same breath, and settling before the batch
    // is there settles nothing - leaving it folded for ever, since nothing answers it twice.
    it("holds an answer until the tab is ready", async () => {
      const answer = {
        answer: {
          overridden_values: {},
          replacement_values: {},
          status: "confirmed",
        },
        kind: "answered",
        seq: 3,
      };

      const seen = [];

      let arrived;

      const hasArrived = new Promise((resolve) => {
        arrived = resolve;
      });

      await Tabs.join(nextGroup(), {
        onLead: () => {},
        onMessage: (message) => {
          seen.push(message);

          if (message.kind === "barrier") {
            arrived();
          }
        },
      });

      const other = sibling(Tabs.name);

      other.postMessage(answer);
      other.postMessage(barrier);

      await hasArrived;

      assert.deepStrictEqual(seen, [barrier]);

      Tabs.ready();

      assert.deepStrictEqual(seen, [barrier, answer]);
    });

    // A filed batch lands on a queue the store has not handed over yet: before the mount it is
    // passed over for a signed-in user, and in a tab that leads it wakes the sender.
    it("holds a batch another tab filed until the tab is ready", async () => {
      const sealed = {kind: "sealed", record: {seq: 3}};
      const seen = [];

      let arrived;

      const hasArrived = new Promise((resolve) => {
        arrived = resolve;
      });

      await Tabs.join(nextGroup(), {
        onLead: () => {},
        onMessage: (message) => {
          seen.push(message);

          if (message.kind === "barrier") {
            arrived();
          }
        },
      });

      const other = sibling(Tabs.name);

      other.postMessage(sealed);
      other.postMessage(barrier);

      await hasArrived;

      assert.deepStrictEqual(seen, [barrier]);

      Tabs.ready();

      assert.deepStrictEqual(seen, [barrier, sealed]);
    });

    // The answer names an identity and a place, which a starting tab holds only once its restore
    // has handed it the ones the store had. Ready, it says what it holds once for every tab that
    // asked, rather than once per request.
    it("answers a request for the state once it is ready, when it leads", async () => {
      const seen = [];

      let arrived;

      const hasArrived = new Promise((resolve) => {
        arrived = resolve;
      });

      await Tabs.join(nextGroup(), {
        onLead: () => {},
        onMessage: (message) => {
          seen.push(message);

          if (message.kind === "barrier") {
            arrived();
          }
        },
      });

      const posting = sinon.stub(Tabs, "post");
      const other = sibling(Tabs.name);

      other.postMessage({kind: "joined"});
      other.postMessage({kind: "joined"});
      other.postMessage(barrier);

      await hasArrived;

      assert.isFalse(posting.called);

      Tabs.ready();

      assert.deepStrictEqual(seen, [barrier]);
      assert.isTrue(posting.calledOnce);
      assert.equal(posting.firstCall.args[0].kind, "state");
    });

    it("says what it holds once it is ready, when it leads", async () => {
      await Tabs.join(nextGroup(), stubs());

      const posting = sinon.stub(Tabs, "post");

      Tabs.ready();

      assert.isTrue(posting.calledOnce);
      assert.equal(posting.firstCall.args[0].kind, "state");
    });

    it("says nothing once it is ready, when it follows", async () => {
      const group = nextGroup();

      await holdLeaderLock(group);
      await Tabs.join(group, stubs());

      const posting = sinon.stub(Tabs, "post");

      Tabs.ready();

      assert.isFalse(posting.called);
    });

    it("holds nothing a starting tab can act on at once", async () => {
      const seen = [];

      let arrived;

      const hasArrived = new Promise((resolve) => {
        arrived = resolve;
      });

      await Tabs.join(nextGroup(), {
        onLead: () => {},
        onMessage: (message) => {
          seen.push(message);
          arrived();
        },
      });

      sibling(Tabs.name).postMessage({kind: "storage_failed"});

      await hasArrived;

      assert.deepStrictEqual(seen, [{kind: "storage_failed"}]);
    });

    // The tab before it closed while this one joined, with nobody else waiting for the lock: what it
    // said is the tail of a fill this tab's restore refused the head of, as for a lead handed over.
    it("drops what the tab before it said and takes no identity from it, when it joined as the leader with no place", async () => {
      const answered = {answer: "ok", kind: "answered", seq: 3};
      const persisting = sinon.stub(Durability, "persistReplica").resolves();
      const seen = [];

      sinon.stub(Tabs, "postState");

      let arrived;

      const hasArrived = new Promise((resolve) => {
        arrived = resolve;
      });

      await Tabs.join(nextGroup(), {
        onLead: () => {},
        onMessage: (message) => {
          seen.push(message);

          if (message.kind === "barrier") {
            arrived();
          }
        },
      });

      const other = sibling(Tabs.name);

      other.postMessage(frame(1));

      other.postMessage({
        completeness: {all: true, types: []},
        cursor: "place-9",
        kind: "state",
        replica: {id: "r-group", token: "statement-group"},
        synced: ["all"],
      });

      other.postMessage(answered);
      other.postMessage(barrier);

      await hasArrived;

      try {
        Tabs.ready();

        assert.deepStrictEqual(seen, [barrier, answered]);

        // It read the store after that tab let go, so after that tab wrote its identity down.
        assert.isNull(Replica.id);
        assert.isFalse(persisting.called);
      } finally {
        Replica.reset();
      }
    });

    // It read the store after the tab before it let go of the lock, so after that tab wrote its
    // identity down - and the state can name an older one. The frames stay, in order, so the frame
    // that landed a batch marks it before the answer to it promotes anything.
    it("replays the frames but no state the tab before it said, when it joined as the leader with a place", async () => {
      const persisting = sinon.stub(Durability, "persistReplica").resolves();
      const seen = [];

      const messages = [
        {kind: "sealed", record: {seq: 4}},
        {event: "sync_resync", frame: {reason: "identity"}, kind: "frame"},
        frame(1),
        {
          completeness: {all: true, types: []},
          cursor: "place-9",
          kind: "state",
          replica: {id: "r-group", token: "statement-group"},
          synced: ["all"],
        },
        {answer: "ok", kind: "answered", seq: 4},
      ];

      sinon.stub(Tabs, "postState");

      let arrived;

      const hasArrived = new Promise((resolve) => {
        arrived = resolve;
      });

      await Tabs.join(nextGroup(), {
        onLead: () => {},
        onMessage: (message) => {
          seen.push(message);

          if (message.kind === "barrier") {
            arrived();
          }
        },
      });

      const other = sibling(Tabs.name);

      for (const message of messages) {
        other.postMessage(message);
      }

      other.postMessage(barrier);

      await hasArrived;

      try {
        SyncStream.syncCursor = "place-1";

        Tabs.ready();

        assert.deepStrictEqual(seen, [
          barrier,
          messages[0],
          messages[1],
          messages[2],
          messages[4],
        ]);

        assert.isNull(Replica.id);
        assert.isFalse(persisting.called);
      } finally {
        Replica.reset();
        SyncStream.syncCursor = null;
      }
    });

    // The tab before it moved a counter, the server applied it, and that tab stored the frame and
    // closed: this tab's store already holds the move. Replayed, the frame marks the batch landed
    // before the answer promotes it, so the move is not added a second time.
    it("moves a counter the tab before it already moved only once, when it joined as the leader with a place", async () => {
      globalThis.Hologram.sync = {
        model: {
          "MyApp.Task": {
            attributes: {count: "integer", id: "id"},
            enumValues: {},
            relationships: {},
            serverOnly: [],
          },
        },
      };

      Model.reset();

      // Nobody is signed in, as the batch says: a page takes up only its own user's batches, and
      // the user is not reset between files.
      const actor = LocalDatabase.actorKey;

      LocalDatabase.actorKey = null;

      sinon.stub(Batches, "flush");
      sinon.stub(SyncStream, "scheduleRender");

      const promoting = sinon.spy(Overlay, "promote");
      sinon.stub(Tabs, "postState");

      // What the store holds, and this tab restored: the server's row with the move in it.
      LocalDatabase.putRow("MyApp.Task", {$revisions: {}, count: 1, id: "t1"});

      let arrived;

      const hasArrived = new Promise((resolve) => {
        arrived = resolve;
      });

      await Tabs.join(nextGroup(), {
        onLead: () => {},
        onMessage: (message) =>
          message.kind === "barrier" ? arrived() : Tabs.receive(message),
      });

      const other = sibling(Tabs.name);

      other.postMessage({
        kind: "sealed",
        record: {
          actorKey: null,
          seq: 1,
          syncedWriteIndexes: [],
          writes: [
            {
              attribute_ops: {count: {increment: 1}},
              entity_id: "t1",
              entity_type: "MyApp.Task",
              op: "update",
              stamp: 1_756_100_000_123_000,
            },
          ],
        },
      });

      other.postMessage({
        event: "sync_deltas",
        frame: {
          applied_seq: 1,
          cursor: "place-2",
          deltas: {patch_entity: {"MyApp.Task": [{count: 1, id: "t1"}]}},
        },
        kind: "frame",
      });

      other.postMessage({
        answer: {
          overridden_values: {},
          replacement_values: {},
          status: "confirmed",
        },
        kind: "answered",
        seq: 1,
      });

      other.postMessage(barrier);

      await hasArrived;

      try {
        SyncStream.syncCursor = "place-1";

        Tabs.ready();

        assert.equal(LocalDatabase.baseRow("MyApp.Task", "t1").count, 1);
        assert.deepStrictEqual(Batches.pending, []);

        // Promoted, and landed by then.
        sinon.assert.calledOnce(promoting);
        assert.isTrue(promoting.firstCall.args[0].isLanded(0));
      } finally {
        Batches.reset();
        Clock.reset();
        LocalDatabase.reset();
        LocalDatabase.actorKey = actor;
        Model.reset();
        SyncStream.syncCursor = null;
      }
    });

    // Nothing else prompts the first tab to say what it holds before its stream first serves it.
    it("says what it holds when one message it held cannot be taken, when it leads", async () => {
      const stating = sinon.stub(Tabs, "postState");

      let arrived;

      const hasArrived = new Promise((resolve) => {
        arrived = resolve;
      });

      await Tabs.join(nextGroup(), {
        onLead: () => {},
        onMessage: (message) => {
          if (message.kind === "answered") {
            throw new Error("refused");
          }

          if (message.kind === "barrier") {
            arrived();
          }
        },
      });

      const other = sibling(Tabs.name);

      other.postMessage({answer: "ok", kind: "answered", seq: 3});
      other.postMessage(barrier);

      await hasArrived;

      const listeners = process.listeners("uncaughtException");
      const failures = [];

      process.removeAllListeners("uncaughtException");
      process.on("uncaughtException", (error) => failures.push(error));

      try {
        Tabs.ready();
        await waitForEventLoop();
      } finally {
        process.removeAllListeners("uncaughtException");

        listeners.forEach((listener) =>
          process.on("uncaughtException", listener),
        );
      }

      assert.isTrue(stating.calledOnce);
      assert.equal(failures.length, 1);
    });

    // What it held is gone from the queue of held messages by then, and a lead not taken leaves the
    // group with nobody sending.
    it("replays the rest and takes the lead when one message it held cannot be taken", async () => {
      const group = nextGroup();
      const release = await holdLeaderLock(group);
      const seen = [];
      const led = sinon.spy(() => seen.push("lead"));

      let arrived;

      const hasArrived = new Promise((resolve) => {
        arrived = resolve;
      });

      await Tabs.join(group, {
        onLead: led,
        onMessage: (message) => {
          if (message.frame === 1) {
            throw new Error("refused");
          }

          seen.push(message);

          if (message.kind === "barrier") {
            arrived();
          }
        },
      });

      const other = sibling(group);

      other.postMessage(frame(1));
      other.postMessage(frame(2));
      other.postMessage(barrier);

      await hasArrived;

      release();
      await waitForEventLoop();

      // Reported the way any uncaught failure is, which here is the test runner's way.
      const listeners = process.listeners("uncaughtException");
      const failures = [];

      process.removeAllListeners("uncaughtException");
      process.on("uncaughtException", (error) => failures.push(error));

      try {
        SyncStream.syncCursor = "place-1";

        Tabs.ready();
        await waitForEventLoop();
      } finally {
        process.removeAllListeners("uncaughtException");

        listeners.forEach((listener) =>
          process.on("uncaughtException", listener),
        );

        SyncStream.syncCursor = null;
      }

      // The rest first: the lead repairs the store from the rows and the place the replay leaves.
      assert.deepStrictEqual(seen, [barrier, frame(2), "lead"]);
      assert.isTrue(led.calledOnce);
      assert.deepStrictEqual(
        failures.map((error) => error.message),
        ["refused"],
      );
    });

    // What follows the state is about what the read brings, so applied during the read it would be
    // overwritten by it.
    it("stops replaying at a state that sends it back to the store, and replays the rest after", async () => {
      let read;

      sinon
        .stub(Durability, "readBase")
        .returns(new Promise((resolve) => (read = resolve)));

      sinon.stub(LocalDatabase, "markAllSynced");
      sinon.stub(LocalDatabase, "markTypesSynced");
      sinon.stub(SyncStream, "receiveFrame");
      sinon.stub(SyncStream, "scheduleRender");

      const group = nextGroup();
      const seen = [];

      let arrived;

      const hasArrived = new Promise((resolve) => {
        arrived = resolve;
      });

      await holdLeaderLock(group);

      await Tabs.join(group, {
        onLead: () => {},
        onMessage: (message) => {
          seen.push(message.kind);

          if (message.kind === "barrier") {
            arrived();
          } else {
            Tabs.receive(message);
          }
        },
      });

      const other = sibling(group);

      other.postMessage({
        completeness: {all: false, types: []},
        cursor: "place-2",
        kind: "state",
        replica: {id: null, token: null},
        synced: [],
      });

      other.postMessage(frame(1));
      other.postMessage(barrier);

      await hasArrived;

      // Nobody is signed in, as the store says: a tab takes up only its own user's store.
      const actor = LocalDatabase.actorKey;

      LocalDatabase.actorKey = null;

      try {
        SyncStream.syncCursor = "place-1";

        Tabs.ready();

        assert.deepStrictEqual(seen, ["barrier", "state"]);

        read({cursor: "place-2", owner: null, records: []});
        await waitForEventLoop();

        assert.deepStrictEqual(seen, ["barrier", "state", "frame"]);
      } finally {
        LocalDatabase.reset();
        LocalDatabase.actorKey = actor;
        SyncStream.syncCursor = null;
      }
    });
  });

  describe("postNow()", () => {
    it("reaches a tab listening on the group's channel", async () => {
      const group = nextGroup();

      await Tabs.join(group, stubs());

      let received;

      const hasReceived = new Promise((resolve) => {
        received = resolve;
      });

      sibling(group).onmessage = (event) => received(event.data);

      Tabs.postNow({kind: "sealed"});

      assert.deepStrictEqual(await hasReceived, {kind: "sealed"});
    });

    // A batch has to be announced before the request for it starts, whatever is still waiting on
    // a store write.
    it("goes out ahead of a message waiting for its write", async () => {
      const group = nextGroup();

      await Tabs.join(group, stubs());

      const posting = sinon.spy(BroadcastChannel.prototype, "postMessage");

      Tabs.post({kind: "frame"}, new Promise(() => {}));
      Tabs.postNow({kind: "sealed"});

      sinon.assert.calledOnceWithExactly(posting, {kind: "sealed"});
    });

    it("says nothing outside a group", () => {
      const posting = sinon.spy(BroadcastChannel.prototype, "postMessage");

      Tabs.postNow({kind: "sealed"});

      sinon.assert.notCalled(posting);
    });
  });

  describe("post()", () => {
    it("reaches a tab listening on the group's channel", async () => {
      const group = nextGroup();

      await Tabs.join(group, stubs());

      let received;

      const hasReceived = new Promise((resolve) => {
        received = resolve;
      });

      sibling(group).onmessage = (event) => received(event.data);

      Tabs.post({kind: "joined"});

      assert.deepStrictEqual(await hasReceived, {kind: "joined"});
    });

    it("carries a queued write's big integer to another tab as a BigInt", async () => {
      const group = nextGroup();

      await Tabs.join(group, stubs());

      let received;

      const hasReceived = new Promise((resolve) => {
        received = resolve;
      });

      sibling(group).onmessage = (event) => received(event.data);

      Tabs.post({
        kind: "sealed",
        record: {
          writes: [
            {
              attribute_ops: {
                n: {
                  increment: Model.unbox(
                    Type.integer(9007199254740993n),
                    "integer",
                  ),
                },
              },
            },
          ],
        },
      });

      const message = await hasReceived;

      assert.strictEqual(
        message.record.writes[0].attribute_ops.n.increment,
        9007199254740993n,
      );
    });

    it("says nothing outside a group", () => {
      assert.doesNotThrow(() => Tabs.post({kind: "joined"}));
    });

    describe("after a write", () => {
      let finishWrite, write;

      // What a sibling hears once it has heard `count` messages, posted by `post`.
      const hear = (group, count, post) => {
        const heard = [];

        const hasHeard = new Promise((resolve) => {
          sibling(group).onmessage = (event) => {
            heard.push(event.data);

            if (heard.length === count) {
              resolve(heard);
            }
          };
        });

        post();

        return hasHeard;
      };

      // What any channel posts, seen as it posts it - the channel of a visit that has ended too: a
      // channel delivers on a task of its own, so a sibling having heard nothing yet says nothing
      // about whether anything was posted.
      const watchPosts = () =>
        sinon.spy(BroadcastChannel.prototype, "postMessage");

      beforeEach(() => {
        write = new Promise((resolve) => (finishWrite = resolve));
      });

      // A frame told before its write landed can be lost from the store by this tab closing, while
      // the tabs that heard it go on holding it.
      it("waits for the write before posting", async () => {
        const group = nextGroup();

        await Tabs.join(group, stubs());

        const posting = watchPosts();

        Tabs.post({kind: "frame"}, write);

        await waitForEventLoop();

        sinon.assert.notCalled(posting);

        const heard = await hear(group, 1, finishWrite);

        assert.deepStrictEqual(heard, [{kind: "frame"}]);
        sinon.assert.calledOnce(posting);
      });

      // A state naming a place, or a marker, must not reach a tab ahead of the rows it vouches for.
      it("keeps what follows behind a message still waiting for its write", async () => {
        const group = nextGroup();

        await Tabs.join(group, stubs());

        const posting = watchPosts();

        Tabs.post({kind: "frame"}, write);
        Tabs.post({kind: "state"});

        await waitForEventLoop();

        sinon.assert.notCalled(posting);

        const heard = await hear(group, 2, finishWrite);

        assert.deepStrictEqual(heard, [{kind: "frame"}, {kind: "state"}]);
      });

      it("posts at once again once nothing is waiting", async () => {
        const group = nextGroup();

        await Tabs.join(group, stubs());

        await hear(group, 1, () => {
          Tabs.post({kind: "frame"}, write);
          finishWrite();
        });

        const posting = watchPosts();

        Tabs.post({kind: "state"});

        sinon.assert.calledOnceWithExactly(posting, {kind: "state"});
      });

      // Its channel is closed by then, and posting on a closed channel throws.
      it("posts nothing on the channel of a visit that has ended", async () => {
        const debugging = sinon.spy(Logger, "debug");
        const rejections = [];
        const record = (reason) => rejections.push(reason);

        process.on("unhandledRejection", record);

        try {
          await Tabs.join(nextGroup(), stubs());

          Tabs.post({kind: "frame"}, write);

          await Tabs.leave();

          finishWrite();
          await waitForEventLoop();
          await waitForEventLoop();
        } finally {
          process.off("unhandledRejection", record);
        }

        assert.deepStrictEqual(rejections, []);
        assert.isFalse(debugging.called);
      });

      // A visit that ended leaves nothing waiting in the next one.
      it("posts at once in a group it joined again while a message waited", async () => {
        const group = nextGroup();

        await Tabs.join(group, stubs());

        Tabs.post({kind: "frame"}, write);

        await Tabs.leave();
        await Tabs.join(group, stubs());

        const posting = watchPosts();

        Tabs.post({kind: "state"});

        sinon.assert.calledOnceWithExactly(posting, {kind: "state"});
      });

      // The ended visit's write finishing must not count against what waits in the next one.
      it("keeps waiting in the next visit when the ended one's write finishes", async () => {
        const group = nextGroup();

        await Tabs.join(group, stubs());

        Tabs.post({kind: "frame"}, write);

        await Tabs.leave();
        await Tabs.join(group, stubs());

        const posting = watchPosts();

        Tabs.post({kind: "frame"}, new Promise(() => {}));

        finishWrite();
        await waitForEventLoop();

        Tabs.post({kind: "state"});
        await waitForEventLoop();

        sinon.assert.notCalled(posting);
      });

      it("says whether a message waits", async () => {
        await Tabs.join(nextGroup(), stubs());

        assert.isFalse(Tabs.hasQueued());

        Tabs.post({kind: "state"});

        assert.isFalse(Tabs.hasQueued());

        Tabs.post({kind: "frame"}, write);

        assert.isTrue(Tabs.hasQueued());

        finishWrite();
        await waitForEventLoop();

        assert.isFalse(Tabs.hasQueued());
      });

      it("says no message waits in a group it has left", async () => {
        await Tabs.join(nextGroup(), stubs());

        Tabs.post({kind: "frame"}, write);

        await Tabs.leave();

        assert.isFalse(Tabs.hasQueued());
      });

      // A write that fails still lets its message go, and the ones behind it.
      it("posts past a write that failed", async () => {
        const group = nextGroup();

        await Tabs.join(group, stubs());

        const heard = await hear(group, 2, () => {
          Tabs.post({kind: "frame"}, Promise.reject(new Error("refused")));
          Tabs.post({kind: "state"});
        });

        assert.deepStrictEqual(heard, [{kind: "frame"}, {kind: "state"}]);
      });

      // Neither the post nor saying so may break the chain, or the next message would go out past
      // the write it waits for.
      it("keeps waiting for writes after a post that threw", async () => {
        const group = nextGroup();

        await Tabs.join(group, stubs());

        const native = BroadcastChannel.prototype.postMessage;

        const posting = sinon
          .stub(BroadcastChannel.prototype, "postMessage")
          .onFirstCall()
          .throws(new DOMException("Could not be cloned.", "DataCloneError"))
          .callsFake(function (message) {
            return native.call(this, message);
          });

        const logging = sinon
          .stub(Object.getPrototypeOf(sessionStorage), "setItem")
          .throws(new DOMException("full", "QuotaExceededError"));

        Tabs.post({kind: "frame"}, Promise.resolve());
        Tabs.post({kind: "frame", later: true}, write);

        await waitForEventLoop();

        sinon.assert.calledOnce(posting);
        sinon.assert.calledOnce(logging);

        const heard = await hear(group, 1, finishWrite);

        assert.deepStrictEqual(heard, [{kind: "frame", later: true}]);
      });

      it("keeps posting after a post threw something that can't be logged", async () => {
        const group = nextGroup();

        await Tabs.join(group, stubs());

        const native = BroadcastChannel.prototype.postMessage;

        sinon
          .stub(BroadcastChannel.prototype, "postMessage")
          .onFirstCall()
          .callsFake(() => {
            throw Symbol("unprintable");
          })
          .callsFake(function (message) {
            return native.call(this, message);
          });

        Tabs.post({kind: "frame"}, Promise.resolve());

        await waitForEventLoop();

        const heard = await hear(group, 1, () => {
          Tabs.post({kind: "frame", later: true}, Promise.resolve());
        });

        assert.deepStrictEqual(heard, [{kind: "frame", later: true}]);
      });

      // A write that fails while an earlier message is still waiting is handled as it fails, not
      // reported as a failure nothing saw.
      it("handles a write that fails while it waits its turn", async () => {
        const rejections = [];
        const record = (reason) => rejections.push(reason);

        process.on("unhandledRejection", record);

        try {
          await Tabs.join(nextGroup(), stubs());

          Tabs.post({kind: "frame"}, write);
          Tabs.post(
            {kind: "frame", later: true},
            Promise.reject(new Error("refused")),
          );

          await waitForEventLoop();
          await waitForEventLoop();
        } finally {
          process.off("unhandledRejection", record);
        }

        assert.deepStrictEqual(rejections, []);
      });

      // An ended visit's chain is not the next one's.
      it("posts a message whose write landed in a group it joined again", async () => {
        const group = nextGroup();

        await Tabs.join(group, stubs());

        Tabs.post({kind: "frame"}, new Promise(() => {}));

        await Tabs.leave();
        await Tabs.join(group, stubs());

        const heard = await hear(group, 1, () => {
          Tabs.post({kind: "frame", later: true}, Promise.resolve());
        });

        assert.deepStrictEqual(heard, [{kind: "frame", later: true}]);
      });

      it("says nothing to a group it left while the message waited", async () => {
        const group = nextGroup();

        await Tabs.join(group, stubs());

        Tabs.post({kind: "frame"}, write);

        await Tabs.leave();

        // Joined again, so a channel is there to post on - it is another visit's.
        await Tabs.join(group, stubs());

        const posting = watchPosts();

        finishWrite();
        await waitForEventLoop();

        sinon.assert.notCalled(posting);
      });
    });
  });
});
