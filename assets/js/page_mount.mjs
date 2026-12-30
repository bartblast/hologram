"use strict";

import ActionQueue from "./action_queue.mjs";
import ActionRunner from "./action_runner.mjs";
import ActionScheduler from "./action_scheduler.mjs";
import App from "./app.mjs";
import AssetPathRegistry from "./asset_path_registry.mjs";
import AwaitedReplies from "./awaited_replies.mjs";
import AwaitingActions from "./awaiting_actions.mjs";
import BackForward from "./back_forward.mjs";
import BootData from "./boot_data.mjs";
import BootState from "./boot_state.mjs";
import Client from "./client.mjs";
import ComponentRegistry from "./component_registry.mjs";
import GlobalRegistry from "./global_registry.mjs";
import Hologram from "./hologram.mjs";
import HologramBoxedError from "./errors/boxed_error.mjs";
import IdentityTracker from "./identity_tracker.mjs";
import Interpreter from "./interpreter.mjs";
import LiveReload from "./live_reload.mjs";
import MountData from "./mount_data.mjs";
import MountedPage from "./mounted_page.mjs";
import MountGate from "./mount_gate.mjs";
import Navigation from "./navigation.mjs";
import PageCode from "./page_code.mjs";
import PageEpochs from "./page_epochs.mjs";
import PageFailureNotice from "./page_failure_notice.mjs";
import PagePrefetch from "./page_prefetch.mjs";
import PageRender from "./page_render.mjs";
import PageSnapshots from "./page_snapshots.mjs";
import PageTransition from "./page_transition.mjs";
import PageUser from "./page_user.mjs";
import PendingActions from "./pending_actions.mjs";
import ServerErrorOverlay from "./server_error_overlay.mjs";
import Sse from "./sse.mjs";

// Mounts a page, or a page restored from a snapshot, once its code is in.
export default class PageMount {
  // Whether the page mounted last raised in its mount or first render, and no render of it has
  // finished since. Its state can be half in place, and the actions it starts with may not have run,
  // so it isn't saved to be restored later (see BackForward.savePageSnapshot). Set by the failure
  // handler (see #failureHandler), and cleared when a render finishes and when the registry takes
  // another page.
  static hasFailed = false;

  // True from the start of a mount to the end of its first render. The registry arrives with every
  // struct's props empty and that render is what writes them, so no action may run before it. Set
  // by #mount and cleared by #renderFirst.
  static isMounting = false;

  // Whether the page mounted last was mounted with the state the document was served with, read
  // from its boot data block. False when it was mounted with a navigation's state, or with a
  // snapshot's, as on a history restore. Set by #takeState.
  static isServedStateMounted = false;

  // The document's first mount, of the snapshot the start restored (see
  // BackForward.restoreStartSnapshot), or of the state the server rendered the page with, which the
  // document carries. Nothing is mounted when the document's page was given up during the start, as
  // when a Back or Forward found the start failed (see BackForward.handlePopstateEvent).
  static mountDocument() {
    if (PageEpochs.isLeft(PageEpochs.latest())) {
      return;
    }

    $.mountWhenReady(false);
  }

  // Mounts the page once the scripts it requires are loaded (see MountGate): at once when they
  // are, and otherwise when the last of them announces itself.
  //
  // The navigation is the one under way now, which the mount closes. One the visitor began while
  // the scripts loaded takes over from it, so a page asked for again for the user signed in since
  // doesn't replace the page that navigation asked for.
  static mountWhenReady(isPageModuleRegistered) {
    const navigation = Navigation.count;

    MountGate.mountWhenReady(() => {
      if ($.#isOfPreviousUser()) {
        BackForward.loadHistoryEntryPage(
          BackForward.historyId,
          PageEpochs.latest(),
          navigation,
          MountData.held?.claimedSubReceipts ?? null,
        );

        return;
      }

      const handleFailure = $.#failureHandler(navigation);

      try {
        $.#mount(isPageModuleRegistered, handleFailure);
      } catch (error) {
        handleFailure();

        Hologram.dataLayer?.reconnectIfFollowed();
        BootState.fail();

        if (error instanceof HologramBoxedError) {
          error.name = error.type;
          error.message = error.text;
        }

        throw error;
      }

      // After the mount, so that the rows the page itself carried are already in. Of a row both
      // hold, the stored record stays, unless the tab leads from the stored place and that place
      // isn't past the point the page's render read at, under the same digest of the sync tokens
      // (see LocalDatabase.restore). Before the connect, so the stream is greeted with the place
      // this browser had already been brought up to rather than with nothing.
      Hologram.dataLayer?.restore();

      // SSE must open AFTER `#mount()` because the handshake payload
      // includes the receipts merged from the mount data's `subReceiptAdds` -
      // connecting earlier would send an empty receipts list.
      Sse.start();

      if (!BackForward.isSessionSnapshotMoveStarted) {
        BackForward.isSessionSnapshotMoveStarted = true;
        PageSnapshots.moveSessionCopies();
      }
    });
  }

  // The identity period is the one the restored state answers for, which the page keeps.
  static restorePageState(pageSnapshot, identityPeriod) {
    const {
      awaitedReplies,
      awaitingActions,
      componentRegistryEntries,
      instanceId,
      instanceToken,
      pageModule,
      pageParams,
      pendingActions,
      requestedPage,
      scrollPosition,
      subscriptionReceipts,
      switchNumber,
    } = pageSnapshot;

    // A restore swaps the registry while the previous page is still on screen - the mirror of a
    // forward navigation, where the markup runs ahead instead. The epoch of what the registry
    // answers for was advanced when the restore was decided on; the frame of the mount's first
    // render brings the displayed side level, as that render replaces the previous page's markup.
    ComponentRegistry.populate(componentRegistryEntries);
    PageEpochs.takeComponents();

    // What it says is about the previous page. The restored one can be saved before its mount, when
    // the mount gives way to asking for the page again (see mountWhenReady).
    $.hasFailed = false;

    // A snapshot taken before snapshots saved the actions has none.
    const restoredActions = pendingActions ?? [];

    // The count of changes of the logged-in user the actions are stamped with is a document's own.
    // Another document saved only the actions of the user its snapshot was taken for, and the
    // snapshot is restored only for that user, so they take this document's count.
    if (!IdentityTracker.isOwnPeriod(pageSnapshot.identityPeriod)) {
      PendingActions.stamp(restoredActions, PageUser.actorKeyChanges());
    }

    PendingActions.restore(PageEpochs.registryEpoch, restoredActions);

    // Both empty when another document took the snapshot, which would be refused otherwise (see
    // BackForward.#refusalOf). Taken over all the same, since the snapshot stays in memory and has to
    // share the page's lists, like the one above.
    AwaitedReplies.restore(PageEpochs.registryEpoch, awaitedReplies ?? []);
    AwaitingActions.restore(PageEpochs.registryEpoch, awaitingActions ?? []);

    // No page has rendered since the tab moved to another user, this one included.
    if (Hologram.dataLayer?.isRenderedForPreviousUser) {
      ComponentRegistry.markForPreviousUser();
    }

    App.instanceId = instanceId;
    App.instanceToken = instanceToken;
    App.subscriptionReceiptRegistry.populate(subscriptionReceipts);

    // The clock can have gone back since the document that saved the snapshot, whose stream can
    // still be registered under the same instance id with that document's number. A snapshot taken
    // before snapshots saved the number has none.
    Client.switchNumber = Math.max(Client.switchNumber, switchNumber ?? 0);

    MountedPage.set({
      pageModule,
      pageParams,
      // A snapshot taken before snapshots saved the requested page has none.
      requestedPage: requestedPage ?? null,
    });

    PageTransition.end();

    PageUser.takePeriod(identityPeriod);

    MountData.holdRestored(scrollPosition);
  }

  // What the mount about to start does when it, or its first render, raises, as a function. It tells
  // the person. A page restored in a document that has rendered before is also handed over to the
  // browser, since the page left is still on screen then, under the entry of the restored one (see
  // Navigation.recoverEntry). The document that loads mounts the server's state, not the snapshot,
  // so this can't repeat once the reload goes through.
  //
  // Once a later navigation took over, which brings a page of its own, nothing is reloaded. The
  // restored page is still given up, since a click on the markup of the page left would otherwise
  // run as an action of the restored one until the later page arrives, or for good if it never does.
  //
  // When the mount raised before any page was set, like on boot data that can't be decoded, no page
  // is ever going to answer for the actions held for the document's first mount, so they are dropped.
  //
  // What it goes by is read here, before the mount: the mount moves MountData.isExpected on, and
  // a document's first render sets the virtual document before it's done. The latest epoch is the
  // one the mount is about to take (see PageEpochs.mount).
  static #failureHandler(navigation) {
    const epoch = PageEpochs.latest();

    const isLeftPageOnScreen =
      !MountData.isExpected && PageRender.virtualDocument !== null;

    const giveUp = () => {
      PageEpochs.markDead(epoch);
      ActionScheduler.giveUpPendingJsInterop();
    };

    return () => {
      $.hasFailed = true;

      PageFailureNotice.show();

      if (MountedPage.module() === null) {
        giveUp();
        return;
      }

      if (!isLeftPageOnScreen) {
        return;
      }

      if (Navigation.isTakenOver(navigation)) {
        giveUp();
      } else {
        Navigation.recoverEntry(navigation);
      }
    };
  }

  // Whether what's waiting to mount was made for an identity the tab has moved on from while its
  // code loaded. A page's state and rows aren't the current user's, and mounting it would take the
  // tab back to that user. A page of the same user in a new session has nothing to lose. A
  // restored snapshot says nothing about which user it holds, so it's enough that its period ended.
  static #isOfPreviousUser() {
    if (!MountData.isExpected) {
      return (
        PageUser.identityPeriod !== null &&
        !IdentityTracker.isCurrent(PageUser.identityPeriod)
      );
    }

    const period = MountData.held?.identityPeriod;

    return (
      period !== null &&
      period !== undefined &&
      !IdentityTracker.isCurrent(period) &&
      Hologram.dataLayer?.holdsOtherUser(MountData.held.actorKey) === true
    );
  }

  // Takes in what the page is mounted with. A navigation carries the mount data as payload fields,
  // which PageTransition.show decodes and holds. A loaded document has no payload, so it carries the
  // same values in its boot data block.
  static #loadMountData(isPageModuleRegistered) {
    const mountData = MountData.take(BootData.data);

    MountedPage.set(mountData);
    PageTransition.end();

    PageUser.takePeriod(mountData.identityPeriod ?? null);

    // A page whose code the tab holds keeps it, whatever digest the server serves it under now.
    if (!isPageModuleRegistered) {
      LiveReload.recordPageBundle(mountData.pageModule, mountData.pageDigest);
    }

    ComponentRegistry.populate(mountData.componentRegistry);

    // Before the first render, so that a prop reading a query answers from the database rather
    // than from nothing.
    Hologram.dataLayer?.ingestMountData(mountData);

    return mountData;
  }

  static #maybeInitAssetPathRegistry() {
    if (AssetPathRegistry.entries === null) {
      AssetPathRegistry.populate(globalThis.Hologram.assetManifest);
    }
  }

  static #mount(isPageModuleRegistered, handleFailure) {
    // Nothing armed by the page the user left is dropped here. It is dropped at the instant the
    // user leaves instead - in PageTransition.show and BackForward.handlePopstateEvent - which
    // is the last point at which all of it provably belongs to the page being left. Its scheduled
    // actions, the ones it still awaits and the commands whose reply it waits for are kept for when it
    // is restored (see PendingActions, AwaitingActions and AwaitedReplies).
    //
    // Whichever pointer ran ahead during the transition, the mount is where they converge. The
    // registry answers for the mounted page from here. The epoch of what is displayed follows in
    // the frame of the mount's first render, which is what replaces the markup on screen: after a
    // history restore the left page's markup stays up, with its bindings, until then, and a click
    // on it must still carry the left page's epoch.
    const epoch = PageEpochs.mount();

    $.hasFailed = false;

    // Nothing runs until the first render (see #renderFirst) has written the props - see the flag.
    $.isMounting = true;

    // The mount data can say the page was rendered for another user than the one the tab had - a
    // login made outside Hologram - and taking it in moves the count of changes of the logged-in
    // user. The tab can also have taken up that user while the page's code loaded, from the stream
    // or a handshake. What the page's own scripts dispatched during the transition was dispatched
    // for that page, so it is recorded as of the user the mount takes up (see PageUser.isCurrent),
    // counting from when the page's epoch began. A mount whose epoch no navigation noted counts
    // from here.
    const changesBefore = PageUser.changesBeforeMount(epoch);

    const mountData = $.#takeState(isPageModuleRegistered);

    PageUser.noteMount(epoch, changesBefore);

    if (!isPageModuleRegistered) {
      PageCode.registerPageModule(MountedPage.module());
    }

    $.#maybeInitAssetPathRegistry();

    PagePrefetch.clear();
    App.subscriptionReceiptRegistry.releaseClaims();

    $.#queueActions(epoch, mountData);

    // Taken here rather than in the frame of the first render, by which time a later navigation may
    // have put its own in place.
    const serverError = MountData.takeServerError();

    $.#renderFirst(epoch, serverError, handleFailure);
  }

  // Queues what the page starts with: the mount's own actions, or what a restored page was still
  // waiting for, then what arrived during the transition.
  static #queueActions(epoch, mountData) {
    // What arrived during the transition waits behind the mount's own actions, so that a page
    // starts the same way however it was reached: on a document load the page's script dispatches
    // into the shim's buffer, which is enqueued below, after the server inits' actions.
    const waitingEntries = ActionQueue.drain();

    ActionScheduler.queueServerInits();

    if (mountData) {
      ActionScheduler.queueSelfEchoes(mountData.selfEchoes);

      // A fetched page's adds and drops were worked out from the receipts its request claimed.
      // Whatever went into the registry since was the left page's - a late command's reply, or
      // one made after a prefetch - and the page mounted now holds none of it.
      const hasDoubtfulReceipt = App.subscriptionReceiptRegistry.mount(
        mountData.claimedSubReceipts,
        mountData.subReceiptAdds,
        mountData.subReceiptDrops,
      );

      // The request of a prefetched page left the tab's subscriptions as they were. A page whose
      // request's switch can be refused is marked the same: one a click came back to while it was
      // pending (see PagePrefetch.load), or one that answered for a newer fetch of the same link
      // (see PagePrefetch.prefetch). A receipt the page adds for a subscription the live connection
      // dropped meanwhile can be dead: the server then refuses it and tells the tab to drop it.
      // Before any action of the page runs, so that the commands they send wait for it.
      if (mountData.isPrefetched || hasDoubtfulReceipt) {
        Client.bindSubscriptions(epoch);
      }
    } else {
      ActionScheduler.queuePendingActions(epoch);
    }

    ActionScheduler.queuePendingJsInterop();

    ActionQueue.append(waitingEntries);
  }

  // Renders the page for the first time, in the next frame, which lets its actions run. The given
  // function handles a render that raises (see #failureHandler).
  static #renderFirst(epoch, serverError, handleFailure) {
    window.requestAnimationFrame(() => {
      // The render below is what puts the mounted page's markup on screen (see #mount), so the
      // displayed epoch catches up here. Before the render rather than after it: the patch runs the
      // inline scripts it inserts, and what they dispatch is the mounted page's. A click on the
      // left page's markup happened before this frame and carries its own epoch. A navigation
      // started since may have moved the displayed epoch further on, and keeps it.
      PageEpochs.show(epoch);

      // A restored page replaces the markup of the page left only here. Before the render, as in
      // PageTransition.show.
      ServerErrorOverlay.hide();

      // The registry arrives with every struct's props empty - this render is what writes them, so
      // that the payload doesn't carry each prop value a second time - which is one more reason
      // nothing in #mount may run a handler before this call, and why the queue is held until it is
      // done.
      try {
        PageRender.render();
      } catch (error) {
        // When a later page has begun since, the notice would say something about that one.
        if (PageEpochs.latest() === epoch) {
          handleFailure();
        }

        throw error;
      } finally {
        // A template expression is app code and can raise, so the flag is cleared on the way out
        // either way. Leaving it set would hold every action from here on.
        $.isMounting = false;
        PageTransition.endArrival();

        // After the render, so that the patch can't touch the overlay, and also when the render
        // raised, since the server's exception is still the first thing to look at. A navigation
        // that has put another page on screen since leaves nothing to show it over.
        if (
          serverError !== null &&
          PageEpochs.domEpoch === epoch &&
          globalThis.Hologram.config.errorOverlay
        ) {
          ServerErrorOverlay.show(serverError);
        }
      }

      MountData.restoreScroll();

      GlobalRegistry.set(
        "mountedPage",
        Interpreter.inspect(MountedPage.module()),
      );

      ActionRunner.run();
    });
  }

  // Takes in the state the page mounts with. Returns the mount data, or null for a restored page.
  static #takeState(isPageModuleRegistered) {
    if (MountData.isExpected) {
      // A navigation's mount data is held by now. Otherwise the mount reads the boot data block's,
      // which the data layer's boot may have read already.
      $.isServedStateMounted = MountData.held?.isServedState ?? true;

      return $.#loadMountData(isPageModuleRegistered);
    }

    $.isServedStateMounted = false;
    MountData.takeRestored();

    // A restored page has no mount data to take in, which tells the data layer otherwise.
    Hologram.dataLayer?.mountRestoredPage();

    return null;
  }
}

const $ = PageMount;
