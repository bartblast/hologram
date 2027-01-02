"use strict";

import ActionScheduler from "../action_scheduler.mjs";
import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// Behind Hologram.dispatch_action/3. The action belongs to the page and the user that the running
// process works for (see the origin in erts/process.mjs). A process of a server the whole app shares
// has none, and neither has the code outside the processes, unless JavaScript calls it back.
const scheduleAction = (action) => {
  const scheduler = ERTS.scheduler;
  const process = scheduler.current();
  const {origin} = process;

  // Only the root process has it undefined, which runs the code outside the processes.
  if (origin === undefined) {
    const place = Interpreter.currentNoWaitPlace();

    Interpreter.raiseMisuseError(
      `can't call Hologram.dispatch_action/3 ${place === null ? "here" : `in ${place}`}. ` +
        "Call it in an action, in a process or in a callback JavaScript calls. " +
        "In init/2, use put_action/3 instead.",
    );
  }

  if (origin === null) {
    Interpreter.raiseMisuseError(
      "can't call Hologram.dispatch_action/3 in a process of a server the whole app shares, " +
        "like the one behind :timer.apply_after/4, because it works for no page. " +
        "Call it in a process spawned in an action instead, which can wait with Process.sleep/1.",
    );
  }

  // A callback works for its maker's page, whichever process is the current one when JavaScript calls it.
  const isSpawned =
    scheduler.isSpawnedProcessRunning() && !scheduler.isCallbackRunning();

  ActionScheduler.dispatchFromProcess(
    action,
    origin,
    isSpawned ? process : null,
  );

  return Type.atom("ok");
};

export {scheduleAction as "schedule_action/1"};
