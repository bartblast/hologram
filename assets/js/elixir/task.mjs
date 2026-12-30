"use strict";

import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

const Elixir_Task = {
  // For code that can't pause, which can't wait for the task either, so it only raises. It takes nothing
  // from the task, which can still be awaited elsewhere. Code that can pause enters the scheduler's block
  // for await/1 instead, which waits for the promise of the task.
  // TODO: this is a minimal port for JS interop only, will be replaced
  // when the full Elixir process model is ported.
  "await/1": (taskStruct) => {
    if (!Type.isStruct(taskStruct, "Task")) {
      Interpreter.raiseFunctionClauseError("Task", "await", 2, [
        taskStruct,
        Type.integer(5000),
      ]);
    }

    Interpreter.raiseCantWaitHereError("await a task with Task.await/1");
  },
};

export default Elixir_Task;
