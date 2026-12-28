"use strict";

import {
  assert,
  defineRuntimeGlobals,
  initComponentRegistryEntry,
  registerWebApis,
  setDataLayer,
  sinon,
} from "./support/helpers.mjs";

import ActionQueue from "../../assets/js/action_queue.mjs";
import ActionRunner from "../../assets/js/action_runner.mjs";
import ActionScheduler from "../../assets/js/action_scheduler.mjs";
import App from "../../assets/js/app.mjs";
import Batches from "../../assets/js/batches.mjs";
import Client from "../../assets/js/client.mjs";
import ComponentRegistry from "../../assets/js/component_registry.mjs";
import Config from "../../assets/js/config.mjs";
import DataLayer from "../../assets/js/data_layer.mjs";
import DatabaseNotice from "../../assets/js/database_notice.mjs";
import Deserializer from "../../assets/js/deserializer.mjs";
import GlobalRegistry from "../../assets/js/global_registry.mjs";
import Hologram from "../../assets/js/hologram.mjs";
import IdentityTracker from "../../assets/js/identity_tracker.mjs";
import LiveReload from "../../assets/js/live_reload.mjs";
import LocalDatabase from "../../assets/js/local_database.mjs";
import Logger from "../../assets/js/logger.mjs";
import MountedPage from "../../assets/js/mounted_page.mjs";
import PageCode from "../../assets/js/page_code.mjs";
import PageEpochs from "../../assets/js/page_epochs.mjs";
import PageRender from "../../assets/js/page_render.mjs";
import PageTransition from "../../assets/js/page_transition.mjs";
import PendingActions from "../../assets/js/pending_actions.mjs";
import PageUser from "../../assets/js/page_user.mjs";
import Replica from "../../assets/js/replica.mjs";
import ScriptRegistry from "../../assets/js/script_registry.mjs";
import Serializer from "../../assets/js/serializer.mjs";
import Sse from "../../assets/js/sse.mjs";
import SubscriptionReceiptRegistry from "../../assets/js/subscription_receipt_registry.mjs";
import SyncStream from "../../assets/js/sync_stream.mjs";
import Tabs from "../../assets/js/tabs.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

// Without this the file passes only when something else in the run has installed sessionStorage
// first: every handler here that logs - a resync, a reload notice, a stream dying inside the
// stability window - writes there through Logger, and a suite that leans on its neighbours cannot
// be run by itself or trusted to say which change broke it.
registerWebApis();

describe("Sse", () => {
  let animationFrames;
  let fetchStub;
  let mockEventSource;
  let originalInstanceId, originalInstanceToken;
  let originalSwitchNumber;
  let originalWindow;

  const binding = (channel, cid) => Type.tuple([channel, Type.bitstring(cid)]);

  const receipt = (channel, cid, token) =>
    Type.tuple([channel, Type.bitstring(cid), Type.bitstring(token)]);

  const bindingA = binding(Type.atom("room_a"), "page");
  const bindingB = binding(Type.atom("room_b"), "widget");

  const encodedBindingA = Type.encodeMapKey(bindingA);
  const encodedBindingB = Type.encodeMapKey(bindingB);

  const receiptA = receipt(Type.atom("room_a"), "page", "token-a");
  const receiptB = receipt(Type.atom("room_b"), "widget", "token-b");

  // A term the way the server sends it: the serialized text for an event whose data is the term
  // alone, parsed along with its envelope for an action, a broadcast or the handshake reply.
  const serializedText = (term) => Serializer.serialize(term, "server");
  const serializedValue = (term) => JSON.parse(serializedText(term));

  function stubHandshakeResponse({
    handshakeId = "test-handshake-id",
    heartbeatIntervalMs = 15_000,
    refreshedReceipts = Type.list(),
    ok = true,
    replica = undefined,
    replicaRefused = undefined,
    status = 200,
    ...session
  } = {}) {
    const serializedRefreshedReceipts = serializedValue(refreshedReceipts);

    fetchStub.resolves({
      ok,
      status,
      json: async () => ({
        handshakeId,
        heartbeatIntervalMs,
        refreshedReceipts: serializedRefreshedReceipts,
        ...session,
        replica,
        replicaRefused,
      }),
    });
  }

  // Each stream its own object with a ready state, so a test can tell them apart and reconnect()
  // keeps the one it replaces. A test that uses them ends with Sse.suspend(), which lets go of
  // those kept. Answers the streams opened, in order.
  function stubDistinctStreams() {
    const streams = [];

    globalThis.EventSource = sinon.stub().callsFake(() => {
      const stream = {
        ...mockEventSource,
        close: sinon.spy(function () {
          this.readyState = 2;
        }),
        listeners: {},
        readyState: 0,
      };

      streams.push(stream);

      return stream;
    });

    Object.assign(globalThis.EventSource, {CONNECTING: 0, OPEN: 1, CLOSED: 2});

    return streams;
  }

  function openStream(stream) {
    stream.readyState = 1;
    stream.onopen({});
  }

  beforeEach(() => {
    ComponentRegistry.clear();

    Sse.eventSource = null;
    Sse.heartbeatIntervalMs = null;
    Sse.heartbeatTimer = null;
    Sse.isStarted = false;
    Sse.isSuspended = false;
    Sse.reconnectAttempts = 0;
    Sse.reconnectTimer = null;
    Sse.reloadDeferrals = 0;
    Sse.isAskingForReplica = false;
    Sse.replicaAskId = 0;
    Sse.runId = 0;
    Sse.stabilityTimer = null;

    SubscriptionReceiptRegistry.entries.clear();
    SubscriptionReceiptRegistry.releaseClaims();

    mockEventSource = {
      close: sinon.spy(),
      listeners: {},
      addEventListener: function (type, listener) {
        this.listeners[type] = listener;
      },
      onerror: null,
      onopen: null,
    };

    globalThis.EventSource = sinon.stub().returns(mockEventSource);
    fetchStub = sinon.stub(globalThis, "fetch");

    SyncStream.renderScheduled = false;
    SyncStream.syncCursor = null;

    LocalDatabase.reset();

    originalWindow = globalThis.window;

    // The scheduled repaint is captured rather than run: what a test asserts is that ONE was
    // asked for, and running it here would drag a whole render into a transport test.
    animationFrames = [];

    globalThis.window = {
      location: {reload: sinon.spy()},
      requestAnimationFrame: (callback) => animationFrames.push(callback),
    };

    originalInstanceId = App.instanceId;
    originalInstanceToken = App.instanceToken;
    App.instanceId = "test-instance-id";
    App.instanceToken = "test-instance-token";

    originalSwitchNumber = Client.switchNumber;
    Client.switchNumber = 1_000;
  });

  afterEach(() => {
    sinon.restore();

    delete globalThis.EventSource;
    globalThis.window = originalWindow;
    Hologram.dataLayer = null;

    App.instanceId = originalInstanceId;
    App.instanceToken = originalInstanceToken;
    Client.switchNumber = originalSwitchNumber;

    ComponentRegistry.clear();
    Replica.reset();
    SubscriptionReceiptRegistry.entries.clear();
    SubscriptionReceiptRegistry.releaseClaims();
  });

  describe("askForReplica()", () => {
    const minted = {id: "replica-minted", token: "token-minted"};

    let flush, timers;

    beforeEach(() => {
      timers = sinon.useFakeTimers({toFake: ["setTimeout", "clearTimeout"]});
      flush = sinon.stub(Batches, "flush").resolves();

      sinon.stub(Math, "random").returns(0.5);
      sinon.stub(Logger, "debug");

      setDataLayer();

      sinon.stub(Hologram.dataLayer, "listenToStream");

      // The stream opened once a pair arrives greets with no page, so it needs no sync settings: a
      // test file before this one can leave the runtime on a page it mounted.
      sinon.stub(MountedPage, "module").returns(null);

      Replica.offer({id: "replica-page", token: "token-page"});
      Replica.requestOwn();
      Replica.refuseMint();

      Sse.eventSource = mockEventSource;
    });

    const askToTheEnd = async () => {
      const asking = Sse.askForReplica();

      await timers.tickAsync(
        Sse.MAX_RECONNECT_DELAY * Sse.MAX_REPLICA_ASKS * 2,
      );
      await asking;
    };

    // The stream hears of a sign-in before the browser has the new session cookie.
    it("takes a pair that arrives after refusals under the old cookie", async () => {
      fetchStub.onCall(0).resolves({
        ok: true,
        json: async () => ({replicaRefused: true}),
      });

      fetchStub.resolves({
        ok: true,
        json: async () => ({
          handshakeId: "test-handshake-id",
          heartbeatIntervalMs: 15_000,
          refreshedReceipts: serializedValue(Type.list()),
          replica: minted,
        }),
      });

      await askToTheEnd();

      assert.equal(Replica.id, "replica-minted");
      assert.isFalse(Replica.mintRefused);
      sinon.assert.calledOnce(flush);
    });

    it("replaces the stream once a pair has arrived", async () => {
      stubHandshakeResponse({replica: minted});

      await askToTheEnd();

      sinon.assert.calledOnce(globalThis.EventSource);
    });

    // A stream reopened under the old cookie would serve the previous user's rows.
    it("leaves the open stream alone while refused", async () => {
      stubHandshakeResponse({replicaRefused: true});

      await askToTheEnd();

      sinon.assert.notCalled(mockEventSource.close);
      sinon.assert.notCalled(globalThis.EventSource);
      sinon.assert.callCount(fetchStub, Sse.MAX_REPLICA_ASKS);
      assert.isTrue(Replica.mintRefused);
    });

    it("keeps asking after a request that failed", async () => {
      fetchStub.onCall(0).rejects(new Error("offline"));

      fetchStub.resolves({
        ok: true,
        json: async () => ({
          handshakeId: "test-handshake-id",
          heartbeatIntervalMs: 15_000,
          refreshedReceipts: serializedValue(Type.list()),
          replica: minted,
        }),
      });

      await askToTheEnd();

      assert.equal(Replica.id, "replica-minted");
    });

    it("moves on from a request that never answers", async () => {
      fetchStub.onCall(0).callsFake(
        (_path, {signal}) =>
          new Promise((_resolve, reject) => {
            signal?.addEventListener("abort", () =>
              reject(new Error("aborted")),
            );
          }),
      );

      fetchStub.resolves({
        ok: true,
        json: async () => ({
          handshakeId: "test-handshake-id",
          heartbeatIntervalMs: 15_000,
          refreshedReceipts: serializedValue(Type.list()),
          replica: minted,
        }),
      });

      Sse.askForReplica();

      await timers.tickAsync(
        Config.writeTimeoutMs + Sse.MAX_RECONNECT_DELAY * 2,
      );

      assert.equal(Replica.id, "replica-minted");
    });

    it("stops once the page is left", async () => {
      stubHandshakeResponse({replica: minted});

      const asking = Sse.askForReplica();

      Sse.suspend();

      await timers.tickAsync(Sse.MAX_RECONNECT_DELAY);
      await asking;

      sinon.assert.notCalled(fetchStub);
      assert.isTrue(Replica.mintRefused);
    });

    it("starts over when the page comes back, with one ask running", async () => {
      stubHandshakeResponse({replicaRefused: true});

      const asking = Sse.askForReplica();

      Sse.suspend();
      Sse.resume();

      await timers.tickAsync(
        Sse.MAX_RECONNECT_DELAY * Sse.MAX_REPLICA_ASKS * 2,
      );
      await asking;

      sinon.assert.callCount(fetchStub, Sse.MAX_REPLICA_ASKS);
      assert.isFalse(Sse.isAskingForReplica);
    });

    // The new cookie can land after the one handshake the return makes.
    it("takes a pair that arrives after the page came back", async () => {
      stubHandshakeResponse({replicaRefused: true});

      Sse.askForReplica();
      Sse.suspend();
      Sse.resume();

      await timers.tickAsync(Sse.MAX_RECONNECT_DELAY);

      stubHandshakeResponse({replica: minted});

      await timers.tickAsync(
        Sse.MAX_RECONNECT_DELAY * Sse.MAX_REPLICA_ASKS * 2,
      );

      assert.equal(Replica.id, "replica-minted");
    });

    it("starts no ask on a return when none was running", async () => {
      Sse.suspend();
      Sse.resume();

      await timers.tickAsync(Sse.MAX_RECONNECT_DELAY * 2);

      sinon.assert.notCalled(fetchStub);
    });

    it("starts no ask on a return after the last one ended", async () => {
      stubHandshakeResponse({replicaRefused: true});

      await askToTheEnd();

      fetchStub.resetHistory();

      Sse.suspend();
      Sse.resume();

      await timers.tickAsync(Sse.MAX_RECONNECT_DELAY * 2);

      sinon.assert.notCalled(fetchStub);
    });

    it("drops an answer that arrives after the page was left", async () => {
      let answer;

      stubHandshakeResponse({replicaRefused: true});

      fetchStub.onFirstCall().returns(
        new Promise((resolve) => {
          answer = resolve;
        }),
      );

      Sse.askForReplica();

      await timers.tickAsync(Sse.MAX_RECONNECT_DELAY);

      Sse.suspend();
      Sse.resume();

      answer({ok: true, json: async () => ({replica: minted})});

      await timers.tickAsync(
        Sse.MAX_RECONNECT_DELAY * Sse.MAX_REPLICA_ASKS * 2,
      );

      assert.equal(Replica.id, "replica-page");
      assert.isTrue(Replica.mintRefused);
    });

    it("stops once another handshake has brought a pair", async () => {
      stubHandshakeResponse({replicaRefused: true});

      const asking = Sse.askForReplica();

      Replica.takeMinted(minted);

      await timers.tickAsync(Sse.MAX_RECONNECT_DELAY);
      await asking;

      sinon.assert.notCalled(fetchStub);
    });

    it("leaves only the latest asking running", async () => {
      stubHandshakeResponse({replicaRefused: true});

      const first = Sse.askForReplica();
      const second = Sse.askForReplica();

      await timers.tickAsync(
        Sse.MAX_RECONNECT_DELAY * Sse.MAX_REPLICA_ASKS * 2,
      );
      await Promise.all([first, second]);

      sinon.assert.callCount(fetchStub, Sse.MAX_REPLICA_ASKS);
    });
  });

  describe("buildHandshakePayload()", () => {
    it("returns an empty receipts list when no receipts are stored", () => {
      const payload = Sse.buildHandshakePayload();

      const expected = Type.map([
        [Type.atom("instance_id"), Type.bitstring("test-instance-id")],
        [
          Type.bitstring("instance_token"),
          Type.bitstring("test-instance-token"),
        ],
        [Type.atom("receipts"), Type.list()],
      ]);

      assert.deepStrictEqual(payload, expected);
    });

    it("extracts the token from each stored receipt", () => {
      SubscriptionReceiptRegistry.entries.set("key-a", receiptA);
      SubscriptionReceiptRegistry.entries.set("key-b", receiptB);

      const payload = Sse.buildHandshakePayload();

      const expected = Type.map([
        [Type.atom("instance_id"), Type.bitstring("test-instance-id")],
        [
          Type.bitstring("instance_token"),
          Type.bitstring("test-instance-token"),
        ],
        [
          Type.atom("receipts"),
          Type.list([Type.bitstring("token-a"), Type.bitstring("token-b")]),
        ],
      ]);

      assert.deepStrictEqual(payload, expected);
    });

    it("asks for an identity while the tab is waiting for one", () => {
      setDataLayer();
      Replica.adopt({id: "replica-held", token: "token-held"});
      Replica.requestOwn();

      const payload = Sse.buildHandshakePayload();

      const expected = Type.map([
        [Type.atom("instance_id"), Type.bitstring("test-instance-id")],
        [
          Type.bitstring("instance_token"),
          Type.bitstring("test-instance-token"),
        ],
        [Type.atom("receipts"), Type.list()],
        [Type.atom("replica_id"), Type.bitstring("replica-held")],
        [Type.atom("replica_token"), Type.bitstring("token-held")],
      ]);

      assert.deepStrictEqual(payload, expected);
    });
  });

  describe("hasStream()", () => {
    beforeEach(() => {
      globalThis.EventSource.CLOSED = 2;
      stubHandshakeResponse();
    });

    it("is false before the first handshake answers", () => {
      Sse.connect();

      assert.isFalse(Sse.hasStream());
    });

    it("is true once a handshake opened a stream", async () => {
      mockEventSource.readyState = 0;

      await Sse.connect();

      assert.isTrue(Sse.hasStream());
    });

    it("is false once the stream is closed", async () => {
      mockEventSource.readyState = 2;

      await Sse.connect();

      assert.isFalse(Sse.hasStream());
    });
  });

  describe("limitHandshake()", () => {
    let timers;

    beforeEach(() => {
      timers = sinon.useFakeTimers({toFake: ["setTimeout", "clearTimeout"]});

      stubHandshakeResponse();
    });

    afterEach(() => {
      timers.restore();
    });

    it("sets a deadline on a handshake on its way, counted from the first call", () => {
      fetchStub.returns(new Promise(() => {}));

      Sse.connect();

      const {signal} = fetchStub.firstCall.args[1];

      timers.tick(Config.writeTimeoutMs);
      assert.isFalse(signal.aborted);

      Sse.limitHandshake();
      timers.tick(Config.writeTimeoutMs - 1);
      Sse.limitHandshake();
      assert.isFalse(signal.aborted);

      timers.tick(1);
      assert.isTrue(signal.aborted);

      sinon.assert.calledOnce(fetchStub);
    });

    it("leaves a handshake that answers in time to open its stream", async () => {
      const connecting = Sse.connect();

      Sse.limitHandshake();
      await connecting;

      const {signal} = fetchStub.firstCall.args[1];

      timers.tick(Config.writeTimeoutMs);

      assert.isFalse(signal.aborted);
      sinon.assert.calledOnce(globalThis.EventSource);
    });

    it("does nothing once the handshake is over", async () => {
      await Sse.connect();

      Sse.limitHandshake();
      timers.tick(Config.writeTimeoutMs);

      assert.isFalse(fetchStub.firstCall.args[1].signal.aborted);
    });
  });

  describe("reconnect()", () => {
    // Answered late, it would close the stream the restart opened and open one of its own.
    it("drops a handshake already in flight", async () => {
      let answer;

      stubHandshakeResponse();

      fetchStub.onFirstCall().returns(
        new Promise((resolve) => {
          answer = resolve;
        }),
      );

      const overtaken = Sse.connect();

      await Sse.reconnect();

      sinon.assert.calledOnce(globalThis.EventSource);

      answer({
        json: async () => ({
          handshakeId: "overtaken",
          heartbeatIntervalMs: 15_000,
          refreshedReceipts: serializedValue(Type.list()),
        }),
        ok: true,
        status: 200,
      });

      await overtaken;

      sinon.assert.calledOnce(globalThis.EventSource);
      sinon.assert.notCalled(mockEventSource.close);
    });

    // Both sides. The identity is module state, and the connect() tests below assert their whole
    // greeting URL - one left adopted here puts a replica on theirs and fails them, a long way
    // from anything that mentions an identity.
    beforeEach(() => {
      Replica.reset();
    });

    // The greeting is removed here rather than at the end of the test that sets it, as this file's
    // connect() describe already learned: a failed assertion skips the line and leaves it standing
    // for every test after it.
    afterEach(() => {
      Replica.reset();

      delete globalThis.Hologram.sync;
    });

    // The greeting is built at connect time and nowhere else, so a client whose identity changed
    // has to open a stream again for the server to hear about it.
    it("opens a new stream carrying the current identity", async () => {
      setDataLayer();
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };

      sinon
        .stub(MountedPage, "module")
        .returns(Type.atom("Elixir.MyApp.BoardPage"));

      sinon.stub(Logger, "debug");
      stubHandshakeResponse({handshakeId: "abc-handshake-id"});

      Replica.adopt({id: "r-refused", token: "statement-refused"});

      await Sse.connect();

      Replica.adopt({id: "r-fresh", token: "statement-fresh"});

      await Sse.reconnect();

      assert.equal(globalThis.EventSource.callCount, 2);

      assert.include(
        globalThis.EventSource.secondCall.args[0],
        "replica_id=r-fresh&replica_token=statement-fresh",
      );
    });

    // A dying stream schedules its own retry. Left running, it opens a SECOND stream on top of
    // this one a moment later, and both deliver every action and every frame.
    it("calls off a retry the dying stream had scheduled", async () => {
      const timers = sinon.useFakeTimers();

      try {
        stubHandshakeResponse({handshakeId: "abc-handshake-id"});
        sinon.stub(Logger, "debug");

        await Sse.connect();

        Sse.eventSource.onerror({type: "error"});

        await Sse.reconnect();

        const opened = globalThis.EventSource.callCount;

        await timers.runAllAsync();

        assert.equal(globalThis.EventSource.callCount, opened);
      } finally {
        timers.restore();
      }
    });

    // Two connects can be in flight at once, and the one that arrives second must not leave the
    // first's stream open with nothing referring to it.
    it("closes a stream another connect had already opened", async () => {
      stubHandshakeResponse({handshakeId: "abc-handshake-id"});
      sinon.stub(Logger, "debug");

      await Sse.connect();
      await Sse.connect();

      assert.isTrue(mockEventSource.close.calledOnce);
      assert.equal(globalThis.EventSource.callCount, 2);
    });

    // Made under the session as it was, and answering last it would put its stream in place of
    // this one.
    it("calls off a handshake still on its way", async () => {
      sinon.stub(Logger, "debug");

      let answerFirst;

      fetchStub.onFirstCall().returns(
        new Promise((resolve) => {
          answerFirst = resolve;
        }),
      );

      fetchStub.onSecondCall().resolves({
        ok: true,
        status: 200,
        json: async () => ({
          handshakeId: "second",
          heartbeatIntervalMs: 15_000,
          refreshedReceipts: serializedValue(Type.list()),
        }),
      });

      const first = Sse.connect();

      await Sse.reconnect();

      answerFirst({
        ok: true,
        status: 200,
        json: async () => ({
          handshakeId: "first",
          heartbeatIntervalMs: 15_000,
          refreshedReceipts: serializedValue(Type.list()),
        }),
      });

      await first;

      assert.equal(globalThis.EventSource.callCount, 1);
      assert.include(
        globalThis.EventSource.firstCall.args[0],
        "handshake_id=second",
      );
    });

    // A left page has no stream to replace, and one opened here would outlive the document.
    it("opens no stream on a page that has been left", async () => {
      stubHandshakeResponse({handshakeId: "abc-handshake-id"});

      Sse.suspend();

      await Sse.reconnect();

      sinon.assert.notCalled(fetchStub);
      sinon.assert.notCalled(globalThis.EventSource);
    });

    // A stream that is replaced on purpose has earned no delay, and counting it as a failure would
    // make the next real one back off further than it should.
    it("leaves the failure count alone", async () => {
      stubHandshakeResponse({handshakeId: "abc-handshake-id"});
      sinon.stub(Logger, "debug");

      await Sse.connect();
      await Sse.reconnect();

      assert.equal(Sse.reconnectAttempts, 0);
    });

    // Until the new stream opens there is none, and a page that says otherwise lets a test that
    // waits for the connection go on too early.
    //
    // On a fake clock: the opened stream sets the heartbeat watchdog and the stability timer, and a
    // failed assertion would leave them running into the tests after this one.
    it("says the page is not connected until the new stream opens", async () => {
      const timers = sinon.useFakeTimers();

      try {
        stubHandshakeResponse({handshakeId: "abc-handshake-id"});
        sinon.stub(Logger, "debug");

        await Sse.connect();
        Sse.eventSource.onopen({});

        assert.isTrue(GlobalRegistry.get("sseConnected?"));

        fetchStub.returns(new Promise(() => {}));

        const setting = sinon.spy(GlobalRegistry, "set");

        Sse.reconnect();

        sinon.assert.calledOnceWithExactly(setting, "sseConnected?", false);
      } finally {
        timers.restore();
      }
    });

    it("opens a stream when there is none to close", async () => {
      stubHandshakeResponse({handshakeId: "abc-handshake-id"});
      sinon.stub(Logger, "debug");

      await Sse.reconnect();

      assert.equal(globalThis.EventSource.callCount, 1);
    });
  });

  describe("a stream being replaced", () => {
    const chat = Type.bitstring("chat");

    let broadcastCount = 0;
    let clock;
    let scheduleStub;
    let streams;

    // The ids are unique, since the client remembers them for as long as the page lives.
    const deliver = (stream, fields) => {
      const envelope = Type.tuple([
        Type.atom("my_action"),
        Type.map(),
        Type.list([chat]),
      ]);

      stream.listeners.broadcast({
        data: JSON.stringify({
          chunks: [],
          data: serializedValue(envelope),
          id: `replaced-${++broadcastCount}`,
          owner: null,
          ...fields,
        }),
      });
    };

    // Holds the next handshake until the test answers it.
    const holdHandshake = () => {
      let answer;

      fetchStub.returns(new Promise((resolve) => (answer = resolve)));

      return (session = {}) => {
        answer({
          ok: true,
          status: 200,
          json: async () => ({
            handshakeId: "held",
            heartbeatIntervalMs: 15_000,
            refreshedReceipts: serializedValue(Type.list()),
            ...session,
          }),
        });

        return clock.tickAsync(0);
      };
    };

    const openedUrl = (index) => globalThis.EventSource.getCall(index).args[0];

    beforeEach(async () => {
      clock = sinon.useFakeTimers();

      sinon.stub(Logger, "debug");
      scheduleStub = sinon.stub(ActionScheduler, "schedulePushed");
      streams = stubDistinctStreams();
      initComponentRegistryEntry(chat);
      stubHandshakeResponse({actorKey: "i1"});

      Sse.start();
      await clock.tickAsync(0);
      openStream(streams[0]);
    });

    afterEach(() => {
      Sse.suspend();
      Sse.isSuspended = false;
    });

    it("stays open and delivers during the handshake", () => {
      holdHandshake();
      Sse.reconnect();

      deliver(streams[0]);

      sinon.assert.notCalled(streams[0].close);
      sinon.assert.calledOnce(scheduleStub);
    });

    it("delivers until the new stream opens", async () => {
      Sse.reconnect();
      await clock.tickAsync(0);

      deliver(streams[0]);

      assert.equal(streams.length, 2);
      sinon.assert.notCalled(streams[0].close);
      sinon.assert.calledOnce(scheduleStub);
    });

    it("runs a broadcast both streams deliver once", async () => {
      Sse.reconnect();
      await clock.tickAsync(0);
      openStream(streams[1]);

      deliver(streams[0], {id: "both-streams"});
      deliver(streams[1], {id: "both-streams"});

      sinon.assert.calledOnce(scheduleStub);
    });

    it("runs a broadcast once, however many came before its second copy", async () => {
      Sse.reconnect();
      await clock.tickAsync(0);
      openStream(streams[1]);

      deliver(streams[1], {id: "before-many"});

      for (let i = 0; i < Sse.MAX_REMEMBERED_BROADCASTS; i++) {
        deliver(streams[1]);
      }

      scheduleStub.resetHistory();
      deliver(streams[0], {id: "before-many"});

      sinon.assert.notCalled(scheduleStub);
    });

    it("isn't kept once it is closed", async () => {
      streams[0].close();

      Sse.reconnect();
      await clock.tickAsync(0);

      assert.notInclude(openedUrl(1), "replaces");
    });

    describe("a broadcast a user's subscription brought", () => {
      it("is held, then runs once the handshake names the same user", async () => {
        const answer = holdHandshake();
        Sse.reconnect();

        deliver(streams[0], {owner: "i1"});
        sinon.assert.notCalled(scheduleStub);

        await answer({actorKey: "i1"});
        sinon.assert.calledOnce(scheduleStub);
      });

      it("is dropped once the handshake names another user", async () => {
        const answer = holdHandshake();
        Sse.reconnect();

        deliver(streams[0], {owner: "i1"});
        await answer({actorKey: "i2"});

        sinon.assert.notCalled(scheduleStub);
      });

      it("is dropped once the handshake names nobody", async () => {
        const answer = holdHandshake();
        Sse.reconnect();

        deliver(streams[0], {owner: "i1"});
        await answer({actorKey: null});

        sinon.assert.notCalled(scheduleStub);
      });

      it("runs even when its stream closed first", async () => {
        const answer = holdHandshake();
        Sse.reconnect();

        deliver(streams[0], {owner: "i1"});
        streams[0].onerror({type: "error"});
        await answer({actorKey: "i1"});

        sinon.assert.calledOnce(scheduleStub);
      });

      it("runs when it was held for as long as the limit", async () => {
        const answer = holdHandshake();
        Sse.reconnect();

        deliver(streams[0], {owner: "i1"});
        await clock.tickAsync(Sse.HELD_BROADCAST_MAX_MS);
        await answer({actorKey: "i1"});

        sinon.assert.calledOnce(scheduleStub);
      });

      it("is dropped when it was held for longer than the limit", async () => {
        const answer = holdHandshake();
        Sse.reconnect();

        deliver(streams[0], {owner: "i1"});
        await clock.tickAsync(Sse.HELD_BROADCAST_MAX_MS + 1);
        await answer({actorKey: "i1"});

        sinon.assert.notCalled(scheduleStub);
      });

      it("is dropped when the user logged out and in again meanwhile", async () => {
        const answer = holdHandshake();
        Sse.reconnect();

        deliver(streams[0], {owner: "i1"});
        Sse.noteIdentity({actorKey: null, identityTag: "2.nobody"});
        Sse.noteIdentity({actorKey: "i1", identityTag: "3.i1"});
        await answer({actorKey: "i1", identityTag: "3.i1"});

        sinon.assert.notCalled(scheduleStub);
      });

      it("is dropped when the tab only hears of the new login, not of the logout", async () => {
        Sse.noteIdentity({actorKey: "i1", identityTag: "1.i1"});

        const answer = holdHandshake();
        Sse.reconnect();

        deliver(streams[0], {owner: "i1"});
        await answer({actorKey: "i1", identityTag: "3.i1"});

        sinon.assert.notCalled(scheduleStub);
      });

      it("runs when the tab hears of the login while it is held", async () => {
        const answer = holdHandshake();
        Sse.noteIdentity({actorKey: null, identityTag: "1.nobody"});
        Sse.reconnect();

        deliver(streams[0], {owner: "i1"});
        Sse.noteIdentity({actorKey: "i1", identityTag: "2.i1"});
        sinon.assert.notCalled(scheduleStub);

        await answer({actorKey: "i1", identityTag: "2.i1"});
        sinon.assert.calledOnce(scheduleStub);
      });

      it("runs when a server that names no tag names the same user", async () => {
        Sse.noteIdentity({actorKey: "i1", identityTag: "1.i1"});

        const answer = holdHandshake();
        Sse.reconnect();

        deliver(streams[0], {owner: "i1"});
        await answer({actorKey: "i1"});

        sinon.assert.calledOnce(scheduleStub);
      });

      it("is dropped when the page is left", async () => {
        holdHandshake();
        Sse.reconnect();
        deliver(streams[0], {owner: "i1"});

        Sse.suspend();
        stubHandshakeResponse({actorKey: "i1"});
        Sse.resume();
        await clock.tickAsync(0);

        assert.equal(streams.length, 2);
        sinon.assert.notCalled(scheduleStub);
      });

      it("isn't run for a user the tab left after the handshake", async () => {
        Sse.reconnect();
        await clock.tickAsync(0);
        Sse.noteIdentity({actorKey: "i2", identityTag: "2.i2"});

        deliver(streams[0], {owner: "i1"});
        sinon.assert.notCalled(scheduleStub);

        deliver(streams[0], {owner: "i2"});
        sinon.assert.calledOnce(scheduleStub);
      });

      it("stays held when the data layer refuses the handshake", async () => {
        setDataLayer();
        const takeHandshake = sinon.stub(DataLayer, "takeHandshake");
        takeHandshake.returns(false);

        Sse.reconnect();
        deliver(streams[0], {owner: "i1"});
        await clock.tickAsync(0);

        sinon.assert.notCalled(scheduleStub);

        takeHandshake.returns(true);
        Sse.reconnect();
        await clock.tickAsync(0);

        sinon.assert.calledOnce(scheduleStub);
      });

      it("is dropped when the page changed while it was held", async () => {
        const answer = holdHandshake();
        Sse.reconnect();

        deliver(streams[0], {owner: "i1"});
        sinon.stub(PageEpochs, "componentsEpoch").value(-1);
        await answer({actorKey: "i1"});

        sinon.assert.notCalled(scheduleStub);
      });

      it("doesn't fail the handshake or stop the others when it throws", async () => {
        const queued = [];
        sinon.stub(globalThis, "queueMicrotask").callsFake((callback) => {
          queued.push(callback);
        });

        scheduleStub.onFirstCall().throws(new Error("my error"));

        const answer = holdHandshake();
        Sse.reconnect();

        deliver(streams[0], {owner: "i1"});
        deliver(streams[0], {owner: "i1"});
        await answer({actorKey: "i1"});

        assert.equal(streams.length, 2);
        assert.isNull(Sse.reconnectTimer);

        assert.equal(queued.length, 2);
        assert.throws(queued[0], "my error");

        queued[1]();
        sinon.assert.calledTwice(scheduleStub);
      });

      it("is held again once the new stream is lost", async () => {
        Sse.reconnect();
        await clock.tickAsync(0);
        streams[1].onerror({type: "error"});

        deliver(streams[0], {owner: "i1"});
        sinon.assert.notCalled(scheduleStub);

        await clock.tickAsync(Sse.BASE_RECONNECT_DELAY * 2);
        sinon.assert.calledOnce(scheduleStub);
      });

      it("is compared with the user directly after the handshake", async () => {
        Sse.reconnect();
        await clock.tickAsync(0);

        deliver(streams[0], {owner: "i2"});
        sinon.assert.notCalled(scheduleStub);

        deliver(streams[0], {owner: "i1"});
        sinon.assert.calledOnce(scheduleStub);
      });

      it("is held again once the stream is replaced again", async () => {
        Sse.reconnect();
        await clock.tickAsync(0);

        const answer = holdHandshake();
        Sse.reconnect();

        deliver(streams[0], {owner: "i1"});
        sinon.assert.notCalled(scheduleStub);

        await answer({actorKey: "i1"});
        sinon.assert.calledOnce(scheduleStub);
      });
    });

    it("drops a broadcast with no id or no owner", async () => {
      Sse.reconnect();
      await clock.tickAsync(0);

      deliver(streams[0], {id: null});
      deliver(streams[0], {id: undefined});
      deliver(streams[0], {owner: undefined});

      sinon.assert.notCalled(scheduleStub);
    });

    it("goes on delivering actions, and receipts added and dropped", async () => {
      Sse.reconnect();
      await clock.tickAsync(0);

      const action = Type.actionStruct({
        name: Type.atom("my_action"),
        target: chat,
      });

      const {listeners} = streams[0];

      listeners.action({
        data: JSON.stringify({action: serializedValue(action), chunks: []}),
      });

      sinon.assert.calledOnceWithExactly(scheduleStub, action, []);

      listeners.add_sub_receipts({
        data: serializedText(Type.list([receiptA, receiptB])),
      });

      listeners.drop_sub_receipts({
        data: serializedText(Type.list([bindingB])),
      });

      assert.deepStrictEqual(
        [...SubscriptionReceiptRegistry.entries],
        [[encodedBindingA, receiptA]],
      );
    });

    it("doesn't replace a receipt there is with one it adds", async () => {
      Sse.reconnect();
      await clock.tickAsync(0);

      SubscriptionReceiptRegistry.merge(Type.list([receiptA]), Type.list());
      const claim = SubscriptionReceiptRegistry.claim();

      const staleReceiptA = receipt(Type.atom("room_a"), "page", "stale-a");

      streams[0].listeners.add_sub_receipts({
        data: serializedText(Type.list([staleReceiptA, receiptB])),
      });

      const expected = [
        [encodedBindingA, receiptA],
        [Type.encodeMapKey(bindingB), receiptB],
      ];

      assert.deepStrictEqual(
        [...SubscriptionReceiptRegistry.entries],
        expected,
      );

      assert.deepStrictEqual([...claim], expected);
    });

    it("ignores the receipts it refreshes", async () => {
      Sse.reconnect();
      await clock.tickAsync(0);

      streams[1].listeners.add_sub_receipts({
        data: serializedText(Type.list([receiptA])),
      });

      const staleReceiptA = receipt(Type.atom("room_a"), "page", "stale-a");

      streams[0].listeners.refresh_sub_receipts({
        data: serializedText(Type.list([staleReceiptA])),
      });

      assert.deepStrictEqual(
        [...SubscriptionReceiptRegistry.entries],
        [[encodedBindingA, receiptA]],
      );
    });

    it("ignores its sync, heartbeat and live reload events", async () => {
      const streamBeat = sinon.stub();
      const syncListener = sinon.stub();

      setDataLayer();

      // The stream greets with no page, so it needs no sync settings: a test file before this one can
      // leave the runtime on a page it mounted.
      sinon.stub(MountedPage, "module").returns(null);

      sinon.stub(DataLayer, "streamBeat").callsFake(streamBeat);

      sinon.stub(DataLayer, "listenToStream").callsFake((source) => {
        source.addEventListener("sync_deltas", syncListener);
      });

      const liveReload = [
        sinon.stub(LiveReload, "showErrorOverlay"),
        sinon.stub(LiveReload, "hideErrorOverlay"),
        sinon.stub(LiveReload, "swapStylesheets"),
        sinon.stub(LiveReload, "handleReload"),
        sinon.stub(DatabaseNotice, "mount"),
      ];

      await Sse.reconnect();
      const {listeners} = streams[1];
      const kinds = [
        "compilation_error",
        "compiled",
        "css_changed",
        "database_mismatch",
        "heartbeat",
        "reload",
        "sync_deltas",
      ];

      const deliverAll = () =>
        kinds.forEach((kind) => listeners[kind]({data: "[]"}));

      deliverAll();
      [...liveReload, streamBeat, syncListener].forEach((stub) => {
        sinon.assert.called(stub);
        stub.resetHistory();
      });

      holdHandshake();
      Sse.reconnect();
      deliverAll();

      [...liveReload, streamBeat, syncListener].forEach((stub) =>
        sinon.assert.notCalled(stub),
      );
    });

    it("is closed when it fails, with no retry scheduled", async () => {
      Sse.reconnect();
      await clock.tickAsync(0);

      streams[0].onerror({type: "error"});

      sinon.assert.calledOnce(streams[0].close);
      sinon.assert.notCalled(streams[1].close);
      assert.isNull(Sse.reconnectTimer);
      assert.equal(Sse.reconnectAttempts, 0);
    });

    it("is closed a moment after the new stream opened", async () => {
      Sse.reconnect();
      await clock.tickAsync(0);
      openStream(streams[1]);

      await clock.tickAsync(Sse.RETIRED_GRACE_MS - 1);
      sinon.assert.notCalled(streams[0].close);

      await clock.tickAsync(1);
      sinon.assert.calledOnce(streams[0].close);
      sinon.assert.notCalled(streams[1].close);
    });

    it("is closed after a while when no new stream opens", async () => {
      holdHandshake();
      Sse.reconnect();

      await clock.tickAsync(Sse.RETIRED_MAX_MS - 1);
      sinon.assert.notCalled(streams[0].close);

      await clock.tickAsync(1);
      sinon.assert.calledOnce(streams[0].close);
    });

    it("is closed when the page is left", async () => {
      Sse.reconnect();
      await clock.tickAsync(0);
      Sse.reconnect();

      Sse.suspend();

      sinon.assert.calledOnce(streams[0].close);
      sinon.assert.calledOnce(streams[1].close);
    });

    it("is named in the new stream's URL", async () => {
      Sse.reconnect();
      await clock.tickAsync(0);

      assert.notInclude(openedUrl(0), "replaces");
      assert.include(openedUrl(1), "&replaces=1");
    });

    it("is not named once it has closed", async () => {
      const answer = holdHandshake();
      Sse.reconnect();

      streams[0].onerror({type: "error"});
      await answer();

      assert.notInclude(openedUrl(1), "replaces");
    });

    describe("while still connecting", () => {
      beforeEach(async () => {
        Sse.reconnect();
        await clock.tickAsync(0);

        Sse.reconnect();
        await clock.tickAsync(0);
      });

      it("holds back the new stream until it opens", async () => {
        assert.equal(streams.length, 2);

        openStream(streams[1]);
        await clock.tickAsync(0);

        assert.equal(streams.length, 3);
        assert.include(openedUrl(2), "&replaces=1");
        sinon.assert.notCalled(streams[1].close);

        // The page is connected once the current stream opens, not a retired one.
        assert.isFalse(globalThis.Hologram["sseConnected?"]);
      });

      it("holds back the new stream until it fails", async () => {
        streams[1].onerror({type: "error"});
        await clock.tickAsync(0);

        assert.equal(streams.length, 3);
        sinon.assert.calledOnce(streams[1].close);
      });

      it("is closed once the wait for it is over", async () => {
        await clock.tickAsync(Sse.RETIRED_CONNECT_WAIT_MS - 1);
        assert.equal(streams.length, 2);
        sinon.assert.notCalled(streams[1].close);

        await clock.tickAsync(1);
        assert.equal(streams.length, 3);
        sinon.assert.calledOnce(streams[1].close);
        sinon.assert.notCalled(streams[0].close);
      });

      it("lets only the latest reconnect open a stream", async () => {
        Sse.reconnect();
        await clock.tickAsync(0);

        openStream(streams[1]);
        await clock.tickAsync(0);

        assert.equal(streams.length, 3);
      });

      it("shakes hands again when a batch refused meanwhile needs a new pair", async () => {
        setDataLayer();

        // The stream greets with no page, so it needs no sync settings: a test file before this one can
        // leave the runtime on a page it mounted.
        sinon.stub(MountedPage, "module").returns(null);

        sinon.stub(DataLayer, "awaitsFreshPair").returns(true);
        const handshakes = fetchStub.callCount;

        openStream(streams[1]);
        await clock.tickAsync(0);

        // At once, with no backoff: nothing failed.
        assert.equal(fetchStub.callCount, handshakes + 1);
        assert.equal(streams.length, 3);
        assert.isNull(Sse.reconnectTimer);
        assert.equal(Sse.reconnectAttempts, 0);
      });

      it("opens no stream once the page is left", async () => {
        Sse.suspend();
        await clock.tickAsync(Sse.RETIRED_CONNECT_WAIT_MS);

        assert.equal(streams.length, 2);
      });
    });

    describe("with closeFirst", () => {
      it("is closed at once", async () => {
        const answer = holdHandshake();
        Sse.reconnect({closeFirst: true});

        sinon.assert.calledOnce(streams[0].close);

        await answer();
        assert.notInclude(openedUrl(1), "replaces");
      });

      it("is closed along with those kept before it", async () => {
        Sse.reconnect();
        await clock.tickAsync(0);

        Sse.reconnect({closeFirst: true});

        sinon.assert.calledOnce(streams[0].close);
        sinon.assert.calledOnce(streams[1].close);
      });
    });
  });

  describe("reattach()", () => {
    let clock;

    // What the promise has answered so far, without waiting for it.
    const watch = (promise) => {
      const state = {isSettled: false, opened: undefined};

      promise.then((opened) => {
        state.isSettled = true;
        state.opened = opened;
      });

      return state;
    };

    let streams;

    beforeEach(async () => {
      clock = sinon.useFakeTimers();

      sinon.stub(Logger, "debug");
      sinon.stub(Math, "random").returns(0.5);

      streams = stubDistinctStreams();

      stubHandshakeResponse();

      Sse.start();
      await clock.tickAsync(0);
      openStream(streams[0]);
    });

    // Settles any waiter a failed assertion left, so none answers into the next test.
    afterEach(() => {
      Sse.suspend();
      clock.restore();
    });

    it("opens a new stream", async () => {
      Sse.reattach();
      await clock.tickAsync(0);

      assert.equal(streams.length, 2);
    });

    it("answers true once the new stream opens", async () => {
      const reattaching = watch(Sse.reattach());
      await clock.tickAsync(0);

      assert.isFalse(reattaching.isSettled);

      openStream(streams[1]);
      await clock.tickAsync(0);

      assert.isTrue(reattaching.opened);
    });

    // The data layer reconnects as it follows the identity, and the stream that counts is the one
    // that replaced the reattach's.
    it("waits for the stream of a connect that replaced its own handshake", async () => {
      let answerFirst;

      fetchStub.onSecondCall().returns(
        new Promise((resolve) => {
          answerFirst = resolve;
        }),
      );

      const reattaching = watch(Sse.reattach());

      Sse.reconnect();
      await clock.tickAsync(0);

      answerFirst(await fetchStub.firstCall.returnValue);
      await clock.tickAsync(0);

      assert.isFalse(reattaching.isSettled);
      assert.equal(streams.length, 2);

      openStream(streams[1]);
      await clock.tickAsync(0);

      assert.isTrue(reattaching.opened);
    });

    it("waits for the stream of a connect that replaced its own stream", async () => {
      const reattaching = watch(Sse.reattach());
      await clock.tickAsync(0);

      Sse.reconnect();
      await clock.tickAsync(0);

      openStream(streams[1]);
      await clock.tickAsync(0);

      assert.isFalse(reattaching.isSettled);

      openStream(streams[2]);
      await clock.tickAsync(0);

      assert.isTrue(reattaching.opened);
    });

    // The server was busy, say: the retry's stream is the one that counts.
    it("waits for the stream of the retry after a refused handshake", async () => {
      fetchStub.onSecondCall().resolves({ok: false, status: 503});

      const reattaching = watch(Sse.reattach());
      await clock.tickAsync(0);

      assert.isFalse(reattaching.isSettled);
      assert.equal(streams.length, 1);

      await clock.tickAsync(Sse.computeReconnectDelay(1));

      assert.isFalse(reattaching.isSettled);
      assert.equal(streams.length, 2);

      openStream(streams[1]);
      await clock.tickAsync(0);

      assert.isTrue(reattaching.opened);
    });

    it("waits for the stream of the retry after a handshake that throws", async () => {
      fetchStub.onSecondCall().rejects(new Error("network down"));

      const reattaching = watch(Sse.reattach());
      await clock.tickAsync(0);

      assert.isFalse(reattaching.isSettled);

      await clock.tickAsync(Sse.computeReconnectDelay(1));

      openStream(streams[1]);
      await clock.tickAsync(0);

      assert.isTrue(reattaching.opened);
    });

    it("waits for the stream of the retry after one that died before it opened", async () => {
      const reattaching = watch(Sse.reattach());
      await clock.tickAsync(0);

      streams[1].onerror({type: "error"});
      await clock.tickAsync(0);

      assert.isFalse(reattaching.isSettled);

      await clock.tickAsync(Sse.computeReconnectDelay(1));

      openStream(streams[2]);
      await clock.tickAsync(0);

      assert.isTrue(reattaching.opened);
    });

    it("answers false once the deadline passes with every retry refused", async () => {
      stubHandshakeResponse({ok: false, status: 503});

      const reattaching = watch(Sse.reattach());

      await clock.tickAsync(Config.reattachTimeoutMs - 1);
      assert.isFalse(reattaching.isSettled);

      await clock.tickAsync(1);
      assert.isFalse(reattaching.opened);
    });

    // A cookie behind the identity the tab follows: the follow opens a stream later, once the
    // server says who the tab is.
    it("answers false when the data layer's handshake opens nothing", async () => {
      setDataLayer();

      sinon.stub(DataLayer, "takeHandshake").returns(false);

      const opened = await Sse.reattach();

      assert.isFalse(opened);
      assert.equal(streams.length, 1);
    });

    it("answers false when the page is left before the stream opens", async () => {
      const reattaching = watch(Sse.reattach());
      await clock.tickAsync(0);

      Sse.suspend();
      await clock.tickAsync(0);

      assert.isFalse(reattaching.opened);
    });

    it("answers false at once on a page that has been left", async () => {
      Sse.suspend();

      const opened = await Sse.reattach();

      assert.isFalse(opened);
      assert.equal(fetchStub.callCount, 1);
    });

    it("answers false at once, opening nothing, before the page asked for the stream", async () => {
      Sse.suspend();
      Sse.isSuspended = false;
      Sse.isStarted = false;

      const opened = await Sse.reattach();

      assert.isFalse(opened);
      assert.equal(fetchStub.callCount, 1);
    });

    it("answers false once the deadline passes with the handshake unanswered", async () => {
      fetchStub.returns(new Promise(() => {}));

      const reattaching = watch(Sse.reattach());

      await clock.tickAsync(Config.reattachTimeoutMs - 1);
      assert.isFalse(reattaching.isSettled);

      await clock.tickAsync(1);
      assert.isFalse(reattaching.opened);
    });

    it("answers false once the deadline passes with the stream still connecting", async () => {
      const reattaching = watch(Sse.reattach());

      await clock.tickAsync(Config.reattachTimeoutMs);

      assert.isFalse(reattaching.opened);
      assert.equal(streams.length, 2);
      sinon.assert.notCalled(streams[1].close);
    });

    it("keeps its answer when the stream opens after the deadline", async () => {
      const reattaching = watch(Sse.reattach());

      await clock.tickAsync(Config.reattachTimeoutMs);
      openStream(streams[1]);
      await clock.tickAsync(0);

      assert.isFalse(reattaching.opened);
    });

    it("answers every caller waiting when the stream opens", async () => {
      const first = watch(Sse.reattach());
      const second = watch(Sse.reattach());
      await clock.tickAsync(0);

      openStream(streams.at(-1));
      await clock.tickAsync(0);

      assert.isTrue(first.opened);
      assert.isTrue(second.opened);
    });
  });

  describe("computeReconnectDelay()", () => {
    beforeEach(() => {
      sinon.stub(Math, "random").returns(0.5);
    });

    it("returns BASE_RECONNECT_DELAY on the first attempt", () => {
      assert.strictEqual(
        Sse.computeReconnectDelay(1),
        Sse.BASE_RECONNECT_DELAY,
      );
    });

    it("doubles on each subsequent attempt", () => {
      assert.strictEqual(Sse.computeReconnectDelay(2), 500);
      assert.strictEqual(Sse.computeReconnectDelay(3), 1000);
      assert.strictEqual(Sse.computeReconnectDelay(4), 2000);
      assert.strictEqual(Sse.computeReconnectDelay(5), 4000);
    });

    it("caps at MAX_RECONNECT_DELAY", () => {
      assert.strictEqual(
        Sse.computeReconnectDelay(100),
        Sse.MAX_RECONNECT_DELAY,
      );
    });

    it("applies negative jitter when Math.random returns 0", () => {
      Math.random.returns(0);

      assert.strictEqual(
        Sse.computeReconnectDelay(1),
        Sse.BASE_RECONNECT_DELAY * (1 - Sse.RECONNECT_JITTER),
      );
    });

    it("applies positive jitter when Math.random returns 1", () => {
      Math.random.returns(1);

      assert.strictEqual(
        Sse.computeReconnectDelay(1),
        Sse.BASE_RECONNECT_DELAY * (1 + Sse.RECONNECT_JITTER),
      );
    });
  });

  describe("connect()", () => {
    let setTimeoutSpy;

    // Removed here rather than at the end of the test that sets it: a failed assertion would skip
    // that line and leave the greeting in place for every test after it, which reads as a second
    // failure somewhere unrelated.
    afterEach(() => {
      delete globalThis.Hologram.sync;
    });

    beforeEach(() => {
      sinon.stub(Math, "random").returns(0.5);

      // Logger.debug schedules its write via setTimeout; stub it out so the
      // setTimeoutSpy below only captures the reconnect timer.
      sinon.stub(Logger, "debug");
      setTimeoutSpy = sinon.stub(globalThis, "setTimeout");
    });

    describe("an identity the handshake brought", () => {
      const minted = {id: "replica-minted", token: "token-minted"};

      let flush, greetedWith;

      beforeEach(() => {
        greetedWith = null;
        flush = sinon.stub(Batches, "flush").resolves();

        setDataLayer();

        sinon.stub(Hologram.dataLayer, "buildStreamGreeting").callsFake(() => {
          greetedWith = Replica.id;

          return {};
        });

        sinon.stub(Hologram.dataLayer, "listenToStream");

        Replica.offer({id: "replica-page", token: "token-page"});
      });

      it("is taken before the stream is greeted", async () => {
        Replica.requestOwn();
        stubHandshakeResponse({replica: minted});

        await Sse.connect();

        assert.equal(greetedWith, "replica-minted");
        assert.isFalse(Replica.awaitingOwn);
      });

      // A proxy can block the stream while writes still get through, so it can't wait for onopen.
      it("wakes the sender before the stream has opened", async () => {
        Replica.requestOwn();
        stubHandshakeResponse({replica: minted});

        await Sse.connect();

        sinon.assert.calledOnce(flush);
      });

      // Every handshake brings a pair minted for the session. The tab waits no longer by the time
      // the answer to the pair it showed is read, so that one is passed over.
      it("is the session's, taken before the stream is greeted, with one wake of the sender", async () => {
        Replica.requestOwn();

        stubHandshakeResponse({
          replica: minted,
          sessionReplica: {id: "replica-session", token: "token-session"},
        });

        await Sse.connect();

        assert.equal(greetedWith, "replica-session");
        assert.equal(Replica.id, "replica-session");
        assert.isFalse(Replica.awaitingOwn);
        sinon.assert.calledOnce(globalThis.EventSource);
        sinon.assert.calledOnce(flush);
      });

      // The pair shown can be from a session that has ended.
      it("is the session's when the server refuses the pair shown", async () => {
        Replica.requestOwn();

        stubHandshakeResponse({
          replicaRefused: true,
          sessionReplica: {id: "replica-session", token: "token-session"},
        });

        await Sse.connect();

        assert.equal(greetedWith, "replica-session");
        assert.isFalse(Replica.withoutIdentity());
        sinon.assert.calledOnce(globalThis.EventSource);
        sinon.assert.calledOnce(flush);
      });

      it("is passed over by a tab that is not waiting for one", async () => {
        stubHandshakeResponse({replica: minted});

        await Sse.connect();

        assert.equal(greetedWith, "replica-page");
        sinon.assert.notCalled(flush);
      });

      it("is not taken by a connect the page has left", async () => {
        Replica.requestOwn();
        stubHandshakeResponse({replica: minted});

        const connecting = Sse.connect();

        Sse.suspend();
        await connecting;

        assert.equal(Replica.id, "replica-page");
        assert.isTrue(Replica.awaitingOwn);
      });

      // The server won't mint for this tab's owner, and asking again would get the same answer.
      it("opens the stream and stops asking when the server refuses", async () => {
        Replica.requestOwn();
        stubHandshakeResponse({replicaRefused: true});

        await Sse.connect();

        sinon.assert.calledOnce(globalThis.EventSource);
        assert.isFalse(Replica.awaitingOwn);
        assert.isTrue(Replica.mintRefused);
        assert.equal(Replica.id, "replica-page");
        sinon.assert.notCalled(flush);
      });

      // The stored pair can be from a session that has ended, while the page's own is still good.
      it("asks again with the page's pair when the stored one is refused", async () => {
        const timers = sinon.useFakeTimers({
          toFake: ["setTimeout", "clearTimeout"],
        });

        Replica.adopt({id: "replica-stored", token: "token-stored"});
        Replica.requestOwn();
        stubHandshakeResponse({replicaRefused: true});

        await Sse.connect();

        sinon.assert.notCalled(globalThis.EventSource);
        assert.equal(Replica.id, "replica-page");
        assert.isTrue(Replica.awaitingOwn);

        stubHandshakeResponse({replica: minted});

        timers.tick(Sse.MAX_RECONNECT_DELAY * 2);
        await new Promise((resolve) => setImmediate(resolve));

        assert.equal(Replica.id, "replica-minted");
      });

      it("still asks with the page's pair after two overlapping refusals", async () => {
        const timers = sinon.useFakeTimers({
          toFake: ["setTimeout", "clearTimeout"],
        });

        Replica.adopt({id: "replica-stored", token: "token-stored"});
        Replica.requestOwn();
        stubHandshakeResponse({replicaRefused: true});

        await Promise.all([Sse.connect(), Sse.connect()]);

        assert.equal(Replica.id, "replica-page");
        assert.isTrue(Replica.awaitingOwn);
        assert.isFalse(Replica.mintRefused);

        stubHandshakeResponse({replica: minted});

        timers.tick(Sse.MAX_RECONNECT_DELAY * 2);
        await new Promise((resolve) => setImmediate(resolve));

        assert.equal(Replica.id, "replica-minted");
      });

      it("leaves no retry running after overlapping refusals and a suspend", async () => {
        const timers = sinon.useFakeTimers({
          toFake: ["setTimeout", "clearTimeout"],
        });

        Replica.adopt({id: "replica-stored", token: "token-stored"});
        Replica.requestOwn();
        stubHandshakeResponse({replicaRefused: true});

        await Promise.all([Sse.connect(), Sse.connect()]);

        Sse.suspend();

        timers.tick(Sse.MAX_RECONNECT_DELAY * 2);
        await new Promise((resolve) => setImmediate(resolve));

        sinon.assert.calledTwice(fetchStub);
        sinon.assert.notCalled(globalThis.EventSource);
      });

      it("takes an identity a later handshake brings after a refusal", async () => {
        Replica.requestOwn();
        stubHandshakeResponse({replicaRefused: true});

        await Sse.connect();

        const refusedPayload = Sse.buildHandshakePayload();

        assert.isTrue(Replica.mintRefused);
        assert.include(
          Serializer.serialize(refusedPayload, "server"),
          "areplica_id",
        );

        stubHandshakeResponse({replica: minted});

        await Sse.connect();

        assert.equal(Replica.id, "replica-minted");
        assert.isFalse(Replica.mintRefused);
        sinon.assert.calledOnce(flush);
      });

      it("asks again when the answer brought no identity", async () => {
        const timers = sinon.useFakeTimers({
          toFake: ["setTimeout", "clearTimeout"],
        });

        Replica.requestOwn();
        stubHandshakeResponse();

        await Sse.connect();

        sinon.assert.notCalled(globalThis.EventSource);
        assert.isTrue(Replica.awaitingOwn);

        stubHandshakeResponse({replica: minted});

        timers.tick(Sse.MAX_RECONNECT_DELAY * 2);
        await new Promise((resolve) => setImmediate(resolve));

        assert.equal(Replica.id, "replica-minted");
        sinon.assert.calledOnce(globalThis.EventSource);
      });

      // The server matches on these exact encoded values, so the client's spelling is pinned here.
      it("spells the request the way the server reads it", () => {
        Replica.requestOwn();

        const serialized = Serializer.serialize(
          Sse.buildHandshakePayload(),
          "server",
        );

        assert.include(serialized, '"areplica_id"');
        assert.include(serialized, '"areplica_token"');
      });

      // Only this tab's memory holds a write waiting for the identity, so a reload ahead of the
      // send would lose it.
      it("lets the sender finish before a reload for expired receipts", async () => {
        let finishSending;

        flush.returns(
          new Promise((resolve) => {
            finishSending = resolve;
          }),
        );

        SubscriptionReceiptRegistry.entries.set("key-a", receiptA);
        Replica.requestOwn();
        stubHandshakeResponse({replica: minted});

        const connecting = Sse.connect();

        await new Promise((resolve) => setImmediate(resolve));

        sinon.assert.calledOnce(flush);
        sinon.assert.notCalled(globalThis.window.location.reload);

        finishSending();
        await connecting;

        sinon.assert.calledOnce(globalThis.window.location.reload);
      });

      describe("a write still unsent when the receipts have expired", () => {
        let holdsUnsentWrites, timers;

        beforeEach(() => {
          timers = sinon.useFakeTimers({
            toFake: ["setTimeout", "clearTimeout"],
          });

          holdsUnsentWrites = sinon
            .stub(Hologram.dataLayer, "holdsUnsentWrites")
            .returns(true);

          SubscriptionReceiptRegistry.entries.set("key-a", receiptA);
          stubHandshakeResponse();
        });

        it("puts off the reload and tries the handshake again", async () => {
          await Sse.connect();

          sinon.assert.notCalled(globalThis.window.location.reload);
          sinon.assert.notCalled(globalThis.EventSource);

          timers.tick(Sse.MAX_RECONNECT_DELAY * 2);
          await new Promise((resolve) => setImmediate(resolve));

          sinon.assert.calledTwice(fetchStub);
        });

        it("reloads once the write has gone", async () => {
          await Sse.connect();

          holdsUnsentWrites.returns(false);

          await Sse.connect();

          sinon.assert.calledOnce(globalThis.window.location.reload);
        });

        it("gives up on a later handshake that never answers", async () => {
          const settle = () => new Promise((resolve) => setImmediate(resolve));

          await Sse.connect();

          holdsUnsentWrites.returns(false);

          fetchStub.onSecondCall().callsFake(
            (_path, {signal}) =>
              new Promise((_resolve, reject) => {
                signal.addEventListener("abort", () =>
                  reject(new DOMException("aborted", "AbortError")),
                );
              }),
          );

          timers.tick(Sse.MAX_RECONNECT_DELAY);
          await settle();

          sinon.assert.calledTwice(fetchStub);

          timers.tick(Config.writeTimeoutMs);
          await settle();

          timers.tick(Sse.MAX_RECONNECT_DELAY);
          await settle();

          sinon.assert.calledThrice(fetchStub);
          sinon.assert.calledOnce(globalThis.window.location.reload);
        });

        it("sets a deadline on the first handshake that could put it off", () => {
          fetchStub.returns(new Promise(() => {}));

          Sse.connect();

          const {signal} = fetchStub.firstCall.args[1];

          timers.tick(Config.writeTimeoutMs);

          assert.isTrue(signal.aborted);
        });

        // Leaving the page starts the count again, while the write is still here.
        it("sets a deadline on the handshake after the page comes back", async () => {
          await Sse.connect();

          Sse.isStarted = true;
          Sse.suspend();

          fetchStub.returns(new Promise(() => {}));

          Sse.resume();

          const {signal} = fetchStub.secondCall.args[1];

          timers.tick(Config.writeTimeoutMs);

          assert.isTrue(signal.aborted);
        });

        // A write the server keeps refusing never leaves the queue.
        it("reloads anyway once the limit is reached", async () => {
          for (let i = 0; i < Sse.MAX_RELOAD_DEFERRALS; i++) {
            await Sse.connect();
          }

          sinon.assert.notCalled(globalThis.window.location.reload);

          await Sse.connect();

          sinon.assert.calledOnce(globalThis.window.location.reload);
        });

        // A big batch can take longer to upload than the limit lasts.
        it("waits past the limit for a send that is out", async () => {
          const isSending = sinon
            .stub(Hologram.dataLayer, "isSending")
            .returns(true);

          for (let i = 0; i <= Sse.MAX_RELOAD_DEFERRALS; i++) {
            await Sse.connect();
          }

          sinon.assert.notCalled(globalThis.window.location.reload);

          isSending.returns(false);

          await Sse.connect();

          sinon.assert.calledOnce(globalThis.window.location.reload);
        });

        it("starts the count again after a handshake with live receipts", async () => {
          await Sse.connect();

          stubHandshakeResponse({
            refreshedReceipts: Type.list([
              Type.tuple([
                Type.bitstring("key-a"),
                Type.integer(1),
                Type.bitstring("token-a"),
              ]),
            ]),
          });

          await Sse.connect();

          assert.equal(Sse.reloadDeferrals, 0);
        });

        // Leaving the page resets the backoff too, so a count kept across it would spend what's
        // left of the limit in moments and reload ahead of the sender's next try.
        it("starts the count again when the page is left", async () => {
          await Sse.connect();

          assert.equal(Sse.reloadDeferrals, 1);

          Sse.suspend();

          assert.equal(Sse.reloadDeferrals, 0);
        });

        it("still decides when the sender failed", async () => {
          flush.rejects(new Error("refused"));
          Replica.requestOwn();
          stubHandshakeResponse({replica: minted});

          await Sse.connect();

          assert.equal(Sse.reloadDeferrals, 1);
        });
      });

      it("does not reload a page left while the sender was finishing", async () => {
        let finishSending;

        flush.returns(
          new Promise((resolve) => {
            finishSending = resolve;
          }),
        );

        SubscriptionReceiptRegistry.entries.set("key-a", receiptA);
        Replica.requestOwn();
        stubHandshakeResponse({replica: minted});

        const connecting = Sse.connect();

        await new Promise((resolve) => setImmediate(resolve));

        Sse.suspend();
        finishSending();
        await connecting;

        sinon.assert.notCalled(globalThis.window.location.reload);
      });

      it("gives up on a handshake that never answers and asks again", async () => {
        const timers = sinon.useFakeTimers({
          toFake: ["setTimeout", "clearTimeout"],
        });

        Replica.requestOwn();
        stubHandshakeResponse({replica: minted});

        fetchStub.onFirstCall().callsFake(
          (_path, {signal}) =>
            new Promise((_resolve, reject) => {
              signal.addEventListener("abort", () =>
                reject(new DOMException("aborted", "AbortError")),
              );
            }),
        );

        const connecting = Sse.connect();

        timers.tick(Config.writeTimeoutMs);
        await connecting;

        assert.isTrue(Replica.awaitingOwn);

        timers.tick(Sse.MAX_RECONNECT_DELAY * 2);
        await new Promise((resolve) => setImmediate(resolve));

        sinon.assert.calledTwice(fetchStub);
        assert.equal(Replica.id, "replica-minted");
      });

      it("gives up on a handshake that never answers while a fresh pair is awaited", async () => {
        const timers = sinon.useFakeTimers({
          toFake: ["setTimeout", "clearTimeout"],
        });

        Replica.requestFresh();
        stubHandshakeResponse({sessionReplica: minted});

        fetchStub.onFirstCall().callsFake(
          (_path, {signal}) =>
            new Promise((_resolve, reject) => {
              signal.addEventListener("abort", () =>
                reject(new DOMException("aborted", "AbortError")),
              );
            }),
        );

        const connecting = Sse.connect();

        timers.tick(Config.writeTimeoutMs);
        await connecting;

        assert.isTrue(Replica.awaitingFresh);

        timers.tick(Sse.MAX_RECONNECT_DELAY * 2);
        await new Promise((resolve) => setImmediate(resolve));

        sinon.assert.calledTwice(fetchStub);
        assert.isFalse(Replica.awaitingFresh);
      });

      it("keeps no deadline on a handshake once it has answered", async () => {
        const timers = sinon.useFakeTimers({
          toFake: ["setTimeout", "clearTimeout"],
        });

        Replica.requestOwn();
        stubHandshakeResponse({replica: minted});

        await Sse.connect();

        const {signal} = fetchStub.firstCall.args[1];

        timers.tick(Config.writeTimeoutMs);

        assert.isFalse(signal.aborted);
      });

      // Its writes wait for a handshake to bring an identity, and only a stream can tell it to ask.
      it("sets a deadline on the handshake of a refused tab", () => {
        const timers = sinon.useFakeTimers({
          toFake: ["setTimeout", "clearTimeout"],
        });

        Replica.requestOwn();
        Replica.refuseMint();

        fetchStub.returns(new Promise(() => {}));

        Sse.connect();

        const {signal} = fetchStub.firstCall.args[1];

        timers.tick(Config.writeTimeoutMs);

        assert.isTrue(signal.aborted);
      });

      // It dropped the previous user's pair, and only this handshake brings the next user's. No
      // stream is left to tell it to ask again.
      it("sets a deadline on the handshake of a tab waiting for its new user's pair", () => {
        const timers = sinon.useFakeTimers({
          toFake: ["setTimeout", "clearTimeout"],
        });

        Replica.id = null;
        SyncStream.awaitingPair = true;

        fetchStub.returns(new Promise(() => {}));

        try {
          Sse.connect();

          const {signal} = fetchStub.firstCall.args[1];

          timers.tick(Config.writeTimeoutMs);

          assert.isTrue(signal.aborted);
        } finally {
          SyncStream.awaitingPair = false;
        }
      });

      // The tab still holds the previous user's pair, and no stream is left to tell it to ask again.
      it("sets a deadline on the handshake of a tab catching up with a change of user", () => {
        const timers = sinon.useFakeTimers({
          toFake: ["setTimeout", "clearTimeout"],
        });

        DataLayer.caughtUpTag = "2.tag-2";

        fetchStub.returns(new Promise(() => {}));

        try {
          Sse.connect();

          const {signal} = fetchStub.firstCall.args[1];

          timers.tick(Config.writeTimeoutMs);

          assert.isTrue(signal.aborted);
        } finally {
          DataLayer.caughtUpTag = null;
        }
      });

      // The tab still holds its writes, and no stream is left to tell it to ask again.
      it("sets a deadline on the handshake after one whose cookie lagged", () => {
        const timers = sinon.useFakeTimers({
          toFake: ["setTimeout", "clearTimeout"],
        });

        SyncStream.laggingCookie = true;

        fetchStub.returns(new Promise(() => {}));

        try {
          Sse.connect();

          const {signal} = fetchStub.firstCall.args[1];

          timers.tick(Config.writeTimeoutMs);

          assert.isTrue(signal.aborted);
        } finally {
          SyncStream.laggingCookie = false;
        }
      });

      it("sets no deadline on a handshake while no identity is wanted", async () => {
        const timers = sinon.useFakeTimers({
          toFake: ["setTimeout", "clearTimeout"],
        });

        fetchStub.returns(new Promise(() => {}));

        Sse.connect();

        const {signal} = fetchStub.firstCall.args[1];

        timers.tick(Config.writeTimeoutMs);

        assert.isFalse(signal.aborted);
      });
    });

    it("POSTs the handshake payload to the handshake endpoint before opening the EventSource", async () => {
      stubHandshakeResponse();

      await Sse.connect();

      sinon.assert.calledWithMatch(fetchStub, "/hologram/sse/handshake", {
        method: "POST",
      });
    });

    it("opens the EventSource with instance_id, handshake_id and switch_number", async () => {
      stubHandshakeResponse({handshakeId: "abc-handshake-id"});

      await Sse.connect();

      sinon.assert.calledOnceWithExactly(
        globalThis.EventSource,
        "/hologram/sse?instance_id=test-instance-id&handshake_id=abc-handshake-id&switch_number=1000",
      );
    });

    // The stream's subscriptions start from the receipts the handshake presents.
    it("opens the EventSource with the switch number read before the handshake was sent", async () => {
      stubHandshakeResponse({handshakeId: "abc-handshake-id"});

      const connecting = Sse.connect();
      Client.switchNumber = 2_000;
      await connecting;

      sinon.assert.calledOnceWithExactly(
        globalThis.EventSource,
        "/hologram/sse?instance_id=test-instance-id&handshake_id=abc-handshake-id&switch_number=1000",
      );
    });

    // An app without a data model has no data layer to greet for or to listen with: the stream
    // carries its realtime traffic and nothing else.
    it("greets with nothing and listens for no sync kind without a data layer", async () => {
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };
      sinon
        .stub(MountedPage, "module")
        .returns(Type.atom("Elixir.MyApp.BoardPage"));

      stubHandshakeResponse({handshakeId: "abc-handshake-id"});

      try {
        await Sse.connect();
      } finally {
        delete globalThis.Hologram.sync;
      }

      sinon.assert.calledOnceWithExactly(
        globalThis.EventSource,
        "/hologram/sse?instance_id=test-instance-id&handshake_id=abc-handshake-id&switch_number=1000",
      );

      assert.notProperty(mockEventSource.listeners, "sync_deltas");
    });

    it("opens the EventSource with the sync greeting when the bundle carries one", async () => {
      setDataLayer();
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };
      sinon
        .stub(MountedPage, "module")
        .returns(Type.atom("Elixir.MyApp.BoardPage"));

      stubHandshakeResponse({handshakeId: "abc-handshake-id"});

      await Sse.connect();

      sinon.assert.calledOnceWithExactly(
        globalThis.EventSource,
        "/hologram/sse?instance_id=test-instance-id&handshake_id=abc-handshake-id&switch_number=1000&data_model_digest=a3f9c2&page=MyApp.BoardPage&protocol_version=1&policy_digest=0123456789abcdef",
      );
    });

    // A fill follows a greeting that names no place, with no resync frame in front of it - which
    // is where a client cut off part way through a fill comes back.
    it("marks every held row when it greets with no place", async () => {
      setDataLayer();
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };
      sinon
        .stub(MountedPage, "module")
        .returns(Type.atom("Elixir.MyApp.BoardPage"));

      LocalDatabase.putRow("MyApp.Task", {id: "t1", title: "held"});
      stubHandshakeResponse({handshakeId: "abc-handshake-id"});

      await Sse.connect();

      assert.deepStrictEqual(LocalDatabase.carriedEntries(), [
        ["MyApp.Task", "t1"],
      ]);
    });

    it("leaves the rows alone when it greets with a place", async () => {
      setDataLayer();
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };
      sinon
        .stub(MountedPage, "module")
        .returns(Type.atom("Elixir.MyApp.BoardPage"));

      LocalDatabase.putRow("MyApp.Task", {id: "t1", title: "held"});
      SyncStream.syncCursor = "Nzc4LjA";
      stubHandshakeResponse({handshakeId: "abc-handshake-id"});

      await Sse.connect();

      assert.deepStrictEqual(LocalDatabase.carriedEntries(), []);
    });

    // A tab that does not lead greets with nothing about sync, so NO fill follows - and rows
    // marked here would be swept the moment the leading tab says the pot is complete, taking away
    // rows this browser holds rightly. The same goes for a page that has not mounted.
    it("leaves the rows alone for a tab greeting with no sync at all", async () => {
      setDataLayer();
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };
      sinon
        .stub(MountedPage, "module")
        .returns(Type.atom("Elixir.MyApp.BoardPage"));

      LocalDatabase.putRow("MyApp.Task", {id: "t1", title: "held"});
      stubHandshakeResponse({handshakeId: "abc-handshake-id"});

      Tabs.leader = false;

      try {
        await Sse.connect();
      } finally {
        Tabs.leader = true;
      }

      assert.deepStrictEqual(LocalDatabase.carriedEntries(), []);
    });

    // The listeners are registered again on every new stream, so the place has to outlive the
    // one that delivered it - a reconnect is exactly when the client needs to say what it has.
    it("opens the EventSource naming the place a previous stream left it at", async () => {
      setDataLayer();
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        model: {},
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };
      sinon
        .stub(MountedPage, "module")
        .returns(Type.atom("Elixir.MyApp.BoardPage"));

      stubHandshakeResponse({handshakeId: "abc-handshake-id"});

      await Sse.connect();
      Sse.eventSource.listeners.sync_deltas({
        data: JSON.stringify({cursor: "Nzc4LjA", deltas: {}}),
      });

      await Sse.connect();

      sinon.assert.calledWithExactly(
        globalThis.EventSource,
        "/hologram/sse?instance_id=test-instance-id&handshake_id=abc-handshake-id&switch_number=1000&data_model_digest=a3f9c2&page=MyApp.BoardPage&protocol_version=1&policy_digest=0123456789abcdef&cursor=Nzc4LjA",
      );
    });

    it("merges refreshed receipts into the subscription receipt registry before opening", async () => {
      const refreshedReceipts = Type.list([
        receipt(Type.atom("room_a"), "page", "fresh-token"),
      ]);

      stubHandshakeResponse({refreshedReceipts});

      await Sse.connect();

      assert.strictEqual(SubscriptionReceiptRegistry.entries.size, 1);
    });

    it("stores the heartbeat interval the handshake announced", async () => {
      stubHandshakeResponse({heartbeatIntervalMs: 1_000});

      await Sse.connect();

      assert.strictEqual(Sse.heartbeatIntervalMs, 1_000);
    });

    it("does not open an EventSource when the handshake POST returns a non-2xx", async () => {
      stubHandshakeResponse({ok: false, status: 401});

      await Sse.connect();

      sinon.assert.notCalled(globalThis.EventSource);
    });

    it("increments reconnectAttempts and schedules a reconnect when the handshake POST returns a non-2xx", async () => {
      stubHandshakeResponse({ok: false, status: 503});

      await Sse.connect();

      assert.strictEqual(Sse.reconnectAttempts, 1);

      sinon.assert.calledWith(
        setTimeoutSpy,
        sinon.match.func,
        Sse.BASE_RECONNECT_DELAY,
      );
    });

    it("does not open an EventSource when fetch throws", async () => {
      fetchStub.rejects(new Error("network down"));

      await Sse.connect();

      sinon.assert.notCalled(globalThis.EventSource);
    });

    it("increments reconnectAttempts and schedules a reconnect when fetch throws", async () => {
      fetchStub.rejects(new Error("network down"));

      await Sse.connect();

      assert.strictEqual(Sse.reconnectAttempts, 1);

      sinon.assert.calledWith(
        setTimeoutSpy,
        sinon.match.func,
        Sse.BASE_RECONNECT_DELAY,
      );
    });

    it("exposes the opened EventSource as Sse.eventSource", async () => {
      stubHandshakeResponse();

      await Sse.connect();

      assert.strictEqual(Sse.eventSource, mockEventSource);
    });

    it("puts the refreshed receipts into the claim of a page request on its way", async () => {
      const staleReceiptA = receipt(Type.atom("room_a"), "page", "stale-token");
      SubscriptionReceiptRegistry.entries.set(encodedBindingA, staleReceiptA);

      const claim = SubscriptionReceiptRegistry.claim();

      stubHandshakeResponse({refreshedReceipts: Type.list([receiptA])});

      await Sse.connect();

      assert.deepStrictEqual(claim.get(encodedBindingA), receiptA);
    });

    // The handshake presents what the registry holds, which can include a receipt a late reply of
    // the left page added after the request.
    it("leaves out of the claim of a page request on its way a refreshed receipt it doesn't hold", async () => {
      const claim = SubscriptionReceiptRegistry.claim();
      SubscriptionReceiptRegistry.entries.set(encodedBindingA, receiptA);

      stubHandshakeResponse({refreshedReceipts: Type.list([receiptA])});

      await Sse.connect();

      assert.isFalse(claim.has(encodedBindingA));
    });

    it("triggers a full reload when every stored receipt was rejected", async () => {
      SubscriptionReceiptRegistry.entries.set(
        "key-a",
        receipt(Type.atom("room_a"), "page", "stale-token"),
      );

      stubHandshakeResponse({refreshedReceipts: Type.list()});

      await Sse.connect();

      sinon.assert.calledOnce(globalThis.window.location.reload);
      sinon.assert.notCalled(globalThis.EventSource);
    });

    // The subscriptions it held were authorized for an identity it has left.
    describe("after the identity moved", () => {
      const refusedKey = Type.encodeMapKey(
        Type.tuple([Type.atom("room_a"), Type.bitstring("page")]),
      );

      const keptKey = Type.encodeMapKey(
        Type.tuple([Type.atom("room_b"), Type.bitstring("page")]),
      );

      const refused = receipt(Type.atom("room_a"), "page", "refused-token");
      const kept = receipt(Type.atom("room_b"), "page", "kept-token");

      beforeEach(() => {
        IdentityTracker.init("1.tag-1");
        Sse.receiptsPeriod = IdentityTracker.period;
        IdentityTracker.observe("2.tag-2");

        SubscriptionReceiptRegistry.entries.set(refusedKey, refused);
      });

      afterEach(() => {
        Sse.receiptsPeriod = null;
        IdentityTracker.init(null);
        IdentityTracker.period = null;
        IdentityTracker.documentPeriod = null;
      });

      it("drops the refused receipts instead of reloading", async () => {
        stubHandshakeResponse({refreshedReceipts: Type.list()});

        await Sse.connect();

        sinon.assert.notCalled(globalThis.window.location.reload);
        assert.equal(SubscriptionReceiptRegistry.entries.size, 0);
        sinon.assert.calledOnce(globalThis.EventSource);
      });

      // Refused by one handshake or the next, a receipt mustn't be left to look like a reason to
      // reload once the others are gone.
      it("drops a refused receipt when another one is honored", async () => {
        SubscriptionReceiptRegistry.entries.set(keptKey, kept);

        stubHandshakeResponse({refreshedReceipts: Type.list([kept])});

        await Sse.connect();

        assert.isFalse(SubscriptionReceiptRegistry.entries.has(refusedKey));
        assert.isTrue(SubscriptionReceiptRegistry.entries.has(keptKey));
      });

      // A page request on its way claimed it, and the page mounts with what the request claimed.
      it("drops a refused receipt from the claim of a page request on its way", async () => {
        const claim = SubscriptionReceiptRegistry.claim();

        stubHandshakeResponse({refreshedReceipts: Type.list()});

        await Sse.connect();

        assert.isFalse(claim.has(refusedKey));
      });

      it("keeps a receipt added while the handshake was under way", async () => {
        fetchStub.callsFake(async () => {
          SubscriptionReceiptRegistry.entries.set(keptKey, kept);

          return {
            ok: true,
            status: 200,
            json: async () => ({
              handshakeId: "handshake",
              heartbeatIntervalMs: 15_000,
              refreshedReceipts: serializedValue(Type.list()),
            }),
          };
        });

        await Sse.connect();

        assert.isTrue(SubscriptionReceiptRegistry.entries.has(keptKey));
      });

      // The page the new user mounted meanwhile can hold a subscription the old one held too.
      it("keeps a receipt that replaced a refused one while the handshake was under way", async () => {
        const renewed = receipt(Type.atom("room_a"), "page", "renewed-token");

        fetchStub.callsFake(async () => {
          SubscriptionReceiptRegistry.entries.set(refusedKey, renewed);

          return {
            ok: true,
            status: 200,
            json: async () => ({
              handshakeId: "handshake",
              heartbeatIntervalMs: 15_000,
              refreshedReceipts: serializedValue(Type.list()),
            }),
          };
        });

        await Sse.connect();

        assert.strictEqual(
          SubscriptionReceiptRegistry.entries.get(refusedKey),
          renewed,
        );
      });

      it("expects its receipts to be honored from then on", async () => {
        stubHandshakeResponse({refreshedReceipts: Type.list()});

        await Sse.connect();

        assert.equal(Sse.receiptsPeriod, IdentityTracker.period);
      });

      // The receipts are the page's, and a page mounted for the new identity holds them before
      // any handshake under it answers (see PageUser.identityPeriod).
      it("reloads when a page mounted for the new identity had every receipt rejected", async () => {
        Sse.receiptsPeriod = IdentityTracker.period;

        stubHandshakeResponse({refreshedReceipts: Type.list()});

        await Sse.connect();

        sinon.assert.calledOnce(globalThis.window.location.reload);
        sinon.assert.notCalled(globalThis.EventSource);
      });

      // The page stays on screen, and a receipt added for the new identity is the new identity's.
      it("reloads when a receipt added after the first handshake under it is rejected", async () => {
        // The page was mounted for the identity the tab left.
        PageUser.identityPeriod = Sse.receiptsPeriod;

        try {
          stubHandshakeResponse({refreshedReceipts: Type.list()});

          await Sse.connect();

          sinon.assert.notCalled(globalThis.window.location.reload);

          SubscriptionReceiptRegistry.entries.set(keptKey, kept);

          await Sse.connect();

          sinon.assert.calledOnce(globalThis.window.location.reload);
        } finally {
          PageUser.identityPeriod = null;
        }
      });
    });

    // What it says of the session: who the cookie signs in, and a pair minted for it.
    describe("with a data layer", () => {
      const session = {
        actorEntityId: "entity-2",
        actorKey: "u2",
        identityTag: "2.tag-2",
        sessionReplica: {id: "replica-2", token: "token-2"},
      };

      let taking;

      beforeEach(() => {
        setDataLayer();

        taking = sinon.stub(DataLayer, "takeHandshake").returns(true);
        sinon.stub(DataLayer, "buildStreamGreeting").returns({});
        sinon.stub(DataLayer, "listenToStream");
      });

      afterEach(() => {
        Sse.receiptsPeriod = null;
        IdentityTracker.init(null);
        IdentityTracker.period = null;
        IdentityTracker.documentPeriod = null;
      });

      it("hands it what the handshake says of the session", async () => {
        stubHandshakeResponse(session);

        await Sse.connect();

        sinon.assert.calledOnceWithExactly(taking, {
          actorEntityId: "entity-2",
          actorKey: "u2",
          identityTag: "2.tag-2",
          replica: {id: "replica-2", token: "token-2"},
        });
        sinon.assert.calledOnce(globalThis.EventSource);
      });

      // A tab the handshake moves to another user has left the identity its receipts were
      // authorized for, and the server refused them for that.
      it("hands it over before the receipts are judged", async () => {
        IdentityTracker.init("1.tag-1");

        taking.callsFake(() => {
          IdentityTracker.observe("2.tag-2");

          return true;
        });

        SubscriptionReceiptRegistry.entries.set(
          "key-a",
          receipt(Type.atom("room_a"), "page", "refused-token"),
        );

        stubHandshakeResponse({...session, refreshedReceipts: Type.list()});

        await Sse.connect();

        sinon.assert.notCalled(globalThis.window.location.reload);
        assert.equal(SubscriptionReceiptRegistry.entries.size, 0);
        sinon.assert.calledOnce(globalThis.EventSource);
      });

      // A cookie behind the identity the tab follows: the stream would serve the previous user.
      describe("when it holds the stream", () => {
        beforeEach(() => {
          taking.returns(false);
        });

        it("opens no stream", async () => {
          stubHandshakeResponse(session);

          await Sse.connect();

          sinon.assert.notCalled(globalThis.EventSource);
        });

        // The cookie isn't the session the tab is in, so the next handshake's receipts are judged
        // against the period the last real one left.
        it("records no period", async () => {
          IdentityTracker.init("1.tag-1");
          Sse.receiptsPeriod = IdentityTracker.period;
          const previous = Sse.receiptsPeriod;
          IdentityTracker.observe("2.tag-2");

          stubHandshakeResponse(session);

          await Sse.connect();

          assert.equal(Sse.receiptsPeriod, previous);
        });

        it("changes no receipts, and reloads for none", async () => {
          SubscriptionReceiptRegistry.entries.set("key-a", receiptA);

          stubHandshakeResponse({...session, refreshedReceipts: Type.list()});

          await Sse.connect();

          assert.isTrue(SubscriptionReceiptRegistry.entries.has("key-a"));
          sinon.assert.notCalled(globalThis.window.location.reload);
        });
      });

      // A tab whose store already stopped reconnects as it follows.
      it("opens nothing once the follow has opened a new stream", async () => {
        taking.callsFake(() => {
          Sse.runId++;

          return true;
        });

        stubHandshakeResponse(session);

        await Sse.connect();

        sinon.assert.notCalled(globalThis.EventSource);
      });
    });

    it("does not reload on the initial fresh load with no stored receipts", async () => {
      stubHandshakeResponse({refreshedReceipts: Type.list()});

      await Sse.connect();

      sinon.assert.notCalled(globalThis.window.location.reload);
      sinon.assert.calledOnce(globalThis.EventSource);
    });

    it("does not reload when at least one stored receipt was validated", async () => {
      SubscriptionReceiptRegistry.entries.set(
        "key-a",
        receipt(Type.atom("room_a"), "page", "stale-token"),
      );

      const refreshedReceipts = Type.list([
        receipt(Type.atom("room_a"), "page", "fresh-token"),
      ]);

      stubHandshakeResponse({refreshedReceipts});

      await Sse.connect();

      sinon.assert.notCalled(globalThis.window.location.reload);
      sinon.assert.calledOnce(globalThis.EventSource);
    });
  });

  describe("onerror", () => {
    let loggerDebugStub;
    let setTimeoutSpy;

    beforeEach(() => {
      sinon.stub(Math, "random").returns(0.5);

      // Logger.debug schedules its write via setTimeout; stub it out so the
      // setTimeoutSpy below only captures the reconnect timer.
      loggerDebugStub = sinon.stub(Logger, "debug");
      setTimeoutSpy = sinon.stub(globalThis, "setTimeout");
    });

    it("logs the error", async () => {
      stubHandshakeResponse();

      await Sse.connect();
      Sse.eventSource.onerror({type: "error"});

      sinon.assert.calledWithExactly(loggerDebugStub, "SSE stream lost: error");
    });

    it("tells the data layer the stream closed", async () => {
      stubHandshakeResponse();
      const streamClosed = sinon.stub();

      await Sse.connect();
      Hologram.dataLayer = {streamClosed};
      Sse.eventSource.onerror({type: "error"});

      sinon.assert.calledOnce(streamClosed);
    });

    it("closes the failed EventSource", async () => {
      stubHandshakeResponse();

      await Sse.connect();
      Sse.eventSource.onerror({type: "error"});

      sinon.assert.calledOnce(mockEventSource.close);
    });

    it("flips the sseConnected? signal to false on the global registry", async () => {
      stubHandshakeResponse();

      await Sse.connect();

      // After the connect, which says so itself before the stream opens.
      const globalRegistrySetSpy = sinon.spy(GlobalRegistry, "set");

      Sse.eventSource.onerror({type: "error"});

      sinon.assert.calledWith(globalRegistrySetSpy, "sseConnected?", false);
    });

    // The log's session storage can be full, and the tab still has to get its stream back.
    it("schedules a reconnect when the log can't be written", async () => {
      loggerDebugStub.restore();

      sinon
        .stub(Object.getPrototypeOf(sessionStorage), "setItem")
        .throws(new DOMException("full", "QuotaExceededError"));

      stubHandshakeResponse();

      await Sse.connect();
      setTimeoutSpy.resetHistory();

      Sse.eventSource.onerror({type: "error"});

      sinon.assert.calledWith(
        setTimeoutSpy,
        sinon.match.func,
        Sse.BASE_RECONNECT_DELAY,
      );
    });

    it("increments reconnectAttempts and schedules a delayed reconnect", async () => {
      stubHandshakeResponse();

      await Sse.connect();
      setTimeoutSpy.resetHistory();

      Sse.eventSource.onerror({type: "error"});

      assert.strictEqual(Sse.reconnectAttempts, 1);

      sinon.assert.calledWith(
        setTimeoutSpy,
        sinon.match.func,
        Sse.BASE_RECONNECT_DELAY,
      );
    });

    it("backs off exponentially on consecutive failures", async () => {
      stubHandshakeResponse();

      await Sse.connect();
      setTimeoutSpy.resetHistory();

      Sse.eventSource.onerror({type: "error"});
      Sse.eventSource.onerror({type: "error"});
      Sse.eventSource.onerror({type: "error"});

      assert.strictEqual(setTimeoutSpy.getCall(0).args[1], 250);
      assert.strictEqual(setTimeoutSpy.getCall(1).args[1], 500);
      assert.strictEqual(setTimeoutSpy.getCall(2).args[1], 1000);
    });

    it("preserves the stored subscription receipts on connection error", async () => {
      const refreshedReceipts = Type.list([
        receipt(Type.atom("room_a"), "page", "fresh-token-a"),
      ]);

      stubHandshakeResponse({refreshedReceipts});

      await Sse.connect();
      assert.strictEqual(SubscriptionReceiptRegistry.entries.size, 1);

      Sse.eventSource.onerror({type: "error"});

      assert.strictEqual(SubscriptionReceiptRegistry.entries.size, 1);
    });
  });

  // The server sends the 200 before the work that can kill the stream runs, so opening
  // proves nothing on its own. The failure count is cleared only once a stream has
  // lasted, which is what keeps an open-then-die cycle from retrying at the floor
  // forever.
  describe("stability window", () => {
    let clock;

    beforeEach(() => {
      clock = sinon.useFakeTimers();

      // A stream loss logs, and the log is kept in session storage, which a run of this file
      // alone has none of.
      sinon.stub(Logger, "debug");
    });

    // A stream replaced before it had lasted has earned nothing, and the count belongs to the one
    // replacing it.
    it("clears nothing for a stream replaced before it lasted", async () => {
      stubHandshakeResponse();

      await Sse.connect();
      Sse.eventSource.onopen({});

      fetchStub.returns(new Promise(() => {}));

      Sse.reconnect();
      Sse.reconnectAttempts = 3;

      clock.tick(Sse.STABLE_CONNECTION_MS);

      assert.equal(Sse.reconnectAttempts, 3);
    });

    // The same for a stream another connect closed: the count belongs to the one that stands.
    it("clears nothing for a stream another connect closed before it lasted", async () => {
      stubHandshakeResponse();

      await Sse.connect();
      Sse.eventSource.onopen({});

      await Sse.connect();
      Sse.reconnectAttempts = 3;

      clock.tick(Sse.STABLE_CONNECTION_MS);

      assert.equal(Sse.reconnectAttempts, 3);
    });

    // A batch whose send got no answer is still pending, and this is the one signal that means
    // the network is worth trying again.
    it("sends the pending batches again when the stream comes back", async () => {
      // A build that ships the data layer carries its sync constants.
      globalThis.Hologram.sync = {
        dataModelDigest: "a3f9c2",
        policyDigest: "0123456789abcdef",
        protocolVersion: 1,
      };
      setDataLayer();
      stubHandshakeResponse();

      const flushStub = sinon.stub(Batches, "flush");

      try {
        await Sse.connect();
        Sse.eventSource.onopen({});
      } finally {
        delete globalThis.Hologram.sync;
      }

      sinon.assert.calledOnce(flushStub);
    });

    it("keeps counting failures when a stream dies inside the window", async () => {
      stubHandshakeResponse();

      await Sse.connect();
      Sse.eventSource.onopen({});
      Sse.eventSource.onerror({type: "error"});

      assert.strictEqual(Sse.reconnectAttempts, 1);

      await Sse.connect();
      Sse.eventSource.onopen({});
      Sse.eventSource.onerror({type: "error"});

      assert.strictEqual(Sse.reconnectAttempts, 2);
    });

    it("clears the failure count once a stream outlives the window", async () => {
      stubHandshakeResponse();

      await Sse.connect();

      Sse.reconnectAttempts = 5;
      Sse.eventSource.onopen({});

      clock.tick(Sse.STABLE_CONNECTION_MS);

      assert.strictEqual(Sse.reconnectAttempts, 0);
    });

    it("leaves the failure count alone until the window has fully elapsed", async () => {
      stubHandshakeResponse();

      await Sse.connect();

      Sse.reconnectAttempts = 5;
      Sse.eventSource.onopen({});

      clock.tick(Sse.STABLE_CONNECTION_MS - 1);

      assert.strictEqual(Sse.reconnectAttempts, 5);
    });

    it("cancels the pending clear when the stream dies first", async () => {
      stubHandshakeResponse();

      await Sse.connect();
      Sse.eventSource.onopen({});
      Sse.eventSource.onerror({type: "error"});

      clock.tick(Sse.STABLE_CONNECTION_MS * 2);

      assert.strictEqual(Sse.reconnectAttempts, 1);
    });

    // The property the window's value is chosen for: a stream dying sooner than the
    // longest retry delay can never clear the count, so the delay climbs to the ceiling
    // and stays there.
    it("climbs to the reconnect ceiling under a persistent open-then-die cycle", async () => {
      sinon.stub(Math, "random").returns(0.5);
      stubHandshakeResponse();

      for (const _cycle of [1, 2, 3, 4, 5, 6, 7]) {
        await Sse.connect();
        Sse.eventSource.onopen({});
        Sse.eventSource.onerror({type: "error"});
      }

      assert.strictEqual(
        Sse.computeReconnectDelay(Sse.reconnectAttempts),
        Sse.MAX_RECONNECT_DELAY,
      );
    });
  });

  // Browsers never surface a stream that died without being closed, so the client
  // keeps its own clock on the heartbeat.
  describe("heartbeat watchdog", () => {
    let clock;
    let loggerDebugStub;

    beforeEach(() => {
      clock = sinon.useFakeTimers();
      loggerDebugStub = sinon.stub(Logger, "debug");
      stubHandshakeResponse({heartbeatIntervalMs: 1_000});
    });

    it("ends the stream once the timeout passes with no heartbeat", async () => {
      await Sse.connect();
      Sse.eventSource.onopen({});

      clock.tick(1_000 * Sse.HEARTBEAT_TIMEOUT_INTERVALS);

      sinon.assert.calledOnce(mockEventSource.close);
    });

    // A batch whose tab closed before announcing it has nothing else to wake the sender.
    it("tells the data layer about each heartbeat", async () => {
      const streamBeat = sinon.stub();

      await Sse.connect();
      Sse.eventSource.onopen({});

      Hologram.dataLayer = {streamBeat};

      mockEventSource.listeners.heartbeat({});

      sinon.assert.calledOnce(streamBeat);
    });

    it("is cancelled when the browser reports the error first", async () => {
      await Sse.connect();
      Sse.eventSource.onopen({});
      Sse.eventSource.onerror({type: "error"});

      clock.tick(1_000 * Sse.HEARTBEAT_TIMEOUT_INTERVALS * 2);

      sinon.assert.calledOnce(mockEventSource.close);
    });

    // The stream it watched is replaced, and a new handshake may still be on its way.
    it("is cancelled when the stream is replaced on purpose", async () => {
      await Sse.connect();
      Sse.eventSource.onopen({});

      fetchStub.returns(new Promise(() => {}));

      Sse.reconnect();

      assert.doesNotThrow(() =>
        clock.tick(1_000 * Sse.HEARTBEAT_TIMEOUT_INTERVALS * 2),
      );

      sinon.assert.calledTwice(fetchStub);
      assert.equal(Sse.reconnectAttempts, 0);
    });

    // Left armed, it would end the replacement at the old stream's deadline.
    it("leaves alone the stream that replaced the one it watched", async () => {
      await Sse.connect();
      Sse.eventSource.onopen({});

      await Sse.reconnect();

      clock.tick(1_000 * Sse.HEARTBEAT_TIMEOUT_INTERVALS);

      sinon.assert.notCalled(mockEventSource.close);
      assert.equal(Sse.reconnectAttempts, 0);
    });

    // Two connects in flight: the second closes the first's stream, whose watchdog must not go on
    // to end the second's.
    it("is cancelled when another connect closes the stream", async () => {
      await Sse.connect();
      Sse.eventSource.onopen({});

      await Sse.connect();

      clock.tick(1_000 * Sse.HEARTBEAT_TIMEOUT_INTERVALS);

      sinon.assert.calledOnce(mockEventSource.close);
    });

    it("leaves the stream alone until the timeout has fully elapsed", async () => {
      await Sse.connect();
      Sse.eventSource.onopen({});

      clock.tick(1_000 * Sse.HEARTBEAT_TIMEOUT_INTERVALS - 1);

      sinon.assert.notCalled(mockEventSource.close);
    });

    it("pushes the deadline on every heartbeat", async () => {
      await Sse.connect();
      Sse.eventSource.onopen({});

      clock.tick(1_500);
      mockEventSource.listeners.heartbeat({});
      clock.tick(1_500);

      sinon.assert.notCalled(mockEventSource.close);

      clock.tick(500);

      sinon.assert.calledOnce(mockEventSource.close);
    });

    it("reconnects the way a browser-reported error does", async () => {
      await Sse.connect();
      Sse.eventSource.onopen({});

      // After the stream opened, so what it records is the loss.
      const globalRegistrySetSpy = sinon.spy(GlobalRegistry, "set");

      clock.tick(1_000 * Sse.HEARTBEAT_TIMEOUT_INTERVALS);

      sinon.assert.calledWith(globalRegistrySetSpy, "sseConnected?", false);
      assert.strictEqual(Sse.reconnectAttempts, 1);

      sinon.assert.calledWithExactly(
        loggerDebugStub,
        "SSE stream lost: heartbeat timeout",
      );
    });
  });

  describe("page lifecycle", () => {
    let clock;

    beforeEach(() => {
      clock = sinon.useFakeTimers();

      // A stream loss logs, and the log is kept in session storage, which a run of this file
      // alone has none of.
      sinon.stub(Logger, "debug");
    });

    describe("start()", () => {
      it("opens the stream on the first call", async () => {
        stubHandshakeResponse();

        Sse.start();
        await clock.runAllAsync();

        sinon.assert.calledOnce(fetchStub);
        sinon.assert.calledOnce(globalThis.EventSource);
      });

      it("does nothing on a second call while the first handshake is in flight", async () => {
        stubHandshakeResponse();

        Sse.start();
        Sse.start();
        await clock.runAllAsync();

        sinon.assert.calledOnce(fetchStub);
        sinon.assert.calledOnce(globalThis.EventSource);
      });

      it("does nothing on a second call while a failed handshake waits for its retry", async () => {
        fetchStub.rejects(new Error("network down"));

        Sse.start();
        await clock.tickAsync(0);

        Sse.start();
        await clock.tickAsync(0);

        sinon.assert.calledOnce(fetchStub);
        assert.strictEqual(Sse.reconnectAttempts, 1);
      });

      it("does nothing on a second call once the stream is open", async () => {
        stubHandshakeResponse();

        Sse.start();
        await clock.tickAsync(0);
        Sse.eventSource.onopen({});

        Sse.start();
        await clock.tickAsync(0);

        sinon.assert.calledOnce(fetchStub);
      });

      it("does not open the stream on a page that has been left", async () => {
        stubHandshakeResponse();

        Sse.suspend();
        Sse.start();
        await clock.runAllAsync();

        sinon.assert.notCalled(fetchStub);
        sinon.assert.notCalled(globalThis.EventSource);
      });
    });

    describe("suspend()", () => {
      it("closes the stream", async () => {
        stubHandshakeResponse();

        Sse.start();
        await clock.tickAsync(0);
        Sse.eventSource.onopen({});

        Sse.suspend();

        sinon.assert.calledOnce(mockEventSource.close);
      });

      it("does not throw when no stream was opened", () => {
        assert.doesNotThrow(() => Sse.suspend());
      });

      it("flips the sseConnected? signal to false on the global registry", async () => {
        stubHandshakeResponse();

        Sse.start();
        await clock.tickAsync(0);
        Sse.eventSource.onopen({});

        Sse.suspend();

        assert.isFalse(globalThis.Hologram["sseConnected?"]);
      });

      it("cancels the heartbeat watchdog", async () => {
        stubHandshakeResponse({heartbeatIntervalMs: 1_000});

        Sse.start();
        await clock.tickAsync(0);
        Sse.eventSource.onopen({});

        Sse.suspend();
        await clock.tickAsync(1_000 * Sse.HEARTBEAT_TIMEOUT_INTERVALS * 2);

        // A stream loss would close the stream a second time and retry the handshake.
        sinon.assert.calledOnce(mockEventSource.close);
        sinon.assert.calledOnce(fetchStub);
      });

      it("cancels the pending clear of the failure count", async () => {
        stubHandshakeResponse();

        Sse.start();
        await clock.tickAsync(0);
        Sse.eventSource.onopen({});

        Sse.suspend();
        Sse.reconnectAttempts = 3;
        await clock.tickAsync(Sse.STABLE_CONNECTION_MS * 2);

        assert.strictEqual(Sse.reconnectAttempts, 3);
      });

      it("cancels a pending reconnect", async () => {
        fetchStub.rejects(new Error("network down"));

        Sse.start();
        await clock.tickAsync(0);

        Sse.suspend();
        await clock.tickAsync(Sse.MAX_RECONNECT_DELAY * 2);

        sinon.assert.calledOnce(fetchStub);
      });

      it("forgets the failures counted so far", async () => {
        fetchStub.rejects(new Error("network down"));

        Sse.start();
        await clock.tickAsync(0);
        assert.strictEqual(Sse.reconnectAttempts, 1);

        Sse.suspend();

        assert.strictEqual(Sse.reconnectAttempts, 0);
      });

      it("keeps a handshake in flight from opening a stream", async () => {
        stubHandshakeResponse();

        Sse.start();
        Sse.suspend();
        await clock.runAllAsync();

        sinon.assert.calledOnce(fetchStub);
        sinon.assert.notCalled(globalThis.EventSource);
      });

      it("keeps a handshake whose response is still being read from opening a stream", async () => {
        let resolveJson;

        fetchStub.resolves({
          ok: true,
          status: 200,
          json: () => new Promise((resolve) => (resolveJson = resolve)),
        });

        const deserializeStub = sinon.stub(Deserializer, "deserialize");

        Sse.start();
        await clock.tickAsync(0);

        Sse.suspend();

        resolveJson({
          handshakeId: "test-handshake-id",
          heartbeatIntervalMs: 15_000,
          refreshedReceipts: serializedValue(Type.list()),
        });

        await clock.runAllAsync();

        sinon.assert.notCalled(deserializeStub);
        sinon.assert.notCalled(globalThis.EventSource);
      });

      it("keeps a handshake in flight that then fails from scheduling a reconnect", async () => {
        fetchStub.rejects(new Error("aborted"));

        Sse.start();
        Sse.suspend();
        await clock.runAllAsync();

        sinon.assert.calledOnce(fetchStub);
        assert.strictEqual(Sse.reconnectAttempts, 0);
      });

      it("keeps a handshake in flight that then gets a non-2xx from scheduling a reconnect", async () => {
        stubHandshakeResponse({ok: false, status: 503});

        Sse.start();
        Sse.suspend();
        await clock.runAllAsync();

        sinon.assert.calledOnce(fetchStub);
        assert.strictEqual(Sse.reconnectAttempts, 0);
      });
    });

    describe("resume()", () => {
      it("reopens the stream that suspend() closed", async () => {
        stubHandshakeResponse();

        Sse.start();
        await clock.tickAsync(0);
        Sse.eventSource.onopen({});

        Sse.suspend();
        Sse.resume();
        await clock.tickAsync(0);

        sinon.assert.calledTwice(fetchStub);
        sinon.assert.calledTwice(globalThis.EventSource);
      });

      it("does nothing when the page was not left", async () => {
        stubHandshakeResponse();

        Sse.start();
        await clock.tickAsync(0);

        Sse.resume();
        await clock.tickAsync(0);

        sinon.assert.calledOnce(fetchStub);
      });

      it("does nothing on a second call", async () => {
        stubHandshakeResponse();

        Sse.start();
        await clock.tickAsync(0);

        Sse.suspend();
        Sse.resume();
        Sse.resume();
        await clock.tickAsync(0);

        sinon.assert.calledTwice(fetchStub);
        sinon.assert.calledTwice(globalThis.EventSource);
      });

      it("leaves opening the stream to start() on a page left before its first mount", async () => {
        stubHandshakeResponse();

        Sse.suspend();
        Sse.resume();
        await clock.tickAsync(0);

        sinon.assert.notCalled(fetchStub);

        Sse.start();
        await clock.tickAsync(0);

        sinon.assert.calledOnce(fetchStub);
        sinon.assert.calledOnce(globalThis.EventSource);
      });

      it("opens a single stream, from its own handshake, when one from before suspend() is still in flight", async () => {
        stubHandshakeResponse();

        const response = (handshakeId) => ({
          ok: true,
          status: 200,
          json: async () => ({
            handshakeId,
            heartbeatIntervalMs: 15_000,
            refreshedReceipts: serializedValue(Type.list()),
          }),
        });

        fetchStub.onFirstCall().resolves(response("stale-handshake-id"));
        fetchStub.onSecondCall().resolves(response("fresh-handshake-id"));

        Sse.start();
        Sse.suspend();
        Sse.resume();
        await clock.runAllAsync();

        sinon.assert.calledTwice(fetchStub);

        sinon.assert.calledOnceWithExactly(
          globalThis.EventSource,
          "/hologram/sse?instance_id=test-instance-id&handshake_id=fresh-handshake-id&switch_number=1000",
        );
      });
    });
  });

  describe("onopen", () => {
    // Opening arms the heartbeat watchdog. A fake clock keeps it from outliving the test.
    beforeEach(() => {
      sinon.useFakeTimers();
    });

    it("flips the sseConnected? signal to true on the global registry", async () => {
      const globalRegistrySetSpy = sinon.spy(GlobalRegistry, "set");

      stubHandshakeResponse();

      await Sse.connect();
      Sse.eventSource.onopen({});

      sinon.assert.calledWith(globalRegistrySetSpy, "sseConnected?", true);
    });
  });

  describe("action event", () => {
    it("schedules the action when the target cid is mounted", async () => {
      const cid = Type.bitstring("c1");
      initComponentRegistryEntry(cid);

      const decodedAction = Type.actionStruct({
        name: Type.atom("my_action"),
        target: cid,
      });

      stubHandshakeResponse();

      const scheduleStub = sinon.stub(ActionScheduler, "schedulePushed");

      await Sse.connect();

      const serializedDecodedAction = serializedValue(decodedAction);

      Sse.eventSource.listeners.action({
        data: JSON.stringify({
          action: serializedDecodedAction,
          chunks: ["AAAAAAAA", "BBBBBBBB"],
        }),
      });

      sinon.assert.calledOnceWithExactly(scheduleStub, decodedAction, [
        "AAAAAAAA",
        "BBBBBBBB",
      ]);
    });

    it("silently drops the action when the target cid is not mounted", async () => {
      const decodedAction = Type.actionStruct({
        name: Type.atom("my_action"),
        target: Type.bitstring("c_unmounted"),
      });

      stubHandshakeResponse();

      const scheduleStub = sinon.stub(ActionScheduler, "schedulePushed");

      await Sse.connect();

      const serializedDecodedAction = serializedValue(decodedAction);

      Sse.eventSource.listeners.action({
        data: JSON.stringify({
          action: serializedDecodedAction,
          chunks: [],
        }),
      });

      sinon.assert.notCalled(scheduleStub);
    });
  });

  describe("broadcast event", () => {
    it("schedules an action for each mounted cid in the envelope", async () => {
      const chat = Type.bitstring("chat");
      const sidebar = Type.bitstring("sidebar");

      initComponentRegistryEntry(chat);
      initComponentRegistryEntry(sidebar);

      const actionName = Type.atom("my_action");
      const params = Type.map([[Type.atom("text"), Type.bitstring("hi")]]);
      const envelope = Type.tuple([
        actionName,
        params,
        Type.list([chat, sidebar]),
      ]);

      stubHandshakeResponse();

      const scheduleStub = sinon.stub(ActionScheduler, "schedulePushed");

      await Sse.connect();

      const serializedEnvelope = serializedValue(envelope);

      Sse.eventSource.listeners.broadcast({
        data: JSON.stringify({
          chunks: ["AAAAAAAA", "BBBBBBBB"],
          data: serializedEnvelope,
        }),
      });

      assert.deepStrictEqual(scheduleStub.args, [
        [
          Type.actionStruct({name: actionName, params: params, target: chat}),
          ["AAAAAAAA", "BBBBBBBB"],
          PageEpochs.componentsEpoch,
          0,
          null,
        ],
        [
          Type.actionStruct({
            name: actionName,
            params: params,
            target: sidebar,
          }),
          ["AAAAAAAA", "BBBBBBBB"],
          PageEpochs.componentsEpoch,
          0,
          null,
        ],
      ]);
    });

    it("silently drops cids that are not mounted", async () => {
      const chat = Type.bitstring("chat");
      initComponentRegistryEntry(chat);

      const actionName = Type.atom("my_action");
      const params = Type.map();

      const envelope = Type.tuple([
        actionName,
        params,
        Type.list([chat, Type.bitstring("unmounted")]),
      ]);

      stubHandshakeResponse();

      const scheduleStub = sinon.stub(ActionScheduler, "schedulePushed");

      await Sse.connect();

      const serializedEnvelope = serializedValue(envelope);

      Sse.eventSource.listeners.broadcast({
        data: JSON.stringify({chunks: [], data: serializedEnvelope}),
      });

      sinon.assert.calledOnceWithExactly(
        scheduleStub,
        Type.actionStruct({name: actionName, params: params, target: chat}),
        [],
        PageEpochs.componentsEpoch,
        0,
        null,
      );
    });

    it("is a no-op when the cids list is empty", async () => {
      const envelope = Type.tuple([
        Type.atom("my_action"),
        Type.map([]),
        Type.list([]),
      ]);

      stubHandshakeResponse();

      const scheduleStub = sinon.stub(ActionScheduler, "schedulePushed");

      await Sse.connect();

      const serializedEnvelope = serializedValue(envelope);

      Sse.eventSource.listeners.broadcast({
        data: JSON.stringify({chunks: [], data: serializedEnvelope}),
      });

      sinon.assert.notCalled(scheduleStub);
    });

    describe("one that waits when the logged-in user changes", () => {
      const chat = Type.bitstring("chat");

      let actorKeyChanges, executeStub, originalEntries;

      const deliver = (fields) => {
        const envelope = Type.tuple([
          Type.atom("my_action"),
          Type.map(),
          Type.list([chat]),
        ]);

        Sse.eventSource.listeners.broadcast({
          data: JSON.stringify({
            chunks: [],
            data: serializedValue(envelope),
            ...fields,
          }),
        });
      };

      const flush = () => new Promise((resolve) => setTimeout(resolve, 5));

      const loadChunk = () => {
        globalThis.Hologram.pendingScripts = [
          {define: () => null, digest: "AAAAAAAA"},
        ];

        ScriptRegistry.defineLoaded({});
      };

      beforeEach(async () => {
        initComponentRegistryEntry(chat);
        stubHandshakeResponse();
        await Sse.connect();

        actorKeyChanges = 1;

        sinon
          .stub(PageUser, "actorKeyChanges")
          .callsFake(() => actorKeyChanges);

        sinon.stub(PageCode, "requestChunks");
        sinon.stub(console, "warn");
        executeStub = sinon.stub(ActionRunner, "execute");

        originalEntries = ActionQueue.entries;
        ActionQueue.entries = [];
      });

      afterEach(() => {
        PageRender.isRendering = false;
        ActionQueue.entries = originalEntries;
        ScriptRegistry.statuses.clear();
        ScriptRegistry.waiters = [];
        delete globalThis.Hologram.pendingScripts;
      });

      // A login and a logout both move the count of changes, so one stands for either.
      const waits = [
        {
          name: "for a chunk",
          fields: {chunks: ["AAAAAAAA"]},
          end: loadChunk,
        },
        {
          name: "on the action queue",
          fields: {},
          start: () => (PageRender.isRendering = true),
          end: () => {
            PageRender.isRendering = false;
            ActionRunner.run();
          },
        },
      ];

      for (const {name, fields, start, end} of waits) {
        it(`runs one authorized by nobody that waits ${name}`, async () => {
          start?.();
          deliver({...fields, id: `anonymous ${name}`, owner: null});
          await flush();

          actorKeyChanges = 2;
          end();
          await flush();

          sinon.assert.calledOnce(executeStub);
          assert.strictEqual(executeStub.firstCall.args[2], 2);
        });

        it(`drops one with an owner, or with none named, that waits ${name}`, async () => {
          start?.();
          deliver({...fields, id: `owned ${name}`, owner: "user-1"});
          deliver({...fields, id: `unnamed ${name}`});
          await flush();

          actorKeyChanges = 2;
          end();
          await flush();

          sinon.assert.notCalled(executeStub);
        });

        it(`runs a copy of one with an owner that was dropped as it waited ${name}`, async () => {
          const identity = {id: `dropped copy ${name}`, owner: "user-1"};

          start?.();
          deliver({...fields, ...identity});
          await flush();

          actorKeyChanges = 2;
          end();
          deliver({chunks: [], ...identity});
          await flush();

          sinon.assert.calledOnce(executeStub);
        });

        it(`drops one authorized by nobody whose page is left while it waits ${name}`, async () => {
          start?.();
          deliver({...fields, id: `left ${name}`, owner: null});
          await flush();

          sinon.stub(PageEpochs, "isLeft").returns(true);
          end();
          await flush();

          sinon.assert.notCalled(executeStub);
        });
      }
    });

    it("doesn't run a copy that comes on a later page than the one it ran on", async () => {
      const chat = Type.bitstring("chat");

      initComponentRegistryEntry(chat);
      stubHandshakeResponse();
      await Sse.connect();

      const executeStub = sinon.stub(ActionRunner, "execute");

      const deliverAndWait = () => {
        Sse.eventSource.listeners.broadcast({
          data: JSON.stringify({
            chunks: [],
            data: serializedValue(
              Type.tuple([
                Type.atom("my_action"),
                Type.map(),
                Type.list([chat]),
              ]),
            ),
            id: "ran-on-earlier-page",
            owner: null,
          }),
        });

        return new Promise((resolve) => setTimeout(resolve, 5));
      };

      await deliverAndWait();

      const {componentsEpoch, domEpoch, registryEpoch} = PageEpochs;
      PageEpochs.componentsEpoch = componentsEpoch + 1;
      PageEpochs.domEpoch = domEpoch + 1;
      PageEpochs.registryEpoch = registryEpoch + 1;

      try {
        await deliverAndWait();
        sinon.assert.calledOnce(executeStub);
      } finally {
        Object.assign(PageEpochs, {componentsEpoch, domEpoch, registryEpoch});
      }
    });

    // The ids are unique to each test, since the client remembers them for as long as the page lives.
    describe("a broadcast delivered more than once", () => {
      const chat = Type.bitstring("chat");
      const sidebar = Type.bitstring("sidebar");

      let scheduleStub;

      const deliver = (cids, fields) => {
        const envelope = Type.tuple([
          Type.atom("my_action"),
          Type.map(),
          Type.list(cids),
        ]);

        Sse.eventSource.listeners.broadcast({
          data: JSON.stringify({
            chunks: [],
            data: serializedValue(envelope),
            ...fields,
          }),
        });
      };

      const target = Type.atom("target");

      const ranTargets = () =>
        scheduleStub.args.map(([action]) =>
          Erlang_Maps["get/2"](target, action),
        );

      beforeEach(async () => {
        initComponentRegistryEntry(chat);
        initComponentRegistryEntry(sidebar);

        stubHandshakeResponse();
        scheduleStub = sinon.stub(ActionScheduler, "schedulePushed");

        await Sse.connect();
      });

      it("runs once per component", () => {
        deliver([chat, sidebar], {id: "once-per-cid"});
        deliver([chat, sidebar], {id: "once-per-cid"});

        assert.deepStrictEqual(ranTargets(), [chat, sidebar]);
      });

      it("runs once per component when the copies come on different streams", async () => {
        deliver([chat], {id: "two-streams"});
        await Sse.reconnect();
        deliver([chat], {id: "two-streams"});

        assert.deepStrictEqual(ranTargets(), [chat]);
      });

      it("runs for the components an earlier copy didn't name", () => {
        deliver([chat], {id: "other-cids"});
        deliver([chat, sidebar], {id: "other-cids"});

        assert.deepStrictEqual(ranTargets(), [chat, sidebar]);
      });

      it("runs for a component that wasn't mounted when an earlier copy came", () => {
        const late = Type.bitstring("late");

        deliver([late], {id: "mounted-late"});
        initComponentRegistryEntry(late);
        deliver([late], {id: "mounted-late"});

        assert.deepStrictEqual(ranTargets(), [late]);
      });

      it("runs broadcasts with different ids", () => {
        deliver([chat], {id: "different-1"});
        deliver([chat], {id: "different-2"});

        assert.deepStrictEqual(ranTargets(), [chat, chat]);
      });

      it("always runs one with a null id", () => {
        deliver([chat], {id: null});
        deliver([chat], {id: null});

        assert.deepStrictEqual(ranTargets(), [chat, chat]);
      });

      it("always runs one with no id", () => {
        deliver([chat], {});
        deliver([chat], {});

        assert.deepStrictEqual(ranTargets(), [chat, chat]);
      });

      it("runs once for each of more components than the broadcasts it remembers", () => {
        const cids = Array.from(
          {length: Sse.MAX_REMEMBERED_BROADCASTS + 1},
          (_item, index) => Type.bitstring(`many_${index}`),
        );

        cids.forEach((cid) => initComponentRegistryEntry(cid));

        deliver(cids, {id: "many-cids"});
        deliver(cids, {id: "many-cids"});

        assert.deepStrictEqual(ranTargets(), cids);
      });

      it("runs a copy once the page was left before the earlier one ran", () => {
        deliver([chat], {id: "left-page"});

        sinon.stub(PageEpochs, "componentsEpoch").value(1_000);
        deliver([chat], {id: "left-page"});

        assert.deepStrictEqual(ranTargets(), [chat, chat]);
      });

      it("doesn't run a copy while the earlier one waits on the same page, restored", () => {
        deliver([chat], {id: "restored-page"});

        PendingActions.restore(
          1_001,
          PendingActions.list(PageEpochs.componentsEpoch),
        );

        sinon.stub(PageEpochs, "componentsEpoch").value(1_001);
        deliver([chat], {id: "restored-page"});

        assert.deepStrictEqual(ranTargets(), [chat]);
      });

      it("doesn't run a copy once the earlier one ran, on a later page either", () => {
        deliver([chat], {id: "ran-then-left"});

        const onRun = scheduleStub.firstCall.args[4];
        onRun();

        sinon.stub(PageEpochs, "componentsEpoch").value(1_000);
        deliver([chat], {id: "ran-then-left"});

        assert.deepStrictEqual(ranTargets(), [chat]);
      });

      it("forgets the oldest broadcast past the limit", () => {
        deliver([chat], {id: "oldest"});
        deliver([chat], {id: "second-oldest"});

        for (let i = 0; i < Sse.MAX_REMEMBERED_BROADCASTS - 1; i++) {
          deliver([chat], {id: `newer-${i}`});
        }

        scheduleStub.resetHistory();

        deliver([chat], {id: "second-oldest"});
        assert.deepStrictEqual(ranTargets(), []);

        deliver([chat], {id: "oldest"});
        assert.deepStrictEqual(ranTargets(), [chat]);
      });
    });
  });

  describe("compilation_error event", () => {
    it("shows the overlay with the parsed lines", async () => {
      stubHandshakeResponse();
      const showStub = sinon.stub(LiveReload, "showErrorOverlay");

      await Sse.connect();

      Sse.eventSource.listeners.compilation_error({
        data: '[[{"text":"boom","tone":"banner"}]]',
      });

      sinon.assert.calledOnceWithExactly(showStub, [
        [{text: "boom", tone: "banner"}],
      ]);
    });
  });

  describe("compiled event", () => {
    it("takes the compilation error overlay down", async () => {
      stubHandshakeResponse();
      const hideStub = sinon.stub(LiveReload, "hideErrorOverlay");

      await Sse.connect();

      Sse.eventSource.listeners.compiled({data: ""});

      sinon.assert.calledOnceWithExactly(hideStub);
    });
  });

  describe("database_mismatch event", () => {
    it("shows the dev database notice over the page, with the page's token and seal as they are when read", async () => {
      stubHandshakeResponse();
      const mountStub = sinon.stub(DatabaseNotice, "mount");
      sinon.stub(LiveReload, "hideErrorOverlay");

      const originalCsrfToken = globalThis.Hologram.csrfToken;
      const originalPageUserSeal = globalThis.Hologram.pageUserSeal;

      globalThis.Hologram.csrfToken = "page-token";
      globalThis.Hologram.pageUserSeal = "page-seal";

      try {
        await Sse.connect();

        Sse.eventSource.listeners.database_mismatch({data: ""});

        sinon.assert.calledOnce(mountStub);

        const [doc, session] = mountStub.firstCall.args;

        assert.strictEqual(doc, document);
        assert.equal(session.csrfToken(), "page-token");
        assert.equal(session.userSeal(), "page-seal");

        globalThis.Hologram.csrfToken = "token-2";
        globalThis.Hologram.pageUserSeal = "seal-2";

        assert.equal(session.csrfToken(), "token-2");
        assert.equal(session.userSeal(), "seal-2");
      } finally {
        globalThis.Hologram.csrfToken = originalCsrfToken;
        globalThis.Hologram.pageUserSeal = originalPageUserSeal;
      }
    });

    it("has the client take in a refusal of the notice's run", async () => {
      stubHandshakeResponse();
      const mountStub = sinon.stub(DatabaseNotice, "mount");
      sinon.stub(LiveReload, "hideErrorOverlay");

      const takeRefusalStub = sinon
        .stub(Client, "takeRefusal")
        .resolves("resend");

      await Sse.connect();

      Sse.eventSource.listeners.database_mismatch({data: ""});

      const [, session] = mountStub.firstCall.args;
      const response = new Response(null, {status: 403});

      assert.equal(
        await session.takeRefusal(response, "token-1", true, "seal-1"),
        "resend",
      );

      sinon.assert.calledOnceWithExactly(
        takeRefusalStub,
        response,
        "token-1",
        true,
        "seal-1",
      );
    });

    // It comes in place of a compiled event, so a compilation error the code no longer has goes,
    // rather than covering the notice.
    it("takes the compilation error overlay down", async () => {
      stubHandshakeResponse();
      sinon.stub(DatabaseNotice, "mount");
      const hideStub = sinon.stub(LiveReload, "hideErrorOverlay");

      await Sse.connect();

      Sse.eventSource.listeners.database_mismatch({data: ""});

      sinon.assert.calledOnceWithExactly(hideStub);
    });
  });

  describe("css_changed event", () => {
    it("swaps the page's stylesheets with the app's asset paths it carries", async () => {
      stubHandshakeResponse();
      const swapStub = sinon.stub(LiveReload, "swapStylesheets");

      await Sse.connect();

      Sse.eventSource.listeners.css_changed({
        data: '{"assets/app.css":"/assets/app.css"}',
      });

      sinon.assert.calledOnceWithExactly(swapStub, {
        "assets/app.css": "/assets/app.css",
      });
    });
  });

  describe("add_sub_receipts event", () => {
    it("inserts new entries and leaves non-matching entries intact", async () => {
      const adds = Type.list([receiptA]);

      stubHandshakeResponse();

      await Sse.connect();

      SubscriptionReceiptRegistry.entries.set(encodedBindingB, receiptB);

      const serializedAdds = serializedText(adds);

      Sse.eventSource.listeners.add_sub_receipts({data: serializedAdds});

      assert.deepStrictEqual(
        SubscriptionReceiptRegistry.entries.get(encodedBindingA),
        receiptA,
      );

      assert.strictEqual(
        SubscriptionReceiptRegistry.entries.get(encodedBindingB),
        receiptB,
      );
    });

    it("replaces an existing entry when an add carries the same binding", async () => {
      const oldReceiptA = receipt(Type.atom("room_a"), "page", "old-token-a");
      const newReceiptA = receipt(Type.atom("room_a"), "page", "new-token-a");
      const adds = Type.list([newReceiptA]);

      stubHandshakeResponse();

      await Sse.connect();

      SubscriptionReceiptRegistry.entries.set(encodedBindingA, oldReceiptA);

      const serializedAdds = serializedText(adds);

      Sse.eventSource.listeners.add_sub_receipts({data: serializedAdds});

      assert.deepStrictEqual(
        SubscriptionReceiptRegistry.entries.get(encodedBindingA),
        newReceiptA,
      );
    });

    // On a fake clock, as an opened stream sets timers that would outlive the test.
    it("takes the event's id for the last grant heard of", async () => {
      const timers = sinon.useFakeTimers();

      try {
        stubHandshakeResponse({handshakeId: "abc-handshake-id"});

        await Sse.connect();
        Sse.eventSource.onopen({});

        Sse.eventSource.listeners.add_sub_receipts({
          data: serializedText(Type.list([receiptA])),
          lastEventId: "7",
        });

        assert.deepStrictEqual(SubscriptionReceiptRegistry.lastGrant(), {
          handshakeId: "abc-handshake-id",
          id: 7,
        });
      } finally {
        timers.restore();
      }
    });

    it("starts from no grant on a new stream once it opens", async () => {
      const timers = sinon.useFakeTimers();

      try {
        stubHandshakeResponse({handshakeId: "abc-handshake-id"});
        SubscriptionReceiptRegistry.startStream("old-handshake-id");
        SubscriptionReceiptRegistry.lastGrantId = 7;

        await Sse.connect();

        assert.deepStrictEqual(SubscriptionReceiptRegistry.lastGrant(), {
          handshakeId: "old-handshake-id",
          id: 7,
        });

        Sse.eventSource.onopen({});

        assert.deepStrictEqual(SubscriptionReceiptRegistry.lastGrant(), {
          handshakeId: "abc-handshake-id",
          id: 0,
        });
      } finally {
        timers.restore();
      }
    });

    // The page the request brings mounts with what it claimed.
    it("inserts the entries into the claim of a page request on its way", async () => {
      stubHandshakeResponse();

      await Sse.connect();

      const claim = SubscriptionReceiptRegistry.claim();

      Sse.eventSource.listeners.add_sub_receipts({
        data: serializedText(Type.list([receiptA])),
      });

      assert.deepStrictEqual(claim.get(encodedBindingA), receiptA);
    });

    it("is a no-op when the receipts list is empty", async () => {
      stubHandshakeResponse();

      await Sse.connect();

      SubscriptionReceiptRegistry.entries.set(encodedBindingA, receiptA);

      const serializedEmptyList = serializedText(Type.list());

      Sse.eventSource.listeners.add_sub_receipts({
        data: serializedEmptyList,
      });

      assert.strictEqual(
        SubscriptionReceiptRegistry.entries.get(encodedBindingA),
        receiptA,
      );
    });
  });

  describe("drop_sub_receipts event", () => {
    it("purges the named entries from the receipt registry", async () => {
      const dropBindings = Type.list([bindingA]);

      stubHandshakeResponse();

      await Sse.connect();

      SubscriptionReceiptRegistry.entries.set(encodedBindingA, receiptA);
      SubscriptionReceiptRegistry.entries.set(encodedBindingB, receiptB);

      const serializedDropBindings = serializedText(dropBindings);

      Sse.eventSource.listeners.drop_sub_receipts({
        data: serializedDropBindings,
      });

      assert.isFalse(SubscriptionReceiptRegistry.entries.has(encodedBindingA));
      assert.isTrue(SubscriptionReceiptRegistry.entries.has(encodedBindingB));
    });

    it("purges the named entries from the claim of a page request on its way", async () => {
      stubHandshakeResponse();

      await Sse.connect();

      SubscriptionReceiptRegistry.entries.set(encodedBindingA, receiptA);
      SubscriptionReceiptRegistry.entries.set(encodedBindingB, receiptB);

      const claim = SubscriptionReceiptRegistry.claim();

      Sse.eventSource.listeners.drop_sub_receipts({
        data: serializedText(Type.list([bindingA])),
      });

      assert.isFalse(claim.has(encodedBindingA));
      assert.isTrue(claim.has(encodedBindingB));
    });

    it("is a no-op when the keys list is empty", async () => {
      stubHandshakeResponse();

      await Sse.connect();

      SubscriptionReceiptRegistry.entries.set(encodedBindingA, receiptA);

      const serializedEmptyList = serializedText(Type.list());

      Sse.eventSource.listeners.drop_sub_receipts({
        data: serializedEmptyList,
      });

      assert.isTrue(SubscriptionReceiptRegistry.entries.has(encodedBindingA));
    });
  });

  describe("refresh_sub_receipts event", () => {
    const staleReceiptA = receipt(Type.atom("room_a"), "page", "stale-token-a");
    const freshReceiptA = receipt(Type.atom("room_a"), "page", "fresh-token-a");

    it("replaces matching entries with refreshed receipts and leaves non-matching entries intact", async () => {
      const refreshed = Type.list([freshReceiptA]);

      stubHandshakeResponse();

      await Sse.connect();

      SubscriptionReceiptRegistry.entries.set(encodedBindingA, staleReceiptA);
      SubscriptionReceiptRegistry.entries.set(encodedBindingB, receiptB);

      const serializedRefreshed = serializedText(refreshed);

      Sse.eventSource.listeners.refresh_sub_receipts({
        data: serializedRefreshed,
      });

      assert.deepStrictEqual(
        SubscriptionReceiptRegistry.entries.get(encodedBindingA),
        freshReceiptA,
      );

      assert.strictEqual(
        SubscriptionReceiptRegistry.entries.get(encodedBindingB),
        receiptB,
      );
    });

    it("puts the refreshed receipts into the claim of a page request on its way", async () => {
      stubHandshakeResponse();

      await Sse.connect();

      SubscriptionReceiptRegistry.entries.set(encodedBindingA, staleReceiptA);

      const claim = SubscriptionReceiptRegistry.claim();

      Sse.eventSource.listeners.refresh_sub_receipts({
        data: serializedText(Type.list([freshReceiptA])),
      });

      assert.deepStrictEqual(claim.get(encodedBindingA), freshReceiptA);
    });

    // The connection's bindings can hold one a late reply of the left page added after the request.
    it("leaves out of the claim of a page request on its way a refreshed receipt it doesn't hold", async () => {
      stubHandshakeResponse();

      await Sse.connect();

      const claim = SubscriptionReceiptRegistry.claim();

      Sse.eventSource.listeners.refresh_sub_receipts({
        data: serializedText(Type.list([freshReceiptA])),
      });

      assert.isFalse(claim.has(encodedBindingA));
    });

    it("is a no-op when the receipts list is empty", async () => {
      stubHandshakeResponse();

      await Sse.connect();

      SubscriptionReceiptRegistry.entries.set(encodedBindingA, staleReceiptA);

      const serializedEmptyList = serializedText(Type.list());

      Sse.eventSource.listeners.refresh_sub_receipts({
        data: serializedEmptyList,
      });

      assert.strictEqual(
        SubscriptionReceiptRegistry.entries.get(encodedBindingA),
        staleReceiptA,
      );
    });
  });

  describe("reload event", () => {
    it("hands the parsed pages, the page shown, the requested page and the loading page to live reload", async () => {
      stubHandshakeResponse();

      const pageModule = Type.atom("Elixir.MyApp.Page1");
      sinon.stub(MountedPage, "module").returns(pageModule);

      const requestedPageModule = Type.atom("Elixir.MyApp.Page2");

      sinon
        .stub(MountedPage, "requestedPageModule")
        .returns(requestedPageModule);

      const loadingPageModule = Type.atom("Elixir.MyApp.Page3");
      sinon.stub(PageTransition, "loadingPageModule").value(loadingPageModule);

      const handleReloadStub = sinon.stub(LiveReload, "handleReload");

      await Sse.connect();

      Sse.eventSource.listeners.reload({data: '["Elixir.MyApp.Page1"]'});

      sinon.assert.calledOnceWithExactly(
        handleReloadStub,
        ["Elixir.MyApp.Page1"],
        pageModule,
        requestedPageModule,
        loadingPageModule,
      );
    });

    it("hands over all when every tab must reload", async () => {
      stubHandshakeResponse();

      sinon
        .stub(MountedPage, "module")
        .returns(Type.atom("Elixir.MyApp.Page1"));
      const handleReloadStub = sinon.stub(LiveReload, "handleReload");

      await Sse.connect();

      Sse.eventSource.listeners.reload({data: '"all"'});

      sinon.assert.calledOnce(handleReloadStub);
      assert.strictEqual(handleReloadStub.firstCall.args[0], "all");
    });
  });
});
