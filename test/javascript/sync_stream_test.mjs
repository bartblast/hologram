"use strict";

import {
  assert,
  defineRuntimeGlobals,
  registerWebApis,
  sinon,
} from "./support/helpers.mjs";

import Batch from "../../assets/js/batch.mjs";
import Batches from "../../assets/js/batches.mjs";
import Client from "../../assets/js/client.mjs";
import Deltas from "../../assets/js/deltas.mjs";
import Durability from "../../assets/js/durability.mjs";
import ERTS from "../../assets/js/erts.mjs";
import Hologram from "../../assets/js/hologram.mjs";
import LazyQueries from "../../assets/js/lazy_queries.mjs";
import LocalDatabase from "../../assets/js/local_database.mjs";
import Model from "../../assets/js/model.mjs";
import MountedPage from "../../assets/js/mounted_page.mjs";
import Overlay from "../../assets/js/overlay.mjs";
import PageAnswers from "../../assets/js/page_answers.mjs";
import PageEpochs from "../../assets/js/page_epochs.mjs";
import PageMount from "../../assets/js/page_mount.mjs";
import PageRender from "../../assets/js/page_render.mjs";
import QueryKernel from "../../assets/js/query_kernel.mjs";
import Replica from "../../assets/js/replica.mjs";
import Serializer from "../../assets/js/serializer.mjs";
import Sse from "../../assets/js/sse.mjs";
import SyncStream from "../../assets/js/sync_stream.mjs";
import Tabs from "../../assets/js/tabs.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

// Every handler here that logs - a resync, a reload notice - writes to sessionStorage through
// Logger, so the file installs it itself rather than leaning on whatever ran before it.
registerWebApis();

describe("SyncStream", () => {
  let animationFrames;
  let eventSource;
  let postingState;
  let originalWindow;

  beforeEach(() => {
    SyncStream.renderScheduled = false;
    SyncStream.syncCursor = null;
    SyncStream.placeIsWhole = false;

    // Level, which is what "not mid-navigation" is - the state a repaint is allowed to run in.
    // Reset here rather than by the one test that parts them, so a failing assertion cannot leave
    // every test after it looking mid-navigation.
    PageEpochs.domEpoch = 0;
    PageEpochs.registryEpoch = 0;

    LocalDatabase.reset();
    Model.reset();

    originalWindow = globalThis.window;

    // The scheduled repaint is captured rather than run: what a test asserts is that ONE was
    // asked for, and running it here would drag a whole render into a stream test.
    animationFrames = [];

    globalThis.window = {
      location: {reload: sinon.spy()},
      requestAnimationFrame: (callback) => animationFrames.push(callback),
    };

    // A stream the sync listeners are added to, standing in for the EventSource the realtime
    // stream opens: each test calls the listener for the kind it delivers.
    eventSource = {
      addEventListener(type, listener) {
        this.listeners[type] = listener;
      },
      listeners: {},
    };

    SyncStream.listen(eventSource);

    // What a stream's first frame tells the group (see markServed) is the business of the tests
    // that ask about it.
    postingState = sinon.stub(Tabs, "postState");
  });

  // Everything a frame can leave behind, so no file that runs after this one starts mid-repaint, on
  // a stale-bundle notice, or connected to a page.
  afterEach(() => {
    sinon.restore();

    globalThis.window = originalWindow;

    Durability.writeId = null;

    SyncStream.awaitingIdentity = false;
    SyncStream.awaitingPair = false;
    SyncStream.buildRefused = false;
    SyncStream.followedTag = null;
    SyncStream.heldSync = false;
    SyncStream.renderScheduled = false;
    SyncStream.rowsChangedSinceRender = false;
    SyncStream.rules = null;
    SyncStream.served = false;
    SyncStream.servedDataModelDigest = null;
    SyncStream.refusedReason = null;
    SyncStream.stopReason = null;
    SyncStream.syncCursor = null;
  });

  // A pending batch moving the likes of the given tasks, one write each, with a page mark on each.
  const pageBatch = (seq, ...ids) => {
    const batch = new Batch(null);

    for (const id of ids) {
      batch.append({
        attribute_ops: {likes: {increment: 1}},
        entity_id: id,
        entity_type: "MyApp.Task",
        op: "update",
        stamp: 1,
      });
    }

    batch.seal(seq);
    batch.include(new Set(ids.map((id) => `MyApp.Task ${id}`)));

    return batch;
  };

  // What a refill does to writes this client has made and not had answered. Every case is one the
  // design had to be written out for, because a resync is where the two halves of the seam meet:
  // the base is being replaced wholesale while the overlay goes on folding over it.
  describe("a refill over pending writes", () => {
    const TASK = "MyApp.Task";

    const deltasFrame = (rows) =>
      JSON.stringify({
        applied_seq: null,
        cursor: null,
        data_model_digest: "a3f9c2",
        deltas: {put_entity: {[TASK]: rows}},
        protocol_version: 1,
      });

    const resyncFrame = (reason = "retention") =>
      JSON.stringify({protocol_version: 1, reason});

    const syncedFrame = () =>
      JSON.stringify({protocol_version: 1, scope: "all"});

    // A batch of this client's own, sealed and waiting for an answer.
    const pending = (write) => {
      Batches.open("tasks");
      Batches.current().append(write);

      return Batches.close();
    };

    beforeEach(() => {
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        model: {
          [TASK]: {
            attributes: {
              created_at: "datetime",
              id: "id",
              title: "string",
              updated_at: "datetime",
            },
            constraints: {},
            defaults: {},
            enumValues: {},
            frameworkFields: [],
            relationships: {},
            serverOnly: [],
          },
        },
        protocolVersion: 1,
      };

      Model.reset();
    });

    afterEach(() => {
      Batches.reset();
      Model.reset();

      delete globalThis.Hologram.sync;
    });

    // Rules changed only where the browser can't see keep their verdict keys, so a verdict held
    // from before would grant what the server may now refuse.
    it("forgets held verdicts on a resync for other rules until the refill sends the row again", () => {
      LocalDatabase.putRow(TASK, {
        id: "t1",
        title: "sent again",
        $verdicts: {"delete:aa": true},
      });

      LocalDatabase.putRow(TASK, {
        id: "t2",
        title: "not sent yet",
        $verdicts: {"delete:aa": true},
      });

      eventSource.listeners.sync_resync({data: resyncFrame("policy_digest")});

      assert.deepStrictEqual(LocalDatabase.baseRow(TASK, "t1"), {
        id: "t1",
        title: "sent again",
      });

      assert.deepStrictEqual(LocalDatabase.baseRow(TASK, "t2"), {
        id: "t2",
        title: "not sent yet",
      });

      eventSource.listeners.sync_deltas({
        data: deltasFrame([
          {id: "t1", title: "sent again", $verdicts: {"delete:aa": false}},
        ]),
      });

      assert.deepStrictEqual(LocalDatabase.baseRow(TASK, "t1").$verdicts, {
        "delete:aa": false,
      });

      assert.notProperty(LocalDatabase.baseRow(TASK, "t2"), "$verdicts");
    });

    // The reason a place can't be read hides whether the rules changed or a rebuild started since.
    for (const reason of ["cursor", "rebuild"]) {
      it(`forgets held verdicts until the refill sends the row again (${reason})`, () => {
        LocalDatabase.putRow(TASK, {
          id: "t1",
          title: "held",
          $verdicts: {"delete:aa": true},
        });

        eventSource.listeners.sync_resync({data: resyncFrame(reason)});

        assert.deepStrictEqual(LocalDatabase.baseRow(TASK, "t1"), {
          id: "t1",
          title: "held",
        });

        eventSource.listeners.sync_deltas({
          data: deltasFrame([
            {id: "t1", title: "held", $verdicts: {"delete:aa": false}},
          ]),
        });

        assert.deepStrictEqual(LocalDatabase.baseRow(TASK, "t1").$verdicts, {
          "delete:aa": false,
        });
      });
    }

    // The rows a rebuild repairs stay on screen until the markers, and a write this browser made
    // over one of them is its own.
    it("keeps the rows until the marker and the pending writes over a rebuild", () => {
      LocalDatabase.putRow(TASK, {id: "t1", title: "wrong"});
      LocalDatabase.putRow(TASK, {id: "t2", title: "gone on the server"});

      pending({
        entity_id: "t1",
        entity_type: TASK,
        new_data: {title: "my own title"},
        op: "update",
        stamp: 1,
      });

      eventSource.listeners.sync_resync({data: resyncFrame("rebuild")});

      assert.equal(LocalDatabase.baseRow(TASK, "t1").title, "wrong");

      assert.equal(
        LocalDatabase.baseRow(TASK, "t2").title,
        "gone on the server",
      );

      eventSource.listeners.sync_deltas({
        data: deltasFrame([{id: "t1", title: "right"}]),
      });

      eventSource.listeners.synced({data: syncedFrame()});

      assert.equal(LocalDatabase.baseRow(TASK, "t1").title, "right");
      assert.isNull(LocalDatabase.baseRow(TASK, "t2"));
      assert.equal(LocalDatabase.getRow(TASK, "t1").title, "my own title");
    });

    it("keeps held verdicts on a resync for another reason", () => {
      LocalDatabase.putRow(TASK, {
        id: "t1",
        title: "held",
        $verdicts: {"delete:aa": true},
      });

      eventSource.listeners.sync_resync({data: resyncFrame()});

      assert.deepStrictEqual(LocalDatabase.baseRow(TASK, "t1").$verdicts, {
        "delete:aa": true,
      });
    });

    // The base takes the server's copy and the pending edit still shows on top of it, which is
    // the ordinary overlay rule reaching across a resync unchanged.
    it("folds a pending update over the row the refill delivered", () => {
      LocalDatabase.putRow(TASK, {id: "t1", title: "before the resync"});

      pending({
        entity_id: "t1",
        entity_type: TASK,
        new_data: {title: "mine"},
        op: "update",
        stamp: 1,
      });

      eventSource.listeners.sync_resync({data: resyncFrame()});

      // Before a single row of the refill has landed: the write still has something to fold over,
      // which is what an action reading its own edit mid-refill depends on.
      assert.equal(LocalDatabase.getRow(TASK, "t1").title, "mine");

      eventSource.listeners.sync_deltas({
        data: deltasFrame([{id: "t1", title: "from the server"}]),
      });

      eventSource.listeners.synced({data: syncedFrame()});

      assert.equal(LocalDatabase.baseRow(TASK, "t1").title, "from the server");
      assert.equal(LocalDatabase.getRow(TASK, "t1").title, "mine");
    });

    // A create answered while the refill was still running is in the base as the SERVER's row,
    // filed by the promotion rather than delivered by a frame - so nothing marked it, and the
    // sweep has no reason to take it.
    it("keeps a create confirmed while the refill ran", () => {
      const batch = pending({
        entity_id: "t2",
        entity_type: TASK,
        new_data: {title: "made here"},
        op: "create",
        stamp: 1000,
      });

      eventSource.listeners.sync_resync({data: resyncFrame()});

      Overlay.promote(batch, null);

      eventSource.listeners.synced({data: syncedFrame()});

      assert.equal(LocalDatabase.getRow(TASK, "t2").title, "made here");
    });

    // A row the base never held cannot be marked and cannot be swept: it is on the screen because
    // the overlay puts it there, and it stays until the server rules on it.
    it("keeps a create still pending across the marker", () => {
      pending({
        entity_id: "t2",
        entity_type: TASK,
        new_data: {title: "made here"},
        op: "create",
        stamp: 1000,
      });

      eventSource.listeners.sync_resync({data: resyncFrame()});
      eventSource.listeners.synced({data: syncedFrame()});

      assert.equal(LocalDatabase.getRow(TASK, "t2").title, "made here");
      assert.isNull(LocalDatabase.baseRow(TASK, "t2"));
    });

    // A second resync arriving part way through the first one's refill puts the rows it had
    // already delivered back to awaiting - otherwise a row delivered by the abandoned fill would
    // outlive one that no longer sends it.
    it("marks a row again when a second resync arrives mid-refill", () => {
      LocalDatabase.putRow(TASK, {id: "t1", title: "before the resync"});

      eventSource.listeners.sync_resync({data: resyncFrame()});

      eventSource.listeners.sync_deltas({
        data: deltasFrame([{id: "t1", title: "from the first refill"}]),
      });

      eventSource.listeners.sync_resync({data: resyncFrame()});

      // Delivered by the first refill and therefore unmarked, then marked again by the second -
      // and still readable in between, which is the whole of what the second resync changed.
      assert.deepStrictEqual(LocalDatabase.carriedEntries(), [[TASK, "t1"]]);
      assert.equal(
        LocalDatabase.getRow(TASK, "t1").title,
        "from the first refill",
      );

      eventSource.listeners.synced({data: syncedFrame()});

      assert.isNull(LocalDatabase.getRow(TASK, "t1"));
    });

    // The batch goes on naming the row whatever the refill said, because an unanswered write is
    // still this client's own work - what it has nothing left to fold over is a different matter.
    it("sweeps a row a pending update names when the refill did not deliver it", () => {
      LocalDatabase.putRow(TASK, {id: "t1", title: "before the resync"});

      pending({
        entity_id: "t1",
        entity_type: TASK,
        new_data: {title: "mine"},
        op: "update",
        stamp: 1,
      });

      eventSource.listeners.sync_resync({data: resyncFrame()});
      eventSource.listeners.synced({data: syncedFrame()});

      assert.isNull(LocalDatabase.getRow(TASK, "t1"));
      assert.isTrue(Overlay.names(TASK, "t1"));
    });
  });

  describe("buildGreeting()", () => {
    const pageModule = Type.atom("Elixir.MyApp.BoardPage");

    // Both sides, so a test asserting that NO identity is presented states its own premise
    // rather than inheriting whatever the previous test or the previous suite adopted.
    beforeEach(() => {
      Replica.reset();
    });

    afterEach(() => {
      Replica.reset();
      delete globalThis.Hologram.sync;
    });

    it("tells the server what the bundle speaks, what it was built against, and where it is", () => {
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };

      assert.deepStrictEqual(SyncStream.buildGreeting(pageModule), {
        data_model_digest: "a3f9c2",
        page: "MyApp.BoardPage",
        policy_digest: "0123456789abcdef",
        protocol_version: 1,
      });
    });

    it("names the entity types the bundle reads rows of", () => {
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
        syncedTypes: ["MyApp.Card", "MyApp.List"],
      };

      assert.equal(
        SyncStream.buildGreeting(pageModule).synced_types,
        "MyApp.Card,MyApp.List",
      );
    });

    it("names an empty list for a bundle reading rows of no type", () => {
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
        syncedTypes: [],
      };

      assert.equal(SyncStream.buildGreeting(pageModule).synced_types, "");
    });

    it("names no types for a bundle built before bundles named them", () => {
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };

      assert.isFalse(
        Object.hasOwn(SyncStream.buildGreeting(pageModule), "synced_types"),
      );
    });

    // Measured as the URL spells the list, with each comma taking three characters: a long label,
    // a comma and a one-letter one fill the limit exactly.
    it("names a list exactly as long as a greeting carries", () => {
      const label = "MyApp.".padEnd(
        SyncStream.MAX_SYNCED_TYPES_LENGTH - 4,
        "x",
      );

      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
        syncedTypes: [label, "Y"],
      };

      assert.equal(
        encodeURIComponent(globalThis.Hologram.sync.syncedTypes.join(","))
          .length,
        SyncStream.MAX_SYNCED_TYPES_LENGTH,
      );

      assert.equal(
        SyncStream.buildGreeting(pageModule).synced_types,
        `${label},Y`,
      );

      globalThis.Hologram.sync.syncedTypes = [label, "YZ"];

      assert.isFalse(
        Object.hasOwn(SyncStream.buildGreeting(pageModule), "synced_types"),
      );
    });

    // The greeting rides the stream's URL, and one too long for the server takes the stream down.
    it("names no types when the list is longer than a greeting carries", () => {
      const label = "MyApp.Card".padEnd(100, "x");

      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
        syncedTypes: Array.from(
          {length: 40},
          (_value, index) => `${label}${index}`,
        ),
      };

      assert.ok(
        globalThis.Hologram.sync.syncedTypes.join(",").length >
          SyncStream.MAX_SYNCED_TYPES_LENGTH,
      );

      assert.isFalse(
        Object.hasOwn(SyncStream.buildGreeting(pageModule), "synced_types"),
      );
    });

    it("names the entity types the bundle syncs lazily", () => {
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        lazyTypes: ["MyApp.Card"],
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
        syncedTypes: ["MyApp.Card", "MyApp.List"],
      };

      assert.equal(
        SyncStream.buildGreeting(pageModule).lazy_types,
        "MyApp.Card",
      );
    });

    it("names an empty list for a bundle syncing no type lazily", () => {
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        lazyTypes: [],
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
        syncedTypes: ["MyApp.Card"],
      };

      assert.equal(SyncStream.buildGreeting(pageModule).lazy_types, "");
    });

    it("names no lazy types for a bundle built before bundles named them", () => {
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
        syncedTypes: ["MyApp.Card"],
      };

      assert.isFalse(
        Object.hasOwn(SyncStream.buildGreeting(pageModule), "lazy_types"),
      );
    });

    // Both lists ride the stream's URL, so they share the length a greeting carries, as encoded,
    // where a comma takes three characters: the synced labels leave room for five, which two lazy
    // labels of one letter fill.
    it("names the lazy types only while both lists fit the length a greeting carries", () => {
      const label = "MyApp.".padEnd(
        SyncStream.MAX_SYNCED_TYPES_LENGTH - 9,
        "x",
      );

      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        lazyTypes: ["Y", "Z"],
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
        syncedTypes: [label, "X"],
      };

      assert.equal(SyncStream.buildGreeting(pageModule).lazy_types, "Y,Z");

      globalThis.Hologram.sync.lazyTypes = ["Y", "ZZ"];

      assert.isFalse(
        Object.hasOwn(SyncStream.buildGreeting(pageModule), "lazy_types"),
      );
    });

    // One sync session per browser: the tab that leads is served sync and hands what it receives
    // to the rest, so a follower greets the way a bundle with no sync at all does.
    it("says nothing for a tab that does not lead its group", () => {
      // The bundle DOES carry sync here, or this would answer nothing for a reason that has
      // nothing to do with which tab leads.
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };

      Tabs.leader = false;

      try {
        assert.deepStrictEqual(SyncStream.buildGreeting(pageModule), {});
      } finally {
        Tabs.leader = true;
      }
    });

    // What a tab that stops leading has to close (see DataLayer.followIdentity).
    it("remembers whether it asked for sync", () => {
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };

      SyncStream.syncCursor = "place-1";

      SyncStream.buildGreeting(pageModule);

      assert.isTrue(SyncStream.heldSync);

      Tabs.leader = false;

      try {
        SyncStream.buildGreeting(pageModule);
      } finally {
        Tabs.leader = true;
      }

      assert.isFalse(SyncStream.heldSync);
    });

    // A first visit greets with no place right after the page filed the counts it was rendered
    // with.
    it("keeps a count the client can't count yet when it greets with no place", () => {
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };

      sinon.stub(Durability, "clear");
      sinon.stub(Tabs, "post");

      SyncStream.syncCursor = null;
      LocalDatabase.syncCounts = {"MyApp.Tasks/total/": 42};
      LocalDatabase.syncCountTypes = {"MyApp.Tasks/total/": ["MyApp.Task"]};

      SyncStream.buildGreeting(pageModule);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {
        "MyApp.Tasks/total/": 42,
      });

      LocalDatabase.reset();
    });

    // A frame served while the tab settles where its lead starts from would land on a store about
    // to be cleared; the tab greets again once that is settled.
    it("says nothing for a tab still settling the lead it took", () => {
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };

      // With no place, too: what a greeting asking for everything does to the store waits for
      // the greeting that is served.
      const clearing = sinon.stub(Durability, "clear");
      const posting = sinon.stub(Tabs, "post");
      const refilling = sinon.spy(LocalDatabase, "beginRefill");

      SyncStream.syncCursor = null;
      Tabs.takingLead = true;

      try {
        assert.deepStrictEqual(SyncStream.buildGreeting(pageModule), {});
      } finally {
        Tabs.takingLead = false;
      }

      assert.isFalse(clearing.called);
      assert.isFalse(posting.called);
      assert.isFalse(refilling.called);
    });

    // The refill takes the marks that say the tab has caught up with a page, so an answer not asked for
    // since would count as current again.
    it("drops the answers a cut fill has caught up with, before the marks go", () => {
      globalThis.Hologram.sync = {model: {"MyApp.Task": {}}};
      SyncStream.syncCursor = null;

      LocalDatabase.adoptSyncTokensDigest("digest-1");
      LocalDatabase.markAllSynced();

      const file = (key, syncPoint) =>
        PageAnswers.file({
          syncAnswers: {[key]: []},
          syncLogSeq: null,
          syncPoint,
          syncRebuildSeq: 0,
          syncTokensDigest: "digest-1",
        });

      file("reached", "50");
      file("later", "51");
      LocalDatabase.raiseFinal(50);

      SyncStream.buildGreeting(pageModule);

      assert.isNull(LocalDatabase.queryState("reached"));
      assert.equal(LocalDatabase.queryState("later"), "carried");
    });

    it("says nothing before the page has mounted", () => {
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };

      assert.deepStrictEqual(SyncStream.buildGreeting(null), {});
    });

    // A client coming back names where it got to, and is told what moved since instead of
    // everything it may see.
    it("names the place the client has been brought up to", () => {
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };

      SyncStream.syncCursor = "Nzc4LjA";

      assert.deepStrictEqual(SyncStream.buildGreeting(pageModule), {
        cursor: "Nzc4LjA",
        data_model_digest: "a3f9c2",
        page: "MyApp.BoardPage",
        policy_digest: "0123456789abcdef",
        protocol_version: 1,
      });
    });

    it("names no place for a client arriving with nothing", () => {
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };

      assert.notProperty(SyncStream.buildGreeting(pageModule), "cursor");
    });

    // The group's other tabs hold the same rows out of the same store, and the fill that follows
    // is the whole of what this browser may see - so they go back to awaiting it too, or the new
    // fill's markers would sweep nothing there.
    it("tells the group it starts over when it names no place", () => {
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };

      const posting = sinon.stub(Tabs, "post");
      sinon.stub(Durability, "clear");

      SyncStream.buildGreeting(pageModule);

      sinon.assert.calledOnceWithExactly(
        posting,
        {
          event: "sync_resync",
          frame: {reason: "no place to resume from"},
          kind: "frame",
          lazyTypes: [],
          syncedTypes: undefined,
        },
        null,
      );
    });

    // A row the cut fill stored and the new one no longer sends would otherwise be read back on
    // the next page load as one the stream vouched for.
    it("drops the stored rows when it names no place", () => {
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };

      const clearing = sinon.stub(Durability, "clear");

      SyncStream.buildGreeting(pageModule);

      sinon.assert.calledOnce(clearing);
    });

    it("keeps the stored rows when it names a place", () => {
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };

      const clearing = sinon.stub(Durability, "clear");

      SyncStream.syncCursor = "Nzc4LjA";
      SyncStream.buildGreeting(pageModule);

      sinon.assert.notCalled(clearing);
    });

    it("tells the group nothing when it names a place", () => {
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };

      const posting = sinon.stub(Tabs, "post");

      SyncStream.syncCursor = "Nzc4LjA";
      SyncStream.buildGreeting(pageModule);

      sinon.assert.notCalled(posting);
    });

    // The pair the browser is presenting, unchanged - what earns this client frames that say how
    // far its own writes are in.
    it("presents the replica identity the browser holds", () => {
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };
      Replica.adopt({id: "r1", token: "SFMyNTY.stated"});

      const greeting = SyncStream.buildGreeting(pageModule);

      assert.equal(greeting.replica_id, "r1");
      assert.equal(greeting.replica_token, "SFMyNTY.stated");
    });

    // An id is only worth the statement beside it, so half a pair is presented as none - the
    // server reads an id with no statement as no identity at all.
    it("presents neither half when the browser holds no identity", () => {
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };

      const greeting = SyncStream.buildGreeting(pageModule);

      assert.notProperty(greeting, "replica_id");
      assert.notProperty(greeting, "replica_token");
    });

    it("presents neither half for an id with no statement beside it", () => {
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };
      Replica.adopt({id: "r1", token: null});

      const greeting = SyncStream.buildGreeting(pageModule);

      assert.notProperty(greeting, "replica_id");
      assert.notProperty(greeting, "replica_token");
    });
  });

  // What a frame does to memory, driven directly rather than through a stream: the same call a
  // tab handed a frame by another tab will make.
  describe("receiveFrame()", () => {
    it("applies a deltas frame to memory and answers what it wrote", () => {
      const written = new Set(["MyApp.Task t1"]);

      const applying = sinon.stub(Deltas, "apply").returns(written);
      const landing = sinon.stub(Batches, "land");

      const answered = SyncStream.receiveFrame("sync_deltas", {
        applied_seq: 7,
        cursor: "Nzc4LjA",
        deltas: {put_entity: {}},
        inverses: {"MyApp.Tag": {tasks: ["MyApp.Task", "tags"]}},
        log_seq: 9,
      });

      sinon.assert.calledOnceWithExactly(
        applying,
        {put_entity: {}},
        {
          inverses: {"MyApp.Tag": {tasks: ["MyApp.Task", "tags"]}},
          logSeq: 9,
        },
      );

      sinon.assert.calledOnceWithExactly(landing, 7, written);

      assert.equal(SyncStream.syncCursor, "Nzc4LjA");
      assert.equal(animationFrames.length, 1);
      assert.strictEqual(answered, written);
    });

    // A place that isn't a whole pot doesn't end them, so they would count as current again.
    it("drops the answers of a page a whole place has reached before a frame makes it a partial one", () => {
      LocalDatabase.adoptSyncTokensDigest("digest-1");
      SyncStream.syncCursor = null;

      PageAnswers.file({
        syncAnswers: {reached: []},
        syncLogSeq: null,
        syncPoint: "50",
        syncRebuildSeq: 0,
        syncTokensDigest: "digest-1",
      });

      SyncStream.syncCursor = "50.0.0.0.0.0.0";
      SyncStream.placeIsWhole = true;

      SyncStream.receiveFrame(
        "sync_deltas",
        {
          applied_seq: null,
          cursor: null,
          deltas: {},
          final_seq: null,
          sync_tokens_digest: "digest-1",
        },
        false,
      );

      assert.isFalse(SyncStream.placeIsWhole);
      assert.isNull(LocalDatabase.queryState("reached"));
    });

    it("keeps the cursor a mid-fill deltas frame does not name", () => {
      sinon.stub(Deltas, "apply").returns(new Set());

      SyncStream.syncCursor = "Nzc4LjA";

      SyncStream.receiveFrame("sync_deltas", {
        applied_seq: null,
        cursor: null,
        deltas: {},
      });

      assert.equal(SyncStream.syncCursor, "Nzc4LjA");
    });

    it("marks the scope a synced marker names and takes its place", () => {
      SyncStream.receiveFrame("synced", {cursor: "Nzc4LjA", scope: "all"});

      assert.isTrue(LocalDatabase.isAllSynced());
      assert.equal(SyncStream.syncCursor, "Nzc4LjA");
      assert.equal(animationFrames.length, 1);
    });

    it("has the lazy rows still carried presented once everything is marked", () => {
      const presenting = sinon.stub(LazyQueries, "presentCarried");

      SyncStream.receiveFrame("synced", {
        applied_seq: null,
        cursor: null,
        scope: "types",
        types: [],
      });

      sinon.assert.notCalled(presenting);

      SyncStream.receiveFrame("synced", {cursor: "Nzc4LjA", scope: "all"});

      sinon.assert.calledOnceWithExactly(presenting);
    });

    // Here rather than in the stream's listener, since a follower is handed the marker through
    // this and holds its own copy of the queue.
    it("rules out the creates a type's marker covers, after its sweep", () => {
      const marking = sinon.spy(LocalDatabase, "markTypesSynced");
      const landing = sinon.stub(Batches, "landUnsent");

      SyncStream.receiveFrame("synced", {
        applied_seq: 7,
        cursor: null,
        scope: "types",
        types: ["MyApp.Task"],
      });

      sinon.assert.calledOnceWithExactly(landing, ["MyApp.Task"], 7);
      sinon.assert.callOrder(marking, landing);
    });

    // The copy a page carried is what the sweep takes, and a create checked before it would pass
    // for one the fill delivered, and be filed by its answer once the copy is gone.
    it("rules out a create whose only copy the marker's sweep took away", () => {
      LocalDatabase.putRow("MyApp.Task", {id: "t1", title: "carried"});
      LocalDatabase.markCarried("MyApp.Task", "t1");

      Batches.adopt([
        {
          actorKey: null,
          seq: 3,
          syncedWriteIndexes: [],
          writes: [
            {
              entity_id: "t1",
              entity_type: "MyApp.Task",
              new_data: {},
              op: "create",
              stamp: 1,
            },
          ],
        },
      ]);

      try {
        SyncStream.receiveFrame("synced", {
          applied_seq: 3,
          cursor: null,
          scope: "types",
          types: ["MyApp.Task"],
        });

        assert.isNull(LocalDatabase.baseRow("MyApp.Task", "t1"));
        assert.isTrue(Batches.pending[0].isLanded(0));
      } finally {
        Batches.reset();
      }
    });

    it("rules out nothing on the marker for everything", () => {
      const landing = sinon.stub(Batches, "landUnsent");

      SyncStream.receiveFrame("synced", {cursor: "Nzc4LjA", scope: "all"});

      sinon.assert.notCalled(landing);
    });

    // A follower reaches this through the group rather than through a stream.
    it("starts over on a resync naming a change of identity", () => {
      LocalDatabase.putRow("MyApp.Task", {id: "t1", title: "held"});
      LocalDatabase.syncCounts = {"MyApp.Tasks/total/": 42};
      LocalDatabase.syncCountTypes = {"MyApp.Tasks/total/": ["MyApp.Task"]};

      SyncStream.receiveFrame("sync_resync", {reason: "identity"});

      assert.isNull(LocalDatabase.getRow("MyApp.Task", "t1"));
      assert.deepStrictEqual(LocalDatabase.carriedEntries(), []);
      assert.deepStrictEqual(LocalDatabase.syncCounts, {});
      assert.deepStrictEqual(LocalDatabase.syncCountTypes, {});
    });

    // The server hands out a place only for a whole pot, so the count the client counts for itself
    // is ahead of the saved one.
    it("skips a saved count not held after a resync that gave up a place its own frames named", () => {
      SyncStream.receiveFrame("sync_deltas", {
        applied_seq: null,
        cursor: "Nzc4LjA",
        deltas: {},
      });

      SyncStream.receiveFrame("sync_resync", {reason: "retention"});

      LocalDatabase.restoreCountEntries([["a/count/", 42, ["MyApp.Task"]]]);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {});
    });

    // A type declared eager since the store was written keeps rows it held as lazy, which can be
    // partial (see Durability.restore).
    it("files a saved count after a resync that gave up a place restored from a store of other lazy types", () => {
      SyncStream.syncCursor = "Nzc4LjA";
      SyncStream.placeIsWhole = false;

      SyncStream.receiveFrame("sync_resync", {reason: "retention"});

      LocalDatabase.restoreCountEntries([["a/count/", 42, ["MyApp.Task"]]]);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 42});
    });

    // A start-over brings no rows, so the place it gives up is as whole as it was.
    it("skips a saved count after a relayed resync from a tab not known to declare this bundle's lazy types that gave up a whole place", () => {
      SyncStream.syncCursor = "Nzc4LjA";
      SyncStream.placeIsWhole = true;

      SyncStream.receiveFrame("sync_resync", {reason: "retention"}, false);

      LocalDatabase.restoreCountEntries([["a/count/", 42, ["MyApp.Task"]]]);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {});
    });

    // The rules bring no rows, and the server sends them ahead of its resync.
    it("skips a saved count after a resync that follows relayed rules from a tab not known to declare this bundle's lazy types", () => {
      SyncStream.syncCursor = "Nzc4LjA";
      SyncStream.placeIsWhole = true;
      sinon.stub(Model, "replaceRules").returns([]);
      globalThis.Hologram.sync = {};

      try {
        SyncStream.receiveFrame(
          "sync_rules",
          {policy_digest: "fedcba9876543210", rules: {}},
          false,
        );
      } finally {
        delete globalThis.Hologram.sync;
      }

      SyncStream.receiveFrame("sync_resync", {reason: "retention"}, false);

      LocalDatabase.restoreCountEntries([["a/count/", 42, ["MyApp.Task"]]]);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {});
    });

    it("files a saved count after a resync that gave up a place a relayed frame of other lazy types named", () => {
      SyncStream.receiveFrame(
        "sync_deltas",
        {applied_seq: null, cursor: "Nzc4LjA", deltas: {}},
        false,
      );

      SyncStream.receiveFrame("sync_resync", {reason: "retention"});

      LocalDatabase.restoreCountEntries([["a/count/", 42, ["MyApp.Task"]]]);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 42});
    });

    it("files a saved count after a resync that gave up no place", () => {
      SyncStream.syncCursor = null;

      SyncStream.receiveFrame("sync_resync", {reason: "retention"});

      LocalDatabase.restoreCountEntries([["a/count/", 42, ["MyApp.Task"]]]);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 42});
    });

    // The pot was another person's.
    it("files a saved count after a resync naming a change of identity that dropped a place", () => {
      SyncStream.syncCursor = "Nzc4LjA";
      SyncStream.placeIsWhole = true;

      SyncStream.receiveFrame("sync_resync", {reason: "identity"});

      LocalDatabase.restoreCountEntries([["a/count/", 42, ["MyApp.Task"]]]);

      assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 42});
    });

    // The path a server's resync takes, and a follower hearing the leader's.
    it("keeps a count the client can't count yet on a resync of the same identity", () => {
      LocalDatabase.syncCounts = {"MyApp.Tasks/total/": 42};
      LocalDatabase.syncCountTypes = {"MyApp.Tasks/total/": ["MyApp.Task"]};

      SyncStream.receiveFrame("sync_resync", {reason: "retention"});

      assert.deepStrictEqual(LocalDatabase.syncCounts, {
        "MyApp.Tasks/total/": 42,
      });

      assert.deepStrictEqual(LocalDatabase.syncCountTypes, {
        "MyApp.Tasks/total/": ["MyApp.Task"],
      });

      LocalDatabase.reset();
    });

    // The rows the last render computed the derived fields from are gone, so an action run before
    // the refill's first render must not read those fields as they were.
    it("marks rows changed since the last render on a resync naming a change of identity", () => {
      SyncStream.rowsChangedSinceRender = false;

      SyncStream.receiveFrame("sync_resync", {reason: "identity"});

      assert.isTrue(SyncStream.rowsChangedSinceRender);
      assert.equal(animationFrames.length, 0);
    });

    // Nothing is repainted here on purpose - the refill's own frames schedule that.
    it("keeps what it holds on a resync, awaiting the refill", () => {
      LocalDatabase.putRow("MyApp.Task", {id: "t1", title: "held"});

      SyncStream.syncCursor = "Nzc4LjA";

      SyncStream.receiveFrame("sync_resync", {reason: "cursor"});

      assert.deepStrictEqual(LocalDatabase.getRow("MyApp.Task", "t1"), {
        id: "t1",
        title: "held",
      });

      assert.deepStrictEqual(LocalDatabase.carriedEntries(), [
        ["MyApp.Task", "t1"],
      ]);

      assert.isNull(SyncStream.syncCursor);
      assert.equal(animationFrames.length, 0);
    });
  });

  describe("rulesForGroup()", () => {
    afterEach(() => {
      delete globalThis.Hologram.sync;
      SyncStream.rules = null;
    });

    // A bundle built before a deploy would hand on rules the deploy left behind.
    it("hands on nothing before this tab's stream has served it", () => {
      globalThis.Hologram.sync = {
        model: {},
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };

      assert.isNull(SyncStream.rulesForGroup());
    });

    it("counts a frame of this tab's own stream as being served", () => {
      eventSource.listeners.synced({
        data: JSON.stringify({
          cursor: null,
          protocol_version: 1,
          scope: "all",
        }),
      });

      assert.isTrue(SyncStream.served);
    });

    // A tab that joined before then was handed no rules, and takes them from the state told again.
    it("tells the group its state again the first time this tab's stream serves it", () => {
      const marker = {
        data: JSON.stringify({
          cursor: null,
          protocol_version: 1,
          scope: "all",
        }),
      };

      Tabs.name = "hologram.1.a3f9c2.anonymous";

      try {
        eventSource.listeners.synced(marker);
        eventSource.listeners.synced(marker);
      } finally {
        Tabs.name = null;
      }

      assert.isTrue(postingState.calledOnce);
    });

    // The frame itself reaches the other tabs only once it is stored, so the state the first frame
    // tells them already names the model the server runs.
    for (const [event, frame] of [
      ["sync_deltas", {applied_seq: null, cursor: null, deltas: {}}],
      ["synced", {cursor: null, scope: "all"}],
    ]) {
      it(`tells the group the server's model with the state a first ${event} frame tells it`, () => {
        let toldDataModelDigest;
        postingState.callsFake(() => {
          toldDataModelDigest = SyncStream.servedDataModelDigest;
        });

        sinon.stub(Durability, "persistFrame").resolves();
        Tabs.name = "hologram.1.a3f9c2.anonymous";

        try {
          eventSource.listeners[event]({
            data: JSON.stringify({
              ...frame,
              data_model_digest: "b7e1d4",
              protocol_version: 1,
            }),
          });
        } finally {
          Tabs.name = null;
        }

        assert.equal(toldDataModelDigest, "b7e1d4");
      });
    }

    // A returning tab is first sent a resync, which names no model, and its refill's frames reach the
    // other tabs only once they are stored.
    it("tells the group a model the server names after the first frame", () => {
      const toldDataModelDigests = [];
      postingState.callsFake(() => {
        toldDataModelDigests.push(SyncStream.servedDataModelDigest);
      });

      sinon.stub(Durability, "persistFrame").returns(new Promise(() => {}));
      sinon.stub(Durability, "clear");
      Tabs.name = "hologram.1.a3f9c2.anonymous";

      try {
        eventSource.listeners.sync_resync({
          data: JSON.stringify({protocol_version: 1, reason: "synced_types"}),
        });

        eventSource.listeners.sync_deltas({
          data: JSON.stringify({
            applied_seq: null,
            cursor: null,
            data_model_digest: "b7e1d4",
            deltas: {},
            protocol_version: 1,
          }),
        });
      } finally {
        Tabs.name = null;
      }

      assert.deepStrictEqual(toldDataModelDigests, [null, "b7e1d4"]);
    });

    it("tells the group nothing again for a model it told already", () => {
      sinon.stub(Durability, "persistFrame").resolves();
      Tabs.name = "hologram.1.a3f9c2.anonymous";

      const frame = {
        data: JSON.stringify({
          applied_seq: null,
          cursor: null,
          data_model_digest: "b7e1d4",
          deltas: {},
          protocol_version: 1,
        }),
      };

      try {
        eventSource.listeners.sync_deltas(frame);
        eventSource.listeners.sync_deltas(frame);
      } finally {
        Tabs.name = null;
      }

      assert.isTrue(postingState.calledOnce);
    });

    it("tells nobody when this tab is in no group", () => {
      eventSource.listeners.synced({
        data: JSON.stringify({
          cursor: null,
          protocol_version: 1,
          scope: "all",
        }),
      });

      assert.isFalse(postingState.called);
    });

    it("hands on the rules a server handed this tab", () => {
      const frame = {
        policy_digest: "fedcba9876543210",
        protocol_version: 1,
        rules: {},
      };

      globalThis.Hologram.sync = {model: {}, policyDigest: "0123456789abcdef"};
      SyncStream.rules = frame;

      assert.deepStrictEqual(SyncStream.rulesForGroup(), frame);
    });

    // A server hands over its rules exactly when a bundle's differ from them, so a tab it served
    // and handed none answers by the ones the group syncs under.
    it("hands on this bundle's own rules when a server served it and handed it none", () => {
      SyncStream.served = true;

      globalThis.Hologram.sync = {
        model: {"MyApp.Doc": {attributes: {id: "id"}, policy: {}}},
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };

      assert.deepStrictEqual(SyncStream.rulesForGroup(), {
        policy_digest: "0123456789abcdef",
        protocol_version: 1,
        rules: {
          "MyApp.Doc": {
            attributes: {id: "id"},
            constraints: {},
            defaults: {},
            policy: {},
          },
        },
      });
    });
  });

  describe("scheduleRender()", () => {
    afterEach(() => {
      SyncStream.renderScheduled = false;
      SyncStream.rowsChangedSinceRender = false;
      sinon.restore();
    });

    it("marks rows changed since the last render", () => {
      sinon.stub(window, "requestAnimationFrame");

      SyncStream.rowsChangedSinceRender = false;

      SyncStream.scheduleRender();

      assert.isTrue(SyncStream.rowsChangedSinceRender);
    });

    // A tab hears its group before it reads the store, so a batch another tab seals can be taken up
    // before the page mounts - and the mount renders it.
    it("renders nothing before the first page has mounted", () => {
      sinon
        .stub(window, "requestAnimationFrame")
        .callsFake((callback) => callback());
      sinon.stub(MountedPage, "module").returns(null);

      const rendering = sinon.stub(PageRender, "render");

      SyncStream.scheduleRender();

      sinon.assert.notCalled(rendering);
      assert.isFalse(SyncStream.renderScheduled);
    });

    // Run first, it would be the page's first render, and the mount's would be taken for a page
    // arriving.
    it("leaves the render to a mount under way", () => {
      sinon
        .stub(window, "requestAnimationFrame")
        .callsFake((callback) => callback());
      sinon
        .stub(MountedPage, "module")
        .returns(Type.atom("Elixir.MyApp.BoardPage"));

      const rendering = sinon.stub(PageRender, "render");

      PageMount.isMounting = true;

      try {
        SyncStream.scheduleRender();
      } finally {
        PageMount.isMounting = false;
      }

      sinon.assert.notCalled(rendering);
    });

    it("renders once a page has mounted", () => {
      sinon
        .stub(window, "requestAnimationFrame")
        .callsFake((callback) => callback());
      sinon
        .stub(MountedPage, "module")
        .returns(Type.atom("Elixir.MyApp.BoardPage"));

      const rendering = sinon.stub(PageRender, "render");

      SyncStream.scheduleRender();

      sinon.assert.calledOnce(rendering);
    });

    it("marks rows changed while a render is already scheduled", () => {
      SyncStream.renderScheduled = true;
      SyncStream.rowsChangedSinceRender = false;

      SyncStream.scheduleRender();

      assert.isTrue(SyncStream.rowsChangedSinceRender);
    });
  });

  describe("sync_deltas event", () => {
    const TASK = "MyApp.Task";

    const frame = (overrides = {}) =>
      JSON.stringify(
        Object.assign(
          {
            applied_seq: null,
            cursor: "Nzc4LjA",
            data_model_digest: "a3f9c2",
            deltas: {put_entity: {[TASK]: [{id: "t1", title: "Draft copy"}]}},
            protocol_version: 1,
          },
          overrides,
        ),
      );

    // A batch of this client's own, sealed and waiting, naming the row the frames below carry.
    const pendingWrite = (id) => {
      Batches.open("tasks");

      Batches.current().append({
        entity_id: id,
        entity_type: TASK,
        new_data: {title: "mine"},
        op: "update",
        stamp: 1,
      });

      return Batches.close();
    };

    beforeEach(() => {
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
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
        protocolVersion: 1,
      };
    });

    afterEach(() => {
      Batches.reset();
      delete globalThis.Hologram.sync;
    });

    it("files the rows the frame carries into the database", () => {
      eventSource.listeners.sync_deltas({data: frame()});

      assert.equal(LocalDatabase.getRow(TASK, "t1").title, "Draft copy");
    });

    // What goes down is what LocalDatabase would hand back for the rows this frame wrote - built
    // there rather than here, so there is one spelling of a record in the system.
    it("writes the rows the frame wrote, with the place they are dated at", () => {
      const persisting = sinon.stub(Durability, "persistFrame");

      eventSource.listeners.sync_deltas({data: frame()});

      assert.isTrue(persisting.calledOnce);

      assert.deepStrictEqual(
        persisting.firstCall.args[0],
        LocalDatabase.records([`${TASK} t1`]),
      );

      assert.equal(persisting.firstCall.args[1], "Nzc4LjA");
    });

    // The frame makes the row's number final itself, which files it after the rows.
    it("writes how far the log went when the frame's rows were read", () => {
      const persisting = sinon.stub(Durability, "persistFrame");

      LocalDatabase.raiseFinal(5);

      eventSource.listeners.sync_deltas({
        data: frame({
          deltas: {put_entity: {[TASK]: [{id: "t1", server_updated_seq: 8}]}},
          final_seq: 8,
          log_seq: 9,
        }),
      });

      const [record] = persisting.firstCall.args[0];

      assert.equal(record.row.server_updated_seq, 8);
      assert.equal(record.logSeq, 9);
    });

    // The marks the frame puts on this browser's own batches go down with its rows, onto the
    // stored records, whether or not this tab still holds the batch.
    it("writes the frame's landing with its rows", () => {
      const persisting = sinon.stub(Durability, "persistFrame");

      eventSource.listeners.sync_deltas({data: frame({applied_seq: 7})});

      assert.deepStrictEqual(persisting.firstCall.args[4], {
        appliedSeq: 7,
        rowKeys: new Set([`${TASK} t1`]),
      });
    });

    describe("with an inverse set the frame moves from its other end", () => {
      const PROJECT = "MyApp.Project";

      const edge = frame({
        applied_seq: 7,
        deltas: {
          put_relationship: {
            [TASK]: [{id: "t1", relationship: "projects", target_id: "p1"}],
          },
        },
      });

      let persisting;

      beforeEach(() => {
        globalThis.Hologram.sync.model[PROJECT] = {
          attributes: {id: "id"},
          inverses: {
            holders: {
              forward: "projects",
              reference: false,
              sort: [],
              toMany: true,
              type: TASK,
            },
          },
          relationships: {},
          serverOnly: [],
        };

        globalThis.Hologram.sync.model[TASK].relationships = {
          projects: {toMany: true, type: PROJECT},
        };

        Model.reset();

        persisting = sinon.stub(Durability, "persistFrame");

        LocalDatabase.putRow(TASK, {id: "t1"});
        LocalDatabase.putRow(PROJECT, {id: "p1"});
        LocalDatabase.replaceFacts(PROJECT, "holders", "p1", ["t9"]);
      });

      it("passes over the set when it reverses something else on the server, and relays the frame as it came", () => {
        const telling = sinon.stub(SyncStream, "tell");

        const data = frame({
          deltas: {
            put_relationship: {
              [PROJECT]: [{id: "p1", relationship: "holders", target_id: "t1"}],
            },
          },
          inverses: {[PROJECT]: {holders: [TASK, "draft_projects"]}},
        });

        eventSource.listeners.sync_deltas({data});

        assert.deepStrictEqual(
          LocalDatabase.baseTargetIds(PROJECT, "holders", "p1"),
          new Set(["t9"]),
        );

        assert.deepStrictEqual(telling.firstCall.args[1], JSON.parse(data));
      });

      it("writes the row holding the set, and lands no write on it", () => {
        const landing = sinon.spy(Batches, "land");

        eventSource.listeners.sync_deltas({data: edge});

        const args = persisting.firstCall.args;
        const written = new Set([`${TASK} t1`]);

        assert.deepStrictEqual(
          args[0].map(({facts, id}) => [id, facts]),
          [
            ["t1", {projects: ["p1"]}],
            ["p1", {holders: ["t9", "t1"]}],
          ],
        );

        assert.deepStrictEqual(args[4], {appliedSeq: 7, rowKeys: written});
        sinon.assert.calledOnceWithExactly(landing, 7, written);
      });

      it("writes the row holding the set once", () => {
        eventSource.listeners.sync_deltas({data: edge});
        eventSource.listeners.sync_deltas({data: edge});

        assert.deepStrictEqual(
          persisting.secondCall.args[0].map(({id}) => id),
          ["t1"],
        );
      });

      it("doesn't write a row a page carried", () => {
        LocalDatabase.markCarried(PROJECT, "p1");

        eventSource.listeners.sync_deltas({data: edge});

        assert.deepStrictEqual(
          persisting.firstCall.args[0].map(({id}) => id),
          ["t1"],
        );
      });

      // The answer moves the set, so the frame telling the same pair finds nothing to move. One
      // that tells of something else leaves the set to that frame, since the row at the pair's
      // other end isn't stored before it either.
      for (const [op, delta, holders] of [
        ["add_relationship", "put_relationship", ["t9", "t1"]],
        ["delete_relationship", "unsync_relationship", ["t9"]],
      ]) {
        it(`writes the row whose set an answer moved with the frame telling the pair: ${op}`, () => {
          if (op === "delete_relationship") {
            LocalDatabase.replaceFacts(TASK, "projects", "t1", ["p1"]);
            LocalDatabase.replaceFacts(PROJECT, "holders", "p1", ["t9", "t1"]);
          }

          const batch = new Batch("todos");

          batch.append({
            entity_id: "t1",
            entity_type: TASK,
            op,
            relationship: "projects",
            stamp: "2026-01-01T00:00:00.000Z",
            target_id: "p1",
          });

          Overlay.push(batch);
          Overlay.promote(batch, {});

          assert.deepStrictEqual(
            [...LocalDatabase.baseTargetIds(PROJECT, "holders", "p1")],
            holders,
          );

          eventSource.listeners.sync_deltas({
            data: frame({deltas: {put_entity: {[TASK]: [{id: "t5"}]}}}),
          });

          eventSource.listeners.sync_deltas({
            data: frame({
              deltas: {
                [delta]: {
                  [TASK]: [
                    {id: "t1", relationship: "projects", target_id: "p1"},
                  ],
                },
              },
            }),
          });

          assert.deepStrictEqual(
            persisting.firstCall.args[0].map(({id}) => id),
            ["t5"],
          );

          const [records] = persisting.secondCall.args;

          assert.deepStrictEqual(
            records.map(({id}) => id),
            ["t1", "p1"],
          );

          assert.deepStrictEqual(records[1].facts.holders, holders);
        });
      }

      it("is worked out when new rules add the inverse, and isn't written", () => {
        const entries = {
          [PROJECT]: {
            derived: {},
            inverses: globalThis.Hologram.sync.model[PROJECT].inverses,
            operations: [],
            policy: {},
          },
        };

        globalThis.Hologram.sync.model[PROJECT].inverses = {};
        Model.reset();
        LocalDatabase.reset();
        LocalDatabase.putRow(TASK, {id: "t1"});
        LocalDatabase.putRow(PROJECT, {id: "p1"});
        LocalDatabase.replaceFacts(TASK, "projects", "t1", ["p1"]);

        SyncStream.receiveFrame(
          "sync_rules",
          {policy_digest: "fedcba9876543210", rules: entries},
          false,
        );

        assert.deepStrictEqual(
          LocalDatabase.baseTargetIds(PROJECT, "holders", "p1"),
          new Set(["t1"]),
        );

        eventSource.listeners.sync_deltas({
          data: frame({deltas: {put_entity: {[TASK]: [{id: "t5"}]}}}),
        });

        assert.deepStrictEqual(
          persisting.firstCall.args[0].map(({id}) => id),
          ["t5"],
        );
      });

      it("is written by the marker that works it out", () => {
        eventSource.listeners.sync_deltas({
          data: frame({deltas: {put_entity: {[PROJECT]: [{id: "p1"}]}}}),
        });

        eventSource.listeners.synced({
          data: JSON.stringify({cursor: null, scope: "types", types: [TASK]}),
        });

        const [records] = persisting.secondCall.args;

        assert.deepStrictEqual(
          records.map(({facts, id}) => [id, facts]),
          [["p1", {holders: []}]],
        );
      });

      // The record stored before the marker lacks the set.
      it("is written by the marker that finds it as it was", () => {
        LocalDatabase.replaceFacts(TASK, "projects", "t1", ["p1"]);
        LocalDatabase.replaceFacts(PROJECT, "holders", "p1", ["t1"]);

        eventSource.listeners.sync_deltas({
          data: frame({deltas: {put_entity: {[PROJECT]: [{id: "p1"}]}}}),
        });

        eventSource.listeners.synced({
          data: JSON.stringify({cursor: null, scope: "types", types: [TASK]}),
        });

        const facts = (call) => call.args[0].map(({facts, id}) => [id, facts]);

        assert.deepStrictEqual(facts(persisting.firstCall), [["p1", {}]]);

        assert.deepStrictEqual(facts(persisting.secondCall), [
          ["p1", {holders: ["t1"]}],
        ]);
      });

      // The store holds the pair on one side only, since a frame about something else stored the row
      // at one end between the answer and the pair's own frame.
      describe("after a reload with a pair stored on one side only", () => {
        let store;

        const answer = (op) => {
          const batch = new Batch("todos");

          batch.append({
            entity_id: "t1",
            entity_type: TASK,
            op,
            relationship: "projects",
            stamp: "2026-01-01T00:00:00.000Z",
            target_id: "p1",
          });

          Overlay.push(batch);
          Overlay.promote(batch, {});
        };

        const send = (deltas) =>
          eventSource.listeners.sync_deltas({data: frame({deltas})});

        const seed = (projects, holders) =>
          send({
            put_entity: {
              [PROJECT]: [{holders, id: "p1"}],
              [TASK]: [
                {id: "t1", projects},
                {id: "t2", projects: []},
              ],
            },
          });

        const reload = () => {
          LocalDatabase.reset();
          LocalDatabase.restore(
            structuredClone([...store.values()]),
            null,
            "1.1",
            true,
          );
        };

        // The pair is gone by now, and the server names the inverse another way.
        const catchUpRows = () =>
          send({
            put_entity: {
              [PROJECT]: [{articles: [], id: "p1"}],
              [TASK]: [{id: "t1", projects: []}],
            },
          });

        const catchUp = () => {
          catchUpRows();

          eventSource.listeners.synced({
            data: JSON.stringify({cursor: null, scope: "all"}),
          });
        };

        const storedHolders = () => store.get(`${PROJECT} p1`).facts.holders;

        beforeEach(() => {
          store = new Map();

          persisting.callsFake((records) => {
            for (const record of records) {
              // eslint-disable-next-line hologram/no-term-field-access -- not a term
              store.set(`${record.type} ${record.id}`, structuredClone(record));
            }

            return null;
          });

          LocalDatabase.reset();
        });

        it("drops one an answer added", () => {
          seed([], []);
          answer("add_relationship");

          send({
            put_relationship: {
              [TASK]: [{id: "t2", relationship: "projects", target_id: "p1"}],
            },
          });

          assert.deepStrictEqual(storedHolders(), ["t1", "t2"]);
          assert.deepStrictEqual(store.get(`${TASK} t1`).facts.projects, []);

          reload();
          catchUp();

          assert.deepStrictEqual(
            LocalDatabase.baseTargetIds(PROJECT, "holders", "p1"),
            new Set(["t2"]),
          );

          assert.deepStrictEqual(storedHolders(), ["t2"]);
        });

        it("drops one at the next load when the tab closes before the marker", () => {
          seed([], ["t1"]);
          reload();
          catchUpRows();

          assert.isUndefined(storedHolders());

          reload();

          assert.deepStrictEqual(
            LocalDatabase.baseTargetIds(PROJECT, "holders", "p1"),
            new Set(),
          );
        });

        // The refill forgets the sets that waited, and the rows it puts are noted again.
        it("drops one a page filed at the marker of a refill", () => {
          seed(["p1"], ["t1"]);

          const records = structuredClone([...store.values()]);
          delete records.find(({id}) => id === "p1").facts.holders;

          LocalDatabase.reset();
          LocalDatabase.putRow(PROJECT, {id: "p1"});
          LocalDatabase.replaceFacts(PROJECT, "holders", "p1", ["t1", "t2"]);
          LocalDatabase.markCarried(PROJECT, "p1");
          LocalDatabase.restore(records, null, "1.1", true);
          LocalDatabase.beginRefill();

          send({
            put_entity: {
              [PROJECT]: [{articles: ["t1"], id: "p1"}],
              [TASK]: [
                {id: "t1", projects: ["p1"]},
                {id: "t2", projects: []},
              ],
            },
          });

          assert.deepStrictEqual(
            LocalDatabase.baseTargetIds(PROJECT, "holders", "p1"),
            new Set(["t1", "t2"]),
          );

          eventSource.listeners.synced({
            data: JSON.stringify({cursor: null, scope: "all"}),
          });

          assert.deepStrictEqual(
            LocalDatabase.baseTargetIds(PROJECT, "holders", "p1"),
            new Set(["t1"]),
          );

          assert.deepStrictEqual(storedHolders(), ["t1"]);
        });

        it("drops one an answer removed", () => {
          seed(["p1"], ["t1"]);
          answer("delete_relationship");
          send({patch_entity: {[TASK]: [{id: "t1", title: "a"}]}});

          assert.deepStrictEqual(storedHolders(), ["t1"]);
          assert.deepStrictEqual(store.get(`${TASK} t1`).facts.projects, []);

          reload();
          catchUp();

          assert.deepStrictEqual(
            LocalDatabase.baseTargetIds(PROJECT, "holders", "p1"),
            new Set(),
          );

          assert.deepStrictEqual(storedHolders(), []);
        });
      });

      it("is written by a marker that changes nothing else", () => {
        sinon.stub(LocalDatabase, "markTypesSynced").callsFake(() => {
          LocalDatabase.addFact(TASK, "projects", "t1", "p1");

          return new Set();
        });

        eventSource.listeners.synced({
          data: JSON.stringify({cursor: null, scope: "types", types: []}),
        });

        sinon.assert.calledOnceWithExactly(
          persisting,
          LocalDatabase.records([`${PROJECT} p1`]),
          null,
          [],
          null,
          null,
          [],
        );
      });

      it("isn't written by a marker when an answer moved it before", () => {
        LocalDatabase.addFact(TASK, "projects", "t1", "p1");

        eventSource.listeners.synced({
          data: JSON.stringify({cursor: null, scope: "types", types: []}),
        });

        sinon.assert.notCalled(persisting);
      });

      it("is written with the marks standing on the row holding the set", () => {
        const batch = pageBatch(7, "p1");
        batch.writes[0].entity_type = PROJECT;
        batch.include(new Set([`${PROJECT} p1`]));

        Batches.pending = [batch];
        Overlay.push(batch);

        eventSource.listeners.sync_deltas({data: edge});

        assert.deepStrictEqual(persisting.firstCall.args[5], [
          {indexes: [0], seq: 7},
        ]);
      });
    });

    describe("a patch of a page's row", () => {
      const patch = (changes) =>
        frame({deltas: {patch_entity: {[TASK]: [{id: "t1", ...changes}]}}});

      let batch, persisting;

      beforeEach(() => {
        globalThis.Hologram.sync.model[TASK].attributes.likes = "integer";
        Model.reset();

        LocalDatabase.putRow(TASK, {id: "t1", likes: 2, title: "old"});
        LocalDatabase.markCarried(TASK, "t1");

        batch = pageBatch(7, "t1", "t2");
        Batches.pending = [batch];
        Overlay.push(batch);

        persisting = sinon.stub(Durability, "persistFrame");
      });

      it("stores the marks standing on the row with it", () => {
        eventSource.listeners.sync_deltas({data: patch({title: "new"})});

        assert.deepStrictEqual(persisting.firstCall.args[5], [
          {indexes: [0], seq: 7},
        ]);

        // The copy is still the page's, which a later patch can replace the counter of.
        assert.deepStrictEqual(batch.syncedWriteIndexes, new Set());
      });

      it("stores no mark when it brings the counter", () => {
        eventSource.listeners.sync_deltas({data: patch({likes: 1})});

        assert.deepStrictEqual(persisting.firstCall.args[5], []);
      });
    });

    // Mid-fill frames name no place, and the adapter leaves the stored one standing rather than
    // clearing it - so the null is passed on rather than filtered out here.
    it("passes a frame naming no place straight through", () => {
      const persisting = sinon.stub(Durability, "persistFrame");

      eventSource.listeners.sync_deltas({data: frame({cursor: null})});

      assert.isNull(persisting.firstCall.args[1]);
    });

    it("moves the final point once the frame's rows are in, and writes it", () => {
      const persisting = sinon.stub(Durability, "persistFrame");

      LocalDatabase.raiseFinal(10);

      eventSource.listeners.sync_deltas({
        data: frame({
          deltas: {
            put_entity: {
              [TASK]: [
                {
                  id: "t1",
                  server_created_seq: 12,
                  server_updated_seq: 12,
                  title: "Draft copy",
                },
              ],
            },
          },
          final_seq: 12,
        }),
      });

      assert.equal(LocalDatabase.finalSeq(), 12);
      assert.equal(LocalDatabase.baseRow(TASK, "t1").server_created_seq, 12);

      assert.deepStrictEqual(
        persisting.firstCall.args[0],
        LocalDatabase.records([`${TASK} t1`]),
      );

      assert.equal(persisting.firstCall.args[0][0].row.server_created_seq, 12);
      assert.equal(persisting.firstCall.args[1], "Nzc4LjA");
      assert.equal(persisting.firstCall.args[3], 12);
    });

    // Past what a JavaScript number holds exactly, the frame spells both as their decimal text.
    it("files a big number the frame's big final point reaches", () => {
      sinon.stub(Durability, "persistFrame");

      LocalDatabase.raiseFinal(10);

      eventSource.listeners.sync_deltas({
        data: frame({
          deltas: {
            put_entity: {
              [TASK]: [
                {
                  id: "t1",
                  server_created_seq: "9007199254740993",
                  server_updated_seq: "9007199254740993",
                  title: "Draft copy",
                },
              ],
            },
          },
          final_seq: "9007199254740993",
        }),
      });

      assert.strictEqual(
        LocalDatabase.baseRow(TASK, "t1").server_created_seq,
        9007199254740993n,
      );
    });

    it("holds a number back when the frame moves the point short of it", () => {
      LocalDatabase.raiseFinal(10);

      eventSource.listeners.sync_deltas({
        data: frame({
          deltas: {
            put_entity: {
              [TASK]: [
                {
                  id: "t1",
                  server_created_seq: 14,
                  server_updated_seq: 14,
                  title: "Draft copy",
                },
              ],
            },
          },
          final_seq: 12,
        }),
      });

      assert.isNull(LocalDatabase.baseRow(TASK, "t1").server_created_seq);

      assert.equal(
        LocalDatabase.waitingNumbers(TASK, "t1").numbers.server_created_seq,
        14,
      );
    });

    // Each node works out its own point, so one the stream reconnected to can be behind.
    it("keeps the highest point across frames", () => {
      eventSource.listeners.sync_deltas({data: frame({final_seq: 20})});
      eventSource.listeners.sync_deltas({data: frame({final_seq: 15})});

      assert.equal(LocalDatabase.finalSeq(), 20);
    });

    it("keeps the place the frame leaves the client at", () => {
      eventSource.listeners.sync_deltas({data: frame()});

      assert.equal(SyncStream.syncCursor, "Nzc4LjA");
    });

    // Mid-fill the server hands over no place, because a client holding part of a pot could not
    // honour the claim one makes - and a client that forgot the place it DID have would come
    // back asking only for what changed since a moment it never reached.
    it("keeps the place it already had when a frame names none", () => {
      eventSource.listeners.sync_deltas({data: frame()});
      eventSource.listeners.sync_deltas({data: frame({cursor: null})});

      assert.equal(SyncStream.syncCursor, "Nzc4LjA");
    });

    // The frame says how far this client's own batches are applied in what it carries, and the
    // writes of those batches stop being folded on top - which for a moved counter is the whole
    // difference between the number the server holds and one more than it.
    it("lands the writes of the batches the frame names", () => {
      const batch = pendingWrite("t1");

      eventSource.listeners.sync_deltas({data: frame({applied_seq: 1})});

      assert.isTrue(batch.isLanded(0));
    });

    it("lands nothing for a frame naming no number", () => {
      const batch = pendingWrite("t1");

      eventSource.listeners.sync_deltas({data: frame()});

      assert.isFalse(batch.isLanded(0));
    });

    // The frame carries a row this batch never wrote, so nothing of it is in what arrived.
    it("lands nothing on a batch whose rows the frame does not carry", () => {
      const batch = pendingWrite("t9");

      eventSource.listeners.sync_deltas({data: frame({applied_seq: 1})});

      assert.isFalse(batch.isLanded(0));
    });

    it("schedules a repaint rather than repainting in the handler", () => {
      const renderStub = sinon.stub(PageRender, "render");

      // A page is mounted: before the first mount there is nothing to repaint.
      sinon
        .stub(MountedPage, "module")
        .returns(Type.atom("Elixir.MyApp.BoardPage"));

      eventSource.listeners.sync_deltas({data: frame()});

      sinon.assert.notCalled(renderStub);
      assert.equal(animationFrames.length, 1);

      animationFrames[0]();

      sinon.assert.calledOnce(renderStub);
    });

    // A fill arrives as a burst of frames, and a repaint per frame would be work nobody sees.
    it("schedules one repaint however many frames arrive before it runs", () => {
      eventSource.listeners.sync_deltas({data: frame()});
      eventSource.listeners.sync_deltas({data: frame()});
      eventSource.listeners.sync_deltas({data: frame()});

      assert.equal(animationFrames.length, 1);
    });

    // Between the destination's markup going up and its mount, the page on screen is one the
    // registry cannot answer for - the window an action is held in rather than run. Rendering
    // there would draw the page being left over the destination's virtual document.
    it("stands down from a repaint that lands mid-navigation", () => {
      const renderStub = sinon.stub(PageRender, "render");

      eventSource.listeners.sync_deltas({data: frame()});

      PageEpochs.domEpoch = PageEpochs.registryEpoch + 1;

      animationFrames[0]();

      sinon.assert.notCalled(renderStub);
    });

    it("schedules the next repaint once the scheduled one has run", () => {
      sinon.stub(PageRender, "render");

      eventSource.listeners.sync_deltas({data: frame()});
      animationFrames[0]();

      eventSource.listeners.sync_deltas({data: frame()});

      assert.equal(animationFrames.length, 2);
    });
  });

  describe("sync_session event", () => {
    const session = () =>
      eventSource.listeners.sync_session({
        data: JSON.stringify({protocol_version: 3, token: "my_token"}),
      });

    it("starts asking the session", () => {
      const starting = sinon.stub(LazyQueries, "started");

      session();

      sinon.assert.calledOnceWithExactly(starting, "my_token");
    });

    it("is dropped in a tab that doesn't lead its group", () => {
      const starting = sinon.stub(LazyQueries, "started");
      const originalLeader = Tabs.leader;
      Tabs.leader = false;

      try {
        session();
      } finally {
        Tabs.leader = originalLeader;
      }

      sinon.assert.notCalled(starting);
    });

    it("is dropped while the tab waits to hear who its stream serves", () => {
      const starting = sinon.stub(LazyQueries, "started");
      SyncStream.awaitingIdentity = true;

      session();

      sinon.assert.notCalled(starting);
    });
  });

  describe("sync_query event", () => {
    const TASK = "MyApp.Task";

    const query = (frame) =>
      eventSource.listeners.sync_query({
        data: JSON.stringify({protocol_version: 3, ...frame}),
      });

    beforeEach(() => {
      LazyQueries.reset();
      LazyQueries.show(
        new Map([
          [
            "my_key",
            {
              args: [],
              cids: new Set([null]),
              field: "tasks",
              module: "MyApp.Board",
              term: {
                cardinality: "set",
                entity: TASK,
                filter: [],
                include: {},
                skip: null,
                sort: [],
                take: null,
              },
            },
          ],
        ]),
      );

      sinon.stub(Client, "sendSyncOps").resolves(204);
      LazyQueries.started("my_token");
    });

    afterEach(() => {
      LazyQueries.reset();
    });

    it("takes a ready query's answer, and schedules a render", () => {
      query({applied_seq: 4, ids: ["t2", "t1"], key: "my_key", scope: "ready"});

      assert.equal(LocalDatabase.queryState("my_key"), "ready");
      assert.deepStrictEqual(LocalDatabase.queryRootIds("my_key"), [
        "t2",
        "t1",
      ]);
      assert.equal(LocalDatabase.queryAppliedSeq("my_key"), 4);
      assert.equal(animationFrames.length, 1);
    });

    it("takes a live count, and schedules a render", () => {
      query({applied_seq: null, key: "my_key", n: 0, scope: "count"});

      assert.equal(LocalDatabase.liveCount("my_key"), 0);
      assert.equal(animationFrames.length, 1);
    });

    for (const reason of ["raised", "stale"]) {
      it(`makes a refused query stale, and asks the person to reload (${reason})`, () => {
        query({key: "my_key", reason, scope: "refused"});

        assert.equal(LocalDatabase.queryState("my_key"), "stale");
        assert.isTrue(SyncStream.isStopped());
        assert.equal(animationFrames.length, 1);

        // The other tabs of the group aren't stopped by it.
        assert.isNull(SyncStream.stopReason);
      });
    }

    it("makes a query over the limit stale, and goes on being served", () => {
      const refusing = sinon.spy(LazyQueries, "refused");

      query({key: "my_key", reason: "limit", scope: "refused"});

      sinon.assert.calledOnceWithExactly(refusing, "my_key", "limit", [
        LazyQueries.askedAs("my_key"),
      ]);

      assert.equal(LocalDatabase.queryState("my_key"), "stale");
      assert.isFalse(SyncStream.isStopped());
      assert.equal(animationFrames.length, 1);
    });

    it("closes a refused query this tab no longer shows, and asks no person to reload", () => {
      LocalDatabase.readyQuery("my_key", [], null);
      LazyQueries.show(new Map());

      query({key: "my_key", reason: "stale", scope: "refused"});

      assert.isFalse(LazyQueries.isOpen("my_key"));
      assert.isNull(LocalDatabase.queryState("my_key"));
      assert.isFalse(SyncStream.isStopped());
    });

    it("closes the queries no longer shown when one is over the limit, and tells every tab", () => {
      const telling = sinon.stub(Tabs, "post");

      LocalDatabase.readyQuery("my_key", [], null);
      LazyQueries.show(new Map());

      query({key: "other", reason: "limit", scope: "refused"});

      assert.isFalse(LazyQueries.isOpen("my_key"));
      sinon.assert.calledOnce(telling);
      assert.equal(telling.firstCall.args[0].frame.reason, "limit");
    });

    it("lets go of an answer to a query that isn't open", () => {
      query({applied_seq: null, ids: [], key: "other", scope: "ready"});
      query({applied_seq: null, key: "other", n: 1, scope: "count"});
      query({key: "other", reason: "stale", scope: "refused"});

      assert.isNull(LocalDatabase.queryState("other"));
      assert.isNull(LocalDatabase.liveCount("other"));
      assert.isFalse(SyncStream.isStopped());
      assert.equal(animationFrames.length, 0);
    });

    it("passes over a scope it does not know", () => {
      query({key: "my_key", scope: "something_newer"});

      assert.equal(animationFrames.length, 0);
    });

    it("is dropped in a tab that doesn't lead its group", () => {
      const originalLeader = Tabs.leader;
      Tabs.leader = false;

      try {
        query({applied_seq: null, ids: [], key: "my_key", scope: "ready"});
      } finally {
        Tabs.leader = originalLeader;
      }

      assert.isNull(LocalDatabase.queryState("my_key"));
    });

    it("isn't told to the group when no other tab shows the query", () => {
      const telling = sinon.stub(Tabs, "post");

      query({applied_seq: null, ids: [], key: "my_key", scope: "ready"});

      sinon.assert.notCalled(telling);
    });

    describe("to a query another tab shows", () => {
      const THEIRS = {
        args: [1],
        field: "tasks",
        module: "MyApp.Board",
        size: 0,
      };

      let telling;

      beforeEach(() => {
        LazyQueries.takeTab("tab_2", [["their_key", THEIRS]], []);

        telling = sinon.stub(Tabs, "post");
      });

      it("is taken, and told to the group", () => {
        const frame = {
          applied_seq: 4,
          ids: ["t1"],
          key: "their_key",
          protocol_version: 3,
          scope: "ready",
        };

        query(frame);

        assert.equal(LocalDatabase.queryState("their_key"), "ready");
        sinon.assert.calledOnceWithExactly(telling, {frame, kind: "query"});
      });

      it("asks no person at this tab to reload when it is refused, and tells the group the ways", async () => {
        // The POST the other tab's query waited for.
        await Promise.resolve();
        await Promise.resolve();

        query({key: "their_key", reason: "stale", scope: "refused"});

        assert.equal(LocalDatabase.queryState("their_key"), "stale");
        assert.isFalse(SyncStream.isStopped());

        assert.deepStrictEqual(telling.firstCall.args[0].frame.ways, [
          '["MyApp.Board","tasks",[1]]',
        ]);
      });

      it("isn't told as refused while another way of asking it is left", async () => {
        LazyQueries.takeTab(
          "tab_3",
          [["their_key", {...THEIRS, module: "MyApp.New"}]],
          [],
        );

        await Promise.resolve();
        await Promise.resolve();

        query({key: "their_key", reason: "stale", scope: "refused"});

        assert.isNull(LocalDatabase.queryState("their_key"));
        sinon.assert.notCalled(telling);
      });
    });

    describe("of held rows", () => {
      const PROJECT = "MyApp.Project";

      let persisting;

      beforeEach(() => {
        globalThis.Hologram.sync = {
          lazyTypes: [TASK],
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

        persisting = sinon
          .stub(Durability, "persistFrame")
          .returns(Promise.resolve());

        LocalDatabase.putRow(PROJECT, {id: "p1"});
        LocalDatabase.putRow(TASK, {id: "t1"});
        LocalDatabase.markCarried(TASK, "t1");
        LocalDatabase.replaceFacts(PROJECT, "tasks", "p1", ["t1", "t2"]);
      });

      afterEach(() => {
        delete globalThis.Hologram.sync;
        Model.reset();
      });

      it("stores them as rows the stream vouched for", () => {
        query({ids: {[TASK]: ["t1", "t3"]}, links: {}, scope: "held"});

        assert.deepStrictEqual(LocalDatabase.carriedEntries(), []);

        const [records, cursor] = persisting.firstCall.args;

        assert.deepStrictEqual(
          records.map(({id, row}) => [id, row]),
          [["t1", {id: "t1"}]],
        );

        assert.isNull(cursor);
      });

      it("leaves a page's answer standing for them when they are as the page brought them", () => {
        LocalDatabase.adoptSyncTokensDigest("digest-1");
        LocalDatabase.noteLogSeq(TASK, "t1", 50);

        PageAnswers.file({
          syncAnswers: {a_query: ["t1"]},
          syncLogSeq: 50,
          syncPoint: "50",
          syncRebuildSeq: 0,
          syncRows: {put_entity: {[TASK]: [{id: "t1"}]}},
          syncTokensDigest: "digest-1",
        });

        const [page] = PageAnswers.copyRead(TASK, "t1").pages;

        query({
          ids: {[TASK]: ["t1"]},
          links: {},
          log_seq: 60,
          scope: "held",
        });

        assert.equal(LocalDatabase.logSeq(TASK, "t1"), 60);
        assert.isTrue(page.isAnswered(TASK, "t1"));
      });

      it("drops the pairs naming them, here and in the store", () => {
        query({ids: {[TASK]: ["t1"]}, links: {}, scope: "held"});

        assert.deepStrictEqual(
          LocalDatabase.baseTargetIds(PROJECT, "tasks", "p1"),
          new Set(["t2"]),
        );

        assert.deepStrictEqual(persisting.firstCall.args[2], [
          {id: "p1", relationship: "tasks", targetIds: ["t1"], type: PROJECT},
        ]);

        assert.equal(animationFrames.length, 1);
      });

      it("keeps the pairs that stand, here and in the store, and adds the ones not here yet", () => {
        LocalDatabase.replaceFacts(PROJECT, "tasks", "p1", ["t1", "t2", "t4"]);

        query({
          ids: {[TASK]: ["t1", "t3", "t4"]},
          links: {[PROJECT]: {tasks: {p1: ["t1", "t3"]}}},
          scope: "held",
        });

        assert.deepStrictEqual(
          LocalDatabase.baseTargetIds(PROJECT, "tasks", "p1"),
          new Set(["t1", "t2", "t3"]),
        );

        assert.deepStrictEqual(persisting.firstCall.args[2], [
          {id: "p1", relationship: "tasks", targetIds: ["t4"], type: PROJECT},
        ]);
      });

      it("stores the links filed under them", () => {
        LocalDatabase.putRow(PROJECT, {id: "p2"});

        query({
          ids: {[PROJECT]: ["p2"], [TASK]: ["t1"]},
          links: {[PROJECT]: {tasks: {p2: ["t1"]}}},
          scope: "held",
        });

        const record = persisting.firstCall.args[0].find(({id}) => id === "p2");

        assert.deepStrictEqual(record.facts, {tasks: ["t1"]});
      });

      // A server of a later build can name an inverse this bundle doesn't have.
      it("passes over a link under a name the model doesn't have", () => {
        query({
          ids: {[TASK]: ["t1"]},
          links: {
            [PROJECT]: {tasks: {p1: ["t1"]}},
            [TASK]: {holders: {t1: ["p1"]}},
          },
          log_seq: 7,
          scope: "held",
        });

        assert.isFalse(LocalDatabase.hasFacts(TASK, "holders", "t1"));

        assert.deepStrictEqual(
          LocalDatabase.baseTargetIds(PROJECT, "tasks", "p1"),
          new Set(["t1", "t2"]),
        );

        assert.deepStrictEqual(persisting.firstCall.args[0], [
          {facts: {}, id: "t1", logSeq: 7, row: {id: "t1"}, type: TASK},
        ]);
      });

      // The session tells such a row's sets alone, and a server of another build names one another way.
      describe("with an inverse set reversing a to-many of a type synced whole", () => {
        const confirm = () => {
          query({
            ids: {[TASK]: ["t1"]},
            links: {[PROJECT]: {tasks: {p1: ["t1"]}}},
            log_seq: 7,
            scope: "held",
          });

          return persisting.firstCall.args[0].find(({id}) => id === "t1").facts;
        };

        beforeEach(() => {
          globalThis.Hologram.sync.model[TASK].inverses = {
            holders: {
              forward: "tasks",
              reference: false,
              sort: [],
              toMany: true,
              type: PROJECT,
            },
          };

          Model.reset();
          LocalDatabase.markAllSynced();
          LocalDatabase.putRow(PROJECT, {id: "p1"});
          LocalDatabase.replaceFacts(PROJECT, "tasks", "p1", ["t1", "t2"]);
        });

        it("works out the set a row has none for, and stores it", () => {
          assert.deepStrictEqual(confirm(), {holders: ["p1"]});
        });

        // A page rendered before p2 lost the pair filed the set.
        it("takes a member no pair names out of a filed set, and stores it", () => {
          LocalDatabase.putRow(PROJECT, {id: "p2"});
          LocalDatabase.replaceFacts(PROJECT, "tasks", "p2", []);
          LocalDatabase.replaceFacts(TASK, "holders", "t1", ["p1", "p2"]);

          assert.deepStrictEqual(confirm(), {holders: ["p1"]});
        });

        it("takes one out in a tab that follows, which holds the row already", () => {
          LocalDatabase.unmarkCarried(TASK, "t1");
          LocalDatabase.replaceFacts(TASK, "holders", "t1", ["p1", "p2"]);

          SyncStream.receiveGroupHeld(
            {[TASK]: ["t1"]},
            {[PROJECT]: {tasks: {p1: ["t1"]}}},
            [],
          );

          assert.deepStrictEqual(
            LocalDatabase.baseTargetIds(TASK, "holders", "t1"),
            new Set(["p1"]),
          );

          assert.deepStrictEqual(LocalDatabase.takeMovedInverseKeys(), []);
        });

        describe("that reverses something else on the server, with the type lazy", () => {
          const ids = {[TASK]: ["t1"]};
          const inverses = {[TASK]: {holders: [PROJECT, "draft_tasks"]}};

          const links = {
            [PROJECT]: {tasks: {p1: ["t1"]}},
            [TASK]: {holders: {t1: ["p2"]}},
          };

          // Lazy, since a set of a type synced whole is worked out afresh from the pairs either way.
          beforeEach(() => {
            globalThis.Hologram.sync.lazyTypes = [PROJECT];
            LocalDatabase.putRow(PROJECT, {id: "p2"});
            LocalDatabase.replaceFacts(TASK, "holders", "t1", ["p1"]);
          });

          it("passes over its links, and tells the group of them as they came", () => {
            const telling = sinon.stub(Tabs, "post");

            query({ids, inverses, links, log_seq: 7, scope: "held"});

            const [record] = persisting.firstCall.args[0];
            const [message] = telling.firstCall.args;

            assert.deepStrictEqual(record.facts, {holders: ["p1"]});
            assert.equal(record.logSeq, 7);
            assert.deepStrictEqual(message.inverses, inverses);
            assert.deepStrictEqual(message.links, links);
          });

          it("passes over its links in a tab that follows", () => {
            SyncStream.receiveGroupHeld(ids, links, [], undefined, inverses);

            assert.deepStrictEqual(
              LocalDatabase.baseTargetIds(TASK, "holders", "t1"),
              new Set(["p1"]),
            );
          });

          it("keeps no pair by its links", () => {
            LocalDatabase.putRow(TASK, {id: "t2"});
            LocalDatabase.replaceFacts(TASK, "holders", "t2", ["p1", "p2"]);

            SyncStream.receiveGroupHeld(
              {[PROJECT]: ["p2"]},
              {[TASK]: {holders: {t2: ["p2"]}}},
              [],
              undefined,
              inverses,
            );

            assert.deepStrictEqual(
              LocalDatabase.baseTargetIds(TASK, "holders", "t2"),
              new Set(["p1"]),
            );
          });
        });

        // Such a tab replays what it held before it asks its group what is complete.
        it("takes one out at the marker in a tab that follows and hears the rows before it", () => {
          LocalDatabase.beginRefill();
          LocalDatabase.unmarkCarried(PROJECT, "p1");
          LocalDatabase.unmarkCarried(TASK, "t1");
          LocalDatabase.replaceFacts(TASK, "holders", "t1", ["p1", "p2"]);

          SyncStream.receiveGroupHeld(
            {[TASK]: ["t1"]},
            {[PROJECT]: {tasks: {p1: ["t1"]}}},
            [],
          );

          assert.deepStrictEqual(
            LocalDatabase.baseTargetIds(TASK, "holders", "t1"),
            new Set(["p1", "p2"]),
          );

          LocalDatabase.markAllSynced();

          assert.deepStrictEqual(
            LocalDatabase.baseTargetIds(TASK, "holders", "t1"),
            new Set(["p1"]),
          );
        });
      });

      describe("with an inverse set reversing a to-many of a lazy type", () => {
        beforeEach(() => {
          globalThis.Hologram.sync.model[PROJECT].inverses = {
            holders: {
              forward: "projects",
              reference: false,
              sort: [],
              toMany: true,
              type: TASK,
            },
          };

          globalThis.Hologram.sync.model[TASK].relationships = {
            projects: {toMany: true, type: PROJECT},
          };

          Model.reset();
        });

        it("starts the set of a held row from the links", () => {
          query({
            ids: {[TASK]: ["t1"]},
            links: {[TASK]: {projects: {t1: ["p1", "p2"]}}},
            scope: "held",
          });

          assert.deepStrictEqual(
            LocalDatabase.baseTargetIds(PROJECT, "holders", "p1"),
            new Set(["t1"]),
          );

          assert.isFalse(LocalDatabase.hasFacts(PROJECT, "holders", "p2"));
        });

        // No marker comes for a lazy type, so a set left waiting for one would never be stored.
        it("stores a confirmed row with its set", () => {
          LocalDatabase.markAllSynced();
          LocalDatabase.replaceFacts(PROJECT, "holders", "p1", ["t1"]);

          query({
            ids: {[PROJECT]: ["p1"]},
            links: {[TASK]: {projects: {t1: ["p1"]}}},
            scope: "held",
          });

          const [records] = persisting.firstCall.args;

          assert.deepStrictEqual(
            records.find(({id}) => id === "p1").facts.holders,
            ["t1"],
          );
        });

        it("stores a row whose set the links changed, beside the ones told", () => {
          LocalDatabase.replaceFacts(PROJECT, "holders", "p1", []);

          query({
            ids: {[TASK]: ["t1"]},
            links: {[TASK]: {projects: {t1: ["p1"]}}},
            scope: "held",
          });

          const [records] = persisting.firstCall.args;

          assert.deepStrictEqual(
            records.map(({id}) => id),
            ["t1", "p1"],
          );

          assert.deepStrictEqual(records[1].facts.holders, ["t1"]);
        });

        it("doesn't store a row a page carried whose set the links changed", () => {
          LocalDatabase.markCarried(PROJECT, "p1");
          LocalDatabase.replaceFacts(PROJECT, "holders", "p1", []);

          query({
            ids: {[TASK]: ["t1"]},
            links: {[TASK]: {projects: {t1: ["p1"]}}},
            scope: "held",
          });

          assert.deepStrictEqual(
            persisting.firstCall.args[0].map(({id}) => id),
            ["t1"],
          );
        });

        it("stores nothing for no rows when an answer moved a set before", () => {
          LocalDatabase.replaceFacts(PROJECT, "holders", "p1", []);
          LocalDatabase.addFact(TASK, "projects", "t1", "p1");

          query({ids: {[TASK]: []}, links: {}, scope: "held"});

          sinon.assert.notCalled(persisting);
        });

        // The links name the pair under the to-many alone, so the set loses it before it's filed
        // again.
        it("keeps a pair that stands in the stored set", () => {
          LocalDatabase.replaceFacts(TASK, "projects", "t1", ["p1"]);
          LocalDatabase.replaceFacts(PROJECT, "holders", "p1", ["t1", "t2"]);

          query({
            ids: {[TASK]: ["t1", "t2"]},
            links: {[TASK]: {projects: {t1: ["p1"]}}},
            scope: "held",
          });

          const [records, _cursor, factRemovals] = persisting.firstCall.args;

          assert.deepStrictEqual(
            records.find(({id}) => id === "p1").facts.holders,
            ["t1"],
          );

          assert.deepStrictEqual(
            factRemovals.filter(({relationship}) => relationship === "holders"),
            [
              {
                id: "p1",
                relationship: "holders",
                targetIds: ["t2"],
                type: PROJECT,
              },
            ],
          );
        });

        it("takes a row out of the set when its pair stands no longer", () => {
          LocalDatabase.replaceFacts(TASK, "projects", "t1", ["p1"]);
          LocalDatabase.replaceFacts(PROJECT, "holders", "p1", ["t1", "t9"]);

          query({ids: {[PROJECT]: ["p1"]}, links: {}, scope: "held"});

          assert.deepStrictEqual(
            LocalDatabase.baseTargetIds(PROJECT, "holders", "p1"),
            new Set(["t9"]),
          );
        });
      });

      it("keeps the pairs that stand both ways among rows of two types", () => {
        globalThis.Hologram.sync.model[TASK].relationships = {
          projects: {toMany: true, type: PROJECT},
        };

        Model.reset();

        LocalDatabase.replaceFacts(TASK, "projects", "t1", ["p1", "p2"]);

        query({
          ids: {[PROJECT]: ["p1", "p2"], [TASK]: ["t1", "t2"]},
          links: {
            [PROJECT]: {tasks: {p1: ["t1"]}},
            [TASK]: {projects: {t1: ["p1"]}},
          },
          scope: "held",
        });

        assert.deepStrictEqual(
          LocalDatabase.baseTargetIds(PROJECT, "tasks", "p1"),
          new Set(["t1"]),
        );

        assert.deepStrictEqual(
          LocalDatabase.baseTargetIds(TASK, "projects", "t1"),
          new Set(["p1"]),
        );

        assert.sameDeepMembers(persisting.firstCall.args[2], [
          {id: "p1", relationship: "tasks", targetIds: ["t2"], type: PROJECT},
          {id: "t1", relationship: "projects", targetIds: ["p2"], type: TASK},
        ]);
      });

      it("keeps a standing pair only the stored copy of a set names", () => {
        // The store is no newer than the page, so the page's set stays.
        LocalDatabase.noteCarriedPoint("10", "log_1");

        LocalDatabase.restore(
          [
            {
              facts: {tasks: ["t1", "t2", "t3", "t4"]},
              id: "p1",
              row: {id: "p1"},
              type: PROJECT,
              waiting: null,
            },
          ],
          null,
          "10.0",
          true,
          "log_1",
        );

        assert.deepStrictEqual(
          LocalDatabase.baseTargetIds(PROJECT, "tasks", "p1"),
          new Set(["t1", "t2"]),
        );

        query({
          ids: {[TASK]: ["t3", "t4"]},
          links: {[PROJECT]: {tasks: {p1: ["t3"]}}},
          scope: "held",
        });

        assert.deepStrictEqual(persisting.firstCall.args[2], [
          {id: "p1", relationship: "tasks", targetIds: ["t4"], type: PROJECT},
        ]);
      });

      it("keeps and adds the links the group tells of", () => {
        SyncStream.receiveGroupHeld(
          {[TASK]: ["t1", "t2", "t3"]},
          {[PROJECT]: {tasks: {p1: ["t1", "t3"]}}},
          [],
        );

        assert.deepStrictEqual(
          LocalDatabase.baseTargetIds(PROJECT, "tasks", "p1"),
          new Set(["t1", "t3"]),
        );
      });

      it("tells the group nothing of what the inverse sets reverse when the session doesn't say", () => {
        const telling = sinon.stub(Tabs, "post");

        query({ids: {[TASK]: ["t1"]}, links: {}, scope: "held"});

        assert.notProperty(telling.firstCall.args[0], "inverses");
      });

      it("tells the group of them once they are written down, with the rows a page carried", () => {
        const telling = sinon.stub(Tabs, "post");

        LocalDatabase.putRow(TASK, {id: "t4"});

        const ids = {[TASK]: ["t1", "t3", "t4"]};
        const links = {[PROJECT]: {tasks: {p1: ["t1"]}}};
        query({ids, links, scope: "held"});

        sinon.assert.calledOnce(telling);

        const [message, after] = telling.firstCall.args;

        assert.equal(message.kind, "held");
        assert.deepStrictEqual(message.ids, ids);
        assert.deepStrictEqual(message.links, links);

        assert.deepStrictEqual(
          message.records.map(({id, row}) => [id, row]),
          [["t1", {id: "t1"}]],
        );

        assert.strictEqual(after, persisting.firstCall.returnValue);
      });

      describe("with a move the page's copy includes", () => {
        let batch, telling;

        beforeEach(() => {
          telling = sinon.stub(Tabs, "post");

          LocalDatabase.putRow(TASK, {id: "t5"});
          LocalDatabase.markCarried(TASK, "t5");

          batch = pageBatch(7, "t5", "t1");
          Batches.pending = [batch];
          Overlay.push(batch);
        });

        afterEach(() => Batches.reset());

        it("stores the marks on them with them, and keeps them as page marks", () => {
          query({ids: {[TASK]: ["t1"]}, links: {}, scope: "held"});

          assert.deepStrictEqual(persisting.firstCall.args[5], [
            {indexes: [1], seq: 7},
          ]);

          assert.deepStrictEqual(batch.includedWriteIndexes, new Set([0, 1]));
          assert.deepStrictEqual(batch.syncedWriteIndexes, new Set());
        });

        it("shows the move again over a patch of the counter from before it", () => {
          globalThis.Hologram.sync.model[TASK].attributes.likes = "integer";
          Model.reset();

          LocalDatabase.putRow(TASK, {id: "t1", likes: 2});
          batch.include(new Set([`${TASK} t1`]));

          query({ids: {[TASK]: ["t1"]}, links: {}, scope: "held"});

          assert.equal(LocalDatabase.getRow(TASK, "t1").likes, 2);

          eventSource.listeners.sync_deltas({
            data: JSON.stringify({
              applied_seq: null,
              cursor: null,
              data_model_digest: null,
              deltas: {patch_entity: {[TASK]: [{id: "t1", likes: 1}]}},
            }),
          });

          assert.equal(LocalDatabase.baseRow(TASK, "t1").likes, 1);
          assert.equal(LocalDatabase.getRow(TASK, "t1").likes, 2);
        });

        it("tells the group of the marks on the rows it tells of", () => {
          query({ids: {[TASK]: ["t1"]}, links: {}, scope: "held"});

          assert.deepStrictEqual(telling.firstCall.args[0].landed, [
            {indexes: [1], seq: 7},
          ]);
        });

        it("tells the group of no marks when none is on the rows it tells of", () => {
          batch.forgetIncluded(TASK, "t1");

          query({ids: {[TASK]: ["t1"]}, links: {}, scope: "held"});

          assert.deepStrictEqual(telling.firstCall.args[0].landed, []);
        });

        it("stores and tells no marks for a batch with no number", () => {
          batch.seq = null;

          query({ids: {[TASK]: ["t1"]}, links: {}, scope: "held"});

          assert.deepStrictEqual(persisting.firstCall.args[5], []);
          assert.deepStrictEqual(telling.firstCall.args[0].landed, []);
        });

        it("stores and tells no marks for a batch an open store never got", () => {
          const mode = Durability.mode;
          Durability.mode = "indexeddb";
          batch.filed = false;

          try {
            query({ids: {[TASK]: ["t1"]}, links: {}, scope: "held"});
          } finally {
            Durability.mode = mode;
          }

          assert.deepStrictEqual(persisting.firstCall.args[5], []);
          assert.deepStrictEqual(telling.firstCall.args[0].landed, []);
        });

        it("stores and tells the marks of a batch still being stored", () => {
          const mode = Durability.mode;
          Durability.mode = "indexeddb";
          batch.filed = null;

          try {
            query({ids: {[TASK]: ["t1"]}, links: {}, scope: "held"});
          } finally {
            Durability.mode = mode;
          }

          const landed = [{indexes: [1], seq: 7}];

          assert.deepStrictEqual(persisting.firstCall.args[5], landed);
          assert.deepStrictEqual(telling.firstCall.args[0].landed, landed);
        });

        it("tells the marks of a batch never stored when there is no store", () => {
          batch.filed = false;

          query({ids: {[TASK]: ["t1"]}, links: {}, scope: "held"});

          assert.deepStrictEqual(telling.firstCall.args[0].landed, [
            {indexes: [1], seq: 7},
          ]);
        });
      });

      it("tells the group the write they went down with", () => {
        const telling = sinon.stub(Tabs, "post");

        persisting.callsFake(() => {
          Durability.writeId = "write-2";

          return Promise.resolve();
        });

        query({ids: {[TASK]: ["t1"]}, links: {}, scope: "held"});

        assert.equal(telling.firstCall.args[0].writeId, "write-2");
      });

      it("tells the group of no write when nothing was written down", () => {
        const telling = sinon.stub(Tabs, "post");

        Durability.writeId = "write-1";

        query({ids: {[TASK]: ["t5"]}, links: {}, scope: "held"});

        assert.notProperty(telling.firstCall.args[0], "writeId");
      });

      it("tells the group of a row another tab holds as a page carried it", () => {
        const telling = sinon.stub(Tabs, "post");

        LazyQueries.disconnected();
        LocalDatabase.putRow(TASK, {id: "t4", title: "stored"});

        const record = {
          facts: {},
          id: "t4",
          refilled: false,
          row: {id: "t4", title: "theirs"},
          type: TASK,
          waiting: null,
        };

        // No session vouches for either of the two yet.
        LazyQueries.takeTab("tab_2", [], [record]);
        LazyQueries.started("token_2");

        const held = () =>
          telling.args
            .map(([message]) => message)
            .filter(({kind}) => kind === "held");

        assert.deepStrictEqual(held(), []);

        query({ids: {[TASK]: ["t1", "t4"]}, links: {}, scope: "held"});

        assert.deepStrictEqual(
          held().map(({records}) => records.map(({row}) => row)),
          [[{id: "t1"}, {id: "t4", title: "stored"}]],
        );
      });

      it("waits no more to tell of a row the stream then delivers", () => {
        LazyQueries.disconnected();
        LocalDatabase.putRow(TASK, {id: "t4"});

        LazyQueries.takeTab(
          "tab_2",
          [],
          [
            {
              facts: {},
              id: "t4",
              refilled: false,
              row: {id: "t4"},
              type: TASK,
              waiting: null,
            },
          ],
        );

        assert.isTrue(LazyQueries.isOwed(TASK, "t4"));

        SyncStream.receiveFrame("sync_deltas", {
          cursor: null,
          deltas: {put_entity: {[TASK]: [{id: "t4"}]}},
        });

        assert.isFalse(LazyQueries.isOwed(TASK, "t4"));
      });

      it("drops the pairs naming the ones the group tells of, and stores nothing", () => {
        SyncStream.receiveGroupHeld({[TASK]: ["t1"]}, {}, []);

        assert.deepStrictEqual(
          LocalDatabase.baseTargetIds(PROJECT, "tasks", "p1"),
          new Set(["t2"]),
        );

        assert.deepStrictEqual(LocalDatabase.takeStoredFactRemovals(), []);
        assert.equal(animationFrames.length, 1);
        sinon.assert.notCalled(persisting);
      });

      it("keeps how far the log went with the ones held, stored and told to the group", () => {
        const telling = sinon.stub(Tabs, "post");

        LocalDatabase.noteLogSeq(PROJECT, "p1", 5);

        query({
          ids: {[TASK]: ["t1", "t3"]},
          links: {},
          log_seq: 7,
          scope: "held",
        });

        assert.equal(LocalDatabase.logSeq(TASK, "t1"), 7);
        assert.isNull(LocalDatabase.logSeq(TASK, "t3"));

        // A pair left its set.
        assert.isNull(LocalDatabase.logSeq(PROJECT, "p1"));

        assert.equal(persisting.firstCall.args[0][0].logSeq, 7);
        assert.equal(telling.firstCall.args[0].records[0].logSeq, 7);
      });

      it("keeps it with a held row whose links it adds", () => {
        query({
          ids: {[PROJECT]: ["p1"], [TASK]: ["t1"]},
          links: {[PROJECT]: {tasks: {p1: ["t1"]}}},
          log_seq: 7,
          scope: "held",
        });

        assert.equal(LocalDatabase.logSeq(PROJECT, "p1"), 7);
      });

      // A page rendered after the session read the row can have brought it back.
      it("leaves a higher one with a held row whose links it tells again", () => {
        LocalDatabase.replaceFacts(PROJECT, "tasks", "p1", ["t1"]);
        LocalDatabase.noteLogSeq(PROJECT, "p1", 9);

        query({
          ids: {[PROJECT]: ["p1"], [TASK]: ["t1"]},
          links: {[PROJECT]: {tasks: {p1: ["t1"]}}},
          log_seq: 7,
          scope: "held",
        });

        assert.equal(LocalDatabase.logSeq(PROJECT, "p1"), 9);
      });

      // The answer to the batch can come before what the session read ahead of the batch.
      it("keeps none with a row an answer to this client's own batch changed", () => {
        const batch = new Batch("cid");

        batch.append({
          entity_id: "t1",
          entity_type: TASK,
          new_data: {title: "mine"},
          op: "update",
          stamp: 1,
        });

        Overlay.push(batch);
        Overlay.promote(batch, {});

        query({
          ids: {[TASK]: ["t1"]},
          links: {},
          log_seq: 7,
          scope: "held",
        });

        assert.equal(LocalDatabase.baseRow(TASK, "t1").title, "mine");
        assert.isNull(LocalDatabase.logSeq(TASK, "t1"));
      });

      it("keeps none with a row whose inverse such an answer changed", () => {
        globalThis.Hologram.sync.model[TASK].inverses = {
          projects: {
            forward: "tasks",
            reference: false,
            sort: [],
            toMany: true,
            type: PROJECT,
          },
        };

        Model.reset();

        LocalDatabase.replaceFacts(TASK, "projects", "t1", []);

        const batch = new Batch("cid");

        batch.append({
          entity_id: "p1",
          entity_type: PROJECT,
          op: "add_relationship",
          relationship: "tasks",
          target_id: "t1",
        });

        Overlay.push(batch);
        Overlay.promote(batch, {});

        query({
          ids: {[TASK]: ["t1"]},
          links: {[PROJECT]: {tasks: {p1: ["t1"]}}},
          log_seq: 7,
          scope: "held",
        });

        assert.isNull(LocalDatabase.logSeq(TASK, "t1"));
      });

      it("keeps none when the answer names none", () => {
        LocalDatabase.noteLogSeq(TASK, "t1", 5);

        query({ids: {[TASK]: ["t1"]}, links: {}, scope: "held"});

        assert.isNull(LocalDatabase.logSeq(TASK, "t1"));
      });

      it("forgets it for the rows the group's links change, and takes the one of a record", () => {
        LocalDatabase.noteLogSeq(PROJECT, "p1", 5);

        SyncStream.receiveGroupHeld(
          {[TASK]: ["t1"]},
          {[PROJECT]: {tasks: {p1: ["t1"]}}},
          [
            {
              facts: {},
              id: "t1",
              logSeq: 7,
              row: {id: "t1"},
              type: TASK,
              waiting: null,
            },
          ],
        );

        assert.isNull(LocalDatabase.logSeq(PROJECT, "p1"));
        assert.equal(LocalDatabase.logSeq(TASK, "t1"), 7);
      });

      it("tells the next page of rows can go out", () => {
        const answering = sinon.stub(LazyQueries, "held");

        query({ids: {[TASK]: ["t1"]}, links: {}, scope: "held"});

        sinon.assert.calledOnceWithExactly(answering, {[TASK]: ["t1"]});
      });

      it("stores and tells nothing when none is held, and still lets the next page go out", () => {
        const answering = sinon.stub(LazyQueries, "held");
        const telling = sinon.stub(Tabs, "post");

        query({ids: {[TASK]: []}, links: {}, scope: "held"});

        sinon.assert.notCalled(persisting);
        sinon.assert.notCalled(telling);
        sinon.assert.calledOnceWithExactly(answering, {[TASK]: []});
        assert.equal(animationFrames.length, 0);
      });
    });
  });

  describe("sync_reload event", () => {
    const envelope = (reason) =>
      JSON.stringify({protocol_version: 1, reason: reason});

    it("records why the server stopped serving the tab", () => {
      eventSource.listeners.sync_reload({data: envelope("data_model_digest")});

      assert.equal(SyncStream.stopReason, "data_model_digest");
    });

    // The tab reading a reason is older than the server that sends it, so a reason it has never
    // heard of is still a stop.
    it("takes a reason it does not know as given", () => {
      eventSource.listeners.sync_reload({data: envelope("lens_missing")});

      assert.equal(SyncStream.stopReason, "lens_missing");
    });

    // The render is what puts the notice in front of the person.
    it("schedules a render", () => {
      eventSource.listeners.sync_reload({data: envelope("data_model_digest")});

      assert.equal(animationFrames.length, 1);
    });

    // The server checks the protocol before the model, so a deploy changing both stops the tab over
    // the protocol, and the model is what a refused write says next.
    it("lets the model outrank a reason the tab was stopped by before, without a second render", () => {
      eventSource.listeners.sync_reload({data: envelope("protocol_version")});

      SyncStream.renderScheduled = false;

      eventSource.listeners.sync_reload({data: envelope("data_model_digest")});

      assert.equal(SyncStream.stopReason, "data_model_digest");
      assert.equal(animationFrames.length, 1);
    });

    // The server only ever stops a tab, and only a reload starts one afresh.
    it("stays stopped through the frames of a stream served afterwards", () => {
      sinon.stub(Durability, "persistFrame");

      eventSource.listeners.sync_reload({data: envelope("data_model_digest")});

      eventSource.listeners.synced({
        data: JSON.stringify({cursor: null, protocol_version: 1, scope: "all"}),
      });

      assert.equal(SyncStream.stopReason, "data_model_digest");
    });

    it("keeps the model over a reason that comes later, and schedules no second render", () => {
      eventSource.listeners.sync_reload({data: envelope("data_model_digest")});

      // As though the scheduled render had run, without running one.
      SyncStream.renderScheduled = false;

      eventSource.listeners.sync_reload({data: envelope("protocol_version")});

      assert.equal(SyncStream.stopReason, "data_model_digest");
      assert.equal(animationFrames.length, 1);
    });

    // Restarting the page would throw away what the person was doing, so the person chooses when.
    it("leaves the page where it is", () => {
      eventSource.listeners.sync_reload({data: envelope("data_model_digest")});

      sinon.assert.notCalled(globalThis.window.location.reload);
    });

    it("keeps what the client already holds", () => {
      LocalDatabase.putRow("MyApp.Task", {
        id: "t1",
        title: "rendered by the server",
      });

      eventSource.listeners.sync_reload({
        data: envelope("protocol_version"),
      });

      assert.equal(
        LocalDatabase.getRow("MyApp.Task", "t1").title,
        "rendered by the server",
      );
    });
  });

  describe("servedAcrossModels()", () => {
    beforeEach(() => {
      globalThis.Hologram.sync = {dataModelDigest: "a3f9c2", model: {}};
    });

    afterEach(() => {
      delete globalThis.Hologram.sync;
    });

    it("is false before a frame names the model the server runs", () => {
      assert.isFalse(SyncStream.servedAcrossModels());
    });

    it("is false once a frame names this bundle's model", () => {
      SyncStream.noteServedModel("a3f9c2");

      assert.isFalse(SyncStream.servedAcrossModels());
    });

    it("is true once a frame names another model", () => {
      SyncStream.noteServedModel("b7e1d4");

      assert.isTrue(SyncStream.servedAcrossModels());
    });

    // A node of a build from before frames named it says nothing.
    it("keeps what it knew when a frame names no model", () => {
      SyncStream.noteServedModel("b7e1d4");
      SyncStream.noteServedModel(undefined);

      assert.isTrue(SyncStream.servedAcrossModels());
    });

    // Its writes still go, as those of a stopped tab do.
    it("holds no writes", () => {
      SyncStream.noteServedModel("b7e1d4");

      assert.isFalse(SyncStream.holdsWrites());
    });

    it("notes the model a deltas frame names", () => {
      SyncStream.receiveFrame("sync_deltas", {
        applied_seq: null,
        cursor: null,
        data_model_digest: "b7e1d4",
        deltas: {},
      });

      assert.equal(SyncStream.servedDataModelDigest, "b7e1d4");
    });

    // A client caught up with nothing to be told receives only the marker.
    it("notes the model a completeness marker names", () => {
      SyncStream.receiveFrame("synced", {
        cursor: null,
        data_model_digest: "b7e1d4",
        scope: "all",
      });

      assert.equal(SyncStream.servedDataModelDigest, "b7e1d4");
    });
  });

  describe("sync_identity event", () => {
    const frame = {
      actor_entity_id: "entity-2",
      actor_key: "u2",
      identity_tag: "2.tag-2",
      inverses: {"MyApp.User": {teams: ["MyApp.Team", "members"]}},
      sync_tokens_digest: "digest-1",
      user_row: {put_entity: {"MyApp.User": [{id: "entity-2"}]}},
    };

    let flushing, following, originalDataLayer, originalName, reconnecting;
    let wasStarted;

    beforeEach(() => {
      originalDataLayer = Hologram.dataLayer;
      originalName = Tabs.name;
      wasStarted = Sse.isStarted;

      following = sinon.stub().returns(false);
      flushing = sinon.stub(Batches, "flush");
      reconnecting = sinon.stub(Sse, "reconnect");

      Hologram.dataLayer = {followIdentity: following};
      Sse.isStarted = true;
      Tabs.name = null;
    });

    afterEach(() => {
      Hologram.dataLayer = originalDataLayer;
      Sse.isStarted = wasStarted;
      Tabs.name = originalName;
    });

    it("follows the identity the stream names", () => {
      eventSource.listeners.sync_identity({data: JSON.stringify(frame)});

      sinon.assert.calledOnceWithExactly(following, {
        actorEntityId: "entity-2",
        actorKey: "u2",
        identityTag: "2.tag-2",
        inverses: frame.inverses,
        syncTokensDigest: "digest-1",
        userRow: frame.user_row,
      });
    });

    // The event names no pair, and a new stream's handshake hands one to this tab alone.
    it("opens a new stream when it moved a tab in no group to another user", () => {
      following.returns(true);

      eventSource.listeners.sync_identity({data: JSON.stringify(frame)});

      sinon.assert.calledOnce(reconnecting);
    });

    it("opens no stream when it left the tab with the user it holds", () => {
      eventSource.listeners.sync_identity({data: JSON.stringify(frame)});

      sinon.assert.notCalled(reconnecting);
    });

    // The move opens the stream once the tab knows whether it leads the new user's group.
    it("opens no stream for a tab in a group", () => {
      following.returns(true);
      Tabs.name = "hologram.1.model.u1";

      eventSource.listeners.sync_identity({data: JSON.stringify(frame)});

      sinon.assert.notCalled(reconnecting);
    });

    // That tab's move opens its stream.
    it("opens no stream for a tab the follow took out of its group", () => {
      following.callsFake(() => {
        Tabs.name = null;

        return true;
      });

      Tabs.name = "hologram.1.model.u1";

      eventSource.listeners.sync_identity({data: JSON.stringify(frame)});

      sinon.assert.notCalled(reconnecting);
    });

    it("opens no stream before the page has", () => {
      following.returns(true);
      Sse.isStarted = false;

      eventSource.listeners.sync_identity({data: JSON.stringify(frame)});

      sinon.assert.notCalled(reconnecting);
    });

    it("ends the wait a mount started", () => {
      SyncStream.awaitingIdentity = true;

      eventSource.listeners.sync_identity({data: JSON.stringify(frame)});

      assert.isFalse(SyncStream.awaitingIdentity);
    });

    // What a wait held back can go now, under the pair the tab holds for the user it follows.
    it("wakes the sender after following", () => {
      eventSource.listeners.sync_identity({data: JSON.stringify(frame)});

      assert.isTrue(flushing.calledAfter(following));
    });
  });

  describe("frames while waiting to hear who the stream serves", () => {
    const deltas = JSON.stringify({
      applied_seq: null,
      cursor: "place-old",
      data_model_digest: "a3f9c2",
      deltas: {},
    });

    const synced = JSON.stringify({
      applied_seq: null,
      cursor: "place-old",
      data_model_digest: "a3f9c2",
      scope: "all",
    });

    let persisting, telling;

    beforeEach(() => {
      persisting = sinon.stub(Durability, "persistFrame");
      telling = sinon.stub(SyncStream, "tell");

      SyncStream.awaitingIdentity = true;
    });

    it("drops a deltas frame of the previous session", () => {
      eventSource.listeners.sync_deltas({data: deltas});

      assert.isNull(SyncStream.syncCursor);
      sinon.assert.notCalled(persisting);
      sinon.assert.notCalled(telling);
    });

    it("drops a marker of the previous session", () => {
      eventSource.listeners.synced({data: synced});

      assert.isNull(SyncStream.syncCursor);
      assert.isFalse(LocalDatabase.isAllSynced());
      sinon.assert.notCalled(telling);
    });

    it("drops a start-over that isn't about an identity", () => {
      const clearing = sinon.stub(Durability, "clear");

      eventSource.listeners.sync_resync({
        data: JSON.stringify({reason: "retention"}),
      });

      sinon.assert.notCalled(clearing);
      sinon.assert.notCalled(telling);
    });

    it("still takes a stop", () => {
      eventSource.listeners.sync_reload({
        data: JSON.stringify({reason: "protocol_version"}),
      });

      assert.equal(SyncStream.stopReason, "protocol_version");
    });

    it("still takes new rules", () => {
      const receiving = sinon.stub(SyncStream, "receiveFrame");

      eventSource.listeners.sync_rules({data: JSON.stringify({rules: {}})});

      sinon.assert.calledOnce(receiving);
    });

    // A server that doesn't name the identity it serves says nothing more than this.
    it("ends the wait on an identity start-over naming no tag", () => {
      sinon.stub(Durability, "clear");

      eventSource.listeners.sync_resync({
        data: JSON.stringify({reason: "identity"}),
      });

      assert.isFalse(SyncStream.awaitingIdentity);
      sinon.assert.calledOnce(telling);
    });

    // It names no pair, and with none a send could only be refused.
    it("goes on holding writes after an identity start-over naming no tag", () => {
      SyncStream.awaitingPair = true;
      sinon.stub(Durability, "clear");

      eventSource.listeners.sync_resync({
        data: JSON.stringify({reason: "identity"}),
      });

      assert.isFalse(SyncStream.awaitingIdentity);
      assert.isTrue(SyncStream.awaitingPair);
      assert.isTrue(SyncStream.holdsWrites());
    });

    it("takes frames again when a new stream opens", () => {
      const replacement = {
        addEventListener(type, listener) {
          this.listeners[type] = listener;
        },
        listeners: {},
      };

      SyncStream.listen(replacement);
      replacement.listeners.sync_deltas({data: deltas});

      assert.isFalse(SyncStream.awaitingIdentity);
      assert.equal(SyncStream.syncCursor, "place-old");
    });

    // A stream opened after the announcement never hears it, so it brings no pair.
    it("goes on holding writes when a new stream opens", () => {
      SyncStream.awaitingPair = true;

      SyncStream.listen({addEventListener() {}});

      assert.isFalse(SyncStream.awaitingIdentity);
      assert.isTrue(SyncStream.awaitingPair);
      assert.isTrue(SyncStream.holdsWrites());
    });

    it("goes on taking frames afterwards", () => {
      SyncStream.awaitingIdentity = false;

      eventSource.listeners.sync_deltas({data: deltas});

      assert.equal(SyncStream.syncCursor, "place-old");
    });
  });

  // A tab that moved to another user's group can still be served the session its last greeting
  // asked for, until its next one closes it. What that session sends is the leader's to store.
  describe("sync frames a tab that doesn't lead hears on its own stream", () => {
    const deltas = JSON.stringify({
      applied_seq: null,
      cursor: "place-old",
      data_model_digest: "a3f9c2",
      deltas: {},
    });

    const synced = JSON.stringify({
      applied_seq: null,
      cursor: "place-old",
      data_model_digest: "a3f9c2",
      scope: "all",
    });

    let clearing, persisting, telling;

    beforeEach(() => {
      clearing = sinon.stub(Durability, "clear");
      persisting = sinon.stub(Durability, "persistFrame");
      telling = sinon.stub(SyncStream, "tell");
    });

    afterEach(() => {
      Tabs.leader = true;
      Tabs.takingLead = false;
    });

    const deliverAll = () => {
      eventSource.listeners.sync_deltas({data: deltas});
      eventSource.listeners.synced({data: synced});

      eventSource.listeners.sync_resync({
        data: JSON.stringify({reason: "retention"}),
      });
    };

    it("are dropped while the tab follows", () => {
      Tabs.leader = false;

      deliverAll();

      assert.isNull(SyncStream.syncCursor);
      assert.isFalse(LocalDatabase.isAllSynced());
      sinon.assert.notCalled(clearing);
      sinon.assert.notCalled(persisting);
      sinon.assert.notCalled(telling);
    });

    it("are dropped while the tab settles where its lead starts from", () => {
      Tabs.takingLead = true;

      deliverAll();

      assert.isNull(SyncStream.syncCursor);
      sinon.assert.notCalled(clearing);
      sinon.assert.notCalled(persisting);
      sinon.assert.notCalled(telling);
    });

    it("still let a stop through", () => {
      Tabs.leader = false;

      eventSource.listeners.sync_reload({
        data: JSON.stringify({reason: "protocol_version"}),
      });

      assert.equal(SyncStream.stopReason, "protocol_version");
    });
  });

  describe("an identity start-over for a change already followed", () => {
    const envelope = (tag) =>
      JSON.stringify({identity_tag: tag, reason: "identity"});

    let clearing, telling;

    beforeEach(() => {
      clearing = sinon.stub(Durability, "clear");
      telling = sinon.stub(SyncStream, "tell");

      SyncStream.followedTag = "2.tag-2";
      SyncStream.syncCursor = "place-after-follow";
    });

    it("leaves what the tab holds", () => {
      eventSource.listeners.sync_resync({data: envelope("2.tag-2")});

      assert.equal(SyncStream.syncCursor, "place-after-follow");
      sinon.assert.notCalled(clearing);
    });

    it("isn't told to the group again", () => {
      eventSource.listeners.sync_resync({data: envelope("2.tag-2")});

      sinon.assert.notCalled(telling);
    });

    it("is passed over when another tab hands it on", () => {
      const receiving = sinon.stub(SyncStream, "receiveFrame");

      Tabs.receive({
        event: "sync_resync",
        frame: {identity_tag: "2.tag-2", reason: "identity"},
        kind: "frame",
      });

      sinon.assert.notCalled(receiving);
    });

    it("is taken when it names another tag", () => {
      eventSource.listeners.sync_resync({data: envelope("3.tag-3")});

      assert.isNull(SyncStream.syncCursor);
      sinon.assert.calledOnce(clearing);
    });
  });

  describe("giveUpPlace()", () => {
    it("drops a held place and notes it was held, when it was a whole pot", () => {
      SyncStream.syncCursor = "Nzc4LjA";
      SyncStream.placeIsWhole = true;

      SyncStream.giveUpPlace();

      LocalDatabase.restoreCountEntries([["a/count/", 42, ["MyApp.Task"]]]);

      assert.isNull(SyncStream.syncCursor);
      assert.isFalse(SyncStream.placeIsWhole);
      assert.deepStrictEqual(LocalDatabase.syncCounts, {});
    });

    it("drops a held place and notes nothing, when it wasn't a whole pot", () => {
      SyncStream.syncCursor = "Nzc4LjA";
      SyncStream.placeIsWhole = false;

      SyncStream.giveUpPlace();

      LocalDatabase.restoreCountEntries([["a/count/", 42, ["MyApp.Task"]]]);

      assert.isNull(SyncStream.syncCursor);
      assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 42});
    });

    // The place is what says the tab has caught up with a page.
    it("drops the answers of a page the place has reached, and keeps a later one's", () => {
      const file = (key, syncPoint) =>
        PageAnswers.file({
          syncAnswers: {[key]: []},
          syncLogSeq: null,
          syncPoint,
          syncRebuildSeq: 0,
          syncTokensDigest: "digest-1",
        });

      LocalDatabase.adoptSyncTokensDigest("digest-1");
      SyncStream.syncCursor = null;
      file("reached", "50");
      file("later", "51");
      SyncStream.syncCursor = "50.0.0.0.0.0.0";
      SyncStream.placeIsWhole = true;

      SyncStream.giveUpPlace();

      assert.isNull(LocalDatabase.queryState("reached"));
      assert.equal(LocalDatabase.queryState("later"), "carried");
    });

    it("notes nothing when no place is held", () => {
      SyncStream.giveUpPlace();

      LocalDatabase.restoreCountEntries([["a/count/", 42, ["MyApp.Task"]]]);

      assert.isNull(SyncStream.syncCursor);
      assert.deepStrictEqual(LocalDatabase.syncCounts, {"a/count/": 42});
    });
  });

  describe("holdsWrites()", () => {
    it("is false while the tab is served", () => {
      assert.isFalse(SyncStream.holdsWrites());
    });

    // Moved to another user by a page, with no pair to send under yet.
    it("is true while waiting for a pair", () => {
      SyncStream.awaitingPair = true;

      assert.isTrue(SyncStream.holdsWrites());
    });

    // The store or the new user's group gave it one.
    it("is false once the tab holds a pair again", () => {
      SyncStream.awaitingPair = true;
      Replica.adopt({id: "r-stored", token: "statement-stored"});

      try {
        assert.isFalse(SyncStream.holdsWrites());
      } finally {
        Replica.reset();
      }
    });

    // Every other batch would be refused the same way.
    it("is true once the server refused a batch over its model", () => {
      SyncStream.buildRefused = true;

      assert.isTrue(SyncStream.holdsWrites());
    });

    // The write endpoint translates a batch of an older model its history places.
    it("is false when the model stopped the tab", () => {
      SyncStream.receiveFrame("sync_reload", {reason: "data_model_digest"});

      assert.equal(SyncStream.stopReason, "data_model_digest");
      assert.isFalse(SyncStream.holdsWrites());
    });

    // The write endpoint does not compare protocols, so writes still land.
    it("is false when the protocol stopped the tab", () => {
      SyncStream.stopReason = "protocol_version";

      assert.isFalse(SyncStream.holdsWrites());
    });
  });

  describe("sync_resync event", () => {
    const resync = (reason) =>
      eventSource.listeners.sync_resync({
        data: JSON.stringify({protocol_version: 1, reason}),
      });

    it("presents the lazy rows again, whose numbers can be of another digest of the sync tokens now", () => {
      const presenting = sinon.stub(LazyQueries, "presentAll");
      const forgetting = sinon.spy(LocalDatabase, "forgetFinal");

      resync("retention");

      sinon.assert.calledOnce(presenting);
      assert.isTrue(presenting.calledAfter(forgetting));
    });

    it("presents nothing once the rows are gone", () => {
      const presenting = sinon.stub(LazyQueries, "presentAll");

      resync("identity");

      sinon.assert.notCalled(presenting);
    });

    const TASK = "MyApp.Task";

    const envelope = (reason = "retention") =>
      JSON.stringify({protocol_version: 1, reason: reason});

    beforeEach(() => {
      // The refill's own frames are ingested here rather than stubbed, so the model the ingest
      // reads has to be the one a page would have been built with.
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        model: {
          [TASK]: {
            attributes: {id: "id", title: "string"},
            relationships: {},
            serverOnly: [],
          },
        },
        protocolVersion: 1,
      };

      LocalDatabase.putRow(TASK, {id: "t1", title: "held before the resync"});
      LocalDatabase.markAllSynced();
    });

    afterEach(() => {
      delete globalThis.Hologram.sync;
    });

    // The rows stay on the screen and stay usable while the refill lands - an action reading or
    // writing one of them finds it there, where an emptied database answers that it holds no such
    // row and refuses the write.
    it("keeps what the client holds, awaiting the refill's word", () => {
      eventSource.listeners.sync_resync({data: envelope()});

      assert.deepStrictEqual(LocalDatabase.getRow(TASK, "t1"), {
        id: "t1",
        title: "held before the resync",
      });
    });

    it("marks every held row as awaiting the fill", () => {
      eventSource.listeners.sync_resync({data: envelope()});

      assert.deepStrictEqual(LocalDatabase.carriedEntries(), [[TASK, "t1"]]);
    });

    // The one resync that replaces WHO is asking rather than what the server said. Those rows
    // were the previous person's, and this one may not see them - so they go now rather than at
    // the end of a fill, before anything can read them.
    it("drops what it holds when who is asking changed", () => {
      eventSource.listeners.sync_resync({data: envelope("identity")});

      assert.isNull(LocalDatabase.getRow(TASK, "t1"));
      assert.deepStrictEqual(LocalDatabase.carriedEntries(), []);
    });

    it("keeps the final point through a refill under the same digest of the sync tokens", () => {
      LocalDatabase.raiseFinal(10);

      eventSource.listeners.sync_resync({data: envelope("gap_too_large")});

      assert.equal(LocalDatabase.finalSeq(), 10);
    });

    // A log claimed again numbers its saves from the start, and a rebuild's point can be wrong.
    for (const reason of ["retention", "cursor", "rebuild"]) {
      it(`forgets the final point when it can't be relied on (${reason})`, () => {
        LocalDatabase.raiseFinal(10);

        LocalDatabase.putRow(
          TASK,
          LocalDatabase.holdNumbers(TASK, {
            id: "t2",
            server_created_seq: 12,
            server_updated_seq: 12,
          }),
        );

        eventSource.listeners.sync_resync({data: envelope(reason)});

        assert.isNull(LocalDatabase.finalSeq());
        assert.isNull(LocalDatabase.waitingNumbers(TASK, "t2"));
      });
    }

    // A log claimed again numbers from the start, below what the lost one reached.
    it("takes the new log's numbers over the lost log's, across a reload", () => {
      LocalDatabase.raiseFinal(1000);

      LocalDatabase.putRow(TASK, {
        id: "t2",
        server_created_seq: 900,
        server_updated_seq: 950,
        title: "Draft copy",
      });

      eventSource.listeners.sync_resync({data: envelope("retention")});

      SyncStream.receiveFrame("sync_deltas", {
        applied_seq: null,
        cursor: null,
        deltas: {
          put_entity: {
            [TASK]: [
              {
                id: "t2",
                server_created_seq: 5,
                server_updated_seq: 70,
                title: "Draft copy",
              },
            ],
          },
        },
      });

      const stored = LocalDatabase.records([`${TASK} t2`]);

      SyncStream.receiveFrame("synced", {
        cursor: "Nzc4LjA",
        final_seq: 60,
        scope: "all",
      });

      assert.equal(LocalDatabase.baseRow(TASK, "t2").server_created_seq, 5);
      assert.isNull(LocalDatabase.baseRow(TASK, "t2").server_updated_seq);

      LocalDatabase.reset();
      LocalDatabase.restore(stored, 60);

      assert.equal(LocalDatabase.baseRow(TASK, "t2").server_created_seq, 5);
      assert.isNull(LocalDatabase.baseRow(TASK, "t2").server_updated_seq);

      assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t2"), {
        numbers: {server_updated_seq: 70},
        own: false,
      });
    });

    it("forgets the final point when who is asking changed", () => {
      LocalDatabase.raiseFinal(10);

      eventSource.listeners.sync_resync({data: envelope("identity")});

      assert.isNull(LocalDatabase.finalSeq());
    });

    it("keeps a row the refill delivered, as the server now spells it", () => {
      eventSource.listeners.sync_resync({data: envelope()});

      eventSource.listeners.sync_deltas({
        data: JSON.stringify({
          applied_seq: null,
          cursor: null,
          data_model_digest: "a3f9c2",
          deltas: {
            put_entity: {[TASK]: [{id: "t1", title: "as it now stands"}]},
          },
          protocol_version: 1,
        }),
      });

      eventSource.listeners.synced({
        data: JSON.stringify({protocol_version: 1, scope: "all"}),
      });

      assert.deepStrictEqual(LocalDatabase.getRow(TASK, "t1"), {
        id: "t1",
        title: "as it now stands",
        title$sort: "as it now stands",
      });
    });

    it("takes a row the refill never delivered off at the marker", () => {
      eventSource.listeners.sync_resync({data: envelope()});

      eventSource.listeners.synced({
        data: JSON.stringify({protocol_version: 1, scope: "all"}),
      });

      assert.isNull(LocalDatabase.getRow(TASK, "t1"));
    });

    it("drops the stored rows and the place that dated them", () => {
      const clearing = sinon.stub(Durability, "clear");

      eventSource.listeners.sync_resync({data: envelope()});

      assert.isTrue(clearing.calledOnce);
    });

    it("drops the completeness it had, since the refill has not finished", () => {
      eventSource.listeners.sync_resync({data: envelope()});

      assert.isFalse(LocalDatabase.isAllSynced());
    });

    // The place described the rows, so it goes with them - a client cut off before the refill
    // lands would otherwise ask for what moved since a place it holds nothing from, and be given
    // deltas where it needs everything. What a client with no place greets with is pinned by
    // SyncStream.buildGreeting()'s own case.
    it("drops the place it had been brought up to", () => {
      SyncStream.syncCursor = "Nzc4LjA";

      eventSource.listeners.sync_resync({data: envelope()});

      assert.isNull(SyncStream.syncCursor);
    });

    // Repainting here would draw the rows exactly as they already are - the refill has changed
    // nothing yet - so the frames that do change something schedule the repaints.
    it("schedules no repaint of the gap it opens", () => {
      eventSource.listeners.sync_resync({data: envelope()});

      assert.equal(animationFrames.length, 0);
    });

    // Even when the refill delivers nothing - a client that may now see none of what it held -
    // the marker ending it repaints, which is what takes those rows off the screen.
    it("leaves the marker ending the refill to repaint", () => {
      eventSource.listeners.sync_resync({data: envelope()});

      eventSource.listeners.synced({
        data: JSON.stringify({protocol_version: 1, scope: "all"}),
      });

      assert.equal(animationFrames.length, 1);
    });
  });

  describe("sync_rules event", () => {
    const DOC = "MyApp.Doc";

    const policy = {
      read: [{predicates: [["archived", "==", false]], to: null, via: null}],
    };

    const envelope = () =>
      JSON.stringify({
        policy_digest: "fedcba9876543210",
        protocol_version: 1,
        rules: {
          [DOC]: {derived: {}, inverses: {}, operations: [], policy},
        },
      });

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [DOC]: {
            attributes: {archived: "boolean", id: "id"},
            derived: {},
            inverses: {},
            operations: [],
            policy: {},
            relationships: {},
          },
        },
        policyDigest: "0123456789abcdef",
      };
    });

    afterEach(() => {
      delete globalThis.Hologram.sync;
    });

    it("defines the struct functions of the types the rules hold", () => {
      const original = globalThis.Elixir_MyApp_Doc;
      delete globalThis.Elixir_MyApp_Doc;

      try {
        eventSource.listeners.sync_rules({data: envelope()});

        assert.isTrue(
          globalThis.Elixir_MyApp_Doc.__exports__.has("__struct__/0"),
        );
      } finally {
        delete globalThis.Elixir_MyApp_Doc;

        if (original !== undefined) {
          globalThis.Elixir_MyApp_Doc = original;
        }
      }
    });

    describe("with web workers", () => {
      const originalWorkerPool = ERTS.workerPool;

      let shareRules;

      beforeEach(() => {
        shareRules = sinon.spy();
        ERTS.workerPool = {shareRules: shareRules};
      });

      afterEach(() => {
        ERTS.workerPool = originalWorkerPool;
        Type.newAtomHook = null;
      });

      it("gives them the frame", () => {
        eventSource.listeners.sync_rules({data: envelope()});

        sinon.assert.calledOnceWithExactly(shareRules, JSON.parse(envelope()));
      });

      it("gives them a frame that another tab handed over", () => {
        const frame = JSON.parse(envelope());
        SyncStream.receiveFrame("sync_rules", frame);

        sinon.assert.calledOnceWithExactly(shareRules, frame);
      });

      it("gives them nothing when the rules can't be read", () => {
        const frame = JSON.parse(envelope());
        frame.rules["MyApp.New"] = {defaults: {title: "invalid"}};

        assert.throws(() => SyncStream.receiveFrame("sync_rules", frame));
        sinon.assert.notCalled(shareRules);
      });

      // They make the atoms from the frame.
      it("tells them of no atoms that the rules bring", () => {
        const name = "sync_stream_test_new_atom";
        const frame = JSON.parse(envelope());

        frame.rules["MyApp.New"] = {
          defaults: {
            state: Serializer.serialize(Type.atom("abc"), "client").replace(
              /abc/,
              name,
            ),
          },
        };

        const hook = sinon.spy();
        Type.newAtomHook = hook;

        SyncStream.receiveFrame("sync_rules", frame);

        assert.isNotNull(Type.existingAtom(name));
        sinon.assert.notCalled(hook);
      });
    });

    // A tab joining the group answers by the rules the group syncs under, which the stream handed
    // over to this tab alone.
    it("keeps the frame for the tabs joining later", () => {
      eventSource.listeners.sync_rules({data: envelope()});

      assert.deepStrictEqual(SyncStream.rules, JSON.parse(envelope()));
    });

    it("takes the rules the server enforces", () => {
      eventSource.listeners.sync_rules({data: envelope()});

      assert.deepStrictEqual(
        globalThis.Hologram.sync.model[DOC].policy,
        policy,
      );
    });

    // So a reconnect greets as current and is not handed them again.
    it("answers by the digest the rules go by from then on", () => {
      eventSource.listeners.sync_rules({data: envelope()});

      assert.equal(globalThis.Hologram.sync.policyDigest, "fedcba9876543210");
    });

    // What a permission check answers can change with them, so the page is drawn again.
    it("asks for a repaint", () => {
      eventSource.listeners.sync_rules({data: envelope()});

      assert.equal(animationFrames.length, 1);
    });

    // A deploy can define a derived field the rules read another way with the model left the same,
    // while the pages of this tab go by its own definition, and by its own inverses.
    describe("with a derived field the server defines another way", () => {
      const TAG = "MyApp.Tag";

      const count = (chain, entity) => ({
        definition: {
          query: {
            cardinality: "count",
            entity,
            filter: [],
            include: {},
            skip: null,
            sort: [["id", "asc"]],
            source: {chain, owner: TAG},
            take: null,
          },
        },
        kind: "scalar",
        type: "integer",
        values: null,
      });

      const inverse = (type) => ({
        forward: "tags",
        reference: false,
        sort: [],
        toMany: true,
        type,
      });

      const label = (value) => ({
        definition: {value},
        kind: "scalar",
        type: "string",
        values: null,
      });

      const handOver = (entry) =>
        eventSource.listeners.sync_rules({
          data: JSON.stringify({
            policy_digest: "fedcba9876543210",
            protocol_version: 1,
            rules: {
              [DOC]: {derived: {}, inverses: {}, operations: [], policy},
              [TAG]: {
                derived: {},
                inverses: {},
                operations: [],
                policy: {},
                ...entry,
              },
            },
          }),
        });

      const term = (entity, include) => ({
        cardinality: "set",
        entity,
        filter: [],
        include,
        skip: null,
        sort: [["id", "asc"]],
        take: null,
      });

      const included = (include) =>
        QueryKernel.run(term(TAG, include))[0].includes;

      beforeEach(() => {
        const model = globalThis.Hologram.sync.model;

        model[DOC].relationships = {tags: {toMany: true, type: TAG}};

        model[TAG] = {
          attributes: {id: "id"},
          derived: {doc_count: count(["docs"], DOC), label: label("own")},
          inverses: {docs: inverse(DOC)},
          operations: [],
          policy: {},
          relationships: {
            parts: {toMany: true, type: DOC},
            tags: {toMany: true, type: TAG},
          },
        };

        Model.reset();

        LocalDatabase.putRow(TAG, {id: "g1"});
        LocalDatabase.putRow(DOC, {id: "d1"});
        LocalDatabase.replaceFacts(DOC, "tags", "d1", ["g1"]);
        LocalDatabase.replaceFacts(TAG, "docs", "g1", ["d1"]);
      });

      afterEach(() => {
        Model.reset();
      });

      // The server's definition goes on through a relationship only the type its inverse leads to
      // has.
      it("computes the page's by its own when the server's reads through an inverse leading elsewhere", () => {
        handOver({
          derived: {doc_count: count(["docs", "parts"], DOC)},
          inverses: {docs: inverse(TAG)},
        });

        assert.deepStrictEqual(included({doc_count: null}), {doc_count: 1});
      });

      it("shows the page an inverse the server has a derived field in place of", () => {
        handOver({derived: {docs: label("handed")}});

        const {docs} = included({docs: term(DOC, {})});

        assert.deepStrictEqual(
          docs.map(({row}) => row.id),
          ["d1"],
        );
      });

      it("shows the page a derived field the server has an inverse in place of", () => {
        handOver({inverses: {label: inverse(DOC)}});

        assert.deepStrictEqual(included({label: null}), {label: "own"});
        assert.isFalse(LocalDatabase.knowsSet(TAG, "label"));
      });
    });

    // A deploy can repoint an inverse the rules read, while the sets this tab filed under its name,
    // and the pages reading them, go by its own.
    describe("with an inverse that reverses something else on the server", () => {
      const TAG = "MyApp.Tag";

      const inverse = (forward) => ({
        forward,
        reference: false,
        sort: [],
        toMany: true,
        type: DOC,
      });

      const handOver = (docs) =>
        eventSource.listeners.sync_rules({
          data: JSON.stringify({
            policy_digest: "fedcba9876543210",
            protocol_version: 1,
            rules: {
              [DOC]: {derived: {}, inverses: {}, operations: [], policy},
              [TAG]: {
                derived: {},
                inverses: {docs},
                operations: [],
                policy: {},
              },
            },
          }),
        });

      const docIds = () => LocalDatabase.baseTargetIds(TAG, "docs", "g1");

      beforeEach(() => {
        const model = globalThis.Hologram.sync.model;

        model[DOC].relationships = {
          old_tags: {toMany: true, type: TAG},
          tags: {toMany: true, type: TAG},
        };

        model[TAG] = {
          attributes: {id: "id"},
          derived: {},
          inverses: {docs: inverse("tags")},
          operations: [],
          policy: {},
          relationships: {},
        };

        Model.reset();

        LocalDatabase.putRow(TAG, {id: "g1"});
        LocalDatabase.putRow(DOC, {id: "d1"});
        LocalDatabase.putRow(DOC, {id: "d2"});
        LocalDatabase.replaceFacts(DOC, "tags", "d1", ["g1"]);
        LocalDatabase.replaceFacts(DOC, "old_tags", "d2", ["g1"]);
        LocalDatabase.replaceFacts(TAG, "docs", "g1", ["d1"]);

        handOver(inverse("old_tags"));
      });

      afterEach(() => {
        Model.reset();
      });

      it("shows the page the set it showed, whatever type the server's leads to", () => {
        handOver({...inverse("tags"), type: TAG});

        const term = (entity, include) => ({
          cardinality: "set",
          entity,
          filter: [],
          include,
          skip: null,
          sort: [["id", "asc"]],
          take: null,
        });

        const [{includes}] = QueryKernel.run(term(TAG, {docs: term(DOC, {})}));

        assert.deepStrictEqual(
          includes.docs.map(({row}) => row.id),
          ["d1"],
        );
      });

      it("writes the set down as what this tab's inverse reverses", () => {
        const [record] = LocalDatabase.records([`${TAG} g1`]);

        assert.deepStrictEqual(record.facts, {docs: ["d1"]});
        assert.deepStrictEqual(record.inverses, {docs: [DOC, "tags"]});
      });

      it("moves the set with the pairs this tab's inverse reverses alone", () => {
        eventSource.listeners.sync_deltas({
          data: JSON.stringify({
            cursor: "place-2",
            deltas: {
              put_relationship: {
                [DOC]: [{id: "d2", relationship: "tags", target_id: "g1"}],
                [TAG]: [{id: "g1", relationship: "docs", target_id: "d3"}],
              },
            },
            inverses: {[TAG]: {docs: [DOC, "old_tags"]}},
            log_seq: 9,
            protocol_version: 1,
          }),
        });

        assert.deepStrictEqual(docIds(), new Set(["d1", "d2"]));
      });
    });

    it("leaves the page where it is", () => {
      eventSource.listeners.sync_rules({data: envelope()});

      sinon.assert.notCalled(globalThis.window.location.reload);
    });
  });

  describe("synced event", () => {
    const envelope = (scope, cursor = null, types = undefined) =>
      JSON.stringify({
        cursor: cursor,
        protocol_version: 1,
        scope: scope,
        types,
      });

    it("records the types the client may now answer for itself", () => {
      eventSource.listeners.synced({
        data: envelope("types", null, ["MyApp.Task"]),
      });

      assert.isTrue(LocalDatabase.isTypeSynced("MyApp.Task"));
      assert.isFalse(LocalDatabase.isTypeSynced("MyApp.Project"));
      assert.isFalse(LocalDatabase.isAllSynced());
    });

    it("records that the client may answer everything for itself", () => {
      eventSource.listeners.synced({data: envelope("all")});

      assert.isTrue(LocalDatabase.isAllSynced());
    });

    // A node of an older build speaks of the page the stream connected on, which is no claim about
    // any type.
    it("records nothing for a scope it does not know", () => {
      eventSource.listeners.synced({data: envelope("page")});

      assert.deepStrictEqual(LocalDatabase.syncedState(), {
        all: false,
        types: [],
      });
    });

    // What a query answers can change the moment a type is complete - a count that was reading
    // the server's number starts counting rows.
    it("schedules a repaint", () => {
      eventSource.listeners.synced({data: envelope("all")});

      assert.equal(animationFrames.length, 1);
    });

    // For a client filled and then left alone this is the only frame that ever names a place, so
    // it is the only thing standing between it and being filled from nothing on its next visit.
    it("keeps the place the completeness marker names", () => {
      eventSource.listeners.synced({data: envelope("all", "Nzc4LjA")});

      assert.equal(SyncStream.syncCursor, "Nzc4LjA");
    });

    it("writes the place the completeness marker names", () => {
      const persisting = sinon.stub(Durability, "persistFrame");

      eventSource.listeners.synced({data: envelope("all", "Nzc4LjA")});

      assert.isTrue(persisting.calledOnce);
      assert.deepStrictEqual(persisting.firstCall.args, [
        [],
        "Nzc4LjA",
        [],
        null,
        null,
        [],
      ]);
    });

    it("moves the final point before its sweep, and writes it with the place", () => {
      const persisting = sinon.stub(Durability, "persistFrame");
      const raising = sinon.spy(LocalDatabase, "raiseFinal");
      const marking = sinon.spy(LocalDatabase, "markAllSynced");

      eventSource.listeners.synced({
        data: JSON.stringify({
          cursor: "Nzc4LjA",
          final_seq: 42,
          protocol_version: 1,
          scope: "all",
        }),
      });

      sinon.assert.callOrder(raising, marking);
      assert.equal(LocalDatabase.finalSeq(), 42);
      assert.equal(persisting.firstCall.args[3], 42);
    });

    // The holder's stored record names the row the sweep took, and a reload would read it back.
    it("stores a held row whose set the marker's sweep changed, naming no place", () => {
      const persisting = sinon.stub(Durability, "persistFrame");
      const written = new Set(["MyApp.Task t1"]);
      const records = [{id: "t1", row: {id: "t1"}, type: "MyApp.Task"}];

      sinon.stub(LocalDatabase, "markTypesSynced").returns(written);

      const reading = sinon.stub(LocalDatabase, "records").returns(records);

      eventSource.listeners.synced({
        data: JSON.stringify({
          applied_seq: 3,
          cursor: null,
          scope: "types",
          types: ["MyApp.Task"],
        }),
      });

      sinon.assert.calledOnceWithExactly(reading, written);
      sinon.assert.calledOnceWithExactly(
        persisting,
        records,
        null,
        [],
        null,
        null,
        [],
      );
    });

    it("stores the marks standing on a page's row it stores", () => {
      const persisting = sinon.stub(Durability, "persistFrame");

      const batch = pageBatch(7, "t1");

      sinon
        .stub(LocalDatabase, "markTypesSynced")
        .returns(new Set(["MyApp.Task t1"]));

      Batches.pending = [batch];

      eventSource.listeners.synced({
        data: JSON.stringify({
          cursor: null,
          scope: "types",
          types: ["MyApp.Task"],
        }),
      });

      assert.deepStrictEqual(persisting.firstCall.args[5], [
        {indexes: [0], seq: 7},
      ]);

      Batches.reset();
    });

    // A catch-up's marker can sweep a row a stored set names, with no row of its own to write. Only
    // the tab storing a frame takes what it took out of stored sets, so a tab handed one still has
    // it queued when it next hears a marker, by which time the pair may be back.
    it("stores the pairs the marker's sweep took out, and none a relayed frame left", () => {
      const persisting = sinon.stub(Durability, "persistFrame");

      const removal = (id) => ({
        id,
        relationship: "tasks",
        targetIds: ["t1"],
        type: "MyApp.Project",
      });

      const taking = sinon.stub(LocalDatabase, "takeStoredFactRemovals");

      taking.onFirstCall().returns([removal("relayed")]);
      taking.onSecondCall().returns([removal("swept")]);

      eventSource.listeners.synced({
        data: JSON.stringify({cursor: null, scope: "all"}),
      });

      sinon.assert.calledOnceWithExactly(
        persisting,
        [],
        null,
        [removal("swept")],
        null,
        null,
        [],
      );
    });

    it("passes the marker's number on to what it settles", () => {
      const marking = sinon.spy(LocalDatabase, "markTypesSynced");

      SyncStream.receiveFrame("synced", {
        applied_seq: 7,
        cursor: null,
        scope: "types",
        types: ["MyApp.Task"],
      });

      sinon.assert.calledOnceWithExactly(marking, ["MyApp.Task"], 7);
    });

    it("answers what a types marker's sweep changed", () => {
      const written = new Set(["MyApp.Task t1"]);

      sinon.stub(LocalDatabase, "markTypesSynced").returns(written);

      const answered = SyncStream.receiveFrame("synced", {
        applied_seq: 7,
        cursor: null,
        scope: "types",
        types: ["MyApp.Task"],
      });

      assert.strictEqual(answered, written);
    });

    // A first arrival's types markers are narrower than the claim a place makes, so they name
    // none - and a server built before this frame carried one names nothing at all.
    it("leaves the place alone for a marker naming none", () => {
      const persisting = sinon.stub(Durability, "persistFrame");

      eventSource.listeners.sync_deltas({
        data: JSON.stringify({
          applied_seq: null,
          cursor: "Nzc4LjA",
          deltas: {},
        }),
      });

      eventSource.listeners.synced({
        data: envelope("types", null, ["MyApp.Task"]),
      });

      assert.equal(SyncStream.syncCursor, "Nzc4LjA");
      assert.isTrue(persisting.calledOnce);
    });
  });

  // A fill's marker carries the fill's one final point, but each type's rows reach it only at that
  // type's own marker: the rows of a type still to come arrive in no number order.
  describe("a fill's final point", () => {
    const NOTE = "MyApp.Note";
    const TASK = "MyApp.Task";

    const attributes = {
      id: "id",
      server_created_seq: "integer",
      server_updated_seq: "integer",
      title: "string",
    };

    const row = (id, seq) => ({
      id,
      server_created_seq: seq,
      server_updated_seq: seq,
      title: "Draft copy",
    });

    const chunk = (type, rows) => ({
      applied_seq: null,
      cursor: null,
      deltas: {put_entity: {[type]: rows}},
      final_seq: null,
    });

    const typeMarker = (type, finalSeq) => ({
      applied_seq: null,
      cursor: null,
      final_seq: finalSeq,
      scope: "types",
      types: [type],
    });

    const allMarker = (finalSeq) => ({
      cursor: "Nzc4LjA",
      final_seq: finalSeq,
      scope: "all",
    });

    const created = (type, id) =>
      LocalDatabase.baseRow(type, id).server_created_seq;

    beforeEach(() => {
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        model: {
          [NOTE]: {attributes, relationships: {}, serverOnly: []},
          [TASK]: {attributes, relationships: {}, serverOnly: []},
        },
        protocolVersion: 1,
      };

      sinon.stub(Batches, "landUnsent");
    });

    afterEach(() => {
      delete globalThis.Hologram.sync;
    });

    // Filed at the first type's marker, a later type's 80 would read as the newest final number
    // while its 60 is still on the way, and a read marker saved then would skip the 60.
    it("holds a type's numbers back until that type's marker", () => {
      SyncStream.receiveFrame("sync_deltas", chunk(TASK, [row("t1", 90)]));
      SyncStream.receiveFrame("synced", typeMarker(TASK, 100));
      SyncStream.receiveFrame("sync_deltas", chunk(NOTE, [row("n1", 80)]));

      assert.isNull(created(NOTE, "n1"));

      SyncStream.receiveFrame("sync_deltas", chunk(NOTE, [row("n2", 60)]));

      assert.isNull(created(NOTE, "n2"));

      SyncStream.receiveFrame("synced", typeMarker(NOTE, 100));

      assert.equal(created(NOTE, "n1"), 80);
      assert.equal(created(NOTE, "n2"), 60);
      assert.isNull(LocalDatabase.finalSeq());
    });

    it("files a number of a type already marked as it arrives", () => {
      SyncStream.receiveFrame("synced", typeMarker(TASK, 100));
      SyncStream.receiveFrame("sync_deltas", chunk(TASK, [row("t1", 90)]));

      assert.equal(created(TASK, "t1"), 90);
      assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
    });

    it("holds a number above the marker's point back for its type", () => {
      SyncStream.receiveFrame("synced", typeMarker(TASK, 100));
      SyncStream.receiveFrame("sync_deltas", chunk(TASK, [row("t1", 110)]));

      assert.isNull(created(TASK, "t1"));
    });

    it("makes the point every type's at the marker ending the fill", () => {
      SyncStream.receiveFrame("synced", typeMarker(TASK, 100));
      SyncStream.receiveFrame("sync_deltas", chunk(NOTE, [row("n1", 80)]));
      SyncStream.receiveFrame("synced", allMarker(100));

      assert.equal(LocalDatabase.finalSeq(), 100);
      assert.equal(created(NOTE, "n1"), 80);
    });

    // The rows at or below the kept point stay held until the markers say which go, so their
    // numbers stay final, while one above it waits for its type's marker.
    it("keeps a refill's old point for every type", () => {
      LocalDatabase.raiseFinal(50);

      SyncStream.receiveFrame("sync_resync", {reason: "gap_too_large"});
      SyncStream.receiveFrame("synced", typeMarker(TASK, 100));

      SyncStream.receiveFrame(
        "sync_deltas",
        chunk(NOTE, [row("n1", 40), row("n2", 70)]),
      );

      assert.equal(LocalDatabase.finalSeq(), 50);
      assert.equal(created(NOTE, "n1"), 40);
      assert.isNull(created(NOTE, "n2"));
    });

    // A fill begun again says nothing of a type until its own marker in it.
    it("forgets a type's point when the fill starts over", () => {
      SyncStream.receiveFrame("synced", typeMarker(TASK, 100));
      SyncStream.receiveFrame("sync_resync", {reason: "gap_too_large"});
      SyncStream.receiveFrame("sync_deltas", chunk(TASK, [row("t1", 90)]));

      assert.isNull(created(TASK, "t1"));
    });

    describe("naming its digest of the sync tokens", () => {
      const waiting = (type, id) => LocalDatabase.waitingNumbers(type, id);

      // A row under the digest held, with a number filed and one that waits.
      const holdUnderFirstDigest = () => {
        LocalDatabase.adoptSyncTokensDigest("digest-1");
        LocalDatabase.raiseFinal(1000);

        LocalDatabase.putRow(
          TASK,
          LocalDatabase.holdNumbers(TASK, {
            ...row("t1", 900),
            server_updated_seq: 1005,
          }),
        );
      };

      for (const reason of ["policy_digest", "gap_too_large"]) {
        it(`shows no number and drops the held ones when a refill names another digest (${reason})`, () => {
          holdUnderFirstDigest();

          SyncStream.receiveFrame("sync_resync", {reason});

          assert.equal(created(TASK, "t1"), 900);

          SyncStream.receiveFrame("sync_deltas", {
            ...chunk(TASK, [row("t2", 5)]),
            sync_tokens_digest: "digest-2",
          });

          assert.equal(LocalDatabase.syncTokensDigest(), "digest-2");
          assert.isNull(LocalDatabase.finalSeq());
          assert.isNull(created(TASK, "t1"));
          assert.isNull(waiting(TASK, "t1"));
          assert.isNull(created(TASK, "t2"));

          SyncStream.receiveFrame("synced", {
            ...typeMarker(TASK, 10),
            sync_tokens_digest: "digest-2",
          });

          assert.equal(created(TASK, "t2"), 5);
        });
      }

      it("keeps the point and the numbers when a refill names the same digest", () => {
        holdUnderFirstDigest();

        SyncStream.receiveFrame("sync_resync", {reason: "gap_too_large"});

        SyncStream.receiveFrame("sync_deltas", {
          ...chunk(TASK, [row("t2", 5)]),
          sync_tokens_digest: "digest-1",
        });

        assert.equal(LocalDatabase.finalSeq(), 1000);
        assert.equal(created(TASK, "t1"), 900);
        assert.equal(waiting(TASK, "t1").numbers.server_updated_seq, 1005);
        assert.equal(created(TASK, "t2"), 5);
      });

      it("keeps restored numbers when the stream goes on under the stored digest", () => {
        LocalDatabase.restore(
          [
            {
              facts: {},
              id: "t1",
              row: row("t1", 8),
              type: TASK,
              waiting: {numbers: {server_updated_seq: 15}, own: false},
            },
          ],
          10,
          "Nzc4LjA",
          true,
          "digest-1",
        );

        SyncStream.receiveFrame("sync_deltas", {
          ...chunk(TASK, [row("t2", 12)]),
          sync_tokens_digest: "digest-1",
        });

        assert.equal(LocalDatabase.finalSeq(), 10);
        assert.equal(created(TASK, "t1"), 8);
        assert.equal(waiting(TASK, "t1").numbers.server_updated_seq, 15);
      });

      for (const [event, frame] of [
        ["sync_deltas", chunk(TASK, [row("t2", 5)])],
        ["synced", allMarker(null)],
      ]) {
        it(`keeps the digest, the point and the numbers for a frame naming no digest (${event})`, () => {
          holdUnderFirstDigest();

          SyncStream.receiveFrame(event, frame);

          assert.equal(LocalDatabase.syncTokensDigest(), "digest-1");
          assert.equal(LocalDatabase.finalSeq(), 1000);
          assert.equal(created(TASK, "t1"), 900);
          assert.equal(waiting(TASK, "t1").numbers.server_updated_seq, 1005);
        });
      }

      for (const reason of ["retention", "cursor"]) {
        it(`adopts the digest a refill names after the held one was forgotten (${reason})`, () => {
          holdUnderFirstDigest();

          SyncStream.receiveFrame("sync_resync", {reason});

          SyncStream.receiveFrame("sync_deltas", {
            ...chunk(TASK, [row("t2", 5)]),
            sync_tokens_digest: "digest-2",
          });

          assert.isNull(created(TASK, "t1"));

          SyncStream.receiveFrame("synced", {
            ...typeMarker(TASK, 10),
            sync_tokens_digest: "digest-2",
          });

          assert.equal(LocalDatabase.syncTokensDigest(), "digest-2");
          assert.equal(created(TASK, "t2"), 5);
        });
      }

      for (const [event, frame] of [
        ["sync_deltas", chunk(TASK, [row("t2", 5)])],
        ["synced", allMarker(10)],
      ]) {
        it(`adopts the digest before the frame is stored (${event})`, () => {
          LocalDatabase.adoptSyncTokensDigest("digest-1");

          const held = [];

          sinon
            .stub(Durability, "persistFrame")
            .callsFake(() => held.push(LocalDatabase.syncTokensDigest()));

          eventSource.listeners[event]({
            data: JSON.stringify({
              ...frame,
              protocol_version: 1,
              sync_tokens_digest: "digest-2",
            }),
          });

          assert.deepStrictEqual(held, ["digest-2"]);
        });
      }

      it("forgets the point and the numbers taken under another digest in a tab that follows", () => {
        holdUnderFirstDigest();

        Tabs.receive({
          event: "sync_deltas",
          frame: {
            ...chunk(TASK, [row("t2", 5)]),
            sync_tokens_digest: "digest-2",
          },
          kind: "frame",
        });

        assert.equal(LocalDatabase.syncTokensDigest(), "digest-2");
        assert.isNull(LocalDatabase.finalSeq());
        assert.isNull(created(TASK, "t1"));
        assert.isNull(created(TASK, "t2"));
      });

      it("takes the point of a marker naming another digest in place of the one held", () => {
        holdUnderFirstDigest();

        SyncStream.receiveFrame("synced", {
          ...allMarker(60),
          sync_tokens_digest: "digest-2",
        });

        assert.equal(LocalDatabase.syncTokensDigest(), "digest-2");
        assert.equal(LocalDatabase.finalSeq(), 60);
        assert.isNull(created(TASK, "t1"));
        assert.isNull(waiting(TASK, "t1"));
      });
    });

    // A follower is handed the frame with its reason, and forgets what the leader does.
    it("forgets the point, the numbers and the verdicts on a rebuild in a tab that follows", () => {
      LocalDatabase.raiseFinal(1000);

      LocalDatabase.putRow(TASK, {
        ...row("t1", 900),
        $verdicts: {"delete:aa": true},
      });

      Tabs.receive({
        event: "sync_resync",
        frame: {reason: "rebuild"},
        kind: "frame",
      });

      assert.isNull(LocalDatabase.finalSeq());
      assert.isNull(created(TASK, "t1"));
      assert.notProperty(LocalDatabase.baseRow(TASK, "t1"), "$verdicts");
    });

    // A follower is handed the leader's frames, and has to hold back what the leader does.
    it("holds the same numbers back in a tab that follows", () => {
      const relay = (event, frame) =>
        Tabs.receive({event, frame, kind: "frame"});

      relay("synced", typeMarker(TASK, 100));
      relay("sync_deltas", chunk(NOTE, [row("n1", 80)]));

      assert.isNull(created(NOTE, "n1"));

      relay("synced", typeMarker(NOTE, 100));

      assert.equal(created(NOTE, "n1"), 80);
    });
  });

  // The tabs of a browser that have no stream of their own are handed what this one receives.
  describe("telling the group", () => {
    let originalSync;

    beforeEach(() => {
      originalSync = globalThis.Hologram.sync;
    });

    afterEach(() => {
      globalThis.Hologram.sync = originalSync;
    });

    const frame = () =>
      JSON.stringify({
        applied_seq: null,
        cursor: "Nzc4LjA",
        data_model_digest: "a3f9c2",
        deltas: {},
        protocol_version: 1,
      });

    // Naming the types this bundle syncs, which its stream asks the server for.
    it("hands each frame to the group", () => {
      globalThis.Hologram.sync = {...originalSync, syncedTypes: ["MyApp.Task"]};

      const posting = sinon.stub(Tabs, "post");

      eventSource.listeners.sync_deltas({data: frame()});

      assert.isTrue(posting.calledOnce);

      assert.deepStrictEqual(posting.firstCall.args[0], {
        event: "sync_deltas",
        frame: JSON.parse(frame()),
        kind: "frame",
        lazyTypes: [],
        syncedTypes: ["MyApp.Task"],
        writeId: Durability.writeId,
      });

      assert.isString(Durability.writeId);
    });

    it("names the write a completeness marker was stored under", () => {
      const posting = sinon.stub(Tabs, "post");

      eventSource.listeners.synced({
        data: JSON.stringify({
          cursor: "Nzc4LjA",
          protocol_version: 1,
          scope: "all",
        }),
      });

      assert.isString(Durability.writeId);
      assert.equal(posting.firstCall.args[0].writeId, Durability.writeId);
    });

    // The order is the whole reason a tab joining the group cannot miss a frame: the message goes
    // out once the write has landed, so a tab that reads the store on hearing it reads a store
    // that already holds it, and a frame the store lost was told to nobody.
    it("tells the group of a frame once it is written down", () => {
      const written = Promise.resolve();
      const persisting = sinon
        .stub(Durability, "persistFrame")
        .returns(written);
      const posting = sinon.stub(Tabs, "post");

      eventSource.listeners.sync_deltas({data: frame()});

      assert.isTrue(persisting.calledBefore(posting));
      assert.strictEqual(posting.firstCall.args[1], written);
    });

    it("tells the group of a completeness marker once its place is written down", () => {
      const written = Promise.resolve();

      sinon.stub(Durability, "persistFrame").returns(written);

      const posting = sinon.stub(Tabs, "post");

      eventSource.listeners.synced({
        data: JSON.stringify({
          cursor: "Nzc4LjA",
          protocol_version: 1,
          scope: "all",
        }),
      });

      assert.strictEqual(posting.firstCall.args[1], written);
    });

    // Either half lost mends itself: the tabs that heard a resync hold no place, and a store a clear
    // emptied holds none - and the next tab to lead starts over from either.
    it("tells the group of a resync without waiting for the clear", () => {
      sinon.stub(Durability, "clear").returns(new Promise(() => {}));

      const posting = sinon.stub(Tabs, "post");

      eventSource.listeners.sync_resync({
        data: JSON.stringify({
          protocol_version: 1,
          reason: "cursor_unreadable",
        }),
      });

      assert.isNull(posting.firstCall.args[1]);
    });

    it("hands over a completeness marker, a resync, a stale-bundle notice and the rules too", () => {
      Durability.writeId = "write-1";

      globalThis.Hologram.sync = {
        lazyTypes: ["MyApp.Product"],
        model: {},
        policyDigest: "0123456789abcdef",
      };

      const posting = sinon.stub(Tabs, "post");

      try {
        eventSource.listeners.synced({
          data: JSON.stringify({
            cursor: null,
            protocol_version: 1,
            scope: "all",
          }),
        });

        eventSource.listeners.sync_resync({
          data: JSON.stringify({
            protocol_version: 1,
            reason: "cursor_unreadable",
          }),
        });

        eventSource.listeners.sync_reload({
          data: JSON.stringify({
            protocol_version: 1,
            reason: "data_model_digest",
          }),
        });

        eventSource.listeners.sync_rules({
          data: JSON.stringify({
            policy_digest: "fedcba9876543210",
            protocol_version: 1,
            rules: {},
          }),
        });
      } finally {
        delete globalThis.Hologram.sync;
      }

      assert.deepStrictEqual(
        posting.args.map(([message]) => message.event),
        ["synced", "sync_resync", "sync_reload", "sync_rules"],
      );

      // Every frame, since a marker and a stop hold only for a tab declaring the same types lazy,
      // and the rows and place of the rest are a whole pot only there.
      assert.deepStrictEqual(
        posting.args.map(([message]) => message.lazyTypes),
        [
          ["MyApp.Product"],
          ["MyApp.Product"],
          ["MyApp.Product"],
          ["MyApp.Product"],
        ],
      );

      // A marker naming no place writes nothing, and nor does a notice or the rules - so none of
      // them waits for a write of its own.
      assert.isNull(posting.args[0][1]);
      assert.isNull(posting.args[1][1]);
      assert.isNull(posting.args[2][1]);
      assert.isNull(posting.args[3][1]);

      // And none of them names a write.
      posting.args.forEach(([message]) =>
        assert.notProperty(message, "writeId"),
      );
    });
  });
});
