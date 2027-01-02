"use strict";

import {
  assert,
  assertBoxedError,
  defineRuntimeGlobals,
  errorsRaisedLater,
  registerWebApis,
  sinon,
} from "./support/helpers.mjs";

import ActionQueue from "../../assets/js/action_queue.mjs";
import ActionRunner from "../../assets/js/action_runner.mjs";
import ActionScheduler from "../../assets/js/action_scheduler.mjs";
import AwaitingActions from "../../assets/js/awaiting_actions.mjs";
import CallStack from "../../assets/js/erts/call_stack.mjs";
import BackForward from "../../assets/js/back_forward.mjs";
import ComponentProcesses from "../../assets/js/component_processes.mjs";
import ComponentRegistry from "../../assets/js/component_registry.mjs";
import Hologram from "../../assets/js/hologram.mjs";
import ERTS from "../../assets/js/erts.mjs";
import HologramBoxedError from "../../assets/js/errors/boxed_error.mjs";
import JsError from "../../assets/js/errors/js_error.mjs";
import PageCode from "../../assets/js/page_code.mjs";
import PageEpochs from "../../assets/js/page_epochs.mjs";
import PageRender from "../../assets/js/page_render.mjs";
import PageSnapshots from "../../assets/js/page_snapshots.mjs";
import PageUser from "../../assets/js/page_user.mjs";
import PendingActions from "../../assets/js/pending_actions.mjs";
import Scheduler from "../../assets/js/erts/scheduler.mjs";
import ScriptRegistry from "../../assets/js/script_registry.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();
registerWebApis();

const cid1 = Type.bitstring("my_component_1");
const longName = "a".repeat(256);

const swappedArgumentsHint = `The arguments of Hologram.dispatchAction look swapped. Since Hologram 0.14 the target comes first: Hologram.dispatchAction("${longName}", "my_action", params)`;

// assertBoxedError() reads the message of the error's struct, which has no note.
const assertSystemLimitError = (callable, hint) => {
  let error = null;

  try {
    callable();
  } catch (thrown) {
    error = thrown;
  }

  // eslint-disable-next-line hologram/no-term-field-access -- not a term
  assert.equal(error?.type, "SystemLimitError");

  assert.equal(
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    error.text,
    hint === null
      ? "a system limit has been reached"
      : `a system limit has been reached\n\n${hint}`,
  );

  // eslint-disable-next-line hologram/no-term-field-access -- not a term
  assert.include(error.message, error.text);
};

const registerLongCid = () =>
  ComponentRegistry.putEntry(Type.bitstring(longName), Type.map());

describe("ActionScheduler", () => {
  describe("dispatch()", () => {
    let clock, executeActionStub;

    beforeEach(() => {
      clock = sinon.useFakeTimers();

      executeActionStub = sinon
        .stub(ActionRunner, "execute")
        .callsFake((_action) => null);
    });

    afterEach(() => {
      clock.restore();
      executeActionStub.restore();
    });

    // The counterpart of "holds an action the destination's script dispatches before the mount" in
    // page_transition_test.mjs: with no page swap in flight the page on screen is the page the
    // registry answers for, so there is nothing to wait for.
    it("dispatches an action right away when no page swap is in flight", () => {
      ActionScheduler.dispatch("my_component_1", "my_action", {a: 1});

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

    it("gives the action empty params when the call has none", () => {
      ActionScheduler.dispatch("page", "my_action");

      clock.tick(0);

      assert.deepStrictEqual(
        Type.mapGet(executeActionStub.firstCall.args[0], Type.atom("params")),
        Type.map(),
      );
    });

    it("raises SystemLimitError and queues nothing when the action name has 256 characters", () => {
      assertBoxedError(
        () => ActionScheduler.dispatch("page", "a".repeat(256)),
        "SystemLimitError",
        "a system limit has been reached",
      );

      assert.equal(clock.countTimers(), 0);
      assert.deepStrictEqual(ActionQueue.entries, []);
    });

    it("raises SystemLimitError and queues nothing when a params key has 256 characters", () => {
      assertBoxedError(
        () =>
          ActionScheduler.dispatch("page", "my_action", {
            ["a".repeat(256)]: 1,
          }),
        "SystemLimitError",
        "a system limit has been reached",
      );

      assert.equal(clock.countTimers(), 0);
      assert.deepStrictEqual(ActionQueue.entries, []);
    });

    describe("with a component whose cid has 256 characters", () => {
      beforeEach(() => {
        registerLongCid();
      });

      afterEach(() => {
        ComponentRegistry.clear();
      });

      it("says that the arguments look swapped when the cid is the action name", () => {
        assertSystemLimitError(
          () => ActionScheduler.dispatch("my_action", longName),
          swappedArgumentsHint,
        );
      });

      it("doesn't say it when another name has 256 characters", () => {
        assertSystemLimitError(
          () => ActionScheduler.dispatch("my_action", "b".repeat(256)),
          null,
        );
      });

      it("doesn't say it when the cid is a params key", () => {
        assertSystemLimitError(
          () => ActionScheduler.dispatch("page", "my_action", {[longName]: 1}),
          null,
        );
      });

      it("doesn't say it when the target isn't a string", () => {
        assertSystemLimitError(
          () => ActionScheduler.dispatch(undefined, longName),
          null,
        );
      });
    });

    // The JS that dispatches can keep the error, like in a rejected promise, while the Elixir code that
    // called it runs on.
    it("gives an error its report, and a stacktrace that later lines don't change", () => {
      const buildFrame = (functionName, line) => ({
        module: "MyModule",
        function: functionName,
        arityOrArgs: 0,
        file: "my_file.ex",
        line,
        errorInfo: null,
        hidden: false,
      });

      const previousDeferring = HologramBoxedError.deferring;
      HologramBoxedError.deferring = true;
      CallStack.reset();

      let error = null;

      try {
        CallStack.push(buildFrame("outer", 10));
        CallStack.push(buildFrame("inner", 20));

        try {
          ActionScheduler.dispatch("page", "a".repeat(256));
        } catch (thrown) {
          error = thrown;
        }

        CallStack.frames().forEach((frame) => (frame.line = 99));
      } finally {
        CallStack.reset();
        HologramBoxedError.deferring = previousDeferring;
      }

      const lines = Object.fromEntries(
        error.stacktrace.map((frame) => [frame.function, frame.line]),
      );

      assert.equal(lines.outer, 10);
      assert.equal(lines.inner, 20);
      assert.isTrue(Object.hasOwn(error, "message"));
    });

    // The JS that dispatches can be called by Elixir code, which catches what JsError.wrap() makes a
    // boxed error.
    it("marks an error of the runtime, so Elixir code can't catch it", () => {
      const original = new TypeError("my message");
      const scheduleStub = sinon
        .stub(ActionScheduler, "schedule")
        .throws(original);

      try {
        assert.throws(() => ActionScheduler.dispatch("page", "my_action"));
      } finally {
        scheduleStub.restore();
      }

      assert.strictEqual(JsError.wrap(original), original);
    });

    it("doesn't mark an error of a getter in the params", () => {
      const original = new TypeError("my message");

      const params = {
        get a() {
          throw original;
        },
      };

      assert.throws(() =>
        ActionScheduler.dispatch("page", "my_action", params),
      );
      assert.isTrue(HologramBoxedError.is(JsError.wrap(original)));
    });
  });

  describe("dropPendingJsInterop()", () => {
    afterEach(() => {
      ActionScheduler.pendingJsInteropActions = [];
    });

    it("empties the buffer and leaves the array it held alone", () => {
      const buffer = [["page", "my_action", {}]];
      ActionScheduler.pendingJsInteropActions = buffer;

      ActionScheduler.dropPendingJsInterop();

      assert.deepStrictEqual(ActionScheduler.pendingJsInteropActions, []);
      assert.deepStrictEqual(buffer, [["page", "my_action", {}]]);
    });
  });

  describe("enqueue()", () => {
    let executeActionStub, warnStub;

    const actionNamed = (name) =>
      Type.actionStruct({
        name: Type.atom(name),
        params: Type.map(),
        target: cid1,
      });

    const action1 = actionNamed("action_1");
    const action2 = actionNamed("action_2");

    beforeEach(() => {
      ActionQueue.entries = [];

      executeActionStub = sinon
        .stub(ActionRunner, "execute")
        .callsFake(() => undefined);

      warnStub = sinon.stub(console, "warn");
    });

    afterEach(() => {
      ActionQueue.entries = [];
      PageRender.isRendering = false;
      sinon.restore();
    });

    // The ordinary case: nothing is in flight, so the action runs on the enqueuer's own stack -
    // which is what keeps a DOM dispatch synchronous.
    it("runs the action at once when nothing is ahead of it", () => {
      ActionScheduler.enqueue(action1, 0);

      sinon.assert.calledOnceWithExactly(executeActionStub, action1, 0, 0);
      assert.deepStrictEqual(ActionQueue.entries, []);
    });

    it("stamps an entry with no change when the app has no data layer", () => {
      Hologram.dataLayer = null;

      PageRender.isRendering = true;
      ActionScheduler.enqueue(action1, 0);

      assert.deepStrictEqual(ActionQueue.entries, [
        {
          action: action1,
          epoch: 0,
          actorKeyChanges: 0,
          needsExactCount: false,
          pendingEntry: null,
        },
      ]);

      PageRender.isRendering = false;
      ActionScheduler.enqueue(action2, 0);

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

  describe("enqueueAfterDelay()", () => {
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
      scheduleActionStub = sinon.stub(ActionScheduler, "schedule");
    });

    afterEach(() => {
      ActionQueue.entries = [];
      sinon.restore();
    });

    it("puts an action without a delay on the queue at once", () => {
      ActionScheduler.enqueueAfterDelay(action, 3);

      assert.deepStrictEqual(ActionQueue.entries, [
        {
          action: action,
          epoch: 3,
          actorKeyChanges: 0,
          needsExactCount: false,
          pendingEntry: null,
        },
      ]);
      sinon.assert.notCalled(scheduleActionStub);
    });

    // The same timer every other delayed action serves: the queue runs an entry as soon as it can,
    // so a delayed action must not be an entry until its delay has elapsed.
    it("puts an action with a delay through the timer", () => {
      ActionScheduler.enqueueAfterDelay(delayedAction, 3);

      sinon.assert.calledOnceWithExactly(
        scheduleActionStub,
        delayedAction,
        3,
        0,
      );
      assert.deepStrictEqual(ActionQueue.entries, []);
    });
  });

  describe("dispatchFromProcess()", () => {
    const actionNamed = (name) =>
      Type.actionStruct({
        name: Type.atom(name),
        params: Type.map(),
        target: cid1,
      });

    const action1 = actionNamed("action_1");
    const action2 = actionNamed("action_2");
    const action3 = actionNamed("action_3");

    const ranActions = () =>
      executeActionStub.getCalls().map((call) => call.args);

    const leavePage = () => {
      PageEpochs.domEpoch = 1;
      PageEpochs.registryEpoch = 1;
    };

    let clock,
      executeActionStub,
      origin,
      restorableSnapshotsStub,
      storeStub,
      warnStub;

    beforeEach(() => {
      clock = sinon.useFakeTimers({now: 1_000_000});
      ActionQueue.entries = [];
      origin = {epoch: 0, actorKeyChanges: 0};

      executeActionStub = sinon.stub(ActionRunner, "execute");

      restorableSnapshotsStub = sinon
        .stub(BackForward, "restorableSnapshots")
        .returns([]);

      storeStub = sinon.stub(ActionScheduler, "storeLeftPageAgain");
      warnStub = sinon.stub(console, "warn");
    });

    afterEach(() => {
      ActionQueue.entries = [];
      PageEpochs.domEpoch = 0;
      PageEpochs.registryEpoch = 0;
      clock.restore();
      sinon.restore();
    });

    it("runs the action in a timer, not during the call, when the page is there", () => {
      ActionScheduler.dispatchFromProcess(action1, origin);

      sinon.assert.notCalled(executeActionStub);
      assert.deepStrictEqual(ActionQueue.entries, []);

      assert.deepStrictEqual(PendingActions.list(0), [
        {
          action: action1,
          actorKeyChanges: 0,
          dueAt: 1_000_000,
          needsExactCount: true,
          origin,
        },
      ]);

      clock.next();

      assert.deepStrictEqual(ranActions(), [[action1, 0, 0]]);
      assert.deepStrictEqual(PendingActions.list(0), []);
      sinon.assert.notCalled(restorableSnapshotsStub);
      sinon.assert.notCalled(storeStub);
      sinon.assert.notCalled(warnStub);
    });

    it("runs two actions in the order of the calls, each in a timer of its own", () => {
      ActionScheduler.dispatchFromProcess(action1, origin);
      ActionScheduler.dispatchFromProcess(action2, origin);
      assert.equal(clock.countTimers(), 2);

      clock.next();
      assert.deepStrictEqual(ranActions(), [[action1, 0, 0]]);

      clock.next();

      assert.deepStrictEqual(ranActions(), [
        [action1, 0, 0],
        [action2, 0, 0],
      ]);

      assert.equal(clock.countTimers(), 0);
    });

    it("keeps the order of the calls when the timers fire out of order", () => {
      const callbacks = [];
      const setTimeoutOfClock = globalThis.setTimeout;
      globalThis.setTimeout = (callback) => callbacks.push(callback);

      try {
        ActionScheduler.dispatchFromProcess(action1, origin);
        ActionScheduler.dispatchFromProcess(action2, origin);
      } finally {
        globalThis.setTimeout = setTimeoutOfClock;
      }

      callbacks[1]();
      callbacks[0]();

      assert.deepStrictEqual(ranActions(), [
        [action1, 0, 0],
        [action2, 0, 0],
      ]);
    });

    it("leaves the action on the list of a left page that can be restored, and stores the page again", () => {
      leavePage();
      restorableSnapshotsStub.returns([{}]);

      ActionScheduler.dispatchFromProcess(action1, origin);

      assert.deepStrictEqual(
        PendingActions.list(0).map((entry) => entry.action),
        [action1],
      );

      sinon.assert.calledOnceWithExactly(restorableSnapshotsStub, 0);
      sinon.assert.calledOnceWithExactly(storeStub, 0);
      assert.equal(clock.countTimers(), 0);
      sinon.assert.notCalled(warnStub);
    });

    it("drops the actions with one warning when the left page can't be restored", () => {
      leavePage();

      ActionScheduler.dispatchFromProcess(action1, origin);
      ActionScheduler.dispatchFromProcess(action2, origin);

      sinon.assert.calledOnceWithExactly(
        warnStub,
        "Hologram: dropped an action from a process whose page has been left, and won't report its later ones:",
        ":action_1",
      );

      assert.deepStrictEqual(PendingActions.list(0), []);
      assert.equal(clock.countTimers(), 0);
      sinon.assert.notCalled(storeStub);

      // The page can become restorable again.
      restorableSnapshotsStub.returns([{}]);
      ActionScheduler.dispatchFromProcess(action3, origin);

      assert.deepStrictEqual(
        PendingActions.list(0).map((entry) => entry.action),
        [action3],
      );
    });

    it("runs the action on the restored page", () => {
      PageEpochs.domEpoch = 2;
      PageEpochs.registryEpoch = 2;
      PendingActions.restore(2, PendingActions.list(0));

      ActionScheduler.dispatchFromProcess(action1, origin);
      clock.next();

      assert.deepStrictEqual(ranActions(), [[action1, 2, 0]]);
      sinon.assert.notCalled(restorableSnapshotsStub);
      sinon.assert.notCalled(warnStub);
    });

    it("leaves the action for the restore when the page is left before the timer fires", () => {
      sinon.stub(PageSnapshots, "holding").returns([{}]);
      ActionScheduler.dispatchFromProcess(action1, origin);
      leavePage();

      clock.next();

      assert.deepStrictEqual(
        PendingActions.list(0).map((entry) => entry.action),
        [action1],
      );

      assert.deepStrictEqual(ActionQueue.entries, []);
      sinon.assert.notCalled(executeActionStub);
      sinon.assert.notCalled(warnStub);
    });

    it("drops the action when the page is left before the timer fires and no snapshot holds the list", () => {
      ActionScheduler.dispatchFromProcess(action1, origin);
      leavePage();

      clock.next();

      assert.deepStrictEqual(PendingActions.list(0), []);

      sinon.assert.calledOnceWithExactly(
        warnStub,
        "Hologram: dropped an action from a process whose page has been left, and won't report its later ones:",
        ":action_1",
      );
    });

    it("drops the actions with one warning when the logged-in user changed", () => {
      sinon.stub(PageUser, "actorKeyChanges").returns(1);

      ActionScheduler.dispatchFromProcess(action1, origin);
      ActionScheduler.dispatchFromProcess(action2, origin);

      sinon.assert.calledOnceWithExactly(
        warnStub,
        "Hologram: dropped an action from a process started before the logged-in user changed, and won't report its later ones:",
        ":action_1",
      );

      assert.deepStrictEqual(PendingActions.list(0), []);
      assert.equal(clock.countTimers(), 0);
    });

    describe("given the process that dispatched the action", () => {
      const pageLeftMessage =
        "Hologram: dropped an action from a process whose page has been left, and won't report its later ones:";

      const unlinkedMessage =
        "Hologram: a process keeps running and dispatched an action after its page has been left, since it isn't linked to a component of the page in a way that pauses it. To pause it while the page is left, start it in an action with spawn_link or start_link. The action:";

      const userChangedMessage =
        "Hologram: dropped an action from a process started before the logged-in user changed, and won't report its later ones:";

      const spawn = () => {
        const process = Scheduler.spawn(
          () => Scheduler.waitForMessage(null),
          [],
        );

        process.worksForPage = true;

        return process;
      };

      let process, resident;

      beforeEach(() => {
        ComponentProcesses.reset();
        Scheduler.reset();
        ERTS.scheduler = Scheduler;

        process = spawn();

        resident = ComponentProcesses.take(0, cid1, Type.alias("MyComponent"));

        restorableSnapshotsStub.returns([{}]);
      });

      afterEach(() => {
        ComponentProcesses.reset();
        Scheduler.reset();
        ERTS.scheduler = null;
      });

      it("warns once for an unlinked process on a left page, and handles the actions as usual", () => {
        leavePage();

        ActionScheduler.dispatchFromProcess(action1, origin, process);
        ActionScheduler.dispatchFromProcess(action2, origin, process);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          unlinkedMessage,
          ":action_1",
        );

        assert.deepStrictEqual(
          PendingActions.list(0).map((entry) => entry.action),
          [action1, action2],
        );
      });

      it("warns for each of two processes with one origin", () => {
        leavePage();

        ActionScheduler.dispatchFromProcess(action1, origin, process);
        ActionScheduler.dispatchFromProcess(action2, origin, spawn());

        assert.deepStrictEqual(warnStub.args, [
          [unlinkedMessage, ":action_1"],
          [unlinkedMessage, ":action_2"],
        ]);
      });

      it("warns for an unlinked process when no component of the page has a process", () => {
        ComponentProcesses.reset();
        leavePage();

        ActionScheduler.dispatchFromProcess(action1, origin, process);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          unlinkedMessage,
          ":action_1",
        );
      });

      it("warns only about the dropped action when the logged-in user changed", () => {
        leavePage();
        sinon.stub(PageUser, "actorKeyChanges").returns(1);

        ActionScheduler.dispatchFromProcess(action1, origin, process);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          userChangedMessage,
          ":action_1",
        );
      });

      it("warns only about the dropped action when the left page can't be restored", () => {
        leavePage();
        restorableSnapshotsStub.returns([]);

        ActionScheduler.dispatchFromProcess(action1, origin, process);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          pageLeftMessage,
          ":action_1",
        );
      });

      it("doesn't warn for a process linked to a component of the page", () => {
        Scheduler.link(resident, process);
        leavePage();

        ActionScheduler.dispatchFromProcess(action1, origin, process);

        sinon.assert.notCalled(warnStub);
      });

      it("warns for a process that traps exits and was linked after its start", () => {
        Scheduler.setTrapExit(process, true);
        Scheduler.link(resident, process);
        leavePage();

        ActionScheduler.dispatchFromProcess(action1, origin, process);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          unlinkedMessage,
          ":action_1",
        );
      });

      it("warns only about the dropped action of a linked process that shuts down after the logged-in user changed", () => {
        process.parent = resident.pid;
        Scheduler.setTrapExit(process, true);
        Scheduler.link(resident, process);
        leavePage();
        sinon.stub(PageUser, "actorKeyChanges").returns(1);
        ComponentProcesses.retireAll();

        ActionScheduler.dispatchFromProcess(action1, origin, process);

        assert.isNull(process.exitReason);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          userChangedMessage,
          ":action_1",
        );
      });

      it("warns only about the dropped action of a linked process that shuts down after its page can't be restored any more", () => {
        process.parent = resident.pid;
        Scheduler.setTrapExit(process, true);
        Scheduler.link(resident, process);
        leavePage();
        restorableSnapshotsStub.returns([]);
        ComponentProcesses.retireLeftPages(1);

        ActionScheduler.dispatchFromProcess(action1, origin, process);

        assert.isNull(process.exitReason);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          pageLeftMessage,
          ":action_1",
        );
      });

      it("doesn't warn when the page is there, never left or restored", () => {
        ActionScheduler.dispatchFromProcess(action1, origin, process);

        PageEpochs.domEpoch = 2;
        PageEpochs.registryEpoch = 2;
        PendingActions.restore(2, PendingActions.list(0));
        ActionScheduler.dispatchFromProcess(action2, origin, process);

        sinon.assert.notCalled(warnStub);
      });

      it("doesn't warn without a process", () => {
        leavePage();

        ActionScheduler.dispatchFromProcess(action1, origin, null);

        sinon.assert.notCalled(warnStub);
      });
    });
  });

  describe("isFromJsInterop()", () => {
    let clock, executeActionStub;

    beforeEach(() => {
      clock = sinon.useFakeTimers();
      executeActionStub = sinon.stub(ActionRunner, "execute").returns(null);
    });

    afterEach(() => {
      clock.restore();
      executeActionStub.restore();

      ActionQueue.entries = [];
      ActionScheduler.pendingJsInteropActions = [];
    });

    it("returns true for an action from dispatch()", () => {
      ActionScheduler.dispatch("page", "my_action", {a: 1});
      clock.tick(0);

      const action = executeActionStub.firstCall.args[0];

      assert.isTrue(ActionScheduler.isFromJsInterop(action));
    });

    it("returns true for an action from queuePendingJsInterop()", () => {
      ActionScheduler.pendingJsInteropActions = [["page", "my_action", {}]];
      ActionScheduler.queuePendingJsInterop();

      const {action} = ActionQueue.entries[0];

      assert.isTrue(ActionScheduler.isFromJsInterop(action));
    });

    it("returns false for another action", () => {
      const action = Type.actionStruct({
        name: Type.atom("my_action"),
        params: Type.map(),
        target: Type.bitstring("page"),
      });

      assert.isFalse(ActionScheduler.isFromJsInterop(action));
    });
  });

  describe("queuePendingActions()", () => {
    let clock, executeActionStub, warnStub;

    const actionNamed = (name, delay) =>
      Type.actionStruct({
        name: Type.atom(name),
        params: Type.map(),
        target: cid1,
        delay: Type.integer(delay),
      });

    const action1 = actionNamed("action_1", 100);
    const action2 = actionNamed("action_2", 200);

    // Added to the list alone, with no timer of its own, as in a document that took over the list.
    const addEntry = (action, delay, needsExactCount = false) =>
      PendingActions.add(0, action, 0, delay, needsExactCount);

    beforeEach(() => {
      clock = sinon.useFakeTimers({now: 1_000_000});
      ActionQueue.entries = [];
      executeActionStub = sinon.stub(ActionRunner, "execute");
      warnStub = sinon.stub(console, "warn");
    });

    afterEach(() => {
      ActionQueue.entries = [];
      clock.restore();
      sinon.restore();
    });

    it("queues the overdue actions in the order they were due, without running them", () => {
      const entry2 = addEntry(action2, 200, true);
      const entry1 = addEntry(action1, 100);
      clock.tick(200);

      ActionScheduler.queuePendingActions(0);

      sinon.assert.notCalled(executeActionStub);

      assert.deepStrictEqual(ActionQueue.entries, [
        {
          action: action1,
          epoch: 0,
          actorKeyChanges: 0,
          needsExactCount: false,
          pendingEntry: entry1,
        },
        {
          action: action2,
          epoch: 0,
          actorKeyChanges: 0,
          needsExactCount: true,
          pendingEntry: entry2,
        },
      ]);
    });

    it("queues an action any user may run after the logged-in user changed", () => {
      const entry = PendingActions.add(0, action1, null, 100, true);
      clock.tick(100);
      sinon.stub(PageUser, "actorKeyChanges").returns(1);

      ActionScheduler.queuePendingActions(0);

      assert.deepStrictEqual(ActionQueue.entries, [
        {
          action: action1,
          epoch: 0,
          actorKeyChanges: null,
          needsExactCount: true,
          pendingEntry: entry,
        },
      ]);

      sinon.assert.notCalled(warnStub);
    });

    it("runs an action whose delay hasn't run out after what is left of it", () => {
      addEntry(action1, 100);
      clock.tick(30);

      ActionScheduler.queuePendingActions(0);
      assert.deepStrictEqual(ActionQueue.entries, []);

      clock.tick(69);
      sinon.assert.notCalled(executeActionStub);

      clock.tick(1);
      sinon.assert.calledOnceWithExactly(executeActionStub, action1, 0, 0);
    });

    it("waits no longer than the action's own delay when the clock went back", () => {
      addEntry(action1, 100);
      clock.setSystemTime(500_000);

      ActionScheduler.queuePendingActions(0);

      clock.tick(100);
      sinon.assert.calledOnceWithExactly(executeActionStub, action1, 0, 0);
    });

    it("drops an action of another count of changes of the user, even one the queue would accept", () => {
      const isCurrentStub = sinon.stub(PageUser, "isCurrent").returns(true);
      sinon.stub(PageUser, "actorKeyChanges").returns(1);
      addEntry(action1, 0);

      ActionScheduler.queuePendingActions(0);

      sinon.assert.notCalled(isCurrentStub);
      assert.deepStrictEqual(ActionQueue.entries, []);
      assert.deepStrictEqual(PendingActions.list(0), []);

      sinon.assert.calledOnceWithExactly(
        warnStub,
        "Hologram: dropped an action that was waiting to run when the logged-in user changed:",
        ":action_1",
      );
    });

    it("sets a timer for each action from a process, also one dispatched before they fire", () => {
      const origin = {epoch: 0, actorKeyChanges: 0};

      const addProcessEntry = (action) =>
        PendingActions.add(0, action, 0, 0, true, null, origin);

      const action3 = actionNamed("action_3", 0);
      addProcessEntry(action1);
      addProcessEntry(action2);
      ActionScheduler.queuePendingActions(0);
      ActionScheduler.dispatchFromProcess(action3, origin);

      assert.deepStrictEqual(ActionQueue.entries, []);
      assert.equal(clock.countTimers(), 3);

      const ranAfterTimers = [1, 2, 3].map(() => {
        clock.next();
        return executeActionStub.getCalls().map((call) => call.args[0]);
      });

      assert.deepStrictEqual(ranAfterTimers, [
        [action1],
        [action1, action2],
        [action1, action2, action3],
      ]);

      assert.equal(clock.countTimers(), 0);
    });

    it("gives an awaiting action of another count of changes of the user one no user has", () => {
      sinon.stub(PageUser, "actorKeyChanges").returns(1);
      const entry1 = AwaitingActions.add(0, "my_component_1", 0);
      const entry2 = AwaitingActions.add(0, "my_component_2", 1);

      ActionScheduler.queuePendingActions(0);

      assert.deepStrictEqual(AwaitingActions.list(0), [entry1, entry2]);
      assert.equal(entry1.actorKeyChanges, -1);
      assert.equal(entry2.actorKeyChanges, 1);
    });
  });

  describe("queuePendingJsInterop()", () => {
    let originalDomEpoch, originalRegistryEpoch;

    beforeEach(() => {
      originalDomEpoch = PageEpochs.domEpoch;
      originalRegistryEpoch = PageEpochs.registryEpoch;

      ActionQueue.entries = [];
    });

    afterEach(() => {
      PageEpochs.domEpoch = originalDomEpoch;
      PageEpochs.registryEpoch = originalRegistryEpoch;

      ActionQueue.entries = [];
      ActionScheduler.pendingJsInteropActions = [];
    });

    it("queues what is buffered in order, boxed and stamped with the registry's epoch, and empties the buffer", () => {
      PageEpochs.domEpoch = 4;
      PageEpochs.registryEpoch = 3;

      ActionScheduler.pendingJsInteropActions = [
        ["page", "action_1", {a: 1}],
        ["my_component_1", "action_2", {}],
      ];

      ActionScheduler.queuePendingJsInterop();

      assert.deepStrictEqual(ActionQueue.entries, [
        {
          action: Type.actionStruct({
            name: Type.atom("action_1"),
            params: Type.map([[Type.atom("a"), Type.integer(1)]]),
            target: Type.bitstring("page"),
          }),
          epoch: 3,
          actorKeyChanges: 0,
          needsExactCount: false,
          pendingEntry: null,
        },
        {
          action: Type.actionStruct({
            name: Type.atom("action_2"),
            params: Type.map(),
            target: cid1,
          }),
          epoch: 3,
          actorKeyChanges: 0,
          needsExactCount: false,
          pendingEntry: null,
        },
      ]);

      assert.deepStrictEqual(ActionScheduler.pendingJsInteropActions, []);
    });

    // The shim stores undefined for the params that a call left out.
    it("gives the action empty params when the call had none", () => {
      ActionScheduler.pendingJsInteropActions = [
        ["page", "my_action", undefined],
      ];

      ActionScheduler.queuePendingJsInterop();

      assert.deepStrictEqual(
        Type.mapGet(ActionQueue.entries[0].action, Type.atom("params")),
        Type.map(),
      );
    });

    it("leaves out a dispatch that can't be boxed and raises its error later", () => {
      const clock = sinon.useFakeTimers();

      try {
        ActionScheduler.pendingJsInteropActions = [
          ["page", "action_1", {}],
          ["page", "a".repeat(256), {}],
          ["page", "my_action", {["a".repeat(256)]: 1}],
          ["page", "action_2", {}],
        ];

        ActionScheduler.queuePendingJsInterop();

        assert.deepStrictEqual(
          ActionQueue.entries.map(({action}) =>
            Type.mapGet(action, Type.atom("name")),
          ),
          [Type.atom("action_1"), Type.atom("action_2")],
        );

        assert.equal(clock.countTimers(), 2);

        for (let i = 0; i < 2; ++i) {
          assertBoxedError(
            () => clock.next(),
            "SystemLimitError",
            "a system limit has been reached",
          );
        }
      } finally {
        clock.restore();
      }
    });

    it("says that the arguments look swapped only for an action name that is a cid", () => {
      const clock = sinon.useFakeTimers();
      registerLongCid();

      try {
        ActionScheduler.pendingJsInteropActions = [
          ["my_action", longName, undefined],
          ["my_action", "b".repeat(256), undefined],
          ["page", "my_action", {[longName]: 1}],
        ];

        ActionScheduler.queuePendingJsInterop();

        for (const hint of [swappedArgumentsHint, null, null]) {
          assertSystemLimitError(() => clock.next(), hint);
        }
      } finally {
        clock.restore();
        ComponentRegistry.clear();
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
      ActionScheduler.queueSelfEchoes(Type.list([]));

      assert.deepStrictEqual(ActionQueue.entries, []);
    });

    it("enqueues each action in order, stamped with the page the registry answers for", () => {
      ActionScheduler.queueSelfEchoes(Type.list([action1, action2]));

      assert.deepStrictEqual(ActionQueue.entries, [
        {
          action: action1,
          epoch: PageEpochs.registryEpoch,
          actorKeyChanges: 0,
          needsExactCount: false,
          pendingEntry: null,
        },
        {
          action: action2,
          epoch: PageEpochs.registryEpoch,
          actorKeyChanges: 0,
          needsExactCount: false,
          pendingEntry: null,
        },
      ]);
    });

    it("schedules a delayed self echo instead of queueing it", () => {
      const scheduleActionStub = sinon.stub(ActionScheduler, "schedule");

      const delayedAction = Type.actionStruct({
        name: Type.atom("delayed_self_echo"),
        params: Type.map(),
        target: Type.bitstring("page"),
        delay: Type.integer(3000),
      });

      try {
        ActionScheduler.queueSelfEchoes(Type.list([action1, delayedAction]));

        sinon.assert.calledOnceWithExactly(
          scheduleActionStub,
          delayedAction,
          PageEpochs.registryEpoch,
          0,
        );

        assert.deepStrictEqual(ActionQueue.entries, [
          {
            action: action1,
            epoch: PageEpochs.registryEpoch,
            actorKeyChanges: 0,
            needsExactCount: false,
            pendingEntry: null,
          },
        ]);
      } finally {
        scheduleActionStub.restore();
      }
    });
  });

  describe("queueServerInits()", () => {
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
      ComponentRegistry.clear();
    });

    it("queues actions from all components that have next_action set", () => {
      ComponentRegistry.entries = Type.map([
        [cid1, entry1],
        [cid2, entry2],
      ]);

      ActionScheduler.queueServerInits();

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
        () => ActionScheduler.queueServerInits(),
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

      ActionScheduler.queueServerInits();

      const queuedActions = ActionQueue.entries.map((entry) => entry.action);
      assert.equal(queuedActions.length, 2);

      assert.deepStrictEqual(queuedActions[0], action1);
      assert.deepStrictEqual(queuedActions[1], action2);
    });

    it("handles empty component registry", () => {
      ActionScheduler.queueServerInits();

      const queuedActions = ActionQueue.entries.map((entry) => entry.action);
      assert.equal(queuedActions.length, 0);
    });

    it("handles component registry with only components without next_action", () => {
      ComponentRegistry.entries = Type.map([
        [cid4, entry4],
        [cid5, entry5],
      ]);

      ActionScheduler.queueServerInits();

      const queuedActions = ActionQueue.entries.map((entry) => entry.action);
      assert.equal(queuedActions.length, 0);
    });

    it("preserves existing target when action already has one", () => {
      ComponentRegistry.entries = Type.map([[cid1, entry1]]);

      ActionScheduler.queueServerInits();

      const queuedActions = ActionQueue.entries.map((entry) => entry.action);

      // Should not modify the action
      assert.deepStrictEqual(queuedActions[0], action1);

      assert.equal(ActionQueue.entries[0].epoch, PageEpochs.registryEpoch);
    });

    it("adds component ID as target when action has nil target", () => {
      ComponentRegistry.entries = Type.map([[cid3, entry3]]);

      ActionScheduler.queueServerInits();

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

      ActionScheduler.queueServerInits();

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

      ActionScheduler.queueServerInits();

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

    describe("with a command", () => {
      const commandFor = (target) =>
        Type.commandStruct({
          name: Type.atom("my_command"),
          params: Type.map([[Type.atom("a"), Type.integer(1)]]),
          target: target,
        });

      const entryWith = (data) =>
        Type.map([
          [Type.atom("module"), Type.alias("Module7")],
          [Type.atom("struct"), Type.componentStruct(data)],
        ]);

      const initResultEntry = (cid, nextCommand) => ({
        action: null,
        epoch: 5,
        actorKeyChanges: 2,
        needsExactCount: false,
        pendingEntry: null,
        initResult: {
          target: cid,
          nextCommand: nextCommand,
          nextPage: Type.nil(),
        },
      });

      beforeEach(() => {
        PageEpochs.registryEpoch = 5;
        sinon.stub(PageUser, "actorKeyChanges").returns(2);
      });

      afterEach(() => {
        PageEpochs.registryEpoch = 0;
        sinon.restore();
      });

      it("queues the command with the component, the page and the count of user changes", () => {
        ComponentRegistry.entries = Type.map([
          [cid1, entryWith({nextCommand: commandFor(Type.nil())})],
        ]);

        ActionScheduler.queueServerInits();

        assert.deepStrictEqual(ActionQueue.entries, [
          initResultEntry(cid1, commandFor(Type.nil())),
        ]);
      });

      it("keeps the command's own target", () => {
        ComponentRegistry.entries = Type.map([
          [cid1, entryWith({nextCommand: commandFor(cid2)})],
        ]);

        ActionScheduler.queueServerInits();

        assert.deepStrictEqual(ActionQueue.entries, [
          initResultEntry(cid1, commandFor(cid2)),
        ]);
      });

      it("queues the command before the action of the same init", () => {
        ComponentRegistry.entries = Type.map([
          [
            cid1,
            entryWith({
              nextAction: action1,
              nextCommand: commandFor(Type.nil()),
            }),
          ],
        ]);

        ActionScheduler.queueServerInits();

        assert.deepStrictEqual(ActionQueue.entries, [
          initResultEntry(cid1, commandFor(Type.nil())),
          {
            action: action1,
            epoch: 5,
            actorKeyChanges: 2,
            needsExactCount: false,
            pendingEntry: null,
          },
        ]);
      });

      it("clears the command and the action from the component struct in the registry", () => {
        ComponentRegistry.entries = Type.map([
          [
            cid1,
            entryWith({
              nextAction: action1,
              nextCommand: commandFor(Type.nil()),
            }),
          ],
        ]);

        ActionScheduler.queueServerInits();

        assert.deepStrictEqual(
          ComponentRegistry.getComponentStruct(cid1),
          Type.componentStruct(),
        );
      });
    });

    // A delay in init/3 means "this long after the mount", and an entry runs as soon as it can.
    it("schedules a delayed action instead of queueing it", () => {
      const scheduleActionStub = sinon.stub(ActionScheduler, "schedule");

      try {
        ComponentRegistry.entries = Type.map([[cid1, delayedEntry]]);

        ActionScheduler.queueServerInits();

        const expectedAction = Erlang_Maps["put/3"](
          Type.atom("target"),
          cid1,
          delayedAction,
        );

        sinon.assert.calledOnceWithExactly(
          scheduleActionStub,
          expectedAction,
          PageEpochs.registryEpoch,
          0,
        );

        assert.deepStrictEqual(ActionQueue.entries, []);
      } finally {
        scheduleActionStub.restore();
      }
    });
  });

  describe("refreshPendingActions()", () => {
    const actionNamed = (name) =>
      Type.actionStruct({name: Type.atom(name), target: cid1});

    let changesStub, warnStub;

    beforeEach(() => {
      changesStub = sinon.stub(PageUser, "actorKeyChanges").returns(1);
      warnStub = sinon.stub(console, "warn");
    });

    afterEach(() => {
      PageUser.noteMountEpochStart(0);
      changesStub.restore();
      warnStub.restore();
    });

    it("drops the actions of an earlier user with a warning and keeps the others", () => {
      PendingActions.add(3, actionNamed("action_1"), 0, 100, false);

      const entry2 = PendingActions.add(
        3,
        actionNamed("action_2"),
        1,
        100,
        false,
      );

      ActionScheduler.refreshPendingActions(3);

      assert.deepStrictEqual(PendingActions.list(3), [entry2]);

      sinon.assert.calledOnceWithExactly(
        warnStub,
        "Hologram: dropped an action that was waiting to run when the logged-in user changed:",
        ":action_1",
      );
    });

    it("stamps an action the page's own mount changed the user after, unless the server pushed it", () => {
      PageUser.noteMount(3, 0);

      const entry1 = PendingActions.add(
        3,
        actionNamed("action_1"),
        0,
        100,
        false,
      );

      PendingActions.add(3, actionNamed("action_2"), 0, 100, true);

      ActionScheduler.refreshPendingActions(3);

      assert.equal(PendingActions.list(3).length, 1);
      assert.strictEqual(PendingActions.list(3)[0], entry1);
      assert.equal(entry1.actorKeyChanges, 1);
      sinon.assert.calledOnce(warnStub);
    });

    it("stamps the awaiting actions of the user of now and leaves the others", () => {
      PageUser.noteMount(3, 0);

      const entry1 = AwaitingActions.add(3, "my_component_1", 0);
      const entry2 = AwaitingActions.add(3, "my_component_2", -1);

      ActionScheduler.refreshPendingActions(3);

      assert.deepStrictEqual(AwaitingActions.list(3), [entry1, entry2]);
      assert.equal(entry1.actorKeyChanges, 1);
      assert.equal(entry2.actorKeyChanges, -1);
      sinon.assert.notCalled(warnStub);
    });
  });

  describe("schedule()", () => {
    let clock, executeActionStub;

    const action1 = Type.actionStruct({
      name: Type.atom("test_action"),
      params: Type.map(),
      target: cid1,
    });

    beforeEach(() => {
      clock = sinon.useFakeTimers();

      executeActionStub = sinon
        .stub(ActionRunner, "execute")
        .callsFake((_action) => null);
    });

    afterEach(() => {
      clock.restore();
      sinon.restore();
    });

    it("schedules action execution with setTimeout and 0 delay", () => {
      // Before scheduling, ActionRunner.execute should not have been called
      sinon.assert.notCalled(executeActionStub);

      ActionScheduler.schedule(action1);

      // Action should not execute immediately
      sinon.assert.notCalled(executeActionStub);

      // Advance time by 0ms to trigger setTimeout callback
      clock.tick(0);

      // Now the action should have been executed
      sinon.assert.calledOnceWithExactly(executeActionStub, action1, 0, 0);
    });

    it("raises BadMapError when the action isn't a map", () => {
      assertBoxedError(
        () => ActionScheduler.schedule(Type.atom("abc")),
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

      ActionScheduler.schedule(action);

      clock.tick(49);
      sinon.assert.notCalled(executeActionStub);

      clock.tick(1);
      sinon.assert.calledOnceWithExactly(executeActionStub, action, 0, 0);
    });

    // The ordinary case: nothing is in flight, so the page on screen is the page the registry
    // answers for and the action it carries resolves against it.
    it("executes an action stamped with the current stable epoch", () => {
      ActionScheduler.schedule(action1);
      clock.tick(0);

      sinon.assert.calledOnceWithExactly(executeActionStub, action1, 0, 0);
    });

    // The shape a history restoration leaves behind: the registry has moved on while the page the
    // action came from is still on screen, so the page it was aimed at is already gone.
    it("drops an action stamped below the current epoch", () => {
      const warnStub = sinon.stub(console, "warn");

      try {
        PageEpochs.registryEpoch = 1;

        ActionScheduler.schedule(action1, 0);
        clock.tick(0);

        sinon.assert.notCalled(executeActionStub);
        sinon.assert.calledOnce(warnStub);
      } finally {
        PageEpochs.registryEpoch = 0;
        warnStub.restore();
      }
    });

    it("schedules multiple actions independently", () => {
      const action2 = Type.actionStruct({
        name: Type.atom("test_action_2"),
        params: Type.map(),
        target: Type.bitstring("component_2"),
      });

      ActionScheduler.schedule(action1);
      ActionScheduler.schedule(action2);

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

      ActionScheduler.schedule(actionWithDelay);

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

      ActionScheduler.schedule(actionDelayed300);
      ActionScheduler.schedule(actionDelayed100);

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

      ActionScheduler.schedule(actionZeroDelay);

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

  describe("schedulePushed()", () => {
    let originalChunkDigests,
      originalComponentsEpoch,
      originalRegistryEpoch,
      scheduleActionStub;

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

    const announce = (digest, define = () => null) => {
      globalThis.Hologram.pendingScripts = [{define: define, digest: digest}];
      ScriptRegistry.defineLoaded({});
    };

    beforeEach(() => {
      originalChunkDigests = PageCode.chunkDigests;
      originalComponentsEpoch = PageEpochs.componentsEpoch;
      originalRegistryEpoch = PageEpochs.registryEpoch;
      PageCode.chunkDigests = new Set();
      PageEpochs.componentsEpoch = 3;
      PageEpochs.registryEpoch = 3;

      scheduleActionStub = sinon.stub(ActionScheduler, "schedule");
    });

    afterEach(() => {
      PageCode.chunkDigests = originalChunkDigests;
      PageEpochs.componentsEpoch = originalComponentsEpoch;
      PageEpochs.registryEpoch = originalRegistryEpoch;
      scheduleActionStub.restore();

      chunkScripts().forEach((script) => script.remove());
      ScriptRegistry.defineFunctions.clear();
      ScriptRegistry.neededDigests.clear();
      ScriptRegistry.outdatedDigests.clear();
      ScriptRegistry.paths.clear();
      ScriptRegistry.reportedLoads.clear();
      ScriptRegistry.unsettledRequests.clear();
      ScriptRegistry.statuses.clear();
      ScriptRegistry.waiters = [];
      delete globalThis.Hologram.pendingScripts;
    });

    it("fetches the chunks the tab lacks", () => {
      ScriptRegistry.statuses.set("AAAAAAAA", "loaded");

      ActionScheduler.schedulePushed(action, ["AAAAAAAA", "BBBBBBBB"]);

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
        ActionScheduler.schedulePushed(action, ["AAAAAAAA"]);

        actorKeyChanges = 1;
        announce("AAAAAAAA");
        await flushPromises();

        sinon.assert.calledOnceWithExactly(
          scheduleActionStub,
          action,
          3,
          0,
          true,
          null,
        );
      } finally {
        Hologram.dataLayer = null;
      }
    });

    // A mount that takes up another user keeps what the page dispatched, not what the server pushed.
    it("schedules the action marked as pushed", () => {
      ActionScheduler.schedulePushed(action, []);

      assert.isTrue(scheduleActionStub.firstCall.args[3]);
    });

    it("schedules the action at once when it needs no chunk", () => {
      ActionScheduler.schedulePushed(action, []);

      sinon.assert.calledOnceWithExactly(
        scheduleActionStub,
        action,
        3,
        0,
        true,
        null,
      );
    });

    it("schedules the action at once when the tab has its chunks", () => {
      ScriptRegistry.statuses.set("AAAAAAAA", "loaded");

      ActionScheduler.schedulePushed(action, ["AAAAAAAA"]);

      sinon.assert.calledOnceWithExactly(
        scheduleActionStub,
        action,
        3,
        0,
        true,
        null,
      );
      assert.deepStrictEqual(chunkScripts(), []);
    });

    describe("when the tab's page code moved to another build", () => {
      const assertDefinedAgainWhenNamed = (define) => {
        assert.isTrue(ScriptRegistry.isOutdated("AAAAAAAA"));
        PageCode.requestPageChunks(["AAAAAAAA"]);
        sinon.assert.calledTwice(define);
        assert.isFalse(ScriptRegistry.isOutdated("AAAAAAAA"));
      };

      it("schedules the action at once with a chunk the tab has, which isn't defined again", () => {
        const define = sinon.spy();
        announce("AAAAAAAA", define);
        PageCode.outdateScripts();

        ActionScheduler.schedulePushed(action, ["AAAAAAAA"]);

        sinon.assert.calledOnce(scheduleActionStub);
        sinon.assert.calledOnce(define);
      });

      it("has a chunk the action waits for defined when it arrives, and again when a payload names it", async () => {
        const define = sinon.spy();
        ActionScheduler.schedulePushed(action, ["AAAAAAAA"]);
        PageCode.outdateScripts();

        announce("AAAAAAAA", define);
        await flushPromises();

        sinon.assert.calledOnce(define);
        sinon.assert.calledOnce(scheduleActionStub);
        assertDefinedAgainWhenNamed(define);
      });

      it("has a chunk that was set aside defined, schedules the action at once, and has the chunk defined again when a payload names it", () => {
        const define = sinon.spy();
        PageCode.requestChunks(["AAAAAAAA"]);
        PageCode.outdateScripts();
        announce("AAAAAAAA", define);

        sinon.assert.notCalled(define);

        ActionScheduler.schedulePushed(action, ["AAAAAAAA"]);

        sinon.assert.calledOnce(define);
        sinon.assert.calledOnce(scheduleActionStub);
        assertDefinedAgainWhenNamed(define);
      });
    });

    // A navigation while the chunk is fetched must leave the action stamped with the page it was
    // sent to, so that the queue drops it when no snapshot can bring that page back.
    it("schedules the action once its chunks have loaded, stamped with the epoch it arrived in", async () => {
      ActionScheduler.schedulePushed(action, ["AAAAAAAA", "BBBBBBBB"]);
      PageEpochs.componentsEpoch = 4;
      PageEpochs.registryEpoch = 4;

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
      PageEpochs.registryEpoch = 4;

      ActionScheduler.schedulePushed(action, []);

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
      ActionScheduler.schedulePushed(action, [], 7);

      sinon.assert.calledOnceWithExactly(
        scheduleActionStub,
        action,
        7,
        0,
        true,
        null,
      );
    });

    it("schedules the action once its chunks have loaded, stamped with the epoch it is given", async () => {
      ActionScheduler.schedulePushed(action, ["AAAAAAAA"], 7);
      PageEpochs.componentsEpoch = 4;
      PageEpochs.registryEpoch = 4;

      announce("AAAAAAAA");
      await flushPromises();

      sinon.assert.calledOnceWithExactly(
        scheduleActionStub,
        action,
        7,
        0,
        true,
        null,
      );
    });

    // A broadcast authorized by nobody is for whoever is logged in once its chunks are in.
    it("schedules an action for any user, with its callback, once its chunks have loaded", async () => {
      const onRun = () => {};

      ActionScheduler.schedulePushed(action, ["AAAAAAAA"], 3, null, onRun);

      announce("AAAAAAAA");
      await flushPromises();

      sinon.assert.calledOnceWithExactly(
        scheduleActionStub,
        action,
        3,
        null,
        true,
        onRun,
      );
    });

    it("calls the callback for a scheduled action right before it schedules the action", () => {
      const onScheduled = sinon.spy();

      ActionScheduler.schedulePushed(action, [], 3, null, null, onScheduled);

      sinon.assert.calledOnce(onScheduled);
      sinon.assert.callOrder(onScheduled, scheduleActionStub);
    });

    it("calls the callback for a scheduled action only once its chunks have loaded", async () => {
      const onScheduled = sinon.spy();

      ActionScheduler.schedulePushed(
        action,
        ["AAAAAAAA"],
        3,
        null,
        null,
        onScheduled,
      );

      await flushPromises();
      sinon.assert.notCalled(onScheduled);

      announce("AAAAAAAA");
      await flushPromises();

      sinon.assert.calledOnce(onScheduled);
      sinon.assert.callOrder(onScheduled, scheduleActionStub);
    });

    it("drops the action, says so and calls no callback, when one of its chunks fails to load", async () => {
      const onScheduled = sinon.spy();
      const warnStub = sinon.stub(console, "warn");

      try {
        ActionScheduler.schedulePushed(
          action,
          ["AAAAAAAA"],
          3,
          null,
          null,
          onScheduled,
        );

        const [script] = chunkScripts();

        assert.lengthOf(
          errorsRaisedLater(() => script.onerror()),
          1,
        );
        await flushPromises();

        sinon.assert.notCalled(scheduleActionStub);
        sinon.assert.notCalled(onScheduled);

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

  describe("takeOverShim()", () => {
    afterEach(() => {
      ActionScheduler.pendingJsInteropActions = [];
      delete globalThis.Hologram._pendingJsInteropActions;
    });

    it("takes the shim's buffer and removes it from the global", () => {
      const buffer = [["page", "my_action", {}]];
      globalThis.Hologram._pendingJsInteropActions = buffer;

      ActionScheduler.takeOverShim();

      assert.strictEqual(ActionScheduler.pendingJsInteropActions, buffer);
      assert.notProperty(globalThis.Hologram, "_pendingJsInteropActions");
    });
  });
});
