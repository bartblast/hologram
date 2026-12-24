"use strict";

export default class BootState {
  // How the start of the document went: "pending" until the first render finishes, "rendered"
  // from then on, "failed" when a step of the start raised before that - the setup in
  // Hologram.run(), the mount or the first render - or one of the document's own scripts failed
  // (see ScriptRegistry). A render that finishes later moves "failed" to "rendered". A popstate
  // waits for the start to settle (see BackForward.handlePopstateEvent).
  static state = "pending";

  // The callbacks waiting for the start to settle, called with the state it settled in and
  // dropped then.
  static waiters = [];

  // Settles the start of the document as failed, unless it has settled already (see state).
  // Called by the start's steps when they raise, which are also run by later navigations, where
  // the start has settled.
  static fail() {
    if ($.state === "pending") {
      $.settle("failed");
    }
  }

  // Puts the start of the document in the given state, and tells the popstates waiting for it.
  static settle(state) {
    $.state = state;

    const waiters = $.waiters;
    $.waiters = [];
    waiters.forEach((waiter) => waiter(state));
  }

  // Resolves with the state the start settles in. For a start that is still pending: one that has
  // settled already may never settle again.
  static whenSettled() {
    return new Promise((resolve) => $.waiters.push(resolve));
  }
}

const $ = BootState;
