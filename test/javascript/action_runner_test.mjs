"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedErrorAsync,
  buildCantWaitHereErrorMsg,
  clauseFunFixture,
  contextFixture,
  defineFunctionFixture,
  defineRuntimeGlobals,
  registerWebApis,
  runInProcess,
  setDataLayer,
  sinon,
  syncFunFixture,
  waitForEventLoop,
} from "./support/helpers.mjs";

import ActionQueue from "../../assets/js/action_queue.mjs";
import ActionRunner from "../../assets/js/action_runner.mjs";
import ActionScheduler from "../../assets/js/action_scheduler.mjs";
import AwaitingActions from "../../assets/js/awaiting_actions.mjs";
import BackForward from "../../assets/js/back_forward.mjs";
import Batches from "../../assets/js/batches.mjs";
import Bitstring from "../../assets/js/bitstring.mjs";
import BrowserLocation from "../../assets/js/browser_location.mjs";
import Client from "../../assets/js/client.mjs";
import ComponentProcesses from "../../assets/js/component_processes.mjs";
import ComponentRegistry from "../../assets/js/component_registry.mjs";
import DataLayer from "../../assets/js/data_layer.mjs";
import * as Elixir_Task from "../../assets/js/elixir/task.mjs";
import ERTS from "../../assets/js/erts.mjs";
import * as Elixir_Hologram_DB from "../../assets/js/elixir/hologram/db.mjs";
import Hologram from "../../assets/js/hologram.mjs";
import HologramBoxedError from "../../assets/js/errors/boxed_error.mjs";
import Interpreter from "../../assets/js/interpreter.mjs";
import LocalDatabase from "../../assets/js/local_database.mjs";
import Navigation from "../../assets/js/navigation.mjs";
import Overlay from "../../assets/js/overlay.mjs";
import PageEpochs from "../../assets/js/page_epochs.mjs";
import PageMount from "../../assets/js/page_mount.mjs";
import PageRender from "../../assets/js/page_render.mjs";
import PageSnapshots from "../../assets/js/page_snapshots.mjs";
import PageUser from "../../assets/js/page_user.mjs";
import PendingActions from "../../assets/js/pending_actions.mjs";
import Renderer from "../../assets/js/renderer.mjs";
import Scheduler from "../../assets/js/erts/scheduler.mjs";
import SyncStream from "../../assets/js/sync_stream.mjs";
import Type from "../../assets/js/type.mjs";

import {defineModule7Fixture} from "./support/fixtures/hologram/module_7.mjs";

defineRuntimeGlobals();
registerWebApis();
defineModule7Fixture();

const cid1 = Type.bitstring("my_component_1");
const cid2 = Type.bitstring("my_component_2");
const module7 = Type.alias("Hologram.Test.Fixtures.Module7");

const CANT_AWAIT_MESSAGE = buildCantWaitHereErrorMsg(
  "await a task with Task.await/1",
);

describe("ActionRunner", () => {
  describe("execute()", () => {
    let callNamedFunctionStub, flushStub, originalNavigationCount, renderStub;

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
      originalNavigationCount = Navigation.count;

      callNamedFunctionStub = sinon
        .stub(Interpreter, "callNamedFunction")
        .callsFake((_module, _fun, _args, _context) =>
          Type.componentStruct({state: Type.map()}),
        );

      // Sending is the queue's own business, specified in batches_test.mjs. Left real, every batch
      // sealed here would go to a fetch that rejects, and the retry that arms would outlive the test.
      flushStub = sinon.stub(Batches, "flush");

      // The result of a dispatch is rendered, which needs a page these tests don't mount.
      renderStub = sinon.stub(PageRender, "render").callsFake(() => null);
    });

    afterEach(() => {
      ActionQueue.entries = [];
      ComponentRegistry.clear();
      Batches.reset();
      Hologram.dataLayer = null;
      Navigation.count = originalNavigationCount;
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

    // The action of a Hologram.dispatchAction call, taken before its timer fires, which needs
    // fake timers.
    const dispatched = (...args) => {
      ActionScheduler.dispatch(...args);

      return PendingActions.list(PageEpochs.domEpoch).at(-1).action;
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
        () => ActionRunner.execute(actionFor(Type.bitstring("nonexistent"))),
        "ArgumentError",
        'invalid action target, there is no component with CID: "nonexistent"',
      );
    });

    describe("for a target the registry does not hold, with an action's name that can be a cid", () => {
      let clock;

      beforeEach(() => {
        clock = sinon.useFakeTimers();
      });

      afterEach(() => {
        PendingActions.lists.delete(PageEpochs.domEpoch);
        clock.restore();
      });

      it("says that the arguments look swapped when the call from JavaScript has a cid as the name", () => {
        registered(Type.bitstring("page"));

        assertBoxedError(
          () => ActionRunner.execute(dispatched("increment", "page")),
          "ArgumentError",
          'invalid action target, there is no component with CID: "increment". The arguments of Hologram.dispatchAction look swapped. Since Hologram 0.14 the target comes first: Hologram.dispatchAction("page", "increment", params)',
        );
      });

      it("doesn't say it when the action isn't from JavaScript", () => {
        registered(Type.bitstring("page"));

        const action = Type.actionStruct({
          name: Type.atom("page"),
          params: Type.map(),
          target: Type.bitstring("increment"),
        });

        assertBoxedError(
          () => ActionRunner.execute(action),
          "ArgumentError",
          'invalid action target, there is no component with CID: "increment"',
        );
      });

      it("doesn't say it when the name is no cid", () => {
        registered(Type.bitstring("page"));

        assertBoxedError(
          () => ActionRunner.execute(dispatched("nonexistent", "increment")),
          "ArgumentError",
          'invalid action target, there is no component with CID: "nonexistent"',
        );
      });

      it("doesn't say it when the call has no name", () => {
        assertBoxedError(
          () => ActionRunner.execute(dispatched("nonexistent")),
          "ArgumentError",
          'invalid action target, there is no component with CID: "nonexistent"',
        );
      });
    });

    describe("for a target whose module has no action of the name", () => {
      const moduleExName = "ActionRunnerTest.Search";
      const missingModuleExName = "ActionRunnerTest.WithoutAction";
      const sharedModuleExName = "ActionRunnerTest.Shared";

      const hint =
        'The arguments of Hologram.dispatchAction look swapped. Since Hologram 0.14 the target comes first: Hologram.dispatchAction("page", "search", params)';

      let clock;

      // Runs the action and returns the error it raises.
      const errorOf = (action) => {
        try {
          ActionRunner.execute(action);
        } catch (error) {
          return error;
        }

        assert.fail("nothing was raised");
      };

      const registeredAs = (cidText, moduleName) => {
        const cid = Type.bitstring(cidText);

        ComponentRegistry.putEntry(
          cid,
          Type.map([
            [Type.atom("module"), Type.alias(moduleName)],
            [
              Type.atom("struct"),
              Type.componentStruct({nextAction: Type.nil()}),
            ],
          ]),
        );

        ComponentRegistry.putComponentDerived(cid, Type.map());
      };

      const clause = (name, body) => ({
        params: (_context) => [
          Type.atom(name),
          Type.matchPlaceholder(),
          Type.matchPlaceholder(),
        ],
        guards: [],
        body,
      });

      beforeEach(() => {
        clock = sinon.useFakeTimers();
        callNamedFunctionStub.restore();

        ComponentProcesses.reset();
        Scheduler.reset();
        ERTS.scheduler = Scheduler;

        defineFunctionFixture(moduleExName, "helper", 1, "public", [
          {
            params: (_context) => [Type.atom("known")],
            guards: [],
            body: (_context) => Type.atom("ok"),
          },
        ]);

        // None of these functions has a clause for the action's name.
        for (const [functionName, arity] of [
          ["action", 2],
          ["action", 3],
          ["helper", 3],
        ]) {
          defineFunctionFixture(
            sharedModuleExName,
            functionName,
            arity,
            "public",
            [
              {
                params: (_context) => [
                  Type.atom("known"),
                  ...Array.from({length: arity - 1}, () =>
                    Type.matchPlaceholder(),
                  ),
                ],
                guards: [],
                body: (_context) => Type.atom("ok"),
              },
            ],
          );
        }

        // A clause that calls the function of the shared module with the action's own name first.
        const handingOver = (name, functionName, arity) =>
          clause(name, (_context) =>
            globalThis.Elixir_ActionRunnerTest_Shared[
              `${functionName}/${arity}`
            ](...[Type.atom(name), Type.map(), Type.nil()].slice(0, arity)),
          );

        defineFunctionFixture(moduleExName, "action", 3, "public", [
          handingOver("handing_over", "action", 3),
          handingOver("calling_action_2", "action", 2),
          handingOver("calling_helper_3", "helper", 3),
          // Raises another reason from the frame that action/3 has when it lacks the clause.
          clause("raising_badarg", (_context) =>
            Interpreter.raiseBifError(
              "badarg",
              moduleExName,
              "action",
              [Type.atom("raising_badarg"), Type.map(), Type.nil()],
              null,
            ),
          ),
          clause("calling_helper", (_context) =>
            globalThis.Elixir_ActionRunnerTest_Search["helper/1"](
              Type.atom("page"),
            ),
          ),
          clause("calling_action", (_context) =>
            globalThis.Elixir_ActionRunnerTest_Search["action/3"](
              Type.atom("page"),
              Type.map(),
              Type.nil(),
            ),
          ),
        ]);

        defineFunctionFixture(missingModuleExName, "other", 0, "public", []);

        registeredAs("page", missingModuleExName);
        registeredAs("search", moduleExName);
      });

      afterEach(() => {
        PendingActions.lists.delete(PageEpochs.domEpoch);
        clock.restore();
        ComponentProcesses.reset();
        Scheduler.reset();
        ERTS.scheduler = null;
        globalThis.Hologram.config.stacktraces = false;
        delete globalThis.Elixir_ActionRunnerTest_Search;
        delete globalThis.Elixir_ActionRunnerTest_Shared;
        delete globalThis.Elixir_ActionRunnerTest_WithoutAction;
      });

      for (const stacktraces of [true, false]) {
        describe(`with client stacktraces ${stacktraces ? "on" : "off"}`, () => {
          beforeEach(() => {
            globalThis.Hologram.config.stacktraces = stacktraces;
          });

          it("says that the arguments look swapped when action/3 has no clause for the name", () => {
            const error = errorOf(dispatched("search", "page"));

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.equal(error.type, "FunctionClauseError");

            assert.match(
              // eslint-disable-next-line hologram/no-term-field-access -- not a term
              error.text,
              /^no function clause matching in ActionRunnerTest\.Search\.action\/3\n/,
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.isTrue(error.text.endsWith(`\n\n${hint}\n`));
            assert.isTrue(Object.hasOwn(error, "message"));
            assert.include(error.message, hint);
          });

          it("says it when there is no action/3", () => {
            registeredAs("search", missingModuleExName);

            const error = errorOf(dispatched("search", "page"));

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.equal(error.type, "UndefinedFunctionError");

            assert.match(
              // eslint-disable-next-line hologram/no-term-field-access -- not a term
              error.text,
              /^function ActionRunnerTest\.WithoutAction\.action\/3 is undefined/,
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            assert.include(error.text, `\n\n${hint}`);
            assert.include(error.message, hint);
          });
        });
      }

      describe("when the component's process was suspended, so that the action starts later", () => {
        // Runs the action, calls the function before the action starts, and returns the action's error.
        const lateErrorOf = async (action, beforeStart = () => {}) => {
          const root = Scheduler.current();

          const process = ComponentProcesses.take(
            PageEpochs.registryEpoch,
            Type.bitstring("search"),
            Type.alias(moduleExName),
          );

          Scheduler.suspend(root, process);

          const promise = ActionRunner.execute(action);
          assert.instanceOf(promise, Promise);

          beforeStart();
          Scheduler.unsuspend(root, process);
          Scheduler.run();

          const error = await promise.then(
            () => assert.fail("nothing was raised"),
            (reason) => reason,
          );

          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.equal(error.type, "FunctionClauseError");

          return error;
        };

        it("says it", async () => {
          const error = await lateErrorOf(dispatched("search", "page"));

          assert.include(error.message, hint);
        });

        it("says it when the action was preempted before it failed", async () => {
          const fun = globalThis.Elixir_ActionRunnerTest_Search["action/3"];
          let isPreempted = false;

          fun.entry = (stack) => {
            if (!isPreempted) {
              isPreempted = true;

              return Scheduler.preempt(fun.entry);
            }

            Scheduler.state.x[0] = fun(...Scheduler.state.x.slice(0, 3));

            return stack.pop();
          };

          const promise = ActionRunner.execute(dispatched("search", "page"));
          Scheduler.run();
          const error = await promise.catch((error) => error);

          assert.isTrue(isPreempted);
          assert.include(error.message, hint);
        });

        it("says it when the page changed to one without the component before the action failed", async () => {
          const error = await lateErrorOf(dispatched("search", "page"), () =>
            ComponentRegistry.clear(),
          );

          assert.include(error.message, hint);
        });

        it("doesn't say it when only the page it changed to has a component with the name as its cid", async () => {
          const error = await lateErrorOf(dispatched("search", "other"), () => {
            ComponentRegistry.clear();
            registeredAs("other", moduleExName);
          });

          assert.notInclude(error.message, "look swapped");
        });
      });

      it("says it when the action handed over to another module's action/3", () => {
        registeredAs("handing_over", moduleExName);

        const error = errorOf(dispatched("search", "handing_over"));

        assert.match(
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          error.text,
          /^no function clause matching in ActionRunnerTest\.Shared\.action\/3\n/,
        );

        assert.include(
          error.message,
          'look swapped. Since Hologram 0.14 the target comes first: Hologram.dispatchAction("handing_over", "search", params)',
        );
      });

      const assertNoHint = (action, type) => {
        const error = errorOf(action);

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.equal(error.type, type);
        assert.notInclude(error.message, "look swapped");
      };

      it("doesn't say it when the action isn't from JavaScript", () => {
        const action = Type.actionStruct({
          name: Type.atom("page"),
          params: Type.map(),
          target: Type.bitstring("search"),
        });

        assertNoHint(action, "FunctionClauseError");
      });

      it("doesn't say it when the name is no cid", () => {
        assertNoHint(dispatched("search", "unknown"), "FunctionClauseError");
      });

      it("doesn't say it when a function the action called has no clause", () => {
        registeredAs("calling_helper", moduleExName);

        assertNoHint(
          dispatched("search", "calling_helper"),
          "FunctionClauseError",
        );
      });

      it("doesn't say it when another function with 3 args, the name first, has no clause", () => {
        registeredAs("calling_helper_3", moduleExName);

        assertNoHint(
          dispatched("search", "calling_helper_3"),
          "FunctionClauseError",
        );
      });

      it("doesn't say it when an action function with 2 args has no clause", () => {
        registeredAs("calling_action_2", moduleExName);

        assertNoHint(
          dispatched("search", "calling_action_2"),
          "FunctionClauseError",
        );
      });

      it("doesn't say it when action/3 raised another reason", () => {
        registeredAs("raising_badarg", moduleExName);

        assertNoHint(dispatched("search", "raising_badarg"), "ArgumentError");
      });

      it("doesn't say it when the action called action/3 with another name", () => {
        registeredAs("calling_action", moduleExName);

        assertNoHint(
          dispatched("search", "calling_action"),
          "FunctionClauseError",
        );
      });
    });

    it("doesn't dispatch to a target the registry does not hold", () => {
      try {
        ActionRunner.execute(actionFor(Type.bitstring("nonexistent")));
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

      ActionRunner.execute(actionFor(registered(cid1)));

      sinon.assert.calledOnceWithExactly(refreshStub, cid1);
      sinon.assert.callOrder(refreshStub, callNamedFunctionStub);
    });

    it("leaves the target's derived fields as the last render computed them when no rows changed", () => {
      setDataLayer();
      SyncStream.rowsChangedSinceRender = false;

      const refreshStub = sinon.stub(Renderer, "refreshDerived");

      ActionRunner.execute(actionFor(registered(cid1)));

      sinon.assert.notCalled(refreshStub);
    });

    // The registry keeps a component that left the page, and a delayed action can still reach it.
    // No render computes its derived fields after its state or the rows they read change.
    it("computes the target's derived fields again first when the last render didn't reach it", () => {
      const refreshStub = sinon.stub(Renderer, "refreshDerived");

      registered(cid1);
      ComponentRegistry.resetCurrentDerived();

      ActionRunner.execute(actionFor(cid1));

      sinon.assert.calledOnceWithExactly(refreshStub, cid1);
      sinon.assert.callOrder(refreshStub, callNamedFunctionStub);
    });

    it("computes the target's derived fields again first when the render after its last action didn't reach it", () => {
      const refreshStub = sinon.stub(Renderer, "refreshDerived");

      ActionRunner.execute(actionFor(registered(cid1)));
      ActionRunner.execute(actionFor(cid1));

      sinon.assert.calledOnceWithExactly(refreshStub, cid1);
      sinon.assert.callOrder(callNamedFunctionStub, refreshStub);
    });

    it("leaves the target's derived fields as the last render computed them when the render after its last action reached it", () => {
      renderStub.callsFake(() =>
        ComponentRegistry.putComponentDerived(cid1, Type.map()),
      );

      const refreshStub = sinon.stub(Renderer, "refreshDerived");

      ActionRunner.execute(actionFor(registered(cid1)));
      ActionRunner.execute(actionFor(cid1));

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

      const result = ActionRunner.execute(actionFor(cid1));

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

        ActionRunner.execute(actionFor(registered(cid1)));

        assert.strictEqual(globalThis.Hologram.timings.length, 1);

        const entry = globalThis.Hologram.timings[0];

        assert.strictEqual(entry.kind, "action");
        assert.strictEqual(entry.name, "test_action");
        assert.isAtLeast(entry.ms, 0);
        assert.isAtLeast(entry.at, entry.ms);
      });
    });

    describe("without a timings array", () => {
      it("records nothing", () => {
        ActionRunner.execute(actionFor(registered(cid1)));

        assert.isUndefined(globalThis.Hologram.timings);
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
        ActionRunner.execute(actionFor(registered(cid1)));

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

        ActionRunner.execute(actionFor(cid1));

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

        ActionRunner.execute(actionFor(cid1));

        sinon.assert.calledOnce(callNamedFunctionStub);
      });

      it("renders first only once", () => {
        ActionRunner.execute(actionFor(registered(cid1)));
        ActionRunner.execute(actionFor(cid1));

        // Once for the new user, and once for the result of each action.
        sinon.assert.calledThrice(renderStub);
      });

      it("runs the action when the render raises", () => {
        renderStub.onFirstCall().throws(new Error("boom"));

        ActionRunner.execute(actionFor(registered(cid1)));

        sinon.assert.calledOnce(refreshStub);
        sinon.assert.calledOnce(callNamedFunctionStub);
      });

      // Cleared only by a render that finishes.
      it("renders first again before the next action when the render raised", () => {
        renderStub.throws(new Error("boom"));

        registered(cid1);

        assert.throws(() => ActionRunner.execute(actionFor(cid1)), "boom");
        assert.isTrue(DataLayer.isRenderedForPreviousUser);

        renderStub.resetHistory();
        callNamedFunctionStub.resetHistory();

        assert.throws(() => ActionRunner.execute(actionFor(cid1)), "boom");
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
          await ActionRunner.execute(actionFor(cid1));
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

      ActionRunner.execute(actionFor(registered(cid1)));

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

      ActionRunner.execute(actionFor(cid1));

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

        ActionRunner.execute(actionFor(registered(cid1)));

        assert.equal(Batches.pending.length, 1);
        assert.equal(Batches.pending[0].seq, 1);
        assert.equal(Batches.pending[0].target, cid1);
      });

      it("gives a second action a batch and a number of its own", () => {
        writing("t1");
        ActionRunner.execute(actionFor(registered(cid1)));

        writing("t2");
        ActionRunner.execute(actionFor(cid1));

        assert.deepStrictEqual(
          Batches.pending.map((batch) => batch.seq),
          [1, 2],
        );
      });

      it("takes the writes of an action that a spawned process sets off", async () => {
        const write = {
          entity_id: "t1",
          entity_type: "MyApp.Task",
          op: "delete",
          stamp: 1,
        };

        const fun = clauseFunFixture(
          0,
          [
            {
              params: (_context) => [],
              guards: [],
              body: (_context) => {
                Batches.current().append(write);

                return Type.atom("ok");
              },
            },
          ],
          contextFixture(),
        );

        // The transaction goes through the check that refuses a spawned process.
        callNamedFunctionStub.callsFake((_module, _fun, _args, _context) => {
          Elixir_Hologram_DB["transaction/2"](fun, Type.list([]));

          return Type.componentStruct({state: Type.map()});
        });

        registered(cid1);
        runInProcess(() => ActionScheduler.enqueue(actionFor(cid1), 0));
        await waitForEventLoop();

        assert.equal(Batches.pending.length, 1);
        assert.equal(Batches.pending[0].target, cid1);
        assert.deepStrictEqual(Batches.pending[0].writes, [write]);
      });

      it("leaves nothing pending for an action that wrote nothing", () => {
        ActionRunner.execute(actionFor(registered(cid1)));

        assert.deepStrictEqual(Batches.pending, []);
        assert.isNull(Batches.current());
      });

      it("closes the batch before the render, so one frame shows both", () => {
        writing("t1");

        renderStub.callsFake(() => {
          assert.equal(Batches.pending.length, 1);

          return null;
        });

        ActionRunner.execute(actionFor(registered(cid1)));

        sinon.assert.calledOnce(renderStub);
      });

      // What binds the ORDER is the call sequence: the screen must not wait on the network.
      it("ships the batch after the render, not before it", () => {
        writing("t1");

        ActionRunner.execute(actionFor(registered(cid1)));

        sinon.assert.callOrder(renderStub, flushStub);
      });

      it("sends the action's writes when the render of its result raises", () => {
        writing("t1");
        renderStub.throws(new Error("boom"));

        assert.throw(
          () => ActionRunner.execute(actionFor(registered(cid1))),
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

        assert.throw(() => ActionRunner.execute(actionFor(cid1)), "boom");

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
          () => ActionRunner.execute(actionFor(registered(cid1))),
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

        ActionRunner.execute(actionFor(registered(cid1)));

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

        const promise = ActionRunner.execute(actionFor(registered(cid1)), 0);

        PageEpochs.domEpoch = 1;
        PageEpochs.registryEpoch = 1;

        try {
          settle(Type.componentStruct({state: Type.map()}));
          await promise;

          assert.equal(Batches.pending.length, 1);
          assert.isNull(Batches.current());
          sinon.assert.notCalled(renderStub);
        } finally {
          PageEpochs.domEpoch = 0;
          PageEpochs.registryEpoch = 0;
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

        const promise = ActionRunner.execute(actionFor(registered(cid1)), 0);

        PageEpochs.domEpoch = 1;
        PageEpochs.registryEpoch = 1;

        try {
          settle(Type.componentStruct({state: Type.map()}));
          await promise;

          sinon.assert.calledOnce(flushStub);
        } finally {
          PageEpochs.domEpoch = 0;
          PageEpochs.registryEpoch = 0;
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

        ActionRunner.execute(actionFor(registered(cid1)));

        await waitForEventLoop();

        assert.deepStrictEqual(Batches.pending, []);
        assert.isFalse(Overlay.names("MyApp.Task", "t1"));
      });

      // Each action runs in its component's process, which can pause anywhere, and the data layer has one
      // slot for the batch of the code that runs. The slot follows the process, so each action's writes
      // stay in its own batch whatever else runs while it waits. Issue #1862 lists the cases.
      describe("in its component's process", () => {
        let actionFuns, starts;

        const write = (id) =>
          Batches.current().append({
            entity_id: id,
            entity_type: "MyApp.Task",
            op: "delete",
            stamp: 1,
          });

        const pendingTask = () => {
          let fail, settle;

          const promise = new Promise((resolve, reject) => {
            settle = resolve;
            fail = reject;
          });

          return {fail, settle, task: ERTS.registerPromise(promise)};
        };

        // The block a pausable function goes on at to await the task.
        const awaiting = (task) => () => {
          Scheduler.state.x[0] = task;

          return Scheduler.awaitTask;
        };

        // The entry block of a port that waits until settle() is called, like one that reads a file.
        const pendingPort = () => {
          let settle;
          const promise = new Promise((resolve) => (settle = resolve));

          const block = Scheduler.portEntry(
            "my_module",
            "my_port",
            0,
            () => promise,
          );

          return {block, settle};
        };

        // A pausable function like the ones the compiler makes. The body is a generator, which yields
        // the block to run at each point where the function may pause, and gets the block's result or
        // its error back there.
        const pausable = (body) => {
          const entry = () => {
            const steps = body();

            const goOn = (stack, _label, thrown) => {
              // eslint-disable-next-line hologram/no-term-field-access -- not a term
              const {done, value} =
                thrown === undefined
                  ? steps.next(Scheduler.state.x[0])
                  : steps.throw(thrown);

              if (done) {
                Scheduler.state.x[0] = value;

                return stack.pop();
              }

              stack.push(goOn, 1);

              return value;
            };

            goOn.catches = true;

            return goOn;
          };

          const fun = () => Scheduler.callEntry(entry, []);
          fun.entry = entry;

          return fun;
        };

        const actionNamed = (name, target) =>
          Type.actionStruct({
            name: Type.atom(name),
            params: Type.map(),
            target: target,
          });

        const enqueue = (name, target) =>
          ActionScheduler.enqueue(actionNamed(name, target));

        const result = () => Type.componentStruct({state: Type.map()});

        const pending = () =>
          Batches.pending.map((batch) => [
            batch.target,
            batch.writes.map((write) => write.entity_id),
          ]);

        // Runs the function and returns the errors no promise handler took, once the event loop is idle.
        const rejectionsOf = async (fun) => {
          const rejections = [];
          const onRejection = (error) => rejections.push(error);
          process.on("unhandledRejection", onRejection);

          try {
            await fun();
            await waitForEventLoop();
          } finally {
            process.off("unhandledRejection", onRejection);
          }

          return rejections;
        };

        beforeEach(() => {
          globalThis.Elixir_Task = {...Elixir_Task};
          ComponentProcesses.reset();
          Scheduler.reset();
          ERTS.scheduler = Scheduler;

          ActionQueue.entries = [];
          registered(cid1);
          registered(cid2);

          actionFuns = {};
          starts = [];

          sinon
            .stub(Interpreter, "namedFunction")
            .callsFake((_module, _name, [name], _context) => {
              const text = Type.atomToString(name);
              starts.push(text);

              return actionFuns[text];
            });
        });

        afterEach(() => {
          ComponentProcesses.reset();
          Scheduler.reset();
          ERTS.scheduler = null;
          delete globalThis.Elixir_Task;
        });

        for (const [kind, build] of [
          ["a plain", (body) => body],
          [
            "a pausable",
            (body) =>
              // eslint-disable-next-line require-yield -- it never waits
              pausable(function* () {
                return body();
              }),
          ],
        ]) {
          describe(`${kind} action that doesn't wait`, () => {
            it("commits its result at once", () => {
              actionFuns.a = build(() => {
                write("a1");

                return result();
              });

              assert.isUndefined(ActionRunner.execute(actionNamed("a", cid1)));

              assert.deepStrictEqual(pending(), [[cid1, ["a1"]]]);
              assert.isNull(Batches.current());
              sinon.assert.calledOnce(renderStub);
            });

            it("raises its error at once, and none of its writes stay", () => {
              const boom = new Error("boom");

              actionFuns.a = build(() => {
                write("a1");

                throw boom;
              });

              assert.throws(
                () => ActionRunner.execute(actionNamed("a", cid1)),
                boom,
              );

              assert.deepStrictEqual(pending(), []);
              assert.isNull(Batches.current());
              assert.isFalse(Overlay.names("MyApp.Task", "a1"));
              sinon.assert.notCalled(renderStub);
            });

            it("works for the action's page and the user of now", () => {
              sinon.stub(PageUser, "actorKeyChanges").returns(5);
              let origin = null;

              actionFuns.a = build(() => {
                origin = Scheduler.current().origin;

                return result();
              });

              // An action the page's own scripts dispatched can have an older count.
              ActionRunner.execute(actionNamed("a", cid1), 7, 4);

              assert.deepStrictEqual(origin, {epoch: 7, actorKeyChanges: 5});
            });

            it("has the PID of the component's earlier action", () => {
              const pids = [];

              actionFuns.a = build(() => {
                pids.push(Scheduler.current().pid);

                return result();
              });

              ActionRunner.execute(actionNamed("a", cid1));
              ActionRunner.execute(actionNamed("a", cid1));

              assert.equal(pids.length, 2);
              assert.notDeepEqual(pids[0], ERTS.INIT_PID);
              assert.deepStrictEqual(pids[0], pids[1]);
              assert.isNotNull(Scheduler.lookup(pids[0]));
            });

            it("has another PID than another component's action", () => {
              const pids = [];

              actionFuns.a = build(() => {
                pids.push(Scheduler.current().pid);

                return result();
              });

              ActionRunner.execute(actionNamed("a", cid1));
              ActionRunner.execute(actionNamed("a", cid2));

              assert.equal(pids.length, 2);
              assert.notDeepEqual(pids[0], pids[1]);
            });

            it("can write with a DB verb", () => {
              const fun = syncFunFixture([], () => {
                write("a1");

                return Type.atom("ok");
              });

              // The transaction goes through the check that refuses a spawned process.
              actionFuns.a = build(() => {
                Elixir_Hologram_DB["transaction/2"](fun, Type.list([]));

                return result();
              });

              ActionRunner.execute(actionNamed("a", cid1));

              assert.deepStrictEqual(pending(), [[cid1, ["a1"]]]);
            });

            it("doesn't queue the walk again", () => {
              actionFuns.a = build(result);

              const queueing = sinon.spy(globalThis, "queueMicrotask");

              enqueue("a", cid1);

              assert.deepStrictEqual(starts, ["a"]);
              sinon.assert.notCalled(queueing);
            });
          });
        }

        it("gives each action of a component an origin and a batch of its own", async () => {
          const {settle, task} = pendingTask();
          sinon.stub(PageUser, "actorKeyChanges").returns(5);
          const origins = [];
          const processes = [];

          actionFuns.a = pausable(function* () {
            origins.push(Scheduler.current().origin);
            processes.push(Scheduler.current());
            write("a1");
            yield awaiting(task);
            write("a2");

            return result();
          });

          actionFuns.b = () => {
            origins.push(Scheduler.current().origin);
            processes.push(Scheduler.current());
            write("b1");

            return result();
          };

          const promise = ActionRunner.execute(actionNamed("a", cid1), 0);
          settle("done");
          await promise;

          // The page is restored under another epoch, and its components keep their processes.
          PendingActions.restore(1, PendingActions.list(0));

          try {
            ActionRunner.execute(actionNamed("b", cid1), 1);
          } finally {
            PendingActions.lists.delete(1);
          }

          assert.strictEqual(processes[1], processes[0]);

          // The first origin stays as it was, since a process the action spawned can hold it.
          assert.deepStrictEqual(origins, [
            {epoch: 0, actorKeyChanges: 5},
            {epoch: 1, actorKeyChanges: 5},
          ]);

          assert.deepStrictEqual(pending(), [
            [cid1, ["a1", "a2"]],
            [cid1, ["b1"]],
          ]);
        });

        it("runs the action after a crash in a new process, with the state from before the crash", () => {
          const processes = [];
          const states = [];
          const state = Type.map([[Type.atom("count"), Type.integer(1)]]);

          // The fixture's module declares no state.
          sinon.stub(Renderer, "validateDeclaredState");

          const noting = (body) => () => {
            processes.push(Scheduler.current());

            states.push(
              Type.mapGet(
                ComponentRegistry.getComponentStruct(cid1),
                Type.atom("state"),
              ),
            );

            return body();
          };

          actionFuns.a = noting(() => Type.componentStruct({state}));

          actionFuns.b = noting(() => {
            throw new Error("boom");
          });

          actionFuns.c = noting(result);

          ActionRunner.execute(actionNamed("a", cid1));

          assert.throws(
            () => ActionRunner.execute(actionNamed("b", cid1)),
            "boom",
          );

          ActionRunner.execute(actionNamed("c", cid1));

          assert.strictEqual(processes[1], processes[0]);
          assert.isNotNull(processes[0].exitReason);
          assert.notStrictEqual(processes[2], processes[0]);
          assert.isNull(processes[2].exitReason);
          assert.deepStrictEqual(states.slice(1), [state, state]);
        });

        it("leaves no batch behind when the component's module has no action/3", () => {
          Interpreter.namedFunction.callsFake((module, name, args) =>
            Interpreter.raiseUndefinedFunctionError(module, name, args),
          );

          assert.throws(
            () => ActionRunner.execute(actionNamed("a", cid1)),
            HologramBoxedError,
          );

          assert.isNull(Batches.current());
        });

        it("commits the result of an action that waits once it ends", async () => {
          const {settle, task} = pendingTask();

          actionFuns.a = pausable(function* () {
            write("a1");
            const value = yield awaiting(task);
            write(Bitstring.toText(value));

            return result();
          });

          const promise = ActionRunner.execute(actionNamed("a", cid1));

          assert.instanceOf(promise, Promise);
          assert.isNull(Batches.current());
          assert.deepStrictEqual(pending(), []);
          sinon.assert.notCalled(renderStub);

          settle("a2");
          await promise;

          assert.deepStrictEqual(pending(), [[cid1, ["a1", "a2"]]]);
          assert.isNull(Batches.current());
          sinon.assert.calledOnce(renderStub);
        });

        it("rejects with the error of an action that raises after it waited, and none of its writes stay", async () => {
          const {settle, task} = pendingTask();
          const boom = new Error("boom");

          actionFuns.a = pausable(function* () {
            write("a1");
            yield awaiting(task);
            write("a2");

            throw boom;
          });

          const promise = ActionRunner.execute(actionNamed("a", cid1));
          settle("done");

          const error = await promise.catch((error) => error);

          assert.strictEqual(error, boom);
          assert.deepStrictEqual(pending(), []);
          assert.isNull(Batches.current());
          assert.isFalse(Overlay.names("MyApp.Task", "a1"));
          sinon.assert.notCalled(renderStub);
        });

        // An action that ends without a component has nothing to commit.
        it("raises an exit of an action as its error, also a normal one", () => {
          actionFuns.a = () => {
            write("a1");

            throw new HologramBoxedError(
              Type.atom("normal"),
              Type.atom("exit"),
            );
          };

          assert.throws(
            () => ActionRunner.execute(actionNamed("a", cid1)),
            HologramBoxedError,
          );

          assert.deepStrictEqual(pending(), []);
          assert.isFalse(Overlay.names("MyApp.Task", "a1"));
        });

        it("rejects with an exit when a signal ends an action while it waits", async () => {
          const {settle, task} = pendingTask();
          let actionProcess;

          actionFuns.a = pausable(function* () {
            actionProcess = Scheduler.current();
            write("a1");
            yield awaiting(task);
            write("a2");

            return result();
          });

          const promise = ActionRunner.execute(actionNamed("a", cid1));

          Scheduler.exitSignal(
            ERTS.INIT_PID,
            actionProcess,
            Type.atom("kill"),
            "exit",
          );

          const error = await promise.catch((error) => error);

          assert.instanceOf(error, HologramBoxedError);
          assert.deepStrictEqual(error.kind, Type.atom("exit"));
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          assert.deepStrictEqual(error.value, Type.atom("killed"));

          settle("done");
          await waitForEventLoop();

          assert.deepStrictEqual(pending(), []);
          assert.isFalse(Overlay.names("MyApp.Task", "a1"));
        });

        it("runs an action that a running one dispatches after it, on the same walk", () => {
          const calls = [];

          actionFuns.a = () => {
            enqueue("b", cid2);
            write("a1");
            calls.push("a");

            return result();
          };

          actionFuns.b = () => {
            write("b1");
            calls.push("b");

            return result();
          };

          enqueue("a", cid1);

          assert.deepStrictEqual(calls, ["a", "b"]);

          assert.deepStrictEqual(pending(), [
            [cid1, ["a1"]],
            [cid2, ["b1"]],
          ]);
        });

        it("runs an action that a resumed one dispatches once that one stops running", async () => {
          const {settle, task} = pendingTask();
          const calls = [];

          actionFuns.a = pausable(function* () {
            write("a1");
            yield awaiting(task);
            enqueue("b", cid2);
            write("a2");
            calls.push("a");

            return result();
          });

          actionFuns.b = () => {
            write("b1");
            calls.push("b");

            return result();
          };

          enqueue("a", cid1);
          settle("done");
          await waitForEventLoop();

          assert.deepStrictEqual(calls, ["a", "b"]);

          assert.sameDeepMembers(pending(), [
            [cid1, ["a1", "a2"]],
            [cid2, ["b1"]],
          ]);
        });

        it("runs another component's action while one waits", async () => {
          const {settle, task} = pendingTask();

          actionFuns.a = pausable(function* () {
            write("a1");
            yield awaiting(task);
            write("a2");

            return result();
          });

          actionFuns.b = () => {
            write("b1");

            return result();
          };

          enqueue("a", cid1);
          enqueue("b", cid2);

          assert.deepStrictEqual(pending(), [[cid2, ["b1"]]]);

          settle("done");
          await waitForEventLoop();

          assert.deepStrictEqual(pending(), [
            [cid2, ["b1"]],
            [cid1, ["a1", "a2"]],
          ]);
        });

        it("keeps a component's next action back while one waits", async () => {
          const {settle, task} = pendingTask();

          actionFuns.a = pausable(function* () {
            yield awaiting(task);

            return result();
          });

          actionFuns.b = result;

          enqueue("a", cid1);
          enqueue("b", cid1);
          await waitForEventLoop();

          assert.deepStrictEqual(starts, ["a"]);

          settle("done");
          await waitForEventLoop();

          assert.deepStrictEqual(starts, ["a", "b"]);
        });

        // Case 1.
        it("keeps two actions waiting for one promise on their own batches", async () => {
          let settle;
          const promise = new Promise((resolve) => (settle = resolve));

          const waiting = (first, second) =>
            pausable(function* () {
              write(first);
              yield awaiting(ERTS.registerPromise(promise));
              write(second);

              return result();
            });

          actionFuns.a = waiting("a1", "a2");
          actionFuns.b = waiting("b1", "b2");

          enqueue("a", cid1);
          enqueue("b", cid2);

          settle("done");
          await waitForEventLoop();

          assert.deepStrictEqual(pending(), [
            [cid1, ["a1", "a2"]],
            [cid2, ["b1", "b2"]],
          ]);

          assert.isNull(Batches.current());
        });

        it("keeps two actions that wait in ports on their own batches", async () => {
          const waits = [pendingPort(), pendingPort()];

          const waiting = (block, first, second) =>
            pausable(function* () {
              write(first);
              yield block;
              write(second);

              return result();
            });

          actionFuns.a = waiting(waits[0].block, "a1", "a2");
          actionFuns.b = waiting(waits[1].block, "b1", "b2");

          enqueue("a", cid1);
          enqueue("b", cid2);

          assert.isNull(Batches.current());

          waits[1].settle(Type.atom("done"));
          await waitForEventLoop();

          assert.deepStrictEqual(pending(), [[cid2, ["b1", "b2"]]]);
          assert.isNull(Batches.current());

          waits[0].settle(Type.atom("done"));
          await waitForEventLoop();

          assert.deepStrictEqual(pending(), [
            [cid2, ["b1", "b2"]],
            [cid1, ["a1", "a2"]],
          ]);

          assert.isNull(Batches.current());
        });

        // Case 2.
        it("sends the writes of an action that returned and none of one that raised, when both waited", async () => {
          const taskA = pendingTask();
          const taskB = pendingTask();
          const boom = new Error("boom");

          actionFuns.a = pausable(function* () {
            yield awaiting(taskA.task);
            write("a1");

            return result();
          });

          actionFuns.b = pausable(function* () {
            yield awaiting(taskB.task);
            write("b1");

            throw boom;
          });

          const rejections = await rejectionsOf(() => {
            enqueue("a", cid1);
            enqueue("b", cid2);
            taskA.settle("done");
            taskB.settle("done");
          });

          assert.isNotEmpty(rejections);
          assert.isTrue(rejections.every((error) => error === boom));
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
          const taskB = pendingTask();

          actionFuns.a = pausable(function* () {
            write("a1");
            yield awaiting(taskA.task);
            write("a2");

            return result();
          });

          actionFuns.b = pausable(function* () {
            write("b1");
            yield awaiting(taskB.task);
            write("b2");

            return result();
          });

          try {
            LocalDatabase.actorKey = "user_1";
            enqueue("a", cid1);

            LocalDatabase.actorKey = "user_2";
            enqueue("b", cid2);

            taskA.settle("done");
            taskB.settle("done");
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

        describe("that computes for more than one slice", () => {
          // The block of a function that counts itself the given number of times, like compiled code.
          const counting = (count) => () => {
            let left = count;

            const loop = (stack) => {
              if (--Interpreter.reductions.n <= 0) {
                return Scheduler.preempt(loop);
              }

              return --left === 0 ? stack.pop() : loop;
            };

            return loop;
          };

          const computing = (first, second, count = 9_000) =>
            pausable(function* () {
              write(first);
              yield counting(count);
              write(second);

              return result();
            });

          afterEach(() => {
            // Before the limit is gone, since a process that never ends would hang the run without it.
            Scheduler.reset();
            Scheduler.runLimit = Infinity;
          });

          it("commits at once under one slice", () => {
            actionFuns.a = computing("a1", "a2", 3_000);

            assert.isUndefined(ActionRunner.execute(actionNamed("a", cid1)));
            assert.deepStrictEqual(pending(), [[cid1, ["a1", "a2"]]]);
          });

          it("gives a promise and commits once it ends", async () => {
            actionFuns.a = computing("a1", "a2");

            const promise = ActionRunner.execute(actionNamed("a", cid1));

            assert.instanceOf(promise, Promise);
            assert.isNull(Batches.current());
            assert.deepStrictEqual(pending(), []);

            await promise;

            assert.deepStrictEqual(pending(), [[cid1, ["a1", "a2"]]]);
            sinon.assert.calledOnce(renderStub);
          });

          it("raises its error as an unhandled rejection, and none of its writes stay", async () => {
            const boom = new Error("boom");

            actionFuns.a = pausable(function* () {
              write("a1");
              yield counting(9_000);

              throw boom;
            });

            const rejections = await rejectionsOf(() => enqueue("a", cid1));

            assert.isNotEmpty(rejections);
            assert.isTrue(rejections.every((error) => error === boom));
            assert.deepStrictEqual(pending(), []);
            assert.isFalse(Overlay.names("MyApp.Task", "a1"));
            sinon.assert.notCalled(renderStub);
          });

          it("lets a shorter action of another component end first, whose render shows its writes so far", async () => {
            const seen = [];

            // Each slice gets its own turn of the event loop, so an action ends before the next slice.
            Scheduler.runLimit = 0;

            renderStub.callsFake(() =>
              seen.push(
                ["a1", "a2", "b2"].filter((id) =>
                  Overlay.names("MyApp.Task", id),
                ),
              ),
            );

            actionFuns.a = computing("a1", "a2", 13_000);
            actionFuns.b = computing("b1", "b2", 5_000);

            enqueue("a", cid1);
            enqueue("b", cid2);

            while (seen.length < 2) {
              await waitForEventLoop();
            }

            assert.deepStrictEqual(pending(), [
              [cid2, ["b1", "b2"]],
              [cid1, ["a1", "a2"]],
            ]);

            assert.deepStrictEqual(seen, [
              ["a1", "b2"],
              ["a1", "a2", "b2"],
            ]);
          });

          for (const [description, isBusy] of [
            ["", false],
            [", also next to a process that computes", true],
          ]) {
            it(`runs the action it chains in the same task when the render is long${description}`, async () => {
              let now = 1_000;
              sinon.stub(performance, "now").callsFake(() => now);
              Scheduler.runLimit = 5;

              // Passes the limit of the turn.
              renderStub.callsFake(() => {
                now += 20;
              });

              if (isBusy) {
                const loop = () => {
                  now += 1;

                  return Scheduler.preempt(loop);
                };

                Scheduler.spawn(loop, []);
              }

              const chaining = (nextAction) =>
                pausable(function* () {
                  yield counting(5_000);

                  return Type.componentStruct({nextAction, state: Type.map()});
                });

              actionFuns.a = chaining(actionNamed("b", cid1));
              actionFuns.b = chaining(actionNamed("c", cid2));
              actionFuns.c = chaining(Type.nil());

              enqueue("a", cid1);

              // Runs the microtasks, also the ones they queue, but no task, so the browser can't paint.
              for (let i = 0; i < 200; ++i) {
                await null;
              }

              assert.deepStrictEqual(starts, ["a", "b", "c"]);
              sinon.assert.calledThrice(renderStub);
            });
          }

          it("keeps the component's next action back", async () => {
            actionFuns.a = computing("a1", "a2");
            actionFuns.b = result;

            enqueue("a", cid1);
            enqueue("b", cid1);
            assert.deepStrictEqual(starts, ["a"]);

            await waitForEventLoop();
            assert.deepStrictEqual(starts, ["a", "b"]);
          });

          it("raises at its next DB call when the logged-in user changed in between", async () => {
            const prevActorKeyChanges = LocalDatabase.actorKeyChanges;
            const fun = syncFunFixture([], () => Type.atom("ok"));

            actionFuns.a = pausable(function* () {
              yield counting(9_000);
              Elixir_Hologram_DB["transaction/2"](fun, Type.list([]));

              return result();
            });

            try {
              const promise = ActionRunner.execute(actionNamed("a", cid1));
              ++LocalDatabase.actorKeyChanges;

              const error = await promise.catch((error) => error);

              assert.include(
                error.message,
                "was called after the logged-in user changed while this action was suspended",
              );
            } finally {
              LocalDatabase.actorKeyChanges = prevActorKeyChanges;
            }
          });

          it("has its result dropped when its page has been left in between", async () => {
            sinon.stub(console, "warn");
            actionFuns.a = computing("a1", "a2");

            enqueue("a", cid1);
            PageEpochs.domEpoch = 1;
            PageEpochs.registryEpoch = 1;

            try {
              await waitForEventLoop();

              assert.deepStrictEqual(pending(), [[cid1, ["a1", "a2"]]]);
              sinon.assert.notCalled(renderStub);
            } finally {
              PageEpochs.domEpoch = 0;
              PageEpochs.registryEpoch = 0;
            }
          });

          it("has its result held for its page's restore when a snapshot holds the page it left", async () => {
            sinon.stub(BackForward, "restorableSnapshots").returns([{}]);
            actionFuns.a = computing("a1", "a2");

            enqueue("a", cid1);
            PageEpochs.domEpoch = 1;
            PageEpochs.registryEpoch = 1;

            try {
              await waitForEventLoop();

              assert.equal(AwaitingActions.list(0).length, 1);
              sinon.assert.notCalled(renderStub);
            } finally {
              PageEpochs.domEpoch = 0;
              PageEpochs.registryEpoch = 0;
            }

            ActionRunner.run();

            assert.deepStrictEqual(AwaitingActions.list(0), []);
            sinon.assert.calledOnce(renderStub);
          });

          it("runs the fun of a transaction in one piece", () => {
            const fun = syncFunFixture([], () => {
              write("a1");
              Scheduler.callEntry(counting(9_000), []);
              write("a2");

              return Type.atom("ok");
            });

            actionFuns.a = pausable(function* () {
              yield (stack) => {
                Elixir_Hologram_DB["transaction/2"](fun, Type.list([]));

                return stack.pop();
              };

              return result();
            });

            assert.isUndefined(ActionRunner.execute(actionNamed("a", cid1)));
            assert.deepStrictEqual(pending(), [[cid1, ["a1", "a2"]]]);
          });
        });

        // Case 4, and the callbacks JavaScript calls: neither can wait.
        describe("that calls a callback which awaits a task and can't wait", () => {
          let callback, callbackTask;

          beforeEach(() => {
            callbackTask = pendingTask();

            callback = syncFunFixture([], () =>
              Scheduler.callEntry(Scheduler.awaitTask, [callbackTask.task]),
            );
          });

          it("raises at the await, and none of its writes stay", async () => {
            actionFuns.a = () => {
              write("a1");
              Interpreter.callAnonymousFunctionSync(callback, []);

              return result();
            };

            assertBoxedError(
              () => enqueue("a", cid1),
              "Hologram.MisuseError",
              CANT_AWAIT_MESSAGE,
            );

            callbackTask.settle("done");
            await waitForEventLoop();

            assert.deepStrictEqual(pending(), []);
            assert.isNull(Batches.current());
          });

          it("goes on with its own batch after it rescued the error, and can await the task itself", async () => {
            actionFuns.a = pausable(function* () {
              write("a1");

              try {
                Interpreter.callAnonymousFunctionSync(callback, []);
              } catch {
                write("a2");
              }

              yield awaiting(callbackTask.task);
              write("a3");

              return result();
            });

            actionFuns.b = () => {
              write("b1");

              return result();
            };

            enqueue("a", cid1);
            enqueue("b", cid2);

            callbackTask.settle("done");
            await waitForEventLoop();

            assert.deepStrictEqual(pending(), [
              [cid2, ["b1"]],
              [cid1, ["a1", "a2", "a3"]],
            ]);
          });

          // The callback raises after the action has paused once, so nothing it does is taken as the
          // stop of the action that runs then.
          it("goes on with its own batch when the callback raises after the action has waited", async () => {
            const {settle, task} = pendingTask();

            actionFuns.a = pausable(function* () {
              yield awaiting(task);
              write("a1");

              try {
                Interpreter.callAnonymousFunctionSync(callback, []);
              } catch {
                write("a2");
              }

              return result();
            });

            enqueue("a", cid1);
            settle("done");
            await waitForEventLoop();

            assert.deepStrictEqual(pending(), [[cid1, ["a1", "a2"]]]);
            assert.isNull(Batches.current());
          });

          it("leaves an action the callback dispatched before the error to run and wait on its own", async () => {
            const {settle, task} = pendingTask();

            const dispatching = syncFunFixture([], () => {
              enqueue("b", cid2);

              return Scheduler.callEntry(Scheduler.awaitTask, [
                callbackTask.task,
              ]);
            });

            actionFuns.a = () => {
              write("a1");

              try {
                Interpreter.callAnonymousFunctionSync(dispatching, []);
              } catch {
                write("a2");
              }

              return result();
            };

            actionFuns.b = pausable(function* () {
              write("b1");
              yield awaiting(task);
              write("b2");

              return result();
            });

            enqueue("a", cid1);
            settle("done");
            await waitForEventLoop();

            assert.deepStrictEqual(pending(), [
              [cid1, ["a1", "a2"]],
              [cid2, ["b1", "b2"]],
            ]);
          });

          it("raises to JavaScript that calls the callback while an action waits, and the action goes on", async () => {
            const {settle, task} = pendingTask();

            actionFuns.a = pausable(function* () {
              write("a1");
              yield awaiting(task);
              write("a2");

              return result();
            });

            enqueue("a", cid1);

            assertBoxedError(
              () => Interpreter.callAnonymousFunctionSync(callback, []),
              "Hologram.MisuseError",
              CANT_AWAIT_MESSAGE,
            );

            settle("done");
            await waitForEventLoop();

            assert.deepStrictEqual(pending(), [[cid1, ["a1", "a2"]]]);
          });
        });

        // The result is dropped with the page, but the action's own batch is sealed, not the one of
        // the action that waits meanwhile.
        it("seals the batch of an action whose page has been left while it waited, while another one waits", async () => {
          const taskA = pendingTask();
          const taskB = pendingTask();

          const waiting = (first, second, task) =>
            pausable(function* () {
              write(first);
              yield awaiting(task);
              write(second);

              return result();
            });

          actionFuns.a = waiting("a1", "a2", taskA.task);
          actionFuns.b = waiting("b1", "b2", taskB.task);

          sinon.stub(console, "warn");

          enqueue("a", cid1);
          enqueue("b", cid2);

          PageEpochs.domEpoch = 1;
          PageEpochs.registryEpoch = 1;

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
            PageEpochs.domEpoch = 0;
            PageEpochs.registryEpoch = 0;
          }
        });

        // So that what the action writes while it handles the error goes into its own batch.
        it("resumes an action whose task failed on its own batch", async () => {
          const taskA = pendingTask();
          const taskB = pendingTask();

          actionFuns.a = pausable(function* () {
            write("a1");

            try {
              yield awaiting(taskA.task);
            } catch {
              write("a2");
            }

            return result();
          });

          actionFuns.b = pausable(function* () {
            write("b1");
            yield awaiting(taskB.task);
            write("b2");

            return result();
          });

          enqueue("a", cid1);
          enqueue("b", cid2);

          taskA.fail(
            new HologramBoxedError(Type.atom("boom"), Type.atom("throw")),
          );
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

        ActionRunner.execute(actionFor(registered(cid1)));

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

      assert.isUndefined(ActionRunner.execute(actionFor(cid1)));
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

      const result = ActionRunner.execute(actionFor(cid1));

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
        () => ActionRunner.execute(actionFor(cid1)),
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

    it("tells the next page's fetch when a later navigation takes over", () => {
      const fetchPageStub = sinon.stub(Client, "fetchPage");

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
        ActionRunner.execute(actionFor(cid1));

        const [, , {isTakenOver}] = fetchPageStub.firstCall.args;
        assert.isFalse(isTakenOver());

        Navigation.begin();
        assert.isTrue(isTakenOver());
      } finally {
        fetchPageStub.restore();
      }
    });

    it("waits for the store before leaving for a next page the server answers with no page", async () => {
      const fetchPageStub = sinon.stub(Client, "fetchPage");
      const navigating = sinon.stub(BrowserLocation, "assign");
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
        ActionRunner.execute(actionFor(cid1));

        const [_onSuccess, onNotPage] = fetchPageStub.firstCall.args;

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
      sinon.stub(ActionScheduler, "schedule");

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

      ActionRunner.execute(actionFor(cid1));

      assert.deepStrictEqual(
        ComponentRegistry.getComponentStruct(cid1),
        Type.componentStruct(),
      );

      sinon.assert.calledOnceWithExactly(
        fetchPageStub,
        sinon.match.func,
        sinon.match.func,
        {
          isTakenOver: sinon.match.func,
          pagePath: "/hologram-test-fixtures-module7",
        },
      );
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

      ActionRunner.execute(actionFor(cid1));
      ActionRunner.execute(actionFor(cid1));

      sinon.assert.calledOnceWithExactly(
        fetchPageStub,
        sinon.match.func,
        sinon.match.func,
        {
          isTakenOver: sinon.match.func,
          pagePath: "/hologram-test-fixtures-module7",
        },
      );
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
        () => ActionRunner.execute(actionFor(cid1)),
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
          .stub(ActionScheduler, "schedule")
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

        PageEpochs.domEpoch = 3;
        PageEpochs.registryEpoch = 3;

        try {
          ActionRunner.execute(actionFor(cid1), 1);

          sinon.assert.calledOnceWithExactly(
            scheduleActionStub,
            delayedNextActionStruct,
            1,
            0,
          );
        } finally {
          PageEpochs.domEpoch = 0;
          PageEpochs.registryEpoch = 0;
        }
      });

      // A delay is a request to wait, so the browser may paint before the action runs.
      it("a delayed next action goes on a timer with its parent's epoch", () => {
        callNamedFunctionStub
          .onFirstCall()
          .returns(resultWith(delayedNextActionStruct));

        ActionRunner.execute(actionFor(cid1), 7);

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

        const result = ActionRunner.execute(actionFor(cid1), 7);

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

        const result = ActionRunner.execute(actionFor(cid1), 0);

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

        ActionRunner.execute(actionFor(cid1), 7);

        assert.deepStrictEqual(ActionQueue.entries, [
          {
            action: nextActionStruct,
            epoch: 7,
            actorKeyChanges: 0,
            needsExactCount: false,
            pendingEntry: null,
          },
        ]);
      });

      // The parent's promise resolves when no walk is running, so the next action needs a walk of
      // its own, started before the browser can paint.
      it("a zero-delay next action of an asynchronous parent runs before any timer", async () => {
        callNamedFunctionStub
          .onFirstCall()
          .returns(Promise.resolve(resultWith(nextActionStruct)));

        await ActionRunner.execute(actionFor(cid1));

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

        ActionScheduler.enqueue(actionFor(cid1), 0);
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

        ActionRunner.execute(actionFor(cid1));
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

        ActionScheduler.enqueue(actionFor(cid1), 0);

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

        ActionRunner.execute(actionFor(cid1));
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

        ActionRunner.execute(actionFor(cid1), 7);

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

        const result = ActionRunner.execute(actionFor(cid1), 7);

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

        ActionRunner.execute(actionFor(cid1), 7);

        sinon.assert.calledOnceWithExactly(
          sendCommandStub,
          commandFor(cid1),
          7,
        );
      });
    });

    // The await of an asynchronous action can span a navigation. Its result belongs to the page it
    // ran on, so once that page has been left, and nothing can bring it back, the whole result is
    // dropped: the struct, the next command, the next action, the render and the next page. The
    // drop tests run the action with no snapshot of its page. Each runs the action on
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
        const promise = ActionRunner.execute(actionFor(cid1), 0);

        PageEpochs.domEpoch = domEpoch;
        PageEpochs.registryEpoch = registryEpoch;

        settle(fullResult);
        await promise;
      };

      // Runs the action on page 3 and settles it with the client still there.
      const settleOnScreen = async () => {
        PageEpochs.domEpoch = 3;
        PageEpochs.registryEpoch = 3;

        const promise = ActionRunner.execute(actionFor(cid1), 3);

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
        PageEpochs.domEpoch = 0;
        PageEpochs.registryEpoch = 0;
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
      // early return in execute(): the tests above cover what that return skips.
      //
      // The issue's own shape: the destination's markup is on screen and its bundle is still
      // loading when the await resolves, so only the displayed side has moved on.
      it("drops the result while a navigation away from its page, which no snapshot holds, is still in flight", async () => {
        await settleAfterNavigation({registryEpoch: 0});

        assert.deepStrictEqual(
          ComponentRegistry.getComponentStruct(cid1),
          originalStruct,
        );
      });

      // The mirror of the case above: a history restore moves the registry's side on while the
      // left page's markup is still on screen.
      it("drops the result while a history restore away from its page, which no snapshot holds, is still in flight", async () => {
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

      describe("of an action the queue ran", () => {
        // Page 0's snapshots in memory, none unless a test says so.
        let restorableStub;

        let rejections;

        // The rejection of an action goes on to the "unhandledrejection" listener, which would fail
        // the test here.
        const runAndLeave = () => {
          const executeStub = sinon
            .stub(ActionRunner, "execute")
            .callsFake((...args) => {
              const result = executeStub.wrappedMethod(...args);

              result.finally = (callback) =>
                Promise.prototype.finally
                  .call(result, callback)
                  .catch((error) => rejections.push(error));

              return result;
            });

          ActionScheduler.enqueue(actionFor(cid1), 0);
          executeStub.restore();

          showPage(1);
        };

        const showPage = (epoch) => {
          PageEpochs.domEpoch = epoch;
          PageEpochs.registryEpoch = epoch;
        };

        // What a restore of page 0 does with its lists.
        const restorePage = (epoch) => {
          showPage(epoch);
          AwaitingActions.restore(epoch, AwaitingActions.list(0));
          PendingActions.restore(epoch, PendingActions.list(0));
        };

        const settleWith = async (result) => {
          settle(result);
          await waitForEventLoop();
        };

        beforeEach(() => {
          rejections = [];

          restorableStub = sinon
            .stub(BackForward, "restorableSnapshots")
            .returns([]);
        });

        // The ones a test expects it takes out itself.
        afterEach(() => assert.deepStrictEqual(rejections, []));

        it("is dropped with a warning when no snapshot can bring its page back", async () => {
          runAndLeave();
          await settleWith(fullResult);

          sinon.assert.calledOnceWithExactly(
            warnStub,
            "Hologram: dropped the result of an action whose page has been left:",
            ":test_action",
          );

          assert.deepStrictEqual(AwaitingActions.list(0), []);
          sinon.assert.calledWithExactly(restorableStub, 0);

          restorePage(2);
          ActionRunner.run();

          assert.deepStrictEqual(
            ComponentRegistry.getComponentStruct(cid1),
            originalStruct,
          );
        });

        it("doesn't reach a page with the same component id", async () => {
          restorableStub.withArgs(0).returns([{}]);

          runAndLeave();
          await settleWith(fullResult);
          ActionRunner.run();

          assert.deepStrictEqual(
            ComponentRegistry.getComponentStruct(cid1),
            originalStruct,
          );

          assert.equal(AwaitingActions.list(0).length, 1);
          sinon.assert.notCalled(renderStub);
          sinon.assert.notCalled(sendCommandStub);
          sinon.assert.notCalled(warnStub);
        });

        it("lands once the spawned process that runs the queue stops", async () => {
          restorableStub.withArgs(0).returns([{}]);

          runAndLeave();
          await settleWith(Type.componentStruct({state: writtenState}));
          restorePage(2);

          runInProcess(() => {
            ActionRunner.run();

            assert.deepStrictEqual(
              ComponentRegistry.getComponentStruct(cid1),
              originalStruct,
            );
          });

          await waitForEventLoop();

          assert.deepStrictEqual(
            ComponentRegistry.getComponentStruct(cid1),
            Type.componentStruct({state: writtenState}),
          );
        });

        it("has its writes sealed and sent when it settles, and not again when it lands", async () => {
          setDataLayer();
          restorableStub.withArgs(0).returns([{}]);
          const closeSpy = sinon.spy(DataLayer, "closeBatch");

          runAndLeave();
          await settleWith(Type.componentStruct({state: writtenState}));

          sinon.assert.calledOnce(closeSpy);
          sinon.assert.calledOnce(flushStub);
          assert.isNull(Batches.current());

          restorePage(2);
          ActionRunner.run();

          assert.deepStrictEqual(
            ComponentRegistry.getComponentStruct(cid1),
            Type.componentStruct({state: writtenState}),
          );

          sinon.assert.calledOnce(closeSpy);
        });

        it("raises when it settles with undeclared state, and releases the component", async () => {
          setDataLayer();
          restorableStub.withArgs(0).returns([{}]);
          const closeSpy = sinon.spy(DataLayer, "closeBatch");
          const discardSpy = sinon.spy(DataLayer, "discardBatch");

          runAndLeave();

          await settleWith(
            Type.componentStruct({
              state: Type.map([[Type.atom("undeclared"), Type.integer(1)]]),
            }),
          );

          const [error, ...others] = rejections.splice(0);

          assert.include(error.message, "undeclared");
          assert.deepStrictEqual(others, []);
          sinon.assert.calledOnce(discardSpy);
          sinon.assert.notCalled(closeSpy);
          assert.deepStrictEqual(AwaitingActions.list(0), []);

          restorePage(2);
          ActionRunner.run();

          assert.deepStrictEqual(
            ComponentRegistry.getComponentStruct(cid1),
            originalStruct,
          );
        });

        it("lands after the ones that settled before it, whichever action started first", async () => {
          const cid3 = Type.bitstring("my_component_3");
          const settles = new Map();
          const ran = [];

          const resultPutting = (name) =>
            Type.componentStruct({
              nextAction: Type.actionStruct({
                name: Type.atom(name),
                params: Type.map(),
                target: cid3,
              }),
              state: writtenState,
            });

          registered(cid2);
          registered(cid3);
          restorableStub.withArgs(0).returns([{}]);

          // The first two actions wait, so that both can be on their way at once.
          callNamedFunctionStub.callsFake((module, fun, args, context) => {
            if (Type.atomToString(fun) !== "action") {
              return callNamedFunctionStub.wrappedMethod(
                module,
                fun,
                args,
                context,
              );
            }

            const name = Type.atomToString(Type.listHead(args));

            if (name.startsWith("awaiting")) {
              return new Promise((resolve) => settles.set(name, resolve));
            }

            ran.push(name);

            return Type.componentStruct({state: Type.map()});
          });

          for (const [name, target] of [
            ["awaiting_1", cid1],
            ["awaiting_2", cid2],
          ]) {
            ActionScheduler.enqueue(
              Type.actionStruct({
                name: Type.atom(name),
                params: Type.map(),
                target: target,
              }),
              0,
            );

            await waitForEventLoop();
          }

          showPage(1);

          settles.get("awaiting_2")(resultPutting("put_by_2"));
          await waitForEventLoop();
          settles.get("awaiting_1")(resultPutting("put_by_1"));
          await waitForEventLoop();

          assert.equal(AwaitingActions.list(0).length, 2);

          restorePage(2);
          ActionRunner.run();
          await waitForEventLoop();

          assert.deepStrictEqual(ran, ["put_by_2", "put_by_1"]);
        });

        it("doesn't stop what waits behind it when applying it raises", async () => {
          restorableStub.withArgs(0).returns([{}]);
          renderStub.onFirstCall().throws(new Error("render failed"));

          runAndLeave();
          await settleWith(Type.componentStruct({state: writtenState}));
          restorePage(2);

          callNamedFunctionStub.resetHistory();
          ActionQueue.enqueue(actionFor(cid1), 2, 0);

          assert.throws(() => ActionRunner.run(), "render failed");
          assert.isTrue(
            callNamedFunctionStub
              .getCalls()
              .some((call) => Type.atomToString(call.args[1]) === "action"),
          );
          await settleWith(Type.componentStruct({state: writtenState}));
        });
      });
    });
  });

  describe("run()", () => {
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
        .stub(ActionRunner, "execute")
        .callsFake(() => undefined);

      warnStub = sinon.stub(console, "warn");
    });

    afterEach(async () => {
      pendingSettles.forEach((settle) => settle());
      await clock.tickAsync(0);

      ActionQueue.entries = [];
      PageEpochs.domEpoch = 0;
      PageEpochs.registryEpoch = 0;
      PageMount.isMounting = false;
      PageRender.isRendering = false;
      clock.restore();
      sinon.restore();
    });

    // An action's own code can enqueue the next one before it returns, e.g. by firing an event on
    // the DOM. The walk already on the stack takes it once its parent is done, rather than a nested
    // walk running it in the middle of the parent.
    it("runs an action enqueued by a running action after it", () => {
      const calls = [];

      executeActionStub.callsFake((action) => {
        if (action === action1) {
          ActionScheduler.enqueue(action2, 0);
          calls.push("action_1 done");
        } else {
          calls.push("action_2");
        }
      });

      ActionScheduler.enqueue(action1, 0);

      assert.deepStrictEqual(calls, ["action_1 done", "action_2"]);
    });

    it("runs an action that a spawned process sets off once the process stops, as the root process", async () => {
      const calls = [];

      executeActionStub.callsFake(() => {
        calls.push("action");
        assert.deepStrictEqual(Scheduler.current().pid, ERTS.INIT_PID);
      });

      runInProcess(() => {
        ActionScheduler.enqueue(action1, 0);
        calls.push("process done");
      });

      assert.deepStrictEqual(calls, ["process done"]);

      await clock.tickAsync(0);

      assert.deepStrictEqual(calls, ["process done", "action"]);
      sinon.assert.calledOnceWithExactly(executeActionStub, action1, 0, 0);
    });

    it("queues the walk once while the scheduler is busy, and not while the page is mounting", async () => {
      const previousScheduler = ERTS.scheduler;
      const isBusy = sinon.stub().returns(true);
      ERTS.scheduler = {isBusy};

      try {
        PageMount.isMounting = true;
        const runSpy = sinon.spy(ActionRunner, "run");

        ActionScheduler.enqueue(action1, 0);
        sinon.assert.calledOnce(runSpy);

        isBusy.returns(false);
        await clock.tickAsync(0);

        // The mount runs the queue once it's done, so the walk that found it doesn't.
        sinon.assert.calledTwice(runSpy);
        sinon.assert.notCalled(executeActionStub);

        PageMount.isMounting = false;
        ActionRunner.run();

        sinon.assert.calledOnceWithExactly(executeActionStub, action1, 0, 0);
      } finally {
        ERTS.scheduler = previousScheduler;
      }
    });

    // The reason the queue exists: the component's next action reads its state, so it must not
    // start before the running one has written it.
    it("waits for a component's asynchronous action before running its next one", async () => {
      executeActionStub.onFirstCall().returns(pendingPromise());

      ActionScheduler.enqueue(action1, 0);
      ActionScheduler.enqueue(action2, 0);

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

      ActionScheduler.enqueue(action1, 0);
      ActionScheduler.enqueue(otherComponentAction, 0);

      sinon.assert.calledTwice(executeActionStub);

      assert.deepStrictEqual(executeActionStub.secondCall.args, [
        otherComponentAction,
        0,
        0,
      ]);
    });

    it("keeps a component's later actions behind its awaiting one", () => {
      executeActionStub.onFirstCall().returns(pendingPromise());

      ActionScheduler.enqueue(action1, 0);
      ActionScheduler.enqueue(action2, 0);
      ActionScheduler.enqueue(otherComponentAction, 0);

      sinon.assert.calledTwice(executeActionStub);

      assert.deepStrictEqual(executeActionStub.secondCall.args, [
        otherComponentAction,
        0,
        0,
      ]);

      assert.deepStrictEqual(ActionQueue.entries, [
        {
          action: action2,
          epoch: 0,
          actorKeyChanges: 0,
          needsExactCount: false,
          pendingEntry: PendingActions.list(0)[0],
        },
      ]);
    });

    it("runs an action that waited for its component once when the page stays", async () => {
      executeActionStub.onFirstCall().returns(pendingPromise());

      ActionScheduler.enqueue(action1, 0);
      ActionScheduler.enqueue(action2, 0);

      // Passed over once more, which adds no second entry.
      ActionRunner.run();

      assert.deepStrictEqual(PendingActions.list(0), [
        {
          action: action2,
          actorKeyChanges: 0,
          dueAt: 0,
          needsExactCount: false,
          origin: null,
        },
      ]);

      pendingSettles[0]();
      await clock.tickAsync(0);
      ActionRunner.run();

      assert.deepStrictEqual(
        executeActionStub.getCalls().map((call) => call.args[0]),
        [action1, action2],
      );

      assert.deepStrictEqual(PendingActions.list(0), []);
      assert.deepStrictEqual(ActionQueue.entries, []);
      sinon.assert.notCalled(warnStub);
    });

    describe("with actions from processes", () => {
      const origin = {epoch: 0, actorKeyChanges: 0};

      // Puts an action on the queue as its timer does.
      const queueFromProcess = (action, actionOrigin = origin) => {
        const entry = PendingActions.add(
          0,
          action,
          actionOrigin.actorKeyChanges,
          0,
          true,
          null,
          actionOrigin,
        );

        ActionQueue.enqueue(
          action,
          0,
          actionOrigin.actorKeyChanges,
          true,
          entry,
        );
      };

      const ranActions = () =>
        executeActionStub.getCalls().map((call) => call.args[0]);

      // The clock holds back what queueMicrotask() was given, but not the promises' own jobs.
      const runMicrotasks = async () => {
        for (let i = 0; i < 10; i++) {
          await Promise.resolve();
          clock.runMicrotasks();
        }
      };

      it("runs no second one in the microtasks of the first one", async () => {
        const nextAction = actionNamed("next_action");

        // As the runner does for a next action with no delay.
        executeActionStub.callsFake((action) => {
          if (action !== nextAction) {
            ActionQueue.enqueue(nextAction, 0, 0);
            queueMicrotask(() => ActionRunner.run());
          }
        });

        queueFromProcess(action1);
        queueFromProcess(action2);
        ActionRunner.runForProcess();

        await runMicrotasks();

        assert.deepStrictEqual(ranActions(), [action1, nextAction]);
        assert.equal(clock.countTimers(), 1);

        clock.next();

        assert.deepStrictEqual(ranActions(), [
          action1,
          nextAction,
          action2,
          nextAction,
        ]);
      });

      it("runs no second one when the first one, asynchronous, settles in a microtask", async () => {
        executeActionStub.callsFake(() => Promise.resolve());
        queueFromProcess(action1);
        queueFromProcess(action2);
        ActionRunner.runForProcess();

        await runMicrotasks();

        assert.deepStrictEqual(ranActions(), [action1]);
        assert.equal(clock.countTimers(), 1);

        await clock.nextAsync();
        assert.deepStrictEqual(ranActions(), [action1, action2]);
      });

      it("runs one in a walk, and each of the others in a timer of its own", () => {
        queueFromProcess(action1);
        queueFromProcess(otherComponentAction);
        queueFromProcess(action3);

        ActionRunner.runForProcess();
        assert.deepStrictEqual(ranActions(), [action1]);
        assert.equal(clock.countTimers(), 1);

        clock.next();
        assert.deepStrictEqual(ranActions(), [action1, otherComponentAction]);
        assert.equal(clock.countTimers(), 1);

        clock.next();
        assert.deepStrictEqual(ranActions(), [
          action1,
          otherComponentAction,
          action3,
        ]);

        assert.equal(clock.countTimers(), 0);
        assert.deepStrictEqual(ActionQueue.entries, []);
        assert.deepStrictEqual(PendingActions.list(0), []);
      });

      it("runs a component's other actions before the ones left for later", () => {
        queueFromProcess(action1);
        queueFromProcess(action2);
        ActionQueue.enqueue(action3, 0, 0);

        ActionRunner.runForProcess();
        assert.deepStrictEqual(ranActions(), [action1, action3]);

        clock.next();
        assert.deepStrictEqual(ranActions(), [action1, action3, action2]);
      });

      it("runs one at a time after an action their component awaited", async () => {
        executeActionStub.onFirstCall().returns(pendingPromise());
        ActionScheduler.enqueue(action1, 0);

        queueFromProcess(action2);
        queueFromProcess(action3);
        ActionRunner.runForProcess();
        assert.deepStrictEqual(ranActions(), [action1]);

        pendingSettles[0]();

        await runMicrotasks();

        assert.deepStrictEqual(ranActions(), [action1, action2]);

        clock.next();
        assert.deepStrictEqual(ranActions(), [action1, action2, action3]);
      });

      it("warns once for each origin when the logged-in user changed", () => {
        const otherOrigin = {epoch: 0, actorKeyChanges: 0};
        sinon.stub(PageUser, "actorKeyChanges").returns(1);
        queueFromProcess(action1);
        queueFromProcess(action2);
        queueFromProcess(action3, otherOrigin);

        ActionRunner.run();

        sinon.assert.notCalled(executeActionStub);
        assert.deepStrictEqual(PendingActions.list(0), []);

        const message =
          "Hologram: dropped an action from a process started before the logged-in user changed, and won't report its later ones:";

        assert.deepStrictEqual(
          warnStub.getCalls().map((call) => call.args),
          [
            [message, ":action_1"],
            [message, ":action_3"],
          ],
        );
      });
    });

    it("drops an action that waited for its component with a warning when its page has been left and no snapshot holds the list", () => {
      executeActionStub.onFirstCall().returns(pendingPromise());

      ActionScheduler.enqueue(action1, 0);
      ActionScheduler.enqueue(action2, 0);
      PageEpochs.domEpoch = 1;
      PageEpochs.registryEpoch = 1;

      ActionRunner.run();

      sinon.assert.calledOnce(executeActionStub);

      sinon.assert.calledOnceWithExactly(
        warnStub,
        "Hologram: dropped an action dispatched on a page that has been left:",
        ":action_2",
      );

      assert.deepStrictEqual(ActionQueue.entries, []);
      assert.deepStrictEqual(PendingActions.list(0), []);
    });

    // A later entry never overtakes an earlier one for the same component, whatever held the
    // earlier one back.
    it("keeps a component's later actions behind one that was passed over", async () => {
      executeActionStub.onFirstCall().returns(pendingPromise());

      ActionScheduler.enqueue(action1, 0);

      PageRender.isRendering = true;
      ActionScheduler.enqueue(action2, 0);
      ActionScheduler.enqueue(action3, 0);
      PageRender.isRendering = false;

      pendingSettles[0]();
      await clock.tickAsync(0);

      assert.deepStrictEqual(
        executeActionStub.getCalls().map((call) => call.args[0]),
        [action1, action2, action3],
      );
    });

    it("takes a scheduled action off its page's list before running it", () => {
      let list;

      executeActionStub.callsFake(() => {
        list = [...PendingActions.list(0)];
      });

      ActionScheduler.schedule(action1, 0);
      assert.equal(PendingActions.list(0).length, 1);

      clock.tick(0);

      assert.deepStrictEqual(list, []);
    });

    it("takes a scheduled action off its page's list when it drops it for a change of user", () => {
      ActionScheduler.schedule(action1, 0, 1);
      clock.tick(0);

      sinon.assert.notCalled(executeActionStub);
      sinon.assert.calledOnce(warnStub);
      assert.deepStrictEqual(PendingActions.list(0), []);
    });

    it("passes over a scheduled action that has run already", () => {
      const entry = PendingActions.add(0, action1, 0, 0, false);

      ActionQueue.enqueue(action1, 0, 0, false, entry);
      ActionQueue.enqueue(action1, 0, 0, false, entry);

      ActionRunner.run();

      sinon.assert.calledOnce(executeActionStub);
      sinon.assert.notCalled(warnStub);
      assert.deepStrictEqual(ActionQueue.entries, []);
    });

    it("keeps a scheduled action on its page's list when the page has been left and a snapshot holds the list", () => {
      const entry = PendingActions.add(0, action1, 0, 0, false);

      const holdingStub = sinon
        .stub(PageSnapshots, "holding")
        .withArgs(PendingActions.list(0))
        .returns([{pendingActions: PendingActions.list(0)}]);

      ActionQueue.enqueue(action1, 0, 0, false, entry);
      PageEpochs.domEpoch = 1;
      PageEpochs.registryEpoch = 1;

      try {
        ActionRunner.run();
      } finally {
        PageSnapshots.holding.restore();
      }

      sinon.assert.calledOnce(holdingStub);

      sinon.assert.notCalled(executeActionStub);
      sinon.assert.notCalled(warnStub);
      assert.deepStrictEqual(ActionQueue.entries, []);
      assert.isTrue(PendingActions.has(0, entry));
    });

    // The page was left before it finished loading, so nothing saved it.
    it("drops a scheduled action with a warning when its page has been left and no snapshot holds the list", () => {
      const entry = PendingActions.add(0, action1, 0, 0, false);

      ActionQueue.enqueue(action1, 0, 0, false, entry);
      PageEpochs.domEpoch = 1;
      PageEpochs.registryEpoch = 1;

      ActionRunner.run();

      sinon.assert.notCalled(executeActionStub);
      sinon.assert.calledOnce(warnStub);

      assert.equal(
        warnStub.firstCall.args[0],
        "Hologram: dropped an action dispatched on a page that has been left:",
      );

      assert.deepStrictEqual(ActionQueue.entries, []);
      assert.isFalse(PendingActions.has(0, entry));
    });

    it("keeps an asynchronous action on its page's awaiting list until it settles", async () => {
      executeActionStub.onFirstCall().returns(pendingPromise());

      ActionScheduler.enqueue(action1, 0);

      assert.deepStrictEqual(AwaitingActions.list(0), [
        {actorKeyChanges: 0, target: "my_component_1"},
      ]);

      pendingSettles[0]();
      await clock.tickAsync(0);

      assert.deepStrictEqual(AwaitingActions.list(0), []);
    });

    // The destination can hold the same cid, and its component waits only for its own action.
    describe("an action awaiting on a page that has been left", () => {
      const leavePage = () => {
        PageEpochs.domEpoch = 1;
        PageEpochs.registryEpoch = 1;
      };

      // The rejection an action raises goes on to the "unhandledrejection" listener, which would
      // fail the test here.
      const rejectablePromise = () => {
        let reject;

        const promise = new Promise((_resolve, rejectPromise) => {
          reject = rejectPromise;
        });

        promise.finally = (callback) =>
          Promise.prototype.finally.call(promise, callback).catch(() => {});

        return {promise, reject};
      };

      it("doesn't block the destination's action on the same cid", () => {
        executeActionStub.onFirstCall().returns(pendingPromise());

        ActionScheduler.enqueue(action1, 0);
        leavePage();
        ActionScheduler.enqueue(action2, 1);

        sinon.assert.calledTwice(executeActionStub);
        assert.deepStrictEqual(executeActionStub.secondCall.args, [
          action2,
          1,
          0,
        ]);
      });

      it("leaves its page's awaiting list when it settles", async () => {
        executeActionStub.onFirstCall().returns(pendingPromise());

        ActionScheduler.enqueue(action1, 0);
        leavePage();

        assert.equal(AwaitingActions.list(0).length, 1);

        pendingSettles[0]();
        await clock.tickAsync(0);

        assert.deepStrictEqual(AwaitingActions.list(0), []);
      });

      for (const outcome of ["resolves", "rejects"]) {
        it(`doesn't release the destination's component when it ${outcome}`, async () => {
          const {promise, reject} = rejectablePromise();

          executeActionStub
            .onFirstCall()
            .returns(outcome === "resolves" ? pendingPromise() : promise);

          ActionScheduler.enqueue(action1, 0);
          leavePage();

          executeActionStub.onSecondCall().returns(pendingPromise());

          ActionScheduler.enqueue(action2, 1);
          ActionScheduler.enqueue(action3, 1);

          if (outcome === "resolves") {
            pendingSettles[0]();
          } else {
            reject(new Error("action failed"));
          }

          await clock.tickAsync(0);

          sinon.assert.calledTwice(executeActionStub);

          pendingSettles.at(-1)();
          await clock.tickAsync(0);

          assert.deepStrictEqual(
            executeActionStub.getCalls().map((call) => call.args[0]),
            [action1, action2, action3],
          );
        });
      }
    });

    // The two sides disagree, so the client is mid-transition: the page the action belongs to is
    // the one being moved to, and it cannot answer until it mounts.
    it("holds the queue while the client is mid-transition", () => {
      PageEpochs.domEpoch = 1;

      ActionScheduler.enqueue(action1, 1);

      sinon.assert.notCalled(executeActionStub);
      sinon.assert.notCalled(warnStub);
      assert.equal(ActionQueue.entries.length, 1);
    });

    it("holds the queue while the page is mounting", () => {
      PageMount.isMounting = true;

      ActionScheduler.enqueue(action1, 0);

      sinon.assert.notCalled(executeActionStub);
      assert.equal(ActionQueue.entries.length, 1);
    });

    it("holds the queue while a render is on the stack", () => {
      PageRender.isRendering = true;

      ActionScheduler.enqueue(action1, 0);

      sinon.assert.notCalled(executeActionStub);
      assert.equal(ActionQueue.entries.length, 1);
    });

    // The shape a history restoration leaves behind: the registry has moved on while the page the
    // action came from is still on screen, so the page it was aimed at is already gone.
    it("drops an action whose page has been left, with a warning", () => {
      PageEpochs.registryEpoch = 1;

      ActionScheduler.enqueue(action1, 0);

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

      PageRender.isRendering = true;
      ActionScheduler.enqueue(action1, 0);
      ActionScheduler.enqueue(action2, 0);
      PageRender.isRendering = false;

      assert.throws(
        () => ActionScheduler.enqueue(action3, 0),
        Error,
        "action failed",
      );

      assert.deepStrictEqual(executed, [action1, action2, action3]);
    });

    describe("the command and page an init put", () => {
      let goToStub, sendCommandStub;

      const command = Type.commandStruct({name: Type.atom("my_command")});
      const page = Type.alias("MyPage");

      const commandTo = (target) =>
        Type.commandStruct({name: Type.atom("my_command"), target: target});

      const enqueueInitResult = (nextCommand, nextPage) =>
        ActionQueue.enqueueInitResult(cid1, nextCommand, nextPage, 0, 0);

      beforeEach(() => {
        goToStub = sinon.stub(Navigation, "goTo").resolves();
        sendCommandStub = sinon.stub(Client, "sendCommand").resolves();
      });

      afterEach(() => {
        ComponentRegistry.clear();
        Hologram.dataLayer = null;
      });

      it("sends the command to the component", () => {
        enqueueInitResult(command, Type.nil());

        ActionRunner.run();

        sinon.assert.calledOnceWithExactly(sendCommandStub, commandTo(cid1), 0);
        sinon.assert.notCalled(goToStub);
        sinon.assert.notCalled(executeActionStub);
        assert.deepStrictEqual(ActionQueue.entries, []);
      });

      it("sends the command to its own target", () => {
        enqueueInitResult(commandTo(cid2), Type.nil());

        ActionRunner.run();

        sinon.assert.calledOnceWithExactly(sendCommandStub, commandTo(cid2), 0);
      });

      it("opens the page", () => {
        enqueueInitResult(Type.nil(), page);

        ActionRunner.run();

        sinon.assert.calledOnceWithExactly(goToStub, page);
        sinon.assert.notCalled(sendCommandStub);
        assert.deepStrictEqual(ActionQueue.entries, []);
      });

      it("sends the command, then opens the page, then runs what is queued behind them", () => {
        enqueueInitResult(command, page);
        ActionScheduler.enqueue(action1, 0);

        sinon.assert.callOrder(sendCommandStub, goToStub, executeActionStub);
      });

      it("runs what is queued behind them when sending the command raises, and raises the error", () => {
        sendCommandStub.throws(new Error("send failed"));

        enqueueInitResult(command, Type.nil());

        assert.throws(
          () => ActionScheduler.enqueue(action1, 0),
          Error,
          "send failed",
        );

        sinon.assert.calledOnceWithExactly(executeActionStub, action1, 0, 0);
      });

      it("opens the page and runs what is queued behind them when the command is rejected", async () => {
        const rejection = Promise.reject(new Error("send failed"));
        // Nobody handles it in the app, where it's reported as unhandled.
        rejection.catch(() => null);
        sendCommandStub.returns(rejection);

        enqueueInitResult(command, page);
        ActionScheduler.enqueue(action1, 0);
        await clock.tickAsync(0);

        sinon.assert.calledOnceWithExactly(goToStub, page);
        sinon.assert.calledOnceWithExactly(executeActionStub, action1, 0, 0);
      });

      it("wait while the page is mounting", () => {
        enqueueInitResult(command, page);

        PageMount.isMounting = true;
        ActionRunner.run();

        sinon.assert.notCalled(sendCommandStub);
        sinon.assert.notCalled(goToStub);

        PageMount.isMounting = false;
        ActionRunner.run();

        sinon.assert.calledOnce(sendCommandStub);
        sinon.assert.calledOnce(goToStub);
      });

      it("wait while a render is on the stack", () => {
        enqueueInitResult(command, page);

        PageRender.isRendering = true;
        ActionRunner.run();

        sinon.assert.notCalled(sendCommandStub);
        sinon.assert.notCalled(goToStub);

        PageRender.isRendering = false;
        ActionRunner.run();

        sinon.assert.calledOnce(sendCommandStub);
        sinon.assert.calledOnce(goToStub);
      });

      // As when the render of an action's result shows the component for the first time.
      it("wait while the scheduler is busy", async () => {
        const originalScheduler = ERTS.scheduler;
        const isBusy = sinon.stub().returns(true);

        enqueueInitResult(command, page);
        ERTS.scheduler = {isBusy};

        try {
          ActionRunner.run();

          sinon.assert.notCalled(sendCommandStub);
          sinon.assert.notCalled(goToStub);

          isBusy.returns(false);
          await clock.tickAsync(0);

          sinon.assert.calledOnce(sendCommandStub);
          sinon.assert.calledOnce(goToStub);
        } finally {
          ERTS.scheduler = originalScheduler;
        }
      });

      it("don't wait for the component's awaiting action", () => {
        executeActionStub.onFirstCall().returns(pendingPromise());
        ActionScheduler.enqueue(action1, 0);

        enqueueInitResult(command, page);
        ActionRunner.run();

        sinon.assert.calledOnce(sendCommandStub);
        sinon.assert.calledOnce(goToStub);
      });

      it("are dropped with a warning when the page has been left", () => {
        enqueueInitResult(command, page);

        PageEpochs.registryEpoch = 1;
        ActionRunner.run();

        sinon.assert.notCalled(sendCommandStub);
        sinon.assert.notCalled(goToStub);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped the command or page put in the init of a component on a page that has been left:",
          '"my_component_1"',
        );

        assert.deepStrictEqual(ActionQueue.entries, []);
      });

      it("are dropped with a warning when the logged-in user changed", () => {
        enqueueInitResult(command, page);

        Hologram.dataLayer = {actorKeyChanges: () => 1};
        ActionRunner.run();

        sinon.assert.notCalled(sendCommandStub);
        sinon.assert.notCalled(goToStub);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped the command or page put in the init of a component that was waiting when the logged-in user changed:",
          '"my_component_1"',
        );

        assert.deepStrictEqual(ActionQueue.entries, []);
      });

      // An action returns the struct it was given, with whatever init left in it.
      it("aren't repeated by a later action of the component", () => {
        ComponentRegistry.putEntry(
          cid1,
          Type.map([
            [Type.atom("module"), module7],
            [
              Type.atom("struct"),
              Type.componentStruct({nextCommand: command, nextPage: page}),
            ],
          ]),
        );

        sinon.stub(PageRender, "render");
        sinon.stub(Renderer, "refreshDerived");

        sinon
          .stub(Interpreter, "callNamedFunction")
          .callsFake((_module, _fun, args) => Type.listToArray(args)[2]);

        executeActionStub.callThrough();

        ActionScheduler.queueInitResult(
          cid1,
          ComponentRegistry.getComponentStruct(cid1),
        );

        ActionRunner.run();

        sinon.assert.calledOnce(sendCommandStub);
        sinon.assert.calledOnce(goToStub);

        ActionScheduler.enqueue(action1, 0);

        sinon.assert.calledOnce(executeActionStub);
        sinon.assert.calledOnce(sendCommandStub);
        sinon.assert.calledOnce(goToStub);
      });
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
        PageRender.isRendering = true;
        ActionScheduler.enqueue(action1, 0);

        actorKeyChanges = 1;
        ActionScheduler.enqueue(action2, 0);
        PageRender.isRendering = false;

        ActionScheduler.enqueue(action3, 0);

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

        ActionScheduler.enqueue(action1, 0);
        ActionScheduler.enqueue(action2, 0);

        actorKeyChanges = 1;
        ActionScheduler.enqueue(otherComponentAction, 0);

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
        ActionScheduler.schedule(delayedAction, 0);

        actorKeyChanges = 1;
        clock.tick(100);

        sinon.assert.notCalled(executeActionStub);
        assertDroppedForUserChange(delayedAction);
      });

      it("runs a pushed action for any user, as the user logged in now", () => {
        PageRender.isRendering = true;
        ActionScheduler.enqueue(action1, 0, null, true);
        actorKeyChanges = 1;
        PageRender.isRendering = false;

        ActionRunner.run();

        sinon.assert.calledOnceWithExactly(executeActionStub, action1, 0, 1);
        sinon.assert.notCalled(warnStub);
      });

      it("calls back for an action that runs, and not for one it drops", () => {
        const onRun1 = sinon.stub();
        const onRun2 = sinon.stub();

        PageRender.isRendering = true;
        ActionScheduler.schedule(action1, 0, 0, true, onRun1);
        ActionScheduler.schedule(action2, 0, null, true, onRun2);
        clock.tick(0);
        actorKeyChanges = 1;
        PageRender.isRendering = false;

        ActionRunner.run();

        sinon.assert.notCalled(onRun1);
        sinon.assert.calledOnce(onRun2);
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
          ActionScheduler.dispatch("page", "booting_action");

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
    });
  });

  it("warnUserChanged()", () => {
    const warnStub = sinon.stub(console, "warn");

    try {
      ActionRunner.warnUserChanged(
        Type.actionStruct({
          name: Type.atom("my_action"),
          params: Type.map(),
          target: cid1,
        }),
      );

      sinon.assert.calledOnceWithExactly(
        warnStub,
        "Hologram: dropped an action that was waiting to run when the logged-in user changed:",
        ":my_action",
      );
    } finally {
      warnStub.restore();
    }
  });
});
