"use strict";

import ERTS from "./erts.mjs";
import Interpreter from "./interpreter.mjs";
import PendingActions from "./pending_actions.mjs";
import Type from "./type.mjs";

// The process of each component, which all its actions run in, one turn per action (see
// Scheduler.createResident). What an action leaves in it, like links, ETS tables and the process
// dictionary, is there for the component's next action.
//
// A component gets its process when its first action runs, and a new one for the next action when
// the process has ended, like after an action that raised. The state isn't in the process but in the
// component registry, so a crash doesn't lose it.
//
// The processes are kept by page and cid. A page is told apart by its list of pending actions, which
// a visit and its restores share (see PendingActions.isSamePage), so the components of a restored page
// still have their processes. A page restored from another document's snapshot has a list of its own,
// so its components start with none.
export default class ComponentProcesses {
  // How much of a dropped message's text the warning shows, in UTF-16 code units.
  static MAX_MESSAGE_LENGTH = 1_000;

  // {module, process} by encoded cid, by the page's list of pending actions.
  static #pages = new Map();

  // Forgets all the processes without ending them, for tests, which reset the scheduler too.
  static reset() {
    $.#pages.clear();
  }

  // Takes the process away from the component and ends it. When an action of the component is under
  // way, the process ends once that action is over, so a waiting action still finishes. Does nothing
  // when the component has no process.
  static retire(epoch, cid) {
    const entries = $.#pages.get(PendingActions.list(epoch));
    const key = Type.encodeMapKey(cid);
    const entry = entries?.get(key);

    if (entry === undefined) {
      return;
    }

    entries.delete(key);
    ERTS.scheduler.stopResident(entry.process, Type.atom("shutdown"));
  }

  // Returns the live process of the component, a new one when it has none. Can't be called while the
  // scheduler is busy (see Scheduler.createResident).
  static take(epoch, cid, module) {
    const page = PendingActions.list(epoch);
    const key = Type.encodeMapKey(cid);
    const entry = $.#pages.get(page)?.get(key);

    if (entry !== undefined) {
      const isSameModule = Interpreter.isStrictlyEqual(entry.module, module);

      if (isSameModule && entry.process.exitReason === null) {
        return entry.process;
      }

      // The renderer retires the process when another module takes the cid, but a restore can bring
      // back a snapshot with another module under the cid without going through it.
      $.retire(epoch, cid);
    }

    const process = ERTS.scheduler.createResident((message) =>
      $.#warnDroppedMessage(module, cid, message),
    );

    if (!$.#pages.has(page)) {
      $.#pages.set(page, new Map());
    }

    $.#pages.get(page).set(key, {module, process});

    return process;
  }

  // The message as the warning shows it. A custom Inspect implementation can raise.
  static #messageText(message) {
    let text;

    try {
      text = Interpreter.inspect(message);
    } catch {
      return "(a message that can't be inspected)";
    }

    return text.length > $.MAX_MESSAGE_LENGTH
      ? `${text.slice(0, $.MAX_MESSAGE_LENGTH)}...`
      : text;
  }

  // Like the error a GenServer logs for a message its handle_info/2 doesn't expect. Given for each
  // message, since a component's process lives as long as its page, so a harmless message would hide
  // every later loss. One string, so that the browser groups the repeated ones.
  static #warnDroppedMessage(module, cid, message) {
    console.warn(
      `Hologram: dropped a message that no action of ${Interpreter.inspect(module)} (cid: ${Interpreter.inspect(cid)}) was waiting for: ${$.#messageText(message)}. To reach the component from a process, use Hologram.dispatch_action/3.`,
    );
  }
}

const $ = ComponentProcesses;
