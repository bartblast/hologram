"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedErrorAsync,
  assertRaisedLater,
  contextFixture,
  defineRuntimeGlobals,
  encodedSubscriptionReceiptKey,
  errorsRaisedLater,
  registerWebApis,
  setDataLayer,
  sinon,
  UUID_REGEX,
  waitForEventLoop,
} from "./support/helpers.mjs";

import ActionLock from "../../assets/js/action_lock.mjs";
import ActionQueue from "../../assets/js/action_queue.mjs";
import App from "../../assets/js/app.mjs";
import AssetPathRegistry from "../../assets/js/asset_path_registry.mjs";
import Batches from "../../assets/js/batches.mjs";
import CallStack from "../../assets/js/erts/call_stack.mjs";
import Client from "../../assets/js/client.mjs";
import ComponentRegistry from "../../assets/js/component_registry.mjs";
import Config from "../../assets/js/config.mjs";
import DataLayer from "../../assets/js/data_layer.mjs";
import Debouncer from "../../assets/js/debouncer.mjs";
import Deserializer from "../../assets/js/deserializer.mjs";
import ERTS from "../../assets/js/erts.mjs";
import ElementRefRegistry from "../../assets/js/element_ref_registry.mjs";
import EventListenerRegistry from "../../assets/js/event_listener_registry.mjs";
import Elixir_Task from "../../assets/js/elixir/task.mjs";
import EventListeners from "../../assets/js/event_listeners.mjs";
import FocusEvent from "../../assets/js/events/focus_event.mjs";
import GlobalRegistry from "../../assets/js/global_registry.mjs";
import Hologram from "../../assets/js/hologram.mjs";
import HologramBoxedError from "../../assets/js/errors/boxed_error.mjs";
import HologramRuntimeError from "../../assets/js/errors/runtime_error.mjs";
import IdentityBroadcast from "../../assets/js/identity_broadcast.mjs";
import IdentityTracker from "../../assets/js/identity_tracker.mjs";
import Interpreter from "../../assets/js/interpreter.mjs";
import LiveReload from "../../assets/js/live_reload.mjs";
import LocalDatabase from "../../assets/js/local_database.mjs";
import MountGate from "../../assets/js/mount_gate.mjs";
import Overlay from "../../assets/js/overlay.mjs";
import Renderer from "../../assets/js/renderer.mjs";
import ScriptRegistry from "../../assets/js/script_registry.mjs";
import Serializer from "../../assets/js/serializer.mjs";
import ServerErrorOverlay from "../../assets/js/server_error_overlay.mjs";
import Sse from "../../assets/js/sse.mjs";
import SyncStream from "../../assets/js/sync_stream.mjs";
import Throttler from "../../assets/js/throttler.mjs";
import Type from "../../assets/js/type.mjs";
import UncaughtErrorOverlay from "../../assets/js/uncaught_error_overlay.mjs";
import Vdom from "../../assets/js/vdom.mjs";

import {defineModule7Fixture} from "./support/fixtures/hologram/module_7.mjs";

defineRuntimeGlobals();
registerWebApis();
defineModule7Fixture();

const cid1 = Type.bitstring("my_component_1");
const cid2 = Type.bitstring("my_component_2");
const module7 = Type.alias("Hologram.Test.Fixtures.Module7");

// Undoes IdentityTracker.init(), so that a test that started the tracker leaves no period behind
// for the next one.
const clearIdentityTracker = () => {
  IdentityTracker.documentPeriod = null;
  IdentityTracker.period = null;
  IdentityTracker.periods = new Set();
  IdentityTracker.tag = null;
};

// The path and query string the address bar shows.
const ownUrl = () => `${window.location.pathname}${window.location.search}`;

// What the snapshot of the given entry is kept under when its page is under the address bar's URL.
const snapshotKeyOf = (historyId) =>
  Hologram.pageSnapshotKey(historyId, ownUrl());

describe("Hologram", () => {
  // The page a test starts with stands under the address bar's URL. The runtime sets the failure
  // handler when the document starts, which runs once per file.
  beforeEach(() => {
    Hologram.isPageAtLocation = true;
    Hologram.isPopstateComing = false;
    Hologram.isSessionSnapshotMoveStarted = true;
    Hologram.pageUrl = ownUrl();

    ScriptRegistry.failureHandler = (digest) =>
      Hologram.handleScriptFailure(digest);
  });

  // A script a test requested keeps its path, which a later test marking the script failed would
  // report the failure with.
  afterEach(() => {
    Hologram.isPageAtLocation = false;
    Hologram.isPopstateComing = false;
    Hologram.isSessionSnapshotMoveStarted = false;
    Hologram.pageUrl = null;

    ScriptRegistry.failureHandler = null;
    ScriptRegistry.paths.clear();
  });

  describe("checkIdentity()", () => {
    let confirmStub, fetchIdentityTagStub, reloadStub;

    beforeEach(() => {
      IdentityTracker.init("1.tag-1");
      confirmStub = sinon.stub(IdentityBroadcast, "confirm");
      fetchIdentityTagStub = sinon.stub(Client, "fetchIdentityTag");
      reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");
    });

    afterEach(() => {
      reloadStub.restore();
      fetchIdentityTagStub.restore();
      confirmStub.restore();
      clearIdentityTracker();
    });

    // A logout in a document loaded after this one, for one.
    it("loads the page afresh when the identity changed", async () => {
      fetchIdentityTagStub.resolves("2.tag-2");

      await Hologram.checkIdentity();

      sinon.assert.calledOnce(reloadStub);
      assert.equal(IdentityTracker.tag, "2.tag-2");
    });

    // A click or a queued command can come back while the check waits for its answer, and see the
    // change first.
    it("loads the page afresh when another response saw the change first", async () => {
      fetchIdentityTagStub.callsFake(async () => {
        IdentityTracker.observe("2.tag-2");
        return "2.tag-2";
      });

      await Hologram.checkIdentity();

      sinon.assert.calledOnce(reloadStub);
    });

    it("leaves the page as it is when the identity is the same", async () => {
      fetchIdentityTagStub.resolves("1.tag-1");

      await Hologram.checkIdentity();

      sinon.assert.notCalled(reloadStub);
    });

    it("has the other tabs told of the tag the answer named", async () => {
      fetchIdentityTagStub.resolves("1.tag-1");

      await Hologram.checkIdentity();

      sinon.assert.calledOnceWithExactly(confirmStub, "1.tag-1", {
        moved: false,
      });
    });

    it("says so when the answer moved the tracker, which posted the tag", async () => {
      fetchIdentityTagStub.resolves("2.tag-2");

      await Hologram.checkIdentity();

      sinon.assert.calledOnceWithExactly(confirmStub, "2.tag-2", {
        moved: true,
      });
    });

    it("tells the other tabs of the tag when another response moved the tracker to it first", async () => {
      fetchIdentityTagStub.callsFake(async () => {
        IdentityTracker.observe("2.tag-2");
        return "2.tag-2";
      });

      await Hologram.checkIdentity();

      sinon.assert.calledOnceWithExactly(confirmStub, "2.tag-2", {
        moved: false,
      });
    });

    // Offline, say.
    it("leaves the page as it is when no answer comes", async () => {
      fetchIdentityTagStub.resolves(null);

      await Hologram.checkIdentity();

      sinon.assert.notCalled(reloadStub);
    });
  });

  describe("defineDataModel()", () => {
    let originalSync;

    // The document's state is stubbed on the document itself, over the one jsdom's prototype gives.
    const stubReadyState = (readyState) =>
      Object.defineProperty(document, "readyState", {
        configurable: true,
        get: () => readyState,
      });

    const runBundle = (define) => {
      globalThis.Hologram.pendingDataModel = define;
      document.dispatchEvent(new CustomEvent("hologram:dataModelLoaded"));
    };

    beforeEach(() => {
      originalSync = globalThis.Hologram.sync;
      delete globalThis.Hologram.sync;
    });

    afterEach(() => {
      delete document.readyState;
      delete globalThis.Hologram.pendingDataModel;
      globalThis.Hologram.sync = originalSync;
    });

    // A build without a data layer, whose runtime sets the constants to null itself.
    it("resolves at once when the runtime set the constants to null", async () => {
      globalThis.Hologram.sync = null;
      globalThis.Hologram.pendingDataModel = sinon.spy();

      await Hologram.defineDataModel();

      assert.isNull(globalThis.Hologram.sync);
      sinon.assert.notCalled(globalThis.Hologram.pendingDataModel);
    });

    it("resolves at once when the constants are set already", async () => {
      const sync = {dataModelDigest: "my_data_model_digest"};
      globalThis.Hologram.sync = sync;

      await Hologram.defineDataModel();

      assert.equal(globalThis.Hologram.sync, sync);
    });

    it("defines the data model from a bundle that ran before the runtime", async () => {
      stubReadyState("interactive");

      const define = sinon.spy((deps) => {
        globalThis.Hologram.sync = {model: {}, type: deps.Type};
      });

      globalThis.Hologram.pendingDataModel = define;

      await Hologram.defineDataModel();

      sinon.assert.calledOnce(define);
      assert.equal(globalThis.Hologram.sync.type, Type);
      assert.isUndefined(globalThis.Hologram.pendingDataModel);
    });

    // A bundle that ran before the document finished loading has left its function behind.
    it("defines the data model from a bundle that ran before, once the document has loaded", async () => {
      stubReadyState("complete");
      globalThis.Hologram.pendingDataModel = () => {
        globalThis.Hologram.sync = {dataModelDigest: "my_data_model_digest"};
      };

      await Hologram.defineDataModel();

      assert.deepStrictEqual(globalThis.Hologram.sync, {
        dataModelDigest: "my_data_model_digest",
      });
    });

    it("waits for a bundle that runs after the runtime", async () => {
      stubReadyState("interactive");

      let isSettled = false;

      const promise = Hologram.defineDataModel().then(() => {
        isSettled = true;
      });

      await waitForEventLoop();

      assert.isFalse(isSettled);
      assert.isUndefined(globalThis.Hologram.sync);

      runBundle((deps) => {
        globalThis.Hologram.sync = {type: deps.Type};
      });

      await promise;

      assert.equal(globalThis.Hologram.sync.type, Type);
      assert.isUndefined(globalThis.Hologram.pendingDataModel);
    });

    it("stops listening once the data model is defined", async () => {
      stubReadyState("interactive");

      const promise = Hologram.defineDataModel();
      runBundle(() => (globalThis.Hologram.sync = {}));
      await promise;

      const define = sinon.spy();
      runBundle(define);
      window.dispatchEvent(new Event("load"));

      sinon.assert.notCalled(define);
    });

    // The bundle could not be fetched, or the document names none.
    it("rejects when the document has loaded without the bundle", async () => {
      stubReadyState("complete");

      try {
        await Hologram.defineDataModel();
        assert.fail("expected a rejection");
      } catch (error) {
        assert.instanceOf(error, HologramRuntimeError);
        assert.equal(error.message, "Failed to load the data model bundle");
      }

      assert.isUndefined(globalThis.Hologram.sync);
    });

    it("rejects when the document finishes loading before the bundle came", async () => {
      stubReadyState("interactive");

      const promise = Hologram.defineDataModel();
      window.dispatchEvent(new Event("load"));

      try {
        await promise;
        assert.fail("expected a rejection");
      } catch (error) {
        assert.instanceOf(error, HologramRuntimeError);
        assert.equal(error.message, "Failed to load the data model bundle");
      }
    });

    it("rejects with the error the bundle's function raises", async () => {
      stubReadyState("interactive");

      const error = new Error("my_error");

      globalThis.Hologram.pendingDataModel = () => {
        throw error;
      };

      try {
        await Hologram.defineDataModel();
        assert.fail("expected a rejection");
      } catch (caught) {
        assert.equal(caught, error);
      }
    });
  });

  // A navigation that fails records its epoch dead for the rest of the session, and every later
  // dispatch stamped with that epoch is dropped. Left in place, a test's failed navigation would
  // decide the outcome of whichever test reuses the epoch next.
  afterEach(() => Hologram.deadEpochs.clear());

  describe("dispatchAction()", () => {
    let clock, executeActionStub;

    beforeEach(() => {
      clock = sinon.useFakeTimers();

      executeActionStub = sinon
        .stub(Hologram, "executeAction")
        .callsFake((_action) => null);
    });

    afterEach(() => {
      clock.restore();
      executeActionStub.restore();
    });

    // The counterpart of the hold covered in loadNewPage(): with no page swap in flight the page
    // on screen is the page the registry answers for, so there is nothing to wait for.
    it("dispatches an action right away when no page swap is in flight", () => {
      Hologram.dispatchAction("my_action", "my_component_1", {a: 1});

      clock.tick(0);

      sinon.assert.calledOnce(executeActionStub);

      const action = executeActionStub.firstCall.args[0];

      assert.deepStrictEqual(
        Erlang_Maps["get/2"](Type.atom("name"), action),
        Type.atom("my_action"),
      );

      assert.deepStrictEqual(
        Erlang_Maps["get/2"](Type.atom("target"), action),
        Type.bitstring("my_component_1"),
      );

      assert.deepStrictEqual(
        Erlang_Maps["get/2"](Type.atom("params"), action),
        Type.map([[Type.atom("a"), Type.integer(1)]]),
      );
    });
  });

  describe("enqueueAction()", () => {
    let clock, executeActionStub, pendingSettles, warnStub;

    const actionNamed = (name, target = cid1) =>
      Type.actionStruct({
        name: Type.atom(name),
        params: Type.map(),
        target: target,
      });

    const action1 = actionNamed("action_1");
    const action2 = actionNamed("action_2");
    const action3 = actionNamed("action_3");
    const otherComponentAction = actionNamed("other_component_action", cid2);

    // A promise a test settles when it chooses to - or the teardown does, so that a component left
    // awaiting in one test is not still awaiting in the next.
    const pendingPromise = () => {
      let settle;

      const promise = new Promise((resolve) => {
        settle = resolve;
      });

      pendingSettles.push(settle);

      return promise;
    };

    beforeEach(() => {
      clock = sinon.useFakeTimers({shouldClearNativeTimers: true});
      ActionQueue.entries = [];
      pendingSettles = [];

      executeActionStub = sinon
        .stub(Hologram, "executeAction")
        .callsFake(() => undefined);

      warnStub = sinon.stub(console, "warn");
    });

    afterEach(async () => {
      pendingSettles.forEach((settle) => settle());
      await clock.tickAsync(0);

      ActionQueue.entries = [];
      Hologram.domEpoch = 0;
      Hologram.registryEpoch = 0;
      Hologram.isMounting = false;
      Hologram.isRendering = false;
      clock.restore();
      sinon.restore();
    });

    // The ordinary case: nothing is in flight, so the action runs on the enqueuer's own stack -
    // which is what keeps a DOM dispatch synchronous.
    it("runs the action at once when nothing is ahead of it", () => {
      Hologram.enqueueAction(action1, 0);

      sinon.assert.calledOnceWithExactly(executeActionStub, action1, 0, 0);
      assert.deepStrictEqual(ActionQueue.entries, []);
    });

    // An action's own code can enqueue the next one before it returns, e.g. by firing an event on
    // the DOM. The walk already on the stack takes it once its parent is done, rather than a nested
    // walk running it in the middle of the parent.
    it("runs an action enqueued by a running action after it", () => {
      const calls = [];

      executeActionStub.callsFake((action) => {
        if (action === action1) {
          Hologram.enqueueAction(action2, 0);
          calls.push("action_1 done");
        } else {
          calls.push("action_2");
        }
      });

      Hologram.enqueueAction(action1, 0);

      assert.deepStrictEqual(calls, ["action_1 done", "action_2"]);
    });

    // The reason the queue exists: the component's next action reads its state, so it must not
    // start before the running one has written it.
    it("waits for a component's asynchronous action before running its next one", async () => {
      executeActionStub.onFirstCall().returns(pendingPromise());

      Hologram.enqueueAction(action1, 0);
      Hologram.enqueueAction(action2, 0);

      sinon.assert.calledOnce(executeActionStub);

      pendingSettles[0]();
      await clock.tickAsync(0);

      sinon.assert.calledTwice(executeActionStub);
      assert.deepStrictEqual(executeActionStub.secondCall.args, [
        action2,
        0,
        0,
      ]);
    });

    // An action never writes another component's struct, so another component has nothing to wait
    // for - and a promise that never settles must not hold the rest of the page.
    it("runs another component's action while one is awaiting", () => {
      executeActionStub.onFirstCall().returns(pendingPromise());

      Hologram.enqueueAction(action1, 0);
      Hologram.enqueueAction(otherComponentAction, 0);

      sinon.assert.calledTwice(executeActionStub);

      assert.deepStrictEqual(executeActionStub.secondCall.args, [
        otherComponentAction,
        0,
        0,
      ]);
    });

    it("keeps a component's later actions behind its awaiting one", () => {
      executeActionStub.onFirstCall().returns(pendingPromise());

      Hologram.enqueueAction(action1, 0);
      Hologram.enqueueAction(action2, 0);
      Hologram.enqueueAction(otherComponentAction, 0);

      sinon.assert.calledTwice(executeActionStub);

      assert.deepStrictEqual(executeActionStub.secondCall.args, [
        otherComponentAction,
        0,
        0,
      ]);

      assert.deepStrictEqual(ActionQueue.entries, [
        {action: action2, epoch: 0, actorKeyChanges: 0, isPushed: false},
      ]);
    });

    // A later entry never overtakes an earlier one for the same component, whatever held the
    // earlier one back.
    it("keeps a component's later actions behind one that was passed over", async () => {
      executeActionStub.onFirstCall().returns(pendingPromise());

      Hologram.enqueueAction(action1, 0);

      Hologram.isRendering = true;
      Hologram.enqueueAction(action2, 0);
      Hologram.enqueueAction(action3, 0);
      Hologram.isRendering = false;

      pendingSettles[0]();
      await clock.tickAsync(0);

      assert.deepStrictEqual(
        executeActionStub.getCalls().map((call) => call.args[0]),
        [action1, action2, action3],
      );
    });

    // The settle of an action awaited on a page that has been left finds the epochs moved on. It
    // still releases its own component, since the wait it ends is its own.
    it("releases the component when its action settles after a navigation", async () => {
      executeActionStub.onFirstCall().returns(pendingPromise());

      Hologram.enqueueAction(action1, 0);

      Hologram.domEpoch = 1;
      Hologram.registryEpoch = 1;

      pendingSettles[0]();
      await clock.tickAsync(0);

      Hologram.enqueueAction(action2, 1);

      sinon.assert.calledTwice(executeActionStub);
      assert.deepStrictEqual(executeActionStub.secondCall.args, [
        action2,
        1,
        0,
      ]);
    });

    // The two sides disagree, so the client is mid-transition: the page the action belongs to is
    // the one being moved to, and it cannot answer until it mounts.
    it("holds the queue while the client is mid-transition", () => {
      Hologram.domEpoch = 1;

      Hologram.enqueueAction(action1, 1);

      sinon.assert.notCalled(executeActionStub);
      sinon.assert.notCalled(warnStub);
      assert.equal(ActionQueue.entries.length, 1);
    });

    it("holds the queue while the page is mounting", () => {
      Hologram.isMounting = true;

      Hologram.enqueueAction(action1, 0);

      sinon.assert.notCalled(executeActionStub);
      assert.equal(ActionQueue.entries.length, 1);
    });

    it("holds the queue while a render is on the stack", () => {
      Hologram.isRendering = true;

      Hologram.enqueueAction(action1, 0);

      sinon.assert.notCalled(executeActionStub);
      assert.equal(ActionQueue.entries.length, 1);
    });

    // The shape a history restoration leaves behind: the registry has moved on while the page the
    // action came from is still on screen, so the page it was aimed at is already gone.
    it("drops an action whose page has been left, with a warning", () => {
      Hologram.registryEpoch = 1;

      Hologram.enqueueAction(action1, 0);

      sinon.assert.notCalled(executeActionStub);
      sinon.assert.calledOnce(warnStub);
      assert.deepStrictEqual(ActionQueue.entries, []);
    });

    // A single focusout flushes every pending slot on the element at once, so a run of several is
    // the ordinary case and they have nothing to do with one another - the same bargain the
    // debouncer makes with the callbacks it flushes.
    it("delivers every action when one raises, and raises the first error", () => {
      const executed = [];

      executeActionStub.callsFake((action) => {
        executed.push(action);

        if (action === action1) {
          throw new Error("action failed");
        }
      });

      Hologram.isRendering = true;
      Hologram.enqueueAction(action1, 0);
      Hologram.enqueueAction(action2, 0);
      Hologram.isRendering = false;

      assert.throws(
        () => Hologram.enqueueAction(action3, 0),
        Error,
        "action failed",
      );

      assert.deepStrictEqual(executed, [action1, action2, action3]);
    });

    // An action that waited to run while someone logged in or out would read, act and render as the
    // new user, so the walk drops it, as it drops one whose page has been left.
    describe("a change of the logged-in user", () => {
      let actorKeyChanges;

      const delayedAction = Type.actionStruct({
        delay: Type.integer(100),
        name: Type.atom("delayed_action"),
        params: Type.map(),
        target: cid1,
      });

      const assertDroppedForUserChange = (action) =>
        sinon.assert.calledWithExactly(
          warnStub,
          "Hologram: dropped an action that was waiting to run when the logged-in user changed:",
          Interpreter.inspect(Erlang_Maps["get/2"](Type.atom("name"), action)),
        );

      beforeEach(() => {
        actorKeyChanges = 0;
        Hologram.dataLayer = {actorKeyChanges: () => actorKeyChanges};
      });

      afterEach(() => {
        Hologram.dataLayer = null;
      });

      it("drops an action stamped before the change and runs one stamped after it", () => {
        Hologram.isRendering = true;
        Hologram.enqueueAction(action1, 0);

        actorKeyChanges = 1;
        Hologram.enqueueAction(action2, 0);
        Hologram.isRendering = false;

        Hologram.enqueueAction(action3, 0);

        assert.deepStrictEqual(
          executeActionStub.getCalls().map((call) => call.args),
          [
            [action2, 0, 1],
            [action3, 0, 1],
          ],
        );

        sinon.assert.calledOnce(warnStub);
        assertDroppedForUserChange(action1);
        assert.deepStrictEqual(ActionQueue.entries, []);
      });

      it("drops an action waiting behind an awaiting one of its component", async () => {
        executeActionStub.onFirstCall().returns(pendingPromise());

        Hologram.enqueueAction(action1, 0);
        Hologram.enqueueAction(action2, 0);

        actorKeyChanges = 1;
        Hologram.enqueueAction(otherComponentAction, 0);

        assertDroppedForUserChange(action2);
        assert.deepStrictEqual(ActionQueue.entries, []);

        pendingSettles[0]();
        await clock.tickAsync(0);

        assert.deepStrictEqual(
          executeActionStub.getCalls().map((call) => call.args[0]),
          [action1, otherComponentAction],
        );
      });

      it("drops a delayed action whose user changed before its timer fired", () => {
        Hologram.scheduleAction(delayedAction, 0);

        actorKeyChanges = 1;
        clock.tick(100);

        sinon.assert.notCalled(executeActionStub);
        assertDroppedForUserChange(delayedAction);
      });

      // The first page saying who the client is isn't a change of user, so what a page script
      // dispatched during boot, before the first mount, still runs.
      it("runs an action dispatched before the first mount took up the user", () => {
        const originalActorKey = LocalDatabase.actorKey;
        const originalActorKeyChanges = LocalDatabase.actorKeyChanges;
        const originalIsActorKeySet = LocalDatabase.isActorKeySet;

        LocalDatabase.isActorKeySet = false;
        LocalDatabase.actorKeyChanges = 0;
        Hologram.dataLayer = {
          actorKeyChanges: () => LocalDatabase.actorKeyChanges,
        };

        try {
          Hologram.dispatchAction("booting_action", "page");

          // What the first mount's ingestMountData does.
          LocalDatabase.actorKey = "user-1";

          clock.tick(0);

          sinon.assert.calledOnce(executeActionStub);
          sinon.assert.notCalled(warnStub);
        } finally {
          LocalDatabase.actorKey = originalActorKey;
          LocalDatabase.actorKeyChanges = originalActorKeyChanges;
          LocalDatabase.isActorKeySet = originalIsActorKeySet;
        }
      });

      it("stamps an entry with no change when the app has no data layer", () => {
        Hologram.dataLayer = null;

        Hologram.isRendering = true;
        Hologram.enqueueAction(action1, 0);

        assert.deepStrictEqual(ActionQueue.entries, [
          {action: action1, epoch: 0, actorKeyChanges: 0, isPushed: false},
        ]);

        Hologram.isRendering = false;
        Hologram.enqueueAction(action2, 0);

        assert.deepStrictEqual(
          executeActionStub.getCalls().map((call) => call.args),
          [
            [action1, 0, 0],
            [action2, 0, 0],
          ],
        );

        sinon.assert.notCalled(warnStub);
      });
    });
  });

  describe("enqueueActionAfterDelay()", () => {
    let scheduleActionStub;

    const action = Type.actionStruct({
      name: Type.atom("my_action"),
      params: Type.map(),
      target: cid1,
    });

    const delayedAction = Type.actionStruct({
      name: Type.atom("my_delayed_action"),
      params: Type.map(),
      target: cid1,
      delay: Type.integer(500),
    });

    beforeEach(() => {
      ActionQueue.entries = [];
      scheduleActionStub = sinon.stub(Hologram, "scheduleAction");
    });

    afterEach(() => {
      ActionQueue.entries = [];
      sinon.restore();
    });

    it("puts an action without a delay on the queue at once", () => {
      Hologram.enqueueActionAfterDelay(action, 3);

      assert.deepStrictEqual(ActionQueue.entries, [
        {action: action, epoch: 3, actorKeyChanges: 0, isPushed: false},
      ]);
      sinon.assert.notCalled(scheduleActionStub);
    });

    // The same timer every other delayed action serves: the queue runs an entry as soon as it can,
    // so a delayed action must not be an entry until its delay has elapsed.
    it("puts an action with a delay through the timer", () => {
      Hologram.enqueueActionAfterDelay(delayedAction, 3);

      sinon.assert.calledOnceWithExactly(
        scheduleActionStub,
        delayedAction,
        3,
        0,
      );
      assert.deepStrictEqual(ActionQueue.entries, []);
    });
  });

  describe("executeAction()", () => {
    let callNamedFunctionStub, flushStub, renderStub;

    const actionFor = (target) =>
      Type.actionStruct({
        name: Type.atom("test_action"),
        params: Type.map(),
        target: target,
      });

    // A data layer that answers the count of changes of the logged-in user the test moves, and
    // does nothing else.
    const dataLayerCounting = (actorKeyChanges) => ({
      actorKeyChanges: actorKeyChanges,
      closeBatch: () => null,
      discardBatch: () => null,
      flush: () => null,
      isRenderedForPreviousUser: false,
      openBatch: () => null,
      rowsChangedSinceRender: () => false,
    });

    beforeEach(() => {
      ComponentRegistry.clear();
      Batches.reset();

      callNamedFunctionStub = sinon
        .stub(Interpreter, "callNamedFunction")
        .callsFake((_module, _fun, _args, _context) =>
          Type.componentStruct({state: Type.map()}),
        );

      // Sending is the queue's own business, specified in batches_test.mjs. Left real, every batch
      // sealed here would go to a fetch that rejects, and the retry that arms would outlive the test.
      flushStub = sinon.stub(Batches, "flush");

      // The result of a dispatch is rendered, which needs a page these tests don't mount.
      renderStub = sinon.stub(Hologram, "render").callsFake(() => null);
    });

    afterEach(() => {
      ActionLock.reset();
      ActionQueue.entries = [];
      ComponentRegistry.clear();
      Batches.reset();
      Hologram.dataLayer = null;
      SyncStream.rowsChangedSinceRender = false;
      sinon.restore();
    });

    // Registered as the last render left it, with its derived fields computed.
    const registered = (cid) => {
      ComponentRegistry.putEntry(
        cid,
        Type.map([
          [Type.atom("module"), module7],
          [Type.atom("struct"), Type.componentStruct({nextAction: Type.nil()})],
        ]),
      );

      ComponentRegistry.putComponentDerived(cid, Type.map());

      return cid;
    };

    // Whatever the action wrote, as a DB verb would leave it on the open batch.
    const writing = (id) =>
      callNamedFunctionStub.callsFake((_module, _fun, _args, _context) => {
        Batches.current().append({
          entity_id: id,
          entity_type: "MyApp.Task",
          op: "delete",
          stamp: 1,
        });

        return Type.componentStruct({state: Type.map()});
      });

    // The registry answers with plain null for a cid it does not hold, and null reaching
    // callNamedFunction faults on reading a module name off it.
    it("raises for a target the registry does not hold", () => {
      assertBoxedError(
        () => Hologram.executeAction(actionFor(Type.bitstring("nonexistent"))),
        "ArgumentError",
        'invalid action target, there is no component with CID: "nonexistent"',
      );
    });

    it("doesn't dispatch to a target the registry does not hold", () => {
      try {
        Hologram.executeAction(actionFor(Type.bitstring("nonexistent")));
      } catch {
        // Asserted on in the case above - what matters here is what didn't run.
      }

      sinon.assert.notCalled(callNamedFunctionStub);
    });

    // A frame can change rows while the render it scheduled waits for an animation frame, and the
    // action reads the derived fields the last render computed.
    it("computes the target's derived fields again first when rows changed since the last render", () => {
      setDataLayer();
      SyncStream.rowsChangedSinceRender = true;

      const refreshStub = sinon.stub(Renderer, "refreshDerived");

      Hologram.executeAction(actionFor(registered(cid1)));

      sinon.assert.calledOnceWithExactly(refreshStub, cid1);
      sinon.assert.callOrder(refreshStub, callNamedFunctionStub);
    });

    it("leaves the target's derived fields as the last render computed them when no rows changed", () => {
      setDataLayer();
      SyncStream.rowsChangedSinceRender = false;

      const refreshStub = sinon.stub(Renderer, "refreshDerived");

      Hologram.executeAction(actionFor(registered(cid1)));

      sinon.assert.notCalled(refreshStub);
    });

    // The registry keeps a component that left the page, and a delayed action can still reach it.
    // No render computes its derived fields after its state or the rows they read change.
    it("computes the target's derived fields again first when the last render didn't reach it", () => {
      const refreshStub = sinon.stub(Renderer, "refreshDerived");

      registered(cid1);
      ComponentRegistry.resetCurrentDerived();

      Hologram.executeAction(actionFor(cid1));

      sinon.assert.calledOnceWithExactly(refreshStub, cid1);
      sinon.assert.callOrder(refreshStub, callNamedFunctionStub);
    });

    it("computes the target's derived fields again first when the render after its last action didn't reach it", () => {
      const refreshStub = sinon.stub(Renderer, "refreshDerived");

      Hologram.executeAction(actionFor(registered(cid1)));
      Hologram.executeAction(actionFor(cid1));

      sinon.assert.calledOnceWithExactly(refreshStub, cid1);
      sinon.assert.callOrder(callNamedFunctionStub, refreshStub);
    });

    it("leaves the target's derived fields as the last render computed them when the render after its last action reached it", () => {
      renderStub.callsFake(() =>
        ComponentRegistry.putComponentDerived(cid1, Type.map()),
      );

      const refreshStub = sinon.stub(Renderer, "refreshDerived");

      Hologram.executeAction(actionFor(registered(cid1)));
      Hologram.executeAction(actionFor(cid1));

      sinon.assert.notCalled(refreshStub);
    });

    describe("after the tab moved to another user", () => {
      let refreshStub;

      beforeEach(() => {
        setDataLayer();
        DataLayer.isRenderedForPreviousUser = true;
        SyncStream.rowsChangedSinceRender = true;

        refreshStub = sinon.stub(Renderer, "refreshDerived");

        renderStub.callsFake(() => {
          DataLayer.isRenderedForPreviousUser = false;
        });
      });

      afterEach(() => {
        DataLayer.isRenderedForPreviousUser = false;
      });

      it("renders the page first, before computing the target's derived fields", () => {
        Hologram.executeAction(actionFor(registered(cid1)));

        sinon.assert.calledTwice(renderStub);

        sinon.assert.callOrder(
          renderStub,
          refreshStub,
          callNamedFunctionStub,
          renderStub,
        );
      });

      it("hands the action the component as that render left it", () => {
        registered(cid1);

        const struct = Type.componentStruct({
          state: Type.map([[Type.atom("a"), Type.integer(1)]]),
        });

        renderStub.onFirstCall().callsFake(() => {
          DataLayer.isRenderedForPreviousUser = false;
          ComponentRegistry.putComponentStruct(cid1, struct);
        });

        Hologram.executeAction(actionFor(cid1));

        assert.strictEqual(
          callNamedFunctionStub.firstCall.args[2].data[2],
          struct,
        );
      });

      it("reaches a target that only the new user's page holds", () => {
        renderStub.onFirstCall().callsFake(() => {
          DataLayer.isRenderedForPreviousUser = false;
          registered(cid1);
        });

        Hologram.executeAction(actionFor(cid1));

        sinon.assert.calledOnce(callNamedFunctionStub);
      });

      it("renders first only once", () => {
        Hologram.executeAction(actionFor(registered(cid1)));
        Hologram.executeAction(actionFor(cid1));

        // Once for the new user, and once for the result of each action.
        sinon.assert.calledThrice(renderStub);
      });

      it("runs the action when the render raises", () => {
        renderStub.onFirstCall().throws(new Error("boom"));

        Hologram.executeAction(actionFor(registered(cid1)));

        sinon.assert.calledOnce(refreshStub);
        sinon.assert.calledOnce(callNamedFunctionStub);
      });

      // Cleared only by a render that finishes.
      it("renders first again before the next action when the render raised", () => {
        renderStub.throws(new Error("boom"));

        registered(cid1);

        assert.throws(() => Hologram.executeAction(actionFor(cid1)), "boom");
        assert.isTrue(DataLayer.isRenderedForPreviousUser);

        renderStub.resetHistory();
        callNamedFunctionStub.resetHistory();

        assert.throws(() => Hologram.executeAction(actionFor(cid1)), "boom");
        sinon.assert.callOrder(renderStub, callNamedFunctionStub);
      });
    });

    // The render of an action's result raises, and the page may be one that the action leaves.
    describe("whose result can't be rendered", () => {
      const nextAction = Type.actionStruct({
        name: Type.atom("the_next_action"),
        params: Type.map(),
        target: cid1,
      });

      let fetchPageStub;

      beforeEach(() => {
        setDataLayer();
        ActionQueue.entries = [];
        fetchPageStub = sinon.stub(Client, "fetchPage");
        registered(cid1);
      });

      afterEach(() => {
        ActionQueue.entries = [];
        DataLayer.isRenderedForPreviousUser = false;
      });

      // Building the next page's path calls the page's module, so only the actions are stubbed.
      const returning = (fields, isAsync) => {
        let isParent = true;

        callNamedFunctionStub.callsFake((module, fun, args, context) => {
          if (fun.value !== "action") {
            return callNamedFunctionStub.wrappedMethod.call(
              Interpreter,
              module,
              fun,
              args,
              context,
            );
          }

          const result = Type.componentStruct(
            isParent ? {state: Type.map(), ...fields} : {state: Type.map()},
          );

          const isPromise = isParent && isAsync;
          isParent = false;

          return isPromise ? Promise.resolve(result) : result;
        });
      };

      const executedActionNames = () =>
        callNamedFunctionStub
          .getCalls()
          .filter((call) => call.args[1].value === "action")
          .map((call) => call.args[2].data[0].value);

      // Answers the error that executing the action raised, or rejected with.
      const execute = async () => {
        try {
          await Hologram.executeAction(actionFor(cid1));
        } catch (error) {
          return error;
        }

        return null;
      };

      for (const isAsync of [false, true]) {
        describe(`${isAsync ? "an asynchronous" : "a synchronous"} action`, () => {
          describe("while the page can't render for the new user", () => {
            const boom = new Error("boom");

            beforeEach(() => {
              DataLayer.isRenderedForPreviousUser = true;

              // The render before the action and the one of its result.
              renderStub.onCall(0).throws(boom);
              renderStub.onCall(1).throws(boom);
            });

            it("raises the error", async () => {
              returning({}, isAsync);

              assert.strictEqual(await execute(), boom);
              assert.isTrue(DataLayer.isRenderedForPreviousUser);
            });

            it("sends the action's writes", async () => {
              returning({}, isAsync);

              assert.strictEqual(await execute(), boom);
              sinon.assert.calledOnce(flushStub);
            });

            it("runs the next action", async () => {
              returning({nextAction}, isAsync);

              assert.strictEqual(await execute(), boom);
              await waitForEventLoop();

              assert.deepStrictEqual(executedActionNames(), [
                "test_action",
                "the_next_action",
              ]);
            });

            it("goes to the next page", async () => {
              returning({nextPage: module7}, isAsync);

              assert.strictEqual(await execute(), boom);
              sinon.assert.calledOnce(fetchPageStub);
            });
          });

          // With the tab on the user it was on, or moved to one the page rendered for.
          for (const hasMoved of [false, true]) {
            it(`stops when the page ${hasMoved ? "rendered for the new user before the action" : "is the same user's"}`, async () => {
              const boom = new Error("boom");

              DataLayer.isRenderedForPreviousUser = hasMoved;

              if (hasMoved) {
                renderStub.onCall(0).callsFake(() => {
                  DataLayer.isRenderedForPreviousUser = false;
                });
              }

              renderStub.onCall(hasMoved ? 1 : 0).throws(boom);

              returning({nextAction, nextPage: module7}, isAsync);

              assert.strictEqual(await execute(), boom);
              await waitForEventLoop();

              assert.deepStrictEqual(executedActionNames(), ["test_action"]);
              sinon.assert.notCalled(fetchPageStub);
              sinon.assert.calledOnce(flushStub);
            });
          }
        });
      }
    });

    it("doesn't render before an action when the tab hasn't moved to another user", () => {
      setDataLayer();

      Hologram.executeAction(actionFor(registered(cid1)));

      sinon.assert.calledOnce(renderStub);
      sinon.assert.callOrder(callNamedFunctionStub, renderStub);
    });

    it("dispatches to a registered target", () => {
      ComponentRegistry.putEntry(
        cid1,
        Type.map([
          [Type.atom("module"), module7],
          [Type.atom("struct"), Type.componentStruct({nextAction: Type.nil()})],
        ]),
      );

      Hologram.executeAction(actionFor(cid1));

      sinon.assert.calledOnce(callNamedFunctionStub);
      sinon.assert.calledOnce(renderStub);

      assert.deepStrictEqual(callNamedFunctionStub.firstCall.args[0], module7);

      assert.deepStrictEqual(
        callNamedFunctionStub.firstCall.args[1],
        Type.atom("action"),
      );
    });

    describe("the action's batch", () => {
      beforeEach(() => {
        setDataLayer();
      });

      afterEach(() => {
        Hologram.dataLayer = null;
      });

      it("seals what the action wrote, taking the first sequence number", () => {
        writing("t1");

        Hologram.executeAction(actionFor(registered(cid1)));

        assert.equal(Batches.pending.length, 1);
        assert.equal(Batches.pending[0].seq, 1);
        assert.equal(Batches.pending[0].target, cid1);
      });

      it("gives a second action a batch and a number of its own", () => {
        writing("t1");
        Hologram.executeAction(actionFor(registered(cid1)));

        writing("t2");
        Hologram.executeAction(actionFor(cid1));

        assert.deepStrictEqual(
          Batches.pending.map((batch) => batch.seq),
          [1, 2],
        );
      });

      it("leaves nothing pending for an action that wrote nothing", () => {
        Hologram.executeAction(actionFor(registered(cid1)));

        assert.deepStrictEqual(Batches.pending, []);
        assert.isNull(Batches.current());
      });

      it("closes the batch before the render, so one frame shows both", () => {
        writing("t1");

        renderStub.callsFake(() => {
          assert.equal(Batches.pending.length, 1);

          return null;
        });

        Hologram.executeAction(actionFor(registered(cid1)));

        sinon.assert.calledOnce(renderStub);
      });

      // What binds the ORDER is the call sequence: the screen must not wait on the network.
      it("ships the batch after the render, not before it", () => {
        writing("t1");

        Hologram.executeAction(actionFor(registered(cid1)));

        sinon.assert.callOrder(renderStub, flushStub);
      });

      it("sends the action's writes when the render of its result raises", () => {
        writing("t1");
        renderStub.throws(new Error("boom"));

        assert.throw(
          () => Hologram.executeAction(actionFor(registered(cid1))),
          "boom",
        );

        assert.equal(Batches.pending.length, 1);
        sinon.assert.calledOnce(flushStub);
      });

      it("sends the action's writes when something before the render raises", () => {
        writing("t1");
        registered(cid1);

        sinon
          .stub(ComponentRegistry, "putComponentStruct")
          .throws(new Error("boom"));

        assert.throw(() => Hologram.executeAction(actionFor(cid1)), "boom");

        assert.equal(Batches.pending.length, 1);
        sinon.assert.calledOnce(flushStub);
        sinon.assert.notCalled(renderStub);
      });

      it("takes back what an action wrote before it raised", () => {
        callNamedFunctionStub.callsFake(() => {
          Batches.current().append({
            entity_id: "t1",
            entity_type: "MyApp.Task",
            op: "delete",
            stamp: 1,
          });

          throw new Error("boom");
        });

        assert.throw(
          () => Hologram.executeAction(actionFor(registered(cid1))),
          "boom",
        );

        assert.deepStrictEqual(Batches.pending, []);
        assert.isNull(Batches.current());
        assert.isFalse(Overlay.names("MyApp.Task", "t1"));
      });

      it("seals an async action's batch when its promise resolves", async () => {
        callNamedFunctionStub.callsFake(() => {
          Batches.current().append({
            entity_id: "t1",
            entity_type: "MyApp.Task",
            op: "delete",
            stamp: 1,
          });

          return Promise.resolve(Type.componentStruct({state: Type.map()}));
        });

        Hologram.executeAction(actionFor(registered(cid1)));

        assert.deepStrictEqual(Batches.pending, []);

        await waitForEventLoop();

        assert.equal(Batches.pending.length, 1);
      });

      // The result is dropped with the page it belongs to, but the writes are not the page's.
      it("seals an async action's batch when its page has been left before it resolves", async () => {
        let settle;

        callNamedFunctionStub.callsFake(() => {
          Batches.current().append({
            entity_id: "t1",
            entity_type: "MyApp.Task",
            op: "delete",
            stamp: 1,
          });

          return new Promise((resolve) => (settle = resolve));
        });

        sinon.stub(console, "warn");

        const promise = Hologram.executeAction(actionFor(registered(cid1)), 0);

        Hologram.domEpoch = 1;
        Hologram.registryEpoch = 1;

        try {
          settle(Type.componentStruct({state: Type.map()}));
          await promise;

          assert.equal(Batches.pending.length, 1);
          assert.isNull(Batches.current());
          sinon.assert.notCalled(renderStub);
        } finally {
          Hologram.domEpoch = 0;
          Hologram.registryEpoch = 0;
        }
      });

      it("sends an async action's writes when its page has been left before it resolves", async () => {
        let settle;

        callNamedFunctionStub.callsFake(() => {
          Batches.current().append({
            entity_id: "t1",
            entity_type: "MyApp.Task",
            op: "delete",
            stamp: 1,
          });

          return new Promise((resolve) => (settle = resolve));
        });

        sinon.stub(console, "warn");

        const promise = Hologram.executeAction(actionFor(registered(cid1)), 0);

        Hologram.domEpoch = 1;
        Hologram.registryEpoch = 1;

        try {
          settle(Type.componentStruct({state: Type.map()}));
          await promise;

          sinon.assert.calledOnce(flushStub);
        } finally {
          Hologram.domEpoch = 0;
          Hologram.registryEpoch = 0;
        }
      });

      it("takes back what an async action wrote before it rejected", async () => {
        callNamedFunctionStub.callsFake(() => {
          Batches.current().append({
            entity_id: "t1",
            entity_type: "MyApp.Task",
            op: "delete",
            stamp: 1,
          });

          return Promise.reject(new Error("boom"));
        });

        Hologram.executeAction(actionFor(registered(cid1)));

        await waitForEventLoop();

        assert.deepStrictEqual(Batches.pending, []);
        assert.isFalse(Overlay.names("MyApp.Task", "t1"));
      });

      // The compiler emits an async function for any action that awaits a task, and such an action
      // gives way at every await of its code, not only at Task.await/1. The data layer has one slot
      // for the batch of the action running, so what keeps each action's writes in its own batch
      // is that no other action runs inside it until it stops at Task.await/1 (see ActionLock).
      // The real Task.await/1 and a real compiled case are called here rather than imitated, since
      // they are where an action gives way. Issue #1862 lists the cases.
      describe("across the pauses of waiting code", () => {
        // What the encoder emits around a case in waiting code: an await that settles within
        // microtasks, during which other code may run.
        const pause = () =>
          Interpreter.asyncCase(
            Type.atom("ok"),
            [
              {
                match: Type.atom("ok"),
                guards: [],
                body: async (_context) => Type.atom("ok"),
              },
            ],
            contextFixture(),
          );

        const write = (id) =>
          Batches.current().append({
            entity_id: id,
            entity_type: "MyApp.Task",
            op: "delete",
            stamp: 1,
          });

        const awaitTask = (promise) =>
          Elixir_Task["await/1"](ERTS.registerPromise(promise));

        const pendingTask = () => {
          let fail, settle;

          const promise = new Promise((resolve, reject) => {
            settle = resolve;
            fail = reject;
          });

          return {fail, promise, settle};
        };

        const actionNamed = (name, target) =>
          Type.actionStruct({
            name: Type.atom(name),
            params: Type.map(),
            target: target,
          });

        const result = () => Type.componentStruct({state: Type.map()});

        // Runs each action's body by the action's name.
        const running = (bodies) =>
          callNamedFunctionStub.callsFake((_module, _fun, args, _context) =>
            bodies[args.data[0].value](),
          );

        const callsOf = (name) =>
          callNamedFunctionStub
            .getCalls()
            .filter((call) => call.args[2].data[0].value === name).length;

        const pending = () =>
          Batches.pending.map((batch) => [
            batch.target,
            batch.writes.map((write) => write.entity_id),
          ]);

        beforeEach(() => {
          ActionQueue.entries = [];
          registered(cid1);
          registered(cid2);
        });

        it("keeps another component's action out while one pauses at a case", async () => {
          running({
            a: async () => {
              write("a1");
              await pause();
              write("a2");

              return result();
            },
            b: () => {
              write("b1");

              return result();
            },
          });

          Hologram.enqueueAction(actionNamed("a", cid1));
          Hologram.enqueueAction(actionNamed("b", cid2));

          assert.equal(callsOf("b"), 0);

          await waitForEventLoop();

          assert.deepStrictEqual(pending(), [
            [cid1, ["a1", "a2"]],
            [cid2, ["b1"]],
          ]);
        });

        it("runs another component's action once the one ahead of it stops at Task.await/1", async () => {
          const task = pendingTask();

          running({
            a: async () => {
              write("a1");
              await awaitTask(task.promise);
              write("a2");

              return result();
            },
            b: () => {
              write("b1");

              return result();
            },
          });

          Hologram.enqueueAction(actionNamed("a", cid1));
          Hologram.enqueueAction(actionNamed("b", cid2));

          await waitForEventLoop();

          assert.equal(callsOf("b"), 1);

          task.settle("done");
          await waitForEventLoop();

          assert.deepStrictEqual(pending(), [
            [cid2, ["b1"]],
            [cid1, ["a1", "a2"]],
          ]);
        });

        // The walk that ran a synchronous action goes on by itself.
        it("runs the queue no extra time for a synchronous action", () => {
          running({b: () => result()});

          const queueing = sinon.spy(globalThis, "queueMicrotask");

          Hologram.enqueueAction(actionNamed("b", cid2));

          sinon.assert.notCalled(queueing);
          assert.isFalse(ActionLock.isHeld());
        });

        // Case 1.
        it("keeps two actions awaiting one task on their own batches", async () => {
          const task = pendingTask();

          const awaiting = (first, second) => async () => {
            write(first);
            await awaitTask(task.promise);
            write(second);

            return result();
          };

          running({a: awaiting("a1", "a2"), b: awaiting("b1", "b2")});

          Hologram.enqueueAction(actionNamed("a", cid1));
          Hologram.enqueueAction(actionNamed("b", cid2));

          await waitForEventLoop();

          task.settle("done");
          await waitForEventLoop();

          assert.deepStrictEqual(pending(), [
            [cid1, ["a1", "a2"]],
            [cid2, ["b1", "b2"]],
          ]);

          assert.isNull(Batches.current());
          assert.isFalse(ActionLock.isHeld());
        });

        it("keeps two actions that pause at a case on their own batches", async () => {
          const pausing = (first, second) => async () => {
            await pause();
            write(first);
            await pause();
            write(second);

            return result();
          };

          running({a: pausing("a1", "a2"), b: pausing("b1", "b2")});

          Hologram.enqueueAction(actionNamed("a", cid1));
          Hologram.enqueueAction(actionNamed("b", cid2));

          await waitForEventLoop();

          assert.deepStrictEqual(pending(), [
            [cid1, ["a1", "a2"]],
            [cid2, ["b1", "b2"]],
          ]);
        });

        // Case 2.
        it("sends the writes of an action that returned and none of one that raised, when both pause at a case", async () => {
          const boom = new Error("boom");
          let wroteB1 = false;

          running({
            a: async () => {
              await pause();
              write("a1");
              await pause();

              return result();
            },
            b: async () => {
              await pause();
              write("b1");
              wroteB1 = true;
              await pause();

              throw boom;
            },
          });

          const raised = [];
          const onRejection = (error) => raised.push(error);
          process.on("unhandledRejection", onRejection);

          try {
            Hologram.enqueueAction(actionNamed("a", cid1));
            Hologram.enqueueAction(actionNamed("b", cid2));

            await waitForEventLoop();
          } finally {
            process.off("unhandledRejection", onRejection);
          }

          assert.isTrue(wroteB1);
          assert.isNotEmpty(raised);
          assert.isTrue(raised.every((error) => error === boom));
          assert.deepStrictEqual(pending(), [[cid1, ["a1"]]]);
          assert.isFalse(Overlay.names("MyApp.Task", "b1"));
        });

        // Case 3.
        it("keeps the write of an action that resumes after another user signed in off that user's batch", async () => {
          const prevActorKey = LocalDatabase.actorKey;
          const prevActorKeyChanges = LocalDatabase.actorKeyChanges;
          const prevIsActorKeySet = LocalDatabase.isActorKeySet;

          const opening = sinon.spy(Batches, "open");
          sinon.stub(console, "warn");

          const taskA = pendingTask();

          running({
            a: async () => {
              write("a1");
              await awaitTask(taskA.promise);
              write("a2");

              return result();
            },
            b: async () => {
              write("b1");
              await pause();
              write("b2");

              return result();
            },
          });

          try {
            LocalDatabase.actorKey = "user_1";

            Hologram.enqueueAction(actionNamed("a", cid1));
            await waitForEventLoop();

            LocalDatabase.actorKey = "user_2";

            // User 2's action starts as A comes back.
            taskA.settle("done");
            Hologram.enqueueAction(actionNamed("b", cid2));
            await waitForEventLoop();

            assert.deepStrictEqual(
              opening.returnValues.map((batch) => [
                batch.actorKey,
                batch.writes.map((write) => write.entity_id),
              ]),
              [
                ["user_1", ["a1", "a2"]],
                ["user_2", ["b1", "b2"]],
              ],
            );
          } finally {
            LocalDatabase.actorKey = prevActorKey;
            LocalDatabase.actorKeyChanges = prevActorKeyChanges;
            LocalDatabase.isActorKeySet = prevIsActorKeySet;
          }
        });

        // Case 4: a callback that awaits a task, called by code that can't wait for it, which
        // raises the can't-wait error.
        describe("a callback given up on after it stopped at Task.await/1", () => {
          let callbackWrote, task;

          const callback = () =>
            Type.anonymousFunction(
              0,
              [
                {
                  params: (_context) => [],
                  guards: [],
                  body: async (_context) => {
                    await awaitTask(task.promise);

                    callbackWrote = true;
                    write("late");

                    return Type.atom("ok");
                  },
                },
              ],
              contextFixture(),
            );

          beforeEach(() => {
            callbackWrote = false;
            task = pendingTask();
          });

          it("leaves the action that raised with nothing sent, and never resumes", async () => {
            running({
              a: () => {
                write("a1");
                Interpreter.callAnonymousFunctionSync(callback(), []);

                return result();
              },
            });

            assert.throw(
              () => Hologram.enqueueAction(actionNamed("a", cid1)),
              "awaits a task with Task.await/1",
            );

            task.settle("done");
            await waitForEventLoop();

            assert.deepStrictEqual(Batches.pending, []);
            assert.isNull(Batches.current());
            assert.isFalse(ActionLock.isHeld());
            assert.isFalse(callbackWrote);
          });

          it("leaves the action that rescued the error running on its own batch, and never resumes", async () => {
            running({
              a: () => {
                write("a1");

                try {
                  Interpreter.callAnonymousFunctionSync(callback(), []);
                } catch {
                  write("a2");
                }

                return result();
              },
              b: () => {
                write("b1");

                return result();
              },
            });

            Hologram.enqueueAction(actionNamed("a", cid1));
            Hologram.enqueueAction(actionNamed("b", cid2));

            task.settle("done");
            await waitForEventLoop();

            assert.deepStrictEqual(pending(), [
              [cid1, ["a1", "a2"]],
              [cid2, ["b1"]],
            ]);

            assert.equal(callsOf("b"), 1);
            assert.isNull(Batches.current());
            assert.isFalse(ActionLock.isHeld());
            assert.isFalse(callbackWrote);
          });
        });

        // A script that dispatches an action and then, in the same run, calls code that raises
        // the can't-wait error. Giving up the action's stop too would leave it holding the lock
        // for good, and no action would run again.
        it("resumes an action that stopped before a callback was given up on in the same run", async () => {
          const taskA = pendingTask();
          const callbackTask = pendingTask();

          running({
            a: async () => {
              write("a1");
              await awaitTask(taskA.promise);
              write("a2");

              return result();
            },
            b: () => {
              write("b1");

              return result();
            },
          });

          const waiting = Type.anonymousFunction(
            0,
            [
              {
                params: (_context) => [],
                guards: [],
                body: async (_context) => awaitTask(callbackTask.promise),
              },
            ],
            contextFixture(),
          );

          Hologram.enqueueAction(actionNamed("a", cid1));

          assert.throw(
            () => Interpreter.callAnonymousFunctionSync(waiting, []),
            "awaits a task with Task.await/1",
          );

          await waitForEventLoop();

          taskA.settle("done");
          callbackTask.settle("done");
          await waitForEventLoop();

          Hologram.enqueueAction(actionNamed("b", cid2));

          assert.deepStrictEqual(pending(), [
            [cid1, ["a1", "a2"]],
            [cid2, ["b1"]],
          ]);

          assert.isFalse(ActionLock.isHeld());
        });

        // The other action ends while this one's task is settled but the lock isn't back yet.
        it("resumes an action whose task settled while another one paused at a case, once that one ends", async () => {
          const taskA = pendingTask();
          const taskB = pendingTask();

          running({
            a: async () => {
              write("a1");
              await awaitTask(taskA.promise);
              write("a2");

              return result();
            },
            b: async () => {
              await awaitTask(taskB.promise);
              write("b1");
              await pause();
              await pause();
              write("b2");

              return result();
            },
          });

          Hologram.enqueueAction(actionNamed("a", cid1));
          Hologram.enqueueAction(actionNamed("b", cid2));
          await waitForEventLoop();

          taskB.settle("done");
          taskA.settle("done");
          await waitForEventLoop();

          assert.deepStrictEqual(pending(), [
            [cid2, ["b1", "b2"]],
            [cid1, ["a1", "a2"]],
          ]);
        });

        // The result is dropped with the page, but the action's own batch is sealed, not the one of
        // the action that stopped at Task.await/1 meanwhile.
        it("seals the batch of an action whose page has been left, while another one is away", async () => {
          const taskA = pendingTask();
          const taskB = pendingTask();

          running({
            a: async () => {
              write("a1");
              await awaitTask(taskA.promise);
              write("a2");

              return result();
            },
            b: async () => {
              write("b1");
              await awaitTask(taskB.promise);
              write("b2");

              return result();
            },
          });

          sinon.stub(console, "warn");

          Hologram.enqueueAction(actionNamed("a", cid1));
          Hologram.enqueueAction(actionNamed("b", cid2));
          await waitForEventLoop();

          Hologram.domEpoch = 1;
          Hologram.registryEpoch = 1;

          try {
            taskA.settle("done");
            await waitForEventLoop();

            assert.deepStrictEqual(pending(), [[cid1, ["a1", "a2"]]]);
            assert.isNull(Batches.current());

            taskB.settle("done");
            await waitForEventLoop();

            assert.deepStrictEqual(pending(), [
              [cid1, ["a1", "a2"]],
              [cid2, ["b1", "b2"]],
            ]);

            sinon.assert.notCalled(renderStub);
          } finally {
            Hologram.domEpoch = 0;
            Hologram.registryEpoch = 0;
          }
        });

        // So that what the action writes while it handles the error goes into its own batch.
        it("resumes an action whose task failed on its own batch", async () => {
          const taskA = pendingTask();
          const taskB = pendingTask();

          running({
            a: async () => {
              write("a1");

              try {
                await awaitTask(taskA.promise);
              } catch {
                write("a2");
              }

              return result();
            },
            b: async () => {
              write("b1");
              await awaitTask(taskB.promise);
              write("b2");

              return result();
            },
          });

          Hologram.enqueueAction(actionNamed("a", cid1));
          Hologram.enqueueAction(actionNamed("b", cid2));
          await waitForEventLoop();

          taskA.fail(new Error("boom"));
          await waitForEventLoop();

          taskB.settle("done");
          await waitForEventLoop();

          assert.deepStrictEqual(pending(), [
            [cid1, ["a1", "a2"]],
            [cid2, ["b1", "b2"]],
          ]);
        });
      });

      // An app without a data model has no batch to open: the action runs and writes nothing down.
      it("opens no batch without a data layer", () => {
        const opening = sinon.spy(Batches, "open");
        Hologram.dataLayer = null;

        Hologram.executeAction(actionFor(registered(cid1)));

        sinon.assert.calledOnce(callNamedFunctionStub);
        sinon.assert.notCalled(opening);
        assert.deepStrictEqual(Batches.pending, []);
      });
    });

    it("returns nothing for a synchronous action", () => {
      ComponentRegistry.putEntry(
        cid1,
        Type.map([
          [Type.atom("module"), module7],
          [Type.atom("struct"), Type.componentStruct({nextAction: Type.nil()})],
        ]),
      );

      assert.isUndefined(Hologram.executeAction(actionFor(cid1)));
    });

    // What the promise settles on is the commit, not the action's own return: a caller waiting on
    // it reads the state the action wrote.
    it("returns a promise that settles once an asynchronous action's result is processed", async () => {
      ComponentRegistry.putEntry(
        cid1,
        Type.map([
          [Type.atom("module"), module7],
          [Type.atom("struct"), Type.componentStruct({nextAction: Type.nil()})],
        ]),
      );

      callNamedFunctionStub.callsFake((_module, _fun, _args, _context) =>
        Promise.resolve(
          Type.componentStruct({nextAction: Type.nil(), state: Type.map()}),
        ),
      );

      const result = Hologram.executeAction(actionFor(cid1));

      assert.instanceOf(result, Promise);
      sinon.assert.notCalled(renderStub);

      await result;

      sinon.assert.calledOnce(renderStub);
    });

    // The next command, the next action and the next page all come after the check, so an action
    // that fails it sends, queues and navigates nothing.
    it("raises for state a synchronous action put without declaring it", () => {
      const struct = Type.componentStruct({nextAction: Type.nil()});

      ComponentRegistry.putEntry(
        cid1,
        Type.map([
          [Type.atom("module"), module7],
          [Type.atom("struct"), struct],
        ]),
      );

      ActionQueue.entries = [];

      const sendCommandStub = sinon
        .stub(Client, "sendCommand")
        .callsFake(() => null);

      callNamedFunctionStub.callsFake((_module, _fun, _args, _context) =>
        Type.componentStruct({
          nextAction: Type.actionStruct({
            name: Type.atom("the_next_action"),
            params: Type.map(),
            target: cid1,
          }),
          nextCommand: Type.commandStruct({
            name: Type.atom("the_next_command"),
            params: Type.map(),
            target: cid1,
          }),
          nextPage: module7,
          state: Type.map([[Type.atom("undeclared"), Type.integer(1)]]),
        }),
      );

      assertBoxedError(
        () => Hologram.executeAction(actionFor(cid1)),
        "Hologram.StateError",
        'state "undeclared" isn\'t declared in "Hologram.Test.Fixtures.Module7", but action :test_action put it - declare it with state/2 or state/3',
      );

      assert.deepStrictEqual(
        ComponentRegistry.getComponentStruct(cid1),
        struct,
      );

      assert.deepStrictEqual(ActionQueue.entries, []);
      sinon.assert.notCalled(sendCommandStub);
      sinon.assert.notCalled(renderStub);
    });

    it("waits for the store before leaving for a next page the server answers with no page", async () => {
      const fetchPageStub = sinon.stub(Client, "fetchPage");
      const navigating = sinon.stub(Hologram, "navigateBrowserTo");
      let record;

      ComponentRegistry.putEntry(
        cid1,
        Type.map([
          [Type.atom("module"), module7],
          [Type.atom("struct"), Type.componentStruct({nextAction: Type.nil()})],
        ]),
      );

      // Only the action is stubbed: building the next page's path calls the page's module.
      callNamedFunctionStub.callsFake((module, fun, args, context) =>
        fun.value === "action"
          ? Type.componentStruct({nextPage: module7})
          : callNamedFunctionStub.wrappedMethod.call(
              Interpreter,
              module,
              fun,
              args,
              context,
            ),
      );

      try {
        Hologram.executeAction(actionFor(cid1));

        const [_toParam, _onSuccess, onNotPage] = fetchPageStub.firstCall.args;

        Hologram.dataLayer = {
          saved: () =>
            new Promise((resolve) => {
              record = resolve;
            }),
          stopped: () => false,
        };

        onNotPage();
        await waitForEventLoop();

        sinon.assert.notCalled(navigating);

        record();
        await waitForEventLoop();

        sinon.assert.calledOnce(navigating);
      } finally {
        Hologram.dataLayer = null;
        navigating.restore();
        fetchPageStub.restore();
      }
    });

    it("raises for state an asynchronous action put without declaring it", async () => {
      const struct = Type.componentStruct({nextAction: Type.nil()});

      ComponentRegistry.putEntry(
        cid1,
        Type.map([
          [Type.atom("module"), module7],
          [Type.atom("struct"), struct],
        ]),
      );

      callNamedFunctionStub.callsFake((_module, _fun, _args, _context) =>
        Promise.resolve(
          Type.componentStruct({
            state: Type.map([[Type.atom("undeclared"), Type.integer(1)]]),
          }),
        ),
      );

      await assertBoxedErrorAsync(
        () => Hologram.executeAction(actionFor(cid1)),
        "Hologram.StateError",
        'state "undeclared" isn\'t declared in "Hologram.Test.Fixtures.Module7", but action :test_action put it - declare it with state/2 or state/3',
      );

      assert.deepStrictEqual(
        ComponentRegistry.getComponentStruct(cid1),
        struct,
      );
      sinon.assert.notCalled(renderStub);
    });

    // A next action is a continuation of the one that produced it, so it belongs to the same page
    // - which is not necessarily the page current by the time it is scheduled, since the parent
    // may have been asynchronous. One with no delay runs before the browser paints, so that two
    // components a chain changes are never painted disagreeing: the browser paints between tasks,
    // so these tests check that it runs with the fake clock never ticked.
    describe("next action", () => {
      let clock, scheduleActionStub;

      const delayedNextActionStruct = Type.actionStruct({
        name: Type.atom("the_delayed_next_action"),
        params: Type.map(),
        target: cid1,
        delay: Type.integer(5),
      });

      const nextActionStruct = Type.actionStruct({
        name: Type.atom("the_next_action"),
        params: Type.map(),
        target: cid1,
      });

      const resultWith = (nextAction) =>
        Type.componentStruct({nextAction: nextAction, state: Type.map()});

      const executedActionNames = () =>
        callNamedFunctionStub.getCalls().map((call) => call.args[2].data[0]);

      beforeEach(() => {
        // The fake clock would hold a microtask until it ticks, and a zero-delay next action runs
        // on one when its parent is asynchronous.
        clock = sinon.useFakeTimers({
          shouldClearNativeTimers: true,
          toNotFake: ["queueMicrotask"],
        });

        ActionQueue.entries = [];

        ComponentRegistry.putEntry(
          cid1,
          Type.map([
            [Type.atom("module"), module7],
            [
              Type.atom("struct"),
              Type.componentStruct({nextAction: Type.nil()}),
            ],
          ]),
        );

        // Only the parent puts a next action, so a next action that runs ends the chain.
        callNamedFunctionStub.callsFake((_module, _fun, _args, _context) =>
          resultWith(Type.nil()),
        );

        scheduleActionStub = sinon
          .stub(Hologram, "scheduleAction")
          .callsFake((_action, _epoch) => null);
      });

      afterEach(async () => {
        // Lets a walk the microtask started finish before the next test.
        await Promise.resolve();

        ActionQueue.entries = [];
        clock.restore();
      });

      // Reading the epoch afresh at this point would stamp the next action with whatever page the
      // client has reached by the time its timer fires, which is how a delayed continuation would
      // land on a page that never produced it.
      it("a delayed next action does not take the epoch current when it is scheduled", () => {
        callNamedFunctionStub
          .onFirstCall()
          .returns(resultWith(delayedNextActionStruct));

        Hologram.domEpoch = 3;
        Hologram.registryEpoch = 3;

        try {
          Hologram.executeAction(actionFor(cid1), 1);

          sinon.assert.calledOnceWithExactly(
            scheduleActionStub,
            delayedNextActionStruct,
            1,
            0,
          );
        } finally {
          Hologram.domEpoch = 0;
          Hologram.registryEpoch = 0;
        }
      });

      // A delay is a request to wait, so the browser may paint before the action runs.
      it("a delayed next action goes on a timer with its parent's epoch", () => {
        callNamedFunctionStub
          .onFirstCall()
          .returns(resultWith(delayedNextActionStruct));

        Hologram.executeAction(actionFor(cid1), 7);

        sinon.assert.calledOnceWithExactly(
          scheduleActionStub,
          delayedNextActionStruct,
          7,
          0,
        );

        assert.deepStrictEqual(ActionQueue.entries, []);
      });

      // A parent that was awaiting while someone logged in or out doesn't hand its next action to
      // the new user: the next action carries the parent's count, and the queue drops it.
      it("a delayed next action inherits its parent's count of changes of the logged-in user", async () => {
        let actorKeyChanges = 0;
        Hologram.dataLayer = dataLayerCounting(() => actorKeyChanges);

        let settle;

        callNamedFunctionStub
          .onFirstCall()
          .returns(new Promise((resolve) => (settle = resolve)));

        const result = Hologram.executeAction(actionFor(cid1), 7);

        actorKeyChanges = 1;
        settle(resultWith(delayedNextActionStruct));
        await result;

        sinon.assert.calledOnceWithExactly(
          scheduleActionStub,
          delayedNextActionStruct,
          7,
          0,
        );
      });

      it("drops a zero-delay next action of a parent that was awaiting while the logged-in user changed", async () => {
        const warnStub = sinon.stub(console, "warn");

        let actorKeyChanges = 0;
        Hologram.dataLayer = dataLayerCounting(() => actorKeyChanges);

        let settle;

        callNamedFunctionStub
          .onFirstCall()
          .returns(new Promise((resolve) => (settle = resolve)));

        const result = Hologram.executeAction(actionFor(cid1), 0);

        actorKeyChanges = 1;
        settle(resultWith(nextActionStruct));
        await result;

        assert.deepStrictEqual(executedActionNames(), [
          Type.atom("test_action"),
        ]);

        assert.deepStrictEqual(ActionQueue.entries, []);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped an action that was waiting to run when the logged-in user changed:",
          ":the_next_action",
        );
      });

      it("a zero-delay next action inherits its parent's epoch", () => {
        callNamedFunctionStub
          .onFirstCall()
          .returns(resultWith(nextActionStruct));

        Hologram.executeAction(actionFor(cid1), 7);

        assert.deepStrictEqual(ActionQueue.entries, [
          {
            action: nextActionStruct,
            epoch: 7,
            actorKeyChanges: 0,
            isPushed: false,
          },
        ]);
      });

      // The parent's promise resolves when no walk is running, so the next action needs a walk of
      // its own, started before the browser can paint.
      it("a zero-delay next action of an asynchronous parent runs before any timer", async () => {
        callNamedFunctionStub
          .onFirstCall()
          .returns(Promise.resolve(resultWith(nextActionStruct)));

        await Hologram.executeAction(actionFor(cid1));

        assert.deepStrictEqual(executedActionNames(), [
          Type.atom("test_action"),
          Type.atom("the_next_action"),
        ]);

        sinon.assert.calledTwice(renderStub);
        sinon.assert.notCalled(scheduleActionStub);
      });

      // Run through the queue, the parent holds its component until its promise settles, and the
      // next action targets that same component, so the walk the parent's result starts passes
      // it over. The walk resumed once the parent settles takes it, still before any timer.
      it("a zero-delay next action of an asynchronous parent the queue awaits runs on the parent's own component before any timer", async () => {
        let nextActionRan;

        const nextActionRun = new Promise((resolve) => {
          nextActionRan = resolve;
        });

        callNamedFunctionStub
          .onFirstCall()
          .returns(Promise.resolve(resultWith(nextActionStruct)));

        callNamedFunctionStub.onSecondCall().callsFake(() => {
          nextActionRan();
          return resultWith(Type.nil());
        });

        Hologram.enqueueAction(actionFor(cid1), 0);
        await nextActionRun;

        assert.deepStrictEqual(executedActionNames(), [
          Type.atom("test_action"),
          Type.atom("the_next_action"),
        ]);

        sinon.assert.notCalled(scheduleActionStub);
      });

      it("a zero-delay next action runs before any timer", async () => {
        callNamedFunctionStub
          .onFirstCall()
          .returns(resultWith(nextActionStruct));

        Hologram.executeAction(actionFor(cid1));
        await Promise.resolve();

        assert.deepStrictEqual(executedActionNames(), [
          Type.atom("test_action"),
          Type.atom("the_next_action"),
        ]);

        sinon.assert.notCalled(scheduleActionStub);
      });

      // The ordinary case, a parent dispatched from the DOM: its own walk takes the next action
      // once the parent is done, on the dispatch's stack.
      it("a zero-delay next action runs on the walk that ran its parent", () => {
        callNamedFunctionStub
          .onFirstCall()
          .returns(resultWith(nextActionStruct));

        Hologram.enqueueAction(actionFor(cid1), 0);

        assert.deepStrictEqual(executedActionNames(), [
          Type.atom("test_action"),
          Type.atom("the_next_action"),
        ]);

        sinon.assert.calledTwice(renderStub);
      });

      // The parent's render is what shows its result, a spinner say, while the next action awaits:
      // the next action renders nothing until its promise resolves.
      it("an asynchronous zero-delay next action leaves its parent's render on screen while it awaits", async () => {
        let settle;

        callNamedFunctionStub
          .onFirstCall()
          .returns(resultWith(nextActionStruct));

        callNamedFunctionStub.onSecondCall().returns(
          new Promise((resolve) => {
            settle = resolve;
          }),
        );

        Hologram.executeAction(actionFor(cid1));
        await Promise.resolve();

        sinon.assert.calledTwice(callNamedFunctionStub);
        sinon.assert.calledOnce(renderStub);

        settle(resultWith(Type.nil()));
        await clock.tickAsync(0);

        sinon.assert.calledTwice(renderStub);
      });
    });

    // A next command belongs to the page its action belonged to, like a next action, so its reply
    // is stamped with the parent's epoch and dropped if that page has been left when it lands.
    describe("next command", () => {
      let sendCommandStub;

      const commandFor = (target) =>
        Type.commandStruct({
          name: Type.atom("the_next_command"),
          params: Type.map(),
          target: target,
        });

      const resultWith = (nextCommand) =>
        Type.componentStruct({nextCommand: nextCommand, state: Type.map()});

      beforeEach(() => {
        ComponentRegistry.putEntry(
          cid1,
          Type.map([
            [Type.atom("module"), module7],
            [
              Type.atom("struct"),
              Type.componentStruct({nextCommand: Type.nil()}),
            ],
          ]),
        );

        sendCommandStub = sinon
          .stub(Client, "sendCommand")
          .callsFake((_command, _epoch) => null);
      });

      it("sends a next command with its parent's epoch", () => {
        callNamedFunctionStub.returns(resultWith(commandFor(cid1)));

        Hologram.executeAction(actionFor(cid1), 7);

        sinon.assert.calledOnceWithExactly(
          sendCommandStub,
          commandFor(cid1),
          7,
        );
      });

      // The server would run it as the new user, with what the action had for the previous one.
      it("drops the next command of an action that was awaiting while the logged-in user changed", async () => {
        const warnStub = sinon.stub(console, "warn");

        let actorKeyChanges = 0;
        Hologram.dataLayer = dataLayerCounting(() => actorKeyChanges);

        let settle;

        callNamedFunctionStub.returns(
          new Promise((resolve) => (settle = resolve)),
        );

        const result = Hologram.executeAction(actionFor(cid1), 7);

        actorKeyChanges = 1;
        settle(resultWith(commandFor(cid1)));
        await result;

        sinon.assert.notCalled(sendCommandStub);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped a command an action sent after the logged-in user changed:",
          ":the_next_command",
        );
      });

      it("sends a next command with no target to its parent's target", () => {
        callNamedFunctionStub.returns(resultWith(commandFor(Type.nil())));

        Hologram.executeAction(actionFor(cid1), 7);

        sinon.assert.calledOnceWithExactly(
          sendCommandStub,
          commandFor(cid1),
          7,
        );
      });
    });

    // The await of an asynchronous action can span a navigation. Its result belongs to the page it
    // ran on, so once that page has been left the whole result is dropped: the struct, the next
    // command, the next action, the render and the next page. Each drop test runs the action on
    // page 0, moves the client on while the action awaits, and settles it then. The last three tests
    // are their controls: a result whose page has not been left is processed.
    describe("result after a navigation", () => {
      let enqueueSpy,
        fetchPageStub,
        originalStruct,
        sendCommandStub,
        settle,
        warnStub;

      const writtenState = Type.map([
        [Type.atom("written"), Type.boolean(true)],
      ]);

      const fullResult = Type.componentStruct({
        nextAction: Type.actionStruct({
          name: Type.atom("the_next_action"),
          params: Type.map(),
          target: cid1,
        }),
        nextCommand: Type.commandStruct({
          name: Type.atom("the_next_command"),
          params: Type.map(),
          target: cid1,
        }),
        nextPage: module7,
        state: writtenState,
      });

      // Runs the action on page 0, moves the client on while it awaits, and settles it. Both sides
      // move by default, a navigation that has mounted; moving one side alone is a navigation still
      // in flight. Awaiting the promise is part of every check: the queue's finally waits on it to
      // release the component and go on, so a dropped result must still settle it.
      const settleAfterNavigation = async ({
        domEpoch = 1,
        registryEpoch = 1,
      } = {}) => {
        const promise = Hologram.executeAction(actionFor(cid1), 0);

        Hologram.domEpoch = domEpoch;
        Hologram.registryEpoch = registryEpoch;

        settle(fullResult);
        await promise;
      };

      // Runs the action on page 3 and settles it with the client still there.
      const settleOnScreen = async () => {
        Hologram.domEpoch = 3;
        Hologram.registryEpoch = 3;

        const promise = Hologram.executeAction(actionFor(cid1), 3);

        settle(Type.componentStruct({state: writtenState}));
        await promise;
      };

      beforeEach(() => {
        ActionQueue.entries = [];

        originalStruct = Type.componentStruct({nextAction: Type.nil()});

        ComponentRegistry.putEntry(
          cid1,
          Type.map([
            [Type.atom("module"), module7],
            [Type.atom("struct"), originalStruct],
          ]),
        );

        // Only the action awaits. Everything else goes through, the router helper a next page's
        // path is built with among them.
        callNamedFunctionStub.callsFake((module, fun, args, context) =>
          fun.value === "action"
            ? new Promise((resolve) => {
                settle = resolve;
              })
            : callNamedFunctionStub.wrappedMethod(module, fun, args, context),
        );

        enqueueSpy = sinon.spy(ActionQueue, "enqueue");
        fetchPageStub = sinon.stub(Client, "fetchPage");
        sendCommandStub = sinon.stub(Client, "sendCommand");
        warnStub = sinon.stub(console, "warn");
      });

      afterEach(() => {
        ActionQueue.entries = [];
        Hologram.domEpoch = 0;
        Hologram.registryEpoch = 0;
      });

      it("writes no struct from a dropped result", async () => {
        await settleAfterNavigation();

        assert.strictEqual(
          ComponentRegistry.getComponentStruct(cid1),
          originalStruct,
        );
      });

      it("renders nothing from a dropped result", async () => {
        await settleAfterNavigation();

        sinon.assert.notCalled(renderStub);
      });

      it("warns when it drops a result", async () => {
        await settleAfterNavigation();

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped the result of an action whose page has been left:",
          ":test_action",
        );
      });

      it("sends no next command from a dropped result", async () => {
        await settleAfterNavigation();

        sinon.assert.notCalled(sendCommandStub);
      });

      // Not put at all, rather than put with the parent's stamp and then dropped by the queue.
      it("puts no next action from a dropped result", async () => {
        await settleAfterNavigation();

        sinon.assert.notCalled(enqueueSpy);
      });

      it("navigates to no next page from a dropped result", async () => {
        await settleAfterNavigation();

        sinon.assert.notCalled(fetchPageStub);
      });

      // The two in-flight cases check the struct alone. It stands for the whole drop, which is one
      // early return in executeAction: the tests above cover what that return skips.
      //
      // The issue's own shape: the destination's markup is on screen and its bundle is still
      // loading when the await resolves, so only the displayed side has moved on.
      it("drops the result while a navigation away from its page is still in flight", async () => {
        await settleAfterNavigation({registryEpoch: 0});

        assert.strictEqual(
          ComponentRegistry.getComponentStruct(cid1),
          originalStruct,
        );
      });

      // The mirror of the case above: a history restore moves the registry's side on while the
      // left page's markup is still on screen.
      it("drops the result while a history restore away from its page is still in flight", async () => {
        await settleAfterNavigation({domEpoch: 0});

        assert.strictEqual(
          ComponentRegistry.getComponentStruct(cid1),
          originalStruct,
        );
      });

      // The controls: equality means the page has not been left, so the result is processed.
      it("writes the result of an asynchronous action whose page is still on screen", async () => {
        await settleOnScreen();

        assert.deepStrictEqual(
          ComponentRegistry.getComponentStruct(cid1),
          Type.componentStruct({state: writtenState}),
        );
      });

      it("renders the result of an asynchronous action whose page is still on screen", async () => {
        await settleOnScreen();

        sinon.assert.calledOnce(renderStub);
      });

      it("doesn't warn about the result of an asynchronous action whose page is still on screen", async () => {
        await settleOnScreen();

        sinon.assert.notCalled(warnStub);
      });
    });
  });

  describe("executeLoadPrefetchedPageAction()", () => {
    let clientFetchPageStub,
      eventTargetNode,
      loadNewPageStub,
      notPageCallbacks,
      successCallbacks;

    const payload = {type: "page"};

    const loadPrefetchedPageAction = Type.actionStruct({
      name: Type.atom("__load_prefetched_page__"),
      params: Type.map([[Type.atom("to"), module7]]),
      target: cid1,
    });

    const pagePath = "/hologram-test-fixtures-module7";

    beforeEach(() => {
      notPageCallbacks = [];
      successCallbacks = [];

      clientFetchPageStub = sinon
        .stub(Client, "fetchPage")
        .callsFake((_toParam, successCallback, notPageCallback) => {
          successCallbacks.push(successCallback);
          notPageCallbacks.push(notPageCallback);
        });

      loadNewPageStub = sinon
        .stub(Hologram, "loadNewPage")
        .callsFake((_pagePath, _payload) => null);

      eventTargetNode = {id: "dummy_event_target_node"};
    });

    afterEach(() => {
      Client.fetchPage.restore();
      Hologram.loadNewPage.restore();
    });

    it("adds a Hologram ID to an event target DOM node that doesn't have one", () => {
      Hologram.executeLoadPrefetchedPageAction(
        loadPrefetchedPageAction,
        eventTargetNode,
      );

      assert.match(eventTargetNode.__hologramId__, UUID_REGEX);
    });

    // The page is loaded afresh, so asking the server for it first would render it twice.
    it("hands the page to the browser without fetching it in a tab the server stopped serving", async () => {
      const navigating = sinon.stub(Hologram, "navigateBrowserTo");

      Hologram.dataLayer = {saved: async () => null, stopped: () => true};

      try {
        Hologram.executeLoadPrefetchedPageAction(
          loadPrefetchedPageAction,
          eventTargetNode,
        );

        await waitForEventLoop();

        sinon.assert.notCalled(clientFetchPageStub);
        sinon.assert.calledOnceWithExactly(navigating, pagePath);
      } finally {
        navigating.restore();
        Hologram.dataLayer = null;
      }
    });

    it("doesn't add a Hologram ID to an event target DOM node that already has one", () => {
      eventTargetNode.__hologramId__ = "dummy_hologram_id";

      Hologram.executeLoadPrefetchedPageAction(
        loadPrefetchedPageAction,
        eventTargetNode,
      );

      assert.equal(eventTargetNode.__hologramId__, "dummy_hologram_id");
    });

    it("confirms navigate if page HTML hasn't been fetched yet", () => {
      eventTargetNode = {__hologramId__: "dummy_hologram_id"};
      const mapKey = "dummy_hologram_id:/hologram-test-fixtures-module7";

      Hologram.prefetchedPages = new Map([
        [
          mapKey,
          {
            payload: null,
            isNavigateConfirmed: false,
            pagePath: pagePath,
            timestamp: Date.now(),
          },
        ],
      ]);

      // The click begins a navigation of its own, which takes over from any page on its way.
      const navigationCount = Hologram.navigationCount;

      Hologram.executeLoadPrefetchedPageAction(
        loadPrefetchedPageAction,
        eventTargetNode,
      );

      assert.equal(Hologram.navigationCount, navigationCount + 1);

      // Can't use assert.deepStrictEqual for Maps
      assert.instanceOf(Hologram.prefetchedPages, Map);
      assert.equal(Hologram.prefetchedPages.size, 1);
      assert.isTrue(Hologram.prefetchedPages.has(mapKey));

      const mapValue = Hologram.prefetchedPages.get(mapKey);

      assert.deepStrictEqual(mapValue, {
        payload: null,
        isNavigateConfirmed: true,
        navigation: navigationCount + 1,
        pagePath: pagePath,
        timestamp: mapValue.timestamp,
      });

      sinon.assert.notCalled(loadNewPageStub);
    });

    it("loads page if page HTML has been already fetched", () => {
      eventTargetNode = {__hologramId__: "dummy_hologram_id"};
      const mapKey = "dummy_hologram_id:/hologram-test-fixtures-module7";

      Hologram.prefetchedPages = new Map([
        [
          mapKey,
          {
            payload: payload,
            isNavigateConfirmed: false,
            pagePath: pagePath,
            timestamp: Date.now(),
          },
        ],
      ]);

      Hologram.executeLoadPrefetchedPageAction(
        loadPrefetchedPageAction,
        eventTargetNode,
      );

      // Can't use assert.deepStrictEqual for Maps
      assert.instanceOf(Hologram.prefetchedPages, Map);
      assert.equal(Hologram.prefetchedPages.size, 0);

      sinon.assert.calledOnceWithExactly(loadNewPageStub, pagePath, payload);
    });

    // Kept rather than dropped, the entry lets the click hand the target straight to the browser
    // instead of fetching it again.
    it("hands the target to the browser when the prefetch found no page", async () => {
      const navigateBrowserToStub = sinon.stub(Hologram, "navigateBrowserTo");

      eventTargetNode = {__hologramId__: "dummy_hologram_id"};
      const mapKey = "dummy_hologram_id:/hologram-test-fixtures-module7";

      Hologram.prefetchedPages = new Map([
        [
          mapKey,
          {
            isNavigateConfirmed: false,
            isPage: false,
            pagePath: pagePath,
            payload: null,
            timestamp: Date.now(),
          },
        ],
      ]);

      const navigationCount = Hologram.navigationCount;

      Hologram.executeLoadPrefetchedPageAction(
        loadPrefetchedPageAction,
        eventTargetNode,
      );

      assert.equal(Hologram.prefetchedPages.size, 0);

      // The browser takes over from any page still on its way.
      assert.equal(Hologram.navigationCount, navigationCount + 1);

      await waitForEventLoop();

      sinon.assert.calledOnceWithExactly(navigateBrowserToStub, pagePath);
      sinon.assert.notCalled(loadNewPageStub);

      navigateBrowserToStub.restore();
    });

    it("waits for the store before handing over a target the prefetch found no page for", async () => {
      const navigating = sinon.stub(Hologram, "navigateBrowserTo");
      let record;

      eventTargetNode = {__hologramId__: "dummy_hologram_id"};

      Hologram.prefetchedPages = new Map([
        [
          "dummy_hologram_id:/hologram-test-fixtures-module7",
          {
            isNavigateConfirmed: false,
            isPage: false,
            pagePath: pagePath,
            payload: null,
            timestamp: Date.now(),
          },
        ],
      ]);

      Hologram.dataLayer = {
        saved: () =>
          new Promise((resolve) => {
            record = resolve;
          }),
        stopped: () => false,
      };

      try {
        Hologram.executeLoadPrefetchedPageAction(
          loadPrefetchedPageAction,
          eventTargetNode,
        );

        await waitForEventLoop();

        sinon.assert.notCalled(navigating);

        record();
        await waitForEventLoop();

        sinon.assert.calledOnceWithExactly(navigating, pagePath);
      } finally {
        navigating.restore();
        Hologram.dataLayer = null;
      }
    });

    // A click that no pointer press came before: Enter on a focused link, a screen reader,
    // element.click().
    describe("nothing prefetched", () => {
      let navigateBrowserToStub;

      beforeEach(() => {
        Hologram.prefetchedPages = new Map();
        navigateBrowserToStub = sinon.stub(Hologram, "navigateBrowserTo");
      });

      afterEach(() => Hologram.navigateBrowserTo.restore());

      it("fetches the page and confirms navigate", () => {
        const navigationCount = Hologram.navigationCount;

        Hologram.executeLoadPrefetchedPageAction(
          loadPrefetchedPageAction,
          eventTargetNode,
        );

        const mapKey = `${eventTargetNode.__hologramId__}:${pagePath}`;

        assert.equal(Hologram.navigationCount, navigationCount + 1);

        // Can't use assert.deepStrictEqual for Maps
        assert.instanceOf(Hologram.prefetchedPages, Map);
        assert.equal(Hologram.prefetchedPages.size, 1);
        assert.isTrue(Hologram.prefetchedPages.has(mapKey));

        const mapValue = Hologram.prefetchedPages.get(mapKey);

        assert.deepStrictEqual(mapValue, {
          isNavigateConfirmed: true,
          isPage: true,
          navigation: navigationCount + 1,
          pagePath: pagePath,
          payload: null,
          timestamp: mapValue.timestamp,
        });

        sinon.assert.calledOnceWithExactly(
          clientFetchPageStub,
          module7,
          sinon.match.func,
          sinon.match.func,
        );

        sinon.assert.notCalled(loadNewPageStub);
      });

      it("loads the page once the fetch succeeds", () => {
        Hologram.executeLoadPrefetchedPageAction(
          loadPrefetchedPageAction,
          eventTargetNode,
        );

        successCallbacks[0](payload);

        assert.equal(Hologram.prefetchedPages.size, 0);

        sinon.assert.calledOnceWithExactly(loadNewPageStub, pagePath, payload);
      });

      it("hands the target to the browser once the fetch finds no page", async () => {
        Hologram.executeLoadPrefetchedPageAction(
          loadPrefetchedPageAction,
          eventTargetNode,
        );

        notPageCallbacks[0]();

        assert.equal(Hologram.prefetchedPages.size, 0);

        await waitForEventLoop();

        sinon.assert.calledOnceWithExactly(navigateBrowserToStub, pagePath);
        sinon.assert.notCalled(loadNewPageStub);
      });
    });

    // A press long before the click, e.g. one dragged off the link, left a page that may be stale.
    it("fetches the page afresh and confirms navigate if the prefetch has timed out", () => {
      eventTargetNode = {__hologramId__: "dummy_hologram_id"};
      const mapKey = "dummy_hologram_id:/hologram-test-fixtures-module7";

      Hologram.prefetchedPages = new Map([
        [
          mapKey,
          {
            isNavigateConfirmed: false,
            isPage: true,
            pagePath: pagePath,
            payload: payload,
            timestamp: Date.now() - Config.fetchPageTimeoutMs - 1,
          },
        ],
      ]);

      const navigationCount = Hologram.navigationCount;

      Hologram.executeLoadPrefetchedPageAction(
        loadPrefetchedPageAction,
        eventTargetNode,
      );

      // Can't use assert.deepStrictEqual for Maps
      assert.instanceOf(Hologram.prefetchedPages, Map);
      assert.equal(Hologram.prefetchedPages.size, 1);

      const mapValue = Hologram.prefetchedPages.get(mapKey);

      assert.deepStrictEqual(mapValue, {
        isNavigateConfirmed: true,
        isPage: true,
        navigation: navigationCount + 1,
        pagePath: pagePath,
        payload: null,
        timestamp: mapValue.timestamp,
      });

      assert.isAtMost(Math.abs(Date.now() - mapValue.timestamp), 100);

      sinon.assert.calledOnceWithExactly(
        clientFetchPageStub,
        module7,
        sinon.match.func,
        sinon.match.func,
      );

      sinon.assert.notCalled(loadNewPageStub);
    });

    it("doesn't fetch the page if the prefetch hasn't timed out", () => {
      eventTargetNode = {__hologramId__: "dummy_hologram_id"};
      const mapKey = "dummy_hologram_id:/hologram-test-fixtures-module7";

      Hologram.prefetchedPages = new Map([
        [
          mapKey,
          {
            isNavigateConfirmed: false,
            isPage: true,
            pagePath: pagePath,
            payload: payload,
            timestamp: Date.now(),
          },
        ],
      ]);

      Hologram.executeLoadPrefetchedPageAction(
        loadPrefetchedPageAction,
        eventTargetNode,
      );

      sinon.assert.notCalled(clientFetchPageStub);
      sinon.assert.calledOnceWithExactly(loadNewPageStub, pagePath, payload);
    });
  });

  describe("executePrefetchPageAction()", () => {
    let clientFetchPageDataStub,
      eventTargetNode,
      handlePrefetchPageSuccessStub,
      successCallbacks;

    const pagePath = "/hologram-test-fixtures-module7";

    const prefetchPageAction = Type.actionStruct({
      name: Type.atom("__prefetch_page__"),
      params: Type.map([[Type.atom("to"), module7]]),
      target: cid1,
    });

    const resp = "dummy_resp";

    beforeEach(() => {
      successCallbacks = [];

      clientFetchPageDataStub = sinon
        .stub(Client, "fetchPage")
        .callsFake((_toParam, successCallback) => {
          successCallbacks.push(successCallback);
        });

      handlePrefetchPageSuccessStub = sinon
        .stub(Hologram, "handlePrefetchPageSuccess")
        .callsFake((_mapKey, _resp) => null);

      eventTargetNode = {id: "dummy_event_target_node"};
    });

    afterEach(() => {
      Client.fetchPage.restore();
      Hologram.handlePrefetchPageSuccess.restore();
    });

    it("adds a Hologram ID to an event target DOM node that doesn't have one", () => {
      Hologram.executePrefetchPageAction(prefetchPageAction, eventTargetNode);
      assert.match(eventTargetNode.__hologramId__, UUID_REGEX);
    });

    // The page will be loaded afresh rather than from what a prefetch would bring.
    it("prefetches nothing in a tab the server stopped serving", () => {
      Hologram.dataLayer = {stopped: () => true};

      try {
        Hologram.executePrefetchPageAction(prefetchPageAction, eventTargetNode);
      } finally {
        Hologram.dataLayer = null;
      }

      sinon.assert.notCalled(clientFetchPageDataStub);
    });

    it("doesn't add a Hologram ID to an event target DOM node that already has one", () => {
      eventTargetNode.__hologramId__ = "dummy_hologram_id";

      Hologram.executePrefetchPageAction(prefetchPageAction, eventTargetNode);

      assert.equal(eventTargetNode.__hologramId__, "dummy_hologram_id");
    });

    it("prefetches the page if there is no previous prefetch in progress", () => {
      Hologram.prefetchedPages = new Map();

      Hologram.executePrefetchPageAction(prefetchPageAction, eventTargetNode);

      const mapKey = `${eventTargetNode.__hologramId__}:/hologram-test-fixtures-module7`;

      // Can't use assert.deepStrictEqual for Maps
      assert.instanceOf(Hologram.prefetchedPages, Map);
      assert.equal(Hologram.prefetchedPages.size, 1);
      assert.isTrue(Hologram.prefetchedPages.has(mapKey));

      const mapValue = Hologram.prefetchedPages.get(mapKey);

      assert.deepStrictEqual(mapValue, {
        isNavigateConfirmed: false,
        isPage: true,
        pagePath: pagePath,
        payload: null,
        timestamp: mapValue.timestamp,
      });

      assert.isAtMost(Math.abs(Date.now() - mapValue.timestamp), 100);

      sinon.assert.calledOnceWithExactly(
        clientFetchPageDataStub,
        module7,
        successCallbacks[0],
        sinon.match.func,
      );

      assert.equal(successCallbacks.length, 1);

      successCallbacks[0](resp);

      sinon.assert.calledOnceWithExactly(
        handlePrefetchPageSuccessStub,
        mapKey,
        resp,
      );
    });

    it("prefetches the page if the previous prefetch has timed out", () => {
      eventTargetNode = {__hologramId__: "dummy_hologram_id"};
      const mapKey = "dummy_hologram_id:/hologram-test-fixtures-module7";

      Hologram.prefetchedPages = new Map([
        [
          mapKey,
          {
            dummyKey: "dummy_value",
            timestamp: Date.now() - Config.fetchPageTimeoutMs - 1,
          },
        ],
      ]);

      Hologram.executePrefetchPageAction(prefetchPageAction, eventTargetNode);

      // Can't use assert.deepStrictEqual for Maps
      assert.instanceOf(Hologram.prefetchedPages, Map);
      assert.equal(Hologram.prefetchedPages.size, 1);
      assert.isTrue(Hologram.prefetchedPages.has(mapKey));

      const mapValue = Hologram.prefetchedPages.get(mapKey);

      assert.deepStrictEqual(Hologram.prefetchedPages.get(mapKey), {
        isNavigateConfirmed: false,
        isPage: true,
        pagePath: pagePath,
        payload: null,
        timestamp: mapValue.timestamp,
      });

      assert.isAtMost(Math.abs(Date.now() - mapValue.timestamp), 100);

      sinon.assert.calledOnceWithExactly(
        clientFetchPageDataStub,
        module7,
        successCallbacks[0],
        sinon.match.func,
      );

      assert.equal(successCallbacks.length, 1);

      successCallbacks[0](resp);

      sinon.assert.calledOnceWithExactly(
        handlePrefetchPageSuccessStub,
        mapKey,
        resp,
      );
    });

    // It is never mounted, so what the live connection sends needn't go into it.
    it("lets go of the claim of the timed-out page it replaces", () => {
      eventTargetNode = {__hologramId__: "dummy_hologram_id"};
      const mapKey = "dummy_hologram_id:/hologram-test-fixtures-module7";
      const claim = App.subscriptionReceiptRegistry.claim();

      Hologram.prefetchedPages = new Map([
        [
          mapKey,
          {
            payload: {claimedSubReceipts: claim, type: "page"},
            timestamp: Date.now() - Config.fetchPageTimeoutMs - 1,
          },
        ],
      ]);

      try {
        Hologram.executePrefetchPageAction(prefetchPageAction, eventTargetNode);

        assert.isFalse(App.subscriptionReceiptRegistry.claims.has(claim));
      } finally {
        App.subscriptionReceiptRegistry.releaseClaims();
      }
    });

    it("doesn't prefetch the page if the previous prefetch is in progress and hasn't timed out", () => {
      eventTargetNode = {__hologramId__: "dummy_hologram_id"};
      const mapKey = "dummy_hologram_id:/hologram-test-fixtures-module7";

      const mapValue = {
        dummyKey: "dummy_value",
        timestamp: Date.now(),
      };

      Hologram.prefetchedPages = new Map([[mapKey, mapValue]]);

      Hologram.executePrefetchPageAction(prefetchPageAction, eventTargetNode);

      // Can't use assert.deepStrictEqual for Maps
      assert.instanceOf(Hologram.prefetchedPages, Map);
      assert.equal(Hologram.prefetchedPages.size, 1);
      assert.isTrue(Hologram.prefetchedPages.has(mapKey));
      assert.equal(Hologram.prefetchedPages.get(mapKey), mapValue);

      sinon.assert.notCalled(clientFetchPageDataStub);
      sinon.assert.notCalled(handlePrefetchPageSuccessStub);
    });
  });

  describe("handleUiEvent()", () => {
    let executeActionStub,
      clientSendCommandStub,
      executeLoadPrefetchedPageActionStub,
      executePrefetchPageActionStub,
      scheduleActionStub;

    const actionSpecDom = Type.keywordList([
      [Type.atom("text"), Type.bitstring("my_action")],
    ]);

    // Example: $click={nil}
    const disabledSpecDom = Type.keywordList([
      [Type.atom("expression"), Type.tuple([Type.nil()])],
    ]);

    // Example: $click={command: :my_command}
    // Spec DOM: [expression: {[command: :my_command]}],
    // which is equivalent to [{:expression, {[{:command, :my_command}]}}]
    const commandSpecDom = Type.keywordList([
      [
        Type.atom("expression"),
        Type.tuple([
          Type.keywordList([[Type.atom("command"), Type.atom("my_command")]]),
        ]),
      ],
    ]);

    const defaultTarget = cid1;
    const eventType = "click";

    // What commandSpecDom dispatches for notIgnoredEvent below.
    const expectedCommand = Type.commandStruct({
      name: Type.atom("my_command"),
      params: Type.map([
        [
          Type.atom("event"),
          Type.map([
            [Type.atom("client_x"), Type.float(10)],
            [Type.atom("client_y"), Type.float(20)],
            [Type.atom("movement_x"), Type.float(5)],
            [Type.atom("movement_y"), Type.float(15)],
            [Type.atom("offset_x"), Type.float(30)],
            [Type.atom("offset_y"), Type.float(40)],
            [Type.atom("page_x"), Type.float(1)],
            [Type.atom("page_y"), Type.float(2)],
            [Type.atom("pointer_type"), Type.atom("mouse")],
            [Type.atom("screen_x"), Type.float(100)],
            [Type.atom("screen_y"), Type.float(200)],
          ]),
        ],
      ]),
      target: defaultTarget,
    });

    const notIgnoredEvent = {
      clientX: 10,
      clientY: 20,
      movementX: 5,
      movementY: 15,
      offsetX: 30,
      offsetY: 40,
      pageX: 1,
      pageY: 2,
      pointerType: "mouse",
      screenX: 100,
      screenY: 200,
      preventDefault: () => null,
      target: {id: "dummy_node"},
    };

    beforeEach(() => {
      clientSendCommandStub = sinon
        .stub(Client, "sendCommand")
        .callsFake((_command) => null);

      executeActionStub = sinon
        .stub(Hologram, "executeAction")
        .callsFake((_action) => null);

      executeLoadPrefetchedPageActionStub = sinon
        .stub(Hologram, "executeLoadPrefetchedPageAction")
        .callsFake((_action, _eventTargetNode) => null);

      executePrefetchPageActionStub = sinon
        .stub(Hologram, "executePrefetchPageAction")
        .callsFake((_action, _eventTargetNode) => null);

      scheduleActionStub = sinon
        .stub(Hologram, "scheduleAction")
        .callsFake((_action) => null);
    });

    afterEach(() => {
      Client.sendCommand.restore();
      Hologram.executeAction.restore();
      Hologram.executeLoadPrefetchedPageAction.restore();
      Hologram.executePrefetchPageAction.restore();
      Hologram.scheduleAction.restore();

      // A dispatch made mid-transition waits in the queue, and would be ahead of the next test's.
      ActionQueue.entries = [];
    });

    it("event is ignored", () => {
      const ignoredEvent = {
        clientX: 10,
        clientY: 20,
        movementX: 5,
        movementY: 15,
        offsetX: 30,
        offsetY: 40,
        pageX: 1,
        pageY: 2,
        pointerType: "mouse",
        screenX: 100,
        screenY: 200,
        ctrlKey: true,
        preventDefault: () => null,
      };

      Hologram.handleUiEvent(
        ignoredEvent,
        eventType,
        actionSpecDom,
        defaultTarget,
      );

      sinon.assert.notCalled(clientSendCommandStub);
      sinon.assert.notCalled(executeActionStub);
      sinon.assert.notCalled(executeLoadPrefetchedPageActionStub);
      sinon.assert.notCalled(executePrefetchPageActionStub);
      sinon.assert.notCalled(scheduleActionStub);
    });

    // A focus or blur the runtime causes while applying $focused or autofocus reports nothing
    // back: the state already says where focus is.
    describe("while the runtime moves focus", () => {
      beforeEach(() => {
        FocusEvent.isRuntimeFocusChange = true;
      });

      afterEach(() => {
        FocusEvent.isRuntimeFocusChange = false;
      });

      it("ignores a blur event", () => {
        assert.isNull(
          Hologram.handleUiEvent(
            notIgnoredEvent,
            "blur",
            actionSpecDom,
            defaultTarget,
          ),
        );
      });

      it("ignores a focus event", () => {
        assert.isNull(
          Hologram.handleUiEvent(
            notIgnoredEvent,
            "focus",
            actionSpecDom,
            defaultTarget,
          ),
        );
      });

      // A field that loses focus can fire change for what the user typed into it, which is the
      // user's doing and has to reach its binding.
      it("still dispatches an event of another kind", () => {
        const input = {tagName: "INPUT", type: "text", value: "abc"};
        const changeEvent = {currentTarget: input, target: input};

        const dispatch = Hologram.handleUiEvent(
          changeEvent,
          "change",
          actionSpecDom,
          defaultTarget,
        );

        assert.isFunction(dispatch);
      });
    });

    describe("binding that evaluates to a boolean", () => {
      // Example: $click={true}
      const trueSpecDom = Type.keywordList([
        [Type.atom("expression"), Type.tuple([Type.boolean(true)])],
      ]);

      // Example: $click={false}
      const falseSpecDom = Type.keywordList([
        [Type.atom("expression"), Type.tuple([Type.boolean(false)])],
      ]);

      it("raises for true", () => {
        assert.throw(
          () =>
            Hologram.handleUiEvent(
              notIgnoredEvent,
              eventType,
              trueSpecDom,
              defaultTarget,
            ),
          HologramRuntimeError,
          "an event binding evaluated to true, which is not an action or command name",
        );

        sinon.assert.notCalled(executeActionStub);
      });

      it("adds the $focused hint for a focus binding", () => {
        assert.throw(
          () =>
            Hologram.handleUiEvent(
              notIgnoredEvent,
              "focus",
              trueSpecDom,
              defaultTarget,
            ),
          HologramRuntimeError,
          "an event binding evaluated to true, which is not an action or command name - to control focus, use $focused",
        );
      });

      // Whether false should disable the binding the way nil does is a separate question, so it
      // dispatches as it always did: as an action named false.
      it("leaves false to dispatch as it did", () => {
        const dispatch = Hologram.handleUiEvent(
          notIgnoredEvent,
          eventType,
          falseSpecDom,
          defaultTarget,
        );

        dispatch();

        sinon.assert.calledOnce(executeActionStub);

        const action = executeActionStub.firstCall.args[0];

        assert.deepStrictEqual(
          action.data["atom(name)"][1],
          Type.atom("false"),
        );
      });
    });

    it("regular action without delay", () => {
      const dispatch = Hologram.handleUiEvent(
        notIgnoredEvent,
        eventType,
        actionSpecDom,
        defaultTarget,
      );

      dispatch();

      sinon.assert.notCalled(clientSendCommandStub);
      sinon.assert.notCalled(executeLoadPrefetchedPageActionStub);
      sinon.assert.notCalled(executePrefetchPageActionStub);

      const expectedAction = Type.actionStruct({
        name: Type.atom("my_action"),
        params: Type.map([
          [
            Type.atom("event"),
            Type.map([
              [Type.atom("client_x"), Type.float(10)],
              [Type.atom("client_y"), Type.float(20)],
              [Type.atom("movement_x"), Type.float(5)],
              [Type.atom("movement_y"), Type.float(15)],
              [Type.atom("offset_x"), Type.float(30)],
              [Type.atom("offset_y"), Type.float(40)],
              [Type.atom("page_x"), Type.float(1)],
              [Type.atom("page_y"), Type.float(2)],
              [Type.atom("pointer_type"), Type.atom("mouse")],
              [Type.atom("screen_x"), Type.float(100)],
              [Type.atom("screen_y"), Type.float(200)],
            ]),
          ],
        ]),
        target: defaultTarget,
      });

      sinon.assert.calledOnceWithExactly(
        executeActionStub,
        expectedAction,
        0,
        0,
      );
      sinon.assert.notCalled(scheduleActionStub);
    });

    // The window a forward navigation opens: the destination's markup is on screen and clickable
    // while the registry still answers for the page being left, so the click waits for the mount
    // rather than resolving against a page that never carried the button.
    it("holds a click that lands while the destination is still mounting", () => {
      const warnStub = sinon.stub(console, "warn");

      try {
        Hologram.domEpoch = 1;

        const dispatch = Hologram.handleUiEvent(
          notIgnoredEvent,
          eventType,
          actionSpecDom,
          defaultTarget,
        );

        dispatch();

        sinon.assert.notCalled(executeActionStub);
        sinon.assert.notCalled(scheduleActionStub);

        // A held click and a dropped one both leave executeAction uncalled. The absence of the
        // warning is what says this one is waiting for its page.
        sinon.assert.notCalled(warnStub);
      } finally {
        Hologram.domEpoch = 0;
        warnStub.restore();
      }
    });

    // The mirror window, opened by a history restoration: the registry has moved on to the page
    // being restored while the page the user clicked is still on screen, so the click is aimed at
    // a page that has been left and nothing can answer for it.
    it("drops a click from a page a restore has moved past", () => {
      const warnStub = sinon.stub(console, "warn");

      try {
        Hologram.registryEpoch = 1;

        const dispatch = Hologram.handleUiEvent(
          notIgnoredEvent,
          eventType,
          actionSpecDom,
          defaultTarget,
        );

        dispatch();

        sinon.assert.notCalled(executeActionStub);
        sinon.assert.notCalled(scheduleActionStub);
        sinon.assert.calledOnce(warnStub);
      } finally {
        Hologram.registryEpoch = 0;
        warnStub.restore();
      }
    });

    // The whole reason the stamp is read when the event fires rather than when the dispatch runs:
    // a debounce or a throttle can hold a dispatch across a navigation, and it still belongs to
    // the page the user was looking at. Reading the epoch late would silently re-home it to
    // whatever page is on screen by then.
    it("stamps a deferred dispatch with the page the event happened on", () => {
      const warnStub = sinon.stub(console, "warn");

      try {
        const dispatch = Hologram.handleUiEvent(
          notIgnoredEvent,
          eventType,
          actionSpecDom,
          defaultTarget,
        );

        // A navigation between the event and the dispatch it was held back from.
        Hologram.domEpoch = 1;

        dispatch();

        // Dropped, because it belongs to the page that has been left. Read late, the stamp would
        // have matched the destination and this would have been held for its mount instead.
        sinon.assert.notCalled(executeActionStub);
        sinon.assert.notCalled(scheduleActionStub);
        sinon.assert.calledOnce(warnStub);
      } finally {
        Hologram.domEpoch = 0;
        warnStub.restore();
      }
    });

    // A debounce or a throttle can hold a dispatch while someone logs in or out. It was made as the
    // user the event happened for, so it is stamped with that user, not the one the timer fires for.
    describe("a change of the logged-in user before a deferred dispatch", () => {
      let actorKeyChanges, warnStub;

      beforeEach(() => {
        actorKeyChanges = 0;
        Hologram.dataLayer = {actorKeyChanges: () => actorKeyChanges};
        warnStub = sinon.stub(console, "warn");
      });

      afterEach(() => {
        Hologram.dataLayer = null;
        warnStub.restore();
      });

      it("drops the action", () => {
        const dispatch = Hologram.handleUiEvent(
          notIgnoredEvent,
          eventType,
          actionSpecDom,
          defaultTarget,
        );

        actorKeyChanges = 1;
        dispatch();

        sinon.assert.notCalled(executeActionStub);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped an action that was waiting to run when the logged-in user changed:",
          ":my_action",
        );
      });

      it("drops the command", () => {
        const dispatch = Hologram.handleUiEvent(
          notIgnoredEvent,
          eventType,
          commandSpecDom,
          defaultTarget,
        );

        actorKeyChanges = 1;
        dispatch();

        sinon.assert.notCalled(clientSendCommandStub);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped a command that was waiting to be sent when the logged-in user changed:",
          ":my_command",
        );
      });

      it("sends the command when the user didn't change", () => {
        const dispatch = Hologram.handleUiEvent(
          notIgnoredEvent,
          eventType,
          commandSpecDom,
          defaultTarget,
        );

        dispatch();

        sinon.assert.calledOnceWithExactly(
          clientSendCommandStub,
          expectedCommand,
          0,
        );

        sinon.assert.notCalled(warnStub);
      });
    });

    it("regular action with delay", () => {
      const delayedActionSpecDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([
            Type.keywordList([
              [Type.atom("action"), Type.atom("my_delayed_action")],
              [Type.atom("delay"), Type.integer(500)],
            ]),
          ]),
        ],
      ]);

      const dispatch = Hologram.handleUiEvent(
        notIgnoredEvent,
        eventType,
        delayedActionSpecDom,
        defaultTarget,
      );

      dispatch();

      sinon.assert.notCalled(clientSendCommandStub);
      sinon.assert.notCalled(executeLoadPrefetchedPageActionStub);
      sinon.assert.notCalled(executePrefetchPageActionStub);

      const expectedAction = Type.actionStruct({
        name: Type.atom("my_delayed_action"),
        params: Type.map([
          [
            Type.atom("event"),
            Type.map([
              [Type.atom("client_x"), Type.float(10)],
              [Type.atom("client_y"), Type.float(20)],
              [Type.atom("movement_x"), Type.float(5)],
              [Type.atom("movement_y"), Type.float(15)],
              [Type.atom("offset_x"), Type.float(30)],
              [Type.atom("offset_y"), Type.float(40)],
              [Type.atom("page_x"), Type.float(1)],
              [Type.atom("page_y"), Type.float(2)],
              [Type.atom("pointer_type"), Type.atom("mouse")],
              [Type.atom("screen_x"), Type.float(100)],
              [Type.atom("screen_y"), Type.float(200)],
            ]),
          ],
        ]),
        target: defaultTarget,
        delay: Type.integer(500),
      });

      // The epoch is the page the user acted on, recorded when the event fired rather than when
      // the delay elapses.
      sinon.assert.calledOnceWithExactly(
        scheduleActionStub,
        expectedAction,
        Hologram.domEpoch,
        0,
      );

      sinon.assert.notCalled(executeActionStub);
    });

    it("navigate to prefetched page action", () => {
      // Spec DOM: [expression: {[action: :__load_prefetched_page__, params: %{to: MyPage}]}],
      // which is equivalent to [{:expression, {[{:action, :__load_prefetched_page__}, {:params, %{to: MyPage}}]}}]
      const actionSpecDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([
            Type.keywordList([
              [Type.atom("action"), Type.atom("__load_prefetched_page__")],
              [
                Type.atom("params"),
                Type.map([[Type.atom("to"), Type.alias("MyPage")]]),
              ],
            ]),
          ]),
        ],
      ]);

      const dispatch = Hologram.handleUiEvent(
        notIgnoredEvent,
        eventType,
        actionSpecDom,
        defaultTarget,
      );

      dispatch();

      sinon.assert.notCalled(clientSendCommandStub);
      sinon.assert.notCalled(executeActionStub);
      sinon.assert.notCalled(executePrefetchPageActionStub);
      sinon.assert.notCalled(scheduleActionStub);

      const expectedAction = Type.actionStruct({
        name: Type.atom("__load_prefetched_page__"),
        params: Type.map([
          [Type.atom("to"), Type.alias("MyPage")],
          [
            Type.atom("event"),
            Type.map([
              [Type.atom("client_x"), Type.float(10)],
              [Type.atom("client_y"), Type.float(20)],
              [Type.atom("movement_x"), Type.float(5)],
              [Type.atom("movement_y"), Type.float(15)],
              [Type.atom("offset_x"), Type.float(30)],
              [Type.atom("offset_y"), Type.float(40)],
              [Type.atom("page_x"), Type.float(1)],
              [Type.atom("page_y"), Type.float(2)],
              [Type.atom("pointer_type"), Type.atom("mouse")],
              [Type.atom("screen_x"), Type.float(100)],
              [Type.atom("screen_y"), Type.float(200)],
            ]),
          ],
        ]),
        target: defaultTarget,
      });

      sinon.assert.calledOnceWithExactly(
        executeLoadPrefetchedPageActionStub,
        expectedAction,
        notIgnoredEvent.target,
      );
    });

    it("prefetch page action", () => {
      // Spec DOM: [expression: {[action: :__prefetch_page__, params: %{to: MyPage}]}],
      // which is equivalent to [{:expression, {[{:action, :__prefetch_page__}, {:params, %{to: MyPage}}]}}]
      const actionSpecDom = Type.keywordList([
        [
          Type.atom("expression"),
          Type.tuple([
            Type.keywordList([
              [Type.atom("action"), Type.atom("__prefetch_page__")],
              [
                Type.atom("params"),
                Type.map([[Type.atom("to"), Type.alias("MyPage")]]),
              ],
            ]),
          ]),
        ],
      ]);

      const dispatch = Hologram.handleUiEvent(
        notIgnoredEvent,
        eventType,
        actionSpecDom,
        defaultTarget,
      );

      dispatch();

      sinon.assert.notCalled(clientSendCommandStub);
      sinon.assert.notCalled(executeActionStub);
      sinon.assert.notCalled(executeLoadPrefetchedPageActionStub);
      sinon.assert.notCalled(scheduleActionStub);

      const expectedAction = Type.actionStruct({
        name: Type.atom("__prefetch_page__"),
        params: Type.map([
          [Type.atom("to"), Type.alias("MyPage")],
          [
            Type.atom("event"),
            Type.map([
              [Type.atom("client_x"), Type.float(10)],
              [Type.atom("client_y"), Type.float(20)],
              [Type.atom("movement_x"), Type.float(5)],
              [Type.atom("movement_y"), Type.float(15)],
              [Type.atom("offset_x"), Type.float(30)],
              [Type.atom("offset_y"), Type.float(40)],
              [Type.atom("page_x"), Type.float(1)],
              [Type.atom("page_y"), Type.float(2)],
              [Type.atom("pointer_type"), Type.atom("mouse")],
              [Type.atom("screen_x"), Type.float(100)],
              [Type.atom("screen_y"), Type.float(200)],
            ]),
          ],
        ]),
        target: defaultTarget,
      });

      sinon.assert.calledOnceWithExactly(
        executePrefetchPageActionStub,
        expectedAction,
        notIgnoredEvent.target,
      );
    });

    it("command", () => {
      const dispatch = Hologram.handleUiEvent(
        notIgnoredEvent,
        eventType,
        commandSpecDom,
        defaultTarget,
      );

      dispatch();

      sinon.assert.notCalled(executeActionStub);
      sinon.assert.notCalled(executeLoadPrefetchedPageActionStub);
      sinon.assert.notCalled(executePrefetchPageActionStub);
      sinon.assert.notCalled(scheduleActionStub);

      sinon.assert.calledOnceWithExactly(
        clientSendCommandStub,
        expectedCommand,
        0,
      );
    });

    // The reply's actions carry this stamp, so they are dropped if the page the user clicked on
    // has been left by the time they land.
    it("sends a command stamped with the page the event happened on", () => {
      try {
        Hologram.domEpoch = 2;
        Hologram.registryEpoch = 2;

        const dispatch = Hologram.handleUiEvent(
          notIgnoredEvent,
          eventType,
          commandSpecDom,
          defaultTarget,
        );

        dispatch();

        sinon.assert.calledOnceWithExactly(
          clientSendCommandStub,
          expectedCommand,
          2,
        );
      } finally {
        Hologram.domEpoch = 0;
        Hologram.registryEpoch = 0;
      }
    });

    // A statement about the registries, not a scenario the browser reaches: the markup a forward
    // navigation patches in carries no bindings until the mount wires them. What it pins is that
    // a command is never built from a registry that answers for another page than the one on
    // screen.
    it("drops a command dispatched while the destination is still mounting", () => {
      const warnStub = sinon.stub(console, "warn");

      try {
        Hologram.domEpoch = 1;

        const dispatch = Hologram.handleUiEvent(
          notIgnoredEvent,
          eventType,
          commandSpecDom,
          defaultTarget,
        );

        dispatch();

        sinon.assert.notCalled(clientSendCommandStub);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped a command dispatched on a page that has been left:",
          ":my_command",
        );
      } finally {
        Hologram.domEpoch = 0;
        warnStub.restore();
      }
    });

    // The mount that follows a history restore counts the restored page as the mounted one from
    // its start, but the left page's markup, with its bindings, stays on screen until the mount's
    // first render replaces it a frame later. A click on it in that frame carries the restored
    // page's epoch.
    it("drops a command dispatched before the mount's first render", () => {
      const warnStub = sinon.stub(console, "warn");

      try {
        Hologram.isMounting = true;

        const dispatch = Hologram.handleUiEvent(
          notIgnoredEvent,
          eventType,
          commandSpecDom,
          defaultTarget,
        );

        dispatch();

        sinon.assert.notCalled(clientSendCommandStub);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped a command dispatched on a page that has been left:",
          ":my_command",
        );
      } finally {
        Hologram.isMounting = false;
        warnStub.restore();
      }
    });

    // The mirror window, opened by a history restoration: the registry has moved on to the page
    // being restored while the page the user clicked is still on screen, so the command comes from
    // a page that has been left and is not sent at all.
    it("drops a command from a page a restore has moved past", () => {
      const warnStub = sinon.stub(console, "warn");

      try {
        Hologram.registryEpoch = 1;

        const dispatch = Hologram.handleUiEvent(
          notIgnoredEvent,
          eventType,
          commandSpecDom,
          defaultTarget,
        );

        dispatch();

        sinon.assert.notCalled(clientSendCommandStub);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped a command dispatched on a page that has been left:",
          ":my_command",
        );
      } finally {
        Hologram.registryEpoch = 0;
        warnStub.restore();
      }
    });

    // A debounce or a throttle can hold the dispatch across a navigation. The command still
    // belongs to the page the user was looking at, which has been left by the time it fires.
    it("drops a deferred command whose page was left before it fired", () => {
      const warnStub = sinon.stub(console, "warn");

      try {
        const dispatch = Hologram.handleUiEvent(
          notIgnoredEvent,
          eventType,
          commandSpecDom,
          defaultTarget,
        );

        // A navigation between the event and the dispatch it was held back from.
        Hologram.domEpoch = 1;

        dispatch();

        sinon.assert.notCalled(clientSendCommandStub);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped a command dispatched on a page that has been left:",
          ":my_command",
        );
      } finally {
        Hologram.domEpoch = 0;
        warnStub.restore();
      }
    });

    it("does not prevent default when isDefaultAllowed is true", () => {
      // KeyboardEvent.isDefaultAllowed is true
      const preventDefault = sinon.spy();

      const keyboardEvent = {
        altKey: false,
        code: "Enter",
        ctrlKey: false,
        key: "Enter",
        metaKey: false,
        repeat: false,
        shiftKey: false,
        preventDefault,
        target: {id: "dummy_node"},
      };

      const dispatch = Hologram.handleUiEvent(
        keyboardEvent,
        "keydown",
        actionSpecDom,
        defaultTarget,
      );

      dispatch();

      sinon.assert.notCalled(preventDefault);
      sinon.assert.calledOnce(executeActionStub);
    });

    it("prevents default when isDefaultAllowed is false", () => {
      // SubmitEvent.isDefaultAllowed is false, so a native form submit is prevented by default

      const preventDefault = sinon.spy();

      const submitEvent = {
        target: document.createElement("form"),
        preventDefault,
      };

      Hologram.handleUiEvent(
        submitEvent,
        "submit",
        actionSpecDom,
        defaultTarget,
      );

      sinon.assert.calledOnce(preventDefault);
    });

    it("allows the default when allowDefault is set", () => {
      // The binding's allow_default modifier opts out of the framework preventDefault, even for
      // an isDefaultAllowed: false event like submit.

      const preventDefault = sinon.spy();

      const submitEvent = {
        target: document.createElement("form"),
        preventDefault,
      };

      const dispatch = Hologram.handleUiEvent(
        submitEvent,
        "submit",
        actionSpecDom,
        defaultTarget,
        true,
      );

      dispatch();

      sinon.assert.notCalled(preventDefault);
      sinon.assert.calledOnce(executeActionStub);
    });

    it("prevents the default of a drop", () => {
      // DropEvent.isDefaultAllowed is false, so the browser doesn't open the dropped file or link

      const preventDefault = sinon.spy();

      const dropEvent = {
        type: "drop",
        dataTransfer: null,
        preventDefault,
        target: {id: "dummy_node"},
      };

      Hologram.handleUiEvent(dropEvent, "drop", actionSpecDom, defaultTarget);

      sinon.assert.calledOnce(preventDefault);
    });

    it("allows the default of a drop when allowDefault is set", () => {
      const preventDefault = sinon.spy();

      const dropEvent = {
        type: "drop",
        dataTransfer: null,
        preventDefault,
        target: {id: "dummy_node"},
      };

      const dispatch = Hologram.handleUiEvent(
        dropEvent,
        "drop",
        actionSpecDom,
        defaultTarget,
        true,
      );

      dispatch();

      sinon.assert.notCalled(preventDefault);
      sinon.assert.calledOnce(executeActionStub);
    });

    it("doesn't prevent the default of a dragstart", () => {
      // DragEvent.isDefaultAllowed is true, since a dragstart's default starts the drag

      const preventDefault = sinon.spy();

      const dragStartEvent = {
        type: "dragstart",
        dataTransfer: null,
        preventDefault,
        target: {id: "dummy_node"},
      };

      const dispatch = Hologram.handleUiEvent(
        dragStartEvent,
        "dragstart",
        actionSpecDom,
        defaultTarget,
      );

      dispatch();

      sinon.assert.notCalled(preventDefault);
      sinon.assert.calledOnce(executeActionStub);
    });

    it("puts the placeholder on a dragstart and leaves it out of the payload", () => {
      // DragEvent.prepareEvent puts the placeholder a drag needs to start in Firefox.

      const items = [];
      const types = [];

      const dataTransfer = {
        dropEffect: "none",
        effectAllowed: "uninitialized",
        getData: () => "hologram",
        items,
        setData: sinon.spy((type) => {
          items.push({kind: "string", type});
          types.push(type);
        }),
        types,
      };

      const dragStartEvent = {
        ...notIgnoredEvent,
        type: "dragstart",
        dataTransfer,
      };

      const dispatch = Hologram.handleUiEvent(
        dragStartEvent,
        "dragstart",
        commandSpecDom,
        defaultTarget,
      );

      dispatch();

      sinon.assert.calledOnceWithExactly(
        dataTransfer.setData,
        "application/x-hologram",
        "hologram",
      );

      const dataTransferDetails = Type.map([
        [Type.atom("data"), Type.map()],
        [Type.atom("drop_effect"), Type.atom("none")],
        [
          Type.atom("effects_allowed"),
          Type.map([
            [Type.atom("copy"), Type.boolean(true)],
            [Type.atom("link"), Type.boolean(true)],
            [Type.atom("move"), Type.boolean(true)],
          ]),
        ],
        [Type.atom("files"), Type.list()],
        [Type.atom("items"), Type.list()],
        [Type.atom("types"), Type.list()],
      ]);

      const expectedEvent = Type.map([
        [Type.atom("client_x"), Type.float(10)],
        [Type.atom("client_y"), Type.float(20)],
        [Type.atom("data_transfer"), dataTransferDetails],
        [Type.atom("movement_x"), Type.float(5)],
        [Type.atom("movement_y"), Type.float(15)],
        [Type.atom("offset_x"), Type.float(30)],
        [Type.atom("offset_y"), Type.float(40)],
        [Type.atom("page_x"), Type.float(1)],
        [Type.atom("page_y"), Type.float(2)],
        [Type.atom("screen_x"), Type.float(100)],
        [Type.atom("screen_y"), Type.float(200)],
      ]);

      sinon.assert.calledOnceWithExactly(
        clientSendCommandStub,
        Type.commandStruct({
          name: Type.atom("my_command"),
          params: Type.map([[Type.atom("event"), expectedEvent]]),
          target: defaultTarget,
        }),
        0,
      );
    });

    it("doesn't prepare a dragstart for a disabled binding", () => {
      // A nil $drag_start leaves the drag alone, so it doesn't start in Firefox.

      const dataTransfer = {setData: sinon.spy(), types: []};

      const dragStartEvent = {
        type: "dragstart",
        dataTransfer,
        preventDefault: () => null,
        target: {id: "dummy_node"},
      };

      Hologram.handleUiEvent(
        dragStartEvent,
        "dragstart",
        disabledSpecDom,
        defaultTarget,
      );

      sinon.assert.notCalled(dataTransfer.setData);
    });

    it("prevents the default when forcePreventDefault is set", () => {
      // The binding's prevent_default modifier forces the framework preventDefault, even for an
      // isDefaultAllowed: true event like keydown.

      const preventDefault = sinon.spy();

      const keyboardEvent = {
        altKey: false,
        code: "Enter",
        ctrlKey: false,
        key: "Enter",
        metaKey: false,
        repeat: false,
        shiftKey: false,
        preventDefault,
        target: {id: "dummy_node"},
      };

      const dispatch = Hologram.handleUiEvent(
        keyboardEvent,
        "keydown",
        actionSpecDom,
        defaultTarget,
        false,
        false,
        true,
      );

      dispatch();

      sinon.assert.calledOnce(preventDefault);
      sinon.assert.calledOnce(executeActionStub);
    });

    it("does not stop propagation by default", () => {
      const stopPropagation = sinon.spy();

      const submitEvent = {
        target: document.createElement("form"),
        preventDefault: () => null,
        stopPropagation,
      };

      const dispatch = Hologram.handleUiEvent(
        submitEvent,
        "submit",
        actionSpecDom,
        defaultTarget,
      );

      dispatch();

      sinon.assert.notCalled(stopPropagation);
      sinon.assert.calledOnce(executeActionStub);
    });

    it("stops propagation when stopPropagation is set", () => {
      // The binding's stop_propagation modifier stops the event from bubbling past the bound
      // element while the action still dispatches.

      const stopPropagation = sinon.spy();

      const submitEvent = {
        target: document.createElement("form"),
        preventDefault: () => null,
        stopPropagation,
      };

      const dispatch = Hologram.handleUiEvent(
        submitEvent,
        "submit",
        actionSpecDom,
        defaultTarget,
        false,
        true,
      );

      dispatch();

      sinon.assert.calledOnce(stopPropagation);
      sinon.assert.calledOnce(executeActionStub);
    });

    it("does not stop propagation when the event is ignored", () => {
      // ClickEvent ignores a Ctrl+click, so the event edge work doesn't run for it.

      const stopPropagation = sinon.spy();

      const ignoredEvent = {
        clientX: 10,
        clientY: 20,
        movementX: 5,
        movementY: 15,
        offsetX: 30,
        offsetY: 40,
        pageX: 1,
        pageY: 2,
        pointerType: "mouse",
        screenX: 100,
        screenY: 200,
        ctrlKey: true,
        preventDefault: () => null,
        stopPropagation,
      };

      Hologram.handleUiEvent(
        ignoredEvent,
        eventType,
        actionSpecDom,
        defaultTarget,
        false,
        true,
      );

      sinon.assert.notCalled(stopPropagation);
    });

    it("tolerates an event payload without a stopPropagation method", () => {
      // A resize binding's ResizeObserverEntry is not a DOM event and has no stopPropagation
      // method, so the call is skipped instead of crashing.

      const resizeObserverEntry = {
        target: {},
        borderBoxSize: [{blockSize: 10, inlineSize: 20}],
        contentBoxSize: [{blockSize: 8, inlineSize: 18}],
        devicePixelContentBoxSize: [{blockSize: 20, inlineSize: 40}],
      };

      const dispatch = Hologram.handleUiEvent(
        resizeObserverEntry,
        "resize",
        actionSpecDom,
        defaultTarget,
        false,
        true,
      );

      dispatch();

      sinon.assert.calledOnce(executeActionStub);
    });

    it("tolerates an event payload without a preventDefault method", () => {
      // A resize binding's ResizeObserverEntry is not a DOM event and has no preventDefault
      // method, so a forced preventDefault is skipped instead of crashing.

      const resizeObserverEntry = {
        target: {},
        borderBoxSize: [{blockSize: 10, inlineSize: 20}],
        contentBoxSize: [{blockSize: 8, inlineSize: 18}],
        devicePixelContentBoxSize: [{blockSize: 20, inlineSize: 40}],
      };

      const dispatch = Hologram.handleUiEvent(
        resizeObserverEntry,
        "resize",
        actionSpecDom,
        defaultTarget,
        false,
        false,
        true,
      );

      dispatch();

      sinon.assert.calledOnce(executeActionStub);
    });

    it("returns null for a disabled binding", () => {
      const result = Hologram.handleUiEvent(
        notIgnoredEvent,
        eventType,
        disabledSpecDom,
        defaultTarget,
      );

      assert.isNull(result);

      sinon.assert.notCalled(clientSendCommandStub);
      sinon.assert.notCalled(executeActionStub);
      sinon.assert.notCalled(executeLoadPrefetchedPageActionStub);
      sinon.assert.notCalled(executePrefetchPageActionStub);
      sinon.assert.notCalled(scheduleActionStub);
    });

    it("does not prevent default for a disabled binding", () => {
      // SubmitEvent.isDefaultAllowed is false, so an enabled binding would prevent the default.

      const preventDefault = sinon.spy();

      const submitEvent = {
        target: document.createElement("form"),
        preventDefault,
      };

      Hologram.handleUiEvent(
        submitEvent,
        "submit",
        disabledSpecDom,
        defaultTarget,
      );

      sinon.assert.notCalled(preventDefault);
    });

    it("does not stop propagation for a disabled binding when stopPropagation is set", () => {
      const stopPropagation = sinon.spy();

      const submitEvent = {
        target: document.createElement("form"),
        preventDefault: () => null,
        stopPropagation,
      };

      Hologram.handleUiEvent(
        submitEvent,
        "submit",
        disabledSpecDom,
        defaultTarget,
        false,
        true,
      );

      sinon.assert.notCalled(stopPropagation);
    });

    it("dispatches a reach event with an empty payload", () => {
      const dispatch = Hologram.handleUiEvent(
        {target: {id: "dummy_node"}},
        "reach_bottom",
        actionSpecDom,
        defaultTarget,
      );

      dispatch();

      const expectedAction = Type.actionStruct({
        name: Type.atom("my_action"),
        params: Type.map([[Type.atom("event"), Type.map()]]),
        target: defaultTarget,
      });

      sinon.assert.calledOnceWithExactly(
        executeActionStub,
        expectedAction,
        0,
        0,
      );
    });
  });

  describe("loadNewPage()", () => {
    let assignedUrls, assignStub, fetchPageStub;

    // A payload field holds a term the way the server sends it: serialized, and already parsed
    // along with the rest of the response.
    const serialized = (term) =>
      JSON.parse(Serializer.serialize(term, "server"));

    const module7 = Type.atom("Elixir.Hologram.Test.Fixtures.Module7");
    const serializedModule7 = serialized(module7);
    const serializedNoParams = serialized(Type.map());

    // Built once: some tests stub the serializer to watch what the page snapshot saves.
    const serializedEmptyList = serialized(Type.list());

    const redirectTo = (to, serializedPageModule = serializedModule7) => ({
      pageModule: serializedPageModule,
      pageParams: serializedNoParams,
      to: to,
      type: "redirect",
    });

    // The wire form: an element is [tagName, attributes, children], attributes are a flat
    // name/value run, and text is a bare string.
    const wireElement = (tagName, attributes = [], children = []) => [
      tagName,
      attributes,
      children,
    ];

    const bundlePath = (pageDigest) =>
      `/hologram/page-Hologram.Test.Fixtures.Module7-${pageDigest}.js`;

    const wireBundleScript = (pageDigest) =>
      wireElement("script", ["src", bundlePath(pageDigest)]);

    // What the server sends: the whole document, the page's own bundle script included.
    const treeFor = (pageDigest, bodyText) => [
      wireElement(
        "html",
        [],
        [
          wireElement("head", [], [wireBundleScript(pageDigest)]),
          wireElement("body", [], [bodyText]),
        ],
      ),
    ];

    // The mount data the server used to write into an inline script, carried as payload fields.
    const serializedComponentRegistry = serialized(
      Type.map([
        [
          Type.bitstring("page"),
          Type.map([
            [Type.atom("module"), module7],
            [
              Type.atom("struct"),
              Type.componentStruct({
                state: Type.map([[Type.atom("count"), Type.integer(7)]]),
              }),
            ],
          ]),
        ],
      ]),
    );

    const payloadFor = (pageDigest, bodyText = "page content") => ({
      componentRegistry: serializedComponentRegistry,
      pageDigest: pageDigest,
      pageModule: serializedModule7,
      pageParams: serializedNoParams,
      selfEchoes: serializedEmptyList,
      subReceiptAdds: serializedEmptyList,
      subReceiptDrops: serializedEmptyList,
      tree: treeFor(pageDigest, bodyText),
      type: "page",
    });

    const bundleScript = (pageDigest) =>
      document.head.querySelector(`script[src="${bundlePath(pageDigest)}"]`);

    const chunkScript = (chunkDigest) =>
      document.head.querySelector(
        `script[src="/hologram/chunk-${chunkDigest}.js"]`,
      );

    // The page a navigation patches against, which on a document load is the render mirrored
    // onto what the server sent.
    const seedCurrentPage = () => {
      Hologram.virtualDocument = Vdom.mirror(
        Renderer.renderTree(
          Renderer.decodeTree(treeFor("current", "current page content")),
        ),
        document.documentElement,
      );
    };

    // Takes the fetched bundles out of the document and forgets them, with what waited for them.
    const removeBundleScripts = () => {
      document.head
        .querySelectorAll("script[src^='/hologram/']")
        .forEach((script) => script.remove());

      ScriptRegistry.statuses.clear();
      MountGate.require([]);
      MountGate.cancel();
    };

    // The page has had its first render: a popstate before it waits for it (see
    // handlePopstateEvent()).
    beforeEach(() => {
      assignedUrls = [];

      assignStub = sinon
        .stub(Hologram, "navigateBrowserTo")
        .callsFake((url) => assignedUrls.push(url));

      fetchPageStub = sinon.stub(Client, "fetchPage");
      Hologram.bootState = "rendered";
    });

    afterEach(() => {
      Client.fetchPage.restore();
      assignStub.restore();
      Hologram.bootState = "pending";

      // A navigation opens a transition window and only a mount closes it, which these tests
      // never reach - so it is closed here rather than left open for whatever runs next. The
      // same goes for the queue a held action waits in and the gate a reached mount sets.
      Hologram.domEpoch = 0;
      Hologram.registryEpoch = 0;
      Hologram.isMounting = false;
      ActionQueue.entries = [];
    });

    // A page the client cannot ask for is one only the browser can reach.
    it("hands a redirect target that names no page to the browser", async () => {
      await Hologram.loadNewPage("/clicked", {
        to: "https://example.com/x",
        type: "redirect",
      });

      assert.deepStrictEqual(assignedUrls, ["https://example.com/x"]);
      sinon.assert.notCalled(fetchPageStub);
    });

    // The hop was asked for before the server stopped serving the tab, and answered after.
    it("waits for the store before handing over a redirect hop that names no page in a tab stopped meanwhile", async () => {
      let notPage, record;

      fetchPageStub.callsFake((_toParam, _onSuccess, onNotPage) => {
        notPage = onNotPage;
      });

      await Hologram.loadNewPage("/clicked", redirectTo("/target"));

      Hologram.dataLayer = {
        saved: () =>
          new Promise((resolve) => {
            record = resolve;
          }),
        stopped: () => true,
      };

      try {
        notPage();

        await waitForEventLoop();

        assert.deepStrictEqual(assignedUrls, []);

        record();

        await waitForEventLoop();

        assert.deepStrictEqual(assignedUrls, ["/target"]);
      } finally {
        Hologram.dataLayer = null;
      }
    });

    // Going back or forward, or another click, while the redirect's target was being fetched.
    it("lets go of the claim of a redirect target a later navigation took over from", async () => {
      let success;

      fetchPageStub.callsFake((_toParam, onSuccess, _onNotPage) => {
        success = onSuccess;
      });

      await Hologram.loadNewPage("/clicked", redirectTo("/target"));

      Hologram.navigationCount += 1;

      const claim = App.subscriptionReceiptRegistry.claim();

      try {
        await success({claimedSubReceipts: claim, type: "page"});

        assert.isFalse(App.subscriptionReceiptRegistry.claims.has(claim));
      } finally {
        App.subscriptionReceiptRegistry.releaseClaims();
      }
    });

    // A response a page's middleware wrote itself, or a target outside the app.
    describe("an answer only the browser can show", () => {
      const sectionUrl = () =>
        `${window.location.pathname}${window.location.search}#section`;

      let notPage, pushStateStub, record, reloadStub, replaceLocationStub;
      let replaceStateStub;

      beforeEach(() => {
        fetchPageStub.callsFake((_toParam, _onSuccess, onNotPage) => {
          notPage = onNotPage;
        });

        pushStateStub = sinon.stub(history, "pushState");
        reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");
        replaceLocationStub = sinon.stub(Hologram, "replaceBrowserLocation");
        replaceStateStub = sinon.stub(history, "replaceState");

        Hologram.dataLayer = {
          saved: () =>
            new Promise((resolve) => {
              record = resolve;
            }),
          stopped: () => false,
        };
      });

      afterEach(() => {
        Hologram.dataLayer = null;
        replaceStateStub.restore();
        replaceLocationStub.restore();
        reloadStub.restore();
        pushStateStub.restore();
      });

      it("waits for the store before leaving for a hop that names no page", async () => {
        await Hologram.loadNewPage("/clicked", redirectTo("/target"));

        notPage();
        await waitForEventLoop();

        assert.deepStrictEqual(assignedUrls, []);

        record();
        await waitForEventLoop();

        assert.deepStrictEqual(assignedUrls, ["/target"]);
      });

      it("waits for the store before leaving for a target outside the app", async () => {
        const loading = Hologram.loadNewPage("/clicked", {
          to: "https://example.com/x",
          type: "redirect",
        });

        await waitForEventLoop();

        assert.deepStrictEqual(assignedUrls, []);

        record();
        await loading;

        assert.deepStrictEqual(assignedUrls, ["https://example.com/x"]);
      });

      it("waits for the store before loading a page whose held code a live reload replaced", async () => {
        const module7 = Type.atom("Elixir.Hologram.Test.Fixtures.Module7");

        globalThis.Hologram.config.liveReload = true;
        LiveReload.recordPageBundle(module7, "old");

        try {
          const loading = Hologram.loadNewPage("/target", payloadFor("new"));

          await waitForEventLoop();

          assert.deepStrictEqual(assignedUrls, []);

          record();
          await loading;

          assert.deepStrictEqual(assignedUrls, ["/target"]);
        } finally {
          globalThis.Hologram.config.liveReload = false;
          LiveReload.pageBundleDigests = new Map();
          LiveReload.requestedPageDigests = new Map();
          LiveReload.releasedPages = new Set();
        }
      });

      it("stays when a navigation begins while the store is awaited", async () => {
        await Hologram.loadNewPage("/clicked", redirectTo("/target"));

        notPage();
        await waitForEventLoop();

        Hologram.navigationCount += 1;

        record();
        await waitForEventLoop();

        assert.deepStrictEqual(assignedUrls, []);
      });

      // An assign to it would only jump within the document and leave this page up.
      it("loads a target a #fragment away from the address bar in a new entry", async () => {
        const url = sectionUrl();

        await Hologram.loadNewPage("/clicked", redirectTo(url));

        notPage();
        record();
        await waitForEventLoop();

        sinon.assert.calledOnceWithExactly(pushStateStub, null, null, url);
        sinon.assert.calledOnce(reloadStub);
        sinon.assert.callOrder(pushStateStub, reloadStub);
        assert.deepStrictEqual(assignedUrls, []);
      });

      // The browser treats a URL ending in # as a jump as well.
      it("loads a target with an empty fragment in a new entry", async () => {
        const url = `${window.location.pathname}${window.location.search}#`;

        await Hologram.loadNewPage("/clicked", redirectTo(url));

        notPage();
        record();
        await waitForEventLoop();

        sinon.assert.calledOnceWithExactly(pushStateStub, null, null, url);
        sinon.assert.calledOnce(reloadStub);
        sinon.assert.callOrder(pushStateStub, reloadStub);
        assert.deepStrictEqual(assignedUrls, []);
      });

      it("loads a target a #fragment away in place of the entry it was meant for", async () => {
        const url = sectionUrl();

        await Hologram.loadNewPage(
          "/entry",
          redirectTo(url),
          0,
          "history-entry-fragment",
        );

        notPage();
        record();
        await waitForEventLoop();

        sinon.assert.calledOnceWithExactly(
          replaceStateStub,
          history.state,
          null,
          url,
        );

        sinon.assert.calledOnce(reloadStub);
        sinon.assert.callOrder(replaceStateStub, reloadStub);
        sinon.assert.notCalled(pushStateStub);
        sinon.assert.notCalled(replaceLocationStub);
      });

      it("assigns the address bar's own URL when it carries no fragment", async () => {
        const url = `${window.location.pathname}${window.location.search}`;

        await Hologram.loadNewPage("/clicked", redirectTo(url));

        notPage();
        record();
        await waitForEventLoop();

        assert.deepStrictEqual(assignedUrls, [url]);
        sinon.assert.notCalled(pushStateStub);
        sinon.assert.notCalled(reloadStub);
      });
    });

    it("follows a redirect by asking for the page it names", async () => {
      fetchPageStub.callsFake((toParam, _onSuccess, _onNotPage) => {
        assert.equal(
          toParam.data[0].value,
          "Elixir.Hologram.Test.Fixtures.Module7",
        );
        return null;
      });

      await Hologram.loadNewPage("/clicked", redirectTo("/target"));

      sinon.assert.calledOnce(fetchPageStub);
    });

    // A redirect can point at a page that redirects again, and a cycle would otherwise fetch
    // forever without anything to show for it.
    it("gives up after too many redirect hops", async () => {
      fetchPageStub.callsFake((_toParam, onSuccess, _onNotPage) =>
        onSuccess(redirectTo("/loop")),
      );

      let thrownError = null;

      try {
        await Hologram.loadNewPage("/clicked", redirectTo("/loop"));
      } catch (error) {
        thrownError = error;
      }

      assert.match(thrownError?.message ?? "", /Too many redirects/);
      assert.isAtMost(fetchPageStub.callCount, 10);
    });

    describe("the snapshot of the page being left", () => {
      let consoleErrorStub,
        originalAssetManifest,
        originalHistoryId,
        pageModuleStub,
        serializeStub;

      beforeEach(() => {
        originalAssetManifest = globalThis.Hologram.assetManifest;

        // The tests have no OPFS, whose write fails and is logged.
        consoleErrorStub = sinon.stub(console, "error");

        // A page is on screen, under an entry of its own, so leaving it saves it.
        pageModuleStub = sinon
          .stub(Hologram, "pageModule")
          .returns(Type.atom("Elixir.Hologram.Test.Fixtures.PageLeft"));

        originalHistoryId = Hologram.historyId;
        Hologram.historyId = "history-left-page";

        globalThis.Hologram.assetManifest = {
          "hologram/data-model.js": "/hologram/data-model-def.js",
          "hologram/runtime.js": "/hologram/runtime-abc.js",
        };

        window.requestAnimationFrame = () => {};
        serializeStub = sinon
          .stub(Serializer, "serialize")
          .returns("serialized");
      });

      afterEach(() => {
        globalThis.Hologram.assetManifest = originalAssetManifest;
        Hologram.historyId = originalHistoryId;
        delete window.requestAnimationFrame;
        pageModuleStub.restore();
        serializeStub.restore();
        consoleErrorStub.restore();
        removeBundleScripts();
        clearIdentityTracker();
        Hologram.pageIdentityPeriod = null;
      });

      it("is stamped with the identity its page was put on screen for", async () => {
        IdentityTracker.init("1.tag-1");
        Hologram.pageIdentityPeriod = IdentityTracker.period;

        await Hologram.loadNewPage("/target", payloadFor("new"));

        const snapshot = serializeStub.firstCall.args[0];

        assert.equal(snapshot.identityPeriod, IdentityTracker.period);
        assert.equal(snapshot.identityTag, "1.tag-1");
      });

      // A logout on the page leaves it holding what both identities put in it, so no document may
      // restore it.
      it("is stamped with no identity tag when the identity changed since its page was put on screen", async () => {
        IdentityTracker.init("1.tag-1");
        const pagePeriod = IdentityTracker.period;
        Hologram.pageIdentityPeriod = pagePeriod;
        IdentityTracker.observe("2.tag-2");

        await Hologram.loadNewPage("/target", payloadFor("new"));

        const snapshot = serializeStub.firstCall.args[0];

        assert.equal(snapshot.identityPeriod, pagePeriod);
        assert.isNull(snapshot.identityTag);
      });

      it("is stamped with the code it was taken with", async () => {
        const originalChunksDigest = globalThis.Hologram.chunksDigest;
        globalThis.Hologram.chunksDigest = "ghi";

        try {
          await Hologram.loadNewPage("/target", payloadFor("new"));
        } finally {
          globalThis.Hologram.chunksDigest = originalChunksDigest;
        }

        const snapshot = serializeStub.firstCall.args[0];

        // No page is mounted in these tests, so the tab holds no bundle for one.
        assert.isNull(snapshot.pageDigest);
        assert.equal(snapshot.runtimeDigest, "abc");
        assert.equal(snapshot.dataModelBundleDigest, "def");
        assert.equal(snapshot.chunksDigest, "ghi");
      });

      it("is stamped with no runtime, data model or chunks digest when the boot data names none", async () => {
        const originalChunksDigest = globalThis.Hologram.chunksDigest;
        globalThis.Hologram.assetManifest = {};
        delete globalThis.Hologram.chunksDigest;

        try {
          await Hologram.loadNewPage("/target", payloadFor("new"));
        } finally {
          globalThis.Hologram.chunksDigest = originalChunksDigest;
        }

        const snapshot = serializeStub.firstCall.args[0];

        assert.isNull(snapshot.runtimeDigest);
        assert.isNull(snapshot.dataModelBundleDigest);
        assert.isNull(snapshot.chunksDigest);
      });

      // The state a snapshot holds can carry values of struct types whose protocol implementations
      // only chunks have, so the snapshot names the chunks to load before it is restored.
      it("names the chunks the tab has loaded", async () => {
        Hologram.requestChunks(["SNAPSHOT1", "SNAPSHOT2", "SNAPSHOT3"]);

        ScriptRegistry.statuses.set("SNAPSHOT1", "loaded");
        ScriptRegistry.statuses.set("SNAPSHOT2", "failed");

        await Hologram.loadNewPage("/target", payloadFor("new"));

        const snapshot = serializeStub.firstCall.args[0];

        assert.deepStrictEqual(snapshot.chunkDigests, ["SNAPSHOT1"]);
      });

      // A document loaded later has no other way to get back the numbers the page was showing.
      it("holds the counts the data layer says the page is showing", async () => {
        const carriedCounts = [["App.Page/total/", 42, ["App.Task"]]];

        Hologram.dataLayer = {
          pageAnswers: () => [],
          pageCounts: () => carriedCounts,
          saved: async () => null,
          stopped: () => false,
        };

        try {
          await Hologram.loadNewPage("/target", payloadFor("new"));
        } finally {
          Hologram.dataLayer = null;
        }

        const snapshot = serializeStub.firstCall.args[0];

        assert.deepStrictEqual(snapshot.carriedCounts, carriedCounts);
      });

      it("holds the answers the data layer says the page is showing", async () => {
        const lazyAnswers = [["c1/App.Page/total", {count: 42, key: "{}"}]];

        Hologram.dataLayer = {
          pageAnswers: () => lazyAnswers,
          pageCounts: () => [],
          saved: async () => null,
          stopped: () => false,
        };

        try {
          await Hologram.loadNewPage("/target", payloadFor("new"));
        } finally {
          Hologram.dataLayer = null;
        }

        const snapshot = serializeStub.firstCall.args[0];

        assert.deepStrictEqual(snapshot.lazyAnswers, lazyAnswers);
      });

      it("holds no answers in a build with no data layer", async () => {
        await Hologram.loadNewPage("/target", payloadFor("new"));

        const snapshot = serializeStub.firstCall.args[0];

        assert.deepStrictEqual(snapshot.lazyAnswers, []);
      });

      it("holds no counts in a build with no data layer", async () => {
        await Hologram.loadNewPage("/target", payloadFor("new"));

        const snapshot = serializeStub.firstCall.args[0];

        assert.deepStrictEqual(snapshot.carriedCounts, []);
      });
    });

    // Between a navigation's frame and its page's mount, the page on screen is the new one under
    // the new entry, while the registry still holds the page it was left from.
    describe("a page on its way", () => {
      let consoleErrorStub,
        frames,
        originalHistoryId,
        originalPagePath,
        originalPageUrl,
        originalUrl,
        pageModuleStub,
        reloadStub;

      // The snapshot saved under the given entry and URL. jsdom has no OPFS, so saves go to session
      // storage.
      const savedSnapshot = (historyId, url) => {
        const serialized = sessionStorage.getItem(
          Hologram.pageSnapshotKey(historyId, url),
        );

        return serialized === null
          ? null
          : Deserializer.deserialize(serialized);
      };

      // Puts the page on screen, the bundle it waits on not loaded yet, and returns its entry's
      // id.
      const showPage = async (url, pageDigest) => {
        await Hologram.loadNewPage(url, payloadFor(pageDigest));
        frames.splice(0).forEach((frame) => frame());
        await waitForEventLoop();

        return Hologram.historyId;
      };

      beforeEach(() => {
        originalHistoryId = Hologram.historyId;
        originalPagePath = Hologram.pagePath;
        originalPageUrl = Hologram.pageUrl;
        originalUrl = window.location.href;

        // The tests have no OPFS, whose write fails and is logged.
        consoleErrorStub = sinon.stub(console, "error");
        reloadStub = sinon.stub(Hologram, "reloadHistoryEntry");

        // A page is on screen, under an entry of its own, so leaving it saves it.
        pageModuleStub = sinon
          .stub(Hologram, "pageModule")
          .returns(Type.atom("Elixir.Hologram.Test.Fixtures.PageLeft"));

        Hologram.historyId = "history-left-page";
        Hologram.isPageOnItsWay = false;

        frames = [];
        window.requestAnimationFrame = (callback) => frames.push(callback);

        seedCurrentPage();
        sessionStorage.clear();
      });

      afterEach(() => {
        delete window.requestAnimationFrame;
        pageModuleStub.restore();
        reloadStub.restore();
        consoleErrorStub.restore();
        removeBundleScripts();
        sessionStorage.clear();

        history.replaceState(null, "", originalUrl);
        Hologram.historyId = originalHistoryId;
        Hologram.isPageOnItsWay = false;
        Hologram.pagePath = originalPagePath;
        Hologram.pageUrl = originalPageUrl;
      });

      it("is not saved under its entry on a popstate", async () => {
        const historyId = await showPage("/target", "on-its-way-1");

        await Hologram.handlePopstateEvent({state: "history-elsewhere"});
        await waitForEventLoop();

        assert.isNull(savedSnapshot(historyId, "/target"));
      });

      it("is not saved under its entry on a beforeunload", async () => {
        const historyId = await showPage("/target", "on-its-way-2");

        Hologram.handleBeforeunloadEvent();

        assert.isNull(savedSnapshot(historyId, "/target"));
      });

      it("is not saved under its entry when a navigation takes over", async () => {
        const historyId = await showPage("/target", "on-its-way-3");

        await Hologram.loadNewPage("/second", payloadFor("on-its-way-4"));
        await waitForEventLoop();

        assert.isNull(savedSnapshot(historyId, "/target"));
      });

      it("is saved under its entry once its mount has taken in its data", async () => {
        const historyId = await showPage("/target", "on-its-way-5");

        // The page's bundle isn't recorded, so the tests after don't find its code in the tab. The
        // mount is stopped right after the registry takes the page in, before its first render.
        const recording = sinon.stub(LiveReload, "recordPageBundle");

        Hologram.dataLayer = {
          ingestMountData: () => {
            throw new Error("mount failed");
          },
          reconnectIfFollowed: () => null,
        };

        try {
          ScriptRegistry.statuses.set("on-its-way-5", "loaded");
          assert.throws(() => MountGate.settle(), "mount failed");
        } finally {
          Hologram.dataLayer = null;
          recording.restore();
          Hologram.isMounting = false;
        }

        // The page on screen is the one that mounted.
        pageModuleStub.restore();

        const componentRegistryEntries = ComponentRegistry.entries;

        try {
          Hologram.handleBeforeunloadEvent();
        } finally {
          ComponentRegistry.clear();
        }

        const snapshot = savedSnapshot(historyId, "/target");

        assert.deepStrictEqual(snapshot.pageModule, module7);

        assert.deepStrictEqual(
          snapshot.componentRegistryEntries,
          componentRegistryEntries,
        );
      });

      it("leaves the page being left saved under its own entry while a restore waits for the entry's page", async () => {
        const leftPageModule = pageModuleStub();

        const restoredPageModule = Type.atom(
          "Elixir.Hologram.Test.Fixtures.RestoredWhileOnItsWay",
        );

        const originalPageIdentityPeriod = Hologram.pageIdentityPeriod;

        // The entry's snapshot, saved when the browser was there, from a page whose code the tab
        // doesn't hold, for the identity that lasts now.
        IdentityTracker.init("1.tag-1");
        Hologram.pageIdentityPeriod = IdentityTracker.period;
        Hologram.historyId = "history-restored";
        Hologram.pageUrl = "/restored";
        history.replaceState("history-restored", "", "/restored");
        pageModuleStub.returns(restoredPageModule);

        Hologram.handleBeforeunloadEvent();

        Hologram.historyId = "history-left-page";
        Hologram.pageUrl = "/left";
        pageModuleStub.returns(leftPageModule);

        // The restore waits for the digest the server serves the entry's page under.
        const fetchPageDigestStub = sinon
          .stub(Client, "fetchPageDigest")
          .returns(new Promise(() => {}));

        try {
          Hologram.handlePopstateEvent({state: "history-restored"});
          await waitForEventLoop();

          assert.deepStrictEqual(
            Hologram.loadingPageModule(),
            restoredPageModule,
          );

          // What the popstate saved as it left the page.
          sessionStorage.clear();

          Hologram.handleBeforeunloadEvent();
        } finally {
          fetchPageDigestStub.restore();
          clearIdentityTracker();
          Hologram.pageIdentityPeriod = originalPageIdentityPeriod;
        }

        assert.equal(savedSnapshot("history-left-page", "/left").url, "/left");
      });
    });

    describe("a page whose code the tab holds from an earlier visit", () => {
      const module7 = Type.atom("Elixir.Hologram.Test.Fixtures.Module7");

      let requestAnimationFrameSpy;

      beforeEach(() => {
        globalThis.Hologram.config.liveReload = true;

        // The frame's work is the in-app navigation. Not running it keeps these tests about
        // whether it was scheduled at all.
        requestAnimationFrameSpy = sinon.spy();
        window.requestAnimationFrame = requestAnimationFrameSpy;
      });

      afterEach(() => {
        globalThis.Hologram.config.liveReload = false;
        LiveReload.pageBundleDigests = new Map();
        LiveReload.requestedPageDigests = new Map();
        LiveReload.releasedPages = new Set();
        delete window.requestAnimationFrame;
      });

      it("is handed to the browser when the server has rebuilt it since", async () => {
        LiveReload.recordPageBundle(module7, "old");

        await Hologram.loadNewPage("/target", payloadFor("new"));

        assert.deepStrictEqual(assignedUrls, ["/target"]);
        sinon.assert.notCalled(requestAnimationFrameSpy);
      });

      it("is shown in the app when its code is current", async () => {
        LiveReload.recordPageBundle(module7, "same");

        await Hologram.loadNewPage("/target", payloadFor("same"));

        assert.deepStrictEqual(assignedUrls, []);
        sinon.assert.calledOnce(requestAnimationFrameSpy);
      });

      it("is shown in the app where live reload does not run", async () => {
        globalThis.Hologram.config.liveReload = false;
        LiveReload.recordPageBundle(module7, "old");

        await Hologram.loadNewPage("/target", payloadFor("new"));

        assert.deepStrictEqual(assignedUrls, []);
        sinon.assert.calledOnce(requestAnimationFrameSpy);
      });
    });

    // The tab keeps the code it holds, whatever digest the server serves the page under now.
    describe("the digest recorded for a page's code", () => {
      let assetManifest,
        assetPathEntries,
        dataLayer,
        frames,
        pageCount = 0,
        pageModule,
        sandbox;

      // The module differs in each test, since the tab holds the code of a page it has mounted.
      const visit = async (pageDigest) => {
        await Hologram.loadNewPage("/target", {
          ...payloadFor(pageDigest),
          pageModule: serialized(pageModule),
        });

        frames.splice(0).forEach((frame) => frame());

        ScriptRegistry.statuses.set(pageDigest, "loaded");
        MountGate.settle();

        frames.splice(0).forEach((frame) => frame());
      };

      beforeEach(() => {
        pageCount += 1;

        pageModule = Type.atom(
          `Elixir.Hologram.Test.Fixtures.RecordedPage${pageCount}`,
        );

        frames = [];
        window.requestAnimationFrame = (callback) => frames.push(callback);

        assetManifest = globalThis.Hologram.assetManifest;
        assetPathEntries = AssetPathRegistry.entries;
        globalThis.Hologram.assetManifest = {};

        dataLayer = {
          actorKeyChanges: () => 0,
          closeBatch: sinon.spy(),
          discardBatch: sinon.spy(),
          ingestMountData: sinon.spy(),
          pageAnswers: () => [],
          pageCounts: () => [],
          restore: sinon.spy(),
          saved: async () => null,
          stopped: () => false,
        };

        Hologram.dataLayer = dataLayer;

        sandbox = sinon.createSandbox();
        sandbox.stub(Hologram, "render");
        sandbox.stub(Hologram, "queueActionsFromServerInits");
        sandbox.stub(Hologram, "queueSelfEchoes");
        sandbox.stub(Sse, "start");
        sandbox.stub(history, "pushState");

        seedCurrentPage();
      });

      afterEach(() => {
        sandbox.restore();
        delete window.requestAnimationFrame;
        globalThis.Hologram.assetManifest = assetManifest;
        globalThis.Hologram.config.liveReload = false;
        AssetPathRegistry.entries = assetPathEntries;
        LiveReload.pageBundleDigests = new Map();
        LiveReload.requestedPageDigests = new Map();
        LiveReload.releasedPages = new Set();
        Hologram.dataLayer = null;
        Hologram.isPageShown = false;
        Hologram.virtualDocument = null;
        ComponentRegistry.clear();
        removeBundleScripts();
      });

      it("is the one a page's first visit loaded", async () => {
        await visit("first");

        sinon.assert.calledOnce(dataLayer.ingestMountData);
        assert.equal(LiveReload.heldPageDigest(pageModule), "first");
      });

      it("stays when the page is visited again after a deploy", async () => {
        await visit("first");
        await visit("second");

        sinon.assert.calledTwice(dataLayer.ingestMountData);
        assert.equal(LiveReload.heldPageDigest(pageModule), "first");
      });

      it("has the page loaded afresh where live reload rebuilt it", async () => {
        globalThis.Hologram.config.liveReload = true;

        await visit("first");
        await visit("second");

        assert.deepStrictEqual(assignedUrls, ["/target"]);
        sinon.assert.calledOnce(dataLayer.ingestMountData);
      });

      it("has the page shown in the app where live reload left it as it was", async () => {
        globalThis.Hologram.config.liveReload = true;

        await visit("first");
        await visit("first");

        assert.deepStrictEqual(assignedUrls, []);
        sinon.assert.calledTwice(dataLayer.ingestMountData);
      });

      it("is the document's for the page its first mount shows", async () => {
        const bootFieldNames = [
          "csrfToken",
          "identityTag",
          "initialChunkDigests",
          "initialPageDigest",
          "instanceId",
          "replicaId",
          "replicaToken",
        ];

        const bootFields = Object.fromEntries(
          bootFieldNames.map((name) => [name, globalThis.Hologram[name]]),
        );

        const block = document.createElement("script");
        block.type = "application/json";
        block.id = "hologram-boot-data";

        block.textContent = JSON.stringify({
          assetManifest: {},
          chunks: [],
          componentRegistry: serializedComponentRegistry,
          pageDigest: "document",
          pageModule: serialized(pageModule),
          pageParams: serializedNoParams,
          selfEchoes: serializedEmptyList,
          subReceiptAdds: serializedEmptyList,
          subReceiptDrops: serializedEmptyList,
        });

        document.body.appendChild(block);

        try {
          Hologram.readBootData();

          Hologram.mountDocument();

          ScriptRegistry.statuses.set("document", "loaded");
          MountGate.settle();

          sinon.assert.calledOnce(dataLayer.ingestMountData);
          assert.equal(LiveReload.heldPageDigest(pageModule), "document");
        } finally {
          block.remove();
          Hologram.readBootData();

          for (const name of bootFieldNames) {
            globalThis.Hologram[name] = bootFields[name];
          }
        }
      });
    });

    // A navigation to a page the server rendered for another user, after a login made outside
    // Hologram: the mount takes up that user. What the page's own scripts dispatched while it
    // was being shown was dispatched for that page, so it still runs.
    describe("a mount that takes up another user", () => {
      let actorKeyChanges,
        assetManifest,
        assetPathEntries,
        executeActionStub,
        frames,
        mountActorKeyChanges,
        pageModule,
        sandbox,
        warnStub;

      let pageCount = 0;

      const actionNamed = (name) =>
        Type.actionStruct({
          name: Type.atom(name),
          params: Type.map(),
          target: Type.bitstring("page"),
        });

      const runFrames = () => frames.splice(0).forEach((frame) => frame());

      beforeEach(() => {
        pageCount += 1;

        pageModule = Type.atom(
          `Elixir.Hologram.Test.Fixtures.UserChangePage${pageCount}`,
        );

        frames = [];
        window.requestAnimationFrame = (callback) => frames.push(callback);

        assetManifest = globalThis.Hologram.assetManifest;
        assetPathEntries = AssetPathRegistry.entries;
        globalThis.Hologram.assetManifest = {};

        actorKeyChanges = 0;
        mountActorKeyChanges = 1;

        Hologram.dataLayer = {
          actorKeyChanges: () => actorKeyChanges,
          ingestMountData: () => {
            actorKeyChanges += mountActorKeyChanges;
          },
          pageAnswers: () => [],
          pageCounts: () => [],
          reconnectIfFollowed: () => null,
          restore: () => null,
          saved: async () => null,
          stopped: () => false,
        };

        sandbox = sinon.createSandbox();
        executeActionStub = sandbox.stub(Hologram, "executeAction");
        sandbox.stub(Hologram, "render");
        sandbox.stub(Hologram, "queueActionsFromServerInits");
        sandbox.stub(Hologram, "queueSelfEchoes");
        sandbox.stub(Sse, "start");
        sandbox.stub(history, "pushState");
        warnStub = sandbox.stub(console, "warn");

        ActionQueue.entries = [];
        seedCurrentPage();
      });

      afterEach(() => {
        sandbox.restore();
        delete window.requestAnimationFrame;
        globalThis.Hologram.assetManifest = assetManifest;
        AssetPathRegistry.entries = assetPathEntries;
        ActionQueue.entries = [];
        Hologram.dataLayer = null;
        Hologram.isPageShown = false;
        Hologram.virtualDocument = null;
        ComponentRegistry.clear();
        LiveReload.pageBundleDigests = new Map();
        LiveReload.requestedPageDigests = new Map();
        LiveReload.releasedPages = new Set();
        removeBundleScripts();
      });

      it("runs what the page dispatched while it was shown, until the user changes again", async () => {
        await Hologram.loadNewPage("/target", {
          ...payloadFor("user-change"),
          pageModule: serialized(pageModule),
        });

        runFrames();

        // The page's scripts have run, and what they dispatched waits for the mount.
        const epoch = Hologram.domEpoch;
        Hologram.enqueueAction(actionNamed("page_action"), epoch);

        // A click on the left page's markup is still dropped, as it would be with no user change.
        Hologram.enqueueAction(actionNamed("left_page_action"), epoch - 1);

        ScriptRegistry.statuses.set("user-change", "loaded");
        MountGate.settle();
        runFrames();

        assert.equal(actorKeyChanges, 1);

        sinon.assert.calledOnceWithExactly(
          executeActionStub,
          actionNamed("page_action"),
          epoch,
          0,
        );

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped an action dispatched on a page that has been left:",
          ":left_page_action",
        );

        // Another change of user after the mount drops what the page dispatched before it.
        actorKeyChanges = 2;
        Hologram.enqueueAction(actionNamed("later_page_action"), epoch, 0);

        sinon.assert.calledOnce(executeActionStub);

        sinon.assert.calledWithExactly(
          warnStub,
          "Hologram: dropped an action that was waiting to run when the logged-in user changed:",
          ":later_page_action",
        );
      });

      it("runs what the page dispatched while it was shown when the tab took up its user before the mount", async () => {
        // The tab takes up the page's user while the page's code loads, from the stream or a
        // handshake, so the mount itself moves the count no further.
        mountActorKeyChanges = 0;

        await Hologram.loadNewPage("/target", {
          ...payloadFor("user-change-early"),
          pageModule: serialized(pageModule),
        });

        runFrames();

        const epoch = Hologram.domEpoch;
        Hologram.enqueueAction(actionNamed("page_action"), epoch);

        actorKeyChanges = 1;

        // Dispatched after the tab took up the page's user.
        Hologram.enqueueAction(actionNamed("later_page_action"), epoch);

        ScriptRegistry.statuses.set("user-change-early", "loaded");
        MountGate.settle();
        runFrames();

        assert.equal(actorKeyChanges, 1);

        sinon.assert.calledTwice(executeActionStub);

        sinon.assert.calledWithExactly(
          executeActionStub.firstCall,
          actionNamed("page_action"),
          epoch,
          0,
        );

        sinon.assert.calledWithExactly(
          executeActionStub.secondCall,
          actionNamed("later_page_action"),
          epoch,
          1,
        );

        sinon.assert.notCalled(warnStub);

        // Another change of user after the mount drops what the page dispatched before it.
        actorKeyChanges = 2;
        Hologram.enqueueAction(actionNamed("last_page_action"), epoch, 0);

        sinon.assert.calledTwice(executeActionStub);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped an action that was waiting to run when the logged-in user changed:",
          ":last_page_action",
        );
      });
      // A push that lands in the window a popstate opens before the mount takes the page's epoch,
      // but was sent for the user the tab followed when it arrived.
      it("drops what the server pushed with the page's epoch before a mount that takes up another user", async () => {
        await Hologram.loadNewPage("/target", {
          ...payloadFor("user-change-pushed"),
          pageModule: serialized(pageModule),
        });

        runFrames();

        const epoch = Hologram.domEpoch;
        Hologram.enqueueAction(actionNamed("pushed_action"), epoch, 0, true);
        Hologram.enqueueAction(actionNamed("page_action"), epoch, 0);

        ScriptRegistry.statuses.set("user-change-pushed", "loaded");
        MountGate.settle();
        runFrames();

        assert.equal(actorKeyChanges, 1);

        sinon.assert.calledOnceWithExactly(
          executeActionStub,
          actionNamed("page_action"),
          epoch,
          0,
        );

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped an action that was waiting to run when the logged-in user changed:",
          ":pushed_action",
        );
      });

      it("runs what the page dispatched between two changes of user during its transition", async () => {
        await Hologram.loadNewPage("/target", {
          ...payloadFor("user-change-twice"),
          pageModule: serialized(pageModule),
        });

        runFrames();

        const epoch = Hologram.domEpoch;
        Hologram.enqueueAction(actionNamed("page_action"), epoch);

        // The tab takes up one user while the page's code loads, then the mount takes up another.
        actorKeyChanges = 1;
        Hologram.enqueueAction(actionNamed("later_page_action"), epoch);

        ScriptRegistry.statuses.set("user-change-twice", "loaded");
        MountGate.settle();
        runFrames();

        assert.equal(actorKeyChanges, 2);

        sinon.assert.calledTwice(executeActionStub);

        sinon.assert.calledWithExactly(
          executeActionStub.firstCall,
          actionNamed("page_action"),
          epoch,
          0,
        );

        sinon.assert.calledWithExactly(
          executeActionStub.secondCall,
          actionNamed("later_page_action"),
          epoch,
          1,
        );

        sinon.assert.notCalled(warnStub);

        // Another change of user after the mount drops what the page dispatched before it.
        actorKeyChanges = 3;
        Hologram.enqueueAction(actionNamed("last_page_action"), epoch, 1);

        sinon.assert.calledTwice(executeActionStub);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped an action that was waiting to run when the logged-in user changed:",
          ":last_page_action",
        );
      });
    });

    // The page the server described is patched in as soon as it arrives, so it is on screen a
    // round trip after it was asked for rather than a round trip plus a bundle plus a render.
    describe("showing the page the server described", () => {
      let patchStub;

      beforeEach(() => {
        // jsdom has no rAF, and the patch runs inside one. Running it now keeps the test reading
        // top to bottom.
        window.requestAnimationFrame = (callback) => callback();
        seedCurrentPage();
      });

      afterEach(() => {
        delete window.requestAnimationFrame;
        Hologram.isPageShown = false;
        Hologram.virtualDocument = null;

        patchStub?.restore();
        patchStub = null;

        removeBundleScripts();
      });

      // The point of carrying the state beside the render: it is readable without any element the
      // patch inserts. No boot data block exists in this tree at all.
      it("makes the page's mount data readable before the patch", async () => {
        await Hologram.loadNewPage("/target", payloadFor("mount-data"));

        // Nothing carried a block, so the mount can only read the payload.
        assert.isNull(document.querySelector("#hologram-boot-data"));
      });

      // That the mount then consumes it is a feature test's job - the mount is not reachable from
      // here, since it needs either the destination's code already registered or its bundle to
      // announce itself. What is provable here is that the payload's fields are decoded during
      // the swap: a field that cannot be read fails it, here a map whose entry is no pair.
      it("decodes the payload's mount data during the swap", async () => {
        const payload = {
          ...payloadFor("bad-registry"),
          componentRegistry: [4, {t: "m", d: ["i1"]}],
        };

        let thrown = null;

        try {
          await Hologram.loadNewPage("/target", payload);
        } catch (error) {
          thrown = error;
        }

        assert.isNotNull(thrown);
      });

      // The property the whole feature rests on: what the server described is on screen while the
      // page's own code is still in flight.
      // An entry with no state is taken for the page on screen only under its path.
      it("records the path the page is shown under", async () => {
        const originalHistoryId = Hologram.historyId;
        const originalPagePath = Hologram.pagePath;

        try {
          await Hologram.loadNewPage("/target-path", payloadFor("path"));

          assert.equal(Hologram.pagePath, "/target-path");
        } finally {
          Hologram.historyId = originalHistoryId;
          Hologram.pagePath = originalPagePath;
        }
      });

      // A snapshot of the page is kept under it.
      it("records the URL the page is shown under", async () => {
        const originalHistoryId = Hologram.historyId;
        const originalPagePath = Hologram.pagePath;
        const originalState = history.state;
        const originalUrl = window.location.href;

        Hologram.isPageAtLocation = false;

        try {
          await Hologram.loadNewPage(
            "/target-path?tab=1#section",
            payloadFor("url"),
          );

          assert.isTrue(Hologram.isPageAtLocation);
          assert.equal(Hologram.pageUrl, "/target-path?tab=1");
        } finally {
          Hologram.historyId = originalHistoryId;
          Hologram.pagePath = originalPagePath;
          history.replaceState(originalState, null, originalUrl);
        }
      });

      // A popstate listener of the app's that runs before Hologram's can stop the event.
      it("ends the wait for a popstate that app code stopped", async () => {
        const originalHistoryId = Hologram.historyId;
        const originalPagePath = Hologram.pagePath;
        const originalState = history.state;
        const originalUrl = window.location.href;

        let listener;

        globalThis.navigation = {
          addEventListener: (_eventName, callback) => {
            listener = callback;
          },
        };

        try {
          Hologram.listenForEntryChange();
          listener({navigationType: "traverse"});

          await Hologram.loadNewPage("/target-path", payloadFor("stopped"));

          // App code changes the URL of the page shown.
          history.replaceState(history.state, null, "/target-path?filter=x");
          listener({navigationType: "replace"});

          assert.equal(Hologram.pageUrl, "/target-path?filter=x");
        } finally {
          delete globalThis.navigation;
          Hologram.historyId = originalHistoryId;
          Hologram.pagePath = originalPagePath;
          history.replaceState(originalState, null, originalUrl);
        }
      });

      it("records the URL of the entry the page goes into", async () => {
        const originalHistoryId = Hologram.historyId;
        const originalPagePath = Hologram.pagePath;

        const originalState = history.state;
        const originalUrl = window.location.href;
        const originalLength = history.length;

        Hologram.isPageAtLocation = false;

        try {
          await Hologram.loadNewPage(
            "/entry-path?tab=1",
            payloadFor("entry-url"),
            0,
            "history-entry-url",
          );

          assert.equal(history.length, originalLength);
          assert.equal(history.state, "history-entry-url");
          assert.isTrue(Hologram.isPageAtLocation);
          assert.equal(Hologram.pageUrl, "/entry-path?tab=1");
        } finally {
          Hologram.historyId = originalHistoryId;
          Hologram.pagePath = originalPagePath;
          history.replaceState(originalState, null, originalUrl);
        }
      });

      it("puts the page on screen before its bundle has run", async () => {
        await Hologram.loadNewPage("/target", payloadFor("aaa", "new content"));

        assert.include(document.body.textContent, "new content");
        assert.equal(ScriptRegistry.statuses.get("aaa"), "requested");
      });

      // The swap advances the epoch of what is displayed while the registry's epoch stays put -
      // the gap between the two is what marks the transition window until the mount closes it.
      it("advances the epoch of what is on screen ahead of the registry", async () => {
        assert.equal(Hologram.domEpoch, 0);
        assert.equal(Hologram.registryEpoch, 0);

        await Hologram.loadNewPage("/target", payloadFor("epoch1"));

        assert.equal(Hologram.domEpoch, 1);
        assert.equal(Hologram.registryEpoch, 0);
      });

      // The destination is on screen from the patch onward, but its mount waits on the bundle -
      // so a dispatch that fires in between would run against a registry that is still the
      // previous page's, and render that page over the destination.
      it("drops a pending action before the destination is patched in", async () => {
        const clock = sinon.useFakeTimers({shouldClearNativeTimers: true});

        const executeActionStub = sinon
          .stub(Hologram, "executeAction")
          .callsFake((_action) => null);

        try {
          Hologram.scheduleAction(
            Type.actionStruct({
              name: Type.atom("stale"),
              params: Type.map(),
              target: cid1,
              delay: Type.integer(100),
            }),
          );

          await Hologram.loadNewPage("/target", payloadFor("ddd"));

          clock.tick(5000);

          sinon.assert.notCalled(executeActionStub);
        } finally {
          clock.restore();
          executeActionStub.restore();
        }
      });

      // Everything the destination arms carries the destination's epoch, and the registry cannot
      // answer for that page until it mounts - so it waits rather than running against the page
      // being left, and rather than being swept.
      it("holds what the destination arms until the mount", async () => {
        const clock = sinon.useFakeTimers({shouldClearNativeTimers: true});

        const executeActionStub = sinon
          .stub(Hologram, "executeAction")
          .callsFake((_action) => null);

        const warnStub = sinon.stub(console, "warn");

        try {
          await Hologram.loadNewPage("/target", payloadFor("fff"));

          const action = Type.actionStruct({
            name: Type.atom("armed_by_destination"),
            params: Type.map(),
            target: cid1,
          });

          Hologram.scheduleAction(action, Hologram.domEpoch);
          clock.tick(5000);

          sinon.assert.notCalled(executeActionStub);

          // A held action and a dropped one both leave executeAction uncalled. The absence of the
          // warning is what says this one is waiting rather than gone.
          sinon.assert.notCalled(warnStub);
        } finally {
          clock.restore();
          executeActionStub.restore();
          warnStub.restore();
        }
      });

      // An action that reasoned about the registry - a server push, a command's reply - was right
      // about the page it saw, but that page is being left, so it goes no further.
      it("drops what reasoned about the page being left", async () => {
        const clock = sinon.useFakeTimers({shouldClearNativeTimers: true});

        const executeActionStub = sinon
          .stub(Hologram, "executeAction")
          .callsFake((_action) => null);

        const warnStub = sinon.stub(console, "warn");

        try {
          await Hologram.loadNewPage("/target", payloadFor("iii"));

          Hologram.scheduleAction(
            Type.actionStruct({
              name: Type.atom("armed_by_the_registry"),
              params: Type.map(),
              target: cid1,
            }),
          );

          clock.tick(5000);

          sinon.assert.notCalled(executeActionStub);
          sinon.assert.calledOnce(warnStub);
        } finally {
          clock.restore();
          executeActionStub.restore();
          warnStub.restore();
        }
      });

      // The widest window a dispatch can outlive its page in is the one its own delay gives it -
      // the timer survives the navigation and only meets the settle rule once the delay is up.
      it("drops an action whose delay outlives the page that armed it", async () => {
        const clock = sinon.useFakeTimers({shouldClearNativeTimers: true});

        const executeActionStub = sinon
          .stub(Hologram, "executeAction")
          .callsFake((_action) => null);

        const warnStub = sinon.stub(console, "warn");

        try {
          Hologram.scheduleAction(
            Type.actionStruct({
              name: Type.atom("armed_before_the_swap"),
              params: Type.map(),
              target: cid1,
              delay: Type.integer(3000),
            }),
          );

          clock.tick(1000);
          sinon.assert.notCalled(executeActionStub);

          await Hologram.loadNewPage("/target", payloadFor("jjj"));

          clock.tick(5000);

          sinon.assert.notCalled(executeActionStub);
          sinon.assert.calledOnce(warnStub);
        } finally {
          clock.restore();
          executeActionStub.restore();
          warnStub.restore();
        }
      });

      // Nothing about the rule is per-action: everything the page being left had in flight goes,
      // whatever delay each was given.
      it("drops every action the page being left had pending", async () => {
        const clock = sinon.useFakeTimers({shouldClearNativeTimers: true});

        const executeActionStub = sinon
          .stub(Hologram, "executeAction")
          .callsFake((_action) => null);

        const warnStub = sinon.stub(console, "warn");

        const pending = (name, delay) =>
          Type.actionStruct({
            name: Type.atom(name),
            params: Type.map(),
            target: cid1,
            delay: Type.integer(delay),
          });

        try {
          Hologram.scheduleAction(pending("pending_immediate", 0));
          Hologram.scheduleAction(pending("pending_100ms", 100));
          Hologram.scheduleAction(pending("pending_300ms", 300));

          await Hologram.loadNewPage("/target", payloadFor("kkk"));

          clock.tick(1000);

          sinon.assert.notCalled(executeActionStub);
          sinon.assert.calledThrice(warnStub);
        } finally {
          clock.restore();
          executeActionStub.restore();
          warnStub.restore();
        }
      });

      // The destination's script runs during the patch, which for a page whose bundle is still
      // being fetched is a whole fetch before the mount - so dispatching then would resolve the
      // target against the page being left rather than against the page that carries the script.
      it("holds an action the destination's script dispatches before the mount", async () => {
        const clock = sinon.useFakeTimers({shouldClearNativeTimers: true});

        const executeActionStub = sinon
          .stub(Hologram, "executeAction")
          .callsFake((_action) => null);

        const warnStub = sinon.stub(console, "warn");

        try {
          await Hologram.loadNewPage("/target", payloadFor("ggg"));

          Hologram.dispatchAction("dispatched_by_script", "page", {value: 99});

          clock.tick(5000);

          sinon.assert.notCalled(executeActionStub);

          // A held action and a dropped one both leave executeAction uncalled. The absence of the
          // warning is what says the script's dispatch is waiting for its page rather than having
          // been resolved against the page being left.
          sinon.assert.notCalled(warnStub);
        } finally {
          clock.restore();
          executeActionStub.restore();
          warnStub.restore();
        }
      });

      // A debounce holds its dispatch in a timer, and a timer outlives the page that armed it.
      // The destination is on screen from the patch onward and, when its bundle has still to
      // arrive, stays that way for a whole round trip before the mount - long enough for a window
      // opened on the page being left to elapse against the page that replaced it.
      it("drops a debounced dispatch the page being left had pending", async () => {
        const clock = sinon.useFakeTimers({shouldClearNativeTimers: true});
        const element = document.createElement("div");

        let dispatched = false;

        try {
          Debouncer.run(element, "my_slot", 2000, () => (dispatched = true));

          await Hologram.loadNewPage("/target", payloadFor("debounce-pending"));

          clock.tick(5000);

          assert.isFalse(dispatched);
        } finally {
          clock.restore();
        }
      });

      // The trailing edge is the throttle's equivalent of a pending debounce: a call held for the
      // end of a window that has not closed yet.
      it("drops a throttled dispatch the page being left was holding", async () => {
        const clock = sinon.useFakeTimers({shouldClearNativeTimers: true});
        const element = document.createElement("div");

        let leadingEdgeCount = 0;
        let trailingEdgeCount = 0;

        try {
          Throttler.run(element, "my_slot", 2000, () => leadingEdgeCount++);
          Throttler.run(element, "my_slot", 2000, () => trailingEdgeCount++);

          assert.equal(leadingEdgeCount, 1);
          assert.equal(trailingEdgeCount, 0);

          await Hologram.loadNewPage("/target", payloadFor("throttle-held"));

          clock.tick(5000);

          assert.equal(leadingEdgeCount, 1);
          assert.equal(trailingEdgeCount, 0);
        } finally {
          clock.restore();
        }
      });

      // A statement about the registries, not a scenario the browser reaches: a destination's
      // bindings are wired by the mount's render, not by the navigation's patch, so nothing it
      // owns can arm a window before it mounts. What this pins is that starting a navigation
      // schedules no later sweep.
      it("keeps a debounced dispatch armed after the navigation began", async () => {
        const clock = sinon.useFakeTimers({shouldClearNativeTimers: true});
        const element = document.createElement("div");

        let dispatched = false;

        try {
          await Hologram.loadNewPage("/target", payloadFor("debounce-armed"));

          Debouncer.run(element, "my_slot", 2000, () => (dispatched = true));

          clock.tick(5000);

          assert.isTrue(dispatched);
        } finally {
          clock.restore();
        }
      });

      it("clears the elements the refs of the page being left named", async () => {
        const element = document.createElement("div");

        ElementRefRegistry.replace(
          new Map([[Type.encodeMapKey(Type.atom("search")), element]]),
          Type.alias("MyLeftPage"),
        );

        await Hologram.loadNewPage("/target", payloadFor("refs-left"));

        assert.isNull(ElementRefRegistry.get(Type.atom("search")));
        assert.isNull(ElementRefRegistry.pageModule);
      });

      // A registry listener - a <window>/<document> binding, a click_outside, a reach or resize
      // observer - is attached to a target the patch does not own, so it is the one kind of
      // listener that outlives the markup it was rendered for. One left alive would observe the
      // patch itself and dispatch with the destination's epoch.
      it("detaches the listeners of the page being left", async () => {
        const handler = sinon.spy();

        try {
          EventListenerRegistry.reconcile([
            {
              target: window,
              ...EventListeners.domEvent(window, "keydown"),
              handler,
            },
          ]);

          await Hologram.loadNewPage("/target", payloadFor("listeners-left"));

          window.dispatchEvent(new KeyboardEvent("keydown"));

          sinon.assert.notCalled(handler);
        } finally {
          EventListenerRegistry.detachAll();
        }
      });

      // The order is the design: a synchronous event the patch itself causes (Chrome fires blur
      // on a focused element being removed) must already find no listener.
      it("detaches them before the patch", async () => {
        const handler = sinon.spy();

        patchStub = sinon.stub(Vdom, "patchVirtualDocument").callsFake(() => {
          window.dispatchEvent(new KeyboardEvent("keydown"));
          return Hologram.virtualDocument;
        });

        try {
          EventListenerRegistry.reconcile([
            {
              target: window,
              ...EventListeners.domEvent(window, "keydown"),
              handler,
            },
          ]);

          await Hologram.loadNewPage("/target", payloadFor("listeners-patch"));

          sinon.assert.calledOnce(patchStub);
          sinon.assert.notCalled(handler);
        } finally {
          EventListenerRegistry.detachAll();
        }
      });

      it("fetches the bundle of a page this client has not run before", async () => {
        await Hologram.loadNewPage("/target", payloadFor("bbb"));

        assert.isNotNull(bundleScript("bbb"));
        assert.equal(ScriptRegistry.statuses.get("bbb"), "requested");
      });

      // A navigation superseded before the mount still runs the bundle once it arrives, so a live
      // reload must know of it (see LiveReload.handleReload()).
      it("records the page's bundle digest when it asks for the bundle, before the mount", async () => {
        try {
          LiveReload.requestedPageDigests = new Map();

          await Hologram.loadNewPage("/target", payloadFor("requested-digest"));

          assert.isNotNull(MountGate.pendingMount);

          assert.deepStrictEqual(
            LiveReload.requestedPageDigests,
            new Map([
              [
                "Elixir.Hologram.Test.Fixtures.Module7",
                new Set(["requested-digest"]),
              ],
            ]),
          );

          assert.equal(
            Hologram.loadingPageModule().value,
            "Elixir.Hologram.Test.Fixtures.Module7",
          );
        } finally {
          LiveReload.requestedPageDigests = new Map();
        }
      });

      // The mount is what registers the page's code and converges the two epochs, and it cannot
      // run before the code it mounts is defined.
      it("holds the mount until the page's bundle has announced itself", async () => {
        await Hologram.loadNewPage("/target", payloadFor("held"));

        assert.deepStrictEqual(Array.from(MountGate.requiredDigests), ["held"]);
        assert.isNotNull(MountGate.pendingMount);
        assert.equal(Hologram.domEpoch, 1);
        assert.equal(Hologram.registryEpoch, 0);
      });

      // A script is keyed by the source it loads, so a bundle already in the document would be
      // adopted rather than run, and one only in memory would run a second time. Neither can
      // announce the mount, so the patch never carries the bundle.
      it("keeps the page's bundle out of the patch", async () => {
        patchStub = sinon
          .stub(Vdom, "patchVirtualDocument")
          .returns(Hologram.virtualDocument);

        await Hologram.loadNewPage("/target", payloadFor("ccc"));

        const patchedHead = patchStub.firstCall.args[1].children.find(
          (child) => child?.sel === "head",
        );

        assert.deepStrictEqual(patchedHead.children, []);
      });

      // The patch is where the page appears, so it is where its autofocus lands: in the same frame
      // as the markup, before the bundle has even been asked for.
      it("focuses the destination's autofocus element as its markup appears", async () => {
        const payload = {
          ...payloadFor("focus"),
          tree: [
            wireElement(
              "html",
              [],
              [
                wireElement("head", [], [wireBundleScript("focus")]),
                wireElement(
                  "body",
                  [],
                  [wireElement("input", ["id", "search", "autofocus", null])],
                ),
              ],
            ),
          ],
        };

        await Hologram.loadNewPage("/target", payload);

        const search = document.getElementById("search");

        assert.strictEqual(document.activeElement, search);

        search.blur();
        search.remove();
      });

      // The left page's focused element may survive the patch - the diff keeps a node whose
      // place matches - and a document load starts with nothing focused.
      it("starts the destination with nothing focused when it declares no focus", async () => {
        const field = document.createElement("input");
        field.id = "left_page_field";
        document.body.appendChild(field);
        field.focus();

        try {
          await Hologram.loadNewPage("/target", payloadFor("blank"));

          assert.strictEqual(document.activeElement, document.body);
        } finally {
          field.remove();
        }
      });

      it("patches as a page arrival and records that the page is shown", async () => {
        let isPageArrivalDuringPatch = null;

        patchStub = sinon.stub(Vdom, "patchVirtualDocument").callsFake(() => {
          isPageArrivalDuringPatch = Renderer.isPageArrival;
          return Hologram.virtualDocument;
        });

        await Hologram.loadNewPage("/target", payloadFor("arrival"));

        assert.isTrue(isPageArrivalDuringPatch);
        assert.isFalse(Renderer.isPageArrival);
        assert.isTrue(Hologram.isPageShown);
      });
    });

    // The browser went back or forward to an entry whose snapshot cannot be restored, so the
    // entry's page comes from the server instead. The entry exists already: the page is shown in
    // its place, and whatever is handed to the browser replaces it rather than adding one.
    describe("a page loaded into the history entry the browser went to", () => {
      const module7 = Type.atom("Elixir.Hologram.Test.Fixtures.Module7");

      let pushStateStub, replaceLocationStub, replaceStateStub;

      beforeEach(() => {
        window.requestAnimationFrame = (callback) => callback();
        seedCurrentPage();

        pushStateStub = sinon.stub(history, "pushState");
        replaceStateStub = sinon.stub(history, "replaceState");
        replaceLocationStub = sinon.stub(Hologram, "replaceBrowserLocation");
      });

      afterEach(() => {
        replaceLocationStub.restore();
        replaceStateStub.restore();
        pushStateStub.restore();

        globalThis.Hologram.config.liveReload = false;
        LiveReload.pageBundleDigests = new Map();
        LiveReload.requestedPageDigests = new Map();
        LiveReload.releasedPages = new Set();

        delete window.requestAnimationFrame;
        Hologram.virtualDocument = null;
        removeBundleScripts();
      });

      it("follows a redirect into the same entry", async () => {
        let showRedirectTarget;

        fetchPageStub.callsFake((_toParam, onSuccess, _onNotPage) => {
          showRedirectTarget = onSuccess;
          return null;
        });

        await Hologram.loadNewPage(
          "/entry",
          redirectTo("/target"),
          0,
          "history-entry-1",
        );

        const loadNewPageStub = sinon.stub(Hologram, "loadNewPage");
        const nextPayload = payloadFor("entry-1");

        try {
          showRedirectTarget(nextPayload);

          sinon.assert.calledOnceWithExactly(
            loadNewPageStub,
            "/target",
            nextPayload,
            1,
            "history-entry-1",
          );
        } finally {
          loadNewPageStub.restore();
        }
      });

      it("is handed to the browser in place of the entry when the tab holds its code in an older version", async () => {
        globalThis.Hologram.config.liveReload = true;
        LiveReload.recordPageBundle(module7, "old");

        await Hologram.loadNewPage(
          "/entry",
          payloadFor("new"),
          0,
          "history-entry-2",
        );

        sinon.assert.calledOnceWithExactly(replaceLocationStub, "/entry");
        assert.deepStrictEqual(assignedUrls, []);
        sinon.assert.notCalled(replaceStateStub);
      });

      it("is handed to the browser in place of the entry when it redirects to a target that names no page", async () => {
        await Hologram.loadNewPage(
          "/entry",
          {to: "https://example.com/x", type: "redirect"},
          0,
          "history-entry-3",
        );

        sinon.assert.calledOnceWithExactly(
          replaceLocationStub,
          "https://example.com/x",
        );

        assert.deepStrictEqual(assignedUrls, []);
        sinon.assert.notCalled(fetchPageStub);
      });

      it("is shown in the entry, and no entry is added", async () => {
        await Hologram.loadNewPage(
          "/entry",
          payloadFor("entry-4"),
          0,
          "history-entry-4",
        );

        sinon.assert.calledOnceWithExactly(
          replaceStateStub,
          "history-entry-4",
          null,
          "/entry",
        );

        sinon.assert.notCalled(pushStateStub);
        assert.isNotNull(bundleScript("entry-4"));
      });
    });

    // The next page would run the same code the server can no longer serve.
    describe("a page for a tab the server stopped serving", () => {
      let frames, record, replaceLocationStub;

      beforeEach(() => {
        frames = [];
        window.requestAnimationFrame = (callback) => frames.push(callback);
        replaceLocationStub = sinon.stub(Hologram, "replaceBrowserLocation");

        Hologram.dataLayer = {
          saved: () =>
            new Promise((resolve) => {
              record = resolve;
            }),
          stopped: () => true,
        };
      });

      afterEach(() => {
        replaceLocationStub.restore();
        delete window.requestAnimationFrame;
        Hologram.dataLayer = null;
        removeBundleScripts();
      });

      it("is handed to the browser once what the person wrote is saved", async () => {
        const loading = Hologram.loadNewPage(
          "/target",
          payloadFor("stopped-1"),
        );

        await waitForEventLoop();

        assert.deepStrictEqual(assignedUrls, []);

        record();
        await loading;

        assert.deepStrictEqual(assignedUrls, ["/target"]);
        assert.deepStrictEqual(frames, []);
        assert.isNull(bundleScript("stopped-1"));
      });

      // The address bar shows the entry's URL already, and a replace to it would only jump within
      // the document when the URL has a fragment.
      it("reloads the entry the browser went to when it was meant for one", async () => {
        const reloading = sinon.stub(Hologram, "reloadBrowserLocation");
        const writingEntry = sinon.stub(history, "replaceState");
        const entryPath = window.location.pathname + window.location.search;

        try {
          const loading = Hologram.loadNewPage(
            entryPath,
            payloadFor("stopped-2"),
            0,
            "history-entry-stopped",
          );

          record();
          await loading;

          sinon.assert.calledOnce(reloading);
          sinon.assert.notCalled(replaceLocationStub);
          assert.deepStrictEqual(assignedUrls, []);
        } finally {
          writingEntry.restore();
          reloading.restore();
        }
      });

      // The path of an entry asked for again carries its fragment, and a replace to it would only
      // jump within the document.
      it("reloads the entry the browser went to when its URL has a fragment", async () => {
        const reloading = sinon.stub(Hologram, "reloadBrowserLocation");
        const writingEntry = sinon.stub(history, "replaceState");
        const entryPath = window.location.pathname + window.location.search;

        try {
          const loading = Hologram.loadNewPage(
            `${entryPath}#section`,
            payloadFor("stopped-7"),
            0,
            "history-entry-stopped",
          );

          record();
          await loading;

          sinon.assert.calledOnceWithExactly(
            writingEntry,
            history.state,
            null,
            `${entryPath}#section`,
          );

          sinon.assert.calledOnce(reloading);
          sinon.assert.callOrder(writingEntry, reloading);
          sinon.assert.notCalled(replaceLocationStub);
        } finally {
          writingEntry.restore();
          reloading.restore();
        }
      });

      // The entry's page redirected, and the hop's answer arrived once the tab was stopped. Asking
      // for the entry's URL again could redirect elsewhere, so the browser goes where the server
      // sent it, in place of the entry.
      it("puts the page a redirect led to in place of the entry the browser went to", async () => {
        const reloading = sinon.stub(Hologram, "reloadBrowserLocation");

        try {
          const loading = Hologram.loadNewPage(
            "/redirected-to",
            payloadFor("stopped-6"),
            1,
            "history-entry-stopped",
          );

          record();
          await loading;

          sinon.assert.calledOnceWithExactly(
            replaceLocationStub,
            "/redirected-to",
          );

          sinon.assert.notCalled(reloading);
          assert.deepStrictEqual(assignedUrls, []);
        } finally {
          reloading.restore();
        }
      });

      // Loaded afresh either way, and only once what the person wrote is in the store.
      it("waits for the store when the page was also described for another identity", async () => {
        IdentityTracker.init("1.tag-1");

        try {
          const identityPeriod = IdentityTracker.period;
          IdentityTracker.observe("2.tag-2");

          const loading = Hologram.loadNewPage("/target", {
            ...payloadFor("stopped-4"),
            identityPeriod,
          });

          await waitForEventLoop();

          assert.deepStrictEqual(assignedUrls, []);

          record();
          await loading;

          assert.deepStrictEqual(assignedUrls, ["/target"]);
        } finally {
          clearIdentityTracker();
        }
      });

      // Handed over as it was asked for: the server follows its own redirect.
      it("is handed to the browser when it is a redirect", async () => {
        const loading = Hologram.loadNewPage("/clicked", redirectTo("/target"));

        record();
        await loading;

        assert.deepStrictEqual(assignedUrls, ["/clicked"]);
        sinon.assert.notCalled(fetchPageStub);
      });

      it("is not handed over when another navigation took over while saving", async () => {
        const loading = Hologram.loadNewPage("/first", payloadFor("stopped-3"));

        await waitForEventLoop();

        Hologram.navigationCount += 1;

        record();
        await loading;

        assert.deepStrictEqual(assignedUrls, []);
      });

      // The stop can arrive while the snapshot is saved or the frame is awaited.
      it("is handed to the browser when the stop arrives before the frame that shows it", async () => {
        const stopped = sinon.stub().returns(false);

        Hologram.dataLayer = {
          pageAnswers: () => [],
          pageCounts: () => [],
          saved: async () => null,
          stopped,
        };

        await Hologram.loadNewPage("/target", payloadFor("stopped-5"));

        stopped.returns(true);
        frames[0]();

        await waitForEventLoop();

        assert.deepStrictEqual(assignedUrls, ["/target"]);
        assert.isNull(bundleScript("stopped-5"));
      });

      it("is shown as usual in a tab the server serves", async () => {
        Hologram.dataLayer = {
          pageAnswers: () => [],
          pageCounts: () => [],
          saved: async () => null,
          stopped: () => false,
        };

        await Hologram.loadNewPage("/target", payloadFor("served-1"));

        assert.deepStrictEqual(assignedUrls, []);
        assert.equal(frames.length, 1);
      });
    });

    // A prefetch kept across a logout, or a response read before one.
    describe("a page described for an identity that has since changed", () => {
      const fetchedPage = Type.alias("Hologram.Test.Fixtures.Fetched");

      let frames, pushStateStub, reloadStub, settlingStub;

      beforeEach(() => {
        frames = [];
        window.requestAnimationFrame = (callback) => frames.push(callback);
        pushStateStub = sinon.stub(history, "pushState");
        reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");
        settlingStub = sinon.stub(Client, "settleIdentity").resolves();
        IdentityTracker.init("1.tag-1");
      });

      afterEach(() => {
        settlingStub.restore();
        reloadStub.restore();
        pushStateStub.restore();
        delete window.requestAnimationFrame;
        clearIdentityTracker();
        removeBundleScripts();
      });

      const staleTo = (payload) => {
        const identityPeriod = IdentityTracker.period;
        IdentityTracker.observe("2.tag-2");

        return {
          ...payload,
          identityPeriod: identityPeriod,
          fetchedPage: fetchedPage,
        };
      };

      // A full load would be visible in the middle of an in-app navigation.
      it("is asked for again in the document", async () => {
        await Hologram.loadNewPage("/target", staleTo(payloadFor("stale-1")));

        sinon.assert.calledOnce(fetchPageStub);
        assert.strictEqual(fetchPageStub.firstCall.args[0], fetchedPage);
        assert.deepStrictEqual(assignedUrls, []);
        sinon.assert.notCalled(reloadStub);
        assert.deepStrictEqual(frames, []);
        assert.isNull(bundleScript("stale-1"));
      });

      // Asked again before that, it would get the same stale answer while a cookie catches up.
      it("is asked for once the server has said who is signed in", async () => {
        let settle;

        settlingStub.returns(
          new Promise((resolve) => {
            settle = resolve;
          }),
        );

        const loading = Hologram.loadNewPage(
          "/target",
          staleTo(payloadFor("stale-8")),
        );

        await Promise.resolve();
        sinon.assert.notCalled(fetchPageStub);

        settle();
        await loading;

        sinon.assert.calledOnce(fetchPageStub);
      });

      it("isn't asked for when a later navigation took over meanwhile", async () => {
        let settle;

        settlingStub.returns(
          new Promise((resolve) => {
            settle = resolve;
          }),
        );

        const loading = Hologram.loadNewPage(
          "/target",
          staleTo(payloadFor("stale-9")),
        );

        Hologram.navigationCount += 1;

        settle();
        await loading;

        sinon.assert.notCalled(fetchPageStub);
      });

      // The identity can change while the page being left is saved or the frame is awaited.
      describe("when the identity changes before its frame", () => {
        beforeEach(async () => {
          await Hologram.loadNewPage("/target", {
            ...payloadFor("stale-10"),
            identityPeriod: IdentityTracker.period,
            fetchedPage: fetchedPage,
          });

          IdentityTracker.observe("2.tag-2");

          frames.splice(0).forEach((frame) => frame());

          await Promise.resolve();
        });

        it("is asked for again", () => {
          sinon.assert.calledOnce(fetchPageStub);
          assert.strictEqual(fetchPageStub.firstCall.args[0], fetchedPage);
        });

        it("adds no history entry", () => {
          sinon.assert.notCalled(pushStateStub);
        });

        it("puts nothing on screen", () => {
          assert.isNull(bundleScript("stale-10"));
        });
      });

      it("shows the page the server answers with for the identity that lasts", async () => {
        seedCurrentPage();

        await Hologram.loadNewPage("/target", staleTo(payloadFor("stale-2")));

        const onSuccess = fetchPageStub.firstCall.args[1];

        await onSuccess({
          ...payloadFor("fresh-2", "fresh content"),
          identityPeriod: IdentityTracker.period,
        });

        try {
          frames.splice(0).forEach((frame) => frame());

          assert.include(document.body.textContent, "fresh content");
          assert.deepStrictEqual(assignedUrls, []);
        } finally {
          Hologram.virtualDocument = null;
        }
      });

      it("is asked for again for the entry the browser went to", async () => {
        await Hologram.loadNewPage(
          "/entry",
          staleTo(payloadFor("stale-3")),
          0,
          "history-entry-stale",
        );

        sinon.assert.calledOnce(fetchPageStub);
        sinon.assert.notCalled(reloadStub);
        assert.deepStrictEqual(assignedUrls, []);
        assert.deepStrictEqual(frames, []);
      });

      // Where it led was the server's answer for the previous identity.
      it("asks for the page it answered rather than following a kept redirect", async () => {
        seedCurrentPage();

        await Hologram.loadNewPage("/clicked", staleTo(redirectTo("/target")));

        sinon.assert.calledOnce(fetchPageStub);
        assert.strictEqual(fetchPageStub.firstCall.args[0], fetchedPage);
        assert.deepStrictEqual(assignedUrls, []);

        await fetchPageStub.firstCall.args[1]({
          ...payloadFor("stale-11"),
          identityPeriod: IdentityTracker.period,
        });

        frames.splice(0).forEach((frame) => frame());

        sinon.assert.calledWith(
          pushStateStub,
          sinon.match.any,
          null,
          "/clicked",
        );

        Hologram.virtualDocument = null;
      });

      it("doesn't hand a kept redirect outside the app to the browser", async () => {
        await Hologram.loadNewPage(
          "/clicked",
          staleTo({to: "https://example.com", type: "redirect"}),
        );

        assert.deepStrictEqual(assignedUrls, []);
        sinon.assert.calledOnce(fetchPageStub);
      });

      // An identity that keeps changing can't keep a navigation going for ever.
      it("gives up after as many tries as a chain of redirects gets", async () => {
        let error = null;

        try {
          await Hologram.loadNewPage(
            "/target",
            staleTo(payloadFor("stale-4")),
            20,
          );
        } catch (caught) {
          error = caught;
        }

        assert.instanceOf(error, HologramRuntimeError);
        sinon.assert.notCalled(fetchPageStub);
      });

      describe("when the user changes while its code loads", () => {
        let dataLayer;

        const showPage = async (pageDigest, fields = {}) => {
          await Hologram.loadNewPage("/target", {
            ...payloadFor(pageDigest),
            actorKey: "u1",
            identityPeriod: IdentityTracker.period,
            syncRows: {},
            ...fields,
          });

          frames.splice(0).forEach((frame) => frame());
        };

        const bundleArrives = (pageDigest) => {
          ScriptRegistry.statuses.set(pageDigest, "loaded");
          MountGate.settle();
        };

        // A mount that stops at its first step, before it registers the page for the tests after.
        const bundleArrivesAndMountRaises = (pageDigest) => {
          const recording = sinon
            .stub(LiveReload, "recordPageBundle")
            .throws(new Error("mount failed"));

          try {
            assert.throws(() => bundleArrives(pageDigest), "mount failed");
          } finally {
            recording.restore();
            Hologram.isMounting = false;
          }
        };

        beforeEach(() => {
          seedCurrentPage();

          dataLayer = {
            actorKeyChanges: () => 0,
            closeBatch: sinon.spy(),
            discardBatch: sinon.spy(),
            holdsOtherUser: sinon.stub().returns(true),
            ingestMountData: sinon.spy(),
            mountRestoredPage: sinon.stub(),
            pageAnswers: () => [],
            pageCounts: () => [],
            reconnectIfFollowed: sinon.spy(),
            restore: sinon.spy(),
            restoreAnswers: sinon.spy(),
            restoreCounts: sinon.spy(),
            stopped: () => false,
          };

          Hologram.dataLayer = dataLayer;
          sinon.stub(history, "replaceState");
        });

        afterEach(() => {
          history.replaceState.restore();
          Hologram.dataLayer = null;
          Hologram.virtualDocument = null;
          Hologram.domEpoch = 0;
          Hologram.registryEpoch = 0;
        });

        it("asks for the page again rather than mounting the previous user's", async () => {
          await showPage("stale-5");

          IdentityTracker.observe("2.tag-2");
          bundleArrives("stale-5");

          sinon.assert.calledOnce(fetchPageStub);
          sinon.assert.notCalled(dataLayer.ingestMountData);
          sinon.assert.notCalled(dataLayer.restore);
          sinon.assert.notCalled(reloadStub);
          assert.deepStrictEqual(assignedUrls, []);
        });

        // An error page has no address of its own, and the user who signed in may get the page.
        it("asks for the requested page when the one that waits is an error page", async () => {
          const deniedPageModule = Type.alias(
            "Hologram.Test.Fixtures.DeniedPage",
          );

          const deniedPageParams = Type.map([
            [Type.atom("id"), Type.integer(7)],
          ]);

          await showPage("stale-12", {
            requestedPage: {
              pageModule: serialized(deniedPageModule),
              pageParams: serialized(deniedPageParams),
            },
          });

          IdentityTracker.observe("2.tag-2");
          bundleArrives("stale-12");

          sinon.assert.calledOnce(fetchPageStub);

          assert.deepStrictEqual(
            fetchPageStub.firstCall.args[0],
            Type.tuple([deniedPageModule, deniedPageParams]),
          );
        });

        // The visitor asked for another page meanwhile, which takes over from this one's.
        it("leaves the page asked for meanwhile to its own request", async () => {
          await showPage("stale-7");

          const loading = sinon.stub(Hologram, "loadNewPage");

          try {
            IdentityTracker.observe("2.tag-2");
            bundleArrives("stale-7");

            sinon.assert.calledOnce(fetchPageStub);
            const answer = fetchPageStub.lastCall.args[1];

            Hologram.navigationCount += 1;

            await answer({identityPeriod: null});

            sinon.assert.notCalled(loading);
          } finally {
            loading.restore();
          }
        });

        it("mounts a page of an ended period for the user the tab holds", async () => {
          dataLayer.holdsOtherUser.returns(false);

          await showPage("stale-6");

          IdentityTracker.observe("2.tag-2");

          bundleArrivesAndMountRaises("stale-6");

          sinon.assert.notCalled(fetchPageStub);
        });

        // The snapshot says nothing about whose it is, so its period ending is enough.
        describe("for a restored snapshot", () => {
          const snapshotModule = Type.alias(
            "Hologram.Test.Fixtures.RestoredPage",
          );

          const pageSnapshot = (scrollPosition, pageDigest) => ({
            chunkDigests: [],
            componentRegistryEntries: Type.map(),
            identityPeriod: IdentityTracker.period,
            instanceId: "restored-instance",
            pageDigest: pageDigest,
            pageModule: snapshotModule,
            pageParams: Type.map(),
            scrollPosition: scrollPosition,
            subscriptionReceipts: [],
            url: ownUrl(),
          });

          let digestStub, instanceId;

          const restore = async (
            historyId,
            digest,
            scrollPosition = [0, 0],
          ) => {
            sessionStorage.setItem(
              snapshotKeyOf(historyId),
              Serializer.serialize(
                pageSnapshot(scrollPosition, digest),
                "client",
              ),
            );

            digestStub.callsFake((_module, onSuccess) => onSuccess(digest));

            await Hologram.handlePopstateEvent({state: historyId});
            await waitForEventLoop();
          };

          beforeEach(() => {
            instanceId = App.instanceId;
            digestStub = sinon.stub(Client, "fetchPageDigest");
            dataLayer.saved = sinon.stub().resolves(null);
          });

          afterEach(() => {
            digestStub.restore();
            sessionStorage.clear();
            App.instanceId = instanceId;
            document.head
              .querySelectorAll('script[src*="RestoredPage"]')
              .forEach((script) => script.remove());
          });

          it("takes the page as rendered for the previous user when none rendered since the move", async () => {
            const mark = sinon.stub(ComponentRegistry, "markForPreviousUser");
            dataLayer.isRenderedForPreviousUser = true;

            await restore("history-snapshot-5", "restored-5");
            mark.restore();

            sinon.assert.calledOnce(mark);
          });

          it("takes the page as it was saved when a page rendered since the move", async () => {
            const mark = sinon.stub(ComponentRegistry, "markForPreviousUser");
            dataLayer.isRenderedForPreviousUser = false;

            await restore("history-snapshot-6", "restored-6");
            mark.restore();

            sinon.assert.notCalled(mark);
          });

          it("asks for the entry's page rather than mounting the old user's state", async () => {
            await restore("history-snapshot-1", "restored-1");

            IdentityTracker.observe("2.tag-2");
            bundleArrives("restored-1");

            sinon.assert.calledOnce(fetchPageStub);

            assert.deepStrictEqual(
              fetchPageStub.firstCall.args[0].data[0],
              snapshotModule,
            );

            sinon.assert.notCalled(dataLayer.restore);
            sinon.assert.notCalled(reloadStub);
          });

          // The answers are the left page's, and no mount data comes to say it was left. The call
          // raises so the mount stops there, before it registers the page for the tests after.
          it("mounts the restored page in the left one's place", async () => {
            dataLayer.mountRestoredPage.throws(new Error("mount failed"));

            await restore("history-snapshot-answers", "restored-answers");

            sinon.assert.notCalled(dataLayer.mountRestoredPage);

            try {
              assert.throws(
                () => bundleArrives("restored-answers"),
                "mount failed",
              );
            } finally {
              Hologram.isMounting = false;
            }

            sinon.assert.calledOnce(dataLayer.mountRestoredPage);
          });

          // A page that never got to mount left its data behind.
          it("doesn't mistake a page it took over from for the one to ask for", async () => {
            await showPage("abandoned-1");
            await restore("history-snapshot-2", "restored-2");

            IdentityTracker.observe("2.tag-2");
            bundleArrives("restored-2");

            sinon.assert.calledOnce(fetchPageStub);

            assert.deepStrictEqual(
              fetchPageStub.firstCall.args[0].data[0],
              snapshotModule,
            );
          });

          // The page that answers is the one left next, and is saved where it was scrolled to.
          it("doesn't take the position of the restore it gave up on for the page that answers", async () => {
            await restore("history-snapshot-4", "restored-4", [0, 640]);

            IdentityTracker.observe("2.tag-2");
            bundleArrives("restored-4");

            await fetchPageStub.firstCall.args[1]({
              ...payloadFor("restored-answer-4"),
              actorKey: "u2",
              identityPeriod: IdentityTracker.period,
              syncRows: {},
            });

            frames.splice(0).forEach((frame) => frame());

            // Stopped right after the ingest, before the page is registered for the tests after.
            // The page that answers holds the registry by then, so leaving it saves it.
            dataLayer.ingestMountData = sinon
              .stub()
              .throws(new Error("mount failed"));

            try {
              assert.throws(
                () => bundleArrives("restored-answer-4"),
                "mount failed",
              );
            } finally {
              Hologram.isMounting = false;
            }

            Hologram.handleBeforeunloadEvent();

            const savedSnapshot = Deserializer.deserialize(
              sessionStorage.getItem(snapshotKeyOf(Hologram.historyId)),
            );

            assert.deepStrictEqual(savedSnapshot.scrollPosition, [0, 0]);
          });

          // The restore it gave up on must not make the page it asked for skip its mount data.
          it("mounts the page that answers with that page's data", async () => {
            await restore("history-snapshot-3", "restored-3");

            IdentityTracker.observe("2.tag-2");
            bundleArrives("restored-3");

            const freshRows = {
              put_entity: {"App.Task": [{id: "t2", title: "Bob's task"}]},
            };

            await fetchPageStub.firstCall.args[1]({
              ...payloadFor("restored-answer"),
              actorKey: "u2",
              identityPeriod: IdentityTracker.period,
              syncRows: freshRows,
            });

            frames.splice(0).forEach((frame) => frame());

            // Stopped right after the ingest, before the page is registered for the tests after.
            dataLayer.ingestMountData = sinon
              .stub()
              .throws(new Error("mount failed"));

            try {
              assert.throws(
                () => bundleArrives("restored-answer"),
                "mount failed",
              );
            } finally {
              Hologram.isMounting = false;
            }

            sinon.assert.calledOnceWithMatch(dataLayer.ingestMountData, {
              actorKey: "u2",
              pageDigest: "restored-answer",
              syncRows: freshRows,
            });
          });
        });

        // A page whose point is lost on the way still mounts, its rows giving way to the stored
        // ones, so only a test notices it gone.
        it("mounts a page of the same user with the point its render read at", async () => {
          dataLayer.holdsOtherUser.returns(false);

          await Hologram.loadNewPage("/target", {
            ...payloadFor("pointed-1"),
            actorKey: "u1",
            identityPeriod: IdentityTracker.period,
            syncPoint: "9007199254740993",
            syncRebuildSeq: 3,
            syncRows: {},
            syncTokensDigest: "digest-1",
          });

          frames.splice(0).forEach((frame) => frame());

          // Stopped right after the ingest, before the page is registered for the tests after.
          dataLayer.ingestMountData = sinon
            .stub()
            .throws(new Error("mount failed"));

          try {
            assert.throws(() => bundleArrives("pointed-1"), "mount failed");
          } finally {
            Hologram.isMounting = false;
          }

          sinon.assert.calledOnceWithMatch(dataLayer.ingestMountData, {
            pageDigest: "pointed-1",
            syncPoint: "9007199254740993",
            syncRebuildSeq: 3,
            syncTokensDigest: "digest-1",
          });
        });

        it("replaces the stream of a mount that raises", async () => {
          dataLayer.holdsOtherUser.returns(false);

          await showPage("stale-7");

          bundleArrivesAndMountRaises("stale-7");

          sinon.assert.calledOnce(dataLayer.reconnectIfFollowed);
        });
      });

      it("is shown when it was described for the identity that lasts", async () => {
        await Hologram.loadNewPage("/target", {
          ...payloadFor("current-1"),
          identityPeriod: IdentityTracker.period,
        });

        assert.deepStrictEqual(assignedUrls, []);
        assert.equal(frames.length, 1);
      });
    });

    describe("entry the page goes into", () => {
      let frames, originalHistoryId, pushStateStub;

      beforeEach(() => {
        frames = [];
        window.requestAnimationFrame = (callback) => frames.push(callback);
        seedCurrentPage();

        originalHistoryId = Hologram.historyId;
        Hologram.historyId = "history-left-page";

        pushStateStub = sinon.stub(history, "pushState");
      });

      afterEach(() => {
        pushStateStub.restore();

        Hologram.historyId = originalHistoryId;
        delete window.requestAnimationFrame;
        Hologram.virtualDocument = null;
        sessionStorage.clear();
        removeBundleScripts();
      });

      // The prefix tells Hologram's ids from the states scripts push.
      it("gets an id Hologram made", async () => {
        await Hologram.loadNewPage("/clicked", payloadFor("new-entry-1"));
        frames.splice(0).forEach((frame) => frame());

        sinon.assert.calledOnce(pushStateStub);
        assert.match(pushStateStub.firstCall.args[0], /^hologram-/);
      });
    });

    // A page is shown in the next frame, and the visitor can do something else before it comes.
    describe("a later navigation before the page's frame", () => {
      let consoleErrorStub,
        frames,
        originalHistoryId,
        pushStateStub,
        reloadStub,
        replaceStateStub;

      // What the browser does once the frame comes.
      const runFrames = () => frames.splice(0).forEach((frame) => frame());

      beforeEach(() => {
        frames = [];
        window.requestAnimationFrame = (callback) => frames.push(callback);
        seedCurrentPage();

        originalHistoryId = Hologram.historyId;
        Hologram.historyId = "history-left-page";

        consoleErrorStub = sinon.stub(console, "error");
        pushStateStub = sinon.stub(history, "pushState");
        replaceStateStub = sinon.stub(history, "replaceState");

        // The popstate below finds nothing saved for the entry it goes to.
        reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");
      });

      afterEach(() => {
        reloadStub.restore();
        replaceStateStub.restore();
        pushStateStub.restore();
        consoleErrorStub.restore();

        Hologram.historyId = originalHistoryId;
        delete window.requestAnimationFrame;
        Hologram.virtualDocument = null;
        sessionStorage.clear();
        removeBundleScripts();
      });

      // A click on a link, then Back before the clicked page's frame.
      it("leaves the page off screen when the browser went back or forward before its frame", async () => {
        await Hologram.loadNewPage("/clicked", payloadFor("superseded-1"));
        await Hologram.handlePopstateEvent({state: "history-elsewhere"});
        runFrames();

        sinon.assert.notCalled(pushStateStub);
        assert.isNull(bundleScript("superseded-1"));
      });

      it("lets go of the claim of the page left off screen", async () => {
        const claim = App.subscriptionReceiptRegistry.claim();

        try {
          await Hologram.loadNewPage("/clicked", {
            ...payloadFor("superseded-7"),
            claimedSubReceipts: claim,
          });

          await Hologram.handlePopstateEvent({state: "history-elsewhere"});
          runFrames();

          assert.isFalse(App.subscriptionReceiptRegistry.claims.has(claim));
        } finally {
          App.subscriptionReceiptRegistry.releaseClaims();
        }
      });

      it("lets go of the claim of a redirect once its target is asked for", async () => {
        fetchPageStub.callsFake(() => null);

        const claim = App.subscriptionReceiptRegistry.claim();

        try {
          await Hologram.loadNewPage("/clicked", {
            ...redirectTo("/target"),
            claimedSubReceipts: claim,
          });

          assert.isFalse(App.subscriptionReceiptRegistry.claims.has(claim));
        } finally {
          App.subscriptionReceiptRegistry.releaseClaims();
        }
      });

      // Back to an entry whose snapshot was refused, so that its page is asked for afresh, then
      // Back again before that page's frame. The entry the browser went to last is not the one the
      // page was meant for, and the page on screen keeps its own entry's id.
      it("leaves the entry the browser went to as it is when the browser went back or forward again before the page's frame", async () => {
        await Hologram.loadNewPage(
          "/entry",
          payloadFor("superseded-2"),
          0,
          "history-entry-refused",
        );

        await Hologram.handlePopstateEvent({state: "history-elsewhere"});
        runFrames();

        sinon.assert.notCalled(replaceStateStub);
        assert.equal(Hologram.historyId, "history-left-page");
      });

      // A Back between #fragments of the page on screen is still what the visitor did last.
      it("leaves the page off screen when the browser moved between #fragments before its frame", async () => {
        await Hologram.loadNewPage("/clicked", payloadFor("superseded-5"));
        await Hologram.handlePopstateEvent({state: "history-left-page"});
        runFrames();

        sinon.assert.notCalled(pushStateStub);
      });

      // A redirect's hop is a round trip, which the browser going back or forward can come in.
      it("leaves the redirect's target off screen when the browser went back or forward during the hop", async () => {
        let showTarget;

        // The outer describe stubs the page fetch already.
        fetchPageStub.callsFake((_toParam, onSuccess, _onNotPage) => {
          showTarget = onSuccess;
          return null;
        });

        await Hologram.loadNewPage("/clicked", redirectTo("/target"));
        await Hologram.handlePopstateEvent({state: "history-elsewhere"});

        await showTarget(payloadFor("superseded-6"));
        runFrames();

        sinon.assert.notCalled(pushStateStub);
        assert.isNull(bundleScript("superseded-6"));
      });

      it("shows the later page when another page was asked for before the frame", async () => {
        await Hologram.loadNewPage("/first", payloadFor("superseded-3"));
        await Hologram.loadNewPage("/second", payloadFor("superseded-4"));
        runFrames();

        sinon.assert.calledOnce(pushStateStub);
        assert.equal(pushStateStub.firstCall.args[2], "/second");
        assert.isNull(bundleScript("superseded-3"));
      });
    });

    // A value of a struct type whose protocol implementations no bundle carries needs the chunks
    // that hold them, and so does the page's own code for the types it names. The server says
    // which, by digest.
    describe("chunks the page needs", () => {
      const payloadWithChunks = (pageDigest, chunkDigests) => ({
        ...payloadFor(pageDigest),
        chunks: chunkDigests,
      });

      beforeEach(() => {
        window.requestAnimationFrame = (callback) => callback();
        seedCurrentPage();

        // Some of these tests restore a snapshot, which takes one taken for the current identity.
        IdentityTracker.init("1.tag-1");
      });

      afterEach(() => {
        delete window.requestAnimationFrame;
        Hologram.virtualDocument = null;
        removeBundleScripts();
        clearIdentityTracker();
        Hologram.pageIdentityPeriod = null;
      });

      it("are fetched", async () => {
        await Hologram.loadNewPage(
          "/target",
          payloadWithChunks("chunks-1", ["AAAAAAAA", "BBBBBBBB"]),
        );

        assert.isNotNull(chunkScript("AAAAAAAA"));
        assert.isNotNull(chunkScript("BBBBBBBB"));
        assert.equal(ScriptRegistry.statuses.get("AAAAAAAA"), "requested");
        assert.equal(ScriptRegistry.statuses.get("BBBBBBBB"), "requested");
      });

      it("are not fetched again when the tab has them", async () => {
        ScriptRegistry.statuses.set("AAAAAAAA", "loaded");

        await Hologram.loadNewPage(
          "/target",
          payloadWithChunks("chunks-2", ["AAAAAAAA", "BBBBBBBB"]),
        );

        assert.isNull(chunkScript("AAAAAAAA"));
        assert.isNotNull(chunkScript("BBBBBBBB"));
      });

      it("hold the mount with the page's bundle until all have announced themselves", async () => {
        ScriptRegistry.statuses.set("AAAAAAAA", "loaded");

        await Hologram.loadNewPage(
          "/target",
          payloadWithChunks("chunks-3", ["AAAAAAAA", "BBBBBBBB"]),
        );

        assert.deepStrictEqual(Array.from(MountGate.requiredDigests), [
          "chunks-3",
          "AAAAAAAA",
          "BBBBBBBB",
        ]);

        assert.isNotNull(MountGate.pendingMount);
      });

      it("are none for a payload that names none", async () => {
        await Hologram.loadNewPage("/target", payloadFor("chunks-4"));

        assert.deepStrictEqual(Array.from(MountGate.requiredDigests), [
          "chunks-4",
        ]);
      });

      // The mount is never going to run without the chunk, like without the page's bundle.
      it("end the navigation when one fails to load", async () => {
        const clock = sinon.useFakeTimers({shouldClearNativeTimers: true});

        const executeActionStub = sinon
          .stub(Hologram, "executeAction")
          .callsFake((_action) => null);

        const warnStub = sinon.stub(console, "warn");

        try {
          await Hologram.loadNewPage(
            "/target",
            payloadWithChunks("chunks-5", ["AAAAAAAA"]),
          );

          assertRaisedLater(
            () => chunkScript("AAAAAAAA").onerror(),
            HologramRuntimeError,
            "Failed to load script: /hologram/chunk-AAAAAAAA.js",
          );

          assert.isNull(MountGate.pendingMount);

          Hologram.scheduleAction(
            Type.actionStruct({
              name: Type.atom("after_chunk_failure"),
              params: Type.map(),
              target: cid1,
            }),
            Hologram.domEpoch,
          );

          clock.tick(5000);

          sinon.assert.notCalled(executeActionStub);
          sinon.assert.calledOnce(warnStub);
        } finally {
          clock.restore();
          executeActionStub.restore();
          warnStub.restore();
        }
      });

      // A navigation from the server takes over from a restore still waiting for its chunks. The
      // chunk is the navigation's now, so its failure ends the navigation like any other chunk's,
      // and the restore, superseded, does nothing about it.
      it("end the navigation when one a superseded restore waited for too fails to load", async () => {
        const instanceId = App.instanceId;

        const pageSnapshot = {
          chunkDigests: ["AAAAAAAA"],
          componentRegistryEntries: Type.map(),
          identityPeriod: IdentityTracker.period,
          instanceId: "superseded-restore-instance",
          pageDigest: "superseded-1",
          pageModule: Type.atom(
            "Elixir.Hologram.Test.Fixtures.SupersededRestore",
          ),
          pageParams: Type.map(),
          scrollPosition: [0, 0],
          subscriptionReceipts: [],
          url: ownUrl(),
        };

        sessionStorage.setItem(
          snapshotKeyOf("history-superseded"),
          Serializer.serialize(pageSnapshot, "client"),
        );

        const consoleErrorStub = sinon.stub(console, "error");

        const fetchStub = sinon
          .stub(Client, "fetchPageDigest")
          .callsFake((_pageModule, onSuccess) => {
            if (onSuccess) {
              onSuccess("superseded-1");
            }

            return Promise.resolve("superseded-1");
          });

        try {
          await Hologram.handlePopstateEvent({state: "history-superseded"});

          await Hologram.loadNewPage(
            "/target",
            payloadWithChunks("chunks-8", ["AAAAAAAA"]),
          );

          assertRaisedLater(
            () => chunkScript("AAAAAAAA").onerror(),
            HologramRuntimeError,
            "Failed to load script: /hologram/chunk-AAAAAAAA.js",
          );

          await new Promise((resolve) => setTimeout(resolve, 0));

          assert.isNull(MountGate.pendingMount);
          assert.strictEqual(App.instanceId, instanceId);

          // The entry's page is not asked for either: the navigation is somewhere else by now.
          sinon.assert.notCalled(fetchPageStub);
        } finally {
          fetchStub.restore();
          consoleErrorStub.restore();
          LiveReload.pageBundleDigests.delete(pageSnapshot.pageModule.value);
          sessionStorage.clear();
          ComponentRegistry.clear();
          App.instanceId = instanceId;
        }
      });

      // While a restore waits for its chunks the tab still holds the page being left, so a snapshot
      // saved then is that page's, and the entry the browser went to keeps its own.
      it("leave the snapshot of an entry whose restore still waits for them as it was", async () => {
        const instanceId = App.instanceId;

        const pageSnapshot = {
          chunkDigests: ["AAAAAAAA"],
          componentRegistryEntries: Type.map(),
          identityPeriod: IdentityTracker.period,
          instanceId: "waiting-restore-instance",
          pageModule: Type.atom("Elixir.Hologram.Test.Fixtures.WaitingRestore"),
          pageParams: Type.map(),
          scrollPosition: [0, 0],
          subscriptionReceipts: [],
          url: ownUrl(),
        };

        const snapshotKey = snapshotKeyOf("history-waiting");
        const storedSnapshot = Serializer.serialize(pageSnapshot, "client");

        sessionStorage.setItem(snapshotKey, storedSnapshot);

        const consoleErrorStub = sinon.stub(console, "error");
        const fetchStub = sinon.stub(Client, "fetchPageDigest");

        try {
          await Hologram.handlePopstateEvent({state: "history-waiting"});

          // A navigation saves the page it leaves.
          await Hologram.loadNewPage("/target", payloadFor("chunks-9"));

          assert.strictEqual(
            sessionStorage.getItem(snapshotKey),
            storedSnapshot,
          );
        } finally {
          // The restore is settled, so that it does not stay in flight for the tests that follow.
          globalThis.Hologram.pendingScripts = [
            {define: () => null, digest: "AAAAAAAA"},
          ];

          ScriptRegistry.defineLoaded({});
          await new Promise((resolve) => setTimeout(resolve, 0));

          fetchStub.restore();
          consoleErrorStub.restore();
          sessionStorage.clear();
          ComponentRegistry.clear();
          App.instanceId = instanceId;
        }
      });

      // The chunk of a page left behind by a later navigation is no longer what the mount waits
      // for, so its failure says nothing about the navigation now in flight.
      it("leave a later navigation's mount waiting when one of an earlier navigation fails", async () => {
        await Hologram.loadNewPage(
          "/target-1",
          payloadWithChunks("chunks-6", ["AAAAAAAA"]),
        );

        const supersededScript = chunkScript("AAAAAAAA");

        await Hologram.loadNewPage(
          "/target-2",
          payloadWithChunks("chunks-7", ["BBBBBBBB"]),
        );

        assert.lengthOf(
          errorsRaisedLater(() => supersededScript.onerror()),
          1,
        );

        assert.deepStrictEqual(Array.from(MountGate.requiredDigests), [
          "chunks-7",
          "BBBBBBBB",
        ]);

        assert.isNotNull(MountGate.pendingMount);
      });
    });

    describe("the page an error page is shown in place of", () => {
      // A module of its own: the mount registers it, and the neighbouring tests rely on theirs not
      // being registered.
      const errorPageModule = Type.atom(
        "Elixir.Hologram.Test.Fixtures.NavigatedErrorPage",
      );

      const requestedPage = {
        pageModule: Type.atom("Elixir.Hologram.Test.Fixtures.DeniedPage"),
        pageParams: Type.map([[Type.atom("id"), Type.integer(7)]]),
      };

      const errorPagePayload = (fields = {}) => ({
        ...payloadFor("error-page"),
        pageModule: serialized(errorPageModule),
        ...fields,
      });

      const requestedPageFields = {
        pageModule: serialized(requestedPage.pageModule),
        pageParams: serialized(requestedPage.pageParams),
      };

      // Loads the page and has its bundle announce itself, so that the mount runs, up to its frame.
      // Only the frame that shows the page runs.
      const mountPage = async (payload) => {
        window.requestAnimationFrame = (callback) => {
          window.requestAnimationFrame = () => {};
          callback();
        };

        await Hologram.loadNewPage("/target", payload);

        globalThis.Hologram.pendingScripts = [
          {define: () => null, digest: payload.pageDigest},
        ];

        ScriptRegistry.defineLoaded({});
        MountGate.settle();
      };

      let assetPathEntries, originalHistoryId, originalPagePath;

      beforeEach(() => {
        assetPathEntries = AssetPathRegistry.entries;
        originalHistoryId = Hologram.historyId;
        originalPagePath = Hologram.pagePath;
        globalThis.Hologram.assetManifest = {};
        sinon.stub(window, "scrollTo");
        sinon.stub(Sse, "start");
        seedCurrentPage();
      });

      afterEach(async () => {
        // The tab shows a page that is not an error page again.
        await mountPage(errorPagePayload());

        window.scrollTo.restore();
        Sse.start.restore();
        delete window.requestAnimationFrame;
        delete globalThis.Hologram.assetManifest;
        AssetPathRegistry.entries = assetPathEntries;
        Hologram.historyId = originalHistoryId;
        Hologram.pagePath = originalPagePath;
        Hologram.virtualDocument = null;
        LiveReload.pageBundleDigests.delete(errorPageModule.value);
        removeBundleScripts();
        sessionStorage.clear();
        ComponentRegistry.clear();
      });

      it("is known once the error page mounts", async () => {
        await mountPage(errorPagePayload({requestedPage: requestedPageFields}));

        assert.deepStrictEqual(
          Hologram.requestedPageModule(),
          requestedPage.pageModule,
        );
      });

      it("is none once another page mounts after the error page", async () => {
        await mountPage(errorPagePayload({requestedPage: requestedPageFields}));
        await mountPage(errorPagePayload());

        assert.isNull(Hologram.requestedPageModule());
      });

      it("is in the snapshot of the error page when it is left", async () => {
        await mountPage(errorPagePayload({requestedPage: requestedPageFields}));

        const nextPayload = errorPagePayload();
        const serializeSpy = sinon.spy(Serializer, "serialize");

        try {
          await mountPage(nextPayload);

          const snapshot = serializeSpy.firstCall.args[0];

          assert.deepStrictEqual(snapshot.pageModule, errorPageModule);
          assert.deepStrictEqual(snapshot.requestedPage, requestedPage);
        } finally {
          serializeSpy.restore();
        }
      });
    });

    // The page's adds and drops were worked out from the receipts its request claimed. What went
    // into the registry since - a late reply of the page left - goes.
    describe("the receipts the page mounts with", () => {
      // A module of its own: the mount registers it, and the neighbouring tests rely on theirs not
      // being registered.
      const receiptsPageModule = Type.atom(
        "Elixir.Hologram.Test.Fixtures.ReceiptsPage",
      );

      const receipt = (channel, token) =>
        Type.tuple([Type.atom(channel), Type.bitstring("layout"), token]);

      const keptReceipt = receipt("kept", Type.bitstring("token-kept"));
      const droppedReceipt = receipt(
        "dropped",
        Type.bitstring("token-dropped"),
      );
      const lateReceipt = receipt("late", Type.bitstring("token-late"));
      const addedReceipt = receipt("added", Type.bitstring("token-added"));
      const grantedReceipt = receipt(
        "granted",
        Type.bitstring("token-granted"),
      );
      const revokedReceipt = receipt(
        "revoked",
        Type.bitstring("token-revoked"),
      );
      const staleReceipt = receipt("refreshed", Type.bitstring("token-stale"));
      const freshReceipt = receipt("refreshed", Type.bitstring("token-fresh"));

      const key = (channel) =>
        encodedSubscriptionReceiptKey(Type.atom(channel), "layout");

      const receiptsPagePayload = (fields = {}) => ({
        ...payloadFor("receipts-page"),
        pageModule: serialized(receiptsPageModule),
        ...fields,
      });

      // Loads the page and has its bundle announce itself, so that the mount runs, up to its frame.
      // Only the frame that shows the page runs.
      const mountPage = async (payload) => {
        window.requestAnimationFrame = (callback) => {
          window.requestAnimationFrame = () => {};
          callback();
        };

        await Hologram.loadNewPage("/target", payload);

        globalThis.Hologram.pendingScripts = [
          {define: () => null, digest: payload.pageDigest},
        ];

        ScriptRegistry.defineLoaded({});
        MountGate.settle();
      };

      let assetPathEntries, originalHistoryId, originalPagePath;

      beforeEach(async () => {
        assetPathEntries = AssetPathRegistry.entries;
        originalHistoryId = Hologram.historyId;
        originalPagePath = Hologram.pagePath;
        globalThis.Hologram.assetManifest = {};
        sinon.stub(window, "scrollTo");
        sinon.stub(Sse, "start");
        seedCurrentPage();

        // What the request claimed.
        App.subscriptionReceiptRegistry.entries.clear();

        App.subscriptionReceiptRegistry.merge(
          Type.list([
            keptReceipt,
            droppedReceipt,
            revokedReceipt,
            staleReceipt,
          ]),
          Type.list(),
        );

        const claimedSubReceipts = App.subscriptionReceiptRegistry.claim();

        // What a late reply of the page left did meanwhile: an add, and a drop of a receipt the
        // page mounted now keeps.
        App.subscriptionReceiptRegistry.merge(
          Type.list([lateReceipt]),
          Type.list([
            Type.tuple([Type.atom("kept"), Type.bitstring("layout")]),
          ]),
        );

        // What the live connection sent meanwhile: a grant, a drop and a refresh.
        App.subscriptionReceiptRegistry.mergeStreamed(
          Type.list([grantedReceipt, freshReceipt]),
          Type.list([
            Type.tuple([Type.atom("revoked"), Type.bitstring("layout")]),
          ]),
        );

        await mountPage(
          receiptsPagePayload({
            claimedSubReceipts: claimedSubReceipts,
            subReceiptAdds: serialized(Type.list([addedReceipt])),
            subReceiptDrops: serialized(
              Type.list([
                Type.tuple([Type.atom("dropped"), Type.bitstring("layout")]),
              ]),
            ),
          }),
        );
      });

      afterEach(() => {
        window.scrollTo.restore();
        Sse.start.restore();
        delete window.requestAnimationFrame;
        delete globalThis.Hologram.assetManifest;
        AssetPathRegistry.entries = assetPathEntries;
        Hologram.historyId = originalHistoryId;
        Hologram.pagePath = originalPagePath;
        Hologram.virtualDocument = null;
        LiveReload.pageBundleDigests.delete(receiptsPageModule.value);
        removeBundleScripts();
        sessionStorage.clear();
        ComponentRegistry.clear();
        App.subscriptionReceiptRegistry.entries.clear();
        App.subscriptionReceiptRegistry.releaseClaims();
      });

      it("leave out a receipt that went into the registry after the request", () => {
        assert.isFalse(
          App.subscriptionReceiptRegistry.entries.has(key("late")),
        );
      });

      it("keep a claimed receipt the page keeps", () => {
        assert.deepStrictEqual(
          App.subscriptionReceiptRegistry.entries.get(key("kept")),
          keptReceipt,
        );
      });

      it("leave out a claimed receipt the page drops", () => {
        assert.isFalse(
          App.subscriptionReceiptRegistry.entries.has(key("dropped")),
        );
      });

      it("hold the receipts the page adds", () => {
        assert.deepStrictEqual(
          App.subscriptionReceiptRegistry.entries.get(key("added")),
          addedReceipt,
        );
      });

      it("hold a receipt the live connection granted after the request", () => {
        assert.deepStrictEqual(
          App.subscriptionReceiptRegistry.entries.get(key("granted")),
          grantedReceipt,
        );
      });

      it("leave out a receipt the live connection dropped after the request", () => {
        assert.isFalse(
          App.subscriptionReceiptRegistry.entries.has(key("revoked")),
        );
      });

      it("hold a receipt the live connection refreshed after the request as refreshed", () => {
        assert.deepStrictEqual(
          App.subscriptionReceiptRegistry.entries.get(key("refreshed")),
          freshReceipt,
        );
      });

      // No page fetched before the mount is mounted after it.
      it("leave no claims behind", () => {
        assert.equal(App.subscriptionReceiptRegistry.claims.size, 0);
      });
    });

    describe("the server exception an error page is shown for", () => {
      const overlay = () =>
        document.getElementById("hologram-server-error-overlay");

      const overlayText = () => overlay().lastChild.textContent;

      const serverError = [
        [{text: "** (RuntimeError) my message", tone: "banner"}],
      ];

      // Modules of each test's own: the mount registers them, and a page whose module is registered
      // doesn't wait for its bundle.
      const pagePayload = (name, fields = {}) => ({
        ...payloadFor(`server-error-${testCount}-${name}`),
        identityPeriod: IdentityTracker.period,
        pageModule: serialized(
          Type.atom(
            `Elixir.Hologram.Test.Fixtures.ServerError${testCount}.${name}`,
          ),
        ),
        ...fields,
      });

      const errorPagePayload = (fields = {}) =>
        pagePayload("ErrorPage", {serverError: serverError, ...fields});

      const runFrame = () => {
        const callbacks = frames;
        frames = [];
        callbacks.forEach((callback) => callback());
      };

      const announceBundle = (payload) => {
        globalThis.Hologram.pendingScripts = [
          {define: () => null, digest: payload.pageDigest},
        ];

        ScriptRegistry.defineLoaded({});
        MountGate.settle();
      };

      const showPage = async (payload) => {
        await Hologram.loadNewPage("/target", payload);
        runFrame();
      };

      const mountPage = async (payload) => {
        await showPage(payload);
        announceBundle(payload);
        runFrame();
      };

      let assetPathEntries,
        frames,
        instanceId,
        originalHistoryId,
        originalPagePath,
        renderStub;

      let testCount = 0;

      beforeEach(() => {
        IdentityTracker.init("tag-1");

        testCount += 1;

        assetPathEntries = AssetPathRegistry.entries;
        frames = [];
        instanceId = App.instanceId;
        originalHistoryId = Hologram.historyId;
        originalPagePath = Hologram.pagePath;

        globalThis.Hologram.assetManifest = {};
        globalThis.Hologram.config.errorOverlay = true;
        window.requestAnimationFrame = (callback) => frames.push(callback);

        renderStub = sinon.stub(Hologram, "render");
        sinon.stub(window, "scrollTo");
        sinon.stub(Sse, "start");
        seedCurrentPage();
      });

      afterEach(() => {
        ServerErrorOverlay.hide();

        renderStub.restore();
        window.scrollTo.restore();
        Sse.start.restore();

        delete window.requestAnimationFrame;
        delete globalThis.Hologram.assetManifest;
        globalThis.Hologram.config.errorOverlay = false;

        clearIdentityTracker();
        App.instanceId = instanceId;
        AssetPathRegistry.entries = assetPathEntries;
        Hologram.historyId = originalHistoryId;
        Hologram.pageIdentityPeriod = null;
        Hologram.pagePath = originalPagePath;
        Hologram.virtualDocument = null;
        LiveReload.pageBundleDigests.clear();
        removeBundleScripts();
        sessionStorage.clear();
        ComponentRegistry.clear();
      });

      // A live reload of the page reloads the tab while the page loads, and not once it is on
      // screen (see LiveReload.handleReload()).
      it("leaves no page loading once the page mounts", async () => {
        const payload = errorPagePayload();

        await showPage(payload);

        assert.isNotNull(Hologram.loadingPageModule());

        announceBundle(payload);

        assert.isNull(Hologram.loadingPageModule());
      });

      it("names the page loading when the tab holds its code", async () => {
        const payload = errorPagePayload();

        await mountPage(payload);

        const requestSpy = sinon.spy(LiveReload, "recordPageBundleRequest");

        try {
          // The chunk it waits for keeps the mount from running at once.
          await Hologram.loadNewPage(
            "/target",
            errorPagePayload({chunks: ["held-chunk"]}),
          );

          runFrame();

          // The page's bundle isn't asked for again.
          sinon.assert.notCalled(requestSpy);
        } finally {
          requestSpy.restore();
        }

        assert.deepStrictEqual(
          Hologram.loadingPageModule(),
          Deserializer.deserialize(payload.pageModule),
        );
      });

      it("is shown over the error page once its first render is done", async () => {
        const payload = errorPagePayload();

        renderStub.callsFake(() => assert.isNull(overlay()));

        await showPage(payload);
        announceBundle(payload);

        assert.isNull(overlay());

        runFrame();

        sinon.assert.calledOnce(renderStub);
        assert.equal(overlayText(), "** (RuntimeError) my message");
      });

      it("is shown when the error page's first render raises", async () => {
        const payload = errorPagePayload();

        renderStub.throws(new Error("my render error"));

        await showPage(payload);
        announceBundle(payload);

        assert.throws(() => runFrame(), Error, "my render error");
        assert.equal(overlayText(), "** (RuntimeError) my message");
      });

      it("is not shown when the overlay is disabled", async () => {
        globalThis.Hologram.config.errorOverlay = false;

        await mountPage(errorPagePayload());

        assert.isNull(overlay());
      });

      it("is not shown over a page that came with none", async () => {
        await mountPage(pagePayload("Page"));

        assert.isNull(overlay());
      });

      it("gives way to the one the next error page is shown for", async () => {
        await mountPage(errorPagePayload());

        await mountPage(
          errorPagePayload({
            serverError: [
              [{text: "** (RuntimeError) my other message", tone: "banner"}],
            ],
          }),
        );

        assert.equal(overlayText(), "** (RuntimeError) my other message");
      });

      // The overlay stops the body from scrolling while it is up, and the destination's patch can
      // set the body's style.
      it("is taken down before the next page is patched in", async () => {
        await mountPage(errorPagePayload());
        assert.isNotNull(overlay());

        const patchStub = sinon
          .stub(Vdom, "patchVirtualDocument")
          .callsFake((virtualDocument) => {
            assert.isNull(overlay());
            return virtualDocument;
          });

        try {
          await showPage(pagePayload("Page"));

          sinon.assert.calledOnce(patchStub);
          assert.isNull(overlay());
        } finally {
          patchStub.restore();
        }
      });

      it("is taken down by Back, and not shown again by a restored error page", async () => {
        await mountPage(pagePayload("Page"));
        const pageHistoryId = Hologram.historyId;

        await mountPage(errorPagePayload());
        const errorPageHistoryId = Hologram.historyId;

        assert.isNotNull(overlay());

        renderStub.callsFake(() => assert.isNull(overlay()));

        await Hologram.handlePopstateEvent({state: pageHistoryId});
        runFrame();

        assert.isNull(overlay());

        await Hologram.handlePopstateEvent({state: errorPageHistoryId});
        runFrame();

        sinon.assert.callCount(renderStub, 4);
        assert.isNull(overlay());
      });

      it("is dropped when Back leaves the error page before it mounts", async () => {
        await mountPage(pagePayload("Page"));
        const pageHistoryId = Hologram.historyId;

        await showPage(errorPagePayload());
        await Hologram.handlePopstateEvent({state: pageHistoryId});
        runFrame();

        assert.isNull(overlay());
      });

      it("is not shown over a page that took the error page's place before its first render", async () => {
        const payload = errorPagePayload();

        await showPage(payload);

        // The next page's frame is asked for before the error page's mount asks for its own, so it
        // comes first.
        await Hologram.loadNewPage("/next", pagePayload("UnmountedPage"));
        announceBundle(payload);
        runFrame();

        assert.isNull(overlay());
      });
    });

    // A bundle that never loads would otherwise end the navigation in silence: it never announces
    // itself, so the mount never runs and the page on screen stays put.
    describe("page bundle that fails to load", () => {
      beforeEach(() => {
        window.requestAnimationFrame = (callback) => callback();
        seedCurrentPage();
      });

      afterEach(() => {
        delete window.requestAnimationFrame;
        Hologram.virtualDocument = null;
        removeBundleScripts();
      });

      it("raises rather than leaving the navigation unfinished", async () => {
        await Hologram.loadNewPage("/target-eee", payloadFor("eee"));

        const script = bundleScript("eee");

        assert.isNotNull(script);

        assertRaisedLater(
          () => script.onerror(),
          HologramRuntimeError,
          `Failed to load script: ${bundlePath("eee")}`,
        );
      });

      it("forgets the mount that waited for the bundle", async () => {
        await Hologram.loadNewPage("/target-fff", payloadFor("fff"));

        assert.isNotNull(MountGate.pendingMount);

        assert.lengthOf(
          errorsRaisedLater(() => bundleScript("fff").onerror()),
          1,
        );

        assert.isNull(MountGate.pendingMount);
      });

      // The bundle of a page left behind by a later navigation is no longer what the mount waits
      // for, so its failure says nothing about the navigation now in flight.
      it("leaves a later navigation's mount waiting", async () => {
        await Hologram.loadNewPage("/target-iii", payloadFor("iii"));
        const supersededScript = bundleScript("iii");

        await Hologram.loadNewPage("/target-jjj", payloadFor("jjj"));

        assert.lengthOf(
          errorsRaisedLater(() => supersededScript.onerror()),
          1,
        );

        assert.deepStrictEqual(Array.from(MountGate.requiredDigests), ["jjj"]);
        assert.isNotNull(MountGate.pendingMount);
      });

      // A new need for the bundle is a new attempt at it.
      it("fetches the bundle again on the next navigation to the page", async () => {
        await Hologram.loadNewPage("/target-kkk", payloadFor("kkk"));

        const failedScript = bundleScript("kkk");
        assert.lengthOf(
          errorsRaisedLater(() => failedScript.onerror()),
          1,
        );
        failedScript.remove();

        await Hologram.loadNewPage("/target-kkk", payloadFor("kkk"));

        assert.isNotNull(bundleScript("kkk"));
        assert.equal(ScriptRegistry.statuses.get("kkk"), "requested");
        assert.isNotNull(MountGate.pendingMount);
      });

      // The mount that would have answered for this page is never going to run, so nothing it
      // carries can be resolved. Holding would swallow every later dispatch for the rest of the
      // session, so the epoch is recorded dead and what belongs to it is dropped - and said.
      it("drops a dispatch once the mount can no longer happen", async () => {
        const clock = sinon.useFakeTimers({shouldClearNativeTimers: true});

        const executeActionStub = sinon
          .stub(Hologram, "executeAction")
          .callsFake((_action) => null);

        const warnStub = sinon.stub(console, "warn");

        try {
          await Hologram.loadNewPage("/target-hhh", payloadFor("hhh"));

          assertRaisedLater(
            () => bundleScript("hhh").onerror(),
            HologramRuntimeError,
            `Failed to load script: ${bundlePath("hhh")}`,
          );

          Hologram.scheduleAction(
            Type.actionStruct({
              name: Type.atom("after_bundle_failure"),
              params: Type.map(),
              target: cid1,
            }),
            Hologram.domEpoch,
          );

          clock.tick(5000);

          sinon.assert.notCalled(executeActionStub);
          sinon.assert.calledOnce(warnStub);
        } finally {
          clock.restore();
          executeActionStub.restore();
          warnStub.restore();
        }
      });
    });
  });

  describe("loadUntaggedEntries()", () => {
    afterEach(() => {
      sessionStorage.clear();
      Hologram.untaggedEntries = new Map();
    });

    it("reads the list from session storage", () => {
      sessionStorage.setItem(
        "hologram_untagged_entries",
        JSON.stringify({
          "key-load-1": {address: "/a", pageId: "history-load-1"},
        }),
      );

      Hologram.loadUntaggedEntries();

      assert.deepStrictEqual(
        Hologram.untaggedEntries,
        new Map([["key-load-1", {address: "/a", pageId: "history-load-1"}]]),
      );
    });

    it("holds none when nothing is stored", () => {
      Hologram.untaggedEntries = new Map([["key-load-2", {}]]);

      Hologram.loadUntaggedEntries();

      assert.equal(Hologram.untaggedEntries.size, 0);
    });

    it("holds none where storage is denied", () => {
      const getItemStub = sinon
        .stub(Object.getPrototypeOf(sessionStorage), "getItem")
        .throws(new Error("denied"));

      try {
        Hologram.loadUntaggedEntries();
      } finally {
        getItemStub.restore();
      }

      assert.equal(Hologram.untaggedEntries.size, 0);
    });
  });

  describe("handlePrefetchPageNotPage()", () => {
    let navigateBrowserToStub;

    beforeEach(() => {
      navigateBrowserToStub = sinon.stub(Hologram, "navigateBrowserTo");
    });

    afterEach(() => navigateBrowserToStub.restore());

    it("leaves the app when navigate has already been confirmed", async () => {
      Hologram.prefetchedPages = new Map([
        [
          "dummy_map_key",
          {
            isNavigateConfirmed: true,
            isPage: true,
            navigation: Hologram.navigationCount,
            pagePath: "/my-page-path",
            payload: null,
            timestamp: Date.now(),
          },
        ],
      ]);

      Hologram.handlePrefetchPageNotPage("dummy_map_key");

      assert.equal(Hologram.prefetchedPages.size, 0);

      await waitForEventLoop();

      sinon.assert.calledOnceWithExactly(
        navigateBrowserToStub,
        "/my-page-path",
      );
    });

    it("waits for the store before leaving the app", async () => {
      let record;

      Hologram.prefetchedPages = new Map([
        [
          "dummy_map_key",
          {
            isNavigateConfirmed: true,
            isPage: true,
            navigation: Hologram.navigationCount,
            pagePath: "/my-page-path",
            payload: null,
            timestamp: Date.now(),
          },
        ],
      ]);

      Hologram.dataLayer = {
        saved: () =>
          new Promise((resolve) => {
            record = resolve;
          }),
        stopped: () => false,
      };

      try {
        Hologram.handlePrefetchPageNotPage("dummy_map_key");

        await waitForEventLoop();

        sinon.assert.notCalled(navigateBrowserToStub);

        record();
        await waitForEventLoop();

        sinon.assert.calledOnceWithExactly(
          navigateBrowserToStub,
          "/my-page-path",
        );
      } finally {
        Hologram.dataLayer = null;
      }
    });

    // Going back or forward, or another click, after the click on the link.
    it("stays in the app when a navigation was begun after the click", () => {
      Hologram.prefetchedPages = new Map([
        [
          "dummy_map_key",
          {
            isNavigateConfirmed: true,
            isPage: true,
            navigation: Hologram.navigationCount - 1,
            pagePath: "/my-page-path",
            payload: null,
            timestamp: Date.now(),
          },
        ],
      ]);

      Hologram.handlePrefetchPageNotPage("dummy_map_key");

      assert.equal(Hologram.prefetchedPages.size, 0);
      sinon.assert.notCalled(navigateBrowserToStub);
    });

    // Before the click, the answer is only remembered: leaving the app on hover would take the
    // user somewhere they have not asked to go.
    it("marks the entry when navigate hasn't been confirmed", () => {
      const mapKey = "dummy_map_key";

      Hologram.prefetchedPages = new Map([
        [
          mapKey,
          {
            isNavigateConfirmed: false,
            isPage: true,
            pagePath: "/my-page-path",
            payload: null,
            timestamp: Date.now(),
          },
        ],
      ]);

      Hologram.handlePrefetchPageNotPage(mapKey);

      assert.equal(Hologram.prefetchedPages.size, 1);
      assert.isFalse(Hologram.prefetchedPages.get(mapKey).isPage);
      sinon.assert.notCalled(navigateBrowserToStub);
    });

    it("no prefetchedPages map entry", () => {
      Hologram.prefetchedPages = new Map();

      Hologram.handlePrefetchPageNotPage("dummy_map_key");

      assert.equal(Hologram.prefetchedPages.size, 0);
      sinon.assert.notCalled(navigateBrowserToStub);
    });
  });

  describe("handlePrefetchPageSuccess()", () => {
    let loadNewPageStub;

    beforeEach(() => {
      loadNewPageStub = sinon
        .stub(Hologram, "loadNewPage")
        .callsFake((_pagePath, _payload) => null);
    });

    afterEach(() => Hologram.loadNewPage.restore());

    it("no prefetchedPages map entry", () => {
      Hologram.prefetchedPages = new Map();

      Hologram.handlePrefetchPageSuccess("dummy_map_key", {type: "page"});

      // Can't use assert.deepStrictEqual for Maps
      assert.instanceOf(Hologram.prefetchedPages, Map);
      assert.equal(Hologram.prefetchedPages.size, 0);

      sinon.assert.notCalled(loadNewPageStub);
    });

    it("navigate has been confirmed", () => {
      Hologram.prefetchedPages = new Map([
        [
          "dummy_map_key",
          {
            payload: null,
            isNavigateConfirmed: true,
            navigation: Hologram.navigationCount,
            pagePath: "/my-page-path",
            timestamp: Date.now(),
          },
        ],
      ]);

      Hologram.handlePrefetchPageSuccess("dummy_map_key", {type: "page"});

      // Can't use assert.deepStrictEqual for Maps
      assert.instanceOf(Hologram.prefetchedPages, Map);
      assert.equal(Hologram.prefetchedPages.size, 0);

      sinon.assert.calledOnceWithExactly(loadNewPageStub, "/my-page-path", {
        type: "page",
      });
    });

    // Going back or forward, or another click, after the click on the link, while the page was
    // still being fetched.
    it("drops the page when a navigation was begun after the click", () => {
      Hologram.prefetchedPages = new Map([
        [
          "dummy_map_key",
          {
            payload: null,
            isNavigateConfirmed: true,
            navigation: Hologram.navigationCount - 1,
            pagePath: "/my-page-path",
            timestamp: Date.now(),
          },
        ],
      ]);

      Hologram.handlePrefetchPageSuccess("dummy_map_key", {type: "page"});

      assert.equal(Hologram.prefetchedPages.size, 0);
      sinon.assert.notCalled(loadNewPageStub);
    });

    it("navigate hasn't been confirmed", () => {
      const mapKey = "dummy_map_key";
      const timestamp = Date.now();

      Hologram.prefetchedPages = new Map([
        [
          mapKey,
          {
            payload: null,
            isNavigateConfirmed: false,
            pagePath: "/my-page-path",
            timestamp: timestamp,
          },
        ],
      ]);

      Hologram.handlePrefetchPageSuccess(mapKey, {type: "page"});

      // Can't use assert.deepStrictEqual for Maps
      assert.instanceOf(Hologram.prefetchedPages, Map);
      assert.equal(Hologram.prefetchedPages.size, 1);
      assert.isTrue(Hologram.prefetchedPages.has(mapKey));

      const mapValue = Hologram.prefetchedPages.get(mapKey);

      assert.deepStrictEqual(mapValue, {
        payload: {type: "page"},
        isNavigateConfirmed: false,
        pagePath: "/my-page-path",
        timestamp: timestamp,
      });

      sinon.assert.notCalled(loadNewPageStub);
    });

    describe("the receipts the request claimed", () => {
      const mapKey = "dummy_map_key";

      const entry = (payload) => ({
        payload: payload,
        isNavigateConfirmed: false,
        pagePath: "/my-page-path",
        timestamp: Date.now(),
      });

      afterEach(() => App.subscriptionReceiptRegistry.releaseClaims());

      it("keep the page while the claim is held", () => {
        Hologram.prefetchedPages = new Map([[mapKey, entry(null)]]);

        const payload = {
          claimedSubReceipts: App.subscriptionReceiptRegistry.claim(),
          type: "page",
        };

        Hologram.handlePrefetchPageSuccess(mapKey, payload);

        assert.strictEqual(
          Hologram.prefetchedPages.get(mapKey).payload,
          payload,
        );
      });

      // A prefetch made before the last mount, answering into an entry the same link made since.
      it("drop the page once the claim went with a mount", () => {
        Hologram.prefetchedPages = new Map([[mapKey, entry(null)]]);

        const claim = App.subscriptionReceiptRegistry.claim();
        App.subscriptionReceiptRegistry.releaseClaims();

        Hologram.handlePrefetchPageSuccess(mapKey, {
          claimedSubReceipts: claim,
          type: "page",
        });

        assert.isNull(Hologram.prefetchedPages.get(mapKey).payload);
      });

      // Going back or forward, or another click, after the click on the link, while the page was
      // still being fetched.
      it("let go of the claim when a navigation was begun after the click", () => {
        Hologram.prefetchedPages = new Map([
          [
            mapKey,
            {
              ...entry(null),
              isNavigateConfirmed: true,
              navigation: Hologram.navigationCount - 1,
            },
          ],
        ]);

        const claim = App.subscriptionReceiptRegistry.claim();

        Hologram.handlePrefetchPageSuccess(mapKey, {
          claimedSubReceipts: claim,
          type: "page",
        });

        assert.isFalse(App.subscriptionReceiptRegistry.claims.has(claim));
      });

      it("let go of the claim of the page the entry held before", () => {
        const earlierClaim = App.subscriptionReceiptRegistry.claim();

        Hologram.prefetchedPages = new Map([
          [mapKey, entry({claimedSubReceipts: earlierClaim, type: "page"})],
        ]);

        Hologram.handlePrefetchPageSuccess(mapKey, {
          claimedSubReceipts: App.subscriptionReceiptRegistry.claim(),
          type: "page",
        });

        assert.isFalse(
          App.subscriptionReceiptRegistry.claims.has(earlierClaim),
        );
      });
    });
  });

  describe("handlePageshowEvent()", () => {
    let calls;

    beforeEach(() => {
      calls = {
        check: sinon.stub(Hologram, "checkIdentity").resolves(),
        connect: sinon.stub(Client, "connect"),
        isConnected: sinon.stub(Client, "isConnected").returns(true),
        resumeBroadcast: sinon.stub(IdentityBroadcast, "resume"),
        resumeStream: sinon.stub(Sse, "resume"),
      };
    });

    afterEach(() => {
      Object.values(calls).forEach((stub) => stub.restore());
    });

    // A login another tab posts must be either heard or in the cookie the two requests carry.
    it("opens the identity channel before it asks who is logged in and reopens the stream", () => {
      Hologram.handlePageshowEvent({persisted: true});

      sinon.assert.calledOnce(calls.resumeBroadcast);
      sinon.assert.callOrder(calls.resumeBroadcast, calls.check);
      sinon.assert.callOrder(calls.resumeBroadcast, calls.resumeStream);
      sinon.assert.calledOnceWithExactly(calls.connect, true);
    });

    it("leaves a connected page that was not in the cache as it is", () => {
      Hologram.handlePageshowEvent({persisted: false});

      sinon.assert.notCalled(calls.resumeBroadcast);
      sinon.assert.notCalled(calls.check);
      sinon.assert.notCalled(calls.resumeStream);
      sinon.assert.notCalled(calls.connect);
    });
  });

  describe("handlePopstateEvent()", () => {
    // A snapshot is restored only for the identity it was taken for, so the tests that restore one
    // seed it with the current period. The page has had its first render, unless a test says
    // otherwise: a popstate before it waits for it.
    beforeEach(() => {
      IdentityTracker.init("1.tag-1");
      Hologram.bootState = "rendered";
      Hologram.virtualDocument = {sel: "html", data: {}, children: []};
    });

    afterEach(() => {
      clearIdentityTracker();
      Hologram.bootState = "pending";
      Hologram.bootStateWaiters = [];
      Hologram.pageIdentityPeriod = null;
      Hologram.virtualDocument = null;
    });

    // A click on a Link, say, while the snapshot is read. What the visitor did last is that.
    it("leaves the entry to a navigation that started while the snapshot was read", async () => {
      const originalConfig = globalThis.Hologram.config;
      globalThis.Hologram.config = {...originalConfig, liveReload: true};

      sessionStorage.setItem(
        snapshotKeyOf("history-overtaken"),
        Serializer.serialize(
          {
            componentRegistryEntries: Type.map(),
            identityPeriod: IdentityTracker.period,
            instanceId: "overtaken-instance",
            pageModule: Type.atom("Elixir.Hologram.Test.Fixtures.Module7"),
            pageParams: Type.map(),
            scrollPosition: [0, 0],
            subscriptionReceipts: [],
            url: ownUrl(),
          },
          "client",
        ),
      );

      let answer;

      const fetchStub = sinon
        .stub(Client, "fetchPageDigest")
        .returns(new Promise((resolve) => (answer = resolve)));

      const fetchPageStub = sinon
        .stub(Client, "fetchPage")
        .rejects(new Error("not to be fetched"));

      const historyId = Hologram.historyId;
      const registryEpoch = Hologram.registryEpoch;

      try {
        const restoring = Hologram.handlePopstateEvent({
          state: "history-overtaken",
        });

        await waitForEventLoop();

        sinon.assert.calledOnce(fetchStub);

        Hologram.navigationCount += 1;

        answer("overtaken-digest");
        await restoring;

        sinon.assert.notCalled(fetchPageStub);
        assert.equal(Hologram.historyId, historyId);
        assert.equal(Hologram.registryEpoch, registryEpoch);
      } finally {
        fetchPageStub.restore();
        fetchStub.restore();
        sessionStorage.clear();
        globalThis.Hologram.config = originalConfig;
      }
    });

    // The entry's page would run the same code the server can no longer serve.
    describe("in a tab the server stopped serving", () => {
      let record, reloadStub;

      beforeEach(() => {
        reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");

        Hologram.dataLayer = {
          actorKeyChanges: () => 0,
          pageAnswers: () => [],
          pageCounts: () => [],
          saved: () =>
            new Promise((resolve) => {
              record = resolve;
            }),
          stopped: () => true,
        };
      });

      // A popstate that read a snapshot advanced the registry's epoch, which leaves a navigation
      // under way until a mount closes it - and these tests never mount.
      afterEach(() => {
        reloadStub.restore();
        Hologram.dataLayer = null;
        Hologram.domEpoch = 0;
        Hologram.registryEpoch = 0;
      });

      it("loads the entry afresh once what the person wrote is saved", async () => {
        const restoring = Hologram.handlePopstateEvent({
          state: "history-stopped-1",
        });

        await waitForEventLoop();

        sinon.assert.notCalled(reloadStub);

        record();
        await restoring;

        sinon.assert.calledOnce(reloadStub);
      });

      it("leaves the entry to a navigation that took over while saving", async () => {
        const restoring = Hologram.handlePopstateEvent({
          state: "history-stopped-2",
        });

        await waitForEventLoop();

        Hologram.navigationCount += 1;

        record();
        await restoring;

        sinon.assert.notCalled(reloadStub);
      });

      // The stop can arrive while the snapshot is read.
      it("loads the entry afresh when the stop arrives while the snapshot is read", async () => {
        const saving = sinon.stub().resolves(null);
        const stopped = sinon.stub();

        stopped.onFirstCall().returns(false);
        stopped.returns(true);

        Hologram.dataLayer = {
          actorKeyChanges: () => 0,
          pageAnswers: () => [],
          pageCounts: () => [],
          saved: saving,
          stopped,
        };

        await Hologram.handlePopstateEvent({state: "history-stopped-4"});

        sinon.assert.calledOnce(saving);
        sinon.assert.calledOnce(reloadStub);
      });

      // Or while the page's bundle is asked for, before the snapshot is restored.
      it("loads the entry afresh when the stop arrives before the snapshot is restored", async () => {
        const saving = sinon.stub().resolves(null);
        const stopped = sinon.stub().returns(false);

        Hologram.dataLayer = {
          actorKeyChanges: () => 0,
          pageAnswers: () => [],
          pageCounts: () => [],
          saved: saving,
          stopped,
        };

        sessionStorage.setItem(
          snapshotKeyOf("history-stopped-5"),
          Serializer.serialize(
            {
              componentRegistryEntries: Type.map(),
              identityPeriod: IdentityTracker.period,
              instanceId: "popstate-instance",
              pageModule: Type.atom("Elixir.Hologram.Test.Fixtures.Module7"),
              pageParams: Type.map(),
              scrollPosition: [0, 0],
              subscriptionReceipts: [],
              url: ownUrl(),
            },
            "client",
          ),
        );

        const fetchStub = sinon
          .stub(Client, "fetchPageDigest")
          .callsFake((_pageModule, onSuccess) => {
            stopped.returns(true);

            return onSuccess("stopped-5-digest");
          });

        const historyId = Hologram.historyId;

        try {
          await Hologram.handlePopstateEvent({state: "history-stopped-5"});
        } finally {
          fetchStub.restore();
          sessionStorage.clear();

          document.head
            .querySelectorAll("script[src^='/hologram/']")
            .forEach((script) => script.remove());

          ScriptRegistry.statuses.clear();
          MountGate.require([]);
          MountGate.cancel();
        }

        sinon.assert.calledOnce(saving);
        sinon.assert.calledOnce(reloadStub);
        assert.equal(Hologram.historyId, historyId);
      });

      // The browser scrolls to a #fragment of the page on screen, which is not leaving it.
      it("leaves a jump to a fragment of the page on screen alone", async () => {
        Hologram.historyId = "history-stopped-3";

        try {
          await Hologram.handlePopstateEvent({state: "history-stopped-3"});
        } finally {
          Hologram.historyId = null;
        }

        sinon.assert.notCalled(reloadStub);
      });
    });

    // The history's side of the navigation boundary. The handler needs a page to restore, and
    // the only way in from outside is the storage it reads: a snapshot is seeded in session
    // storage, which the handler reads before OPFS, under the key it derives from the history id.
    it("detaches the listeners of the page being left", async () => {
      const handler = sinon.spy();
      const instanceId = App.instanceId;

      const pageSnapshot = {
        componentRegistryEntries: Type.map(),
        identityPeriod: IdentityTracker.period,
        instanceId: "popstate-instance",
        pageModule: Type.atom("Elixir.Hologram.Test.Fixtures.Module7"),
        pageParams: Type.map(),
        scrollPosition: [0, 0],
        subscriptionReceipts: [],
        url: ownUrl(),
      };

      sessionStorage.setItem(
        snapshotKeyOf("history-1"),
        Serializer.serialize(pageSnapshot, "client"),
      );

      const consoleErrorStub = sinon.stub(console, "error");
      const fetchStub = sinon.stub(Client, "fetchPageDigest");

      try {
        EventListenerRegistry.reconcile([
          {
            target: window,
            ...EventListeners.domEvent(window, "keydown"),
            handler,
          },
        ]);

        await Hologram.handlePopstateEvent({state: "history-1"});

        window.dispatchEvent(new KeyboardEvent("keydown"));

        sinon.assert.notCalled(handler);
      } finally {
        EventListenerRegistry.detachAll();
        fetchStub.restore();
        consoleErrorStub.restore();
        sessionStorage.clear();
        ComponentRegistry.clear();
        App.instanceId = instanceId;
        Hologram.domEpoch = 0;
        Hologram.registryEpoch = 0;
      }
    });

    // A navigation the browser's history closes may have shown its destination and never
    // mounted it. The restore that follows has no interim patch, so its mount's render is where
    // the restored page appears, and the flag the shown page left must not say otherwise.
    it("forgets a page shown by the navigation it closes", async () => {
      const instanceId = App.instanceId;

      const pageSnapshot = {
        componentRegistryEntries: Type.map(),
        identityPeriod: IdentityTracker.period,
        instanceId: "popstate-instance",
        pageModule: Type.atom("Elixir.Hologram.Test.Fixtures.Module7"),
        pageParams: Type.map(),
        scrollPosition: [0, 0],
        subscriptionReceipts: [],
        url: ownUrl(),
      };

      sessionStorage.setItem(
        snapshotKeyOf("history-2"),
        Serializer.serialize(pageSnapshot, "client"),
      );

      const consoleErrorStub = sinon.stub(console, "error");
      const fetchStub = sinon.stub(Client, "fetchPageDigest");

      Hologram.isPageShown = true;

      try {
        await Hologram.handlePopstateEvent({state: "history-2"});

        assert.isFalse(Hologram.isPageShown);
      } finally {
        fetchStub.restore();
        consoleErrorStub.restore();
        sessionStorage.clear();
        ComponentRegistry.clear();
        App.instanceId = instanceId;
        Hologram.domEpoch = 0;
        Hologram.registryEpoch = 0;
      }
    });

    // Two presses before the first render both wait for it, and the second is what the visitor did
    // last: the first must not act once the second has begun, whatever its own lookups take.
    it("drops a popstate a later one took over from while it looked up its entry's page", async () => {
      const instanceId = App.instanceId;

      const pageSnapshot = {
        componentRegistryEntries: Type.map(),
        identityPeriod: IdentityTracker.period,
        instanceId: "popstate-instance",
        pageModule: Type.atom("Elixir.Hologram.Test.Fixtures.Module7"),
        pageParams: Type.map(),
        scrollPosition: [0, 0],
        subscriptionReceipts: [],
        url: ownUrl(),
      };

      sessionStorage.setItem(
        snapshotKeyOf("history-superseded-second"),
        Serializer.serialize(pageSnapshot, "client"),
      );

      const consoleErrorStub = sinon.stub(console, "error");
      const fetchStub = sinon.stub(Client, "fetchPageDigest");
      const reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");

      Hologram.bootState = "pending";

      try {
        const firstPopstate = Hologram.handlePopstateEvent({
          state: "history-superseded-first",
        });

        const secondPopstate = Hologram.handlePopstateEvent({
          state: "history-superseded-second",
        });

        Hologram.bootState = "rendered";
        Hologram.bootStateWaiters.forEach((waiter) => waiter("rendered"));
        Hologram.bootStateWaiters = [];

        await Promise.all([firstPopstate, secondPopstate]);

        sinon.assert.notCalled(reloadStub);
        assert.equal(Hologram.registryEpoch, 1);
      } finally {
        reloadStub.restore();
        fetchStub.restore();
        consoleErrorStub.restore();
        sessionStorage.clear();
        ComponentRegistry.clear();
        App.instanceId = instanceId;
        Hologram.domEpoch = 0;
        Hologram.registryEpoch = 0;
      }
    });

    // The state a snapshot holds can carry values of struct types whose protocol implementations
    // only the chunks it was taken with have, so it is restored once they are in. A snapshot can be
    // older than the build that serves the app now, and its chunks are named by digest, so the
    // files it names can be gone: the snapshot is then passed over, with the tab left as it was.
    describe("snapshot that names chunks", () => {
      const pageModule = Type.atom(
        "Elixir.Hologram.Test.Fixtures.RestoredFromSnapshot",
      );

      const announce = (digest) => {
        globalThis.Hologram.pendingScripts = [
          {define: () => null, digest: digest},
        ];

        ScriptRegistry.defineLoaded({});
      };

      const flushPromises = () =>
        new Promise((resolve) => setTimeout(resolve, 0));

      const snapshotChunkScripts = () =>
        Array.from(
          document.head.querySelectorAll(
            'script[src="/hologram/chunk-SNAPSHOT.js"]',
          ),
        );

      // Filed under a history id of its own each time: the handler first saves the page being
      // left under the id it holds, which is the one the last restore went to.
      const seedSnapshot = (
        historyId,
        snapshotPageModule = pageModule,
        scrollPosition = [0, 0],
      ) => {
        const pageSnapshot = {
          chunkDigests: ["SNAPSHOT"],
          componentRegistryEntries: Type.map(),
          identityPeriod: IdentityTracker.period,
          instanceId: "restored-instance",
          pageDigest: "restored-1",
          pageModule: snapshotPageModule,
          pageParams: Type.map(),
          scrollPosition: scrollPosition,
          subscriptionReceipts: [],
          url: ownUrl(),
        };

        sessionStorage.setItem(
          snapshotKeyOf(historyId),
          Serializer.serialize(pageSnapshot, "client"),
        );
      };

      let consoleErrorStub, fetchPageStub, fetchStub, instanceId;

      beforeEach(() => {
        instanceId = App.instanceId;
        consoleErrorStub = sinon.stub(console, "error");
        fetchPageStub = sinon.stub(Client, "fetchPage");

        // The tab does not hold the page's code, so the server is asked which bundle serves it,
        // and the mount then waits for that bundle.
        fetchStub = sinon
          .stub(Client, "fetchPageDigest")
          .callsFake((_pageModule, onSuccess) => {
            if (onSuccess) {
              onSuccess("restored-1");
            }

            return Promise.resolve("restored-1");
          });
      });

      afterEach(() => {
        fetchStub.restore();
        fetchPageStub.restore();
        consoleErrorStub.restore();
        globalThis.Hologram.config.liveReload = false;

        document.head
          .querySelectorAll("script[src^='/hologram/']")
          .forEach((script) => script.remove());

        ScriptRegistry.statuses.clear();
        MountGate.require([]);
        MountGate.cancel();
        LiveReload.pageBundleDigests.delete(pageModule.value);

        sessionStorage.clear();
        ComponentRegistry.clear();
        App.instanceId = instanceId;
        Hologram.domEpoch = 0;
        Hologram.registryEpoch = 0;
      });

      // The entry's page is asked for the way a navigation asks for one, and goes into the entry
      // that exists already. Nothing of the tab is given up for it.
      it("is passed over, and the entry's page asked for, when one of its chunks fails to load", async () => {
        seedSnapshot("history-chunks-1");

        await Hologram.handlePopstateEvent({state: "history-chunks-1"});

        const [script] = snapshotChunkScripts();

        // The restore is prepared for it, so it is no error.
        assert.deepStrictEqual(
          errorsRaisedLater(() => script.onerror()),
          [],
        );

        await flushPromises();

        assert.strictEqual(App.instanceId, instanceId);
        assert.isNull(MountGate.pendingMount);

        sinon.assert.calledOnce(fetchPageStub);

        const [toParam, showPage] = fetchPageStub.firstCall.args;

        assert.deepStrictEqual(toParam, Type.tuple([pageModule, Type.map()]));

        const loadNewPageStub = sinon.stub(Hologram, "loadNewPage");
        const payload = {type: "page"};

        try {
          showPage(payload);

          const {hash, pathname, search} = window.location;

          sinon.assert.calledOnceWithExactly(
            loadNewPageStub,
            `${pathname}${search}${hash}`,
            payload,
            0,
            "history-chunks-1",
          );
        } finally {
          loadNewPageStub.restore();
        }
      });

      // Taken with code other than the page's current one, which is only asked about where live
      // reload runs.
      it("is passed over, and the entry's page asked for, when it is outdated", async () => {
        globalThis.Hologram.config.liveReload = true;

        sessionStorage.setItem(
          snapshotKeyOf("history-chunks-4"),
          Serializer.serialize(
            {
              chunkDigests: ["SNAPSHOT"],
              componentRegistryEntries: Type.map(),
              identityPeriod: IdentityTracker.period,
              instanceId: "restored-instance",
              pageDigest: "outdated-1",
              pageModule: pageModule,
              pageParams: Type.map(),
              runtimeDigest: null,
              scrollPosition: [0, 0],
              subscriptionReceipts: [],
              url: ownUrl(),
            },
            "client",
          ),
        );

        await Hologram.handlePopstateEvent({state: "history-chunks-4"});
        await flushPromises();

        assert.deepStrictEqual(snapshotChunkScripts(), []);
        assert.strictEqual(App.instanceId, instanceId);
        assert.isNull(MountGate.pendingMount);

        sinon.assert.calledOnce(fetchPageStub);

        assert.deepStrictEqual(
          fetchPageStub.firstCall.args[0],
          Type.tuple([pageModule, Type.map()]),
        );
      });

      // A command's reply that was in flight can say the identity changed while the chunks load.
      it("is passed over, and the entry's page asked for, when the identity changes while its chunks load", async () => {
        seedSnapshot("history-chunks-5");

        await Hologram.handlePopstateEvent({state: "history-chunks-5"});
        await flushPromises();

        IdentityTracker.observe("2.tag-2");
        announce("SNAPSHOT");
        await flushPromises();

        assert.strictEqual(App.instanceId, instanceId);
        sinon.assert.calledOnce(fetchPageStub);
      });

      it("is restored at once when the tab has its chunks", async () => {
        ScriptRegistry.statuses.set("SNAPSHOT", "loaded");
        seedSnapshot("history-chunks-2");

        await Hologram.handlePopstateEvent({state: "history-chunks-2"});
        await flushPromises();

        assert.deepStrictEqual(snapshotChunkScripts(), []);
        assert.strictEqual(App.instanceId, "restored-instance");
        assert.isNotNull(MountGate.pendingMount);
        sinon.assert.notCalled(fetchPageStub);
      });

      it("is restored once its chunks have loaded", async () => {
        seedSnapshot("history-chunks-3");

        await Hologram.handlePopstateEvent({state: "history-chunks-3"});
        await flushPromises();

        assert.strictEqual(snapshotChunkScripts().length, 1);
        assert.strictEqual(App.instanceId, instanceId);
        assert.isNull(MountGate.pendingMount);

        announce("SNAPSHOT");
        await flushPromises();

        assert.strictEqual(App.instanceId, "restored-instance");

        assert.deepStrictEqual(Array.from(MountGate.requiredDigests), [
          "restored-1",
        ]);

        assert.isNotNull(MountGate.pendingMount);
        sinon.assert.notCalled(fetchPageStub);
      });

      // The mount counts the restored page as the one the registry answers for from its start,
      // but the left page's markup, with its bindings, stays on screen until the mount's first
      // render replaces it a frame later. A click on it before that frame must carry the left
      // page's epoch, so that what it dispatches is dropped rather than run against the restored
      // page. The render itself runs with the restored page's epoch, since the inline scripts its
      // patch inserts are the restored page's.
      it("keeps what is on screen on the left page's epoch until the frame of the mount's first render", async () => {
        // A page module of its own, and a history id no other test files a snapshot under (the
        // handler caches the snapshots it reads): the mount registers the module, and the
        // neighbouring tests rely on theirs not being registered.
        const mountedModule = Type.atom(
          "Elixir.Hologram.Test.Fixtures.MountedFromSnapshot",
        );

        const assetPathEntries = AssetPathRegistry.entries;
        let domEpochDuringRender = null;

        const renderStub = sinon
          .stub(Hologram, "render")
          .callsFake(() => (domEpochDuringRender = Hologram.domEpoch));

        const scrollToStub = sinon.stub(window, "scrollTo");
        const sseStartStub = sinon.stub(Sse, "start");

        let frame = null;
        window.requestAnimationFrame = (callback) => (frame = callback);
        globalThis.Hologram.assetManifest = {};

        try {
          ScriptRegistry.statuses.set("SNAPSHOT", "loaded");
          seedSnapshot("history-mounted-from-snapshot", mountedModule);

          await Hologram.handlePopstateEvent({
            state: "history-mounted-from-snapshot",
          });

          await flushPromises();

          // What the runtime does once a script announces itself (#defineLoadedScripts).
          announce("restored-1");
          MountGate.settle();

          assert.isNotNull(frame);
          assert.equal(Hologram.registryEpoch, 1);
          assert.equal(Hologram.domEpoch, 0);

          // Whatever a navigation left behind, the mount's render is the last thing that reads it.
          Hologram.isPageShown = true;

          frame();

          assert.equal(domEpochDuringRender, 1);
          assert.equal(Hologram.domEpoch, 1);
          assert.isFalse(Hologram.isMounting);
          assert.isFalse(Hologram.isPageShown);
        } finally {
          delete window.requestAnimationFrame;
          delete globalThis.Hologram.assetManifest;
          AssetPathRegistry.entries = assetPathEntries;
          LiveReload.pageBundleDigests.delete(mountedModule.value);
          Hologram.isMounting = false;
          Hologram.isPageShown = false;
          renderStub.restore();
          scrollToStub.restore();
          sseStartStub.restore();
        }
      });

      // The restored page's own position is applied in the frame of its first render. A save
      // before then, like the one on unload, is of the restored page, and the document's position
      // is still the left page's.
      it("saves the position the restored page is to be scrolled to, before its first render", async () => {
        const mountedModule = Type.atom(
          "Elixir.Hologram.Test.Fixtures.ScrolledFromSnapshot",
        );

        const assetPathEntries = AssetPathRegistry.entries;
        const renderStub = sinon.stub(Hologram, "render");
        const scrollToStub = sinon.stub(window, "scrollTo");
        const sseStartStub = sinon.stub(Sse, "start");

        let frame = null;
        window.requestAnimationFrame = (callback) => (frame = callback);
        globalThis.Hologram.assetManifest = {};

        try {
          ScriptRegistry.statuses.set("SNAPSHOT", "loaded");
          seedSnapshot(
            "history-scrolled-from-snapshot",
            mountedModule,
            [0, 640],
          );

          await Hologram.handlePopstateEvent({
            state: "history-scrolled-from-snapshot",
          });

          await flushPromises();

          announce("restored-1");
          MountGate.settle();

          assert.isNotNull(frame);

          // The seeded record goes, so the record read below is the one the unload writes.
          const snapshotKey = snapshotKeyOf("history-scrolled-from-snapshot");

          sessionStorage.removeItem(snapshotKey);

          Hologram.handleBeforeunloadEvent();

          const savedSnapshot = Deserializer.deserialize(
            sessionStorage.getItem(snapshotKey),
          );

          assert.deepStrictEqual(savedSnapshot.scrollPosition, [0, 640]);

          frame();
        } finally {
          delete window.requestAnimationFrame;
          delete globalThis.Hologram.assetManifest;
          AssetPathRegistry.entries = assetPathEntries;
          LiveReload.pageBundleDigests.delete(mountedModule.value);
          Hologram.isMounting = false;
          Hologram.isPageShown = false;
          renderStub.restore();
          scrollToStub.restore();
          sseStartStub.restore();
        }
      });
    });

    // Back or Forward in a tab whose document came from another release than the snapshot, after a
    // deploy: the snapshot's state is shaped by the code it was taken with.
    describe("snapshot taken with other code", () => {
      const manifest = {
        "hologram/data-model.js": "/hologram/data-model-MODEL1.js",
        "hologram/runtime.js": "/hologram/runtime-RUNTIME1.js",
      };

      const flushPromises = () =>
        new Promise((resolve) => setTimeout(resolve, 0));

      const announce = (digest) => {
        globalThis.Hologram.pendingScripts = [
          {define: () => null, digest: digest},
        ];

        ScriptRegistry.defineLoaded({});
      };

      const snapshotChunkScripts = () =>
        Array.from(
          document.head.querySelectorAll(
            'script[src="/hologram/chunk-OTHER-CODE.js"]',
          ),
        );

      const pageBundleScripts = () =>
        Array.from(
          document.head.querySelectorAll('script[src*="OtherCodePage"]'),
        );

      // Stamped with the code the document runs and the bundle the server serves the page under,
      // but for the given fields.
      const seedSnapshot = (historyId, pageModule, fields = {}) => {
        sessionStorage.setItem(
          snapshotKeyOf(historyId),
          Serializer.serialize(
            {
              chunkDigests: ["OTHER-CODE"],
              chunksDigest: "CHUNKS1",
              componentRegistryEntries: Type.map(),
              dataModelBundleDigest: "MODEL1",
              identityPeriod: IdentityTracker.period,
              instanceId: "restored-instance",
              pageDigest: "page-1",
              pageModule: pageModule,
              pageParams: Type.map(),
              runtimeDigest: "RUNTIME1",
              scrollPosition: [0, 0],
              subscriptionReceipts: [],
              url: ownUrl(),
              ...fields,
            },
            "client",
          ),
        );
      };

      // A page module the tab holds the code of, under bundle page-1: restored and mounted once.
      // Registration lasts, so each test registers a module of its own.
      const registerPage = async (pageModule) => {
        seedSnapshot(`history-register-${pageModule.value}`, pageModule);

        await Hologram.handlePopstateEvent({
          state: `history-register-${pageModule.value}`,
        });

        await flushPromises();

        announce("OTHER-CODE");
        await flushPromises();
        announce("page-1");
        MountGate.settle();
        frame();

        frame = null;
        App.instanceId = instanceId;
        Hologram.isMounting = false;
        Hologram.isPageShown = false;
        fetchPageDigestStub.resetHistory();
        fetchPageStub.resetHistory();
        ScriptRegistry.statuses.delete("OTHER-CODE");

        document.head
          .querySelectorAll("script[src^='/hologram/']")
          .forEach((script) => script.remove());
      };

      let assetPathEntries,
        consoleErrorStub,
        fetchPageDigestStub,
        fetchPageStub,
        frame,
        instanceId,
        originalAssetManifest,
        originalChunksDigest,
        registeredModules,
        renderStub,
        scrollToStub,
        servedDigest,
        sseStartStub;

      beforeEach(() => {
        assetPathEntries = AssetPathRegistry.entries;
        instanceId = App.instanceId;
        originalAssetManifest = globalThis.Hologram.assetManifest;
        originalChunksDigest = globalThis.Hologram.chunksDigest;
        registeredModules = [];
        servedDigest = "page-1";

        globalThis.Hologram.assetManifest = manifest;
        globalThis.Hologram.chunksDigest = "CHUNKS1";

        consoleErrorStub = sinon.stub(console, "error");
        fetchPageStub = sinon.stub(Client, "fetchPage");

        fetchPageDigestStub = sinon
          .stub(Client, "fetchPageDigest")
          .callsFake((_pageModule, onSuccess) => {
            if (onSuccess) {
              onSuccess(servedDigest);
            }

            return Promise.resolve(servedDigest);
          });

        renderStub = sinon.stub(Hologram, "render");
        scrollToStub = sinon.stub(window, "scrollTo");
        sseStartStub = sinon.stub(Sse, "start");

        frame = null;
        window.requestAnimationFrame = (callback) => (frame = callback);
      });

      afterEach(() => {
        delete window.requestAnimationFrame;
        sseStartStub.restore();
        scrollToStub.restore();
        renderStub.restore();
        fetchPageDigestStub.restore();
        fetchPageStub.restore();
        consoleErrorStub.restore();

        document.head
          .querySelectorAll("script[src^='/hologram/']")
          .forEach((script) => script.remove());

        ScriptRegistry.statuses.clear();
        MountGate.require([]);
        MountGate.cancel();

        for (const pageModule of registeredModules) {
          LiveReload.pageBundleDigests.delete(pageModule.value);
        }

        globalThis.Hologram.assetManifest = originalAssetManifest;
        globalThis.Hologram.chunksDigest = originalChunksDigest;
        AssetPathRegistry.entries = assetPathEntries;
        sessionStorage.clear();
        ComponentRegistry.clear();
        App.instanceId = instanceId;
        Hologram.isMounting = false;
        Hologram.isPageShown = false;
        Hologram.domEpoch = 0;
        Hologram.registryEpoch = 0;
      });

      const pageModuleOf = (name) => {
        const pageModule = Type.atom(
          `Elixir.Hologram.Test.Fixtures.OtherCodePage${name}`,
        );

        registeredModules.push(pageModule);

        return pageModule;
      };

      const assertEntryPageAskedFor = (pageModule) => {
        assert.strictEqual(App.instanceId, instanceId);
        assert.isNull(MountGate.pendingMount);
        assert.deepStrictEqual(snapshotChunkScripts(), []);

        sinon.assert.calledOnce(fetchPageStub);

        assert.deepStrictEqual(
          fetchPageStub.firstCall.args[0],
          Type.tuple([pageModule, Type.map()]),
        );
      };

      for (const [code, fields] of [
        ["runtime", {runtimeDigest: "RUNTIME0"}],
        ["data model", {dataModelBundleDigest: "MODEL0"}],
        ["chunks digest", {chunksDigest: "CHUNKS0"}],
      ]) {
        it(`is passed over, and the entry's page asked for, when taken with another ${code}`, async () => {
          const pageModule = pageModuleOf(`Other${code.replace(" ", "")}`);

          seedSnapshot(`history-other-${code}`, pageModule, fields);

          await Hologram.handlePopstateEvent({state: `history-other-${code}`});
          await flushPromises();

          assertEntryPageAskedFor(pageModule);
        });
      }

      // Where live reload runs, the server is asked which bundle serves the page, and the
      // snapshot is checked as in every build when no answer comes.
      it("is passed over, and the entry's page asked for, when taken with another runtime and live reload gets no answer from the server", async () => {
        const pageModule = pageModuleOf("OtherRuntimeNoAnswer");
        const originalLiveReload = globalThis.Hologram.config.liveReload;

        fetchPageDigestStub.callsFake(() =>
          Promise.reject(new Error("Request timeout")),
        );

        globalThis.Hologram.config.liveReload = true;

        seedSnapshot("history-other-runtime-no-answer", pageModule, {
          runtimeDigest: "RUNTIME0",
        });

        try {
          await Hologram.handlePopstateEvent({
            state: "history-other-runtime-no-answer",
          });

          await flushPromises();

          assertEntryPageAskedFor(pageModule);
        } finally {
          globalThis.Hologram.config.liveReload = originalLiveReload;
        }
      });

      it("is passed over, and the entry's page asked for, when the tab holds another bundle of a page it has the code of", async () => {
        const pageModule = pageModuleOf("RegisteredOtherBundle");

        await registerPage(pageModule);

        seedSnapshot("history-registered-other-bundle", pageModule, {
          pageDigest: "page-0",
        });

        await Hologram.handlePopstateEvent({
          state: "history-registered-other-bundle",
        });

        await flushPromises();

        assertEntryPageAskedFor(pageModule);
        sinon.assert.notCalled(fetchPageDigestStub);
      });

      it("is restored at once, with no question to the server, when the tab holds the bundle it was taken with", async () => {
        const pageModule = pageModuleOf("RegisteredSameBundle");

        await registerPage(pageModule);

        seedSnapshot("history-registered-same-bundle", pageModule);

        // The handler waits for the snapshot's chunks.
        const restoring = Hologram.handlePopstateEvent({
          state: "history-registered-same-bundle",
        });

        await flushPromises();

        assert.strictEqual(snapshotChunkScripts().length, 1);

        announce("OTHER-CODE");
        await restoring;

        assert.strictEqual(App.instanceId, "restored-instance");

        // Nothing to wait for, so the page mounts right away, with its first render in the frame.
        assert.isNotNull(frame);
        frame();

        sinon.assert.notCalled(fetchPageDigestStub);
        sinon.assert.notCalled(fetchPageStub);
      });

      it("is passed over, and the entry's page asked for, when the server serves the page under another bundle", async () => {
        const pageModule = pageModuleOf("UnregisteredOtherBundle");
        servedDigest = "page-2";

        seedSnapshot("history-unregistered-other-bundle", pageModule);

        await Hologram.handlePopstateEvent({
          state: "history-unregistered-other-bundle",
        });

        await flushPromises();

        assertEntryPageAskedFor(pageModule);
        sinon.assert.calledOnce(fetchPageDigestStub);
        assert.deepStrictEqual(pageBundleScripts(), []);
        assert.isNull(LiveReload.heldPageDigest(pageModule));
      });

      it("is restored when the server serves the page under the bundle it was taken with", async () => {
        const pageModule = pageModuleOf("UnregisteredSameBundle");

        seedSnapshot("history-unregistered-same-bundle", pageModule);

        await Hologram.handlePopstateEvent({
          state: "history-unregistered-same-bundle",
        });

        await flushPromises();

        assert.strictEqual(snapshotChunkScripts().length, 1);
        assert.strictEqual(pageBundleScripts().length, 1);

        announce("OTHER-CODE");
        await flushPromises();

        assert.strictEqual(App.instanceId, "restored-instance");

        assert.deepStrictEqual(Array.from(MountGate.requiredDigests), [
          "page-1",
        ]);

        sinon.assert.notCalled(fetchPageStub);
      });

      // The socket is down, the answer timed out, or the server's lookup failed, the page being one
      // a deploy removed or renamed. The stub fails the way Connection.sendRequest does: the
      // failure callback runs and the promise rejects.
      describe("when the server can't name the page's bundle", () => {
        let reloadStub;

        beforeEach(() => {
          reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");
        });

        afterEach(() => {
          reloadStub.restore();
        });

        const failWith = (beforeFail = () => null) =>
          fetchPageDigestStub.callsFake((_pageModule, _onSuccess, onFail) => {
            beforeFail();
            onFail();

            return Promise.reject(new Error("Request failed"));
          });

        it("loads the entry afresh", async () => {
          const pageModule = pageModuleOf("UnregisteredLookupFailed");

          failWith();
          seedSnapshot("history-lookup-failed", pageModule);

          await Hologram.handlePopstateEvent({state: "history-lookup-failed"});
          await flushPromises();

          const epoch = Hologram.registryEpoch;

          try {
            sinon.assert.calledOnce(reloadStub);
            assert.isTrue(Hologram.deadEpochs.has(epoch));
          } finally {
            Hologram.deadEpochs.delete(epoch);
          }

          assert.strictEqual(App.instanceId, instanceId);
          assert.deepStrictEqual(snapshotChunkScripts(), []);
          assert.deepStrictEqual(pageBundleScripts(), []);
          sinon.assert.notCalled(fetchPageStub);
        });

        it("leaves the tab alone when a later navigation took over meanwhile", async () => {
          const pageModule = pageModuleOf("UnregisteredLookupFailedSuperseded");

          failWith(() => {
            Hologram.registryEpoch += 1;
          });

          seedSnapshot("history-lookup-failed-superseded", pageModule);

          await Hologram.handlePopstateEvent({
            state: "history-lookup-failed-superseded",
          });

          await flushPromises();

          sinon.assert.notCalled(reloadStub);
          sinon.assert.notCalled(fetchPageStub);
          assert.isFalse(Hologram.deadEpochs.has(Hologram.registryEpoch - 1));
          assert.strictEqual(App.instanceId, instanceId);
        });
      });
    });

    // The browser left the document's entry before the runtime listened, and the entry's id isn't
    // known, so the page has no entry to be saved under.
    describe("page whose entry's id isn't known", () => {
      let consoleErrorStub,
        originalHistoryId,
        originalPagePath,
        reloadStub,
        replaceStateStub,
        serializeSpy;

      beforeEach(() => {
        originalHistoryId = Hologram.historyId;
        Hologram.historyId = null;

        originalPagePath = Hologram.pagePath;
        Hologram.pagePath = window.location.pathname;

        consoleErrorStub = sinon.stub(console, "error");
        reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");
        replaceStateStub = sinon.stub(history, "replaceState");
        serializeSpy = sinon.spy(Serializer, "serialize");
      });

      afterEach(() => {
        serializeSpy.restore();
        replaceStateStub.restore();
        reloadStub.restore();
        consoleErrorStub.restore();
        sessionStorage.clear();

        Hologram.historyId = originalHistoryId;
        Hologram.pagePath = originalPagePath;
        Hologram.domEpoch = 0;
        Hologram.registryEpoch = 0;
      });

      it("saves nothing for the page it leaves", async () => {
        // A page is on screen and none is on its way, so only the missing id keeps it from being
        // saved.
        Hologram.isPageOnItsWay = false;

        sinon
          .stub(Hologram, "pageModule")
          .returns(Type.atom("Elixir.Hologram.Test.Fixtures.PageLeft"));

        try {
          await Hologram.handlePopstateEvent({state: "history-other-entry"});
        } finally {
          Hologram.pageModule.restore();
        }

        const snapshotKeys = Object.keys(sessionStorage).filter((key) =>
          key.startsWith("hologram_page_snapshot_"),
        );

        sinon.assert.notCalled(serializeSpy);
        assert.deepStrictEqual(snapshotKeys, []);
        sinon.assert.calledOnce(reloadStub);
      });

      it("reloads an entry with no id under another path", async () => {
        Hologram.pagePath = "/my-document-path";

        await Hologram.handlePopstateEvent({state: null});

        sinon.assert.calledOnce(reloadStub);
      });

      it("leaves an entry with no id under the page's path as it is", async () => {
        await Hologram.handlePopstateEvent({state: null});

        sinon.assert.notCalled(replaceStateStub);
        sinon.assert.notCalled(reloadStub);
        assert.equal(Hologram.registryEpoch, 0);
      });
    });

    // The browser left the document's entry before the runtime started, and the entry's id isn't
    // known, so the page was given a new id, and the entry is listed with it.
    describe("entry the tab left untagged", () => {
      let consoleErrorStub,
        fetchStub,
        originalHistoryId,
        originalPagePath,
        reloadStub,
        replaceStateStub;

      // The tab keeps the copies in memory for the whole run, so each test has entries of its own.
      const seedSnapshot = (historyId) => {
        const pageSnapshot = {
          componentRegistryEntries: Type.map(),
          identityPeriod: IdentityTracker.period,
          instanceId: "untagged-entry-instance",
          pageModule: Type.atom("Elixir.Hologram.Test.Fixtures.Module7"),
          pageParams: Type.map(),
          scrollPosition: [0, 0],
          subscriptionReceipts: [],
          url: ownUrl(),
        };

        sessionStorage.setItem(
          snapshotKeyOf(historyId),
          Serializer.serialize(pageSnapshot, "client"),
        );
      };

      // As a document that started on another entry listed it.
      const listEntry = (
        entryKey,
        pageId,
        address = window.location.pathname,
      ) => {
        sessionStorage.setItem(
          "hologram_untagged_entries",
          JSON.stringify({[entryKey]: {address: address, pageId: pageId}}),
        );

        Hologram.loadUntaggedEntries();
      };

      const storedList = () =>
        sessionStorage.getItem("hologram_untagged_entries");

      const stubCurrentEntry = (key) => {
        globalThis.navigation = {currentEntry: {key: key}};
      };

      beforeEach(() => {
        originalHistoryId = Hologram.historyId;
        originalPagePath = Hologram.pagePath;
        Hologram.pagePath = window.location.pathname;

        consoleErrorStub = sinon.stub(console, "error");
        fetchStub = sinon.stub(Client, "fetchPageDigest");
        reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");
        replaceStateStub = sinon.stub(history, "replaceState");
      });

      afterEach(() => {
        replaceStateStub.restore();
        reloadStub.restore();
        fetchStub.restore();
        consoleErrorStub.restore();
        sessionStorage.clear();
        delete globalThis.navigation;

        Hologram.historyId = originalHistoryId;
        Hologram.pagePath = originalPagePath;
        Hologram.untaggedEntries = new Map();
        Hologram.domEpoch = 0;
        Hologram.registryEpoch = 0;
      });

      // The page on screen is one a link from the listed page went to, which has an id of its own.
      it("tags the entry with the id its page was given when the browser returns to it, and restores the copy under that id", async () => {
        Hologram.historyId = "history-untagged-link-1";
        seedSnapshot("history-untagged-page-1");
        listEntry("key-untagged-1", "history-untagged-page-1");
        stubCurrentEntry("key-untagged-1");

        await Hologram.handlePopstateEvent({state: null});

        sinon.assert.calledOnceWithExactly(
          replaceStateStub,
          "history-untagged-page-1",
          null,
        );

        assert.equal(Hologram.untaggedEntries.size, 0);
        assert.isNull(storedList());
        sinon.assert.calledOnce(fetchStub);
        sinon.assert.notCalled(reloadStub);
      });

      it("leaves the page on screen as it is when it is the entry's", async () => {
        Hologram.historyId = "history-untagged-page-2";
        listEntry("key-untagged-2", "history-untagged-page-2");
        stubCurrentEntry("key-untagged-2");

        await Hologram.handlePopstateEvent({state: null});

        sinon.assert.calledOnceWithExactly(
          replaceStateStub,
          "history-untagged-page-2",
          null,
        );

        assert.equal(Hologram.historyId, "history-untagged-page-2");
        assert.equal(Hologram.untaggedEntries.size, 0);
        assert.isNull(storedList());
        assert.equal(Hologram.registryEpoch, 0);
        sinon.assert.notCalled(fetchStub);
        sinon.assert.notCalled(reloadStub);
      });

      it("tags the entry once the first render settles, when the browser returned to it before", async () => {
        Hologram.bootState = "pending";
        Hologram.historyId = "history-untagged-page-3";
        listEntry("key-untagged-3", "history-untagged-page-3");
        stubCurrentEntry("key-untagged-3");

        const popstate = Hologram.handlePopstateEvent({state: null});

        sinon.assert.notCalled(replaceStateStub);

        Hologram.bootState = "rendered";
        Hologram.bootStateWaiters.forEach((waiter) => waiter("rendered"));
        Hologram.bootStateWaiters = [];

        await popstate;

        sinon.assert.calledOnceWithExactly(
          replaceStateStub,
          "history-untagged-page-3",
          null,
        );

        assert.equal(Hologram.untaggedEntries.size, 0);
      });

      it("keeps the entry listed when the browser goes to another entry", async () => {
        Hologram.historyId = "history-untagged-link-4";
        listEntry("key-untagged-4", "history-untagged-page-4");
        stubCurrentEntry("key-other-entry");

        await Hologram.handlePopstateEvent({state: "history-untagged-other-4"});

        assert.deepStrictEqual(Hologram.untaggedEntries.get("key-untagged-4"), {
          pageId: "history-untagged-page-4",
          address: window.location.pathname,
        });

        assert.isNotNull(storedList());

        sinon.assert.neverCalledWith(
          replaceStateStub,
          "history-untagged-page-4",
        );
      });

      // The browser moved again before the popstate was handled.
      it("keeps the entry listed when the browser is on another entry by the time the popstate is handled", async () => {
        Hologram.historyId = "history-untagged-link-5";
        listEntry("key-untagged-5", "history-untagged-page-5");

        const entryKeys = ["key-untagged-5", "key-other-entry"];

        globalThis.navigation = {
          get currentEntry() {
            return {
              key: entryKeys.length > 1 ? entryKeys.shift() : entryKeys[0],
            };
          },
        };

        Hologram.bootState = "pending";

        const popstate = Hologram.handlePopstateEvent({
          state: "history-untagged-old-5",
        });

        Hologram.bootState = "rendered";
        Hologram.bootStateWaiters.forEach((waiter) => waiter("rendered"));
        Hologram.bootStateWaiters = [];

        await popstate;

        assert.isTrue(Hologram.untaggedEntries.has("key-untagged-5"));
        assert.isNotNull(storedList());

        sinon.assert.neverCalledWith(
          replaceStateStub,
          "history-untagged-page-5",
        );
      });

      // App code pushed another entry while the popstate waited for the first render.
      it("doesn't restore the entry's copy when the browser is on another entry by the time the first render settles", async () => {
        Hologram.historyId = "history-untagged-link-8";
        seedSnapshot("history-untagged-old-8");
        stubCurrentEntry("key-untagged-8");
        Hologram.bootState = "pending";

        const popstate = Hologram.handlePopstateEvent({
          state: "history-untagged-old-8",
        });

        stubCurrentEntry("key-pushed-8");

        Hologram.bootState = "rendered";
        Hologram.bootStateWaiters.forEach((waiter) => waiter("rendered"));
        Hologram.bootStateWaiters = [];

        await popstate;

        assert.equal(Hologram.historyId, "history-untagged-link-8");
        assert.equal(Hologram.registryEpoch, 0);
        sinon.assert.notCalled(fetchStub);
        sinon.assert.notCalled(reloadStub);
      });

      it("doesn't restore the entry's copy when the address changed by the time the first render settles, in a browser without entry keys", async () => {
        const originalUrl = window.location.href;

        Hologram.historyId = "history-untagged-link-9";
        seedSnapshot("history-untagged-old-9");
        Hologram.bootState = "pending";

        try {
          const popstate = Hologram.handlePopstateEvent({
            state: "history-untagged-old-9",
          });

          replaceStateStub.wrappedMethod.call(
            history,
            null,
            "",
            "/untagged-pushed-9",
          );

          Hologram.bootState = "rendered";
          Hologram.bootStateWaiters.forEach((waiter) => waiter("rendered"));
          Hologram.bootStateWaiters = [];

          await popstate;

          assert.equal(Hologram.historyId, "history-untagged-link-9");
          assert.equal(Hologram.registryEpoch, 0);
          sinon.assert.notCalled(fetchStub);
          sinon.assert.notCalled(reloadStub);
        } finally {
          replaceStateStub.wrappedMethod.call(history, null, "", originalUrl);
        }
      });

      // App code replaced the entry while the popstate waited, keeping its key for another page.
      it("drops the entry when its path changed while the popstate waited for the first render", async () => {
        const originalUrl = window.location.href;

        Hologram.bootState = "pending";
        Hologram.historyId = "history-untagged-link-7";
        listEntry("key-untagged-7", "history-untagged-page-7");
        stubCurrentEntry("key-untagged-7");

        try {
          const popstate = Hologram.handlePopstateEvent({
            state: "history-untagged-old-7",
          });

          replaceStateStub.wrappedMethod.call(
            history,
            null,
            "",
            "/untagged-replaced-7",
          );

          Hologram.bootState = "rendered";
          Hologram.bootStateWaiters.forEach((waiter) => waiter("rendered"));
          Hologram.bootStateWaiters = [];

          await popstate;

          assert.equal(Hologram.untaggedEntries.size, 0);
          assert.isNull(storedList());

          sinon.assert.neverCalledWith(
            replaceStateStub,
            "history-untagged-page-7",
          );

          sinon.assert.calledOnce(reloadStub);
        } finally {
          replaceStateStub.wrappedMethod.call(history, null, "", originalUrl);
        }
      });

      // App code gave the entry a state of its own while the popstate waited, keeping its key and path.
      it("drops the entry without tagging it when its state changed while the popstate waited for the first render", async () => {
        const originalState = history.state;

        Hologram.bootState = "pending";
        Hologram.historyId = "history-untagged-link-10";
        listEntry("key-untagged-10", "history-untagged-page-10");
        stubCurrentEntry("key-untagged-10");

        try {
          const popstate = Hologram.handlePopstateEvent({
            state: originalState,
          });

          replaceStateStub.wrappedMethod.call(history, "app-state-10", "");

          Hologram.bootState = "rendered";
          Hologram.bootStateWaiters.forEach((waiter) => waiter("rendered"));
          Hologram.bootStateWaiters = [];

          await popstate;

          assert.equal(history.state, "app-state-10");
          assert.equal(Hologram.untaggedEntries.size, 0);
          assert.isNull(storedList());

          sinon.assert.neverCalledWith(
            replaceStateStub,
            "history-untagged-page-10",
          );
        } finally {
          replaceStateStub.wrappedMethod.call(history, originalState, "");
        }
      });

      // A navigation that replaced the entry, as location.replace does, kept its key for another
      // page, which the entry now shows.
      it("drops the entry when its path is no longer the one it was listed with", async () => {
        Hologram.historyId = "history-untagged-replaced-6";
        listEntry("key-untagged-6", "history-untagged-page-6", "/other-path");
        stubCurrentEntry("key-untagged-6");

        await Hologram.handlePopstateEvent({
          state: "history-untagged-replaced-6",
        });

        assert.equal(Hologram.untaggedEntries.size, 0);
        assert.isNull(storedList());

        sinon.assert.neverCalledWith(
          replaceStateStub,
          "history-untagged-page-6",
        );
      });

      // The page was hidden, and the browser kept it in its back/forward cache while other
      // documents of the tab changed the list.
      describe("list changed while the page was hidden", () => {
        afterEach(() => {
          Hologram.untaggedEntriesMayBeStale = false;
        });

        const otherRow = {
          pageId: "history-untagged-other-page",
          address: "/other-path",
        };

        it("keeps an entry another document listed", async () => {
          Hologram.historyId = "history-untagged-page-7";
          listEntry("key-untagged-7", "history-untagged-page-7");
          Hologram.untaggedEntriesMayBeStale = true;

          sessionStorage.setItem(
            "hologram_untagged_entries",
            JSON.stringify({
              "key-other-document-7": otherRow,
              "key-untagged-7": {
                pageId: "history-untagged-page-7",
                address: window.location.pathname,
              },
            }),
          );

          stubCurrentEntry("key-untagged-7");

          await Hologram.handlePopstateEvent({state: null});

          sinon.assert.calledOnceWithExactly(
            replaceStateStub,
            "history-untagged-page-7",
            null,
          );

          assert.deepStrictEqual(
            Hologram.untaggedEntries,
            new Map([["key-other-document-7", otherRow]]),
          );

          assert.deepStrictEqual(JSON.parse(storedList()), {
            "key-other-document-7": otherRow,
          });

          assert.isFalse(Hologram.untaggedEntriesMayBeStale);
        });

        // A later document loaded for the entry tagged it and dropped it from the list.
        it("leaves an entry another document dropped", async () => {
          Hologram.historyId = "history-untagged-link-8";
          listEntry("key-untagged-8", "history-untagged-page-8");
          Hologram.untaggedEntriesMayBeStale = true;
          sessionStorage.removeItem("hologram_untagged_entries");
          stubCurrentEntry("key-untagged-8");

          await Hologram.handlePopstateEvent({
            state: "history-untagged-page-8",
          });

          sinon.assert.neverCalledWith(
            replaceStateStub,
            "history-untagged-page-8",
          );

          assert.equal(Hologram.untaggedEntries.size, 0);
        });

        it("keeps the list in memory when the read fails", async () => {
          Hologram.historyId = "history-untagged-link-9";
          seedSnapshot("history-untagged-page-9");
          listEntry("key-untagged-9", "history-untagged-page-9");
          Hologram.untaggedEntriesMayBeStale = true;
          stubCurrentEntry("key-untagged-9");

          const getItemStub = sinon
            .stub(Object.getPrototypeOf(sessionStorage), "getItem")
            .callThrough();

          getItemStub
            .withArgs("hologram_untagged_entries")
            .throws(new Error("denied"));

          try {
            await Hologram.handlePopstateEvent({state: null});
          } finally {
            getItemStub.restore();
          }

          sinon.assert.calledOnceWithExactly(
            replaceStateStub,
            "history-untagged-page-9",
            null,
          );

          assert.equal(Hologram.untaggedEntries.size, 0);
        });

        // The storage lacks the drop of the entry, which a read would undo.
        it("keeps the list in memory when its last write failed", async () => {
          Hologram.historyId = "history-untagged-page-10";
          listEntry("key-untagged-10", "history-untagged-page-10");
          stubCurrentEntry("key-untagged-10");

          const removeItemStub = sinon
            .stub(Object.getPrototypeOf(sessionStorage), "removeItem")
            .throws(new Error("denied"));

          try {
            await Hologram.handlePopstateEvent({state: null});
          } finally {
            removeItemStub.restore();
          }

          Hologram.untaggedEntriesMayBeStale = true;

          await Hologram.handlePopstateEvent({
            state: "history-untagged-page-10",
          });

          sinon.assert.calledOnceWithExactly(
            replaceStateStub,
            "history-untagged-page-10",
            null,
          );

          assert.equal(Hologram.untaggedEntries.size, 0);
          assert.isNotNull(storedList());
        });
      });
    });

    // A Back or Forward that came before the runtime started, found by the address the document was
    // loaded from (see takeOverPopstates).
    describe("press found by address", () => {
      let consoleErrorStub, reloadStub, replaceLocationStub;

      beforeEach(() => {
        consoleErrorStub = sinon.stub(console, "error");
        reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");

        replaceLocationStub = sinon.stub(Hologram, "replaceBrowserLocation");
      });

      afterEach(() => {
        replaceLocationStub.restore();
        reloadStub.restore();
        consoleErrorStub.restore();
        sessionStorage.removeItem("hologram_reload_note");
        Hologram.domEpoch = 0;
        Hologram.registryEpoch = 0;
      });

      // Without the note the reload would be checked again, and a script's push taken for a press
      // would load the page over and over. A replace isn't checked, but doesn't load an entry whose
      // URL has a fragment.
      it("reloads an entry with nothing saved, with a note that the reload is no move", async () => {
        await Hologram.handlePopstateEvent({
          isFoundByAddress: true,
          state: "history-found-by-address",
        });

        sinon.assert.calledOnce(reloadStub);
        sinon.assert.notCalled(replaceLocationStub);

        assert.equal(
          sessionStorage.getItem("hologram_reload_note"),
          window.location.href,
        );
      });

      it("reloads an entry with nothing saved with no note when the press wasn't found by address", async () => {
        await Hologram.handlePopstateEvent({
          isFoundByAddress: false,
          state: "history-found-by-key",
        });

        sinon.assert.calledOnce(reloadStub);
        sinon.assert.notCalled(replaceLocationStub);
        assert.isNull(sessionStorage.getItem("hologram_reload_note"));
      });

      it("loads an entry with nothing saved through a replace when the note can't be stored", async () => {
        const setItemStub = sinon
          .stub(Object.getPrototypeOf(sessionStorage), "setItem")
          .throws(new DOMException("Access denied", "SecurityError"));

        try {
          await Hologram.handlePopstateEvent({
            isFoundByAddress: true,
            state: "history-found-by-address",
          });
        } finally {
          setItemStub.restore();
        }

        sinon.assert.calledOnceWithExactly(
          replaceLocationStub,
          window.location.href,
        );

        sinon.assert.notCalled(reloadStub);
      });
    });

    // The browser fires popstate for a jump to a #fragment too, with an entry it made for it and
    // gave no id.
    describe("entry the browser made for a #fragment", () => {
      let consoleErrorStub,
        originalHistoryId,
        originalPagePath,
        replaceStateStub,
        serializeSpy;

      beforeEach(() => {
        originalHistoryId = Hologram.historyId;
        Hologram.historyId = "history-fragment-page";

        // The browser's entry for a #fragment keeps the page's path.
        originalPagePath = Hologram.pagePath;
        Hologram.pagePath = window.location.pathname;

        consoleErrorStub = sinon.stub(console, "error");
        replaceStateStub = sinon.stub(history, "replaceState");

        // No navigation's page is on its way, so leaving the page saves it.
        Hologram.isPageOnItsWay = false;

        // A page that is left is saved first, so a save means the handler left the page.
        serializeSpy = sinon.spy(Serializer, "serialize");
      });

      afterEach(() => {
        serializeSpy.restore();
        replaceStateStub.restore();
        consoleErrorStub.restore();

        Hologram.historyId = originalHistoryId;
        Hologram.pagePath = originalPagePath;
        Hologram.domEpoch = 0;
        Hologram.isMounting = false;
        Hologram.registryEpoch = 0;
      });

      it("takes the id of the page on screen, and the page stays as it is", async () => {
        await Hologram.handlePopstateEvent({state: null});

        sinon.assert.calledOnceWithExactly(
          replaceStateStub,
          "history-fragment-page",
          null,
        );

        sinon.assert.notCalled(serializeSpy);
        assert.equal(Hologram.registryEpoch, 0);
      });

      it("leaves the page as it is on Back or Forward between #fragments of the page on screen", async () => {
        await Hologram.handlePopstateEvent({state: "history-fragment-page"});

        sinon.assert.notCalled(replaceStateStub);
        sinon.assert.notCalled(serializeSpy);
        assert.equal(Hologram.registryEpoch, 0);
      });

      // The page on screen is then giving way to another, whose id the history id does not hold
      // yet: going back to it is a navigation of its own.
      it("is not left alone while a navigation is under way", async () => {
        const fetchPageStub = sinon.stub(Client, "fetchPage");

        // A restore that has been decided on and is not mounted yet.
        Hologram.registryEpoch = 1;

        try {
          await Hologram.handlePopstateEvent({state: "history-fragment-page"});

          sinon.assert.calledOnce(serializeSpy);
          sinon.assert.calledOnce(fetchPageStub);
          assert.isAbove(Hologram.registryEpoch, 1);
        } finally {
          fetchPageStub.restore();
          sessionStorage.clear();
        }
      });

      // The page on screen is giving way to another, so an entry with no id cannot be one the
      // browser made for it.
      it("reloads an entry with no id while a navigation is under way", async () => {
        const reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");

        // A restore that has been decided on and is not mounted yet.
        Hologram.registryEpoch = 1;

        try {
          await Hologram.handlePopstateEvent({state: null});

          sinon.assert.notCalled(replaceStateStub);
          sinon.assert.calledOnce(reloadStub);
        } finally {
          reloadStub.restore();
          sessionStorage.clear();
        }
      });

      it("is not left alone while the page is mounting", async () => {
        const fetchPageStub = sinon.stub(Client, "fetchPage");
        Hologram.isMounting = true;

        try {
          await Hologram.handlePopstateEvent({state: "history-fragment-page"});

          sinon.assert.calledOnce(serializeSpy);
        } finally {
          fetchPageStub.restore();
          sessionStorage.clear();
        }
      });

      // Until a popstate's handler advances the epoch, the browser is on the entry it went to while
      // the history id still names the page being left. Forward back to that page in this window
      // must not be taken for a move between its #fragments.
      it("is not left alone while another popstate is deciding what to show", async () => {
        const fetchPageStub = sinon.stub(Client, "fetchPage");
        const reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");

        try {
          const first = Hologram.handlePopstateEvent({state: "history-other"});

          const second = Hologram.handlePopstateEvent({
            state: "history-fragment-page",
          });

          await Promise.all([first, second]);

          sinon.assert.calledTwice(serializeSpy);
        } finally {
          reloadStub.restore();
          fetchPageStub.restore();
          sessionStorage.clear();
        }
      });
    });

    // Every entry the tab has left after its page mounted has a snapshot, so one with none is an
    // entry whose snapshot could not be read back, or one left before its page mounted, and the
    // state the document was loaded with is no stand-in for it.
    it("reloads an entry that has no snapshot", async () => {
      const consoleErrorStub = sinon.stub(console, "error");
      const fetchPageStub = sinon.stub(Client, "fetchPage");
      const reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");

      try {
        await Hologram.handlePopstateEvent({state: "history-without-snapshot"});

        sinon.assert.calledOnce(reloadStub);
        sinon.assert.notCalled(fetchPageStub);
      } finally {
        reloadStub.restore();
        fetchPageStub.restore();
        consoleErrorStub.restore();
        sessionStorage.clear();
        Hologram.domEpoch = 0;
        Hologram.registryEpoch = 0;
      }
    });

    // One corrupt stored snapshot would otherwise break Back for its entry for good.
    it("reloads an entry whose stored snapshot can't be read back", async () => {
      const consoleErrorStub = sinon.stub(console, "error");
      const fetchPageStub = sinon.stub(Client, "fetchPage");
      const reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");

      sessionStorage.setItem(
        snapshotKeyOf("history-corrupt-snapshot"),
        "not a serialized snapshot",
      );

      try {
        await Hologram.handlePopstateEvent({
          state: "history-corrupt-snapshot",
        });

        sinon.assert.calledOnce(reloadStub);
        sinon.assert.notCalled(fetchPageStub);

        sinon.assert.calledWith(
          consoleErrorStub,
          "Failed to restore page snapshot from session storage:",
        );
      } finally {
        reloadStub.restore();
        fetchPageStub.restore();
        consoleErrorStub.restore();
        sessionStorage.clear();
        Hologram.domEpoch = 0;
        Hologram.registryEpoch = 0;
      }
    });

    // An entry's id alone does not name its page: the same id can stand under several URLs.
    describe("URL a snapshot is kept under", () => {
      const leftPageModule = Type.atom(
        "Elixir.Hologram.Test.Fixtures.PageLeftUnderUrl",
      );

      const restoredPageModule = Type.atom(
        "Elixir.Hologram.Test.Fixtures.RestoredUnderUrl",
      );

      // Where the browser is, with no popstate fired.
      const moveTo = (url, state = null) =>
        history.replaceState(state, null, url);

      const seedSnapshot = (key, url) =>
        sessionStorage.setItem(
          key,
          Serializer.serialize(
            {
              chunkDigests: [],
              componentRegistryEntries: Type.map(),
              identityPeriod: IdentityTracker.period,
              instanceId: "restored-instance",
              pageDigest: "restored-under-url-1",
              pageModule: restoredPageModule,
              pageParams: Type.map(),
              scrollPosition: [0, 0],
              subscriptionReceipts: [],
              url,
            },
            "client",
          ),
        );

      // The snapshot saved under the given entry and URL. jsdom has no OPFS, so saves go to session
      // storage.
      const savedSnapshot = (historyId, url) => {
        const serialized = sessionStorage.getItem(
          Hologram.pageSnapshotKey(historyId, url),
        );

        return serialized === null
          ? null
          : Deserializer.deserialize(serialized);
      };

      const savedCount = () =>
        Object.keys(sessionStorage).filter((key) =>
          key.startsWith("hologram_page_snapshot_"),
        ).length;

      let consoleErrorStub,
        fetchPageDigestStub,
        instanceId,
        originalHistoryId,
        originalPagePath,
        originalState,
        originalUrl,
        pageModuleStub,
        reloadStub;

      beforeEach(() => {
        instanceId = App.instanceId;
        originalHistoryId = Hologram.historyId;
        originalPagePath = Hologram.pagePath;
        originalState = history.state;
        originalUrl = window.location.href;

        consoleErrorStub = sinon.stub(console, "error");
        reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");

        fetchPageDigestStub = sinon
          .stub(Client, "fetchPageDigest")
          .callsFake((_pageModule, onSuccess) => {
            onSuccess("restored-under-url-1");
            return Promise.resolve("restored-under-url-1");
          });

        // A page is on screen and no navigation's page is on its way, so leaving it saves it.
        pageModuleStub = sinon
          .stub(Hologram, "pageModule")
          .returns(leftPageModule);

        Hologram.isPageOnItsWay = false;

        sessionStorage.clear();

        moveTo("/left?tab=1");
        Hologram.pagePath = "/left";
        Hologram.pageUrl = "/left?tab=1";
      });

      afterEach(() => {
        pageModuleStub.restore();
        fetchPageDigestStub.restore();
        reloadStub.restore();
        consoleErrorStub.restore();

        document.head
          .querySelectorAll("script[src^='/hologram/']")
          .forEach((script) => script.remove());

        ScriptRegistry.statuses.clear();
        MountGate.require([]);
        MountGate.cancel();
        LiveReload.pageBundleDigests.delete(restoredPageModule.value);

        sessionStorage.clear();
        ComponentRegistry.clear();
        history.replaceState(originalState, null, originalUrl);

        App.instanceId = instanceId;
        Hologram.domEpoch = 0;
        Hologram.historyId = originalHistoryId;
        Hologram.pagePath = originalPagePath;
        Hologram.registryEpoch = 0;
      });

      it("is the address bar's, and is kept in the snapshot", () => {
        Hologram.historyId = "history-url-1";

        Hologram.handleBeforeunloadEvent();

        assert.equal(
          savedSnapshot("history-url-1", "/left?tab=1").url,
          "/left?tab=1",
        );
      });

      it("is the address bar's when app code changed it with no popstate", () => {
        Hologram.historyId = "history-url-2";
        moveTo("/left?filter=x");

        Hologram.handleBeforeunloadEvent();

        assert.equal(
          savedSnapshot("history-url-2", "/left?filter=x").url,
          "/left?filter=x",
        );

        assert.equal(Hologram.pageUrl, "/left?filter=x");
      });

      it("is the page's when the browser has gone back or forward to another page's entry", async () => {
        Hologram.historyId = "history-url-3";
        moveTo("/destination", "history-url-elsewhere-3");

        await Hologram.handlePopstateEvent({state: "history-url-elsewhere-3"});

        assert.equal(
          savedSnapshot("history-url-3", "/left?tab=1").url,
          "/left?tab=1",
        );

        assert.equal(savedCount(), 1);
      });

      it("has no popstate to come once the popstate has come", async () => {
        Hologram.historyId = "history-url-16";
        Hologram.isPopstateComing = true;
        moveTo("/destination", "history-url-elsewhere-16");

        await Hologram.handlePopstateEvent({state: "history-url-elsewhere-16"});

        assert.isFalse(Hologram.isPageAtLocation);
        assert.isFalse(Hologram.isPopstateComing);
      });

      // The document a popstate reloads is left on the entry's URL.
      it("is the page's on a beforeunload after the browser went to another page's entry", async () => {
        Hologram.historyId = "history-url-4";
        moveTo("/destination", "history-url-elsewhere-4");

        await Hologram.handlePopstateEvent({state: "history-url-elsewhere-4"});

        sessionStorage.clear();
        Hologram.handleBeforeunloadEvent();

        assert.equal(
          savedSnapshot("history-url-4", "/left?tab=1").url,
          "/left?tab=1",
        );

        assert.equal(savedCount(), 1);
      });

      it("is the page's on a beforeunload of a tab the server stopped serving, after the browser went to another page's entry", async () => {
        const originalDataLayer = Hologram.dataLayer;

        Hologram.dataLayer = {
          pageAnswers: () => [],
          pageCounts: () => [],
          saved: sinon.stub().resolves(null),
          stopped: () => true,
        };

        Hologram.historyId = "history-url-5";
        moveTo("/destination", "history-url-elsewhere-5");

        try {
          await Hologram.handlePopstateEvent({
            state: "history-url-elsewhere-5",
          });

          Hologram.handleBeforeunloadEvent();
        } finally {
          Hologram.dataLayer = originalDataLayer;
        }

        assert.equal(
          savedSnapshot("history-url-5", "/left?tab=1").url,
          "/left?tab=1",
        );

        assert.equal(savedCount(), 1);
      });

      it("is the entry's once the browser went to an entry with no state the page stays on", async () => {
        Hologram.historyId = "history-url-6";
        moveTo("/left?tab=2");

        await Hologram.handlePopstateEvent({state: null});

        assert.isTrue(Hologram.isPageAtLocation);
        assert.equal(Hologram.pageUrl, "/left?tab=2");

        // The next Back, to another page's entry.
        moveTo("/destination", "history-url-elsewhere-6");
        await Hologram.handlePopstateEvent({state: "history-url-elsewhere-6"});

        assert.equal(
          savedSnapshot("history-url-6", "/left?tab=2").url,
          "/left?tab=2",
        );

        assert.equal(savedCount(), 1);
      });

      it("is the entry's once the browser went to an entry with the page's id", async () => {
        Hologram.historyId = "history-url-7";
        moveTo("/left?tab=2", "history-url-7");

        await Hologram.handlePopstateEvent({state: "history-url-7"});

        assert.isTrue(Hologram.isPageAtLocation);
        assert.equal(Hologram.pageUrl, "/left?tab=2");

        // The next Back, to another page's entry.
        moveTo("/destination", "history-url-elsewhere-7");
        await Hologram.handlePopstateEvent({state: "history-url-elsewhere-7"});

        assert.equal(
          savedSnapshot("history-url-7", "/left?tab=2").url,
          "/left?tab=2",
        );

        assert.equal(savedCount(), 1);
      });

      it("finds the entry's snapshot, and becomes the page's", async () => {
        Hologram.historyId = "history-url-8";

        seedSnapshot(
          Hologram.pageSnapshotKey("history-url-restored-8", "/restored?tab=1"),
          "/restored?tab=1",
        );

        moveTo("/restored?tab=1", "history-url-restored-8");
        await Hologram.handlePopstateEvent({state: "history-url-restored-8"});
        await waitForEventLoop();

        sinon.assert.notCalled(reloadStub);
        assert.equal(App.instanceId, "restored-instance");
        assert.isTrue(Hologram.isPageAtLocation);
        assert.equal(Hologram.pageUrl, "/restored?tab=1");
      });

      it("finds nothing for an entry whose id has a snapshot only under another query string", async () => {
        Hologram.historyId = "history-url-9";

        seedSnapshot(
          Hologram.pageSnapshotKey("history-url-restored-9", "/restored?tab=2"),
          "/restored?tab=2",
        );

        moveTo("/restored?tab=1", "history-url-restored-9");
        await Hologram.handlePopstateEvent({state: "history-url-restored-9"});

        sinon.assert.calledOnce(reloadStub);
        assert.equal(App.instanceId, instanceId);
      });

      // Two URLs can have the same hash.
      it("finds nothing under the entry's key when the snapshot is of another URL", async () => {
        Hologram.historyId = "history-url-10";

        seedSnapshot(
          Hologram.pageSnapshotKey(
            "history-url-restored-10",
            "/restored?tab=1",
          ),
          "/restored?tab=2",
        );

        moveTo("/restored?tab=1", "history-url-restored-10");
        await Hologram.handlePopstateEvent({state: "history-url-restored-10"});

        sinon.assert.calledOnce(reloadStub);
        assert.equal(App.instanceId, instanceId);
      });

      // A filter the page being left debounces, say. It changes the URL of the entry the browser is
      // on.
      it("reloads the entry when app code changes its URL before its snapshot is restored", async () => {
        Hologram.historyId = "history-url-11";

        seedSnapshot(
          Hologram.pageSnapshotKey(
            "history-url-restored-11",
            "/restored?tab=1",
          ),
          "/restored?tab=1",
        );

        moveTo("/restored?tab=1", "history-url-restored-11");

        const restoring = Hologram.handlePopstateEvent({
          state: "history-url-restored-11",
        });

        moveTo("/restored?tab=2", "history-url-restored-11");
        await restoring;
        await waitForEventLoop();

        sinon.assert.calledOnce(reloadStub);
        assert.equal(App.instanceId, instanceId);
        assert.equal(Hologram.pageUrl, "/left?tab=1");
      });

      it("reloads the entry when app code changes its URL before the server is asked for its page", async () => {
        const fetchPageStub = sinon.stub(Client, "fetchPage");
        const originalLiveReload = globalThis.Hologram.config.liveReload;

        // Where live reload runs, the server is asked whether the snapshot is outdated.
        const fitsStub = sinon
          .stub(LiveReload, "snapshotMatches")
          .returns(false);

        fetchPageDigestStub.callsFake(async () => {
          moveTo("/restored?tab=2", "history-url-restored-13");
          return "restored-under-url-2";
        });

        globalThis.Hologram.config.liveReload = true;
        Hologram.historyId = "history-url-13";
        Hologram.virtualDocument = {sel: "html", data: {}, children: []};

        seedSnapshot(
          Hologram.pageSnapshotKey(
            "history-url-restored-13",
            "/restored?tab=1",
          ),
          "/restored?tab=1",
        );

        moveTo("/restored?tab=1", "history-url-restored-13");

        try {
          await Hologram.handlePopstateEvent({
            state: "history-url-restored-13",
          });

          await waitForEventLoop();

          sinon.assert.calledOnce(fitsStub);
          sinon.assert.calledOnce(reloadStub);
          sinon.assert.notCalled(fetchPageStub);
        } finally {
          fitsStub.restore();
          fetchPageStub.restore();
          globalThis.Hologram.config.liveReload = originalLiveReload;
          Hologram.virtualDocument = null;
        }
      });

      // A popstate listener of the app's that runs before Hologram's, or an unload before popstate.
      it("is the page's while the popstate of a Back or Forward is still to come", () => {
        Hologram.historyId = "history-url-12";
        Hologram.isPopstateComing = true;
        moveTo("/destination", "history-url-elsewhere-12");

        Hologram.handleBeforeunloadEvent();

        assert.equal(
          savedSnapshot("history-url-12", "/left?tab=1").url,
          "/left?tab=1",
        );

        assert.equal(savedCount(), 1);
      });

      describe("a navigation that takes over from a popstate", () => {
        const payload = {
          chunks: [],
          identityPeriod: null,
          pageDigest: "taking-over",
          pageModule: Serializer.serialize(
            Type.alias("Hologram.Test.Fixtures.TakingOver"),
            "client",
          ),
          type: "page",
        };

        let frames;

        beforeEach(() => {
          frames = [];
          window.requestAnimationFrame = (callback) => frames.push(callback);
        });

        afterEach(() => {
          delete window.requestAnimationFrame;
        });

        it("saves the page under its own URL", async () => {
          Hologram.historyId = "history-url-13";
          moveTo("/left?tab=2", "history-url-elsewhere-13");

          const deciding = Hologram.handlePopstateEvent({
            state: "history-url-elsewhere-13",
          });

          const setItemSpy = sinon.spy(
            Object.getPrototypeOf(sessionStorage),
            "setItem",
          );

          try {
            await Hologram.loadNewPage("/clicked", payload);
            await deciding;

            // The popstate's save and the navigation's.
            const key = Hologram.pageSnapshotKey(
              "history-url-13",
              "/left?tab=1",
            );

            assert.deepStrictEqual(
              setItemSpy.args.map(([savedKey]) => savedKey),
              [key, key],
            );
          } finally {
            setItemSpy.restore();
          }
        });

        // The entry is made on top of the one the browser went to, whose page never came.
        it("reloads an entry made for a #fragment meanwhile", async () => {
          Hologram.historyId = "history-url-14";
          moveTo("/left?tab=2", "history-url-elsewhere-14");

          const deciding = Hologram.handlePopstateEvent({
            state: "history-url-elsewhere-14",
          });

          await Hologram.loadNewPage("/clicked", payload);
          await deciding;

          sinon.assert.notCalled(reloadStub);

          moveTo("/left?tab=2#section");
          await Hologram.handlePopstateEvent({state: null});

          sinon.assert.calledOnce(reloadStub);
          assert.isNull(history.state);
          assert.equal(Hologram.pageUrl, "/left?tab=1");
        });
      });

      // A filter the page being left debounces, say.
      it("is the address bar's when app code changes it after the page is saved for a navigation", async () => {
        Hologram.historyId = "history-url-15";

        const frames = [];
        window.requestAnimationFrame = (callback) => frames.push(callback);

        // What the frame does after the save is not reached.
        const scrollToStub = sinon
          .stub(window, "scrollTo")
          .throws(new Error("not to be shown"));

        try {
          await Hologram.loadNewPage("/clicked", {
            chunks: [],
            identityPeriod: null,
            pageDigest: "clicked",
            pageModule: Serializer.serialize(
              Type.alias("Hologram.Test.Fixtures.Clicked"),
              "client",
            ),
            type: "page",
          });

          moveTo("/left?filter=x");
          assert.throws(() => frames[0](), "not to be shown");
        } finally {
          scrollToStub.restore();
          delete window.requestAnimationFrame;
        }

        await waitForEventLoop();

        assert.equal(
          savedSnapshot("history-url-15", "/left?filter=x").url,
          "/left?filter=x",
        );
      });
    });

    // The first render matches the page's own render against the page the server sent, so Back or
    // Forward before it waits for it, and then carries on as on a running page, or reloads the
    // entry when the start failed.
    describe("before the first render", () => {
      const pageModule = Type.atom(
        "Elixir.Hologram.Test.Fixtures.RestoredBeforeFirstRender",
      );

      const pageRender = {sel: "html", data: {}, children: []};

      const flushPromises = () =>
        new Promise((resolve) => setTimeout(resolve, 0));

      // Filed under a history id of its own each time, since the handler keeps what it reads.
      const seedSnapshot = (historyId, identityPeriod) => {
        const pageSnapshot = {
          chunkDigests: [],
          componentRegistryEntries: Type.map(),
          identityPeriod: identityPeriod,
          instanceId: "restored-instance",
          pageDigest: "restored-before-first-render-1",
          pageModule: pageModule,
          pageParams: Type.map(),
          scrollPosition: [0, 0],
          subscriptionReceipts: [],
          url: ownUrl(),
        };

        sessionStorage.setItem(
          snapshotKeyOf(historyId),
          Serializer.serialize(pageSnapshot, "client"),
        );
      };

      // The page's first render, with the page's render, the mirror and the patch stubbed.
      const firstRender = () => {
        sinon.stub(Renderer, "renderPage").returns(pageRender);
        sinon.stub(EventListenerRegistry, "reconcile");
        sinon.stub(EventListeners, "recheckScrollEdges");
        sinon.stub(LiveReload, "removePhoenixReloader");
        sinon.stub(Vdom, "patchVirtualDocument").returns(pageRender);

        const mirrorStub = sinon.stub(Vdom, "mirror").returns(pageRender);

        Hologram.render();

        return mirrorStub;
      };

      let fetchPageDigestStub,
        fetchPageStub,
        instanceId,
        originalHistoryId,
        reloadStub;

      beforeEach(() => {
        Hologram.bootState = "pending";
        Hologram.virtualDocument = null;
        instanceId = App.instanceId;
        originalHistoryId = Hologram.historyId;
        sinon.stub(console, "error");
        fetchPageStub = sinon.stub(Client, "fetchPage");
        reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");

        fetchPageDigestStub = sinon
          .stub(Client, "fetchPageDigest")
          .callsFake((_pageModule, onSuccess) => {
            if (onSuccess) {
              onSuccess("restored-before-first-render-1");
            }

            return Promise.resolve("restored-before-first-render-1");
          });
      });

      afterEach(() => {
        sinon.restore();

        document.head
          .querySelectorAll("script[src^='/hologram/']")
          .forEach((script) => script.remove());

        ScriptRegistry.statuses.clear();
        MountGate.require([]);
        MountGate.cancel();
        LiveReload.pageBundleDigests.delete(pageModule.value);
        Hologram.virtualDocument = null;

        sessionStorage.clear();
        ComponentRegistry.clear();
        ElementRefRegistry.clear();
        Renderer.listenerBindings = [];
        Renderer.resetFocusCandidates();
        App.instanceId = instanceId;
        Hologram.historyId = originalHistoryId;
        Hologram.domEpoch = 0;
        Hologram.registryEpoch = 0;
      });

      it("waits for the first render, which mirrors the page's own render, and then restores the entry's snapshot", async () => {
        seedSnapshot("history-before-first-render-1", IdentityTracker.period);
        const navigationCount = Hologram.navigationCount;

        const popstate = Hologram.handlePopstateEvent({
          state: "history-before-first-render-1",
        });

        await flushPromises();

        assert.equal(Hologram.navigationCount, navigationCount);
        sinon.assert.notCalled(fetchPageDigestStub);

        const mirrorStub = firstRender();

        // The first render mirrored the page with the snapshot not restored yet.
        sinon.assert.calledOnce(mirrorStub);
        assert.equal(App.instanceId, instanceId);

        await popstate;
        await flushPromises();

        sinon.assert.calledOnce(fetchPageDigestStub);
        assert.equal(App.instanceId, "restored-instance");
      });

      // Without the wait the entry's page would be put on screen by a patch from no previous
      // render.
      it("asks for the entry's page after the first render when the snapshot can't be restored", async () => {
        const endedPeriod = IdentityTracker.period;
        IdentityTracker.observe("tag-2");
        seedSnapshot("history-before-first-render-2", endedPeriod);

        const popstate = Hologram.handlePopstateEvent({
          state: "history-before-first-render-2",
        });

        await flushPromises();

        sinon.assert.notCalled(fetchPageStub);

        firstRender();

        await popstate;
        await flushPromises();

        sinon.assert.calledOnce(fetchPageStub);

        assert.deepStrictEqual(
          fetchPageStub.firstCall.args[0],
          Type.tuple([pageModule, Type.map()]),
        );
      });

      // The snapshot would be put on screen for an entry app code made another page's.
      it("reads the entry's id as it is after the first render when app code replaced the entry while it waited", async () => {
        seedSnapshot("history-before-first-render-5", IdentityTracker.period);

        const popstate = Hologram.handlePopstateEvent({
          state: "history-before-first-render-5",
        });

        await flushPromises();

        history.replaceState("history-replaced-entry", null);

        try {
          firstRender();

          await popstate;
          await flushPromises();

          sinon.assert.calledOnce(reloadStub);
          sinon.assert.notCalled(fetchPageDigestStub);
          assert.equal(App.instanceId, instanceId);
        } finally {
          history.replaceState(null, null);
        }
      });

      it("reloads the entry at once when the start failed", async () => {
        Hologram.bootState = "failed";
        seedSnapshot("history-before-first-render-3", IdentityTracker.period);
        const navigationCount = Hologram.navigationCount;

        await Hologram.handlePopstateEvent({
          state: "history-before-first-render-3",
        });

        sinon.assert.calledOnce(reloadStub);
        sinon.assert.notCalled(fetchPageDigestStub);
        assert.equal(Hologram.navigationCount, navigationCount);
      });

      // Without the note the reload would be checked again, and a script's push taken for a press
      // would load the page over and over.
      it("reloads the entry with a note that the reload is no move when the start failed and the press was found by address", async () => {
        Hologram.bootState = "failed";

        const replaceLocationStub = sinon.stub(
          Hologram,
          "replaceBrowserLocation",
        );

        try {
          await Hologram.handlePopstateEvent({
            isFoundByAddress: true,
            state: "history-before-first-render-3",
          });

          sinon.assert.calledOnce(reloadStub);
          sinon.assert.notCalled(replaceLocationStub);

          assert.equal(
            sessionStorage.getItem("hologram_reload_note"),
            window.location.href,
          );
        } finally {
          replaceLocationStub.restore();
          sessionStorage.removeItem("hologram_reload_note");
        }
      });

      it("reloads the entry when the first render fails while it waits", async () => {
        seedSnapshot("history-before-first-render-4", IdentityTracker.period);

        const popstate = Hologram.handlePopstateEvent({
          state: "history-before-first-render-4",
        });

        await flushPromises();

        sinon.assert.notCalled(reloadStub);

        sinon.stub(Renderer, "renderPage").throws(new Error("my render error"));

        assert.throws(() => Hologram.render(), "my render error");

        await popstate;

        sinon.assert.calledOnce(reloadStub);
        sinon.assert.notCalled(fetchPageDigestStub);
      });
    });

    // An entry left through a client-side navigation has its snapshot in OPFS. Left again later by
    // a full page load, it gets a newer one in session storage, and the one in OPFS stays.
    describe("snapshots in OPFS", () => {
      let consoleErrorStub,
        fetchPageStub,
        fetchStub,
        instanceId,
        originalHistoryId,
        pageModuleStub,
        reloadStub;

      const pageModule = Type.atom(
        "Elixir.Hologram.Test.Fixtures.RestoredFromStorage",
      );

      const snapshotOf = (
        snapshotInstanceId,
        snapshotPageModule = pageModule,
      ) =>
        Serializer.serialize(
          {
            componentRegistryEntries: Type.map(),
            identityPeriod: IdentityTracker.period,
            instanceId: snapshotInstanceId,
            pageDigest: "restored-1",
            pageModule: snapshotPageModule,
            pageParams: Type.map(),
            scrollPosition: [0, 0],
            subscriptionReceipts: [],
            url: ownUrl(),
          },
          "client",
        );

      // jsdom has no OPFS. A directory held in memory: a read finds the files the test put in it,
      // and a write commits when it closes, or, with commits held, when the test settles it.
      const installOpfs = ({holdCommits = false} = {}) => {
        const opfs = {
          commits: [],
          files: new Map(),
          heldCommits: [],
          writables: [],
        };

        const directory = {
          getFileHandle: async (name, {create = false} = {}) => {
            if (!create && !opfs.files.has(name)) {
              throw new DOMException("File not found", "NotFoundError");
            }

            return {
              createWritable: async () => {
                let content;

                const writable = {
                  close: () => {
                    const commit = () => {
                      opfs.files.set(name, content);
                      opfs.commits.push(writable);
                    };

                    if (!holdCommits) {
                      commit();
                      return Promise.resolve();
                    }

                    return new Promise((resolve, reject) => {
                      opfs.heldCommits.push({
                        fail: () => reject(new Error("OPFS write failed")),
                        name: name,
                        succeed: () => {
                          commit();
                          resolve();
                        },
                        writable: writable,
                      });
                    });
                  },
                  write: async (data) => {
                    content = data;
                  },
                };

                opfs.writables.push(writable);

                return writable;
              },
              getFile: async () => ({text: async () => opfs.files.get(name)}),
            };
          },
        };

        Object.defineProperty(navigator, "storage", {
          configurable: true,
          value: {getDirectory: async () => directory},
        });

        return opfs;
      };

      // Settles the held commits newest first, failing the ones of the given writables, until
      // none is held. A write made only once an earlier one settles is held after it, and settled
      // then.
      const settleCommitsNewestFirst = async (opfs, failing = []) => {
        await waitForEventLoop();

        for (;;) {
          const held = opfs.heldCommits;

          if (held.length === 0) {
            return;
          }

          const newest = held.reduce((latest, commit) =>
            opfs.writables.indexOf(commit.writable) >
            opfs.writables.indexOf(latest.writable)
              ? commit
              : latest,
          );

          opfs.heldCommits.splice(opfs.heldCommits.indexOf(newest), 1);

          if (failing.includes(newest.writable)) {
            newest.fail();
          } else {
            newest.succeed();
          }

          await waitForEventLoop();
        }
      };

      beforeEach(() => {
        instanceId = App.instanceId;
        originalHistoryId = Hologram.historyId;

        consoleErrorStub = sinon.stub(console, "error");
        fetchPageStub = sinon.stub(Client, "fetchPage");
        reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");

        // A page is on screen, so leaving it saves it.
        pageModuleStub = sinon
          .stub(Hologram, "pageModule")
          .returns(Type.atom("Elixir.Hologram.Test.Fixtures.PageLeft"));

        // The tab does not hold the page's code, so the server is asked which bundle serves it.
        fetchStub = sinon
          .stub(Client, "fetchPageDigest")
          .callsFake((_pageModule, onSuccess) => {
            if (onSuccess) {
              onSuccess("restored-1");
            }

            return Promise.resolve("restored-1");
          });
      });

      afterEach(() => {
        delete navigator.storage;

        pageModuleStub.restore();
        reloadStub.restore();
        fetchStub.restore();
        fetchPageStub.restore();
        consoleErrorStub.restore();

        document.head
          .querySelectorAll("script[src^='/hologram/']")
          .forEach((script) => script.remove());

        ScriptRegistry.statuses.clear();
        MountGate.require([]);
        MountGate.cancel();
        LiveReload.pageBundleDigests.delete(pageModule.value);

        sessionStorage.clear();
        ComponentRegistry.clear();
        App.instanceId = instanceId;
        Hologram.historyId = originalHistoryId;
        Hologram.domEpoch = 0;
        Hologram.registryEpoch = 0;
      });

      it("restores the snapshot in session storage over an older one in OPFS", async () => {
        const opfs = installOpfs();
        Hologram.historyId = "history-opfs-left-1";

        opfs.files.set(
          snapshotKeyOf("history-opfs-1"),
          snapshotOf("opfs-instance"),
        );

        sessionStorage.setItem(
          snapshotKeyOf("history-opfs-1"),
          snapshotOf("session-storage-instance"),
        );

        await Hologram.handlePopstateEvent({state: "history-opfs-1"});

        assert.strictEqual(App.instanceId, "session-storage-instance");
      });

      it("restores the snapshot in OPFS when session storage holds none", async () => {
        const opfs = installOpfs();
        Hologram.historyId = "history-opfs-left-2";

        opfs.files.set(
          snapshotKeyOf("history-opfs-2"),
          snapshotOf("opfs-instance"),
        );

        await Hologram.handlePopstateEvent({state: "history-opfs-2"});

        assert.strictEqual(App.instanceId, "opfs-instance");
      });

      // A browser that denies the page storage access throws on any use of session storage.
      it("restores the snapshot in OPFS when session storage can't be read", async () => {
        const opfs = installOpfs();
        Hologram.historyId = "history-opfs-left-12";

        opfs.files.set(
          snapshotKeyOf("history-opfs-12"),
          snapshotOf("opfs-instance"),
        );

        const getItemStub = sinon
          .stub(Object.getPrototypeOf(sessionStorage), "getItem")
          .throws(new DOMException("Access denied", "SecurityError"));

        try {
          await Hologram.handlePopstateEvent({state: "history-opfs-12"});
        } finally {
          getItemStub.restore();
        }

        assert.strictEqual(App.instanceId, "opfs-instance");
      });

      it("reloads an entry whose snapshot in session storage can't be read back, over an older one in OPFS", async () => {
        const opfs = installOpfs();
        Hologram.historyId = "history-opfs-left-3";

        opfs.files.set(
          snapshotKeyOf("history-opfs-3"),
          snapshotOf("opfs-instance"),
        );

        sessionStorage.setItem(
          snapshotKeyOf("history-opfs-3"),
          "not a serialized snapshot",
        );

        await Hologram.handlePopstateEvent({state: "history-opfs-3"});

        sinon.assert.calledOnce(reloadStub);
        sinon.assert.notCalled(fetchPageStub);
        assert.strictEqual(App.instanceId, instanceId);
      });

      // The document can live on past beforeunload, when the unload is cancelled or the link was
      // a download.
      it("keeps the copy a save on beforeunload put in session storage when an earlier write to OPFS commits after it", async () => {
        const opfs = installOpfs({holdCommits: true});
        Hologram.historyId = "history-opfs-left-4";

        const popstate = Hologram.handlePopstateEvent({
          state: "history-opfs-4",
        });

        await waitForEventLoop();

        Hologram.handleBeforeunloadEvent();

        await settleCommitsNewestFirst(opfs);
        await popstate;

        assert.isNotNull(
          sessionStorage.getItem(snapshotKeyOf("history-opfs-left-4")),
        );
      });

      it("keeps the copy a save on beforeunload put in session storage when an earlier write to OPFS fails after it", async () => {
        const opfs = installOpfs({holdCommits: true});
        Hologram.historyId = "history-opfs-left-9";

        const popstate = Hologram.handlePopstateEvent({
          state: "history-opfs-9",
        });

        await waitForEventLoop();

        const earlierWritable = opfs.writables[0];

        App.instanceId = "unload-instance";
        Hologram.handleBeforeunloadEvent();

        await settleCommitsNewestFirst(opfs, [earlierWritable]);
        await popstate;

        const sessionCopy = Deserializer.deserialize(
          sessionStorage.getItem(snapshotKeyOf("history-opfs-left-9")),
        );

        assert.strictEqual(sessionCopy.instanceId, "unload-instance");
      });

      // The copy left in session storage is the older one then.
      it("removes the copy in session storage when a save on beforeunload couldn't write it", async () => {
        const opfs = installOpfs({holdCommits: true});
        Hologram.historyId = "history-opfs-left-10";
        const snapshotKey = snapshotKeyOf("history-opfs-left-10");

        sessionStorage.setItem(snapshotKey, snapshotOf("older-instance"));

        const popstate = Hologram.handlePopstateEvent({
          state: "history-opfs-10",
        });

        await waitForEventLoop();

        const setItemStub = sinon
          .stub(Object.getPrototypeOf(sessionStorage), "setItem")
          .callsFake(function (key, value) {
            if (key === snapshotKey) {
              throw new DOMException("Quota exceeded", "QuotaExceededError");
            }

            return setItemStub.wrappedMethod.call(this, key, value);
          });

        try {
          Hologram.handleBeforeunloadEvent();
        } finally {
          setItemStub.restore();
        }

        await settleCommitsNewestFirst(opfs);
        await popstate;

        assert.isNull(sessionStorage.getItem(snapshotKey));
      });

      // No page has mounted in a document that is still starting.
      it("leaves the stored ETS tables alone until they have been read", async () => {
        const saveEtsStub = sinon.stub(Hologram, "saveEts");
        Hologram.isEtsRestored = false;

        try {
          Hologram.handleBeforeunloadEvent();
          sinon.assert.notCalled(saveEtsStub);

          // The read is held open, so an unload during it would write over the stored tables.
          let failRead;

          Object.defineProperty(navigator, "storage", {
            configurable: true,
            value: {
              getDirectory: () =>
                new Promise((_resolve, reject) => (failRead = reject)),
            },
          });

          const restoring = Hologram.restoreEts();
          await waitForEventLoop();

          Hologram.handleBeforeunloadEvent();
          sinon.assert.notCalled(saveEtsStub);

          failRead(new Error("no OPFS"));
          await restoring;

          Hologram.handleBeforeunloadEvent();
          sinon.assert.calledOnce(saveEtsStub);
        } finally {
          Hologram.isEtsRestored = false;
          saveEtsStub.restore();
        }
      });

      it("saves nothing on beforeunload before a page has mounted", () => {
        installOpfs();
        Hologram.historyId = "history-opfs-11";
        pageModuleStub.returns(null);

        const snapshotKey = snapshotKeyOf("history-opfs-11");
        const storedSnapshot = snapshotOf("stored-instance");

        sessionStorage.setItem(snapshotKey, storedSnapshot);

        Hologram.handleBeforeunloadEvent();

        assert.strictEqual(sessionStorage.getItem(snapshotKey), storedSnapshot);
      });

      // A popstate while the page being left is still being saved saves it again, under the same
      // entry.
      it("leaves no copy in session storage when the earlier of two overlapping writes to OPFS fails", async () => {
        const opfs = installOpfs({holdCommits: true});
        Hologram.historyId = "history-opfs-left-5";

        const firstPopstate = Hologram.handlePopstateEvent({
          state: "history-opfs-5",
        });

        const secondPopstate = Hologram.handlePopstateEvent({
          state: "history-opfs-6",
        });

        await waitForEventLoop();

        const firstWritable = opfs.writables[0];

        await settleCommitsNewestFirst(opfs, [firstWritable]);
        await Promise.all([firstPopstate, secondPopstate]);

        assert.isNull(
          sessionStorage.getItem(snapshotKeyOf("history-opfs-left-5")),
        );
      });

      it("commits the writes to OPFS of one entry in the order its saves were made", async () => {
        const opfs = installOpfs({holdCommits: true});
        Hologram.historyId = "history-opfs-left-7";

        App.instanceId = "first-save";

        const firstPopstate = Hologram.handlePopstateEvent({
          state: "history-opfs-7",
        });

        App.instanceId = "second-save";

        const secondPopstate = Hologram.handlePopstateEvent({
          state: "history-opfs-8",
        });

        await settleCommitsNewestFirst(opfs);
        await Promise.all([firstPopstate, secondPopstate]);

        assert.lengthOf(opfs.commits, 2);
        assert.deepStrictEqual(opfs.commits, opfs.writables);

        const storedSnapshot = opfs.files.get(
          snapshotKeyOf("history-opfs-left-7"),
        );

        assert.equal(
          Deserializer.deserialize(storedSnapshot).instanceId,
          "second-save",
        );
      });

      describe("moved there from session storage", () => {
        const sessionCopyOf = (snapshotKey) => {
          const serialized = sessionStorage.getItem(snapshotKey);

          return serialized && Deserializer.deserialize(serialized).instanceId;
        };

        const fileOf = (opfs, snapshotKey) =>
          Deserializer.deserialize(opfs.files.get(snapshotKey)).instanceId;

        it("are removed from session storage, which keeps its other items", async () => {
          const opfs = installOpfs();
          const snapshotKey1 = snapshotKeyOf("history-move-1");
          const snapshotKey2 = snapshotKeyOf("history-move-2");

          sessionStorage.setItem(snapshotKey1, snapshotOf("instance-1"));
          sessionStorage.setItem(snapshotKey2, snapshotOf("instance-2"));
          sessionStorage.setItem("app_item", "kept");

          await Hologram.moveSessionSnapshots();

          assert.equal(fileOf(opfs, snapshotKey1), "instance-1");
          assert.equal(fileOf(opfs, snapshotKey2), "instance-2");
          assert.deepStrictEqual(Object.keys(sessionStorage), ["app_item"]);
        });

        it("are written one after the other", async () => {
          const opfs = installOpfs({holdCommits: true});

          sessionStorage.setItem(
            snapshotKeyOf("history-move-3"),
            snapshotOf("instance-3"),
          );

          sessionStorage.setItem(
            snapshotKeyOf("history-move-4"),
            snapshotOf("instance-4"),
          );

          const moving = Hologram.moveSessionSnapshots();
          await waitForEventLoop();

          assert.lengthOf(opfs.writables, 1);

          assert.equal(
            sessionCopyOf(snapshotKeyOf("history-move-3")),
            "instance-3",
          );

          await settleCommitsNewestFirst(opfs);
          await moving;

          assert.lengthOf(opfs.writables, 2);
        });

        // A key written before snapshots were kept by URL too, which nothing looks up any more.
        it("don't include the ones under a key with no URL, which are only removed", async () => {
          const opfs = installOpfs();
          const oldKey = "hologram_page_snapshot_history-move-5";

          const otherKey1 = snapshotKeyOf("history-move-18");
          const otherKey2 = snapshotKeyOf("history-move-19");

          sessionStorage.setItem(otherKey1, snapshotOf("instance-18"));
          sessionStorage.setItem(oldKey, snapshotOf("instance-5"));
          sessionStorage.setItem(otherKey2, snapshotOf("instance-19"));

          await Hologram.moveSessionSnapshots();

          assert.isNull(sessionStorage.getItem(oldKey));
          assert.sameMembers(Array.from(opfs.files.keys()), [
            otherKey1,
            otherKey2,
          ]);
        });

        it("don't include one whose key can't name a file, which stays", async () => {
          const opfs = installOpfs();
          const snapshotKey = snapshotKeyOf("app/state");

          const otherKey1 = snapshotKeyOf("history-move-20");
          const otherKey2 = snapshotKeyOf("history-move-21");

          sessionStorage.setItem(otherKey1, snapshotOf("instance-20"));
          sessionStorage.setItem(snapshotKey, snapshotOf("app-instance"));
          sessionStorage.setItem(otherKey2, snapshotOf("instance-21"));

          await Hologram.moveSessionSnapshots();

          assert.sameMembers(Array.from(opfs.files.keys()), [
            otherKey1,
            otherKey2,
          ]);

          assert.equal(sessionCopyOf(snapshotKey), "app-instance");
        });

        it("don't include one a save in flight replaces", async () => {
          const opfs = installOpfs({holdCommits: true});
          const snapshotKey = snapshotKeyOf("history-move-6");

          Hologram.historyId = "history-move-6";
          App.instanceId = "saved-instance";
          sessionStorage.setItem(snapshotKey, snapshotOf("older-instance"));

          const popstate = Hologram.handlePopstateEvent({
            state: "history-move-7",
          });

          const moving = Hologram.moveSessionSnapshots();

          await settleCommitsNewestFirst(opfs);
          await Promise.all([popstate, moving]);

          assert.equal(fileOf(opfs, snapshotKey), "saved-instance");
          assert.lengthOf(opfs.writables, 1);
          assert.isNull(sessionStorage.getItem(snapshotKey));
        });

        it("leave the copy a save on beforeunload writes meanwhile", async () => {
          const opfs = installOpfs({holdCommits: true});
          const snapshotKey = snapshotKeyOf("history-move-8");

          Hologram.historyId = "history-move-8";
          sessionStorage.setItem(snapshotKey, snapshotOf("older-instance"));

          const moving = Hologram.moveSessionSnapshots();
          await waitForEventLoop();

          assert.lengthOf(opfs.heldCommits, 1);

          App.instanceId = "unload-instance";
          Hologram.handleBeforeunloadEvent();

          await settleCommitsNewestFirst(opfs);
          await moving;

          assert.equal(sessionCopyOf(snapshotKey), "unload-instance");
        });

        // While this document was in the back/forward cache, say.
        it("leave the copy another document writes meanwhile", async () => {
          const opfs = installOpfs({holdCommits: true});
          const snapshotKey = snapshotKeyOf("history-move-16");

          sessionStorage.setItem(snapshotKey, snapshotOf("older-instance"));

          const moving = Hologram.moveSessionSnapshots();
          await waitForEventLoop();

          sessionStorage.setItem(snapshotKey, snapshotOf("newer-instance"));

          await settleCommitsNewestFirst(opfs);
          await moving;

          assert.equal(sessionCopyOf(snapshotKey), "newer-instance");
        });

        // The save that waits behind the move is older than the one on beforeunload, and writes its
        // state over the moved one.
        it("leave a copy a save on beforeunload wrote while the move waited", async () => {
          const opfs = installOpfs({holdCommits: true});
          const snapshotKey = snapshotKeyOf("history-move-9");

          Hologram.historyId = "history-move-9";
          sessionStorage.setItem(snapshotKey, snapshotOf("older-instance"));

          const firstPopstate = Hologram.handlePopstateEvent({
            state: "history-move-10",
          });

          const moving = Hologram.moveSessionSnapshots();

          const secondPopstate = Hologram.handlePopstateEvent({
            state: "history-move-11",
          });

          App.instanceId = "unload-instance";
          Hologram.handleBeforeunloadEvent();

          await settleCommitsNewestFirst(opfs);
          await Promise.all([firstPopstate, moving, secondPopstate]);

          assert.notEqual(fileOf(opfs, snapshotKey), "unload-instance");
          assert.equal(sessionCopyOf(snapshotKey), "unload-instance");
        });

        it("stop at a write that fails, whose copy stays too", async () => {
          const opfs = installOpfs({holdCommits: true});
          const snapshotKey1 = snapshotKeyOf("history-move-12");
          const snapshotKey2 = snapshotKeyOf("history-move-13");

          sessionStorage.setItem(snapshotKey1, snapshotOf("instance-12"));
          sessionStorage.setItem(snapshotKey2, snapshotOf("instance-13"));

          const moving = Hologram.moveSessionSnapshots();
          await waitForEventLoop();

          await settleCommitsNewestFirst(opfs, [opfs.writables[0]]);
          await moving;

          assert.lengthOf(opfs.writables, 1);
          sinon.assert.notCalled(consoleErrorStub);
          assert.equal(sessionCopyOf(snapshotKey1), "instance-12");
          assert.equal(sessionCopyOf(snapshotKey2), "instance-13");
        });

        it("are none when the browser denies storage", async () => {
          const opfs = installOpfs();

          const originalDescriptor = Object.getOwnPropertyDescriptor(
            globalThis,
            "sessionStorage",
          );

          Object.defineProperty(globalThis, "sessionStorage", {
            configurable: true,
            get: () => {
              throw new DOMException("Access denied", "SecurityError");
            },
          });

          try {
            await Hologram.moveSessionSnapshots();
          } finally {
            Object.defineProperty(
              globalThis,
              "sessionStorage",
              originalDescriptor,
            );
          }

          assert.lengthOf(opfs.writables, 0);
        });

        // A rejected write would fail every later save under its key.
        it("don't fail when a copy can't be read", async () => {
          const opfs = installOpfs();

          sessionStorage.setItem(
            snapshotKeyOf("history-move-17"),
            snapshotOf("instance-17"),
          );

          const getItemStub = sinon
            .stub(Object.getPrototypeOf(sessionStorage), "getItem")
            .throws(new DOMException("Access denied", "SecurityError"));

          try {
            await Hologram.moveSessionSnapshots();
          } finally {
            getItemStub.restore();
          }

          assert.lengthOf(opfs.writables, 0);
        });

        it("start once, with the document's first mount", async () => {
          const opfs = installOpfs();

          const mountedModule = Type.atom(
            "Elixir.Hologram.Test.Fixtures.MountedBeforeMove",
          );

          const assetPathEntries = AssetPathRegistry.entries;
          const moveSpy = sinon.spy(Hologram, "moveSessionSnapshots");
          const renderStub = sinon.stub(Hologram, "render");
          const scrollToStub = sinon.stub(window, "scrollTo");
          const sseStartStub = sinon.stub(Sse, "start");

          Hologram.isSessionSnapshotMoveStarted = false;
          window.requestAnimationFrame = (callback) => callback();
          globalThis.Hologram.assetManifest = {};
          Hologram.dataLayer = null;

          opfs.files.set(
            snapshotKeyOf("history-move-14"),
            snapshotOf("instance-14", mountedModule),
          );

          opfs.files.set(
            snapshotKeyOf("history-move-15"),
            snapshotOf("instance-15", mountedModule),
          );

          try {
            await Hologram.handlePopstateEvent({state: "history-move-14"});
            await waitForEventLoop();
            sinon.assert.notCalled(moveSpy);

            ScriptRegistry.statuses.set("restored-1", "loaded");
            MountGate.settle();

            sinon.assert.calledOnce(renderStub);
            sinon.assert.calledOnce(moveSpy);

            // The first mount registered the page's module, so this one mounts at once.
            await Hologram.handlePopstateEvent({state: "history-move-15"});
            await waitForEventLoop();

            sinon.assert.calledTwice(renderStub);
            sinon.assert.calledOnce(moveSpy);
          } finally {
            delete window.requestAnimationFrame;
            delete globalThis.Hologram.assetManifest;
            AssetPathRegistry.entries = assetPathEntries;
            LiveReload.pageBundleDigests.delete(mountedModule.value);
            Hologram.isMounting = false;
            Hologram.isPageShown = false;
            moveSpy.restore();
            renderStub.restore();
            scrollToStub.restore();
            sseStartStub.restore();
          }
        });
      });
    });

    // App code can push entries of its own with no state, which come with no id too.
    describe("entry app code pushed with no state", () => {
      let consoleErrorStub,
        originalHistoryId,
        originalPagePath,
        replaceStateStub,
        serializeSpy;

      beforeEach(() => {
        originalHistoryId = Hologram.historyId;
        Hologram.historyId = "history-app-page";

        originalPagePath = Hologram.pagePath;
        Hologram.pagePath = window.location.pathname;

        consoleErrorStub = sinon.stub(console, "error");
        replaceStateStub = sinon.stub(history, "replaceState");

        // A page that is left is saved first, so a save means the handler left the page.
        serializeSpy = sinon.spy(Serializer, "serialize");
      });

      afterEach(() => {
        serializeSpy.restore();
        replaceStateStub.restore();
        consoleErrorStub.restore();

        Hologram.historyId = originalHistoryId;
        Hologram.pagePath = originalPagePath;
        Hologram.domEpoch = 0;
        Hologram.registryEpoch = 0;
      });

      // For a query string of the page's own, a tab or a filter, with Back and Forward to it
      // handled by the app.
      it("takes the id of the page on screen when it is under the page's path, whatever its query string", async () => {
        const originalState = history.state;
        const originalUrl = window.location.href;
        // Replaced rather than pushed, so no entry is left behind for later tests. The handler is
        // called directly, so it only needs the browser on such an entry.
        replaceStateStub.wrappedMethod.call(
          history,
          null,
          "",
          `${window.location.pathname}?tab=reviews`,
        );

        try {
          await Hologram.handlePopstateEvent({state: null});

          sinon.assert.calledOnceWithExactly(
            replaceStateStub,
            "history-app-page",
            null,
          );

          sinon.assert.notCalled(serializeSpy);
        } finally {
          replaceStateStub.wrappedMethod.call(
            history,
            originalState,
            "",
            originalUrl,
          );
        }
      });

      // Pushed while another page was on screen. Nothing was saved for it, and taking it for the
      // page on screen would leave that page under its URL.
      it("is reloaded when it is under another page's path", async () => {
        const reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");
        Hologram.pagePath = "/cart";

        try {
          await Hologram.handlePopstateEvent({state: null});

          sinon.assert.notCalled(replaceStateStub);
          sinon.assert.calledOnce(reloadStub);
        } finally {
          reloadStub.restore();
          sessionStorage.clear();
        }
      });
    });

    describe("snapshot of an error page", () => {
      const errorPageModule = Type.atom(
        "Elixir.Hologram.Test.Fixtures.RestoredErrorPage",
      );

      const requestedPageModule = Type.atom(
        "Elixir.Hologram.Test.Fixtures.RequestedPage",
      );

      const errorPageParams = Type.map([
        [Type.atom("status"), Type.integer(403)],
      ]);

      const requestedPageParams = Type.map([
        [Type.atom("id"), Type.integer(7)],
      ]);

      const requestedPage = {
        pageModule: requestedPageModule,
        pageParams: requestedPageParams,
      };

      // Filed under a history id of its own each time, since the handler keeps what it reads.
      const seedSnapshot = (historyId, fields) => {
        const pageSnapshot = {
          chunkDigests: [],
          componentRegistryEntries: Type.map(),
          instanceId: "restored-instance",
          pageDigest: "restored-error-page-1",
          pageModule: errorPageModule,
          pageParams: errorPageParams,
          scrollPosition: [0, 0],
          subscriptionReceipts: [],
          url: ownUrl(),
          ...fields,
        };

        sessionStorage.setItem(
          snapshotKeyOf(historyId),
          Serializer.serialize(pageSnapshot, "client"),
        );
      };

      const goTo = async (historyId) => {
        await Hologram.handlePopstateEvent({state: historyId});
        await waitForEventLoop();
      };

      let consoleErrorStub,
        fetchPageDigestStub,
        fetchPageStub,
        instanceId,
        originalHistoryId;

      let resetCount = 0;

      beforeEach(() => {
        IdentityTracker.init("1.tag-1");

        instanceId = App.instanceId;
        originalHistoryId = Hologram.historyId;
        consoleErrorStub = sinon.stub(console, "error");
        fetchPageStub = sinon.stub(Client, "fetchPage");

        fetchPageDigestStub = sinon
          .stub(Client, "fetchPageDigest")
          .callsFake((_pageModule, onSuccess) => {
            if (onSuccess) {
              onSuccess("restored-error-page-1");
            }

            return Promise.resolve("restored-error-page-1");
          });
      });

      afterEach(async () => {
        // The tab shows a page that is not an error page again. Each time under another history
        // id, since a snapshot read once stays in memory, with the identity period it was read with.
        const resetHistoryId = `history-error-page-reset-${++resetCount}`;

        seedSnapshot(resetHistoryId, {
          identityPeriod: IdentityTracker.period,
          requestedPage: null,
        });

        await goTo(resetHistoryId);

        const requestedPageAfterReset = Hologram.requestedPageModule();

        fetchPageDigestStub.restore();
        fetchPageStub.restore();
        consoleErrorStub.restore();
        clearIdentityTracker();

        document.head
          .querySelectorAll("script[src^='/hologram/']")
          .forEach((script) => script.remove());

        ScriptRegistry.statuses.clear();
        MountGate.require([]);
        MountGate.cancel();
        LiveReload.pageBundleDigests.delete(errorPageModule.value);

        sessionStorage.clear();
        ComponentRegistry.clear();
        App.instanceId = instanceId;
        Hologram.historyId = originalHistoryId;
        Hologram.pageIdentityPeriod = null;
        Hologram.domEpoch = 0;
        Hologram.registryEpoch = 0;

        assert.isNull(requestedPageAfterReset);
      });

      // The requested page's middleware runs again, so a visitor who logged in since gets the page.
      it("is passed over, and the requested page asked for, when the identity changed since it was taken", async () => {
        const endedPeriod = IdentityTracker.period;
        IdentityTracker.observe("2.tag-2");

        seedSnapshot("history-error-page-1", {
          identityPeriod: endedPeriod,
          requestedPage: requestedPage,
        });

        await goTo("history-error-page-1");

        sinon.assert.calledOnce(fetchPageStub);

        assert.deepStrictEqual(
          fetchPageStub.firstCall.args[0],
          Type.tuple([requestedPageModule, requestedPageParams]),
        );
      });

      // The snapshot doesn't hold which code of the requested page denied the request, which may
      // have changed since.
      it("is passed over, and the requested page asked for, where live reload runs", async () => {
        globalThis.Hologram.config.liveReload = true;

        seedSnapshot("history-error-page-9", {
          identityPeriod: IdentityTracker.period,
          requestedPage: requestedPage,
        });

        try {
          await goTo("history-error-page-9");
        } finally {
          globalThis.Hologram.config.liveReload = false;
        }

        assert.strictEqual(App.instanceId, instanceId);
        sinon.assert.notCalled(fetchPageDigestStub);
        sinon.assert.calledOnce(fetchPageStub);

        assert.deepStrictEqual(
          fetchPageStub.firstCall.args[0],
          Type.tuple([requestedPageModule, requestedPageParams]),
        );
      });

      it("is restored with no request for a page when it can be used", async () => {
        seedSnapshot("history-error-page-2", {
          identityPeriod: IdentityTracker.period,
          requestedPage: requestedPage,
        });

        await goTo("history-error-page-2");

        assert.strictEqual(App.instanceId, "restored-instance");
        assert.deepStrictEqual(Hologram.pageModule(), errorPageModule);

        assert.deepStrictEqual(
          Hologram.requestedPageModule(),
          requestedPageModule,
        );

        sinon.assert.notCalled(fetchPageStub);
      });

      it("names the requested page again when the restored error page is left", async () => {
        seedSnapshot("history-error-page-3", {
          identityPeriod: IdentityTracker.period,
          requestedPage: requestedPage,
        });

        seedSnapshot("history-error-page-4", {
          identityPeriod: IdentityTracker.period,
          requestedPage: null,
        });

        await goTo("history-error-page-3");

        // What is read below is what leaving the page saved.
        sessionStorage.removeItem(snapshotKeyOf("history-error-page-3"));

        await goTo("history-error-page-4");

        const savedSnapshot = Deserializer.deserialize(
          sessionStorage.getItem(snapshotKeyOf("history-error-page-3")),
        );

        assert.deepStrictEqual(savedSnapshot.requestedPage, requestedPage);
      });

      it("leaves no requested page behind when a page that is not an error page is restored after it", async () => {
        seedSnapshot("history-error-page-5", {
          identityPeriod: IdentityTracker.period,
          requestedPage: requestedPage,
        });

        seedSnapshot("history-error-page-6", {
          identityPeriod: IdentityTracker.period,
          requestedPage: null,
        });

        await goTo("history-error-page-5");
        await goTo("history-error-page-6");

        assert.isNull(Hologram.requestedPageModule());
      });

      it("leaves no requested page behind when a snapshot taken before snapshots saved it is restored after it", async () => {
        seedSnapshot("history-error-page-7", {
          identityPeriod: IdentityTracker.period,
          requestedPage: requestedPage,
        });

        seedSnapshot("history-error-page-8", {
          identityPeriod: IdentityTracker.period,
        });

        await goTo("history-error-page-7");
        await goTo("history-error-page-8");

        assert.isNull(Hologram.requestedPageModule());
      });
    });

    // A snapshot taken for another identity can hold another user's state.
    describe("snapshot taken for another identity", () => {
      const pageModule = Type.atom(
        "Elixir.Hologram.Test.Fixtures.RestoredForIdentity",
      );

      const flushPromises = () =>
        new Promise((resolve) => setTimeout(resolve, 0));

      // Filed under a history id of its own each time, since the handler keeps what it reads. A
      // snapshot with no period is one taken before snapshots were stamped.
      const seedSnapshot = (historyId, identityPeriodFields) => {
        const pageSnapshot = {
          chunkDigests: [],
          componentRegistryEntries: Type.map(),
          pageDigest: "restored-for-identity-1",
          ...identityPeriodFields,
          instanceId: "restored-instance",
          pageModule: pageModule,
          pageParams: Type.map(),
          scrollPosition: [0, 0],
          subscriptionReceipts: [],
          url: ownUrl(),
        };

        sessionStorage.setItem(
          snapshotKeyOf(historyId),
          Serializer.serialize(pageSnapshot, "client"),
        );
      };

      // Leaves the period the tests seed a snapshot with behind, as a logout would.
      const endPeriod = () => {
        const endedPeriod = IdentityTracker.period;
        IdentityTracker.observe("2.tag-2");

        return endedPeriod;
      };

      let consoleErrorStub,
        fetchPageDigestStub,
        fetchPageStub,
        instanceId,
        originalHistoryId;

      beforeEach(() => {
        instanceId = App.instanceId;
        originalHistoryId = Hologram.historyId;
        consoleErrorStub = sinon.stub(console, "error");
        fetchPageStub = sinon.stub(Client, "fetchPage");

        fetchPageDigestStub = sinon
          .stub(Client, "fetchPageDigest")
          .callsFake((_pageModule, onSuccess) => {
            if (onSuccess) {
              onSuccess("restored-for-identity-1");
            }

            return Promise.resolve("restored-for-identity-1");
          });
      });

      afterEach(() => {
        fetchPageDigestStub.restore();
        fetchPageStub.restore();
        consoleErrorStub.restore();
        globalThis.Hologram.config.liveReload = false;

        document.head
          .querySelectorAll("script[src^='/hologram/']")
          .forEach((script) => script.remove());

        ScriptRegistry.statuses.clear();
        MountGate.require([]);
        MountGate.cancel();
        LiveReload.pageBundleDigests.delete(pageModule.value);

        sessionStorage.clear();
        ComponentRegistry.clear();
        App.instanceId = instanceId;
        Hologram.historyId = originalHistoryId;
        Hologram.domEpoch = 0;
        Hologram.registryEpoch = 0;
      });

      describe("the answers it saved", () => {
        const lazyAnswers = [
          ["c1/App.Page/total", {count: 42, key: "{}"}],
          [
            "c1/App.Page/tasks",
            {key: '{"entity":"App.Task"}', rootIds: ["t1"], term: {limit: 5n}},
          ],
        ];

        let dataLayer, originalAssetManifest, originalChunksDigest;

        // A snapshot stamped with the build this document runs, but for the given fields.
        const restoreStamped = async (historyId, fields) => {
          seedSnapshot(historyId, {
            chunksDigest: "CHUNKS1",
            dataModelBundleDigest: "MODEL1",
            identityPeriod: "a-period-of-another-document",
            identityTag: "1.tag-1",
            lazyAnswers,
            pageDigest: "restored-for-identity-1",
            runtimeDigest: "RUNTIME1",
            ...fields,
          });

          globalThis.Hologram.assetManifest = {
            "hologram/data-model.js": "/hologram/data-model-MODEL1.js",
            "hologram/runtime.js": "/hologram/runtime-RUNTIME1.js",
          };

          globalThis.Hologram.chunksDigest = "CHUNKS1";

          await Hologram.handlePopstateEvent({state: historyId});
          await flushPromises();
        };

        beforeEach(() => {
          originalAssetManifest = globalThis.Hologram.assetManifest;
          originalChunksDigest = globalThis.Hologram.chunksDigest;

          dataLayer = {
            actorKeyChanges: () => 0,
            ingestMountData: sinon.spy(),
            pageAnswers: () => [],
            pageCounts: () => [],
            restoreAnswers: sinon.spy(),
            restoreCounts: sinon.spy(),
            saved: async () => null,
            stopped: () => false,
          };

          Hologram.dataLayer = dataLayer;
        });

        afterEach(() => {
          Hologram.dataLayer = null;
          globalThis.Hologram.assetManifest = originalAssetManifest;
          globalThis.Hologram.chunksDigest = originalChunksDigest;
        });

        it("go to the data layer when another document took it, in the build they were taken with", async () => {
          await restoreStamped("history-answers-1", {});

          sinon.assert.calledOnceWithExactly(
            dataLayer.restoreAnswers,
            lazyAnswers,
          );
        });

        it("go to the data layer when this document took it, in the build they were taken with", async () => {
          await restoreStamped("history-answers-2", {
            identityPeriod: IdentityTracker.period,
          });

          sinon.assert.calledOnceWithExactly(
            dataLayer.restoreAnswers,
            lazyAnswers,
          );
        });

        // Code of another build can read something else in the field, so the snapshot isn't
        // restored at all.
        for (const [digest, fields] of [
          ["page bundle", {pageDigest: "restored-for-identity-0"}],
          ["runtime", {runtimeDigest: "RUNTIME0"}],
          ["data model", {dataModelBundleDigest: "MODEL0"}],
          ["chunks digest", {chunksDigest: "CHUNKS0"}],
        ]) {
          it(`stay out of a build with another ${digest}`, async () => {
            await restoreStamped(`history-answers-${digest}`, fields);

            sinon.assert.notCalled(dataLayer.restoreAnswers);
          });
        }

        it("stay out when the identity changed since it was taken", async () => {
          seedSnapshot("history-answers-3", {
            identityPeriod: endPeriod(),
            lazyAnswers,
          });

          await Hologram.handlePopstateEvent({state: "history-answers-3"});
          await flushPromises();

          sinon.assert.notCalled(dataLayer.restoreAnswers);
        });
      });

      describe("the counts it saved", () => {
        const carriedCounts = [
          ["App.Page/total/", 42, ["App.Task"]],
          ["App.Page/other/", 7, null],
        ];

        let restoreCounts;

        beforeEach(() => {
          restoreCounts = sinon.spy();

          Hologram.dataLayer = {
            actorKeyChanges: () => 0,
            pageAnswers: () => [],
            pageCounts: () => [],
            restoreAnswers: () => {},
            restoreCounts,
            saved: async () => null,
            stopped: () => false,
          };
        });

        afterEach(() => {
          Hologram.dataLayer = null;
        });

        // A reloaded document keeps the entries the document before it pushed, and never held
        // the numbers of their pages.
        it("go to the data layer when another document took it", async () => {
          seedSnapshot("history-counts-1", {
            carriedCounts,
            identityPeriod: "a-period-of-another-document",
            identityTag: "1.tag-1",
          });

          await Hologram.handlePopstateEvent({state: "history-counts-1"});
          await flushPromises();

          sinon.assert.calledOnceWithExactly(restoreCounts, carriedCounts);
        });

        it("go to the data layer when this document took it", async () => {
          seedSnapshot("history-counts-2", {
            carriedCounts,
            identityPeriod: IdentityTracker.period,
          });

          await Hologram.handlePopstateEvent({state: "history-counts-2"});
          await flushPromises();

          sinon.assert.calledOnceWithExactly(restoreCounts, carriedCounts);
        });

        it("are none for a snapshot an earlier build took", async () => {
          seedSnapshot("history-counts-3", {
            identityPeriod: "a-period-of-another-document",
            identityTag: "1.tag-1",
          });

          await Hologram.handlePopstateEvent({state: "history-counts-3"});
          await flushPromises();

          sinon.assert.calledOnceWithExactly(restoreCounts, undefined);
        });
      });

      // The page is asked for the way a fresh visit asks for it, so its middleware runs. The
      // identity is asked about before the code, which where live reload runs is a round trip.
      it("is passed over, and the entry's page asked for, when the identity changed since it was taken", async () => {
        globalThis.Hologram.config.liveReload = true;
        seedSnapshot("history-identity-1", {identityPeriod: endPeriod()});

        await Hologram.handlePopstateEvent({state: "history-identity-1"});
        await flushPromises();

        assert.strictEqual(App.instanceId, instanceId);
        sinon.assert.notCalled(fetchPageDigestStub);
        sinon.assert.calledOnce(fetchPageStub);

        assert.deepStrictEqual(
          fetchPageStub.firstCall.args[0],
          Type.tuple([pageModule, Type.map()]),
        );
      });

      // The fetch is a round trip, and a click on a link meanwhile takes over even before its own
      // page has arrived.
      it("leaves the entry's page off screen when the visitor began another navigation while it was fetched", async () => {
        seedSnapshot("history-identity-6", {identityPeriod: endPeriod()});

        await Hologram.handlePopstateEvent({state: "history-identity-6"});
        await flushPromises();

        // What a click on a link does (see executeLoadPrefetchedPageAction).
        Hologram.navigationCount += 1;

        const [_toParam, showPage] = fetchPageStub.firstCall.args;
        const loadNewPageStub = sinon.stub(Hologram, "loadNewPage");

        try {
          showPage({type: "page"});

          sinon.assert.notCalled(loadNewPageStub);
        } finally {
          loadNewPageStub.restore();
        }
      });

      // A reloaded document keeps the history entries the document before it pushed, so popstate
      // reaches snapshots that document took, which name a period of its own.
      it("is restored when another document took it for the identity the tab is in", async () => {
        seedSnapshot("history-identity-7", {
          identityPeriod: "period-of-another-document",
          identityTag: IdentityTracker.tag,
        });

        await Hologram.handlePopstateEvent({state: "history-identity-7"});
        await flushPromises();

        assert.strictEqual(App.instanceId, "restored-instance");
        assert.equal(Hologram.pageIdentityPeriod, IdentityTracker.period);
        sinon.assert.notCalled(fetchPageStub);
      });

      it("is passed over when another document took it for another identity", async () => {
        seedSnapshot("history-identity-8", {
          identityPeriod: "period-of-another-document",
          identityTag: "tag-of-another-identity",
        });

        await Hologram.handlePopstateEvent({state: "history-identity-8"});
        await flushPromises();

        assert.strictEqual(App.instanceId, instanceId);
        sinon.assert.calledOnce(fetchPageStub);
      });

      // Its page was on screen when the identity changed under it, in the document that took it.
      it("is passed over when another document took it with no identity tag", async () => {
        seedSnapshot("history-identity-9", {
          identityPeriod: "period-of-another-document",
          identityTag: null,
        });

        await Hologram.handlePopstateEvent({state: "history-identity-9"});
        await flushPromises();

        assert.strictEqual(App.instanceId, instanceId);
        sinon.assert.calledOnce(fetchPageStub);
      });

      // The identity changed in this document and changed back, so a response that left before
      // the change can have put the old tag back: the tag is trusted no more.
      it("is passed over when another document took it and the identity changed here since", async () => {
        IdentityTracker.observe("2.tag-2");
        IdentityTracker.observe("1.tag-1");

        seedSnapshot("history-identity-10", {
          identityPeriod: "period-of-another-document",
          identityTag: "1.tag-1",
        });

        await Hologram.handlePopstateEvent({state: "history-identity-10"});
        await flushPromises();

        assert.strictEqual(App.instanceId, instanceId);
        sinon.assert.calledOnce(fetchPageStub);
      });

      // Its page can hold what the identity in between put in it.
      it("is passed over when this document took it before the identity changed and changed back", async () => {
        const takenInPeriod = IdentityTracker.period;
        IdentityTracker.observe("2.tag-2");
        IdentityTracker.observe("1.tag-1");

        seedSnapshot("history-identity-11", {
          identityPeriod: takenInPeriod,
          identityTag: "1.tag-1",
        });

        await Hologram.handlePopstateEvent({state: "history-identity-11"});
        await flushPromises();

        assert.strictEqual(App.instanceId, instanceId);
        sinon.assert.calledOnce(fetchPageStub);
      });

      it("is passed over when it holds no identity period", async () => {
        seedSnapshot("history-identity-2", {});

        await Hologram.handlePopstateEvent({state: "history-identity-2"});
        await flushPromises();

        assert.strictEqual(App.instanceId, instanceId);
        sinon.assert.calledOnce(fetchPageStub);
      });

      it("is restored for the identity it was taken for, and the page takes its period", async () => {
        seedSnapshot("history-identity-3", {
          identityPeriod: IdentityTracker.period,
        });

        try {
          await Hologram.handlePopstateEvent({state: "history-identity-3"});
          await flushPromises();

          assert.strictEqual(App.instanceId, "restored-instance");
          assert.equal(Hologram.pageIdentityPeriod, IdentityTracker.period);
          assert.equal(Sse.receiptsPeriod, IdentityTracker.period);
          sinon.assert.notCalled(fetchPageStub);
        } finally {
          Sse.receiptsPeriod = null;
        }
      });

      // Its commands carry the seal, which the server answers a refusal by the CSRF check by.
      it("acts for the user of the period it was restored for", async () => {
        const originalPageUserSeal = globalThis.Hologram.pageUserSeal;
        globalThis.Hologram.pageUserSeal = "seal-of-the-page-left";

        IdentityTracker.observeResponse({
          headers: new Headers({
            "hologram-identity-tag": "2.tag-2",
            "hologram-user-seal": "seal-2",
          }),
        });

        seedSnapshot("history-identity-12", {
          identityPeriod: IdentityTracker.period,
        });

        try {
          await Hologram.handlePopstateEvent({state: "history-identity-12"});
          await flushPromises();

          assert.strictEqual(App.instanceId, "restored-instance");
          assert.equal(globalThis.Hologram.pageUserSeal, "seal-2");
        } finally {
          globalThis.Hologram.pageUserSeal = originalPageUserSeal;
          Sse.receiptsPeriod = null;
        }
      });

      // A period begun by a tag alone, say one another tab broadcast, names no user yet.
      it("acts for no known user when its period has no seal", async () => {
        const originalPageUserSeal = globalThis.Hologram.pageUserSeal;
        globalThis.Hologram.pageUserSeal = "seal-of-the-page-left";

        IdentityTracker.observe("2.tag-2");

        seedSnapshot("history-identity-13", {
          identityPeriod: IdentityTracker.period,
        });

        try {
          await Hologram.handlePopstateEvent({state: "history-identity-13"});
          await flushPromises();

          assert.strictEqual(App.instanceId, "restored-instance");
          assert.isNull(globalThis.Hologram.pageUserSeal);
        } finally {
          globalThis.Hologram.pageUserSeal = originalPageUserSeal;
          Sse.receiptsPeriod = null;
        }
      });

      // An entry with no id is taken for the page on screen only under its path.
      it("records the path the restored page is shown under", async () => {
        const originalPagePath = Hologram.pagePath;
        Hologram.pagePath = "/left-page";

        try {
          seedSnapshot("history-identity-5", {
            identityPeriod: IdentityTracker.period,
          });

          await Hologram.handlePopstateEvent({state: "history-identity-5"});
          await flushPromises();

          assert.equal(Hologram.pagePath, window.location.pathname);
        } finally {
          Hologram.pagePath = originalPagePath;
        }
      });

      // The address bar shows the entry's URL already, and a replace to it is only a jump within
      // the document when the URL has a fragment.
      it("reloads the entry when the server answers it with something other than a page", async () => {
        const reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");
        const replaceStub = sinon.stub(Hologram, "replaceBrowserLocation");

        try {
          seedSnapshot("history-identity-4", {identityPeriod: endPeriod()});

          await Hologram.handlePopstateEvent({state: "history-identity-4"});
          await flushPromises();

          const [_toParam, _onSuccess, onNotPage] =
            fetchPageStub.firstCall.args;
          onNotPage();
          await flushPromises();

          sinon.assert.calledOnce(reloadStub);
          sinon.assert.notCalled(replaceStub);
        } finally {
          reloadStub.restore();
          replaceStub.restore();
        }
      });

      it("waits for the store before reloading an entry the server answers with no page", async () => {
        const reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");
        let record;

        try {
          seedSnapshot("history-identity-5", {identityPeriod: endPeriod()});

          await Hologram.handlePopstateEvent({state: "history-identity-5"});
          await flushPromises();

          const [_toParam, _onSuccess, onNotPage] =
            fetchPageStub.firstCall.args;

          Hologram.dataLayer = {
            saved: () =>
              new Promise((resolve) => {
                record = resolve;
              }),
            stopped: () => false,
          };

          onNotPage();
          await flushPromises();

          sinon.assert.notCalled(reloadStub);

          record();
          await flushPromises();

          sinon.assert.calledOnce(reloadStub);
        } finally {
          reloadStub.restore();
          Hologram.dataLayer = null;
        }
      });
    });
  });

  describe("initIdentity()", () => {
    let originalIdentityTag, originalUserSeal;

    beforeEach(() => {
      originalIdentityTag = globalThis.Hologram.identityTag;
      originalUserSeal = globalThis.Hologram.userSeal;
    });

    afterEach(() => {
      globalThis.Hologram.identityTag = originalIdentityTag;
      globalThis.Hologram.userSeal = originalUserSeal;
      IdentityTracker.init(null, null);
    });

    // Its commands carry the seal, which the server answers a refusal by the CSRF check by.
    it("starts the identity tracker on the boot data's identity and user seal", () => {
      globalThis.Hologram.identityTag = "1.tag-1";
      globalThis.Hologram.userSeal = "seal-1";

      Hologram.initIdentity();

      assert.equal(IdentityTracker.tag, "1.tag-1");
      assert.equal(IdentityTracker.sealOf(IdentityTracker.period), "seal-1");
    });
  });

  describe("initHistoryId()", () => {
    let consoleErrorStub,
      fetchStub,
      getEntriesByTypeStub,
      originalHistoryId,
      reloadStub;

    beforeEach(() => {
      originalHistoryId = Hologram.historyId;

      // A reload of the entry, unless a test says otherwise.
      getEntriesByTypeStub = sinon.stub(performance, "getEntriesByType");
      stubNavigationType("reload");

      consoleErrorStub = sinon.stub(console, "error");
      fetchStub = sinon.stub(Client, "fetchPageDigest");
      reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");
      history.replaceState(null, null);
    });

    afterEach(() => {
      getEntriesByTypeStub.restore();
      reloadStub.restore();
      fetchStub.restore();
      consoleErrorStub.restore();
      sessionStorage.clear();
      delete globalThis.navigation;
      history.replaceState(null, null);
      Hologram.bootState = "pending";
      Hologram.historyId = originalHistoryId;
      Hologram.untaggedEntries = new Map();
      Hologram.domEpoch = 0;
      Hologram.registryEpoch = 0;
    });

    // The browser is on the entry the document was loaded for, unless a test says otherwise.
    const documentEntry = (fields) => ({
      address: window.location.pathname,
      hasLeftEntry: false,
      isMoveHandled: false,
      key: "key-init-document",
      pathname: window.location.pathname,
      state: null,
      ...fields,
    });

    // As an earlier document that started on another entry listed it.
    const listEntry = (pageId, address = window.location.pathname) => {
      sessionStorage.setItem(
        "hologram_untagged_entries",
        JSON.stringify({
          "key-init-document": {address: address, pageId: pageId},
        }),
      );

      Hologram.loadUntaggedEntries();
    };

    const storedList = () =>
      JSON.parse(sessionStorage.getItem("hologram_untagged_entries"));

    const stubCurrentEntry = (key) => {
      globalThis.navigation = {currentEntry: {key: key}};
    };

    const stubNavigationType = (type) =>
      getEntriesByTypeStub.withArgs("navigation").returns([{type}]);

    it("takes the id of the entry the document was loaded for", () => {
      stubCurrentEntry("key-init-document");

      Hologram.initHistoryId(documentEntry({state: "history-init-document-1"}));

      assert.equal(Hologram.historyId, "history-init-document-1");
      assert.isNull(history.state);
    });

    it("tags the entry the document was loaded for with a new id when it has none", () => {
      stubCurrentEntry("key-init-document");

      Hologram.initHistoryId(documentEntry());

      assert.match(Hologram.historyId, /^hologram-/);
      assert.equal(history.state, Hologram.historyId);
      assert.equal(Hologram.untaggedEntries.size, 0);
    });

    // A script's push or a jump to a #fragment before the runtime started.
    it("tags the entry the browser went to with the id of the document's entry", () => {
      stubCurrentEntry("key-init-other");

      Hologram.initHistoryId(
        documentEntry({hasLeftEntry: true, state: "history-init-document-2"}),
      );

      assert.equal(Hologram.historyId, "history-init-document-2");
      assert.equal(history.state, "history-init-document-2");
      assert.equal(Hologram.untaggedEntries.size, 0);
    });

    it("gives the page a new id when the id of the document's entry isn't known, tags the entry the browser went to with it, and lists the document's entry", () => {
      stubCurrentEntry("key-init-other");

      Hologram.initHistoryId(documentEntry({hasLeftEntry: true}));

      const pageId = Hologram.historyId;
      const untaggedEntry = {address: window.location.pathname, pageId: pageId};

      assert.match(pageId, /^hologram-/);
      assert.equal(history.state, pageId);

      assert.deepStrictEqual(
        Hologram.untaggedEntries.get("key-init-document"),
        untaggedEntry,
      );

      assert.deepStrictEqual(storedList(), {
        "key-init-document": untaggedEntry,
      });
    });

    it("leaves an entry a script pushed with state of its own", () => {
      const scriptState = {scriptState: "init"};
      history.replaceState(scriptState, null);
      stubCurrentEntry("key-init-other");

      Hologram.initHistoryId(
        documentEntry({hasLeftEntry: true, state: "history-init-document-3"}),
      );

      assert.deepStrictEqual(history.state, scriptState);
    });

    it("leaves the entry the browser went to when the move is handled as a Back or Forward", () => {
      stubCurrentEntry("key-init-other");

      Hologram.initHistoryId(
        documentEntry({hasLeftEntry: true, isMoveHandled: true}),
      );

      assert.isNull(history.state);
      assert.match(Hologram.historyId, /^hologram-/);

      assert.deepStrictEqual(
        Hologram.untaggedEntries.get("key-init-document"),
        {address: window.location.pathname, pageId: Hologram.historyId},
      );
    });

    it("gives the page no id when the id of the document's entry isn't known and the browser has no key for it", () => {
      Hologram.initHistoryId(
        documentEntry({hasLeftEntry: true, isMoveHandled: true, key: null}),
      );

      assert.isNull(Hologram.historyId);
      assert.equal(Hologram.untaggedEntries.size, 0);
    });

    // A reload of the entry, or a Back or Forward to it from a later document, which restores the
    // copy under the id (see isDocumentSnapshotRestorable).
    it("takes the id an earlier document gave the page of a listed entry, tags the entry with it, and drops the entry from the list", () => {
      listEntry("history-init-page-1");
      stubCurrentEntry("key-init-document");

      Hologram.initHistoryId(documentEntry());

      assert.equal(Hologram.historyId, "history-init-page-1");
      assert.equal(history.state, "history-init-page-1");
      assert.equal(Hologram.untaggedEntries.size, 0);
      assert.isNull(storedList());
    });

    it("keeps a listed entry the browser left again before the runtime started, and tags the entry the browser went to with the entry's id", () => {
      listEntry("history-init-page-2");
      stubCurrentEntry("key-init-other");

      Hologram.initHistoryId(documentEntry({hasLeftEntry: true}));

      assert.equal(Hologram.historyId, "history-init-page-2");
      assert.equal(history.state, "history-init-page-2");

      assert.deepStrictEqual(storedList(), {
        "key-init-document": {
          pageId: "history-init-page-2",
          address: window.location.pathname,
        },
      });
    });

    it("takes the id an earlier document gave the page of a listed entry when the document was loaded by Back or Forward", () => {
      stubNavigationType("back_forward");
      listEntry("history-init-page-6");
      stubCurrentEntry("key-init-document");

      Hologram.initHistoryId(documentEntry());

      assert.equal(Hologram.historyId, "history-init-page-6");
      assert.equal(history.state, "history-init-page-6");
      assert.isNull(storedList());
    });

    // A navigation that replaced the entry, as location.replace does, kept its key and its path for
    // another page, like the same path with another query string.
    it("drops a listed entry with the same path when a navigation replaced it with the document", () => {
      stubNavigationType("navigate");
      listEntry("history-init-page-7");
      stubCurrentEntry("key-init-document");

      Hologram.initHistoryId(documentEntry());

      assert.match(Hologram.historyId, /^hologram-/);
      assert.equal(history.state, Hologram.historyId);
      assert.equal(Hologram.untaggedEntries.size, 0);
      assert.isNull(storedList());
    });

    // A reload the server redirected to another query string kept the entry's key and path for
    // another page.
    it("drops a listed entry whose query string is no longer the one it was listed with", () => {
      listEntry("history-init-page-8");
      stubCurrentEntry("key-init-document");

      Hologram.initHistoryId(
        documentEntry({address: `${window.location.pathname}?page=2`}),
      );

      assert.match(Hologram.historyId, /^hologram-/);
      assert.equal(Hologram.untaggedEntries.size, 0);
      assert.isNull(storedList());
    });

    // A navigation that replaced the entry, as location.replace does, kept its key for another
    // page.
    it("drops a listed entry whose path is no longer the one it was listed with", () => {
      listEntry("history-init-page-3", "/other-path");
      stubCurrentEntry("key-init-document");

      Hologram.initHistoryId(documentEntry());

      assert.match(Hologram.historyId, /^hologram-/);
      assert.equal(history.state, Hologram.historyId);
      assert.equal(Hologram.untaggedEntries.size, 0);
      assert.isNull(storedList());
    });

    // The entry kept the id of the page the tab showed on it earlier, before a later document
    // listed it with a newer one.
    it("takes the listed id over an older id the entry carries, tags the entry with it, and drops the entry from the list", () => {
      history.replaceState("history-init-old-4", null);
      listEntry("history-init-page-4");
      stubCurrentEntry("key-init-document");

      Hologram.initHistoryId(documentEntry({state: "history-init-old-4"}));

      assert.equal(Hologram.historyId, "history-init-page-4");
      assert.equal(history.state, "history-init-page-4");
      assert.equal(Hologram.untaggedEntries.size, 0);
      assert.isNull(storedList());
    });

    it("takes the listed id over an older id the entry carries, and keeps the entry listed when the browser left it again before the runtime started", () => {
      listEntry("history-init-page-5");
      stubCurrentEntry("key-init-other");

      Hologram.initHistoryId(
        documentEntry({hasLeftEntry: true, state: "history-init-old-5"}),
      );

      assert.equal(Hologram.historyId, "history-init-page-5");
      assert.equal(history.state, "history-init-page-5");

      assert.deepStrictEqual(storedList(), {
        "key-init-document": {
          pageId: "history-init-page-5",
          address: window.location.pathname,
        },
      });
    });

    describe("page on the entry the browser went to before the runtime started", () => {
      beforeEach(() => {
        Hologram.bootState = "rendered";
      });

      const goBackAndForward = async (documentState) => {
        stubCurrentEntry("key-init-document");
        await Hologram.handlePopstateEvent({state: documentState});

        stubCurrentEntry("key-init-other");
        await Hologram.handlePopstateEvent({state: history.state});
      };

      // The visitor typed on the document's entry, which the browser went back to, then went
      // forward again. Neither move is to another page, so nothing is rendered over the typing.
      it("stays as it is on Back to the document's entry and Forward again, when the entry's id is known", async () => {
        stubCurrentEntry("key-init-other");

        Hologram.initHistoryId(
          documentEntry({hasLeftEntry: true, state: "history-init-document-4"}),
        );

        await goBackAndForward("history-init-document-4");

        assert.equal(Hologram.historyId, "history-init-document-4");
        assert.equal(Hologram.registryEpoch, 0);
        sinon.assert.notCalled(fetchStub);
        sinon.assert.notCalled(reloadStub);
      });

      it("stays as it is on Back to the document's entry and Forward again, when the entry's id isn't known", async () => {
        stubCurrentEntry("key-init-other");

        Hologram.initHistoryId(documentEntry({hasLeftEntry: true}));

        const pageId = Hologram.historyId;

        await goBackAndForward(null);

        assert.equal(Hologram.historyId, pageId);
        assert.equal(Hologram.untaggedEntries.size, 0);
        assert.equal(Hologram.registryEpoch, 0);
        sinon.assert.notCalled(fetchStub);
        sinon.assert.notCalled(reloadStub);
      });

      // The list is kept in memory too, which the return reads.
      it("stays as it is on Back to the document's entry and Forward again, where storage is denied", async () => {
        const setItemStub = sinon
          .stub(Object.getPrototypeOf(sessionStorage), "setItem")
          .throws(new Error("denied"));

        try {
          stubCurrentEntry("key-init-other");

          Hologram.initHistoryId(documentEntry({hasLeftEntry: true}));

          const pageId = Hologram.historyId;

          await goBackAndForward(null);

          assert.equal(Hologram.historyId, pageId);
          assert.equal(history.state, pageId);
          assert.equal(Hologram.untaggedEntries.size, 0);
          assert.equal(Hologram.registryEpoch, 0);
          sinon.assert.notCalled(fetchStub);
          sinon.assert.notCalled(reloadStub);
        } finally {
          setItemStub.restore();
        }
      });

      // The listed entry was reloaded, which renders the page afresh, and the browser then went
      // forward to the entry the earlier document's page ended up on, which has the same id.
      it("stays as it is on Forward after a reload of the listed entry", async () => {
        listEntry("history-init-page-6");
        stubCurrentEntry("key-init-document");

        Hologram.initHistoryId(documentEntry());

        stubCurrentEntry("key-init-other");
        await Hologram.handlePopstateEvent({state: "history-init-page-6"});

        assert.equal(Hologram.historyId, "history-init-page-6");
        assert.equal(Hologram.registryEpoch, 0);
        sinon.assert.notCalled(fetchStub);
        sinon.assert.notCalled(reloadStub);
      });
    });
  });

  describe("isBackForwardLoad()", () => {
    let getEntriesByTypeStub;
    let originalNavigation;
    let originalPerformanceNavigation;

    const restoreOwnProperty = (object, key, original) => {
      if (original === undefined) {
        delete object[key];
      } else {
        Object.defineProperty(object, key, original);
      }
    };

    const stubNavigationType = (type) =>
      getEntriesByTypeStub.withArgs("navigation").returns([{type}]);

    beforeEach(() => {
      originalNavigation = Object.getOwnPropertyDescriptor(
        performance,
        "navigation",
      );

      originalPerformanceNavigation = Object.getOwnPropertyDescriptor(
        globalThis,
        "PerformanceNavigation",
      );

      getEntriesByTypeStub = sinon
        .stub(performance, "getEntriesByType")
        .returns([]);

      globalThis.PerformanceNavigation = {TYPE_BACK_FORWARD: 2};
    });

    afterEach(() => {
      getEntriesByTypeStub.restore();
      restoreOwnProperty(performance, "navigation", originalNavigation);

      restoreOwnProperty(
        globalThis,
        "PerformanceNavigation",
        originalPerformanceNavigation,
      );
    });

    it("is true for a document loaded by Back or Forward", () => {
      stubNavigationType("back_forward");
      assert.isTrue(Hologram.isBackForwardLoad());
    });

    // A link or location.assign() to the URL the tab already shows keeps the entry and its state.
    it("is false for a document loaded by a navigation", () => {
      stubNavigationType("navigate");
      assert.isFalse(Hologram.isBackForwardLoad());
    });

    it("is false for a reloaded document", () => {
      stubNavigationType("reload");
      assert.isFalse(Hologram.isBackForwardLoad());
    });

    it("goes by the navigation entry over the deprecated API", () => {
      stubNavigationType("navigate");
      performance.navigation = {type: 2};

      assert.isFalse(Hologram.isBackForwardLoad());
    });

    describe("with no navigation entry", () => {
      it("is true when the deprecated API records Back or Forward", () => {
        performance.navigation = {type: 2};
        assert.isTrue(Hologram.isBackForwardLoad());
      });

      it("is false when the deprecated API records another type", () => {
        performance.navigation = {type: 0};
        assert.isFalse(Hologram.isBackForwardLoad());
      });

      it("is false when nothing records it", () => {
        assert.isFalse(Hologram.isBackForwardLoad());
      });
    });
  });

  describe("isPageLeft()", () => {
    let originalDomEpoch, originalRegistryEpoch;

    beforeEach(() => {
      originalDomEpoch = Hologram.domEpoch;
      originalRegistryEpoch = Hologram.registryEpoch;

      Hologram.domEpoch = 3;
      Hologram.registryEpoch = 3;
    });

    afterEach(() => {
      Hologram.domEpoch = originalDomEpoch;
      Hologram.registryEpoch = originalRegistryEpoch;
    });

    it("is false for the page on screen", () => {
      assert.isFalse(Hologram.isPageLeft(3));
    });

    it("is true for a page left for another one", () => {
      Hologram.registryEpoch = 4;

      assert.isTrue(Hologram.isPageLeft(3));
    });

    it("is true for a page whose navigation failed", () => {
      Hologram.deadEpochs.add(3);

      assert.isTrue(Hologram.isPageLeft(3));
    });
  });

  describe("isDocumentSnapshotRestorable()", () => {
    const errorPageModule = Type.atom("Elixir.MyApp.ErrorPage1");
    const pageModule = Type.atom("Elixir.MyApp.Page1");

    const errorPageParams = (status) =>
      Type.map([[Type.atom("status"), Type.integer(status)]]);

    const requestedPage = {pageModule: pageModule, pageParams: Type.map()};

    const snapshot = (fields = {}) => ({
      identityTag: "1.tag-1",
      pageDigest: "page-1",
      pageModule: pageModule,
      pageParams: Type.map(),
      requestedPage: null,
      runtimeDigest: null,
      ...fields,
    });

    const errorPageSnapshot = (status) =>
      snapshot({
        pageModule: errorPageModule,
        pageParams: errorPageParams(status),
        requestedPage: requestedPage,
      });

    // A boot data field holds a term the way the server sends it: serialized, and already parsed
    // along with the rest of the block.
    const serialized = (term) =>
      JSON.parse(Serializer.serialize(term, "server"));

    const serializedPage = (module, params) => ({
      pageModule: serialized(module),
      pageParams: serialized(params),
    });

    const fieldNames = [
      "assetManifest",
      "chunksDigest",
      "csrfToken",
      "identityTag",
      "initialChunkDigests",
      "initialPageDigest",
      "instanceId",
    ];

    let originalFields;

    const removeBlock = () =>
      document
        .querySelectorAll("#hologram-boot-data")
        .forEach((block) => block.remove());

    // Makes the document one the server answered with the given page.
    const loadDocument = (pageFields) => {
      removeBlock();

      const block = document.createElement("script");
      block.type = "application/json";
      block.id = "hologram-boot-data";
      block.textContent = JSON.stringify({pageDigest: "page-1", ...pageFields});
      document.body.appendChild(block);

      Hologram.readBootData();
    };

    const loadErrorPageDocument = (status, requestedPageModule = pageModule) =>
      loadDocument({
        ...serializedPage(errorPageModule, errorPageParams(status)),
        requestedPage: serializedPage(requestedPageModule, Type.map()),
      });

    beforeEach(() => {
      IdentityTracker.init("1.tag-1");

      originalFields = Object.fromEntries(
        fieldNames.map((name) => [name, globalThis.Hologram[name]]),
      );

      loadDocument(serializedPage(pageModule, Type.map()));
    });

    afterEach(() => {
      clearIdentityTracker();
      globalThis.Hologram.config.liveReload = false;

      // With no block left, a read holds no boot data, so none leaks into a later test.
      removeBlock();
      Hologram.readBootData();

      for (const name of fieldNames) {
        globalThis.Hologram[name] = originalFields[name];
      }
    });

    it("restores a snapshot taken for the identity the document was rendered for", () => {
      assert.isTrue(Hologram.isDocumentSnapshotRestorable(snapshot(), true));
    });

    it("passes over a snapshot taken for another identity", () => {
      assert.isFalse(
        Hologram.isDocumentSnapshotRestorable(
          snapshot({identityTag: "2.tag-2"}),
          true,
        ),
      );
    });

    // Taken before snapshots were tagged, or after the identity changed under its page.
    it("passes over a snapshot with no identity tag", () => {
      const untagged = snapshot();
      delete untagged.identityTag;

      assert.isFalse(
        Hologram.isDocumentSnapshotRestorable(
          snapshot({identityTag: null}),
          true,
        ),
      );

      assert.isFalse(Hologram.isDocumentSnapshotRestorable(untagged, true));
    });

    // A reload, or a link to the URL the tab already shows, which keeps the entry and its state.
    it("passes over a snapshot when the document was not loaded by Back or Forward", () => {
      assert.isFalse(Hologram.isDocumentSnapshotRestorable(snapshot(), false));
    });

    it("passes over a missing snapshot", () => {
      assert.isFalse(Hologram.isDocumentSnapshotRestorable(null, true));
    });

    // A deploy can change any of them, and live reload doesn't run in production.
    describe("the code it was taken with", () => {
      const stamps = {
        chunksDigest: "CHUNKS1",
        dataModelBundleDigest: "MODEL1",
        pageDigest: "page-1",
        runtimeDigest: "RUNTIME1",
      };

      beforeEach(() => {
        loadDocument({
          ...serializedPage(pageModule, Type.map()),
          assetManifest: {
            "hologram/data-model.js": "/hologram/data-model-MODEL1.js",
            "hologram/runtime.js": "/hologram/runtime-RUNTIME1.js",
          },
          chunksDigest: "CHUNKS1",
        });
      });

      it("restores a snapshot taken with the document's code", () => {
        assert.isTrue(
          Hologram.isDocumentSnapshotRestorable(snapshot(stamps), true),
        );
      });

      for (const [name, fields] of [
        ["page bundle", {pageDigest: "page-0"}],
        ["runtime", {runtimeDigest: "RUNTIME0"}],
        ["data model", {dataModelBundleDigest: "MODEL0"}],
        ["chunks digest", {chunksDigest: "CHUNKS0"}],
      ]) {
        it(`passes over a snapshot taken with another ${name}`, () => {
          assert.isFalse(
            Hologram.isDocumentSnapshotRestorable(
              snapshot({...stamps, ...fields}),
              true,
            ),
          );
        });
      }

      it("passes over a snapshot with no stamps", () => {
        const unstamped = snapshot();
        delete unstamped.pageDigest;
        delete unstamped.runtimeDigest;

        assert.isFalse(Hologram.isDocumentSnapshotRestorable(unstamped, true));
      });
    });

    it("restores a snapshot taken before snapshots saved the requested page", () => {
      const oldSnapshot = snapshot();
      delete oldSnapshot.requestedPage;

      assert.isTrue(Hologram.isDocumentSnapshotRestorable(oldSnapshot, true));
    });

    it("restores an error page's snapshot into a document with that error page", () => {
      loadErrorPageDocument(404);

      assert.isTrue(
        Hologram.isDocumentSnapshotRestorable(errorPageSnapshot(404), true),
      );
    });

    it("passes over a page's snapshot when the document holds an error page in its place", () => {
      loadErrorPageDocument(404);

      assert.isFalse(Hologram.isDocumentSnapshotRestorable(snapshot(), true));
    });

    it("passes over an error page's snapshot when the document holds the requested page", () => {
      assert.isFalse(
        Hologram.isDocumentSnapshotRestorable(errorPageSnapshot(404), true),
      );
    });

    // An error page for several statuses can show something else for each.
    it("passes over an error page's snapshot when the document has that error page under another status", () => {
      loadErrorPageDocument(403);

      assert.isFalse(
        Hologram.isDocumentSnapshotRestorable(errorPageSnapshot(404), true),
      );
    });

    it("passes over an error page's snapshot when the document has that error page in place of another page", () => {
      loadErrorPageDocument(404, Type.atom("Elixir.MyApp.Page2"));

      assert.isFalse(
        Hologram.isDocumentSnapshotRestorable(errorPageSnapshot(404), true),
      );
    });

    // A page with a route that has become an error page since, or the other way around.
    it("passes over a snapshot of the document's page when only one of the two is of an error page", () => {
      const routedPageSnapshot = snapshot({
        pageModule: errorPageModule,
        pageParams: errorPageParams(404),
      });

      loadErrorPageDocument(404);

      assert.isFalse(
        Hologram.isDocumentSnapshotRestorable(routedPageSnapshot, true),
      );

      loadDocument(serializedPage(errorPageModule, errorPageParams(404)));

      assert.isFalse(
        Hologram.isDocumentSnapshotRestorable(errorPageSnapshot(404), true),
      );
    });

    it("passes over a snapshot in a document with no boot data", () => {
      removeBlock();
      Hologram.readBootData();

      assert.isFalse(Hologram.isDocumentSnapshotRestorable(snapshot(), true));
    });
  });

  describe("handleUncaughtError()", () => {
    let overlayShowStub;

    const boxedError = () =>
      new HologramBoxedError(Type.errorStruct("MyError", "my message"));

    beforeEach(() => {
      CallStack.reset();
      overlayShowStub = sinon.stub(UncaughtErrorOverlay, "show");
      globalThis.Hologram.config.errorOverlay = false;
    });

    afterEach(() => {
      overlayShowStub.restore();
      globalThis.Hologram.config.errorOverlay = false;
    });

    // The overlay reads the frames and the message off the error itself, so
    // it is handed the error rather than the report rendered from it.
    it("renders the error in the page when the overlay is enabled", () => {
      globalThis.Hologram.config.errorOverlay = true;

      const error = boxedError();

      Hologram.handleUncaughtError(error);

      sinon.assert.calledOnceWithExactly(overlayShowStub, error);
    });

    it("keeps the error out of the page when the overlay is disabled", () => {
      Hologram.handleUncaughtError(boxedError());

      sinon.assert.notCalled(overlayShowStub);
    });

    it("records the error for the feature test helpers", () => {
      Hologram.handleUncaughtError(boxedError());

      assert.deepStrictEqual(GlobalRegistry.get("lastBoxedError"), {
        module: "MyError",
        message: "my message",
      });
    });

    // Deriving here a second time would fault the same way the first one did,
    // leaving the error unreported - the very thing the reader needs to see.
    it("records an error that failed to derive its message, naming the fault", () => {
      const normalizeErrorStub = sinon
        .stub(Interpreter, "normalizeError")
        .callsFake(() => {
          throw new TypeError("my fault");
        });

      const error = new HologramBoxedError(Type.atom("badarg"));

      normalizeErrorStub.restore();

      Hologram.handleUncaughtError(error);

      assert.deepStrictEqual(GlobalRegistry.get("lastBoxedError"), {
        module: "error",
        message: ":badarg (message derivation failed: my fault)",
      });
    });

    it("ignores an error raised outside the runtime", () => {
      globalThis.Hologram.config.errorOverlay = true;

      const error = new Error("my message");

      Hologram.handleUncaughtError(error);

      assert.equal(error.message, "my message");
      sinon.assert.notCalled(overlayShowStub);
    });
  });

  describe("listenForEntryChange()", () => {
    let listener;

    beforeEach(() => {
      globalThis.navigation = {
        addEventListener: sinon.spy((_eventName, callback) => {
          listener = callback;
        }),
      };

      Hologram.pageUrl = "/url-before-the-change";
    });

    afterEach(() => {
      delete globalThis.navigation;
    });

    it("listens for changes of the entry", () => {
      Hologram.listenForEntryChange();

      sinon.assert.calledOnceWithExactly(
        globalThis.navigation.addEventListener,
        "currententrychange",
        listener,
      );
    });

    it("takes the address bar's URL on a push", () => {
      Hologram.listenForEntryChange();
      listener({navigationType: "push"});

      assert.equal(Hologram.pageUrl, ownUrl());
    });

    it("takes the address bar's URL on a replace", () => {
      Hologram.listenForEntryChange();
      listener({navigationType: "replace"});

      assert.equal(Hologram.pageUrl, ownUrl());
    });

    // The page on screen is the one being left then.
    it("keeps the page's URL when the browser goes back or forward", () => {
      Hologram.listenForEntryChange();
      listener({navigationType: "traverse"});

      assert.equal(Hologram.pageUrl, "/url-before-the-change");
    });

    it("keeps the page's URL on a replace while the browser is on another page's entry", () => {
      Hologram.isPageAtLocation = false;

      Hologram.listenForEntryChange();
      listener({navigationType: "replace"});

      assert.equal(Hologram.pageUrl, "/url-before-the-change");
    });

    // A popstate listener of the app's that runs before Hologram's can change the entry's URL.
    it("keeps the page's URL on a replace between a Back or Forward and its popstate", () => {
      Hologram.listenForEntryChange();
      listener({navigationType: "traverse"});
      listener({navigationType: "replace"});

      assert.equal(Hologram.pageUrl, "/url-before-the-change");
    });

    it("takes the address bar's URL again once the popstate has come", async () => {
      const originalHistoryId = Hologram.historyId;
      Hologram.bootState = "rendered";
      Hologram.historyId = "history-entry-change";

      try {
        Hologram.listenForEntryChange();
        listener({navigationType: "traverse"});

        // The page stays, as the entry has its id.
        await Hologram.handlePopstateEvent({state: "history-entry-change"});

        Hologram.pageUrl = "/url-before-the-change";
        listener({navigationType: "replace"});

        assert.equal(Hologram.pageUrl, ownUrl());
      } finally {
        Hologram.bootState = "pending";
        Hologram.historyId = originalHistoryId;
      }
    });

    it("does nothing in a browser without the Navigation API", () => {
      delete globalThis.navigation;

      Hologram.listenForEntryChange();

      assert.equal(Hologram.pageUrl, "/url-before-the-change");
    });
  });

  // The browser records the reload as a plain one, whose document renders the page afresh.
  describe("reloadHistoryEntry() and wasReloadedForHistoryEntry()", () => {
    let originalState, originalUrl, reloadStub;

    beforeEach(() => {
      originalState = history.state;
      originalUrl = window.location.href;
      reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");
      sessionStorage.clear();
    });

    afterEach(() => {
      reloadStub.restore();
      history.replaceState(originalState, null, originalUrl);
      sessionStorage.clear();
    });

    it("tells the next document, once, that it was reloaded into this entry", () => {
      history.replaceState("entry-1", null);

      Hologram.reloadHistoryEntry();

      sinon.assert.calledOnce(reloadStub);
      assert.isTrue(Hologram.wasReloadedForHistoryEntry());
      assert.isFalse(Hologram.wasReloadedForHistoryEntry());
    });

    it("doesn't count for another entry", () => {
      history.replaceState("entry-1", null);
      Hologram.reloadHistoryEntry();

      history.replaceState("entry-2", null);

      assert.isFalse(Hologram.wasReloadedForHistoryEntry());
    });

    // App code can push entries of its own with the id of the page's.
    it("doesn't count under another URL", () => {
      history.replaceState("entry-1", null, "/page-1");
      Hologram.reloadHistoryEntry();

      history.replaceState("entry-1", null, "/page-2");

      assert.isFalse(Hologram.wasReloadedForHistoryEntry());
    });

    it("doesn't count under another query string", () => {
      history.replaceState("entry-1", null, "/page?tab=1");
      Hologram.reloadHistoryEntry();

      history.replaceState("entry-1", null, "/page?tab=2");

      assert.isFalse(Hologram.wasReloadedForHistoryEntry());
    });

    it("notes nothing for an entry with no id", () => {
      history.replaceState(null, null);

      Hologram.reloadHistoryEntry();

      sinon.assert.calledOnce(reloadStub);
      assert.isNull(sessionStorage.getItem("hologram_history_reload"));
    });

    it("still reloads when storage is refused", () => {
      history.replaceState("entry-1", null);

      const setItemStub = sinon
        .stub(window.Storage.prototype, "setItem")
        .throws(new Error("refused"));

      try {
        Hologram.reloadHistoryEntry();
      } finally {
        setItemStub.restore();
      }

      sinon.assert.calledOnce(reloadStub);
    });
  });

  // A reloaded document keeps the history entries before it, so Back can arrive while the chunks
  // of the snapshot it is about to restore are still loading.
  describe("mountDocument()", () => {
    let mountStub;

    beforeEach(() => {
      mountStub = sinon.stub(MountGate, "mountWhenReady");
    });

    afterEach(() => {
      mountStub.restore();
      MountGate.require([]);
      MountGate.cancel();
    });

    // A page whose point is lost on the way still mounts, its rows giving way to the stored ones,
    // so only a test notices it gone.
    it("mounts the first page with the point its render read at", async () => {
      const serialized = (term) =>
        JSON.parse(Serializer.serialize(term, "server"));

      const pageModule = Type.atom("Elixir.Hologram.Test.Fixtures.FirstPage");

      const block = document.createElement("script");
      block.type = "application/json";
      block.id = "hologram-boot-data";

      block.textContent = JSON.stringify({
        actorEntityId: null,
        actorKey: null,
        componentRegistry: serialized(Type.map()),
        pageDigest: "first-page",
        pageModule: serialized(pageModule),
        pageParams: serialized(Type.map()),
        selfEchoes: serialized(Type.list()),
        subReceiptAdds: serialized(Type.list()),
        subReceiptDrops: serialized(Type.list()),
        syncCountTypes: {},
        syncCounts: {},
        syncPoint: "9007199254740993",
        syncRebuildSeq: 3,
        syncRows: {},
        syncTokensDigest: "digest-1",
      });

      document.body.appendChild(block);
      Hologram.readBootData();

      // Stopped right after the ingest, before the page is registered for the tests after.
      const ingestMountData = sinon.stub().throws(new Error("mount failed"));

      Hologram.dataLayer = {
        actorKeyChanges: () => 0,
        ingestMountData,
        reconnectIfFollowed: sinon.spy(),
      };

      try {
        Hologram.mountDocument();

        const mount = mountStub.firstCall.args[0];

        // A snapshot an earlier test restored leaves one mount reading no mount data, used up by
        // this first try when it's there.
        assert.throws(mount);

        if (ingestMountData.notCalled) {
          assert.throws(mount, "mount failed");
        }

        sinon.assert.calledOnceWithMatch(ingestMountData, {
          pageModule,
          syncPoint: "9007199254740993",
          syncRebuildSeq: 3,
          syncTokensDigest: "digest-1",
        });
      } finally {
        Hologram.isMounting = false;
        Hologram.dataLayer = null;
        block.remove();
        Hologram.readBootData();
        ComponentRegistry.clear();
        LiveReload.pageBundleDigests.delete(pageModule.value);
      }
    });
  });

  describe("restoreStartSnapshot()", () => {
    const digest = "DOCUMENTCHUNK";
    const announce = () => {
      globalThis.Hologram.pendingScripts = [
        {define: () => null, digest: digest},
      ];

      ScriptRegistry.defineLoaded({});
    };

    let pageSnapshot, requestChunksStub, restoreStub;

    beforeEach(() => {
      IdentityTracker.init("1.tag");
      pageSnapshot = {chunkDigests: [digest], url: ownUrl()};
      requestChunksStub = sinon.stub(Hologram, "requestChunks");
      restoreStub = sinon.stub(Hologram, "restoreDocumentSnapshot");
    });

    afterEach(() => {
      restoreStub.restore();
      requestChunksStub.restore();

      ScriptRegistry.statuses.clear();
      MountGate.require([]);
      MountGate.cancel();
      sessionStorage.clear();
    });

    it("restores the snapshot once its chunks are in", async () => {
      const restoring = Hologram.restoreStartSnapshot(pageSnapshot);

      sinon.assert.notCalled(restoreStub);

      announce();
      await restoring;

      sinon.assert.calledOnceWithExactly(restoreStub, pageSnapshot);
    });

    it("restores nothing when the identity changes while the chunks load", async () => {
      const restoring = Hologram.restoreStartSnapshot(pageSnapshot);

      IdentityTracker.observe("2.other");

      announce();
      await restoring;

      sinon.assert.notCalled(restoreStub);
    });

    it("restores nothing when app code changes the URL while the chunks load", async () => {
      const originalState = history.state;
      const originalUrl = window.location.href;

      try {
        const restoring = Hologram.restoreStartSnapshot(pageSnapshot);

        history.replaceState(originalState, "", "?filter=x");

        announce();
        await restoring;
      } finally {
        history.replaceState(originalState, "", originalUrl);
      }

      sinon.assert.notCalled(restoreStub);
    });

    it("restores nothing when there is no snapshot", async () => {
      await Hologram.restoreStartSnapshot(null);

      sinon.assert.notCalled(restoreStub);
    });
  });

  describe("pageSnapshotKey()", () => {
    it("is the same for the same entry and URL", () => {
      assert.equal(
        Hologram.pageSnapshotKey("entry-1", "/page?tab=1"),
        Hologram.pageSnapshotKey("entry-1", "/page?tab=1"),
      );
    });

    it("differs between entries", () => {
      assert.notEqual(
        Hologram.pageSnapshotKey("entry-1", "/page?tab=1"),
        Hologram.pageSnapshotKey("entry-2", "/page?tab=1"),
      );
    });

    it("differs between URLs", () => {
      assert.notEqual(
        Hologram.pageSnapshotKey("entry-1", "/page?tab=1"),
        Hologram.pageSnapshotKey("entry-1", "/page?tab=2"),
      );
    });

    // Names an OPFS file.
    it("is short and holds no character of the URL's own, whatever the URL", () => {
      assert.match(
        Hologram.pageSnapshotKey(
          "entry-1",
          `/page?query=${"a/".repeat(5_000)}`,
        ),
        /^hologram_page_snapshot_entry-1_[0-9a-z]{1,11}$/,
      );
    });
  });

  describe("queueActionsFromServerInits()", () => {
    const cid1 = Type.bitstring("component_1");
    const cid2 = Type.bitstring("component_2");
    const cid3 = Type.bitstring("component_3");
    const cid4 = Type.bitstring("component_4");
    const cid5 = Type.bitstring("component_5");
    const cid6 = Type.bitstring("component_6");

    const action1 = Type.actionStruct({
      name: Type.atom("action_1"),
      params: Type.map(),
      target: Type.bitstring("my_target_1"),
    });

    const action2 = Type.actionStruct({
      name: Type.atom("action_2"),
      params: Type.map([[Type.atom("my_param"), Type.integer(42)]]),
      target: Type.bitstring("my_target_2"),
    });

    const action3 = Type.actionStruct({
      name: Type.atom("action_3"),
      params: Type.map(),
      target: Type.nil(),
    });

    const action6 = Type.actionStruct({
      name: Type.atom("action_6"),
      params: Type.map(),
      target: Type.bitstring("my_target_6"),
    });

    const delayedAction = Type.actionStruct({
      name: Type.atom("delayed_action"),
      params: Type.map(),
      target: Type.nil(),
      delay: Type.integer(3000),
    });

    let entry1, entry2, entry3, entry4, entry5, entry6, delayedEntry;

    beforeEach(() => {
      ComponentRegistry.clear();
      ActionQueue.entries = [];

      entry1 = Type.map([
        [Type.atom("module"), Type.alias("Module1")],
        [Type.atom("struct"), Type.componentStruct({nextAction: action1})],
      ]);

      entry2 = Type.map([
        [Type.atom("module"), Type.alias("Module2")],
        [Type.atom("struct"), Type.componentStruct({nextAction: action2})],
      ]);

      entry3 = Type.map([
        [Type.atom("module"), Type.alias("Module3")],
        [Type.atom("struct"), Type.componentStruct({nextAction: action3})],
      ]);

      entry4 = Type.map([
        [Type.atom("module"), Type.alias("Module4")],
        [Type.atom("struct"), Type.componentStruct({nextAction: Type.nil()})],
      ]);

      entry5 = Type.map([
        [Type.atom("module"), Type.alias("Module5")],
        [Type.atom("struct"), Type.componentStruct({nextAction: Type.nil()})],
      ]);

      entry6 = Type.map([
        [Type.atom("module"), Type.alias("Module6")],
        [Type.atom("struct"), Type.componentStruct({nextAction: action6})],
      ]);

      delayedEntry = Type.map([
        [Type.atom("module"), Type.alias("DelayedModule")],
        [
          Type.atom("struct"),
          Type.componentStruct({nextAction: delayedAction}),
        ],
      ]);
    });

    // Nothing runs the queue in these tests, so what they enqueue would be ahead of the next
    // test's dispatch.
    afterEach(() => {
      ActionQueue.entries = [];
    });

    it("queues actions from all components that have next_action set", () => {
      ComponentRegistry.entries = Type.map([
        [cid1, entry1],
        [cid2, entry2],
      ]);

      Hologram.queueActionsFromServerInits();

      const queuedActions = ActionQueue.entries.map((entry) => entry.action);
      assert.equal(queuedActions.length, 2);

      assert.deepStrictEqual(queuedActions[0], action1);
      assert.deepStrictEqual(queuedActions[1], action2);
    });

    it("skips components that don't have next_action set", () => {
      ComponentRegistry.entries = Type.map([
        [cid1, entry1],
        [cid4, entry4],
        [cid2, entry2],
      ]);

      Hologram.queueActionsFromServerInits();

      const queuedActions = ActionQueue.entries.map((entry) => entry.action);
      assert.equal(queuedActions.length, 2);

      assert.deepStrictEqual(queuedActions[0], action1);
      assert.deepStrictEqual(queuedActions[1], action2);
    });

    it("handles empty component registry", () => {
      Hologram.queueActionsFromServerInits();

      const queuedActions = ActionQueue.entries.map((entry) => entry.action);
      assert.equal(queuedActions.length, 0);
    });

    it("handles component registry with only components without next_action", () => {
      ComponentRegistry.entries = Type.map([
        [cid4, entry4],
        [cid5, entry5],
      ]);

      Hologram.queueActionsFromServerInits();

      const queuedActions = ActionQueue.entries.map((entry) => entry.action);
      assert.equal(queuedActions.length, 0);
    });

    it("preserves existing target when action already has one", () => {
      ComponentRegistry.entries = Type.map([[cid1, entry1]]);

      Hologram.queueActionsFromServerInits();

      const queuedActions = ActionQueue.entries.map((entry) => entry.action);

      // Should not modify the action
      assert.deepStrictEqual(queuedActions[0], action1);

      assert.equal(ActionQueue.entries[0].epoch, Hologram.registryEpoch);
    });

    it("adds component ID as target when action has nil target", () => {
      ComponentRegistry.entries = Type.map([[cid3, entry3]]);

      Hologram.queueActionsFromServerInits();

      const queuedActions = ActionQueue.entries.map((entry) => entry.action);

      const expectedAction = Erlang_Maps["put/3"](
        Type.atom("target"),
        cid3,
        action3,
      );

      assert.deepStrictEqual(queuedActions[0], expectedAction);
    });

    it("processes components in the order they appear in the registry", () => {
      ComponentRegistry.entries = Type.map([
        [cid2, entry2],
        [cid6, entry6],
        [cid1, entry1],
      ]);

      Hologram.queueActionsFromServerInits();

      const queuedActions = ActionQueue.entries.map((entry) => entry.action);
      assert.equal(queuedActions.length, 3);

      assert.deepStrictEqual(queuedActions[0], action2);
      assert.deepStrictEqual(queuedActions[1], action6);
      assert.deepStrictEqual(queuedActions[2], action1);
    });

    it("clears next_action from the component struct in the registry after queueing", () => {
      ComponentRegistry.entries = Type.map([
        [cid1, entry1],
        [cid3, entry3],
      ]);

      Hologram.queueActionsFromServerInits();

      const struct1 = ComponentRegistry.getComponentStruct(cid1);
      const struct3 = ComponentRegistry.getComponentStruct(cid3);

      assert.deepStrictEqual(
        Erlang_Maps["get/2"](Type.atom("next_action"), struct1),
        Type.nil(),
      );

      assert.deepStrictEqual(
        Erlang_Maps["get/2"](Type.atom("next_action"), struct3),
        Type.nil(),
      );
    });

    // A delay in init/3 means "this long after the mount", and an entry runs as soon as it can.
    it("schedules a delayed action instead of queueing it", () => {
      const scheduleActionStub = sinon.stub(Hologram, "scheduleAction");

      try {
        ComponentRegistry.entries = Type.map([[cid1, delayedEntry]]);

        Hologram.queueActionsFromServerInits();

        const expectedAction = Erlang_Maps["put/3"](
          Type.atom("target"),
          cid1,
          delayedAction,
        );

        sinon.assert.calledOnceWithExactly(
          scheduleActionStub,
          expectedAction,
          Hologram.registryEpoch,
          0,
        );

        assert.deepStrictEqual(ActionQueue.entries, []);
      } finally {
        scheduleActionStub.restore();
      }
    });
  });

  describe("queueSelfEchoes()", () => {
    const action1 = Type.actionStruct({
      name: Type.atom("self_echo_a"),
      params: Type.map(),
      target: Type.bitstring("page"),
    });

    const action2 = Type.actionStruct({
      name: Type.atom("self_echo_b"),
      params: Type.map([[Type.atom("text"), Type.bitstring("hi")]]),
      target: Type.bitstring("page"),
    });

    beforeEach(() => {
      ActionQueue.entries = [];
    });

    // Nothing runs the queue in these tests, so what they enqueue would be ahead of the next
    // test's dispatch.
    afterEach(() => {
      ActionQueue.entries = [];
    });

    it("does not enqueue anything when the list is empty", () => {
      Hologram.queueSelfEchoes(Type.list([]));

      assert.deepStrictEqual(ActionQueue.entries, []);
    });

    it("enqueues each action in order, stamped with the page the registry answers for", () => {
      Hologram.queueSelfEchoes(Type.list([action1, action2]));

      assert.deepStrictEqual(ActionQueue.entries, [
        {
          action: action1,
          epoch: Hologram.registryEpoch,
          actorKeyChanges: 0,
          isPushed: false,
        },
        {
          action: action2,
          epoch: Hologram.registryEpoch,
          actorKeyChanges: 0,
          isPushed: false,
        },
      ]);
    });

    it("schedules a delayed self echo instead of queueing it", () => {
      const scheduleActionStub = sinon.stub(Hologram, "scheduleAction");

      const delayedAction = Type.actionStruct({
        name: Type.atom("delayed_self_echo"),
        params: Type.map(),
        target: Type.bitstring("page"),
        delay: Type.integer(3000),
      });

      try {
        Hologram.queueSelfEchoes(Type.list([action1, delayedAction]));

        sinon.assert.calledOnceWithExactly(
          scheduleActionStub,
          delayedAction,
          Hologram.registryEpoch,
          0,
        );

        assert.deepStrictEqual(ActionQueue.entries, [
          {
            action: action1,
            epoch: Hologram.registryEpoch,
            actorKeyChanges: 0,
            isPushed: false,
          },
        ]);
      } finally {
        scheduleActionStub.restore();
      }
    });
  });

  describe("readBootData()", () => {
    const fieldNames = [
      "assetManifest",
      "chunksDigest",
      "csrfToken",
      "identityTag",
      "initialChunkDigests",
      "initialPageDigest",
      "instanceId",
      "userSeal",
    ];

    let originalFields;

    const bootDataJson = (instanceId) =>
      JSON.stringify({
        assetManifest: {"hologram/runtime.js": "/hologram/runtime-AAAA.js"},
        chunks: ["CCCCCCCC"],
        chunksDigest: "my_chunks_digest",
        csrfToken: "my_csrf_token",
        identityTag: "my_identity_tag",
        instanceId: instanceId,
        pageDigest: "my_page_digest",
        userSeal: "my_user_seal",
      });

    const appendBlock = (instanceId, nonce = null, extraAttrs = {}) => {
      const block = document.createElement("script");
      block.type = "application/json";
      block.id = "hologram-boot-data";

      if (nonce !== null) {
        block.nonce = nonce;
      }

      for (const [name, value] of Object.entries(extraAttrs)) {
        block.setAttribute(name, value);
      }

      block.textContent = bootDataJson(instanceId);
      document.body.appendChild(block);
    };

    beforeEach(() => {
      originalFields = Object.fromEntries(
        fieldNames.map((name) => [name, globalThis.Hologram[name]]),
      );
    });

    afterEach(() => {
      document
        .querySelectorAll("#hologram-boot-data")
        .forEach((block) => block.remove());

      // With no block left, a read holds no boot data, so none leaks into a later test.
      Hologram.readBootData();

      for (const name of fieldNames) {
        globalThis.Hologram[name] = originalFields[name];
      }

      App.cspNonce = null;
    });

    it("puts the block's plain fields where the runtime reads them", () => {
      App.cspNonce = "my_nonce";
      appendBlock("my_instance_id", "my_nonce");

      Hologram.readBootData();

      assert.deepStrictEqual(globalThis.Hologram.assetManifest, {
        "hologram/runtime.js": "/hologram/runtime-AAAA.js",
      });

      assert.equal(globalThis.Hologram.chunksDigest, "my_chunks_digest");
      assert.equal(globalThis.Hologram.csrfToken, "my_csrf_token");
      assert.equal(globalThis.Hologram.identityTag, "my_identity_tag");

      assert.deepStrictEqual(globalThis.Hologram.initialChunkDigests, [
        "CCCCCCCC",
      ]);

      assert.equal(globalThis.Hologram.initialPageDigest, "my_page_digest");
      assert.equal(globalThis.Hologram.instanceId, "my_instance_id");
      assert.equal(globalThis.Hologram.userSeal, "my_user_seal");
    });

    it("passes over a block without the document's nonce in favor of the one with it", () => {
      App.cspNonce = "my_nonce";
      appendBlock("forged_instance_id", "other_nonce");
      appendBlock("my_instance_id", "my_nonce");

      Hologram.readBootData();

      assert.equal(globalThis.Hologram.instanceId, "my_instance_id");
    });

    it("passes over a block whose attributes hold an absorbed script tag", () => {
      App.cspNonce = "my_nonce";
      appendBlock("forged_instance_id", "my_nonce", {
        "data-x": '<script id="a"',
      });
      appendBlock("my_instance_id", "my_nonce");

      Hologram.readBootData();

      assert.equal(globalThis.Hologram.instanceId, "my_instance_id");
    });

    it("passes over a block whose attributes hold an absorbed style tag, whatever its case", () => {
      App.cspNonce = "my_nonce";
      appendBlock("forged_instance_id", "my_nonce", {"data-x": "<STYLE>"});
      appendBlock("my_instance_id", "my_nonce");

      Hologram.readBootData();

      assert.equal(globalThis.Hologram.instanceId, "my_instance_id");
    });

    it("throws when no block carries the document's nonce", () => {
      App.cspNonce = "my_nonce";
      appendBlock("forged_instance_id", "other_nonce");

      assert.throws(
        () => Hologram.readBootData(),
        HologramRuntimeError,
        "The page's boot data could not be read: no boot data block carries the document's nonce",
      );
    });

    it("takes the one block there is in a document without a nonce", () => {
      appendBlock("my_instance_id");

      Hologram.readBootData();

      assert.equal(globalThis.Hologram.instanceId, "my_instance_id");
    });

    it("sets nothing in a document with no block", () => {
      globalThis.Hologram.instanceId = "untouched";

      Hologram.readBootData();

      assert.equal(globalThis.Hologram.instanceId, "untouched");
    });
  });

  describe("render()", () => {
    let clock = null;

    const deferredAction1 = Type.actionStruct({
      name: Type.atom("deferred_action_1"),
      params: Type.map(),
      target: cid1,
    });

    const deferredAction2 = Type.actionStruct({
      name: Type.atom("deferred_action_2"),
      params: Type.map(),
      target: cid1,
    });

    afterEach(() => {
      clock?.restore();
      clock = null;
      ActionQueue.entries = [];
      Hologram.isMounting = false;
      Hologram.isPageShown = false;
      Hologram.isRendering = false;
      Hologram.virtualDocument = null;
      Hologram.bootState = "pending";
      Hologram.bootStateWaiters = [];
      ElementRefRegistry.clear();
      Renderer.isPageArrival = false;
      Renderer.listenerBindings = [];
      Renderer.resetFocusCandidates();
      Hologram.dataLayer = null;
      SyncStream.rowsChangedSinceRender = false;
      sinon.restore();
    });

    // The seam for a dispatch that arrives from inside the patch: a scheduled action whose timer
    // is fired by hand while the patch stub is on the stack, which is where a focusout flush
    // reaches the queue in a real page.
    const stubRender = (patchFake) => {
      clock = sinon.useFakeTimers();

      sinon.stub(Renderer, "renderPage").returns({
        sel: "html",
        data: {},
        children: [],
      });

      sinon.stub(EventListenerRegistry, "reconcile");
      sinon.stub(EventListeners, "recheckScrollEdges");
      sinon.stub(Vdom, "patchVirtualDocument").callsFake(patchFake);

      Hologram.virtualDocument = {sel: "html", data: {}, children: []};
    };

    it("marks the rows as the ones it computes the derived fields from", () => {
      stubRender(() => null);
      setDataLayer();
      SyncStream.rowsChangedSinceRender = true;

      Hologram.render();

      assert.isFalse(SyncStream.rowsChangedSinceRender);
    });

    // What a tab the server stopped shows the person is put up after the patch.
    it("tells the data layer it finished, after the patch", () => {
      const patching = sinon.stub();

      stubRender(patching);
      setDataLayer();

      const rendered = sinon.stub(Hologram.dataLayer, "rendered");

      Hologram.render();

      sinon.assert.calledOnce(rendered);
      sinon.assert.callOrder(patching, rendered);
    });

    it("tells the data layer nothing when the render raised", () => {
      stubRender(() => {
        throw new Error("template raised");
      });

      setDataLayer();

      const rendered = sinon.stub(Hologram.dataLayer, "rendered");

      assert.throws(() => Hologram.render(), "template raised");

      sinon.assert.notCalled(rendered);
    });

    // A popstate before the first render waits for the start to settle (see
    // handlePopstateEvent()).
    describe("the start's state", () => {
      const stubRenderAndPatch = () => {
        sinon.stub(Renderer, "renderPage").returns({
          sel: "html",
          data: {},
          children: [],
        });

        sinon.stub(EventListenerRegistry, "reconcile");
        sinon.stub(EventListeners, "recheckScrollEdges");
        sinon.stub(LiveReload, "removePhoenixReloader");
        sinon
          .stub(Vdom, "mirror")
          .returns({sel: "html", data: {}, children: []});

        return sinon.stub(Vdom, "patchVirtualDocument");
      };

      it("is rendered once the first render's patch is done, which calls the callbacks waiting for it with it and drops them", () => {
        const patchStub = stubRenderAndPatch();
        const waiter1 = sinon.spy();
        const waiter2 = sinon.spy();

        Hologram.bootStateWaiters = [waiter1, waiter2];

        Hologram.render();

        assert.equal(Hologram.bootState, "rendered");
        sinon.assert.calledOnceWithExactly(waiter1, "rendered");
        sinon.assert.calledOnceWithExactly(waiter2, "rendered");
        sinon.assert.callOrder(patchStub, waiter1, waiter2);
        assert.deepStrictEqual(Hologram.bootStateWaiters, []);
      });

      it("is failed when the first render raises, which calls the callbacks waiting for it with it and drops them", () => {
        stubRenderAndPatch().throws(new Error("my patch error"));
        const waiter = sinon.spy();

        Hologram.bootStateWaiters = [waiter];

        assert.throws(() => Hologram.render(), "my patch error");

        assert.equal(Hologram.bootState, "failed");
        sinon.assert.calledOnceWithExactly(waiter, "failed");
        assert.deepStrictEqual(Hologram.bootStateWaiters, []);
      });

      it("stays rendered when a later render raises", () => {
        stubRenderAndPatch().throws(new Error("my patch error"));

        Hologram.bootState = "rendered";
        Hologram.virtualDocument = {sel: "html", data: {}, children: []};

        assert.throws(() => Hologram.render(), "my patch error");

        assert.equal(Hologram.bootState, "rendered");
      });

      it("moves from failed to rendered when a later render finishes", () => {
        stubRenderAndPatch();

        Hologram.bootState = "failed";
        Hologram.virtualDocument = {sel: "html", data: {}, children: []};

        Hologram.render();

        assert.equal(Hologram.bootState, "rendered");
      });
    });

    describe("Phoenix's live reload iframe", () => {
      const stubFirstRender = () => {
        sinon.stub(Renderer, "renderPage").returns({
          sel: "html",
          data: {},
          children: [],
        });

        sinon.stub(EventListenerRegistry, "reconcile");
        sinon.stub(EventListeners, "recheckScrollEdges");
        sinon.stub(Vdom, "patchVirtualDocument");

        return {
          mirrorStub: sinon
            .stub(Vdom, "mirror")
            .returns({sel: "html", data: {}, children: []}),
          removeStub: sinon.stub(LiveReload, "removePhoenixReloader"),
        };
      };

      it("is removed before the first render mirrors the page", () => {
        const {mirrorStub, removeStub} = stubFirstRender();

        Hologram.render();

        sinon.assert.calledOnce(removeStub);
        sinon.assert.callOrder(removeStub, mirrorStub);
      });

      it("is not looked for again by a later render", () => {
        const {removeStub} = stubFirstRender();
        Hologram.virtualDocument = {sel: "html", data: {}, children: []};

        Hologram.render();

        sinon.assert.notCalled(removeStub);
      });
    });

    describe("the runtime's first-load nodes", () => {
      const fieldNames = [
        "assetManifest",
        "initialChunkDigests",
        "initialPageDigest",
      ];

      let originalFields;

      const appendBlock = (instanceId, nonce) => {
        const block = document.createElement("script");
        block.type = "application/json";
        block.id = "hologram-boot-data";
        block.nonce = nonce;

        block.textContent = JSON.stringify({
          assetManifest: {"hologram/runtime.js": "/hologram/runtime-AAAA.js"},
          chunks: ["CCCCCCCC"],
          instanceId: instanceId,
          pageDigest: "my_page_digest",
        });

        document.body.appendChild(block);

        return block;
      };

      const appendScript = (parent, src) => {
        const script = document.createElement("script");
        script.setAttribute("src", src);
        parent.appendChild(script);

        return script;
      };

      const nameInitialScripts = () => {
        globalThis.Hologram.assetManifest = {
          "hologram/runtime.js": "/hologram/runtime-AAAA.js",
        };

        globalThis.Hologram.initialChunkDigests = ["CCCCCCCC", "DDDDDDDD"];
        globalThis.Hologram.initialPageDigest = "my_page_digest";
      };

      const stubFirstRender = () => {
        sinon.stub(Renderer, "renderPage").returns({
          sel: "html",
          data: {},
          children: [],
        });

        sinon.stub(EventListenerRegistry, "reconcile");
        sinon.stub(EventListeners, "recheckScrollEdges");
        sinon.stub(Vdom, "patchVirtualDocument");

        return sinon
          .stub(Vdom, "mirror")
          .returns({sel: "html", data: {}, children: []});
      };

      beforeEach(() => {
        originalFields = Object.fromEntries(
          fieldNames.map((name) => [name, globalThis.Hologram[name]]),
        );
      });

      afterEach(() => {
        document
          .querySelectorAll("#hologram-boot-data, script[src]")
          .forEach((element) => element.remove());

        // With no block left, a read holds no boot data, so none leaks into a later test.
        Hologram.readBootData();

        for (const name of fieldNames) {
          globalThis.Hologram[name] = originalFields[name];
        }

        App.cspNonce = null;
        Hologram.isServedStateMounted = false;
      });

      it("removes the runtime, chunk and page bundle scripts by their exact paths, in head and body, before the mirror", () => {
        nameInitialScripts();

        const scripts = [
          appendScript(document.head, "/hologram/runtime-AAAA.js"),
          appendScript(document.head, "/hologram/chunk-CCCCCCCC.js"),
          appendScript(document.body, "/hologram/chunk-DDDDDDDD.js"),
          appendScript(
            document.body,
            "/hologram/page-MyPage-my_page_digest.js",
          ),
        ];

        const mirrorStub = stubFirstRender();

        mirrorStub.callsFake(() => {
          assert.isTrue(scripts.every((script) => !script.isConnected));
          return {sel: "html", data: {}, children: []};
        });

        Hologram.render();

        sinon.assert.calledOnce(mirrorStub);
      });

      it("leaves other scripts alone", () => {
        nameInitialScripts();

        const scripts = [
          appendScript(document.head, "/assets/app.js"),
          appendScript(document.head, "/hologram/runtime-BBBB.js"),
          appendScript(document.head, "/hologram/chunk-EEEEEEEE.js"),
          appendScript(document.body, "/hologram/page-MyPage-other_digest.js"),
          appendScript(document.body, "/cdn/page-MyPage-my_page_digest.js"),
          appendScript(
            document.body,
            "https://example.com/hologram/runtime-AAAA.js",
          ),
        ];

        stubFirstRender();

        Hologram.render();

        assert.isTrue(scripts.every((script) => script.isConnected));
      });

      it("removes the boot data block that was read and leaves a block without the document's nonce", () => {
        App.cspNonce = "my_nonce";
        const forgedBlock = appendBlock("forged_instance_id", "other_nonce");
        const block = appendBlock("my_instance_id", "my_nonce");

        Hologram.readBootData();
        // The block carries no mount data, so the page mounted with the state it was served with.
        Hologram.isServedStateMounted = true;
        stubFirstRender();

        Hologram.render();

        assert.isFalse(block.isConnected);
        assert.isTrue(forgedBlock.isConnected);
      });

      it("removes nothing when the document names none", () => {
        const scripts = [
          appendScript(document.head, "/hologram/runtime-AAAA.js"),
          appendScript(document.head, "/hologram/chunk-CCCCCCCC.js"),
          appendScript(
            document.body,
            "/hologram/page-MyPage-my_page_digest.js",
          ),
        ];

        stubFirstRender();

        Hologram.render();

        assert.isTrue(scripts.every((script) => script.isConnected));
      });

      it("are not looked for again by a later render", () => {
        App.cspNonce = "my_nonce";
        const block = appendBlock("my_instance_id", "my_nonce");

        Hologram.readBootData();
        nameInitialScripts();

        const scripts = [
          appendScript(document.head, "/hologram/runtime-AAAA.js"),
          appendScript(document.head, "/hologram/chunk-CCCCCCCC.js"),
          appendScript(
            document.body,
            "/hologram/page-MyPage-my_page_digest.js",
          ),
        ];

        stubFirstRender();
        Hologram.virtualDocument = {sel: "html", data: {}, children: []};

        Hologram.render();

        assert.isTrue(block.isConnected);
        assert.isTrue(scripts.every((script) => script.isConnected));
      });
    });

    describe("the state the document was served with", () => {
      const fieldNames = [
        "assetManifest",
        "csrfToken",
        "identityTag",
        "initialChunkDigests",
        "initialPageDigest",
        "instanceId",
      ];

      const serialized = (term) =>
        JSON.parse(Serializer.serialize(term, "server"));

      const servedPageModule = Type.atom("Elixir.MyServedPage");
      const servedPageParams = Type.map([[Type.atom("id"), Type.integer(1)]]);

      const servedRegistry = Type.map([
        [
          Type.bitstring("page"),
          Type.map([
            [Type.atom("module"), servedPageModule],
            [
              Type.atom("struct"),
              Type.componentStruct({
                state: Type.map([[Type.atom("theme"), Type.atom("light")]]),
              }),
            ],
          ]),
        ],
      ]);

      const mountedRegistry = Type.map([
        [
          Type.bitstring("page"),
          Type.map([
            [Type.atom("module"), servedPageModule],
            [
              Type.atom("struct"),
              Type.componentStruct({
                state: Type.map([[Type.atom("theme"), Type.atom("dark")]]),
              }),
            ],
          ]),
        ],
      ]);

      const servedVirtualDocument = {
        sel: "html",
        data: {attrs: {class: "light"}},
        children: [],
      };

      const mountedVirtualDocument = {
        sel: "html",
        data: {attrs: {class: "dark"}},
        children: [],
      };

      const mirroredVirtualDocument = {sel: "html", data: {}, children: []};

      let block, originalFields, registriesRendered;

      const isServedPageModule = (pageModule) =>
        pageModule?.value === servedPageModule.value;

      const stubFirstRender = () => {
        const renderPageStub = sinon
          .stub(Renderer, "renderPage")
          .callsFake((pageModule) => {
            registriesRendered.push(ComponentRegistry.entries);

            return isServedPageModule(pageModule)
              ? servedVirtualDocument
              : mountedVirtualDocument;
          });

        sinon.stub(EventListenerRegistry, "reconcile");
        sinon.stub(EventListeners, "recheckScrollEdges");

        return {
          mirrorStub: sinon
            .stub(Vdom, "mirror")
            .returns(mirroredVirtualDocument),
          patchStub: sinon.stub(Vdom, "patchVirtualDocument"),
          renderPageStub,
        };
      };

      beforeEach(() => {
        originalFields = Object.fromEntries(
          fieldNames.map((name) => [name, globalThis.Hologram[name]]),
        );

        block = document.createElement("script");
        block.type = "application/json";
        block.id = "hologram-boot-data";

        block.textContent = JSON.stringify({
          assetManifest: {},
          chunks: [],
          componentRegistry: serialized(servedRegistry),
          csrfToken: "my_csrf_token",
          identityTag: "my_identity_tag",
          instanceId: "my_instance_id",
          pageDigest: "my_page_digest",
          pageModule: serialized(servedPageModule),
          pageParams: serialized(servedPageParams),
          selfEchoes: serialized(Type.list()),
          subReceiptAdds: serialized(Type.list()),
          subReceiptDrops: serialized(Type.list()),
        });

        document.body.appendChild(block);

        Hologram.readBootData();

        ComponentRegistry.entries = mountedRegistry;
        Hologram.isServedStateMounted = false;
        registriesRendered = [];
      });

      afterEach(() => {
        block.remove();

        // With no block left, a read holds no boot data, so none leaks into a later test.
        Hologram.readBootData();

        for (const name of fieldNames) {
          globalThis.Hologram[name] = originalFields[name];
        }

        ComponentRegistry.clear();
        Hologram.isServedStateMounted = false;
      });

      it("is rendered for the mirror when the page mounted with other state, and the patch goes from there to the mounted state's render", () => {
        const {mirrorStub, patchStub, renderPageStub} = stubFirstRender();

        Hologram.render();

        sinon.assert.calledTwice(renderPageStub);

        const [pageModule, pageParams] = renderPageStub.firstCall.args;
        assert.isTrue(isServedPageModule(pageModule));
        assert.deepStrictEqual(pageParams, servedPageParams);
        assert.deepStrictEqual(registriesRendered[0], servedRegistry);
        assert.strictEqual(registriesRendered[1], mountedRegistry);

        sinon.assert.calledOnceWithExactly(
          mirrorStub,
          servedVirtualDocument,
          document.documentElement,
        );

        sinon.assert.calledOnceWithExactly(
          patchStub,
          mirroredVirtualDocument,
          mountedVirtualDocument,
        );

        assert.strictEqual(ComponentRegistry.entries, mountedRegistry);
      });

      it("puts the mounted registry back when its render raises", () => {
        const {renderPageStub} = stubFirstRender();
        const error = new Error("my error");

        renderPageStub.callsFake(() => {
          throw error;
        });

        assert.throws(() => Hologram.render(), error);
        assert.strictEqual(ComponentRegistry.entries, mountedRegistry);
      });

      it("is not rendered when the page mounted with it", () => {
        const {mirrorStub, renderPageStub} = stubFirstRender();
        Hologram.isServedStateMounted = true;

        Hologram.render();

        sinon.assert.calledOnce(renderPageStub);

        sinon.assert.calledOnceWithExactly(
          mirrorStub,
          mountedVirtualDocument,
          document.documentElement,
        );
      });

      it("is not rendered when the document has no boot data", () => {
        block.remove();
        Hologram.readBootData();

        const {mirrorStub, renderPageStub} = stubFirstRender();

        Hologram.render();

        sinon.assert.calledOnce(renderPageStub);

        sinon.assert.calledOnceWithExactly(
          mirrorStub,
          mountedVirtualDocument,
          document.documentElement,
        );
      });

      it("is not rendered by a later render", () => {
        const {mirrorStub, renderPageStub} = stubFirstRender();
        Hologram.virtualDocument = {sel: "html", data: {}, children: []};

        Hologram.render();

        sinon.assert.calledOnce(renderPageStub);
        sinon.assert.notCalled(mirrorStub);
      });
    });

    it("reconciles the global, drag and resolved observer bindings collected during the render", () => {
      const listenerBindings = [
        {target: window, eventName: "keydown", handler: () => {}},
      ];

      const dragBinding = {
        target: {},
        key: "capture:dragover",
        attach: () => {},
        handler: () => {},
      };

      const reachBinding = {
        target: {},
        key: "scroll-edge:bottom",
        attach: () => {},
        handler: () => {},
      };

      // renderPage() collects the page's <window>/<document> bindings into Renderer.listenerBindings.
      sinon.stub(Renderer, "renderPage").callsFake(() => {
        Renderer.listenerBindings = listenerBindings;
        return {sel: "html", data: {}, children: []};
      });

      // Drag and observer bindings are resolved from their patched elements right before
      // reconciliation.
      sinon.stub(Renderer, "resolveDragBindings").returns([dragBinding]);
      sinon.stub(Renderer, "resolveReachBindings").returns([reachBinding]);

      sinon.stub(Vdom, "patchVirtualDocument");
      const reconcileStub = sinon.stub(EventListenerRegistry, "reconcile");
      const recheckStub = sinon.stub(EventListeners, "recheckScrollEdges");

      Hologram.render();

      sinon.assert.calledOnceWithExactly(reconcileStub, [
        dragBinding,
        ...listenerBindings,
        reachBinding,
      ]);

      // Reach listeners persist, so each is rechecked after reconcile to re-sync and auto-fill.
      sinon.assert.calledOnce(recheckStub);
      sinon.assert.callOrder(reconcileStub, recheckStub);
    });

    describe("element refs", () => {
      it("hold the elements the render put under them once the DOM is patched", () => {
        const elementsByRef = new Map([
          [
            Type.encodeMapKey(Type.atom("search")),
            document.createElement("div"),
          ],
        ]);

        sinon.stub(Renderer, "renderPage").returns({
          sel: "html",
          data: {},
          children: [],
        });

        const patchStub = sinon.stub(Vdom, "patchVirtualDocument");
        sinon.stub(EventListenerRegistry, "reconcile");
        sinon.stub(EventListeners, "recheckScrollEdges");

        const resolveStub = sinon
          .stub(Renderer, "resolveRefBindings")
          .returns(elementsByRef);

        const pageModule = Type.alias("MyPage");
        sinon.stub(Hologram, "pageModule").returns(pageModule);

        Hologram.virtualDocument = {sel: "html", data: {}, children: []};

        Hologram.render();

        sinon.assert.callOrder(patchStub, resolveStub);
        assert.strictEqual(ElementRefRegistry.elements, elementsByRef);
        assert.strictEqual(ElementRefRegistry.pageModule, pageModule);
      });

      it("keep the last finished render's elements when a render raises", () => {
        const elementsByRef = new Map([
          [
            Type.encodeMapKey(Type.atom("search")),
            document.createElement("div"),
          ],
        ]);

        const pageModule = Type.alias("MyPage");

        ElementRefRegistry.replace(elementsByRef, pageModule);

        sinon.stub(Renderer, "renderPage").throws(new Error("render failed"));

        assert.throws(() => Hologram.render(), "render failed");

        assert.strictEqual(ElementRefRegistry.elements, elementsByRef);
        assert.strictEqual(ElementRefRegistry.pageModule, pageModule);
      });
    });

    // A full document load has no previous render to diff against, only the page the server sent,
    // so the old side is this render mirrored onto it. Reading the page into a vdom of its own
    // instead would describe it in terms the render never uses, and every node would be rebuilt.
    it("seeds the first render by mirroring it onto the page the server sent", () => {
      const renderedVirtualDocument = {sel: "html", data: {}, children: []};
      const mirroredVirtualDocument = {sel: "html", data: {}, children: []};

      sinon.stub(Renderer, "renderPage").returns(renderedVirtualDocument);
      const mirrorStub = sinon
        .stub(Vdom, "mirror")
        .returns(mirroredVirtualDocument);
      const patchStub = sinon.stub(Vdom, "patchVirtualDocument");

      Hologram.virtualDocument = null;

      Hologram.render();

      sinon.assert.calledOnceWithExactly(
        mirrorStub,
        renderedVirtualDocument,
        document.documentElement,
      );

      sinon.assert.calledOnceWithExactly(
        patchStub,
        mirroredVirtualDocument,
        renderedVirtualDocument,
      );
    });

    it("leaves a render that has a previous one to diff against alone", () => {
      const previousVirtualDocument = {sel: "html", data: {}, children: []};
      const renderedVirtualDocument = {sel: "html", data: {}, children: []};

      sinon.stub(Renderer, "renderPage").returns(renderedVirtualDocument);
      const mirrorStub = sinon.stub(Vdom, "mirror");
      const patchStub = sinon.stub(Vdom, "patchVirtualDocument");

      Hologram.virtualDocument = previousVirtualDocument;

      Hologram.render();

      sinon.assert.notCalled(mirrorStub);

      sinon.assert.calledOnceWithExactly(
        patchStub,
        previousVirtualDocument,
        renderedVirtualDocument,
      );
    });

    describe("focus", () => {
      const renderedVirtualDocument = {sel: "html", data: {}, children: []};

      let patchStub, resetStub, settleStub;

      beforeEach(() => {
        sinon.stub(Renderer, "renderPage").returns(renderedVirtualDocument);
        sinon.stub(EventListenerRegistry, "reconcile");
        sinon.stub(EventListeners, "recheckScrollEdges");

        patchStub = sinon.stub(Vdom, "patchVirtualDocument");
        resetStub = sinon.stub(Renderer, "resetFocusCandidates");
        settleStub = sinon.stub(Renderer, "settleFocus");

        Hologram.virtualDocument = {sel: "html", data: {}, children: []};
      });

      it("resets the candidates before the patch and settles them after it", () => {
        Hologram.render();

        sinon.assert.callOrder(resetStub, patchStub, settleStub);
        sinon.assert.calledOnceWithExactly(settleStub, false);
      });

      it("settles nothing on the boot render", () => {
        sinon
          .stub(Vdom, "mirror")
          .returns({sel: "html", data: {}, children: []});
        Hologram.virtualDocument = null;

        Hologram.render();

        sinon.assert.calledOnceWithExactly(settleStub, true);
      });

      // The focus and blur events a settled focus fires dispatch into the queue, which has to
      // hold them until the render is done, the way it holds a focusout the patch causes.
      it("settles focus while the render flag is still set", () => {
        let isRenderingDuringSettle = null;

        settleStub.callsFake(() => {
          isRenderingDuringSettle = Hologram.isRendering;
        });

        Hologram.render();

        assert.isTrue(isRenderingDuringSettle);
      });

      // A history restore has no interim patch: the left page stays up until this render, so
      // this render is where the page appears.
      it("patches a mount with no page shown before it as a page arrival", () => {
        let isPageArrivalDuringPatch = null;

        patchStub.callsFake(() => {
          isPageArrivalDuringPatch = Renderer.isPageArrival;
          return Hologram.virtualDocument;
        });

        Hologram.isMounting = true;

        Hologram.render();

        assert.isTrue(isPageArrivalDuringPatch);
      });

      // The interim patch of the navigation put the page on screen and settled its focus.
      it("patches a mount after a shown page as an ordinary render", () => {
        let isPageArrivalDuringPatch = null;

        patchStub.callsFake(() => {
          isPageArrivalDuringPatch = Renderer.isPageArrival;
          return Hologram.virtualDocument;
        });

        Hologram.isMounting = true;
        Hologram.isPageShown = true;

        Hologram.render();

        assert.isFalse(isPageArrivalDuringPatch);
      });

      it("patches the boot render as an ordinary render", () => {
        let isPageArrivalDuringPatch = null;

        sinon
          .stub(Vdom, "mirror")
          .returns({sel: "html", data: {}, children: []});
        Hologram.virtualDocument = null;

        patchStub.callsFake(() => {
          isPageArrivalDuringPatch = Renderer.isPageArrival;
          return {sel: "html", data: {}, children: []};
        });

        Hologram.isMounting = true;

        Hologram.render();

        assert.isFalse(isPageArrivalDuringPatch);
      });

      it("patches a render that is no mount as an ordinary render", () => {
        let isPageArrivalDuringPatch = null;

        patchStub.callsFake(() => {
          isPageArrivalDuringPatch = Renderer.isPageArrival;
          return Hologram.virtualDocument;
        });

        Hologram.render();

        assert.isFalse(isPageArrivalDuringPatch);
      });
    });

    // A dispatch arriving while the flag is set has to wait for the render to finish, so the flag
    // has to be set for the whole of the render and cleared by the time it returns.
    it("marks itself as running while it patches", () => {
      const renderedVirtualDocument = {sel: "html", data: {}, children: []};

      sinon.stub(Renderer, "renderPage").returns(renderedVirtualDocument);
      sinon.stub(EventListenerRegistry, "reconcile");
      sinon.stub(EventListeners, "recheckScrollEdges");

      let isRenderingDuringPatch = null;

      sinon.stub(Vdom, "patchVirtualDocument").callsFake(() => {
        isRenderingDuringPatch = Hologram.isRendering;
      });

      Hologram.virtualDocument = {sel: "html", data: {}, children: []};

      Hologram.render();

      assert.isTrue(isRenderingDuringPatch);
      assert.isFalse(Hologram.isRendering);
    });

    // A page's template expressions are app code and can raise. A render that died with the flag
    // still set would leave every dispatch after it waiting for a render that had already ended.
    it("stops marking itself as running when the render raises", () => {
      sinon.stub(Renderer, "renderPage").throws(new Error("render failed"));

      assert.throws(() => Hologram.render(), Error, "render failed");

      assert.isFalse(Hologram.isRendering);
    });

    // An undelayed dispatch settles synchronously, so one arriving from inside the patch would
    // otherwise run there and render into the tree the patch is walking.
    it("holds a dispatch that arrives while it is running, and runs it once it is done", () => {
      const calls = [];

      sinon
        .stub(Hologram, "executeAction")
        .callsFake(() => calls.push("execute action"));

      stubRender(() => {
        Hologram.scheduleAction(deferredAction1);
        clock.tick(0);
        calls.push("finish patch");
      });

      Hologram.render();

      assert.deepStrictEqual(calls, ["finish patch", "execute action"]);
    });

    it("runs waiting dispatches in the order they arrived", () => {
      const executeActionStub = sinon.stub(Hologram, "executeAction");

      stubRender(() => {
        Hologram.scheduleAction(deferredAction1);
        Hologram.scheduleAction(deferredAction2);
        clock.tick(0);
      });

      Hologram.render();

      sinon.assert.calledTwice(executeActionStub);

      assert.deepStrictEqual(executeActionStub.getCall(0).args, [
        deferredAction1,
        0,
        0,
      ]);

      assert.deepStrictEqual(executeActionStub.getCall(1).args, [
        deferredAction2,
        0,
        0,
      ]);
    });

    // A single focusout flushes every pending slot on the element at once, so a queue of several
    // is the ordinary case and they have nothing to do with one another - the same bargain the
    // debouncer makes with the callbacks it flushes.
    it("delivers every waiting dispatch when one of them raises, and raises the first error", () => {
      const executed = [];

      sinon.stub(Hologram, "executeAction").callsFake((action) => {
        executed.push(action);

        if (action === deferredAction1) {
          throw new Error("action failed");
        }
      });

      stubRender(() => {
        Hologram.scheduleAction(deferredAction1);
        Hologram.scheduleAction(deferredAction2);
        clock.tick(0);
      });

      assert.throws(() => Hologram.render(), Error, "action failed");

      assert.deepStrictEqual(executed, [deferredAction1, deferredAction2]);
    });

    // A render that raised left the DOM and the virtual document describing different pages, so
    // running the queue against that repairs nothing. It waits for a render that finishes.
    it("keeps a waiting dispatch when the render raises, and runs it on the next render", () => {
      const executeActionStub = sinon.stub(Hologram, "executeAction");

      let patchCount = 0;

      stubRender(() => {
        patchCount += 1;

        if (patchCount === 1) {
          Hologram.scheduleAction(deferredAction1);
          clock.tick(0);
        }
      });

      let reconcileCount = 0;

      // The reconcile runs after the patch, so the dispatch is already held when this raises.
      EventListenerRegistry.reconcile.callsFake(() => {
        reconcileCount += 1;

        if (reconcileCount === 1) {
          throw new Error("reconcile failed");
        }
      });

      assert.throws(() => Hologram.render(), Error, "reconcile failed");

      sinon.assert.notCalled(executeActionStub);

      Hologram.render();

      sinon.assert.calledOnceWithExactly(
        executeActionStub,
        deferredAction1,
        0,
        0,
      );
    });
  });

  describe("requestChunks()", () => {
    const chunkScripts = () =>
      Array.from(
        document.head.querySelectorAll("script[src^='/hologram/chunk-']"),
      );

    afterEach(() => {
      chunkScripts().forEach((script) => script.remove());
      ScriptRegistry.statuses.clear();
    });

    it("fetches each chunk from the path its digest names", () => {
      Hologram.requestChunks(["AAAAAAAA", "BBBBBBBB"]);

      assert.deepStrictEqual(
        chunkScripts().map((script) => script.getAttribute("src")),
        ["/hologram/chunk-AAAAAAAA.js", "/hologram/chunk-BBBBBBBB.js"],
      );

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "requested"],
        ["BBBBBBBB", "requested"],
      ]);
    });

    it("passes over a chunk the tab has", () => {
      ScriptRegistry.statuses.set("AAAAAAAA", "loaded");

      Hologram.requestChunks(["AAAAAAAA"]);

      assert.deepStrictEqual(chunkScripts(), []);
    });

    it("raises when a chunk fails to load", () => {
      Hologram.requestChunks(["AAAAAAAA"]);

      const [script] = chunkScripts();

      assertRaisedLater(
        () => script.onerror(),
        HologramRuntimeError,
        "Failed to load script: /hologram/chunk-AAAAAAAA.js",
      );

      assert.equal(ScriptRegistry.statuses.get("AAAAAAAA"), "failed");
    });
  });

  describe("restoreDocumentSnapshot()", () => {
    const pageModule = Type.atom(
      "Elixir.Hologram.Test.Fixtures.RestoredIntoDocument",
    );

    const pageSnapshot = {
      chunkDigests: [],
      componentRegistryEntries: Type.map(),
      identityPeriod: null,
      instanceId: "restored-instance",
      pageModule: pageModule,
      pageParams: Type.map(),
      scrollPosition: [0, 0],
      subscriptionReceipts: [],
    };

    const syncRows = {
      put_entity: {"App.User": [{id: "user-1", email: "user@example.com"}]},
    };

    // A read of a block holding none of them sets them to undefined.
    const bootFieldNames = [
      "assetManifest",
      "csrfToken",
      "identityTag",
      "initialChunkDigests",
      "initialPageDigest",
      "instanceId",
      "replicaId",
      "replicaToken",
    ];

    let ingestMountDataSpy, instanceId, originalBootFields, restoreAnswersSpy;

    beforeEach(() => {
      instanceId = App.instanceId;
      IdentityTracker.init("1.tag-1");

      originalBootFields = Object.fromEntries(
        bootFieldNames.map((name) => [name, globalThis.Hologram[name]]),
      );

      const block = document.createElement("script");
      block.type = "application/json";
      block.id = "hologram-boot-data";

      block.textContent = JSON.stringify({
        actorEntityId: "02x9QDX4pOzriCIlt0xKjn",
        actorKey: "02x9QDX4pOzriCIlt0xKjn",
        syncCountTypes: {"App.Page/total/": ["App.Task"]},
        syncCounts: {"App.Page/total/": 3},
        syncLazyKeys: {'{"entity":"App.Task"}': []},
        syncPoint: "9007199254740993",
        syncRebuildSeq: 3,
        syncRows: syncRows,
        syncTokensDigest: "digest-1",
      });

      document.body.appendChild(block);
      Hologram.readBootData();

      ingestMountDataSpy = sinon.spy();
      restoreAnswersSpy = sinon.spy();

      Hologram.dataLayer = {
        actorKeyChanges: () => 0,
        ingestMountData: ingestMountDataSpy,
        restoreAnswers: restoreAnswersSpy,
      };
    });

    afterEach(() => {
      Hologram.dataLayer = null;

      document
        .querySelectorAll("#hologram-boot-data")
        .forEach((block) => block.remove());

      // With no block left, a read holds no boot data, so none leaks into a later test.
      Hologram.readBootData();

      for (const name of bootFieldNames) {
        globalThis.Hologram[name] = originalBootFields[name];
      }

      clearIdentityTracker();
      ComponentRegistry.clear();
      LiveReload.pageBundleDigests.delete(pageModule.value);
      App.instanceId = instanceId;
      Hologram.domEpoch = 0;
      Hologram.registryEpoch = 0;
    });

    it("restores the snapshot's state", () => {
      Hologram.restoreDocumentSnapshot(pageSnapshot);

      assert.strictEqual(App.instanceId, "restored-instance");
      assert.strictEqual(Hologram.registryEpoch, 1);
    });

    // The mount after a restore reads no mount data, and a new document's database holds neither
    // who the document was rendered for, the rows its render read, nor the point it read them at
    // and the digest of the sync tokens it was read under.
    it("hands the data layer the document's own actor, rows and point", () => {
      Hologram.restoreDocumentSnapshot(pageSnapshot);

      sinon.assert.calledOnceWithExactly(ingestMountDataSpy, {
        actorEntityId: "02x9QDX4pOzriCIlt0xKjn",
        actorKey: "02x9QDX4pOzriCIlt0xKjn",
        identityPeriod: IdentityTracker.documentPeriod,
        syncCountTypes: {"App.Page/total/": ["App.Task"]},
        syncCounts: {"App.Page/total/": 3},
        syncLazyKeys: {'{"entity":"App.Task"}': []},
        syncPoint: "9007199254740993",
        syncRebuildSeq: 3,
        syncRows: syncRows,
        syncTokensDigest: "digest-1",
      });
    });

    // The ingest lets go of the answers kept, so the snapshot's have to come after it.
    it("hands the data layer the answers the snapshot saved after them", () => {
      const lazyAnswers = [["c1/App.Page/total", {count: 3, key: "{}"}]];

      globalThis.Hologram.initialPageDigest = "PAGE1";

      Hologram.restoreDocumentSnapshot({
        ...pageSnapshot,
        lazyAnswers,
        pageDigest: "PAGE1",
        runtimeDigest: null,
      });

      sinon.assert.calledOnceWithExactly(restoreAnswersSpy, lazyAnswers);
      assert.isTrue(ingestMountDataSpy.calledBefore(restoreAnswersSpy));
    });

    it("hands the data layer no answers another build's page saved", () => {
      globalThis.Hologram.initialPageDigest = "PAGE1";

      Hologram.restoreDocumentSnapshot({
        ...pageSnapshot,
        lazyAnswers: [["c1/App.Page/total", {count: 3, key: "{}"}]],
        pageDigest: "PAGE0",
        runtimeDigest: null,
      });

      sinon.assert.calledOnceWithExactly(restoreAnswersSpy, []);
    });

    it("restores a page whose build has no data layer", () => {
      Hologram.dataLayer = null;

      assert.doesNotThrow(() => Hologram.restoreDocumentSnapshot(pageSnapshot));
    });
  });

  // jsdom has no OPFS, so the tables go through session storage.
  describe("restoreEts()", () => {
    const tables = {my_table: Type.atom("my_value")};

    const store = (record) =>
      sessionStorage.setItem(
        "hologram_ets",
        Serializer.serialize(record, "client"),
      );

    beforeEach(() => {
      IdentityTracker.init("1.tag-1");
      ERTS.ets = {};
    });

    afterEach(() => {
      clearIdentityTracker();
      ERTS.ets = {};
      sessionStorage.clear();
    });

    it("takes in tables stored for the identity the document was rendered for", async () => {
      store({identityTag: "1.tag-1", tables: tables});

      await Hologram.restoreEts();

      assert.deepStrictEqual(ERTS.ets, tables);
    });

    // They can hold another user's data.
    it("leaves the tables empty when they were stored for another identity", async () => {
      store({identityTag: "2.tag-2", tables: tables});

      await Hologram.restoreEts();

      assert.deepStrictEqual(ERTS.ets, {});
    });

    // Stored after the identity changed under them, so they can hold what two identities put in
    // them.
    it("leaves the tables empty when they were stored with no identity tag", async () => {
      store({identityTag: null, tables: tables});

      await Hologram.restoreEts();

      assert.deepStrictEqual(ERTS.ets, {});
    });

    it("leaves the tables empty when they were stored before stored tables were tagged", async () => {
      store(tables);

      await Hologram.restoreEts();

      assert.deepStrictEqual(ERTS.ets, {});
    });
  });

  describe("run()", () => {
    const errorPageModule = Type.atom(
      "Elixir.Hologram.Test.Fixtures.DocumentErrorPage",
    );

    const errorPageParams = Type.map([
      [Type.atom("status"), Type.integer(500)],
    ]);

    const requestedPage = {
      pageModule: Type.atom("Elixir.Hologram.Test.Fixtures.RaisingPage"),
      pageParams: Type.map(),
    };

    const serialized = (term) =>
      JSON.parse(Serializer.serialize(term, "server"));

    const bootData = {
      assetManifest: {},
      chunks: [],
      componentRegistry: serialized(Type.map()),
      csrfToken: "my_csrf_token",
      identityTag: "1.tag-1",
      instanceId: "my_instance_id",
      pageDigest: "document-error-page",
      pageModule: serialized(errorPageModule),
      pageParams: serialized(errorPageParams),
      requestedPage: {
        pageModule: serialized(requestedPage.pageModule),
        pageParams: serialized(requestedPage.pageParams),
      },
      selfEchoes: serialized(Type.list()),
      serverError: [[{text: "** (RuntimeError) my message", tone: "banner"}]],
      subReceiptAdds: serialized(Type.list()),
      subReceiptDrops: serialized(Type.list()),
      userSeal: "seal-1",
    };

    const globalFieldNames = [
      "assetManifest",
      "csrfToken",
      "dispatchAction",
      "identityTag",
      "initialChunkDigests",
      "initialPageDigest",
      "instanceId",
      "pageUserSeal",
      "userSeal",
    ];

    const overlay = () =>
      document.getElementById("hologram-server-error-overlay");

    let assetPathEntries,
      block,
      consoleInspect,
      originalGlobalFields,
      originalHistoryId,
      originalInstanceId,
      originalPagePath,
      sandbox;

    // The document starts once, and a later run() only mounts its page again, from the boot data
    // read here.
    const runDocument = async () => {
      IdentityTracker.init(bootData.identityTag, bootData.userSeal);
      ScriptRegistry.defineLoaded({});
      Hologram.readBootData();
      Hologram.run();
      await waitForEventLoop();
    };

    beforeEach(() => {
      assetPathEntries = AssetPathRegistry.entries;
      consoleInspect = console.inspect;
      originalHistoryId = Hologram.historyId;
      originalInstanceId = App.instanceId;
      originalPagePath = Hologram.pagePath;

      originalGlobalFields = Object.fromEntries(
        globalFieldNames.map((name) => [name, globalThis.Hologram[name]]),
      );

      // The start of a document listens on the window and the document, connects and defines the
      // ported functions for good, none of which is to reach the other tests.
      sandbox = sinon.createSandbox();
      sandbox.stub(window, "addEventListener");
      sandbox.stub(document, "addEventListener");
      sandbox.stub(window, "scrollTo");
      sandbox.stub(Client, "connect");
      sandbox.stub(Hologram, "defineDataModel").resolves();
      sandbox.stub(Interpreter, "defineManuallyPortedFunction");
      sandbox.stub(Sse, "start");
      sandbox.stub(Hologram, "isBackForwardLoad").returns(true);
      sandbox.stub(Hologram, "render");

      window.requestAnimationFrame = (callback) => callback();

      globalThis.Hologram.config.errorOverlay = true;
      globalThis.Hologram._pendingJsInteropActions = [];

      globalThis.Hologram.pendingScripts = [
        {define: () => null, digest: "document-error-page"},
      ];

      block = document.createElement("script");
      block.type = "application/json";
      block.id = "hologram-boot-data";
      block.textContent = JSON.stringify(bootData);
      document.body.appendChild(block);
    });

    afterEach(() => {
      ServerErrorOverlay.hide();
      sandbox.restore();
      block.remove();

      // With no block left, a read holds no boot data, so none leaks into a later test.
      Hologram.readBootData();

      for (const name of globalFieldNames) {
        globalThis.Hologram[name] = originalGlobalFields[name];
      }

      delete window.requestAnimationFrame;
      delete globalThis.Hologram._pendingJsInteropActions;
      globalThis.Hologram.config.errorOverlay = false;

      console.inspect = consoleInspect;
      clearIdentityTracker();
      history.replaceState(null, null);
      sessionStorage.clear();
      App.instanceId = originalInstanceId;
      AssetPathRegistry.entries = assetPathEntries;
      ComponentRegistry.clear();
      Hologram.bootState = "pending";
      Hologram.bootStateWaiters = [];
      Hologram.domEpoch = 0;
      Hologram.historyId = originalHistoryId;
      Hologram.isMounting = false;
      Hologram.isServedStateMounted = false;
      Hologram.pageIdentityPeriod = null;
      Hologram.pagePath = originalPagePath;
      Hologram.registryEpoch = 0;
      LiveReload.pageBundleDigests.clear();
      MountGate.require([]);
      MountGate.cancel();
      ScriptRegistry.statuses.clear();
      ScriptRegistry.waiters = [];
    });

    // The start rethrows what raised in it, which reaches no handler, so it is caught here, or
    // the test run would end.
    const runDocumentRaising = async () => {
      const unhandledRejections = [];
      const onUnhandledRejection = (reason) => unhandledRejections.push(reason);

      process.on("unhandledRejection", onUnhandledRejection);

      try {
        await runDocument();
        await waitForEventLoop();
      } finally {
        process.off("unhandledRejection", onUnhandledRejection);
      }

      return unhandledRejections;
    };

    // The browser went back to the document's entry, and the requested page raised again for it.
    // The error page is restored from its snapshot, which holds no exception, so what is shown is
    // the one the document came with. A document's snapshot is found only when it starts, so this
    // is also where a restored page is checked not to count as mounted with the served state.
    it("shows the document's server exception over an error page restored from its snapshot, mounted with other state than the served one", async () => {
      history.replaceState("history-document-error-page", null);

      sessionStorage.setItem(
        snapshotKeyOf("history-document-error-page"),
        Serializer.serialize(
          {
            chunkDigests: [],
            componentRegistryEntries: Type.map(),
            identityPeriod: "ended-period",
            identityTag: "1.tag-1",
            instanceId: "restored-instance",
            pageDigest: "document-error-page",
            pageModule: errorPageModule,
            pageParams: errorPageParams,
            requestedPage: requestedPage,
            runtimeDigest: null,
            scrollPosition: [0, 0],
            subscriptionReceipts: [],
            url: ownUrl(),
          },
          "client",
        ),
      );

      Hologram.isServedStateMounted = true;

      await runDocument();

      assert.equal(App.instanceId, "restored-instance");
      assert.isFalse(Hologram.isServedStateMounted);
      assert.equal(
        overlay().lastChild.textContent,
        "** (RuntimeError) my message",
      );
    });

    it("shows the document's server exception over its error page", async () => {
      await runDocument();

      assert.equal(
        overlay().lastChild.textContent,
        "** (RuntimeError) my message",
      );
    });

    it("records that the page mounted with the state the document was served with", async () => {
      await runDocument();

      assert.isTrue(Hologram.isServedStateMounted);
    });

    // Its commands carry the seal, which the server answers a refusal by the CSRF check by.
    it("mounts the page acting for the user the document was rendered for", async () => {
      await runDocument();

      assert.equal(globalThis.Hologram.pageUserSeal, "seal-1");
    });

    // A popstate waits for the start to settle (see handlePopstateEvent()).
    it("fails the start when its setup raises", async () => {
      const error = new Error("my setup error");
      sandbox.stub(ScriptRegistry, "whenLoaded").throws(error);
      const waiter = sinon.spy();
      Hologram.bootStateWaiters = [waiter];

      const unhandledRejections = await runDocumentRaising();

      assert.equal(Hologram.bootState, "failed");
      sinon.assert.calledOnceWithExactly(waiter, "failed");
      assert.include(unhandledRejections, error);
    });

    it("fails the start when its mount raises", async () => {
      const error = new Error("my mount error");
      sandbox.stub(Hologram, "queueActionsFromServerInits").throws(error);
      const waiter = sinon.spy();
      Hologram.bootStateWaiters = [waiter];

      const unhandledRejections = await runDocumentRaising();

      assert.equal(Hologram.bootState, "failed");
      sinon.assert.calledOnceWithExactly(waiter, "failed");
      assert.include(unhandledRejections, error);
    });

    it("fails the start when one of the document's own scripts fails", async () => {
      globalThis.Hologram.pendingScripts = [];
      const waiter = sinon.spy();
      Hologram.bootStateWaiters = [waiter];

      // What the start requires when the document starts, which happens once per file.
      MountGate.require(["document-error-page"]);

      await runDocument();

      sinon.assert.notCalled(waiter);

      // Raised only when the document starts in this test, which takes the script's path then.
      errorsRaisedLater(() => ScriptRegistry.markFailed("document-error-page"));
      await waitForEventLoop();

      assert.equal(Hologram.bootState, "failed");
      sinon.assert.calledOnceWithExactly(waiter, "failed");
    });
  });

  // jsdom has no OPFS, so the tables go through session storage.
  describe("saveEts()", () => {
    const tables = {my_table: Type.atom("my_value")};

    const storedRecord = () =>
      Deserializer.deserialize(sessionStorage.getItem("hologram_ets"));

    let consoleErrorStub;

    beforeEach(() => {
      IdentityTracker.init("1.tag-1");
      ERTS.ets = tables;
      consoleErrorStub = sinon.stub(console, "error");
    });

    afterEach(() => {
      consoleErrorStub.restore();
      clearIdentityTracker();
      ERTS.ets = {};
      sessionStorage.clear();
    });

    it("stamps the tables with the identity the document was rendered for", async () => {
      await Hologram.saveEts();

      const record = storedRecord();

      assert.equal(record.identityTag, "1.tag-1");
      assert.deepStrictEqual(record.tables, tables);
    });

    // The tables live for the whole document, so they can hold what both identities put in them.
    it("stamps the tables with no identity tag when the identity changed since the document was loaded", async () => {
      IdentityTracker.observe("2.tag-2");

      await Hologram.saveEts();

      assert.isNull(storedRecord().identityTag);
    });
  });

  describe("scheduleAction()", () => {
    let clock, executeActionStub;

    const action1 = Type.actionStruct({
      name: Type.atom("test_action"),
      params: Type.map(),
      target: cid1,
    });

    beforeEach(() => {
      clock = sinon.useFakeTimers();

      executeActionStub = sinon
        .stub(Hologram, "executeAction")
        .callsFake((_action) => null);
    });

    afterEach(() => {
      clock.restore();
      sinon.restore();
    });

    it("schedules action execution with setTimeout and 0 delay", () => {
      // Before scheduling, executeAction should not have been called
      sinon.assert.notCalled(executeActionStub);

      Hologram.scheduleAction(action1);

      // Action should not execute immediately
      sinon.assert.notCalled(executeActionStub);

      // Advance time by 0ms to trigger setTimeout callback
      clock.tick(0);

      // Now the action should have been executed
      sinon.assert.calledOnceWithExactly(executeActionStub, action1, 0, 0);
    });

    // The ordinary case: nothing is in flight, so the page on screen is the page the registry
    // answers for and the action it carries resolves against it.
    it("executes an action stamped with the current stable epoch", () => {
      Hologram.scheduleAction(action1);
      clock.tick(0);

      sinon.assert.calledOnceWithExactly(executeActionStub, action1, 0, 0);
    });

    // The shape a history restoration leaves behind: the registry has moved on while the page the
    // action came from is still on screen, so the page it was aimed at is already gone.
    it("drops an action stamped below the current epoch", () => {
      const warnStub = sinon.stub(console, "warn");

      try {
        Hologram.registryEpoch = 1;

        Hologram.scheduleAction(action1, 0);
        clock.tick(0);

        sinon.assert.notCalled(executeActionStub);
        sinon.assert.calledOnce(warnStub);
      } finally {
        Hologram.registryEpoch = 0;
        warnStub.restore();
      }
    });

    it("schedules multiple actions independently", () => {
      const action2 = Type.actionStruct({
        name: Type.atom("test_action_2"),
        params: Type.map(),
        target: Type.bitstring("component_2"),
      });

      Hologram.scheduleAction(action1);
      Hologram.scheduleAction(action2);

      // Neither should execute immediately
      sinon.assert.notCalled(executeActionStub);

      // Both should execute after time advancement
      clock.tick(0);

      sinon.assert.calledTwice(executeActionStub);
      sinon.assert.calledWith(executeActionStub.getCall(0), action1, 0);
      sinon.assert.calledWith(executeActionStub.getCall(1), action2, 0);
    });

    it("schedules action execution with custom delay", () => {
      const actionWithDelay = Type.actionStruct({
        name: Type.atom("test_action_with_delay"),
        params: Type.map(),
        target: cid1,
        delay: Type.integer(500),
      });

      sinon.assert.notCalled(executeActionStub);

      Hologram.scheduleAction(actionWithDelay);

      // Action should not execute immediately
      sinon.assert.notCalled(executeActionStub);

      // Action should not execute after short delay
      clock.tick(100);
      sinon.assert.notCalled(executeActionStub);

      // Action should execute after specified delay
      clock.tick(400);
      sinon.assert.calledOnceWithExactly(
        executeActionStub,
        actionWithDelay,
        0,
        0,
      );
    });

    it("schedules multiple actions with different delays in correct order", () => {
      const actionDelayed100 = Type.actionStruct({
        name: Type.atom("action_100ms"),
        params: Type.map(),
        target: cid1,
        delay: Type.integer(100),
      });

      const actionDelayed300 = Type.actionStruct({
        name: Type.atom("action_300ms"),
        params: Type.map(),
        target: cid1,
        delay: Type.integer(300),
      });

      Hologram.scheduleAction(actionDelayed300);
      Hologram.scheduleAction(actionDelayed100);

      // Neither should execute immediately
      sinon.assert.notCalled(executeActionStub);

      // After 100ms, only the first action should execute
      clock.tick(100);
      sinon.assert.calledOnceWithExactly(
        executeActionStub,
        actionDelayed100,
        0,
        0,
      );

      // After another 200ms (total 300ms), the second action should execute
      clock.tick(200);
      sinon.assert.calledTwice(executeActionStub);
      sinon.assert.calledWith(
        executeActionStub.getCall(1),
        actionDelayed300,
        0,
      );
    });

    it("handles action with zero delay same as no delay specified", () => {
      const actionZeroDelay = Type.actionStruct({
        name: Type.atom("test_action_zero_delay"),
        params: Type.map(),
        target: cid1,
        delay: Type.integer(0),
      });

      Hologram.scheduleAction(actionZeroDelay);

      // Action should not execute immediately
      sinon.assert.notCalled(executeActionStub);

      // Action should execute after 0ms timeout
      clock.tick(0);
      sinon.assert.calledOnceWithExactly(
        executeActionStub,
        actionZeroDelay,
        0,
        0,
      );
    });
  });

  describe("schedulePushedAction()", () => {
    let originalRegistryEpoch, scheduleActionStub;

    const action = Type.actionStruct({
      name: Type.atom("pushed_action"),
      params: Type.map(),
      target: cid1,
    });

    const chunkScripts = () =>
      Array.from(
        document.head.querySelectorAll("script[src^='/hologram/chunk-']"),
      );

    // Lets the continuations of the promises settled so far run.
    const flushPromises = () =>
      new Promise((resolve) => setTimeout(resolve, 0));

    const announce = (digest) => {
      globalThis.Hologram.pendingScripts = [
        {define: () => null, digest: digest},
      ];
      ScriptRegistry.defineLoaded({});
    };

    beforeEach(() => {
      originalRegistryEpoch = Hologram.registryEpoch;
      Hologram.registryEpoch = 3;

      scheduleActionStub = sinon.stub(Hologram, "scheduleAction");
    });

    afterEach(() => {
      Hologram.registryEpoch = originalRegistryEpoch;
      scheduleActionStub.restore();

      chunkScripts().forEach((script) => script.remove());
      ScriptRegistry.statuses.clear();
      ScriptRegistry.waiters = [];
      delete globalThis.Hologram.pendingScripts;
    });

    it("fetches the chunks the tab lacks", () => {
      ScriptRegistry.statuses.set("AAAAAAAA", "loaded");

      Hologram.schedulePushedAction(action, ["AAAAAAAA", "BBBBBBBB"]);

      assert.deepStrictEqual(
        chunkScripts().map((script) => script.getAttribute("src")),
        ["/hologram/chunk-BBBBBBBB.js"],
      );
    });

    // A change of user while the chunks load leaves the action stamped with the user it arrived
    // for, so that the queue drops it.
    it("schedules the action once its chunks have loaded, stamped with the count of changes of the logged-in user it arrived in", async () => {
      let actorKeyChanges = 0;
      Hologram.dataLayer = {actorKeyChanges: () => actorKeyChanges};

      try {
        Hologram.schedulePushedAction(action, ["AAAAAAAA"]);

        actorKeyChanges = 1;
        announce("AAAAAAAA");
        await flushPromises();

        sinon.assert.calledOnceWithExactly(
          scheduleActionStub,
          action,
          3,
          0,
          true,
        );
      } finally {
        Hologram.dataLayer = null;
      }
    });

    // A mount that takes up another user keeps what the page dispatched, not what the server pushed.
    it("schedules the action marked as pushed", () => {
      Hologram.schedulePushedAction(action, []);

      assert.isTrue(scheduleActionStub.firstCall.args[3]);
    });

    it("schedules the action at once when it needs no chunk", () => {
      Hologram.schedulePushedAction(action, []);

      sinon.assert.calledOnceWithExactly(
        scheduleActionStub,
        action,
        3,
        0,
        true,
      );
    });

    it("schedules the action at once when the tab has its chunks", () => {
      ScriptRegistry.statuses.set("AAAAAAAA", "loaded");

      Hologram.schedulePushedAction(action, ["AAAAAAAA"]);

      sinon.assert.calledOnceWithExactly(
        scheduleActionStub,
        action,
        3,
        0,
        true,
      );
      assert.deepStrictEqual(chunkScripts(), []);
    });

    // A navigation while the chunk is fetched must leave the action stamped with the page it was
    // sent to, so that the queue drops it as stale.
    it("schedules the action once its chunks have loaded, stamped with the epoch it arrived in", async () => {
      Hologram.schedulePushedAction(action, ["AAAAAAAA", "BBBBBBBB"]);
      Hologram.registryEpoch = 4;

      announce("AAAAAAAA");
      await flushPromises();

      sinon.assert.notCalled(scheduleActionStub);

      announce("BBBBBBBB");
      await flushPromises();

      sinon.assert.calledOnceWithExactly(
        scheduleActionStub,
        action,
        3,
        0,
        true,
      );
    });

    // A command reply names the page the command was sent from, which the registry may have
    // moved past by the time the reply arrives.
    it("schedules the action with the epoch it is given", () => {
      Hologram.schedulePushedAction(action, [], 7);

      sinon.assert.calledOnceWithExactly(
        scheduleActionStub,
        action,
        7,
        0,
        true,
      );
    });

    it("schedules the action once its chunks have loaded, stamped with the epoch it is given", async () => {
      Hologram.schedulePushedAction(action, ["AAAAAAAA"], 7);
      Hologram.registryEpoch = 4;

      announce("AAAAAAAA");
      await flushPromises();

      sinon.assert.calledOnceWithExactly(
        scheduleActionStub,
        action,
        7,
        0,
        true,
      );
    });

    it("drops the action, and says so, when one of its chunks fails to load", async () => {
      const warnStub = sinon.stub(console, "warn");

      try {
        Hologram.schedulePushedAction(action, ["AAAAAAAA"]);

        const [script] = chunkScripts();

        assert.lengthOf(
          errorsRaisedLater(() => script.onerror()),
          1,
        );
        await flushPromises();

        sinon.assert.notCalled(scheduleActionStub);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped a pushed action whose chunk failed to load:",
          ":pushed_action",
          "AAAAAAAA",
        );
      } finally {
        warnStub.restore();
      }
    });
  });

  describe("takeOverPopstates()", () => {
    let getEntriesByTypeStub, reloadStub, removeEventListenerStub;

    beforeEach(() => {
      Hologram.bootState = "pending";
      reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");
      removeEventListenerStub = sinon.stub(window, "removeEventListener");

      // The load's record, which a reloaded document or one loaded by Back or Forward is checked
      // against, unless a test gives one.
      getEntriesByTypeStub = sinon
        .stub(performance, "getEntriesByType")
        .returns([]);

      history.replaceState("history-current-entry", null);
    });

    afterEach(() => {
      sinon.restore();
      delete globalThis.navigation;
      delete globalThis.Hologram._documentEntry;
      delete globalThis.Hologram._pendingPopstate;
      delete globalThis.Hologram._recordPopstate;
      Hologram.bootState = "pending";
      Hologram.bootStateWaiters = [];
      history.replaceState(null, null);
      sessionStorage.removeItem("hologram_reload_note");
    });

    const documentUrl = () =>
      new URL("/my-document-path?a=1", window.location.href).href;

    // The shell recorded the entry the document was loaded for, unless a test says otherwise, and
    // a popstate with the entry the browser is on as the one it went to, unless the test gives one.
    const recordShell = (pendingPopstate, documentEntry = {}) => {
      const recordPopstate = () => null;

      if (pendingPopstate !== null) {
        pendingPopstate.href ??= window.location.href;
        pendingPopstate.key ??= null;
      }

      globalThis.Hologram._documentEntry = {
        href: documentUrl(),
        key: "key-document-entry",
        pathname: "/my-document-path",
        state: "history-document-entry",
        ...documentEntry,
      };

      globalThis.Hologram._pendingPopstate = pendingPopstate;
      globalThis.Hologram._recordPopstate = recordPopstate;

      return recordPopstate;
    };

    const stubLoad = (type, url = documentUrl()) => {
      getEntriesByTypeStub
        .withArgs("navigation")
        .returns([{name: url, type: type}]);
    };

    it("returns the entry the shell recorded and stops the shell's recording", () => {
      const recordPopstate = recordShell(null);

      assert.deepStrictEqual(Hologram.takeOverPopstates(), {
        address: "/my-document-path?a=1",
        hasLeftEntry: false,
        isMoveHandled: false,
        key: null,
        pathname: "/my-document-path",
        state: "history-document-entry",
      });

      sinon.assert.calledOnceWithExactly(
        removeEventListenerStub,
        "popstate",
        recordPopstate,
      );

      assert.notProperty(globalThis.Hologram, "_documentEntry");
      assert.notProperty(globalThis.Hologram, "_pendingPopstate");
      assert.notProperty(globalThis.Hologram, "_recordPopstate");
      assert.deepStrictEqual(Hologram.bootStateWaiters, []);
    });

    // A popstate in a document loaded from history, before the runtime listens, has taken the
    // browser off the entry the document was loaded for.
    it("handles the recorded popstate once the start settles, and returns the entry the document was loaded for", async () => {
      recordShell({state: "history-current-entry"});

      assert.deepStrictEqual(Hologram.takeOverPopstates(), {
        address: "/my-document-path?a=1",
        hasLeftEntry: true,
        isMoveHandled: true,
        key: null,
        pathname: "/my-document-path",
        state: "history-document-entry",
      });

      assert.equal(Hologram.bootStateWaiters.length, 1);
      sinon.assert.notCalled(reloadStub);

      // A failed start is the settled state whose handling needs nothing else stubbed.
      Hologram.bootStateWaiters[0]("failed");
      await waitForEventLoop();

      sinon.assert.calledOnce(reloadStub);
    });

    // A script pushed an entry after the press, before the runtime listened. The press is the
    // script's to follow up, and handling it would show the entry it went to under the pushed one's
    // address.
    it("leaves the recorded popstate when the browser is no longer at the address it went to", () => {
      recordShell({
        href: new URL("/my-pressed-path", window.location.href).href,
        state: "history-pressed-entry",
      });

      assert.deepStrictEqual(Hologram.takeOverPopstates(), {
        address: "/my-document-path?a=1",
        hasLeftEntry: true,
        isMoveHandled: false,
        key: null,
        pathname: "/my-document-path",
        state: "history-document-entry",
      });

      assert.deepStrictEqual(Hologram.bootStateWaiters, []);
    });

    // The document's entry had no id, so it is known only as the one the browser left.
    it("returns no id when a popstate was recorded and the document's entry had none", () => {
      recordShell({state: "history-current-entry"}, {state: null});

      assert.isNull(Hologram.takeOverPopstates().state);
    });

    // A link to a #fragment of a freshly loaded page, followed before the runtime listened. The
    // page stays on screen, and the entry the browser is on is its own.
    it("returns the current entry as not left when a freshly loaded page jumped to a fragment of its address", () => {
      const documentHref = new URL(window.location.href);
      documentHref.hash = "my-section";

      history.replaceState(null, null);

      recordShell(
        {state: null},
        {
          href: documentHref.href,
          key: null,
          pathname: window.location.pathname,
          state: null,
        },
      );

      assert.deepStrictEqual(Hologram.takeOverPopstates(), {
        address: window.location.pathname,
        hasLeftEntry: false,
        isMoveHandled: false,
        key: null,
        pathname: window.location.pathname,
        state: null,
      });
    });

    it("returns the entry as left when a freshly loaded page moved to an entry with no state at another address", () => {
      history.replaceState(null, null);

      recordShell({state: null}, {key: null, state: null});

      assert.deepStrictEqual(Hologram.takeOverPopstates(), {
        address: "/my-document-path?a=1",
        hasLeftEntry: true,
        isMoveHandled: true,
        key: null,
        pathname: "/my-document-path",
        state: null,
      });
    });

    it("returns the current entry when there is no shell", () => {
      assert.deepStrictEqual(Hologram.takeOverPopstates(), {
        address: window.location.pathname,
        hasLeftEntry: false,
        isMoveHandled: false,
        key: null,
        pathname: window.location.pathname,
        state: "history-current-entry",
      });

      assert.deepStrictEqual(Hologram.bootStateWaiters, []);
    });

    // The browser names the entry it loaded the document for, and entries are told apart by key.
    describe("where the browser has the Navigation API", () => {
      let handlePopstateEventStub;

      beforeEach(() => {
        handlePopstateEventStub = sinon.stub(Hologram, "handlePopstateEvent");
        stubLoad("back_forward");
      });

      afterEach(() => {
        sessionStorage.removeItem("hologram_untagged_entries");
        Hologram.untaggedEntries = new Map();
      });

      // The tab's history holds 3 entries unless a test says otherwise, and the document was
      // loaded for the middle one.
      const stubNavigation = (currentEntry, entryCount = 3) => {
        globalThis.navigation = {
          activation: {
            entry: {index: 1, key: "key-document-entry", url: documentUrl()},
          },
          currentEntry: {url: window.location.href, ...currentEntry},
          entries: () => Array(entryCount).fill({}),
        };
      };

      // replaceState keeps the entry's key, so a rewritten address is still the document's entry.
      it("takes the entry the browser is on when it is the document's own, and leaves the recorded popstate", () => {
        recordShell({state: "history-other-entry"});
        stubNavigation({index: 1, key: "key-document-entry"});

        assert.deepStrictEqual(Hologram.takeOverPopstates(), {
          address: window.location.pathname,
          hasLeftEntry: false,
          isMoveHandled: false,
          key: "key-document-entry",
          pathname: window.location.pathname,
          state: "history-current-entry",
        });

        sinon.assert.notCalled(handlePopstateEventStub);
      });

      it("takes the shell's record when it is of the document's entry, and handles the recorded popstate", () => {
        const recordedPopstate = {state: "history-current-entry"};
        recordShell(recordedPopstate);
        stubNavigation({index: 0, key: "key-current-entry"});

        assert.deepStrictEqual(Hologram.takeOverPopstates(), {
          address: "/my-document-path?a=1",
          hasLeftEntry: true,
          isMoveHandled: true,
          key: "key-document-entry",
          pathname: "/my-document-path",
          state: "history-document-entry",
        });

        sinon.assert.calledOnceWithExactly(
          handlePopstateEventStub,
          recordedPopstate,
        );
      });

      it("handles the recorded popstate with the state app code gave the entry after the press", () => {
        recordShell({state: "history-current-entry"});
        stubNavigation({index: 0, key: "key-current-entry"});
        history.replaceState("app-state", null);

        Hologram.takeOverPopstates();

        sinon.assert.calledOnceWithExactly(handlePopstateEventStub, {
          href: window.location.href,
          key: null,
          state: "app-state",
        });
      });

      it("leaves the recorded popstate when the browser is no longer on the entry it went to", () => {
        recordShell({key: "key-pressed-entry", state: "history-pressed-entry"});
        stubNavigation({index: 0, key: "key-current-entry"});

        assert.isFalse(Hologram.takeOverPopstates().isMoveHandled);
        sinon.assert.notCalled(handlePopstateEventStub);
      });

      // The shell ran once the browser was on another entry.
      it("returns no id when the shell recorded another entry, and handles the recorded popstate", () => {
        const recordedPopstate = {state: "history-current-entry"};
        recordShell(recordedPopstate, {
          key: "key-other-entry",
          pathname: window.location.pathname,
        });

        stubNavigation({index: 0, key: "key-current-entry"});

        assert.deepStrictEqual(Hologram.takeOverPopstates(), {
          address: "/my-document-path?a=1",
          hasLeftEntry: true,
          isMoveHandled: true,
          key: "key-document-entry",
          pathname: "/my-document-path",
          state: null,
        });

        sinon.assert.calledOnceWithExactly(
          handlePopstateEventStub,
          recordedPopstate,
        );
      });

      describe("address of the document's entry the browser left", () => {
        let consoleErrorStub, originalHistoryId, originalHref, originalPagePath;

        beforeEach(() => {
          consoleErrorStub = sinon.stub(console, "error");
          originalHistoryId = Hologram.historyId;
          originalHref = window.location.href;
          originalPagePath = Hologram.pagePath;
        });

        afterEach(() => {
          consoleErrorStub.restore();
          history.replaceState(null, "", originalHref);
          Hologram.historyId = originalHistoryId;
          Hologram.pagePath = originalPagePath;
        });

        const entryUrl = (path) => new URL(path, window.location.href).href;

        // The start of the document's page (see #init), then a Back or Forward to the entry the
        // document was loaded for, which shows the rewritten address.
        const startAndReturn = async (documentEntry) => {
          Hologram.pagePath = documentEntry.pathname;
          Hologram.initHistoryId(documentEntry);

          handlePopstateEventStub.restore();
          Hologram.bootState = "rendered";
          history.replaceState(null, "", "/my-rewritten-path");
          globalThis.navigation.currentEntry = {key: "key-document-entry"};

          await Hologram.handlePopstateEvent({state: null});
        };

        const stubEntries = (entries) => {
          globalThis.navigation.entries = () => entries;
        };

        // The activation entry keeps the address the document was loaded under, and the shell ran
        // once the browser was on another entry. The entry is listed under the rewritten path,
        // which the return to it compares with.
        it("is read from the browser's list of entries when a script rewrote it and the browser left it before the shell ran", async () => {
          recordShell(
            {state: "history-current-entry"},
            {key: "key-other-entry", pathname: window.location.pathname},
          );

          stubNavigation({index: 0, key: "key-current-entry"});

          stubEntries([
            {key: "key-current-entry", url: window.location.href},
            {key: "key-document-entry", url: entryUrl("/my-rewritten-path")},
          ]);

          const documentEntry = Hologram.takeOverPopstates();

          assert.deepStrictEqual(documentEntry, {
            address: "/my-rewritten-path",
            hasLeftEntry: true,
            isMoveHandled: true,
            key: "key-document-entry",
            pathname: "/my-rewritten-path",
            state: null,
          });

          await startAndReturn(documentEntry);

          assert.equal(history.state, Hologram.historyId);
          assert.equal(Hologram.untaggedEntries.size, 0);
        });

        // The shell's record holds the address from before the rewrite.
        it("is read from the browser's list of entries when a script rewrote it after the shell ran", async () => {
          recordShell({state: "history-current-entry"}, {state: null});
          stubNavigation({index: 0, key: "key-current-entry"});

          stubEntries([
            {key: "key-current-entry", url: window.location.href},
            {key: "key-document-entry", url: entryUrl("/my-rewritten-path")},
          ]);

          const documentEntry = Hologram.takeOverPopstates();

          assert.deepStrictEqual(documentEntry, {
            address: "/my-rewritten-path",
            hasLeftEntry: true,
            isMoveHandled: true,
            key: "key-document-entry",
            pathname: "/my-rewritten-path",
            state: null,
          });

          await startAndReturn(documentEntry);

          assert.equal(history.state, Hologram.historyId);
          assert.equal(Hologram.untaggedEntries.size, 0);
        });

        it("is the shell's when the browser's list of entries doesn't hold the entry", () => {
          recordShell(
            {state: "history-current-entry"},
            {href: entryUrl("/my-shell-path"), pathname: "/my-shell-path"},
          );

          stubNavigation({index: 0, key: "key-current-entry"});
          stubEntries([{key: "key-current-entry", url: window.location.href}]);

          assert.equal(Hologram.takeOverPopstates().pathname, "/my-shell-path");
        });

        it("is the one the document was loaded under when neither the browser's list of entries nor the shell's record holds the entry", () => {
          recordShell(
            {state: "history-current-entry"},
            {
              href: entryUrl("/my-shell-path"),
              key: "key-other-entry",
              pathname: "/my-shell-path",
            },
          );

          stubNavigation({index: 0, key: "key-current-entry"});
          stubEntries([{key: "key-current-entry", url: window.location.href}]);

          assert.equal(
            Hologram.takeOverPopstates().pathname,
            "/my-document-path",
          );
        });
      });

      // A popstate before the shell ran, or a push by a script.
      describe("move no popstate was recorded for", () => {
        beforeEach(() => {
          recordShell(null, {
            key: "key-current-entry",
            pathname: window.location.pathname,
          });
        });

        it("is a Back press when the entry is before the document's", () => {
          stubNavigation({index: 0, key: "key-current-entry"});

          assert.deepStrictEqual(Hologram.takeOverPopstates(), {
            address: "/my-document-path?a=1",
            hasLeftEntry: true,
            isMoveHandled: true,
            key: "key-document-entry",
            pathname: "/my-document-path",
            state: null,
          });

          sinon.assert.calledOnceWithExactly(handlePopstateEventStub, {
            isFoundByAddress: false,
            state: "history-current-entry",
          });
        });

        it("is a Back press in a reloaded document too", () => {
          stubLoad("reload");
          stubNavigation({index: 0, key: "key-current-entry"});

          Hologram.takeOverPopstates();

          sinon.assert.calledOnce(handlePopstateEventStub);
        });

        it("is a Forward press when the entry is after the document's and isn't the last", () => {
          stubNavigation({index: 2, key: "key-current-entry"}, 4);

          Hologram.takeOverPopstates();

          sinon.assert.calledOnce(handlePopstateEventStub);
        });

        it("is a Forward press to the last entry when its state is an id Hologram made", () => {
          history.replaceState("hologram-current-entry", null);
          stubNavigation({index: 2, key: "key-current-entry"});

          Hologram.takeOverPopstates();

          sinon.assert.calledOnce(handlePopstateEventStub);
        });

        // A push drops the entries after the one it is made from, so the pushed entry is the last.
        it("is a script's push to the last entry when its state isn't an id Hologram made", () => {
          stubNavigation({index: 2, key: "key-current-entry"});

          const documentEntry = Hologram.takeOverPopstates();

          assert.isTrue(documentEntry.hasLeftEntry);
          assert.isFalse(documentEntry.isMoveHandled);
          sinon.assert.notCalled(handlePopstateEventStub);
        });

        // No entries the earlier page pushed come with a document loaded by a navigation.
        it("isn't looked at in a document loaded by a navigation", () => {
          stubLoad("navigate");
          stubNavigation({index: 0, key: "key-current-entry"});

          Hologram.takeOverPopstates();

          sinon.assert.notCalled(handlePopstateEventStub);
        });
      });
    });

    // The same order goes by address, against the one the document was loaded from.
    describe("where the browser has no Navigation API", () => {
      let handlePopstateEventStub;

      beforeEach(() => {
        handlePopstateEventStub = sinon.stub(Hologram, "handlePopstateEvent");
      });

      it("takes the entry the browser is on when its address is the load's but for the fragment, and leaves a recorded popstate to the document's own entry", () => {
        recordShell(
          {state: "history-document-entry"},
          {href: `${window.location.href}#my-fragment`},
        );

        stubLoad("back_forward", `${window.location.href}#my-fragment`);

        assert.deepStrictEqual(Hologram.takeOverPopstates(), {
          address: window.location.pathname,
          hasLeftEntry: false,
          isMoveHandled: false,
          key: null,
          pathname: window.location.pathname,
          state: "history-current-entry",
        });

        sinon.assert.notCalled(handlePopstateEventStub);
      });

      // Two visits of the same page, the second reloaded, and Back to the first before the start.
      it("takes the shell's record when the browser is on another entry with the load's address, and handles the recorded popstate", () => {
        recordShell(
          {state: "history-other-entry"},
          {href: window.location.href},
        );
        stubLoad("reload", window.location.href);
        history.replaceState("history-other-entry", null);

        assert.deepStrictEqual(Hologram.takeOverPopstates(), {
          address: window.location.pathname,
          hasLeftEntry: true,
          isMoveHandled: true,
          key: null,
          pathname: "/my-document-path",
          state: "history-document-entry",
        });

        sinon.assert.calledOnceWithExactly(handlePopstateEventStub, {
          href: window.location.href,
          key: null,
          state: "history-other-entry",
        });
      });

      it("takes the shell's record when its address is the load's, and handles the recorded popstate", () => {
        const recordedPopstate = {state: "history-current-entry"};
        recordShell(recordedPopstate);
        stubLoad("reload");

        assert.deepStrictEqual(Hologram.takeOverPopstates(), {
          address: "/my-document-path?a=1",
          hasLeftEntry: true,
          isMoveHandled: true,
          key: null,
          pathname: "/my-document-path",
          state: "history-document-entry",
        });

        sinon.assert.calledOnceWithExactly(
          handlePopstateEventStub,
          recordedPopstate,
        );
      });

      it("returns no id when neither address is the load's", () => {
        recordShell(null, {
          href: window.location.href,
          pathname: window.location.pathname,
        });
        stubLoad("back_forward");

        assert.deepStrictEqual(Hologram.takeOverPopstates(), {
          address: "/my-document-path?a=1",
          hasLeftEntry: true,
          isMoveHandled: true,
          key: null,
          pathname: "/my-document-path",
          state: null,
        });
      });

      // The address changed, which is all that is known of the move.
      it("handles a move no popstate was recorded for as a press found by address", () => {
        recordShell(null, {href: window.location.href});
        stubLoad("back_forward");

        Hologram.takeOverPopstates();

        sinon.assert.calledOnceWithExactly(handlePopstateEventStub, {
          isFoundByAddress: true,
          state: "history-current-entry",
        });
      });

      // A change of address in a document loaded by a navigation is one a script made.
      it("takes the shell's record in a document loaded by a navigation", () => {
        recordShell(null);
        stubLoad("navigate");

        assert.deepStrictEqual(Hologram.takeOverPopstates(), {
          address: "/my-document-path?a=1",
          hasLeftEntry: false,
          isMoveHandled: false,
          key: null,
          pathname: "/my-document-path",
          state: "history-document-entry",
        });

        sinon.assert.notCalled(handlePopstateEventStub);
      });

      // The reload a document made for a press found by address comes with the entries the press
      // left, and a change of address since is one a script made.
      it("takes the shell's record in the reload a note was left for, and removes the note", () => {
        sessionStorage.setItem("hologram_reload_note", documentUrl());
        recordShell(null);
        stubLoad("reload");

        assert.deepStrictEqual(Hologram.takeOverPopstates(), {
          address: "/my-document-path?a=1",
          hasLeftEntry: false,
          isMoveHandled: false,
          key: null,
          pathname: "/my-document-path",
          state: "history-document-entry",
        });

        sinon.assert.notCalled(handlePopstateEventStub);
        assert.isNull(sessionStorage.getItem("hologram_reload_note"));
      });

      // A redirect can load the reload from another address than the one it was made for.
      it("takes the shell's record in a reload from another address than its note's", () => {
        sessionStorage.setItem(
          "hologram_reload_note",
          new URL("/my-other-path?a=1#my-fragment", window.location.href).href,
        );

        recordShell(null);
        stubLoad("reload");

        assert.deepStrictEqual(Hologram.takeOverPopstates(), {
          address: "/my-document-path?a=1",
          hasLeftEntry: false,
          isMoveHandled: false,
          key: null,
          pathname: "/my-document-path",
          state: "history-document-entry",
        });

        sinon.assert.notCalled(handlePopstateEventStub);
      });

      it("checks a reload whose note can't be read", () => {
        const getItemStub = sinon
          .stub(Object.getPrototypeOf(sessionStorage), "getItem")
          .throws(new DOMException("Access denied", "SecurityError"));

        recordShell(null);
        stubLoad("reload");

        try {
          Hologram.takeOverPopstates();
        } finally {
          getItemStub.restore();
        }

        sinon.assert.calledOnceWithExactly(handlePopstateEventStub, {
          isFoundByAddress: true,
          state: "history-current-entry",
        });
      });

      it("checks a load by Back or Forward with a note, and removes the note", () => {
        sessionStorage.setItem("hologram_reload_note", documentUrl());
        recordShell(null);
        stubLoad("back_forward");

        Hologram.takeOverPopstates();

        sinon.assert.calledOnceWithExactly(handlePopstateEventStub, {
          isFoundByAddress: true,
          state: "history-current-entry",
        });

        assert.isNull(sessionStorage.getItem("hologram_reload_note"));
      });
    });
  });

  describe("trackInitialScripts()", () => {
    const globalFieldNames = [
      "assetManifest",
      "csrfToken",
      "identityTag",
      "initialChunkDigests",
      "initialPageDigest",
      "instanceId",
    ];

    const url = (path) => new URL(path, document.baseURI).href;

    const chunkUrl = url("/hologram/chunk-CCCCCCCC.js");
    const pageUrl = url("/hologram/page-MyPage-my_page_digest.js");

    let block,
      documentAddEventListenerStub,
      originalGlobalFields,
      originalPendingScripts,
      windowAddEventListenerStub;

    // The capture-phase listener the call adds to the target for the event.
    const listener = (addEventListenerStub, eventType) => {
      const call = addEventListenerStub
        .getCalls()
        .find((call) => call.args[0] === eventType);

      assert.isTrue(call.args[2]);

      return call.args[1];
    };

    // A load event doesn't reach the window, so it is listened for on the document.
    const loadListener = () => listener(documentAddEventListenerStub, "load");

    const errorListener = () => listener(windowAddEventListenerStub, "error");

    const scriptWithSrc = (src) => {
      const script = document.createElement("script");
      script.src = src;

      return script;
    };

    const statuses = () => Array.from(ScriptRegistry.statuses);

    beforeEach(() => {
      originalGlobalFields = Object.fromEntries(
        globalFieldNames.map((name) => [name, globalThis.Hologram[name]]),
      );

      originalPendingScripts = globalThis.Hologram.pendingScripts;

      block = document.createElement("script");
      block.type = "application/json";
      block.id = "hologram-boot-data";

      block.textContent = JSON.stringify({
        assetManifest: {},
        chunks: ["CCCCCCCC"],
        pageDigest: "my_page_digest",
        pageModule: JSON.parse(
          Serializer.serialize(Type.atom("Elixir.MyPage"), "server"),
        ),
      });

      document.body.appendChild(block);
      Hologram.readBootData();

      ScriptRegistry.statuses.set("CCCCCCCC", "requested");
      ScriptRegistry.statuses.set("my_page_digest", "requested");

      documentAddEventListenerStub = sinon.stub(document, "addEventListener");
      windowAddEventListenerStub = sinon.stub(window, "addEventListener");
    });

    afterEach(() => {
      documentAddEventListenerStub.restore();
      windowAddEventListenerStub.restore();
      block.remove();

      // With no block left, a read holds no boot data, so none leaks into a later test.
      Hologram.readBootData();

      for (const name of globalFieldNames) {
        globalThis.Hologram[name] = originalGlobalFields[name];
      }

      globalThis.Hologram.pendingScripts = originalPendingScripts;
      delete globalThis.Hologram._failedScripts;
      delete globalThis.Hologram._loadedScripts;
      Hologram.deadEpochs.clear();
      MountGate.require([]);
      MountGate.cancel();
      ScriptRegistry.statuses.clear();
    });

    // What the start does before it tracks the scripts (see Hologram.#init).
    const requireInitialScripts = () => {
      ScriptRegistry.statuses.clear();

      ScriptRegistry.markRequested([
        {
          digest: "my_page_digest",
          path: "/hologram/page-MyPage-my_page_digest.js",
        },
        {digest: "CCCCCCCC", path: "/hologram/chunk-CCCCCCCC.js"},
      ]);

      MountGate.require(["my_page_digest", "CCCCCCCC"]);
    };

    const messages = (errors) =>
      errors.map((error) => [error.constructor, error.message]);

    const pageEpoch = () => Math.max(Hologram.domEpoch, Hologram.registryEpoch);

    // Left in place, the shell's listeners would record every script loaded later, for good.
    it("removes the shell's listeners and what they recorded once it has replayed it", () => {
      const documentRemoveEventListenerStub = sinon.stub(
        document,
        "removeEventListener",
      );

      const windowRemoveEventListenerStub = sinon.stub(
        window,
        "removeEventListener",
      );

      const recordFailedScript = () => {};
      const recordLoadedScript = () => {};

      requireInitialScripts();

      globalThis.Hologram._failedScripts = [];
      globalThis.Hologram._loadedScripts = [];
      globalThis.Hologram._recordFailedScript = recordFailedScript;
      globalThis.Hologram._recordLoadedScript = recordLoadedScript;

      try {
        Hologram.trackInitialScripts();

        sinon.assert.calledOnceWithExactly(
          windowRemoveEventListenerStub,
          "error",
          recordFailedScript,
          true,
        );

        sinon.assert.calledOnceWithExactly(
          documentRemoveEventListenerStub,
          "load",
          recordLoadedScript,
          true,
        );

        assert.notProperty(globalThis.Hologram, "_failedScripts");
        assert.notProperty(globalThis.Hologram, "_loadedScripts");
        assert.notProperty(globalThis.Hologram, "_recordFailedScript");
        assert.notProperty(globalThis.Hologram, "_recordLoadedScript");
      } finally {
        documentRemoveEventListenerStub.restore();
        windowRemoveEventListenerStub.restore();
        delete globalThis.Hologram._recordFailedScript;
        delete globalThis.Hologram._recordLoadedScript;
      }
    });

    // An empty or cut-off file, for one, which would otherwise leave a dead page and a clean
    // console.
    it("reports the document's own scripts that failed before it, records the page's epoch dead and tracks the rest", () => {
      requireInitialScripts();

      globalThis.Hologram._failedScripts = [pageUrl];
      globalThis.Hologram._loadedScripts = [chunkUrl];

      const errors = errorsRaisedLater(() => Hologram.trackInitialScripts());

      assert.deepStrictEqual(messages(errors), [
        [
          HologramRuntimeError,
          "Failed to load script: /hologram/page-MyPage-my_page_digest.js",
        ],
        [
          HologramRuntimeError,
          "Failed to run script: /hologram/chunk-CCCCCCCC.js",
        ],
      ]);

      assert.deepStrictEqual(Array.from(Hologram.deadEpochs), [pageEpoch()]);
      assert.isFunction(errorListener());
      assert.isFunction(loadListener());
    });

    it("reports the document's own scripts that fail after it, and ends the mount that waits for them", () => {
      requireInitialScripts();
      MountGate.mountWhenReady(() => null);

      Hologram.trackInitialScripts();

      assertRaisedLater(
        () => errorListener()({target: scriptWithSrc(pageUrl)}),
        HologramRuntimeError,
        "Failed to load script: /hologram/page-MyPage-my_page_digest.js",
      );

      assert.isNull(MountGate.pendingMount);
      assert.deepStrictEqual(Array.from(Hologram.deadEpochs), [pageEpoch()]);
    });

    // The document's own page bundle runs whether or not its first mount does, so a live reload
    // must know of it from the start.
    it("records the document's own page bundle for live reload before the first mount", () => {
      LiveReload.requestedPageDigests = new Map();

      try {
        Hologram.trackInitialScripts();

        assert.deepStrictEqual(
          LiveReload.requestedPageDigests,
          new Map([["Elixir.MyPage", new Set(["my_page_digest"])]]),
        );
      } finally {
        LiveReload.requestedPageDigests = new Map();
      }
    });

    // Another tool can add a script with the same file under a query string of its own.
    it("keeps a document's own script loaded when a script with its path fails later", () => {
      requireInitialScripts();
      ScriptRegistry.statuses.set("CCCCCCCC", "loaded");

      Hologram.trackInitialScripts();

      const errors = errorsRaisedLater(() =>
        errorListener()({target: scriptWithSrc(chunkUrl)}),
      );

      assert.deepStrictEqual(errors, []);

      assert.deepStrictEqual(statuses(), [
        ["my_page_digest", "requested"],
        ["CCCCCCCC", "loaded"],
      ]);
    });

    it("leaves a document's own script loading when a script with its path and a query string fails", () => {
      requireInitialScripts();

      Hologram.trackInitialScripts();

      const errors = errorsRaisedLater(() =>
        errorListener()({target: scriptWithSrc(`${chunkUrl}?v=2`)}),
      );

      assert.deepStrictEqual(errors, []);

      assert.deepStrictEqual(statuses(), [
        ["my_page_digest", "requested"],
        ["CCCCCCCC", "requested"],
      ]);
    });

    it("leaves a document's own script loading when a script with its path and an empty query string fails", () => {
      requireInitialScripts();

      Hologram.trackInitialScripts();

      const errors = errorsRaisedLater(() =>
        errorListener()({target: scriptWithSrc(`${chunkUrl}?`)}),
      );

      assert.deepStrictEqual(errors, []);

      assert.deepStrictEqual(statuses(), [
        ["my_page_digest", "requested"],
        ["CCCCCCCC", "requested"],
      ]);
    });

    it("leaves a document's own script loading when the shell recorded a failed script with its path and a fragment", () => {
      requireInitialScripts();
      globalThis.Hologram._failedScripts = [`${chunkUrl}#v2`];

      Hologram.trackInitialScripts();

      assert.deepStrictEqual(statuses(), [
        ["my_page_digest", "requested"],
        ["CCCCCCCC", "requested"],
      ]);
    });

    it("marks failed the document's own scripts that failed before it, from the URLs the shell recorded", () => {
      globalThis.Hologram._failedScripts = [chunkUrl, pageUrl];

      Hologram.trackInitialScripts();

      assert.deepStrictEqual(statuses(), [
        ["CCCCCCCC", "failed"],
        ["my_page_digest", "failed"],
      ]);
    });

    it("marks failed the document's own scripts served under a path of the app's own", () => {
      globalThis.Hologram._failedScripts = [
        url("/app/hologram/chunk-CCCCCCCC.js"),
      ];

      Hologram.trackInitialScripts();

      assert.deepStrictEqual(statuses(), [
        ["CCCCCCCC", "failed"],
        ["my_page_digest", "requested"],
      ]);
    });

    it("leaves the document's own scripts as they are when another tool's script whose file name ends with the same digest fails", () => {
      globalThis.Hologram._failedScripts = [url("/assets/widget-CCCCCCCC.js")];

      Hologram.trackInitialScripts();

      const onError = errorListener();
      onError({target: scriptWithSrc(url("/assets/widget-CCCCCCCC.js"))});

      assert.deepStrictEqual(statuses(), [
        ["CCCCCCCC", "requested"],
        ["my_page_digest", "requested"],
      ]);
    });

    it("marks failed the document's own scripts that failed before it when a script whose src isn't a URL failed too", () => {
      globalThis.Hologram._failedScripts = ["http://[", chunkUrl];

      Hologram.trackInitialScripts();

      errorListener()({
        target: {
          localName: "script",
          namespaceURI: "http://www.w3.org/1999/xhtml",
          src: "http://[",
        },
      });

      assert.deepStrictEqual(statuses(), [
        ["CCCCCCCC", "failed"],
        ["my_page_digest", "requested"],
      ]);
    });

    // Safari before version 17.
    it("marks failed the document's own scripts that failed before it where the browser has no URL.canParse", () => {
      const canParse = URL.canParse;
      delete URL.canParse;

      try {
        globalThis.Hologram._failedScripts = [chunkUrl];

        Hologram.trackInitialScripts();
      } finally {
        URL.canParse = canParse;
      }

      assert.deepStrictEqual(statuses(), [
        ["CCCCCCCC", "failed"],
        ["my_page_digest", "requested"],
      ]);
    });

    it("marks failed the document's own scripts that fail after it", () => {
      Hologram.trackInitialScripts();

      const onError = errorListener();
      onError({target: scriptWithSrc(chunkUrl)});
      onError({target: scriptWithSrc(pageUrl)});

      assert.deepStrictEqual(statuses(), [
        ["CCCCCCCC", "failed"],
        ["my_page_digest", "failed"],
      ]);
    });

    it("leaves the document's own scripts as they are when other scripts fail", () => {
      globalThis.Hologram._failedScripts = [
        url("/assets/app.js"),
        url("/hologram/chunk-DDDDDDDD.js"),
      ];

      Hologram.trackInitialScripts();

      errorListener()({
        target: scriptWithSrc(url("/hologram/page-MyPage-other.js")),
      });

      assert.deepStrictEqual(statuses(), [
        ["CCCCCCCC", "requested"],
        ["my_page_digest", "requested"],
      ]);
    });

    it("leaves the document's own scripts as they are when an element other than a script fails", () => {
      Hologram.trackInitialScripts();

      const image = document.createElement("img");
      image.src = chunkUrl;

      errorListener()({target: image});

      assert.deepStrictEqual(statuses(), [
        ["CCCCCCCC", "requested"],
        ["my_page_digest", "requested"],
      ]);
    });

    it("leaves the document's own scripts as they are when an SVG script fails or loads", () => {
      Hologram.trackInitialScripts();

      const svgScript = document.createElementNS(
        "http://www.w3.org/2000/svg",
        "script",
      );

      errorListener()({target: svgScript});
      loadListener()({target: svgScript});

      assert.deepStrictEqual(statuses(), [
        ["CCCCCCCC", "requested"],
        ["my_page_digest", "requested"],
      ]);
    });

    // A script that runs without announcing itself never defines anything, so nothing waiting for
    // it would ever be done.
    it("marks failed the document's own scripts that ran before it without announcing themselves, from the URLs the shell recorded", () => {
      globalThis.Hologram._loadedScripts = [chunkUrl, pageUrl];

      Hologram.trackInitialScripts();

      assert.deepStrictEqual(statuses(), [
        ["CCCCCCCC", "failed"],
        ["my_page_digest", "failed"],
      ]);
    });

    it("marks failed the document's own scripts that run after it without announcing themselves", () => {
      Hologram.trackInitialScripts();

      const onLoad = loadListener();
      onLoad({target: scriptWithSrc(chunkUrl)});
      onLoad({target: scriptWithSrc(pageUrl)});

      assert.deepStrictEqual(statuses(), [
        ["CCCCCCCC", "failed"],
        ["my_page_digest", "failed"],
      ]);
    });

    it("leaves the document's own scripts that ran and announced themselves as they are", () => {
      globalThis.Hologram.pendingScripts = [
        {define: () => null, digest: "CCCCCCCC"},
      ];

      ScriptRegistry.statuses.set("my_page_digest", "loaded");
      globalThis.Hologram._loadedScripts = [chunkUrl];

      Hologram.trackInitialScripts();

      loadListener()({target: scriptWithSrc(pageUrl)});

      assert.deepStrictEqual(statuses(), [
        ["CCCCCCCC", "requested"],
        ["my_page_digest", "loaded"],
      ]);
    });

    it("leaves the document's own scripts as they are when other scripts or other elements load", () => {
      globalThis.Hologram._loadedScripts = [url("/hologram/chunk-DDDDDDDD.js")];

      Hologram.trackInitialScripts();

      const image = document.createElement("img");
      image.src = chunkUrl;

      const onLoad = loadListener();
      onLoad({target: scriptWithSrc(url("/assets/app.js"))});
      onLoad({target: image});

      assert.deepStrictEqual(statuses(), [
        ["CCCCCCCC", "requested"],
        ["my_page_digest", "requested"],
      ]);
    });
  });
});
