"use strict";

import BackForward from "./back_forward.mjs";
import ERTS from "./erts.mjs";
import Interpreter from "./interpreter.mjs";
import PageUser from "./page_user.mjs";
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
//
// The processes of a page that was left go on while a snapshot in memory can restore the page, and end at
// the first mount after that is no longer so. Such a snapshot can stay after its history entry is gone,
// and the processes stay with it. A change of the logged-in user ends the processes of all pages, the one
// on screen included, since what they hold is the previous user's.
export default class ComponentProcesses {
  // How much of a dropped message's text the warning shows, in UTF-16 code units.
  static MAX_MESSAGE_LENGTH = 1_000;

  // {epoch, entries} by the page's list of pending actions: an epoch of the page, any of those its
  // visit and its restores had, and {actorKeyChanges, module, process} by encoded cid, with the count of
  // changes of the logged-in user when the process was made.
  static #pages = new Map();

  // Forgets all the processes without ending them, for tests, which reset the scheduler too.
  static reset() {
    $.#pages.clear();
  }

  // Takes the process away from the component and ends it. When an action of the component is under
  // way, the process ends once that action is over, so a waiting action still finishes. Does nothing
  // when the component has no process.
  static retire(epoch, cid) {
    const entries = $.#pages.get(PendingActions.list(epoch))?.entries;
    const key = Type.encodeMapKey(cid);
    const entry = entries?.get(key);

    if (entry === undefined) {
      return;
    }

    entries.delete(key);
    $.#stop(entry);
  }

  // Takes the processes of all pages away and ends them, as retire() does, for when the logged-in user
  // changed.
  static retireAll() {
    for (const page of $.#pages.keys()) {
      $.#retirePage(page);
    }
  }

  // Takes the processes of the pages that no snapshot in memory can restore any more away and ends them,
  // as retire() does. The page of the given epoch is the mounted one and keeps its processes.
  static retireLeftPages(mountedEpoch) {
    const mountedPage = PendingActions.list(mountedEpoch);

    for (const [page, {epoch}] of $.#pages) {
      if (
        page !== mountedPage &&
        BackForward.restorableSnapshots(epoch).length === 0
      ) {
        $.#retirePage(page);
      }
    }
  }

  // Returns the live process of the component, a new one when it has none. Can't be called while the
  // scheduler is busy (see Scheduler.createResident).
  static take(epoch, cid, module) {
    const page = PendingActions.list(epoch);
    const key = Type.encodeMapKey(cid);
    const entry = $.#pages.get(page)?.entries.get(key);
    const actorKeyChanges = PageUser.actorKeyChanges();

    if (entry !== undefined) {
      const isSameModule = Interpreter.isStrictlyEqual(entry.module, module);

      if (
        isSameModule &&
        entry.actorKeyChanges === actorKeyChanges &&
        entry.process.exitReason === null
      ) {
        return entry.process;
      }

      // The renderer retires the process when another module takes the cid, but a restore can bring
      // back a snapshot with another module under the cid without going through it. A change of user
      // retires it too, but the count can move without one being followed (see
      // DataLayer.ingestMountData).
      $.retire(epoch, cid);
    }

    const process = ERTS.scheduler.createResident((message) =>
      $.#warnDroppedMessage(module, cid, message),
    );

    if (!$.#pages.has(page)) {
      $.#pages.set(page, {epoch: epoch, entries: new Map()});
    }

    $.#pages.get(page).entries.set(key, {actorKeyChanges, module, process});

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

  // Ending a process throws when it ends the running one through links (see Scheduler.stopResident), which
  // would leave the rest alive and forgotten. No process runs here: a mount and a follow of another user
  // (see DataLayer.followIdentity) start from a browser event, an animation frame or a promise, never from
  // code that a process runs.
  static #retirePage(page) {
    const {entries} = $.#pages.get(page);

    $.#pages.delete(page);
    entries.forEach((entry) => $.#stop(entry));
  }

  static #stop(entry) {
    ERTS.scheduler.stopResident(entry.process, Type.atom("shutdown"));
  }

  // Like the error a GenServer logs for a message its handle_info/2 doesn't expect. Given for each
  // message, since a component's process can live as long as its page, so a harmless message would hide
  // every later loss. One string, so that the browser groups the repeated ones.
  static #warnDroppedMessage(module, cid, message) {
    console.warn(
      `Hologram: dropped a message that no action of ${Interpreter.inspect(module)} (cid: ${Interpreter.inspect(cid)}) was waiting for: ${$.#messageText(message)}. To reach the component from a process, use Hologram.dispatch_action/3.`,
    );
  }
}

const $ = ComponentProcesses;
