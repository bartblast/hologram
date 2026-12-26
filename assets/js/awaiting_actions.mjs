"use strict";

// The asynchronous actions each page still awaits, by the page's epoch. Like the scheduled actions
// (see PendingActions), a page restored from history takes over the list its snapshot saved, so its
// components wait for the actions they waited for when it was left.
//
// An entry is there from the moment its action returned a promise until the action's result has been
// processed, which for a page that has been left is once the page is restored (see
// ActionRunner.run). It holds the cid of the action's component, as text, and how many times the
// logged-in user had changed when the action was dispatched, or when its page was last saved or
// restored (see stamp). It's told apart by identity, and it's plain data, since a snapshot of its
// page gets serialized.
export default class AwaitingActions {
  // Made public to make tests easier
  // The list of each epoch, created on first use. A page's visit and its restore name the same
  // array, and so does the page's snapshot in memory. A list is never removed, since the snapshots,
  // which are much bigger, are kept for the document's life too.
  static lists = new Map();

  // Adds an action to the list of the given epoch and returns its entry.
  static add(epoch, target, actorKeyChanges) {
    const entry = {
      actorKeyChanges: actorKeyChanges,
      target: target,
    };

    $.list(epoch).push(entry);

    return entry;
  }

  // Whether the list is one of this document's, so that the promises its actions await are here to
  // settle. One read back from storage isn't, unless a restore took it.
  static isLive(list) {
    return [...$.lists.values()].includes(list);
  }

  // The list itself rather than a copy: a snapshot holds it by reference, so an action that settles
  // after the save isn't in it any more.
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
  // known to await under that epoch before the restore, but an action that did would move into the
  // list rather than be lost.
  static restore(epoch, list) {
    list.push(...$.list(epoch));
    $.lists.set(epoch, list);
  }

  // Records the entries of the given list as dispatched under the given count of changes of the
  // logged-in user, or under -1, a count no user has (see ActionScheduler.queuePendingActions). In
  // place, since a running action finds its entry by identity.
  static stamp(list, actorKeyChanges) {
    for (const entry of list) {
      entry.actorKeyChanges = actorKeyChanges;
    }
  }
}

const $ = AwaitingActions;
