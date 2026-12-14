"use strict";

import {box} from "../js_interop.mjs";

import ActionLock from "../action_lock.mjs";
import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

const Elixir_Task = {
  // TODO: this is a minimal port for JS interop only, will be replaced
  // when the full Elixir process model is ported.
  "await/1": (taskStruct) => {
    if (!Type.isStruct(taskStruct, "Task")) {
      Interpreter.raiseFunctionClauseError("Task", "await", 2, [
        taskStruct,
        Type.integer(5000),
      ]);
    }

    const taskPromise = ERTS.takePromise(taskStruct);

    // Awaiting a task is where an action stops running and another may run in full before this
    // one comes back, holding the lock and its batch again (see ActionLock).
    return ActionLock.suspend(taskPromise).then(box);
  },
};

export default Elixir_Task;
