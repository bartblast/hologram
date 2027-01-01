"use strict";

// Limits how often the snapshots of a page that is away are stored again as what the page waits for
// changes (see ActionScheduler.storeLeftPageAgain). Each store serializes whole snapshots, and a
// process can change the page's list of scheduled actions any number of times a second.
//
// A page is told by its list of scheduled actions (see PendingActions), which stays the same when the
// page is restored and left again. The first store is made at once and opens a window. A store asked
// for within the window is held, in place of one held before, and made when the window ends, which
// opens the next one.
//
// A store is a function that stores the page as it is when it's called. It's given whether the store
// is forced: done before the function returns, as when the document is going away.
export default class LeftPageStores {
  static #WINDOW_MS = 1000;

  // Made public to make tests easier
  // The open window of each page, by the page's list. Each has the store it holds, or null, and whether
  // that store was forced already.
  static windows = new Map();

  // Makes the store held for the page with the given list now, if there is one.
  static flush(pendingActions) {
    const storeWindow = $.windows.get(pendingActions);

    if (storeWindow) {
      $.#makeHeldStore(storeWindow);
    }
  }

  // Makes every held store when the timers that would make them may come late or never. That's so when
  // the document is left (pagehide) or frozen, where the stores are forced, since what goes on after the
  // listener may not finish. It's also so when the tab gets hidden: the browser slows its timers down,
  // and can end it with no other event.
  //
  // Not on beforeunload, since the unload can still be cancelled. The held stores then go on to be made
  // by their timers.
  static listen() {
    window.addEventListener("pagehide", () => {
      for (const storeWindow of $.windows.values()) {
        $.#forceHeldStore(storeWindow);
      }
    });

    document.addEventListener("freeze", () => {
      for (const storeWindow of $.windows.values()) {
        if (!storeWindow.isForced) {
          $.#forceHeldStore(storeWindow);
        }
      }
    });

    document.addEventListener("visibilitychange", () => {
      if (document.visibilityState !== "hidden") {
        return;
      }

      for (const storeWindow of $.windows.values()) {
        if (!storeWindow.isForced) {
          $.#makeHeldStore(storeWindow);
        }
      }
    });
  }

  static request(pendingActions, store) {
    const storeWindow = $.windows.get(pendingActions);

    // By the clock, since the timer of a hidden tab can come much later than the window's end.
    if (
      storeWindow &&
      performance.now() - storeWindow.openedAt < $.#WINDOW_MS
    ) {
      storeWindow.store = store;
      storeWindow.isForced = false;

      return;
    }

    // A late timer would close the new window.
    clearTimeout(storeWindow?.timer);

    $.#openWindow(pendingActions);
    store(false);
  }

  static #closeWindow(pendingActions) {
    const store = $.windows.get(pendingActions)?.store;

    $.windows.delete(pendingActions);

    if (store) {
      $.request(pendingActions, store);
    }
  }

  // The window goes on holding the store. When the document lives on, its timer makes the store again,
  // which covers one that failed here and moves the copy out of session storage.
  static #forceHeldStore(storeWindow) {
    if (storeWindow.store) {
      storeWindow.isForced = true;
      storeWindow.store(true);
    }
  }

  static #makeHeldStore(storeWindow) {
    const store = storeWindow.store;

    if (store) {
      storeWindow.store = null;
      storeWindow.isForced = false;
      store(false);
    }
  }

  static #openWindow(pendingActions) {
    $.windows.set(pendingActions, {
      isForced: false,
      openedAt: performance.now(),
      store: null,
      timer: setTimeout(() => $.#closeWindow(pendingActions), $.#WINDOW_MS),
    });
  }
}

const $ = LeftPageStores;
