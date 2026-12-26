"use strict";

// The actions waiting to run, in the order they arrived. Every entry carries the epoch of the page
// the action belongs to and how many times the logged-in user had changed when it was dispatched
// (see ActionScheduler.enqueue), null for an action any user may run, and whether the server pushed
// it (see ActionScheduler.schedulePushed). One whose sender wants to know that it ran carries a
// callback for that too, called as it starts.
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
    onRun = null,
  ) {
    $.entries.push({
      action: action,
      epoch: epoch,
      actorKeyChanges: actorKeyChanges,
      isPushed: isPushed,
      onRun: onRun,
    });
  }

  // Removes the entry at the given position and returns it.
  static removeAt(index) {
    return $.entries.splice(index, 1)[0];
  }
}

const $ = ActionQueue;
