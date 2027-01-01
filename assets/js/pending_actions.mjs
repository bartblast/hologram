"use strict";

// The scheduled actions each page still waits for (see ActionScheduler.schedule), by the page's
// epoch, and the actions that wait for their component's asynchronous one (see ActionRunner.run),
// which count as scheduled with no delay. A page restored from history gets a new epoch, but takes
// over the list its snapshot saved, so what it was waiting for when it was left still runs once it's
// back.
//
// An entry holds the action, how many times the logged-in user had changed when it was scheduled, or
// when its page was last saved or restored (see stamp), null for an action any user may run, the
// wall-clock time its delay runs out at, whether that count must be exactly the one of now for the
// action to run (see PageUser.isCurrent), and the origin of the process that dispatched it (see
// ActionScheduler.dispatchFromProcess), null for an action that isn't from a process. An entry is told apart by identity, and stays in its list until ActionRunner runs
// its action, or until it's dropped, because the user changed or because its page was left and no
// snapshot can bring it back.
export default class PendingActions {
  // Made public to make tests easier
  // The list of each epoch, created on first use. A page's visit and its restore name the same
  // array, and so does the page's snapshot in memory. A list is never removed, since the snapshots,
  // which are much bigger, are kept for the document's life too.
  static lists = new Map();

  // What to call as an entry's action starts (see onRun), by the entry. Kept beside the entries
  // rather than in them, since they are stored with their page's snapshot, and a function can't be.
  static #onRunCallbacks = new WeakMap();

  // Adds an action to the list of the given epoch and returns its entry.
  static add(
    epoch,
    action,
    actorKeyChanges,
    delay,
    needsExactCount,
    onRun = null,
    origin = null,
  ) {
    const entry = {
      action: action,
      actorKeyChanges: actorKeyChanges,
      dueAt: Date.now() + delay,
      needsExactCount: needsExactCount,
      origin: origin,
    };

    if (onRun !== null) {
      $.#onRunCallbacks.set(entry, onRun);
    }

    $.list(epoch).push(entry);

    return entry;
  }

  static has(epoch, entry) {
    return $.list(epoch).includes(entry);
  }

  // Whether the two epochs name one page, which is so when the later one is of its restore.
  static isSamePage(epoch1, epoch2) {
    return $.list(epoch1) === $.list(epoch2);
  }

  // The list itself rather than a copy: a snapshot holds it by reference, the way it holds the
  // component registry's entries, so an action that runs after the save isn't in it any more.
  static list(epoch) {
    let list = $.lists.get(epoch);

    if (list === undefined) {
      list = [];
      $.lists.set(epoch, list);
    }

    return list;
  }

  // The callback of the sender that wants to know that the entry's action ran, if it has one. An
  // entry another document stored has none.
  static onRun(entry) {
    return $.#onRunCallbacks.get(entry);
  }

  static remove(epoch, entry) {
    const list = $.list(epoch);
    const index = list.indexOf(entry);

    if (index !== -1) {
      list.splice(index, 1);
    }
  }

  // Makes the list a snapshot saved the one of the given epoch, the restored page's. Nothing is
  // known to schedule an action under that epoch before the restore, but one that was would move
  // into the list rather than be lost.
  static restore(epoch, list) {
    list.push(...$.list(epoch));
    $.lists.set(epoch, list);
  }

  // Records the entries of the given list as scheduled under the given count of changes of the
  // logged-in user. In place, since the timers find their entries by identity. An action any user may
  // run keeps its null count.
  static stamp(list, actorKeyChanges) {
    for (const entry of list) {
      if (entry.actorKeyChanges !== null) {
        entry.actorKeyChanges = actorKeyChanges;
      }
    }
  }

  // Makes the entries another document stored this document's: they take the count of changes of the
  // given origin, and those from a process take the origin itself, since the epoch and the count of
  // their own are the other document's.
  static takeOver(list, origin) {
    $.stamp(list, origin.actorKeyChanges);

    for (const entry of list) {
      if (entry.origin) {
        entry.origin = origin;
      }
    }
  }
}

const $ = PendingActions;
