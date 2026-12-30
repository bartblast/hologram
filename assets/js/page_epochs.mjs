"use strict";

// Which page is on screen, which one the component registry answers for, and which are left or
// dead. Each page has an epoch, a number one higher than the last one begun (see latest). A page
// restored from history gets a new one.
export default class PageEpochs {
  // The epoch of the page whose components the component registry holds. A history restore moves
  // registryEpoch on to its page as soon as it is decided on, while the registry still holds the
  // page being left, so the two differ until the snapshot is in place. Set where the registry takes
  // a page, in mount and takeComponents.
  static componentsEpoch = 0;

  // Made public to make tests easier
  // Epochs whose navigation failed before it could mount, or whose page never mounted because the
  // document's start failed, for good or until a Back or Forward gave the page up - nothing can ever
  // answer for them.
  static deadEpochs = new Set();

  // The epoch of the page whose markup is on screen.
  static domEpoch = 0;

  // The epoch of the page the component registry answers for.
  static registryEpoch = 0;

  // Begins the epoch of a page the registry answers for before it is on screen, as in a history
  // restore.
  static beginInRegistry() {
    $.registryEpoch = $.latest() + 1;
  }

  // Begins the epoch of a page that is on screen before the registry answers for it, as in a
  // navigation to a new page.
  static beginOnScreen() {
    $.domEpoch = $.latest() + 1;
  }

  // Whether the page an epoch names is gone: left for another page, or recorded dead (see
  // deadEpochs). The one definition behind every drop - the queue's, a command's - so that
  // they cannot disagree about it. For an asynchronous action's result it only says that the result
  // can't land yet: it's held when the page can still be restored (see ActionRunner). Equality means
  // the page has not been left: a navigation away from it always moves one side past it, and a mount
  // only brings the two level.
  static isLeft(epoch) {
    return epoch < $.latest() || $.deadEpochs.has(epoch);
  }

  // Whether the page on screen is one a Back or Forward has left, while the page it goes to isn't
  // there yet. A page that has just arrived and waits for its mount isn't one: the screen is ahead
  // then.
  static isPageOnScreenLeft() {
    return $.registryEpoch > $.domEpoch;
  }

  // Whether the page on screen is the one the registry answers for. It isn't from the moment a new
  // page arrives, or a history restore is decided on, until the two are level again. A navigation
  // still waiting for its page, as after a click on a link, leaves them level.
  static isSettled() {
    return $.domEpoch === $.registryEpoch;
  }

  // The highest epoch begun so far, which is the mounted page's while no other page has begun one.
  // A navigation begins one only once its page arrives, or its restore is decided on.
  static latest() {
    return Math.max($.domEpoch, $.registryEpoch);
  }

  // Records that nothing can ever answer for the epoch (see deadEpochs).
  static markDead(epoch) {
    $.deadEpochs.add(epoch);
  }

  // Makes the registry answer for the latest page, whose components it takes, and returns the
  // page's epoch. The page on screen follows in show.
  static mount() {
    const epoch = $.latest();
    $.registryEpoch = epoch;
    $.componentsEpoch = epoch;

    return epoch;
  }

  // Records that the page of the epoch is on screen, unless a later one is already.
  static show(epoch) {
    $.domEpoch = Math.max($.domEpoch, epoch);
  }

  // Records that the registry holds the components of the page it answers for.
  static takeComponents() {
    $.componentsEpoch = $.registryEpoch;
  }
}

const $ = PageEpochs;
