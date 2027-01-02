"use strict";

import {
  assert,
  assertBoxedError,
  defineRuntimeGlobals,
  sinon,
  syncFunFixture,
} from "../support/helpers.mjs";

import {unbox} from "../../../assets/js/elixir/hologram/js.mjs";

import ActionScheduler from "../../../assets/js/action_scheduler.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import * as Elixir_Hologram from "../../../assets/js/elixir/hologram.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// Client-only: it schedules an action in the browser. The checks of the action's arguments are covered by
// test/elixir/hologram_test.exs.
describe("Elixir_Hologram", () => {
  // The places it's refused in are also tested with real renders, in renderer_derived_test.mjs.
  describe("schedule_action/1", () => {
    const scheduleAction = Elixir_Hologram["schedule_action/1"];

    const origin = {epoch: 1, actorKeyChanges: 2};
    const pageOrigin = {epoch: 3, actorKeyChanges: 4};

    const action = Type.actionStruct({
      name: Type.atom("my_action"),
      params: Type.map([[Type.atom("a"), Type.integer(1)]]),
      target: Type.bitstring("my_cid"),
    });

    const outsideMessage = (where) =>
      `can't call Hologram.dispatch_action/3 ${where}. Call it in an action, in a process or in a callback JavaScript calls. In init/2, use put_action/3 instead.`;

    const sharedServerMessage =
      "can't call Hologram.dispatch_action/3 in a process of a server the whole app shares, like the one behind :timer.apply_after/4, because it works for no page. Call it in a process spawned in an action instead, which can wait with Process.sleep/1.";

    let dispatchStub;

    // Spawns a process that schedules the action, runs it, and returns it.
    const runSpawned = () => {
      const process = Scheduler.spawn((stack) => {
        Scheduler.state.x[0] = scheduleAction(action);
        return stack.pop();
      }, []);

      Scheduler.run();

      return process;
    };

    // Makes the JS function of an Elixir fun that schedules the action.
    const makeCallback = () =>
      unbox(
        syncFunFixture([], () => {
          scheduleAction(action);
          return Type.nil();
        }),
        Type.alias("MyModule"),
      );

    beforeEach(() => {
      Scheduler.reset();
      ERTS.pageOrigin = () => pageOrigin;

      dispatchStub = sinon.stub(ActionScheduler, "dispatchFromProcess");
    });

    afterEach(() => {
      sinon.restore();

      Scheduler.reset();
      ERTS.pageOrigin = null;
    });

    it("gives the action and the origin of the running process to the action scheduler", () => {
      const result = Scheduler.start(() => scheduleAction(action), [], {
        origin: origin,
      });

      assert.deepStrictEqual(result, Type.atom("ok"));

      sinon.assert.calledOnce(dispatchStub);
      assert.strictEqual(dispatchStub.firstCall.args[0], action);
      assert.strictEqual(dispatchStub.firstCall.args[1], origin);
      assert.isNull(dispatchStub.firstCall.args[2]);
    });

    it("works in a process spawned by code outside the processes", () => {
      const process = Interpreter.withNoWaitPlace(
        () => "MyModule.init/2",
        () => runSpawned(),
      );

      assert.deepStrictEqual(process.result, Type.atom("ok"));
      sinon.assert.calledOnce(dispatchStub);
      assert.strictEqual(dispatchStub.firstCall.args[0], action);
      assert.strictEqual(dispatchStub.firstCall.args[1], pageOrigin);
      assert.strictEqual(dispatchStub.firstCall.args[2], process);
    });

    it("works in a callback JavaScript calls, for the page of its maker", () => {
      const callback = Scheduler.start(makeCallback, [], {origin: origin});

      assert.isNull(callback());
      sinon.assert.calledOnceWithExactly(dispatchStub, action, origin, null);
    });

    it("gives no process for a callback that JavaScript calls during a spawned process", () => {
      const callback = Scheduler.start(makeCallback, [], {origin: origin});

      Scheduler.spawn((stack) => {
        callback();
        return stack.pop();
      }, []);

      Scheduler.run();

      sinon.assert.calledOnceWithExactly(dispatchStub, action, origin, null);
    });

    it("raises outside the processes, with the name of the place", () => {
      assertBoxedError(
        () =>
          Interpreter.withNoWaitPlace(
            () => "MyModule.init/2",
            () => scheduleAction(action),
          ),
        "Hologram.MisuseError",
        outsideMessage("in MyModule.init/2"),
      );

      sinon.assert.notCalled(dispatchStub);
    });

    it("raises outside the processes when the place isn't known", () => {
      assertBoxedError(
        () => scheduleAction(action),
        "Hologram.MisuseError",
        outsideMessage("here"),
      );

      sinon.assert.notCalled(dispatchStub);
    });

    it("raises in a process that works for no page", () => {
      assertBoxedError(
        () => Scheduler.start(() => scheduleAction(action), [], {origin: null}),
        "Hologram.MisuseError",
        sharedServerMessage,
      );

      sinon.assert.notCalled(dispatchStub);
    });

    it("raises in a callback made by a process that works for no page", () => {
      const callback = Scheduler.start(makeCallback, [], {origin: null});

      assertBoxedError(callback, "Hologram.MisuseError", sharedServerMessage);
      sinon.assert.notCalled(dispatchStub);
    });
  });
});
