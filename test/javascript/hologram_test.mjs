"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedErrorAsync,
  assertRaisedLater,
  defineRuntimeGlobals,
  errorsRaisedLater,
  registerWebApis,
  sinon,
  UUID_REGEX,
  waitForEventLoop,
} from "./support/helpers.mjs";

import ActionQueue from "../../assets/js/action_queue.mjs";
import App from "../../assets/js/app.mjs";
import AssetPathRegistry from "../../assets/js/asset_path_registry.mjs";
import CallStack from "../../assets/js/erts/call_stack.mjs";
import Client from "../../assets/js/client.mjs";
import ComponentRegistry from "../../assets/js/component_registry.mjs";
import Config from "../../assets/js/config.mjs";
import Debouncer from "../../assets/js/debouncer.mjs";
import Deserializer from "../../assets/js/deserializer.mjs";
import ERTS from "../../assets/js/erts.mjs";
import ElementRefRegistry from "../../assets/js/element_ref_registry.mjs";
import EventListenerRegistry from "../../assets/js/event_listener_registry.mjs";
import EventListeners from "../../assets/js/event_listeners.mjs";
import FocusEvent from "../../assets/js/events/focus_event.mjs";
import GlobalRegistry from "../../assets/js/global_registry.mjs";
import Hologram from "../../assets/js/hologram.mjs";
import HologramBoxedError from "../../assets/js/errors/boxed_error.mjs";
import HologramRuntimeError from "../../assets/js/errors/runtime_error.mjs";
import IdentityTracker from "../../assets/js/identity_tracker.mjs";
import Interpreter from "../../assets/js/interpreter.mjs";
import LiveReload from "../../assets/js/live_reload.mjs";
import MountGate from "../../assets/js/mount_gate.mjs";
import Renderer from "../../assets/js/renderer.mjs";
import ScriptRegistry from "../../assets/js/script_registry.mjs";
import Serializer from "../../assets/js/serializer.mjs";
import ServerErrorOverlay from "../../assets/js/server_error_overlay.mjs";
import Sse from "../../assets/js/sse.mjs";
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

describe("Hologram", () => {
  // The runtime sets the failure handler when the document starts, which runs once per file.
  beforeEach(() => {
    ScriptRegistry.failureHandler = (digest) =>
      Hologram.handleScriptFailure(digest);
  });

  // A script a test requested keeps its path, which a later test marking the script failed would
  // report the failure with.
  afterEach(() => {
    ScriptRegistry.failureHandler = null;
    ScriptRegistry.paths.clear();
  });

  describe("checkIdentity()", () => {
    let fetchIdentityTagStub, reloadStub;

    beforeEach(() => {
      IdentityTracker.init("tag-1");
      fetchIdentityTagStub = sinon.stub(Client, "fetchIdentityTag");
      reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");
    });

    afterEach(() => {
      reloadStub.restore();
      fetchIdentityTagStub.restore();
      clearIdentityTracker();
    });

    // A logout in a document loaded after this one, for one.
    it("loads the page afresh when the identity changed", async () => {
      fetchIdentityTagStub.resolves("tag-2");

      await Hologram.checkIdentity();

      sinon.assert.calledOnce(reloadStub);
      assert.equal(IdentityTracker.tag, "tag-2");
    });

    // A click or a queued command can come back while the check waits for its answer, and see the
    // change first.
    it("loads the page afresh when another response saw the change first", async () => {
      fetchIdentityTagStub.callsFake(async () => {
        IdentityTracker.observe("tag-2");
        return "tag-2";
      });

      await Hologram.checkIdentity();

      sinon.assert.calledOnce(reloadStub);
    });

    it("leaves the page as it is when the identity is the same", async () => {
      fetchIdentityTagStub.resolves("tag-1");

      await Hologram.checkIdentity();

      sinon.assert.notCalled(reloadStub);
    });

    // Offline, say.
    it("leaves the page as it is when no answer comes", async () => {
      fetchIdentityTagStub.resolves(null);

      await Hologram.checkIdentity();

      sinon.assert.notCalled(reloadStub);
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

      sinon.assert.calledOnceWithExactly(executeActionStub, action1, 0);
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
      assert.deepStrictEqual(executeActionStub.secondCall.args, [action2, 0]);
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
      ]);

      assert.deepStrictEqual(ActionQueue.entries, [
        {action: action2, epoch: 0},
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
      assert.deepStrictEqual(executeActionStub.secondCall.args, [action2, 1]);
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

      assert.deepStrictEqual(ActionQueue.entries, [{action: action, epoch: 3}]);
      sinon.assert.notCalled(scheduleActionStub);
    });

    // The same timer every other delayed action serves: the queue runs an entry as soon as it can,
    // so a delayed action must not be an entry until its delay has elapsed.
    it("puts an action with a delay through the timer", () => {
      Hologram.enqueueActionAfterDelay(delayedAction, 3);

      sinon.assert.calledOnceWithExactly(scheduleActionStub, delayedAction, 3);
      assert.deepStrictEqual(ActionQueue.entries, []);
    });
  });

  describe("executeAction()", () => {
    let callNamedFunctionStub, renderStub;

    const actionFor = (target) =>
      Type.actionStruct({
        name: Type.atom("test_action"),
        params: Type.map(),
        target: target,
      });

    beforeEach(() => {
      ComponentRegistry.clear();

      callNamedFunctionStub = sinon
        .stub(Interpreter, "callNamedFunction")
        .callsFake((_module, _fun, _args, _context) =>
          Type.componentStruct({state: Type.map()}),
        );

      // The result of a dispatch is rendered, which needs a page these tests don't mount.
      renderStub = sinon.stub(Hologram, "render").callsFake(() => null);
    });

    afterEach(() => {
      ComponentRegistry.clear();
      sinon.restore();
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
        );

        assert.deepStrictEqual(ActionQueue.entries, []);
      });

      it("a zero-delay next action inherits its parent's epoch", () => {
        callNamedFunctionStub
          .onFirstCall()
          .returns(resultWith(nextActionStruct));

        Hologram.executeAction(actionFor(cid1), 7);

        assert.deepStrictEqual(ActionQueue.entries, [
          {action: nextActionStruct, epoch: 7},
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
    it("hands the target to the browser when the prefetch found no page", () => {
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

      sinon.assert.calledOnceWithExactly(navigateBrowserToStub, pagePath);
      sinon.assert.notCalled(loadNewPageStub);

      navigateBrowserToStub.restore();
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

      it("hands the target to the browser once the fetch finds no page", () => {
        Hologram.executeLoadPrefetchedPageAction(
          loadPrefetchedPageAction,
          eventTargetNode,
        );

        notPageCallbacks[0]();

        assert.equal(Hologram.prefetchedPages.size, 0);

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

      sinon.assert.calledOnceWithExactly(executeActionStub, expectedAction, 0);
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

      sinon.assert.calledOnceWithExactly(executeActionStub, expectedAction, 0);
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
        IdentityTracker.init("tag-1");
        Hologram.pageIdentityPeriod = IdentityTracker.period;

        await Hologram.loadNewPage("/target", payloadFor("new"));

        const snapshot = serializeStub.firstCall.args[0];

        assert.equal(snapshot.identityPeriod, IdentityTracker.period);
        assert.equal(snapshot.identityTag, "tag-1");
      });

      // A logout on the page leaves it holding what both identities put in it, so no document may
      // restore it.
      it("is stamped with no identity tag when the identity changed since its page was put on screen", async () => {
        IdentityTracker.init("tag-1");
        const pagePeriod = IdentityTracker.period;
        Hologram.pageIdentityPeriod = pagePeriod;
        IdentityTracker.observe("tag-2");

        await Hologram.loadNewPage("/target", payloadFor("new"));

        const snapshot = serializeStub.firstCall.args[0];

        assert.equal(snapshot.identityPeriod, pagePeriod);
        assert.isNull(snapshot.identityTag);
      });

      it("is stamped with the code it was taken with", async () => {
        await Hologram.loadNewPage("/target", payloadFor("new"));

        const snapshot = serializeStub.firstCall.args[0];

        // No page is mounted in these tests, so the tab holds no bundle for one.
        assert.isNull(snapshot.pageDigest);
        assert.equal(snapshot.runtimeDigest, "abc");
      });

      it("is stamped with no runtime digest when the asset manifest names no runtime bundle", async () => {
        globalThis.Hologram.assetManifest = {};

        await Hologram.loadNewPage("/target", payloadFor("new"));

        const snapshot = serializeStub.firstCall.args[0];

        assert.isNull(snapshot.runtimeDigest);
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

    // A prefetch kept across a logout, or a response read before one.
    describe("a page described for an identity that has since changed", () => {
      let frames, pushStateStub, reloadStub;

      beforeEach(() => {
        frames = [];
        window.requestAnimationFrame = (callback) => frames.push(callback);
        pushStateStub = sinon.stub(history, "pushState");
        reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");
        IdentityTracker.init("tag-1");
      });

      afterEach(() => {
        reloadStub.restore();
        pushStateStub.restore();
        delete window.requestAnimationFrame;
        clearIdentityTracker();
        removeBundleScripts();
      });

      const staleTo = (payload) => {
        const identityPeriod = IdentityTracker.period;
        IdentityTracker.observe("tag-2");

        return {...payload, identityPeriod: identityPeriod};
      };

      it("is handed to the browser, which loads it for the identity the session holds now", async () => {
        await Hologram.loadNewPage("/target", staleTo(payloadFor("stale-1")));

        assert.deepStrictEqual(assignedUrls, ["/target"]);
        sinon.assert.notCalled(reloadStub);
        assert.deepStrictEqual(frames, []);
        assert.isNull(bundleScript("stale-1"));
      });

      // The address bar shows the entry's URL already.
      it("reloads the entry the browser went to when it was meant for one", async () => {
        await Hologram.loadNewPage(
          "/entry",
          staleTo(payloadFor("stale-2")),
          0,
          "history-entry-stale",
        );

        sinon.assert.calledOnce(reloadStub);
        assert.deepStrictEqual(assignedUrls, []);
        assert.deepStrictEqual(frames, []);
      });

      // A redirect a prefetch kept is stale the same way: the page it leads to is the server's
      // answer for the previous identity.
      it("is handed to the browser when it is a redirect", async () => {
        await Hologram.loadNewPage("/clicked", staleTo(redirectTo("/target")));

        assert.deepStrictEqual(assignedUrls, ["/clicked"]);
        sinon.assert.notCalled(fetchPageStub);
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
        IdentityTracker.init("tag-1");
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
          pageModule: Type.atom(
            "Elixir.Hologram.Test.Fixtures.SupersededRestore",
          ),
          pageParams: Type.map(),
          scrollPosition: [0, 0],
          subscriptionReceipts: [],
        };

        sessionStorage.setItem(
          "hologram_page_snapshot_history-superseded",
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
        };

        const snapshotKey = "hologram_page_snapshot_history-waiting";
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

    it("leaves the app when navigate has already been confirmed", () => {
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
      sinon.assert.calledOnceWithExactly(
        navigateBrowserToStub,
        "/my-page-path",
      );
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
  });

  describe("handlePopstateEvent()", () => {
    // A snapshot is restored only for the identity it was taken for, so the tests that restore one
    // seed it with the current period. The page has had its first render, unless a test says
    // otherwise: a popstate before it waits for it.
    beforeEach(() => {
      IdentityTracker.init("tag-1");
      Hologram.bootState = "rendered";
    });

    afterEach(() => {
      clearIdentityTracker();
      Hologram.bootState = "pending";
      Hologram.bootStateWaiters = [];
      Hologram.pageIdentityPeriod = null;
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
      };

      sessionStorage.setItem(
        "hologram_page_snapshot_history-1",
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
      };

      sessionStorage.setItem(
        "hologram_page_snapshot_history-2",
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
      };

      sessionStorage.setItem(
        "hologram_page_snapshot_history-superseded-second",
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
      const seedSnapshot = (historyId, snapshotPageModule = pageModule) => {
        const pageSnapshot = {
          chunkDigests: ["SNAPSHOT"],
          componentRegistryEntries: Type.map(),
          identityPeriod: IdentityTracker.period,
          instanceId: "restored-instance",
          pageModule: snapshotPageModule,
          pageParams: Type.map(),
          scrollPosition: [0, 0],
          subscriptionReceipts: [],
        };

        sessionStorage.setItem(
          `hologram_page_snapshot_${historyId}`,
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
          "hologram_page_snapshot_history-chunks-4",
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

        IdentityTracker.observe("tag-2");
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
        // A page is on screen, so only the missing id keeps it from being saved.
        sinon
          .stub(Hologram, "pageModule")
          .returns(Type.atom("Elixir.Hologram.Test.Fixtures.PageLeft"));

        try {
          await Hologram.handlePopstateEvent({state: "history-other-entry"});
        } finally {
          Hologram.pageModule.restore();
        }

        sinon.assert.notCalled(serializeSpy);
        assert.equal(sessionStorage.length, 0);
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

      const snapshotKey = (historyId) => `hologram_page_snapshot_${historyId}`;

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
        };

        sessionStorage.setItem(
          snapshotKey(historyId),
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

    // Every entry the tab has left has a snapshot, so one with none is an entry whose snapshot
    // could not be read back, and the state the document was loaded with is no stand-in for it.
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
        "hologram_page_snapshot_history-corrupt-snapshot",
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
          pageModule: pageModule,
          pageParams: Type.map(),
          scrollPosition: [0, 0],
          subscriptionReceipts: [],
        };

        sessionStorage.setItem(
          `hologram_page_snapshot_${historyId}`,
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

      const snapshotOf = (snapshotInstanceId) =>
        Serializer.serialize(
          {
            componentRegistryEntries: Type.map(),
            identityPeriod: IdentityTracker.period,
            instanceId: snapshotInstanceId,
            pageModule: pageModule,
            pageParams: Type.map(),
            scrollPosition: [0, 0],
            subscriptionReceipts: [],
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
          "hologram_page_snapshot_history-opfs-1",
          snapshotOf("opfs-instance"),
        );

        sessionStorage.setItem(
          "hologram_page_snapshot_history-opfs-1",
          snapshotOf("session-storage-instance"),
        );

        await Hologram.handlePopstateEvent({state: "history-opfs-1"});

        assert.strictEqual(App.instanceId, "session-storage-instance");
      });

      it("restores the snapshot in OPFS when session storage holds none", async () => {
        const opfs = installOpfs();
        Hologram.historyId = "history-opfs-left-2";

        opfs.files.set(
          "hologram_page_snapshot_history-opfs-2",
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
          "hologram_page_snapshot_history-opfs-12",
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
          "hologram_page_snapshot_history-opfs-3",
          snapshotOf("opfs-instance"),
        );

        sessionStorage.setItem(
          "hologram_page_snapshot_history-opfs-3",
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
          sessionStorage.getItem("hologram_page_snapshot_history-opfs-left-4"),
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
          sessionStorage.getItem("hologram_page_snapshot_history-opfs-left-9"),
        );

        assert.strictEqual(sessionCopy.instanceId, "unload-instance");
      });

      // The copy left in session storage is the older one then.
      it("removes the copy in session storage when a save on beforeunload couldn't write it", async () => {
        const opfs = installOpfs({holdCommits: true});
        Hologram.historyId = "history-opfs-left-10";
        const snapshotKey = "hologram_page_snapshot_history-opfs-left-10";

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
      it("saves nothing on beforeunload before a page has mounted", () => {
        installOpfs();
        Hologram.historyId = "history-opfs-11";
        pageModuleStub.returns(null);

        const snapshotKey = "hologram_page_snapshot_history-opfs-11";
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
          sessionStorage.getItem("hologram_page_snapshot_history-opfs-left-5"),
        );
      });

      it("commits the writes to OPFS of one entry in the order its saves were made", async () => {
        const opfs = installOpfs({holdCommits: true});
        Hologram.historyId = "history-opfs-left-7";

        const firstPopstate = Hologram.handlePopstateEvent({
          state: "history-opfs-7",
        });

        const secondPopstate = Hologram.handlePopstateEvent({
          state: "history-opfs-8",
        });

        await settleCommitsNewestFirst(opfs);
        await Promise.all([firstPopstate, secondPopstate]);

        assert.deepStrictEqual(opfs.commits, opfs.writables);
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
          pageModule: errorPageModule,
          pageParams: errorPageParams,
          scrollPosition: [0, 0],
          subscriptionReceipts: [],
          ...fields,
        };

        sessionStorage.setItem(
          `hologram_page_snapshot_${historyId}`,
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
        IdentityTracker.init("tag-1");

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
        IdentityTracker.observe("tag-2");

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
        sessionStorage.removeItem(
          "hologram_page_snapshot_history-error-page-3",
        );

        await goTo("history-error-page-4");

        const savedSnapshot = Deserializer.deserialize(
          sessionStorage.getItem("hologram_page_snapshot_history-error-page-3"),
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
          ...identityPeriodFields,
          instanceId: "restored-instance",
          pageModule: pageModule,
          pageParams: Type.map(),
          scrollPosition: [0, 0],
          subscriptionReceipts: [],
        };

        sessionStorage.setItem(
          `hologram_page_snapshot_${historyId}`,
          Serializer.serialize(pageSnapshot, "client"),
        );
      };

      // Leaves the period the tests seed a snapshot with behind, as a logout would.
      const endPeriod = () => {
        const endedPeriod = IdentityTracker.period;
        IdentityTracker.observe("tag-2");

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
        IdentityTracker.observe("tag-2");
        IdentityTracker.observe("tag-1");

        seedSnapshot("history-identity-10", {
          identityPeriod: "period-of-another-document",
          identityTag: "tag-1",
        });

        await Hologram.handlePopstateEvent({state: "history-identity-10"});
        await flushPromises();

        assert.strictEqual(App.instanceId, instanceId);
        sinon.assert.calledOnce(fetchPageStub);
      });

      // Its page can hold what the identity in between put in it.
      it("is passed over when this document took it before the identity changed and changed back", async () => {
        const takenInPeriod = IdentityTracker.period;
        IdentityTracker.observe("tag-2");
        IdentityTracker.observe("tag-1");

        seedSnapshot("history-identity-11", {
          identityPeriod: takenInPeriod,
          identityTag: "tag-1",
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

        await Hologram.handlePopstateEvent({state: "history-identity-3"});
        await flushPromises();

        assert.strictEqual(App.instanceId, "restored-instance");
        assert.equal(Hologram.pageIdentityPeriod, IdentityTracker.period);
        sinon.assert.notCalled(fetchPageStub);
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

          sinon.assert.calledOnce(reloadStub);
          sinon.assert.notCalled(replaceStub);
        } finally {
          reloadStub.restore();
          replaceStub.restore();
        }
      });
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

  describe("isDocumentSnapshotRestorable()", () => {
    const errorPageModule = Type.atom("Elixir.MyApp.ErrorPage1");
    const pageModule = Type.atom("Elixir.MyApp.Page1");

    const errorPageParams = (status) =>
      Type.map([[Type.atom("status"), Type.integer(status)]]);

    const requestedPage = {pageModule: pageModule, pageParams: Type.map()};

    const snapshot = (fields = {}) => ({
      identityTag: "tag-1",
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
      IdentityTracker.init("tag-1");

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
          snapshot({identityTag: "tag-2"}),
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

    it("passes over a snapshot that does not fit the code", () => {
      globalThis.Hologram.config.liveReload = true;
      globalThis.Hologram.initialPageDigest = "page-2";

      assert.isFalse(Hologram.isDocumentSnapshotRestorable(snapshot(), true));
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
        {action: action1, epoch: Hologram.registryEpoch},
        {action: action2, epoch: Hologram.registryEpoch},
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
        );

        assert.deepStrictEqual(ActionQueue.entries, [
          {action: action1, epoch: Hologram.registryEpoch},
        ]);
      } finally {
        scheduleActionStub.restore();
      }
    });
  });

  describe("readBootData()", () => {
    const fieldNames = [
      "assetManifest",
      "csrfToken",
      "identityTag",
      "initialChunkDigests",
      "initialPageDigest",
      "instanceId",
    ];

    let originalFields;

    const bootDataJson = (instanceId) =>
      JSON.stringify({
        assetManifest: {"hologram/runtime.js": "/hologram/runtime-AAAA.js"},
        chunks: ["CCCCCCCC"],
        csrfToken: "my_csrf_token",
        identityTag: "my_identity_tag",
        instanceId: instanceId,
        pageDigest: "my_page_digest",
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

      assert.equal(globalThis.Hologram.csrfToken, "my_csrf_token");
      assert.equal(globalThis.Hologram.identityTag, "my_identity_tag");

      assert.deepStrictEqual(globalThis.Hologram.initialChunkDigests, [
        "CCCCCCCC",
      ]);

      assert.equal(globalThis.Hologram.initialPageDigest, "my_page_digest");
      assert.equal(globalThis.Hologram.instanceId, "my_instance_id");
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
      ]);

      assert.deepStrictEqual(executeActionStub.getCall(1).args, [
        deferredAction2,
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

      sinon.assert.calledOnceWithExactly(executeActionStub, deferredAction1, 0);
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
      IdentityTracker.init("tag-1");
      ERTS.ets = {};
    });

    afterEach(() => {
      clearIdentityTracker();
      ERTS.ets = {};
      sessionStorage.clear();
    });

    it("takes in tables stored for the identity the document was rendered for", async () => {
      store({identityTag: "tag-1", tables: tables});

      await Hologram.restoreEts();

      assert.deepStrictEqual(ERTS.ets, tables);
    });

    // They can hold another user's data.
    it("leaves the tables empty when they were stored for another identity", async () => {
      store({identityTag: "tag-2", tables: tables});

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
      identityTag: "tag-1",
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
    };

    const globalFieldNames = [
      "assetManifest",
      "csrfToken",
      "dispatchAction",
      "identityTag",
      "initialChunkDigests",
      "initialPageDigest",
      "instanceId",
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
      IdentityTracker.init(bootData.identityTag);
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
        "hologram_page_snapshot_history-document-error-page",
        Serializer.serialize(
          {
            chunkDigests: [],
            componentRegistryEntries: Type.map(),
            identityPeriod: "ended-period",
            identityTag: "tag-1",
            instanceId: "restored-instance",
            pageDigest: "document-error-page",
            pageModule: errorPageModule,
            pageParams: errorPageParams,
            requestedPage: requestedPage,
            runtimeDigest: null,
            scrollPosition: [0, 0],
            subscriptionReceipts: [],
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
      IdentityTracker.init("tag-1");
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

      assert.equal(record.identityTag, "tag-1");
      assert.deepStrictEqual(record.tables, tables);
    });

    // The tables live for the whole document, so they can hold what both identities put in them.
    it("stamps the tables with no identity tag when the identity changed since the document was loaded", async () => {
      IdentityTracker.observe("tag-2");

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
      sinon.assert.calledOnceWithExactly(executeActionStub, action1, 0);
    });

    // The ordinary case: nothing is in flight, so the page on screen is the page the registry
    // answers for and the action it carries resolves against it.
    it("executes an action stamped with the current stable epoch", () => {
      Hologram.scheduleAction(action1);
      clock.tick(0);

      sinon.assert.calledOnceWithExactly(executeActionStub, action1, 0);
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
      sinon.assert.calledOnceWithExactly(executeActionStub, actionWithDelay, 0);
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
      sinon.assert.calledOnceWithExactly(executeActionStub, actionZeroDelay, 0);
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

    it("schedules the action at once when it needs no chunk", () => {
      Hologram.schedulePushedAction(action, []);

      sinon.assert.calledOnceWithExactly(scheduleActionStub, action, 3);
    });

    it("schedules the action at once when the tab has its chunks", () => {
      ScriptRegistry.statuses.set("AAAAAAAA", "loaded");

      Hologram.schedulePushedAction(action, ["AAAAAAAA"]);

      sinon.assert.calledOnceWithExactly(scheduleActionStub, action, 3);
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

      sinon.assert.calledOnceWithExactly(scheduleActionStub, action, 3);
    });

    // A command reply names the page the command was sent from, which the registry may have
    // moved past by the time the reply arrives.
    it("schedules the action with the epoch it is given", () => {
      Hologram.schedulePushedAction(action, [], 7);

      sinon.assert.calledOnceWithExactly(scheduleActionStub, action, 7);
    });

    it("schedules the action once its chunks have loaded, stamped with the epoch it is given", async () => {
      Hologram.schedulePushedAction(action, ["AAAAAAAA"], 7);
      Hologram.registryEpoch = 4;

      announce("AAAAAAAA");
      await flushPromises();

      sinon.assert.calledOnceWithExactly(scheduleActionStub, action, 7);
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

    // Another tool can add a script with the same file under a query string of its own.
    it("keeps a document's own script loaded when a script with its path fails later", () => {
      requireInitialScripts();
      ScriptRegistry.statuses.set("CCCCCCCC", "loaded");

      Hologram.trackInitialScripts();

      const errors = errorsRaisedLater(() =>
        errorListener()({target: scriptWithSrc(`${chunkUrl}?v=2`)}),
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
