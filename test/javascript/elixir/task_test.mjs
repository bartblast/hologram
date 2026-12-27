"use strict";

import {
  assert,
  assertBoxedError,
  buildFunctionClauseErrorMsg,
  collectGarbage,
  defineRuntimeGlobals,
  setDataLayer,
} from "../support/helpers.mjs";

import ActionLock from "../../../assets/js/action_lock.mjs";
import Batches from "../../../assets/js/batches.mjs";
import Elixir_Task from "../../../assets/js/elixir/task.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Hologram from "../../../assets/js/hologram.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/elixir/task_test.exs
// Always update both together.

describe("Elixir_Task", () => {
  describe("await/1", () => {
    const taskAwait = Elixir_Task["await/1"];
    let taskStruct;

    beforeEach(() => {
      ERTS.promiseRegistry.clear();
      Batches.reset();
      setDataLayer();

      const promise = Promise.resolve(42);
      taskStruct = ERTS.registerPromise(promise);
    });

    afterEach(() => {
      ActionLock.reset();
      Batches.reset();
      Hologram.dataLayer = null;
    });

    it("returns a Promise (is async)", () => {
      const result = taskAwait(taskStruct);

      assert.instanceOf(result, Promise);
    });

    it("resolves the promise and returns the boxed result", async () => {
      const result = await taskAwait(taskStruct);

      assert.deepStrictEqual(result, Type.integer(42));
    });

    // Client-only, so this one has no consistency twin.
    it("awaits a task that was held through a garbage collection", async () => {
      await collectGarbage();

      const result = await taskAwait(taskStruct);

      assert.deepStrictEqual(result, Type.integer(42));
    });

    // Awaiting a task is where an action stops running: it gives up the lock and its batch until
    // the task settles, then takes both back before the caller goes on - client-only, so this one
    // has no consistency twin.
    it("releases the action lock and takes it back before the caller resumes", async () => {
      let settle;
      const pending = new Promise((resolve) => (settle = resolve));

      const lock = ActionLock.acquire();
      lock.batch = Batches.open("todos");

      const awaited = taskAwait(ERTS.registerPromise(pending));

      await Promise.resolve();

      assert.isFalse(ActionLock.isHeld());
      assert.isNull(Batches.current());

      settle(42);
      await awaited;

      assert.isTrue(ActionLock.isHeld());
      assert.strictEqual(Batches.current(), lock.batch);
    });

    // Its continuation is already on its way before the stop would take effect, so nothing else could
    // run in between - client-only, so this one has no consistency twin either.
    it("keeps the lock and the slot for a task that has settled already", async () => {
      const lock = ActionLock.acquire();
      lock.batch = Batches.open("todos");

      const awaited = taskAwait(taskStruct);

      await Promise.resolve();

      assert.isTrue(ActionLock.isHeld());
      assert.strictEqual(Batches.current(), lock.batch);

      await awaited;

      assert.isTrue(ActionLock.isHeld());
      assert.strictEqual(Batches.current(), lock.batch);
    });

    // A render or a callback JavaScript calls awaits outside any action, and has nothing to give
    // up - client-only, so this one has no consistency twin either.
    it("leaves the lock and the slot alone outside an action", async () => {
      const batch = Batches.open("todos");

      const result = await taskAwait(taskStruct);

      assert.deepStrictEqual(result, Type.integer(42));
      assert.isFalse(ActionLock.isHeld());
      assert.strictEqual(Batches.current(), batch);
    });

    // An app without a data model has no batch to give up, but its actions still take turns -
    // client-only, so this one has no consistency twin either.
    it("releases and takes back the lock without a data layer", async () => {
      let settle;
      const pending = new Promise((resolve) => (settle = resolve));

      Hologram.dataLayer = null;
      ActionLock.acquire();

      const awaited = taskAwait(ERTS.registerPromise(pending));

      await Promise.resolve();

      assert.isFalse(ActionLock.isHeld());

      settle(42);

      assert.deepStrictEqual(await awaited, Type.integer(42));
      assert.isTrue(ActionLock.isHeld());
    });

    // The attempted function clauses come from the clause heads the runtime script
    // registers at bundle load, which unit tests don't run, so this twin asserts
    // the message without them.
    it("raises FunctionClauseError if the arg is not a Task struct", () => {
      const expectedMessage = buildFunctionClauseErrorMsg("Task.await/2", [
        Type.integer(123),
        Type.integer(5000),
      ]);

      assertBoxedError(
        () => taskAwait(Type.integer(123)),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("error frame carries the await/2 args", () => {
      const arg = Type.integer(123);

      let caught;

      try {
        taskAwait(arg);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "Task",
          function: "await",
          arityOrArgs: Type.list([arg, Type.integer(5000)]),
          file: null,
          line: null,
          errorInfo: null,
        },
      ]);
    });
  });
});
