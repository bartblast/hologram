"use strict";

// The actions waiting to run, in the order they arrived. Every entry carries the epoch of the page
// the action belongs to and how many times the logged-in user had changed when it was dispatched
// (see ActionScheduler.enqueue), null for an action any user may run, whether the server pushed it
// (see ActionScheduler.schedulePushed), and the entry its page's list of pending actions holds for it
// (see PendingActions), null for an action that is on no list: one that was never scheduled and
// hasn't had to wait for its component (see ActionRunner.run), or whose page was already left when
// it was scheduled.
// The queue holds the entries and nothing else: ActionRunner runs them.
export default class ActionQueue {
  // Made public to make tests easier
  static entries = [];

  // Adds the given entries at the end of the queue, in their order.
  static append(entries) {
    $.entries.push(...entries);
  }

  // Empties the queue and returns the entries it held, in their order.
  static drain() {
    const entries = $.entries;
    $.entries = [];

    return entries;
  }

  static enqueue(
    action,
    epoch,
    actorKeyChanges,
    isPushed = false,
    pendingEntry = null,
  ) {
    $.entries.push({
      action: action,
      epoch: epoch,
      actorKeyChanges: actorKeyChanges,
      isPushed: isPushed,
      pendingEntry: pendingEntry,
    });
  }

  // Removes the entry at the given position and returns it.
  static removeAt(index) {
    return $.entries.splice(index, 1)[0];
  }
}

const $ = ActionQueue;
