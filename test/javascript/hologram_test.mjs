"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedErrorAsync,
  assertRaisedLater,
  clearIdentityTracker,
  contextFixture,
  defineRuntimeGlobals,
  encodedSubscriptionReceiptKey,
  errorsRaisedLater,
  ownUrl,
  registerWebApis,
  setDataLayer,
  sinon,
  snapshotKeyOf,
  UUID_REGEX,
  waitForEventLoop,
} from "./support/helpers.mjs";

import ActionLock from "../../assets/js/action_lock.mjs";
import ActionQueue from "../../assets/js/action_queue.mjs";
import App from "../../assets/js/app.mjs";
import AssetPathRegistry from "../../assets/js/asset_path_registry.mjs";
import BackForward from "../../assets/js/back_forward.mjs";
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
import PageSnapshots from "../../assets/js/page_snapshots.mjs";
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

describe("Hologram", () => {
  // The page a test starts with stands under the address bar's URL. The runtime sets the failure
  // handler when the document starts, which runs once per file.
  beforeEach(() => {
    BackForward.isPageAtLocation = true;
    BackForward.isPopstateComing = false;
    BackForward.isSessionSnapshotMoveStarted = true;
    BackForward.pageUrl = ownUrl();

    ScriptRegistry.failureHandler = (digest) =>
      Hologram.handleScriptFailure(digest);
  });

  // A script a test requested keeps its path, which a later test marking the script failed would
  // report the failure with.
  afterEach(() => {
    BackForward.isPageAtLocation = false;
    BackForward.isPopstateComing = false;
    BackForward.isSessionSnapshotMoveStarted = false;
    BackForward.pageUrl = null;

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
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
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

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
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

    // A render can run while an async action waits, and write the props and derived fields it
    // computes to the registry. The action's result changes only its state.
    it("keeps the props and derived fields a render put while an async action waited", async () => {
      registered(cid1);

      let settle, started;

      callNamedFunctionStub.callsFake((_module, _fun, args, _context) => {
        started = Type.listToArray(args)[2];
        return new Promise((resolve) => (settle = resolve));
      });

      const result = Hologram.executeAction(actionFor(cid1));

      const newProps = Type.map([[Type.atom("prop_a"), Type.integer(1)]]);
      const newDerived = Type.map([[Type.atom("double"), Type.integer(2)]]);
      const newState = Type.map();

      ComponentRegistry.putComponentProps(cid1, newProps);
      ComponentRegistry.putComponentDerived(cid1, newDerived);

      settle(Erlang_Maps["put/3"](Type.atom("state"), newState, started));
      await result;

      const componentStruct = ComponentRegistry.getComponentStruct(cid1);

      assert.strictEqual(
        Type.mapGet(componentStruct, Type.atom("state")),
        newState,
      );

      assert.strictEqual(
        Type.mapGet(componentStruct, Type.atom("props")),
        newProps,
      );

      assert.strictEqual(
        Type.mapGet(componentStruct, Type.atom("derived")),
        newDerived,
      );
    });

    // A benchmark puts the array there before the page script runs.
    describe("with a timings array", () => {
      afterEach(() => {
        delete globalThis.Hologram.timings;
      });

      it("records the action's name and time", () => {
        globalThis.Hologram.timings = [];

        Hologram.executeAction(actionFor(registered(cid1)));

        assert.strictEqual(globalThis.Hologram.timings.length, 1);

        const entry = globalThis.Hologram.timings[0];

        assert.strictEqual(entry.kind, "action");
        assert.strictEqual(entry.name, "test_action");
        assert.isAtLeast(entry.ms, 0);
        assert.isAtLeast(entry.at, entry.ms);
      });

      // Profiling logs a line per call of an IR-encoded function only.
      it("runs the action with profiling off", () => {
        globalThis.Hologram.timings = [];

        let isProfilingEnabled = null;

        callNamedFunctionStub.callsFake((_module, _fun, _args, _context) => {
          isProfilingEnabled = globalThis.Hologram.isProfilingEnabled;
          return Type.componentStruct({state: Type.map()});
        });

        Hologram.executeAction(actionFor(registered(cid1)));

        assert.isFalse(isProfilingEnabled);
      });
    });

    describe("without a timings array", () => {
      it("records nothing", () => {
        Hologram.executeAction(actionFor(registered(cid1)));

        assert.isUndefined(globalThis.Hologram.timings);
      });

      it("runs the action with profiling on", () => {
        let isProfilingEnabled = null;

        callNamedFunctionStub.callsFake((_module, _fun, _args, _context) => {
          isProfilingEnabled = globalThis.Hologram.isProfilingEnabled;
          return Type.componentStruct({state: Type.map()});
        });

        Hologram.executeAction(actionFor(registered(cid1)));

        assert.isTrue(isProfilingEnabled);
      });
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
          Type.listToArray(callNamedFunctionStub.firstCall.args[2])[2],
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
          if (Type.atomToString(fun) !== "action") {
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
          .filter((call) => Type.atomToString(call.args[1]) === "action")
          .map((call) => Type.atomToString(Type.listHead(call.args[2])));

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
            bodies[Type.atomToString(Type.listHead(args))](),
          );

        const callsOf = (name) =>
          callNamedFunctionStub
            .getCalls()
            .filter(
              (call) => Type.atomToString(Type.listHead(call.args[2])) === name,
            ).length;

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
        Type.atomToString(fun) === "action"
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

    it("stores the result with no next action, next command or next page", () => {
      const fetchPageStub = sinon.stub(Client, "fetchPage");

      sinon.stub(Client, "sendCommand");
      sinon.stub(Hologram, "scheduleAction");

      registered(cid1);

      const result = Type.componentStruct({
        nextAction: Type.actionStruct({
          name: Type.atom("the_next_action"),
          params: Type.map(),
          target: cid1,
          delay: Type.integer(5),
        }),
        nextCommand: Type.commandStruct({
          name: Type.atom("the_next_command"),
          params: Type.map(),
          target: cid1,
        }),
        nextPage: module7,
      });

      // Only the action is stubbed: building the next page's path calls the page's module.
      callNamedFunctionStub.callsFake((module, fun, args, context) =>
        Type.atomToString(fun) === "action"
          ? result
          : callNamedFunctionStub.wrappedMethod.call(
              Interpreter,
              module,
              fun,
              args,
              context,
            ),
      );

      Hologram.executeAction(actionFor(cid1));

      assert.deepStrictEqual(
        ComponentRegistry.getComponentStruct(cid1),
        Type.componentStruct(),
      );

      sinon.assert.calledOnceWithMatch(fetchPageStub, module7);
    });

    it("navigates once when another action runs after the one that put the next page", () => {
      const fetchPageStub = sinon.stub(Client, "fetchPage");

      registered(cid1);

      let isNextPagePut = false;

      // The first action puts the next page, the second returns the struct it was given. Building
      // the next page's path calls the page's module, so it isn't stubbed.
      callNamedFunctionStub.callsFake((module, fun, args, context) => {
        if (Type.atomToString(fun) !== "action") {
          return callNamedFunctionStub.wrappedMethod.call(
            Interpreter,
            module,
            fun,
            args,
            context,
          );
        }

        if (isNextPagePut) {
          return Type.listToArray(args)[2];
        }

        isNextPagePut = true;

        return Type.componentStruct({nextPage: module7});
      });

      Hologram.executeAction(actionFor(cid1));
      Hologram.executeAction(actionFor(cid1));

      sinon.assert.calledOnceWithMatch(fetchPageStub, module7);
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
        callNamedFunctionStub
          .getCalls()
          .map((call) => Type.listHead(call.args[2]));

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
          Type.atomToString(fun) === "action"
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

        assert.deepStrictEqual(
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

        assert.deepStrictEqual(
          ComponentRegistry.getComponentStruct(cid1),
          originalStruct,
        );
      });

      // The mirror of the case above: a history restore moves the registry's side on while the
      // left page's markup is still on screen.
      it("drops the result while a history restore away from its page is still in flight", async () => {
        await settleAfterNavigation({domEpoch: 0});

        assert.deepStrictEqual(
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
      button: 0,
      clientX: 10,
      clientY: 20,
      isPrimary: true,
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
      Hologram.releaseClickHold();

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
          Type.mapGet(action, Type.atom("name")),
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

    describe("prefetch page action", () => {
      // Spec DOM: [expression: {[action: :__prefetch_page__, params: %{to: MyPage}]}],
      // which is equivalent to [{:expression, {[{:action, :__prefetch_page__}, {:params, %{to: MyPage}}]}}]
      const prefetchSpecDom = Type.keywordList([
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

      // The presses that can't become a click that navigates.
      const notNavigatingPresses = [
        ["a middle button press", {button: 1}],
        ["a right button press", {button: 2}],
        ["a press with alt held", {altKey: true}],
        ["a press with ctrl held", {ctrlKey: true}],
        ["a press with meta held", {metaKey: true}],
        ["a press with shift held", {shiftKey: true}],
        [
          "a press of a second finger",
          {isPrimary: false, pointerType: "touch"},
        ],
      ];

      it("runs for a plain mouse press", () => {
        const dispatch = Hologram.handleUiEvent(
          notIgnoredEvent,
          "pointerdown",
          prefetchSpecDom,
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

      it("runs for a press of the first finger", () => {
        const dispatch = Hologram.handleUiEvent(
          {...notIgnoredEvent, pointerType: "touch"},
          "pointerdown",
          prefetchSpecDom,
          defaultTarget,
        );

        dispatch();

        sinon.assert.calledOnce(executePrefetchPageActionStub);
      });

      for (const [name, eventProps] of notNavigatingPresses) {
        it(`doesn't run for ${name}`, () => {
          const dispatch = Hologram.handleUiEvent(
            {...notIgnoredEvent, ...eventProps},
            "pointerdown",
            prefetchSpecDom,
            defaultTarget,
          );

          dispatch();

          sinon.assert.notCalled(executePrefetchPageActionStub);
        });

        it(`leaves an app's own action to run for ${name}`, () => {
          const dispatch = Hologram.handleUiEvent(
            {...notIgnoredEvent, ...eventProps},
            "pointerdown",
            actionSpecDom,
            defaultTarget,
          );

          dispatch();

          sinon.assert.calledOnce(executeActionStub);
        });
      }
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

    describe("while a click is held", () => {
      const specDomOf = (entries) =>
        Type.keywordList([
          [
            Type.atom("expression"),
            Type.tuple([
              Type.keywordList(
                entries.map(([key, value]) => [Type.atom(key), value]),
              ),
            ]),
          ],
        ]);

      const toModule7 = Type.map([[Type.atom("to"), module7]]);

      // What a click on <Link to={Module7}> dispatches.
      const linkSpecDom = specDomOf([
        ["action", Type.atom("__load_prefetched_page__")],
        ["params", toModule7],
      ]);

      // What a pointerdown on <Link to={Module7}> dispatches.
      const prefetchSpecDom = specDomOf([
        ["action", Type.atom("__prefetch_page__")],
        ["params", toModule7],
      ]);

      const dispatchClick = (specDom) =>
        Hologram.handleUiEvent(
          notIgnoredEvent,
          eventType,
          specDom,
          defaultTarget,
        )();

      beforeEach(() => {
        Hologram.holdForClick(new window.MouseEvent("click"), {}, 0);
      });

      it("actions, commands and links wait and run in the order they were dispatched", () => {
        dispatchClick(linkSpecDom);
        dispatchClick(commandSpecDom);
        dispatchClick(actionSpecDom);

        sinon.assert.notCalled(executeLoadPrefetchedPageActionStub);
        sinon.assert.notCalled(clientSendCommandStub);
        sinon.assert.notCalled(executeActionStub);

        Hologram.releaseClickHold();

        sinon.assert.calledOnce(executeLoadPrefetchedPageActionStub);

        assert.equal(
          executeLoadPrefetchedPageActionStub.firstCall.args[1],
          notIgnoredEvent.target,
        );

        sinon.assert.calledOnceWithExactly(
          clientSendCommandStub,
          expectedCommand,
          Hologram.domEpoch,
        );

        sinon.assert.calledOnce(executeActionStub);

        sinon.assert.callOrder(
          executeLoadPrefetchedPageActionStub,
          clientSendCommandStub,
          executeActionStub,
        );
      });

      it("an action with a delay is scheduled at the release", () => {
        dispatchClick(
          specDomOf([
            ["action", Type.atom("my_action")],
            ["delay", Type.integer(100)],
          ]),
        );

        sinon.assert.notCalled(scheduleActionStub);

        Hologram.releaseClickHold();

        sinon.assert.calledOnce(scheduleActionStub);
      });

      it("a prefetch doesn't wait", () => {
        dispatchClick(prefetchSpecDom);

        sinon.assert.calledOnce(executePrefetchPageActionStub);
      });

      it("a link takes over from an earlier navigation at the click", () => {
        const earlierNavigation = Hologram.beginNavigation();

        dispatchClick(linkSpecDom);

        assert.isAbove(Hologram.navigationCount, earlierNavigation);
      });

      it("an action or a command takes over from no navigation at the click", () => {
        const earlierNavigation = Hologram.beginNavigation();

        dispatchClick(actionSpecDom);
        dispatchClick(commandSpecDom);

        assert.equal(Hologram.navigationCount, earlierNavigation);
      });

      it("a dispatch that raises stops no later one, and the first error is raised", () => {
        executeActionStub.throws(new Error("action failed"));
        clientSendCommandStub.throws(new Error("command failed"));

        dispatchClick(actionSpecDom);
        dispatchClick(commandSpecDom);
        dispatchClick(linkSpecDom);

        assert.throws(
          () => Hologram.releaseClickHold(),
          Error,
          "action failed",
        );

        sinon.assert.calledOnce(clientSendCommandStub);
        sinon.assert.calledOnce(executeLoadPrefetchedPageActionStub);
      });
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
    // BackForward.handlePopstateEvent()).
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
          Type.atomToString(Type.tupleGet(toParam, 0)),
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

        originalHistoryId = BackForward.historyId;
        BackForward.historyId = "history-left-page";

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
        BackForward.historyId = originalHistoryId;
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
          PageSnapshots.key(historyId, url),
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

        return BackForward.historyId;
      };

      beforeEach(() => {
        originalHistoryId = BackForward.historyId;
        originalPagePath = BackForward.pagePath;
        originalPageUrl = BackForward.pageUrl;
        originalUrl = window.location.href;

        // The tests have no OPFS, whose write fails and is logged.
        consoleErrorStub = sinon.stub(console, "error");
        reloadStub = sinon.stub(BackForward, "reloadHistoryEntry");

        // A page is on screen, under an entry of its own, so leaving it saves it.
        pageModuleStub = sinon
          .stub(Hologram, "pageModule")
          .returns(Type.atom("Elixir.Hologram.Test.Fixtures.PageLeft"));

        BackForward.historyId = "history-left-page";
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
        BackForward.historyId = originalHistoryId;
        Hologram.isPageOnItsWay = false;
        BackForward.pagePath = originalPagePath;
        BackForward.pageUrl = originalPageUrl;
      });

      it("is not saved under its entry on a popstate", async () => {
        const historyId = await showPage("/target", "on-its-way-1");

        await BackForward.handlePopstateEvent({state: "history-elsewhere"});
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
        BackForward.historyId = "history-restored";
        BackForward.pageUrl = "/restored";
        history.replaceState("history-restored", "", "/restored");
        pageModuleStub.returns(restoredPageModule);

        Hologram.handleBeforeunloadEvent();

        BackForward.historyId = "history-left-page";
        BackForward.pageUrl = "/left";
        pageModuleStub.returns(leftPageModule);

        // The restore waits for the digest the server serves the entry's page under.
        const fetchPageDigestStub = sinon
          .stub(Client, "fetchPageDigest")
          .returns(new Promise(() => {}));

        try {
          BackForward.handlePopstateEvent({state: "history-restored"});
          await waitForEventLoop();

          assert.deepStrictEqual(
            Hologram.loadingPageModule,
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
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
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

      it("runs a broadcast that arrives once the page is mounted", async () => {
        const originalComponentsEpoch = Hologram.componentsEpoch;

        try {
          await Hologram.loadNewPage("/target", {
            ...payloadFor("broadcast-after-mount"),
            pageModule: serialized(pageModule),
          });

          runFrames();

          ScriptRegistry.statuses.set("broadcast-after-mount", "loaded");
          MountGate.settle();
          runFrames();

          const broadcast = actionNamed("broadcast_action");
          Hologram.schedulePushedAction(broadcast, []);
          await waitForEventLoop();

          sinon.assert.calledOnceWithExactly(
            executeActionStub,
            broadcast,
            Hologram.domEpoch,
            actorKeyChanges,
          );

          sinon.assert.notCalled(warnStub);
        } finally {
          Hologram.componentsEpoch = originalComponentsEpoch;
        }
      });

      // A pushed action was sent for the user the tab followed when it arrived, whatever its epoch.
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
        const originalHistoryId = BackForward.historyId;
        const originalPagePath = BackForward.pagePath;

        try {
          await Hologram.loadNewPage("/target-path", payloadFor("path"));

          assert.equal(BackForward.pagePath, "/target-path");
        } finally {
          BackForward.historyId = originalHistoryId;
          BackForward.pagePath = originalPagePath;
        }
      });

      // A snapshot of the page is kept under it.
      it("records the URL the page is shown under", async () => {
        const originalHistoryId = BackForward.historyId;
        const originalPagePath = BackForward.pagePath;
        const originalState = history.state;
        const originalUrl = window.location.href;

        BackForward.isPageAtLocation = false;

        try {
          await Hologram.loadNewPage(
            "/target-path?tab=1#section",
            payloadFor("url"),
          );

          assert.isTrue(BackForward.isPageAtLocation);
          assert.equal(BackForward.pageUrl, "/target-path?tab=1");
        } finally {
          BackForward.historyId = originalHistoryId;
          BackForward.pagePath = originalPagePath;
          history.replaceState(originalState, null, originalUrl);
        }
      });

      // A popstate listener of the app's that runs before Hologram's can stop the event.
      it("ends the wait for a popstate that app code stopped", async () => {
        const originalHistoryId = BackForward.historyId;
        const originalPagePath = BackForward.pagePath;
        const originalState = history.state;
        const originalUrl = window.location.href;

        let listener;

        globalThis.navigation = {
          addEventListener: (_eventName, callback) => {
            listener = callback;
          },
        };

        try {
          BackForward.listenForEntryChange();
          listener({navigationType: "traverse"});

          await Hologram.loadNewPage("/target-path", payloadFor("stopped"));

          // App code changes the URL of the page shown.
          history.replaceState(history.state, null, "/target-path?filter=x");
          listener({navigationType: "replace"});

          assert.equal(BackForward.pageUrl, "/target-path?filter=x");
        } finally {
          delete globalThis.navigation;
          BackForward.historyId = originalHistoryId;
          BackForward.pagePath = originalPagePath;
          history.replaceState(originalState, null, originalUrl);
        }
      });

      it("records the URL of the entry the page goes into", async () => {
        const originalHistoryId = BackForward.historyId;
        const originalPagePath = BackForward.pagePath;

        const originalState = history.state;
        const originalUrl = window.location.href;
        const originalLength = history.length;

        BackForward.isPageAtLocation = false;

        try {
          await Hologram.loadNewPage(
            "/entry-path?tab=1",
            payloadFor("entry-url"),
            0,
            "history-entry-url",
          );

          assert.equal(history.length, originalLength);
          assert.equal(history.state, "history-entry-url");
          assert.isTrue(BackForward.isPageAtLocation);
          assert.equal(BackForward.pageUrl, "/entry-path?tab=1");
        } finally {
          BackForward.historyId = originalHistoryId;
          BackForward.pagePath = originalPagePath;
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
            Type.atomToString(Hologram.loadingPageModule),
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

          let digestStub, instanceId, restoring;

          // The restore waits for the page's bundle, which restoredBundleArrives() brings.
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

            restoring = BackForward.handlePopstateEvent({state: historyId});
            await waitForEventLoop();
          };

          const restoredBundleArrives = async (pageDigest) => {
            globalThis.Hologram.pendingScripts = [
              {define: () => null, digest: pageDigest},
            ];

            ScriptRegistry.defineLoaded({});

            await restoring;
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
            const mountWhenReady = sinon.stub(Hologram, "mountWhenReady");
            dataLayer.isRenderedForPreviousUser = true;

            try {
              await restore("history-snapshot-5", "restored-5");
              await restoredBundleArrives("restored-5");
            } finally {
              mark.restore();
              mountWhenReady.restore();
            }

            sinon.assert.calledOnce(mountWhenReady);
            sinon.assert.calledOnce(mark);
          });

          it("takes the page as it was saved when a page rendered since the move", async () => {
            const mark = sinon.stub(ComponentRegistry, "markForPreviousUser");
            const mountWhenReady = sinon.stub(Hologram, "mountWhenReady");
            dataLayer.isRenderedForPreviousUser = false;

            try {
              await restore("history-snapshot-6", "restored-6");
              await restoredBundleArrives("restored-6");
            } finally {
              mark.restore();
              mountWhenReady.restore();
            }

            sinon.assert.calledOnce(mountWhenReady);
            sinon.assert.notCalled(mark);
          });

          it("asks for the entry's page rather than mounting the old user's state", async () => {
            await restore("history-snapshot-1", "restored-1");

            IdentityTracker.observe("2.tag-2");
            await restoredBundleArrives("restored-1");

            sinon.assert.calledOnce(fetchPageStub);

            assert.deepStrictEqual(
              Type.tupleGet(fetchPageStub.firstCall.args[0], 0),
              snapshotModule,
            );

            sinon.assert.notCalled(dataLayer.restore);
            sinon.assert.notCalled(reloadStub);
          });

          // Both pages hold a "page" component, so the cid alone doesn't tell them apart.
          it("drops a broadcast that arrives while the page's bundle loads, and keeps one that arrives once the page is restored", async () => {
            const executeAction = sinon.stub(Hologram, "executeAction");
            const mountWhenReady = sinon.stub(Hologram, "mountWhenReady");
            const warn = sinon.stub(console, "warn");

            const broadcastNamed = (name) =>
              Type.actionStruct({
                name: Type.atom(name),
                params: Type.map(),
                target: Type.bitstring("page"),
              });

            ActionQueue.entries = [];
            Hologram.componentsEpoch = Hologram.registryEpoch;

            try {
              await restore("history-snapshot-7", "restored-7");

              Hologram.schedulePushedAction(broadcastNamed("early"), []);
              await waitForEventLoop();

              assert.deepStrictEqual(ActionQueue.entries, []);

              sinon.assert.calledOnceWithExactly(
                warn,
                "Hologram: dropped an action dispatched on a page that has been left:",
                ":early",
              );

              await restoredBundleArrives("restored-7");

              Hologram.schedulePushedAction(broadcastNamed("late"), []);
              await waitForEventLoop();

              sinon.assert.calledOnce(mountWhenReady);
              sinon.assert.calledOnce(warn);
              sinon.assert.notCalled(executeAction);

              assert.deepStrictEqual(ActionQueue.entries, [
                {
                  action: broadcastNamed("late"),
                  epoch: Hologram.registryEpoch,
                  actorKeyChanges: 0,
                  isPushed: true,
                },
              ]);
            } finally {
              ActionQueue.entries = [];
              Hologram.componentsEpoch = 0;
              warn.restore();
              mountWhenReady.restore();
              executeAction.restore();
            }
          });

          // The answers are the left page's, and no mount data comes to say it was left. The call
          // raises so the mount stops there, before it registers the page for the tests after.
          it("mounts the restored page in the left one's place", async () => {
            dataLayer.mountRestoredPage.throws(new Error("mount failed"));

            await restore("history-snapshot-answers", "restored-answers");

            sinon.assert.notCalled(dataLayer.mountRestoredPage);

            let error = null;

            try {
              await restoredBundleArrives("restored-answers");
            } catch (caught) {
              error = caught;
            } finally {
              Hologram.isMounting = false;
            }

            assert.strictEqual(error?.message, "mount failed");
            sinon.assert.calledOnce(dataLayer.mountRestoredPage);
          });

          // A page that never got to mount left its data behind.
          it("doesn't mistake a page it took over from for the one to ask for", async () => {
            await showPage("abandoned-1");
            await restore("history-snapshot-2", "restored-2");

            IdentityTracker.observe("2.tag-2");
            await restoredBundleArrives("restored-2");

            sinon.assert.calledOnce(fetchPageStub);

            assert.deepStrictEqual(
              Type.tupleGet(fetchPageStub.firstCall.args[0], 0),
              snapshotModule,
            );
          });

          // The page that answers is the one left next, and is saved where it was scrolled to.
          it("doesn't take the position of the restore it gave up on for the page that answers", async () => {
            await restore("history-snapshot-4", "restored-4", [0, 640]);

            IdentityTracker.observe("2.tag-2");
            await restoredBundleArrives("restored-4");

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
              sessionStorage.getItem(snapshotKeyOf(BackForward.historyId)),
            );

            assert.deepStrictEqual(savedSnapshot.scrollPosition, [0, 0]);
          });

          // The restore it gave up on must not make the page it asked for skip its mount data.
          it("mounts the page that answers with that page's data", async () => {
            await restore("history-snapshot-3", "restored-3");

            IdentityTracker.observe("2.tag-2");
            await restoredBundleArrives("restored-3");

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

        originalHistoryId = BackForward.historyId;
        BackForward.historyId = "history-left-page";

        pushStateStub = sinon.stub(history, "pushState");
      });

      afterEach(() => {
        pushStateStub.restore();

        BackForward.historyId = originalHistoryId;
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

        originalHistoryId = BackForward.historyId;
        BackForward.historyId = "history-left-page";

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

        BackForward.historyId = originalHistoryId;
        delete window.requestAnimationFrame;
        Hologram.virtualDocument = null;
        sessionStorage.clear();
        removeBundleScripts();
      });

      // A click on a link, then Back before the clicked page's frame.
      it("leaves the page off screen when the browser went back or forward before its frame", async () => {
        await Hologram.loadNewPage("/clicked", payloadFor("superseded-1"));
        await BackForward.handlePopstateEvent({state: "history-elsewhere"});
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

          await BackForward.handlePopstateEvent({state: "history-elsewhere"});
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

        await BackForward.handlePopstateEvent({state: "history-elsewhere"});
        runFrames();

        sinon.assert.notCalled(replaceStateStub);
        assert.equal(BackForward.historyId, "history-left-page");
      });

      // A Back between #fragments of the page on screen is still what the visitor did last.
      it("leaves the page off screen when the browser moved between #fragments before its frame", async () => {
        await Hologram.loadNewPage("/clicked", payloadFor("superseded-5"));
        await BackForward.handlePopstateEvent({state: "history-left-page"});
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
        await BackForward.handlePopstateEvent({state: "history-elsewhere"});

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
          await BackForward.handlePopstateEvent({state: "history-superseded"});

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
          LiveReload.pageBundleDigests.delete(
            Type.atomToString(pageSnapshot.pageModule),
          );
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
          await BackForward.handlePopstateEvent({state: "history-waiting"});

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
        originalHistoryId = BackForward.historyId;
        originalPagePath = BackForward.pagePath;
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
        BackForward.historyId = originalHistoryId;
        BackForward.pagePath = originalPagePath;
        Hologram.virtualDocument = null;
        LiveReload.pageBundleDigests.delete(Type.atomToString(errorPageModule));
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
        originalHistoryId = BackForward.historyId;
        originalPagePath = BackForward.pagePath;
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
        BackForward.historyId = originalHistoryId;
        BackForward.pagePath = originalPagePath;
        Hologram.virtualDocument = null;
        LiveReload.pageBundleDigests.delete(
          Type.atomToString(receiptsPageModule),
        );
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
        originalHistoryId = BackForward.historyId;
        originalPagePath = BackForward.pagePath;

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
        BackForward.historyId = originalHistoryId;
        Hologram.pageIdentityPeriod = null;
        BackForward.pagePath = originalPagePath;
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

        assert.isNotNull(Hologram.loadingPageModule);

        announceBundle(payload);

        assert.isNull(Hologram.loadingPageModule);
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
          Hologram.loadingPageModule,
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
        const pageHistoryId = BackForward.historyId;

        await mountPage(errorPagePayload());
        const errorPageHistoryId = BackForward.historyId;

        assert.isNotNull(overlay());

        renderStub.callsFake(() => assert.isNull(overlay()));

        await BackForward.handlePopstateEvent({state: pageHistoryId});
        runFrame();

        assert.isNull(overlay());

        await BackForward.handlePopstateEvent({state: errorPageHistoryId});
        runFrame();

        sinon.assert.callCount(renderStub, 4);
        assert.isNull(overlay());
      });

      it("is dropped when Back leaves the error page before it mounts", async () => {
        await mountPage(pagePayload("Page"));
        const pageHistoryId = BackForward.historyId;

        await showPage(errorPagePayload());
        await BackForward.handlePopstateEvent({state: pageHistoryId});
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

        // The mount data of a page that never mounted, which the next test's mount would read.
        Hologram.ingestBootData();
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

  describe("handleBeforeunloadEvent()", () => {
    let executeActionStub, saveEtsStub, savePageSnapshotStub;

    const actionSpecDom = Type.keywordList([
      [Type.atom("text"), Type.bitstring("my_action")],
    ]);

    beforeEach(() => {
      ActionQueue.entries = [];
      Hologram.isEtsRestored = true;

      executeActionStub = sinon.stub(Hologram, "executeAction");
      saveEtsStub = sinon.stub(Hologram, "saveEts");
      savePageSnapshotStub = sinon.stub(BackForward, "savePageSnapshot");

      const event = new window.MouseEvent("click");
      Hologram.holdForClick(event, {}, 0);
      Hologram.handleUiEvent(event, "click_outside", actionSpecDom, cid1)();
    });

    afterEach(() => {
      Hologram.releaseClickHold();
      ActionQueue.entries = [];
      Hologram.isEtsRestored = false;
      sinon.restore();
    });

    it("runs the actions held for a click before it saves the page", () => {
      sinon.assert.notCalled(executeActionStub);

      Hologram.handleBeforeunloadEvent();

      sinon.assert.calledOnce(executeActionStub);
      sinon.assert.calledOnceWithExactly(savePageSnapshotStub, true);
      sinon.assert.calledOnce(saveEtsStub);

      sinon.assert.callOrder(
        executeActionStub,
        savePageSnapshotStub,
        saveEtsStub,
      );
    });

    it("saves the page and the ETS tables when a held action raises", () => {
      executeActionStub.throws(new Error("action failed"));

      assert.throws(
        () => Hologram.handleBeforeunloadEvent(),
        Error,
        "action failed",
      );

      sinon.assert.calledOnceWithExactly(savePageSnapshotStub, true);
      sinon.assert.calledOnce(saveEtsStub);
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

  describe("holdForClick() and releaseClickHold()", () => {
    let clock, container, executeActionStub;

    // The bound element, which needs no more than an identity here.
    const menu = {};

    const dispatch = (name, event) =>
      Hologram.handleUiEvent(
        event,
        "click",
        Type.keywordList([[Type.atom("text"), Type.bitstring(name)]]),
        cid1,
      )();

    const executedNames = () =>
      executeActionStub
        .getCalls()
        .map((call) =>
          Type.atomToString(Type.mapGet(call.args[0], Type.atom("name"))),
        );

    // Stands in for a $click_outside binding.
    const holdAndClose = (event) => {
      if (Hologram.holdForClick(event, menu, 0)) {
        dispatch("close", event);
      }
    };

    const fixture = (html) => {
      container.innerHTML = html;

      return container.querySelector("#target");
    };

    const assertReleasedByClick = (target) => {
      target.click();

      assert.isNull(Hologram.clickHold);
      assert.deepStrictEqual(executedNames(), ["close"]);
    };

    const assertReleasedByTimer = (target) => {
      target.click();

      assert.isNotNull(Hologram.clickHold);
      assert.deepStrictEqual(executedNames(), []);

      clock.tick(0);

      assert.isNull(Hologram.clickHold);
      assert.deepStrictEqual(executedNames(), ["close"]);
    };

    beforeEach(() => {
      clock = sinon.useFakeTimers({shouldClearNativeTimers: true});
      ActionQueue.entries = [];
      executeActionStub = sinon.stub(Hologram, "executeAction");

      container = document.createElement("div");
      document.body.appendChild(container);
      document.addEventListener("click", holdAndClose, true);
    });

    afterEach(() => {
      document.removeEventListener("click", holdAndClose, true);
      container.remove();

      Hologram.releaseClickHold();
      ActionQueue.entries = [];
      clock.restore();
      sinon.restore();
    });

    it("releases at the end of the click, after what the click dispatches", () => {
      const button = fixture('<button id="target"></button>');
      let executedOnTheWay;

      button.addEventListener("click", (event) => dispatch("button", event));

      container.addEventListener("click", (event) => {
        dispatch("ancestor", event);
        executedOnTheWay = executedNames();
      });

      button.click();

      assert.deepStrictEqual(executedOnTheWay, []);
      assert.isNull(Hologram.clickHold);
      assert.deepStrictEqual(executedNames(), ["close", "button", "ancestor"]);
      assert.equal(clock.countTimers(), 0);
    });

    it("releases at the end of the click for an element that is no form control", () => {
      assertReleasedByClick(fixture('<p id="target"></p>'));
    });

    it("releases at the end of a click on the document", () => {
      document.dispatchEvent(new window.MouseEvent("click", {bubbles: true}));

      assert.isNull(Hologram.clickHold);
      assert.deepStrictEqual(executedNames(), ["close"]);
    });

    it("releases at the end of a click whose default was prevented", () => {
      const input = fixture('<input id="target" type="checkbox">');
      input.addEventListener("click", (event) => event.preventDefault());

      assertReleasedByClick(input);
    });

    it("waits for the timer for an input, until after its change event", () => {
      const input = fixture('<input id="target" type="checkbox">');

      input.addEventListener("change", (event) => dispatch("change", event));

      input.click();
      assert.deepStrictEqual(executedNames(), []);

      clock.tick(0);
      assert.deepStrictEqual(executedNames(), ["close", "change"]);
    });

    it("waits for the timer for a form's button, until after the submit event", () => {
      const button = fixture('<form><button id="target"></button></form>');

      button.form.addEventListener("submit", (event) => {
        event.preventDefault();
        dispatch("submit", event);
      });

      button.click();
      assert.deepStrictEqual(executedNames(), []);

      clock.tick(0);
      assert.deepStrictEqual(executedNames(), ["close", "submit"]);
    });

    it("waits for the timer for a button that opens a popover", () => {
      assertReleasedByTimer(
        fixture('<button id="target" popovertarget="popover"></button>'),
      );
    });

    it("waits for the timer for a button that runs a command on a dialog", () => {
      assertReleasedByTimer(
        fixture(
          '<button id="target" commandfor="dialog" command="show-modal"></button>',
        ),
      );
    });

    it("waits for the timer for an element inside a label", () => {
      assertReleasedByTimer(
        fixture('<label><span id="target"></span></label>'),
      );
    });

    it("waits for the timer when the click's propagation is stopped", () => {
      const button = fixture('<button id="target"></button>');
      button.addEventListener("click", (event) => event.stopPropagation());

      assertReleasedByTimer(button);
    });

    it("isn't released by another click made while the click is on its way", () => {
      const button = fixture(
        '<button id="target"></button><button id="other"></button>',
      );

      let isHeldAfterOtherClick;

      button.addEventListener("click", () => {
        container.querySelector("#other").click();
        isHeldAfterOtherClick = Hologram.clickHold !== null;
      });

      button.click();

      assert.isTrue(isHeldAfterOtherClick);
      assert.isNull(Hologram.clickHold);
    });

    it("keeps the hold of the first click when another one comes", () => {
      const addEventListenerSpy = sinon.spy(window, "addEventListener");
      const click = new window.MouseEvent("click");

      Hologram.holdForClick(click, menu, 0);
      Hologram.holdForClick(new window.MouseEvent("click"), menu, 1);

      sinon.assert.calledOnce(addEventListenerSpy);
      assert.equal(clock.countTimers(), 1);

      // The hold is still the first click's.
      window.dispatchEvent(click);
      assert.isNull(Hologram.clickHold);
    });

    it("leaves no timer or listener behind when released early", () => {
      const removeEventListenerSpy = sinon.spy(window, "removeEventListener");

      Hologram.holdForClick(new window.MouseEvent("click"), menu, 0);
      Hologram.releaseClickHold();

      assert.isNull(Hologram.clickHold);
      assert.equal(clock.countTimers(), 0);
      sinon.assert.calledOnceWithMatch(removeEventListenerSpy, "click");
    });

    it("lets each binding dispatch once in a hold", () => {
      const click = new window.MouseEvent("click");

      assert.isTrue(Hologram.holdForClick(click, menu, 0));
      assert.isFalse(Hologram.holdForClick(click, menu, 0));

      // Another binding on the same element, and the same slot of another element.
      assert.isTrue(Hologram.holdForClick(click, menu, 1));
      assert.isTrue(Hologram.holdForClick(click, {}, 0));

      Hologram.releaseClickHold();
      assert.isTrue(Hologram.holdForClick(click, menu, 0));
    });

    it("lets a held dispatch start a hold of its own", () => {
      executeActionStub.onFirstCall().callsFake(() => {
        container.querySelector("#other").click();
      });

      fixture(
        '<button id="target"></button><button id="other"></button>',
      ).click();

      assert.isNull(Hologram.clickHold);
      assert.equal(clock.countTimers(), 0);
      assert.deepStrictEqual(executedNames(), ["close", "close"]);
    });

    it("does nothing on a release without a hold", () => {
      const removeEventListenerSpy = sinon.spy(window, "removeEventListener");

      Hologram.releaseClickHold();

      sinon.assert.notCalled(removeEventListenerSpy);
    });
  });

  describe("handleSubmitEvent()", () => {
    let clock, executeActionStub, form;

    const dispatch = (name) =>
      Hologram.handleUiEvent(
        new window.MouseEvent("click"),
        "click",
        Type.keywordList([[Type.atom("text"), Type.bitstring(name)]]),
        cid1,
      );

    const executedNames = () =>
      executeActionStub
        .getCalls()
        .map((call) =>
          Type.atomToString(Type.mapGet(call.args[0], Type.atom("name"))),
        );

    beforeEach(() => {
      clock = sinon.useFakeTimers({shouldClearNativeTimers: true});
      ActionQueue.entries = [];
      executeActionStub = sinon.stub(Hologram, "executeAction");

      form = document.createElement("form");
      form.innerHTML = "<input>";
    });

    afterEach(() => {
      Debouncer.cancelAll();
      Hologram.releaseClickHold();
      ActionQueue.entries = [];
      clock.restore();
      sinon.restore();
    });

    it("runs the form's debounced dispatches at once while a click is held", () => {
      Debouncer.run(form.firstChild, 0, 1000, dispatch("typed"));

      Hologram.holdForClick(new window.MouseEvent("click"), {}, 0);
      dispatch("close")();

      Hologram.handleSubmitEvent({target: form});
      assert.deepStrictEqual(executedNames(), ["typed"]);

      // What comes after the flush is held again.
      dispatch("submit")();
      assert.deepStrictEqual(executedNames(), ["typed"]);

      clock.tick(0);
      assert.deepStrictEqual(executedNames(), ["typed", "close", "submit"]);
    });

    it("runs the rest of the form's debounced dispatches at once after one submits another form", () => {
      const otherForm = document.createElement("form");

      Debouncer.run(form.firstChild, 0, 1000, () =>
        Hologram.handleSubmitEvent({target: otherForm}),
      );

      Debouncer.run(form.firstChild, 1, 1000, dispatch("typed"));

      Hologram.holdForClick(new window.MouseEvent("click"), {}, 0);

      Hologram.handleSubmitEvent({target: form});
      assert.deepStrictEqual(executedNames(), ["typed"]);

      dispatch("submit")();
      assert.deepStrictEqual(executedNames(), ["typed"]);
    });

    it("keeps the hold when a debounced dispatch raises", () => {
      const error = new Error("my message");

      Debouncer.run(form.firstChild, 0, 1000, () => {
        throw error;
      });

      Hologram.holdForClick(new window.MouseEvent("click"), {}, 0);

      assert.throws(() => Hologram.handleSubmitEvent({target: form}), error);

      dispatch("submit")();
      assert.deepStrictEqual(executedNames(), []);

      clock.tick(0);
      assert.deepStrictEqual(executedNames(), ["submit"]);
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
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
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
        LiveReload.pageBundleDigests.delete(Type.atomToString(pageModule));
      }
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

    it("raises BadMapError when next_action isn't a map", () => {
      ComponentRegistry.entries = Type.map([
        [
          cid1,
          Type.map([
            [Type.atom("module"), Type.alias("Module1")],
            [
              Type.atom("struct"),
              Type.componentStruct({nextAction: Type.atom("abc")}),
            ],
          ]),
        ],
      ]);

      assertBoxedError(
        () => Hologram.queueActionsFromServerInits(),
        "BadMapError",
        "expected a map, got:\n\n    :abc\n",
      );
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

    it("processes components in the registry's key order, which is the server's for string cids", () => {
      ComponentRegistry.entries = Type.map([
        [cid2, entry2],
        [cid6, entry6],
        [cid1, entry1],
      ]);

      Hologram.queueActionsFromServerInits();

      const queuedActions = ActionQueue.entries.map((entry) => entry.action);
      assert.equal(queuedActions.length, 3);

      assert.deepStrictEqual(queuedActions[0], action1);
      assert.deepStrictEqual(queuedActions[1], action2);
      assert.deepStrictEqual(queuedActions[2], action6);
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
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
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

    // A benchmark puts the array there before the page script runs.
    describe("with a timings array", () => {
      afterEach(() => {
        delete globalThis.Hologram.timings;
      });

      it("records the render's time", () => {
        stubRender(() => null);
        globalThis.Hologram.timings = [];

        Hologram.render();

        assert.strictEqual(globalThis.Hologram.timings.length, 1);

        const entry = globalThis.Hologram.timings[0];

        assert.strictEqual(entry.kind, "render");
        assert.isAtLeast(entry.ms, 0);
        assert.isAtLeast(entry.at, entry.ms);
      });

      it("records nothing when the render raised", () => {
        stubRender(() => {
          throw new Error("template raised");
        });

        globalThis.Hologram.timings = [];

        assert.throws(() => Hologram.render(), "template raised");

        assert.deepStrictEqual(globalThis.Hologram.timings, []);
      });
    });

    it("records nothing without a timings array", () => {
      stubRender(() => null);

      Hologram.render();

      assert.isUndefined(globalThis.Hologram.timings);
    });

    // A popstate before the first render waits for the start to settle (see
    // BackForward.handlePopstateEvent()).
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
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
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
        pageModule != null &&
        Type.atomToString(pageModule) === Type.atomToString(servedPageModule);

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
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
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

    // The fun's code is in a page bundle that isn't loaded yet.
    it("keeps every table when one holds a compiled fun whose lambda isn't registered yet", async () => {
      const module = "hologram_test_restore_ets_module";

      const fun = Type.compiledFunction(
        Type.atom(module),
        "-my_fun/0-fun-0-",
        1,
        0,
        12345,
        [Type.integer(2)],
        Interpreter.PENDING_LAMBDA,
      );

      store({
        identityTag: "1.tag-1",
        tables: {fun_table: fun, my_table: Type.atom("my_value")},
      });

      await Hologram.restoreEts();

      assert.deepStrictEqual(Object.keys(ERTS.ets), ["fun_table", "my_table"]);
      assert.deepStrictEqual(ERTS.ets.my_table, Type.atom("my_value"));

      Interpreter.defineCompiledLambda(
        module,
        "-my_fun/0-fun-0-",
        2,
        0,
        12345,
        (...args) => Type.tuple(args),
      );

      assert.deepStrictEqual(
        Interpreter.callAnonymousFunction(ERTS.ets.fun_table, [Type.atom("x")]),
        Type.tuple([Type.atom("x"), Type.integer(2)]),
      );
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
      originalHistoryId = BackForward.historyId;
      originalInstanceId = App.instanceId;
      originalPagePath = BackForward.pagePath;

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
      sandbox.stub(BackForward, "isBackForwardLoad").returns(true);
      sandbox.stub(Hologram, "render");

      window.requestAnimationFrame = (callback) => callback();

      globalThis.Hologram.config.errorOverlay = true;
      globalThis.Hologram._pendingJsInteropActions = [];

      globalThis.Hologram.pendingScripts = [
        {define: () => null, digest: "document-error-page"},
      ];

      block = document.createElement("script");
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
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
      BackForward.historyId = originalHistoryId;
      Hologram.isMounting = false;
      Hologram.isServedStateMounted = false;
      Hologram.pageIdentityPeriod = null;
      BackForward.pagePath = originalPagePath;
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

    // A popstate waits for the start to settle (see BackForward.handlePopstateEvent()).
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

    it("raises BadMapError when the action isn't a map", () => {
      assertBoxedError(
        () => Hologram.scheduleAction(Type.atom("abc")),
        "BadMapError",
        "expected a map, got:\n\n    :abc\n",
      );
    });

    // The delay is read with Type.integerToNumber, which also reads a float delay.
    it("schedules an action with a float delay after that delay", () => {
      const action = Type.actionStruct({
        name: Type.atom("test_action"),
        params: Type.map(),
        target: cid1,
        delay: Type.float(50.0),
      });

      Hologram.scheduleAction(action);

      clock.tick(49);
      sinon.assert.notCalled(executeActionStub);

      clock.tick(1);
      sinon.assert.calledOnceWithExactly(executeActionStub, action, 0, 0);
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
    let originalComponentsEpoch, originalRegistryEpoch, scheduleActionStub;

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
      originalComponentsEpoch = Hologram.componentsEpoch;
      originalRegistryEpoch = Hologram.registryEpoch;
      Hologram.componentsEpoch = 3;
      Hologram.registryEpoch = 3;

      scheduleActionStub = sinon.stub(Hologram, "scheduleAction");
    });

    afterEach(() => {
      Hologram.componentsEpoch = originalComponentsEpoch;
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
      Hologram.componentsEpoch = 4;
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

    // A history restore moves the registry's epoch on before its snapshot is in place.
    it("schedules the action stamped with the page whose components the registry holds", () => {
      Hologram.registryEpoch = 4;

      Hologram.schedulePushedAction(action, []);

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
      Hologram.componentsEpoch = 4;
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
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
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
