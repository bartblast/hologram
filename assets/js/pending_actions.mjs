"use strict";

// The scheduled actions each page still waits for (see ActionScheduler.schedule), by the page's
// epoch, and the actions that wait for their component's asynchronous one (see ActionRunner.run),
// which count as scheduled with no delay. A page restored from history gets a new epoch, but takes
// over the list its snapshot saved, so what it was waiting for when it was left still runs once it's
// back.
//
// An entry holds the action, how many times the logged-in user had changed when it was scheduled, or
// when its page was last saved or restored (see stamp), the wall-clock time its delay runs out at,
// and whether the server pushed it. It's told apart by identity, and stays in its list until
// ActionRunner runs its action, or until it's dropped, because the user changed or because its page
// was left and no snapshot can bring it back.
export default class PendingActions {
  // Made public to make tests easier
  // The list of each epoch, created on first use. A page's visit and its restore name the same
  // array, and so does the page's snapshot in memory. A list is never removed, since the snapshots,
  // which are much bigger, are kept for the document's life too.
  static lists = new Map();

  // Adds an action to the list of the given epoch and returns its entry.
  static add(epoch, action, actorKeyChanges, delay, isPushed) {
    const entry = {
      action: action,
      actorKeyChanges: actorKeyChanges,
      dueAt: Date.now() + delay,
      isPushed: isPushed,
    };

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
  // logged-in user. In place, since the timers find their entries by identity.
  static stamp(list, actorKeyChanges) {
    for (const entry of list) {
      entry.actorKeyChanges = actorKeyChanges;
    }
  }
}

const $ = PendingActions;
