"use strict";

import {
  assert,
  assertBoxedError,
  buildCantWaitHereErrorMsg,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import * as Elixir_Task from "../../../assets/js/elixir/task.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/elixir/task_test.exs
// Always update both together.

describe("Elixir_Task", () => {
  describe("await/1", () => {
    const taskAwait = Elixir_Task["await/1"];

    afterEach(() => {
      ERTS.promiseRegistry.clear();
    });

    // Client-only: the server waits for the task here. Code that can pause waits for it in the scheduler's
    // block instead (see Scheduler.awaitTask).
    it("raises for a task, which can still be awaited elsewhere", () => {
      const promise = Promise.resolve(42);
      const taskStruct = ERTS.registerPromise(promise);

      assertBoxedError(
        () => taskAwait(taskStruct),
        "Hologram.MisuseError",
        buildCantWaitHereErrorMsg("await a task with Task.await/1"),
      );

      assert.strictEqual(ERTS.takePromise(taskStruct), promise);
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
