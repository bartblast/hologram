"use strict";

import App from "./app.mjs";
import ComponentRegistry from "./component_registry.mjs";
import Hologram from "./hologram.mjs";
import IdentityTracker from "./identity_tracker.mjs";
import LiveReload from "./live_reload.mjs";
import PageSnapshots from "./page_snapshots.mjs";
import ScriptRegistry from "./script_registry.mjs";
import Utils from "./utils.mjs";

export default class BackForward {
  // Starts every history entry id Hologram makes (see newHistoryId).
  static #HISTORY_ID_PREFIX = "hologram-";

  static #HISTORY_RELOAD_STORAGE_KEY = "hologram_history_reload";

  // The session storage key of the note a document leaves when it reloads for a press found by
  // address (see reloadEntry).
  static #RELOAD_NOTE_KEY = "hologram_reload_note";

  // The session storage key of the entries this tab left untagged (see untaggedEntries).
  static #UNTAGGED_ENTRIES_KEY = "hologram_untagged_entries";

  // Made public to make tests easier
  // The id of the history entry the tab answers for, under which, with the page's URL (see
  // pageUrl), the page on screen is saved when it is left. Every entry Hologram makes carries one
  // as its history state. While the page on screen is that of a document whose own entry's id isn't
  // known (see initHistoryId), a new one where the browser has the Navigation API, and null
  // elsewhere.
  static historyId = null;

  // Made public to make tests easier
  // Whether the address bar shows the URL the page on screen stands under. It doesn't from the
  // start of a popstate until the entry's page is shown, or stays: the browser has moved to the
  // entry and the page has not followed yet.
  static isPageAtLocation = false;

  // Made public to make tests easier
  // Whether the browser has gone back or forward and the popstate that says so has not come yet.
  // Only a browser with the Navigation API tells (see listenForEntryChange).
  static isPopstateComing = false;

  // Made public to make tests easier
  //
  // Whether the move of the page snapshots in session storage to OPFS has started, which it does
  // once per document (see PageSnapshots.moveSessionCopies).
  static isSessionSnapshotMoveStarted = false;

  // Made public to make tests easier
  // The path the page on screen was shown under, as the address bar had it, with no query string
  // or fragment. An entry with no id is taken for the page's own only when it has this path (see
  // Hologram.handlePopstateEvent). Read from the browser rather than built from the route, so
  // that the two compare whatever the path's encoding.
  static pagePath = null;

  // Made public to make tests easier
  // The path and query string the page on screen stands under, with no fragment. The page is saved
  // under it when the address bar shows another entry's already (see isPageAtLocation).
  static pageUrl = null;

  // Made public to make tests easier
  //
  // The entries a document left untagged with the id its page was given, since the browser had
  // left them before the runtime started (see initHistoryId), by the entry's key: the page's id and
  // the entry's address (see entryAddress). The entry is tagged with the id once the browser
  // returns to it, in this document or a later one (see Hologram.handlePopstateEvent and
  // initHistoryId), and the entry goes from the list. The list is kept in session storage, which
  // belongs to the tab, and read into memory once at the start (see loadUntaggedEntries), and every
  // change is written through. An entry the tab can't return to stays until the tab closes.
  static untaggedEntries = new Map();

  // Made public to make tests easier
  //
  // Whether the list of entries the tab left untagged may have changed in session storage since
  // it was read (see #refreshUntaggedEntries). Set when the page is hidden, after which the browser
  // can keep the document in its back/forward cache while other documents of the tab change the
  // list.
  static untaggedEntriesMayBeStale = false;

  // Whether the last write of the list of entries the tab left untagged failed (see
  // #refreshUntaggedEntries).
  static #hasUntaggedEntriesWriteFailed = false;

  // Whether the document's load is the reload an earlier document made for a press found by
  // address, which is no move of its own (see #takeReloadNote).
  static #isNotedReload = false;

  // The part of an entry's URL that names its page: the path and the query string, since the query
  // string's params are the page's params too, without the fragment, which is a place in the page.
  static entryAddress(url) {
    const {pathname, search} = new URL(url);

    return pathname + search;
  }

  static entryUrl() {
    return `${window.location.pathname}${window.location.search}`;
  }

  // The listed entry the tab left untagged under the given key (see untaggedEntries), when its
  // address is still the given one, the address of the entry with that key (see entryAddress). A
  // navigation that replaces the entry, as location.replace does, keeps its key for another page,
  // and so can a reload the server redirects to another query string, and an entry listed under
  // another address is then dropped.
  static findUntaggedEntry(entryKey, address) {
    $.#refreshUntaggedEntries();

    const untaggedEntry = $.untaggedEntries.get(entryKey) ?? null;

    if (untaggedEntry === null || untaggedEntry.address === address) {
      return untaggedEntry;
    }

    $.removeUntaggedEntry(entryKey);

    return null;
  }

  // Made public to make tests easier
  //
  // Gives the document's page its history id, from the entry the document was loaded for (see
  // takeOverPopstates).
  static initHistoryId(documentEntry) {
    const untaggedEntry = $.#isLoadOfExistingEntry()
      ? $.findUntaggedEntry(documentEntry.key, documentEntry.address)
      : $.#dropUntaggedEntry(documentEntry.key);

    if (untaggedEntry !== null) {
      // The entry an earlier document left untagged (see untaggedEntries). The page takes the id
      // that document's page was given, so a load by Back or Forward restores that page's copy, and
      // a reload saves under the same id. Before the entry's own id: an entry is listed only after
      // the tab was last on it, so an id it still carries is older, and the copy saved under that
      // id stays behind (#1065 tracks removing saved copies). The entry is tagged with the listed
      // id, unless the browser left it again before the runtime listened, when it stays listed.
      $.historyId = untaggedEntry.pageId;

      if (!documentEntry.hasLeftEntry) {
        history.replaceState($.historyId, null);
        $.removeUntaggedEntry(documentEntry.key);
      }
    } else if (documentEntry.state) {
      // The entry carries an id when the tab has been on it before: gone back or forward to,
      // reloaded, or, in Chrome, loaded again under the same URL.
      $.historyId = documentEntry.state;
    } else if (!documentEntry.hasLeftEntry) {
      $.historyId = $.newHistoryId();

      // Only tags the entry with its id. Given no URL, the browser keeps the one the user opened,
      // query string and fragment included.
      history.replaceState($.historyId, null);
    } else if (documentEntry.key !== null) {
      // The browser left the document's entry before the runtime listened, and the entry's id
      // isn't known: the entry had none, or it was left before the shell recorded it (see
      // takeOverPopstates). The page gets a new id, and the entry is listed with it, to be tagged
      // once the browser returns to it (see untaggedEntries).
      $.historyId = $.newHistoryId();

      $.#addUntaggedEntry(documentEntry.key, {
        address: documentEntry.address,
        pageId: $.historyId,
      });
    } else {
      // The same, where the browser has no key for the entry: the page has no entry to be saved
      // under.
      $.historyId = null;
    }

    // A move no Back or Forward was taken for (see takeOverPopstates) is a script's push or a jump
    // to a #fragment, and leaves the page on screen on the entry the browser went to. An entry with
    // no state is tagged with the page's id, as one more of its entries, so Back or Forward to it
    // restores the page. An entry a script pushed with state of its own is left alone.
    if (
      documentEntry.hasLeftEntry &&
      !documentEntry.isMoveHandled &&
      $.historyId !== null &&
      history.state === null
    ) {
      history.replaceState($.historyId, null);
    }
  }

  // Made public to make tests easier
  //
  // Whether the browser loaded this document by going back or forward to its history entry. The
  // answer describes how the document was loaded, not the navigations within it, which the
  // History API makes without the browser recording a new type, so it means something only while
  // the document starts. A browser that keeps no record of it answers no.
  static isBackForwardLoad() {
    const entry = $.#navigationTiming();

    if (entry !== undefined) {
      return entry.type === "back_forward";
    }

    // Older browsers record it only through the deprecated API.
    return (
      performance.navigation !== undefined &&
      performance.navigation.type === PerformanceNavigation.TYPE_BACK_FORWARD
    );
  }

  // Made public to make tests easier
  //
  // Keeps the page's URL current when app code changes the address bar's without a popstate. A
  // save sees such a change by itself, but the first save after it can be the one a Back makes, when
  // the address bar shows the other entry's URL already. A browser without the Navigation API
  // doesn't tell, and there that save goes under the URL the page had before the change. A later
  // Back or Forward to the entry then finds nothing under its URL, or, where the entry had that URL
  // before or gets it again, a snapshot of another state of the page.
  //
  // With the Navigation API too, nothing is saved for the URL the page leaves when app code pushes
  // an entry, since app code can change the page's state before the push or after it. When there
  // is an earlier save under that URL, it's what a Back from a later document restores.
  //
  // A Back or Forward is told here before its popstate. A popstate listener of the app's that runs
  // before Hologram's can change the URL of the entry the browser went to, which is not the page's.
  // One that stops the event keeps Hologram from hearing of it, and then changes of the URL are
  // missed until the next popstate that comes or the next page shown.
  static listenForEntryChange() {
    globalThis.navigation?.addEventListener("currententrychange", (event) => {
      if (event.navigationType === "traverse") {
        $.isPopstateComing = true;
      } else if (
        event.navigationType === "push" ||
        event.navigationType === "replace"
      ) {
        $.refreshPageUrl();
      }
    });
  }

  // Notes that the list of entries the tab left untagged can go stale (see
  // untaggedEntriesMayBeStale) when the page is left, for good or into the browser's back/forward
  // cache, where other documents of the tab can change the list.
  static listenForPagehide() {
    window.addEventListener("pagehide", () => {
      $.untaggedEntriesMayBeStale = true;
    });
  }

  // Made public to make tests easier
  //
  // Reads the list of entries the tab left untagged (see untaggedEntries) into memory. A browser
  // that denies the page storage access holds none.
  static loadUntaggedEntries() {
    $.#hasUntaggedEntriesWriteFailed = false;
    $.untaggedEntriesMayBeStale = false;

    try {
      const untaggedEntries = JSON.parse(
        sessionStorage.getItem($.#UNTAGGED_ENTRIES_KEY) ?? "{}",
      );

      $.untaggedEntries = new Map(Object.entries(untaggedEntries));
    } catch {
      $.untaggedEntries = new Map();
    }
  }

  // The page on screen stands under the URL the address bar shows. A popstate still to come by then
  // is one that app code stopped.
  static markPageAtLocation() {
    $.isPageAtLocation = true;
    $.isPopstateComing = false;
    $.pageUrl = $.entryUrl();
  }

  // A new history entry id. The prefix tells Hologram's ids from states scripts push (see
  // #isMissedPress).
  static newHistoryId() {
    return `${$.#HISTORY_ID_PREFIX}${Utils.uuidv7()}`;
  }

  // Takes the address bar's URL as the page's, unless the browser has moved to another page's entry,
  // whose URL the address bar shows then.
  static refreshPageUrl() {
    if ($.isPageAtLocation && !$.isPopstateComing) {
      $.pageUrl = $.entryUrl();
    }
  }

  // Loads the document afresh in the history entry the tab is on, for a popstate the runtime
  // can't carry out. The next document checks a reload for a move no popstate was recorded for
  // (see takeOverPopstates). After a press found by address before the runtime started, a script's
  // push would then be taken for another press and load the page over and over, so that reload
  // leaves a note that the next document's load is no move of its own (see #takeReloadNote). Where
  // the note can't be stored, the entry is loaded through a replace, which is a new load and isn't
  // checked, but which is a jump within the document when the entry's URL has a fragment.
  static reloadEntry(isFoundByAddress) {
    if (isFoundByAddress) {
      try {
        sessionStorage.setItem($.#RELOAD_NOTE_KEY, window.location.href);
      } catch {
        Hologram.replaceBrowserLocation(window.location.href);

        return;
      }
    }

    $.reloadHistoryEntry();
  }

  // Made public to make tests easier
  //
  // Reloads the document into the entry the tab is on, for a Back or Forward the runtime can't carry
  // out (see reloadEntry). The browser records this as a plain reload, which renders the page
  // afresh, and leaving that page would then save it over the entry's snapshot. So the entry is
  // noted for the next document (see wasReloadedForHistoryEntry).
  static reloadHistoryEntry() {
    try {
      if (typeof history.state === "string") {
        sessionStorage.setItem(
          $.#HISTORY_RELOAD_STORAGE_KEY,
          $.#historyReloadMarker(),
        );
      }
    } catch {
      // Without storage the entry's page renders afresh.
    }

    Hologram.reloadBrowserLocation();
  }

  // Drops an entry from the list of the ones the tab left untagged (see untaggedEntries).
  static removeUntaggedEntry(entryKey) {
    $.#refreshUntaggedEntries();
    $.untaggedEntries.delete(entryKey);
    $.#writeUntaggedEntries();
  }

  // Saves the page on screen under its history entry's id and the URL it stands under. That is the
  // address bar's URL while the page is at it, which app code can have changed without a popstate.
  // Otherwise the address bar shows the URL of the entry the browser went to, which is another
  // page's, and the page is saved under its own (see pageUrl).
  static async savePageSnapshot(forceSync = false) {
    const {pageModule, pageParams, requestedPage, scrollPosition} =
      Hologram.pageState();

    // The document has neither mounted a page nor restored one yet, while it starts and while the
    // entry's snapshot waits to be restored. There is no state to save, and a save would put one
    // with no page over the entry's snapshot.
    if (pageModule === null) {
      return;
    }

    // The page has no entry to be saved under: the document's own, whose id isn't known (see
    // initHistoryId), until a navigation gives the page on screen one.
    if ($.historyId === null) {
      return;
    }

    // A navigation's page is on its way: the page on screen is the one it went to, while the
    // registry still holds the page it was left from. That page's state belongs under its own
    // entry, where it was saved when it was left, and a save now would put it under the entry of
    // the page on its way. A history restore waiting for its page is not such a case: the page
    // being left is still on screen under its own entry, and is saved there.
    if (Hologram.isPageOnItsWay) {
      return;
    }

    $.refreshPageUrl();

    const pageSnapshot = {
      // The server's numbers the page is showing, which a document loaded later has no other way
      // to get back (see DataLayer.restoreCounts).
      carriedCounts: Hologram.dataLayer?.pageCounts() ?? [],
      // Every chunk the tab has loaded, not only the ones this page's state needs: which of them
      // the state needs is not known here, and a chunk too many costs a restore one cached fetch.
      chunkDigests: Array.from(Hologram.chunkDigests).filter((digest) =>
        ScriptRegistry.isLoaded([digest]),
      ),
      // The digest of every chunk file of the build the document was served from (see
      // Hologram.Assets.ChunkRegistry), so that struct code from another build passes it over.
      chunksDigest: Hologram.chunksDigest(),
      componentRegistryEntries: ComponentRegistry.entries,
      dataModelBundleDigest: Hologram.dataModelBundleDigest(),
      // The identity the page's state was produced for. The snapshot is restored only for it: in
      // this document while the period lasts, in another when the tag matches (see
      // Hologram.#isSnapshotOfCurrentIdentity and Hologram.isDocumentSnapshotRestorable).
      identityPeriod: Hologram.pageIdentityPeriod,
      identityTag: IdentityTracker.tagFor(Hologram.pageIdentityPeriod),
      instanceId: App.instanceId,
      // What the fields reading lazy types last showed, for the page to show again when it is
      // restored (see DataLayer.restoreAnswers).
      lazyAnswers: Hologram.dataLayer?.pageAnswers() ?? [],
      pageDigest: LiveReload.heldPageDigest(pageModule),
      pageModule: pageModule,
      pageParams: pageParams,
      requestedPage: requestedPage,
      runtimeDigest: Hologram.runtimeDigest(),
      // A restored page is scrolled to its own position in the frame of its first render. Until
      // then the document still holds the left page's.
      scrollPosition: scrollPosition ?? [window.scrollX, window.scrollY],
      subscriptionReceipts: Array.from(
        App.subscriptionReceiptRegistry.entries.entries(),
      ),
      url: $.pageUrl,
    };

    await PageSnapshots.put($.historyId, $.pageUrl, pageSnapshot, forceSync);
  }

  // Takes over the popstates from the shell (see Hologram.UI.Runtime), once the runtime listens for
  // them, and returns the history entry the document was loaded for: its key where the browser has
  // the Navigation API (null elsewhere), its pathname, its state (its id, null when not known),
  // whether the browser left it before the runtime listened, and whether that move is handled as a
  // Back or Forward. Going between the entries the earlier page pushed fires popstate in a document
  // loaded from history too, which can happen before the runtime listens. The document starts as
  // the page of its own entry, and a move the browser made since is then handled like a popstate
  // that comes before the first render (see Hologram.handlePopstateEvent). A recorded popstate is
  // handled, only the last one, since each takes over from the one before it. Where none was
  // recorded, the browser can still have moved before the shell ran, when scripts placed before
  // it held the parse, and the move is told apart from one a script made with the History API
  // (see #isMissedPress). A document with no shell (a test one) has no record.
  //
  // Made public to make tests easier
  static takeOverPopstates() {
    window.removeEventListener("popstate", globalThis.Hologram._recordPopstate);

    $.#isNotedReload = $.#takeReloadNote();

    const recordedPopstate = globalThis.Hologram._pendingPopstate ?? null;
    const shellEntry = globalThis.Hologram._documentEntry ?? null;

    delete globalThis.Hologram._documentEntry;
    delete globalThis.Hologram._pendingPopstate;
    delete globalThis.Hologram._recordPopstate;

    const documentEntry = $.#findDocumentEntry(shellEntry, recordedPopstate);

    if (!documentEntry.hasLeftEntry) {
      return {...documentEntry, isMoveHandled: false};
    }

    if (recordedPopstate !== null) {
      // A script can push or go to another entry after the press, before the runtime listens. The
      // press is then the script's to follow up, as with one it made itself, and handling it would
      // show the entry it went to under the address of the one the browser is on.
      if (!$.#isOnRecordedEntry(recordedPopstate)) {
        return {...documentEntry, isMoveHandled: false};
      }

      // App code can replace the entry's state after the press, before the runtime listens, and the
      // popstate is handled with the state the entry has now, as one that waits for the first render
      // reads it.
      Hologram.handlePopstateEvent({...recordedPopstate, state: history.state});
    } else if ($.#isMissedPress()) {
      // Without the Navigation API the press was found by address, and a page loaded for it with
      // nothing saved is reloaded with a note the next document skips the check for (see
      // reloadEntry). Checked again, a script's push taken for a press would load the page over
      // and over.
      Hologram.handlePopstateEvent({
        isFoundByAddress: documentEntry.key === null,
        state: history.state,
      });
    } else {
      return {...documentEntry, isMoveHandled: false};
    }

    return {...documentEntry, isMoveHandled: true};
  }

  // Made public to make tests easier
  //
  // Whether the document before this one reloaded into the entry the tab is on, for a Back or
  // Forward it couldn't show itself. The URL has to match too, since app code can push entries of
  // its own with the id of the page's, and the note is for only one of them. Answers once.
  static wasReloadedForHistoryEntry() {
    try {
      const entry = sessionStorage.getItem($.#HISTORY_RELOAD_STORAGE_KEY);

      sessionStorage.removeItem($.#HISTORY_RELOAD_STORAGE_KEY);

      return entry !== null && entry === $.#historyReloadMarker();
    } catch {
      return false;
    }
  }

  // Lists an entry the tab left untagged (see untaggedEntries).
  static #addUntaggedEntry(entryKey, untaggedEntry) {
    $.#refreshUntaggedEntries();
    $.untaggedEntries.set(entryKey, untaggedEntry);
    $.#writeUntaggedEntries();
  }

  // The document's own entry, when the browser is still on it.
  static #currentDocumentEntry(key) {
    return {
      address: $.entryAddress(window.location.href),
      hasLeftEntry: false,
      key: key,
      pathname: window.location.pathname,
      state: history.state,
    };
  }

  // Drops the entry listed under the given key, if any (see untaggedEntries), and returns null, as
  // findUntaggedEntry does for an entry it drops.
  static #dropUntaggedEntry(entryKey) {
    $.removeUntaggedEntry(entryKey);

    return null;
  }

  // The history entry the document was loaded for (see takeOverPopstates). Where the browser has
  // the Navigation API, it names that entry, and entries are compared by key, which replaceState
  // keeps: the browser is still on the entry, or the shell recorded it, or its id isn't known,
  // since an entry's state can be read only while the browser is on it.
  //
  // Elsewhere the same order goes by address, against the one the document was loaded from, and a
  // fragment doesn't count. Only on a reloaded document or one loaded by Back or Forward, the loads
  // that come with entries the earlier page pushed. On any other load a change of address is one a
  // script made, and the shell's record is taken as the document's own entry.
  static #findDocumentEntry(shellEntry, recordedPopstate) {
    const activation = globalThis.navigation?.activation;

    if (activation) {
      const key = activation.entry.key;

      if (globalThis.navigation.currentEntry.key === key) {
        return $.#currentDocumentEntry(key);
      }

      // The browser has left the entry. Its address is read from the browser's list of the tab's
      // entries, which follows a script's replaceState, while the activation entry keeps the
      // address it was loaded under, and the shell's record holds the one when the shell ran.
      const isShellEntry = shellEntry?.key === key;

      const url =
        globalThis.navigation.entries().find((entry) => entry.key === key)
          ?.url ??
        (isShellEntry ? shellEntry.href : null) ??
        activation.entry.url;

      return {
        address: $.entryAddress(url),
        hasLeftEntry: true,
        key: key,
        pathname: new URL(url).pathname,
        state: isShellEntry ? shellEntry.state : null,
      };
    }

    if (!$.#isLoadFromHistory()) {
      const entry = shellEntry ?? {
        href: window.location.href,
        pathname: window.location.pathname,
        state: history.state,
      };

      // A freshly loaded document has no entries of its own besides the one it was loaded for, so
      // a popstate to an entry with no state, at the document's address but for its #fragment, is
      // a jump within the page: a link to a #fragment, or Back after one. The page stays on screen
      // and takes the entry the browser is on as its own, as it would have once the runtime
      // listened.
      const isFragmentJump =
        recordedPopstate !== null &&
        recordedPopstate.state === null &&
        history.state === null &&
        shellEntry !== null &&
        $.#isSameDocumentAddress(window.location.href, shellEntry.href);

      return {
        address: $.entryAddress(entry.href),
        hasLeftEntry: recordedPopstate !== null && !isFragmentJump,
        key: null,
        pathname: entry.pathname,
        state: entry.state,
      };
    }

    const loadUrl = $.#navigationTiming().name;

    // Two entries can share an address, as two visits of the same page do. A popstate the shell
    // recorded to an entry whose state isn't the document's own went to another one, even with the
    // same address, and is handled as a move from the entry the shell recorded.
    const isRecordedMoveToAnotherEntry =
      shellEntry !== null &&
      recordedPopstate !== null &&
      recordedPopstate.state !== shellEntry.state;

    if (
      $.#isSameDocumentAddress(window.location.href, loadUrl) &&
      !isRecordedMoveToAnotherEntry
    ) {
      return $.#currentDocumentEntry(null);
    }

    if (
      shellEntry !== null &&
      $.#isSameDocumentAddress(shellEntry.href, loadUrl)
    ) {
      return {
        address: $.entryAddress(shellEntry.href),
        hasLeftEntry: true,
        key: null,
        pathname: shellEntry.pathname,
        state: shellEntry.state,
      };
    }

    return {
      address: $.entryAddress(loadUrl),
      hasLeftEntry: true,
      key: null,
      pathname: new URL(loadUrl).pathname,
      state: null,
    };
  }

  // What names the entry a document reloads into: its id and the URL it is under.
  static #historyReloadMarker() {
    return `${history.state} ${$.entryUrl()}`;
  }

  // Whether a history entry's state is an id Hologram made (see newHistoryId).
  static #isHologramHistoryId(state) {
    return typeof state === "string" && state.startsWith($.#HISTORY_ID_PREFIX);
  }

  // Whether the document was reloaded or loaded by Back or Forward, the loads that come with
  // entries the earlier page pushed. A browser that keeps no record of it answers no, and so does
  // the reload an earlier document made for a press found by address (see reloadEntry): the press
  // was handled, and a change of address since is one a script made.
  static #isLoadFromHistory() {
    if ($.#isNotedReload) {
      return false;
    }

    const type = $.#navigationTiming()?.type;

    return type === "reload" || type === "back_forward";
  }

  // Whether the document was loaded for an entry the tab already had, by a reload or by Back or
  // Forward, rather than by a navigation, which makes a new entry or replaces one. A replacement,
  // as location.replace makes, keeps the entry's key, and even its path when only the query string
  // changes, but its document is another page, so it takes no id listed for the entry (see
  // untaggedEntries). Where the browser keeps no record of how the document was loaded, it is
  // taken for a navigation.
  static #isLoadOfExistingEntry() {
    const type = $.#navigationTiming()?.type;

    return type === "reload" || type === "back_forward";
  }

  // Whether the browser's move off the document's own entry, one no popstate was recorded for, was
  // a Back or Forward press rather than an entry a script pushed, which is left to the script (see
  // takeOverPopstates). Only on the loads that come with entries the earlier page pushed. Where the
  // browser has the Navigation API, an entry before the document's own is a Back press, and one
  // after it that isn't the last a Forward press, since a push drops the entries after the one it
  // is made from. The last entry is a Forward press only when its state is an id Hologram made.
  // Elsewhere the address has changed (see #findDocumentEntry), which is all that is known.
  static #isMissedPress() {
    if (!$.#isLoadFromHistory()) {
      return false;
    }

    const navigation = globalThis.navigation;

    if (!navigation?.activation) {
      return true;
    }

    const currentIndex = navigation.currentEntry.index;

    if (currentIndex < navigation.activation.entry.index) {
      return true;
    }

    if (currentIndex < navigation.entries().length - 1) {
      return true;
    }

    return $.#isHologramHistoryId(history.state);
  }

  // Whether the browser is still on the entry a popstate the shell recorded went to: by key where
  // the browser gives one, which replaceState keeps, else by address.
  static #isOnRecordedEntry(recordedPopstate) {
    return recordedPopstate.key !== null
      ? globalThis.navigation?.currentEntry?.key === recordedPopstate.key
      : window.location.href === recordedPopstate.href;
  }

  // Whether two addresses differ in their fragment at most.
  static #isSameDocumentAddress(url, otherUrl) {
    const address = new URL(url);
    const otherAddress = new URL(otherUrl);

    address.hash = "";
    otherAddress.hash = "";

    return address.href === otherAddress.href;
  }

  // The browser's record of how the document was loaded, or undefined where it keeps none.
  static #navigationTiming() {
    return "getEntriesByType" in performance
      ? performance.getEntriesByType("navigation")[0]
      : undefined;
  }

  // Reads the list of entries the tab left untagged (see untaggedEntries) from session storage
  // again when it may have changed there (see untaggedEntriesMayBeStale), before the list is used.
  // A failed read keeps the list in memory, which a same-document return can still use. So does a
  // failed last write: the storage then lacks this document's own changes, which a read would
  // lose, and a change another document made in the meantime is the one lost instead.
  static #refreshUntaggedEntries() {
    if (!$.untaggedEntriesMayBeStale) {
      return;
    }

    $.untaggedEntriesMayBeStale = false;

    if ($.#hasUntaggedEntriesWriteFailed) {
      return;
    }

    try {
      const untaggedEntries = JSON.parse(
        sessionStorage.getItem($.#UNTAGGED_ENTRIES_KEY) ?? "{}",
      );

      $.untaggedEntries = new Map(Object.entries(untaggedEntries));
    } catch {
      // The list in memory stays.
    }
  }

  // Takes the note an earlier document left when it reloaded for a press found by address (see
  // reloadEntry): whether this document's load is that reload. The note counts for the next
  // document that starts in the tab, and only when that document was reloaded. Its address isn't
  // checked, since a redirect can load the reload from another one. A note left by a reload that
  // never loaded, as when the visitor stopped it, counts for the next reload, which then isn't
  // checked for a press made before the shell ran.
  static #takeReloadNote() {
    let note;

    try {
      note = sessionStorage.getItem($.#RELOAD_NOTE_KEY);

      if (note !== null) {
        sessionStorage.removeItem($.#RELOAD_NOTE_KEY);
      }
    } catch {
      return false;
    }

    return note !== null && $.#navigationTiming()?.type === "reload";
  }

  // Writes the list of entries the tab left untagged through to session storage (see
  // untaggedEntries).
  static #writeUntaggedEntries() {
    try {
      if ($.untaggedEntries.size === 0) {
        sessionStorage.removeItem($.#UNTAGGED_ENTRIES_KEY);
      } else {
        sessionStorage.setItem(
          $.#UNTAGGED_ENTRIES_KEY,
          JSON.stringify(Object.fromEntries($.untaggedEntries)),
        );
      }

      $.#hasUntaggedEntriesWriteFailed = false;
    } catch (error) {
      $.#hasUntaggedEntriesWriteFailed = true;
      console.error("Failed to save the untagged history entries:", error);
    }
  }
}

const $ = BackForward;
