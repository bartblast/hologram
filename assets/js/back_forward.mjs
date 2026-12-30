"use strict";

import ActionScheduler from "./action_scheduler.mjs";
import App from "./app.mjs";
import AwaitedReplies from "./awaited_replies.mjs";
import AwaitingActions from "./awaiting_actions.mjs";
import BootData from "./boot_data.mjs";
import BootState from "./boot_state.mjs";
import BrowserLocation from "./browser_location.mjs";
import Client from "./client.mjs";
import ComponentRegistry from "./component_registry.mjs";
import Deserializer from "./deserializer.mjs";
import EtsStorage from "./ets_storage.mjs";
import Hologram from "./hologram.mjs";
import IdentityTracker from "./identity_tracker.mjs";
import InitialScripts from "./initial_scripts.mjs";
import Interpreter from "./interpreter.mjs";
import LiveReload from "./live_reload.mjs";
import MountData from "./mount_data.mjs";
import MountGate from "./mount_gate.mjs";
import MountedPage from "./mounted_page.mjs";
import Navigation from "./navigation.mjs";
import PageCode from "./page_code.mjs";
import PageEpochs from "./page_epochs.mjs";
import PageFailureNotice from "./page_failure_notice.mjs";
import PageMount from "./page_mount.mjs";
import PageRender from "./page_render.mjs";
import PageSnapshots from "./page_snapshots.mjs";
import PageTransition from "./page_transition.mjs";
import PageUser from "./page_user.mjs";
import PendingActions from "./pending_actions.mjs";
import ScriptRegistry from "./script_registry.mjs";
import Utils from "./utils.mjs";

export default class BackForward {
  // Starts every history entry id Hologram makes (see newHistoryId).
  static #HISTORY_ID_PREFIX = "hologram-";

  static #HISTORY_RELOAD_STORAGE_KEY = "hologram_history_reload";

  // The session storage key of the note a document leaves when it reloads for a press found by
  // address (see #reloadEntry).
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
  // handlePopstateEvent). Read from the browser rather than built from the route, so
  // that the two compare whatever the path's encoding.
  static pagePath = null;

  // Made public to make tests easier
  // The path and query string the page on screen stands under, with no fragment. The page is saved
  // under it when the address bar shows another entry's already (see isPageAtLocation).
  static pageUrl = null;

  // The epoch of the last page whose snapshot waited for the page's bundle to be restored, or null.
  // While it is the latest epoch, a bundle that can't be fetched isn't fetched again in place (see
  // PageCode.handleScriptFailure): the page being left is still on screen, so the entry is loaded
  // afresh instead. The next page moves the epoch on, so it needs no clearing.
  static restoreEpoch = null;

  // Made public to make tests easier
  //
  // The entries a document left untagged with the id its page was given, since the browser had
  // left them before the runtime started (see initHistoryId), by the entry's key: the page's id and
  // the entry's address (see #entryAddress). The entry is tagged with the id once the browser
  // returns to it, in this document or a later one (see handlePopstateEvent and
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

  // Moved only by a popstate, since only a popstate changes the entry the browser is on. The latest
  // one is the one whose page the tab should end up showing.
  static #popstateCount = 0;

  // The popstates whose handler has not advanced the epoch yet. Until it does, the browser is on
  // the entry it went to while the history id still names the page being left, and nothing else
  // says a navigation is under way (see #isNavigationUnderWay).
  static #popstatesDeciding = 0;

  // What the stored copy of the page last saved or restored has of the actions the page waits for:
  // the entries of its scheduled ones (see PendingActions), of the ones it awaits (see
  // AwaitingActions) and of the commands whose reply can still bring one (see AwaitedReplies). With
  // the page's list of scheduled actions, which tells the page, and the scroll position the copy was
  // saved with, null for a restored page. Null until a page is saved or restored.
  static #savedActions = null;

  // For each snapshot restore in flight, the chunks it waits for (see #loadSnapshotChunks).
  static #restoresInFlight = new Set();

  static entryUrl() {
    return `${window.location.pathname}${window.location.search}`;
  }

  // The snapshot saved for the history entry the document was loaded for, or null. It is looked up
  // only for Back and Forward, which includes the reload a document makes for a Back or Forward it
  // can't show itself (see #reloadEntry). Whether it can be restored is checked when it is about to
  // be (see restoreStartSnapshot).
  //
  // Any other load that finds the entry's id renders what the server has just sent: a reload, or
  // a link or location.assign() to the URL the tab already shows, which Chrome makes a load of the
  // same entry with its state kept.
  //
  // The snapshot is the one found under the URL the document was loaded under (see
  // PageSnapshots.get). A Back or Forward load the server redirected has none to restore: in Chrome
  // and Firefox it carries no id to look one up under.
  static async findDocumentSnapshot(documentEntry) {
    const isFromHistory =
      $.wasReloadedForHistoryEntry() || $.isBackForwardLoad();

    if ($.historyId === null || !isFromHistory) {
      return null;
    }

    return PageSnapshots.get($.historyId, documentEntry.address);
  }

  // Made public to make tests easier
  static async handlePopstateEvent(event) {
    const wasPageAtLocation = $.isPageAtLocation;

    // Before anything else: the browser is on the entry already, and the page on screen is the one
    // being left until this decides otherwise.
    $.isPageAtLocation = false;
    $.isPopstateComing = false;

    // Read before anything is awaited: the browser can be on another entry by then.
    const entryKey = globalThis.navigation?.currentEntry?.key ?? null;
    const entryHref = window.location.href;
    const entryState = history.state;
    const untaggedEntry = $.#findUntaggedEntry(
      entryKey,
      $.#entryAddress(entryHref),
    );

    // Back or Forward before the first render waits for it: the first render matches the page's
    // own render against the page the server sent, and a page mounted before it would be matched
    // instead. The popstate then carries on as one on a running page. When the start failed the
    // page may never render, so the browser loads the entry it is on afresh, which is a normal
    // load and can't come back here (see #reloadEntry).
    const bootState =
      BootState.state === "pending"
        ? await BootState.whenSettled()
        : BootState.state;

    // The document is still there until the reload goes through, and a script of its own fetched
    // again meanwhile would mount its page under this entry. So the page is given up: a mount that
    // waits is forgotten, and the epoch recorded dead keeps the start from mounting it after this
    // (see PageMount.mountDocument) and its scripts from being fetched again. Not when
    // the page is mounting already, a later fetch having got the script, and only its first render
    // is to come: the page is then left like any running one, and keeps its actions.
    //
    // The browser has gone back or forward, which takes over from a page still on its way, like the
    // one of a link clicked before (see Navigation.count).
    if (bootState === "failed") {
      Navigation.begin();

      if (!PageMount.isMounting) {
        MountGate.cancel();
        PageEpochs.markDead(PageEpochs.latest());
        ActionScheduler.giveUpPendingJsInterop();
      }

      $.#reloadEntry(event.isFoundByAddress);

      return;
    }

    // App code can push an entry while the popstate waits, or the browser can move on to another
    // one. The entry this popstate went to is then no longer the one on screen, so its copy isn't
    // restored under another entry's address. Told by key where the browser gives one, since app
    // code can replace the entry, keeping its key, and that is handled below. Without keys, by the
    // address.
    if (
      entryKey !== null
        ? globalThis.navigation.currentEntry.key !== entryKey
        : window.location.href !== entryHref
    ) {
      return;
    }

    // The URL of the entry the browser went to, which app code can have replaced while the popstate
    // waited. Read before anything else is awaited, after which the address bar can show another one.
    const entryUrl = $.entryUrl();

    // The browser has gone back or forward, which takes over from a page still on its way, waiting
    // for its frame or a redirect's hop. Counted before the early returns below too: a Back between
    // #fragments of the page on screen is still what the visitor did last.
    const navigation = Navigation.begin();

    // The id of the entry the browser went to. An entry a document left untagged (see
    // untaggedEntries) is tagged with the id its page was given, as one more of the
    // page's entries, and the copy under that id is restored as usual. Never with the history id,
    // which is that of whichever page is on screen then. Only while the browser is still on the
    // entry, else the entry stays listed for the next return.
    //
    // The entry was looked up before the wait for the first render, and app code can replace it in
    // the meantime, keeping its key for another page or giving it a state of its own. The entry is
    // then dropped as #findUntaggedEntry drops it, and its id is read from the entry
    // as it is now, not from the event. The same goes for any entry whose address or state app
    // code replaced during the wait.
    let historyEntryId = event.state;

    if (
      untaggedEntry !== null &&
      globalThis.navigation.currentEntry.key === entryKey
    ) {
      if (
        $.#entryAddress(window.location.href) === untaggedEntry.address &&
        history.state === entryState
      ) {
        historyEntryId = untaggedEntry.pageId;
        history.replaceState(historyEntryId, null);
      } else {
        historyEntryId = history.state;
      }

      $.#removeUntaggedEntry(entryKey);
    } else if (
      window.location.href !== entryHref ||
      history.state !== entryState
    ) {
      historyEntryId = history.state;
    }

    // The browser fires popstate for a jump to a #fragment too, with the entry it made for it and
    // gave no id. Such an entry shows the page on screen, so it takes that page's id, and Back or
    // Forward between it and its page's other entries then names the page on screen as well. The
    // page stays as it is, and the browser scrolls. Not while a navigation is under way: the
    // page on screen is then giving way to another, whose id the history id does not hold yet.
    //
    // App code can push entries with no state too, for a query string of its own (a tab, a filter)
    // and with handling of its own, so an entry with no state under the page's path is left to it
    // the same way, and the page keeps its params. Hologram reads the query params a page declares,
    // so app code that pushes such entries should use names the page doesn't declare. One under
    // another path is another page's, and takes the path below, where it is reloaded, since
    // nothing was saved for it. So does one made while the page on screen had not followed the
    // browser to another page's entry, a navigation having taken over from that popstate: the entry
    // is under that other page's URL, even where the two share a path.
    //
    // A page with no id (see initHistoryId) has none to give, and the entry stays as
    // it is.
    if (!$.#isNavigationUnderWay()) {
      if (
        historyEntryId === null &&
        wasPageAtLocation &&
        window.location.pathname === $.pagePath
      ) {
        if ($.historyId !== null) {
          history.replaceState($.historyId, null);
        }

        $.markPageAtLocation();
        return;
      }

      if ($.historyId !== null && historyEntryId === $.historyId) {
        $.markPageAtLocation();
        return;
      }
    }

    // The entry's page is loaded afresh, as any page is in a tab the server stopped (see
    // Navigation.loadAfresh). The browser shows the entry's URL already. The load waits for what the
    // visitor wrote to be saved, and a page still waiting for its scripts mustn't mount under this
    // entry meanwhile.
    if (Navigation.isStopped()) {
      MountGate.cancel();
      MountGate.require([]);

      return Navigation.loadAfresh(navigation, null);
    }

    // The same boundary as PageTransition.show, on the history's side of it. It cannot wait for
    // the restore below, which a popstate carrying no snapshot skips.
    PageTransition.disarmLeftPage();

    let pageSnapshot, refusal;

    $.#popstatesDeciding += 1;

    const popstate = ++$.#popstateCount;

    const isOvertaken = () =>
      popstate !== $.#popstateCount || Navigation.isTakenOver(navigation);

    try {
      await $.savePageSnapshot();

      // An entry with no id is not one Hologram saved a page under.
      pageSnapshot =
        historyEntryId === null
          ? null
          : await PageSnapshots.get(historyEntryId, entryUrl);

      // Asked before anything of the page being left is given up.
      refusal =
        pageSnapshot === null
          ? null
          : await $.#refusalOfFound(pageSnapshot, entryUrl);

      // The reads above can finish in any order, and the browser is on a later popstate's entry. Or
      // a navigation started while they ran, a Link clicked on the page still on screen, say, and
      // that is what the visitor did last.
      if (isOvertaken()) {
        return;
      }

      // The page being left was still running while the snapshot was read. Not waited for, as in
      // Navigation's frame.
      $.savePageAgainIfActionsChanged();

      // What the registry answers for is about to change either way: a restore swaps it for the
      // snapshot's, a snapshot that cannot be restored gives way to the page the server renders,
      // and with no snapshot the document is loaded afresh. So the epoch advances here -
      // otherwise an action armed before this point would settle against state that has been
      // replaced underneath it.
      PageEpochs.beginInRegistry();
      PageUser.noteMountEpochStart(PageEpochs.registryEpoch);
      Client.abortBinding();

      // A mount still waiting belongs to the page being left, and nothing is put in its place until
      // the snapshot's chunks are in. Given up here, before the paths below that load the document
      // afresh: that page's script would otherwise count as one the new epoch waits for, be fetched
      // again when it fails (see PageCode.handleScriptFailure), and mount the page under this entry.
      MountGate.cancel();
      MountGate.require([]);
    } finally {
      $.#popstatesDeciding -= 1;
    }

    // The server can have stopped serving the tab while the snapshot was read (see the check
    // above).
    if (Navigation.isStopped()) {
      return Navigation.loadAfresh(navigation, null);
    }

    // The epoch of the navigation this popstate opened. What follows waits, for the snapshot's
    // chunks and for the server, and a later navigation may supersede this one before either
    // answers - neither the answer nor the failure of a superseded wait says anything about the
    // navigation now in flight. That includes a Link clicked meanwhile, which moves no epoch: the
    // browser loads its page (see PagePrefetch.load).
    const epoch = PageEpochs.registryEpoch;
    const isSuperseded = () => PageEpochs.latest() !== epoch || isOvertaken();

    const giveWay = (refusal) =>
      $.#giveWay(refusal, historyEntryId, epoch, navigation);

    if (refusal !== null) {
      return giveWay(refusal);
    }

    // Every entry the tab has left with a known id has a snapshot, saved as it was left, in memory
    // or, for an entry a document before a reload left, in storage, unless it was left before its
    // page mounted: what was on screen then was the page left before it. So one with none is an
    // entry whose snapshot could not be read back, one that was left with no id known or before its
    // page mounted, or one that app code made or put under another URL, for which the page was not
    // saved. Nothing else describes its page, and the state the document was loaded with belongs to
    // whichever page and user the tab started out with, so the browser loads the entry afresh (see
    // #reloadEntry).
    if (pageSnapshot === null) {
      $.#reloadEntry(event.isFoundByAddress);

      return;
    }

    const pageModule = pageSnapshot.pageModule;

    // The page's bundle failed to load, so the snapshot can't be restored in this document, and the
    // page being left can't stay on screen: it runs no actions any more. The entry is loaded again
    // rather than its page asked for, since the snapshot is still good and the next document can
    // restore it (see #reloadEntry).
    const reloadAfterBundleFailure = async () => {
      // The mount that would have closed this transition is never going to run.
      PageEpochs.markDead(epoch);
      ActionScheduler.giveUpPendingJsInterop();

      if (await Navigation.waitToRecover(navigation)) {
        $.#reloadEntry(event.isFoundByAddress);
      }
    };

    // Goes on with the restore after a wait, unless what happened meanwhile is against it.
    const proceedUnlessRefused = (pageBundleDigests, proceed) => {
      // A later navigation took over meanwhile.
      if (isSuperseded()) {
        return;
      }

      if (ScriptRegistry.hasFailed(pageBundleDigests)) {
        return reloadAfterBundleFailure();
      }

      // The server can have stopped serving the tab (see the check before the snapshot was read).
      if (Navigation.isStopped()) {
        return Navigation.loadAfresh(navigation, null);
      }

      // App code can have changed the entry's URL, and a command's reply that was in flight can
      // have changed the identity.
      const refusal = $.#refusalOf(pageSnapshot, {
        isDocumentLoad: false,
        pageDigest: LiveReload.heldPageDigest(pageModule),
        url: entryUrl,
      });

      return refusal === null ? proceed() : giveWay(refusal);
    };

    // Closes the transition. A snapshot is restored only once its chunks and the page's bundle are
    // in, so that one that cannot be restored leaves the tab as it was, and the entry's page is
    // asked for instead. Nothing is waited for between the last check and the mount. The chunks are
    // asked for only once the snapshot has passed every check of its code: an old snapshot's chunks
    // can still come from the HTTP cache, and loaded they would define old struct code over the
    // current one.
    const mount = async (
      isPageModuleRegistered,
      pageBundleDigests,
      snapshotChunksLoaded,
    ) => {
      const loaded = await snapshotChunksLoaded;

      // Checked before the bundle is waited for too, so that a snapshot that is refused by now
      // gives way at once, whatever the bundle does.
      return proceedUnlessRefused(pageBundleDigests, async () => {
        // Without its chunks the snapshot gives way at once too.
        if (!loaded) {
          return giveWay("chunks");
        }

        await $.#waitForScripts(pageBundleDigests);

        return proceedUnlessRefused(pageBundleDigests, () => {
          // The history id stays the page being left's until the registry holds the page of the
          // entry the browser went to, which the restore below puts there in the same frame: a
          // snapshot saved meanwhile is of the page still on screen, and belongs under that page's
          // entry.
          $.historyId = historyEntryId;
          $.pagePath = window.location.pathname;
          $.markPageAtLocation();

          // What the document's scripts dispatched before its first mount was for its own page.
          // Emptied in the shim's array too, which the init may have yet to take over.
          ActionScheduler.dropPendingJsInterop();
          globalThis.Hologram._pendingJsInteropActions?.splice(0);

          // The page left is still on screen, and is given up, so the browser loads the entry. The
          // mount does the same when it raises (see PageMount.mountWhenReady).
          try {
            $.#restore(pageSnapshot);
          } catch (error) {
            // The registry can hold parts of both pages now, which mustn't be saved under the entry
            // (see savePageSnapshot).
            PageTransition.isPageOnItsWay = true;

            PageFailureNotice.show();
            Navigation.recoverEntry(navigation);

            throw error;
          }

          PageMount.mountWhenReady(isPageModuleRegistered);
        });
      });
    };

    // Whether or not the tab holds the page's code, a live reload of it before the mount reloads
    // the tab (see LiveReload.handleReload()).
    PageTransition.beginLoading(pageModule);

    if (PageCode.isPageModuleRegistered(pageModule)) {
      MountGate.require([]);

      return mount(true, [], $.#loadSnapshotChunks(pageSnapshot));
    }

    // Whether the failure callback ran through: the request's promise reports the same failure.
    let hasFailed = false;

    try {
      await Client.fetchPageDigest(
        pageModule,
        (pageDigest) => {
          // The scripts required and the mount waiting are the later navigation's by now.
          if (isSuperseded()) {
            return null;
          }

          // The server can have stopped serving the tab while it was asked (see the check before
          // the snapshot was read).
          if (Navigation.isStopped()) {
            return Navigation.loadAfresh(navigation, null);
          }

          // The snapshot can have been taken with another bundle of the page than the one the
          // server serves it under now, and the URL and the identity can have changed while the
          // server was asked. The bundle of a refused snapshot is not asked for: the page the
          // server renders brings its own.
          const refusal = $.#refusalOf(pageSnapshot, {
            isDocumentLoad: false,
            pageDigest: pageDigest,
            url: entryUrl,
          });

          if (refusal !== null) {
            return giveWay(refusal);
          }

          // Asked for before the bundle, so that both load together.
          const snapshotChunksLoaded = $.#loadSnapshotChunks(pageSnapshot);

          LiveReload.recordPageBundle(pageModule, pageDigest);

          $.restoreEpoch = epoch;
          MountGate.require([pageDigest]);
          PageCode.requestPageBundle(pageModule, pageDigest);

          return mount(false, [pageDigest], snapshotChunksLoaded);
        },
        // The server didn't name the page's bundle: the socket is down, the answer timed out, or
        // the lookup failed, the page being one a deploy removed or renamed, which closes the
        // socket. Nothing says the snapshot can be restored, so the entry is loaded afresh, the way
        // a snapshot that cannot be read back is.
        () => {
          // When superseded, the scripts required and the mount waiting are the later navigation's.
          if (!isSuperseded()) {
            Navigation.recoverEntry(navigation);
          }

          // Last, so that a throw from this callback itself still surfaces: with the socket down,
          // the request calls it inside its promise's executor, which turns the throw into the
          // promise's failure.
          hasFailed = true;
        },
      );
    } catch (error) {
      if (!hasFailed) {
        throw error;
      }
    }
  }

  // Made public to make tests easier
  //
  // Gives the document's page its history id, from the entry the document was loaded for (see
  // takeOverPopstates).
  static initHistoryId(documentEntry) {
    const untaggedEntry = $.#isLoadOfExistingEntry()
      ? $.#findUntaggedEntry(documentEntry.key, documentEntry.address)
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
        $.#removeUntaggedEntry(documentEntry.key);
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

  // Whether the browser is on the entry of another page than the one on screen, which it shows once
  // that entry's popstate is handled. An entry whose state isn't an id Hologram made can be the
  // page's own, since app code can push one, so it isn't taken for another page's.
  static isOnOtherPageEntry() {
    return (
      $.#isHologramHistoryId(history.state) && history.state !== $.historyId
    );
  }

  // Whether a snapshot restore in flight waits for the chunk with the given digest.
  static isRestoreWaitingFor(digest) {
    return Array.from($.#restoresInFlight).some((digests) =>
      digests.includes(digest),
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
        $.#refreshPageUrl();
      }
    });
  }

  // Notes that the list of entries the tab left untagged can go stale (see
  // untaggedEntriesMayBeStale) when the page is left, for good or into the browser's back/forward
  // cache, where other documents of the tab can change the list. The page is also saved again when
  // the actions or replies it waits for changed since it was last saved or restored, as it goes on
  // running after beforeunload until the next document's response arrives. Some browsers don't fire
  // beforeunload, so a page this document has neither saved nor restored is saved here too: a copy
  // stored before a reload could otherwise run its actions again. The ETS tables are saved along with
  // it, as on beforeunload, since the actions that ran can have changed them too.
  //
  // Where beforeunload hasn't fired, nothing tells when the visitor started to leave, so a command
  // that failed long ago can have failed because of that, and none is dropped.
  static listenForPagehide() {
    window.addEventListener("pagehide", () => {
      $.untaggedEntriesMayBeStale = true;

      const isPageRecorded =
        $.#savedActions?.list ===
        PendingActions.list(PageEpochs.componentsEpoch);

      if (!isPageRecorded || $.#haveActionsChanged()) {
        $.savePageSnapshot(true, null, AwaitedReplies.beforeunloadAt === null);

        if (EtsStorage.isRestored) {
          EtsStorage.save();
        }
      }
    });
  }

  // Shows the page of the history entry the browser went to as the server renders it now, when the
  // entry's snapshot cannot be restored. The page is asked for the way a navigation asks for one,
  // and goes into the entry that exists already. Nothing of the tab is given up for it: the
  // runtime, the realtime stream and the instance id stay.
  //
  // The fetch is a round trip, and a navigation the visitor began meanwhile takes over from it even
  // before its own page has arrived to move the epoch on: a click on a link, or a page an action
  // put.
  //
  // A page asked for again in place of one that was fetched already goes on with that one's
  // navigation, and is given its claim (see SubscriptionReceiptRegistry.claim).
  static async loadHistoryEntryPage(
    historyEntryId,
    epoch,
    navigation,
    previousClaim = null,
  ) {
    const isSuperseded = () =>
      PageEpochs.latest() !== epoch || Navigation.isTakenOver(navigation);

    // A mount still waiting belongs to a navigation this one supersedes.
    MountGate.cancel();
    MountGate.require([]);

    // A document that hasn't rendered has no tree to patch a fetched page onto, and its memory can
    // already hold rows of the user the snapshot was for. The server renders the entry afresh.
    if (PageRender.virtualDocument === null) {
      BrowserLocation.reload();
      return;
    }

    // What the browser shows for the entry already, query string and fragment included. For an error
    // page's entry it is the URL of the page requested in the first place, whose middleware then runs
    // again.
    const {hash, pathname, search} = window.location;
    const pagePath = `${pathname}${search}${hash}`;

    try {
      await Client.fetchPage(
        (payload) =>
          // The page on its way is a later navigation's by now.
          isSuperseded()
            ? Navigation.releaseClaimOf(payload)
            : Navigation.loadNewPage(pagePath, payload, 0, historyEntryId),
        // Reloaded rather than replaced with the path: the address bar shows the entry's URL
        // already, and a replace to it is a jump within the document when it has a fragment.
        () => {
          if (isSuperseded()) {
            return;
          }

          Navigation.loadAfresh(navigation, null);
        },
        {isTakenOver: isSuperseded, pagePath, previousClaim},
      );
    } catch (error) {
      if (!isSuperseded()) {
        Navigation.recoverEntry(navigation);
      }

      throw error;
    }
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

  // Made public to make tests easier
  //
  // Reloads the document into the entry the tab is on, for a Back or Forward the runtime can't carry
  // out (see #reloadEntry). The browser records this as a plain reload, which renders the page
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

    BrowserLocation.reload();
  }

  // The snapshots in memory a Back or Forward in this document would restore the page of the given
  // epoch from, with the actions it waits for, going by what the document knows now: not one of a
  // page that live reload rebuilt since, for one. The server can still name another bundle of the
  // page when it's asked.
  static restorableSnapshots(epoch) {
    return PageSnapshots.holding(PendingActions.list(epoch)).filter(
      (pageSnapshot) =>
        $.#refusalOf(pageSnapshot, {
          isDocumentLoad: false,
          pageDigest: LiveReload.heldPageDigest(pageSnapshot.pageModule),
          url: null,
        }) === null &&
        !LiveReload.holdsOldPageBundle(
          pageSnapshot.pageModule,
          pageSnapshot.pageDigest,
        ),
    );
  }

  // Made public to make tests easier
  //
  // Restores the given snapshot into the document it was found for, before the document's mount.
  static restoreDocumentSnapshot(pageSnapshot) {
    PageEpochs.beginInRegistry();

    // The mount after a restore reads no mount data, which is where a page's bundle digest is
    // recorded, so this document's is recorded here: the snapshot it saves on leaving is stamped
    // with it.
    LiveReload.recordPageBundle(
      pageSnapshot.pageModule,
      globalThis.Hologram.initialPageDigest,
    );

    $.#restore(pageSnapshot);
  }

  // Made public to make tests easier
  //
  // Restores the snapshot found for the document (see findDocumentSnapshot), when there is one and
  // it can be restored (see #refusalOf). Otherwise the page mounts from the state the server has
  // just rendered, which the document carries.
  //
  // A snapshot can need more chunks than the server rendered the page with. It is restored once
  // they are in, and passed over when one cannot be had. It is checked before they are asked for:
  // an old snapshot's chunks can still come from the HTTP cache, and loaded they would define old
  // struct code over the current one. And again once they and the document's own scripts, which the
  // mount needs, are in, since the identity and the URL can have changed while they loaded. Nothing
  // is waited for between that check and the mount. Only then is the URL asked about: until then a
  // Back or Forward that makes it not count can still come.
  //
  // While one of the document's own scripts stands failed, nothing is restored. When the script
  // couldn't be fetched, the page mounts from the served state once a later fetch gets it, and
  // otherwise its mount never comes (see PageCode.handleScriptFailure). The epoch the script is
  // fetched again for, or that is recorded dead, is the one the start has, which a restore would
  // move past. Checked before the chunks are asked for, so that a chunk of the document's that
  // failed is not fetched for the snapshot, and after the waits, for a script that failed during
  // them. One that failed during them and was fetched again by their end is in like any other, and
  // the snapshot is restored. Not when a Back or Forward gave the document's page up meanwhile (see
  // handlePopstateEvent): the epoch is dead then, and a restore would begin a live one.
  static async restoreStartSnapshot(pageSnapshot) {
    const hasStartFailed = () =>
      PageEpochs.isLeft(PageEpochs.latest()) ||
      ScriptRegistry.hasFailed(InitialScripts.digests());

    const isRefused = (url) =>
      $.#refusalOf(pageSnapshot, {
        isDocumentLoad: true,
        pageDigest: globalThis.Hologram.initialPageDigest,
        url: url,
      }) !== null;

    if (pageSnapshot === null || hasStartFailed() || isRefused(null)) {
      return;
    }

    if (!(await $.#loadSnapshotChunks(pageSnapshot))) {
      return;
    }

    await $.#waitForScripts(InitialScripts.digests());

    if (!hasStartFailed() && !isRefused(pageSnapshot.url)) {
      $.restoreDocumentSnapshot(pageSnapshot);
    }
  }

  // Saves the page on screen again when the actions it waits for, the scheduled ones or the ones it
  // awaits, or the replies it waits for changed since it was saved, as it goes on running until it is
  // left. The snapshot in memory shares the page's lists, but the stored copy doesn't: one that still
  // names a scheduled action that has run would have another document run it again, and one that
  // lacks an action scheduled since would lose it. One that still names an awaited action that has
  // finished would be refused there for nothing, and one that lacks an action awaited since would be
  // restored without its result (see #refusalOf). The same goes for a reply. The scroll position
  // stays the one saved before, since on Back or Forward the browser can have scrolled to the
  // position of the entry it went to by now.
  static async savePageAgainIfActionsChanged() {
    if ($.#haveActionsChanged()) {
      await $.savePageSnapshot(false, $.#savedActions.scrollPosition);
    }
  }

  // Saves the page on screen under its history entry's id and the URL it stands under. That is the
  // address bar's URL while the page is at it, which app code can have changed without a popstate.
  // Otherwise the address bar shows the URL of the entry the browser went to, which is another
  // page's, and the page is saved under its own (see pageUrl). The scroll position is the given one,
  // or the document's of now when none is given. The commands that failed too long ago to count as
  // waiting for their reply (see AwaitedReplies.dropOldFailures) are dropped, unless told not to.
  static async savePageSnapshot(
    forceSync = false,
    savedScrollPosition = null,
    keepsOldFailures = false,
  ) {
    const {
      pageModule,
      pageParams,
      requestedPage,
      scrollPosition: awaitedScrollPosition,
    } = MountedPage.state();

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
    if (PageTransition.isPageOnItsWay) {
      return;
    }

    // The page raised while it was put in place, and Back or Forward would show what it left as a
    // working page. With no snapshot saved the entry is loaded afresh, and an older, whole one stays.
    if (PageMount.hasFailed) {
      return;
    }

    $.#refreshPageUrl();

    ActionScheduler.refreshPendingActions(PageEpochs.componentsEpoch);

    if (!keepsOldFailures) {
      AwaitedReplies.dropOldFailures(PageEpochs.componentsEpoch);
    }

    const awaitedReplies = AwaitedReplies.list(PageEpochs.componentsEpoch);
    const awaitingActions = AwaitingActions.list(PageEpochs.componentsEpoch);
    const pendingActions = PendingActions.list(PageEpochs.componentsEpoch);

    // A restored page is scrolled to its own position in the frame of its first render. Until then
    // the document still holds the left page's.
    const scrollPosition = awaitedScrollPosition ??
      savedScrollPosition ?? [window.scrollX, window.scrollY];

    $.#savedActions = {
      awaitingEntries: [...awaitingActions],
      list: pendingActions,
      pendingEntries: [...pendingActions],
      replyEntries: [...awaitedReplies],
      scrollPosition: scrollPosition,
    };

    const pageSnapshot = {
      // The commands whose reply the page still waits for, by reference like the scheduled actions
      // below.
      awaitedReplies: awaitedReplies,
      // The asynchronous actions the page still awaits, by reference like the scheduled ones below.
      awaitingActions: awaitingActions,
      // The server's numbers the page is showing, which a document loaded later has no other way
      // to get back (see DataLayer.restoreCounts).
      carriedCounts: Hologram.dataLayer?.pageCounts() ?? [],
      // Every chunk the tab has loaded, not only the ones this page's state needs: which of them
      // the state needs is not known here, and a chunk too many costs a restore one cached fetch.
      chunkDigests: PageCode.loadedChunkDigests(),
      // The digest of every chunk file of the build the document was served from (see
      // Hologram.Assets.ChunkRegistry), so that struct code from another build passes it over.
      chunksDigest: PageCode.chunksDigest(),
      componentRegistryEntries: ComponentRegistry.entries,
      dataModelBundleDigest: PageCode.dataModelBundleDigest(),
      // The identity the page's state was produced for. The snapshot is restored only for it: in
      // this document while the period lasts, in another when the tag matches (see
      // #isSnapshotOfCurrentIdentity).
      identityPeriod: PageUser.identityPeriod,
      identityTag: IdentityTracker.tagFor(PageUser.identityPeriod),
      instanceId: App.instanceId,
      instanceToken: App.instanceToken,
      // What the fields reading lazy types last showed, for the page to show again when it is
      // restored (see DataLayer.restoreAnswers).
      lazyAnswers: Hologram.dataLayer?.pageAnswers() ?? [],
      pageDigest: LiveReload.heldPageDigest(pageModule),
      pageModule: pageModule,
      pageParams: pageParams,
      // The scheduled actions the page still waits for. Those of the page whose components the
      // registry holds, since a restore waiting for its page has moved the registry's epoch on. By
      // reference, like the registry's entries: actions still run between the save and the moment
      // the page is left.
      pendingActions: pendingActions,
      requestedPage: requestedPage,
      runtimeDigest: PageCode.runtimeDigest(),
      scrollPosition: scrollPosition,
      subscriptionReceipts: Array.from(
        App.subscriptionReceiptRegistry.entries.entries(),
      ),
      // A document that restores the page numbers its requests on from here (see
      // Client.switchNumber).
      switchNumber: Client.switchNumber,
      url: $.pageUrl,
    };

    await PageSnapshots.put($.historyId, $.pageUrl, pageSnapshot, forceSync);
  }

  // Stores the given snapshots in memory again, after what their page waits for changed: an action
  // was added to the list they hold, or the reply to a command came, with an action or none. The
  // state they share with the page can have changed since they were saved too, as the page went on
  // running until it was left, so they get every chunk loaded by now, not only an action's. Those
  // include the ones each had: its page ran in this document, with all of them loaded.
  static storeAgain(pageSnapshots) {
    for (const pageSnapshot of pageSnapshots) {
      pageSnapshot.chunkDigests = PageCode.loadedChunkDigests();
      PageSnapshots.putAgain(pageSnapshot);
    }
  }

  // Takes over the popstates from the shell (see Hologram.UI.Runtime), once the runtime listens for
  // them, and returns the history entry the document was loaded for: its key where the browser has
  // the Navigation API (null elsewhere), its pathname, its state (its id, null when not known),
  // whether the browser left it before the runtime listened, and whether that move is handled as a
  // Back or Forward. Going between the entries the earlier page pushed fires popstate in a document
  // loaded from history too, which can happen before the runtime listens. The document starts as
  // the page of its own entry, and a move the browser made since is then handled like a popstate
  // that comes before the first render (see handlePopstateEvent). A recorded popstate is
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
      $.handlePopstateEvent({...recordedPopstate, state: history.state});
    } else if ($.#isMissedPress()) {
      // Without the Navigation API the press was found by address, and a page loaded for it with
      // nothing saved is reloaded with a note the next document skips the check for (see
      // #reloadEntry). Checked again, a script's push taken for a press would load the page over
      // and over.
      $.handlePopstateEvent({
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
      address: $.#entryAddress(window.location.href),
      hasLeftEntry: false,
      key: key,
      pathname: window.location.pathname,
      state: history.state,
    };
  }

  // Drops the entry listed under the given key, if any (see untaggedEntries), and returns null, as
  // #findUntaggedEntry does for an entry it drops.
  static #dropUntaggedEntry(entryKey) {
    $.#removeUntaggedEntry(entryKey);

    return null;
  }

  // The part of an entry's URL that names its page: the path and the query string, since the query
  // string's params are the page's params too, without the fragment, which is a place in the page.
  static #entryAddress(url) {
    const {pathname, search} = new URL(url);

    return pathname + search;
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
        address: $.#entryAddress(url),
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
        address: $.#entryAddress(entry.href),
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
        address: $.#entryAddress(shellEntry.href),
        hasLeftEntry: true,
        key: null,
        pathname: shellEntry.pathname,
        state: shellEntry.state,
      };
    }

    return {
      address: $.#entryAddress(loadUrl),
      hasLeftEntry: true,
      key: null,
      pathname: new URL(loadUrl).pathname,
      state: null,
    };
  }

  // The listed entry the tab left untagged under the given key (see untaggedEntries), when its
  // address is still the given one, the address of the entry with that key (see #entryAddress). A
  // navigation that replaces the entry, as location.replace does, keeps its key for another page,
  // and so can a reload the server redirects to another query string, and an entry listed under
  // another address is then dropped.
  static #findUntaggedEntry(entryKey, address) {
    $.#refreshUntaggedEntries();

    const untaggedEntry = $.untaggedEntries.get(entryKey) ?? null;

    if (untaggedEntry === null || untaggedEntry.address === address) {
      return untaggedEntry;
    }

    $.#removeUntaggedEntry(entryKey);

    return null;
  }

  // What a Back or Forward in a document shows in place of a snapshot that can't be restored. The
  // refusal is an answer of #refusalOf, or "chunks" when one of the snapshot's chunks can't be had.
  //
  // The snapshot gives way to the entry's page, asked for the way a fresh visit asks for it: its
  // middleware runs, so a page that requires a login redirects. But when app code has changed the
  // entry's URL, the entry is loaded afresh, so an app whose own popstate listener rewrites the URL
  // on every Back gets a fresh page each time.
  static #giveWay(refusal, historyEntryId, epoch, navigation) {
    if (refusal === "address") {
      // A mount still waiting belongs to a navigation this one supersedes.
      MountGate.cancel();
      MountGate.require([]);

      return Navigation.loadAfresh(navigation, null);
    }

    return $.loadHistoryEntryPage(historyEntryId, epoch, navigation);
  }

  // Whether the actions the page on screen waits for, the scheduled ones or the ones it awaits, or
  // the replies it waits for are other ones than its stored copy has. False when the last save or
  // restore was of another page.
  static #haveActionsChanged() {
    const awaitedReplies = AwaitedReplies.list(PageEpochs.componentsEpoch);
    const awaitingActions = AwaitingActions.list(PageEpochs.componentsEpoch);
    const pendingActions = PendingActions.list(PageEpochs.componentsEpoch);
    const saved = $.#savedActions;

    const areOthers = (savedEntries, list) =>
      savedEntries.length !== list.length ||
      savedEntries.some((entry, index) => entry !== list[index]);

    return (
      saved?.list === pendingActions &&
      (areOthers(saved.awaitingEntries, awaitingActions) ||
        areOthers(saved.pendingEntries, pendingActions) ||
        areOthers(saved.replyEntries, awaitedReplies))
    );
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
  // the reload an earlier document made for a press found by address (see #reloadEntry): the press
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

  // Whether a navigation has begun whose page is not mounted yet: a popstate is deciding what to
  // show, or the page it shows is on screen ahead of the registry, or the registry answers for it
  // ahead of the screen, or it is mounting. Or whether the page is dead, like a restored one whose
  // first render raised: it runs no actions any more, so it isn't a page to stay on.
  static #isNavigationUnderWay() {
    return (
      $.#popstatesDeciding > 0 ||
      !PageEpochs.isSettled() ||
      PageEpochs.isLeft(PageEpochs.latest()) ||
      PageMount.isMounting
    );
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

  // Whether the snapshot was taken for the identity the tab is in now. A snapshot this document
  // took must be of the period that lasts now: the identity must not have changed since its page
  // was put on screen, not even to change back. A snapshot another document took names a period
  // of that document's, and is compared by the tag it was stamped with. A document loaded by Back or
  // Forward starts with one of those, and popstate reaches them too: a reloaded document keeps the
  // history entries the document before it pushed, and their snapshots are in storage. The tag
  // is trusted only while the document's first period lasts, the tag the server rendered it with:
  // after any change a response that left before it can have put an old tag back.
  //
  // Such a snapshot with no tag is passed over: it was taken before snapshots were tagged, or after
  // the identity changed under its page, and can hold anyone's state. So the first Back past a
  // reload or an external site after an upgrade renders the page fresh, once.
  static #isSnapshotOfCurrentIdentity(pageSnapshot) {
    const {identityPeriod, identityTag} = pageSnapshot;

    if (IdentityTracker.isOwnPeriod(identityPeriod)) {
      return IdentityTracker.isCurrent(identityPeriod);
    }

    return (
      IdentityTracker.isCurrent(IdentityTracker.documentPeriod) &&
      IdentityTracker.isCurrentTag(identityTag)
    );
  }

  // Whether the snapshot is of the page the server sent in this document. One URL can be answered
  // with the page it names and with an error page in its place, so the document of an entry gone
  // back or forward to can hold another page than the one that was left there, and lacks that
  // page's bundle. An error page for several statuses is another page under another status, its
  // only param. A document with no boot data has no page.
  static #isSnapshotOfDocumentPage(pageSnapshot) {
    const bootData = BootData.data;

    if (bootData === null) {
      return false;
    }

    const pageModule = Deserializer.deserialize(bootData.pageModule);
    const requestedPage = MountData.deserializeRequestedPage(
      bootData.requestedPage,
    );

    if (
      pageSnapshot.pageModule.value !== pageModule.value ||
      pageSnapshot.requestedPage?.pageModule.value !==
        requestedPage?.pageModule.value
    ) {
      return false;
    }

    return (
      requestedPage === null ||
      Interpreter.isStrictlyEqual(
        pageSnapshot.pageParams,
        Deserializer.deserialize(bootData.pageParams),
      )
    );
  }

  // Fetches the chunks the given snapshot was taken with, unless the tab has them, and answers
  // whether they are all in. The state a snapshot holds can carry values of struct types, and
  // their modules, whose struct functions and protocol implementations only those chunks have, so
  // it cannot be restored without them.
  //
  // Unlike every other digest the tab asks for, these were not named by the server just now: a
  // snapshot can be older than the build that serves the app, which no longer has the files. So
  // one that fails to load is no error here, and the caller goes on without the snapshot.
  static async #loadSnapshotChunks(pageSnapshot) {
    // A snapshot taken before snapshots saved their chunks holds none.
    const digests = pageSnapshot.chunkDigests ?? [];

    $.#restoresInFlight.add(digests);
    PageCode.requestChunks(digests);

    try {
      return await $.#waitForScripts(digests);
    } finally {
      $.#restoresInFlight.delete(digests);
    }
  }

  // The browser's record of how the document was loaded, or undefined where it keeps none.
  static #navigationTiming() {
    return "getEntriesByType" in performance
      ? performance.getEntriesByType("navigation")[0]
      : undefined;
  }

  // Takes the address bar's URL as the page's, unless the browser has moved to another page's entry,
  // whose URL the address bar shows then.
  static #refreshPageUrl() {
    if ($.isPageAtLocation && !$.isPopstateComing) {
      $.pageUrl = $.entryUrl();
    }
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

  // Why the snapshot can't be restored right now, or null when it can: "address", "identity",
  // "page", "code", "awaiting" or "reply", the first that holds. The target is what it would be
  // restored into: whether the document was loaded for the snapshot's entry (isDocumentLoad), the
  // digest of the page's bundle there (pageDigest), and the URL the snapshot was found under, or null
  // when it isn't asked about yet (url).
  //
  // - "address": app code has changed the entry's URL since the snapshot was found, and it is of the
  //   page under the old one. On a document load the URL doesn't count while a Back or Forward
  //   waits for the first render (see handlePopstateEvent), which has moved the address bar on
  //   already: the page is the document's own until that popstate leaves it, and leaving it saves
  //   it over the entry's snapshot.
  // - "identity": the snapshot was taken for another identity than the one that lasts now, and can
  //   hold another user's state.
  // - "page": the document the snapshot would be restored into holds another page. Asked only on a
  //   document load: elsewhere the page's bundle is fetched when the tab lacks it.
  // - "code": the snapshot was taken with another page bundle, runtime, data model or chunks than
  //   it would run on, as one from before a deploy that changed any of them. Asked in every build.
  //   Where live reload runs, an error page's snapshot is always refused, except on a document load,
  //   which the server has just answered. The page it stands in for decided to deny the request, and
  //   the snapshot doesn't hold which code of that page decided, so the requested page is asked for
  //   again, which also runs its middleware with its current code.
  // - "awaiting": the page was left during an asynchronous action, in another document. The action's
  //   promise went with that document, so its result can never come, and running the action again
  //   would repeat its side effects.
  // - "reply": the page was left before the reply to one of its commands came, in another document.
  //   The reply went with that document, so an action it carried can never run, and sending the
  //   command again would repeat its side effects. Before the reply nothing tells whether it will
  //   carry an action, so every command counts. So does one whose request leaving the page can have
  //   failed (see AwaitedReplies.dropOldFailures), and one whose reply came, while the chunks of its
  //   action hadn't loaded. In the document that sent the command the reply can still come, so there
  //   only a request that a leaving is taken to have failed counts, as in a document the browser
  //   brought back from its back/forward cache (see AwaitedReplies.hasFailureFromLeaving).
  static #refusalOf(pageSnapshot, {isDocumentLoad, pageDigest, url}) {
    const isAddressSettled = !isDocumentLoad || BootState.waiters.length === 0;

    if (url !== null && isAddressSettled && $.entryUrl() !== url) {
      return "address";
    }

    if (!$.#isSnapshotOfCurrentIdentity(pageSnapshot)) {
      return "identity";
    }

    if (isDocumentLoad && !$.#isSnapshotOfDocumentPage(pageSnapshot)) {
      return "page";
    }

    const isErrorPageToAskForAgain =
      !isDocumentLoad &&
      globalThis.Hologram.config.liveReload &&
      Boolean(pageSnapshot.requestedPage);

    const isOfCurrentCode = LiveReload.snapshotMatches(
      pageSnapshot,
      pageDigest,
      PageCode.runtimeDigest(),
      PageCode.dataModelBundleDigest(),
      PageCode.chunksDigest(),
    );

    if (isErrorPageToAskForAgain || !isOfCurrentCode) {
      return "code";
    }

    // A snapshot taken before snapshots saved the awaited actions has none.
    const awaitingActions = pageSnapshot.awaitingActions ?? [];

    if (
      awaitingActions.length > 0 &&
      !AwaitingActions.isLive(awaitingActions)
    ) {
      return "awaiting";
    }

    // The same for one taken before snapshots saved the awaited replies.
    const awaitedReplies = pageSnapshot.awaitedReplies ?? [];

    const isReplyLost =
      !AwaitedReplies.isLive(awaitedReplies) ||
      AwaitedReplies.hasFailureFromLeaving(awaitedReplies);

    return awaitedReplies.length > 0 && isReplyLost ? "reply" : null;
  }

  // Why the snapshot a Back or Forward in a document found under the given URL can't be restored,
  // or null when it can (see #refusalOf).
  //
  // Its page bundle is compared with the one the tab holds for the page, with no round trip. When
  // the tab holds none, the page bundle passes here, and is compared with the server's answer once
  // the tab asks which bundle serves the page (see handlePopstateEvent).
  //
  // Where live reload runs, the page's code changes under a tab that holds it, so the server is
  // asked which bundle serves the page now, and the tab can hold the page's code in an older
  // version. Asked only about a snapshot that passed without it, since the answer can't make one of
  // another identity or other code fit. If no answer comes, the snapshot is checked as in every
  // build once more: the URL and the identity can have changed during the wait, and the page can
  // have mounted from a navigation before this one, under another bundle.
  static async #refusalOfFound(pageSnapshot, url) {
    const pageModule = pageSnapshot.pageModule;

    const refusalUnder = (pageDigest) =>
      $.#refusalOf(pageSnapshot, {isDocumentLoad: false, pageDigest, url});

    const localPageDigest = () =>
      PageCode.isPageModuleRegistered(pageModule)
        ? LiveReload.heldPageDigest(pageModule)
        : (pageSnapshot.pageDigest ?? null);

    const refusal = refusalUnder(localPageDigest());

    if (refusal !== null || !globalThis.Hologram.config.liveReload) {
      return refusal;
    }

    let servedPageDigest;

    try {
      servedPageDigest = await Client.fetchPageDigest(pageModule);
    } catch {
      return refusalUnder(localPageDigest());
    }

    const refusalNow = refusalUnder(servedPageDigest);

    if (refusalNow !== null) {
      return refusalNow;
    }

    return LiveReload.holdsOldPageBundle(pageModule, servedPageDigest)
      ? "code"
      : null;
  }

  // Loads the document afresh in the history entry the tab is on, for a popstate the runtime
  // can't carry out. The next document checks a reload for a move no popstate was recorded for
  // (see takeOverPopstates). After a press found by address before the runtime started, a script's
  // push would then be taken for another press and load the page over and over, so that reload
  // leaves a note that the next document's load is no move of its own (see #takeReloadNote). Where
  // the note can't be stored, the entry is loaded through a replace, which is a new load and isn't
  // checked, but which is a jump within the document when the entry's URL has a fragment.
  static #reloadEntry(isFoundByAddress) {
    if (isFoundByAddress) {
      try {
        sessionStorage.setItem($.#RELOAD_NOTE_KEY, window.location.href);
      } catch {
        BrowserLocation.replace(window.location.href);

        return;
      }
    }

    $.reloadHistoryEntry();
  }

  // Drops an entry from the list of the ones the tab left untagged (see untaggedEntries).
  static #removeUntaggedEntry(entryKey) {
    $.#refreshUntaggedEntries();
    $.untaggedEntries.delete(entryKey);
    $.#writeUntaggedEntries();
  }

  // Puts the state of a snapshot that was just found restorable (see #refusalOf) in place, for the
  // mount to render. The digest of the page's bundle has to be recorded by then (see
  // #restoreAnswers).
  static #restore(pageSnapshot) {
    // Before the mount, which can drop some of them.
    const awaitingEntries = [...(pageSnapshot.awaitingActions ?? [])];
    const pendingEntries = [...(pageSnapshot.pendingActions ?? [])];
    const replyEntries = [...(pageSnapshot.awaitedReplies ?? [])];

    // The snapshot is of the identity that lasts now, so the page belongs to the period that lasts
    // now, whichever document took it.
    PageMount.restorePageState(pageSnapshot, IdentityTracker.period);

    $.#savedActions = {
      awaitingEntries: awaitingEntries,
      list: PendingActions.list(PageEpochs.componentsEpoch),
      pendingEntries: pendingEntries,
      replyEntries: replyEntries,
      scrollPosition: null,
    };

    // A document that hasn't mounted yet learns who it is for from its boot data. Its first period
    // still lasts: no snapshot is found restorable once that period has ended, before this document
    // has saved one of its own. Before the answers and the counts, which the ingest would otherwise
    // let go of.
    if (BootData.isIngestPending()) {
      BootData.ingest();
    }

    $.#restoreAnswers(pageSnapshot);
    Hologram.dataLayer?.restoreCounts(pageSnapshot.carriedCounts);
  }

  // Hands the data layer the last answers the given snapshot saved (see DataLayer.restoreAnswers).
  // Not into other code or another data model than they were taken with, which a deploy brings: a
  // field can query something else by now, and an answer can name what the model no longer has. The
  // digest of the restored page's bundle is recorded by now, whichever document it was fetched for.
  static #restoreAnswers(pageSnapshot) {
    const fits = LiveReload.snapshotMatches(
      pageSnapshot,
      LiveReload.heldPageDigest(pageSnapshot.pageModule),
      PageCode.runtimeDigest(),
      PageCode.dataModelBundleDigest(),
      PageCode.chunksDigest(),
    );

    Hologram.dataLayer?.restoreAnswers(fits ? pageSnapshot.lazyAnswers : []);
  }

  // Takes the note an earlier document left when it reloaded for a press found by address (see
  // #reloadEntry): whether this document's load is that reload. The note counts for the next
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

  // Waits until the scripts with the given digests are loaded, or one of them has failed, and
  // answers whether they are all in.
  static async #waitForScripts(digests) {
    try {
      await ScriptRegistry.whenLoaded(digests);

      return true;
    } catch {
      return false;
    }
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
